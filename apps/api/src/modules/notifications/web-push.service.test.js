import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import dns from 'node:dns/promises';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { clearSsrfDnsCache } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import {
  buildWebPushPayload,
  createVapidAuthorizationHeader,
  decodeBase64UrlStrict,
  encryptWebPushPayload,
  sendWebPushNotification,
  sendWebPushToSubscriptions,
  toBase64Url,
} from './web-push.service.js';
import {
  createNotification,
  listUserPushSubscriptions,
  upsertPushSubscription,
} from './notifications.service.js';

function generateP256KeyPairRaw() {
  const ecdh = crypto.createECDH('prime256v1');
  ecdh.generateKeys();
  return {
    publicKeyBytes: ecdh.getPublicKey(),
    privateKeyBytes: ecdh.getPrivateKey(),
    publicKeyB64Url: toBase64Url(ecdh.getPublicKey()),
    privateKeyB64Url: toBase64Url(ecdh.getPrivateKey()),
    ecdh,
  };
}

function decryptAes128GcmWebPush({ body, subscriberEcdh, authSecret }) {
  assert.ok(Buffer.isBuffer(body) && body.length > 86 + 16);
  const salt = body.subarray(0, 16);
  const rs = body.readUInt32BE(16);
  const idlen = body.readUInt8(20);
  assert.equal(idlen, 65);
  assert.ok(rs >= 4096);
  const asPublic = body.subarray(21, 21 + idlen);
  assert.equal(asPublic[0], 0x04);

  const ciphertextAndTag = body.subarray(21 + idlen);
  const authTag = ciphertextAndTag.subarray(ciphertextAndTag.length - 16);
  const ciphertext = ciphertextAndTag.subarray(0, ciphertextAndTag.length - 16);

  const uaPublic = subscriberEcdh.getPublicKey();
  const ecdhSecret = subscriberEcdh.computeSecret(asPublic);
  const keyInfo = Buffer.concat([Buffer.from('WebPush: info\0', 'utf8'), uaPublic, asPublic]);
  const ikm = Buffer.from(crypto.hkdfSync('sha256', ecdhSecret, authSecret, keyInfo, 32));
  const cek = Buffer.from(
    crypto.hkdfSync('sha256', ikm, salt, Buffer.from('Content-Encoding: aes128gcm\0', 'utf8'), 16)
  );
  const nonce = Buffer.from(
    crypto.hkdfSync('sha256', ikm, salt, Buffer.from('Content-Encoding: nonce\0', 'utf8'), 12)
  );

  const decipher = crypto.createDecipheriv('aes-128-gcm', cek, nonce);
  decipher.setAuthTag(authTag);
  const padded = Buffer.concat([decipher.update(ciphertext), decipher.final()]);

  let end = padded.length - 1;
  while (end >= 0 && padded[end] === 0x00) {
    end -= 1;
  }
  assert.equal(padded[end], 0x02, 'RFC 8188 final record delimiter must be 0x02');
  return padded.subarray(0, end);
}

test('RFC 8291 aes128gcm encryption round-trips cleanly with real node:crypto ECDH + HKDF + AES-128-GCM decryption', () => {
  const subscriber = generateP256KeyPairRaw();
  const authSecret = crypto.randomBytes(16);
  const payload = buildWebPushPayload({
    id: 'notif-42',
    category: 'episode_update',
    title: 'Tập mới: Đảo Hải Tặc (Tập 1122)',
    body: 'Tập mới vừa lên sóng với phụ đề tiếng Việt.',
    actionUrl: '/phim/dao-hai-tac',
  });

  assert.deepEqual(payload, {
    title: 'Tập mới: Đảo Hải Tặc (Tập 1122)',
    body: 'Tập mới vừa lên sóng với phụ đề tiếng Việt.',
    route: '/phim/dao-hai-tac',
    icon: '/icons/Icon-192.png',
    badge: '/icons/Icon-192.png',
    tag: 'movie-notif-42',
    data: {
      route: '/phim/dao-hai-tac',
      type: 'episode_update',
      titleSlug: 'dao-hai-tac',
    },
  });

  const encrypted = encryptWebPushPayload({
    payload,
    p256dh: subscriber.publicKeyB64Url,
    auth: toBase64Url(authSecret),
  });

  assert.equal(encrypted.contentEncoding, 'aes128gcm');
  assert.equal(encrypted.salt.length, 16);
  assert.equal(encrypted.serverPublicKey.length, 65);
  assert.equal(encrypted.serverPublicKey[0], 0x04);

  const decryptedBuf = decryptAes128GcmWebPush({
    body: encrypted.body,
    subscriberEcdh: subscriber.ecdh,
    authSecret,
  });
  assert.deepEqual(JSON.parse(decryptedBuf.toString('utf8')), payload);
});

test('RFC 8292 VAPID ES256 JWT header signs with P-256 IEEE P1363 signature verifiable by public key', () => {
  const vapid = generateP256KeyPairRaw();
  const nowSeconds = 1_798_000_000;
  const result = createVapidAuthorizationHeader({
    endpoint: 'https://fcm.googleapis.com/fcm/send/abc-xyz',
    publicKey: vapid.publicKeyB64Url,
    privateKey: vapid.privateKeyB64Url,
    subject: 'mailto:alerts@movieplatform.vn',
    ttlSeconds: 3600,
    nowSeconds,
  });

  assert.equal(result.audience, 'https://fcm.googleapis.com');
  assert.equal(result.expiresAt, nowSeconds + 3600);
  assert.equal(result.authorization, `vapid t=${result.jwt}, k=${vapid.publicKeyB64Url}`);

  const parts = result.jwt.split('.');
  assert.equal(parts.length, 3);
  const header = JSON.parse(decodeBase64UrlStrict(parts[0]).toString('utf8'));
  const claims = JSON.parse(decodeBase64UrlStrict(parts[1]).toString('utf8'));
  const sigBytes = decodeBase64UrlStrict(parts[2]);

  assert.deepEqual(header, { typ: 'JWT', alg: 'ES256' });
  assert.deepEqual(claims, {
    aud: 'https://fcm.googleapis.com',
    exp: nowSeconds + 3600,
    sub: 'mailto:alerts@movieplatform.vn',
  });
  assert.equal(sigBytes.length, 64);

  const pubKeyObj = crypto.createPublicKey({
    key: {
      kty: 'EC',
      crv: 'P-256',
      x: toBase64Url(vapid.publicKeyBytes.subarray(1, 33)),
      y: toBase64Url(vapid.publicKeyBytes.subarray(33, 65)),
    },
    format: 'jwk',
  });
  const verified = crypto.verify(
    'sha256',
    Buffer.from(`${parts[0]}.${parts[1]}`, 'utf8'),
    { key: pubKeyObj, dsaEncoding: 'ieee-p1363' },
    sigBytes
  );
  assert.equal(verified, true);
});

test('sendWebPushToSubscriptions enforces concurrency <= 5, sends valid encrypted payloads, and auto-prunes 410 subscriptions', async () => {
  const originalLookup = dns.lookup;
  clearSsrfDnsCache();
  dns.lookup = async () => [{ address: '142.250.190.78', family: 4 }];

  const vapid = generateP256KeyPairRaw();
  const subscribers = Array.from({ length: 8 }, (_, idx) => {
    const kp = generateP256KeyPairRaw();
    const authSecret = crypto.randomBytes(16);
    return {
      endpoint: `https://fcm.googleapis.com/fcm/send/sub-${idx + 1}`,
      keys: {
        p256dh: kp.publicKeyB64Url,
        auth: toBase64Url(authSecret),
      },
      ecdh: kp.ecdh,
      authSecret,
    };
  });

  let activeCalls = 0;
  let maxObservedConcurrency = 0;
  const expiredEndpoints = [];
  const decryptedByEndpoint = new Map();

  const fetchImpl = async (url, init) => {
    activeCalls += 1;
    if (activeCalls > maxObservedConcurrency) {
      maxObservedConcurrency = activeCalls;
    }
    await new Promise((resolve) => setTimeout(resolve, 20));
    activeCalls -= 1;

    assert.equal(init.method, 'POST');
    assert.equal(init.headers['Content-Encoding'], 'aes128gcm');
    assert.equal(init.headers['Content-Type'], 'application/octet-stream');
    assert.match(init.headers.Authorization, /^vapid t=[^,]+, k=/);

    const sub = subscribers.find((s) => s.endpoint === url);
    assert.ok(sub);
    const plain = decryptAes128GcmWebPush({
      body: Buffer.from(init.body),
      subscriberEcdh: sub.ecdh,
      authSecret: sub.authSecret,
    });
    decryptedByEndpoint.set(url, JSON.parse(plain.toString('utf8')));

    if (url.endsWith('/sub-2') || url.endsWith('/sub-7')) {
      return new Response('', { status: 410 });
    }
    return new Response('', { status: 201 });
  };

  try {
    const payload = buildWebPushPayload({
      id: 'n-batch',
      category: 'billing',
      title: 'Gia hạn thành công',
      body: 'Gói Premium đã được kích hoạt.',
      actionUrl: '/goi-cuoc',
    });

    const summary = await sendWebPushToSubscriptions(subscribers, payload, {
      vapidConfig: {
        publicKey: vapid.publicKeyB64Url,
        privateKey: vapid.privateKeyB64Url,
        subject: 'mailto:ops@example.com',
      },
      concurrency: 12,
      fetchImpl,
      onExpired: (sub) => {
        expiredEndpoints.push(sub.endpoint);
      },
    });

    assert.equal(summary.attempted, 8);
    assert.equal(summary.delivered, 6);
    assert.equal(summary.expired, 2);
    assert.equal(summary.failed, 0);
    assert.ok(maxObservedConcurrency >= 2 && maxObservedConcurrency <= 5);
    assert.deepEqual(expiredEndpoints.sort(), [
      'https://fcm.googleapis.com/fcm/send/sub-2',
      'https://fcm.googleapis.com/fcm/send/sub-7',
    ]);
    assert.equal(decryptedByEndpoint.size, 8);
    assert.equal(
      decryptedByEndpoint.get('https://fcm.googleapis.com/fcm/send/sub-1').title,
      'Gia hạn thành công'
    );

    // Direct single-send skips cleanly when VAPID is unconfigured
    const skipped = await sendWebPushNotification({
      subscription: subscribers[0],
      payload,
      vapidConfig: { publicKey: '', privateKey: '' },
      fetchImpl,
    });
    assert.equal(skipped.skipped, true);
    assert.equal(skipped.ok, false);
  } finally {
    dns.lookup = originalLookup;
    clearSsrfDnsCache();
  }
});

test('createNotification dispatches non-blocking Web Push and auto-prunes 410 subscriptions from store', async () => {
  const original = {
    dataDir: env.dataDir,
    hasDatabaseUrl: env.hasDatabaseUrl,
    supabaseRestEnabled: env.supabaseRestEnabled,
    fetch: globalThis.fetch,
    lookup: dns.lookup,
    vapidPublic: process.env.VAPID_PUBLIC_KEY,
    vapidPrivate: process.env.VAPID_PRIVATE_KEY,
    vapidSubject: process.env.VAPID_SUBJECT,
  };

  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'web-push-live-dispatch-'));
  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  clearSsrfDnsCache();
  dns.lookup = async () => [{ address: '142.250.190.78', family: 4 }];

  const vapid = generateP256KeyPairRaw();
  process.env.VAPID_PUBLIC_KEY = vapid.publicKeyB64Url;
  process.env.VAPID_PRIVATE_KEY = vapid.privateKeyB64Url;
  process.env.VAPID_SUBJECT = 'mailto:push@movieplatform.vn';

  const activeSub = generateP256KeyPairRaw();
  const goneSub = generateP256KeyPairRaw();
  const activeAuth = crypto.randomBytes(16);
  const goneAuth = crypto.randomBytes(16);

  const deliveredPayloads = [];
  globalThis.fetch = async (url, init) => {
    if (String(url).endsWith('/gone-endpoint')) {
      return new Response('', { status: 410 });
    }
    const plain = decryptAes128GcmWebPush({
      body: Buffer.from(init.body),
      subscriberEcdh: activeSub.ecdh,
      authSecret: activeAuth,
    });
    deliveredPayloads.push(JSON.parse(plain.toString('utf8')));
    return new Response('', { status: 201 });
  };

  try {
    const userId = 'push-dispatch-user';
    await upsertPushSubscription({
      userId,
      endpoint: 'https://fcm.googleapis.com/fcm/send/active-endpoint',
      keys: { p256dh: activeSub.publicKeyB64Url, auth: toBase64Url(activeAuth) },
    });
    await upsertPushSubscription({
      userId,
      endpoint: 'https://fcm.googleapis.com/fcm/send/gone-endpoint',
      keys: { p256dh: goneSub.publicKeyB64Url, auth: toBase64Url(goneAuth) },
    });

    await createNotification({
      userId,
      category: 'episode_update',
      title: 'Tập mới: Solo Leveling (Tập 9)',
      body: 'Tập 9 đã phát hành.',
      actionUrl: '/phim/solo-leveling',
    });

    for (let i = 0; i < 40; i += 1) {
      const remaining = await listUserPushSubscriptions(userId);
      if (deliveredPayloads.length === 1 && remaining.length === 1) {
        break;
      }
      await new Promise((resolve) => setTimeout(resolve, 20));
    }

    assert.equal(deliveredPayloads.length, 1);
    assert.equal(deliveredPayloads[0].title, 'Tập mới: Solo Leveling (Tập 9)');
    assert.equal(deliveredPayloads[0].data.titleSlug, 'solo-leveling');

    const remainingSubs = await listUserPushSubscriptions(userId);
    assert.equal(remainingSubs.length, 1);
    assert.equal(remainingSubs[0].endpoint, 'https://fcm.googleapis.com/fcm/send/active-endpoint');
  } finally {
    globalThis.fetch = original.fetch;
    dns.lookup = original.lookup;
    env.dataDir = original.dataDir;
    env.hasDatabaseUrl = original.hasDatabaseUrl;
    env.supabaseRestEnabled = original.supabaseRestEnabled;
    if (original.vapidPublic === undefined) delete process.env.VAPID_PUBLIC_KEY;
    else process.env.VAPID_PUBLIC_KEY = original.vapidPublic;
    if (original.vapidPrivate === undefined) delete process.env.VAPID_PRIVATE_KEY;
    else process.env.VAPID_PRIVATE_KEY = original.vapidPrivate;
    if (original.vapidSubject === undefined) delete process.env.VAPID_SUBJECT;
    else process.env.VAPID_SUBJECT = original.vapidSubject;
    clearSsrfDnsCache();
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

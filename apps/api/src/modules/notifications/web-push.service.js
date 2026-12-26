import crypto from 'node:crypto';
import { logger } from '../../common/logger.js';
import { fetchWithSafeRedirects } from '../../common/ssrf.js';

const BASE64_KEY_RE = /^[A-Za-z0-9+/_-]+=*$/;
const DEFAULT_VAPID_SUBJECT = 'mailto:noreply@movieplatform.local';
const DEFAULT_VAPID_TTL_SECONDS = 12 * 3600;
const MAX_VAPID_TTL_SECONDS = 24 * 3600;
const DEFAULT_PUSH_TTL_SECONDS = 86_400;
const DEFAULT_PUSH_TIMEOUT_MS = 10_000;
const MAX_PUSH_CONCURRENCY = 5;
const AES128GCM_DEFAULT_RECORD_SIZE = 4096;

export function decodeBase64UrlStrict(raw) {
  if (typeof raw !== 'string') {
    return null;
  }
  const trimmed = raw.trim();
  if (!trimmed || !BASE64_KEY_RE.test(trimmed)) {
    return null;
  }
  const standard = trimmed.replace(/-/g, '+').replace(/_/g, '/');
  const mod = standard.length % 4;
  if (mod === 1) {
    return null;
  }
  const padded = mod === 0 ? standard : `${standard}${'='.repeat(4 - mod)}`;
  const buf = Buffer.from(padded, 'base64');
  if (buf.length === 0) {
    return null;
  }
  const reencoded = buf.toString('base64').replace(/=+$/, '');
  const normalizedInput = standard.replace(/=+$/, '');
  if (reencoded !== normalizedInput) {
    return null;
  }
  return buf;
}

export function toBase64Url(input) {
  return Buffer.from(input).toString('base64url');
}

export function getPushDeliveryStatus() {
  const publicKey = String(process.env.VAPID_PUBLIC_KEY || '').trim();
  const privateKey = String(process.env.VAPID_PRIVATE_KEY || '').trim();
  const subject = String(process.env.VAPID_SUBJECT || '').trim() || null;
  const configured = Boolean(publicKey && privateKey);
  return {
    enabled: configured,
    configured,
    provider: configured ? 'web-push-vapid' : 'unconfigured',
    publicKey: configured ? publicKey : null,
    hasPrivateKey: Boolean(privateKey),
    subject,
  };
}

export function isWebPushConfigured() {
  return getPushDeliveryStatus().configured;
}

function resolveVapidConfig(override = null) {
  const publicKey = String(override?.publicKey ?? process.env.VAPID_PUBLIC_KEY ?? '').trim();
  const privateKey = String(override?.privateKey ?? process.env.VAPID_PRIVATE_KEY ?? '').trim();
  const rawSubject = String(override?.subject ?? process.env.VAPID_SUBJECT ?? '').trim();
  const subject =
    rawSubject && (/^mailto:/i.test(rawSubject) || /^https:\/\//i.test(rawSubject))
      ? rawSubject
      : DEFAULT_VAPID_SUBJECT;
  return { publicKey, privateKey, subject };
}

function buildVapidPrivateKeyObject(publicKeyBytes, privateKeyRaw) {
  if (privateKeyRaw.includes('BEGIN ')) {
    return crypto.createPrivateKey(privateKeyRaw);
  }
  const privateKeyBytes = decodeBase64UrlStrict(privateKeyRaw);
  if (!privateKeyBytes || privateKeyBytes.length !== 32) {
    throw new Error('VAPID private key must be a 32-byte P-256 scalar or PEM key');
  }
  const jwk = {
    kty: 'EC',
    crv: 'P-256',
    x: toBase64Url(publicKeyBytes.subarray(1, 33)),
    y: toBase64Url(publicKeyBytes.subarray(33, 65)),
    d: toBase64Url(privateKeyBytes),
  };
  return crypto.createPrivateKey({ key: jwk, format: 'jwk' });
}

export function createVapidAuthorizationHeader({
  endpoint,
  publicKey,
  privateKey,
  subject = DEFAULT_VAPID_SUBJECT,
  ttlSeconds = DEFAULT_VAPID_TTL_SECONDS,
  nowSeconds = Math.floor(Date.now() / 1000),
}) {
  const parsedEndpoint = new URL(endpoint);
  const audience = parsedEndpoint.origin;

  const publicKeyBytes = decodeBase64UrlStrict(publicKey);
  if (!publicKeyBytes || publicKeyBytes.length !== 65 || publicKeyBytes[0] !== 0x04) {
    throw new Error('VAPID public key must be an uncompressed 65-byte P-256 point');
  }

  const privateKeyObj = buildVapidPrivateKeyObject(publicKeyBytes, privateKey);
  const safeTtl = Math.max(
    60,
    Math.min(MAX_VAPID_TTL_SECONDS, Number.parseInt(String(ttlSeconds), 10) || DEFAULT_VAPID_TTL_SECONDS)
  );
  const exp = nowSeconds + safeTtl;
  const resolvedSubject =
    typeof subject === 'string' && (/^mailto:/i.test(subject.trim()) || /^https:\/\//i.test(subject.trim()))
      ? subject.trim()
      : DEFAULT_VAPID_SUBJECT;

  const headerSegment = toBase64Url(JSON.stringify({ typ: 'JWT', alg: 'ES256' }));
  const payloadSegment = toBase64Url(
    JSON.stringify({
      aud: audience,
      exp,
      sub: resolvedSubject,
    })
  );
  const signingInput = `${headerSegment}.${payloadSegment}`;
  const signature = crypto.sign('sha256', Buffer.from(signingInput, 'utf8'), {
    key: privateKeyObj,
    dsaEncoding: 'ieee-p1363',
  });

  const jwt = `${signingInput}.${toBase64Url(signature)}`;
  const publicKeyB64Url = toBase64Url(publicKeyBytes);

  return {
    jwt,
    authorization: `vapid t=${jwt}, k=${publicKeyB64Url}`,
    audience,
    expiresAt: exp,
  };
}

export function encryptWebPushPayload({
  payload,
  p256dh,
  auth,
  ephemeralPrivateKey = null,
  salt = null,
}) {
  const uaPublic = Buffer.isBuffer(p256dh) ? p256dh : decodeBase64UrlStrict(p256dh);
  if (!uaPublic || uaPublic.length !== 65 || uaPublic[0] !== 0x04) {
    throw new Error('Subscription p256dh key must be an uncompressed 65-byte P-256 point');
  }

  const authSecret = Buffer.isBuffer(auth) ? auth : decodeBase64UrlStrict(auth);
  if (!authSecret || authSecret.length !== 16) {
    throw new Error('Subscription auth secret must be 16 bytes');
  }

  const plaintext = Buffer.isBuffer(payload)
    ? payload
    : Buffer.from(typeof payload === 'string' ? payload : JSON.stringify(payload ?? {}), 'utf8');

  const ecdh = crypto.createECDH('prime256v1');
  if (ephemeralPrivateKey) {
    ecdh.setPrivateKey(Buffer.from(ephemeralPrivateKey));
  } else {
    ecdh.generateKeys();
  }
  const asPublic = ecdh.getPublicKey();
  const ecdhSecret = ecdh.computeSecret(uaPublic);

  const saltBuf = salt ? Buffer.from(salt) : crypto.randomBytes(16);
  if (saltBuf.length !== 16) {
    throw new Error('Salt must be 16 bytes');
  }

  const keyInfo = Buffer.concat([Buffer.from('WebPush: info\0', 'utf8'), uaPublic, asPublic]);
  const ikm = Buffer.from(crypto.hkdfSync('sha256', ecdhSecret, authSecret, keyInfo, 32));

  const cekInfo = Buffer.from('Content-Encoding: aes128gcm\0', 'utf8');
  const cek = Buffer.from(crypto.hkdfSync('sha256', ikm, saltBuf, cekInfo, 16));

  const nonceInfo = Buffer.from('Content-Encoding: nonce\0', 'utf8');
  const nonce = Buffer.from(crypto.hkdfSync('sha256', ikm, saltBuf, nonceInfo, 12));

  const paddedPlaintext = Buffer.concat([plaintext, Buffer.from([0x02])]);
  const cipher = crypto.createCipheriv('aes-128-gcm', cek, nonce);
  const encrypted = Buffer.concat([cipher.update(paddedPlaintext), cipher.final()]);
  const authTag = cipher.getAuthTag();
  const ciphertext = Buffer.concat([encrypted, authTag]);

  const recordSize = Math.max(AES128GCM_DEFAULT_RECORD_SIZE, paddedPlaintext.length + 16);
  const header = Buffer.alloc(16 + 4 + 1 + asPublic.length);
  saltBuf.copy(header, 0);
  header.writeUInt32BE(recordSize, 16);
  header.writeUInt8(asPublic.length, 20);
  asPublic.copy(header, 21);

  return {
    body: Buffer.concat([header, ciphertext]),
    contentEncoding: 'aes128gcm',
    salt: saltBuf,
    serverPublicKey: asPublic,
    recordSize,
  };
}

function extractTitleSlugFromRoute(route) {
  if (typeof route !== 'string') {
    return null;
  }
  const clean = route.trim().split('?')[0].split('#')[0];
  const match = clean.match(/^\/(?:phim|title|watch)\/([^/]+)$/i);
  if (!match) {
    return null;
  }
  try {
    return decodeURIComponent(match[1]);
  } catch {
    return match[1];
  }
}

export function buildWebPushPayload(notification) {
  const route =
    typeof notification?.actionUrl === 'string' && notification.actionUrl.trim()
      ? notification.actionUrl.trim()
      : '/notifications';
  const type =
    typeof notification?.category === 'string' && notification.category.trim()
      ? notification.category.trim()
      : 'system';
  const titleSlug =
    typeof notification?.titleSlug === 'string' && notification.titleSlug.trim()
      ? notification.titleSlug.trim()
      : extractTitleSlugFromRoute(route);
  const tag = notification?.id ? `movie-${notification.id}` : `movie-${type}`;

  return {
    title: String(notification?.title || '').trim(),
    body: String(notification?.body || '').trim(),
    route,
    icon: '/icons/Icon-192.png',
    badge: '/icons/Icon-192.png',
    tag,
    data: {
      route,
      type,
      titleSlug,
    },
  };
}

export async function sendWebPushNotification({
  subscription,
  payload,
  vapidConfig = null,
  ttlSeconds = DEFAULT_PUSH_TTL_SECONDS,
  urgency = 'normal',
  timeoutMs = DEFAULT_PUSH_TIMEOUT_MS,
  fetchImpl = null,
}) {
  const resolvedVapid = resolveVapidConfig(vapidConfig);
  if (!resolvedVapid.publicKey || !resolvedVapid.privateKey) {
    return {
      ok: false,
      status: 0,
      expired: false,
      skipped: true,
      endpoint: subscription?.endpoint || null,
      error: 'VAPID keys not configured',
    };
  }

  const endpoint = typeof subscription?.endpoint === 'string' ? subscription.endpoint.trim() : '';
  const p256dh = subscription?.keys?.p256dh ?? subscription?.p256dh ?? '';
  const auth = subscription?.keys?.auth ?? subscription?.auth ?? '';
  if (!endpoint || !p256dh || !auth) {
    return {
      ok: false,
      status: 0,
      expired: false,
      endpoint,
      error: 'Invalid push subscription',
    };
  }

  const encrypted = encryptWebPushPayload({ payload, p256dh, auth });
  const vapidAuth = createVapidAuthorizationHeader({
    endpoint,
    publicKey: resolvedVapid.publicKey,
    privateKey: resolvedVapid.privateKey,
    subject: resolvedVapid.subject,
  });

  const safeTtl = Math.max(0, Number.parseInt(String(ttlSeconds), 10) || DEFAULT_PUSH_TTL_SECONDS);
  const { response } = await fetchWithSafeRedirects(endpoint, {
    method: 'POST',
    headers: {
      Authorization: vapidAuth.authorization,
      'Content-Encoding': encrypted.contentEncoding,
      'Content-Type': 'application/octet-stream',
      TTL: String(safeTtl),
      Urgency: urgency,
    },
    body: encrypted.body,
    timeoutMs,
    maxRedirects: 2,
    fetchImpl,
  });

  response.body?.cancel?.().catch(() => {});

  const expired = response.status === 404 || response.status === 410;
  return {
    ok: response.ok,
    status: response.status,
    expired,
    endpoint,
  };
}

export async function sendWebPushToSubscriptions(
  subscriptions,
  notificationPayload,
  {
    onExpired = null,
    concurrency = MAX_PUSH_CONCURRENCY,
    ttlSeconds = DEFAULT_PUSH_TTL_SECONDS,
    urgency = 'normal',
    vapidConfig = null,
    timeoutMs = DEFAULT_PUSH_TIMEOUT_MS,
    fetchImpl = null,
  } = {}
) {
  const list = Array.isArray(subscriptions) ? subscriptions.filter(Boolean) : [];
  if (list.length === 0) {
    return { attempted: 0, delivered: 0, expired: 0, failed: 0, results: [] };
  }

  const resolvedVapid = resolveVapidConfig(vapidConfig);
  if (!resolvedVapid.publicKey || !resolvedVapid.privateKey) {
    return { attempted: 0, delivered: 0, expired: 0, failed: 0, results: [] };
  }

  const limit = Math.max(1, Math.min(MAX_PUSH_CONCURRENCY, Number(concurrency) || MAX_PUSH_CONCURRENCY, list.length));
  const results = new Array(list.length);
  let cursor = 0;
  let delivered = 0;
  let expired = 0;
  let failed = 0;

  async function worker() {
    while (cursor < list.length) {
      const idx = cursor;
      cursor += 1;
      const sub = list[idx];
      try {
        const outcome = await sendWebPushNotification({
          subscription: sub,
          payload: notificationPayload,
          vapidConfig: resolvedVapid,
          ttlSeconds,
          urgency,
          timeoutMs,
          fetchImpl,
        });
        results[idx] = outcome;
        if (outcome.ok) {
          delivered += 1;
        } else if (outcome.expired) {
          expired += 1;
          if (typeof onExpired === 'function') {
            await Promise.resolve(onExpired(sub, outcome)).catch(() => {});
          }
        } else {
          failed += 1;
        }
      } catch (err) {
        failed += 1;
        results[idx] = {
          ok: false,
          status: 0,
          expired: false,
          endpoint: sub?.endpoint || null,
          error: err?.message || String(err),
        };
        logger.warn('web_push_delivery_error', {
          endpoint: sub?.endpoint || null,
          error: err?.message || String(err),
        });
      }
    }
  }

  await Promise.all(Array.from({ length: limit }, () => worker()));

  return {
    attempted: list.length,
    delivered,
    expired,
    failed,
    results,
  };
}

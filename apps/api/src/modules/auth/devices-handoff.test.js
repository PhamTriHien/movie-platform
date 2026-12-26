import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { exportJWK, generateKeyPair, SignJWT } from 'jose';
import { createApp } from '../../app.js';
import {
  _setRedisPubSubForTests,
  closeAllSseConnections,
  listOnlineDevices,
  subscribeUserEvents,
} from '../../common/events.bus.js';
import { resetRateLimitersForTests } from '../../common/security.middleware.js';
import { env } from '../../config/env.js';
import {
  clearDeviceHandoffsForTests,
  getDeviceHandoffRecord,
  isDeviceRevoked,
  registerUserDevice,
  revokeUserDevice,
  VALID_PLATFORMS,
} from './devices.service.js';
import { invalidateUserProfileCache } from './supabase-auth.middleware.js';

function createMockSseRes() {
  const listeners = new Map();
  return {
    headersSent: false,
    writableEnded: false,
    destroyed: false,
    headers: {},
    writes: [],
    setHeader(k, v) {
      this.headers[k.toLowerCase()] = String(v);
    },
    flushHeaders() {
      this.headersSent = true;
    },
    write(chunk) {
      this.writes.push(String(chunk));
      return true;
    },
    end() {
      this.writableEnded = true;
      for (const fn of Array.from(listeners.get('close') || [])) fn();
    },
    on(evt, fn) {
      if (!listeners.has(evt)) listeners.set(evt, new Set());
      listeners.get(evt).add(fn);
    },
    off(evt, fn) {
      listeners.get(evt)?.delete(fn);
    },
  };
}

function parseLastEvent(res) {
  const raw = res.writes.at(-1) || '';
  const result = { id: null, event: null, data: null };
  for (const line of raw.trim().split('\n')) {
    if (line.startsWith('id:')) result.id = line.slice(3).trim();
    else if (line.startsWith('event:')) result.event = line.slice(6).trim();
    else if (line.startsWith('data:')) result.data = JSON.parse(line.slice(5).trim());
  }
  return result;
}

test('Device Handoff & Remote Cast control plane supports expanded platforms, online presence merge, targeted handoff, and owner-only remote commands', async () => {
  const originalFetch = globalThis.fetch;
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalRest = env.supabaseRestEnabled;
  const originalUrl = env.supabaseUrl;
  const originalAud = env.supabaseJwtAud;

  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'devices-handoff-test-'));
  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;

  closeAllSseConnections();
  clearDeviceHandoffsForTests();
  resetRateLimitersForTests();
  invalidateUserProfileCache();

  const { publicKey, privateKey } = await generateKeyPair('ES256');
  const jwk = await exportJWK(publicKey);
  jwk.kid = 'handoff-test-key';
  jwk.alg = 'ES256';
  jwk.use = 'sig';

  const testSupabaseUrl = 'https://handoff-test.supabase.test';
  env.supabaseUrl = testSupabaseUrl;
  env.supabaseJwtAud = 'authenticated';

  const signJwt = (sub) =>
    new SignJWT({ email: `${sub}@example.com`, app_metadata: { role: 'viewer' } })
      .setProtectedHeader({ alg: 'ES256', kid: 'handoff-test-key' })
      .setSubject(sub)
      .setIssuer(`${testSupabaseUrl}/auth/v1`)
      .setAudience('authenticated')
      .setExpirationTime('10m')
      .sign(privateKey);

  const tokenA = await signJwt('handoff-user-a');
  const tokenB = await signJwt('handoff-user-b');

  globalThis.fetch = async (url, init) => {
    const parsed = new URL(String(url));
    if (parsed.origin === testSupabaseUrl && parsed.pathname === '/auth/v1/.well-known/jwks.json') {
      return new Response(JSON.stringify({ keys: [jwk] }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      });
    }
    return originalFetch(url, init);
  };

  const app = createApp();
  const server = http.createServer(app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}`;

  try {
    // 1. Expanded VALID_PLATFORMS
    for (const expected of ['web', 'android', 'ios', 'windows', 'macos', 'linux', 'desktop', 'tv', 'android_tv']) {
      assert.equal(VALID_PLATFORMS.has(expected), true, `Missing platform ${expected}`);
    }

    const iosReg = await originalFetch(`${baseUrl}/v1/devices/register`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${tokenA}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        deviceFingerprint: 'fp-iphone-16',
        platform: 'ios',
        deviceName: 'iPhone 16 Pro',
      }),
    });
    assert.equal(iosReg.status, 200);
    const iosDevice = await iosReg.json();
    assert.equal(iosDevice.platform, 'ios');

    const tvDevice = await registerUserDevice({
      userId: 'handoff-user-a',
      deviceFingerprint: 'fp-living-room-tv',
      platform: 'android_tv',
      deviceName: 'Sony Bravia TV',
    });
    assert.equal(tvDevice.platform, 'android_tv');

    const desktopDevice = await registerUserDevice({
      userId: 'handoff-user-a',
      deviceFingerprint: 'fp-workstation',
      platform: 'desktop',
      deviceName: 'Studio Desktop',
    });
    assert.equal(desktopDevice.platform, 'desktop');

    const revokedDevice = await registerUserDevice({
      userId: 'handoff-user-a',
      deviceFingerprint: 'fp-revoked-tv',
      platform: 'tv',
      deviceName: 'Old TV',
    });
    await revokeUserDevice({ userId: 'handoff-user-a', deviceId: revokedDevice.id });

    // Connect live SSE streams for TV and an unregistered web tab; workstation stays offline
    const tvSse = createMockSseRes();
    const webTabSse = createMockSseRes();
    const userBSse = createMockSseRes();
    subscribeUserEvents('handoff-user-a', tvSse, {
      deviceId: 'fp-living-room-tv',
      deviceName: 'Sony Bravia TV',
      platform: 'android_tv',
    });
    subscribeUserEvents('handoff-user-a', webTabSse, {
      deviceId: 'fp-browser-tab',
      deviceName: 'Edge Browser',
      platform: 'web',
    });
    subscribeUserEvents('handoff-user-b', userBSse, {
      deviceId: 'fp-living-room-tv',
      deviceName: 'User B TV',
      platform: 'android_tv',
    });

    // 2. GET /v1/devices/online merges registered + live SSE presence, excludes revoked
    const onlineRes = await originalFetch(`${baseUrl}/v1/devices/online`, {
      headers: { Authorization: `Bearer ${tokenA}` },
    });
    assert.equal(onlineRes.status, 200);
    const onlineBody = await onlineRes.json();
    assert.ok(Array.isArray(onlineBody.items));
    assert.equal(onlineBody.items.some((d) => d.deviceId === 'fp-revoked-tv'), false);

    const tvOnline = onlineBody.items.find((d) => d.deviceId === 'fp-living-room-tv');
    const desktopOnline = onlineBody.items.find((d) => d.deviceId === 'fp-workstation');
    const browserOnline = onlineBody.items.find((d) => d.deviceId === 'fp-browser-tab');
    assert.equal(tvOnline.isOnline, true);
    assert.equal(tvOnline.platform, 'android_tv');
    assert.ok(tvOnline.connectedAt);
    assert.equal(desktopOnline.isOnline, false);
    assert.equal(desktopOnline.connectedAt, null);
    assert.equal(browserOnline.isOnline, true);
    assert.equal(browserOnline.platform, 'web');

    // 3. POST /v1/devices/handoff validation & targeted delivery
    const badHandoff = await originalFetch(`${baseUrl}/v1/devices/handoff`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${tokenA}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ targetDeviceId: 'fp-living-room-tv' }),
    });
    assert.equal(badHandoff.status, 400);

    const handoffRes = await originalFetch(`${baseUrl}/v1/devices/handoff`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${tokenA}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        targetDeviceId: 'fp-living-room-tv',
        titleSlug: 'inception-2010',
        titleName: 'Inception',
        episodeId: 'ep-full',
        episodeLabel: 'Full HD',
        sourceId: 'srv-1',
        positionSeconds: 1842.5,
        durationSeconds: 8880,
        isPlaying: true,
        playbackSpeed: 1.25,
        subtitleLanguage: 'vi',
        aiDubVoice: 'female',
        senderDeviceId: 'fp-iphone-16',
        senderDeviceName: 'iPhone 16 Pro',
      }),
    });
    assert.equal(handoffRes.status, 200);
    const handoffBody = await handoffRes.json();
    assert.equal(typeof handoffBody.handoffId, 'string');
    assert.equal(handoffBody.targetDeviceId, 'fp-living-room-tv');
    assert.equal(handoffBody.delivered, 1);
    assert.equal(handoffBody.online, true);
    assert.equal(handoffBody.expiresInSeconds, 60);

    // Stored record is scoped to owner
    assert.ok(getDeviceHandoffRecord('handoff-user-a', handoffBody.handoffId));
    assert.equal(getDeviceHandoffRecord('handoff-user-b', handoffBody.handoffId), null);

    // Delivered ONLY to User A's TV, not Web tab, not User B
    assert.equal(tvSse.writes.length, 2);
    assert.equal(webTabSse.writes.length, 1);
    assert.equal(userBSse.writes.length, 1);
    const tvHandoffEvt = parseLastEvent(tvSse);
    assert.equal(tvHandoffEvt.event, 'playback_handoff');
    assert.equal(tvHandoffEvt.data.handoffId, handoffBody.handoffId);
    assert.equal(tvHandoffEvt.data.titleSlug, 'inception-2010');
    assert.equal(tvHandoffEvt.data.positionSeconds, 1842.5);
    assert.equal(tvHandoffEvt.data.playbackSpeed, 1.25);
    assert.equal(tvHandoffEvt.data.aiDubVoice, 'female');
    assert.equal(tvHandoffEvt.data.senderDeviceName, 'iPhone 16 Pro');

    // Offline device returns delivered: 0, online: false
    const offlineHandoffRes = await originalFetch(`${baseUrl}/v1/devices/handoff`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${tokenA}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        targetDeviceId: 'fp-workstation',
        titleSlug: 'inception-2010',
      }),
    });
    assert.equal(offlineHandoffRes.status, 200);
    const offlineHandoff = await offlineHandoffRes.json();
    assert.equal(offlineHandoff.delivered, 0);
    assert.equal(offlineHandoff.online, false);

    // Revoked device rejected with 403 by fingerprint AND by device UUID
    const revokedHandoffRes = await originalFetch(`${baseUrl}/v1/devices/handoff`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${tokenA}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        targetDeviceId: 'fp-revoked-tv',
        titleSlug: 'inception-2010',
      }),
    });
    assert.equal(revokedHandoffRes.status, 403);

    assert.equal(
      await isDeviceRevoked({ userId: 'handoff-user-a', deviceFingerprint: revokedDevice.id }),
      true
    );
    const revokedUuidHandoffRes = await originalFetch(`${baseUrl}/v1/devices/handoff`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${tokenA}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        targetDeviceId: revokedDevice.id,
        titleSlug: 'inception-2010',
      }),
    });
    assert.equal(revokedUuidHandoffRes.status, 403);

    const revokedUuidCmdRes = await originalFetch(
      `${baseUrl}/v1/devices/${revokedDevice.id}/remote-command`,
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${tokenA}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ command: 'pause' }),
      }
    );
    assert.equal(revokedUuidCmdRes.status, 403);

    // 4. POST /v1/devices/:deviceId/remote-command validation & owner-only isolation
    const invalidCmdRes = await originalFetch(
      `${baseUrl}/v1/devices/fp-living-room-tv/remote-command`,
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${tokenA}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ command: 'format_disk' }),
      }
    );
    assert.equal(invalidCmdRes.status, 400);

    const invalidSeekRes = await originalFetch(
      `${baseUrl}/v1/devices/fp-living-room-tv/remote-command`,
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${tokenA}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ command: 'seek', value: -5 }),
      }
    );
    assert.equal(invalidSeekRes.status, 400);

    const validCmdRes = await originalFetch(
      `${baseUrl}/v1/devices/fp-living-room-tv/remote-command`,
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${tokenA}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          command: 'seek_delta',
          value: 15,
          senderDeviceId: 'fp-iphone-16',
          senderDeviceName: 'iPhone 16 Pro',
        }),
      }
    );
    assert.equal(validCmdRes.status, 200);
    const cmdBody = await validCmdRes.json();
    assert.deepEqual(cmdBody, {
      deviceId: 'fp-living-room-tv',
      command: 'seek_delta',
      delivered: 1,
    });
    const tvCmdEvt = parseLastEvent(tvSse);
    assert.equal(tvCmdEvt.event, 'remote_command');
    assert.equal(tvCmdEvt.data.command, 'seek_delta');
    assert.equal(tvCmdEvt.data.value, 15);
    assert.equal(tvCmdEvt.data.senderDeviceName, 'iPhone 16 Pro');

    // Transport commands strip arbitrary value objects before SSE/Redis publication
    const transportObjCmdRes = await originalFetch(
      `${baseUrl}/v1/devices/fp-living-room-tv/remote-command`,
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${tokenA}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          command: 'pause',
          value: { malicious: true, nested: [1, 2, 3] },
        }),
      }
    );
    assert.equal(transportObjCmdRes.status, 200);
    const pauseEvt = parseLastEvent(tvSse);
    assert.equal(pauseEvt.event, 'remote_command');
    assert.equal(pauseEvt.data.command, 'pause');
    assert.equal(pauseEvt.data.value, null);

    // Boolean/empty values rejected for numeric commands
    const badVolumeRes = await originalFetch(
      `${baseUrl}/v1/devices/fp-living-room-tv/remote-command`,
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${tokenA}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ command: 'volume', value: '' }),
      }
    );
    assert.equal(badVolumeRes.status, 400);

    // Cross-user isolation: User B sending remote command to same deviceId only reaches User B's TV, never User A's TV
    const tvWritesBefore = tvSse.writes.length;
    const userBCmdRes = await originalFetch(
      `${baseUrl}/v1/devices/fp-living-room-tv/remote-command`,
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${tokenB}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ command: 'pause' }),
      }
    );
    assert.equal(userBCmdRes.status, 200);
    assert.equal(tvSse.writes.length, tvWritesBefore);
    assert.equal(userBSse.writes.length, 2);
    assert.equal(parseLastEvent(userBSse).data.command, 'pause');

    // Revoking an active device immediately closes its SSE streams (by fingerprint and by UUID)
    const tvUuidSse = createMockSseRes();
    subscribeUserEvents('handoff-user-a', tvUuidSse, {
      deviceId: tvDevice.id,
      deviceName: 'Sony Bravia UUID Stream',
      platform: 'android_tv',
    });
    assert.equal(tvSse.writableEnded, false);
    assert.equal(tvUuidSse.writableEnded, false);

    const revokeRes = await originalFetch(`${baseUrl}/v1/devices/${tvDevice.id}`, {
      method: 'DELETE',
      headers: { Authorization: `Bearer ${tokenA}` },
    });
    assert.equal(revokeRes.status, 200);
    assert.equal(tvSse.writableEnded, true);
    assert.equal(tvUuidSse.writableEnded, true);
    assert.equal(webTabSse.writableEnded, false);
    assert.equal(userBSse.writableEnded, false);
    assert.equal(
      listOnlineDevices('handoff-user-a').some(
        (d) => d.deviceId === 'fp-living-room-tv' || d.deviceId === tvDevice.id
      ),
      false
    );

    // Async closeAllSseConnections awaits Redis pub/sub client shutdown
    let pubQuitResolved = false;
    let subQuitResolved = false;
    _setRedisPubSubForTests({
      pub: {
        publish: async () => {},
        quit: async () => {
          await new Promise((resolve) => setTimeout(resolve, 15));
          pubQuitResolved = true;
        },
      },
      sub: {
        on() {},
        subscribe: async () => {},
        unsubscribe: async () => {},
        quit: async () => {
          await new Promise((resolve) => setTimeout(resolve, 15));
          subQuitResolved = true;
        },
      },
    });
    await closeAllSseConnections();
    assert.equal(pubQuitResolved, true);
    assert.equal(subQuitResolved, true);
    _setRedisPubSubForTests(null);
  } finally {
    _setRedisPubSubForTests(null);
    await closeAllSseConnections();
    clearDeviceHandoffsForTests();
    await new Promise((resolve) => server.close(resolve));
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalRest;
    env.supabaseUrl = originalUrl;
    env.supabaseJwtAud = originalAud;
    invalidateUserProfileCache();
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

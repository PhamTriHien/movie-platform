import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import fs from 'node:fs/promises';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { exportJWK, generateKeyPair, SignJWT } from 'jose';
import { createApp } from '../../app.js';
import {
  RENEW_LEASE_LUA,
  getDelJson,
  renewLease,
  setRedisClientForTests,
} from '../../cache/redis.js';
import {
  _setRedisPubSubForTests,
  broadcastSystemEvent,
  closeAllSseConnections,
  disconnectUserDeviceStreams,
  getDevicePlaybackState,
  listOnlineDevices,
  listOnlineDevicesAsync,
  subscribeUserEvents,
  updateDevicePlaybackState,
} from '../../common/events.bus.js';
import { resetRateLimitersForTests } from '../../common/security.middleware.js';
import { env } from '../../config/env.js';
import {
  claimDeviceHandoff,
  clearDeviceHandoffsForTests,
  createDevicePlaybackHandoff,
  getDeviceHandoff,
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
    const tvCmdEvt = parseLastEvent(tvSse);
    assert.equal(typeof cmdBody.commandId, 'string');
    assert.equal(cmdBody.commandId, tvCmdEvt.data.commandId);
    assert.equal(cmdBody.deviceId, 'fp-living-room-tv');
    assert.equal(cmdBody.command, 'seek_delta');
    assert.equal(cmdBody.delivered, 1);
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

    // 5. GET /v1/devices/handoff/:handoffId & one-time POST /v1/devices/handoff/:handoffId/claim
    const getHandoffOtherUser = await originalFetch(
      `${baseUrl}/v1/devices/handoff/${encodeURIComponent(handoffBody.handoffId)}`,
      { headers: { Authorization: `Bearer ${tokenB}` } }
    );
    assert.equal(getHandoffOtherUser.status, 404);

    const getHandoffRes = await originalFetch(
      `${baseUrl}/v1/devices/handoff/${encodeURIComponent(handoffBody.handoffId)}`,
      { headers: { Authorization: `Bearer ${tokenA}` } }
    );
    assert.equal(getHandoffRes.status, 200);
    const fetchedHandoff = await getHandoffRes.json();
    assert.equal(fetchedHandoff.handoffId, handoffBody.handoffId);
    assert.equal(fetchedHandoff.titleSlug, 'inception-2010');
    assert.equal(fetchedHandoff.positionSeconds, 1842.5);

    const claimFirstRes = await originalFetch(
      `${baseUrl}/v1/devices/handoff/${encodeURIComponent(handoffBody.handoffId)}/claim`,
      { method: 'POST', headers: { Authorization: `Bearer ${tokenA}` } }
    );
    assert.equal(claimFirstRes.status, 200);
    const claimedBody = await claimFirstRes.json();
    assert.equal(claimedBody.claimed, true);
    assert.ok(claimedBody.claimedAt);
    assert.equal(claimedBody.titleSlug, 'inception-2010');

    const claimSecondRes = await originalFetch(
      `${baseUrl}/v1/devices/handoff/${encodeURIComponent(handoffBody.handoffId)}/claim`,
      { method: 'POST', headers: { Authorization: `Bearer ${tokenA}` } }
    );
    assert.equal(claimSecondRes.status, 404);

    const getAfterClaimRes = await originalFetch(
      `${baseUrl}/v1/devices/handoff/${encodeURIComponent(handoffBody.handoffId)}`,
      { headers: { Authorization: `Bearer ${tokenA}` } }
    );
    assert.equal(getAfterClaimRes.status, 404);

    // 6. POST /v1/devices/:deviceId/playback-state updates online playbackState and broadcasts to OTHER devices only
    const phoneSse = createMockSseRes();
    subscribeUserEvents('handoff-user-a', phoneSse, {
      deviceId: 'fp-iphone-16',
      deviceName: 'iPhone 16 Pro',
      platform: 'ios',
    });

    const badStateRes = await originalFetch(
      `${baseUrl}/v1/devices/fp-living-room-tv/playback-state`,
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${tokenA}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ positionSeconds: -10, isPlaying: true }),
      }
    );
    assert.equal(badStateRes.status, 400);

    const badVolumeStateRes = await originalFetch(
      `${baseUrl}/v1/devices/fp-living-room-tv/playback-state`,
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${tokenA}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ positionSeconds: 10, isPlaying: true, volume: '' }),
      }
    );
    assert.equal(badVolumeStateRes.status, 400);

    const tvWritesBeforeState = tvSse.writes.length;
    const tvUuidWritesBeforeState = tvUuidSse.writes.length;
    const phoneWritesBeforeState = phoneSse.writes.length;
    const webWritesBeforeState = webTabSse.writes.length;
    const userBWritesBeforeState = userBSse.writes.length;

    const playbackStateRes = await originalFetch(
      `${baseUrl}/v1/devices/fp-living-room-tv/playback-state`,
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${tokenA}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          titleSlug: 'inception-2010',
          titleName: 'Inception',
          episodeId: 'ep-full',
          episodeLabel: 'Full HD',
          positionSeconds: 1920.25,
          durationSeconds: 8880,
          isPlaying: true,
          volume: 75,
        }),
      }
    );
    assert.equal(playbackStateRes.status, 200);
    const playbackStateBody = await playbackStateRes.json();
    assert.equal(playbackStateBody.deviceId, 'fp-living-room-tv');
    assert.equal(playbackStateBody.delivered, 2);
    assert.equal(playbackStateBody.playbackState.titleSlug, 'inception-2010');
    assert.equal(playbackStateBody.playbackState.positionSeconds, 1920.25);
    assert.equal(playbackStateBody.playbackState.isPlaying, true);
    assert.equal(playbackStateBody.playbackState.volume, 75);
    assert.ok(playbackStateBody.playbackState.updatedAt);

    // Neither TV stream nor User B receives TV's own telemetry; Phone and Web tab DO receive it
    assert.equal(tvSse.writes.length, tvWritesBeforeState);
    assert.equal(tvUuidSse.writes.length, tvUuidWritesBeforeState);
    assert.equal(userBSse.writes.length, userBWritesBeforeState);
    assert.equal(phoneSse.writes.length, phoneWritesBeforeState + 1);
    assert.equal(webTabSse.writes.length, webWritesBeforeState + 1);
    const phoneStateEvt = parseLastEvent(phoneSse);
    assert.equal(phoneStateEvt.event, 'device_playback_state');
    assert.equal(phoneStateEvt.data.deviceId, 'fp-living-room-tv');
    assert.equal(phoneStateEvt.data.positionSeconds, 1920.25);
    assert.equal(phoneStateEvt.data.volume, 75);

    const storedPb = getDevicePlaybackState('handoff-user-a', 'fp-living-room-tv');
    assert.equal(storedPb.titleSlug, 'inception-2010');
    assert.equal(storedPb.positionSeconds, 1920.25);

    // GET /v1/devices/online returns live playbackState on TV and null on offline workstation
    const onlineWithPbRes = await originalFetch(`${baseUrl}/v1/devices/online`, {
      headers: { Authorization: `Bearer ${tokenA}` },
    });
    assert.equal(onlineWithPbRes.status, 200);
    const onlineWithPbBody = await onlineWithPbRes.json();
    const tvWithPb = onlineWithPbBody.items.find((d) => d.deviceId === 'fp-living-room-tv');
    const desktopWithPb = onlineWithPbBody.items.find((d) => d.deviceId === 'fp-workstation');
    assert.equal(tvWithPb.playbackState.titleSlug, 'inception-2010');
    assert.equal(tvWithPb.playbackState.positionSeconds, 1920.25);
    assert.equal(tvWithPb.playbackState.isPlaying, true);
    assert.equal(tvWithPb.playbackState.volume, 75);
    assert.equal(desktopWithPb.playbackState, null);

    // 7. POST /v1/devices/:deviceId/remote-ack forwards remote_command_ack back to controlling device
    const badAckRes = await originalFetch(
      `${baseUrl}/v1/devices/fp-living-room-tv/remote-ack`,
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${tokenA}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ command: 'pause', ok: 'yes' }),
      }
    );
    assert.equal(badAckRes.status, 400);

    const ackViaTargetRes = await originalFetch(
      `${baseUrl}/v1/devices/fp-living-room-tv/remote-ack`,
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${tokenA}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          targetDeviceId: 'fp-iphone-16',
          commandId: 'cmd-123',
          command: 'seek_delta',
          ok: true,
          positionSeconds: 1935.5,
          isPlaying: true,
          volume: 75,
        }),
      }
    );
    assert.equal(ackViaTargetRes.status, 200);
    const ackViaTargetBody = await ackViaTargetRes.json();
    assert.equal(ackViaTargetBody.deviceId, 'fp-iphone-16');
    assert.equal(ackViaTargetBody.responderDeviceId, 'fp-living-room-tv');
    assert.equal(ackViaTargetBody.command, 'seek_delta');
    assert.equal(ackViaTargetBody.ok, true);
    assert.equal(ackViaTargetBody.delivered, 1);
    const phoneAckEvt = parseLastEvent(phoneSse);
    assert.equal(phoneAckEvt.event, 'remote_command_ack');
    assert.equal(phoneAckEvt.data.commandId, 'cmd-123');
    assert.equal(phoneAckEvt.data.command, 'seek_delta');
    assert.equal(phoneAckEvt.data.ok, true);
    assert.equal(phoneAckEvt.data.positionSeconds, 1935.5);
    assert.equal(phoneAckEvt.data.isPlaying, true);
    assert.equal(phoneAckEvt.data.volume, 75);

    const ackErrorDirectRes = await originalFetch(
      `${baseUrl}/v1/devices/fp-iphone-16/remote-ack`,
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${tokenA}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          responderDeviceId: 'fp-living-room-tv',
          command: 'next_episode',
          ok: false,
          error: 'No next episode available',
        }),
      }
    );
    assert.equal(ackErrorDirectRes.status, 200);
    const phoneErrAckEvt = parseLastEvent(phoneSse);
    assert.equal(phoneErrAckEvt.event, 'remote_command_ack');
    assert.equal(phoneErrAckEvt.data.ok, false);
    assert.equal(phoneErrAckEvt.data.error, 'No next episode available');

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

    // 8. Multi-instance Redis presence hash (sse:presence:<userId>) & Redis-backed handoff atomic claim
    const fakeRedisKv = new Map();
    const fakeRedisHashes = new Map();
    const fakeRedis = {
      async get(key) {
        return fakeRedisKv.has(key) ? fakeRedisKv.get(key) : null;
      },
      async set(key, val) {
        fakeRedisKv.set(key, val);
        return 'OK';
      },
      async del(...keys) {
        let removed = 0;
        for (const k of keys) {
          if (fakeRedisKv.delete(k)) removed += 1;
        }
        return removed;
      },
      async hset(key, field, val) {
        if (!fakeRedisHashes.has(key)) fakeRedisHashes.set(key, new Map());
        fakeRedisHashes.get(key).set(field, val);
        return 1;
      },
      async hgetall(key) {
        const m = fakeRedisHashes.get(key);
        if (!m) return {};
        return Object.fromEntries(m.entries());
      },
      async hdel(key, ...fields) {
        const m = fakeRedisHashes.get(key);
        if (!m) return 0;
        let removed = 0;
        for (const f of fields) {
          if (m.delete(f)) removed += 1;
        }
        return removed;
      },
      async expire() {
        return 1;
      },
      async publish() {
        return 1;
      },
    };

    setRedisClientForTests(fakeRedis);
    _setRedisPubSubForTests({ pub: fakeRedis, sub: { on() {}, subscribe: async () => {}, unsubscribe: async () => {} } });

    // Seed a remote API instance presence entry into sse:presence:handoff-user-a
    await fakeRedis.hset(
      'sse:presence:handoff-user-a',
      'conn:remote-api-2:fp-remote-apple-tv',
      JSON.stringify({
        kind: 'connection',
        instanceId: 'remote-api-2',
        deviceId: 'fp-remote-apple-tv',
        deviceName: 'Bedroom Apple TV',
        platform: 'tv',
        connectedAt: '2026-12-26T16:00:00.000Z',
        lastSeenAt: '2026-12-26T16:05:00.000Z',
        connectionCount: 1,
        playbackState: {
          titleSlug: 'dune-part-two',
          titleName: 'Dune: Part Two',
          episodeId: 'ep-1',
          episodeLabel: 'Full',
          positionSeconds: 420,
          durationSeconds: 9960,
          isPlaying: true,
          volume: 80,
          updatedAt: '2026-12-26T16:05:00.000Z',
        },
        expiresAtMs: Date.now() + 60_000,
      })
    );

    const multiInstanceDevices = await listOnlineDevicesAsync('handoff-user-a');
    const remoteTv = multiInstanceDevices.find((d) => d.deviceId === 'fp-remote-apple-tv');
    assert.ok(remoteTv);
    assert.equal(remoteTv.deviceName, 'Bedroom Apple TV');
    assert.equal(remoteTv.playbackState.titleSlug, 'dune-part-two');
    assert.equal(remoteTv.playbackState.positionSeconds, 420);

    // Redis-backed handoff claim works even after local handoffStore is cleared (simulating replica failover)
    const redisHandoffRes = await originalFetch(`${baseUrl}/v1/devices/handoff`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${tokenA}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        targetDeviceId: 'fp-remote-apple-tv',
        titleSlug: 'dune-part-two',
        positionSeconds: 512,
      }),
    });
    assert.equal(redisHandoffRes.status, 200);
    const redisHandoffBody = await redisHandoffRes.json();
    assert.ok(fakeRedisKv.has(`handoff:handoff-user-a:${redisHandoffBody.handoffId}`));

    // Clear local in-memory handoff map so GET and CLAIM must serve from Redis
    clearDeviceHandoffsForTests();
    const redisGetRes = await originalFetch(
      `${baseUrl}/v1/devices/handoff/${encodeURIComponent(redisHandoffBody.handoffId)}`,
      { headers: { Authorization: `Bearer ${tokenA}` } }
    );
    assert.equal(redisGetRes.status, 200);
    assert.equal((await redisGetRes.json()).positionSeconds, 512);

    const [claimRace1, claimRace2] = await Promise.all([
      originalFetch(
        `${baseUrl}/v1/devices/handoff/${encodeURIComponent(redisHandoffBody.handoffId)}/claim`,
        { method: 'POST', headers: { Authorization: `Bearer ${tokenA}` } }
      ),
      originalFetch(
        `${baseUrl}/v1/devices/handoff/${encodeURIComponent(redisHandoffBody.handoffId)}/claim`,
        { method: 'POST', headers: { Authorization: `Bearer ${tokenA}` } }
      ),
    ]);
    const raceStatuses = [claimRace1.status, claimRace2.status].sort((a, b) => a - b);
    assert.deepEqual(raceStatuses, [200, 404]);
    assert.equal(fakeRedisKv.has(`handoff:handoff-user-a:${redisHandoffBody.handoffId}`), false);

    setRedisClientForTests(null);
    _setRedisPubSubForTests(null);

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
    setRedisClientForTests(null);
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

test('claimDeviceHandoff uses atomic getDelJson without falling back to local store on Redis miss, and redis.js renewLease refreshes payload', async () => {
  const kv = new Map();
  let getdelCalls = 0;
  let evalCalls = 0;

  const atomicRedis = {
    async set(key, value) {
      kv.set(key, value);
      return 'OK';
    },
    async get(key) {
      return kv.has(key) ? kv.get(key) : null;
    },
    async getdel(key) {
      getdelCalls += 1;
      const val = kv.has(key) ? kv.get(key) : null;
      kv.delete(key);
      return val;
    },
    async del(key) {
      return kv.delete(key) ? 1 : 0;
    },
    async eval(script, numKeys, ...rest) {
      evalCalls += 1;
      if (script === RENEW_LEASE_LUA) {
        const keys = rest.slice(0, numKeys);
        const args = rest.slice(numKeys);
        if (args[5]) {
          kv.set(keys[1], args[5]);
        }
        return 1;
      }
      const key = rest[0];
      const val = kv.has(key) ? kv.get(key) : null;
      kv.delete(key);
      return val;
    },
  };

  setRedisClientForTests(atomicRedis);
  clearDeviceHandoffsForTests();

  try {
    const created = await createDevicePlaybackHandoff({
      userId: 'u-atomic-1',
      targetDeviceId: 'dev-tv-1',
      titleSlug: 'interstellar',
      positionSeconds: 300,
    });
    assert.ok(getDeviceHandoffRecord('u-atomic-1', created.handoffId));

    // Simulate another instance already claiming/deleting the key from Redis while local handoffStore still holds it
    kv.delete(`handoff:u-atomic-1:${created.handoffId}`);
    await assert.rejects(
      () => getDeviceHandoff('u-atomic-1', created.handoffId),
      (err) => err?.statusCode === 404
    );

    // Recreate so local store has it again, delete in Redis, verify claimDeviceHandoff does NOT fall through to local store
    const created2 = await createDevicePlaybackHandoff({
      userId: 'u-atomic-1',
      targetDeviceId: 'dev-tv-1',
      titleSlug: 'interstellar',
      positionSeconds: 450,
    });
    kv.delete(`handoff:u-atomic-1:${created2.handoffId}`);
    await assert.rejects(
      () => claimDeviceHandoff('u-atomic-1', created2.handoffId),
      (err) => err?.statusCode === 404
    );
    assert.equal(getdelCalls, 1);

    // Verify Lua fallback when older Redis throws ERR unknown command 'getdel'
    kv.set('test:lua-key', JSON.stringify({ hello: 'world' }));
    atomicRedis.getdel = async () => {
      throw new Error("ERR unknown command 'getdel'");
    };
    const luaRes = await getDelJson('test:lua-key');
    assert.deepEqual(luaRes, { hello: 'world' });
    assert.equal(kv.has('test:lua-key'), false);
    assert.ok(evalCalls >= 1);

    // Verify renewLease optional sessionPayload updates KEYS[2] while backward-compatible when omitted
    const renewed = await renewLease({
      userId: 'u-atomic-1',
      sessionId: 'sess-payload-1',
      ttlSeconds: 120,
      deviceId: 'dev-tv-1',
      sessionPayload: { sessionId: 'sess-payload-1', positionSeconds: 777, isPlaying: true },
    });
    assert.equal(renewed, true);
    assert.deepEqual(JSON.parse(kv.get('playback:session:sess-payload-1')), {
      sessionId: 'sess-payload-1',
      positionSeconds: 777,
      isPlaying: true,
    });
  } finally {
    setRedisClientForTests(null);
    clearDeviceHandoffsForTests();
  }
});

test('events.bus handles multi-instance __disconnect_device, __system_broadcast, conditional playback presence cleanup, and monotonic IDs', async () => {
  await closeAllSseConnections();

  const published = [];
  const hashes = new Map();
  const fakeSub = new EventEmitter();
  fakeSub.subscribe = async () => {};
  fakeSub.unsubscribe = async () => {};
  const fakePub = {
    async publish(channel, msg) {
      published.push({ channel, msg: JSON.parse(msg) });
    },
    async hset(key, field, val) {
      if (!hashes.has(key)) hashes.set(key, new Map());
      hashes.get(key).set(field, val);
    },
    async hgetall(key) {
      const m = hashes.get(key);
      return m ? Object.fromEntries(m.entries()) : {};
    },
    async hdel(key, ...fields) {
      const m = hashes.get(key);
      if (!m) return 0;
      let removed = 0;
      for (const f of fields) {
        if (m.delete(f)) removed += 1;
      }
      return removed;
    },
    async expire() {
      return 1;
    },
  };

  _setRedisPubSubForTests({ pub: fakePub, sub: fakeSub });

  try {
    // broadcastSystemEvent publishes __system_broadcast even when 0 local streams are connected
    const zeroLocal = broadcastSystemEvent('notification', { id: 'bc-zero', title: 'Alert' });
    assert.equal(zeroLocal, 0);
    assert.ok(
      published.some(
        (p) =>
          p.channel === 'sse:system:broadcast' &&
          p.msg.control === '__system_broadcast' &&
          p.msg.payload.id === 'bc-zero'
      )
    );

    const res = createMockSseRes();
    const unsub = subscribeUserEvents('u-multi-1', res, {
      deviceId: 'dev-shared',
      deviceName: 'Shared TV',
      platform: 'tv',
    });
    updateDevicePlaybackState('u-multi-1', 'dev-shared', {
      titleSlug: 'dune-2',
      positionSeconds: 120,
      isPlaying: true,
    });

    // Simulate a second API instance still connected for the same deviceId
    await fakePub.hset(
      'sse:presence:u-multi-1',
      'conn:remote-instance-99:dev-shared',
      JSON.stringify({
        kind: 'connection',
        instanceId: 'remote-instance-99',
        deviceId: 'dev-shared',
        expiresAtMs: Date.now() + 60_000,
      })
    );

    // Closing local connection must NOT delete playback:dev-shared while remote conn remains
    unsub();
    await new Promise((resolve) => setTimeout(resolve, 20));
    assert.equal(hashes.get('sse:presence:u-multi-1').has('playback:dev-shared'), true);

    // Remove remote conn, connect and disconnect locally -> playback:dev-shared IS cleaned up
    await fakePub.hdel('sse:presence:u-multi-1', 'conn:remote-instance-99:dev-shared');
    const res2 = createMockSseRes();
    const unsub2 = subscribeUserEvents('u-multi-1', res2, {
      deviceId: 'dev-shared',
      deviceName: 'Shared TV',
      platform: 'tv',
    });
    unsub2();
    await new Promise((resolve) => setTimeout(resolve, 20));
    assert.equal(hashes.get('sse:presence:u-multi-1').has('playback:dev-shared'), false);

    // Remote __system_broadcast delivers to connected local users with monotonic Date.now()*1000 IDs
    const res3 = createMockSseRes();
    subscribeUserEvents('u-multi-2', res3, { deviceId: 'dev-remote-kill', platform: 'web' });
    fakeSub.emit(
      'message',
      'sse:system:broadcast',
      JSON.stringify({
        instanceId: 'other-replica',
        control: '__system_broadcast',
        eventType: '__system_broadcast',
        broadcastEventType: 'notification',
        payload: { id: 'bc-remote', title: 'Remote Broadcast' },
      })
    );
    const evt = parseLastEvent(res3);
    assert.equal(evt.event, 'notification');
    assert.equal(evt.data.id, 'bc-remote');
    assert.ok(Number(evt.id) >= 1_700_000_000_000_000);

    // Remote __disconnect_device closes local SSE streams on this replica
    fakeSub.emit(
      'message',
      'sse:user:u-multi-2',
      JSON.stringify({
        instanceId: 'other-replica',
        userId: 'u-multi-2',
        control: '__disconnect_device',
        eventType: '__disconnect_device',
        payload: { deviceIds: ['dev-remote-kill'] },
      })
    );
    assert.equal(res3.writableEnded, true);

    // Local disconnectUserDeviceStreams publishes __disconnect_device to Redis
    disconnectUserDeviceStreams('u-multi-2', ['dev-remote-kill']);
    assert.ok(
      published.some(
        (p) =>
          p.channel === 'sse:user:u-multi-2' &&
          p.msg.eventType === '__disconnect_device' &&
          p.msg.payload.deviceIds.includes('dev-remote-kill')
      )
    );
  } finally {
    await closeAllSseConnections();
    _setRedisPubSubForTests(null);
  }
});

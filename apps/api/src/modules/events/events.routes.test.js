import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import http from 'node:http';
import test from 'node:test';
import { exportJWK, generateKeyPair, SignJWT } from 'jose';
import { createApp } from '../../app.js';
import {
  _setRedisPubSubForTests,
  broadcastSystemEvent,
  closeAllEventStreams,
  closeAllSseConnections,
  getActiveSseStats,
  getSseInstanceId,
  getSseStats,
  listOnlineDevices,
  publishDeviceEvent,
  publishUserEvent,
  subscribeUserEvents,
} from '../../common/events.bus.js';
import {
  createRateLimitActorMiddleware,
  createRateLimiter,
  resetRateLimitersForTests,
} from '../../common/security.middleware.js';
import { env } from '../../config/env.js';
import { invalidateUserProfileCache, optionalAuth } from '../auth/supabase-auth.middleware.js';
import { clearSseTicketsForTests, mintSseTicket } from './events.routes.js';

function createMockSseRes() {
  const listeners = new Map();
  const res = {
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
      this.emit('close');
    },
    on(event, fn) {
      if (!listeners.has(event)) listeners.set(event, new Set());
      listeners.get(event).add(fn);
    },
    off(event, fn) {
      listeners.get(event)?.delete(fn);
    },
    emit(event) {
      for (const fn of Array.from(listeners.get(event) || [])) {
        fn();
      }
    },
  };
  return res;
}

function parseSseFrames(rawText) {
  return rawText
    .split('\n\n')
    .map((block) => block.trim())
    .filter(Boolean)
    .map((block) => {
      const frame = { id: null, event: 'message', data: null };
      for (const line of block.split('\n')) {
        if (line.startsWith('id:')) {
          frame.id = line.slice(3).trim();
        } else if (line.startsWith('event:')) {
          frame.event = line.slice(6).trim();
        } else if (line.startsWith('data:')) {
          const raw = line.slice(5).trim();
          try {
            frame.data = JSON.parse(raw);
          } catch {
            frame.data = raw;
          }
        }
      }
      return frame;
    });
}

test('events.bus enforces max 5 connections per user, emits monotonic id frames, publishes user/device/broadcast events, and closes cleanly', () => {
  closeAllEventStreams();

  const streams = [];
  for (let i = 0; i < 6; i += 1) {
    const res = createMockSseRes();
    subscribeUserEvents('user-sse-1', res, {
      deviceId: i < 3 ? 'dev-a' : 'dev-b',
      deviceName: i < 3 ? 'Living Room TV' : 'Pixel Phone',
      platform: i < 3 ? 'android_tv' : 'android',
    });
    streams.push(res);
  }

  assert.equal(streams[0].writableEnded, true);
  assert.deepEqual(getActiveSseStats(), { activeUsers: 1, activeConnections: 5 });
  assert.deepEqual(getSseStats(), { activeUsers: 1, activeConnections: 5 });
  assert.equal(streams[1].writes[0], 'event: connected\ndata: {"ok":true}\n\n');

  const onlineDevices = listOnlineDevices('user-sse-1');
  assert.equal(onlineDevices.length, 2);
  const tvDevice = onlineDevices.find((d) => d.deviceId === 'dev-a');
  const phoneDevice = onlineDevices.find((d) => d.deviceId === 'dev-b');
  assert.equal(tvDevice.deviceName, 'Living Room TV');
  assert.equal(tvDevice.platform, 'android_tv');
  assert.equal(tvDevice.connectionCount, 2);
  assert.ok(!Number.isNaN(Date.parse(tvDevice.connectedAt)));
  assert.equal(phoneDevice.deviceName, 'Pixel Phone');
  assert.equal(phoneDevice.connectionCount, 3);

  const devicePush = publishDeviceEvent('user-sse-1', 'dev-a', 'remote_command', { command: 'pause' });
  assert.deepEqual(devicePush, { delivered: 2 });
  assert.match(
    streams[1].writes[1],
    /^id: \d+\nevent: remote_command\ndata: \{"command":"pause"\}\n\n$/
  );
  assert.equal(streams[3].writes.length, 1);

  const user2Res = createMockSseRes();
  subscribeUserEvents('user-sse-2', user2Res);
  assert.deepEqual(getActiveSseStats(), { activeUsers: 2, activeConnections: 6 });

  const delivered = publishUserEvent('user-sse-2', 'notification', { id: 'n-1', title: 'New Ep' });
  assert.equal(delivered, 1);
  assert.match(
    user2Res.writes[1],
    /^id: \d+\nevent: notification\ndata: \{"id":"n-1","title":"New Ep"\}\n\n$/
  );

  const broadcastCount = broadcastSystemEvent('maintenance', { etaMinutes: 5 });
  assert.equal(broadcastCount, 6);
  assert.match(
    user2Res.writes[2],
    /^id: \d+\nevent: maintenance\ndata: \{"etaMinutes":5\}\n\n$/
  );

  closeAllSseConnections();
  assert.deepEqual(getActiveSseStats(), { activeUsers: 0, activeConnections: 0 });
  assert.equal(listOnlineDevices('user-sse-1').length, 0);
  assert.equal(user2Res.writableEnded, true);
});

test('events.bus replays bounded last-50 events via Last-Event-ID and supports Redis Pub/Sub replica fan-out without local duplicates', () => {
  closeAllSseConnections();

  const published = [];
  const subscribed = [];
  const unsubscribed = [];
  const fakeSub = new EventEmitter();
  fakeSub.subscribe = async (channel) => {
    subscribed.push(channel);
  };
  fakeSub.unsubscribe = async (...channels) => {
    unsubscribed.push(...channels);
  };
  const fakePub = {
    publish: async (channel, msg) => {
      published.push({ channel, msg: JSON.parse(msg) });
    },
  };
  _setRedisPubSubForTests({ pub: fakePub, sub: fakeSub });

  try {
    const initialRes = createMockSseRes();
    const unsub1 = subscribeUserEvents('user-replay-1', initialRes, {
      deviceId: 'dev-tv',
      deviceName: 'TV',
      platform: 'tv',
    });
    assert.deepEqual(subscribed, ['sse:user:user-replay-1']);

    publishUserEvent('user-replay-1', 'sync_invalidated', { seq: 1 });
    const firstFrames = parseSseFrames(initialRes.writes.join(''));
    const firstEventId = Number(firstFrames[1].id);
    assert.ok(firstEventId > 0);
    assert.equal(published.length, 1);
    assert.equal(published[0].channel, 'sse:user:user-replay-1');
    assert.equal(published[0].msg.instanceId, getSseInstanceId());

    // Self-originated Redis echo must be ignored to avoid duplicate delivery
    const writesBeforeSelfEcho = initialRes.writes.length;
    fakeSub.emit('message', 'sse:user:user-replay-1', JSON.stringify(published[0].msg));
    assert.equal(initialRes.writes.length, writesBeforeSelfEcho);

    // Remote replica message must be delivered locally
    fakeSub.emit(
      'message',
      'sse:user:user-replay-1',
      JSON.stringify({
        instanceId: 'remote-replica-2',
        userId: 'user-replay-1',
        targetDeviceId: 'dev-tv',
        eventType: 'playback_handoff',
        payload: { titleSlug: 'dune-2' },
      })
    );
    assert.equal(initialRes.writes.length, writesBeforeSelfEcho + 1);
    assert.match(initialRes.writes.at(-1), /event: playback_handoff/);

    unsub1();
    assert.ok(unsubscribed.includes('sse:user:user-replay-1'));

    // Publish 55 events while offline (exceeds ring buffer cap of 50) + 1 targeted to another device
    for (let i = 2; i <= 56; i += 1) {
      publishUserEvent('user-replay-1', 'notification', { seq: i });
    }
    publishDeviceEvent('user-replay-1', 'dev-other', 'remote_command', { command: 'stop' });

    const reconnectRes = createMockSseRes();
    subscribeUserEvents('user-replay-1', reconnectRes, {
      deviceId: 'dev-tv',
      deviceName: 'TV',
      platform: 'tv',
      lastEventId: String(firstEventId),
    });

    const replayed = parseSseFrames(reconnectRes.writes.join(''));
    assert.equal(replayed[0].event, 'connected');
    // Ring buffer holds last 50 events total: 49 user notifications (seq 8..56) + 1 dev-other command filtered out
    const replayedNotifications = replayed.filter((f) => f.event === 'notification');
    assert.equal(replayedNotifications.length, 49);
    assert.equal(replayedNotifications[0].data.seq, 8);
    assert.equal(replayedNotifications.at(-1).data.seq, 56);
    assert.equal(
      replayed.some((f) => f.event === 'remote_command'),
      false
    );
  } finally {
    closeAllSseConnections();
    _setRedisPubSubForTests(null);
  }
});

test('POST /v1/events/ticket and GET /v1/events/stream support single-use tickets, expiry rejection, device presence, Last-Event-ID replay, and legacy token fallback', async () => {
  const originalFetch = globalThis.fetch;
  const originalHasDb = env.hasDatabaseUrl;
  const originalRest = env.supabaseRestEnabled;
  const originalUrl = env.supabaseUrl;
  const originalAud = env.supabaseJwtAud;

  closeAllSseConnections();
  clearSseTicketsForTests();
  resetRateLimitersForTests();
  invalidateUserProfileCache();

  const { publicKey, privateKey } = await generateKeyPair('ES256');
  const jwk = await exportJWK(publicKey);
  jwk.kid = 'sse-test-key';
  jwk.alg = 'ES256';
  jwk.use = 'sig';

  const testSupabaseUrl = 'https://events-stream-test.supabase.test';
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.supabaseUrl = testSupabaseUrl;
  env.supabaseJwtAud = 'authenticated';

  const signUserJwt = (sub, role = 'viewer') =>
    new SignJWT({
      email: `${sub}@example.com`,
      app_metadata: { role },
    })
      .setProtectedHeader({ alg: 'ES256', kid: 'sse-test-key' })
      .setSubject(sub)
      .setIssuer(`${testSupabaseUrl}/auth/v1`)
      .setAudience('authenticated')
      .setExpirationTime('10m')
      .sign(privateKey);

  const tokenUserA = await signUserJwt('sse-user-a');
  const tokenUserB = await signUserJwt('sse-user-b');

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

  try {
    const unauthTicket = await originalFetch(`http://127.0.0.1:${port}/v1/events/ticket`, {
      method: 'POST',
    });
    assert.equal(unauthTicket.status, 401);

    const unauthStream = await originalFetch(`http://127.0.0.1:${port}/v1/events/stream`);
    assert.equal(unauthStream.status, 401);

    // Mint single-use ticket
    const ticketRes = await originalFetch(`http://127.0.0.1:${port}/v1/events/ticket`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${tokenUserA}` },
    });
    assert.equal(ticketRes.status, 200);
    assert.equal(ticketRes.headers.get('cache-control'), 'no-store');
    const ticketBody = await ticketRes.json();
    assert.equal(typeof ticketBody.ticket, 'string');
    assert.ok(ticketBody.ticket.length >= 24);
    assert.equal(ticketBody.expiresInSeconds, 30);

    // Connect with ?ticket=... and device presence metadata
    let seenPresence = null;
    const ticketStreamText = await new Promise((resolve, reject) => {
      const req = http.get(
        `http://127.0.0.1:${port}/v1/events/stream?ticket=${encodeURIComponent(ticketBody.ticket)}&deviceId=web-chrome-1&deviceName=Chrome%20Desktop&platform=web`,
        (res) => {
          assert.equal(res.statusCode, 200);
          assert.match(res.headers['content-type'] || '', /text\/event-stream/);
          let buffer = '';
          let triggered = false;
          res.setEncoding('utf8');
          res.on('data', (chunk) => {
            buffer += chunk;
            if (!triggered && buffer.includes('event: connected')) {
              triggered = true;
              seenPresence = listOnlineDevices('sse-user-a');
              publishDeviceEvent('sse-user-a', 'web-chrome-1', 'playback_handoff', {
                titleSlug: 'interstellar',
              });
            }
            if (buffer.includes('event: playback_handoff')) {
              req.destroy();
              resolve(buffer);
            }
          });
          res.on('error', reject);
        }
      );
      req.on('error', (err) => {
        if (err.code !== 'ECONNRESET') reject(err);
      });
    });

    assert.equal(seenPresence.length, 1);
    assert.equal(seenPresence[0].deviceId, 'web-chrome-1');
    assert.equal(seenPresence[0].deviceName, 'Chrome Desktop');
    assert.equal(seenPresence[0].platform, 'web');

    const frames = parseSseFrames(ticketStreamText);
    const handoffFrame = frames.find((f) => f.event === 'playback_handoff');
    assert.ok(handoffFrame);
    assert.equal(handoffFrame.data.titleSlug, 'interstellar');
    const lastSeenId = handoffFrame.id;

    // Single-use enforcement: reusing the exact same ticket must fail with 401
    const reuseRes = await originalFetch(
      `http://127.0.0.1:${port}/v1/events/stream?ticket=${encodeURIComponent(ticketBody.ticket)}`
    );
    assert.equal(reuseRes.status, 401);

    // Expired ticket must fail with 401
    const expiredMinted = mintSseTicket({
      userId: 'sse-user-a',
      email: 'sse-user-a@example.com',
      role: 'viewer',
      ttlMs: 15,
    });
    await new Promise((resolve) => setTimeout(resolve, 35));
    const expiredRes = await originalFetch(
      `http://127.0.0.1:${port}/v1/events/stream?ticket=${encodeURIComponent(expiredMinted.ticket)}`
    );
    assert.equal(expiredRes.status, 401);

    // Publish event while disconnected, then reconnect with Last-Event-ID header to verify replay
    await new Promise((resolve) => setTimeout(resolve, 25));
    publishUserEvent('sse-user-a', 'episode_alert', { slug: 'demo-series', ep: 5 });

    const replayTicket = mintSseTicket({
      userId: 'sse-user-a',
      email: 'sse-user-a@example.com',
      role: 'viewer',
    });
    const replayedText = await new Promise((resolve, reject) => {
      const req = http.get(
        {
          hostname: '127.0.0.1',
          port,
          path: `/v1/events/stream?ticket=${encodeURIComponent(replayTicket.ticket)}&deviceId=web-chrome-1`,
          headers: { 'Last-Event-ID': String(lastSeenId) },
        },
        (res) => {
          assert.equal(res.statusCode, 200);
          let buffer = '';
          res.setEncoding('utf8');
          res.on('data', (chunk) => {
            buffer += chunk;
            if (buffer.includes('event: episode_alert')) {
              req.destroy();
              resolve(buffer);
            }
          });
          res.on('error', reject);
        }
      );
      req.on('error', (err) => {
        if (err.code !== 'ECONNRESET') reject(err);
      });
    });

    assert.match(replayedText, /event: connected\ndata: \{"ok":true\}\n\n/);
    assert.match(replayedText, /id: \d+\nevent: episode_alert\ndata: \{"slug":"demo-series","ep":5\}\n\n/);

    // Legacy ?access_token query param fallback remains backward compatible
    const legacyText = await new Promise((resolve, reject) => {
      const req = http.get(
        `http://127.0.0.1:${port}/v1/events/stream?access_token=${encodeURIComponent(tokenUserA)}`,
        (res) => {
          assert.equal(res.statusCode, 200);
          let buffer = '';
          res.setEncoding('utf8');
          res.on('data', (chunk) => {
            buffer += chunk;
            if (buffer.includes('event: connected')) {
              req.destroy();
              resolve(buffer);
            }
          });
          res.on('error', reject);
        }
      );
      req.on('error', (err) => {
        if (err.code !== 'ECONNRESET') reject(err);
      });
    });
    assert.match(legacyText, /event: connected\ndata: \{"ok":true\}\n\n/);

    await new Promise((resolve) => setTimeout(resolve, 30));
    assert.equal(getActiveSseStats().activeConnections, 0);

    const actorMw = createRateLimitActorMiddleware(optionalAuth);
    const limiter = createRateLimiter({ windowMs: 60_000, max: 1, keyPrefix: 'actor-iso' });
    const runStack = async (token) => {
      const req = {
        path: '/catalog/home',
        originalUrl: '/v1/catalog/home',
        ip: '203.0.113.10',
        headers: { authorization: `Bearer ${token}` },
        cookies: {},
        get: () => '',
      };
      const res = {
        code: 200,
        headers: {},
        setHeader(k, v) { this.headers[k] = v; },
        status(c) { this.code = c; return this; },
        json(b) { this.body = b; return this; },
      };
      let passed = false;
      await actorMw(req, res, () => {});
      limiter(req, res, () => {
        passed = true;
      });
      return { passed, code: res.code, userId: req.user?.id };
    };

    const firstA = await runStack(tokenUserA);
    const firstB = await runStack(tokenUserB);
    const secondA = await runStack(tokenUserA);
    assert.equal(firstA.passed, true);
    assert.equal(firstA.userId, 'sse-user-a');
    assert.equal(firstB.passed, true);
    assert.equal(firstB.userId, 'sse-user-b');
    assert.equal(secondA.passed, false);
    assert.equal(secondA.code, 429);
  } finally {
    closeAllSseConnections();
    clearSseTicketsForTests();
    await new Promise((resolve) => server.close(resolve));
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalRest;
    env.supabaseUrl = originalUrl;
    env.supabaseJwtAud = originalAud;
    invalidateUserProfileCache();
  }
});

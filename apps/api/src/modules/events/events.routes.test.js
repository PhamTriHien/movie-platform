import assert from 'node:assert/strict';
import http from 'node:http';
import test from 'node:test';
import { exportJWK, generateKeyPair, SignJWT } from 'jose';
import { createApp } from '../../app.js';
import {
  broadcastSystemEvent,
  closeAllSseConnections,
  getActiveSseStats,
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

test('events.bus enforces max 5 connections per user, publishes user & broadcast events, and closes cleanly', () => {
  closeAllSseConnections();

  const streams = [];
  for (let i = 0; i < 6; i += 1) {
    const res = createMockSseRes();
    subscribeUserEvents('user-sse-1', res);
    streams.push(res);
  }

  assert.equal(streams[0].writableEnded, true);
  assert.deepEqual(getActiveSseStats(), { activeUsers: 1, activeConnections: 5 });
  assert.equal(streams[1].writes[0], 'event: connected\ndata: {"ok":true}\n\n');

  const user2Res = createMockSseRes();
  subscribeUserEvents('user-sse-2', user2Res);
  assert.deepEqual(getActiveSseStats(), { activeUsers: 2, activeConnections: 6 });

  const delivered = publishUserEvent('user-sse-2', 'notification', { id: 'n-1', title: 'New Ep' });
  assert.equal(delivered, 1);
  assert.equal(
    user2Res.writes[1],
    'event: notification\ndata: {"id":"n-1","title":"New Ep"}\n\n'
  );
  assert.equal(streams[1].writes.length, 1);

  const broadcastCount = broadcastSystemEvent('maintenance', { etaMinutes: 5 });
  assert.equal(broadcastCount, 6);
  assert.equal(
    user2Res.writes[2],
    'event: maintenance\ndata: {"etaMinutes":5}\n\n'
  );

  closeAllSseConnections();
  assert.deepEqual(getActiveSseStats(), { activeUsers: 0, activeConnections: 0 });
  assert.equal(user2Res.writableEnded, true);
});

test('GET /v1/events/stream authenticates via Authorization header and ?access_token query fallback, and isolates rate limiters by user ID', async () => {
  const originalFetch = globalThis.fetch;
  const originalHasDb = env.hasDatabaseUrl;
  const originalRest = env.supabaseRestEnabled;
  const originalUrl = env.supabaseUrl;
  const originalAud = env.supabaseJwtAud;

  closeAllSseConnections();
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
    const unauthRes = await originalFetch(`http://127.0.0.1:${port}/v1/events/stream`);
    assert.equal(unauthRes.status, 401);

    const ssePromise = new Promise((resolve, reject) => {
      const req = http.get(
        `http://127.0.0.1:${port}/v1/events/stream?access_token=${encodeURIComponent(tokenUserA)}`,
        (res) => {
          assert.equal(res.statusCode, 200);
          assert.match(res.headers['content-type'] || '', /text\/event-stream/);
          let buffer = '';
          let published = false;
          res.setEncoding('utf8');
          res.on('data', (chunk) => {
            buffer += chunk;
            if (!published && buffer.includes('event: connected')) {
              published = true;
              publishUserEvent('sse-user-a', 'episode_alert', { slug: 'demo-series', ep: 5 });
            }
            if (buffer.includes('event: episode_alert')) {
              req.destroy();
              resolve(buffer);
            }
          });
          res.on('error', reject);
        }
      );
      req.on('error', (err) => {
        if (err.code !== 'ECONNRESET') {
          reject(err);
        }
      });
    });

    const received = await ssePromise;
    assert.match(received, /event: connected\ndata: \{"ok":true\}\n\n/);
    assert.match(received, /event: episode_alert\ndata: \{"slug":"demo-series","ep":5\}\n\n/);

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
    await new Promise((resolve) => server.close(resolve));
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalRest;
    env.supabaseUrl = originalUrl;
    env.supabaseJwtAud = originalAud;
    invalidateUserProfileCache();
  }
});

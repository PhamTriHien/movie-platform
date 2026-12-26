import assert from 'node:assert/strict';
import dns from 'node:dns/promises';
import fsp from 'node:fs/promises';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { after, before, describe, it } from 'node:test';
import zlib from 'node:zlib';
import { WebSocket } from 'ws';

import { createApp } from '../apps/api/src/app.js';
import { closeAllSseConnections } from '../apps/api/src/common/events.bus.js';
import { resetHttpMetricsForTests } from '../apps/api/src/common/http-metrics.js';
import { resetRateLimitersForTests } from '../apps/api/src/common/security.middleware.js';
import { env } from '../apps/api/src/config/env.js';
import { clearAggregatorCache } from '../apps/api/src/integrations/video-provider/multi-source.aggregator.js';
import { clearPhimApiCache } from '../apps/api/src/integrations/video-provider/phimapi.live.js';
import { clearWatchPartyRoomsForTests } from '../apps/api/src/modules/watch-party/watch-party.service.js';
import { attachWatchPartyWebSocketServer } from '../apps/api/src/modules/watch-party/watch-party.ws.js';
import { clearHealthPingCacheForTests } from '../apps/api/src/routes/health.routes.js';
import { createWebServer, SECURITY_HEADERS } from './serve-flutter-web.js';

function rawHttpRequest(port, reqPath, { method = 'GET', headers = {}, body = null } = {}) {
  return new Promise((resolve, reject) => {
    const req = http.request(
      {
        host: '127.0.0.1',
        port,
        path: reqPath,
        method,
        headers,
      },
      (res) => {
        const chunks = [];
        res.on('data', (chunk) => chunks.push(chunk));
        res.on('end', () => {
          resolve({
            status: res.statusCode,
            headers: res.headers,
            body: Buffer.concat(chunks),
          });
        });
      }
    );
    req.on('error', reject);
    if (body !== null) {
      req.write(body);
    }
    req.end();
  });
}

function waitForWsMessage(ws, predicate, timeoutMs = 5000) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      ws.off('message', onMessage);
      reject(new Error('Timed out waiting for WebSocket message'));
    }, timeoutMs);

    const onMessage = (raw) => {
      let msg;
      try {
        msg = JSON.parse(raw.toString());
      } catch {
        return;
      }
      if (predicate(msg)) {
        clearTimeout(timer);
        ws.off('message', onMessage);
        resolve(msg);
      }
    };

    ws.on('message', onMessage);
  });
}

describe('live E2E smoke suite (API + Watch Party WS + Web Host)', () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedEnv = {};

  let tmpBase;
  let webRoot;
  let apiServer;
  let watchPartyWs;
  let webServer;
  let apiPort;
  let webPort;

  before(async () => {
    for (const key of Object.keys(env)) {
      if (key.endsWith('BaseUrl') || key === 'hasDatabaseUrl' || key === 'supabaseRestEnabled' || key === 'redisUrl' || key === 'dataDir') {
        savedEnv[key] = env[key];
      }
    }

    tmpBase = await fsp.mkdtemp(path.join(os.tmpdir(), 'movie-e2e-smoke-'));
    webRoot = path.join(tmpBase, 'web');
    await fsp.mkdir(path.join(webRoot, 'assets'), { recursive: true });
    await fsp.writeFile(
      path.join(webRoot, 'index.html'),
      '<!DOCTYPE html><html><head><title>Movie Platform Smoke</title></head><body><div id="app">ready</div></body></html>'
    );
    await fsp.writeFile(path.join(webRoot, 'assets', 'app.json'), '{"smoke":true}');

    for (const key of Object.keys(savedEnv)) {
      if (key.endsWith('BaseUrl')) {
        env[key] = '';
      }
    }
    env.hasDatabaseUrl = false;
    env.supabaseRestEnabled = false;
    env.redisUrl = '';
    env.dataDir = path.join(tmpBase, 'data');
    env.phimApiBaseUrl = 'https://phimapi-smoke.test';

    clearAggregatorCache();
    clearPhimApiCache();
    clearHealthPingCacheForTests();
    clearWatchPartyRoomsForTests();
    resetRateLimitersForTests();
    resetHttpMetricsForTests();
    closeAllSseConnections();

    const smokeCatalogItems = Array.from({ length: 24 }, (_, idx) => ({
      _id: `smoke-title-${idx + 1}`,
      slug: `smoke-movie-${idx + 1}`,
      name: `Phim Kiểm Thử Số ${idx + 1} - Hành Trình Điện Ảnh`,
      origin_name: `Smoke Feature Film ${idx + 1}`,
      type: idx % 2 === 0 ? 'single' : 'series',
      poster_url: `poster-${idx + 1}.jpg`,
      thumb_url: `thumb-${idx + 1}.jpg`,
      year: 2025,
      quality: 'FHD',
      lang: 'Vietsub',
      episode_current: idx % 2 === 0 ? 'Full' : `Tập ${idx + 1}`,
      category: [{ slug: 'hanh-dong', name: 'Hành Động' }],
      country: [{ slug: 'viet-nam', name: 'Việt Nam' }],
    }));

    dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
    globalThis.fetch = async (url, init) => {
      const parsed = new URL(String(url));
      if (parsed.hostname === 'phimapi-smoke.test') {
        if (parsed.pathname.includes('phim-moi-cap-nhat')) {
          return new Response(
            JSON.stringify({
              status: true,
              pathImage: 'https://img.phimapi.com/',
              items: smokeCatalogItems,
            }),
            { status: 200, headers: { 'content-type': 'application/json' } }
          );
        }
        return new Response(
          JSON.stringify({
            status: true,
            data: {
              APP_DOMAIN_CDN_IMAGE: 'https://img.phimapi.com',
              items: smokeCatalogItems.slice(0, 8),
            },
          }),
          { status: 200, headers: { 'content-type': 'application/json' } }
        );
      }
      return originalFetch(url, init);
    };

    const app = createApp();
    apiServer = http.createServer(app);
    watchPartyWs = attachWatchPartyWebSocketServer(apiServer);
    await new Promise((resolve) => apiServer.listen(0, '127.0.0.1', resolve));
    apiPort = apiServer.address().port;

    webServer = createWebServer({
      webRoot,
      apiBaseUrl: `http://127.0.0.1:${apiPort}`,
      fetchImpl: originalFetch,
      ogCacheTtlMs: 30_000,
    });
    await new Promise((resolve) => webServer.listen(0, '127.0.0.1', resolve));
    webPort = webServer.address().port;
  });

  after(async () => {
    closeAllSseConnections();
    clearWatchPartyRoomsForTests();
    if (watchPartyWs) {
      watchPartyWs.close();
    }
    if (apiServer) {
      await new Promise((resolve) => apiServer.close(resolve));
    }
    if (webServer) {
      await new Promise((resolve) => webServer.close(resolve));
    }
    clearAggregatorCache();
    clearPhimApiCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    for (const [key, value] of Object.entries(savedEnv)) {
      env[key] = value;
    }
    if (tmpBase) {
      await fsp.rm(tmpBase, { recursive: true, force: true });
    }
  });

  it('serves /v1/health with provider, HTTP, and SSE diagnostics', async () => {
    const res = await rawHttpRequest(apiPort, '/v1/health');
    assert.equal(res.status, 200);
    const body = JSON.parse(res.body.toString('utf8'));
    assert.equal(body.status, 'ok');
    assert.equal(typeof body.diagnostics?.providers?.total, 'number');
    assert.equal(typeof body.diagnostics?.providers?.enabled, 'number');
    assert.equal(typeof body.diagnostics?.providers?.healthy, 'number');
    assert.equal(typeof body.diagnostics?.providers?.degraded, 'number');
    assert.equal(typeof body.diagnostics?.providers?.circuitOpen, 'number');
    assert.ok(Array.isArray(body.diagnostics?.providers?.topSlow));
    assert.equal(typeof body.diagnostics?.http?.requests, 'number');
    assert.deepEqual(body.diagnostics?.sse, { activeUsers: 0, activeConnections: 0 });
  });

  it('serves /v1/catalog/home with Brotli, weak ETag, and 304 Not Modified on revalidation', async () => {
    const first = await rawHttpRequest(apiPort, '/v1/catalog/home', {
      headers: { 'Accept-Encoding': 'gzip, deflate, br' },
    });
    assert.equal(first.status, 200);
    assert.match(first.headers.etag || '', /^W\/"\d+-[a-f0-9]{16}"$/);
    assert.equal(first.headers['content-encoding'], 'br');
    assert.match(first.headers.vary || '', /Accept-Encoding/i);

    const decoded = JSON.parse(zlib.brotliDecompressSync(first.body).toString('utf8'));
    assert.ok(Array.isArray(decoded.rails));
    assert.ok(decoded.rails.length > 0);

    const revalidated = await rawHttpRequest(apiPort, '/v1/catalog/home', {
      headers: {
        'Accept-Encoding': 'br, gzip',
        'If-None-Match': first.headers.etag,
      },
    });
    assert.equal(revalidated.status, 304);
    assert.equal(revalidated.headers.etag, first.headers.etag);
    assert.equal(revalidated.body.length, 0);
  });

  it('compresses WebVTT subtitles with Brotli and gzip and supports ETag/304', async () => {
    const sampleVtt = [
      'WEBVTT',
      '',
      ...Array.from(
        { length: 50 },
        (_, idx) =>
          `${idx + 1}\n00:00:${String(idx % 60).padStart(2, '0')}.000 --> 00:00:${String((idx + 1) % 60).padStart(2, '0')}.500\nPhụ đề kiểm thử số ${idx + 1} cho luồng phát trực tuyến\n`
      ),
    ].join('\n');

    const createPayload = JSON.stringify({
      content: sampleVtt,
      translateToVi: false,
      label: 'Smoke Vietnamese',
    });
    const createdRes = await rawHttpRequest(apiPort, '/v1/playback/subtitles/vietsub', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Content-Length': String(Buffer.byteLength(createPayload)),
      },
      body: createPayload,
    });
    assert.equal(createdRes.status, 200);
    const createdJson = JSON.parse(createdRes.body.toString('utf8'));
    const vttUrl = new URL(createdJson.track.url);
    const vttPath = `${vttUrl.pathname}${vttUrl.search}`;

    const brVtt = await rawHttpRequest(apiPort, vttPath, {
      headers: { 'Accept-Encoding': 'br, gzip' },
    });
    assert.equal(brVtt.status, 200);
    assert.match(brVtt.headers['content-type'] || '', /^text\/vtt/i);
    assert.equal(brVtt.headers['content-encoding'], 'br');
    assert.match(brVtt.headers.etag || '', /^W\/"\d+-[a-f0-9]{16}"$/);
    const brText = zlib.brotliDecompressSync(brVtt.body).toString('utf8');
    assert.ok(brText.startsWith('WEBVTT'));
    assert.ok(brText.includes('Phụ đề kiểm thử số 50'));

    const gzipVtt = await rawHttpRequest(apiPort, vttPath, {
      headers: { 'Accept-Encoding': 'gzip' },
    });
    assert.equal(gzipVtt.status, 200);
    assert.equal(gzipVtt.headers['content-encoding'], 'gzip');
    const gzipText = zlib.gunzipSync(gzipVtt.body).toString('utf8');
    assert.equal(gzipText, brText);

    const vtt304 = await rawHttpRequest(apiPort, vttPath, {
      headers: { 'If-None-Match': brVtt.headers.etag },
    });
    assert.equal(vtt304.status, 304);
    assert.equal(vtt304.body.length, 0);
  });

  it('upgrades Watch Party WebSocket and handles ping/pong', async () => {
    const createRoomBody = JSON.stringify({
      titleSlug: 'smoke-movie-1',
      titleName: 'Phim Kiểm Thử Số 1',
      episodeId: 'ep-smoke-1',
      hostName: 'SmokeHost',
    });
    const roomRes = await rawHttpRequest(apiPort, '/v1/watch-party/rooms', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Content-Length': String(Buffer.byteLength(createRoomBody)),
      },
      body: createRoomBody,
    });
    assert.equal(roomRes.status, 201);
    const room = JSON.parse(roomRes.body.toString('utf8'));
    assert.ok(room.code);
    assert.ok(room.hostToken);

    const ws = new WebSocket(
      `ws://127.0.0.1:${apiPort}/v1/watch-party/ws?code=${encodeURIComponent(room.code)}&hostToken=${encodeURIComponent(room.hostToken)}&name=SmokeHost`
    );

    const snapshotPromise = waitForWsMessage(ws, (msg) => msg.type === 'room_snapshot');
    await new Promise((resolve, reject) => {
      ws.once('open', resolve);
      ws.once('error', reject);
    });

    const snapshot = await snapshotPromise;
    assert.equal(snapshot.selfIsHost, true);
    assert.equal(snapshot.room.code, room.code);

    const pongPromise = waitForWsMessage(ws, (msg) => msg.type === 'pong');
    ws.send(JSON.stringify({ type: 'ping' }));
    const pong = await pongPromise;
    assert.equal(typeof pong.serverTimeMs, 'number');

    const closed = new Promise((resolve) => ws.once('close', resolve));
    ws.close();
    await closed;
  });

  it('serves Flutter Web host with security headers and SPA fallback', async () => {
    const rootRes = await rawHttpRequest(webPort, '/');
    assert.equal(rootRes.status, 200);
    for (const [headerName, expectedValue] of Object.entries(SECURITY_HEADERS)) {
      assert.equal(rootRes.headers[headerName.toLowerCase()], expectedValue);
    }
    assert.ok(rootRes.body.toString('utf8').includes('Movie Platform Smoke'));

    const spaRes = await rawHttpRequest(webPort, '/watch/smoke-movie-1');
    assert.equal(spaRes.status, 200);
    assert.equal(spaRes.headers['x-content-type-options'], 'nosniff');
    assert.equal(spaRes.headers['x-frame-options'], 'SAMEORIGIN');
    assert.ok(spaRes.body.toString('utf8').includes('<div id="app">ready</div>'));
  });
});

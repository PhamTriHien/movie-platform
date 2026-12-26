import assert from 'node:assert/strict';
import dns from 'node:dns/promises';
import http from 'node:http';
import test from 'node:test';
import { exportJWK, generateKeyPair, SignJWT } from 'jose';
import { createApp } from '../../app.js';
import { closeAllSseConnections } from '../../common/events.bus.js';
import { resetHttpMetricsForTests } from '../../common/http-metrics.js';
import { resetRateLimitersForTests } from '../../common/security.middleware.js';
import { env } from '../../config/env.js';
import { indexItems } from '../../integrations/video-provider/aggregator.state.js';
import {
  clearAggregatorCache,
  getAggregatedTitleBySlug,
  getProviderHealthSummary,
  resetProviderCircuit,
  searchAggregatedTitles,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import { clearPhimApiCache } from '../../integrations/video-provider/phimapi.live.js';
import {
  fetchJsonWithTimeout,
  recordProviderFailure,
  recordProviderSuccess,
  resetProviderHealthForTests,
} from '../../integrations/video-provider/provider-utils.js';
import { clearHealthPingCacheForTests } from '../../routes/health.routes.js';
import { invalidateUserProfileCache } from '../auth/supabase-auth.middleware.js';
import { getHlsPrewarmStats, setCachedPlaylist } from '../playback/hls-prewarm.cache.js';

test('admin routes enforce auth/admin role, expose live diagnostics, and reset circuits/caches', async () => {
  const originalFetch = globalThis.fetch;
  const originalHasDb = env.hasDatabaseUrl;
  const originalRest = env.supabaseRestEnabled;
  const originalUrl = env.supabaseUrl;
  const originalAud = env.supabaseJwtAud;

  closeAllSseConnections();
  resetRateLimitersForTests();
  resetHttpMetricsForTests();
  resetProviderHealthForTests();
  clearHealthPingCacheForTests();
  invalidateUserProfileCache();

  const { publicKey, privateKey } = await generateKeyPair('ES256');
  const jwk = await exportJWK(publicKey);
  jwk.kid = 'admin-test-key';
  jwk.alg = 'ES256';
  jwk.use = 'sig';

  const testSupabaseUrl = 'https://admin-diag-test.supabase.test';
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.supabaseUrl = testSupabaseUrl;
  env.supabaseJwtAud = 'authenticated';

  const signJwt = (sub, role) =>
    new SignJWT({
      email: `${sub}@example.com`,
      app_metadata: { role },
    })
      .setProtectedHeader({ alg: 'ES256', kid: 'admin-test-key' })
      .setSubject(sub)
      .setIssuer(`${testSupabaseUrl}/auth/v1`)
      .setAudience('authenticated')
      .setExpirationTime('10m')
      .sign(privateKey);

  const viewerToken = await signJwt('viewer-user-1', 'viewer');
  const adminToken = await signJwt('admin-user-1', 'admin');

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

  recordProviderSuccess('phimapi', 240);
  recordProviderSuccess('nguonc', 1150);
  recordProviderFailure('suoni', 'timeout');
  recordProviderFailure('suoni', 'timeout');
  recordProviderFailure('suoni', 'timeout');
  recordProviderFailure('zuid', 'HTTP 502');
  recordProviderFailure('zuid', 'HTTP 502');
  recordProviderFailure('zuid', 'HTTP 502');

  setCachedPlaylist('https://cdn.example.com/live/master.m3u8', {}, {
    finalUrl: 'https://cdn.example.com/live/master.m3u8',
    manifestText: '#EXTM3U\n#EXT-X-VERSION:3',
  });

  const app = createApp();
  const server = http.createServer(app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}`;

  try {
    const healthRes = await originalFetch(`${baseUrl}/v1/health`);
    assert.equal(healthRes.status, 200);
    const healthBody = await healthRes.json();
    assert.ok(healthBody.diagnostics.providers.total > 0);
    assert.ok(healthBody.diagnostics.providers.enabled > 0);
    assert.equal(healthBody.diagnostics.providers.degraded, 2);
    assert.equal(healthBody.diagnostics.providers.circuitOpen, 2);
    assert.ok(Array.isArray(healthBody.diagnostics.providers.topSlow));
    assert.equal(healthBody.diagnostics.providers.topSlow[0].providerKey, 'nguonc');
    assert.equal(typeof healthBody.diagnostics.http.requests, 'number');
    assert.deepEqual(healthBody.diagnostics.sse, { activeUsers: 0, activeConnections: 0 });

    const unauthDiag = await originalFetch(`${baseUrl}/v1/admin/diagnostics`);
    assert.equal(unauthDiag.status, 401);

    const viewerDiag = await originalFetch(`${baseUrl}/v1/admin/diagnostics`, {
      headers: { Authorization: `Bearer ${viewerToken}` },
    });
    assert.equal(viewerDiag.status, 403);

    const adminDiagRes = await originalFetch(`${baseUrl}/v1/admin/diagnostics`, {
      headers: { Authorization: `Bearer ${adminToken}` },
    });
    assert.equal(adminDiagRes.status, 200);
    const diag = await adminDiagRes.json();
    assert.ok(diag.status === 'ok' || diag.status === 'degraded');
    assert.equal(typeof diag.uptimeSeconds, 'number');
    assert.equal(typeof diag.memory?.rssMb, 'number');
    assert.equal(typeof diag.checks?.database?.ok, 'boolean');
    assert.ok(Array.isArray(diag.providers));
    assert.ok(diag.providers.some((p) => p.providerKey === 'suoni' && p.state === 'open'));
    assert.ok(diag.httpMetrics.requests >= 3);
    assert.equal(diag.hlsPrewarm.playlists, 1);
    assert.deepEqual(diag.sse, { activeUsers: 0, activeConnections: 0 });
    assert.equal(typeof diag.activePlaybackLeases, 'number');

    const resetSingleRes = await originalFetch(`${baseUrl}/v1/admin/reset-circuits`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${adminToken}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ providerKey: 'suoni' }),
    });
    assert.equal(resetSingleRes.status, 200);
    assert.deepEqual(await resetSingleRes.json(), { ok: true, providerKey: 'suoni' });
    assert.equal(getProviderHealthSummary().suoni, undefined);
    assert.equal(getProviderHealthSummary().zuid?.state, 'open');

    const resetAllRes = await originalFetch(`${baseUrl}/v1/admin/reset-circuits`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${adminToken}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({}),
    });
    assert.equal(resetAllRes.status, 200);
    assert.deepEqual(await resetAllRes.json(), { ok: true, providerKey: 'all' });
    assert.deepEqual(getProviderHealthSummary(), {});

    const resetCacheRes = await originalFetch(`${baseUrl}/v1/admin/reset-cache`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${adminToken}` },
    });
    assert.equal(resetCacheRes.status, 200);
    assert.deepEqual(await resetCacheRes.json(), {
      ok: true,
      cleared: ['aggregator', 'hlsPrewarm'],
    });
    assert.equal(getHlsPrewarmStats().playlists, 0);
  } finally {
    await new Promise((resolve) => server.close(resolve));
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalRest;
    env.supabaseUrl = originalUrl;
    env.supabaseJwtAud = originalAud;
    resetProviderCircuit(null);
    invalidateUserProfileCache();
  }
});

test('singleflight coalesces concurrent fetchJsonWithTimeout, detail fetches, search caching/refresh, and computes relatedSeasons', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalPhimBase = env.phimApiBaseUrl;

  clearAggregatorCache();
  clearPhimApiCache();
  env.phimApiBaseUrl = 'https://phimapi-sf.test';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  let jsonCalls = 0;
  let detailCalls = 0;
  let searchCalls = 0;

  globalThis.fetch = async (url) => {
    const parsed = new URL(String(url));
    if (parsed.hostname === 'singleflight.test') {
      jsonCalls += 1;
      await new Promise((resolve) => setTimeout(resolve, 35));
      return new Response(JSON.stringify({ value: jsonCalls }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      });
    }
    if (parsed.hostname === 'phimapi-sf.test' && parsed.pathname.includes('/phim/')) {
      detailCalls += 1;
      await new Promise((resolve) => setTimeout(resolve, 35));
      return new Response(
        JSON.stringify({
          status: true,
          movie: {
            _id: 'franchise-s2',
            slug: 'dau-pha-thuong-khung-phan-2',
            name: 'Đấu Phá Thương Khung Phần 2 (2023)',
            origin_name: 'Battle Through The Heavens Season 2',
            type: 'series',
            year: 2023,
            poster_url: 'https://img.example.com/s2.jpg',
            thumb_url: 'https://img.example.com/s2-thumb.jpg',
            content: 'Hành trình phần 2.',
          },
          episodes: [
            {
              server_name: 'Vietsub',
              server_data: [
                {
                  name: '1',
                  slug: 'tap-1',
                  link_m3u8: 'https://cdn.example.com/s2-ep1.m3u8',
                },
              ],
            },
          ],
        }),
        { status: 200, headers: { 'content-type': 'application/json' } }
      );
    }
    if (parsed.hostname === 'phimapi-sf.test' && parsed.pathname.includes('/tim-kiem')) {
      searchCalls += 1;
      await new Promise((resolve) => setTimeout(resolve, 25));
      return new Response(
        JSON.stringify({
          status: true,
          data: {
            APP_DOMAIN_CDN_IMAGE: 'https://img.example.com',
            items: [
              {
                _id: 'srch-1',
                slug: 'dau-pha-thuong-khung-phan-1',
                name: 'Đấu Phá Thương Khung Phần 1',
                origin_name: 'Battle Through The Heavens Season 1',
                type: 'series',
                year: 2022,
                poster_url: 's1.jpg',
              },
            ],
            params: { pagination: { totalItems: 1 } },
          },
        }),
        { status: 200, headers: { 'content-type': 'application/json' } }
      );
    }
    return new Response(JSON.stringify({ status: false }), { status: 404 });
  };

  try {
    const [j1, j2, j3] = await Promise.all([
      fetchJsonWithTimeout('https://singleflight.test/resource', { providerKey: 'sf-test' }),
      fetchJsonWithTimeout('https://singleflight.test/resource', { providerKey: 'sf-test' }),
      fetchJsonWithTimeout('https://singleflight.test/resource', { providerKey: 'sf-test' }),
    ]);
    assert.equal(jsonCalls, 1);
    assert.strictEqual(j1, j2);
    assert.strictEqual(j2, j3);

    indexItems([
      {
        id: 'franchise-s1',
        slug: 'dau-pha-thuong-khung-phan-1',
        type: 'series',
        title: 'Đấu Phá Thương Khung Phần 1',
        originalTitle: 'Battle Through The Heavens Season 1',
        releaseYear: 2022,
        posterUrl: 'https://img.example.com/s1.jpg',
        source: 'phimapi',
      },
      {
        id: 'franchise-s3',
        slug: 'dau-pha-thuong-khung-s3',
        type: 'series',
        title: 'Đấu Phá Thương Khung S3 (2024)',
        originalTitle: 'Battle Through The Heavens S3',
        releaseYear: 2024,
        posterUrl: 'https://img.example.com/s3.jpg',
        source: 'phimapi',
      },
    ]);

    const [d1, d2] = await Promise.all([
      getAggregatedTitleBySlug('dau-pha-thuong-khung-phan-2'),
      getAggregatedTitleBySlug('dau-pha-thuong-khung-phan-2'),
    ]);
    assert.equal(detailCalls, 1);
    assert.strictEqual(d1, d2);
    assert.ok(Array.isArray(d1.relatedSeasons));
    assert.deepEqual(
      d1.relatedSeasons.map((s) => ({ slug: s.slug, seasonNumber: s.seasonNumber })),
      [
        { slug: 'dau-pha-thuong-khung-phan-1', seasonNumber: 1 },
        { slug: 'dau-pha-thuong-khung-phan-2', seasonNumber: 2 },
        { slug: 'dau-pha-thuong-khung-s3', seasonNumber: 3 },
      ]
    );

    const [s1, s2] = await Promise.all([
      searchAggregatedTitles({ q: 'dau pha', source: 'phimapi', page: 1, limit: 10 }),
      searchAggregatedTitles({ q: 'dau pha', source: 'phimapi', page: 1, limit: 10 }),
    ]);
    assert.equal(searchCalls, 1);
    assert.strictEqual(s1, s2);

    const sCached = await searchAggregatedTitles({ q: 'dau pha', source: 'phimapi', page: 1, limit: 10 });
    assert.equal(searchCalls, 1);
    assert.strictEqual(sCached, s1);

    clearPhimApiCache();
    await searchAggregatedTitles({ q: 'dau pha', source: 'phimapi', page: 1, limit: 10, refresh: true });
    assert.equal(searchCalls, 2);
  } finally {
    clearAggregatorCache();
    clearPhimApiCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.phimApiBaseUrl = originalPhimBase;
  }
});

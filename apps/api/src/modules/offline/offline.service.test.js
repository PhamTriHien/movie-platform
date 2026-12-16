import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs/promises';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { exportJWK, generateKeyPair, SignJWT } from 'jose';
import { createApp } from '../../app.js';
import { env } from '../../config/env.js';
import {
  clearAggregatorCache,
  flushEpisodeSlugIndex,
  getAggregatedTitleBySlug,
  indexTitleDetail,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import { clearPhimApiCache, getLiveTitleBySlug } from '../../integrations/video-provider/phimapi.live.js';
import { clearBillingPlansCacheForTests } from '../billing/billing.service.js';
import { verifyHlsProxyToken } from '../playback/playback-token.service.js';
import {
  authorizeOfflineDownload,
  listOfflineDownloads,
  resolveOfflineStreamType,
  revokeOfflineDownload,
} from './offline.service.js';

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  });
}

test('offline service works in live preview mode without DB login', async () => {
  const originalFetch = globalThis.fetch;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalSecret = env.playbackSigningSecret;
  const originalBase = env.phimApiBaseUrl;

  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.playbackSigningSecret = 'test-playback-signing-secret-32-bytes';
  env.phimApiBaseUrl = 'https://phimapi.test';

  globalThis.fetch = async (url) => {
    const pathname = new URL(url).pathname;
    if (pathname === '/phim/offline-live-film') {
      return jsonResponse({
        status: true,
        movie: {
          slug: 'offline-live-film',
          name: 'Offline Live Film',
          type: 'single',
          category: [],
          country: [],
        },
        episodes: [
          {
            server_name: 'Vietsub #1',
            server_data: [
              {
                slug: 'full',
                name: 'Full',
                link_m3u8: 'https://cdn.example.com/offline/master.m3u8',
              },
            ],
          },
        ],
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const detail = await getLiveTitleBySlug('offline-live-film');
    const episodeId = detail.episodes[0].id;

    const authorized = await authorizeOfflineDownload({
      userId: null,
      episodeId,
      deviceFingerprint: 'win-device-001',
      platform: 'windows',
      drmMode: 'desktop_aes256',
    });

    assert.equal(authorized.episodeId, episodeId);
    assert.equal(authorized.status, 'active');
    assert.equal(authorized.drmMode, 'desktop_aes256');
    assert.equal(authorized.streamType, 'hls');
    assert.equal(authorized.drmLicenseUrl, null);
    assert.equal(authorized.drmToken, null);

    assert.equal(
      resolveOfflineStreamType({ provider_type: 'widevine_cenc', manifest_url: 'https://cdn.example.com/a.mpd' }),
      'dash'
    );
    assert.equal(
      resolveOfflineStreamType({
        provider_type: 'external_hls',
        manifest_url: 'https://archive.org/download/item/movie.mp4?token=1',
      }),
      'mp4'
    );
    assert.equal(
      resolveOfflineStreamType({
        provider_type: 'external_hls',
        manifest_url: 'https://cdn.example.com/master.m3u8',
      }),
      'hls'
    );

    const token = new URL(authorized.manifestUrl).searchParams.get('token');
    const claims = verifyHlsProxyToken(token, { secret: env.playbackSigningSecret });
    assert.equal(claims.url, 'https://cdn.example.com/offline/master.m3u8');

    await assert.rejects(
      () =>
        authorizeOfflineDownload({
          userId: null,
          episodeId: crypto.randomUUID(),
          deviceFingerprint: 'win-device-001',
          platform: 'windows',
          drmMode: 'desktop_aes256',
        }),
      { statusCode: 404 }
    );

    const downloads = await listOfflineDownloads(null);
    assert.deepEqual(downloads, []);

    const revoked = await revokeOfflineDownload({
      userId: null,
      downloadId: authorized.id,
    });
    assert.deepEqual(revoked, { revoked: true });
  } finally {
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.playbackSigningSecret = originalSecret;
    env.phimApiBaseUrl = originalBase;
  }
});

test('offline service enforces authentication in database mode', async () => {
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  env.hasDatabaseUrl = true;
  env.supabaseRestEnabled = false;

  try {
    await assert.rejects(
      () =>
        authorizeOfflineDownload({
          userId: null,
          episodeId: crypto.randomUUID(),
          deviceFingerprint: 'android-device-001',
          platform: 'android',
          drmMode: 'widevine_offline',
        }),
      { statusCode: 401 }
    );

    await assert.rejects(() => listOfflineDownloads(null), { statusCode: 401 });

    await assert.rejects(
      () =>
        revokeOfflineDownload({
          userId: null,
          downloadId: crypto.randomUUID(),
        }),
      { statusCode: 401 }
    );
  } finally {
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
  }
});

test('offline route forwards accessToken and titleSlug, rehydrates cleared episode index, and awaits resolveLiveStream', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'movie-offline-stage2a-'));
  const originalFetch = globalThis.fetch;
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalSupabaseUrl = env.supabaseUrl;
  const originalSupabaseKey = env.supabasePublishableKey;
  const originalSupabaseJwtAud = env.supabaseJwtAud;
  const originalSecret = env.playbackSigningSecret;
  const originalPhimApiBase = env.phimApiBaseUrl;
  const originalNguoncBase = env.nguoncBaseUrl;
  const originalVsmovBase = env.vsmovBaseUrl;
  const originalOphimBase = env.ophimBaseUrl;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = true;
  env.supabaseUrl = 'https://off-auth.supabase.test';
  env.supabasePublishableKey = 'sb_publishable_key';
  env.supabaseJwtAud = 'authenticated';
  env.playbackSigningSecret = 'test-playback-signing-secret-32-bytes';
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = '';
  env.vsmovBaseUrl = '';
  env.ophimBaseUrl = '';
  clearBillingPlansCacheForTests();
  clearPhimApiCache();
  clearAggregatorCache();

  const { privateKey, publicKey } = await generateKeyPair('ES256');
  const publicJwk = await exportJWK(publicKey);
  publicJwk.kid = 'off-kid-1';
  publicJwk.alg = 'ES256';
  const jwt = await new SignJWT({ email: 'off@test.local' })
    .setProtectedHeader({ alg: 'ES256', kid: 'off-kid-1' })
    .setSubject('user-offline-sub-1')
    .setIssuer('https://off-auth.supabase.test/auth/v1')
    .setAudience('authenticated')
    .setIssuedAt()
    .setExpirationTime('10m')
    .sign(privateKey);

  const authHeadersSeen = [];
  let resolveLiveStreamCalls = 0;

  globalThis.fetch = async (url, init) => {
    const parsed = new URL(String(url));
    if (parsed.hostname === '127.0.0.1') {
      return originalFetch(url, init);
    }
    if (parsed.hostname === 'phimapi.test' && parsed.pathname === '/phim/offline-lazy-series') {
      return jsonResponse({
        status: true,
        movie: {
          slug: 'offline-lazy-series',
          name: 'Offline Lazy Series',
          type: 'series',
          category: [],
          country: [],
        },
        episodes: [
          {
            server_name: 'Vietsub #1',
            server_data: [1, 2, 3, 4].map((n) => ({
              slug: `tap-${n}`,
              name: `Tập ${n}`,
              link_m3u8: `https://cdn.example.com/off-lazy/${n}.m3u8`,
            })),
          },
        ],
      });
    }
    if (parsed.hostname === 'off-auth.supabase.test') {
      if (parsed.pathname === '/auth/v1/.well-known/jwks.json') {
        return jsonResponse({ keys: [publicJwk] });
      }
      if (init?.headers?.Authorization) {
        authHeadersSeen.push({ path: parsed.pathname, auth: init.headers.Authorization });
      }
      if (parsed.pathname === '/rest/v1/profiles') {
        return jsonResponse([{ id: 'user-offline-sub-1', display_name: 'Off', role: 'viewer' }]);
      }
      if (parsed.pathname === '/rest/v1/user_subscriptions') {
        return jsonResponse([
          {
            id: 'sub-1',
            plan_id: 'plan-prem',
            status: 'active',
            current_period_end: new Date(Date.now() + 86400_000).toISOString(),
          },
        ]);
      }
      if (parsed.pathname === '/rest/v1/plans') {
        return jsonResponse([
          {
            id: 'plan-prem',
            code: 'premium_monthly',
            name: 'Premium',
            max_concurrent_streams: 2,
            max_resolution: '1080p',
            allow_offline_download: true,
            max_offline_downloads: 10,
          },
        ]);
      }
    }
    return jsonResponse({}, 404);
  };

  const server = http.createServer(createApp());
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const address = server.address();
  const baseUrl = `http://127.0.0.1:${address.port}`;

  try {
    const detail = await getAggregatedTitleBySlug('offline-lazy-series');
    const ep4 = detail.episodes.find((ep) => ep.episodeNumber === 4);
    assert.ok(ep4);
    await flushEpisodeSlugIndex();

    clearPhimApiCache();
    clearAggregatorCache();

    const res = await originalFetch(`${baseUrl}/v1/offline/authorize`, {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        authorization: `Bearer ${jwt}`,
      },
      body: JSON.stringify({
        episodeId: ep4.id,
        titleSlug: 'offline-lazy-series',
        deviceFingerprint: 'win-off-device-1',
        platform: 'windows',
        drmMode: 'desktop_aes256',
      }),
    });
    assert.equal(res.status, 200);
    const body = await res.json();
    assert.equal(body.episodeId, ep4.id);
    assert.equal(body.streamType, 'hls');
    assert.ok(
      authHeadersSeen.some(
        (h) => h.path === '/rest/v1/user_subscriptions' && h.auth === `Bearer ${jwt}`
      )
    );

    const lazyEpisodeId = crypto.randomUUID();
    indexTitleDetail({
      id: 'title-lazy-stream',
      slug: 'lazy-stream-title',
      title: 'Lazy Stream Title',
      type: 'movie',
      episodes: [
        {
          id: lazyEpisodeId,
          episodeNumber: 1,
          episodeSlug: 'full',
          titleSlug: 'lazy-stream-title',
          titleType: 'movie',
          isFreePreview: true,
          sources: [{ streamType: 'mp4', manifestUrl: '' }],
          resolveLiveStream: async () => {
            resolveLiveStreamCalls += 1;
            return {
              hlsUrl: 'https://cdn.example.com/lazy-resolved/master.m3u8',
              headers: { referer: 'https://player.example.test/' },
            };
          },
        },
      ],
    });

    const lazyRes = await authorizeOfflineDownload({
      userId: null,
      episodeId: lazyEpisodeId,
      titleSlug: 'lazy-stream-title',
      deviceFingerprint: 'win-lazy-1',
      platform: 'windows',
      drmMode: 'desktop_aes256',
    });
    assert.equal(resolveLiveStreamCalls, 1);
    assert.equal(lazyRes.streamType, 'hls');
    const claims = verifyHlsProxyToken(new URL(lazyRes.manifestUrl).searchParams.get('token'), {
      secret: env.playbackSigningSecret,
    });
    assert.equal(claims.url, 'https://cdn.example.com/lazy-resolved/master.m3u8');
    assert.equal(claims.headers.referer, 'https://player.example.test/');
  } finally {
    await new Promise((resolve) => server.close(resolve));
    clearBillingPlansCacheForTests();
    clearPhimApiCache();
    clearAggregatorCache();
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.supabaseUrl = originalSupabaseUrl;
    env.supabasePublishableKey = originalSupabaseKey;
    env.supabaseJwtAud = originalSupabaseJwtAud;
    env.playbackSigningSecret = originalSecret;
    env.phimApiBaseUrl = originalPhimApiBase;
    env.nguoncBaseUrl = originalNguoncBase;
    env.vsmovBaseUrl = originalVsmovBase;
    env.ophimBaseUrl = originalOphimBase;
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

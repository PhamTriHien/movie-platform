import assert from 'node:assert/strict';
import dns from 'node:dns/promises';
import fs from 'node:fs/promises';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import sharp from 'sharp';
import { createApp } from '../../app.js';
import { setRedisClientForTests } from '../../cache/redis.js';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { buildSslConfig } from '../../database/db.js';
import { clearHealthPingCacheForTests } from '../../routes/health.routes.js';
import {
  clearImageProxyCache,
  normalizeResizeOptions,
  proxyRemoteImage,
} from '../../integrations/media-proxy/image-proxy.service.js';
import { parseResolutionHeight, rewriteHlsManifest } from '../../integrations/video-provider/external-hls.provider.js';
import {
  clearAggregatorCache,
  getAggregatedTitleBySlug,
  resolveAnyLiveEpisodeById,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import { clearPhimApiCache, getLiveTitleBySlug } from '../../integrations/video-provider/phimapi.live.js';
import { getWatchProgressByEpisode, upsertWatchProgress } from '../activity/activity.service.js';
import { registerUserDevice, revokeUserDevice } from '../auth/devices.service.js';
import {
  DEFAULT_DRM_TOKEN_TTL_SECONDS,
  DEFAULT_EMBED_TOKEN_TTL_SECONDS,
  DEFAULT_HLS_TOKEN_TTL_SECONDS,
  signDrmToken,
  signEmbedFrameToken,
  signHlsProxyToken,
  verifyDrmToken,
  verifyEmbedFrameToken,
  verifyHlsProxyToken,
} from './playback-token.service.js';
import { billingLocalStore } from '../billing/vouchers.service.js';
import { resolveEpisodeStreamForSync } from './asr-subtitle.service.js';
import {
  _setPlaybackDbQueryForTests,
  createDbPlaybackSession,
  resolveUserEntitlement,
} from './playback-db.js';
import { playbackRouter } from './playback.routes.js';
import {
  buildPlaybackCapabilities,
  clearLiveLeasesForUser,
  createPlaybackSession,
  getCdnHealthSummary,
  getLiveEpisodeSubtitles,
  listActivePlaybackSessions,
  proxyHlsRequest,
  releasePlaybackSession,
  renewPlaybackSession,
  serveSignedEmbedFrame,
} from './playback.service.js';
import {
  clearCdnHealthForTests,
  getCdnOriginHealth,
  recordCdnOutcome,
} from './cdn-health.service.js';
import { resetRateLimitersForTests } from '../../common/security.middleware.js';
import {
  MAX_PLAYLIST_BYTES,
  MAX_SINGLE_SEGMENT_BYTES,
  clearHlsPrewarmCache,
  getOrFetchPlaylist,
  getOrFetchSegment,
} from './hls-prewarm.cache.js';
import { clearAutoSkipCache, submitSkipMarkers } from './skip-markers.service.js';
import { saveStoryBibleGlossary } from './story-bible-store.service.js';
import { clearSubtitleCaches, storeCustomVtt } from './subtitle.service.js';

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  });
}

test('createPlaybackSession signs dedicated tokens for multi-server sources and respects sourceId', async () => {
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
    if (pathname === '/phim/playback-multi-server-film') {
      return jsonResponse({
        status: true,
        movie: {
          slug: 'playback-multi-server-film',
          name: 'Playback Multi Server',
          type: 'single',
          quality: 'FHD',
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
                link_m3u8: 'https://cdn.example.com/vs/master.m3u8',
              },
            ],
          },
          {
            server_name: 'Lồng Tiếng #1',
            server_data: [
              {
                slug: 'full',
                name: 'Full',
                link_m3u8: 'https://cdn.example.com/lt/master.m3u8',
              },
            ],
          },
        ],
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const detail = await getLiveTitleBySlug('playback-multi-server-film');
    const episodeId = detail.episodes[0].id;

    const defaultSession = await createPlaybackSession({
      user: null,
      episodeId,
      deviceFingerprint: 'device-1234',
      platform: 'web',
    });

    assert.equal(defaultSession.sources.length, 2);
    assert.equal(defaultSession.activeSourceId, defaultSession.sources[0].id);
    assert.equal(defaultSession.directManifestUrl, defaultSession.manifestUrl);
    assert.notEqual(defaultSession.directManifestUrl, 'https://cdn.example.com/vs/master.m3u8');

    const secondSource = defaultSession.sources[1];
    assert.equal(defaultSession.sources[0].label, 'Máy chủ 1 · Vietsub');
    assert.equal(defaultSession.sources[0].serverName, 'Máy chủ 1 · Vietsub');
    assert.equal(secondSource.label, 'Máy chủ 2 · Lồng tiếng');
    assert.equal(secondSource.serverName, 'Máy chủ 2 · Lồng tiếng');
    const secondToken = new URL(secondSource.manifestUrl).searchParams.get('token');
    const secondClaims = verifyHlsProxyToken(secondToken, {
      secret: env.playbackSigningSecret,
    });
    assert.equal(secondClaims.url, 'https://cdn.example.com/lt/master.m3u8');
    assert.equal(secondClaims.maxResolution, '720p');

    const selectedSession = await createPlaybackSession({
      user: null,
      episodeId,
      deviceFingerprint: 'device-1234',
      platform: 'web',
      sourceId: secondSource.id,
    });

    assert.equal(selectedSession.activeSourceId, secondSource.id);
    assert.equal(selectedSession.directManifestUrl, selectedSession.manifestUrl);
    assert.notEqual(selectedSession.directManifestUrl, 'https://cdn.example.com/lt/master.m3u8');

    const preferredSession = await createPlaybackSession({
      user: null,
      episodeId,
      deviceFingerprint: 'device-1234',
      platform: 'web',
      preferredLanguage: 'long-tieng',
    });
    assert.equal(preferredSession.activeSourceId, secondSource.id);
  } finally {
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.playbackSigningSecret = originalSecret;
    env.phimApiBaseUrl = originalBase;
  }
});

test('createPlaybackSession returns saved resumePositionSeconds for authenticated live playback', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'playback-resume-test-'));
  const originalFetch = globalThis.fetch;
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalSecret = env.playbackSigningSecret;
  const originalBase = env.phimApiBaseUrl;
  const originalUrl = env.supabaseUrl;
  const originalKey = env.supabasePublishableKey;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.playbackSigningSecret = 'test-playback-signing-secret-32-bytes';
  env.phimApiBaseUrl = 'https://phimapi.test';

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.pathname === '/phim/playback-resume-film') {
      return jsonResponse({
        status: true,
        movie: {
          slug: 'playback-resume-film',
          name: 'Playback Resume Film',
          type: 'single',
          quality: 'FHD',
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
                link_m3u8: 'https://cdn.example.com/resume/master.m3u8',
              },
            ],
          },
        ],
      });
    }
    if (parsed.pathname === '/rest/v1/user_subscriptions') {
      return jsonResponse([]);
    }
    if (parsed.pathname === '/rest/v1/title_rentals') {
      return jsonResponse([]);
    }
    if (parsed.pathname === '/rest/v1/live_watch_progress') {
      assert.equal(parsed.searchParams.get('profile_id'), 'eq.kids-profile');
      return jsonResponse([
        {
          episode_id: parsed.searchParams.get('episode_id').slice(3),
          title_id: 'playback-resume-film',
          title_slug: 'playback-resume-film',
          position_seconds: 615,
          duration_seconds: 1800,
          completed: false,
          profile_id: 'kids-profile',
          updated_at: '2026-10-15T10:00:00.000Z',
        },
      ]);
    }
    return jsonResponse({}, 404);
  };

  try {
    const detail = await getLiveTitleBySlug('playback-resume-film');
    const episodeId = detail.episodes[0].id;
    const user = { id: 'user-resume-1', role: 'viewer' };

    await upsertWatchProgress({
      userId: user.id,
      profileId: 'default',
      episodeId,
      titleId: detail.id,
      titleSlug: detail.slug,
      positionSeconds: 245,
      durationSeconds: 1800,
      completed: false,
    });

    const localResumeSession = await createPlaybackSession({
      user,
      episodeId,
      deviceFingerprint: 'device-resume-1',
      platform: 'web',
      profileId: 'default',
    });
    assert.equal(localResumeSession.resumePositionSeconds, 245);

    await releasePlaybackSession({
      user,
      sessionId: localResumeSession.sessionId,
    });

    env.supabaseRestEnabled = true;
    env.supabaseUrl = 'https://cloud.supabase.test';
    env.supabasePublishableKey = 'sb_publishable_key';

    const cloudResumeSession = await createPlaybackSession({
      user,
      episodeId,
      deviceFingerprint: 'device-resume-1',
      platform: 'web',
      profileId: 'kids-profile',
      accessToken: 'cloud-jwt',
    });
    assert.equal(cloudResumeSession.resumePositionSeconds, 615);
  } finally {
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.playbackSigningSecret = originalSecret;
    env.phimApiBaseUrl = originalBase;
    env.supabaseUrl = originalUrl;
    env.supabasePublishableKey = originalKey;
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

test('HLS resolution cap, range proxy, strict lease ownership, revoked device block, and image CORS proxy', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'playback-hardening-test-'));
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalSecret = env.playbackSigningSecret;
  const originalBase = env.phimApiBaseUrl;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.playbackSigningSecret = 'test-playback-signing-secret-32-bytes';
  env.phimApiBaseUrl = 'https://phimapi.test';
  clearImageProxyCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  assert.equal(parseResolutionHeight('720p'), 720);
  assert.equal(parseResolutionHeight('1080p'), 1080);
  assert.equal(parseResolutionHeight('2160p'), 2160);
  assert.equal(parseResolutionHeight('4k'), 2160);
  assert.equal(parseResolutionHeight('auto'), null);

  const masterManifest = [
    '#EXTM3U',
    '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=854x480',
    '480p/index.m3u8',
    '#EXT-X-STREAM-INF:BANDWIDTH=1500000,RESOLUTION=1280x720',
    '720p/index.m3u8',
    '#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x1080',
    '1080p/index.m3u8',
  ].join('\n');

  const cappedManifest = rewriteHlsManifest({
    manifestText: masterManifest,
    baseUrl: 'https://cdn.example.com/hls/master.m3u8',
    maxResolutionHeight: 720,
    signUrl: (u) => `https://proxy.test/?u=${encodeURIComponent(u)}`,
  });
  assert.ok(cappedManifest.includes('854x480'));
  assert.ok(cappedManifest.includes('1280x720'));
  assert.equal(cappedManifest.includes('1920x1080'), false);

  const highOnlyManifest = [
    '#EXTM3U',
    '#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x1080',
    '1080p/index.m3u8',
    '#EXT-X-STREAM-INF:BANDWIDTH=8000000,RESOLUTION=3840x2160',
    '2160p/index.m3u8',
  ].join('\n');
  const minFallback = rewriteHlsManifest({
    manifestText: highOnlyManifest,
    baseUrl: 'https://cdn.example.com/hls/master.m3u8',
    maxResolutionHeight: 720,
    signUrl: (u) => `https://proxy.test/?u=${encodeURIComponent(u)}`,
  });
  assert.ok(minFallback.includes('1920x1080'));
  assert.equal(minFallback.includes('3840x2160'), false);

  let upstreamRangeSeen = null;
  let imageFetchCount = 0;

  globalThis.fetch = async (url, init) => {
    const parsed = new URL(url);
    if (parsed.pathname === '/phim/hardening-film') {
      return jsonResponse({
        status: true,
        movie: {
          slug: 'hardening-film',
          name: 'Hardening Film',
          type: 'single',
          quality: 'FHD',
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
                link_m3u8: 'https://cdn.example.com/hls/master.m3u8',
              },
            ],
          },
        ],
      });
    }
    if (parsed.hostname === 'cdn.example.com' && parsed.pathname === '/hls/master.m3u8') {
      return new Response(masterManifest, {
        status: 200,
        headers: { 'content-type': 'application/vnd.apple.mpegurl' },
      });
    }
    if (parsed.hostname === 'cdn.example.com' && parsed.pathname === '/hls/seg0.ts') {
      upstreamRangeSeen = init?.headers?.range || init?.headers?.Range || null;
      return new Response(Buffer.from('0123456789'), {
        status: 206,
        headers: {
          'content-type': 'video/mp2t',
          'content-range': 'bytes 0-9/100',
          'accept-ranges': 'bytes',
        },
      });
    }
    if (parsed.hostname === 'img.example.com' && parsed.pathname === '/redirect.jpg') {
      imageFetchCount += 1;
      return new Response(null, {
        status: 302,
        headers: { location: 'https://cdn.img.example.com/poster.webp' },
      });
    }
    if (parsed.hostname === 'cdn.img.example.com' && parsed.pathname === '/poster.webp') {
      imageFetchCount += 1;
      return new Response(Buffer.from('webp-bytes'), {
        status: 200,
        headers: { 'content-type': 'image/webp; charset=utf-8' },
      });
    }
    if (parsed.hostname === 'img.example.com' && parsed.pathname === '/bare-jpg') {
      return new Response(Buffer.from('jpeg-bytes'), {
        status: 200,
        headers: { 'content-type': 'jpg' },
      });
    }
    if (parsed.hostname === 'img.example.com' && parsed.pathname === '/vector.svg') {
      return new Response('<svg></svg>', {
        status: 200,
        headers: { 'content-type': 'image/svg+xml' },
      });
    }
    if (parsed.hostname === 'img.example.com' && parsed.pathname === '/huge.jpg') {
      return new Response(Buffer.alloc(16), {
        status: 200,
        headers: {
          'content-type': 'image/jpeg',
          'content-length': String(13 * 1024 * 1024),
        },
      });
    }
    if (parsed.hostname === 'i.ytimg.com' && parsed.pathname === '/vi/gqk1KmNDYWI/hq720.jpg') {
      return new Response(null, { status: 404 });
    }
    if (parsed.hostname === 'i.ytimg.com' && parsed.pathname === '/vi/gqk1KmNDYWI/sddefault.jpg') {
      imageFetchCount += 1;
      return new Response(Buffer.from('yt-sd-bytes'), {
        status: 200,
        headers: { 'content-type': 'image/jpeg' },
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const playlistToken = signHlsProxyToken({
      url: 'https://cdn.example.com/hls/master.m3u8',
      sessionId: 'sess-1',
      episodeId: 'ep-1',
      maxResolution: '720p',
    });
    const proxiedMaster = await proxyHlsRequest({ token: playlistToken });
    assert.equal(proxiedMaster.isPlaylist, true);
    assert.equal(proxiedMaster.body.includes('1920x1080'), false);
    const childMatch = proxiedMaster.body.match(/token=([^\s]+)/);
    assert.ok(childMatch);
    const childClaims = verifyHlsProxyToken(decodeURIComponent(childMatch[1]), {
      secret: env.playbackSigningSecret,
    });
    assert.equal(childClaims.maxResolution, '720p');

    const segToken = signHlsProxyToken({
      url: 'https://cdn.example.com/hls/seg0.ts',
      sessionId: 'sess-1',
      episodeId: 'ep-1',
      maxResolution: '720p',
    });
    const proxiedSeg = await proxyHlsRequest({ token: segToken, rangeHeader: 'bytes=0-9' });
    assert.equal(upstreamRangeSeen, 'bytes=0-9');
    assert.equal(proxiedSeg.status, 206);
    assert.equal(proxiedSeg.contentRange, 'bytes 0-9/100');
    assert.equal(proxiedSeg.acceptRanges, 'bytes');

    const proxiedStream = await proxyHlsRequest({
      token: segToken,
      rangeHeader: 'bytes=0-9',
      stream: true,
    });
    assert.equal(proxiedStream.status, 206);
    assert.ok(proxiedStream.stream);
    const chunks = [];
    for await (const chunk of proxiedStream.stream) {
      chunks.push(Buffer.from(chunk));
    }
    assert.equal(Buffer.concat(chunks).toString('utf8'), '0123456789');

    const detail = await getLiveTitleBySlug('hardening-film');
    const episodeId = detail.episodes[0].id;
    const owner = { id: 'owner-user-1', role: 'viewer' };
    const other = { id: 'other-user-2', role: 'viewer' };

    const device = await registerUserDevice({
      userId: owner.id,
      deviceFingerprint: 'owner-dev-01',
      platform: 'web',
      deviceName: 'Web Chrome',
    });

    const ownerSession = await createPlaybackSession({
      user: owner,
      episodeId,
      deviceFingerprint: 'owner-dev-01',
      platform: 'web',
    });

    await assert.rejects(
      () => renewPlaybackSession({ user: null, sessionId: ownerSession.sessionId }),
      (err) => err instanceof HttpError && err.statusCode === 401
    );
    await assert.rejects(
      () => renewPlaybackSession({ user: other, sessionId: ownerSession.sessionId }),
      (err) => err instanceof HttpError && err.statusCode === 403
    );
    await assert.rejects(
      () => releasePlaybackSession({ user: null, sessionId: ownerSession.sessionId }),
      (err) => err instanceof HttpError && err.statusCode === 401
    );
    await assert.rejects(
      () => releasePlaybackSession({ user: other, sessionId: ownerSession.sessionId }),
      (err) => err instanceof HttpError && err.statusCode === 403
    );

    const renewed = await renewPlaybackSession({
      user: owner,
      sessionId: ownerSession.sessionId,
      positionSeconds: 185,
      durationSeconds: 1500,
    });
    assert.equal(renewed.ok, true);
    const savedProgress = await getWatchProgressByEpisode({
      userId: owner.id,
      episodeId,
    });
    assert.equal(savedProgress?.positionSeconds, 185);

    await releasePlaybackSession({ user: owner, sessionId: ownerSession.sessionId });

    await revokeUserDevice({ userId: owner.id, deviceId: device.id });
    await assert.rejects(
      () =>
        createPlaybackSession({
          user: owner,
          episodeId,
          deviceFingerprint: 'owner-dev-01',
          platform: 'web',
        }),
      (err) => err instanceof HttpError && err.statusCode === 403
    );

    const img1 = await proxyRemoteImage('https://img.example.com/redirect.jpg');
    assert.equal(img1.contentType, 'image/webp');
    assert.equal(img1.buffer.toString(), 'webp-bytes');
    assert.equal(imageFetchCount, 2);

    const img2 = await proxyRemoteImage('https://img.example.com/redirect.jpg');
    assert.equal(img2.contentType, 'image/webp');
    assert.equal(imageFetchCount, 2);

    const bareImg = await proxyRemoteImage('https://img.example.com/bare-jpg');
    assert.equal(bareImg.contentType, 'image/jpeg');
    assert.equal(bareImg.buffer.toString(), 'jpeg-bytes');

    const ytFallbackImg = await proxyRemoteImage('https://i.ytimg.com/vi/gqk1KmNDYWI/hq720.jpg');
    assert.equal(ytFallbackImg.contentType, 'image/jpeg');
    assert.equal(ytFallbackImg.buffer.toString(), 'yt-sd-bytes');
    assert.equal(imageFetchCount, 3);
    const ytFallbackCached = await proxyRemoteImage('https://i.ytimg.com/vi/gqk1KmNDYWI/hq720.jpg');
    assert.equal(ytFallbackCached.buffer.toString(), 'yt-sd-bytes');
    assert.equal(imageFetchCount, 3);

    await assert.rejects(
      () => proxyRemoteImage('https://img.example.com/vector.svg'),
      (err) => err instanceof HttpError && err.statusCode === 415
    );
    await assert.rejects(
      () => proxyRemoteImage('https://img.example.com/huge.jpg'),
      (err) => err instanceof HttpError && err.statusCode === 413
    );
    await assert.rejects(
      () => proxyRemoteImage('http://127.0.0.1/secret.png'),
      (err) => err instanceof HttpError && err.statusCode === 403
    );
  } finally {
    clearImageProxyCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.playbackSigningSecret = originalSecret;
    env.phimApiBaseUrl = originalBase;
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

test('proxyRemoteImage resizes and converts images to WebP via sharp with variant caching', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  clearImageProxyCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  assert.equal(normalizeResizeOptions(), null);
  assert.equal(normalizeResizeOptions({ width: '', height: null, quality: '80' }), null);
  assert.equal(normalizeResizeOptions({ width: 0, height: -5 }), null);
  assert.deepEqual(normalizeResizeOptions({ width: '296', height: '444' }), {
    width: 296,
    height: 444,
    fit: 'cover',
    quality: 82,
  });
  assert.deepEqual(normalizeResizeOptions({ width: 32, height: 4000, fit: 'inside', quality: 99 }), {
    width: 64,
    height: 2560,
    fit: 'inside',
    quality: 92,
  });
  assert.deepEqual(normalizeResizeOptions({ width: 400, quality: 20 }), {
    width: 400,
    height: null,
    fit: 'inside',
    quality: 50,
  });

  const rawPixels = Buffer.alloc(1600 * 900 * 3);
  for (let i = 0; i < rawPixels.length; i += 3) {
    rawPixels[i] = (i * 17) & 255;
    rawPixels[i + 1] = ((i >> 4) * 31) & 255;
    rawPixels[i + 2] = ((i >> 8) * 13) & 255;
  }
  const rawPng = await sharp(rawPixels, {
    raw: { width: 1600, height: 900, channels: 3 },
  })
    .png()
    .toBuffer();

  let fetchCount = 0;
  const targetUrl = 'https://img.example.com/huge-real.png';
  const opaqueUrl = 'https://img.example.com/opaque-tiny.png';
  const gifUrl = 'https://img.example.com/animated.gif';
  const gifPayload = Buffer.from('GIF89a-mock-animated');

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.href === targetUrl) {
      fetchCount += 1;
      return new Response(rawPng, {
        status: 200,
        headers: { 'content-type': 'image/png' },
      });
    }
    if (parsed.href === opaqueUrl) {
      fetchCount += 1;
      return new Response(Buffer.from('opaque-not-an-image'), {
        status: 200,
        headers: { 'content-type': 'image/png' },
      });
    }
    if (parsed.href === gifUrl) {
      fetchCount += 1;
      return new Response(gifPayload, {
        status: 200,
        headers: { 'content-type': 'image/gif' },
      });
    }
    return new Response(null, { status: 404 });
  };

  try {
    const resized = await proxyRemoteImage(targetUrl, {
      width: 296,
      height: 444,
      fit: 'cover',
      quality: 82,
    });
    assert.equal(resized.contentType, 'image/webp');
    assert.equal(resized.cacheControl, 'public, max-age=604800, immutable');
    assert.equal(fetchCount, 1);

    const resizedMeta = await sharp(resized.buffer).metadata();
    assert.equal(resizedMeta.width, 320);
    assert.equal(resizedMeta.height, 480);
    assert.equal(resizedMeta.format, 'webp');
    assert.ok(resized.buffer.length < rawPng.length);

    const resizedCached = await proxyRemoteImage(targetUrl, {
      width: 296,
      height: 444,
      fit: 'cover',
      quality: 82,
    });
    assert.equal(resizedCached.contentType, 'image/webp');
    assert.equal(Buffer.compare(resizedCached.buffer, resized.buffer), 0);
    assert.equal(fetchCount, 1);

    const singleDimResized = await proxyRemoteImage(targetUrl, { width: 400 });
    assert.equal(singleDimResized.contentType, 'image/webp');
    const singleDimMeta = await sharp(singleDimResized.buffer).metadata();
    assert.equal(singleDimMeta.width, 480);
    assert.equal(singleDimMeta.height, 270);
    assert.equal(singleDimMeta.format, 'webp');
    assert.equal(fetchCount, 1);

    const untouched = await proxyRemoteImage(targetUrl);
    assert.equal(untouched.contentType, 'image/png');
    assert.equal(Buffer.compare(untouched.buffer, rawPng), 0);
    assert.equal(fetchCount, 1);

    const opaqueFallback = await proxyRemoteImage(opaqueUrl, {
      width: 296,
      height: 444,
      fit: 'cover',
      quality: 82,
    });
    assert.equal(opaqueFallback.contentType, 'image/png');
    assert.equal(opaqueFallback.buffer.toString(), 'opaque-not-an-image');
    assert.equal(fetchCount, 2);

    const gifPassthrough = await proxyRemoteImage(gifUrl, {
      width: 296,
      height: 444,
      fit: 'cover',
      quality: 82,
    });
    assert.equal(gifPassthrough.contentType, 'image/gif');
    assert.equal(Buffer.compare(gifPassthrough.buffer, gifPayload), 0);
    assert.equal(fetchCount, 3);
  } finally {
    clearImageProxyCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
  }
});

test('renewPlaybackSession preserves lease episode metadata and uses 95% completion threshold', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'movie-playback-hb-meta-'));
  const originalFetch = globalThis.fetch;
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalSecret = env.playbackSigningSecret;
  const originalPhimApiBase = env.phimApiBaseUrl;
  const originalNguoncBase = env.nguoncBaseUrl;
  const originalVsmovBase = env.vsmovBaseUrl;
  const originalOphimBase = env.ophimBaseUrl;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.playbackSigningSecret = 'test-playback-signing-secret-32-bytes';
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = '';
  env.vsmovBaseUrl = '';
  env.ophimBaseUrl = '';
  clearPhimApiCache();
  clearAggregatorCache();

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'phimapi.test' && parsed.pathname === '/phim/hb-metadata-film') {
      return jsonResponse({
        status: true,
        movie: {
          slug: 'hb-metadata-film',
          name: 'Heartbeat Metadata Film',
          type: 'single',
          poster_url: 'https://cdn.example.com/hb-poster.jpg',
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
                link_m3u8: 'https://cdn.example.com/hb/master.m3u8',
              },
            ],
          },
        ],
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const detail = await getAggregatedTitleBySlug('hb-metadata-film');
    const ep = detail.episodes[0];
    const indexedEp = resolveAnyLiveEpisodeById(ep.id);
    assert.equal(indexedEp?.titleName, 'Heartbeat Metadata Film');
    assert.equal(indexedEp?.episodeTitle, 'Full');
    assert.equal(indexedEp?.posterUrl, 'https://cdn.example.com/hb-poster.jpg');

    const user = { id: 'user-pb-hb-1', email: 'hb@test.local' };
    const session = await createPlaybackSession({
      user,
      episodeId: ep.id,
      titleSlug: 'hb-metadata-film',
      profileId: 'kids-hb',
      deviceFingerprint: 'dev-hb-1',
      platform: 'windows',
    });

    await renewPlaybackSession({
      user,
      sessionId: session.sessionId,
      positionSeconds: 949,
      durationSeconds: 1000,
    });

    const almostDone = await getWatchProgressByEpisode({
      userId: user.id,
      profileId: 'kids-hb',
      episodeId: ep.id,
    });
    assert.equal(almostDone.positionSeconds, 949);
    assert.equal(almostDone.completed, false);
    assert.equal(almostDone.title, 'Heartbeat Metadata Film');
    assert.equal(almostDone.episodeTitle, 'Full');
    assert.equal(almostDone.posterUrl, 'https://cdn.example.com/hb-poster.jpg');

    await renewPlaybackSession({
      user,
      sessionId: session.sessionId,
      positionSeconds: 950,
      durationSeconds: 1000,
    });

    const completed = await getWatchProgressByEpisode({
      userId: user.id,
      profileId: 'kids-hb',
      episodeId: ep.id,
    });
    assert.equal(completed.positionSeconds, 950);
    assert.equal(completed.completed, true);

    await releasePlaybackSession({ user, sessionId: session.sessionId });

    const restarted = await createPlaybackSession({
      user,
      episodeId: ep.id,
      titleSlug: 'hb-metadata-film',
      profileId: 'kids-hb',
      deviceFingerprint: 'dev-hb-1',
      platform: 'windows',
    });
    assert.equal(restarted.resumePositionSeconds, 0);
  } finally {
    clearPhimApiCache();
    clearAggregatorCache();
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.playbackSigningSecret = originalSecret;
    env.phimApiBaseUrl = originalPhimApiBase;
    env.nguoncBaseUrl = originalNguoncBase;
    env.vsmovBaseUrl = originalVsmovBase;
    env.ophimBaseUrl = originalOphimBase;
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

test('Stage 3A: buildPlaybackCapabilities, signed embed-frame tokens, and GET /v1/playback/embed-frame HTML route', async () => {
  assert.deepEqual(
    buildPlaybackCapabilities({
      activeStreamType: 'hls',
      sources: [{ streamType: 'hls' }],
      drm: null,
      platform: 'windows',
    }),
    {
      supportsNativeControls: true,
      supportsSubtitles: true,
      supportsAiDubbing: true,
      supportsDownload: true,
      supportsWatchParty: true,
      supportsProgressTracking: true,
    }
  );

  assert.deepEqual(
    buildPlaybackCapabilities({
      activeStreamType: 'embed',
      sources: [{ streamType: 'embed' }],
      drm: null,
      platform: 'windows',
    }),
    {
      supportsNativeControls: false,
      supportsSubtitles: false,
      supportsAiDubbing: false,
      supportsDownload: false,
      supportsWatchParty: false,
      supportsProgressTracking: false,
    }
  );

  assert.equal(
    buildPlaybackCapabilities({
      activeStreamType: 'hls',
      sources: [{ streamType: 'hls' }],
      drm: null,
      platform: 'web',
    }).supportsDownload,
    false
  );

  const originalSecret = env.playbackSigningSecret;
  env.playbackSigningSecret = 'stage3a-embed-test-secret-key-minimum-32-chars';

  const app = createApp();
  const server = http.createServer(app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}`;

  try {
    const token = signEmbedFrameToken({
      url: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
      title: 'Demo Embed Title',
      sessionId: 'sess-1',
      episodeId: 'ep-1',
    });
    const decoded = verifyEmbedFrameToken(token);
    assert.equal(decoded.url, 'https://www.youtube.com/watch?v=dQw4w9WgXcQ');
    assert.throws(() => verifyEmbedFrameToken(`${token}tampered`), /Invalid|tampered|expired/i);

    const rendered = serveSignedEmbedFrame(token);
    assert.ok(rendered.includes('youtube-nocookie.com/embed/dQw4w9WgXcQ'));
    assert.ok(rendered.includes('strict-origin-when-cross-origin'));

    const missingRes = await fetch(`${baseUrl}/v1/playback/embed-frame`);
    assert.equal(missingRes.status, 400);

    const invalidRes = await fetch(`${baseUrl}/v1/playback/embed-frame?token=bad.token.value`);
    assert.equal(invalidRes.status, 401);

    const validRes = await fetch(
      `${baseUrl}/v1/playback/embed-frame?token=${encodeURIComponent(token)}`
    );
    assert.equal(validRes.status, 200);
    assert.ok((validRes.headers.get('content-type') || '').includes('text/html'));
    assert.equal(validRes.headers.get('referrer-policy'), 'strict-origin-when-cross-origin');
    assert.equal(validRes.headers.get('x-frame-options'), null);
    const htmlBody = await validRes.text();
    assert.ok(htmlBody.includes('youtube-nocookie.com/embed/dQw4w9WgXcQ'));
  } finally {
    env.playbackSigningSecret = originalSecret;
    await new Promise((resolve) => server.close(resolve));
  }
});

test('same-device live lease replacement keeps multi-device limit strict and ignores empty fingerprint', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'playback-lease-replace-'));
  const originalFetch = globalThis.fetch;
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalSecret = env.playbackSigningSecret;
  const originalBase = env.phimApiBaseUrl;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.playbackSigningSecret = 'test-playback-signing-secret-32-bytes';
  env.phimApiBaseUrl = 'https://phimapi.test';
  clearPhimApiCache();

  globalThis.fetch = async (url) => {
    const pathname = new URL(url).pathname;
    if (pathname === '/phim/lease-replace-film') {
      return jsonResponse({
        status: true,
        movie: {
          slug: 'lease-replace-film',
          name: 'Lease Replace Film',
          type: 'single',
          quality: 'FHD',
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
                link_m3u8: 'https://cdn.example.com/lease/master.m3u8',
              },
            ],
          },
        ],
      });
    }
    return jsonResponse({}, 404);
  };

  const user = { id: 'lease-replace-user-1', role: 'viewer' };
  try {
    const detail = await getLiveTitleBySlug('lease-replace-film');
    const episodeId = detail.episodes[0].id;

    const first = await createPlaybackSession({
      user,
      episodeId,
      deviceFingerprint: 'device-alpha',
      platform: 'web',
    });

    const replaced = await createPlaybackSession({
      user,
      episodeId,
      deviceFingerprint: 'device-alpha',
      platform: 'web',
    });
    assert.notEqual(replaced.sessionId, first.sessionId);

    await assert.rejects(
      () =>
        createPlaybackSession({
          user,
          episodeId,
          deviceFingerprint: 'device-beta',
          platform: 'web',
        }),
      (err) =>
        err instanceof HttpError &&
        err.statusCode === 429 &&
        err.message === 'Concurrent stream limit (1) reached'
    );

    await assert.rejects(
      () =>
        createPlaybackSession({
          user,
          episodeId,
          deviceFingerprint: '   ',
          platform: 'web',
        }),
      (err) => err instanceof HttpError && err.statusCode === 400
    );

    const renewedReplaced = await renewPlaybackSession({
      user,
      sessionId: replaced.sessionId,
      positionSeconds: 12,
      durationSeconds: 1200,
    });
    assert.equal(renewedReplaced.ok, true);

    await assert.rejects(
      () =>
        createPlaybackSession({
          user,
          episodeId,
          deviceFingerprint: 'device-beta',
          platform: 'web',
        }),
      (err) =>
        err instanceof HttpError &&
        err.statusCode === 429 &&
        err.message === 'Concurrent stream limit (1) reached'
    );

    await assert.rejects(
      () =>
        renewPlaybackSession({
          user,
          sessionId: first.sessionId,
          positionSeconds: 10,
          durationSeconds: 1200,
        }),
      (err) => err instanceof HttpError && err.statusCode === 404
    );

    const replacedAgain = await createPlaybackSession({
      user,
      episodeId,
      deviceFingerprint: 'device-alpha',
      platform: 'web',
    });
    assert.notEqual(replacedAgain.sessionId, replaced.sessionId);
  } finally {
    clearLiveLeasesForUser(user.id);
    clearPhimApiCache();
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.playbackSigningSecret = originalSecret;
    env.phimApiBaseUrl = originalBase;
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

test('rewriteHlsManifest normalizes discontinuities and keeps lowest video variant with audio-only variant', () => {
  const mediaManifest = [
    '#EXTM3U',
    '#EXT-X-VERSION:3',
    '#EXT-X-DISCONTINUITY-SEQUENCE:2',
    '#EXT-X-DISCONTINUITY',
    '#EXT-X-DISCONTINUITY',
    '#EXTINF:6.0,',
    'seg0.ts',
    '#EXT-X-DISCONTINUITY',
    '',
    '#EXT-X-DISCONTINUITY',
    '#EXTINF:6.0,',
    'seg1.ts',
    '#EXT-X-ENDLIST',
  ].join('\n');

  const rewrittenMedia = rewriteHlsManifest({
    manifestText: mediaManifest,
    baseUrl: 'https://cdn.example.com/hls/index.m3u8',
    signUrl: (u) => `https://proxy.test/?u=${encodeURIComponent(u)}`,
  });
  const mediaLines = rewrittenMedia.split('\n');
  assert.ok(mediaLines.includes('#EXT-X-DISCONTINUITY-SEQUENCE:2'));
  const discontinuityIndices = mediaLines
    .map((line, idx) => (line.trim() === '#EXT-X-DISCONTINUITY' ? idx : -1))
    .filter((idx) => idx >= 0);
  assert.equal(discontinuityIndices.length, 1);
  const seg0Idx = mediaLines.findIndex((line) => line.includes('seg0.ts'));
  const seg1Idx = mediaLines.findIndex((line) => line.includes('seg1.ts'));
  assert.ok(discontinuityIndices[0] > seg0Idx && discontinuityIndices[0] < seg1Idx);

  const mixedMaster = [
    '#EXTM3U',
    '#EXT-X-STREAM-INF:BANDWIDTH=128000,CODECS="mp4a.40.2"',
    'audio/index.m3u8',
    '#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x1080',
    '1080p/index.m3u8',
    '#EXT-X-STREAM-INF:BANDWIDTH=8000000,RESOLUTION=3840x2160',
    '2160p/index.m3u8',
  ].join('\n');

  const rewrittenMaster = rewriteHlsManifest({
    manifestText: mixedMaster,
    baseUrl: 'https://cdn.example.com/hls/master.m3u8',
    maxResolutionHeight: 720,
    signUrl: (u) => `https://proxy.test/?u=${encodeURIComponent(u)}`,
  });
  assert.ok(rewrittenMaster.includes(encodeURIComponent('https://cdn.example.com/hls/audio/index.m3u8')));
  assert.ok(rewrittenMaster.includes('1920x1080'));
  assert.equal(rewrittenMaster.includes('3840x2160'), false);
});

test('proxyHlsRequest enforces identity encoding, drops compressed content-length, sniffs text/plain m3u8, and strips PNG/JPEG TS prefixes', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalSecret = env.playbackSigningSecret;

  env.playbackSigningSecret = 'test-playback-signing-secret-32-bytes';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  const tsPayload = Buffer.alloc(188 * 3, 0xaa);
  tsPayload[0] = 0x47;
  tsPayload[188] = 0x47;
  tsPayload[376] = 0x47;

  const pngDisguised = Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    Buffer.from('IEND', 'ascii'),
    Buffer.from([0xae, 0x42, 0x60, 0x82]),
    tsPayload,
  ]);
  const jpegDisguised = Buffer.concat([
    Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10]),
    tsPayload,
  ]);
  const plainPlaylist = ['#EXTM3U', '#EXTINF:4.0,', 'part0.ts', '#EXT-X-ENDLIST'].join('\n');
  const plainNonPlaylist = 'just plain text';

  const seenHeaders = new Map();
  globalThis.fetch = async (url, init) => {
    const parsed = new URL(url);
    seenHeaders.set(parsed.pathname, init?.headers || {});
    if (parsed.pathname === '/hls/gzipped.ts') {
      return new Response(tsPayload, {
        status: 200,
        headers: {
          'content-type': 'video/mp2t',
          'content-encoding': 'gzip',
          'content-length': '42',
        },
      });
    }
    if (parsed.pathname === '/hls/custom-enc.ts') {
      return new Response(tsPayload, {
        status: 200,
        headers: {
          'content-type': 'video/mp2t',
        },
      });
    }
    if (parsed.pathname === '/hls/disguised.png') {
      return new Response(pngDisguised, {
        status: 200,
        headers: {
          'content-type': 'image/png',
          'content-length': String(pngDisguised.byteLength),
        },
      });
    }
    if (parsed.pathname === '/hls/disguised.jpg') {
      return new Response(jpegDisguised, {
        status: 200,
        headers: {
          'content-type': 'image/jpeg',
          'content-length': String(jpegDisguised.byteLength),
        },
      });
    }
    if (parsed.pathname === '/hls/manifest-blob') {
      return new Response(plainPlaylist, {
        status: 200,
        headers: {
          'content-type': 'text/plain; charset=utf-8',
          'content-length': String(Buffer.byteLength(plainPlaylist)),
        },
      });
    }
    if (parsed.pathname === '/hls/plain.txt') {
      return new Response(plainNonPlaylist, {
        status: 200,
        headers: {
          'content-type': 'text/plain',
          'content-length': String(Buffer.byteLength(plainNonPlaylist)),
        },
      });
    }
    return new Response(null, { status: 404 });
  };

  try {
    const gzipToken = signHlsProxyToken({
      url: 'https://cdn.example.com/hls/gzipped.ts',
      sessionId: 's-gzip',
      episodeId: 'e-gzip',
    });
    const gzipBuffered = await proxyHlsRequest({ token: gzipToken, stream: false });
    assert.equal(seenHeaders.get('/hls/gzipped.ts')['accept-encoding'], 'identity');
    assert.equal(gzipBuffered.contentLength, null);
    assert.equal(Buffer.compare(gzipBuffered.body, tsPayload), 0);

    const gzipStreamed = await proxyHlsRequest({ token: gzipToken, stream: true });
    assert.equal(gzipStreamed.contentLength, null);
    assert.ok(gzipStreamed.stream);

    const customEncToken = signHlsProxyToken({
      url: 'https://cdn.example.com/hls/custom-enc.ts',
      headers: { 'Accept-Encoding': 'br' },
      sessionId: 's-enc',
      episodeId: 'e-enc',
    });
    await proxyHlsRequest({ token: customEncToken, stream: false });
    assert.equal(seenHeaders.get('/hls/custom-enc.ts')['Accept-Encoding'], 'br');
    assert.equal(seenHeaders.get('/hls/custom-enc.ts')['accept-encoding'], undefined);

    const pngToken = signHlsProxyToken({
      url: 'https://cdn.example.com/hls/disguised.png',
      sessionId: 's-png',
      episodeId: 'e-png',
    });
    const pngRes = await proxyHlsRequest({ token: pngToken, stream: true });
    assert.equal(pngRes.contentType, 'video/mp2t');
    assert.equal(pngRes.contentLength, String(tsPayload.byteLength));
    assert.equal(pngRes.contentRange, null);
    assert.equal(pngRes.acceptRanges, null);
    assert.equal(Buffer.compare(pngRes.body, tsPayload), 0);

    const jpgToken = signHlsProxyToken({
      url: 'https://cdn.example.com/hls/disguised.jpg',
      sessionId: 's-jpg',
      episodeId: 'e-jpg',
    });
    const jpgRes = await proxyHlsRequest({ token: jpgToken, stream: true });
    assert.equal(jpgRes.contentType, 'video/mp2t');
    assert.equal(jpgRes.contentLength, String(tsPayload.byteLength));
    assert.equal(Buffer.compare(jpgRes.body, tsPayload), 0);

    const sniffToken = signHlsProxyToken({
      url: 'https://cdn.example.com/hls/manifest-blob',
      sessionId: 's-sniff',
      episodeId: 'e-sniff',
    });
    const sniffRes = await proxyHlsRequest({ token: sniffToken, stream: true });
    assert.equal(sniffRes.isPlaylist, true);
    assert.equal(sniffRes.contentType, 'application/vnd.apple.mpegurl; charset=utf-8');
    assert.equal(sniffRes.cacheControl, 'no-store');
    assert.equal(sniffRes.contentRange, null);
    assert.equal(sniffRes.acceptRanges, null);
    assert.ok(sniffRes.body.includes('/v1/playback/hls-proxy?token='));

    const plainToken = signHlsProxyToken({
      url: 'https://cdn.example.com/hls/plain.txt',
      sessionId: 's-plain',
      episodeId: 'e-plain',
    });
    const plainRes = await proxyHlsRequest({ token: plainToken, stream: true });
    assert.equal(plainRes.isPlaylist, false);
    assert.equal(plainRes.contentType, 'text/plain');
    assert.equal(plainRes.contentLength, String(Buffer.byteLength(plainNonPlaylist)));
    assert.equal(plainRes.body.toString('utf8'), plainNonPlaylist);
  } finally {
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.playbackSigningSecret = originalSecret;
  }
});

test('playback token defaults use 4h HLS, 1h embed, and 30m DRM TTLs', () => {
  const secret = 'test-playback-signing-secret-32-bytes';
  const prevHls = process.env.PLAYBACK_HLS_TOKEN_TTL_SECONDS;
  const prevEmbed = process.env.PLAYBACK_EMBED_TOKEN_TTL_SECONDS;
  const prevDrm = process.env.PLAYBACK_DRM_TOKEN_TTL_SECONDS;
  delete process.env.PLAYBACK_HLS_TOKEN_TTL_SECONDS;
  delete process.env.PLAYBACK_EMBED_TOKEN_TTL_SECONDS;
  delete process.env.PLAYBACK_DRM_TOKEN_TTL_SECONDS;

  try {
    const hlsClaims = verifyHlsProxyToken(
      signHlsProxyToken({ url: 'https://cdn.example.com/vod/master.m3u8' }, { secret }),
      { secret }
    );
    assert.equal(hlsClaims.exp - hlsClaims.iat, DEFAULT_HLS_TOKEN_TTL_SECONDS);
    assert.equal(DEFAULT_HLS_TOKEN_TTL_SECONDS, 14400);

    const embedClaims = verifyEmbedFrameToken(
      signEmbedFrameToken({ url: 'https://player.example.com/embed/1' }, { secret }),
      { secret }
    );
    assert.equal(embedClaims.exp - embedClaims.iat, DEFAULT_EMBED_TOKEN_TTL_SECONDS);
    assert.equal(DEFAULT_EMBED_TOKEN_TTL_SECONDS, 3600);

    const drmClaims = verifyDrmToken(
      signDrmToken({ licenseUrl: 'https://license.example.com/wv' }, { secret }),
      { secret }
    );
    assert.equal(drmClaims.exp - drmClaims.iat, DEFAULT_DRM_TOKEN_TTL_SECONDS);
    assert.equal(DEFAULT_DRM_TOKEN_TTL_SECONDS, 1800);
  } finally {
    if (prevHls !== undefined) process.env.PLAYBACK_HLS_TOKEN_TTL_SECONDS = prevHls;
    if (prevEmbed !== undefined) process.env.PLAYBACK_EMBED_TOKEN_TTL_SECONDS = prevEmbed;
    if (prevDrm !== undefined) process.env.PLAYBACK_DRM_TOKEN_TTL_SECONDS = prevDrm;
  }
});

test('heartbeat returns refreshedTokens, 429 includes activeSessions, and forceTakeover evicts oldest session', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'playback-takeover-'));
  const originalFetch = globalThis.fetch;
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalSecret = env.playbackSigningSecret;
  const originalBase = env.phimApiBaseUrl;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.playbackSigningSecret = 'test-playback-signing-secret-32-bytes';
  env.phimApiBaseUrl = 'https://phimapi.test';
  clearPhimApiCache();

  globalThis.fetch = async (url) => {
    const pathname = new URL(url).pathname;
    if (pathname === '/phim/takeover-film') {
      return jsonResponse({
        status: true,
        movie: {
          slug: 'takeover-film',
          name: 'Takeover Film',
          type: 'single',
          quality: 'FHD',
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
                link_m3u8: 'https://cdn.example.com/takeover/master.m3u8',
              },
            ],
          },
        ],
      });
    }
    return jsonResponse({}, 404);
  };

  const user = { id: 'takeover-user-1', role: 'viewer' };
  try {
    const detail = await getLiveTitleBySlug('takeover-film');
    const episodeId = detail.episodes[0].id;

    const first = await createPlaybackSession({
      user,
      episodeId,
      deviceFingerprint: 'tv-living-room',
      deviceName: 'Living Room TV',
      platform: 'windows',
      apiPublicUrl: 'https://api.example.com',
    });

    const hb = await renewPlaybackSession({
      user,
      sessionId: first.sessionId,
      positionSeconds: 1850,
      durationSeconds: 7200,
      apiPublicUrl: 'https://api.example.com',
    });
    assert.equal(hb.ok, true);
    assert.equal(hb.sessionId, first.sessionId);
    assert.equal(hb.leaseExpiresAt, hb.expiresAt);
    assert.equal(hb.positionSeconds, 1850);
    assert.ok(hb.refreshedTokens);
    assert.ok(hb.refreshedTokens.streamUrl.startsWith('https://api.example.com/v1/playback/hls-proxy?token='));
    assert.ok(Date.parse(hb.refreshedTokens.expiresAt) > Date.now() + 10000 * 1000);

    const activeBefore = await listActivePlaybackSessions({ user });
    assert.equal(activeBefore.length, 1);
    assert.equal(activeBefore[0].sessionId, first.sessionId);
    assert.equal(activeBefore[0].deviceName, 'Living Room TV');

    let caught429 = null;
    try {
      await createPlaybackSession({
        user,
        episodeId,
        deviceFingerprint: 'phone-bedroom',
        deviceName: 'Bedroom Phone',
        platform: 'android',
      });
    } catch (err) {
      caught429 = err;
    }
    assert.ok(caught429 instanceof HttpError);
    assert.equal(caught429.statusCode, 429);
    assert.equal(caught429.details?.code, 'CONCURRENT_STREAM_LIMIT');
    assert.equal(Array.isArray(caught429.details?.activeSessions), true);
    assert.equal(caught429.details.activeSessions.length, 1);
    assert.equal(caught429.details.activeSessions[0].sessionId, first.sessionId);
    assert.equal(caught429.details.activeSessions[0].deviceId, 'tv-living-room');
    assert.equal(caught429.details.activeSessions[0].deviceName, 'Living Room TV');
    assert.equal(caught429.details.activeSessions[0].episodeId, episodeId);
    assert.ok(caught429.details.activeSessions[0].startedAt);

    const takenOver = await createPlaybackSession({
      user,
      episodeId,
      deviceFingerprint: 'phone-bedroom',
      deviceName: 'Bedroom Phone',
      platform: 'android',
      forceTakeover: true,
    });
    assert.notEqual(takenOver.sessionId, first.sessionId);

    const activeAfter = await listActivePlaybackSessions({ user });
    assert.equal(activeAfter.length, 1);
    assert.equal(activeAfter[0].sessionId, takenOver.sessionId);
    assert.equal(activeAfter[0].deviceName, 'Bedroom Phone');

    await assert.rejects(
      () => renewPlaybackSession({ user, sessionId: first.sessionId, positionSeconds: 10 }),
      (err) => err instanceof HttpError && err.statusCode === 404
    );
  } finally {
    clearLiveLeasesForUser(user.id);
    clearPhimApiCache();
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.playbackSigningSecret = originalSecret;
    env.phimApiBaseUrl = originalBase;
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

test('rewriteHlsManifest preserves data:, skd:, and blob: URIs while signing external URIs', () => {
  const manifest = [
    '#EXTM3U',
    '#EXT-X-VERSION:5',
    '#EXT-X-KEY:METHOD=AES-128,URI="data:text/plain;base64,AAAAAAAAAAAAAAAAAAAAAA=="',
    '#EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://fairplay.example.com/asset-1",KEYFORMAT="com.apple.streamingkeydelivery"',
    '#EXT-X-MAP:URI="blob:https://player.local/init-segment"',
    '#EXT-X-KEY:METHOD=AES-128,URI="keys/enc.key"',
    '#EXTINF:6.0,',
    'seg0.ts',
    '#EXT-X-ENDLIST',
  ].join('\n');

  const rewritten = rewriteHlsManifest({
    manifestText: manifest,
    baseUrl: 'https://cdn.example.com/hls/playlist.m3u8',
    signUrl: (u) => `https://proxy.test/v1/playback/hls-proxy?u=${encodeURIComponent(u)}`,
  });

  assert.ok(rewritten.includes('URI="data:text/plain;base64,AAAAAAAAAAAAAAAAAAAAAA=="'));
  assert.ok(rewritten.includes('URI="skd://fairplay.example.com/asset-1"'));
  assert.ok(rewritten.includes('URI="blob:https://player.local/init-segment"'));
  assert.ok(
    rewritten.includes(
      `URI="https://proxy.test/v1/playback/hls-proxy?u=${encodeURIComponent('https://cdn.example.com/hls/keys/enc.key')}"`
    )
  );
  assert.ok(
    rewritten.includes(
      `https://proxy.test/v1/playback/hls-proxy?u=${encodeURIComponent('https://cdn.example.com/hls/seg0.ts')}`
    )
  );
});

test('proxyHlsRequest strips disguised TS on application/octet-stream (PNG/GIF/BMP), supports HEAD, retries transient 503/ECONNRESET, and enforces stall timeout', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalSecret = env.playbackSigningSecret;

  env.playbackSigningSecret = 'test-playback-signing-secret-32-bytes';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  const tsPayload = Buffer.alloc(188 * 3, 0xbb);
  tsPayload[0] = 0x47;
  tsPayload[188] = 0x47;
  tsPayload[376] = 0x47;

  const gifDisguised = Buffer.concat([Buffer.from('GIF89a\x01\x00\x01\x00', 'binary'), tsPayload]);
  const bmpDisguised = Buffer.concat([Buffer.from('BM\x10\x00\x00\x00\x00\x00', 'binary'), tsPayload]);

  let flakyAttempts = 0;
  let headMethods = [];

  globalThis.fetch = async (url, init) => {
    const parsed = new URL(url);
    if (parsed.pathname === '/hls/octet-gif.bin') {
      return new Response(gifDisguised, {
        status: 200,
        headers: {
          'content-type': 'application/octet-stream',
          'content-length': String(gifDisguised.byteLength),
        },
      });
    }
    if (parsed.pathname === '/hls/octet-bmp.bin') {
      const splitStream = new ReadableStream({
        start(controller) {
          controller.enqueue(bmpDisguised.subarray(0, 4));
          controller.enqueue(bmpDisguised.subarray(4));
          controller.close();
        },
      });
      return new Response(splitStream, {
        status: 200,
        headers: {
          'content-type': 'application/octet-stream',
          'content-length': String(bmpDisguised.byteLength),
        },
      });
    }
    if (parsed.pathname === '/hls/head-405.mp4') {
      headMethods.push(init?.method);
      if (init?.method === 'HEAD') {
        return new Response(null, { status: 405 });
      }
      return new Response(Buffer.from('x'), {
        status: 206,
        headers: {
          'content-type': 'video/mp4',
          'content-length': '1',
          'content-range': 'bytes 0-0/1024',
          'accept-ranges': 'bytes',
        },
      });
    }
    if (parsed.pathname === '/hls/flaky-503.ts') {
      flakyAttempts += 1;
      if (flakyAttempts === 1) {
        return new Response('temporary overload', { status: 503 });
      }
      return new Response(tsPayload, {
        status: 200,
        headers: { 'content-type': 'video/mp2t', 'content-length': String(tsPayload.byteLength) },
      });
    }
    if (parsed.pathname === '/hls/stalled.ts') {
      const stalledStream = new ReadableStream({
        start(controller) {
          controller.enqueue(tsPayload.subarray(0, 188));
        },
      });
      return new Response(stalledStream, {
        status: 200,
        headers: { 'content-type': 'video/mp2t' },
      });
    }
    return new Response(null, { status: 404 });
  };

  try {
    const gifRes = await proxyHlsRequest({
      token: signHlsProxyToken({ url: 'https://cdn.example.com/hls/octet-gif.bin', sessionId: 's1', episodeId: 'e1' }),
      stream: false,
    });
    assert.equal(gifRes.contentType, 'video/mp2t');
    assert.equal(Buffer.compare(gifRes.body, tsPayload), 0);

    const bmpStreamRes = await proxyHlsRequest({
      token: signHlsProxyToken({ url: 'https://cdn.example.com/hls/octet-bmp.bin', sessionId: 's2', episodeId: 'e2' }),
      stream: true,
    });
    assert.equal(bmpStreamRes.contentType, 'video/mp2t');
    const bmpCollected = bmpStreamRes.stream
      ? Buffer.from(await new Response(bmpStreamRes.stream).arrayBuffer())
      : bmpStreamRes.body;
    assert.equal(Buffer.compare(bmpCollected, tsPayload), 0);

    const headRes = await proxyHlsRequest({
      token: signHlsProxyToken({ url: 'https://cdn.example.com/hls/head-405.mp4', sessionId: 's3', episodeId: 'e3' }),
      method: 'HEAD',
    });
    assert.deepEqual(headMethods, ['HEAD', 'GET']);
    assert.equal(headRes.status, 206);
    assert.equal(headRes.contentType, 'video/mp4');
    assert.equal(headRes.acceptRanges, 'bytes');
    assert.equal(headRes.body.byteLength, 0);

    const flakyRes = await proxyHlsRequest({
      token: signHlsProxyToken({ url: 'https://cdn.example.com/hls/flaky-503.ts', sessionId: 's4', episodeId: 'e4' }),
      stream: false,
    });
    assert.equal(flakyAttempts, 2);
    assert.equal(Buffer.compare(flakyRes.body, tsPayload), 0);

    let resetAttempts = 0;
    const prevFetch = globalThis.fetch;
    globalThis.fetch = async (url, init) => {
      const parsed = new URL(url);
      if (parsed.pathname === '/hls/flaky-reset.ts') {
        resetAttempts += 1;
        if (resetAttempts === 1) {
          const err = new Error('socket hang up');
          err.code = 'ECONNRESET';
          throw err;
        }
        return new Response(tsPayload, {
          status: 200,
          headers: { 'content-type': 'video/mp2t', 'content-length': String(tsPayload.byteLength) },
        });
      }
      return prevFetch(url, init);
    };

    const resetRes = await proxyHlsRequest({
      token: signHlsProxyToken({ url: 'https://cdn.example.com/hls/flaky-reset.ts', sessionId: 's4b', episodeId: 'e4b' }),
      stream: false,
    });
    assert.equal(resetAttempts, 2);
    assert.equal(Buffer.compare(resetRes.body, tsPayload), 0);

    const stalledRes = await proxyHlsRequest({
      token: signHlsProxyToken({ url: 'https://cdn.example.com/hls/stalled.ts', sessionId: 's5', episodeId: 'e5' }),
      stream: true,
      stallTimeoutMs: 40,
    });
    assert.ok(stalledRes.stream);
    const reader = stalledRes.stream.getReader();
    const firstChunk = await reader.read();
    assert.equal(firstChunk.done, false);
    await assert.rejects(() => reader.read(), /stalled/i);

    const app = createApp();
    const httpServer = http.createServer(app);
    await new Promise((resolve) => httpServer.listen(0, '127.0.0.1', resolve));
    const { port } = httpServer.address();
    const baseUrl = `http://127.0.0.1:${port}`;
    try {
      const headToken = signHlsProxyToken({
        url: 'https://cdn.example.com/hls/head-405.mp4',
        sessionId: 's-head-http',
        episodeId: 'e-head-http',
      });
      const httpHeadRes = await originalFetch(
        `${baseUrl}/v1/playback/hls-proxy?token=${encodeURIComponent(headToken)}`,
        { method: 'HEAD' }
      );
      assert.equal(httpHeadRes.status, 206);
      assert.equal(httpHeadRes.headers.get('content-type'), 'video/mp4');
      assert.equal(httpHeadRes.headers.get('accept-ranges'), 'bytes');

      const unauthSessionsRes = await originalFetch(`${baseUrl}/v1/playback/sessions`);
      assert.equal(unauthSessionsRes.status, 401);

      const unauthDeleteRes = await originalFetch(
        `${baseUrl}/v1/playback/sessions/00000000-0000-0000-0000-000000000001`,
        { method: 'DELETE' }
      );
      assert.equal(unauthDeleteRes.status, 401);
    } finally {
      await new Promise((resolve) => httpServer.close(resolve));
    }
  } finally {
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.playbackSigningSecret = originalSecret;
  }
});

test('health diagnostics, X-Request-Id middleware, Swagger production guard, and API db SSL defaults', async () => {
  const prevNodeEnv = process.env.NODE_ENV;
  const prevEnableDocs = process.env.ENABLE_DOCS;
  const prevReject = process.env.DATABASE_SSL_REJECT_UNAUTHORIZED;
  const prevLogLevel = process.env.LOG_LEVEL;
  process.env.LOG_LEVEL = 'silent';

  try {
    delete process.env.DATABASE_SSL_REJECT_UNAUTHORIZED;
    process.env.NODE_ENV = 'production';
    assert.deepEqual(buildSslConfig('postgres://u:p@db.example.com:5432/app'), {
      rejectUnauthorized: true,
    });
    process.env.NODE_ENV = 'development';
    assert.deepEqual(buildSslConfig('postgres://u:p@db.example.com:5432/app'), {
      rejectUnauthorized: false,
    });
    process.env.DATABASE_SSL_REJECT_UNAUTHORIZED = 'true';
    assert.deepEqual(buildSslConfig('postgres://u:p@db.example.com:5432/app'), {
      rejectUnauthorized: true,
    });

    process.env.NODE_ENV = 'production';
    delete process.env.ENABLE_DOCS;
    clearHealthPingCacheForTests();
    const prodApp = createApp();
    const server = http.createServer(prodApp);
    await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
    const { port } = server.address();
    const baseUrl = `http://127.0.0.1:${port}`;
    try {
      const docsRes = await fetch(`${baseUrl}/docs`, { redirect: 'manual' });
      assert.equal(docsRes.status, 404);
      assert.ok(docsRes.headers.get('x-request-id'));

      const healthRes = await fetch(`${baseUrl}/v1/health`, {
        headers: { 'x-request-id': 'req-trace-123' },
      });
      assert.equal(healthRes.status, 200);
      assert.equal(healthRes.headers.get('x-request-id'), 'req-trace-123');
      const healthBody = await healthRes.json();
      assert.ok(healthBody.status === 'ok' || healthBody.status === 'degraded');
      assert.equal(typeof healthBody.uptimeSeconds, 'number');
      assert.equal(typeof healthBody.memory?.rssMb, 'number');
      assert.equal(typeof healthBody.memory?.heapUsedMb, 'number');
      assert.equal(typeof healthBody.checks?.database?.ok, 'boolean');
      assert.equal(typeof healthBody.diagnostics?.playback?.activeLiveLeases, 'number');
    } finally {
      await new Promise((resolve) => server.close(resolve));
    }
  } finally {
    if (prevNodeEnv === undefined) delete process.env.NODE_ENV;
    else process.env.NODE_ENV = prevNodeEnv;
    if (prevEnableDocs === undefined) delete process.env.ENABLE_DOCS;
    else process.env.ENABLE_DOCS = prevEnableDocs;
    if (prevReject === undefined) delete process.env.DATABASE_SSL_REJECT_UNAUTHORIZED;
    else process.env.DATABASE_SSL_REJECT_UNAUTHORIZED = prevReject;
    if (prevLogLevel === undefined) delete process.env.LOG_LEVEL;
    else process.env.LOG_LEVEL = prevLogLevel;
  }
});

test('playback routes expose skip-markers, story-bible glossary, and subtitle export endpoints with auth guards', async () => {
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'playback-wave1b-routes-'));
  const origDataDir = env.dataDir;
  const origHasDb = env.hasDatabaseUrl;
  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  clearSubtitleCaches();

  const app = createApp();
  const server = http.createServer(app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}`;

  try {
    // Skip markers GET & auth guard on POST
    const emptySkipRes = await fetch(`${baseUrl}/v1/playback/skip-markers/naruto?episodeNumber=1`);
    assert.equal(emptySkipRes.status, 200);
    assert.deepEqual(await emptySkipRes.json(), {
      titleSlug: 'naruto',
      episodeNumber: 1,
      skipMarkers: null,
    });

    const unauthPostSkip = await fetch(`${baseUrl}/v1/playback/skip-markers`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ titleSlug: 'naruto', episodeNumber: 1, introStartSeconds: 0, introEndSeconds: 90 }),
    });
    assert.equal(unauthPostSkip.status, 401);

    await submitSkipMarkers({
      user: { id: 'admin-route-1', role: 'admin' },
      titleSlug: 'naruto',
      applyToSeries: true,
      introStartSeconds: 5,
      introEndSeconds: 90,
      outroStartSeconds: 1320,
    });
    const hitSkipRes = await fetch(`${baseUrl}/v1/playback/skip-markers/naruto?episodeNumber=7`);
    assert.equal(hitSkipRes.status, 200);
    const hitSkipJson = await hitSkipRes.json();
    assert.equal(hitSkipJson.titleSlug, 'naruto');
    assert.equal(hitSkipJson.episodeNumber, 7);
    assert.deepEqual(hitSkipJson.skipMarkers, {
      introStartSeconds: 5,
      introEndSeconds: 90,
      outroStartSeconds: 1320,
      source: 'admin',
    });

    // Story Bible GET & auth guard on PUT
    const unauthPutBible = await fetch(`${baseUrl}/v1/playback/story-bible/naruto`, {
      method: 'PUT',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ entries: [{ source: '木叶', target: 'Làng Lá' }] }),
    });
    assert.equal(unauthPutBible.status, 401);

    await saveStoryBibleGlossary({
      titleSlug: 'naruto',
      entries: [{ source: '木叶', target: 'Làng Lá', note: 'Làng ninja' }],
      userId: 'u-route-1',
    });
    const getBibleRes = await fetch(`${baseUrl}/v1/playback/story-bible/naruto`);
    assert.equal(getBibleRes.status, 200);
    const getBibleJson = await getBibleRes.json();
    assert.equal(getBibleJson.titleSlug, 'naruto');
    assert.deepEqual(getBibleJson.entries, [{ source: '木叶', target: 'Làng Lá', note: 'Làng ninja' }]);
    assert.ok(getBibleJson.updatedAt);

    // Subtitle export route
    const cacheId = '22222222-3333-4444-8555-666666666666';
    storeCustomVtt(cacheId, 'WEBVTT\n\n00:00:01.000 --> 00:00:03.250\nLàng Lá muôn năm!\n');
    const exportRes = await fetch(
      `${baseUrl}/v1/playback/subtitles/export?cacheId=${cacheId}&format=srt&filename=naruto-ep1`
    );
    assert.equal(exportRes.status, 200);
    assert.equal(exportRes.headers.get('content-type'), 'application/x-subrip; charset=utf-8');
    assert.equal(exportRes.headers.get('content-disposition'), 'attachment; filename="naruto-ep1.srt"');
    assert.equal(
      await exportRes.text(),
      '1\n00:00:01,000 --> 00:00:03,250\nLàng Lá muôn năm!\n'
    );
  } finally {
    env.dataDir = origDataDir;
    env.hasDatabaseUrl = origHasDb;
    clearSubtitleCaches();
    await new Promise((resolve) => server.close(resolve));
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('v1.0.29: Redis heartbeat skips double Postgres write until completion, active sessions expose live position, and HLS proxy streams image/* TS + caches VOD playlists', async () => {
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'playback-v1029-test-'));
  const origDataDir = env.dataDir;
  const origHasDb = env.hasDatabaseUrl;
  const origDbUrl = env.databaseUrl;
  const origRest = env.supabaseRestEnabled;
  const origSecret = env.playbackSigningSecret;
  const origPhimApi = env.phimApiBaseUrl;
  const origFetch = globalThis.fetch;
  const origLookup = dns.lookup;

  env.dataDir = tempDir;
  env.playbackSigningSecret = 'test-v1029-playback-secret-32-bytes';
  env.phimApiBaseUrl = 'https://phimapi.v1029-test';
  clearHlsPrewarmCache();
  clearPhimApiCache();
  clearAggregatorCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  try {
    // 1. Redis heartbeat skips Postgres upsertWatchProgress while in-progress, flushes on completion (>= 95%)
    env.hasDatabaseUrl = true;
    env.databaseUrl = '';
    const redisStore = new Map();
    const redisHashes = new Map();
    const sessionId = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee';
    const user = { id: 'user-redis-hb-1', role: 'viewer' };
    redisStore.set(
      `playback:session:${sessionId}`,
      JSON.stringify({
        sessionId,
        userId: user.id,
        deviceId: 'dev-redis-1',
        deviceName: 'Living Room',
        platform: 'windows',
        episodeId: 'ep-redis-1',
        titleId: 'title-redis-1',
        titleSlug: 'redis-show',
        episodeSlug: 'ep-1',
        title: 'Redis Show',
        episodeTitle: 'Episode 1',
        profileId: 'default',
        durationSeconds: 1000,
      })
    );

    setRedisClientForTests({
      async get(key) {
        return redisStore.get(key) ?? null;
      },
      async eval() {
        return 1;
      },
      async hset(key, field, value) {
        if (!redisHashes.has(key)) redisHashes.set(key, new Map());
        redisHashes.get(key).set(field, value);
        return 1;
      },
    });

    // In-progress (< 95%) -> handled ONLY by Redis (if Postgres query() were called it would throw 503!)
    const inProgressHb = await renewPlaybackSession({
      user,
      sessionId,
      positionSeconds: 420,
      durationSeconds: 1000,
      isPlaying: false,
    });
    assert.equal(inProgressHb.ok, true);
    assert.equal(inProgressHb.positionSeconds, 420);
    const pendingRaw = redisHashes
      .get('watch_progress:pending')
      ?.get(`${user.id}:default:ep-redis-1`);
    assert.ok(pendingRaw);
    const pending = JSON.parse(pendingRaw);
    assert.equal(pending.positionSeconds, 420);
    assert.equal(pending.completed, false);

    // Completed (>= 95%) -> triggers immediate Postgres flush (throws 503 because env.databaseUrl is empty)
    await assert.rejects(
      () =>
        renewPlaybackSession({
          user,
          sessionId,
          positionSeconds: 960,
          durationSeconds: 1000,
        }),
      (err) => err instanceof HttpError && err.statusCode === 503
    );

    setRedisClientForTests(null);

    // 2. Active live sessions expose latest positionSeconds, durationSeconds, and isPlaying
    env.hasDatabaseUrl = false;
    env.supabaseRestEnabled = false;
    globalThis.fetch = async (url) => {
      const parsed = new URL(url);
      if (parsed.pathname === '/phim/handoff-pos-film') {
        return jsonResponse({
          status: true,
          movie: {
            slug: 'handoff-pos-film',
            name: 'Handoff Film',
            type: 'single',
          },
          episodes: [
            {
              server_name: 'Vietsub #1',
              server_data: [
                {
                  slug: 'full',
                  name: 'Full',
                  link_m3u8: 'https://cdn.example.com/handoff/master.m3u8',
                },
              ],
            },
          ],
        });
      }
      return new Response('not found', { status: 404 });
    };

    const handoffUser = { id: 'handoff-user-1', role: 'viewer' };
    const detail = await getLiveTitleBySlug('handoff-pos-film');
    const epId = detail.episodes[0].id;
    const liveSess = await createPlaybackSession({
      user: handoffUser,
      episodeId: epId,
      deviceFingerprint: 'handoff-dev-1',
      deviceName: 'Desktop App',
      platform: 'windows',
    });
    await renewPlaybackSession({
      user: handoffUser,
      sessionId: liveSess.sessionId,
      positionSeconds: 512,
      durationSeconds: 3600,
      isPlaying: false,
    });
    const active = await listActivePlaybackSessions({ user: handoffUser });
    assert.equal(active.length, 1);
    assert.equal(active[0].positionSeconds, 512);
    assert.equal(active[0].durationSeconds, 3600);
    assert.equal(active[0].isPlaying, false);
    clearLiveLeasesForUser(handoffUser.id);

    // 3. HLS proxy streams multi-chunk disguised image/png MPEG-TS without buffering entire segment + caches VOD playlist 60s
    const tsChunk1 = Buffer.alloc(188 * 3, 0xcc);
    tsChunk1[0] = 0x47;
    tsChunk1[188] = 0x47;
    tsChunk1[376] = 0x47;
    const tsChunk2 = Buffer.alloc(188 * 4, 0xdd);
    const pngHeader = Buffer.concat([
      Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
      Buffer.from('IEND', 'ascii'),
      Buffer.from([0xae, 0x42, 0x60, 0x82]),
    ]);
    const fullDisguisedLen = pngHeader.byteLength + tsChunk1.byteLength + tsChunk2.byteLength;
    let vodFetchCount = 0;
    const vodManifest = ['#EXTM3U', '#EXT-X-VERSION:3', '#EXTINF:6.0,', 'seg0.ts', '#EXT-X-ENDLIST'].join('\n');

    globalThis.fetch = async (url) => {
      const parsed = new URL(url);
      if (parsed.pathname === '/hls/streamed-disguised.png') {
        const multiChunkStream = new ReadableStream({
          start(controller) {
            controller.enqueue(Buffer.concat([pngHeader, tsChunk1]));
            controller.enqueue(tsChunk2);
            controller.close();
          },
        });
        return new Response(multiChunkStream, {
          status: 200,
          headers: {
            'content-type': 'image/png',
            'content-length': String(fullDisguisedLen),
          },
        });
      }
      if (parsed.pathname === '/hls/vod-cached.m3u8') {
        vodFetchCount += 1;
        return new Response(vodManifest, {
          status: 200,
          headers: { 'content-type': 'application/vnd.apple.mpegurl' },
        });
      }
      if (parsed.pathname === '/hls/chunked-huge.txt') {
        const bigPart1 = Buffer.alloc(300 * 1024, 0x41);
        const bigPart2 = Buffer.alloc(300 * 1024, 0x42);
        const chunkedStream = new ReadableStream({
          start(controller) {
            controller.enqueue(bigPart1);
            controller.enqueue(bigPart2);
            controller.close();
          },
        });
        return new Response(chunkedStream, {
          status: 200,
          headers: { 'content-type': 'text/plain' },
        });
      }
      return new Response('not found', { status: 404 });
    };

    const imgStreamToken = signHlsProxyToken({
      url: 'https://cdn.example.com/hls/streamed-disguised.png',
      sessionId: 'sess-img-stream',
      episodeId: 'ep-img-stream',
    });
    const imgStreamRes = await proxyHlsRequest({ token: imgStreamToken, stream: true });
    assert.equal(imgStreamRes.contentType, 'video/mp2t');
    assert.ok(imgStreamRes.stream, 'Expected streaming ReadableStream for multi-chunk image/* TS');
    assert.equal(imgStreamRes.contentLength, String(tsChunk1.byteLength + tsChunk2.byteLength));
    const streamedBytes = Buffer.from(await new Response(imgStreamRes.stream).arrayBuffer());
    assert.equal(Buffer.compare(streamedBytes, Buffer.concat([tsChunk1, tsChunk2])), 0);

    // VOD playlist with #EXT-X-ENDLIST cached for 60s -> 2nd fetch hits cache
    const vodToken = signHlsProxyToken({
      url: 'https://cdn.example.com/hls/vod-cached.m3u8',
      sessionId: 'sess-vod-1',
      episodeId: 'ep-vod-1',
    });
    const vod1 = await proxyHlsRequest({ token: vodToken });
    const vod2 = await proxyHlsRequest({ token: vodToken });
    assert.equal(vod1.isPlaylist, true);
    assert.equal(vod2.isPlaylist, true);
    assert.equal(vodFetchCount, 1);

    // Chunked text/plain >512KB caps sniffing and streams instead of buffering unbounded
    const chunkedToken = signHlsProxyToken({
      url: 'https://cdn.example.com/hls/chunked-huge.txt',
      sessionId: 'sess-chunked-1',
      episodeId: 'ep-chunked-1',
    });
    const chunkedRes = await proxyHlsRequest({ token: chunkedToken, stream: true });
    assert.ok(chunkedRes.stream, 'Expected capped chunked text/plain >512KB to stream');
    const chunkedBytes = Buffer.from(await new Response(chunkedRes.stream).arrayBuffer());
    assert.equal(chunkedBytes.byteLength, 600 * 1024);
  } finally {
    setRedisClientForTests(null);
    clearHlsPrewarmCache();
    clearPhimApiCache();
    clearAggregatorCache();
    dns.lookup = origLookup;
    globalThis.fetch = origFetch;
    env.dataDir = origDataDir;
    env.hasDatabaseUrl = origHasDb;
    env.databaseUrl = origDbUrl;
    env.supabaseRestEnabled = origRest;
    env.playbackSigningSecret = origSecret;
    env.phimApiBaseUrl = origPhimApi;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('hls-prewarm strips disguised PNG/JPEG prefixes on octet-stream/empty MIME segments, rejects oversized .m3u8 manifests, and /v1/devices uses dedicated limiter', async () => {
  const origLookup = dns.lookup;
  const origFetch = globalThis.fetch;
  const origSecret = env.playbackSigningSecret;
  env.playbackSigningSecret = 'test-prewarm-cap-secret-32bytes!';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
  clearHlsPrewarmCache();
  resetRateLimitersForTests();

  try {
    const tsPayload = Buffer.alloc(188 * 3, 0xaa);
    tsPayload[0] = 0x47;
    tsPayload[188] = 0x47;
    tsPayload[376] = 0x47;

    const pngPrefix = Buffer.concat([
      Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
      Buffer.from('IEND', 'ascii'),
      Buffer.from([0xae, 0x42, 0x60, 0x82]),
    ]);
    const jpegPrefix = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46]);

    const pngDisguised = Buffer.concat([pngPrefix, tsPayload]);
    const jpegDisguised = Buffer.concat([jpegPrefix, tsPayload]);

    const fakeFetch = async (url) => {
      const parsed = new URL(url);
      if (parsed.pathname === '/seg/png-octet.ts') {
        return {
          finalUrl: url,
          response: new Response(pngDisguised, {
            status: 200,
            headers: { 'content-type': 'application/octet-stream' },
          }),
        };
      }
      if (parsed.pathname === '/seg/jpeg-binary.ts') {
        return {
          finalUrl: url,
          response: new Response(jpegDisguised, {
            status: 200,
            headers: { 'content-type': 'binary/octet-stream' },
          }),
        };
      }
      if (parsed.pathname === '/seg/png-empty-mime.ts') {
        const res = new Response(pngDisguised, { status: 200 });
        res.headers.delete('content-type');
        return { finalUrl: url, response: res };
      }
      if (parsed.pathname === '/hls/oversized-stream.m3u8') {
        const chunkSize = 512 * 1024;
        const totalChunks = Math.ceil((MAX_PLAYLIST_BYTES + 1024) / chunkSize);
        let sent = 0;
        const hugeStream = new ReadableStream({
          pull(controller) {
            if (sent === 0) {
              controller.enqueue(Buffer.from('#EXTM3U\n'));
            }
            if (sent >= totalChunks) {
              controller.close();
              return;
            }
            controller.enqueue(Buffer.alloc(chunkSize, 0x23));
            sent += 1;
          },
        });
        return {
          finalUrl: url,
          response: new Response(hugeStream, {
            status: 200,
            headers: { 'content-type': 'application/vnd.apple.mpegurl' },
          }),
        };
      }
      return { finalUrl: url, response: new Response('not found', { status: 404 }) };
    };

    const octetSeg = await getOrFetchSegment({
      url: 'https://cdn.example.com/seg/png-octet.ts',
      fetchFn: fakeFetch,
    });
    assert.ok(octetSeg);
    assert.equal(octetSeg.contentType, 'video/mp2t');
    assert.equal(Buffer.compare(octetSeg.body, tsPayload), 0);

    const binarySeg = await getOrFetchSegment({
      url: 'https://cdn.example.com/seg/jpeg-binary.ts',
      fetchFn: fakeFetch,
    });
    assert.ok(binarySeg);
    assert.equal(binarySeg.contentType, 'video/mp2t');
    assert.equal(Buffer.compare(binarySeg.body, tsPayload), 0);

    const emptyMimeSeg = await getOrFetchSegment({
      url: 'https://cdn.example.com/seg/png-empty-mime.ts',
      fetchFn: fakeFetch,
    });
    assert.ok(emptyMimeSeg);
    assert.equal(emptyMimeSeg.contentType, 'video/mp2t');
    assert.equal(Buffer.compare(emptyMimeSeg.body, tsPayload), 0);

    await assert.rejects(
      () =>
        getOrFetchPlaylist({
          url: 'https://cdn.example.com/hls/oversized-stream.m3u8',
          fetchFn: fakeFetch,
        }),
      (err) => err instanceof HttpError && err.statusCode === 413
    );

    // proxyHlsRequest also rejects oversized .m3u8 manifests with 413
    globalThis.fetch = async (url) => {
      const out = await fakeFetch(url);
      return out.response;
    };
    const oversizedToken = signHlsProxyToken({
      url: 'https://cdn.example.com/hls/oversized-stream.m3u8',
      sessionId: 'sess-huge-m3u8',
      episodeId: 'ep-huge-m3u8',
    });
    await assert.rejects(
      () => proxyHlsRequest({ token: oversizedToken }),
      (err) => err instanceof HttpError && err.statusCode === 413
    );

    // /v1/devices uses dedicated 120 req/min limiter independent of /v1/auth (35 req/min)
    const app = createApp();
    const server = http.createServer(app);
    await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
    const { port } = server.address();
    const baseUrl = `http://127.0.0.1:${port}`;
    try {
      const devRes = await origFetch(`${baseUrl}/v1/devices`);
      assert.equal(devRes.headers.get('ratelimit-limit'), '120');
    } finally {
      await new Promise((resolve) => server.close(resolve));
    }
  } finally {
    clearHlsPrewarmCache();
    resetRateLimitersForTests();
    dns.lookup = origLookup;
    globalThis.fetch = origFetch;
    env.playbackSigningSecret = origSecret;
  }
});

test('v1.0.31 CDN health EMA/LRU/decay, manifest probing, multi-server ranking, and /v1/health cdn diagnostics', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalSecret = env.playbackSigningSecret;
  const originalBase = env.phimApiBaseUrl;

  clearCdnHealthForTests();
  clearPhimApiCache();
  clearAggregatorCache();
  clearHealthPingCacheForTests();
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.playbackSigningSecret = 'test-cdn-ranking-secret-key-32-bytes';
  env.phimApiBaseUrl = 'https://phimapi.test';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  try {
    // 1. EMA latency, stall penalty, 10-min decay, and bounded LRU (max 200)
    const t0 = Date.now();
    recordCdnOutcome('https://fast-cdn.example/a.m3u8', { ok: true, latencyMs: 80, statusCode: 200, nowMs: t0 });
    recordCdnOutcome('https://fast-cdn.example/b.m3u8', { ok: true, latencyMs: 120, statusCode: 200, nowMs: t0 + 100 });
    const fastHealth = getCdnOriginHealth('https://fast-cdn.example/a.m3u8', t0 + 100);
    assert.ok(fastHealth.healthScore >= 80, `Expected high healthScore, got ${fastHealth.healthScore}`);
    assert.equal(fastHealth.latencyMs, 92);

    recordCdnOutcome('https://bad-cdn.example/a.m3u8', { ok: false, latencyMs: 1200, statusCode: 503, nowMs: t0 });
    recordCdnOutcome('https://bad-cdn.example/a.m3u8', { ok: false, stalled: true, nowMs: t0 + 50 });
    const badHealth = getCdnOriginHealth('https://bad-cdn.example/a.m3u8', t0 + 50);
    assert.ok(badHealth.healthScore < 35, `Expected low healthScore, got ${badHealth.healthScore}`);

    // 10-minute decay halves effective sample weight
    const decayed = getCdnOriginHealth('https://fast-cdn.example/a.m3u8', t0 + 10 * 60 * 1000 + 100);
    assert.ok(decayed.sampleCount < fastHealth.sampleCount);

    // Bounded LRU caps tracked origins at 200
    for (let i = 0; i < 215; i += 1) {
      recordCdnOutcome(`https://lru-${i}.example/stream.m3u8`, {
        ok: true,
        latencyMs: 100,
        statusCode: 200,
        nowMs: t0 + 200 + i,
      });
    }
    const summaryAfterLru = getCdnHealthSummary(t0 + 500);
    assert.ok(summaryAfterLru.trackedOrigins <= 200);

    // 2. Multi-server live playback ranks dead/slow mirror behind healthy fast stream & attaches metadata
    clearCdnHealthForTests();
    recordCdnOutcome('https://dead-mirror.example/ep1.m3u8', { ok: false, statusCode: 503 });
    recordCdnOutcome('https://dead-mirror.example/ep1.m3u8', { ok: false, statusCode: 503 });
    recordCdnOutcome('https://fast-mirror.example/ep1.m3u8', { ok: true, latencyMs: 65, statusCode: 200 });

    globalThis.fetch = async (url, init) => {
      const parsed = new URL(url);
      if (parsed.pathname === '/phim/cdn-ranked-movie') {
        return jsonResponse({
          status: true,
          movie: {
            slug: 'cdn-ranked-movie',
            name: 'CDN Ranked Movie',
            type: 'single',
            quality: 'FHD',
            category: [],
            country: [],
          },
          episodes: [
            {
              server_name: 'Vietsub #1 (Dead)',
              server_data: [
                {
                  slug: 'full',
                  name: 'Full',
                  link_m3u8: 'https://dead-mirror.example/ep1.m3u8',
                },
              ],
            },
            {
              server_name: 'Vietsub #2 (Fast)',
              server_data: [
                {
                  slug: 'full',
                  name: 'Full',
                  link_m3u8: 'https://fast-mirror.example/ep1.m3u8',
                },
              ],
            },
          ],
        });
      }
      if (parsed.hostname === 'dead-mirror.example') {
        return new Response('unavailable', { status: 503 });
      }
      if (parsed.hostname === 'fast-mirror.example') {
        if ((init?.method || 'GET').toUpperCase() === 'HEAD') {
          return new Response(null, { status: 200, headers: { 'content-type': 'application/vnd.apple.mpegurl' } });
        }
        return new Response('#EXTM3U\n#EXTINF:4.0,\nseg0.ts\n#EXT-X-ENDLIST\n', {
          status: 200,
          headers: { 'content-type': 'application/vnd.apple.mpegurl' },
        });
      }
      return jsonResponse({}, 404);
    };

    const detail = await getLiveTitleBySlug('cdn-ranked-movie');
    const ep = detail.episodes[0];
    const autoRanked = await createPlaybackSession({
      user: null,
      episodeId: ep.id,
      titleSlug: 'cdn-ranked-movie',
      deviceFingerprint: 'device-cdn-rank-1',
      platform: 'web',
    });

    const decodeSourceUpstream = (src) => {
      const tok = new URL(src.manifestUrl).searchParams.get('token');
      return verifyHlsProxyToken(tok).url;
    };

    assert.equal(autoRanked.sources.length, 2);
    assert.equal(decodeSourceUpstream(autoRanked.sources[0]), 'https://fast-mirror.example/ep1.m3u8');
    assert.equal(decodeSourceUpstream(autoRanked.sources[1]), 'https://dead-mirror.example/ep1.m3u8');
    assert.equal(autoRanked.activeSourceId, autoRanked.sources[0].id);
    assert.equal(typeof autoRanked.sources[0].healthScore, 'number');
    assert.equal(typeof autoRanked.sources[0].latencyMs, 'number');
    assert.ok(autoRanked.sources[0].healthScore > autoRanked.sources[1].healthScore);

    // Explicit sourceId still honors user choice
    const deadSource = autoRanked.sources.find((s) => decodeSourceUpstream(s).includes('dead-mirror'));
    const explicitSession = await createPlaybackSession({
      user: null,
      episodeId: ep.id,
      titleSlug: 'cdn-ranked-movie',
      sourceId: deadSource.id,
      deviceFingerprint: 'device-cdn-rank-1',
      platform: 'web',
    });
    assert.equal(explicitSession.activeSourceId, deadSource.id);

    // 3. proxyHlsRequest feeds recordCdnOutcome automatically
    const proxyToken = signHlsProxyToken({
      url: 'https://fast-mirror.example/ep1.m3u8',
      sessionId: 'sess-cdn-track',
      episodeId: ep.id,
    });
    const proxied = await proxyHlsRequest({ token: proxyToken });
    assert.equal(proxied.status, 200);

    // 4. /v1/health surfaces compact diagnostics.cdn summary
    const app = createApp();
    const server = http.createServer(app);
    await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
    const { port } = server.address();
    try {
      const healthRes = await originalFetch(`http://127.0.0.1:${port}/v1/health`);
      assert.equal(healthRes.status, 200);
      const body = await healthRes.json();
      assert.ok(body.diagnostics?.cdn);
      assert.ok(body.diagnostics.cdn.trackedOrigins >= 2);
      assert.ok(body.diagnostics.cdn.healthyOrigins >= 1);
      assert.ok(body.diagnostics.cdn.degradedOrigins >= 1);
      assert.ok(Array.isArray(body.diagnostics.cdn.topSlow));
      assert.ok(Array.isArray(body.diagnostics.cdn.degraded));
    } finally {
      await new Promise((resolve) => server.close(resolve));
    }
  } finally {
    clearCdnHealthForTests();
    clearPhimApiCache();
    clearAggregatorCache();
    clearHealthPingCacheForTests();
    globalThis.fetch = originalFetch;
    dns.lookup = originalLookup;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.playbackSigningSecret = originalSecret;
    env.phimApiBaseUrl = originalBase;
  }
});

test('v1.0.32 Playback DB/Routes/HLS: canceled-but-paid subscription, rented movie full resolution + headers_json probe + AniSkip fallback, VALID_PLATFORMS, live UUID guards, Story Bible RBAC, and bounded HLS proxy', async () => {
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'playback-v1032-'));
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const originalDataDir = env.dataDir;
  const originalSecret = env.playbackSigningSecret;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalRedisUrl = env.redisUrl;

  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.playbackSigningSecret = 'test-signing-secret-v1032';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
  clearCdnHealthForTests();
  clearAutoSkipCache();
  clearHlsPrewarmCache();

  try {
    // 1. resolveUserEntitlement honors status='canceled' with active current_period_end
    let entitlementSql = '';
    _setPlaybackDbQueryForTests(async (sql) => {
      if (sql.includes('FROM movie.user_subscriptions')) {
        entitlementSql = sql;
        return {
          rowCount: 1,
          rows: [
            {
              subscription_id: 'sub-canceled-paid',
              plan_code: 'premium_monthly',
              plan_name: 'Premium',
              max_concurrent_streams: 4,
              max_resolution: '4k',
            },
          ],
        };
      }
      return { rowCount: 0, rows: [] };
    });
    const canceledEnt = await resolveUserEntitlement('00000000-0000-4000-8000-000000000010');
    assert.equal(canceledEnt.hasPaidSubscription, true);
    assert.equal(canceledEnt.maxResolution, '4k');
    assert.equal(canceledEnt.maxConcurrentStreams, 4);
    assert.ok(entitlementSql.includes("'canceled'"));
    assert.ok(entitlementSql.includes('current_period_end IS NULL OR s.current_period_end > now()'));

    // 2. createDbPlaybackSession: rented movie (title_type='movie', free user) gets hasRental=true & 4k, forwards per-asset headers_json, and populates AniSkip fallback
    const userId = '00000000-0000-4000-8000-000000000020';
    const episodeId = '00000000-0000-4000-8000-000000000021';
    await billingLocalStore.mutate((state) => {
      state.rentals = [
        {
          id: 'rental-1',
          userId,
          titleSlug: 'rented-4k-movie',
          status: 'active',
          expiresAt: new Date(Date.now() + 24 * 60 * 60 * 1000).toISOString(),
        },
      ];
    });

    const redisStore = new Map();
    const redisZSets = new Map();
    setRedisClientForTests({
      isReady: true,
      async get(key) {
        return redisStore.get(key) ?? null;
      },
      async set(key, val) {
        redisStore.set(key, val);
        return 'OK';
      },
      async eval(_script, _numKeys, zkey, skey, _dkey, _nowMs, expMs, sid, _max, _ttl, payload) {
        redisStore.set(skey, payload);
        const set = redisZSets.get(zkey) || new Set();
        set.add(sid);
        redisZSets.set(zkey, set);
        return [1, set.size];
      },
      async zrange(zkey) {
        return Array.from(redisZSets.get(zkey) || []);
      },
      async mget(...keys) {
        return keys.map((k) => redisStore.get(k) ?? null);
      },
    });
    env.redisUrl = 'redis://127.0.0.1:6379';

    const probedHeadersByUrl = new Map();
    globalThis.fetch = async (url, init) => {
      const strUrl = String(url);
      if (strUrl.startsWith('https://api.aniskip.com/v2/skip-times/38000/1')) {
        return jsonResponse({
          found: true,
          results: [{ skipType: 'op', interval: { startTime: 25, endTime: 115 } }],
        });
      }
      if (strUrl.startsWith('https://protected-a.example/') || strUrl.startsWith('https://protected-b.example/')) {
        probedHeadersByUrl.set(strUrl, init?.headers || {});
        return new Response('#EXTM3U\n', {
          status: 200,
          headers: { 'content-type': 'application/vnd.apple.mpegurl' },
        });
      }
      return jsonResponse({}, 404);
    };

    _setPlaybackDbQueryForTests(async (sql) => {
      if (sql.includes('FROM movie.episodes e')) {
        return {
          rowCount: 1,
          rows: [
            {
              id: episodeId,
              episode_slug: 'full',
              episode_title: 'Full',
              title_id: '00000000-0000-4000-8000-000000000022',
              episode_number: 1,
              title_slug: 'rented-4k-movie',
              title_name: 'Rented 4K Movie',
              original_title: 'Rented 4K Movie',
              release_year: 2025,
              seo_meta: { malId: 38000 },
              poster_url: null,
              title_type: 'movie',
              is_free_preview: true,
              duration_seconds: 5400,
              intro_start_seconds: null,
              intro_end_seconds: null,
              outro_start_seconds: null,
            },
          ],
        };
      }
      if (sql.includes('FROM movie.media_assets')) {
        return {
          rowCount: 2,
          rows: [
            {
              id: 'asset-a',
              provider_type: 'external_hls',
              provider_name: 'Server A',
              manifest_url: 'https://protected-a.example/master.m3u8',
              drm_protected: false,
              drm_license_url: null,
              drm_key_id: null,
              max_resolution: '4k',
              audio_language: 'vi',
              headers_json: { Referer: 'https://ref-a.example/' },
            },
            {
              id: 'asset-b',
              provider_type: 'external_hls',
              provider_name: 'Server B',
              manifest_url: 'https://protected-b.example/master.m3u8',
              drm_protected: false,
              drm_license_url: null,
              drm_key_id: null,
              max_resolution: '1080p',
              audio_language: 'vi',
              headers_json: { Referer: 'https://ref-b.example/' },
            },
          ],
        };
      }
      if (sql.includes('FROM movie.user_subscriptions')) {
        return { rowCount: 0, rows: [] };
      }
      if (sql.includes('FROM movie.plans')) {
        return {
          rowCount: 1,
          rows: [{ code: 'free', name: 'Miễn phí', max_concurrent_streams: 1, max_resolution: '720p' }],
        };
      }
      if (sql.includes('FROM movie.user_devices')) {
        return { rowCount: 0, rows: [] };
      }
      if (sql.includes('INSERT INTO movie.user_devices')) {
        return { rowCount: 1, rows: [{ id: 'dev-uuid-1' }] };
      }
      if (sql.includes('FROM movie.subtitle_tracks')) {
        return {
          rowCount: 1,
          rows: [
            {
              id: 'sub-1',
              language_code: 'vi',
              label: 'Tiếng Việt',
              format: 'vtt',
              url: 'https://cdn.example/sub.vtt',
              is_default: true,
            },
          ],
        };
      }
      return { rowCount: 0, rows: [] };
    });

    const dbSession = await createDbPlaybackSession({
      user: { id: userId, role: 'viewer' },
      episodeId,
      deviceFingerprint: 'device-rental-4k',
      platform: 'web',
      deviceName: 'Web',
    });
    assert.equal(dbSession.entitlement.hasRental, true);
    assert.equal(dbSession.maxResolution, '4k');
    assert.equal(dbSession.entitlement.maxResolution, '4k');
    assert.equal(probedHeadersByUrl.get('https://protected-a.example/master.m3u8')?.Referer, 'https://ref-a.example/');
    assert.equal(probedHeadersByUrl.get('https://protected-b.example/master.m3u8')?.Referer, 'https://ref-b.example/');
    assert.deepEqual(dbSession.skipMarkers, {
      introStartSeconds: 25,
      introEndSeconds: 115,
      outroStartSeconds: null,
      source: 'aniskip',
    });

    // 3. VALID_PLATFORMS accepts ios, desktop, tv, android_tv (fails with 404 Episode not found, not 400 Invalid platform)
    for (const plat of ['ios', 'desktop', 'tv', 'android_tv']) {
      await assert.rejects(
        () =>
          createPlaybackSession({
            user: null,
            episodeId: 'nonexistent-live-ep-id',
            deviceFingerprint: 'device-plat-check',
            platform: plat,
          }),
        (err) => err instanceof HttpError && err.statusCode === 404
      );
    }

    // 4. Non-UUID live slugs do not crash with Postgres 22P02 when env.hasDatabaseUrl=true
    env.hasDatabaseUrl = true;
    await assert.rejects(
      () => getLiveEpisodeSubtitles('ophim:non-uuid-slug:1'),
      (err) => err instanceof HttpError && err.statusCode === 404
    );
    await assert.rejects(
      () => resolveEpisodeStreamForSync({ episodeId: 'ophim:non-uuid-slug:1' }),
      (err) => err instanceof HttpError && err.statusCode === 404
    );
    env.hasDatabaseUrl = false;

    // 5. PUT /story-bible/:titleSlug requires admin/moderator role (403 for viewer, 200 for admin)
    const storyBiblePutLayer = playbackRouter.stack.find(
      (layer) => layer.route?.path === '/story-bible/:titleSlug' && layer.route.methods.put
    );
    assert.ok(storyBiblePutLayer, 'Expected PUT /story-bible/:titleSlug route');
    const putHandler = storyBiblePutLayer.route.stack[storyBiblePutLayer.route.stack.length - 1].handle;
    await assert.rejects(
      () =>
        putHandler(
          {
            user: { id: 'viewer-1', role: 'viewer' },
            params: { titleSlug: 'rbac-title' },
            body: { entries: [{ source: 'Naruto', target: 'Naruto' }] },
          },
          { json: () => {} }
        ),
      (err) => err instanceof HttpError && err.statusCode === 403
    );
    let savedByAdmin = null;
    await putHandler(
      {
        user: { id: 'admin-1', role: 'admin' },
        params: { titleSlug: 'rbac-title' },
        body: { entries: [{ source: 'Naruto', target: 'Naruto', note: 'Main' }] },
      },
      {
        json(payload) {
          savedByAdmin = payload;
        },
      }
    );
    assert.equal(savedByAdmin?.titleSlug, 'rbac-title');
    assert.equal(savedByAdmin?.entries?.length, 1);

    // 6. HLS proxy cancels body on 502 and caps buffered response at MAX_SINGLE_SEGMENT_BYTES (413)
    let cancelled502Body = false;
    globalThis.fetch = async (url) => {
      if (String(url).includes('fail-502')) {
        return {
          ok: false,
          status: 502,
          headers: new Headers(),
          body: {
            cancel: async () => {
              cancelled502Body = true;
            },
          },
        };
      }
      return new Response(Buffer.alloc(16), {
        status: 200,
        headers: {
          'content-type': 'video/mp2t',
          'content-length': String(MAX_SINGLE_SEGMENT_BYTES + 1024),
        },
      });
    };
    const failTok = signHlsProxyToken({ url: 'https://cdn.example/fail-502.ts', sessionId: 's1', episodeId: 'e1' });
    await assert.rejects(
      () => proxyHlsRequest({ token: failTok, stream: false }),
      (err) => err instanceof HttpError && err.statusCode === 502
    );
    assert.equal(cancelled502Body, true);

    const bigTok = signHlsProxyToken({ url: 'https://cdn.example/huge-seg.ts', sessionId: 's2', episodeId: 'e2' });
    await assert.rejects(
      () => proxyHlsRequest({ token: bigTok, stream: false }),
      (err) => err instanceof HttpError && err.statusCode === 413
    );
  } finally {
    _setPlaybackDbQueryForTests(null);
    setRedisClientForTests(null);
    clearCdnHealthForTests();
    clearAutoSkipCache();
    clearHlsPrewarmCache();
    globalThis.fetch = originalFetch;
    dns.lookup = originalLookup;
    env.hasDatabaseUrl = originalHasDb;
    env.dataDir = originalDataDir;
    env.playbackSigningSecret = originalSecret;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.redisUrl = originalRedisUrl;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

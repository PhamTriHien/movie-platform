import assert from 'node:assert/strict';
import dns from 'node:dns/promises';
import fs from 'node:fs/promises';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import sharp from 'sharp';
import { createApp } from '../../app.js';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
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
  signEmbedFrameToken,
  signHlsProxyToken,
  verifyEmbedFrameToken,
  verifyHlsProxyToken,
} from './playback-token.service.js';
import {
  buildPlaybackCapabilities,
  createPlaybackSession,
  proxyHlsRequest,
  releasePlaybackSession,
  renewPlaybackSession,
  serveSignedEmbedFrame,
} from './playback.service.js';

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
    assert.equal(resized.cacheControl, 'public, max-age=86400');
    assert.equal(fetchCount, 1);

    const resizedMeta = await sharp(resized.buffer).metadata();
    assert.equal(resizedMeta.width, 296);
    assert.equal(resizedMeta.height, 444);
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
    assert.equal(singleDimMeta.width, 400);
    assert.equal(singleDimMeta.height, 225);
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

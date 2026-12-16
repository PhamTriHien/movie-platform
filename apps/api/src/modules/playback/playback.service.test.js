import assert from 'node:assert/strict';
import dns from 'node:dns/promises';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { clearImageProxyCache, proxyRemoteImage } from '../../integrations/media-proxy/image-proxy.service.js';
import { parseResolutionHeight, rewriteHlsManifest } from '../../integrations/video-provider/external-hls.provider.js';
import { getLiveTitleBySlug } from '../../integrations/video-provider/phimapi.live.js';
import { getWatchProgressByEpisode, upsertWatchProgress } from '../activity/activity.service.js';
import { registerUserDevice, revokeUserDevice } from '../auth/devices.service.js';
import { signHlsProxyToken, verifyHlsProxyToken } from './playback-token.service.js';
import {
  createPlaybackSession,
  proxyHlsRequest,
  releasePlaybackSession,
  renewPlaybackSession,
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
    assert.equal(secondSource.serverName, 'Lồng Tiếng #1');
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

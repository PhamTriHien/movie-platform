import assert from 'node:assert/strict';
import dns from 'node:dns/promises';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { createApp } from '../../app.js';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import {
  clearMacCmsCache,
  getMacCmsShortDramas,
  resolveMacCmsEpisodeById,
} from '../../integrations/video-provider/maccms.live.js';
import { clearAggregatorCache } from '../../integrations/video-provider/multi-source.aggregator.js';
import { verifyHlsProxyToken } from '../playback/playback-token.service.js';
import {
  clearShortsCache,
  getShortEpisodes,
  getShortsFeed,
  resolveShortEpisodeById,
  resolveShortStream,
  toggleShortLike,
} from './shorts.service.js';

const FORBIDDEN_KEYS = new Set(['source', 'sourceLabel', 'provider', 'providerLabel', 'serverName', 'serverTag']);
const FORBIDDEN_TEXT_RE = /\b(?:ffzy|bfzy|dzzy|changzhang|dytt|jiji|peertube|feifan|baofeng|dazhong)\b/i;

function assertNoSourceLeaks(value, trail = 'root') {
  if (Array.isArray(value)) {
    value.forEach((entry, idx) => assertNoSourceLeaks(entry, `${trail}[${idx}]`));
    return;
  }
  if (value && typeof value === 'object') {
    for (const [key, entry] of Object.entries(value)) {
      assert.equal(FORBIDDEN_KEYS.has(key), false, `Forbidden key "${key}" leaked at ${trail}`);
      if (typeof entry === 'string' && key !== 'streamUrl' && key !== 'posterUrl' && key !== 'backdropUrl') {
        assert.equal(
          FORBIDDEN_TEXT_RE.test(entry),
          false,
          `Forbidden provider name leaked at ${trail}.${key}: ${entry}`
        );
      }
      assertNoSourceLeaks(entry, `${trail}.${key}`);
    }
  }
}

function makeDramaListPayload() {
  return {
    list: [
      {
        vod_id: '1001',
        type_id: 36,
        type_name: '短剧',
        vod_name: 'Compiled Full Movie',
        vod_remarks: '全集',
        vod_pic: 'https://img.example.com/1001.jpg',
        vod_content: 'Single compiled video should be filtered out',
        vod_year: '2026',
        vod_time: '2026-05-01 12:00:00',
        vod_play_from: 'ffm3u8',
        vod_play_url: '全集$https://cdn.example.com/1001/full.m3u8',
      },
      {
        vod_id: '1002',
        type_id: 36,
        type_name: '短剧',
        vod_name: 'Two Episode Drama',
        vod_remarks: '更新至2集',
        vod_pic: 'https://img.example.com/1002.jpg',
        vod_content: '<p>A concise multi-episode drama.</p>',
        vod_year: '2026',
        vod_time: '2026-05-02 12:00:00',
        vod_play_from: 'ffm3u8',
        vod_play_url:
          '第01集$https://cdn.example.com/1002/ep1.m3u8#第02集$https://cdn.example.com/1002/ep2.m3u8',
      },
      {
        vod_id: '1003',
        type_id: 36,
        type_name: '短剧',
        vod_name: 'Embed Mixed Single HLS',
        vod_remarks: '更新至2集',
        vod_pic: 'https://img.example.com/1003.jpg',
        vod_content: 'Only one direct stream',
        vod_year: '2026',
        vod_play_from: 'ffm3u8',
        vod_play_url:
          '第01集$https://player.example.com/embed/1003#第02集$https://cdn.example.com/1003/ep2.m3u8',
      },
      {
        vod_id: '1004',
        type_id: 36,
        type_name: '短剧',
        vod_name: 'Three Episode Drama',
        vod_remarks: '完结',
        vod_pic: 'https://img.example.com/1004.jpg',
        vod_content: 'Another multi-episode drama.',
        vod_year: '2025',
        vod_play_from: 'ffm3u8',
        vod_play_url:
          '第01集$https://cdn.example.com/1004/ep1.m3u8#第02集$https://cdn.example.com/1004/ep2.m3u8#第03集$https://cdn.example.com/1004/ep3.m3u8',
      },
    ],
  };
}

async function withTestEnv(fn) {
  const original = {
    dataDir: env.dataDir,
    hasDatabaseUrl: env.hasDatabaseUrl,
    supabaseRestEnabled: env.supabaseRestEnabled,
    playbackSigningSecret: env.playbackSigningSecret,
    titleTranslateBaseUrl: env.titleTranslateBaseUrl,
    apiPublicUrl: env.apiPublicUrl,
    ffzyBaseUrl: env.ffzyBaseUrl,
    bfzyBaseUrl: env.bfzyBaseUrl,
    dzzyBaseUrl: env.dzzyBaseUrl,
    changzhangBaseUrl: env.changzhangBaseUrl,
    dyttBaseUrl: env.dyttBaseUrl,
    jijiBaseUrl: env.jijiBaseUrl,
    peerTubeSearchBaseUrl: env.peerTubeSearchBaseUrl,
    archiveBaseUrl: env.archiveBaseUrl,
    odyseeApiBaseUrl: env.odyseeApiBaseUrl,
    acfunBaseUrl: env.acfunBaseUrl,
    fetch: globalThis.fetch,
    lookup: dns.lookup,
  };

  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'shorts-test-'));
  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.playbackSigningSecret = 'test-shorts-signing-secret';
  env.titleTranslateBaseUrl = '';
  env.apiPublicUrl = 'https://api.test';
  env.ffzyBaseUrl = 'https://ff.test/api.php/provide/vod';
  env.bfzyBaseUrl = 'https://bf.test/api.php/provide/vod';
  env.dzzyBaseUrl = 'https://dz.test/api.php/provide/vod';
  env.changzhangBaseUrl = 'https://cz.test/api.php/provide/vod';
  env.dyttBaseUrl = 'https://dy.test/api.php/provide/vod';
  env.jijiBaseUrl = 'https://jj.test/api.php/provide/vod';
  env.peerTubeSearchBaseUrl = 'https://pt.test';
  env.archiveBaseUrl = 'https://ia.test';
  env.odyseeApiBaseUrl = 'https://od.test';
  env.acfunBaseUrl = 'https://ac.test';

  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
  clearMacCmsCache();
  clearAggregatorCache();
  clearShortsCache();

  try {
    await fn({ tempDir, originalFetch: original.fetch });
  } finally {
    globalThis.fetch = original.fetch;
    dns.lookup = original.lookup;
    env.dataDir = original.dataDir;
    env.hasDatabaseUrl = original.hasDatabaseUrl;
    env.supabaseRestEnabled = original.supabaseRestEnabled;
    env.playbackSigningSecret = original.playbackSigningSecret;
    env.titleTranslateBaseUrl = original.titleTranslateBaseUrl;
    env.apiPublicUrl = original.apiPublicUrl;
    env.ffzyBaseUrl = original.ffzyBaseUrl;
    env.bfzyBaseUrl = original.bfzyBaseUrl;
    env.dzzyBaseUrl = original.dzzyBaseUrl;
    env.changzhangBaseUrl = original.changzhangBaseUrl;
    env.dyttBaseUrl = original.dyttBaseUrl;
    env.jijiBaseUrl = original.jijiBaseUrl;
    env.peerTubeSearchBaseUrl = original.peerTubeSearchBaseUrl;
    env.archiveBaseUrl = original.archiveBaseUrl;
    env.odyseeApiBaseUrl = original.odyseeApiBaseUrl;
    env.acfunBaseUrl = original.acfunBaseUrl;
    clearMacCmsCache();
    clearAggregatorCache();
    clearShortsCache();
    await fs.rm(tempDir, { recursive: true, force: true });
  }
}

test('getMacCmsShortDramas filters out single-episode and embed-only items and populates episodeIndex', async () => {
  await withTestEnv(async () => {
    const requestedUrls = [];
    globalThis.fetch = async (url) => {
      requestedUrls.push(String(url));
      return new Response(JSON.stringify(makeDramaListPayload()), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      });
    };

    const dramas = await getMacCmsShortDramas({ providerKey: 'ffzy', page: 1, limit: 12 });
    assert.equal(requestedUrls.length, 1);
    assert.match(requestedUrls[0], /ac=detail&t=36&pg=1/);
    assert.deepEqual(
      dramas.map((d) => d.titleSlug),
      ['ff:1002', 'ff:1004']
    );
    assert.equal(dramas[0].episodes.length, 2);
    assert.deepEqual(
      dramas[0].episodes.map((ep) => ep.label),
      ['Tập 1', 'Tập 2']
    );
    assert.equal(dramas[0].countryCode, 'trung-quoc');
    assert.equal(dramas[0].countryName, 'Trung Quốc');

    const indexedEp1 = resolveMacCmsEpisodeById(dramas[0].episodes[0].episodeId);
    assert.ok(indexedEp1);
    assert.equal(indexedEp1.titleSlug, 'ff:1002');
    assert.equal(indexedEp1.manifestUrl, 'https://cdn.example.com/1002/ep1.m3u8');
  });
});

test('shorts.service hides source metadata, signs HLS proxy tokens, registers ASR episodes, and persists likes', async () => {
  await withTestEnv(async () => {
    const dramaDetail = {
      list: [makeDramaListPayload().list[1]],
    };
    const clipUuid = '11111111-2222-4333-8444-555555555555';

    globalThis.fetch = async (url) => {
      const target = String(url);
      if (target.startsWith('https://ff.test/') && target.includes('ids=1002')) {
        return new Response(JSON.stringify(dramaDetail), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        });
      }
      if (target.startsWith('https://ff.test/')) {
        return new Response(JSON.stringify(makeDramaListPayload()), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        });
      }
      if (target.startsWith('https://pt.test/api/v1/search/videos')) {
        return new Response(
          JSON.stringify({
            data: [
              {
                uuid: clipUuid,
                name: 'Short Indie Clip',
                description: 'A 90 second clip',
                duration: 90,
                tags: ['short'],
                previewPath: '/static/previews/clip.jpg',
                account: { host: 'videos.example.org' },
              },
              {
                uuid: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee',
                name: 'Too Long Clip',
                duration: 300,
                previewPath: '/static/previews/long.jpg',
                account: { host: 'videos.example.org' },
              },
            ],
          }),
          { status: 200, headers: { 'content-type': 'application/json' } }
        );
      }
      if (target.startsWith('https://ia.test/advancedsearch.php')) {
        return new Response(
          JSON.stringify({
            response: {
              docs: [
                {
                  identifier: 'sample_short_1',
                  title: 'Archive Cartoon Short',
                  description: 'Classic short animation',
                  runtime: '01:45',
                },
                {
                  identifier: 'sample_adult_1',
                  title: 'NSFW banned clip',
                  description: 'adult',
                  runtime: '01:00',
                },
              ],
            },
          }),
          { status: 200, headers: { 'content-type': 'application/json' } }
        );
      }
      if (target === `https://videos.example.org/api/v1/videos/${clipUuid}`) {
        return new Response(
          JSON.stringify({
            uuid: clipUuid,
            name: 'Short Indie Clip',
            duration: 90,
            previewPath: '/static/previews/clip.jpg',
            account: { host: 'videos.example.org' },
            files: [],
            streamingPlaylists: [
              {
                playlistUrl: 'https://videos.example.org/static/streaming/master.m3u8',
                files: [],
              },
            ],
          }),
          { status: 200, headers: { 'content-type': 'application/json' } }
        );
      }
      if (target === 'https://ia.test/metadata/sample_short_1') {
        return new Response(
          JSON.stringify({
            metadata: { identifier: 'sample_short_1', title: 'Archive Cartoon Short' },
            files: [{ name: 'clip.mp4', format: 'MPEG4', width: 1280, height: 720, length: '105' }],
          }),
          { status: 200, headers: { 'content-type': 'application/json' } }
        );
      }
      return new Response(JSON.stringify({ list: [], videoList: [], result: { items: [] } }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      });
    };

    const feed = await getShortsFeed({
      tab: 'drama',
      page: 1,
      limit: 12,
      deviceFingerprint: 'device-1',
      apiPublicUrl: 'https://api.test',
    });
    assert.equal(feed.tab, 'drama');
    assert.equal(feed.items.length, 2);
    assertNoSourceLeaks(feed);

    const first = feed.items[0];
    assert.equal(first.shortId, 'ff:1002::ep:1');
    assert.equal(first.episodeLabel, 'Tập 1');
    assert.equal(first.episodeTotal, 2);
    assert.equal(first.nextEpisodeShortId, 'ff:1002::ep:2');
    assert.equal(first.isVertical, true);
    assert.equal(first.aspectRatio, 0.5625);
    assert.equal(first.supportsAiSubtitles, true);

    const streamUrlObj = new URL(first.streamUrl);
    assert.equal(streamUrlObj.pathname, '/v1/playback/hls-proxy');
    const claims = verifyHlsProxyToken(streamUrlObj.searchParams.get('token'));
    assert.equal(claims.url, 'https://cdn.example.com/1002/ep1.m3u8');
    assert.equal(claims.maxResolution, '1080p');

    const registered = resolveShortEpisodeById(first.episodeId);
    assert.ok(registered);
    assert.equal(registered.manifestUrl, 'https://cdn.example.com/1002/ep1.m3u8');
    assert.equal(registered.streamType, 'hls');

    const ep2Stream = await resolveShortStream({
      shortId: 'ff:1002::ep:2',
      platform: 'android',
      apiPublicUrl: 'https://api.test',
    });
    assertNoSourceLeaks(ep2Stream);
    assert.equal(ep2Stream.episodeNumber, 2);
    assert.equal(ep2Stream.nextEpisodeShortId, null);
    assert.match(ep2Stream.streamUrl, /\/v1\/playback\/hls-proxy\?token=/);
    const ep2Registered = resolveShortEpisodeById(ep2Stream.episodeId);
    assert.equal(ep2Registered.manifestUrl, 'https://cdn.example.com/1002/ep2.m3u8');

    const episodesPayload = await getShortEpisodes({
      shortId: 'ff:1002::ep:1',
      platform: 'web',
      apiPublicUrl: 'https://api.test',
    });
    assertNoSourceLeaks(episodesPayload);
    assert.equal(episodesPayload.episodeTotal, 2);
    assert.deepEqual(
      episodesPayload.episodes.map((e) => e.label),
      ['Tập 1', 'Tập 2']
    );

    const clipsFeed = await getShortsFeed({
      tab: 'clips',
      page: 1,
      limit: 12,
      apiPublicUrl: 'https://api.test',
    });
    assertNoSourceLeaks(clipsFeed);
    assert.deepEqual(
      clipsFeed.items.map((c) => c.shortId).sort(),
      [`ia:sample_short_1`, `pt:videos.example.org~${clipUuid}`].sort()
    );
    assert.equal(clipsFeed.items[0].isVertical, false);
    assert.equal(clipsFeed.items[0].aspectRatio, 1.7778);
    assert.equal(clipsFeed.items[0].streamUrl, null);

    const clipStream = await resolveShortStream({
      shortId: `pt:videos.example.org~${clipUuid}`,
      platform: 'web',
      apiPublicUrl: 'https://api.test',
    });
    assertNoSourceLeaks(clipStream);
    assert.match(clipStream.streamUrl, /\/v1\/playback\/hls-proxy\?token=/);
    assert.equal(clipStream.streamType, 'hls');
    assert.ok(resolveShortEpisodeById(clipStream.episodeId));

    const iaStreamAndroid = await resolveShortStream({
      shortId: 'ia:sample_short_1',
      platform: 'android',
      apiPublicUrl: 'https://api.test',
    });
    assertNoSourceLeaks(iaStreamAndroid);
    assert.equal(iaStreamAndroid.streamType, 'mp4');
    assert.equal(iaStreamAndroid.streamUrl, 'https://ia.test/download/sample_short_1/clip.mp4');

    await assert.rejects(
      () => toggleShortLike({ shortId: first.shortId }),
      (err) => err instanceof HttpError && err.statusCode === 400
    );

    const likeGuest = await toggleShortLike({
      shortId: first.shortId,
      deviceFingerprint: 'device-1',
    });
    assert.deepEqual(likeGuest, { shortId: first.shortId, liked: true, likeCount: 1 });

    const likeUser = await toggleShortLike({
      shortId: first.shortId,
      user: { id: 'user-uuid-1' },
    });
    assert.deepEqual(likeUser, { shortId: first.shortId, liked: true, likeCount: 2 });

    const likedFeed = await getShortsFeed({
      tab: 'drama',
      page: 1,
      limit: 12,
      deviceFingerprint: 'device-1',
      apiPublicUrl: 'https://api.test',
    });
    const refreshedFirst = likedFeed.items.find((item) => item.shortId === first.shortId);
    assert.equal(refreshedFirst.likeCount, 2);
    assert.equal(refreshedFirst.likedByMe, true);

    const unlikeGuest = await toggleShortLike({
      shortId: first.shortId,
      deviceFingerprint: 'device-1',
    });
    assert.deepEqual(unlikeGuest, { shortId: first.shortId, liked: false, likeCount: 1 });
  });
});

test('shorts HTTP routes serve feed, stream, episodes, and like endpoints without source leaks', async () => {
  await withTestEnv(async ({ originalFetch }) => {
    globalThis.fetch = async (url, init) => {
      const target = String(url);
      if (target.startsWith('http://127.0.0.1:')) {
        return originalFetch(url, init);
      }
      if (target.startsWith('https://ff.test/') && target.includes('ids=1002')) {
        return new Response(JSON.stringify({ list: [makeDramaListPayload().list[1]] }), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        });
      }
      if (target.startsWith('https://ff.test/')) {
        return new Response(JSON.stringify(makeDramaListPayload()), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        });
      }
      return new Response(JSON.stringify({ list: [] }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      });
    };

    const app = createApp();
    const server = await new Promise((resolve) => {
      const instance = app.listen(0, '127.0.0.1', () => resolve(instance));
    });
    const { port } = server.address();
    const baseUrl = `http://127.0.0.1:${port}`;

    try {
      const feedRes = await originalFetch(`${baseUrl}/v1/shorts/feed?tab=drama&limit=12`);
      assert.equal(feedRes.status, 200);
      const feedBody = await feedRes.json();
      assert.equal(feedBody.items.length, 2);
      assertNoSourceLeaks(feedBody);

      const encodedId = encodeURIComponent('ff:1002::ep:1');
      const streamRes = await originalFetch(`${baseUrl}/v1/shorts/${encodedId}/stream?platform=web`);
      assert.equal(streamRes.status, 200);
      const streamBody = await streamRes.json();
      assert.match(streamBody.streamUrl, /\/v1\/playback\/hls-proxy\?token=/);
      assertNoSourceLeaks(streamBody);

      const epRes = await originalFetch(`${baseUrl}/v1/shorts/${encodedId}/episodes`);
      assert.equal(epRes.status, 200);
      const epBody = await epRes.json();
      assert.equal(epBody.episodeTotal, 2);
      assertNoSourceLeaks(epBody);

      const rawIdLikeRes = await originalFetch(`${baseUrl}/v1/shorts/ff:1002::ep:1/like`, {
        method: 'POST',
        headers: { 'x-device-fingerprint': 'guest-http-1' },
      });
      assert.equal(rawIdLikeRes.status, 200);
      const likeBody = await rawIdLikeRes.json();
      assert.deepEqual(likeBody, { shortId: 'ff:1002::ep:1', liked: true, likeCount: 1 });

      const missingActorRes = await originalFetch(`${baseUrl}/v1/shorts/${encodedId}/like`, {
        method: 'POST',
      });
      assert.equal(missingActorRes.status, 400);
    } finally {
      await new Promise((resolve) => server.close(resolve));
    }
  });
});

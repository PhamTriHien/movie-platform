import assert from 'node:assert/strict';
import dns from 'node:dns/promises';
import test from 'node:test';
import { env } from '../../config/env.js';
import {
  clearArchiveCache,
  getArchiveCachedReviews,
  getArchiveCollectionFilms,
  getArchiveFeatureFilms,
  getArchiveTitleBySlug,
  isArchiveCollectionSource,
  resolveArchiveEpisodeById,
} from './internet-archive.live.js';
import { MACCMS_PROVIDER_ENV_KEYS } from './maccms.live.js';
import {
  clearNguonCCache,
  getNguonCLatest,
  getNguonCTitleBySlug,
  resolveNguonCEpisodeById,
  searchNguonCTitles,
} from './nguonc.live.js';
import { clearOPhimCache, getOPhimLatest, getOPhimTitleBySlug } from './ophim.live.js';
import {
  clearAiFilmsCache,
  getAiFilms,
  getAiFilmTitleBySlug,
  resolveAiFilmEpisodeById,
} from './ai-films.live.js';
import {
  clearDailymotionCache,
  getDailymotionChannelFilms,
  getDailymotionFilms,
  getDailymotionTitleBySlug,
  isDailymotionChannelSource,
  resolveDailymotionEpisodeById,
} from './dailymotion.live.js';
import {
  clearPeerTubeCache,
  getPeerTubeFilms,
  getPeerTubeInstanceFilms,
  getPeerTubeTitleBySlug,
  isPeerTubeInstanceSource,
  resolvePeerTubeEpisodeById,
} from './peertube.live.js';
import {
  clearVsmovCache,
  getVsmovLatest,
  getVsmovTitleBySlug,
  resolveVsmovEpisodeById,
  searchVsmovTitles,
} from './vsmov.live.js';

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  });
}

const PROVIDER_ENV_KEYS = Array.from(
  new Set([
    'phimApiBaseUrl',
    'nguoncBaseUrl',
    'vsmovBaseUrl',
    'archiveBaseUrl',
    'ophimBaseUrl',
    'peerTubeSearchBaseUrl',
    'odyseeSearchBaseUrl',
    'odyseeApiBaseUrl',
    'dailymotionApiBaseUrl',
    'cnAiBfzyBaseUrl',
    'cnAiLziBaseUrl',
    'cnAiModuBaseUrl',
    'cnAiMtzyBaseUrl',
    'cnAiAcfunBaseUrl',
    'cnAiWujinBaseUrl',
    'cnAiGuangsuBaseUrl',
    'cnAiJinyingBaseUrl',
    'cnAiSuboBaseUrl',
    'cnAiBdzyBaseUrl',
    'cnAiXinlangBaseUrl',
    'cnAiYzzyBaseUrl',
    'vimeoApiBaseUrl',
    'nasaApiBaseUrl',
    'wikimediaApiBaseUrl',
    'acfunBaseUrl',
    'jisuBaseUrl',
    'iqiyiBaseUrl',
    'bilibiliApiBaseUrl',
    'changzhangBaseUrl',
    'jijiBaseUrl',
    'zy360BaseUrl',
    'k20AnimeBaseUrl',
    'youtubeFeedBaseUrl',
    'juliangBaseUrl',
    'ddzyBaseUrl',
    'qlysBaseUrl',
    ...MACCMS_PROVIDER_ENV_KEYS,
  ])
);

function snapshotAndClearProviderEnv() {
  const saved = {};
  for (const key of PROVIDER_ENV_KEYS) {
    saved[key] = env[key];
    env[key] = '';
  }
  return saved;
}

function restoreProviderEnv(saved) {
  for (const [key, value] of Object.entries(saved)) {
    env[key] = value;
  }
}

test('nguonc.live maps latest, search, detail with nc: prefix, actors, embeds, and hls', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalBase = env.nguoncBaseUrl;
  env.nguoncBaseUrl = 'https://nguonc.test';
  clearNguonCCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.pathname === '/api/films/phim-moi-cap-nhat') {
      return jsonResponse({
        status: 'success',
        paginate: { total_items: 1 },
        items: [
          {
            slug: 'nguonc-unique-film',
            name: 'Phim Nguồn C',
            original_name: 'NguonC Film',
            year: '2026',
            quality: 'FHD',
            language: 'Vietsub',
            current_episode: 'Tập 3',
            tmdb: { id: 12345, type: 'tv', vote_average: 7.5, vote_count: 88 },
            imdb: { id: 'tt9991111' },
            modified: '2026-11-26T18:00:00.000Z',
            poster_url_webp: 'https://img.nguonc.test/poster.webp',
            thumb_url_webp: 'https://img.nguonc.test/thumb.webp',
          },
        ],
      });
    }
    if (parsed.pathname === '/api/films/search') {
      return jsonResponse({
        status: 'success',
        paginate: { total_items: 1 },
        items: [
          {
            slug: 'search-hit',
            name: 'Search Hit',
            year: 2025,
            poster_url: 'https://img.nguonc.test/search.jpg',
          },
        ],
      });
    }
    if (parsed.pathname === '/api/film/nguonc-unique-film') {
      return jsonResponse({
        status: 'success',
        movie: {
          id: 'nc-id-1',
          slug: 'nguonc-unique-film',
          name: 'Phim Nguồn C',
          original_name: 'NguonC Film',
          year: 2026,
          description: '<p>Mô tả phim</p>',
          time: '45 phút/tập',
          quality: 'FHD',
          language: 'Vietsub',
          total_episodes: 10,
          current_episode: 'Tập 3',
          casts: 'Actor One, Actor Two, Đang cập nhật',
          director: 'Director Alpha',
          tmdb: { id: 12345, type: 'tv', vote_average: 7.5 },
          imdb: { id: 'tt9991111' },
          modified: '2026-11-26T18:00:00.000Z',
          poster_url_webp: 'https://img.nguonc.test/poster.webp',
          thumb_url_webp: 'https://img.nguonc.test/thumb.webp',
          category: {
            1: { group: { name: 'Định dạng' }, list: [{ name: 'Phim bộ' }] },
            2: { group: { name: 'Thể loại' }, list: [{ name: 'Hành động' }] },
            4: { group: { name: 'Quốc gia' }, list: [{ name: 'Nhật Bản' }] },
          },
          episodes: [
            {
              server_name: 'Vietsub #1',
              items: [
                { name: '1', slug: 'tap-1', embed: 'https://embed.nguonc.test/e1' },
                { name: '2', slug: 'tap-2', m3u8: 'https://hls.nguonc.test/e2.m3u8' },
              ],
            },
          ],
        },
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const latest = await getNguonCLatest({ category: 'latest', page: 1, limit: 10 });
    assert.equal(latest.items.length, 1);
    assert.equal(latest.items[0].slug, 'nc:nguonc-unique-film');
    assert.equal(latest.items[0].source, 'nguonc');
    assert.equal(latest.items[0].imdbId, 'tt9991111');
    assert.equal(latest.items[0].tmdbId, '12345');
    assert.equal(latest.items[0].posterUrl, 'https://img.nguonc.test/thumb.webp');
    assert.equal(latest.items[0].backdropUrl, 'https://img.nguonc.test/poster.webp');

    const searched = await searchNguonCTitles({ q: 'hit' });
    assert.equal(searched.items[0].slug, 'nc:search-hit');

    const detail = await getNguonCTitleBySlug('nc:nguonc-unique-film');
    assert.equal(detail.slug, 'nc:nguonc-unique-film');
    assert.equal(detail.type, 'series');
    assert.equal(detail.posterUrl, 'https://img.nguonc.test/thumb.webp');
    assert.equal(detail.backdropUrl, 'https://img.nguonc.test/poster.webp');
    assert.equal(detail.episodes[0].stillUrl, 'https://img.nguonc.test/poster.webp');
    assert.deepEqual(detail.actors, ['Actor One', 'Actor Two']);
    assert.deepEqual(detail.directors, ['Director Alpha']);
    assert.equal(detail.countries[0].slug, 'nhat-ban');
    assert.equal(detail.genres[0].slug, 'hanh-dong');
    assert.equal(detail.episodes.length, 2);

    const ep1 = resolveNguonCEpisodeById(detail.episodes[0].id);
    const ep2 = resolveNguonCEpisodeById(detail.episodes[1].id);
    assert.equal(ep1.streamType, 'embed');
    assert.equal(ep1.manifestUrl, 'https://embed.nguonc.test/e1');
    assert.equal(ep2.streamType, 'hls');
    assert.equal(ep2.manifestUrl, 'https://hls.nguonc.test/e2.m3u8');
  } finally {
    clearNguonCCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.nguoncBaseUrl = originalBase;
  }
});

test('internet-archive.live searches curated classics, selects best mp4, and caches reviews', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalBase = env.archiveBaseUrl;
  env.archiveBaseUrl = 'https://archive.test';
  clearArchiveCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  let capturedSearchUrl = '';
  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.pathname === '/advancedsearch.php') {
      capturedSearchUrl = String(url);
      return jsonResponse({
        response: {
          numFound: 1,
          docs: [
            {
              identifier: 'Night_of_the_Living_Dead_1968',
              title: 'Night of the Living Dead',
              year: '1968',
              description: '<p>Classic horror</p>',
              avg_rating: 4.5,
              num_reviews: 120,
            },
          ],
        },
      });
    }
    if (parsed.pathname === '/metadata/Night_of_the_Living_Dead_1968') {
      return jsonResponse({
        metadata: {
          title: 'Night of the Living Dead',
          year: '1968',
          description: 'Classic horror',
          director: 'George A. Romero',
        },
        files: [
          { name: 'low_res.mp4', height: '360', size: '1000000', length: '5700' },
          { name: 'HD Master/film.mp4', height: '1080', size: '50000000', length: '5760' },
        ],
        reviews: [
          {
            reviewer: 'cinephile',
            stars: '5',
            reviewtitle: 'Masterpiece',
            reviewbody: 'Still terrifying today.',
            reviewdate: '2024-01-10 12:00:00',
          },
        ],
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const list = await getArchiveFeatureFilms({ page: 1, limit: 12 });
    assert.ok(capturedSearchUrl.includes('num_reviews'));
    assert.ok(capturedSearchUrl.includes('avg_rating'));
    assert.equal(list.items.length, 1);
    assert.equal(list.items[0].slug, 'ia:Night_of_the_Living_Dead_1968');
    assert.equal(list.items[0].source, 'archive');
    assert.equal(list.items[0].sourceLabel, 'Kinh điển quốc tế');
    assert.equal(list.items[0].rating, 9.0);
    assert.equal(list.items[0].voteCount, 120);
    assert.equal(
      list.items[0].posterUrl,
      'https://archive.test/services/img/Night_of_the_Living_Dead_1968'
    );

    const detail = await getArchiveTitleBySlug('ia:Night_of_the_Living_Dead_1968');
    assert.equal(detail.episodes.length, 1);
    const ep = resolveArchiveEpisodeById(detail.episodes[0].id);
    assert.equal(ep.streamType, 'mp4');
    assert.equal(
      ep.manifestUrl,
      'https://archive.test/download/Night_of_the_Living_Dead_1968/HD%20Master/film.mp4'
    );

    const cachedReviews = getArchiveCachedReviews('ia:Night_of_the_Living_Dead_1968');
    assert.equal(cachedReviews.length, 1);
    assert.equal(cachedReviews[0].reviewer, 'cinephile');
    assert.equal(cachedReviews[0].stars, 5);
  } finally {
    clearArchiveCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.archiveBaseUrl = originalBase;
  }
});

test('ophim.live stays inert when unconfigured and handles upstream failures gracefully', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalBase = env.ophimBaseUrl;

  env.ophimBaseUrl = '';
  clearOPhimCache();
  assert.deepEqual(await getOPhimLatest(), { items: [], total: 0, page: 1, limit: 24 });
  assert.equal(await getOPhimTitleBySlug('any'), null);

  env.ophimBaseUrl = 'https://ophim.test';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
  globalThis.fetch = async () => jsonResponse({}, 500);

  try {
    const res = await getOPhimLatest();
    assert.deepEqual(res.items, []);
    assert.equal(await getOPhimTitleBySlug('missing'), null);
  } finally {
    clearOPhimCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.ophimBaseUrl = originalBase;
  }
});

test('vsmov.live maps list/search/detail, poster_url: {} fallback, string rating, whitespace server names, and streamvsmov HLS derivation', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalBase = env.vsmovBaseUrl;
  env.vsmovBaseUrl = 'https://vsmov.test/api';
  clearVsmovCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.pathname === '/api/danh-sach/phim-moi-cap-nhat') {
      return jsonResponse({
        status: true,
        pagination: { totalItems: 1 },
        items: [
          {
            slug: 'y-chi-rang-ngoi',
            name: 'Ý Chí Rạng Ngời',
            origin_name: 'Sheng Yi Zhao Hua',
            type: 'series',
            year: 2026,
            quality: '4K',
            lang: 'Vietsub',
            episode_current: 'Tập 8',
            poster_url: {},
            thumb_url: 'https://vsmov.test/storage/files/thumb.jpg',
            tmdb: { type: 'tv', id: '325866', vote_average: '6.8', vote_count: 68 },
            imdb: { id: 'tt7233726' },
            category: [{ id: 15, name: 'Chính Kịch', slug: 'chinh-kich' }],
            country: [{ id: 13, name: 'Trung Quốc', slug: 'trung-quoc' }],
          },
        ],
      });
    }
    if (parsed.pathname === '/api/tim-kiem') {
      return jsonResponse({
        status: true,
        pagination: { totalItems: 1 },
        items: [
          {
            slug: 'search-vsmov',
            name: 'Phim 4K Hit',
            type: 'single',
            year: 2025,
            poster_url: '/storage/images/poster.jpg',
          },
        ],
      });
    }
    if (parsed.pathname === '/api/phim/y-chi-rang-ngoi') {
      return jsonResponse({
        status: true,
        movie: {
          slug: 'y-chi-rang-ngoi',
          name: 'Ý Chí Rạng Ngời',
          origin_name: 'Sheng Yi Zhao Hua',
          type: 'series',
          content: '<p>Nội dung thử nghiệm</p>',
          time: '45 phút',
          quality: '4K',
          lang: 'Vietsub',
          episode_total: '24',
          episode_current: 'Tập 8',
          poster_url: {},
          thumb_url: 'https://vsmov.test/storage/files/thumb.jpg',
          actor: ['Diễn viên A', 'Đang cập nhật'],
          director: ['Đạo diễn B'],
          category: [{ id: 15, name: 'Chính Kịch', slug: 'chinh-kich' }],
          country: [{ id: 13, name: 'Trung Quốc', slug: 'trung-quoc' }],
        },
        episodes: [
          {
            server_name: 'Vietsub\r\n                        #1',
            server_data: [
              {
                name: '1',
                slug: 'tap-1',
                link_embed: 'https://v8.streamvsmov.com/video/4d19fb61-8f29-43fe-9f86-6c02bdf1eb89',
              },
            ],
          },
        ],
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const latest = await getVsmovLatest({ category: 'latest', page: 1, limit: 10 });
    assert.equal(latest.items.length, 1);
    assert.equal(latest.items[0].slug, 'vs:y-chi-rang-ngoi');
    assert.equal(latest.items[0].source, 'vsmov');
    assert.equal(latest.items[0].sourceLabel, 'Phim4K');
    assert.equal(latest.items[0].posterUrl, 'https://vsmov.test/storage/files/thumb.jpg');
    assert.equal(latest.items[0].rating, 6.8);

    const searched = await searchVsmovTitles({ q: '4k' });
    assert.equal(searched.items[0].posterUrl, 'https://vsmov.test/storage/images/poster.jpg');

    const detail = await getVsmovTitleBySlug('vs:y-chi-rang-ngoi');
    assert.deepEqual(detail.actors, ['Diễn viên A']);
    assert.deepEqual(detail.directors, ['Đạo diễn B']);
    assert.equal(detail.episodes[0].availableServers[0], 'Vietsub #1');
    assert.equal(detail.episodes[0].availableServers[1], 'Vietsub #1 (Embed)');

    const resolvedEp = resolveVsmovEpisodeById(detail.episodes[0].id);
    assert.equal(resolvedEp.streamType, 'hls');
    assert.equal(
      resolvedEp.manifestUrl,
      'https://v8.streamvsmov.com/stream/4d19fb61-8f29-43fe-9f86-6c02bdf1eb89/master.m3u8'
    );
    assert.equal(resolvedEp.sources[1].streamType, 'embed');
  } finally {
    clearVsmovCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.vsmovBaseUrl = originalBase;
  }
});

test('peertube.live maps SepiaSearch films, pt: slugs, SSRF check, and HLS/MP4/Embed priority', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalBase = env.peerTubeSearchBaseUrl;
  env.peerTubeSearchBaseUrl = 'https://sepiasearch.test';
  clearPeerTubeCache();

  const validUuid = 'b49e8ed8-e62f-4e1b-b83b-304347743097';
  const evilUuid = '11111111-1111-4111-8111-111111111111';

  dns.lookup = async (hostname) => {
    if (hostname === 'evil.test') {
      return [{ address: '127.0.0.1', family: 4 }];
    }
    return [{ address: '93.184.216.34', family: 4 }];
  };

  let capturedSearchParams = null;
  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'sepiasearch.test' && parsed.pathname === '/api/v1/search/videos') {
      capturedSearchParams = parsed.searchParams;
      return jsonResponse({
        total: 1,
        data: [
          {
            uuid: validUuid,
            name: 'Indie Open Movie',
            description: '<p>Full indie feature</p>',
            duration: 5400,
            publishedAt: '2025-07-12T10:00:00.000Z',
            thumbnailUrl: 'https://sepiasearch.test/thumb.jpg',
            previewUrl: 'https://sepiasearch.test/preview.jpg',
            language: { label: 'English' },
            account: { host: 'peertube.test' },
          },
        ],
      });
    }
    if (parsed.hostname === 'peertube.test' && parsed.pathname === `/api/v1/videos/${validUuid}`) {
      return jsonResponse({
        uuid: validUuid,
        name: 'Indie Open Movie',
        description: 'Full indie feature',
        duration: 5400,
        views: 1200,
        publishedAt: '2025-07-12T10:00:00.000Z',
        thumbnailPath: '/static/thumb.jpg',
        previewPath: '/static/preview.jpg',
        embedPath: `/videos/embed/${validUuid}`,
        channel: { displayName: 'Open Cinema Studio' },
        streamingPlaylists: [
          {
            playlistUrl: `https://peertube.test/static/streaming-playlists/hls/${validUuid}/master.m3u8`,
            files: [],
          },
        ],
        files: [
          {
            resolution: { id: 2160, label: '2160p' },
            mimeType: 'video/mp4',
            fileDownloadUrl: `https://peertube.test/download/${validUuid}-2160.mp4`,
          },
          {
            resolution: { id: 1080, label: '1080p' },
            mimeType: 'video/mp4',
            fileDownloadUrl: `https://peertube.test/download/${validUuid}-1080.mp4`,
          },
        ],
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const list = await getPeerTubeFilms({ q: 'indie', page: 1, limit: 10 });
    assert.equal(capturedSearchParams.get('categoryOneOf'), '2');
    assert.equal(capturedSearchParams.get('search'), 'indie');
    assert.equal(list.items.length, 1);
    assert.equal(list.items[0].slug, `pt:peertube.test~${validUuid}`);
    assert.equal(list.items[0].source, 'peertube');
    assert.equal(list.items[0].sourceLabel, 'PeerTube');
    assert.equal(list.items[0].posterUrl, 'https://sepiasearch.test/preview.jpg');
    assert.equal(list.items[0].backdropUrl, 'https://sepiasearch.test/preview.jpg');

    await assert.rejects(() => getPeerTubeTitleBySlug('pt:bad-slug'), { statusCode: 400 });
    await assert.rejects(
      () => getPeerTubeTitleBySlug(`pt:evil.test~${evilUuid}`),
      { statusCode: 403 }
    );

    const detail = await getPeerTubeTitleBySlug(`pt:peertube.test~${validUuid}`);
    assert.equal(detail.posterUrl, 'https://peertube.test/static/preview.jpg');
    assert.equal(detail.backdropUrl, 'https://peertube.test/static/preview.jpg');
    assert.deepEqual(detail.directors, ['Open Cinema Studio']);
    assert.deepEqual(detail.episodes[0].availableServers, [
      'PeerTube HLS',
      'PeerTube MP4',
      'PeerTube Embed',
    ]);

    const resolvedEp = resolvePeerTubeEpisodeById(detail.episodes[0].id);
    assert.equal(resolvedEp.streamType, 'hls');
    assert.equal(resolvedEp.sources[1].streamType, 'mp4');
    assert.equal(
      resolvedEp.sources[1].manifestUrl,
      `https://peertube.test/download/${validUuid}-1080.mp4`
    );
    assert.equal(resolvedEp.sources[2].streamType, 'embed');
  } finally {
    clearPeerTubeCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.peerTubeSearchBaseUrl = originalBase;
  }
});

test('dailymotion.live maps list with languages=vi fallback, search, dm: slug validation, and embed detail', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalBase = env.dailymotionApiBaseUrl;
  env.dailymotionApiBaseUrl = 'https://dailymotion.test';
  clearDailymotionCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.pathname === '/videos') {
      const q = parsed.searchParams.get('search');
      const lang = parsed.searchParams.get('languages');
      if (q) {
        return jsonResponse({
          total: 1,
          list: [
            {
              id: 'x9srch1',
              title: 'Tìm Kiếm Dailymotion',
              duration: 1800,
              thumbnail_720_url: 'https://img.dm.test/s720.jpg',
              created_time: 1767225600,
              language: 'vi',
              country: 'VN',
              tags: ['Drama'],
            },
          ],
        });
      }
      if (lang === 'vi') {
        return jsonResponse({
          total: 1,
          list: [
            {
              id: 'x9vi001',
              title: 'Phim Việt 1',
              duration: 3600,
              thumbnail_720_url: 'https://img.dm.test/vi1.jpg',
              created_time: 1767225600,
              language: 'vi',
              country: 'VN',
            },
          ],
        });
      }
      return jsonResponse({
        total: 3,
        list: [
          {
            id: 'x9vi001',
            title: 'Phim Việt 1',
            duration: 3600,
            thumbnail_720_url: 'https://img.dm.test/vi1.jpg',
            created_time: 1767225600,
            language: 'vi',
            country: 'VN',
          },
          {
            id: 'x9glb02',
            title: 'Global Short Film',
            duration: 2400,
            thumbnail_720_url: 'https://img.dm.test/g2.jpg',
            created_time: 1767225600,
            language: 'en',
            country: 'US',
          },
        ],
      });
    }
    if (parsed.pathname === '/video/x9vi001') {
      return jsonResponse({
        id: 'x9vi001',
        title: 'Phim Việt 1',
        duration: 3600,
        thumbnail_720_url: 'https://img.dm.test/vi1.jpg',
        thumbnail_1080_url: 'https://img.dm.test/vi1-1080.jpg',
        embed_url: 'https://geo.dailymotion.com/player.html?video=x9vi001',
        created_time: 1767225600,
        description: 'Mô tả phim ngắn',
        views_total: 420,
        language: 'vi',
        country: 'VN',
        tags: ['Phim Ngắn'],
        'owner.screenname': 'Studio VN',
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const listed = await getDailymotionFilms({ page: 1, limit: 10 });
    assert.equal(listed.items.length, 2);
    assert.equal(listed.items[0].slug, 'dm:x9vi001');
    assert.equal(listed.items[1].slug, 'dm:x9glb02');

    const searched = await getDailymotionFilms({ q: 'dailymotion', page: 1, limit: 10 });
    assert.equal(searched.items[0].slug, 'dm:x9srch1');

    await assert.rejects(() => getDailymotionTitleBySlug('dm:bad/id!'), { statusCode: 400 });

    const detail = await getDailymotionTitleBySlug('dm:x9vi001');
    assert.equal(detail.posterUrl, 'https://img.dm.test/vi1-1080.jpg');
    assert.equal(detail.backdropUrl, 'https://img.dm.test/vi1-1080.jpg');
    assert.deepEqual(detail.directors, ['Studio VN']);
    assert.equal(detail.countryCode, 'vn');
    assert.equal(detail.sourceLabel, 'Dailymotion');

    const ep = resolveDailymotionEpisodeById(detail.episodes[0].id);
    assert.equal(ep.streamType, 'embed');
    assert.equal(ep.manifestUrl, 'https://geo.dailymotion.com/player.html?video=x9vi001');
  } finally {
    clearDailymotionCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.dailymotionApiBaseUrl = originalBase;
  }
});

test('ai-films.live aggregates PeerTube, Odysee, Dailymotion & Archive AI films with round-robin, fallback thumbs, SSRF checks & stream probe', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedEnv = snapshotAndClearProviderEnv();

  env.peerTubeSearchBaseUrl = 'https://sepiasearch.test';
  env.odyseeSearchBaseUrl = 'https://odysee-search.test';
  env.odyseeApiBaseUrl = 'https://odysee-api.test';
  env.dailymotionApiBaseUrl = 'https://dailymotion.test';
  env.archiveBaseUrl = 'https://archive.test';
  clearAiFilmsCache();

  const filmUuid = '44444444-4444-4444-8444-444444444444';
  const dupUuid = '55555555-5555-4555-8555-555555555555';
  const tutorialUuid = '66666666-6666-4666-8666-666666666666';
  const evilUuid = '77777777-7777-4777-8777-777777777777';
  const odClaimOk = '1111111111111111111111111111111111111111';
  const odClaim401 = '2222222222222222222222222222222222222222';

  dns.lookup = async (hostname) => {
    if (hostname === 'evil.test') {
      return [{ address: '127.0.0.1', family: 4 }];
    }
    return [{ address: '93.184.216.34', family: 4 }];
  };

  globalThis.fetch = async (url, init = {}) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'sepiasearch.test' && parsed.pathname === '/api/v1/search/videos') {
      return jsonResponse({
        total: 3,
        data: [
          {
            uuid: filmUuid,
            name: 'Neon Horizons | 100% AI Short Film',
            description: 'Generated with Sora and Runway',
            category: { id: 2, label: 'Films' },
            duration: 210,
            publishedAt: '2026-06-01T12:00:00.000Z',
            thumbnailUrl: 'https://sepiasearch.test/ai-thumb.jpg',
            account: { host: 'peertube.test' },
          },
          {
            uuid: dupUuid,
            name: 'Neon Horizons | 100% AI Short Film',
            description: 'Duplicate upload',
            category: { id: 2, label: 'Films' },
            duration: 210,
            thumbnailUrl: 'https://sepiasearch.test/ai-thumb-dup.jpg',
            account: { host: 'peertube.test' },
          },
          {
            uuid: tutorialUuid,
            name: 'AI Tutorial How To Install ComfyUI',
            description: 'Step by step guide',
            category: { id: 15, label: 'Science & Technology' },
            duration: 600,
            thumbnailUrl: 'https://sepiasearch.test/tutorial.jpg',
            account: { host: 'peertube.test' },
          },
        ],
      });
    }
    if (parsed.hostname === 'peertube.test' && parsed.pathname === `/api/v1/videos/${filmUuid}`) {
      return jsonResponse({
        uuid: filmUuid,
        name: 'Neon Horizons | 100% AI Short Film',
        description: 'Generated with Sora and Runway',
        duration: 210,
        views: 950,
        publishedAt: '2026-06-01T12:00:00.000Z',
        thumbnailPath: null,
        previewPath: null,
        embedPath: `/videos/embed/${filmUuid}`,
        channel: { displayName: 'AI Cinema Lab' },
        streamingPlaylists: [
          {
            playlistUrl: `https://peertube.test/hls/${filmUuid}/master.m3u8`,
            files: [],
          },
        ],
        files: [
          {
            resolution: { id: 1080, label: '1080p' },
            mimeType: 'video/mp4',
            fileDownloadUrl: `https://peertube.test/download/${filmUuid}-1080.mp4`,
          },
        ],
      });
    }
    if (parsed.hostname === 'odysee-search.test' && parsed.pathname === '/search') {
      return jsonResponse([
        { name: 'Cyber-Dream-AI', claimId: odClaimOk },
        { name: 'Clockwork-AI-Short', claimId: odClaim401 },
      ]);
    }
    if (parsed.hostname === 'odysee-api.test' && parsed.pathname === '/api/v1/proxy') {
      const m = parsed.searchParams.get('m');
      if (m === 'resolve') {
        return jsonResponse({
          result: {
            [`lbry://Cyber-Dream-AI#${odClaimOk}`]: {
              claim_id: odClaimOk,
              name: 'Cyber-Dream-AI',
              signing_channel: { value: { title: 'Odysee AI Studio' } },
              value: {
                title: 'Cyber Dream | AI Short Film',
                description: 'AI animation sci-fi film',
                tags: ['ai short film'],
                video: { duration: 240, height: 1080 },
                thumbnail: { url: 'https://odysee-cdn.test/cyber.jpg' },
                release_time: 1767225600,
              },
            },
            [`lbry://Clockwork-AI-Short#${odClaim401}`]: {
              claim_id: odClaim401,
              name: 'Clockwork-AI-Short',
              value: {
                title: 'Clockwork Void | AI Film',
                description: 'AI generated horror short',
                tags: ['ai film'],
                video: { duration: 180, height: 1080 },
                thumbnail: { url: 'https://odysee-cdn.test/clockwork.jpg' },
                release_time: 1767225600,
              },
            },
          },
        });
      }
      if (m === 'claim_search') {
        const body = JSON.parse(String(init.body || '{}'));
        const id = body?.params?.claim_ids?.[0];
        if (id === odClaimOk) {
          return jsonResponse({
            result: {
              items: [
                {
                  claim_id: odClaimOk,
                  name: 'Cyber-Dream-AI',
                  signing_channel: { value: { title: 'Odysee AI Studio' } },
                  value: {
                    title: 'Cyber Dream | AI Short Film',
                    description: 'AI animation sci-fi film',
                    video: { duration: 240, height: 1080 },
                    thumbnail: { url: 'https://odysee-cdn.test/cyber.jpg' },
                  },
                },
              ],
            },
          });
        }
        if (id === odClaim401) {
          return jsonResponse({
            result: {
              items: [
                {
                  claim_id: odClaim401,
                  name: 'Clockwork-AI-Short',
                  value: {
                    title: 'Clockwork Void | AI Film',
                    description: 'AI generated horror short',
                    video: { duration: 180, height: 1080 },
                    thumbnail: { url: 'https://odysee-cdn.test/clockwork.jpg' },
                  },
                },
              ],
            },
          });
        }
      }
      if (m === 'get') {
        const body = JSON.parse(String(init.body || '{}'));
        const uri = String(body?.params?.uri || '');
        if (uri.includes(odClaimOk)) {
          return jsonResponse({
            result: { streaming_url: 'https://odysee-cdn.test/streams/cyber.mp4' },
          });
        }
        return jsonResponse({
          result: { streaming_url: 'https://odysee-cdn.test/streams/restricted.mp4' },
        });
      }
    }
    if (parsed.hostname === 'odysee-cdn.test') {
      if (parsed.pathname === '/streams/cyber.mp4') {
        return new Response('ok', { status: 206 });
      }
      if (parsed.pathname === '/streams/restricted.mp4') {
        return new Response('unauthorized', { status: 401 });
      }
    }
    if (parsed.hostname === 'dailymotion.test') {
      if (parsed.pathname === '/videos') {
        return jsonResponse({
          list: [
            {
              id: 'x9aif01',
              title: 'Solaris Echo (Full AI Movie)',
              duration: 4200,
              thumbnail_720_url: 'https://dm-cdn.test/solaris.jpg',
              embed_url: 'https://geo.dailymotion.com/player.html?video=x9aif01',
              created_time: 1767225600,
            },
          ],
        });
      }
      if (parsed.pathname === '/video/x9aif01') {
        return jsonResponse({
          id: 'x9aif01',
          title: 'Solaris Echo (Full AI Movie)',
          duration: 4200,
          thumbnail_720_url: 'https://dm-cdn.test/solaris.jpg',
          embed_url: 'https://geo.dailymotion.com/player.html?video=x9aif01',
          created_time: 1767225600,
          'owner.screenname': 'DM AI Cinema',
        });
      }
    }
    if (parsed.hostname === 'archive.test') {
      if (parsed.pathname === '/advancedsearch.php') {
        return jsonResponse({
          response: {
            docs: [
              {
                identifier: 'alt-ai-film-2026',
                title: 'Alternative AI Dimensions Film',
                year: 2026,
                description: 'Open-source AI feature',
              },
            ],
          },
        });
      }
      if (parsed.pathname === '/metadata/alt-ai-film-2026') {
        return jsonResponse({
          metadata: {
            title: 'Alternative AI Dimensions Film',
            year: 2026,
            creator: 'Archive AI Creator',
          },
          files: [
            { name: 'feature.mp4', height: '1080', size: '5000000', length: '3200' },
          ],
        });
      }
    }
    return jsonResponse({}, 404);
  };

  try {
    const listed = await getAiFilms({ page: 1, limit: 20 });
    assert.ok(listed.items.length >= 4);
    assert.deepEqual(
      listed.items.slice(0, 4).map((i) => i.slug.split('~')[0]),
      ['ai:pt', 'ai:od', 'ai:dm', 'ai:ia']
    );
    assert.equal(listed.items[0].slug, `ai:pt~peertube.test~${filmUuid}`);

    const searched = await getAiFilms({ q: 'cyber', page: 1, limit: 10 });
    assert.equal(searched.items.length, 1);
    assert.equal(searched.items[0].slug, `ai:od~${odClaimOk}`);

    await assert.rejects(() => getAiFilmTitleBySlug('ai:invalid-slug'), { statusCode: 400 });
    await assert.rejects(
      () => getAiFilmTitleBySlug(`ai:pt~evil.test~${evilUuid}`),
      { statusCode: 403 }
    );

    const ptDetail = await getAiFilmTitleBySlug(`ai:${'peertube.test'}~${filmUuid}`);
    assert.equal(ptDetail.slug, `ai:pt~peertube.test~${filmUuid}`);
    assert.equal(ptDetail.posterUrl, 'https://sepiasearch.test/ai-thumb.jpg');
    assert.deepEqual(ptDetail.directors, ['AI Cinema Lab']);
    assert.deepEqual(ptDetail.episodes[0].availableServers, [
      'Phim AI (PeerTube) • HLS',
      'Phim AI (PeerTube) • MP4',
      'Phim AI (PeerTube) • Embed',
    ]);
    assert.equal(resolveAiFilmEpisodeById(ptDetail.episodes[0].id).streamType, 'hls');

    const odOkDetail = await getAiFilmTitleBySlug(`ai:od~${odClaimOk}`);
    assert.deepEqual(odOkDetail.episodes[0].availableServers, [
      'Phim AI (Odysee) • MP4',
      'Phim AI (Odysee) • Embed',
    ]);
    assert.equal(resolveAiFilmEpisodeById(odOkDetail.episodes[0].id).streamType, 'mp4');

    const od401Detail = await getAiFilmTitleBySlug(`ai:od~${odClaim401}`);
    assert.deepEqual(od401Detail.episodes[0].availableServers, ['Phim AI (Odysee) • Embed']);
    assert.equal(resolveAiFilmEpisodeById(od401Detail.episodes[0].id).streamType, 'embed');

    const dmDetail = await getAiFilmTitleBySlug('ai:dm~x9aif01');
    assert.deepEqual(dmDetail.directors, ['DM AI Cinema']);
    assert.equal(resolveAiFilmEpisodeById(dmDetail.episodes[0].id).streamType, 'embed');

    const iaDetail = await getAiFilmTitleBySlug('ai:ia~alt-ai-film-2026');
    assert.deepEqual(iaDetail.directors, ['Archive AI Creator']);
    assert.equal(
      resolveAiFilmEpisodeById(iaDetail.episodes[0].id).manifestUrl,
      'https://archive.test/download/alt-ai-film-2026/feature.mp4'
    );
  } finally {
    clearAiFilmsCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    restoreProviderEnv(savedEnv);
  }
});

test('cn-ai-films.live and ai-films.live integrate Chinese MacCMS10 AI漫剧/AI短剧/AI动漫 and AcFun AI短片 with multi-episode HLS, country/type filters & SSRF checks', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedEnv = snapshotAndClearProviderEnv();

  env.cnAiBfzyBaseUrl = 'https://bfzy.test/api.php/provide/vod';
  env.cnAiLziBaseUrl = 'https://lzi.test/api.php/provide/vod';
  env.cnAiModuBaseUrl = 'https://modu.test/api.php/provide/vod';
  env.cnAiMtzyBaseUrl = 'https://mtzy.test/api.php/provide/vod';
  env.cnAiAcfunBaseUrl = 'https://acfun.test';
  clearAiFilmsCache();

  dns.lookup = async (hostname) => {
    if (hostname === 'evil.test') {
      return [{ address: '127.0.0.1', family: 4 }];
    }
    return [{ address: '93.184.216.34', family: 4 }];
  };

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);

    if (parsed.hostname === 'bfzy.test') {
      if (parsed.searchParams.get('ids') === '166542') {
        return jsonResponse({
          list: [
            {
              vod_id: 166542,
              type_id: 68,
              type_name: 'AI漫剧',
              vod_name: '星河觉醒 AI版',
              vod_sub: 'Xinghe Awakening',
              vod_year: '2026',
              vod_remarks: '完结',
              vod_pic: 'https://cdn.bfzy.test/poster/166542.jpg',
              vod_actor: '李明, 王芳',
              vod_director: '张导',
              vod_blurb: 'AI科幻短片作品',
              vod_time: '2026-12-10 10:00:00',
              vod_play_from: 'bfzym3u8',
              vod_play_url: '全集$https://s3.bfzy.test/166542/index.m3u8',
            },
          ],
        });
      }
      return jsonResponse({
        total: 2,
        list: [
          {
            vod_id: 166542,
            type_id: 68,
            type_name: 'AI漫剧',
            vod_name: '星河觉醒 AI版',
            vod_year: '2026',
            vod_remarks: '完结',
            vod_pic: 'https://cdn.bfzy.test/poster/166542.jpg',
            vod_time: '2026-12-10 10:00:00',
            vod_play_from: 'bfzym3u8',
            vod_play_url: '全集$https://s3.bfzy.test/166542/index.m3u8',
          },
          {
            vod_id: 999999,
            type_id: 68,
            type_name: '擦边短剧',
            vod_name: 'Bad NSFW Title',
            vod_pic: 'https://cdn.bfzy.test/poster/bad.jpg',
            vod_play_from: 'bfzym3u8',
            vod_play_url: '全集$https://s3.bfzy.test/bad/index.m3u8',
          },
        ],
      });
    }

    if (parsed.hostname === 'lzi.test') {
      const multiEpItem = {
        vod_id: 170746,
        type_id: 52,
        type_name: 'AI漫剧',
        vod_name: '星河半世萤梦 AI漫剧',
        vod_year: '2026',
        vod_remarks: '更新至第4集',
        vod_pic: 'https://cdn.lzi.test/poster/170746.png',
        vod_actor: '林德煌 黄皓泽',
        vod_time: '2026-12-11 12:00:00',
        vod_play_from: 'liangzi$$$lzm3u8',
        vod_play_url:
          '第01集$https://v.lzi.test/share/1#第02集$https://v.lzi.test/share/2#第03集$https://v.lzi.test/share/3#第04集$https://v.lzi.test/share/4' +
          '$$$' +
          '第01集$https://v.lzi.test/hls/1/index.m3u8#第02集$https://v.lzi.test/hls/2/index.m3u8#第03集$https://v.lzi.test/hls/3/index.m3u8#第04集$https://v.lzi.test/hls/4/index.m3u8',
      };
      return jsonResponse({ list: [multiEpItem] });
    }

    if (parsed.hostname === 'modu.test') {
      return jsonResponse({
        list: [
          {
            vod_id: 94318,
            type_id: 42,
            type_name: 'AI漫剧',
            vod_name: '星河觉醒 AI版',
            vod_pic: 'https://cdn.modu.test/dup.jpg',
            vod_play_from: 'modum3u8',
            vod_play_url: '全集$https://play.modu.test/dup/index.m3u8',
          },
          {
            vod_id: 94319,
            type_id: 42,
            type_name: 'AI漫剧',
            vod_name: '朱雀照骨 AI漫剧',
            vod_year: '2026',
            vod_remarks: '全集',
            vod_pic: 'https://cdn.modu.test/94319.jpg',
            vod_play_from: 'modum3u8',
            vod_play_url: '全集$https://play.modu.test/94319/index.m3u8',
          },
        ],
      });
    }

    if (parsed.hostname === 'mtzy.test') {
      const tParam = parsed.searchParams.get('t');
      if (tParam === '54' || parsed.searchParams.get('ids') === '54001') {
        return jsonResponse({
          list: [
            {
              vod_id: 54001,
              type_id: 54,
              type_name: 'AI短剧',
              vod_name: '萌宝降世 AI短剧',
              vod_year: '2026',
              vod_pic: 'https://cdn.mtzy.test/54001.jpg',
              vod_play_from: 'mtm3u8',
              vod_play_url: '全集$https://play.mtzy.test/54001/index.m3u8',
            },
          ],
        });
      }
      return jsonResponse({
        list: [
          {
            vod_id: 56001,
            type_id: 56,
            type_name: 'AI动漫',
            vod_name: '星河法神 AI动漫',
            vod_year: '2026',
            vod_pic: 'https://cdn.mtzy.test/56001.jpg',
            vod_play_from: 'mtm3u8',
            vod_play_url: '第1集$https://play.mtzy.test/56001/1/index.m3u8#第2集$https://play.mtzy.test/56001/2/index.m3u8',
          },
        ],
      });
    }

    if (parsed.hostname === 'acfun.test') {
      if (parsed.pathname === '/rest/pc-direct/search/video') {
        return jsonResponse({
          videoList: [
            {
              contentId: 88001122,
              title: '圣哉降临 | 星河 AI短片',
              playDuration: '06:59',
              ctime: 1767225600000,
              decr: '国产AI短片科幻作品',
              coverUrl: 'https://cdn.acfun.test/88001122.png',
              userName: 'AcFun Creator',
            },
            {
              contentId: 88001123,
              title: '可灵AI提示词教程下载安装',
              playDuration: '05:00',
              ctime: 1767225600000,
              coverUrl: 'https://cdn.acfun.test/tutorial.png',
            },
          ],
        });
      }
      if (parsed.pathname === '/v/ac88001122') {
        const videoInfo = {
          title: '圣哉降临 | 星河 AI短片',
          description: '包含特殊字符 }; 的科幻AI短片介绍',
          coverUrl: 'https://cdn.acfun.test/88001122.png',
          createTimeMillis: 1767225600000,
          viewCount: 512,
          user: { name: 'AcFun Creator' },
          currentVideoInfo: {
            durationMillis: 419000,
            ksPlayJson: JSON.stringify({
              adaptationSet: [
                {
                  representation: [
                    { qualityLabel: '720P', url: 'https://video.acfun.test/88001122_720.m3u8' },
                    { qualityLabel: '1080P', url: 'https://video.acfun.test/88001122_1080.m3u8' },
                  ],
                },
              ],
            }),
          },
        };
        return new Response(
          `<html><script>window.pageInfo = window.videoInfo = ${JSON.stringify(videoInfo)};</script></html>`,
          { status: 200, headers: { 'content-type': 'text/html' } }
        );
      }
      if (parsed.pathname === '/v/ac88009999') {
        const evilInfo = {
          title: 'Evil SSRF AcFun',
          coverUrl: 'https://cdn.acfun.test/evil.png',
          currentVideoInfo: {
            durationMillis: 120000,
            ksPlayJson: JSON.stringify({
              adaptationSet: [
                { representation: [{ qualityLabel: '1080P', url: 'https://evil.test/secret.m3u8' }] },
              ],
            }),
          },
        };
        return new Response(
          `<html><script>window.pageInfo = window.videoInfo = ${JSON.stringify(evilInfo)};</script></html>`,
          { status: 200, headers: { 'content-type': 'text/html' } }
        );
      }
    }

    return jsonResponse({}, 404);
  };

  try {
    const cnAll = await getAiFilms({ country: 'trung-quoc', page: 1, limit: 20 });
    assert.ok(cnAll.total >= 5);
    assert.ok(cnAll.items.every((item) => item.countryCode === 'trung-quoc' && item.source === 'ai'));
    assert.ok(!cnAll.items.some((item) => item.title.includes('Bad NSFW') || item.title.includes('教程')));
    assert.equal(
      cnAll.items.filter((item) => item.title === '星河觉醒 AI版').length,
      1
    );

    const cnSeries = await getAiFilms({ country: 'trung-quoc', type: 'series', page: 1, limit: 20 });
    assert.ok(cnSeries.items.length >= 2);
    assert.ok(cnSeries.items.every((item) => item.type === 'series'));
    assert.ok(cnSeries.items.some((item) => item.slug === 'ai:cn~lzi~170746'));

    const cnSearched = await getAiFilms({ q: '星河', country: 'trung-quoc', page: 1, limit: 20 });
    assert.ok(cnSearched.items.some((item) => item.slug === 'ai:cn~bfzy~166542'));
    assert.ok(cnSearched.items.some((item) => item.slug === 'ai:ac~88001122'));
    assert.ok(!cnSearched.items.some((item) => item.slug === 'ai:cn~mtzy~54001'));

    const bfzyDetail = await getAiFilmTitleBySlug('ai:cn~bfzy~166542');
    assert.equal(bfzyDetail.countryCode, 'trung-quoc');
    assert.deepEqual(bfzyDetail.actors, ['李明', '王芳']);
    assert.deepEqual(bfzyDetail.directors, ['张导']);
    assert.equal(resolveAiFilmEpisodeById(bfzyDetail.episodes[0].id).streamType, 'hls');

    const lziDetail = await getAiFilmTitleBySlug('ai:cn~lzi~170746');
    assert.equal(lziDetail.type, 'series');
    assert.equal(lziDetail.episodes.length, 4);
    assert.equal(lziDetail.seasons.length, 1);
    assert.equal(typeof lziDetail.seasons[0].id, 'string');
    assert.ok(lziDetail.seasons[0].id.length > 0);
    assert.equal(lziDetail.seasons[0].episodes.length, 4);
    assert.deepEqual(lziDetail.actors, ['林德煌', '黄皓泽']);
    assert.equal(lziDetail.episodes[0].isFreePreview, true);
    assert.equal(lziDetail.episodes[2].isFreePreview, true);
    assert.equal(lziDetail.episodes[3].isFreePreview, false);
    assert.deepEqual(lziDetail.episodes[0].availableServers, [
      'Phim AI (LiangZi AI) • HLS',
      'Phim AI (LiangZi AI) • Embed',
    ]);
    assert.equal(resolveAiFilmEpisodeById(lziDetail.episodes[0].id).streamType, 'hls');

    const acDetail = await getAiFilmTitleBySlug('ai:ac~88001122');
    assert.equal(acDetail.quality, 'FHD');
    assert.deepEqual(acDetail.directors, ['AcFun Creator']);
    assert.equal(acDetail.viewCount, 512);
    assert.equal(acDetail.synopsis, '包含特殊字符 }; 的科幻AI短片介绍');
    assert.equal(
      resolveAiFilmEpisodeById(acDetail.episodes[0].id).manifestUrl,
      'https://video.acfun.test/88001122_1080.m3u8'
    );
    assert.deepEqual(resolveAiFilmEpisodeById(acDetail.episodes[0].id).headers, {
      referer: 'https://www.acfun.cn/',
    });

    await assert.rejects(() => getAiFilmTitleBySlug('ai:ac~88009999'), { statusCode: 403 });
  } finally {
    clearAiFilmsCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    restoreProviderEnv(savedEnv);
  }
});

test('maccms.live (FeiFan, iKun) and cn-ai-films.live (WuJin AI漫剧) fetch, filter adult content, map seasons and resolve HLS streams', async () => {
  const {
    clearMacCmsCache,
    getMacCmsLatest,
    getMacCmsTitleBySlug,
    resolveMacCmsEpisodeById,
    searchMacCmsTitles,
  } = await import('./maccms.live.js');

  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedEnv = snapshotAndClearProviderEnv();

  env.ffzyBaseUrl = 'https://ffzy-unit.test/api.php/provide/vod';
  env.ikunBaseUrl = 'https://ikun-unit.test/api.php/provide/vod';
  env.cnAiWujinBaseUrl = 'https://wujin-unit.test/api.php/provide/vod';
  clearMacCmsCache();
  clearAiFilmsCache();

  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'ffzy-unit.test') {
      if (parsed.searchParams.get('ids') === '4001') {
        return jsonResponse({
          list: [
            {
              vod_id: 4001,
              type_id: 6,
              type_name: '动作片',
              vod_name: 'Shadow Blade',
              vod_sub: 'Lưỡi Kiếm Bóng Đêm',
              vod_year: '2026',
              vod_area: '中国大陆',
              vod_remarks: 'HD',
              vod_pic: 'https://cdn.ffzy-unit.test/4001.jpg',
              vod_actor: 'Trần A, Lý B',
              vod_director: 'Đạo diễn C',
              vod_content: '<p>Phim hành động kiếm hiệp</p>',
              vod_play_from: 'ffm3u8$$$feifan',
              vod_play_url:
                'HD$https://cdn.ffzy-unit.test/4001/index.m3u8$$$HD$https://cdn.ffzy-unit.test/4001/embed.html',
            },
          ],
        });
      }
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: 4001,
            type_id: 6,
            type_name: '动作片',
            vod_name: 'Shadow Blade',
            vod_year: '2026',
            vod_area: '中国大陆',
            vod_remarks: 'HD',
            vod_pic: 'https://cdn.ffzy-unit.test/4001.jpg',
            vod_time: '2026-12-12 08:00:00',
            vod_play_from: 'ffm3u8',
            vod_play_url: 'HD$https://cdn.ffzy-unit.test/4001/index.m3u8',
          },
        ],
      });
    }

    if (parsed.hostname === 'ikun-unit.test') {
      if (parsed.searchParams.get('ids') === '5001') {
        return jsonResponse({
          list: [
            {
              vod_id: 5001,
              type_id: 13,
              type_name: '国产剧',
              vod_name: 'Chiến Ký iKun',
              vod_year: '2026',
              vod_area: '中国大陆',
              vod_remarks: '更新至04',
              vod_pic: 'https://cdn.ikun-unit.test/5001.webp',
              vod_play_from: 'ikm3u8',
              vod_play_url:
                '第01集$https://cdn.ikun-unit.test/5001/1.m3u8#第02集$https://cdn.ikun-unit.test/5001/2.m3u8#第03集$https://cdn.ikun-unit.test/5001/3.m3u8#第04集$https://cdn.ikun-unit.test/5001/4.m3u8',
            },
          ],
        });
      }
      return jsonResponse({
        total: 2,
        list: [
          {
            vod_id: 5001,
            type_id: 13,
            type_name: '国产剧',
            vod_name: 'Chiến Ký iKun',
            vod_year: '2026',
            vod_area: '中国大陆',
            vod_remarks: '更新至04',
            vod_pic: 'https://cdn.ikun-unit.test/5001.webp',
            vod_time: '2026-12-12 09:00:00',
            vod_play_from: 'ikm3u8',
            vod_play_url:
              '第01集$https://cdn.ikun-unit.test/5001/1.m3u8#第02集$https://cdn.ikun-unit.test/5001/2.m3u8#第03集$https://cdn.ikun-unit.test/5001/3.m3u8#第04集$https://cdn.ikun-unit.test/5001/4.m3u8',
          },
          {
            vod_id: 5998,
            type_id: 5,
            type_name: '伦理片',
            vod_name: 'Adult Filtered',
            vod_year: '2026',
            vod_pic: 'https://cdn.ikun-unit.test/5998.webp',
            vod_play_from: 'ikm3u8',
            vod_play_url: 'HD$https://cdn.ikun-unit.test/5998.m3u8',
          },
        ],
      });
    }

    if (parsed.hostname === 'wujin-unit.test') {
      if (parsed.searchParams.get('ids') === '77001') {
        return jsonResponse({
          list: [
            {
              vod_id: 77001,
              type_id: 63,
              type_name: 'AI漫剧',
              vod_name: 'WuJin AI 漫剧测试',
              vod_year: '2026',
              vod_remarks: '更新至04',
              vod_pic: 'https://cdn.wujin-unit.test/77001.jpg',
              vod_play_from: 'wjm3u8',
              vod_play_url:
                '第01集$https://cdn.wujin-unit.test/77001/1.m3u8#第02集$https://cdn.wujin-unit.test/77001/2.m3u8#第03集$https://cdn.wujin-unit.test/77001/3.m3u8#第04集$https://cdn.wujin-unit.test/77001/4.m3u8',
            },
          ],
        });
      }
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: 77001,
            type_id: 63,
            type_name: 'AI漫剧',
            vod_name: 'WuJin AI 漫剧测试',
            vod_year: '2026',
            vod_remarks: '更新至04',
            vod_pic: 'https://cdn.wujin-unit.test/77001.jpg',
            vod_time: '2026-12-12 10:00:00',
            vod_play_from: 'wjm3u8',
            vod_play_url:
              '第01集$https://cdn.wujin-unit.test/77001/1.m3u8#第02集$https://cdn.wujin-unit.test/77001/2.m3u8#第03集$https://cdn.wujin-unit.test/77001/3.m3u8#第04集$https://cdn.wujin-unit.test/77001/4.m3u8',
          },
        ],
      });
    }

    return jsonResponse({}, 404);
  };

  try {
    const ffLatest = await getMacCmsLatest({ providerKey: 'ffzy', category: 'latest' });
    assert.deepEqual(
      ffLatest.items.map((i) => i.slug),
      ['ff:4001']
    );
    assert.equal(ffLatest.items[0].countryCode, 'trung-quoc');

    const ikSearch = await searchMacCmsTitles({ providerKey: 'ikun', q: 'Chiến' });
    assert.deepEqual(
      ikSearch.items.map((i) => i.slug),
      ['ik:5001']
    );

    const ffDetail = await getMacCmsTitleBySlug('ff:4001');
    assert.equal(ffDetail.synopsis, 'Phim hành động kiếm hiệp');
    assert.deepEqual(ffDetail.episodes[0].availableServers, [
      'FeiFan • HLS',
      'FeiFan • Embed',
    ]);
    assert.equal(
      resolveMacCmsEpisodeById(ffDetail.episodes[0].id).manifestUrl,
      'https://cdn.ffzy-unit.test/4001/index.m3u8'
    );

    const ikDetail = await getMacCmsTitleBySlug('ik:5001');
    assert.equal(ikDetail.type, 'series');
    assert.equal(ikDetail.seasons.length, 1);
    assert.equal(ikDetail.seasons[0].episodes.length, 4);
    assert.equal(ikDetail.episodes[0].isFreePreview, true);
    assert.equal(ikDetail.episodes[2].isFreePreview, true);
    assert.equal(ikDetail.episodes[3].isFreePreview, false);
    assert.equal(resolveMacCmsEpisodeById(ikDetail.episodes[0].id).streamType, 'hls');

    const wujinAi = await getAiFilms({ country: 'trung-quoc' });
    assert.ok(wujinAi.items.some((i) => i.slug === 'ai:cn~wujin~77001'));
    const wujinDetail = await getAiFilmTitleBySlug('ai:cn~wujin~77001');
    assert.equal(wujinDetail.episodes.length, 4);
    assert.equal(wujinDetail.episodes[3].isFreePreview, false);
    assert.equal(
      resolveAiFilmEpisodeById(wujinDetail.episodes[0].id).manifestUrl,
      'https://cdn.wujin-unit.test/77001/1.m3u8'
    );
  } finally {
    clearMacCmsCache();
    clearAiFilmsCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    restoreProviderEnv(savedEnv);
  }
});

test('cn-ai-films.live expands to guangsu, jinying, subo, bdzy, xinlang AI sources', async () => {
  const { hasConfiguredCnAiSources } = await import('./cn-ai-films.live.js');
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedEnv = snapshotAndClearProviderEnv();

  clearAiFilmsCache();
  assert.equal(hasConfiguredCnAiSources(), false);

  env.cnAiGuangsuBaseUrl = 'https://guangsu.test/api.php/provide/vod';
  env.cnAiJinyingBaseUrl = 'https://jinying.test/api.php/provide/vod';
  env.cnAiSuboBaseUrl = 'https://subo.test/api.php/provide/vod';
  env.cnAiBdzyBaseUrl = 'https://bdzy.test/api.php/provide/vod';
  env.cnAiXinlangBaseUrl = 'https://xinlang.test/xinlangapi.php/provide/vod';
  assert.equal(hasConfiguredCnAiSources(), true);

  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  const siteFixtures = {
    'guangsu.test': { vodId: 101, typeId: 52, key: 'guangsu', title: 'GuangSu AI 漫剧' },
    'jinying.test': { vodId: 102, typeId: 48, key: 'jinying', title: 'JinYing AI 短剧' },
    'subo.test': { vodId: 103, typeId: 45, key: 'subo', title: 'SuBo AI 短剧' },
    'bdzy.test': { vodId: 104, typeId: 54, key: 'bdzy', title: 'BaiDu AI 漫剧' },
    'xinlang.test': { vodId: 105, typeId: 57, key: 'xinlang', title: 'XinLang AI 漫剧' },
  };

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    const fixture = siteFixtures[parsed.hostname];
    if (!fixture) {
      return jsonResponse({}, 404);
    }
    assert.equal(
      parsed.searchParams.get('ids') || parsed.searchParams.get('t'),
      parsed.searchParams.get('ids') ? String(fixture.vodId) : String(fixture.typeId)
    );
    return jsonResponse({
      list: [
        {
          vod_id: fixture.vodId,
          type_id: fixture.typeId,
          type_name: 'AI漫剧',
          vod_name: fixture.title,
          vod_year: '2026',
          vod_remarks: '全集',
          vod_pic: `https://cdn.${parsed.hostname}/${fixture.vodId}.jpg`,
          vod_time: '2026-12-13 10:00:00',
          vod_play_from: `${fixture.key}m3u8`,
          vod_play_url: `HD$https://play.${parsed.hostname}/${fixture.vodId}/index.m3u8`,
        },
      ],
    });
  };

  try {
    const listed = await getAiFilms({ country: 'trung-quoc', page: 1, limit: 20 });
    const slugs = listed.items.map((item) => item.slug);
    assert.deepEqual(slugs.sort(), [
      'ai:cn~bdzy~104',
      'ai:cn~guangsu~101',
      'ai:cn~jinying~102',
      'ai:cn~subo~103',
      'ai:cn~xinlang~105',
    ]);

    for (const [host, fixture] of Object.entries(siteFixtures)) {
      const detail = await getAiFilmTitleBySlug(`ai:cn~${fixture.key}~${fixture.vodId}`);
      assert.equal(detail.title, fixture.title);
      assert.equal(
        resolveAiFilmEpisodeById(detail.episodes[0].id).manifestUrl,
        `https://play.${host}/${fixture.vodId}/index.m3u8`
      );
    }
  } finally {
    clearAiFilmsCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    restoreProviderEnv(savedEnv);
  }
});

test('maccms.live supports suoni, zuid, sdzy, rycj with 4K resolution, vietnam mapping, theaters typing & local-filter search fallback', async () => {
  const {
    clearMacCmsCache,
    getMacCmsLatest,
    getMacCmsTitleBySlug,
    isMacCmsSlug,
    MACCMS_PROVIDER_KEYS,
    resolveMacCmsEpisodeById,
    searchMacCmsTitles,
  } = await import('./maccms.live.js');

  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedEnv = snapshotAndClearProviderEnv();

  env.suoniBaseUrl = 'https://suoni.test/api.php/provide/vod';
  env.zuidBaseUrl = 'https://zuid.test/api.php/provide/vod';
  env.sdzyBaseUrl = 'https://sdzy.test/api.php/provide/vod';
  env.rycjBaseUrl = 'https://rycj.test/api.php/provide/vod';
  clearMacCmsCache();

  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
  const requestedUrls = [];

  globalThis.fetch = async (url) => {
    requestedUrls.push(String(url));
    const parsed = new URL(url);
    const ids = parsed.searchParams.get('ids');
    const tParam = parsed.searchParams.get('t');
    const wdParam = parsed.searchParams.get('wd');

    if (parsed.hostname === 'suoni.test') {
      assert.equal(wdParam, null);
      if (ids === '6201') {
        return jsonResponse({
          list: [
            {
              vod_id: 6201,
              type_id: 62,
              type_name: '4K电影',
              vod_name: 'Hành Tinh 4K',
              vod_en: 'Planet 4K',
              vod_area: '美国',
              vod_remarks: '4K',
              vod_pic: 'https://cdn.suoni.test/6201.jpg',
              vod_content: 'Kiệt tác chiếu rạp',
              vod_play_from: 'snm3u8',
              vod_play_url: '4K$https://cdn.suoni.test/6201/master.m3u8',
            },
          ],
        });
      }
      if (tParam === '62') {
        return jsonResponse({
          total: 2,
          list: [
            {
              vod_id: 6201,
              type_id: 62,
              type_name: '4K电影',
              vod_name: 'Hành Tinh 4K',
              vod_en: 'Planet 4K',
              vod_area: '美国',
              vod_remarks: '4K',
              vod_pic: 'https://cdn.suoni.test/6201.jpg',
              vod_content: 'Kiệt tác chiếu rạp',
              vod_play_from: 'snm3u8',
              vod_play_url: '4K$https://cdn.suoni.test/6201/master.m3u8',
            },
            {
              vod_id: 6202,
              type_id: 62,
              type_name: '4K电影',
              vod_name: 'Sài Gòn Đêm',
              vod_area: '越南',
              vod_remarks: '4K',
              vod_pic: 'https://cdn.suoni.test/6202.jpg',
              vod_play_from: 'snm3u8',
              vod_play_url:
                'Tập 1$https://cdn.suoni.test/6202/1.m3u8#Tập 2$https://cdn.suoni.test/6202/2.m3u8',
            },
          ],
        });
      }
      if (tParam === '71') {
        return jsonResponse({
          total: 1,
          list: [
            {
              vod_id: 7101,
              type_id: 71,
              type_name: 'Netflix电影',
              vod_name: 'Netflix Horizon',
              vod_area: '欧美',
              vod_remarks: 'HD',
              vod_pic: 'https://cdn.suoni.test/7101.jpg',
              vod_play_from: 'snm3u8',
              vod_play_url: 'HD$https://cdn.suoni.test/7101/master.m3u8',
            },
          ],
        });
      }
      if (tParam === '72') {
        return jsonResponse({
          total: 1,
          list: [
            {
              vod_id: 7201,
              type_id: 72,
              type_name: 'Netflix剧',
              vod_name: 'Netflix Series Alpha',
              vod_area: '韩国',
              vod_remarks: '更新至02',
              vod_pic: 'https://cdn.suoni.test/7201.jpg',
              vod_play_from: 'snm3u8',
              vod_play_url:
                'Tập 1$https://cdn.suoni.test/7201/1.m3u8#Tập 2$https://cdn.suoni.test/7201/2.m3u8',
            },
          ],
        });
      }
      return jsonResponse({ total: 0, list: [] });
    }

    if (parsed.hostname === 'zuid.test') {
      return jsonResponse({
        list: [
          {
            vod_id: 8101,
            type_id: 71,
            type_name: 'Netflix',
            vod_name: 'ZuiDa Netflix 4K',
            vod_area: '美国',
            vod_remarks: '4K',
            vod_pic: 'https://cdn.zuid.test/8101.jpg',
            vod_play_from: 'zdm3u8',
            vod_play_url: '4K$https://cdn.zuid.test/8101/master.m3u8',
          },
        ],
      });
    }

    if (parsed.hostname === 'sdzy.test') {
      return jsonResponse({
        list: [
          {
            vod_id: 8201,
            type_id: 62,
            type_name: '4K电影',
            vod_name: 'ShanDian 4K Hit',
            vod_area: '英国',
            vod_remarks: 'HD',
            vod_pic: 'https://cdn.sdzy.test/8201.jpg',
            vod_play_from: 'sdm3u8',
            vod_play_url: 'HD$https://cdn.sdzy.test/8201/master.m3u8',
          },
        ],
      });
    }

    if (parsed.hostname === 'rycj.test') {
      if (ids === '8301') {
        return jsonResponse({
          list: [
            {
              vod_id: 8301,
              type_id: 6,
              type_name: '动作片',
              vod_name: 'RuYi Action Cinema',
              vod_area: '法国',
              vod_remarks: 'HD',
              vod_pic: 'https://cdn.rycj.test/8301.jpg',
              vod_play_from: 'rym3u8',
              vod_play_url: 'HD$https://cdn.rycj.test/8301/master.m3u8',
            },
          ],
        });
      }
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: 8301,
            type_id: 6,
            type_name: '动作片',
            vod_name: 'RuYi Action Cinema',
            vod_area: '法国',
            vod_remarks: 'HD',
            vod_pic: 'https://cdn.rycj.test/8301.jpg',
            vod_play_from: 'rym3u8',
            vod_play_url: 'HD$https://cdn.rycj.test/8301/master.m3u8',
          },
        ],
      });
    }

    return jsonResponse({}, 404);
  };

  try {
    assert.equal(MACCMS_PROVIDER_KEYS.length, 41);
    assert.deepEqual(MACCMS_PROVIDER_KEYS.slice(0, 14), [
      'ffzy',
      'ikun',
      'suoni',
      'zuid',
      'sdzy',
      'rycj',
      'niuniu',
      'wujin',
      'bfzy',
      'lzi',
      'dytt',
      'modu',
      'yzzy',
      'hongniu',
    ]);
    for (const key of [
      'hgyx',
      'lovedan',
      'wsyzy',
      'kuaiche',
      'okzy',
      'yaya',
      'xinlang',
      'guangsu',
      'jinying',
      'subo',
      'huohu',
      'huya',
      'yinghua',
      'xgzy',
      'dzzy',
      'tianya',
      'uku',
      'diyi',
      'baidu',
      'jisu',
      'iqiyi',
      'changzhang',
      'jiji',
      'zy360',
    ]) {
      assert.ok(MACCMS_PROVIDER_KEYS.includes(key), `Missing MacCMS provider ${key}`);
    }
    assert.equal(isMacCmsSlug('sn:6201'), true);
    assert.equal(isMacCmsSlug('zd:8101'), true);
    assert.equal(isMacCmsSlug('sd:8201'), true);
    assert.equal(isMacCmsSlug('ry:8301'), true);
    assert.equal(isMacCmsSlug('vs:abc'), false);

    const snTheaters = await getMacCmsLatest({ providerKey: 'suoni', category: 'theaters' });
    assert.equal(snTheaters.items[0].slug, 'sn:6201');
    assert.equal(snTheaters.items[0].quality, '4K');
    assert.equal(snTheaters.items[0].isTheatrical, true);
    assert.equal(snTheaters.items[0].type, 'movie');
    assert.equal(snTheaters.items[1].slug, 'sn:6202');
    assert.equal(snTheaters.items[1].countryCode, 'viet-nam');
    assert.equal(snTheaters.items[1].countryName, 'Việt Nam');
    assert.equal(snTheaters.items[1].type, 'series');

    const snSearchAccent = await searchMacCmsTitles({ providerKey: 'suoni', q: 'viet nam' });
    assert.deepEqual(
      snSearchAccent.items.map((item) => item.slug),
      ['sn:6202']
    );
    const snSearchSeries = await searchMacCmsTitles({
      providerKey: 'suoni',
      q: 'netflix',
      type: 'series',
    });
    assert.deepEqual(
      snSearchSeries.items.map((item) => item.slug),
      ['sn:7201']
    );
    assert.equal(
      requestedUrls.some((u) => u.includes('suoni.test') && u.includes('wd=')),
      false
    );

    const rySearch = await searchMacCmsTitles({ providerKey: 'rycj', q: 'RuYi' });
    assert.deepEqual(
      rySearch.items.map((item) => item.slug),
      ['ry:8301']
    );
    assert.equal(
      requestedUrls.some((u) => u.includes('rycj.test') && u.includes('wd=RuYi')),
      true
    );

    const snDetail = await getMacCmsTitleBySlug('sn:6201');
    assert.equal(snDetail.quality, '4K');
    assert.equal(snDetail.isTheatrical, true);
    assert.equal(resolveMacCmsEpisodeById(snDetail.episodes[0].id).maxResolution, '2160p');

    const zdDetail = await getMacCmsTitleBySlug('zd:8101');
    assert.equal(zdDetail.quality, '4K');
    assert.equal(resolveMacCmsEpisodeById(zdDetail.episodes[0].id).maxResolution, '2160p');

    const sdDetail = await getMacCmsTitleBySlug('sd:8201');
    assert.equal(sdDetail.quality, '4K');
    assert.equal(resolveMacCmsEpisodeById(sdDetail.episodes[0].id).maxResolution, '2160p');

    const ryDetail = await getMacCmsTitleBySlug('ry:8301');
    assert.equal(ryDetail.quality, 'HD');
    assert.equal(resolveMacCmsEpisodeById(ryDetail.episodes[0].id).maxResolution, '1080p');
  } finally {
    clearMacCmsCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    restoreProviderEnv(savedEnv);
  }
});

test('vsmov.live getVsmovByCountry and nguonc.live country alias mapping work end-to-end', async () => {
  const { getVsmovByCountry } = await import('./vsmov.live.js');
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedEnv = snapshotAndClearProviderEnv();

  env.vsmovBaseUrl = 'https://vsmov-country.test/api';
  env.nguoncBaseUrl = 'https://nguonc-alias.test';
  clearVsmovCache();
  clearNguonCCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'vsmov-country.test') {
      if (parsed.pathname === '/api/quoc-gia/viet-nam') {
        return jsonResponse({
          status: true,
          pagination: { totalItems: 1 },
          items: [
            {
              slug: 'mua-do',
              name: 'Mưa Đỏ',
              type: 'single',
              year: 2025,
              country: [{ name: 'Việt Nam', slug: 'viet-nam' }],
            },
          ],
        });
      }
      return jsonResponse({}, 404);
    }

    if (parsed.hostname === 'nguonc-alias.test') {
      if (parsed.pathname === '/api/films/quoc-gia/my') {
        return jsonResponse({
          status: 'success',
          paginate: { total_items: 1 },
          items: [
            {
              slug: 'us-film-1',
              name: 'US Film 1',
              category: {
                4: { group: { name: 'Quốc gia' }, list: [{ name: 'Mỹ', slug: 'my' }] },
              },
            },
          ],
        });
      }
      if (parsed.pathname === '/api/films/search') {
        return jsonResponse({
          status: 'success',
          paginate: { total_items: 2 },
          items: [
            {
              slug: 'us-match',
              name: 'Hero US',
              category: {
                4: { group: { name: 'Quốc gia' }, list: [{ name: 'Mỹ', slug: 'my' }] },
              },
            },
            {
              slug: 'kr-skip',
              name: 'Hero KR',
              category: {
                4: { group: { name: 'Quốc gia' }, list: [{ name: 'Hàn Quốc', slug: 'han-quoc' }] },
              },
            },
          ],
        });
      }
    }

    return jsonResponse({}, 404);
  };

  try {
    const vsVn = await getVsmovByCountry({ country: 'viet-nam', page: 1, limit: 12 });
    assert.deepEqual(
      vsVn.items.map((item) => item.slug),
      ['vs:mua-do']
    );

    const vsViaSearch = await searchVsmovTitles({ q: '', country: 'viet-nam', page: 1, limit: 12 });
    assert.deepEqual(
      vsViaSearch.items.map((item) => item.slug),
      ['vs:mua-do']
    );

    const vsEmpty = await getVsmovByCountry({ country: 'unknown-country' });
    assert.deepEqual(vsEmpty, { items: [], total: 0, page: 1, limit: 24 });

    const ncAuMy = await searchNguonCTitles({ country: 'au-my', page: 1, limit: 12 });
    assert.deepEqual(
      ncAuMy.items.map((item) => item.slug),
      ['nc:us-film-1']
    );

    const ncKeywordAlias = await searchNguonCTitles({ q: 'Hero', country: 'au-my', page: 1, limit: 12 });
    assert.deepEqual(
      ncKeywordAlias.items.map((item) => item.slug),
      ['nc:us-match']
    );
  } finally {
    clearVsmovCache();
    clearNguonCCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    restoreProviderEnv(savedEnv);
  }
});

test('maccms.live supports niuniu, wujin, bfzy, lzi, dytt, modu, yzzy, hongniu with precise 4K/theaters typing & YouZhi AI t=117', async () => {
  const {
    clearMacCmsCache,
    getMacCmsLatest,
    getMacCmsTitleBySlug,
    isMacCmsSlug,
    resolveMacCmsEpisodeById,
    searchMacCmsTitles,
  } = await import('./maccms.live.js');
  const { hasConfiguredCnAiSources } = await import('./cn-ai-films.live.js');

  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedEnv = snapshotAndClearProviderEnv();

  clearMacCmsCache();
  clearAiFilmsCache();
  assert.equal(hasConfiguredCnAiSources(), false);

  env.niuniuBaseUrl = 'https://niuniu.test/api.php/provide/vod';
  env.wujinBaseUrl = 'https://wujin.test/api.php/provide/vod';
  env.bfzyBaseUrl = 'https://bfzy.test/api.php/provide/vod';
  env.lziBaseUrl = 'https://lzi.test/api.php/provide/vod';
  env.dyttBaseUrl = 'https://dytt.test/api.php/provide/vod';
  env.moduBaseUrl = 'https://modu.test/api.php/provide/vod';
  env.yzzyBaseUrl = 'https://yzzy.test/inc/apijson.php';
  env.hongniuBaseUrl = 'https://hongniu.test/api.php/provide/vod';
  env.cnAiYzzyBaseUrl = 'https://yzzy.test/inc/apijson.php';
  assert.equal(hasConfiguredCnAiSources(), true);

  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
  const requestedUrls = [];

  globalThis.fetch = async (url) => {
    requestedUrls.push(String(url));
    const parsed = new URL(url);
    const tParam = parsed.searchParams.get('t');
    const ids = parsed.searchParams.get('ids');

    if (parsed.hostname === 'niuniu.test') {
      if (ids === '5001' || tParam === '62' || tParam === '71') {
        return jsonResponse({
          total: 1,
          list: [
            {
              vod_id: 5001,
              type_id: 62,
              type_name: '4K电影',
              vod_name: 'NiuNiu 4K Ultra',
              vod_area: '美国',
              vod_remarks: 'HD',
              vod_pic: 'https://cdn.niuniu.test/5001.jpg',
              vod_play_from: 'nnm3u8',
              vod_play_url: '4K$https://cdn.niuniu.test/5001/index.m3u8',
            },
          ],
        });
      }
      return jsonResponse({ total: 0, list: [] });
    }

    if (parsed.hostname === 'wujin.test') {
      if (ids === '5002' || tParam === '60' || tParam === '61') {
        return jsonResponse({
          total: 1,
          list: [
            {
              vod_id: 5002,
              type_id: 60,
              type_name: 'Netflix电影',
              vod_name: 'WuJin Netflix Originals',
              vod_area: '欧美',
              vod_remarks: 'HD',
              vod_pic: 'https://cdn.wujin.test/5002.jpg',
              vod_play_from: 'wjm3u8',
              vod_play_url: 'HD$https://cdn.wujin.test/5002/index.m3u8',
            },
          ],
        });
      }
      return jsonResponse({ total: 0, list: [] });
    }

    if (parsed.hostname === 'bfzy.test') {
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: 5003,
            type_id: 62,
            type_name: '反转爽文',
            vod_name: 'BaoFeng Short Story',
            vod_area: '中国大陆',
            vod_remarks: '完结',
            vod_pic: 'https://cdn.bfzy.test/5003.jpg',
            vod_play_from: 'bfm3u8',
            vod_play_url: 'HD$https://cdn.bfzy.test/5003/index.m3u8',
          },
        ],
      });
    }

    if (parsed.hostname === 'yzzy.test') {
      if (tParam === '117' || ids === '5199') {
        return jsonResponse({
          total: 1,
          list: [
            {
              vod_id: 5199,
              type_id: 117,
              type_name: 'AI漫剧',
              vod_name: 'YouZhi AI漫剧 Demo',
              vod_year: '2026',
              vod_remarks: 'AI漫剧',
              vod_pic: 'https://cdn.yzzy.test/5199.jpg',
              vod_play_from: 'yzm3u8',
              vod_play_url: 'HD$https://cdn.yzzy.test/5199/index.m3u8',
            },
          ],
        });
      }
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: 5007,
            type_id: 62,
            type_name: '大陆综艺',
            vod_name: 'YouZhi Variety',
            vod_area: '中国大陆',
            vod_remarks: 'HD',
            vod_pic: 'https://cdn.yzzy.test/5007.jpg',
            vod_play_from: 'yzm3u8',
            vod_play_url: 'HD$https://cdn.yzzy.test/5007/index.m3u8',
          },
        ],
      });
    }

    const fallbackHostPrefix = {
      'lzi.test': ['lz', 5004, 6],
      'dytt.test': ['dy', 5005, 6],
      'modu.test': ['md', 5006, 2],
      'hongniu.test': ['hn', 5008, 5],
    }[parsed.hostname];

    if (fallbackHostPrefix) {
      const [prefix, vodId, typeId] = fallbackHostPrefix;
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: vodId,
            type_id: typeId,
            type_name: '动作片',
            vod_name: `${prefix.toUpperCase()} Sample Film`,
            vod_area: '日本',
            vod_remarks: 'HD',
            vod_pic: `https://cdn.${parsed.hostname}/${vodId}.jpg`,
            vod_play_from: `${prefix}m3u8`,
            vod_play_url: `HD$https://cdn.${parsed.hostname}/${vodId}/index.m3u8`,
          },
        ],
      });
    }

    return jsonResponse({}, 404);
  };

  try {
    for (const slug of ['nn:5001', 'wj:5002', 'bf:5003', 'lz:5004', 'dy:5005', 'md:5006', 'yz:5007', 'hn:5008']) {
      assert.equal(isMacCmsSlug(slug), true, `Expected ${slug} valid`);
    }

    const nnList = await getMacCmsLatest({ providerKey: 'niuniu', category: 'theaters' });
    assert.equal(nnList.items[0].slug, 'nn:5001');
    assert.equal(nnList.items[0].quality, '4K');
    assert.equal(nnList.items[0].isTheatrical, true);

    const bfList = await getMacCmsLatest({ providerKey: 'bfzy', category: 'latest' });
    assert.equal(bfList.items[0].slug, 'bf:5003');
    assert.equal(bfList.items[0].quality, 'HD');
    assert.equal(bfList.items[0].isTheatrical, false);

    const yzList = await getMacCmsLatest({ providerKey: 'yzzy', category: 'latest' });
    assert.equal(yzList.items[0].slug, 'yz:5007');
    assert.equal(yzList.items[0].quality, 'HD');
    assert.equal(yzList.items[0].isTheatrical, false);

    const wjSearch = await searchMacCmsTitles({ providerKey: 'wujin', q: 'Netflix' });
    assert.deepEqual(
      wjSearch.items.map((item) => item.slug),
      ['wj:5002']
    );
    assert.equal(
      requestedUrls.some((u) => (u.includes('wujin.test') || u.includes('niuniu.test')) && u.includes('wd=')),
      false
    );

    const nnDetail = await getMacCmsTitleBySlug('nn:5001');
    assert.equal(resolveMacCmsEpisodeById(nnDetail.episodes[0].id).maxResolution, '2160p');

    const mdDetail = await getMacCmsTitleBySlug('md:5006');
    assert.equal(mdDetail.sourceLabel, 'MoDu Anime');
    assert.equal(resolveMacCmsEpisodeById(mdDetail.episodes[0].id).manifestUrl, 'https://cdn.modu.test/5006/index.m3u8');

    const aiList = await getAiFilms({ country: 'trung-quoc', page: 1, limit: 10 });
    assert.ok(aiList.items.some((item) => item.slug === 'ai:cn~yzzy~5199'));
    const aiDetail = await getAiFilmTitleBySlug('ai:cn~yzzy~5199');
    assert.equal(resolveAiFilmEpisodeById(aiDetail.episodes[0].id).manifestUrl, 'https://cdn.yzzy.test/5199/index.m3u8');
  } finally {
    clearMacCmsCache();
    clearAiFilmsCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    restoreProviderEnv(savedEnv);
  }
});

test('getPeerTubeInstanceFilms resolves relative thumbnails, filters nsfw, respects mode & 503 guard', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedEnv = snapshotAndClearProviderEnv();

  clearPeerTubeCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  const safeUuid = 'aaaaaaaa-1111-4111-8111-111111111111';
  const nsfwUuid = 'bbbbbbbb-2222-4222-8222-222222222222';
  const capturedUrls = [];

  globalThis.fetch = async (url) => {
    capturedUrls.push(String(url));
    const parsed = new URL(url);
    if (parsed.pathname === '/api/v1/videos') {
      return jsonResponse({
        total: 2,
        data: [
          {
            uuid: safeUuid,
            name: 'Spring Open Movie',
            duration: 480,
            nsfw: false,
            publishedAt: '2025-04-04T00:00:00.000Z',
            thumbnailPath: '/static/thumbnails/spring.jpg',
            previewPath: '/static/previews/spring.jpg',
          },
          {
            uuid: nsfwUuid,
            name: 'Blocked NSFW Entry',
            duration: 300,
            nsfw: true,
            thumbnailPath: '/static/thumbnails/nsfw.jpg',
          },
        ],
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    assert.equal(isPeerTubeInstanceSource('pt_blender'), true);
    assert.equal(isPeerTubeInstanceSource('pt_unknown'), false);

    await assert.rejects(
      () => getPeerTubeInstanceFilms({ sourceKey: 'pt_blender' }),
      (err) => err?.statusCode === 503
    );

    env.peerTubeSearchBaseUrl = 'https://sepiasearch.test';
    const blender = await getPeerTubeInstanceFilms({
      sourceKey: 'pt_blender',
      q: 'spring',
      page: 1,
      limit: 12,
    });
    assert.equal(blender.items.length, 1);
    assert.equal(blender.items[0].slug, `pt:video.blender.org~${safeUuid}`);
    assert.equal(blender.items[0].source, 'pt_blender');
    assert.equal(blender.items[0].sourceLabel, 'Blender Studio');
    assert.equal(
      blender.items[0].posterUrl,
      'https://video.blender.org/static/previews/spring.jpg'
    );
    assert.equal(
      blender.items[0].backdropUrl,
      'https://video.blender.org/static/previews/spring.jpg'
    );

    const blenderUrl = new URL(capturedUrls[0]);
    assert.equal(blenderUrl.hostname, 'video.blender.org');
    assert.equal(blenderUrl.searchParams.get('categoryOneOf'), null);
    assert.equal(blenderUrl.searchParams.get('nsfw'), 'false');
    assert.equal(blenderUrl.searchParams.get('search'), 'spring');

    await getPeerTubeInstanceFilms({ sourceKey: 'pt_fedimovie', page: 1, limit: 12 });
    const fediUrl = new URL(capturedUrls[1]);
    assert.equal(fediUrl.hostname, 'fedimovie.com');
    assert.equal(fediUrl.searchParams.get('categoryOneOf'), '2');

    assert.deepEqual(
      blender.items[0].genres.map((g) => g.slug),
      ['phim-doc-lap', 'hoat-hinh', 'phim-ngan']
    );
    const solar = await getPeerTubeInstanceFilms({ sourceKey: 'pt_solar', page: 1, limit: 12 });
    assert.deepEqual(
      solar.items[0].genres.map((g) => g.slug),
      ['phim-doc-lap', 'vu-tru-khoa-hoc', 'tai-lieu']
    );
  } finally {
    clearPeerTubeCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    restoreProviderEnv(savedEnv);
  }
});

test('getArchiveCollectionFilms queries collection without num_reviews gate and sorts by downloads desc', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedEnv = snapshotAndClearProviderEnv();

  env.archiveBaseUrl = 'https://archive.test';
  clearArchiveCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  let capturedUrl = '';
  globalThis.fetch = async (url) => {
    capturedUrl = String(url);
    return jsonResponse({
      response: {
        numFound: 1,
        docs: [
          {
            identifier: 'Scarlet_Street_1945',
            title: 'Scarlet Street',
            year: '1945',
            description: 'Classic film noir',
          },
        ],
      },
    });
  };

  try {
    assert.equal(isArchiveCollectionSource('ia_noir'), true);
    assert.equal(isArchiveCollectionSource('ia_missing'), false);

    const res = await getArchiveCollectionFilms({ sourceKey: 'ia_noir', q: 'scarlet', page: 1, limit: 10 });
    const parsed = new URL(capturedUrl);
    const qParam = parsed.searchParams.get('q') || '';
    assert.ok(qParam.includes('collection:(Film_Noir)'));
    assert.ok(qParam.includes('NOT subject:adult'));
    assert.equal(qParam.includes('num_reviews:['), false);
    assert.equal(qParam.includes('avg_rating:['), false);
    assert.equal(parsed.searchParams.get('sort[]'), 'downloads desc');
    assert.equal(res.items[0].slug, 'ia:Scarlet_Street_1945');
    assert.equal(res.items[0].source, 'ia_noir');
    assert.equal(res.items[0].sourceLabel, 'Archive Film Noir');
    assert.deepEqual(
      res.items[0].genres.map((g) => g.slug),
      ['hinh-su']
    );

    assert.equal(isArchiveCollectionSource('ia_nasa'), true);
    assert.equal(isArchiveCollectionSource('ia_movies'), true);
    assert.equal(isArchiveCollectionSource('ia_sheep'), true);

    const nasaCol = await getArchiveCollectionFilms({ sourceKey: 'ia_nasa', page: 1, limit: 10 });
    assert.deepEqual(
      nasaCol.items[0].genres.map((g) => g.slug),
      ['vu-tru-khoa-hoc', 'tai-lieu']
    );

    const sheepCol = await getArchiveCollectionFilms({ sourceKey: 'ia_sheep', page: 1, limit: 10 });
    assert.deepEqual(
      sheepCol.items[0].genres.map((g) => g.slug),
      ['phim-ngan', 'phim-doc-lap']
    );
  } finally {
    clearArchiveCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    restoreProviderEnv(savedEnv);
  }
});

test('getDailymotionChannelFilms computes has_more total fallback and tags channel metadata', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedEnv = snapshotAndClearProviderEnv();

  env.dailymotionApiBaseUrl = 'https://dailymotion.test';
  clearDailymotionCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    const page = parsed.searchParams.get('page');
    if (parsed.pathname === '/user/phimle.dailymotion/videos') {
      return jsonResponse({
        has_more: page === '1',
        list: [
          {
            id: 'x9chan1',
            title: 'Channel Movie',
            duration: 4200,
            thumbnail_720_url: 'https://img.dm.test/x9chan1.jpg',
            created_time: 1767225600,
            language: 'vi',
            country: 'VN',
          },
        ],
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    assert.equal(isDailymotionChannelSource('dm_phimle'), true);
    assert.equal(isDailymotionChannelSource('dm_missing'), false);

    const p1 = await getDailymotionChannelFilms({ sourceKey: 'dm_phimle', page: 1, limit: 24 });
    assert.equal(p1.total, 48);
    assert.equal(p1.items[0].slug, 'dm:x9chan1');
    assert.equal(p1.items[0].source, 'dm_phimle');
    assert.equal(p1.items[0].sourceLabel, 'Phim Lẻ Việt · DM');

    const p2 = await getDailymotionChannelFilms({ sourceKey: 'dm_phimle', page: 2, limit: 24 });
    assert.equal(p2.total, 25);
  } finally {
    clearDailymotionCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    restoreProviderEnv(savedEnv);
  }
});

test('maccms.live supports jisu, iqiyi and multi-genre mapMacCmsGenres across type_name & vod_class', async () => {
  const {
    clearMacCmsCache,
    getMacCmsLatest,
    getMacCmsTitleBySlug,
    isMacCmsSlug,
    mapMacCmsGenres,
    resolveMacCmsEpisodeById,
  } = await import('./maccms.live.js');

  assert.deepEqual(
    mapMacCmsGenres('动作片', '灾难,冒险,剧情', 'jisu').map((g) => g.slug),
    ['hanh-dong', 'phieu-luu', 'chinh-kich']
  );
  assert.deepEqual(
    mapMacCmsGenres('未知分类', '', 'iqiyi').map((g) => g.slug),
    ['chinh-kich']
  );

  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedEnv = snapshotAndClearProviderEnv();
  clearMacCmsCache();
  env.jisuBaseUrl = 'https://jisu.test/api.php/provide/vod';
  env.iqiyiBaseUrl = 'https://iqiyi.test/api.php/provide/vod';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'jisu.test') {
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: 9101,
            type_id: 9,
            type_name: '动作片',
            vod_class: '武侠,科幻',
            vod_name: 'JiSu Martial SciFi',
            vod_area: '中国大陆',
            vod_remarks: 'HD',
            vod_pic: 'https://cdn.jisu.test/9101.jpg',
            vod_play_from: 'jsm3u8',
            vod_play_url: 'HD$https://cdn.jisu.test/9101/index.m3u8',
          },
        ],
      });
    }
    if (parsed.hostname === 'iqiyi.test') {
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: 9202,
            type_id: 1,
            type_name: '动漫',
            vod_class: '仙侠,奇幻',
            vod_name: 'iQiYi Fantasy Donghua',
            vod_area: '中国大陆',
            vod_remarks: '完结',
            vod_pic: 'https://cdn.iqiyi.test/9202.jpg',
            vod_play_from: 'iqm3u8',
            vod_play_url: 'HD$https://cdn.iqiyi.test/9202/index.m3u8',
          },
        ],
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    assert.equal(isMacCmsSlug('js:9101'), true);
    assert.equal(isMacCmsSlug('iq:9202'), true);

    const jsList = await getMacCmsLatest({ providerKey: 'jisu', category: 'latest' });
    assert.equal(jsList.items[0].slug, 'js:9101');
    assert.deepEqual(
      jsList.items[0].genres.map((g) => g.slug),
      ['kiem-hiep', 'hanh-dong', 'khoa-hoc-vien-tuong']
    );

    const iqDetail = await getMacCmsTitleBySlug('iq:9202');
    assert.equal(iqDetail.source, 'iqiyi');
    assert.deepEqual(
      iqDetail.genres.map((g) => g.slug),
      ['tien-hiep', 'hoat-hinh', 'gia-tuong']
    );
    assert.equal(resolveMacCmsEpisodeById(iqDetail.episodes[0].id).manifestUrl, 'https://cdn.iqiyi.test/9202/index.m3u8');
  } finally {
    clearMacCmsCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    restoreProviderEnv(savedEnv);
  }
});

test('vsmov.live getVsmovByGenre & searchVsmovTitles and nguonc.live genre/country fixes work cleanly', async () => {
  const { getVsmovByGenre } = await import('./vsmov.live.js');
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedEnv = snapshotAndClearProviderEnv();

  env.vsmovBaseUrl = 'https://vsmov-genre.test/api';
  env.nguoncBaseUrl = 'https://nguonc-genre.test';
  clearVsmovCache();
  clearNguonCCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  let nguoncRequestedPaths = [];
  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'vsmov-genre.test') {
      if (parsed.pathname === '/api/the-loai/hai') {
        return jsonResponse({
          status: true,
          pagination: { totalItems: 2 },
          items: [
            {
              slug: 'comedy-kr',
              name: 'Comedy KR',
              type: 'single',
              category: [{ slug: 'hai', name: 'Hài' }],
              country: [{ slug: 'han-quoc', name: 'Hàn Quốc' }],
            },
            {
              slug: 'comedy-us',
              name: 'Comedy US',
              type: 'single',
              category: [{ slug: 'hai', name: 'Hài' }],
              country: [{ slug: 'my', name: 'Mỹ' }],
            },
          ],
        });
      }
      if (parsed.pathname === '/api/tim-kiem') {
        return jsonResponse({
          status: true,
          pagination: { totalItems: 2 },
          items: [
            {
              slug: 'match-lang-man',
              name: 'Galaxy Romance',
              type: 'single',
              category: [{ slug: 'lang-man', name: 'Lãng Mạn' }],
            },
            {
              slug: 'empty-genre-item',
              name: 'Galaxy Unknown Genre',
              type: 'single',
            },
          ],
        });
      }
      return jsonResponse({}, 404);
    }

    if (parsed.hostname === 'nguonc-genre.test') {
      nguoncRequestedPaths.push(parsed.pathname);
      if (parsed.pathname === '/api/films/the-loai/phim-hai') {
        return jsonResponse({
          status: 'success',
          paginate: { total_items: 2 },
          items: [
            {
              slug: 'nc-comedy-kr',
              name: 'NC Comedy KR',
              category: {
                2: { group: { name: 'Thể loại' }, list: [{ name: 'Phim Hài', slug: 'phim-hai' }] },
                4: { group: { name: 'Quốc gia' }, list: [{ name: 'Hàn Quốc', slug: 'han-quoc' }] },
              },
            },
            {
              slug: 'nc-comedy-us',
              name: 'NC Comedy US',
              category: {
                2: { group: { name: 'Thể loại' }, list: [{ name: 'Phim Hài', slug: 'phim-hai' }] },
                4: { group: { name: 'Quốc gia' }, list: [{ name: 'Mỹ', slug: 'my' }] },
              },
            },
          ],
        });
      }
      if (parsed.pathname === '/api/films/search') {
        return jsonResponse({
          status: 'success',
          paginate: { total_items: 2 },
          items: [
            {
              slug: 'nc-search-comedy',
              name: 'Galaxy Funny',
              category: {
                2: { group: { name: 'Thể loại' }, list: [{ name: 'Phim Hài', slug: 'phim-hai' }] },
              },
            },
            {
              slug: 'nc-search-no-genre',
              name: 'Galaxy Blank',
            },
          ],
        });
      }
    }
    return jsonResponse({}, 404);
  };

  try {
    const vsComedy = await getVsmovByGenre({ genre: 'hai-huoc', page: 1, limit: 12 });
    assert.equal(vsComedy.items.length, 2);

    const vsUnsupported = await getVsmovByGenre({ genre: 'phim-ai', page: 1, limit: 12 });
    assert.deepEqual(vsUnsupported.items, []);

    const vsGenreAndCountry = await searchVsmovTitles({
      genre: 'hai-huoc',
      country: 'us',
      page: 1,
      limit: 12,
    });
    assert.deepEqual(
      vsGenreAndCountry.items.map((i) => i.slug),
      ['vs:comedy-us']
    );

    const vsKeywordAndGenre = await searchVsmovTitles({
      q: 'Galaxy',
      genre: 'tinh-cam',
      page: 1,
      limit: 12,
    });
    assert.deepEqual(
      vsKeywordAndGenre.items.map((i) => i.slug),
      ['vs:match-lang-man']
    );

    const ncUnsupported = await searchNguonCTitles({ genre: 'phim-ai' });
    assert.deepEqual(ncUnsupported.items, []);
    assert.equal(nguoncRequestedPaths.length, 0);

    const ncGenreCountry = await searchNguonCTitles({
      genre: 'hai-huoc',
      country: 'kr',
      page: 1,
      limit: 12,
    });
    assert.deepEqual(
      ncGenreCountry.items.map((i) => i.slug),
      ['nc:nc-comedy-kr']
    );

    const ncKeywordGenre = await searchNguonCTitles({
      q: 'Galaxy',
      genre: 'hai-huoc',
      page: 1,
      limit: 12,
    });
    assert.deepEqual(
      ncKeywordGenre.items.map((i) => i.slug),
      ['nc:nc-search-comedy']
    );
  } finally {
    clearVsmovCache();
    clearNguonCCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    restoreProviderEnv(savedEnv);
  }
});

test('odysee.live, vimeo.live, nasa.live, wikimedia.live, and acfun.live list, filter, detail, and resolve streams', async () => {
  const {
    clearOdyseeCache,
    getOdyseeFilms,
    getOdyseeTitleBySlug,
    isOdyseeSource,
    ODYSEE_SOURCE_KEYS,
    resolveOdyseeEpisodeById,
  } = await import('./odysee.live.js');
  const {
    clearVimeoCache,
    getVimeoFilms,
    getVimeoTitleBySlug,
    isVimeoSource,
    resolveVimeoEpisodeById,
    VIMEO_SOURCE_KEYS,
  } = await import('./vimeo.live.js');
  const {
    clearNasaCache,
    getNasaFilms,
    getNasaTitleBySlug,
    isNasaSource,
    NASA_SOURCE_KEYS,
    resolveNasaEpisodeById,
  } = await import('./nasa.live.js');
  const {
    clearWikimediaCache,
    getWikimediaFilms,
    getWikimediaTitleBySlug,
    isWikimediaSource,
    resolveWikimediaEpisodeById,
    WIKIMEDIA_SOURCE_KEYS,
    WIKIMEDIA_USER_AGENT,
  } = await import('./wikimedia.live.js');
  const {
    ACFUN_SOURCE_KEYS,
    clearAcFunCache,
    getAcFunFilms,
    getAcFunTitleBySlug,
    isAcFunSource,
    resolveAcFunEpisodeById,
  } = await import('./acfun.live.js');

  assert.equal(ODYSEE_SOURCE_KEYS.length, 30);
  assert.equal(VIMEO_SOURCE_KEYS.length, 32);
  assert.equal(NASA_SOURCE_KEYS.length, 6);
  assert.equal(WIKIMEDIA_SOURCE_KEYS.length, 18);
  assert.equal(ACFUN_SOURCE_KEYS.length, 8);
  assert.equal(isOdyseeSource('od_reddirt'), true);
  assert.equal(isVimeoSource('vm_scifi'), true);
  assert.equal(isNasaSource('nasa_webb'), true);
  assert.equal(isWikimediaSource('wm_doc'), true);
  assert.equal(isAcFunSource('ac_anime'), true);

  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedEnv = snapshotAndClearProviderEnv();

  clearOdyseeCache();
  clearVimeoCache();
  clearNasaCache();
  clearWikimediaCache();
  clearAcFunCache();
  clearAiFilmsCache();

  env.odyseeApiBaseUrl = 'https://odysee.test';
  env.vimeoApiBaseUrl = 'https://vimeo.test/api/v2';
  env.nasaApiBaseUrl = 'https://nasa.test';
  env.wikimediaApiBaseUrl = 'https://commons.test/w/api.php';
  env.acfunBaseUrl = 'https://acfun-gen.test';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  const claimId = '1111222233334444555566667777888899990000';
  let capturedWikimediaUa = '';

  globalThis.fetch = async (url, init = {}) => {
    const parsed = new URL(url);

    if (parsed.hostname === 'odysee.test') {
      const m = parsed.searchParams.get('m');
      if (m === 'claim_search') {
        const body = JSON.parse(init.body);
        if (Array.isArray(body.params?.claim_ids)) {
          return jsonResponse({
            result: {
              items: [
                {
                  claim_id: claimId,
                  name: 'Red-Dirt-Classic',
                  signing_channel: { value: { title: 'Red Dirt Movies' } },
                  value: {
                    title: 'Red Dirt Classic',
                    description: 'Public domain western',
                    video: { duration: 4800, height: 1080 },
                    thumbnail: { url: 'https://cdn.odysee.test/reddirt.jpg' },
                    release_time: 1700000000,
                    languages: ['en'],
                  },
                },
              ],
            },
          });
        }
        assert.ok(Array.isArray(body.params?.not_tags));
        return jsonResponse({
          result: {
            total_items: 2,
            items: [
              {
                claim_id: claimId,
                name: 'Red-Dirt-Classic',
                value: {
                  title: 'Red Dirt Classic',
                  video: { duration: 4800, height: 1080 },
                  thumbnail: { url: 'https://cdn.odysee.test/reddirt.jpg' },
                },
              },
              {
                claim_id: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1',
                name: 'No-Https-Thumb',
                value: {
                  title: 'Insecure Thumb',
                  thumbnail: { url: 'http://insecure.test/thumb.jpg' },
                },
              },
            ],
          },
        });
      }
      if (m === 'get') {
        return jsonResponse({
          result: { streaming_url: 'https://cdn.odysee.test/stream/reddirt.mp4' },
        });
      }
    }

    if (parsed.hostname === 'cdn.odysee.test' && parsed.pathname === '/stream/reddirt.mp4') {
      return new Response(new Uint8Array([0]), { status: 206 });
    }

    if (parsed.hostname === 'vimeo.test') {
      if (parsed.pathname === '/api/v2/channel/scifi/videos.json') {
        return jsonResponse([
          {
            id: 987654321,
            title: 'Orbital Short',
            description: 'Sci-fi festival selection',
            duration: 900,
            height: 1080,
            upload_date: '2025-08-10 12:00:00',
            thumbnail_large: 'https://i.vimeocdn.test/987654321.jpg',
            embed_privacy: 'anywhere',
            user_name: 'Indie Studio',
          },
          {
            id: 111222333,
            title: 'Private Embed Blocked',
            duration: 400,
            thumbnail_large: 'https://i.vimeocdn.test/private.jpg',
            embed_privacy: 'nowhere',
          },
        ]);
      }
      if (parsed.pathname === '/api/v2/channel/staffpicks/videos.json') {
        return jsonResponse({ error: 'non-array response handled safely' });
      }
      if (parsed.pathname === '/api/v2/video/987654321.json') {
        return jsonResponse([
          {
            id: 987654321,
            title: 'Orbital Short',
            description: 'Sci-fi festival selection',
            duration: 900,
            height: 1080,
            upload_date: '2025-08-10 12:00:00',
            thumbnail_large: 'https://i.vimeocdn.test/987654321.jpg',
            embed_privacy: 'anywhere',
            user_name: 'Indie Studio',
          },
        ]);
      }
    }

    if (parsed.hostname === 'nasa.test') {
      if (parsed.pathname === '/search') {
        return jsonResponse({
          collection: {
            metadata: { total_hits: 1 },
            items: [
              {
                href: 'http://images-assets.nasa.gov/video/NHQ_2025_Moon/collection.json',
                data: [
                  {
                    nasa_id: 'NHQ_2025_Moon',
                    title: 'Artemis Moon Flight',
                    description: 'NASA space mission video',
                    date_created: '2025-04-01T00:00:00Z',
                    center: 'GSFC',
                  },
                ],
                links: [
                  {
                    rel: 'preview',
                    href: 'http://images-assets.nasa.gov/video/NHQ_2025_Moon/thumb with spaces.jpg',
                  },
                ],
              },
            ],
          },
        });
      }
    }

    if (parsed.hostname === 'images-assets.nasa.gov' && parsed.pathname === '/video/NHQ_2025_Moon/collection.json') {
      return jsonResponse([
        'http://images-assets.nasa.gov/video/NHQ_2025_Moon/NHQ 2025~small.mp4',
        'http://images-assets.nasa.gov/video/NHQ_2025_Moon/NHQ 2025~orig.mp4',
        'http://images-assets.nasa.gov/video/NHQ_2025_Moon/NHQ 2025~large.mp4',
      ]);
    }

    if (parsed.hostname === 'commons.test' && parsed.pathname === '/w/api.php') {
      capturedWikimediaUa = init.headers?.['user-agent'] || '';
      if (parsed.searchParams.get('pageids') === '445566') {
        return jsonResponse({
          query: {
            pages: {
              445566: {
                pageid: 445566,
                title: 'File:Gertie_the_Dinosaur_(1914).webm',
                videoinfo: [
                  {
                    url: 'https://upload.commons.test/gertie.webm',
                    thumburl: 'https://upload.commons.test/gertie.jpg',
                    mime: 'video/webm',
                    duration: 720,
                    height: 720,
                    extmetadata: {
                      ImageDescription: { value: '<p>Classic animation</p>' },
                      DateTimeOriginal: { value: '1914' },
                      Artist: { value: 'Winsor McCay' },
                    },
                  },
                ],
              },
            },
          },
        });
      }
      assert.equal(parsed.searchParams.get('gcmlimit'), '50');
      return jsonResponse({
        query: {
          pages: {
            445566: {
              pageid: 445566,
              title: 'File:Gertie_the_Dinosaur_(1914).webm',
              videoinfo: [
                {
                  url: 'https://upload.commons.test/gertie.webm',
                  thumburl: 'https://upload.commons.test/gertie.jpg',
                  mime: 'video/webm',
                  duration: 720,
                  height: 720,
                  extmetadata: { DateTimeOriginal: { value: '1914' } },
                },
              ],
            },
            445567: {
              pageid: 445567,
              title: 'File:Invalid_Ogv.ogv',
              videoinfo: [
                {
                  url: 'https://upload.commons.test/bad.ogv',
                  thumburl: 'https://upload.commons.test/bad.jpg',
                  mime: 'video/ogg',
                },
              ],
            },
          },
        },
      });
    }

    if (parsed.hostname === 'acfun-gen.test') {
      if (parsed.pathname === '/rest/pc-direct/search/video') {
        return jsonResponse({
          totalNum: 2,
          videoList: [
            {
              contentId: 77889900,
              title: 'AcFun Anime Short',
              playDuration: '12:30',
              ctime: 1767225600000,
              decr: 'Short anime film',
              coverUrl: 'https://cdn.acfun.test/77889900.png',
              userName: 'AcFun Studio',
            },
            {
              contentId: 77889901,
              title: '软件安装教程',
              playDuration: '05:00',
              coverUrl: 'https://cdn.acfun.test/skip.png',
            },
          ],
        });
      }
      if (parsed.pathname === '/v/ac77889900') {
        const videoInfo = {
          title: 'AcFun Anime Short',
          description: 'Short anime film',
          coverUrl: 'https://cdn.acfun.test/77889900.png',
          createTimeMillis: 1767225600000,
          user: { name: 'AcFun Studio' },
          currentVideoInfo: {
            durationMillis: 750000,
            ksPlayJson: JSON.stringify({
              adaptationSet: [
                {
                  representation: [
                    { qualityLabel: '1080P', url: 'https://video.acfun.test/77889900_1080.m3u8' },
                  ],
                },
              ],
            }),
          },
        };
        return new Response(
          `<html><script>window.videoInfo = ${JSON.stringify(videoInfo)};</script></html>`,
          { status: 200, headers: { 'content-type': 'text/html' } }
        );
      }
    }

    return jsonResponse({}, 404);
  };

  try {
    const { optimizeOdyseeThumbnailUrl } = await import('./provider-utils.js');
    assert.equal(
      optimizeOdyseeThumbnailUrl('https://thumbs.odycdn.com/abc.webp'),
      'https://thumbnails.odycdn.com/optimize/s:1280:0/quality:85/plain/https://thumbs.odycdn.com/abc.webp'
    );
    assert.equal(
      optimizeOdyseeThumbnailUrl('https://cdn.example.test/poster.jpg'),
      'https://cdn.example.test/poster.jpg'
    );

    const odList = await getOdyseeFilms({ sourceKey: 'od_reddirt', q: 'Red' });
    assert.equal(odList.items.length, 1);
    assert.equal(odList.items[0].slug, `od:${claimId}`);
    const odDetail = await getOdyseeTitleBySlug(`od:${claimId}`);
    assert.equal(odDetail.episodes[0].availableServers[0], 'Odysee MP4');
    assert.equal(odDetail.episodes[0].availableServers[1], 'Odysee Embed');
    assert.equal(resolveOdyseeEpisodeById(odDetail.episodes[0].id).streamType, 'mp4');

    const vmList = await getVimeoFilms({ sourceKey: 'vm_scifi', q: 'Orbital' });
    assert.deepEqual(vmList.items.map((i) => i.slug), ['vm:987654321']);
    const vmNonArray = await getVimeoFilms({ sourceKey: 'vimeo' });
    assert.deepEqual(vmNonArray.items, []);
    const vmDetail = await getVimeoTitleBySlug('vm:987654321');
    const vmEp = resolveVimeoEpisodeById(vmDetail.episodes[0].id);
    assert.equal(vmEp.streamType, 'embed');
    assert.equal(vmEp.manifestUrl, 'https://player.vimeo.com/video/987654321');

    const nsList = await getNasaFilms({ sourceKey: 'nasa_webb' });
    assert.equal(nsList.items[0].slug, 'ns:NHQ_2025_Moon');
    assert.equal(
      nsList.items[0].posterUrl,
      'https://images-assets.nasa.gov/video/NHQ_2025_Moon/thumb%20with%20spaces.jpg'
    );
    const nsDetail = await getNasaTitleBySlug('ns:NHQ_2025_Moon');
    const nsEp = resolveNasaEpisodeById(nsDetail.episodes[0].id);
    assert.equal(nsEp.streamType, 'mp4');
    assert.equal(
      nsEp.manifestUrl,
      'https://images-assets.nasa.gov/video/NHQ_2025_Moon/NHQ%202025~large.mp4'
    );

    const wmList = await getWikimediaFilms({ sourceKey: 'wikimedia', q: 'Gertie' });
    assert.equal(capturedWikimediaUa, WIKIMEDIA_USER_AGENT);
    assert.deepEqual(wmList.items.map((i) => i.slug), ['wm:445566']);
    assert.equal(wmList.items[0].title, 'Gertie the Dinosaur (1914)');
    const wmDetail = await getWikimediaTitleBySlug('wm:445566');
    const wmEp = resolveWikimediaEpisodeById(wmDetail.episodes[0].id);
    assert.equal(wmEp.streamType, 'mp4');
    assert.equal(wmEp.headers['user-agent'], WIKIMEDIA_USER_AGENT);

    const acList = await getAcFunFilms({ sourceKey: 'ac_anime' });
    assert.deepEqual(acList.items.map((i) => i.slug), ['ac:77889900']);
    const acDetail = await getAcFunTitleBySlug('ac:77889900');
    assert.equal(acDetail.source, 'acfun');
    const acEp = resolveAcFunEpisodeById(acDetail.episodes[0].id);
    assert.equal(acEp.streamType, 'hls');
    assert.equal(acEp.manifestUrl, 'https://video.acfun.test/77889900_1080.m3u8');
  } finally {
    clearOdyseeCache();
    clearVimeoCache();
    clearNasaCache();
    clearWikimediaCache();
    clearAcFunCache();
    clearAiFilmsCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    restoreProviderEnv(savedEnv);
  }
});

test('bilibili.live, changzhang/jiji/zy360, dailymotion CN channels, acfun CN feeds, and ia_kungfu list, filter & resolve streams', async () => {
  const {
    BILIBILI_REFERER,
    BILIBILI_SOURCE_KEYS,
    BILIBILI_USER_AGENT,
    clearBilibiliCache,
    getBilibiliFilms,
    getBilibiliTitleBySlug,
    isBilibiliSource,
    resolveBilibiliEpisodeById,
  } = await import('./bilibili.live.js');
  const {
    clearMacCmsCache,
    getMacCmsLatest,
    getMacCmsTitleBySlug,
    isMacCmsSlug,
    resolveMacCmsEpisodeById,
    searchMacCmsTitles,
  } = await import('./maccms.live.js');
  const { DAILYMOTION_CHANNEL_SOURCE_KEYS } = await import('./dailymotion.live.js');
  const { ACFUN_SOURCE_KEYS } = await import('./acfun.live.js');
  const { ARCHIVE_COLLECTION_SOURCE_KEYS } = await import('./internet-archive.live.js');

  assert.equal(BILIBILI_SOURCE_KEYS.length, 35);
  assert.equal(DAILYMOTION_CHANNEL_SOURCE_KEYS.length, 93);
  assert.equal(ACFUN_SOURCE_KEYS.length, 8);
  assert.equal(ARCHIVE_COLLECTION_SOURCE_KEYS.length, 52);
  assert.equal(isBilibiliSource('bilibili'), true);
  assert.equal(isBilibiliSource('bili_donghua_fantasy'), true);
  assert.equal(isBilibiliSource('bili_missing'), false);

  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedEnv = snapshotAndClearProviderEnv();

  clearBilibiliCache();
  clearMacCmsCache();
  clearDailymotionCache();
  clearArchiveCache();

  env.bilibiliApiBaseUrl = 'https://bili.test';
  env.changzhangBaseUrl = 'https://changzhang.test/api.php/provide/vod';
  env.jijiBaseUrl = 'https://jiji.test/api.php/provide/vod';
  env.zy360BaseUrl = 'https://zy360.test/api.php/provide/vod';
  env.dailymotionApiBaseUrl = 'https://dailymotion.test';
  env.archiveBaseUrl = 'https://archive.test';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  let capturedPlayCookie = '';
  let capturedArchiveQ = '';

  globalThis.fetch = async (url, init = {}) => {
    const parsed = new URL(url);

    if (parsed.hostname === 'bili.test') {
      if (parsed.pathname === '/x/frontend/finger/spi') {
        return jsonResponse({ code: 0, data: { b_3: 'b3-test', b_4: 'b4-test' } });
      }
      if (parsed.pathname === '/pgc/season/index/result') {
        const st = parsed.searchParams.get('season_type');
        if (st === '2') {
          return jsonResponse({
            code: 0,
            data: {
              total: 2,
              list: [
                {
                  season_id: 68594,
                  title: 'Cinema Only Promo',
                  cover: 'http://i0.hdslb.com/bfs/bangumi/promo.png',
                  is_finish: 0,
                  index_show: '2025年1月29日上映',
                  first_ep: { ep_id: 1365752 },
                },
                {
                  season_id: 32486,
                  title: 'Heroic Sons and Daughters',
                  cover: 'http://i0.hdslb.com/bfs/bangumi/hero.jpg',
                  is_finish: 1,
                  index_show: '1964年1月1日上映',
                  first_ep: { ep_id: 313037 },
                },
              ],
            },
          });
        }
        return jsonResponse({
          code: 0,
          data: {
            total: 1,
            list: [
              {
                season_id: 34357,
                title: 'Wonder Museum S1',
                cover: '//i0.hdslb.com/bfs/bangumi/museum.png',
                is_finish: 1,
                index_show: '全80集',
                score: 9.4,
                first_ep: { ep_id: 336801 },
              },
            ],
          },
        });
      }
      if (parsed.pathname === '/x/web-interface/search/type') {
        return jsonResponse({
          code: 0,
          data: {
            numResults: 1,
            result: [
              {
                bvid: 'BV1GZUczAEQ4',
                title: '<em class="keyword">微电影</em> 晴雪',
                duration: '17:07',
                pic: '//i2.hdslb.com/bfs/archive/qingxue.jpg',
                pubdate: 1767225600,
              },
            ],
          },
        });
      }
      if (parsed.pathname === '/pgc/view/web/season') {
        return jsonResponse({
          code: 0,
          result: {
            season_id: 34357,
            type: 5,
            title: 'Wonder Museum S1',
            cover: 'http://i0.hdslb.com/bfs/bangumi/museum.png',
            evaluate: 'Chinese mystery anthology',
            publish: { is_finish: 1, pub_time: '2020-08-13 00:00:00' },
            styles: ['悬疑', '都市'],
            episodes: [
              { id: 336801, cid: 223344, bvid: 'BV1ep01abcde', title: '1', duration: 900000, badge_type: 0 },
              { id: 336802, cid: 223345, bvid: 'BV1ep02abcde', title: '2', duration: 920000, badge_type: 0 },
              { id: 336803, cid: 223346, bvid: 'BV1vip03abcd', title: 'VIP Preview', badge: '预告', badge_type: 1 },
            ],
          },
        });
      }
      if (parsed.pathname === '/pgc/player/web/playurl') {
        capturedPlayCookie = init.headers?.cookie || '';
        return jsonResponse({
          code: 0,
          result: {
            durl: [{ url: 'http://upos-sz-mirror.bilivideo.test/upgcxcode/ep1.mp4' }],
          },
        });
      }
      if (parsed.pathname === '/x/web-interface/view') {
        return jsonResponse({
          code: 0,
          data: {
            bvid: 'BV1GZUczAEQ4',
            cid: 998877,
            title: 'Microfilm QingXue',
            pic: '//i2.hdslb.com/bfs/archive/qingxue.jpg',
            duration: 1027,
            pages: [{ cid: 998877, page: 1, part: 'Part 1', duration: 1027 }],
          },
        });
      }
      if (parsed.pathname === '/x/player/playurl') {
        return jsonResponse({
          code: 0,
          data: {
            durl: [{ url: 'https://upos-sz-mirror.bilivideo.test/ugc/qingxue.mp4' }],
          },
        });
      }
    }

    if (
      parsed.hostname === 'changzhang.test' ||
      parsed.hostname === 'jiji.test' ||
      parsed.hostname === 'zy360.test'
    ) {
      const prefix =
        parsed.hostname === 'changzhang.test'
          ? 'cz'
          : parsed.hostname === 'jiji.test'
            ? 'jj'
            : 'q3';
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: 5001,
            type_id: 201,
            type_name: '国产剧',
            vod_class: '古装,武侠',
            vod_name: `${prefix} CN Drama`,
            vod_area: '中国大陆',
            vod_remarks: 'HD',
            vod_pic: `https://cdn.${parsed.hostname}/5001.jpg`,
            vod_play_from: `${prefix}m3u8`,
            vod_play_url: `第1集$https://cdn.${parsed.hostname}/5001/index.m3u8`,
          },
        ],
      });
    }

    if (parsed.hostname === 'dailymotion.test') {
      return jsonResponse({
        has_more: false,
        list: [
          {
            id: 'x9cn001',
            title: 'Hong Kong Action Classic',
            duration: 5400,
            thumbnail_720_url: 'https://img.dm.test/x9cn001.jpg',
            created_time: 1767225600,
          },
        ],
      });
    }

    if (parsed.hostname === 'archive.test' && parsed.pathname === '/advancedsearch.php') {
      capturedArchiveQ = parsed.searchParams.get('q') || '';
      return jsonResponse({
        response: {
          numFound: 1,
          docs: [{ identifier: 'Shaolin_Kung_Fu_1979', title: 'Shaolin Kung Fu', year: '1979' }],
        },
      });
    }

    return jsonResponse({}, 404);
  };

  try {
    const biliMovies = await getBilibiliFilms({ sourceKey: 'bili_movie' });
    assert.deepEqual(
      biliMovies.items.map((i) => i.slug),
      ['bl:ss~32486']
    );
    assert.equal(biliMovies.items[0].posterUrl, 'https://i0.hdslb.com/bfs/bangumi/hero.jpg');
    assert.equal(biliMovies.items[0].countryCode, 'trung-quoc');

    const biliDramaDetail = await getBilibiliTitleBySlug('bl:ss~34357');
    assert.equal(biliDramaDetail.type, 'series');
    assert.equal(biliDramaDetail.episodes.length, 2);
    const lazyEp = resolveBilibiliEpisodeById(biliDramaDetail.episodes[0].id);
    const resolvedStream = await lazyEp.resolveLiveStream();
    assert.equal(capturedPlayCookie, 'buvid3=b3-test; buvid4=b4-test');
    assert.equal(resolvedStream.streamType, 'mp4');
    assert.equal(
      resolvedStream.manifestUrl,
      'https://upos-sz-mirror.bilivideo.test/upgcxcode/ep1.mp4'
    );
    assert.equal(resolvedStream.headers.referer, BILIBILI_REFERER);
    assert.equal(resolvedStream.headers['user-agent'], BILIBILI_USER_AGENT);

    const biliUgc = await getBilibiliFilms({ sourceKey: 'bili_shortdrama' });
    assert.equal(biliUgc.items[0].slug, 'bl:bv~BV1GZUczAEQ4');
    assert.equal(biliUgc.items[0].title, '微电影 晴雪');
    const biliUgcDetail = await getBilibiliTitleBySlug('bl:bv~BV1GZUczAEQ4');
    const ugcResolved = await resolveBilibiliEpisodeById(biliUgcDetail.episodes[0].id).resolveLiveStream();
    assert.equal(ugcResolved.manifestUrl, 'https://upos-sz-mirror.bilivideo.test/ugc/qingxue.mp4');

    assert.equal(isMacCmsSlug('cz:5001'), true);
    assert.equal(isMacCmsSlug('jj:5001'), true);
    assert.equal(isMacCmsSlug('q3:5001'), true);
    const czList = await getMacCmsLatest({ providerKey: 'changzhang', category: 'china' });
    assert.equal(czList.items[0].slug, 'cz:5001');
    const jjSearch = await searchMacCmsTitles({ providerKey: 'jiji', q: 'Drama' });
    assert.equal(jjSearch.items[0].slug, 'jj:5001');
    const q3Detail = await getMacCmsTitleBySlug('q3:5001');
    assert.equal(
      resolveMacCmsEpisodeById(q3Detail.episodes[0].id).manifestUrl,
      'https://cdn.zy360.test/5001/index.m3u8'
    );

    const dmHk = await getDailymotionChannelFilms({ sourceKey: 'dm_hk_popcorn' });
    assert.equal(dmHk.items[0].countryCode, 'hong-kong');
    assert.equal(dmHk.items[0].countryName, 'Hồng Kông');
    assert.deepEqual(
      dmHk.items[0].genres.map((g) => g.slug),
      ['hai-huoc', 'hanh-dong', 'kinh-dien']
    );

    const iaKungFu = await getArchiveCollectionFilms({ sourceKey: 'ia_kungfu' });
    assert.ok(capturedArchiveQ.includes('Kung Fu'));
    assert.equal(iaKungFu.items[0].countryCode, 'hong-kong');
    assert.deepEqual(
      iaKungFu.items[0].genres.map((g) => g.slug),
      ['vo-thuat', 'hanh-dong', 'kinh-dien']
    );
  } finally {
    clearBilibiliCache();
    clearMacCmsCache();
    clearDailymotionCache();
    clearArchiveCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    restoreProviderEnv(savedEnv);
  }
});

test('k20-anime.live, youtube.live, juliang/ddzy/qlys, bilibili JP anime, and expanded ecosystem counts work cleanly', async () => {
  const { HttpError } = await import('../../common/errors.js');
  const {
    clearK20Cache,
    getK20Films,
    getK20TitleBySlug,
    isK20Source,
    K20_SOURCE_KEYS,
    K20_USER_AGENT,
    resolveK20EpisodeById,
  } = await import('./k20-anime.live.js');
  const {
    clearYouTubeCache,
    getYouTubeFilms,
    getYouTubeTitleBySlug,
    isYouTubeSource,
    resolveYouTubeEpisodeById,
    YOUTUBE_SOURCE_KEYS,
  } = await import('./youtube.live.js');
  const {
    clearBilibiliCache,
    getBilibiliFilms,
    getBilibiliTitleBySlug,
    BILIBILI_SOURCE_KEYS,
  } = await import('./bilibili.live.js');
  const {
    clearMacCmsCache,
    getMacCmsLatest,
    getMacCmsTitleBySlug,
    isMacCmsSlug,
    MACCMS_PROVIDER_KEYS,
    resolveMacCmsEpisodeById,
  } = await import('./maccms.live.js');
  const { DAILYMOTION_CHANNEL_SOURCE_KEYS } = await import('./dailymotion.live.js');
  const { ARCHIVE_COLLECTION_SOURCE_KEYS } = await import('./internet-archive.live.js');
  const {
    clearPeerTubeCache,
    getPeerTubeInstanceFilms,
    PEERTUBE_INSTANCE_SOURCE_KEYS,
  } = await import('./peertube.live.js');
  const { VIMEO_SOURCE_KEYS } = await import('./vimeo.live.js');
  const { ODYSEE_SOURCE_KEYS } = await import('./odysee.live.js');
  const { WIKIMEDIA_SOURCE_KEYS } = await import('./wikimedia.live.js');

  assert.equal(K20_SOURCE_KEYS.length, 5);
  assert.equal(YOUTUBE_SOURCE_KEYS.length, 21);
  assert.equal(PEERTUBE_INSTANCE_SOURCE_KEYS.length, 55);
  assert.equal(MACCMS_PROVIDER_KEYS.length, 41);
  assert.equal(BILIBILI_SOURCE_KEYS.length, 35);
  assert.equal(DAILYMOTION_CHANNEL_SOURCE_KEYS.length, 93);
  assert.equal(ARCHIVE_COLLECTION_SOURCE_KEYS.length, 52);
  assert.equal(VIMEO_SOURCE_KEYS.length, 32);
  assert.equal(ODYSEE_SOURCE_KEYS.length, 30);
  assert.equal(WIKIMEDIA_SOURCE_KEYS.length, 18);
  assert.equal(isK20Source('k20_anime'), true);
  assert.equal(isK20Source('k20_missing'), false);
  assert.equal(isYouTubeSource('yt_muse_vn'), true);
  assert.equal(isYouTubeSource('yt_missing'), false);

  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedEnv = snapshotAndClearProviderEnv();

  clearK20Cache();
  clearYouTubeCache();
  clearBilibiliCache();
  clearMacCmsCache();
  clearPeerTubeCache();

  env.k20AnimeBaseUrl = 'https://k20.test';
  env.youtubeFeedBaseUrl = 'https://yt-feed.test/feeds/videos.xml';
  env.juliangBaseUrl = 'https://juliang.test/api/provide/vod';
  env.ddzyBaseUrl = 'https://ddzy.test/api.php/provide/vod';
  env.qlysBaseUrl = 'https://qlys.test/api.php/provide/vod';
  env.bilibiliApiBaseUrl = 'https://bili-jp.test';
  env.peerTubeSearchBaseUrl = 'https://sepiasearch.test';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  let capturedK20Ua = '';

  globalThis.fetch = async (url, init = {}) => {
    const parsed = new URL(String(url));

    if (parsed.hostname === 'k20.test') {
      capturedK20Ua = init.headers?.['user-agent'] || init.headers?.['User-Agent'] || '';
      if (parsed.pathname === '/catalog/series/animevietsub-latest.json') {
        return jsonResponse({
          metas: [
            {
              id: 'animevietsub:psyren-a6115',
              type: 'series',
              name: 'Psyren',
              poster: 'https://img.k20.test/psyren.jpg',
              releaseInfo: '2026',
              genres: ['Action', 'Sci-Fi'],
              description: 'Anime sci-fi action',
            },
            {
              id: 'animevietsub:empty-stream-a6116',
              type: 'series',
              name: 'Empty Stream Show',
              poster: 'https://img.k20.test/empty.jpg',
              releaseInfo: '2026',
              genres: ['Fantasy'],
            },
          ],
        });
      }
      if (parsed.pathname === '/meta/series/animevietsub%3Apsyren-a6115.json') {
        return jsonResponse({
          meta: {
            id: 'animevietsub:psyren-a6115',
            type: 'series',
            name: 'Psyren',
            poster: 'https://img.k20.test/psyren.jpg',
            releaseInfo: '2026',
            genres: ['Action'],
            videos: [
              { id: 'animevietsub:psyren-a6115:tap-01', title: 'Tập 1', episode: 1, season: 1 },
            ],
          },
        });
      }
      if (parsed.pathname === '/meta/series/animevietsub%3Aempty-stream-a6116.json') {
        return jsonResponse({
          meta: {
            id: 'animevietsub:empty-stream-a6116',
            type: 'series',
            name: 'Empty Stream Show',
            poster: 'https://img.k20.test/empty.jpg',
            videos: [
              { id: 'animevietsub:empty-stream-a6116:tap-01', title: 'Tập 1', episode: 1 },
            ],
          },
        });
      }
      if (parsed.pathname === '/stream/series/animevietsub%3Apsyren-a6115%3Atap-01.json') {
        return jsonResponse({ streams: [] });
      }
      if (parsed.pathname === '/stream/series/animevietsub%3Apsyren-a6115.json') {
        return jsonResponse({
          streams: [{ name: 'HD', url: 'https://cdn.k20.test/psyren/index.m3u8' }],
        });
      }
      if (parsed.pathname.startsWith('/stream/')) {
        return jsonResponse({ streams: [] });
      }
    }

    if (parsed.hostname === 'yt-feed.test') {
      const channelId = parsed.searchParams.get('channel_id') || '';
      if (channelId === 'UC7HSkveUtUDfvHoqzAk4Qmg') {
        const fallbackXml = `<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns:media="http://search.yahoo.com/mrss/">
  <entry>
    <yt:videoId>noHq720Vid1</yt:videoId>
    <title>Fallback SD Thumb</title>
    <published>2026-12-15T17:30:35+00:00</published>
  </entry>
  <entry>
    <yt:videoId>noSdEither2</yt:videoId>
    <title>Fallback HQ Default Thumb</title>
    <published>2026-12-15T16:30:35+00:00</published>
  </entry>
</feed>`;
        return new Response(fallbackXml, {
          status: 200,
          headers: { 'content-type': 'application/atom+xml' },
        });
      }
      const xml = `<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns:media="http://search.yahoo.com/mrss/">
  <entry>
    <yt:videoId>WhC2qGNqYsg</yt:videoId>
    <title>Tập 26 &amp; Đặc Biệt &#39;Shangri-La&#39;</title>
    <published>2026-12-15T17:30:35+00:00</published>
    <media:group>
      <media:thumbnail url="https://i4.ytimg.com/vi/WhC2qGNqYsg/hqdefault.jpg"/>
      <media:description>Anime Vietsub bản quyền &amp; HD</media:description>
    </media:group>
  </entry>
</feed>`;
      return new Response(xml, {
        status: 200,
        headers: { 'content-type': 'application/atom+xml' },
      });
    }

    if (parsed.hostname === 'i.ytimg.com') {
      if (parsed.pathname === '/vi/noHq720Vid1/hq720.jpg') {
        return new Response(null, { status: 404 });
      }
      if (parsed.pathname === '/vi/noHq720Vid1/sddefault.jpg') {
        return new Response(null, { status: 200 });
      }
      if (parsed.pathname === '/vi/noSdEither2/hq720.jpg' || parsed.pathname === '/vi/noSdEither2/sddefault.jpg') {
        return new Response(null, { status: 404 });
      }
      return new Response(null, { status: 200 });
    }

    if (parsed.hostname === 'www.youtube.com' && parsed.pathname === '/oembed') {
      return jsonResponse({
        title: 'Cold OEmbed Movie',
        author_name: 'Muse Việt Nam',
      });
    }

    if (parsed.hostname === 'juliang.test') {
      const requestedIds = parsed.searchParams.get('ids');
      const cleanItemJson = `{"vod_id":631334224166650095,"type_id":21,"type_name":"4K电影","vod_name":"jl Clean Feature","vod_area":"中国大陆","vod_remarks":"HD","vod_pic":"https://cdn.juliang.test/snowflake.jpg","vod_play_from":"jlm3u8$$$jlplayer","vod_play_url":"HD$https://jimaoys88.com/public/playback/snowflake/smart.m3u8$$$HD$https://jimaoys97.com/s/snowflake"}`;
      const blockedShardJson = `{"vod_id":631334224166650096,"type_id":192,"type_name":"4K电影","vod_name":"jl Blocked Shard 4K","vod_area":"中国大陆","vod_remarks":"HD","vod_pic":"https://cdn.juliang.test/96.jpg","vod_play_from":"jlm3u8$$$jlplayer","vod_play_url":"HD$https://jimaoys96.com/public/playback/blocked96/smart.m3u8$$$HD$https://jimaoys97.com/s/blocked96"}`;
      if (requestedIds) {
        const matched =
          requestedIds === '631334224166650095'
            ? [cleanItemJson]
            : requestedIds === '631334224166650096'
              ? [blockedShardJson]
              : [];
        return new Response(`{"total":${matched.length},"list":[${matched.join(',')}]}`, {
          status: 200,
          headers: { 'content-type': 'application/json' },
        });
      }
      const snowflakePayload = `{"total":2,"list":[{"vod_id":8001,"type_id":191,"type_name":"写真热舞","vod_name":"Blocked Adult Dance","vod_pic":"https://cdn.juliang.test/8001.jpg","vod_play_from":"m3u8","vod_play_url":"HD$https://cdn.juliang.test/8001/index.m3u8"},${cleanItemJson}]}`;
      return new Response(snowflakePayload, {
        status: 200,
        headers: { 'content-type': 'application/json' },
      });
    }

    if (parsed.hostname === 'tv.filmfreedom.net' && parsed.pathname === '/api/v1/videos') {
      return jsonResponse({
        total: 1,
        data: [
          {
            uuid: '62db14e1-da3e-4f4f-816f-c57673303d25',
            name: 'Federated Indie Film',
            duration: 900,
            nsfw: false,
            account: { host: 'peertube.touhoppai.moe' },
            thumbnailPath: '/lazy-static/thumbnails/fed-thumb.jpg',
            previewPath: '/lazy-static/previews/fed-prev.jpg',
          },
        ],
      });
    }

    if (
      parsed.hostname === 'ddzy.test' ||
      parsed.hostname === 'qlys.test'
    ) {
      const prefix = parsed.hostname === 'ddzy.test' ? 'dd' : 'ql';
      return jsonResponse({
        total: 2,
        list: [
          {
            vod_id: 8001,
            type_id: 191,
            type_name: '写真热舞',
            vod_name: 'Blocked Adult Dance',
            vod_pic: `https://cdn.${parsed.hostname}/8001.jpg`,
            vod_play_from: 'm3u8',
            vod_play_url: `HD$https://cdn.${parsed.hostname}/8001/index.m3u8`,
          },
          {
            vod_id: 8002,
            type_id: 21,
            type_name: '4K电影',
            vod_name: `${prefix} Clean Feature`,
            vod_area: '中国大陆',
            vod_remarks: 'HD',
            vod_pic: `https://cdn.${parsed.hostname}/8002.jpg`,
            vod_play_from: 'm3u8',
            vod_play_url: `HD$https://cdn.${parsed.hostname}/8002/index.m3u8`,
          },
        ],
      });
    }

    if (parsed.hostname === 'bili-jp.test') {
      if (parsed.pathname === '/x/frontend/finger/spi') {
        return jsonResponse({ code: 0, data: { b_3: 'b3-jp', b_4: 'b4-jp' } });
      }
      if (parsed.pathname === '/pgc/season/index/result') {
        return jsonResponse({
          code: 0,
          data: {
            total: 1,
            list: [
              {
                season_id: 877,
                title: 'Hunter x Hunter',
                cover: 'https://i0.hdslb.com/bfs/bangumi/hxh.jpg',
                is_finish: 1,
                index_show: '全148话',
                first_ep: { ep_id: 12001 },
              },
            ],
          },
        });
      }
      if (parsed.pathname === '/pgc/view/web/season') {
        return jsonResponse({
          code: 0,
          result: {
            season_id: 877,
            type: 1,
            title: 'Hunter x Hunter',
            cover: 'https://i0.hdslb.com/bfs/bangumi/hxh.jpg',
            areas: [{ id: 2, name: '日本' }],
            publish: { is_finish: 1, pub_time: '2011-10-02 00:00:00' },
            styles: ['热血', '奇幻'],
            episodes: [{ id: 12001, cid: 55001, bvid: 'BV1hxh00001', title: '1', duration: 1400000, badge_type: 0 }],
          },
        });
      }
    }

    return jsonResponse({}, 404);
  };

  try {
    const k20List = await getK20Films({ sourceKey: 'k20_anime', q: 'psyren', page: 1, limit: 10 });
    assert.equal(capturedK20Ua, K20_USER_AGENT);
    assert.deepEqual(
      k20List.items.map((i) => i.slug),
      ['k20:s~psyren-a6115']
    );
    const k20Detail = await getK20TitleBySlug('k20:s~psyren-a6115');
    assert.equal(k20Detail.episodes.length, 1);
    const k20Ep = resolveK20EpisodeById(k20Detail.episodes[0].id);
    const k20Resolved = await k20Ep.resolveLiveStream();
    assert.equal(k20Resolved.hlsUrl, 'https://cdn.k20.test/psyren/index.m3u8');

    const emptyDetail = await getK20TitleBySlug('k20:s~empty-stream-a6116');
    await assert.rejects(
      () => resolveK20EpisodeById(emptyDetail.episodes[0].id).resolveLiveStream(),
      (err) => err instanceof HttpError && err.statusCode === 404
    );

    const ytList = await getYouTubeFilms({ sourceKey: 'yt_muse_vn', page: 1, limit: 10 });
    assert.equal(ytList.items.length, 1);
    assert.equal(ytList.items[0].slug, 'yt:WhC2qGNqYsg');
    assert.equal(ytList.items[0].title, "Tập 26 & Đặc Biệt 'Shangri-La'");
    assert.equal(ytList.items[0].posterUrl, 'https://i.ytimg.com/vi/WhC2qGNqYsg/hq720.jpg');
    assert.equal(ytList.items[0].backdropUrl, 'https://i.ytimg.com/vi/WhC2qGNqYsg/hq720.jpg');
    const ytWarm = await getYouTubeTitleBySlug('yt:WhC2qGNqYsg');
    assert.equal(
      resolveYouTubeEpisodeById(ytWarm.episodes[0].id).embedUrl,
      'https://www.youtube-nocookie.com/embed/WhC2qGNqYsg?rel=0&modestbranding=1'
    );
    const ytCold = await getYouTubeTitleBySlug('yt:dQw4w9WgXcQ');
    assert.equal(ytCold.title, 'Cold OEmbed Movie');
    const ytFallbackList = await getYouTubeFilms({ sourceKey: 'yt_anione_vn', page: 1, limit: 10 });
    assert.equal(ytFallbackList.items[0].posterUrl, 'https://i.ytimg.com/vi/noHq720Vid1/sddefault.jpg');
    assert.equal(ytFallbackList.items[0].backdropUrl, 'https://i.ytimg.com/vi/noHq720Vid1/sddefault.jpg');
    assert.equal(ytFallbackList.items[1].posterUrl, 'https://i.ytimg.com/vi/noSdEither2/hqdefault.jpg');
    assert.equal(ytFallbackList.items[1].backdropUrl, 'https://i.ytimg.com/vi/noSdEither2/hqdefault.jpg');

    assert.equal(isMacCmsSlug('jl:631334224166650095'), true);
    assert.equal(isMacCmsSlug('dd:8002'), true);
    assert.equal(isMacCmsSlug('ql:8002'), true);
    const jlList = await getMacCmsLatest({ providerKey: 'juliang', category: 'movies' });
    assert.deepEqual(
      jlList.items.map((i) => i.slug),
      ['jl:631334224166650095']
    );
    const jlDetail = await getMacCmsTitleBySlug('jl:631334224166650095');
    assert.equal(jlDetail.slug, 'jl:631334224166650095');
    assert.equal(resolveMacCmsEpisodeById(jlDetail.episodes[0].id).streamType, 'hls');
    const jlBlockedShardDetail = await getMacCmsTitleBySlug('jl:631334224166650096');
    const jlBlockedEp = resolveMacCmsEpisodeById(jlBlockedShardDetail.episodes[0].id);
    assert.equal(jlBlockedEp.streamType, 'embed');
    assert.equal(jlBlockedEp.manifestUrl, 'https://jimaoys97.com/s/blocked96');
    const ptFed = await getPeerTubeInstanceFilms({ sourceKey: 'pt_filmfreedom', page: 1, limit: 5 });
    assert.equal(ptFed.items[0].slug, 'pt:peertube.touhoppai.moe~62db14e1-da3e-4f4f-816f-c57673303d25');
    assert.equal(ptFed.items[0].posterUrl, 'https://tv.filmfreedom.net/lazy-static/previews/fed-prev.jpg');
    assert.equal(ptFed.items[0].backdropUrl, 'https://tv.filmfreedom.net/lazy-static/previews/fed-prev.jpg');
    const ddList = await getMacCmsLatest({ providerKey: 'ddzy', category: 'movies' });
    assert.deepEqual(
      ddList.items.map((i) => i.slug),
      ['dd:8002']
    );
    const qlList = await getMacCmsLatest({ providerKey: 'qlys', category: 'movies' });
    assert.deepEqual(
      qlList.items.map((i) => i.slug),
      ['ql:8002']
    );

    const biliJp = await getBilibiliFilms({ sourceKey: 'bili_anime_jp' });
    assert.equal(biliJp.items[0].countryCode, 'nhat-ban');
    assert.equal(biliJp.items[0].countryName, 'Nhật Bản');
    assert.equal(biliJp.items[0].lang, 'Tiếng Nhật');
    clearBilibiliCache();
    const biliJpDetail = await getBilibiliTitleBySlug('bl:ss~877');
    assert.equal(biliJpDetail.countryCode, 'nhat-ban');
    assert.equal(biliJpDetail.countryName, 'Nhật Bản');
  } finally {
    clearK20Cache();
    clearYouTubeCache();
    clearBilibiliCache();
    clearMacCmsCache();
    clearPeerTubeCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    restoreProviderEnv(savedEnv);
  }
});

test('image orientation swaps and HD artwork URL upgrades work across VSMov, OPhim, Bilibili, Vimeo, NASA, Wikimedia, Internet Archive, MacCMS, and AI Films', async () => {
  const { clearBilibiliCache, getBilibiliFilms, getBilibiliTitleBySlug } = await import('./bilibili.live.js');
  const { clearVimeoCache, getVimeoFilms } = await import('./vimeo.live.js');
  const { clearNasaCache, getNasaFilms, getNasaTitleBySlug } = await import('./nasa.live.js');
  const { clearWikimediaCache, getWikimediaFilms, getWikimediaTitleBySlug } = await import('./wikimedia.live.js');
  const { clearMacCmsCache, getMacCmsLatest, getMacCmsTitleBySlug } = await import('./maccms.live.js');
  const { clearCnAiFilmsCache, fetchAllCnAiBuckets, getCnMacCmsAiDetail } = await import('./cn-ai-films.live.js');
  const { clearYouTubeCache, getYouTubeTitleBySlug } = await import('./youtube.live.js');

  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedEnv = snapshotAndClearProviderEnv();

  clearVsmovCache();
  clearOPhimCache();
  clearBilibiliCache();
  clearVimeoCache();
  clearNasaCache();
  clearWikimediaCache();
  clearMacCmsCache();
  clearCnAiFilmsCache();
  clearArchiveCache();
  clearAiFilmsCache();
  clearYouTubeCache();

  env.vsmovBaseUrl = 'https://vsmov.test/api';
  env.ophimBaseUrl = 'https://ophim.test';
  env.bilibiliApiBaseUrl = 'https://bili.test';
  env.vimeoApiBaseUrl = 'https://vimeo.test/api/v2';
  env.nasaApiBaseUrl = 'https://nasa.test';
  env.wikimediaApiBaseUrl = 'https://commons.test/w/api.php';
  env.ffzyBaseUrl = 'https://ffzy.test/api.php/provide/vod';
  env.cnAiBfzyBaseUrl = 'https://bfzy.test/api.php/provide/vod';
  env.archiveBaseUrl = 'https://archive.test';
  env.peerTubeSearchBaseUrl = 'https://sepiasearch.test';
  env.dailymotionApiBaseUrl = 'https://dailymotion.test';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  const capturedWikimediaWidths = [];
  const ptAiUuid = 'cccccccc-3333-4333-8333-333333333333';

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);

    if (parsed.hostname === 'vsmov.test') {
      if (parsed.pathname === '/api/danh-sach/phim-moi-cap-nhat') {
        return jsonResponse({
          status: true,
          pagination: { totalItems: 1 },
          items: [
            {
              slug: 'oriented-vsmov',
              name: 'Oriented VSMov',
              type: 'single',
              thumb_url: 'https://vsmov.test/portrait-thumb.jpg',
              poster_url: '/storage/landscape-poster.jpg',
            },
          ],
        });
      }
      if (parsed.pathname === '/api/phim/oriented-vsmov') {
        return jsonResponse({
          status: true,
          movie: {
            slug: 'oriented-vsmov',
            name: 'Oriented VSMov',
            type: 'single',
            thumb_url: '/storage/portrait-thumb.jpg',
            poster_url: 'https://vsmov.test/landscape-poster.jpg',
          },
          episodes: [
            {
              server_name: 'Vietsub',
              server_data: [{ name: 'Full', slug: 'full', link_m3u8: 'https://vsmov.test/full.m3u8' }],
            },
          ],
        });
      }
    }

    if (parsed.hostname === 'ophim.test') {
      if (parsed.pathname === '/v1/api/danh-sach/phim-moi-cap-nhat') {
        return jsonResponse({
          data: {
            APP_DOMAIN_CDN_IMAGE: 'https://img.ophim.test',
            items: [
              {
                slug: 'oriented-ophim',
                name: 'Oriented OPhim',
                type: 'single',
                thumb_url: 'uploads/movies/oriented-thumb.jpg',
                poster_url: 'uploads/movies/oriented-poster.jpg',
              },
            ],
          },
        });
      }
      if (parsed.pathname === '/v1/api/phim/oriented-ophim') {
        return jsonResponse({
          data: {
            APP_DOMAIN_CDN_IMAGE: 'https://img.ophim.test',
            item: {
              slug: 'oriented-ophim',
              name: 'Oriented OPhim',
              type: 'single',
              thumb_url: 'uploads/movies/oriented-thumb.jpg',
              poster_url: 'uploads/movies/oriented-poster.jpg',
              episodes: [
                {
                  server_name: 'Vietsub',
                  server_data: [{ name: 'Full', slug: 'full', link_m3u8: 'https://ophim.test/full.m3u8' }],
                },
              ],
            },
          },
        });
      }
    }

    if (parsed.hostname === 'bili.test') {
      if (parsed.pathname === '/x/frontend/finger/spi') {
        return jsonResponse({ code: 0, data: { b_3: 'b3', b_4: 'b4' } });
      }
      if (parsed.pathname === '/pgc/season/index/result') {
        return jsonResponse({
          code: 0,
          data: {
            total: 1,
            list: [
              {
                season_id: 90123,
                title: 'Bilibili Landscape Test',
                cover: 'http://i0.hdslb.com/bfs/bangumi/vertical-cover.jpg',
                is_finish: 1,
                index_show: '全12集',
                first_ep: {
                  ep_id: 1,
                  cover: '//i0.hdslb.com/bfs/bangumi/ep1-wide.jpg',
                },
              },
            ],
          },
        });
      }
      if (parsed.pathname === '/pgc/view/web/season') {
        return jsonResponse({
          code: 0,
          result: {
            season_id: 90123,
            type: 1,
            title: 'Bilibili Landscape Test',
            cover: 'http://i0.hdslb.com/bfs/bangumi/vertical-cover.jpg',
            publish: { is_finish: 1, pub_time: '2025-01-01 00:00:00' },
            episodes: [
              {
                id: 501,
                cid: 601,
                bvid: 'BV1wide00001',
                title: '1',
                duration: 1400000,
                badge_type: 0,
                cover: 'http://i0.hdslb.com/bfs/bangumi/ep1-detail-wide.jpg',
              },
            ],
          },
        });
      }
    }

    if (parsed.hostname === 'vimeo.test' && parsed.pathname === '/api/v2/channel/staffpicks/videos.json') {
      return jsonResponse([
        {
          id: 12345001,
          title: 'Vimeo 1280 Upgrade',
          duration: 300,
          height: 1080,
          thumbnail_large: 'https://i.vimeocdn.com/video/12345001_640.jpg',
          embed_privacy: 'anywhere',
        },
        {
          id: 12345002,
          title: 'Vimeo Sized Query Upgrade',
          duration: 300,
          height: 1080,
          thumbnail_large: 'https://i.vimeocdn.com/video/12345002_640x360.webp?r=pad',
          embed_privacy: 'anywhere',
        },
      ]);
    }

    if (parsed.hostname === 'nasa.test' && parsed.pathname === '/search') {
      return jsonResponse({
        collection: {
          metadata: { total_hits: 1 },
          items: [
            {
              href: 'https://images-assets.nasa.gov/video/NHQ_2025_Mars/collection.json',
              data: [{ nasa_id: 'NHQ_2025_Mars', title: 'Mars Rover HD' }],
              links: [
                {
                  rel: 'preview',
                  href: 'http://images-assets.nasa.gov/video/NHQ_2025_Mars/NHQ_2025_Mars~thumb.jpg',
                },
              ],
            },
          ],
        },
      });
    }
    if (parsed.hostname === 'images-assets.nasa.gov') {
      return jsonResponse(['https://images-assets.nasa.gov/video/NHQ_2025_Mars/NHQ_2025_Mars~large.mp4']);
    }

    if (parsed.hostname === 'commons.test' && parsed.pathname === '/w/api.php') {
      capturedWikimediaWidths.push(parsed.searchParams.get('viurlwidth'));
      return jsonResponse({
        query: {
          pages: {
            778899: {
              pageid: 778899,
              title: 'File:HD_Wiki_Test.webm',
              videoinfo: [
                {
                  url: 'https://upload.commons.test/wiki-hd.webm',
                  thumburl: 'https://upload.commons.test/wiki-1280.jpg',
                  mime: 'video/webm',
                  duration: 120,
                  height: 1080,
                },
              ],
            },
          },
        },
      });
    }

    if (parsed.hostname === 'archive.test' && parsed.pathname === '/metadata/HD_Thumb_Movie') {
      return jsonResponse({
        metadata: { title: 'HD Thumb Movie', year: '1970' },
        files: [
          { name: 'HD_Thumb_Movie.thumbs/HD_Thumb_Movie_000001.jpg' },
          { name: 'HD_Thumb_Movie.thumbs/HD_Thumb_Movie_000030.jpg' },
          { name: 'HD_Thumb_Movie.thumbs/HD_Thumb_Movie_000060.jpg' },
          { name: 'HD_Thumb_Movie.thumbs/HD_Thumb_Movie_000090.jpg' },
          { name: 'HD_Thumb_Movie.mp4', height: '720', size: '500000', length: '120' },
        ],
      });
    }
    if (parsed.hostname === 'archive.test' && parsed.pathname === '/metadata/Fallback_Thumb_Movie') {
      return jsonResponse({
        metadata: { title: 'Fallback Thumb Movie', year: '1971' },
        files: [{ name: 'Fallback_Thumb_Movie.mp4', height: '720', size: '500000', length: '120' }],
      });
    }

    if (parsed.hostname === 'ffzy.test') {
      const ac = parsed.searchParams.get('ac');
      const ids = parsed.searchParams.get('ids');
      if (ac === 'detail' && !ids) {
        return jsonResponse({
          total: 1,
          list: [
            {
              vod_id: 9001,
              type_id: 1,
              type_name: '动作片',
              vod_name: 'Slide Feature',
              vod_pic: 'https://cdn.ffzy.test/poster-9001.jpg',
              vod_pic_slide: 'https://cdn.ffzy.test/slide-9001.jpg',
              vod_play_from: 'ffm3u8',
              vod_play_url: 'HD$https://cdn.ffzy.test/9001.m3u8',
            },
          ],
        });
      }
      if (ids === '9001') {
        return jsonResponse({
          total: 1,
          list: [
            {
              vod_id: 9001,
              type_id: 1,
              type_name: '动作片',
              vod_name: 'Slide Feature',
              vod_pic: 'https://cdn.ffzy.test/poster-9001.jpg',
              vod_play_from: 'ffm3u8',
              vod_play_url: 'HD$https://cdn.ffzy.test/9001.m3u8',
            },
          ],
        });
      }
    }

    if (parsed.hostname === 'bfzy.test') {
      const ids = parsed.searchParams.get('ids');
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: 68001,
            type_id: 68,
            type_name: 'AI短剧',
            vod_name: 'CN AI Slide Test',
            vod_pic: 'https://cdn.bfzy.test/poster-68001.jpg',
            ...(ids ? {} : { vod_pic_slide: 'https://cdn.bfzy.test/slide-68001.jpg' }),
            vod_play_from: 'bfzym3u8',
            vod_play_url: 'HD$https://cdn.bfzy.test/68001.m3u8',
          },
        ],
      });
    }

    if (parsed.hostname === 'sepiasearch.test' && parsed.pathname === '/api/v1/search/videos') {
      return jsonResponse({
        total: 1,
        data: [
          {
            uuid: ptAiUuid,
            name: 'AI Short Cinema',
            description: 'AI short film',
            category: { id: 2, label: 'Films' },
            duration: 180,
            thumbnailUrl: 'https://sepiasearch.test/ai-low.jpg',
            previewUrl: 'https://sepiasearch.test/ai-hd-preview.jpg',
            account: { host: 'peertube.test' },
          },
        ],
      });
    }
    if (parsed.hostname === 'peertube.test' && parsed.pathname === `/api/v1/videos/${ptAiUuid}`) {
      return jsonResponse({
        uuid: ptAiUuid,
        name: 'AI Short Cinema',
        duration: 180,
        thumbnailPath: '/thumb-low.jpg',
        previewPath: '/preview-hd.jpg',
        files: [
          { resolution: { id: 1080 }, mimeType: 'video/mp4', fileDownloadUrl: 'https://peertube.test/v.mp4' },
        ],
      });
    }

    if (parsed.hostname === 'dailymotion.test') {
      if (parsed.pathname === '/videos') {
        return jsonResponse({
          total: 1,
          list: [
            {
              id: 'x9aihd1',
              title: 'AI Short Film Dailymotion',
              duration: 180,
              thumbnail_720_url: 'https://img.dm.test/ai-720.jpg',
              thumbnail_1080_url: 'https://img.dm.test/ai-1080.jpg',
              created_time: 1767225600,
            },
          ],
        });
      }
      if (parsed.pathname === '/video/x9aihd1') {
        return jsonResponse({
          id: 'x9aihd1',
          title: 'AI Dailymotion HD',
          duration: 180,
          thumbnail_720_url: 'https://img.dm.test/ai-720.jpg',
          thumbnail_1080_url: 'https://img.dm.test/ai-1080.jpg',
          created_time: 1767225600,
        });
      }
    }

    if (parsed.hostname === 'www.youtube.com' && parsed.pathname === '/oembed') {
      return jsonResponse({ title: 'YouTube Cold HD', author_name: 'Studio' });
    }

    if (parsed.hostname === 'i.ytimg.com') {
      return new Response(null, { status: 200 });
    }

    return jsonResponse({}, 404);
  };

  try {
    const vsList = await getVsmovLatest({ category: 'latest', page: 1, limit: 10 });
    assert.equal(vsList.items[0].posterUrl, 'https://vsmov.test/portrait-thumb.jpg');
    assert.equal(vsList.items[0].backdropUrl, 'https://vsmov.test/storage/landscape-poster.jpg');
    const vsDetail = await getVsmovTitleBySlug('vs:oriented-vsmov');
    assert.equal(vsDetail.posterUrl, 'https://vsmov.test/storage/portrait-thumb.jpg');
    assert.equal(vsDetail.backdropUrl, 'https://vsmov.test/landscape-poster.jpg');
    assert.equal(vsDetail.episodes[0].stillUrl, 'https://vsmov.test/landscape-poster.jpg');

    const opList = await getOPhimLatest({ page: 1, limit: 10 });
    assert.equal(opList.items[0].posterUrl, 'https://img.ophim.test/uploads/movies/oriented-thumb.jpg');
    assert.equal(opList.items[0].backdropUrl, 'https://img.ophim.test/uploads/movies/oriented-poster.jpg');
    const opDetail = await getOPhimTitleBySlug('oriented-ophim');
    assert.equal(opDetail.posterUrl, 'https://img.ophim.test/uploads/movies/oriented-thumb.jpg');
    assert.equal(opDetail.backdropUrl, 'https://img.ophim.test/uploads/movies/oriented-poster.jpg');

    const biliList = await getBilibiliFilms({ sourceKey: 'bili_anime_jp' });
    assert.equal(biliList.items[0].posterUrl, 'https://i0.hdslb.com/bfs/bangumi/vertical-cover.jpg');
    assert.equal(biliList.items[0].backdropUrl, 'https://i0.hdslb.com/bfs/bangumi/ep1-wide.jpg');
    const biliDetail = await getBilibiliTitleBySlug('bl:ss~90123');
    assert.equal(biliDetail.posterUrl, 'https://i0.hdslb.com/bfs/bangumi/vertical-cover.jpg');
    assert.equal(biliDetail.backdropUrl, 'https://i0.hdslb.com/bfs/bangumi/ep1-detail-wide.jpg');

    const vmList = await getVimeoFilms({ sourceKey: 'vimeo' });
    assert.equal(vmList.items[0].posterUrl, 'https://i.vimeocdn.com/video/12345001_1280.jpg');
    assert.equal(vmList.items[1].posterUrl, 'https://i.vimeocdn.com/video/12345002_1280x360.webp?r=pad');

    const nsList = await getNasaFilms({ sourceKey: 'nasa_mars' });
    assert.equal(
      nsList.items[0].posterUrl,
      'https://images-assets.nasa.gov/video/NHQ_2025_Mars/NHQ_2025_Mars~large.jpg'
    );
    const nsDetail = await getNasaTitleBySlug('ns:NHQ_2025_Mars');
    assert.equal(
      nsDetail.backdropUrl,
      'https://images-assets.nasa.gov/video/NHQ_2025_Mars/NHQ_2025_Mars~large.jpg'
    );

    await getWikimediaFilms({ sourceKey: 'wikimedia' });
    await getWikimediaTitleBySlug('wm:778899');
    assert.deepEqual(capturedWikimediaWidths, ['1280', '1280']);

    const iaDetail = await getArchiveTitleBySlug('ia:HD_Thumb_Movie');
    assert.equal(
      iaDetail.backdropUrl,
      'https://archive.test/download/HD_Thumb_Movie/HD_Thumb_Movie.thumbs/HD_Thumb_Movie_000060.jpg'
    );
    assert.equal(
      iaDetail.posterUrl,
      'https://archive.test/download/HD_Thumb_Movie/HD_Thumb_Movie.thumbs/HD_Thumb_Movie_000060.jpg'
    );
    assert.equal(iaDetail.episodes[0].stillUrl, iaDetail.backdropUrl);

    const iaFallbackDetail = await getArchiveTitleBySlug('ia:Fallback_Thumb_Movie');
    assert.equal(iaFallbackDetail.posterUrl, 'https://archive.test/services/img/Fallback_Thumb_Movie');
    assert.equal(iaFallbackDetail.backdropUrl, 'https://archive.test/services/img/Fallback_Thumb_Movie');

    const ffList = await getMacCmsLatest({ providerKey: 'ffzy', category: 'movies' });
    assert.equal(ffList.items[0].posterUrl, 'https://cdn.ffzy.test/poster-9001.jpg');
    assert.equal(ffList.items[0].backdropUrl, 'https://cdn.ffzy.test/slide-9001.jpg');
    const ffDetail = await getMacCmsTitleBySlug('ff:9001');
    assert.equal(ffDetail.posterUrl, 'https://cdn.ffzy.test/poster-9001.jpg');
    assert.equal(ffDetail.backdropUrl, 'https://cdn.ffzy.test/slide-9001.jpg');
    assert.equal(ffDetail.episodes[0].stillUrl, 'https://cdn.ffzy.test/slide-9001.jpg');

    const cnAiList = (await fetchAllCnAiBuckets()).flat();
    assert.equal(cnAiList[0].posterUrl, 'https://cdn.bfzy.test/poster-68001.jpg');
    assert.equal(cnAiList[0].backdropUrl, 'https://cdn.bfzy.test/slide-68001.jpg');
    const cnAiDetail = await getCnMacCmsAiDetail({
      siteKey: 'bfzy',
      vodId: '68001',
      canonicalSlug: 'ai:cn~bfzy~68001',
    });
    assert.equal(cnAiDetail.posterUrl, 'https://cdn.bfzy.test/poster-68001.jpg');
    assert.equal(cnAiDetail.backdropUrl, 'https://cdn.bfzy.test/slide-68001.jpg');

    const aiList = await getAiFilms({ page: 1, limit: 10 });
    const ptAiItem = aiList.items.find((i) => i.slug.startsWith('ai:pt~'));
    const dmAiItem = aiList.items.find((i) => i.slug.startsWith('ai:dm~'));
    assert.equal(ptAiItem.posterUrl, 'https://sepiasearch.test/ai-hd-preview.jpg');
    assert.equal(dmAiItem.posterUrl, 'https://img.dm.test/ai-1080.jpg');
    const ptAiDetail = await getAiFilmTitleBySlug(`ai:pt~peertube.test~${ptAiUuid}`);
    assert.equal(ptAiDetail.posterUrl, 'https://peertube.test/preview-hd.jpg');
    assert.equal(ptAiDetail.backdropUrl, 'https://peertube.test/preview-hd.jpg');
    const dmAiDetail = await getAiFilmTitleBySlug('ai:dm~x9aihd1');
    assert.equal(dmAiDetail.posterUrl, 'https://img.dm.test/ai-1080.jpg');

    const ytCold = await getYouTubeTitleBySlug('yt:abcdefghijk');
    assert.equal(ytCold.posterUrl, 'https://i.ytimg.com/vi/abcdefghijk/hq720.jpg');
    assert.equal(ytCold.backdropUrl, 'https://i.ytimg.com/vi/abcdefghijk/hq720.jpg');
  } finally {
    clearVsmovCache();
    clearOPhimCache();
    clearBilibiliCache();
    clearVimeoCache();
    clearNasaCache();
    clearWikimediaCache();
    clearMacCmsCache();
    clearCnAiFilmsCache();
    clearArchiveCache();
    clearAiFilmsCache();
    clearYouTubeCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    restoreProviderEnv(savedEnv);
  }
});

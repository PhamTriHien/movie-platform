import assert from 'node:assert/strict';
import dns from 'node:dns/promises';
import fs from 'node:fs/promises';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import zlib from 'node:zlib';
import { exportJWK, generateKeyPair, SignJWT } from 'jose';
import { createApp } from '../../app.js';
import { errorHandler, HttpError } from '../../common/errors.js';
import { jsonCompressionMiddleware } from '../../common/compression.middleware.js';
import { env } from '../../config/env.js';
import {
  getHomeCatalog,
  getReleaseSchedule,
  listLatestTitles,
  resolveEpisodeBySlug,
} from '../../modules/catalog/catalog.service.js';
import { authorizeOfflineDownload } from '../../modules/offline/offline.service.js';
import { signHlsProxyToken, verifyHlsProxyToken } from '../../modules/playback/playback-token.service.js';
import { createPlaybackSession } from '../../modules/playback/playback.service.js';
import { searchTitles } from '../../modules/search/search.service.js';
import {
  clearMetadataEnrichmentCache,
  enrichItemsWithReleaseDates,
  enrichTitleDetailMetadata,
  fetchCinemetaMetadata,
  fetchWikidataReleaseDatesBatch,
  isLowResBackdropUrl,
} from '../metadata/metadata-enrichment.service.js';
import {
  loadImdbDatasetFromFile,
  resetRatingsDatasetsForTests,
} from '../ratings/ratings-dataset.service.js';
import { clearDailymotionCache } from './dailymotion.live.js';
import { clearAiFilmsCache } from './ai-films.live.js';
import { clearArchiveCache } from './internet-archive.live.js';
import { clearMacCmsCache, MACCMS_PROVIDER_ENV_KEYS } from './maccms.live.js';
import {
  buildUpcomingGroups,
  checkWatchlistEpisodeUpdates,
  clearAggregatorCache,
  enrichItemsWithDatasetRatings,
  flushEpisodeSlugIndex,
  getAggregatedHomeCatalog,
  getAggregatedLatestTitles,
  getAggregatedTitleBySlug,
  getAggregatedTopRatedTitles,
  getAggregatedUpcomingCatalog,
  getCachedTitleMeta,
  getCatalogSourcesStatus,
  getPersonalizedRecommendations,
  matchesCategoryFilter,
  matchesSourceFilter,
  mergeAndDeduplicateItems,
  resetProviderHealthForTests,
  resolveAnyLiveEpisodeById,
  resolveAnyLiveEpisodeByIdAsync,
  scoreTitleRelevance,
  searchAggregatedTitles,
  shouldSkipProvider,
} from './multi-source.aggregator.js';
import {
  cleanEpisodeTitle,
  derivePlaybackMode,
  derivePosterAspect,
  formatConciseDurationText,
  formatPlaybackServerLabel,
  normalizeCountry,
  normalizeEpisodeProgress,
  normalizeLangLabel,
  normalizeQualityLabel,
  normalizeTitleDetail,
  normalizeTitleSummary,
  sanitizePlaybackSources,
  sanitizePublicHomeCatalog,
  sanitizePublicTitleDetail,
  sanitizePublicTitleSummary,
} from './source-normalizer.js';
import { clearNguonCCache } from './nguonc.live.js';
import { clearPeerTubeCache } from './peertube.live.js';
import { clearPhimApiCache } from './phimapi.live.js';
import {
  cleanDurationText,
  extractDateFromVietnameseText,
  formatReleaseLabel,
  inferTitleStatus,
  normalizeSearchText,
  normalizeSynopsis,
  parseDurationMinutes,
  parseDurationSeconds,
  parseIsoReleaseDate,
  recordProviderFailure,
  stripHtml,
} from './provider-utils.js';
import { clearVsmovCache } from './vsmov.live.js';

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
    'titleTranslateBaseUrl',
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

test('multi-source.aggregator deduplicates, sorts latest, cross-checks nc: with KKPhim, and supports mp4/embed playback & offline guards', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSecret = env.playbackSigningSecret;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  env.hasDatabaseUrl = false;
  env.playbackSigningSecret = 'test-playback-signing-secret-32-bytes';
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = 'https://nguonc.test';
  env.archiveBaseUrl = 'https://archive.test';

  clearPhimApiCache();
  clearNguonCCache();
  clearArchiveCache();
  clearAiFilmsCache();
  clearAggregatorCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname === '/danh-sach/phim-moi-cap-nhat-v3') {
        return jsonResponse({
          items: [
            {
              slug: 'shared-slug',
              name: 'Shared From KKPhim',
              type: 'single',
              modified: { time: '2026-11-26T10:00:00.000Z' },
              imdb: { id: 'tt0000001' },
              tmdb: { id: '101', vote_average: 8.1, vote_count: 50 },
            },
          ],
          pagination: { totalItems: 1 },
        });
      }
      if (parsed.pathname === '/v1/api/danh-sach/phim-chieu-rap') {
        return jsonResponse({
          data: {
            items: [{ slug: 'theater-hit', name: 'Theater Hit', type: 'single' }],
            params: { pagination: { totalItems: 1 } },
          },
        });
      }
      if (parsed.pathname === '/the-loai') return jsonResponse([]);
      if (parsed.pathname === '/quoc-gia') return jsonResponse([]);
      if (parsed.pathname === '/v1/api/tim-kiem') {
        return jsonResponse({
          data: {
            items: [{ slug: 'shared-slug', name: 'Shared From KKPhim', type: 'single' }],
            params: { pagination: { totalItems: 1 } },
          },
        });
      }
      if (parsed.pathname === '/phim/cross-checked-film') {
        return jsonResponse({
          status: true,
          movie: { slug: 'cross-checked-film', name: 'Cross Checked', type: 'single', imdb: { id: 'tt7777777' } },
          episodes: [
            {
              server_name: 'Vietsub #1',
              server_data: [{ slug: 'full', name: 'Full', link_m3u8: 'https://kk.test/master.m3u8' }],
            },
          ],
        });
      }
      return jsonResponse({ data: { items: [] } }, parsed.pathname.startsWith('/phim/') ? 404 : 200);
    }

    if (parsed.hostname === 'nguonc.test') {
      if (parsed.pathname === '/api/films/phim-moi-cap-nhat') {
        return jsonResponse({
          status: 'success',
          paginate: { total_items: 2 },
          items: [
            {
              slug: 'shared-slug',
              name: 'Shared From NguonC',
              modified: '2026-11-26T12:00:00.000Z',
            },
            {
              slug: 'only-nguonc',
              name: 'Only NguonC',
              modified: '2026-11-26T20:00:00.000Z',
            },
          ],
        });
      }
      if (parsed.pathname === '/api/films/search') {
        return jsonResponse({
          status: 'success',
          paginate: { total_items: 2 },
          items: [
            { slug: 'shared-slug', name: 'Shared From NguonC' },
            { slug: 'only-nguonc', name: 'Only NguonC' },
          ],
        });
      }
      if (parsed.pathname === '/api/film/cross-checked-film') {
        return jsonResponse({
          status: 'success',
          movie: {
            id: 'nc-1',
            slug: 'cross-checked-film',
            name: 'Cross Checked',
            episodes: [
              {
                server_name: 'Embed #1',
                items: [{ name: 'Full', slug: 'full', embed: 'https://embed.nguonc.test/v1' }],
              },
            ],
          },
        });
      }
      if (parsed.pathname === '/api/film/embed-only-film') {
        return jsonResponse({
          status: 'success',
          movie: {
            id: 'nc-2',
            slug: 'embed-only-film',
            name: 'Embed Only',
            episodes: [
              {
                server_name: 'Embed #1',
                items: [{ name: 'Full', slug: 'full', embed: 'https://embed.nguonc.test/only' }],
              },
            ],
          },
        });
      }
    }

    if (parsed.hostname === 'archive.test') {
      if (parsed.pathname === '/advancedsearch.php') {
        return jsonResponse({
          response: {
            numFound: 1,
            docs: [
              {
                identifier: 'Classic_Demo',
                title: 'Classic Demo',
                year: 1955,
                avg_rating: 4.4,
                num_reviews: 25,
              },
            ],
          },
        });
      }
      if (parsed.pathname === '/metadata/Classic_Demo') {
        return jsonResponse({
          metadata: { title: 'Classic Demo', year: 1955 },
          files: [{ name: 'classic.mp4', height: '720', size: '123456', length: '3600' }],
          reviews: [],
        });
      }
    }

    return jsonResponse({}, 404);
  };

  try {
    const sources = getCatalogSourcesStatus();
    assert.equal(sources.length, 403);
    assert.equal(new Set(sources.map((s) => s.key)).size, 403);
    assert.deepEqual(
      sources.slice(0, 21).map((s) => s.key),
      [
        'phimapi',
        'nguonc',
        'vsmov',
        'suoni',
        'zuid',
        'sdzy',
        'niuniu',
        'wujin',
        'rycj',
        'bfzy',
        'lzi',
        'dytt',
        'modu',
        'yzzy',
        'hongniu',
        'ffzy',
        'ikun',
        'archive',
        'peertube',
        'dailymotion',
        'ai',
      ]
    );

    const home = await getAggregatedHomeCatalog();
    const latestRail = home.rails.find((r) => r.key === 'latest');
    assert.ok(latestRail);
    assert.equal(latestRail.items.length, 2);
    assert.equal(latestRail.items[0].slug, 'nc:only-nguonc');
    assert.equal(latestRail.items[1].slug, 'shared-slug');
    assert.equal(latestRail.items[1].source, 'phimapi');
    assert.ok(home.rails.some((r) => r.key === 'theaters'));
    assert.ok(home.rails.some((r) => r.key === 'archive'));

    assert.equal(getCachedTitleMeta('shared-slug').imdbId, 'tt0000001');

    const latestNguonC = await getAggregatedLatestTitles({ source: 'nguonc', category: 'latest', page: 1, limit: 10 });
    assert.equal(latestNguonC.items[0].slug, 'nc:shared-slug');

    const searchAll = await searchAggregatedTitles({ q: 'shared', source: 'all' });
    assert.equal(searchAll.items.length, 3);
    assert.equal(searchAll.items[0].slug, 'shared-slug');
    assert.equal(searchAll.items[1].slug, 'nc:only-nguonc');
    assert.equal(searchAll.items[2].slug, 'ia:Classic_Demo');

    const crossDetail = await getAggregatedTitleBySlug('nc:cross-checked-film');
    assert.equal(crossDetail.imdbId, 'tt7777777');
    assert.equal(crossDetail.episodes[0].availableServers[0], 'KKPhim • Vietsub #1');
    const resolvedCrossEp = resolveAnyLiveEpisodeById(crossDetail.episodes[0].id);
    assert.equal(resolvedCrossEp.streamType, 'hls');
    assert.equal(resolvedCrossEp.sources.length, 2);

    const embedOnlyDetail = await getAggregatedTitleBySlug('nc:embed-only-film');
    const embedSession = await createPlaybackSession({
      user: null,
      episodeId: embedOnlyDetail.episodes[0].id,
      deviceFingerprint: 'device-1234',
      platform: 'web',
    });
    assert.equal(embedSession.streamType, 'embed');
    assert.ok(embedSession.manifestUrl.includes('/v1/playback/embed-frame?token='));
    assert.equal(embedSession.directManifestUrl, 'https://embed.nguonc.test/only');
    assert.equal(embedSession.sources[0].isEmbed, true);
    assert.equal(embedSession.capabilities.supportsNativeControls, false);
    assert.equal(embedSession.capabilities.supportsDownload, false);

    await assert.rejects(
      () =>
        authorizeOfflineDownload({
          userId: null,
          episodeId: embedOnlyDetail.episodes[0].id,
          deviceFingerprint: 'win-device-001',
          platform: 'windows',
          drmMode: 'desktop_aes256',
        }),
      (err) => err instanceof HttpError && err.statusCode === 422
    );

    const archiveDetail = await getAggregatedTitleBySlug('ia:Classic_Demo');
    const mp4WebSession = await createPlaybackSession({
      user: null,
      episodeId: archiveDetail.episodes[0].id,
      deviceFingerprint: 'device-1234',
      platform: 'web',
    });
    assert.equal(mp4WebSession.streamType, 'mp4');
    assert.ok(mp4WebSession.manifestUrl.includes('/v1/playback/hls-proxy?token='));
    assert.equal(
      mp4WebSession.directManifestUrl,
      'https://archive.test/download/Classic_Demo/classic.mp4'
    );
    const mp4WebToken = new URL(mp4WebSession.manifestUrl).searchParams.get('token');
    const mp4WebClaims = verifyHlsProxyToken(mp4WebToken, {
      secret: env.playbackSigningSecret,
    });
    assert.equal(mp4WebClaims.url, 'https://archive.test/download/Classic_Demo/classic.mp4');

    const mp4DesktopSession = await createPlaybackSession({
      user: null,
      episodeId: archiveDetail.episodes[0].id,
      deviceFingerprint: 'device-1234',
      platform: 'windows',
    });
    assert.equal(mp4DesktopSession.streamType, 'mp4');
    assert.equal(
      mp4DesktopSession.manifestUrl,
      'https://archive.test/download/Classic_Demo/classic.mp4'
    );
  } finally {
    clearPhimApiCache();
    clearNguonCCache();
    clearArchiveCache();
    clearAggregatorCache();
    clearMacCmsCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.playbackSigningSecret = originalSecret;
    restoreProviderEnv(savedProviderEnv);
  }
});

test('top-rated Bayesian ranking, search sort=rating/year, recommendations, and watchlist episode updates', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'agg-discovery-'));
  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = 'https://nguonc.test';
  env.archiveBaseUrl = 'https://archive.test';

  clearPhimApiCache();
  clearNguonCCache();
  clearArchiveCache();
  clearAggregatorCache();
  resetRatingsDatasetsForTests();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  const datasetsDir = path.join(tempDir, 'datasets');
  await fs.mkdir(datasetsDir, { recursive: true });
  const imdbTsv = [
    'tconst\taverageRating\tnumVotes',
    'tt1000001\t9.2\t500000',
    'tt1000002\t6.0\t2000',
  ].join('\n');
  const imdbPath = path.join(datasetsDir, 'imdb.title.ratings.tsv.gz');
  await fs.writeFile(imdbPath, zlib.gzipSync(Buffer.from(imdbTsv, 'utf8')));
  await loadImdbDatasetFromFile(imdbPath);

  let detailFetchCount = 0;

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname === '/danh-sach/phim-moi-cap-nhat-v3') {
        return jsonResponse({
          items: [
            {
              slug: 'home-cached-series',
              name: 'Home Cached Series',
              type: 'series',
              episode_current: 'Tập 8',
              modified: { time: '2026-11-26T10:00:00.000Z' },
            },
          ],
          pagination: { totalItems: 1 },
        });
      }
      if (parsed.pathname === '/v1/api/danh-sach/phim-chieu-rap') {
        return jsonResponse({
          data: {
            items: [
              {
                slug: 'low-vote-gem',
                name: 'Low Vote Gem',
                type: 'single',
                year: 2022,
                tmdb: { id: '201', vote_average: 9.8, vote_count: 1 },
              },
              {
                slug: 'imdb-enriched-hit',
                name: 'IMDb Enriched Hit',
                type: 'single',
                year: 2024,
                imdb: { id: 'tt1000001' },
                category: [{ slug: 'hanh-dong', name: 'Hành Động' }],
                country: [{ slug: 'han-quoc', name: 'Hàn Quốc' }],
              },
            ],
            params: { pagination: { totalItems: 2 } },
          },
        });
      }
      if (parsed.pathname === '/v1/api/danh-sach/phim-le') {
        return jsonResponse({
          data: {
            items: [
              {
                slug: 'unrated-film',
                name: 'Unrated Film',
                type: 'single',
                year: 2025,
                category: [{ slug: 'tinh-cam', name: 'Tình Cảm' }],
              },
            ],
            params: { pagination: { totalItems: 1 } },
          },
        });
      }
      if (parsed.pathname === '/v1/api/danh-sach/phim-bo') {
        return jsonResponse({ data: { items: [], params: { pagination: { totalItems: 0 } } } });
      }
      if (parsed.pathname === '/v1/api/danh-sach/hoat-hinh') {
        return jsonResponse({ data: { items: [], params: { pagination: { totalItems: 0 } } } });
      }
      if (parsed.pathname === '/the-loai') return jsonResponse([]);
      if (parsed.pathname === '/quoc-gia') return jsonResponse([]);
      if (parsed.pathname === '/v1/api/the-loai/hanh-dong') {
        return jsonResponse({
          data: {
            items: [
              {
                slug: 'action-kr-rec',
                name: 'Action KR Rec',
                type: 'series',
                year: 2025,
                tmdb: { vote_average: 8.5, vote_count: 200 },
                category: [
                  { slug: 'hanh-dong', name: 'Hành Động' },
                  { slug: 'vien-tuong', name: 'Viễn Tưởng' },
                ],
                country: [{ slug: 'han-quoc', name: 'Hàn Quốc' }],
              },
              {
                slug: 'excluded-action',
                name: 'Excluded Action',
                type: 'single',
                year: 2025,
                tmdb: { vote_average: 9.9, vote_count: 900 },
                category: [{ slug: 'hanh-dong', name: 'Hành Động' }],
                country: [{ slug: 'han-quoc', name: 'Hàn Quốc' }],
              },
            ],
            params: { pagination: { totalItems: 2 } },
          },
        });
      }
      if (parsed.pathname === '/v1/api/the-loai/vien-tuong') {
        return jsonResponse({ data: { items: [], params: { pagination: { totalItems: 0 } } } });
      }
      if (parsed.pathname === '/v1/api/quoc-gia/han-quoc') {
        return jsonResponse({
          data: {
            items: [
              {
                slug: 'kr-only-rec',
                name: 'KR Only Rec',
                type: 'single',
                year: 2024,
                tmdb: { vote_average: 7.5, vote_count: 50 },
                category: [{ slug: 'tam-ly', name: 'Tâm Lý' }],
                country: [{ slug: 'han-quoc', name: 'Hàn Quốc' }],
              },
            ],
            params: { pagination: { totalItems: 1 } },
          },
        });
      }
      if (parsed.pathname === '/v1/api/tim-kiem') {
        return jsonResponse({
          data: {
            items: [
              {
                slug: 'older-top-imdb',
                name: 'Older Top IMDb',
                type: 'single',
                year: 2019,
                imdb: { id: 'tt1000001' },
                modified: { time: '2026-11-20T10:00:00.000Z' },
              },
              {
                slug: 'newer-mid-imdb',
                name: 'Newer Mid IMDb',
                type: 'single',
                year: 2026,
                imdb: { id: 'tt1000002' },
                modified: { time: '2026-11-26T10:00:00.000Z' },
              },
            ],
            params: { pagination: { totalItems: 2 } },
          },
        });
      }
      if (parsed.pathname === '/phim/home-cached-series') {
        detailFetchCount += 1;
        return jsonResponse({
          status: true,
          movie: { slug: 'home-cached-series', name: 'Home Cached Series', type: 'series', episode_current: 'Tập 8' },
          episodes: [],
        });
      }
      if (parsed.pathname === '/phim/progressed-series') {
        return jsonResponse({
          status: true,
          movie: { slug: 'progressed-series', name: 'Progressed Series', type: 'series', episode_current: 'Tập 12' },
          episodes: [],
        });
      }
      if (parsed.pathname === '/phim/same-ep-series') {
        return jsonResponse({
          status: true,
          movie: { slug: 'same-ep-series', name: 'Same Ep Series', type: 'series', episode_current: 'Tập 4' },
          episodes: [],
        });
      }
    }

    if (parsed.hostname === 'nguonc.test') {
      if (parsed.pathname === '/api/films/search') {
        return jsonResponse({
          status: 'success',
          paginate: { total_items: 1 },
          items: [
            {
              slug: 'nc-2025',
              name: 'NC 2025',
              year: '2025',
              tmdb: { vote_average: 7.4, vote_count: 40 },
              modified: '2026-11-25T10:00:00.000Z',
            },
          ],
        });
      }
      return jsonResponse({ status: 'success', items: [] });
    }

    if (parsed.hostname === 'archive.test') {
      if (parsed.pathname === '/advancedsearch.php') {
        return jsonResponse({
          response: {
            numFound: 1,
            docs: [
              {
                identifier: 'Archive_Classic_1960',
                title: 'Archive Classic',
                year: 1960,
                avg_rating: 4.5,
                num_reviews: 100,
              },
            ],
          },
        });
      }
    }

    return jsonResponse({}, 404);
  };

  try {
    const rawItems = [{ slug: 'a', imdbId: 'tt1000001', rating: null, voteCount: null }];
    const enriched = enrichItemsWithDatasetRatings(rawItems);
    assert.equal(enriched[0].rating, 9.2);
    assert.equal(enriched[0].voteCount, 500000);
    assert.equal(rawItems[0].rating, null);

    const topRated = await getAggregatedTopRatedTitles({ page: 1, limit: 10 });
    assert.equal(topRated.items[0].slug, 'imdb-enriched-hit');
    assert.equal(topRated.items[0].rating, 9.2);
    assert.equal(topRated.items[1].slug, 'ia:Archive_Classic_1960');
    assert.equal(topRated.items[topRated.items.length - 1].slug, 'unrated-film');

    const topViaLatest = await getAggregatedLatestTitles({ category: 'top-rated', page: 1, limit: 2 });
    assert.equal(topViaLatest.items.length, 2);
    assert.equal(topViaLatest.items[0].slug, 'imdb-enriched-hit');

    const byRating = await searchAggregatedTitles({ q: 'film', sort: 'rating', page: 1, limit: 10 });
    assert.equal(byRating.items[0].slug, 'older-top-imdb');
    assert.equal(byRating.items[0].rating, 9.2);

    const byYear = await searchAggregatedTitles({ q: 'film', sort: 'year', page: 1, limit: 10 });
    assert.equal(byYear.items[0].slug, 'newer-mid-imdb');
    assert.equal(byYear.items[1].slug, 'nc:nc-2025');

    await assert.rejects(
      () => searchAggregatedTitles({ q: 'film', sort: 'popular' }),
      (err) => err instanceof HttpError && err.statusCode === 400
    );

    const recs = await getPersonalizedRecommendations({
      preferredGenres: ['hanh-dong', 'vien-tuong', 'hanh-dong', 'kinh-di'],
      preferredCountries: ['han-quoc', 'nhat-ban'],
      excludeSlugs: ['EXCLUDED-ACTION'],
      limit: 5,
    });
    assert.deepEqual(recs.reasonGenres, ['hanh-dong', 'vien-tuong']);
    assert.ok(!recs.items.some((i) => i.slug === 'excluded-action'));
    assert.equal(recs.items[0].slug, 'action-kr-rec');

    await getAggregatedHomeCatalog();
    detailFetchCount = 0;
    const updatesRes = await checkWatchlistEpisodeUpdates([
      { slug: 'home-cached-series', knownEpisodeCurrent: 'Tập 7' },
      { slug: 'progressed-series', knownEpisodeCurrent: 'Tập 10' },
      { slug: 'same-ep-series', knownEpisodeCurrent: 'Tập 4' },
      { slug: 'missing-non-fatal', knownEpisodeCurrent: 'Tập 1' },
    ]);
    assert.equal(detailFetchCount, 0);
    assert.deepEqual(updatesRes.updates, [
      { slug: 'home-cached-series', latestEpisodeCurrent: 'Tập 8', hasNewEpisode: true },
      { slug: 'progressed-series', latestEpisodeCurrent: 'Tập 12', hasNewEpisode: true },
      { slug: 'same-ep-series', latestEpisodeCurrent: 'Tập 4', hasNewEpisode: false },
      { slug: 'missing-non-fatal', latestEpisodeCurrent: null, hasNewEpisode: false },
    ]);
  } finally {
    resetRatingsDatasetsForTests();
    clearPhimApiCache();
    clearNguonCCache();
    clearArchiveCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    restoreProviderEnv(savedProviderEnv);
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('provider-utils cleans HTML entities, placeholders, durations, release dates, and status labels', () => {
  assert.equal(
    stripHtml('<p>Line &amp; &ldquo;One&rdquo;&#039;s</p><div>Line\t\tTwo<br />Line&#x2013;Three&hellip;</div><ul><li>Item</li></ul>'),
    "Line & “One”'s\nLine Two\nLine–Three…\nItem"
  );
  assert.equal(stripHtml('   <p>&nbsp;</p>  '), null);

  assert.equal(normalizeSynopsis('<p>Đang cập nhật...</p>'), null);
  assert.equal(normalizeSynopsis('<p>Phim chưa có nội dung!</p>'), null);
  assert.equal(normalizeSynopsis('No description.'), null);
  assert.equal(normalizeSynopsis('N/A'), null);
  assert.equal(normalizeSynopsis('<p>Một câu chuyện thật.</p>'), 'Một câu chuyện thật.');

  assert.equal(cleanDurationText('?'), null);
  assert.equal(cleanDurationText('N/A'), null);
  assert.equal(cleanDurationText('Đang cập nhật'), null);
  assert.equal(cleanDurationText('  125   phút  '), '125 phút');

  assert.equal(parseDurationMinutes('125 phút'), 125);
  assert.equal(parseDurationMinutes('0 phút'), null);
  assert.equal(parseDurationMinutes('1200 phút'), null);
  assert.equal(parseDurationSeconds('45 phút/tập'), 2700);

  assert.deepEqual(parseIsoReleaseDate('2026-07-15T00:00:00Z'), {
    releaseDate: '2026-07-15',
    releaseYear: 2026,
    releaseMonth: 7,
    releaseDay: 15,
  });
  assert.deepEqual(parseIsoReleaseDate('2026-05-00T00:00:00Z'), {
    releaseDate: '2026-05',
    releaseYear: 2026,
    releaseMonth: 5,
    releaseDay: null,
  });
  assert.equal(parseIsoReleaseDate('1800-01-01'), null);

  assert.deepEqual(extractDateFromVietnameseText('Khởi chiếu ngày 18/09/2026 tại rạp'), {
    releaseDate: '2026-09-18',
    releaseYear: 2026,
    releaseMonth: 9,
    releaseDay: 18,
  });
  assert.deepEqual(extractDateFromVietnameseText('Dự kiến tháng 11 năm 2026'), {
    releaseDate: '2026-11',
    releaseYear: 2026,
    releaseMonth: 11,
    releaseDay: null,
  });

  assert.equal(formatReleaseLabel({ releaseYear: 2026, releaseMonth: 5 }), 'Tháng 05/2026');
  assert.equal(formatReleaseLabel({ releaseYear: 2026, releaseMonth: null }), 'Năm 2026');
  assert.equal(formatReleaseLabel({ releaseYear: null, releaseMonth: null }), null);

  assert.deepEqual(inferTitleStatus({ rawStatus: 'trailer', episodeCurrent: 'Trailer' }), {
    status: 'upcoming',
    statusLabel: 'Sắp công chiếu',
    isUpcoming: true,
  });
  assert.deepEqual(inferTitleStatus({ rawStatus: 'completed', episodeCurrent: 'Full' }), {
    status: 'completed',
    statusLabel: 'Hoàn tất',
    isUpcoming: false,
  });
  assert.deepEqual(inferTitleStatus({ rawStatus: 'ongoing', episodeCurrent: 'Tập 10' }), {
    status: 'ongoing',
    statusLabel: 'Đang chiếu',
    isUpcoming: false,
  });
});

test('metadata enrichment combines Wikidata precision>=10, Cinemeta fallback, SSRF checks, and detail merging', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalCinemeta = env.cinemetaBaseUrl;
  const originalWikidata = env.wikidataSparqlUrl;

  clearMetadataEnrichmentCache();
  env.cinemetaBaseUrl = 'https://cinemeta.test';
  env.wikidataSparqlUrl = 'https://wikidata.test/sparql';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  let wikidataRequests = 0;
  let cinemetaRequests = 0;

  globalThis.fetch = async (url, init) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'wikidata.test') {
      wikidataRequests += 1;
      assert.equal(init?.headers?.['User-Agent'], 'MoviePlatformCatalog/1.0');
      const sparql = parsed.searchParams.get('query') || '';
      if (sparql.includes('wdt:P345')) {
        return jsonResponse({
          results: {
            bindings: [
              {
                imdb: { value: 'tt2000001' },
                date: { value: '2026-08-20T00:00:00Z' },
                precision: { value: '11' },
              },
              {
                imdb: { value: 'tt2000001' },
                date: { value: '2026-06-12T00:00:00Z' },
                precision: { value: '11' },
              },
              {
                imdb: { value: 'tt2000002' },
                date: { value: '+2026-04-00T00:00:00Z' },
                precision: { value: '10' },
              },
            ],
          },
        });
      }
      if (sparql.includes('wdt:P4983')) {
        return jsonResponse({
          results: {
            bindings: [
              {
                tmdb: { value: '9001' },
                date: { value: '2027-02-00T00:00:00Z' },
                precision: { value: '10' },
              },
            ],
          },
        });
      }
      return jsonResponse({ results: { bindings: [] } });
    }

    if (parsed.hostname === 'cinemeta.test') {
      cinemetaRequests += 1;
      if (parsed.pathname === '/meta/movie/tt2000003.json') {
        return jsonResponse({
          meta: {
            description: '<p>Cinemeta official synopsis</p>',
            released: '2026-11-05T00:00:00.000Z',
            runtime: '118 min',
            awards: 'Won 1 Oscar',
            director: ['Director One'],
            cast: ['Star A', 'Star B'],
            writer: ['Writer X'],
            ageRating: 'PG-13',
            imdbRating: '7.8',
          },
        });
      }
      return jsonResponse({}, 404);
    }

    return jsonResponse({}, 404);
  };

  try {
    const batch = await fetchWikidataReleaseDatesBatch([
      { imdbId: 'tt2000001', type: 'movie' },
      { imdbId: 'tt2000002', type: 'movie' },
      { tmdbId: '9001', type: 'series' },
    ]);
    assert.equal(batch.byImdb.get('tt2000001').releaseDate, '2026-06-12');
    assert.equal(batch.byImdb.get('tt2000001').releaseMonth, 6);
    assert.equal(batch.byImdb.get('tt2000002').releaseDate, '2026-04');
    assert.equal(batch.byImdb.get('tt2000002').releaseDay, null);
    assert.equal(batch.byTmdbTv.get('9001').releaseDate, '2027-02');

    const cinemeta = await fetchCinemetaMetadata('tt2000003', 'movie');
    assert.equal(cinemeta.description, 'Cinemeta official synopsis');
    assert.equal(cinemeta.releaseDate, '2026-11-05');
    assert.equal(cinemeta.durationMinutes, 118);
    assert.equal(cinemeta.durationText, '118 phút');
    assert.equal(cinemeta.awards, 'Won 1 Oscar');
    assert.deepEqual(cinemeta.writers, ['Writer X']);
    assert.equal(cinemeta.ageRating, 'PG-13');

    const inputItems = [
      { slug: 'wd-item', imdbId: 'tt2000001', type: 'movie', releaseYear: 2025, synopsis: null },
      { slug: 'cm-item', imdbId: 'tt2000003', type: 'movie', releaseYear: 2025, synopsis: null },
    ];
    const enrichedList = await enrichItemsWithReleaseDates(inputItems, {
      includeCinemetaFallback: true,
      cinemetaLimit: 10,
    });
    assert.equal(inputItems[0].releaseMonth, undefined);
    assert.equal(enrichedList[0].releaseDate, '2026-06-12');
    assert.equal(enrichedList[0].releaseYear, 2026);
    assert.equal(enrichedList[0].releaseLabel, 'Tháng 06/2026');
    assert.equal(enrichedList[1].releaseDate, '2026-11-05');
    assert.equal(enrichedList[1].synopsis, 'Cinemeta official synopsis');
    assert.equal(enrichedList[1].durationMinutes, 118);

    const detailFromShowtimes = await enrichTitleDetailMetadata({
      slug: 'showtimes-item',
      type: 'movie',
      synopsis: 'Mô tả gốc',
      showtimes: 'Khởi chiếu ngày 24/12/2026',
      imdbId: 'tt2000003',
      actors: ['Diễn viên Việt'],
      directors: [],
      writers: [],
    });
    assert.equal(detailFromShowtimes.synopsis, 'Mô tả gốc');
    assert.equal(detailFromShowtimes.releaseDate, '2026-12-24');
    assert.equal(detailFromShowtimes.releaseLabel, 'Tháng 12/2026');
    assert.deepEqual(detailFromShowtimes.actors, ['Diễn viên Việt']);
    assert.deepEqual(detailFromShowtimes.directors, ['Director One']);
    assert.deepEqual(detailFromShowtimes.writers, ['Writer X']);
    assert.equal(detailFromShowtimes.awards, 'Won 1 Oscar');

    env.cinemetaBaseUrl = 'http://127.0.0.1:9999';
    env.wikidataSparqlUrl = 'http://169.254.169.254/sparql';
    clearMetadataEnrichmentCache();
    const blockedCinemeta = await fetchCinemetaMetadata('tt2000003', 'movie');
    const blockedWikidata = await fetchWikidataReleaseDatesBatch([{ imdbId: 'tt2000001', type: 'movie' }]);
    assert.equal(blockedCinemeta, null);
    assert.equal(blockedWikidata.byImdb.size, 0);
    assert.ok(wikidataRequests >= 2);
    assert.ok(cinemetaRequests >= 1);
  } finally {
    clearMetadataEnrichmentCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.cinemetaBaseUrl = originalCinemeta;
    env.wikidataSparqlUrl = originalWikidata;
  }
});
test('home upcoming rail, hero hydration, upcoming catalog grouping/filtering, release schedule, and detail enrichment', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const originalCinemeta = env.cinemetaBaseUrl;
  const originalWikidata = env.wikidataSparqlUrl;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  env.hasDatabaseUrl = false;
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = 'https://nguonc.test';
  env.archiveBaseUrl = 'https://archive.test';
  env.cinemetaBaseUrl = 'https://cinemeta.test';
  env.wikidataSparqlUrl = 'https://wikidata.test/sparql';

  clearPhimApiCache();
  clearNguonCCache();
  clearArchiveCache();
  clearAggregatorCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname === '/danh-sach/phim-moi-cap-nhat-v3') {
        return jsonResponse({
          items: [
            {
              slug: 'hero-no-synopsis',
              name: 'Hero No Synopsis',
              type: 'single',
              year: 2026,
              modified: { time: '2026-11-28T10:00:00.000Z' },
            },
          ],
          pagination: { totalItems: 1 },
        });
      }
      if (parsed.pathname === '/v1/api/danh-sach/phim-sap-chieu') {
        const page = Number(parsed.searchParams.get('page') || '1');
        if (page === 1) {
          return jsonResponse({
            data: {
              items: [
                {
                  slug: 'up-2026-may',
                  name: 'Upcoming May 2026',
                  type: 'single',
                  year: 2026,
                  imdb: { id: 'tt3000001' },
                },
                {
                  slug: 'up-2026-oct',
                  name: 'Upcoming Oct 2026',
                  type: 'single',
                  year: 2026,
                  imdb: { id: 'tt3000002' },
                },
                {
                  slug: 'up-2027-unknown-month',
                  name: 'Upcoming 2027 No Month',
                  type: 'series',
                  year: 2027,
                },
                {
                  slug: 'up-unknown-year',
                  name: 'Upcoming Unknown Year',
                  type: 'single',
                },
              ],
              params: { pagination: { totalItems: 4 } },
            },
          });
        }
        return jsonResponse({ data: { items: [], params: { pagination: { totalItems: 4 } } } });
      }
      if (parsed.pathname === '/v1/api/danh-sach/phim-bo') {
        return jsonResponse({
          data: {
            items: [{ slug: 'ongoing-series-1', name: 'Ongoing Series 1', type: 'series', episode_current: 'Tập 5' }],
            params: { pagination: { totalItems: 1 } },
          },
        });
      }
      if (parsed.pathname === '/phim/hero-no-synopsis') {
        return jsonResponse({
          status: true,
          movie: {
            slug: 'hero-no-synopsis',
            name: 'Hero No Synopsis',
            type: 'single',
            content: '<p>Hydrated hero description</p>',
            time: '110 phút',
            status: 'completed',
          },
          episodes: [],
        });
      }
      if (parsed.pathname === '/phim/phimapi-empty-synopsis') {
        return jsonResponse({
          status: true,
          movie: {
            slug: 'phimapi-empty-synopsis',
            name: 'PhimAPI Empty Synopsis',
            type: 'single',
            content: 'Đang cập nhật',
            imdb: { id: 'tt3000001' },
          },
          episodes: [],
        });
      }
      if (parsed.pathname === '/the-loai' || parsed.pathname === '/quoc-gia') {
        return jsonResponse([]);
      }
      return jsonResponse({ data: { items: [] } }, parsed.pathname.startsWith('/phim/') ? 404 : 200);
    }

    if (parsed.hostname === 'nguonc.test') {
      if (parsed.pathname === '/api/film/phimapi-empty-synopsis') {
        return jsonResponse({
          status: 'success',
          movie: {
            slug: 'phimapi-empty-synopsis',
            name: 'PhimAPI Empty Synopsis',
            description: '<p>Mô tả tiếng Việt từ NguonC</p>',
            casts: 'Diễn viên NguonC',
            director: 'Đạo diễn NguonC',
          },
        });
      }
      return jsonResponse({ status: 'success', items: [] });
    }

    if (parsed.hostname === 'wikidata.test') {
      return jsonResponse({
        results: {
          bindings: [
            {
              imdb: { value: 'tt3000001' },
              date: { value: '2026-05-14T00:00:00Z' },
              precision: { value: '11' },
            },
          ],
        },
      });
    }

    if (parsed.hostname === 'cinemeta.test') {
      if (parsed.pathname === '/meta/movie/tt3000002.json') {
        return jsonResponse({
          meta: {
            description: 'Cinemeta Oct synopsis',
            released: '2026-10-02T00:00:00.000Z',
            runtime: '132 min',
          },
        });
      }
      return jsonResponse({}, 404);
    }

    if (parsed.hostname === 'archive.test') {
      return jsonResponse({ response: { numFound: 0, docs: [] } });
    }

    return jsonResponse({}, 404);
  };

  try {
    const home = await getAggregatedHomeCatalog();
    assert.equal(home.featured.slug, 'hero-no-synopsis');
    assert.equal(home.featured.synopsis, 'Hydrated hero description');
    assert.equal(home.featured.durationMinutes, 110);
    assert.equal(home.rails[0].key, 'latest');
    assert.equal(home.rails[1].key, 'upcoming');
    assert.equal(home.rails[1].items[0].slug, 'up-2027-unknown-month');
    assert.equal(home.rails[1].items[1].slug, 'up-2026-oct');

    const latestUpcoming = await getAggregatedLatestTitles({ source: 'phimapi', category: 'upcoming' });
    assert.equal(latestUpcoming.items.find((i) => i.slug === 'up-2026-may').releaseMonth, 5);

    const upcomingAll = await getAggregatedUpcomingCatalog({ page: 1, limit: 10 });
    assert.equal(upcomingAll.total, 4);
    assert.deepEqual(upcomingAll.availableYears, [2027, 2026]);
    assert.deepEqual(
      upcomingAll.groups.map((g) => g.key),
      ['2027-00', '2026-10', '2026-05', 'unknown']
    );
    assert.equal(upcomingAll.groups[0].label, 'Năm 2027 · Chưa rõ tháng');
    assert.equal(upcomingAll.groups[1].label, 'Tháng 10/2026');
    assert.equal(upcomingAll.groups[3].label, 'Đang cập nhật lịch chiếu');

    const filteredMonth = await getAggregatedUpcomingCatalog({ year: 2026, month: 5, page: 1, limit: 10 });
    assert.equal(filteredMonth.total, 1);
    assert.equal(filteredMonth.items[0].slug, 'up-2026-may');
    assert.deepEqual(filteredMonth.availableYears, [2027, 2026]);
    assert.equal(filteredMonth.availableMonths.length, 3);

    await assert.rejects(
      () => getAggregatedUpcomingCatalog({ year: 1800 }),
      (err) => err instanceof HttpError && err.statusCode === 400
    );
    await assert.rejects(
      () => getAggregatedUpcomingCatalog({ month: 13 }),
      (err) => err instanceof HttpError && err.statusCode === 400
    );

    const groupedEmpty = buildUpcomingGroups([]);
    assert.deepEqual(groupedEmpty, { groups: [], availableYears: [], availableMonths: [] });

    const schedule = await getReleaseSchedule();
    assert.equal(schedule.days.length, 7);
    assert.equal(schedule.upcomingTotal, 4);
    assert.equal(schedule.upcomingGroups.length, 4);
    assert.deepEqual(schedule.availableYears, [2027, 2026]);

    const mergedDetail = await getAggregatedTitleBySlug('phimapi-empty-synopsis');
    assert.equal(mergedDetail.synopsis, 'Mô tả tiếng Việt từ NguonC');
    assert.deepEqual(mergedDetail.actors, ['Diễn viên NguonC']);
    assert.equal(mergedDetail.releaseDate, '2026-05-14');
    assert.equal(mergedDetail.releaseLabel, 'Tháng 05/2026');
  } finally {
    clearPhimApiCache();
    clearNguonCCache();
    clearArchiveCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    restoreProviderEnv(savedProviderEnv);
    env.cinemetaBaseUrl = originalCinemeta;
    env.wikidataSparqlUrl = originalWikidata;
  }
});
test('searchAggregatedTitles filters category (upcoming, top-rated, movies) combined with accent-insensitive q, genre, country, year, sort, and pagination', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const originalCinemeta = env.cinemetaBaseUrl;
  const originalWikidata = env.wikidataSparqlUrl;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  env.hasDatabaseUrl = false;
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = 'https://nguonc.test';
  env.archiveBaseUrl = 'https://archive.test';
  env.cinemetaBaseUrl = '';
  env.wikidataSparqlUrl = '';

  clearPhimApiCache();
  clearNguonCCache();
  clearArchiveCache();
  clearAggregatorCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname === '/v1/api/danh-sach/phim-sap-chieu') {
        const page = Number(parsed.searchParams.get('page') || '1');
        if (page === 1) {
          return jsonResponse({
            data: {
              items: [
                {
                  slug: 'chien-binh-thep',
                  name: 'Chiến Binh Thép',
                  origin_name: 'Steel Warrior',
                  type: 'single',
                  year: 2026,
                  category: [{ slug: 'hanh-dong', name: 'Hành Động' }],
                  country: [{ slug: 'han-quoc', name: 'Hàn Quốc' }],
                  tmdb: { vote_average: 8.6, vote_count: 100 },
                },
                {
                  slug: 'tinh-yeu-mua-ha',
                  name: 'Tình Yêu Mùa Hạ',
                  type: 'single',
                  year: 2026,
                  category: [{ slug: 'tinh-cam', name: 'Tình Cảm' }],
                  country: [{ slug: 'han-quoc', name: 'Hàn Quốc' }],
                },
              ],
              params: { pagination: { totalItems: 2 } },
            },
          });
        }
        return jsonResponse({ data: { items: [], params: { pagination: { totalItems: 2 } } } });
      }
      if (parsed.pathname === '/v1/api/danh-sach/phim-le') {
        return jsonResponse({
          data: {
            items: [
              {
                slug: 'movie-action-vn',
                name: 'Đặc Nhiệm Đêm',
                type: 'single',
                year: 2025,
                category: [{ slug: 'hanh-dong', name: 'Hành Động' }],
                country: [{ slug: 'viet-nam', name: 'Việt Nam' }],
                tmdb: { vote_average: 8.9, vote_count: 250 },
              },
              {
                slug: 'movie-action-us',
                name: 'Đặc Nhiệm Bóng Tối',
                type: 'single',
                year: 2024,
                category: [{ slug: 'hanh-dong', name: 'Hành Động' }],
                country: [{ slug: 'my', name: 'Mỹ' }],
                tmdb: { vote_average: 7.4, vote_count: 120 },
              },
            ],
            params: { pagination: { totalItems: 2 } },
          },
        });
      }
      return jsonResponse({ data: { items: [], params: { pagination: { totalItems: 0 } } } });
    }
    if (parsed.hostname === 'nguonc.test') {
      return jsonResponse({ status: 'success', items: [] });
    }
    if (parsed.hostname === 'archive.test') {
      return jsonResponse({ response: { numFound: 0, docs: [] } });
    }
    return jsonResponse({}, 404);
  };

  try {
    const upcomingMatch = await searchAggregatedTitles({
      q: 'chien binh',
      category: 'upcoming',
      genre: 'hanh-dong',
      country: 'han-quoc',
      year: 2026,
      page: 1,
      limit: 10,
    });
    assert.equal(upcomingMatch.total, 1);
    assert.equal(upcomingMatch.items[0].slug, 'chien-binh-thep');

    const topRatedAction = await searchAggregatedTitles({
      q: 'dac nhiem',
      category: 'top-rated',
      genre: 'hanh-dong',
      sort: 'rating',
      page: 1,
      limit: 1,
    });
    assert.equal(topRatedAction.total, 2);
    assert.equal(topRatedAction.items.length, 1);
    assert.equal(topRatedAction.items[0].slug, 'movie-action-vn');

    const page2 = await searchAggregatedTitles({
      q: 'dac nhiem',
      category: 'movies',
      sort: 'year',
      page: 2,
      limit: 1,
    });
    assert.equal(page2.total, 2);
    assert.equal(page2.items.length, 1);
    assert.equal(page2.items[0].slug, 'movie-action-us');

    await assert.rejects(
      () => searchAggregatedTitles({ category: 'invalid-category' }),
      (err) => err instanceof HttpError && err.statusCode === 400
    );
  } finally {
    clearPhimApiCache();
    clearNguonCCache();
    clearArchiveCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    restoreProviderEnv(savedProviderEnv);
    env.cinemetaBaseUrl = originalCinemeta;
    env.wikidataSparqlUrl = originalWikidata;
  }
});

test('multi-source.aggregator integrates VSMov (Phim4K), PeerTube, and Dailymotion rails, deduplicates vs:, cross-merges with KKPhim, and resolves playback', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSecret = env.playbackSigningSecret;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  const ptUuid = '22222222-2222-4222-8222-222222222222';
  const aiUuid = '33333333-3333-4333-8333-333333333333';
  const odClaimId = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  env.hasDatabaseUrl = false;
  env.playbackSigningSecret = 'test-playback-signing-secret-32-bytes';
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = 'https://nguonc.test';
  env.vsmovBaseUrl = 'https://vsmov.test/api';
  env.archiveBaseUrl = 'https://archive.test';
  env.peerTubeSearchBaseUrl = 'https://sepiasearch.test';
  env.odyseeSearchBaseUrl = 'https://odysee-search.test';
  env.odyseeApiBaseUrl = 'https://odysee-api.test';
  env.dailymotionApiBaseUrl = 'https://dailymotion.test';
  env.cnAiLziBaseUrl = 'https://lzi-agg.test/api.php/provide/vod';
  env.ffzyBaseUrl = 'https://ffzy.test/api.php/provide/vod';
  env.ikunBaseUrl = 'https://ikun.test/api.php/provide/vod';

  clearPhimApiCache();
  clearNguonCCache();
  clearVsmovCache();
  clearMacCmsCache();
  clearArchiveCache();
  clearPeerTubeCache();
  clearDailymotionCache();
  clearAiFilmsCache();
  clearAggregatorCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname === '/danh-sach/phim-moi-cap-nhat-v3') {
        return jsonResponse({
          items: [
            {
              slug: 'shared-vsmov-kk',
              name: 'Phim Chung KKPhim',
              type: 'single',
              modified: { time: '2026-12-10T10:00:00.000Z' },
            },
          ],
          pagination: { totalItems: 1 },
        });
      }
      if (parsed.pathname === '/phim/cross-vsmov-kk') {
        return jsonResponse({
          status: true,
          movie: { slug: 'cross-vsmov-kk', name: 'Cross VSMov KK', type: 'single' },
          episodes: [
            {
              server_name: 'Vietsub #1',
              server_data: [{ slug: 'full', name: 'Full', link_m3u8: 'https://kk.test/cross.m3u8' }],
            },
          ],
        });
      }
      if (parsed.pathname === '/the-loai') return jsonResponse([]);
      if (parsed.pathname === '/quoc-gia') return jsonResponse([]);
      if (parsed.pathname === '/v1/api/tim-kiem') {
        return jsonResponse({ data: { items: [], params: { pagination: { totalItems: 0 } } } });
      }
      return jsonResponse({ data: { items: [], params: { pagination: { totalItems: 0 } } } });
    }
    if (parsed.hostname === 'nguonc.test') {
      return jsonResponse({ status: 'success', items: [] });
    }
    if (parsed.hostname === 'vsmov.test') {
      if (parsed.pathname === '/api/danh-sach/phim-moi-cap-nhat') {
        return jsonResponse({
          status: true,
          pagination: { totalItems: 2 },
          items: [
            {
              slug: 'shared-vsmov-kk',
              name: 'Phim Chung VSMov',
              type: 'single',
              modified: { time: '2026-12-10T09:00:00.000Z' },
              thumb_url: 'https://vsmov.test/shared.jpg',
            },
            {
              slug: 'only-vsmov',
              name: 'Phim Riêng VSMov',
              type: 'single',
              modified: { time: '2026-12-11T10:00:00.000Z' },
              thumb_url: 'https://vsmov.test/only.jpg',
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
              slug: 'only-vsmov',
              name: 'Horizon VSMov Match',
              type: 'single',
              thumb_url: 'https://vsmov.test/only.jpg',
            },
          ],
        });
      }
      if (parsed.pathname === '/api/phim/cross-vsmov-kk') {
        return jsonResponse({
          status: true,
          movie: {
            slug: 'cross-vsmov-kk',
            name: 'Cross VSMov KK',
            type: 'single',
            thumb_url: 'https://vsmov.test/cross.jpg',
          },
          episodes: [
            {
              server_name: 'Thuyết Minh',
              server_data: [
                {
                  name: 'Full',
                  slug: 'tap-full',
                  link_embed: 'https://v9.streamvsmov.com/video/aaaa1111-bbbb-cccc-dddd-eeee22223333',
                },
              ],
            },
          ],
        });
      }
    }
    if (parsed.hostname === 'sepiasearch.test') {
      return jsonResponse({
        total: 2,
        data: [
          {
            uuid: ptUuid,
            name: 'Horizon PeerTube Movie',
            duration: 4200,
            publishedAt: '2026-05-01T00:00:00.000Z',
            thumbnailUrl: 'https://sepiasearch.test/pt.jpg',
            account: { host: 'pt.example.org' },
          },
          {
            uuid: aiUuid,
            name: 'Horizon AI Short Film',
            description: '100% AI generated sci-fi short film',
            category: { id: 2, label: 'Films' },
            duration: 180,
            publishedAt: '2026-06-01T00:00:00.000Z',
            thumbnailUrl: 'https://sepiasearch.test/ai.jpg',
            account: { host: 'pt.example.org' },
          },
        ],
      });
    }
    if (parsed.hostname === 'pt.example.org' && parsed.pathname === `/api/v1/videos/${ptUuid}`) {
      return jsonResponse({
        uuid: ptUuid,
        name: 'Horizon PeerTube Movie',
        duration: 4200,
        streamingPlaylists: [
          { playlistUrl: `https://pt.example.org/hls/${ptUuid}/master.m3u8`, files: [] },
        ],
        files: [],
      });
    }
    if (parsed.hostname === 'pt.example.org' && parsed.pathname === `/api/v1/videos/${aiUuid}`) {
      return jsonResponse({
        uuid: aiUuid,
        name: 'Horizon AI Short Film',
        description: '100% AI generated sci-fi short film',
        duration: 180,
        streamingPlaylists: [
          { playlistUrl: `https://pt.example.org/hls/${aiUuid}/master.m3u8`, files: [] },
        ],
        files: [],
      });
    }
    if (parsed.hostname === 'dailymotion.test') {
      if (parsed.pathname === '/videos') {
        return jsonResponse({
          total: 4,
          list: [
            {
              id: 'x9demo1',
              title: 'Horizon Dailymotion Film',
              duration: 2100,
              thumbnail_720_url: 'https://dm.test/1.jpg',
              created_time: 1767225600,
              language: 'vi',
              country: 'VN',
            },
            {
              id: 'x9demo2',
              title: 'Dailymotion Two',
              duration: 2100,
              thumbnail_720_url: 'https://dm.test/2.jpg',
              created_time: 1767225600,
              language: 'vi',
              country: 'VN',
            },
            {
              id: 'x9demo3',
              title: 'Dailymotion Three',
              duration: 2100,
              thumbnail_720_url: 'https://dm.test/3.jpg',
              created_time: 1767225600,
              language: 'vi',
              country: 'VN',
            },
            {
              id: 'x9demo4',
              title: 'Dailymotion Four',
              duration: 2100,
              thumbnail_720_url: 'https://dm.test/4.jpg',
              created_time: 1767225600,
              language: 'vi',
              country: 'VN',
            },
          ],
        });
      }
      if (parsed.pathname === '/video/x9demo1') {
        return jsonResponse({
          id: 'x9demo1',
          title: 'Horizon Dailymotion Film',
          duration: 2100,
          thumbnail_720_url: 'https://dm.test/1.jpg',
          embed_url: 'https://geo.dailymotion.com/player.html?video=x9demo1',
          created_time: 1767225600,
          language: 'vi',
          country: 'VN',
        });
      }
    }
    if (parsed.hostname === 'odysee-search.test' && parsed.pathname === '/search') {
      return jsonResponse([{ name: 'Horizon-Odysee-AI', claimId: odClaimId }]);
    }
    if (parsed.hostname === 'odysee-api.test' && parsed.pathname === '/api/v1/proxy') {
      if (parsed.searchParams.get('m') === 'resolve') {
        return jsonResponse({
          result: {
            [`lbry://Horizon-Odysee-AI#${odClaimId}`]: {
              claim_id: odClaimId,
              name: 'Horizon-Odysee-AI',
              value: {
                title: 'Horizon Odysee AI Film',
                description: '100% AI generated movie',
                video: { duration: 300, height: 1080 },
                thumbnail: { url: 'https://odysee-cdn.test/h.jpg' },
                release_time: 1767225600,
              },
            },
          },
        });
      }
    }
    if (parsed.hostname === 'lzi-agg.test') {
      return jsonResponse({
        list: [
          {
            vod_id: 99001,
            type_id: 52,
            type_name: 'AI漫剧',
            vod_name: 'Horizon 星河 AI漫剧',
            vod_year: '2026',
            vod_remarks: '更新至第2集',
            vod_pic: 'https://cdn.lzi-agg.test/99001.jpg',
            vod_play_from: 'lzm3u8',
            vod_play_url:
              '第1集$https://cdn.lzi-agg.test/99001/1.m3u8#第2集$https://cdn.lzi-agg.test/99001/2.m3u8',
          },
        ],
      });
    }
    if (parsed.hostname === 'ffzy.test') {
      if (parsed.searchParams.get('ids') === '4001') {
        return jsonResponse({
          list: [
            {
              vod_id: 4001,
              type_id: 6,
              type_name: '动作片',
              vod_name: 'Horizon FeiFan Action',
              vod_sub: 'Horizon FeiFan',
              vod_year: '2026',
              vod_remarks: 'HD',
              vod_pic: 'https://cdn.ffzy.test/4001.jpg',
              vod_play_from: 'ffm3u8',
              vod_play_url: 'HD$https://cdn.ffzy.test/4001/index.m3u8',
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
            vod_name: 'Horizon FeiFan Action',
            vod_sub: 'Horizon FeiFan',
            vod_year: '2026',
            vod_remarks: 'HD',
            vod_pic: 'https://cdn.ffzy.test/4001.jpg',
            vod_time: '2026-12-11 10:00:00',
            vod_play_from: 'ffm3u8',
            vod_play_url: 'HD$https://cdn.ffzy.test/4001/index.m3u8',
          },
        ],
      });
    }
    if (parsed.hostname === 'ikun.test') {
      if (parsed.searchParams.get('ids') === '5001') {
        return jsonResponse({
          list: [
            {
              vod_id: 5001,
              type_id: 13,
              type_name: '国产剧',
              vod_name: 'Horizon iKun Drama',
              vod_sub: 'Horizon iKun',
              vod_year: '2026',
              vod_remarks: '更新至02',
              vod_pic: 'https://cdn.ikun.test/5001.webp',
              vod_play_from: 'ikm3u8',
              vod_play_url:
                '第01集$https://cdn.ikun.test/5001/1.m3u8#第02集$https://cdn.ikun.test/5001/2.m3u8',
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
            vod_name: 'Horizon iKun Drama',
            vod_sub: 'Horizon iKun',
            vod_year: '2026',
            vod_remarks: '更新至02',
            vod_pic: 'https://cdn.ikun.test/5001.webp',
            vod_time: '2026-12-11 11:00:00',
            vod_play_from: 'ikm3u8',
            vod_play_url:
              '第01集$https://cdn.ikun.test/5001/1.m3u8#第02集$https://cdn.ikun.test/5001/2.m3u8',
          },
          {
            vod_id: 5999,
            type_id: 5,
            type_name: '伦理片',
            vod_name: 'Blocked Adult Item',
            vod_year: '2026',
            vod_pic: 'https://cdn.ikun.test/5999.webp',
            vod_play_from: 'ikm3u8',
            vod_play_url: 'HD$https://cdn.ikun.test/5999/index.m3u8',
          },
        ],
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const sources = getCatalogSourcesStatus();
    assert.equal(sources.length, 403);
    assert.deepEqual(
      sources.slice(0, 21).map((s) => ({ key: s.key, label: s.label })),
      [
        { key: 'phimapi', label: 'KKPhim' },
        { key: 'nguonc', label: 'Nguồn C' },
        { key: 'vsmov', label: 'Phim4K' },
        { key: 'suoni', label: 'SuoNi 4K' },
        { key: 'zuid', label: 'ZuiDa 4K' },
        { key: 'sdzy', label: 'ShanDian 4K' },
        { key: 'niuniu', label: 'NiuNiu 4K' },
        { key: 'wujin', label: 'WuJin Netflix' },
        { key: 'rycj', label: 'RuYi Cinema' },
        { key: 'bfzy', label: 'BaoFeng' },
        { key: 'lzi', label: 'LiangZi' },
        { key: 'dytt', label: 'DYTT Cinema' },
        { key: 'modu', label: 'MoDu Anime' },
        { key: 'yzzy', label: 'YouZhi HD' },
        { key: 'hongniu', label: 'HongNiu HD' },
        { key: 'ffzy', label: 'FeiFan' },
        { key: 'ikun', label: 'iKun' },
        { key: 'archive', label: 'Kinh điển quốc tế' },
        { key: 'peertube', label: 'PeerTube' },
        { key: 'dailymotion', label: 'Dailymotion' },
        { key: 'ai', label: 'Phim AI' },
      ]
    );

    const home = await getAggregatedHomeCatalog();
    const latestRail = home.rails.find((r) => r.key === 'latest');
    assert.deepEqual(
      latestRail.items.map((i) => i.slug),
      ['vs:only-vsmov', 'shared-vsmov-kk']
    );
    assert.ok(home.rails.some((r) => r.key === 'ultra-hd' && r.title === 'Phim 4K chọn lọc'));
    assert.ok(home.rails.some((r) => r.key === 'asia' && r.title === 'Điện ảnh Châu Á'));
    assert.ok(home.rails.some((r) => r.key === 'china' && r.title === 'Phim Trung Quốc tuyển chọn'));
    assert.ok(home.rails.some((r) => r.key === 'indie' && r.title === 'Phim độc lập & Phim ngắn'));
    assert.ok(home.rails.some((r) => r.key === 'ai' && r.title === 'Phim AI chọn lọc'));
    const ultraHdRail = home.rails.find((r) => r.key === 'ultra-hd');
    assert.ok(ultraHdRail.items.some((i) => i.source === 'vsmov'));
    const asiaRail = home.rails.find((r) => r.key === 'asia');
    assert.ok(asiaRail.items.some((i) => i.slug === 'ff:4001'));
    const chinaRail = home.rails.find((r) => r.key === 'china');
    assert.ok(chinaRail.items.some((i) => i.slug === 'ik:5001'));
    const indieRail = home.rails.find((r) => r.key === 'indie');
    assert.ok(indieRail.items.some((i) => i.source === 'peertube'));
    assert.ok(indieRail.items.some((i) => i.source === 'dailymotion'));

    const searchAll = await searchAggregatedTitles({ q: 'horizon', source: 'all' });
    assert.ok(searchAll.items.some((i) => i.slug === 'vs:only-vsmov'));
    assert.ok(searchAll.items.some((i) => i.slug === 'ff:4001'));
    assert.ok(searchAll.items.some((i) => i.slug === 'ik:5001'));
    assert.ok(!searchAll.items.some((i) => i.slug === 'ik:5999'));
    assert.ok(searchAll.items.some((i) => i.slug === `pt:pt.example.org~${ptUuid}`));
    assert.ok(searchAll.items.some((i) => i.slug === 'dm:x9demo1'));
    assert.ok(searchAll.items.some((i) => i.slug === `ai:pt~pt.example.org~${aiUuid}`));
    assert.ok(searchAll.items.some((i) => i.slug === `ai:od~${odClaimId}`));

    const aiLatest = await getAggregatedLatestTitles({ source: 'ai', category: 'latest' });
    assert.equal(aiLatest.items[0].slug, `ai:pt~pt.example.org~${aiUuid}`);
    assert.equal(aiLatest.items[1].slug, `ai:od~${odClaimId}`);
    assert.equal(aiLatest.items[2].slug, 'ai:cn~lzi~99001');

    const aiSearch = await searchAggregatedTitles({ q: 'horizon', source: 'ai' });
    assert.equal(aiSearch.items[0].slug, `ai:pt~pt.example.org~${aiUuid}`);

    const cnAiSeries = await searchAggregatedTitles({
      source: 'ai',
      country: 'trung-quoc',
      type: 'series',
    });
    assert.deepEqual(
      cnAiSeries.items.map((item) => item.slug),
      ['ai:cn~lzi~99001']
    );
    const cnAiDetail = await getAggregatedTitleBySlug('ai:cn~lzi~99001');
    assert.equal(cnAiDetail.episodes.length, 2);
    const cnAiSession = await createPlaybackSession({
      user: null,
      episodeId: cnAiDetail.episodes[0].id,
      deviceFingerprint: 'device-1234',
      platform: 'web',
    });
    assert.equal(cnAiSession.streamType, 'hls');

    const vsLatest = await getAggregatedLatestTitles({ source: 'vsmov', category: 'latest' });
    assert.equal(vsLatest.items[0].slug, 'vs:shared-vsmov-kk');

    const crossVs = await getAggregatedTitleBySlug('vs:cross-vsmov-kk');
    assert.equal(crossVs.episodes[0].availableServers[0], 'KKPhim • Vietsub #1');
    const vsSession = await createPlaybackSession({
      user: null,
      episodeId: crossVs.episodes[0].id,
      deviceFingerprint: 'device-1234',
      platform: 'web',
    });
    assert.equal(vsSession.streamType, 'hls');
    assert.ok(
      vsSession.sources.some(
        (s) => /^Máy chủ \d+ · Thuyết minh$/.test(s.serverName) && s.streamType === 'hls'
      )
    );

    const ptDetail = await getAggregatedTitleBySlug(`pt:pt.example.org~${ptUuid}`);
    const ptSession = await createPlaybackSession({
      user: null,
      episodeId: ptDetail.episodes[0].id,
      deviceFingerprint: 'device-1234',
      platform: 'web',
    });
    assert.equal(ptSession.streamType, 'hls');

    const dmDetail = await getAggregatedTitleBySlug('dm:x9demo1');
    const dmSession = await createPlaybackSession({
      user: null,
      episodeId: dmDetail.episodes[0].id,
      deviceFingerprint: 'device-1234',
      platform: 'web',
    });
    assert.equal(dmSession.streamType, 'embed');
    assert.ok(dmSession.manifestUrl.includes('/v1/playback/embed-frame?token='));
    assert.equal(dmSession.directManifestUrl, 'https://geo.dailymotion.com/player.html?video=x9demo1');

    const aiDetail = await getAggregatedTitleBySlug(`ai:pt~pt.example.org~${aiUuid}`);
    assert.equal(aiDetail.source, 'ai');
    assert.equal(aiDetail.sourceLabel, 'Phim AI');
    const aiSession = await createPlaybackSession({
      user: null,
      episodeId: aiDetail.episodes[0].id,
      deviceFingerprint: 'device-1234',
      platform: 'web',
    });
    assert.equal(aiSession.streamType, 'hls');

    const ffLatest = await getAggregatedLatestTitles({ source: 'ffzy', category: 'latest' });
    assert.deepEqual(
      ffLatest.items.map((i) => i.slug),
      ['ff:4001']
    );
    const ffDetail = await getAggregatedTitleBySlug('ff:4001');
    assert.equal(ffDetail.source, 'ffzy');
    const ffSession = await createPlaybackSession({
      user: null,
      episodeId: ffDetail.episodes[0].id,
      deviceFingerprint: 'device-1234',
      platform: 'web',
    });
    assert.equal(ffSession.streamType, 'hls');

    const ikLatest = await getAggregatedLatestTitles({ source: 'ikun', category: 'latest' });
    assert.deepEqual(
      ikLatest.items.map((i) => i.slug),
      ['ik:5001']
    );
    const ikDetail = await getAggregatedTitleBySlug('ik:5001');
    assert.equal(ikDetail.source, 'ikun');
    assert.equal(ikDetail.episodes.length, 2);
    const ikSession = await createPlaybackSession({
      user: null,
      episodeId: ikDetail.episodes[0].id,
      deviceFingerprint: 'device-1234',
      platform: 'web',
    });
    assert.equal(ikSession.streamType, 'hls');
  } finally {
    clearPhimApiCache();
    clearNguonCCache();
    clearVsmovCache();
    clearMacCmsCache();
    clearArchiveCache();
    clearPeerTubeCache();
    clearDailymotionCache();
    clearAiFilmsCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.playbackSigningSecret = originalSecret;
    restoreProviderEnv(savedProviderEnv);
  }
});

test('multi-source.aggregator aggregates vietnam, international, multi-source theaters, 4K rails, slug routing & search', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSecret = env.playbackSigningSecret;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  env.hasDatabaseUrl = false;
  env.playbackSigningSecret = 'test-playback-signing-secret-32-bytes';
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = 'https://nguonc.test';
  env.vsmovBaseUrl = 'https://vsmov.test/api';
  env.archiveBaseUrl = 'https://archive.test';
  env.suoniBaseUrl = 'https://suoni.test/api.php/provide/vod';
  env.zuidBaseUrl = 'https://zuid.test/api.php/provide/vod';
  env.sdzyBaseUrl = 'https://sdzy.test/api.php/provide/vod';
  env.rycjBaseUrl = 'https://rycj.test/api.php/provide/vod';

  clearPhimApiCache();
  clearNguonCCache();
  clearVsmovCache();
  clearMacCmsCache();
  clearArchiveCache();
  clearPeerTubeCache();
  clearDailymotionCache();
  clearAiFilmsCache();
  clearAggregatorCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);

    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname === '/danh-sach/phim-moi-cap-nhat-v3') {
        return jsonResponse({
          items: [
            {
              slug: 'kk-latest-1',
              name: 'KK Latest 1',
              type: 'single',
              modified: { time: '2026-12-14T10:00:00.000Z' },
            },
          ],
          pagination: { totalItems: 1 },
        });
      }
      if (parsed.pathname === '/v1/api/danh-sach/phim-chieu-rap') {
        return jsonResponse({
          data: {
            items: [
              {
                slug: 'kk-theater-1',
                name: 'Phim Rạp KK 1',
                type: 'single',
                chieurap: true,
              },
            ],
            params: { pagination: { totalItems: 1 } },
          },
        });
      }
      if (parsed.pathname === '/v1/api/quoc-gia/viet-nam') {
        return jsonResponse({
          data: {
            items: [
              {
                slug: 'vn-shared',
                name: 'Mai KKPhim',
                type: 'single',
                country: [{ slug: 'viet-nam', name: 'Việt Nam' }],
                modified: { time: '2026-12-13T10:00:00.000Z' },
              },
            ],
            params: { pagination: { totalItems: 1 } },
          },
        });
      }
      if (parsed.pathname === '/v1/api/quoc-gia/au-my') {
        return jsonResponse({
          data: {
            items: [
              {
                slug: 'intl-shared',
                name: 'Dune KKPhim',
                type: 'single',
                country: [{ slug: 'au-my', name: 'Âu Mỹ' }],
              },
            ],
            params: { pagination: { totalItems: 1 } },
          },
        });
      }
      if (parsed.pathname === '/v1/api/quoc-gia/han-quoc') {
        return jsonResponse({
          data: {
            items: [
              {
                slug: 'kr-drama-1',
                name: 'Seoul Signal',
                type: 'series',
                country: [{ slug: 'han-quoc', name: 'Hàn Quốc' }],
              },
            ],
            params: { pagination: { totalItems: 1 } },
          },
        });
      }
      if (parsed.pathname === '/v1/api/tim-kiem') {
        return jsonResponse({ data: { items: [], params: { pagination: { totalItems: 0 } } } });
      }
      if (parsed.pathname === '/the-loai' || parsed.pathname === '/quoc-gia') {
        return jsonResponse([]);
      }
      return jsonResponse({ data: { items: [], params: { pagination: { totalItems: 0 } } } });
    }

    if (parsed.hostname === 'nguonc.test') {
      if (parsed.pathname === '/api/films/quoc-gia/viet-nam') {
        return jsonResponse({
          status: 'success',
          paginate: { total_items: 2 },
          items: [
            {
              slug: 'vn-shared',
              name: 'Mai NguonC',
              modified: '2026-12-12T10:00:00.000Z',
            },
            {
              slug: 'vn-nc-only',
              name: 'Đất Rừng NguonC',
              modified: '2026-12-14T12:00:00.000Z',
            },
          ],
        });
      }
      if (parsed.pathname === '/api/films/quoc-gia/my') {
        return jsonResponse({
          status: 'success',
          paginate: { total_items: 1 },
          items: [
            {
              slug: 'us-nc-hit',
              name: 'Oppenheimer NguonC',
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
          paginate: { total_items: 1 },
          items: [
            {
              slug: 'us-galaxy-nc',
              name: 'Galaxy Mission NC',
              category: {
                4: { group: { name: 'Quốc gia' }, list: [{ name: 'Mỹ', slug: 'my' }] },
              },
            },
          ],
        });
      }
      return jsonResponse({ status: 'success', items: [] });
    }

    if (parsed.hostname === 'vsmov.test') {
      if (parsed.pathname === '/api/quoc-gia/viet-nam') {
        return jsonResponse({
          status: true,
          pagination: { totalItems: 1 },
          items: [
            {
              slug: 'vn-vsmov-only',
              name: 'Lật Mặt 4K',
              type: 'single',
              modified: { time: '2026-12-14T08:00:00.000Z' },
            },
          ],
        });
      }
      if (parsed.pathname === '/api/quoc-gia/au-my') {
        return jsonResponse({
          status: true,
          pagination: { totalItems: 1 },
          items: [
            {
              slug: 'intl-shared',
              name: 'Dune VSMov',
              type: 'single',
            },
            {
              slug: 'us-vs-only',
              name: 'Interstellar VSMov',
              type: 'single',
            },
          ],
        });
      }
      if (parsed.pathname === '/api/danh-sach/phim-le') {
        return jsonResponse({
          status: true,
          pagination: { totalItems: 1 },
          items: [
            {
              slug: 'vs-theater-movie',
              name: 'Phim Lẻ VSMov',
              type: 'single',
            },
          ],
        });
      }
      if (parsed.pathname === '/api/danh-sach/phim-moi-cap-nhat') {
        return jsonResponse({ status: true, pagination: { totalItems: 0 }, items: [] });
      }
      return jsonResponse({}, 404);
    }

    if (parsed.hostname === 'archive.test') {
      return jsonResponse({
        response: {
          numFound: 1,
          docs: [
            {
              identifier: 'Intl_Classic_Archive',
              title: 'Intl Classic Archive',
              year: 1962,
              avg_rating: 4.5,
              num_reviews: 40,
            },
          ],
        },
      });
    }

    if (parsed.hostname === 'suoni.test') {
      if (parsed.searchParams.get('ids') === '62001') {
        return jsonResponse({
          list: [
            {
              vod_id: 62001,
              type_id: 62,
              type_name: '4K电影',
              vod_name: 'Galaxy SuoNi 4K',
              vod_area: '美国',
              vod_remarks: '4K',
              vod_pic: 'https://cdn.suoni.test/62001.jpg',
              vod_play_from: 'snm3u8',
              vod_play_url: '4K$https://cdn.suoni.test/62001/master.m3u8',
            },
          ],
        });
      }
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: 62001,
            type_id: 62,
            type_name: '4K电影',
            vod_name: 'Galaxy SuoNi 4K',
            vod_area: '美国',
            vod_remarks: '4K',
            vod_pic: 'https://cdn.suoni.test/62001.jpg',
            vod_play_from: 'snm3u8',
            vod_play_url: '4K$https://cdn.suoni.test/62001/master.m3u8',
          },
        ],
      });
    }

    if (parsed.hostname === 'zuid.test') {
      if (parsed.searchParams.get('ids') === '71001') {
        return jsonResponse({
          list: [
            {
              vod_id: 71001,
              type_id: 71,
              type_name: 'Netflix电影',
              vod_name: 'Galaxy ZuiDa Netflix',
              vod_area: '美国',
              vod_remarks: '4K',
              vod_pic: 'https://cdn.zuid.test/71001.jpg',
              vod_play_from: 'zdm3u8',
              vod_play_url: '4K$https://cdn.zuid.test/71001/master.m3u8',
            },
          ],
        });
      }
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: 71001,
            type_id: 71,
            type_name: 'Netflix电影',
            vod_name: 'Galaxy ZuiDa Netflix',
            vod_area: '美国',
            vod_remarks: '4K',
            vod_pic: 'https://cdn.zuid.test/71001.jpg',
            vod_play_from: 'zdm3u8',
            vod_play_url: '4K$https://cdn.zuid.test/71001/master.m3u8',
          },
        ],
      });
    }

    if (parsed.hostname === 'sdzy.test') {
      if (parsed.searchParams.get('ids') === '62002') {
        return jsonResponse({
          list: [
            {
              vod_id: 62002,
              type_id: 62,
              type_name: '4K电影',
              vod_name: 'Galaxy ShanDian 4K',
              vod_area: '欧美',
              vod_remarks: '4K',
              vod_pic: 'https://cdn.sdzy.test/62002.jpg',
              vod_play_from: 'sdm3u8',
              vod_play_url: '4K$https://cdn.sdzy.test/62002/master.m3u8',
            },
          ],
        });
      }
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: 62002,
            type_id: 62,
            type_name: '4K电影',
            vod_name: 'Galaxy ShanDian 4K',
            vod_area: '欧美',
            vod_remarks: '4K',
            vod_pic: 'https://cdn.sdzy.test/62002.jpg',
            vod_play_from: 'sdm3u8',
            vod_play_url: '4K$https://cdn.sdzy.test/62002/master.m3u8',
          },
        ],
      });
    }

    if (parsed.hostname === 'rycj.test') {
      if (parsed.searchParams.get('ids') === '90001') {
        return jsonResponse({
          list: [
            {
              vod_id: 90001,
              type_id: 6,
              type_name: '动作片',
              vod_name: 'Galaxy RuYi Cinema',
              vod_area: '法国',
              vod_remarks: 'HD',
              vod_pic: 'https://cdn.rycj.test/90001.jpg',
              vod_play_from: 'rym3u8',
              vod_play_url: 'HD$https://cdn.rycj.test/90001/master.m3u8',
            },
          ],
        });
      }
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: 90001,
            type_id: 6,
            type_name: '动作片',
            vod_name: 'Galaxy RuYi Cinema',
            vod_area: '法国',
            vod_remarks: 'HD',
            vod_pic: 'https://cdn.rycj.test/90001.jpg',
            vod_play_from: 'rym3u8',
            vod_play_url: 'HD$https://cdn.rycj.test/90001/master.m3u8',
          },
        ],
      });
    }

    return jsonResponse({}, 404);
  };

  try {
    const statuses = getCatalogSourcesStatus();
    const byKey = new Map(statuses.map((s) => [s.key, s]));
    assert.equal(byKey.get('suoni').available, true);
    assert.equal(byKey.get('zuid').available, true);
    assert.equal(byKey.get('sdzy').available, true);
    assert.equal(byKey.get('rycj').available, true);
    assert.equal(byKey.get('ffzy').available, false);

    const vietnamCat = await getAggregatedLatestTitles({ category: 'vietnam', page: 1, limit: 12 });
    assert.deepEqual(
      vietnamCat.items.map((item) => item.slug),
      ['nc:vn-nc-only', 'vs:vn-vsmov-only', 'vn-shared']
    );
    assert.equal(vietnamCat.items.find((item) => item.slug === 'vn-shared').source, 'phimapi');

    const intlCat = await getAggregatedLatestTitles({ category: 'international', page: 1, limit: 12 });
    const intlSlugs = intlCat.items.map((item) => item.slug);
    assert.ok(intlSlugs.includes('intl-shared'));
    assert.ok(!intlSlugs.includes('vs:intl-shared'));
    assert.ok(intlSlugs.includes('kr-drama-1'));
    assert.ok(intlSlugs.includes('nc:us-nc-hit'));
    assert.ok(intlSlugs.includes('vs:us-vs-only'));
    assert.ok(intlSlugs.includes('sn:62001'));
    assert.ok(intlSlugs.includes('zd:71001'));
    assert.ok(intlSlugs.includes('ry:90001'));
    assert.ok(intlSlugs.includes('ia:Intl_Classic_Archive'));

    const theatersCat = await getAggregatedLatestTitles({ category: 'theaters', page: 1, limit: 12 });
    assert.equal(theatersCat.items[0].slug, 'kk-theater-1');
    assert.ok(theatersCat.items.some((item) => item.slug === 'sn:62001'));
    assert.ok(theatersCat.items.some((item) => item.slug === 'zd:71001'));
    assert.ok(theatersCat.items.some((item) => item.slug === 'ry:90001'));
    assert.ok(theatersCat.items.some((item) => item.slug === 'vs:vs-theater-movie'));

    const home = await getAggregatedHomeCatalog();
    const railSummary = home.rails.map((r) => ({ key: r.key, title: r.title }));
    assert.ok(railSummary.some((r) => r.key === 'theaters' && r.title === 'Phim chiếu rạp'));
    assert.ok(railSummary.some((r) => r.key === 'vietnam' && r.title === 'Phim Việt Nam'));
    assert.ok(
      railSummary.some((r) => r.key === 'international' && r.title === 'Phim quốc tế chọn lọc')
    );
    assert.ok(railSummary.some((r) => r.key === 'ultra-hd' && r.title === 'Phim 4K chọn lọc'));
    assert.ok(railSummary.some((r) => r.key === 'asia' && r.title === 'Điện ảnh Châu Á'));
    const ultraHdItems = home.rails.find((r) => r.key === 'ultra-hd').items;
    assert.ok(ultraHdItems.some((item) => item.slug === 'sn:62001'));
    assert.ok(ultraHdItems.some((item) => item.slug === 'zd:71001'));
    assert.ok(ultraHdItems.some((item) => item.source === 'sdzy'));
    const asiaItems = home.rails.find((r) => r.key === 'asia').items;
    assert.ok(asiaItems.some((item) => item.slug === 'ry:90001'));

    const snDetail = await getAggregatedTitleBySlug('sn:62001');
    assert.equal(snDetail.quality, '4K');
    const snSession = await createPlaybackSession({
      user: null,
      episodeId: snDetail.episodes[0].id,
      deviceFingerprint: 'device-4k',
      platform: 'windows',
    });
    assert.equal(snSession.streamType, 'hls');
    assert.equal(resolveAnyLiveEpisodeById(snDetail.episodes[0].id).maxResolution, '2160p');

    const zdDetail = await getAggregatedTitleBySlug('zd:71001');
    assert.equal(zdDetail.source, 'zuid');
    const sdDetail = await getAggregatedTitleBySlug('sd:62002');
    assert.equal(sdDetail.source, 'sdzy');
    const ryDetail = await getAggregatedTitleBySlug('ry:90001');
    assert.equal(ryDetail.source, 'rycj');

    const suoniSearch = await searchAggregatedTitles({ q: 'Galaxy', source: 'suoni' });
    assert.deepEqual(
      suoniSearch.items.map((item) => item.slug),
      ['sn:62001']
    );

    const vsmovCountrySearch = await searchAggregatedTitles({
      source: 'vsmov',
      country: 'viet-nam',
    });
    assert.deepEqual(
      vsmovCountrySearch.items.map((item) => item.slug),
      ['vs:vn-vsmov-only']
    );

    const searchAllGalaxy = await searchAggregatedTitles({
      q: 'Galaxy',
      country: 'au-my',
      source: 'all',
      limit: 20,
    });
    const allSlugs = searchAllGalaxy.items.map((item) => item.slug);
    assert.ok(allSlugs.includes('nc:us-galaxy-nc'));
    assert.ok(allSlugs.includes('sn:62001'));
    assert.ok(allSlugs.includes('zd:71001'));
    assert.ok(allSlugs.includes('sd:62002'));
  } finally {
    clearPhimApiCache();
    clearNguonCCache();
    clearVsmovCache();
    clearMacCmsCache();
    clearArchiveCache();
    clearPeerTubeCache();
    clearDailymotionCache();
    clearAiFilmsCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.playbackSigningSecret = originalSecret;
    restoreProviderEnv(savedProviderEnv);
  }
});

test('searchTitles and listLatestTitles support vietnam and international categories without 400 validation errors', async () => {
  const originalFetch = globalThis.fetch;
  const originalHasDb = env.hasDatabaseUrl;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  env.hasDatabaseUrl = false;
  env.phimApiBaseUrl = 'https://phimapi.test';

  clearPhimApiCache();
  clearAggregatorCache();

  globalThis.fetch = async (url) => {
    const parsed = new URL(String(url));
    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname === '/v1/api/quoc-gia/viet-nam') {
        return jsonResponse({
          data: {
            items: [
              {
                slug: 'dao-pho-va-piano',
                name: 'Đào, Phở và Piano',
                type: 'single',
                year: 2024,
                country: [{ slug: 'viet-nam', name: 'Việt Nam' }],
              },
            ],
            params: { pagination: { totalItems: 1 } },
          },
        });
      }
      if (parsed.pathname === '/v1/api/quoc-gia/au-my') {
        return jsonResponse({
          data: {
            items: [
              {
                slug: 'dune-part-two',
                name: 'Dune: Part Two',
                type: 'single',
                year: 2024,
                country: [{ slug: 'au-my', name: 'Âu Mỹ' }],
              },
            ],
            params: { pagination: { totalItems: 1 } },
          },
        });
      }
      if (parsed.pathname === '/v1/api/quoc-gia/han-quoc') {
        return jsonResponse({
          data: {
            items: [
              {
                slug: 'exhuma-vn',
                name: 'Exhuma: Quật Mộ Trùng Ma',
                type: 'single',
                year: 2024,
                country: [{ slug: 'han-quoc', name: 'Hàn Quốc' }],
              },
            ],
            params: { pagination: { totalItems: 1 } },
          },
        });
      }
      if (parsed.pathname === '/the-loai' || parsed.pathname === '/quoc-gia') {
        return jsonResponse([]);
      }
      return jsonResponse({ data: { items: [], params: { pagination: { totalItems: 0 } } } });
    }
    return jsonResponse({}, 404);
  };

  try {
    const vnSearch = await searchTitles({ category: 'vietnam', limit: 10 });
    assert.deepEqual(
      vnSearch.items.map((item) => item.slug),
      ['dao-pho-va-piano']
    );

    const intlSearch = await searchTitles({ category: 'international', limit: 10 });
    const intlSearchSlugs = intlSearch.items.map((item) => item.slug);
    assert.ok(intlSearchSlugs.includes('dune-part-two'));
    assert.ok(intlSearchSlugs.includes('exhuma-vn'));

    env.hasDatabaseUrl = true;
    const vnLatest = await listLatestTitles({ category: 'vietnam', page: 1, limit: 10 });
    assert.deepEqual(
      vnLatest.items.map((item) => item.slug),
      ['dao-pho-va-piano']
    );

    const intlLatest = await listLatestTitles({ category: 'international', page: 1, limit: 10 });
    const intlLatestSlugs = intlLatest.items.map((item) => item.slug);
    assert.ok(intlLatestSlugs.includes('dune-part-two'));
    assert.ok(intlLatestSlugs.includes('exhuma-vn'));
  } finally {
    clearPhimApiCache();
    clearAggregatorCache();
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    restoreProviderEnv(savedProviderEnv);
  }
});

test('multi-source aggregator integrates 8 new MacCMS10 providers, animation MoDu mix, and YouZhi AI end-to-end', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  env.hasDatabaseUrl = false;
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.niuniuBaseUrl = 'https://niuniu.test/api.php/provide/vod';
  env.wujinBaseUrl = 'https://wujin.test/api.php/provide/vod';
  env.bfzyBaseUrl = 'https://bfzy.test/api.php/provide/vod';
  env.lziBaseUrl = 'https://lzi.test/api.php/provide/vod';
  env.dyttBaseUrl = 'https://dytt.test/api.php/provide/vod';
  env.moduBaseUrl = 'https://modu.test/api.php/provide/vod';
  env.yzzyBaseUrl = 'https://yzzy.test/inc/apijson.php';
  env.hongniuBaseUrl = 'https://hongniu.test/api.php/provide/vod';
  env.cnAiYzzyBaseUrl = 'https://yzzy.test/inc/apijson.php';

  clearPhimApiCache();
  clearMacCmsCache();
  clearAiFilmsCache();
  clearAggregatorCache();

  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  const providerFixtures = {
    'niuniu.test': { vodId: 9101, typeId: 62, name: 'NiuNiu 4K Cinema', area: '美国', remarks: '4K' },
    'wujin.test': { vodId: 9102, typeId: 60, name: 'WuJin Netflix Hit', area: '英国', remarks: 'HD' },
    'bfzy.test': { vodId: 9103, typeId: 21, name: 'BaoFeng Action', area: '韩国', remarks: 'HD' },
    'lzi.test': { vodId: 9104, typeId: 6, name: 'LiangZi Feature', area: '日本', remarks: 'HD' },
    'dytt.test': { vodId: 9105, typeId: 6, name: 'DYTT Premiere', area: '法国', remarks: 'HD' },
    'modu.test': { vodId: 9106, typeId: 2, name: 'MoDu Anime Hit', area: '日本', remarks: 'HD' },
    'yzzy.test': { vodId: 9107, typeId: 5, name: 'YouZhi Action', area: '美国', remarks: 'HD' },
    'hongniu.test': { vodId: 9108, typeId: 5, name: 'HongNiu Hit', area: '韩国', remarks: 'HD' },
  };

  globalThis.fetch = async (url) => {
    const parsed = new URL(String(url));
    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname === '/the-loai' || parsed.pathname === '/quoc-gia') {
        return jsonResponse([]);
      }
      if (parsed.pathname === '/v1/api/danh-sach/hoat-hinh') {
        return jsonResponse({
          data: {
            APP_DOMAIN_CDN_IMAGE: 'https://img.phimapi.test',
            items: [
              {
                slug: 'kk-anime-1',
                name: 'KK Anime Priority',
                type: 'hoathinh',
                poster_url: 'kk-anime.jpg',
                year: 2026,
              },
            ],
            params: { pagination: { totalItems: 1 } },
          },
        });
      }
      return jsonResponse({ data: { items: [], params: { pagination: { totalItems: 0 } } } });
    }

    const fixture = providerFixtures[parsed.hostname];
    if (fixture) {
      const ids = parsed.searchParams.get('ids');
      const tParam = parsed.searchParams.get('t');
      if (parsed.hostname === 'yzzy.test' && tParam === '117') {
        return jsonResponse({
          total: 1,
          list: [
            {
              vod_id: 9199,
              type_id: 117,
              type_name: 'AI漫剧',
              vod_name: 'YouZhi AI Saga',
              vod_remarks: 'AI漫剧',
              vod_pic: 'https://cdn.yzzy.test/9199.jpg',
              vod_play_from: 'yzm3u8',
              vod_play_url: 'HD$https://cdn.yzzy.test/9199/master.m3u8',
            },
          ],
        });
      }
      if (ids === '9199' && parsed.hostname === 'yzzy.test') {
        return jsonResponse({
          list: [
            {
              vod_id: 9199,
              type_id: 117,
              type_name: 'AI漫剧',
              vod_name: 'YouZhi AI Saga',
              vod_remarks: 'AI漫剧',
              vod_pic: 'https://cdn.yzzy.test/9199.jpg',
              vod_play_from: 'yzm3u8',
              vod_play_url: 'HD$https://cdn.yzzy.test/9199/master.m3u8',
            },
          ],
        });
      }
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: fixture.vodId,
            type_id: fixture.typeId,
            type_name: fixture.name,
            vod_name: fixture.name,
            vod_area: fixture.area,
            vod_remarks: fixture.remarks,
            vod_pic: `https://cdn.${parsed.hostname}/${fixture.vodId}.jpg`,
            vod_play_from: 'm3u8',
            vod_play_url: `HD$https://cdn.${parsed.hostname}/${fixture.vodId}/master.m3u8`,
          },
        ],
      });
    }

    return jsonResponse({}, 404);
  };

  try {
    const sources = getCatalogSourcesStatus();
    const byKey = new Map(sources.map((s) => [s.key, s]));
    for (const key of ['niuniu', 'wujin', 'bfzy', 'lzi', 'dytt', 'modu', 'yzzy', 'hongniu', 'ai']) {
      assert.equal(byKey.get(key)?.available, true, `Expected ${key} available`);
    }

    const home = await getAggregatedHomeCatalog();
    const expectedRails = [
      ['ultra-hd', 'Phim 4K chọn lọc'],
      ['china', 'Phim Trung Quốc tuyển chọn'],
      ['asia', 'Điện ảnh Châu Á'],
      ['animation', 'Hoạt hình & Anime'],
    ];
    for (const [key, title] of expectedRails) {
      assert.ok(
        home.rails.some((r) => r.key === key && r.title === title),
        `Missing rail ${key} -> ${title}`
      );
    }
    const ultraHdSources = new Set(home.rails.find((r) => r.key === 'ultra-hd').items.map((i) => i.source));
    assert.ok(ultraHdSources.has('niuniu'));
    assert.ok(ultraHdSources.has('yzzy'));
    const chinaSources = new Set(home.rails.find((r) => r.key === 'china').items.map((i) => i.source));
    assert.ok(chinaSources.has('lzi'));
    assert.ok(chinaSources.has('hongniu'));
    const asiaSources = new Set(home.rails.find((r) => r.key === 'asia').items.map((i) => i.source));
    assert.ok(asiaSources.has('wujin'));
    assert.ok(asiaSources.has('bfzy'));
    assert.ok(asiaSources.has('dytt'));
    const animSources = new Set(home.rails.find((r) => r.key === 'animation').items.map((i) => i.source));
    assert.ok(animSources.has('modu'));

    const animLatest = await getAggregatedLatestTitles({
      source: 'all',
      category: 'animation',
      page: 1,
      limit: 20,
    });
    assert.equal(animLatest.items[0].slug, 'kk-anime-1');
    assert.ok(animLatest.items.some((item) => item.slug === 'md:9106'));

    const aiLatest = await getAggregatedLatestTitles({ source: 'ai', page: 1, limit: 10 });
    assert.ok(aiLatest.items.some((item) => item.slug === 'ai:cn~yzzy~9199'));

    const nnDetail = await getAggregatedTitleBySlug('nn:9101');
    assert.equal(nnDetail.source, 'niuniu');
    assert.equal(resolveAnyLiveEpisodeById(nnDetail.episodes[0].id).manifestUrl, 'https://cdn.niuniu.test/9101/master.m3u8');

    const yzAiDetail = await getAggregatedTitleBySlug('ai:cn~yzzy~9199');
    assert.equal(yzAiDetail.source, 'ai');
    assert.ok(resolveAnyLiveEpisodeById(yzAiDetail.episodes[0].id).manifestUrl.includes('/9199/master.m3u8'));

    const searchAll = await searchAggregatedTitles({ q: 'Action', source: 'all', limit: 20 });
    const searchSlugs = searchAll.items.map((item) => item.slug);
    assert.ok(searchSlugs.includes('bf:9103'));
    assert.ok(searchSlugs.includes('yz:9107'));
  } finally {
    clearPhimApiCache();
    clearMacCmsCache();
    clearAiFilmsCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    restoreProviderEnv(savedProviderEnv);
  }
});

test('getAggregatedHomeCatalog deduplicates concurrent fetches and jsonCompressionMiddleware gzips large JSON', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  clearPhimApiCache();
  clearNguonCCache();
  clearArchiveCache();
  clearMacCmsCache();
  clearAiFilmsCache();
  clearAggregatorCache();
  env.hasDatabaseUrl = false;
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = 'https://nguonc.test';
  env.archiveBaseUrl = 'https://archive.test';

  let phimLatestCalls = 0;
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
  globalThis.fetch = async (url) => {
    const parsed = new URL(String(url));
    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname.includes('phim-moi-cap-nhat')) {
        phimLatestCalls += 1;
        await new Promise((r) => setTimeout(r, 40));
        return jsonResponse({
          status: true,
          pathImage: 'https://img.phimapi.com/',
          items: [
            {
              _id: 'phim-coalesce-1',
              slug: 'phim-coalesce-1',
              name: 'Coalesce Movie',
              type: 'single',
              poster_url: 'poster.jpg',
              year: 2026,
            },
          ],
        });
      }
      return jsonResponse({ status: true, data: { items: [] } });
    }
    if (parsed.hostname === 'nguonc.test') {
      return jsonResponse({ status: 'success', items: [] });
    }
    if (parsed.hostname === 'archive.test') {
      return jsonResponse({ response: { numFound: 0, docs: [] } });
    }
    return jsonResponse({}, 404);
  };

  try {
    const [res1, res2, res3] = await Promise.all([
      getAggregatedHomeCatalog(),
      getAggregatedHomeCatalog(),
      getAggregatedHomeCatalog(),
    ]);
    assert.equal(phimLatestCalls, 1);
    assert.strictEqual(res1, res2);
    assert.strictEqual(res2, res3);
  } finally {
    clearPhimApiCache();
    clearMacCmsCache();
    clearAiFilmsCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    restoreProviderEnv(savedProviderEnv);
  }

  const runMiddleware = (body, acceptEncoding = 'gzip, deflate') =>
    new Promise((resolve) => {
      const headers = new Map();
      let sentBody = null;
      let usedGzip = false;
      const req = {
        method: 'GET',
        headers: { 'accept-encoding': acceptEncoding },
        app: { get: () => undefined },
      };
      const res = {
        headersSent: false,
        setHeader(k, v) {
          headers.set(k.toLowerCase(), String(v));
        },
        removeHeader(k) {
          headers.delete(k.toLowerCase());
        },
        vary(v) {
          headers.set('vary', v);
        },
        json(payload) {
          sentBody = payload;
          resolve({ usedGzip: headers.get('content-encoding') === 'gzip', headers, sentBody });
          return this;
        },
        end(buf) {
          usedGzip = headers.get('content-encoding') === 'gzip';
          sentBody = buf;
          resolve({ usedGzip, headers, sentBody });
        },
      };
      jsonCompressionMiddleware(req, res, () => {
        res.json(body);
      });
    });

  const smallRes = await runMiddleware({ ok: true });
  assert.equal(smallRes.usedGzip, false);
  const smallParsed = Buffer.isBuffer(smallRes.sentBody)
    ? JSON.parse(smallRes.sentBody.toString('utf8'))
    : smallRes.sentBody;
  assert.deepEqual(smallParsed, { ok: true });

  const largePayload = { items: Array.from({ length: 120 }, (_, i) => ({ id: i, title: `Item ${i}` })) };
  const largeRes = await runMiddleware(largePayload);
  assert.equal(largeRes.usedGzip, true);
  assert.equal(largeRes.headers.get('content-encoding'), 'gzip');
  const unzipped = JSON.parse(zlib.gunzipSync(largeRes.sentBody).toString('utf8'));
  assert.deepEqual(unzipped, largePayload);
});

test('multi-source.aggregator exposes all 403 sources and routes hgyx, okzy, pt_blender, ia_noir, and dm_phimle', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  env.hasDatabaseUrl = false;
  env.hgyxBaseUrl = 'https://hgyx.test/api.php/provide/vod';
  env.okzyBaseUrl = 'https://okzy.test/api.php/provide/vod';
  env.peerTubeSearchBaseUrl = 'https://sepiasearch.test';
  env.archiveBaseUrl = 'https://archive.test';
  env.dailymotionApiBaseUrl = 'https://dailymotion.test';

  clearMacCmsCache();
  clearPeerTubeCache();
  clearArchiveCache();
  clearDailymotionCache();
  clearAggregatorCache();

  const ptUuid = '12121212-3434-4567-89ab-121212121212';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  globalThis.fetch = async (url) => {
    const parsed = new URL(String(url));
    if (parsed.hostname === 'hgyx.test') {
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: 1001,
            type_id: 1,
            type_name: '动作片',
            vod_name: 'HGYX Galaxy Hit',
            vod_year: '2026',
            vod_remarks: 'HD',
            vod_pic: 'https://cdn.hgyx.test/1001.jpg',
            vod_play_from: 'hgm3u8',
            vod_play_url: 'HD$https://cdn.hgyx.test/1001/index.m3u8',
          },
        ],
      });
    }
    if (parsed.hostname === 'okzy.test') {
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: 2002,
            type_id: 62,
            type_name: '4K电影',
            vod_name: 'OKZY 4K Galaxy',
            vod_year: '2026',
            vod_remarks: '4K',
            vod_pic: 'https://cdn.okzy.test/2002.jpg',
            vod_play_from: 'okm3u8',
            vod_play_url: '4K$https://cdn.okzy.test/2002/master.m3u8',
          },
        ],
      });
    }
    if (parsed.hostname === 'video.blender.org' && parsed.pathname === '/api/v1/videos') {
      return jsonResponse({
        total: 1,
        data: [
          {
            uuid: ptUuid,
            name: 'Blender Galaxy Open Movie',
            duration: 900,
            publishedAt: '2025-05-01T00:00:00.000Z',
            thumbnailPath: '/static/thumbnails/blender.jpg',
          },
        ],
      });
    }
    if (parsed.hostname === 'archive.test' && parsed.pathname === '/advancedsearch.php') {
      return jsonResponse({
        response: {
          numFound: 1,
          docs: [
            {
              identifier: 'Detour_1945_Noir',
              title: 'Detour Galaxy Noir',
              year: '1945',
              description: 'Film noir classic',
            },
          ],
        },
      });
    }
    if (
      parsed.hostname === 'dailymotion.test' &&
      parsed.pathname === '/user/phimle.dailymotion/videos'
    ) {
      return jsonResponse({
        has_more: true,
        list: [
          {
            id: 'x9phim1',
            title: 'Phim Lẻ Galaxy',
            duration: 3600,
            thumbnail_720_url: 'https://img.dm.test/x9phim1.jpg',
            created_time: 1767225600,
            country: 'VN',
            language: 'vi',
          },
        ],
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const sources = getCatalogSourcesStatus();
    assert.equal(sources.length, 403);
    assert.equal(new Set(sources.map((s) => s.key)).size, 403);
    const byKey = new Map(sources.map((s) => [s.key, s]));
    for (const key of ['hgyx', 'okzy', 'pt_blender', 'ia_noir', 'dm_phimle']) {
      assert.equal(byKey.get(key)?.available, true, `Expected ${key} available`);
    }
    assert.equal(byKey.get('lovedan')?.available, false);

    const hgLatest = await getAggregatedLatestTitles({ source: 'hgyx' });
    assert.equal(hgLatest.items[0].slug, 'hg:1001');
    assert.equal(hgLatest.items[0].source, 'hgyx');

    const okLatest = await getAggregatedLatestTitles({ source: 'okzy' });
    assert.equal(okLatest.items[0].slug, 'ok:2002');
    assert.equal(okLatest.items[0].quality, '4K');

    const ptLatest = await getAggregatedLatestTitles({ source: 'pt_blender' });
    assert.equal(ptLatest.items[0].slug, `pt:video.blender.org~${ptUuid}`);
    assert.equal(
      ptLatest.items[0].posterUrl,
      'https://video.blender.org/static/thumbnails/blender.jpg'
    );
    assert.equal(ptLatest.items[0].source, 'pt_blender');

    const iaLatest = await getAggregatedLatestTitles({ source: 'ia_noir' });
    assert.equal(iaLatest.items[0].slug, 'ia:Detour_1945_Noir');
    assert.equal(iaLatest.items[0].source, 'ia_noir');

    const dmLatest = await getAggregatedLatestTitles({ source: 'dm_phimle' });
    assert.equal(dmLatest.items[0].slug, 'dm:x9phim1');
    assert.equal(dmLatest.items[0].source, 'dm_phimle');

    const hgSearch = await searchAggregatedTitles({ source: 'hgyx', q: 'Galaxy' });
    assert.equal(hgSearch.items[0].slug, 'hg:1001');

    const okSearch = await searchAggregatedTitles({ source: 'okzy', q: 'Galaxy' });
    assert.equal(okSearch.items[0].slug, 'ok:2002');

    const ptSearch = await searchAggregatedTitles({ source: 'pt_blender', q: 'Galaxy' });
    assert.equal(ptSearch.items[0].slug, `pt:video.blender.org~${ptUuid}`);
    assert.deepEqual(
      (await searchAggregatedTitles({ source: 'pt_blender', type: 'series' })).items,
      []
    );

    const iaSearch = await searchAggregatedTitles({ source: 'ia_noir', q: 'Galaxy' });
    assert.equal(iaSearch.items[0].slug, 'ia:Detour_1945_Noir');
    assert.deepEqual(
      (await searchAggregatedTitles({ source: 'ia_noir', type: 'series' })).items,
      []
    );

    const dmSearch = await searchAggregatedTitles({ source: 'dm_phimle', q: 'Galaxy' });
    assert.equal(dmSearch.items[0].slug, 'dm:x9phim1');
    assert.deepEqual(
      (await searchAggregatedTitles({ source: 'dm_phimle', type: 'series' })).items,
      []
    );
  } finally {
    clearMacCmsCache();
    clearPeerTubeCache();
    clearArchiveCache();
    clearDailymotionCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    restoreProviderEnv(savedProviderEnv);
  }
});

test('multi-source.aggregator wires 47 new sources, 44 merged genres, source=all genre routing, and webm range playback', async () => {
  const { getLiveEpisodeSubtitles, proxyHlsRequest } = await import(
    '../../modules/playback/playback.service.js'
  );
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSecret = env.playbackSigningSecret;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  env.hasDatabaseUrl = false;
  env.playbackSigningSecret = 'test-playback-signing-secret-32-bytes';
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = 'https://nguonc.test';
  env.vsmovBaseUrl = 'https://vsmov.test/api';
  env.archiveBaseUrl = 'https://archive.test';
  env.peerTubeSearchBaseUrl = 'https://sepiasearch.test';
  env.odyseeApiBaseUrl = 'https://odysee.test';
  env.vimeoApiBaseUrl = 'https://vimeo.test/api/v2';
  env.nasaApiBaseUrl = 'https://nasa.test';
  env.wikimediaApiBaseUrl = 'https://commons.test/w/api.php';
  env.acfunBaseUrl = 'https://acfun-gen.test';
  env.jisuBaseUrl = 'https://jisu.test/api.php/provide/vod';
  env.iqiyiBaseUrl = 'https://iqiyi.test/api.php/provide/vod';
  env.cnAiLziBaseUrl = 'https://lzi-ai.test/api.php/provide/vod';

  clearPhimApiCache();
  clearNguonCCache();
  clearVsmovCache();
  clearMacCmsCache();
  clearArchiveCache();
  clearPeerTubeCache();
  clearAiFilmsCache();
  clearAggregatorCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  const claimId = '2222333344445555666677778888999900001111';
  const ptUuid = '44444444-4444-4444-8444-444444444444';
  const kk26Genres = [
    { slug: 'hanh-dong', name: 'Hành Động' },
    { slug: 'mien-tay', name: 'Miền Tây' },
    { slug: 'tre-em', name: 'Trẻ Em' },
    { slug: 'lich-su', name: 'Lịch Sử' },
    { slug: 'co-trang', name: 'Cổ Trang' },
    { slug: 'chien-tranh', name: 'Chiến Tranh' },
    { slug: 'vien-tuong', name: 'Viễn Tưởng' },
    { slug: 'kinh-di', name: 'Kinh Dị' },
    { slug: 'tai-lieu', name: 'Tài Liệu' },
    { slug: 'bi-an', name: 'Bí Ẩn' },
    { slug: 'phim-18', name: 'Phim 18+' },
    { slug: 'tinh-cam', name: 'Tình Cảm' },
    { slug: 'tam-ly', name: 'Tâm Lý' },
    { slug: 'the-thao', name: 'Thể Thao' },
    { slug: 'phieu-luu', name: 'Phiêu Lưu' },
    { slug: 'am-nhac', name: 'Âm Nhạc' },
    { slug: 'gia-dinh', name: 'Gia Đình' },
    { slug: 'hoc-duong', name: 'Học Đường' },
    { slug: 'hai-huoc', name: 'Hài Hước' },
    { slug: 'hinh-su', name: 'Hình Sự' },
    { slug: 'vo-thuat', name: 'Võ Thuật' },
    { slug: 'khoa-hoc', name: 'Khoa Học' },
    { slug: 'than-thoai', name: 'Thần Thoại' },
    { slug: 'chinh-kich', name: 'Chính Kịch' },
    { slug: 'kinh-dien', name: 'Kinh Điển' },
    { slug: 'phim-ngan', name: 'Phim Ngắn' },
  ];

  let phimDetailCalls = 0;

  globalThis.fetch = async (url, init = {}) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname === '/the-loai') return jsonResponse(kk26Genres);
      if (parsed.pathname === '/quoc-gia') return jsonResponse([]);
      if (parsed.pathname === '/danh-sach/phim-moi-cap-nhat-v3') {
        return jsonResponse({
          items: [{ slug: 'kk-home-1', name: 'KK Home', type: 'single' }],
          pagination: { totalItems: 1 },
        });
      }
      if (parsed.pathname === '/v1/api/the-loai/khoa-hoc') {
        return jsonResponse({
          data: {
            items: [
              {
                slug: 'kk-cosmos-doc',
                name: 'KK Cosmos Doc',
                type: 'single',
                category: [{ slug: 'khoa-hoc', name: 'Khoa Học' }],
              },
            ],
          },
        });
      }
      if (parsed.pathname === '/v1/api/tim-kiem') {
        return jsonResponse({
          data: {
            items: [
              {
                slug: 'kk-action-match',
                name: 'Galaxy Action Match',
                type: 'single',
                category: [{ slug: 'hanh-dong', name: 'Hành Động' }],
              },
              {
                slug: 'kk-empty-genres',
                name: 'Galaxy Missing Genres',
                type: 'single',
                category: [],
              },
            ],
          },
        });
      }
      if (parsed.pathname.startsWith('/phim/')) {
        phimDetailCalls += 1;
      }
      return jsonResponse({ data: { items: [] } });
    }

    if (parsed.hostname === 'nguonc.test') {
      return jsonResponse({ status: 'success', items: [] });
    }

    if (parsed.hostname === 'vsmov.test') {
      return jsonResponse({ status: true, items: [] });
    }

    if (parsed.hostname === 'archive.test' && parsed.pathname === '/advancedsearch.php') {
      const qParam = parsed.searchParams.get('q') || '';
      if (qParam.includes('collection:(nasa)')) {
        return jsonResponse({
          response: {
            numFound: 1,
            docs: [{ identifier: 'IA_NASA_Apollo', title: 'IA NASA Apollo', year: '1969' }],
          },
        });
      }
      return jsonResponse({
        response: {
          numFound: 1,
          docs: [{ identifier: 'IA_Classic_Film', title: 'IA Classic Film', year: '1948' }],
        },
      });
    }

    if (parsed.hostname === 'sepiasearch.test') {
      return jsonResponse({
        total: 1,
        data: [
          {
            uuid: ptUuid,
            name: 'Indie PeerTube Film',
            duration: 2400,
            thumbnailUrl: 'https://sepiasearch.test/pt.jpg',
            account: { host: 'pt.test' },
          },
        ],
      });
    }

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
                  name: 'Odysee-Doc',
                  value: {
                    title: 'Odysee Doc Film',
                    video: { duration: 1500, height: 1080 },
                    thumbnail: { url: 'https://cdn.odysee.test/doc.jpg' },
                  },
                },
              ],
            },
          });
        }
        return jsonResponse({
          result: {
            total_items: 1,
            items: [
              {
                claim_id: claimId,
                name: 'Odysee-Doc',
                value: {
                  title: 'Odysee Doc Film',
                  video: { duration: 1500, height: 1080 },
                  thumbnail: { url: 'https://cdn.odysee.test/doc.jpg' },
                },
              },
            ],
          },
        });
      }
      if (m === 'get') return jsonResponse({ result: {} });
    }

    if (parsed.hostname === 'vimeo.test') {
      if (parsed.pathname === '/api/v2/channel/staffpicks/videos.json') {
        return jsonResponse([
          {
            id: 55667788,
            title: 'Vimeo Staff Indie',
            duration: 600,
            height: 1080,
            thumbnail_large: 'https://i.vimeocdn.test/55667788.jpg',
            embed_privacy: 'anywhere',
          },
        ]);
      }
      if (parsed.pathname === '/api/v2/video/55667788.json') {
        return jsonResponse([
          {
            id: 55667788,
            title: 'Vimeo Staff Indie',
            duration: 600,
            height: 1080,
            thumbnail_large: 'https://i.vimeocdn.test/55667788.jpg',
            embed_privacy: 'anywhere',
          },
        ]);
      }
    }

    if (parsed.hostname === 'nasa.test' && parsed.pathname === '/search') {
      return jsonResponse({
        collection: {
          items: [
            {
              href: 'https://images-assets.nasa.gov/video/NASA_Webb_1/collection.json',
              data: [{ nasa_id: 'NASA_Webb_1', title: 'James Webb Deep Field' }],
              links: [{ rel: 'preview', href: 'https://images-assets.nasa.gov/video/NASA_Webb_1/t.jpg' }],
            },
          ],
        },
      });
    }
    if (parsed.hostname === 'images-assets.nasa.gov') {
      return jsonResponse(['https://images-assets.nasa.gov/video/NASA_Webb_1/webb~large.mp4']);
    }

    if (parsed.hostname === 'commons.test' && parsed.pathname === '/w/api.php') {
      if (parsed.searchParams.get('pageids') === '990011') {
        return jsonResponse({
          query: {
            pages: {
              990011: {
                pageid: 990011,
                title: 'File:Silent_Classic.webm',
                videoinfo: [
                  {
                    url: 'https://upload.commons.test/silent.webm',
                    thumburl: 'https://upload.commons.test/silent.jpg',
                    mime: 'video/webm',
                    duration: 360,
                  },
                ],
              },
            },
          },
        });
      }
      return jsonResponse({
        query: {
          pages: {
            990011: {
              pageid: 990011,
              title: 'File:Silent_Classic.webm',
              videoinfo: [
                {
                  url: 'https://upload.commons.test/silent.webm',
                  thumburl: 'https://upload.commons.test/silent.jpg',
                  mime: 'video/webm',
                  duration: 360,
                },
              ],
            },
          },
        },
      });
    }

    if (parsed.hostname === 'upload.commons.test' && parsed.pathname === '/silent.webm') {
      return new Response(Buffer.from('webm-bytes'), {
        status: 200,
        headers: { 'content-type': 'video/webm' },
      });
    }

    if (parsed.hostname === 'acfun-gen.test') {
      if (parsed.pathname === '/rest/pc-direct/search/video') {
        return jsonResponse({
          videoList: [
            {
              contentId: 66554433,
              title: 'AcFun Film',
              playDuration: '04:00',
              coverUrl: 'https://cdn.acfun.test/66554433.jpg',
            },
          ],
        });
      }
      if (parsed.pathname === '/v/ac66554433') {
        const videoInfo = {
          title: 'AcFun Film',
          coverUrl: 'https://cdn.acfun.test/66554433.jpg',
          currentVideoInfo: {
            durationMillis: 240000,
            ksPlayJson: JSON.stringify({
              adaptationSet: [
                {
                  representation: [{ qualityLabel: '1080P', url: 'https://video.acfun.test/66554433.m3u8' }],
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

    if (parsed.hostname === 'lzi-ai.test') {
      return jsonResponse({
        list: [
          {
            vod_id: 77001,
            type_id: 52,
            type_name: 'AI漫剧',
            vod_name: 'AI Donghua Film',
            vod_pic: 'https://cdn.lzi-ai.test/77001.jpg',
            vod_play_from: 'lzm3u8',
            vod_play_url: 'HD$https://cdn.lzi-ai.test/77001/index.m3u8',
          },
        ],
      });
    }

    return jsonResponse({}, 404);
  };

  try {
    const statuses = getCatalogSourcesStatus();
    assert.equal(statuses.length, 403);
    assert.equal(new Set(statuses.map((s) => s.key)).size, 403);
    const statusMap = new Map(statuses.map((s) => [s.key, s]));
    for (const key of [
      'jisu',
      'iqiyi',
      'ia_nasa',
      'ia_movies',
      'ia_sheep',
      'odysee',
      'od_reddirt',
      'vimeo',
      'vm_doc',
      'nasa',
      'nasa_webb',
      'wikimedia',
      'wm_doc',
      'acfun',
      'ac_anime',
    ]) {
      assert.equal(statusMap.get(key)?.available, true, `Expected ${key} available`);
    }

    const home = await getAggregatedHomeCatalog();
    assert.equal(home.genres.length, 44);
    assert.equal(new Set(home.genres.map((g) => g.slug)).size, 44);

    const aiByGenre = await searchAggregatedTitles({ genre: 'phim-ai', source: 'all' });
    assert.ok(aiByGenre.items.some((i) => i.slug === 'ai:cn~lzi~77001'));

    const indieByGenre = await searchAggregatedTitles({ genre: 'phim-doc-lap', source: 'all' });
    const indieSlugs = indieByGenre.items.map((i) => i.slug);
    assert.ok(indieSlugs.includes(`pt:pt.test~${ptUuid}`));
    assert.ok(indieSlugs.includes('vm:55667788'));
    assert.ok(indieSlugs.includes(`od:${claimId}`));

    const spaceByGenre = await searchAggregatedTitles({ genre: 'vu-tru-khoa-hoc', source: 'all' });
    const spaceSlugs = spaceByGenre.items.map((i) => i.slug);
    assert.ok(spaceSlugs.includes('ns:NASA_Webb_1'));
    assert.ok(spaceSlugs.includes('ia:IA_NASA_Apollo'));
    assert.ok(spaceSlugs.includes('kk-cosmos-doc'));

    const classicByGenre = await searchAggregatedTitles({ genre: 'kinh-dien', source: 'all' });
    const classicSlugs = classicByGenre.items.map((i) => i.slug);
    assert.ok(classicSlugs.includes('ia:IA_Classic_Film'));
    assert.ok(classicSlugs.includes('wm:990011'));

    const docByGenre = await searchAggregatedTitles({ genre: 'tai-lieu', source: 'all' });
    const docSlugs = docByGenre.items.map((i) => i.slug);
    assert.ok(docSlugs.includes('ns:NASA_Webb_1'));
    assert.ok(docSlugs.includes(`od:${claimId}`));

    const keywordGenreStrict = await searchAggregatedTitles({
      q: 'Galaxy',
      genre: 'hanh-dong',
      source: 'all',
    });
    assert.ok(keywordGenreStrict.items.some((i) => i.slug === 'kk-action-match'));
    assert.ok(!keywordGenreStrict.items.some((i) => i.slug === 'kk-empty-genres'));

    const wmDetail = await getAggregatedTitleBySlug('wm:990011');
    assert.ok(resolveAnyLiveEpisodeById(wmDetail.episodes[0].id));
    const vmDetail = await getAggregatedTitleBySlug('vm:55667788');
    assert.ok(resolveAnyLiveEpisodeById(vmDetail.episodes[0].id));
    const odDetail = await getAggregatedTitleBySlug(`od:${claimId}`);
    assert.ok(resolveAnyLiveEpisodeById(odDetail.episodes[0].id));
    const nsDetail = await getAggregatedTitleBySlug('ns:NASA_Webb_1');
    assert.ok(resolveAnyLiveEpisodeById(nsDetail.episodes[0].id));
    const acDetail = await getAggregatedTitleBySlug('ac:66554433');
    assert.ok(resolveAnyLiveEpisodeById(acDetail.episodes[0].id));

    const webmToken = signHlsProxyToken({
      url: 'https://upload.commons.test/silent.webm',
      sessionId: 'sess-webm',
      episodeId: wmDetail.episodes[0].id,
      maxResolution: '720p',
    });
    const proxiedWebm = await proxyHlsRequest({ token: webmToken });
    assert.equal(proxiedWebm.acceptRanges, 'bytes');

    phimDetailCalls = 0;
    for (const epId of [
      wmDetail.episodes[0].id,
      vmDetail.episodes[0].id,
      odDetail.episodes[0].id,
      nsDetail.episodes[0].id,
      acDetail.episodes[0].id,
    ]) {
      await getLiveEpisodeSubtitles(epId);
    }
    assert.equal(phimDetailCalls, 0);
  } finally {
    clearPhimApiCache();
    clearNguonCCache();
    clearVsmovCache();
    clearMacCmsCache();
    clearArchiveCache();
    clearPeerTubeCache();
    clearAiFilmsCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.playbackSigningSecret = originalSecret;
    restoreProviderEnv(savedProviderEnv);
  }
});

test('multi-source.aggregator wires 403 sources, lazy Bilibili playback proxy for web & windows, and Chinese search routing', async () => {
  const { clearBilibiliCache } = await import('./bilibili.live.js');
  const { getLiveEpisodeSubtitles } = await import('../../modules/playback/playback.service.js');
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSecret = env.playbackSigningSecret;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  env.hasDatabaseUrl = false;
  env.playbackSigningSecret = 'test-playback-signing-secret-32-bytes';
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.bilibiliApiBaseUrl = 'https://bili.test';
  env.changzhangBaseUrl = 'https://changzhang.test/api.php/provide/vod';
  env.jijiBaseUrl = 'https://jiji.test/api.php/provide/vod';
  env.zy360BaseUrl = 'https://zy360.test/api.php/provide/vod';
  env.archiveBaseUrl = 'https://archive.test';
  env.dailymotionApiBaseUrl = 'https://dailymotion.test';
  env.acfunBaseUrl = 'https://acfun-gen.test';

  clearPhimApiCache();
  clearBilibiliCache();
  clearMacCmsCache();
  clearArchiveCache();
  clearDailymotionCache();
  clearAggregatorCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  let playUrlCallCount = 0;
  let phimDetailCalls = 0;

  globalThis.fetch = async (url) => {
    const parsed = new URL(String(url));
    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname.startsWith('/phim/')) {
        phimDetailCalls += 1;
      }
      return jsonResponse({ data: { items: [] } });
    }
    if (parsed.hostname === 'bili.test') {
      if (parsed.pathname === '/x/frontend/finger/spi') {
        return jsonResponse({ code: 0, data: { b_3: 'b3-ok', b_4: 'b4-ok' } });
      }
      if (parsed.pathname === '/pgc/season/index/result') {
        const styleId = parsed.searchParams.get('style_id');
        return jsonResponse({
          code: 0,
          data: {
            total: 1,
            list: [
              {
                season_id: styleId === '10081' ? 91081 : 90001,
                title: styleId === '10081' ? 'Ancient Costume CN' : 'Chinese Drama Showcase',
                cover: 'http://i0.hdslb.com/bfs/bangumi/cn.jpg',
                is_finish: 1,
                index_show: '全24集',
                first_ep: { ep_id: 50001 },
              },
            ],
          },
        });
      }
      if (parsed.pathname === '/pgc/view/web/season') {
        return jsonResponse({
          code: 0,
          result: {
            season_id: 90001,
            type: 5,
            title: 'Chinese Drama Showcase',
            cover: 'http://i0.hdslb.com/bfs/bangumi/cn.jpg',
            publish: { is_finish: 1, pub_time: '2026-01-10 00:00:00' },
            episodes: [
              { id: 50001, cid: 88001, bvid: 'BV1cnEp00001', title: '1', duration: 2400000, badge_type: 0 },
            ],
          },
        });
      }
      if (parsed.pathname === '/pgc/player/web/playurl') {
        playUrlCallCount += 1;
        return jsonResponse({
          code: 0,
          result: {
            durl: [{ url: 'https://upos.bilivideo.test/drama_ep1.mp4' }],
          },
        });
      }
    }

    if (parsed.hostname === 'changzhang.test') {
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: 7101,
            type_id: 201,
            type_name: '国产剧',
            vod_name: 'ChangZhang CN Drama',
            vod_area: '中国大陆',
            vod_remarks: 'HD',
            vod_pic: 'https://cdn.changzhang.test/7101.webp',
            vod_play_from: 'czm3u8',
            vod_play_url: 'HD$https://cdn.changzhang.test/7101/index.m3u8',
          },
        ],
      });
    }

    if (parsed.hostname === 'archive.test' && parsed.pathname === '/advancedsearch.php') {
      return jsonResponse({
        response: {
          numFound: 1,
          docs: [{ identifier: 'Kung_Fu_Master_HK', title: 'Kung Fu Master HK', year: '1978' }],
        },
      });
    }

    return jsonResponse({}, 404);
  };

  try {
    const statuses = getCatalogSourcesStatus();
    assert.equal(statuses.length, 403);
    assert.equal(new Set(statuses.map((s) => s.key)).size, 403);
    const statusMap = new Map(statuses.map((s) => [s.key, s]));
    for (const key of [
      'bilibili',
      'bili_drama_costume',
      'bili_movie',
      'bili_donghua',
      'bili_shortdrama',
      'bili_classic',
      'changzhang',
      'jiji',
      'zy360',
      'dm_bphim',
      'dm_donghua3d',
      'dm_hk_popcorn',
      'ac_shortdrama',
      'ac_aidonghua',
      'ac_costume',
      'ia_kungfu',
    ]) {
      assert.equal(statusMap.get(key)?.available, true, `Expected ${key} available`);
    }

    const detail = await getAggregatedTitleBySlug('bl:ss~90001');
    assert.equal(playUrlCallCount, 0);
    const epId = detail.episodes[0].id;

    const winSession = await createPlaybackSession({
      episodeId: epId,
      deviceFingerprint: 'win-device-001',
      platform: 'windows',
    });
    assert.equal(playUrlCallCount, 1);
    assert.equal(winSession.streamType, 'mp4');
    assert.ok(winSession.manifestUrl.includes('/v1/playback/hls-proxy?token='));
    const claims = verifyHlsProxyToken(new URL(winSession.manifestUrl).searchParams.get('token'));
    assert.equal(claims.url, 'https://upos.bilivideo.test/drama_ep1.mp4');
    assert.equal(claims.headers.referer, 'https://www.bilibili.com/');

    const webSession = await createPlaybackSession({
      episodeId: epId,
      deviceFingerprint: 'web-device-001',
      platform: 'web',
    });
    assert.equal(webSession.streamType, 'mp4');
    assert.ok(webSession.manifestUrl.includes('/v1/playback/hls-proxy?token='));

    phimDetailCalls = 0;
    await getLiveEpisodeSubtitles(epId);
    assert.equal(phimDetailCalls, 0);

    const chinaSearch = await searchAggregatedTitles({ country: 'trung-quoc', source: 'all' });
    const chinaSlugs = chinaSearch.items.map((i) => i.slug);
    assert.ok(chinaSlugs.includes('bl:ss~90001'));
    assert.ok(chinaSlugs.includes('cz:7101'));

    const costumeSearch = await searchAggregatedTitles({ genre: 'co-trang', source: 'all' });
    assert.ok(costumeSearch.items.some((i) => i.slug === 'bl:ss~91081'));

    const kungfuSearch = await searchAggregatedTitles({ genre: 'vo-thuat', source: 'all' });
    assert.ok(kungfuSearch.items.some((i) => i.slug === 'ia:Kung_Fu_Master_HK'));

    const home = await getAggregatedHomeCatalog();
    const chinaRail = home.rails.find((r) => r.key === 'china');
    assert.ok(chinaRail);
    assert.ok(chinaRail.items.some((i) => i.source === 'bilibili'));
    assert.ok(chinaRail.items.some((i) => i.source === 'changzhang'));
  } finally {
    clearPhimApiCache();
    clearBilibiliCache();
    clearMacCmsCache();
    clearArchiveCache();
    clearDailymotionCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.playbackSigningSecret = originalSecret;
    restoreProviderEnv(savedProviderEnv);
  }
});

test('multi-source.aggregator wires 403 sources across K20, YouTube RSS, MacCMS10, Bilibili JP anime, and expanded ecosystems', async () => {
  const { clearK20Cache } = await import('./k20-anime.live.js');
  const { clearYouTubeCache } = await import('./youtube.live.js');
  const { clearBilibiliCache } = await import('./bilibili.live.js');
  const { getLiveEpisodeSubtitles } = await import('../../modules/playback/playback.service.js');
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSecret = env.playbackSigningSecret;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  env.hasDatabaseUrl = false;
  env.playbackSigningSecret = 'test-playback-signing-secret-32-bytes';
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.k20AnimeBaseUrl = 'https://k20.test';
  env.youtubeFeedBaseUrl = 'https://yt-feed.test/feeds/videos.xml';
  env.juliangBaseUrl = 'https://juliang.test/api/provide/vod';
  env.ddzyBaseUrl = 'https://ddzy.test/api.php/provide/vod';
  env.qlysBaseUrl = 'https://qlys.test/api.php/provide/vod';
  env.bilibiliApiBaseUrl = 'https://bili.test';
  env.dailymotionApiBaseUrl = 'https://dailymotion.test';
  env.archiveBaseUrl = 'https://archive.test';
  env.peerTubeSearchBaseUrl = 'https://sepiasearch.test';
  env.vimeoApiBaseUrl = 'https://vimeo.test/api/v2';
  env.odyseeApiBaseUrl = 'https://odysee.test';
  env.wikimediaApiBaseUrl = 'https://commons.test/w/api.php';

  clearPhimApiCache();
  clearK20Cache();
  clearYouTubeCache();
  clearBilibiliCache();
  clearMacCmsCache();
  clearDailymotionCache();
  clearArchiveCache();
  clearAggregatorCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  let phimDetailCalls = 0;

  globalThis.fetch = async (url) => {
    const parsed = new URL(String(url));
    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname.startsWith('/phim/')) {
        phimDetailCalls += 1;
      }
      return jsonResponse({ data: { items: [] } });
    }
    if (parsed.hostname === 'k20.test') {
      if (parsed.pathname === '/catalog/series/animevietsub-latest.json') {
        return jsonResponse({
          metas: [
            {
              id: 'animevietsub:psyren-a6115',
              type: 'series',
              name: 'Psyren K20',
              poster: 'https://img.k20.test/psyren.jpg',
              releaseInfo: '2026',
              genres: ['Action'],
            },
          ],
        });
      }
      if (parsed.pathname === '/meta/series/animevietsub%3Apsyren-a6115.json') {
        return jsonResponse({
          meta: {
            id: 'animevietsub:psyren-a6115',
            type: 'series',
            name: 'Psyren K20',
            poster: 'https://img.k20.test/psyren.jpg',
            videos: [{ id: 'animevietsub:psyren-a6115:tap-01', title: 'Tập 1', episode: 1 }],
          },
        });
      }
      if (parsed.pathname === '/stream/series/animevietsub%3Apsyren-a6115%3Atap-01.json') {
        return jsonResponse({ streams: [{ url: 'https://cdn.k20.test/psyren/index.m3u8' }] });
      }
    }
    if (parsed.hostname === 'yt-feed.test') {
      return new Response(
        `<?xml version="1.0" encoding="UTF-8"?><feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns:media="http://search.yahoo.com/mrss/"><entry><yt:videoId>WhC2qGNqYsg</yt:videoId><title>Muse VN Ep 1</title><published>2026-12-15T00:00:00Z</published><media:group><media:description>Official Anime</media:description></media:group></entry></feed>`,
        { status: 200, headers: { 'content-type': 'application/atom+xml' } }
      );
    }
    if (parsed.hostname === 'juliang.test') {
      return jsonResponse({
        total: 1,
        list: [
          {
            vod_id: 9501,
            type_id: 192,
            type_name: '4K电影',
            vod_name: 'JuLiang 4K Movie',
            vod_pic: 'https://cdn.juliang.test/9501.jpg',
            vod_play_from: 'jlm3u8',
            vod_play_url: 'HD$https://cdn.juliang.test/9501/index.m3u8',
          },
        ],
      });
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
    }
    return jsonResponse({}, 404);
  };

  try {
    const statuses = getCatalogSourcesStatus();
    assert.equal(statuses.length, 403);
    assert.equal(new Set(statuses.map((s) => s.key)).size, 403);
    const statusMap = new Map(statuses.map((s) => [s.key, s]));
    for (const key of [
      'k20_anime',
      'k20_hh3d',
      'yt_muse_vn',
      'yt_vtv_giaitri',
      'yt_omeleto',
      'juliang',
      'ddzy',
      'qlys',
      'bili_anime_jp',
      'dm_hpmedia',
      'ia_vhsmovies',
      'pt_filmfreedom',
      'vm_sundance',
      'od_horror_live',
      'wm_silent',
    ]) {
      assert.equal(statusMap.get(key)?.available, true, `Expected ${key} available`);
    }

    const k20Detail = await getAggregatedTitleBySlug('k20:s~psyren-a6115');
    const k20Session = await createPlaybackSession({
      episodeId: k20Detail.episodes[0].id,
      deviceFingerprint: 'k20-device-001',
      platform: 'web',
    });
    assert.equal(k20Session.streamType, 'hls');
    assert.ok(k20Session.manifestUrl.includes('/v1/playback/hls-proxy?token='));

    const ytLatest = await getAggregatedLatestTitles({ source: 'yt_muse_vn' });
    assert.equal(ytLatest.items[0].slug, 'yt:WhC2qGNqYsg');
    const ytDetail = await getAggregatedTitleBySlug('yt:WhC2qGNqYsg');
    const ytSession = await createPlaybackSession({
      episodeId: ytDetail.episodes[0].id,
      deviceFingerprint: 'yt-device-001',
      platform: 'web',
    });
    assert.equal(ytSession.streamType, 'embed');
    assert.ok(ytSession.manifestUrl.includes('/v1/playback/embed-frame?token='));
    assert.equal(
      ytSession.directManifestUrl,
      'https://www.youtube-nocookie.com/embed/WhC2qGNqYsg?rel=0&modestbranding=1'
    );

    phimDetailCalls = 0;
    await getLiveEpisodeSubtitles(k20Detail.episodes[0].id);
    await getLiveEpisodeSubtitles(ytDetail.episodes[0].id);
    assert.equal(phimDetailCalls, 0);

    const jlLatest = await getAggregatedLatestTitles({ source: 'juliang' });
    assert.equal(jlLatest.items[0].slug, 'jl:9501');

    const animeSearch = await searchAggregatedTitles({ genre: 'hoat-hinh', source: 'all' });
    const animeSlugs = animeSearch.items.map((i) => i.slug);
    assert.ok(animeSlugs.includes('k20:s~psyren-a6115'));
    assert.ok(animeSlugs.includes('bl:ss~877'));
    assert.ok(animeSlugs.includes('yt:WhC2qGNqYsg'));

    const home = await getAggregatedHomeCatalog();
    const animationRail = home.rails.find((r) => r.key === 'animation');
    assert.ok(animationRail);
    assert.ok(animationRail.items.some((i) => i.source === 'k20_anime'));
    const indieRail = home.rails.find((r) => r.key === 'indie');
    assert.ok(indieRail);
    assert.ok(indieRail.items.some((i) => i.source === 'yt_muse_vn'));
  } finally {
    clearPhimApiCache();
    clearK20Cache();
    clearYouTubeCache();
    clearBilibiliCache();
    clearMacCmsCache();
    clearDailymotionCache();
    clearArchiveCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.playbackSigningSecret = originalSecret;
    restoreProviderEnv(savedProviderEnv);
  }
});

test('multi-source.aggregator translates CJK/JP/KR/RU titles into VietSub and enables accented & unaccented Vietnamese cross-language search', async () => {
  const { clearK20Cache } = await import('./k20-anime.live.js');
  const { clearYouTubeCache } = await import('./youtube.live.js');
  const { clearBilibiliCache } = await import('./bilibili.live.js');
  const { flushTitleTranslationCache } = await import('../metadata/title-translation.service.js');

  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSecret = env.playbackSigningSecret;
  const originalCinemeta = env.cinemetaBaseUrl;
  const originalWikidata = env.wikidataSparqlUrl;
  const originalDataDir = env.dataDir;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'agg-vietsub-test-'));
  env.hasDatabaseUrl = false;
  env.playbackSigningSecret = 'test-playback-signing-secret-32-bytes';
  env.dataDir = tempDir;
  env.cinemetaBaseUrl = '';
  env.wikidataSparqlUrl = '';
  env.titleTranslateBaseUrl = 'https://translate.test/single';
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.suoniBaseUrl = 'https://suoni.test/api.php/provide/vod';
  env.changzhangBaseUrl = 'https://changzhang.test/api.php/provide/vod';
  env.bilibiliApiBaseUrl = 'https://bili.test';
  env.youtubeFeedBaseUrl = 'https://yt-feed.test/feeds/videos.xml';

  clearPhimApiCache();
  clearMacCmsCache();
  clearBilibiliCache();
  clearK20Cache();
  clearYouTubeCache();
  clearAggregatorCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  const changzhangQueries = [];
  const phimapiQueries = [];
  const translateCalls = [];

  const toViMap = {
    'zh-CN': {
      '美国往事': 'ngày xửa ngày xưa ở mỹ',
      '仙剑奇侠传': 'Tiên Kiếm Kỳ Hiệp',
      '庆余年': 'Khánh Dư Niên',
      '斗罗大陆': 'Đấu La Đại Lục',
      '西游记': 'Tây Du Ký',
      '进击的巨人': 'Đại chiến người khổng lồ',
    },
    ja: {
      '鬼滅の刃': 'Sát quỷ: Kimetsu no Yaiba',
    },
    ko: {
      '오징어 게임': 'Trò chơi con mực',
    },
    ru: {
      'Сталкер': 'Kẻ theo dõi',
    },
  };

  globalThis.fetch = async (url) => {
    const parsed = new URL(String(url));
    if (parsed.hostname === 'translate.test') {
      const sl = parsed.searchParams.get('sl') || 'auto';
      const tl = parsed.searchParams.get('tl') || 'vi';
      const qText = parsed.searchParams.get('q') || '';
      translateCalls.push({ sl, tl, qText });

      if (tl === 'vi') {
        const lines = qText.split('\n');
        const out = lines.map((line) => toViMap[sl]?.[line] || `[${sl}] ${line}`).join('\n');
        return jsonResponse([[[out, qText, null, null, 1]], null, sl]);
      }
      if (tl === 'zh-CN') {
        if (sl === 'vi' && /tây\s*du\s*ký/i.test(qText)) {
          return jsonResponse([[['西游记', qText, null, null, 1]], null, 'vi']);
        }
        return jsonResponse([[[qText, qText, null, null, 1]], null, sl === 'auto' ? 'ro' : sl]);
      }
      return jsonResponse([], 404);
    }

    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname === '/the-loai' || parsed.pathname === '/quoc-gia') {
        return jsonResponse([]);
      }
      if (parsed.pathname === '/v1/api/tim-kiem') {
        const kw = parsed.searchParams.get('keyword') || '';
        phimapiQueries.push(kw);
        if (/tay du ky|tây du ký/i.test(kw)) {
          return jsonResponse({
            data: {
              items: [
                {
                  slug: 'tay-du-ky-1986',
                  name: 'Tây Du Ký (1986)',
                  origin_name: 'Journey to the West',
                  type: 'series',
                  year: 1986,
                  poster_url: 'https://img.phimapi.test/tdk.jpg',
                },
              ],
              params: { pagination: { totalItems: 1 } },
            },
          });
        }
        if (/khánh dư niên/i.test(kw)) {
          return jsonResponse({
            data: {
              items: [
                {
                  slug: 'khanh-du-nien-2019',
                  name: 'Khánh Dư Niên',
                  origin_name: 'Joy of Life',
                  type: 'series',
                  year: 2019,
                  poster_url: 'https://img.phimapi.test/kdn.jpg',
                },
              ],
              params: { pagination: { totalItems: 1 } },
            },
          });
        }
      }
      return jsonResponse({ data: { items: [], params: { pagination: { totalItems: 0 } } } });
    }

    if (parsed.hostname === 'suoni.test') {
      return jsonResponse({
        total: 2,
        list: [
          {
            vod_id: 6001,
            type_id: 6,
            type_name: '动作片',
            vod_name: '美国往事国语4K',
            vod_en: 'meiguowangshiguoyu4K',
            vod_area: '美国',
            vod_year: '1984',
            vod_remarks: 'HD',
            vod_pic: 'https://cdn.suoni.test/6001.jpg',
            vod_play_from: 'snm3u8',
            vod_play_url: 'HD$https://cdn.suoni.test/6001/index.m3u8',
          },
          {
            vod_id: 6002,
            type_id: 13,
            type_name: '国产剧',
            vod_name: '仙剑奇侠传',
            vod_area: '中国大陆',
            vod_year: '2005',
            vod_remarks: '全34集',
            vod_pic: 'https://cdn.suoni.test/6002.jpg',
            vod_play_from: 'snm3u8',
            vod_play_url: '第1集$https://cdn.suoni.test/6002/1.m3u8',
          },
        ],
      });
    }

    if (parsed.hostname === 'changzhang.test') {
      const wd = parsed.searchParams.get('wd');
      const ids = parsed.searchParams.get('ids');
      if (wd !== null) {
        changzhangQueries.push(wd);
        if (wd.includes('西游记')) {
          return jsonResponse({
            total: 1,
            list: [
              {
                vod_id: 9901,
                type_id: 201,
                type_name: '国产剧',
                vod_name: '西游记',
                vod_area: '中国大陆',
                vod_year: '1986',
                vod_remarks: '全25集',
                vod_pic: 'https://cdn.cz.test/9901.jpg',
                vod_play_from: 'czm3u8',
                vod_play_url: '第1集$https://cdn.cz.test/9901/1.m3u8',
              },
            ],
          });
        }
        return jsonResponse({ total: 0, list: [] });
      }
      if (ids === '7001' || parsed.searchParams.get('ac') === 'detail') {
        return jsonResponse({
          total: 1,
          list: [
            {
              vod_id: 7001,
              type_id: 201,
              type_name: '国产剧',
              vod_name: '庆余年',
              vod_area: '中国大陆',
              vod_year: '2019',
              vod_remarks: '全46集',
              vod_pic: 'https://cdn.cz.test/7001.jpg',
              vod_play_from: 'czm3u8',
              vod_play_url: '第1集$https://cdn.cz.test/7001/1.m3u8',
            },
          ],
        });
      }
    }

    if (parsed.hostname === 'bili.test') {
      if (parsed.pathname === '/x/frontend/finger/spi') {
        return jsonResponse({ code: 0, data: { b_3: 'b3', b_4: 'b4' } });
      }
      if (parsed.pathname === '/pgc/season/index/result') {
        const seasonType = parsed.searchParams.get('season_type');
        if (seasonType === '1') {
          return jsonResponse({
            code: 0,
            data: {
              total: 2,
              list: [
                {
                  season_id: 8801,
                  title: '鬼滅の刃',
                  cover: 'https://i0.hdslb.com/bfs/bangumi/kny.jpg',
                  is_finish: 1,
                  index_show: '全26话',
                  first_ep: { ep_id: 18001 },
                },
                {
                  season_id: 8802,
                  title: '进击的巨人',
                  cover: 'https://i0.hdslb.com/bfs/bangumi/aot.jpg',
                  is_finish: 1,
                  index_show: '全25话',
                  first_ep: { ep_id: 18002 },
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
                season_id: 8901,
                title: '斗罗大陆',
                cover: 'https://i0.hdslb.com/bfs/bangumi/dl.jpg',
                is_finish: 1,
                index_show: '全263话',
                first_ep: { ep_id: 19001 },
              },
            ],
          },
        });
      }
    }

    if (parsed.hostname === 'yt-feed.test') {
      const ch = parsed.searchParams.get('channel_id');
      if (ch === 'UC5BMQOsAB8hKUyHu9KI6yig') {
        return new Response(
          `<?xml version="1.0" encoding="UTF-8"?><feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns:media="http://search.yahoo.com/mrss/"><entry><yt:videoId>dQw4w9WgXcQ</yt:videoId><title>오징어 게임</title><published>2026-12-10T00:00:00Z</published><media:group><media:description>KBS Drama</media:description></media:group></entry></feed>`,
          { status: 200, headers: { 'content-type': 'application/atom+xml' } }
        );
      }
      if (ch === 'UCEK3tT7DcfWGWJpNEDBdWog') {
        return new Response(
          `<?xml version="1.0" encoding="UTF-8"?><feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns:media="http://search.yahoo.com/mrss/"><entry><yt:videoId>AbCdEfGhIjK</yt:videoId><title>Сталкер</title><published>2026-12-10T00:00:00Z</published><media:group><media:description>Mosfilm Classic</media:description></media:group></entry></feed>`,
          { status: 200, headers: { 'content-type': 'application/atom+xml' } }
        );
      }
      return new Response('<?xml version="1.0" encoding="UTF-8"?><feed></feed>', {
        status: 200,
        headers: { 'content-type': 'application/atom+xml' },
      });
    }

    return jsonResponse({}, 404);
  };

  try {
    const home = await getAggregatedHomeCatalog();
    const ultraHdRail = home.rails.find((r) => r.key === 'ultra-hd');
    assert.ok(ultraHdRail);
    const onceUpon = ultraHdRail.items.find((i) => i.slug === 'sn:6001');
    assert.equal(onceUpon.title, 'Ngày xửa ngày xưa ở mỹ');
    assert.equal(onceUpon.originalTitle, '美国往事国语4K');

    const chinaRail = home.rails.find((r) => r.key === 'china');
    assert.ok(chinaRail);
    const czItem = chinaRail.items.find((i) => i.source === 'changzhang');
    assert.equal(czItem.title, 'Khánh Dư Niên');
    assert.equal(czItem.originalTitle, '庆余年');

    const biliItem = chinaRail.items.find((i) => i.source === 'bilibili');
    assert.equal(biliItem.title, 'Đấu La Đại Lục');
    assert.equal(biliItem.originalTitle, '斗罗大陆');

    const ytKbsLatest = await getAggregatedLatestTitles({ source: 'yt_kbs_world' });
    assert.equal(ytKbsLatest.items[0].title, 'Trò chơi con mực');
    assert.equal(ytKbsLatest.items[0].originalTitle, '오징어 게임');

    const ytMosLatest = await getAggregatedLatestTitles({ source: 'yt_mosfilm' });
    assert.equal(ytMosLatest.items[0].title, 'Kẻ theo dõi');
    assert.equal(ytMosLatest.items[0].originalTitle, 'Сталкер');

    const biliJpLatest = await getAggregatedLatestTitles({ source: 'bili_anime_jp' });
    assert.equal(biliJpLatest.items[0].title, 'Sát quỷ: Kimetsu no Yaiba');
    assert.equal(biliJpLatest.items[0].originalTitle, '鬼滅の刃');
    assert.equal(biliJpLatest.items[1].title, 'Đại chiến người khổng lồ');
    assert.equal(biliJpLatest.items[1].originalTitle, '进击的巨人');
    assert.ok(translateCalls.some((c) => c.sl === 'ja' && c.qText.includes('鬼滅の刃')));
    assert.ok(translateCalls.some((c) => c.sl === 'zh-CN' && c.qText.includes('进击的巨人')));

    const czDetail = await getAggregatedTitleBySlug('cz:7001');
    assert.equal(czDetail.title, 'Khánh Dư Niên');
    assert.equal(czDetail.originalTitle, '庆余年');

    const suoniUnaccentedSearch = await searchAggregatedTitles({
      q: 'ngay xua o my',
      source: 'suoni',
    });
    assert.equal(suoniUnaccentedSearch.items.length, 1);
    assert.equal(suoniUnaccentedSearch.items[0].slug, 'sn:6001');

    const kbsUnaccentedSearch = await searchAggregatedTitles({
      q: 'tro choi con muc',
      source: 'yt_kbs_world',
    });
    assert.equal(kbsUnaccentedSearch.items.length, 1);
    assert.equal(kbsUnaccentedSearch.items[0].title, 'Trò chơi con mực');

    changzhangQueries.length = 0;
    const accentedCzSearch = await searchAggregatedTitles({
      q: 'tây du ký',
      source: 'changzhang',
    });
    assert.ok(changzhangQueries.includes('西游记'));
    assert.equal(accentedCzSearch.items[0].slug, 'cz:9901');
    assert.equal(accentedCzSearch.items[0].title, 'Tây Du Ký');
    assert.equal(accentedCzSearch.items[0].originalTitle, '西游记');

    // Clear catalog & provider caches so unaccented recovery proves live PhimAPI recovery + fresh ChangZhang query
    clearPhimApiCache();
    clearMacCmsCache();
    clearAggregatorCache();
    changzhangQueries.length = 0;
    const unaccentedAllSearch = await searchAggregatedTitles({
      q: 'tay du ky',
      source: 'all',
    });
    assert.ok(changzhangQueries.includes('西游记'));
    const allSlugs = unaccentedAllSearch.items.map((i) => i.slug);
    assert.ok(allSlugs.includes('tay-du-ky-1986'));
    assert.ok(allSlugs.includes('cz:9901'));

    phimapiQueries.length = 0;
    const foreignToViSearch = await searchAggregatedTitles({
      q: '庆余年',
      source: 'phimapi',
    });
    assert.ok(phimapiQueries.includes('Khánh Dư Niên'));
    assert.equal(foreignToViSearch.items[0].slug, 'khanh-du-nien-2019');

    await flushTitleTranslationCache();
  } finally {
    clearPhimApiCache();
    clearMacCmsCache();
    clearBilibiliCache();
    clearK20Cache();
    clearYouTubeCache();
    clearAggregatorCache();
    await fs.rm(tempDir, { recursive: true, force: true });
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.playbackSigningSecret = originalSecret;
    env.cinemetaBaseUrl = originalCinemeta;
    env.wikidataSparqlUrl = originalWikidata;
    env.dataDir = originalDataDir;
    restoreProviderEnv(savedProviderEnv);
  }
});

test('Cinemeta HD artwork upgrades low-res KKPhim/NguonC posters & backdrops in enrichTitleDetailMetadata, hydrateHeroCandidates, and mergeSecondaryWithPhimApi', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const originalCinemeta = env.cinemetaBaseUrl;
  const originalWikidata = env.wikidataSparqlUrl;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  clearMetadataEnrichmentCache();
  clearPhimApiCache();
  clearNguonCCache();
  clearVsmovCache();
  clearArchiveCache();
  clearAggregatorCache();

  env.hasDatabaseUrl = false;
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = 'https://nguonc.test';
  env.vsmovBaseUrl = 'https://vsmov.test/api';
  env.archiveBaseUrl = 'https://archive.test';
  env.cinemetaBaseUrl = 'https://cinemeta.test';
  env.wikidataSparqlUrl = '';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);

    if (parsed.hostname === 'cinemeta.test') {
      if (parsed.pathname === '/meta/movie/tt9012345.json') {
        return jsonResponse({
          meta: {
            background: 'https://images.metahub.space/background/medium/tt9012345/img',
            poster: 'https://images.metahub.space/poster/small/tt9012345/img',
          },
        });
      }
      if (parsed.pathname === '/meta/movie/tt9054321.json') {
        return jsonResponse({
          meta: {
            background: 'https://images.metahub.space/background/medium/tt9054321/img',
            poster: 'https://images.metahub.space/poster/small/tt9054321/img',
          },
        });
      }
      return jsonResponse({}, 404);
    }

    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname === '/danh-sach/phim-moi-cap-nhat-v3') {
        return jsonResponse({
          items: [
            {
              slug: 'hero-low-res-kk',
              name: 'Hero Low Res KK',
              type: 'single',
              year: 2026,
              poster_url: 'https://phimimg.com/uploads/movies/12345/hero-poster.webp',
              thumb_url: 'https://phimimg.com/uploads/movies/12345/hero-thumb.webp',
              modified: { time: '2026-12-10T10:00:00.000Z' },
            },
          ],
          pagination: { totalItems: 1 },
        });
      }
      if (parsed.pathname === '/phim/hero-low-res-kk') {
        return jsonResponse({
          status: true,
          movie: {
            slug: 'hero-low-res-kk',
            name: 'Hero Low Res KK',
            type: 'single',
            content: 'Hero full synopsis',
            time: '125 phút',
            status: 'completed',
            poster_url: 'https://phimimg.com/uploads/movies/12345/hero-poster.webp',
            thumb_url: 'https://phimimg.com/uploads/movies/12345/hero-thumb.webp',
            imdb: { id: 'tt9012345' },
            tmdb: { id: 887766 },
          },
          episodes: [],
        });
      }
      if (parsed.pathname === '/phim/shared-nc-kk') {
        return jsonResponse({
          status: true,
          movie: {
            slug: 'shared-nc-kk',
            name: 'Shared NC KK',
            type: 'single',
            poster_url: 'https://phimimg.com/uploads/movies/77777/shared-poster.webp',
            thumb_url: 'https://phimimg.com/uploads/movies/77777/shared-thumb.webp',
            imdb: { id: 'tt9054321' },
          },
          episodes: [
            {
              server_name: 'Vietsub #1',
              server_data: [{ name: 'Full', slug: 'full', link_m3u8: 'https://kk.test/shared.m3u8' }],
            },
          ],
        });
      }
      if (parsed.pathname === '/phim/shared-vs-kk') {
        return jsonResponse({
          status: true,
          movie: {
            slug: 'shared-vs-kk',
            name: 'Shared VS KK',
            type: 'single',
            poster_url: 'https://phimimg.com/uploads/movies/88888/vs-poster.webp',
            thumb_url: 'https://phimimg.com/uploads/movies/88888/vs-hd-backdrop.webp',
          },
          episodes: [],
        });
      }
      if (parsed.pathname === '/the-loai' || parsed.pathname === '/quoc-gia') {
        return jsonResponse([]);
      }
      return jsonResponse({ data: { items: [] } }, parsed.pathname.startsWith('/phim/') ? 404 : 200);
    }

    if (parsed.hostname === 'nguonc.test') {
      if (parsed.pathname === '/api/film/shared-nc-kk') {
        return jsonResponse({
          status: 'success',
          movie: {
            slug: 'shared-nc-kk',
            name: 'Shared NC KK',
            thumb_url_webp: 'https://img.nguonc.com/shared-portrait.webp',
            poster_url_webp: 'https://img.nguonc.com/shared-landscape.webp',
            episodes: [
              {
                server_name: 'Vietsub',
                items: [{ name: 'Full', slug: 'full', m3u8: 'https://nc.test/shared.m3u8' }],
              },
            ],
          },
        });
      }
      return jsonResponse({ status: 'success', items: [] });
    }

    if (parsed.hostname === 'vsmov.test') {
      if (parsed.pathname === '/api/phim/shared-vs-kk') {
        return jsonResponse({
          status: true,
          movie: {
            slug: 'shared-vs-kk',
            name: 'Shared VS KK',
            type: 'single',
            thumb_url: 'https://vsmov.test/vs-only-thumb.jpg',
            poster_url: {},
          },
          episodes: [
            {
              server_name: 'Vietsub',
              server_data: [{ name: 'Full', slug: 'full', link_m3u8: 'https://vs.test/shared.m3u8' }],
            },
          ],
        });
      }
      return jsonResponse({ status: true, items: [] });
    }

    if (parsed.hostname === 'archive.test') {
      return jsonResponse({ response: { numFound: 0, docs: [] } });
    }

    return jsonResponse({}, 404);
  };

  try {
    assert.equal(isLowResBackdropUrl('', ''), true);
    assert.equal(isLowResBackdropUrl('https://cdn.test/a.jpg', 'https://cdn.test/a.jpg'), true);
    assert.equal(
      isLowResBackdropUrl('https://phimimg.com/uploads/movies/12345/hero-thumb.webp', 'https://cdn.test/p.jpg'),
      true
    );
    assert.equal(
      isLowResBackdropUrl('https://images.metahub.space/background/medium/tt9012345/img', 'https://cdn.test/p.jpg'),
      false
    );

    const cinemeta = await fetchCinemetaMetadata('tt9012345', 'movie');
    assert.equal(cinemeta.background, 'https://images.metahub.space/background/medium/tt9012345/img');
    assert.equal(cinemeta.poster, 'https://images.metahub.space/poster/large/tt9012345/img');

    const enrichedDetail = await enrichTitleDetailMetadata({
      slug: 'kk-complete-text',
      type: 'movie',
      imdbId: 'tt9012345',
      synopsis: 'Already has synopsis',
      releaseMonth: 12,
      releaseYear: 2026,
      durationText: '120 phút',
      ageRating: 'PG-13',
      awards: 'Winner',
      writers: ['W'],
      directors: ['D'],
      actors: ['A'],
      posterUrl: 'https://phimimg.com/uploads/movies/12345/hero-poster.webp',
      backdropUrl: 'https://phimimg.com/uploads/movies/12345/hero-thumb.webp',
    });
    assert.equal(enrichedDetail.backdropUrl, 'https://images.metahub.space/background/medium/tt9012345/img');
    assert.equal(enrichedDetail.posterUrl, 'https://images.metahub.space/poster/large/tt9012345/img');

    const enrichedNguonC = await enrichTitleDetailMetadata({
      slug: 'nc-low-poster',
      type: 'movie',
      imdbId: 'tt9012345',
      synopsis: 'Already has synopsis',
      releaseMonth: 12,
      releaseYear: 2026,
      durationText: '120 phút',
      ageRating: 'PG-13',
      awards: 'Winner',
      writers: ['W'],
      directors: ['D'],
      actors: ['A'],
      posterUrl: 'https://img.nguonc.com/2026/poster.webp',
      backdropUrl: 'https://cdn.custom.test/hd-backdrop.jpg',
    });
    assert.equal(enrichedNguonC.posterUrl, 'https://images.metahub.space/poster/large/tt9012345/img');
    assert.equal(enrichedNguonC.backdropUrl, 'https://cdn.custom.test/hd-backdrop.jpg');

    const home = await getAggregatedHomeCatalog();
    assert.equal(home.featured.slug, 'hero-low-res-kk');
    assert.equal(home.featured.imdbId, 'tt9012345');
    assert.equal(home.featured.tmdbId, '887766');
    assert.equal(home.featured.posterUrl, 'https://images.metahub.space/poster/large/tt9012345/img');
    assert.equal(home.featured.backdropUrl, 'https://images.metahub.space/background/medium/tt9012345/img');

    const mergedNc = await getAggregatedTitleBySlug('nc:shared-nc-kk');
    assert.equal(mergedNc.posterUrl, 'https://images.metahub.space/poster/large/tt9054321/img');
    assert.equal(mergedNc.backdropUrl, 'https://img.nguonc.com/shared-landscape.webp');

    const mergedVs = await getAggregatedTitleBySlug('vs:shared-vs-kk');
    assert.equal(mergedVs.posterUrl, 'https://vsmov.test/vs-only-thumb.jpg');
    assert.equal(mergedVs.backdropUrl, 'https://phimimg.com/uploads/movies/88888/vs-hd-backdrop.webp');
  } finally {
    clearMetadataEnrichmentCache();
    clearPhimApiCache();
    clearNguonCCache();
    clearVsmovCache();
    clearArchiveCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.cinemetaBaseUrl = originalCinemeta;
    env.wikidataSparqlUrl = originalWikidata;
    restoreProviderEnv(savedProviderEnv);
  }
});

test('getAggregatedHomeCatalog prefers HD landscape backdrop candidate for home.featured over low-res KKPhim thumb without IMDb', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const originalCinemeta = env.cinemetaBaseUrl;
  const originalWikidata = env.wikidataSparqlUrl;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  clearMetadataEnrichmentCache();
  clearPhimApiCache();
  clearVsmovCache();
  clearAggregatorCache();

  env.hasDatabaseUrl = false;
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.cinemetaBaseUrl = 'https://cinemeta.test';
  env.wikidataSparqlUrl = '';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname === '/danh-sach/phim-moi-cap-nhat-v3') {
        return jsonResponse({
          items: [
            {
              slug: 'no-imdb-low-res',
              name: 'No IMDb Low Res',
              type: 'series',
              year: 2026,
              poster_url: 'https://phimimg.com/uploads/movies/20261216/no-imdb-poster.webp',
              thumb_url: 'https://phimimg.com/uploads/movies/20261216/no-imdb-thumb.webp',
              modified: { time: '2026-12-16T10:00:00.000Z' },
            },
            {
              slug: 'hd-cinemeta-hero',
              name: 'HD Cinemeta Hero',
              type: 'series',
              year: 2026,
              poster_url: 'https://phimimg.com/uploads/movies/20261216/hd-hero-poster.webp',
              thumb_url: 'https://phimimg.com/uploads/movies/20261216/hd-hero-thumb.webp',
              modified: { time: '2026-12-16T09:00:00.000Z' },
            },
          ],
        });
      }
      if (parsed.pathname === '/phim/no-imdb-low-res') {
        return jsonResponse({
          status: true,
          movie: {
            slug: 'no-imdb-low-res',
            name: 'No IMDb Low Res',
            type: 'series',
            content: 'Mo ta co san',
            poster_url: 'https://phimimg.com/uploads/movies/20261216/no-imdb-poster.webp',
            thumb_url: 'https://phimimg.com/uploads/movies/20261216/no-imdb-thumb.webp',
          },
          episodes: [],
        });
      }
      if (parsed.pathname === '/phim/hd-cinemeta-hero') {
        return jsonResponse({
          status: true,
          movie: {
            slug: 'hd-cinemeta-hero',
            name: 'HD Cinemeta Hero',
            type: 'series',
            content: 'Mo ta co san',
            poster_url: 'https://phimimg.com/uploads/movies/20261216/hd-hero-poster.webp',
            thumb_url: 'https://phimimg.com/uploads/movies/20261216/hd-hero-thumb.webp',
            imdb: { id: 'tt9911223' },
          },
          episodes: [],
        });
      }
      return jsonResponse({ status: true, items: [] });
    }
    if (parsed.hostname === 'cinemeta.test' && parsed.pathname === '/meta/series/tt9911223.json') {
      return jsonResponse({
        meta: {
          background: 'https://images.metahub.space/background/medium/tt9911223/img',
          poster: 'https://images.metahub.space/poster/small/tt9911223/img',
        },
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const home = await getAggregatedHomeCatalog();
    assert.equal(home.featured.slug, 'hd-cinemeta-hero');
    assert.equal(home.featured.backdropUrl, 'https://images.metahub.space/background/medium/tt9911223/img');
    assert.equal(home.featured.posterUrl, 'https://images.metahub.space/poster/large/tt9911223/img');
  } finally {
    clearMetadataEnrichmentCache();
    clearPhimApiCache();
    clearVsmovCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.cinemetaBaseUrl = originalCinemeta;
    env.wikidataSparqlUrl = originalWikidata;
    restoreProviderEnv(savedProviderEnv);
  }
});

test('getHomeCatalog caches home response and bypasses caches when forceRefresh is true', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const originalCinemeta = env.cinemetaBaseUrl;
  const originalWikidata = env.wikidataSparqlUrl;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  clearMetadataEnrichmentCache();
  clearPhimApiCache();
  clearNguonCCache();
  clearVsmovCache();
  clearArchiveCache();
  clearMacCmsCache();
  clearAiFilmsCache();
  clearAggregatorCache();

  env.hasDatabaseUrl = false;
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.cinemetaBaseUrl = '';
  env.wikidataSparqlUrl = '';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  let fetchCount = 0;
  let upstreamTitle = 'Initial Upstream Title';

  globalThis.fetch = async (url) => {
    const parsed = new URL(String(url));
    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname === '/danh-sach/phim-moi-cap-nhat-v3') {
        fetchCount += 1;
        return jsonResponse({
          items: [
            {
              slug: 'refresh-home-film',
              name: upstreamTitle,
              type: 'single',
              year: 2026,
              content: 'Mo ta co san',
              poster_url: 'https://cdn.example.test/poster.jpg',
              thumb_url: 'https://cdn.example.test/backdrop.jpg',
              imdb: { id: 'tt1234567' },
              modified: { time: '2026-12-16T12:00:00.000Z' },
            },
          ],
        });
      }
      return jsonResponse({ status: true, data: { items: [] } });
    }
    return jsonResponse({}, 404);
  };

  try {
    const first = await getHomeCatalog();
    assert.equal(fetchCount, 1);
    assert.equal(first.rails.find((rail) => rail.key === 'latest')?.items[0]?.title, 'Initial Upstream Title');
    assert.equal(first.featured?.title, 'Initial Upstream Title');

    const cached = await getHomeCatalog();
    assert.equal(fetchCount, 1);
    assert.equal(cached.rails.find((rail) => rail.key === 'latest')?.items[0]?.title, 'Initial Upstream Title');

    upstreamTitle = 'Updated Upstream Title';
    const stillCached = await getHomeCatalog();
    assert.equal(fetchCount, 1);
    assert.equal(
      stillCached.rails.find((rail) => rail.key === 'latest')?.items[0]?.title,
      'Initial Upstream Title'
    );

    const refreshed = await getHomeCatalog({ forceRefresh: true });
    assert.equal(fetchCount, 2);
    assert.equal(
      refreshed.rails.find((rail) => rail.key === 'latest')?.items[0]?.title,
      'Updated Upstream Title'
    );
    assert.equal(refreshed.featured?.title, 'Updated Upstream Title');

    const cachedAfterRefresh = await getHomeCatalog();
    assert.equal(fetchCount, 2);
    assert.equal(
      cachedAfterRefresh.rails.find((rail) => rail.key === 'latest')?.items[0]?.title,
      'Updated Upstream Title'
    );
  } finally {
    clearMetadataEnrichmentCache();
    clearPhimApiCache();
    clearNguonCCache();
    clearVsmovCache();
    clearArchiveCache();
    clearMacCmsCache();
    clearAiFilmsCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.cinemetaBaseUrl = originalCinemeta;
    env.wikidataSparqlUrl = originalWikidata;
    restoreProviderEnv(savedProviderEnv);
  }
});

test('GET /v1/catalog/home supports refresh=1 and refresh=true to bypass home cache', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const originalCinemeta = env.cinemetaBaseUrl;
  const originalWikidata = env.wikidataSparqlUrl;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  clearMetadataEnrichmentCache();
  clearPhimApiCache();
  clearNguonCCache();
  clearVsmovCache();
  clearArchiveCache();
  clearMacCmsCache();
  clearAiFilmsCache();
  clearAggregatorCache();

  env.hasDatabaseUrl = false;
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.cinemetaBaseUrl = '';
  env.wikidataSparqlUrl = '';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  let fetchCount = 0;
  let upstreamTitle = 'Route Initial Title';

  globalThis.fetch = async (url, init) => {
    const parsed = new URL(String(url));
    if (parsed.hostname === '127.0.0.1') {
      return originalFetch(url, init);
    }
    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname === '/danh-sach/phim-moi-cap-nhat-v3') {
        fetchCount += 1;
        return jsonResponse({
          items: [
            {
              slug: 'route-refresh-film',
              name: upstreamTitle,
              type: 'single',
              year: 2026,
              content: 'Mo ta co san',
              poster_url: 'https://cdn.example.test/poster.jpg',
              thumb_url: 'https://cdn.example.test/backdrop.jpg',
              imdb: { id: 'tt7654321' },
              modified: { time: '2026-12-16T12:00:00.000Z' },
            },
          ],
        });
      }
      return jsonResponse({ status: true, data: { items: [] } });
    }
    return jsonResponse({}, 404);
  };

  const server = http.createServer(createApp());
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const address = server.address();
  const baseUrl = `http://127.0.0.1:${address.port}`;

  try {
    const initialRes = await originalFetch(`${baseUrl}/v1/catalog/home`);
    assert.equal(initialRes.status, 200);
    const initialJson = await initialRes.json();
    assert.equal(fetchCount, 1);
    assert.equal(initialJson.featured?.title, 'Route Initial Title');

    upstreamTitle = 'Route Refresh One Title';
    const cachedRes = await originalFetch(`${baseUrl}/v1/catalog/home?refresh=0`);
    assert.equal(cachedRes.status, 200);
    const cachedJson = await cachedRes.json();
    assert.equal(fetchCount, 1);
    assert.equal(cachedJson.featured?.title, 'Route Initial Title');

    const refreshOneRes = await originalFetch(`${baseUrl}/v1/catalog/home?refresh=1`);
    assert.equal(refreshOneRes.status, 200);
    const refreshOneJson = await refreshOneRes.json();
    assert.equal(fetchCount, 2);
    assert.equal(refreshOneJson.featured?.title, 'Route Refresh One Title');

    upstreamTitle = 'Route Refresh True Title';
    const refreshTrueRes = await originalFetch(`${baseUrl}/v1/catalog/home?refresh=true`);
    assert.equal(refreshTrueRes.status, 200);
    const refreshTrueJson = await refreshTrueRes.json();
    assert.equal(fetchCount, 2);
    assert.equal(refreshTrueJson.featured?.title, 'Route Refresh One Title');
  } finally {
    await new Promise((resolve) => server.close(resolve));
    clearMetadataEnrichmentCache();
    clearPhimApiCache();
    clearNguonCCache();
    clearVsmovCache();
    clearArchiveCache();
    clearMacCmsCache();
    clearAiFilmsCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.cinemetaBaseUrl = originalCinemeta;
    env.wikidataSparqlUrl = originalWikidata;
    restoreProviderEnv(savedProviderEnv);
  }
});

test('resolveAnyLiveEpisodeByIdAsync rehydrates cleared RAM index from persisted slug index', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'movie-slug-index-'));
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalPhimApi = env.phimApiBaseUrl;
  const originalNguonC = env.nguoncBaseUrl;
  const originalVsmov = env.vsmovBaseUrl;
  const originalOphim = env.ophimBaseUrl;
  const originalFetch = globalThis.fetch;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = '';
  env.vsmovBaseUrl = '';
  env.ophimBaseUrl = '';
  clearPhimApiCache();
  clearAggregatorCache();

  let detailFetchCalls = 0;
  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'phimapi.test' && parsed.pathname === '/phim/persisted-hero') {
      detailFetchCalls += 1;
      return jsonResponse({
        status: true,
        movie: {
          slug: 'persisted-hero',
          name: 'Persisted Hero',
          type: 'series',
          poster_url: 'https://cdn.example.com/persisted-hero.jpg',
          category: [],
          country: [],
        },
        episodes: [
          {
            server_name: 'Vietsub #1',
            server_data: [
              {
                slug: 'tap-2',
                name: 'Tập 2',
                link_m3u8: 'https://cdn.example.com/persisted-hero/2.m3u8',
              },
            ],
          },
        ],
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const detail = await getAggregatedTitleBySlug('persisted-hero');
    const epId = detail.episodes[0].id;
    assert.equal(detailFetchCalls, 1);

    await flushEpisodeSlugIndex();
    const rawDisk = JSON.parse(
      await fs.readFile(path.join(tmpDir, 'episode-slug-index.json'), 'utf8')
    );
    assert.equal(rawDisk[epId], 'persisted-hero');

    clearPhimApiCache();
    clearAggregatorCache();
    assert.equal(resolveAnyLiveEpisodeById(epId), null);

    const [rehydratedA, rehydratedB] = await Promise.all([
      resolveAnyLiveEpisodeByIdAsync(epId),
      resolveAnyLiveEpisodeByIdAsync(epId),
    ]);
    assert.ok(rehydratedA);
    assert.equal(rehydratedA.episodeId, epId);
    assert.equal(rehydratedB.episodeId, epId);
    assert.equal(rehydratedA.titleName, 'Persisted Hero');
    assert.equal(rehydratedA.episodeTitle, 'Tập 2');
    assert.equal(rehydratedA.posterUrl, 'https://cdn.example.com/persisted-hero.jpg');
    assert.equal(detailFetchCalls, 2);
  } finally {
    clearPhimApiCache();
    clearAggregatorCache();
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.phimApiBaseUrl = originalPhimApi;
    env.nguoncBaseUrl = originalNguonC;
    env.vsmovBaseUrl = originalVsmov;
    env.ophimBaseUrl = originalOphim;
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

test('catalog resolveEpisodeBySlug resolves via suffix inference and real home featured/rails', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'movie-catalog-ep-slug-'));
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalPhimApi = env.phimApiBaseUrl;
  const originalNguonC = env.nguoncBaseUrl;
  const originalVsmov = env.vsmovBaseUrl;
  const originalOphim = env.ophimBaseUrl;
  const originalFetch = globalThis.fetch;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = '';
  env.vsmovBaseUrl = '';
  env.ophimBaseUrl = '';
  clearPhimApiCache();
  clearAggregatorCache();

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname === '/danh-sach/phim-moi-cap-nhat-v3') {
        return jsonResponse({
          items: [
            {
              slug: 'featured-mystery',
              name: 'Featured Mystery',
              type: 'series',
              year: 2026,
              poster_url: 'https://cdn.example.com/fm.jpg',
              modified: { time: '2026-12-16T12:00:00.000Z' },
            },
          ],
        });
      }
      if (parsed.pathname === '/phim/suffix-series') {
        return jsonResponse({
          status: true,
          movie: {
            slug: 'suffix-series',
            name: 'Suffix Series',
            type: 'series',
            category: [],
            country: [],
          },
          episodes: [
            {
              server_name: 'Vietsub #1',
              server_data: [
                {
                  slug: 'suffix-series-ep-2',
                  name: 'Tập 2',
                  link_m3u8: 'https://cdn.example.com/suffix/2.m3u8',
                },
              ],
            },
          ],
        });
      }
      if (parsed.pathname === '/phim/featured-mystery') {
        return jsonResponse({
          status: true,
          movie: {
            slug: 'featured-mystery',
            name: 'Featured Mystery',
            type: 'series',
            category: [],
            country: [],
          },
          episodes: [
            {
              server_name: 'Vietsub #1',
              server_data: [
                {
                  slug: 'pilot-special',
                  name: 'Pilot',
                  link_m3u8: 'https://cdn.example.com/fm/pilot.m3u8',
                },
              ],
            },
          ],
        });
      }
    }
    return jsonResponse({}, 404);
  };

  try {
    const suffixMatch = await resolveEpisodeBySlug({ episodeSlug: 'suffix-series-ep-2' });
    assert.equal(suffixMatch.titleDetail.slug, 'suffix-series');
    assert.equal(suffixMatch.episode.slug, 'suffix-series-ep-2');

    clearPhimApiCache();
    clearAggregatorCache();
    const featuredMatch = await resolveEpisodeBySlug({
      episodeSlug: 'featured-mystery-pilot-special',
    });
    assert.equal(featuredMatch.titleDetail.slug, 'featured-mystery');
    assert.equal(featuredMatch.episode.slug, 'featured-mystery-pilot-special');
  } finally {
    clearPhimApiCache();
    clearAggregatorCache();
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.phimApiBaseUrl = originalPhimApi;
    env.nguoncBaseUrl = originalNguonC;
    env.vsmovBaseUrl = originalVsmov;
    env.ophimBaseUrl = originalOphim;
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

test('Stage 3A: source-normalizer canonicalizes lang, episode progress, country, quality, duration, aspect, and episode titles', () => {
  assert.equal(normalizeLangLabel('国语', 'suoni'), 'Tiếng Trung');
  assert.equal(normalizeLangLabel('粤语', 'suoni'), 'Tiếng Quảng Đông');
  assert.equal(normalizeLangLabel('中字', 'ffzy'), 'Phụ đề Trung');
  assert.equal(normalizeLangLabel('EN', 'archive'), 'Tiếng Anh');
  assert.equal(normalizeLangLabel('ja', 'bilibili'), 'Tiếng Nhật');
  assert.equal(normalizeLangLabel('Unknown', 'peertube'), null);
  assert.equal(normalizeLangLabel('und', 'vimeo'), null);
  assert.equal(normalizeLangLabel('Vietsub', 'phimapi'), 'Vietsub');

  assert.deepEqual(
    normalizeEpisodeProgress({
      type: 'series',
      episodeCurrent: '更新至第12集',
      episodeTotal: '24',
      episodeCount: 12,
    }),
    { episodeCurrent: 'Tập 12', episodeTotal: '24' }
  );
  assert.deepEqual(
    normalizeEpisodeProgress({
      type: 'series',
      episodeCurrent: '全24集',
      episodeTotal: null,
      episodeCount: 24,
    }),
    { episodeCurrent: 'Hoàn tất (24/24)', episodeTotal: '24' }
  );
  assert.deepEqual(
    normalizeEpisodeProgress({
      type: 'movie',
      episodeCurrent: 'HD中字',
      episodeTotal: '1',
      episodeCount: 1,
    }),
    { episodeCurrent: 'Full', episodeTotal: null }
  );

  assert.deepEqual(normalizeCountry({ countryCode: 'us', countryName: 'US', sourceKey: 'archive' }), {
    countryCode: 'au-my',
    countryName: 'Âu Mỹ',
  });
  assert.deepEqual(normalizeCountry({ countryCode: '', countryName: '中国大陆', sourceKey: 'suoni' }), {
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
  });
  assert.deepEqual(normalizeCountry({ countryCode: '', countryName: '未知地区', sourceKey: 'suoni' }), {
    countryCode: 'quoc-te',
    countryName: 'Quốc tế',
  });

  assert.equal(normalizeQualityLabel('2160p', 2160), '4K');
  assert.equal(normalizeQualityLabel('1080p', 1080), 'FHD');
  assert.equal(normalizeQualityLabel('720p', 720), 'HD');
  assert.equal(normalizeQualityLabel('360p', 360), 'SD');

  assert.equal(formatConciseDurationText(0), null);
  assert.equal(formatConciseDurationText(2700), '45m');
  assert.equal(formatConciseDurationText(5400), '1h30m');

  assert.equal(derivePosterAspect({ source: 'phimapi' }), 'portrait');
  assert.equal(derivePosterAspect({ source: 'suoni', slug: 'sn:1' }), 'portrait');
  assert.equal(derivePosterAspect({ source: 'bilibili', slug: 'bl:ss~200' }), 'portrait');
  assert.equal(derivePosterAspect({ source: 'bili_shortdrama', slug: 'bl:bv~BV1abc' }), 'landscape');
  assert.equal(derivePosterAspect({ source: 'yt_muse_vn', slug: 'yt:abc' }), 'landscape');

  assert.equal(derivePlaybackMode({ source: 'phimapi' }), 'native');
  assert.equal(derivePlaybackMode({ source: 'suoni', slug: 'sn:1' }), 'hybrid');
  assert.equal(derivePlaybackMode({ source: 'yt_muse_vn', slug: 'yt:abc' }), 'embed');

  assert.equal(cleanEpisodeTitle('第01集 HD中字', 1, { title: 'Test' }), 'Tập 1');
  assert.equal(cleanEpisodeTitle('Tập 1', 1, { title: 'Test' }), 'Tập 1');

  const summary = normalizeTitleSummary({
    slug: 'sn:99',
    source: 'suoni',
    type: 'movie',
    title: 'Sample',
    lang: '国语',
    quality: '2160p',
    episodeCurrent: 'HD中字',
    episodeTotal: '1',
    episodeCount: 1,
    countryName: '中国大陆',
    durationSeconds: 0,
    durationText: '00:00',
  });
  assert.equal(summary.lang, 'Tiếng Trung');
  assert.equal(summary.quality, '4K');
  assert.equal(summary.episodeCurrent, 'Full');
  assert.equal(summary.episodeTotal, null);
  assert.equal(summary.countryCode, 'trung-quoc');
  assert.equal(summary.countryName, 'Trung Quốc');
  assert.equal(summary.durationText, null);
  assert.equal(summary.posterAspect, 'portrait');
  assert.equal(summary.playbackMode, 'hybrid');

  const detail = normalizeTitleDetail({
    slug: 'yt:demo123',
    source: 'yt_muse_vn',
    type: 'movie',
    title: 'Muse Demo',
    lang: 'EN',
    durationSeconds: 1800,
    episodes: [
      {
        id: 'ep-yt-1',
        title: 'Episode 01',
        episodeNumber: 1,
        streamType: 'embed',
        availableServers: ['YouTube'],
      },
    ],
  });
  assert.equal(detail.posterAspect, 'landscape');
  assert.equal(detail.playbackMode, 'embed');
  assert.equal(detail.durationText, '30m');
  assert.equal(detail.supportsDownload, false);
  assert.equal(detail.episodes[0].supportsDownload, false);
  assert.equal(detail.episodes[0].title, 'Tập 1');
});

test('Stage 3A: enriched source schema, home cardAspect, relatedTitles fallback, and category/source filter parity', async () => {
  const sources = getCatalogSourcesStatus();
  assert.ok(sources.length >= 400);
  const ytMuse = sources.find((s) => s.key === 'yt_muse_vn');
  assert.ok(ytMuse);
  assert.equal(ytMuse.family, 'youtube');
  assert.equal(ytMuse.parentSource, 'youtube');
  assert.equal(ytMuse.playbackMode, 'embed');
  assert.equal(ytMuse.posterAspect, 'landscape');
  assert.equal(ytMuse.contentLanguage, 'vi');
  assert.equal(ytMuse.isFeatured, true);

  assert.equal(matchesSourceFilter('bili_anime_jp', 'bilibili'), true);
  assert.equal(matchesSourceFilter('yt_muse_vn', 'youtube'), true);
  assert.equal(matchesSourceFilter('suoni', 'bilibili'), false);

  assert.equal(matchesCategoryFilter({ type: 'movie', genres: [] }, 'movies'), true);
  assert.equal(matchesCategoryFilter({ type: 'series', genres: [] }, 'movies'), false);
  assert.equal(
    matchesCategoryFilter({ type: 'movie', genres: [{ slug: 'hoat-hinh' }] }, 'animation'),
    true
  );

  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const savedProviderEnv = snapshotAndClearProviderEnv();
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'stage3a-agg-'));

  clearPhimApiCache();
  clearDailymotionCache();
  clearAggregatorCache();
  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.dailymotionApiBaseUrl = 'https://api.dailymotion.test';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  const dmFeed = [
    {
      id: 'x9dm01',
      title: 'Action Film 1',
      thumbnail_720_url: 'https://dm.test/1.jpg',
      duration: 5400,
      created_time: 1730000000,
      views_total: 12000,
      language: 'en',
      country: 'US',
      channel: 'film',
      embed_url: 'https://geo.dailymotion.com/player.html?video=x9dm01',
    },
    {
      id: 'x9dm02',
      title: 'Action Film 2',
      thumbnail_720_url: 'https://dm.test/2.jpg',
      duration: 4800,
      created_time: 1730000100,
      views_total: 8000,
      language: 'en',
      country: 'US',
      channel: 'film',
      embed_url: 'https://geo.dailymotion.com/player.html?video=x9dm02',
    },
  ];

  globalThis.fetch = async (input) => {
    const url = typeof input === 'string' ? input : input.url;
    if (url.includes('phimapi.test')) {
      return jsonResponse({
        status: true,
        items: [
          {
            slug: 'phim-demo-1',
            name: 'Phim Demo 1',
            origin_name: 'Phim Demo 1',
            poster_url: 'https://img.phimapi.test/1.jpg',
            thumb_url: 'https://img.phimapi.test/1b.jpg',
            type: 'single',
            year: 2025,
            lang: 'Vietsub',
            quality: 'FHD',
            episode_current: 'Full',
          },
        ],
        data: {
          items: [
            {
              slug: 'phim-demo-1',
              name: 'Phim Demo 1',
              origin_name: 'Phim Demo 1',
              poster_url: 'https://img.phimapi.test/1.jpg',
              thumb_url: 'https://img.phimapi.test/1b.jpg',
              type: 'single',
              year: 2025,
              lang: 'Vietsub',
              quality: 'FHD',
              episode_current: 'Full',
            },
          ],
          params: { pagination: { totalItems: 1 } },
        },
      });
    }
    if (url.includes('api.dailymotion.test/video/x9dm01')) {
      return jsonResponse({ ...dmFeed[0], description: 'First action film on Dailymotion.' });
    }
    if (url.includes('api.dailymotion.test/videos')) {
      return jsonResponse({ list: dmFeed, total: 2 });
    }
    return jsonResponse({}, 404);
  };

  try {
    const home = await getAggregatedHomeCatalog({ forceRefresh: true });
    const indieRail = home.rails.find((r) => r.key === 'indie');
    assert.ok(indieRail);
    assert.equal(indieRail.cardAspect, 'landscape');
    assert.ok(indieRail.items.some((i) => i.source === 'dailymotion'));
    const latestRail = home.rails.find((r) => r.key === 'latest');
    assert.ok(latestRail);
    assert.equal(latestRail.cardAspect, 'portrait');

    const dmSeriesOnly = await getAggregatedLatestTitles({
      source: 'dailymotion',
      category: 'series',
    });
    assert.equal(dmSeriesOnly.items.length, 0);

    const dmTopRatedSearch = await searchAggregatedTitles({
      source: 'dailymotion',
      category: 'top-rated',
      page: 1,
      limit: 10,
    });
    assert.equal(dmTopRatedSearch.items.length, 2);
    assert.equal(dmTopRatedSearch.items[0].source, 'dailymotion');
    assert.equal(dmTopRatedSearch.items[0].countryCode, 'au-my');
    assert.equal(dmTopRatedSearch.items[0].countryName, 'Âu Mỹ');
    assert.equal(dmTopRatedSearch.items[0].lang, 'Tiếng Anh');

    const dmDetail = await getAggregatedTitleBySlug('dm:x9dm01');
    assert.equal(dmDetail.posterAspect, 'landscape');
    assert.equal(dmDetail.playbackMode, 'embed');
    assert.equal(dmDetail.supportsDownload, false);
    assert.ok(Array.isArray(dmDetail.relatedTitles));
    assert.ok(dmDetail.relatedTitles.some((r) => r.slug === 'dm:x9dm02'));
    assert.equal(
      dmDetail.relatedTitles.some((r) => r.slug === 'dm:x9dm01'),
      false
    );
  } finally {
    clearPhimApiCache();
    clearDailymotionCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    restoreProviderEnv(savedProviderEnv);
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

test('source-normalizer sanitizes playback server labels and public catalog/detail/home payloads', () => {
  assert.equal(formatPlaybackServerLabel('KKPhim • #Hà Nội (Vietsub)', 0), 'Máy chủ 1 · Vietsub');
  assert.equal(formatPlaybackServerLabel('Thuyết Minh #1', 1), 'Máy chủ 2 · Thuyết minh');
  assert.equal(formatPlaybackServerLabel('NguonC Lồng Tiếng', 2), 'Máy chủ 3 · Lồng tiếng');
  assert.equal(formatPlaybackServerLabel('PeerTube HLS', 0), 'Máy chủ 1');
  assert.equal(formatPlaybackServerLabel('Bilibili Embed', 1), 'Máy chủ 2');
  assert.equal(formatPlaybackServerLabel('snm3u8', 2), 'Máy chủ 3');
  assert.equal(formatPlaybackServerLabel('Default', 3), 'Máy chủ 4');
  assert.equal(formatPlaybackServerLabel('Widevine DRM', 4), 'Máy chủ 5');

  const sanitizedSources = sanitizePlaybackSources([
    {
      id: 's1',
      label: 'KKPhim • Vietsub #1',
      serverName: 'KKPhim • Vietsub #1',
      streamType: 'hls',
      isEmbed: false,
      manifestUrl: 'https://cdn.test/1.m3u8',
      directManifestUrl: 'https://cdn.test/1.m3u8',
      isDefault: true,
    },
    {
      id: 's2',
      label: 'Bilibili Embed',
      serverName: 'Bilibili Embed',
      streamType: 'embed',
      isEmbed: true,
      manifestUrl: 'https://embed.test/2',
      directManifestUrl: 'https://embed.test/2',
      isDefault: false,
    },
  ]);
  assert.equal(sanitizedSources[0].label, 'Máy chủ 1 · Vietsub');
  assert.equal(sanitizedSources[0].serverName, 'Máy chủ 1 · Vietsub');
  assert.equal(sanitizedSources[0].manifestUrl, 'https://cdn.test/1.m3u8');
  assert.equal(sanitizedSources[1].label, 'Máy chủ 2');
  assert.equal(sanitizedSources[1].serverName, 'Máy chủ 2');
  assert.equal(sanitizedSources[1].isEmbed, true);

  const summary = sanitizePublicTitleSummary({
    slug: 'demo',
    title: 'Demo',
    source: 'suoni',
    sourceLabel: 'SuoNi 4K',
    provider: 'suoni',
    providerLabel: 'SuoNi',
  });
  assert.deepEqual(summary, { slug: 'demo', title: 'Demo' });

  const detail = sanitizePublicTitleDetail({
    slug: 'demo',
    title: 'Demo',
    source: 'phimapi',
    sourceLabel: 'KKPhim',
    provider: 'kkphim',
    providerLabel: 'KKPhim',
    relatedTitles: [{ slug: 'rel', title: 'Rel', source: 'nguonc', sourceLabel: 'Nguồn C' }],
    episodes: [
      { id: 'ep1', availableServers: ['KKPhim • #Hà Nội (Vietsub)', 'Thuyết Minh #1', 'snm3u8'] },
    ],
    seasons: [
      {
        id: 's1',
        episodes: [{ id: 'ep1', availableServers: ['Bilibili Embed', 'Lồng Tiếng'] }],
      },
    ],
    seoMeta: {
      quality: '4K',
      source: 'suoni',
      sourceLabel: 'SuoNi 4K',
      provider: 'suoni',
      providerLabel: 'SuoNi',
    },
  });
  assert.equal('source' in detail, false);
  assert.equal('sourceLabel' in detail, false);
  assert.equal('provider' in detail, false);
  assert.equal('providerLabel' in detail, false);
  assert.deepEqual(detail.relatedTitles, [{ slug: 'rel', title: 'Rel' }]);
  assert.deepEqual(detail.episodes[0].availableServers, [
    'Máy chủ 1 · Vietsub',
    'Máy chủ 2 · Thuyết minh',
    'Máy chủ 3',
  ]);
  assert.deepEqual(detail.seasons[0].episodes[0].availableServers, [
    'Máy chủ 1',
    'Máy chủ 2 · Lồng tiếng',
  ]);
  assert.deepEqual(detail.seoMeta, { quality: '4K' });

  const home = sanitizePublicHomeCatalog({
    featured: { slug: 'f', title: 'Featured', source: 'vsmov', sourceLabel: 'Phim4K' },
    rails: [
      {
        key: 'ultra-hd',
        title: 'Phim 4K chọn lọc',
        items: [{ slug: 'u1', title: 'U1', source: 'suoni', sourceLabel: 'SuoNi 4K' }],
      },
    ],
    sources: [{ key: 'phimapi', label: 'KKPhim' }],
  });
  assert.deepEqual(home.featured, { slug: 'f', title: 'Featured' });
  assert.deepEqual(home.rails[0].items, [{ slug: 'u1', title: 'U1' }]);
  assert.deepEqual(home.sources, []);
});

test('GET /v1/catalog/sources requires admin role, curated home rails hide provider brands, and errorHandler sanitizes upstream errors', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalSupabaseUrl = env.supabaseUrl;
  const originalJwtAud = env.supabaseJwtAud;
  const originalDataDir = env.dataDir;
  const savedProviderEnv = snapshotAndClearProviderEnv();

  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'catalog-privacy-test-'));
  const { privateKey, publicKey } = await generateKeyPair('RS256');
  const publicJwk = await exportJWK(publicKey);
  publicJwk.kid = 'catalog-privacy-kid';
  publicJwk.alg = 'RS256';
  publicJwk.use = 'sig';

  const jwksServer = http.createServer((req, res) => {
    if (req.url === '/auth/v1/.well-known/jwks.json') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ keys: [publicJwk] }));
      return;
    }
    res.writeHead(404);
    res.end();
  });
  await new Promise((resolve) => jwksServer.listen(0, '127.0.0.1', resolve));
  const jwksUrl = `http://127.0.0.1:${jwksServer.address().port}`;

  const app = createApp();
  const apiServer = http.createServer(app);
  await new Promise((resolve) => apiServer.listen(0, '127.0.0.1', resolve));
  const apiUrl = `http://127.0.0.1:${apiServer.address().port}`;

  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.supabaseUrl = jwksUrl;
  env.supabaseJwtAud = 'authenticated';
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.suoniBaseUrl = 'https://suoni.test';
  env.changzhangBaseUrl = 'https://changzhang.test';
  env.ffzyBaseUrl = 'https://ffzy.test';
  env.peerTubeSearchBaseUrl = 'https://peertube.test';
  clearPhimApiCache();
  clearMacCmsCache();
  clearPeerTubeCache();
  clearAggregatorCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  globalThis.fetch = async (url, init) => {
    const parsed = new URL(url);
    if (parsed.hostname === '127.0.0.1') {
      return originalFetch(url, init);
    }
    if (parsed.hostname === 'phimapi.test') {
      if (parsed.pathname === '/danh-sach/phim-moi-cap-nhat-v3') {
        return jsonResponse({
          items: [{ slug: 'kk-home', name: 'KK Home', type: 'single' }],
          pagination: { totalItems: 1 },
        });
      }
      if (parsed.pathname === '/the-loai' || parsed.pathname === '/quoc-gia') {
        return jsonResponse([]);
      }
      return jsonResponse({ data: { items: [], params: { pagination: { totalItems: 0 } } } });
    }
    if (parsed.hostname === 'suoni.test') {
      return jsonResponse({
        code: 1,
        total: 1,
        list: [
          {
            vod_id: 62001,
            type_id: 62,
            vod_name: 'Demo 4K',
            type_name: '4K电影',
            vod_area: '美国',
            vod_remarks: '4K',
            vod_pic: 'https://cdn.suoni.test/62001.jpg',
            vod_play_from: 'snm3u8',
            vod_play_url: '4K$https://cdn.suoni.test/1.m3u8',
          },
        ],
      });
    }
    if (parsed.hostname === 'changzhang.test') {
      return jsonResponse({
        code: 1,
        total: 1,
        list: [
          {
            vod_id: 7001,
            type_id: 1,
            vod_name: 'Demo CN',
            type_name: '国产剧',
            vod_area: '中国大陆',
            vod_remarks: 'Tập 1',
            vod_pic: 'https://cdn.cz.test/7001.jpg',
            vod_play_from: 'czm3u8',
            vod_play_url: 'Ep1$https://cdn.cz.test/1.m3u8',
          },
        ],
      });
    }
    if (parsed.hostname === 'ffzy.test') {
      return jsonResponse({
        code: 1,
        total: 1,
        list: [
          {
            vod_id: 4001,
            type_id: 6,
            vod_name: 'Demo Asia',
            type_name: '动作片',
            vod_area: '韩国',
            vod_remarks: 'HD',
            vod_pic: 'https://cdn.ff.test/4001.jpg',
            vod_play_from: 'ffm3u8',
            vod_play_url: 'HD$https://cdn.ff.test/1.m3u8',
          },
        ],
      });
    }
    if (parsed.hostname === 'peertube.test') {
      return jsonResponse({
        total: 1,
        data: [
          {
            uuid: '11111111-1111-4111-8111-111111111111',
            name: 'Indie Short',
            duration: 900,
            account: { host: 'pt.example.org', name: 'creator' },
          },
        ],
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const signRoleToken = (sub, role) =>
      new SignJWT({ email: `${role}@example.com`, app_metadata: { role } })
        .setProtectedHeader({ alg: 'RS256', kid: publicJwk.kid })
        .setIssuer(`${jwksUrl}/auth/v1`)
        .setAudience('authenticated')
        .setSubject(sub)
        .setIssuedAt()
        .setExpirationTime('10m')
        .sign(privateKey);

    const unauthRes = await originalFetch(`${apiUrl}/v1/catalog/sources`);
    assert.equal(unauthRes.status, 401);

    const viewerToken = await signRoleToken('viewer-1', 'viewer');
    const viewerRes = await originalFetch(`${apiUrl}/v1/catalog/sources`, {
      headers: { Authorization: `Bearer ${viewerToken}` },
    });
    assert.equal(viewerRes.status, 403);

    const adminToken = await signRoleToken('admin-1', 'admin');
    const adminRes = await originalFetch(`${apiUrl}/v1/catalog/sources`, {
      headers: { Authorization: `Bearer ${adminToken}` },
    });
    assert.equal(adminRes.status, 200);
    const adminSources = await adminRes.json();
    assert.equal(adminSources.length, 403);

    const homeRes = await originalFetch(`${apiUrl}/v1/catalog/home?refresh=1`);
    assert.equal(homeRes.status, 200);
    const home = await homeRes.json();
    assert.deepEqual(home.sources, []);
    assert.equal('source' in home.featured, false);
    assert.equal('sourceLabel' in home.featured, false);
    const railKeys = home.rails.map((r) => r.key);
    assert.ok(railKeys.includes('latest'));
    assert.ok(railKeys.includes('ultra-hd'));
    assert.ok(railKeys.includes('china'));
    assert.ok(railKeys.includes('asia'));
    assert.ok(railKeys.includes('indie'));
    const forbiddenBrandRe =
      /(?:kkphim|phimapi|nguonc|nguồn\s*c|suoni|zuida|niuniu|wujin|ruyi|shandian|baofeng|liangzi|dytt|modu|youzhi|hongniu|feifan|ikun|bilibili|changzhang|k20|peertube|dailymotion|youtube)/i;
    for (const rail of home.rails) {
      assert.equal(
        forbiddenBrandRe.test(rail.title),
        false,
        `Rail title leaked provider brand: ${rail.title}`
      );
      for (const item of rail.items) {
        assert.equal('source' in item, false);
        assert.equal('sourceLabel' in item, false);
        assert.equal('provider' in item, false);
        assert.equal('providerLabel' in item, false);
      }
    }

    const ultraHd = await getAggregatedLatestTitles({ category: 'ultra-hd', page: 1, limit: 10 });
    assert.ok(ultraHd.items.some((item) => item.source === 'suoni'));
    const china = await getAggregatedLatestTitles({ category: 'china', page: 1, limit: 10 });
    assert.ok(china.items.some((item) => item.source === 'changzhang'));
    const asia = await getAggregatedLatestTitles({ category: 'asia', page: 1, limit: 10 });
    assert.ok(asia.items.some((item) => item.source === 'ffzy'));
    const indie = await getAggregatedLatestTitles({ category: 'indie', page: 1, limit: 10 });
    assert.ok(indie.items.some((item) => item.source === 'peertube'));

    const callErrorHandler = (err) => {
      let statusCode = null;
      let payload = null;
      const res = {
        headersSent: false,
        status(code) {
          statusCode = code;
          return this;
        },
        json(body) {
          payload = body;
          return this;
        },
      };
      errorHandler(err, {}, res, () => {});
      return { statusCode, payload };
    };

    const notFound = callErrorHandler(new HttpError(404, 'Title not found on SuoNi 4K'));
    assert.equal(notFound.statusCode, 404);
    assert.equal(notFound.payload.message, 'Không tìm thấy phim hoặc nội dung hiện không khả dụng.');

    const misconfigured = callErrorHandler(
      new HttpError(503, 'PHIMAPI_BASE_URL is not configured')
    );
    assert.equal(misconfigured.statusCode, 503);
    assert.equal(
      misconfigured.payload.message,
      'Tạm thời không thể tải dữ liệu phim. Vui lòng thử lại sau.'
    );

    const badParam = callErrorHandler(new HttpError(400, 'Unsupported Foo source: bar'));
    assert.equal(badParam.statusCode, 400);
    assert.equal(badParam.payload.message, 'Tham số yêu cầu không hợp lệ.');

    const unrelated = callErrorHandler(new HttpError(404, 'Episode not found'));
    assert.equal(unrelated.payload.message, 'Episode not found');
  } finally {
    clearPhimApiCache();
    clearMacCmsCache();
    clearPeerTubeCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.supabaseUrl = originalSupabaseUrl;
    env.supabaseJwtAud = originalJwtAud;
    env.dataDir = originalDataDir;
    restoreProviderEnv(savedProviderEnv);
    await new Promise((resolve) => apiServer.close(resolve));
    await new Promise((resolve) => jwksServer.close(resolve));
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('mergeAndDeduplicateItems groups cross-source duplicates by imdbId/tmdbId/title+year, retains richest metadata & clean slug, and avoids false merges', () => {
  const maccmsCard = {
    id: 'ff-1',
    slug: 'ff:99812',
    type: 'movie',
    title: 'Spider-Man: No Way Home',
    originalTitle: 'Spider-Man: No Way Home',
    synopsis: 'Short blurb.',
    releaseYear: 2021,
    posterUrl: 'https://img.nguonc.com/small.jpg',
    backdropUrl: 'https://img.nguonc.com/small.jpg',
    rating: 7.5,
    voteCount: 10,
    imdbId: 'tt10872600',
    genres: [{ slug: 'hanh-dong', name: 'Hành Động' }],
    source: 'ffzy',
  };
  const phimApiCard = {
    id: 'phim-1',
    slug: 'nguoi-nhen-khong-con-nha',
    type: 'movie',
    title: 'Người Nhện: Không Còn Nhà',
    originalTitle: 'Spider-Man: No Way Home',
    synopsis: 'Peter Parker đối mặt đa vũ trụ sau khi danh tính Người Nhện bị bại lộ trước toàn thế giới.',
    releaseYear: 2021,
    posterUrl: 'https://image.tmdb.org/t/p/w780/poster.jpg',
    backdropUrl: 'https://image.tmdb.org/t/p/w1280/backdrop.jpg',
    rating: 8.6,
    voteCount: 500000,
    tmdbId: '634649',
    genres: [{ slug: 'vien-tuong', name: 'Viễn Tưởng' }],
    source: 'phimapi',
  };
  const seriesSameTitle = {
    id: 'series-1',
    slug: 'nguoi-nhen-series',
    type: 'series',
    title: 'Người Nhện: Không Còn Nhà',
    originalTitle: 'Spider-Man: No Way Home',
    releaseYear: 2021,
    imdbId: 'tt10872600',
    tmdbId: '634649',
  };
  const shortTitleA = {
    id: 'short-a',
    slug: 'it-a',
    type: 'movie',
    title: 'It',
    releaseYear: 2017,
  };
  const shortTitleB = {
    id: 'short-b',
    slug: 'it-b',
    type: 'movie',
    title: 'It',
    releaseYear: 2017,
  };
  const missingYearA = {
    id: 'ny-a',
    slug: 'missing-year-a',
    type: 'movie',
    title: 'The Great Adventure',
    releaseYear: null,
  };
  const missingYearB = {
    id: 'ny-b',
    slug: 'missing-year-b',
    type: 'movie',
    title: 'The Great Adventure',
    releaseYear: null,
  };

  const merged = mergeAndDeduplicateItems(
    [maccmsCard, shortTitleA, missingYearA],
    [phimApiCard, seriesSameTitle, shortTitleB, missingYearB]
  );

  assert.equal(merged.length, 6);
  const spiderMerged = merged[0];
  assert.equal(spiderMerged.slug, 'nguoi-nhen-khong-con-nha');
  assert.equal(spiderMerged.title, 'Người Nhện: Không Còn Nhà');
  assert.equal(spiderMerged.imdbId, 'tt10872600');
  assert.equal(spiderMerged.tmdbId, '634649');
  assert.equal(spiderMerged.rating, 8.6);
  assert.equal(spiderMerged.voteCount, 500000);
  assert.equal(spiderMerged.posterUrl, 'https://image.tmdb.org/t/p/w780/poster.jpg');
  assert.equal(spiderMerged.backdropUrl, 'https://image.tmdb.org/t/p/w1280/backdrop.jpg');
  assert.equal(spiderMerged.synopsis, phimApiCard.synopsis);
  assert.deepEqual(
    spiderMerged.genres.map((g) => g.slug).sort(),
    ['hanh-dong', 'vien-tuong']
  );

  assert.ok(merged.some((item) => item.slug === 'nguoi-nhen-series' && item.type === 'series'));
  assert.ok(merged.some((item) => item.slug === 'it-a'));
  assert.ok(merged.some((item) => item.slug === 'it-b'));
  assert.ok(merged.some((item) => item.slug === 'missing-year-a'));
  assert.ok(merged.some((item) => item.slug === 'missing-year-b'));
});

test('fuzzy typo relevance ranks exact matches cleanly above fuzzy typo matches and caches recommendations with capped fan-out', async () => {
  const exactScore = scoreTitleRelevance(
    { title: 'Người Nhện: Không Còn Nhà', originalTitle: 'Spider-Man: No Way Home' },
    [normalizeSearchText('nguoi nhen')],
    ['nguoi nhen']
  );
  const fuzzyScore = scoreTitleRelevance(
    { title: 'Người Nhện: Không Còn Nhà', originalTitle: 'Spider-Man: No Way Home' },
    [normalizeSearchText('nguo nhen')],
    ['nguo nhen']
  );
  const avngerScore = scoreTitleRelevance(
    { title: 'Biệt Đội Siêu Anh Hùng', originalTitle: 'Avengers: Endgame' },
    [normalizeSearchText('avnger')],
    ['avnger']
  );
  assert.ok(exactScore > fuzzyScore);
  assert.ok(fuzzyScore > 0);
  assert.ok(avngerScore > 0);

  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const savedProviderEnv = snapshotAndClearProviderEnv();
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = 'https://nguonc.test';
  clearPhimApiCache();
  clearNguonCCache();
  clearAggregatorCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  let upstreamCalls = 0;
  let nguoncCalls = 0;

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'nguonc.test') {
      nguoncCalls += 1;
      return jsonResponse({ status: 'success', items: [] });
    }
    upstreamCalls += 1;
    if (parsed.pathname.startsWith('/v1/api/the-loai/')) {
      return jsonResponse({
        data: {
          items: [
            {
              slug: `rec-${parsed.pathname.split('/').pop()}`,
              name: 'Phim Gợi Ý',
              type: 'single',
              tmdb: { vote_average: 8.2, vote_count: 100 },
              category: [{ slug: 'hanh-dong', name: 'Hành Động' }],
              country: [{ slug: 'han-quoc', name: 'Hàn Quốc' }],
            },
          ],
          params: { pagination: { totalItems: 1 } },
        },
      });
    }
    return jsonResponse({ data: { items: [], params: { pagination: { totalItems: 0 } } } });
  };

  try {
    resetProviderHealthForTests();
    recordProviderFailure('nguonc', 'timeout');
    recordProviderFailure('nguonc', 'timeout');
    recordProviderFailure('nguonc', 'timeout');
    assert.equal(shouldSkipProvider('nguonc'), true);

    const first = await getPersonalizedRecommendations({
      preferredGenres: ['hanh-dong', 'vien-tuong'],
      preferredCountries: ['han-quoc'],
      excludeSlugs: ['done-1'],
      limit: 6,
    });
    assert.ok(first.items.length >= 1);
    assert.equal(nguoncCalls, 0);
    const callsAfterFirst = upstreamCalls;
    assert.ok(callsAfterFirst <= 2);

    const second = await getPersonalizedRecommendations({
      preferredGenres: ['HANH-DONG', 'vien-tuong'],
      preferredCountries: ['HAN-QUOC'],
      excludeSlugs: ['DONE-1'],
      limit: 6,
    });
    assert.deepEqual(second, first);
    assert.equal(upstreamCalls, callsAfterFirst);
  } finally {
    globalThis.fetch = originalFetch;
    dns.lookup = originalLookup;
    restoreProviderEnv(savedProviderEnv);
    clearPhimApiCache();
    clearNguonCCache();
    clearAggregatorCache();
  }
});

import { localizeCatalogTitles } from '../metadata/title-translation.service.js';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import {
  enrichItemsWithReleaseDates,
  enrichTitleDetailMetadata,
  isLowResBackdropUrl,
} from '../metadata/metadata-enrichment.service.js';
import { getAcFunFilms, isAcFunSource } from './acfun.live.js';
import { getAiFilms } from './ai-films.live.js';
import { getBilibiliFilms, isBilibiliSource } from './bilibili.live.js';
import {
  getDailymotionChannelFilms,
  getDailymotionFilms,
  isDailymotionChannelSource,
} from './dailymotion.live.js';
import {
  getArchiveCollectionFilms,
  getArchiveFeatureFilms,
  isArchiveCollectionSource,
} from './internet-archive.live.js';
import { getMacCmsLatest, hasMacCmsCategory, MACCMS_PROVIDER_KEYS } from './maccms.live.js';
import { getK20Films, isK20Source } from './k20-anime.live.js';
import { getNasaFilms, isNasaSource } from './nasa.live.js';
import { getNguonCLatest, getNguonCTitleBySlug, searchNguonCTitles } from './nguonc.live.js';
import { getOdyseeFilms, isOdyseeSource } from './odysee.live.js';
import { getOPhimLatest } from './ophim.live.js';
import {
  getPeerTubeFilms,
  getPeerTubeInstanceFilms,
  isPeerTubeInstanceSource,
} from './peertube.live.js';
import {
  getLivePhimApiCategory,
  getLiveTaxonomies,
  getLiveTitleBySlug,
  searchLiveTitles,
} from './phimapi.live.js';
import {
  getProviderPriorityScore,
  runWithProviderCacheBypass,
  runWithProviderCircuit,
  shouldSkipProvider,
} from './provider-utils.js';
import { mergeCanonicalGenres } from './taxonomy.js';
import { normalizeTitleSummary } from './source-normalizer.js';
import { getVimeoFilms, isVimeoSource } from './vimeo.live.js';
import { getVsmovByCountry, getVsmovLatest, getVsmovTitleBySlug } from './vsmov.live.js';
import { getWikimediaFilms, isWikimediaSource } from './wikimedia.live.js';
import { getYouTubeFilms, isYouTubeSource } from './youtube.live.js';
import {
  indexItems,
  mergeAndDeduplicateItems,
  sortByModifiedDesc,
  interleaveAndDeduplicateByRawSlug,
  compareUpcomingItems,
  HOME_CACHE_TTL_MS,
  HOME_STALE_TTL_MS,
  homeCache,
  buildUpcomingGroups,
  enrichItemsWithDatasetRatings,
  computeBayesianScore,
  parseModifiedTime,
  VALID_SOURCES,
  VALID_CATEGORIES,
} from './aggregator.state.js';
import { getCatalogSourcesStatus, matchesCategoryFilter } from './aggregator.sources.js';

let homeCatalogCacheEntry = null;

let homeCatalogInFlight = null;

let homeCatalogForceInFlight = null;

let homeCatalogGeneration = 0;

const UPCOMING_CACHE_TTL_MS = 10 * 60 * 1000;

function runTrackedProvider(providerKey, taskFn, fallback = { items: [], total: 0 }) {
  if (shouldSkipProvider(providerKey)) {
    return Promise.resolve(fallback);
  }
  return runWithProviderCircuit(providerKey, taskFn, { fallbackValue: fallback, rethrow: false });
}

function orderByProviderPriority(entries, getKey) {
  return [...entries].sort((a, b) => getProviderPriorityScore(getKey(b)) - getProviderPriorityScore(getKey(a)));
}

function orderBucketsByProviderPriority(keyedBuckets) {
  return orderByProviderPriority(keyedBuckets, ([key]) => key).map(([, items]) => items);
}

async function hydrateHeroCandidates(items) {
  if (!Array.isArray(items) || items.length === 0) {
    return items;
  }
  const hydrated = [...items];
  const candidateLimit = Math.min(5, hydrated.length);
  const targets = [];

  for (let i = 0; i < candidateLimit; i += 1) {
    const candidate = hydrated[i];
    if (
      candidate &&
      (!candidate.synopsis ||
        !candidate.imdbId ||
        isLowResBackdropUrl(candidate.backdropUrl, candidate.posterUrl))
    ) {
      targets.push({ index: i, item: candidate });
    }
  }

  if (targets.length === 0) {
    return hydrated;
  }

  await Promise.allSettled(
    targets.map(async ({ index, item }) => {
      try {
        const detail = /^nc:/i.test(item.slug)
          ? await getNguonCTitleBySlug(item.slug)
          : /^vs:/i.test(item.slug)
            ? await getVsmovTitleBySlug(item.slug)
            : await getLiveTitleBySlug(item.slug);
        if (!detail) {
          return;
        }
        const enrichedDetail = await enrichTitleDetailMetadata(detail);
        hydrated[index] = {
          ...item,
          synopsis: item.synopsis || enrichedDetail.synopsis || null,
          durationText: item.durationText || enrichedDetail.durationText || null,
          durationMinutes: item.durationMinutes ?? enrichedDetail.durationMinutes ?? null,
          status: item.status || enrichedDetail.status || null,
          statusLabel: item.statusLabel || enrichedDetail.statusLabel || null,
          isUpcoming: Boolean(item.isUpcoming || enrichedDetail.isUpcoming),
          releaseDate: item.releaseDate || enrichedDetail.releaseDate || null,
          releaseMonth: item.releaseMonth ?? enrichedDetail.releaseMonth ?? null,
          releaseYear: item.releaseYear ?? enrichedDetail.releaseYear ?? null,
          releaseLabel: item.releaseLabel || enrichedDetail.releaseLabel || null,
          ageRating: item.ageRating || enrichedDetail.ageRating || null,
          rating: item.rating ?? enrichedDetail.rating ?? null,
          voteCount: item.voteCount ?? enrichedDetail.voteCount ?? null,
          posterUrl: enrichedDetail.posterUrl || item.posterUrl || null,
          backdropUrl: enrichedDetail.backdropUrl || item.backdropUrl || null,
          imdbId: enrichedDetail.imdbId || item.imdbId || null,
          tmdbId: enrichedDetail.tmdbId || item.tmdbId || null,
        };
      } catch {
        // Non-fatal hero candidate hydration
      }
    })
  );

  return hydrated;
}

async function localizeHomeRails(lists) {
  const uniqueItems = [];
  const seenKeys = new Set();
  for (const list of lists) {
    if (!Array.isArray(list)) continue;
    for (let i = 0; i < list.length; i += 1) {
      const item = list[i];
      if (!item || typeof item !== 'object') continue;
      const key = item.slug || `__row:${uniqueItems.length}`;
      if (!seenKeys.has(key)) {
        seenKeys.add(key);
        uniqueItems.push(item);
      }
    }
  }
  const localizedUnique = await localizeCatalogTitles(uniqueItems, {
    maxUncached: 350,
    timeoutMs: 5000,
  });
  const bySlug = new Map();
  for (let i = 0; i < uniqueItems.length; i += 1) {
    const loc = normalizeTitleSummary(localizedUnique[i]);
    if (loc?.slug) {
      bySlug.set(loc.slug, loc);
    }
  }
  return lists.map((list) =>
    Array.isArray(list)
      ? list.map((item) => (item?.slug && bySlug.get(item.slug)) || normalizeTitleSummary(item))
      : list
  );
}

async function finalizeLatestResult(res, localizeOptions = undefined) {
  const items = Array.isArray(res?.items) ? res.items : [];
  const localized = items.length > 0 ? await localizeCatalogTitles(items, localizeOptions) : [];
  const normalized = localized.map((item) => normalizeTitleSummary(item));
  indexItems(normalized);
  return { ...res, items: normalized };
}

async function fetchVietnameseCatalog({ page = 1, limit = 24 } = {}) {
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;
  const providerSpecs = [
    env.phimApiBaseUrl
      ? {
          key: 'phimapi',
          run: () => searchLiveTitles({ country: 'viet-nam', page: safePage, limit: safeLimit }),
        }
      : null,
    env.nguoncBaseUrl
      ? {
          key: 'nguonc',
          run: () =>
            searchNguonCTitles({ country: 'viet-nam', page: safePage, limit: safeLimit, prefixSlug: true }),
        }
      : null,
    env.vsmovBaseUrl
      ? {
          key: 'vsmov',
          run: () =>
            getVsmovByCountry({ country: 'viet-nam', page: safePage, limit: safeLimit, prefixSlug: true }),
        }
      : null,
  ].filter(Boolean);

  const settled = await Promise.allSettled(
    providerSpecs.map((spec) => runTrackedProvider(spec.key, spec.run))
  );

  let merged = [];
  let total = 0;
  for (const outcome of settled) {
    if (outcome.status === 'fulfilled' && outcome.value) {
      merged = mergeAndDeduplicateItems(merged, outcome.value.items || []);
      total += Number(outcome.value.total) || 0;
    }
  }

  const rawItems = sortByModifiedDesc(merged).slice(0, safeLimit);
  return finalizeLatestResult({
    items: rawItems,
    total: Math.max(total, rawItems.length),
    page: safePage,
    limit: safeLimit,
  });
}

async function fetchInternationalCatalog({ page = 1, limit = 24 } = {}) {
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;
  const primarySpecs = [
    env.phimApiBaseUrl
      ? { key: 'phimapi', run: () => searchLiveTitles({ country: 'au-my', page: safePage, limit: 12 }) }
      : null,
    env.phimApiBaseUrl
      ? { key: 'phimapi', run: () => searchLiveTitles({ country: 'han-quoc', page: safePage, limit: 8 }) }
      : null,
    env.nguoncBaseUrl
      ? {
          key: 'nguonc',
          run: () => searchNguonCTitles({ country: 'au-my', page: safePage, limit: 10, prefixSlug: true }),
        }
      : null,
    env.vsmovBaseUrl
      ? {
          key: 'vsmov',
          run: () => getVsmovByCountry({ country: 'au-my', page: safePage, limit: 10, prefixSlug: true }),
        }
      : null,
  ].filter(Boolean);

  const secondarySpecs = orderByProviderPriority(
    [
      env.suoniBaseUrl
        ? {
            key: 'suoni',
            run: () =>
              getMacCmsLatest({ providerKey: 'suoni', category: 'international', page: safePage, limit: 8 }),
          }
        : null,
      env.zuidBaseUrl
        ? {
            key: 'zuid',
            run: () =>
              getMacCmsLatest({ providerKey: 'zuid', category: 'international', page: safePage, limit: 8 }),
          }
        : null,
      env.rycjBaseUrl
        ? {
            key: 'rycj',
            run: () =>
              getMacCmsLatest({ providerKey: 'rycj', category: 'international', page: safePage, limit: 8 }),
          }
        : null,
      env.wujinBaseUrl
        ? {
            key: 'wujin',
            run: () =>
              getMacCmsLatest({ providerKey: 'wujin', category: 'international', page: safePage, limit: 6 }),
          }
        : null,
      env.niuniuBaseUrl
        ? {
            key: 'niuniu',
            run: () =>
              getMacCmsLatest({ providerKey: 'niuniu', category: 'international', page: safePage, limit: 6 }),
          }
        : null,
      env.bfzyBaseUrl
        ? {
            key: 'bfzy',
            run: () =>
              getMacCmsLatest({ providerKey: 'bfzy', category: 'international', page: safePage, limit: 6 }),
          }
        : null,
      env.lziBaseUrl
        ? {
            key: 'lzi',
            run: () =>
              getMacCmsLatest({ providerKey: 'lzi', category: 'international', page: safePage, limit: 6 }),
          }
        : null,
      env.archiveBaseUrl
        ? { key: 'archive', run: () => getArchiveFeatureFilms({ page: safePage, limit: 6 }) }
        : null,
    ].filter(Boolean),
    (spec) => spec.key
  );

  const settled = await Promise.allSettled(
    [...primarySpecs, ...secondarySpecs].map((spec) => runTrackedProvider(spec.key, spec.run))
  );

  const buckets = [];
  let total = 0;
  for (const outcome of settled) {
    if (outcome.status === 'fulfilled' && outcome.value) {
      const list = outcome.value.items || [];
      if (list.length > 0) {
        buckets.push(list);
      }
      total += Number(outcome.value.total) || 0;
    }
  }

  const rawItems = interleaveAndDeduplicateByRawSlug(buckets).slice(0, safeLimit);
  return finalizeLatestResult({
    items: rawItems,
    total: Math.max(total, rawItems.length),
    page: safePage,
    limit: safeLimit,
  });
}

async function fetchTheatersCatalog({ page = 1, limit = 24 } = {}) {
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;
  const secondarySpecs = orderByProviderPriority(
    [
      env.suoniBaseUrl
        ? {
            key: 'suoni',
            run: () =>
              getMacCmsLatest({ providerKey: 'suoni', category: 'theaters', page: safePage, limit: 8 }),
          }
        : null,
      env.zuidBaseUrl
        ? {
            key: 'zuid',
            run: () =>
              getMacCmsLatest({ providerKey: 'zuid', category: 'theaters', page: safePage, limit: 8 }),
          }
        : null,
      env.rycjBaseUrl
        ? {
            key: 'rycj',
            run: () =>
              getMacCmsLatest({ providerKey: 'rycj', category: 'theaters', page: safePage, limit: 8 }),
          }
        : null,
      env.niuniuBaseUrl
        ? {
            key: 'niuniu',
            run: () =>
              getMacCmsLatest({ providerKey: 'niuniu', category: 'theaters', page: safePage, limit: 6 }),
          }
        : null,
      env.bfzyBaseUrl
        ? {
            key: 'bfzy',
            run: () =>
              getMacCmsLatest({ providerKey: 'bfzy', category: 'theaters', page: safePage, limit: 6 }),
          }
        : null,
      env.lziBaseUrl
        ? {
            key: 'lzi',
            run: () =>
              getMacCmsLatest({ providerKey: 'lzi', category: 'theaters', page: safePage, limit: 6 }),
          }
        : null,
      env.dyttBaseUrl
        ? {
            key: 'dytt',
            run: () =>
              getMacCmsLatest({ providerKey: 'dytt', category: 'theaters', page: safePage, limit: 6 }),
          }
        : null,
      env.vsmovBaseUrl
        ? {
            key: 'vsmov',
            run: () => getVsmovLatest({ category: 'movies', page: safePage, limit: 8, prefixSlug: true }),
          }
        : null,
    ].filter(Boolean),
    (spec) => spec.key
  );

  const settled = await Promise.allSettled([
    env.phimApiBaseUrl
      ? runTrackedProvider('phimapi', () =>
          getLivePhimApiCategory({ category: 'theaters', page: safePage, limit: 16 })
        )
      : Promise.resolve({ items: [], total: 0 }),
    ...secondarySpecs.map((spec) => runTrackedProvider(spec.key, spec.run)),
  ]);

  const [kkOutcome, ...secondaryOutcomes] = settled;
  const kkItems =
    kkOutcome.status === 'fulfilled' && Array.isArray(kkOutcome.value?.items)
      ? kkOutcome.value.items
      : [];
  let total = kkOutcome.status === 'fulfilled' ? Number(kkOutcome.value?.total) || 0 : 0;

  const secondaryBuckets = [];
  for (const outcome of secondaryOutcomes) {
    if (outcome.status === 'fulfilled' && outcome.value) {
      const list = outcome.value.items || [];
      if (list.length > 0) {
        secondaryBuckets.push(list);
      }
      total += Number(outcome.value.total) || 0;
    }
  }

  const secondaryInterleaved = interleaveAndDeduplicateByRawSlug(secondaryBuckets);
  const rawItems = mergeAndDeduplicateItems(kkItems, secondaryInterleaved).slice(0, safeLimit);
  return finalizeLatestResult({
    items: rawItems,
    total: Math.max(total, rawItems.length),
    page: safePage,
    limit: safeLimit,
  });
}

function selectBestFeaturedTitle(candidateLists, fallbackCandidates) {
  for (const list of candidateLists) {
    if (!Array.isArray(list)) continue;
    for (const item of list) {
      if (item?.backdropUrl && !isLowResBackdropUrl(item.backdropUrl, item.posterUrl)) {
        return item;
      }
    }
  }
  return fallbackCandidates.find(Boolean) ?? null;
}

async function fetchFreshHomeCatalog(expectedGeneration = homeCatalogGeneration) {
  const [
    phimLatestRes,
    nguoncLatestRes,
    vsmovLatestRes,
    upcomingRes,
    theatersRes,
    vietnamRes,
    internationalRes,
    moviesRes,
    seriesRes,
    animationRes,
    tvShowsRes,
    suoniRes,
    zuidRes,
    niuniuRes,
    wujinRes,
    rycjRes,
    sdzyRes,
    bfzyRes,
    lziRes,
    dyttRes,
    moduRes,
    yzzyRes,
    hongniuRes,
    archiveRes,
    peerTubeRes,
    dailymotionRes,
    aiRes,
    ffzyRes,
    ikunRes,
    bilibiliRes,
    changzhangRes,
    k20AnimeRes,
    ytMuseRes,
    taxonomiesRes,
  ] = await Promise.allSettled([
    runTrackedProvider('phimapi', () => getLivePhimApiCategory({ category: 'latest', page: 1, limit: 24 })),
    runTrackedProvider('nguonc', () =>
      getNguonCLatest({ category: 'phim-moi-cap-nhat', page: 1, limit: 20, prefixSlug: true })
    ),
    env.vsmovBaseUrl
      ? runTrackedProvider('vsmov', () =>
          getVsmovLatest({ category: 'latest', page: 1, limit: 16, prefixSlug: true })
        )
      : Promise.resolve({ items: [] }),
    runTrackedProvider('phimapi', () => getLivePhimApiCategory({ category: 'upcoming', page: 1, limit: 24 })),
    fetchTheatersCatalog({ page: 1, limit: 20 }),
    fetchVietnameseCatalog({ page: 1, limit: 16 }),
    fetchInternationalCatalog({ page: 1, limit: 16 }),
    runTrackedProvider('phimapi', () => getLivePhimApiCategory({ category: 'movies', page: 1, limit: 12 })),
    runTrackedProvider('phimapi', () => getLivePhimApiCategory({ category: 'series', page: 1, limit: 12 })),
    runTrackedProvider('phimapi', () => getLivePhimApiCategory({ category: 'animation', page: 1, limit: 12 })),
    runTrackedProvider('phimapi', () => getLivePhimApiCategory({ category: 'tv-shows', page: 1, limit: 12 })),
    env.suoniBaseUrl
      ? runTrackedProvider('suoni', () => getMacCmsLatest({ providerKey: 'suoni', page: 1, limit: 12 }))
      : Promise.resolve({ items: [] }),
    env.zuidBaseUrl
      ? runTrackedProvider('zuid', () => getMacCmsLatest({ providerKey: 'zuid', page: 1, limit: 12 }))
      : Promise.resolve({ items: [] }),
    env.niuniuBaseUrl
      ? runTrackedProvider('niuniu', () => getMacCmsLatest({ providerKey: 'niuniu', page: 1, limit: 12 }))
      : Promise.resolve({ items: [] }),
    env.wujinBaseUrl
      ? runTrackedProvider('wujin', () => getMacCmsLatest({ providerKey: 'wujin', page: 1, limit: 12 }))
      : Promise.resolve({ items: [] }),
    env.rycjBaseUrl
      ? runTrackedProvider('rycj', () => getMacCmsLatest({ providerKey: 'rycj', page: 1, limit: 12 }))
      : Promise.resolve({ items: [] }),
    env.sdzyBaseUrl
      ? runTrackedProvider('sdzy', () => getMacCmsLatest({ providerKey: 'sdzy', page: 1, limit: 12 }))
      : Promise.resolve({ items: [] }),
    env.bfzyBaseUrl
      ? runTrackedProvider('bfzy', () => getMacCmsLatest({ providerKey: 'bfzy', page: 1, limit: 12 }))
      : Promise.resolve({ items: [] }),
    env.lziBaseUrl
      ? runTrackedProvider('lzi', () => getMacCmsLatest({ providerKey: 'lzi', page: 1, limit: 12 }))
      : Promise.resolve({ items: [] }),
    env.dyttBaseUrl
      ? runTrackedProvider('dytt', () => getMacCmsLatest({ providerKey: 'dytt', page: 1, limit: 12 }))
      : Promise.resolve({ items: [] }),
    env.moduBaseUrl
      ? runTrackedProvider('modu', () => getMacCmsLatest({ providerKey: 'modu', page: 1, limit: 12 }))
      : Promise.resolve({ items: [] }),
    env.yzzyBaseUrl
      ? runTrackedProvider('yzzy', () => getMacCmsLatest({ providerKey: 'yzzy', page: 1, limit: 12 }))
      : Promise.resolve({ items: [] }),
    env.hongniuBaseUrl
      ? runTrackedProvider('hongniu', () => getMacCmsLatest({ providerKey: 'hongniu', page: 1, limit: 12 }))
      : Promise.resolve({ items: [] }),
    runTrackedProvider('archive', () => getArchiveFeatureFilms({ page: 1, limit: 12 })),
    runTrackedProvider('peertube', () => getPeerTubeFilms({ page: 1, limit: 12 })),
    runTrackedProvider('dailymotion', () => getDailymotionFilms({ page: 1, limit: 12 })),
    runTrackedProvider('ai', () => getAiFilms({ page: 1, limit: 16 })),
    env.ffzyBaseUrl
      ? runTrackedProvider('ffzy', () => getMacCmsLatest({ providerKey: 'ffzy', page: 1, limit: 12 }))
      : Promise.resolve({ items: [] }),
    env.ikunBaseUrl
      ? runTrackedProvider('ikun', () => getMacCmsLatest({ providerKey: 'ikun', page: 1, limit: 12 }))
      : Promise.resolve({ items: [] }),
    env.bilibiliApiBaseUrl
      ? runTrackedProvider('bilibili', () => getBilibiliFilms({ sourceKey: 'bilibili', page: 1, limit: 12 }))
      : Promise.resolve({ items: [] }),
    env.changzhangBaseUrl
      ? runTrackedProvider('changzhang', () =>
          getMacCmsLatest({ providerKey: 'changzhang', category: 'china', page: 1, limit: 12 })
        )
      : Promise.resolve({ items: [] }),
    env.k20AnimeBaseUrl
      ? runTrackedProvider('k20_anime', () => getK20Films({ sourceKey: 'k20_anime', page: 1, limit: 12 }))
      : Promise.resolve({ items: [] }),
    env.youtubeFeedBaseUrl
      ? runTrackedProvider('yt_muse_vn', () => getYouTubeFilms({ sourceKey: 'yt_muse_vn', page: 1, limit: 12 }))
      : Promise.resolve({ items: [] }),
    runTrackedProvider('phimapi', () => getLiveTaxonomies(), { genres: [], countries: [] }),
  ]);

  const phimLatest = phimLatestRes.status === 'fulfilled' ? phimLatestRes.value.items : [];
  const nguoncLatest = nguoncLatestRes.status === 'fulfilled' ? nguoncLatestRes.value.items : [];
  const vsmovLatest = vsmovLatestRes.status === 'fulfilled' ? vsmovLatestRes.value.items : [];
  const mergedLatest = sortByModifiedDesc(
    mergeAndDeduplicateItems(mergeAndDeduplicateItems(phimLatest, nguoncLatest), vsmovLatest)
  ).slice(0, 24);

  const rawUpcoming =
    upcomingRes.status === 'fulfilled'
      ? upcomingRes.value.items.map((item) => ({
          ...item,
          isUpcoming: true,
          status: 'upcoming',
          statusLabel: 'Sắp công chiếu',
        }))
      : [];

  const [latestItems, enrichedUpcoming] = await Promise.all([
    hydrateHeroCandidates(mergedLatest),
    rawUpcoming.length > 0
      ? enrichItemsWithReleaseDates(rawUpcoming, {
          includeCinemetaFallback: true,
          cinemetaLimit: 12,
        })
      : Promise.resolve([]),
  ]);

  const upcomingItems = [...enrichedUpcoming].sort(compareUpcomingItems).slice(0, 16);
  const theatersItems = theatersRes.status === 'fulfilled' ? theatersRes.value.items : [];
  const vietnamItems = vietnamRes.status === 'fulfilled' ? vietnamRes.value.items : [];
  const internationalItems =
    internationalRes.status === 'fulfilled' ? internationalRes.value.items : [];
  const movieItems = moviesRes.status === 'fulfilled' ? moviesRes.value.items : [];
  const seriesItems = seriesRes.status === 'fulfilled' ? seriesRes.value.items : [];
  const animationItems = animationRes.status === 'fulfilled' ? animationRes.value.items : [];
  const tvShowsItems = tvShowsRes.status === 'fulfilled' ? tvShowsRes.value.items : [];
  const suoniItems = suoniRes.status === 'fulfilled' ? suoniRes.value.items : [];
  const zuidItems = zuidRes.status === 'fulfilled' ? zuidRes.value.items : [];
  const niuniuItems = niuniuRes.status === 'fulfilled' ? niuniuRes.value.items : [];
  const wujinItems = wujinRes.status === 'fulfilled' ? wujinRes.value.items : [];
  const rycjItems = rycjRes.status === 'fulfilled' ? rycjRes.value.items : [];
  const sdzyItems = sdzyRes.status === 'fulfilled' ? sdzyRes.value.items : [];
  const bfzyItems = bfzyRes.status === 'fulfilled' ? bfzyRes.value.items : [];
  const lziItems = lziRes.status === 'fulfilled' ? lziRes.value.items : [];
  const dyttItems = dyttRes.status === 'fulfilled' ? dyttRes.value.items : [];
  const moduItems = moduRes.status === 'fulfilled' ? moduRes.value.items : [];
  const yzzyItems = yzzyRes.status === 'fulfilled' ? yzzyRes.value.items : [];
  const hongniuItems = hongniuRes.status === 'fulfilled' ? hongniuRes.value.items : [];
  const archiveItems = archiveRes.status === 'fulfilled' ? archiveRes.value.items : [];
  const peerTubeItems = peerTubeRes.status === 'fulfilled' ? peerTubeRes.value.items : [];
  const dailymotionItems =
    dailymotionRes.status === 'fulfilled' ? dailymotionRes.value.items : [];
  const aiItems = aiRes.status === 'fulfilled' ? aiRes.value.items : [];
  const ffzyItems = ffzyRes.status === 'fulfilled' ? ffzyRes.value.items : [];
  const ikunItems = ikunRes.status === 'fulfilled' ? ikunRes.value.items : [];
  const bilibiliItems = bilibiliRes.status === 'fulfilled' ? bilibiliRes.value.items : [];
  const changzhangItems = changzhangRes.status === 'fulfilled' ? changzhangRes.value.items : [];
  const k20AnimeItems = k20AnimeRes.status === 'fulfilled' ? k20AnimeRes.value.items : [];
  const ytMuseItems = ytMuseRes.status === 'fulfilled' ? ytMuseRes.value.items : [];

  if (
    latestItems.length === 0 &&
    upcomingItems.length === 0 &&
    theatersItems.length === 0 &&
    vietnamItems.length === 0 &&
    internationalItems.length === 0 &&
    movieItems.length === 0 &&
    seriesItems.length === 0 &&
    animationItems.length === 0 &&
    tvShowsItems.length === 0 &&
    vsmovLatest.length === 0 &&
    suoniItems.length === 0 &&
    zuidItems.length === 0 &&
    niuniuItems.length === 0 &&
    wujinItems.length === 0 &&
    rycjItems.length === 0 &&
    sdzyItems.length === 0 &&
    bfzyItems.length === 0 &&
    lziItems.length === 0 &&
    dyttItems.length === 0 &&
    moduItems.length === 0 &&
    yzzyItems.length === 0 &&
    hongniuItems.length === 0 &&
    archiveItems.length === 0 &&
    peerTubeItems.length === 0 &&
    dailymotionItems.length === 0 &&
    aiItems.length === 0 &&
    ffzyItems.length === 0 &&
    ikunItems.length === 0 &&
    bilibiliItems.length === 0 &&
    changzhangItems.length === 0 &&
    k20AnimeItems.length === 0 &&
    ytMuseItems.length === 0
  ) {
    throw new HttpError(502, 'Unable to load live catalog from any configured provider', 'Bad Gateway');
  }

  const rawRailLists = [
    latestItems,
    upcomingItems,
    theatersItems,
    vietnamItems,
    internationalItems,
    movieItems,
    seriesItems,
    animationItems,
    tvShowsItems,
    vsmovLatest,
    suoniItems,
    zuidItems,
    niuniuItems,
    wujinItems,
    rycjItems,
    sdzyItems,
    bfzyItems,
    lziItems,
    dyttItems,
    moduItems,
    yzzyItems,
    hongniuItems,
    archiveItems,
    peerTubeItems,
    dailymotionItems,
    aiItems,
    ffzyItems,
    ikunItems,
    bilibiliItems,
    changzhangItems,
    k20AnimeItems,
    ytMuseItems,
  ];

  const [
    localizedLatest,
    localizedUpcoming,
    localizedTheaters,
    localizedVietnam,
    localizedInternational,
    localizedMovies,
    localizedSeries,
    localizedAnimation,
    localizedTvShows,
    localizedVsmov,
    localizedSuoni,
    localizedZuid,
    localizedNiuniu,
    localizedWujin,
    localizedRycj,
    localizedSdzy,
    localizedBfzy,
    localizedLzi,
    localizedDytt,
    localizedModu,
    localizedYzzy,
    localizedHongniu,
    localizedArchive,
    localizedPeerTube,
    localizedDailymotion,
    localizedAi,
    localizedFfzy,
    localizedIkun,
    localizedBilibili,
    localizedChangzhang,
    localizedK20Anime,
    localizedYtMuse,
  ] = await localizeHomeRails(rawRailLists);

  for (const list of [
    localizedLatest,
    localizedUpcoming,
    localizedTheaters,
    localizedVietnam,
    localizedInternational,
    localizedMovies,
    localizedSeries,
    localizedAnimation,
    localizedTvShows,
    localizedVsmov,
    localizedSuoni,
    localizedZuid,
    localizedNiuniu,
    localizedWujin,
    localizedRycj,
    localizedSdzy,
    localizedBfzy,
    localizedLzi,
    localizedDytt,
    localizedModu,
    localizedYzzy,
    localizedHongniu,
    localizedArchive,
    localizedPeerTube,
    localizedDailymotion,
    localizedAi,
    localizedFfzy,
    localizedIkun,
    localizedBilibili,
    localizedChangzhang,
    localizedK20Anime,
    localizedYtMuse,
  ]) {
    indexItems(list);
  }

  const rails = [];
  const pushRail = (key, title, items, cardAspect = 'portrait') => {
    if (Array.isArray(items) && items.length > 0) {
      rails.push({ key, title, cardAspect, items });
    }
  };
  pushRail('latest', 'Mới phát hành', localizedLatest, 'portrait');
  pushRail('upcoming', 'Phim sắp ra mắt · Công chiếu', localizedUpcoming, 'portrait');
  pushRail('theaters', 'Phim chiếu rạp', localizedTheaters, 'portrait');
  pushRail('vietnam', 'Phim Việt Nam', localizedVietnam, 'portrait');
  pushRail('international', 'Phim quốc tế chọn lọc', localizedInternational, 'portrait');
  pushRail('movies', 'Phim lẻ chọn lọc', localizedMovies, 'portrait');
  pushRail('series', 'Phim bộ đặc sắc', localizedSeries, 'portrait');
  pushRail(
    'ultra-hd',
    'Phim 4K chọn lọc',
    interleaveAndDeduplicateByRawSlug(
      orderBucketsByProviderPriority([
        ['vsmov', localizedVsmov],
        ['suoni', localizedSuoni],
        ['zuid', localizedZuid],
        ['niuniu', localizedNiuniu],
        ['sdzy', localizedSdzy],
        ['yzzy', localizedYzzy],
      ])
    ).slice(0, 24),
    'portrait'
  );
  pushRail(
    'china',
    'Phim Trung Quốc tuyển chọn',
    interleaveAndDeduplicateByRawSlug(
      orderBucketsByProviderPriority([
        ['bilibili', localizedBilibili],
        ['changzhang', localizedChangzhang],
        ['hongniu', localizedHongniu],
        ['lzi', localizedLzi],
        ['ikun', localizedIkun],
      ])
    ).slice(0, 24),
    'portrait'
  );
  pushRail(
    'asia',
    'Điện ảnh Châu Á',
    interleaveAndDeduplicateByRawSlug(
      orderBucketsByProviderPriority([
        ['ffzy', localizedFfzy],
        ['wujin', localizedWujin],
        ['rycj', localizedRycj],
        ['bfzy', localizedBfzy],
        ['dytt', localizedDytt],
      ])
    ).slice(0, 24),
    'portrait'
  );
  pushRail(
    'animation',
    'Hoạt hình & Anime',
    interleaveAndDeduplicateByRawSlug(
      orderBucketsByProviderPriority([
        ['phimapi', localizedAnimation],
        ['k20_anime', localizedK20Anime],
        ['modu', localizedModu],
      ])
    ).slice(0, 24),
    'portrait'
  );
  pushRail('tv-shows', 'TV Shows', localizedTvShows, 'portrait');
  pushRail('ai', 'Phim AI chọn lọc', localizedAi, 'landscape');
  pushRail(
    'indie',
    'Phim độc lập & Phim ngắn',
    interleaveAndDeduplicateByRawSlug(
      orderBucketsByProviderPriority([
        ['peertube', localizedPeerTube],
        ['dailymotion', localizedDailymotion],
        ['yt_muse_vn', localizedYtMuse],
      ])
    ).slice(0, 24),
    'landscape'
  );
  pushRail('archive', 'Kinh điển quốc tế', localizedArchive, 'landscape');

  const taxonomies =
    taxonomiesRes.status === 'fulfilled' ? taxonomiesRes.value : { genres: [], countries: [] };

  const response = {
    featured: selectBestFeaturedTitle(
      [
        localizedLatest.slice(0, 8),
        localizedTheaters.slice(0, 5),
        localizedVsmov.slice(0, 5),
        localizedUpcoming.slice(0, 5),
        localizedVietnam.slice(0, 5),
        localizedInternational.slice(0, 5),
        localizedMovies.slice(0, 5),
      ],
      [
        localizedLatest[0],
        localizedUpcoming[0],
        localizedTheaters[0],
        localizedVietnam[0],
        localizedInternational[0],
        localizedMovies[0],
        localizedVsmov[0],
        localizedSuoni[0],
        localizedZuid[0],
        localizedNiuniu[0],
        localizedWujin[0],
        localizedRycj[0],
        localizedSdzy[0],
        localizedBfzy[0],
        localizedLzi[0],
        localizedDytt[0],
        localizedModu[0],
        localizedYzzy[0],
        localizedHongniu[0],
        localizedArchive[0],
        localizedPeerTube[0],
        localizedDailymotion[0],
        localizedAi[0],
        localizedBilibili[0],
        localizedChangzhang[0],
        localizedK20Anime[0],
        localizedYtMuse[0],
      ]
    ),
    rails,
    genres: mergeCanonicalGenres(taxonomies.genres),
    countries: taxonomies.countries,
    sources: getCatalogSourcesStatus(),
  };

  if (expectedGeneration === homeCatalogGeneration) {
    const now = Date.now();
    homeCatalogCacheEntry = {
      data: response,
      freshUntil: now + HOME_CACHE_TTL_MS,
      staleUntil: now + HOME_STALE_TTL_MS,
    };
    homeCache.set('aggregated:home:v1', response, HOME_CACHE_TTL_MS);
  }
  return response;
}

export async function getAggregatedHomeCatalog({ forceRefresh = false } = {}) {
  const now = Date.now();

  if (forceRefresh) {
    if (homeCatalogForceInFlight) {
      return await homeCatalogForceInFlight;
    }
    homeCatalogGeneration += 1;
    const generation = homeCatalogGeneration;
    homeCatalogForceInFlight = runWithProviderCacheBypass(() =>
      fetchFreshHomeCatalog(generation)
    ).finally(() => {
      homeCatalogForceInFlight = null;
    });
    return await homeCatalogForceInFlight;
  }

  if (homeCatalogCacheEntry) {
    if (now < homeCatalogCacheEntry.freshUntil) {
      return homeCatalogCacheEntry.data;
    }
    if (now < homeCatalogCacheEntry.staleUntil) {
      if (!homeCatalogInFlight && !homeCatalogForceInFlight) {
        const generation = homeCatalogGeneration;
        homeCatalogInFlight = fetchFreshHomeCatalog(generation)
          .catch(() => null)
          .finally(() => {
            homeCatalogInFlight = null;
          });
      }
      return homeCatalogCacheEntry.data;
    }
  }

  if (homeCatalogForceInFlight) {
    return await homeCatalogForceInFlight;
  }

  if (homeCatalogInFlight) {
    return await homeCatalogInFlight;
  }

  const generation = homeCatalogGeneration;
  homeCatalogInFlight = fetchFreshHomeCatalog(generation).finally(() => {
    homeCatalogInFlight = null;
  });
  return await homeCatalogInFlight;
}

export async function warmUpHomeCatalog({ forceRefresh = false } = {}) {
  try {
    return await getAggregatedHomeCatalog({ forceRefresh });
  } catch (err) {
    console.warn(`[home-prewarm] Failed to warm catalog cache: ${err?.message || err}`);
    return null;
  }
}

export async function getAggregatedUpcomingCatalog({ year, month, page = 1, limit = 24 } = {}) {
  if (year !== undefined && (!Number.isInteger(year) || year < 1888 || year > 2100)) {
    throw new HttpError(400, 'Invalid year filter');
  }
  if (month !== undefined && (!Number.isInteger(month) || month < 1 || month > 12)) {
    throw new HttpError(400, 'Invalid month filter');
  }

  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;
  const cacheKey = 'aggregated:upcoming:v1';

  let pool = homeCache.get(cacheKey);
  if (!pool) {
    const pages = await Promise.allSettled([
      getLivePhimApiCategory({ category: 'upcoming', page: 1, limit: 24 }),
      getLivePhimApiCategory({ category: 'upcoming', page: 2, limit: 24 }),
      getLivePhimApiCategory({ category: 'upcoming', page: 3, limit: 24 }),
      getLivePhimApiCategory({ category: 'upcoming', page: 4, limit: 24 }),
    ]);

    let deduped = [];
    for (const outcome of pages) {
      if (outcome.status === 'fulfilled' && outcome.value?.items) {
        deduped = mergeAndDeduplicateItems(deduped, outcome.value.items);
      }
    }

    const marked = deduped.map((item) => ({
      ...item,
      isUpcoming: true,
      status: 'upcoming',
      statusLabel: 'Sắp công chiếu',
    }));

    const datedPool = await enrichItemsWithReleaseDates(marked, {
      includeCinemetaFallback: true,
      cinemetaLimit: 30,
    });
    const localizedUpcoming = await localizeCatalogTitles(datedPool);
    pool = localizedUpcoming.map((item) => normalizeTitleSummary(item));
    indexItems(pool);
    homeCache.set(cacheKey, pool, UPCOMING_CACHE_TTL_MS);
  }

  const { availableYears, availableMonths } = buildUpcomingGroups(pool);
  const filtered = pool.filter((item) => {
    if (year !== undefined && item.releaseYear !== year) return false;
    if (month !== undefined && item.releaseMonth !== month) return false;
    return true;
  });

  const { groups } = buildUpcomingGroups(filtered);
  const orderedItems = groups.flatMap((group) => group.items);
  const offset = (safePage - 1) * safeLimit;
  const items = orderedItems.slice(offset, offset + safeLimit);

  return {
    items,
    total: orderedItems.length,
    page: safePage,
    limit: safeLimit,
    groups,
    availableYears,
    availableMonths,
  };
}

function sortItemsByBayesianRating(items) {
  const enriched = enrichItemsWithDatasetRatings(items);
  return enriched
    .map((item) => ({ item, score: computeBayesianScore(item) }))
    .sort((a, b) => {
      if (b.score !== a.score) return b.score - a.score;
      const votesDiff = (b.item.voteCount ?? 0) - (a.item.voteCount ?? 0);
      if (votesDiff !== 0) return votesDiff;
      const ratingDiff = (b.item.rating ?? 0) - (a.item.rating ?? 0);
      if (ratingDiff !== 0) return ratingDiff;
      return parseModifiedTime(b.item.modifiedAt) - parseModifiedTime(a.item.modifiedAt);
    })
    .map((entry) => entry.item);
}

export async function getAggregatedTopRatedTitles({ source = 'all', page = 1, limit = 24 } = {}) {
  const cleanSource = typeof source === 'string' && source.trim() ? source.trim().toLowerCase() : 'all';
  if (!VALID_SOURCES.has(cleanSource)) {
    throw new HttpError(400, `Invalid source filter: ${cleanSource}`);
  }
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;

  if (cleanSource !== 'all') {
    const fetchLimit = Math.min(100, Math.max(48, safePage * safeLimit));
    const sourceRes = await getAggregatedLatestTitles({
      source: cleanSource,
      category: 'latest',
      page: 1,
      limit: fetchLimit,
    });
    const sortedRanked = sortItemsByBayesianRating(sourceRes.items || []);
    const normalized = sortedRanked.map((item) => normalizeTitleSummary(item));
    const offset = (safePage - 1) * safeLimit;
    return {
      items: normalized.slice(offset, offset + safeLimit),
      total: normalized.length,
      page: safePage,
      limit: safeLimit,
    };
  }

  const cacheKey = 'aggregated:top-rated:v1';

  let ranked = homeCache.get(cacheKey);
  if (!ranked) {
    const settled = await Promise.allSettled([
      getLivePhimApiCategory({ category: 'theaters', page: 1, limit: 24 }),
      getLivePhimApiCategory({ category: 'movies', page: 1, limit: 24 }),
      getLivePhimApiCategory({ category: 'series', page: 1, limit: 24 }),
      getLivePhimApiCategory({ category: 'animation', page: 1, limit: 24 }),
      getArchiveFeatureFilms({ page: 1, limit: 24 }),
    ]);

    let combined = [];
    for (const outcome of settled) {
      if (outcome.status === 'fulfilled' && outcome.value) {
        combined = mergeAndDeduplicateItems(combined, outcome.value.items || []);
      }
    }

    const sortedRanked = sortItemsByBayesianRating(combined);
    const localized = await localizeCatalogTitles(sortedRanked);
    ranked = localized.map((item) => normalizeTitleSummary(item));
    indexItems(ranked);
    homeCache.set(cacheKey, ranked, HOME_CACHE_TTL_MS);
  }

  const offset = (safePage - 1) * safeLimit;
  const items = ranked.slice(offset, offset + safeLimit);
  return {
    items,
    total: ranked.length,
    page: safePage,
    limit: safeLimit,
  };
}

async function finalizeFilteredCategoryResult(
  fetchPool,
  { cleanCategory, safePage, safeLimit, useExpandedFilter }
) {
  if (!useExpandedFilter) {
    return finalizeLatestResult(await fetchPool(safePage, safeLimit));
  }
  const expandedLimit = Math.min(100, Math.max(safeLimit * 3, 48));
  const rawRes = await fetchPool(1, expandedLimit);
  const finalized = await finalizeLatestResult(rawRes);
  const filtered = finalized.items.filter((item) => matchesCategoryFilter(item, cleanCategory));
  const offset = (safePage - 1) * safeLimit;
  return {
    items: filtered.slice(offset, offset + safeLimit),
    total: filtered.length,
    page: safePage,
    limit: safeLimit,
  };
}

export async function getAggregatedLatestTitles({
  source = 'all',
  category = 'latest',
  page = 1,
  limit = 24,
} = {}) {
  const cleanSource = typeof source === 'string' && source.trim() ? source.trim().toLowerCase() : 'all';
  const cleanCategory = typeof category === 'string' && category.trim() ? category.trim().toLowerCase() : 'latest';

  if (!VALID_SOURCES.has(cleanSource)) {
    throw new HttpError(400, `Invalid source filter: ${cleanSource}`);
  }
  if (!VALID_CATEGORIES.has(cleanCategory)) {
    throw new HttpError(400, `Invalid category filter: ${cleanCategory}`);
  }

  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;

  if (cleanCategory === 'top-rated') {
    return getAggregatedTopRatedTitles({ source: cleanSource, page: safePage, limit: safeLimit });
  }

  if (cleanSource === 'phimapi') {
    if (cleanCategory === 'archive') {
      return { items: [], total: 0, page: safePage, limit: safeLimit };
    }
    if (cleanCategory === 'vietnam') {
      return finalizeLatestResult(
        await searchLiveTitles({ country: 'viet-nam', page: safePage, limit: safeLimit })
      );
    }
    if (cleanCategory === 'international') {
      return finalizeLatestResult(
        await searchLiveTitles({ country: 'au-my', page: safePage, limit: safeLimit })
      );
    }
    const res = await getLivePhimApiCategory({ category: cleanCategory, page: safePage, limit: safeLimit });
    if (cleanCategory === 'upcoming') {
      const enriched = await enrichItemsWithReleaseDates(res.items, {
        includeCinemetaFallback: true,
        cinemetaLimit: 16,
      });
      return finalizeLatestResult({ ...res, items: enriched });
    }
    return finalizeLatestResult(res);
  }

  if (cleanSource === 'nguonc') {
    if (cleanCategory === 'theaters' || cleanCategory === 'upcoming' || cleanCategory === 'archive') {
      return { items: [], total: 0, page: safePage, limit: safeLimit };
    }
    if (cleanCategory === 'vietnam') {
      return finalizeLatestResult(
        await searchNguonCTitles({
          country: 'viet-nam',
          page: safePage,
          limit: safeLimit,
          prefixSlug: true,
        })
      );
    }
    if (cleanCategory === 'international') {
      return finalizeLatestResult(
        await searchNguonCTitles({
          country: 'au-my',
          page: safePage,
          limit: safeLimit,
          prefixSlug: true,
        })
      );
    }
    return finalizeLatestResult(
      await getNguonCLatest({
        category: cleanCategory,
        page: safePage,
        limit: safeLimit,
        prefixSlug: true,
      })
    );
  }

  if (cleanSource === 'vsmov') {
    if (
      cleanCategory === 'theaters' ||
      cleanCategory === 'upcoming' ||
      cleanCategory === 'archive' ||
      cleanCategory === 'tv-shows'
    ) {
      return { items: [], total: 0, page: safePage, limit: safeLimit };
    }
    if (cleanCategory === 'vietnam') {
      return finalizeLatestResult(
        await getVsmovByCountry({
          country: 'viet-nam',
          page: safePage,
          limit: safeLimit,
          prefixSlug: true,
        })
      );
    }
    if (cleanCategory === 'international') {
      return finalizeLatestResult(
        await getVsmovByCountry({
          country: 'au-my',
          page: safePage,
          limit: safeLimit,
          prefixSlug: true,
        })
      );
    }
    return finalizeLatestResult(
      await getVsmovLatest({
        category: cleanCategory,
        page: safePage,
        limit: safeLimit,
        prefixSlug: true,
      })
    );
  }

  if (cleanSource === 'archive') {
    const needsFilter = cleanCategory !== 'latest' && cleanCategory !== 'archive';
    return finalizeFilteredCategoryResult(
      (reqPage, reqLimit) => getArchiveFeatureFilms({ page: reqPage, limit: reqLimit }),
      { cleanCategory, safePage, safeLimit, useExpandedFilter: needsFilter }
    );
  }

  if (cleanSource === 'peertube') {
    const needsFilter = cleanCategory !== 'latest';
    return finalizeFilteredCategoryResult(
      (reqPage, reqLimit) => getPeerTubeFilms({ page: reqPage, limit: reqLimit }),
      { cleanCategory, safePage, safeLimit, useExpandedFilter: needsFilter }
    );
  }

  if (cleanSource === 'dailymotion') {
    const needsFilter = cleanCategory !== 'latest';
    return finalizeFilteredCategoryResult(
      (reqPage, reqLimit) => getDailymotionFilms({ page: reqPage, limit: reqLimit }),
      { cleanCategory, safePage, safeLimit, useExpandedFilter: needsFilter }
    );
  }

  if (cleanSource === 'ai') {
    const needsFilter = cleanCategory !== 'latest';
    return finalizeFilteredCategoryResult(
      (reqPage, reqLimit) => getAiFilms({ page: reqPage, limit: reqLimit }),
      { cleanCategory, safePage, safeLimit, useExpandedFilter: needsFilter }
    );
  }

  if (MACCMS_PROVIDER_KEYS.includes(cleanSource)) {
    const upstreamSupportsCategory =
      cleanCategory === 'latest' || hasMacCmsCategory(cleanSource, cleanCategory);
    return finalizeFilteredCategoryResult(
      (reqPage, reqLimit) =>
        getMacCmsLatest({
          providerKey: cleanSource,
          category: cleanCategory,
          page: reqPage,
          limit: reqLimit,
        }),
      { cleanCategory, safePage, safeLimit, useExpandedFilter: !upstreamSupportsCategory }
    );
  }

  if (isPeerTubeInstanceSource(cleanSource)) {
    const needsFilter = cleanCategory !== 'latest';
    return finalizeFilteredCategoryResult(
      (reqPage, reqLimit) =>
        getPeerTubeInstanceFilms({
          sourceKey: cleanSource,
          page: reqPage,
          limit: reqLimit,
        }),
      { cleanCategory, safePage, safeLimit, useExpandedFilter: needsFilter }
    );
  }

  if (isArchiveCollectionSource(cleanSource)) {
    const needsFilter = cleanCategory !== 'latest' && cleanCategory !== 'archive';
    return finalizeFilteredCategoryResult(
      (reqPage, reqLimit) =>
        getArchiveCollectionFilms({
          sourceKey: cleanSource,
          page: reqPage,
          limit: reqLimit,
        }),
      { cleanCategory, safePage, safeLimit, useExpandedFilter: needsFilter }
    );
  }

  if (isDailymotionChannelSource(cleanSource)) {
    const needsFilter = cleanCategory !== 'latest';
    return finalizeFilteredCategoryResult(
      (reqPage, reqLimit) =>
        getDailymotionChannelFilms({
          sourceKey: cleanSource,
          page: reqPage,
          limit: reqLimit,
        }),
      { cleanCategory, safePage, safeLimit, useExpandedFilter: needsFilter }
    );
  }

  for (const [matchesSource, fetchFn] of [
    [isOdyseeSource, getOdyseeFilms],
    [isVimeoSource, getVimeoFilms],
    [isNasaSource, getNasaFilms],
    [isWikimediaSource, getWikimediaFilms],
    [isAcFunSource, getAcFunFilms],
    [isBilibiliSource, getBilibiliFilms],
    [isK20Source, getK20Films],
    [isYouTubeSource, getYouTubeFilms],
  ]) {
    if (matchesSource(cleanSource)) {
      const needsFilter = cleanCategory !== 'latest';
      return finalizeFilteredCategoryResult(
        (reqPage, reqLimit) => fetchFn({ sourceKey: cleanSource, page: reqPage, limit: reqLimit }),
        { cleanCategory, safePage, safeLimit, useExpandedFilter: needsFilter }
      );
    }
  }

  if (cleanSource === 'youtube') {
    const needsFilter = cleanCategory !== 'latest';
    return finalizeFilteredCategoryResult(
      (reqPage, reqLimit) =>
        getYouTubeFilms({ sourceKey: 'yt_muse_vn', page: reqPage, limit: reqLimit }),
      { cleanCategory, safePage, safeLimit, useExpandedFilter: needsFilter }
    );
  }

  if (cleanSource === 'ophim') {
    const needsFilter = cleanCategory !== 'latest';
    return finalizeFilteredCategoryResult(
      (reqPage, reqLimit) => getOPhimLatest({ page: reqPage, limit: reqLimit }),
      { cleanCategory, safePage, safeLimit, useExpandedFilter: needsFilter }
    );
  }

  if (cleanCategory === 'archive') {
    return finalizeLatestResult(await getArchiveFeatureFilms({ page: safePage, limit: safeLimit }));
  }

  const collectInterleaved = async (poolTasks) => {
    const settled = await Promise.allSettled(poolTasks);
    const buckets = [];
    let total = 0;
    for (const outcome of settled) {
      if (outcome.status === 'fulfilled' && outcome.value) {
        const list = Array.isArray(outcome.value.items) ? outcome.value.items : [];
        if (list.length > 0) {
          buckets.push(list);
        }
        total += Number(outcome.value.total) || 0;
      }
    }
    const items = interleaveAndDeduplicateByRawSlug(buckets).slice(0, safeLimit);
    return finalizeLatestResult({
      items,
      total: Math.max(total, items.length),
      page: safePage,
      limit: safeLimit,
    });
  };

  if (cleanCategory === 'ai') {
    return finalizeLatestResult(await getAiFilms({ page: safePage, limit: safeLimit }));
  }

  if (cleanCategory === 'ultra-hd') {
    const specs = [];
    if (env.vsmovBaseUrl) {
      specs.push({
        key: 'vsmov',
        run: () =>
          getVsmovLatest({ category: 'latest', page: safePage, limit: Math.min(safeLimit, 12), prefixSlug: true }),
      });
    }
    for (const [envKey, providerKey] of [
      ['suoniBaseUrl', 'suoni'],
      ['zuidBaseUrl', 'zuid'],
      ['niuniuBaseUrl', 'niuniu'],
      ['sdzyBaseUrl', 'sdzy'],
      ['yzzyBaseUrl', 'yzzy'],
    ]) {
      if (env[envKey]) {
        specs.push({
          key: providerKey,
          run: () => getMacCmsLatest({ providerKey, page: safePage, limit: Math.min(safeLimit, 10) }),
        });
      }
    }
    return collectInterleaved(
      orderByProviderPriority(specs, (s) => s.key).map((s) => runTrackedProvider(s.key, s.run))
    );
  }

  if (cleanCategory === 'china') {
    const specs = [];
    if (env.bilibiliApiBaseUrl) {
      specs.push({
        key: 'bilibili',
        run: () =>
          getBilibiliFilms({ sourceKey: 'bilibili', page: safePage, limit: Math.min(safeLimit, 10) }),
      });
    }
    if (env.changzhangBaseUrl) {
      specs.push({
        key: 'changzhang',
        run: () =>
          getMacCmsLatest({
            providerKey: 'changzhang',
            category: 'china',
            page: safePage,
            limit: Math.min(safeLimit, 10),
          }),
      });
    }
    for (const [envKey, providerKey] of [
      ['hongniuBaseUrl', 'hongniu'],
      ['lziBaseUrl', 'lzi'],
      ['ikunBaseUrl', 'ikun'],
    ]) {
      if (env[envKey]) {
        specs.push({
          key: providerKey,
          run: () => getMacCmsLatest({ providerKey, page: safePage, limit: Math.min(safeLimit, 10) }),
        });
      }
    }
    if (env.phimApiBaseUrl) {
      specs.push({
        key: 'phimapi',
        run: () => searchLiveTitles({ country: 'trung-quoc', page: safePage, limit: safeLimit }),
      });
    }
    return collectInterleaved(
      orderByProviderPriority(specs, (s) => s.key).map((s) => runTrackedProvider(s.key, s.run))
    );
  }

  if (cleanCategory === 'asia') {
    const specs = [];
    for (const [envKey, providerKey] of [
      ['ffzyBaseUrl', 'ffzy'],
      ['wujinBaseUrl', 'wujin'],
      ['rycjBaseUrl', 'rycj'],
      ['bfzyBaseUrl', 'bfzy'],
      ['dyttBaseUrl', 'dytt'],
    ]) {
      if (env[envKey]) {
        specs.push({
          key: providerKey,
          run: () => getMacCmsLatest({ providerKey, page: safePage, limit: Math.min(safeLimit, 10) }),
        });
      }
    }
    if (env.phimApiBaseUrl) {
      specs.push({
        key: 'phimapi',
        run: () => searchLiveTitles({ country: 'han-quoc', page: safePage, limit: Math.min(safeLimit, 12) }),
      });
    }
    return collectInterleaved(
      orderByProviderPriority(specs, (s) => s.key).map((s) => runTrackedProvider(s.key, s.run))
    );
  }

  if (cleanCategory === 'indie') {
    const specs = [];
    if (env.peerTubeSearchBaseUrl) {
      specs.push({
        key: 'peertube',
        run: () => getPeerTubeFilms({ page: safePage, limit: Math.min(safeLimit, 12) }),
      });
    }
    if (env.dailymotionApiBaseUrl) {
      specs.push({
        key: 'dailymotion',
        run: () => getDailymotionFilms({ page: safePage, limit: Math.min(safeLimit, 12) }),
      });
    }
    if (env.youtubeFeedBaseUrl) {
      specs.push({
        key: 'yt_muse_vn',
        run: () =>
          getYouTubeFilms({ sourceKey: 'yt_muse_vn', page: safePage, limit: Math.min(safeLimit, 12) }),
      });
    }
    return collectInterleaved(
      orderByProviderPriority(specs, (s) => s.key).map((s) => runTrackedProvider(s.key, s.run))
    );
  }

  if (cleanCategory === 'vietnam') {
    return fetchVietnameseCatalog({ page: safePage, limit: safeLimit });
  }

  if (cleanCategory === 'international') {
    return fetchInternationalCatalog({ page: safePage, limit: safeLimit });
  }

  if (cleanCategory === 'theaters') {
    return fetchTheatersCatalog({ page: safePage, limit: safeLimit });
  }

  if (cleanCategory === 'upcoming') {
    const res = await getLivePhimApiCategory({ category: cleanCategory, page: safePage, limit: safeLimit });
    const enriched = await enrichItemsWithReleaseDates(res.items, {
      includeCinemetaFallback: true,
      cinemetaLimit: 16,
    });
    return finalizeLatestResult({ ...res, items: enriched });
  }

  const tasks = [
    runTrackedProvider('phimapi', () =>
      getLivePhimApiCategory({ category: cleanCategory, page: safePage, limit: safeLimit })
    ),
    runTrackedProvider('nguonc', () =>
      getNguonCLatest({ category: cleanCategory, page: safePage, limit: safeLimit, prefixSlug: true })
    ),
  ];
  if (['latest', 'movies', 'series', 'animation'].includes(cleanCategory)) {
    tasks.push(
      runTrackedProvider('vsmov', () =>
        getVsmovLatest({ category: cleanCategory, page: safePage, limit: safeLimit, prefixSlug: true })
      )
    );
  }
  if (cleanCategory === 'animation' && env.moduBaseUrl) {
    tasks.push(
      runTrackedProvider('modu', () =>
        getMacCmsLatest({
          providerKey: 'modu',
          category: 'animation',
          page: safePage,
          limit: Math.min(safeLimit, 10),
        })
      )
    );
  }
  if (cleanCategory === 'animation' && env.k20AnimeBaseUrl) {
    tasks.push(
      runTrackedProvider('k20_anime', () =>
        getK20Films({
          sourceKey: 'k20_anime',
          page: safePage,
          limit: Math.min(safeLimit, 10),
        })
      )
    );
  }
  if (cleanCategory === 'latest' && env.ophimBaseUrl) {
    tasks.push(
      runTrackedProvider('ophim', () => getOPhimLatest({ page: safePage, limit: safeLimit }))
    );
  }

  const settled = await Promise.allSettled(tasks);
  let merged = [];
  let total = 0;

  for (const outcome of settled) {
    if (outcome.status === 'fulfilled' && outcome.value) {
      merged = mergeAndDeduplicateItems(merged, outcome.value.items || []);
      total += Number(outcome.value.total) || 0;
    }
  }

  const finalItems = (cleanCategory === 'latest' ? sortByModifiedDesc(merged) : merged).slice(0, safeLimit);
  return finalizeLatestResult({
    items: finalItems,
    total: Math.max(total, finalItems.length),
    page: safePage,
    limit: safeLimit,
  });
}

export function getCachedHomeRails() {
  return homeCatalogCacheEntry?.data?.rails;
}

export function resetHomeCatalogState() {
  homeCatalogCacheEntry = null;
  homeCatalogInFlight = null;
  homeCatalogForceInFlight = null;
  homeCatalogGeneration += 1;
}

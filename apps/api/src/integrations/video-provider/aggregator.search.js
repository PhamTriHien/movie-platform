import {
  detectTitleSourceLanguage,
  localizeCatalogTitles,
  recoverAccentedVietnamesePhrase,
  translateSearchQuery,
  VI_DIACRITIC_RE,
} from '../metadata/title-translation.service.js';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { getAcFunFilms, isAcFunSource } from './acfun.live.js';
import { getAiFilms, hasAnyAiSourceConfigured } from './ai-films.live.js';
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
import { getMacCmsLatest, MACCMS_PROVIDER_KEYS, searchMacCmsTitles } from './maccms.live.js';
import { getK20Films, isK20Source } from './k20-anime.live.js';
import { getNasaFilms, isNasaSource } from './nasa.live.js';
import { searchNguonCTitles } from './nguonc.live.js';
import { getOdyseeFilms, isOdyseeSource } from './odysee.live.js';
import { searchOPhimTitles } from './ophim.live.js';
import {
  getPeerTubeFilms,
  getPeerTubeInstanceFilms,
  isPeerTubeInstanceSource,
} from './peertube.live.js';
import { searchLiveTitles } from './phimapi.live.js';
import {
  createTtlCache,
  getProviderPriorityScore,
  matchesSearchKeyword,
  runWithProviderCircuit,
  shouldSkipProvider,
} from './provider-utils.js';
import {
  countryMatchesFilter,
  matchesCanonicalGenre,
  resolveNguonCGenreSlug,
  resolvePhimApiGenreSlug,
  resolveVsmovGenreSlug,
} from './taxonomy.js';
import { normalizeTitleSummary } from './source-normalizer.js';
import { getVimeoFilms, isVimeoSource } from './vimeo.live.js';
import { searchVsmovTitles } from './vsmov.live.js';
import { getWikimediaFilms, isWikimediaSource } from './wikimedia.live.js';
import { getYouTubeFilms, isYouTubeSource } from './youtube.live.js';
import {
  mergeAndDeduplicateItems,
  applySearchSort,
  indexItems,
  getIndexedVietnameseTitles,
  VALID_SOURCES,
  VALID_CATEGORIES,
  VALID_SORTS,
  rawSlugKey,
  enrichItemsWithDatasetRatings,
  homeCache,
  recommendationsCache,
  searchableTitleCatalog,
} from './aggregator.state.js';
import {
  resolveSourceTargetLanguage,
  matchesSourceFilter,
  rawSlugSearchText,
  isLocallyFilteredSource,
  fetchLocalPoolForSource,
  searchIndexedCatalog,
  matchesAggregatedGenreFilter,
} from './aggregator.sources.js';
import {
  getAggregatedLatestTitles,
  getAggregatedUpcomingCatalog,
  getAggregatedTopRatedTitles,
  getCachedHomeRails,
} from './aggregator.home.js';

const RECOMMENDATIONS_CACHE_TTL_MS = 3 * 60 * 1000;
const MAX_RECOMMENDATION_UPSTREAM_SEARCHES = 2;
const SEARCH_RESULT_CACHE_TTL_MS = 30 * 1000;
const SEARCH_RESULT_CACHE_MAX_ENTRIES = 120;

const searchResultCache = createTtlCache(SEARCH_RESULT_CACHE_MAX_ENTRIES, {
  bypassOnRefresh: true,
});
const searchInFlight = new Map();

export function clearSearchAggregatorCache() {
  searchResultCache.clear();
  searchInFlight.clear();
}

function runTrackedSearchProvider(providerKey, taskFn, fallback = { items: [], total: 0 }) {
  if (shouldSkipProvider(providerKey)) {
    return Promise.resolve(fallback);
  }
  return runWithProviderCircuit(providerKey, taskFn, { fallbackValue: fallback, rethrow: false });
}

function orderSearchSpecsByPriority(specs) {
  return [...specs].sort(
    (a, b) => getProviderPriorityScore(b.key) - getProviderPriorityScore(a.key)
  );
}

async function finalizeMovieSourceSearch(
  res,
  {
    genre,
    country,
    parsedYear,
    sort,
    hasQuery,
    queryVariants = [],
    safePage,
    safeLimit,
    filterByCountry = false,
    keepUpstreamTotalOnYear = false,
    extraIndexedHits = [],
  }
) {
  const combined =
    extraIndexedHits.length > 0
      ? mergeAndDeduplicateItems(res.items || [], extraIndexedHits)
      : res.items || [];
  const filtered = combined.filter((item) => {
    if (genre && !matchesCanonicalGenre(item.genres, genre)) {
      return false;
    }
    if (filterByCountry && country && item.countryCode && !countryMatchesFilter(item.countryCode, country)) {
      return false;
    }
    if (parsedYear !== undefined && item.releaseYear !== parsedYear) {
      return false;
    }
    return true;
  });
  const localized = await localizeCatalogTitles(filtered, { maxUncached: 60 });
  const normalized = localized.map((item) => normalizeTitleSummary(item));
  const sorted = applySearchSort(normalized, { sort, hasQuery, queryVariants }).slice(0, safeLimit);
  indexItems(sorted);
  const useFilteredTotal =
    Boolean(genre) ||
    (filterByCountry && Boolean(country)) ||
    (!keepUpstreamTotalOnYear && parsedYear !== undefined);
  return {
    items: sorted,
    total: useFilteredTotal
      ? filtered.length
      : extraIndexedHits.length > 0
        ? Math.max(Number(res.total) || 0, sorted.length)
        : res.total,
    page: safePage,
    limit: safeLimit,
  };
}

async function resolveSearchQueries(
  keyword,
  { targetLangs = [], allowPhimApiRecovery = false } = {}
) {
  const raw = typeof keyword === 'string' ? keyword.trim() : '';
  if (!raw) {
    return {
      raw: '',
      viQuery: '',
      byLang: {},
      variants: [],
      recoveredAccented: null,
      detectedScriptLang: null,
    };
  }

  const detectedScriptLang = detectTitleSourceLanguage(raw);
  const hasViDiacritics = VI_DIACRITIC_RE.test(raw);
  let recoveredAccented =
    !detectedScriptLang && !hasViDiacritics
      ? recoverAccentedVietnamesePhrase(raw, getIndexedVietnameseTitles())
      : null;

  let translated = await translateSearchQuery(raw, targetLangs, { recoveredAccented });

  const nonViTargets = targetLangs.filter((tl) => tl !== 'vi');
  const needsRecovery =
    allowPhimApiRecovery &&
    !detectedScriptLang &&
    !hasViDiacritics &&
    !recoveredAccented &&
    nonViTargets.length > 0 &&
    nonViTargets.every((tl) => !translated.byLang[tl]) &&
    Boolean(env.phimApiBaseUrl);

  if (needsRecovery) {
    try {
      const probeRes = await searchLiveTitles({ q: raw, page: 1, limit: 6 });
      const candidateTitles = (probeRes?.items || []).map((item) => item?.title).filter(Boolean);
      const recovered = recoverAccentedVietnamesePhrase(raw, candidateTitles);
      if (recovered) {
        recoveredAccented = recovered;
        translated = await translateSearchQuery(raw, targetLangs, {
          recoveredAccented: recovered,
        });
      }
    } catch {
      // Non-fatal PhimAPI accent recovery failure
    }
  }

  return {
    raw,
    viQuery: translated.byLang.vi || recoveredAccented || raw,
    byLang: translated.byLang,
    variants: translated.variants,
    recoveredAccented,
    detectedScriptLang,
  };
}

async function resolveSourceSearchContext(cleanSource, keyword) {
  if (!keyword) {
    return {
      raw: '',
      viQuery: '',
      upstreamQuery: '',
      cnQuery: '',
      byLang: {},
      variants: [],
    };
  }
  const targetLang = resolveSourceTargetLanguage(cleanSource);
  const hasForeignScript = Boolean(detectTitleSourceLanguage(keyword));
  const targetLangs = [];
  if (hasForeignScript) {
    targetLangs.push('vi');
  }
  if (targetLang && targetLang !== 'vi' && !targetLangs.includes(targetLang)) {
    targetLangs.push(targetLang);
  }
  const allowPhimApiRecovery = Boolean(
    targetLang && targetLang !== 'vi' && targetLang !== 'en'
  );
  const queryInfo = await resolveSearchQueries(keyword, {
    targetLangs,
    allowPhimApiRecovery,
  });
  const upstreamQuery =
    (targetLang && queryInfo.byLang[targetLang]) ||
    (targetLang === 'vi' ? queryInfo.viQuery : keyword);
  return {
    ...queryInfo,
    upstreamQuery,
    cnQuery: queryInfo.byLang['zh-CN'] || '',
  };
}

export async function searchAggregatedTitles({
  q = '',
  type,
  genre,
  country,
  year,
  source = 'all',
  category,
  sort = 'latest',
  page = 1,
  limit = 20,
  refresh = false,
} = {}) {
  if (type && type !== 'movie' && type !== 'series') {
    throw new HttpError(400, 'Invalid type filter');
  }
  let parsedYear;
  if (year !== undefined) {
    if (!Number.isInteger(year) || year < 1888 || year > 2100) {
      throw new HttpError(400, 'Invalid year filter');
    }
    parsedYear = year;
  }

  const cleanSource = typeof source === 'string' && source.trim() ? source.trim().toLowerCase() : 'all';
  if (!VALID_SOURCES.has(cleanSource)) {
    throw new HttpError(400, `Invalid source filter: ${cleanSource}`);
  }

  const cleanCategory =
    typeof category === 'string' && category.trim() ? category.trim().toLowerCase() : undefined;
  if (cleanCategory && !VALID_CATEGORIES.has(cleanCategory)) {
    throw new HttpError(400, `Invalid category filter: ${cleanCategory}`);
  }

  const cleanSort = typeof sort === 'string' && sort.trim() ? sort.trim().toLowerCase() : 'latest';
  if (!VALID_SORTS.has(cleanSort)) {
    throw new HttpError(400, 'Invalid sort filter');
  }

  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 20;
  const keyword = typeof q === 'string' ? q.trim() : '';
  const hasQuery = Boolean(keyword);
  const bypassCache = refresh === true;

  const searchCacheKey = JSON.stringify([
    keyword.toLowerCase(),
    type || '',
    typeof genre === 'string' ? genre.trim().toLowerCase() : '',
    typeof country === 'string' ? country.trim().toLowerCase() : '',
    parsedYear ?? '',
    cleanSource,
    cleanCategory || '',
    cleanSort,
    safePage,
    safeLimit,
  ]);

  if (!bypassCache) {
    const cached = searchResultCache.get(searchCacheKey);
    if (cached) {
      return cached;
    }
    const existing = searchInFlight.get(searchCacheKey);
    if (existing) {
      return existing;
    }
  }

  let promise;
  const run = async () => {
    try {
      const result = await executeSearchAggregatedTitles({
        keyword,
        hasQuery,
        type,
        genre,
        country,
        parsedYear,
        cleanSource,
        cleanCategory,
        cleanSort,
        safePage,
        safeLimit,
      });
      searchResultCache.set(searchCacheKey, result, SEARCH_RESULT_CACHE_TTL_MS);
      return result;
    } finally {
      if (!bypassCache && searchInFlight.get(searchCacheKey) === promise) {
        searchInFlight.delete(searchCacheKey);
      }
    }
  };

  promise = run();
  if (!bypassCache) {
    searchInFlight.set(searchCacheKey, promise);
  }
  return promise;
}

async function executeSearchAggregatedTitles({
  keyword,
  hasQuery,
  type,
  genre,
  country,
  parsedYear,
  cleanSource,
  cleanCategory,
  cleanSort,
  safePage,
  safeLimit,
}) {

  if (cleanCategory) {
    let categoryResult;
    if (cleanCategory === 'upcoming') {
      if (cleanSource !== 'all' && cleanSource !== 'phimapi') {
        categoryResult = await getAggregatedLatestTitles({
          source: cleanSource,
          category: 'upcoming',
          page: 1,
          limit: 100,
        });
      } else {
        categoryResult = await getAggregatedUpcomingCatalog({
          year: parsedYear,
          page: 1,
          limit: 100,
        });
      }
    } else if (cleanCategory === 'top-rated') {
      categoryResult = await getAggregatedTopRatedTitles({
        source: cleanSource,
        page: 1,
        limit: 100,
      });
    } else {
      categoryResult = await getAggregatedLatestTitles({
        source: cleanSource,
        category: cleanCategory,
        page: 1,
        limit: 60,
      });
    }

    const pool = Array.isArray(categoryResult?.items) ? categoryResult.items : [];
    const queryInfo = hasQuery
      ? await resolveSearchQueries(keyword, {
          targetLangs: detectTitleSourceLanguage(keyword) ? ['vi'] : [],
        })
      : { variants: [] };
    const cleanCountry =
      typeof country === 'string' && country.trim() ? country.trim().toLowerCase() : undefined;

    const filtered = pool.filter((item) => {
      if (cleanSource !== 'all' && item.source && !matchesSourceFilter(item.source, cleanSource)) {
        return false;
      }
      if (hasQuery) {
        if (
          !matchesSearchKeyword(
            [item.title, item.originalTitle, rawSlugSearchText(item.slug)],
            queryInfo.variants
          )
        ) {
          return false;
        }
      }
      if (type && item.type !== type) return false;
      if (genre && !matchesCanonicalGenre(item.genres, genre)) {
        return false;
      }
      if (cleanCountry && (!item.countryCode || !countryMatchesFilter(item.countryCode, cleanCountry))) {
        return false;
      }
      if (parsedYear !== undefined && item.releaseYear !== parsedYear) {
        return false;
      }
      return true;
    });

    const sorted = applySearchSort(filtered, {
      sort: cleanSort,
      hasQuery,
      queryVariants: queryInfo.variants,
    });
    const offset = (safePage - 1) * safeLimit;
    const paginated = sorted.slice(offset, offset + safeLimit);
    indexItems(paginated);

    return {
      items: paginated,
      total: sorted.length,
      page: safePage,
      limit: safeLimit,
    };
  }

  if (cleanSource === 'phimapi') {
    const mappedGenre = genre ? resolvePhimApiGenreSlug(genre) : undefined;
    if (genre && !mappedGenre) {
      return { items: [], total: 0, page: safePage, limit: safeLimit };
    }
    const ctx = await resolveSourceSearchContext(cleanSource, keyword);
    const res = await searchLiveTitles({
      q: ctx.upstreamQuery,
      type,
      genre: mappedGenre,
      country,
      year: parsedYear,
      page: safePage,
      limit: safeLimit,
    });
    const localized = (
      await localizeCatalogTitles(res.items, hasQuery ? { maxUncached: 60 } : undefined)
    ).map((item) => normalizeTitleSummary(item));
    const sorted = applySearchSort(localized, {
      sort: cleanSort,
      hasQuery,
      queryVariants: ctx.variants,
    }).slice(0, safeLimit);
    indexItems(sorted);
    return { ...res, items: sorted };
  }

  if (cleanSource === 'nguonc') {
    const ctx = await resolveSourceSearchContext(cleanSource, keyword);
    const res = await searchNguonCTitles({
      q: ctx.upstreamQuery,
      genre,
      country,
      page: safePage,
      limit: safeLimit,
      prefixSlug: true,
    });
    const filtered = res.items.filter((item) => {
      if (type && item.type !== type) return false;
      if (parsedYear !== undefined && item.releaseYear !== parsedYear) return false;
      return true;
    });
    const localized = (
      await localizeCatalogTitles(filtered, hasQuery ? { maxUncached: 60 } : undefined)
    ).map((item) => normalizeTitleSummary(item));
    const sorted = applySearchSort(localized, {
      sort: cleanSort,
      hasQuery,
      queryVariants: ctx.variants,
    }).slice(0, safeLimit);
    indexItems(sorted);
    return { items: sorted, total: filtered.length, page: safePage, limit: safeLimit };
  }

  if (cleanSource === 'vsmov') {
    const ctx = await resolveSourceSearchContext(cleanSource, keyword);
    const res = await searchVsmovTitles({
      q: ctx.upstreamQuery,
      genre,
      country,
      page: safePage,
      limit: safeLimit,
      prefixSlug: true,
    });
    const filtered = res.items.filter((item) => {
      if (type && item.type !== type) return false;
      if (genre && (hasQuery || item.genres.length > 0) && !matchesCanonicalGenre(item.genres, genre)) {
        return false;
      }
      if (country && item.countryCode && !countryMatchesFilter(item.countryCode, country)) return false;
      if (parsedYear !== undefined && item.releaseYear !== parsedYear) return false;
      return true;
    });
    const localized = (
      await localizeCatalogTitles(filtered, hasQuery ? { maxUncached: 60 } : undefined)
    ).map((item) => normalizeTitleSummary(item));
    const sorted = applySearchSort(localized, {
      sort: cleanSort,
      hasQuery,
      queryVariants: ctx.variants,
    }).slice(0, safeLimit);
    indexItems(sorted);
    return {
      items: sorted,
      total: type || genre || country || parsedYear !== undefined ? filtered.length : res.total,
      page: safePage,
      limit: safeLimit,
    };
  }

  if (hasQuery && isLocallyFilteredSource(cleanSource)) {
    if ((isVimeoSource(cleanSource) || isWikimediaSource(cleanSource)) && type === 'series') {
      return { items: [], total: 0, page: safePage, limit: safeLimit };
    }
    const queryInfo = await resolveSourceSearchContext(cleanSource, keyword);
    return fetchLocalPoolForSource({
      cleanSource,
      queryInfo,
      type,
      genre,
      country,
      parsedYear,
      sort: cleanSort,
      safePage,
      safeLimit,
    });
  }

  if (cleanSource === 'archive' || isArchiveCollectionSource(cleanSource)) {
    if (type === 'series') {
      return { items: [], total: 0, page: safePage, limit: safeLimit };
    }
    const ctx = await resolveSourceSearchContext(cleanSource, keyword);
    const res =
      cleanSource === 'archive'
        ? await getArchiveFeatureFilms({ q: ctx.upstreamQuery, page: safePage, limit: safeLimit })
        : await getArchiveCollectionFilms({
            sourceKey: cleanSource,
            q: ctx.upstreamQuery,
            page: safePage,
            limit: safeLimit,
          });
    const extraIndexedHits =
      hasQuery && safePage === 1
        ? searchIndexedCatalog({
            queryVariants: ctx.variants,
            source: cleanSource,
            type,
            genre,
            country,
            year: parsedYear,
            limit: safeLimit,
          })
        : [];
    return finalizeMovieSourceSearch(res, {
      genre,
      parsedYear,
      sort: cleanSort,
      hasQuery,
      queryVariants: ctx.variants,
      safePage,
      safeLimit,
      keepUpstreamTotalOnYear: true,
      extraIndexedHits,
    });
  }

  if (cleanSource === 'peertube' || isPeerTubeInstanceSource(cleanSource)) {
    if (type === 'series') {
      return { items: [], total: 0, page: safePage, limit: safeLimit };
    }
    const ctx = await resolveSourceSearchContext(cleanSource, keyword);
    const res =
      cleanSource === 'peertube'
        ? await getPeerTubeFilms({ q: ctx.upstreamQuery, page: safePage, limit: safeLimit })
        : await getPeerTubeInstanceFilms({
            sourceKey: cleanSource,
            q: ctx.upstreamQuery,
            page: safePage,
            limit: safeLimit,
          });
    const extraIndexedHits =
      hasQuery && safePage === 1
        ? searchIndexedCatalog({
            queryVariants: ctx.variants,
            source: cleanSource,
            type,
            genre,
            country,
            year: parsedYear,
            limit: safeLimit,
          })
        : [];
    return finalizeMovieSourceSearch(res, {
      genre,
      parsedYear,
      sort: cleanSort,
      hasQuery,
      queryVariants: ctx.variants,
      safePage,
      safeLimit,
      extraIndexedHits,
    });
  }

  if (cleanSource === 'dailymotion' || isDailymotionChannelSource(cleanSource)) {
    if (type === 'series') {
      return { items: [], total: 0, page: safePage, limit: safeLimit };
    }
    const ctx = await resolveSourceSearchContext(cleanSource, keyword);
    const res =
      cleanSource === 'dailymotion'
        ? await getDailymotionFilms({ q: ctx.upstreamQuery, page: safePage, limit: safeLimit })
        : await getDailymotionChannelFilms({
            sourceKey: cleanSource,
            q: ctx.upstreamQuery,
            page: safePage,
            limit: safeLimit,
          });
    const extraIndexedHits =
      hasQuery && safePage === 1
        ? searchIndexedCatalog({
            queryVariants: ctx.variants,
            source: cleanSource,
            type,
            genre,
            country,
            year: parsedYear,
            limit: safeLimit,
          })
        : [];
    return finalizeMovieSourceSearch(res, {
      genre,
      country,
      parsedYear,
      sort: cleanSort,
      hasQuery,
      queryVariants: ctx.variants,
      safePage,
      safeLimit,
      filterByCountry: true,
      extraIndexedHits,
    });
  }

  for (const [matchesSource, fetchFn] of [
    [isBilibiliSource, getBilibiliFilms],
    [isK20Source, getK20Films],
    [
      (s) => s === 'youtube' || isYouTubeSource(s),
      (opts) =>
        getYouTubeFilms({
          ...opts,
          sourceKey: opts.sourceKey === 'youtube' ? 'yt_muse_vn' : opts.sourceKey,
        }),
    ],
  ]) {
    if (!matchesSource(cleanSource)) continue;
    const ctx = await resolveSourceSearchContext(cleanSource, keyword);
    const res = await fetchFn({
      sourceKey: cleanSource,
      q: ctx.upstreamQuery,
      page: safePage,
      limit: safeLimit,
    });
    const combined =
      hasQuery && safePage === 1
        ? mergeAndDeduplicateItems(
            res.items || [],
            searchIndexedCatalog({
              queryVariants: ctx.variants,
              source: cleanSource,
              type,
              genre,
              country,
              year: parsedYear,
              limit: safeLimit,
            })
          )
        : res.items || [];
    const filtered = combined.filter((item) => {
      if (type && item.type !== type) return false;
      if (genre && !matchesCanonicalGenre(item.genres, genre)) return false;
      if (country && item.countryCode && !countryMatchesFilter(item.countryCode, country)) return false;
      if (parsedYear !== undefined && item.releaseYear !== parsedYear) return false;
      return true;
    });
    const localized = (
      await localizeCatalogTitles(filtered, hasQuery ? { maxUncached: 60 } : undefined)
    ).map((item) => normalizeTitleSummary(item));
    const sorted = applySearchSort(localized, {
      sort: cleanSort,
      hasQuery,
      queryVariants: ctx.variants,
    }).slice(0, safeLimit);
    indexItems(sorted);
    return {
      items: sorted,
      total: type || genre || country || parsedYear !== undefined ? filtered.length : res.total,
      page: safePage,
      limit: safeLimit,
    };
  }

  for (const [matchesSource, fetchFn, filterByCountry] of [
    [isOdyseeSource, getOdyseeFilms, false],
    [isVimeoSource, getVimeoFilms, false],
    [isNasaSource, getNasaFilms, true],
    [isWikimediaSource, getWikimediaFilms, false],
    [isAcFunSource, getAcFunFilms, true],
  ]) {
    if (!matchesSource(cleanSource)) continue;
    if (type === 'series') {
      return { items: [], total: 0, page: safePage, limit: safeLimit };
    }
    const ctx = await resolveSourceSearchContext(cleanSource, keyword);
    const res = await fetchFn({
      sourceKey: cleanSource,
      q: ctx.upstreamQuery,
      page: safePage,
      limit: safeLimit,
    });
    const extraIndexedHits =
      hasQuery && safePage === 1
        ? searchIndexedCatalog({
            queryVariants: ctx.variants,
            source: cleanSource,
            type,
            genre,
            country,
            year: parsedYear,
            limit: safeLimit,
          })
        : [];
    return finalizeMovieSourceSearch(res, {
      genre,
      country,
      parsedYear,
      sort: cleanSort,
      hasQuery,
      queryVariants: ctx.variants,
      safePage,
      safeLimit,
      filterByCountry,
      extraIndexedHits,
    });
  }

  if (cleanSource === 'ai') {
    const ctx = await resolveSourceSearchContext(cleanSource, keyword);
    const res = await getAiFilms({
      q: keyword,
      cnQuery: ctx.cnQuery,
      country,
      type,
      page: safePage,
      limit: safeLimit,
    });
    const combined =
      hasQuery && safePage === 1
        ? mergeAndDeduplicateItems(
            res.items || [],
            searchIndexedCatalog({
              queryVariants: ctx.variants,
              source: cleanSource,
              type,
              genre,
              country,
              year: parsedYear,
              limit: safeLimit,
            })
          )
        : res.items || [];
    const filtered = combined.filter((item) => {
      if (genre && !matchesCanonicalGenre(item.genres, genre)) return false;
      if (parsedYear !== undefined && item.releaseYear !== parsedYear) return false;
      return true;
    });
    const localized = (
      await localizeCatalogTitles(filtered, hasQuery ? { maxUncached: 60 } : undefined)
    ).map((item) => normalizeTitleSummary(item));
    const sorted = applySearchSort(localized, {
      sort: cleanSort,
      hasQuery,
      queryVariants: ctx.variants,
    }).slice(0, safeLimit);
    indexItems(sorted);
    return {
      items: sorted,
      total:
        genre || parsedYear !== undefined
          ? filtered.length
          : Math.max(Number(res.total) || 0, sorted.length),
      page: safePage,
      limit: safeLimit,
    };
  }

  if (MACCMS_PROVIDER_KEYS.includes(cleanSource)) {
    const ctx = await resolveSourceSearchContext(cleanSource, keyword);
    const res = await searchMacCmsTitles({
      providerKey: cleanSource,
      q: ctx.upstreamQuery,
      type,
      page: safePage,
      limit: safeLimit,
    });
    const combined =
      hasQuery && safePage === 1
        ? mergeAndDeduplicateItems(
            res.items || [],
            searchIndexedCatalog({
              queryVariants: ctx.variants,
              source: cleanSource,
              type,
              genre,
              country,
              year: parsedYear,
              limit: safeLimit,
            })
          )
        : res.items || [];
    const filtered = combined.filter((item) => {
      if (genre && !matchesCanonicalGenre(item.genres, genre)) return false;
      if (country && item.countryCode && !countryMatchesFilter(item.countryCode, country)) return false;
      if (parsedYear !== undefined && item.releaseYear !== parsedYear) return false;
      return true;
    });
    const localized = (
      await localizeCatalogTitles(filtered, hasQuery ? { maxUncached: 60 } : undefined)
    ).map((item) => normalizeTitleSummary(item));
    const sorted = applySearchSort(localized, {
      sort: cleanSort,
      hasQuery,
      queryVariants: ctx.variants,
    }).slice(0, safeLimit);
    indexItems(sorted);
    return {
      items: sorted,
      total:
        genre || country || parsedYear !== undefined
          ? filtered.length
          : Math.max(Number(res.total) || 0, sorted.length),
      page: safePage,
      limit: safeLimit,
    };
  }

  if (cleanSource === 'ophim') {
    const ctx = await resolveSourceSearchContext(cleanSource, keyword);
    const res = await searchOPhimTitles({ q: ctx.upstreamQuery, page: safePage, limit: safeLimit });
    const filtered = res.items.filter((item) => {
      if (type && item.type !== type) return false;
      if (genre && !matchesCanonicalGenre(item.genres, genre)) return false;
      if (country && !countryMatchesFilter(item.countryCode, country)) return false;
      if (parsedYear !== undefined && item.releaseYear !== parsedYear) return false;
      return true;
    });
    const localized = (
      await localizeCatalogTitles(filtered, hasQuery ? { maxUncached: 60 } : undefined)
    ).map((item) => normalizeTitleSummary(item));
    const sorted = applySearchSort(localized, {
      sort: cleanSort,
      hasQuery,
      queryVariants: ctx.variants,
    }).slice(0, safeLimit);
    indexItems(sorted);
    return { items: sorted, total: filtered.length, page: safePage, limit: safeLimit };
  }

  const cleanGenre = typeof genre === 'string' && genre.trim() ? genre.trim().toLowerCase() : undefined;
  const phimGenre = cleanGenre ? resolvePhimApiGenreSlug(cleanGenre) : undefined;
  const ncGenre = cleanGenre ? resolveNguonCGenreSlug(cleanGenre) : undefined;
  const vsGenre = cleanGenre ? resolveVsmovGenreSlug(cleanGenre) : undefined;

  const detectedScriptLang = hasQuery ? detectTitleSourceLanguage(keyword) : null;
  const hasViDiacritics = hasQuery ? VI_DIACRITIC_RE.test(keyword) : false;
  let queryInfo = hasQuery
    ? await resolveSearchQueries(keyword, {
        targetLangs: detectedScriptLang ? ['vi', 'zh-CN'] : ['zh-CN'],
        allowPhimApiRecovery: false,
      })
    : {
        raw: '',
        viQuery: '',
        byLang: {},
        variants: [],
        recoveredAccented: null,
        detectedScriptLang: null,
      };

  const buildViTasks = (viQ) => {
    const tasks = [];
    if (!cleanGenre || phimGenre) {
      tasks.push(
        runTrackedSearchProvider('phimapi', () =>
          searchLiveTitles({
            q: viQ,
            type,
            genre: phimGenre,
            country,
            year: parsedYear,
            page: safePage,
            limit: safeLimit,
          })
        )
      );
    }
    if (!cleanGenre || ncGenre) {
      tasks.push(
        runTrackedSearchProvider('nguonc', () =>
          searchNguonCTitles({
            q: viQ,
            genre: cleanGenre,
            country,
            page: safePage,
            limit: safeLimit,
            prefixSlug: true,
          })
        )
      );
    }
    if (!cleanGenre || vsGenre) {
      tasks.push(
        runTrackedSearchProvider('vsmov', () =>
          searchVsmovTitles({
            q: viQ,
            genre: cleanGenre,
            country,
            page: safePage,
            limit: safeLimit,
            prefixSlug: true,
          })
        )
      );
    }
    if (cleanGenre === 'hoat-hinh') {
      if (env.k20AnimeBaseUrl) {
        tasks.push(
          runTrackedSearchProvider('k20_anime', () =>
            getK20Films({
              sourceKey: type === 'movie' ? 'k20_movie' : 'k20_anime',
              q: viQ,
              page: safePage,
              limit: Math.min(safeLimit, 12),
            })
          )
        );
      }
      if (type !== 'series' && env.youtubeFeedBaseUrl) {
        tasks.push(
          runTrackedSearchProvider('yt_muse_vn', () =>
            getYouTubeFilms({
              sourceKey: 'yt_muse_vn',
              q: viQ,
              page: safePage,
              limit: Math.min(safeLimit, 10),
            })
          )
        );
      }
    }
    if (viQ && !cleanGenre) {
      if (env.k20AnimeBaseUrl) {
        tasks.push(
          runTrackedSearchProvider('k20_anime', () =>
            getK20Films({
              sourceKey: type === 'movie' ? 'k20_movie' : 'k20_anime',
              q: viQ,
              page: safePage,
              limit: Math.min(safeLimit, 6),
            })
          )
        );
      }
      if (type !== 'series' && env.youtubeFeedBaseUrl) {
        tasks.push(
          runTrackedSearchProvider('yt_muse_vn', () =>
            getYouTubeFilms({
              sourceKey: 'yt_muse_vn',
              q: viQ,
              page: safePage,
              limit: Math.min(safeLimit, 6),
            })
          )
        );
      }
    }
    if (env.ophimBaseUrl && !cleanGenre) {
      tasks.push(
        runTrackedSearchProvider('ophim', () =>
          searchOPhimTitles({ q: viQ, page: safePage, limit: safeLimit })
        )
      );
    }
    return tasks;
  };

  const buildOtherTasks = (cnQ, viQ) => {
    const specs = [];
    const pushSpec = (key, run) => {
      if (shouldSkipProvider(key)) return;
      specs.push({ key, run });
    };

    if (cleanGenre === 'phim-ai' && hasAnyAiSourceConfigured()) {
      pushSpec('ai', () =>
        getAiFilms({
          q: viQ || keyword,
          cnQuery: cnQ,
          country,
          type,
          page: safePage,
          limit: Math.min(safeLimit, 24),
        })
      );
    }
    if (cleanGenre === 'phim-doc-lap' && type !== 'series') {
      if (env.peerTubeSearchBaseUrl) {
        pushSpec('peertube', () =>
          getPeerTubeFilms({ q: keyword, page: safePage, limit: Math.min(safeLimit, 12) })
        );
      }
      if (env.vimeoApiBaseUrl) {
        pushSpec('vimeo', () =>
          getVimeoFilms({ sourceKey: 'vimeo', q: keyword, page: safePage, limit: Math.min(safeLimit, 12) })
        );
      }
      if (env.odyseeApiBaseUrl) {
        pushSpec('odysee', () =>
          getOdyseeFilms({ sourceKey: 'odysee', q: keyword, page: safePage, limit: Math.min(safeLimit, 12) })
        );
      }
    }
    if (cleanGenre === 'vu-tru-khoa-hoc' && type !== 'series') {
      if (env.nasaApiBaseUrl) {
        pushSpec('nasa', () =>
          getNasaFilms({ sourceKey: 'nasa', q: keyword, page: safePage, limit: Math.min(safeLimit, 12) })
        );
      }
      if (env.archiveBaseUrl) {
        pushSpec('archive', () =>
          getArchiveCollectionFilms({ sourceKey: 'ia_nasa', q: keyword, page: safePage, limit: Math.min(safeLimit, 12) })
        );
      }
    }
    if (cleanGenre === 'kinh-dien' && type !== 'series') {
      if (env.archiveBaseUrl) {
        pushSpec('archive', () =>
          getArchiveFeatureFilms({ q: keyword, page: safePage, limit: Math.min(safeLimit, 12) })
        );
      }
      if (env.wikimediaApiBaseUrl) {
        pushSpec('wikimedia', () =>
          getWikimediaFilms({ sourceKey: 'wikimedia', q: keyword, page: safePage, limit: Math.min(safeLimit, 12) })
        );
      }
    }
    if (cleanGenre === 'hoat-hinh' && env.bilibiliApiBaseUrl) {
      pushSpec('bilibili', () =>
        getBilibiliFilms({
          sourceKey: 'bili_anime_jp',
          q: cnQ || keyword,
          page: safePage,
          limit: Math.min(safeLimit, 10),
        })
      );
    }
    if (cleanGenre === 'phim-ngan' && type !== 'series' && env.youtubeFeedBaseUrl) {
      pushSpec('yt_omeleto', () =>
        getYouTubeFilms({
          sourceKey: 'yt_omeleto',
          q: keyword,
          page: safePage,
          limit: Math.min(safeLimit, 8),
        })
      );
    }
    if (cleanGenre === 'tai-lieu' && type !== 'series') {
      if (env.nasaApiBaseUrl) {
        pushSpec('nasa', () =>
          getNasaFilms({ sourceKey: 'nasa', q: keyword, page: safePage, limit: Math.min(safeLimit, 12) })
        );
      }
      if (env.odyseeApiBaseUrl) {
        pushSpec('odysee', () =>
          getOdyseeFilms({ sourceKey: 'od_doc', q: keyword, page: safePage, limit: Math.min(safeLimit, 12) })
        );
      }
      if (env.youtubeFeedBaseUrl) {
        pushSpec('yt_dw_doc', () =>
          getYouTubeFilms({ sourceKey: 'yt_dw_doc', q: keyword, page: safePage, limit: Math.min(safeLimit, 8) })
        );
      }
    }
    if (cleanGenre === 'co-trang' && env.bilibiliApiBaseUrl) {
      pushSpec('bilibili', () =>
        getBilibiliFilms({
          sourceKey: 'bili_drama_costume',
          q: cnQ || keyword,
          page: safePage,
          limit: Math.min(safeLimit, 12),
        })
      );
    }
    if (cleanGenre === 'tien-hiep' && env.bilibiliApiBaseUrl) {
      pushSpec('bilibili', () =>
        getBilibiliFilms({
          sourceKey: 'bili_donghua_fantasy',
          q: cnQ || keyword,
          page: safePage,
          limit: Math.min(safeLimit, 12),
        })
      );
    }
    if (cleanGenre === 'vo-thuat' && type !== 'series' && env.archiveBaseUrl) {
      pushSpec('archive', () =>
        getArchiveCollectionFilms({
          sourceKey: 'ia_kungfu',
          q: keyword,
          page: safePage,
          limit: Math.min(safeLimit, 12),
        })
      );
    }
    if (country && countryMatchesFilter('trung-quoc', country) && !cleanGenre && !keyword) {
      if (env.bilibiliApiBaseUrl) {
        pushSpec('bilibili', () =>
          getBilibiliFilms({
            sourceKey: type === 'movie' ? 'bili_movie' : 'bilibili',
            page: safePage,
            limit: Math.min(safeLimit, 12),
          })
        );
      }
      if (env.changzhangBaseUrl) {
        pushSpec('changzhang', () =>
          getMacCmsLatest({
            providerKey: 'changzhang',
            category: 'china',
            page: safePage,
            limit: Math.min(safeLimit, 12),
          })
        );
      }
    }
    if (country && countryMatchesFilter('nhat-ban', country) && !cleanGenre && !keyword) {
      if (env.k20AnimeBaseUrl) {
        pushSpec('k20_anime', () =>
          getK20Films({
            sourceKey: type === 'movie' ? 'k20_movie' : 'k20_anime',
            page: safePage,
            limit: Math.min(safeLimit, 12),
          })
        );
      }
      if (env.bilibiliApiBaseUrl) {
        pushSpec('bilibili', () =>
          getBilibiliFilms({
            sourceKey: 'bili_anime_jp',
            page: safePage,
            limit: Math.min(safeLimit, 10),
          })
        );
      }
      if (type !== 'series' && env.youtubeFeedBaseUrl) {
        pushSpec('yt_muse_vn', () =>
          getYouTubeFilms({
            sourceKey: 'yt_muse_vn',
            page: safePage,
            limit: Math.min(safeLimit, 10),
          })
        );
      }
    }
    if (country && countryMatchesFilter('viet-nam', country) && !cleanGenre && !keyword && type !== 'series' && env.youtubeFeedBaseUrl) {
      pushSpec('yt_vtv_giaitri', () =>
        getYouTubeFilms({
          sourceKey: 'yt_vtv_giaitri',
          page: safePage,
          limit: Math.min(safeLimit, 10),
        })
      );
    }

    if (keyword && type !== 'series' && !cleanGenre && (!country || countryMatchesFilter('us', country))) {
      pushSpec('archive', () =>
        getArchiveFeatureFilms({ q: keyword, page: safePage, limit: Math.min(safeLimit, 8) })
      );
    }
    if (keyword && type !== 'series' && !cleanGenre) {
      pushSpec('peertube', () =>
        getPeerTubeFilms({ q: keyword, page: safePage, limit: Math.min(safeLimit, 6) })
      );
      pushSpec('dailymotion', () =>
        getDailymotionFilms({ q: keyword, page: safePage, limit: Math.min(safeLimit, 6) })
      );
      if (env.odyseeApiBaseUrl) {
        pushSpec('odysee', () =>
          getOdyseeFilms({ q: keyword, page: safePage, limit: Math.min(safeLimit, 6) })
        );
      }
      if (env.vimeoApiBaseUrl) {
        pushSpec('vimeo', () =>
          getVimeoFilms({ q: keyword, page: safePage, limit: Math.min(safeLimit, 6) })
        );
      }
      if (env.nasaApiBaseUrl) {
        pushSpec('nasa', () =>
          getNasaFilms({ q: keyword, page: safePage, limit: Math.min(safeLimit, 6) })
        );
      }
      if (env.wikimediaApiBaseUrl) {
        pushSpec('wikimedia', () =>
          getWikimediaFilms({ q: keyword, page: safePage, limit: Math.min(safeLimit, 6) })
        );
      }
      if (env.acfunBaseUrl) {
        pushSpec('acfun', () =>
          getAcFunFilms({ q: cnQ || keyword, page: safePage, limit: Math.min(safeLimit, 6) })
        );
      }
    }
    if (keyword && !cleanGenre) {
      if (hasAnyAiSourceConfigured()) {
        pushSpec('ai', () =>
          getAiFilms({
            q: keyword,
            cnQuery: cnQ,
            country,
            type,
            page: safePage,
            limit: Math.min(safeLimit, 6),
          })
        );
      }
      if (env.bilibiliApiBaseUrl) {
        pushSpec('bilibili', () =>
          getBilibiliFilms({
            sourceKey: 'bili_shortdrama',
            q: cnQ || keyword,
            page: safePage,
            limit: Math.min(safeLimit, 6),
          })
        );
      }
      for (const [providerKey, envKey, providerLimit] of [
        ['ffzy', 'ffzyBaseUrl', 6],
        ['ikun', 'ikunBaseUrl', 6],
        ['rycj', 'rycjBaseUrl', 4],
        ['suoni', 'suoniBaseUrl', 4],
        ['zuid', 'zuidBaseUrl', 4],
        ['sdzy', 'sdzyBaseUrl', 4],
        ['niuniu', 'niuniuBaseUrl', 4],
        ['wujin', 'wujinBaseUrl', 4],
        ['bfzy', 'bfzyBaseUrl', 4],
        ['lzi', 'lziBaseUrl', 4],
        ['dytt', 'dyttBaseUrl', 4],
        ['modu', 'moduBaseUrl', 4],
        ['yzzy', 'yzzyBaseUrl', 4],
        ['hongniu', 'hongniuBaseUrl', 4],
        ['jisu', 'jisuBaseUrl', 4],
        ['iqiyi', 'iqiyiBaseUrl', 4],
        ['changzhang', 'changzhangBaseUrl', 4],
        ['jiji', 'jijiBaseUrl', 4],
        ['zy360', 'zy360BaseUrl', 4],
        ['juliang', 'juliangBaseUrl', 4],
        ['ddzy', 'ddzyBaseUrl', 4],
        ['qlys', 'qlysBaseUrl', 4],
      ]) {
        if (env[envKey]) {
          pushSpec(providerKey, () =>
            searchMacCmsTitles({
              providerKey,
              q: cnQ || keyword,
              type,
              page: safePage,
              limit: Math.min(safeLimit, providerLimit),
            })
          );
        }
      }
    }

    return orderSearchSpecsByPriority(specs).map((spec) =>
      runTrackedSearchProvider(spec.key, spec.run)
    );
  };

  let settled;
  const needsViRecoveryFromSearch =
    hasQuery &&
    !cleanGenre &&
    !detectedScriptLang &&
    !hasViDiacritics &&
    !queryInfo.recoveredAccented &&
    !queryInfo.byLang['zh-CN'];

  if (needsViRecoveryFromSearch) {
    const viSettled = await Promise.allSettled(buildViTasks(queryInfo.viQuery));
    const viCandidateTitles = [];
    for (const outcome of viSettled) {
      if (outcome.status === 'fulfilled' && Array.isArray(outcome.value?.items)) {
        for (const item of outcome.value.items) {
          if (item?.title) viCandidateTitles.push(item.title);
        }
      }
    }
    const recovered = recoverAccentedVietnamesePhrase(keyword, viCandidateTitles);
    if (recovered) {
      const retranslated = await translateSearchQuery(keyword, ['zh-CN'], {
        recoveredAccented: recovered,
      });
      const mergedVariants = Array.from(
        new Set([...queryInfo.variants, recovered, ...retranslated.variants])
      );
      queryInfo = {
        ...queryInfo,
        recoveredAccented: recovered,
        byLang: { ...queryInfo.byLang, ...retranslated.byLang },
        variants: mergedVariants,
      };
    }
    const otherSettled = await Promise.allSettled(
      buildOtherTasks(queryInfo.byLang['zh-CN'] || '', queryInfo.viQuery)
    );
    settled = [...viSettled, ...otherSettled];
  } else {
    const viTasks = buildViTasks(queryInfo.viQuery);
    const otherTasks = buildOtherTasks(queryInfo.byLang['zh-CN'] || '', queryInfo.viQuery);
    settled = await Promise.allSettled([...viTasks, ...otherTasks]);
  }

  let merged = [];
  let total = 0;

  for (const outcome of settled) {
    if (outcome.status === 'fulfilled' && outcome.value) {
      merged = mergeAndDeduplicateItems(merged, outcome.value.items || []);
      total += Number(outcome.value.total) || 0;
    }
  }

  if (hasQuery && safePage === 1) {
    const indexedHits = searchIndexedCatalog({
      queryVariants: queryInfo.variants,
      type,
      genre: cleanGenre,
      country,
      year: parsedYear,
      limit: safeLimit,
    });
    if (indexedHits.length > 0) {
      merged = mergeAndDeduplicateItems(merged, indexedHits);
    }
  }

  const filtered = merged.filter((item) => {
    if (type && item.type !== type) return false;
    if (!matchesAggregatedGenreFilter(item, cleanGenre, { hasQuery, phimGenre, ncGenre, vsGenre })) {
      return false;
    }
    if (country && item.countryCode && !countryMatchesFilter(item.countryCode, country)) return false;
    if (parsedYear !== undefined && item.releaseYear !== parsedYear) return false;
    return true;
  });

  if (hasQuery) {
    const localized = (await localizeCatalogTitles(filtered, { maxUncached: 60 })).map((item) =>
      normalizeTitleSummary(item)
    );
    const sorted = applySearchSort(localized, {
      sort: cleanSort,
      hasQuery: true,
      queryVariants: queryInfo.variants,
    });
    const finalItems = sorted.slice(0, safeLimit);
    indexItems(finalItems);
    return {
      items: finalItems,
      total: Math.max(total, finalItems.length),
      page: safePage,
      limit: safeLimit,
    };
  }

  const sorted = applySearchSort(filtered, { sort: cleanSort, hasQuery: false });
  const finalItems = (await localizeCatalogTitles(sorted.slice(0, safeLimit))).map((item) =>
    normalizeTitleSummary(item)
  );
  indexItems(finalItems);

  return {
    items: finalItems,
    total: Math.max(total, finalItems.length),
    page: safePage,
    limit: safeLimit,
  };
}

function normalizeSlugList(values, maxItems) {
  if (!Array.isArray(values)) {
    return [];
  }
  const seen = new Set();
  const out = [];
  for (const raw of values) {
    if (typeof raw !== 'string') continue;
    const clean = raw.trim().toLowerCase();
    if (!clean || seen.has(clean)) continue;
    seen.add(clean);
    out.push(clean);
    if (maxItems && out.length >= maxItems) break;
  }
  return out;
}

function collectCachedRecommendationPool() {
  let pool = [];
  const cachedHomeRails = getCachedHomeRails();
  if (Array.isArray(cachedHomeRails)) {
    for (const rail of cachedHomeRails) {
      if (Array.isArray(rail?.items) && rail.items.length > 0) {
        pool = mergeAndDeduplicateItems(pool, rail.items);
      }
    }
  }
  const cachedTopRated = homeCache.get('aggregated:top-rated:v1');
  if (Array.isArray(cachedTopRated) && cachedTopRated.length > 0) {
    pool = mergeAndDeduplicateItems(pool, cachedTopRated);
  }
  if (searchableTitleCatalog.size > 0) {
    pool = mergeAndDeduplicateItems(pool, Array.from(searchableTitleCatalog.values()));
  }
  return pool;
}

export async function getPersonalizedRecommendations({
  preferredGenres = [],
  preferredCountries = [],
  excludeSlugs = [],
  limit = 16,
} = {}) {
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 16;
  const reasonGenres = normalizeSlugList(preferredGenres, 2);
  const topCountries = normalizeSlugList(preferredCountries, 1);
  const excludedSet = new Set(
    (Array.isArray(excludeSlugs) ? excludeSlugs : [])
      .filter((s) => typeof s === 'string' && s.trim())
      .map((s) => rawSlugKey(s))
  );

  const cacheKey = `rec:g=${reasonGenres.join(',')}|c=${topCountries.join(',')}|x=${Array.from(excludedSet).sort().join(',')}|l=${safeLimit}`;
  const cached = recommendationsCache.get(cacheKey);
  if (cached) {
    return cached;
  }

  const genreSet = new Set(reasonGenres);
  const countrySet = new Set(topCountries);
  let combined = collectCachedRecommendationPool();

  const countMatchingCandidates = (list) =>
    list.reduce((acc, item) => {
      if (!item?.slug || excludedSet.has(rawSlugKey(item.slug))) return acc;
      if (genreSet.size === 0 && countrySet.size === 0) return acc + 1;
      const hasGenre =
        Array.isArray(item.genres) &&
        item.genres.some((g) => g?.slug && genreSet.has(String(g.slug).trim().toLowerCase()));
      const hasCountry =
        Boolean(item.countryCode) &&
        countrySet.has(String(item.countryCode).trim().toLowerCase());
      return hasGenre || hasCountry ? acc + 1 : acc;
    }, 0);

  const cachedMatchCount = countMatchingCandidates(combined);
  const upstreamTasks = [];

  if (cachedMatchCount < safeLimit) {
    const searchSpecs = [
      ...reasonGenres.map((genre) => () =>
        searchAggregatedTitles({ genre, sort: 'rating', page: 1, limit: 20 })
      ),
      ...topCountries.map((country) => () =>
        searchAggregatedTitles({ country, sort: 'rating', page: 1, limit: 20 })
      ),
    ].slice(0, MAX_RECOMMENDATION_UPSTREAM_SEARCHES);

    for (const runSpec of searchSpecs) {
      upstreamTasks.push(runSpec());
    }

    if (upstreamTasks.length === 0) {
      upstreamTasks.push(getAggregatedTopRatedTitles({ page: 1, limit: 24 }));
    }
  }

  if (upstreamTasks.length > 0) {
    const settled = await Promise.allSettled(upstreamTasks);
    for (const outcome of settled) {
      if (outcome.status === 'fulfilled' && outcome.value?.items) {
        combined = mergeAndDeduplicateItems(combined, outcome.value.items);
      }
    }
  }

  const filtered = combined.filter((item) => item?.slug && !excludedSet.has(rawSlugKey(item.slug)));
  const enriched = enrichItemsWithDatasetRatings(filtered);

  const scored = enriched
    .map((item) => {
      const genreMatches = Array.isArray(item.genres)
        ? item.genres.reduce((acc, g) => {
            const slug = g?.slug ? String(g.slug).trim().toLowerCase() : '';
            return slug && genreSet.has(slug) ? acc + 1 : acc;
          }, 0)
        : 0;
      const countrySlug = item.countryCode ? String(item.countryCode).trim().toLowerCase() : '';
      const countryMatch = countrySlug && countrySet.has(countrySlug) ? 1 : 0;
      const ratingBase =
        typeof item.rating === 'number' && Number.isFinite(item.rating) && item.rating > 0
          ? item.rating
          : 6.0;
      const score = genreMatches * 3 + countryMatch * 2 + ratingBase * 0.4;
      return { item, score };
    })
    .sort((a, b) => {
      if (b.score !== a.score) return b.score - a.score;
      const ratingDiff = (b.item.rating ?? 0) - (a.item.rating ?? 0);
      if (ratingDiff !== 0) return ratingDiff;
      return (b.item.voteCount ?? 0) - (a.item.voteCount ?? 0);
    })
    .slice(0, safeLimit)
    .map((entry) => entry.item);

  const localizedScored = (await localizeCatalogTitles(scored)).map((item) =>
    normalizeTitleSummary(item)
  );
  indexItems(localizedScored);
  const result = {
    items: localizedScored,
    reasonGenres,
  };
  if (localizedScored.length > 0) {
    recommendationsCache.set(cacheKey, result, RECOMMENDATIONS_CACHE_TTL_MS);
  }
  return result;
}

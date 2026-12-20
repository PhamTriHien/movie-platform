import path from 'node:path';
import {
  clearTitleTranslationCache,
  detectTitleSourceLanguage,
  localizeCatalogTitles,
  localizeTitleDetail,
  recoverAccentedVietnamesePhrase,
  translateSearchQuery,
  VI_DIACRITIC_RE,
} from '../metadata/title-translation.service.js';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { env } from '../../config/env.js';
import {
  clearMetadataEnrichmentCache,
  enrichItemsWithReleaseDates,
  enrichTitleDetailMetadata,
  isLowResBackdropUrl,
} from '../metadata/metadata-enrichment.service.js';
import { lookupImdbRating, lookupMovieLensRating } from '../ratings/ratings-dataset.service.js';
import {
  ACFUN_SOURCE_KEYS,
  ACFUN_SOURCES,
  clearAcFunCache,
  getAcFunFilms,
  getAcFunTitleBySlug,
  isAcFunSource,
  resolveAcFunEpisodeById,
} from './acfun.live.js';
import {
  getAiFilms,
  getAiFilmTitleBySlug,
  hasAnyAiSourceConfigured,
  resolveAiFilmEpisodeById,
} from './ai-films.live.js';
import {
  BILIBILI_SOURCE_KEYS,
  BILIBILI_SOURCES,
  clearBilibiliCache,
  getBilibiliFilms,
  getBilibiliTitleBySlug,
  isBilibiliSource,
  isBilibiliUgcSource,
  resolveBilibiliEpisodeById,
} from './bilibili.live.js';
import {
  DAILYMOTION_CHANNEL_SOURCE_KEYS,
  DAILYMOTION_CHANNEL_SOURCES,
  getDailymotionChannelFilms,
  getDailymotionFilms,
  getDailymotionTitleBySlug,
  isDailymotionChannelSource,
  resolveDailymotionEpisodeById,
} from './dailymotion.live.js';
import {
  ARCHIVE_COLLECTION_SOURCE_KEYS,
  ARCHIVE_COLLECTION_SOURCES,
  getArchiveCollectionFilms,
  getArchiveFeatureFilms,
  getArchiveTitleBySlug,
  isArchiveCollectionSource,
  resolveArchiveEpisodeById,
} from './internet-archive.live.js';
import {
  getMacCmsLatest,
  getMacCmsTitleBySlug,
  hasMacCmsCategory,
  hasMacCmsServerSearch,
  isMacCmsSlug,
  MACCMS_PROVIDER_KEYS,
  MACCMS_PROVIDERS_META,
  resolveMacCmsEpisodeById,
  searchMacCmsTitles,
} from './maccms.live.js';
import {
  clearK20Cache,
  getK20Films,
  getK20TitleBySlug,
  isK20Source,
  K20_SOURCE_KEYS,
  K20_SOURCES,
  resolveK20EpisodeById,
} from './k20-anime.live.js';
import {
  clearNasaCache,
  getNasaFilms,
  getNasaTitleBySlug,
  isNasaSource,
  NASA_SOURCE_KEYS,
  NASA_SOURCES,
  resolveNasaEpisodeById,
} from './nasa.live.js';
import {
  getNguonCLatest,
  getNguonCTitleBySlug,
  resolveNguonCEpisodeById,
  searchNguonCTitles,
} from './nguonc.live.js';
import {
  clearOdyseeCache,
  getOdyseeFilms,
  getOdyseeTitleBySlug,
  isOdyseeSource,
  ODYSEE_SOURCE_KEYS,
  ODYSEE_SOURCES,
  resolveOdyseeEpisodeById,
} from './odysee.live.js';
import {
  getOPhimLatest,
  getOPhimTitleBySlug,
  resolveOPhimEpisodeById,
  searchOPhimTitles,
} from './ophim.live.js';
import {
  getPeerTubeFilms,
  getPeerTubeInstanceFilms,
  getPeerTubeTitleBySlug,
  isPeerTubeInstanceSource,
  PEERTUBE_INSTANCE_SOURCE_KEYS,
  PEERTUBE_INSTANCE_SOURCES,
  resolvePeerTubeEpisodeById,
} from './peertube.live.js';
import {
  getLivePhimApiCategory,
  getLiveTaxonomies,
  getLiveTitleBySlug,
  resolveLiveEpisodeById,
  searchLiveTitles,
} from './phimapi.live.js';
import {
  createBoundedMap,
  createTtlCache,
  matchesSearchKeyword,
  normalizeSearchText,
  runWithProviderCacheBypass,
} from './provider-utils.js';
import {
  countryMatchesFilter,
  matchesCanonicalGenre,
  mergeCanonicalGenres,
  resolveNguonCGenreSlug,
  resolvePhimApiGenreSlug,
  resolveVsmovGenreSlug,
} from './taxonomy.js';
import {
  derivePlaybackMode,
  derivePosterAspect,
  normalizeTitleDetail,
  normalizeTitleSummary,
} from './source-normalizer.js';
import {
  clearVimeoCache,
  getVimeoFilms,
  getVimeoTitleBySlug,
  isVimeoSource,
  resolveVimeoEpisodeById,
  VIMEO_SOURCE_KEYS,
  VIMEO_SOURCES,
} from './vimeo.live.js';
import {
  getVsmovByCountry,
  getVsmovLatest,
  getVsmovTitleBySlug,
  resolveVsmovEpisodeById,
  searchVsmovTitles,
} from './vsmov.live.js';
import {
  clearWikimediaCache,
  getWikimediaFilms,
  getWikimediaTitleBySlug,
  isWikimediaSource,
  resolveWikimediaEpisodeById,
  WIKIMEDIA_SOURCE_KEYS,
  WIKIMEDIA_SOURCES,
} from './wikimedia.live.js';
import {
  clearYouTubeCache,
  getYouTubeFilms,
  getYouTubeTitleBySlug,
  isYouTubeSource,
  resolveYouTubeEpisodeById,
  YOUTUBE_SOURCE_KEYS,
  YOUTUBE_SOURCES,
} from './youtube.live.js';

const HOME_CACHE_TTL_MS = 5 * 60 * 1000;
const HOME_STALE_TTL_MS = 30 * 60 * 1000;
const BAYESIAN_PRIOR_MEAN = 6.5;
const BAYESIAN_MIN_VOTES = 25;
const WATCHLIST_UPDATE_MAX_ITEMS = 30;
const WATCHLIST_UPDATE_CONCURRENCY = 4;
const VALID_SOURCES = new Set([
  'all',
  'phimapi',
  'nguonc',
  'vsmov',
  ...MACCMS_PROVIDER_KEYS,
  'archive',
  'peertube',
  'dailymotion',
  'ai',
  ...PEERTUBE_INSTANCE_SOURCE_KEYS,
  ...ARCHIVE_COLLECTION_SOURCE_KEYS,
  ...DAILYMOTION_CHANNEL_SOURCE_KEYS,
  ...ODYSEE_SOURCE_KEYS,
  ...VIMEO_SOURCE_KEYS,
  ...NASA_SOURCE_KEYS,
  ...WIKIMEDIA_SOURCE_KEYS,
  ...ACFUN_SOURCE_KEYS,
  ...BILIBILI_SOURCE_KEYS,
  ...K20_SOURCE_KEYS,
  ...YOUTUBE_SOURCE_KEYS,
  'youtube',
  'ophim',
]);
const VALID_CATEGORIES = new Set([
  'latest',
  'top-rated',
  'theaters',
  'upcoming',
  'vietnam',
  'international',
  'movies',
  'series',
  'ultra-hd',
  'china',
  'asia',
  'animation',
  'tv-shows',
  'ai',
  'indie',
  'archive',
]);
const VALID_SORTS = new Set(['latest', 'rating', 'year']);

const homeCache = createTtlCache(20);
let homeCatalogCacheEntry = null;
let homeCatalogInFlight = null;
let homeCatalogForceInFlight = null;
let homeCatalogGeneration = 0;
const titleMetaIndex = createBoundedMap(2000);
const MAX_SEARCHABLE_CATALOG_ENTRIES = 4000;
const searchableTitleCatalog = new Map();

function upsertSearchableCatalog(item) {
  if (!item?.slug || !item?.title) {
    return;
  }
  const snapshot = toSearchableSnapshot(item);
  if (searchableTitleCatalog.has(item.slug)) {
    searchableTitleCatalog.delete(item.slug);
  } else if (searchableTitleCatalog.size >= MAX_SEARCHABLE_CATALOG_ENTRIES) {
    const oldestKey = searchableTitleCatalog.keys().next().value;
    if (oldestKey !== undefined) {
      searchableTitleCatalog.delete(oldestKey);
    }
  }
  searchableTitleCatalog.set(item.slug, snapshot);
}
const EPISODE_INDEX_LIMIT = 10000;
const EPISODE_SLUG_FLUSH_DEBOUNCE_MS = 150;
const aggregatedEpisodeIndex = createBoundedMap(EPISODE_INDEX_LIMIT);
const episodeSlugStore = createJsonStore(
  () => path.join(env.dataDir, 'episode-slug-index.json'),
  () => ({})
);
const persistedEpisodeSlugIndex = new Map();
const episodeRehydrateInFlight = new Map();
let slugIndexLoaded = false;
let slugIndexLoadedDataDir = null;
let slugIndexLoadPromise = null;
let slugIndexFlushTimer = null;
let slugIndexDirty = false;
let slugIndexFlushInFlight = null;

function resetSlugIndexRuntimeState() {
  if (slugIndexFlushTimer) {
    clearTimeout(slugIndexFlushTimer);
    slugIndexFlushTimer = null;
  }
  persistedEpisodeSlugIndex.clear();
  episodeRehydrateInFlight.clear();
  slugIndexDirty = false;
  slugIndexLoaded = false;
  slugIndexLoadedDataDir = null;
  slugIndexLoadPromise = null;
}

function setBoundedEpisodeSlugEntry(map, episodeId, titleSlug) {
  if (map.has(episodeId)) {
    map.delete(episodeId);
  } else if (map.size >= EPISODE_INDEX_LIMIT) {
    const oldestKey = map.keys().next().value;
    if (oldestKey !== undefined) {
      map.delete(oldestKey);
    }
  }
  map.set(episodeId, titleSlug);
}

function recordEpisodeSlugMapping(episodeId, titleSlug) {
  const cleanEp = typeof episodeId === 'string' ? episodeId.trim() : '';
  const cleanSlug = typeof titleSlug === 'string' ? titleSlug.trim() : '';
  if (!cleanEp || !cleanSlug) {
    return false;
  }
  if (persistedEpisodeSlugIndex.get(cleanEp) === cleanSlug) {
    return false;
  }
  setBoundedEpisodeSlugEntry(persistedEpisodeSlugIndex, cleanEp, cleanSlug);
  slugIndexDirty = true;
  return true;
}

async function ensureEpisodeSlugIndexLoaded() {
  const targetDir = env.dataDir;
  if (slugIndexLoaded && slugIndexLoadedDataDir === targetDir) {
    return;
  }
  if (slugIndexLoadedDataDir !== null && slugIndexLoadedDataDir !== targetDir) {
    resetSlugIndexRuntimeState();
  }
  if (!slugIndexLoadPromise) {
    const readDir = targetDir;
    slugIndexLoadPromise = (async () => {
      try {
        const raw = await episodeSlugStore.read();
        if (env.dataDir !== readDir) {
          return;
        }
        const sourceObj =
          raw && typeof raw === 'object' && !Array.isArray(raw)
            ? raw.entries && typeof raw.entries === 'object' && !Array.isArray(raw.entries)
              ? raw.entries
              : raw
            : {};
        const inMemoryEntries = Array.from(persistedEpisodeSlugIndex.entries());
        persistedEpisodeSlugIndex.clear();
        for (const [epId, slug] of Object.entries(sourceObj)) {
          if (typeof epId === 'string' && epId.trim() && typeof slug === 'string' && slug.trim()) {
            setBoundedEpisodeSlugEntry(persistedEpisodeSlugIndex, epId.trim(), slug.trim());
          }
        }
        for (const [epId, slug] of inMemoryEntries) {
          setBoundedEpisodeSlugEntry(persistedEpisodeSlugIndex, epId, slug);
        }
        slugIndexLoaded = true;
        slugIndexLoadedDataDir = readDir;
      } catch {
        slugIndexLoaded = true;
        slugIndexLoadedDataDir = readDir;
      } finally {
        slugIndexLoadPromise = null;
      }
    })();
  }
  await slugIndexLoadPromise;
}

function scheduleEpisodeSlugIndexFlush() {
  if (slugIndexFlushTimer) {
    return;
  }
  slugIndexFlushTimer = setTimeout(() => {
    slugIndexFlushTimer = null;
    void flushEpisodeSlugIndex().catch(() => {});
  }, EPISODE_SLUG_FLUSH_DEBOUNCE_MS);
  if (typeof slugIndexFlushTimer.unref === 'function') {
    slugIndexFlushTimer.unref();
  }
}

export async function flushEpisodeSlugIndex() {
  if (slugIndexFlushTimer) {
    clearTimeout(slugIndexFlushTimer);
    slugIndexFlushTimer = null;
  }
  if (slugIndexFlushInFlight) {
    await slugIndexFlushInFlight;
  }
  if (!slugIndexDirty) {
    return;
  }
  const run = (async () => {
    while (slugIndexDirty) {
      slugIndexDirty = false;
      const snapshot = Array.from(persistedEpisodeSlugIndex.entries());
      await episodeSlugStore.mutate((state) => {
        for (const [epId, slug] of snapshot) {
          if (Object.hasOwn(state, epId)) {
            delete state[epId];
          }
          state[epId] = slug;
        }
        const keys = Object.keys(state);
        if (keys.length > EPISODE_INDEX_LIMIT) {
          const excess = keys.length - EPISODE_INDEX_LIMIT;
          for (let i = 0; i < excess; i += 1) {
            delete state[keys[i]];
          }
        }
      });
    }
  })();
  slugIndexFlushInFlight = run;
  try {
    await run;
  } finally {
    if (slugIndexFlushInFlight === run) {
      slugIndexFlushInFlight = null;
    }
  }
}

function buildSourceTargetLangMap() {
  const map = new Map([
    ['phimapi', 'vi'],
    ['nguonc', 'vi'],
    ['vsmov', 'vi'],
    ['ophim', 'vi'],
  ]);

  for (const key of K20_SOURCE_KEYS) {
    map.set(key, 'vi');
  }
  for (const key of MACCMS_PROVIDER_KEYS) {
    map.set(key, 'zh-CN');
  }
  for (const key of BILIBILI_SOURCE_KEYS) {
    map.set(key, 'zh-CN');
  }
  for (const key of ACFUN_SOURCE_KEYS) {
    map.set(key, 'zh-CN');
  }

  for (const src of YOUTUBE_SOURCES) {
    const langLower = String(src.lang || '').toLowerCase();
    if (src.countryCode === 'viet-nam' || langLower.includes('việt') || langLower === 'vietsub') {
      map.set(src.key, 'vi');
    } else if (src.countryCode === 'han-quoc') {
      map.set(src.key, 'ko');
    } else if (src.countryCode === 'nhat-ban') {
      map.set(src.key, 'ja');
    } else if (src.countryCode === 'nga') {
      map.set(src.key, 'ru');
    } else {
      map.set(src.key, 'en');
    }
  }

  for (const src of DAILYMOTION_CHANNEL_SOURCES) {
    const labelStr = String(src.label || '');
    if (
      src.countryCode === 'viet-nam' ||
      /vietsub|lồng tiếng|thuyết minh|việt|vtv|thvl|uslt/i.test(labelStr)
    ) {
      map.set(src.key, 'vi');
    } else if (
      src.countryCode === 'trung-quoc' ||
      src.countryCode === 'hong-kong' ||
      src.countryCode === 'dai-loan'
    ) {
      map.set(src.key, 'zh-CN');
    } else if (src.countryCode === 'nhat-ban') {
      map.set(src.key, 'ja');
    } else if (src.countryCode === 'han-quoc') {
      map.set(src.key, 'ko');
    } else if (src.countryCode === 'thai-lan') {
      map.set(src.key, 'th');
    } else {
      map.set(src.key, 'en');
    }
  }

  for (const src of ARCHIVE_COLLECTION_SOURCES) {
    if (src.countryCode === 'nga') {
      map.set(src.key, 'ru');
    } else if (src.countryCode === 'nhat-ban') {
      map.set(src.key, 'ja');
    } else if (src.countryCode === 'han-quoc') {
      map.set(src.key, 'ko');
    } else if (src.countryCode === 'thai-lan') {
      map.set(src.key, 'th');
    } else {
      map.set(src.key, 'en');
    }
  }

  for (const src of PEERTUBE_INSTANCE_SOURCES) {
    if (/peervideo\.ru|santic-zombie\.ru/i.test(src.host)) {
      map.set(src.key, 'ru');
    } else if (/slat\.org/i.test(src.host)) {
      map.set(src.key, 'zh-CN');
    } else {
      map.set(src.key, 'en');
    }
  }

  return map;
}

const SOURCE_TARGET_LANG_MAP = buildSourceTargetLangMap();

function resolveSourceTargetLanguage(sourceKey) {
  if (typeof sourceKey !== 'string' || !sourceKey.trim()) {
    return null;
  }
  return SOURCE_TARGET_LANG_MAP.get(sourceKey.trim().toLowerCase()) ?? null;
}

function toSearchableSnapshot(item) {
  return {
    id: item.id,
    slug: item.slug,
    type: item.type || 'movie',
    title: item.title,
    originalTitle: item.originalTitle ?? null,
    synopsis: item.synopsis ?? null,
    releaseYear: item.releaseYear ?? null,
    releaseDate: item.releaseDate ?? null,
    releaseMonth: item.releaseMonth ?? null,
    releaseLabel: item.releaseLabel ?? null,
    durationText: item.durationText ?? null,
    durationMinutes: item.durationMinutes ?? null,
    status: item.status ?? null,
    statusLabel: item.statusLabel ?? null,
    isUpcoming: Boolean(item.isUpcoming),
    isTheatrical: Boolean(item.isTheatrical),
    countryCode: item.countryCode ?? null,
    countryName: item.countryName ?? null,
    ageRating: item.ageRating ?? null,
    posterUrl: item.posterUrl ?? null,
    backdropUrl: item.backdropUrl ?? null,
    quality: item.quality ?? null,
    lang: item.lang ?? null,
    episodeCurrent: item.episodeCurrent ?? null,
    rating: item.rating ?? null,
    voteCount: item.voteCount ?? null,
    imdbId: item.imdbId ?? null,
    tmdbId: item.tmdbId ?? null,
    modifiedAt: item.modifiedAt ?? null,
    source: item.source ?? null,
    sourceLabel: item.sourceLabel ?? null,
    posterAspect: item.posterAspect ?? derivePosterAspect(item),
    playbackMode: item.playbackMode ?? derivePlaybackMode(item),
    drmProtected: Boolean(item.drmProtected),
    genres: Array.isArray(item.genres) ? item.genres : [],
  };
}

function indexTitleSummary(item) {
  if (!item || !item.slug) {
    return;
  }
  upsertSearchableCatalog(item);
  const existing = titleMetaIndex.get(item.slug) || {};
  const nextGenres = Array.isArray(item.genres)
    ? item.genres
        .map((g) => (typeof g === 'string' ? g : g?.name))
        .filter((name) => typeof name === 'string' && name.trim())
    : existing.genres ?? [];
  titleMetaIndex.set(item.slug, {
    id: item.id ?? existing.id ?? null,
    title: item.title ?? existing.title ?? null,
    originalTitle: item.originalTitle ?? existing.originalTitle ?? null,
    synopsis: item.synopsis ?? existing.synopsis ?? null,
    posterUrl: item.posterUrl ?? existing.posterUrl ?? null,
    backdropUrl: item.backdropUrl ?? existing.backdropUrl ?? null,
    countryName: item.countryName ?? existing.countryName ?? null,
    genres: nextGenres,
    releaseYear: item.releaseYear ?? existing.releaseYear ?? null,
    type: item.type ?? existing.type ?? null,
    imdbId: item.imdbId ?? existing.imdbId ?? null,
    tmdbId: item.tmdbId ?? existing.tmdbId ?? null,
    rating: item.rating ?? existing.rating ?? null,
    voteCount: item.voteCount ?? existing.voteCount ?? null,
    episodeCurrent: item.episodeCurrent ?? existing.episodeCurrent ?? null,
    source: item.source ?? existing.source ?? null,
    archiveId:
      item.source === 'archive'
        ? item.slug.replace(/^ia:/i, '')
        : existing.archiveId ?? null,
  });
}

export function indexTitleDetail(detail) {
  if (!detail || !detail.slug) {
    return;
  }
  indexTitleSummary(detail);
  const cleanSlug = String(detail.slug).trim();
  const titleName = typeof detail.title === 'string' ? detail.title.trim() : '';
  const posterUrl = detail.posterUrl || detail.backdropUrl || null;
  const allEpisodes = [
    ...(Array.isArray(detail.episodes) ? detail.episodes : []),
    ...(Array.isArray(detail.seasons)
      ? detail.seasons.flatMap((s) => (Array.isArray(s?.episodes) ? s.episodes : []))
      : []),
  ];

  let updatedSlugIndex = false;
  for (const ep of allEpisodes) {
    const epId = typeof ep?.id === 'string' ? ep.id.trim() : '';
    if (!epId) continue;
    if (recordEpisodeSlugMapping(epId, cleanSlug)) {
      updatedSlugIndex = true;
    }
    const existing = resolveAnyLiveEpisodeById(epId);
    const nextTitleName = titleName || existing?.titleName || '';
    const nextEpTitle =
      typeof ep.title === 'string' && ep.title.trim()
        ? ep.title.trim()
        : existing?.episodeTitle || ep.episodeTitle || '';
    const nextPoster = posterUrl || existing?.posterUrl || ep.posterUrl || null;
    if (existing) {
      if (
        existing.titleName !== nextTitleName ||
        existing.episodeTitle !== nextEpTitle ||
        existing.posterUrl !== nextPoster
      ) {
        aggregatedEpisodeIndex.set(epId, {
          ...existing,
          titleName: nextTitleName,
          episodeTitle: nextEpTitle,
          posterUrl: nextPoster,
        });
      }
    } else if (
      (Array.isArray(ep.sources) && ep.sources.length > 0) ||
      typeof ep.hlsUrl === 'string' ||
      typeof ep.mp4Url === 'string' ||
      typeof ep.manifestUrl === 'string' ||
      typeof ep.resolveLiveStream === 'function'
    ) {
      aggregatedEpisodeIndex.set(epId, {
        ...ep,
        episodeId: ep.episodeId || epId,
        titleId: detail.id || ep.titleId || null,
        titleSlug: cleanSlug,
        titleName: nextTitleName,
        titleType: detail.type || ep.titleType || 'movie',
        episodeSlug: ep.slug || ep.episodeSlug || '',
        episodeTitle: nextEpTitle,
        posterUrl: nextPoster,
      });
    }
  }

  if (updatedSlugIndex) {
    scheduleEpisodeSlugIndexFlush();
  }
}

function indexItems(items) {
  if (!Array.isArray(items)) return;
  for (const item of items) {
    indexTitleSummary(item);
  }
}

export function canonicalTitleSlug(slug) {
  return String(slug || '').replace(/^(?:nc|vs|op):/i, '').trim().toLowerCase();
}

function rawSlugKey(slug) {
  return canonicalTitleSlug(slug);
}

function mergeAndDeduplicateItems(primaryItems, secondaryItems) {
  const seen = new Set();
  const merged = [];

  for (const item of primaryItems) {
    if (!item?.slug) continue;
    const key = rawSlugKey(item.slug);
    if (!seen.has(key)) {
      seen.add(key);
      merged.push(item);
    }
  }

  for (const item of secondaryItems) {
    if (!item?.slug) continue;
    const key = rawSlugKey(item.slug);
    if (!seen.has(key)) {
      seen.add(key);
      merged.push(item);
    }
  }

  return merged;
}

function interleaveAndDeduplicateByRawSlug(buckets) {
  const seen = new Set();
  const merged = [];
  let index = 0;

  while (true) {
    let addedInRound = false;
    for (const bucket of buckets) {
      if (!Array.isArray(bucket) || index >= bucket.length) continue;
      addedInRound = true;
      const item = bucket[index];
      if (!item?.slug) continue;
      const key = rawSlugKey(item.slug);
      if (seen.has(key)) continue;
      seen.add(key);
      merged.push(item);
    }
    if (!addedInRound) {
      break;
    }
    index += 1;
  }

  return merged;
}

function parseModifiedTime(modifiedAt) {
  if (!modifiedAt) return 0;
  const ts = Date.parse(modifiedAt);
  return Number.isFinite(ts) ? ts : 0;
}

function compareUpcomingItems(a, b) {
  const yearDiff = (b?.releaseYear ?? -1) - (a?.releaseYear ?? -1);
  if (yearDiff !== 0) return yearDiff;

  const aHasMonth = a?.releaseMonth !== null && a?.releaseMonth !== undefined ? 1 : 0;
  const bHasMonth = b?.releaseMonth !== null && b?.releaseMonth !== undefined ? 1 : 0;
  if (bHasMonth !== aHasMonth) return bHasMonth - aHasMonth;

  const monthDiff = (b?.releaseMonth ?? -1) - (a?.releaseMonth ?? -1);
  if (monthDiff !== 0) return monthDiff;

  const dateA = typeof a?.releaseDate === 'string' ? a.releaseDate : '';
  const dateB = typeof b?.releaseDate === 'string' ? b.releaseDate : '';
  if (dateB !== dateA) return dateB.localeCompare(dateA);

  return parseModifiedTime(b?.modifiedAt) - parseModifiedTime(a?.modifiedAt);
}

export function buildUpcomingGroups(items) {
  if (!Array.isArray(items) || items.length === 0) {
    return {
      groups: [],
      availableYears: [],
      availableMonths: [],
    };
  }

  const sorted = [...items].sort(compareUpcomingItems);
  const buckets = new Map();
  const yearsSet = new Set();

  for (const item of sorted) {
    if (!item || typeof item !== 'object') {
      continue;
    }
    const year = Number.isInteger(item.releaseYear) ? item.releaseYear : null;
    const month = Number.isInteger(item.releaseMonth) ? item.releaseMonth : null;

    let key;
    let label;
    if (year !== null && month !== null) {
      const mm = String(month).padStart(2, '0');
      key = `${year}-${mm}`;
      label = `Tháng ${mm}/${year}`;
    } else if (year !== null) {
      key = `${year}-00`;
      label = `Năm ${year} · Chưa rõ tháng`;
    } else {
      key = 'unknown';
      label = 'Đang cập nhật lịch chiếu';
    }

    if (year !== null) {
      yearsSet.add(year);
    }

    if (!buckets.has(key)) {
      buckets.set(key, {
        key,
        year,
        month: year !== null ? month : null,
        label,
        items: [],
      });
    }
    buckets.get(key).items.push(item);
  }

  const groups = Array.from(buckets.values()).map((group) => ({
    key: group.key,
    year: group.year,
    month: group.month,
    label: group.label,
    count: group.items.length,
    items: group.items,
  }));

  const availableYears = Array.from(yearsSet).sort((a, b) => b - a);
  const availableMonths = groups
    .filter((g) => g.year !== null)
    .map(({ key, year, month, label, count }) => ({
      key,
      year,
      month,
      label,
      count,
    }));

  return {
    groups,
    availableYears,
    availableMonths,
  };
}

function sortByModifiedDesc(items) {
  return [...items].sort((a, b) => parseModifiedTime(b.modifiedAt) - parseModifiedTime(a.modifiedAt));
}

export function enrichItemsWithDatasetRatings(items) {
  if (!Array.isArray(items)) {
    return [];
  }

  return items.map((item) => {
    if (!item || typeof item !== 'object') {
      return item;
    }

    const hasExistingRating =
      typeof item.rating === 'number' && Number.isFinite(item.rating) && item.rating > 0;
    const hasExistingVotes =
      typeof item.voteCount === 'number' && Number.isFinite(item.voteCount) && item.voteCount > 0;

    if (hasExistingRating && hasExistingVotes) {
      return { ...item };
    }

    const imdbEntry = item.imdbId ? lookupImdbRating(item.imdbId) : null;
    const mlEntry =
      item.imdbId || item.tmdbId
        ? lookupMovieLensRating({ imdbId: item.imdbId, tmdbId: item.tmdbId })
        : null;

    let rating = hasExistingRating ? item.rating : null;
    if (rating === null) {
      if (imdbEntry && imdbEntry.rating > 0) {
        rating = imdbEntry.rating;
      } else if (mlEntry && mlEntry.rating > 0) {
        rating = Number((mlEntry.rating * 2).toFixed(1));
      }
    }

    const voteCandidates = [
      hasExistingVotes ? item.voteCount : null,
      imdbEntry && typeof imdbEntry.votes === 'number' && imdbEntry.votes > 0 ? imdbEntry.votes : null,
      mlEntry && typeof mlEntry.votes === 'number' && mlEntry.votes > 0 ? mlEntry.votes : null,
    ].filter((v) => v !== null);

    const voteCount =
      voteCandidates.length > 0 ? Math.max(...voteCandidates) : (item.voteCount ?? null);

    return {
      ...item,
      rating,
      voteCount,
    };
  });
}

function computeBayesianScore(item) {
  const hasRating =
    typeof item?.rating === 'number' && Number.isFinite(item.rating) && item.rating > 0;
  if (!hasRating) {
    return -1;
  }

  const rawVotes =
    typeof item.voteCount === 'number' && Number.isFinite(item.voteCount) && item.voteCount > 0
      ? item.voteCount
      : 0;
  const effectiveVotes = rawVotes > 0 ? rawVotes : 1;

  return (
    (effectiveVotes * item.rating + BAYESIAN_MIN_VOTES * BAYESIAN_PRIOR_MEAN) /
    (effectiveVotes + BAYESIAN_MIN_VOTES)
  );
}

function scoreTitleRelevance(item, normalizedVariants, rawLowerVariants) {
  const titleRaw = String(item?.title || '').toLowerCase();
  const origRaw = String(item?.originalTitle || '').toLowerCase();
  const normTitle = normalizeSearchText(item?.title);
  const normOrig = normalizeSearchText(item?.originalTitle);
  let best = 0;

  for (let i = 0; i < normalizedVariants.length; i += 1) {
    const normQ = normalizedVariants[i];
    const rawQ = rawLowerVariants[i];

    if (normQ && normTitle) {
      if (normTitle === normQ) {
        best = Math.max(best, 100);
      } else if (normTitle.startsWith(normQ)) {
        best = Math.max(best, 70);
      } else if (normTitle.includes(normQ)) {
        best = Math.max(best, 45);
      } else {
        const tokens = normQ.split(' ').filter((t) => t.length >= 2);
        if (tokens.length > 0) {
          let hits = 0;
          for (const tok of tokens) {
            if (normTitle.includes(tok)) {
              hits += 1;
            }
          }
          if (hits === tokens.length && tokens.length >= 2) {
            best = Math.max(best, 25);
          } else if (hits > 0) {
            best = Math.max(best, Math.round((15 * hits) / tokens.length));
          }
        }
      }
    }

    if (normQ && normOrig) {
      if (normOrig === normQ) {
        best = Math.max(best, 60);
      } else if (normOrig.startsWith(normQ)) {
        best = Math.max(best, 45);
      } else if (normOrig.includes(normQ)) {
        best = Math.max(best, 30);
      }
    }

    if (rawQ) {
      if (titleRaw === rawQ) {
        best = Math.max(best, 100);
      } else if (titleRaw.includes(rawQ)) {
        best = Math.max(best, 45);
      }
      if (origRaw === rawQ) {
        best = Math.max(best, 60);
      } else if (origRaw.includes(rawQ)) {
        best = Math.max(best, 30);
      }
    }
  }

  return best;
}

function applySearchSort(items, { sort, hasQuery, queryVariants = [] }) {
  if (sort === 'rating') {
    const enriched = enrichItemsWithDatasetRatings(items);
    return enriched.sort((a, b) => {
      const ratingDiff = (b.rating ?? 0) - (a.rating ?? 0);
      if (ratingDiff !== 0) return ratingDiff;
      return (b.voteCount ?? 0) - (a.voteCount ?? 0);
    });
  }

  if (sort === 'year') {
    return [...items].sort((a, b) => {
      const yearDiff = (b.releaseYear ?? 0) - (a.releaseYear ?? 0);
      if (yearDiff !== 0) return yearDiff;
      return parseModifiedTime(b.modifiedAt) - parseModifiedTime(a.modifiedAt);
    });
  }

  if (!hasQuery) {
    return sortByModifiedDesc(items);
  }

  const normalizedVariants = [];
  const rawLowerVariants = [];
  for (const variant of Array.isArray(queryVariants) ? queryVariants : []) {
    const clean = typeof variant === 'string' ? variant.trim() : '';
    if (!clean) continue;
    normalizedVariants.push(normalizeSearchText(clean));
    rawLowerVariants.push(clean.toLowerCase());
  }

  if (normalizedVariants.length === 0) {
    return [...items];
  }

  return items
    .map((item, idx) => ({
      item,
      idx,
      score: scoreTitleRelevance(item, normalizedVariants, rawLowerVariants),
    }))
    .sort((a, b) => {
      if (b.score !== a.score) return b.score - a.score;
      return a.idx - b.idx;
    })
    .map((entry) => entry.item);
}

export function hasEpisodeProgressed(knownRaw, latestRaw) {
  const latest = typeof latestRaw === 'string' ? latestRaw.trim() : '';
  const known = typeof knownRaw === 'string' ? knownRaw.trim() : '';
  if (!latest || !known) {
    return false;
  }

  const latestLower = latest.toLowerCase();
  const knownLower = known.toLowerCase();
  if (latestLower === knownLower) {
    return false;
  }

  const latestMatch = latestLower.match(/(\d+)/);
  const knownMatch = knownLower.match(/(\d+)/);
  if (latestMatch && knownMatch) {
    return Number.parseInt(latestMatch[1], 10) > Number.parseInt(knownMatch[1], 10);
  }
  if (latestMatch && !knownMatch) {
    return true;
  }
  if (
    /trailer|sắp chiếu|sap chieu/i.test(knownLower) &&
    !/trailer|sắp chiếu|sap chieu/i.test(latestLower)
  ) {
    return true;
  }
  return false;
}

async function mapWithConcurrency(items, concurrency, mapper) {
  const results = new Array(items.length);
  let nextIndex = 0;
  const workerCount = Math.min(concurrency, items.length);

  await Promise.all(
    Array.from({ length: workerCount }, async () => {
      while (nextIndex < items.length) {
        const currentIndex = nextIndex;
        nextIndex += 1;
        results[currentIndex] = await mapper(items[currentIndex], currentIndex);
      }
    })
  );

  return results;
}

const FEATURED_SOURCE_KEYS = new Set([
  'phimapi',
  'nguonc',
  'vsmov',
  'k20_anime',
  'suoni',
  'zuid',
  'rycj',
  'modu',
  'changzhang',
  'bilibili',
  'yt_muse_vn',
  'yt_vtv_giaitri',
  'dailymotion',
  'peertube',
  'archive',
  'ai',
  'odysee',
  'vimeo',
]);

function inferPeerTubeLang(host) {
  const clean = String(host || '').toLowerCase();
  if (/peervideo\.ru|santic-zombie\.ru|22x22\.ru/.test(clean)) return 'ru';
  if (/slat\.org/.test(clean)) return 'zh';
  if (/\.fr$|tedomum|domainepublic|indymotion|futuretic|cemea/.test(clean)) return 'fr';
  if (/kh-berlin|tchncs/.test(clean)) return 'de';
  if (/kinowolnosc/.test(clean)) return 'pl';
  if (/peertube\.uno/.test(clean)) return 'it';
  return 'en';
}

function inferArchiveLang(item) {
  switch (item?.countryCode) {
    case 'nga':
      return 'ru';
    case 'nhat-ban':
      return 'ja';
    case 'han-quoc':
      return 'ko';
    case 'thai-lan':
      return 'th';
    case 'duc':
      return 'de';
    case 'phap':
      return 'fr';
    case 'ha-lan':
      return 'nl';
    case 'hong-kong':
      return 'zh';
    default:
      return 'en';
  }
}

function inferDailymotionLang(item) {
  const label = String(item?.label || '');
  if (
    item?.countryCode === 'viet-nam' ||
    /vietsub|lồng tiếng|thuyết minh|việt|vtv|thvl|uslt/i.test(label)
  ) {
    return 'vi';
  }
  if (
    item?.countryCode === 'trung-quoc' ||
    item?.countryCode === 'hong-kong' ||
    item?.countryCode === 'dai-loan'
  ) {
    return 'zh';
  }
  if (item?.countryCode === 'nhat-ban') return 'ja';
  if (item?.countryCode === 'han-quoc') return 'ko';
  if (item?.countryCode === 'thai-lan') return 'th';
  return 'en';
}

function inferYouTubeLang(item) {
  const langLower = String(item?.lang || '').toLowerCase();
  if (
    item?.countryCode === 'viet-nam' ||
    langLower.includes('việt') ||
    langLower === 'vietsub' ||
    langLower === 'lồng tiếng'
  ) {
    return 'vi';
  }
  if (item?.countryCode === 'han-quoc') return 'ko';
  if (item?.countryCode === 'nhat-ban') return 'ja';
  if (item?.countryCode === 'nga') return 'ru';
  if (item?.countryCode === 'phap') return 'fr';
  return 'en';
}

function buildSourceMetaByKey() {
  const map = new Map();
  const register = (key, meta) => {
    map.set(key, {
      ...meta,
      isFeatured: FEATURED_SOURCE_KEYS.has(key),
    });
  };

  register('phimapi', {
    family: 'vi-cinema',
    familyLabel: 'Phim Việt & Quốc Tế',
    contentLanguage: 'vi',
    playbackMode: 'native',
    posterAspect: 'portrait',
    parentSource: null,
  });
  register('nguonc', {
    family: 'vi-cinema',
    familyLabel: 'Phim Việt & Quốc Tế',
    contentLanguage: 'vi',
    playbackMode: 'hybrid',
    posterAspect: 'portrait',
    parentSource: null,
  });
  register('vsmov', {
    family: 'vi-cinema',
    familyLabel: 'Phim Việt & Quốc Tế',
    contentLanguage: 'vi',
    playbackMode: 'hybrid',
    posterAspect: 'portrait',
    parentSource: null,
  });
  register('ophim', {
    family: 'vi-cinema',
    familyLabel: 'Phim Việt & Quốc Tế',
    contentLanguage: 'vi',
    playbackMode: 'native',
    posterAspect: 'portrait',
    parentSource: null,
  });

  for (const key of MACCMS_PROVIDER_KEYS) {
    register(key, {
      family: 'maccms',
      familyLabel: 'Kho Phim Châu Á & 4K',
      contentLanguage: 'zh',
      playbackMode: 'hybrid',
      posterAspect: 'portrait',
      parentSource: null,
    });
  }

  register('archive', {
    family: 'archive',
    familyLabel: 'Kho Kinh Điển (Archive)',
    contentLanguage: 'en',
    playbackMode: 'native',
    posterAspect: 'landscape',
    parentSource: null,
  });
  for (const item of ARCHIVE_COLLECTION_SOURCES) {
    register(item.key, {
      family: 'archive',
      familyLabel: 'Kho Kinh Điển (Archive)',
      contentLanguage: inferArchiveLang(item),
      playbackMode: 'native',
      posterAspect: 'landscape',
      parentSource: 'archive',
    });
  }

  register('peertube', {
    family: 'peertube',
    familyLabel: 'PeerTube Độc Lập',
    contentLanguage: 'en',
    playbackMode: 'hybrid',
    posterAspect: 'landscape',
    parentSource: null,
  });
  for (const item of PEERTUBE_INSTANCE_SOURCES) {
    register(item.key, {
      family: 'peertube',
      familyLabel: 'PeerTube Độc Lập',
      contentLanguage: inferPeerTubeLang(item.host),
      playbackMode: 'hybrid',
      posterAspect: 'landscape',
      parentSource: 'peertube',
    });
  }

  register('dailymotion', {
    family: 'dailymotion',
    familyLabel: 'Dailymotion',
    contentLanguage: 'vi',
    playbackMode: 'embed',
    posterAspect: 'landscape',
    parentSource: null,
  });
  for (const item of DAILYMOTION_CHANNEL_SOURCES) {
    register(item.key, {
      family: 'dailymotion',
      familyLabel: 'Dailymotion',
      contentLanguage: inferDailymotionLang(item),
      playbackMode: 'embed',
      posterAspect: 'landscape',
      parentSource: 'dailymotion',
    });
  }

  register('ai', {
    family: 'ai-cinema',
    familyLabel: 'Phim AI Tuyển Chọn',
    contentLanguage: 'multi',
    playbackMode: 'hybrid',
    posterAspect: 'landscape',
    parentSource: null,
  });

  for (const item of ODYSEE_SOURCES) {
    register(item.key, {
      family: 'odysee',
      familyLabel: 'Odysee',
      contentLanguage: 'en',
      playbackMode: 'hybrid',
      posterAspect: 'landscape',
      parentSource: item.key === 'odysee' ? null : 'odysee',
    });
  }

  for (const item of VIMEO_SOURCES) {
    register(item.key, {
      family: 'vimeo',
      familyLabel: 'Vimeo Tuyển Chọn',
      contentLanguage: 'en',
      playbackMode: 'embed',
      posterAspect: 'landscape',
      parentSource: item.key === 'vimeo' ? null : 'vimeo',
    });
  }

  for (const item of NASA_SOURCES) {
    register(item.key, {
      family: 'nasa',
      familyLabel: 'NASA & Vũ Trụ',
      contentLanguage: 'en',
      playbackMode: 'native',
      posterAspect: 'landscape',
      parentSource: item.key === 'nasa' ? null : 'nasa',
    });
  }

  for (const item of WIKIMEDIA_SOURCES) {
    register(item.key, {
      family: 'wikimedia',
      familyLabel: 'Wikimedia Kinh Điển',
      contentLanguage: 'en',
      playbackMode: 'native',
      posterAspect: 'landscape',
      parentSource: item.key === 'wikimedia' ? null : 'wikimedia',
    });
  }

  for (const item of ACFUN_SOURCES) {
    register(item.key, {
      family: 'acfun',
      familyLabel: 'AcFun',
      contentLanguage: 'zh',
      playbackMode: 'native',
      posterAspect: 'landscape',
      parentSource: item.key === 'acfun' ? null : 'acfun',
    });
  }

  for (const item of BILIBILI_SOURCES) {
    register(item.key, {
      family: 'bilibili',
      familyLabel: 'Bilibili & Hoa Ngữ',
      contentLanguage: item.countryCode === 'nhat-ban' ? 'ja' : 'zh',
      playbackMode: 'hybrid',
      posterAspect: item.mode === 'ugc' ? 'landscape' : 'portrait',
      parentSource: item.key === 'bilibili' ? null : 'bilibili',
    });
  }

  for (const item of K20_SOURCES) {
    register(item.key, {
      family: 'anime-vi',
      familyLabel: 'Anime Vietsub',
      contentLanguage: 'vi',
      playbackMode: 'native',
      posterAspect: 'portrait',
      parentSource: item.key === 'k20_anime' ? null : 'k20_anime',
    });
  }

  register('youtube', {
    family: 'youtube',
    familyLabel: 'YouTube Chính Thức',
    contentLanguage: 'multi',
    playbackMode: 'embed',
    posterAspect: 'landscape',
    parentSource: null,
  });
  for (const item of YOUTUBE_SOURCES) {
    register(item.key, {
      family: 'youtube',
      familyLabel: 'YouTube Chính Thức',
      contentLanguage: inferYouTubeLang(item),
      playbackMode: 'embed',
      posterAspect: 'landscape',
      parentSource: 'youtube',
    });
  }

  return map;
}

const SOURCE_META_BY_KEY = buildSourceMetaByKey();

function withSourceMeta(entry) {
  const meta = SOURCE_META_BY_KEY.get(entry.key) || {
    family: 'other',
    familyLabel: 'Nguồn Khác',
    contentLanguage: 'multi',
    playbackMode: 'native',
    posterAspect: 'portrait',
    isFeatured: false,
    parentSource: null,
  };
  return {
    ...entry,
    family: meta.family,
    familyLabel: meta.familyLabel,
    contentLanguage: meta.contentLanguage,
    playbackMode: meta.playbackMode,
    posterAspect: meta.posterAspect,
    isFeatured: meta.isFeatured,
    parentSource: meta.parentSource,
  };
}

export function matchesSourceFilter(itemSource, cleanSource) {
  const requested = typeof cleanSource === 'string' ? cleanSource.trim().toLowerCase() : 'all';
  if (!requested || requested === 'all') {
    return true;
  }
  const actual = typeof itemSource === 'string' ? itemSource.trim().toLowerCase() : '';
  if (!actual) {
    return false;
  }
  if (actual === requested) {
    return true;
  }
  const meta = SOURCE_META_BY_KEY.get(actual);
  if (!meta) {
    return false;
  }
  return meta.parentSource === requested || meta.family === requested;
}

export function matchesCategoryFilter(item, cleanCategory) {
  if (!item || typeof item !== 'object') {
    return false;
  }
  const cat = typeof cleanCategory === 'string' ? cleanCategory.trim().toLowerCase() : 'latest';
  switch (cat) {
    case '':
    case 'latest':
    case 'top-rated':
      return true;
    case 'movies':
      return item.type === 'movie';
    case 'series':
      return item.type === 'series';
    case 'animation':
      return matchesCanonicalGenre(item.genres, 'hoat-hinh');
    case 'tv-shows':
      return (
        matchesCanonicalGenre(item.genres, 'tv-shows') ||
        matchesCanonicalGenre(item.genres, 'truyen-hinh-thuc-te')
      );
    case 'vietnam':
      return Boolean(item.countryCode) && countryMatchesFilter(item.countryCode, 'viet-nam');
    case 'international':
      return !item.countryCode || !countryMatchesFilter(item.countryCode, 'viet-nam');
    case 'theaters':
      return Boolean(item.isTheatrical);
    case 'upcoming':
      return Boolean(item.isUpcoming || item.status === 'upcoming');
    case 'archive': {
      const slug = String(item.slug || '').toLowerCase();
      return (
        item.source === 'archive' ||
        isArchiveCollectionSource(item.source) ||
        slug.startsWith('ia:')
      );
    }
    case 'ai':
      return (
        item.source === 'ai' ||
        String(item.slug || '').startsWith('ai:') ||
        matchesCanonicalGenre(item.genres, 'phim-ai')
      );
    case 'ultra-hd':
      return (
        /\b(?:4k|uhd|2k)\b/i.test(String(item.quality || '')) ||
        ['vsmov', 'suoni', 'zuid', 'niuniu', 'sdzy', 'yzzy'].includes(item.source)
      );
    case 'china':
      return (
        (Boolean(item.countryCode) && countryMatchesFilter(item.countryCode, 'trung-quoc')) ||
        isBilibiliSource(item.source) ||
        ['changzhang', 'hongniu', 'lzi', 'ikun'].includes(item.source)
      );
    case 'asia':
      return (
        (Boolean(item.countryCode) &&
          ['trung-quoc', 'han-quoc', 'nhat-ban', 'thai-lan', 'dai-loan', 'hong-kong', 'an-do'].some(
            (c) => countryMatchesFilter(item.countryCode, c)
          )) ||
        ['ffzy', 'wujin', 'rycj', 'bfzy', 'dytt'].includes(item.source)
      );
    case 'indie':
      return (
        ['peertube', 'dailymotion', 'youtube'].includes(item.source) ||
        isPeerTubeInstanceSource(item.source) ||
        isDailymotionChannelSource(item.source) ||
        isYouTubeSource(item.source) ||
        isOdyseeSource(item.source) ||
        isVimeoSource(item.source)
      );
    default:
      return true;
  }
}

export function getCatalogSourcesStatus() {
  const rawSources = [
    {
      key: 'phimapi',
      label: 'KKPhim',
      available: Boolean(env.phimApiBaseUrl),
      titleCount: null,
    },
    {
      key: 'nguonc',
      label: 'Nguồn C',
      available: Boolean(env.nguoncBaseUrl),
      titleCount: null,
    },
    {
      key: 'vsmov',
      label: 'Phim4K',
      available: Boolean(env.vsmovBaseUrl),
      titleCount: null,
    },
    {
      key: 'suoni',
      label: 'SuoNi 4K',
      available: Boolean(env.suoniBaseUrl),
      titleCount: null,
    },
    {
      key: 'zuid',
      label: 'ZuiDa 4K',
      available: Boolean(env.zuidBaseUrl),
      titleCount: null,
    },
    {
      key: 'sdzy',
      label: 'ShanDian 4K',
      available: Boolean(env.sdzyBaseUrl),
      titleCount: null,
    },
    {
      key: 'niuniu',
      label: 'NiuNiu 4K',
      available: Boolean(env.niuniuBaseUrl),
      titleCount: null,
    },
    {
      key: 'wujin',
      label: 'WuJin Netflix',
      available: Boolean(env.wujinBaseUrl),
      titleCount: null,
    },
    {
      key: 'rycj',
      label: 'RuYi Cinema',
      available: Boolean(env.rycjBaseUrl),
      titleCount: null,
    },
    {
      key: 'bfzy',
      label: 'BaoFeng',
      available: Boolean(env.bfzyBaseUrl),
      titleCount: null,
    },
    {
      key: 'lzi',
      label: 'LiangZi',
      available: Boolean(env.lziBaseUrl),
      titleCount: null,
    },
    {
      key: 'dytt',
      label: 'DYTT Cinema',
      available: Boolean(env.dyttBaseUrl),
      titleCount: null,
    },
    {
      key: 'modu',
      label: 'MoDu Anime',
      available: Boolean(env.moduBaseUrl),
      titleCount: null,
    },
    {
      key: 'yzzy',
      label: 'YouZhi HD',
      available: Boolean(env.yzzyBaseUrl),
      titleCount: null,
    },
    {
      key: 'hongniu',
      label: 'HongNiu HD',
      available: Boolean(env.hongniuBaseUrl),
      titleCount: null,
    },
    {
      key: 'ffzy',
      label: 'FeiFan',
      available: Boolean(env.ffzyBaseUrl),
      titleCount: null,
    },
    {
      key: 'ikun',
      label: 'iKun',
      available: Boolean(env.ikunBaseUrl),
      titleCount: null,
    },
    {
      key: 'archive',
      label: 'Kinh điển quốc tế',
      available: Boolean(env.archiveBaseUrl),
      titleCount: null,
    },
    {
      key: 'peertube',
      label: 'PeerTube',
      available: Boolean(env.peerTubeSearchBaseUrl),
      titleCount: null,
    },
    {
      key: 'dailymotion',
      label: 'Dailymotion',
      available: Boolean(env.dailymotionApiBaseUrl),
      titleCount: null,
    },
    {
      key: 'ai',
      label: 'Phim AI',
      available: hasAnyAiSourceConfigured(),
      titleCount: null,
    },
  ];

  const coreKeys = new Set(rawSources.map((s) => s.key));
  for (const meta of MACCMS_PROVIDERS_META) {
    if (coreKeys.has(meta.key)) continue;
    rawSources.push({
      key: meta.key,
      label: meta.label,
      available: Boolean(env[meta.envKey]),
      titleCount: null,
    });
  }

  const appendSources = (list, available) => {
    for (const item of list) {
      rawSources.push({
        key: item.key,
        label: item.label,
        available,
        titleCount: null,
      });
    }
  };

  appendSources(PEERTUBE_INSTANCE_SOURCES, Boolean(env.peerTubeSearchBaseUrl));
  appendSources(ARCHIVE_COLLECTION_SOURCES, Boolean(env.archiveBaseUrl));
  appendSources(DAILYMOTION_CHANNEL_SOURCES, Boolean(env.dailymotionApiBaseUrl));
  appendSources(ODYSEE_SOURCES, Boolean(env.odyseeApiBaseUrl));
  appendSources(VIMEO_SOURCES, Boolean(env.vimeoApiBaseUrl));
  appendSources(NASA_SOURCES, Boolean(env.nasaApiBaseUrl));
  appendSources(WIKIMEDIA_SOURCES, Boolean(env.wikimediaApiBaseUrl));
  appendSources(ACFUN_SOURCES, Boolean(env.acfunBaseUrl));
  appendSources(BILIBILI_SOURCES, Boolean(env.bilibiliApiBaseUrl));
  appendSources(K20_SOURCES, Boolean(env.k20AnimeBaseUrl));
  appendSources(YOUTUBE_SOURCES, Boolean(env.youtubeFeedBaseUrl));

  if (env.ophimBaseUrl) {
    rawSources.push({
      key: 'ophim',
      label: 'OPhim',
      available: true,
      titleCount: null,
    });
  }

  return rawSources.map(withSourceMeta);
}

const UPCOMING_CACHE_TTL_MS = 10 * 60 * 1000;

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
  const settled = await Promise.allSettled([
    env.phimApiBaseUrl
      ? searchLiveTitles({ country: 'viet-nam', page: safePage, limit: safeLimit })
      : Promise.resolve({ items: [], total: 0 }),
    env.nguoncBaseUrl
      ? searchNguonCTitles({ country: 'viet-nam', page: safePage, limit: safeLimit, prefixSlug: true })
      : Promise.resolve({ items: [], total: 0 }),
    env.vsmovBaseUrl
      ? getVsmovByCountry({ country: 'viet-nam', page: safePage, limit: safeLimit, prefixSlug: true })
      : Promise.resolve({ items: [], total: 0 }),
  ]);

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
  const settled = await Promise.allSettled([
    env.phimApiBaseUrl
      ? searchLiveTitles({ country: 'au-my', page: safePage, limit: 12 })
      : Promise.resolve({ items: [], total: 0 }),
    env.phimApiBaseUrl
      ? searchLiveTitles({ country: 'han-quoc', page: safePage, limit: 8 })
      : Promise.resolve({ items: [], total: 0 }),
    env.nguoncBaseUrl
      ? searchNguonCTitles({ country: 'au-my', page: safePage, limit: 10, prefixSlug: true })
      : Promise.resolve({ items: [], total: 0 }),
    env.vsmovBaseUrl
      ? getVsmovByCountry({ country: 'au-my', page: safePage, limit: 10, prefixSlug: true })
      : Promise.resolve({ items: [], total: 0 }),
    env.suoniBaseUrl
      ? getMacCmsLatest({ providerKey: 'suoni', category: 'international', page: safePage, limit: 8 })
      : Promise.resolve({ items: [], total: 0 }),
    env.zuidBaseUrl
      ? getMacCmsLatest({ providerKey: 'zuid', category: 'international', page: safePage, limit: 8 })
      : Promise.resolve({ items: [], total: 0 }),
    env.rycjBaseUrl
      ? getMacCmsLatest({ providerKey: 'rycj', category: 'international', page: safePage, limit: 8 })
      : Promise.resolve({ items: [], total: 0 }),
    env.wujinBaseUrl
      ? getMacCmsLatest({ providerKey: 'wujin', category: 'international', page: safePage, limit: 6 })
      : Promise.resolve({ items: [], total: 0 }),
    env.niuniuBaseUrl
      ? getMacCmsLatest({ providerKey: 'niuniu', category: 'international', page: safePage, limit: 6 })
      : Promise.resolve({ items: [], total: 0 }),
    env.bfzyBaseUrl
      ? getMacCmsLatest({ providerKey: 'bfzy', category: 'international', page: safePage, limit: 6 })
      : Promise.resolve({ items: [], total: 0 }),
    env.lziBaseUrl
      ? getMacCmsLatest({ providerKey: 'lzi', category: 'international', page: safePage, limit: 6 })
      : Promise.resolve({ items: [], total: 0 }),
    env.archiveBaseUrl
      ? getArchiveFeatureFilms({ page: safePage, limit: 6 })
      : Promise.resolve({ items: [], total: 0 }),
  ]);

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
  const settled = await Promise.allSettled([
    env.phimApiBaseUrl
      ? getLivePhimApiCategory({ category: 'theaters', page: safePage, limit: 16 })
      : Promise.resolve({ items: [], total: 0 }),
    env.suoniBaseUrl
      ? getMacCmsLatest({ providerKey: 'suoni', category: 'theaters', page: safePage, limit: 8 })
      : Promise.resolve({ items: [], total: 0 }),
    env.zuidBaseUrl
      ? getMacCmsLatest({ providerKey: 'zuid', category: 'theaters', page: safePage, limit: 8 })
      : Promise.resolve({ items: [], total: 0 }),
    env.rycjBaseUrl
      ? getMacCmsLatest({ providerKey: 'rycj', category: 'theaters', page: safePage, limit: 8 })
      : Promise.resolve({ items: [], total: 0 }),
    env.niuniuBaseUrl
      ? getMacCmsLatest({ providerKey: 'niuniu', category: 'theaters', page: safePage, limit: 6 })
      : Promise.resolve({ items: [], total: 0 }),
    env.bfzyBaseUrl
      ? getMacCmsLatest({ providerKey: 'bfzy', category: 'theaters', page: safePage, limit: 6 })
      : Promise.resolve({ items: [], total: 0 }),
    env.lziBaseUrl
      ? getMacCmsLatest({ providerKey: 'lzi', category: 'theaters', page: safePage, limit: 6 })
      : Promise.resolve({ items: [], total: 0 }),
    env.dyttBaseUrl
      ? getMacCmsLatest({ providerKey: 'dytt', category: 'theaters', page: safePage, limit: 6 })
      : Promise.resolve({ items: [], total: 0 }),
    env.vsmovBaseUrl
      ? getVsmovLatest({ category: 'movies', page: safePage, limit: 8, prefixSlug: true })
      : Promise.resolve({ items: [], total: 0 }),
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
    getLivePhimApiCategory({ category: 'latest', page: 1, limit: 24 }),
    getNguonCLatest({ category: 'phim-moi-cap-nhat', page: 1, limit: 20, prefixSlug: true }),
    env.vsmovBaseUrl
      ? getVsmovLatest({ category: 'latest', page: 1, limit: 16, prefixSlug: true })
      : Promise.resolve({ items: [] }),
    getLivePhimApiCategory({ category: 'upcoming', page: 1, limit: 24 }),
    fetchTheatersCatalog({ page: 1, limit: 20 }),
    fetchVietnameseCatalog({ page: 1, limit: 16 }),
    fetchInternationalCatalog({ page: 1, limit: 16 }),
    getLivePhimApiCategory({ category: 'movies', page: 1, limit: 12 }),
    getLivePhimApiCategory({ category: 'series', page: 1, limit: 12 }),
    getLivePhimApiCategory({ category: 'animation', page: 1, limit: 12 }),
    getLivePhimApiCategory({ category: 'tv-shows', page: 1, limit: 12 }),
    env.suoniBaseUrl
      ? getMacCmsLatest({ providerKey: 'suoni', page: 1, limit: 12 })
      : Promise.resolve({ items: [] }),
    env.zuidBaseUrl
      ? getMacCmsLatest({ providerKey: 'zuid', page: 1, limit: 12 })
      : Promise.resolve({ items: [] }),
    env.niuniuBaseUrl
      ? getMacCmsLatest({ providerKey: 'niuniu', page: 1, limit: 12 })
      : Promise.resolve({ items: [] }),
    env.wujinBaseUrl
      ? getMacCmsLatest({ providerKey: 'wujin', page: 1, limit: 12 })
      : Promise.resolve({ items: [] }),
    env.rycjBaseUrl
      ? getMacCmsLatest({ providerKey: 'rycj', page: 1, limit: 12 })
      : Promise.resolve({ items: [] }),
    env.sdzyBaseUrl
      ? getMacCmsLatest({ providerKey: 'sdzy', page: 1, limit: 12 })
      : Promise.resolve({ items: [] }),
    env.bfzyBaseUrl
      ? getMacCmsLatest({ providerKey: 'bfzy', page: 1, limit: 12 })
      : Promise.resolve({ items: [] }),
    env.lziBaseUrl
      ? getMacCmsLatest({ providerKey: 'lzi', page: 1, limit: 12 })
      : Promise.resolve({ items: [] }),
    env.dyttBaseUrl
      ? getMacCmsLatest({ providerKey: 'dytt', page: 1, limit: 12 })
      : Promise.resolve({ items: [] }),
    env.moduBaseUrl
      ? getMacCmsLatest({ providerKey: 'modu', page: 1, limit: 12 })
      : Promise.resolve({ items: [] }),
    env.yzzyBaseUrl
      ? getMacCmsLatest({ providerKey: 'yzzy', page: 1, limit: 12 })
      : Promise.resolve({ items: [] }),
    env.hongniuBaseUrl
      ? getMacCmsLatest({ providerKey: 'hongniu', page: 1, limit: 12 })
      : Promise.resolve({ items: [] }),
    getArchiveFeatureFilms({ page: 1, limit: 12 }),
    getPeerTubeFilms({ page: 1, limit: 12 }),
    getDailymotionFilms({ page: 1, limit: 12 }),
    getAiFilms({ page: 1, limit: 16 }),
    env.ffzyBaseUrl
      ? getMacCmsLatest({ providerKey: 'ffzy', page: 1, limit: 12 })
      : Promise.resolve({ items: [] }),
    env.ikunBaseUrl
      ? getMacCmsLatest({ providerKey: 'ikun', page: 1, limit: 12 })
      : Promise.resolve({ items: [] }),
    env.bilibiliApiBaseUrl
      ? getBilibiliFilms({ sourceKey: 'bilibili', page: 1, limit: 12 })
      : Promise.resolve({ items: [] }),
    env.changzhangBaseUrl
      ? getMacCmsLatest({ providerKey: 'changzhang', category: 'china', page: 1, limit: 12 })
      : Promise.resolve({ items: [] }),
    env.k20AnimeBaseUrl
      ? getK20Films({ sourceKey: 'k20_anime', page: 1, limit: 12 })
      : Promise.resolve({ items: [] }),
    env.youtubeFeedBaseUrl
      ? getYouTubeFilms({ sourceKey: 'yt_muse_vn', page: 1, limit: 12 })
      : Promise.resolve({ items: [] }),
    getLiveTaxonomies(),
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
    interleaveAndDeduplicateByRawSlug([
      localizedVsmov,
      localizedSuoni,
      localizedZuid,
      localizedNiuniu,
      localizedSdzy,
      localizedYzzy,
    ]).slice(0, 24),
    'portrait'
  );
  pushRail(
    'china',
    'Phim Trung Quốc tuyển chọn',
    interleaveAndDeduplicateByRawSlug([
      localizedBilibili,
      localizedChangzhang,
      localizedHongniu,
      localizedLzi,
      localizedIkun,
    ]).slice(0, 24),
    'portrait'
  );
  pushRail(
    'asia',
    'Điện ảnh Châu Á',
    interleaveAndDeduplicateByRawSlug([
      localizedFfzy,
      localizedWujin,
      localizedRycj,
      localizedBfzy,
      localizedDytt,
    ]).slice(0, 24),
    'portrait'
  );
  pushRail(
    'animation',
    'Hoạt hình & Anime',
    interleaveAndDeduplicateByRawSlug([
      localizedAnimation,
      localizedK20Anime,
      localizedModu,
    ]).slice(0, 24),
    'portrait'
  );
  pushRail('tv-shows', 'TV Shows', localizedTvShows, 'portrait');
  pushRail('ai', 'Phim AI chọn lọc', localizedAi, 'landscape');
  pushRail(
    'indie',
    'Phim độc lập & Phim ngắn',
    interleaveAndDeduplicateByRawSlug([
      localizedPeerTube,
      localizedDailymotion,
      localizedYtMuse,
    ]).slice(0, 24),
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
    const poolTasks = [];
    if (env.vsmovBaseUrl) {
      poolTasks.push(
        getVsmovLatest({ category: 'latest', page: safePage, limit: Math.min(safeLimit, 12), prefixSlug: true })
      );
    }
    for (const [envKey, providerKey] of [
      ['suoniBaseUrl', 'suoni'],
      ['zuidBaseUrl', 'zuid'],
      ['niuniuBaseUrl', 'niuniu'],
      ['sdzyBaseUrl', 'sdzy'],
      ['yzzyBaseUrl', 'yzzy'],
    ]) {
      if (env[envKey]) {
        poolTasks.push(getMacCmsLatest({ providerKey, page: safePage, limit: Math.min(safeLimit, 10) }));
      }
    }
    return collectInterleaved(poolTasks);
  }

  if (cleanCategory === 'china') {
    const poolTasks = [];
    if (env.bilibiliApiBaseUrl) {
      poolTasks.push(
        getBilibiliFilms({ sourceKey: 'bilibili', page: safePage, limit: Math.min(safeLimit, 10) })
      );
    }
    if (env.changzhangBaseUrl) {
      poolTasks.push(
        getMacCmsLatest({ providerKey: 'changzhang', category: 'china', page: safePage, limit: Math.min(safeLimit, 10) })
      );
    }
    for (const [envKey, providerKey] of [
      ['hongniuBaseUrl', 'hongniu'],
      ['lziBaseUrl', 'lzi'],
      ['ikunBaseUrl', 'ikun'],
    ]) {
      if (env[envKey]) {
        poolTasks.push(getMacCmsLatest({ providerKey, page: safePage, limit: Math.min(safeLimit, 10) }));
      }
    }
    if (env.phimApiBaseUrl) {
      poolTasks.push(searchLiveTitles({ country: 'trung-quoc', page: safePage, limit: safeLimit }));
    }
    return collectInterleaved(poolTasks);
  }

  if (cleanCategory === 'asia') {
    const poolTasks = [];
    for (const [envKey, providerKey] of [
      ['ffzyBaseUrl', 'ffzy'],
      ['wujinBaseUrl', 'wujin'],
      ['rycjBaseUrl', 'rycj'],
      ['bfzyBaseUrl', 'bfzy'],
      ['dyttBaseUrl', 'dytt'],
    ]) {
      if (env[envKey]) {
        poolTasks.push(getMacCmsLatest({ providerKey, page: safePage, limit: Math.min(safeLimit, 10) }));
      }
    }
    if (env.phimApiBaseUrl) {
      poolTasks.push(searchLiveTitles({ country: 'han-quoc', page: safePage, limit: Math.min(safeLimit, 12) }));
    }
    return collectInterleaved(poolTasks);
  }

  if (cleanCategory === 'indie') {
    const poolTasks = [];
    if (env.peerTubeSearchBaseUrl) {
      poolTasks.push(getPeerTubeFilms({ page: safePage, limit: Math.min(safeLimit, 12) }));
    }
    if (env.dailymotionApiBaseUrl) {
      poolTasks.push(getDailymotionFilms({ page: safePage, limit: Math.min(safeLimit, 12) }));
    }
    if (env.youtubeFeedBaseUrl) {
      poolTasks.push(
        getYouTubeFilms({ sourceKey: 'yt_muse_vn', page: safePage, limit: Math.min(safeLimit, 12) })
      );
    }
    return collectInterleaved(poolTasks);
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
    getLivePhimApiCategory({ category: cleanCategory, page: safePage, limit: safeLimit }),
    getNguonCLatest({ category: cleanCategory, page: safePage, limit: safeLimit, prefixSlug: true }),
  ];
  if (['latest', 'movies', 'series', 'animation'].includes(cleanCategory)) {
    tasks.push(
      getVsmovLatest({ category: cleanCategory, page: safePage, limit: safeLimit, prefixSlug: true })
    );
  }
  if (cleanCategory === 'animation' && env.moduBaseUrl) {
    tasks.push(
      getMacCmsLatest({
        providerKey: 'modu',
        category: 'animation',
        page: safePage,
        limit: Math.min(safeLimit, 10),
      })
    );
  }
  if (cleanCategory === 'animation' && env.k20AnimeBaseUrl) {
    tasks.push(
      getK20Films({
        sourceKey: 'k20_anime',
        page: safePage,
        limit: Math.min(safeLimit, 10),
      })
    );
  }
  if (cleanCategory === 'latest' && env.ophimBaseUrl) {
    tasks.push(getOPhimLatest({ page: safePage, limit: safeLimit }));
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

function mergeSecondaryWithPhimApi(
  secondaryDetail,
  phimApiDetail,
  resolveSecondaryEpisodeFn = resolveNguonCEpisodeById
) {
  if (!phimApiDetail) {
    return secondaryDetail;
  }

  const isNguonCPoster =
    typeof secondaryDetail.posterUrl === 'string' &&
    /img\.nguonc\.com/i.test(secondaryDetail.posterUrl);
  const bestPosterUrl =
    (!secondaryDetail.posterUrl || isNguonCPoster) && phimApiDetail.posterUrl
      ? phimApiDetail.posterUrl
      : secondaryDetail.posterUrl || phimApiDetail.posterUrl || null;
  const hasDistinctSecondaryBackdrop =
    Boolean(secondaryDetail.backdropUrl) &&
    secondaryDetail.backdropUrl !== secondaryDetail.posterUrl;
  const bestBackdropUrl = hasDistinctSecondaryBackdrop
    ? secondaryDetail.backdropUrl
    : phimApiDetail.backdropUrl || secondaryDetail.backdropUrl || null;

  const hasPhimEpisodes = Array.isArray(phimApiDetail.episodes) && phimApiDetail.episodes.length > 0;
  let mergedEpisodes = secondaryDetail.episodes || [];
  let seasons = secondaryDetail.seasons;

  if (hasPhimEpisodes) {
    const phimEpByNumber = new Map();
    for (const ep of phimApiDetail.episodes) {
      phimEpByNumber.set(ep.episodeNumber, ep);
    }

    mergedEpisodes = (secondaryDetail.episodes || []).map((secondaryEp) => {
      const existingRecord = resolveSecondaryEpisodeFn(secondaryEp.id);
      const matchingPhimEp = phimEpByNumber.get(secondaryEp.episodeNumber);
      const phimRecord = matchingPhimEp ? resolveLiveEpisodeById(matchingPhimEp.id) : null;

      if (!existingRecord || !phimRecord || !Array.isArray(phimRecord.sources) || phimRecord.sources.length === 0) {
        return secondaryEp;
      }

      const kkSources = phimRecord.sources.map((src) => ({
        ...src,
        label: `KKPhim • ${src.serverName}`,
        serverName: `KKPhim • ${src.serverName}`,
        streamType: 'hls',
        isDefault: false,
      }));

      const combinedSources = [...kkSources, ...(existingRecord.sources || [])].map((src, idx) => ({
        ...src,
        isDefault: idx === 0,
      }));

      aggregatedEpisodeIndex.set(secondaryEp.id, {
        ...existingRecord,
        titleName: secondaryDetail.title || phimApiDetail.title || existingRecord.titleName || '',
        episodeTitle: secondaryEp.title || existingRecord.episodeTitle || '',
        posterUrl: bestPosterUrl || existingRecord.posterUrl || null,
        manifestUrl: combinedSources[0].manifestUrl,
        streamType: combinedSources[0].streamType,
        sources: combinedSources,
      });

      return {
        ...secondaryEp,
        availableServers: combinedSources.map((s) => s.serverName),
      };
    });

    seasons =
      secondaryDetail.type === 'series' && mergedEpisodes.length > 0
        ? (secondaryDetail.seasons || []).map((season) => ({
            ...season,
            episodes: mergedEpisodes,
          }))
        : secondaryDetail.seasons;
  }

  return {
    ...secondaryDetail,
    posterUrl: bestPosterUrl,
    backdropUrl: bestBackdropUrl,
    synopsis: secondaryDetail.synopsis || phimApiDetail.synopsis || null,
    durationText: secondaryDetail.durationText || phimApiDetail.durationText || null,
    durationMinutes: secondaryDetail.durationMinutes ?? phimApiDetail.durationMinutes ?? null,
    showtimes: secondaryDetail.showtimes || phimApiDetail.showtimes || null,
    notify: secondaryDetail.notify || phimApiDetail.notify || null,
    trailerUrl: secondaryDetail.trailerUrl || phimApiDetail.trailerUrl || null,
    actors:
      Array.isArray(secondaryDetail.actors) && secondaryDetail.actors.length > 0
        ? secondaryDetail.actors
        : phimApiDetail.actors || [],
    directors:
      Array.isArray(secondaryDetail.directors) && secondaryDetail.directors.length > 0
        ? secondaryDetail.directors
        : phimApiDetail.directors || [],
    countries:
      Array.isArray(secondaryDetail.countries) && secondaryDetail.countries.length > 0
        ? secondaryDetail.countries
        : phimApiDetail.countries || [],
    status: secondaryDetail.status || phimApiDetail.status || null,
    statusLabel: secondaryDetail.statusLabel || phimApiDetail.statusLabel || null,
    isUpcoming: Boolean(secondaryDetail.isUpcoming || phimApiDetail.isUpcoming),
    releaseDate: secondaryDetail.releaseDate || phimApiDetail.releaseDate || null,
    releaseMonth: secondaryDetail.releaseMonth ?? phimApiDetail.releaseMonth ?? null,
    releaseYear: secondaryDetail.releaseYear ?? phimApiDetail.releaseYear ?? null,
    releaseLabel: secondaryDetail.releaseLabel || phimApiDetail.releaseLabel || null,
    alternativeNames:
      Array.isArray(secondaryDetail.alternativeNames) && secondaryDetail.alternativeNames.length > 0
        ? secondaryDetail.alternativeNames
        : phimApiDetail.alternativeNames || [],
    imdbId: secondaryDetail.imdbId || phimApiDetail.imdbId || null,
    tmdbId: secondaryDetail.tmdbId || phimApiDetail.tmdbId || null,
    rating: secondaryDetail.rating ?? phimApiDetail.rating ?? null,
    voteCount: secondaryDetail.voteCount ?? phimApiDetail.voteCount ?? null,
    seoMeta: {
      ...secondaryDetail.seoMeta,
      imdbId: secondaryDetail.imdbId || phimApiDetail.imdbId || null,
      tmdbId: secondaryDetail.tmdbId || phimApiDetail.tmdbId || null,
    },
    seasons,
    episodes: mergedEpisodes,
  };
}

function populateRelatedTitlesFallback(detail) {
  if (!detail || (Array.isArray(detail.relatedTitles) && detail.relatedTitles.length > 0)) {
    return detail;
  }
  const detailSlugKey = canonicalTitleSlug(detail.slug);
  const detailRawKey = rawSlugKey(detail.slug);
  const detailSource = typeof detail.source === 'string' ? detail.source.trim().toLowerCase() : '';
  const detailFamily = SOURCE_META_BY_KEY.get(detailSource)?.family || detailSource;
  const detailAspect = derivePosterAspect(detail);
  const detailGenreSlugs = new Set(
    Array.isArray(detail.genres) ? detail.genres.map((g) => g?.slug).filter(Boolean) : []
  );

  const pool = new Map();
  const collectCandidate = (item) => {
    if (!item || typeof item !== 'object' || !item.slug) return;
    if (canonicalTitleSlug(item.slug) === detailSlugKey) return;
    if (detailRawKey && rawSlugKey(item.slug) === detailRawKey) return;
    if (!pool.has(item.slug)) {
      pool.set(item.slug, item);
    }
  };

  for (const item of searchableTitleCatalog.values()) {
    collectCandidate(item);
  }
  const cachedHomeRails = homeCatalogCacheEntry?.data?.rails;
  if (Array.isArray(cachedHomeRails)) {
    for (const rail of cachedHomeRails) {
      if (Array.isArray(rail?.items)) {
        for (const item of rail.items) {
          collectCandidate(item);
        }
      }
    }
  }
  const cachedTopRated = homeCache.get('aggregated:top-rated:v1');
  if (Array.isArray(cachedTopRated)) {
    for (const item of cachedTopRated) {
      collectCandidate(item);
    }
  }

  if (pool.size === 0) {
    return detail;
  }

  const ranked = [];
  for (const candidate of pool.values()) {
    const candSource = typeof candidate.source === 'string' ? candidate.source.trim().toLowerCase() : '';
    const candFamily = SOURCE_META_BY_KEY.get(candSource)?.family || candSource;
    let genreOverlap = 0;
    if (detailGenreSlugs.size > 0 && Array.isArray(candidate.genres)) {
      for (const g of candidate.genres) {
        if (g?.slug && detailGenreSlugs.has(g.slug)) {
          genreOverlap += 1;
        }
      }
    }
    const sameSource = Boolean(detailSource && candSource && candSource === detailSource);
    const sameFamily = Boolean(detailFamily && candFamily && candFamily === detailFamily);
    const sameAspect = derivePosterAspect(candidate) === detailAspect;
    const sameType = Boolean(detail.type && candidate.type && candidate.type === detail.type);

    let score = 0;
    if (sameSource) score += 6;
    else if (sameFamily) score += 4;
    if (genreOverlap > 0) score += Math.min(genreOverlap, 3) * 3;
    if (sameAspect) score += 2;
    if (sameType) score += 1;
    if (
      detail.countryCode &&
      candidate.countryCode &&
      countryMatchesFilter(candidate.countryCode, detail.countryCode)
    ) {
      score += 1;
    }
    ranked.push({ candidate, score });
  }

  ranked.sort((a, b) => {
    if (b.score !== a.score) return b.score - a.score;
    return parseModifiedTime(b.candidate.modifiedAt) - parseModifiedTime(a.candidate.modifiedAt);
  });

  return {
    ...detail,
    relatedTitles: ranked.slice(0, 12).map((entry) => normalizeTitleSummary(entry.candidate)),
  };
}

async function finalizeTitleDetail(rawDetail) {
  const enriched = await enrichTitleDetailMetadata(rawDetail);
  const withRelated = populateRelatedTitlesFallback(enriched);
  const normalized = normalizeTitleDetail(withRelated, {
    resolveEpisode: resolveAnyLiveEpisodeById,
  });
  const localized = await localizeTitleDetail(normalized);
  indexTitleDetail(localized);
  return localized;
}

export async function getAggregatedTitleBySlug(slug) {
  if (!slug || typeof slug !== 'string') {
    throw new HttpError(400, 'Title slug is required');
  }
  const cleanSlug = slug.trim();

  for (const [pattern, loadDetail] of [
    [/^ia:/i, getArchiveTitleBySlug],
    [/^pt:/i, getPeerTubeTitleBySlug],
    [/^dm:/i, getDailymotionTitleBySlug],
    [/^ai:/i, getAiFilmTitleBySlug],
    [/^od:/i, getOdyseeTitleBySlug],
    [/^vm:/i, getVimeoTitleBySlug],
    [/^ns:/i, getNasaTitleBySlug],
    [/^wm:/i, getWikimediaTitleBySlug],
    [/^ac:/i, getAcFunTitleBySlug],
    [/^bl:/i, getBilibiliTitleBySlug],
    [/^k20:/i, getK20TitleBySlug],
    [/^yt:/i, getYouTubeTitleBySlug],
  ]) {
    if (pattern.test(cleanSlug)) {
      return finalizeTitleDetail(await loadDetail(cleanSlug));
    }
  }

  if (isMacCmsSlug(cleanSlug)) {
    return finalizeTitleDetail(await getMacCmsTitleBySlug(cleanSlug));
  }

  if (/^nc:/i.test(cleanSlug)) {
    const rawSlug = cleanSlug.replace(/^nc:/i, '').trim();
    const [ncRes, phimRes] = await Promise.allSettled([
      getNguonCTitleBySlug(cleanSlug),
      getLiveTitleBySlug(rawSlug),
    ]);

    if (ncRes.status !== 'fulfilled') {
      if (phimRes.status === 'fulfilled') {
        return finalizeTitleDetail(phimRes.value);
      }
      throw ncRes.reason;
    }

    const merged = mergeSecondaryWithPhimApi(
      ncRes.value,
      phimRes.status === 'fulfilled' ? phimRes.value : null,
      resolveNguonCEpisodeById
    );
    return finalizeTitleDetail(merged);
  }

  if (/^vs:/i.test(cleanSlug)) {
    const rawSlug = cleanSlug.replace(/^vs:/i, '').trim();
    const [vsRes, phimRes] = await Promise.allSettled([
      getVsmovTitleBySlug(cleanSlug),
      getLiveTitleBySlug(rawSlug),
    ]);

    if (vsRes.status !== 'fulfilled') {
      if (phimRes.status === 'fulfilled') {
        return finalizeTitleDetail(phimRes.value);
      }
      throw vsRes.reason;
    }

    const merged = mergeSecondaryWithPhimApi(
      vsRes.value,
      phimRes.status === 'fulfilled' ? phimRes.value : null,
      resolveVsmovEpisodeById
    );
    return finalizeTitleDetail(merged);
  }

  try {
    let phimDetail = await getLiveTitleBySlug(cleanSlug);
    if (!phimDetail.synopsis) {
      try {
        const ncFallback = await getNguonCTitleBySlug(cleanSlug, { prefixSlug: false });
        if (ncFallback) {
          phimDetail = {
            ...phimDetail,
            synopsis: phimDetail.synopsis || ncFallback.synopsis || null,
            actors:
              Array.isArray(phimDetail.actors) && phimDetail.actors.length > 0
                ? phimDetail.actors
                : ncFallback.actors || [],
            directors:
              Array.isArray(phimDetail.directors) && phimDetail.directors.length > 0
                ? phimDetail.directors
                : ncFallback.directors || [],
          };
        }
      } catch {
        // Non-fatal NguonC synopsis fallback
      }
    }
    return await finalizeTitleDetail(phimDetail);
  } catch (err) {
    if (err instanceof HttpError && err.statusCode === 400) {
      throw err;
    }
  }

  try {
    return await finalizeTitleDetail(await getNguonCTitleBySlug(cleanSlug, { prefixSlug: false }));
  } catch {
    // Fallback to VSMov / optional OPhim mirror
  }

  try {
    return await finalizeTitleDetail(await getVsmovTitleBySlug(cleanSlug, { prefixSlug: false }));
  } catch {
    // Fallback to optional OPhim mirror
  }

  const ophimDetail = await getOPhimTitleBySlug(cleanSlug);
  if (ophimDetail) {
    return finalizeTitleDetail(ophimDetail);
  }

  throw new HttpError(404, 'Title not found');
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

function getIndexedVietnameseTitles() {
  const seen = new Set();
  const titles = [];
  for (const item of searchableTitleCatalog.values()) {
    const t = typeof item?.title === 'string' ? item.title.trim() : '';
    if (!t || !VI_DIACRITIC_RE.test(t) || seen.has(t)) {
      continue;
    }
    seen.add(t);
    titles.push(t);
  }
  return titles;
}

function rawSlugSearchText(slug) {
  return String(slug || '')
    .replace(/^[a-z0-9]+:/i, '')
    .replace(/[-_]+/g, ' ')
    .trim();
}

function searchIndexedCatalog({
  queryVariants,
  source = 'all',
  type,
  genre,
  country,
  year,
  limit = 24,
}) {
  if (!Array.isArray(queryVariants) || queryVariants.length === 0) {
    return [];
  }
  const cleanSource = typeof source === 'string' && source.trim() ? source.trim().toLowerCase() : 'all';
  const hits = [];
  for (const item of searchableTitleCatalog.values()) {
    if (!matchesSourceFilter(item.source, cleanSource)) continue;
    if (type && item.type !== type) continue;
    if (genre && !matchesCanonicalGenre(item.genres, genre)) continue;
    if (country && (!item.countryCode || !countryMatchesFilter(item.countryCode, country))) continue;
    if (year !== undefined && item.releaseYear !== year) continue;
    if (
      !matchesSearchKeyword(
        [item.title, item.originalTitle, rawSlugSearchText(item.slug)],
        queryVariants
      )
    ) {
      continue;
    }
    hits.push(item);
    if (hits.length >= limit * 2) {
      break;
    }
  }
  return hits;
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

function isLocallyFilteredSource(cleanSource) {
  if (isVimeoSource(cleanSource) || isWikimediaSource(cleanSource)) return true;
  if (isK20Source(cleanSource) || isYouTubeSource(cleanSource)) return true;
  if (isBilibiliSource(cleanSource) && !isBilibiliUgcSource(cleanSource)) return true;
  if (MACCMS_PROVIDER_KEYS.includes(cleanSource) && !hasMacCmsServerSearch(cleanSource)) return true;
  return false;
}

async function fetchLocalPoolForSource({
  cleanSource,
  queryInfo,
  type,
  genre,
  country,
  parsedYear,
  sort,
  safePage,
  safeLimit,
}) {
  const rawPool = [];
  if (MACCMS_PROVIDER_KEYS.includes(cleanSource)) {
    const settled = await Promise.allSettled(
      ['theaters', 'international', 'movies'].map((cat) =>
        getMacCmsLatest({ providerKey: cleanSource, category: cat, page: safePage, limit: 24 })
      )
    );
    if (settled.every((o) => o.status === 'rejected')) {
      throw settled[0].reason;
    }
    for (const outcome of settled) {
      if (outcome.status === 'fulfilled' && Array.isArray(outcome.value?.items)) {
        rawPool.push(...outcome.value.items);
      }
    }
  } else if (isBilibiliSource(cleanSource)) {
    const tasks = [
      getBilibiliFilms({
        sourceKey: cleanSource,
        q: '',
        page: safePage,
        limit: Math.min(Math.max(safeLimit * 2, 36), 50),
      }),
    ];
    if (cleanSource === 'bilibili' && queryInfo.byLang['zh-CN']) {
      tasks.push(
        getBilibiliFilms({
          sourceKey: 'bilibili',
          q: queryInfo.byLang['zh-CN'],
          page: safePage,
          limit: safeLimit,
        })
      );
    }
    const settled = await Promise.allSettled(tasks);
    if (settled[0].status === 'rejected' && (settled.length === 1 || settled[1].status === 'rejected')) {
      throw settled[0].reason;
    }
    for (const outcome of settled) {
      if (outcome.status === 'fulfilled' && Array.isArray(outcome.value?.items)) {
        rawPool.push(...outcome.value.items);
      }
    }
  } else if (cleanSource === 'youtube' || isYouTubeSource(cleanSource)) {
    const res = await getYouTubeFilms({
      sourceKey: cleanSource === 'youtube' ? 'yt_muse_vn' : cleanSource,
      q: '',
      page: 1,
      limit: 50,
    });
    rawPool.push(...(res.items || []));
  } else if (isK20Source(cleanSource)) {
    const res = await getK20Films({ sourceKey: cleanSource, q: '', page: 1, limit: 50 });
    rawPool.push(...(res.items || []));
  } else if (isVimeoSource(cleanSource)) {
    const res = await getVimeoFilms({ sourceKey: cleanSource, q: '', page: safePage, limit: 50 });
    rawPool.push(...(res.items || []));
  } else if (isWikimediaSource(cleanSource)) {
    const res = await getWikimediaFilms({ sourceKey: cleanSource, q: '', page: 1, limit: 50 });
    rawPool.push(...(res.items || []));
  }

  const dedupedPool = mergeAndDeduplicateItems([], rawPool).filter(
    (item) => !type || item.type === type
  );
  const localizedPool = (await localizeCatalogTitles(dedupedPool, { maxUncached: 60 })).map((item) =>
    normalizeTitleSummary(item)
  );
  const indexedHits =
    safePage === 1
      ? searchIndexedCatalog({
          queryVariants: queryInfo.variants,
          source: cleanSource,
          type,
          genre,
          country,
          year: parsedYear,
          limit: safeLimit,
        })
      : [];
  const merged = mergeAndDeduplicateItems(localizedPool, indexedHits);

  const matches = merged.filter((item) => {
    if (type && item.type !== type) return false;
    if (genre && !matchesCanonicalGenre(item.genres, genre)) return false;
    if (country && item.countryCode && !countryMatchesFilter(item.countryCode, country)) return false;
    if (parsedYear !== undefined && item.releaseYear !== parsedYear) return false;
    const genreNames = Array.isArray(item.genres) ? item.genres.map((g) => g?.name) : [];
    return matchesSearchKeyword(
      [item.title, item.originalTitle, item.synopsis, item.countryName, ...genreNames],
      queryInfo.variants
    );
  });

  const sorted = applySearchSort(matches, {
    sort,
    hasQuery: true,
    queryVariants: queryInfo.variants,
  });
  const useClientOffset =
    cleanSource === 'youtube' ||
    isYouTubeSource(cleanSource) ||
    isK20Source(cleanSource) ||
    isWikimediaSource(cleanSource);
  const offset = useClientOffset ? (safePage - 1) * safeLimit : 0;
  const pageItems = sorted.slice(offset, offset + safeLimit);
  indexItems(pageItems);

  return {
    items: pageItems,
    total: sorted.length,
    page: safePage,
    limit: safeLimit,
  };
}

function matchesAggregatedGenreFilter(item, cleanGenre, { hasQuery, phimGenre, ncGenre, vsGenre }) {
  if (!cleanGenre) {
    return true;
  }
  const itemGenres = Array.isArray(item.genres) ? item.genres : [];
  if (hasQuery && itemGenres.length === 0) {
    return false;
  }
  if (!hasQuery && itemGenres.length === 0) {
    return item.source === 'phimapi' || item.source === 'nguonc' || item.source === 'vsmov';
  }
  if (matchesCanonicalGenre(itemGenres, cleanGenre)) {
    return true;
  }
  if (item.source === 'phimapi' && phimGenre) {
    return matchesCanonicalGenre(itemGenres, phimGenre);
  }
  if (item.source === 'nguonc' && ncGenre) {
    return matchesCanonicalGenre(itemGenres, ncGenre);
  }
  if (item.source === 'vsmov' && vsGenre) {
    return matchesCanonicalGenre(itemGenres, vsGenre);
  }
  return false;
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
        searchLiveTitles({
          q: viQ,
          type,
          genre: phimGenre,
          country,
          year: parsedYear,
          page: safePage,
          limit: safeLimit,
        })
      );
    }
    if (!cleanGenre || ncGenre) {
      tasks.push(
        searchNguonCTitles({
          q: viQ,
          genre: cleanGenre,
          country,
          page: safePage,
          limit: safeLimit,
          prefixSlug: true,
        })
      );
    }
    if (!cleanGenre || vsGenre) {
      tasks.push(
        searchVsmovTitles({
          q: viQ,
          genre: cleanGenre,
          country,
          page: safePage,
          limit: safeLimit,
          prefixSlug: true,
        })
      );
    }
    if (cleanGenre === 'hoat-hinh') {
      if (env.k20AnimeBaseUrl) {
        tasks.push(
          getK20Films({
            sourceKey: type === 'movie' ? 'k20_movie' : 'k20_anime',
            q: viQ,
            page: safePage,
            limit: Math.min(safeLimit, 12),
          })
        );
      }
      if (type !== 'series' && env.youtubeFeedBaseUrl) {
        tasks.push(
          getYouTubeFilms({
            sourceKey: 'yt_muse_vn',
            q: viQ,
            page: safePage,
            limit: Math.min(safeLimit, 10),
          })
        );
      }
    }
    if (viQ && !cleanGenre) {
      if (env.k20AnimeBaseUrl) {
        tasks.push(
          getK20Films({
            sourceKey: type === 'movie' ? 'k20_movie' : 'k20_anime',
            q: viQ,
            page: safePage,
            limit: Math.min(safeLimit, 6),
          })
        );
      }
      if (type !== 'series' && env.youtubeFeedBaseUrl) {
        tasks.push(
          getYouTubeFilms({
            sourceKey: 'yt_muse_vn',
            q: viQ,
            page: safePage,
            limit: Math.min(safeLimit, 6),
          })
        );
      }
    }
    if (env.ophimBaseUrl && !cleanGenre) {
      tasks.push(searchOPhimTitles({ q: viQ, page: safePage, limit: safeLimit }));
    }
    return tasks;
  };

  const buildOtherTasks = (cnQ, viQ) => {
    const tasks = [];
    if (cleanGenre === 'phim-ai' && hasAnyAiSourceConfigured()) {
      tasks.push(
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
        tasks.push(getPeerTubeFilms({ q: keyword, page: safePage, limit: Math.min(safeLimit, 12) }));
      }
      if (env.vimeoApiBaseUrl) {
        tasks.push(getVimeoFilms({ sourceKey: 'vimeo', q: keyword, page: safePage, limit: Math.min(safeLimit, 12) }));
      }
      if (env.odyseeApiBaseUrl) {
        tasks.push(getOdyseeFilms({ sourceKey: 'odysee', q: keyword, page: safePage, limit: Math.min(safeLimit, 12) }));
      }
    }
    if (cleanGenre === 'vu-tru-khoa-hoc' && type !== 'series') {
      if (env.nasaApiBaseUrl) {
        tasks.push(getNasaFilms({ sourceKey: 'nasa', q: keyword, page: safePage, limit: Math.min(safeLimit, 12) }));
      }
      if (env.archiveBaseUrl) {
        tasks.push(getArchiveCollectionFilms({ sourceKey: 'ia_nasa', q: keyword, page: safePage, limit: Math.min(safeLimit, 12) }));
      }
    }
    if (cleanGenre === 'kinh-dien' && type !== 'series') {
      if (env.archiveBaseUrl) {
        tasks.push(getArchiveFeatureFilms({ q: keyword, page: safePage, limit: Math.min(safeLimit, 12) }));
      }
      if (env.wikimediaApiBaseUrl) {
        tasks.push(getWikimediaFilms({ sourceKey: 'wikimedia', q: keyword, page: safePage, limit: Math.min(safeLimit, 12) }));
      }
    }
    if (cleanGenre === 'hoat-hinh' && env.bilibiliApiBaseUrl) {
      tasks.push(
        getBilibiliFilms({
          sourceKey: 'bili_anime_jp',
          q: cnQ || keyword,
          page: safePage,
          limit: Math.min(safeLimit, 10),
        })
      );
    }
    if (cleanGenre === 'phim-ngan' && type !== 'series' && env.youtubeFeedBaseUrl) {
      tasks.push(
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
        tasks.push(getNasaFilms({ sourceKey: 'nasa', q: keyword, page: safePage, limit: Math.min(safeLimit, 12) }));
      }
      if (env.odyseeApiBaseUrl) {
        tasks.push(getOdyseeFilms({ sourceKey: 'od_doc', q: keyword, page: safePage, limit: Math.min(safeLimit, 12) }));
      }
      if (env.youtubeFeedBaseUrl) {
        tasks.push(getYouTubeFilms({ sourceKey: 'yt_dw_doc', q: keyword, page: safePage, limit: Math.min(safeLimit, 8) }));
      }
    }
    if (cleanGenre === 'co-trang' && env.bilibiliApiBaseUrl) {
      tasks.push(
        getBilibiliFilms({
          sourceKey: 'bili_drama_costume',
          q: cnQ || keyword,
          page: safePage,
          limit: Math.min(safeLimit, 12),
        })
      );
    }
    if (cleanGenre === 'tien-hiep' && env.bilibiliApiBaseUrl) {
      tasks.push(
        getBilibiliFilms({
          sourceKey: 'bili_donghua_fantasy',
          q: cnQ || keyword,
          page: safePage,
          limit: Math.min(safeLimit, 12),
        })
      );
    }
    if (cleanGenre === 'vo-thuat' && type !== 'series' && env.archiveBaseUrl) {
      tasks.push(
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
        tasks.push(
          getBilibiliFilms({
            sourceKey: type === 'movie' ? 'bili_movie' : 'bilibili',
            page: safePage,
            limit: Math.min(safeLimit, 12),
          })
        );
      }
      if (env.changzhangBaseUrl) {
        tasks.push(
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
        tasks.push(
          getK20Films({
            sourceKey: type === 'movie' ? 'k20_movie' : 'k20_anime',
            page: safePage,
            limit: Math.min(safeLimit, 12),
          })
        );
      }
      if (env.bilibiliApiBaseUrl) {
        tasks.push(
          getBilibiliFilms({
            sourceKey: 'bili_anime_jp',
            page: safePage,
            limit: Math.min(safeLimit, 10),
          })
        );
      }
      if (type !== 'series' && env.youtubeFeedBaseUrl) {
        tasks.push(
          getYouTubeFilms({
            sourceKey: 'yt_muse_vn',
            page: safePage,
            limit: Math.min(safeLimit, 10),
          })
        );
      }
    }
    if (country && countryMatchesFilter('viet-nam', country) && !cleanGenre && !keyword && type !== 'series' && env.youtubeFeedBaseUrl) {
      tasks.push(
        getYouTubeFilms({
          sourceKey: 'yt_vtv_giaitri',
          page: safePage,
          limit: Math.min(safeLimit, 10),
        })
      );
    }

    if (keyword && type !== 'series' && !cleanGenre && (!country || countryMatchesFilter('us', country))) {
      tasks.push(getArchiveFeatureFilms({ q: keyword, page: safePage, limit: Math.min(safeLimit, 8) }));
    }
    if (keyword && type !== 'series' && !cleanGenre) {
      tasks.push(getPeerTubeFilms({ q: keyword, page: safePage, limit: Math.min(safeLimit, 6) }));
      tasks.push(getDailymotionFilms({ q: keyword, page: safePage, limit: Math.min(safeLimit, 6) }));
      if (env.odyseeApiBaseUrl) {
        tasks.push(getOdyseeFilms({ q: keyword, page: safePage, limit: Math.min(safeLimit, 6) }));
      }
      if (env.vimeoApiBaseUrl) {
        tasks.push(getVimeoFilms({ q: keyword, page: safePage, limit: Math.min(safeLimit, 6) }));
      }
      if (env.nasaApiBaseUrl) {
        tasks.push(getNasaFilms({ q: keyword, page: safePage, limit: Math.min(safeLimit, 6) }));
      }
      if (env.wikimediaApiBaseUrl) {
        tasks.push(getWikimediaFilms({ q: keyword, page: safePage, limit: Math.min(safeLimit, 6) }));
      }
      if (env.acfunBaseUrl) {
        tasks.push(getAcFunFilms({ q: cnQ || keyword, page: safePage, limit: Math.min(safeLimit, 6) }));
      }
    }
    if (keyword && !cleanGenre) {
      if (hasAnyAiSourceConfigured()) {
        tasks.push(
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
        tasks.push(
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
          tasks.push(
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
    return tasks;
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

  const tasks = [
    ...reasonGenres.map((genre) =>
      searchAggregatedTitles({ genre, sort: 'rating', page: 1, limit: 20 })
    ),
    ...topCountries.map((country) =>
      searchAggregatedTitles({ country, sort: 'rating', page: 1, limit: 20 })
    ),
    getAggregatedTopRatedTitles({ page: 1, limit: 24 }),
  ];

  const settled = await Promise.allSettled(tasks);
  let combined = [];
  for (const outcome of settled) {
    if (outcome.status === 'fulfilled' && outcome.value?.items) {
      combined = mergeAndDeduplicateItems(combined, outcome.value.items);
    }
  }

  const filtered = combined.filter((item) => item?.slug && !excludedSet.has(rawSlugKey(item.slug)));
  const enriched = enrichItemsWithDatasetRatings(filtered);
  const genreSet = new Set(reasonGenres);
  const countrySet = new Set(topCountries);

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
  return {
    items: localizedScored,
    reasonGenres,
  };
}

function buildCachedEpisodeCurrentLookup() {
  const lookup = new Map();
  const cachedHome = homeCache.get('aggregated:home:v1');
  if (cachedHome && Array.isArray(cachedHome.rails)) {
    for (const rail of cachedHome.rails) {
      for (const item of rail?.items || []) {
        if (item?.slug && typeof item.episodeCurrent === 'string' && item.episodeCurrent.trim()) {
          lookup.set(rawSlugKey(item.slug), item.episodeCurrent.trim());
        }
      }
    }
  }

  const cachedTopRated = homeCache.get('aggregated:top-rated:v1');
  if (Array.isArray(cachedTopRated)) {
    for (const item of cachedTopRated) {
      if (item?.slug && typeof item.episodeCurrent === 'string' && item.episodeCurrent.trim()) {
        lookup.set(rawSlugKey(item.slug), item.episodeCurrent.trim());
      }
    }
  }

  return lookup;
}

export async function checkWatchlistEpisodeUpdates(entries) {
  if (!Array.isArray(entries) || entries.length === 0) {
    return { updates: [] };
  }

  const sanitized = [];
  for (const entry of entries) {
    if (!entry || typeof entry !== 'object') continue;
    const slug = typeof entry.slug === 'string' ? entry.slug.trim() : '';
    if (!slug) continue;
    const knownEpisodeCurrent =
      typeof entry.knownEpisodeCurrent === 'string' && entry.knownEpisodeCurrent.trim()
        ? entry.knownEpisodeCurrent.trim()
        : null;
    sanitized.push({ slug, knownEpisodeCurrent });
    if (sanitized.length >= WATCHLIST_UPDATE_MAX_ITEMS) break;
  }

  if (sanitized.length === 0) {
    return { updates: [] };
  }

  const cachedLookup = buildCachedEpisodeCurrentLookup();

  const updates = await mapWithConcurrency(
    sanitized,
    WATCHLIST_UPDATE_CONCURRENCY,
    async (entry) => {
      const cachedEp = cachedLookup.get(rawSlugKey(entry.slug)) ?? null;
      if (cachedEp) {
        return {
          slug: entry.slug,
          latestEpisodeCurrent: cachedEp,
          hasNewEpisode: hasEpisodeProgressed(entry.knownEpisodeCurrent, cachedEp),
        };
      }

      try {
        const detail = await getAggregatedTitleBySlug(entry.slug);
        let latestEpisodeCurrent =
          detail?.seoMeta?.episodeCurrent ?? detail?.episodeCurrent ?? null;
        if (!latestEpisodeCurrent && Array.isArray(detail?.episodes) && detail.episodes.length > 0) {
          const lastEp = detail.episodes[detail.episodes.length - 1];
          latestEpisodeCurrent =
            detail.type === 'series' && lastEp?.episodeNumber
              ? `Tập ${lastEp.episodeNumber}`
              : 'Full';
        }
        return {
          slug: entry.slug,
          latestEpisodeCurrent: latestEpisodeCurrent ?? null,
          hasNewEpisode: hasEpisodeProgressed(entry.knownEpisodeCurrent, latestEpisodeCurrent),
        };
      } catch {
        return {
          slug: entry.slug,
          latestEpisodeCurrent: null,
          hasNewEpisode: false,
        };
      }
    }
  );

  return { updates };
}

export function resolveAnyLiveEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return (
    aggregatedEpisodeIndex.get(episodeId) ||
    resolveLiveEpisodeById(episodeId) ||
    resolveNguonCEpisodeById(episodeId) ||
    resolveVsmovEpisodeById(episodeId) ||
    resolveArchiveEpisodeById(episodeId) ||
    resolvePeerTubeEpisodeById(episodeId) ||
    resolveDailymotionEpisodeById(episodeId) ||
    resolveOdyseeEpisodeById(episodeId) ||
    resolveVimeoEpisodeById(episodeId) ||
    resolveNasaEpisodeById(episodeId) ||
    resolveWikimediaEpisodeById(episodeId) ||
    resolveAcFunEpisodeById(episodeId) ||
    resolveBilibiliEpisodeById(episodeId) ||
    resolveK20EpisodeById(episodeId) ||
    resolveYouTubeEpisodeById(episodeId) ||
    resolveAiFilmEpisodeById(episodeId) ||
    resolveMacCmsEpisodeById(episodeId) ||
    resolveOPhimEpisodeById(episodeId) ||
    null
  );
}

async function rehydrateTitleBySlugDeduped(slug) {
  let inflight = episodeRehydrateInFlight.get(slug);
  if (!inflight) {
    inflight = Promise.resolve()
      .then(() => getAggregatedTitleBySlug(slug))
      .catch(() => null)
      .finally(() => {
        if (episodeRehydrateInFlight.get(slug) === inflight) {
          episodeRehydrateInFlight.delete(slug);
        }
      });
    episodeRehydrateInFlight.set(slug, inflight);
  }
  await inflight;
}

export async function resolveAnyLiveEpisodeByIdAsync(episodeId, { titleSlug } = {}) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  const cleanId = episodeId.trim();
  if (!cleanId) {
    return null;
  }
  const immediate = resolveAnyLiveEpisodeById(cleanId);
  if (immediate) {
    return immediate;
  }

  await ensureEpisodeSlugIndexLoaded();
  const explicitSlug = typeof titleSlug === 'string' && titleSlug.trim() ? titleSlug.trim() : null;
  const persistedSlug = persistedEpisodeSlugIndex.get(cleanId) || null;
  const targetSlug = explicitSlug || persistedSlug;
  if (!targetSlug) {
    return null;
  }

  await rehydrateTitleBySlugDeduped(targetSlug);
  const rehydrated = resolveAnyLiveEpisodeById(cleanId);
  if (rehydrated) {
    return rehydrated;
  }

  if (explicitSlug && persistedSlug && persistedSlug !== explicitSlug) {
    await rehydrateTitleBySlugDeduped(persistedSlug);
    return resolveAnyLiveEpisodeById(cleanId);
  }

  return null;
}

export function getCachedTitleMeta(slug) {
  if (!slug || typeof slug !== 'string') {
    return null;
  }
  return titleMetaIndex.get(slug.trim()) || null;
}

export function clearAggregatorCache() {
  homeCache.clear();
  homeCatalogCacheEntry = null;
  homeCatalogInFlight = null;
  homeCatalogForceInFlight = null;
  homeCatalogGeneration += 1;
  titleMetaIndex.clear();
  searchableTitleCatalog.clear();
  aggregatedEpisodeIndex.clear();
  resetSlugIndexRuntimeState();
  clearTitleTranslationCache();
  clearMetadataEnrichmentCache();
  clearOdyseeCache();
  clearVimeoCache();
  clearNasaCache();
  clearWikimediaCache();
  clearAcFunCache();
  clearBilibiliCache();
  clearK20Cache();
  clearYouTubeCache();
}

import path from 'node:path';
import { VI_DIACRITIC_RE } from '../metadata/title-translation.service.js';
import { createJsonStore } from '../../common/json-store.js';
import { env } from '../../config/env.js';
import { lookupImdbRating, lookupMovieLensRating } from '../ratings/ratings-dataset.service.js';
import { ACFUN_SOURCE_KEYS } from './acfun.live.js';
import { BILIBILI_SOURCE_KEYS } from './bilibili.live.js';
import { DAILYMOTION_CHANNEL_SOURCE_KEYS } from './dailymotion.live.js';
import { ARCHIVE_COLLECTION_SOURCE_KEYS } from './internet-archive.live.js';
import { MACCMS_PROVIDER_KEYS } from './maccms.live.js';
import { K20_SOURCE_KEYS } from './k20-anime.live.js';
import { NASA_SOURCE_KEYS } from './nasa.live.js';
import { ODYSEE_SOURCE_KEYS } from './odysee.live.js';
import { PEERTUBE_INSTANCE_SOURCE_KEYS } from './peertube.live.js';
import {
  createBoundedMap,
  createTtlCache,
  matchTokenFuzzy,
  normalizeImdbId,
  normalizeSearchText,
  normalizeTmdbId,
  slugifyVi,
} from './provider-utils.js';
import { derivePlaybackMode, derivePosterAspect } from './source-normalizer.js';
import { VIMEO_SOURCE_KEYS } from './vimeo.live.js';
import { WIKIMEDIA_SOURCE_KEYS } from './wikimedia.live.js';
import { YOUTUBE_SOURCE_KEYS } from './youtube.live.js';

export const HOME_CACHE_TTL_MS = 5 * 60 * 1000;

export const HOME_STALE_TTL_MS = 30 * 60 * 1000;

const BAYESIAN_PRIOR_MEAN = 6.5;

const BAYESIAN_MIN_VOTES = 25;

export const WATCHLIST_UPDATE_MAX_ITEMS = 30;

export const WATCHLIST_UPDATE_CONCURRENCY = 4;

export const VALID_SOURCES = new Set([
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

export const VALID_CATEGORIES = new Set([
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

export const VALID_SORTS = new Set(['latest', 'rating', 'year']);

export const homeCache = createTtlCache(20);

export const recommendationsCache = createTtlCache(200);

const titleMetaIndex = createBoundedMap(2000);

const MAX_SEARCHABLE_CATALOG_ENTRIES = 4000;

export const searchableTitleCatalog = new Map();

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

export const aggregatedEpisodeIndex = createBoundedMap(EPISODE_INDEX_LIMIT);

const episodeSlugStore = createJsonStore(
  () => path.join(env.dataDir, 'episode-slug-index.json'),
  () => ({})
);

export const persistedEpisodeSlugIndex = new Map();

export const episodeRehydrateInFlight = new Map();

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

export function recordEpisodeSlugMapping(episodeId, titleSlug) {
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

export async function ensureEpisodeSlugIndexLoaded() {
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

export function scheduleEpisodeSlugIndexFlush() {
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

export function indexTitleSummary(item) {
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
  const nextGenreSlugs = Array.isArray(item.genres)
    ? Array.from(
        new Set(
          item.genres
            .map((g) => {
              if (typeof g === 'string') return slugifyVi(g);
              if (typeof g?.slug === 'string' && g.slug.trim()) return g.slug.trim().toLowerCase();
              if (typeof g?.name === 'string' && g.name.trim()) return slugifyVi(g.name);
              return '';
            })
            .filter(Boolean)
        )
      )
    : existing.genreSlugs ?? [];
  titleMetaIndex.set(item.slug, {
    id: item.id ?? existing.id ?? null,
    title: item.title ?? existing.title ?? null,
    originalTitle: item.originalTitle ?? existing.originalTitle ?? null,
    synopsis: item.synopsis ?? existing.synopsis ?? null,
    posterUrl: item.posterUrl ?? existing.posterUrl ?? null,
    backdropUrl: item.backdropUrl ?? existing.backdropUrl ?? null,
    countryCode: item.countryCode ?? existing.countryCode ?? null,
    countryName: item.countryName ?? existing.countryName ?? null,
    genres: nextGenres,
    genreSlugs: nextGenreSlugs,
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

export function indexItems(items) {
  if (!Array.isArray(items)) return;
  for (const item of items) {
    indexTitleSummary(item);
  }
}

export function canonicalTitleSlug(slug) {
  return String(slug || '').replace(/^(?:nc|vs|op):/i, '').trim().toLowerCase();
}

export function rawSlugKey(slug) {
  return canonicalTitleSlug(slug);
}

const NUMERIC_PREFIX_SLUG_RE = /^[a-z0-9_-]+:\d+$/i;
const CLEAN_VI_PREFIX_SLUG_RE = /^(?:nc|vs|op):[a-z0-9-]+$/i;
const LOW_QUALITY_IMAGE_RE = /(?:img\.nguonc\.com|\/(?:w185|w300|small|thumb)\/|_thumb\.)/i;
const HIGH_QUALITY_IMAGE_RE = /(?:metahub\.space|image\.tmdb\.org\/t\/p\/(?:w780|w1280|original)|1080|1280|1920)/i;

function getSlugCleanlinessRank(slug) {
  const clean = String(slug || '').trim();
  if (!clean) return 0;
  if (!clean.includes(':')) {
    return /^\d+$/.test(clean) ? 1 : 5;
  }
  if (NUMERIC_PREFIX_SLUG_RE.test(clean)) {
    return 1;
  }
  if (CLEAN_VI_PREFIX_SLUG_RE.test(clean)) {
    return 4;
  }
  if (/^ai:/i.test(clean)) {
    return 3;
  }
  return 2;
}

function normalizeCardType(item) {
  if (item?.type === 'series') return 'series';
  if (item?.type === 'movie') return 'movie';
  return '';
}

function areCardTypesCompatible(a, b) {
  const typeA = normalizeCardType(a);
  const typeB = normalizeCardType(b);
  return !typeA || !typeB || typeA === typeB;
}

function buildCanonicalDedupKeys(item) {
  const keys = [];
  if (!item?.slug) return keys;

  const slugKey = rawSlugKey(item.slug);
  if (slugKey) {
    keys.push(`slug:${slugKey}`);
  }

  const typeKey = normalizeCardType(item) || 'any';
  const imdbId = normalizeImdbId(item.imdbId);
  if (imdbId) {
    keys.push(`imdb:${typeKey}:${imdbId}`);
  }

  const tmdbId = normalizeTmdbId(item.tmdbId);
  if (tmdbId) {
    keys.push(`tmdb:${typeKey}:${tmdbId}`);
  }

  const year =
    Number.isInteger(item.releaseYear) && item.releaseYear >= 1888 && item.releaseYear <= 2100
      ? item.releaseYear
      : null;
  if (year !== null) {
    const titleCandidates = [item.title, item.originalTitle];
    const addedTitles = new Set();
    for (const rawTitle of titleCandidates) {
      const norm = normalizeSearchText(rawTitle);
      const compactLen = norm.replace(/\s+/g, '').length;
      if (compactLen < 4 || addedTitles.has(norm)) continue;
      addedTitles.add(norm);
      keys.push(`title:${typeKey}:${norm}:${year}`);
    }
  }

  return keys;
}

function scoreImageQuality(url, { isBackdrop = false, posterUrl = null } = {}) {
  if (typeof url !== 'string' || !url.trim()) return 0;
  const clean = url.trim();
  let score = 2;
  if (/^https:\/\//i.test(clean)) score += 1;
  if (LOW_QUALITY_IMAGE_RE.test(clean)) score -= 1;
  if (HIGH_QUALITY_IMAGE_RE.test(clean)) score += 2;
  if (isBackdrop && posterUrl && clean !== posterUrl) score += 2;
  return score;
}

function pickBetterImage(primaryUrl, secondaryUrl, opts = {}) {
  const primaryScore = scoreImageQuality(primaryUrl, opts);
  const secondaryScore = scoreImageQuality(secondaryUrl, opts);
  if (secondaryScore > primaryScore) return secondaryUrl;
  return primaryUrl || secondaryUrl || null;
}

function qualityRank(rawQuality) {
  const upper = String(rawQuality || '').toUpperCase();
  if (upper.includes('4K') || upper.includes('2160') || upper.includes('UHD')) return 4;
  if (upper.includes('FHD') || upper.includes('1080') || upper.includes('2K')) return 3;
  if (upper.includes('HD') || upper.includes('720')) return 2;
  if (upper.includes('SD') || upper.includes('480') || upper.includes('CAM')) return 1;
  return 0;
}

function mergeGenresLists(primaryGenres, secondaryGenres) {
  const listA = Array.isArray(primaryGenres) ? primaryGenres : [];
  const listB = Array.isArray(secondaryGenres) ? secondaryGenres : [];
  if (listA.length === 0) return listB;
  if (listB.length === 0) return listA;
  const seen = new Set();
  const out = [];
  for (const g of [...listA, ...listB]) {
    const slug = typeof g?.slug === 'string' ? g.slug.trim().toLowerCase() : '';
    const name = typeof g?.name === 'string' ? g.name.trim() : '';
    const key = slug || name.toLowerCase();
    if (!key || seen.has(key)) continue;
    seen.add(key);
    out.push(g);
  }
  return out;
}

function pickBestRatingAndVotes(primary, secondary) {
  const r1 =
    typeof primary.rating === 'number' && Number.isFinite(primary.rating) && primary.rating > 0
      ? primary.rating
      : null;
  const r2 =
    typeof secondary.rating === 'number' && Number.isFinite(secondary.rating) && secondary.rating > 0
      ? secondary.rating
      : null;
  const v1 =
    typeof primary.voteCount === 'number' && Number.isFinite(primary.voteCount) && primary.voteCount > 0
      ? primary.voteCount
      : null;
  const v2 =
    typeof secondary.voteCount === 'number' &&
    Number.isFinite(secondary.voteCount) &&
    secondary.voteCount > 0
      ? secondary.voteCount
      : null;

  let rating = r1 ?? r2;
  if (r1 !== null && r2 !== null) {
    if ((v2 ?? 0) > (v1 ?? 0)) {
      rating = r2;
    } else if ((v1 ?? 0) === (v2 ?? 0)) {
      rating = Math.max(r1, r2);
    }
  }
  const voteCount = v1 !== null && v2 !== null ? Math.max(v1, v2) : (v1 ?? v2 ?? null);
  return { rating, voteCount };
}

function mergeDuplicateCards(existing, incoming) {
  const existingRank = getSlugCleanlinessRank(existing.slug);
  const incomingRank = getSlugCleanlinessRank(incoming.slug);
  const primary = incomingRank > existingRank ? incoming : existing;
  const secondary = primary === incoming ? existing : incoming;

  const primaryTitle = typeof primary.title === 'string' ? primary.title.trim() : '';
  const secondaryTitle = typeof secondary.title === 'string' ? secondary.title.trim() : '';
  const bestTitle =
    primaryTitle && VI_DIACRITIC_RE.test(primaryTitle)
      ? primaryTitle
      : secondaryTitle && VI_DIACRITIC_RE.test(secondaryTitle)
        ? secondaryTitle
        : primaryTitle || secondaryTitle;

  const primarySynopsis = typeof primary.synopsis === 'string' ? primary.synopsis.trim() : '';
  const secondarySynopsis = typeof secondary.synopsis === 'string' ? secondary.synopsis.trim() : '';
  const bestSynopsis =
    secondarySynopsis.length > primarySynopsis.length
      ? secondarySynopsis
      : primarySynopsis || null;

  const bestPosterUrl = pickBetterImage(primary.posterUrl, secondary.posterUrl);
  const bestBackdropUrl = pickBetterImage(primary.backdropUrl, secondary.backdropUrl, {
    isBackdrop: true,
    posterUrl: bestPosterUrl,
  });
  const { rating, voteCount } = pickBestRatingAndVotes(primary, secondary);
  const bestQuality =
    qualityRank(secondary.quality) > qualityRank(primary.quality)
      ? secondary.quality
      : primary.quality ?? secondary.quality ?? null;
  const bestModifiedAt =
    parseModifiedTime(secondary.modifiedAt) > parseModifiedTime(primary.modifiedAt)
      ? secondary.modifiedAt
      : primary.modifiedAt ?? secondary.modifiedAt ?? null;
  const bestEpisodeCurrent =
    hasEpisodeProgressed(primary.episodeCurrent, secondary.episodeCurrent)
      ? secondary.episodeCurrent
      : primary.episodeCurrent || secondary.episodeCurrent || null;

  return {
    ...secondary,
    ...primary,
    title: bestTitle,
    originalTitle: primary.originalTitle || secondary.originalTitle || null,
    synopsis: bestSynopsis,
    posterUrl: bestPosterUrl,
    backdropUrl: bestBackdropUrl,
    rating,
    voteCount,
    genres: mergeGenresLists(primary.genres, secondary.genres),
    releaseYear: primary.releaseYear ?? secondary.releaseYear ?? null,
    releaseDate: primary.releaseDate || secondary.releaseDate || null,
    releaseMonth: primary.releaseMonth ?? secondary.releaseMonth ?? null,
    releaseLabel: primary.releaseLabel || secondary.releaseLabel || null,
    durationText: primary.durationText || secondary.durationText || null,
    durationMinutes: primary.durationMinutes ?? secondary.durationMinutes ?? null,
    countryCode: primary.countryCode || secondary.countryCode || null,
    countryName: primary.countryName || secondary.countryName || null,
    imdbId: primary.imdbId || secondary.imdbId || null,
    tmdbId: primary.tmdbId || secondary.tmdbId || null,
    quality: bestQuality,
    lang: primary.lang || secondary.lang || null,
    episodeCurrent: bestEpisodeCurrent,
    modifiedAt: bestModifiedAt,
  };
}

function upsertDedupedItem(merged, keyToIndex, item) {
  if (!item?.slug) return;
  const keys = buildCanonicalDedupKeys(item);
  let matchIndex = -1;

  for (const key of keys) {
    const candidateIdx = keyToIndex.get(key);
    if (candidateIdx === undefined) continue;
    if (key.startsWith('slug:') || areCardTypesCompatible(merged[candidateIdx], item)) {
      matchIndex = candidateIdx;
      break;
    }
  }

  if (matchIndex >= 0) {
    const combined = mergeDuplicateCards(merged[matchIndex], item);
    merged[matchIndex] = combined;
    for (const key of keys) {
      if (!keyToIndex.has(key)) {
        keyToIndex.set(key, matchIndex);
      }
    }
    for (const key of buildCanonicalDedupKeys(combined)) {
      if (!keyToIndex.has(key)) {
        keyToIndex.set(key, matchIndex);
      }
    }
    return;
  }

  const nextIdx = merged.length;
  merged.push(item);
  for (const key of keys) {
    if (!keyToIndex.has(key)) {
      keyToIndex.set(key, nextIdx);
    }
  }
}

export function mergeAndDeduplicateItems(primaryItems, secondaryItems) {
  const keyToIndex = new Map();
  const merged = [];

  for (const item of Array.isArray(primaryItems) ? primaryItems : []) {
    upsertDedupedItem(merged, keyToIndex, item);
  }

  for (const item of Array.isArray(secondaryItems) ? secondaryItems : []) {
    upsertDedupedItem(merged, keyToIndex, item);
  }

  return merged;
}

export function interleaveAndDeduplicateByRawSlug(buckets) {
  const keyToIndex = new Map();
  const merged = [];
  let index = 0;

  while (true) {
    let addedInRound = false;
    for (const bucket of buckets) {
      if (!Array.isArray(bucket) || index >= bucket.length) continue;
      addedInRound = true;
      upsertDedupedItem(merged, keyToIndex, bucket[index]);
    }
    if (!addedInRound) {
      break;
    }
    index += 1;
  }

  return merged;
}

export function parseModifiedTime(modifiedAt) {
  if (!modifiedAt) return 0;
  const ts = Date.parse(modifiedAt);
  return Number.isFinite(ts) ? ts : 0;
}

export function compareUpcomingItems(a, b) {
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

export function sortByModifiedDesc(items) {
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

export function computeBayesianScore(item) {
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

export function scoreTitleRelevance(item, normalizedVariants, rawLowerVariants = []) {
  const titleRaw = String(item?.title || '').toLowerCase();
  const origRaw = String(item?.originalTitle || '').toLowerCase();
  const normTitle = normalizeSearchText(item?.title);
  const normOrig = normalizeSearchText(item?.originalTitle);
  const titleTokens = normTitle ? normTitle.split(' ').filter(Boolean) : [];
  const origTokens = normOrig ? normOrig.split(' ').filter(Boolean) : [];
  let best = 0;

  for (let i = 0; i < normalizedVariants.length; i += 1) {
    const normQ = normalizedVariants[i];
    const rawQ = rawLowerVariants[i] || '';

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
          let exactHits = 0;
          let fuzzyHits = 0;
          let totalEditDist = 0;
          for (const tok of tokens) {
            const res = matchTokenFuzzy(tok, titleTokens, normTitle);
            if (res.exact) {
              exactHits += 1;
            } else if (res.matched) {
              fuzzyHits += 1;
              totalEditDist += res.distance;
            }
          }
          const totalHits = exactHits + fuzzyHits;
          if (exactHits === tokens.length && tokens.length >= 2) {
            best = Math.max(best, 25);
          } else if (totalHits === tokens.length && fuzzyHits > 0) {
            const fuzzyScore = Math.max(10, 20 - Math.min(8, totalEditDist * 3));
            best = Math.max(best, fuzzyScore);
          } else if (exactHits > 0) {
            best = Math.max(best, Math.round((15 * exactHits) / tokens.length));
          } else if (fuzzyHits > 0) {
            const partialFuzzy = Math.max(
              4,
              Math.round((10 * fuzzyHits) / tokens.length) - totalEditDist
            );
            best = Math.max(best, partialFuzzy);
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
      } else {
        const tokens = normQ.split(' ').filter((t) => t.length >= 2);
        if (tokens.length > 0) {
          let totalEditDist = 0;
          let allMatched = true;
          let hadFuzzy = false;
          for (const tok of tokens) {
            const res = matchTokenFuzzy(tok, origTokens, normOrig);
            if (!res.matched) {
              allMatched = false;
              break;
            }
            if (!res.exact) {
              hadFuzzy = true;
              totalEditDist += res.distance;
            }
          }
          if (allMatched && hadFuzzy) {
            best = Math.max(best, Math.max(8, 15 - Math.min(6, totalEditDist * 2)));
          }
        }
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

export function applySearchSort(items, { sort, hasQuery, queryVariants = [] }) {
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

export async function mapWithConcurrency(items, concurrency, mapper) {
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

export function getIndexedVietnameseTitles() {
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

export function getCachedTitleMeta(slug) {
  if (!slug || typeof slug !== 'string') {
    return null;
  }
  return titleMetaIndex.get(slug.trim()) || null;
}

export function getCachedSearchSuggestionsPool() {
  const trending = [];
  const candidates = [];
  const seenAll = new Set();
  const seenTrending = new Set();

  const pushItem = (item, isTrending = false) => {
    if (!item || typeof item !== 'object') return;
    const title = typeof item.title === 'string' ? item.title.trim() : '';
    if (!title) return;
    const key = normalizeSearchText(title) || title.toLowerCase();
    if (isTrending && !seenTrending.has(key)) {
      seenTrending.add(key);
      trending.push(title);
    }
    if (!seenAll.has(key)) {
      seenAll.add(key);
      candidates.push({
        title,
        originalTitle: typeof item.originalTitle === 'string' ? item.originalTitle.trim() : '',
        rating: typeof item.rating === 'number' && Number.isFinite(item.rating) ? item.rating : 0,
      });
    }
  };

  const cachedHome = homeCache.get('aggregated:home:v1');
  if (cachedHome && Array.isArray(cachedHome.rails)) {
    const hotRailKeys = new Set(['latest', 'theaters', 'movies', 'series']);
    for (const rail of cachedHome.rails) {
      const isHot = hotRailKeys.has(rail?.key);
      for (const item of Array.isArray(rail?.items) ? rail.items : []) {
        pushItem(item, isHot && trending.length < 30);
      }
    }
  }

  const cachedTopRated = homeCache.get('aggregated:top-rated:v1');
  if (Array.isArray(cachedTopRated)) {
    for (const item of cachedTopRated) {
      pushItem(item, trending.length < 30);
    }
  }

  for (const item of searchableTitleCatalog.values()) {
    pushItem(item, trending.length < 20);
  }

  return { candidates, trending };
}

export function clearAggregatorStateCaches() {
  homeCache.clear();
  recommendationsCache.clear();
  titleMetaIndex.clear();
  searchableTitleCatalog.clear();
  aggregatedEpisodeIndex.clear();
  resetSlugIndexRuntimeState();
}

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
import { createBoundedMap, createTtlCache, normalizeSearchText } from './provider-utils.js';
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

export function mergeAndDeduplicateItems(primaryItems, secondaryItems) {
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

export function interleaveAndDeduplicateByRawSlug(buckets) {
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

export function clearAggregatorStateCaches() {
  homeCache.clear();
  titleMetaIndex.clear();
  searchableTitleCatalog.clear();
  aggregatedEpisodeIndex.clear();
  resetSlugIndexRuntimeState();
}

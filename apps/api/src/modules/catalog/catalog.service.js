import fs from 'node:fs/promises';
import path from 'node:path';
import { getJson, setJson } from '../../cache/redis.js';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest } from '../../database/supabase-rest.js';
export { proxyRemoteImage } from '../../integrations/media-proxy/image-proxy.service.js';
import {
  buildUpcomingGroups,
  canonicalTitleSlug,
  checkWatchlistEpisodeUpdates,
  getAggregatedHomeCatalog,
  getAggregatedLatestTitles,
  getAggregatedTitleBySlug,
  getAggregatedTopRatedTitles,
  getAggregatedUpcomingCatalog,
  getCachedTitleMeta,
  getCatalogSourcesStatus,
  getPersonalizedRecommendations,
  hasEpisodeProgressed,
  resolveAnyLiveEpisodeById,
  resolveAnyLiveEpisodeByIdAsync,
  searchAggregatedTitles,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import {
  deterministicUuid,
  getLiveSitemapEntries,
} from '../../integrations/video-provider/phimapi.live.js';
import {
  formatReleaseLabel,
  slugifyVi,
} from '../../integrations/video-provider/provider-utils.js';
import {
  sanitizePublicHomeCatalog,
  sanitizePublicTitleDetail,
  sanitizePublicTitleSummary,
} from '../../integrations/video-provider/source-normalizer.js';
import {
  listContinueWatching,
  listWatchlist,
  WATCH_COMPLETION_RATIO,
} from '../activity/activity.service.js';

const HOME_CACHE_KEY = 'catalog:home:v2';
const HOME_CACHE_TTL_SECONDS = 60;

function readMetaString(meta, ...keys) {
  if (!meta || typeof meta !== 'object') return null;
  for (const key of keys) {
    const value = meta[key];
    if (typeof value === 'string' && value.trim()) {
      return value.trim();
    }
  }
  return null;
}

function readMetaInt(meta, ...keys) {
  if (!meta || typeof meta !== 'object') return null;
  for (const key of keys) {
    const value = meta[key];
    if (typeof value === 'number' && Number.isInteger(value)) {
      return value;
    }
    if (typeof value === 'string' && /^-?\d+$/.test(value.trim())) {
      return Number.parseInt(value.trim(), 10);
    }
  }
  return null;
}

function readMetaBool(meta, ...keys) {
  if (!meta || typeof meta !== 'object') return false;
  for (const key of keys) {
    const value = meta[key];
    if (typeof value === 'boolean') return value;
    if (typeof value === 'string') {
      const lower = value.trim().toLowerCase();
      if (lower === 'true') return true;
      if (lower === 'false') return false;
    }
  }
  return false;
}

function readMetaStringArray(meta, ...keys) {
  if (!meta || typeof meta !== 'object') return [];
  for (const key of keys) {
    const value = meta[key];
    if (Array.isArray(value)) {
      return value
        .map((entry) => (typeof entry === 'string' ? entry.trim() : String(entry ?? '').trim()))
        .filter(Boolean);
    }
  }
  return [];
}

function readValidHttpUrl(rawUrl) {
  if (typeof rawUrl !== 'string') return null;
  const trimmed = rawUrl.trim();
  if (!/^https?:\/\//i.test(trimmed)) return null;
  try {
    const parsed = new URL(trimmed);
    return parsed.protocol === 'http:' || parsed.protocol === 'https:' ? trimmed : null;
  } catch {
    return null;
  }
}

export function mapTitleSummaryRow(row) {
  const meta = row.seo_meta && typeof row.seo_meta === 'object' ? row.seo_meta : null;
  const rawRating = meta?.rating;
  const rating =
    typeof rawRating === 'number' && Number.isFinite(rawRating) && rawRating > 0
      ? Number(rawRating.toFixed(1))
      : null;

  const releaseYear = row.release_year ?? null;
  const releaseMonth = readMetaInt(meta, 'releaseMonth', 'release_month');
  const releaseDate = readMetaString(meta, 'releaseDate', 'release_date');
  const releaseLabel =
    readMetaString(meta, 'releaseLabel', 'release_label') ??
    formatReleaseLabel({ releaseYear, releaseMonth });

  return {
    id: row.id,
    slug: row.slug,
    type: row.type,
    title: row.title,
    originalTitle: row.original_title ?? null,
    synopsis: row.synopsis ?? null,
    releaseYear,
    releaseDate,
    releaseMonth,
    releaseLabel,
    durationText: readMetaString(meta, 'durationText', 'duration_text'),
    durationMinutes: readMetaInt(meta, 'durationMinutes', 'duration_minutes'),
    status: readMetaString(meta, 'status'),
    statusLabel: readMetaString(meta, 'statusLabel', 'status_label'),
    isUpcoming: readMetaBool(meta, 'isUpcoming', 'is_upcoming'),
    isTheatrical: readMetaBool(meta, 'isTheatrical', 'is_theatrical'),
    countryCode: row.country_code ?? null,
    countryName: readMetaString(meta, 'countryName', 'country_name'),
    ageRating: row.age_rating ?? null,
    posterUrl: row.poster_url ?? null,
    backdropUrl: row.backdrop_url ?? null,
    quality: readMetaString(meta, 'quality'),
    lang: readMetaString(meta, 'lang'),
    episodeCurrent: readMetaString(meta, 'episodeCurrent', 'episode_current'),
    rating,
    drmProtected: Boolean(row.drm_protected),
    genres: Array.isArray(row.genres) ? row.genres : [],
  };
}

const TITLE_SUMMARY_SELECT = `
  SELECT
    t.id,
    t.slug,
    t.type,
    t.title,
    t.original_title,
    t.synopsis,
    t.release_year,
    t.country_code,
    t.age_rating,
    t.poster_url,
    t.backdrop_url,
    t.seo_meta,
    EXISTS (
      SELECT 1
      FROM movie.episodes e
      JOIN movie.media_assets ma ON ma.episode_id = e.id
      WHERE e.title_id = t.id
        AND e.status = 'published'
        AND ma.status = 'ready'
        AND ma.drm_protected = true
    ) AS drm_protected,
    coalesce(
      (
        SELECT jsonb_agg(
          jsonb_build_object('id', g.id, 'slug', g.slug, 'name', g.name)
          ORDER BY g.name ASC
        )
        FROM movie.title_genres tg
        JOIN movie.genres g ON g.id = tg.genre_id
        WHERE tg.title_id = t.id
      ),
      '[]'::jsonb
    ) AS genres
`;

export async function getCatalogSources() {
  return getCatalogSourcesStatus();
}

export async function getTopRatedTitles({ page = 1, limit = 24 } = {}) {
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;

  if (!env.hasDatabaseUrl) {
    const res = await getAggregatedTopRatedTitles({ page: safePage, limit: safeLimit });
    return {
      ...res,
      items: Array.isArray(res?.items) ? res.items.map(sanitizePublicTitleSummary) : [],
    };
  }

  const offset = (safePage - 1) * safeLimit;
  const [countResult, itemsResult] = await Promise.all([
    query(
      `SELECT count(*)::int AS total
       FROM movie.titles t
       WHERE t.status = 'published'`
    ),
    query(
      `${TITLE_SUMMARY_SELECT}
       FROM movie.titles t
       WHERE t.status = 'published'
       ORDER BY
         CASE
           WHEN (t.seo_meta->>'rating') ~ '^[0-9]+(\\.[0-9]+)?$' THEN (t.seo_meta->>'rating')::numeric
           ELSE NULL
         END DESC NULLS LAST,
         t.release_year DESC NULLS LAST,
         t.created_at DESC
       LIMIT $1
       OFFSET $2`,
      [safeLimit, offset]
    ),
  ]);

  return {
    items: itemsResult.rows.map(mapTitleSummaryRow).map(sanitizePublicTitleSummary),
    total: countResult.rows[0]?.total ?? 0,
    page: safePage,
    limit: safeLimit,
  };
}

function normalizeStringArray(values, maxItems) {
  if (!Array.isArray(values)) {
    return [];
  }
  const seen = new Set();
  const out = [];
  for (const val of values) {
    if (typeof val !== 'string') continue;
    const clean = val.trim().toLowerCase();
    if (!clean || seen.has(clean)) continue;
    seen.add(clean);
    out.push(clean);
    if (maxItems && out.length >= maxItems) break;
  }
  return out;
}

function addWeightedPreference(weightMap, rawKey, weight) {
  if (typeof rawKey !== 'string' || !Number.isFinite(weight) || weight <= 0) return;
  const key = rawKey.trim().toLowerCase();
  if (!key) return;
  weightMap.set(key, (weightMap.get(key) || 0) + weight);
}

function rankWeightedPreferences(weightMap, maxItems) {
  return Array.from(weightMap.entries())
    .sort((a, b) => {
      if (b[1] !== a[1]) return b[1] - a[1];
      return a[0].localeCompare(b[0]);
    })
    .slice(0, maxItems)
    .map(([key]) => key);
}

function extractGenreSlugsFromMeta(meta) {
  if (!meta || typeof meta !== 'object') return [];
  const out = [];
  const seen = new Set();
  const pushSlug = (candidate) => {
    const clean = typeof candidate === 'string' ? candidate.trim().toLowerCase() : '';
    if (!clean || seen.has(clean)) return;
    seen.add(clean);
    out.push(clean);
  };
  if (Array.isArray(meta.genreSlugs)) {
    for (const slug of meta.genreSlugs) {
      pushSlug(slug);
    }
  }
  if (Array.isArray(meta.genres)) {
    for (const g of meta.genres) {
      if (typeof g === 'string') {
        pushSlug(slugifyVi(g));
      } else if (g && typeof g === 'object') {
        pushSlug(g.slug || (typeof g.name === 'string' ? slugifyVi(g.name) : ''));
      }
    }
  }
  return out;
}

function extractCountrySlugFromMeta(meta) {
  if (!meta || typeof meta !== 'object') return null;
  if (typeof meta.countryCode === 'string' && meta.countryCode.trim()) {
    return meta.countryCode.trim().toLowerCase();
  }
  if (typeof meta.countryName === 'string' && meta.countryName.trim()) {
    return slugifyVi(meta.countryName) || null;
  }
  return null;
}

function computeRecencyMultiplier(isoDate, nowMs = Date.now()) {
  const ts = typeof isoDate === 'string' ? Date.parse(isoDate) : NaN;
  if (!Number.isFinite(ts)) return 1.0;
  const ageDays = Math.max(0, (nowMs - ts) / (24 * 60 * 60 * 1000));
  if (ageDays <= 7) return 1.5;
  if (ageDays <= 30) return 1.1;
  return 0.7;
}

async function readLocalUserPositiveReviews(userId) {
  if (!userId) return [];
  try {
    const raw = await fs.readFile(path.join(env.dataDir, 'user-reviews.json'), 'utf8');
    const parsed = JSON.parse(raw);
    const list = Array.isArray(parsed?.reviews) ? parsed.reviews : [];
    return list
      .filter((entry) => entry && entry.userId === userId && Number(entry.rating) >= 4 && entry.titleSlug)
      .map((entry) => ({
        titleSlug: String(entry.titleSlug).trim(),
        rating: Number(entry.rating),
        updatedAt: entry.updatedAt || entry.createdAt || null,
      }));
  } catch {
    return [];
  }
}

async function loadLiveUserPositiveReviews(userId, accessToken) {
  if (!userId) return [];
  const results = [];
  const seen = new Set();

  if (isSupabaseRestEnabled()) {
    try {
      const rows = await supabaseRestRequest('title_reviews', {
        method: 'GET',
        query: {
          user_id: `eq.${userId}`,
          rating: 'gte.4',
          select: 'title_slug,rating,updated_at',
          order: 'rating.desc,updated_at.desc',
          limit: '30',
        },
        accessToken,
      });
      if (Array.isArray(rows)) {
        for (const row of rows) {
          const slug = typeof row?.title_slug === 'string' ? row.title_slug.trim() : '';
          const rating = Number(row?.rating);
          if (!slug || !Number.isFinite(rating) || rating < 4 || seen.has(slug)) continue;
          seen.add(slug);
          results.push({ titleSlug: slug, rating, updatedAt: row.updated_at || null });
        }
      }
    } catch {
      // Non-fatal Supabase REST review lookup
    }
  }

  const localReviews = await readLocalUserPositiveReviews(userId);
  for (const review of localReviews) {
    if (!seen.has(review.titleSlug)) {
      seen.add(review.titleSlug);
      results.push(review);
    }
  }
  return results;
}

async function deriveLiveUserRecommendationSignals({
  userId,
  accessToken,
  profileId,
  preferredGenres,
  preferredCountries,
  excludeSlugs,
}) {
  const genreWeights = new Map();
  const countryWeights = new Map();
  const excludeSet = new Set(normalizeStringArray(excludeSlugs));

  for (const g of normalizeStringArray(preferredGenres)) {
    addWeightedPreference(genreWeights, g, 3.0);
  }
  for (const c of normalizeStringArray(preferredCountries)) {
    addWeightedPreference(countryWeights, c, 3.0);
  }

  if (userId) {
    const [watchRes, watchlistRes, reviewsRes] = await Promise.allSettled([
      listContinueWatching({
        userId,
        profileId,
        accessToken,
        includeCompleted: true,
        limit: 50,
      }),
      listWatchlist({ userId, profileId, accessToken }),
      loadLiveUserPositiveReviews(userId, accessToken),
    ]);

    const watchlistItems =
      watchlistRes.status === 'fulfilled' && Array.isArray(watchlistRes.value)
        ? watchlistRes.value
        : [];
    const watchlistByCanonical = new Map();
    for (const item of watchlistItems) {
      if (!item?.slug) continue;
      watchlistByCanonical.set(canonicalTitleSlug(item.slug), item);
      const cached =
        getCachedTitleMeta(item.slug) || getCachedTitleMeta(canonicalTitleSlug(item.slug));
      const genres = extractGenreSlugsFromMeta(item);
      const fallbackGenres = genres.length > 0 ? genres : extractGenreSlugsFromMeta(cached);
      for (const g of fallbackGenres) {
        addWeightedPreference(genreWeights, g, 2.0);
      }
      const country = extractCountrySlugFromMeta(item) || extractCountrySlugFromMeta(cached);
      if (country) {
        addWeightedPreference(countryWeights, country, 1.8);
      }
    }

    const watchItems =
      watchRes.status === 'fulfilled' && Array.isArray(watchRes.value) ? watchRes.value : [];
    const nowMs = Date.now();
    for (const entry of watchItems) {
      const slug = typeof entry?.titleSlug === 'string' ? entry.titleSlug.trim() : '';
      if (!slug) continue;
      const duration = Number(entry.durationSeconds || 0);
      const position = Number(entry.positionSeconds || 0);
      const isCompleted =
        Boolean(entry.completed) ||
        (duration > 0 && position / duration >= WATCH_COMPLETION_RATIO);
      if (isCompleted) {
        excludeSet.add(slug.toLowerCase());
      }
      const canonical = canonicalTitleSlug(slug);
      const meta =
        getCachedTitleMeta(slug) ||
        getCachedTitleMeta(canonical) ||
        watchlistByCanonical.get(canonical);
      if (!meta) continue;
      const weight = computeRecencyMultiplier(entry.updatedAt, nowMs) * (isCompleted ? 2.2 : 1.4);
      for (const g of extractGenreSlugsFromMeta(meta)) {
        addWeightedPreference(genreWeights, g, weight);
      }
      const country = extractCountrySlugFromMeta(meta);
      if (country) {
        addWeightedPreference(countryWeights, country, weight * 0.8);
      }
    }

    const positiveReviews =
      reviewsRes.status === 'fulfilled' && Array.isArray(reviewsRes.value) ? reviewsRes.value : [];
    for (const review of positiveReviews) {
      const canonical = canonicalTitleSlug(review.titleSlug);
      const meta =
        getCachedTitleMeta(review.titleSlug) ||
        getCachedTitleMeta(canonical) ||
        watchlistByCanonical.get(canonical);
      if (!meta) continue;
      const weight = review.rating >= 5 ? 3.5 : 2.5;
      for (const g of extractGenreSlugsFromMeta(meta)) {
        addWeightedPreference(genreWeights, g, weight);
      }
      const country = extractCountrySlugFromMeta(meta);
      if (country) {
        addWeightedPreference(countryWeights, country, weight * 0.8);
      }
    }
  }

  return {
    preferredGenres: rankWeightedPreferences(genreWeights, 2),
    preferredCountries: rankWeightedPreferences(countryWeights, 1),
    excludeSlugs: Array.from(excludeSet),
  };
}

export async function getCatalogRecommendations({
  userId = null,
  accessToken = null,
  profileId = 'default',
  preferredGenres = [],
  preferredCountries = [],
  excludeSlugs = [],
  limit = 16,
} = {}) {
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 16;

  if (!env.hasDatabaseUrl) {
    const signals = await deriveLiveUserRecommendationSignals({
      userId,
      accessToken,
      profileId,
      preferredGenres,
      preferredCountries,
      excludeSlugs,
    });
    const res = await getPersonalizedRecommendations({
      preferredGenres: signals.preferredGenres,
      preferredCountries: signals.preferredCountries,
      excludeSlugs: signals.excludeSlugs,
      limit: safeLimit,
    });
    return {
      ...res,
      items: Array.isArray(res?.items) ? res.items.map(sanitizePublicTitleSummary) : [],
    };
  }

  const genreWeights = new Map();
  const countryWeights = new Map();
  const excludedSet = new Set(
    normalizeStringArray(excludeSlugs).map((s) => canonicalTitleSlug(s))
  );

  for (const g of normalizeStringArray(preferredGenres)) {
    addWeightedPreference(genreWeights, g, 3.0);
  }
  for (const c of normalizeStringArray(preferredCountries)) {
    addWeightedPreference(countryWeights, c, 3.0);
  }

  if (userId) {
    const [watchPrefRes, reviewPrefRes, watchlistPrefRes] = await Promise.allSettled([
      query(
        `SELECT
           lwp.title_slug,
           lwp.completed,
           lwp.updated_at,
           t.country_code,
           coalesce(
             (
               SELECT array_agg(DISTINCT g.slug)
               FROM movie.title_genres tg
               JOIN movie.genres g ON g.id = tg.genre_id
               WHERE tg.title_id = t.id
             ),
             ARRAY[]::text[]
           ) AS genre_slugs
         FROM movie.live_watch_progress lwp
         LEFT JOIN movie.titles t
           ON t.slug = lwp.title_slug OR t.id::text = lwp.title_id
         WHERE lwp.user_id = $1
           AND lwp.profile_id = $2
         ORDER BY lwp.updated_at DESC
         LIMIT 50`,
        [userId, profileId || 'default']
      ),
      query(
        `SELECT
           tr.title_slug,
           tr.rating,
           t.country_code,
           coalesce(
             (
               SELECT array_agg(DISTINCT g.slug)
               FROM movie.title_genres tg
               JOIN movie.genres g ON g.id = tg.genre_id
               WHERE tg.title_id = t.id
             ),
             ARRAY[]::text[]
           ) AS genre_slugs
         FROM movie.title_reviews tr
         JOIN movie.titles t
           ON t.id = tr.title_id OR t.slug = tr.title_slug
         WHERE tr.user_id = $1
           AND tr.rating >= 4
         ORDER BY tr.rating DESC, tr.updated_at DESC
         LIMIT 30`,
        [userId]
      ),
      query(
        `SELECT
           t.country_code,
           coalesce(
             (
               SELECT array_agg(DISTINCT g.slug)
               FROM movie.title_genres tg
               JOIN movie.genres g ON g.id = tg.genre_id
               WHERE tg.title_id = t.id
             ),
             ARRAY[]::text[]
           ) AS genre_slugs
         FROM movie.watchlist w
         JOIN movie.titles t ON t.id = w.title_id
         WHERE w.user_id = $1
         LIMIT 50`,
        [userId]
      ),
    ]);

    const nowMs = Date.now();
    if (watchPrefRes.status === 'fulfilled' && Array.isArray(watchPrefRes.value?.rows)) {
      for (const row of watchPrefRes.value.rows) {
        if (row.completed && typeof row.title_slug === 'string' && row.title_slug.trim()) {
          excludedSet.add(canonicalTitleSlug(row.title_slug));
        }
        const weight =
          computeRecencyMultiplier(
            row.updated_at instanceof Date ? row.updated_at.toISOString() : row.updated_at,
            nowMs
          ) * (row.completed ? 2.2 : 1.4);
        if (Array.isArray(row.genre_slugs)) {
          for (const g of row.genre_slugs) {
            addWeightedPreference(genreWeights, g, weight);
          }
        }
        if (row.country_code) {
          addWeightedPreference(countryWeights, row.country_code, weight * 0.8);
        }
      }
    }

    if (reviewPrefRes.status === 'fulfilled' && Array.isArray(reviewPrefRes.value?.rows)) {
      for (const row of reviewPrefRes.value.rows) {
        const weight = Number(row.rating) >= 5 ? 3.5 : 2.5;
        if (Array.isArray(row.genre_slugs)) {
          for (const g of row.genre_slugs) {
            addWeightedPreference(genreWeights, g, weight);
          }
        }
        if (row.country_code) {
          addWeightedPreference(countryWeights, row.country_code, weight * 0.8);
        }
      }
    }

    if (watchlistPrefRes.status === 'fulfilled' && Array.isArray(watchlistPrefRes.value?.rows)) {
      for (const row of watchlistPrefRes.value.rows) {
        if (Array.isArray(row.genre_slugs)) {
          for (const g of row.genre_slugs) {
            addWeightedPreference(genreWeights, g, 2.0);
          }
        }
        if (row.country_code) {
          addWeightedPreference(countryWeights, row.country_code, 1.8);
        }
      }
    }
  }

  const cleanGenres = rankWeightedPreferences(genreWeights, 2);
  const cleanCountries = rankWeightedPreferences(countryWeights, 1);
  const excludedSlugsArray = Array.from(excludedSet);

  const ratingOrderSql = `
    ORDER BY
      CASE
        WHEN (t.seo_meta->>'rating') ~ '^[0-9]+(\\.[0-9]+)?$' THEN (t.seo_meta->>'rating')::numeric
        ELSE NULL
      END DESC NULLS LAST,
      t.release_year DESC NULLS LAST,
      t.created_at DESC`;

  let candidateRows = [];
  if (cleanGenres.length > 0 || cleanCountries.length > 0) {
    const targetedRes = await query(
      `${TITLE_SUMMARY_SELECT}
       FROM movie.titles t
       WHERE t.status = 'published'
         AND (
           (cardinality($1::text[]) > 0 AND EXISTS (
             SELECT 1
             FROM movie.title_genres tg
             JOIN movie.genres g ON g.id = tg.genre_id
             WHERE tg.title_id = t.id AND g.slug = ANY($1::text[])
           ))
           OR (cardinality($2::text[]) > 0 AND t.country_code = ANY($2::text[]))
         )
         AND (cardinality($3::text[]) = 0 OR NOT (lower(t.slug) = ANY($3::text[])))
       ${ratingOrderSql}
       LIMIT 120`,
      [cleanGenres, cleanCountries, excludedSlugsArray]
    );
    candidateRows = targetedRes.rows || [];
  }

  if (candidateRows.length < safeLimit) {
    const backfillRes = await query(
      `${TITLE_SUMMARY_SELECT}
       FROM movie.titles t
       WHERE t.status = 'published'
       ${ratingOrderSql}
       LIMIT 120`
    );
    const seenIds = new Set(candidateRows.map((r) => r.id || r.slug));
    for (const row of backfillRes.rows || []) {
      const key = row.id || row.slug;
      if (!seenIds.has(key)) {
        seenIds.add(key);
        candidateRows.push(row);
      }
    }
  }

  const genreSet = new Set(cleanGenres);
  const countrySet = new Set(cleanCountries);

  const items = candidateRows
    .map(mapTitleSummaryRow)
    .filter((item) => !excludedSet.has(canonicalTitleSlug(item.slug)))
    .map((item) => {
      const genreMatches = item.genres.reduce((acc, g) => {
        const slug = g?.slug ? String(g.slug).trim().toLowerCase() : '';
        return slug && genreSet.has(slug) ? acc + 1 : acc;
      }, 0);
      const countrySlug = item.countryCode ? String(item.countryCode).trim().toLowerCase() : '';
      const countryMatch = countrySlug && countrySet.has(countrySlug) ? 1 : 0;
      const ratingBase = typeof item.rating === 'number' && item.rating > 0 ? item.rating : 6.0;
      return {
        item,
        score: genreMatches * 3 + countryMatch * 2 + ratingBase * 0.4,
      };
    })
    .sort((a, b) => {
      if (b.score !== a.score) return b.score - a.score;
      return (b.item.rating ?? 0) - (a.item.rating ?? 0);
    })
    .slice(0, safeLimit)
    .map((entry) => entry.item);

  return {
    items: items.map(sanitizePublicTitleSummary),
    reasonGenres: cleanGenres,
  };
}

export async function getWatchlistUpdates({ items = [] } = {}) {
  if (!Array.isArray(items) || items.length === 0) {
    return { updates: [] };
  }

  const sanitized = [];
  for (const entry of items) {
    if (!entry || typeof entry !== 'object') continue;
    const slug = typeof entry.slug === 'string' ? entry.slug.trim() : '';
    if (!slug) continue;
    const knownEpisodeCurrent =
      typeof entry.knownEpisodeCurrent === 'string' && entry.knownEpisodeCurrent.trim()
        ? entry.knownEpisodeCurrent.trim()
        : null;
    sanitized.push({ slug, knownEpisodeCurrent });
    if (sanitized.length >= 30) break;
  }

  if (sanitized.length === 0) {
    return { updates: [] };
  }

  if (!env.hasDatabaseUrl) {
    return checkWatchlistEpisodeUpdates(sanitized);
  }

  const slugs = sanitized.map((e) => e.slug);
  const dbRes = await query(
    `SELECT
       t.slug,
       t.type,
       t.seo_meta,
       (
         SELECT max(e.episode_number)
         FROM movie.episodes e
         WHERE e.title_id = t.id AND e.status = 'published'
       ) AS max_episode_number
     FROM movie.titles t
     WHERE t.slug = ANY($1::text[]) AND t.status = 'published'`,
    [slugs]
  );

  const bySlug = new Map();
  for (const row of dbRes.rows) {
    const meta = row.seo_meta && typeof row.seo_meta === 'object' ? row.seo_meta : null;
    const metaEp = readMetaString(meta, 'episodeCurrent', 'episode_current');
    const latestEpisodeCurrent =
      metaEp ??
      (row.type === 'series' && row.max_episode_number
        ? `Tập ${row.max_episode_number}`
        : row.max_episode_number
          ? 'Full'
          : null);
    bySlug.set(row.slug, latestEpisodeCurrent);
  }

  return {
    updates: sanitized.map((entry) => {
      const latestEpisodeCurrent = bySlug.get(entry.slug) ?? null;
      return {
        slug: entry.slug,
        latestEpisodeCurrent,
        hasNewEpisode: hasEpisodeProgressed(entry.knownEpisodeCurrent, latestEpisodeCurrent),
      };
    }),
  };
}

export async function listLatestTitles({ source = 'all', category = 'latest', page = 1, limit = 24 } = {}) {
  if (category === 'top-rated') {
    return getTopRatedTitles({ page, limit });
  }

  if (
    !env.hasDatabaseUrl ||
    (source && source !== 'all') ||
    category === 'theaters' ||
    category === 'vietnam' ||
    category === 'international' ||
    category === 'upcoming' ||
    category === 'archive' ||
    category === 'ultra-hd' ||
    category === 'china' ||
    category === 'asia' ||
    category === 'ai' ||
    category === 'indie'
  ) {
    const res = await getAggregatedLatestTitles({ source, category, page, limit });
    return {
      ...res,
      items: Array.isArray(res?.items) ? res.items.map(sanitizePublicTitleSummary) : [],
    };
  }

  const mappedType = category === 'movies' ? 'movie' : category === 'series' ? 'series' : undefined;
  return listTitles({ type: mappedType, page, limit });
}

export async function getHomeCatalog({ forceRefresh = false } = {}) {
  if (!env.hasDatabaseUrl) {
    return sanitizePublicHomeCatalog(await getAggregatedHomeCatalog({ forceRefresh }));
  }

  if (!forceRefresh) {
    try {
      const cached = await getJson(HOME_CACHE_KEY);
      if (cached) {
        return sanitizePublicHomeCatalog(cached);
      }
    } catch {
      // Proceed directly to PostgreSQL when Redis cache is unavailable
    }
  }

  const [genresResult, countriesResult, recentResult, moviesResult, seriesResult] = await Promise.all([
    query(
      `SELECT id, slug, name
       FROM movie.genres
       ORDER BY name ASC`
    ),
    query(
      `SELECT DISTINCT ON (t.country_code)
         t.country_code,
         coalesce(nullif(trim(t.seo_meta->>'countryName'), ''), t.country_code) AS country_name
       FROM movie.titles t
       WHERE t.status = 'published'
         AND t.country_code IS NOT NULL
         AND trim(t.country_code) <> ''
       ORDER BY t.country_code ASC`
    ),
    query(
      `${TITLE_SUMMARY_SELECT}
       FROM movie.titles t
       WHERE t.status = 'published'
       ORDER BY t.release_year DESC NULLS LAST, t.created_at DESC
       LIMIT 16`
    ),
    query(
      `${TITLE_SUMMARY_SELECT}
       FROM movie.titles t
       WHERE t.status = 'published' AND t.type = 'movie'
       ORDER BY t.release_year DESC NULLS LAST, t.created_at DESC
       LIMIT 12`
    ),
    query(
      `${TITLE_SUMMARY_SELECT}
       FROM movie.titles t
       WHERE t.status = 'published' AND t.type = 'series'
       ORDER BY t.release_year DESC NULLS LAST, t.created_at DESC
       LIMIT 12`
    ),
  ]);

  const recentItems = recentResult.rows.map(mapTitleSummaryRow);
  const movieItems = moviesResult.rows.map(mapTitleSummaryRow);
  const seriesItems = seriesResult.rows.map(mapTitleSummaryRow);
  const genres = genresResult.rows.map((g) => ({ id: g.id, slug: g.slug, name: g.name }));
  const countries = countriesResult.rows.map((row) => {
    const slug = String(row.country_code).trim();
    return {
      id: deterministicUuid(`country:${slug}`),
      slug,
      name: String(row.country_name || slug).trim(),
    };
  });

  const rails = [];
  if (recentItems.length > 0) {
    rails.push({ key: 'latest', title: 'Mới phát hành', cardAspect: 'portrait', items: recentItems });
  }
  if (movieItems.length > 0) {
    rails.push({ key: 'movies', title: 'Phim lẻ chọn lọc', cardAspect: 'portrait', items: movieItems });
  }
  if (seriesItems.length > 0) {
    rails.push({ key: 'series', title: 'Phim bộ đặc sắc', cardAspect: 'portrait', items: seriesItems });
  }

  const payload = sanitizePublicHomeCatalog({
    featured: recentItems[0] ?? null,
    rails,
    genres,
    countries,
    sources: [],
  });

  try {
    await setJson(HOME_CACHE_KEY, payload, HOME_CACHE_TTL_SECONDS);
  } catch {
    // Non-fatal cache write failure
  }

  return payload;
}

export async function listTitles({ type, genre, country, year, page = 1, limit = 20 }) {
  let parsedYear;
  if (year !== undefined) {
    if (!Number.isInteger(year) || year < 1888 || year > 2100) {
      throw new HttpError(400, 'Invalid year filter');
    }
    parsedYear = year;
  }

  if (!env.hasDatabaseUrl) {
    const res = await searchAggregatedTitles({ type, genre, country, year: parsedYear, page, limit });
    return {
      ...res,
      items: Array.isArray(res?.items) ? res.items.map(sanitizePublicTitleSummary) : [],
    };
  }

  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 20;
  const offset = (safePage - 1) * safeLimit;

  const conditions = [`t.status = 'published'`];
  const params = [];

  if (type) {
    if (type !== 'movie' && type !== 'series') {
      throw new HttpError(400, 'Invalid type filter');
    }
    params.push(type);
    conditions.push(`t.type = $${params.length}`);
  }

  if (genre) {
    params.push(genre);
    conditions.push(
      `EXISTS (
        SELECT 1
        FROM movie.title_genres tg
        JOIN movie.genres g ON g.id = tg.genre_id
        WHERE tg.title_id = t.id AND g.slug = $${params.length}
      )`
    );
  }

  if (country) {
    params.push(country);
    conditions.push(`t.country_code = $${params.length}`);
  }

  if (parsedYear !== undefined) {
    params.push(parsedYear);
    conditions.push(`t.release_year = $${params.length}`);
  }

  const whereClause = conditions.join(' AND ');

  const countResult = await query(
    `SELECT count(*)::int AS total
     FROM movie.titles t
     WHERE ${whereClause}`,
    params
  );

  const itemParams = [...params, safeLimit, offset];
  const itemsResult = await query(
    `${TITLE_SUMMARY_SELECT}
     FROM movie.titles t
     WHERE ${whereClause}
     ORDER BY t.release_year DESC NULLS LAST, t.created_at DESC
     LIMIT $${itemParams.length - 1}
     OFFSET $${itemParams.length}`,
    itemParams
  );

  return {
    items: itemsResult.rows.map(mapTitleSummaryRow).map(sanitizePublicTitleSummary),
    total: countResult.rows[0]?.total ?? 0,
    page: safePage,
    limit: safeLimit,
  };
}

export async function getTitleBySlug(slug) {
  if (!env.hasDatabaseUrl) {
    return sanitizePublicTitleDetail(await getAggregatedTitleBySlug(slug));
  }

  const titleResult = await query(
    `${TITLE_SUMMARY_SELECT}
     FROM movie.titles t
     WHERE t.slug = $1 AND t.status = 'published'`,
    [slug]
  );

  const titleRow = titleResult.rows[0];
  if (!titleRow) {
    throw new HttpError(404, 'Title not found');
  }

  const [seasonsResult, episodesResult, creditsResult, relatedResult] = await Promise.all([
    query(
      `SELECT id, season_number, name, synopsis
       FROM movie.seasons
       WHERE title_id = $1
       ORDER BY season_number ASC`,
      [titleRow.id]
    ),
    query(
      `SELECT
         e.id,
         e.slug,
         e.season_id,
         s.season_number,
         e.episode_number,
         e.title,
         e.synopsis,
         e.duration_seconds,
         e.still_url,
         e.is_free_preview,
         e.intro_start_seconds,
         e.intro_end_seconds,
         e.outro_start_seconds,
         EXISTS (
           SELECT 1
           FROM movie.media_assets ma
           WHERE ma.episode_id = e.id
             AND ma.status = 'ready'
             AND ma.drm_protected = true
         ) AS drm_protected,
         coalesce(
           (
             SELECT array_agg(DISTINCT ma.provider_name ORDER BY ma.provider_name ASC)
             FROM movie.media_assets ma
             WHERE ma.episode_id = e.id
               AND ma.status = 'ready'
           ),
           ARRAY[]::text[]
         ) AS available_servers
       FROM movie.episodes e
       LEFT JOIN movie.seasons s ON s.id = e.season_id
       WHERE e.title_id = $1 AND e.status = 'published'
       ORDER BY s.season_number ASC NULLS FIRST, e.episode_number ASC`,
      [titleRow.id]
    ),
    query(
      `SELECT tc.role, p.name
       FROM movie.title_credits tc
       JOIN movie.people p ON p.id = tc.person_id
       WHERE tc.title_id = $1
       ORDER BY tc.sort_order ASC, p.name ASC`,
      [titleRow.id]
    ),
    query(
      `${TITLE_SUMMARY_SELECT}
       FROM movie.titles t
       WHERE t.id <> $1
         AND t.status = 'published'
         AND EXISTS (
           SELECT 1
           FROM movie.title_genres tg
           JOIN movie.title_genres tg_target ON tg_target.genre_id = tg.genre_id
           WHERE tg.title_id = t.id AND tg_target.title_id = $1
         )
       ORDER BY t.release_year DESC NULLS LAST, t.created_at DESC
       LIMIT 10`,
      [titleRow.id]
    ),
  ]);

  const episodes = episodesResult.rows.map((ep) => ({
    id: ep.id,
    slug: ep.slug,
    seasonNumber: ep.season_number ?? null,
    episodeNumber: ep.episode_number,
    title: ep.title,
    synopsis: ep.synopsis ?? null,
    durationSeconds: ep.duration_seconds,
    stillUrl: ep.still_url ?? null,
    isFreePreview: Boolean(ep.is_free_preview),
    introStartSeconds: ep.intro_start_seconds ?? null,
    introEndSeconds: ep.intro_end_seconds ?? null,
    outroStartSeconds: ep.outro_start_seconds ?? null,
    drmProtected: Boolean(ep.drm_protected),
    availableServers: Array.isArray(ep.available_servers) ? ep.available_servers : [],
  }));

  const episodesBySeasonId = new Map();
  for (let i = 0; i < episodesResult.rows.length; i += 1) {
    const row = episodesResult.rows[i];
    if (!row.season_id) continue;
    if (!episodesBySeasonId.has(row.season_id)) {
      episodesBySeasonId.set(row.season_id, []);
    }
    episodesBySeasonId.get(row.season_id).push(episodes[i]);
  }

  const seasons = seasonsResult.rows.map((s) => ({
    id: s.id,
    seasonNumber: s.season_number,
    name: s.name ?? null,
    synopsis: s.synopsis ?? null,
    episodes: episodesBySeasonId.get(s.id) || [],
  }));

  const seoMeta = titleRow.seo_meta && typeof titleRow.seo_meta === 'object' ? titleRow.seo_meta : {};
  const creditActors = creditsResult.rows
    .filter((row) => row.role === 'actor' && typeof row.name === 'string' && row.name.trim())
    .map((row) => row.name.trim());
  const creditDirectors = creditsResult.rows
    .filter((row) => row.role === 'director' && typeof row.name === 'string' && row.name.trim())
    .map((row) => row.name.trim());

  const actors =
    creditActors.length > 0
      ? creditActors
      : Array.isArray(seoMeta.actors)
        ? seoMeta.actors.filter((name) => typeof name === 'string' && name.trim()).map((name) => name.trim())
        : [];
  const directors =
    creditDirectors.length > 0
      ? creditDirectors
      : Array.isArray(seoMeta.directors)
        ? seoMeta.directors.filter((name) => typeof name === 'string' && name.trim()).map((name) => name.trim())
        : [];

  const summary = mapTitleSummaryRow(titleRow);
  const countries = summary.countryCode
    ? [
        {
          id: deterministicUuid(`country:${summary.countryCode}`),
          slug: summary.countryCode,
          name: summary.countryName || summary.countryCode,
        },
      ]
    : [];

  const trailerUrl = readValidHttpUrl(seoMeta.trailerUrl ?? seoMeta.trailer_url);
  const episodeTotal =
    readMetaString(seoMeta, 'episodeTotal', 'episode_total') ??
    (episodes.length > 0 ? String(episodes.length) : null);

  return sanitizePublicTitleDetail({
    ...summary,
    trailerUrl,
    actors,
    directors,
    countries,
    episodeTotal,
    showtimes: readMetaString(seoMeta, 'showtimes'),
    notify: readMetaString(seoMeta, 'notify'),
    alternativeNames: readMetaStringArray(seoMeta, 'alternativeNames', 'alternative_names'),
    awards: readMetaString(seoMeta, 'awards'),
    writers: readMetaStringArray(seoMeta, 'writers'),
    viewCount: readMetaInt(seoMeta, 'viewCount', 'view_count'),
    relatedTitles: relatedResult.rows.map(mapTitleSummaryRow),
    seoMeta,
    seasons,
    episodes,
  });
}

export async function getSitemapEntries() {
  if (!env.hasDatabaseUrl) {
    return getLiveSitemapEntries();
  }

  const result = await query(
    `SELECT slug, type, updated_at
     FROM movie.titles
     WHERE status = 'published'
     ORDER BY updated_at DESC`
  );

  return result.rows.map((row) => ({
    slug: row.slug,
    type: row.type,
    updatedAt: row.updated_at instanceof Date ? row.updated_at.toISOString() : row.updated_at,
  }));
}

const EP_SUFFIX_RE = /-(?:ep-\d+|tap-\d+|tap-full|full)$/i;

function collectDetailEpisodes(detail) {
  return [
    ...(Array.isArray(detail?.episodes) ? detail.episodes : []),
    ...(Array.isArray(detail?.seasons)
      ? detail.seasons.flatMap((s) => (Array.isArray(s?.episodes) ? s.episodes : []))
      : []),
  ];
}

export async function resolveEpisodeBySlug({ episodeSlug, titleSlug = null } = {}) {
  const cleanEp = typeof episodeSlug === 'string' ? episodeSlug.trim() : '';
  if (!cleanEp) {
    throw new HttpError(400, 'episodeSlug is required');
  }

  const normalizedTitle =
    typeof titleSlug === 'string' && titleSlug.trim() ? titleSlug.trim() : null;

  if (normalizedTitle) {
    const titleDetail = await getTitleBySlug(normalizedTitle);
    const episode = collectDetailEpisodes(titleDetail).find(
      (ep) => ep.slug === cleanEp || ep.id === cleanEp
    );
    if (!episode) {
      throw new HttpError(404, 'Episode not found');
    }
    return { titleDetail, episode };
  }

  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT t.slug AS title_slug, e.id AS episode_id
       FROM movie.episodes e
       JOIN movie.titles t ON t.id = e.title_id
       WHERE (e.slug = $1 OR e.id::text = $1)
         AND e.status = 'published'
         AND t.status = 'published'
       LIMIT 1`,
      [cleanEp]
    );
    const match = res.rows[0];
    if (!match) {
      throw new HttpError(404, 'Episode not found');
    }
    const titleDetail = await getTitleBySlug(match.title_slug);
    const allEps = collectDetailEpisodes(titleDetail);
    const episode = allEps.find((ep) => ep.id === match.episode_id) || allEps[0];
    if (!episode) {
      throw new HttpError(404, 'Episode not found');
    }
    return { titleDetail, episode };
  }

  const liveMatch =
    resolveAnyLiveEpisodeById(cleanEp) || (await resolveAnyLiveEpisodeByIdAsync(cleanEp));
  if (liveMatch?.titleSlug) {
    try {
      const detail = await getTitleBySlug(liveMatch.titleSlug);
      const match = collectDetailEpisodes(detail).find(
        (ep) =>
          ep.id === (liveMatch.episodeId || liveMatch.id) ||
          ep.slug === cleanEp ||
          ep.id === cleanEp
      );
      if (match) {
        return { titleDetail: detail, episode: match };
      }
    } catch {
      // Fall through to suffix inference and home catalog scan.
    }
  }

  const inferredSlug = cleanEp.replace(EP_SUFFIX_RE, '');
  if (inferredSlug && inferredSlug !== cleanEp) {
    try {
      const detail = await getTitleBySlug(inferredSlug);
      const match = collectDetailEpisodes(detail).find(
        (ep) => ep.slug === cleanEp || ep.id === cleanEp
      );
      if (match) {
        return { titleDetail: detail, episode: match };
      }
    } catch {
      // Fall through to home catalog scan.
    }
  }

  const home = await getHomeCatalog();
  const candidates = [];
  const seen = new Set();
  for (const item of [
    ...(home.featured ? [home.featured] : []),
    ...((home.rails || []).flatMap((r) => r.items || [])),
  ]) {
    if (item?.slug && !seen.has(item.slug)) {
      seen.add(item.slug);
      candidates.push(item.slug);
    }
  }

  for (const slugCandidate of candidates.slice(0, 12)) {
    try {
      const detail = await getTitleBySlug(slugCandidate);
      const match = collectDetailEpisodes(detail).find(
        (ep) => ep.slug === cleanEp || ep.id === cleanEp
      );
      if (match) {
        return { titleDetail: detail, episode: match };
      }
    } catch {
      // Skip candidate error and continue search.
    }
  }

  throw new HttpError(404, 'Episode not found');
}

const WEEKDAY_LABELS_VI = ['Chủ nhật', 'Thứ 2', 'Thứ 3', 'Thứ 4', 'Thứ 5', 'Thứ 6', 'Thứ 7'];

export async function getUpcomingCatalog({ year, month, page = 1, limit = 24 } = {}) {
  if (year !== undefined && (!Number.isInteger(year) || year < 1888 || year > 2100)) {
    throw new HttpError(400, 'Invalid year filter');
  }
  if (month !== undefined && (!Number.isInteger(month) || month < 1 || month > 12)) {
    throw new HttpError(400, 'Invalid month filter');
  }

  if (!env.hasDatabaseUrl) {
    const res = await getAggregatedUpcomingCatalog({ year, month, page, limit });
    return {
      ...res,
      items: Array.isArray(res?.items) ? res.items.map(sanitizePublicTitleSummary) : [],
      groups: Array.isArray(res?.groups)
        ? res.groups.map((group) => ({
            ...group,
            items: Array.isArray(group?.items) ? group.items.map(sanitizePublicTitleSummary) : [],
          }))
        : [],
    };
  }

  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;

  const res = await query(
    `${TITLE_SUMMARY_SELECT}
     FROM movie.titles t
     WHERE t.status = 'published'
       AND (
         lower(coalesce(t.seo_meta->>'isUpcoming', '')) = 'true'
         OR lower(coalesce(t.seo_meta->>'status', '')) = 'upcoming'
         OR coalesce(t.seo_meta->>'episodeCurrent', '') ~* '(sắp\\s*chiếu|trailer)'
       )
     ORDER BY t.release_year DESC NULLS LAST, t.updated_at DESC
     LIMIT 200`
  );

  const pool = res.rows.map((row) => ({
    ...mapTitleSummaryRow(row),
    isUpcoming: true,
    status: 'upcoming',
    statusLabel: 'Sắp công chiếu',
  }));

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
    items: items.map(sanitizePublicTitleSummary),
    total: orderedItems.length,
    page: safePage,
    limit: safeLimit,
    groups: groups.map((group) => ({
      ...group,
      items: Array.isArray(group?.items) ? group.items.map(sanitizePublicTitleSummary) : [],
    })),
    availableYears,
    availableMonths,
  };
}

export async function getReleaseSchedule() {
  let poolItems = [];
  const upcomingPromise = getUpcomingCatalog({ page: 1, limit: 60 }).catch(() => ({
    groups: [],
    total: 0,
    availableYears: [],
    availableMonths: [],
  }));

  if (env.hasDatabaseUrl) {
    const [res, upcomingData] = await Promise.all([
      query(
        `${TITLE_SUMMARY_SELECT}
         FROM movie.titles t
         WHERE t.status = 'published' AND t.type = 'series'
         ORDER BY t.updated_at DESC
         LIMIT 42`
      ),
      upcomingPromise,
    ]);
    poolItems = res.rows.map(mapTitleSummaryRow);
    return buildReleaseSchedulePayload(poolItems, upcomingData);
  }

  const [seriesPage, animPage, upcomingData] = await Promise.all([
    listLatestTitles({ category: 'series', page: 1, limit: 24 }).catch(() => ({ items: [] })),
    listLatestTitles({ category: 'animation', page: 1, limit: 18 }).catch(() => ({ items: [] })),
    upcomingPromise,
  ]);
  const seen = new Set();
  for (const item of [...(seriesPage.items || []), ...(animPage.items || [])]) {
    if (item?.slug && !seen.has(item.slug)) {
      seen.add(item.slug);
      poolItems.push(item);
    }
  }

  return buildReleaseSchedulePayload(poolItems, upcomingData);
}

function buildReleaseSchedulePayload(poolItems, upcomingData) {
  const now = new Date();
  const days = [];
  for (let i = 0; i < 7; i += 1) {
    const d = new Date(now.getFullYear(), now.getMonth(), now.getDate() + i);
    const dateIso = d.toISOString().slice(0, 10);
    const dayName = i === 0 ? 'Hôm nay' : i === 1 ? 'Ngày mai' : WEEKDAY_LABELS_VI[d.getDay()];
    days.push({
      date: dateIso,
      dayLabel: `${dayName} (${d.getDate()}/${d.getMonth() + 1})`,
      items: [],
    });
  }

  poolItems.forEach((item, index) => {
    let bucketIndex = index % 7;
    if (item.modifiedAt) {
      const ts = Date.parse(item.modifiedAt);
      if (Number.isFinite(ts)) {
        const diffDays = Math.abs(Math.floor((now.getTime() - ts) / (24 * 60 * 60 * 1000)));
        if (diffDays === 0) bucketIndex = 0;
      }
    }
    days[bucketIndex].items.push(sanitizePublicTitleSummary(item));
  });

  return {
    generatedAt: now.toISOString(),
    days,
    upcomingGroups: (upcomingData?.groups || []).map((group) => ({
      ...group,
      items: Array.isArray(group?.items) ? group.items.map(sanitizePublicTitleSummary) : [],
    })),
    upcomingTotal: upcomingData?.total || 0,
    availableYears: upcomingData?.availableYears || [],
    availableMonths: upcomingData?.availableMonths || [],
  };
}

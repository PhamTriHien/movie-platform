import fs from 'node:fs/promises';
import path from 'node:path';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest } from '../../database/supabase-rest.js';
import {
  homeCache,
  searchableTitleCatalog,
} from '../../integrations/video-provider/aggregator.state.js';
import {
  canonicalTitleSlug,
  checkWatchlistEpisodeUpdates,
  getCachedTitleMeta,
  getPersonalizedRecommendations,
  searchAggregatedTitles,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import { slugifyVi } from '../../integrations/video-provider/provider-utils.js';
import { sanitizePublicTitleSummary } from '../../integrations/video-provider/source-normalizer.js';
import {
  WATCH_COMPLETION_RATIO,
  listContinueWatching,
  listWatchlist,
} from '../activity/activity.service.js';
import {
  TITLE_SUMMARY_SELECT,
  catalogCreditsCache,
  getWatchlistUpdatesFromPostgres,
  mapTitleSummaryRow,
} from './catalog-db.js';
import {
  buildPostgresKidsSafeSqlCondition,
  isBlockedKidsGenre,
  isKidsSafeTitle,
  normalizeDiacriticsLower,
  parseKidsFlag,
} from './catalog-kids.js';

const MOOD_GENRE_MAP = Object.freeze({
  'hanh-dong': ['hanh-dong', 'phieu-luu', 'vo-thuat', 'hinh-su', 'action', 'adventure'],
  'hai-huoc': ['hai-huoc', 'comedy'],
  'lang-man': ['tinh-cam', 'lang-man', 'tam-ly', 'romance'],
  'kinh-di': ['kinh-di', 'bi-an', 'giat-gan', 'horror', 'thriller'],
  'chua-lanh': ['gia-dinh', 'am-nhac', 'tai-lieu', 'hai-huoc', 'tinh-cam', 'chinh-kich', 'family'],
  'hack-nao': ['bi-an', 'khoa-hoc', 'vien-tuong', 'hinh-su', 'tam-ly', 'sci-fi', 'mystery'],
  'gia-dinh': ['gia-dinh', 'hoat-hinh', 'hai-huoc', 'phieu-luu', 'family'],
  'hoat-hinh': ['hoat-hinh', 'anime', 'animation'],
});

const WEEKDAY_LABELS_VI = ['Chủ nhật', 'Thứ 2', 'Thứ 3', 'Thứ 4', 'Thứ 5', 'Thứ 6', 'Thứ 7'];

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
  kids = false,
} = {}) {
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 16;
  const kidsMode = parseKidsFlag(kids);

  if (!env.hasDatabaseUrl) {
    const signals = await deriveLiveUserRecommendationSignals({
      userId,
      accessToken,
      profileId,
      preferredGenres: kidsMode ? preferredGenres.filter((g) => !isBlockedKidsGenre(g)) : preferredGenres,
      preferredCountries,
      excludeSlugs,
    });
    const safeGenres = kidsMode
      ? signals.preferredGenres.filter((g) => !isBlockedKidsGenre(g))
      : signals.preferredGenres;
    const res = await getPersonalizedRecommendations({
      preferredGenres: safeGenres,
      preferredCountries: signals.preferredCountries,
      excludeSlugs: signals.excludeSlugs,
      limit: kidsMode ? Math.min(safeLimit * 3, 50) : safeLimit,
    });
    const rawItems = Array.isArray(res?.items) ? res.items.map(sanitizePublicTitleSummary) : [];
    const items = kidsMode ? rawItems.filter(isKidsSafeTitle).slice(0, safeLimit) : rawItems;
    return {
      ...res,
      reasonGenres: kidsMode
        ? (Array.isArray(res?.reasonGenres) ? res.reasonGenres : safeGenres).filter((g) => !isBlockedKidsGenre(g))
        : res?.reasonGenres ?? safeGenres,
      items,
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
           coalesce(t_slug.country_code, t_id.country_code) AS country_code,
           coalesce(
             (
               SELECT array_agg(DISTINCT g.slug)
               FROM movie.title_genres tg
               JOIN movie.genres g ON g.id = tg.genre_id
               WHERE tg.title_id = coalesce(t_slug.id, t_id.id)
             ),
             ARRAY[]::text[]
           ) AS genre_slugs
         FROM movie.live_watch_progress lwp
         LEFT JOIN movie.titles t_slug
           ON lwp.title_slug IS NOT NULL AND t_slug.slug = lwp.title_slug
         LEFT JOIN movie.titles t_id
           ON t_slug.id IS NULL
           AND lwp.title_id ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
           AND t_id.id = lwp.title_id::uuid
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
           coalesce(t_id.country_code, t_slug.country_code) AS country_code,
           coalesce(
             (
               SELECT array_agg(DISTINCT g.slug)
               FROM movie.title_genres tg
               JOIN movie.genres g ON g.id = tg.genre_id
               WHERE tg.title_id = coalesce(t_id.id, t_slug.id)
             ),
             ARRAY[]::text[]
           ) AS genre_slugs
         FROM movie.title_reviews tr
         LEFT JOIN movie.titles t_id
           ON tr.title_id IS NOT NULL AND t_id.id = tr.title_id
         LEFT JOIN movie.titles t_slug
           ON t_id.id IS NULL AND tr.title_slug IS NOT NULL AND t_slug.slug = tr.title_slug
         WHERE tr.user_id = $1
           AND tr.rating >= 4
           AND coalesce(t_id.id, t_slug.id) IS NOT NULL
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

  const rawRankedGenres = rankWeightedPreferences(genreWeights, 6);
  const cleanGenres = (kidsMode ? rawRankedGenres.filter((g) => !isBlockedKidsGenre(g)) : rawRankedGenres).slice(0, 2);
  const cleanCountries = rankWeightedPreferences(countryWeights, 1);
  const excludedSlugsArray = Array.from(excludedSet);
  const kidsClause = kidsMode ? ` AND ${buildPostgresKidsSafeSqlCondition('t')}` : '';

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
       WHERE t.status = 'published'${kidsClause}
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
       WHERE t.status = 'published'${kidsClause}
         AND (cardinality($1::text[]) = 0 OR NOT (lower(t.slug) = ANY($1::text[])))
       ${ratingOrderSql}
       LIMIT 120`,
      [excludedSlugsArray]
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
    .filter((item) => !kidsMode || isKidsSafeTitle(item))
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
    return { updates: [], items: [] };
  }

  const sanitized = [];
  for (const entry of items) {
    if (!entry || typeof entry !== 'object') continue;
    const slug = typeof entry.slug === 'string' ? entry.slug.trim() : '';
    if (!slug) continue;
    const knownEpisodeCurrent =
      typeof entry.knownEpisodeCurrent === 'string' && entry.knownEpisodeCurrent.trim()
        ? entry.knownEpisodeCurrent.trim()
        : typeof entry.episodeCurrent === 'string' && entry.episodeCurrent.trim()
          ? entry.episodeCurrent.trim()
          : null;
    sanitized.push({ slug, knownEpisodeCurrent });
    if (sanitized.length >= 30) break;
  }

  if (sanitized.length === 0) {
    return { updates: [], items: [] };
  }

  if (!env.hasDatabaseUrl) {
    const res = await checkWatchlistEpisodeUpdates(sanitized);
    const updates = Array.isArray(res?.updates) ? res.updates : [];
    return { updates, items: updates };
  }

  return getWatchlistUpdatesFromPostgres(sanitized);
}

export function buildReleaseSchedulePayload(poolItems, upcomingData, { kids = false } = {}) {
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

  const safePool = kids ? poolItems.filter(isKidsSafeTitle) : poolItems;
  safePool.forEach((item, index) => {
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

  const upcomingGroups = (upcomingData?.groups || [])
    .map((group) => ({
      ...group,
      items: (Array.isArray(group?.items) ? group.items : [])
        .filter((item) => !kids || isKidsSafeTitle(item))
        .map(sanitizePublicTitleSummary),
    }))
    .filter((group) => !kids || group.items.length > 0);

  return {
    generatedAt: now.toISOString(),
    days,
    upcomingGroups,
    upcomingTotal: kids
      ? upcomingGroups.reduce((acc, g) => acc + g.items.length, 0)
      : upcomingData?.total || 0,
    availableYears: upcomingData?.availableYears || [],
    availableMonths: upcomingData?.availableMonths || [],
  };
}

function parseExcludeSlugsList(raw) {
  if (Array.isArray(raw)) {
    return raw.map((s) => (typeof s === 'string' ? s.trim() : '')).filter(Boolean);
  }
  if (typeof raw === 'string' && raw.trim()) {
    return raw
      .split(',')
      .map((s) => s.trim())
      .filter(Boolean);
  }
  return [];
}

function itemMatchesCountryFilter(item, targetCountry) {
  if (!targetCountry) return true;
  const code = typeof item?.countryCode === 'string' ? item.countryCode.trim().toLowerCase() : '';
  if (code && code === targetCountry) return true;
  const nameSlug = typeof item?.countryName === 'string' ? slugifyVi(item.countryName) : '';
  return Boolean(nameSlug && nameSlug === targetCountry);
}

function pickWeightedRandomCandidate(candidates) {
  if (!Array.isArray(candidates) || candidates.length === 0) return null;
  const ranked = [...candidates].sort((a, b) => {
    const rA = typeof a.rating === 'number' && Number.isFinite(a.rating) ? a.rating : 6.0;
    const rB = typeof b.rating === 'number' && Number.isFinite(b.rating) ? b.rating : 6.0;
    if (rB !== rA) return rB - rA;
    return (b.releaseYear || 0) - (a.releaseYear || 0);
  });
  const pool = ranked.slice(0, Math.min(ranked.length, 30));
  const weights = pool.map((item) => {
    const r =
      typeof item.rating === 'number' && Number.isFinite(item.rating) && item.rating > 0
        ? item.rating
        : 6.0;
    return Math.pow(Math.max(1, r - 3), 2);
  });
  const totalWeight = weights.reduce((acc, w) => acc + w, 0);
  let roll = Math.random() * totalWeight;
  for (let i = 0; i < pool.length; i += 1) {
    roll -= weights[i];
    if (roll <= 0) return pool[i];
  }
  return pool[0];
}

export async function getRandomTitle({
  mood = null,
  type = null,
  genre = null,
  country = null,
  kids = false,
  excludeSlugs = [],
} = {}) {
  const cleanMood = typeof mood === 'string' && mood.trim() ? mood.trim().toLowerCase() : null;
  if (cleanMood && !Object.prototype.hasOwnProperty.call(MOOD_GENRE_MAP, cleanMood)) {
    throw new HttpError(400, `Invalid mood filter: ${cleanMood}`);
  }
  const cleanType = typeof type === 'string' && type.trim() ? type.trim().toLowerCase() : null;
  if (cleanType && cleanType !== 'movie' && cleanType !== 'series') {
    throw new HttpError(400, 'Invalid type filter');
  }
  const cleanGenre = typeof genre === 'string' && genre.trim() ? genre.trim().toLowerCase() : null;
  const cleanCountry = typeof country === 'string' && country.trim() ? country.trim().toLowerCase() : null;
  const kidsMode = parseKidsFlag(kids);
  const moodGenres = cleanMood ? MOOD_GENRE_MAP[cleanMood] : [];

  if (kidsMode && cleanGenre && isBlockedKidsGenre(cleanGenre)) {
    return { item: null, mood: cleanMood, totalCandidates: 0 };
  }

  const excludeSet = new Set();
  for (const s of parseExcludeSlugsList(excludeSlugs)) {
    excludeSet.add(s.toLowerCase());
    excludeSet.add(canonicalTitleSlug(s));
  }

  let rawCandidates = [];
  if (env.hasDatabaseUrl) {
    const conditions = [`t.status = 'published'`];
    const params = [];
    if (kidsMode) {
      conditions.push(buildPostgresKidsSafeSqlCondition('t'));
    }
    if (cleanType) {
      params.push(cleanType);
      conditions.push(`t.type = $${params.length}`);
    }
    if (cleanCountry) {
      params.push(cleanCountry);
      conditions.push(`t.country_code = $${params.length}`);
    }
    if (cleanGenre) {
      params.push(cleanGenre);
      conditions.push(
        `EXISTS (
          SELECT 1
          FROM movie.title_genres tg
          JOIN movie.genres g ON g.id = tg.genre_id
          WHERE tg.title_id = t.id AND g.slug = $${params.length}
        )`
      );
    }
    if (moodGenres.length > 0) {
      params.push(moodGenres);
      conditions.push(
        `EXISTS (
          SELECT 1
          FROM movie.title_genres tg
          JOIN movie.genres g ON g.id = tg.genre_id
          WHERE tg.title_id = t.id AND g.slug = ANY($${params.length}::text[])
        )`
      );
    }
    const res = await query(
      `${TITLE_SUMMARY_SELECT}
       FROM movie.titles t
       WHERE ${conditions.join(' AND ')}
       ORDER BY
         CASE
           WHEN (t.seo_meta->>'rating') ~ '^[0-9]+(\\.[0-9]+)?$' THEN (t.seo_meta->>'rating')::numeric
           ELSE NULL
         END DESC NULLS LAST,
         t.release_year DESC NULLS LAST,
         t.created_at DESC
       LIMIT 200`,
      params
    );
    rawCandidates = res.rows.map(mapTitleSummaryRow);
  } else {
    const poolMap = new Map();
    const addCandidate = (entry) => {
      if (!entry || typeof entry !== 'object' || !entry.slug) return;
      const key = canonicalTitleSlug(entry.slug);
      if (!key || poolMap.has(key)) return;
      poolMap.set(key, entry);
    };
    for (const item of searchableTitleCatalog.values()) {
      addCandidate(item);
    }
    const cachedHome = homeCache.get('aggregated:home:v1');
    if (cachedHome && Array.isArray(cachedHome.rails)) {
      if (cachedHome.featured) addCandidate(cachedHome.featured);
      for (const rail of cachedHome.rails) {
        for (const item of rail?.items || []) addCandidate(item);
      }
    }
    const cachedTop = homeCache.get('aggregated:top-rated:v1');
    if (Array.isArray(cachedTop)) {
      for (const item of cachedTop) addCandidate(item);
    }
    if (poolMap.size === 0) {
      const liveRes = await searchAggregatedTitles({
        type: cleanType || undefined,
        genre: cleanGenre || moodGenres[0] || undefined,
        country: cleanCountry || undefined,
        page: 1,
        limit: 40,
      }).catch(() => ({ items: [] }));
      for (const item of liveRes?.items || []) addCandidate(item);
    }
    rawCandidates = Array.from(poolMap.values());
  }

  const moodGenreSet = new Set(moodGenres);
  const filtered = rawCandidates.filter((item) => {
    if (!item?.slug) return false;
    const rawSlug = String(item.slug).trim().toLowerCase();
    if (excludeSet.has(rawSlug) || excludeSet.has(canonicalTitleSlug(rawSlug))) return false;
    if (kidsMode && !isKidsSafeTitle(item)) return false;
    if (cleanType && item.type !== cleanType) return false;
    if (cleanCountry && !itemMatchesCountryFilter(item, cleanCountry)) return false;
    const itemGenres = extractGenreSlugsFromMeta(item);
    if (cleanGenre && !itemGenres.includes(cleanGenre)) return false;
    if (moodGenreSet.size > 0 && !itemGenres.some((slug) => moodGenreSet.has(slug))) return false;
    return true;
  });

  const chosen = pickWeightedRandomCandidate(filtered);
  return {
    item: chosen ? sanitizePublicTitleSummary(chosen) : null,
    mood: cleanMood,
    totalCandidates: filtered.length,
  };
}

function extractCreditNamesFromObject(obj, field) {
  if (!obj || typeof obj !== 'object') return [];
  const direct = Array.isArray(obj[field]) ? obj[field] : [];
  const fromMeta = Array.isArray(obj.seoMeta?.[field]) ? obj.seoMeta[field] : [];
  const raw = direct.length > 0 ? direct : fromMeta;
  return raw.filter((n) => typeof n === 'string' && n.trim()).map((n) => n.trim());
}

export async function getPersonFilmography(rawName, { kids = false } = {}) {
  let decodedName = typeof rawName === 'string' ? rawName : '';
  try {
    decodedName = decodeURIComponent(decodedName);
  } catch {
    // Keep raw string when already decoded or malformed percent encoding
  }
  const cleanName = decodedName.trim();
  if (!cleanName || cleanName.length > 120) {
    throw new HttpError(400, 'Valid person name is required');
  }
  const targetNorm = normalizeDiacriticsLower(cleanName);
  const kidsMode = parseKidsFlag(kids);

  let canonicalDisplayName = cleanName;
  const directedMap = new Map();
  const writtenMap = new Map();
  const actedMap = new Map();
  const allMap = new Map();

  const addRoleMatch = (role, rawSummary, matchedPersonName = null) => {
    if (!rawSummary || typeof rawSummary !== 'object' || !rawSummary.slug) return;
    if (kidsMode && !isKidsSafeTitle(rawSummary)) return;
    const summary = sanitizePublicTitleSummary(rawSummary);
    const key = canonicalTitleSlug(summary.slug);
    if (!key) return;
    if (matchedPersonName && matchedPersonName.trim() && canonicalDisplayName === cleanName) {
      canonicalDisplayName = matchedPersonName.trim();
    }
    if (!allMap.has(key)) {
      allMap.set(key, summary);
    }
    if (role === 'director' && !directedMap.has(key)) directedMap.set(key, summary);
    else if (role === 'writer' && !writtenMap.has(key)) writtenMap.set(key, summary);
    else if (role === 'actor' && !actedMap.has(key)) actedMap.set(key, summary);
  };

  if (env.hasDatabaseUrl) {
    const kidsClause = kidsMode ? ` AND ${buildPostgresKidsSafeSqlCondition('t')}` : '';
    const runDbCreditQuery = (useUnaccent) =>
      query(
        `SELECT
           tc.role,
           p.name AS person_name,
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
         FROM movie.people p
         JOIN movie.title_credits tc ON tc.person_id = p.id
         JOIN movie.titles t ON t.id = tc.title_id
         WHERE t.status = 'published'${kidsClause}
           AND ${useUnaccent ? 'movie.immutable_unaccent(trim(p.name)) = movie.immutable_unaccent(trim($1))' : 'lower(trim(p.name)) = lower(trim($1))'}
         ORDER BY t.release_year DESC NULLS LAST, t.created_at DESC
         LIMIT 100`,
        [cleanName]
      );

    let creditRows = [];
    try {
      const res = await runDbCreditQuery(true);
      creditRows = res.rows || [];
    } catch (err) {
      if (err?.code === '42883') {
        const res = await runDbCreditQuery(false);
        creditRows = res.rows || [];
      } else {
        throw err;
      }
    }
    for (const row of creditRows) {
      addRoleMatch(row.role, mapTitleSummaryRow(row), row.person_name);
    }
  }

  const scanCreditRecord = (summary, directors, writers, actors) => {
    for (const name of directors) {
      if (normalizeDiacriticsLower(name) === targetNorm) {
        addRoleMatch('director', summary, name);
      }
    }
    for (const name of writers) {
      if (normalizeDiacriticsLower(name) === targetNorm) {
        addRoleMatch('writer', summary, name);
      }
    }
    for (const name of actors) {
      if (normalizeDiacriticsLower(name) === targetNorm) {
        addRoleMatch('actor', summary, name);
      }
    }
  };

  for (const record of catalogCreditsCache.values()) {
    scanCreditRecord(record.summary, record.directors, record.writers, record.actors);
  }

  for (const item of searchableTitleCatalog.values()) {
    const directors = extractCreditNamesFromObject(item, 'directors');
    const writers = extractCreditNamesFromObject(item, 'writers');
    const actors = extractCreditNamesFromObject(item, 'actors');
    if (directors.length || writers.length || actors.length) {
      scanCreditRecord(item, directors, writers, actors);
    }
  }

  const sortByYearAndRating = (list) =>
    list.sort((a, b) => {
      const yDiff = (b.releaseYear || 0) - (a.releaseYear || 0);
      if (yDiff !== 0) return yDiff;
      return (b.rating || 0) - (a.rating || 0);
    });

  const directed = sortByYearAndRating(Array.from(directedMap.values()));
  const written = sortByYearAndRating(Array.from(writtenMap.values()));
  const acted = sortByYearAndRating(Array.from(actedMap.values()));
  const items = sortByYearAndRating(Array.from(allMap.values()));

  const roles = [];
  if (directed.length > 0) roles.push('director');
  if (written.length > 0) roles.push('writer');
  if (acted.length > 0) roles.push('actor');

  return {
    name: canonicalDisplayName,
    roles,
    totalTitles: items.length,
    directed,
    written,
    acted,
    items,
  };
}

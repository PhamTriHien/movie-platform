import fs from 'node:fs/promises';
import path from 'node:path';
import { getJson, setJson } from '../../cache/redis.js';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest } from '../../database/supabase-rest.js';
export { proxyRemoteImage } from '../../integrations/media-proxy/image-proxy.service.js';
import {
  homeCache,
  searchableTitleCatalog,
} from '../../integrations/video-provider/aggregator.state.js';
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
const MAX_CREDITS_CACHE_ENTRIES = 1000;

const BLOCKED_KIDS_AGE_RATINGS = new Set([
  '16+',
  'T16',
  'C16',
  '18+',
  'T18',
  'C18',
  'NC-17',
  'R',
  'TV-MA',
  'TV-14',
]);

const BLOCKED_KIDS_AGE_RE = /^(?:16|18|t16|c16|t18|c18|nc-17|r|tv-ma|tv-14)(?:\b|\+|$)/i;

const BLOCKED_KIDS_GENRE_SLUGS = new Set([
  'kinh-di',
  'horror',
  '18+',
  'adult',
  'erotic',
  'phim-18',
  'crime',
  'hinh-su',
  'thriller',
  'giat-gan',
  'tam-ly-18',
  'nguoi-lon',
  'nhay-cam',
]);

const BLOCKED_KIDS_TEXT_RE =
  /(?:\b(?:18\+|adult|erotic|porn|xxx|nsfw|gore|slasher)\b|phim\s*18\+|người\s+lớn)/i;

const KIDS_ALLOW_NO_GENRE_RE =
  /(?:\b(?:hoat[-\s]*hinh|anime|animation|gia[-\s]*dinh|family|thieu[-\s]*nhi|tre[-\s]*em|kids|cartoon|children|pixar|disney|doraemon|pokemon)\b)/i;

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

let homeDbInFlight = null;
const catalogCreditsCache = new Map();

export function parseKidsFlag(value) {
  if (value === true || value === 1) return true;
  if (typeof value === 'string') {
    const clean = value.trim().toLowerCase();
    return clean === '1' || clean === 'true';
  }
  return false;
}

function normalizeDiacriticsLower(raw) {
  if (typeof raw !== 'string') return '';
  return raw
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/đ/gi, 'd')
    .toLowerCase()
    .replace(/\s+/g, ' ')
    .trim();
}

export function isBlockedKidsGenre(genreOrSlug) {
  if (!genreOrSlug) return false;
  const candidates = [];
  if (typeof genreOrSlug === 'string') {
    const trimmed = genreOrSlug.trim().toLowerCase();
    if (trimmed) candidates.push(trimmed, slugifyVi(trimmed));
  } else if (typeof genreOrSlug === 'object') {
    if (typeof genreOrSlug.slug === 'string' && genreOrSlug.slug.trim()) {
      candidates.push(genreOrSlug.slug.trim().toLowerCase());
    }
    if (typeof genreOrSlug.name === 'string' && genreOrSlug.name.trim()) {
      candidates.push(genreOrSlug.name.trim().toLowerCase(), slugifyVi(genreOrSlug.name));
    }
  }
  for (const token of candidates) {
    if (!token) continue;
    if (BLOCKED_KIDS_GENRE_SLUGS.has(token)) return true;
    if (
      /(?:^|[-\s])(?:18\+|adult|erotic|phim-18|kinh-di|horror|crime|hinh-su|thriller|giat-gan)(?:$|[-\s])/i.test(
        token
      )
    ) {
      return true;
    }
  }
  return false;
}

export function isKidsSafeTitle(item) {
  if (!item || typeof item !== 'object') return false;

  const rawAge = typeof item.ageRating === 'string' ? item.ageRating.trim().toUpperCase() : '';
  if (rawAge && (BLOCKED_KIDS_AGE_RATINGS.has(rawAge) || BLOCKED_KIDS_AGE_RE.test(rawAge))) {
    return false;
  }

  const rawGenres = [];
  if (Array.isArray(item.genres)) rawGenres.push(...item.genres);
  if (Array.isArray(item.genreSlugs)) rawGenres.push(...item.genreSlugs);

  let validGenreCount = 0;
  for (const g of rawGenres) {
    if (isBlockedKidsGenre(g)) {
      return false;
    }
    const hasVal =
      (typeof g === 'string' && g.trim().length > 0) ||
      (g &&
        typeof g === 'object' &&
        ((typeof g.slug === 'string' && g.slug.trim()) || (typeof g.name === 'string' && g.name.trim())));
    if (hasVal) {
      validGenreCount += 1;
    }
  }

  const titleText = `${item.title || ''} ${item.originalTitle || ''} ${item.synopsis || ''}`;
  if (BLOCKED_KIDS_TEXT_RE.test(titleText)) {
    return false;
  }

  if (validGenreCount > 0) {
    return true;
  }

  const indicatorText = normalizeDiacriticsLower(
    `${item.title || ''} ${item.originalTitle || ''} ${item.slug || ''} ${item.category || ''}`
  );
  return KIDS_ALLOW_NO_GENRE_RE.test(indicatorText);
}

export function buildPostgresKidsSafeSqlCondition(alias = 't') {
  const a = /^[a-zA-Z_][a-zA-Z0-9_]*$/.test(alias) ? alias : 't';
  return `(
    upper(coalesce(${a}.age_rating, '')) NOT IN ('16+', 'T16', 'C16', '18+', 'T18', 'C18', 'NC-17', 'R', 'TV-MA', 'TV-14')
    AND coalesce(${a}.age_rating, '') !~* '^(?:16|18|t16|c16|t18|c18|nc-17|r|tv-ma|tv-14)(?:\\y|\\+|$)'
    AND NOT EXISTS (
      SELECT 1
      FROM movie.title_genres tg_kb
      JOIN movie.genres g_kb ON g_kb.id = tg_kb.genre_id
      WHERE tg_kb.title_id = ${a}.id
        AND lower(g_kb.slug) = ANY(ARRAY[
          'kinh-di', 'horror', '18+', 'adult', 'erotic', 'phim-18',
          'crime', 'hinh-su', 'thriller', 'giat-gan', 'tam-ly-18', 'nguoi-lon', 'nhay-cam'
        ])
    )
    AND (
      EXISTS (
        SELECT 1
        FROM movie.title_genres tg_kh
        WHERE tg_kh.title_id = ${a}.id
      )
      OR coalesce(${a}.title, '') || ' ' || coalesce(${a}.original_title, '') || ' ' || coalesce(${a}.slug, '') ~* '(hoat[-\\s]*hinh|hoạt\\s+hình|anime|animation|gia[-\\s]*dinh|gia\\s+đình|family|thieu[-\\s]*nhi|thiếu\\s+nhi|tre[-\\s]*em|trẻ\\s+em|kids|cartoon|children)'
    )
  )`;
}

function filterHomeCatalogForKids(home) {
  if (!home || typeof home !== 'object') return home;
  const rails = Array.isArray(home.rails)
    ? home.rails
        .map((rail) => ({
          ...rail,
          items: Array.isArray(rail.items) ? rail.items.filter(isKidsSafeTitle) : [],
        }))
        .filter((rail) => rail.items.length > 0)
    : [];
  const featured =
    home.featured && isKidsSafeTitle(home.featured)
      ? home.featured
      : rails[0]?.items?.[0] ?? null;
  const genres = Array.isArray(home.genres)
    ? home.genres.filter((g) => !isBlockedKidsGenre(g))
    : [];
  return {
    ...home,
    featured,
    rails,
    genres,
  };
}

function cacheCatalogCreditsFromDetail(detail) {
  if (!detail || typeof detail !== 'object' || !detail.slug) return;
  const cleanSlug = String(detail.slug).trim();
  if (!cleanSlug) return;
  const directors = Array.isArray(detail.directors)
    ? detail.directors.filter((n) => typeof n === 'string' && n.trim()).map((n) => n.trim())
    : [];
  const writers = Array.isArray(detail.writers)
    ? detail.writers.filter((n) => typeof n === 'string' && n.trim()).map((n) => n.trim())
    : [];
  const actors = Array.isArray(detail.actors)
    ? detail.actors.filter((n) => typeof n === 'string' && n.trim()).map((n) => n.trim())
    : [];
  if (directors.length === 0 && writers.length === 0 && actors.length === 0) {
    return;
  }
  if (catalogCreditsCache.has(cleanSlug)) {
    catalogCreditsCache.delete(cleanSlug);
  } else if (catalogCreditsCache.size >= MAX_CREDITS_CACHE_ENTRIES) {
    const oldest = catalogCreditsCache.keys().next().value;
    if (oldest) catalogCreditsCache.delete(oldest);
  }
  const summary = sanitizePublicTitleSummary({
    id: detail.id,
    slug: cleanSlug,
    type: detail.type || 'movie',
    title: detail.title,
    originalTitle: detail.originalTitle ?? null,
    synopsis: detail.synopsis ?? null,
    releaseYear: detail.releaseYear ?? null,
    releaseDate: detail.releaseDate ?? null,
    releaseMonth: detail.releaseMonth ?? null,
    releaseLabel: detail.releaseLabel ?? null,
    durationText: detail.durationText ?? null,
    durationMinutes: detail.durationMinutes ?? null,
    status: detail.status ?? null,
    statusLabel: detail.statusLabel ?? null,
    isUpcoming: Boolean(detail.isUpcoming),
    isTheatrical: Boolean(detail.isTheatrical),
    countryCode: detail.countryCode ?? null,
    countryName: detail.countryName ?? null,
    ageRating: detail.ageRating ?? null,
    posterUrl: detail.posterUrl ?? null,
    backdropUrl: detail.backdropUrl ?? null,
    quality: detail.quality ?? null,
    lang: detail.lang ?? null,
    episodeCurrent: detail.episodeCurrent ?? null,
    rating: detail.rating ?? null,
    drmProtected: Boolean(detail.drmProtected),
    genres: Array.isArray(detail.genres) ? detail.genres : [],
  });
  catalogCreditsCache.set(cleanSlug, { summary, directors, writers, actors });
}

export function clearCatalogCreditsCache() {
  catalogCreditsCache.clear();
}

const SEASON_SLUG_SUFFIX_RE = /-(?:phan|mua|season|part|s)-?\d+$/i;

function extractSeriesBaseSlug(slug) {
  const canonical = canonicalTitleSlug(slug || '');
  if (!canonical) return '';
  const stripped = canonical.replace(SEASON_SLUG_SUFFIX_RE, '').trim();
  return stripped.length >= 3 ? stripped : canonical;
}

function isSiblingSeasonSlug(candidateSlug, targetSlug, baseSlug) {
  if (!candidateSlug || !baseSlug) return false;
  const candCanon = canonicalTitleSlug(candidateSlug);
  const targetCanon = canonicalTitleSlug(targetSlug);
  if (!candCanon || candCanon === targetCanon) return false;
  if (candCanon === baseSlug) return true;
  if (!candCanon.startsWith(`${baseSlug}-`)) return false;
  const remainder = candCanon.slice(baseSlug.length + 1);
  return /^(?:(?:phan|mua|season|part|s)-?)?\d+$/i.test(remainder);
}

function extractSeasonNumberFromSlug(slug, baseSlug) {
  const canonical = canonicalTitleSlug(slug || '');
  if (!canonical) return 1;
  if (canonical === baseSlug) return 1;
  const match = canonical.match(/(?:-(?:phan|mua|season|part|s)?-?)(\d+)$/i);
  if (match) {
    const num = Number.parseInt(match[1], 10);
    if (Number.isInteger(num) && num >= 1) return num;
  }
  return 1;
}

function sanitizeRelatedSeasonsList(rawList, { kids = false, currentSlug = null } = {}) {
  if (!Array.isArray(rawList)) return [];
  const currentCanon = currentSlug ? canonicalTitleSlug(currentSlug) : '';
  const seen = new Set();
  const out = [];
  for (const entry of rawList) {
    if (!entry || typeof entry !== 'object' || !entry.slug) continue;
    const key = canonicalTitleSlug(entry.slug);
    if (!key || seen.has(key)) continue;
    if (kids && key !== currentCanon) {
      const fullMeta = searchableTitleCatalog.get(entry.slug) || getCachedTitleMeta(entry.slug) || entry;
      const hasGenres = Array.isArray(fullMeta.genres) && fullMeta.genres.length > 0;
      if (hasGenres || fullMeta.ageRating) {
        if (!isKidsSafeTitle(fullMeta)) continue;
      } else if (BLOCKED_KIDS_TEXT_RE.test(`${entry.title || ''}`)) {
        continue;
      }
    }
    seen.add(key);
    out.push(sanitizePublicTitleSummary(entry));
  }
  return out;
}

function collectCachedSiblingSeasons(detail, { kids = false } = {}) {
  const baseSlug = extractSeriesBaseSlug(detail?.slug);
  if (!baseSlug || baseSlug.length < 3) return [];
  const candidates = [];
  for (const item of searchableTitleCatalog.values()) {
    if (isSiblingSeasonSlug(item?.slug, detail.slug, baseSlug)) {
      candidates.push(item);
    }
  }
  const cachedHome = homeCache.get('aggregated:home:v1');
  if (cachedHome && Array.isArray(cachedHome.rails)) {
    for (const rail of cachedHome.rails) {
      for (const item of rail?.items || []) {
        if (isSiblingSeasonSlug(item?.slug, detail.slug, baseSlug)) {
          candidates.push(item);
        }
      }
    }
  }
  if (candidates.length === 0) return [];
  const combined = [detail, ...candidates].map((item) => ({
    slug: item.slug,
    title: item.title,
    seasonNumber: extractSeasonNumberFromSlug(item.slug, baseSlug),
    releaseYear: item.releaseYear ?? null,
    posterUrl: item.posterUrl ?? null,
  }));
  combined.sort((a, b) => a.seasonNumber - b.seasonNumber);
  return sanitizeRelatedSeasonsList(combined, { kids, currentSlug: detail?.slug });
}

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

export async function getTopRatedTitles({ page = 1, limit = 24, kids = false } = {}) {
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;
  const kidsMode = parseKidsFlag(kids);

  if (!env.hasDatabaseUrl) {
    const fetchLimit = kidsMode ? Math.min(safeLimit * 3, 100) : safeLimit;
    const res = await getAggregatedTopRatedTitles({ page: safePage, limit: fetchLimit });
    const rawItems = Array.isArray(res?.items) ? res.items.map(sanitizePublicTitleSummary) : [];
    const filtered = kidsMode ? rawItems.filter(isKidsSafeTitle).slice(0, safeLimit) : rawItems;
    return {
      ...res,
      items: filtered,
      ...(kidsMode ? { total: filtered.length, limit: safeLimit } : {}),
    };
  }

  const offset = (safePage - 1) * safeLimit;
  const kidsClause = kidsMode ? ` AND ${buildPostgresKidsSafeSqlCondition('t')}` : '';
  const [countResult, itemsResult] = await Promise.all([
    query(
      `SELECT count(*)::int AS total
       FROM movie.titles t
       WHERE t.status = 'published'${kidsClause}`
    ),
    query(
      `${TITLE_SUMMARY_SELECT}
       FROM movie.titles t
       WHERE t.status = 'published'${kidsClause}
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

  const mapped = itemsResult.rows.map(mapTitleSummaryRow).map(sanitizePublicTitleSummary);
  const items = kidsMode ? mapped.filter(isKidsSafeTitle) : mapped;

  return {
    items,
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

  const updates = sanitized.map((entry) => {
    const latestEpisodeCurrent = bySlug.get(entry.slug) ?? null;
    return {
      slug: entry.slug,
      latestEpisodeCurrent,
      hasNewEpisode: hasEpisodeProgressed(entry.knownEpisodeCurrent, latestEpisodeCurrent),
    };
  });

  return { updates, items: updates };
}

export async function listLatestTitles({
  source = 'all',
  category = 'latest',
  page = 1,
  limit = 24,
  kids = false,
} = {}) {
  const kidsMode = parseKidsFlag(kids);
  if (category === 'top-rated') {
    return getTopRatedTitles({ page, limit, kids: kidsMode });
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
    const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;
    const fetchLimit = kidsMode ? Math.min(safeLimit * 3, 100) : safeLimit;
    const res = await getAggregatedLatestTitles({ source, category, page, limit: fetchLimit });
    const rawItems = Array.isArray(res?.items) ? res.items.map(sanitizePublicTitleSummary) : [];
    const items = kidsMode ? rawItems.filter(isKidsSafeTitle).slice(0, safeLimit) : rawItems;
    return {
      ...res,
      items,
      ...(kidsMode ? { total: items.length, limit: safeLimit } : {}),
    };
  }

  const mappedType = category === 'movies' ? 'movie' : category === 'series' ? 'series' : undefined;
  return listTitles({ type: mappedType, page, limit, kids: kidsMode });
}

async function loadHomeCatalogFromPostgres() {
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

export async function getHomeCatalog({ forceRefresh = false, kids = false } = {}) {
  const kidsMode = parseKidsFlag(kids);

  if (!env.hasDatabaseUrl) {
    const home = sanitizePublicHomeCatalog(await getAggregatedHomeCatalog({ forceRefresh }));
    return kidsMode ? filterHomeCatalogForKids(home) : home;
  }

  if (!forceRefresh) {
    try {
      const cached = await getJson(HOME_CACHE_KEY);
      if (cached) {
        const sanitized = sanitizePublicHomeCatalog(cached);
        return kidsMode ? filterHomeCatalogForKids(sanitized) : sanitized;
      }
    } catch {
      // Proceed directly to PostgreSQL when Redis cache is unavailable
    }
  }

  let payload;
  if (!forceRefresh && homeDbInFlight) {
    payload = await homeDbInFlight;
  } else {
    const inflight = loadHomeCatalogFromPostgres().finally(() => {
      if (homeDbInFlight === inflight) {
        homeDbInFlight = null;
      }
    });
    homeDbInFlight = inflight;
    payload = await inflight;
  }

  return kidsMode ? filterHomeCatalogForKids(payload) : payload;
}

export async function listTitles({ type, genre, country, year, page = 1, limit = 20, kids = false }) {
  let parsedYear;
  if (year !== undefined) {
    if (!Number.isInteger(year) || year < 1888 || year > 2100) {
      throw new HttpError(400, 'Invalid year filter');
    }
    parsedYear = year;
  }

  const kidsMode = parseKidsFlag(kids);
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 20;

  if (kidsMode && genre && isBlockedKidsGenre(genre)) {
    return { items: [], total: 0, page: safePage, limit: safeLimit };
  }

  if (!env.hasDatabaseUrl) {
    const fetchLimit = kidsMode ? Math.min(safeLimit * 3, 100) : safeLimit;
    const res = await searchAggregatedTitles({
      type,
      genre,
      country,
      year: parsedYear,
      page: safePage,
      limit: fetchLimit,
    });
    const rawItems = Array.isArray(res?.items) ? res.items.map(sanitizePublicTitleSummary) : [];
    const items = kidsMode ? rawItems.filter(isKidsSafeTitle).slice(0, safeLimit) : rawItems;
    return {
      ...res,
      items,
      ...(kidsMode ? { total: items.length, limit: safeLimit } : {}),
    };
  }

  const offset = (safePage - 1) * safeLimit;

  const conditions = [`t.status = 'published'`];
  const params = [];

  if (kidsMode) {
    conditions.push(buildPostgresKidsSafeSqlCondition('t'));
  }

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

  const mapped = itemsResult.rows.map(mapTitleSummaryRow).map(sanitizePublicTitleSummary);
  const items = kidsMode ? mapped.filter(isKidsSafeTitle) : mapped;

  return {
    items,
    total: countResult.rows[0]?.total ?? 0,
    page: safePage,
    limit: safeLimit,
  };
}

export async function getTitleBySlug(slug, { kids = false } = {}) {
  const kidsMode = parseKidsFlag(kids);

  if (!env.hasDatabaseUrl) {
    const rawDetail = await getAggregatedTitleBySlug(slug);
    const detail = sanitizePublicTitleDetail(rawDetail);
    cacheCatalogCreditsFromDetail(detail);
    if (kidsMode && !isKidsSafeTitle(detail)) {
      throw new HttpError(403, 'Nội dung không phù hợp với chế độ Trẻ em', 'KidsModeRestricted');
    }
    const forwardedSeasons = Array.isArray(rawDetail?.relatedSeasons)
      ? sanitizeRelatedSeasonsList(rawDetail.relatedSeasons, { kids: kidsMode, currentSlug: detail.slug })
      : collectCachedSiblingSeasons(detail, { kids: kidsMode });
    const relatedTitles = Array.isArray(detail.relatedTitles)
      ? kidsMode
        ? detail.relatedTitles.filter(isKidsSafeTitle)
        : detail.relatedTitles
      : detail.relatedTitles;
    return {
      ...detail,
      ...(relatedTitles !== undefined ? { relatedTitles } : {}),
      relatedSeasons: forwardedSeasons,
    };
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

  const baseSlug = extractSeriesBaseSlug(titleRow.slug);
  const escapedLikePrefix = baseSlug ? `${baseSlug.replace(/[\\%_]/g, '\\$&')}-%` : '';

  const [seasonsResult, episodesResult, creditsResult, relatedResult, siblingSeasonsResult] = await Promise.all([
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
    baseSlug && baseSlug.length >= 3
      ? query(
          `${TITLE_SUMMARY_SELECT}
           FROM movie.titles t
           WHERE t.id <> $1
             AND t.status = 'published'
             AND (t.slug = $2 OR t.slug LIKE $3 ESCAPE '\\')
           ORDER BY t.release_year ASC NULLS LAST, t.slug ASC
           LIMIT 16`,
          [titleRow.id, baseSlug, escapedLikePrefix]
        )
      : Promise.resolve({ rows: [] }),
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

  const creditWriters = creditsResult.rows
    .filter((row) => row.role === 'writer' && typeof row.name === 'string' && row.name.trim())
    .map((row) => row.name.trim());
  const writers = creditWriters.length > 0 ? creditWriters : readMetaStringArray(seoMeta, 'writers');

  const siblingSeasonsRaw = (siblingSeasonsResult.rows || [])
    .map(mapTitleSummaryRow)
    .filter((candidate) => isSiblingSeasonSlug(candidate.slug, titleRow.slug, baseSlug))
    .filter((candidate) => !kidsMode || isKidsSafeTitle(candidate));

  const siblingSeasons =
    siblingSeasonsRaw.length > 0
      ? [summary, ...siblingSeasonsRaw]
          .map((item) => ({
            slug: item.slug,
            title: item.title,
            seasonNumber: extractSeasonNumberFromSlug(item.slug, baseSlug),
            releaseYear: item.releaseYear ?? null,
            posterUrl: item.posterUrl ?? null,
          }))
          .sort((a, b) => a.seasonNumber - b.seasonNumber)
      : [];

  const detailPayload = sanitizePublicTitleDetail({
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
    writers,
    viewCount: readMetaInt(seoMeta, 'viewCount', 'view_count'),
    relatedTitles: relatedResult.rows.map(mapTitleSummaryRow),
    relatedSeasons: sanitizeRelatedSeasonsList(siblingSeasons, { kids: kidsMode, currentSlug: titleRow.slug }),
    seoMeta,
    seasons,
    episodes,
  });

  cacheCatalogCreditsFromDetail(detailPayload);

  if (kidsMode && !isKidsSafeTitle(detailPayload)) {
    throw new HttpError(403, 'Nội dung không phù hợp với chế độ Trẻ em', 'KidsModeRestricted');
  }

  if (kidsMode && Array.isArray(detailPayload.relatedTitles)) {
    detailPayload.relatedTitles = detailPayload.relatedTitles.filter(isKidsSafeTitle);
  }

  return detailPayload;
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

export async function getUpcomingCatalog({ year, month, page = 1, limit = 24, kids = false } = {}) {
  if (year !== undefined && (!Number.isInteger(year) || year < 1888 || year > 2100)) {
    throw new HttpError(400, 'Invalid year filter');
  }
  if (month !== undefined && (!Number.isInteger(month) || month < 1 || month > 12)) {
    throw new HttpError(400, 'Invalid month filter');
  }

  const kidsMode = parseKidsFlag(kids);
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;

  if (!env.hasDatabaseUrl) {
    const res = await getAggregatedUpcomingCatalog({
      year,
      month,
      page: safePage,
      limit: kidsMode ? Math.min(safeLimit * 3, 100) : safeLimit,
    });
    const rawItems = Array.isArray(res?.items) ? res.items.map(sanitizePublicTitleSummary) : [];
    const rawGroups = Array.isArray(res?.groups)
      ? res.groups.map((group) => ({
          ...group,
          items: Array.isArray(group?.items) ? group.items.map(sanitizePublicTitleSummary) : [],
        }))
      : [];
    if (!kidsMode) {
      return { ...res, items: rawItems, groups: rawGroups };
    }
    const kidsGroups = rawGroups
      .map((group) => ({
        ...group,
        items: group.items.filter(isKidsSafeTitle),
      }))
      .filter((group) => group.items.length > 0);
    const kidsItems = rawItems.filter(isKidsSafeTitle).slice(0, safeLimit);
    return {
      ...res,
      items: kidsItems,
      total: kidsGroups.reduce((acc, g) => acc + g.items.length, 0) || kidsItems.length,
      limit: safeLimit,
      groups: kidsGroups,
    };
  }

  const kidsClause = kidsMode ? ` AND ${buildPostgresKidsSafeSqlCondition('t')}` : '';
  const res = await query(
    `${TITLE_SUMMARY_SELECT}
     FROM movie.titles t
     WHERE t.status = 'published'${kidsClause}
       AND (
         lower(coalesce(t.seo_meta->>'isUpcoming', '')) = 'true'
         OR lower(coalesce(t.seo_meta->>'status', '')) = 'upcoming'
         OR coalesce(t.seo_meta->>'episodeCurrent', '') ~* '(sắp\\s*chiếu|trailer)'
       )
     ORDER BY t.release_year DESC NULLS LAST, t.updated_at DESC
     LIMIT 200`
  );

  const pool = res.rows
    .map((row) => ({
      ...mapTitleSummaryRow(row),
      isUpcoming: true,
      status: 'upcoming',
      statusLabel: 'Sắp công chiếu',
    }))
    .filter((item) => !kidsMode || isKidsSafeTitle(item));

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

export async function getReleaseSchedule({ kids = false } = {}) {
  const kidsMode = parseKidsFlag(kids);
  let poolItems = [];
  const upcomingPromise = getUpcomingCatalog({ page: 1, limit: 60, kids: kidsMode }).catch(() => ({
    groups: [],
    total: 0,
    availableYears: [],
    availableMonths: [],
  }));

  if (env.hasDatabaseUrl) {
    const kidsClause = kidsMode ? ` AND ${buildPostgresKidsSafeSqlCondition('t')}` : '';
    const [res, upcomingData] = await Promise.all([
      query(
        `${TITLE_SUMMARY_SELECT}
         FROM movie.titles t
         WHERE t.status = 'published' AND t.type = 'series'${kidsClause}
         ORDER BY t.updated_at DESC
         LIMIT 42`
      ),
      upcomingPromise,
    ]);
    poolItems = res.rows.map(mapTitleSummaryRow).filter((item) => !kidsMode || isKidsSafeTitle(item));
    return buildReleaseSchedulePayload(poolItems, upcomingData, { kids: kidsMode });
  }

  const [seriesPage, animPage, upcomingData] = await Promise.all([
    listLatestTitles({ category: 'series', page: 1, limit: 24, kids: kidsMode }).catch(() => ({ items: [] })),
    listLatestTitles({ category: 'animation', page: 1, limit: 18, kids: kidsMode }).catch(() => ({ items: [] })),
    upcomingPromise,
  ]);
  const seen = new Set();
  for (const item of [...(seriesPage.items || []), ...(animPage.items || [])]) {
    if (item?.slug && !seen.has(item.slug) && (!kidsMode || isKidsSafeTitle(item))) {
      seen.add(item.slug);
      poolItems.push(item);
    }
  }

  return buildReleaseSchedulePayload(poolItems, upcomingData, { kids: kidsMode });
}

function buildReleaseSchedulePayload(poolItems, upcomingData, { kids = false } = {}) {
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

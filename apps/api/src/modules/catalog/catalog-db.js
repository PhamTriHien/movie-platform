import { setJson } from '../../cache/redis.js';
import { HttpError } from '../../common/errors.js';
import { query } from '../../database/db.js';
import {
  homeCache,
  searchableTitleCatalog,
} from '../../integrations/video-provider/aggregator.state.js';
import {
  buildUpcomingGroups,
  canonicalTitleSlug,
  getCachedTitleMeta,
  hasEpisodeProgressed,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import { deterministicUuid } from '../../integrations/video-provider/phimapi.live.js';
import { formatReleaseLabel } from '../../integrations/video-provider/provider-utils.js';
import {
  sanitizePublicHomeCatalog,
  sanitizePublicTitleDetail,
  sanitizePublicTitleSummary,
} from '../../integrations/video-provider/source-normalizer.js';
import {
  BLOCKED_KIDS_TEXT_RE,
  buildPostgresKidsSafeSqlCondition,
  isKidsSafeTitle,
} from './catalog-kids.js';

export const HOME_CACHE_KEY = 'catalog:home:v2';
const HOME_CACHE_TTL_SECONDS = 60;
const MAX_CREDITS_CACHE_ENTRIES = 1000;
const SEASON_SLUG_SUFFIX_RE = /-(?:phan|mua|season|part|s)-?\d+$/i;

export const catalogCreditsCache = new Map();

export function cacheCatalogCreditsFromDetail(detail) {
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

export function extractSeriesBaseSlug(slug) {
  const canonical = canonicalTitleSlug(slug || '');
  if (!canonical) return '';
  const stripped = canonical.replace(SEASON_SLUG_SUFFIX_RE, '').trim();
  return stripped.length >= 3 ? stripped : canonical;
}

export function isSiblingSeasonSlug(candidateSlug, targetSlug, baseSlug) {
  if (!candidateSlug || !baseSlug) return false;
  const candCanon = canonicalTitleSlug(candidateSlug);
  const targetCanon = canonicalTitleSlug(targetSlug);
  if (!candCanon || candCanon === targetCanon) return false;
  if (candCanon === baseSlug) return true;
  if (!candCanon.startsWith(`${baseSlug}-`)) return false;
  const remainder = candCanon.slice(baseSlug.length + 1);
  return /^(?:(?:phan|mua|season|part|s)-?)?\d+$/i.test(remainder);
}

export function extractSeasonNumberFromSlug(slug, baseSlug) {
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

export function sanitizeRelatedSeasonsList(rawList, { kids = false, currentSlug = null } = {}) {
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

export function collectCachedSiblingSeasons(detail, { kids = false } = {}) {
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

export function readMetaString(meta, ...keys) {
  if (!meta || typeof meta !== 'object') return null;
  for (const key of keys) {
    const value = meta[key];
    if (typeof value === 'string' && value.trim()) {
      return value.trim();
    }
  }
  return null;
}

export function readMetaInt(meta, ...keys) {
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

export function readMetaBool(meta, ...keys) {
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

export function readMetaStringArray(meta, ...keys) {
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

export function readValidHttpUrl(rawUrl) {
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

export const TITLE_SUMMARY_SELECT = `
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

export async function getTopRatedTitlesFromPostgres({ safePage, safeLimit, kidsMode }) {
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

export async function loadHomeCatalogFromPostgres() {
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

export async function listTitlesFromPostgres({
  type,
  genre,
  country,
  parsedYear,
  safePage,
  safeLimit,
  kidsMode,
}) {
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
  const itemParams = [...params, safeLimit, offset];

  const [countResult, itemsResult] = await Promise.all([
    query(
      `SELECT count(*)::int AS total
       FROM movie.titles t
       WHERE ${whereClause}`,
      params
    ),
    query(
      `${TITLE_SUMMARY_SELECT}
       FROM movie.titles t
       WHERE ${whereClause}
       ORDER BY t.release_year DESC NULLS LAST, t.created_at DESC
       LIMIT $${itemParams.length - 1}
       OFFSET $${itemParams.length}`,
      itemParams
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

export async function getTitleBySlugFromPostgres(slug, { kidsMode = false } = {}) {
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

  const summary = mapTitleSummaryRow(titleRow);
  if (kidsMode && !isKidsSafeTitle(summary)) {
    throw new HttpError(403, 'Nội dung không phù hợp với chế độ Trẻ em', 'KidsModeRestricted');
  }

  const baseSlug = extractSeriesBaseSlug(titleRow.slug);
  const escapedLikePrefix = baseSlug ? `${baseSlug.replace(/[\\%_]/g, '\\$&')}-%` : '';
  const kidsClause = kidsMode ? ` AND ${buildPostgresKidsSafeSqlCondition('t')}` : '';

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
         AND t.status = 'published'${kidsClause}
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
             AND t.status = 'published'${kidsClause}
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

export async function getSitemapEntriesFromPostgres() {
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

export async function getWatchlistUpdatesFromPostgres(sanitized) {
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

export async function getUpcomingCatalogFromPostgres({ year, month, safePage, safeLimit, kidsMode }) {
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

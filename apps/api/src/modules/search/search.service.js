import { Meilisearch } from 'meilisearch';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { searchAggregatedTitles } from '../../integrations/video-provider/multi-source.aggregator.js';
import { sanitizePublicTitleSummary } from '../../integrations/video-provider/source-normalizer.js';
import { mapTitleSummaryRow } from '../catalog/catalog.service.js';

const VALID_SORTS = new Set(['latest', 'rating', 'year']);
const VALID_CATEGORIES = new Set([
  'latest',
  'top-rated',
  'theaters',
  'vietnam',
  'international',
  'upcoming',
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

let meiliClient = null;

function getMeiliClient() {
  if (!env.meilisearchHost) {
    return null;
  }
  if (!meiliClient) {
    meiliClient = new Meilisearch({
      host: env.meilisearchHost,
      apiKey: env.meilisearchApiKey || undefined,
    });
  }
  return meiliClient;
}

export async function pingMeilisearch() {
  const client = getMeiliClient();
  if (!client) {
    return false;
  }
  try {
    const health = await client.health();
    return health?.status === 'available';
  } catch {
    return false;
  }
}

function escapeMeiliFilterValue(value) {
  return String(value).replace(/\\/g, '\\\\').replace(/"/g, '\\"');
}

async function searchWithMeilisearch({ q, type, genre, country, year, sort, page, limit }) {
  const client = getMeiliClient();
  if (!client) return null;

  const filterParts = [`status = "published"`];
  if (type) filterParts.push(`type = "${escapeMeiliFilterValue(type)}"`);
  if (genre) filterParts.push(`genreSlugs = "${escapeMeiliFilterValue(genre)}"`);
  if (country) filterParts.push(`countryCode = "${escapeMeiliFilterValue(country)}"`);
  if (year !== undefined) filterParts.push(`releaseYear = ${year}`);

  const searchOptions = {
    filter: filterParts.join(' AND '),
    limit,
    offset: (page - 1) * limit,
  };
  if (sort === 'rating') {
    searchOptions.sort = ['rating:desc', 'releaseYear:desc'];
  } else if (sort === 'year') {
    searchOptions.sort = ['releaseYear:desc'];
  } else if (sort === 'latest' && !q) {
    searchOptions.sort = ['releaseYear:desc'];
  }

  const index = client.index('titles');
  const result = await index.search(q || '', searchOptions);

  const hits = Array.isArray(result.hits) ? result.hits : [];
  const total = typeof result.estimatedTotalHits === 'number'
    ? result.estimatedTotalHits
    : typeof result.totalHits === 'number'
      ? result.totalHits
      : hits.length;

  return {
    items: hits.map((hit) => ({
      id: hit.id,
      slug: hit.slug,
      type: hit.type,
      title: hit.title,
      originalTitle: hit.originalTitle ?? null,
      synopsis: hit.synopsis ?? null,
      releaseYear: hit.releaseYear ?? null,
      countryCode: hit.countryCode ?? null,
      countryName: hit.countryName ?? null,
      ageRating: hit.ageRating ?? null,
      posterUrl: hit.posterUrl ?? null,
      backdropUrl: hit.backdropUrl ?? null,
      quality: hit.quality ?? null,
      lang: hit.lang ?? null,
      episodeCurrent: hit.episodeCurrent ?? null,
      rating: hit.rating ?? null,
      drmProtected: Boolean(hit.drmProtected),
      genres: Array.isArray(hit.genres) ? hit.genres : [],
    })),
    total,
    page,
    limit,
  };
}

function getPostgresOrderClause(sort, hasQuery) {
  if (sort === 'rating') {
    return `CASE WHEN (t.seo_meta->>'rating') ~ '^[0-9]+(\\.[0-9]+)?$' THEN (t.seo_meta->>'rating')::numeric ELSE NULL END DESC NULLS LAST, t.release_year DESC NULLS LAST, t.created_at DESC`;
  }
  if (sort === 'year') {
    return `t.release_year DESC NULLS LAST, t.created_at DESC`;
  }
  if (!hasQuery) {
    return `t.created_at DESC, t.release_year DESC NULLS LAST`;
  }
  return `rank_score DESC, t.release_year DESC NULLS LAST, t.created_at DESC`;
}

function buildPostgresCategoryClause(category) {
  switch (category) {
    case 'upcoming':
      return `t.seo_meta->>'isUpcoming' = 'true'`;
    case 'theaters':
      return `t.seo_meta->>'isTheatrical' = 'true'`;
    case 'vietnam':
      return `t.country_code = 'viet-nam'`;
    case 'international':
      return `(t.country_code IS NOT NULL AND t.country_code <> '' AND t.country_code <> 'viet-nam')`;
    case 'movies':
      return `t.type = 'movie'`;
    case 'series':
      return `t.type = 'series'`;
    case 'animation':
      return `EXISTS (
        SELECT 1
        FROM movie.title_genres tg
        JOIN movie.genres g ON g.id = tg.genre_id
        WHERE tg.title_id = t.id AND g.slug = 'hoat-hinh'
      )`;
    case 'archive':
      return `t.external_source = 'archive'`;
    case 'ultra-hd':
      return `coalesce(t.seo_meta->>'quality', '') ~* '\\y(4k|uhd|2k)\\y'`;
    case 'china':
      return `t.country_code = 'trung-quoc'`;
    case 'asia':
      return `t.country_code = ANY(ARRAY['trung-quoc', 'han-quoc', 'nhat-ban', 'thai-lan', 'dai-loan', 'hong-kong', 'an-do'])`;
    case 'ai':
      return `(t.external_source = 'ai' OR t.slug LIKE 'ai:%' OR EXISTS (
        SELECT 1
        FROM movie.title_genres tg
        JOIN movie.genres g ON g.id = tg.genre_id
        WHERE tg.title_id = t.id AND g.slug = 'phim-ai'
      ))`;
    case 'indie':
      return `(t.external_source IN ('peertube', 'dailymotion', 'youtube', 'odysee', 'vimeo') OR t.slug ~ '^(pt|dm|yt|od|vm):')`;
    default:
      return 'TRUE';
  }
}

async function searchWithPostgres({ q, type, genre, country, year, category, sort, page, limit }) {
  const offset = (page - 1) * limit;
  const hasQuery = Boolean(typeof q === 'string' && q.trim());
  const categoryClause = buildPostgresCategoryClause(category);
  const effectiveSort = category === 'top-rated' && sort === 'latest' && !hasQuery ? 'rating' : sort;

  const countResult = await query(
    `WITH normalized AS (
       SELECT trim(movie.immutable_unaccent(coalesce($1, ''))) AS q
     )
     SELECT count(*)::int AS total
     FROM movie.titles t
     CROSS JOIN normalized n
     WHERE t.status = 'published'
       AND ${categoryClause}
       AND ($2::text IS NULL OR t.type = $2)
       AND ($4::int IS NULL OR t.release_year = $4)
       AND ($5::text IS NULL OR t.country_code = $5)
       AND (
         $3::text IS NULL
         OR EXISTS (
           SELECT 1
           FROM movie.title_genres tg
           JOIN movie.genres g ON g.id = tg.genre_id
           WHERE tg.title_id = t.id AND g.slug = $3
         )
       )
       AND (
         n.q = ''
         OR t.search_text ILIKE '%' || n.q || '%'
         OR extensions.similarity(t.search_text, n.q) > 0.15
       )`,
    [q || '', type || null, genre || null, year ?? null, country || null]
  );

  const useDirectSortedQuery = Boolean(country || category) || effectiveSort !== 'latest' || !hasQuery;
  const orderClause = getPostgresOrderClause(effectiveSort, hasQuery);

  const searchResult = useDirectSortedQuery
    ? await query(
        `WITH normalized AS (
           SELECT trim(movie.immutable_unaccent(coalesce($1, ''))) AS q
         ),
         hits AS (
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
             t.created_at,
             CASE
               WHEN n.q = '' THEN 1.0::real
               ELSE extensions.similarity(t.search_text, n.q)
             END AS rank_score
           FROM movie.titles t
           CROSS JOIN normalized n
           WHERE t.status = 'published'
             AND ${categoryClause}
             AND ($2::text IS NULL OR t.type = $2)
             AND ($4::int IS NULL OR t.release_year = $4)
             AND ($5::text IS NULL OR t.country_code = $5)
             AND (
               $3::text IS NULL
               OR EXISTS (
                 SELECT 1
                 FROM movie.title_genres tg
                 JOIN movie.genres g ON g.id = tg.genre_id
                 WHERE tg.title_id = t.id AND g.slug = $3
               )
             )
             AND (
               n.q = ''
               OR t.search_text ILIKE '%' || n.q || '%'
               OR extensions.similarity(t.search_text, n.q) > 0.15
             )
           ORDER BY ${orderClause}
           LIMIT $6
           OFFSET $7
         )
         SELECT
           h.id,
           h.slug,
           h.type,
           h.title,
           h.original_title,
           h.synopsis,
           h.release_year,
           h.country_code,
           h.age_rating,
           h.poster_url,
           h.backdrop_url,
           h.seo_meta,
           EXISTS (
             SELECT 1
             FROM movie.episodes e
             JOIN movie.media_assets ma ON ma.episode_id = e.id
             WHERE e.title_id = h.id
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
               WHERE tg.title_id = h.id
             ),
             '[]'::jsonb
           ) AS genres
         FROM hits h
         JOIN movie.titles t ON t.id = h.id
         ORDER BY ${orderClause}`,
        [q || '', type || null, genre || null, year ?? null, country || null, limit, offset]
      )
    : await query(
        `WITH hits AS (
           SELECT *
           FROM movie.search_titles($1, $2, $3, $4, $5, $6)
         )
         SELECT
           h.id,
           h.slug,
           h.type,
           h.title,
           h.original_title,
           h.synopsis,
           h.release_year,
           h.country_code,
           h.age_rating,
           h.poster_url,
           h.backdrop_url,
           t.seo_meta,
           EXISTS (
             SELECT 1
             FROM movie.episodes e
             JOIN movie.media_assets ma ON ma.episode_id = e.id
             WHERE e.title_id = h.id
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
               WHERE tg.title_id = h.id
             ),
             '[]'::jsonb
           ) AS genres
         FROM hits h
         LEFT JOIN movie.titles t ON t.id = h.id
         ORDER BY h.rank_score DESC, h.release_year DESC NULLS LAST`,
        [q || '', type || null, genre || null, year ?? null, limit, offset]
      );

  return {
    items: searchResult.rows.map(mapTitleSummaryRow),
    total: countResult.rows[0]?.total ?? 0,
    page,
    limit,
  };
}

export async function searchTitles({
  q,
  type,
  genre,
  country,
  year,
  source = 'all',
  category,
  sort = 'latest',
  page = 1,
  limit = 20,
}) {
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
  const cleanCountry = typeof country === 'string' && country.trim() ? country.trim() : undefined;

  let result;
  if (!env.hasDatabaseUrl || (source && source !== 'all')) {
    result = await searchAggregatedTitles({
      q,
      type,
      genre,
      country: cleanCountry,
      year: parsedYear,
      source,
      category: cleanCategory,
      sort: cleanSort,
      page: safePage,
      limit: safeLimit,
    });
  } else if (env.meilisearchHost && (!cleanCategory || cleanCategory === 'latest')) {
    try {
      result = await searchWithMeilisearch({
        q,
        type,
        genre,
        country: cleanCountry,
        year: parsedYear,
        sort: cleanSort,
        page: safePage,
        limit: safeLimit,
      });
    } catch {
      // Fallback to PostgreSQL pg_trgm search when Meilisearch index is unavailable
    }
  }

  if (!result) {
    result = await searchWithPostgres({
      q,
      type,
      genre,
      country: cleanCountry,
      year: parsedYear,
      category: cleanCategory,
      sort: cleanSort,
      page: safePage,
      limit: safeLimit,
    });
  }

  return {
    ...result,
    items: Array.isArray(result?.items) ? result.items.map(sanitizePublicTitleSummary) : [],
  };
}

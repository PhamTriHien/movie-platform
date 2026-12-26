import { Meilisearch } from 'meilisearch';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import {
  homeCache,
  searchableTitleCatalog,
} from '../../integrations/video-provider/aggregator.state.js';
import {
  getCachedSearchSuggestionsPool,
  searchAggregatedTitles,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import {
  damerauLevenshteinBounded,
  matchTokenFuzzy,
  normalizeSearchText,
} from '../../integrations/video-provider/provider-utils.js';
import { sanitizePublicTitleSummary } from '../../integrations/video-provider/source-normalizer.js';
import {
  buildPostgresKidsSafeSqlCondition,
  isBlockedKidsGenre,
  isKidsSafeTitle,
  mapTitleSummaryRow,
  parseKidsFlag,
} from '../catalog/catalog.service.js';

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
let meiliClientHost = '';
const DB_SUGGESTIONS_CACHE_TTL_MS = 60 * 1000;
let dbSuggestionsPoolCache = null;
let dbKidsSuggestionsPoolCache = null;

function getMeiliClient() {
  if (!env.meilisearchHost) {
    return null;
  }
  if (!meiliClient || meiliClientHost !== env.meilisearchHost) {
    meiliClientHost = env.meilisearchHost;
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

function buildMeilisearchCategoryConfig(category, { type, sort, hasQuery }) {
  const filters = [];
  let effectiveSort = sort;
  let impossible = false;

  switch (category) {
    case 'latest':
    case undefined:
      break;
    case 'top-rated':
      if (sort === 'latest' && !hasQuery) {
        effectiveSort = 'rating';
      }
      break;
    case 'movies':
      if (type === 'series') {
        impossible = true;
      } else {
        filters.push('type = "movie"');
      }
      break;
    case 'series':
      if (type === 'movie') {
        impossible = true;
      } else {
        filters.push('type = "series"');
      }
      break;
    case 'vietnam':
      filters.push('countryCode = "viet-nam"');
      break;
    case 'international':
      filters.push('countryCode != "viet-nam"');
      break;
    case 'china':
      filters.push('countryCode = "trung-quoc"');
      break;
    case 'asia':
      filters.push(
        'countryCode IN ["trung-quoc", "han-quoc", "nhat-ban", "thai-lan", "dai-loan", "hong-kong", "an-do"]'
      );
      break;
    case 'animation':
      filters.push('genreSlugs = "hoat-hinh"');
      break;
    case 'tv-shows':
      filters.push('genreSlugs = "tv-shows"');
      break;
    case 'theaters':
      filters.push('isTheatrical = true');
      break;
    case 'upcoming':
      filters.push('isUpcoming = true');
      break;
    case 'ultra-hd':
      filters.push('quality IN ["4K", "UHD", "2K"]');
      break;
    case 'ai':
      filters.push('genreSlugs = "phim-ai"');
      break;
    case 'archive':
      filters.push('externalSource = "archive"');
      break;
    case 'indie':
      filters.push('externalSource IN ["peertube", "dailymotion", "youtube", "odysee", "vimeo"]');
      break;
    default:
      break;
  }

  return { filters, effectiveSort, impossible };
}

async function searchWithMeilisearch({ q, type, genre, country, year, category, sort, page, limit, kids = false }) {
  const client = getMeiliClient();
  if (!client) return null;

  const hasQuery = Boolean(typeof q === 'string' && q.trim());
  const categoryConfig = buildMeilisearchCategoryConfig(category, { type, sort, hasQuery });
  if (categoryConfig.impossible) {
    return { items: [], total: 0, page, limit };
  }

  const filterParts = [`status = "published"`];
  if (type) filterParts.push(`type = "${escapeMeiliFilterValue(type)}"`);
  if (genre) filterParts.push(`genreSlugs = "${escapeMeiliFilterValue(genre)}"`);
  if (country) filterParts.push(`countryCode = "${escapeMeiliFilterValue(country)}"`);
  if (year !== undefined) filterParts.push(`releaseYear = ${year}`);
  for (const extra of categoryConfig.filters) {
    if (!filterParts.includes(extra)) {
      filterParts.push(extra);
    }
  }

  const effectiveSort = categoryConfig.effectiveSort;
  const fetchLimit = kids ? Math.min(limit * 3, 100) : limit;
  const searchOptions = {
    filter: filterParts.join(' AND '),
    limit: fetchLimit,
    offset: (page - 1) * limit,
  };
  if (effectiveSort === 'rating') {
    searchOptions.sort = ['rating:desc', 'releaseYear:desc'];
  } else if (effectiveSort === 'year') {
    searchOptions.sort = ['releaseYear:desc'];
  } else if (effectiveSort === 'latest' && !hasQuery) {
    searchOptions.sort = ['releaseYear:desc'];
  }

  const index = client.index('titles');
  const result = await index.search(q || '', searchOptions);

  const hits = Array.isArray(result.hits) ? result.hits : [];
  const mappedItems = hits.map((hit) => ({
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
  }));
  const filteredItems = kids ? mappedItems.filter(isKidsSafeTitle).slice(0, limit) : mappedItems;
  const total = kids
    ? filteredItems.length
    : typeof result.estimatedTotalHits === 'number'
      ? result.estimatedTotalHits
      : typeof result.totalHits === 'number'
        ? result.totalHits
        : hits.length;

  return {
    items: filteredItems,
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

function isWordSimilarityUnavailableError(err) {
  if (!err) return false;
  if (err.code === '42883') return true;
  return /word_similarity/i.test(String(err.message || ''));
}

async function runPostgresSearchQueries({
  q,
  type,
  genre,
  country,
  year,
  categoryClause,
  orderClause,
  limit,
  offset,
  useWordSimilarity,
  kids = false,
}) {
  const similarityCondition = useWordSimilarity
    ? `extensions.word_similarity(n.q, t.search_text) > 0.3`
    : `extensions.similarity(t.search_text, n.q) > 0.15`;
  const rankExpr = useWordSimilarity
    ? `GREATEST(extensions.word_similarity(n.q, t.search_text), extensions.similarity(t.search_text, n.q))`
    : `extensions.similarity(t.search_text, n.q)`;
  const kidsClause = kids ? ` AND ${buildPostgresKidsSafeSqlCondition('t')}` : '';

  const countResult = await query(
    `WITH normalized AS (
       SELECT trim(movie.immutable_unaccent(coalesce($1, ''))) AS q
     )
     SELECT count(*)::int AS total
     FROM movie.titles t
     CROSS JOIN normalized n
     WHERE t.status = 'published'
       AND ${categoryClause}${kidsClause}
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
         OR ${similarityCondition}
       )`,
    [q || '', type || null, genre || null, year ?? null, country || null]
  );

  const searchResult = await query(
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
           ELSE ${rankExpr}
         END AS rank_score
       FROM movie.titles t
       CROSS JOIN normalized n
       WHERE t.status = 'published'
         AND ${categoryClause}${kidsClause}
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
           OR ${similarityCondition}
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
  );

  const mapped = searchResult.rows.map(mapTitleSummaryRow);
  return {
    items: kids ? mapped.filter(isKidsSafeTitle) : mapped,
    total: countResult.rows[0]?.total ?? 0,
  };
}

async function searchWithPostgres({ q, type, genre, country, year, category, sort, page, limit, kids = false }) {
  const offset = (page - 1) * limit;
  const hasQuery = Boolean(typeof q === 'string' && q.trim());
  const categoryClause = buildPostgresCategoryClause(category);
  const effectiveSort = category === 'top-rated' && sort === 'latest' && !hasQuery ? 'rating' : sort;
  const orderClause = getPostgresOrderClause(effectiveSort, hasQuery);

  let rowsResult;
  try {
    rowsResult = await runPostgresSearchQueries({
      q,
      type,
      genre,
      country,
      year,
      categoryClause,
      orderClause,
      limit,
      offset,
      useWordSimilarity: true,
      kids,
    });
  } catch (err) {
    if (!isWordSimilarityUnavailableError(err)) {
      throw err;
    }
    rowsResult = await runPostgresSearchQueries({
      q,
      type,
      genre,
      country,
      year,
      categoryClause,
      orderClause,
      limit,
      offset,
      useWordSimilarity: false,
      kids,
    });
  }

  return {
    items: rowsResult.items,
    total: rowsResult.total,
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
  kids = false,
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
  const kidsMode = parseKidsFlag(kids);

  if (kidsMode && genre && isBlockedKidsGenre(genre)) {
    return { items: [], total: 0, page: safePage, limit: safeLimit };
  }

  let result;
  if (!env.hasDatabaseUrl || (source && source !== 'all')) {
    const fetchLimit = kidsMode ? Math.min(safeLimit * 3, 100) : safeLimit;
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
      limit: fetchLimit,
    });
  } else if (env.meilisearchHost) {
    try {
      result = await searchWithMeilisearch({
        q,
        type,
        genre,
        country: cleanCountry,
        year: parsedYear,
        category: cleanCategory,
        sort: cleanSort,
        page: safePage,
        limit: safeLimit,
        kids: kidsMode,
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
      kids: kidsMode,
    });
  }

  const sanitizedItems = Array.isArray(result?.items)
    ? result.items.map(sanitizePublicTitleSummary)
    : [];
  const finalItems = kidsMode ? sanitizedItems.filter(isKidsSafeTitle).slice(0, safeLimit) : sanitizedItems;

  return {
    ...result,
    items: finalItems,
    ...(kidsMode ? { total: finalItems.length, limit: safeLimit } : {}),
  };
}

function getCachedKidsSuggestionsPool() {
  const trending = [];
  const candidates = [];
  const seenAll = new Set();
  const seenTrending = new Set();

  const pushItem = (item, isTrending = false) => {
    if (!item || typeof item !== 'object' || !isKidsSafeTitle(item)) return;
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

async function getDbSuggestionPool(rawQuery, { kids = false } = {}) {
  const now = Date.now();
  const activeCache = kids ? dbKidsSuggestionsPoolCache : dbSuggestionsPoolCache;
  let basePool = activeCache && activeCache.expiresAt > now ? activeCache.value : null;
  const kidsClause = kids ? ` AND ${buildPostgresKidsSafeSqlCondition('t')}` : '';

  if (!basePool) {
    try {
      const res = await query(
        `SELECT t.title, t.original_title,
                CASE
                  WHEN (t.seo_meta->>'rating') ~ '^[0-9]+(\\.[0-9]+)?$' THEN (t.seo_meta->>'rating')::real
                  ELSE 0::real
                END AS rating
         FROM movie.titles t
         WHERE t.status = 'published'${kidsClause}
         ORDER BY rating DESC NULLS LAST, t.release_year DESC NULLS LAST, t.created_at DESC
         LIMIT 200`
      );
      const candidates = [];
      const trending = [];
      const seen = new Set();
      for (const row of res.rows) {
        const title = typeof row?.title === 'string' ? row.title.trim() : '';
        if (!title) continue;
        const key = normalizeSearchText(title) || title.toLowerCase();
        if (seen.has(key)) continue;
        seen.add(key);
        candidates.push({
          title,
          originalTitle: typeof row?.original_title === 'string' ? row.original_title.trim() : '',
          rating: Number(row?.rating) || 0,
        });
        if (trending.length < 20) {
          trending.push(title);
        }
      }
      basePool = { candidates, trending };
      if (kids) {
        dbKidsSuggestionsPoolCache = { value: basePool, expiresAt: now + DB_SUGGESTIONS_CACHE_TTL_MS };
      } else {
        dbSuggestionsPoolCache = { value: basePool, expiresAt: now + DB_SUGGESTIONS_CACHE_TTL_MS };
      }
    } catch {
      basePool = { candidates: [], trending: [] };
    }
  }

  if (!rawQuery) {
    return basePool;
  }

  try {
    const queryRes = await query(
      `WITH normalized AS (
         SELECT trim(movie.immutable_unaccent(coalesce($1, ''))) AS q
       )
       SELECT t.title, t.original_title,
              CASE
                WHEN (t.seo_meta->>'rating') ~ '^[0-9]+(\\.[0-9]+)?$' THEN (t.seo_meta->>'rating')::real
                ELSE 0::real
              END AS rating
       FROM movie.titles t
       CROSS JOIN normalized n
       WHERE t.status = 'published'${kidsClause}
         AND n.q <> ''
         AND (
           t.search_text ILIKE '%' || n.q || '%'
           OR extensions.word_similarity(n.q, t.search_text) > 0.25
         )
       ORDER BY extensions.word_similarity(n.q, t.search_text) DESC, t.release_year DESC NULLS LAST
       LIMIT 25`,
      [rawQuery]
    );
    const merged = [...basePool.candidates];
    const seen = new Set(merged.map((c) => normalizeSearchText(c.title) || c.title.toLowerCase()));
    for (const row of queryRes.rows) {
      const title = typeof row?.title === 'string' ? row.title.trim() : '';
      if (!title) continue;
      const key = normalizeSearchText(title) || title.toLowerCase();
      if (seen.has(key)) continue;
      seen.add(key);
      merged.push({
        title,
        originalTitle: typeof row?.original_title === 'string' ? row.original_title.trim() : '',
        rating: Number(row?.rating) || 0,
      });
    }
    return { candidates: merged, trending: basePool.trending };
  } catch {
    return basePool;
  }
}

function scoreSuggestionCandidate(candidate, normQuery, queryTokens) {
  const normTitle = normalizeSearchText(candidate.title);
  const normOrig = normalizeSearchText(candidate.originalTitle);
  if (!normTitle && !normOrig) return null;

  if (normTitle === normQuery || (normOrig && normOrig === normQuery)) {
    return { score: 100, isDirect: true, editDistance: 0 };
  }
  if (normTitle.startsWith(normQuery)) {
    return { score: 88, isDirect: true, editDistance: 0 };
  }
  if (normOrig && normOrig.startsWith(normQuery)) {
    return { score: 78, isDirect: true, editDistance: 0 };
  }
  if (normTitle.includes(normQuery)) {
    return { score: 68, isDirect: true, editDistance: 0 };
  }
  if (normOrig && normOrig.includes(normQuery)) {
    return { score: 58, isDirect: true, editDistance: 0 };
  }

  if (queryTokens.length === 0) {
    return null;
  }

  const titleTokens = normTitle ? normTitle.split(' ').filter(Boolean) : [];
  const origTokens = normOrig ? normOrig.split(' ').filter(Boolean) : [];

  const evaluateAgainst = (normText, targetTokens, baseDirect, baseFuzzy) => {
    if (!normText || targetTokens.length === 0) return null;
    const tokenSet = new Set(targetTokens);
    let exactHits = 0;
    let fuzzyHits = 0;
    let totalDist = 0;
    for (let i = 0; i < queryTokens.length; i += 1) {
      const tok = queryTokens[i];
      const isLastToken = i === queryTokens.length - 1;
      const isExactWord = tokenSet.has(tok);
      const isValidLastPrefix = isLastToken && targetTokens.some((t) => t.startsWith(tok));
      if (isExactWord || isValidLastPrefix) {
        exactHits += 1;
        continue;
      }
      const res = matchTokenFuzzy(tok, targetTokens, '');
      if (res.matched && !res.exact) {
        fuzzyHits += 1;
        totalDist += res.distance;
      } else if (res.matched && res.exact) {
        const bestPrefixEdit = targetTokens.reduce((minD, hTok) => {
          if (!hTok.includes(tok)) return minD;
          return Math.min(minD, Math.abs(hTok.length - tok.length));
        }, 1);
        fuzzyHits += 1;
        totalDist += Math.max(1, bestPrefixEdit);
      }
    }
    if (exactHits === queryTokens.length) {
      return { score: baseDirect, isDirect: true, editDistance: 0 };
    }
    if (exactHits + fuzzyHits === queryTokens.length && fuzzyHits > 0) {
      return {
        score: Math.max(12, baseFuzzy - Math.min(18, totalDist * 5)),
        isDirect: false,
        editDistance: totalDist,
      };
    }
    if (queryTokens.length === 1 && normQuery.length >= 5) {
      const compactTitle = normText.replace(/\s+/g, '');
      const compactQ = normQuery.replace(/\s+/g, '');
      const wholeDist = damerauLevenshteinBounded(
        compactQ,
        compactTitle.slice(0, compactQ.length + 2),
        2
      );
      if (wholeDist <= 2) {
        return {
          score: Math.max(10, baseFuzzy - wholeDist * 6),
          isDirect: false,
          editDistance: wholeDist,
        };
      }
    }
    return null;
  };

  const titleMatch = evaluateAgainst(normTitle, titleTokens, 50, 36);
  const origMatch = evaluateAgainst(normOrig, origTokens, 44, 30);
  if (titleMatch && origMatch) {
    return titleMatch.score >= origMatch.score ? titleMatch : origMatch;
  }
  return titleMatch || origMatch;
}

export async function getSearchSuggestions({ q = '', limit = 8, kids = false } = {}) {
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 20) : 8;
  const rawQuery = typeof q === 'string' ? q.trim() : '';
  const normQuery = normalizeSearchText(rawQuery);
  const kidsMode = parseKidsFlag(kids);

  const pool = env.hasDatabaseUrl
    ? await getDbSuggestionPool(rawQuery, { kids: kidsMode })
    : kidsMode
      ? getCachedKidsSuggestionsPool()
      : getCachedSearchSuggestionsPool();

  const trending = Array.isArray(pool?.trending)
    ? pool.trending.slice(0, Math.min(safeLimit, 10))
    : [];

  if (!normQuery) {
    return {
      suggestions: [],
      trending,
      didYouMean: null,
    };
  }

  const queryTokens = normQuery.split(' ').filter((tok) => tok.length >= 2);
  const scored = [];
  let hasDirectMatch = false;

  for (const candidate of Array.isArray(pool?.candidates) ? pool.candidates : []) {
    const match = scoreSuggestionCandidate(candidate, normQuery, queryTokens);
    if (!match) continue;
    if (match.isDirect) {
      hasDirectMatch = true;
    }
    scored.push({
      title: candidate.title,
      rating: candidate.rating || 0,
      ...match,
    });
  }

  scored.sort((a, b) => {
    if (b.score !== a.score) return b.score - a.score;
    if (a.editDistance !== b.editDistance) return a.editDistance - b.editDistance;
    if (b.rating !== a.rating) return b.rating - a.rating;
    return a.title.length - b.title.length;
  });

  const suggestions = [];
  const seen = new Set();
  for (const entry of scored) {
    const key = normalizeSearchText(entry.title) || entry.title.toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);
    suggestions.push(entry.title);
    if (suggestions.length >= safeLimit) break;
  }

  let didYouMean = null;
  if (!hasDirectMatch && scored.length > 0) {
    const bestFuzzy = scored.find(
      (entry) => !entry.isDirect && normalizeSearchText(entry.title) !== normQuery
    );
    if (bestFuzzy) {
      didYouMean = bestFuzzy.title;
    }
  }

  return {
    suggestions,
    trending,
    didYouMean,
  };
}

import { slugifyVi } from '../../integrations/video-provider/provider-utils.js';

export const BLOCKED_KIDS_AGE_RATINGS = new Set([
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

export const BLOCKED_KIDS_AGE_RE = /^(?:16|18|t16|c16|t18|c18|nc-17|r|tv-ma|tv-14)(?:\b|\+|$)/i;

export const BLOCKED_KIDS_GENRE_SLUGS = new Set([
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

export const BLOCKED_KIDS_TEXT_RE =
  /(?:\b(?:adult|erotic|porn|xxx|nsfw|gore|slasher)\b|(?:^|[^0-9a-zA-Z])18\+|phim\s*18\+|người\s+lớn|nguoi\s+lon)/i;

export const KIDS_ALLOW_NO_GENRE_RE =
  /(?:\b(?:hoat[-\s]*hinh|anime|animation|gia[-\s]*dinh|family|thieu[-\s]*nhi|tre[-\s]*em|kids|cartoon|children|pixar|disney|doraemon|pokemon)\b)/i;

export function parseKidsFlag(value) {
  if (value === true || value === 1) return true;
  if (typeof value === 'string') {
    const clean = value.trim().toLowerCase();
    return clean === '1' || clean === 'true';
  }
  return false;
}

export function normalizeDiacriticsLower(raw) {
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
    AND coalesce(${a}.title, '') || ' ' || coalesce(${a}.original_title, '') || ' ' || coalesce(${a}.synopsis, '') !~* '(?:\\y(?:adult|erotic|porn|xxx|nsfw|gore|slasher)\\y|(?:^|[^0-9a-zA-Z])18\\+|phim\\s*18\\+|người\\s+lớn|nguoi\\s+lon)'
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
      OR coalesce(${a}.title, '') || ' ' || coalesce(${a}.original_title, '') || ' ' || coalesce(${a}.slug, '') ~* '(hoat[-\\s]*hinh|hoạt\\s+hình|anime|animation|gia[-\\s]*dinh|gia\\s+đình|family|thieu[-\\s]*nhi|thiếu\\s+nhi|tre[-\\s]*em|trẻ\\s+em|kids|cartoon|children|pixar|disney|doraemon|pokemon)'
    )
  )`;
}

export function filterHomeCatalogForKids(home) {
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

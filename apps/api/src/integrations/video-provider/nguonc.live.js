import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import {
  cleanDurationText,
  createBoundedMap,
  createTtlCache,
  deterministicUuid,
  fetchSafeJson,
  formatReleaseLabel,
  inferMaxResolution,
  inferTitleStatus,
  isValidHttpUrl,
  normalizeEpisodeKey,
  normalizeImdbId,
  normalizeSynopsis,
  normalizeTmdbId,
  parseDurationMinutes,
  parseDurationSeconds,
  parseReleaseYear,
  slugifyVi,
  stripHtml,
  toArray,
} from './provider-utils.js';

const LIST_CACHE_TTL_MS = 3 * 60 * 1000;
const DETAIL_CACHE_TTL_MS = 2 * 60 * 1000;

const responseCache = createTtlCache(200);
const episodeIndex = createBoundedMap(1000);

const CATEGORY_ROUTE_MAP = {
  latest: 'phim-moi-cap-nhat',
  'phim-moi-cap-nhat': 'phim-moi-cap-nhat',
  movies: 'phim-le',
  'phim-le': 'phim-le',
  series: 'phim-bo',
  'phim-bo': 'phim-bo',
  animation: 'hoat-hinh',
  'hoat-hinh': 'hoat-hinh',
  'tv-shows': 'tv-shows',
};

const NGUONC_COUNTRY_ALIASES = {
  'au-my': 'my',
  us: 'my',
  uk: 'anh',
  gb: 'anh',
};

function normalizeCountryAlias(countryCode) {
  const lower = String(countryCode || '').trim().toLowerCase();
  return NGUONC_COUNTRY_ALIASES[lower] || lower;
}

function countryMatches(itemCountryCode, requestedCountry) {
  if (!itemCountryCode || !requestedCountry) {
    return true;
  }
  const itemLower = String(itemCountryCode).trim().toLowerCase();
  const reqLower = String(requestedCountry).trim().toLowerCase();
  return itemLower === reqLower || normalizeCountryAlias(itemLower) === normalizeCountryAlias(reqLower);
}

function getBaseUrl() {
  if (!env.nguoncBaseUrl) {
    throw new HttpError(503, 'NGUONC_BASE_URL is not configured', 'Service Unavailable');
  }
  return env.nguoncBaseUrl;
}

function splitCommaNames(rawValue) {
  if (Array.isArray(rawValue)) {
    return rawValue
      .map((entry) => String(entry ?? '').trim())
      .filter((entry) => entry && entry.toLowerCase() !== 'đang cập nhật');
  }
  if (typeof rawValue !== 'string') {
    return [];
  }
  return rawValue
    .split(',')
    .map((entry) => entry.trim())
    .filter((entry) => entry && entry.toLowerCase() !== 'đang cập nhật');
}

function extractCategoryGroups(rawCategory) {
  const genres = [];
  const countries = [];
  const genreSeen = new Set();
  const countrySeen = new Set();
  let formatName = '';

  for (const groupEntry of toArray(rawCategory)) {
    if (!groupEntry || typeof groupEntry !== 'object') {
      continue;
    }
    const groupName = String(groupEntry.group?.name || '').toLowerCase();
    const list = toArray(groupEntry.list);

    if (groupName.includes('định dạng')) {
      formatName = String(list[0]?.name || '').toLowerCase();
      continue;
    }

    if (groupName.includes('quốc gia')) {
      for (const entry of list) {
        const name = String(entry?.name || '').trim();
        const slug = String(entry?.slug || slugifyVi(name)).trim();
        if (name && slug && !countrySeen.has(slug)) {
          countrySeen.add(slug);
          countries.push({ id: deterministicUuid(`country:${slug}`), slug, name });
        }
      }
      continue;
    }

    if (groupName.includes('thể loại')) {
      for (const entry of list) {
        const name = String(entry?.name || '').trim();
        const slug = String(entry?.slug || slugifyVi(name)).trim();
        if (name && slug && !genreSeen.has(slug)) {
          genreSeen.add(slug);
          genres.push({ id: deterministicUuid(`genre:${slug}`), slug, name });
        }
      }
    }
  }

  return { formatName, genres, countries };
}

function inferNguonCType(item, formatName) {
  if (formatName.includes('phim lẻ')) {
    return 'movie';
  }
  if (formatName.includes('phim bộ') || formatName.includes('tv') || formatName.includes('hoạt hình')) {
    return 'series';
  }
  if (item?.tmdb?.type === 'movie') {
    return 'movie';
  }
  if (item?.tmdb?.type === 'tv') {
    return 'series';
  }
  const totalEpisodes = Number.parseInt(String(item?.total_episodes ?? ''), 10);
  if (totalEpisodes === 1 && /full/i.test(String(item?.current_episode || ''))) {
    return 'movie';
  }
  return 'series';
}

function mapSummaryItem(item, { prefixSlug = true, isUpcomingHint = false } = {}) {
  const rawSlug = String(item.slug).trim();
  const slug = prefixSlug ? `nc:${rawSlug}` : rawSlug;
  const { formatName, genres, countries } = extractCategoryGroups(item.category);
  const firstCountry = countries[0] || null;

  const posterCandidates = [item.poster_url_webp, item.poster_url, item.thumb_url_webp, item.thumb_url];
  const backdropCandidates = [item.thumb_url_webp, item.thumb_url, item.poster_url_webp, item.poster_url];
  const posterUrl = posterCandidates.find((u) => isValidHttpUrl(u))?.trim() || null;
  const backdropUrl = backdropCandidates.find((u) => isValidHttpUrl(u))?.trim() || posterUrl;

  const rating =
    typeof item.tmdb?.vote_average === 'number' && item.tmdb.vote_average > 0
      ? Number(item.tmdb.vote_average.toFixed(1))
      : null;
  const voteCount =
    typeof item.tmdb?.vote_count === 'number' && item.tmdb.vote_count > 0
      ? item.tmdb.vote_count
      : null;

  const episodeCurrent =
    typeof item.current_episode === 'string' ? item.current_episode.trim() || null : null;
  const releaseYear = parseReleaseYear(item.year);
  const durationText = cleanDurationText(item.time);
  const durationMinutes = parseDurationMinutes(item.time);
  const { status, statusLabel, isUpcoming } = inferTitleStatus({
    rawStatus: item.status,
    episodeCurrent,
    isUpcomingHint,
  });

  return {
    id: deterministicUuid(`nguonc:title:${rawSlug}`),
    slug,
    type: inferNguonCType(item, formatName),
    title: String(item.name || rawSlug).trim(),
    originalTitle: item.original_name ? String(item.original_name).trim() : null,
    synopsis: normalizeSynopsis(item.description),
    releaseYear,
    releaseDate: null,
    releaseMonth: null,
    releaseLabel: formatReleaseLabel({ releaseYear, releaseMonth: null }),
    durationText,
    durationMinutes,
    status,
    statusLabel,
    isUpcoming,
    isTheatrical: Boolean(item.chieurap),
    countryCode: firstCountry?.slug ?? null,
    countryName: firstCountry?.name ?? null,
    ageRating: null,
    posterUrl,
    backdropUrl,
    quality: typeof item.quality === 'string' ? item.quality.trim() || null : null,
    lang: typeof item.language === 'string' ? item.language.trim() || null : null,
    episodeCurrent,
    rating,
    voteCount,
    imdbId: normalizeImdbId(item.imdb?.id),
    tmdbId: normalizeTmdbId(item.tmdb?.id),
    modifiedAt: typeof item.modified === 'string' && item.modified.trim() ? item.modified.trim() : null,
    source: 'nguonc',
    sourceLabel: 'Nguồn C',
    drmProtected: false,
    genres,
    _countries: countries,
  };
}

function stripInternalSummaryFields(summary) {
  const { _countries, ...publicSummary } = summary;
  return publicSummary;
}

async function fetchNguonCJson(endpointPath, ttlMs) {
  const url = `${getBaseUrl()}${endpointPath}`;
  return fetchSafeJson(url, {
    cache: responseCache,
    cacheKey: `nc:${endpointPath}`,
    ttlMs,
    providerLabel: 'NguonC',
  });
}

export async function getNguonCLatest({
  category = 'phim-moi-cap-nhat',
  page = 1,
  limit = 24,
  prefixSlug = true,
} = {}) {
  const mappedCategory = CATEGORY_ROUTE_MAP[category];
  if (!mappedCategory) {
    throw new HttpError(400, `Unsupported NguonC category: ${category}`);
  }

  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;
  const endpoint =
    mappedCategory === 'phim-moi-cap-nhat'
      ? `/api/films/phim-moi-cap-nhat?page=${safePage}`
      : `/api/films/danh-sach/${encodeURIComponent(mappedCategory)}?page=${safePage}`;

  const payload = await fetchNguonCJson(endpoint, LIST_CACHE_TTL_MS);
  const rawItems = Array.isArray(payload?.items) ? payload.items : [];
  const total = Number(payload?.paginate?.total_items) || rawItems.length;

  const items = rawItems
    .filter((item) => item?.slug)
    .map((item) => stripInternalSummaryFields(mapSummaryItem(item, { prefixSlug })))
    .slice(0, safeLimit);

  return {
    items,
    total,
    page: safePage,
    limit: safeLimit,
  };
}

export async function searchNguonCTitles({
  q,
  genre,
  country,
  page = 1,
  limit = 24,
  prefixSlug = true,
} = {}) {
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;
  const keyword = typeof q === 'string' ? q.trim() : '';
  const cleanGenre = typeof genre === 'string' && genre.trim() ? genre.trim() : undefined;
  const cleanCountry = typeof country === 'string' && country.trim() ? country.trim() : undefined;

  if (!keyword && !cleanGenre && !cleanCountry) {
    return getNguonCLatest({ category: 'phim-moi-cap-nhat', page: safePage, limit: safeLimit, prefixSlug });
  }

  let payload;
  try {
    if (keyword) {
      payload = await fetchNguonCJson(
        `/api/films/search?keyword=${encodeURIComponent(keyword)}&page=${safePage}`,
        DETAIL_CACHE_TTL_MS
      );
    } else if (cleanGenre) {
      payload = await fetchNguonCJson(
        `/api/films/the-loai/${encodeURIComponent(cleanGenre)}?page=${safePage}`,
        DETAIL_CACHE_TTL_MS
      );
    } else {
      const upstreamCountry = NGUONC_COUNTRY_ALIASES[cleanCountry.toLowerCase()] || cleanCountry;
      payload = await fetchNguonCJson(
        `/api/films/quoc-gia/${encodeURIComponent(upstreamCountry)}?page=${safePage}`,
        DETAIL_CACHE_TTL_MS
      );
    }
  } catch (err) {
    if (err instanceof HttpError && err.statusCode === 404) {
      return { items: [], total: 0, page: safePage, limit: safeLimit };
    }
    throw err;
  }

  const rawItems = Array.isArray(payload?.items) ? payload.items : [];
  const total = Number(payload?.paginate?.total_items) || rawItems.length;

  const mapped = rawItems
    .filter((item) => item?.slug)
    .map((item) => stripInternalSummaryFields(mapSummaryItem(item, { prefixSlug })));

  const filtered = mapped.filter((item) => {
    if (keyword && cleanGenre && item.genres.length > 0 && !item.genres.some((g) => g.slug === cleanGenre)) {
      return false;
    }
    if (keyword && cleanCountry && !countryMatches(item.countryCode, cleanCountry)) {
      return false;
    }
    return true;
  });

  return {
    items: filtered.slice(0, safeLimit),
    total: keyword && (cleanGenre || cleanCountry) ? filtered.length : total,
    page: safePage,
    limit: safeLimit,
  };
}

export async function getNguonCTitleBySlug(slug, { prefixSlug } = {}) {
  if (!slug || typeof slug !== 'string') {
    throw new HttpError(400, 'Title slug is required');
  }
  const cleanInput = slug.trim();
  const hasNcPrefix = /^nc:/i.test(cleanInput);
  const rawSlug = cleanInput.replace(/^nc:/i, '').trim();
  if (!rawSlug) {
    throw new HttpError(400, 'Title slug is required');
  }

  const usePrefix = prefixSlug !== undefined ? Boolean(prefixSlug) : hasNcPrefix;
  const payload = await fetchNguonCJson(`/api/film/${encodeURIComponent(rawSlug)}`, DETAIL_CACHE_TTL_MS);
  const movie = payload?.movie || payload?.film;

  if (!movie || !movie.slug) {
    throw new HttpError(404, 'Title not found on NguonC');
  }

  const internalSummary = mapSummaryItem(movie, { prefixSlug: usePrefix });
  const countries = internalSummary._countries;
  const summary = stripInternalSummaryFields(internalSummary);
  const durationSeconds = parseDurationSeconds(movie.time);
  const maxResolution = inferMaxResolution(movie.quality);
  const actors = splitCommaNames(movie.casts);
  const directors = splitCommaNames(movie.director);
  const episodeTotal =
    movie.total_episodes !== undefined && movie.total_episodes !== null
      ? String(movie.total_episodes).trim() || null
      : null;
  const showtimes = stripHtml(movie.showtimes);
  const notify = stripHtml(movie.notify);
  const alternativeNames = splitCommaNames(movie.alternative_names);
  const viewCount = Number.isInteger(movie.view) ? movie.view : null;
  const durationText =
    summary.durationText ||
    (summary.durationMinutes
      ? `${summary.durationMinutes} phút`
      : durationSeconds > 0
        ? `${Math.max(1, Math.round(durationSeconds / 60))} phút`
        : null);

  const episodeMap = new Map();
  let fallbackCounter = 0;

  for (const serverGroup of toArray(movie.episodes)) {
    if (!serverGroup || typeof serverGroup !== 'object') {
      continue;
    }
    const serverName = String(serverGroup.server_name || 'Default').trim() || 'Default';
    for (const epItem of toArray(serverGroup.items)) {
      if (!epItem) {
        continue;
      }
      const hasM3u8 = isValidHttpUrl(epItem.m3u8);
      const hasEmbed = isValidHttpUrl(epItem.embed);
      if (!hasM3u8 && !hasEmbed) {
        continue;
      }

      fallbackCounter += 1;
      const streamType = hasM3u8 ? 'hls' : 'embed';
      const manifestUrl = hasM3u8 ? epItem.m3u8.trim() : epItem.embed.trim();
      const { key, episodeNumber } = normalizeEpisodeKey(epItem.slug, epItem.name, fallbackCounter);
      const episodeSlug = `${summary.slug}-${key}`;
      const episodeId = deterministicUuid(`nguonc:episode:${rawSlug}:${key}`);

      if (!episodeMap.has(key)) {
        episodeMap.set(key, {
          id: episodeId,
          slug: episodeSlug,
          seasonNumber: summary.type === 'series' ? 1 : null,
          episodeNumber,
          title: String(epItem.name || `Tập ${episodeNumber}`).trim(),
          synopsis: null,
          durationSeconds,
          stillUrl: summary.backdropUrl,
          isFreePreview: summary.type === 'movie' || episodeNumber <= 3,
          drmProtected: false,
          _sources: [],
        });
      }

      const episodeRecord = episodeMap.get(key);
      if (!episodeRecord._sources.some((s) => s.serverName === serverName && s.streamType === streamType)) {
        episodeRecord._sources.push({
          id: deterministicUuid(`nguonc:source:${rawSlug}:${key}:${serverName}:${streamType}`),
          serverName,
          label: serverName,
          manifestUrl,
          streamType,
          isDefault: false,
        });
      }
    }
  }

  const sortedEpisodes = Array.from(episodeMap.values()).sort(
    (a, b) => a.episodeNumber - b.episodeNumber
  );

  const episodes = sortedEpisodes.map((ep) => {
    ep._sources.sort((a, b) => {
      const aHls = a.streamType === 'hls' ? 0 : 1;
      const bHls = b.streamType === 'hls' ? 0 : 1;
      if (aHls !== bHls) {
        return aHls - bHls;
      }
      const aVietsub = /vietsub/i.test(a.serverName) ? 0 : 1;
      const bVietsub = /vietsub/i.test(b.serverName) ? 0 : 1;
      return aVietsub - bVietsub;
    });
    ep._sources.forEach((src, index) => {
      src.isDefault = index === 0;
    });

    const defaultSource = ep._sources[0];
    episodeIndex.set(ep.id, {
      episodeId: ep.id,
      titleId: summary.id,
      titleSlug: summary.slug,
      titleType: summary.type,
      episodeSlug: ep.slug,
      episodeNumber: ep.episodeNumber,
      manifestUrl: defaultSource.manifestUrl,
      sources: ep._sources,
      streamType: defaultSource.streamType,
      durationSeconds: ep.durationSeconds,
      isFreePreview: ep.isFreePreview,
      maxResolution,
      headers: {},
    });

    const { _sources, ...publicEpisode } = ep;
    return {
      ...publicEpisode,
      availableServers: _sources.map((s) => s.serverName),
    };
  });

  const seasons =
    summary.type === 'series' && episodes.length > 0
      ? [
          {
            id: deterministicUuid(`nguonc:season:${rawSlug}:1`),
            seasonNumber: 1,
            name: 'Mùa 1',
            synopsis: null,
            episodes,
          },
        ]
      : [];

  return {
    ...summary,
    durationText,
    showtimes,
    notify,
    alternativeNames,
    awards: null,
    writers: [],
    viewCount,
    trailerUrl: null,
    actors,
    directors,
    countries,
    episodeTotal,
    relatedTitles: [],
    seoMeta: {
      source: 'nguonc',
      rawSlug,
      tmdbId: summary.tmdbId,
      imdbId: summary.imdbId,
      quality: summary.quality,
      lang: summary.lang,
      episodeCurrent: summary.episodeCurrent ?? null,
      status: summary.status,
      statusLabel: summary.statusLabel,
      isUpcoming: summary.isUpcoming,
      durationText,
      showtimes,
      notify,
    },
    seasons,
    episodes,
  };
}

export function resolveNguonCEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return episodeIndex.get(episodeId) || null;
}

export function clearNguonCCache() {
  responseCache.clear();
  episodeIndex.clear();
}

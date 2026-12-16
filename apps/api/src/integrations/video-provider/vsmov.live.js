import { HttpError } from '../../common/errors.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import {
  cleanDurationText,
  createBoundedMap,
  createTtlCache,
  deterministicUuid,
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
  REQUEST_TIMEOUT_MS,
  slugifyVi,
  stripHtml,
  toArray,
} from './provider-utils.js';
import {
  countryMatchesFilter,
  matchesCanonicalGenre,
  resolveVsmovGenreSlug,
} from './taxonomy.js';

const LIST_CACHE_TTL_MS = 3 * 60 * 1000;
const DETAIL_CACHE_TTL_MS = 2 * 60 * 1000;
const DEFAULT_VSMOV_SITE = 'https://vsmov.com';
const VSMOV_HEADERS = {
  accept: 'application/json',
  'user-agent':
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
  referer: `${DEFAULT_VSMOV_SITE}/`,
};

const responseCache = createTtlCache(200, { bypassOnRefresh: true });
const episodeIndex = createBoundedMap(1000);

const CATEGORY_ENDPOINT_MAP = {
  latest: '/danh-sach/phim-moi-cap-nhat',
  'phim-moi-cap-nhat': '/danh-sach/phim-moi-cap-nhat',
  movies: '/danh-sach/phim-le',
  'phim-le': '/danh-sach/phim-le',
  series: '/danh-sach/phim-bo',
  'phim-bo': '/danh-sach/phim-bo',
  animation: '/the-loai/hoat-hinh',
  'hoat-hinh': '/the-loai/hoat-hinh',
};

function getBaseUrl() {
  if (!env.vsmovBaseUrl) {
    throw new HttpError(503, 'VSMOV_BASE_URL is not configured', 'Service Unavailable');
  }
  return env.vsmovBaseUrl;
}

function getSiteOrigin() {
  try {
    return new URL(getBaseUrl()).origin;
  } catch {
    return DEFAULT_VSMOV_SITE;
  }
}

function resolveImageUrl(rawUrl) {
  if (typeof rawUrl !== 'string') {
    return null;
  }
  const trimmed = rawUrl.trim();
  if (!trimmed) {
    return null;
  }
  if (/^https?:\/\//i.test(trimmed)) {
    return trimmed;
  }
  return `${getSiteOrigin()}/${trimmed.replace(/^\/+/, '')}`;
}

function parseVoteAverage(rawValue) {
  if (typeof rawValue === 'number') {
    return Number.isFinite(rawValue) && rawValue > 0 ? Number(rawValue.toFixed(1)) : null;
  }
  if (typeof rawValue === 'string') {
    const parsed = Number.parseFloat(rawValue.trim());
    return Number.isFinite(parsed) && parsed > 0 ? Number(parsed.toFixed(1)) : null;
  }
  return null;
}

function collapseWhitespace(value, fallback = 'Vietsub #1') {
  const cleaned = String(value ?? '').replace(/\s+/g, ' ').trim();
  return cleaned || fallback;
}

function extractUrlQueryParam(rawUrl) {
  if (!isValidHttpUrl(rawUrl)) {
    return null;
  }
  try {
    const parsed = new URL(rawUrl.trim());
    const inner = parsed.searchParams.get('url');
    if (inner && isValidHttpUrl(inner) && /\.m3u8(?:$|\?)/i.test(inner)) {
      return inner.trim();
    }
  } catch {
    // Ignore malformed embed URLs
  }
  return null;
}

function deriveStreamVsMovHlsUrl(embedUrl) {
  if (!isValidHttpUrl(embedUrl)) {
    return null;
  }
  const match = embedUrl
    .trim()
    .match(/^https:\/\/([a-z0-9.-]+\.streamvsmov\.com)\/video\/([a-z0-9-]+)(?:[/?#].*)?$/i);
  if (!match) {
    return null;
  }
  return `https://${match[1]}/stream/${match[2]}/master.m3u8`;
}

function resolveEpisodeStreamCandidates(epItem, serverName) {
  const candidates = [];
  const rawM3u8 = epItem?.link_m3u8 ?? epItem?.m3u8;
  const rawEmbed = epItem?.link_embed ?? epItem?.embed;

  if (isValidHttpUrl(rawM3u8)) {
    candidates.push({
      serverName,
      label: serverName,
      manifestUrl: rawM3u8.trim(),
      streamType: 'hls',
    });
  }

  if (isValidHttpUrl(rawEmbed)) {
    const cleanEmbed = rawEmbed.trim();
    const innerHls = extractUrlQueryParam(cleanEmbed);
    if (innerHls) {
      candidates.push({
        serverName,
        label: serverName,
        manifestUrl: innerHls,
        streamType: 'hls',
      });
    } else {
      const derivedHls = deriveStreamVsMovHlsUrl(cleanEmbed);
      if (derivedHls) {
        candidates.push({
          serverName,
          label: serverName,
          manifestUrl: derivedHls,
          streamType: 'hls',
        });
        candidates.push({
          serverName: `${serverName} (Embed)`,
          label: `${serverName} (Embed)`,
          manifestUrl: cleanEmbed,
          streamType: 'embed',
        });
      } else {
        candidates.push({
          serverName,
          label: serverName,
          manifestUrl: cleanEmbed,
          streamType: 'embed',
        });
      }
    }
  }

  return candidates;
}

function inferVsmovType(item) {
  if (item?.type === 'single' || item?.tmdb?.type === 'movie') {
    return 'movie';
  }
  if (['series', 'hoathinh', 'tvshows'].includes(item?.type) || item?.tmdb?.type === 'tv') {
    return 'series';
  }
  const epCurrent = String(item?.episode_current || '').trim();
  if (/^full$/i.test(epCurrent)) {
    return 'movie';
  }
  return 'series';
}

function mapSummaryItem(item, { prefixSlug = true } = {}) {
  const rawSlug = String(item.slug).trim();
  const slug = prefixSlug ? `vs:${rawSlug}` : rawSlug;
  const countries = toArray(item.country)
    .filter((c) => c?.name || c?.slug)
    .map((c) => {
      const name = String(c.name || c.slug).trim();
      const countrySlug = String(c.slug || slugifyVi(name)).trim();
      return {
        id: deterministicUuid(`country:${countrySlug}`),
        slug: countrySlug,
        name,
      };
    })
    .filter((c) => c.slug && c.name);
  const firstCountry = countries[0] || null;

  const posterUrl = resolveImageUrl(item.thumb_url) || resolveImageUrl(item.poster_url);
  const backdropUrl = resolveImageUrl(item.poster_url) || posterUrl;
  const episodeCurrent =
    typeof item.episode_current === 'string' ? item.episode_current.trim() || null : null;
  const releaseYear = parseReleaseYear(item.year);
  const durationText = cleanDurationText(item.time);
  const durationMinutes = parseDurationMinutes(item.time);
  const { status, statusLabel, isUpcoming } = inferTitleStatus({
    rawStatus: item.status,
    episodeCurrent,
  });

  return {
    id: deterministicUuid(`vsmov:title:${rawSlug}`),
    slug,
    type: inferVsmovType(item),
    title: String(item.name || rawSlug).trim(),
    originalTitle: item.origin_name ? String(item.origin_name).trim() : null,
    synopsis: normalizeSynopsis(item.content),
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
    lang: typeof item.lang === 'string' ? item.lang.trim() || null : null,
    episodeCurrent,
    rating: parseVoteAverage(item.tmdb?.vote_average),
    voteCount:
      typeof item.tmdb?.vote_count === 'number' && item.tmdb.vote_count > 0
        ? item.tmdb.vote_count
        : null,
    imdbId: normalizeImdbId(item.imdb?.id),
    tmdbId: normalizeTmdbId(item.tmdb?.id),
    modifiedAt: typeof item.modified?.time === 'string' ? item.modified.time.trim() || null : null,
    source: 'vsmov',
    sourceLabel: 'Phim4K',
    drmProtected: false,
    genres: toArray(item.category)
      .filter((c) => c?.slug && c?.name)
      .map((c) => ({
        id: deterministicUuid(`genre:${String(c.slug).trim()}`),
        slug: String(c.slug).trim(),
        name: String(c.name).trim(),
      })),
    _countries: countries,
  };
}

function stripInternalSummaryFields(summary) {
  const { _countries, ...publicSummary } = summary;
  return publicSummary;
}

function extractListPayload(payload) {
  const items = Array.isArray(payload?.items)
    ? payload.items
    : Array.isArray(payload?.data?.items)
      ? payload.data.items
      : [];
  const pagination = payload?.pagination || payload?.data?.params?.pagination;
  const total = Number(pagination?.totalItems) || items.length;
  return { items, total };
}

async function fetchVsmovJson(endpointPath, ttlMs) {
  const cacheKey = `vsmov:${endpointPath}`;
  const cached = responseCache.get(cacheKey);
  if (cached) {
    return cached;
  }

  const url = `${getBaseUrl()}${endpointPath}`;
  const validatedUrl = await assertSafeExternalUrl(url);
  const response = await fetch(validatedUrl.toString(), {
    headers: VSMOV_HEADERS,
    signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
  });

  if (response.status === 404) {
    throw new HttpError(404, 'Resource not found on VSMov');
  }
  if (!response.ok) {
    throw new HttpError(502, `VSMov returned HTTP ${response.status}`, 'Bad Gateway');
  }

  const payload = await response.json();
  if (ttlMs > 0) {
    responseCache.set(cacheKey, payload, ttlMs);
  }
  return payload;
}

async function fetchVsmovListEndpoint(endpoint, safePage, safeLimit, { prefixSlug = true, ignoreNotFound = false } = {}) {
  try {
    const payload = await fetchVsmovJson(endpoint, LIST_CACHE_TTL_MS);
    const { items: rawItems, total } = extractListPayload(payload);
    const items = rawItems
      .filter((item) => typeof item?.slug === 'string' && item.slug.trim())
      .map((item) => stripInternalSummaryFields(mapSummaryItem(item, { prefixSlug })))
      .slice(0, safeLimit);

    return {
      items,
      total,
      page: safePage,
      limit: safeLimit,
    };
  } catch (err) {
    if (ignoreNotFound && err instanceof HttpError && err.statusCode === 404) {
      return { items: [], total: 0, page: safePage, limit: safeLimit };
    }
    throw err;
  }
}

export async function getVsmovLatest({
  category = 'latest',
  page = 1,
  limit = 24,
  prefixSlug = true,
} = {}) {
  const baseRoute = CATEGORY_ENDPOINT_MAP[category];
  if (!baseRoute) {
    throw new HttpError(400, `Unsupported VSMov category: ${category}`);
  }

  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;
  return fetchVsmovListEndpoint(
    `${baseRoute}?page=${safePage}&limit=${safeLimit}`,
    safePage,
    safeLimit,
    { prefixSlug }
  );
}

export async function getVsmovByCountry({
  country,
  page = 1,
  limit = 24,
  prefixSlug = true,
} = {}) {
  const cleanCountry = typeof country === 'string' ? country.trim() : '';
  if (!cleanCountry) {
    throw new HttpError(400, 'Country slug is required');
  }

  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;
  return fetchVsmovListEndpoint(
    `/quoc-gia/${encodeURIComponent(cleanCountry)}?page=${safePage}&limit=${safeLimit}`,
    safePage,
    safeLimit,
    { prefixSlug, ignoreNotFound: true }
  );
}

export async function getVsmovByGenre({
  genre,
  page = 1,
  limit = 24,
  prefixSlug = true,
} = {}) {
  const cleanGenre = typeof genre === 'string' ? genre.trim() : '';
  if (!cleanGenre) {
    throw new HttpError(400, 'Genre slug is required');
  }

  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;
  const mapped = resolveVsmovGenreSlug(cleanGenre);
  if (!mapped) {
    return { items: [], total: 0, page: safePage, limit: safeLimit };
  }

  return fetchVsmovListEndpoint(
    `/the-loai/${encodeURIComponent(mapped)}?page=${safePage}&limit=${safeLimit}`,
    safePage,
    safeLimit,
    { prefixSlug, ignoreNotFound: true }
  );
}

export async function searchVsmovTitles({
  q = '',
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

  if (!keyword && cleanGenre) {
    const genreRes = await getVsmovByGenre({
      genre: cleanGenre,
      page: safePage,
      limit: safeLimit,
      prefixSlug,
    });
    if (!cleanCountry) {
      return genreRes;
    }
    const filtered = genreRes.items.filter((item) =>
      countryMatchesFilter(item.countryCode, cleanCountry)
    );
    return {
      items: filtered,
      total: filtered.length,
      page: safePage,
      limit: safeLimit,
    };
  }

  if (!keyword && cleanCountry) {
    return getVsmovByCountry({ country: cleanCountry, page: safePage, limit: safeLimit, prefixSlug });
  }

  if (!keyword) {
    return getVsmovLatest({ category: 'latest', page: safePage, limit: safeLimit, prefixSlug });
  }

  try {
    const payload = await fetchVsmovJson(
      `/tim-kiem?keyword=${encodeURIComponent(keyword)}&page=${safePage}`,
      DETAIL_CACHE_TTL_MS
    );
    const { items: rawItems, total } = extractListPayload(payload);
    const mapped = rawItems
      .filter((item) => typeof item?.slug === 'string' && item.slug.trim())
      .map((item) => stripInternalSummaryFields(mapSummaryItem(item, { prefixSlug })));
    const filtered = mapped.filter((item) => {
      if (cleanGenre && !matchesCanonicalGenre(item.genres, cleanGenre)) {
        return false;
      }
      if (cleanCountry && !countryMatchesFilter(item.countryCode, cleanCountry)) {
        return false;
      }
      return true;
    });

    return {
      items: filtered.slice(0, safeLimit),
      total: cleanGenre || cleanCountry ? filtered.length : total,
      page: safePage,
      limit: safeLimit,
    };
  } catch (err) {
    if (err instanceof HttpError && err.statusCode === 404) {
      return { items: [], total: 0, page: safePage, limit: safeLimit };
    }
    throw err;
  }
}

export async function getVsmovTitleBySlug(slug, { prefixSlug } = {}) {
  if (!slug || typeof slug !== 'string') {
    throw new HttpError(400, 'Title slug is required');
  }
  const cleanInput = slug.trim();
  const hasPrefix = /^vs:/i.test(cleanInput);
  const rawSlug = cleanInput.replace(/^vs:/i, '').trim();
  if (!rawSlug) {
    throw new HttpError(400, 'Title slug is required');
  }

  const usePrefix = prefixSlug !== undefined ? Boolean(prefixSlug) : hasPrefix;
  const payload = await fetchVsmovJson(`/phim/${encodeURIComponent(rawSlug)}`, DETAIL_CACHE_TTL_MS);
  const movie = payload?.movie || payload?.data?.movie;
  if (!movie || !movie.slug) {
    throw new HttpError(404, 'Title not found on VSMov');
  }

  const internalSummary = mapSummaryItem(movie, { prefixSlug: usePrefix });
  const countries = internalSummary._countries;
  const summary = stripInternalSummaryFields(internalSummary);
  const durationSeconds = parseDurationSeconds(movie.time);
  const maxResolution = inferMaxResolution(movie.quality);
  const actors = toArray(movie.actor)
    .map((a) => String(a || '').trim())
    .filter((a) => a && a.toLowerCase() !== 'đang cập nhật');
  const directors = toArray(movie.director)
    .map((d) => String(d || '').trim())
    .filter((d) => d && d.toLowerCase() !== 'đang cập nhật');
  const episodeTotal =
    movie.episode_total !== undefined && movie.episode_total !== null
      ? String(movie.episode_total).trim() || null
      : null;
  const showtimes = stripHtml(movie.showtimes);
  const notify = stripHtml(movie.notify);
  const viewCount = Number.isInteger(movie.view) ? movie.view : null;
  const durationText =
    summary.durationText ||
    (summary.durationMinutes
      ? `${summary.durationMinutes} phút`
      : durationSeconds > 0
        ? `${Math.max(1, Math.round(durationSeconds / 60))} phút`
        : null);

  const rawEpisodes = payload?.episodes || payload?.data?.episodes;
  const episodeMap = new Map();
  let fallbackCounter = 0;

  for (const serverGroup of toArray(rawEpisodes)) {
    if (!serverGroup || typeof serverGroup !== 'object') {
      continue;
    }
    const serverName = collapseWhitespace(serverGroup.server_name, 'Vietsub #1');
    for (const epItem of toArray(serverGroup.server_data || serverGroup.items)) {
      if (!epItem) {
        continue;
      }
      const streamCandidates = resolveEpisodeStreamCandidates(epItem, serverName);
      if (streamCandidates.length === 0) {
        continue;
      }

      fallbackCounter += 1;
      const { key, episodeNumber } = normalizeEpisodeKey(epItem.slug, epItem.name, fallbackCounter);
      const episodeSlug = `${summary.slug}-${key}`;
      const episodeId = deterministicUuid(`vsmov:episode:${rawSlug}:${key}`);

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
      for (const candidate of streamCandidates) {
        if (
          !episodeRecord._sources.some(
            (s) => s.serverName === candidate.serverName && s.streamType === candidate.streamType
          )
        ) {
          episodeRecord._sources.push({
            id: deterministicUuid(
              `vsmov:source:${rawSlug}:${key}:${candidate.serverName}:${candidate.streamType}`
            ),
            serverName: candidate.serverName,
            label: candidate.label,
            manifestUrl: candidate.manifestUrl,
            streamType: candidate.streamType,
            isDefault: false,
          });
        }
      }
    }
  }

  const sortedEpisodes = Array.from(episodeMap.values()).sort(
    (a, b) => a.episodeNumber - b.episodeNumber
  );

  const episodes = sortedEpisodes
    .filter((ep) => ep._sources.length > 0)
    .map((ep) => {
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
        titleName: summary.title,
        titleType: summary.type,
        episodeSlug: ep.slug,
        episodeTitle: ep.title,
        episodeNumber: ep.episodeNumber,
        posterUrl: summary.posterUrl || summary.backdropUrl || null,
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
            id: deterministicUuid(`vsmov:season:${rawSlug}:1`),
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
    alternativeNames: [],
    awards: null,
    writers: [],
    viewCount,
    trailerUrl: isValidHttpUrl(movie.trailer_url) ? movie.trailer_url.trim() : null,
    actors,
    directors,
    countries,
    episodeTotal,
    relatedTitles: [],
    seoMeta: {
      source: 'vsmov',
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

export function resolveVsmovEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return episodeIndex.get(episodeId) || null;
}

export function clearVsmovCache() {
  responseCache.clear();
  episodeIndex.clear();
}

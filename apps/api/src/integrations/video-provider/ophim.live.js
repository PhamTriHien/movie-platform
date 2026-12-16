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
  stripHtml,
  toArray,
} from './provider-utils.js';

const DEFAULT_OPHIM_CDN = 'https://img.ophim.live';
const CACHE_TTL_MS = 3 * 60 * 1000;

const responseCache = createTtlCache(100);
const episodeIndex = createBoundedMap(500);

function resolveImageUrl(rawUrl, cdnBase = DEFAULT_OPHIM_CDN) {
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
  const base = String(cdnBase || DEFAULT_OPHIM_CDN).trim().replace(/\/+$/, '') || DEFAULT_OPHIM_CDN;
  return `${base}/${trimmed.replace(/^\/+/, '')}`;
}

function mapSummaryItem(item, cdnBase = DEFAULT_OPHIM_CDN, { isUpcomingHint = false } = {}) {
  const slug = String(item.slug).trim();
  const countries = toArray(item.country);
  const firstCountry = countries[0];
  const posterUrl =
    resolveImageUrl(item.thumb_url, cdnBase) ||
    resolveImageUrl(item.poster_url, cdnBase);
  const backdropUrl =
    resolveImageUrl(item.poster_url, cdnBase) ||
    resolveImageUrl(item.thumb_url, cdnBase);

  const episodeCurrent =
    typeof item.episode_current === 'string' ? item.episode_current.trim() || null : null;
  const releaseYear = parseReleaseYear(item.year);
  const durationText = cleanDurationText(item.time);
  const durationMinutes = parseDurationMinutes(item.time);
  const { status, statusLabel, isUpcoming } = inferTitleStatus({
    rawStatus: item.status,
    episodeCurrent,
    isUpcomingHint,
  });

  return {
    id: deterministicUuid(`ophim:title:${slug}`),
    slug,
    type: item.type === 'single' ? 'movie' : 'series',
    title: String(item.name || slug).trim(),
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
    countryCode: firstCountry?.slug ? String(firstCountry.slug).trim() : null,
    countryName: firstCountry?.name ? String(firstCountry.name).trim() : null,
    ageRating: null,
    posterUrl,
    backdropUrl,
    quality: typeof item.quality === 'string' ? item.quality.trim() || null : null,
    lang: typeof item.lang === 'string' ? item.lang.trim() || null : null,
    episodeCurrent,
    rating:
      typeof item.tmdb?.vote_average === 'number' && item.tmdb.vote_average > 0
        ? Number(item.tmdb.vote_average.toFixed(1))
        : null,
    voteCount:
      typeof item.tmdb?.vote_count === 'number' && item.tmdb.vote_count > 0
        ? item.tmdb.vote_count
        : null,
    imdbId: normalizeImdbId(item.imdb?.id),
    tmdbId: normalizeTmdbId(item.tmdb?.id),
    modifiedAt: typeof item.modified?.time === 'string' ? item.modified.time.trim() || null : null,
    source: 'ophim',
    sourceLabel: 'OPhim',
    drmProtected: false,
    genres: toArray(item.category)
      .filter((c) => c?.slug && c?.name)
      .map((c) => ({
        id: deterministicUuid(`genre:${String(c.slug).trim()}`),
        slug: String(c.slug).trim(),
        name: String(c.name).trim(),
      })),
  };
}

function extractList(payload) {
  if (payload?.data && Array.isArray(payload.data.items)) {
    const cdnBase = payload.data.APP_DOMAIN_CDN_IMAGE || DEFAULT_OPHIM_CDN;
    const total = Number(payload.data.params?.pagination?.totalItems) || payload.data.items.length;
    return {
      items: payload.data.items.filter((item) => item?.slug).map((item) => mapSummaryItem(item, cdnBase)),
      total,
    };
  }
  if (Array.isArray(payload?.items)) {
    const cdnBase = payload.APP_DOMAIN_CDN_IMAGE || DEFAULT_OPHIM_CDN;
    const total = Number(payload.pagination?.totalItems) || payload.items.length;
    return {
      items: payload.items.filter((item) => item?.slug).map((item) => mapSummaryItem(item, cdnBase)),
      total,
    };
  }
  return { items: [], total: 0 };
}

export async function getOPhimLatest({ page = 1, limit = 24 } = {}) {
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;
  if (!env.ophimBaseUrl) {
    return { items: [], total: 0, page: safePage, limit: safeLimit };
  }

  try {
    const endpoint = `/v1/api/danh-sach/phim-moi-cap-nhat?page=${safePage}`;
    const payload = await fetchSafeJson(`${env.ophimBaseUrl}${endpoint}`, {
      cache: responseCache,
      cacheKey: `ophim:${endpoint}`,
      ttlMs: CACHE_TTL_MS,
      providerLabel: 'OPhim',
    });
    const { items, total } = extractList(payload);
    return { items: items.slice(0, safeLimit), total, page: safePage, limit: safeLimit };
  } catch {
    return { items: [], total: 0, page: safePage, limit: safeLimit };
  }
}

export async function searchOPhimTitles({ q = '', page = 1, limit = 24 } = {}) {
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;
  const keyword = typeof q === 'string' ? q.trim() : '';
  if (!env.ophimBaseUrl) {
    return { items: [], total: 0, page: safePage, limit: safeLimit };
  }
  if (!keyword) {
    return getOPhimLatest({ page: safePage, limit: safeLimit });
  }

  try {
    const endpoint = `/v1/api/tim-kiem?keyword=${encodeURIComponent(keyword)}&page=${safePage}`;
    const payload = await fetchSafeJson(`${env.ophimBaseUrl}${endpoint}`, {
      cache: responseCache,
      cacheKey: `ophim:${endpoint}`,
      ttlMs: CACHE_TTL_MS,
      providerLabel: 'OPhim',
    });
    const { items, total } = extractList(payload);
    return { items: items.slice(0, safeLimit), total, page: safePage, limit: safeLimit };
  } catch {
    return { items: [], total: 0, page: safePage, limit: safeLimit };
  }
}

export async function getOPhimTitleBySlug(slug) {
  if (!env.ophimBaseUrl || !slug || typeof slug !== 'string') {
    return null;
  }
  const cleanSlug = slug.trim();
  try {
    const endpoint = `/v1/api/phim/${encodeURIComponent(cleanSlug)}`;
    const payload = await fetchSafeJson(`${env.ophimBaseUrl}${endpoint}`, {
      cache: responseCache,
      cacheKey: `ophim:${endpoint}`,
      ttlMs: CACHE_TTL_MS,
      providerLabel: 'OPhim',
    });
    const movie = payload?.data?.item || payload?.movie;
    if (!movie || !movie.slug) {
      return null;
    }

    const cdnBase = payload?.data?.APP_DOMAIN_CDN_IMAGE || payload?.APP_DOMAIN_CDN_IMAGE || DEFAULT_OPHIM_CDN;
    const summary = mapSummaryItem(movie, cdnBase);
    const durationSeconds = parseDurationSeconds(movie.time);
    const maxResolution = inferMaxResolution(movie.quality);
    const showtimes = stripHtml(movie.showtimes);
    const notify = stripHtml(movie.notify);
    const alternativeNames = toArray(movie.alternative_names)
      .map((n) => String(n || '').trim())
      .filter(Boolean);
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
    const rawEpisodes = payload?.data?.item?.episodes || payload?.episodes;

    for (const serverGroup of toArray(rawEpisodes)) {
      if (!serverGroup || typeof serverGroup !== 'object') continue;
      const serverName = String(serverGroup.server_name || 'Default').trim() || 'Default';
      for (const epItem of toArray(serverGroup.server_data)) {
        if (!epItem || !isValidHttpUrl(epItem.link_m3u8)) continue;
        fallbackCounter += 1;
        const manifestUrl = epItem.link_m3u8.trim();
        const { key, episodeNumber } = normalizeEpisodeKey(epItem.slug, epItem.name, fallbackCounter);
        const episodeId = deterministicUuid(`ophim:episode:${cleanSlug}:${key}`);

        if (!episodeMap.has(key)) {
          episodeMap.set(key, {
            id: episodeId,
            slug: `${cleanSlug}-${key}`,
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
        const record = episodeMap.get(key);
        if (!record._sources.some((s) => s.serverName === serverName)) {
          record._sources.push({
            id: deterministicUuid(`ophim:source:${cleanSlug}:${key}:${serverName}`),
            serverName,
            label: serverName,
            manifestUrl,
            streamType: 'hls',
            isDefault: false,
          });
        }
      }
    }

    const episodes = Array.from(episodeMap.values())
      .sort((a, b) => a.episodeNumber - b.episodeNumber)
      .map((ep) => {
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
          streamType: 'hls',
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

    return {
      ...summary,
      durationText,
      showtimes,
      notify,
      alternativeNames,
      awards: null,
      writers: [],
      viewCount,
      trailerUrl: isValidHttpUrl(movie.trailer_url) ? movie.trailer_url.trim() : null,
      actors: toArray(movie.actor).map((a) => String(a || '').trim()).filter(Boolean),
      directors: toArray(movie.director).map((d) => String(d || '').trim()).filter(Boolean),
      countries: toArray(movie.country)
        .filter((c) => c?.slug && c?.name)
        .map((c) => ({
          id: deterministicUuid(`country:${String(c.slug).trim()}`),
          slug: String(c.slug).trim(),
          name: String(c.name).trim(),
        })),
      episodeTotal: movie.episode_total ? String(movie.episode_total).trim() : null,
      relatedTitles: [],
      seoMeta: {
        source: 'ophim',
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
      seasons:
        summary.type === 'series' && episodes.length > 0
          ? [{ id: deterministicUuid(`ophim:season:${cleanSlug}:1`), seasonNumber: 1, name: 'Mùa 1', synopsis: null, episodes }]
          : [],
      episodes,
    };
  } catch {
    return null;
  }
}

export function resolveOPhimEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return episodeIndex.get(episodeId) || null;
}

export function clearOPhimCache() {
  responseCache.clear();
  episodeIndex.clear();
}

import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import {
  createBoundedMap,
  createTtlCache,
  deterministicUuid,
  fetchSafeJson,
  formatReleaseLabel,
  isHttpsUrl,
  normalizeSynopsis,
  parseIsoReleaseDate,
  toArray,
} from './provider-utils.js';
import { toCanonicalGenreObjects } from './taxonomy.js';

const LIST_CACHE_TTL_MS = 10 * 60 * 1000;
const DETAIL_CACHE_TTL_MS = 10 * 60 * 1000;
const NASA_ID_RE = /^[a-z0-9][a-z0-9._:/ -]{1,180}$/i;

export const NASA_SOURCES = [
  { key: 'nasa', query: 'astronaut', label: 'NASA Vũ Trụ', genres: ['vu-tru-khoa-hoc', 'tai-lieu'] },
  {
    key: 'nasa_apollo',
    query: 'apollo moon mission',
    label: 'NASA Apollo & Mặt Trăng',
    genres: ['vu-tru-khoa-hoc', 'tai-lieu', 'lich-su'],
  },
  {
    key: 'nasa_mars',
    query: 'mars rover perseverance',
    label: 'NASA Sao Hỏa',
    genres: ['vu-tru-khoa-hoc', 'tai-lieu'],
  },
  {
    key: 'nasa_webb',
    query: 'james webb telescope',
    label: 'NASA Kính Webb',
    genres: ['vu-tru-khoa-hoc', 'tai-lieu'],
  },
  { key: 'nasa_earth', query: 'earth', label: 'NASA Trái Đất', genres: ['vu-tru-khoa-hoc', 'tai-lieu'] },
  {
    key: 'nasa_iss',
    query: 'international space station',
    label: 'NASA Trạm ISS',
    genres: ['vu-tru-khoa-hoc', 'tai-lieu'],
  },
];

const NASA_SOURCE_MAP = new Map(NASA_SOURCES.map((src) => [src.key, src]));
export const NASA_SOURCE_KEYS = NASA_SOURCES.map((src) => src.key);

const responseCache = createTtlCache(300);
const episodeIndex = createBoundedMap(1500);
const itemMetaCache = createBoundedMap(1500);

export function isNasaSource(sourceKey) {
  return typeof sourceKey === 'string' && NASA_SOURCE_MAP.has(sourceKey.trim().toLowerCase());
}

function getBaseUrl() {
  if (!env.nasaApiBaseUrl) {
    throw new HttpError(503, 'NASA_API_URL is not configured', 'Service Unavailable');
  }
  return env.nasaApiBaseUrl;
}

function parseNasaSlug(slug) {
  if (!slug || typeof slug !== 'string') {
    throw new HttpError(400, 'Title slug is required');
  }
  const rawBody = slug.trim().replace(/^ns:/i, '').trim();
  if (!rawBody) {
    throw new HttpError(400, 'Invalid NASA title slug');
  }
  let decoded;
  try {
    decoded = decodeURIComponent(rawBody).trim();
  } catch {
    throw new HttpError(400, 'Invalid NASA title slug');
  }
  if (!NASA_ID_RE.test(decoded) || decoded.includes('..')) {
    throw new HttpError(400, 'Invalid NASA title slug');
  }
  return decoded;
}

function normalizeNasaMediaUrl(rawUrl) {
  if (typeof rawUrl !== 'string') {
    return null;
  }
  const trimmed = rawUrl.trim();
  if (!trimmed) {
    return null;
  }
  const upgraded = trimmed.replace(/^http:\/\/(images-assets\.nasa\.gov|images-api\.nasa\.gov)/i, 'https://$1');
  let encoded = upgraded;
  if (/\s/.test(upgraded) || /[^\x20-\x7e]/.test(upgraded)) {
    encoded = encodeURI(upgraded);
  }
  return isHttpsUrl(encoded) ? encoded : null;
}

function upgradeNasaPreviewUrl(rawUrl) {
  const normalized = normalizeNasaMediaUrl(rawUrl);
  if (!normalized) {
    return null;
  }
  return normalized.replace(/~thumb(\.[a-z0-9]+)(?=$|\?)/i, '~large$1');
}

function mp4Priority(url) {
  const lower = url.toLowerCase();
  if (lower.includes('~large.mp4')) return 0;
  if (lower.includes('~medium.mp4')) return 1;
  if (lower.includes('~orig.mp4')) return 2;
  if (lower.includes('~small.mp4')) return 3;
  return 4;
}

function selectBestNasaMp4Url(collectionPayload) {
  const rawEntries = Array.isArray(collectionPayload)
    ? collectionPayload
    : toArray(collectionPayload?.collection?.items).map((entry) => entry?.href);

  const validUrls = [];
  for (const raw of rawEntries) {
    if (typeof raw !== 'string') continue;
    const normalized = normalizeNasaMediaUrl(raw);
    if (!normalized || !/\.mp4(?:$|\?)/i.test(normalized)) {
      continue;
    }
    validUrls.push(normalized);
  }

  if (validUrls.length === 0) {
    return null;
  }
  validUrls.sort((a, b) => mp4Priority(a) - mp4Priority(b));
  return validUrls[0];
}

function mapNasaItemToSummary(
  entry,
  { source = 'nasa', sourceLabel = 'NASA Vũ Trụ', genres = ['vu-tru-khoa-hoc', 'tai-lieu'] } = {}
) {
  const data = toArray(entry?.data)[0];
  const nasaId = String(data?.nasa_id || '').trim();
  if (!nasaId) {
    return null;
  }

  const links = toArray(entry?.links);
  const previewLink =
    links.find((l) => l?.rel === 'preview' && l?.href) ||
    links.find((l) => l?.render === 'image' && l?.href);
  const posterUrl = upgradeNasaPreviewUrl(previewLink?.href);
  if (!posterUrl) {
    return null;
  }

  const itemHref = normalizeNasaMediaUrl(entry?.href);
  const parsedDate = parseIsoReleaseDate(data.date_created);
  const releaseYear = parsedDate?.releaseYear ?? null;
  const releaseMonth = parsedDate?.releaseMonth ?? null;
  const releaseDate = parsedDate?.releaseDate ?? null;
  const slug = `ns:${encodeURIComponent(nasaId)}`;
  const title = String(data.title || nasaId).trim();

  itemMetaCache.set(nasaId, {
    title,
    description: data.description,
    posterUrl,
    releaseYear,
    releaseMonth,
    releaseDate,
    center: typeof data.center === 'string' && data.center.trim() ? data.center.trim() : null,
    itemHref,
  });

  return {
    id: deterministicUuid(`nasa:title:${nasaId}`),
    slug,
    type: 'movie',
    title,
    originalTitle: title,
    synopsis: normalizeSynopsis(data.description),
    releaseYear,
    releaseDate,
    releaseMonth,
    releaseLabel: formatReleaseLabel({ releaseYear, releaseMonth }),
    durationText: null,
    durationMinutes: null,
    status: 'completed',
    statusLabel: 'Hoàn tất',
    isUpcoming: false,
    isTheatrical: false,
    countryCode: 'us',
    countryName: 'Mỹ',
    ageRating: null,
    posterUrl,
    backdropUrl: posterUrl,
    quality: 'FHD',
    lang: 'Original',
    episodeCurrent: 'Full',
    rating: null,
    voteCount: null,
    imdbId: null,
    tmdbId: null,
    modifiedAt: releaseDate ? `${releaseDate}T00:00:00.000Z` : null,
    source,
    sourceLabel,
    drmProtected: false,
    genres: toCanonicalGenreObjects(genres),
  };
}

export async function getNasaFilms({ sourceKey = 'nasa', q = '', page = 1, limit = 24 } = {}) {
  const cleanKey = typeof sourceKey === 'string' && sourceKey.trim()
    ? sourceKey.trim().toLowerCase()
    : 'nasa';
  const cfg = NASA_SOURCE_MAP.get(cleanKey);
  if (!cfg) {
    throw new HttpError(400, `Unsupported NASA source: ${sourceKey}`);
  }

  const baseUrl = getBaseUrl();
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 24;
  const keyword = typeof q === 'string' ? q.trim() : '';
  const searchQuery = keyword
    ? (cleanKey === 'nasa' ? keyword : `${cfg.query} ${keyword}`)
    : cfg.query;

  const params = new URLSearchParams({
    media_type: 'video',
    q: searchQuery,
    page: String(safePage),
  });

  const payload = await fetchSafeJson(`${baseUrl}/search?${params.toString()}`, {
    cache: responseCache,
    cacheKey: `ns:search:${cfg.key}:${params.toString()}`,
    ttlMs: LIST_CACHE_TTL_MS,
    providerLabel: cfg.label,
  });

  const rawItems = toArray(payload?.collection?.items);
  const items = rawItems
    .map((entry) =>
      mapNasaItemToSummary(entry, {
        source: cfg.key,
        sourceLabel: cfg.label,
        genres: cfg.genres,
      })
    )
    .filter(Boolean)
    .slice(0, safeLimit);

  const totalHits = Number(payload?.collection?.metadata?.total_hits);
  return {
    items,
    total: Number.isFinite(totalHits) && totalHits > 0 ? totalHits : items.length,
    page: safePage,
    limit: safeLimit,
  };
}

export async function getNasaTitleBySlug(slug) {
  const nasaId = parseNasaSlug(slug);
  const fullSlug = `ns:${encodeURIComponent(nasaId)}`;
  const baseUrl = getBaseUrl();

  let meta = itemMetaCache.get(nasaId);
  if (!meta) {
    const searchPayload = await fetchSafeJson(
      `${baseUrl}/search?media_type=video&nasa_id=${encodeURIComponent(nasaId)}`,
      {
        cache: responseCache,
        cacheKey: `ns:id:${nasaId}`,
        ttlMs: DETAIL_CACHE_TTL_MS,
        providerLabel: 'NASA',
      }
    );
    const firstEntry = toArray(searchPayload?.collection?.items)[0];
    if (firstEntry) {
      mapNasaItemToSummary(firstEntry);
      meta = itemMetaCache.get(nasaId);
    }
  }

  let mp4Url = null;
  const candidateCollectionUrls = [];
  if (meta?.itemHref) {
    candidateCollectionUrls.push(meta.itemHref);
  }
  candidateCollectionUrls.push(`${baseUrl}/asset/${encodeURIComponent(nasaId)}`);
  candidateCollectionUrls.push(
    `https://images-assets.nasa.gov/video/${encodeURIComponent(nasaId)}/collection.json`
  );

  for (const collectionUrl of candidateCollectionUrls) {
    try {
      const collectionPayload = await fetchSafeJson(collectionUrl, {
        cache: responseCache,
        cacheKey: `ns:asset:${collectionUrl}`,
        ttlMs: DETAIL_CACHE_TTL_MS,
        providerLabel: 'NASA',
      });
      const candidate = selectBestNasaMp4Url(collectionPayload);
      if (candidate) {
        mp4Url = candidate;
        break;
      }
    } catch (err) {
      if (err instanceof HttpError && err.statusCode === 403) {
        throw err;
      }
    }
  }

  if (!mp4Url) {
    throw new HttpError(404, 'No playable MP4 stream found on NASA');
  }

  const titleId = deterministicUuid(`nasa:title:${nasaId}`);
  const episodeId = deterministicUuid(`nasa:episode:${nasaId}:full`);
  const episodeSlug = `${fullSlug}-full`;
  const title = meta?.title || nasaId;
  const synopsis = normalizeSynopsis(meta?.description);
  const posterUrl = meta?.posterUrl || null;
  const releaseYear = meta?.releaseYear ?? null;
  const releaseMonth = meta?.releaseMonth ?? null;
  const releaseDate = meta?.releaseDate ?? null;
  const maxResolution = mp4Url.includes('~small') ? '480p' : mp4Url.includes('~medium') ? '720p' : '1080p';
  const sources = [
    {
      id: deterministicUuid(`nasa:source:${nasaId}:mp4`),
      serverName: 'NASA MP4',
      label: 'NASA MP4',
      manifestUrl: mp4Url,
      streamType: 'mp4',
      isDefault: true,
    },
  ];

  episodeIndex.set(episodeId, {
    episodeId,
    titleId,
    titleSlug: fullSlug,
    titleType: 'movie',
    episodeSlug,
    episodeNumber: 1,
    manifestUrl: mp4Url,
    sources,
    streamType: 'mp4',
    durationSeconds: 0,
    isFreePreview: true,
    maxResolution,
    headers: {},
  });

  return {
    id: titleId,
    slug: fullSlug,
    type: 'movie',
    title,
    originalTitle: title,
    synopsis,
    releaseYear,
    releaseDate,
    releaseMonth,
    releaseLabel: formatReleaseLabel({ releaseYear, releaseMonth }),
    durationText: null,
    durationMinutes: null,
    status: 'completed',
    statusLabel: 'Hoàn tất',
    isUpcoming: false,
    isTheatrical: false,
    countryCode: 'us',
    countryName: 'Mỹ',
    ageRating: null,
    posterUrl,
    backdropUrl: posterUrl,
    quality: maxResolution === '1080p' ? 'FHD' : 'HD',
    lang: 'Original',
    episodeCurrent: 'Full',
    rating: null,
    voteCount: null,
    imdbId: null,
    tmdbId: null,
    modifiedAt: releaseDate ? `${releaseDate}T00:00:00.000Z` : null,
    source: 'nasa',
    sourceLabel: 'NASA Vũ Trụ',
    drmProtected: false,
    genres: toCanonicalGenreObjects(['vu-tru-khoa-hoc', 'tai-lieu']),
    trailerUrl: null,
    actors: [],
    directors: meta?.center ? [meta.center] : ['NASA'],
    countries: [{ id: deterministicUuid('country:us'), slug: 'us', name: 'Mỹ' }],
    episodeTotal: '1',
    showtimes: null,
    notify: null,
    alternativeNames: [],
    awards: null,
    writers: [],
    viewCount: null,
    relatedTitles: [],
    seoMeta: {
      source: 'nasa',
      nasaId,
      status: 'completed',
      statusLabel: 'Hoàn tất',
      isUpcoming: false,
    },
    seasons: [],
    episodes: [
      {
        id: episodeId,
        slug: episodeSlug,
        seasonNumber: null,
        episodeNumber: 1,
        title,
        synopsis,
        durationSeconds: 0,
        stillUrl: posterUrl,
        isFreePreview: true,
        drmProtected: false,
        availableServers: ['NASA MP4'],
      },
    ],
  };
}

export function resolveNasaEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return episodeIndex.get(episodeId) || null;
}

export function clearNasaCache() {
  responseCache.clear();
  episodeIndex.clear();
  itemMetaCache.clear();
}

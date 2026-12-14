import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import {
  createBoundedMap,
  createTtlCache,
  deterministicUuid,
  fetchSafeJson,
  formatReleaseLabel,
  normalizeSynopsis,
  parseIsoReleaseDate,
  toArray,
} from './provider-utils.js';

const LIST_CACHE_TTL_MS = 5 * 60 * 1000;
const DETAIL_CACHE_TTL_MS = 5 * 60 * 1000;
const HOST_RE = /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+$/i;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const responseCache = createTtlCache(200);
const episodeIndex = createBoundedMap(1000);

function getSearchBaseUrl() {
  if (!env.peerTubeSearchBaseUrl) {
    throw new HttpError(503, 'PEERTUBE_SEARCH_URL is not configured', 'Service Unavailable');
  }
  return env.peerTubeSearchBaseUrl;
}

function isHttpsUrl(rawUrl) {
  if (typeof rawUrl !== 'string') {
    return false;
  }
  try {
    return new URL(rawUrl.trim()).protocol === 'https:';
  } catch {
    return false;
  }
}

function parsePeerTubeSlug(slug) {
  if (!slug || typeof slug !== 'string') {
    throw new HttpError(400, 'Title slug is required');
  }
  const clean = slug.trim().replace(/^pt:/i, '');
  const sepIdx = clean.indexOf('~');
  if (sepIdx <= 0 || sepIdx >= clean.length - 1) {
    throw new HttpError(400, 'Invalid PeerTube title slug');
  }
  const host = clean.slice(0, sepIdx).trim().toLowerCase();
  const uuid = clean.slice(sepIdx + 1).trim().toLowerCase();
  if (!HOST_RE.test(host) || !UUID_RE.test(uuid)) {
    throw new HttpError(400, 'Invalid PeerTube title slug');
  }
  return { host, uuid };
}

function resolveImage(primary, fallback) {
  if (isHttpsUrl(primary)) return primary.trim();
  if (isHttpsUrl(fallback)) return fallback.trim();
  return null;
}

function resolutionHeight(file) {
  const idVal = Number(file?.resolution?.id);
  if (Number.isFinite(idVal) && idVal > 0) {
    return idVal;
  }
  const labelMatch = String(file?.resolution?.label || '').match(/(\d+)/);
  return labelMatch ? Number.parseInt(labelMatch[1], 10) : 0;
}

function resolutionStringFromHeight(height) {
  if (height >= 2160) return '2160p';
  if (height >= 1080) return '1080p';
  if (height >= 720) return '720p';
  if (height > 0 && height < 720) return '480p';
  return '1080p';
}

function pickBestMp4File(files) {
  const candidates = files.filter((file) => {
    const fileUrl = file?.fileDownloadUrl || file?.fileUrl;
    if (!isHttpsUrl(fileUrl)) {
      return false;
    }
    return /\.mp4(?:$|\?)/i.test(fileUrl) || /mp4/i.test(String(file?.mimeType || ''));
  });
  if (candidates.length === 0) {
    return null;
  }

  candidates.sort((a, b) => {
    const ha = resolutionHeight(a);
    const hb = resolutionHeight(b);
    const aCap = ha <= 1080 ? 0 : 1;
    const bCap = hb <= 1080 ? 0 : 1;
    if (aCap !== bCap) {
      return aCap - bCap;
    }
    if (hb !== ha) {
      return hb - ha;
    }
    return (Number(b.size) || 0) - (Number(a.size) || 0);
  });

  return candidates[0];
}

function mapSummaryItem(item) {
  const host = String(item.account?.host || '').trim().toLowerCase();
  const uuid = String(item.uuid || '').trim().toLowerCase();
  const slug = `pt:${host}~${uuid}`;
  const title = String(item.name || uuid).trim();
  const parsedDate = parseIsoReleaseDate(item.publishedAt);
  const releaseYear = parsedDate?.releaseYear ?? null;
  const releaseMonth = parsedDate?.releaseMonth ?? null;
  const releaseDate = parsedDate?.releaseDate ?? null;
  const durationSeconds = Math.max(0, Math.round(Number(item.duration) || 0));
  const durationMinutes = durationSeconds > 0 ? Math.max(1, Math.round(durationSeconds / 60)) : null;
  const durationText = durationMinutes ? `${durationMinutes} phút` : null;
  const posterUrl = resolveImage(item.thumbnailUrl, item.previewUrl);
  const backdropUrl = resolveImage(item.previewUrl, item.thumbnailUrl) || posterUrl;

  return {
    id: deterministicUuid(`peertube:title:${host}:${uuid}`),
    slug,
    type: 'movie',
    title,
    originalTitle: null,
    synopsis: normalizeSynopsis(item.description),
    releaseYear,
    releaseDate,
    releaseMonth,
    releaseLabel: formatReleaseLabel({ releaseYear, releaseMonth }),
    durationText,
    durationMinutes,
    status: 'completed',
    statusLabel: 'Hoàn tất',
    isUpcoming: false,
    isTheatrical: false,
    countryCode: null,
    countryName: 'Quốc tế',
    ageRating: null,
    posterUrl,
    backdropUrl,
    quality: 'HD',
    lang: typeof item.language?.label === 'string' ? item.language.label.trim() || null : null,
    episodeCurrent: 'Full',
    rating: null,
    voteCount: null,
    imdbId: null,
    tmdbId: null,
    modifiedAt: typeof item.publishedAt === 'string' ? item.publishedAt.trim() || null : null,
    source: 'peertube',
    sourceLabel: 'PeerTube',
    drmProtected: false,
    genres: [
      {
        id: deterministicUuid('genre:phim-doc-lap'),
        slug: 'phim-doc-lap',
        name: 'Phim độc lập',
      },
    ],
  };
}

export async function getPeerTubeFilms({ q = '', page = 1, limit = 24 } = {}) {
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 24;
  const keyword = typeof q === 'string' ? q.trim() : '';
  const offset = (safePage - 1) * safeLimit;

  const params = new URLSearchParams({
    count: String(safeLimit),
    start: String(offset),
    categoryOneOf: '2',
    nsfw: 'false',
    sort: '-views',
    durationMin: keyword ? '600' : '1800',
  });
  if (keyword) {
    params.set('search', keyword);
  }

  const url = `${getSearchBaseUrl()}/api/v1/search/videos?${params.toString()}`;
  const payload = await fetchSafeJson(url, {
    cache: responseCache,
    cacheKey: `pt:search:${params.toString()}`,
    ttlMs: LIST_CACHE_TTL_MS,
    providerLabel: 'PeerTube',
  });

  const rawItems = Array.isArray(payload?.data) ? payload.data : [];
  const validItems = rawItems
    .filter(
      (item) =>
        typeof item?.uuid === 'string' &&
        UUID_RE.test(item.uuid.trim()) &&
        typeof item?.account?.host === 'string' &&
        HOST_RE.test(item.account.host.trim())
    )
    .map(mapSummaryItem);

  const total = Number(payload?.total) || validItems.length;
  return {
    items: validItems.slice(0, safeLimit),
    total,
    page: safePage,
    limit: safeLimit,
  };
}

export async function getPeerTubeTitleBySlug(slug) {
  const { host, uuid } = parsePeerTubeSlug(slug);
  const fullSlug = `pt:${host}~${uuid}`;
  const detailUrl = `https://${host}/api/v1/videos/${uuid}`;

  const payload = await fetchSafeJson(detailUrl, {
    cache: responseCache,
    cacheKey: `pt:video:${host}:${uuid}`,
    ttlMs: DETAIL_CACHE_TTL_MS,
    providerLabel: 'PeerTube',
  });

  if (!payload || !payload.uuid) {
    throw new HttpError(404, 'Title not found on PeerTube');
  }

  const sources = [];
  const hlsPlaylistUrl = toArray(payload.streamingPlaylists)
    .map((pl) => pl?.playlistUrl)
    .find((u) => isHttpsUrl(u));
  if (hlsPlaylistUrl) {
    sources.push({
      id: deterministicUuid(`peertube:source:${host}:${uuid}:hls`),
      serverName: 'PeerTube HLS',
      label: 'PeerTube HLS',
      manifestUrl: hlsPlaylistUrl.trim(),
      streamType: 'hls',
      isDefault: false,
    });
  }

  const allFiles = [
    ...toArray(payload.files),
    ...toArray(payload.streamingPlaylists?.[0]?.files),
  ];
  const bestMp4 = pickBestMp4File(allFiles);
  if (bestMp4) {
    const mp4Url = (bestMp4.fileDownloadUrl || bestMp4.fileUrl).trim();
    sources.push({
      id: deterministicUuid(`peertube:source:${host}:${uuid}:mp4`),
      serverName: 'PeerTube MP4',
      label: 'PeerTube MP4',
      manifestUrl: mp4Url,
      streamType: 'mp4',
      isDefault: false,
    });
  }

  if (typeof payload.embedPath === 'string' && payload.embedPath.trim().startsWith('/')) {
    sources.push({
      id: deterministicUuid(`peertube:source:${host}:${uuid}:embed`),
      serverName: 'PeerTube Embed',
      label: 'PeerTube Embed',
      manifestUrl: `https://${host}${payload.embedPath.trim()}`,
      streamType: 'embed',
      isDefault: false,
    });
  }

  if (sources.length === 0) {
    throw new HttpError(404, 'No playable stream found on PeerTube');
  }

  sources[0].isDefault = true;

  const highestHeight = allFiles.reduce(
    (max, file) => Math.max(max, resolutionHeight(file)),
    0
  );
  const maxResolution = highestHeight > 0 ? resolutionStringFromHeight(highestHeight) : '1080p';

  const parsedDate = parseIsoReleaseDate(payload.publishedAt);
  const releaseYear = parsedDate?.releaseYear ?? null;
  const releaseMonth = parsedDate?.releaseMonth ?? null;
  const releaseDate = parsedDate?.releaseDate ?? null;
  const durationSeconds = Math.max(0, Math.round(Number(payload.duration) || 0));
  const durationMinutes = durationSeconds > 0 ? Math.max(1, Math.round(durationSeconds / 60)) : null;
  const durationText = durationMinutes ? `${durationMinutes} phút` : null;

  const thumbUrl = isHttpsUrl(payload.thumbnailPath)
    ? payload.thumbnailPath.trim()
    : payload.thumbnailPath && String(payload.thumbnailPath).startsWith('/')
      ? `https://${host}${payload.thumbnailPath}`
      : isHttpsUrl(payload.thumbnailUrl)
        ? payload.thumbnailUrl.trim()
        : null;
  const previewUrl = isHttpsUrl(payload.previewPath)
    ? payload.previewPath.trim()
    : payload.previewPath && String(payload.previewPath).startsWith('/')
      ? `https://${host}${payload.previewPath}`
      : isHttpsUrl(payload.previewUrl)
        ? payload.previewUrl.trim()
        : thumbUrl;
  const posterUrl = thumbUrl || previewUrl;
  const backdropUrl = previewUrl || posterUrl;

  const creatorName =
    String(payload.channel?.displayName || payload.account?.displayName || payload.account?.name || '').trim() ||
    null;

  const titleId = deterministicUuid(`peertube:title:${host}:${uuid}`);
  const episodeId = deterministicUuid(`peertube:episode:${host}:${uuid}:full`);
  const defaultSource = sources[0];

  episodeIndex.set(episodeId, {
    episodeId,
    titleId,
    titleSlug: fullSlug,
    titleType: 'movie',
    episodeSlug: `${fullSlug}-full`,
    episodeNumber: 1,
    manifestUrl: defaultSource.manifestUrl,
    sources,
    streamType: defaultSource.streamType,
    durationSeconds,
    isFreePreview: true,
    maxResolution,
    headers: {},
  });

  const title = String(payload.name || uuid).trim();
  const synopsis = normalizeSynopsis(payload.description);

  return {
    id: titleId,
    slug: fullSlug,
    type: 'movie',
    title,
    originalTitle: null,
    synopsis,
    releaseYear,
    releaseDate,
    releaseMonth,
    releaseLabel: formatReleaseLabel({ releaseYear, releaseMonth }),
    durationText,
    durationMinutes,
    status: 'completed',
    statusLabel: 'Hoàn tất',
    isUpcoming: false,
    isTheatrical: false,
    countryCode: null,
    countryName: 'Quốc tế',
    ageRating: null,
    posterUrl,
    backdropUrl,
    quality: maxResolution === '1080p' || maxResolution === '2160p' ? 'FHD' : 'HD',
    lang: typeof payload.language?.label === 'string' ? payload.language.label.trim() || null : null,
    episodeCurrent: 'Full',
    rating: null,
    voteCount: null,
    imdbId: null,
    tmdbId: null,
    modifiedAt: typeof payload.publishedAt === 'string' ? payload.publishedAt.trim() || null : null,
    source: 'peertube',
    sourceLabel: 'PeerTube',
    drmProtected: false,
    genres: [
      {
        id: deterministicUuid('genre:phim-doc-lap'),
        slug: 'phim-doc-lap',
        name: 'Phim độc lập',
      },
    ],
    trailerUrl: null,
    actors: [],
    directors: creatorName ? [creatorName] : [],
    countries: [{ id: deterministicUuid('country:quoc-te'), slug: 'quoc-te', name: 'Quốc tế' }],
    episodeTotal: '1',
    showtimes: null,
    notify: null,
    alternativeNames: [],
    awards: null,
    writers: [],
    viewCount: Number.isInteger(payload.views) ? payload.views : null,
    relatedTitles: [],
    seoMeta: {
      source: 'peertube',
      host,
      uuid,
      status: 'completed',
      statusLabel: 'Hoàn tất',
      isUpcoming: false,
      durationText,
    },
    seasons: [],
    episodes: [
      {
        id: episodeId,
        slug: `${fullSlug}-full`,
        seasonNumber: null,
        episodeNumber: 1,
        title,
        synopsis,
        durationSeconds,
        stillUrl: backdropUrl,
        isFreePreview: true,
        drmProtected: false,
        availableServers: sources.map((s) => s.serverName),
      },
    ],
  };
}

export function resolvePeerTubeEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return episodeIndex.get(episodeId) || null;
}

export function clearPeerTubeCache() {
  responseCache.clear();
  episodeIndex.clear();
}

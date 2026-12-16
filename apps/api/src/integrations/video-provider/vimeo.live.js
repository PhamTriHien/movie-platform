import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import {
  createBoundedMap,
  createTtlCache,
  deterministicUuid,
  fetchSafeJson,
  formatReleaseLabel,
  inferQualityFromHeight,
  matchesSearchKeyword,
  normalizeDurationFromSeconds,
  normalizeSynopsis,
  parseIsoReleaseDate,
  resolutionStringFromHeight,
  resolveHttpsImage,
} from './provider-utils.js';
import { toCanonicalGenreObjects } from './taxonomy.js';

const LIST_CACHE_TTL_MS = 5 * 60 * 1000;
const DETAIL_CACHE_TTL_MS = 5 * 60 * 1000;
const VIMEO_ID_RE = /^\d{4,15}$/;

export const VIMEO_SOURCES = [
  { key: 'vimeo', channel: 'staffpicks', label: 'Vimeo Staff Picks', genres: ['phim-doc-lap', 'phim-ngan'] },
  { key: 'vm_shortweek', channel: 'shortoftheweek', label: 'Vimeo Short of the Week', genres: ['phim-ngan', 'phim-doc-lap'] },
  { key: 'vm_doc', channel: 'documentaryfilm', label: 'Vimeo Tài Liệu', genres: ['tai-lieu', 'phim-doc-lap'] },
  { key: 'vm_anim', channel: 'animation', label: 'Vimeo Hoạt Hình', genres: ['hoat-hinh', 'phim-doc-lap'] },
  { key: 'vm_scifi', channel: 'scifi', label: 'Vimeo Khoa Học Viễn Tưởng', genres: ['khoa-hoc-vien-tuong', 'phim-doc-lap'] },
  { key: 'vm_comedy', channel: 'comedy', label: 'Vimeo Hài Hước', genres: ['hai-huoc', 'phim-doc-lap'] },
  { key: 'vm_drama', channel: 'drama', label: 'Vimeo Chính Kịch', genres: ['chinh-kich', 'phim-doc-lap'] },
  { key: 'vm_noir', channel: 'noir', label: 'Vimeo Hình Sự & Noir', genres: ['hinh-su', 'phim-doc-lap'] },
  { key: 'vm_shorts', channel: 'shortfilms', label: 'Vimeo Phim Ngắn', genres: ['phim-ngan', 'phim-doc-lap'] },
  { key: 'vm_best', channel: 'bestoftheyear', label: 'Vimeo Tuyển Chọn Năm', genres: ['phim-doc-lap'] },
  { key: 'vm_exp', channel: 'experimental', label: 'Vimeo Nghệ Thuật', genres: ['phim-doc-lap', 'phim-ngan'] },
  { key: 'vm_travel', channel: 'travel', label: 'Vimeo Du Lịch & Khám Phá', genres: ['tai-lieu', 'phim-doc-lap'] },
  { key: 'vm_beyondshort', channel: 'beyondtheshort', label: 'Vimeo Beyond the Short', genres: ['phim-ngan', 'phim-doc-lap'] },
  { key: 'vm_filmshortage', channel: 'filmshortage', label: 'Vimeo Film Shortage', genres: ['phim-ngan', 'chinh-kich'] },
  { key: 'vm_nobudge', channel: 'nobudge', label: 'Vimeo NoBudge Indie', genres: ['phim-doc-lap', 'phim-ngan'] },
  { key: 'vm_premieres', channel: 'premieres', label: 'Vimeo Staff Premieres', genres: ['phim-doc-lap', 'phim-ngan'] },
  { key: 'vm_sundance', channel: 'sundanceshorts', label: 'Vimeo Sundance Shorts', genres: ['phim-ngan', 'phim-doc-lap'] },
  { key: 'vm_oscars', channel: 'oscars', label: 'Vimeo Oscar Shorts', genres: ['phim-ngan', 'kinh-dien'] },
  { key: 'vm_winecoffee', channel: 'wineaftercoffee', label: 'Vimeo Wine After Coffee', genres: ['hoat-hinh', 'phim-ngan'] },
  { key: 'vm_allanim', channel: 'everythinganimated', label: 'Vimeo Everything Animated', genres: ['hoat-hinh'] },
  { key: 'vm_motion', channel: 'motionographer', label: 'Vimeo Motionographer VFX', genres: ['hoat-hinh', 'phim-ngan'] },
  { key: 'vm_supinfocom', channel: 'supinfocom', label: 'Vimeo Supinfocom 3D', genres: ['hoat-hinh', 'phim-ngan'] },
  { key: 'vm_sheridan', channel: 'sheridan', label: 'Vimeo Sheridan Animation', genres: ['hoat-hinh', 'phim-ngan'] },
  { key: 'vm_animshorts', channel: 'animatedshorts', label: 'Vimeo Hoạt Hình Ngắn', genres: ['hoat-hinh', 'phim-ngan'] },
  { key: 'vm_gobelins', channel: 'gobelins', label: 'Vimeo Gobelins Paris', genres: ['hoat-hinh', 'phim-ngan'] },
  { key: 'vm_annecy', channel: 'annecy', label: 'Vimeo Liên Hoan Phim Annecy', genres: ['hoat-hinh', 'phim-ngan'] },
  { key: 'vm_docu', channel: 'documentary', label: 'Vimeo Phim Tài Liệu Chọn Lọc', genres: ['tai-lieu'] },
  { key: 'vm_nowness', channel: 'nowness', label: 'Vimeo NOWNESS Nghệ Thuật', genres: ['phim-doc-lap', 'am-nhac'] },
  { key: 'vm_nonfiction', channel: 'nonfiction', label: 'Vimeo Tài Liệu Phi Hư Cấu', genres: ['tai-lieu'] },
  { key: 'vm_horror', channel: 'horrorshorts', label: 'Vimeo Kinh Dị Ngắn', genres: ['kinh-di', 'phim-ngan'] },
  { key: 'vm_booooooom', channel: 'booooooom', label: 'Vimeo BOOOOOOOM Cinema', genres: ['phim-doc-lap', 'am-nhac'] },
  { key: 'vm_musicvid', channel: 'musicvideos', label: 'Vimeo Phim Ca Nhạc', genres: ['am-nhac', 'phim-ngan'] },
];

const VIMEO_SOURCE_MAP = new Map(VIMEO_SOURCES.map((src) => [src.key, src]));
export const VIMEO_SOURCE_KEYS = VIMEO_SOURCES.map((src) => src.key);

const responseCache = createTtlCache(600);
const episodeIndex = createBoundedMap(2500);

export function isVimeoSource(sourceKey) {
  return typeof sourceKey === 'string' && VIMEO_SOURCE_MAP.has(sourceKey.trim().toLowerCase());
}

function getBaseUrl() {
  if (!env.vimeoApiBaseUrl) {
    throw new HttpError(503, 'VIMEO_API_URL is not configured', 'Service Unavailable');
  }
  return env.vimeoApiBaseUrl;
}

function parseVimeoSlug(slug) {
  if (!slug || typeof slug !== 'string') {
    throw new HttpError(400, 'Title slug is required');
  }
  const videoId = slug.trim().replace(/^vm:/i, '').trim();
  if (!VIMEO_ID_RE.test(videoId)) {
    throw new HttpError(400, 'Invalid Vimeo title slug');
  }
  return videoId;
}

function resolveVimeoThumb(item) {
  const resolved =
    resolveHttpsImage(item?.thumbnail_large, item?.thumbnail_medium) ||
    resolveHttpsImage(item?.thumbnail_small);
  if (!resolved) {
    return null;
  }
  try {
    const parsed = new URL(resolved);
    if (parsed.hostname.toLowerCase() === 'i.vimeocdn.com') {
      return resolved.replace(/_640(?=(?:x\d+)?(?:\.[a-z0-9]+)?(?:\?|$))/i, '_1280');
    }
  } catch {
    return resolved;
  }
  return resolved;
}

function isQualifiedVimeoItem(item) {
  const videoId = String(item?.id ?? '').trim();
  if (!VIMEO_ID_RE.test(videoId)) {
    return false;
  }
  if (item.embed_privacy !== 'anywhere') {
    return false;
  }
  return Boolean(resolveVimeoThumb(item));
}

function mapVimeoSummary(item, { source = 'vimeo', sourceLabel = 'Vimeo Staff Picks', genres = ['phim-doc-lap'] } = {}) {
  const videoId = String(item.id).trim();
  const slug = `vm:${videoId}`;
  const title = String(item.title || videoId).trim();
  const rawDate = typeof item.upload_date === 'string' ? item.upload_date.trim().replace(' ', 'T') : null;
  const parsedDate = parseIsoReleaseDate(rawDate);
  const releaseYear = parsedDate?.releaseYear ?? null;
  const releaseMonth = parsedDate?.releaseMonth ?? null;
  const releaseDate = parsedDate?.releaseDate ?? null;
  const { durationMinutes, durationText } = normalizeDurationFromSeconds(item.duration);
  const posterUrl = resolveVimeoThumb(item);
  const height = Number(item.height) || 0;

  return {
    id: deterministicUuid(`vimeo:title:${videoId}`),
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
    backdropUrl: posterUrl,
    quality: inferQualityFromHeight(height),
    lang: null,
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

export async function getVimeoFilms({ sourceKey = 'vimeo', q = '', page = 1, limit = 24 } = {}) {
  const cleanKey = typeof sourceKey === 'string' && sourceKey.trim()
    ? sourceKey.trim().toLowerCase()
    : 'vimeo';
  const cfg = VIMEO_SOURCE_MAP.get(cleanKey);
  if (!cfg) {
    throw new HttpError(400, `Unsupported Vimeo source: ${sourceKey}`);
  }

  const baseUrl = getBaseUrl();
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 24;
  const keyword = typeof q === 'string' ? q.trim() : '';

  let payload;
  try {
    payload = await fetchSafeJson(
      `${baseUrl}/channel/${encodeURIComponent(cfg.channel)}/videos.json?page=${safePage}`,
      {
        cache: responseCache,
        cacheKey: `vm:chan:${cfg.channel}:p${safePage}`,
        ttlMs: LIST_CACHE_TTL_MS,
        providerLabel: cfg.label,
      }
    );
  } catch (err) {
    if (err instanceof HttpError && err.statusCode === 404) {
      return { items: [], total: 0, page: safePage, limit: safeLimit };
    }
    throw err;
  }

  const rawList = Array.isArray(payload)
    ? payload
    : Array.isArray(payload?.videos)
      ? payload.videos
      : [];
  const keywordLower = keyword.toLowerCase();
  const validItems = rawList
    .filter((item) => isQualifiedVimeoItem(item))
    .filter((item) =>
      matchesSearchKeyword([item.title, item.description, item.tags, item.user_name], keywordLower)
    )
    .map((item) =>
      mapVimeoSummary(item, {
        source: cfg.key,
        sourceLabel: cfg.label,
        genres: cfg.genres,
      })
    );

  return {
    items: validItems.slice(0, safeLimit),
    total: validItems.length,
    page: safePage,
    limit: safeLimit,
  };
}

export async function getVimeoTitleBySlug(slug) {
  const videoId = parseVimeoSlug(slug);
  const fullSlug = `vm:${videoId}`;
  const baseUrl = getBaseUrl();

  const payload = await fetchSafeJson(`${baseUrl}/video/${encodeURIComponent(videoId)}.json`, {
    cache: responseCache,
    cacheKey: `vm:video:${videoId}`,
    ttlMs: DETAIL_CACHE_TTL_MS,
    providerLabel: 'Vimeo',
  });

  const video = Array.isArray(payload) ? payload[0] : payload;
  if (!video || !video.id) {
    throw new HttpError(404, 'Title not found on Vimeo');
  }
  if (video.embed_privacy && video.embed_privacy !== 'anywhere') {
    throw new HttpError(404, 'Vimeo video cannot be embedded');
  }

  const summary = mapVimeoSummary(video);
  const durationSeconds = Math.max(0, Math.round(Number(video.duration) || 0));
  const height = Number(video.height) || 0;
  const maxResolution = height > 0 ? resolutionStringFromHeight(height) : '1080p';
  const manifestUrl = `https://player.vimeo.com/video/${videoId}`;
  const episodeId = deterministicUuid(`vimeo:episode:${videoId}:full`);
  const episodeSlug = `${fullSlug}-full`;
  const sources = [
    {
      id: deterministicUuid(`vimeo:source:${videoId}:embed`),
      serverName: 'Vimeo',
      label: 'Vimeo',
      manifestUrl,
      streamType: 'embed',
      isDefault: true,
    },
  ];

  episodeIndex.set(episodeId, {
    episodeId,
    titleId: summary.id,
    titleSlug: fullSlug,
    titleType: 'movie',
    episodeSlug,
    episodeNumber: 1,
    manifestUrl,
    sources,
    streamType: 'embed',
    durationSeconds,
    isFreePreview: true,
    maxResolution,
    headers: {},
  });

  const creator = typeof video.user_name === 'string' && video.user_name.trim()
    ? video.user_name.trim()
    : null;

  return {
    ...summary,
    trailerUrl: null,
    actors: [],
    directors: creator ? [creator] : [],
    countries: [{ id: deterministicUuid('country:quoc-te'), slug: 'quoc-te', name: 'Quốc tế' }],
    episodeTotal: '1',
    showtimes: null,
    notify: null,
    alternativeNames: [],
    awards: null,
    writers: [],
    viewCount: Number.isInteger(video.stats_number_of_plays) ? video.stats_number_of_plays : null,
    relatedTitles: [],
    seoMeta: {
      source: 'vimeo',
      videoId,
      status: 'completed',
      statusLabel: 'Hoàn tất',
      isUpcoming: false,
      durationText: summary.durationText,
    },
    seasons: [],
    episodes: [
      {
        id: episodeId,
        slug: episodeSlug,
        seasonNumber: null,
        episodeNumber: 1,
        title: summary.title,
        synopsis: summary.synopsis,
        durationSeconds,
        stillUrl: summary.backdropUrl,
        isFreePreview: true,
        drmProtected: false,
        availableServers: ['Vimeo'],
      },
    ],
  };
}

export function resolveVimeoEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return episodeIndex.get(episodeId) || null;
}

export function clearVimeoCache() {
  responseCache.clear();
  episodeIndex.clear();
}

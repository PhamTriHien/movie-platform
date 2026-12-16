import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import {
  createBoundedMap,
  createTtlCache,
  deterministicUuid,
  fetchSafeJson,
  formatReleaseLabel,
  inferQualityFromHeight,
  isHttpsUrl,
  matchesSearchKeyword,
  normalizeDurationFromSeconds,
  normalizeSynopsis,
  parseReleaseYear,
  resolutionStringFromHeight,
  resolveHttpsImage,
  toArray,
} from './provider-utils.js';
import { toCanonicalGenreObjects } from './taxonomy.js';

const LIST_CACHE_TTL_MS = 10 * 60 * 1000;
const DETAIL_CACHE_TTL_MS = 10 * 60 * 1000;
const PAGE_ID_RE = /^\d{1,12}$/;

export const WIKIMEDIA_USER_AGENT =
  'MoviePlatform/1.0 (https://github.com/PhamTriHien/movie-platform)';

export const WIKIMEDIA_SOURCES = [
  {
    key: 'wikimedia',
    category: 'Category:Animated_short_films',
    label: 'Wikimedia Hoạt Hình Ngắn',
    genres: ['hoat-hinh', 'phim-ngan', 'kinh-dien'],
  },
  {
    key: 'wm_cartoons',
    category: 'Category:Cartoons',
    label: 'Wikimedia Hoạt Hình',
    genres: ['hoat-hinh', 'kinh-dien'],
  },
  {
    key: 'wm_anim',
    category: 'Category:Animated_films',
    label: 'Wikimedia Phim Hoạt Hình',
    genres: ['hoat-hinh', 'kinh-dien'],
  },
  {
    key: 'wm_shorts',
    category: 'Category:Short_films',
    label: 'Wikimedia Phim Ngắn',
    genres: ['phim-ngan', 'kinh-dien'],
  },
  {
    key: 'wm_doc',
    category: 'Category:Documentary_films_from_the_United_States',
    label: 'Wikimedia Phim Tài Liệu',
    genres: ['tai-lieu', 'lich-su', 'kinh-dien'],
  },
  {
    key: 'wm_silent',
    category: 'Category:Silent_films_videos',
    label: 'Wikimedia Phim Câm Cổ',
    genres: ['kinh-dien'],
  },
  {
    key: 'wm_comedy',
    category: 'Category:Comedy_films_videos',
    label: 'Wikimedia Phim Hài Cổ',
    genres: ['hai-huoc', 'kinh-dien'],
  },
  {
    key: 'wm_western',
    category: 'Category:Western_film_videos',
    label: 'Wikimedia Phim Viễn Tây',
    genres: ['hanh-dong', 'kinh-dien'],
  },
  {
    key: 'wm_horror',
    category: 'Category:Horror_films_videos',
    label: 'Wikimedia Phim Kinh Dị Cổ',
    genres: ['kinh-di', 'kinh-dien'],
  },
  {
    key: 'wm_chaplin',
    category: 'Category:Videos_of_Charlie_Chaplin',
    label: 'Wikimedia Charlie Chaplin',
    genres: ['hai-huoc', 'kinh-dien'],
  },
  {
    key: 'wm_soviet_anim',
    category: 'Category:Videos_of_animated_films_of_the_Soviet_Union',
    label: 'Wikimedia Hoạt Hình Liên Xô',
    genres: ['hoat-hinh', 'kinh-dien'],
  },
  {
    key: 'wm_stopmotion',
    category: 'Category:Stop-motion_animated_films',
    label: 'Wikimedia Hoạt Hình Stop-Motion',
    genres: ['hoat-hinh', 'phim-ngan'],
  },
  {
    key: 'wm_bw_cartoons',
    category: 'Category:Black_and_white_videos_of_cartoons',
    label: 'Wikimedia Hoạt Hình Trắng Đen',
    genres: ['hoat-hinh', 'kinh-dien'],
  },
  {
    key: 'wm_doc_vid',
    category: 'Category:Documentary_films_videos',
    label: 'Wikimedia Tư Liệu Video',
    genres: ['tai-lieu', 'lich-su'],
  },
  {
    key: 'wm_prelinger',
    category: 'Category:Videos_from_the_Prelinger_Archives',
    label: 'Wikimedia Prelinger Archives',
    genres: ['tai-lieu', 'lich-su'],
  },
  {
    key: 'wm_usgov',
    category: 'Category:Videos_of_films_from_the_United_States_government',
    label: 'Wikimedia Tư Liệu Lịch Sử Mỹ',
    genres: ['tai-lieu', 'lich-su'],
  },
  {
    key: 'wm_publicdomain',
    category: 'Category:Videos_of_films_in_the_public_domain',
    label: 'Wikimedia Điện Ảnh Công Cộng',
    genres: ['kinh-dien'],
  },
  {
    key: 'wm_trailers',
    category: 'Category:Film_trailer_videos',
    label: 'Wikimedia Trailer Kinh Điển',
    genres: ['kinh-dien'],
  },
];

const WIKIMEDIA_SOURCE_MAP = new Map(WIKIMEDIA_SOURCES.map((src) => [src.key, src]));
export const WIKIMEDIA_SOURCE_KEYS = WIKIMEDIA_SOURCES.map((src) => src.key);

const responseCache = createTtlCache(500);
const episodeIndex = createBoundedMap(2500);

export function isWikimediaSource(sourceKey) {
  return typeof sourceKey === 'string' && WIKIMEDIA_SOURCE_MAP.has(sourceKey.trim().toLowerCase());
}

function getBaseUrl() {
  if (!env.wikimediaApiBaseUrl) {
    throw new HttpError(503, 'WIKIMEDIA_API_URL is not configured', 'Service Unavailable');
  }
  return env.wikimediaApiBaseUrl;
}

function parseWikimediaSlug(slug) {
  if (!slug || typeof slug !== 'string') {
    throw new HttpError(400, 'Title slug is required');
  }
  const pageId = slug.trim().replace(/^wm:/i, '').trim();
  if (!PAGE_ID_RE.test(pageId)) {
    throw new HttpError(400, 'Invalid Wikimedia title slug');
  }
  return pageId;
}

function cleanMediaTitle(rawTitle, fallback) {
  const cleaned = String(rawTitle || fallback || '')
    .replace(/^File:/i, '')
    .replace(/\.(?:webm|mp4|ogv|mov|mkv)$/i, '')
    .replace(/_/g, ' ')
    .trim();
  return cleaned || String(fallback || '');
}

function getVideoInfoRecord(page) {
  const info = toArray(page?.videoinfo)[0] || toArray(page?.imageinfo)[0];
  if (!info || typeof info !== 'object') {
    return null;
  }
  const mime = String(info.mime || '').trim().toLowerCase();
  if (mime !== 'video/webm' && mime !== 'video/mp4') {
    return null;
  }
  if (!isHttpsUrl(info.url) || !isHttpsUrl(info.thumburl)) {
    return null;
  }
  return info;
}

function mapPageToSummary(
  page,
  info,
  { source = 'wikimedia', sourceLabel = 'Wikimedia Hoạt Hình Ngắn', genres = ['kinh-dien'] } = {}
) {
  const pageId = String(page.pageid).trim();
  const slug = `wm:${pageId}`;
  const title = cleanMediaTitle(page.title, pageId);
  const extmeta = info.extmetadata && typeof info.extmetadata === 'object' ? info.extmetadata : {};
  const rawDesc = extmeta.ImageDescription?.value || null;
  const rawDate = extmeta.DateTimeOriginal?.value || null;
  const releaseYear = parseReleaseYear(rawDate);
  const { durationMinutes, durationText } = normalizeDurationFromSeconds(info.duration);
  const posterUrl = resolveHttpsImage(info.thumburl);
  const height = Number(info.height) || 0;

  return {
    id: deterministicUuid(`wikimedia:title:${pageId}`),
    slug,
    type: 'movie',
    title,
    originalTitle: title,
    synopsis: normalizeSynopsis(rawDesc),
    releaseYear,
    releaseDate: null,
    releaseMonth: null,
    releaseLabel: formatReleaseLabel({ releaseYear, releaseMonth: null }),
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
    lang: 'Original',
    episodeCurrent: 'Full',
    rating: null,
    voteCount: null,
    imdbId: null,
    tmdbId: null,
    modifiedAt: typeof page.touched === 'string' ? page.touched.trim() || null : null,
    source,
    sourceLabel,
    drmProtected: false,
    genres: toCanonicalGenreObjects(genres),
  };
}

export async function getWikimediaFilms({ sourceKey = 'wikimedia', q = '', page = 1, limit = 24 } = {}) {
  const cleanKey = typeof sourceKey === 'string' && sourceKey.trim()
    ? sourceKey.trim().toLowerCase()
    : 'wikimedia';
  const cfg = WIKIMEDIA_SOURCE_MAP.get(cleanKey);
  if (!cfg) {
    throw new HttpError(400, `Unsupported Wikimedia source: ${sourceKey}`);
  }

  const baseUrl = getBaseUrl();
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 24;
  const keyword = typeof q === 'string' ? q.trim() : '';

  const params = new URLSearchParams({
    action: 'query',
    generator: 'categorymembers',
    gcmtitle: cfg.category,
    gcmtype: 'file',
    gcmlimit: '50',
    prop: 'videoinfo|info',
    viprop: 'url|size|mime|extmetadata|derivatives',
    viurlwidth: '1280',
    format: 'json',
    origin: '*',
  });

  const payload = await fetchSafeJson(`${baseUrl}?${params.toString()}`, {
    cache: responseCache,
    cacheKey: `wm:cat:${cfg.key}`,
    ttlMs: LIST_CACHE_TTL_MS,
    providerLabel: cfg.label,
    headers: { 'user-agent': WIKIMEDIA_USER_AGENT },
  });

  const pages = Object.values(payload?.query?.pages || {});
  const keywordLower = keyword.toLowerCase();
  const summaries = [];

  for (const pageObj of pages) {
    if (!pageObj || !PAGE_ID_RE.test(String(pageObj.pageid ?? '').trim())) {
      continue;
    }
    const info = getVideoInfoRecord(pageObj);
    if (!info) {
      continue;
    }
    const summary = mapPageToSummary(pageObj, info, {
      source: cfg.key,
      sourceLabel: cfg.label,
      genres: cfg.genres,
    });
    if (keywordLower && !matchesSearchKeyword([summary.title, summary.synopsis], keywordLower)) {
      continue;
    }
    summaries.push(summary);
  }

  const offset = (safePage - 1) * safeLimit;
  return {
    items: summaries.slice(offset, offset + safeLimit),
    total: summaries.length,
    page: safePage,
    limit: safeLimit,
  };
}

export async function getWikimediaTitleBySlug(slug) {
  const pageId = parseWikimediaSlug(slug);
  const fullSlug = `wm:${pageId}`;
  const baseUrl = getBaseUrl();

  const params = new URLSearchParams({
    action: 'query',
    pageids: pageId,
    prop: 'videoinfo|info',
    viprop: 'url|size|mime|extmetadata|derivatives',
    viurlwidth: '1280',
    format: 'json',
    origin: '*',
  });

  const payload = await fetchSafeJson(`${baseUrl}?${params.toString()}`, {
    cache: responseCache,
    cacheKey: `wm:detail:${pageId}`,
    ttlMs: DETAIL_CACHE_TTL_MS,
    providerLabel: 'Wikimedia Commons',
    headers: { 'user-agent': WIKIMEDIA_USER_AGENT },
  });

  const pageObj = payload?.query?.pages?.[pageId];
  if (!pageObj || pageObj.missing !== undefined || !pageObj.pageid) {
    throw new HttpError(404, 'Title not found on Wikimedia Commons');
  }

  const info = getVideoInfoRecord(pageObj);
  if (!info) {
    throw new HttpError(404, 'No playable video stream found on Wikimedia Commons');
  }

  const summary = mapPageToSummary(pageObj, info);
  const durationSeconds = Math.max(0, Math.round(Number(info.duration) || 0));
  const height = Number(info.height) || 0;
  const maxResolution = height > 0 ? resolutionStringFromHeight(height) : '720p';
  const manifestUrl = info.url.trim();
  const episodeId = deterministicUuid(`wikimedia:episode:${pageId}:full`);
  const episodeSlug = `${fullSlug}-full`;
  const headers = { 'user-agent': WIKIMEDIA_USER_AGENT };
  const sources = [
    {
      id: deterministicUuid(`wikimedia:source:${pageId}:video`),
      serverName: 'Wikimedia Commons',
      label: 'Wikimedia Commons',
      manifestUrl,
      streamType: 'mp4',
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
    streamType: 'mp4',
    durationSeconds,
    isFreePreview: true,
    maxResolution,
    headers,
  });

  const rawArtist = info.extmetadata?.Artist?.value || '';
  const artist = normalizeSynopsis(rawArtist);

  return {
    ...summary,
    trailerUrl: null,
    actors: [],
    directors: artist ? [artist] : [],
    countries: [{ id: deterministicUuid('country:quoc-te'), slug: 'quoc-te', name: 'Quốc tế' }],
    episodeTotal: '1',
    showtimes: null,
    notify: null,
    alternativeNames: [],
    awards: null,
    writers: [],
    viewCount: null,
    relatedTitles: [],
    seoMeta: {
      source: 'wikimedia',
      pageId,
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
        availableServers: ['Wikimedia Commons'],
      },
    ],
  };
}

export function resolveWikimediaEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return episodeIndex.get(episodeId) || null;
}

export function clearWikimediaCache() {
  responseCache.clear();
  episodeIndex.clear();
}

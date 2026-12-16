import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import {
  ACFUN_USER_AGENT,
  EXCLUDE_CN_TITLE_RE,
  formatEpochMillis,
  getAcFunVideoDetail,
  parseColonDuration,
  resolveCnAiFilmEpisodeById,
} from './cn-ai-films.live.js';
import {
  createBoundedMap,
  createTtlCache,
  deterministicUuid,
  fetchSafeJson,
  formatReleaseLabel,
  matchesSearchKeyword,
  normalizeDurationFromSeconds,
  normalizeSynopsis,
  resolveHttpsImage,
} from './provider-utils.js';
import { toCanonicalGenreObjects } from './taxonomy.js';

const LIST_CACHE_TTL_MS = 5 * 60 * 1000;
const ACFUN_ID_RE = /^\d{4,12}$/;

export const ACFUN_SOURCES = [
  { key: 'acfun', keyword: '微电影', label: 'AcFun Phim Ngắn', genres: ['phim-ngan'] },
  { key: 'ac_anime', keyword: '动漫电影', label: 'AcFun Hoạt Hình', genres: ['hoat-hinh'] },
  {
    key: 'ac_scifi',
    keyword: '科幻短片',
    label: 'AcFun Khoa Học Viễn Tưởng',
    genres: ['khoa-hoc-vien-tuong', 'phim-ngan'],
  },
  { key: 'ac_doc', keyword: '纪录片', label: 'AcFun Tài Liệu', genres: ['tai-lieu'] },
  { key: 'ac_horror', keyword: '恐怖短片', label: 'AcFun Kinh Dị', genres: ['kinh-di', 'phim-ngan'] },
  { key: 'ac_shortdrama', keyword: '短剧 全集', label: 'AcFun Đoản Kịch TQ', genres: ['phim-ngan', 'chinh-kich'] },
  { key: 'ac_aidonghua', keyword: 'AI漫剧', label: 'AcFun AI Hoạt Hình TQ', genres: ['phim-ai', 'hoat-hinh'] },
  { key: 'ac_costume', keyword: '古装 短剧', label: 'AcFun Cổ Trang Ngắn TQ', genres: ['co-trang', 'phim-ngan'] },
];

const ACFUN_SOURCE_MAP = new Map(ACFUN_SOURCES.map((src) => [src.key, src]));
export const ACFUN_SOURCE_KEYS = ACFUN_SOURCES.map((src) => src.key);

const responseCache = createTtlCache(300);
const episodeIndex = createBoundedMap(1500);

export function isAcFunSource(sourceKey) {
  return typeof sourceKey === 'string' && ACFUN_SOURCE_MAP.has(sourceKey.trim().toLowerCase());
}

function getBaseUrl() {
  if (!env.acfunBaseUrl) {
    throw new HttpError(503, 'ACFUN_BASE_URL is not configured', 'Service Unavailable');
  }
  return env.acfunBaseUrl;
}

function parseAcFunSlug(slug) {
  if (!slug || typeof slug !== 'string') {
    throw new HttpError(400, 'Title slug is required');
  }
  const contentId = slug.trim().replace(/^ac:/i, '').trim();
  if (!ACFUN_ID_RE.test(contentId)) {
    throw new HttpError(400, 'Invalid AcFun title slug');
  }
  return contentId;
}

function isQualifiedAcFunItem(item) {
  const contentId = String(item?.contentId ?? '').trim();
  const title = String(item?.title ?? '').trim();
  if (!ACFUN_ID_RE.test(contentId) || !title) {
    return false;
  }
  const durationSeconds = parseColonDuration(item.playDuration ?? item.duration);
  if (durationSeconds < 30 || durationSeconds > 10800) {
    return false;
  }
  const haystack = [title, item.decr, item.userName].filter(Boolean).join(' ');
  if (EXCLUDE_CN_TITLE_RE.test(haystack)) {
    return false;
  }
  return Boolean(resolveHttpsImage(item.coverUrl));
}

export async function getAcFunFilms({ sourceKey = 'acfun', q = '', page = 1, limit = 24 } = {}) {
  const cleanKey = typeof sourceKey === 'string' && sourceKey.trim()
    ? sourceKey.trim().toLowerCase()
    : 'acfun';
  const cfg = ACFUN_SOURCE_MAP.get(cleanKey);
  if (!cfg) {
    throw new HttpError(400, `Unsupported AcFun source: ${sourceKey}`);
  }

  const baseUrl = getBaseUrl();
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 24;
  const keyword = typeof q === 'string' ? q.trim() : '';
  const searchQuery = keyword
    ? (cleanKey === 'acfun' ? keyword : `${cfg.keyword} ${keyword}`)
    : cfg.keyword;

  const params = new URLSearchParams({
    keyword: searchQuery,
    pCursor: String(safePage),
  });

  const payload = await fetchSafeJson(`${baseUrl}/rest/pc-direct/search/video?${params.toString()}`, {
    cache: responseCache,
    cacheKey: `ac:search:${cfg.key}:${params.toString()}`,
    ttlMs: LIST_CACHE_TTL_MS,
    providerLabel: cfg.label,
    headers: { 'user-agent': ACFUN_USER_AGENT },
  });

  const rawList = Array.isArray(payload?.videoList) ? payload.videoList : [];
  const keywordLower = keyword.toLowerCase();
  const items = [];
  const seenIds = new Set();

  for (const raw of rawList) {
    const contentId = String(raw?.contentId ?? '').trim();
    if (!contentId || seenIds.has(contentId) || !isQualifiedAcFunItem(raw)) {
      continue;
    }
    if (keywordLower && !matchesSearchKeyword([raw.title, raw.decr, raw.userName], keywordLower)) {
      continue;
    }
    seenIds.add(contentId);

    const coverUrl = resolveHttpsImage(raw.coverUrl);
    const parsedDate = formatEpochMillis(raw.ctime);
    const durationSeconds = parseColonDuration(raw.playDuration ?? raw.duration);
    const { durationMinutes, durationText } = normalizeDurationFromSeconds(durationSeconds);

    items.push({
      id: deterministicUuid(`acfun:title:${contentId}`),
      slug: `ac:${contentId}`,
      type: 'movie',
      title: String(raw.title).trim(),
      originalTitle: null,
      synopsis: normalizeSynopsis(raw.decr),
      releaseYear: parsedDate.releaseYear,
      releaseDate: parsedDate.releaseDate,
      releaseMonth: parsedDate.releaseMonth,
      releaseLabel: formatReleaseLabel({
        releaseYear: parsedDate.releaseYear,
        releaseMonth: parsedDate.releaseMonth,
      }),
      durationText,
      durationMinutes,
      status: 'completed',
      statusLabel: 'Hoàn tất',
      isUpcoming: false,
      isTheatrical: false,
      countryCode: 'trung-quoc',
      countryName: 'Trung Quốc',
      ageRating: null,
      posterUrl: coverUrl,
      backdropUrl: coverUrl,
      quality: 'FHD',
      lang: 'Tiếng Trung',
      episodeCurrent: 'Full',
      rating: null,
      voteCount: null,
      imdbId: null,
      tmdbId: null,
      modifiedAt: parsedDate.modifiedAt,
      source: cfg.key,
      sourceLabel: cfg.label,
      drmProtected: false,
      genres: toCanonicalGenreObjects(cfg.genres),
    });
  }

  return {
    items: items.slice(0, safeLimit),
    total: Number(payload?.totalNum) || items.length,
    page: safePage,
    limit: safeLimit,
  };
}

export async function getAcFunTitleBySlug(slug) {
  const contentId = parseAcFunSlug(slug);
  const baseUrl = getBaseUrl();
  return getAcFunVideoDetail({
    contentId,
    canonicalSlug: `ac:${contentId}`,
    source: 'acfun',
    sourceLabel: 'AcFun Phim Ngắn',
    genres: toCanonicalGenreObjects(['phim-ngan']),
    displayPrefix: 'AcFun',
    episodeIndexOverride: episodeIndex,
    baseUrlOverride: baseUrl,
  });
}

export function resolveAcFunEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return episodeIndex.get(episodeId) || resolveCnAiFilmEpisodeById(episodeId) || null;
}

export function clearAcFunCache() {
  responseCache.clear();
  episodeIndex.clear();
}

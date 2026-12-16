import { HttpError } from '../../common/errors.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import { EXCLUDE_CN_TITLE_RE, parseColonDuration } from './cn-ai-films.live.js';
import {
  createBoundedMap,
  createTtlCache,
  deterministicUuid,
  fetchSafeJson,
  formatReleaseLabel,
  formatUnixTimestamp,
  isValidHttpUrl,
  matchesSearchKeyword,
  normalizeDurationFromSeconds,
  normalizeSynopsis,
  parseIsoReleaseDate,
  parseReleaseYear,
  resolveHttpsImage,
  stripHtml,
  toArray,
} from './provider-utils.js';
import { toCanonicalGenreObjects } from './taxonomy.js';

const LIST_CACHE_TTL_MS = 5 * 60 * 1000;
const DETAIL_CACHE_TTL_MS = 5 * 60 * 1000;
const PLAYURL_CACHE_TTL_MS = 15 * 60 * 1000;
const SPI_COOKIE_TTL_MS = 6 * 60 * 60 * 1000;

const PGC_ID_RE = /^\d{1,12}$/;
const BVID_RE = /^[A-Za-z0-9]{10,16}$/;

export const BILIBILI_USER_AGENT =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
export const BILIBILI_REFERER = 'https://www.bilibili.com/';

export const BILIBILI_SOURCES = [
  { key: 'bilibili', mode: 'pgc', seasonType: 5, area: '1,6,7', label: 'Bilibili Phim Bộ Trung Quốc', genres: ['chinh-kich', 'tinh-cam'] },
  { key: 'bili_drama_costume', mode: 'pgc', seasonType: 5, area: '1,6,7', styleId: 10081, label: 'Bilibili Cổ Trang Trung Quốc', genres: ['co-trang', 'chinh-kich'] },
  { key: 'bili_drama_urban', mode: 'pgc', seasonType: 5, area: '1,6,7', styleId: 10080, label: 'Bilibili Đô Thị & Tình Cảm TQ', genres: ['tinh-cam', 'chinh-kich'] },
  { key: 'bili_drama_suspense', mode: 'pgc', seasonType: 5, area: '1,6,7', styleId: 10057, label: 'Bilibili Trinh Thám & Bí Ẩn TQ', genres: ['bi-an', 'giat-gan'] },
  { key: 'bili_drama_comedy', mode: 'pgc', seasonType: 5, area: '1,6,7', styleId: 10021, label: 'Bilibili Phim Bộ Hài TQ', genres: ['hai-huoc', 'chinh-kich'] },
  { key: 'bili_drama_youth', mode: 'pgc', seasonType: 5, area: '1,6,7', styleId: 10079, label: 'Bilibili Thanh Xuân TQ', genres: ['thanh-xuan', 'hoc-duong'] },
  { key: 'bili_drama_history', mode: 'pgc', seasonType: 5, area: '1,6,7', styleId: 10033, label: 'Bilibili Lịch Sử Trung Quốc', genres: ['lich-su', 'chinh-kich'] },
  { key: 'bili_drama_family', mode: 'pgc', seasonType: 5, area: '1,6,7', styleId: 10061, label: 'Bilibili Gia Đình Trung Quốc', genres: ['gia-dinh', 'tam-ly'] },
  { key: 'bili_movie', mode: 'pgc', seasonType: 2, area: '1', requireFinished: true, label: 'Bilibili Điện Ảnh Trung Quốc', genres: ['chinh-kich'] },
  { key: 'bili_movie_drama', mode: 'pgc', seasonType: 2, area: '1', styleId: 10050, requireFinished: true, label: 'Bilibili Chính Kịch Trung Quốc', genres: ['chinh-kich', 'tam-ly'] },
  { key: 'bili_movie_action', mode: 'pgc', seasonType: 2, area: '1', styleId: 10053, requireFinished: true, label: 'Bilibili Hành Động Trung Quốc', genres: ['hanh-dong', 'vo-thuat'] },
  { key: 'bili_movie_comedy', mode: 'pgc', seasonType: 2, area: '1', styleId: 10051, requireFinished: true, label: 'Bilibili Phim Hài Trung Quốc', genres: ['hai-huoc'] },
  { key: 'bili_movie_romance', mode: 'pgc', seasonType: 2, area: '1', styleId: 10052, requireFinished: true, label: 'Bilibili Tình Cảm Trung Quốc', genres: ['tinh-cam', 'lang-man'] },
  { key: 'bili_movie_short', mode: 'pgc', seasonType: 2, area: '1', styleId: 10104, requireFinished: true, label: 'Bilibili Phim Ngắn Trung Quốc', genres: ['phim-ngan'] },
  { key: 'bili_donghua', mode: 'pgc', seasonType: 4, isFinishParam: 1, label: 'Bilibili Hoạt Hình Trung Quốc', genres: ['hoat-hinh'] },
  { key: 'bili_donghua_action', mode: 'pgc', seasonType: 4, styleId: 10020, isFinishParam: 1, label: 'Bilibili Hoạt Hình Chiến Đấu TQ', genres: ['hoat-hinh', 'hanh-dong'] },
  { key: 'bili_donghua_fantasy', mode: 'pgc', seasonType: 4, styleId: 10018, isFinishParam: 1, label: 'Bilibili Huyền Huyễn & Tiên Hiệp', genres: ['hoat-hinh', 'tien-hiep', 'gia-tuong'] },
  { key: 'bili_donghua_hot', mode: 'pgc', seasonType: 4, styleId: 10016, isFinishParam: 1, label: 'Bilibili Quốc Mạn Nhiệt Huyết', genres: ['hoat-hinh', 'phieu-luu'] },
  { key: 'bili_donghua_comedy', mode: 'pgc', seasonType: 4, styleId: 10021, isFinishParam: 1, label: 'Bilibili Hoạt Hình Hài TQ', genres: ['hoat-hinh', 'hai-huoc'] },
  { key: 'bili_donghua_motion', mode: 'pgc', seasonType: 4, styleId: 10014, isFinishParam: 1, label: 'Bilibili Động Thái Mạn TQ', genres: ['hoat-hinh', 'tieu-thuyet-chuyen-the'] },
  { key: 'bili_doc_cctv', mode: 'pgc', seasonType: 3, producerId: 4, label: 'Bilibili Tài Liệu CCTV TQ', genres: ['tai-lieu'] },
  { key: 'bili_doc_history', mode: 'pgc', seasonType: 3, styleId: 10033, label: 'Bilibili Tài Liệu Lịch Sử TQ', genres: ['tai-lieu', 'lich-su'] },
  { key: 'bili_doc_culture', mode: 'pgc', seasonType: 3, styleId: 10065, label: 'Bilibili Nhân Văn Trung Hoa', genres: ['tai-lieu'] },
  { key: 'bili_doc_food', mode: 'pgc', seasonType: 3, styleId: 10045, label: 'Bilibili Ẩm Thực Trung Hoa', genres: ['tai-lieu'] },
  { key: 'bili_variety', mode: 'pgc', seasonType: 7, label: 'Bilibili Show Giải Trí TQ', genres: ['truyen-hinh-thuc-te', 'tv-shows'] },
  { key: 'bili_shortdrama', mode: 'ugc', keyword: '国产微电影 完整版', durationParam: 0, label: 'Bilibili Đoản Kịch & Vi Phim TQ', genres: ['phim-ngan', 'chinh-kich'] },
  { key: 'bili_classic', mode: 'ugc', keyword: '国产老电影 完整版', durationParam: 3, label: 'Bilibili Điện Ảnh Kinh Điển TQ', genres: ['kinh-dien', 'chinh-kich'] },
  { key: 'bili_anime_jp', mode: 'pgc', seasonType: 1, area: '2', isFinishParam: 1, countryCode: 'nhat-ban', countryName: 'Nhật Bản', lang: 'Tiếng Nhật', label: 'Bilibili Anime Nhật Bản', genres: ['hoat-hinh'] },
  { key: 'bili_anime_action', mode: 'pgc', seasonType: 1, area: '2', styleId: 10020, isFinishParam: 1, countryCode: 'nhat-ban', countryName: 'Nhật Bản', lang: 'Tiếng Nhật', label: 'Bilibili Anime Hành Động Nhật', genres: ['hoat-hinh', 'hanh-dong'] },
  { key: 'bili_anime_fantasy', mode: 'pgc', seasonType: 1, area: '2', styleId: 10018, isFinishParam: 1, countryCode: 'nhat-ban', countryName: 'Nhật Bản', lang: 'Tiếng Nhật', label: 'Bilibili Anime Giả Tưởng Nhật', genres: ['hoat-hinh', 'gia-tuong'] },
  { key: 'bili_anime_shounen', mode: 'pgc', seasonType: 1, area: '2', styleId: 10016, isFinishParam: 1, countryCode: 'nhat-ban', countryName: 'Nhật Bản', lang: 'Tiếng Nhật', label: 'Bilibili Anime Nhiệt Huyết Nhật', genres: ['hoat-hinh', 'phieu-luu'] },
  { key: 'bili_anime_comedy', mode: 'pgc', seasonType: 1, area: '2', styleId: 10021, isFinishParam: 1, countryCode: 'nhat-ban', countryName: 'Nhật Bản', lang: 'Tiếng Nhật', label: 'Bilibili Anime Hài Hước Nhật', genres: ['hoat-hinh', 'hai-huoc'] },
  { key: 'bili_anime_scifi', mode: 'pgc', seasonType: 1, area: '2', styleId: 10023, isFinishParam: 1, countryCode: 'nhat-ban', countryName: 'Nhật Bản', lang: 'Tiếng Nhật', label: 'Bilibili Anime Viễn Tưởng Nhật', genres: ['hoat-hinh', 'khoa-hoc-vien-tuong'] },
  { key: 'bili_anime_romance', mode: 'pgc', seasonType: 1, area: '2', styleId: 10029, isFinishParam: 1, countryCode: 'nhat-ban', countryName: 'Nhật Bản', lang: 'Tiếng Nhật', label: 'Bilibili Anime Tình Cảm Nhật', genres: ['hoat-hinh', 'lang-man'] },
  { key: 'bili_anime_healing', mode: 'pgc', seasonType: 1, area: '2', styleId: 10025, isFinishParam: 1, countryCode: 'nhat-ban', countryName: 'Nhật Bản', lang: 'Tiếng Nhật', label: 'Bilibili Anime Chữa Lành Nhật', genres: ['hoat-hinh', 'tam-ly'] },
];

const BILIBILI_SOURCE_MAP = new Map(BILIBILI_SOURCES.map((src) => [src.key, src]));
export const BILIBILI_SOURCE_KEYS = BILIBILI_SOURCES.map((src) => src.key);

const responseCache = createTtlCache(600, { bypassOnRefresh: true });
const playUrlCache = createTtlCache(600);
const episodeIndex = createBoundedMap(3000);
const seasonMetaCache = createBoundedMap(3000);
let buvidCookieCache = null;
let spiInFlight = null;

export function isBilibiliSource(sourceKey) {
  return typeof sourceKey === 'string' && BILIBILI_SOURCE_MAP.has(sourceKey.trim().toLowerCase());
}

export function isBilibiliUgcSource(sourceKey) {
  if (typeof sourceKey !== 'string') return false;
  return BILIBILI_SOURCE_MAP.get(sourceKey.trim().toLowerCase())?.mode === 'ugc';
}

function getBaseUrl() {
  if (!env.bilibiliApiBaseUrl) {
    throw new HttpError(503, 'BILIBILI_API_URL is not configured', 'Service Unavailable');
  }
  return env.bilibiliApiBaseUrl;
}

export function normalizeBilibiliImage(rawUrl, fallback = null) {
  const clean = (candidate) => {
    if (typeof candidate !== 'string') return null;
    const trimmed = candidate.trim();
    if (!trimmed) return null;
    if (trimmed.startsWith('//')) return `https:${trimmed}`;
    if (trimmed.startsWith('http://')) return `https://${trimmed.slice(7)}`;
    return trimmed;
  };
  return resolveHttpsImage(clean(rawUrl), clean(fallback));
}

function upgradeMediaUrlToHttps(rawUrl) {
  if (!isValidHttpUrl(rawUrl)) {
    return null;
  }
  const trimmed = rawUrl.trim();
  return trimmed.startsWith('http://') ? `https://${trimmed.slice(7)}` : trimmed;
}

async function ensureBilibiliCookies(baseUrl) {
  const now = Date.now();
  if (buvidCookieCache && now < buvidCookieCache.expiresAt) {
    return buvidCookieCache.value;
  }
  if (spiInFlight) {
    return await spiInFlight;
  }

  spiInFlight = (async () => {
    try {
      const payload = await fetchSafeJson(`${baseUrl}/x/frontend/finger/spi`, {
        providerLabel: 'Bilibili SPI',
        headers: {
          'user-agent': BILIBILI_USER_AGENT,
          referer: BILIBILI_REFERER,
        },
      });
      const b3 = typeof payload?.data?.b_3 === 'string' ? payload.data.b_3.trim() : '';
      const b4 = typeof payload?.data?.b_4 === 'string' ? payload.data.b_4.trim() : '';
      const cookie = [b3 ? `buvid3=${b3}` : '', b4 ? `buvid4=${b4}` : ''].filter(Boolean).join('; ');
      if (cookie) {
        buvidCookieCache = {
          value: cookie,
          expiresAt: Date.now() + SPI_COOKIE_TTL_MS,
        };
      }
      return cookie;
    } catch {
      return '';
    } finally {
      spiInFlight = null;
    }
  })();

  return await spiInFlight;
}

function buildBilibiliHeaders(cookie) {
  const headers = {
    'user-agent': BILIBILI_USER_AGENT,
    referer: BILIBILI_REFERER,
  };
  if (cookie) {
    headers.cookie = cookie;
  }
  return headers;
}

function parseReleaseFromIndexShow(indexShow, fallbackYear = null) {
  if (typeof indexShow === 'string' && indexShow.trim()) {
    const cnDate = indexShow.match(/(\d{4})年(\d{1,2})月(\d{1,2})日/);
    if (cnDate) {
      const releaseYear = parseReleaseYear(cnDate[1]);
      const month = Number.parseInt(cnDate[2], 10);
      const day = Number.parseInt(cnDate[3], 10);
      const parsed = parseIsoReleaseDate(
        `${cnDate[1]}-${String(month).padStart(2, '0')}-${String(day).padStart(2, '0')}`
      );
      if (parsed) return parsed;
      if (releaseYear) {
        return { releaseYear, releaseMonth: null, releaseDate: null };
      }
    }
    const yr = indexShow.match(/\b(19\d{2}|20\d{2})\b/);
    if (yr) {
      const releaseYear = parseReleaseYear(yr[1]);
      if (releaseYear) {
        return { releaseYear, releaseMonth: null, releaseDate: null };
      }
    }
  }
  return { releaseYear: fallbackYear, releaseMonth: null, releaseDate: null };
}

function mapPgcSummaryItem(item, cfg) {
  const seasonId = String(item?.season_id ?? '').trim();
  const title = stripHtml(String(item?.title ?? '')) || String(item?.title ?? '').trim();
  if (!PGC_ID_RE.test(seasonId) || !title || EXCLUDE_CN_TITLE_RE.test(title)) {
    return null;
  }
  if (!item?.first_ep?.ep_id) {
    return null;
  }
  if (cfg.requireFinished && Number(item.is_finish) !== 1) {
    return null;
  }

  const coverUrl = normalizeBilibiliImage(item.cover, item.first_ep?.cover);
  if (!coverUrl) {
    return null;
  }

  const slug = `bl:ss~${seasonId}`;
  const isMovie = cfg.seasonType === 2;
  const isFinished = Number(item.is_finish) === 1;
  const dateInfo = parseReleaseFromIndexShow(item.index_show);
  const rawScore = Number(item.score);
  const rating = Number.isFinite(rawScore) && rawScore > 0 ? Number(rawScore.toFixed(1)) : null;
  const countryCode = cfg.countryCode || 'trung-quoc';
  const countryName = cfg.countryName || 'Trung Quốc';
  const lang = cfg.lang || 'Tiếng Trung';

  seasonMetaCache.set(seasonId, {
    countryCode,
    countryName,
    lang,
    source: cfg.key,
    sourceLabel: cfg.label,
    genres: cfg.genres,
  });

  return {
    id: deterministicUuid(`bilibili:ss:${seasonId}`),
    slug,
    type: isMovie ? 'movie' : 'series',
    title,
    originalTitle: title,
    synopsis: normalizeSynopsis(item.subTitle || item.evaluate),
    releaseYear: dateInfo.releaseYear,
    releaseDate: dateInfo.releaseDate,
    releaseMonth: dateInfo.releaseMonth,
    releaseLabel: formatReleaseLabel({
      releaseYear: dateInfo.releaseYear,
      releaseMonth: dateInfo.releaseMonth,
    }),
    durationText: null,
    durationMinutes: null,
    status: isFinished ? 'completed' : 'ongoing',
    statusLabel: isFinished ? 'Hoàn tất' : 'Đang chiếu',
    isUpcoming: false,
    isTheatrical: false,
    countryCode,
    countryName,
    ageRating: null,
    posterUrl: coverUrl,
    backdropUrl: normalizeBilibiliImage(item.first_ep?.cover, coverUrl),
    quality: 'HD',
    lang,
    episodeCurrent:
      typeof item.index_show === 'string' && item.index_show.trim()
        ? item.index_show.trim()
        : isMovie
          ? 'Full'
          : 'Tập 1',
    rating,
    voteCount: null,
    imdbId: null,
    tmdbId: null,
    modifiedAt: null,
    source: cfg.key,
    sourceLabel: cfg.label,
    drmProtected: false,
    genres: toCanonicalGenreObjects(cfg.genres),
  };
}

function mapUgcSummaryItem(raw, cfg) {
  const bvid = String(raw?.bvid ?? '').trim();
  const cleanTitle = stripHtml(String(raw?.title ?? '')) || '';
  if (!BVID_RE.test(bvid) || !cleanTitle) {
    return null;
  }
  const durationSeconds = parseColonDuration(raw.duration);
  if (durationSeconds < 60 || durationSeconds > 21600) {
    return null;
  }
  const haystack = [cleanTitle, raw.description, raw.author].filter(Boolean).join(' ');
  if (EXCLUDE_CN_TITLE_RE.test(haystack)) {
    return null;
  }
  const coverUrl = normalizeBilibiliImage(raw.pic);
  if (!coverUrl) {
    return null;
  }

  const parsedDate = formatUnixTimestamp(raw.pubdate || raw.senddate);
  const { durationMinutes, durationText } = normalizeDurationFromSeconds(durationSeconds);

  return {
    id: deterministicUuid(`bilibili:bv:${bvid}`),
    slug: `bl:bv~${bvid}`,
    type: 'movie',
    title: cleanTitle,
    originalTitle: cleanTitle,
    synopsis: normalizeSynopsis(raw.description),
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
    quality: 'HD',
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
  };
}

async function fetchUgcSearchList({ baseUrl, cookie, keyword, page, limit, durationParam = 0, cfg }) {
  const params = new URLSearchParams({
    search_type: 'video',
    keyword,
    page: String(page),
  });
  if (durationParam > 0) {
    params.set('duration', String(durationParam));
  }

  const payload = await fetchSafeJson(`${baseUrl}/x/web-interface/search/type?${params.toString()}`, {
    cache: responseCache,
    cacheKey: `bl:ugc:${cfg.key}:${params.toString()}`,
    ttlMs: LIST_CACHE_TTL_MS,
    providerLabel: cfg.label,
    headers: buildBilibiliHeaders(cookie),
  });

  if (payload?.code && payload.code !== 0) {
    throw new HttpError(502, `${cfg.label} returned error code ${payload.code}`, 'Bad Gateway');
  }

  const rawList = toArray(payload?.data?.result);
  const items = [];
  const seen = new Set();
  for (const raw of rawList) {
    const summary = mapUgcSummaryItem(raw, cfg);
    if (!summary || seen.has(summary.slug)) {
      continue;
    }
    seen.add(summary.slug);
    items.push(summary);
    if (items.length >= limit) {
      break;
    }
  }

  return {
    items,
    total: Number(payload?.data?.numResults) || items.length,
  };
}

export async function getBilibiliFilms({ sourceKey = 'bilibili', q = '', page = 1, limit = 24 } = {}) {
  const cleanKey = typeof sourceKey === 'string' && sourceKey.trim()
    ? sourceKey.trim().toLowerCase()
    : 'bilibili';
  const cfg = BILIBILI_SOURCE_MAP.get(cleanKey);
  if (!cfg) {
    throw new HttpError(400, `Unsupported Bilibili source: ${sourceKey}`);
  }

  const baseUrl = getBaseUrl();
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 24;
  const keyword = typeof q === 'string' ? q.trim() : '';
  const cookie = await ensureBilibiliCookies(baseUrl);

  if (cfg.mode === 'ugc') {
    const searchKeyword = keyword
      ? (cleanKey === 'bili_shortdrama' ? keyword : `${cfg.keyword} ${keyword}`)
      : cfg.keyword;
    const { items, total } = await fetchUgcSearchList({
      baseUrl,
      cookie,
      keyword: searchKeyword,
      page: safePage,
      limit: safeLimit,
      durationParam: cfg.durationParam || 0,
      cfg,
    });
    return {
      items,
      total,
      page: safePage,
      limit: safeLimit,
    };
  }

  const fetchPageSize = cfg.requireFinished || keyword ? Math.min(Math.max(safeLimit * 2, 24), 40) : safeLimit;
  const params = new URLSearchParams({
    season_type: String(cfg.seasonType),
    type: '1',
    season_status: '1',
    page: String(safePage),
    pagesize: String(fetchPageSize),
  });
  if (cfg.area) params.set('area', String(cfg.area));
  if (cfg.styleId) params.set('style_id', String(cfg.styleId));
  if (cfg.producerId) params.set('producer_id', String(cfg.producerId));
  if (cfg.isFinishParam !== undefined) params.set('is_finish', String(cfg.isFinishParam));

  const payload = await fetchSafeJson(`${baseUrl}/pgc/season/index/result?${params.toString()}`, {
    cache: responseCache,
    cacheKey: `bl:pgc:${cfg.key}:${params.toString()}`,
    ttlMs: LIST_CACHE_TTL_MS,
    providerLabel: cfg.label,
    headers: buildBilibiliHeaders(cookie),
  });

  if (payload?.code && payload.code !== 0) {
    throw new HttpError(502, `${cfg.label} returned error code ${payload.code}`, 'Bad Gateway');
  }

  const rawList = toArray(payload?.data?.list);
  const keywordLower = keyword.toLowerCase();
  const items = [];
  const seen = new Set();

  for (const raw of rawList) {
    if (
      keywordLower &&
      !matchesSearchKeyword([stripHtml(raw?.title), raw?.subTitle, raw?.index_show, raw?.order], keywordLower)
    ) {
      continue;
    }
    const summary = mapPgcSummaryItem(raw, cfg);
    if (!summary || seen.has(summary.slug)) {
      continue;
    }
    seen.add(summary.slug);
    items.push(summary);
    if (items.length >= safeLimit) {
      break;
    }
  }

  if (keyword && cleanKey === 'bilibili' && items.length < safeLimit) {
    try {
      const ugcRes = await fetchUgcSearchList({
        baseUrl,
        cookie,
        keyword,
        page: safePage,
        limit: safeLimit - items.length,
        durationParam: 0,
        cfg,
      });
      for (const item of ugcRes.items) {
        if (seen.has(item.slug)) continue;
        seen.add(item.slug);
        items.push(item);
        if (items.length >= safeLimit) break;
      }
    } catch {
      // Non-fatal fallback when PGC keyword search already has results
    }
  }

  return {
    items: items.slice(0, safeLimit),
    total: keyword ? items.length : Number(payload?.data?.total) || items.length,
    page: safePage,
    limit: safeLimit,
  };
}

function parseBilibiliSlug(slug) {
  if (!slug || typeof slug !== 'string') {
    throw new HttpError(400, 'Title slug is required');
  }
  const clean = slug.trim();
  const match = clean.match(/^bl:(ss|bv)~(.+)$/i);
  if (!match) {
    throw new HttpError(400, 'Invalid Bilibili title slug');
  }
  const kind = match[1].toLowerCase();
  const rawId = match[2].trim();
  if (kind === 'ss') {
    if (!PGC_ID_RE.test(rawId)) {
      throw new HttpError(400, 'Invalid Bilibili season ID');
    }
    return { kind: 'ss', id: rawId, canonicalSlug: `bl:ss~${rawId}` };
  }
  if (!BVID_RE.test(rawId)) {
    throw new HttpError(400, 'Invalid Bilibili video ID');
  }
  return { kind: 'bv', id: rawId, canonicalSlug: `bl:bv~${rawId}` };
}

function buildEmbedSource({ idPrefix, bvid, cid, pageNum = null }) {
  const params = new URLSearchParams({
    bvid: String(bvid),
    high_quality: '1',
    danmaku: '0',
  });
  if (cid) params.set('cid', String(cid));
  if (pageNum && pageNum > 1) params.set('page', String(pageNum));
  return {
    id: deterministicUuid(`${idPrefix}:embed`),
    serverName: 'Bilibili Embed',
    label: 'Bilibili Embed',
    manifestUrl: `https://player.bilibili.com/player.html?${params.toString()}`,
    streamType: 'embed',
    isDefault: false,
  };
}

async function resolvePlayableDurl({ url, cacheKey, cookie, idPrefix, bvid, cid, pageNum = null }) {
  const cached = playUrlCache.get(cacheKey);
  if (cached) {
    return cached;
  }

  let mp4Url = null;
  let ssrfError = null;
  try {
    const payload = await fetchSafeJson(url, {
      providerLabel: 'Bilibili PlayURL',
      headers: buildBilibiliHeaders(cookie),
    });
    const rawDurl = payload?.result?.durl?.[0]?.url ?? payload?.data?.durl?.[0]?.url;
    const upgraded = upgradeMediaUrlToHttps(rawDurl);
    if (upgraded) {
      await assertSafeExternalUrl(upgraded);
      mp4Url = upgraded;
    }
  } catch (err) {
    if (err instanceof HttpError && err.statusCode === 403) {
      ssrfError = err;
    }
  }

  if (ssrfError && !bvid) {
    throw ssrfError;
  }

  const embedSource = bvid ? buildEmbedSource({ idPrefix, bvid, cid, pageNum }) : null;

  if (mp4Url) {
    const mp4Source = {
      id: deterministicUuid(`${idPrefix}:mp4`),
      serverName: 'Bilibili HD MP4',
      label: 'Bilibili HD MP4',
      manifestUrl: mp4Url,
      streamType: 'mp4',
      isDefault: true,
    };
    const resolved = {
      streamType: 'mp4',
      manifestUrl: mp4Url,
      headers: {
        referer: BILIBILI_REFERER,
        'user-agent': BILIBILI_USER_AGENT,
      },
      sources: embedSource ? [mp4Source, embedSource] : [mp4Source],
    };
    playUrlCache.set(cacheKey, resolved, PLAYURL_CACHE_TTL_MS);
    return resolved;
  }

  if (ssrfError) {
    throw ssrfError;
  }

  if (embedSource) {
    const fallbackSource = { ...embedSource, isDefault: true };
    const resolved = {
      streamType: 'embed',
      manifestUrl: fallbackSource.manifestUrl,
      headers: {},
      sources: [fallbackSource],
    };
    playUrlCache.set(cacheKey, resolved, 2 * 60 * 1000);
    return resolved;
  }

  throw new HttpError(502, 'Bilibili stream unavailable', 'Bad Gateway');
}

function mapSeasonGenres(result, fallbackGenres = null) {
  const rawType = Number(result?.type);
  const styles = toArray(result?.styles).map((s) =>
    typeof s === 'string' ? s : String(s?.name || '')
  );
  const joined = styles.join(' ');
  const slugs = [];

  if (rawType === 1 || rawType === 4) slugs.push('hoat-hinh');
  if (rawType === 3) slugs.push('tai-lieu');
  if (rawType === 7) slugs.push('truyen-hinh-thuc-te', 'tv-shows');
  if (/古装/.test(joined)) slugs.push('co-trang');
  if (/奇幻|玄幻|仙侠/.test(joined)) slugs.push('tien-hiep', 'gia-tuong');
  if (/动作|战斗|热血/.test(joined)) slugs.push('hanh-dong');
  if (/喜剧|搞笑/.test(joined)) slugs.push('hai-huoc');
  if (/爱情|情感|恋爱/.test(joined)) slugs.push('tinh-cam');
  if (/悬疑/.test(joined)) slugs.push('bi-an');
  if (/历史/.test(joined)) slugs.push('lich-su');
  if (/短片/.test(joined)) slugs.push('phim-ngan');
  if (/青春/.test(joined)) slugs.push('thanh-xuan');
  if (/家庭/.test(joined)) slugs.push('gia-dinh');
  if (/科幻/.test(joined)) slugs.push('khoa-hoc-vien-tuong');
  if (/治愈/.test(joined)) slugs.push('tam-ly');

  if (slugs.length === 0) {
    if (Array.isArray(fallbackGenres) && fallbackGenres.length > 0) {
      return toCanonicalGenreObjects(fallbackGenres.slice(0, 4));
    }
    slugs.push('chinh-kich');
  }
  return toCanonicalGenreObjects(slugs.slice(0, 4));
}

function resolveSeasonRegionAndSource(result, seasonId) {
  const cachedMeta = seasonMetaCache.get(seasonId);
  if (cachedMeta) {
    return cachedMeta;
  }

  const rawType = Number(result?.type);
  const areas = toArray(result?.areas);
  const isJapanByArea = areas.some((area) => {
    if (area && typeof area === 'object' && Number(area.id) === 2) {
      return true;
    }
    const name = typeof area === 'string' ? area : String(area?.name || '');
    return /日本|japan/i.test(name);
  });
  const isChinaByArea = areas.some((area) => {
    if (area && typeof area === 'object' && [1, 6, 7].includes(Number(area.id))) {
      return true;
    }
    const name = typeof area === 'string' ? area : String(area?.name || '');
    return /中国|大陆|内地|香港|台湾/.test(name);
  });

  if (isJapanByArea || (rawType === 1 && !isChinaByArea)) {
    return {
      countryCode: 'nhat-ban',
      countryName: 'Nhật Bản',
      lang: 'Tiếng Nhật',
      source: 'bili_anime_jp',
      sourceLabel: 'Bilibili Anime Nhật Bản',
      genres: ['hoat-hinh'],
    };
  }

  const source =
    rawType === 4
      ? 'bili_donghua'
      : rawType === 3
        ? 'bili_doc_cctv'
        : rawType === 7
          ? 'bili_variety'
          : rawType === 2
            ? 'bili_movie'
            : 'bilibili';

  return {
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    lang: 'Tiếng Trung',
    source,
    sourceLabel: 'Bilibili Trung Quốc',
    genres: null,
  };
}

async function getPgcSeasonDetail(seasonId, canonicalSlug, baseUrl, cookie) {
  const payload = await fetchSafeJson(`${baseUrl}/pgc/view/web/season?season_id=${seasonId}`, {
    cache: responseCache,
    cacheKey: `bl:season:${seasonId}`,
    ttlMs: DETAIL_CACHE_TTL_MS,
    providerLabel: 'Bilibili',
    headers: buildBilibiliHeaders(cookie),
  });

  const result = payload?.result;
  if (!payload || payload.code !== 0 || !result) {
    throw new HttpError(404, 'Title not found on Bilibili');
  }

  const title = stripHtml(String(result.title || result.season_title || '')) || `Bilibili ${seasonId}`;
  if (EXCLUDE_CN_TITLE_RE.test(title)) {
    throw new HttpError(404, 'Title is excluded');
  }

  const rawEpisodes = toArray(result.episodes).filter((ep) => ep && ep.id && ep.cid);
  const freeEpisodes = rawEpisodes.filter(
    (ep) =>
      Number(ep.badge_type || 0) === 0 &&
      !/会员|预告|\bpv\b|花絮/i.test(`${ep.badge || ''} ${ep.title || ''}`)
  );
  const usableEpisodes = freeEpisodes.length > 0 ? freeEpisodes : rawEpisodes;
  if (usableEpisodes.length === 0) {
    throw new HttpError(404, 'No playable episodes found on Bilibili');
  }

  const isMovie = Number(result.type) === 2 && usableEpisodes.length === 1;
  const isSeries = !isMovie;
  const posterUrl = normalizeBilibiliImage(result.cover, usableEpisodes[0]?.cover);
  const pubParsed = parseIsoReleaseDate(result.publish?.pub_time);
  const releaseYear = pubParsed?.releaseYear ?? parseReleaseYear(String(result.publish?.pub_time || '').slice(0, 4));
  const releaseMonth = pubParsed?.releaseMonth ?? null;
  const releaseDate = pubParsed?.releaseDate ?? null;
  const isFinished = Number(result.publish?.is_finish) === 1;
  const rawScore = Number(result.rating?.score);
  const rating = Number.isFinite(rawScore) && rawScore > 0 ? Number(rawScore.toFixed(1)) : null;
  const voteCount = Number.isInteger(result.rating?.count) ? result.rating.count : null;
  const regionInfo = resolveSeasonRegionAndSource(result, seasonId);
  const genres = mapSeasonGenres(result, regionInfo.genres);
  const titleId = deterministicUuid(`bilibili:ss:${seasonId}`);

  const episodeDtos = usableEpisodes.map((ep, idx) => {
    const episodeNumber = idx + 1;
    const episodeId = deterministicUuid(`bilibili:ss:${seasonId}:ep:${ep.id}`);
    const episodeSlug = isSeries ? `${canonicalSlug}-tap-${episodeNumber}` : `${canonicalSlug}-full`;
    const rawDuration = Number(ep.duration || 0);
    const durationSeconds = rawDuration > 10000 ? Math.round(rawDuration / 1000) : Math.max(0, Math.round(rawDuration));
    const epTitle = isMovie
      ? String(ep.long_title || ep.share_copy || title).trim()
      : String(ep.long_title || ep.title || `Tập ${episodeNumber}`).trim();
    const stillUrl = normalizeBilibiliImage(ep.cover, posterUrl);
    const availableServers = ep.bvid ? ['Bilibili HD MP4', 'Bilibili Embed'] : ['Bilibili HD MP4'];
    const idPrefix = `bilibili:ss:${seasonId}:ep:${ep.id}`;

    episodeIndex.set(episodeId, {
      episodeId,
      titleId,
      titleSlug: canonicalSlug,
      titleName: title,
      synopsis: normalizeSynopsis(result.evaluate) || '',
      titleType: isSeries ? 'series' : 'movie',
      episodeSlug,
      episodeNumber,
      manifestUrl: ep.bvid
        ? `https://player.bilibili.com/player.html?bvid=${encodeURIComponent(ep.bvid)}&cid=${ep.cid}&high_quality=1&danmaku=0`
        : '',
      sources: [
        {
          id: deterministicUuid(`${idPrefix}:mp4`),
          serverName: 'Bilibili HD MP4',
          label: 'Bilibili HD MP4',
          manifestUrl: '',
          streamType: 'mp4',
          isDefault: true,
        },
        ...(ep.bvid ? [buildEmbedSource({ idPrefix, bvid: ep.bvid, cid: ep.cid })] : []),
      ],
      streamType: 'mp4',
      durationSeconds,
      isFreePreview: isSeries ? episodeNumber <= 3 : true,
      maxResolution: '720p',
      headers: {
        referer: BILIBILI_REFERER,
        'user-agent': BILIBILI_USER_AGENT,
      },
      resolveLiveStream: async () => {
        const freshCookie = await ensureBilibiliCookies(baseUrl);
        const playParams = new URLSearchParams({
          ep_id: String(ep.id),
          cid: String(ep.cid),
          qn: '64',
          fnval: '1',
          platform: 'html5',
          high_quality: '1',
        });
        return resolvePlayableDurl({
          url: `${baseUrl}/pgc/player/web/playurl?${playParams.toString()}`,
          cacheKey: `bl:play:pgc:${ep.id}:${ep.cid}`,
          cookie: freshCookie,
          idPrefix,
          bvid: ep.bvid,
          cid: ep.cid,
        });
      },
    });

    return {
      id: episodeId,
      slug: episodeSlug,
      seasonNumber: isSeries ? 1 : null,
      episodeNumber,
      title: epTitle,
      synopsis: null,
      durationSeconds,
      stillUrl,
      isFreePreview: isSeries ? episodeNumber <= 3 : true,
      drmProtected: false,
      availableServers,
    };
  });

  const firstDurationSec = episodeDtos[0]?.durationSeconds || 0;
  const { durationMinutes, durationText } = normalizeDurationFromSeconds(firstDurationSec);
  const seasons =
    isSeries && episodeDtos.length > 0
      ? [
          {
            id: deterministicUuid(`bilibili:ss:${seasonId}:season:1`),
            seasonNumber: 1,
            name: 'Mùa 1',
            synopsis: null,
            episodes: episodeDtos,
          },
        ]
      : [];

  return {
    id: titleId,
    slug: canonicalSlug,
    type: isSeries ? 'series' : 'movie',
    title,
    originalTitle: title,
    synopsis: normalizeSynopsis(result.evaluate),
    releaseYear,
    releaseDate,
    releaseMonth,
    releaseLabel: formatReleaseLabel({ releaseYear, releaseMonth }),
    durationText,
    durationMinutes,
    status: isFinished ? 'completed' : 'ongoing',
    statusLabel: isFinished ? 'Hoàn tất' : 'Đang chiếu',
    isUpcoming: false,
    isTheatrical: false,
    countryCode: regionInfo.countryCode,
    countryName: regionInfo.countryName,
    ageRating: null,
    posterUrl,
    backdropUrl: normalizeBilibiliImage(usableEpisodes[0]?.cover, posterUrl),
    quality: 'HD',
    lang: regionInfo.lang,
    episodeCurrent: result.new_ep?.desc || (isSeries ? `Tập ${episodeDtos.length}` : 'Full'),
    rating,
    voteCount,
    imdbId: null,
    tmdbId: null,
    modifiedAt: null,
    source: regionInfo.source,
    sourceLabel: regionInfo.sourceLabel,
    drmProtected: false,
    genres,
    trailerUrl: null,
    actors: result.actors ? String(result.actors).split(/\n+/).map((s) => s.trim()).filter(Boolean) : [],
    directors: [],
    countries: [
      {
        id: deterministicUuid(`country:${regionInfo.countryCode}`),
        slug: regionInfo.countryCode,
        name: regionInfo.countryName,
      },
    ],
    episodeTotal: String(episodeDtos.length),
    showtimes: null,
    notify: null,
    alternativeNames: [],
    awards: null,
    writers: [],
    viewCount: Number.isInteger(result.stat?.views) ? result.stat.views : null,
    relatedTitles: [],
    seoMeta: {
      source: 'bilibili',
      seasonId,
      status: isFinished ? 'completed' : 'ongoing',
      statusLabel: isFinished ? 'Hoàn tất' : 'Đang chiếu',
      isUpcoming: false,
      durationText,
    },
    seasons,
    episodes: episodeDtos,
  };
}

async function getUgcVideoDetail(bvid, canonicalSlug, baseUrl, cookie) {
  const payload = await fetchSafeJson(
    `${baseUrl}/x/web-interface/view?bvid=${encodeURIComponent(bvid)}`,
    {
      cache: responseCache,
      cacheKey: `bl:view:${bvid}`,
      ttlMs: DETAIL_CACHE_TTL_MS,
      providerLabel: 'Bilibili',
      headers: buildBilibiliHeaders(cookie),
    }
  );

  const data = payload?.data;
  if (!payload || payload.code !== 0 || !data) {
    throw new HttpError(404, 'Title not found on Bilibili');
  }

  const title = stripHtml(String(data.title || '')) || `Bilibili ${bvid}`;
  if (EXCLUDE_CN_TITLE_RE.test(title)) {
    throw new HttpError(404, 'Title is excluded');
  }

  const rawPages = toArray(data.pages);
  const pages =
    rawPages.length > 0
      ? rawPages
      : [{ cid: data.cid, page: 1, part: 'Full', duration: data.duration }];
  const validPages = pages.filter((p) => p && p.cid);
  if (validPages.length === 0) {
    throw new HttpError(404, 'No playable parts found on Bilibili');
  }

  const isSeries = validPages.length > 1;
  const posterUrl = normalizeBilibiliImage(data.pic);
  const parsedDate = formatUnixTimestamp(data.pubdate || data.ctime);
  const totalDur = normalizeDurationFromSeconds(data.duration);
  const titleId = deterministicUuid(`bilibili:bv:${bvid}`);
  const creator = typeof data.owner?.name === 'string' && data.owner.name.trim() ? data.owner.name.trim() : null;
  const genres = toCanonicalGenreObjects(['phim-ngan', 'chinh-kich']);

  const episodeDtos = validPages.map((pg, idx) => {
    const episodeNumber = idx + 1;
    const pageNum = Number(pg.page) || episodeNumber;
    const episodeId = deterministicUuid(`bilibili:bv:${bvid}:p:${pageNum}:${pg.cid}`);
    const episodeSlug = isSeries ? `${canonicalSlug}-tap-${episodeNumber}` : `${canonicalSlug}-full`;
    const durationSeconds = Math.max(0, Math.round(Number(pg.duration || data.duration || 0)));
    const epTitle = String(pg.part || (isSeries ? `Tập ${episodeNumber}` : title)).trim();
    const idPrefix = `bilibili:bv:${bvid}:p:${pageNum}:${pg.cid}`;

    episodeIndex.set(episodeId, {
      episodeId,
      titleId,
      titleSlug: canonicalSlug,
      titleName: title,
      synopsis: normalizeSynopsis(data.desc) || '',
      titleType: isSeries ? 'series' : 'movie',
      episodeSlug,
      episodeNumber,
      manifestUrl: `https://player.bilibili.com/player.html?bvid=${encodeURIComponent(bvid)}&cid=${pg.cid}&high_quality=1&danmaku=0`,
      sources: [
        {
          id: deterministicUuid(`${idPrefix}:mp4`),
          serverName: 'Bilibili HD MP4',
          label: 'Bilibili HD MP4',
          manifestUrl: '',
          streamType: 'mp4',
          isDefault: true,
        },
        buildEmbedSource({ idPrefix, bvid, cid: pg.cid, pageNum }),
      ],
      streamType: 'mp4',
      durationSeconds,
      isFreePreview: isSeries ? episodeNumber <= 3 : true,
      maxResolution: '720p',
      headers: {
        referer: BILIBILI_REFERER,
        'user-agent': BILIBILI_USER_AGENT,
      },
      resolveLiveStream: async () => {
        const freshCookie = await ensureBilibiliCookies(baseUrl);
        const playParams = new URLSearchParams({
          bvid,
          cid: String(pg.cid),
          qn: '64',
          fnval: '1',
          platform: 'html5',
          high_quality: '1',
        });
        return resolvePlayableDurl({
          url: `${baseUrl}/x/player/playurl?${playParams.toString()}`,
          cacheKey: `bl:play:ugc:${bvid}:${pg.cid}`,
          cookie: freshCookie,
          idPrefix,
          bvid,
          cid: pg.cid,
          pageNum,
        });
      },
    });

    return {
      id: episodeId,
      slug: episodeSlug,
      seasonNumber: isSeries ? 1 : null,
      episodeNumber,
      title: epTitle,
      synopsis: null,
      durationSeconds,
      stillUrl: posterUrl,
      isFreePreview: isSeries ? episodeNumber <= 3 : true,
      drmProtected: false,
      availableServers: ['Bilibili HD MP4', 'Bilibili Embed'],
    };
  });

  const seasons =
    isSeries && episodeDtos.length > 0
      ? [
          {
            id: deterministicUuid(`bilibili:bv:${bvid}:season:1`),
            seasonNumber: 1,
            name: 'Mùa 1',
            synopsis: null,
            episodes: episodeDtos,
          },
        ]
      : [];

  return {
    id: titleId,
    slug: canonicalSlug,
    type: isSeries ? 'series' : 'movie',
    title,
    originalTitle: title,
    synopsis: normalizeSynopsis(data.desc),
    releaseYear: parsedDate.releaseYear,
    releaseDate: parsedDate.releaseDate,
    releaseMonth: parsedDate.releaseMonth,
    releaseLabel: formatReleaseLabel({
      releaseYear: parsedDate.releaseYear,
      releaseMonth: parsedDate.releaseMonth,
    }),
    durationText: totalDur.durationText,
    durationMinutes: totalDur.durationMinutes,
    status: 'completed',
    statusLabel: 'Hoàn tất',
    isUpcoming: false,
    isTheatrical: false,
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    ageRating: null,
    posterUrl,
    backdropUrl: posterUrl,
    quality: 'HD',
    lang: 'Tiếng Trung',
    episodeCurrent: isSeries ? `Tập ${episodeDtos.length}` : 'Full',
    rating: null,
    voteCount: null,
    imdbId: null,
    tmdbId: null,
    modifiedAt: parsedDate.modifiedAt,
    source: 'bili_shortdrama',
    sourceLabel: 'Bilibili Đoản Kịch & Vi Phim TQ',
    drmProtected: false,
    genres,
    trailerUrl: null,
    actors: [],
    directors: creator ? [creator] : [],
    countries: [
      {
        id: deterministicUuid('country:trung-quoc'),
        slug: 'trung-quoc',
        name: 'Trung Quốc',
      },
    ],
    episodeTotal: String(episodeDtos.length),
    showtimes: null,
    notify: null,
    alternativeNames: [],
    awards: null,
    writers: [],
    viewCount: Number.isInteger(data.stat?.view) ? data.stat.view : null,
    relatedTitles: [],
    seoMeta: {
      source: 'bilibili',
      bvid,
      status: 'completed',
      statusLabel: 'Hoàn tất',
      isUpcoming: false,
      durationText: totalDur.durationText,
    },
    seasons,
    episodes: episodeDtos,
  };
}

export async function getBilibiliTitleBySlug(slug) {
  const { kind, id, canonicalSlug } = parseBilibiliSlug(slug);
  const baseUrl = getBaseUrl();
  const cookie = await ensureBilibiliCookies(baseUrl);
  if (kind === 'ss') {
    return getPgcSeasonDetail(id, canonicalSlug, baseUrl, cookie);
  }
  return getUgcVideoDetail(id, canonicalSlug, baseUrl, cookie);
}

export function resolveBilibiliEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return episodeIndex.get(episodeId) || null;
}

export function clearBilibiliCache() {
  responseCache.clear();
  playUrlCache.clear();
  episodeIndex.clear();
  seasonMetaCache.clear();
  buvidCookieCache = null;
  spiInFlight = null;
}

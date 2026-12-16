import { HttpError } from '../../common/errors.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import {
  createBoundedMap,
  createTtlCache,
  deterministicUuid,
  fetchSafeJson,
  formatReleaseLabel,
  matchesSearchKeyword,
  normalizeSynopsis,
  parseIsoReleaseDate,
  REQUEST_TIMEOUT_MS,
} from './provider-utils.js';
import { toCanonicalGenreObjects } from './taxonomy.js';

const FEED_CACHE_TTL_MS = 10 * 60 * 1000;
const THUMB_CACHE_TTL_MS = 24 * 60 * 60 * 1000;
const VIDEO_ID_RE = /^[A-Za-z0-9_-]{11}$/;
const YOUTUBE_USER_AGENT =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

export const YOUTUBE_SOURCES = [
  { key: 'yt_muse_vn', channelId: 'UCott96qGP5ADmsB_yNQMvDA', label: 'Muse Việt Nam · Anime', countryCode: 'nhat-ban', countryName: 'Nhật Bản', lang: 'Vietsub', genres: ['hoat-hinh'] },
  { key: 'yt_anione_vn', channelId: 'UC7HSkveUtUDfvHoqzAk4Qmg', label: 'Ani-One Vietnam · Anime', countryCode: 'nhat-ban', countryName: 'Nhật Bản', lang: 'Vietsub', genres: ['hoat-hinh'] },
  { key: 'yt_pops_anime', channelId: 'UCkgdDBHO7zl3tWIjldQeK7g', label: 'POPS Anime · Vietsub', countryCode: 'nhat-ban', countryName: 'Nhật Bản', lang: 'Vietsub', genres: ['hoat-hinh'] },
  { key: 'yt_pops_kids', channelId: 'UC5ezaYrzZpyItPSRG27MLpg', label: 'POPS Kids · Hoạt Hình', countryCode: 'viet-nam', countryName: 'Việt Nam', lang: 'Lồng Tiếng', genres: ['hoat-hinh', 'gia-dinh'] },
  { key: 'yt_vtv_giaitri', channelId: 'UCuJ5k3GndbHnXLYyiIR6Z8Q', label: 'VTV Giải Trí · Phim Việt', countryCode: 'viet-nam', countryName: 'Việt Nam', lang: 'Tiếng Việt', genres: ['chinh-kich', 'gia-dinh'] },
  { key: 'yt_thvl_phim', channelId: 'UCrS7tv883mVqv07HKgVuwAA', label: 'THVL Phim · Truyền Hình', countryCode: 'viet-nam', countryName: 'Việt Nam', lang: 'Tiếng Việt', genres: ['chinh-kich', 'tinh-cam'] },
  { key: 'yt_muse_asia', channelId: 'UCGbshtvS9t-8CW11W7TooQg', label: 'Muse Asia · Anime', countryCode: 'nhat-ban', countryName: 'Nhật Bản', lang: 'Engsub', genres: ['hoat-hinh'] },
  { key: 'yt_anione_asia', channelId: 'UC0wNSTMWIL3qaorLx0jie6A', label: 'Ani-One Asia · Anime', countryCode: 'nhat-ban', countryName: 'Nhật Bản', lang: 'Engsub', genres: ['hoat-hinh'] },
  { key: 'yt_kbs_world', channelId: 'UC5BMQOsAB8hKUyHu9KI6yig', label: 'KBS World TV · Hàn Quốc', countryCode: 'han-quoc', countryName: 'Hàn Quốc', lang: 'Engsub', genres: ['chinh-kich', 'tv-shows'] },
  { key: 'yt_korean_classic', channelId: 'UCzTv6CLT4g5V5HPbTbRmpAA', label: 'Korean Classic Film · KOFA', countryCode: 'han-quoc', countryName: 'Hàn Quốc', lang: 'Engsub', genres: ['kinh-dien', 'chinh-kich'] },
  { key: 'yt_mosfilm', channelId: 'UCEK3tT7DcfWGWJpNEDBdWog', label: 'Mosfilm · Điện Ảnh Nga', countryCode: 'nga', countryName: 'Nga', lang: 'Engsub', genres: ['kinh-dien', 'chinh-kich'] },
  { key: 'yt_omeleto', channelId: 'UCTMt7iMWa7jy0fNXIktwyLA', label: 'Omeleto · Phim Ngắn Đạt Giải', countryCode: 'au-my', countryName: 'Âu Mỹ', lang: 'Tiếng Anh', genres: ['phim-ngan', 'chinh-kich', 'phim-doc-lap'] },
  { key: 'yt_dust', channelId: 'UC7sDT8jZ76VLV1u__krUutA', label: 'DUST · Khoa Học Viễn Tưởng', countryCode: 'au-my', countryName: 'Âu Mỹ', lang: 'Tiếng Anh', genres: ['khoa-hoc-vien-tuong', 'phim-ngan'] },
  { key: 'yt_alter', channelId: 'UCMOB6uDg7e-h8OuCw8dK2_Q', label: 'ALTER · Phim Kinh Dị Ngắn', countryCode: 'au-my', countryName: 'Âu Mỹ', lang: 'Tiếng Anh', genres: ['kinh-di', 'phim-ngan'] },
  { key: 'yt_dw_doc', channelId: 'UCW39zufHfsuGgpLviKh297Q', label: 'DW Documentary · Tài Liệu', countryCode: 'duc', countryName: 'Đức', lang: 'Tiếng Anh', genres: ['tai-lieu'] },
  { key: 'yt_free_doc', channelId: 'UCijcd0GR0fkxCAZwkiuWqtQ', label: 'Free Documentary · Thế Giới', countryCode: 'au-my', countryName: 'Âu Mỹ', lang: 'Tiếng Anh', genres: ['tai-lieu'] },
  { key: 'yt_timeline', channelId: 'UC88lvyJe7aHZmcvzvubDFRg', label: 'Timeline · Tài Liệu Lịch Sử', countryCode: 'anh', countryName: 'Anh', lang: 'Tiếng Anh', genres: ['tai-lieu', 'lich-su'] },
  { key: 'yt_real_stories', channelId: 'UCu4XcDBdnZkV6-5z2f16M0g', label: 'Real Stories · Tài Liệu', countryCode: 'anh', countryName: 'Anh', lang: 'Tiếng Anh', genres: ['tai-lieu'] },
  { key: 'yt_bbc_earth', channelId: 'UCwmZiChSryoWQCZMIQezgTg', label: 'BBC Earth · Thiên Nhiên', countryCode: 'anh', countryName: 'Anh', lang: 'Tiếng Anh', genres: ['tai-lieu'] },
  { key: 'yt_arte', channelId: 'UCLLibJTCy3sXjHLVaDimnpQ', label: 'ARTE · Điện Ảnh & Tài Liệu', countryCode: 'phap', countryName: 'Pháp', lang: 'Tiếng Đức', genres: ['tai-lieu', 'chinh-kich'] },
  { key: 'yt_kurzgesagt', channelId: 'UCsXVk37bltHxD1rDPwtNM8Q', label: 'Kurzgesagt · Khoa Học Hoạt Hình', countryCode: 'duc', countryName: 'Đức', lang: 'Tiếng Anh', genres: ['hoat-hinh', 'vu-tru-khoa-hoc', 'tai-lieu'] },
];

const YOUTUBE_SOURCE_MAP = new Map(YOUTUBE_SOURCES.map((src) => [src.key, src]));
export const YOUTUBE_SOURCE_KEYS = YOUTUBE_SOURCES.map((src) => src.key);

const feedCache = createTtlCache(300, { bypassOnRefresh: true });
const thumbUrlCache = createTtlCache(5000);
const videoMetaCache = createBoundedMap(2500);
const episodeIndex = createBoundedMap(2500);

const XML_ENTITY_MAP = {
  amp: '&',
  lt: '<',
  gt: '>',
  quot: '"',
  apos: "'",
};

export function isYouTubeSource(sourceKey) {
  return typeof sourceKey === 'string' && YOUTUBE_SOURCE_MAP.has(sourceKey.trim().toLowerCase());
}

function getFeedBaseUrl() {
  if (!env.youtubeFeedBaseUrl) {
    throw new HttpError(503, 'YOUTUBE_FEED_BASE_URL is not configured', 'Service Unavailable');
  }
  return env.youtubeFeedBaseUrl;
}

function parseYouTubeSlug(slug) {
  if (!slug || typeof slug !== 'string') {
    throw new HttpError(400, 'Title slug is required');
  }
  const videoId = slug.trim().replace(/^yt:/i, '').trim();
  if (!VIDEO_ID_RE.test(videoId)) {
    throw new HttpError(400, 'Invalid YouTube title slug');
  }
  return videoId;
}

function decodeXmlEntities(text) {
  if (typeof text !== 'string' || !text) {
    return '';
  }
  return text.replace(/&(amp|lt|gt|quot|apos|#\d+|#x[0-9a-fA-F]+);/gi, (full, entity) => {
    const lower = entity.toLowerCase();
    if (Object.hasOwn(XML_ENTITY_MAP, lower)) {
      return XML_ENTITY_MAP[lower];
    }
    if (lower.startsWith('#x')) {
      const code = Number.parseInt(lower.slice(2), 16);
      if (Number.isInteger(code) && code >= 0 && code <= 0x10ffff) {
        return String.fromCodePoint(code);
      }
      return full;
    }
    if (lower.startsWith('#')) {
      const code = Number.parseInt(lower.slice(1), 10);
      if (Number.isInteger(code) && code >= 0 && code <= 0x10ffff) {
        return String.fromCodePoint(code);
      }
      return full;
    }
    return full;
  });
}

function stripCdata(rawText) {
  return String(rawText || '').replace(/^<!\[CDATA\[([\s\S]*?)\]\]>$/, '$1');
}

function extractXmlTagText(xmlBlock, tagName) {
  const escapedTag = tagName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const match = xmlBlock.match(new RegExp(`<${escapedTag}\\b[^>]*>([\\s\\S]*?)<\\/${escapedTag}>`, 'i'));
  if (!match) {
    return '';
  }
  return decodeXmlEntities(stripCdata(match[1].trim())).trim();
}

function extractEntryVideoId(entryXml) {
  const direct = extractXmlTagText(entryXml, 'yt:videoId');
  if (VIDEO_ID_RE.test(direct)) {
    return direct;
  }
  const atomId = extractXmlTagText(entryXml, 'id').replace(/^yt:video:/i, '').trim();
  if (VIDEO_ID_RE.test(atomId)) {
    return atomId;
  }
  const linkMatch = entryXml.match(/<link\b[^>]*\bhref="https?:\/\/www\.youtube\.com\/watch\?v=([A-Za-z0-9_-]{11})/i);
  if (linkMatch && VIDEO_ID_RE.test(linkMatch[1])) {
    return linkMatch[1];
  }
  return null;
}

function parseYouTubeFeedXml(xmlText) {
  if (typeof xmlText !== 'string' || !xmlText.trim()) {
    return [];
  }

  const entries = [];
  const entryRegex = /<entry\b[^>]*>([\s\S]*?)<\/entry>/gi;
  let match;

  while ((match = entryRegex.exec(xmlText)) !== null) {
    const entryXml = match[1];
    const videoId = extractEntryVideoId(entryXml);
    if (!videoId) {
      continue;
    }

    const title = extractXmlTagText(entryXml, 'title') || extractXmlTagText(entryXml, 'media:title');
    if (!title) {
      continue;
    }

    const authorBlock = entryXml.match(/<author\b[^>]*>([\s\S]*?)<\/author>/i)?.[1] || '';
    const authorName = extractXmlTagText(authorBlock, 'name') || null;
    const description = extractXmlTagText(entryXml, 'media:description') || null;
    const publishedRaw = extractXmlTagText(entryXml, 'published') || extractXmlTagText(entryXml, 'updated') || null;
    const viewsMatch = entryXml.match(/<media:statistics\b[^>]*\bviews="(\d+)"/i);
    const viewCount = viewsMatch ? Number.parseInt(viewsMatch[1], 10) : null;

    entries.push({
      videoId,
      title,
      description,
      publishedRaw,
      authorName,
      viewCount: Number.isInteger(viewCount) ? viewCount : null,
    });
  }

  return entries;
}

async function probeYouTubeThumbVariant(url) {
  try {
    const res = await fetch(url, {
      method: 'HEAD',
      headers: { 'user-agent': YOUTUBE_USER_AGENT },
      signal: AbortSignal.timeout(2500),
    });
    if (res.ok) return 'ok';
    if (res.status === 404 || res.status === 410) return 'missing';
    return 'error';
  } catch {
    return 'error';
  }
}

async function resolveYouTubeThumbnailUrl(videoId) {
  const cached = thumbUrlCache.get(videoId);
  if (cached) {
    return cached;
  }

  const hq720Url = `https://i.ytimg.com/vi/${videoId}/hq720.jpg`;
  const hq720Status = await probeYouTubeThumbVariant(hq720Url);
  if (hq720Status === 'ok') {
    thumbUrlCache.set(videoId, hq720Url, THUMB_CACHE_TTL_MS);
    return hq720Url;
  }
  if (hq720Status === 'error') {
    return hq720Url;
  }

  const sdUrl = `https://i.ytimg.com/vi/${videoId}/sddefault.jpg`;
  const sdStatus = await probeYouTubeThumbVariant(sdUrl);
  if (sdStatus === 'ok') {
    thumbUrlCache.set(videoId, sdUrl, THUMB_CACHE_TTL_MS);
    return sdUrl;
  }

  const fallbackUrl = `https://i.ytimg.com/vi/${videoId}/hqdefault.jpg`;
  if (sdStatus === 'missing') {
    thumbUrlCache.set(videoId, fallbackUrl, THUMB_CACHE_TTL_MS);
  }
  return fallbackUrl;
}

function buildSummaryFromMeta(entry, cfg, posterUrlOverride = null) {
  const videoId = entry.videoId;
  const slug = `yt:${videoId}`;
  const posterUrl = posterUrlOverride || `https://i.ytimg.com/vi/${videoId}/hq720.jpg`;
  const parsedDate = parseIsoReleaseDate(entry.publishedRaw);
  const releaseYear = parsedDate?.releaseYear ?? null;
  const releaseMonth = parsedDate?.releaseMonth ?? null;
  const releaseDate = parsedDate?.releaseDate ?? null;

  const summary = {
    id: deterministicUuid(`youtube:title:${videoId}`),
    slug,
    type: 'movie',
    title: entry.title,
    originalTitle: null,
    synopsis: normalizeSynopsis(entry.description),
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
    countryCode: cfg.countryCode,
    countryName: cfg.countryName,
    ageRating: null,
    posterUrl,
    backdropUrl: posterUrl,
    quality: 'FHD',
    lang: cfg.lang,
    episodeCurrent: 'Full',
    rating: null,
    voteCount: null,
    imdbId: null,
    tmdbId: null,
    modifiedAt: entry.publishedRaw || (releaseDate ? `${releaseDate}T00:00:00.000Z` : null),
    source: cfg.key,
    sourceLabel: cfg.label,
    drmProtected: false,
    genres: toCanonicalGenreObjects(cfg.genres),
  };

  videoMetaCache.set(videoId, {
    summary,
    channelId: cfg.channelId,
    authorName: entry.authorName || cfg.label,
    viewCount: entry.viewCount ?? null,
  });

  return summary;
}

async function fetchYouTubeFeedEntries(cfg) {
  const cacheKey = `yt:feed:${cfg.channelId}`;
  const cached = feedCache.get(cacheKey);
  if (cached) {
    return cached;
  }

  const baseUrl = getFeedBaseUrl();
  const feedUrl = `${baseUrl}?channel_id=${encodeURIComponent(cfg.channelId)}`;
  const validatedUrl = await assertSafeExternalUrl(feedUrl);

  let response;
  try {
    response = await fetch(validatedUrl.toString(), {
      method: 'GET',
      headers: {
        'user-agent': YOUTUBE_USER_AGENT,
        accept: 'application/atom+xml, application/xml, text/xml;q=0.9, */*;q=0.8',
      },
      signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
    });
  } catch (err) {
    if (err instanceof HttpError) {
      throw err;
    }
    throw new HttpError(502, `${cfg.label} request failed: ${err?.message || 'upstream error'}`, 'Bad Gateway');
  }

  if (response.status === 404) {
    throw new HttpError(404, `Resource not found on ${cfg.label}`);
  }
  if (!response.ok) {
    throw new HttpError(502, `${cfg.label} returned HTTP ${response.status}`, 'Bad Gateway');
  }

  const xmlText = await response.text();
  const parsedEntries = parseYouTubeFeedXml(xmlText);
  feedCache.set(cacheKey, parsedEntries, FEED_CACHE_TTL_MS);
  return parsedEntries;
}

export async function getYouTubeFilms({ sourceKey = 'yt_muse_vn', q = '', page = 1, limit = 24 } = {}) {
  const cleanKey =
    typeof sourceKey === 'string' && sourceKey.trim()
      ? sourceKey.trim().toLowerCase()
      : 'yt_muse_vn';
  const cfg = YOUTUBE_SOURCE_MAP.get(cleanKey);
  if (!cfg) {
    throw new HttpError(400, `Unsupported YouTube source: ${sourceKey}`);
  }

  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 24;
  const keywordLower = typeof q === 'string' ? q.trim().toLowerCase() : '';

  const entries = await fetchYouTubeFeedEntries(cfg);
  const items = [];
  const seenIds = new Set();

  for (const entry of entries) {
    if (seenIds.has(entry.videoId)) {
      continue;
    }
    seenIds.add(entry.videoId);
    const summary = buildSummaryFromMeta(entry, cfg);
    if (
      keywordLower &&
      !matchesSearchKeyword([summary.title, summary.synopsis, summary.sourceLabel], keywordLower)
    ) {
      continue;
    }
    items.push(summary);
  }

  const total = items.length;
  const offset = (safePage - 1) * safeLimit;
  const sliced = offset < total ? items.slice(offset, offset + safeLimit) : [];

  await Promise.all(
    sliced.map(async (item) => {
      const videoId = item.slug.replace(/^yt:/, '');
      const resolvedThumb = await resolveYouTubeThumbnailUrl(videoId);
      item.posterUrl = resolvedThumb;
      item.backdropUrl = resolvedThumb;
      const meta = videoMetaCache.get(videoId);
      if (meta) {
        meta.summary.posterUrl = resolvedThumb;
        meta.summary.backdropUrl = resolvedThumb;
      }
    })
  );

  return {
    items: sliced,
    total,
    page: safePage,
    limit: safeLimit,
  };
}

async function fetchColdYouTubeMeta(videoId) {
  const oembedUrl = `https://www.youtube.com/oembed?url=https://www.youtube.com/watch?v=${videoId}&format=json`;

  const [oembed, posterUrl] = await Promise.all([
    fetchSafeJson(oembedUrl, {
      cache: feedCache,
      cacheKey: `yt:oembed:${videoId}`,
      ttlMs: FEED_CACHE_TTL_MS,
      providerLabel: 'YouTube',
      headers: { 'user-agent': YOUTUBE_USER_AGENT },
    }).catch((err) => {
      if (err instanceof HttpError) {
        throw err;
      }
      throw new HttpError(502, `YouTube oEmbed request failed: ${err?.message || 'upstream error'}`, 'Bad Gateway');
    }),
    resolveYouTubeThumbnailUrl(videoId),
  ]);

  const title = typeof oembed?.title === 'string' ? oembed.title.trim() : '';
  if (!title) {
    throw new HttpError(404, 'Title not found on YouTube');
  }

  const authorName =
    typeof oembed.author_name === 'string' && oembed.author_name.trim()
      ? oembed.author_name.trim()
      : 'YouTube Official';

  const summary = {
    id: deterministicUuid(`youtube:title:${videoId}`),
    slug: `yt:${videoId}`,
    type: 'movie',
    title,
    originalTitle: null,
    synopsis: null,
    releaseYear: null,
    releaseDate: null,
    releaseMonth: null,
    releaseLabel: null,
    durationText: null,
    durationMinutes: null,
    status: 'completed',
    statusLabel: 'Hoàn tất',
    isUpcoming: false,
    isTheatrical: false,
    countryCode: null,
    countryName: 'Quốc tế',
    ageRating: null,
    posterUrl,
    backdropUrl: posterUrl,
    quality: 'FHD',
    lang: null,
    episodeCurrent: 'Full',
    rating: null,
    voteCount: null,
    imdbId: null,
    tmdbId: null,
    modifiedAt: null,
    source: 'youtube',
    sourceLabel: authorName,
    drmProtected: false,
    genres: toCanonicalGenreObjects(['phim-doc-lap']),
  };

  const record = {
    summary,
    channelId: null,
    authorName,
    viewCount: null,
  };
  videoMetaCache.set(videoId, record);
  return record;
}

export async function getYouTubeTitleBySlug(slug) {
  const videoId = parseYouTubeSlug(slug);
  const canonicalSlug = `yt:${videoId}`;

  const cachedRecord = videoMetaCache.get(videoId) || (await fetchColdYouTubeMeta(videoId));
  const summary = cachedRecord.summary;
  const embedUrl = `https://www.youtube-nocookie.com/embed/${videoId}?rel=0&modestbranding=1`;
  const episodeId = deterministicUuid(`youtube:episode:${videoId}:full`);
  const episodeSlug = `${canonicalSlug}-full`;

  const playSources = [
    {
      id: 'yt-embed',
      name: 'YouTube Official',
      hlsUrl: null,
      embedUrl,
    },
  ];
  const sources = [
    {
      id: 'yt-embed',
      serverName: 'YouTube Official',
      label: 'YouTube Official',
      manifestUrl: embedUrl,
      streamType: 'embed',
      isDefault: true,
    },
  ];

  episodeIndex.set(episodeId, {
    episodeId,
    titleId: summary.id,
    titleSlug: canonicalSlug,
    titleName: summary.title,
    synopsis: summary.synopsis || '',
    titleType: 'movie',
    episodeSlug,
    episodeNumber: 1,
    embedUrl,
    hlsUrl: null,
    mp4Url: null,
    playSources,
    manifestUrl: embedUrl,
    sources,
    streamType: 'embed',
    durationSeconds: 0,
    isFreePreview: true,
    maxResolution: '1080p',
    headers: {},
  });

  const countryCode = summary.countryCode || 'quoc-te';
  const countryName = summary.countryName || 'Quốc tế';

  return {
    ...summary,
    trailerUrl: null,
    actors: [],
    directors: cachedRecord.authorName ? [cachedRecord.authorName] : [],
    countries: [
      {
        id: deterministicUuid(`country:${countryCode}`),
        slug: countryCode,
        name: countryName,
      },
    ],
    episodeTotal: '1',
    showtimes: null,
    notify: null,
    alternativeNames: [],
    awards: null,
    writers: [],
    viewCount: cachedRecord.viewCount ?? null,
    relatedTitles: [],
    seoMeta: {
      source: 'youtube',
      videoId,
      channelId: cachedRecord.channelId || null,
      status: 'completed',
      statusLabel: 'Hoàn tất',
      isUpcoming: false,
      durationText: null,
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
        durationSeconds: 0,
        stillUrl: summary.backdropUrl,
        isFreePreview: true,
        drmProtected: false,
        availableServers: ['YouTube Official'],
      },
    ],
  };
}

export function resolveYouTubeEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return episodeIndex.get(episodeId) || null;
}

export function clearYouTubeCache() {
  feedCache.clear();
  thumbUrlCache.clear();
  videoMetaCache.clear();
  episodeIndex.clear();
}

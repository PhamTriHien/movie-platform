import { HttpError } from '../../common/errors.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import {
  cleanDurationText,
  createBoundedMap,
  createTtlCache,
  deterministicUuid,
  fetchSafeJson,
  formatReleaseLabel,
  isHttpsUrl,
  matchesSearchKeyword,
  normalizeSynopsis,
  parseDurationMinutes,
  parseReleaseYear,
  resolveHttpsImage,
  slugifyVi,
  stripHtml,
  toArray,
} from './provider-utils.js';
import { toCanonicalGenreObjects } from './taxonomy.js';

const CATALOG_CACHE_TTL_MS = 5 * 60 * 1000;
const DETAIL_CACHE_TTL_MS = 5 * 60 * 1000;
const STREAM_CACHE_TTL_MS = 15 * 60 * 1000;
const K20_RAW_SLUG_RE = /^[a-z0-9][a-z0-9._-]{1,140}$/i;

export const K20_USER_AGENT =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

export const K20_SOURCES = [
  {
    key: 'k20_anime',
    catalogType: 'series',
    catalogId: 'animevietsub-latest',
    label: 'K20 AnimeVietsub Mới Nhất',
    genres: ['hoat-hinh'],
    countryCode: 'nhat-ban',
    countryName: 'Nhật Bản',
  },
  {
    key: 'k20_series',
    catalogType: 'series',
    catalogId: 'animevietsub-series',
    label: 'K20 Anime Bộ Vietsub',
    genres: ['hoat-hinh'],
    countryCode: 'nhat-ban',
    countryName: 'Nhật Bản',
  },
  {
    key: 'k20_movie',
    catalogType: 'movie',
    catalogId: 'animevietsub-movie',
    label: 'K20 Anime Movie Vietsub',
    genres: ['hoat-hinh'],
    countryCode: 'nhat-ban',
    countryName: 'Nhật Bản',
  },
  {
    key: 'k20_completed',
    catalogType: 'series',
    catalogId: 'animevietsub-completed',
    label: 'K20 Anime Trọn Bộ Vietsub',
    genres: ['hoat-hinh'],
    countryCode: 'nhat-ban',
    countryName: 'Nhật Bản',
  },
  {
    key: 'k20_hh3d',
    catalogType: 'series',
    catalogId: 'animevietsub-hh3d',
    label: 'K20 Hoạt Hình 3D Vietsub',
    genres: ['hoat-hinh', 'tien-hiep'],
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
  },
];

const K20_SOURCE_MAP = new Map(K20_SOURCES.map((src) => [src.key, src]));
export const K20_SOURCE_KEYS = K20_SOURCES.map((src) => src.key);

const catalogCache = createTtlCache(100, { bypassOnRefresh: true });
const detailCache = createTtlCache(200);
const streamCache = createTtlCache(600);
const episodeIndex = createBoundedMap(2500);

const K20_GENRE_SLUG_ALIASES = {
  'hanh-dong': 'hanh-dong',
  action: 'hanh-dong',
  shounen: 'hanh-dong',
  shonen: 'hanh-dong',
  'phieu-luu': 'phieu-luu',
  adventure: 'phieu-luu',
  'hai-huoc': 'hai-huoc',
  hai: 'hai-huoc',
  comedy: 'hai-huoc',
  'tinh-cam': 'tinh-cam',
  romance: 'tinh-cam',
  shoujo: 'tinh-cam',
  'lang-man': 'lang-man',
  'gia-tuong': 'gia-tuong',
  fantasy: 'gia-tuong',
  isekai: 'gia-tuong',
  'chuyen-sinh': 'gia-tuong',
  'phep-thuat': 'gia-tuong',
  magic: 'gia-tuong',
  game: 'gia-tuong',
  'tro-choi': 'gia-tuong',
  'khoa-hoc-vien-tuong': 'khoa-hoc-vien-tuong',
  'vien-tuong': 'khoa-hoc-vien-tuong',
  'sci-fi': 'khoa-hoc-vien-tuong',
  scifi: 'khoa-hoc-vien-tuong',
  mecha: 'khoa-hoc-vien-tuong',
  'kinh-di': 'kinh-di',
  horror: 'kinh-di',
  'bi-an': 'bi-an',
  mystery: 'bi-an',
  'trinh-tham': 'bi-an',
  detective: 'bi-an',
  'sieu-nhien': 'bi-an',
  supernatural: 'bi-an',
  'giat-gan': 'giat-gan',
  thriller: 'giat-gan',
  suspense: 'giat-gan',
  'tam-ly': 'tam-ly',
  psychological: 'tam-ly',
  'chinh-kich': 'chinh-kich',
  drama: 'chinh-kich',
  'doi-thuong': 'chinh-kich',
  'slice-of-life': 'chinh-kich',
  'hoc-duong': 'hoc-duong',
  school: 'hoc-duong',
  'school-life': 'hoc-duong',
  'vo-thuat': 'vo-thuat',
  'martial-arts': 'vo-thuat',
  'tien-hiep': 'tien-hiep',
  'tu-tien': 'tien-hiep',
  'huyen-huyen': 'tien-hiep',
  'co-trang': 'co-trang',
  'lich-su': 'lich-su',
  historical: 'lich-su',
  'the-thao': 'the-thao',
  sports: 'the-thao',
  'am-nhac': 'am-nhac',
  music: 'am-nhac',
  'gia-dinh': 'gia-dinh',
  family: 'gia-dinh',
  'tre-em': 'tre-em',
  kids: 'tre-em',
  'hoat-hinh': 'hoat-hinh',
  anime: 'hoat-hinh',
  'hoat-hinh-3d': 'hoat-hinh',
  hh3d: 'hoat-hinh',
};

export function isK20Source(sourceKey) {
  return typeof sourceKey === 'string' && K20_SOURCE_MAP.has(sourceKey.trim().toLowerCase());
}

function getBaseUrl() {
  if (!env.k20AnimeBaseUrl) {
    throw new HttpError(503, 'K20_ANIME_BASE_URL is not configured', 'Service Unavailable');
  }
  return env.k20AnimeBaseUrl;
}

function parseK20Slug(slug) {
  if (!slug || typeof slug !== 'string') {
    throw new HttpError(400, 'Title slug is required');
  }
  const match = slug.trim().match(/^k20:(s|m)~(.+)$/i);
  if (!match) {
    throw new HttpError(400, 'Invalid K20 Anime title slug');
  }
  const prefix = match[1].toLowerCase();
  const rawSlug = match[2].trim().replace(/^animevietsub:/i, '').trim();
  if (!K20_RAW_SLUG_RE.test(rawSlug)) {
    throw new HttpError(400, 'Invalid K20 Anime title slug');
  }
  return {
    prefix,
    k20Type: prefix === 'm' ? 'movie' : 'series',
    rawSlug,
    canonicalSlug: `k20:${prefix}~${rawSlug}`,
  };
}

function extractReleaseYear(releaseInfo) {
  const direct = parseReleaseYear(releaseInfo);
  if (direct !== null) {
    return direct;
  }
  if (typeof releaseInfo === 'string') {
    const match = releaseInfo.match(/\b(19\d{2}|20\d{2})\b/);
    if (match) {
      return parseReleaseYear(match[1]);
    }
  }
  return null;
}

function mapK20Genres(rawGenres, fallbackSlugs = ['hoat-hinh']) {
  const slugList = [];
  const seen = new Set();

  for (const baseSlug of Array.isArray(fallbackSlugs) ? fallbackSlugs : ['hoat-hinh']) {
    if (baseSlug && !seen.has(baseSlug)) {
      seen.add(baseSlug);
      slugList.push(baseSlug);
    }
  }

  for (const raw of toArray(rawGenres)) {
    if (typeof raw !== 'string') continue;
    for (const token of raw.split(/[,/|]+/)) {
      const normalized = slugifyVi(token);
      if (!normalized) continue;
      const mapped = K20_GENRE_SLUG_ALIASES[normalized];
      if (mapped && !seen.has(mapped)) {
        seen.add(mapped);
        slugList.push(mapped);
      }
    }
    if (slugList.length >= 5) {
      break;
    }
  }

  if (slugList.length === 0) {
    slugList.push('hoat-hinh');
  }
  return toCanonicalGenreObjects(slugList.slice(0, 5));
}

function parseK20Rating(rawRating) {
  const numeric = Number(rawRating);
  if (Number.isFinite(numeric) && numeric > 0 && numeric <= 10) {
    return Number(numeric.toFixed(1));
  }
  return null;
}

function resolveItemCountry(meta, cfg) {
  if (cfg) {
    return { countryCode: cfg.countryCode, countryName: cfg.countryName };
  }
  const countryText = String(meta?.country || '').trim().toLowerCase();
  const genresText = toArray(meta?.genres).join(' ').toLowerCase();
  if (
    countryText.includes('trung') ||
    countryText.includes('china') ||
    genresText.includes('hh3d') ||
    genresText.includes('tiên hiệp')
  ) {
    return { countryCode: 'trung-quoc', countryName: 'Trung Quốc' };
  }
  return { countryCode: 'nhat-ban', countryName: 'Nhật Bản' };
}

async function fetchK20Json(url, { cache, cacheKey, ttlMs, providerLabel = 'K20 AnimeVietsub' } = {}) {
  try {
    return await fetchSafeJson(url, {
      cache,
      cacheKey,
      ttlMs,
      providerLabel,
      headers: { 'user-agent': K20_USER_AGENT },
    });
  } catch (err) {
    if (err instanceof HttpError) {
      throw err;
    }
    throw new HttpError(
      502,
      `${providerLabel} request failed: ${err?.message || 'upstream error'}`,
      'Bad Gateway'
    );
  }
}

function mapK20SummaryItem(meta, cfg) {
  const rawSlug = String(meta?.id ?? '').trim().replace(/^animevietsub:/i, '').trim();
  const title = stripHtml(String(meta?.name ?? '')) || String(meta?.name ?? '').trim();
  if (!K20_RAW_SLUG_RE.test(rawSlug) || !title) {
    return null;
  }

  const resolvedType =
    String(meta?.type || cfg.catalogType).trim().toLowerCase() === 'movie' ? 'movie' : 'series';
  const prefix = resolvedType === 'movie' ? 'm' : 's';
  const slug = `k20:${prefix}~${rawSlug}`;
  const releaseYear = extractReleaseYear(meta.releaseInfo);
  const posterUrl = resolveHttpsImage(meta.poster, meta.background);
  const backdropUrl = resolveHttpsImage(meta.background, meta.poster) || posterUrl;
  const isCompleted =
    resolvedType === 'movie' ||
    cfg.key === 'k20_completed' ||
    /completed|hoàn\s*tất|full/i.test(String(meta.status || ''));
  const { countryCode, countryName } = resolveItemCountry(meta, cfg);

  return {
    id: deterministicUuid(`k20:title:${resolvedType}:${rawSlug}`),
    slug,
    type: resolvedType,
    title,
    originalTitle:
      typeof meta.originalName === 'string' && meta.originalName.trim()
        ? meta.originalName.trim()
        : null,
    synopsis: normalizeSynopsis(meta.description),
    releaseYear,
    releaseDate: null,
    releaseMonth: null,
    releaseLabel: formatReleaseLabel({ releaseYear, releaseMonth: null }),
    durationText: cleanDurationText(meta.runtime),
    durationMinutes: parseDurationMinutes(meta.runtime),
    status: isCompleted ? 'completed' : 'ongoing',
    statusLabel: isCompleted ? 'Hoàn tất' : 'Đang chiếu',
    isUpcoming: false,
    isTheatrical: false,
    countryCode,
    countryName,
    ageRating: null,
    posterUrl,
    backdropUrl,
    quality: 'HD',
    lang: 'Vietsub',
    episodeCurrent: resolvedType === 'movie' ? 'Full' : isCompleted ? 'Hoàn tất' : 'Đang cập nhật',
    rating: parseK20Rating(meta.imdbRating),
    voteCount: null,
    imdbId: null,
    tmdbId: null,
    modifiedAt: null,
    source: cfg.key,
    sourceLabel: cfg.label,
    drmProtected: false,
    genres: mapK20Genres(meta.genres, cfg.genres),
  };
}

export async function getK20Films({ sourceKey = 'k20_anime', q = '', page = 1, limit = 24 } = {}) {
  const cleanKey =
    typeof sourceKey === 'string' && sourceKey.trim()
      ? sourceKey.trim().toLowerCase()
      : 'k20_anime';
  const cfg = K20_SOURCE_MAP.get(cleanKey);
  if (!cfg) {
    throw new HttpError(400, `Unsupported K20 source: ${sourceKey}`);
  }

  const baseUrl = getBaseUrl();
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 24;
  const keywordLower = typeof q === 'string' ? q.trim().toLowerCase() : '';

  const payload = await fetchK20Json(
    `${baseUrl}/catalog/${cfg.catalogType}/${cfg.catalogId}.json`,
    {
      cache: catalogCache,
      cacheKey: `k20:catalog:${cfg.catalogType}:${cfg.catalogId}`,
      ttlMs: CATALOG_CACHE_TTL_MS,
      providerLabel: cfg.label,
    }
  );

  const rawMetas = toArray(payload?.metas);
  const items = [];
  const seenSlugs = new Set();

  for (const meta of rawMetas) {
    if (
      keywordLower &&
      !matchesSearchKeyword(
        [meta?.name, meta?.description, ...toArray(meta?.genres), meta?.releaseInfo],
        keywordLower
      )
    ) {
      continue;
    }
    const mapped = mapK20SummaryItem(meta, cfg);
    if (!mapped || seenSlugs.has(mapped.slug)) {
      continue;
    }
    seenSlugs.add(mapped.slug);
    items.push(mapped);
  }

  const total = items.length;
  const offset = (safePage - 1) * safeLimit;
  const sliced = offset < total ? items.slice(offset, offset + safeLimit) : [];

  return {
    items: sliced,
    total,
    page: safePage,
    limit: safeLimit,
  };
}

function parseEpisodeOrderValue(video) {
  const raw = video?.episode ?? video?.number;
  if (typeof raw === 'number' && Number.isFinite(raw) && raw >= 0) {
    return raw;
  }
  if (typeof raw === 'string' && raw.trim()) {
    const num = Number.parseFloat(raw.trim());
    if (Number.isFinite(num) && num >= 0) {
      return num;
    }
  }
  return null;
}

function parseSeasonOrderValue(video) {
  const raw = video?.season;
  if (typeof raw === 'number' && Number.isFinite(raw) && raw >= 0) {
    return raw;
  }
  if (typeof raw === 'string' && raw.trim()) {
    const num = Number.parseInt(raw.trim(), 10);
    if (Number.isInteger(num) && num >= 0) {
      return num;
    }
  }
  return 1;
}

function sortK20Videos(rawVideos) {
  return toArray(rawVideos)
    .filter((video) => video && typeof video === 'object')
    .map((video, originalIndex) => ({
      video,
      originalIndex,
      season: parseSeasonOrderValue(video),
      episode: parseEpisodeOrderValue(video),
    }))
    .sort((a, b) => {
      if (a.season !== b.season) {
        return a.season - b.season;
      }
      if (a.episode !== null && b.episode !== null && a.episode !== b.episode) {
        return a.episode - b.episode;
      }
      if (a.episode !== null && b.episode === null) {
        return -1;
      }
      if (a.episode === null && b.episode !== null) {
        return 1;
      }
      return a.originalIndex - b.originalIndex;
    })
    .map((entry) => entry.video);
}

async function extractFirstSafeStreamUrl(streams) {
  let ssrfError = null;
  for (const entry of toArray(streams)) {
    const candidate = typeof entry?.url === 'string' ? entry.url.trim() : '';
    if (!isHttpsUrl(candidate)) {
      continue;
    }
    try {
      const validated = await assertSafeExternalUrl(candidate);
      return { url: validated.toString(), ssrfError: null };
    } catch (err) {
      if (err instanceof HttpError && err.statusCode === 403) {
        ssrfError = err;
      }
    }
  }
  return { url: null, ssrfError };
}

async function fetchStreamCandidate(baseUrl, k20Type, targetId) {
  try {
    return await fetchK20Json(`${baseUrl}/stream/${k20Type}/${encodeURIComponent(targetId)}.json`, {
      providerLabel: 'K20 AnimeVietsub Stream',
    });
  } catch (err) {
    if (err instanceof HttpError && err.statusCode === 404) {
      return null;
    }
    throw err;
  }
}

async function resolveK20EpisodeStream({ k20Type, k20VideoId, k20MetaId, baseUrl }) {
  const cacheKey = `k20:stream:${k20Type}:${k20VideoId}:${k20MetaId}`;
  const cached = streamCache.get(cacheKey);
  if (cached) {
    return cached;
  }

  let resolvedUrl = null;
  let ssrfError = null;

  const primaryPayload = await fetchStreamCandidate(baseUrl, k20Type, k20VideoId);
  if (primaryPayload) {
    const extracted = await extractFirstSafeStreamUrl(primaryPayload.streams);
    if (extracted.url) {
      resolvedUrl = extracted.url;
    } else if (extracted.ssrfError) {
      ssrfError = extracted.ssrfError;
    }
  }

  if (!resolvedUrl && k20VideoId !== k20MetaId) {
    const fallbackPayload = await fetchStreamCandidate(baseUrl, k20Type, k20MetaId);
    if (fallbackPayload) {
      const extracted = await extractFirstSafeStreamUrl(fallbackPayload.streams);
      if (extracted.url) {
        resolvedUrl = extracted.url;
      } else if (extracted.ssrfError && !ssrfError) {
        ssrfError = extracted.ssrfError;
      }
    }
  }

  if (!resolvedUrl) {
    if (ssrfError) {
      throw ssrfError;
    }
    throw new HttpError(404, 'Tập phim hiện chưa có nguồn phát khả dụng trên K20 AnimeVietsub');
  }

  const result = {
    hlsUrl: resolvedUrl,
    mp4Url: null,
    embedUrl: null,
    playSources: [
      {
        id: 'k20-hls',
        name: 'K20 Vietsub HD',
        hlsUrl: resolvedUrl,
        embedUrl: null,
      },
    ],
  };

  streamCache.set(cacheKey, result, STREAM_CACHE_TTL_MS);
  return result;
}

export async function getK20TitleBySlug(slug) {
  const { k20Type, rawSlug, canonicalSlug } = parseK20Slug(slug);
  const baseUrl = getBaseUrl();

  const payload = await fetchK20Json(
    `${baseUrl}/meta/${k20Type}/${encodeURIComponent(`animevietsub:${rawSlug}`)}.json`,
    {
    cache: detailCache,
    cacheKey: `k20:meta:${k20Type}:${rawSlug}`,
    ttlMs: DETAIL_CACHE_TTL_MS,
    providerLabel: 'K20 AnimeVietsub',
  });

  const meta = payload?.meta;
  if (!meta || typeof meta !== 'object' || (!meta.id && !meta.name)) {
    throw new HttpError(404, 'Title not found on K20 AnimeVietsub');
  }

  const k20MetaId = String(meta.id || `animevietsub:${rawSlug}`).trim();
  const titleId = deterministicUuid(`k20:title:${k20Type}:${rawSlug}`);
  const title = stripHtml(String(meta.name || rawSlug)) || rawSlug;
  const synopsis = normalizeSynopsis(meta.description);
  const releaseYear = extractReleaseYear(meta.releaseInfo);
  const durationText = cleanDurationText(meta.runtime);
  const durationMinutes = parseDurationMinutes(meta.runtime);
  const posterUrl = resolveHttpsImage(meta.poster, meta.background);
  const backdropUrl = resolveHttpsImage(meta.background, meta.poster) || posterUrl;
  const { countryCode, countryName } = resolveItemCountry(meta, null);
  const fallbackGenres = countryCode === 'trung-quoc' ? ['hoat-hinh', 'tien-hiep'] : ['hoat-hinh'];
  const genres = mapK20Genres(meta.genres, fallbackGenres);
  const isMovie = k20Type === 'movie';
  const isSeries = !isMovie;
  const isCompleted = isMovie || /completed|hoàn\s*tất|full/i.test(String(meta.status || ''));

  const sortedVideos = sortK20Videos(meta.videos);
  const episodeInputs =
    sortedVideos.length > 0
      ? sortedVideos.map((video, idx) => {
          const episodeNumber = idx + 1;
          const k20VideoId =
            typeof video.id === 'string' && video.id.trim()
              ? video.id.trim()
              : `${k20MetaId}:${episodeNumber}`;
          const epTitle =
            stripHtml(String(video.title || video.name || '')) ||
            (isMovie ? 'Full' : `Tập ${episodeNumber}`);
          return {
            episodeNumber,
            k20VideoId,
            title: epTitle,
            synopsis: normalizeSynopsis(video.overview),
            stillUrl: resolveHttpsImage(video.thumbnail, backdropUrl) || backdropUrl,
            episodeSlug: isSeries ? `${canonicalSlug}-tap-${episodeNumber}` : `${canonicalSlug}-full`,
          };
        })
      : [
          {
            episodeNumber: 1,
            k20VideoId: k20MetaId,
            title: 'Full',
            synopsis: null,
            stillUrl: backdropUrl,
            episodeSlug: `${canonicalSlug}-full`,
          },
        ];

  const episodeDtos = episodeInputs.map((ep) => {
    const episodeId = deterministicUuid(`k20:ep:${ep.k20VideoId}`);
    const isFreePreview = isMovie ? true : ep.episodeNumber <= 3;

    episodeIndex.set(episodeId, {
      episodeId,
      titleId,
      titleSlug: canonicalSlug,
      titleName: title,
      synopsis: synopsis || '',
      titleType: isSeries ? 'series' : 'movie',
      episodeSlug: ep.episodeSlug,
      episodeNumber: ep.episodeNumber,
      hlsUrl: null,
      mp4Url: null,
      embedUrl: null,
      durationSeconds: 0,
      isFreePreview,
      maxResolution: '1080p',
      headers: { 'user-agent': K20_USER_AGENT },
      resolveLiveStream: () =>
        resolveK20EpisodeStream({
          k20Type,
          k20VideoId: ep.k20VideoId,
          k20MetaId,
          baseUrl,
        }),
    });

    return {
      id: episodeId,
      slug: ep.episodeSlug,
      seasonNumber: isSeries ? 1 : null,
      episodeNumber: ep.episodeNumber,
      title: ep.title,
      synopsis: ep.synopsis,
      durationSeconds: 0,
      stillUrl: ep.stillUrl,
      isFreePreview,
      drmProtected: false,
      availableServers: ['K20 Vietsub HD'],
    };
  });

  const seasons =
    isSeries && episodeDtos.length > 0
      ? [
          {
            id: deterministicUuid(`k20:season:${rawSlug}:1`),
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
    originalTitle:
      typeof meta.originalName === 'string' && meta.originalName.trim()
        ? meta.originalName.trim()
        : null,
    synopsis,
    releaseYear,
    releaseDate: null,
    releaseMonth: null,
    releaseLabel: formatReleaseLabel({ releaseYear, releaseMonth: null }),
    durationText,
    durationMinutes,
    status: isCompleted ? 'completed' : 'ongoing',
    statusLabel: isCompleted ? 'Hoàn tất' : 'Đang chiếu',
    isUpcoming: false,
    isTheatrical: false,
    countryCode,
    countryName,
    ageRating: null,
    posterUrl,
    backdropUrl,
    quality: 'HD',
    lang: 'Vietsub',
    episodeCurrent: isSeries ? `Tập ${episodeDtos.length}` : 'Full',
    rating: parseK20Rating(meta.imdbRating),
    voteCount: null,
    imdbId: null,
    tmdbId: null,
    modifiedAt: null,
    source: isMovie ? 'k20_movie' : countryCode === 'trung-quoc' ? 'k20_hh3d' : 'k20_anime',
    sourceLabel: 'K20 AnimeVietsub',
    drmProtected: false,
    genres,
    trailerUrl: null,
    actors: toArray(meta.cast).map((c) => String(c || '').trim()).filter(Boolean),
    directors: toArray(meta.director).map((d) => String(d || '').trim()).filter(Boolean),
    countries: [
      {
        id: deterministicUuid(`country:${countryCode}`),
        slug: countryCode,
        name: countryName,
      },
    ],
    episodeTotal: String(episodeDtos.length),
    showtimes: null,
    notify: null,
    alternativeNames: [],
    awards: null,
    writers: [],
    viewCount: null,
    relatedTitles: [],
    seoMeta: {
      source: 'k20_anime',
      k20Type,
      k20Id: k20MetaId,
      status: isCompleted ? 'completed' : 'ongoing',
      statusLabel: isCompleted ? 'Hoàn tất' : 'Đang chiếu',
      isUpcoming: false,
      durationText,
    },
    seasons,
    episodes: episodeDtos,
  };
}

export function resolveK20EpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return episodeIndex.get(episodeId) || null;
}

export function clearK20Cache() {
  catalogCache.clear();
  detailCache.clear();
  streamCache.clear();
  episodeIndex.clear();
}

import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import {
  createBoundedMap,
  createTtlCache,
  deterministicUuid,
  fetchSafeJson,
  formatReleaseLabel,
  normalizeSynopsis,
  parseReleaseYear,
} from './provider-utils.js';
import { toCanonicalGenreObjects } from './taxonomy.js';

const ARCHIVE_BASE_QUERY =
  'collection:feature_films AND mediatype:movies AND format:MPEG4 AND num_reviews:[10 TO *] AND avg_rating:[4 TO 5] AND NOT subject:exploitation';
const LIST_CACHE_TTL_MS = 10 * 60 * 1000;
const DETAIL_CACHE_TTL_MS = 10 * 60 * 1000;

const responseCache = createTtlCache(800, { bypassOnRefresh: true });
const episodeIndex = createBoundedMap(2500);
const reviewsCache = createBoundedMap(300);
const statsCache = createBoundedMap(500);

export const ARCHIVE_COLLECTION_SOURCES = [
  { key: 'ia_noir', collection: 'Film_Noir', label: 'Archive Film Noir', genres: ['hinh-su'] },
  { key: 'ia_scifi', collection: 'SciFi_Horror', label: 'Archive Sci-Fi & Kinh dị', genres: ['vien-tuong', 'kinh-di'] },
  { key: 'ia_comedy', collection: 'Comedy_Films', label: 'Archive Phim Hài', genres: ['hai-huoc'] },
  { key: 'ia_silent', collection: 'silent_films', label: 'Archive Phim Câm', genres: ['kinh-dien'] },
  { key: 'ia_color', collection: 'colorized-movies', label: 'Archive Phim Phục Chế Màu', genres: ['kinh-dien'] },
  { key: 'ia_tv', collection: 'classic_tv', label: 'Archive Truyền Hình Kinh Điển', genres: ['kinh-dien'] },
  { key: 'ia_vhs', collection: 'vhsvault', label: 'Archive Kho Băng VHS', genres: ['kinh-dien'] },
  { key: 'ia_anime', collection: 'anime', label: 'Archive Anime Cổ Điển', genres: ['hoat-hinh'] },
  { key: 'ia_cartoon', collection: 'animationandcartoons', label: 'Archive Hoạt Hình Kinh Điển', genres: ['hoat-hinh'] },
  { key: 'ia_vintage', collection: 'vintage_cartoons', label: 'Archive Hoạt Hình Cổ', genres: ['hoat-hinh'] },
  { key: 'ia_shorts', collection: 'short_films', label: 'Archive Phim Ngắn', genres: ['phim-ngan'] },
  { key: 'ia_animshorts', collection: 'more_animation', label: 'Archive Hoạt Hình Ngắn', genres: ['hoat-hinh'] },
  { key: 'ia_prelinger', collection: 'prelinger', label: 'Archive Tư Liệu Lịch Sử', genres: ['tai-lieu', 'lich-su'] },
  { key: 'ia_trailers', collection: 'movie_trailers', label: 'Archive Trailer Phim', genres: ['kinh-dien'] },
  { key: 'ia_hallfame', collection: 'silenthalloffame', label: 'Archive Điện Ảnh Câm', genres: ['kinh-dien'] },
  { key: 'ia_machinima', collection: 'machinima', label: 'Archive Phim Machinima', genres: ['kinh-dien'] },
  { key: 'ia_siggraph', collection: 'siggraph', label: 'Archive Đồ Họa SIGGRAPH', genres: ['kinh-dien'] },
  { key: 'ia_maps', collection: 'multi-animator-projects', label: 'Archive Hoạt Hình Cộng Đồng', genres: ['hoat-hinh'] },
  { key: 'ia_unsorted', collection: 'feature_films_unsorted', label: 'Archive Phim Lẻ Khám Phá', genres: ['kinh-dien'] },
  { key: 'ia_arts', collection: 'artsandmusicvideos', label: 'Archive Nghệ Thuật & Âm Nhạc', genres: ['am-nhac'] },
  { key: 'ia_classiccart', collection: 'classic_cartoons', label: 'Archive Hoạt Hình Cổ Điển', genres: ['hoat-hinh'] },
  { key: 'ia_community', collection: 'opensource_movies', label: 'Archive Phim Cộng Đồng', genres: ['kinh-dien'] },
  { key: 'ia_nasa', collection: 'nasa', label: 'Archive NASA Vũ Trụ', genres: ['vu-tru-khoa-hoc', 'tai-lieu'] },
  { key: 'ia_movies', collection: 'moviesandfilms', label: 'Archive Điện Ảnh Tổng Hợp', genres: ['kinh-dien'] },
  { key: 'ia_sheep', collection: 'ElectricSheep', label: 'Archive Nghệ Thuật Thị Giác', genres: ['phim-ngan', 'phim-doc-lap'] },
  {
    key: 'ia_kungfu',
    customQuery:
      'collection:(feature_films OR moviesandfilms OR opensource_movies) AND (title:("Kung Fu" OR "Shaolin" OR "Bruce Lee" OR "Jackie Chan" OR "Shaw Brothers" OR "Jet Li" OR "Drunken Master" OR "Fist of Fury")) AND mediatype:movies AND format:MPEG4 AND NOT subject:adult AND NOT subject:erotica AND NOT title:erotic AND NOT title:"Dragon Ball" AND NOT title:"Mortal Kombat"',
    label: 'Archive Võ Thuật & Hồng Kông',
    countryCode: 'hong-kong',
    countryName: 'Hồng Kông',
    genres: ['vo-thuat', 'hanh-dong', 'kinh-dien'],
  },
  { key: 'ia_vhsmovies', collection: 'vhsmovies', label: 'Archive Băng Hình VHS Cổ', genres: ['kinh-dien'] },
  { key: 'ia_billsprague', collection: 'billspraguefilm', label: 'Archive Bill Sprague Kinh Điển', genres: ['kinh-dien'] },
  { key: 'ia_tvmovies', collection: 'televisionmovies', label: 'Archive Phim Truyền Hình Cổ', genres: ['chinh-kich', 'kinh-dien'] },
  { key: 'ia_picfixer', collection: 'feature_films_picfixer', label: 'Archive Phim Phục Chế Picfixer', genres: ['kinh-dien'] },
  { key: 'ia_videocellar', collection: 'TheVideoCellarCollection', label: 'Archive Hầm Phim Cổ Điển', genres: ['chinh-kich', 'kinh-dien'] },
  { key: 'ia_aufstx', collection: 'aufstx', label: 'Archive Phim Độc Lập Austin', genres: ['phim-doc-lap'] },
  { key: 'ia_filmscifi', collection: 'film_scifi', label: 'Archive Khoa Học Viễn Tưởng', genres: ['khoa-hoc-vien-tuong', 'kinh-dien'] },
  { key: 'ia_nfpf', collection: 'nationalfilmpreservationfoundation', label: 'Archive Bảo Tồn Điện Ảnh Mỹ', genres: ['kinh-dien', 'lich-su'] },
  { key: 'ia_cliffhangers', collection: 'cliffhangers', label: 'Archive Series Hồi Hộp Cổ', genres: ['hanh-dong', 'phieu-luu'] },
  { key: 'ia_satcartoons', collection: 'saturdaymorningcartoons', label: 'Archive Hoạt Hình Cuối Tuần', genres: ['hoat-hinh'] },
  { key: 'ia_brickfilms', collection: 'brick_films', label: 'Archive Hoạt Hình Stop-Motion LEGO', genres: ['hoat-hinh', 'phim-ngan'] },
  { key: 'ia_rusanim', collection: 'russiananimationcartoons', label: 'Archive Hoạt Hình Nga Cổ Điển', countryCode: 'nga', countryName: 'Nga', genres: ['hoat-hinh', 'kinh-dien'] },
  { key: 'ia_animemisc', collection: 'anime_miscellaneous', label: 'Archive Kho Anime Tổng Hợp', countryCode: 'nhat-ban', countryName: 'Nhật Bản', genres: ['hoat-hinh'] },
  { key: 'ia_cultural', collection: 'culturalandacademicfilms', label: 'Archive Tài Liệu Văn Hóa', genres: ['tai-lieu'] },
  { key: 'ia_fedflix', collection: 'FedFlix', label: 'Archive Tư Liệu FedFlix Mỹ', genres: ['tai-lieu', 'lich-su'] },
  { key: 'ia_edufilms', collection: 'educationalfilms', label: 'Archive Phim Giáo Dục Cổ', genres: ['tai-lieu'] },
  { key: 'ia_tv50s', collection: 'classic_tv_1950s', label: 'Archive Truyền Hình Thập Niên 50', genres: ['kinh-dien'] },
  { key: 'ia_tv60s', collection: 'classic_tv_1960s', label: 'Archive Truyền Hình Thập Niên 60', genres: ['kinh-dien'] },
  { key: 'ia_tv70s', collection: 'classic_tv_1970s', label: 'Archive Truyền Hình Thập Niên 70', genres: ['kinh-dien'] },
  { key: 'ia_tv90s', collection: 'classic_tv_1990s', label: 'Archive Truyền Hình Thập Niên 90', genres: ['kinh-dien'] },
  { key: 'ia_german', collection: 'mid-century-german-film', label: 'Archive Điện Ảnh Đức Cổ', countryCode: 'duc', countryName: 'Đức', genres: ['kinh-dien', 'lich-su'] },
  { key: 'ia_kinofilm', collection: 'KINOfilm', label: 'Archive Điện Ảnh Pháp Kino', countryCode: 'phap', countryName: 'Pháp', genres: ['phim-doc-lap', 'kinh-dien'] },
  { key: 'ia_dutch', collection: 'collectie_filmcollectief', label: 'Archive Điện Ảnh Hà Lan', countryCode: 'ha-lan', countryName: 'Hà Lan', genres: ['tai-lieu', 'kinh-dien'] },
  { key: 'ia_jptv', collection: 'miscellaneous-japanese-tv', label: 'Archive Truyền Hình Nhật Bản', countryCode: 'nhat-ban', countryName: 'Nhật Bản', genres: ['kinh-dien'] },
  { key: 'ia_krtv', collection: 'southkoreantv', label: 'Archive Truyền Hình Hàn Quốc', countryCode: 'han-quoc', countryName: 'Hàn Quốc', genres: ['kinh-dien'] },
  { key: 'ia_thtv', collection: 'thaitelevision', label: 'Archive Truyền Hình Thái Lan', countryCode: 'thai-lan', countryName: 'Thái Lan', genres: ['kinh-dien'] },
];

function defaultArchiveGenres(genreSlugs = ['kinh-dien']) {
  const list = Array.isArray(genreSlugs) && genreSlugs.length > 0 ? genreSlugs : ['kinh-dien'];
  return toCanonicalGenreObjects(list);
}

const ARCHIVE_COLLECTION_MAP = new Map(ARCHIVE_COLLECTION_SOURCES.map((src) => [src.key, src]));
export const ARCHIVE_COLLECTION_SOURCE_KEYS = ARCHIVE_COLLECTION_SOURCES.map((src) => src.key);

export function isArchiveCollectionSource(sourceKey) {
  return typeof sourceKey === 'string' && ARCHIVE_COLLECTION_MAP.has(sourceKey.trim().toLowerCase());
}

function getBaseUrl() {
  if (!env.archiveBaseUrl) {
    throw new HttpError(503, 'ARCHIVE_BASE_URL is not configured', 'Service Unavailable');
  }
  return env.archiveBaseUrl;
}

function inferMaxResolution(heightValue) {
  const height = Number.parseInt(String(heightValue ?? ''), 10);
  if (!Number.isInteger(height) || height <= 0) {
    return '720p';
  }
  if (height >= 2160) return '2160p';
  if (height >= 1080) return '1080p';
  if (height >= 720) return '720p';
  return '480p';
}

function selectBestMp4File(files) {
  if (!Array.isArray(files)) {
    return null;
  }
  const mp4Files = files.filter(
    (file) => file && typeof file.name === 'string' && file.name.toLowerCase().endsWith('.mp4')
  );
  if (mp4Files.length === 0) {
    return null;
  }

  mp4Files.sort((a, b) => {
    const heightDiff = (Number(b.height) || 0) - (Number(a.height) || 0);
    if (heightDiff !== 0) {
      return heightDiff;
    }
    return (Number(b.size) || 0) - (Number(a.size) || 0);
  });

  return mp4Files[0];
}

function selectBestThumbFile(files) {
  if (!Array.isArray(files)) {
    return null;
  }
  const thumbFiles = files
    .filter(
      (file) =>
        file &&
        typeof file.name === 'string' &&
        /\.thumbs\/.*\.jpg$/i.test(file.name.trim())
    )
    .sort((a, b) => a.name.localeCompare(b.name));
  if (thumbFiles.length === 0) {
    return null;
  }
  const nonFirst =
    thumbFiles.length > 1
      ? thumbFiles.filter((file) => !/_000001\.jpg$/i.test(file.name.trim()))
      : thumbFiles;
  const candidates = nonFirst.length > 0 ? nonFirst : thumbFiles;
  return candidates[Math.floor(candidates.length / 2)];
}

function buildDownloadUrl(identifier, fileName) {
  const encodedId = encodeURIComponent(identifier);
  const encodedPath = String(fileName)
    .split('/')
    .map((segment) => encodeURIComponent(segment))
    .join('/');
  return `${getBaseUrl()}/download/${encodedId}/${encodedPath}`;
}

function mapDocToSummary(
  doc,
  {
    source = 'archive',
    sourceLabel = 'Kinh điển quốc tế',
    genres = ['kinh-dien'],
    countryCode = 'us',
    countryName = 'Quốc tế',
  } = {}
) {
  const identifier = String(doc.identifier).trim();
  const slug = `ia:${identifier}`;
  const title = Array.isArray(doc.title)
    ? String(doc.title[0] || identifier).trim()
    : String(doc.title || identifier).trim();
  const rawDesc = Array.isArray(doc.description) ? doc.description[0] : doc.description;
  const posterUrl = `${getBaseUrl()}/services/img/${encodeURIComponent(identifier)}`;

  const avgRatingRaw = Number(doc.avg_rating);
  const rating =
    Number.isFinite(avgRatingRaw) && avgRatingRaw > 0
      ? Number((avgRatingRaw * 2).toFixed(1))
      : null;
  const numReviewsRaw = Number(doc.num_reviews);
  const voteCount = Number.isFinite(numReviewsRaw) && numReviewsRaw >= 0 ? numReviewsRaw : null;

  if (rating !== null || voteCount !== null) {
    statsCache.set(identifier, { rating, voteCount });
  }

  const releaseYear = parseReleaseYear(Array.isArray(doc.year) ? doc.year[0] : doc.year);

  return {
    id: deterministicUuid(`ia:title:${identifier}`),
    slug,
    type: 'movie',
    title,
    originalTitle: title,
    synopsis: normalizeSynopsis(rawDesc),
    releaseYear,
    releaseDate: null,
    releaseMonth: null,
    releaseLabel: formatReleaseLabel({ releaseYear, releaseMonth: null }),
    durationText: null,
    durationMinutes: null,
    status: 'completed',
    statusLabel: 'Hoàn tất',
    isUpcoming: false,
    isTheatrical: false,
    countryCode,
    countryName,
    ageRating: null,
    posterUrl,
    backdropUrl: posterUrl,
    quality: 'HD',
    lang: 'Original',
    episodeCurrent: 'Full',
    rating,
    voteCount,
    imdbId: null,
    tmdbId: null,
    modifiedAt: null,
    source,
    sourceLabel,
    drmProtected: false,
    genres: defaultArchiveGenres(genres),
  };
}

function normalizeArchiveReviews(rawReviews) {
  if (!Array.isArray(rawReviews)) {
    return [];
  }
  return rawReviews
    .filter((entry) => entry && typeof entry === 'object' && (entry.reviewbody || entry.reviewtitle))
    .map((entry) => ({
      reviewer: typeof entry.reviewer === 'string' && entry.reviewer.trim() ? entry.reviewer.trim() : 'Archive User',
      stars: Math.min(5, Math.max(1, Number.parseInt(String(entry.stars ?? '5'), 10) || 5)),
      reviewtitle: typeof entry.reviewtitle === 'string' ? entry.reviewtitle.trim() : '',
      reviewbody: typeof entry.reviewbody === 'string' ? entry.reviewbody.trim() : '',
      reviewdate: typeof entry.reviewdate === 'string' ? entry.reviewdate.trim() : null,
    }));
}

async function runArchiveSearchQuery({
  baseQuery,
  q = '',
  page = 1,
  limit = 12,
  sortExpr = 'num_reviews desc',
  cacheKeyPrefix = 'ia:search',
  providerLabel = 'Internet Archive',
  source = 'archive',
  sourceLabel = 'Kinh điển quốc tế',
  genres = ['kinh-dien'],
  countryCode = 'us',
  countryName = 'Quốc tế',
}) {
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 12;
  const keyword = typeof q === 'string' ? q.trim() : '';
  const sanitizedKeyword = keyword.replace(/[()[\]{}"~*^?:\\]/g, ' ').replace(/\s+/g, ' ').trim();

  const queryExpr = sanitizedKeyword
    ? `(${baseQuery}) AND (title:(${sanitizedKeyword}) OR description:(${sanitizedKeyword}))`
    : baseQuery;

  const params = new URLSearchParams({
    q: queryExpr,
    rows: String(safeLimit),
    page: String(safePage),
    output: 'json',
  });
  for (const field of ['identifier', 'title', 'year', 'description', 'avg_rating', 'num_reviews']) {
    params.append('fl[]', field);
  }
  params.append('sort[]', sortExpr);

  const url = `${getBaseUrl()}/advancedsearch.php?${params.toString()}`;
  const payload = await fetchSafeJson(url, {
    cache: responseCache,
    cacheKey: `${cacheKeyPrefix}:${params.toString()}`,
    ttlMs: LIST_CACHE_TTL_MS,
    providerLabel,
  });

  const docs = Array.isArray(payload?.response?.docs) ? payload.response.docs : [];
  const total = Number(payload?.response?.numFound) || docs.length;

  return {
    items: docs
      .filter((doc) => typeof doc?.identifier === 'string' && doc.identifier.trim())
      .map((doc) => mapDocToSummary(doc, { source, sourceLabel, genres, countryCode, countryName })),
    total,
    page: safePage,
    limit: safeLimit,
  };
}

export async function getArchiveFeatureFilms({ q = '', page = 1, limit = 12 } = {}) {
  return runArchiveSearchQuery({
    baseQuery: ARCHIVE_BASE_QUERY,
    q,
    page,
    limit,
    sortExpr: 'num_reviews desc',
    cacheKeyPrefix: 'ia:search',
    providerLabel: 'Internet Archive',
    source: 'archive',
    sourceLabel: 'Kinh điển quốc tế',
    genres: ['kinh-dien'],
  });
}

export async function getArchiveCollectionFilms({ sourceKey, q = '', page = 1, limit = 24 } = {}) {
  const cleanKey = typeof sourceKey === 'string' ? sourceKey.trim().toLowerCase() : '';
  const cfg = ARCHIVE_COLLECTION_MAP.get(cleanKey);
  if (!cfg) {
    throw new HttpError(400, `Unsupported Internet Archive collection: ${sourceKey}`);
  }

  return runArchiveSearchQuery({
    baseQuery:
      cfg.customQuery ||
      `collection:(${cfg.collection}) AND mediatype:(movies) AND format:(MPEG4) AND NOT subject:exploitation AND NOT subject:adult`,
    q,
    page,
    limit,
    sortExpr: 'downloads desc',
    cacheKeyPrefix: `ia:col:${cfg.key}`,
    providerLabel: cfg.label,
    source: cfg.key,
    sourceLabel: cfg.label,
    genres: cfg.genres,
    countryCode: cfg.countryCode || 'us',
    countryName: cfg.countryName || 'Quốc tế',
  });
}

export async function getArchiveTitleBySlug(slug) {
  if (!slug || typeof slug !== 'string') {
    throw new HttpError(400, 'Title slug is required');
  }
  const identifier = slug.trim().replace(/^ia:/i, '').trim();
  if (!identifier) {
    throw new HttpError(400, 'Archive identifier is required');
  }

  const url = `${getBaseUrl()}/metadata/${encodeURIComponent(identifier)}`;
  const payload = await fetchSafeJson(url, {
    cache: responseCache,
    cacheKey: `ia:meta:${identifier}`,
    ttlMs: DETAIL_CACHE_TTL_MS,
    providerLabel: 'Internet Archive',
  });

  if (!payload || (!payload.metadata && !Array.isArray(payload.files))) {
    throw new HttpError(404, 'Archive title not found');
  }

  const mp4File = selectBestMp4File(payload.files);
  if (!mp4File) {
    throw new HttpError(404, 'No playable MP4 stream found on Internet Archive');
  }

  const reviews = normalizeArchiveReviews(payload.reviews);
  const fullSlug = `ia:${identifier}`;
  reviewsCache.set(fullSlug, reviews);
  reviewsCache.set(identifier, reviews);

  const meta = payload.metadata && typeof payload.metadata === 'object' ? payload.metadata : {};
  const cachedStats = statsCache.get(identifier);
  let rating = cachedStats?.rating ?? null;
  let voteCount = cachedStats?.voteCount ?? null;

  if (rating === null && reviews.length > 0) {
    const avgStars = reviews.reduce((sum, item) => sum + item.stars, 0) / reviews.length;
    rating = Number((avgStars * 2).toFixed(1));
    voteCount = reviews.length;
    statsCache.set(identifier, { rating, voteCount });
  }

  const rawTitle = Array.isArray(meta.title) ? meta.title[0] : meta.title;
  const title = String(rawTitle || identifier).trim();
  const rawDesc = Array.isArray(meta.description) ? meta.description[0] : meta.description;
  const synopsis = normalizeSynopsis(rawDesc);
  const releaseYear = parseReleaseYear(Array.isArray(meta.year) ? meta.year[0] : meta.year);
  const defaultThumbUrl = `${getBaseUrl()}/services/img/${encodeURIComponent(identifier)}`;
  const thumbFile = selectBestThumbFile(payload.files);
  const hdThumbUrl = thumbFile ? buildDownloadUrl(identifier, thumbFile.name.trim()) : null;
  const posterUrl = hdThumbUrl || defaultThumbUrl;
  const backdropUrl = hdThumbUrl || posterUrl;
  const mp4Url = buildDownloadUrl(identifier, mp4File.name);
  const durationSeconds = Math.max(0, Math.round(Number.parseFloat(String(mp4File.length || '0')) || 0));
  const durationMinutes = durationSeconds > 0 ? Math.max(1, Math.round(durationSeconds / 60)) : null;
  const durationText = durationMinutes ? `${durationMinutes} phút` : null;
  const maxResolution = inferMaxResolution(mp4File.height);

  const titleId = deterministicUuid(`ia:title:${identifier}`);
  const episodeId = deterministicUuid(`ia:episode:${identifier}:full`);
  const sourceId = deterministicUuid(`ia:source:${identifier}:mp4`);

  const sources = [
    {
      id: sourceId,
      serverName: 'Internet Archive MP4',
      label: 'Internet Archive MP4',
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
    episodeSlug: `${fullSlug}-full`,
    episodeNumber: 1,
    manifestUrl: mp4Url,
    sources,
    streamType: 'mp4',
    durationSeconds,
    isFreePreview: true,
    maxResolution,
    headers: {},
  });

  const directors = (Array.isArray(meta.director) ? meta.director : meta.director ? [meta.director] : [])
    .map((d) => String(d).trim())
    .filter(Boolean);

  return {
    id: titleId,
    slug: fullSlug,
    type: 'movie',
    title,
    originalTitle: title,
    synopsis,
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
    countryCode: 'us',
    countryName: 'Quốc tế',
    ageRating: null,
    posterUrl,
    backdropUrl,
    quality: maxResolution === '1080p' || maxResolution === '2160p' ? 'FHD' : 'HD',
    lang: 'Original',
    episodeCurrent: 'Full',
    rating,
    voteCount,
    imdbId: null,
    tmdbId: null,
    modifiedAt: null,
    source: 'archive',
    sourceLabel: 'Kinh điển quốc tế',
    drmProtected: false,
    genres: defaultArchiveGenres(),
    trailerUrl: null,
    actors: [],
    directors,
    countries: [{ id: deterministicUuid('country:us'), slug: 'us', name: 'Quốc tế' }],
    episodeTotal: '1',
    showtimes: null,
    notify: null,
    alternativeNames: [],
    awards: null,
    writers: [],
    viewCount: null,
    relatedTitles: [],
    seoMeta: {
      source: 'archive',
      identifier,
      reviewsCount: reviews.length,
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
        availableServers: ['Internet Archive MP4'],
      },
    ],
  };
}

export function getArchiveCachedReviews(slug) {
  if (!slug || typeof slug !== 'string') {
    return [];
  }
  const clean = slug.trim();
  return reviewsCache.get(clean) || reviewsCache.get(clean.replace(/^ia:/i, '')) || [];
}

export function resolveArchiveEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return episodeIndex.get(episodeId) || null;
}

export function clearArchiveCache() {
  responseCache.clear();
  episodeIndex.clear();
  reviewsCache.clear();
  statsCache.clear();
}

import { HttpError } from '../../common/errors.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import {
  clearCnAiFilmsCache,
  fetchAllCnAiBuckets,
  getAcFunAiDetail,
  getCnMacCmsAiDetail,
  hasConfiguredCnAiSources,
  resolveCnAiFilmEpisodeById,
} from './cn-ai-films.live.js';
import {
  createBoundedMap,
  createTtlCache,
  deterministicUuid,
  fetchSafeJson,
  formatReleaseLabel,
  isValidHttpUrl,
  normalizeSynopsis,
  optimizeOdyseeThumbnailUrl,
  parseIsoReleaseDate,
  parseReleaseYear,
  toArray,
} from './provider-utils.js';

const LIST_CACHE_TTL_MS = 5 * 60 * 1000;
const DETAIL_CACHE_TTL_MS = 5 * 60 * 1000;
const STREAM_PROBE_TIMEOUT_MS = 3500;

const HOST_RE = /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+$/i;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const CLAIM_ID_RE = /^[0-9a-f]{40}$/i;
const DM_VIDEO_ID_RE = /^[a-z0-9]{5,12}$/i;
const ARCHIVE_ID_RE = /^[a-z0-9][a-z0-9._-]{1,139}$/i;
const CN_SITE_KEY_RE = /^[a-z0-9]{2,12}$/i;
const CN_VOD_ID_RE = /^\d{1,12}$/;
const ACFUN_ID_RE = /^\d{4,12}$/;

const PEERTUBE_ALLOWED_CATEGORIES = new Set([2, 4, 7]);
const PEERTUBE_BLOCKED_HOSTS = new Set(['peertube.dngr.us', 'www.pony.tube', 'pony.tube']);

const DM_FIELDS =
  'id,title,duration,thumbnail_720_url,thumbnail_1080_url,embed_url,created_time,description,views_total,language,country,tags,owner.screenname';
const ARCHIVE_AI_QUERY =
  'collection:opensource_movies AND format:MPEG4 AND (title:"AI Short Film" OR title:"AI Film" OR title:"AI Generated" OR subject:"AI film" OR subject:"AI short film") AND NOT subject:adult AND NOT subject:nsfw';

const AI_SIGNAL_RE =
  /\b(?:ai\s+(?:short\s+)?film|ai\s+film|ai\s+movie|ai\s+feature|ai\s+short|ai-film|ai-short-film|full\s+(?:length\s+)?ai\s+movie|ai\s+generated|ai-generated|ai\s+assisted|ai-assisted|100%\s+ai|made\s+(?:with|by)\s+ai|ai\s+cinema|ai\s+animation|ai\s+anime|ai\s+enhanced|ai\s+horror|ai\s+sci-?fi|ai\s+fantasy|ai\s+thriller|gen\s*ai|generative\s+ai|midjourney|comfyui|stable\s*diffusion|imagineart|runwayml|runway\s*gen|openai\s+sora|sora\s+(?:2\s+)?(?:short\s+)?film|sora\s*ai|kling\s*ai|luma\s+dream|pika\s+labs|veo\s*[23]|hailuo|minimax|artificial\s+intelligence|phim\s+(?:ngắn\s+)?ai|hoạt\s+hình\s+ai)\b/i;

const FILM_CUE_RE =
  /\b(?:film|movie|cinema|short|sci-?fi|horror|fantasy|animation|animated|story|tale|thriller|cyberpunk|anime|trailer|episode|chronicle|dream|world|odyssey|ghoul|vision|nightmare|future)\b/i;

const EXCLUDE_TITLE_RE =
  /\b(?:cover|song|music\s+video|tutorial|how\s+to|podcast|interview|review|news|lecture|webinar|course|lesson|talk|panel|guide|install|benchmark|dub|projector|pan\s+am|air\s+force|wwii|1944|1959|1960|1962|1964|game|gameplay|minecraft|let['’]s\s+play|audio\s+short|pony|cutie\s+mark|study|cost\s+overrun|trade\s+war|xrevent|filmmaking|marketing\s+video|upscale|reaction|explained|prompt\s+guide|comparison|top\s+\d+|best\s+ai\s+tools|free\s+ai\s+video\s+generator|trailer\s+compilation|movie\s+posters|val\s+kilmer|first\s+ai\s+movie\s+star|exposed|trump|biden|putin|hitler|election|crypto|bitcoin|police|nude|age\s+restricted|instructions)\b/i;

const EXCLUDE_TAGS = new Set(['mature', 'nsfw', 'porn', 'xxx', 'sex', 'nudity', 'adult']);

const PEERTUBE_DEFAULT_QUERIES = [
  { search: 'ai short film', category: '' },
  { search: 'ai generated film', category: '' },
  { search: 'ai animation', category: '2' },
  { search: 'midjourney', category: '2' },
  { search: 'stable diffusion', category: '2' },
];

const ODYSEE_DEFAULT_QUERIES = [
  'ai short film',
  'ai movie',
  'ai sci-fi short film',
  'ai animation short film',
  'ai horror short film',
];

const DM_DEFAULT_QUERIES = [
  { search: 'ai short film', minSec: 60, maxSec: 1800, limit: 20 },
  { search: 'ai sci-fi short', minSec: 60, maxSec: 1800, limit: 15 },
  { search: 'ai horror short', minSec: 60, maxSec: 1800, limit: 15 },
  { search: 'ai animation', minSec: 60, maxSec: 1800, limit: 15 },
  { search: '"full ai movie"', minSec: 1800, maxSec: 9000, limit: 15 },
  { search: '"ai movie"', minSec: 1800, maxSec: 9000, limit: 15 },
];

const responseCache = createTtlCache(300);
const episodeIndex = createBoundedMap(1500);
const summaryThumbCache = createBoundedMap(1000);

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

function resolveHttpsImage(primary, fallback = null) {
  if (isHttpsUrl(primary)) return primary.trim();
  if (isHttpsUrl(fallback)) return fallback.trim();
  return null;
}

function normalizeTitleKey(title) {
  return String(title || '')
    .toLowerCase()
    .replace(/[^a-z0-9\u00c0-\u1ef9\u3040-\u30ff\u4e00-\u9fff\uac00-\ud7af]+/g, ' ')
    .trim();
}

function normalizeDuration(rawSeconds) {
  const durationSeconds = Math.max(0, Math.round(Number(rawSeconds) || 0));
  const durationMinutes = durationSeconds > 0 ? Math.max(1, Math.round(durationSeconds / 60)) : null;
  const durationText = durationMinutes ? `${durationMinutes} phút` : null;
  return { durationSeconds, durationMinutes, durationText };
}

function formatUnixTimestamp(secValue) {
  const sec = Number(secValue);
  if (!Number.isFinite(sec) || sec <= 0) {
    return {
      releaseYear: null,
      releaseMonth: null,
      releaseDate: null,
      modifiedAt: null,
    };
  }
  const date = new Date(sec * 1000);
  if (Number.isNaN(date.getTime())) {
    return {
      releaseYear: null,
      releaseMonth: null,
      releaseDate: null,
      modifiedAt: null,
    };
  }
  const releaseYear = date.getUTCFullYear();
  const releaseMonth = date.getUTCMonth() + 1;
  const releaseDay = date.getUTCDate();
  const mm = String(releaseMonth).padStart(2, '0');
  const dd = String(releaseDay).padStart(2, '0');
  return {
    releaseYear,
    releaseMonth,
    releaseDate: `${releaseYear}-${mm}-${dd}`,
    modifiedAt: date.toISOString(),
  };
}

function inferQualityFromHeight(height) {
  if (height >= 2160) return '4K';
  if (height >= 1080) return 'FHD';
  if (height >= 720) return 'HD';
  if (height > 0) return 'SD';
  return 'HD';
}

function resolutionStringFromHeight(height) {
  if (height >= 2160) return '2160p';
  if (height >= 1080) return '1080p';
  if (height >= 720) return '720p';
  if (height > 0 && height < 720) return '480p';
  return '1080p';
}

function matchesSearchKeyword(rawParts, keywordLower) {
  if (!keywordLower) {
    return true;
  }
  const haystack = rawParts.filter(Boolean).join(' ').toLowerCase();
  return haystack.includes(keywordLower);
}

function aiGenres() {
  return [
    {
      id: deterministicUuid('genre:phim-ai'),
      slug: 'phim-ai',
      name: 'Phim AI',
    },
  ];
}

function buildAiSummaryItem({
  seedKey,
  slug,
  title,
  synopsis,
  releaseYear = null,
  releaseDate = null,
  releaseMonth = null,
  durationSeconds = 0,
  posterUrl = null,
  backdropUrl = null,
  quality = 'HD',
  lang = null,
  countryCode = null,
  countryName = 'Quốc tế',
  modifiedAt = null,
}) {
  const { durationMinutes, durationText } = normalizeDuration(durationSeconds);
  const safePoster = posterUrl || backdropUrl || null;
  const safeBackdrop = backdropUrl || safePoster || null;

  if (safePoster || safeBackdrop) {
    summaryThumbCache.set(slug, { posterUrl: safePoster, backdropUrl: safeBackdrop });
  }

  return {
    id: deterministicUuid(seedKey),
    slug,
    type: 'movie',
    title,
    originalTitle: null,
    synopsis: normalizeSynopsis(synopsis),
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
    countryCode,
    countryName,
    ageRating: null,
    posterUrl: safePoster,
    backdropUrl: safeBackdrop,
    quality,
    lang,
    episodeCurrent: 'Full',
    rating: null,
    voteCount: null,
    imdbId: null,
    tmdbId: null,
    modifiedAt,
    source: 'ai',
    sourceLabel: 'Phim AI',
    drmProtected: false,
    genres: aiGenres(),
  };
}

function buildAiTitleDetail({
  summary,
  episodeSeed,
  sources,
  durationSeconds = 0,
  maxResolution = '1080p',
  directors = [],
  viewCount = null,
  seoMeta = {},
}) {
  const normalizedSources = sources.map((src, idx) => ({
    ...src,
    isDefault: idx === 0,
  }));
  const defaultSource = normalizedSources[0];
  const episodeId = deterministicUuid(episodeSeed);

  episodeIndex.set(episodeId, {
    episodeId,
    titleId: summary.id,
    titleSlug: summary.slug,
    titleType: 'movie',
    episodeSlug: `${summary.slug}-full`,
    episodeNumber: 1,
    manifestUrl: defaultSource.manifestUrl,
    sources: normalizedSources,
    streamType: defaultSource.streamType,
    durationSeconds,
    isFreePreview: true,
    maxResolution,
    headers: {},
  });

  return {
    ...summary,
    trailerUrl: null,
    actors: [],
    directors,
    countries: [
      {
        id: deterministicUuid(`country:${summary.countryCode || 'quoc-te'}`),
        slug: summary.countryCode || 'quoc-te',
        name: summary.countryName,
      },
    ],
    episodeTotal: '1',
    showtimes: null,
    notify: null,
    alternativeNames: [],
    awards: null,
    writers: [],
    viewCount,
    relatedTitles: [],
    seoMeta: {
      source: 'ai',
      status: 'completed',
      statusLabel: 'Hoàn tất',
      isUpcoming: false,
      durationText: summary.durationText,
      ...seoMeta,
    },
    seasons: [],
    episodes: [
      {
        id: episodeId,
        slug: `${summary.slug}-full`,
        seasonNumber: null,
        episodeNumber: 1,
        title: summary.title,
        synopsis: summary.synopsis,
        durationSeconds,
        stillUrl: summary.backdropUrl,
        isFreePreview: true,
        drmProtected: false,
        availableServers: normalizedSources.map((s) => s.serverName),
      },
    ],
  };
}

function parseAiSlug(slug) {
  if (!slug || typeof slug !== 'string') {
    throw new HttpError(400, 'Title slug is required');
  }
  const clean = slug.trim();
  const body = clean.replace(/^ai:/i, '').trim();
  if (!body) {
    throw new HttpError(400, 'Invalid AI film title slug');
  }

  if (body.startsWith('pt~')) {
    const rest = body.slice(3);
    const sepIdx = rest.indexOf('~');
    if (sepIdx <= 0 || sepIdx >= rest.length - 1) {
      throw new HttpError(400, 'Invalid AI film title slug');
    }
    const host = rest.slice(0, sepIdx).trim().toLowerCase();
    const uuid = rest.slice(sepIdx + 1).trim().toLowerCase();
    if (!HOST_RE.test(host) || !UUID_RE.test(uuid)) {
      throw new HttpError(400, 'Invalid AI film title slug');
    }
    return { kind: 'pt', host, uuid, canonicalSlug: `ai:pt~${host}~${uuid}` };
  }

  if (body.startsWith('od~')) {
    const claimId = body.slice(3).trim().toLowerCase();
    if (!CLAIM_ID_RE.test(claimId)) {
      throw new HttpError(400, 'Invalid AI film title slug');
    }
    return { kind: 'od', claimId, canonicalSlug: `ai:od~${claimId}` };
  }

  if (body.startsWith('dm~')) {
    const videoId = body.slice(3).trim();
    if (!DM_VIDEO_ID_RE.test(videoId)) {
      throw new HttpError(400, 'Invalid AI film title slug');
    }
    return { kind: 'dm', videoId, canonicalSlug: `ai:dm~${videoId}` };
  }

  if (body.startsWith('ia~')) {
    const identifier = body.slice(3).trim();
    if (!ARCHIVE_ID_RE.test(identifier)) {
      throw new HttpError(400, 'Invalid AI film title slug');
    }
    return { kind: 'ia', identifier, canonicalSlug: `ai:ia~${identifier}` };
  }

  if (body.startsWith('cn~')) {
    const rest = body.slice(3);
    const sepIdx = rest.indexOf('~');
    if (sepIdx <= 0 || sepIdx >= rest.length - 1) {
      throw new HttpError(400, 'Invalid AI film title slug');
    }
    const siteKey = rest.slice(0, sepIdx).trim().toLowerCase();
    const vodId = rest.slice(sepIdx + 1).trim();
    if (!CN_SITE_KEY_RE.test(siteKey) || !CN_VOD_ID_RE.test(vodId)) {
      throw new HttpError(400, 'Invalid AI film title slug');
    }
    return { kind: 'cn', siteKey, vodId, canonicalSlug: `ai:cn~${siteKey}~${vodId}` };
  }

  if (body.startsWith('ac~')) {
    const contentId = body.slice(3).trim();
    if (!ACFUN_ID_RE.test(contentId)) {
      throw new HttpError(400, 'Invalid AI film title slug');
    }
    return { kind: 'ac', contentId, canonicalSlug: `ai:ac~${contentId}` };
  }

  const sepIdx = body.indexOf('~');
  if (sepIdx > 0 && sepIdx < body.length - 1) {
    const host = body.slice(0, sepIdx).trim().toLowerCase();
    const uuid = body.slice(sepIdx + 1).trim().toLowerCase();
    if (HOST_RE.test(host) && UUID_RE.test(uuid)) {
      return { kind: 'pt', host, uuid, canonicalSlug: `ai:pt~${host}~${uuid}` };
    }
  }

  throw new HttpError(400, 'Invalid AI film title slug');
}

// --- Sub-source 1: PeerTube / SepiaSearch ---

function resolutionHeight(file) {
  const idVal = Number(file?.resolution?.id);
  if (Number.isFinite(idVal) && idVal > 0) {
    return idVal;
  }
  const labelMatch = String(file?.resolution?.label || '').match(/(\d+)/);
  return labelMatch ? Number.parseInt(labelMatch[1], 10) : 0;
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

function isQualifiedPeerTubeAiFilm(item) {
  const host = String(item?.account?.host || '').trim().toLowerCase();
  const uuid = String(item?.uuid || '').trim().toLowerCase();
  if (!HOST_RE.test(host) || !UUID_RE.test(uuid) || PEERTUBE_BLOCKED_HOSTS.has(host)) {
    return false;
  }

  const categoryId = item?.category?.id ?? null;
  if (categoryId !== null && !PEERTUBE_ALLOWED_CATEGORIES.has(Number(categoryId))) {
    return false;
  }

  const name = String(item?.name || '').trim();
  if (!name || EXCLUDE_TITLE_RE.test(name)) {
    return false;
  }

  const haystack = [
    name,
    item?.description,
    ...toArray(item?.tags).filter((tag) => typeof tag === 'string'),
  ]
    .filter(Boolean)
    .join(' ');
  if (!AI_SIGNAL_RE.test(haystack)) {
    return false;
  }

  if (Number(categoryId) !== 2 && !FILM_CUE_RE.test(name)) {
    return false;
  }

  return Boolean(resolveHttpsImage(item.thumbnailUrl, item.previewUrl));
}

async function fetchPeerTubeAiBucket(keyword) {
  if (!env.peerTubeSearchBaseUrl) {
    return [];
  }

  const querySpecs = keyword
    ? [
        { search: `${keyword} ai film`, category: '' },
        { search: keyword, category: '2' },
      ]
    : PEERTUBE_DEFAULT_QUERIES;

  const keywordLower = keyword.toLowerCase();
  const settled = await Promise.allSettled(
    querySpecs.map(async ({ search, category }) => {
      const params = new URLSearchParams({
        search,
        durationMin: '30',
        nsfw: 'false',
        count: '30',
        sort: '-match',
      });
      if (category) {
        params.set('categoryOneOf', category);
      }
      const url = `${env.peerTubeSearchBaseUrl}/api/v1/search/videos?${params.toString()}`;
      const payload = await fetchSafeJson(url, {
        cache: responseCache,
        cacheKey: `ai:pt:q:${params.toString()}`,
        ttlMs: LIST_CACHE_TTL_MS,
        providerLabel: 'Phim AI (PeerTube)',
      });
      return Array.isArray(payload?.data) ? payload.data : [];
    })
  );

  const items = [];
  const seenSlugs = new Set();

  for (const outcome of settled) {
    if (outcome.status !== 'fulfilled') continue;
    for (const rawItem of outcome.value) {
      if (!isQualifiedPeerTubeAiFilm(rawItem)) continue;
      if (!matchesSearchKeyword([rawItem.name, rawItem.description, ...toArray(rawItem.tags)], keywordLower)) {
        continue;
      }
      const host = rawItem.account.host.trim().toLowerCase();
      const uuid = rawItem.uuid.trim().toLowerCase();
      const slug = `ai:pt~${host}~${uuid}`;
      if (seenSlugs.has(slug)) continue;
      seenSlugs.add(slug);

      const parsedDate = parseIsoReleaseDate(rawItem.publishedAt);
      const posterUrl = resolveHttpsImage(rawItem.thumbnailUrl, rawItem.previewUrl);
      const backdropUrl = resolveHttpsImage(rawItem.previewUrl, rawItem.thumbnailUrl) || posterUrl;

      items.push(
        buildAiSummaryItem({
          seedKey: `ai:title:${host}:${uuid}`,
          slug,
          title: String(rawItem.name || uuid).trim(),
          synopsis: rawItem.description,
          releaseYear: parsedDate?.releaseYear ?? null,
          releaseDate: parsedDate?.releaseDate ?? null,
          releaseMonth: parsedDate?.releaseMonth ?? null,
          durationSeconds: rawItem.duration,
          posterUrl,
          backdropUrl,
          quality: 'HD',
          lang: typeof rawItem.language?.label === 'string' ? rawItem.language.label.trim() || null : null,
          modifiedAt: typeof rawItem.publishedAt === 'string' ? rawItem.publishedAt.trim() || null : null,
        })
      );
    }
  }

  if (items.length === 0) {
    const firstRejected = settled.find((o) => o.status === 'rejected');
    if (firstRejected && !settled.some((o) => o.status === 'fulfilled')) {
      throw firstRejected.reason;
    }
  }

  return items;
}

async function getPeerTubeAiDetail({ host, uuid, canonicalSlug }) {
  const detailUrl = `https://${host}/api/v1/videos/${uuid}`;
  const payload = await fetchSafeJson(detailUrl, {
    cache: responseCache,
    cacheKey: `ai:pt:video:${host}:${uuid}`,
    ttlMs: DETAIL_CACHE_TTL_MS,
    providerLabel: 'Phim AI (PeerTube)',
  });

  if (!payload || !payload.uuid) {
    throw new HttpError(404, 'AI film not found on PeerTube');
  }

  const sources = [];
  const hlsPlaylistUrl = toArray(payload.streamingPlaylists)
    .map((pl) => pl?.playlistUrl)
    .find((u) => isHttpsUrl(u));
  if (hlsPlaylistUrl) {
    sources.push({
      id: deterministicUuid(`ai:source:${host}:${uuid}:hls`),
      serverName: 'Phim AI (PeerTube) • HLS',
      label: 'Phim AI (PeerTube) • HLS',
      manifestUrl: hlsPlaylistUrl.trim(),
      streamType: 'hls',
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
      id: deterministicUuid(`ai:source:${host}:${uuid}:mp4`),
      serverName: 'Phim AI (PeerTube) • MP4',
      label: 'Phim AI (PeerTube) • MP4',
      manifestUrl: mp4Url,
      streamType: 'mp4',
    });
  }

  if (typeof payload.embedPath === 'string' && payload.embedPath.trim().startsWith('/')) {
    sources.push({
      id: deterministicUuid(`ai:source:${host}:${uuid}:embed`),
      serverName: 'Phim AI (PeerTube) • Embed',
      label: 'Phim AI (PeerTube) • Embed',
      manifestUrl: `https://${host}${payload.embedPath.trim()}`,
      streamType: 'embed',
    });
  }

  if (sources.length === 0) {
    throw new HttpError(404, 'No playable stream found for PeerTube AI film');
  }

  const highestHeight = allFiles.reduce(
    (max, file) => Math.max(max, resolutionHeight(file)),
    0
  );
  const maxResolution = highestHeight > 0 ? resolutionStringFromHeight(highestHeight) : '1080p';
  const parsedDate = parseIsoReleaseDate(payload.publishedAt);
  const cachedThumbs =
    summaryThumbCache.get(canonicalSlug) || summaryThumbCache.get(`ai:${host}~${uuid}`) || null;

  const rawThumb = isHttpsUrl(payload.thumbnailPath)
    ? payload.thumbnailPath.trim()
    : payload.thumbnailPath && String(payload.thumbnailPath).startsWith('/')
      ? `https://${host}${payload.thumbnailPath}`
      : isHttpsUrl(payload.thumbnailUrl)
        ? payload.thumbnailUrl.trim()
        : null;
  const rawPreview = isHttpsUrl(payload.previewPath)
    ? payload.previewPath.trim()
    : payload.previewPath && String(payload.previewPath).startsWith('/')
      ? `https://${host}${payload.previewPath}`
      : isHttpsUrl(payload.previewUrl)
        ? payload.previewUrl.trim()
        : rawThumb;

  const posterUrl = rawThumb || rawPreview || cachedThumbs?.posterUrl || null;
  const backdropUrl = rawPreview || rawThumb || cachedThumbs?.backdropUrl || posterUrl;

  const summary = buildAiSummaryItem({
    seedKey: `ai:title:${host}:${uuid}`,
    slug: canonicalSlug,
    title: String(payload.name || uuid).trim(),
    synopsis: payload.description,
    releaseYear: parsedDate?.releaseYear ?? null,
    releaseDate: parsedDate?.releaseDate ?? null,
    releaseMonth: parsedDate?.releaseMonth ?? null,
    durationSeconds: payload.duration,
    posterUrl,
    backdropUrl,
    quality: inferQualityFromHeight(highestHeight),
    lang: typeof payload.language?.label === 'string' ? payload.language.label.trim() || null : null,
    modifiedAt: typeof payload.publishedAt === 'string' ? payload.publishedAt.trim() || null : null,
  });

  const creatorName =
    String(payload.channel?.displayName || payload.account?.displayName || payload.account?.name || '').trim() ||
    null;

  return buildAiTitleDetail({
    summary,
    episodeSeed: `ai:episode:${host}:${uuid}:full`,
    sources,
    durationSeconds: Math.max(0, Math.round(Number(payload.duration) || 0)),
    maxResolution,
    directors: creatorName ? [creatorName] : [],
    viewCount: Number.isInteger(payload.views) ? payload.views : null,
    seoMeta: { subSource: 'peertube', host, uuid },
  });
}

// --- Sub-source 2: Odysee / LBRY ---

function isQualifiedOdyseeAiClaim(claim) {
  const claimId = String(claim?.claim_id || '').trim().toLowerCase();
  const name = String(claim?.name || '').trim();
  const value = claim?.value;
  if (!CLAIM_ID_RE.test(claimId) || !name || !value || typeof value !== 'object') {
    return false;
  }

  const title = String(value.title || name).trim();
  if (!title || EXCLUDE_TITLE_RE.test(title)) {
    return false;
  }

  const durationSec = Number(value.video?.duration || 0);
  if (durationSec < 30 || durationSec > 7200) {
    return false;
  }

  const tags = toArray(value.tags)
    .filter((tag) => typeof tag === 'string')
    .map((tag) => tag.trim().toLowerCase());
  if (tags.some((tag) => EXCLUDE_TAGS.has(tag))) {
    return false;
  }

  const haystack = [title, value.description, ...tags].filter(Boolean).join(' ');
  if (!AI_SIGNAL_RE.test(haystack) || !FILM_CUE_RE.test(`${title} ${tags.join(' ')}`)) {
    return false;
  }

  return Boolean(resolveHttpsImage(value.thumbnail?.url));
}

async function fetchOdyseeAiBucket(keyword) {
  if (!env.odyseeSearchBaseUrl || !env.odyseeApiBaseUrl) {
    return [];
  }

  const queryStrings = keyword
    ? [`${keyword} ai short film`, `${keyword} ai movie`]
    : ODYSEE_DEFAULT_QUERIES;

  const searchSettled = await Promise.allSettled(
    queryStrings.map(async (qStr) => {
      const params = new URLSearchParams({
        s: qStr,
        size: '25',
        from: '0',
        claimType: 'file',
        mediaType: 'video',
        nsfw: 'false',
      });
      const url = `${env.odyseeSearchBaseUrl}/search?${params.toString()}`;
      const hits = await fetchSafeJson(url, {
        cache: responseCache,
        cacheKey: `ai:od:lh:${qStr}`,
        ttlMs: LIST_CACHE_TTL_MS,
        providerLabel: 'Phim AI (Odysee)',
      });
      return Array.isArray(hits) ? hits : [];
    })
  );

  const uniqueClaims = new Map();
  for (const outcome of searchSettled) {
    if (outcome.status !== 'fulfilled') continue;
    for (const hit of outcome.value) {
      const claimId = String(hit?.claimId || '').trim().toLowerCase();
      const name = String(hit?.name || '').trim();
      if (!CLAIM_ID_RE.test(claimId) || !name || uniqueClaims.has(claimId)) continue;
      uniqueClaims.set(claimId, `lbry://${name}#${claimId}`);
      if (uniqueClaims.size >= 50) break;
    }
    if (uniqueClaims.size >= 50) break;
  }

  if (uniqueClaims.size === 0) {
    const firstRejected = searchSettled.find((o) => o.status === 'rejected');
    if (firstRejected && !searchSettled.some((o) => o.status === 'fulfilled')) {
      throw firstRejected.reason;
    }
    return [];
  }

  const lbryUrls = [...uniqueClaims.values()];
  const resolvedPayload = await fetchSafeJson(
    `${env.odyseeApiBaseUrl}/api/v1/proxy?m=resolve`,
    {
      cache: responseCache,
      cacheKey: `ai:od:res:${keyword.toLowerCase()}:${lbryUrls.length}`,
      ttlMs: LIST_CACHE_TTL_MS,
      providerLabel: 'Phim AI (Odysee)',
      method: 'POST',
      body: {
        jsonrpc: '2.0',
        method: 'resolve',
        params: { urls: lbryUrls },
        id: 1,
      },
    }
  );

  const keywordLower = keyword.toLowerCase();
  const items = [];
  const seenIds = new Set();

  for (const claim of Object.values(resolvedPayload?.result || {})) {
    if (!isQualifiedOdyseeAiClaim(claim)) continue;
    const claimId = claim.claim_id.trim().toLowerCase();
    if (seenIds.has(claimId)) continue;
    const value = claim.value || {};
    const title = String(value.title || claim.name).trim();
    if (
      !matchesSearchKeyword(
        [title, value.description, ...toArray(value.tags)],
        keywordLower
      )
    ) {
      continue;
    }
    seenIds.add(claimId);

    const { releaseYear, releaseMonth, releaseDate, modifiedAt } = formatUnixTimestamp(
      value.release_time || claim.meta?.creation_timestamp
    );
    const thumb = optimizeOdyseeThumbnailUrl(value.thumbnail?.url);
    const videoHeight = Number(value.video?.height) || 0;

    items.push(
      buildAiSummaryItem({
        seedKey: `ai:od:title:${claimId}`,
        slug: `ai:od~${claimId}`,
        title,
        synopsis: value.description,
        releaseYear,
        releaseDate,
        releaseMonth,
        durationSeconds: value.video?.duration,
        posterUrl: thumb,
        backdropUrl: thumb,
        quality: inferQualityFromHeight(videoHeight),
        lang: toArray(value.languages)[0] ? String(value.languages[0]).trim().toUpperCase() : null,
        modifiedAt,
      })
    );
  }

  return items;
}

async function probeDirectStreamPlayable(rawUrl) {
  if (!isHttpsUrl(rawUrl)) {
    return false;
  }
  try {
    const validated = await assertSafeExternalUrl(rawUrl);
    const response = await fetch(validated.toString(), {
      method: 'GET',
      headers: { Range: 'bytes=0-0' },
      signal: AbortSignal.timeout(STREAM_PROBE_TIMEOUT_MS),
    });
    return response.status === 200 || response.status === 206;
  } catch {
    return false;
  }
}

async function getOdyseeAiDetail({ claimId, canonicalSlug }) {
  if (!env.odyseeApiBaseUrl) {
    throw new HttpError(503, 'ODYSEE_API_URL is not configured', 'Service Unavailable');
  }

  const claimLookup = await fetchSafeJson(
    `${env.odyseeApiBaseUrl}/api/v1/proxy?m=claim_search`,
    {
      cache: responseCache,
      cacheKey: `ai:od:claim:${claimId}`,
      ttlMs: DETAIL_CACHE_TTL_MS,
      providerLabel: 'Phim AI (Odysee)',
      method: 'POST',
      body: {
        jsonrpc: '2.0',
        method: 'claim_search',
        params: { claim_ids: [claimId] },
        id: 1,
      },
    }
  );

  const claim = claimLookup?.result?.items?.[0];
  if (!claim || !claim.name || !claim.claim_id) {
    throw new HttpError(404, 'AI film not found on Odysee');
  }

  const lbryUri = `lbry://${claim.name}#${claimId}`;
  let streamingUrl = null;
  try {
    const streamPayload = await fetchSafeJson(
      `${env.odyseeApiBaseUrl}/api/v1/proxy?m=get`,
      {
        providerLabel: 'Phim AI (Odysee)',
        method: 'POST',
        body: {
          jsonrpc: '2.0',
          method: 'get',
          params: { uri: lbryUri },
          id: 2,
        },
      }
    );
    const candidate = streamPayload?.result?.streaming_url;
    if (isHttpsUrl(candidate)) {
      streamingUrl = candidate.trim();
    }
  } catch {
    // Embed fallback handles cases where get RPC is unavailable or restricted
  }

  const embedUrl = `https://odysee.com/$/embed/${encodeURIComponent(claim.name)}/${encodeURIComponent(claimId)}`;
  const sources = [];
  if (streamingUrl && (await probeDirectStreamPlayable(streamingUrl))) {
    sources.push({
      id: deterministicUuid(`ai:od:source:${claimId}:mp4`),
      serverName: 'Phim AI (Odysee) • MP4',
      label: 'Phim AI (Odysee) • MP4',
      manifestUrl: streamingUrl,
      streamType: 'mp4',
    });
  }
  sources.push({
    id: deterministicUuid(`ai:od:source:${claimId}:embed`),
    serverName: 'Phim AI (Odysee) • Embed',
    label: 'Phim AI (Odysee) • Embed',
    manifestUrl: embedUrl,
    streamType: 'embed',
  });

  const value = claim.value || {};
  const videoHeight = Number(value.video?.height) || 0;
  const maxResolution = videoHeight > 0 ? resolutionStringFromHeight(videoHeight) : '1080p';
  const durationSeconds = Math.max(0, Math.round(Number(value.video?.duration) || 0));
  const { releaseYear, releaseMonth, releaseDate, modifiedAt } = formatUnixTimestamp(
    value.release_time || claim.meta?.creation_timestamp
  );
  const thumb = optimizeOdyseeThumbnailUrl(value.thumbnail?.url);
  const summary = buildAiSummaryItem({
    seedKey: `ai:od:title:${claimId}`,
    slug: canonicalSlug,
    title: String(value.title || claim.name).trim(),
    synopsis: value.description,
    releaseYear,
    releaseDate,
    releaseMonth,
    durationSeconds,
    posterUrl: thumb,
    backdropUrl: thumb,
    quality: inferQualityFromHeight(videoHeight),
    lang: toArray(value.languages)[0] ? String(value.languages[0]).trim().toUpperCase() : null,
    modifiedAt,
  });

  const creator =
    String(
      claim.signing_channel?.value?.title || claim.signing_channel?.name || ''
    ).trim() || null;

  return buildAiTitleDetail({
    summary,
    episodeSeed: `ai:od:episode:${claimId}:full`,
    sources,
    durationSeconds,
    maxResolution,
    directors: creator ? [creator] : [],
    seoMeta: { subSource: 'odysee', claimId, claimName: claim.name },
  });
}

// --- Sub-source 3: Dailymotion AI Cinema ---

function isQualifiedDailymotionAiFilm(item) {
  const videoId = String(item?.id || '').trim();
  const title = String(item?.title || '').trim();
  if (!DM_VIDEO_ID_RE.test(videoId) || !title || EXCLUDE_TITLE_RE.test(title)) {
    return false;
  }
  const tags = toArray(item?.tags).filter((tag) => typeof tag === 'string');
  if (tags.some((tag) => EXCLUDE_TAGS.has(tag.trim().toLowerCase()))) {
    return false;
  }
  if (!AI_SIGNAL_RE.test(title)) {
    return false;
  }
  return Boolean(resolveHttpsImage(item.thumbnail_720_url, item.thumbnail_1080_url));
}

async function fetchDailymotionAiBucket(keyword) {
  if (!env.dailymotionApiBaseUrl) {
    return [];
  }

  const querySpecs = keyword
    ? [
        { search: `${keyword} ai`, minSec: 60, maxSec: 1800, limit: 20 },
        { search: `${keyword} ai movie`, minSec: 1800, maxSec: 9000, limit: 15 },
      ]
    : DM_DEFAULT_QUERIES;

  const keywordLower = keyword.toLowerCase();
  const settled = await Promise.allSettled(
    querySpecs.map(async ({ search, minSec, maxSec, limit }) => {
      const params = new URLSearchParams({
        search,
        fields: DM_FIELDS,
        longer_than: String(Math.max(1, Math.floor(minSec / 60))),
        shorter_than: String(Math.max(2, Math.ceil(maxSec / 60))),
        sort: 'relevance',
        limit: String(limit),
      });
      const url = `${env.dailymotionApiBaseUrl}/videos?${params.toString()}`;
      const payload = await fetchSafeJson(url, {
        cache: responseCache,
        cacheKey: `ai:dm:q:${params.toString()}`,
        ttlMs: LIST_CACHE_TTL_MS,
        providerLabel: 'Phim AI (Dailymotion)',
      });
      return Array.isArray(payload?.list) ? payload.list : [];
    })
  );

  const items = [];
  const seenIds = new Set();

  for (const outcome of settled) {
    if (outcome.status !== 'fulfilled') continue;
    for (const rawItem of outcome.value) {
      if (!isQualifiedDailymotionAiFilm(rawItem)) continue;
      if (
        !matchesSearchKeyword(
          [rawItem.title, rawItem.description, ...toArray(rawItem.tags)],
          keywordLower
        )
      ) {
        continue;
      }
      const videoId = String(rawItem.id).trim();
      if (seenIds.has(videoId)) continue;
      seenIds.add(videoId);

      const { releaseYear, releaseMonth, releaseDate, modifiedAt } = formatUnixTimestamp(
        rawItem.created_time
      );
      const posterUrl = resolveHttpsImage(rawItem.thumbnail_720_url, rawItem.thumbnail_1080_url);
      const backdropUrl = resolveHttpsImage(rawItem.thumbnail_1080_url, posterUrl);
      const countryCode =
        typeof rawItem.country === 'string' && /^[a-z]{2}$/i.test(rawItem.country.trim())
          ? rawItem.country.trim().toLowerCase()
          : null;

      items.push(
        buildAiSummaryItem({
          seedKey: `ai:dm:title:${videoId}`,
          slug: `ai:dm~${videoId}`,
          title: String(rawItem.title || videoId).trim(),
          synopsis: rawItem.description,
          releaseYear,
          releaseDate,
          releaseMonth,
          durationSeconds: rawItem.duration,
          posterUrl,
          backdropUrl,
          quality: 'HD',
          lang:
            typeof rawItem.language === 'string' && rawItem.language.trim()
              ? rawItem.language.trim().toUpperCase()
              : null,
          countryCode,
          modifiedAt,
        })
      );
    }
  }

  if (items.length === 0) {
    const firstRejected = settled.find((o) => o.status === 'rejected');
    if (firstRejected && !settled.some((o) => o.status === 'fulfilled')) {
      throw firstRejected.reason;
    }
  }

  return items;
}

async function getDailymotionAiDetail({ videoId, canonicalSlug }) {
  if (!env.dailymotionApiBaseUrl) {
    throw new HttpError(503, 'DAILYMOTION_API_URL is not configured', 'Service Unavailable');
  }

  const url = `${env.dailymotionApiBaseUrl}/video/${encodeURIComponent(videoId)}?fields=${encodeURIComponent(DM_FIELDS)}`;
  const payload = await fetchSafeJson(url, {
    cache: responseCache,
    cacheKey: `ai:dm:video:${videoId}`,
    ttlMs: DETAIL_CACHE_TTL_MS,
    providerLabel: 'Phim AI (Dailymotion)',
  });

  if (!payload || payload.error || !payload.id) {
    throw new HttpError(404, 'AI film not found on Dailymotion');
  }

  const embedUrl = isValidHttpUrl(payload.embed_url)
    ? payload.embed_url.trim()
    : `https://geo.dailymotion.com/player.html?video=${encodeURIComponent(videoId)}`;

  const { releaseYear, releaseMonth, releaseDate, modifiedAt } = formatUnixTimestamp(
    payload.created_time
  );
  const posterUrl = resolveHttpsImage(payload.thumbnail_720_url, payload.thumbnail_1080_url);
  const backdropUrl = resolveHttpsImage(payload.thumbnail_1080_url, posterUrl);
  const countryCode =
    typeof payload.country === 'string' && /^[a-z]{2}$/i.test(payload.country.trim())
      ? payload.country.trim().toLowerCase()
      : null;

  const summary = buildAiSummaryItem({
    seedKey: `ai:dm:title:${videoId}`,
    slug: canonicalSlug,
    title: String(payload.title || videoId).trim(),
    synopsis: payload.description,
    releaseYear,
    releaseDate,
    releaseMonth,
    durationSeconds: payload.duration,
    posterUrl,
    backdropUrl,
    quality: 'HD',
    lang:
      typeof payload.language === 'string' && payload.language.trim()
        ? payload.language.trim().toUpperCase()
        : null,
    countryCode,
    modifiedAt,
  });

  const creator =
    typeof payload['owner.screenname'] === 'string' && payload['owner.screenname'].trim()
      ? payload['owner.screenname'].trim()
      : null;

  return buildAiTitleDetail({
    summary,
    episodeSeed: `ai:dm:episode:${videoId}:full`,
    sources: [
      {
        id: deterministicUuid(`ai:dm:source:${videoId}:embed`),
        serverName: 'Phim AI (Dailymotion) • Embed',
        label: 'Phim AI (Dailymotion) • Embed',
        manifestUrl: embedUrl,
        streamType: 'embed',
      },
    ],
    durationSeconds: Math.max(0, Math.round(Number(payload.duration) || 0)),
    maxResolution: '1080p',
    directors: creator ? [creator] : [],
    viewCount: Number.isInteger(payload.views_total) ? payload.views_total : null,
    seoMeta: { subSource: 'dailymotion', videoId },
  });
}

// --- Sub-source 4: Internet Archive Open-Source AI Cinema ---

function isQualifiedArchiveAiDoc(doc) {
  const identifier = String(doc?.identifier || '').trim();
  const rawTitle = Array.isArray(doc?.title) ? doc.title[0] : doc?.title;
  const rawDesc = Array.isArray(doc?.description) ? doc.description[0] : doc?.description;
  const title = String(rawTitle || '').trim();
  const desc = String(rawDesc || '').trim();
  if (!ARCHIVE_ID_RE.test(identifier) || !title || EXCLUDE_TITLE_RE.test(title)) {
    return false;
  }
  const haystack = `${title} ${desc} ${identifier}`;
  if (!AI_SIGNAL_RE.test(haystack)) {
    return false;
  }
  return !/porn|nsfw|xxx|nude|adult/i.test(haystack);
}

async function fetchArchiveAiBucket(keyword) {
  if (!env.archiveBaseUrl) {
    return [];
  }

  const sanitizedKeyword = keyword.replace(/[()[\]{}"~*^?:\\]/g, ' ').replace(/\s+/g, ' ').trim();
  const queryExpr = sanitizedKeyword
    ? `(${ARCHIVE_AI_QUERY}) AND (title:(${sanitizedKeyword}) OR description:(${sanitizedKeyword}))`
    : ARCHIVE_AI_QUERY;

  const params = new URLSearchParams({
    q: queryExpr,
    rows: '20',
    page: '1',
    output: 'json',
  });
  for (const field of ['identifier', 'title', 'year', 'description']) {
    params.append('fl[]', field);
  }
  params.append('sort[]', 'downloads desc');

  const url = `${env.archiveBaseUrl}/advancedsearch.php?${params.toString()}`;
  const payload = await fetchSafeJson(url, {
    cache: responseCache,
    cacheKey: `ai:ia:q:${params.toString()}`,
    ttlMs: LIST_CACHE_TTL_MS,
    providerLabel: 'Phim AI (Internet Archive)',
  });

  const keywordLower = String(keyword || '').trim().toLowerCase();
  const docs = Array.isArray(payload?.response?.docs) ? payload.response.docs : [];
  const items = [];
  for (const doc of docs) {
    if (!isQualifiedArchiveAiDoc(doc)) continue;
    const identifier = String(doc.identifier).trim();
    const rawTitle = Array.isArray(doc.title) ? doc.title[0] : doc.title;
    const rawDesc = Array.isArray(doc.description) ? doc.description[0] : doc.description;
    if (!matchesSearchKeyword([String(rawTitle || ''), String(rawDesc || ''), identifier], keywordLower)) {
      continue;
    }
    const releaseYear = parseReleaseYear(Array.isArray(doc.year) ? doc.year[0] : doc.year);
    const thumb = `${env.archiveBaseUrl}/services/img/${encodeURIComponent(identifier)}`;

    items.push(
      buildAiSummaryItem({
        seedKey: `ai:ia:title:${identifier}`,
        slug: `ai:ia~${identifier}`,
        title: String(rawTitle || identifier).trim(),
        synopsis: rawDesc,
        releaseYear,
        posterUrl: thumb,
        backdropUrl: thumb,
        quality: 'HD',
        lang: 'Original',
      })
    );
  }
  return items;
}

function selectArchiveMp4File(files) {
  const mp4Files = toArray(files).filter(
    (file) => file && typeof file.name === 'string' && file.name.toLowerCase().endsWith('.mp4')
  );
  if (mp4Files.length === 0) {
    return null;
  }
  mp4Files.sort((a, b) => {
    const ha = Number(a.height) || 0;
    const hb = Number(b.height) || 0;
    const aCap = ha <= 1080 ? 0 : 1;
    const bCap = hb <= 1080 ? 0 : 1;
    if (aCap !== bCap) return aCap - bCap;
    if (hb !== ha) return hb - ha;
    return (Number(b.size) || 0) - (Number(a.size) || 0);
  });
  return mp4Files[0];
}

async function getArchiveAiDetail({ identifier, canonicalSlug }) {
  if (!env.archiveBaseUrl) {
    throw new HttpError(503, 'ARCHIVE_BASE_URL is not configured', 'Service Unavailable');
  }

  const url = `${env.archiveBaseUrl}/metadata/${encodeURIComponent(identifier)}`;
  const payload = await fetchSafeJson(url, {
    cache: responseCache,
    cacheKey: `ai:ia:meta:${identifier}`,
    ttlMs: DETAIL_CACHE_TTL_MS,
    providerLabel: 'Phim AI (Internet Archive)',
  });

  if (!payload || (!payload.metadata && !Array.isArray(payload.files))) {
    throw new HttpError(404, 'AI film not found on Internet Archive');
  }

  const mp4File = selectArchiveMp4File(payload.files);
  if (!mp4File) {
    throw new HttpError(404, 'No playable MP4 stream found for Archive AI film');
  }

  const encodedId = encodeURIComponent(identifier);
  const encodedPath = String(mp4File.name)
    .split('/')
    .map((segment) => encodeURIComponent(segment))
    .join('/');
  const mp4Url = `${env.archiveBaseUrl}/download/${encodedId}/${encodedPath}`;
  const thumb = `${env.archiveBaseUrl}/services/img/${encodedId}`;

  const meta = payload.metadata && typeof payload.metadata === 'object' ? payload.metadata : {};
  const rawTitle = Array.isArray(meta.title) ? meta.title[0] : meta.title;
  const rawDesc = Array.isArray(meta.description) ? meta.description[0] : meta.description;
  const releaseYear = parseReleaseYear(Array.isArray(meta.year) ? meta.year[0] : meta.year);
  const height = Number.parseInt(String(mp4File.height ?? ''), 10) || 0;
  const durationSeconds = Math.max(0, Math.round(Number.parseFloat(String(mp4File.length || '0')) || 0));

  const summary = buildAiSummaryItem({
    seedKey: `ai:ia:title:${identifier}`,
    slug: canonicalSlug,
    title: String(rawTitle || identifier).trim(),
    synopsis: rawDesc,
    releaseYear,
    durationSeconds,
    posterUrl: thumb,
    backdropUrl: thumb,
    quality: inferQualityFromHeight(height),
    lang: 'Original',
  });

  const rawDirectors = meta.creator ?? meta.director;
  const directorItems = Array.isArray(rawDirectors)
    ? rawDirectors
    : rawDirectors != null
      ? [rawDirectors]
      : [];
  const directors = directorItems
    .map((d) => String(d).trim())
    .filter(Boolean);

  return buildAiTitleDetail({
    summary,
    episodeSeed: `ai:ia:episode:${identifier}:full`,
    sources: [
      {
        id: deterministicUuid(`ai:ia:source:${identifier}:mp4`),
        serverName: 'Phim AI (Archive) • MP4',
        label: 'Phim AI (Archive) • MP4',
        manifestUrl: mp4Url,
        streamType: 'mp4',
      },
    ],
    durationSeconds,
    maxResolution: resolutionStringFromHeight(height),
    directors,
    seoMeta: { subSource: 'archive', identifier },
  });
}

// --- Round-Robin Interleaving & Public API ---

function interleaveAndDeduplicateBuckets(buckets) {
  const result = [];
  const seenSlugs = new Set();
  const seenTitleKeys = new Set();
  let index = 0;

  while (true) {
    let addedInRound = false;
    for (const bucket of buckets) {
      if (index >= bucket.length) continue;
      addedInRound = true;
      const item = bucket[index];
      if (!item?.slug || seenSlugs.has(item.slug)) continue;
      const titleKey = normalizeTitleKey(item.title);
      if (titleKey && seenTitleKeys.has(titleKey)) continue;
      seenSlugs.add(item.slug);
      if (titleKey) seenTitleKeys.add(titleKey);
      result.push(item);
    }
    if (!addedInRound) {
      break;
    }
    index += 1;
  }

  return result;
}

export function hasAnyAiSourceConfigured() {
  return Boolean(
    env.peerTubeSearchBaseUrl ||
      (env.odyseeSearchBaseUrl && env.odyseeApiBaseUrl) ||
      env.dailymotionApiBaseUrl ||
      env.archiveBaseUrl ||
      hasConfiguredCnAiSources()
  );
}

export async function getAiFilms({ q = '', cnQuery = '', country = '', type = '', page = 1, limit = 24 } = {}) {
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 24;
  const keyword = typeof q === 'string' ? q.trim() : '';
  const resolvedCnKeyword = (typeof cnQuery === 'string' && cnQuery.trim()) || keyword;
  const cleanCountry = typeof country === 'string' ? country.trim().toLowerCase() : '';
  const cleanType = typeof type === 'string' ? type.trim().toLowerCase() : '';
  const poolCacheKey = `ai:all:pool:${cleanCountry}:${keyword.toLowerCase()}:${resolvedCnKeyword.toLowerCase()}`;

  let pool = responseCache.get(poolCacheKey);
  if (!pool) {
    const buckets = [];
    let firstRejected = null;

    if (cleanCountry === 'trung-quoc') {
      if (!hasConfiguredCnAiSources()) {
        throw new HttpError(
          503,
          'No Chinese AI film upstream sources are configured',
          'Service Unavailable'
        );
      }
      const cnBuckets = await fetchAllCnAiBuckets(resolvedCnKeyword);
      buckets.push(...cnBuckets);
    } else {
      const intlTasks = [];
      if (env.peerTubeSearchBaseUrl) intlTasks.push(fetchPeerTubeAiBucket(keyword));
      if (env.odyseeSearchBaseUrl && env.odyseeApiBaseUrl) {
        intlTasks.push(fetchOdyseeAiBucket(keyword));
      }
      if (env.dailymotionApiBaseUrl) intlTasks.push(fetchDailymotionAiBucket(keyword));
      if (env.archiveBaseUrl) intlTasks.push(fetchArchiveAiBucket(keyword));

      const includeCn = !cleanCountry && hasConfiguredCnAiSources();
      if (intlTasks.length === 0 && !includeCn) {
        throw new HttpError(503, 'No AI film upstream sources are configured', 'Service Unavailable');
      }

      const [intlSettled, cnOutcome] = await Promise.all([
        Promise.allSettled(intlTasks),
        includeCn
          ? fetchAllCnAiBuckets(resolvedCnKeyword)
              .then((value) => ({ status: 'fulfilled', value }))
              .catch((reason) => ({ status: 'rejected', reason }))
          : Promise.resolve({ status: 'skipped' }),
      ]);

      for (const outcome of intlSettled) {
        if (outcome.status === 'fulfilled') {
          buckets.push(outcome.value);
        } else if (!firstRejected) {
          firstRejected = outcome.reason;
        }
      }
      if (cnOutcome.status === 'fulfilled') {
        buckets.push(...cnOutcome.value);
      } else if (cnOutcome.status === 'rejected' && !firstRejected) {
        firstRejected = cnOutcome.reason;
      }

      if (buckets.length === 0 && firstRejected) {
        throw firstRejected;
      }
    }

    let mergedPool = interleaveAndDeduplicateBuckets(buckets);
    if (cleanCountry && cleanCountry !== 'trung-quoc') {
      mergedPool = mergedPool.filter((item) => item.countryCode === cleanCountry);
    }
    pool = mergedPool;
    responseCache.set(poolCacheKey, pool, LIST_CACHE_TTL_MS);
  }

  const filteredPool =
    cleanType === 'movie' || cleanType === 'series'
      ? pool.filter((item) => item.type === cleanType)
      : pool;

  const offset = (safePage - 1) * safeLimit;
  return {
    items: filteredPool.slice(offset, offset + safeLimit),
    total: filteredPool.length,
    page: safePage,
    limit: safeLimit,
  };
}

export async function getAiFilmTitleBySlug(slug) {
  const parsed = parseAiSlug(slug);
  switch (parsed.kind) {
    case 'pt':
      return getPeerTubeAiDetail(parsed);
    case 'od':
      return getOdyseeAiDetail(parsed);
    case 'dm':
      return getDailymotionAiDetail(parsed);
    case 'ia':
      return getArchiveAiDetail(parsed);
    case 'cn':
      return getCnMacCmsAiDetail(parsed);
    case 'ac':
      return getAcFunAiDetail(parsed);
    default:
      throw new HttpError(400, 'Unsupported AI film source');
  }
}

export function resolveAiFilmEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return episodeIndex.get(episodeId) || resolveCnAiFilmEpisodeById(episodeId) || null;
}

export function clearAiFilmsCache() {
  responseCache.clear();
  episodeIndex.clear();
  summaryThumbCache.clear();
  clearCnAiFilmsCache();
}

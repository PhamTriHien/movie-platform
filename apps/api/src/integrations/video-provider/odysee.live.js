import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import {
  createBoundedMap,
  createTtlCache,
  deterministicUuid,
  fetchSafeJson,
  formatReleaseLabel,
  formatUnixTimestamp,
  inferQualityFromHeight,
  isHttpsUrl,
  matchesSearchKeyword,
  normalizeDurationFromSeconds,
  normalizeSynopsis,
  optimizeOdyseeThumbnailUrl,
  probeDirectStreamPlayable,
  resolutionStringFromHeight,
  resolveHttpsImage,
  toArray,
} from './provider-utils.js';
import { toCanonicalGenreObjects } from './taxonomy.js';

const LIST_CACHE_TTL_MS = 5 * 60 * 1000;
const DETAIL_CACHE_TTL_MS = 5 * 60 * 1000;
const CLAIM_ID_RE = /^[0-9a-f]{40}$/i;
const ODYSEE_NOT_TAGS = ['mature', 'nsfw', 'porn', 'xxx', 'sex', 'nudity', 'podcast', 'radio'];
const EXCLUDE_TAGS = new Set(ODYSEE_NOT_TAGS);

export const ODYSEE_SOURCES = [
  {
    key: 'odysee',
    label: 'Odysee Cinema',
    anyTags: ['film', 'cinema', 'movie', 'short film', 'documentary'],
    genres: ['phim-doc-lap'],
  },
  {
    key: 'od_doc',
    label: 'Odysee Tài Liệu',
    anyTags: ['documentary'],
    genres: ['tai-lieu', 'phim-doc-lap'],
  },
  {
    key: 'od_action',
    label: 'Odysee Hành Động',
    anyTags: ['action', 'sci-fi', 'thriller'],
    genres: ['hanh-dong', 'phim-doc-lap'],
  },
  {
    key: 'od_comedy',
    label: 'Odysee Hài Hước',
    anyTags: ['comedy'],
    genres: ['hai-huoc', 'phim-doc-lap'],
  },
  {
    key: 'od_shorts',
    label: 'Odysee Phim Ngắn',
    anyTags: ['short film', 'short-film', 'shorts'],
    genres: ['phim-ngan', 'phim-doc-lap'],
  },
  {
    key: 'od_mystery',
    label: 'Odysee Bí Ẩn & Kinh Dị',
    anyTags: ['mystery', 'horror', 'thriller'],
    genres: ['bi-an', 'kinh-di', 'phim-doc-lap'],
  },
  {
    key: 'od_classic',
    label: 'Odysee Kinh Điển',
    anyTags: ['classic', 'public domain', 'vintage'],
    genres: ['kinh-dien', 'phim-doc-lap'],
  },
  {
    key: 'od_reddirt',
    channelId: '8e364b1766b25088ecf541d6b48482e0a6a68fec',
    label: 'Red Dirt Movies',
    genres: ['kinh-dien', 'phim-doc-lap'],
  },
  {
    key: 'od_origclassic',
    channelId: 'e326d9dffc0d12e143766f83be57cf4e47b20a8c',
    label: 'Original Classic Films',
    genres: ['kinh-dien', 'phim-doc-lap'],
  },
  {
    key: 'od_littlehouse',
    channelId: '5c7f1606f9e4de46e6416decf2a9f46766e48d11',
    label: 'Little Picture House',
    genres: ['kinh-dien', 'phim-doc-lap'],
  },
  {
    key: 'od_gentleman',
    channelId: 'f2836f95c5d7617329c5ee41e47c1a88575260d2',
    label: 'Gentleman Classics',
    genres: ['kinh-dien', 'phim-doc-lap'],
  },
  {
    key: 'od_oldglory',
    channelId: 'a044dbbfe99937b05617d23cf4337b9c1666e62f',
    label: 'Old Glory Classics',
    genres: ['kinh-dien', 'phim-doc-lap'],
  },
  {
    key: 'od_vamos',
    channelId: '51646cc7069a47629fc23c005a189ff3087faa8b',
    label: 'Vamos Viendo Cinema',
    genres: ['kinh-dien', 'phim-doc-lap'],
  },
  {
    key: 'od_bouras',
    channelId: '4fef4fcd3e10977498711e8654516c13d26786e8',
    label: 'Bouras Classics',
    genres: ['kinh-dien', 'phim-doc-lap'],
  },
];

const ODYSEE_SOURCE_MAP = new Map(ODYSEE_SOURCES.map((src) => [src.key, src]));
export const ODYSEE_SOURCE_KEYS = ODYSEE_SOURCES.map((src) => src.key);

const responseCache = createTtlCache(400);
const episodeIndex = createBoundedMap(1500);

export function isOdyseeSource(sourceKey) {
  return typeof sourceKey === 'string' && ODYSEE_SOURCE_MAP.has(sourceKey.trim().toLowerCase());
}

function getApiBaseUrl() {
  if (!env.odyseeApiBaseUrl) {
    throw new HttpError(503, 'ODYSEE_API_URL is not configured', 'Service Unavailable');
  }
  return env.odyseeApiBaseUrl;
}

function parseOdyseeSlug(slug) {
  if (!slug || typeof slug !== 'string') {
    throw new HttpError(400, 'Title slug is required');
  }
  const claimId = slug.trim().replace(/^od:/i, '').trim().toLowerCase();
  if (!CLAIM_ID_RE.test(claimId)) {
    throw new HttpError(400, 'Invalid Odysee title slug');
  }
  return claimId;
}

function isQualifiedOdyseeClaim(claim) {
  const claimId = String(claim?.claim_id || '').trim().toLowerCase();
  const name = String(claim?.name || '').trim();
  const value = claim?.value;
  if (!CLAIM_ID_RE.test(claimId) || !name || !value || typeof value !== 'object') {
    return false;
  }
  const tags = toArray(value.tags)
    .filter((tag) => typeof tag === 'string')
    .map((tag) => tag.trim().toLowerCase());
  if (tags.some((tag) => EXCLUDE_TAGS.has(tag))) {
    return false;
  }
  return Boolean(resolveHttpsImage(value.thumbnail?.url));
}

function mapClaimToSummary(claim, { source = 'odysee', sourceLabel = 'Odysee Cinema', genres = ['phim-doc-lap'] } = {}) {
  const claimId = String(claim.claim_id).trim().toLowerCase();
  const value = claim.value || {};
  const slug = `od:${claimId}`;
  const title = String(value.title || claim.name || claimId).trim();
  const durationSec = Math.max(0, Math.round(Number(value.video?.duration || 0)));
  const { durationMinutes, durationText } = normalizeDurationFromSeconds(durationSec);
  const { releaseYear, releaseMonth, releaseDate, modifiedAt } = formatUnixTimestamp(
    value.release_time || claim.meta?.creation_timestamp
  );
  const thumb = optimizeOdyseeThumbnailUrl(value.thumbnail?.url);
  const videoHeight = Number(value.video?.height) || 0;
  const firstLang = toArray(value.languages)[0];

  return {
    id: deterministicUuid(`odysee:title:${claimId}`),
    slug,
    type: 'movie',
    title,
    originalTitle: null,
    synopsis: normalizeSynopsis(value.description),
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
    posterUrl: thumb,
    backdropUrl: thumb,
    quality: inferQualityFromHeight(videoHeight),
    lang: typeof firstLang === 'string' && firstLang.trim() ? firstLang.trim().toUpperCase() : null,
    episodeCurrent: 'Full',
    rating: null,
    voteCount: null,
    imdbId: null,
    tmdbId: null,
    modifiedAt,
    source,
    sourceLabel,
    drmProtected: false,
    genres: toCanonicalGenreObjects(genres),
  };
}

export async function getOdyseeFilms({ sourceKey = 'odysee', q = '', page = 1, limit = 24 } = {}) {
  const cleanKey = typeof sourceKey === 'string' && sourceKey.trim()
    ? sourceKey.trim().toLowerCase()
    : 'odysee';
  const cfg = ODYSEE_SOURCE_MAP.get(cleanKey);
  if (!cfg) {
    throw new HttpError(400, `Unsupported Odysee source: ${sourceKey}`);
  }

  const baseUrl = getApiBaseUrl();
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 24;
  const keyword = typeof q === 'string' ? q.trim() : '';

  const searchParams = {
    page: safePage,
    page_size: Math.min(50, Math.max(safeLimit, 24)),
    claim_type: ['stream'],
    stream_types: ['video'],
    has_source: true,
    not_tags: ODYSEE_NOT_TAGS,
    order_by: ['release_time'],
  };
  if (cfg.channelId) {
    searchParams.channel_ids = [cfg.channelId];
  } else if (cfg.anyTags && (!keyword || cleanKey !== 'odysee')) {
    searchParams.any_tags = cfg.anyTags;
  }
  if (keyword) {
    searchParams.text = keyword;
  }

  const payload = await fetchSafeJson(`${baseUrl}/api/v1/proxy?m=claim_search`, {
    cache: responseCache,
    cacheKey: `od:list:${cfg.key}:p${safePage}:l${safeLimit}:q:${keyword.toLowerCase()}`,
    ttlMs: LIST_CACHE_TTL_MS,
    providerLabel: cfg.label,
    method: 'POST',
    body: {
      jsonrpc: '2.0',
      method: 'claim_search',
      params: searchParams,
      id: 1,
    },
  });

  const rawItems = Array.isArray(payload?.result?.items) ? payload.result.items : [];
  const keywordLower = keyword.toLowerCase();
  const validItems = [];
  const seenIds = new Set();

  for (const claim of rawItems) {
    if (!isQualifiedOdyseeClaim(claim)) continue;
    const claimId = claim.claim_id.trim().toLowerCase();
    if (seenIds.has(claimId)) continue;
    const value = claim.value || {};
    if (
      keywordLower &&
      !matchesSearchKeyword([value.title, claim.name, value.description, ...toArray(value.tags)], keywordLower)
    ) {
      continue;
    }
    seenIds.add(claimId);
    validItems.push(
      mapClaimToSummary(claim, {
        source: cfg.key,
        sourceLabel: cfg.label,
        genres: cfg.genres,
      })
    );
  }

  const total = Number(payload?.result?.total_items) || validItems.length;
  return {
    items: validItems.slice(0, safeLimit),
    total,
    page: safePage,
    limit: safeLimit,
  };
}

export async function getOdyseeTitleBySlug(slug) {
  const claimId = parseOdyseeSlug(slug);
  const fullSlug = `od:${claimId}`;
  const baseUrl = getApiBaseUrl();

  const claimLookup = await fetchSafeJson(`${baseUrl}/api/v1/proxy?m=claim_search`, {
    cache: responseCache,
    cacheKey: `od:claim:${claimId}`,
    ttlMs: DETAIL_CACHE_TTL_MS,
    providerLabel: 'Odysee',
    method: 'POST',
    body: {
      jsonrpc: '2.0',
      method: 'claim_search',
      params: { claim_ids: [claimId] },
      id: 1,
    },
  });

  const claim = claimLookup?.result?.items?.[0];
  if (!claim || !claim.name || !claim.claim_id) {
    throw new HttpError(404, 'Title not found on Odysee');
  }

  const lbryUri = `lbry://${claim.name}#${claimId}`;
  let streamingUrl = null;
  try {
    const streamPayload = await fetchSafeJson(`${baseUrl}/api/v1/proxy?m=get`, {
      providerLabel: 'Odysee',
      method: 'POST',
      body: {
        jsonrpc: '2.0',
        method: 'get',
        params: { uri: lbryUri },
        id: 2,
      },
    });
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
      id: deterministicUuid(`odysee:source:${claimId}:mp4`),
      serverName: 'Odysee MP4',
      label: 'Odysee MP4',
      manifestUrl: streamingUrl,
      streamType: 'mp4',
      isDefault: false,
    });
  }
  sources.push({
    id: deterministicUuid(`odysee:source:${claimId}:embed`),
    serverName: 'Odysee Embed',
    label: 'Odysee Embed',
    manifestUrl: embedUrl,
    streamType: 'embed',
    isDefault: false,
  });
  sources[0].isDefault = true;

  const summary = mapClaimToSummary(claim);
  const value = claim.value || {};
  const videoHeight = Number(value.video?.height) || 0;
  const maxResolution = videoHeight > 0 ? resolutionStringFromHeight(videoHeight) : '1080p';
  const durationSeconds = Math.max(0, Math.round(Number(value.video?.duration) || 0));
  const creator =
    String(claim.signing_channel?.value?.title || claim.signing_channel?.name || '').trim() || null;

  const episodeId = deterministicUuid(`odysee:episode:${claimId}:full`);
  const episodeSlug = `${fullSlug}-full`;
  const defaultSource = sources[0];

  episodeIndex.set(episodeId, {
    episodeId,
    titleId: summary.id,
    titleSlug: fullSlug,
    titleType: 'movie',
    episodeSlug,
    episodeNumber: 1,
    manifestUrl: defaultSource.manifestUrl,
    sources,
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
    directors: creator ? [creator] : [],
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
      source: 'odysee',
      claimId,
      claimName: claim.name,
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
        availableServers: sources.map((s) => s.serverName),
      },
    ],
  };
}

export function resolveOdyseeEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return episodeIndex.get(episodeId) || null;
}

export function clearOdyseeCache() {
  responseCache.clear();
  episodeIndex.clear();
}

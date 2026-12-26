import path from 'node:path';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest } from '../../database/supabase-rest.js';
import { localizeCatalogTitles } from '../../integrations/metadata/title-translation.service.js';
import { getAcFunFilms } from '../../integrations/video-provider/acfun.live.js';
import {
  buildProxiedHlsUrl,
  sanitizeUpstreamHeaders,
} from '../../integrations/video-provider/external-hls.provider.js';
import {
  SHORT_DRAMA_PROVIDER_KEYS,
  getMacCmsShortDramas,
  getMacCmsTitleBySlug,
  isMacCmsSlug,
  resolveMacCmsEpisodeById,
} from '../../integrations/video-provider/maccms.live.js';
import {
  getAggregatedTitleBySlug,
  resolveAnyLiveEpisodeByIdAsync,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import { getNasaFilms } from '../../integrations/video-provider/nasa.live.js';
import { getOdyseeFilms } from '../../integrations/video-provider/odysee.live.js';
import { getWikimediaFilms } from '../../integrations/video-provider/wikimedia.live.js';
import {
  createBoundedMap,
  createTtlCache,
  deterministicUuid,
  fetchSafeJson,
  isHttpsUrl,
  normalizeSearchText,
  normalizeSynopsis,
  resolveHttpsImage,
  runWithProviderCacheBypass,
} from '../../integrations/video-provider/provider-utils.js';
import { isKidsSafeTitle, parseKidsFlag } from '../catalog/catalog.service.js';
import { prewarmHlsStream, prewarmMp4Stream } from '../playback/hls-prewarm.cache.js';
import { signHlsProxyToken } from '../playback/playback-token.service.js';

const SHORT_FEED_CACHE_TTL_MS = 5 * 60 * 1000;
const SHORT_CLIP_STREAM_CACHE_TTL_MS = 15 * 60 * 1000;
const CLIP_FEED_PREWARM_BUDGET_MS = 400;
const SHORT_STREAM_TOKEN_TTL_SECONDS = 3600;
const SHORT_MAX_RESOLUTION = '1080p';
const DEFAULT_PAGE_LIMIT = 12;
const MAX_PAGE = 50;
const MAX_LIMIT = 24;
const VALID_TABS = new Set(['drama', 'clips']);
const DRAMA_SHORT_ID_RE = /^(.+)::ep:(\d+)$/;
const CLIP_SLUG_RE = /^(?:pt|ia|od|ac|ns|wm):/i;
const HOST_RE = /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+$/i;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const EXCLUDE_ADULT_RE =
  /(?:伦理|福利|色情|情色|里番|擦边|写真|成人|无码|porn|nsfw|adult|xxx|nude|exploitation|hentai|erotic)/i;
const KIDS_MATURE_SHORT_RE =
  /(?:\b(?:horror|thriller|crime|murder|blood|killer|revenge|affair|18\+|nsfw|adult|erotic)\b|kinh\s*dị|hình\s*sự|giật\s*gân|ám\s*sát|đẫm\s*máu|ngoại\s*tình|trả\s*thù|tổng\s*tài|cưỡng)/i;
const ARCHIVE_CLIPS_QUERY =
  'mediatype:movies AND collection:(short_films OR animationandcartoons) AND format:MPEG4';

function isKidsSafeShortEntry(entry) {
  if (!entry || typeof entry !== 'object') return false;
  const text = `${entry.title || ''} ${entry.originalTitle || ''} ${entry.synopsis || ''}`;
  if (EXCLUDE_ADULT_RE.test(text) || KIDS_MATURE_SHORT_RE.test(text)) {
    return false;
  }
  return isKidsSafeTitle(entry);
}

const shortFeedCache = createTtlCache(120, { bypassOnRefresh: true });
const shortClipSourceCache = createTtlCache(120, { bypassOnRefresh: true });
const shortClipStreamCache = createTtlCache(500);
const clipStreamResolveInFlight = new Map();
const shortEpisodeRegistry = createBoundedMap(4000);
const shortDramaDetailCache = createBoundedMap(1000);
const shortLikesStore = createJsonStore(
  () => path.join(env.dataDir, 'short-likes.json'),
  () => ({ likes: [] })
);

function normalizeTab(rawTab) {
  const clean = typeof rawTab === 'string' && rawTab.trim() ? rawTab.trim().toLowerCase() : 'drama';
  if (!VALID_TABS.has(clean)) {
    throw new HttpError(400, 'tab must be "drama" or "clips"');
  }
  return clean;
}

function normalizePagination(page, limit) {
  const parsedPage = Number.parseInt(String(page ?? 1), 10);
  if (!Number.isInteger(parsedPage) || parsedPage < 1 || parsedPage > MAX_PAGE) {
    throw new HttpError(400, `page must be between 1 and ${MAX_PAGE}`);
  }
  const parsedLimit =
    limit === undefined || limit === null || limit === ''
      ? DEFAULT_PAGE_LIMIT
      : Number.parseInt(String(limit), 10);
  if (!Number.isInteger(parsedLimit) || parsedLimit < 1 || parsedLimit > MAX_LIMIT) {
    throw new HttpError(400, `limit must be between 1 and ${MAX_LIMIT}`);
  }
  return { page: parsedPage, limit: parsedLimit };
}

function normalizePlatform(rawPlatform) {
  return typeof rawPlatform === 'string' && rawPlatform.trim()
    ? rawPlatform.trim().toLowerCase()
    : 'web';
}

function validateShortId(rawShortId) {
  const clean = typeof rawShortId === 'string' ? rawShortId.trim() : '';
  if (!clean || clean.length > 160) {
    throw new HttpError(400, 'Invalid shortId');
  }
  return clean;
}

function resolveActor(user, deviceFingerprint) {
  const userId = typeof user?.id === 'string' && user.id.trim() ? user.id.trim() : null;
  const cleanFp =
    typeof deviceFingerprint === 'string' && deviceFingerprint.trim()
      ? deviceFingerprint.trim().slice(0, 128)
      : null;
  if (userId) {
    return {
      actorKey: `u:${userId}`,
      userId,
      deviceFingerprint: cleanFp,
    };
  }
  if (cleanFp) {
    return {
      actorKey: `d:${cleanFp}`,
      userId: null,
      deviceFingerprint: cleanFp,
    };
  }
  return null;
}

function roundRobinInterleave(groups) {
  const output = [];
  const maxLen = groups.reduce((max, group) => Math.max(max, group.length), 0);
  for (let idx = 0; idx < maxLen; idx += 1) {
    for (const group of groups) {
      if (idx < group.length) {
        output.push(group[idx]);
      }
    }
  }
  return output;
}

function parseRuntimeSeconds(rawRuntime) {
  if (typeof rawRuntime === 'number' && Number.isFinite(rawRuntime) && rawRuntime > 0) {
    return Math.round(rawRuntime);
  }
  if (typeof rawRuntime !== 'string') {
    return 0;
  }
  const clean = rawRuntime.trim();
  if (!clean) {
    return 0;
  }
  if (/^\d+(?:\.\d+)?$/.test(clean)) {
    return Math.round(Number(clean));
  }
  const parts = clean.split(':').map((part) => Number.parseInt(part, 10));
  if (parts.some((n) => !Number.isFinite(n) || n < 0)) {
    return 0;
  }
  if (parts.length === 2) {
    return parts[0] * 60 + parts[1];
  }
  if (parts.length === 3) {
    return parts[0] * 3600 + parts[1] * 60 + parts[2];
  }
  return 0;
}

function resolvePeerTubeThumb(item, host) {
  for (const raw of [item?.previewUrl, item?.thumbnailUrl, item?.previewPath, item?.thumbnailPath]) {
    if (typeof raw !== 'string') continue;
    const trimmed = raw.trim();
    if (!trimmed) continue;
    if (isHttpsUrl(trimmed)) {
      return trimmed;
    }
    if (trimmed.startsWith('/') && host) {
      const candidate = `https://${host}${trimmed}`;
      if (isHttpsUrl(candidate)) {
        return candidate;
      }
    }
  }
  return null;
}

function registerDramaEpisodes(drama) {
  if (!drama || !Array.isArray(drama.episodes)) {
    return;
  }
  shortDramaDetailCache.set(drama.titleSlug, drama);
  for (const ep of drama.episodes) {
    if (!ep?.episodeId || !ep.manifestUrl) {
      continue;
    }
    shortEpisodeRegistry.set(ep.episodeId, {
      episodeId: ep.episodeId,
      titleId: drama.titleId,
      titleSlug: drama.titleSlug,
      titleName: drama.title,
      originalTitle: drama.originalTitle ?? null,
      synopsis: drama.synopsis ?? null,
      countryName: drama.countryName ?? 'Trung Quốc',
      manifestUrl: ep.manifestUrl,
      streamType: ep.streamType === 'mp4' ? 'mp4' : 'hls',
      headers: sanitizeUpstreamHeaders(ep.headers),
      durationSeconds: Number(ep.durationSeconds || 0),
    });
  }
}

function buildSignedProxyUrl({ url, headers, shortId, episodeId, apiPublicUrl }) {
  const token = signHlsProxyToken(
    {
      url,
      headers: sanitizeUpstreamHeaders(headers),
      sessionId: `short:${shortId}`,
      episodeId,
      maxResolution: SHORT_MAX_RESOLUTION,
    },
    { ttlSeconds: SHORT_STREAM_TOKEN_TTL_SECONDS }
  );
  return buildProxiedHlsUrl({
    apiPublicUrl: apiPublicUrl || env.apiPublicUrl,
    token,
  });
}

function resolveClientStreamUrl({
  manifestUrl,
  headers,
  streamType,
  shortId,
  episodeId,
  platform,
  apiPublicUrl,
  alwaysProxy = false,
}) {
  const cleanHeaders = sanitizeUpstreamHeaders(headers);
  const shouldProxy =
    alwaysProxy ||
    streamType === 'hls' ||
    platform === 'web' ||
    Object.keys(cleanHeaders).length > 0;
  if (shouldProxy) {
    return buildSignedProxyUrl({
      url: manifestUrl,
      headers: cleanHeaders,
      shortId,
      episodeId,
      apiPublicUrl,
    });
  }
  return manifestUrl;
}

function formatInFilter(values) {
  const quoted = values.map((v) => `"${String(v).replace(/["\\]/g, '\\$&')}"`);
  return `in.(${quoted.join(',')})`;
}

function parseContentRangeExactCount(headerValue) {
  if (typeof headerValue !== 'string' || !headerValue.trim()) {
    return null;
  }
  const match = headerValue.trim().match(/\/(\d+)$/);
  if (!match) {
    return null;
  }
  const parsed = Number.parseInt(match[1], 10);
  return Number.isInteger(parsed) && parsed >= 0 ? parsed : null;
}

async function fetchSupabaseShortLikeCount(shortId, { accessToken = null } = {}) {
  if (!env.supabaseUrl || !env.supabasePublishableKey) {
    return { ok: false, count: 0 };
  }
  const params = new URLSearchParams({
    short_id: `eq.${shortId}`,
    select: 'short_id',
  });
  const endpoint = `${env.supabaseUrl}/rest/v1/short_likes?${params.toString()}`;
  try {
    const response = await fetch(endpoint, {
      method: 'HEAD',
      headers: {
        apikey: env.supabasePublishableKey,
        Authorization: `Bearer ${accessToken || env.supabasePublishableKey}`,
        'Accept-Profile': 'movie',
        'Content-Profile': 'movie',
        Prefer: 'count=exact',
      },
      signal: AbortSignal.timeout(10000),
    });
    if (!response.ok) {
      return { ok: false, count: 0, status: response.status };
    }
    const exact = parseContentRangeExactCount(response.headers?.get('content-range'));
    return { ok: exact !== null, count: exact ?? 0, status: response.status };
  } catch {
    return { ok: false, count: 0 };
  }
}

async function fetchSupabaseLikedShortIds(shortIds, actor, { accessToken = null } = {}) {
  const likedSet = new Set();
  if (!actor || !Array.isArray(shortIds) || shortIds.length === 0) {
    return likedSet;
  }
  const queryParams = actor.userId
    ? {
        user_id: `eq.${actor.userId}`,
        short_id: formatInFilter(shortIds),
        select: 'short_id',
      }
    : {
        actor_key: `eq.${actor.actorKey}`,
        short_id: formatInFilter(shortIds),
        select: 'short_id',
      };
  const rows = await supabaseRestRequest('short_likes', {
    method: 'GET',
    query: queryParams,
    accessToken,
  }).catch(() => []);
  if (Array.isArray(rows)) {
    for (const row of rows) {
      if (typeof row?.short_id === 'string' && row.short_id) {
        likedSet.add(row.short_id);
      }
    }
  }
  return likedSet;
}

async function runBoundedParallel(items, concurrency, worker) {
  const results = new Array(items.length);
  let idx = 0;
  const count = Math.min(concurrency, items.length);
  await Promise.all(
    Array.from({ length: count }, async () => {
      while (idx < items.length) {
        const current = idx;
        idx += 1;
        results[current] = await worker(items[current], current);
      }
    })
  );
  return results;
}

function normalizeActorForStats(actorOrKey) {
  if (!actorOrKey) return null;
  if (typeof actorOrKey === 'object') {
    return actorOrKey;
  }
  if (typeof actorOrKey === 'string' && actorOrKey.trim()) {
    const key = actorOrKey.trim();
    return {
      actorKey: key,
      userId: key.startsWith('u:') ? key.slice(2) : null,
      deviceFingerprint: key.startsWith('d:') ? key.slice(2) : null,
    };
  }
  return null;
}

async function getShortLikeStatsBatch(shortIds, actorOrKey = null, { accessToken = null } = {}) {
  const stats = new Map();
  const uniqueIds = [...new Set(shortIds.filter((id) => typeof id === 'string' && id.trim()))];
  if (uniqueIds.length === 0) {
    return stats;
  }
  for (const id of uniqueIds) {
    stats.set(id, { likeCount: 0, likedByMe: false });
  }

  const resolvedActor = normalizeActorForStats(actorOrKey);
  const actorKey = resolvedActor?.actorKey ?? null;

  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT short_id,
              count(*)::int AS like_count,
              bool_or(actor_key = $2) AS liked_by_me
       FROM movie.short_likes
       WHERE short_id = ANY($1::text[])
       GROUP BY short_id`,
      [uniqueIds, actorKey || '']
    );
    for (const row of res.rows) {
      stats.set(row.short_id, {
        likeCount: Number(row.like_count || 0),
        likedByMe: Boolean(actorKey && row.liked_by_me),
      });
    }
    return stats;
  }

  if (isSupabaseRestEnabled()) {
    const [cloudCounts, cloudLikedSet, localState] = await Promise.all([
      runBoundedParallel(uniqueIds, 6, (id) => fetchSupabaseShortLikeCount(id, { accessToken })),
      fetchSupabaseLikedShortIds(uniqueIds, resolvedActor, { accessToken }),
      shortLikesStore.read(),
    ]);

    const localLikes = Array.isArray(localState?.likes) ? localState.likes : [];
    const localGuestCounts = new Map();
    const localAllCounts = new Map();
    const localLikedByMe = new Set();
    const idSet = new Set(uniqueIds);

    for (const entry of localLikes) {
      if (!idSet.has(entry?.shortId) || typeof entry?.actorKey !== 'string' || !entry.actorKey) {
        continue;
      }
      localAllCounts.set(entry.shortId, (localAllCounts.get(entry.shortId) || 0) + 1);
      if (!entry.userId && !entry.actorKey.startsWith('u:')) {
        localGuestCounts.set(entry.shortId, (localGuestCounts.get(entry.shortId) || 0) + 1);
      }
      if (actorKey && entry.actorKey === actorKey) {
        localLikedByMe.add(entry.shortId);
      }
    }

    for (let i = 0; i < uniqueIds.length; i += 1) {
      const id = uniqueIds[i];
      const cloudCountRes = cloudCounts[i];
      const likeCount = cloudCountRes?.ok
        ? cloudCountRes.count + (localGuestCounts.get(id) || 0)
        : localAllCounts.get(id) || 0;
      stats.set(id, {
        likeCount,
        likedByMe: cloudLikedSet.has(id) || localLikedByMe.has(id),
      });
    }
    return stats;
  }

  const localState = await shortLikesStore.read();
  const localLikes = Array.isArray(localState?.likes) ? localState.likes : [];
  const idSet = new Set(uniqueIds);
  for (const entry of localLikes) {
    if (!idSet.has(entry?.shortId)) continue;
    const current = stats.get(entry.shortId);
    current.likeCount += 1;
    if (actorKey && entry.actorKey === actorKey) {
      current.likedByMe = true;
    }
  }
  return stats;
}

async function fetchDramaFeedEntries({ page, limit }) {
  const perProviderLimit = Math.max(limit, 8);
  const settled = await Promise.allSettled(
    SHORT_DRAMA_PROVIDER_KEYS.map((providerKey) =>
      getMacCmsShortDramas({ providerKey, page, limit: perProviderLimit })
    )
  );
  const groups = settled
    .filter((outcome) => outcome.status === 'fulfilled' && Array.isArray(outcome.value))
    .map((outcome) => outcome.value);
  if (groups.length === 0) {
    return { entries: [], hasMore: false };
  }

  const interleaved = roundRobinInterleave(groups);
  const seenTitles = new Set();
  const deduped = [];
  for (const drama of interleaved) {
    if (!drama || !Array.isArray(drama.episodes) || drama.episodes.length < 2) {
      continue;
    }
    const ep1 = drama.episodes[0];
    if (!ep1?.manifestUrl || !isHttpsUrl(ep1.manifestUrl)) {
      continue;
    }
    const titleKey = normalizeSearchText(drama.title) || drama.titleSlug;
    if (seenTitles.has(titleKey)) {
      continue;
    }
    seenTitles.add(titleKey);
    deduped.push(drama);
    if (deduped.length >= limit + 1) {
      break;
    }
  }

  const hasMore = deduped.length > limit;
  const pageItems = deduped.slice(0, limit);
  const localized = await localizeCatalogTitles(pageItems).catch(() => pageItems);
  const entries = pageItems.map((drama, idx) => {
    const loc = localized[idx] || drama;
    const normalizedDrama = {
      titleId: drama.titleId,
      titleSlug: drama.titleSlug,
      title: loc.title || drama.title,
      originalTitle: loc.originalTitle ?? drama.originalTitle ?? drama.title,
      synopsis: normalizeSynopsis(loc.synopsis ?? drama.synopsis),
      posterUrl: drama.posterUrl,
      backdropUrl: drama.backdropUrl || drama.posterUrl,
      releaseYear: drama.releaseYear ?? null,
      countryCode: drama.countryCode || 'trung-quoc',
      countryName: drama.countryName || 'Trung Quốc',
      ageRating: drama.ageRating ?? null,
      genres: Array.isArray(drama.genres) ? drama.genres : [],
      episodes: drama.episodes,
    };
    registerDramaEpisodes(normalizedDrama);
    return normalizedDrama;
  });

  return { entries, hasMore };
}

async function fetchPeerTubeClipCandidates(page, perSourceLimit) {
  const baseUrl = env.peerTubeSearchBaseUrl;
  if (!baseUrl) {
    return [];
  }
  const params = new URLSearchParams({
    durationMin: '15',
    durationMax: '180',
    nsfw: 'false',
    sort: '-views',
    count: String(perSourceLimit),
    start: String((page - 1) * perSourceLimit),
  });
  const payload = await fetchSafeJson(`${baseUrl}/api/v1/search/videos?${params.toString()}`, {
    cache: shortClipSourceCache,
    cacheKey: `pt:shorts:${params.toString()}`,
    ttlMs: SHORT_FEED_CACHE_TTL_MS,
    providerLabel: 'Clips',
  });
  const rows = Array.isArray(payload?.data) ? payload.data : [];
  const items = [];
  for (const row of rows) {
    const uuid = typeof row?.uuid === 'string' ? row.uuid.trim().toLowerCase() : '';
    const host = typeof row?.account?.host === 'string' ? row.account.host.trim().toLowerCase() : '';
    if (!UUID_RE.test(uuid) || !HOST_RE.test(host)) continue;
    const title = typeof row?.name === 'string' ? row.name.trim() : '';
    if (!title) continue;
    const durationSeconds = Math.max(0, Math.round(Number(row?.duration) || 0));
    if (durationSeconds > 180) continue;
    const tags = Array.isArray(row?.tags) ? row.tags.join(' ') : '';
    if (EXCLUDE_ADULT_RE.test(`${title} ${row?.description || ''} ${tags}`)) continue;
    const posterUrl = resolvePeerTubeThumb(row, host);
    if (!posterUrl) continue;
    const slug = `pt:${host}~${uuid}`;
    items.push({
      shortId: slug,
      titleId: deterministicUuid(`peertube:title:${host}:${uuid}`),
      titleSlug: slug,
      episodeId: deterministicUuid(`peertube:episode:${host}:${uuid}`),
      title,
      originalTitle: title,
      synopsis: normalizeSynopsis(row?.description),
      posterUrl,
      backdropUrl: posterUrl,
      durationSeconds,
      streamType: 'mp4',
    });
  }
  return items;
}

async function fetchArchiveClipCandidates(page, perSourceLimit) {
  const baseUrl = env.archiveBaseUrl;
  if (!baseUrl) {
    return [];
  }
  const params = new URLSearchParams({
    q: ARCHIVE_CLIPS_QUERY,
    rows: String(perSourceLimit),
    page: String(page),
    output: 'json',
  });
  for (const field of ['identifier', 'title', 'description', 'runtime', 'year']) {
    params.append('fl[]', field);
  }
  params.append('sort[]', 'downloads desc');

  const payload = await fetchSafeJson(`${baseUrl}/advancedsearch.php?${params.toString()}`, {
    cache: shortClipSourceCache,
    cacheKey: `ia:shorts:${params.toString()}`,
    ttlMs: SHORT_FEED_CACHE_TTL_MS,
    providerLabel: 'Clips',
  });
  const docs = Array.isArray(payload?.response?.docs) ? payload.response.docs : [];
  const items = [];
  for (const doc of docs) {
    const identifier = typeof doc?.identifier === 'string' ? doc.identifier.trim() : '';
    if (!identifier) continue;
    const rawTitle = Array.isArray(doc?.title) ? doc.title[0] : doc?.title;
    const title = typeof rawTitle === 'string' ? rawTitle.trim() : '';
    if (!title) continue;
    const rawDesc = Array.isArray(doc?.description) ? doc.description[0] : doc?.description;
    if (EXCLUDE_ADULT_RE.test(`${title} ${rawDesc || ''}`)) continue;
    const durationSeconds = parseRuntimeSeconds(Array.isArray(doc?.runtime) ? doc.runtime[0] : doc?.runtime);
    if (durationSeconds > 180) continue;
    const posterUrl = resolveHttpsImage(`${baseUrl}/services/img/${encodeURIComponent(identifier)}`);
    if (!posterUrl) continue;
    const slug = `ia:${identifier}`;
    items.push({
      shortId: slug,
      titleId: deterministicUuid(`ia:title:${identifier}`),
      titleSlug: slug,
      episodeId: deterministicUuid(`ia:episode:${identifier}`),
      title,
      originalTitle: title,
      synopsis: normalizeSynopsis(rawDesc),
      posterUrl,
      backdropUrl: posterUrl,
      durationSeconds,
      streamType: 'mp4',
    });
  }
  return items;
}

async function fetchOdyseeClipCandidates(page, perSourceLimit) {
  const res = await getOdyseeFilms({ sourceKey: 'od_shorts', page, limit: perSourceLimit });
  const rawItems = Array.isArray(res?.items) ? res.items : [];
  const items = [];
  for (const item of rawItems) {
    if (!item?.slug || !item?.title || !item?.posterUrl) continue;
    if (item.durationMinutes && item.durationMinutes > 3) continue;
    if (EXCLUDE_ADULT_RE.test(`${item.title} ${item.synopsis || ''}`)) continue;
    const claimId = item.slug.replace(/^od:/i, '').trim().toLowerCase();
    items.push({
      shortId: item.slug,
      titleId: item.id,
      titleSlug: item.slug,
      episodeId: deterministicUuid(`odysee:episode:${claimId}`),
      title: item.title,
      originalTitle: item.originalTitle || item.title,
      synopsis: normalizeSynopsis(item.synopsis),
      posterUrl: item.posterUrl,
      backdropUrl: item.backdropUrl || item.posterUrl,
      durationSeconds: item.durationMinutes ? item.durationMinutes * 60 : 0,
      streamType: 'hls',
      ageRating: item.ageRating ?? null,
      genres: Array.isArray(item.genres) ? item.genres : [],
    });
  }
  return items;
}

async function fetchAcFunClipCandidates(sourceKey, page, perSourceLimit) {
  const res = await getAcFunFilms({ sourceKey, page, limit: perSourceLimit });
  const rawItems = Array.isArray(res?.items) ? res.items : [];
  const items = [];
  for (const item of rawItems) {
    if (!item?.slug || !item?.title || !item?.posterUrl) continue;
    if (!item.durationMinutes || item.durationMinutes > 3) continue;
    if (EXCLUDE_ADULT_RE.test(`${item.title} ${item.synopsis || ''}`)) continue;
    const contentId = item.slug.replace(/^ac:/i, '').trim();
    items.push({
      shortId: item.slug,
      titleId: item.id,
      titleSlug: item.slug,
      episodeId: deterministicUuid(`acfun:episode:${contentId}`),
      title: item.title,
      originalTitle: item.originalTitle || item.title,
      synopsis: normalizeSynopsis(item.synopsis),
      posterUrl: item.posterUrl,
      backdropUrl: item.backdropUrl || item.posterUrl,
      durationSeconds: item.durationMinutes * 60,
      streamType: 'hls',
      ageRating: item.ageRating ?? null,
      genres: Array.isArray(item.genres)
        ? item.genres
        : sourceKey === 'ac_aidonghua'
          ? [{ slug: 'hoat-hinh', name: 'Hoạt Hình' }]
          : [],
    });
  }
  return items;
}

async function fetchNasaClipCandidates(page, perSourceLimit) {
  if (!env.nasaApiBaseUrl) {
    return [];
  }
  const res = await getNasaFilms({ sourceKey: 'nasa', page, limit: perSourceLimit });
  const rawItems = Array.isArray(res?.items) ? res.items : [];
  const items = [];
  for (const item of rawItems) {
    if (!item?.slug || !item?.title || !item?.posterUrl) continue;
    if (item.durationMinutes && item.durationMinutes > 3) continue;
    if (EXCLUDE_ADULT_RE.test(`${item.title} ${item.synopsis || ''}`)) continue;
    const nasaId = item.slug.replace(/^ns:/i, '').trim();
    items.push({
      shortId: item.slug,
      titleId: item.id,
      titleSlug: item.slug,
      episodeId: deterministicUuid(`nasa:episode:${nasaId}`),
      title: item.title,
      originalTitle: item.originalTitle || item.title,
      synopsis: normalizeSynopsis(item.synopsis),
      posterUrl: item.posterUrl,
      backdropUrl: item.backdropUrl || item.posterUrl,
      durationSeconds: item.durationMinutes ? item.durationMinutes * 60 : 0,
      streamType: 'mp4',
      ageRating: item.ageRating ?? null,
      genres: Array.isArray(item.genres) ? item.genres : [],
    });
  }
  return items;
}

async function fetchWikimediaClipCandidates(page, perSourceLimit) {
  if (!env.wikimediaApiBaseUrl) {
    return [];
  }
  const res = await getWikimediaFilms({ sourceKey: 'wikimedia', page, limit: perSourceLimit });
  const rawItems = Array.isArray(res?.items) ? res.items : [];
  const items = [];
  for (const item of rawItems) {
    if (!item?.slug || !item?.title || !item?.posterUrl) continue;
    if (item.durationMinutes && item.durationMinutes > 3) continue;
    if (EXCLUDE_ADULT_RE.test(`${item.title} ${item.synopsis || ''}`)) continue;
    const fileId = item.slug.replace(/^wm:/i, '').trim();
    items.push({
      shortId: item.slug,
      titleId: item.id,
      titleSlug: item.slug,
      episodeId: deterministicUuid(`wikimedia:episode:${fileId}`),
      title: item.title,
      originalTitle: item.originalTitle || item.title,
      synopsis: normalizeSynopsis(item.synopsis),
      posterUrl: item.posterUrl,
      backdropUrl: item.backdropUrl || item.posterUrl,
      durationSeconds: item.durationMinutes ? item.durationMinutes * 60 : 0,
      streamType: 'mp4',
      ageRating: item.ageRating ?? null,
      genres: Array.isArray(item.genres) ? item.genres : [],
    });
  }
  return items;
}

async function fetchClipFeedEntries({ page, limit }) {
  const perSourceLimit = Math.max(limit, 8);
  const [ptRes, iaRes, odRes, nasaRes, wmRes, acAniRes, acGenRes] = await Promise.allSettled([
    fetchPeerTubeClipCandidates(page, perSourceLimit),
    fetchArchiveClipCandidates(page, perSourceLimit),
    fetchOdyseeClipCandidates(page, perSourceLimit),
    fetchNasaClipCandidates(page, perSourceLimit),
    fetchWikimediaClipCandidates(page, perSourceLimit),
    fetchAcFunClipCandidates('ac_aidonghua', page, perSourceLimit),
    fetchAcFunClipCandidates('acfun', page, perSourceLimit),
  ]);

  const groups = [];
  for (const outcome of [ptRes, iaRes, odRes, nasaRes, wmRes]) {
    if (outcome.status === 'fulfilled' && Array.isArray(outcome.value) && outcome.value.length > 0) {
      groups.push(outcome.value);
    }
  }
  const acCombined = roundRobinInterleave(
    [acAniRes, acGenRes]
      .filter((outcome) => outcome.status === 'fulfilled' && Array.isArray(outcome.value))
      .map((outcome) => outcome.value)
  );
  if (acCombined.length > 0) {
    groups.push(acCombined);
  }
  if (groups.length === 0) {
    return { entries: [], hasMore: false };
  }

  const interleaved = roundRobinInterleave(groups);
  const seenKeys = new Set();
  const deduped = [];
  for (const clip of interleaved) {
    const key = clip.shortId || normalizeSearchText(clip.title);
    if (!key || seenKeys.has(key)) continue;
    seenKeys.add(key);
    deduped.push(clip);
    if (deduped.length >= limit + 1) {
      break;
    }
  }

  const hasMore = deduped.length > limit;
  const pageItems = deduped.slice(0, limit);
  const localized = await localizeCatalogTitles(pageItems).catch(() => pageItems);
  const entries = pageItems.map((clip, idx) => {
    const loc = localized[idx] || clip;
    return {
      shortId: clip.shortId,
      titleId: clip.titleId,
      titleSlug: clip.titleSlug,
      episodeId: clip.episodeId,
      title: loc.title || clip.title,
      originalTitle: loc.originalTitle ?? clip.originalTitle ?? clip.title,
      synopsis: normalizeSynopsis(loc.synopsis ?? clip.synopsis),
      posterUrl: clip.posterUrl,
      backdropUrl: clip.backdropUrl || clip.posterUrl,
      durationSeconds: clip.durationSeconds || 0,
      streamType: clip.streamType === 'hls' ? 'hls' : 'mp4',
      ageRating: clip.ageRating ?? null,
      genres: Array.isArray(clip.genres) ? clip.genres : [],
    };
  });

  return { entries, hasMore };
}

function buildDramaFeedItem(drama, stats, apiPublicUrl) {
  const ep1 = drama.episodes[0];
  const ep2 = drama.episodes[1] || null;
  const shortId = `${drama.titleSlug}::ep:${ep1.episodeNumber}`;
  const streamUrl = buildSignedProxyUrl({
    url: ep1.manifestUrl,
    headers: ep1.headers,
    shortId,
    episodeId: ep1.episodeId,
    apiPublicUrl,
  });
  return {
    shortId,
    titleId: drama.titleId,
    titleSlug: drama.titleSlug,
    episodeId: ep1.episodeId,
    episodeNumber: ep1.episodeNumber,
    episodeTotal: drama.episodes.length,
    episodeLabel: `Tập ${ep1.episodeNumber}`,
    tab: 'drama',
    title: drama.title,
    originalTitle: drama.originalTitle ?? null,
    synopsis: drama.synopsis ?? null,
    posterUrl: drama.posterUrl,
    backdropUrl: drama.backdropUrl || drama.posterUrl,
    aspectRatio: 0.5625,
    isVertical: true,
    durationSeconds: Number(ep1.durationSeconds || 0),
    streamUrl,
    streamType: ep1.streamType === 'mp4' ? 'mp4' : 'hls',
    headers: {},
    supportsAiSubtitles: true,
    likeCount: stats.likeCount,
    likedByMe: stats.likedByMe,
    nextEpisodeShortId: ep2 ? `${drama.titleSlug}::ep:${ep2.episodeNumber}` : null,
  };
}

function normalizeExcludeIds(excludeIds) {
  const out = new Set();
  const list = Array.isArray(excludeIds)
    ? excludeIds
    : typeof excludeIds === 'string'
      ? excludeIds.split(',')
      : [];
  for (const raw of list) {
    if (typeof raw !== 'string') continue;
    const clean = raw.trim();
    if (!clean) continue;
    out.add(clean);
    const dramaMatch = clean.match(DRAMA_SHORT_ID_RE);
    if (dramaMatch) {
      out.add(dramaMatch[1].trim());
    }
  }
  return out;
}

function deprioritizeSeenEntries(entries, excludedSet, tab) {
  if (!Array.isArray(entries) || entries.length <= 1 || excludedSet.size === 0) {
    return entries;
  }
  const unseen = [];
  const seen = [];
  for (const entry of entries) {
    const shortId =
      tab === 'drama'
        ? `${entry.titleSlug}::ep:${entry.episodes[0].episodeNumber}`
        : entry.shortId;
    const isSeen = excludedSet.has(shortId) || excludedSet.has(entry.titleSlug);
    if (isSeen) {
      seen.push(entry);
    } else {
      unseen.push(entry);
    }
  }
  return [...unseen, ...seen];
}

function buildClipFeedItem(clip, stats, { platform = 'web', apiPublicUrl = env.apiPublicUrl } = {}) {
  const cachedStream = shortClipStreamCache.get(clip.shortId);
  let streamUrl = null;
  let streamType = clip.streamType === 'hls' ? 'hls' : 'mp4';
  let durationSeconds = Number(clip.durationSeconds || 0);
  let episodeId = clip.episodeId;

  if (cachedStream?.manifestUrl) {
    streamType = cachedStream.streamType === 'hls' ? 'hls' : 'mp4';
    durationSeconds = Number(cachedStream.durationSeconds || durationSeconds || 0);
    episodeId = cachedStream.episodeId || episodeId;
    streamUrl = resolveClientStreamUrl({
      manifestUrl: cachedStream.manifestUrl,
      headers: cachedStream.headers,
      streamType,
      shortId: clip.shortId,
      episodeId,
      platform,
      apiPublicUrl,
    });
  }

  return {
    shortId: clip.shortId,
    titleId: clip.titleId,
    titleSlug: clip.titleSlug,
    episodeId,
    episodeNumber: 1,
    episodeTotal: 1,
    episodeLabel: 'Clip',
    tab: 'clips',
    title: clip.title,
    originalTitle: clip.originalTitle ?? null,
    synopsis: clip.synopsis ?? null,
    posterUrl: clip.posterUrl,
    backdropUrl: clip.backdropUrl || clip.posterUrl,
    aspectRatio: 1.7778,
    isVertical: false,
    durationSeconds,
    streamUrl,
    streamType,
    headers: {},
    supportsAiSubtitles: true,
    likeCount: stats.likeCount,
    likedByMe: stats.likedByMe,
    nextEpisodeShortId: null,
  };
}

async function resolveClipWithBudget(shortId, budgetMs = CLIP_FEED_PREWARM_BUDGET_MS) {
  if (!shortId || shortClipStreamCache.get(shortId)) {
    return shortClipStreamCache.get(shortId) || null;
  }
  let timer = null;
  try {
    return await Promise.race([
      resolveAndCacheClipStream(shortId).catch(() => null),
      new Promise((resolve) => {
        timer = setTimeout(() => resolve(null), budgetMs);
        if (typeof timer.unref === 'function') {
          timer.unref();
        }
      }),
    ]);
  } finally {
    if (timer) {
      clearTimeout(timer);
    }
  }
}

export async function getShortsFeed({
  tab = 'drama',
  page = 1,
  limit = DEFAULT_PAGE_LIMIT,
  platform = 'web',
  user = null,
  deviceFingerprint = null,
  accessToken = null,
  apiPublicUrl = env.apiPublicUrl,
  refresh = false,
  excludeIds = null,
  kids = false,
} = {}) {
  const cleanTab = normalizeTab(tab);
  const cleanPlatform = normalizePlatform(platform);
  const { page: safePage, limit: safeLimit } = normalizePagination(page, limit);
  const excludedSet = normalizeExcludeIds(excludeIds);
  const kidsMode = parseKidsFlag(kids);
  const cacheKey = `${cleanTab}:p${safePage}:l${safeLimit}`;

  const loadFeedData = async () => {
    const cached = shortFeedCache.get(cacheKey);
    if (cached) {
      return cached;
    }
    const fetched =
      cleanTab === 'drama'
        ? await fetchDramaFeedEntries({ page: safePage, limit: safeLimit })
        : await fetchClipFeedEntries({ page: safePage, limit: safeLimit });
    if (fetched.entries.length > 0) {
      shortFeedCache.set(cacheKey, fetched, SHORT_FEED_CACHE_TTL_MS);
    }
    return fetched;
  };

  const { entries: loadedEntries, hasMore } = refresh
    ? await runWithProviderCacheBypass(loadFeedData)
    : await loadFeedData();

  const rawEntries = kidsMode ? loadedEntries.filter(isKidsSafeShortEntry) : loadedEntries;
  const entries = deprioritizeSeenEntries(rawEntries, excludedSet, cleanTab);

  if (cleanTab === 'drama') {
    for (const drama of entries) {
      registerDramaEpisodes(drama);
    }
  } else if (entries.length > 0 && !shortClipStreamCache.get(entries[0].shortId)) {
    await resolveClipWithBudget(entries[0].shortId, CLIP_FEED_PREWARM_BUDGET_MS);
  }

  const shortIds = entries.map((entry) =>
    cleanTab === 'drama'
      ? `${entry.titleSlug}::ep:${entry.episodes[0].episodeNumber}`
      : entry.shortId
  );
  const actor = resolveActor(user, deviceFingerprint);
  const statsMap = await getShortLikeStatsBatch(shortIds, actor, { accessToken });

  const items = entries.map((entry, idx) => {
    const stats = statsMap.get(shortIds[idx]) || { likeCount: 0, likedByMe: false };
    return cleanTab === 'drama'
      ? buildDramaFeedItem(entry, stats, apiPublicUrl)
      : buildClipFeedItem(entry, stats, { platform: cleanPlatform, apiPublicUrl });
  });

  if (process.env.NODE_ENV !== 'test' && items.length > 0) {
    const prewarmTargets = items.slice(0, 2);
    setImmediate(() => {
      for (const item of prewarmTargets) {
        prewarmShortById(item.shortId, { segmentsToWarm: 2 }).catch(() => {});
      }
    });
  }

  return {
    tab: cleanTab,
    page: safePage,
    limit: safeLimit,
    hasMore,
    items,
  };
}

async function loadAndCacheShortDrama(titleSlug) {
  const cached = shortDramaDetailCache.get(titleSlug);
  if (cached && Array.isArray(cached.episodes) && cached.episodes.length > 0) {
    return cached;
  }

  const detail = await getMacCmsTitleBySlug(titleSlug);
  const rawEpisodes = Array.isArray(detail?.episodes) ? detail.episodes : [];
  const episodes = [];

  for (const ep of rawEpisodes) {
    const indexed = resolveMacCmsEpisodeById(ep.id);
    const sources = Array.isArray(indexed?.sources) ? indexed.sources : [];
    const directSource =
      sources.find((src) => src.streamType === 'hls' && isHttpsUrl(src.manifestUrl)) ||
      sources.find((src) => src.streamType === 'mp4' && isHttpsUrl(src.manifestUrl)) ||
      (indexed &&
      (indexed.streamType === 'hls' || indexed.streamType === 'mp4') &&
      isHttpsUrl(indexed.manifestUrl)
        ? {
            manifestUrl: indexed.manifestUrl,
            streamType: indexed.streamType,
          }
        : null);
    if (!directSource) {
      continue;
    }
    episodes.push({
      episodeId: ep.id,
      episodeNumber: ep.episodeNumber,
      label: `Tập ${ep.episodeNumber}`,
      manifestUrl: directSource.manifestUrl,
      streamType: directSource.streamType === 'mp4' ? 'mp4' : 'hls',
      headers: sanitizeUpstreamHeaders(indexed?.headers),
      durationSeconds: Number(ep.durationSeconds || indexed?.durationSeconds || 0),
    });
  }

  if (episodes.length === 0) {
    throw new HttpError(422, 'No direct stream available for this short drama', 'Unprocessable Entity');
  }

  const drama = {
    titleId: detail.id,
    titleSlug: detail.slug || titleSlug,
    title: detail.title,
    originalTitle: detail.originalTitle ?? null,
    synopsis: detail.synopsis ?? null,
    posterUrl: detail.posterUrl ?? null,
    backdropUrl: detail.backdropUrl ?? detail.posterUrl ?? null,
    releaseYear: detail.releaseYear ?? null,
    countryCode: detail.countryCode || 'trung-quoc',
    countryName: detail.countryName || 'Trung Quốc',
    episodes,
  };
  registerDramaEpisodes(drama);
  return drama;
}

function pickDirectSourceFromEpisode(resolvedEpisode, streamPatch = null) {
  const candidates = [];
  const pushCandidate = (url, streamType, headers = {}) => {
    const cleanUrl = typeof url === 'string' ? url.trim() : '';
    const cleanType = typeof streamType === 'string' ? streamType.trim().toLowerCase() : '';
    if (!cleanUrl || (cleanType !== 'hls' && cleanType !== 'mp4')) {
      return;
    }
    candidates.push({
      manifestUrl: cleanUrl,
      streamType: cleanType,
      headers: sanitizeUpstreamHeaders(headers),
    });
  };

  if (Array.isArray(resolvedEpisode.sources)) {
    for (const src of resolvedEpisode.sources) {
      pushCandidate(src?.manifestUrl, src?.streamType, src?.headers);
    }
  }
  if (Array.isArray(resolvedEpisode.playSources)) {
    for (const ps of resolvedEpisode.playSources) {
      if (ps?.hlsUrl) pushCandidate(ps.hlsUrl, 'hls', ps.headers);
      if (ps?.mp4Url) pushCandidate(ps.mp4Url, 'mp4', ps.headers);
      if (ps?.manifestUrl) pushCandidate(ps.manifestUrl, ps.streamType || 'hls', ps.headers);
    }
  }
  if (streamPatch && typeof streamPatch === 'object') {
    if (streamPatch.hlsUrl) pushCandidate(streamPatch.hlsUrl, 'hls', streamPatch.headers);
    if (streamPatch.mp4Url) pushCandidate(streamPatch.mp4Url, 'mp4', streamPatch.headers);
    if (streamPatch.manifestUrl) {
      pushCandidate(streamPatch.manifestUrl, streamPatch.streamType || 'hls', streamPatch.headers);
    }
  }
  if (resolvedEpisode.hlsUrl) pushCandidate(resolvedEpisode.hlsUrl, 'hls', resolvedEpisode.headers);
  if (resolvedEpisode.mp4Url) pushCandidate(resolvedEpisode.mp4Url, 'mp4', resolvedEpisode.headers);
  if (resolvedEpisode.manifestUrl) {
    pushCandidate(
      resolvedEpisode.manifestUrl,
      resolvedEpisode.streamType || 'hls',
      resolvedEpisode.headers
    );
  }

  return (
    candidates.find((c) => c.streamType === 'hls') ||
    candidates.find((c) => c.streamType === 'mp4') ||
    null
  );
}

async function resolveClipUpstream(cleanShortId) {
  const detail = await getAggregatedTitleBySlug(cleanShortId);
  const firstEpisode = Array.isArray(detail?.episodes) ? detail.episodes[0] : null;
  if (!firstEpisode?.id) {
    throw new HttpError(404, 'Short clip episode not found');
  }

  const liveEpisode = await resolveAnyLiveEpisodeByIdAsync(firstEpisode.id, {
    titleSlug: detail.slug || cleanShortId,
  });
  if (!liveEpisode) {
    throw new HttpError(404, 'Short clip stream not found');
  }

  let resolvedEpisode = liveEpisode;
  let streamPatch = null;
  if (typeof liveEpisode.resolveLiveStream === 'function') {
    streamPatch = await liveEpisode.resolveLiveStream();
    resolvedEpisode = {
      ...liveEpisode,
      ...(streamPatch && typeof streamPatch === 'object' ? streamPatch : {}),
    };
  }

  const picked = pickDirectSourceFromEpisode(resolvedEpisode, streamPatch);
  if (!picked) {
    throw new HttpError(
      422,
      'Nguồn phát hiện tại là trình phát nhúng, không hỗ trợ phát trực tiếp.',
      'Unprocessable Entity'
    );
  }

  await assertSafeExternalUrl(picked.manifestUrl);
  const mergedHeaders = sanitizeUpstreamHeaders({
    ...(resolvedEpisode.headers && typeof resolvedEpisode.headers === 'object'
      ? resolvedEpisode.headers
      : {}),
    ...picked.headers,
  });
  const durationSeconds = Number(resolvedEpisode.durationSeconds || firstEpisode.durationSeconds || 0);
  const canonicalSlug = detail.slug || cleanShortId;

  return {
    detail,
    firstEpisode,
    picked,
    mergedHeaders,
    durationSeconds,
    canonicalSlug,
  };
}

async function resolveAndCacheClipStream(cleanShortId) {
  const cached = shortClipStreamCache.get(cleanShortId);
  if (cached) {
    return cached;
  }
  let inflight = clipStreamResolveInFlight.get(cleanShortId);
  if (!inflight) {
    inflight = (async () => {
      const {
        detail,
        firstEpisode,
        picked,
        mergedHeaders,
        durationSeconds,
        canonicalSlug,
      } = await resolveClipUpstream(cleanShortId);

      const record = {
        episodeId: firstEpisode.id,
        titleId: detail.id,
        titleSlug: canonicalSlug,
        titleName: detail.title,
        originalTitle: detail.originalTitle ?? null,
        synopsis: detail.synopsis ?? null,
        countryName: detail.countryName ?? 'Quốc tế',
        manifestUrl: picked.manifestUrl,
        streamType: picked.streamType === 'mp4' ? 'mp4' : 'hls',
        headers: mergedHeaders,
        durationSeconds,
      };
      shortEpisodeRegistry.set(firstEpisode.id, record);
      shortClipStreamCache.set(cleanShortId, record, SHORT_CLIP_STREAM_CACHE_TTL_MS);
      if (canonicalSlug !== cleanShortId) {
        shortClipStreamCache.set(canonicalSlug, record, SHORT_CLIP_STREAM_CACHE_TTL_MS);
      }
      return record;
    })().finally(() => {
      if (clipStreamResolveInFlight.get(cleanShortId) === inflight) {
        clipStreamResolveInFlight.delete(cleanShortId);
      }
    });
    clipStreamResolveInFlight.set(cleanShortId, inflight);
  }
  return inflight;
}

async function lookupShortUpstream(cleanShortId) {
  const dramaMatch = cleanShortId.match(DRAMA_SHORT_ID_RE);
  if (dramaMatch) {
    const titleSlug = dramaMatch[1].trim();
    const episodeNumber = Number.parseInt(dramaMatch[2], 10);
    if (!isMacCmsSlug(titleSlug) || !Number.isInteger(episodeNumber) || episodeNumber < 1) {
      return null;
    }
    const cachedDrama = shortDramaDetailCache.get(titleSlug);
    const drama =
      cachedDrama && Array.isArray(cachedDrama.episodes) && cachedDrama.episodes.length > 0
        ? cachedDrama
        : await loadAndCacheShortDrama(titleSlug);
    const ep = drama.episodes.find((entry) => entry.episodeNumber === episodeNumber);
    if (!ep?.manifestUrl) {
      return null;
    }
    return {
      manifestUrl: ep.manifestUrl,
      streamType: ep.streamType === 'mp4' ? 'mp4' : 'hls',
      headers: sanitizeUpstreamHeaders(ep.headers),
    };
  }

  if (!CLIP_SLUG_RE.test(cleanShortId)) {
    return null;
  }
  const resolved = await resolveAndCacheClipStream(cleanShortId);
  return {
    manifestUrl: resolved.manifestUrl,
    streamType: resolved.streamType,
    headers: resolved.headers,
  };
}

async function prewarmShortById(shortId, { segmentsToWarm = 2 } = {}) {
  try {
    const cleanShortId = validateShortId(shortId);
    const upstream = await lookupShortUpstream(cleanShortId);
    if (!upstream?.manifestUrl || !isHttpsUrl(upstream.manifestUrl)) {
      return null;
    }
    if (upstream.streamType === 'hls') {
      return await prewarmHlsStream({
        url: upstream.manifestUrl,
        headers: upstream.headers,
        maxResolutionHeight: 1080,
        segmentsToWarm,
      });
    }
    if (upstream.streamType === 'mp4') {
      return await prewarmMp4Stream({
        url: upstream.manifestUrl,
        headers: upstream.headers,
      });
    }
    return null;
  } catch {
    return null;
  }
}

export function prewarmShorts({ shortIds = [], platform = 'web' } = {}) {
  const cleanPlatform = normalizePlatform(platform);
  const rawList = Array.isArray(shortIds) ? shortIds : [];
  const accepted = [];
  const seen = new Set();
  for (const candidate of rawList) {
    if (typeof candidate !== 'string') {
      continue;
    }
    const trimmed = candidate.trim();
    if (!trimmed || trimmed.length > 160 || seen.has(trimmed)) {
      continue;
    }
    seen.add(trimmed);
    accepted.push(trimmed);
    if (accepted.length >= 3) {
      break;
    }
  }

  if (accepted.length > 0 && process.env.NODE_ENV !== 'test') {
    setImmediate(() => {
      accepted.forEach((shortId, idx) => {
        prewarmShortById(shortId, {
          segmentsToWarm: idx === 0 ? 2 : 1,
          platform: cleanPlatform,
        }).catch(() => {});
      });
    });
  }

  return { accepted };
}

export async function resolveShortStream({
  shortId,
  platform = 'web',
  apiPublicUrl = env.apiPublicUrl,
} = {}) {
  const cleanShortId = validateShortId(shortId);
  const cleanPlatform = normalizePlatform(platform);

  const dramaMatch = cleanShortId.match(DRAMA_SHORT_ID_RE);
  if (dramaMatch) {
    const titleSlug = dramaMatch[1].trim();
    const episodeNumber = Number.parseInt(dramaMatch[2], 10);
    if (!isMacCmsSlug(titleSlug) || !Number.isInteger(episodeNumber) || episodeNumber < 1) {
      throw new HttpError(400, 'Invalid short drama episode identifier');
    }

    const drama = await loadAndCacheShortDrama(titleSlug);
    const epIndex = drama.episodes.findIndex((entry) => entry.episodeNumber === episodeNumber);
    if (epIndex === -1) {
      throw new HttpError(404, 'Short drama episode not found');
    }
    const ep = drama.episodes[epIndex];
    const nextEp = drama.episodes[epIndex + 1] || null;
    await assertSafeExternalUrl(ep.manifestUrl);

    shortEpisodeRegistry.set(ep.episodeId, {
      episodeId: ep.episodeId,
      titleId: drama.titleId,
      titleSlug: drama.titleSlug,
      titleName: drama.title,
      originalTitle: drama.originalTitle ?? null,
      synopsis: drama.synopsis ?? null,
      countryName: drama.countryName ?? 'Trung Quốc',
      manifestUrl: ep.manifestUrl,
      streamType: ep.streamType,
      headers: sanitizeUpstreamHeaders(ep.headers),
      durationSeconds: Number(ep.durationSeconds || 0),
    });

    const streamUrl = resolveClientStreamUrl({
      manifestUrl: ep.manifestUrl,
      headers: ep.headers,
      streamType: ep.streamType,
      shortId: cleanShortId,
      episodeId: ep.episodeId,
      platform: cleanPlatform,
      apiPublicUrl,
    });

    return {
      shortId: cleanShortId,
      episodeId: ep.episodeId,
      titleSlug: drama.titleSlug,
      episodeNumber: ep.episodeNumber,
      episodeTotal: drama.episodes.length,
      episodeLabel: `Tập ${ep.episodeNumber}`,
      streamUrl,
      streamType: ep.streamType,
      headers: {},
      durationSeconds: Number(ep.durationSeconds || 0),
      aspectRatio: 0.5625,
      isVertical: true,
      nextEpisodeShortId: nextEp ? `${drama.titleSlug}::ep:${nextEp.episodeNumber}` : null,
    };
  }

  if (!CLIP_SLUG_RE.test(cleanShortId)) {
    throw new HttpError(400, 'Invalid shortId');
  }

  const resolved = await resolveAndCacheClipStream(cleanShortId);

  const streamUrl = resolveClientStreamUrl({
    manifestUrl: resolved.manifestUrl,
    headers: resolved.headers,
    streamType: resolved.streamType,
    shortId: resolved.titleSlug,
    episodeId: resolved.episodeId,
    platform: cleanPlatform,
    apiPublicUrl,
  });

  return {
    shortId: resolved.titleSlug,
    episodeId: resolved.episodeId,
    titleSlug: resolved.titleSlug,
    episodeNumber: 1,
    episodeTotal: 1,
    episodeLabel: 'Clip',
    streamUrl,
    streamType: resolved.streamType,
    headers: {},
    durationSeconds: resolved.durationSeconds,
    aspectRatio: 1.7778,
    isVertical: false,
    nextEpisodeShortId: null,
  };
}

export async function getShortEpisodes({
  shortId,
  platform = 'web',
  apiPublicUrl = env.apiPublicUrl,
} = {}) {
  const cleanShortId = validateShortId(shortId);
  const cleanPlatform = normalizePlatform(platform);
  const dramaMatch = cleanShortId.match(DRAMA_SHORT_ID_RE);
  const titleSlug = dramaMatch ? dramaMatch[1].trim() : cleanShortId;
  if (!isMacCmsSlug(titleSlug)) {
    throw new HttpError(400, 'Episodes are only available for multi-episode short dramas');
  }

  const drama = await loadAndCacheShortDrama(titleSlug);
  const episodes = drama.episodes.map((ep) => {
    const epShortId = `${drama.titleSlug}::ep:${ep.episodeNumber}`;
    const streamUrl = resolveClientStreamUrl({
      manifestUrl: ep.manifestUrl,
      headers: ep.headers,
      streamType: ep.streamType,
      shortId: epShortId,
      episodeId: ep.episodeId,
      platform: cleanPlatform,
      apiPublicUrl,
    });
    return {
      shortId: epShortId,
      episodeId: ep.episodeId,
      episodeNumber: ep.episodeNumber,
      label: `Tập ${ep.episodeNumber}`,
      streamUrl,
      streamType: ep.streamType,
    };
  });

  return {
    titleSlug: drama.titleSlug,
    title: drama.title,
    episodeTotal: episodes.length,
    episodes,
  };
}

export async function toggleShortLike({
  shortId,
  user = null,
  deviceFingerprint = null,
  accessToken = null,
} = {}) {
  const cleanShortId = validateShortId(shortId);
  const actor = resolveActor(user, deviceFingerprint);
  if (!actor) {
    throw new HttpError(400, 'Authentication or x-device-fingerprint is required');
  }

  if (env.hasDatabaseUrl) {
    const delRes = await query(
      `DELETE FROM movie.short_likes
       WHERE short_id = $1 AND actor_key = $2
       RETURNING short_id`,
      [cleanShortId, actor.actorKey]
    );
    let liked = false;
    if (delRes.rowCount === 0) {
      await query(
        `INSERT INTO movie.short_likes (short_id, actor_key, user_id, device_fingerprint)
         VALUES ($1, $2, $3, $4)
         ON CONFLICT (short_id, actor_key) DO NOTHING`,
        [cleanShortId, actor.actorKey, actor.userId, actor.deviceFingerprint]
      );
      liked = true;
    }
    const countRes = await query(
      `SELECT count(*)::int AS like_count
       FROM movie.short_likes
       WHERE short_id = $1`,
      [cleanShortId]
    );
    return {
      shortId: cleanShortId,
      liked,
      likeCount: Number(countRes.rows[0]?.like_count ?? 0),
    };
  }

  if (isSupabaseRestEnabled() && accessToken && actor.userId) {
    try {
      const existing = await supabaseRestRequest('short_likes', {
        method: 'GET',
        query: {
          short_id: `eq.${cleanShortId}`,
          actor_key: `eq.${actor.actorKey}`,
          select: 'short_id',
          limit: '1',
        },
        accessToken,
      });
      let liked = false;
      if (Array.isArray(existing) && existing.length > 0) {
        await supabaseRestRequest('short_likes', {
          method: 'DELETE',
          query: {
            short_id: `eq.${cleanShortId}`,
            actor_key: `eq.${actor.actorKey}`,
          },
          accessToken,
        });
      } else {
        await supabaseRestRequest('short_likes', {
          method: 'POST',
          body: {
            short_id: cleanShortId,
            actor_key: actor.actorKey,
            user_id: actor.userId,
            device_fingerprint: actor.deviceFingerprint,
          },
          accessToken,
        });
        liked = true;
      }

      const [cloudCountRes, localState] = await Promise.all([
        fetchSupabaseShortLikeCount(cleanShortId, { accessToken }),
        shortLikesStore.read(),
      ]);
      const localLikes = Array.isArray(localState?.likes) ? localState.likes : [];
      let localGuestCount = 0;
      let localAllCount = 0;
      for (const entry of localLikes) {
        if (entry?.shortId !== cleanShortId || typeof entry?.actorKey !== 'string' || !entry.actorKey) {
          continue;
        }
        localAllCount += 1;
        if (!entry.userId && !entry.actorKey.startsWith('u:')) {
          localGuestCount += 1;
        }
      }
      const likeCount = cloudCountRes.ok
        ? cloudCountRes.count + localGuestCount
        : localAllCount;
      return {
        shortId: cleanShortId,
        liked,
        likeCount,
      };
    } catch (err) {
      const missingTable =
        err?.statusCode === 404 ||
        /PGRST205|does not exist|schema cache/i.test(String(err?.message || ''));
      if (!missingTable) {
        throw err;
      }
    }
  }

  return shortLikesStore.mutate((state) => {
    if (!Array.isArray(state.likes)) {
      state.likes = [];
    }
    const existingIdx = state.likes.findIndex(
      (entry) => entry?.shortId === cleanShortId && entry?.actorKey === actor.actorKey
    );
    let liked = false;
    if (existingIdx >= 0) {
      state.likes.splice(existingIdx, 1);
    } else {
      state.likes.push({
        shortId: cleanShortId,
        actorKey: actor.actorKey,
        userId: actor.userId,
        deviceFingerprint: actor.deviceFingerprint,
        createdAt: new Date().toISOString(),
      });
      liked = true;
    }
    const likeCount = state.likes.reduce(
      (total, entry) => (entry?.shortId === cleanShortId ? total + 1 : total),
      0
    );
    return {
      shortId: cleanShortId,
      liked,
      likeCount,
    };
  });
}

export function resolveShortEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  const cleanId = episodeId.trim();
  if (!cleanId) {
    return null;
  }
  return shortEpisodeRegistry.get(cleanId) || null;
}

export function clearShortsCache() {
  shortFeedCache.clear();
  shortClipSourceCache.clear();
  shortClipStreamCache.clear();
  clipStreamResolveInFlight.clear();
  shortEpisodeRegistry.clear();
  shortDramaDetailCache.clear();
}

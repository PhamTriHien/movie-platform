import crypto from 'node:crypto';
import * as redis from '../../cache/redis.js';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query, withTransaction } from '../../database/db.js';
import {
  WATCH_COMPLETION_RATIO,
  getWatchProgressByEpisode,
  upsertWatchProgress,
} from '../activity/activity.service.js';
import { isDeviceRevoked } from '../auth/devices.service.js';
import {
  getUserSubscriptionStatus,
  hasActiveTitleRental,
} from '../billing/billing.service.js';
import {
  AD_REWARD_COINS,
  AD_REWARD_MIN_WATCH_SECONDS,
  EPISODE_UNLOCK_COST_COINS,
  FREE_EPISODE_LIMIT,
  FREE_MAX_RESOLUTION,
  getWalletBalance,
  hasUnlockedEpisode,
} from '../coins/coins.service.js';
import {
  forwardWidevineLicenseRequest,
  normalizeDrmMediaAsset,
} from '../../integrations/video-provider/drm-media.provider.js';
import {
  buildProxiedHlsUrl,
  fetchWithSafeRedirects,
  findDisguisedMpegTsOffset,
  normalizeExternalHlsAsset,
  parseResolutionHeight,
  rewriteHlsManifest,
} from '../../integrations/video-provider/external-hls.provider.js';
import {
  canonicalTitleSlug,
  getAggregatedTitleBySlug,
  getCachedTitleMeta,
  resolveAnyLiveEpisodeByIdAsync,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import { sanitizePlaybackSources } from '../../integrations/video-provider/source-normalizer.js';
import {
  extractYouTubeVideoId,
  renderEmbedFrameHtml,
  resolveTrailerEmbedUrl,
} from '../catalog/trailer-embed.service.js';
import {
  MAX_SINGLE_SEGMENT_BYTES,
  getCachedPlaylist,
  getCachedSegment,
  getOrFetchPlaylist,
  prewarmHlsStream,
  prewarmMp4Stream,
  setCachedPlaylist,
  setCachedSegment,
  waitForInFlightSegment,
} from './hls-prewarm.cache.js';
import {
  signDrmToken,
  signEmbedFrameToken,
  signHlsProxyToken,
  verifyDrmToken,
  verifyEmbedFrameToken,
  verifyHlsProxyToken,
} from './playback-token.service.js';
import { resolveSubtitlesForEpisode } from './subtitle.service.js';

export function buildPlaybackCapabilities({
  activeStreamType = 'hls',
  sources = [],
  drm = null,
  platform = 'windows',
} = {}) {
  const isEmbed = activeStreamType === 'embed';
  const hasNativeOrDirectSource =
    Array.isArray(sources) && sources.length > 0
      ? sources.some((src) => src && src.streamType !== 'embed')
      : !isEmbed;
  const cleanPlatform = typeof platform === 'string' ? platform.trim().toLowerCase() : 'windows';
  return {
    supportsNativeControls: !isEmbed,
    supportsSubtitles: !isEmbed,
    supportsAiDubbing: !isEmbed,
    supportsDownload: cleanPlatform !== 'web' && hasNativeOrDirectSource && !drm,
    supportsWatchParty: !isEmbed,
    supportsProgressTracking: !isEmbed,
  };
}

const LEASE_TTL_SECONDS = 120;
const MAX_LIVE_LEASES = 2000;
const SUBTITLE_STARTUP_WAIT_MS = 250;
const PREWARM_COOLDOWN_MS = 15_000;
const MAX_PREWARM_COOLDOWN_ENTRIES = 500;
const VALID_PLATFORMS = new Set(['android', 'windows', 'macos', 'linux', 'web']);
const prewarmCooldownByEpisode = new Map();
const RESOLUTION_ORDER = {
  '480p': 1,
  '720p': 2,
  '1080p': 3,
  '2160p': 4,
};

const liveLeases = new Map();
const dbLeaseMetadata = new Map();

function pruneExpiredMapEntries(map, nowMs = Date.now()) {
  for (const [key, lease] of map.entries()) {
    if (lease.expiresAtMs <= nowMs) {
      map.delete(key);
    }
  }
}

function pruneExpiredLiveLeases(nowMs = Date.now()) {
  pruneExpiredMapEntries(liveLeases, nowMs);
  pruneExpiredMapEntries(dbLeaseMetadata, nowMs);
}

function storeBoundedLeaseMap(map, sessionId, leaseRecord) {
  pruneExpiredLiveLeases();
  if (map.has(sessionId)) {
    map.delete(sessionId);
  } else if (map.size >= MAX_LIVE_LEASES) {
    const oldestKey = map.keys().next().value;
    if (oldestKey !== undefined) {
      map.delete(oldestKey);
    }
  }
  map.set(sessionId, leaseRecord);
}

function storeLiveLease(sessionId, leaseRecord) {
  storeBoundedLeaseMap(liveLeases, sessionId, leaseRecord);
}

function capResolution(assetMax, planMax) {
  const assetRank = RESOLUTION_ORDER[assetMax] ?? 3;
  const planRank = RESOLUTION_ORDER[planMax] ?? 2;
  return assetRank <= planRank ? assetMax : planMax;
}

function assertLeaseOwnership(ownerUserId, user) {
  if (ownerUserId == null) {
    return;
  }
  if (!user?.id) {
    throw new HttpError(401, 'Authentication required', 'Unauthorized');
  }
  if (ownerUserId !== user.id) {
    throw new HttpError(403, 'You do not own this playback session', 'Forbidden');
  }
}

function sanitizeRangeHeader(rawRange) {
  if (typeof rawRange !== 'string') {
    return null;
  }
  const trimmed = rawRange.trim();
  return /^bytes=(?:\d+-\d*|-\d+)$/i.test(trimmed) ? trimmed : null;
}

async function resolveUserEntitlement(userId) {
  const subResult = await query(
    `SELECT
       s.id AS subscription_id,
       p.code AS plan_code,
       p.name AS plan_name,
       p.max_concurrent_streams,
       p.max_resolution
     FROM movie.user_subscriptions s
     JOIN movie.plans p ON p.id = s.plan_id
     WHERE s.user_id = $1
       AND s.status IN ('active', 'grace_period')
       AND s.current_period_end > now()
     ORDER BY s.current_period_end DESC
     LIMIT 1`,
    [userId]
  );

  if (subResult.rowCount > 0 && subResult.rows[0].plan_code !== 'free') {
    const row = subResult.rows[0];
    return {
      hasPaidSubscription: true,
      planCode: row.plan_code,
      planName: row.plan_name,
      maxConcurrentStreams: row.max_concurrent_streams,
      maxResolution: row.max_resolution,
    };
  }

  const freePlanResult = await query(
    `SELECT code, name, max_concurrent_streams, max_resolution
     FROM movie.plans
     WHERE code = 'free' AND is_active = true
     LIMIT 1`
  );

  const freePlan = freePlanResult.rows[0];
  return {
    hasPaidSubscription: false,
    planCode: 'free',
    planName: freePlan?.name ?? 'Miễn phí',
    maxConcurrentStreams: freePlan?.max_concurrent_streams ?? 1,
    maxResolution: FREE_MAX_RESOLUTION,
  };
}

async function ensureActiveDevice({ userId, deviceFingerprint, platform, deviceName }) {
  const existing = await query(
    `SELECT id, revoked_at
     FROM movie.user_devices
     WHERE user_id = $1 AND device_fingerprint = $2`,
    [userId, deviceFingerprint]
  );

  if (existing.rowCount > 0 && existing.rows[0].revoked_at !== null) {
    throw new HttpError(403, 'Device has been revoked', 'Forbidden');
  }

  const resolvedName =
    typeof deviceName === 'string' && deviceName.trim()
      ? deviceName.trim()
      : `${platform.toUpperCase()} Player`;

  const upserted = await query(
    `INSERT INTO movie.user_devices (
       user_id, device_fingerprint, platform, device_name, last_active_at, revoked_at
     )
     VALUES ($1, $2, $3, $4, now(), NULL)
     ON CONFLICT (user_id, device_fingerprint)
     DO UPDATE SET
       platform = EXCLUDED.platform,
       device_name = COALESCE(NULLIF($4, ''), movie.user_devices.device_name),
       last_active_at = now()
     RETURNING id`,
    [userId, deviceFingerprint, platform, resolvedName]
  );

  return upserted.rows[0].id;
}

async function acquirePlaybackLease({
  userId,
  deviceId,
  episodeId,
  titleId,
  profileId = 'default',
  titleSlug = '',
  episodeSlug = '',
  title = '',
  episodeTitle = '',
  posterUrl = null,
  durationSeconds = 0,
  maxConcurrentStreams,
}) {
  const sessionId = crypto.randomUUID();
  const expiresAtDate = new Date(Date.now() + LEASE_TTL_SECONDS * 1000);
  const expiresAt = expiresAtDate.toISOString();

  storeBoundedLeaseMap(dbLeaseMetadata, sessionId, {
    userId,
    deviceId,
    episodeId,
    titleId,
    profileId,
    titleSlug,
    episodeSlug,
    title,
    episodeTitle,
    posterUrl,
    durationSeconds,
    expiresAtMs: expiresAtDate.getTime(),
  });

  if (redis.isConfigured()) {
    try {
      const result = await redis.acquireLease({
        userId,
        deviceId,
        sessionId,
        maxConcurrentStreams,
        ttlSeconds: LEASE_TTL_SECONDS,
        sessionPayload: {
          sessionId,
          userId,
          deviceId,
          episodeId,
          titleId,
          profileId,
          titleSlug,
          episodeSlug,
          title,
          episodeTitle,
          posterUrl,
          durationSeconds,
          expiresAt,
        },
      });
      if (result) {
        if (!result.acquired) {
          throw new HttpError(
            429,
            `Concurrent stream limit (${maxConcurrentStreams}) reached`,
            'Too Many Requests',
            { code: 'CONCURRENT_STREAM_LIMIT', maxConcurrentStreams }
          );
        }
        return { sessionId, expiresAt };
      }
    } catch (err) {
      if (err instanceof HttpError) {
        throw err;
      }
    }
  }

  await withTransaction(async (client) => {
    await client.query(`SELECT pg_advisory_xact_lock(hashtext($1))`, [userId]);
    await client.query(`DELETE FROM movie.playback_leases WHERE expires_at <= now()`);
    if (deviceId) {
      await client.query(
        `DELETE FROM movie.playback_leases WHERE user_id = $1 AND device_id = $2`,
        [userId, deviceId]
      );
    }

    const countResult = await client.query(
      `SELECT count(*)::int AS active_count
       FROM movie.playback_leases
       WHERE user_id = $1 AND expires_at > now()`,
      [userId]
    );

    const activeCount = countResult.rows[0]?.active_count ?? 0;
    if (activeCount >= maxConcurrentStreams) {
      throw new HttpError(
        429,
        `Concurrent stream limit (${maxConcurrentStreams}) reached`,
        'Too Many Requests',
        { code: 'CONCURRENT_STREAM_LIMIT', maxConcurrentStreams }
      );
    }

    await client.query(
      `INSERT INTO movie.playback_leases (session_id, user_id, device_id, episode_id, expires_at, updated_at)
       VALUES ($1, $2, $3, $4, $5, now())`,
      [sessionId, userId, deviceId, episodeId, expiresAt]
    );
  });

  return { sessionId, expiresAt };
}

function validateLiveDirectUrl(rawUrl, { requireHttps = false, label = 'media' } = {}) {
  let parsed;
  try {
    parsed = new URL(String(rawUrl || '').trim());
  } catch {
    throw new HttpError(502, `Invalid ${label} stream URL`, 'Bad Gateway');
  }
  if (requireHttps && parsed.protocol !== 'https:') {
    throw new HttpError(502, `${label} stream URL must use HTTPS`, 'Bad Gateway');
  }
  if (!requireHttps && parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
    throw new HttpError(502, `Invalid ${label} stream protocol`, 'Bad Gateway');
  }
  return parsed.toString();
}

function buildEpisodeLockedError({ episodeId, episodeNumber, currentBalance }) {
  return new HttpError(
    402,
    `Tập ${episodeNumber} yêu cầu gói Premium hoặc mở khóa bằng ${EPISODE_UNLOCK_COST_COINS} Xu`,
    'Payment Required',
    {
      code: 'EPISODE_LOCKED',
      episodeId,
      episodeNumber,
      freeEpisodeLimit: FREE_EPISODE_LIMIT,
      requiredCoins: EPISODE_UNLOCK_COST_COINS,
      currentBalance,
      adRewardCoins: AD_REWARD_COINS,
      adMinWatchSeconds: AD_REWARD_MIN_WATCH_SECONDS,
    }
  );
}

export function normalizeLivePlaybackSources(resolvedEpisode, episodeId, streamPatch = null) {
  const hasPlayableSources =
    Array.isArray(resolvedEpisode.sources) &&
    resolvedEpisode.sources.some(
      (src) => typeof src?.manifestUrl === 'string' && src.manifestUrl.trim()
    );
  const patchProvidedPlaySources = Boolean(
    streamPatch &&
      typeof streamPatch === 'object' &&
      !Array.isArray(streamPatch.sources) &&
      (Array.isArray(streamPatch.playSources) ||
        streamPatch.hlsUrl ||
        streamPatch.mp4Url ||
        streamPatch.embedUrl)
  );

  if (hasPlayableSources && !patchProvidedPlaySources) {
    return resolvedEpisode.sources.filter(
      (src) => typeof src?.manifestUrl === 'string' && src.manifestUrl.trim()
    );
  }

  if (Array.isArray(resolvedEpisode.playSources) && resolvedEpisode.playSources.length > 0) {
    const converted = [];
    for (let idx = 0; idx < resolvedEpisode.playSources.length; idx += 1) {
      const ps = resolvedEpisode.playSources[idx];
      if (!ps || typeof ps !== 'object') {
        continue;
      }
      const displayName = ps.label || ps.name || ps.serverName || 'Default';
      let streamType = ps.streamType || null;
      let manifestUrl = typeof ps.manifestUrl === 'string' ? ps.manifestUrl.trim() : '';
      if (!manifestUrl) {
        if (typeof ps.hlsUrl === 'string' && ps.hlsUrl.trim()) {
          streamType = 'hls';
          manifestUrl = ps.hlsUrl.trim();
        } else if (typeof ps.mp4Url === 'string' && ps.mp4Url.trim()) {
          streamType = 'mp4';
          manifestUrl = ps.mp4Url.trim();
        } else if (typeof ps.embedUrl === 'string' && ps.embedUrl.trim()) {
          streamType = 'embed';
          manifestUrl = ps.embedUrl.trim();
        }
      }
      if (!manifestUrl) {
        continue;
      }
      converted.push({
        id: ps.id || `${episodeId}:src:${idx}`,
        label: displayName,
        serverName: ps.serverName || displayName,
        streamType: streamType || 'hls',
        manifestUrl,
        isDefault: ps.isDefault !== undefined ? Boolean(ps.isDefault) : converted.length === 0,
      });
    }
    if (converted.length > 0) {
      return converted;
    }
  }

  const directSources = [];
  if (typeof resolvedEpisode.hlsUrl === 'string' && resolvedEpisode.hlsUrl.trim()) {
    directSources.push({
      id: `${episodeId}:hls`,
      label: 'HLS',
      serverName: 'HLS',
      streamType: 'hls',
      manifestUrl: resolvedEpisode.hlsUrl.trim(),
      isDefault: directSources.length === 0,
    });
  }
  if (typeof resolvedEpisode.mp4Url === 'string' && resolvedEpisode.mp4Url.trim()) {
    directSources.push({
      id: `${episodeId}:mp4`,
      label: 'MP4',
      serverName: 'MP4',
      streamType: 'mp4',
      manifestUrl: resolvedEpisode.mp4Url.trim(),
      isDefault: directSources.length === 0,
    });
  }
  if (typeof resolvedEpisode.embedUrl === 'string' && resolvedEpisode.embedUrl.trim()) {
    directSources.push({
      id: `${episodeId}:embed`,
      label: 'Embed',
      serverName: 'Embed',
      streamType: 'embed',
      manifestUrl: resolvedEpisode.embedUrl.trim(),
      isDefault: directSources.length === 0,
    });
  }
  if (directSources.length > 0) {
    return directSources;
  }

  if (typeof resolvedEpisode.manifestUrl === 'string' && resolvedEpisode.manifestUrl.trim()) {
    return [
      {
        id: episodeId,
        label: 'Default',
        serverName: 'Default',
        streamType: resolvedEpisode.streamType || 'hls',
        manifestUrl: resolvedEpisode.manifestUrl.trim(),
        isDefault: true,
      },
    ];
  }

  throw new HttpError(404, 'No playable media source available for this episode');
}

function selectSourceByLanguage(sources, preferredLanguage) {
  if (!Array.isArray(sources) || sources.length === 0) return null;
  const pref = typeof preferredLanguage === 'string' ? preferredLanguage.trim().toLowerCase() : '';
  if (!pref) return null;
  const matchers = [];
  if (pref === 'vi' || pref === 'vietsub' || pref === 'sub') {
    matchers.push((text) => text.includes('vietsub') || text.includes('phụ đề'));
  } else if (pref === 'lt' || pref === 'dub' || pref === 'long-tieng') {
    matchers.push((text) => text.includes('lồng tiếng') || text.includes('dub'));
  } else if (pref === 'tm' || pref === 'thuyet-minh') {
    matchers.push((text) => text.includes('thuyết minh'));
  } else {
    matchers.push((text) => text.includes(pref));
  }
  for (const matcher of matchers) {
    const match = sources.find((src) =>
      matcher(`${src?.label || ''} ${src?.serverName || ''}`.toLowerCase())
    );
    if (match) return match;
  }
  return null;
}

async function createLivePlaybackSession({
  user,
  episodeId,
  sourceId,
  platform = 'windows',
  deviceFingerprint = null,
  profileId = 'default',
  accessToken = null,
  titleSlug = null,
  context = null,
  preferredLanguage = null,
  apiPublicUrl = env.apiPublicUrl,
}) {
  const resolvedApiPublicUrl = apiPublicUrl || env.apiPublicUrl;
  const liveEpisode = await resolveAnyLiveEpisodeByIdAsync(episodeId, { titleSlug });
  if (!liveEpisode) {
    throw new HttpError(404, 'Episode not found');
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

  pruneExpiredLiveLeases();
  let maxConcurrentStreams = 1;
  let hasPaidSub = false;
  let hasRental = false;
  let planCode = 'free';
  let planName = 'Miễn phí';
  let planMaxResolution = FREE_MAX_RESOLUTION;
  let savedProgress = null;

  const epNum = resolvedEpisode.episodeNumber ?? 1;
  const effectiveSlug =
    resolvedEpisode.titleSlug || (typeof titleSlug === 'string' ? titleSlug.trim() : '');
  const titleMeta = effectiveSlug ? getCachedTitleMeta(effectiveSlug) : null;
  const isMovie = resolvedEpisode.titleType === 'movie';
  const isFreePreview =
    resolvedEpisode.isFreePreview !== undefined
      ? Boolean(resolvedEpisode.isFreePreview)
      : isMovie || epNum <= FREE_EPISODE_LIMIT;

  let unlockedByCoins = false;

  if (user?.id) {
    const canonicalRentalSlug = effectiveSlug ? canonicalTitleSlug(effectiveSlug) || effectiveSlug : '';
    const [revoked, subStatus, rentalActive, coinUnlocked, progressRecord] = await Promise.all([
      isDeviceRevoked({ userId: user.id, deviceFingerprint, accessToken }).catch(() => false),
      getUserSubscriptionStatus(user.id, { accessToken }).catch(() => null),
      canonicalRentalSlug
        ? hasActiveTitleRental(user.id, canonicalRentalSlug, { accessToken }).catch(() => false)
        : Promise.resolve(false),
      !isFreePreview
        ? hasUnlockedEpisode({
            userId: user.id,
            deviceFingerprint,
            episodeId,
            titleSlug: effectiveSlug,
            episodeNumber: epNum,
            accessToken,
          })
        : Promise.resolve(false),
      getWatchProgressByEpisode({
        userId: user.id,
        profileId,
        episodeId,
        accessToken,
      }).catch(() => null),
    ]);

    if (revoked) {
      throw new HttpError(403, 'Device has been revoked', 'Forbidden');
    }

    if (subStatus?.active && subStatus?.plan?.code && subStatus.plan.code !== 'free') {
      hasPaidSub = true;
      planCode = subStatus.plan.code;
      planName = subStatus.plan.name || 'Premium';
      maxConcurrentStreams = Math.max(1, subStatus.plan.maxConcurrentStreams ?? 1);
      planMaxResolution = subStatus.plan.maxResolution || '1080p';
    } else if (subStatus?.plan) {
      planName = subStatus.plan.name || 'Miễn phí';
    }

    if (!hasPaidSub && rentalActive) {
      hasRental = true;
      planMaxResolution = resolvedEpisode.maxResolution || '1080p';
    }

    unlockedByCoins = Boolean(coinUnlocked);
    savedProgress = progressRecord;
  } else if (!isFreePreview) {
    unlockedByCoins = await hasUnlockedEpisode({
      userId: null,
      deviceFingerprint,
      episodeId,
      titleSlug: effectiveSlug,
      episodeNumber: epNum,
      accessToken,
    });
  }

  if (!isFreePreview && !hasPaidSub && !hasRental && !unlockedByCoins) {
    const currentBalance = await getWalletBalance({
      userId: user?.id ?? null,
      deviceFingerprint,
      accessToken,
    }).catch(() => 0);
    throw buildEpisodeLockedError({
      episodeId,
      episodeNumber: epNum,
      currentBalance,
    });
  }

  const normalizedDeviceFp =
    typeof deviceFingerprint === 'string' ? deviceFingerprint.trim() : '';

  if (user?.id) {
    if (normalizedDeviceFp) {
      releaseLiveLeasesForDevice(user.id, normalizedDeviceFp);
    }
    let activeForUser = 0;
    for (const lease of liveLeases.values()) {
      if (lease.userId === user.id) {
        activeForUser += 1;
      }
    }
    if (activeForUser >= maxConcurrentStreams) {
      throw new HttpError(
        429,
        `Concurrent stream limit (${maxConcurrentStreams}) reached`,
        'Too Many Requests',
        { code: 'CONCURRENT_STREAM_LIMIT', maxConcurrentStreams }
      );
    }
  }

  const sessionId = crypto.randomUUID();
  const expiresAtMs = Date.now() + LEASE_TTL_SECONDS * 1000;
  const expiresAt = new Date(expiresAtMs).toISOString();
  const effectiveMaxResolution = capResolution(resolvedEpisode.maxResolution || '1080p', planMaxResolution);

  storeLiveLease(sessionId, {
    sessionId,
    userId: user?.id ?? null,
    deviceFingerprint: normalizedDeviceFp || null,
    profileId,
    episodeId,
    titleId: resolvedEpisode.titleId,
    titleSlug: effectiveSlug,
    episodeSlug: resolvedEpisode.episodeSlug || '',
    title: resolvedEpisode.titleName || titleMeta?.title || '',
    episodeTitle: resolvedEpisode.episodeTitle || '',
    posterUrl: resolvedEpisode.posterUrl || titleMeta?.posterUrl || null,
    durationSeconds: resolvedEpisode.durationSeconds || 0,
    accessToken,
    expiresAtMs,
  });

  const rawSources = normalizeLivePlaybackSources(resolvedEpisode, episodeId, streamPatch);

  const hasCustomHeaders = Boolean(
    resolvedEpisode.headers && Object.keys(resolvedEpisode.headers).length > 0
  );

  const sources = rawSources.map((src) => {
    const streamType = src.streamType || resolvedEpisode.streamType || 'hls';
    if (streamType === 'mp4') {
      const validatedMp4 = validateLiveDirectUrl(src.manifestUrl, { requireHttps: true, label: 'MP4' });
      const proxiedUrl =
        platform === 'web' || hasCustomHeaders
          ? buildProxiedHlsUrl({
              apiPublicUrl: resolvedApiPublicUrl,
              token: signHlsProxyToken({
                url: validatedMp4,
                headers: resolvedEpisode.headers || {},
                sessionId,
                episodeId,
                maxResolution: effectiveMaxResolution,
              }),
            })
          : validatedMp4;
      return {
        id: src.id,
        label: src.label || src.serverName || 'MP4',
        serverName: src.serverName || 'MP4',
        streamType: 'mp4',
        isEmbed: false,
        manifestUrl: proxiedUrl,
        directManifestUrl: validatedMp4,
        isDefault: Boolean(src.isDefault),
      };
    }

    if (streamType === 'embed') {
      const validatedEmbed = validateLiveDirectUrl(src.manifestUrl, { requireHttps: false, label: 'Embed' });
      const embedToken = signEmbedFrameToken(
        {
          url: validatedEmbed,
          title: resolvedEpisode.episodeTitle || resolvedEpisode.titleName || titleMeta?.title || '',
          sessionId,
          episodeId,
        },
        { ttlSeconds: LEASE_TTL_SECONDS }
      );
      const frameUrl = `${resolvedApiPublicUrl}/v1/playback/embed-frame?token=${encodeURIComponent(embedToken)}`;
      return {
        id: src.id,
        label: src.label || src.serverName || 'Embed',
        serverName: src.serverName || 'Embed',
        streamType: 'embed',
        isEmbed: true,
        manifestUrl: frameUrl,
        directManifestUrl: validatedEmbed,
        isDefault: Boolean(src.isDefault),
      };
    }

    const hlsToken = signHlsProxyToken({
      url: src.manifestUrl,
      headers: resolvedEpisode.headers || {},
      sessionId,
      episodeId,
      maxResolution: effectiveMaxResolution,
    });
    const proxiedUrl = buildProxiedHlsUrl({
      apiPublicUrl: resolvedApiPublicUrl,
      token: hlsToken,
    });
    return {
      id: src.id,
      label: src.label || src.serverName || 'Default',
      serverName: src.serverName || 'Default',
      streamType: 'hls',
      isEmbed: false,
      manifestUrl: proxiedUrl,
      directManifestUrl: effectiveMaxResolution === '720p' ? proxiedUrl : src.manifestUrl,
      isDefault: Boolean(src.isDefault),
    };
  });

  const sanitizedSources = sanitizePlaybackSources(sources);
  const cleanSourceId = typeof sourceId === 'string' && sourceId.trim() ? sourceId.trim() : null;
  const activeSource =
    (cleanSourceId && sanitizedSources.find((src) => src.id === cleanSourceId)) ||
    selectSourceByLanguage(sanitizedSources, preferredLanguage) ||
    sanitizedSources[0];

  let resumePositionSeconds = 0;
  if (savedProgress) {
    const pos = Number(savedProgress?.positionSeconds ?? 0);
    const dur = Number(savedProgress?.durationSeconds ?? 0);
    const completed = Boolean(savedProgress?.completed);
    resumePositionSeconds =
      !completed && pos >= 5 && (dur <= 0 || pos < dur * WATCH_COMPLETION_RATIO) ? pos : 0;
  }

  const isEmbedSession = activeSource.streamType === 'embed';
  let subTimer = null;
  const subtitlePromise = isEmbedSession
    ? null
    : resolveSubtitlesForEpisode({
        episode: resolvedEpisode,
        titleMeta,
        context,
        apiPublicUrl: resolvedApiPublicUrl,
      }).catch(() => []);
  const subtitles = !subtitlePromise
    ? []
    : await Promise.race([
        subtitlePromise,
        new Promise((resolve) => {
          subTimer = setTimeout(() => resolve([]), SUBTITLE_STARTUP_WAIT_MS);
          subTimer.unref?.();
        }),
      ]).finally(() => {
        if (subTimer) {
          clearTimeout(subTimer);
        }
      });

  return {
    sessionId,
    episodeId,
    streamType: activeSource.streamType,
    activeSourceId: activeSource.id,
    manifestUrl: activeSource.manifestUrl,
    directManifestUrl: activeSource.directManifestUrl,
    sources: sanitizedSources,
    capabilities: buildPlaybackCapabilities({
      activeStreamType: activeSource.streamType,
      sources: sanitizedSources,
      drm: null,
      platform,
    }),
    maxResolution: effectiveMaxResolution,
    resumePositionSeconds,
    drm: null,
    subtitles,
    skipMarkers: null,
    expiresAt,
    entitlement: {
      planCode,
      planName,
      isPremium: hasPaidSub,
      hasRental,
      maxResolution: effectiveMaxResolution,
      freeEpisodeLimit: FREE_EPISODE_LIMIT,
      unlockedByCoins,
    },
  };
}

export async function createPlaybackSession({
  user,
  episodeId,
  deviceFingerprint,
  platform,
  deviceName,
  sourceId,
  profileId = 'default',
  accessToken = null,
  titleSlug = null,
  context = null,
  preferredLanguage = null,
  apiPublicUrl = env.apiPublicUrl,
}) {
  if (!episodeId || typeof episodeId !== 'string') {
    throw new HttpError(400, 'episodeId is required');
  }
  if (!deviceFingerprint || typeof deviceFingerprint !== 'string' || deviceFingerprint.trim().length < 4) {
    throw new HttpError(400, 'deviceFingerprint must be at least 4 characters');
  }
  if (!VALID_PLATFORMS.has(platform)) {
    throw new HttpError(400, 'Invalid platform');
  }

  const trimmedFingerprint = deviceFingerprint.trim();
  const resolvedApiPublicUrl = apiPublicUrl || env.apiPublicUrl;

  if (!env.hasDatabaseUrl) {
    return createLivePlaybackSession({
      user,
      episodeId,
      sourceId,
      platform,
      deviceFingerprint: trimmedFingerprint,
      profileId,
      accessToken,
      titleSlug,
      context,
      preferredLanguage,
      apiPublicUrl: resolvedApiPublicUrl,
    });
  }

  const epResult = await query(
    `SELECT
       e.id,
       e.slug AS episode_slug,
       e.title AS episode_title,
       e.title_id,
       e.episode_number,
       t.slug AS title_slug,
       t.title AS title_name,
       t.poster_url,
       t.type AS title_type,
       e.is_free_preview,
       e.duration_seconds,
       e.intro_start_seconds,
       e.intro_end_seconds,
       e.outro_start_seconds
     FROM movie.episodes e
     JOIN movie.titles t ON t.id = e.title_id
     WHERE e.id = $1
       AND e.status = 'published'
       AND t.status = 'published'`,
    [episodeId]
  );

  const episode = epResult.rows[0];
  if (!episode) {
    throw new HttpError(404, 'Episode not found');
  }

  const assetsResult = await query(
    `SELECT
       id,
       provider_type,
       provider_name,
       manifest_url,
       drm_protected,
       drm_license_url,
       drm_key_id,
       max_resolution,
       audio_language,
       headers_json
     FROM movie.media_assets
     WHERE episode_id = $1 AND status = 'ready'
     ORDER BY
       CASE WHEN provider_type = 'widevine_cenc' THEN 0 ELSE 1 END,
       created_at DESC`,
    [episodeId]
  );

  if (assetsResult.rowCount === 0) {
    throw new HttpError(404, 'No playable media asset available for this episode');
  }

  const defaultAsset =
    platform === 'web'
      ? assetsResult.rows[0]
      : assetsResult.rows.find((row) => row.provider_type === 'widevine_cenc') || assetsResult.rows[0];
  const cleanSourceId = typeof sourceId === 'string' && sourceId.trim() ? sourceId.trim() : null;
  const rawAsset =
    (cleanSourceId && assetsResult.rows.find((row) => row.id === cleanSourceId)) || defaultAsset;

  let entitlement = {
    hasPaidSubscription: false,
    planCode: 'free',
    planName: 'Miễn phí',
    maxConcurrentStreams: 1,
    maxResolution: FREE_MAX_RESOLUTION,
  };

  if (user) {
    entitlement = await resolveUserEntitlement(user.id);
  }

  const epNum = episode.episode_number ?? 1;
  const isFreePreview =
    Boolean(episode.is_free_preview) || episode.title_type === 'movie' || epNum <= FREE_EPISODE_LIMIT;

  let hasRental = false;
  let unlockedByCoins = false;

  if (!isFreePreview && !entitlement.hasPaidSubscription) {
    if (user && episode.title_slug) {
      hasRental = await hasActiveTitleRental(
        user.id,
        canonicalTitleSlug(episode.title_slug) || episode.title_slug,
        { accessToken }
      );
    }
    if (!hasRental) {
      unlockedByCoins = await hasUnlockedEpisode({
        userId: user?.id ?? null,
        deviceFingerprint: trimmedFingerprint,
        episodeId,
        titleSlug: episode.title_slug,
        episodeNumber: epNum,
        accessToken,
      });
      if (!unlockedByCoins) {
        const currentBalance = await getWalletBalance({
          userId: user?.id ?? null,
          deviceFingerprint: trimmedFingerprint,
          accessToken,
        }).catch(() => 0);
        throw buildEpisodeLockedError({
          episodeId,
          episodeNumber: epNum,
          currentBalance,
        });
      }
    }
  }

  let sessionId = crypto.randomUUID();
  let expiresAt = new Date(Date.now() + LEASE_TTL_SECONDS * 1000).toISOString();
  let resumePositionSeconds = 0;

  if (user) {
    const deviceId = await ensureActiveDevice({
      userId: user.id,
      deviceFingerprint: deviceFingerprint.trim(),
      platform,
      deviceName,
    });

    const lease = await acquirePlaybackLease({
      userId: user.id,
      deviceId,
      episodeId,
      titleId: episode.title_id,
      profileId,
      titleSlug: episode.title_slug || '',
      episodeSlug: episode.episode_slug || '',
      title: episode.title_name || '',
      episodeTitle: episode.episode_title || '',
      posterUrl: episode.poster_url || null,
      durationSeconds: episode.duration_seconds || 0,
      maxConcurrentStreams: entitlement.maxConcurrentStreams,
    });
    sessionId = lease.sessionId;
    expiresAt = lease.expiresAt;

    const savedProgress = await getWatchProgressByEpisode({
      userId: user.id,
      profileId,
      episodeId,
      accessToken,
    }).catch(() => null);
    const pos = Number(savedProgress?.positionSeconds ?? 0);
    const dur = Number(savedProgress?.durationSeconds ?? 0);
    const completed = Boolean(savedProgress?.completed);
    resumePositionSeconds =
      !completed && pos >= 5 && (dur <= 0 || pos < dur * WATCH_COMPLETION_RATIO) ? pos : 0;
  }

  const subtitlesResult = await query(
    `SELECT id, language_code, label, format, url, is_default
     FROM movie.subtitle_tracks
     WHERE episode_id = $1
     ORDER BY is_default DESC, label ASC`,
    [episodeId]
  );

  const subtitles = subtitlesResult.rows.map((row) => ({
    id: row.id,
    languageCode: row.language_code,
    label: row.label,
    format: row.format,
    url: row.url,
    isDefault: Boolean(row.is_default),
  }));

  const isDash = rawAsset.provider_type === 'widevine_cenc';
  const normalizedAsset = isDash
    ? normalizeDrmMediaAsset(rawAsset)
    : normalizeExternalHlsAsset(rawAsset);

  const effectivePlanMaxResolution = hasRental
    ? normalizedAsset.maxResolution
    : entitlement.maxResolution;
  const maxResolution = capResolution(normalizedAsset.maxResolution, effectivePlanMaxResolution);

  const sources = assetsResult.rows.map((row) => {
    const rowIsDash = row.provider_type === 'widevine_cenc';
    const normalizedRow = rowIsDash ? normalizeDrmMediaAsset(row) : normalizeExternalHlsAsset(row);
    const rowMaxResolution = capResolution(
      normalizedRow.maxResolution,
      hasRental ? normalizedRow.maxResolution : entitlement.maxResolution
    );
    const rowManifestUrl = rowIsDash
      ? normalizedRow.manifestUrl
      : buildProxiedHlsUrl({
          apiPublicUrl: resolvedApiPublicUrl,
          token: signHlsProxyToken({
            url: normalizedRow.manifestUrl,
            headers: normalizedRow.headers,
            sessionId,
            episodeId,
            maxResolution: rowMaxResolution,
          }),
        });
    const isCappedFreeHls = !rowIsDash && !normalizedRow.drmProtected && rowMaxResolution === '720p';
    const serverName = normalizedRow.providerName || (rowIsDash ? 'Widevine DRM' : 'HLS');
    return {
      id: normalizedRow.id,
      label: serverName,
      serverName,
      streamType: rowIsDash ? 'dash' : 'hls',
      isEmbed: false,
      manifestUrl: rowManifestUrl,
      directManifestUrl: isCappedFreeHls ? rowManifestUrl : normalizedRow.manifestUrl,
      isDefault: normalizedRow.id === defaultAsset.id,
    };
  });

  const sanitizedSources = sanitizePlaybackSources(sources);
  const activeSource = sanitizedSources.find((src) => src.id === rawAsset.id) || sanitizedSources[0];

  let drm = null;
  if (normalizedAsset.drmProtected && normalizedAsset.drmLicenseUrl) {
    const drmToken = signDrmToken({
      licenseUrl: normalizedAsset.drmLicenseUrl,
      headers: normalizedAsset.headers,
      sessionId,
      episodeId,
      userId: user?.id ?? null,
      drmKeyId: normalizedAsset.drmKeyId ?? null,
    });
    drm = {
      scheme: 'widevine',
      licenseUrl: `${resolvedApiPublicUrl}/v1/playback/drm/license`,
      drmToken,
    };
  }

  const skipMarkers =
    episode.intro_start_seconds != null ||
    episode.intro_end_seconds != null ||
    episode.outro_start_seconds != null
      ? {
          introStartSeconds: episode.intro_start_seconds ?? null,
          introEndSeconds: episode.intro_end_seconds ?? null,
          outroStartSeconds: episode.outro_start_seconds ?? null,
        }
      : null;

  return {
    sessionId,
    episodeId,
    streamType: isDash ? 'dash' : 'hls',
    activeSourceId: activeSource.id,
    manifestUrl: activeSource.manifestUrl,
    directManifestUrl: activeSource.directManifestUrl,
    sources: sanitizedSources,
    capabilities: buildPlaybackCapabilities({
      activeStreamType: isDash ? 'dash' : 'hls',
      sources: sanitizedSources,
      drm,
      platform,
    }),
    maxResolution,
    resumePositionSeconds,
    drm,
    subtitles,
    skipMarkers,
    expiresAt,
    entitlement: {
      planCode: entitlement.planCode,
      planName: entitlement.planName,
      isPremium: Boolean(entitlement.hasPaidSubscription),
      hasRental,
      maxResolution,
      freeEpisodeLimit: FREE_EPISODE_LIMIT,
      unlockedByCoins,
    },
  };
}

export async function renewPlaybackSession({
  user,
  sessionId,
  positionSeconds,
  durationSeconds,
  accessToken = null,
}) {
  if (!sessionId || typeof sessionId !== 'string') {
    throw new HttpError(400, 'sessionId is required');
  }

  if (!env.hasDatabaseUrl) {
    pruneExpiredLiveLeases();
    const existing = liveLeases.get(sessionId);
    if (!existing) {
      throw new HttpError(404, 'Playback session not found or expired');
    }
    assertLeaseOwnership(existing.userId, user);
    const expiresAtMs = Date.now() + LEASE_TTL_SECONDS * 1000;
    existing.expiresAtMs = expiresAtMs;

    if (existing.userId && positionSeconds !== undefined) {
      const pos = Math.max(0, Number.parseInt(String(positionSeconds), 10) || 0);
      const dur = Math.max(
        0,
        Number.parseInt(String(durationSeconds ?? existing.durationSeconds ?? 0), 10) || 0
      );
      try {
        await upsertWatchProgress({
          userId: existing.userId,
          profileId: existing.profileId || 'default',
          episodeId: existing.episodeId,
          titleId: existing.titleId,
          titleSlug: existing.titleSlug,
          episodeSlug: existing.episodeSlug,
          title: existing.title || '',
          episodeTitle: existing.episodeTitle || '',
          posterUrl: existing.posterUrl ?? null,
          positionSeconds: pos,
          durationSeconds: dur,
          accessToken: accessToken || existing.accessToken || null,
        });
      } catch {
        // Non-fatal progress sync on live heartbeat
      }
    }

    return { ok: true, expiresAt: new Date(expiresAtMs).toISOString() };
  }

  const expiresAt = new Date(Date.now() + LEASE_TTL_SECONDS * 1000).toISOString();
  let resolvedUserId = user?.id ?? null;
  let resolvedEpisodeId = null;
  let resolvedTitleId = null;
  let leaseMeta = dbLeaseMetadata.get(sessionId) || null;

  let handledByRedis = false;
  if (redis.isConfigured()) {
    try {
      const cachedSession = await redis.getJson(redis.sessionLeaseKey(sessionId));
      if (!cachedSession) {
        throw new HttpError(404, 'Playback session not found or expired');
      }
      assertLeaseOwnership(cachedSession.userId, user);
      resolvedUserId = resolvedUserId || cachedSession.userId;
      resolvedEpisodeId = cachedSession.episodeId;
      resolvedTitleId = cachedSession.titleId;
      leaseMeta = cachedSession;

      const renewed = await redis.renewLease({
        userId: cachedSession.userId,
        sessionId,
        ttlSeconds: LEASE_TTL_SECONDS,
      });
      if (!renewed) {
        throw new HttpError(404, 'Playback session not found or expired');
      }

      if (resolvedUserId && resolvedEpisodeId && positionSeconds !== undefined) {
        const dur = Number.isInteger(durationSeconds) && durationSeconds >= 0 ? durationSeconds : 0;
        const pos = Number.isInteger(positionSeconds) && positionSeconds >= 0 ? positionSeconds : 0;
        await redis.hsetJson('watch_progress:pending', `${resolvedUserId}:${resolvedEpisodeId}`, {
          userId: resolvedUserId,
          episodeId: resolvedEpisodeId,
          titleId: resolvedTitleId,
          positionSeconds: pos,
          durationSeconds: dur,
          updatedAt: new Date().toISOString(),
        });
      }
      handledByRedis = true;
    } catch (err) {
      if (err instanceof HttpError) {
        throw err;
      }
    }
  }
  if (!handledByRedis) {
    const checkResult = await query(
      `SELECT user_id, episode_id
       FROM movie.playback_leases
       WHERE session_id = $1 AND expires_at > now()`,
      [sessionId]
    );
    if (checkResult.rowCount === 0) {
      throw new HttpError(404, 'Playback session not found or expired');
    }
    assertLeaseOwnership(checkResult.rows[0].user_id, user);

    await query(
      `UPDATE movie.playback_leases
       SET expires_at = $2, updated_at = now()
       WHERE session_id = $1`,
      [sessionId, expiresAt]
    );
    resolvedUserId = checkResult.rows[0].user_id;
    resolvedEpisodeId = checkResult.rows[0].episode_id;
    if (leaseMeta) {
      leaseMeta.expiresAtMs = Date.parse(expiresAt);
    }
  }

  if (resolvedUserId && resolvedEpisodeId && positionSeconds !== undefined) {
    const pos = Math.max(0, Number.parseInt(String(positionSeconds), 10) || 0);
    const dur = Math.max(
      0,
      Number.parseInt(String(durationSeconds ?? leaseMeta?.durationSeconds ?? 0), 10) || 0
    );
    const completed = dur > 0 && pos >= Math.round(dur * WATCH_COMPLETION_RATIO);

    if (!resolvedTitleId || !leaseMeta?.titleSlug) {
      const epRes = await query(
        `SELECT e.title_id, e.slug AS episode_slug, e.title AS episode_title,
                t.slug AS title_slug, t.title AS title_name, t.poster_url
         FROM movie.episodes e
         JOIN movie.titles t ON t.id = e.title_id
         WHERE e.id = $1`,
        [resolvedEpisodeId]
      );
      const row = epRes.rows[0];
      if (row) {
        resolvedTitleId = resolvedTitleId || row.title_id;
        leaseMeta = {
          ...(leaseMeta || {}),
          titleSlug: leaseMeta?.titleSlug || row.title_slug || '',
          episodeSlug: leaseMeta?.episodeSlug || row.episode_slug || '',
          title: leaseMeta?.title || row.title_name || '',
          episodeTitle: leaseMeta?.episodeTitle || row.episode_title || '',
          posterUrl: leaseMeta?.posterUrl ?? row.poster_url ?? null,
        };
      }
    }

    if (resolvedTitleId || leaseMeta?.titleSlug) {
      await upsertWatchProgress({
        userId: resolvedUserId,
        profileId: leaseMeta?.profileId || 'default',
        episodeId: resolvedEpisodeId,
        titleId: resolvedTitleId || null,
        titleSlug: leaseMeta?.titleSlug || '',
        episodeSlug: leaseMeta?.episodeSlug || '',
        title: leaseMeta?.title || '',
        episodeTitle: leaseMeta?.episodeTitle || '',
        posterUrl: leaseMeta?.posterUrl ?? null,
        positionSeconds: pos,
        durationSeconds: dur,
        completed,
        accessToken,
      });
    }
  }

  return { ok: true, expiresAt };
}

export async function releasePlaybackSession({ user, sessionId }) {
  if (!sessionId || typeof sessionId !== 'string') {
    throw new HttpError(400, 'sessionId is required');
  }

  if (!env.hasDatabaseUrl) {
    const existing = liveLeases.get(sessionId);
    if (existing) {
      assertLeaseOwnership(existing.userId, user);
    }
    liveLeases.delete(sessionId);
    return { released: true };
  }

  dbLeaseMetadata.delete(sessionId);

  if (redis.isConfigured()) {
    try {
      const cachedSession = await redis.getJson(redis.sessionLeaseKey(sessionId));
      if (cachedSession) {
        assertLeaseOwnership(cachedSession.userId, user);
      }
      const targetUserId = cachedSession?.userId || user?.id;
      if (targetUserId) {
        await redis.releaseLease({
          userId: targetUserId,
          sessionId,
          deviceId: cachedSession?.deviceId || '',
        });
      } else {
        await redis.del(redis.sessionLeaseKey(sessionId));
      }
      return { released: true };
    } catch (err) {
      if (err instanceof HttpError) {
        throw err;
      }
    }
  }

  const check = await query(
    `SELECT user_id FROM movie.playback_leases WHERE session_id = $1`,
    [sessionId]
  );
  if (check.rowCount > 0) {
    assertLeaseOwnership(check.rows[0].user_id, user);
  }

  await query(`DELETE FROM movie.playback_leases WHERE session_id = $1`, [sessionId]);
  return { released: true };
}

const PLAYLIST_SNIFF_MAX_BYTES = 524288;
const SHORT_PLAYLIST_CACHE_CONTROL = 'private, max-age=30';
const SHORT_SEGMENT_CACHE_CONTROL = 'private, max-age=60';

export async function proxyHlsRequest({
  token,
  rangeHeader = null,
  stream = false,
  signal = null,
  apiPublicUrl = env.apiPublicUrl,
}) {
  if (!token) {
    throw new HttpError(400, 'Missing token query parameter');
  }

  const claims = verifyHlsProxyToken(token);
  if (!claims.url || typeof claims.url !== 'string') {
    throw new HttpError(401, 'Playback token missing target URL', 'Unauthorized');
  }

  const cleanRange = sanitizeRangeHeader(rangeHeader);
  const claimHeaders = claims.headers || {};
  const isShortProxy = typeof claims.sessionId === 'string' && claims.sessionId.startsWith('short:');
  const playlistCacheControl = isShortProxy ? SHORT_PLAYLIST_CACHE_CONTROL : 'no-store';

  const rewritePlaylist = (manifestText, baseUrl) => {
    const rewritten = rewriteHlsManifest({
      manifestText,
      baseUrl,
      maxResolutionHeight: parseResolutionHeight(claims.maxResolution),
      signUrl: (resolvedUrl) => {
        const childToken = signHlsProxyToken({
          url: resolvedUrl,
          headers: claimHeaders,
          sessionId: claims.sessionId,
          episodeId: claims.episodeId,
          maxResolution: claims.maxResolution ?? null,
        });
        return buildProxiedHlsUrl({
          apiPublicUrl: apiPublicUrl || env.apiPublicUrl,
          token: childToken,
        });
      },
    });
    return {
      status: 200,
      isPlaylist: true,
      contentType: 'application/vnd.apple.mpegurl; charset=utf-8',
      cacheControl: playlistCacheControl,
      contentRange: null,
      acceptRanges: null,
      body: rewritten,
    };
  };

  if (!cleanRange) {
    const cachedPlaylist = getCachedPlaylist(claims.url, claimHeaders);
    if (cachedPlaylist) {
      return rewritePlaylist(cachedPlaylist.manifestText, cachedPlaylist.finalUrl);
    }
    if (isShortProxy && claims.url.toLowerCase().split('?')[0].endsWith('.m3u8')) {
      const playlistEntry = await getOrFetchPlaylist({
        url: claims.url,
        headers: claimHeaders,
        signal,
      });
      return rewritePlaylist(playlistEntry.manifestText, playlistEntry.finalUrl);
    }
  }

  let cachedSegment = getCachedSegment(claims.url, claimHeaders, cleanRange);
  if (!cachedSegment) {
    const inFlight = waitForInFlightSegment(claims.url, claimHeaders, cleanRange, signal);
    if (inFlight) {
      try {
        cachedSegment = await inFlight;
      } catch (err) {
        if (signal?.aborted) {
          throw err;
        }
      }
    }
  }
  if (cachedSegment) {
    return {
      status: cachedSegment.status,
      isPlaylist: false,
      contentType: cachedSegment.contentType,
      contentLength: String(cachedSegment.body.byteLength),
      cacheControl: isShortProxy ? SHORT_SEGMENT_CACHE_CONTROL : 'private, max-age=30',
      contentRange: cachedSegment.contentRange,
      acceptRanges: cachedSegment.acceptRanges,
      body: cachedSegment.body,
    };
  }

  const upstreamHeaders = {
    ...claimHeaders,
    ...(cleanRange ? { range: cleanRange } : {}),
  };

  const { response, finalUrl } = await fetchWithSafeRedirects(claims.url, upstreamHeaders, 3, {
    signal,
  });
  if (!response.ok) {
    throw new HttpError(502, `Upstream HLS origin returned HTTP ${response.status}`, 'Bad Gateway');
  }

  const contentType = response.headers.get('content-type') || '';
  const lowerContentType = contentType.trim().toLowerCase();
  const mimeType = lowerContentType.split(';')[0].trim();
  const isPlaylist =
    lowerContentType.includes('mpegurl') ||
    finalUrl.toLowerCase().split('?')[0].endsWith('.m3u8');

  const upstreamEncoding = (response.headers.get('content-encoding') || '').trim().toLowerCase();
  const safeContentLength =
    upstreamEncoding && upstreamEncoding !== 'identity'
      ? null
      : response.headers.get('content-length') || null;

  if (isPlaylist) {
    const manifestText = await response.text();
    if (isShortProxy && !cleanRange && manifestText.trimStart().startsWith('#EXTM3U')) {
      setCachedPlaylist(claims.url, claimHeaders, { finalUrl, manifestText });
    }
    return rewritePlaylist(manifestText, finalUrl);
  }

  const acceptRanges =
    response.headers.get('accept-ranges') ||
    (response.status === 206 ||
    lowerContentType.includes('mp4') ||
    lowerContentType.includes('webm')
      ? 'bytes'
      : null);

  const parsedLength = safeContentLength !== null ? Number.parseInt(safeContentLength, 10) : null;
  const canSniffLength =
    parsedLength === null ||
    (!Number.isNaN(parsedLength) && parsedLength >= 0 && parsedLength <= PLAYLIST_SNIFF_MAX_BYTES);

  if ((mimeType === '' || mimeType === 'text/plain') && canSniffLength) {
    const buf = Buffer.from(await response.arrayBuffer());
    const textCandidate = buf.toString('utf8');
    if (textCandidate.trimStart().startsWith('#EXTM3U')) {
      if (isShortProxy && !cleanRange) {
        setCachedPlaylist(claims.url, claimHeaders, { finalUrl, manifestText: textCandidate });
      }
      return rewritePlaylist(textCandidate, finalUrl);
    }
    const status = response.status === 206 ? 206 : 200;
    const resolvedType = contentType || 'application/octet-stream';
    const contentRange = response.headers.get('content-range') || null;
    if (isShortProxy && buf.byteLength <= MAX_SINGLE_SEGMENT_BYTES) {
      setCachedSegment(claims.url, claimHeaders, cleanRange, {
        status,
        contentType: resolvedType,
        body: buf,
        acceptRanges,
        contentRange,
      });
    }
    return {
      status,
      isPlaylist: false,
      contentType: resolvedType,
      contentLength: String(buf.byteLength),
      cacheControl: isShortProxy
        ? SHORT_SEGMENT_CACHE_CONTROL
        : response.headers.get('cache-control') || null,
      contentRange,
      acceptRanges,
      body: buf,
    };
  }

  if (lowerContentType.startsWith('image/')) {
    const rawBuf = Buffer.from(await response.arrayBuffer());
    const tsOffset = findDisguisedMpegTsOffset(rawBuf);
    if (tsOffset !== -1) {
      const tsBuf = isShortProxy ? Buffer.from(rawBuf.subarray(tsOffset)) : rawBuf.subarray(tsOffset);
      const status = response.status === 206 ? 206 : 200;
      if (isShortProxy && tsBuf.byteLength <= MAX_SINGLE_SEGMENT_BYTES) {
        setCachedSegment(claims.url, claimHeaders, cleanRange, {
          status,
          contentType: 'video/mp2t',
          body: tsBuf,
          acceptRanges: null,
          contentRange: null,
        });
      }
      return {
        status,
        isPlaylist: false,
        contentType: 'video/mp2t',
        contentLength: String(tsBuf.byteLength),
        cacheControl: isShortProxy
          ? SHORT_SEGMENT_CACHE_CONTROL
          : response.headers.get('cache-control') || null,
        contentRange: null,
        acceptRanges: null,
        body: tsBuf,
      };
    }
    return {
      status: response.status === 206 ? 206 : 200,
      isPlaylist: false,
      contentType: contentType || 'application/octet-stream',
      contentLength: String(rawBuf.byteLength),
      cacheControl: response.headers.get('cache-control') || null,
      contentRange: response.headers.get('content-range') || null,
      acceptRanges,
      body: rawBuf,
    };
  }

  const isTsSegment =
    lowerContentType.includes('mp2t') || finalUrl.toLowerCase().split('?')[0].endsWith('.ts');
  const shouldCacheShortTs =
    isShortProxy &&
    !cleanRange &&
    isTsSegment &&
    parsedLength !== null &&
    !Number.isNaN(parsedLength) &&
    parsedLength >= 0 &&
    parsedLength <= MAX_SINGLE_SEGMENT_BYTES;

  if (stream && response.body && !shouldCacheShortTs) {
    return {
      status: response.status === 206 ? 206 : 200,
      isPlaylist: false,
      contentType: contentType || 'application/octet-stream',
      contentLength: safeContentLength,
      cacheControl: response.headers.get('cache-control') || null,
      contentRange: response.headers.get('content-range') || null,
      acceptRanges,
      stream: response.body,
    };
  }

  const body = Buffer.from(await response.arrayBuffer());
  const status = response.status === 206 ? 206 : 200;
  const resolvedType = contentType || 'application/octet-stream';
  const contentRange = response.headers.get('content-range') || null;
  if (isShortProxy && body.byteLength <= MAX_SINGLE_SEGMENT_BYTES) {
    setCachedSegment(claims.url, claimHeaders, cleanRange, {
      status,
      contentType: resolvedType,
      body,
      acceptRanges,
      contentRange,
    });
  }
  return {
    status,
    isPlaylist: false,
    contentType: resolvedType,
    contentLength: isShortProxy ? String(body.byteLength) : safeContentLength,
    cacheControl: isShortProxy
      ? SHORT_SEGMENT_CACHE_CONTROL
      : response.headers.get('cache-control') || null,
    contentRange,
    acceptRanges,
    body,
  };
}

export function releaseLiveLeasesForDevice(userId, deviceFingerprint) {
  const normalizedFp = typeof deviceFingerprint === 'string' ? deviceFingerprint.trim() : '';
  if (!userId || !normalizedFp) {
    return 0;
  }
  let removed = 0;
  for (const [sessionId, lease] of liveLeases.entries()) {
    if (lease.userId === userId && lease.deviceFingerprint === normalizedFp) {
      liveLeases.delete(sessionId);
      removed += 1;
    }
  }
  return removed;
}

export async function prewarmEpisodePlayback({
  episodeId,
  sourceId = null,
  titleSlug = null,
  preferredLanguage = null,
  maxResolution = '1080p',
} = {}) {
  const cleanId = typeof episodeId === 'string' ? episodeId.trim() : '';
  if (!cleanId) {
    throw new HttpError(400, 'episodeId is required');
  }

  const nowMs = Date.now();
  const lastAt = prewarmCooldownByEpisode.get(cleanId) || 0;
  if (nowMs - lastAt < PREWARM_COOLDOWN_MS) {
    return { warmed: false, throttled: true, episodeId: cleanId };
  }
  if (prewarmCooldownByEpisode.size >= MAX_PREWARM_COOLDOWN_ENTRIES) {
    const oldestKey = prewarmCooldownByEpisode.keys().next().value;
    if (oldestKey !== undefined) {
      prewarmCooldownByEpisode.delete(oldestKey);
    }
  }
  prewarmCooldownByEpisode.set(cleanId, nowMs);

  const liveEpisode = await resolveAnyLiveEpisodeByIdAsync(cleanId, { titleSlug }).catch(() => null);
  if (!liveEpisode) {
    return { warmed: false, episodeId: cleanId };
  }

  let resolvedEpisode = liveEpisode;
  let streamPatch = null;
  if (typeof liveEpisode.resolveLiveStream === 'function') {
    streamPatch = await liveEpisode.resolveLiveStream().catch(() => null);
    resolvedEpisode = {
      ...liveEpisode,
      ...(streamPatch && typeof streamPatch === 'object' ? streamPatch : {}),
    };
  }

  let rawSources = [];
  try {
    rawSources = normalizeLivePlaybackSources(resolvedEpisode, cleanId, streamPatch);
  } catch {
    return { warmed: false, episodeId: cleanId };
  }
  const cleanSourceId = typeof sourceId === 'string' && sourceId.trim() ? sourceId.trim() : null;
  const selected =
    (cleanSourceId && rawSources.find((src) => src.id === cleanSourceId)) ||
    selectSourceByLanguage(rawSources, preferredLanguage) ||
    rawSources.find((src) => src.streamType !== 'embed') ||
    null;
  if (!selected || selected.streamType === 'embed' || !selected.manifestUrl) {
    return { warmed: false, episodeId: cleanId };
  }

  const headers = resolvedEpisode.headers || {};
  if (selected.streamType === 'mp4') {
    const mp4Outcome = await prewarmMp4Stream({
      url: selected.manifestUrl,
      headers,
    }).catch(() => ({ warmed: false, bytes: 0 }));
    return { warmed: Boolean(mp4Outcome.warmed), episodeId: cleanId, streamType: 'mp4' };
  }

  const hlsOutcome = await prewarmHlsStream({
    url: selected.manifestUrl,
    headers,
    maxResolutionHeight: parseResolutionHeight(maxResolution) || 1080,
    segmentsToWarm: 1,
  }).catch(() => ({ masterHit: false, childWarmed: false, segmentsWarmed: 0 }));
  return {
    warmed: Boolean(hlsOutcome.masterHit || hlsOutcome.childWarmed || hlsOutcome.segmentsWarmed > 0),
    episodeId: cleanId,
    streamType: 'hls',
    segmentsWarmed: hlsOutcome.segmentsWarmed,
  };
}

export function clearLiveLeasesForUser(userId) {
  if (!userId) {
    return 0;
  }
  let removed = 0;
  for (const [sessionId, lease] of liveLeases.entries()) {
    if (lease.userId === userId) {
      liveLeases.delete(sessionId);
      removed += 1;
    }
  }
  return removed;
}

export async function proxyWidevineLicenseRequest({ drmToken, challengeBuffer }) {
  if (!drmToken) {
    throw new HttpError(401, 'Missing x-drm-token header', 'Unauthorized');
  }

  const claims = verifyDrmToken(drmToken);
  if (!claims.licenseUrl || typeof claims.licenseUrl !== 'string') {
    throw new HttpError(401, 'DRM token missing license URL', 'Unauthorized');
  }

  return forwardWidevineLicenseRequest({
    licenseUrl: claims.licenseUrl,
    challengeBuffer,
    headers: claims.headers || {},
  });
}

export async function getLiveEpisodeSubtitles(
  episodeId,
  { apiPublicUrl = env.apiPublicUrl, titleSlug = null, context = null } = {}
) {
  if (!episodeId || typeof episodeId !== 'string') {
    throw new HttpError(400, 'episodeId is required');
  }

  if (env.hasDatabaseUrl) {
    const dbSubs = await query(
      `SELECT id, language_code, label, format, url, is_default
       FROM movie.subtitle_tracks
       WHERE episode_id = $1
       ORDER BY is_default DESC, label ASC`,
      [episodeId]
    );
    if (dbSubs.rowCount > 0) {
      return dbSubs.rows.map((row) => ({
        id: row.id,
        languageCode: row.language_code,
        label: row.label,
        format: row.format,
        url: row.url,
        isDefault: Boolean(row.is_default),
      }));
    }
  }

  const liveEpisode = await resolveAnyLiveEpisodeByIdAsync(episodeId, { titleSlug });
  if (!liveEpisode) {
    throw new HttpError(404, 'Episode not found');
  }

  const effectiveSlug =
    liveEpisode.titleSlug || (typeof titleSlug === 'string' ? titleSlug.trim() : '');
  let titleMeta = effectiveSlug ? getCachedTitleMeta(effectiveSlug) : null;
  if (
    !titleMeta?.imdbId &&
    effectiveSlug &&
    !/^(?:ia:|pt:|ai:|od:|vm:|ns:|wm:|ac:|bl:|k20:|yt:)/i.test(effectiveSlug)
  ) {
    titleMeta = await getAggregatedTitleBySlug(effectiveSlug).catch(() => titleMeta);
  }

  return resolveSubtitlesForEpisode({
    episode: liveEpisode,
    titleMeta,
    context,
    apiPublicUrl: apiPublicUrl || env.apiPublicUrl,
  });
}

function resolveCanonicalEmbedTargetUrl(rawUrl) {
  const validated = validateLiveDirectUrl(rawUrl, { requireHttps: false, label: 'Embed' });
  let parsed;
  try {
    parsed = new URL(validated);
  } catch {
    return validated;
  }
  const pathname = parsed.pathname.toLowerCase();
  const host = parsed.hostname.toLowerCase();
  if (extractYouTubeVideoId(validated)) {
    if (pathname.startsWith('/embed/')) {
      if (host === 'youtube.com' || host === 'www.youtube.com') {
        parsed.hostname = 'www.youtube-nocookie.com';
      }
      return parsed.toString();
    }
    return resolveTrailerEmbedUrl(validated) || validated;
  }
  if (!pathname.includes('/embed') && !pathname.includes('player.html')) {
    const resolved = resolveTrailerEmbedUrl(validated);
    if (resolved) {
      return resolved;
    }
  }
  return validated;
}

export function serveSignedEmbedFrame(token) {
  const claims = verifyEmbedFrameToken(token);
  if (!claims.url || typeof claims.url !== 'string') {
    throw new HttpError(401, 'Embed frame token missing target URL', 'Unauthorized');
  }
  const targetUrl = resolveCanonicalEmbedTargetUrl(claims.url);
  const title = typeof claims.title === 'string' && claims.title.trim() ? claims.title.trim() : 'Phát video';
  return renderEmbedFrameHtml(targetUrl, { title });
}

import crypto from 'node:crypto';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import {
  buildProxiedHlsUrl,
  parseResolutionHeight,
  sanitizeUpstreamHeaders,
} from '../../integrations/video-provider/external-hls.provider.js';
import {
  canonicalTitleSlug,
  getAggregatedTitleBySlug,
  getCachedTitleMeta,
  resolveAnyLiveEpisodeByIdAsync,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import { sanitizePlaybackSources } from '../../integrations/video-provider/source-normalizer.js';
import {
  WATCH_COMPLETION_RATIO,
  getWatchProgressByEpisode,
} from '../activity/activity.service.js';
import { isDeviceRevoked } from '../auth/devices.service.js';
import {
  getUserSubscriptionStatus,
  hasActiveTitleRental,
} from '../billing/billing.service.js';
import {
  extractYouTubeVideoId,
  renderEmbedFrameHtml,
  resolveTrailerEmbedUrl,
} from '../catalog/trailer-embed.service.js';
import {
  FREE_EPISODE_LIMIT,
  FREE_MAX_RESOLUTION,
  getWalletBalance,
  hasUnlockedEpisode,
} from '../coins/coins.service.js';
import {
  getCdnOriginHealth,
  rankPlaybackCandidates,
} from './cdn-health.service.js';
import { prewarmHlsStream, prewarmMp4Stream } from './hls-prewarm.cache.js';
import {
  LEASE_TTL_SECONDS,
  buildEpisodeLockedError,
  capResolution,
  formatActiveSession,
  liveLeases,
  matchesLiveSourceLanguage,
  pruneExpiredLiveLeases,
  releaseLiveLeasesForDevice,
  selectDbAssetByLanguage,
  selectSourceByLanguage,
  storeLiveLease,
  validateLiveDirectUrl,
} from './playback-lease.js';
import {
  signEmbedFrameToken,
  signHlsProxyToken,
  verifyEmbedFrameToken,
} from './playback-token.service.js';
import { detectAutoSkipMarkers, getSkipMarkers } from './skip-markers.service.js';
import { resolveSubtitlesForEpisode } from './subtitle.service.js';
import { getCachedTrickplayUrlAsync } from './trickplay.service.js';

const SUBTITLE_STARTUP_WAIT_MS = 250;
const AUTO_SKIP_FALLBACK_TIMEOUT_MS = 350;
const PREWARM_COOLDOWN_MS = 15_000;
const MAX_PREWARM_COOLDOWN_ENTRIES = 500;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const prewarmCooldownByEpisode = new Map();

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

export async function createLivePlaybackSession({
  user,
  episodeId,
  sourceId,
  platform = 'windows',
  deviceFingerprint = null,
  deviceName = null,
  profileId = 'default',
  accessToken = null,
  titleSlug = null,
  context = null,
  preferredLanguage = null,
  forceTakeover = false,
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
    const userLeases = [];
    for (const lease of liveLeases.values()) {
      if (lease.userId === user.id) {
        userLeases.push(lease);
      }
    }
    if (userLeases.length >= maxConcurrentStreams) {
      userLeases.sort((a, b) => (a.startedAtMs || 0) - (b.startedAtMs || 0));
      if (forceTakeover) {
        const toEvictCount = (userLeases.length - maxConcurrentStreams) + 1;
        for (const evicted of userLeases.slice(0, toEvictCount)) {
          liveLeases.delete(evicted.sessionId);
        }
      } else {
        throw new HttpError(
          429,
          `Concurrent stream limit (${maxConcurrentStreams}) reached`,
          'Too Many Requests',
          {
            code: 'CONCURRENT_STREAM_LIMIT',
            maxConcurrentStreams,
            activeSessions: userLeases.map(formatActiveSession).filter(Boolean),
          }
        );
      }
    }
  }

  const sessionId = crypto.randomUUID();
  const startedAtMs = Date.now();
  const startedAt = new Date(startedAtMs).toISOString();
  const expiresAtMs = startedAtMs + LEASE_TTL_SECONDS * 1000;
  const expiresAt = new Date(expiresAtMs).toISOString();
  const effectiveMaxResolution = capResolution(resolvedEpisode.maxResolution || '1080p', planMaxResolution);
  const resolvedDeviceName =
    typeof deviceName === 'string' && deviceName.trim()
      ? deviceName.trim()
      : `${String(platform || 'windows').toUpperCase()} Player`;

  const leaseRecord = {
    sessionId,
    userId: user?.id ?? null,
    deviceId: normalizedDeviceFp || null,
    deviceFingerprint: normalizedDeviceFp || null,
    deviceName: resolvedDeviceName,
    platform,
    profileId,
    episodeId,
    titleId: resolvedEpisode.titleId,
    titleSlug: effectiveSlug,
    episodeSlug: resolvedEpisode.episodeSlug || '',
    title: resolvedEpisode.titleName || titleMeta?.title || '',
    episodeTitle: resolvedEpisode.episodeTitle || '',
    posterUrl: resolvedEpisode.posterUrl || titleMeta?.posterUrl || null,
    positionSeconds: 0,
    durationSeconds: resolvedEpisode.durationSeconds || 0,
    isPlaying: true,
    accessToken,
    startedAt,
    startedAtMs,
    expiresAt,
    expiresAtMs,
    tokenMeta: null,
  };
  storeLiveLease(sessionId, leaseRecord);

  const rawSources = normalizeLivePlaybackSources(resolvedEpisode, episodeId, streamPatch);
  const cleanSourceId = typeof sourceId === 'string' && sourceId.trim() ? sourceId.trim() : null;

  let orderedRawSources = rawSources;
  const healthBySourceId = new Map();
  if (!cleanSourceId && rawSources.length > 1) {
    const ranked = await rankPlaybackCandidates(
      rawSources.map((src) => ({
        source: src,
        manifestUrl: src.manifestUrl,
        streamType: src.streamType || resolvedEpisode.streamType || 'hls',
        isEmbed: (src.streamType || resolvedEpisode.streamType) === 'embed',
      })),
      {
        preferredLanguage,
        headers: resolvedEpisode.headers || {},
        matchLanguageFn: matchesLiveSourceLanguage,
        enableProbe: true,
      }
    );
    orderedRawSources = ranked.map((entry) => entry.source);
    for (const entry of ranked) {
      healthBySourceId.set(entry.source.id, {
        healthScore: entry.healthScore,
        latencyMs: entry.latencyMs,
      });
    }
  } else {
    for (const src of rawSources) {
      const isEmbed = (src.streamType || resolvedEpisode.streamType) === 'embed';
      if (!isEmbed) {
        const health = getCdnOriginHealth(src.manifestUrl);
        healthBySourceId.set(src.id, {
          healthScore: health.healthScore,
          latencyMs: health.latencyMs,
        });
      }
    }
  }

  const hasCustomHeaders = Boolean(
    resolvedEpisode.headers && Object.keys(resolvedEpisode.headers).length > 0
  );

  const sources = orderedRawSources.map((src) => {
    const streamType = src.streamType || resolvedEpisode.streamType || 'hls';
    const healthMeta = healthBySourceId.get(src.id) || null;
    const optionalHealth =
      healthMeta && healthMeta.healthScore !== null
        ? {
            healthScore: healthMeta.healthScore,
            ...(healthMeta.latencyMs !== null ? { latencyMs: healthMeta.latencyMs } : {}),
          }
        : {};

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
        ...optionalHealth,
      };
    }

    if (streamType === 'embed') {
      const validatedEmbed = validateLiveDirectUrl(src.manifestUrl, { requireHttps: false, label: 'Embed' });
      const embedToken = signEmbedFrameToken({
        url: validatedEmbed,
        title: resolvedEpisode.episodeTitle || resolvedEpisode.titleName || titleMeta?.title || '',
        sessionId,
        episodeId,
      });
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
      ...optionalHealth,
    };
  });

  const sanitizedSources = sanitizePlaybackSources(sources);
  const activeSource =
    (cleanSourceId && sanitizedSources.find((src) => src.id === cleanSourceId)) ||
    selectSourceByLanguage(sanitizedSources, preferredLanguage) ||
    sanitizedSources[0];

  const matchedRawSource =
    orderedRawSources.find((src) => src.id === activeSource.id) || orderedRawSources[0] || null;
  if (activeSource.streamType === 'embed') {
    leaseRecord.tokenMeta = {
      streamType: 'embed',
      embedUrl: activeSource.directManifestUrl,
      embedTitle: resolvedEpisode.episodeTitle || resolvedEpisode.titleName || titleMeta?.title || '',
      apiPublicUrl: resolvedApiPublicUrl,
    };
  } else if (activeSource.streamType === 'mp4') {
    const isProxiedMp4 = platform === 'web' || hasCustomHeaders;
    leaseRecord.tokenMeta = isProxiedMp4
      ? {
          streamType: 'mp4',
          proxied: true,
          upstreamUrl: activeSource.directManifestUrl,
          headers: resolvedEpisode.headers || {},
          maxResolution: effectiveMaxResolution,
          apiPublicUrl: resolvedApiPublicUrl,
        }
      : null;
  } else if (matchedRawSource?.manifestUrl) {
    leaseRecord.tokenMeta = {
      streamType: 'hls',
      upstreamUrl: matchedRawSource.manifestUrl,
      headers: resolvedEpisode.headers || {},
      maxResolution: effectiveMaxResolution,
      apiPublicUrl: resolvedApiPublicUrl,
    };
  }

  let resumePositionSeconds = 0;
  if (savedProgress) {
    const pos = Number(savedProgress?.positionSeconds ?? 0);
    const dur = Number(savedProgress?.durationSeconds ?? 0);
    const completed = Boolean(savedProgress?.completed);
    resumePositionSeconds =
      !completed && pos >= 5 && (dur <= 0 || pos < dur * WATCH_COMPLETION_RATIO) ? pos : 0;
  }
  leaseRecord.positionSeconds = resumePositionSeconds;

  const isEmbedSession = activeSource.streamType === 'embed';
  const trickplaySourceUrl = !isEmbedSession
    ? matchedRawSource?.manifestUrl || activeSource.directManifestUrl || null
    : null;
  const trickplayPromise = trickplaySourceUrl
    ? getCachedTrickplayUrlAsync({
        episodeId,
        streamUrl: trickplaySourceUrl,
        apiPublicUrl: resolvedApiPublicUrl,
      }).catch(() => null)
    : Promise.resolve(null);
  const skipMarkersPromise = effectiveSlug
    ? getSkipMarkers({ titleSlug: effectiveSlug, episodeNumber: epNum }).catch(() => null)
    : Promise.resolve(null);
  let subTimer = null;
  const subtitlePromise = isEmbedSession
    ? null
    : resolveSubtitlesForEpisode({
        episode: resolvedEpisode,
        titleMeta,
        context,
        apiPublicUrl: resolvedApiPublicUrl,
      }).catch(() => []);
  const [subtitles, initialSkipMarkers, trickplayUrl] = await Promise.all([
    !subtitlePromise
      ? Promise.resolve([])
      : Promise.race([
          subtitlePromise,
          new Promise((resolve) => {
            subTimer = setTimeout(() => resolve([]), SUBTITLE_STARTUP_WAIT_MS);
          }),
        ]).finally(() => {
          if (subTimer) {
            clearTimeout(subTimer);
          }
        }),
    skipMarkersPromise,
    trickplayPromise,
  ]);

  let skipMarkers = initialSkipMarkers;
  if (!skipMarkers) {
    const titleSeoMeta =
      titleMeta?.seoMeta && typeof titleMeta.seoMeta === 'object'
        ? titleMeta.seoMeta
        : titleMeta?.seo_meta && typeof titleMeta.seo_meta === 'object'
          ? titleMeta.seo_meta
          : null;
    const autoSkipMalId =
      titleMeta?.malId ||
      titleMeta?.mal_id ||
      titleSeoMeta?.malId ||
      titleSeoMeta?.mal_id ||
      resolvedEpisode?.malId ||
      resolvedEpisode?.mal_id ||
      context?.malId ||
      null;
    const autoSkipCues = Array.isArray(resolvedEpisode?.cues)
      ? resolvedEpisode.cues
      : Array.isArray(context?.cues)
        ? context.cues
        : null;
    if (autoSkipMalId || (autoSkipCues && autoSkipCues.length >= 4)) {
      let autoSkipTimer = null;
      skipMarkers = await Promise.race([
        detectAutoSkipMarkers({
          episodeId,
          malId: autoSkipMalId,
          episodeNumber: epNum,
          durationSeconds: Number(
            resolvedEpisode?.durationSeconds ?? savedProgress?.durationSeconds ?? 0
          ),
          cues: autoSkipCues,
        }).catch(() => null),
        new Promise((resolve) => {
          autoSkipTimer = setTimeout(() => resolve(null), AUTO_SKIP_FALLBACK_TIMEOUT_MS);
          autoSkipTimer.unref?.();
        }),
      ]).finally(() => {
        if (autoSkipTimer) {
          clearTimeout(autoSkipTimer);
        }
      });
    }
  }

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
    skipMarkers,
    trickplayUrl,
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

  if (env.hasDatabaseUrl && UUID_RE.test(cleanId)) {
    const dbAssets = await query(
      `SELECT id, provider_type, provider_name, manifest_url, audio_language, headers_json
       FROM movie.media_assets
       WHERE episode_id = $1 AND status = 'ready'
       ORDER BY CASE WHEN provider_type = 'external_hls' THEN 0 ELSE 1 END, created_at DESC`,
      [cleanId]
    ).catch(() => null);
    const rows = Array.isArray(dbAssets?.rows) ? dbAssets.rows : [];
    if (rows.length > 0) {
      const cleanSourceId = typeof sourceId === 'string' && sourceId.trim() ? sourceId.trim() : null;
      const selectedAsset =
        (cleanSourceId && rows.find((row) => row.id === cleanSourceId)) ||
        selectDbAssetByLanguage(rows, preferredLanguage, 'web') ||
        rows.find((row) => row.provider_type === 'external_hls') ||
        rows[0];
      if (selectedAsset?.manifest_url && selectedAsset.provider_type !== 'widevine_cenc') {
        const headers = sanitizeUpstreamHeaders(selectedAsset.headers_json);
        const lowerPath = String(selectedAsset.manifest_url).toLowerCase().split('?')[0];
        if (lowerPath.endsWith('.mp4') || lowerPath.endsWith('.webm')) {
          const mp4Outcome = await prewarmMp4Stream({
            url: selectedAsset.manifest_url,
            headers,
          }).catch(() => ({ warmed: false, bytes: 0 }));
          return { warmed: Boolean(mp4Outcome.warmed), episodeId: cleanId, streamType: 'mp4' };
        }
        const hlsOutcome = await prewarmHlsStream({
          url: selectedAsset.manifest_url,
          headers,
          maxResolutionHeight: parseResolutionHeight(maxResolution) || 1080,
          segmentsToWarm: 1,
        }).catch(() => ({ masterHit: false, childWarmed: false, segmentsWarmed: 0 }));
        return {
          warmed: Boolean(
            hlsOutcome.masterHit || hlsOutcome.childWarmed || hlsOutcome.segmentsWarmed > 0
          ),
          episodeId: cleanId,
          streamType: 'hls',
          segmentsWarmed: hlsOutcome.segmentsWarmed,
        };
      }
      return { warmed: false, episodeId: cleanId };
    }
  }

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

export async function getLiveEpisodeSubtitles(
  episodeId,
  { apiPublicUrl = env.apiPublicUrl, titleSlug = null, context = null } = {}
) {
  if (!episodeId || typeof episodeId !== 'string') {
    throw new HttpError(400, 'episodeId is required');
  }

  const trimmedId = episodeId.trim();
  if (env.hasDatabaseUrl && UUID_RE.test(trimmedId)) {
    const dbSubs = await query(
      `SELECT id, language_code, label, format, url, is_default
       FROM movie.subtitle_tracks
       WHERE episode_id = $1
       ORDER BY is_default DESC, label ASC`,
      [trimmedId]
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

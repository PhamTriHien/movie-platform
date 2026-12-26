import crypto from 'node:crypto';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import {
  forwardWidevineLicenseRequest,
  normalizeDrmMediaAsset,
} from '../../integrations/video-provider/drm-media.provider.js';
import {
  buildProxiedHlsUrl,
  normalizeExternalHlsAsset,
  sanitizeUpstreamHeaders,
} from '../../integrations/video-provider/external-hls.provider.js';
import { canonicalTitleSlug } from '../../integrations/video-provider/multi-source.aggregator.js';
import { sanitizePlaybackSources } from '../../integrations/video-provider/source-normalizer.js';
import {
  WATCH_COMPLETION_RATIO,
  getWatchProgressByEpisode,
} from '../activity/activity.service.js';
import { hasActiveTitleRental } from '../billing/billing.service.js';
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
import {
  LEASE_TTL_SECONDS,
  acquirePlaybackLease,
  buildEpisodeLockedError,
  capResolution,
  matchesDbAssetLanguage,
  selectDbAssetByLanguage,
  sortSubtitlesByPreferredLanguage,
} from './playback-lease.js';
import { buildPlaybackCapabilities } from './playback-live.js';
import {
  signDrmToken,
  signHlsProxyToken,
  verifyDrmToken,
} from './playback-token.service.js';
import { detectAutoSkipMarkers, getSkipMarkers } from './skip-markers.service.js';
import { resolveSubtitlesForEpisode } from './subtitle.service.js';
import { getCachedTrickplayUrlAsync } from './trickplay.service.js';

const SUBTITLE_STARTUP_WAIT_MS = 250;
const AUTO_SKIP_FALLBACK_TIMEOUT_MS = 350;

let dbQueryFn = query;

export function _setPlaybackDbQueryForTests(fn) {
  dbQueryFn = typeof fn === 'function' ? fn : query;
}

export async function resolveUserEntitlement(userId) {
  const subResult = await dbQueryFn(
    `SELECT
       s.id AS subscription_id,
       p.code AS plan_code,
       p.name AS plan_name,
       p.max_concurrent_streams,
       p.max_resolution
     FROM movie.user_subscriptions s
     JOIN movie.plans p ON p.id = s.plan_id
     WHERE s.user_id = $1
       AND s.status IN ('active', 'grace_period', 'canceled')
       AND (s.current_period_end IS NULL OR s.current_period_end > now())
     ORDER BY s.current_period_end DESC NULLS LAST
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

  const freePlanResult = await dbQueryFn(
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

export async function ensureActiveDevice({ userId, deviceFingerprint, platform, deviceName }) {
  const existing = await dbQueryFn(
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

  const upserted = await dbQueryFn(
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

export async function createDbPlaybackSession({
  user,
  episodeId,
  deviceFingerprint,
  platform,
  deviceName,
  sourceId,
  profileId = 'default',
  accessToken = null,
  context = null,
  preferredLanguage = null,
  forceTakeover = false,
  apiPublicUrl = env.apiPublicUrl,
}) {
  const trimmedFingerprint = deviceFingerprint.trim();
  const resolvedApiPublicUrl = apiPublicUrl || env.apiPublicUrl;

  const epResult = await dbQueryFn(
    `SELECT
       e.id,
       e.slug AS episode_slug,
       e.title AS episode_title,
       e.title_id,
       e.episode_number,
       t.slug AS title_slug,
       t.title AS title_name,
       t.original_title,
       t.release_year,
       t.seo_meta,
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

  const assetsResult = await dbQueryFn(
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

  const cleanSourceId = typeof sourceId === 'string' && sourceId.trim() ? sourceId.trim() : null;
  let orderedRows = assetsResult.rows;
  const healthByAssetId = new Map();

  if (!cleanSourceId && assetsResult.rows.length > 1) {
    const ranked = await rankPlaybackCandidates(
      assetsResult.rows.map((row) => ({
        source: row,
        manifestUrl: row.manifest_url,
        headers: sanitizeUpstreamHeaders(row.headers_json),
        streamType: row.provider_type === 'widevine_cenc' ? 'dash' : 'hls',
        isEmbed: false,
      })),
      {
        preferredLanguage,
        matchLanguageFn: matchesDbAssetLanguage,
        enableProbe: true,
      }
    );
    orderedRows = ranked.map((entry) => entry.source);
    for (const entry of ranked) {
      healthByAssetId.set(entry.source.id, {
        healthScore: entry.healthScore,
        latencyMs: entry.latencyMs,
      });
    }
  } else {
    for (const row of assetsResult.rows) {
      const health = getCdnOriginHealth(row.manifest_url);
      healthByAssetId.set(row.id, {
        healthScore: health.healthScore,
        latencyMs: health.latencyMs,
      });
    }
  }

  const defaultAsset =
    platform === 'web'
      ? orderedRows[0]
      : orderedRows.find((row) => row.provider_type === 'widevine_cenc') || orderedRows[0];
  const preferredLangAsset =
    !cleanSourceId && preferredLanguage
      ? selectDbAssetByLanguage(orderedRows, preferredLanguage, platform)
      : null;
  const rawAsset =
    (cleanSourceId && orderedRows.find((row) => row.id === cleanSourceId)) ||
    preferredLangAsset ||
    defaultAsset;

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

  if (user && episode.title_slug && !entitlement.hasPaidSubscription) {
    hasRental = await hasActiveTitleRental(
      user.id,
      canonicalTitleSlug(episode.title_slug) || episode.title_slug,
      { accessToken }
    ).catch(() => false);
  }

  if (!isFreePreview && !entitlement.hasPaidSubscription && !hasRental) {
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

  const isDash = rawAsset.provider_type === 'widevine_cenc';
  const normalizedAsset = isDash
    ? normalizeDrmMediaAsset(rawAsset)
    : normalizeExternalHlsAsset(rawAsset);

  const effectivePlanMaxResolution = hasRental
    ? normalizedAsset.maxResolution
    : entitlement.maxResolution;
  const maxResolution = capResolution(normalizedAsset.maxResolution, effectivePlanMaxResolution);

  const dbTokenMeta = {
    streamType: isDash ? 'dash' : 'hls',
    ...(!isDash
      ? {
          upstreamUrl: normalizedAsset.manifestUrl,
          headers: normalizedAsset.headers || {},
          maxResolution,
        }
      : {}),
    ...(normalizedAsset.drmProtected && normalizedAsset.drmLicenseUrl
      ? {
          drmLicenseUrl: normalizedAsset.drmLicenseUrl,
          drmHeaders: normalizedAsset.headers || {},
          drmKeyId: normalizedAsset.drmKeyId ?? null,
        }
      : {}),
    apiPublicUrl: resolvedApiPublicUrl,
  };

  let sessionId = crypto.randomUUID();
  let expiresAt = new Date(Date.now() + LEASE_TTL_SECONDS * 1000).toISOString();
  let resumePositionSeconds = 0;

  if (user) {
    const deviceId = await ensureActiveDevice({
      userId: user.id,
      deviceFingerprint: trimmedFingerprint,
      platform,
      deviceName,
    });

    const lease = await acquirePlaybackLease({
      userId: user.id,
      deviceId,
      deviceName,
      platform,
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
      forceTakeover: Boolean(forceTakeover),
      tokenMeta: dbTokenMeta,
      sessionId,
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

  const subtitlesResult = await dbQueryFn(
    `SELECT id, language_code, label, format, url, is_default
     FROM movie.subtitle_tracks
     WHERE episode_id = $1
     ORDER BY is_default DESC, label ASC`,
    [episodeId]
  );

  let subtitles = subtitlesResult.rows.map((row) => ({
    id: row.id,
    languageCode: row.language_code,
    label: row.label,
    format: row.format,
    url: row.url,
    isDefault: Boolean(row.is_default),
  }));

  const seoMeta =
    episode.seo_meta && typeof episode.seo_meta === 'object' ? episode.seo_meta : null;

  if (subtitles.length === 0) {
    const dbEpisodeForSubtitles = {
      id: episode.id,
      episodeNumber: epNum,
      episodeSlug: episode.episode_slug || '',
      episodeTitle: episode.episode_title || '',
      titleId: episode.title_id,
      titleSlug: episode.title_slug || '',
      titleName: episode.title_name || '',
      titleType: episode.title_type || 'movie',
      manifestUrl: !isDash ? normalizedAsset.manifestUrl : null,
      headers: normalizedAsset.headers || {},
    };
    const dbTitleMeta = {
      title: episode.title_name || '',
      originalTitle: episode.original_title || null,
      releaseYear: episode.release_year ?? null,
      type: episode.title_type || 'movie',
      slug: episode.title_slug || '',
      imdbId: seoMeta?.imdbId || seoMeta?.imdb_id || null,
    };
    let subTimer = null;
    const fallbackSubtitles = await Promise.race([
      resolveSubtitlesForEpisode({
        episode: dbEpisodeForSubtitles,
        titleMeta: dbTitleMeta,
        context,
        apiPublicUrl: resolvedApiPublicUrl,
      }).catch(() => []),
      new Promise((resolve) => {
        subTimer = setTimeout(() => resolve([]), SUBTITLE_STARTUP_WAIT_MS);
      }),
    ]).finally(() => {
      if (subTimer) {
        clearTimeout(subTimer);
      }
    });
    if (Array.isArray(fallbackSubtitles) && fallbackSubtitles.length > 0) {
      subtitles = fallbackSubtitles;
    }
  }

  subtitles = sortSubtitlesByPreferredLanguage(subtitles, preferredLanguage);

  const sources = orderedRows.map((row) => {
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
    const healthMeta = healthByAssetId.get(row.id) || null;
    return {
      id: normalizedRow.id,
      label: serverName,
      serverName,
      streamType: rowIsDash ? 'dash' : 'hls',
      isEmbed: false,
      manifestUrl: rowManifestUrl,
      directManifestUrl: isCappedFreeHls ? rowManifestUrl : normalizedRow.manifestUrl,
      isDefault: normalizedRow.id === defaultAsset.id,
      ...(healthMeta && healthMeta.healthScore !== null
        ? {
            healthScore: healthMeta.healthScore,
            ...(healthMeta.latencyMs !== null ? { latencyMs: healthMeta.latencyMs } : {}),
          }
        : {}),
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

  const dbSkipMarkers =
    episode.intro_start_seconds != null ||
    episode.intro_end_seconds != null ||
    episode.outro_start_seconds != null
      ? {
          introStartSeconds: episode.intro_start_seconds ?? null,
          introEndSeconds: episode.intro_end_seconds ?? null,
          outroStartSeconds: episode.outro_start_seconds ?? null,
          source: 'admin',
        }
      : null;
  let skipMarkers =
    dbSkipMarkers ||
    (episode.title_slug
      ? await getSkipMarkers({
          titleSlug: episode.title_slug,
          episodeNumber: epNum,
        }).catch(() => null)
      : null);

  if (!skipMarkers) {
    const autoSkipMalId = seoMeta?.malId || seoMeta?.mal_id || context?.malId || null;
    const autoSkipCues = Array.isArray(context?.cues) ? context.cues : null;
    if (autoSkipMalId || (autoSkipCues && autoSkipCues.length >= 4)) {
      let autoSkipTimer = null;
      skipMarkers = await Promise.race([
        detectAutoSkipMarkers({
          episodeId,
          malId: autoSkipMalId,
          episodeNumber: epNum,
          durationSeconds: Number(episode.duration_seconds ?? 0),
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

  const trickplayUrl =
    !isDash && normalizedAsset?.manifestUrl
      ? await getCachedTrickplayUrlAsync({
          episodeId,
          streamUrl: normalizedAsset.manifestUrl,
          apiPublicUrl: resolvedApiPublicUrl,
        })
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
    trickplayUrl,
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

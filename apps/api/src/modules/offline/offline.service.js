import crypto from 'node:crypto';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query, withTransaction } from '../../database/db.js';
import { buildProxiedHlsUrl } from '../../integrations/video-provider/external-hls.provider.js';
import { resolveAnyLiveEpisodeByIdAsync } from '../../integrations/video-provider/multi-source.aggregator.js';
import { getUserSubscriptionStatus } from '../billing/billing.service.js';
import {
  AD_REWARD_COINS,
  AD_REWARD_MIN_WATCH_SECONDS,
  EPISODE_UNLOCK_COST_COINS,
  FREE_EPISODE_LIMIT,
  getWalletBalance,
  hasUnlockedEpisode,
} from '../coins/coins.service.js';
import { normalizeLivePlaybackSources } from '../playback/playback.service.js';
import { signDrmToken, signHlsProxyToken } from '../playback/playback-token.service.js';

const OFFLINE_PLATFORMS = new Set(['android', 'windows', 'macos', 'linux']);
const OFFLINE_DRM_MODES = new Set(['widevine_offline', 'desktop_aes256']);
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const OFFLINE_LIVE_TTL_MS = 7 * 24 * 60 * 60 * 1000;

function buildAssetUrls({ userId, episodeId, asset, downloadId }) {
  if (!asset) {
    return { manifestUrl: '', drmLicenseUrl: null, drmToken: null };
  }

  const isDash = asset.provider_type === 'widevine_cenc';
  const manifestUrl = isDash
    ? asset.manifest_url
    : buildProxiedHlsUrl({
        apiPublicUrl: env.apiPublicUrl,
        token: signHlsProxyToken({
          url: asset.manifest_url,
          headers: asset.headers_json || {},
          sessionId: downloadId,
          episodeId,
        }),
      });

  let drmLicenseUrl = null;
  let drmToken = null;
  if (asset.drm_protected && asset.drm_license_url) {
    drmLicenseUrl = `${env.apiPublicUrl}/v1/playback/drm/license`;
    drmToken = signDrmToken({
      licenseUrl: asset.drm_license_url,
      headers: asset.headers_json || {},
      sessionId: downloadId,
      episodeId,
      userId,
      drmKeyId: asset.drm_key_id || null,
    });
  }

  return { manifestUrl, drmLicenseUrl, drmToken };
}

export function resolveOfflineStreamType(row) {
  if (row.provider_type === 'widevine_cenc') {
    return 'dash';
  }
  const rawUrl = typeof row.manifest_url === 'string' ? row.manifest_url.trim() : '';
  if (rawUrl) {
    let pathname = rawUrl.split('?')[0].toLowerCase();
    try {
      pathname = new URL(rawUrl).pathname.toLowerCase();
    } catch {
      // Fall back to query-stripped string when manifest_url is relative
    }
    if (pathname.endsWith('.mp4')) {
      return 'mp4';
    }
  }
  return 'hls';
}

function mapOfflineRow(row, userId) {
  const asset = row.manifest_url
    ? {
        provider_type: row.provider_type,
        manifest_url: row.manifest_url,
        drm_protected: row.drm_protected,
        drm_license_url: row.drm_license_url,
        drm_key_id: row.drm_key_id,
        headers_json: row.headers_json,
      }
    : null;

  const urls =
    row.status === 'active'
      ? buildAssetUrls({ userId, episodeId: row.episode_id, asset, downloadId: row.id })
      : { manifestUrl: '', drmLicenseUrl: null, drmToken: null };

  return {
    id: row.id,
    episodeId: row.episode_id,
    deviceId: row.device_id,
    drmMode: row.drm_mode,
    streamType: resolveOfflineStreamType(row),
    licenseExpiresAt:
      row.license_expires_at instanceof Date
        ? row.license_expires_at.toISOString()
        : row.license_expires_at,
    status: row.status,
    manifestUrl: urls.manifestUrl,
    drmLicenseUrl: urls.drmLicenseUrl,
    drmToken: urls.drmToken,
    createdAt: row.created_at instanceof Date ? row.created_at.toISOString() : row.created_at,
  };
}

export async function authorizeOfflineDownload({
  userId,
  accessToken = null,
  episodeId,
  titleSlug = null,
  deviceFingerprint,
  platform,
  deviceName,
  drmMode,
}) {
  const normalizedEpisodeId = typeof episodeId === 'string' ? episodeId.trim() : '';
  const normalizedFingerprint = typeof deviceFingerprint === 'string' ? deviceFingerprint.trim() : '';
  const normalizedPlatform = typeof platform === 'string' ? platform.trim() : '';
  const resolvedDeviceName =
    typeof deviceName === 'string' && deviceName.trim()
      ? deviceName.trim()
      : `${normalizedPlatform.toUpperCase()} Offline Device`;
  const normalizedDrmMode = typeof drmMode === 'string' ? drmMode.trim() : '';

  if (!UUID_RE.test(normalizedEpisodeId)) {
    throw new HttpError(400, 'Valid episodeId is required');
  }
  if (normalizedFingerprint.length < 4) {
    throw new HttpError(400, 'deviceFingerprint must be at least 4 characters');
  }
  if (!OFFLINE_PLATFORMS.has(normalizedPlatform)) {
    throw new HttpError(400, 'Offline download is not supported on this platform');
  }
  if (!OFFLINE_DRM_MODES.has(normalizedDrmMode)) {
    throw new HttpError(400, 'Invalid drmMode');
  }

  if (!env.hasDatabaseUrl) {
    const liveEpisode = await resolveAnyLiveEpisodeByIdAsync(normalizedEpisodeId, { titleSlug });
    if (!liveEpisode) {
      throw new HttpError(404, 'Episode not found');
    }

    let hasPaidOffline = false;
    if (userId) {
      const sub = await getUserSubscriptionStatus(userId, { accessToken }).catch(() => null);
      if (!sub?.active || !sub?.plan?.allowOfflineDownload || (sub?.plan?.maxOfflineDownloads ?? 0) <= 0) {
        throw new HttpError(403, 'Active subscription with offline download support is required', 'Forbidden');
      }
      hasPaidOffline = true;
    }

    const epNum = liveEpisode.episodeNumber ?? 1;
    const effectiveTitleSlug =
      liveEpisode.titleSlug || (typeof titleSlug === 'string' && titleSlug.trim() ? titleSlug.trim() : null);
    const isFreePreview =
      liveEpisode.isFreePreview !== undefined
        ? Boolean(liveEpisode.isFreePreview)
        : liveEpisode.titleType === 'movie' || epNum <= FREE_EPISODE_LIMIT;

    if (!isFreePreview && !hasPaidOffline) {
      const unlockedByCoins = await hasUnlockedEpisode({
        userId: userId ?? null,
        deviceFingerprint: normalizedFingerprint,
        episodeId: normalizedEpisodeId,
        titleSlug: effectiveTitleSlug,
        episodeNumber: epNum,
        accessToken,
      });
      if (!unlockedByCoins) {
        const currentBalance = await getWalletBalance({
          userId: userId ?? null,
          deviceFingerprint: normalizedFingerprint,
          accessToken,
        }).catch(() => 0);
        throw new HttpError(
          402,
          `Tập ${epNum} yêu cầu gói Premium hoặc mở khóa bằng ${EPISODE_UNLOCK_COST_COINS} Xu`,
          'Payment Required',
          {
            code: 'EPISODE_LOCKED',
            episodeId: normalizedEpisodeId,
            episodeNumber: epNum,
            freeEpisodeLimit: FREE_EPISODE_LIMIT,
            requiredCoins: EPISODE_UNLOCK_COST_COINS,
            currentBalance,
            adRewardCoins: AD_REWARD_COINS,
            adMinWatchSeconds: AD_REWARD_MIN_WATCH_SECONDS,
          }
        );
      }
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

    const candidateSources = normalizeLivePlaybackSources(
      resolvedEpisode,
      normalizedEpisodeId,
      streamPatch
    );

    const downloadableSource =
      candidateSources.find((src) => src.streamType === 'hls' || src.streamType === 'mp4') || null;

    if (!downloadableSource) {
      throw new HttpError(
        422,
        'Offline download is not supported for embed-only media streams',
        'Unprocessable Entity'
      );
    }

    const downloadId = crypto.randomUUID();
    let manifestUrl;
    if (downloadableSource.streamType === 'mp4') {
      let parsed;
      try {
        parsed = new URL(String(downloadableSource.manifestUrl || '').trim());
      } catch {
        throw new HttpError(502, 'Invalid MP4 stream URL', 'Bad Gateway');
      }
      if (parsed.protocol !== 'https:') {
        throw new HttpError(502, 'MP4 stream URL must use HTTPS', 'Bad Gateway');
      }
      manifestUrl = parsed.toString();
    } else {
      const token = signHlsProxyToken({
        url: downloadableSource.manifestUrl,
        headers: resolvedEpisode.headers || {},
        sessionId: downloadId,
        episodeId: normalizedEpisodeId,
      });
      manifestUrl = buildProxiedHlsUrl({
        apiPublicUrl: env.apiPublicUrl,
        token,
      });
    }

    return {
      id: downloadId,
      episodeId: normalizedEpisodeId,
      deviceId: crypto.randomUUID(),
      drmMode: normalizedDrmMode,
      streamType: downloadableSource.streamType || 'hls',
      licenseExpiresAt: new Date(Date.now() + OFFLINE_LIVE_TTL_MS).toISOString(),
      status: 'active',
      manifestUrl,
      drmLicenseUrl: null,
      drmToken: null,
      createdAt: new Date().toISOString(),
    };
  }

  if (!userId) {
    throw new HttpError(401, 'Authentication required', 'Unauthorized');
  }

  return withTransaction(async (client) => {
    const subResult = await client.query(
      `SELECT
         s.current_period_end,
         p.allow_offline_download,
         p.max_offline_downloads
       FROM movie.user_subscriptions s
       JOIN movie.plans p ON p.id = s.plan_id
       WHERE s.user_id = $1
         AND s.status IN ('active', 'grace_period', 'canceled')
         AND (s.current_period_end IS NULL OR s.current_period_end > now())
       ORDER BY s.current_period_end DESC NULLS LAST
       LIMIT 1`,
      [userId]
    );

    const sub = subResult.rows[0];
    if (!sub || !sub.allow_offline_download || sub.max_offline_downloads <= 0) {
      throw new HttpError(403, 'Active subscription with offline download support is required', 'Forbidden');
    }

    const epResult = await client.query(
      `SELECT e.id
       FROM movie.episodes e
       JOIN movie.titles t ON t.id = e.title_id
       WHERE e.id = $1 AND e.status = 'published' AND t.status = 'published'`,
      [normalizedEpisodeId]
    );
    if (epResult.rowCount === 0) {
      throw new HttpError(404, 'Episode not found');
    }

    const assetResult = await client.query(
      `SELECT
         provider_type, manifest_url, drm_protected, drm_license_url, drm_key_id, headers_json
       FROM movie.media_assets
       WHERE episode_id = $1 AND status = 'ready'
       ORDER BY
         CASE WHEN provider_type = 'widevine_cenc' THEN 0 ELSE 1 END,
         created_at DESC
       LIMIT 1`,
      [normalizedEpisodeId]
    );
    const asset = assetResult.rows[0];
    if (!asset) {
      throw new HttpError(404, 'No playable asset available for offline download');
    }

    const existingDevice = await client.query(
      `SELECT id, revoked_at
       FROM movie.user_devices
       WHERE user_id = $1 AND device_fingerprint = $2`,
      [userId, normalizedFingerprint]
    );
    if (existingDevice.rowCount > 0 && existingDevice.rows[0].revoked_at !== null) {
      throw new HttpError(403, 'Device has been revoked', 'Forbidden');
    }

    const deviceResult = await client.query(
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
      [userId, normalizedFingerprint, normalizedPlatform, resolvedDeviceName]
    );
    const deviceId = deviceResult.rows[0].id;

    const countResult = await client.query(
      `SELECT count(*)::int AS active_count
       FROM movie.offline_downloads
       WHERE user_id = $1
         AND status = 'active'
         AND license_expires_at > now()
         AND NOT (device_id = $2 AND episode_id = $3)`,
      [userId, deviceId, normalizedEpisodeId]
    );

    if ((countResult.rows[0]?.active_count ?? 0) >= sub.max_offline_downloads) {
      throw new HttpError(
        429,
        `Offline download limit (${sub.max_offline_downloads}) reached`,
        'Too Many Requests'
      );
    }

    const sevenDaysMs = 7 * 24 * 60 * 60 * 1000;
    const sevenDaysFromNow = new Date(Date.now() + sevenDaysMs);
    const subEnd = sub.current_period_end ? new Date(sub.current_period_end) : null;
    const licenseExpiresAt =
      subEnd && !Number.isNaN(subEnd.getTime()) && subEnd < sevenDaysFromNow
        ? subEnd
        : sevenDaysFromNow;

    const downloadResult = await client.query(
      `INSERT INTO movie.offline_downloads (
         user_id, device_id, episode_id, drm_mode, license_expires_at, status
       )
       VALUES ($1, $2, $3, $4, $5, 'active')
       ON CONFLICT (user_id, device_id, episode_id)
       DO UPDATE SET
         drm_mode = EXCLUDED.drm_mode,
         license_expires_at = EXCLUDED.license_expires_at,
         status = 'active'
       RETURNING id, episode_id, device_id, drm_mode, license_expires_at, status, created_at`,
      [userId, deviceId, normalizedEpisodeId, normalizedDrmMode, licenseExpiresAt.toISOString()]
    );

    const downloadRow = downloadResult.rows[0];
    return mapOfflineRow(
      {
        ...downloadRow,
        ...asset,
      },
      userId
    );
  });
}

export async function listOfflineDownloads(userId) {
  if (!env.hasDatabaseUrl) {
    return [];
  }

  if (!userId) {
    throw new HttpError(401, 'Authentication required', 'Unauthorized');
  }

  const result = await query(
    `SELECT
       od.id,
       od.episode_id,
       od.device_id,
       od.drm_mode,
       od.license_expires_at,
       od.status,
       od.created_at,
       ma.provider_type,
       ma.manifest_url,
       ma.drm_protected,
       ma.drm_license_url,
       ma.drm_key_id,
       ma.headers_json
     FROM movie.offline_downloads od
     LEFT JOIN LATERAL (
       SELECT
         provider_type, manifest_url, drm_protected, drm_license_url, drm_key_id, headers_json
       FROM movie.media_assets
       WHERE episode_id = od.episode_id AND status = 'ready'
       ORDER BY
         CASE WHEN provider_type = 'widevine_cenc' THEN 0 ELSE 1 END,
         created_at DESC
       LIMIT 1
     ) ma ON true
     WHERE od.user_id = $1
     ORDER BY od.created_at DESC`,
    [userId]
  );

  return result.rows.map((row) => mapOfflineRow(row, userId));
}

export async function revokeOfflineDownload({ userId, downloadId }) {
  if (!UUID_RE.test(downloadId)) {
    throw new HttpError(400, 'Invalid downloadId');
  }

  if (!env.hasDatabaseUrl) {
    return { revoked: true };
  }

  if (!userId) {
    throw new HttpError(401, 'Authentication required', 'Unauthorized');
  }

  const result = await query(
    `UPDATE movie.offline_downloads
     SET status = 'revoked'
     WHERE id = $1 AND user_id = $2
     RETURNING id`,
    [downloadId, userId]
  );

  if (result.rowCount === 0) {
    throw new HttpError(404, 'Offline download record not found');
  }

  return { revoked: true };
}

import crypto from 'node:crypto';
import * as redis from '../../cache/redis.js';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query, withTransaction } from '../../database/db.js';
import { buildProxiedHlsUrl } from '../../integrations/video-provider/external-hls.provider.js';
import {
  WATCH_COMPLETION_RATIO,
  upsertWatchProgress,
} from '../activity/activity.service.js';
import {
  AD_REWARD_COINS,
  AD_REWARD_MIN_WATCH_SECONDS,
  EPISODE_UNLOCK_COST_COINS,
  FREE_EPISODE_LIMIT,
} from '../coins/coins.service.js';
import {
  getDrmTokenTtlSeconds,
  getEmbedFrameTokenTtlSeconds,
  getHlsProxyTokenTtlSeconds,
  signDrmToken,
  signEmbedFrameToken,
  signHlsProxyToken,
} from './playback-token.service.js';

export const LEASE_TTL_SECONDS = 120;
const MAX_LIVE_LEASES = 2000;
const RESOLUTION_ORDER = {
  '480p': 1,
  '720p': 2,
  '1080p': 3,
  '2160p': 4,
};

export const liveLeases = new Map();
export const dbLeaseMetadata = new Map();

function pruneExpiredMapEntries(map, nowMs = Date.now()) {
  for (const [key, lease] of map.entries()) {
    if (lease.expiresAtMs <= nowMs) {
      map.delete(key);
    }
  }
}

export function pruneExpiredLiveLeases(nowMs = Date.now()) {
  pruneExpiredMapEntries(liveLeases, nowMs);
  pruneExpiredMapEntries(dbLeaseMetadata, nowMs);
}

export function storeBoundedLeaseMap(map, sessionId, leaseRecord) {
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

export function storeLiveLease(sessionId, leaseRecord) {
  storeBoundedLeaseMap(liveLeases, sessionId, leaseRecord);
}

export function getPlaybackHealthDiagnostics() {
  pruneExpiredLiveLeases();
  return {
    activeLiveLeases: liveLeases.size,
    trackedDbLeases: dbLeaseMetadata.size,
  };
}

export function formatActiveSession(record) {
  if (!record || typeof record !== 'object') {
    return null;
  }
  const platform =
    typeof record.platform === 'string' && record.platform.trim() ? record.platform.trim() : null;
  const resolvedName =
    typeof record.deviceName === 'string' && record.deviceName.trim()
      ? record.deviceName.trim()
      : platform
        ? `${platform.toUpperCase()} Player`
        : 'Unknown Device';
  const expiresAt =
    typeof record.expiresAt === 'string'
      ? record.expiresAt
      : record.expiresAt instanceof Date
        ? record.expiresAt.toISOString()
        : typeof record.expiresAtMs === 'number'
          ? new Date(record.expiresAtMs).toISOString()
          : null;
  const startedAt =
    typeof record.startedAt === 'string'
      ? record.startedAt
      : record.startedAt instanceof Date
        ? record.startedAt.toISOString()
        : typeof record.startedAtMs === 'number'
          ? new Date(record.startedAtMs).toISOString()
          : null;
  const positionSeconds = Number.isFinite(Number(record.positionSeconds))
    ? Math.max(0, Math.round(Number(record.positionSeconds)))
    : 0;
  const durationSeconds = Number.isFinite(Number(record.durationSeconds))
    ? Math.max(0, Math.round(Number(record.durationSeconds)))
    : 0;
  const isPlaying = typeof record.isPlaying === 'boolean' ? record.isPlaying : true;
  return {
    sessionId: record.sessionId,
    deviceId: record.deviceId ?? record.deviceFingerprint ?? null,
    deviceName: resolvedName,
    platform,
    episodeId: record.episodeId ?? null,
    titleSlug: record.titleSlug || '',
    title: record.title || '',
    episodeTitle: record.episodeTitle || '',
    positionSeconds,
    durationSeconds,
    isPlaying,
    startedAt,
    expiresAt,
  };
}

export function buildRefreshedTokens({
  sessionId,
  episodeId,
  userId = null,
  tokenMeta = null,
  apiPublicUrl = env.apiPublicUrl,
}) {
  if (!tokenMeta || !env.playbackSigningSecret) {
    return null;
  }
  const base = String(apiPublicUrl || tokenMeta.apiPublicUrl || env.apiPublicUrl || '').replace(
    /\/+$/,
    ''
  );
  const nowSec = Math.floor(Date.now() / 1000);
  let earliestExpSec = Infinity;
  const refreshed = {};

  if (
    (tokenMeta.streamType === 'hls' || (tokenMeta.streamType === 'mp4' && tokenMeta.proxied)) &&
    typeof tokenMeta.upstreamUrl === 'string' &&
    tokenMeta.upstreamUrl.trim()
  ) {
    const ttlSec = getHlsProxyTokenTtlSeconds();
    const token = signHlsProxyToken(
      {
        url: tokenMeta.upstreamUrl,
        headers: tokenMeta.headers || {},
        sessionId,
        episodeId,
        maxResolution: tokenMeta.maxResolution ?? null,
      },
      { ttlSeconds: ttlSec }
    );
    refreshed.streamUrl = buildProxiedHlsUrl({ apiPublicUrl: base, token });
    earliestExpSec = Math.min(earliestExpSec, nowSec + ttlSec);
  }

  if (
    tokenMeta.streamType === 'embed' &&
    typeof tokenMeta.embedUrl === 'string' &&
    tokenMeta.embedUrl.trim()
  ) {
    const ttlSec = getEmbedFrameTokenTtlSeconds();
    const embedToken = signEmbedFrameToken(
      {
        url: tokenMeta.embedUrl,
        title: tokenMeta.embedTitle || '',
        sessionId,
        episodeId,
      },
      { ttlSeconds: ttlSec }
    );
    refreshed.embedUrl = `${base}/v1/playback/embed-frame?token=${encodeURIComponent(embedToken)}`;
    earliestExpSec = Math.min(earliestExpSec, nowSec + ttlSec);
  }

  if (typeof tokenMeta.drmLicenseUrl === 'string' && tokenMeta.drmLicenseUrl.trim()) {
    const ttlSec = getDrmTokenTtlSeconds();
    refreshed.drmLicenseToken = signDrmToken(
      {
        licenseUrl: tokenMeta.drmLicenseUrl,
        headers: tokenMeta.drmHeaders || {},
        sessionId,
        episodeId,
        userId,
        drmKeyId: tokenMeta.drmKeyId ?? null,
      },
      { ttlSeconds: ttlSec }
    );
    earliestExpSec = Math.min(earliestExpSec, nowSec + ttlSec);
  }

  if (Object.keys(refreshed).length === 0) {
    return null;
  }
  refreshed.expiresAt = new Date(earliestExpSec * 1000).toISOString();
  return refreshed;
}

export function capResolution(assetMax, planMax) {
  const assetRank = RESOLUTION_ORDER[assetMax] ?? 3;
  const planRank = RESOLUTION_ORDER[planMax] ?? 2;
  return assetRank <= planRank ? assetMax : planMax;
}

export function assertLeaseOwnership(ownerUserId, user) {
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

export function validateLiveDirectUrl(rawUrl, { requireHttps = false, label = 'media' } = {}) {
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

export function buildEpisodeLockedError({ episodeId, episodeNumber, currentBalance }) {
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

export function matchesLiveSourceLanguage(src, preferredLanguage) {
  const pref = typeof preferredLanguage === 'string' ? preferredLanguage.trim().toLowerCase() : '';
  if (!pref || !src) return false;
  const text = `${src?.label || ''} ${src?.serverName || ''}`.toLowerCase();
  if (pref === 'vi' || pref === 'vietsub' || pref === 'sub') {
    return text.includes('vietsub') || text.includes('phụ đề');
  }
  if (pref === 'lt' || pref === 'dub' || pref === 'long-tieng') {
    return text.includes('lồng tiếng') || text.includes('dub');
  }
  if (pref === 'tm' || pref === 'thuyet-minh') {
    return text.includes('thuyết minh');
  }
  return text.includes(pref);
}

export function selectSourceByLanguage(sources, preferredLanguage) {
  if (!Array.isArray(sources) || sources.length === 0) return null;
  const pref = typeof preferredLanguage === 'string' ? preferredLanguage.trim().toLowerCase() : '';
  if (!pref) return null;
  return sources.find((src) => matchesLiveSourceLanguage(src, pref)) || null;
}

export function normalizePreferredLangCode(preferredLanguage) {
  const pref = typeof preferredLanguage === 'string' ? preferredLanguage.trim().toLowerCase() : '';
  if (!pref) return '';
  if (
    pref === 'vietsub' ||
    pref === 'sub' ||
    pref === 'thuyet-minh' ||
    pref === 'tm' ||
    pref === 'long-tieng' ||
    pref === 'lt'
  ) {
    return 'vi';
  }
  return pref.split(/[-_]/)[0];
}

export function matchesDbAssetLanguage(row, preferredLanguage) {
  const pref = typeof preferredLanguage === 'string' ? preferredLanguage.trim().toLowerCase() : '';
  if (!pref || !row) return false;
  const langCode = normalizePreferredLangCode(pref);
  const audioLang = String(row?.audio_language || '').trim().toLowerCase();
  const providerText = String(row?.provider_name || '').trim().toLowerCase();
  if (pref === 'lt' || pref === 'dub' || pref === 'long-tieng') {
    return providerText.includes('lồng tiếng') || providerText.includes('dub');
  }
  if (pref === 'tm' || pref === 'thuyet-minh') {
    return providerText.includes('thuyết minh');
  }
  if (pref === 'vietsub' || pref === 'sub') {
    return (
      providerText.includes('vietsub') ||
      providerText.includes('phụ đề') ||
      audioLang === 'vi' ||
      audioLang.startsWith('vi-')
    );
  }
  return (
    audioLang === pref ||
    audioLang === langCode ||
    audioLang.startsWith(`${langCode}-`) ||
    audioLang.startsWith(`${langCode}_`) ||
    providerText.includes(pref)
  );
}

export function selectDbAssetByLanguage(rows, preferredLanguage, platform) {
  if (!Array.isArray(rows) || rows.length === 0) return null;
  const pref = typeof preferredLanguage === 'string' ? preferredLanguage.trim().toLowerCase() : '';
  if (!pref) return null;
  const matching = rows.filter((row) => matchesDbAssetLanguage(row, pref));
  if (matching.length === 0) return null;
  if (platform !== 'web') {
    return matching.find((row) => row.provider_type === 'widevine_cenc') || matching[0];
  }
  return matching[0];
}

export function sortSubtitlesByPreferredLanguage(subtitles, preferredLanguage) {
  if (!Array.isArray(subtitles) || subtitles.length <= 1) {
    return Array.isArray(subtitles) ? subtitles : [];
  }
  const langCode = normalizePreferredLangCode(preferredLanguage);
  if (!langCode) {
    return subtitles;
  }
  const scoreTrack = (track) => {
    const code = String(track?.languageCode || '').trim().toLowerCase();
    const label = String(track?.label || '').trim().toLowerCase();
    if (code === langCode || code.startsWith(`${langCode}-`) || code.startsWith(`${langCode}_`)) {
      return 2;
    }
    if (langCode === 'vi' && (label.includes('việt') || label.includes('vietsub'))) {
      return 2;
    }
    return track?.isDefault ? 1 : 0;
  };
  return subtitles
    .map((track, idx) => ({ track, idx, score: scoreTrack(track) }))
    .sort((a, b) => (b.score !== a.score ? b.score - a.score : a.idx - b.idx))
    .map((entry) => entry.track);
}

export async function acquirePlaybackLease({
  userId,
  deviceId,
  deviceName = null,
  platform = null,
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
  forceTakeover = false,
  tokenMeta = null,
  sessionId: providedSessionId = null,
}) {
  const sessionId = providedSessionId || crypto.randomUUID();
  const startedAtMs = Date.now();
  const startedAt = new Date(startedAtMs).toISOString();
  const expiresAtDate = new Date(startedAtMs + LEASE_TTL_SECONDS * 1000);
  const expiresAt = expiresAtDate.toISOString();
  const resolvedDeviceName =
    typeof deviceName === 'string' && deviceName.trim()
      ? deviceName.trim()
      : platform
        ? `${String(platform).toUpperCase()} Player`
        : 'Unknown Device';

  storeBoundedLeaseMap(dbLeaseMetadata, sessionId, {
    sessionId,
    userId,
    deviceId,
    deviceName: resolvedDeviceName,
    platform,
    episodeId,
    titleId,
    profileId,
    titleSlug,
    episodeSlug,
    title,
    episodeTitle,
    posterUrl,
    positionSeconds: 0,
    durationSeconds,
    isPlaying: true,
    startedAt,
    startedAtMs,
    expiresAt,
    expiresAtMs: expiresAtDate.getTime(),
    tokenMeta,
  });

  if (redis.isConfigured()) {
    try {
      const result = await redis.acquireLease({
        userId,
        deviceId,
        sessionId,
        maxConcurrentStreams,
        ttlSeconds: LEASE_TTL_SECONDS,
        forceTakeover: Boolean(forceTakeover),
        sessionPayload: {
          sessionId,
          userId,
          deviceId,
          deviceName: resolvedDeviceName,
          platform,
          episodeId,
          titleId,
          profileId,
          titleSlug,
          episodeSlug,
          title,
          episodeTitle,
          posterUrl,
          positionSeconds: 0,
          durationSeconds,
          isPlaying: true,
          startedAt,
          expiresAt,
          tokenMeta,
        },
      });
      if (result) {
        if (!result.acquired) {
          dbLeaseMetadata.delete(sessionId);
          const rawActive = await redis.listActiveLeases(userId).catch(() => []);
          const activeSessions = rawActive.map(formatActiveSession).filter(Boolean);
          throw new HttpError(
            429,
            `Concurrent stream limit (${maxConcurrentStreams}) reached`,
            'Too Many Requests',
            { code: 'CONCURRENT_STREAM_LIMIT', maxConcurrentStreams, activeSessions }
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

    const activeResult = await client.query(
      `SELECT
         pl.session_id,
         pl.device_id,
         pl.episode_id,
         pl.expires_at,
         pl.updated_at,
         ud.device_name,
         ud.platform,
         e.title AS episode_title,
         t.slug AS title_slug,
         t.title AS title_name
       FROM movie.playback_leases pl
       LEFT JOIN movie.user_devices ud ON ud.id = pl.device_id
       LEFT JOIN movie.episodes e ON e.id = pl.episode_id
       LEFT JOIN movie.titles t ON t.id = e.title_id
       WHERE pl.user_id = $1 AND pl.expires_at > now()
       ORDER BY pl.updated_at ASC, pl.expires_at ASC`,
      [userId]
    );

    const activeRows = activeResult.rows || [];
    if (activeRows.length >= maxConcurrentStreams) {
      if (forceTakeover) {
        const toEvictCount = (activeRows.length - maxConcurrentStreams) + 1;
        const evictIds = activeRows.slice(0, toEvictCount).map((row) => row.session_id);
        if (evictIds.length > 0) {
          await client.query(
            `DELETE FROM movie.playback_leases WHERE session_id = ANY($1::uuid[])`,
            [evictIds]
          );
          for (const evictedId of evictIds) {
            dbLeaseMetadata.delete(evictedId);
          }
        }
      } else {
        dbLeaseMetadata.delete(sessionId);
        const activeSessions = activeRows.map((row) => {
          const cachedMeta = dbLeaseMetadata.get(row.session_id);
          return formatActiveSession({
            sessionId: row.session_id,
            deviceId: row.device_id,
            deviceName: row.device_name || cachedMeta?.deviceName,
            platform: row.platform || cachedMeta?.platform,
            episodeId: row.episode_id,
            titleSlug: row.title_slug || cachedMeta?.titleSlug || '',
            title: row.title_name || cachedMeta?.title || '',
            episodeTitle: row.episode_title || cachedMeta?.episodeTitle || '',
            startedAt: cachedMeta?.startedAt || row.updated_at,
            expiresAt: row.expires_at,
          });
        });
        throw new HttpError(
          429,
          `Concurrent stream limit (${maxConcurrentStreams}) reached`,
          'Too Many Requests',
          { code: 'CONCURRENT_STREAM_LIMIT', maxConcurrentStreams, activeSessions }
        );
      }
    }

    await client.query(
      `INSERT INTO movie.playback_leases (session_id, user_id, device_id, episode_id, expires_at, updated_at)
       VALUES ($1, $2, $3, $4, $5, now())`,
      [sessionId, userId, deviceId, episodeId, expiresAt]
    );
  });

  return { sessionId, expiresAt };
}

export async function renewPlaybackSession({
  user,
  sessionId,
  positionSeconds,
  durationSeconds,
  isPlaying,
  accessToken = null,
  apiPublicUrl = env.apiPublicUrl,
}) {
  if (!sessionId || typeof sessionId !== 'string') {
    throw new HttpError(400, 'sessionId is required');
  }

  const resolvedPositionSeconds =
    positionSeconds !== undefined
      ? Math.max(0, Number.parseInt(String(positionSeconds), 10) || 0)
      : undefined;
  const resolvedIsPlaying = typeof isPlaying === 'boolean' ? isPlaying : undefined;

  if (!env.hasDatabaseUrl) {
    pruneExpiredLiveLeases();
    const existing = liveLeases.get(sessionId);
    if (!existing) {
      throw new HttpError(404, 'Playback session not found or expired');
    }
    assertLeaseOwnership(existing.userId, user);
    const expiresAtMs = Date.now() + LEASE_TTL_SECONDS * 1000;
    const expiresAt = new Date(expiresAtMs).toISOString();
    existing.expiresAtMs = expiresAtMs;
    existing.expiresAt = expiresAt;
    if (resolvedPositionSeconds !== undefined) {
      existing.positionSeconds = resolvedPositionSeconds;
    }
    if (durationSeconds !== undefined) {
      const parsedDur = Math.max(0, Number.parseInt(String(durationSeconds), 10) || 0);
      if (parsedDur > 0) {
        existing.durationSeconds = parsedDur;
      }
    }
    if (resolvedIsPlaying !== undefined) {
      existing.isPlaying = resolvedIsPlaying;
    }

    if (existing.userId && resolvedPositionSeconds !== undefined) {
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
          positionSeconds: resolvedPositionSeconds,
          durationSeconds: dur,
          accessToken: accessToken || existing.accessToken || null,
        });
      } catch {
        // Non-fatal progress sync on live heartbeat
      }
    }

    const refreshedTokens = buildRefreshedTokens({
      sessionId,
      episodeId: existing.episodeId,
      userId: existing.userId,
      tokenMeta: existing.tokenMeta,
      apiPublicUrl,
    });

    return {
      ok: true,
      sessionId,
      expiresAt,
      leaseExpiresAt: expiresAt,
      ...(resolvedPositionSeconds !== undefined ? { positionSeconds: resolvedPositionSeconds } : {}),
      ...(refreshedTokens ? { refreshedTokens } : {}),
    };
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
      leaseMeta = {
        ...(leaseMeta || {}),
        ...cachedSession,
        tokenMeta: cachedSession.tokenMeta || leaseMeta?.tokenMeta || null,
      };
      if (resolvedPositionSeconds !== undefined) {
        leaseMeta.positionSeconds = resolvedPositionSeconds;
      }
      if (durationSeconds !== undefined) {
        const parsedDur = Math.max(0, Number.parseInt(String(durationSeconds), 10) || 0);
        if (parsedDur > 0) {
          leaseMeta.durationSeconds = parsedDur;
        }
      }
      if (resolvedIsPlaying !== undefined) {
        leaseMeta.isPlaying = resolvedIsPlaying;
      }
      leaseMeta.expiresAt = expiresAt;
      leaseMeta.expiresAtMs = Date.parse(expiresAt);
      storeBoundedLeaseMap(dbLeaseMetadata, sessionId, leaseMeta);

      const renewed = await redis.renewLease({
        userId: cachedSession.userId,
        sessionId,
        ttlSeconds: LEASE_TTL_SECONDS,
        deviceId: cachedSession.deviceId || '',
        sessionPayload: {
          ...cachedSession,
          positionSeconds: leaseMeta.positionSeconds,
          durationSeconds: leaseMeta.durationSeconds,
          isPlaying: leaseMeta.isPlaying,
          expiresAt,
        },
      });
      if (!renewed) {
        throw new HttpError(404, 'Playback session not found or expired');
      }

      if (resolvedUserId && resolvedEpisodeId && resolvedPositionSeconds !== undefined) {
        const dur = Math.max(
          0,
          Number.parseInt(String(durationSeconds ?? leaseMeta?.durationSeconds ?? 0), 10) || 0
        );
        const completedNow = dur > 0 && resolvedPositionSeconds >= Math.round(dur * WATCH_COMPLETION_RATIO);
        const profileId = leaseMeta?.profileId || 'default';
        await redis.hsetJson(
          'watch_progress:pending',
          `${resolvedUserId}:${profileId}:${resolvedEpisodeId}`,
          {
            userId: resolvedUserId,
            profileId,
            episodeId: resolvedEpisodeId,
            titleId: resolvedTitleId || leaseMeta?.titleSlug || '',
            titleSlug: leaseMeta?.titleSlug || '',
            episodeSlug: leaseMeta?.episodeSlug || '',
            titleName: leaseMeta?.title || '',
            episodeTitle: leaseMeta?.episodeTitle || '',
            posterUrl: leaseMeta?.posterUrl ?? null,
            positionSeconds: resolvedPositionSeconds,
            durationSeconds: dur,
            completed: completedNow,
            updatedAt: new Date().toISOString(),
          }
        );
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
      leaseMeta.expiresAt = expiresAt;
      if (resolvedPositionSeconds !== undefined) {
        leaseMeta.positionSeconds = resolvedPositionSeconds;
      }
      if (durationSeconds !== undefined) {
        const parsedDur = Math.max(0, Number.parseInt(String(durationSeconds), 10) || 0);
        if (parsedDur > 0) {
          leaseMeta.durationSeconds = parsedDur;
        }
      }
      if (resolvedIsPlaying !== undefined) {
        leaseMeta.isPlaying = resolvedIsPlaying;
      }
    }
  }

  if (resolvedUserId && resolvedEpisodeId && resolvedPositionSeconds !== undefined) {
    const dur = Math.max(
      0,
      Number.parseInt(String(durationSeconds ?? leaseMeta?.durationSeconds ?? 0), 10) || 0
    );
    const completed = dur > 0 && resolvedPositionSeconds >= Math.round(dur * WATCH_COMPLETION_RATIO);

    if (!handledByRedis || completed) {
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
          positionSeconds: resolvedPositionSeconds,
          durationSeconds: dur,
          completed,
          accessToken,
        });
      }
    }
  }

  const refreshedTokens = buildRefreshedTokens({
    sessionId,
    episodeId: resolvedEpisodeId,
    userId: resolvedUserId,
    tokenMeta: leaseMeta?.tokenMeta || null,
    apiPublicUrl,
  });

  return {
    ok: true,
    sessionId,
    expiresAt,
    leaseExpiresAt: expiresAt,
    ...(resolvedPositionSeconds !== undefined ? { positionSeconds: resolvedPositionSeconds } : {}),
    ...(refreshedTokens ? { refreshedTokens } : {}),
  };
}

export async function listActivePlaybackSessions({ user } = {}) {
  if (!user?.id) {
    throw new HttpError(401, 'Authentication required', 'Unauthorized');
  }

  if (!env.hasDatabaseUrl) {
    pruneExpiredLiveLeases();
    const sessions = [];
    for (const lease of liveLeases.values()) {
      if (lease.userId === user.id) {
        sessions.push(lease);
      }
    }
    sessions.sort((a, b) => (b.startedAtMs || 0) - (a.startedAtMs || 0));
    return sessions.map(formatActiveSession).filter(Boolean);
  }

  if (redis.isConfigured()) {
    try {
      const rawSessions = await redis.listActiveLeases(user.id);
      return rawSessions
        .map((session) => {
          const cachedMeta = dbLeaseMetadata.get(session?.sessionId);
          return formatActiveSession({
            ...session,
            positionSeconds: cachedMeta?.positionSeconds ?? session?.positionSeconds ?? 0,
            durationSeconds: cachedMeta?.durationSeconds ?? session?.durationSeconds ?? 0,
            isPlaying:
              typeof cachedMeta?.isPlaying === 'boolean'
                ? cachedMeta.isPlaying
                : session?.isPlaying,
          });
        })
        .filter(Boolean);
    } catch {
      // Fallback to Postgres active leases
    }
  }

  const result = await query(
    `SELECT
       pl.session_id,
       pl.device_id,
       pl.episode_id,
       pl.expires_at,
       pl.updated_at,
       ud.device_name,
       ud.platform,
       e.title AS episode_title,
       t.slug AS title_slug,
       t.title AS title_name
     FROM movie.playback_leases pl
     LEFT JOIN movie.user_devices ud ON ud.id = pl.device_id
     LEFT JOIN movie.episodes e ON e.id = pl.episode_id
     LEFT JOIN movie.titles t ON t.id = e.title_id
     WHERE pl.user_id = $1 AND pl.expires_at > now()
     ORDER BY pl.updated_at DESC`,
    [user.id]
  );

  return result.rows
    .map((row) => {
      const cachedMeta = dbLeaseMetadata.get(row.session_id);
      return formatActiveSession({
        sessionId: row.session_id,
        deviceId: row.device_id,
        deviceName: row.device_name || cachedMeta?.deviceName,
        platform: row.platform || cachedMeta?.platform,
        episodeId: row.episode_id,
        titleSlug: row.title_slug || cachedMeta?.titleSlug || '',
        title: row.title_name || cachedMeta?.title || '',
        episodeTitle: row.episode_title || cachedMeta?.episodeTitle || '',
        positionSeconds: cachedMeta?.positionSeconds ?? 0,
        durationSeconds: cachedMeta?.durationSeconds ?? 0,
        isPlaying: typeof cachedMeta?.isPlaying === 'boolean' ? cachedMeta.isPlaying : true,
        startedAt: cachedMeta?.startedAt || row.updated_at,
        expiresAt: row.expires_at,
      });
    })
    .filter(Boolean);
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

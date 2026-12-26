import crypto from 'node:crypto';
import path from 'node:path';
import * as redis from '../../cache/redis.js';
import { HttpError } from '../../common/errors.js';
import {
  disconnectUserDeviceStreams,
  getDevicePlaybackState,
  listOnlineDevicesAsync,
  publishDeviceEvent,
  publishUserEvent,
  updateDevicePlaybackState,
} from '../../common/events.bus.js';
import { createJsonStore } from '../../common/json-store.js';
import { env } from '../../config/env.js';
import { query, withTransaction } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest } from '../../database/supabase-rest.js';
import { releaseLiveLeasesForDevice } from '../playback/playback.service.js';

export const MAX_ACTIVE_DEVICES = 10;
export const HANDOFF_TTL_SECONDS = 60;
const HANDOFF_TTL_MS = HANDOFF_TTL_SECONDS * 1000;
const MAX_HANDOFF_RECORDS = 2000;
export const VALID_PLATFORMS = new Set([
  'web',
  'android',
  'ios',
  'windows',
  'macos',
  'linux',
  'desktop',
  'tv',
  'android_tv',
]);
export const VALID_REMOTE_COMMANDS = new Set([
  'play',
  'pause',
  'toggle_play',
  'seek',
  'seek_delta',
  'volume',
  'next_episode',
  'prev_episode',
  'stop',
]);
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const handoffStore = new Map();

const devicesStore = createJsonStore(
  () => path.join(env.dataDir, 'user-devices.json'),
  () => ({ devices: [] })
);

function mapDeviceRow(row) {
  return {
    id: row.id,
    deviceFingerprint: row.device_fingerprint,
    platform: row.platform,
    deviceName: row.device_name,
    lastActiveAt: row.last_active_at instanceof Date ? row.last_active_at.toISOString() : row.last_active_at,
    revokedAt: row.revoked_at ? (row.revoked_at instanceof Date ? row.revoked_at.toISOString() : row.revoked_at) : null,
  };
}

function mapLocalDevice(record) {
  return {
    id: record.id,
    deviceFingerprint: record.deviceFingerprint,
    platform: record.platform,
    deviceName: record.deviceName,
    lastActiveAt: record.lastActiveAt,
    revokedAt: record.revokedAt ?? null,
  };
}

export async function isDeviceRevoked({ userId, deviceFingerprint, accessToken = null } = {}) {
  const normalizedIdentifier = typeof deviceFingerprint === 'string' ? deviceFingerprint.trim() : '';
  if (!userId || !normalizedIdentifier) {
    return false;
  }

  if (isSupabaseRestEnabled() && accessToken) {
    const restQuery = UUID_RE.test(normalizedIdentifier)
      ? {
          user_id: `eq.${userId}`,
          or: `(device_fingerprint.eq.${normalizedIdentifier},id.eq.${normalizedIdentifier})`,
          select: 'id,revoked_at',
          limit: '5',
        }
      : {
          user_id: `eq.${userId}`,
          device_fingerprint: `eq.${normalizedIdentifier}`,
          select: 'id,revoked_at',
          limit: '1',
        };
    const rows = await supabaseRestRequest('user_devices', {
      method: 'GET',
      query: restQuery,
      accessToken,
    });
    const list = Array.isArray(rows) ? rows : rows ? [rows] : [];
    return list.some((row) => row && row.revoked_at !== null && row.revoked_at !== undefined);
  }

  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT revoked_at
       FROM movie.user_devices
       WHERE user_id = $1
         AND (device_fingerprint = $2 OR id::text = $2)
         AND revoked_at IS NOT NULL
       LIMIT 1`,
      [userId, normalizedIdentifier]
    );
    return res.rowCount > 0;
  }

  const state = await devicesStore.read();
  const list = Array.isArray(state.devices) ? state.devices : [];
  const existing = list.find(
    (item) =>
      item.userId === userId &&
      (item.deviceFingerprint === normalizedIdentifier || item.id === normalizedIdentifier) &&
      item.revokedAt !== null &&
      item.revokedAt !== undefined
  );
  return Boolean(existing);
}

export async function registerUserDevice({
  userId,
  deviceFingerprint,
  platform,
  deviceName,
  accessToken = null,
}) {
  const normalizedFingerprint = typeof deviceFingerprint === 'string' ? deviceFingerprint.trim() : '';
  const normalizedPlatform = typeof platform === 'string' ? platform.trim() : '';
  const normalizedName = typeof deviceName === 'string' ? deviceName.trim() : '';

  if (normalizedFingerprint.length < 4) {
    throw new HttpError(400, 'deviceFingerprint must be at least 4 characters');
  }
  if (!VALID_PLATFORMS.has(normalizedPlatform)) {
    throw new HttpError(400, 'Invalid platform');
  }
  if (normalizedName.length < 1) {
    throw new HttpError(400, 'deviceName is required');
  }

  if (isSupabaseRestEnabled() && accessToken) {
    const existingList = await supabaseRestRequest('user_devices', {
      method: 'GET',
      query: {
        user_id: `eq.${userId}`,
        select: 'id,device_fingerprint,revoked_at',
      },
      accessToken,
    });
    const list = Array.isArray(existingList) ? existingList : [];
    const existing = list.find((item) => item.device_fingerprint === normalizedFingerprint);

    if (existing) {
      if (existing.revoked_at !== null && existing.revoked_at !== undefined) {
        throw new HttpError(403, 'Device has been revoked', 'Forbidden');
      }
      const patched = await supabaseRestRequest('user_devices', {
        method: 'PATCH',
        query: {
          id: `eq.${existing.id}`,
          user_id: `eq.${userId}`,
        },
        body: {
          platform: normalizedPlatform,
          device_name: normalizedName,
          last_active_at: new Date().toISOString(),
        },
        accessToken,
        prefer: 'return=representation',
      });
      const row = Array.isArray(patched) ? patched[0] : patched;
      return mapDeviceRow(row);
    }

    const activeCount = list.filter(
      (item) => item.revoked_at === null || item.revoked_at === undefined
    ).length;
    if (activeCount >= MAX_ACTIVE_DEVICES) {
      throw new HttpError(
        429,
        `Maximum active devices limit (${MAX_ACTIVE_DEVICES}) reached`,
        'Too Many Requests'
      );
    }

    const rows = await supabaseRestRequest('user_devices', {
      method: 'POST',
      body: {
        user_id: userId,
        device_fingerprint: normalizedFingerprint,
        platform: normalizedPlatform,
        device_name: normalizedName,
        last_active_at: new Date().toISOString(),
        revoked_at: null,
      },
      accessToken,
      prefer: 'return=representation',
    });
    const row = Array.isArray(rows) ? rows[0] : rows;
    return mapDeviceRow(row);
  }

  if (!env.hasDatabaseUrl) {
    return devicesStore.mutate((state) => {
      if (!Array.isArray(state.devices)) {
        state.devices = [];
      }
      const nowIso = new Date().toISOString();
      const existing = state.devices.find(
        (item) => item.userId === userId && item.deviceFingerprint === normalizedFingerprint
      );

      if (existing) {
        if (existing.revokedAt !== null && existing.revokedAt !== undefined) {
          throw new HttpError(403, 'Device has been revoked', 'Forbidden');
        }
        existing.platform = normalizedPlatform;
        existing.deviceName = normalizedName;
        existing.lastActiveAt = nowIso;
        return mapLocalDevice(existing);
      }

      const activeCount = state.devices.filter(
        (item) =>
          item.userId === userId && (item.revokedAt === null || item.revokedAt === undefined)
      ).length;
      if (activeCount >= MAX_ACTIVE_DEVICES) {
        throw new HttpError(
          429,
          `Maximum active devices limit (${MAX_ACTIVE_DEVICES}) reached`,
          'Too Many Requests'
        );
      }

      const created = {
        id: crypto.randomUUID(),
        userId,
        deviceFingerprint: normalizedFingerprint,
        platform: normalizedPlatform,
        deviceName: normalizedName,
        lastActiveAt: nowIso,
        revokedAt: null,
      };
      state.devices.push(created);
      return mapLocalDevice(created);
    });
  }

  return withTransaction(async (client) => {
    await client.query(`SELECT pg_advisory_xact_lock(hashtext($1))`, [userId]);

    const existing = await client.query(
      `SELECT id, revoked_at
       FROM movie.user_devices
       WHERE user_id = $1 AND device_fingerprint = $2
       LIMIT 1`,
      [userId, normalizedFingerprint]
    );

    if (existing.rowCount > 0) {
      if (existing.rows[0].revoked_at !== null) {
        throw new HttpError(403, 'Device has been revoked', 'Forbidden');
      }
      const updated = await client.query(
        `UPDATE movie.user_devices
         SET platform = $3,
             device_name = $4,
             last_active_at = now()
         WHERE id = $1 AND user_id = $2
         RETURNING id, device_fingerprint, platform, device_name, last_active_at, revoked_at`,
        [existing.rows[0].id, userId, normalizedPlatform, normalizedName]
      );
      return mapDeviceRow(updated.rows[0]);
    }

    const countRes = await client.query(
      `SELECT count(*)::int AS active_count
       FROM movie.user_devices
       WHERE user_id = $1 AND revoked_at IS NULL`,
      [userId]
    );
    if ((countRes.rows[0]?.active_count ?? 0) >= MAX_ACTIVE_DEVICES) {
      throw new HttpError(
        429,
        `Maximum active devices limit (${MAX_ACTIVE_DEVICES}) reached`,
        'Too Many Requests'
      );
    }

    const inserted = await client.query(
      `INSERT INTO movie.user_devices (
         user_id, device_fingerprint, platform, device_name, last_active_at, revoked_at
       )
       VALUES ($1, $2, $3, $4, now(), NULL)
       RETURNING id, device_fingerprint, platform, device_name, last_active_at, revoked_at`,
      [userId, normalizedFingerprint, normalizedPlatform, normalizedName]
    );

    return mapDeviceRow(inserted.rows[0]);
  });
}

export async function listUserDevices(userId, { accessToken = null } = {}) {
  if (isSupabaseRestEnabled() && accessToken) {
    const rows = await supabaseRestRequest('user_devices', {
      method: 'GET',
      query: {
        user_id: `eq.${userId}`,
        select: 'id,device_fingerprint,platform,device_name,last_active_at,revoked_at',
        order: 'last_active_at.desc',
      },
      accessToken,
    });
    return (Array.isArray(rows) ? rows : []).map(mapDeviceRow);
  }

  if (!env.hasDatabaseUrl) {
    const state = await devicesStore.read();
    const list = Array.isArray(state.devices) ? state.devices : [];
    return list
      .filter((item) => item.userId === userId)
      .sort((a, b) => Date.parse(b.lastActiveAt || 0) - Date.parse(a.lastActiveAt || 0))
      .map(mapLocalDevice);
  }

  const result = await query(
    `SELECT id, device_fingerprint, platform, device_name, last_active_at, revoked_at
     FROM movie.user_devices
     WHERE user_id = $1
     ORDER BY last_active_at DESC`,
    [userId]
  );

  return result.rows.map(mapDeviceRow);
}

export async function revokeUserDevice({ userId, deviceId, accessToken = null }) {
  if (typeof deviceId !== 'string' || !UUID_RE.test(deviceId)) {
    throw new HttpError(400, 'Invalid deviceId');
  }

  if (isSupabaseRestEnabled() && accessToken) {
    const rows = await supabaseRestRequest('user_devices', {
      method: 'PATCH',
      query: {
        id: `eq.${deviceId}`,
        user_id: `eq.${userId}`,
      },
      body: { revoked_at: new Date().toISOString() },
      accessToken,
      prefer: 'return=representation',
    });
    if (!Array.isArray(rows) || rows.length === 0) {
      throw new HttpError(404, 'Device not found');
    }
    const revokedFp = rows[0]?.device_fingerprint || '';
    disconnectUserDeviceStreams(userId, [deviceId, revokedFp]);
    if (revokedFp) {
      releaseLiveLeasesForDevice(userId, revokedFp);
    }
    if (redis.isConfigured()) {
      await redis.releaseDeviceLease({ userId, deviceId }).catch(() => {});
    }
    return { revoked: true };
  }

  if (!env.hasDatabaseUrl) {
    const revokedFp = await devicesStore.mutate((state) => {
      if (!Array.isArray(state.devices)) {
        state.devices = [];
      }
      const device = state.devices.find((item) => item.id === deviceId && item.userId === userId);
      if (!device) {
        throw new HttpError(404, 'Device not found');
      }
      device.revokedAt = new Date().toISOString();
      return device.deviceFingerprint || '';
    });
    disconnectUserDeviceStreams(userId, [deviceId, revokedFp]);
    if (revokedFp) {
      releaseLiveLeasesForDevice(userId, revokedFp);
    }
    if (redis.isConfigured()) {
      await redis.releaseDeviceLease({ userId, deviceId }).catch(() => {});
    }
    return { revoked: true };
  }

  const result = await query(
    `UPDATE movie.user_devices
     SET revoked_at = now()
     WHERE id = $1 AND user_id = $2
     RETURNING id, device_fingerprint`,
    [deviceId, userId]
  );

  if (result.rowCount === 0) {
    throw new HttpError(404, 'Device not found');
  }

  const revokedFp = result.rows[0]?.device_fingerprint || '';
  disconnectUserDeviceStreams(userId, [deviceId, revokedFp]);
  if (revokedFp) {
    releaseLiveLeasesForDevice(userId, revokedFp);
  }

  await query(
    `DELETE FROM movie.playback_leases
     WHERE user_id = $1 AND device_id = $2`,
    [userId, deviceId]
  );

  if (redis.isConfigured()) {
    await redis.releaseDeviceLease({ userId, deviceId }).catch(() => {});
  }

  return { revoked: true };
}

export async function purgeUserDevices({ userId, accessToken = null }) {
  if (!userId) {
    return;
  }

  if (isSupabaseRestEnabled() && accessToken) {
    await supabaseRestRequest('user_devices', {
      method: 'DELETE',
      query: { user_id: `eq.${userId}` },
      accessToken,
    });
    return;
  }

  if (env.hasDatabaseUrl) {
    await query(`DELETE FROM movie.user_devices WHERE user_id = $1`, [userId]);
    return;
  }

  await devicesStore.mutate((state) => {
    if (!Array.isArray(state.devices)) {
      state.devices = [];
    }
    state.devices = state.devices.filter((item) => item.userId !== userId);
    return true;
  });
}

function pruneExpiredHandoffs(nowMs = Date.now()) {
  for (const [handoffId, record] of handoffStore.entries()) {
    if (!record || record.expiresAtMs <= nowMs) {
      handoffStore.delete(handoffId);
    }
  }
}

function cleanOptionalText(value, maxLength) {
  if (typeof value !== 'string') {
    return null;
  }
  const clean = value.replace(/[\r\n\u0000-\u001f\u007f]+/g, ' ').trim();
  if (!clean) {
    return null;
  }
  return clean.slice(0, maxLength);
}

function cleanDeviceIdentifier(value, fieldName) {
  const clean = cleanOptionalText(value, 128);
  if (!clean) {
    throw new HttpError(400, `${fieldName} is required`);
  }
  return clean;
}

async function resolveAlternateDeviceKey(userId, targetDeviceId, accessToken) {
  try {
    const devices = await listUserDevices(userId, { accessToken });
    const match = devices.find(
      (d) =>
        !d.revokedAt &&
        (d.id === targetDeviceId || d.deviceFingerprint === targetDeviceId)
    );
    if (!match) {
      return null;
    }
    if (match.id === targetDeviceId && match.deviceFingerprint && match.deviceFingerprint !== targetDeviceId) {
      return match.deviceFingerprint;
    }
    if (match.deviceFingerprint === targetDeviceId && match.id && match.id !== targetDeviceId) {
      return match.id;
    }
  } catch {
    // Non-fatal fallback lookup
  }
  return null;
}

export async function listOnlineUserDevices(userId, { accessToken = null } = {}) {
  const [registeredDevices, liveDevices] = await Promise.all([
    listUserDevices(userId, { accessToken }),
    listOnlineDevicesAsync(userId),
  ]);

  const liveById = new Map();
  for (const live of liveDevices) {
    if (live?.deviceId) {
      liveById.set(live.deviceId, live);
    }
  }

  const consumedLiveIds = new Set();
  const items = [];

  for (const device of registeredDevices) {
    if (device.revokedAt) {
      continue;
    }
    const live =
      liveById.get(device.deviceFingerprint) ||
      liveById.get(device.id) ||
      null;
    if (live) {
      consumedLiveIds.add(live.deviceId);
    }
    const playbackState = live
      ? live.playbackState ??
        getDevicePlaybackState(userId, live.deviceId) ??
        getDevicePlaybackState(userId, device.deviceFingerprint) ??
        getDevicePlaybackState(userId, device.id) ??
        null
      : null;
    items.push({
      deviceId: live ? live.deviceId : device.deviceFingerprint || device.id,
      registeredDeviceId: device.id,
      deviceFingerprint: device.deviceFingerprint,
      deviceName: live?.deviceName || device.deviceName,
      platform: live?.platform || device.platform,
      isOnline: Boolean(live),
      connectedAt: live?.connectedAt ?? null,
      lastSeenAt: live?.lastSeenAt ?? device.lastActiveAt ?? null,
      connectionCount: live?.connectionCount ?? 0,
      playbackState,
    });
  }

  for (const live of liveDevices) {
    if (!live?.deviceId || consumedLiveIds.has(live.deviceId)) {
      continue;
    }
    items.push({
      deviceId: live.deviceId,
      registeredDeviceId: null,
      deviceFingerprint: live.deviceId,
      deviceName: live.deviceName || live.deviceId,
      platform: live.platform || 'web',
      isOnline: true,
      connectedAt: live.connectedAt ?? null,
      lastSeenAt: live.lastSeenAt ?? live.connectedAt ?? null,
      connectionCount: live.connectionCount ?? 1,
      playbackState: live.playbackState ?? getDevicePlaybackState(userId, live.deviceId) ?? null,
    });
  }

  items.sort((a, b) => {
    if (a.isOnline !== b.isOnline) {
      return a.isOnline ? -1 : 1;
    }
    return Date.parse(b.lastSeenAt || 0) - Date.parse(a.lastSeenAt || 0);
  });

  return { items };
}

export async function createDevicePlaybackHandoff({
  userId,
  accessToken = null,
  targetDeviceId,
  titleSlug,
  titleName = null,
  episodeId = null,
  episodeLabel = null,
  sourceId = null,
  positionSeconds = 0,
  durationSeconds = null,
  isPlaying = true,
  playbackSpeed = 1.0,
  subtitleLanguage = null,
  aiDubVoice = null,
  senderDeviceId = null,
  senderDeviceName = null,
}) {
  const cleanTargetDeviceId = cleanDeviceIdentifier(targetDeviceId, 'targetDeviceId');
  const cleanTitleSlug = typeof titleSlug === 'string' ? titleSlug.trim() : '';
  if (!cleanTitleSlug || cleanTitleSlug.length > 200 || /[\u0000-\u001f\u007f\s]/.test(cleanTitleSlug)) {
    throw new HttpError(400, 'titleSlug is required');
  }

  let safePositionSeconds = 0;
  if (positionSeconds !== undefined && positionSeconds !== null) {
    const parsed = Number(positionSeconds);
    if (!Number.isFinite(parsed) || parsed < 0) {
      throw new HttpError(400, 'positionSeconds must be a non-negative number');
    }
    safePositionSeconds = Math.round(parsed * 1000) / 1000;
  }

  let safeDurationSeconds = null;
  if (durationSeconds !== undefined && durationSeconds !== null) {
    const parsed = Number(durationSeconds);
    if (!Number.isFinite(parsed) || parsed < 0) {
      throw new HttpError(400, 'durationSeconds must be a non-negative number');
    }
    safeDurationSeconds = Math.round(parsed * 1000) / 1000;
  }

  let safePlaybackSpeed = 1.0;
  if (playbackSpeed !== undefined && playbackSpeed !== null) {
    const parsed = Number(playbackSpeed);
    if (!Number.isFinite(parsed) || parsed < 0.25 || parsed > 4.0) {
      throw new HttpError(400, 'playbackSpeed must be between 0.25 and 4.0');
    }
    safePlaybackSpeed = Math.round(parsed * 100) / 100;
  }

  const revoked = await isDeviceRevoked({
    userId,
    deviceFingerprint: cleanTargetDeviceId,
    accessToken,
  });
  if (revoked) {
    throw new HttpError(403, 'Target device has been revoked', 'Forbidden');
  }

  const nowMs = Date.now();
  if (handoffStore.size >= 200) {
    pruneExpiredHandoffs(nowMs);
  }
  while (handoffStore.size >= MAX_HANDOFF_RECORDS) {
    const oldestKey = handoffStore.keys().next().value;
    if (oldestKey === undefined) break;
    handoffStore.delete(oldestKey);
  }

  const handoffId = crypto.randomUUID();
  const createdAt = new Date(nowMs).toISOString();
  const expiresAtMs = nowMs + HANDOFF_TTL_MS;
  const expiresAt = new Date(expiresAtMs).toISOString();

  const payload = {
    handoffId,
    targetDeviceId: cleanTargetDeviceId,
    titleSlug: cleanTitleSlug,
    titleName: cleanOptionalText(titleName, 200),
    episodeId: cleanOptionalText(episodeId, 128),
    episodeLabel: cleanOptionalText(episodeLabel, 120),
    sourceId: cleanOptionalText(sourceId, 128),
    positionSeconds: safePositionSeconds,
    durationSeconds: safeDurationSeconds,
    isPlaying: isPlaying !== undefined ? Boolean(isPlaying) : true,
    playbackSpeed: safePlaybackSpeed,
    subtitleLanguage: cleanOptionalText(subtitleLanguage, 32),
    aiDubVoice: cleanOptionalText(aiDubVoice, 64),
    senderDeviceId: cleanOptionalText(senderDeviceId, 128),
    senderDeviceName: cleanOptionalText(senderDeviceName, 120),
    createdAt,
    expiresAt,
    expiresInSeconds: HANDOFF_TTL_SECONDS,
  };

  handoffStore.set(handoffId, {
    userId,
    payload,
    expiresAtMs,
  });
  if (redis.isConfigured()) {
    await redis
      .setJson(getHandoffRedisKey(userId, handoffId), payload, HANDOFF_TTL_SECONDS)
      .catch(() => {});
  }

  let result = publishDeviceEvent(userId, cleanTargetDeviceId, 'playback_handoff', payload);
  if (result.delivered === 0) {
    const altKey = await resolveAlternateDeviceKey(userId, cleanTargetDeviceId, accessToken);
    if (altKey) {
      result = publishDeviceEvent(userId, altKey, 'playback_handoff', payload);
    }
  }

  return {
    handoffId,
    targetDeviceId: cleanTargetDeviceId,
    delivered: result.delivered,
    online: result.delivered > 0,
    expiresInSeconds: HANDOFF_TTL_SECONDS,
  };
}

function getHandoffRedisKey(userId, handoffId) {
  return `handoff:${userId}:${handoffId}`;
}

function cleanHandoffId(rawHandoffId) {
  const clean = typeof rawHandoffId === 'string' ? rawHandoffId.trim() : '';
  if (!clean || clean.length > 128 || /[\u0000-\u001f\u007f\s]/.test(clean)) {
    throw new HttpError(400, 'Invalid handoffId');
  }
  return clean;
}

export function getDeviceHandoffRecord(userId, handoffId) {
  const entry = handoffStore.get(handoffId);
  if (!entry) {
    return null;
  }
  if (entry.expiresAtMs <= Date.now()) {
    handoffStore.delete(handoffId);
    return null;
  }
  if (entry.userId !== userId) {
    return null;
  }
  return entry.payload;
}

export async function getDeviceHandoff(userId, handoffId) {
  const cleanId = cleanHandoffId(handoffId);
  if (redis.isConfigured()) {
    const key = getHandoffRedisKey(userId, cleanId);
    let redisSucceeded = false;
    let remote = null;
    try {
      remote = await redis.getJson(key);
      redisSucceeded = true;
    } catch {
      // Fall back to local handoffStore only when Redis fails
    }
    if (redisSucceeded) {
      if (!remote || typeof remote !== 'object') {
        handoffStore.delete(cleanId);
        throw new HttpError(404, 'Playback handoff not found or expired');
      }
      if (remote.expiresAt && Date.parse(remote.expiresAt) <= Date.now()) {
        await redis.del(key).catch(() => {});
        handoffStore.delete(cleanId);
        throw new HttpError(404, 'Playback handoff not found or expired');
      }
      return remote;
    }
  }
  const local = getDeviceHandoffRecord(userId, cleanId);
  if (!local) {
    throw new HttpError(404, 'Playback handoff not found or expired');
  }
  return local;
}

export async function claimDeviceHandoff(userId, handoffId) {
  const cleanId = cleanHandoffId(handoffId);
  if (redis.isConfigured()) {
    const key = getHandoffRedisKey(userId, cleanId);
    let redisSucceeded = false;
    let remote = null;
    try {
      remote = await redis.getDelJson(key);
      redisSucceeded = true;
    } catch {
      // Fall back to local handoffStore only when Redis fails
    }
    if (redisSucceeded) {
      handoffStore.delete(cleanId);
      if (!remote || typeof remote !== 'object') {
        throw new HttpError(404, 'Playback handoff not found or already claimed');
      }
      if (remote.expiresAt && Date.parse(remote.expiresAt) <= Date.now()) {
        throw new HttpError(404, 'Playback handoff not found or expired');
      }
      return {
        ...remote,
        claimed: true,
        claimedAt: new Date().toISOString(),
      };
    }
  }

  const entry = handoffStore.get(cleanId);
  if (!entry || entry.userId !== userId) {
    throw new HttpError(404, 'Playback handoff not found or expired');
  }
  handoffStore.delete(cleanId);
  if (entry.expiresAtMs <= Date.now()) {
    throw new HttpError(404, 'Playback handoff not found or expired');
  }
  return {
    ...entry.payload,
    claimed: true,
    claimedAt: new Date().toISOString(),
  };
}

function parseOptionalFiniteNumber(value, fieldName, { min = -Infinity, max = Infinity } = {}) {
  if (value === undefined || value === null) {
    return null;
  }
  const isNumericInput =
    typeof value === 'number' || (typeof value === 'string' && value.trim() !== '');
  const parsed = isNumericInput ? Number(value) : Number.NaN;
  if (!Number.isFinite(parsed) || parsed < min || parsed > max) {
    if (min === 0 && max === Infinity) {
      throw new HttpError(400, `${fieldName} must be a non-negative number`);
    }
    throw new HttpError(400, `${fieldName} must be a number between ${min} and ${max}`);
  }
  return Math.round(parsed * 1000) / 1000;
}

export async function reportDevicePlaybackState({
  userId,
  accessToken = null,
  deviceId,
  titleSlug = null,
  titleName = null,
  episodeId = null,
  episodeLabel = null,
  positionSeconds = 0,
  durationSeconds = null,
  isPlaying = false,
  volume = null,
}) {
  const cleanDeviceId = cleanDeviceIdentifier(deviceId, 'deviceId');

  let cleanTitleSlug = null;
  if (titleSlug !== undefined && titleSlug !== null && titleSlug !== '') {
    if (typeof titleSlug !== 'string') {
      throw new HttpError(400, 'titleSlug must be a string');
    }
    const trimmed = titleSlug.trim();
    if (trimmed.length > 200 || /[\u0000-\u001f\u007f\s]/.test(trimmed)) {
      throw new HttpError(400, 'Invalid titleSlug');
    }
    cleanTitleSlug = trimmed || null;
  }

  const safePositionSeconds =
    parseOptionalFiniteNumber(positionSeconds, 'positionSeconds', { min: 0 }) ?? 0;
  const safeDurationSeconds = parseOptionalFiniteNumber(durationSeconds, 'durationSeconds', {
    min: 0,
  });

  if (isPlaying !== undefined && isPlaying !== null && typeof isPlaying !== 'boolean') {
    throw new HttpError(400, 'isPlaying must be a boolean');
  }
  const safeIsPlaying = Boolean(isPlaying);

  const safeVolume = parseOptionalFiniteNumber(volume, 'volume', { min: 0, max: 100 });

  const revoked = await isDeviceRevoked({
    userId,
    deviceFingerprint: cleanDeviceId,
    accessToken,
  });
  if (revoked) {
    throw new HttpError(403, 'Device has been revoked', 'Forbidden');
  }

  const state = {
    titleSlug: cleanTitleSlug,
    titleName: cleanOptionalText(titleName, 200),
    episodeId: cleanOptionalText(episodeId, 128),
    episodeLabel: cleanOptionalText(episodeLabel, 120),
    positionSeconds: safePositionSeconds,
    durationSeconds: safeDurationSeconds,
    isPlaying: safeIsPlaying,
    volume: safeVolume,
    updatedAt: new Date().toISOString(),
  };

  const altKey = await resolveAlternateDeviceKey(userId, cleanDeviceId, accessToken);
  const saved = updateDevicePlaybackState(userId, cleanDeviceId, state);
  if (altKey) {
    updateDevicePlaybackState(userId, altKey, saved);
  }

  const excludeDeviceIds = altKey ? [cleanDeviceId, altKey] : [cleanDeviceId];
  const delivered = publishUserEvent(
    userId,
    'device_playback_state',
    {
      deviceId: cleanDeviceId,
      ...saved,
    },
    { excludeDeviceIds }
  );

  return {
    deviceId: cleanDeviceId,
    playbackState: saved,
    delivered,
  };
}

export async function sendDeviceRemoteAck({
  userId,
  accessToken = null,
  deviceId,
  targetDeviceId = null,
  controllerDeviceId = null,
  responderDeviceId = null,
  sourceDeviceId = null,
  senderDeviceId = null,
  commandId = null,
  command,
  ok,
  positionSeconds = null,
  isPlaying = null,
  volume = null,
  error = null,
}) {
  const cleanDeviceId = cleanDeviceIdentifier(deviceId, 'deviceId');
  const cleanCommand = typeof command === 'string' ? command.trim().toLowerCase() : '';
  if (!VALID_REMOTE_COMMANDS.has(cleanCommand)) {
    throw new HttpError(400, 'Invalid remote command');
  }
  if (typeof ok !== 'boolean') {
    throw new HttpError(400, 'ok must be a boolean');
  }

  const safePositionSeconds = parseOptionalFiniteNumber(positionSeconds, 'positionSeconds', {
    min: 0,
  });

  let safeIsPlaying = null;
  if (isPlaying !== undefined && isPlaying !== null) {
    if (typeof isPlaying !== 'boolean') {
      throw new HttpError(400, 'isPlaying must be a boolean');
    }
    safeIsPlaying = isPlaying;
  }

  const safeVolume = parseOptionalFiniteNumber(volume, 'volume', { min: 0, max: 100 });

  const cleanError = cleanOptionalText(error, 240);
  const explicitTarget = cleanOptionalText(targetDeviceId ?? controllerDeviceId, 128);
  const recipientDeviceId = explicitTarget || cleanDeviceId;
  const fromDeviceId = explicitTarget
    ? cleanDeviceId
    : cleanOptionalText(responderDeviceId ?? sourceDeviceId ?? senderDeviceId, 128);

  const revokedPrimary = await isDeviceRevoked({
    userId,
    deviceFingerprint: cleanDeviceId,
    accessToken,
  });
  if (revokedPrimary) {
    throw new HttpError(403, 'Device has been revoked', 'Forbidden');
  }
  if (explicitTarget && explicitTarget !== cleanDeviceId) {
    const revokedTarget = await isDeviceRevoked({
      userId,
      deviceFingerprint: explicitTarget,
      accessToken,
    });
    if (revokedTarget) {
      throw new HttpError(403, 'Target device has been revoked', 'Forbidden');
    }
  }

  const payload = {
    commandId: cleanOptionalText(commandId, 128),
    deviceId: fromDeviceId || cleanDeviceId,
    targetDeviceId: recipientDeviceId,
    command: cleanCommand,
    ok,
    ...(safePositionSeconds !== null ? { positionSeconds: safePositionSeconds } : {}),
    ...(safeIsPlaying !== null ? { isPlaying: safeIsPlaying } : {}),
    ...(safeVolume !== null ? { volume: safeVolume } : {}),
    ...(cleanError !== null ? { error: cleanError } : {}),
    ackedAt: new Date().toISOString(),
  };

  let result = publishDeviceEvent(userId, recipientDeviceId, 'remote_command_ack', payload);
  if (result.delivered === 0) {
    const altKey = await resolveAlternateDeviceKey(userId, recipientDeviceId, accessToken);
    if (altKey) {
      result = publishDeviceEvent(userId, altKey, 'remote_command_ack', payload);
    }
  }

  return {
    deviceId: recipientDeviceId,
    responderDeviceId: fromDeviceId,
    command: cleanCommand,
    ok,
    delivered: result.delivered,
  };
}

export async function sendDeviceRemoteCommand({
  userId,
  accessToken = null,
  deviceId,
  command,
  value = null,
  senderDeviceId = null,
  senderDeviceName = null,
}) {
  const cleanDeviceId = cleanDeviceIdentifier(deviceId, 'deviceId');
  const cleanCommand = typeof command === 'string' ? command.trim().toLowerCase() : '';
  if (!VALID_REMOTE_COMMANDS.has(cleanCommand)) {
    throw new HttpError(400, 'Invalid remote command');
  }

  const isNumericInput =
    typeof value === 'number' || (typeof value === 'string' && value.trim() !== '');
  let normalizedValue = null;
  if (cleanCommand === 'seek') {
    const parsed = isNumericInput ? Number(value) : Number.NaN;
    if (!Number.isFinite(parsed) || parsed < 0) {
      throw new HttpError(400, 'seek command requires a non-negative numeric value');
    }
    normalizedValue = Math.round(parsed * 1000) / 1000;
  } else if (cleanCommand === 'seek_delta') {
    const parsed = isNumericInput ? Number(value) : Number.NaN;
    if (!Number.isFinite(parsed) || Math.abs(parsed) > 3600) {
      throw new HttpError(400, 'seek_delta command requires a finite numeric value within [-3600, 3600]');
    }
    normalizedValue = Math.round(parsed * 1000) / 1000;
  } else if (cleanCommand === 'volume') {
    const parsed = isNumericInput ? Number(value) : Number.NaN;
    if (!Number.isFinite(parsed) || parsed < 0 || parsed > 100) {
      throw new HttpError(400, 'volume command requires a finite numeric value between 0 and 100');
    }
    normalizedValue = Math.round(parsed * 1000) / 1000;
  }

  const revoked = await isDeviceRevoked({
    userId,
    deviceFingerprint: cleanDeviceId,
    accessToken,
  });
  if (revoked) {
    throw new HttpError(403, 'Target device has been revoked', 'Forbidden');
  }

  const payload = {
    commandId: crypto.randomUUID(),
    deviceId: cleanDeviceId,
    command: cleanCommand,
    value: normalizedValue,
    senderDeviceId: cleanOptionalText(senderDeviceId, 128),
    senderDeviceName: cleanOptionalText(senderDeviceName, 120),
    issuedAt: new Date().toISOString(),
  };

  let result = publishDeviceEvent(userId, cleanDeviceId, 'remote_command', payload);
  if (result.delivered === 0) {
    const altKey = await resolveAlternateDeviceKey(userId, cleanDeviceId, accessToken);
    if (altKey) {
      result = publishDeviceEvent(userId, altKey, 'remote_command', payload);
    }
  }

  return {
    commandId: payload.commandId,
    deviceId: cleanDeviceId,
    command: cleanCommand,
    delivered: result.delivered,
  };
}

export function clearDeviceHandoffsForTests() {
  handoffStore.clear();
}

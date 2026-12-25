import crypto from 'node:crypto';
import path from 'node:path';
import * as redis from '../../cache/redis.js';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { env } from '../../config/env.js';
import { query, withTransaction } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest } from '../../database/supabase-rest.js';
import { releaseLiveLeasesForDevice } from '../playback/playback.service.js';

export const MAX_ACTIVE_DEVICES = 10;
const VALID_PLATFORMS = new Set(['android', 'windows', 'macos', 'linux', 'web']);
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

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
  const normalizedFingerprint = typeof deviceFingerprint === 'string' ? deviceFingerprint.trim() : '';
  if (!userId || !normalizedFingerprint) {
    return false;
  }

  if (isSupabaseRestEnabled() && accessToken) {
    const rows = await supabaseRestRequest('user_devices', {
      method: 'GET',
      query: {
        user_id: `eq.${userId}`,
        device_fingerprint: `eq.${normalizedFingerprint}`,
        select: 'id,revoked_at',
        limit: '1',
      },
      accessToken,
    });
    const row = Array.isArray(rows) ? rows[0] : rows;
    return Boolean(row && row.revoked_at !== null && row.revoked_at !== undefined);
  }

  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT revoked_at
       FROM movie.user_devices
       WHERE user_id = $1 AND device_fingerprint = $2
       LIMIT 1`,
      [userId, normalizedFingerprint]
    );
    return res.rowCount > 0 && res.rows[0].revoked_at !== null;
  }

  const state = await devicesStore.read();
  const list = Array.isArray(state.devices) ? state.devices : [];
  const existing = list.find(
    (item) => item.userId === userId && item.deviceFingerprint === normalizedFingerprint
  );
  return Boolean(existing && existing.revokedAt !== null && existing.revokedAt !== undefined);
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

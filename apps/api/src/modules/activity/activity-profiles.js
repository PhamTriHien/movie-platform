import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query, withTransaction } from '../../database/db.js';
import { supabaseRestRequest } from '../../database/supabase-rest.js';
import {
  DEFAULT_AVATAR_COLOR_HEX,
  activityStore,
  buildDefaultProfile,
  emitUserRealtimeEvent,
  ensureLocalUserBucket,
  isMissingColumnError,
  isMissingTableError,
  mapSettingsRow,
  mapViewerProfileRow,
  normalizeMaxMaturity,
  normalizePinHash,
  normalizeProfileId,
  normalizeUserId,
  normalizeWatchHistoryPausedMap,
  recordSyncTombstones,
  toIso,
  toTimestampMs,
  upsertLocalTombstones,
  useSupabaseCloud,
} from './activity.store.js';

const FORBIDDEN_SETTING_KEYS = new Set(['__proto__', 'constructor', 'prototype']);

export function mergeSettingsObjects(baseSettings, incomingSettings) {
  const merged =
    baseSettings && typeof baseSettings === 'object' && !Array.isArray(baseSettings)
      ? { ...baseSettings }
      : {};
  if (
    !incomingSettings ||
    typeof incomingSettings !== 'object' ||
    Array.isArray(incomingSettings)
  ) {
    return merged;
  }
  for (const [key, value] of Object.entries(incomingSettings)) {
    if (FORBIDDEN_SETTING_KEYS.has(key) || value === undefined) {
      continue;
    }
    merged[key] = value;
  }
  return merged;
}

function sortProfilesList(profiles) {
  return [...profiles].sort((a, b) => {
    if (a.profileId === 'default') return -1;
    if (b.profileId === 'default') return 1;
    return toTimestampMs(a.createdAt) - toTimestampMs(b.createdAt);
  });
}

export async function listViewerProfiles({ userId, accessToken = null }) {
  const cleanUserId = normalizeUserId(userId);

  if (useSupabaseCloud(accessToken)) {
    let rows = await supabaseRestRequest('viewer_profiles', {
      method: 'GET',
      query: {
        user_id: `eq.${cleanUserId}`,
        order: 'created_at.asc',
      },
      accessToken,
    });
    if (!Array.isArray(rows) || rows.length === 0) {
      const created = await supabaseRestRequest('viewer_profiles', {
        method: 'POST',
        query: { on_conflict: 'user_id,profile_id' },
        body: buildDefaultProfile(cleanUserId),
        accessToken,
        prefer: 'resolution=merge-duplicates,return=representation',
      });
      rows = Array.isArray(created) ? created : [created];
    }
    return sortProfilesList(rows.map(mapViewerProfileRow));
  }

  if (env.hasDatabaseUrl) {
    let res = await query(
      `SELECT *
       FROM movie.viewer_profiles
       WHERE user_id = $1
       ORDER BY created_at ASC`,
      [cleanUserId]
    );
    if (res.rowCount === 0) {
      const def = buildDefaultProfile(cleanUserId);
      await query(
        `INSERT INTO movie.viewer_profiles (user_id, profile_id, name, avatar_color_hex, is_kids)
         VALUES ($1, $2, $3, $4, $5)
         ON CONFLICT (user_id, profile_id) DO NOTHING`,
        [cleanUserId, def.profile_id, def.name, def.avatar_color_hex, def.is_kids]
      );
      res = await query(
        `SELECT *
         FROM movie.viewer_profiles
         WHERE user_id = $1
         ORDER BY created_at ASC`,
        [cleanUserId]
      );
    }
    return sortProfilesList(res.rows.map(mapViewerProfileRow));
  }

  return activityStore.mutate((state) => {
    ensureLocalUserBucket(state, cleanUserId);
    if (state.profiles[cleanUserId].length === 0) {
      state.profiles[cleanUserId].push(mapViewerProfileRow(buildDefaultProfile(cleanUserId)));
    }
    return sortProfilesList(state.profiles[cleanUserId].map(mapViewerProfileRow));
  });
}

export async function upsertViewerProfile({
  userId,
  profileId,
  name,
  avatarColorHex = DEFAULT_AVATAR_COLOR_HEX,
  isKids = false,
  pinHash = undefined,
  maxMaturity = undefined,
  updatedAt = null,
  accessToken = null,
  emitEvent = true,
}) {
  const cleanUserId = normalizeUserId(userId);
  const cleanProfileId = normalizeProfileId(profileId);
  const cleanName = typeof name === 'string' ? name.trim() : '';
  if (cleanName.length < 1 || cleanName.length > 32) {
    throw new HttpError(400, 'Profile name must be between 1 and 32 characters');
  }
  const colorNum = Number(avatarColorHex);
  const safeColor = Number.isFinite(colorNum) ? Math.trunc(colorNum) : DEFAULT_AVATAR_COLOR_HEX;
  const safeKids = Boolean(isKids);
  const normalizedPinHash = normalizePinHash(pinHash);
  const safeMaturity = normalizeMaxMaturity(maxMaturity, safeKids, {
    strict: maxMaturity !== undefined && maxMaturity !== null,
  });
  const updatedAtIso = toIso(updatedAt, new Date().toISOString());

  let savedProfile;
  if (useSupabaseCloud(accessToken)) {
    const baseBody = {
      user_id: cleanUserId,
      profile_id: cleanProfileId,
      name: cleanName,
      avatar_color_hex: safeColor,
      is_kids: safeKids,
      updated_at: updatedAtIso,
    };
    const extendedBody = {
      ...baseBody,
      max_maturity: safeMaturity,
      ...(normalizedPinHash !== undefined ? { pin_hash: normalizedPinHash } : {}),
    };
    let rows;
    try {
      rows = await supabaseRestRequest('viewer_profiles', {
        method: 'POST',
        query: { on_conflict: 'user_id,profile_id' },
        body: extendedBody,
        accessToken,
        prefer: 'resolution=merge-duplicates,return=representation',
      });
    } catch (err) {
      if (!isMissingColumnError(err)) throw err;
      rows = await supabaseRestRequest('viewer_profiles', {
        method: 'POST',
        query: { on_conflict: 'user_id,profile_id' },
        body: baseBody,
        accessToken,
        prefer: 'resolution=merge-duplicates,return=representation',
      });
    }
    const saved = Array.isArray(rows) ? rows[0] : rows;
    savedProfile = mapViewerProfileRow({
      ...saved,
      ...(saved?.max_maturity === undefined ? { maxMaturity: safeMaturity } : {}),
      ...(saved?.pin_hash === undefined && normalizedPinHash !== undefined
        ? { pinHash: normalizedPinHash }
        : {}),
    });
  } else if (env.hasDatabaseUrl) {
    const runPgUpsert = (withExtended) => {
      if (withExtended) {
        const hasPinArg = normalizedPinHash !== undefined;
        return query(
          `INSERT INTO movie.viewer_profiles (
             user_id, profile_id, name, avatar_color_hex, is_kids, pin_hash, max_maturity, updated_at
           )
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8)
           ON CONFLICT (user_id, profile_id)
           DO UPDATE SET
             name = EXCLUDED.name,
             avatar_color_hex = EXCLUDED.avatar_color_hex,
             is_kids = EXCLUDED.is_kids,
             pin_hash = CASE WHEN $9 THEN EXCLUDED.pin_hash ELSE movie.viewer_profiles.pin_hash END,
             max_maturity = EXCLUDED.max_maturity,
             updated_at = EXCLUDED.updated_at
           WHERE movie.viewer_profiles.updated_at <= EXCLUDED.updated_at
           RETURNING *`,
          [
            cleanUserId,
            cleanProfileId,
            cleanName,
            safeColor,
            safeKids,
            hasPinArg ? normalizedPinHash : null,
            safeMaturity,
            updatedAtIso,
            hasPinArg,
          ]
        );
      }
      return query(
        `INSERT INTO movie.viewer_profiles (user_id, profile_id, name, avatar_color_hex, is_kids, updated_at)
         VALUES ($1, $2, $3, $4, $5, $6)
         ON CONFLICT (user_id, profile_id)
         DO UPDATE SET
           name = EXCLUDED.name,
           avatar_color_hex = EXCLUDED.avatar_color_hex,
           is_kids = EXCLUDED.is_kids,
           updated_at = EXCLUDED.updated_at
         WHERE movie.viewer_profiles.updated_at <= EXCLUDED.updated_at
         RETURNING *`,
        [cleanUserId, cleanProfileId, cleanName, safeColor, safeKids, updatedAtIso]
      );
    };

    let res;
    try {
      res = await runPgUpsert(true);
    } catch (err) {
      if (!isMissingColumnError(err)) throw err;
      res = await runPgUpsert(false);
    }
    if (res.rowCount === 0) {
      const existingRes = await query(
        `SELECT *
         FROM movie.viewer_profiles
         WHERE user_id = $1 AND profile_id = $2
         LIMIT 1`,
        [cleanUserId, cleanProfileId]
      );
      return mapViewerProfileRow(existingRes.rows[0]);
    }
    savedProfile = mapViewerProfileRow(res.rows[0]);
  } else {
    savedProfile = await activityStore.mutate((state) => {
      ensureLocalUserBucket(state, cleanUserId);
      const list = state.profiles[cleanUserId];
      const idx = list.findIndex((p) => (p.profileId || p.id) === cleanProfileId);
      if (idx >= 0 && toTimestampMs(list[idx].updatedAt) > toTimestampMs(updatedAtIso)) {
        return mapViewerProfileRow(list[idx]);
      }
      const existing = idx >= 0 ? list[idx] : null;
      const createdAt = existing ? existing.createdAt : updatedAtIso;
      const nextPinHash =
        normalizedPinHash !== undefined ? normalizedPinHash : existing?.pinHash ?? null;
      const saved = mapViewerProfileRow({
        profile_id: cleanProfileId,
        name: cleanName,
        avatar_color_hex: safeColor,
        is_kids: safeKids,
        pin_hash: nextPinHash,
        max_maturity: safeMaturity,
        created_at: createdAt,
        updated_at: updatedAtIso,
      });
      if (idx >= 0) {
        list[idx] = saved;
      } else {
        list.push(saved);
      }
      return saved;
    });
  }

  if (emitEvent) {
    void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
      scope: 'profiles',
      updatedAt: savedProfile.updatedAt,
    });
  }
  return savedProfile;
}

export async function deleteViewerProfile({
  userId,
  profileId,
  deletedAt = null,
  recordTombstone = true,
  accessToken = null,
  emitEvent = true,
}) {
  const cleanUserId = normalizeUserId(userId);
  const cleanProfileId = normalizeProfileId(profileId);
  if (cleanProfileId === 'default') {
    throw new HttpError(400, 'Cannot delete default viewer profile');
  }
  const deletedAtIso = toIso(deletedAt, new Date().toISOString());
  const tombstoneEntry = {
    entityType: 'viewer_profile',
    profileId: cleanProfileId,
    entityId: cleanProfileId,
    deletedAt: deletedAtIso,
  };

  if (useSupabaseCloud(accessToken)) {
    const deletedRows = await supabaseRestRequest('viewer_profiles', {
      method: 'DELETE',
      query: { user_id: `eq.${cleanUserId}`, profile_id: `eq.${cleanProfileId}` },
      accessToken,
      prefer: 'return=representation',
    });
    if (!Array.isArray(deletedRows) || deletedRows.length === 0) {
      throw new HttpError(404, 'Viewer profile not found');
    }
    await Promise.all([
      supabaseRestRequest('live_watch_progress', {
        method: 'DELETE',
        query: { user_id: `eq.${cleanUserId}`, profile_id: `eq.${cleanProfileId}` },
        accessToken,
      }),
      supabaseRestRequest('live_watchlist', {
        method: 'DELETE',
        query: { user_id: `eq.${cleanUserId}`, profile_id: `eq.${cleanProfileId}` },
        accessToken,
      }),
      supabaseRestRequest('user_search_history', {
        method: 'DELETE',
        query: { user_id: `eq.${cleanUserId}`, profile_id: `eq.${cleanProfileId}` },
        accessToken,
      }),
      supabaseRestRequest('user_collections', {
        method: 'DELETE',
        query: { user_id: `eq.${cleanUserId}`, profile_id: `eq.${cleanProfileId}` },
        accessToken,
      }).catch((err) => {
        if (!isMissingTableError(err)) throw err;
      }),
    ]);
    if (recordTombstone) {
      await recordSyncTombstones({ userId: cleanUserId, tombstones: [tombstoneEntry], accessToken });
    }
    if (emitEvent) {
      void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
        scope: 'profiles',
        updatedAt: deletedAtIso,
      });
    }
    return { deleted: true };
  }

  if (env.hasDatabaseUrl) {
    const res = await withTransaction(async (client) => {
      const del = await client.query(
        `DELETE FROM movie.viewer_profiles WHERE user_id = $1 AND profile_id = $2 RETURNING profile_id`,
        [cleanUserId, cleanProfileId]
      );
      if (del.rowCount === 0) {
        throw new HttpError(404, 'Viewer profile not found');
      }
      await client.query(`DELETE FROM movie.live_watch_progress WHERE user_id = $1 AND profile_id = $2`, [
        cleanUserId,
        cleanProfileId,
      ]);
      await client.query(`DELETE FROM movie.live_watchlist WHERE user_id = $1 AND profile_id = $2`, [
        cleanUserId,
        cleanProfileId,
      ]);
      await client.query(`DELETE FROM movie.user_search_history WHERE user_id = $1 AND profile_id = $2`, [
        cleanUserId,
        cleanProfileId,
      ]);
      await client
        .query(`SAVEPOINT sp_del_collections`)
        .then(() =>
          client.query(`DELETE FROM movie.user_collections WHERE user_id = $1 AND profile_id = $2`, [
            cleanUserId,
            cleanProfileId,
          ])
        )
        .then(() => client.query(`RELEASE SAVEPOINT sp_del_collections`))
        .catch(async (err) => {
          await client.query(`ROLLBACK TO SAVEPOINT sp_del_collections`).catch(() => {});
          if (!isMissingTableError(err)) throw err;
        });
      if (recordTombstone) {
        await client.query(
          `INSERT INTO movie.sync_tombstones (user_id, entity_type, profile_id, entity_id, deleted_at)
           VALUES ($1, $2, $3, $4, $5)
           ON CONFLICT (user_id, entity_type, profile_id, entity_id)
           DO UPDATE SET deleted_at = GREATEST(movie.sync_tombstones.deleted_at, EXCLUDED.deleted_at)`,
          [
            cleanUserId,
            tombstoneEntry.entityType,
            tombstoneEntry.profileId,
            tombstoneEntry.entityId,
            tombstoneEntry.deletedAt,
          ]
        );
      }
      return { deleted: true };
    });
    if (emitEvent) {
      void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
        scope: 'profiles',
        updatedAt: deletedAtIso,
      });
    }
    return res;
  }

  const localRes = await activityStore.mutate((state) => {
    ensureLocalUserBucket(state, cleanUserId);
    const before = state.profiles[cleanUserId].length;
    state.profiles[cleanUserId] = state.profiles[cleanUserId].filter(
      (p) => (p.profileId || p.id) !== cleanProfileId
    );
    if (state.profiles[cleanUserId].length === before) {
      throw new HttpError(404, 'Viewer profile not found');
    }
    state.watchProgress[cleanUserId] = state.watchProgress[cleanUserId].filter(
      (item) => item.profileId !== cleanProfileId
    );
    state.watchlist[cleanUserId] = state.watchlist[cleanUserId].filter(
      (item) => item.profileId !== cleanProfileId
    );
    state.searchHistory[cleanUserId] = state.searchHistory[cleanUserId].filter(
      (item) => item.profileId !== cleanProfileId
    );
    state.collections[cleanUserId] = state.collections[cleanUserId].filter(
      (item) => item.profileId !== cleanProfileId
    );
    if (recordTombstone) {
      upsertLocalTombstones(state, cleanUserId, [tombstoneEntry]);
    }
    return { deleted: true };
  });
  if (emitEvent) {
    void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
      scope: 'profiles',
      updatedAt: deletedAtIso,
    });
  }
  return localRes;
}

export async function getUserAppSettings({ userId, accessToken = null }) {
  const cleanUserId = normalizeUserId(userId);

  if (useSupabaseCloud(accessToken)) {
    const rows = await supabaseRestRequest('user_app_settings', {
      method: 'GET',
      query: { user_id: `eq.${cleanUserId}`, limit: '1' },
      accessToken,
    });
    return mapSettingsRow(Array.isArray(rows) ? rows[0] : rows);
  }

  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT settings_json, active_profile_id, kids_pin_hash, updated_at
       FROM movie.user_app_settings
       WHERE user_id = $1
       LIMIT 1`,
      [cleanUserId]
    );
    return mapSettingsRow(res.rows[0]);
  }

  const state = await activityStore.read();
  return mapSettingsRow(state.settings?.[cleanUserId]);
}

export async function updateUserAppSettings({
  userId,
  settings = undefined,
  activeProfileId = undefined,
  kidsPinHash = undefined,
  watchHistoryPausedByProfile = undefined,
  updatedAt = null,
  accessToken = null,
  emitEvent = true,
}) {
  const cleanUserId = normalizeUserId(userId);
  const current = await getUserAppSettings({ userId: cleanUserId, accessToken });

  if (
    settings !== undefined &&
    (settings === null || typeof settings !== 'object' || Array.isArray(settings))
  ) {
    throw new HttpError(400, 'settings must be a JSON object');
  }
  const nextSettings =
    settings !== undefined
      ? mergeSettingsObjects(current.settings, settings)
      : { ...current.settings };
  if (watchHistoryPausedByProfile !== undefined) {
    nextSettings.watchHistoryPausedByProfile = normalizeWatchHistoryPausedMap(
      watchHistoryPausedByProfile
    );
  }
  const nextActiveProfileId =
    activeProfileId !== undefined ? normalizeProfileId(activeProfileId) : current.activeProfileId;

  let nextKidsPinHash = current.kidsPinHash;
  if (kidsPinHash === null) {
    nextKidsPinHash = null;
  } else if (kidsPinHash !== undefined) {
    if (typeof kidsPinHash !== 'string' || kidsPinHash.trim().length > 256) {
      throw new HttpError(400, 'Invalid kidsPinHash');
    }
    nextKidsPinHash = kidsPinHash.trim() || null;
  }

  const updatedAtIso = toIso(updatedAt, new Date().toISOString());

  let saved;
  if (useSupabaseCloud(accessToken)) {
    const rows = await supabaseRestRequest('user_app_settings', {
      method: 'POST',
      query: { on_conflict: 'user_id' },
      body: {
        user_id: cleanUserId,
        settings_json: nextSettings,
        active_profile_id: nextActiveProfileId,
        kids_pin_hash: nextKidsPinHash,
        updated_at: updatedAtIso,
      },
      accessToken,
      prefer: 'resolution=merge-duplicates,return=representation',
    });
    saved = mapSettingsRow(Array.isArray(rows) ? rows[0] : rows);
  } else if (env.hasDatabaseUrl) {
    const res = await query(
      `INSERT INTO movie.user_app_settings (user_id, settings_json, active_profile_id, kids_pin_hash, updated_at)
       VALUES ($1, $2::jsonb, $3, $4, $5)
       ON CONFLICT (user_id)
       DO UPDATE SET
         settings_json = EXCLUDED.settings_json,
         active_profile_id = EXCLUDED.active_profile_id,
         kids_pin_hash = EXCLUDED.kids_pin_hash,
         updated_at = EXCLUDED.updated_at
       WHERE movie.user_app_settings.updated_at <= EXCLUDED.updated_at
       RETURNING settings_json, active_profile_id, kids_pin_hash, updated_at`,
      [cleanUserId, JSON.stringify(nextSettings), nextActiveProfileId, nextKidsPinHash, updatedAtIso]
    );
    if (res.rowCount === 0) {
      const existingRes = await query(
        `SELECT settings_json, active_profile_id, kids_pin_hash, updated_at
         FROM movie.user_app_settings
         WHERE user_id = $1
         LIMIT 1`,
        [cleanUserId]
      );
      return mapSettingsRow(existingRes.rows[0]);
    }
    saved = mapSettingsRow(res.rows[0]);
  } else {
    saved = await activityStore.mutate((state) => {
      ensureLocalUserBucket(state, cleanUserId);
      const existing = state.settings?.[cleanUserId];
      if (existing && toTimestampMs(existing.updatedAt) > toTimestampMs(updatedAtIso)) {
        return mapSettingsRow(existing);
      }
      const next = mapSettingsRow({
        settings: nextSettings,
        activeProfileId: nextActiveProfileId,
        kidsPinHash: nextKidsPinHash,
        updatedAt: updatedAtIso,
      });
      state.settings[cleanUserId] = next;
      return next;
    });
  }

  if (emitEvent) {
    void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
      scope: 'settings',
      updatedAt: saved.updatedAt || updatedAtIso,
    });
  }
  return saved;
}

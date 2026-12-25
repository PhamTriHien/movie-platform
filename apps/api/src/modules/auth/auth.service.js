import path from 'node:path';
import * as redis from '../../cache/redis.js';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRpc } from '../../database/supabase-rest.js';
import { purgeUserActivityData } from '../activity/activity.service.js';
import { purgeUserNotificationsAndReminders } from '../notifications/notifications.service.js';
import { clearLiveLeasesForUser } from '../playback/playback.service.js';
import { purgeUserDevices } from './devices.service.js';
import { invalidateUserProfileCache } from './supabase-auth.middleware.js';

const profileStore = createJsonStore(
  () => path.join(env.dataDir, 'user-profiles.json'),
  () => ({ profiles: {} })
);

function validateDisplayName(displayName) {
  if (displayName === undefined) {
    return { provided: false, value: undefined };
  }
  if (displayName === null) {
    return { provided: true, value: null };
  }
  if (typeof displayName !== 'string') {
    throw new HttpError(400, 'displayName must be a string or null');
  }
  const trimmed = displayName.trim();
  if (trimmed.length < 1 || trimmed.length > 60) {
    throw new HttpError(400, 'displayName must be between 1 and 60 characters');
  }
  return { provided: true, value: trimmed };
}

function validateAvatarUrl(avatarUrl) {
  if (avatarUrl === undefined) {
    return { provided: false, value: undefined };
  }
  if (avatarUrl === null) {
    return { provided: true, value: null };
  }
  if (typeof avatarUrl !== 'string') {
    throw new HttpError(400, 'avatarUrl must be a valid http or https URL');
  }
  const trimmed = avatarUrl.trim();
  if (!trimmed) {
    return { provided: true, value: null };
  }

  let parsed;
  try {
    parsed = new URL(trimmed);
  } catch {
    throw new HttpError(400, 'avatarUrl must be a valid http or https URL');
  }

  if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
    throw new HttpError(400, 'avatarUrl must be a valid http or https URL');
  }
  return { provided: true, value: parsed.toString() };
}

export async function getLocalProfileOverride(userId) {
  if (!userId) {
    return null;
  }
  const state = await profileStore.read();
  const profiles = state?.profiles && typeof state.profiles === 'object' ? state.profiles : {};
  const record = profiles[userId];
  if (!record || typeof record !== 'object') {
    return null;
  }
  return {
    displayName: record.displayName ?? null,
    avatarUrl: record.avatarUrl ?? null,
    role: typeof record.role === 'string' ? record.role : undefined,
  };
}

export async function updateUserProfile({ user, displayName, avatarUrl, accessToken = null }) {
  if (!user?.id) {
    throw new HttpError(401, 'Authentication required', 'Unauthorized');
  }

  const parsedDisplayName = validateDisplayName(displayName);
  const parsedAvatarUrl = validateAvatarUrl(avatarUrl);

  if (env.hasDatabaseUrl) {
    const nextDisplayName = parsedDisplayName.provided
      ? parsedDisplayName.value
      : (user.displayName ?? null);
    const nextAvatarUrl = parsedAvatarUrl.provided
      ? parsedAvatarUrl.value
      : (user.avatarUrl ?? null);

    const result = await query(
      `INSERT INTO movie.profiles (id, display_name, avatar_url)
       VALUES ($1, $2, $3)
       ON CONFLICT (id)
       DO UPDATE SET
         display_name = EXCLUDED.display_name,
         avatar_url = EXCLUDED.avatar_url
       RETURNING id, display_name, avatar_url, role`,
      [user.id, nextDisplayName, nextAvatarUrl]
    );

    const row = result.rows[0];
    invalidateUserProfileCache(user.id);
    return {
      id: user.id,
      email: user.email ?? null,
      displayName: row?.display_name ?? null,
      avatarUrl: row?.avatar_url ?? null,
      role: row?.role ?? user.role ?? 'viewer',
    };
  }

  if (!env.hasDatabaseUrl && isSupabaseRestEnabled() && accessToken) {
    const nextDisplayName = parsedDisplayName.provided
      ? parsedDisplayName.value
      : (user.displayName ?? null);
    const nextAvatarUrl = parsedAvatarUrl.provided
      ? parsedAvatarUrl.value
      : (user.avatarUrl ?? null);

    const row = await supabaseRpc(
      'rpc_upsert_own_profile',
      {
        p_display_name: nextDisplayName,
        p_avatar_url: nextAvatarUrl,
      },
      { accessToken }
    );
    invalidateUserProfileCache(user.id);
    return {
      id: user.id,
      email: user.email ?? null,
      displayName: row && 'display_name' in row ? row.display_name : nextDisplayName,
      avatarUrl: row && 'avatar_url' in row ? row.avatar_url : nextAvatarUrl,
      role: row?.role ?? user.role ?? 'viewer',
    };
  }

  return profileStore.mutate((state) => {
    if (!state.profiles || typeof state.profiles !== 'object') {
      state.profiles = {};
    }
    const existing = state.profiles[user.id];
    const resolvedDisplayName = parsedDisplayName.provided
      ? parsedDisplayName.value
      : existing && 'displayName' in existing
        ? existing.displayName
        : (user.displayName ?? null);
    const resolvedAvatarUrl = parsedAvatarUrl.provided
      ? parsedAvatarUrl.value
      : existing && 'avatarUrl' in existing
        ? existing.avatarUrl
        : (user.avatarUrl ?? null);

    const saved = {
      ...(existing && typeof existing === 'object' ? existing : {}),
      displayName: resolvedDisplayName,
      avatarUrl: resolvedAvatarUrl,
      updatedAt: new Date().toISOString(),
    };
    state.profiles[user.id] = saved;
    invalidateUserProfileCache(user.id);

    return {
      id: user.id,
      email: user.email ?? null,
      displayName: saved.displayName,
      avatarUrl: saved.avatarUrl,
      role: saved.role ?? user.role ?? 'viewer',
    };
  });
}

export async function deleteOwnAccountData({ user, accessToken = null } = {}) {
  if (!user?.id) {
    throw new HttpError(401, 'Authentication required', 'Unauthorized');
  }

  await Promise.all([
    purgeUserActivityData({ userId: user.id, accessToken }),
    purgeUserNotificationsAndReminders({ userId: user.id, accessToken }),
    purgeUserDevices({ userId: user.id, accessToken }),
  ]);

  if (env.hasDatabaseUrl) {
    await query(
      `UPDATE movie.profiles
       SET display_name = NULL,
           avatar_url = NULL,
           updated_at = now()
       WHERE id = $1`,
      [user.id]
    );
  } else if (isSupabaseRestEnabled() && accessToken) {
    await supabaseRpc(
      'rpc_upsert_own_profile',
      {
        p_display_name: null,
        p_avatar_url: null,
      },
      { accessToken }
    );
  } else {
    await profileStore.mutate((state) => {
      if (!state.profiles || typeof state.profiles !== 'object') {
        state.profiles = {};
      }
      state.profiles[user.id] = {
        displayName: null,
        avatarUrl: null,
        updatedAt: new Date().toISOString(),
      };
      return true;
    });
  }

  invalidateUserProfileCache(user.id);
  clearLiveLeasesForUser(user.id);
  if (redis.isConfigured()) {
    await redis.clearUserLeases(user.id).catch(() => {});
  }

  return { deleted: true };
}

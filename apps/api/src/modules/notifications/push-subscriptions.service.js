import crypto from 'node:crypto';
import path from 'node:path';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest } from '../../database/supabase-rest.js';
import { decodeBase64UrlStrict, getPushDeliveryStatus } from './web-push.service.js';

export { getPushDeliveryStatus };

export const MAX_PUSH_SUBSCRIPTIONS_PER_USER = 20;

const pushSubscriptionsStore = createJsonStore(
  () => path.join(env.dataDir, 'push-subscriptions.json'),
  () => ({ subscriptions: [] })
);

function isMissingTableError(err) {
  if (!err) return false;
  if (err.code === '42P01' || err.statusCode === 404) return true;
  return /PGRST205|relation .* does not exist|Could not find the table/i.test(String(err.message || ''));
}

function cleanPushText(value, maxLength) {
  if (typeof value !== 'string') {
    return null;
  }
  const clean = value.replace(/[\r\n\u0000-\u001f\u007f]+/g, ' ').trim();
  if (!clean) {
    return null;
  }
  return clean.slice(0, maxLength);
}

function mapPushSubscriptionRow(row) {
  return {
    id: row.id,
    userId: row.user_id ?? row.userId,
    endpoint: row.endpoint,
    keys: {
      p256dh: row.p256dh ?? row.keys?.p256dh ?? '',
      auth: row.auth ?? row.keys?.auth ?? '',
    },
    deviceLabel: row.device_label ?? row.deviceLabel ?? null,
    createdAt:
      row.created_at instanceof Date
        ? row.created_at.toISOString()
        : (row.created_at ?? row.createdAt),
    updatedAt:
      row.updated_at instanceof Date
        ? row.updated_at.toISOString()
        : (row.updated_at ?? row.updatedAt),
  };
}

function validatePushKeys(keys) {
  if (!keys || typeof keys !== 'object' || Array.isArray(keys)) {
    throw new HttpError(400, 'Push subscription keys are required');
  }
  const p256dh = typeof keys.p256dh === 'string' ? keys.p256dh.trim() : '';
  const auth = typeof keys.auth === 'string' ? keys.auth.trim() : '';
  if (p256dh.length < 16 || p256dh.length > 256) {
    throw new HttpError(400, 'Valid keys.p256dh is required');
  }
  const p256dhBuf = decodeBase64UrlStrict(p256dh);
  if (!p256dhBuf || p256dhBuf.length !== 65 || p256dhBuf[0] !== 0x04) {
    throw new HttpError(400, 'keys.p256dh must be a valid 65-byte uncompressed P-256 public key');
  }

  if (auth.length < 8 || auth.length > 128) {
    throw new HttpError(400, 'Valid keys.auth is required');
  }
  const authBuf = decodeBase64UrlStrict(auth);
  if (!authBuf || authBuf.length !== 16) {
    throw new HttpError(400, 'keys.auth must be a valid 16-byte authentication secret');
  }

  return { p256dh, auth };
}

function normalizeEndpointUrlStrict(rawEndpoint) {
  const trimmed = typeof rawEndpoint === 'string' ? rawEndpoint.trim() : '';
  if (!trimmed || trimmed.length > 1000) {
    throw new HttpError(400, 'endpoint is required');
  }
  try {
    return new URL(trimmed).toString();
  } catch {
    throw new HttpError(400, 'Valid push subscription endpoint URL is required');
  }
}

export async function upsertPushSubscription({
  userId,
  endpoint,
  keys,
  deviceLabel = null,
  userAgent = null,
  accessToken = null,
} = {}) {
  const cleanUserId = typeof userId === 'string' ? userId.trim() : '';
  if (!cleanUserId) {
    throw new HttpError(401, 'Authentication required', 'Unauthorized');
  }

  const rawEndpoint = typeof endpoint === 'string' ? endpoint.trim() : '';
  if (!rawEndpoint || rawEndpoint.length > 1000) {
    throw new HttpError(400, 'Valid push subscription endpoint is required');
  }
  const parsedUrl = await assertSafeExternalUrl(rawEndpoint);
  if (parsedUrl.protocol !== 'https:') {
    throw new HttpError(400, 'Push subscription endpoint must use HTTPS');
  }
  const cleanEndpoint = parsedUrl.toString();

  const { p256dh, auth } = validatePushKeys(keys);
  const cleanDeviceLabel = cleanPushText(deviceLabel, 120);
  const cleanUserAgent = cleanPushText(userAgent, 255);
  const nowIso = new Date().toISOString();

  let saved;
  if (isSupabaseRestEnabled() && accessToken) {
    const existingRows = await supabaseRestRequest('push_subscriptions', {
      method: 'GET',
      query: {
        user_id: `eq.${cleanUserId}`,
        endpoint: `eq.${cleanEndpoint}`,
        select: 'id',
        limit: '1',
      },
      accessToken,
    });
    const existing = Array.isArray(existingRows) ? existingRows[0] : existingRows;
    if (existing?.id) {
      const patched = await supabaseRestRequest('push_subscriptions', {
        method: 'PATCH',
        query: {
          id: `eq.${existing.id}`,
          user_id: `eq.${cleanUserId}`,
        },
        body: {
          p256dh,
          auth,
          ...(cleanDeviceLabel !== null ? { device_label: cleanDeviceLabel } : {}),
          ...(cleanUserAgent !== null ? { user_agent: cleanUserAgent } : {}),
          updated_at: nowIso,
        },
        accessToken,
        prefer: 'return=representation',
      });
      saved = mapPushSubscriptionRow(Array.isArray(patched) ? patched[0] : patched);
    } else {
      const inserted = await supabaseRestRequest('push_subscriptions', {
        method: 'POST',
        body: {
          user_id: cleanUserId,
          endpoint: cleanEndpoint,
          p256dh,
          auth,
          device_label: cleanDeviceLabel,
          user_agent: cleanUserAgent,
          updated_at: nowIso,
        },
        accessToken,
        prefer: 'return=representation',
      });
      saved = mapPushSubscriptionRow(Array.isArray(inserted) ? inserted[0] : inserted);

      const allUserSubs = await supabaseRestRequest('push_subscriptions', {
        method: 'GET',
        query: {
          user_id: `eq.${cleanUserId}`,
          select: 'id',
          order: 'updated_at.desc',
          limit: '100',
        },
        accessToken,
      }).catch(() => []);
      if (Array.isArray(allUserSubs) && allUserSubs.length > MAX_PUSH_SUBSCRIPTIONS_PER_USER) {
        const overflowIds = allUserSubs
          .slice(MAX_PUSH_SUBSCRIPTIONS_PER_USER)
          .map((row) => row?.id)
          .filter(Boolean);
        if (overflowIds.length > 0) {
          await supabaseRestRequest('push_subscriptions', {
            method: 'DELETE',
            query: {
              user_id: `eq.${cleanUserId}`,
              id: `in.(${overflowIds.join(',')})`,
            },
            accessToken,
          }).catch(() => {});
        }
      }
    }
  } else if (env.hasDatabaseUrl) {
    const res = await query(
      `INSERT INTO movie.push_subscriptions (
         user_id, endpoint, p256dh, auth, device_label, user_agent, updated_at
       )
       VALUES ($1, $2, $3, $4, $5, $6, now())
       ON CONFLICT (user_id, endpoint)
       DO UPDATE SET
         p256dh = EXCLUDED.p256dh,
         auth = EXCLUDED.auth,
         device_label = COALESCE(EXCLUDED.device_label, movie.push_subscriptions.device_label),
         user_agent = COALESCE(EXCLUDED.user_agent, movie.push_subscriptions.user_agent),
         updated_at = now()
       RETURNING id, user_id, endpoint, p256dh, auth, device_label, user_agent, created_at, updated_at`,
      [cleanUserId, cleanEndpoint, p256dh, auth, cleanDeviceLabel, cleanUserAgent]
    );
    saved = mapPushSubscriptionRow(res.rows[0]);

    await query(
      `DELETE FROM movie.push_subscriptions
       WHERE id IN (
         SELECT id
         FROM movie.push_subscriptions
         WHERE user_id = $1
         ORDER BY updated_at DESC, created_at DESC, id DESC
         OFFSET $2
       )`,
      [cleanUserId, MAX_PUSH_SUBSCRIPTIONS_PER_USER]
    );
  } else {
    saved = await pushSubscriptionsStore.mutate((state) => {
      if (!Array.isArray(state.subscriptions)) {
        state.subscriptions = [];
      }
      const existing = state.subscriptions.find(
        (item) => item.userId === cleanUserId && item.endpoint === cleanEndpoint
      );
      if (existing) {
        existing.p256dh = p256dh;
        existing.auth = auth;
        if (cleanDeviceLabel !== null) existing.deviceLabel = cleanDeviceLabel;
        if (cleanUserAgent !== null) existing.userAgent = cleanUserAgent;
        existing.updatedAt = nowIso;
        return mapPushSubscriptionRow(existing);
      }

      const created = {
        id: crypto.randomUUID(),
        userId: cleanUserId,
        endpoint: cleanEndpoint,
        p256dh,
        auth,
        deviceLabel: cleanDeviceLabel,
        userAgent: cleanUserAgent,
        createdAt: nowIso,
        updatedAt: nowIso,
      };
      state.subscriptions.unshift(created);

      const userItems = state.subscriptions.filter((item) => item.userId === cleanUserId);
      if (userItems.length > MAX_PUSH_SUBSCRIPTIONS_PER_USER) {
        const overflowIds = new Set(
          userItems.slice(MAX_PUSH_SUBSCRIPTIONS_PER_USER).map((item) => item.id)
        );
        state.subscriptions = state.subscriptions.filter((item) => !overflowIds.has(item.id));
      }

      return mapPushSubscriptionRow(created);
    });
  }

  return {
    ...saved,
    delivery: getPushDeliveryStatus(),
  };
}

export async function deletePushSubscription({
  userId,
  endpoint,
  accessToken = null,
} = {}) {
  const cleanUserId = typeof userId === 'string' ? userId.trim() : '';
  if (!cleanUserId) {
    throw new HttpError(401, 'Authentication required', 'Unauthorized');
  }
  const cleanEndpoint = normalizeEndpointUrlStrict(endpoint);

  if (isSupabaseRestEnabled() && accessToken) {
    const deleted = await supabaseRestRequest('push_subscriptions', {
      method: 'DELETE',
      query: {
        user_id: `eq.${cleanUserId}`,
        endpoint: `eq.${cleanEndpoint}`,
      },
      accessToken,
      prefer: 'return=representation',
    });
    const removedCount = Array.isArray(deleted) ? deleted.length : deleted ? 1 : 0;
    return { deleted: true, removedCount };
  }

  if (env.hasDatabaseUrl) {
    const res = await query(
      `DELETE FROM movie.push_subscriptions
       WHERE user_id = $1 AND endpoint = $2`,
      [cleanUserId, cleanEndpoint]
    );
    return { deleted: true, removedCount: res.rowCount ?? 0 };
  }

  const removedCount = await pushSubscriptionsStore.mutate((state) => {
    const list = Array.isArray(state.subscriptions) ? state.subscriptions : [];
    const before = list.length;
    state.subscriptions = list.filter(
      (item) => !(item.userId === cleanUserId && item.endpoint === cleanEndpoint)
    );
    return before - state.subscriptions.length;
  });
  return { deleted: true, removedCount };
}

export async function listUserPushSubscriptions(userId, { accessToken = null } = {}) {
  const cleanUserId = typeof userId === 'string' ? userId.trim() : '';
  if (!cleanUserId) {
    return [];
  }

  if (isSupabaseRestEnabled() && accessToken) {
    try {
      const rows = await supabaseRestRequest('push_subscriptions', {
        method: 'GET',
        query: {
          user_id: `eq.${cleanUserId}`,
          select: 'id,user_id,endpoint,p256dh,auth,device_label,created_at,updated_at',
          order: 'updated_at.desc',
          limit: String(MAX_PUSH_SUBSCRIPTIONS_PER_USER),
        },
        accessToken,
      });
      return (Array.isArray(rows) ? rows : []).map(mapPushSubscriptionRow);
    } catch (err) {
      if (isMissingTableError(err)) return [];
      throw err;
    }
  }

  if (env.hasDatabaseUrl) {
    try {
      const res = await query(
        `SELECT id, user_id, endpoint, p256dh, auth, device_label, created_at, updated_at
         FROM movie.push_subscriptions
         WHERE user_id = $1
         ORDER BY updated_at DESC
         LIMIT $2`,
        [cleanUserId, MAX_PUSH_SUBSCRIPTIONS_PER_USER]
      );
      return res.rows.map(mapPushSubscriptionRow);
    } catch (err) {
      if (isMissingTableError(err)) return [];
      throw err;
    }
  }

  const state = await pushSubscriptionsStore.read();
  const list = Array.isArray(state.subscriptions) ? state.subscriptions : [];
  return list
    .filter((item) => item.userId === cleanUserId)
    .sort((a, b) => Date.parse(b.updatedAt || 0) - Date.parse(a.updatedAt || 0))
    .slice(0, MAX_PUSH_SUBSCRIPTIONS_PER_USER)
    .map(mapPushSubscriptionRow);
}

export async function purgeUserPushSubscriptions({ userId, accessToken = null } = {}) {
  const cleanUserId = typeof userId === 'string' ? userId.trim() : '';
  if (!cleanUserId) {
    return;
  }

  if (isSupabaseRestEnabled() && accessToken) {
    await supabaseRestRequest('push_subscriptions', {
      method: 'DELETE',
      query: { user_id: `eq.${cleanUserId}` },
      accessToken,
    }).catch((err) => {
      if (!isMissingTableError(err)) throw err;
    });
    return;
  }

  if (env.hasDatabaseUrl) {
    await query(`DELETE FROM movie.push_subscriptions WHERE user_id = $1`, [cleanUserId]).catch(
      (err) => {
        if (!isMissingTableError(err)) throw err;
      }
    );
    return;
  }

  await pushSubscriptionsStore.mutate((state) => {
    state.subscriptions = (Array.isArray(state.subscriptions) ? state.subscriptions : []).filter(
      (item) => item.userId !== cleanUserId
    );
    return true;
  });
}

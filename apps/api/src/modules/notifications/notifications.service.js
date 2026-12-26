import crypto from 'node:crypto';
import path from 'node:path';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest } from '../../database/supabase-rest.js';
import {
  MAX_PUSH_SUBSCRIPTIONS_PER_USER,
  deletePushSubscription,
  getPushDeliveryStatus,
  listUserPushSubscriptions,
  purgeUserPushSubscriptions,
  upsertPushSubscription,
} from './push-subscriptions.service.js';
import {
  clearReminderTitleCacheForTests,
  deleteTitleReminder,
  listTitleReminders,
  syncTitleReminderAlerts,
  upsertTitleReminder,
} from './reminders.service.js';
import {
  buildWebPushPayload,
  isWebPushConfigured,
  sendWebPushNotification,
  sendWebPushToSubscriptions,
} from './web-push.service.js';

export {
  MAX_PUSH_SUBSCRIPTIONS_PER_USER,
  buildWebPushPayload,
  clearReminderTitleCacheForTests,
  deletePushSubscription,
  deleteTitleReminder,
  getPushDeliveryStatus,
  isWebPushConfigured,
  listTitleReminders,
  listUserPushSubscriptions,
  purgeUserPushSubscriptions,
  sendWebPushNotification,
  sendWebPushToSubscriptions,
  syncTitleReminderAlerts,
  upsertPushSubscription,
  upsertTitleReminder,
};

const VALID_CATEGORIES = new Set([
  'episode_update',
  'comment_reply',
  'billing',
  'watch_party',
  'system',
  'support',
]);
const MAX_LOCAL_BROADCAST_READS_PER_ACTOR = 500;
const MAX_FALLBACK_BROADCAST_ACTORS = 2000;

export const notificationsStore = createJsonStore(
  () => path.join(env.dataDir, 'notifications.json'),
  () => ({ notifications: [], reminders: [], broadcastReads: {} })
);

const fallbackBroadcastReadsByActor = new Map();
let eventsBusPromise = null;

function buildActorKey({ userId = null, deviceFingerprint = null }) {
  if (userId) return `u:${userId}`;
  if (deviceFingerprint) return `fp:${deviceFingerprint}`;
  return null;
}

function isBroadcastNotification(row) {
  const uid = row?.user_id !== undefined ? row.user_id : row?.userId;
  const fp = row?.device_fingerprint !== undefined ? row.device_fingerprint : row?.deviceFingerprint;
  return (uid === null || uid === undefined) && (fp === null || fp === undefined);
}

function isMissingTableError(err) {
  if (!err) return false;
  if (err.code === '42P01' || err.statusCode === 404) return true;
  return /PGRST205|relation .* does not exist|Could not find the table/i.test(String(err.message || ''));
}

function isCategoryConstraintError(err) {
  if (!err) return false;
  if (err.code === '23514') return true;
  return err.statusCode === 400 && /category|check constraint/i.test(String(err.message || ''));
}

function getFallbackBroadcastReadSet(actorKey) {
  if (!actorKey) return null;
  return fallbackBroadcastReadsByActor.get(actorKey) || null;
}

function recordFallbackBroadcastReads(actorKey, notificationIds) {
  if (!actorKey || !Array.isArray(notificationIds) || notificationIds.length === 0) {
    return 0;
  }
  let set = fallbackBroadcastReadsByActor.get(actorKey);
  if (set) {
    fallbackBroadcastReadsByActor.delete(actorKey);
    fallbackBroadcastReadsByActor.set(actorKey, set);
  } else {
    while (fallbackBroadcastReadsByActor.size >= MAX_FALLBACK_BROADCAST_ACTORS) {
      const oldest = fallbackBroadcastReadsByActor.keys().next().value;
      if (oldest === undefined) break;
      fallbackBroadcastReadsByActor.delete(oldest);
    }
    set = new Set();
    fallbackBroadcastReadsByActor.set(actorKey, set);
  }
  let added = 0;
  for (const id of notificationIds) {
    if (id && !set.has(id)) {
      set.add(id);
      added += 1;
    }
  }
  while (set.size > MAX_LOCAL_BROADCAST_READS_PER_ACTOR) {
    const oldestId = set.values().next().value;
    if (oldestId === undefined) break;
    set.delete(oldestId);
  }
  return added;
}

async function loadEventsBus() {
  eventsBusPromise ??= import('../../common/events.bus.js').catch(() => null);
  return eventsBusPromise;
}

async function emitUserRealtimeEvent(userId, eventType, payload) {
  if (!userId) return;
  try {
    const bus = await loadEventsBus();
    bus?.publishUserEvent?.(userId, eventType, payload);
  } catch {
    // Non-fatal realtime event dispatch
  }
}

async function emitSystemRealtimeBroadcast(eventType, payload) {
  try {
    const bus = await loadEventsBus();
    bus?.broadcastSystemEvent?.(eventType, payload);
  } catch {
    // Non-fatal realtime broadcast dispatch
  }
}

async function dispatchWebPushForUser(userId, notification, accessToken = null) {
  if (!userId || !notification || !isWebPushConfigured()) {
    return;
  }
  try {
    const subscriptions = await listUserPushSubscriptions(userId, { accessToken });
    if (!Array.isArray(subscriptions) || subscriptions.length === 0) {
      return;
    }
    const pushPayload = buildWebPushPayload(notification);
    await sendWebPushToSubscriptions(subscriptions, pushPayload, {
      onExpired: async (sub) => {
        if (!sub?.endpoint) return;
        await deletePushSubscription({
          userId,
          endpoint: sub.endpoint,
          accessToken,
        }).catch(() => {});
      },
    });
  } catch {
    // Non-blocking background push delivery
  }
}

function mapNotificationRow(row, isReadOverride = undefined) {
  return {
    id: row.id,
    userId: row.user_id ?? null,
    deviceFingerprint: row.device_fingerprint ?? null,
    category: row.category,
    title: row.title,
    body: row.body,
    actionUrl: row.action_url ?? null,
    isRead: isReadOverride !== undefined ? Boolean(isReadOverride) : Boolean(row.is_read),
    createdAt: row.created_at instanceof Date ? row.created_at.toISOString() : row.created_at,
  };
}

export async function createNotification({
  userId = null,
  deviceFingerprint = null,
  category,
  type = null,
  title,
  body,
  message = null,
  actionUrl = null,
  accessToken = null,
}) {
  const rawCategory = category ?? type ?? 'system';
  const safeCategory = VALID_CATEGORIES.has(rawCategory) ? rawCategory : 'system';
  const cleanTitle = typeof title === 'string' ? title.trim().slice(0, 140) : '';
  const rawBody = body ?? message;
  const cleanBody = typeof rawBody === 'string' ? rawBody.trim().slice(0, 600) : '';
  const cleanUrl =
    typeof actionUrl === 'string' && actionUrl.trim() ? actionUrl.trim().slice(0, 300) : null;

  if (!cleanTitle || !cleanBody) {
    throw new HttpError(400, 'Notification title and body are required');
  }

  let created;
  if (isSupabaseRestEnabled() && accessToken && userId) {
    const insertRest = (cat) =>
      supabaseRestRequest('user_notifications', {
        method: 'POST',
        body: {
          user_id: userId,
          device_fingerprint: null,
          category: cat,
          title: cleanTitle,
          body: cleanBody,
          action_url: cleanUrl,
        },
        accessToken,
        prefer: 'return=representation',
      });
    let rows;
    try {
      rows = await insertRest(safeCategory);
    } catch (err) {
      if (safeCategory === 'comment_reply' && isCategoryConstraintError(err)) {
        rows = await insertRest('system');
      } else {
        throw err;
      }
    }
    const row = Array.isArray(rows) ? rows[0] : rows;
    created = mapNotificationRow(row);
  } else if (env.hasDatabaseUrl) {
    const insertSql = (cat) =>
      query(
        `INSERT INTO movie.user_notifications (
           user_id, device_fingerprint, category, title, body, action_url
         )
         VALUES ($1, $2, $3, $4, $5, $6)
         RETURNING id, user_id, device_fingerprint, category, title, body, action_url, is_read, created_at`,
        [userId, userId ? null : deviceFingerprint, cat, cleanTitle, cleanBody, cleanUrl]
      );
    let res;
    try {
      res = await insertSql(safeCategory);
    } catch (err) {
      if (safeCategory === 'comment_reply' && isCategoryConstraintError(err)) {
        res = await insertSql('system');
      } else {
        throw err;
      }
    }
    created = mapNotificationRow(res.rows[0]);
  } else {
    created = await notificationsStore.mutate((state) => {
      if (!Array.isArray(state.notifications)) state.notifications = [];
      const entry = {
        id: crypto.randomUUID(),
        userId: userId ?? null,
        deviceFingerprint: userId ? null : deviceFingerprint ?? null,
        category: safeCategory,
        title: cleanTitle,
        body: cleanBody,
        actionUrl: cleanUrl,
        isRead: false,
        createdAt: new Date().toISOString(),
      };
      state.notifications.unshift(entry);
      if (state.notifications.length > 1000) {
        state.notifications.length = 1000;
      }
      return { ...entry };
    });
  }

  if (userId && created) {
    void emitUserRealtimeEvent(userId, 'notification', created);
    void dispatchWebPushForUser(userId, created, accessToken);
  }
  return created;
}

export async function listNotifications({
  userId = null,
  deviceFingerprint = null,
  limit = 30,
  accessToken = null,
} = {}) {
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 30;
  if (!userId && !deviceFingerprint) {
    return { items: [], unreadCount: 0 };
  }
  const actorKey = buildActorKey({ userId, deviceFingerprint });

  if (isSupabaseRestEnabled() && accessToken && userId) {
    const rows = await supabaseRestRequest('user_notifications', {
      method: 'GET',
      query: {
        or: `(user_id.eq.${userId},and(user_id.is.null,device_fingerprint.is.null))`,
        select: 'id,user_id,device_fingerprint,category,title,body,action_url,is_read,created_at',
        order: 'created_at.desc',
        limit: String(safeLimit),
      },
      accessToken,
    });
    const rawList = Array.isArray(rows) ? rows : [];
    const broadcastIds = rawList
      .filter((row) => isBroadcastNotification(row) && row?.id)
      .map((row) => row.id);

    const readBroadcastIds = new Set(getFallbackBroadcastReadSet(actorKey) || []);
    if (broadcastIds.length > 0) {
      try {
        const receipts = await supabaseRestRequest('notification_broadcast_reads', {
          method: 'GET',
          query: {
            user_id: `eq.${userId}`,
            notification_id: `in.(${broadcastIds.join(',')})`,
            select: 'notification_id',
          },
          accessToken,
        });
        for (const r of Array.isArray(receipts) ? receipts : []) {
          if (r?.notification_id) readBroadcastIds.add(r.notification_id);
        }
      } catch (err) {
        if (!isMissingTableError(err)) throw err;
      }
    }

    const items = rawList.map((row) =>
      isBroadcastNotification(row)
        ? mapNotificationRow(row, readBroadcastIds.has(row.id))
        : mapNotificationRow(row)
    );
    return {
      items,
      unreadCount: items.filter((item) => !item.isRead).length,
    };
  }

  if (env.hasDatabaseUrl) {
    if (userId) {
      let res;
      let usedBroadcastTable = true;
      try {
        res = await query(
          `SELECT n.id, n.user_id, n.device_fingerprint, n.category, n.title, n.body, n.action_url,
                  CASE
                    WHEN n.user_id IS NULL AND n.device_fingerprint IS NULL
                      THEN (r.notification_id IS NOT NULL)
                    ELSE n.is_read
                  END AS is_read,
                  n.created_at
           FROM movie.user_notifications n
           LEFT JOIN movie.notification_broadcast_reads r
             ON r.notification_id = n.id AND r.user_id = $1
           WHERE n.user_id = $1 OR (n.user_id IS NULL AND n.device_fingerprint IS NULL)
           ORDER BY n.created_at DESC
           LIMIT $2`,
          [userId, safeLimit]
        );
      } catch (err) {
        if (!isMissingTableError(err)) throw err;
        usedBroadcastTable = false;
        res = await query(
          `SELECT id, user_id, device_fingerprint, category, title, body, action_url, is_read, created_at
           FROM movie.user_notifications
           WHERE user_id = $1 OR (user_id IS NULL AND device_fingerprint IS NULL)
           ORDER BY created_at DESC
           LIMIT $2`,
          [userId, safeLimit]
        );
      }
      const fallbackSet = getFallbackBroadcastReadSet(actorKey);
      const items = res.rows.map((row) => {
        if (!usedBroadcastTable && isBroadcastNotification(row)) {
          return mapNotificationRow(row, Boolean(fallbackSet?.has(row.id)));
        }
        return mapNotificationRow(row);
      });
      return {
        items,
        unreadCount: items.filter((item) => !item.isRead).length,
      };
    }

    const res = await query(
      `SELECT id, user_id, device_fingerprint, category, title, body, action_url, is_read, created_at
       FROM movie.user_notifications
       WHERE (user_id IS NULL AND device_fingerprint = $1)
          OR (user_id IS NULL AND device_fingerprint IS NULL)
       ORDER BY created_at DESC
       LIMIT $2`,
      [deviceFingerprint, safeLimit]
    );
    const fallbackSet = getFallbackBroadcastReadSet(actorKey);
    const items = res.rows.map((row) => {
      if (isBroadcastNotification(row)) {
        return mapNotificationRow(row, Boolean(fallbackSet?.has(row.id)));
      }
      return mapNotificationRow(row);
    });
    return {
      items,
      unreadCount: items.filter((item) => !item.isRead).length,
    };
  }

  const state = await notificationsStore.read();
  const raw = Array.isArray(state.notifications) ? state.notifications : [];
  const broadcastReadIds = new Set(
    Array.isArray(state.broadcastReads?.[actorKey]) ? state.broadcastReads[actorKey] : []
  );
  const filtered = raw.filter((item) => {
    if (isBroadcastNotification(item)) return true;
    if (userId && item.userId === userId) return true;
    if (!userId && deviceFingerprint && item.deviceFingerprint === deviceFingerprint) return true;
    return false;
  });
  const items = filtered.slice(0, safeLimit).map((item) => ({
    ...item,
    isRead: isBroadcastNotification(item) ? broadcastReadIds.has(item.id) : Boolean(item.isRead),
  }));
  return {
    items,
    unreadCount: items.filter((item) => !item.isRead).length,
  };
}

export async function markNotificationRead({
  notificationId,
  userId = null,
  deviceFingerprint = null,
  accessToken = null,
}) {
  if (!notificationId || typeof notificationId !== 'string') {
    throw new HttpError(400, 'Invalid notificationId');
  }
  if (!userId && !deviceFingerprint) {
    throw new HttpError(400, 'Identity or deviceFingerprint required');
  }
  const actorKey = buildActorKey({ userId, deviceFingerprint });

  if (isSupabaseRestEnabled() && accessToken && userId) {
    const rows = await supabaseRestRequest('user_notifications', {
      method: 'PATCH',
      query: {
        id: `eq.${notificationId}`,
        user_id: `eq.${userId}`,
      },
      body: { is_read: true },
      accessToken,
      prefer: 'return=representation',
    });
    if (Array.isArray(rows) && rows.length > 0) {
      return { updated: true };
    }

    const broadcastRows = await supabaseRestRequest('user_notifications', {
      method: 'GET',
      query: {
        id: `eq.${notificationId}`,
        user_id: 'is.null',
        device_fingerprint: 'is.null',
        select: 'id',
        limit: '1',
      },
      accessToken,
    });
    if (!Array.isArray(broadcastRows) || broadcastRows.length === 0) {
      throw new HttpError(404, 'Notification not found');
    }

    try {
      await supabaseRestRequest('notification_broadcast_reads', {
        method: 'POST',
        query: { on_conflict: 'notification_id,user_id' },
        body: {
          notification_id: notificationId,
          user_id: userId,
          read_at: new Date().toISOString(),
        },
        accessToken,
        prefer: 'resolution=merge-duplicates,return=representation',
      });
    } catch (err) {
      if (!isMissingTableError(err)) throw err;
      recordFallbackBroadcastReads(actorKey, [notificationId]);
    }
    return { updated: true };
  }

  if (env.hasDatabaseUrl) {
    if (userId) {
      const personalRes = await query(
        `UPDATE movie.user_notifications
         SET is_read = true
         WHERE id = $1 AND user_id = $2
         RETURNING id`,
        [notificationId, userId]
      );
      if (personalRes.rowCount > 0) {
        return { updated: true };
      }

      const broadcastCheck = await query(
        `SELECT id
         FROM movie.user_notifications
         WHERE id = $1 AND user_id IS NULL AND device_fingerprint IS NULL
         LIMIT 1`,
        [notificationId]
      );
      if (broadcastCheck.rowCount === 0) {
        throw new HttpError(404, 'Notification not found');
      }

      try {
        await query(
          `INSERT INTO movie.notification_broadcast_reads (notification_id, user_id, read_at)
           VALUES ($1, $2, now())
           ON CONFLICT (notification_id, user_id) DO NOTHING`,
          [notificationId, userId]
        );
      } catch (err) {
        if (!isMissingTableError(err)) throw err;
        recordFallbackBroadcastReads(actorKey, [notificationId]);
      }
      return { updated: true };
    }

    const guestRes = await query(
      `UPDATE movie.user_notifications
       SET is_read = true
       WHERE id = $1 AND user_id IS NULL AND device_fingerprint = $2
       RETURNING id`,
      [notificationId, deviceFingerprint]
    );
    if (guestRes.rowCount > 0) {
      return { updated: true };
    }

    const broadcastCheck = await query(
      `SELECT id
       FROM movie.user_notifications
       WHERE id = $1 AND user_id IS NULL AND device_fingerprint IS NULL
       LIMIT 1`,
      [notificationId]
    );
    if (broadcastCheck.rowCount === 0) {
      throw new HttpError(404, 'Notification not found');
    }
    recordFallbackBroadcastReads(actorKey, [notificationId]);
    return { updated: true };
  }

  return notificationsStore.mutate((state) => {
    const list = Array.isArray(state.notifications) ? state.notifications : [];
    const target = list.find(
      (item) =>
        item.id === notificationId &&
        ((userId && item.userId === userId) ||
          (!userId && deviceFingerprint && item.deviceFingerprint === deviceFingerprint) ||
          isBroadcastNotification(item))
    );
    if (!target) {
      throw new HttpError(404, 'Notification not found');
    }
    if (isBroadcastNotification(target)) {
      if (!state.broadcastReads || typeof state.broadcastReads !== 'object') {
        state.broadcastReads = {};
      }
      const existing = Array.isArray(state.broadcastReads[actorKey])
        ? state.broadcastReads[actorKey]
        : [];
      if (!existing.includes(target.id)) {
        existing.push(target.id);
        if (existing.length > MAX_LOCAL_BROADCAST_READS_PER_ACTOR) {
          existing.splice(0, existing.length - MAX_LOCAL_BROADCAST_READS_PER_ACTOR);
        }
      }
      state.broadcastReads[actorKey] = existing;
      return { updated: true };
    }
    target.isRead = true;
    return { updated: true };
  });
}

export async function markAllNotificationsRead({
  userId = null,
  deviceFingerprint = null,
  accessToken = null,
}) {
  if (!userId && !deviceFingerprint) {
    return { updatedCount: 0 };
  }
  const actorKey = buildActorKey({ userId, deviceFingerprint });

  if (isSupabaseRestEnabled() && accessToken && userId) {
    const personalRows = await supabaseRestRequest('user_notifications', {
      method: 'PATCH',
      query: {
        user_id: `eq.${userId}`,
        is_read: 'eq.false',
      },
      body: { is_read: true },
      accessToken,
      prefer: 'return=representation',
    });
    let updatedCount = Array.isArray(personalRows) ? personalRows.length : 0;

    const broadcastRows = await supabaseRestRequest('user_notifications', {
      method: 'GET',
      query: {
        user_id: 'is.null',
        device_fingerprint: 'is.null',
        select: 'id',
        order: 'created_at.desc',
        limit: '100',
      },
      accessToken,
    }).catch(() => []);
    const broadcastIds = (Array.isArray(broadcastRows) ? broadcastRows : [])
      .map((row) => row?.id)
      .filter(Boolean);

    if (broadcastIds.length > 0) {
      try {
        const existingReceipts = await supabaseRestRequest('notification_broadcast_reads', {
          method: 'GET',
          query: {
            user_id: `eq.${userId}`,
            notification_id: `in.(${broadcastIds.join(',')})`,
            select: 'notification_id',
          },
          accessToken,
        });
        const alreadyRead = new Set(
          (Array.isArray(existingReceipts) ? existingReceipts : []).map((r) => r.notification_id)
        );
        const unreadBroadcastIds = broadcastIds.filter((id) => !alreadyRead.has(id));
        if (unreadBroadcastIds.length > 0) {
          const nowIso = new Date().toISOString();
          await supabaseRestRequest('notification_broadcast_reads', {
            method: 'POST',
            query: { on_conflict: 'notification_id,user_id' },
            body: unreadBroadcastIds.map((id) => ({
              notification_id: id,
              user_id: userId,
              read_at: nowIso,
            })),
            accessToken,
            prefer: 'resolution=merge-duplicates,return=representation',
          });
          updatedCount += unreadBroadcastIds.length;
        }
      } catch (err) {
        if (!isMissingTableError(err)) throw err;
        updatedCount += recordFallbackBroadcastReads(actorKey, broadcastIds);
      }
    }

    return { updatedCount };
  }

  if (env.hasDatabaseUrl) {
    if (userId) {
      const personalRes = await query(
        `UPDATE movie.user_notifications
         SET is_read = true
         WHERE is_read = false AND user_id = $1`,
        [userId]
      );
      let updatedCount = personalRes.rowCount || 0;

      try {
        const broadcastRes = await query(
          `INSERT INTO movie.notification_broadcast_reads (notification_id, user_id, read_at)
           SELECT n.id, $1, now()
           FROM movie.user_notifications n
           WHERE n.user_id IS NULL AND n.device_fingerprint IS NULL
           ON CONFLICT (notification_id, user_id) DO NOTHING`,
          [userId]
        );
        updatedCount += broadcastRes.rowCount || 0;
      } catch (err) {
        if (!isMissingTableError(err)) throw err;
        const bcRows = await query(
          `SELECT id
           FROM movie.user_notifications
           WHERE user_id IS NULL AND device_fingerprint IS NULL
           ORDER BY created_at DESC
           LIMIT 200`
        );
        updatedCount += recordFallbackBroadcastReads(
          actorKey,
          bcRows.rows.map((row) => row.id)
        );
      }
      return { updatedCount };
    }

    const guestRes = await query(
      `UPDATE movie.user_notifications
       SET is_read = true
       WHERE is_read = false AND user_id IS NULL AND device_fingerprint = $1`,
      [deviceFingerprint]
    );
    let updatedCount = guestRes.rowCount || 0;
    const bcRows = await query(
      `SELECT id
       FROM movie.user_notifications
       WHERE user_id IS NULL AND device_fingerprint IS NULL
       ORDER BY created_at DESC
       LIMIT 200`
    );
    updatedCount += recordFallbackBroadcastReads(
      actorKey,
      bcRows.rows.map((row) => row.id)
    );
    return { updatedCount };
  }

  return notificationsStore.mutate((state) => {
    const list = Array.isArray(state.notifications) ? state.notifications : [];
    if (!state.broadcastReads || typeof state.broadcastReads !== 'object') {
      state.broadcastReads = {};
    }
    const existingBroadcastReads = new Set(
      Array.isArray(state.broadcastReads[actorKey]) ? state.broadcastReads[actorKey] : []
    );
    let updatedCount = 0;

    for (const item of list) {
      if (isBroadcastNotification(item)) {
        if (!existingBroadcastReads.has(item.id)) {
          existingBroadcastReads.add(item.id);
          updatedCount += 1;
        }
        continue;
      }
      const matches =
        (userId && item.userId === userId) ||
        (!userId && deviceFingerprint && item.deviceFingerprint === deviceFingerprint);
      if (matches && !item.isRead) {
        item.isRead = true;
        updatedCount += 1;
      }
    }

    const nextIds = Array.from(existingBroadcastReads);
    if (nextIds.length > MAX_LOCAL_BROADCAST_READS_PER_ACTOR) {
      state.broadcastReads[actorKey] = nextIds.slice(-MAX_LOCAL_BROADCAST_READS_PER_ACTOR);
    } else {
      state.broadcastReads[actorKey] = nextIds;
    }

    return { updatedCount };
  });
}

export async function broadcastAdminNotification({
  category = 'system',
  title,
  body,
  actionUrl = null,
}) {
  const created = await createNotification({
    userId: null,
    deviceFingerprint: null,
    category,
    title,
    body,
    actionUrl,
  });
  void emitSystemRealtimeBroadcast('notification', created);
  return created;
}

export async function purgeUserNotificationsAndReminders({ userId, accessToken = null }) {
  if (!userId) {
    return;
  }

  fallbackBroadcastReadsByActor.delete(`u:${userId}`);

  if (isSupabaseRestEnabled() && accessToken) {
    await Promise.all([
      supabaseRestRequest('title_reminders', {
        method: 'DELETE',
        query: { user_id: `eq.${userId}` },
        accessToken,
      }),
      supabaseRestRequest('user_notifications', {
        method: 'DELETE',
        query: { user_id: `eq.${userId}` },
        accessToken,
      }),
      supabaseRestRequest('notification_broadcast_reads', {
        method: 'DELETE',
        query: { user_id: `eq.${userId}` },
        accessToken,
      }).catch((err) => {
        if (!isMissingTableError(err)) throw err;
      }),
      purgeUserPushSubscriptions({ userId, accessToken }),
    ]);
    return;
  }

  if (env.hasDatabaseUrl) {
    await query(`DELETE FROM movie.title_reminders WHERE user_id = $1`, [userId]);
    await query(`DELETE FROM movie.user_notifications WHERE user_id = $1`, [userId]);
    await query(`DELETE FROM movie.notification_broadcast_reads WHERE user_id = $1`, [userId]).catch(
      (err) => {
        if (!isMissingTableError(err)) throw err;
      }
    );
    await purgeUserPushSubscriptions({ userId });
    return;
  }

  await notificationsStore.mutate((state) => {
    state.notifications = (Array.isArray(state.notifications) ? state.notifications : []).filter(
      (item) => item.userId !== userId
    );
    state.reminders = (Array.isArray(state.reminders) ? state.reminders : []).filter(
      (item) => item.userId !== userId
    );
    if (state.broadcastReads && typeof state.broadcastReads === 'object') {
      delete state.broadcastReads[`u:${userId}`];
    }
    return true;
  });
  await purgeUserPushSubscriptions({ userId });
}

import crypto from 'node:crypto';
import path from 'node:path';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest } from '../../database/supabase-rest.js';
import { getTitleBySlug } from '../catalog/catalog.service.js';

const VALID_CATEGORIES = new Set(['episode_update', 'billing', 'watch_party', 'system', 'support']);
const VALID_REMINDER_TYPES = new Set(['upcoming_premiere', 'new_episode']);

const notificationsStore = createJsonStore(
  () => path.join(env.dataDir, 'notifications.json'),
  () => ({ notifications: [], reminders: [] })
);

function mapReminderRow(row) {
  return {
    id: row.id,
    userId: row.user_id ?? row.userId ?? null,
    deviceFingerprint: row.device_fingerprint ?? row.deviceFingerprint ?? null,
    titleSlug: row.title_slug ?? row.titleSlug,
    titleName: row.title_name ?? row.titleName,
    posterUrl: row.poster_url ?? row.posterUrl ?? null,
    releaseDate: row.release_date ?? row.releaseDate ?? null,
    releaseLabel: row.release_label ?? row.releaseLabel ?? null,
    reminderType: row.reminder_type ?? row.reminderType ?? 'upcoming_premiere',
    notifiedAt: row.notified_at
      ? (row.notified_at instanceof Date ? row.notified_at.toISOString() : row.notified_at)
      : (row.notifiedAt ?? null),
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

function normalizeReminderActor({ userId = null, deviceFingerprint = null } = {}) {
  const cleanUserId = typeof userId === 'string' && userId.trim() ? userId.trim() : null;
  const cleanFp =
    !cleanUserId && typeof deviceFingerprint === 'string' && deviceFingerprint.trim()
      ? deviceFingerprint.trim()
      : null;
  return { userId: cleanUserId, deviceFingerprint: cleanFp };
}

function isReminderReleaseDue(releaseDate, todayYmd = new Date().toISOString().slice(0, 10)) {
  if (typeof releaseDate !== 'string') {
    return false;
  }
  const clean = releaseDate.trim();
  if (!clean) {
    return false;
  }
  if (/^\d{4}-\d{2}-\d{2}$/.test(clean)) {
    return clean <= todayYmd;
  }
  if (/^\d{4}-\d{2}$/.test(clean)) {
    return clean <= todayYmd.slice(0, 7);
  }
  const parsedMs = Date.parse(clean);
  return Number.isFinite(parsedMs) && parsedMs <= Date.now();
}

function mapNotificationRow(row) {
  return {
    id: row.id,
    userId: row.user_id ?? null,
    deviceFingerprint: row.device_fingerprint ?? null,
    category: row.category,
    title: row.title,
    body: row.body,
    actionUrl: row.action_url ?? null,
    isRead: Boolean(row.is_read),
    createdAt: row.created_at instanceof Date ? row.created_at.toISOString() : row.created_at,
  };
}

export async function createNotification({
  userId = null,
  deviceFingerprint = null,
  category = 'system',
  title,
  body,
  actionUrl = null,
  accessToken = null,
}) {
  const safeCategory = VALID_CATEGORIES.has(category) ? category : 'system';
  const cleanTitle = typeof title === 'string' ? title.trim().slice(0, 140) : '';
  const cleanBody = typeof body === 'string' ? body.trim().slice(0, 600) : '';
  const cleanUrl = typeof actionUrl === 'string' && actionUrl.trim() ? actionUrl.trim().slice(0, 300) : null;

  if (!cleanTitle || !cleanBody) {
    throw new HttpError(400, 'Notification title and body are required');
  }

  if (isSupabaseRestEnabled() && accessToken && userId) {
    const rows = await supabaseRestRequest('user_notifications', {
      method: 'POST',
      body: {
        user_id: userId,
        device_fingerprint: null,
        category: safeCategory,
        title: cleanTitle,
        body: cleanBody,
        action_url: cleanUrl,
      },
      accessToken,
      prefer: 'return=representation',
    });
    const row = Array.isArray(rows) ? rows[0] : rows;
    return mapNotificationRow(row);
  }

  if (env.hasDatabaseUrl) {
    const res = await query(
      `INSERT INTO movie.user_notifications (
         user_id, device_fingerprint, category, title, body, action_url
       )
       VALUES ($1, $2, $3, $4, $5, $6)
       RETURNING id, user_id, device_fingerprint, category, title, body, action_url, is_read, created_at`,
      [userId, userId ? null : deviceFingerprint, safeCategory, cleanTitle, cleanBody, cleanUrl]
    );
    return mapNotificationRow(res.rows[0]);
  }

  return notificationsStore.mutate((state) => {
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
    return entry;
  });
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

  if (isSupabaseRestEnabled() && accessToken && userId) {
    const rows = await supabaseRestRequest('user_notifications', {
      method: 'GET',
      query: {
        or: `(user_id.eq.${userId},user_id.is.null)`,
        select: 'id,user_id,device_fingerprint,category,title,body,action_url,is_read,created_at',
        order: 'created_at.desc',
        limit: String(safeLimit),
      },
      accessToken,
    });
    const items = (Array.isArray(rows) ? rows : []).map(mapNotificationRow);
    return {
      items,
      unreadCount: items.filter((item) => !item.isRead).length,
    };
  }

  if (env.hasDatabaseUrl) {
    const res = userId
      ? await query(
          `SELECT id, user_id, device_fingerprint, category, title, body, action_url, is_read, created_at
           FROM movie.user_notifications
           WHERE user_id = $1 OR (user_id IS NULL AND device_fingerprint IS NULL)
           ORDER BY created_at DESC
           LIMIT $2`,
          [userId, safeLimit]
        )
      : await query(
          `SELECT id, user_id, device_fingerprint, category, title, body, action_url, is_read, created_at
           FROM movie.user_notifications
           WHERE (user_id IS NULL AND device_fingerprint = $1)
              OR (user_id IS NULL AND device_fingerprint IS NULL)
           ORDER BY created_at DESC
           LIMIT $2`,
          [deviceFingerprint, safeLimit]
        );
    const items = res.rows.map(mapNotificationRow);
    return {
      items,
      unreadCount: items.filter((item) => !item.isRead).length,
    };
  }

  const state = await notificationsStore.read();
  const raw = Array.isArray(state.notifications) ? state.notifications : [];
  const filtered = raw.filter((item) => {
    if (item.userId === null && item.deviceFingerprint === null) return true;
    if (userId && item.userId === userId) return true;
    if (!userId && deviceFingerprint && item.deviceFingerprint === deviceFingerprint) return true;
    return false;
  });
  const items = filtered.slice(0, safeLimit);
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
    if (!Array.isArray(rows) || rows.length === 0) {
      throw new HttpError(404, 'Notification not found');
    }
    return { updated: true };
  }

  if (env.hasDatabaseUrl) {
    const res = userId
      ? await query(
          `UPDATE movie.user_notifications
           SET is_read = true
           WHERE id = $1 AND (user_id = $2 OR (user_id IS NULL AND device_fingerprint IS NULL))
           RETURNING id`,
          [notificationId, userId]
        )
      : await query(
          `UPDATE movie.user_notifications
           SET is_read = true
           WHERE id = $1 AND user_id IS NULL AND device_fingerprint = $2
           RETURNING id`,
          [notificationId, deviceFingerprint]
        );
    if (res.rowCount === 0) {
      throw new HttpError(404, 'Notification not found');
    }
    return { updated: true };
  }

  return notificationsStore.mutate((state) => {
    const list = Array.isArray(state.notifications) ? state.notifications : [];
    const target = list.find(
      (item) =>
        item.id === notificationId &&
        ((userId && item.userId === userId) ||
          (!userId && deviceFingerprint && item.deviceFingerprint === deviceFingerprint) ||
          (item.userId === null && item.deviceFingerprint === null))
    );
    if (!target) {
      throw new HttpError(404, 'Notification not found');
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

  if (isSupabaseRestEnabled() && accessToken && userId) {
    const rows = await supabaseRestRequest('user_notifications', {
      method: 'PATCH',
      query: {
        user_id: `eq.${userId}`,
        is_read: 'eq.false',
      },
      body: { is_read: true },
      accessToken,
      prefer: 'return=representation',
    });
    return { updatedCount: Array.isArray(rows) ? rows.length : 0 };
  }

  if (env.hasDatabaseUrl) {
    const res = userId
      ? await query(
          `UPDATE movie.user_notifications
           SET is_read = true
           WHERE is_read = false AND user_id = $1`,
          [userId]
        )
      : await query(
          `UPDATE movie.user_notifications
           SET is_read = true
           WHERE is_read = false AND user_id IS NULL AND device_fingerprint = $1`,
          [deviceFingerprint]
        );
    return { updatedCount: res.rowCount || 0 };
  }

  return notificationsStore.mutate((state) => {
    const list = Array.isArray(state.notifications) ? state.notifications : [];
    let updatedCount = 0;
    for (const item of list) {
      const matches =
        (userId && item.userId === userId) ||
        (!userId && deviceFingerprint && item.deviceFingerprint === deviceFingerprint);
      if (matches && !item.isRead) {
        item.isRead = true;
        updatedCount += 1;
      }
    }
    return { updatedCount };
  });
}

export async function broadcastAdminNotification({ category = 'system', title, body, actionUrl = null }) {
  return createNotification({
    userId: null,
    deviceFingerprint: null,
    category,
    title,
    body,
    actionUrl,
  });
}

export async function listTitleReminders({
  userId = null,
  deviceFingerprint = null,
  accessToken = null,
} = {}) {
  const actor = normalizeReminderActor({ userId, deviceFingerprint });
  if (!actor.userId && !actor.deviceFingerprint) {
    return { items: [] };
  }

  if (isSupabaseRestEnabled() && accessToken && actor.userId) {
    const rows = await supabaseRestRequest('title_reminders', {
      method: 'GET',
      query: {
        user_id: `eq.${actor.userId}`,
        order: 'created_at.desc',
        limit: '100',
      },
      accessToken,
    });
    return { items: (Array.isArray(rows) ? rows : []).map(mapReminderRow) };
  }

  if (env.hasDatabaseUrl) {
    const res = actor.userId
      ? await query(
          `SELECT id, user_id, device_fingerprint, title_slug, title_name, poster_url,
                  release_date, release_label, reminder_type, notified_at, created_at, updated_at
           FROM movie.title_reminders
           WHERE user_id = $1
           ORDER BY created_at DESC
           LIMIT 100`,
          [actor.userId]
        )
      : await query(
          `SELECT id, user_id, device_fingerprint, title_slug, title_name, poster_url,
                  release_date, release_label, reminder_type, notified_at, created_at, updated_at
           FROM movie.title_reminders
           WHERE user_id IS NULL AND device_fingerprint = $1
           ORDER BY created_at DESC
           LIMIT 100`,
          [actor.deviceFingerprint]
        );
    return { items: res.rows.map(mapReminderRow) };
  }

  const state = await notificationsStore.read();
  const list = Array.isArray(state.reminders) ? state.reminders : [];
  const items = list
    .filter((item) =>
      actor.userId
        ? item.userId === actor.userId
        : item.userId === null && item.deviceFingerprint === actor.deviceFingerprint
    )
    .sort((a, b) => Date.parse(b.createdAt || 0) - Date.parse(a.createdAt || 0))
    .slice(0, 100)
    .map(mapReminderRow);
  return { items };
}

export async function upsertTitleReminder({
  userId = null,
  deviceFingerprint = null,
  titleSlug,
  titleName,
  posterUrl = null,
  releaseDate = null,
  releaseLabel = null,
  reminderType = 'upcoming_premiere',
  accessToken = null,
} = {}) {
  const actor = normalizeReminderActor({ userId, deviceFingerprint });
  if (!actor.userId && !actor.deviceFingerprint) {
    throw new HttpError(400, 'Authentication or x-device-fingerprint is required');
  }

  const cleanSlug = typeof titleSlug === 'string' ? titleSlug.trim().slice(0, 200) : '';
  if (!cleanSlug) {
    throw new HttpError(400, 'titleSlug is required');
  }

  const cleanType = typeof reminderType === 'string' ? reminderType.trim() : 'upcoming_premiere';
  if (!VALID_REMINDER_TYPES.has(cleanType)) {
    throw new HttpError(400, 'Invalid reminderType');
  }

  const cleanTitleName =
    typeof titleName === 'string' && titleName.trim()
      ? titleName.trim().slice(0, 200)
      : cleanSlug;
  const cleanPosterUrl =
    typeof posterUrl === 'string' && posterUrl.trim() ? posterUrl.trim().slice(0, 500) : null;
  const cleanReleaseDate =
    typeof releaseDate === 'string' && releaseDate.trim() ? releaseDate.trim().slice(0, 64) : null;
  const cleanReleaseLabel =
    typeof releaseLabel === 'string' && releaseLabel.trim() ? releaseLabel.trim().slice(0, 120) : null;
  const nowIso = new Date().toISOString();

  if (isSupabaseRestEnabled() && accessToken && actor.userId) {
    const existingRows = await supabaseRestRequest('title_reminders', {
      method: 'GET',
      query: {
        user_id: `eq.${actor.userId}`,
        title_slug: `eq.${cleanSlug}`,
        select: 'id',
        limit: '1',
      },
      accessToken,
    });
    const existing = Array.isArray(existingRows) ? existingRows[0] : existingRows;
    if (existing?.id) {
      const patched = await supabaseRestRequest('title_reminders', {
        method: 'PATCH',
        query: {
          id: `eq.${existing.id}`,
          user_id: `eq.${actor.userId}`,
        },
        body: {
          title_name: cleanTitleName,
          poster_url: cleanPosterUrl,
          release_date: cleanReleaseDate,
          release_label: cleanReleaseLabel,
          reminder_type: cleanType,
          notified_at: null,
          updated_at: nowIso,
        },
        accessToken,
        prefer: 'return=representation',
      });
      const row = Array.isArray(patched) ? patched[0] : patched;
      return mapReminderRow(row);
    }

    const created = await supabaseRestRequest('title_reminders', {
      method: 'POST',
      body: {
        user_id: actor.userId,
        device_fingerprint: null,
        title_slug: cleanSlug,
        title_name: cleanTitleName,
        poster_url: cleanPosterUrl,
        release_date: cleanReleaseDate,
        release_label: cleanReleaseLabel,
        reminder_type: cleanType,
        notified_at: null,
      },
      accessToken,
      prefer: 'return=representation',
    });
    const row = Array.isArray(created) ? created[0] : created;
    return mapReminderRow(row);
  }

  if (env.hasDatabaseUrl) {
    const res = actor.userId
      ? await query(
          `INSERT INTO movie.title_reminders (
             user_id, device_fingerprint, title_slug, title_name, poster_url,
             release_date, release_label, reminder_type, notified_at, updated_at
           )
           VALUES ($1, NULL, $2, $3, $4, $5, $6, $7, NULL, now())
           ON CONFLICT (user_id, title_slug) WHERE user_id IS NOT NULL
           DO UPDATE SET
             title_name = EXCLUDED.title_name,
             poster_url = EXCLUDED.poster_url,
             release_date = EXCLUDED.release_date,
             release_label = EXCLUDED.release_label,
             reminder_type = EXCLUDED.reminder_type,
             notified_at = NULL,
             updated_at = now()
           RETURNING id, user_id, device_fingerprint, title_slug, title_name, poster_url,
                     release_date, release_label, reminder_type, notified_at, created_at, updated_at`,
          [
            actor.userId,
            cleanSlug,
            cleanTitleName,
            cleanPosterUrl,
            cleanReleaseDate,
            cleanReleaseLabel,
            cleanType,
          ]
        )
      : await query(
          `INSERT INTO movie.title_reminders (
             user_id, device_fingerprint, title_slug, title_name, poster_url,
             release_date, release_label, reminder_type, notified_at, updated_at
           )
           VALUES (NULL, $1, $2, $3, $4, $5, $6, $7, NULL, now())
           ON CONFLICT (device_fingerprint, title_slug) WHERE user_id IS NULL AND device_fingerprint IS NOT NULL
           DO UPDATE SET
             title_name = EXCLUDED.title_name,
             poster_url = EXCLUDED.poster_url,
             release_date = EXCLUDED.release_date,
             release_label = EXCLUDED.release_label,
             reminder_type = EXCLUDED.reminder_type,
             notified_at = NULL,
             updated_at = now()
           RETURNING id, user_id, device_fingerprint, title_slug, title_name, poster_url,
                     release_date, release_label, reminder_type, notified_at, created_at, updated_at`,
          [
            actor.deviceFingerprint,
            cleanSlug,
            cleanTitleName,
            cleanPosterUrl,
            cleanReleaseDate,
            cleanReleaseLabel,
            cleanType,
          ]
        );
    return mapReminderRow(res.rows[0]);
  }

  return notificationsStore.mutate((state) => {
    if (!Array.isArray(state.reminders)) state.reminders = [];
    const existing = state.reminders.find(
      (item) =>
        item.titleSlug === cleanSlug &&
        (actor.userId
          ? item.userId === actor.userId
          : item.userId === null && item.deviceFingerprint === actor.deviceFingerprint)
    );
    if (existing) {
      existing.titleName = cleanTitleName;
      existing.posterUrl = cleanPosterUrl;
      existing.releaseDate = cleanReleaseDate;
      existing.releaseLabel = cleanReleaseLabel;
      existing.reminderType = cleanType;
      existing.notifiedAt = null;
      existing.updatedAt = nowIso;
      return mapReminderRow(existing);
    }

    const created = {
      id: crypto.randomUUID(),
      userId: actor.userId,
      deviceFingerprint: actor.deviceFingerprint,
      titleSlug: cleanSlug,
      titleName: cleanTitleName,
      posterUrl: cleanPosterUrl,
      releaseDate: cleanReleaseDate,
      releaseLabel: cleanReleaseLabel,
      reminderType: cleanType,
      notifiedAt: null,
      createdAt: nowIso,
      updatedAt: nowIso,
    };
    state.reminders.unshift(created);
    return mapReminderRow(created);
  });
}

export async function deleteTitleReminder({
  userId = null,
  deviceFingerprint = null,
  titleSlug,
  accessToken = null,
} = {}) {
  const actor = normalizeReminderActor({ userId, deviceFingerprint });
  if (!actor.userId && !actor.deviceFingerprint) {
    throw new HttpError(400, 'Authentication or x-device-fingerprint is required');
  }

  const cleanSlug = typeof titleSlug === 'string' ? titleSlug.trim() : '';
  if (!cleanSlug) {
    throw new HttpError(400, 'titleSlug is required');
  }

  if (isSupabaseRestEnabled() && accessToken && actor.userId) {
    await supabaseRestRequest('title_reminders', {
      method: 'DELETE',
      query: {
        user_id: `eq.${actor.userId}`,
        title_slug: `eq.${cleanSlug}`,
      },
      accessToken,
    });
    return { deleted: true };
  }

  if (env.hasDatabaseUrl) {
    if (actor.userId) {
      await query(`DELETE FROM movie.title_reminders WHERE user_id = $1 AND title_slug = $2`, [
        actor.userId,
        cleanSlug,
      ]);
    } else {
      await query(
        `DELETE FROM movie.title_reminders WHERE user_id IS NULL AND device_fingerprint = $1 AND title_slug = $2`,
        [actor.deviceFingerprint, cleanSlug]
      );
    }
    return { deleted: true };
  }

  await notificationsStore.mutate((state) => {
    if (!Array.isArray(state.reminders)) state.reminders = [];
    state.reminders = state.reminders.filter(
      (item) =>
        !(
          item.titleSlug === cleanSlug &&
          (actor.userId
            ? item.userId === actor.userId
            : item.userId === null && item.deviceFingerprint === actor.deviceFingerprint)
        )
    );
    return true;
  });
  return { deleted: true };
}

async function markReminderNotified({ reminderId, userId = null, deviceFingerprint = null, notifiedAtIso, accessToken = null }) {
  if (isSupabaseRestEnabled() && accessToken && userId) {
    await supabaseRestRequest('title_reminders', {
      method: 'PATCH',
      query: {
        id: `eq.${reminderId}`,
        user_id: `eq.${userId}`,
      },
      body: {
        notified_at: notifiedAtIso,
        updated_at: notifiedAtIso,
      },
      accessToken,
    });
    return;
  }

  if (env.hasDatabaseUrl) {
    await query(
      `UPDATE movie.title_reminders
       SET notified_at = $2, updated_at = $2
       WHERE id = $1`,
      [reminderId, notifiedAtIso]
    );
    return;
  }

  await notificationsStore.mutate((state) => {
    const list = Array.isArray(state.reminders) ? state.reminders : [];
    const target = list.find(
      (item) =>
        item.id === reminderId &&
        (userId ? item.userId === userId : item.userId === null && item.deviceFingerprint === deviceFingerprint)
    );
    if (target) {
      target.notifiedAt = notifiedAtIso;
      target.updatedAt = notifiedAtIso;
    }
    return true;
  });
}

export async function syncTitleReminderAlerts({
  userId = null,
  deviceFingerprint = null,
  accessToken = null,
} = {}) {
  const actor = normalizeReminderActor({ userId, deviceFingerprint });
  if (!actor.userId && !actor.deviceFingerprint) {
    return { triggeredCount: 0, notifications: [] };
  }

  const { items } = await listTitleReminders({
    userId: actor.userId,
    deviceFingerprint: actor.deviceFingerprint,
    accessToken,
  });

  const pending = items.filter((item) => !item.notifiedAt);
  if (pending.length === 0) {
    return { triggeredCount: 0, notifications: [] };
  }

  const todayYmd = new Date().toISOString().slice(0, 10);
  const nowIso = new Date().toISOString();
  const notifications = [];
  let catalogLookups = 0;

  for (const reminder of pending) {
    let isDue = isReminderReleaseDue(reminder.releaseDate, todayYmd);

    if (!isDue && !reminder.releaseDate && catalogLookups < 5) {
      catalogLookups += 1;
      try {
        const detail = await getTitleBySlug(reminder.titleSlug);
        if (detail && !detail.isUpcoming) {
          isDue = true;
        }
      } catch {
        // Non-fatal catalog status lookup
      }
    }

    if (!isDue) {
      continue;
    }

    const notification = await createNotification({
      userId: actor.userId,
      deviceFingerprint: actor.deviceFingerprint,
      category: 'episode_update',
      title:
        reminder.reminderType === 'new_episode'
          ? `Tập mới: ${reminder.titleName}`
          : `Đã đến lịch chiếu: ${reminder.titleName}`,
      body:
        reminder.reminderType === 'new_episode'
          ? `${reminder.titleName} vừa có cập nhật mới. Nhấn để xem ngay.`
          : `${reminder.titleName} đã chính thức công chiếu. Nhấn để xem ngay.`,
      actionUrl: `/phim/${reminder.titleSlug}`,
      accessToken,
    });

    await markReminderNotified({
      reminderId: reminder.id,
      userId: actor.userId,
      deviceFingerprint: actor.deviceFingerprint,
      notifiedAtIso: nowIso,
      accessToken,
    });

    notifications.push(notification);
  }

  return {
    triggeredCount: notifications.length,
    notifications,
  };
}

export async function purgeUserNotificationsAndReminders({ userId, accessToken = null }) {
  if (!userId) {
    return;
  }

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
    ]);
    return;
  }

  if (env.hasDatabaseUrl) {
    await query(`DELETE FROM movie.title_reminders WHERE user_id = $1`, [userId]);
    await query(`DELETE FROM movie.user_notifications WHERE user_id = $1`, [userId]);
    return;
  }

  await notificationsStore.mutate((state) => {
    state.notifications = (Array.isArray(state.notifications) ? state.notifications : []).filter(
      (item) => item.userId !== userId
    );
    state.reminders = (Array.isArray(state.reminders) ? state.reminders : []).filter(
      (item) => item.userId !== userId
    );
    return true;
  });
}

import crypto from 'node:crypto';
import path from 'node:path';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest } from '../../database/supabase-rest.js';
import { getTitleBySlug } from '../catalog/catalog.service.js';

const VALID_CATEGORIES = new Set([
  'episode_update',
  'comment_reply',
  'billing',
  'watch_party',
  'system',
  'support',
]);
const VALID_REMINDER_TYPES = new Set(['upcoming_premiere', 'new_episode']);
const MAX_REMINDER_CATALOG_LOOKUPS = 10;
const REMINDER_LOOKUP_CONCURRENCY = 4;
const REMINDER_TITLE_CACHE_TTL_MS = 30_000;
const REMINDER_TITLE_CACHE_MAX_ENTRIES = 200;

const reminderTitleCache = new Map();
const inFlightReminderTitleLookups = new Map();

export function clearReminderTitleCacheForTests() {
  reminderTitleCache.clear();
  inFlightReminderTitleLookups.clear();
}

function getCachedReminderTitle(slug) {
  const entry = reminderTitleCache.get(slug);
  if (!entry) return undefined;
  if (entry.expiresAt <= Date.now()) {
    reminderTitleCache.delete(slug);
    return undefined;
  }
  reminderTitleCache.delete(slug);
  reminderTitleCache.set(slug, entry);
  return entry.value;
}

function setCachedReminderTitle(slug, value) {
  if (reminderTitleCache.has(slug)) {
    reminderTitleCache.delete(slug);
  } else if (reminderTitleCache.size >= REMINDER_TITLE_CACHE_MAX_ENTRIES) {
    const oldestKey = reminderTitleCache.keys().next().value;
    if (oldestKey !== undefined) {
      reminderTitleCache.delete(oldestKey);
    }
  }
  reminderTitleCache.set(slug, {
    value,
    expiresAt: Date.now() + REMINDER_TITLE_CACHE_TTL_MS,
  });
}

async function fetchTitleDetailForReminder(titleSlug) {
  const cached = getCachedReminderTitle(titleSlug);
  if (cached !== undefined) {
    return cached;
  }
  const existingInFlight = inFlightReminderTitleLookups.get(titleSlug);
  if (existingInFlight) {
    return existingInFlight;
  }
  const lookupPromise = (async () => {
    try {
      const detail = await getTitleBySlug(titleSlug);
      if (detail) {
        setCachedReminderTitle(titleSlug, detail);
      }
      return detail || null;
    } catch {
      return null;
    } finally {
      inFlightReminderTitleLookups.delete(titleSlug);
    }
  })();
  inFlightReminderTitleLookups.set(titleSlug, lookupPromise);
  return lookupPromise;
}

async function runWithConcurrency(items, concurrency, worker) {
  const limit = Math.max(1, Math.min(concurrency, items.length));
  let nextIndex = 0;
  const runners = Array.from({ length: limit }, async () => {
    while (nextIndex < items.length) {
      const idx = nextIndex;
      nextIndex += 1;
      await worker(items[idx], idx);
    }
  });
  await Promise.all(runners);
}

const notificationsStore = createJsonStore(
  () => path.join(env.dataDir, 'notifications.json'),
  () => ({ notifications: [], reminders: [] })
);

const pushSubscriptionsStore = createJsonStore(
  () => path.join(env.dataDir, 'push-subscriptions.json'),
  () => ({ subscriptions: [] })
);

const MAX_PUSH_SUBSCRIPTIONS_PER_USER = 20;
const BASE64_KEY_RE = /^[A-Za-z0-9+/_-]+=*$/;

const reminderRuntimeMeta = new Map();
let eventsBusPromise = null;

async function emitUserRealtimeEvent(userId, eventType, payload) {
  if (!userId) return;
  try {
    eventsBusPromise ??= import('../../common/events.bus.js').catch(() => null);
    const bus = await eventsBusPromise;
    bus?.publishUserEvent?.(userId, eventType, payload);
  } catch {
    // Non-fatal realtime event dispatch
  }
}

function isMissingColumnError(err) {
  if (!err) return false;
  if (err.code === '42703') return true;
  return /PGRST204|column .* does not exist|Could not find the .* column/i.test(String(err.message || ''));
}

function isCategoryConstraintError(err) {
  if (!err) return false;
  if (err.code === '23514') return true;
  return err.statusCode === 400 && /category|check constraint/i.test(String(err.message || ''));
}

function rememberRuntimeReminderMeta(reminderId, meta) {
  if (!reminderId) return;
  if (reminderRuntimeMeta.size >= 2000 && !reminderRuntimeMeta.has(reminderId)) {
    const oldest = reminderRuntimeMeta.keys().next().value;
    if (oldest) reminderRuntimeMeta.delete(oldest);
  }
  const prev = reminderRuntimeMeta.get(reminderId) || {};
  reminderRuntimeMeta.set(reminderId, {
    lastKnownEpisode: meta.lastKnownEpisode !== undefined ? meta.lastKnownEpisode : prev.lastKnownEpisode ?? null,
    isCompleted: meta.isCompleted !== undefined ? Boolean(meta.isCompleted) : Boolean(prev.isCompleted),
  });
}

function normalizeEpisodeNumber(raw) {
  if (typeof raw === 'number' && Number.isFinite(raw) && raw > 0) {
    return Math.floor(raw);
  }
  if (typeof raw !== 'string') return null;
  const clean = raw.trim().toLowerCase();
  if (!clean || /trailer|sắp chiếu|sap chieu/i.test(clean)) return null;
  const parenMatch = clean.match(/\((\d+)\s*\/\s*\d+\)/);
  if (parenMatch) return Number.parseInt(parenMatch[1], 10);
  const epMatch = clean.match(/(?:tập|tap|episode|ep\.?|第)\s*0*(\d+)/i);
  if (epMatch) return Number.parseInt(epMatch[1], 10);
  const slashMatch = clean.match(/0*(\d+)\s*\/\s*\d+/);
  if (slashMatch) return Number.parseInt(slashMatch[1], 10);
  const bareMatch = clean.match(/\b(\d+)\b/);
  return bareMatch ? Number.parseInt(bareMatch[1], 10) : null;
}

function isNewerEpisodeDrop(lastKnownRaw, currentRaw) {
  const current = typeof currentRaw === 'string' ? currentRaw.trim() : '';
  if (!current || /trailer|sắp chiếu|sap chieu/i.test(current)) return false;
  const lastKnown = typeof lastKnownRaw === 'string' ? lastKnownRaw.trim() : '';
  if (!lastKnown) return true;
  if (current.toLowerCase() === lastKnown.toLowerCase()) return false;
  if (/trailer|sắp chiếu|sap chieu/i.test(lastKnown)) return true;
  const lastNum = normalizeEpisodeNumber(lastKnown);
  const currNum = normalizeEpisodeNumber(current);
  if (lastNum !== null && currNum !== null) {
    return currNum > lastNum;
  }
  if (currNum !== null && lastNum === null) {
    return true;
  }
  return false;
}

function isDetailSeries(detail) {
  if (!detail || typeof detail !== 'object') return false;
  if (detail.type === 'series') return true;
  if (Array.isArray(detail.seasons) && detail.seasons.length > 0) return true;
  if (Array.isArray(detail.episodes) && detail.episodes.length > 1) return true;
  return false;
}

function extractDetailEpisodeCurrent(detail, isSeries) {
  const direct =
    (typeof detail?.episodeCurrent === 'string' && detail.episodeCurrent.trim()) ||
    (typeof detail?.seoMeta?.episodeCurrent === 'string' && detail.seoMeta.episodeCurrent.trim()) ||
    null;
  if (direct) return direct;
  const episodes = [
    ...(Array.isArray(detail?.episodes) ? detail.episodes : []),
    ...(Array.isArray(detail?.seasons)
      ? detail.seasons.flatMap((s) => (Array.isArray(s?.episodes) ? s.episodes : []))
      : []),
  ];
  if (episodes.length === 0) return null;
  if (!isSeries) return 'Full';
  const maxNum = episodes.reduce((max, ep) => {
    const num = Number(ep?.episodeNumber);
    return Number.isFinite(num) && num > max ? num : max;
  }, 0);
  return maxNum > 0 ? `Tập ${maxNum}` : `Tập ${episodes.length}`;
}

function mapReminderRow(row) {
  const runtime = row?.id ? reminderRuntimeMeta.get(row.id) : null;
  const rawLastKnown = row.last_known_episode ?? row.lastKnownEpisode;
  const lastKnownEpisode =
    typeof rawLastKnown === 'string' && rawLastKnown.trim()
      ? rawLastKnown.trim()
      : runtime?.lastKnownEpisode ?? null;
  const hasExplicitCompleted = row.is_completed !== undefined || row.isCompleted !== undefined;
  const isCompleted = hasExplicitCompleted
    ? Boolean(row.is_completed ?? row.isCompleted)
    : Boolean(runtime?.isCompleted);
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
    lastKnownEpisode,
    isCompleted,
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
  const cleanUrl = typeof actionUrl === 'string' && actionUrl.trim() ? actionUrl.trim().slice(0, 300) : null;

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
      return entry;
    });
  }

  if (userId && created) {
    void emitUserRealtimeEvent(userId, 'notification', created);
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
          `SELECT *
           FROM movie.title_reminders
           WHERE user_id = $1
           ORDER BY created_at DESC
           LIMIT 100`,
          [actor.userId]
        )
      : await query(
          `SELECT *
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
  lastKnownEpisode = null,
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
  const cleanLastKnownEpisode =
    typeof lastKnownEpisode === 'string' && lastKnownEpisode.trim()
      ? lastKnownEpisode.trim().slice(0, 120)
      : null;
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
    const basePatch = {
      title_name: cleanTitleName,
      poster_url: cleanPosterUrl,
      release_date: cleanReleaseDate,
      release_label: cleanReleaseLabel,
      reminder_type: cleanType,
      notified_at: null,
      updated_at: nowIso,
    };
    if (existing?.id) {
      let patched;
      try {
        patched = await supabaseRestRequest('title_reminders', {
          method: 'PATCH',
          query: {
            id: `eq.${existing.id}`,
            user_id: `eq.${actor.userId}`,
          },
          body: {
            ...basePatch,
            last_known_episode: cleanLastKnownEpisode,
          },
          accessToken,
          prefer: 'return=representation',
        });
      } catch (err) {
        if (!isMissingColumnError(err)) throw err;
        patched = await supabaseRestRequest('title_reminders', {
          method: 'PATCH',
          query: {
            id: `eq.${existing.id}`,
            user_id: `eq.${actor.userId}`,
          },
          body: basePatch,
          accessToken,
          prefer: 'return=representation',
        });
      }
      const row = Array.isArray(patched) ? patched[0] : patched;
      rememberRuntimeReminderMeta(row?.id, { lastKnownEpisode: cleanLastKnownEpisode, isCompleted: false });
      return mapReminderRow(row);
    }

    const baseCreate = {
      user_id: actor.userId,
      device_fingerprint: null,
      title_slug: cleanSlug,
      title_name: cleanTitleName,
      poster_url: cleanPosterUrl,
      release_date: cleanReleaseDate,
      release_label: cleanReleaseLabel,
      reminder_type: cleanType,
      notified_at: null,
    };
    let created;
    try {
      created = await supabaseRestRequest('title_reminders', {
        method: 'POST',
        body: {
          ...baseCreate,
          last_known_episode: cleanLastKnownEpisode,
        },
        accessToken,
        prefer: 'return=representation',
      });
    } catch (err) {
      if (!isMissingColumnError(err)) throw err;
      created = await supabaseRestRequest('title_reminders', {
        method: 'POST',
        body: baseCreate,
        accessToken,
        prefer: 'return=representation',
      });
    }
    const row = Array.isArray(created) ? created[0] : created;
    rememberRuntimeReminderMeta(row?.id, { lastKnownEpisode: cleanLastKnownEpisode, isCompleted: false });
    return mapReminderRow(row);
  }

  if (env.hasDatabaseUrl) {
    const runPgUpsert = async (withLastKnownColumn) => {
      const colTail = withLastKnownColumn ? ', last_known_episode' : '';
      const valTail = withLastKnownColumn ? ', $8' : '';
      const updateTail = withLastKnownColumn
        ? ', last_known_episode = EXCLUDED.last_known_episode'
        : '';
      const baseParams = [
        actor.userId || actor.deviceFingerprint,
        cleanSlug,
        cleanTitleName,
        cleanPosterUrl,
        cleanReleaseDate,
        cleanReleaseLabel,
        cleanType,
      ];
      const params = withLastKnownColumn ? [...baseParams, cleanLastKnownEpisode] : baseParams;
      return actor.userId
        ? query(
            `INSERT INTO movie.title_reminders (
               user_id, device_fingerprint, title_slug, title_name, poster_url,
               release_date, release_label, reminder_type, notified_at, updated_at${colTail}
             )
             VALUES ($1, NULL, $2, $3, $4, $5, $6, $7, NULL, now()${valTail})
             ON CONFLICT (user_id, title_slug) WHERE user_id IS NOT NULL
             DO UPDATE SET
               title_name = EXCLUDED.title_name,
               poster_url = EXCLUDED.poster_url,
               release_date = EXCLUDED.release_date,
               release_label = EXCLUDED.release_label,
               reminder_type = EXCLUDED.reminder_type,
               notified_at = NULL,
               updated_at = now()${updateTail}
             RETURNING *`,
            params
          )
        : query(
            `INSERT INTO movie.title_reminders (
               user_id, device_fingerprint, title_slug, title_name, poster_url,
               release_date, release_label, reminder_type, notified_at, updated_at${colTail}
             )
             VALUES (NULL, $1, $2, $3, $4, $5, $6, $7, NULL, now()${valTail})
             ON CONFLICT (device_fingerprint, title_slug) WHERE user_id IS NULL AND device_fingerprint IS NOT NULL
             DO UPDATE SET
               title_name = EXCLUDED.title_name,
               poster_url = EXCLUDED.poster_url,
               release_date = EXCLUDED.release_date,
               release_label = EXCLUDED.release_label,
               reminder_type = EXCLUDED.reminder_type,
               notified_at = NULL,
               updated_at = now()${updateTail}
             RETURNING *`,
            params
          );
    };
    let res;
    try {
      res = await runPgUpsert(true);
    } catch (err) {
      if (!isMissingColumnError(err)) throw err;
      res = await runPgUpsert(false);
    }
    const row = res.rows[0];
    rememberRuntimeReminderMeta(row?.id, { lastKnownEpisode: cleanLastKnownEpisode, isCompleted: false });
    return mapReminderRow(row);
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
      existing.lastKnownEpisode = cleanLastKnownEpisode;
      existing.isCompleted = false;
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
      lastKnownEpisode: cleanLastKnownEpisode,
      isCompleted: false,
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

async function updateReminderState({
  reminderId,
  userId = null,
  deviceFingerprint = null,
  notifiedAtIso = undefined,
  lastKnownEpisode = undefined,
  isCompleted = undefined,
  updatedAtIso = new Date().toISOString(),
  accessToken = null,
}) {
  rememberRuntimeReminderMeta(reminderId, { lastKnownEpisode, isCompleted });

  if (isSupabaseRestEnabled() && accessToken && userId) {
    const baseBody = { updated_at: updatedAtIso };
    if (notifiedAtIso !== undefined) baseBody.notified_at = notifiedAtIso;
    const fullBody = { ...baseBody };
    if (lastKnownEpisode !== undefined) fullBody.last_known_episode = lastKnownEpisode;
    try {
      await supabaseRestRequest('title_reminders', {
        method: 'PATCH',
        query: {
          id: `eq.${reminderId}`,
          user_id: `eq.${userId}`,
        },
        body: fullBody,
        accessToken,
      });
    } catch (err) {
      if (!isMissingColumnError(err)) throw err;
      await supabaseRestRequest('title_reminders', {
        method: 'PATCH',
        query: {
          id: `eq.${reminderId}`,
          user_id: `eq.${userId}`,
        },
        body: baseBody,
        accessToken,
      });
    }
    return;
  }

  if (env.hasDatabaseUrl) {
    const runPgUpdate = async (withLastKnown) => {
      const sets = ['updated_at = $2'];
      const params = [reminderId, updatedAtIso];
      if (notifiedAtIso !== undefined) {
        params.push(notifiedAtIso);
        sets.push(`notified_at = $${params.length}`);
      }
      if (withLastKnown && lastKnownEpisode !== undefined) {
        params.push(lastKnownEpisode);
        sets.push(`last_known_episode = $${params.length}`);
      }
      await query(`UPDATE movie.title_reminders SET ${sets.join(', ')} WHERE id = $1`, params);
    };
    try {
      await runPgUpdate(true);
    } catch (err) {
      if (!isMissingColumnError(err)) throw err;
      await runPgUpdate(false);
    }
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
      if (notifiedAtIso !== undefined) target.notifiedAt = notifiedAtIso;
      if (lastKnownEpisode !== undefined) target.lastKnownEpisode = lastKnownEpisode;
      if (isCompleted !== undefined) target.isCompleted = Boolean(isCompleted);
      target.updatedAt = updatedAtIso;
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

  const activeReminders = items.filter((item) => {
    if (item.isCompleted) return false;
    if (!item.notifiedAt) return true;
    if (item.reminderType === 'new_episode' || item.lastKnownEpisode) return true;
    return false;
  });
  if (activeReminders.length === 0) {
    return { triggeredCount: 0, notifications: [] };
  }

  const todayYmd = new Date().toISOString().slice(0, 10);
  const nowIso = new Date().toISOString();
  const notifications = [];

  const slugsToLookup = [];
  const seenSlugs = new Set();
  for (const reminder of activeReminders) {
    if (seenSlugs.has(reminder.titleSlug)) continue;
    if (slugsToLookup.length >= MAX_REMINDER_CATALOG_LOOKUPS) break;
    seenSlugs.add(reminder.titleSlug);
    slugsToLookup.push(reminder.titleSlug);
  }

  const detailBySlug = new Map();
  if (slugsToLookup.length > 0) {
    await runWithConcurrency(slugsToLookup, REMINDER_LOOKUP_CONCURRENCY, async (slug) => {
      const detail = await fetchTitleDetailForReminder(slug);
      detailBySlug.set(slug, detail);
    });
  }

  for (const reminder of activeReminders) {
    const dateDue = isReminderReleaseDue(reminder.releaseDate, todayYmd);
    const detail = detailBySlug.get(reminder.titleSlug) ?? null;

    if (detail) {
      const isSeries = isDetailSeries(detail);
      const isPermanentlyDone = detail.status === 'completed' || !isSeries;
      const liveEpisode = extractDetailEpisodeCurrent(detail, isSeries);
      const hasLiveRelease = !detail.isUpcoming || dateDue;

      if (!hasLiveRelease) {
        continue;
      }

      if (isSeries) {
        const baselineEpisode = reminder.lastKnownEpisode ?? null;
        const episodeProgressed = baselineEpisode
          ? isNewerEpisodeDrop(baselineEpisode, liveEpisode)
          : !reminder.notifiedAt && (Boolean(liveEpisode && !/trailer|sắp chiếu|sap chieu/i.test(liveEpisode)) || hasLiveRelease);

        if (!episodeProgressed) {
          if (isPermanentlyDone && !reminder.isCompleted) {
            await updateReminderState({
              reminderId: reminder.id,
              userId: actor.userId,
              deviceFingerprint: actor.deviceFingerprint,
              lastKnownEpisode: liveEpisode ?? reminder.lastKnownEpisode,
              isCompleted: true,
              updatedAtIso: nowIso,
              accessToken,
            });
          }
          continue;
        }

        const nextEpisodeLabel = liveEpisode ?? reminder.lastKnownEpisode;
        const notification = await createNotification({
          userId: actor.userId,
          deviceFingerprint: actor.deviceFingerprint,
          category: 'episode_update',
          title: nextEpisodeLabel
            ? `Tập mới: ${reminder.titleName} (${nextEpisodeLabel})`
            : `Tập mới: ${reminder.titleName}`,
          body: nextEpisodeLabel
            ? `${reminder.titleName} vừa cập nhật ${nextEpisodeLabel}. Nhấn để xem ngay.`
            : `${reminder.titleName} vừa có cập nhật mới. Nhấn để xem ngay.`,
          actionUrl: `/phim/${reminder.titleSlug}`,
          accessToken,
        });

        await updateReminderState({
          reminderId: reminder.id,
          userId: actor.userId,
          deviceFingerprint: actor.deviceFingerprint,
          notifiedAtIso: nowIso,
          lastKnownEpisode: nextEpisodeLabel,
          isCompleted: isPermanentlyDone,
          updatedAtIso: nowIso,
          accessToken,
        });

        notifications.push(notification);
        continue;
      }

      if (reminder.notifiedAt) {
        await updateReminderState({
          reminderId: reminder.id,
          userId: actor.userId,
          deviceFingerprint: actor.deviceFingerprint,
          lastKnownEpisode: liveEpisode ?? reminder.lastKnownEpisode,
          isCompleted: true,
          updatedAtIso: nowIso,
          accessToken,
        });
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

      await updateReminderState({
        reminderId: reminder.id,
        userId: actor.userId,
        deviceFingerprint: actor.deviceFingerprint,
        notifiedAtIso: nowIso,
        lastKnownEpisode: liveEpisode ?? 'Full',
        isCompleted: true,
        updatedAtIso: nowIso,
        accessToken,
      });

      notifications.push(notification);
      continue;
    }

    if (reminder.notifiedAt || !dateDue) {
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

    await updateReminderState({
      reminderId: reminder.id,
      userId: actor.userId,
      deviceFingerprint: actor.deviceFingerprint,
      notifiedAtIso: nowIso,
      isCompleted: reminder.reminderType !== 'new_episode',
      updatedAtIso: nowIso,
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

export function getPushDeliveryStatus() {
  const publicKey = String(process.env.VAPID_PUBLIC_KEY || '').trim();
  const privateKey = String(process.env.VAPID_PRIVATE_KEY || '').trim();
  const subject = String(process.env.VAPID_SUBJECT || '').trim() || null;
  const configured = Boolean(publicKey && privateKey);
  return {
    configured,
    provider: configured ? 'web-push-vapid' : 'unconfigured',
    publicKey: configured ? publicKey : null,
    hasPrivateKey: Boolean(privateKey),
    subject,
  };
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

  if (!keys || typeof keys !== 'object' || Array.isArray(keys)) {
    throw new HttpError(400, 'Push subscription keys are required');
  }
  const p256dh = typeof keys.p256dh === 'string' ? keys.p256dh.trim() : '';
  const auth = typeof keys.auth === 'string' ? keys.auth.trim() : '';
  if (p256dh.length < 16 || p256dh.length > 256 || !BASE64_KEY_RE.test(p256dh)) {
    throw new HttpError(400, 'Valid keys.p256dh is required');
  }
  if (auth.length < 8 || auth.length > 128 || !BASE64_KEY_RE.test(auth)) {
    throw new HttpError(400, 'Valid keys.auth is required');
  }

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
  const cleanEndpoint = typeof endpoint === 'string' ? endpoint.trim() : '';
  if (!cleanEndpoint || cleanEndpoint.length > 1000) {
    throw new HttpError(400, 'endpoint is required');
  }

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
  }

  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT id, user_id, endpoint, p256dh, auth, device_label, created_at, updated_at
       FROM movie.push_subscriptions
       WHERE user_id = $1
       ORDER BY updated_at DESC
       LIMIT $2`,
      [cleanUserId, MAX_PUSH_SUBSCRIPTIONS_PER_USER]
    );
    return res.rows.map(mapPushSubscriptionRow);
  }

  const state = await pushSubscriptionsStore.read();
  const list = Array.isArray(state.subscriptions) ? state.subscriptions : [];
  return list
    .filter((item) => item.userId === cleanUserId)
    .sort((a, b) => Date.parse(b.updatedAt || 0) - Date.parse(a.updatedAt || 0))
    .slice(0, MAX_PUSH_SUBSCRIPTIONS_PER_USER)
    .map(mapPushSubscriptionRow);
}

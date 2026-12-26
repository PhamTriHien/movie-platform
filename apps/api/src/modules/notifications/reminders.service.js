import crypto from 'node:crypto';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest } from '../../database/supabase-rest.js';
import { getTitleBySlug } from '../catalog/catalog.service.js';
import { createNotification, notificationsStore } from './notifications.service.js';

const VALID_REMINDER_TYPES = new Set(['upcoming_premiere', 'new_episode']);
const MAX_REMINDER_CATALOG_LOOKUPS = 10;
const REMINDER_LOOKUP_CONCURRENCY = 4;
const REMINDER_TITLE_CACHE_TTL_MS = 30_000;
const REMINDER_TITLE_CACHE_MAX_ENTRIES = 200;

const reminderTitleCache = new Map();
const inFlightReminderTitleLookups = new Map();
const reminderRuntimeMeta = new Map();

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

function isMissingColumnError(err) {
  if (!err) return false;
  if (err.code === '42703') return true;
  return /PGRST204|column .* does not exist|Could not find the .* column/i.test(String(err.message || ''));
}

function rememberRuntimeReminderMeta(reminderId, meta) {
  if (!reminderId) return;
  if (reminderRuntimeMeta.size >= 2000 && !reminderRuntimeMeta.has(reminderId)) {
    const oldest = reminderRuntimeMeta.keys().next().value;
    if (oldest) reminderRuntimeMeta.delete(oldest);
  }
  const prev = reminderRuntimeMeta.get(reminderId) || {};
  reminderRuntimeMeta.set(reminderId, {
    lastKnownEpisode:
      meta.lastKnownEpisode !== undefined ? meta.lastKnownEpisode : prev.lastKnownEpisode ?? null,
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
      ? row.notified_at instanceof Date
        ? row.notified_at.toISOString()
        : row.notified_at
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
    typeof titleName === 'string' && titleName.trim() ? titleName.trim().slice(0, 200) : cleanSlug;
  const cleanPosterUrl =
    typeof posterUrl === 'string' && posterUrl.trim() ? posterUrl.trim().slice(0, 500) : null;
  const cleanReleaseDate =
    typeof releaseDate === 'string' && releaseDate.trim() ? releaseDate.trim().slice(0, 64) : null;
  const cleanReleaseLabel =
    typeof releaseLabel === 'string' && releaseLabel.trim()
      ? releaseLabel.trim().slice(0, 120)
      : null;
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
    const sendRestWrite = async (isPatch, bodyVariant) =>
      isPatch
        ? supabaseRestRequest('title_reminders', {
            method: 'PATCH',
            query: {
              id: `eq.${existing.id}`,
              user_id: `eq.${actor.userId}`,
            },
            body: bodyVariant,
            accessToken,
            prefer: 'return=representation',
          })
        : supabaseRestRequest('title_reminders', {
            method: 'POST',
            body: bodyVariant,
            accessToken,
            prefer: 'return=representation',
          });

    const isPatch = Boolean(existing?.id);
    const baseBody = isPatch
      ? basePatch
      : {
          user_id: actor.userId,
          device_fingerprint: null,
          title_slug: cleanSlug,
          ...basePatch,
        };
    let resultRows;
    try {
      resultRows = await sendRestWrite(isPatch, {
        ...baseBody,
        last_known_episode: cleanLastKnownEpisode,
        is_completed: false,
      });
    } catch (err) {
      if (!isMissingColumnError(err)) throw err;
      try {
        resultRows = await sendRestWrite(isPatch, {
          ...baseBody,
          last_known_episode: cleanLastKnownEpisode,
        });
      } catch (err2) {
        if (!isMissingColumnError(err2)) throw err2;
        resultRows = await sendRestWrite(isPatch, baseBody);
      }
    }
    const row = Array.isArray(resultRows) ? resultRows[0] : resultRows;
    rememberRuntimeReminderMeta(row?.id, {
      lastKnownEpisode: cleanLastKnownEpisode,
      isCompleted: false,
    });
    return mapReminderRow(row);
  }

  if (env.hasDatabaseUrl) {
    const runPgUpsert = async ({ withLastKnown, withIsCompleted }) => {
      const extraCols = [];
      const extraVals = [];
      const extraUpdates = [];
      const params = [
        actor.userId || actor.deviceFingerprint,
        cleanSlug,
        cleanTitleName,
        cleanPosterUrl,
        cleanReleaseDate,
        cleanReleaseLabel,
        cleanType,
      ];
      if (withLastKnown) {
        params.push(cleanLastKnownEpisode);
        extraCols.push('last_known_episode');
        extraVals.push(`$${params.length}`);
        extraUpdates.push('last_known_episode = EXCLUDED.last_known_episode');
      }
      if (withIsCompleted) {
        extraCols.push('is_completed');
        extraVals.push('false');
        extraUpdates.push('is_completed = false');
      }
      const colTail = extraCols.length ? `, ${extraCols.join(', ')}` : '';
      const valTail = extraVals.length ? `, ${extraVals.join(', ')}` : '';
      const updateTail = extraUpdates.length ? `, ${extraUpdates.join(', ')}` : '';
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
      res = await runPgUpsert({ withLastKnown: true, withIsCompleted: true });
    } catch (err) {
      if (!isMissingColumnError(err)) throw err;
      try {
        res = await runPgUpsert({ withLastKnown: true, withIsCompleted: false });
      } catch (err2) {
        if (!isMissingColumnError(err2)) throw err2;
        res = await runPgUpsert({ withLastKnown: false, withIsCompleted: false });
      }
    }
    const row = res.rows[0];
    rememberRuntimeReminderMeta(row?.id, {
      lastKnownEpisode: cleanLastKnownEpisode,
      isCompleted: false,
    });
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
    const withLastKnown = {
      ...baseBody,
      ...(lastKnownEpisode !== undefined ? { last_known_episode: lastKnownEpisode } : {}),
    };
    const fullBody = {
      ...withLastKnown,
      ...(isCompleted !== undefined ? { is_completed: Boolean(isCompleted) } : {}),
    };
    const sendPatch = (body) =>
      supabaseRestRequest('title_reminders', {
        method: 'PATCH',
        query: {
          id: `eq.${reminderId}`,
          user_id: `eq.${userId}`,
        },
        body,
        accessToken,
      });
    try {
      await sendPatch(fullBody);
    } catch (err) {
      if (!isMissingColumnError(err)) throw err;
      try {
        await sendPatch(withLastKnown);
      } catch (err2) {
        if (!isMissingColumnError(err2)) throw err2;
        await sendPatch(baseBody);
      }
    }
    return;
  }

  if (env.hasDatabaseUrl) {
    const runPgUpdate = async ({ withLastKnown, withIsCompleted }) => {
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
      if (withIsCompleted && isCompleted !== undefined) {
        params.push(Boolean(isCompleted));
        sets.push(`is_completed = $${params.length}`);
      }
      await query(`UPDATE movie.title_reminders SET ${sets.join(', ')} WHERE id = $1`, params);
    };
    try {
      await runPgUpdate({ withLastKnown: true, withIsCompleted: true });
    } catch (err) {
      if (!isMissingColumnError(err)) throw err;
      try {
        await runPgUpdate({ withLastKnown: true, withIsCompleted: false });
      } catch (err2) {
        if (!isMissingColumnError(err2)) throw err2;
        await runPgUpdate({ withLastKnown: false, withIsCompleted: false });
      }
    }
    return;
  }

  await notificationsStore.mutate((state) => {
    const list = Array.isArray(state.reminders) ? state.reminders : [];
    const target = list.find(
      (item) =>
        item.id === reminderId &&
        (userId
          ? item.userId === userId
          : item.userId === null && item.deviceFingerprint === deviceFingerprint)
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
          : !reminder.notifiedAt &&
            (Boolean(liveEpisode && !/trailer|sắp chiếu|sap chieu/i.test(liveEpisode)) ||
              hasLiveRelease);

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

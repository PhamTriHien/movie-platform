import { config } from '../config.js';
import { query } from '../db.js';

const DEFAULT_LOOKUP_CONCURRENCY = 4;
const DEFAULT_MAX_REMINDERS = 500;
const UPSTREAM_TIMEOUT_MS = 10_000;

function isUndefinedTableError(err) {
  return err?.code === '42P01';
}

function isUndefinedColumnError(err) {
  return err?.code === '42703';
}

export function normalizeEpisodeNumber(raw) {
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

export function isNewerEpisodeDrop(lastKnownRaw, currentRaw) {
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

function pickHigherEpisode(first, second) {
  const a = typeof first === 'string' && first.trim() ? first.trim() : null;
  const b = typeof second === 'string' && second.trim() ? second.trim() : null;
  if (!a) return b;
  if (!b) return a;
  if (isNewerEpisodeDrop(a, b)) return b;
  return a;
}

async function runWithConcurrency(items, concurrency, worker) {
  if (!items.length) return;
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

async function fetchJsonSafe(url) {
  const response = await fetch(url, {
    headers: { Accept: 'application/json', 'User-Agent': 'MoviePlatform-MediaSync/1.0' },
    signal: AbortSignal.timeout(UPSTREAM_TIMEOUT_MS),
  });
  if (!response.ok) {
    return null;
  }
  return response.json().catch(() => null);
}

async function fetchUpstreamEpisodeCurrent(titleSlug) {
  const encoded = encodeURIComponent(titleSlug);

  if (config.phimApiBaseUrl) {
    try {
      const data = await fetchJsonSafe(`${config.phimApiBaseUrl}/phim/${encoded}`);
      const movie = data?.movie;
      if (movie && typeof movie === 'object') {
        const ep =
          typeof movie.episode_current === 'string' && movie.episode_current.trim()
            ? movie.episode_current.trim()
            : null;
        if (ep) {
          return {
            episodeCurrent: ep,
            titleName: typeof movie.name === 'string' ? movie.name.trim() : null,
          };
        }
      }
    } catch {
      // Fall through to secondary provider
    }
  }

  if (config.nguoncBaseUrl) {
    try {
      const data = await fetchJsonSafe(`${config.nguoncBaseUrl}/api/film/${encoded}`);
      const movie = data?.movie;
      if (movie && typeof movie === 'object') {
        const ep =
          typeof movie.current_episode === 'string' && movie.current_episode.trim()
            ? movie.current_episode.trim()
            : null;
        if (ep) {
          return {
            episodeCurrent: ep,
            titleName: typeof movie.name === 'string' ? movie.name.trim() : null,
          };
        }
      }
    } catch {
      // Non-fatal upstream lookup error
    }
  }

  return null;
}

async function loadActiveReminders(limit) {
  try {
    const res = await query(
      `SELECT id, user_id, device_fingerprint, title_slug, title_name,
              reminder_type, last_known_episode, notified_at
       FROM movie.title_reminders
       WHERE reminder_type = 'new_episode' OR notified_at IS NULL
       ORDER BY updated_at ASC
       LIMIT $1`,
      [limit]
    );
    return { rows: Array.isArray(res.rows) ? res.rows : [], hasLastKnownColumn: true };
  } catch (err) {
    if (isUndefinedTableError(err)) {
      return { rows: [], hasLastKnownColumn: true, missingTable: true };
    }
    if (isUndefinedColumnError(err)) {
      const res = await query(
        `SELECT id, user_id, device_fingerprint, title_slug, title_name,
                reminder_type, NULL::text AS last_known_episode, notified_at
         FROM movie.title_reminders
         WHERE reminder_type = 'new_episode' OR notified_at IS NULL
         ORDER BY updated_at ASC
         LIMIT $1`,
        [limit]
      );
      return { rows: Array.isArray(res.rows) ? res.rows : [], hasLastKnownColumn: false };
    }
    throw err;
  }
}

async function loadDbTitleEpisodes(slugs) {
  const bySlug = new Map();
  if (slugs.length === 0) {
    return bySlug;
  }
  try {
    const res = await query(
      `SELECT
         t.slug,
         t.type,
         t.title,
         t.seo_meta->>'episodeCurrent' AS episode_current,
         MAX(e.episode_number)::int AS max_episode_number
       FROM movie.titles t
       LEFT JOIN movie.episodes e
         ON e.title_id = t.id AND e.status = 'published'
       WHERE t.slug = ANY($1::text[])
         AND t.status = 'published'
       GROUP BY t.id, t.slug, t.type, t.title, t.seo_meta`,
      [slugs]
    );
    for (const row of res.rows || []) {
      const slug = typeof row.slug === 'string' ? row.slug.trim() : '';
      if (!slug) continue;
      const seoEp =
        typeof row.episode_current === 'string' && row.episode_current.trim()
          ? row.episode_current.trim()
          : null;
      const maxNum = Number(row.max_episode_number);
      const countEp =
        Number.isFinite(maxNum) && maxNum > 0
          ? row.type === 'series'
            ? `Tập ${maxNum}`
            : 'Full'
          : null;
      const episodeCurrent = pickHigherEpisode(seoEp, countEp);
      bySlug.set(slug, {
        episodeCurrent,
        titleName: typeof row.title === 'string' && row.title.trim() ? row.title.trim() : null,
      });
    }
  } catch (err) {
    if (!isUndefinedTableError(err)) {
      throw err;
    }
  }
  return bySlug;
}

async function insertEpisodeDropNotification({
  userId,
  deviceFingerprint,
  titleSlug,
  titleName,
  episodeLabel,
}) {
  const safeName = (titleName || titleSlug).slice(0, 110);
  const title = `Tập mới: ${safeName} (${episodeLabel})`.slice(0, 140);
  const body = `${safeName} vừa cập nhật ${episodeLabel}. Nhấn để xem ngay.`.slice(0, 600);
  const actionUrl = `/phim/${titleSlug}`.slice(0, 300);

  await query(
    `INSERT INTO movie.user_notifications (
       user_id, device_fingerprint, category, title, body, action_url
     )
     VALUES ($1, $2, 'episode_update', $3, $4, $5)`,
    [userId || null, userId ? null : deviceFingerprint || null, title, body, actionUrl]
  );
}

async function markReminderNotified(reminderId, episodeLabel, hasLastKnownColumn) {
  if (hasLastKnownColumn) {
    try {
      await query(
        `UPDATE movie.title_reminders
         SET last_known_episode = $2,
             notified_at = now(),
             updated_at = now()
         WHERE id = $1`,
        [reminderId, episodeLabel]
      );
      return;
    } catch (err) {
      if (!isUndefinedColumnError(err)) {
        throw err;
      }
    }
  }
  await query(
    `UPDATE movie.title_reminders
     SET notified_at = now(),
         updated_at = now()
     WHERE id = $1`,
    [reminderId]
  );
}

async function backfillReminderEpisode(reminderId, episodeLabel, hasLastKnownColumn) {
  if (!hasLastKnownColumn) {
    return;
  }
  try {
    await query(
      `UPDATE movie.title_reminders
       SET last_known_episode = $2,
           updated_at = now()
       WHERE id = $1`,
      [reminderId, episodeLabel]
    );
  } catch (err) {
    if (!isUndefinedColumnError(err)) {
      throw err;
    }
  }
}

export async function runCheckEpisodeDropsJob({
  fetchTitleDetail = null,
  concurrency = DEFAULT_LOOKUP_CONCURRENCY,
  maxReminders = DEFAULT_MAX_REMINDERS,
} = {}) {
  if (!config.databaseUrl) {
    console.log('Skipping episode drop check: DATABASE_URL is not configured.');
    return {
      checkedTitles: 0,
      matchedReminders: 0,
      notificationsCreated: 0,
      updatedReminders: 0,
      skipped: true,
    };
  }

  const safeLimit =
    Number.isInteger(maxReminders) && maxReminders >= 1
      ? Math.min(maxReminders, 2000)
      : DEFAULT_MAX_REMINDERS;

  const { rows: reminders, hasLastKnownColumn, missingTable } =
    await loadActiveReminders(safeLimit);
  if (missingTable || reminders.length === 0) {
    return {
      checkedTitles: 0,
      matchedReminders: 0,
      notificationsCreated: 0,
      updatedReminders: 0,
      skipped: false,
    };
  }

  const remindersBySlug = new Map();
  for (const row of reminders) {
    const slug = typeof row.title_slug === 'string' ? row.title_slug.trim() : '';
    if (!slug) continue;
    let bucket = remindersBySlug.get(slug);
    if (!bucket) {
      bucket = [];
      remindersBySlug.set(slug, bucket);
    }
    bucket.push(row);
  }

  const uniqueSlugs = Array.from(remindersBySlug.keys());
  const dbTitlesBySlug = await loadDbTitleEpisodes(uniqueSlugs);

  const resolvedBySlug = new Map();
  const lookupFn =
    typeof fetchTitleDetail === 'function' ? fetchTitleDetail : fetchUpstreamEpisodeCurrent;

  await runWithConcurrency(uniqueSlugs, concurrency, async (slug) => {
    const bucket = remindersBySlug.get(slug) || [];
    const dbInfo = dbTitlesBySlug.get(slug) || null;
    let bestEpisode = dbInfo?.episodeCurrent ?? null;
    let titleName = dbInfo?.titleName ?? null;

    const dbTriggersAny =
      Boolean(bestEpisode) &&
      bucket.some((r) => isNewerEpisodeDrop(r.last_known_episode, bestEpisode));

    if (!bestEpisode || !dbTriggersAny) {
      try {
        const upstream = await lookupFn(slug);
        const upstreamEp =
          typeof upstream === 'string'
            ? upstream.trim()
            : typeof upstream?.episodeCurrent === 'string'
              ? upstream.episodeCurrent.trim()
              : typeof upstream?.episode_current === 'string'
                ? upstream.episode_current.trim()
                : null;
        if (upstreamEp) {
          bestEpisode = pickHigherEpisode(bestEpisode, upstreamEp);
        }
        if (!titleName && typeof upstream?.titleName === 'string' && upstream.titleName.trim()) {
          titleName = upstream.titleName.trim();
        }
      } catch {
        // Keep DB episode info if upstream lookup fails
      }
    }

    resolvedBySlug.set(slug, { episodeCurrent: bestEpisode, titleName });
  });

  let notificationsCreated = 0;
  let updatedReminders = 0;

  for (const [slug, bucket] of remindersBySlug.entries()) {
    const resolved = resolvedBySlug.get(slug);
    const liveEpisode = resolved?.episodeCurrent ?? null;
    if (!liveEpisode || /trailer|sắp chiếu|sap chieu/i.test(liveEpisode)) {
      continue;
    }

    for (const reminder of bucket) {
      const lastKnown =
        typeof reminder.last_known_episode === 'string' && reminder.last_known_episode.trim()
          ? reminder.last_known_episode.trim()
          : null;

      if (!lastKnown && reminder.notified_at) {
        await backfillReminderEpisode(reminder.id, liveEpisode, hasLastKnownColumn);
        updatedReminders += 1;
        continue;
      }

      if (!isNewerEpisodeDrop(lastKnown, liveEpisode)) {
        continue;
      }

      try {
        await insertEpisodeDropNotification({
          userId: reminder.user_id,
          deviceFingerprint: reminder.device_fingerprint,
          titleSlug: slug,
          titleName: reminder.title_name || resolved?.titleName || slug,
          episodeLabel: liveEpisode,
        });
        notificationsCreated += 1;
      } catch (err) {
        if (isUndefinedTableError(err)) {
          return {
            checkedTitles: uniqueSlugs.length,
            matchedReminders: reminders.length,
            notificationsCreated,
            updatedReminders,
            skipped: false,
          };
        }
        throw err;
      }

      await markReminderNotified(reminder.id, liveEpisode, hasLastKnownColumn);
      updatedReminders += 1;
    }
  }

  console.log(
    `Episode drop digest complete: checked ${uniqueSlugs.length} series across ${reminders.length} reminders, created ${notificationsCreated} notifications (${updatedReminders} reminders updated).`
  );

  return {
    checkedTitles: uniqueSlugs.length,
    matchedReminders: reminders.length,
    notificationsCreated,
    updatedReminders,
    skipped: false,
  };
}

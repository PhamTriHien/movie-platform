import Redis from 'ioredis';
import { config } from '../config.js';
import { withTransaction } from '../db.js';

export const PENDING_PROGRESS_HASH = 'watch_progress:pending';
const UPSERT_CHUNK_SIZE = 200;
const CONDITIONAL_HDEL_CHUNK_SIZE = 200;
const MAX_PG_INT = 2_147_483_647;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const BATCH_UPSERT_SQL = `INSERT INTO movie.live_watch_progress (
  user_id, profile_id, episode_id, title_id, title_slug, episode_slug,
  title_name, episode_title, poster_url, position_seconds, duration_seconds,
  completed, updated_at
)
SELECT
  u.user_id,
  u.profile_id,
  u.episode_id,
  u.title_id,
  u.title_slug,
  u.episode_slug,
  u.title_name,
  u.episode_title,
  u.poster_url,
  u.position_seconds,
  u.duration_seconds,
  u.completed,
  COALESCE(u.updated_at, now())
FROM UNNEST(
  $1::uuid[],
  $2::text[],
  $3::text[],
  $4::text[],
  $5::text[],
  $6::text[],
  $7::text[],
  $8::text[],
  $9::text[],
  $10::integer[],
  $11::integer[],
  $12::boolean[],
  $13::timestamptz[]
) AS u(
  user_id, profile_id, episode_id, title_id, title_slug, episode_slug,
  title_name, episode_title, poster_url, position_seconds, duration_seconds,
  completed, updated_at
)
ON CONFLICT (user_id, profile_id, episode_id)
DO UPDATE SET
  title_id = COALESCE(NULLIF(EXCLUDED.title_id, ''), movie.live_watch_progress.title_id),
  title_slug = COALESCE(NULLIF(EXCLUDED.title_slug, ''), movie.live_watch_progress.title_slug),
  episode_slug = COALESCE(NULLIF(EXCLUDED.episode_slug, ''), movie.live_watch_progress.episode_slug),
  title_name = COALESCE(NULLIF(EXCLUDED.title_name, ''), movie.live_watch_progress.title_name),
  episode_title = COALESCE(NULLIF(EXCLUDED.episode_title, ''), movie.live_watch_progress.episode_title),
  poster_url = COALESCE(NULLIF(EXCLUDED.poster_url, ''), movie.live_watch_progress.poster_url),
  position_seconds = EXCLUDED.position_seconds,
  duration_seconds = GREATEST(movie.live_watch_progress.duration_seconds, EXCLUDED.duration_seconds),
  completed =
    GREATEST(movie.live_watch_progress.duration_seconds, EXCLUDED.duration_seconds) > 0
    AND EXCLUDED.position_seconds >= ROUND(
      GREATEST(movie.live_watch_progress.duration_seconds, EXCLUDED.duration_seconds) * 0.95
    )::integer,
  updated_at = EXCLUDED.updated_at
WHERE movie.live_watch_progress.updated_at <= EXCLUDED.updated_at`;

function clampPgInt(raw) {
  const parsed = Number.parseInt(String(raw ?? 0), 10);
  if (!Number.isFinite(parsed) || parsed < 0) return 0;
  return Math.min(parsed, MAX_PG_INT);
}

function parseValidIsoTimestamp(raw) {
  if (!raw) return null;
  const ms = Date.parse(String(raw));
  return Number.isFinite(ms) ? new Date(ms).toISOString() : null;
}

export function isPermanentPgRowError(err) {
  const code = typeof err?.code === 'string' ? err.code.trim().toUpperCase() : '';
  return /^22[0-9A-Z]{3}$/.test(code) || /^23[0-9A-Z]{3}$/.test(code);
}

function validateProgressEntry(field, rawJson) {
  let item;
  try {
    item = JSON.parse(rawJson);
  } catch {
    return null;
  }
  if (!item || typeof item !== 'object' || Array.isArray(item)) {
    return null;
  }

  const userId = typeof item.userId === 'string' ? item.userId.trim() : '';
  const episodeId = typeof item.episodeId === 'string' ? item.episodeId.trim() : '';
  const titleId = String(item.titleId || item.titleSlug || '').trim();
  const titleSlug = String(item.titleSlug || item.titleId || '').trim();
  if (!userId || !UUID_RE.test(userId) || !episodeId || !titleId) {
    return null;
  }

  const profileId = parsePendingProgressField(field, item);
  const episodeSlug = typeof item.episodeSlug === 'string' ? item.episodeSlug.trim() : '';
  const titleName =
    typeof item.titleName === 'string'
      ? item.titleName.trim()
      : typeof item.title === 'string'
        ? item.title.trim()
        : '';
  const episodeTitle = typeof item.episodeTitle === 'string' ? item.episodeTitle.trim() : '';
  const posterUrl =
    typeof item.posterUrl === 'string' && item.posterUrl.trim() ? item.posterUrl.trim() : null;
  const positionSeconds = clampPgInt(item.positionSeconds);
  const durationSeconds = clampPgInt(item.durationSeconds);
  const completed =
    typeof item.completed === 'boolean'
      ? item.completed
      : durationSeconds > 0 && positionSeconds >= Math.round(durationSeconds * 0.95);
  const updatedAt = parseValidIsoTimestamp(item.updatedAt);
  const updatedAtMs = updatedAt ? Date.parse(updatedAt) : 0;

  return {
    userId,
    profileId,
    episodeId,
    titleId,
    titleSlug,
    episodeSlug,
    titleName,
    episodeTitle,
    posterUrl,
    positionSeconds,
    durationSeconds,
    completed,
    updatedAt,
    updatedAtMs,
  };
}

function buildUnnestParams(rows) {
  return [
    rows.map((r) => r.userId),
    rows.map((r) => r.profileId),
    rows.map((r) => r.episodeId),
    rows.map((r) => r.titleId),
    rows.map((r) => r.titleSlug),
    rows.map((r) => r.episodeSlug),
    rows.map((r) => r.titleName),
    rows.map((r) => r.episodeTitle),
    rows.map((r) => r.posterUrl),
    rows.map((r) => r.positionSeconds),
    rows.map((r) => r.durationSeconds),
    rows.map((r) => r.completed),
    rows.map((r) => r.updatedAt),
  ];
}

export const CONDITIONAL_HDEL_LUA = `
local hkey = KEYS[1]
local deleted = 0
for i = 1, #ARGV, 2 do
  local field = ARGV[i]
  local expected = ARGV[i + 1]
  local current = redis.call('HGET', hkey, field)
  if current == expected then
    redis.call('HDEL', hkey, field)
    deleted = deleted + 1
  end
end
return deleted
`;

export function parsePendingProgressField(field, item = null) {
  if (typeof item?.profileId === 'string' && item.profileId.trim()) {
    return item.profileId.trim();
  }
  const rawField = typeof field === 'string' ? field.trim() : '';
  if (!rawField) {
    return 'default';
  }
  const userId = typeof item?.userId === 'string' ? item.userId.trim() : '';
  const episodeId = typeof item?.episodeId === 'string' ? item.episodeId.trim() : '';
  if (userId && episodeId) {
    if (rawField === `${userId}:${episodeId}`) {
      return 'default';
    }
    const prefix = `${userId}:`;
    const suffix = `:${episodeId}`;
    if (
      rawField.startsWith(prefix) &&
      rawField.endsWith(suffix) &&
      rawField.length > prefix.length + suffix.length
    ) {
      const middle = rawField.slice(prefix.length, rawField.length - suffix.length).trim();
      if (middle) {
        return middle;
      }
    }
  }
  const parts = rawField.split(':');
  if (parts.length >= 3 && parts[1].trim()) {
    return parts[1].trim();
  }
  return 'default';
}

export async function runFlushWatchProgressJob({
  redisClient = null,
  withTransactionFn = withTransaction,
  configOverride = null,
} = {}) {
  const effectiveConfig = configOverride || config;
  if ((!redisClient && !effectiveConfig.redisUrl) || !effectiveConfig.databaseUrl) {
    return { flushed: 0, deleted: 0 };
  }

  const ownsRedis = !redisClient;
  const redis =
    redisClient ||
    new Redis(effectiveConfig.redisUrl, {
      lazyConnect: true,
      maxRetriesPerRequest: 2,
    });
  if (ownsRedis) {
    redis.on('error', (err) => {
      console.error('Flush watch progress Redis error:', err.message);
    });
  }

  try {
    if (ownsRedis) {
      await redis.connect();
    }
    const rawMap = await redis.hgetall(PENDING_PROGRESS_HASH);
    const entries = Object.entries(rawMap || {});
    if (entries.length === 0) {
      return { flushed: 0, deleted: 0 };
    }

    const processedEntries = [];
    const dedupedByKey = new Map();

    for (const [field, rawJson] of entries) {
      const validated = validateProgressEntry(field, rawJson);
      if (!validated) {
        processedEntries.push([field, rawJson]);
        continue;
      }
      const dedupeKey = `${validated.userId}::${validated.profileId}::${validated.episodeId}`;
      const existing = dedupedByKey.get(dedupeKey);
      if (!existing) {
        dedupedByKey.set(dedupeKey, {
          record: validated,
          rawEntries: [[field, rawJson]],
        });
      } else {
        existing.rawEntries.push([field, rawJson]);
        if (validated.updatedAtMs >= existing.record.updatedAtMs) {
          existing.record = validated;
        }
      }
    }

    let abortedOnTransientError = false;
    const validGroups = Array.from(dedupedByKey.values());
    for (let i = 0; i < validGroups.length; i += UPSERT_CHUNK_SIZE) {
      if (abortedOnTransientError) {
        break;
      }
      const chunkGroups = validGroups.slice(i, i + UPSERT_CHUNK_SIZE);
      const chunkRecords = chunkGroups.map((g) => g.record);
      try {
        await withTransactionFn(async (client) => {
          await client.query(BATCH_UPSERT_SQL, buildUnnestParams(chunkRecords));
        });
        for (const group of chunkGroups) {
          processedEntries.push(...group.rawEntries);
        }
      } catch (batchErr) {
        if (!isPermanentPgRowError(batchErr)) {
          console.warn(
            `Transient DB error during batched watch-progress upsert (${batchErr?.code || batchErr?.message || batchErr}); preserving remaining Redis entries.`
          );
          abortedOnTransientError = true;
          break;
        }
        console.warn(
          `Batched watch-progress upsert failed (${batchErr?.message || batchErr}); retrying ${chunkGroups.length} rows individually.`
        );
        for (const group of chunkGroups) {
          try {
            await withTransactionFn(async (client) => {
              await client.query(BATCH_UPSERT_SQL, buildUnnestParams([group.record]));
            });
            processedEntries.push(...group.rawEntries);
          } catch (rowErr) {
            if (isPermanentPgRowError(rowErr)) {
              console.warn(
                `Skipping invalid watch-progress row (${group.record.userId}:${group.record.episodeId}) [${rowErr.code}]: ${rowErr?.message || rowErr}`
              );
              processedEntries.push(...group.rawEntries);
            } else {
              console.warn(
                `Transient DB error while flushing watch-progress row (${group.record.userId}:${group.record.episodeId}) [${rowErr?.code || 'UNKNOWN'}]: ${rowErr?.message || rowErr}; preserving remaining Redis entries.`
              );
              abortedOnTransientError = true;
              break;
            }
          }
        }
      }
    }

    let deleted = 0;
    for (let i = 0; i < processedEntries.length; i += CONDITIONAL_HDEL_CHUNK_SIZE) {
      const chunk = processedEntries.slice(i, i + CONDITIONAL_HDEL_CHUNK_SIZE);
      const flatArgs = [];
      for (const [field, rawJson] of chunk) {
        flatArgs.push(field, rawJson);
      }
      const removed = await redis.eval(
        CONDITIONAL_HDEL_LUA,
        1,
        PENDING_PROGRESS_HASH,
        ...flatArgs
      );
      deleted += Number(removed) || 0;
    }

    console.log(
      `Flushed ${processedEntries.length} buffered watch progress records (${deleted} cleared from Redis).`
    );
    return { flushed: processedEntries.length, deleted };
  } finally {
    if (ownsRedis) {
      await redis.quit().catch(() => {});
    }
  }
}

import Redis from 'ioredis';
import { config } from '../config.js';
import { withTransaction } from '../db.js';

export const PENDING_PROGRESS_HASH = 'watch_progress:pending';
const CONDITIONAL_HDEL_CHUNK_SIZE = 200;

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
    await withTransactionFn(async (client) => {
      for (const [field, rawJson] of entries) {
        let item;
        try {
          item = JSON.parse(rawJson);
        } catch {
          processedEntries.push([field, rawJson]);
          continue;
        }

        const userId = typeof item?.userId === 'string' ? item.userId.trim() : '';
        const episodeId = typeof item?.episodeId === 'string' ? item.episodeId.trim() : '';
        const titleId = String(item?.titleId || item?.titleSlug || '').trim();
        const titleSlug = String(item?.titleSlug || item?.titleId || '').trim();
        if (!userId || !episodeId || !titleId) {
          processedEntries.push([field, rawJson]);
          continue;
        }

        const profileId = parsePendingProgressField(field, item);
        const episodeSlug = typeof item.episodeSlug === 'string' ? item.episodeSlug.trim() : '';
        const titleName = typeof item.titleName === 'string'
          ? item.titleName.trim()
          : typeof item.title === 'string'
            ? item.title.trim()
            : '';
        const episodeTitle = typeof item.episodeTitle === 'string' ? item.episodeTitle.trim() : '';
        const posterUrl =
          typeof item.posterUrl === 'string' && item.posterUrl.trim()
            ? item.posterUrl.trim()
            : null;
        const positionSeconds = Math.max(
          0,
          Number.parseInt(String(item.positionSeconds ?? 0), 10) || 0
        );
        const durationSeconds = Math.max(
          0,
          Number.parseInt(String(item.durationSeconds ?? 0), 10) || 0
        );
        const completed =
          typeof item.completed === 'boolean'
            ? item.completed
            : durationSeconds > 0 && positionSeconds >= Math.round(durationSeconds * 0.95);

        await client.query(
          `INSERT INTO movie.live_watch_progress (
             user_id, profile_id, episode_id, title_id, title_slug, episode_slug,
             title_name, episode_title, poster_url, position_seconds, duration_seconds,
             completed, updated_at
           )
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, COALESCE($13::timestamptz, now()))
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
           WHERE movie.live_watch_progress.updated_at <= EXCLUDED.updated_at`,
          [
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
            item.updatedAt || null,
          ]
        );
        processedEntries.push([field, rawJson]);
      }
    });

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

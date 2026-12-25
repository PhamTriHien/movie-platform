import Redis from 'ioredis';
import { config } from '../config.js';
import { withTransaction } from '../db.js';

const PENDING_PROGRESS_HASH = 'watch_progress:pending';

export async function runFlushWatchProgressJob() {
  if (!config.redisUrl || !config.databaseUrl) {
    return { flushed: 0 };
  }

  const redis = new Redis(config.redisUrl, {
    lazyConnect: true,
    maxRetriesPerRequest: 2,
  });
  redis.on('error', (err) => {
    console.error('Flush watch progress Redis error:', err.message);
  });

  try {
    await redis.connect();
    const rawMap = await redis.hgetall(PENDING_PROGRESS_HASH);
    const entries = Object.entries(rawMap || {});
    if (entries.length === 0) {
      return { flushed: 0 };
    }

    const processedFields = [];
    await withTransaction(async (client) => {
      for (const [field, rawJson] of entries) {
        let item;
        try {
          item = JSON.parse(rawJson);
        } catch {
          processedFields.push(field);
          continue;
        }

        if (!item?.userId || !item?.episodeId || !item?.titleId) {
          processedFields.push(field);
          continue;
        }

        const positionSeconds = Math.max(0, Number.parseInt(String(item.positionSeconds ?? 0), 10) || 0);
        const durationSeconds = Math.max(0, Number.parseInt(String(item.durationSeconds ?? 0), 10) || 0);
        const completed =
          durationSeconds > 0 && positionSeconds >= Math.round(durationSeconds * 0.95);

        await client.query(
          `INSERT INTO movie.watch_progress (
             user_id, episode_id, title_id, position_seconds, duration_seconds, completed, updated_at
           )
           VALUES ($1, $2, $3, $4, $5, $6, COALESCE($7::timestamptz, now()))
           ON CONFLICT (user_id, episode_id)
           DO UPDATE SET
             position_seconds = EXCLUDED.position_seconds,
             duration_seconds = GREATEST(movie.watch_progress.duration_seconds, EXCLUDED.duration_seconds),
             completed = movie.watch_progress.completed OR EXCLUDED.completed,
             updated_at = EXCLUDED.updated_at
           WHERE movie.watch_progress.updated_at <= EXCLUDED.updated_at`,
          [
            item.userId,
            item.episodeId,
            item.titleId,
            positionSeconds,
            durationSeconds,
            completed,
            item.updatedAt || null,
          ]
        );
        processedFields.push(field);
      }
    });

    if (processedFields.length > 0) {
      await redis.hdel(PENDING_PROGRESS_HASH, ...processedFields);
    }

    console.log(`Flushed ${processedFields.length} buffered watch progress records.`);
    return { flushed: processedFields.length };
  } finally {
    await redis.quit().catch(() => {});
  }
}

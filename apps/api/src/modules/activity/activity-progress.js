import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { supabaseRestRequest, supabaseRpc } from '../../database/supabase-rest.js';
import {
  UUID_RE,
  WATCH_COMPLETION_RATIO,
  activityStore,
  emitUserRealtimeEvent,
  ensureLocalUserBucket,
  mapWatchProgressRow,
  normalizeContinueWatchingItems,
  normalizeProfileId,
  normalizeStringId,
  normalizeUserId,
  recordSyncTombstones,
  toIso,
  toTimestampMs,
  upsertLocalTombstones,
  useSupabaseCloud,
} from './activity.store.js';

export async function listContinueWatching(userIdOrOpts, opts = {}) {
  const params =
    typeof userIdOrOpts === 'object' && userIdOrOpts !== null
      ? userIdOrOpts
      : { ...opts, userId: userIdOrOpts };
  const userId = normalizeUserId(params.userId);
  const profileId = normalizeProfileId(params.profileId);
  const accessToken = params.accessToken ?? null;
  const includeCompleted = Boolean(params.includeCompleted);
  const limit = Number.isInteger(params.limit) && params.limit > 0 ? Math.min(params.limit, 200) : 40;

  if (useSupabaseCloud(accessToken)) {
    const queryParams = {
      user_id: `eq.${userId}`,
      profile_id: `eq.${profileId}`,
      order: 'updated_at.desc',
      limit: String(limit),
    };
    if (!includeCompleted) {
      queryParams.completed = 'eq.false';
    }
    const rows = await supabaseRestRequest('live_watch_progress', {
      method: 'GET',
      query: queryParams,
      accessToken,
    });
    return normalizeContinueWatchingItems((Array.isArray(rows) ? rows : []).map(mapWatchProgressRow));
  }

  if (env.hasDatabaseUrl) {
    const liveRes = await query(
      `SELECT episode_id, title_id, title_slug, episode_slug, title_name, episode_title,
              poster_url, position_seconds, duration_seconds, completed, updated_at, profile_id
       FROM movie.live_watch_progress
       WHERE user_id = $1 AND profile_id = $2 ${includeCompleted ? '' : 'AND completed = false'}
       ORDER BY updated_at DESC
       LIMIT $3`,
      [userId, profileId, limit]
    );
    if (liveRes.rowCount > 0 || profileId !== 'default') {
      return normalizeContinueWatchingItems(liveRes.rows.map(mapWatchProgressRow));
    }

    const legacyRes = await query(
      `SELECT
         wp.episode_id, wp.title_id, t.slug AS title_slug, e.slug AS episode_slug,
         t.title AS title_name, e.title AS episode_title, t.poster_url,
         wp.position_seconds, wp.duration_seconds, wp.completed, wp.updated_at
       FROM movie.watch_progress wp
       JOIN movie.episodes e ON e.id = wp.episode_id
       JOIN movie.titles t ON t.id = wp.title_id
       WHERE wp.user_id = $1
         ${includeCompleted ? '' : 'AND wp.completed = false'}
         AND e.status = 'published'
         AND t.status = 'published'
       ORDER BY wp.updated_at DESC
       LIMIT $2`,
      [userId, limit]
    );
    return normalizeContinueWatchingItems(legacyRes.rows.map(mapWatchProgressRow));
  }

  const state = await activityStore.read();
  const list = Array.isArray(state.watchProgress?.[userId]) ? state.watchProgress[userId] : [];
  const mapped = list
    .filter((item) => item.profileId === profileId && (includeCompleted || !item.completed))
    .sort((a, b) => toTimestampMs(b.updatedAt) - toTimestampMs(a.updatedAt))
    .slice(0, limit)
    .map(mapWatchProgressRow);
  return normalizeContinueWatchingItems(mapped);
}

export async function getWatchProgressByEpisode({
  userId,
  profileId = 'default',
  episodeId,
  accessToken = null,
}) {
  const cleanUserId = normalizeUserId(userId);
  const cleanProfileId = normalizeProfileId(profileId);
  const cleanEpisodeId = normalizeStringId(episodeId, 'episodeId');

  if (useSupabaseCloud(accessToken)) {
    const rows = await supabaseRestRequest('live_watch_progress', {
      method: 'GET',
      query: {
        user_id: `eq.${cleanUserId}`,
        profile_id: `eq.${cleanProfileId}`,
        episode_id: `eq.${cleanEpisodeId}`,
        limit: '1',
      },
      accessToken,
    });
    const row = Array.isArray(rows) ? rows[0] : rows;
    return row ? mapWatchProgressRow(row) : null;
  }

  if (env.hasDatabaseUrl) {
    const liveRes = await query(
      `SELECT episode_id, title_id, title_slug, episode_slug, title_name, episode_title,
              poster_url, position_seconds, duration_seconds, completed, updated_at, profile_id
       FROM movie.live_watch_progress
       WHERE user_id = $1 AND profile_id = $2 AND episode_id = $3
       LIMIT 1`,
      [cleanUserId, cleanProfileId, cleanEpisodeId]
    );
    if (liveRes.rowCount > 0) {
      return mapWatchProgressRow(liveRes.rows[0]);
    }

    if (cleanProfileId === 'default' && UUID_RE.test(cleanEpisodeId)) {
      const legacyRes = await query(
        `SELECT
           wp.episode_id, wp.title_id, t.slug AS title_slug, e.slug AS episode_slug,
           t.title AS title_name, e.title AS episode_title, t.poster_url,
           wp.position_seconds, wp.duration_seconds, wp.completed, wp.updated_at
         FROM movie.watch_progress wp
         JOIN movie.episodes e ON e.id = wp.episode_id
         JOIN movie.titles t ON t.id = wp.title_id
         WHERE wp.user_id = $1
           AND wp.episode_id = $2
           AND e.status = 'published'
           AND t.status = 'published'
         LIMIT 1`,
        [cleanUserId, cleanEpisodeId]
      );
      if (legacyRes.rowCount > 0) {
        return mapWatchProgressRow(legacyRes.rows[0]);
      }
    }

    return null;
  }

  const state = await activityStore.read();
  const list = Array.isArray(state.watchProgress?.[cleanUserId]) ? state.watchProgress[cleanUserId] : [];
  const match = list.find(
    (item) => item.profileId === cleanProfileId && item.episodeId === cleanEpisodeId
  );
  return match ? mapWatchProgressRow(match) : null;
}

export async function upsertWatchProgress({
  userId,
  profileId = 'default',
  episodeId,
  titleId = null,
  titleSlug = null,
  episodeSlug = '',
  title = '',
  episodeTitle = '',
  posterUrl = null,
  backdropUrl = null,
  posterAspect = null,
  positionSeconds,
  durationSeconds,
  completed = null,
  updatedAt = null,
  accessToken = null,
  emitEvent = true,
}) {
  const cleanUserId = normalizeUserId(userId);
  const cleanProfileId = normalizeProfileId(profileId);
  const cleanEpisodeId = normalizeStringId(episodeId, 'episodeId');
  const pos = Number(positionSeconds);
  const dur = Number(durationSeconds);

  if (!Number.isInteger(pos) || pos < 0) {
    throw new HttpError(400, 'positionSeconds must be a non-negative integer');
  }
  if (!Number.isInteger(dur) || dur < 0) {
    throw new HttpError(400, 'durationSeconds must be a non-negative integer');
  }

  const hasExplicitTitleSlug = typeof titleSlug === 'string' && Boolean(titleSlug.trim());
  const hasExplicitTitleId = typeof titleId === 'string' && Boolean(titleId.trim());
  const resolvedTitleSlug = hasExplicitTitleSlug ? titleSlug.trim().slice(0, 200) : '';
  const resolvedTitleId = hasExplicitTitleId
    ? titleId.trim().slice(0, 200)
    : resolvedTitleSlug || cleanEpisodeId;
  const hasExplicitCompleted = typeof completed === 'boolean';
  const resolvedCompleted = hasExplicitCompleted
    ? completed
    : dur > 0 && pos >= Math.round(dur * WATCH_COMPLETION_RATIO);
  const updatedAtIso = toIso(updatedAt, new Date().toISOString());
  const cleanBackdropUrl =
    typeof backdropUrl === 'string' && backdropUrl.trim() ? backdropUrl.trim() : null;
  const cleanPosterAspect =
    typeof posterAspect === 'string' && posterAspect.trim() ? posterAspect.trim() : null;

  const record = {
    user_id: cleanUserId,
    profile_id: cleanProfileId,
    episode_id: cleanEpisodeId,
    title_id: resolvedTitleId,
    title_slug: resolvedTitleSlug || resolvedTitleId,
    episode_slug: typeof episodeSlug === 'string' ? episodeSlug.trim().slice(0, 200) : '',
    title_name: typeof title === 'string' ? title.trim().slice(0, 300) : '',
    episode_title: typeof episodeTitle === 'string' ? episodeTitle.trim().slice(0, 300) : '',
    poster_url: typeof posterUrl === 'string' && posterUrl.trim() ? posterUrl.trim() : null,
    position_seconds: pos,
    duration_seconds: dur,
    completed: resolvedCompleted,
    updated_at: updatedAtIso,
  };
  const optionalPresentation = {
    ...(cleanBackdropUrl ? { backdropUrl: cleanBackdropUrl } : {}),
    ...(cleanPosterAspect ? { posterAspect: cleanPosterAspect } : {}),
  };

  if (useSupabaseCloud(accessToken)) {
    try {
      const rpcSaved = await supabaseRpc(
        'rpc_upsert_watch_progress',
        {
          p_profile_id: cleanProfileId,
          p_episode_id: cleanEpisodeId,
          p_title_id: hasExplicitTitleId ? resolvedTitleId : resolvedTitleSlug,
          p_title_slug: resolvedTitleSlug,
          p_episode_slug: record.episode_slug,
          p_title_name: record.title_name,
          p_episode_title: record.episode_title,
          p_poster_url: record.poster_url,
          p_position_seconds: pos,
          p_duration_seconds: dur,
          p_completed: hasExplicitCompleted ? completed : null,
          p_updated_at: updatedAtIso,
        },
        { accessToken }
      );
      if (rpcSaved && typeof rpcSaved === 'object') {
        const mapped = mapWatchProgressRow({ ...optionalPresentation, ...rpcSaved });
        const stale = toTimestampMs(mapped.updatedAt) > toTimestampMs(updatedAtIso);
        if (!stale && emitEvent) {
          void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
            scope: 'watch_progress',
            updatedAt: mapped.updatedAt,
          });
        }
        return { saved: !stale, ...(stale ? { stale: true } : {}), item: mapped };
      }
    } catch (err) {
      const missingRpc =
        err?.statusCode === 404 ||
        /rpc_upsert_watch_progress|PGRST202|Could not find the function/i.test(err?.message || '');
      if (!missingRpc) {
        throw err;
      }
    }

    const existingRows = await supabaseRestRequest('live_watch_progress', {
      method: 'GET',
      query: {
        user_id: `eq.${cleanUserId}`,
        profile_id: `eq.${cleanProfileId}`,
        episode_id: `eq.${cleanEpisodeId}`,
        limit: '1',
      },
      accessToken,
    });
    const existing = Array.isArray(existingRows) ? existingRows[0] : existingRows;
    if (existing && toTimestampMs(existing.updated_at) > toTimestampMs(updatedAtIso)) {
      return {
        saved: false,
        stale: true,
        item: mapWatchProgressRow({ ...optionalPresentation, ...existing }),
      };
    }

    const mergedDuration = existing ? Math.max(Number(existing.duration_seconds || 0), dur) : dur;
    const mergedCompleted = hasExplicitCompleted
      ? completed
      : mergedDuration > 0 && pos >= Math.round(mergedDuration * WATCH_COMPLETION_RATIO);
    const mergedRecord = existing
      ? {
          ...record,
          title_id: hasExplicitTitleId ? resolvedTitleId : existing.title_id || resolvedTitleId,
          title_slug: resolvedTitleSlug || existing.title_slug || resolvedTitleId,
          episode_slug: record.episode_slug || existing.episode_slug || '',
          title_name: record.title_name || existing.title_name || '',
          episode_title: record.episode_title || existing.episode_title || '',
          poster_url: record.poster_url || existing.poster_url || null,
          duration_seconds: mergedDuration,
          completed: mergedCompleted,
        }
      : record;

    const rows = await supabaseRestRequest('live_watch_progress', {
      method: 'POST',
      query: { on_conflict: 'user_id,profile_id,episode_id' },
      body: mergedRecord,
      accessToken,
      prefer: 'resolution=merge-duplicates,return=representation',
    });
    const saved = Array.isArray(rows) ? rows[0] : rows;
    const item = mapWatchProgressRow({ ...optionalPresentation, ...(saved || mergedRecord) });
    if (emitEvent) {
      void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
        scope: 'watch_progress',
        updatedAt: item.updatedAt,
      });
    }
    return {
      saved: true,
      item,
    };
  }

  if (env.hasDatabaseUrl) {
    const upsertRes = await query(
      `INSERT INTO movie.live_watch_progress (
         user_id, profile_id, episode_id, title_id, title_slug, episode_slug,
         title_name, episode_title, poster_url, position_seconds, duration_seconds, completed, updated_at
       )
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13)
       ON CONFLICT (user_id, profile_id, episode_id)
       DO UPDATE SET
         title_id = CASE WHEN $14 THEN EXCLUDED.title_id ELSE COALESCE(NULLIF(movie.live_watch_progress.title_id, ''), EXCLUDED.title_id) END,
         title_slug = CASE WHEN $15 THEN EXCLUDED.title_slug ELSE COALESCE(NULLIF(movie.live_watch_progress.title_slug, ''), EXCLUDED.title_slug) END,
         episode_slug = COALESCE(NULLIF(EXCLUDED.episode_slug, ''), movie.live_watch_progress.episode_slug),
         title_name = COALESCE(NULLIF(EXCLUDED.title_name, ''), movie.live_watch_progress.title_name),
         episode_title = COALESCE(NULLIF(EXCLUDED.episode_title, ''), movie.live_watch_progress.episode_title),
         poster_url = COALESCE(NULLIF(EXCLUDED.poster_url, ''), movie.live_watch_progress.poster_url),
         position_seconds = EXCLUDED.position_seconds,
         duration_seconds = GREATEST(movie.live_watch_progress.duration_seconds, EXCLUDED.duration_seconds),
         completed = CASE
           WHEN $16 THEN EXCLUDED.completed
           ELSE GREATEST(movie.live_watch_progress.duration_seconds, EXCLUDED.duration_seconds) > 0
             AND EXCLUDED.position_seconds >= ROUND(
               GREATEST(movie.live_watch_progress.duration_seconds, EXCLUDED.duration_seconds) * $17
             )::integer
         END,
         updated_at = EXCLUDED.updated_at
       WHERE movie.live_watch_progress.updated_at <= EXCLUDED.updated_at
       RETURNING episode_id, title_id, title_slug, episode_slug, title_name, episode_title,
                 poster_url, position_seconds, duration_seconds, completed, updated_at, profile_id`,
      [
        record.user_id,
        record.profile_id,
        record.episode_id,
        record.title_id,
        record.title_slug,
        record.episode_slug,
        record.title_name,
        record.episode_title,
        record.poster_url,
        record.position_seconds,
        record.duration_seconds,
        record.completed,
        record.updated_at,
        hasExplicitTitleId,
        hasExplicitTitleSlug,
        hasExplicitCompleted,
        WATCH_COMPLETION_RATIO,
      ]
    );

    if (upsertRes.rowCount === 0) {
      const existingRes = await query(
        `SELECT episode_id, title_id, title_slug, episode_slug, title_name, episode_title,
                poster_url, position_seconds, duration_seconds, completed, updated_at, profile_id
         FROM movie.live_watch_progress
         WHERE user_id = $1 AND profile_id = $2 AND episode_id = $3
         LIMIT 1`,
        [cleanUserId, cleanProfileId, cleanEpisodeId]
      );
      const existingRow = existingRes.rows[0];
      return {
        saved: false,
        stale: true,
        item: mapWatchProgressRow({ ...optionalPresentation, ...(existingRow || record) }),
      };
    }

    if (cleanProfileId === 'default' && UUID_RE.test(cleanEpisodeId)) {
      const epResult = await query(
        `SELECT title_id FROM movie.episodes WHERE id = $1 AND status = 'published'`,
        [cleanEpisodeId]
      );
      const episode = epResult.rows[0];
      if (episode) {
        await query(
          `INSERT INTO movie.watch_progress (
             user_id, episode_id, title_id, position_seconds, duration_seconds, completed, updated_at
           )
           VALUES ($1, $2, $3, $4, $5, $6, $7)
           ON CONFLICT (user_id, episode_id)
           DO UPDATE SET
             position_seconds = EXCLUDED.position_seconds,
             duration_seconds = GREATEST(movie.watch_progress.duration_seconds, EXCLUDED.duration_seconds),
             completed = CASE
               WHEN $8 THEN EXCLUDED.completed
               ELSE GREATEST(movie.watch_progress.duration_seconds, EXCLUDED.duration_seconds) > 0
                 AND EXCLUDED.position_seconds >= ROUND(
                   GREATEST(movie.watch_progress.duration_seconds, EXCLUDED.duration_seconds) * $9
                 )::integer
             END,
             updated_at = EXCLUDED.updated_at
           WHERE movie.watch_progress.updated_at <= EXCLUDED.updated_at`,
          [
            cleanUserId,
            cleanEpisodeId,
            episode.title_id,
            pos,
            dur,
            resolvedCompleted,
            updatedAtIso,
            hasExplicitCompleted,
            WATCH_COMPLETION_RATIO,
          ]
        );
      }
    }

    const item = mapWatchProgressRow({ ...optionalPresentation, ...upsertRes.rows[0] });
    if (emitEvent) {
      void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
        scope: 'watch_progress',
        updatedAt: item.updatedAt,
      });
    }
    return {
      saved: true,
      item,
    };
  }

  const localResult = await activityStore.mutate((state) => {
    ensureLocalUserBucket(state, cleanUserId);
    const list = state.watchProgress[cleanUserId];
    const idx = list.findIndex(
      (item) => item.profileId === cleanProfileId && item.episodeId === cleanEpisodeId
    );
    const incoming = mapWatchProgressRow({ ...record, ...optionalPresentation });
    if (idx >= 0) {
      const existing = list[idx];
      if (toTimestampMs(existing.updatedAt) > toTimestampMs(incoming.updatedAt)) {
        return { saved: false, stale: true, item: mapWatchProgressRow(existing) };
      }
      const mergedDuration = Math.max(Number(existing.durationSeconds || 0), dur);
      const mergedCompleted = hasExplicitCompleted
        ? completed
        : mergedDuration > 0 && pos >= Math.round(mergedDuration * WATCH_COMPLETION_RATIO);
      const merged = mapWatchProgressRow({
        ...existing,
        ...incoming,
        titleId: hasExplicitTitleId ? incoming.titleId : existing.titleId || incoming.titleId,
        titleSlug: resolvedTitleSlug || existing.titleSlug || incoming.titleSlug,
        episodeSlug: incoming.episodeSlug || existing.episodeSlug || '',
        title: incoming.title || existing.title || '',
        episodeTitle: incoming.episodeTitle || existing.episodeTitle || '',
        posterUrl: incoming.posterUrl || existing.posterUrl || null,
        backdropUrl: incoming.backdropUrl || existing.backdropUrl || null,
        posterAspect: incoming.posterAspect || existing.posterAspect || null,
        durationSeconds: mergedDuration,
        completed: mergedCompleted,
      });
      list[idx] = merged;
      return { saved: true, item: merged };
    }
    list.unshift(incoming);
    return { saved: true, item: incoming };
  });
  if (localResult?.saved && emitEvent) {
    void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
      scope: 'watch_progress',
      updatedAt: localResult.item?.updatedAt || updatedAtIso,
    });
  }
  return localResult;
}

export async function deleteWatchProgress({
  userId,
  profileId = 'default',
  episodeId,
  deletedAt = null,
  recordTombstone = true,
  accessToken = null,
  emitEvent = true,
}) {
  const cleanUserId = normalizeUserId(userId);
  const cleanProfileId = normalizeProfileId(profileId);
  const cleanEpisodeId = normalizeStringId(episodeId, 'episodeId');
  const deletedAtIso = toIso(deletedAt, new Date().toISOString());
  const tombstoneEntry = {
    entityType: 'watch_progress',
    profileId: cleanProfileId,
    entityId: cleanEpisodeId,
    deletedAt: deletedAtIso,
  };

  if (useSupabaseCloud(accessToken)) {
    await supabaseRestRequest('live_watch_progress', {
      method: 'DELETE',
      query: {
        user_id: `eq.${cleanUserId}`,
        profile_id: `eq.${cleanProfileId}`,
        episode_id: `eq.${cleanEpisodeId}`,
      },
      accessToken,
    });
    if (recordTombstone) {
      await recordSyncTombstones({ userId: cleanUserId, tombstones: [tombstoneEntry], accessToken });
    }
    if (emitEvent) {
      void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
        scope: 'watch_progress',
        updatedAt: deletedAtIso,
      });
    }
    return { removed: true };
  }

  if (env.hasDatabaseUrl) {
    await query(
      `DELETE FROM movie.live_watch_progress
       WHERE user_id = $1 AND profile_id = $2 AND episode_id = $3`,
      [cleanUserId, cleanProfileId, cleanEpisodeId]
    );
    if (UUID_RE.test(cleanEpisodeId) && cleanProfileId === 'default') {
      await query(`DELETE FROM movie.watch_progress WHERE user_id = $1 AND episode_id = $2`, [
        cleanUserId,
        cleanEpisodeId,
      ]);
    }
    if (recordTombstone) {
      await recordSyncTombstones({ userId: cleanUserId, tombstones: [tombstoneEntry] });
    }
    if (emitEvent) {
      void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
        scope: 'watch_progress',
        updatedAt: deletedAtIso,
      });
    }
    return { removed: true };
  }

  await activityStore.mutate((state) => {
    ensureLocalUserBucket(state, cleanUserId);
    state.watchProgress[cleanUserId] = state.watchProgress[cleanUserId].filter(
      (item) => !(item.profileId === cleanProfileId && item.episodeId === cleanEpisodeId)
    );
    if (recordTombstone) {
      upsertLocalTombstones(state, cleanUserId, [tombstoneEntry]);
    }
    return true;
  });
  if (emitEvent) {
    void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
      scope: 'watch_progress',
      updatedAt: deletedAtIso,
    });
  }
  return { removed: true };
}

export async function clearWatchProgress({
  userId,
  profileId = 'default',
  deletedAt = null,
  recordTombstone = true,
  accessToken = null,
  emitEvent = true,
}) {
  const cleanUserId = normalizeUserId(userId);
  const cleanProfileId = normalizeProfileId(profileId);
  const deletedAtIso = toIso(deletedAt, new Date().toISOString());
  const tombstoneEntry = {
    entityType: 'watch_progress',
    profileId: cleanProfileId,
    entityId: '*',
    deletedAt: deletedAtIso,
  };

  if (useSupabaseCloud(accessToken)) {
    await supabaseRestRequest('live_watch_progress', {
      method: 'DELETE',
      query: {
        user_id: `eq.${cleanUserId}`,
        profile_id: `eq.${cleanProfileId}`,
      },
      accessToken,
    });
    if (recordTombstone) {
      await recordSyncTombstones({ userId: cleanUserId, tombstones: [tombstoneEntry], accessToken });
    }
    if (emitEvent) {
      void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
        scope: 'watch_progress',
        updatedAt: deletedAtIso,
      });
    }
    return { cleared: true };
  }

  if (env.hasDatabaseUrl) {
    await query(
      `DELETE FROM movie.live_watch_progress WHERE user_id = $1 AND profile_id = $2`,
      [cleanUserId, cleanProfileId]
    );
    if (cleanProfileId === 'default') {
      await query(`DELETE FROM movie.watch_progress WHERE user_id = $1`, [cleanUserId]);
    }
    if (recordTombstone) {
      await recordSyncTombstones({ userId: cleanUserId, tombstones: [tombstoneEntry] });
    }
    if (emitEvent) {
      void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
        scope: 'watch_progress',
        updatedAt: deletedAtIso,
      });
    }
    return { cleared: true };
  }

  await activityStore.mutate((state) => {
    ensureLocalUserBucket(state, cleanUserId);
    state.watchProgress[cleanUserId] = state.watchProgress[cleanUserId].filter(
      (item) => item.profileId !== cleanProfileId
    );
    if (recordTombstone) {
      upsertLocalTombstones(state, cleanUserId, [tombstoneEntry]);
    }
    return true;
  });
  if (emitEvent) {
    void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
      scope: 'watch_progress',
      updatedAt: deletedAtIso,
    });
  }
  return { cleared: true };
}

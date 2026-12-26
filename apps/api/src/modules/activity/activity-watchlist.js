import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { supabaseRestRequest } from '../../database/supabase-rest.js';
import { mapTitleSummaryRow } from '../catalog/catalog.service.js';
import {
  UUID_RE,
  activityStore,
  emitUserRealtimeEvent,
  ensureLocalUserBucket,
  isMissingTableError,
  mapCollectionRow,
  mapWatchlistRow,
  normalizeCollectionId,
  normalizeCollectionTitleSlugs,
  normalizeProfileId,
  normalizeSearchQuery,
  normalizeStringId,
  normalizeUserId,
  normalizeWatchlistItems,
  recordSyncTombstones,
  toIso,
  toTimestampMs,
  upsertLocalTombstones,
  useSupabaseCloud,
} from './activity.store.js';

export async function listWatchlist(userIdOrOpts, opts = {}) {
  const params =
    typeof userIdOrOpts === 'object' && userIdOrOpts !== null
      ? userIdOrOpts
      : { ...opts, userId: userIdOrOpts };
  const userId = normalizeUserId(params.userId);
  const profileId = normalizeProfileId(params.profileId);
  const accessToken = params.accessToken ?? null;

  if (useSupabaseCloud(accessToken)) {
    const rows = await supabaseRestRequest('live_watchlist', {
      method: 'GET',
      query: {
        user_id: `eq.${userId}`,
        profile_id: `eq.${profileId}`,
        order: 'saved_at.desc',
      },
      accessToken,
    });
    return normalizeWatchlistItems((Array.isArray(rows) ? rows : []).map(mapWatchlistRow));
  }

  if (env.hasDatabaseUrl) {
    const liveRes = await query(
      `SELECT title_id, title_slug, title_json, saved_at, profile_id
       FROM movie.live_watchlist
       WHERE user_id = $1 AND profile_id = $2
       ORDER BY saved_at DESC`,
      [userId, profileId]
    );
    if (liveRes.rowCount > 0 || profileId !== 'default') {
      return normalizeWatchlistItems(liveRes.rows.map(mapWatchlistRow));
    }

    const legacyRes = await query(
      `SELECT
         t.id, t.slug, t.type, t.title, t.original_title, t.synopsis,
         t.release_year, t.country_code, t.age_rating, t.poster_url, t.backdrop_url,
         EXISTS (
           SELECT 1
           FROM movie.episodes e
           JOIN movie.media_assets ma ON ma.episode_id = e.id
           WHERE e.title_id = t.id
             AND e.status = 'published'
             AND ma.status = 'ready'
             AND ma.drm_protected = true
         ) AS drm_protected,
         coalesce(
           (
             SELECT jsonb_agg(
               jsonb_build_object('id', g.id, 'slug', g.slug, 'name', g.name)
               ORDER BY g.name ASC
             )
             FROM movie.title_genres tg
             JOIN movie.genres g ON g.id = tg.genre_id
             WHERE tg.title_id = t.id
           ),
           '[]'::jsonb
         ) AS genres
       FROM movie.watchlist w
       JOIN movie.titles t ON t.id = w.title_id
       WHERE w.user_id = $1 AND t.status = 'published'
       ORDER BY w.created_at DESC`,
      [userId]
    );
    return normalizeWatchlistItems(legacyRes.rows.map(mapTitleSummaryRow));
  }

  const state = await activityStore.read();
  const list = Array.isArray(state.watchlist?.[userId]) ? state.watchlist[userId] : [];
  return normalizeWatchlistItems(
    list
      .filter((item) => item.profileId === profileId)
      .sort((a, b) => toTimestampMs(b.savedAt) - toTimestampMs(a.savedAt))
      .map(mapWatchlistRow)
  );
}

export async function addToWatchlist({
  userId,
  profileId = 'default',
  titleId,
  titleSlug = null,
  title = null,
  type = null,
  posterUrl = null,
  savedAt = null,
  accessToken = null,
  emitEvent = true,
}) {
  const cleanUserId = normalizeUserId(userId);
  const cleanProfileId = normalizeProfileId(profileId);
  const cleanTitleId = normalizeStringId(titleId, 'titleId');
  const cleanType = typeof type === 'string' && type.trim() ? type.trim() : null;
  const cleanPosterUrl = typeof posterUrl === 'string' && posterUrl.trim() ? posterUrl.trim() : null;
  let titleObj = {};
  if (title && typeof title === 'object' && !Array.isArray(title)) {
    titleObj = title;
  } else if (typeof title === 'string' && title.trim()) {
    titleObj = {
      title: title.trim().slice(0, 300),
      type: cleanType || 'movie',
      ...(cleanPosterUrl ? { posterUrl: cleanPosterUrl } : {}),
    };
  }
  const resolvedSlug =
    typeof titleSlug === 'string' && titleSlug.trim()
      ? titleSlug.trim().slice(0, 200)
      : typeof titleObj.slug === 'string' && titleObj.slug.trim()
        ? titleObj.slug.trim().slice(0, 200)
        : cleanTitleId;
  const savedAtIso = toIso(savedAt, new Date().toISOString());
  const titleJson = {
    ...titleObj,
    id: titleObj.id || cleanTitleId,
    slug: resolvedSlug,
    type: titleObj.type || cleanType || 'movie',
    ...(titleObj.posterUrl ? {} : cleanPosterUrl ? { posterUrl: cleanPosterUrl } : {}),
  };

  if (useSupabaseCloud(accessToken)) {
    await supabaseRestRequest('live_watchlist', {
      method: 'POST',
      query: { on_conflict: 'user_id,profile_id,title_id' },
      body: {
        user_id: cleanUserId,
        profile_id: cleanProfileId,
        title_id: cleanTitleId,
        title_slug: resolvedSlug,
        title_json: titleJson,
        saved_at: savedAtIso,
      },
      accessToken,
      prefer: 'resolution=merge-duplicates,return=representation',
    });
    if (emitEvent) {
      void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
        scope: 'watchlist',
        updatedAt: savedAtIso,
      });
    }
    return { saved: true };
  }

  if (env.hasDatabaseUrl) {
    await query(
      `INSERT INTO movie.live_watchlist (user_id, profile_id, title_id, title_slug, title_json, saved_at)
       VALUES ($1, $2, $3, $4, $5::jsonb, $6)
       ON CONFLICT (user_id, profile_id, title_id)
       DO UPDATE SET
         title_slug = EXCLUDED.title_slug,
         title_json = EXCLUDED.title_json,
         saved_at = EXCLUDED.saved_at
       WHERE movie.live_watchlist.saved_at <= EXCLUDED.saved_at`,
      [cleanUserId, cleanProfileId, cleanTitleId, resolvedSlug, JSON.stringify(titleJson), savedAtIso]
    );

    if (UUID_RE.test(cleanTitleId)) {
      const titleCheck = await query(
        `SELECT id FROM movie.titles WHERE id = $1 AND status = 'published'`,
        [cleanTitleId]
      );
      if (titleCheck.rowCount > 0) {
        await query(
          `INSERT INTO movie.watchlist (user_id, title_id)
           VALUES ($1, $2)
           ON CONFLICT (user_id, title_id) DO NOTHING`,
          [cleanUserId, cleanTitleId]
        );
      }
    }
    if (emitEvent) {
      void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
        scope: 'watchlist',
        updatedAt: savedAtIso,
      });
    }
    return { saved: true };
  }

  await activityStore.mutate((state) => {
    ensureLocalUserBucket(state, cleanUserId);
    const list = state.watchlist[cleanUserId];
    const mapped = mapWatchlistRow({
      profile_id: cleanProfileId,
      title_id: cleanTitleId,
      title_slug: resolvedSlug,
      title_json: titleJson,
      saved_at: savedAtIso,
    });
    const idx = list.findIndex(
      (item) => item.profileId === cleanProfileId && item.id === cleanTitleId
    );
    if (idx >= 0) {
      if (toTimestampMs(list[idx].savedAt) > toTimestampMs(mapped.savedAt)) {
        return true;
      }
      list[idx] = mapped;
    } else {
      list.unshift(mapped);
    }
    return true;
  });

  if (emitEvent) {
    void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
      scope: 'watchlist',
      updatedAt: savedAtIso,
    });
  }
  return { saved: true };
}

export async function removeFromWatchlist({
  userId,
  profileId = 'default',
  titleId,
  deletedAt = null,
  recordTombstone = true,
  accessToken = null,
  emitEvent = true,
}) {
  const cleanUserId = normalizeUserId(userId);
  const cleanProfileId = normalizeProfileId(profileId);
  const cleanTitleId = normalizeStringId(titleId, 'titleId');
  const deletedAtIso = toIso(deletedAt, new Date().toISOString());
  const baseTombstone = {
    entityType: 'watchlist',
    profileId: cleanProfileId,
    entityId: cleanTitleId,
    deletedAt: deletedAtIso,
  };

  if (useSupabaseCloud(accessToken)) {
    const deletedRows = await supabaseRestRequest('live_watchlist', {
      method: 'DELETE',
      query: {
        user_id: `eq.${cleanUserId}`,
        profile_id: `eq.${cleanProfileId}`,
        or: `(title_id.eq.${cleanTitleId},title_slug.eq.${cleanTitleId})`,
      },
      accessToken,
      prefer: 'return=representation',
    });
    if (recordTombstone) {
      const entries = [baseTombstone];
      for (const row of Array.isArray(deletedRows) ? deletedRows : []) {
        if (row?.title_id && row.title_id !== cleanTitleId) {
          entries.push({ ...baseTombstone, entityId: row.title_id });
        }
        if (row?.title_slug && row.title_slug !== cleanTitleId) {
          entries.push({ ...baseTombstone, entityId: row.title_slug });
        }
      }
      await recordSyncTombstones({ userId: cleanUserId, tombstones: entries, accessToken });
    }
    if (emitEvent) {
      void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
        scope: 'watchlist',
        updatedAt: deletedAtIso,
      });
    }
    return { removed: true };
  }

  if (env.hasDatabaseUrl) {
    const delRes = await query(
      `DELETE FROM movie.live_watchlist
       WHERE user_id = $1 AND profile_id = $2 AND (title_id = $3 OR title_slug = $3)
       RETURNING title_id, title_slug`,
      [cleanUserId, cleanProfileId, cleanTitleId]
    );
    if (UUID_RE.test(cleanTitleId) && cleanProfileId === 'default') {
      await query(`DELETE FROM movie.watchlist WHERE user_id = $1 AND title_id = $2`, [
        cleanUserId,
        cleanTitleId,
      ]);
    }
    if (recordTombstone) {
      const entries = [baseTombstone];
      for (const row of delRes.rows) {
        if (row.title_id && row.title_id !== cleanTitleId) {
          entries.push({ ...baseTombstone, entityId: row.title_id });
        }
        if (row.title_slug && row.title_slug !== cleanTitleId) {
          entries.push({ ...baseTombstone, entityId: row.title_slug });
        }
      }
      await recordSyncTombstones({ userId: cleanUserId, tombstones: entries });
    }
    if (emitEvent) {
      void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
        scope: 'watchlist',
        updatedAt: deletedAtIso,
      });
    }
    return { removed: true };
  }

  await activityStore.mutate((state) => {
    ensureLocalUserBucket(state, cleanUserId);
    const entries = [baseTombstone];
    state.watchlist[cleanUserId] = state.watchlist[cleanUserId].filter((item) => {
      const matched =
        item.profileId === cleanProfileId && (item.id === cleanTitleId || item.slug === cleanTitleId);
      if (matched && recordTombstone) {
        if (item.id && item.id !== cleanTitleId) {
          entries.push({ ...baseTombstone, entityId: item.id });
        }
        if (item.slug && item.slug !== cleanTitleId) {
          entries.push({ ...baseTombstone, entityId: item.slug });
        }
      }
      return !matched;
    });
    if (recordTombstone) {
      upsertLocalTombstones(state, cleanUserId, entries);
    }
    return true;
  });

  if (emitEvent) {
    void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
      scope: 'watchlist',
      updatedAt: deletedAtIso,
    });
  }
  return { removed: true };
}

export async function listUserCollections({
  userId,
  profileId = 'default',
  includeAllProfiles = false,
  includeDeleted = false,
  accessToken = null,
}) {
  const cleanUserId = normalizeUserId(userId);
  const cleanProfileId = includeAllProfiles ? null : normalizeProfileId(profileId);

  const filterAndSort = (rows) =>
    rows
      .map(mapCollectionRow)
      .filter((col) => {
        if (!col.id) return false;
        if (!includeAllProfiles && col.profileId !== cleanProfileId) return false;
        if (!includeDeleted && col.deletedAt) return false;
        return true;
      })
      .sort((a, b) => toTimestampMs(b.updatedAt) - toTimestampMs(a.updatedAt));

  if (useSupabaseCloud(accessToken)) {
    try {
      const q = {
        user_id: `eq.${cleanUserId}`,
        order: 'updated_at.desc',
        limit: '200',
      };
      if (cleanProfileId) {
        q.profile_id = `eq.${cleanProfileId}`;
      }
      const rows = await supabaseRestRequest('user_collections', {
        method: 'GET',
        query: q,
        accessToken,
      });
      return filterAndSort(Array.isArray(rows) ? rows : []);
    } catch (err) {
      if (!isMissingTableError(err)) {
        throw err;
      }
    }
  } else if (env.hasDatabaseUrl) {
    try {
      const res = cleanProfileId
        ? await query(
            `SELECT id, profile_id, name, title_slugs, created_at, updated_at, deleted_at
             FROM movie.user_collections
             WHERE user_id = $1 AND profile_id = $2
             ORDER BY updated_at DESC
             LIMIT 200`,
            [cleanUserId, cleanProfileId]
          )
        : await query(
            `SELECT id, profile_id, name, title_slugs, created_at, updated_at, deleted_at
             FROM movie.user_collections
             WHERE user_id = $1
             ORDER BY updated_at DESC
             LIMIT 200`,
            [cleanUserId]
          );
      return filterAndSort(res.rows || []);
    } catch (err) {
      if (!isMissingTableError(err)) {
        throw err;
      }
    }
  }

  const state = await activityStore.read();
  const list = Array.isArray(state.collections?.[cleanUserId]) ? state.collections[cleanUserId] : [];
  return filterAndSort(list);
}

export async function upsertUserCollection({
  userId,
  profileId = 'default',
  collectionId,
  name,
  titleSlugs = [],
  createdAt = null,
  updatedAt = null,
  deletedAt = null,
  accessToken = null,
  emitEvent = true,
}) {
  const cleanUserId = normalizeUserId(userId);
  const cleanProfileId = normalizeProfileId(profileId);
  const cleanId = normalizeCollectionId(collectionId);
  const cleanDeletedAt = toIso(deletedAt, null);
  const cleanName = typeof name === 'string' ? name.trim() : '';
  if (!cleanDeletedAt && (cleanName.length < 1 || cleanName.length > 80)) {
    throw new HttpError(400, 'Collection name must be between 1 and 80 characters');
  }
  const safeName = cleanName.slice(0, 80);
  const cleanSlugs = normalizeCollectionTitleSlugs(titleSlugs);
  const nowIso = new Date().toISOString();
  const updatedAtIso = toIso(updatedAt, nowIso);
  const createdAtIso = toIso(createdAt, updatedAtIso);

  const persistLocal = async () =>
    activityStore.mutate((state) => {
      ensureLocalUserBucket(state, cleanUserId);
      const list = state.collections[cleanUserId];
      const idx = list.findIndex((c) => c.profileId === cleanProfileId && c.id === cleanId);
      if (idx >= 0 && toTimestampMs(list[idx].updatedAt) > toTimestampMs(updatedAtIso)) {
        return mapCollectionRow(list[idx]);
      }
      const saved = mapCollectionRow({
        id: cleanId,
        profileId: cleanProfileId,
        name: safeName || list[idx]?.name || '',
        titleSlugs: cleanSlugs,
        createdAt: idx >= 0 ? list[idx].createdAt : createdAtIso,
        updatedAt: updatedAtIso,
        deletedAt: cleanDeletedAt,
      });
      if (idx >= 0) {
        list[idx] = saved;
      } else {
        list.unshift(saved);
      }
      return saved;
    });

  let saved;
  if (useSupabaseCloud(accessToken)) {
    if (!UUID_RE.test(cleanId)) {
      saved = await persistLocal();
    } else {
      try {
        const existingRows = await supabaseRestRequest('user_collections', {
          method: 'GET',
          query: {
            user_id: `eq.${cleanUserId}`,
            profile_id: `eq.${cleanProfileId}`,
            id: `eq.${cleanId}`,
            limit: '1',
          },
          accessToken,
        });
        const existing = Array.isArray(existingRows) ? existingRows[0] : existingRows;
        if (existing && toTimestampMs(existing.updated_at) > toTimestampMs(updatedAtIso)) {
          return mapCollectionRow(existing);
        }
        const rows = await supabaseRestRequest('user_collections', {
          method: 'POST',
          query: { on_conflict: 'id' },
          body: {
            id: cleanId,
            user_id: cleanUserId,
            profile_id: cleanProfileId,
            name: safeName || existing?.name || '',
            title_slugs: cleanSlugs,
            created_at: existing?.created_at || createdAtIso,
            updated_at: updatedAtIso,
            deleted_at: cleanDeletedAt,
          },
          accessToken,
          prefer: 'resolution=merge-duplicates,return=representation',
        });
        saved = mapCollectionRow(Array.isArray(rows) ? rows[0] : rows);
      } catch (err) {
        if (!isMissingTableError(err)) {
          throw err;
        }
        saved = await persistLocal();
      }
    }
  } else if (env.hasDatabaseUrl) {
    if (!UUID_RE.test(cleanId)) {
      saved = await persistLocal();
    } else {
      try {
        const res = await query(
          `INSERT INTO movie.user_collections (
             id, user_id, profile_id, name, title_slugs, created_at, updated_at, deleted_at
           )
           VALUES ($1, $2, $3, $4, $5::jsonb, $6, $7, $8)
           ON CONFLICT (id)
           DO UPDATE SET
             profile_id = EXCLUDED.profile_id,
             name = EXCLUDED.name,
             title_slugs = EXCLUDED.title_slugs,
             updated_at = EXCLUDED.updated_at,
             deleted_at = EXCLUDED.deleted_at
           WHERE movie.user_collections.user_id = EXCLUDED.user_id
             AND movie.user_collections.updated_at <= EXCLUDED.updated_at
           RETURNING id, profile_id, name, title_slugs, created_at, updated_at, deleted_at`,
          [
            cleanId,
            cleanUserId,
            cleanProfileId,
            safeName,
            JSON.stringify(cleanSlugs),
            createdAtIso,
            updatedAtIso,
            cleanDeletedAt,
          ]
        );
        if (res.rowCount === 0) {
          const existingRes = await query(
            `SELECT id, profile_id, name, title_slugs, created_at, updated_at, deleted_at
             FROM movie.user_collections
             WHERE user_id = $1 AND id = $2
             LIMIT 1`,
            [cleanUserId, cleanId]
          );
          if (existingRes.rowCount === 0) {
            throw new HttpError(403, 'Collection id belongs to another account', 'Forbidden');
          }
          return mapCollectionRow(existingRes.rows[0]);
        }
        saved = mapCollectionRow(res.rows[0]);
      } catch (err) {
        if (!isMissingTableError(err)) {
          throw err;
        }
        saved = await persistLocal();
      }
    }
  } else {
    saved = await persistLocal();
  }

  if (emitEvent) {
    void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
      scope: 'collections',
      updatedAt: saved.updatedAt,
    });
  }
  return saved;
}

export async function deleteUserCollection({
  userId,
  profileId = 'default',
  collectionId,
  deletedAt = null,
  recordTombstone = true,
  accessToken = null,
  emitEvent = true,
}) {
  const cleanUserId = normalizeUserId(userId);
  const cleanProfileId = normalizeProfileId(profileId);
  const cleanId = normalizeCollectionId(collectionId);
  const deletedAtIso = toIso(deletedAt, new Date().toISOString());
  const tombstoneEntry = {
    entityType: 'collection',
    profileId: cleanProfileId,
    entityId: cleanId,
    deletedAt: deletedAtIso,
  };

  const deleteLocal = async () => {
    await activityStore.mutate((state) => {
      ensureLocalUserBucket(state, cleanUserId);
      state.collections[cleanUserId] = state.collections[cleanUserId].filter(
        (c) => !(c.profileId === cleanProfileId && c.id === cleanId)
      );
      if (recordTombstone) {
        upsertLocalTombstones(state, cleanUserId, [tombstoneEntry]);
      }
      return true;
    });
  };

  if (useSupabaseCloud(accessToken)) {
    if (!UUID_RE.test(cleanId)) {
      await deleteLocal();
      if (recordTombstone) {
        await recordSyncTombstones({ userId: cleanUserId, tombstones: [tombstoneEntry], accessToken });
      }
    } else {
      try {
        await supabaseRestRequest('user_collections', {
          method: 'DELETE',
          query: {
            user_id: `eq.${cleanUserId}`,
            profile_id: `eq.${cleanProfileId}`,
            id: `eq.${cleanId}`,
          },
          accessToken,
        });
        if (recordTombstone) {
          await recordSyncTombstones({ userId: cleanUserId, tombstones: [tombstoneEntry], accessToken });
        }
      } catch (err) {
        if (!isMissingTableError(err)) {
          throw err;
        }
        await deleteLocal();
        if (recordTombstone) {
          await recordSyncTombstones({ userId: cleanUserId, tombstones: [tombstoneEntry], accessToken });
        }
      }
    }
  } else if (env.hasDatabaseUrl) {
    if (!UUID_RE.test(cleanId)) {
      await deleteLocal();
      if (recordTombstone) {
        await recordSyncTombstones({ userId: cleanUserId, tombstones: [tombstoneEntry] });
      }
    } else {
      try {
        await query(
          `DELETE FROM movie.user_collections
           WHERE user_id = $1 AND profile_id = $2 AND id = $3`,
          [cleanUserId, cleanProfileId, cleanId]
        );
        if (recordTombstone) {
          await recordSyncTombstones({ userId: cleanUserId, tombstones: [tombstoneEntry] });
        }
      } catch (err) {
        if (!isMissingTableError(err)) {
          throw err;
        }
        await deleteLocal();
        if (recordTombstone) {
          await recordSyncTombstones({ userId: cleanUserId, tombstones: [tombstoneEntry] });
        }
      }
    }
  } else {
    await deleteLocal();
  }

  if (emitEvent) {
    void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
      scope: 'collections',
      updatedAt: deletedAtIso,
    });
  }
  return { deleted: true };
}

export async function listSearchHistory({
  userId,
  profileId = 'default',
  limit = 30,
  accessToken = null,
}) {
  const cleanUserId = normalizeUserId(userId);
  const cleanProfileId = normalizeProfileId(profileId);
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 30;

  if (useSupabaseCloud(accessToken)) {
    const rows = await supabaseRestRequest('user_search_history', {
      method: 'GET',
      query: {
        user_id: `eq.${cleanUserId}`,
        profile_id: `eq.${cleanProfileId}`,
        order: 'searched_at.desc',
        limit: String(safeLimit),
      },
      accessToken,
    });
    return (Array.isArray(rows) ? rows : []).map((row) => ({
      profileId: row.profile_id ?? cleanProfileId,
      query: row.query,
      searchedAt: toIso(row.searched_at, new Date(0).toISOString()),
    }));
  }

  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT profile_id, query, searched_at
       FROM movie.user_search_history
       WHERE user_id = $1 AND profile_id = $2
       ORDER BY searched_at DESC
       LIMIT $3`,
      [cleanUserId, cleanProfileId, safeLimit]
    );
    return res.rows.map((row) => ({
      profileId: row.profile_id,
      query: row.query,
      searchedAt: toIso(row.searched_at, new Date(0).toISOString()),
    }));
  }

  const state = await activityStore.read();
  const list = Array.isArray(state.searchHistory?.[cleanUserId]) ? state.searchHistory[cleanUserId] : [];
  return list
    .filter((item) => item.profileId === cleanProfileId)
    .sort((a, b) => toTimestampMs(b.searchedAt) - toTimestampMs(a.searchedAt))
    .slice(0, safeLimit);
}

export async function addSearchHistory({
  userId,
  profileId = 'default',
  queryText,
  searchedAt = null,
  accessToken = null,
}) {
  const cleanUserId = normalizeUserId(userId);
  const cleanProfileId = normalizeProfileId(profileId);
  const cleanQuery = normalizeSearchQuery(queryText);
  const searchedAtIso = toIso(searchedAt, new Date().toISOString());

  if (useSupabaseCloud(accessToken)) {
    await supabaseRestRequest('user_search_history', {
      method: 'POST',
      query: { on_conflict: 'user_id,profile_id,query' },
      body: {
        user_id: cleanUserId,
        profile_id: cleanProfileId,
        query: cleanQuery,
        searched_at: searchedAtIso,
      },
      accessToken,
      prefer: 'resolution=merge-duplicates,return=representation',
    });
    return { saved: true, query: cleanQuery, searchedAt: searchedAtIso };
  }

  if (env.hasDatabaseUrl) {
    await query(
      `INSERT INTO movie.user_search_history (user_id, profile_id, query, searched_at)
       VALUES ($1, $2, $3, $4)
       ON CONFLICT (user_id, profile_id, query)
       DO UPDATE SET searched_at = EXCLUDED.searched_at
       WHERE movie.user_search_history.searched_at <= EXCLUDED.searched_at`,
      [cleanUserId, cleanProfileId, cleanQuery, searchedAtIso]
    );
    return { saved: true, query: cleanQuery, searchedAt: searchedAtIso };
  }

  await activityStore.mutate((state) => {
    ensureLocalUserBucket(state, cleanUserId);
    const list = state.searchHistory[cleanUserId];
    const idx = list.findIndex(
      (item) => item.profileId === cleanProfileId && item.query === cleanQuery
    );
    const entry = {
      profileId: cleanProfileId,
      query: cleanQuery,
      searchedAt: searchedAtIso,
    };
    if (idx >= 0) {
      if (toTimestampMs(list[idx].searchedAt) > toTimestampMs(entry.searchedAt)) {
        return true;
      }
      list[idx] = entry;
    } else {
      list.unshift(entry);
    }
    return true;
  });

  return { saved: true, query: cleanQuery, searchedAt: searchedAtIso };
}

export async function clearSearchHistory({
  userId,
  profileId = 'default',
  queryText = null,
  deletedAt = null,
  recordTombstone = true,
  accessToken = null,
}) {
  const cleanUserId = normalizeUserId(userId);
  const cleanProfileId = normalizeProfileId(profileId);
  const cleanQuery = typeof queryText === 'string' && queryText.trim() ? queryText.trim() : null;
  const deletedAtIso = toIso(deletedAt, new Date().toISOString());
  const tombstoneEntry = {
    entityType: 'search_history',
    profileId: cleanProfileId,
    entityId: cleanQuery || '*',
    deletedAt: deletedAtIso,
  };

  if (useSupabaseCloud(accessToken)) {
    const queryParams = {
      user_id: `eq.${cleanUserId}`,
      profile_id: `eq.${cleanProfileId}`,
    };
    if (cleanQuery) {
      queryParams.query = `eq.${cleanQuery}`;
    }
    await supabaseRestRequest('user_search_history', {
      method: 'DELETE',
      query: queryParams,
      accessToken,
    });
    if (recordTombstone) {
      await recordSyncTombstones({ userId: cleanUserId, tombstones: [tombstoneEntry], accessToken });
    }
    return { cleared: true };
  }

  if (env.hasDatabaseUrl) {
    if (cleanQuery) {
      await query(
        `DELETE FROM movie.user_search_history WHERE user_id = $1 AND profile_id = $2 AND query = $3`,
        [cleanUserId, cleanProfileId, cleanQuery]
      );
    } else {
      await query(
        `DELETE FROM movie.user_search_history WHERE user_id = $1 AND profile_id = $2`,
        [cleanUserId, cleanProfileId]
      );
    }
    if (recordTombstone) {
      await recordSyncTombstones({ userId: cleanUserId, tombstones: [tombstoneEntry] });
    }
    return { cleared: true };
  }

  await activityStore.mutate((state) => {
    ensureLocalUserBucket(state, cleanUserId);
    state.searchHistory[cleanUserId] = state.searchHistory[cleanUserId].filter((item) => {
      if (item.profileId !== cleanProfileId) return true;
      if (cleanQuery) return item.query !== cleanQuery;
      return false;
    });
    if (recordTombstone) {
      upsertLocalTombstones(state, cleanUserId, [tombstoneEntry]);
    }
    return true;
  });
  return { cleared: true };
}

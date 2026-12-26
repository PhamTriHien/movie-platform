import { env } from '../../config/env.js';
import { query, withTransaction } from '../../database/db.js';
import { supabaseRestRequest } from '../../database/supabase-rest.js';
import { getWalletSummary, mergeGuestWalletToUser } from '../coins/coins.service.js';
import {
  DEFAULT_AVATAR_COLOR_HEX,
  PROFILE_ID_RE,
  TOMBSTONE_MAX_ENTRIES,
  activityStore,
  emitUserRealtimeEvent,
  isMissingTableError,
  mapCollectionRow,
  mapSettingsRow,
  mapWatchProgressRow,
  mapWatchlistRow,
  normalizeCollectionTitleSlugs,
  normalizeContinueWatchingItems,
  normalizeProfileId,
  normalizeUserId,
  normalizeWatchHistoryPausedMap,
  normalizeWatchlistItems,
  pruneTombstones,
  recordSyncTombstones,
  toIso,
  toTimestampMs,
  tombstoneKey,
  useSupabaseCloud,
} from './activity.store.js';
import {
  deleteViewerProfile,
  listViewerProfiles,
  mergeSettingsObjects,
  updateUserAppSettings,
  upsertViewerProfile,
} from './activity-profiles.js';
import { deleteWatchProgress, upsertWatchProgress } from './activity-progress.js';
import {
  addSearchHistory,
  addToWatchlist,
  clearSearchHistory,
  deleteUserCollection,
  listUserCollections,
  removeFromWatchlist,
  upsertUserCollection,
} from './activity-watchlist.js';

async function fetchAllUserCloudData(userId, accessToken) {
  if (useSupabaseCloud(accessToken)) {
    const [profiles, settingsRows, progressRows, watchlistRows, historyRows, tombstoneRows, collections] =
      await Promise.all([
        listViewerProfiles({ userId, accessToken }),
        supabaseRestRequest('user_app_settings', {
          method: 'GET',
          query: { user_id: `eq.${userId}`, limit: '1' },
          accessToken,
        }),
        supabaseRestRequest('live_watch_progress', {
          method: 'GET',
          query: { user_id: `eq.${userId}`, order: 'updated_at.desc', limit: '500' },
          accessToken,
        }),
        supabaseRestRequest('live_watchlist', {
          method: 'GET',
          query: { user_id: `eq.${userId}`, order: 'saved_at.desc', limit: '500' },
          accessToken,
        }),
        supabaseRestRequest('user_search_history', {
          method: 'GET',
          query: { user_id: `eq.${userId}`, order: 'searched_at.desc', limit: '500' },
          accessToken,
        }),
        supabaseRestRequest('sync_tombstones', {
          method: 'GET',
          query: {
            user_id: `eq.${userId}`,
            order: 'deleted_at.desc',
            limit: String(TOMBSTONE_MAX_ENTRIES),
          },
          accessToken,
        }).catch((err) => {
          if (err?.statusCode === 404) return [];
          throw err;
        }),
        listUserCollections({ userId, includeAllProfiles: true, includeDeleted: true, accessToken }),
      ]);

    return {
      profiles,
      appSettings: mapSettingsRow(Array.isArray(settingsRows) ? settingsRows[0] : settingsRows),
      watchProgress: (Array.isArray(progressRows) ? progressRows : []).map(mapWatchProgressRow),
      watchlist: (Array.isArray(watchlistRows) ? watchlistRows : []).map(mapWatchlistRow),
      searchHistory: (Array.isArray(historyRows) ? historyRows : []).map((r) => ({
        profileId: normalizeProfileId(r.profile_id),
        query: r.query,
        searchedAt: toIso(r.searched_at, new Date(0).toISOString()),
      })),
      collections,
      tombstones: pruneTombstones(Array.isArray(tombstoneRows) ? tombstoneRows : []),
    };
  }

  if (env.hasDatabaseUrl) {
    const [profiles, settingsRes, progressRes, watchlistRes, historyRes, tombstonesRes, collections] =
      await Promise.all([
        listViewerProfiles({ userId }),
        query(
          `SELECT settings_json, active_profile_id, kids_pin_hash, updated_at
           FROM movie.user_app_settings WHERE user_id = $1 LIMIT 1`,
          [userId]
        ),
        query(
          `SELECT episode_id, title_id, title_slug, episode_slug, title_name, episode_title,
                  poster_url, position_seconds, duration_seconds, completed, updated_at, profile_id
           FROM movie.live_watch_progress WHERE user_id = $1 ORDER BY updated_at DESC LIMIT 500`,
          [userId]
        ),
        query(
          `SELECT title_id, title_slug, title_json, saved_at, profile_id
           FROM movie.live_watchlist WHERE user_id = $1 ORDER BY saved_at DESC LIMIT 500`,
          [userId]
        ),
        query(
          `SELECT profile_id, query, searched_at
           FROM movie.user_search_history WHERE user_id = $1 ORDER BY searched_at DESC LIMIT 500`,
          [userId]
        ),
        query(
          `SELECT entity_type, profile_id, entity_id, deleted_at
           FROM movie.sync_tombstones
           WHERE user_id = $1 AND deleted_at >= now() - interval '30 days'
           ORDER BY deleted_at DESC
           LIMIT $2`,
          [userId, TOMBSTONE_MAX_ENTRIES]
        ),
        listUserCollections({ userId, includeAllProfiles: true, includeDeleted: true }),
      ]);

    return {
      profiles,
      appSettings: mapSettingsRow(settingsRes.rows[0]),
      watchProgress: progressRes.rows.map(mapWatchProgressRow),
      watchlist: watchlistRes.rows.map(mapWatchlistRow),
      searchHistory: historyRes.rows.map((r) => ({
        profileId: normalizeProfileId(r.profile_id),
        query: r.query,
        searchedAt: toIso(r.searched_at, new Date(0).toISOString()),
      })),
      collections,
      tombstones: pruneTombstones(tombstonesRes.rows),
    };
  }

  const profiles = await listViewerProfiles({ userId });
  const state = await activityStore.read();
  return {
    profiles,
    appSettings: mapSettingsRow(state.settings?.[userId]),
    watchProgress: (Array.isArray(state.watchProgress?.[userId]) ? state.watchProgress[userId] : []).map(
      mapWatchProgressRow
    ),
    watchlist: (Array.isArray(state.watchlist?.[userId]) ? state.watchlist[userId] : []).map(
      mapWatchlistRow
    ),
    searchHistory: (Array.isArray(state.searchHistory?.[userId]) ? state.searchHistory[userId] : []).map((r) => ({
      profileId: normalizeProfileId(r.profileId),
      query: r.query,
      searchedAt: toIso(r.searchedAt, new Date(0).toISOString()),
    })),
    collections: (Array.isArray(state.collections?.[userId]) ? state.collections[userId] : []).map(
      mapCollectionRow
    ),
    tombstones: pruneTombstones(Array.isArray(state.tombstones?.[userId]) ? state.tombstones[userId] : []),
  };
}

function flattenProfileScopedItems(rawInput, itemMapper) {
  if (Array.isArray(rawInput)) {
    return rawInput
      .map((entry) => (entry && typeof entry === 'object' ? itemMapper(entry, entry.profileId) : null))
      .filter(Boolean);
  }
  if (rawInput && typeof rawInput === 'object') {
    const items = [];
    for (const [profileKey, list] of Object.entries(rawInput)) {
      if (!Array.isArray(list)) continue;
      for (const entry of list) {
        const mapped = itemMapper(entry, profileKey);
        if (mapped) items.push(mapped);
      }
    }
    return items;
  }
  return [];
}

export async function syncUserBootstrap({
  userId,
  deviceFingerprint = null,
  activeProfileId = null,
  profiles = [],
  settings = null,
  settingsUpdatedAt = null,
  kidsPinHash = undefined,
  watchHistoryPausedByProfile = undefined,
  watchProgress = [],
  watchlist = [],
  collections = [],
  searchHistory = [],
  tombstones = [],
  accessToken = null,
}) {
  const cleanUserId = normalizeUserId(userId);
  const cloud = await fetchAllUserCloudData(cleanUserId, accessToken);

  const localCollectionItems = flattenProfileScopedItems(collections, (entry, profileHint) => {
    if (!entry || typeof entry !== 'object') return null;
    const rawId =
      typeof (entry.id ?? entry.collectionId ?? entry.collection_id) === 'string'
        ? String(entry.id ?? entry.collectionId ?? entry.collection_id).trim()
        : '';
    if (!rawId || rawId.length > 100) return null;
    let pid = 'default';
    try {
      pid = normalizeProfileId(entry.profileId ?? entry.profile_id ?? profileHint);
    } catch {
      return null;
    }
    const deletedAt = toIso(entry.deletedAt ?? entry.deleted_at, null);
    const name = typeof entry.name === 'string' ? entry.name.trim().slice(0, 80) : '';
    if (!deletedAt && !name) return null;
    const updatedAt = toIso(entry.updatedAt ?? entry.updated_at ?? deletedAt, new Date(0).toISOString());
    const createdAt = toIso(entry.createdAt ?? entry.created_at, updatedAt);
    return {
      id: rawId,
      profileId: pid,
      name,
      titleSlugs: normalizeCollectionTitleSlugs(
        entry.titleSlugs ?? entry.title_slugs ?? entry.title_slugs_json
      ),
      createdAt,
      updatedAt,
      deletedAt,
    };
  });

  const softDeletedCollectionTombstones = localCollectionItems
    .filter((col) => Boolean(col.deletedAt))
    .map((col) => ({
      entityType: 'collection',
      profileId: col.profileId,
      entityId: col.id,
      deletedAt: col.deletedAt,
    }));

  const cloudTombstonesMap = new Map(
    (cloud.tombstones || []).map((t) => [tombstoneKey(t), t])
  );
  const localTombstones = pruneTombstones([
    ...(Array.isArray(tombstones) ? tombstones : []),
    ...softDeletedCollectionTombstones,
  ]);
  const newerLocalTombstones = localTombstones.filter((localT) => {
    const existingCloudT = cloudTombstonesMap.get(tombstoneKey(localT));
    return !existingCloudT || toTimestampMs(localT.deletedAt) > toTimestampMs(existingCloudT.deletedAt);
  });

  if (newerLocalTombstones.length > 0) {
    await recordSyncTombstones({
      userId: cleanUserId,
      tombstones: newerLocalTombstones,
      accessToken,
    });
  }

  const mergedTombstonesMap = new Map(cloudTombstonesMap);
  for (const localT of localTombstones) {
    const key = tombstoneKey(localT);
    const prev = mergedTombstonesMap.get(key);
    if (!prev || toTimestampMs(localT.deletedAt) > toTimestampMs(prev.deletedAt)) {
      mergedTombstonesMap.set(key, localT);
    }
  }

  function getDeletionTs(entityType, profileId, entityId) {
    const exact = mergedTombstonesMap.get(`${entityType}::${profileId}::${entityId}`);
    const wildcard = mergedTombstonesMap.get(`${entityType}::${profileId}::*`);
    const profileDel =
      entityType !== 'viewer_profile' && profileId !== 'default'
        ? mergedTombstonesMap.get(`viewer_profile::${profileId}::${profileId}`)
        : null;
    return Math.max(
      toTimestampMs(exact?.deletedAt),
      toTimestampMs(wildcard?.deletedAt),
      toTimestampMs(profileDel?.deletedAt)
    );
  }

  const survivingCloudProfiles = [];
  for (const cp of cloud.profiles) {
    const delTs =
      cp.profileId !== 'default' ? getDeletionTs('viewer_profile', cp.profileId, cp.profileId) : 0;
    if (delTs > toTimestampMs(cp.updatedAt)) {
      await deleteViewerProfile({
        userId: cleanUserId,
        profileId: cp.profileId,
        recordTombstone: false,
        accessToken,
        emitEvent: false,
      }).catch(() => {});
      continue;
    }
    survivingCloudProfiles.push(cp);
  }
  cloud.profiles = survivingCloudProfiles;

  const survivingCloudProgress = [];
  for (const wp of cloud.watchProgress) {
    const delTs = getDeletionTs('watch_progress', wp.profileId, wp.episodeId);
    if (delTs > toTimestampMs(wp.updatedAt)) {
      await deleteWatchProgress({
        userId: cleanUserId,
        profileId: wp.profileId,
        episodeId: wp.episodeId,
        recordTombstone: false,
        accessToken,
        emitEvent: false,
      }).catch(() => {});
      continue;
    }
    survivingCloudProgress.push(wp);
  }
  cloud.watchProgress = survivingCloudProgress;

  const survivingCloudWatchlist = [];
  for (const wl of cloud.watchlist) {
    const delTs = Math.max(
      getDeletionTs('watchlist', wl.profileId, wl.id),
      wl.slug ? getDeletionTs('watchlist', wl.profileId, wl.slug) : 0
    );
    if (delTs > toTimestampMs(wl.savedAt)) {
      await removeFromWatchlist({
        userId: cleanUserId,
        profileId: wl.profileId,
        titleId: wl.id,
        recordTombstone: false,
        accessToken,
        emitEvent: false,
      }).catch(() => {});
      continue;
    }
    survivingCloudWatchlist.push(wl);
  }
  cloud.watchlist = survivingCloudWatchlist;

  const survivingCloudCollections = [];
  for (const col of cloud.collections || []) {
    const delTs = Math.max(
      getDeletionTs('collection', col.profileId, col.id),
      toTimestampMs(col.deletedAt)
    );
    if (delTs > toTimestampMs(col.updatedAt) || Boolean(col.deletedAt)) {
      await deleteUserCollection({
        userId: cleanUserId,
        profileId: col.profileId,
        collectionId: col.id,
        recordTombstone: false,
        accessToken,
        emitEvent: false,
      }).catch(() => {});
      continue;
    }
    survivingCloudCollections.push(col);
  }
  cloud.collections = survivingCloudCollections;

  const survivingCloudHistory = [];
  for (const hist of cloud.searchHistory) {
    const delTs = getDeletionTs('search_history', hist.profileId, hist.query);
    if (delTs > toTimestampMs(hist.searchedAt)) {
      await clearSearchHistory({
        userId: cleanUserId,
        profileId: hist.profileId,
        queryText: hist.query,
        recordTombstone: false,
        accessToken,
      }).catch(() => {});
      continue;
    }
    survivingCloudHistory.push(hist);
  }
  cloud.searchHistory = survivingCloudHistory;

  const cloudProfilesById = new Map(cloud.profiles.map((p) => [p.profileId, p]));
  const localProfiles = Array.isArray(profiles) ? profiles : [];
  for (const rawProfile of localProfiles) {
    if (!rawProfile || typeof rawProfile !== 'object') continue;
    const rawId = rawProfile.profileId ?? rawProfile.id;
    if (!rawId || !PROFILE_ID_RE.test(String(rawId).trim())) continue;
    const pid = String(rawId).trim();
    const cleanName = typeof rawProfile.name === 'string' ? rawProfile.name.trim() : '';
    if (!cleanName || cleanName.length > 32) continue;
    const existing = cloudProfilesById.get(pid);
    const localTs = toTimestampMs(rawProfile.updatedAt ?? rawProfile.updated_at);
    const cloudTs = toTimestampMs(existing?.updatedAt);
    if (pid !== 'default' && getDeletionTs('viewer_profile', pid, pid) > localTs) {
      continue;
    }
    if (!existing || localTs > cloudTs) {
      const hasPinField = 'pinHash' in rawProfile || 'pin_hash' in rawProfile;
      const incomingPin = hasPinField ? (rawProfile.pinHash ?? rawProfile.pin_hash ?? null) : undefined;
      const incomingMaturity = rawProfile.maxMaturity ?? rawProfile.max_maturity;
      await upsertViewerProfile({
        userId: cleanUserId,
        profileId: pid,
        name: cleanName,
        avatarColorHex:
          rawProfile.avatarColorHex ?? rawProfile.avatar_color_hex ?? DEFAULT_AVATAR_COLOR_HEX,
        isKids: rawProfile.isKids ?? rawProfile.is_kids ?? false,
        pinHash: incomingPin,
        maxMaturity: incomingMaturity,
        updatedAt: rawProfile.updatedAt ?? rawProfile.updated_at ?? new Date().toISOString(),
        accessToken,
        emitEvent: false,
      });
    }
  }

  const localSettingsObj =
    settings && typeof settings === 'object' && !Array.isArray(settings) ? settings : {};
  const cloudSettingsTs = toTimestampMs(cloud.appSettings.updatedAt);
  const localSettingsTs = toTimestampMs(settingsUpdatedAt);
  const localSettingsNewer = localSettingsTs > cloudSettingsTs || !cloud.appSettings.updatedAt;

  const mergedSettingsObj = localSettingsNewer
    ? mergeSettingsObjects(cloud.appSettings.settings, localSettingsObj)
    : mergeSettingsObjects(localSettingsObj, cloud.appSettings.settings);

  let mergedKidsPinHash = cloud.appSettings.kidsPinHash;
  if (kidsPinHash !== undefined) {
    if (typeof kidsPinHash === 'string' && kidsPinHash.trim()) {
      if (!mergedKidsPinHash || localSettingsNewer) {
        mergedKidsPinHash = kidsPinHash.trim();
      }
    } else if (kidsPinHash === null && localSettingsTs > cloudSettingsTs) {
      mergedKidsPinHash = null;
    }
  }

  const finalProfiles = await listViewerProfiles({ userId: cleanUserId, accessToken });
  const validProfileIds = new Set(finalProfiles.map((p) => p.profileId));

  const cloudPausedMap = normalizeWatchHistoryPausedMap(
    cloud.appSettings.settings?.watchHistoryPausedByProfile
  );
  const localPausedMap = normalizeWatchHistoryPausedMap(
    watchHistoryPausedByProfile ?? localSettingsObj.watchHistoryPausedByProfile
  );
  const rawMergedPaused = localSettingsNewer
    ? { ...cloudPausedMap, ...localPausedMap }
    : { ...localPausedMap, ...cloudPausedMap };
  const mergedWatchHistoryPausedByProfile = {};
  for (const [pid, paused] of Object.entries(rawMergedPaused)) {
    if (validProfileIds.has(pid)) {
      mergedWatchHistoryPausedByProfile[pid] = Boolean(paused);
    }
  }
  if (
    Object.keys(mergedWatchHistoryPausedByProfile).length > 0 ||
    'watchHistoryPausedByProfile' in mergedSettingsObj
  ) {
    mergedSettingsObj.watchHistoryPausedByProfile = mergedWatchHistoryPausedByProfile;
  }

  const candidateLocalActive =
    typeof activeProfileId === 'string' && validProfileIds.has(activeProfileId.trim())
      ? activeProfileId.trim()
      : null;
  const candidateCloudActive = validProfileIds.has(cloud.appSettings.activeProfileId)
    ? cloud.appSettings.activeProfileId
    : 'default';
  const mergedActiveProfileId =
    candidateLocalActive && localSettingsNewer
      ? candidateLocalActive
      : candidateCloudActive;

  const savedSettings = await updateUserAppSettings({
    userId: cleanUserId,
    settings: mergedSettingsObj,
    activeProfileId: mergedActiveProfileId,
    kidsPinHash: mergedKidsPinHash,
    updatedAt:
      localSettingsTs > cloudSettingsTs
        ? toIso(settingsUpdatedAt, new Date().toISOString())
        : cloud.appSettings.updatedAt || new Date().toISOString(),
    accessToken,
    emitEvent: false,
  });

  const cloudProgressMap = new Map(
    cloud.watchProgress.map((item) => [`${item.profileId}::${item.episodeId}`, item])
  );
  const localProgressItems = flattenProfileScopedItems(watchProgress, (entry, profileHint) => {
    if (!entry || typeof entry !== 'object') return null;
    const epId =
      typeof (entry.episodeId ?? entry.episode_id) === 'string'
        ? String(entry.episodeId ?? entry.episode_id).trim()
        : '';
    if (!epId) return null;
    const pid = normalizeProfileId(entry.profileId ?? entry.profile_id ?? profileHint);
    const pos = Number(entry.positionSeconds ?? entry.position_seconds ?? 0);
    const dur = Number(entry.durationSeconds ?? entry.duration_seconds ?? 0);
    if (!Number.isInteger(pos) || pos < 0 || !Number.isInteger(dur) || dur < 0) return null;
    return {
      profileId: pid,
      episodeId: epId,
      titleId: entry.titleId ?? entry.title_id ?? null,
      titleSlug: entry.titleSlug ?? entry.title_slug ?? null,
      episodeSlug: entry.episodeSlug ?? entry.episode_slug ?? '',
      title: entry.title ?? entry.title_name ?? '',
      episodeTitle: entry.episodeTitle ?? entry.episode_title ?? '',
      posterUrl: entry.posterUrl ?? entry.poster_url ?? null,
      backdropUrl: entry.backdropUrl ?? entry.backdrop_url ?? null,
      posterAspect: entry.posterAspect ?? entry.poster_aspect ?? null,
      positionSeconds: pos,
      durationSeconds: dur,
      completed: typeof entry.completed === 'boolean' ? entry.completed : null,
      updatedAt: entry.updatedAt ?? entry.updated_at ?? null,
    };
  });

  for (const item of localProgressItems) {
    const localTs = toTimestampMs(item.updatedAt);
    if (getDeletionTs('watch_progress', item.profileId, item.episodeId) > localTs) {
      continue;
    }
    const key = `${item.profileId}::${item.episodeId}`;
    const existing = cloudProgressMap.get(key);
    const cloudTs = toTimestampMs(existing?.updatedAt);
    if (
      !existing ||
      localTs > cloudTs ||
      (localTs === cloudTs && item.positionSeconds > existing.positionSeconds)
    ) {
      await upsertWatchProgress({
        userId: cleanUserId,
        ...item,
        accessToken,
        emitEvent: false,
      });
    }
  }

  const cloudWatchlistMap = new Map(
    cloud.watchlist.map((item) => [`${item.profileId}::${item.id}`, item])
  );
  const localWatchlistItems = flattenProfileScopedItems(watchlist, (entry, profileHint) => {
    if (!entry || typeof entry !== 'object') return null;
    const rawTitleObj =
      entry.title && typeof entry.title === 'object' && !Array.isArray(entry.title)
        ? entry.title
        : entry;
    const tid =
      typeof (entry.titleId ?? entry.title_id ?? rawTitleObj.id ?? rawTitleObj.slug) === 'string'
        ? String(entry.titleId ?? entry.title_id ?? rawTitleObj.id ?? rawTitleObj.slug).trim()
        : '';
    if (!tid) return null;
    const pid = normalizeProfileId(entry.profileId ?? entry.profile_id ?? profileHint);
    const resolvedType =
      typeof rawTitleObj.type === 'string' && rawTitleObj.type.trim()
        ? rawTitleObj.type.trim()
        : typeof entry.type === 'string' && entry.type.trim()
          ? entry.type.trim()
          : 'movie';
    return {
      profileId: pid,
      titleId: tid,
      titleSlug: entry.titleSlug ?? entry.title_slug ?? rawTitleObj.slug ?? tid,
      title: rawTitleObj.type ? rawTitleObj : { ...rawTitleObj, type: resolvedType },
      type: resolvedType,
      posterUrl: rawTitleObj.posterUrl ?? entry.posterUrl ?? entry.poster_url ?? null,
      savedAt: entry.savedAt ?? entry.saved_at ?? null,
    };
  });

  for (const item of localWatchlistItems) {
    const localTs = toTimestampMs(item.savedAt);
    const delTs = Math.max(
      getDeletionTs('watchlist', item.profileId, item.titleId),
      item.titleSlug ? getDeletionTs('watchlist', item.profileId, item.titleSlug) : 0
    );
    if (delTs > localTs) {
      continue;
    }
    const key = `${item.profileId}::${item.titleId}`;
    const existing = cloudWatchlistMap.get(key);
    const cloudTs = toTimestampMs(existing?.savedAt);
    if (!existing || localTs > cloudTs) {
      await addToWatchlist({
        userId: cleanUserId,
        ...item,
        accessToken,
        emitEvent: false,
      });
    }
  }

  const cloudCollectionsMap = new Map(
    (cloud.collections || []).map((col) => [`${col.profileId}::${col.id}`, col])
  );
  for (const col of localCollectionItems) {
    if (col.deletedAt) continue;
    const localTs = toTimestampMs(col.updatedAt);
    if (getDeletionTs('collection', col.profileId, col.id) > localTs) {
      continue;
    }
    const key = `${col.profileId}::${col.id}`;
    const existing = cloudCollectionsMap.get(key);
    const cloudTs = toTimestampMs(existing?.updatedAt);
    if (!existing || localTs > cloudTs) {
      await upsertUserCollection({
        userId: cleanUserId,
        profileId: col.profileId,
        collectionId: col.id,
        name: col.name,
        titleSlugs: col.titleSlugs,
        createdAt: col.createdAt,
        updatedAt: col.updatedAt,
        deletedAt: null,
        accessToken,
        emitEvent: false,
      });
    }
  }

  const cloudHistoryMap = new Map(
    cloud.searchHistory.map((item) => [`${item.profileId}::${item.query}`, item])
  );
  const localHistoryItems = flattenProfileScopedItems(searchHistory, (entry, profileHint) => {
    if (typeof entry === 'string') {
      const q = entry.trim();
      if (!q || q.length > 200) return null;
      return {
        profileId: normalizeProfileId(profileHint),
        queryText: q,
        searchedAt: new Date().toISOString(),
      };
    }
    if (!entry || typeof entry !== 'object') return null;
    const q = typeof entry.query === 'string' ? entry.query.trim() : '';
    if (!q || q.length > 200) return null;
    return {
      profileId: normalizeProfileId(entry.profileId ?? entry.profile_id ?? profileHint),
      queryText: q,
      searchedAt: entry.searchedAt ?? entry.searched_at ?? null,
    };
  });

  for (const item of localHistoryItems) {
    const localTs = toTimestampMs(item.searchedAt);
    if (getDeletionTs('search_history', item.profileId, item.queryText) > localTs) {
      continue;
    }
    const key = `${item.profileId}::${item.queryText}`;
    const existing = cloudHistoryMap.get(key);
    const cloudTs = toTimestampMs(existing?.searchedAt);
    if (!existing || localTs > cloudTs) {
      await addSearchHistory({
        userId: cleanUserId,
        ...item,
        accessToken,
      });
    }
  }

  const hasValidDeviceFp =
    typeof deviceFingerprint === 'string' && deviceFingerprint.trim().length >= 4;
  const walletMergeResult = hasValidDeviceFp
    ? await mergeGuestWalletToUser({
        userId: cleanUserId,
        deviceFingerprint: deviceFingerprint.trim(),
        accessToken,
      })
    : {
        mergedCoins: 0,
        mergedUnlocks: 0,
        wallet: await getWalletSummary({ userId: cleanUserId, accessToken }),
      };

  const refreshed = await fetchAllUserCloudData(cleanUserId, accessToken);
  const [normalizedProgress, normalizedWatchlist] = await Promise.all([
    normalizeContinueWatchingItems(refreshed.watchProgress),
    normalizeWatchlistItems(refreshed.watchlist),
  ]);
  const searchHistoryByProfile = {};
  for (const p of refreshed.profiles) {
    searchHistoryByProfile[p.profileId] = [];
  }
  for (const entry of refreshed.searchHistory) {
    if (!searchHistoryByProfile[entry.profileId]) {
      searchHistoryByProfile[entry.profileId] = [];
    }
    searchHistoryByProfile[entry.profileId].push({
      query: entry.query,
      searchedAt: entry.searchedAt,
    });
  }
  for (const list of Object.values(searchHistoryByProfile)) {
    list.sort((a, b) => toTimestampMs(b.searchedAt) - toTimestampMs(a.searchedAt));
  }

  const activeCollections = (refreshed.collections || []).filter((c) => !c.deletedAt);
  const syncedAt = new Date().toISOString();

  void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
    scope: 'bootstrap',
    updatedAt: syncedAt,
  });

  return {
    syncedAt,
    activeProfileId: savedSettings.activeProfileId,
    profiles: refreshed.profiles,
    settings: savedSettings.settings,
    hasKidsPin: savedSettings.hasKidsPin,
    kidsPinHash: savedSettings.kidsPinHash,
    watchHistoryPausedByProfile: mergedWatchHistoryPausedByProfile,
    watchProgress: normalizedProgress,
    watchlist: normalizedWatchlist,
    collections: activeCollections,
    searchHistoryByProfile,
    tombstones: refreshed.tombstones,
    wallet: walletMergeResult.wallet,
    mergedCoins: walletMergeResult.mergedCoins,
    mergedUnlocks: walletMergeResult.mergedUnlocks,
  };
}

export async function purgeUserActivityData({ userId, accessToken = null }) {
  const cleanUserId = normalizeUserId(userId);

  if (useSupabaseCloud(accessToken)) {
    await Promise.all([
      supabaseRestRequest('viewer_profiles', {
        method: 'DELETE',
        query: { user_id: `eq.${cleanUserId}` },
        accessToken,
      }),
      supabaseRestRequest('user_app_settings', {
        method: 'DELETE',
        query: { user_id: `eq.${cleanUserId}` },
        accessToken,
      }),
      supabaseRestRequest('user_search_history', {
        method: 'DELETE',
        query: { user_id: `eq.${cleanUserId}` },
        accessToken,
      }),
      supabaseRestRequest('live_watch_progress', {
        method: 'DELETE',
        query: { user_id: `eq.${cleanUserId}` },
        accessToken,
      }),
      supabaseRestRequest('live_watchlist', {
        method: 'DELETE',
        query: { user_id: `eq.${cleanUserId}` },
        accessToken,
      }),
      supabaseRestRequest('user_collections', {
        method: 'DELETE',
        query: { user_id: `eq.${cleanUserId}` },
        accessToken,
      }).catch((err) => {
        if (!isMissingTableError(err)) throw err;
      }),
      supabaseRestRequest('sync_tombstones', {
        method: 'DELETE',
        query: { user_id: `eq.${cleanUserId}` },
        accessToken,
      }).catch((err) => {
        if (err?.statusCode !== 404) throw err;
      }),
    ]);
    await activityStore.mutate((state) => {
      if (state.collections && typeof state.collections === 'object') delete state.collections[cleanUserId];
      return true;
    });
    return;
  }

  if (env.hasDatabaseUrl) {
    await withTransaction(async (client) => {
      await client.query(`DELETE FROM movie.viewer_profiles WHERE user_id = $1`, [cleanUserId]);
      await client.query(`DELETE FROM movie.user_app_settings WHERE user_id = $1`, [cleanUserId]);
      await client.query(`DELETE FROM movie.user_search_history WHERE user_id = $1`, [cleanUserId]);
      await client.query(`DELETE FROM movie.live_watch_progress WHERE user_id = $1`, [cleanUserId]);
      await client.query(`DELETE FROM movie.live_watchlist WHERE user_id = $1`, [cleanUserId]);
      await client
        .query(`SAVEPOINT sp_purge_collections`)
        .then(() => client.query(`DELETE FROM movie.user_collections WHERE user_id = $1`, [cleanUserId]))
        .then(() => client.query(`RELEASE SAVEPOINT sp_purge_collections`))
        .catch(async (err) => {
          await client.query(`ROLLBACK TO SAVEPOINT sp_purge_collections`).catch(() => {});
          if (!isMissingTableError(err)) throw err;
        });
      await client.query(`DELETE FROM movie.sync_tombstones WHERE user_id = $1`, [cleanUserId]);
      await client.query(`DELETE FROM movie.watch_progress WHERE user_id = $1`, [cleanUserId]);
      await client.query(`DELETE FROM movie.watchlist WHERE user_id = $1`, [cleanUserId]);
    });
    await activityStore.mutate((state) => {
      if (state.collections && typeof state.collections === 'object') delete state.collections[cleanUserId];
      return true;
    });
    return;
  }

  await activityStore.mutate((state) => {
    if (state.profiles && typeof state.profiles === 'object') delete state.profiles[cleanUserId];
    if (state.settings && typeof state.settings === 'object') delete state.settings[cleanUserId];
    if (state.searchHistory && typeof state.searchHistory === 'object') delete state.searchHistory[cleanUserId];
    if (state.watchProgress && typeof state.watchProgress === 'object') delete state.watchProgress[cleanUserId];
    if (state.watchlist && typeof state.watchlist === 'object') delete state.watchlist[cleanUserId];
    if (state.collections && typeof state.collections === 'object') delete state.collections[cleanUserId];
    if (state.tombstones && typeof state.tombstones === 'object') delete state.tombstones[cleanUserId];
    return true;
  });
}

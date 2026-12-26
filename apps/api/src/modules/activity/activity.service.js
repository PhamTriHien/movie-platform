import path from 'node:path';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { env } from '../../config/env.js';
import { query, withTransaction } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest, supabaseRpc } from '../../database/supabase-rest.js';
import {
  localizeCatalogTitles,
  needsVietnameseTitleTranslation,
} from '../../integrations/metadata/title-translation.service.js';
import { getCachedTitleMeta } from '../../integrations/video-provider/multi-source.aggregator.js';
import {
  derivePosterAspect,
  formatReadableSlugFallback,
  normalizeProgressEpisodeTitle,
  normalizeTitleSummary,
} from '../../integrations/video-provider/source-normalizer.js';
import { mapTitleSummaryRow } from '../catalog/catalog.service.js';
import { getWalletSummary, mergeGuestWalletToUser } from '../coins/coins.service.js';

export const WATCH_COMPLETION_RATIO = 0.95;

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const PROFILE_ID_RE = /^[a-zA-Z0-9_-]{1,40}$/;
const DEFAULT_AVATAR_COLOR_HEX = 4293571336;
const TOMBSTONE_MAX_AGE_MS = 30 * 24 * 60 * 60 * 1000;
const TOMBSTONE_MAX_ENTRIES = 1000;
const VALID_MATURITY_LEVELS = new Set(['kids', 'teen', 'adult']);
const MAX_COLLECTION_SLUGS = 500;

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

function isMissingTableError(err) {
  if (!err) return false;
  if (err.code === '42P01' || err.statusCode === 404) return true;
  return /PGRST205|relation .* does not exist|Could not find the table/i.test(String(err.message || ''));
}

const activityStore = createJsonStore(
  () => path.join(env.dataDir, 'activity-local.json'),
  () => ({
    profiles: {},
    settings: {},
    searchHistory: {},
    watchProgress: {},
    watchlist: {},
    collections: {},
    tombstones: {},
  })
);

function toIso(value, fallback = null) {
  if (!value) return fallback;
  if (value instanceof Date) return value.toISOString();
  const parsed = Date.parse(String(value));
  return Number.isFinite(parsed) ? new Date(parsed).toISOString() : fallback;
}

function toTimestampMs(value) {
  if (!value) return 0;
  const ms = value instanceof Date ? value.getTime() : Date.parse(String(value));
  return Number.isFinite(ms) ? ms : 0;
}

function normalizeUserId(userId) {
  const clean = typeof userId === 'string' ? userId.trim() : '';
  if (!clean) {
    throw new HttpError(401, 'Authentication required', 'Unauthorized');
  }
  return clean;
}

function normalizeProfileId(profileId) {
  if (profileId === undefined || profileId === null || String(profileId).trim() === '') {
    return 'default';
  }
  const clean = String(profileId).trim();
  if (!PROFILE_ID_RE.test(clean)) {
    throw new HttpError(400, 'Invalid profileId');
  }
  return clean;
}

function normalizeStringId(raw, fieldName) {
  const clean = typeof raw === 'string' ? raw.trim() : '';
  if (!clean || clean.length > 200) {
    throw new HttpError(400, `Valid ${fieldName} is required`);
  }
  return clean;
}

function normalizeSearchQuery(raw) {
  const clean = typeof raw === 'string' ? raw.trim() : '';
  if (!clean || clean.length > 200) {
    throw new HttpError(400, 'query must be between 1 and 200 characters');
  }
  return clean;
}

function useSupabaseCloud(accessToken) {
  return Boolean(isSupabaseRestEnabled() && accessToken);
}

function mapWatchProgressRow(row) {
  const rawBackdrop = row.backdrop_url ?? row.backdropUrl;
  const rawAspect = row.poster_aspect ?? row.posterAspect;
  const backdropUrl =
    typeof rawBackdrop === 'string' && rawBackdrop.trim() ? rawBackdrop.trim() : null;
  const posterAspect =
    typeof rawAspect === 'string' && rawAspect.trim() ? rawAspect.trim() : null;
  return {
    episodeId: row.episode_id ?? row.episodeId,
    titleId: row.title_id ?? row.titleId,
    titleSlug: row.title_slug ?? row.titleSlug ?? '',
    episodeSlug: row.episode_slug ?? row.episodeSlug ?? '',
    title: row.title_name ?? row.title ?? '',
    episodeTitle: row.episode_title ?? row.episodeTitle ?? '',
    posterUrl: row.poster_url ?? row.posterUrl ?? null,
    ...(backdropUrl ? { backdropUrl } : {}),
    ...(posterAspect ? { posterAspect } : {}),
    positionSeconds: Number(row.position_seconds ?? row.positionSeconds ?? 0),
    durationSeconds: Number(row.duration_seconds ?? row.durationSeconds ?? 0),
    completed: Boolean(row.completed),
    updatedAt: toIso(row.updated_at ?? row.updatedAt, new Date(0).toISOString()),
    profileId: row.profile_id ?? row.profileId ?? 'default',
  };
}

async function normalizeContinueWatchingItems(items) {
  if (!Array.isArray(items) || items.length === 0) {
    return [];
  }

  const enriched = items.map((item) => {
    const slug = typeof item.titleSlug === 'string' ? item.titleSlug.trim() : '';
    const cachedMeta = slug ? getCachedTitleMeta(slug) : null;
    const rawTitle = typeof item.title === 'string' ? item.title.trim() : '';
    const resolvedTitle =
      rawTitle ||
      (typeof cachedMeta?.title === 'string' ? cachedMeta.title.trim() : '') ||
      formatReadableSlugFallback(slug);
    const resolvedPosterUrl = item.posterUrl || cachedMeta?.posterUrl || null;
    const resolvedBackdropUrl = item.backdropUrl || cachedMeta?.backdropUrl || null;
    const resolvedPosterAspect =
      item.posterAspect || derivePosterAspect({ slug, source: cachedMeta?.source, posterUrl: resolvedPosterUrl });

    return {
      ...item,
      slug: slug || item.titleSlug,
      source: cachedMeta?.source ?? item.source,
      title: resolvedTitle,
      episodeTitle: normalizeProgressEpisodeTitle(
        item.episodeTitle,
        item.episodeSlug,
        resolvedTitle
      ),
      posterUrl: resolvedPosterUrl,
      ...(resolvedBackdropUrl ? { backdropUrl: resolvedBackdropUrl } : {}),
      ...(resolvedPosterAspect ? { posterAspect: resolvedPosterAspect } : {}),
    };
  });

  const needsTranslate = enriched.some((item) => needsVietnameseTitleTranslation(item.title));
  const localized = needsTranslate
    ? await localizeCatalogTitles(enriched, { timeoutMs: 1200, maxUncached: 20 }).catch(() => enriched)
    : enriched;

  return localized.map(({ slug: _slug, source: _source, originalTitle: _orig, ...rest }) => rest);
}

async function normalizeWatchlistItems(items) {
  if (!Array.isArray(items) || items.length === 0) {
    return [];
  }
  const normalized = items.map((item) => normalizeTitleSummary(item));
  const needsTranslate = normalized.some((item) => needsVietnameseTitleTranslation(item.title));
  return needsTranslate
    ? await localizeCatalogTitles(normalized, { timeoutMs: 1200, maxUncached: 20 }).catch(() => normalized)
    : normalized;
}

function mapWatchlistRow(row) {
  const payload =
    row.title_json && typeof row.title_json === 'object'
      ? row.title_json
      : row.title && typeof row.title === 'object'
        ? row.title
        : typeof row.id === 'string' && !('title_json' in row)
          ? row
          : {};
  const titleId = row.title_id ?? row.titleId ?? payload.id;
  const titleSlug = row.title_slug ?? row.titleSlug ?? payload.slug ?? titleId;
  return {
    ...payload,
    id: titleId,
    slug: titleSlug,
    profileId: row.profile_id ?? row.profileId ?? 'default',
    savedAt: toIso(row.saved_at ?? row.savedAt, new Date(0).toISOString()),
  };
}

function normalizeMaxMaturity(raw, isKids, { strict = false } = {}) {
  if (raw === undefined || raw === null || String(raw).trim() === '') {
    return isKids ? 'kids' : 'adult';
  }
  const clean = String(raw).trim().toLowerCase();
  if (VALID_MATURITY_LEVELS.has(clean)) {
    return clean;
  }
  if (strict) {
    throw new HttpError(400, 'maxMaturity must be kids, teen, or adult');
  }
  return isKids ? 'kids' : 'adult';
}

function normalizePinHash(raw) {
  if (raw === undefined) return undefined;
  if (raw === null) return null;
  if (typeof raw !== 'string') {
    throw new HttpError(400, 'Invalid pinHash');
  }
  const clean = raw.trim();
  if (clean.length > 256) {
    throw new HttpError(400, 'Invalid pinHash');
  }
  return clean || null;
}

function normalizeCollectionId(raw) {
  const clean = normalizeStringId(raw, 'collectionId');
  if (clean.length > 100) {
    throw new HttpError(400, 'collectionId must be at most 100 characters');
  }
  return clean;
}

function normalizeCollectionTitleSlugs(raw) {
  let list = raw;
  if (typeof list === 'string') {
    try {
      list = JSON.parse(list);
    } catch {
      list = [];
    }
  }
  if (!Array.isArray(list)) return [];
  const seen = new Set();
  const out = [];
  for (const item of list) {
    const slug = typeof item === 'string' ? item.trim() : String(item ?? '').trim();
    if (!slug || slug.length > 200 || seen.has(slug)) continue;
    seen.add(slug);
    out.push(slug);
    if (out.length >= MAX_COLLECTION_SLUGS) break;
  }
  return out;
}

function normalizeWatchHistoryPausedMap(raw) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return {};
  const out = {};
  for (const [k, v] of Object.entries(raw)) {
    const key = String(k).trim();
    if (!PROFILE_ID_RE.test(key)) continue;
    out[key] = Boolean(v);
  }
  return out;
}

function mapCollectionRow(row) {
  const createdAt = toIso(row.created_at ?? row.createdAt, new Date(0).toISOString());
  const updatedAt = toIso(row.updated_at ?? row.updatedAt, createdAt);
  return {
    id: String(row.id ?? row.collection_id ?? '').trim(),
    profileId: normalizeProfileId(row.profile_id ?? row.profileId),
    name: typeof row.name === 'string' ? row.name.trim() : '',
    titleSlugs: normalizeCollectionTitleSlugs(
      row.title_slugs ?? row.titleSlugs ?? row.title_slugs_json
    ),
    createdAt,
    updatedAt,
    deletedAt: toIso(row.deleted_at ?? row.deletedAt, null),
  };
}

function mapViewerProfileRow(row) {
  const isKids = Boolean(row.is_kids ?? row.isKids);
  const rawPin = row.pin_hash ?? row.pinHash;
  const pinHash = typeof rawPin === 'string' && rawPin.trim() ? rawPin.trim() : null;
  const maxMaturity = normalizeMaxMaturity(row.max_maturity ?? row.maxMaturity, isKids);
  return {
    id: row.profile_id ?? row.id,
    profileId: row.profile_id ?? row.id,
    name: row.name,
    avatarColorHex: Number(row.avatar_color_hex ?? row.avatarColorHex ?? DEFAULT_AVATAR_COLOR_HEX),
    isKids,
    pinHash,
    maxMaturity,
    createdAt: toIso(row.created_at ?? row.createdAt, new Date(0).toISOString()),
    updatedAt: toIso(row.updated_at ?? row.updatedAt, new Date(0).toISOString()),
  };
}

function mapSettingsRow(row) {
  const settings =
    row?.settings_json && typeof row.settings_json === 'object' && !Array.isArray(row.settings_json)
      ? row.settings_json
      : row?.settings && typeof row.settings === 'object' && !Array.isArray(row.settings)
        ? row.settings
        : {};
  const kidsPinHash = row?.kids_pin_hash ?? row?.kidsPinHash ?? null;
  const watchHistoryPausedByProfile = normalizeWatchHistoryPausedMap(
    settings.watchHistoryPausedByProfile
  );
  return {
    settings,
    activeProfileId: normalizeProfileId(row?.active_profile_id ?? row?.activeProfileId),
    hasKidsPin: Boolean(kidsPinHash),
    kidsPinHash,
    watchHistoryPausedByProfile,
    updatedAt: toIso(row?.updated_at ?? row?.updatedAt, null),
  };
}

function ensureLocalUserBucket(state, userId) {
  if (!state.profiles || typeof state.profiles !== 'object') state.profiles = {};
  if (!state.settings || typeof state.settings !== 'object') state.settings = {};
  if (!state.searchHistory || typeof state.searchHistory !== 'object') state.searchHistory = {};
  if (!state.watchProgress || typeof state.watchProgress !== 'object') state.watchProgress = {};
  if (!state.watchlist || typeof state.watchlist !== 'object') state.watchlist = {};
  if (!state.collections || typeof state.collections !== 'object') state.collections = {};
  if (!state.tombstones || typeof state.tombstones !== 'object') state.tombstones = {};
  if (!Array.isArray(state.profiles[userId])) state.profiles[userId] = [];
  if (!Array.isArray(state.searchHistory[userId])) state.searchHistory[userId] = [];
  if (!Array.isArray(state.watchProgress[userId])) state.watchProgress[userId] = [];
  if (!Array.isArray(state.watchlist[userId])) state.watchlist[userId] = [];
  if (!Array.isArray(state.collections[userId])) state.collections[userId] = [];
  if (!Array.isArray(state.tombstones[userId])) state.tombstones[userId] = [];
}

function normalizeTombstoneEntry(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const rawType = raw.entityType ?? raw.entity_type;
  const rawId = raw.entityId ?? raw.entity_id;
  const entityType = typeof rawType === 'string' ? rawType.trim() : '';
  const entityId = typeof rawId === 'string' ? rawId.trim() : '';
  if (!entityType || entityType.length > 64 || !entityId || entityId.length > 200) {
    return null;
  }
  let profileId = 'default';
  try {
    profileId = normalizeProfileId(raw.profileId ?? raw.profile_id);
  } catch {
    return null;
  }
  const deletedAt = toIso(raw.deletedAt ?? raw.deleted_at, null);
  if (!deletedAt) return null;
  return { entityType, profileId, entityId, deletedAt };
}

function tombstoneKey(entry) {
  return `${entry.entityType}::${entry.profileId}::${entry.entityId}`;
}

function pruneTombstones(entries, nowMs = Date.now()) {
  if (!Array.isArray(entries)) return [];
  const cutoffMs = nowMs - TOMBSTONE_MAX_AGE_MS;
  const deduped = new Map();
  for (const raw of entries) {
    const normalized = normalizeTombstoneEntry(raw);
    if (!normalized) continue;
    const ts = toTimestampMs(normalized.deletedAt);
    if (ts < cutoffMs) continue;
    const key = tombstoneKey(normalized);
    const prev = deduped.get(key);
    if (!prev || ts > toTimestampMs(prev.deletedAt)) {
      deduped.set(key, normalized);
    }
  }
  return Array.from(deduped.values())
    .sort((a, b) => toTimestampMs(b.deletedAt) - toTimestampMs(a.deletedAt))
    .slice(0, TOMBSTONE_MAX_ENTRIES);
}

function upsertLocalTombstones(state, userId, entries) {
  ensureLocalUserBucket(state, userId);
  state.tombstones[userId] = pruneTombstones([...state.tombstones[userId], ...entries]);
}

async function recordSyncTombstones({ userId, tombstones, accessToken = null }) {
  const cleanUserId = normalizeUserId(userId);
  const pruned = pruneTombstones(tombstones);
  if (pruned.length === 0) return;

  if (useSupabaseCloud(accessToken)) {
    try {
      await supabaseRestRequest('sync_tombstones', {
        method: 'POST',
        query: { on_conflict: 'user_id,entity_type,profile_id,entity_id' },
        body: pruned.map((entry) => ({
          user_id: cleanUserId,
          entity_type: entry.entityType,
          profile_id: entry.profileId,
          entity_id: entry.entityId,
          deleted_at: entry.deletedAt,
        })),
        accessToken,
        prefer: 'resolution=merge-duplicates,return=representation',
      });
    } catch (err) {
      if (err?.statusCode !== 404) {
        throw err;
      }
    }
    return;
  }

  if (env.hasDatabaseUrl) {
    await withTransaction(async (client) => {
      for (const entry of pruned) {
        await client.query(
          `INSERT INTO movie.sync_tombstones (user_id, entity_type, profile_id, entity_id, deleted_at)
           VALUES ($1, $2, $3, $4, $5)
           ON CONFLICT (user_id, entity_type, profile_id, entity_id)
           DO UPDATE SET deleted_at = GREATEST(movie.sync_tombstones.deleted_at, EXCLUDED.deleted_at)`,
          [cleanUserId, entry.entityType, entry.profileId, entry.entityId, entry.deletedAt]
        );
      }
      await client.query(
        `DELETE FROM movie.sync_tombstones
         WHERE user_id = $1 AND deleted_at < now() - interval '30 days'`,
        [cleanUserId]
      );
    });
    return;
  }

  await activityStore.mutate((state) => {
    upsertLocalTombstones(state, cleanUserId, pruned);
    return true;
  });
}

function buildDefaultProfile(userId) {
  const nowIso = new Date().toISOString();
  return {
    user_id: userId,
    profile_id: 'default',
    name: 'Mặc định',
    avatar_color_hex: DEFAULT_AVATAR_COLOR_HEX,
    is_kids: false,
    created_at: nowIso,
    updated_at: nowIso,
  };
}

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

function sortProfilesList(profiles) {
  return [...profiles].sort((a, b) => {
    if (a.profileId === 'default') return -1;
    if (b.profileId === 'default') return 1;
    return toTimestampMs(a.createdAt) - toTimestampMs(b.createdAt);
  });
}

export async function listViewerProfiles({ userId, accessToken = null }) {
  const cleanUserId = normalizeUserId(userId);

  if (useSupabaseCloud(accessToken)) {
    let rows = await supabaseRestRequest('viewer_profiles', {
      method: 'GET',
      query: {
        user_id: `eq.${cleanUserId}`,
        order: 'created_at.asc',
      },
      accessToken,
    });
    if (!Array.isArray(rows) || rows.length === 0) {
      const created = await supabaseRestRequest('viewer_profiles', {
        method: 'POST',
        query: { on_conflict: 'user_id,profile_id' },
        body: buildDefaultProfile(cleanUserId),
        accessToken,
        prefer: 'resolution=merge-duplicates,return=representation',
      });
      rows = Array.isArray(created) ? created : [created];
    }
    return sortProfilesList(rows.map(mapViewerProfileRow));
  }

  if (env.hasDatabaseUrl) {
    let res = await query(
      `SELECT *
       FROM movie.viewer_profiles
       WHERE user_id = $1
       ORDER BY created_at ASC`,
      [cleanUserId]
    );
    if (res.rowCount === 0) {
      const def = buildDefaultProfile(cleanUserId);
      await query(
        `INSERT INTO movie.viewer_profiles (user_id, profile_id, name, avatar_color_hex, is_kids)
         VALUES ($1, $2, $3, $4, $5)
         ON CONFLICT (user_id, profile_id) DO NOTHING`,
        [cleanUserId, def.profile_id, def.name, def.avatar_color_hex, def.is_kids]
      );
      res = await query(
        `SELECT *
         FROM movie.viewer_profiles
         WHERE user_id = $1
         ORDER BY created_at ASC`,
        [cleanUserId]
      );
    }
    return sortProfilesList(res.rows.map(mapViewerProfileRow));
  }

  return activityStore.mutate((state) => {
    ensureLocalUserBucket(state, cleanUserId);
    if (state.profiles[cleanUserId].length === 0) {
      state.profiles[cleanUserId].push(mapViewerProfileRow(buildDefaultProfile(cleanUserId)));
    }
    return sortProfilesList(state.profiles[cleanUserId].map(mapViewerProfileRow));
  });
}

export async function upsertViewerProfile({
  userId,
  profileId,
  name,
  avatarColorHex = DEFAULT_AVATAR_COLOR_HEX,
  isKids = false,
  pinHash = undefined,
  maxMaturity = undefined,
  updatedAt = null,
  accessToken = null,
  emitEvent = true,
}) {
  const cleanUserId = normalizeUserId(userId);
  const cleanProfileId = normalizeProfileId(profileId);
  const cleanName = typeof name === 'string' ? name.trim() : '';
  if (cleanName.length < 1 || cleanName.length > 32) {
    throw new HttpError(400, 'Profile name must be between 1 and 32 characters');
  }
  const colorNum = Number(avatarColorHex);
  const safeColor = Number.isFinite(colorNum) ? Math.trunc(colorNum) : DEFAULT_AVATAR_COLOR_HEX;
  const safeKids = Boolean(isKids);
  const normalizedPinHash = normalizePinHash(pinHash);
  const safeMaturity = normalizeMaxMaturity(maxMaturity, safeKids, { strict: maxMaturity !== undefined && maxMaturity !== null });
  const updatedAtIso = toIso(updatedAt, new Date().toISOString());

  let savedProfile;
  if (useSupabaseCloud(accessToken)) {
    const baseBody = {
      user_id: cleanUserId,
      profile_id: cleanProfileId,
      name: cleanName,
      avatar_color_hex: safeColor,
      is_kids: safeKids,
      updated_at: updatedAtIso,
    };
    const extendedBody = {
      ...baseBody,
      max_maturity: safeMaturity,
      ...(normalizedPinHash !== undefined ? { pin_hash: normalizedPinHash } : {}),
    };
    let rows;
    try {
      rows = await supabaseRestRequest('viewer_profiles', {
        method: 'POST',
        query: { on_conflict: 'user_id,profile_id' },
        body: extendedBody,
        accessToken,
        prefer: 'resolution=merge-duplicates,return=representation',
      });
    } catch (err) {
      if (!isMissingColumnError(err)) throw err;
      rows = await supabaseRestRequest('viewer_profiles', {
        method: 'POST',
        query: { on_conflict: 'user_id,profile_id' },
        body: baseBody,
        accessToken,
        prefer: 'resolution=merge-duplicates,return=representation',
      });
    }
    const saved = Array.isArray(rows) ? rows[0] : rows;
    savedProfile = mapViewerProfileRow({
      ...saved,
      ...(saved?.max_maturity === undefined ? { maxMaturity: safeMaturity } : {}),
      ...(saved?.pin_hash === undefined && normalizedPinHash !== undefined
        ? { pinHash: normalizedPinHash }
        : {}),
    });
  } else if (env.hasDatabaseUrl) {
    const runPgUpsert = (withExtended) => {
      if (withExtended) {
        const hasPinArg = normalizedPinHash !== undefined;
        return query(
          `INSERT INTO movie.viewer_profiles (
             user_id, profile_id, name, avatar_color_hex, is_kids, pin_hash, max_maturity, updated_at
           )
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8)
           ON CONFLICT (user_id, profile_id)
           DO UPDATE SET
             name = EXCLUDED.name,
             avatar_color_hex = EXCLUDED.avatar_color_hex,
             is_kids = EXCLUDED.is_kids,
             pin_hash = CASE WHEN $9 THEN EXCLUDED.pin_hash ELSE movie.viewer_profiles.pin_hash END,
             max_maturity = EXCLUDED.max_maturity,
             updated_at = EXCLUDED.updated_at
           WHERE movie.viewer_profiles.updated_at <= EXCLUDED.updated_at
           RETURNING *`,
          [
            cleanUserId,
            cleanProfileId,
            cleanName,
            safeColor,
            safeKids,
            hasPinArg ? normalizedPinHash : null,
            safeMaturity,
            updatedAtIso,
            hasPinArg,
          ]
        );
      }
      return query(
        `INSERT INTO movie.viewer_profiles (user_id, profile_id, name, avatar_color_hex, is_kids, updated_at)
         VALUES ($1, $2, $3, $4, $5, $6)
         ON CONFLICT (user_id, profile_id)
         DO UPDATE SET
           name = EXCLUDED.name,
           avatar_color_hex = EXCLUDED.avatar_color_hex,
           is_kids = EXCLUDED.is_kids,
           updated_at = EXCLUDED.updated_at
         WHERE movie.viewer_profiles.updated_at <= EXCLUDED.updated_at
         RETURNING *`,
        [cleanUserId, cleanProfileId, cleanName, safeColor, safeKids, updatedAtIso]
      );
    };

    let res;
    try {
      res = await runPgUpsert(true);
    } catch (err) {
      if (!isMissingColumnError(err)) throw err;
      res = await runPgUpsert(false);
    }
    if (res.rowCount === 0) {
      const existingRes = await query(
        `SELECT *
         FROM movie.viewer_profiles
         WHERE user_id = $1 AND profile_id = $2
         LIMIT 1`,
        [cleanUserId, cleanProfileId]
      );
      return mapViewerProfileRow(existingRes.rows[0]);
    }
    savedProfile = mapViewerProfileRow(res.rows[0]);
  } else {
    savedProfile = await activityStore.mutate((state) => {
      ensureLocalUserBucket(state, cleanUserId);
      const list = state.profiles[cleanUserId];
      const idx = list.findIndex((p) => (p.profileId || p.id) === cleanProfileId);
      if (idx >= 0 && toTimestampMs(list[idx].updatedAt) > toTimestampMs(updatedAtIso)) {
        return mapViewerProfileRow(list[idx]);
      }
      const existing = idx >= 0 ? list[idx] : null;
      const createdAt = existing ? existing.createdAt : updatedAtIso;
      const nextPinHash =
        normalizedPinHash !== undefined ? normalizedPinHash : existing?.pinHash ?? null;
      const saved = mapViewerProfileRow({
        profile_id: cleanProfileId,
        name: cleanName,
        avatar_color_hex: safeColor,
        is_kids: safeKids,
        pin_hash: nextPinHash,
        max_maturity: safeMaturity,
        created_at: createdAt,
        updated_at: updatedAtIso,
      });
      if (idx >= 0) {
        list[idx] = saved;
      } else {
        list.push(saved);
      }
      return saved;
    });
  }

  if (emitEvent) {
    void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
      scope: 'profiles',
      updatedAt: savedProfile.updatedAt,
    });
  }
  return savedProfile;
}

export async function deleteViewerProfile({
  userId,
  profileId,
  deletedAt = null,
  recordTombstone = true,
  accessToken = null,
  emitEvent = true,
}) {
  const cleanUserId = normalizeUserId(userId);
  const cleanProfileId = normalizeProfileId(profileId);
  if (cleanProfileId === 'default') {
    throw new HttpError(400, 'Cannot delete default viewer profile');
  }
  const deletedAtIso = toIso(deletedAt, new Date().toISOString());
  const tombstoneEntry = {
    entityType: 'viewer_profile',
    profileId: cleanProfileId,
    entityId: cleanProfileId,
    deletedAt: deletedAtIso,
  };

  if (useSupabaseCloud(accessToken)) {
    const deletedRows = await supabaseRestRequest('viewer_profiles', {
      method: 'DELETE',
      query: { user_id: `eq.${cleanUserId}`, profile_id: `eq.${cleanProfileId}` },
      accessToken,
      prefer: 'return=representation',
    });
    if (!Array.isArray(deletedRows) || deletedRows.length === 0) {
      throw new HttpError(404, 'Viewer profile not found');
    }
    await Promise.all([
      supabaseRestRequest('live_watch_progress', {
        method: 'DELETE',
        query: { user_id: `eq.${cleanUserId}`, profile_id: `eq.${cleanProfileId}` },
        accessToken,
      }),
      supabaseRestRequest('live_watchlist', {
        method: 'DELETE',
        query: { user_id: `eq.${cleanUserId}`, profile_id: `eq.${cleanProfileId}` },
        accessToken,
      }),
      supabaseRestRequest('user_search_history', {
        method: 'DELETE',
        query: { user_id: `eq.${cleanUserId}`, profile_id: `eq.${cleanProfileId}` },
        accessToken,
      }),
      supabaseRestRequest('user_collections', {
        method: 'DELETE',
        query: { user_id: `eq.${cleanUserId}`, profile_id: `eq.${cleanProfileId}` },
        accessToken,
      }).catch((err) => {
        if (!isMissingTableError(err)) throw err;
      }),
    ]);
    if (recordTombstone) {
      await recordSyncTombstones({ userId: cleanUserId, tombstones: [tombstoneEntry], accessToken });
    }
    if (emitEvent) {
      void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
        scope: 'profiles',
        updatedAt: deletedAtIso,
      });
    }
    return { deleted: true };
  }

  if (env.hasDatabaseUrl) {
    const res = await withTransaction(async (client) => {
      const del = await client.query(
        `DELETE FROM movie.viewer_profiles WHERE user_id = $1 AND profile_id = $2 RETURNING profile_id`,
        [cleanUserId, cleanProfileId]
      );
      if (del.rowCount === 0) {
        throw new HttpError(404, 'Viewer profile not found');
      }
      await client.query(`DELETE FROM movie.live_watch_progress WHERE user_id = $1 AND profile_id = $2`, [
        cleanUserId,
        cleanProfileId,
      ]);
      await client.query(`DELETE FROM movie.live_watchlist WHERE user_id = $1 AND profile_id = $2`, [
        cleanUserId,
        cleanProfileId,
      ]);
      await client.query(`DELETE FROM movie.user_search_history WHERE user_id = $1 AND profile_id = $2`, [
        cleanUserId,
        cleanProfileId,
      ]);
      await client
        .query(`SAVEPOINT sp_del_collections`)
        .then(() =>
          client.query(`DELETE FROM movie.user_collections WHERE user_id = $1 AND profile_id = $2`, [
            cleanUserId,
            cleanProfileId,
          ])
        )
        .then(() => client.query(`RELEASE SAVEPOINT sp_del_collections`))
        .catch(async (err) => {
          await client.query(`ROLLBACK TO SAVEPOINT sp_del_collections`).catch(() => {});
          if (!isMissingTableError(err)) throw err;
        });
      if (recordTombstone) {
        await client.query(
          `INSERT INTO movie.sync_tombstones (user_id, entity_type, profile_id, entity_id, deleted_at)
           VALUES ($1, $2, $3, $4, $5)
           ON CONFLICT (user_id, entity_type, profile_id, entity_id)
           DO UPDATE SET deleted_at = GREATEST(movie.sync_tombstones.deleted_at, EXCLUDED.deleted_at)`,
          [cleanUserId, tombstoneEntry.entityType, tombstoneEntry.profileId, tombstoneEntry.entityId, tombstoneEntry.deletedAt]
        );
      }
      return { deleted: true };
    });
    if (emitEvent) {
      void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
        scope: 'profiles',
        updatedAt: deletedAtIso,
      });
    }
    return res;
  }

  const localRes = await activityStore.mutate((state) => {
    ensureLocalUserBucket(state, cleanUserId);
    const before = state.profiles[cleanUserId].length;
    state.profiles[cleanUserId] = state.profiles[cleanUserId].filter(
      (p) => (p.profileId || p.id) !== cleanProfileId
    );
    if (state.profiles[cleanUserId].length === before) {
      throw new HttpError(404, 'Viewer profile not found');
    }
    state.watchProgress[cleanUserId] = state.watchProgress[cleanUserId].filter(
      (item) => item.profileId !== cleanProfileId
    );
    state.watchlist[cleanUserId] = state.watchlist[cleanUserId].filter(
      (item) => item.profileId !== cleanProfileId
    );
    state.searchHistory[cleanUserId] = state.searchHistory[cleanUserId].filter(
      (item) => item.profileId !== cleanProfileId
    );
    state.collections[cleanUserId] = state.collections[cleanUserId].filter(
      (item) => item.profileId !== cleanProfileId
    );
    if (recordTombstone) {
      upsertLocalTombstones(state, cleanUserId, [tombstoneEntry]);
    }
    return { deleted: true };
  });
  if (emitEvent) {
    void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
      scope: 'profiles',
      updatedAt: deletedAtIso,
    });
  }
  return localRes;
}

export async function getUserAppSettings({ userId, accessToken = null }) {
  const cleanUserId = normalizeUserId(userId);

  if (useSupabaseCloud(accessToken)) {
    const rows = await supabaseRestRequest('user_app_settings', {
      method: 'GET',
      query: { user_id: `eq.${cleanUserId}`, limit: '1' },
      accessToken,
    });
    return mapSettingsRow(Array.isArray(rows) ? rows[0] : rows);
  }

  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT settings_json, active_profile_id, kids_pin_hash, updated_at
       FROM movie.user_app_settings
       WHERE user_id = $1
       LIMIT 1`,
      [cleanUserId]
    );
    return mapSettingsRow(res.rows[0]);
  }

  const state = await activityStore.read();
  return mapSettingsRow(state.settings?.[cleanUserId]);
}

export async function updateUserAppSettings({
  userId,
  settings = undefined,
  activeProfileId = undefined,
  kidsPinHash = undefined,
  watchHistoryPausedByProfile = undefined,
  updatedAt = null,
  accessToken = null,
  emitEvent = true,
}) {
  const cleanUserId = normalizeUserId(userId);
  const current = await getUserAppSettings({ userId: cleanUserId, accessToken });

  if (settings !== undefined && (settings === null || typeof settings !== 'object' || Array.isArray(settings))) {
    throw new HttpError(400, 'settings must be a JSON object');
  }
  const nextSettings = settings !== undefined ? { ...current.settings, ...settings } : { ...current.settings };
  if (watchHistoryPausedByProfile !== undefined) {
    nextSettings.watchHistoryPausedByProfile = normalizeWatchHistoryPausedMap(watchHistoryPausedByProfile);
  }
  const nextActiveProfileId =
    activeProfileId !== undefined ? normalizeProfileId(activeProfileId) : current.activeProfileId;

  let nextKidsPinHash = current.kidsPinHash;
  if (kidsPinHash === null) {
    nextKidsPinHash = null;
  } else if (kidsPinHash !== undefined) {
    if (typeof kidsPinHash !== 'string' || kidsPinHash.trim().length > 256) {
      throw new HttpError(400, 'Invalid kidsPinHash');
    }
    nextKidsPinHash = kidsPinHash.trim() || null;
  }

  const updatedAtIso = toIso(updatedAt, new Date().toISOString());

  let saved;
  if (useSupabaseCloud(accessToken)) {
    const rows = await supabaseRestRequest('user_app_settings', {
      method: 'POST',
      query: { on_conflict: 'user_id' },
      body: {
        user_id: cleanUserId,
        settings_json: nextSettings,
        active_profile_id: nextActiveProfileId,
        kids_pin_hash: nextKidsPinHash,
        updated_at: updatedAtIso,
      },
      accessToken,
      prefer: 'resolution=merge-duplicates,return=representation',
    });
    saved = mapSettingsRow(Array.isArray(rows) ? rows[0] : rows);
  } else if (env.hasDatabaseUrl) {
    const res = await query(
      `INSERT INTO movie.user_app_settings (user_id, settings_json, active_profile_id, kids_pin_hash, updated_at)
       VALUES ($1, $2::jsonb, $3, $4, $5)
       ON CONFLICT (user_id)
       DO UPDATE SET
         settings_json = EXCLUDED.settings_json,
         active_profile_id = EXCLUDED.active_profile_id,
         kids_pin_hash = EXCLUDED.kids_pin_hash,
         updated_at = EXCLUDED.updated_at
       WHERE movie.user_app_settings.updated_at <= EXCLUDED.updated_at
       RETURNING settings_json, active_profile_id, kids_pin_hash, updated_at`,
      [cleanUserId, JSON.stringify(nextSettings), nextActiveProfileId, nextKidsPinHash, updatedAtIso]
    );
    if (res.rowCount === 0) {
      const existingRes = await query(
        `SELECT settings_json, active_profile_id, kids_pin_hash, updated_at
         FROM movie.user_app_settings
         WHERE user_id = $1
         LIMIT 1`,
        [cleanUserId]
      );
      return mapSettingsRow(existingRes.rows[0]);
    }
    saved = mapSettingsRow(res.rows[0]);
  } else {
    saved = await activityStore.mutate((state) => {
      ensureLocalUserBucket(state, cleanUserId);
      const existing = state.settings?.[cleanUserId];
      if (existing && toTimestampMs(existing.updatedAt) > toTimestampMs(updatedAtIso)) {
        return mapSettingsRow(existing);
      }
      const next = mapSettingsRow({
        settings: nextSettings,
        activeProfileId: nextActiveProfileId,
        kidsPinHash: nextKidsPinHash,
        updatedAt: updatedAtIso,
      });
      state.settings[cleanUserId] = next;
      return next;
    });
  }

  if (emitEvent) {
    void emitUserRealtimeEvent(cleanUserId, 'sync_invalidated', {
      scope: 'settings',
      updatedAt: saved.updatedAt || updatedAtIso,
    });
  }
  return saved;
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
    const rawId = typeof (entry.id ?? entry.collectionId ?? entry.collection_id) === 'string'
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
        avatarColorHex: rawProfile.avatarColorHex ?? rawProfile.avatar_color_hex ?? DEFAULT_AVATAR_COLOR_HEX,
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
    ? { ...cloud.appSettings.settings, ...localSettingsObj }
    : { ...localSettingsObj, ...cloud.appSettings.settings };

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
    const epId = typeof (entry.episodeId ?? entry.episode_id) === 'string'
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
    const tid = typeof (entry.titleId ?? entry.title_id ?? rawTitleObj.id ?? rawTitleObj.slug) === 'string'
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

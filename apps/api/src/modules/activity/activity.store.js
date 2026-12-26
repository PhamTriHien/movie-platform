import path from 'node:path';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { env } from '../../config/env.js';
import { withTransaction } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest } from '../../database/supabase-rest.js';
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

export const WATCH_COMPLETION_RATIO = 0.95;
export const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const PROFILE_ID_RE = /^[a-zA-Z0-9_-]{1,40}$/;
export const DEFAULT_AVATAR_COLOR_HEX = 4293571336;
export const TOMBSTONE_MAX_ENTRIES = 1000;

const TOMBSTONE_MAX_AGE_MS = 30 * 24 * 60 * 60 * 1000;
const VALID_MATURITY_LEVELS = new Set(['kids', 'teen', 'adult']);
const MAX_COLLECTION_SLUGS = 500;

let eventsBusPromise = null;

export async function emitUserRealtimeEvent(userId, eventType, payload) {
  if (!userId) return;
  try {
    eventsBusPromise ??= import('../../common/events.bus.js').catch(() => null);
    const bus = await eventsBusPromise;
    bus?.publishUserEvent?.(userId, eventType, payload);
  } catch {
    // Non-fatal realtime event dispatch
  }
}

export function isMissingColumnError(err) {
  if (!err) return false;
  if (err.code === '42703') return true;
  return /PGRST204|column .* does not exist|Could not find the .* column/i.test(String(err.message || ''));
}

export function isMissingTableError(err) {
  if (!err) return false;
  if (err.code === '42P01' || err.statusCode === 404) return true;
  return /PGRST205|relation .* does not exist|Could not find the table/i.test(String(err.message || ''));
}

export const activityStore = createJsonStore(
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

export function toIso(value, fallback = null) {
  if (!value) return fallback;
  if (value instanceof Date) return value.toISOString();
  const parsed = Date.parse(String(value));
  return Number.isFinite(parsed) ? new Date(parsed).toISOString() : fallback;
}

export function toTimestampMs(value) {
  if (!value) return 0;
  const ms = value instanceof Date ? value.getTime() : Date.parse(String(value));
  return Number.isFinite(ms) ? ms : 0;
}

export function normalizeUserId(userId) {
  const clean = typeof userId === 'string' ? userId.trim() : '';
  if (!clean) {
    throw new HttpError(401, 'Authentication required', 'Unauthorized');
  }
  return clean;
}

export function normalizeProfileId(profileId) {
  if (profileId === undefined || profileId === null || String(profileId).trim() === '') {
    return 'default';
  }
  const clean = String(profileId).trim();
  if (!PROFILE_ID_RE.test(clean)) {
    throw new HttpError(400, 'Invalid profileId');
  }
  return clean;
}

export function normalizeStringId(raw, fieldName) {
  const clean = typeof raw === 'string' ? raw.trim() : '';
  if (!clean || clean.length > 200) {
    throw new HttpError(400, `Valid ${fieldName} is required`);
  }
  return clean;
}

export function normalizeSearchQuery(raw) {
  const clean = typeof raw === 'string' ? raw.trim() : '';
  if (!clean || clean.length > 200) {
    throw new HttpError(400, 'query must be between 1 and 200 characters');
  }
  return clean;
}

export function useSupabaseCloud(accessToken) {
  return Boolean(isSupabaseRestEnabled() && accessToken);
}

export function mapWatchProgressRow(row) {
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

export async function normalizeContinueWatchingItems(items) {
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

export async function normalizeWatchlistItems(items) {
  if (!Array.isArray(items) || items.length === 0) {
    return [];
  }
  const normalized = items.map((item) => normalizeTitleSummary(item));
  const needsTranslate = normalized.some((item) => needsVietnameseTitleTranslation(item.title));
  return needsTranslate
    ? await localizeCatalogTitles(normalized, { timeoutMs: 1200, maxUncached: 20 }).catch(() => normalized)
    : normalized;
}

export function mapWatchlistRow(row) {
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

export function normalizeMaxMaturity(raw, isKids, { strict = false } = {}) {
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

export function normalizePinHash(raw) {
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

export function normalizeCollectionId(raw) {
  const clean = normalizeStringId(raw, 'collectionId');
  if (clean.length > 100) {
    throw new HttpError(400, 'collectionId must be at most 100 characters');
  }
  return clean;
}

export function normalizeCollectionTitleSlugs(raw) {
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

export function normalizeWatchHistoryPausedMap(raw) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return {};
  const out = {};
  for (const [k, v] of Object.entries(raw)) {
    const key = String(k).trim();
    if (!PROFILE_ID_RE.test(key)) continue;
    out[key] = Boolean(v);
  }
  return out;
}

export function mapCollectionRow(row) {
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

export function mapViewerProfileRow(row) {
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

export function mapSettingsRow(row) {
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

export function ensureLocalUserBucket(state, userId) {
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

export function normalizeTombstoneEntry(raw) {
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

export function tombstoneKey(entry) {
  return `${entry.entityType}::${entry.profileId}::${entry.entityId}`;
}

export function pruneTombstones(entries, nowMs = Date.now()) {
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

export function upsertLocalTombstones(state, userId, entries) {
  ensureLocalUserBucket(state, userId);
  state.tombstones[userId] = pruneTombstones([...state.tombstones[userId], ...entries]);
}

export async function recordSyncTombstones({ userId, tombstones, accessToken = null }) {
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

export function buildDefaultProfile(userId) {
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

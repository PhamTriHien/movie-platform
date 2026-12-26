import { Router } from 'express';
import { requireAuth } from '../auth/supabase-auth.middleware.js';
import {
  addSearchHistory,
  addToWatchlist,
  clearSearchHistory,
  clearWatchProgress,
  deleteUserCollection,
  deleteViewerProfile,
  deleteWatchProgress,
  getUserAppSettings,
  listContinueWatching,
  listSearchHistory,
  listUserCollections,
  listViewerProfiles,
  listWatchlist,
  removeFromWatchlist,
  syncUserBootstrap,
  updateUserAppSettings,
  upsertUserCollection,
  upsertViewerProfile,
  upsertWatchProgress,
} from './activity.service.js';

export const activityRouter = Router();

function resolveProfileId(req) {
  if (typeof req.query.profileId === 'string' && req.query.profileId.trim()) {
    return req.query.profileId.trim();
  }
  if (typeof req.body?.profileId === 'string' && req.body.profileId.trim()) {
    return req.body.profileId.trim();
  }
  return 'default';
}

activityRouter.get('/continue-watching', requireAuth, async (req, res) => {
  const items = await listContinueWatching({
    userId: req.user.id,
    profileId: resolveProfileId(req),
    includeCompleted: req.query.includeCompleted === 'true',
    accessToken: req.accessToken ?? null,
  });
  res.json(items);
});

activityRouter.put('/progress', requireAuth, async (req, res) => {
  const body = req.body || {};
  const result = await upsertWatchProgress({
    userId: req.user.id,
    profileId: resolveProfileId(req),
    episodeId: body.episodeId,
    titleId: body.titleId ?? null,
    titleSlug: body.titleSlug ?? null,
    episodeSlug: body.episodeSlug ?? '',
    title: body.title ?? '',
    episodeTitle: body.episodeTitle ?? '',
    posterUrl: body.posterUrl ?? null,
    backdropUrl: body.backdropUrl ?? null,
    posterAspect: body.posterAspect ?? null,
    positionSeconds: body.positionSeconds,
    durationSeconds: body.durationSeconds,
    completed: body.completed ?? null,
    updatedAt: body.updatedAt ?? null,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

activityRouter.delete('/progress/:episodeId', requireAuth, async (req, res) => {
  const result = await deleteWatchProgress({
    userId: req.user.id,
    profileId: resolveProfileId(req),
    episodeId: req.params.episodeId,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

activityRouter.delete('/progress', requireAuth, async (req, res) => {
  const result = await clearWatchProgress({
    userId: req.user.id,
    profileId: resolveProfileId(req),
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

activityRouter.get('/watchlist', requireAuth, async (req, res) => {
  const items = await listWatchlist({
    userId: req.user.id,
    profileId: resolveProfileId(req),
    accessToken: req.accessToken ?? null,
  });
  res.json(items);
});

activityRouter.put('/watchlist/:titleId', requireAuth, async (req, res) => {
  const body = req.body || {};
  const result = await addToWatchlist({
    userId: req.user.id,
    profileId: resolveProfileId(req),
    titleId: req.params.titleId,
    titleSlug: body.titleSlug ?? null,
    title: body.titleJson ?? body.title ?? null,
    type: body.type ?? null,
    posterUrl: body.posterUrl ?? null,
    savedAt: body.savedAt ?? null,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

activityRouter.delete('/watchlist/:titleId', requireAuth, async (req, res) => {
  const result = await removeFromWatchlist({
    userId: req.user.id,
    profileId: resolveProfileId(req),
    titleId: req.params.titleId,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

activityRouter.get('/collections', requireAuth, async (req, res) => {
  const includeAllProfiles = req.query.profileId === '*' || req.query.allProfiles === 'true';
  const items = await listUserCollections({
    userId: req.user.id,
    profileId: includeAllProfiles ? 'default' : resolveProfileId(req),
    includeAllProfiles,
    accessToken: req.accessToken ?? null,
  });
  res.json({ items });
});

activityRouter.put('/collections/:collectionId', requireAuth, async (req, res) => {
  const body = req.body || {};
  const saved = await upsertUserCollection({
    userId: req.user.id,
    profileId: resolveProfileId(req),
    collectionId: req.params.collectionId,
    name: body.name,
    titleSlugs: body.titleSlugs ?? [],
    createdAt: body.createdAt ?? null,
    updatedAt: body.updatedAt ?? null,
    deletedAt: body.deletedAt ?? null,
    accessToken: req.accessToken ?? null,
  });
  res.json(saved);
});

activityRouter.delete('/collections/:collectionId', requireAuth, async (req, res) => {
  const result = await deleteUserCollection({
    userId: req.user.id,
    profileId: resolveProfileId(req),
    collectionId: req.params.collectionId,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

activityRouter.get('/profiles', requireAuth, async (req, res) => {
  const items = await listViewerProfiles({
    userId: req.user.id,
    accessToken: req.accessToken ?? null,
  });
  res.json({ items });
});

activityRouter.put('/profiles/:profileId', requireAuth, async (req, res) => {
  const body = req.body || {};
  const profile = await upsertViewerProfile({
    userId: req.user.id,
    profileId: req.params.profileId,
    name: body.name,
    avatarColorHex: body.avatarColorHex,
    isKids: body.isKids,
    pinHash: 'pinHash' in body ? body.pinHash : undefined,
    maxMaturity: body.maxMaturity,
    updatedAt: body.updatedAt ?? null,
    accessToken: req.accessToken ?? null,
  });
  res.json(profile);
});

activityRouter.delete('/profiles/:profileId', requireAuth, async (req, res) => {
  const result = await deleteViewerProfile({
    userId: req.user.id,
    profileId: req.params.profileId,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

activityRouter.get('/settings', requireAuth, async (req, res) => {
  const result = await getUserAppSettings({
    userId: req.user.id,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

activityRouter.put('/settings', requireAuth, async (req, res) => {
  const body = req.body || {};
  const result = await updateUserAppSettings({
    userId: req.user.id,
    settings: body.settings,
    activeProfileId: body.activeProfileId,
    kidsPinHash: body.kidsPinHash,
    watchHistoryPausedByProfile: body.watchHistoryPausedByProfile,
    updatedAt: body.updatedAt ?? null,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

activityRouter.get('/search-history', requireAuth, async (req, res) => {
  const limit = req.query.limit !== undefined ? Number.parseInt(String(req.query.limit), 10) : 30;
  const items = await listSearchHistory({
    userId: req.user.id,
    profileId: resolveProfileId(req),
    limit,
    accessToken: req.accessToken ?? null,
  });
  res.json({ items });
});

activityRouter.post('/search-history', requireAuth, async (req, res) => {
  const body = req.body || {};
  const result = await addSearchHistory({
    userId: req.user.id,
    profileId: resolveProfileId(req),
    queryText: body.query,
    searchedAt: body.searchedAt ?? null,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

activityRouter.delete('/search-history', requireAuth, async (req, res) => {
  const queryText = typeof req.query.query === 'string' ? req.query.query : null;
  const result = await clearSearchHistory({
    userId: req.user.id,
    profileId: resolveProfileId(req),
    queryText,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

async function handleBootstrapSync(req, res) {
  const body = req.body || {};
  const headerFp = req.get('x-device-fingerprint');
  const deviceFingerprint =
    typeof body.deviceFingerprint === 'string' && body.deviceFingerprint.trim()
      ? body.deviceFingerprint.trim()
      : typeof headerFp === 'string' && headerFp.trim()
        ? headerFp.trim()
        : null;
  const result = await syncUserBootstrap({
    userId: req.user.id,
    deviceFingerprint,
    activeProfileId: body.activeProfileId ?? null,
    profiles: body.profiles ?? [],
    settings: body.settings ?? null,
    settingsUpdatedAt: body.settingsUpdatedAt ?? null,
    kidsPinHash: body.kidsPinHash,
    watchHistoryPausedByProfile: body.watchHistoryPausedByProfile,
    watchProgress: body.watchProgress ?? [],
    watchlist: body.watchlist ?? [],
    collections: body.collections ?? [],
    searchHistory: body.searchHistory ?? [],
    tombstones: body.tombstones ?? [],
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
}

activityRouter.post('/sync/bootstrap', requireAuth, handleBootstrapSync);
activityRouter.post('/bootstrap-sync', requireAuth, handleBootstrapSync);

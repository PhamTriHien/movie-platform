import { Router } from 'express';
import { optionalAuth, requireAuth } from '../auth/supabase-auth.middleware.js';
import {
  completeAdReward,
  getCoinPolicy,
  getWalletSummary,
  listRewardItems,
  listUnlockedEpisodesForTitle,
  mergeGuestWalletToUser,
  performDailyCheckIn,
  redeemRewardItem,
  startAdReward,
  unlockEpisodeWithCoins,
} from './coins.service.js';

export const coinsRouter = Router();

function extractDeviceFingerprint(req) {
  const headerFp = req.get('x-device-fingerprint');
  if (typeof headerFp === 'string' && headerFp.trim()) return headerFp.trim();
  if (typeof req.query.deviceFingerprint === 'string' && req.query.deviceFingerprint.trim()) {
    return req.query.deviceFingerprint.trim();
  }
  if (typeof req.body?.deviceFingerprint === 'string' && req.body.deviceFingerprint.trim()) {
    return req.body.deviceFingerprint.trim();
  }
  return null;
}

coinsRouter.get('/policy', (_req, res) => {
  res.json(getCoinPolicy());
});

coinsRouter.get('/wallet', optionalAuth, async (req, res) => {
  const summary = await getWalletSummary({
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    accessToken: req.accessToken ?? null,
  });
  res.json(summary);
});

coinsRouter.post('/checkin', optionalAuth, async (req, res) => {
  const result = await performDailyCheckIn({
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

coinsRouter.post('/ad-reward/start', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const result = await startAdReward({
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    episodeId: body.episodeId ?? null,
    titleSlug: body.titleSlug ?? null,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

coinsRouter.post('/ad-reward/complete', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const result = await completeAdReward({
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    tokenId: body.tokenId,
    autoUnlockEpisodeId: body.autoUnlockEpisodeId ?? null,
    titleSlug: body.titleSlug ?? null,
    episodeNumber: body.episodeNumber ?? null,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

coinsRouter.get('/unlocks/:titleSlug', optionalAuth, async (req, res) => {
  const result = await listUnlockedEpisodesForTitle({
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    titleSlug: req.params.titleSlug,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

coinsRouter.post('/unlock-episode', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const result = await unlockEpisodeWithCoins({
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    titleSlug: body.titleSlug || 'unknown',
    episodeId: body.episodeId,
    episodeNumber: body.episodeNumber ?? null,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

coinsRouter.get('/rewards', async (_req, res) => {
  const items = await listRewardItems();
  res.json({ items });
});

coinsRouter.post('/rewards/:code/redeem', optionalAuth, async (req, res) => {
  const result = await redeemRewardItem({
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    rewardCode: req.params.code,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

coinsRouter.post('/merge-guest', requireAuth, async (req, res) => {
  const result = await mergeGuestWalletToUser({
    userId: req.user.id,
    deviceFingerprint: extractDeviceFingerprint(req),
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

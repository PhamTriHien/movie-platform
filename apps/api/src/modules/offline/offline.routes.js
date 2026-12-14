import { Router } from 'express';
import { optionalAuth } from '../auth/supabase-auth.middleware.js';
import {
  authorizeOfflineDownload,
  listOfflineDownloads,
  revokeOfflineDownload,
} from './offline.service.js';

export const offlineRouter = Router();

offlineRouter.post('/authorize', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const result = await authorizeOfflineDownload({
    userId: req.user?.id ?? null,
    episodeId: body.episodeId,
    deviceFingerprint: body.deviceFingerprint,
    platform: body.platform,
    deviceName: body.deviceName,
    drmMode: body.drmMode,
  });
  res.json(result);
});

offlineRouter.get('/downloads', optionalAuth, async (req, res) => {
  const downloads = await listOfflineDownloads(req.user?.id ?? null);
  res.json(downloads);
});

offlineRouter.post('/revoke/:downloadId', optionalAuth, async (req, res) => {
  const result = await revokeOfflineDownload({
    userId: req.user?.id ?? null,
    downloadId: req.params.downloadId,
  });
  res.json(result);
});

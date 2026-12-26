import { Router } from 'express';
import { optionalAuth } from '../auth/supabase-auth.middleware.js';
import { parseKidsFlag } from '../catalog/catalog.service.js';
import { resolveRequestPublicUrl } from '../playback/playback.routes.js';
import {
  getShortEpisodes,
  getShortsFeed,
  prewarmShorts,
  resolveShortStream,
  toggleShortLike,
} from './shorts.service.js';

export const shortsRouter = Router();

function extractDeviceFingerprint(req) {
  const headerFp = req.get('x-device-fingerprint');
  if (typeof headerFp === 'string' && headerFp.trim()) {
    return headerFp.trim();
  }
  if (typeof req.query.deviceFingerprint === 'string' && req.query.deviceFingerprint.trim()) {
    return req.query.deviceFingerprint.trim();
  }
  if (typeof req.body?.deviceFingerprint === 'string' && req.body.deviceFingerprint.trim()) {
    return req.body.deviceFingerprint.trim();
  }
  return null;
}

shortsRouter.get('/feed', optionalAuth, async (req, res) => {
  const tab = typeof req.query.tab === 'string' ? req.query.tab : 'drama';
  const page = req.query.page !== undefined ? Number.parseInt(String(req.query.page), 10) : 1;
  const limit = req.query.limit !== undefined ? Number.parseInt(String(req.query.limit), 10) : 12;
  const refresh = req.query.refresh === '1' || req.query.refresh === 'true';
  const excludeIds = typeof req.query.excludeIds === 'string'
    ? req.query.excludeIds.split(',').map((s) => s.trim()).filter(Boolean)
    : [];
  const kids = parseKidsFlag(req.query.kids);

  const payload = await getShortsFeed({
    tab,
    page,
    limit,
    platform: typeof req.query.platform === 'string' ? req.query.platform : 'web',
    user: req.user ?? null,
    accessToken: req.accessToken ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    apiPublicUrl: resolveRequestPublicUrl(req),
    refresh,
    excludeIds,
    kids,
  });
  res.json(payload);
});

shortsRouter.post('/prewarm', optionalAuth, (req, res) => {
  const body = req.body || {};
  const payload = prewarmShorts({
    shortIds: body.shortIds,
    platform: typeof body.platform === 'string' ? body.platform : 'web',
  });
  res.status(202).json(payload);
});

shortsRouter.get('/:shortId/stream', optionalAuth, async (req, res) => {
  const payload = await resolveShortStream({
    shortId: req.params.shortId,
    platform: typeof req.query.platform === 'string' ? req.query.platform : 'web',
    apiPublicUrl: resolveRequestPublicUrl(req),
  });
  res.json(payload);
});

shortsRouter.get('/:shortId/episodes', optionalAuth, async (req, res) => {
  const payload = await getShortEpisodes({
    shortId: req.params.shortId,
    platform: typeof req.query.platform === 'string' ? req.query.platform : 'web',
    apiPublicUrl: resolveRequestPublicUrl(req),
  });
  res.json(payload);
});

shortsRouter.post('/:shortId/like', optionalAuth, async (req, res) => {
  const payload = await toggleShortLike({
    shortId: req.params.shortId,
    user: req.user ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    accessToken: req.accessToken ?? null,
  });
  res.json(payload);
});

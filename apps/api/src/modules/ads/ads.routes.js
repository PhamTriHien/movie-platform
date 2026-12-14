import { Router } from 'express';
import { HttpError } from '../../common/errors.js';
import { optionalAuth, requireAuth } from '../auth/supabase-auth.middleware.js';
import {
  createAdminAdCampaign,
  getAdSchedule,
  listAdminAdCampaigns,
  recordAdImpression,
  updateAdminAdCampaign,
} from './ads.service.js';

export const adsRouter = Router();

adsRouter.get('/schedule', optionalAuth, async (req, res) => {
  const schedule = await getAdSchedule({
    user: req.user ?? null,
    titleSlug: typeof req.query.titleSlug === 'string' ? req.query.titleSlug : null,
    episodeId: typeof req.query.episodeId === 'string' ? req.query.episodeId : null,
    accessToken: req.accessToken ?? null,
  });
  res.json(schedule);
});

adsRouter.post('/impression', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const result = await recordAdImpression({
    campaignId: body.campaignId,
    eventType: body.eventType,
    episodeId: body.episodeId ?? null,
    platform: body.platform ?? null,
  });
  res.json(result);
});

adsRouter.get('/admin/campaigns', requireAuth, async (req, res) => {
  if (req.user?.role !== 'admin') {
    throw new HttpError(403, 'Admin role required', 'Forbidden');
  }
  const items = await listAdminAdCampaigns();
  res.json({ items });
});

adsRouter.post('/admin/campaigns', requireAuth, async (req, res) => {
  if (req.user?.role !== 'admin') {
    throw new HttpError(403, 'Admin role required', 'Forbidden');
  }
  const body = req.body || {};
  const created = await createAdminAdCampaign({
    adminUserId: req.user.id,
    name: body.name,
    placement: body.placement || 'pre_roll',
    mediaUrl: body.mediaUrl || '',
    clickUrl: body.clickUrl ?? null,
    durationSeconds: body.durationSeconds ?? 15,
    skipAfterSeconds: body.skipAfterSeconds ?? 5,
    vastTagUrl: body.vastTagUrl ?? null,
  });
  res.status(201).json(created);
});

adsRouter.patch('/admin/campaigns/:id', requireAuth, async (req, res) => {
  if (req.user?.role !== 'admin') {
    throw new HttpError(403, 'Admin role required', 'Forbidden');
  }
  const body = req.body || {};
  const updated = await updateAdminAdCampaign({
    adminUserId: req.user.id,
    campaignId: req.params.id,
    isActive: body.isActive,
  });
  res.json(updated);
});

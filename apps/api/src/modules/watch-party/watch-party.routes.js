import { Router } from 'express';
import { optionalAuth } from '../auth/supabase-auth.middleware.js';
import {
  createWatchPartyRoom,
  getWatchPartyRoom,
  getWatchPartyStats,
} from './watch-party.service.js';

export const watchPartyRouter = Router();

watchPartyRouter.get('/stats', (_req, res) => {
  res.json(getWatchPartyStats());
});

watchPartyRouter.post('/rooms', optionalAuth, (req, res) => {
  const body = req.body || {};
  const room = createWatchPartyRoom({
    titleSlug: body.titleSlug,
    titleName: body.titleName || '',
    episodeId: body.episodeId,
    episodeNumber: body.episodeNumber ?? null,
    hostName: body.hostName || req.user?.displayName || req.user?.email?.split('@')[0] || 'Chủ phòng',
  });
  res.status(201).json(room);
});

watchPartyRouter.get('/rooms/:code', (req, res) => {
  const room = getWatchPartyRoom(req.params.code);
  res.json(room);
});

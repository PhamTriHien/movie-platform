import { Router } from 'express';
import { HttpError } from '../../common/errors.js';
import { optionalAuth, requireAuth } from '../auth/supabase-auth.middleware.js';
import { getTelemetryAdminSummary, recordTelemetryEvent } from './telemetry.service.js';

export const telemetryRouter = Router();

telemetryRouter.post('/events', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const result = await recordTelemetryEvent({
    eventType: body.eventType,
    titleSlug: body.titleSlug ?? null,
    episodeId: body.episodeId ?? null,
    sourceId: body.sourceId ?? null,
    provider: body.provider ?? null,
    platform: body.platform ?? null,
    durationMs: body.durationMs ?? null,
    errorCode: body.errorCode ?? null,
    metadata: body.metadata ?? {},
  });
  res.status(202).json(result);
});

telemetryRouter.get('/admin/summary', requireAuth, async (req, res) => {
  if (req.user?.role !== 'admin') {
    throw new HttpError(403, 'Admin role required', 'Forbidden');
  }
  const days = req.query.days !== undefined ? Number.parseInt(String(req.query.days), 10) : 7;
  const summary = await getTelemetryAdminSummary({ days });
  res.json(summary);
});

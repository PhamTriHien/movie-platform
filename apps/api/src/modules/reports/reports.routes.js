import { Router } from 'express';
import { HttpError } from '../../common/errors.js';
import { optionalAuth, requireAuth } from '../auth/supabase-auth.middleware.js';
import {
  createContentReport,
  listAdminAuditLogs,
  listAdminReports,
  listMyReports,
  resolveAdminReport,
} from './reports.service.js';

export const reportsRouter = Router();

function extractDeviceFingerprint(req) {
  const headerFp = req.get('x-device-fingerprint');
  if (typeof headerFp === 'string' && headerFp.trim()) return headerFp.trim();
  if (typeof req.body?.deviceFingerprint === 'string' && req.body.deviceFingerprint.trim()) {
    return req.body.deviceFingerprint.trim();
  }
  return null;
}

reportsRouter.post('/', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const created = await createContentReport({
    reportType: body.reportType,
    titleSlug: body.titleSlug ?? null,
    episodeId: body.episodeId ?? null,
    targetId: body.targetId ?? null,
    reporterUserId: req.user?.id ?? null,
    reporterEmail: body.reporterEmail ?? req.user?.email ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    reason: body.reason,
    details: body.details ?? '',
    accessToken: req.accessToken ?? null,
  });
  res.status(201).json(created);
});

reportsRouter.get('/mine', requireAuth, async (req, res) => {
  const items = await listMyReports({
    userId: req.user.id,
    accessToken: req.accessToken ?? null,
  });
  res.json({ items });
});

reportsRouter.get('/admin', requireAuth, async (req, res) => {
  if (req.user?.role !== 'admin') {
    throw new HttpError(403, 'Admin role required', 'Forbidden');
  }
  const page = req.query.page !== undefined ? Number.parseInt(String(req.query.page), 10) : 1;
  const limit = req.query.limit !== undefined ? Number.parseInt(String(req.query.limit), 10) : 30;
  const payload = await listAdminReports({
    status: typeof req.query.status === 'string' ? req.query.status : null,
    reportType: typeof req.query.reportType === 'string' ? req.query.reportType : null,
    page,
    limit,
  });
  res.json(payload);
});

reportsRouter.patch('/admin/:reportId', requireAuth, async (req, res) => {
  if (req.user?.role !== 'admin') {
    throw new HttpError(403, 'Admin role required', 'Forbidden');
  }
  const body = req.body || {};
  const result = await resolveAdminReport({
    reportId: req.params.reportId,
    adminUserId: req.user.id,
    status: body.status,
    resolutionNote: body.resolutionNote ?? null,
    deleteTarget: body.deleteTarget === true,
  });
  res.json(result);
});

reportsRouter.get('/admin/audit-logs', requireAuth, async (req, res) => {
  if (req.user?.role !== 'admin') {
    throw new HttpError(403, 'Admin role required', 'Forbidden');
  }
  const limit = req.query.limit !== undefined ? Number.parseInt(String(req.query.limit), 10) : 40;
  const items = await listAdminAuditLogs({ limit });
  res.json({ items });
});

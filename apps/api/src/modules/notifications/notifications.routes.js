import { Router } from 'express';
import { HttpError } from '../../common/errors.js';
import { optionalAuth, requireAuth } from '../auth/supabase-auth.middleware.js';
import {
  broadcastAdminNotification,
  deletePushSubscription,
  deleteTitleReminder,
  getPushDeliveryStatus,
  listNotifications,
  listTitleReminders,
  markAllNotificationsRead,
  markNotificationRead,
  syncTitleReminderAlerts,
  upsertPushSubscription,
  upsertTitleReminder,
} from './notifications.service.js';

export const notificationsRouter = Router();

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

notificationsRouter.get('/reminders', optionalAuth, async (req, res) => {
  const payload = await listTitleReminders({
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    accessToken: req.accessToken ?? null,
  });
  res.json(payload);
});

notificationsRouter.put('/reminders/:slug', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const saved = await upsertTitleReminder({
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    titleSlug: req.params.slug,
    titleName: body.titleName,
    posterUrl: body.posterUrl ?? null,
    releaseDate: body.releaseDate ?? null,
    releaseLabel: body.releaseLabel ?? null,
    reminderType: body.reminderType ?? 'upcoming_premiere',
    lastKnownEpisode: body.lastKnownEpisode ?? null,
    accessToken: req.accessToken ?? null,
  });
  res.json(saved);
});

notificationsRouter.delete('/reminders/:slug', optionalAuth, async (req, res) => {
  const result = await deleteTitleReminder({
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    titleSlug: req.params.slug,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

notificationsRouter.get('/push-config', optionalAuth, (_req, res) => {
  res.json(getPushDeliveryStatus());
});

notificationsRouter.post('/push-subscription', requireAuth, async (req, res) => {
  const body = req.body || {};
  const saved = await upsertPushSubscription({
    userId: req.user.id,
    endpoint: body.endpoint,
    keys: body.keys,
    deviceLabel: body.deviceLabel ?? null,
    userAgent: req.get('user-agent') ?? null,
    accessToken: req.accessToken ?? null,
  });
  res.json(saved);
});

notificationsRouter.delete('/push-subscription', requireAuth, async (req, res) => {
  const endpoint =
    typeof req.body?.endpoint === 'string'
      ? req.body.endpoint
      : typeof req.query?.endpoint === 'string'
        ? req.query.endpoint
        : '';
  const result = await deletePushSubscription({
    userId: req.user.id,
    endpoint,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

notificationsRouter.post('/sync-alerts', optionalAuth, async (req, res) => {
  const result = await syncTitleReminderAlerts({
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

notificationsRouter.get('/', optionalAuth, async (req, res) => {
  const limit = req.query.limit !== undefined ? Number.parseInt(String(req.query.limit), 10) : 30;
  const payload = await listNotifications({
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    limit,
    accessToken: req.accessToken ?? null,
  });
  res.json(payload);
});

notificationsRouter.patch('/:id/read', optionalAuth, async (req, res) => {
  const payload = await markNotificationRead({
    notificationId: req.params.id,
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    accessToken: req.accessToken ?? null,
  });
  res.json(payload);
});

notificationsRouter.post('/read-all', optionalAuth, async (req, res) => {
  const payload = await markAllNotificationsRead({
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    accessToken: req.accessToken ?? null,
  });
  res.json(payload);
});

notificationsRouter.post('/admin/broadcast', requireAuth, async (req, res) => {
  if (req.user?.role !== 'admin') {
    throw new HttpError(403, 'Admin role required', 'Forbidden');
  }
  const body = req.body || {};
  const created = await broadcastAdminNotification({
    category: body.category || 'system',
    title: body.title,
    body: body.body,
    actionUrl: body.actionUrl ?? null,
  });
  res.status(201).json(created);
});

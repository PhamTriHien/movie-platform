import { Router } from 'express';
import {
  listUserDevices,
  registerUserDevice,
  revokeUserDevice,
} from './devices.service.js';
import { requireAuth } from './supabase-auth.middleware.js';

export const devicesRouter = Router();

devicesRouter.post('/register', requireAuth, async (req, res) => {
  const body = req.body || {};
  const device = await registerUserDevice({
    userId: req.user.id,
    deviceFingerprint: body.deviceFingerprint,
    platform: body.platform,
    deviceName: body.deviceName,
    accessToken: req.accessToken ?? null,
  });
  res.json(device);
});

devicesRouter.get('/', requireAuth, async (req, res) => {
  const devices = await listUserDevices(req.user.id, {
    accessToken: req.accessToken ?? null,
  });
  res.json(devices);
});

devicesRouter.delete('/:deviceId', requireAuth, async (req, res) => {
  const result = await revokeUserDevice({
    userId: req.user.id,
    deviceId: req.params.deviceId,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

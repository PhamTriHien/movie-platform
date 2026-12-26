import { Router } from 'express';
import {
  createDevicePlaybackHandoff,
  listOnlineUserDevices,
  listUserDevices,
  registerUserDevice,
  revokeUserDevice,
  sendDeviceRemoteCommand,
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

devicesRouter.get('/online', requireAuth, async (req, res) => {
  const result = await listOnlineUserDevices(req.user.id, {
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

devicesRouter.post('/handoff', requireAuth, async (req, res) => {
  const body = req.body || {};
  const result = await createDevicePlaybackHandoff({
    userId: req.user.id,
    accessToken: req.accessToken ?? null,
    targetDeviceId: body.targetDeviceId,
    titleSlug: body.titleSlug,
    titleName: body.titleName,
    episodeId: body.episodeId,
    episodeLabel: body.episodeLabel,
    sourceId: body.sourceId,
    positionSeconds: body.positionSeconds,
    durationSeconds: body.durationSeconds,
    isPlaying: body.isPlaying,
    playbackSpeed: body.playbackSpeed,
    subtitleLanguage: body.subtitleLanguage,
    aiDubVoice: body.aiDubVoice,
    senderDeviceId: body.senderDeviceId,
    senderDeviceName: body.senderDeviceName,
  });
  res.json(result);
});

devicesRouter.post('/:deviceId/remote-command', requireAuth, async (req, res) => {
  const body = req.body || {};
  const result = await sendDeviceRemoteCommand({
    userId: req.user.id,
    accessToken: req.accessToken ?? null,
    deviceId: req.params.deviceId,
    command: body.command,
    value: body.value,
    senderDeviceId: body.senderDeviceId,
    senderDeviceName: body.senderDeviceName,
  });
  res.json(result);
});

devicesRouter.delete('/:deviceId', requireAuth, async (req, res) => {
  const result = await revokeUserDevice({
    userId: req.user.id,
    deviceId: req.params.deviceId,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

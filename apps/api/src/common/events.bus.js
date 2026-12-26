import crypto from 'node:crypto';
import Redis from 'ioredis';
import { env } from '../config/env.js';

const MAX_CONNECTIONS_PER_USER = 5;
const KEEPALIVE_INTERVAL_MS = 25_000;
const MAX_HISTORY_PER_USER = 50;
const MAX_HISTORY_USERS = 2000;
const SSE_REDIS_CHANNEL_PREFIX = 'sse:user:';
const SSE_SYSTEM_BROADCAST_CHANNEL = 'sse:system:broadcast';
const SSE_PRESENCE_REDIS_PREFIX = 'sse:presence:';
const SSE_PRESENCE_TTL_SECONDS = 90;
const MAX_PLAYBACK_STATE_USERS = 2000;
const INSTANCE_ID = crypto.randomUUID();
const CONTROL_DISCONNECT_DEVICE = '__disconnect_device';
const CONTROL_SYSTEM_BROADCAST = '__system_broadcast';

const streamsByUser = new Map();
const eventHistoryByUser = new Map();
const playbackStateByUser = new Map();
const subscribedRedisChannels = new Set();
const attachedSubClients = new WeakSet();

let nextEventId = Date.now() * 1000;
let redisPubClient = null;
let redisSubClient = null;
let testRedisPubSub = null;

function sanitizeEventType(eventType) {
  const clean = String(eventType || 'message').replace(/[\r\n]+/g, ' ').trim();
  return clean || 'message';
}

function sanitizeMetaString(value, maxLength) {
  if (typeof value !== 'string') {
    return null;
  }
  const clean = value.replace(/[\r\n\u0000-\u001f\u007f]+/g, ' ').trim();
  if (!clean) {
    return null;
  }
  return clean.slice(0, maxLength);
}

function parseLastEventId(raw) {
  if (raw === undefined || raw === null || raw === '') {
    return null;
  }
  const parsed = Number.parseInt(String(raw).trim(), 10);
  if (!Number.isSafeInteger(parsed) || parsed <= 0) {
    return null;
  }
  return parsed;
}

function formatSseFrame(eventType, payload, eventId = null) {
  const safeType = sanitizeEventType(eventType);
  const serialized = JSON.stringify(payload ?? {});
  if (Number.isSafeInteger(eventId) && eventId > 0) {
    return `id: ${eventId}\nevent: ${safeType}\ndata: ${serialized}\n\n`;
  }
  return `event: ${safeType}\ndata: ${serialized}\n\n`;
}

function writeFrameSafe(record, frame) {
  const { res } = record;
  if (!res || res.writableEnded || res.destroyed) {
    record.unsubscribe();
    return false;
  }
  try {
    res.write(frame);
    record.lastSeenAt = new Date().toISOString();
    return true;
  } catch {
    record.unsubscribe();
    return false;
  }
}

function normalizeExcludeDeviceIds(options) {
  if (!options) {
    return null;
  }
  const list = Array.isArray(options)
    ? options
    : [
        ...(options.excludeDeviceId ? [options.excludeDeviceId] : []),
        ...(Array.isArray(options.excludeDeviceIds) ? options.excludeDeviceIds : []),
      ];
  const unique = [];
  const seen = new Set();
  for (const item of list) {
    const clean = sanitizeMetaString(item, 128);
    if (clean && !seen.has(clean)) {
      seen.add(clean);
      unique.push(clean);
    }
  }
  return unique.length > 0 ? unique : null;
}

function recordUserHistoryEvent(
  userId,
  eventType,
  payload,
  targetDeviceId = null,
  excludeDeviceIds = null
) {
  const floorId = Date.now() * 1000;
  nextEventId = nextEventId >= floorId ? nextEventId + 1 : floorId;
  const id = nextEventId;
  const safeType = sanitizeEventType(eventType);

  let history = eventHistoryByUser.get(userId);
  if (history) {
    eventHistoryByUser.delete(userId);
    eventHistoryByUser.set(userId, history);
  } else {
    while (eventHistoryByUser.size >= MAX_HISTORY_USERS) {
      const oldestUser = eventHistoryByUser.keys().next().value;
      if (oldestUser === undefined) break;
      eventHistoryByUser.delete(oldestUser);
    }
    history = [];
    eventHistoryByUser.set(userId, history);
  }

  history.push({
    id,
    eventType: safeType,
    payload: payload ?? {},
    targetDeviceId: targetDeviceId || null,
    excludeDeviceIds: excludeDeviceIds && excludeDeviceIds.length > 0 ? excludeDeviceIds : null,
    createdAtMs: Date.now(),
  });
  while (history.length > MAX_HISTORY_PER_USER) {
    history.shift();
  }
  return id;
}

function getRedisChannel(userId) {
  return `${SSE_REDIS_CHANNEL_PREFIX}${userId}`;
}

function getPresenceRedisKey(userId) {
  return `${SSE_PRESENCE_REDIS_PREFIX}${userId}`;
}

function getPresenceConnField(deviceId) {
  return `conn:${INSTANCE_ID}:${deviceId}`;
}

function getPresencePlaybackField(deviceId) {
  return `playback:${deviceId}`;
}

function normalizePlaybackState(state) {
  if (state === null || !state || typeof state !== 'object') {
    return null;
  }
  const rawPos = Number(state.positionSeconds);
  const positionSeconds =
    Number.isFinite(rawPos) && rawPos >= 0 ? Math.round(rawPos * 1000) / 1000 : 0;

  let durationSeconds = null;
  if (state.durationSeconds !== undefined && state.durationSeconds !== null) {
    const rawDur = Number(state.durationSeconds);
    if (Number.isFinite(rawDur) && rawDur >= 0) {
      durationSeconds = Math.round(rawDur * 1000) / 1000;
    }
  }

  let volume = null;
  if (state.volume !== undefined && state.volume !== null) {
    const rawVol = Number(state.volume);
    if (Number.isFinite(rawVol) && rawVol >= 0 && rawVol <= 100) {
      volume = Math.round(rawVol * 1000) / 1000;
    }
  }

  let updatedAt = new Date().toISOString();
  if (typeof state.updatedAt === 'string' && !Number.isNaN(Date.parse(state.updatedAt))) {
    updatedAt = new Date(state.updatedAt).toISOString();
  }

  return {
    titleSlug: sanitizeMetaString(state.titleSlug, 200),
    titleName: sanitizeMetaString(state.titleName, 200),
    episodeId: sanitizeMetaString(state.episodeId, 128),
    episodeLabel: sanitizeMetaString(state.episodeLabel, 120),
    positionSeconds,
    durationSeconds,
    isPlaying: Boolean(state.isPlaying),
    volume,
    updatedAt,
  };
}

function setLocalDevicePlaybackState(userId, deviceId, normalizedState) {
  if (normalizedState === null) {
    const userMap = playbackStateByUser.get(userId);
    if (userMap) {
      userMap.delete(deviceId);
      if (userMap.size === 0) {
        playbackStateByUser.delete(userId);
      }
    }
    return;
  }

  let userMap = playbackStateByUser.get(userId);
  if (userMap) {
    playbackStateByUser.delete(userId);
    playbackStateByUser.set(userId, userMap);
  } else {
    while (playbackStateByUser.size >= MAX_PLAYBACK_STATE_USERS) {
      const oldestUser = playbackStateByUser.keys().next().value;
      if (oldestUser === undefined) break;
      playbackStateByUser.delete(oldestUser);
    }
    userMap = new Map();
    playbackStateByUser.set(userId, userMap);
  }
  userMap.set(deviceId, normalizedState);
}

function getLocalDeviceSummary(userId, deviceId) {
  const userStreams = streamsByUser.get(userId);
  if (!userStreams || userStreams.size === 0) {
    return null;
  }
  let summary = null;
  for (const record of userStreams) {
    if (record.deviceId !== deviceId) {
      continue;
    }
    if (!summary) {
      summary = {
        deviceId: record.deviceId,
        deviceName: record.deviceName,
        platform: record.platform,
        connectedAt: record.connectedAt,
        lastSeenAt: record.lastSeenAt,
        connectionCount: 1,
        playbackState: getDevicePlaybackState(userId, deviceId),
      };
    } else {
      summary.connectionCount += 1;
      if (record.deviceName) summary.deviceName = record.deviceName;
      if (record.platform) summary.platform = record.platform;
      if (record.connectedAt < summary.connectedAt) summary.connectedAt = record.connectedAt;
      if (record.lastSeenAt > summary.lastSeenAt) summary.lastSeenAt = record.lastSeenAt;
    }
  }
  return summary;
}

function syncDevicePresenceToRedis(userId, deviceId) {
  if (!userId || !deviceId) {
    return;
  }
  const clients = ensureRedisPubSub();
  const pub = clients?.pub;
  if (!pub) {
    return;
  }
  const key = getPresenceRedisKey(userId);
  const connField = getPresenceConnField(deviceId);
  const summary = getLocalDeviceSummary(userId, deviceId);
  if (summary) {
    if (typeof pub.hset !== 'function') {
      return;
    }
    const payload = JSON.stringify({
      kind: 'connection',
      instanceId: INSTANCE_ID,
      ...summary,
      expiresAtMs: Date.now() + SSE_PRESENCE_TTL_SECONDS * 1000,
    });
    Promise.resolve(pub.hset(key, connField, payload)).catch(() => {});
    if (typeof pub.expire === 'function') {
      Promise.resolve(pub.expire(key, SSE_PRESENCE_TTL_SECONDS)).catch(() => {});
    }
    return;
  }
  if (typeof pub.hdel === 'function') {
    const pbField = getPresencePlaybackField(deviceId);
    const suffix = `:${deviceId}`;
    Promise.resolve(pub.hdel(key, connField))
      .then(async () => {
        if (typeof pub.hgetall === 'function') {
          const remaining = await pub.hgetall(key);
          const nowMs = Date.now();
          const hasOtherLiveConn = Object.entries(remaining || {}).some(([field, rawVal]) => {
            if (!field.startsWith('conn:') || !field.endsWith(suffix)) {
              return false;
            }
            try {
              const parsed = JSON.parse(String(rawVal));
              const expiresAtMs = Number(parsed?.expiresAtMs || 0);
              return !(expiresAtMs > 0 && expiresAtMs <= nowMs);
            } catch {
              return false;
            }
          });
          if (!hasOtherLiveConn) {
            await pub.hdel(key, pbField);
          }
          return;
        }
        if (typeof pub.hkeys === 'function') {
          const fields = await pub.hkeys(key);
          const hasOtherConn = (Array.isArray(fields) ? fields : []).some(
            (field) => field.startsWith('conn:') && field.endsWith(suffix)
          );
          if (!hasOtherConn) {
            await pub.hdel(key, pbField);
          }
          return;
        }
        await pub.hdel(key, pbField);
      })
      .catch(() => {});
  }
}

function syncDevicePlaybackToRedis(userId, deviceId, normalizedState) {
  if (!userId || !deviceId) {
    return;
  }
  const clients = ensureRedisPubSub();
  const pub = clients?.pub;
  if (!pub) {
    return;
  }
  const key = getPresenceRedisKey(userId);
  const pbField = getPresencePlaybackField(deviceId);
  if (normalizedState === null) {
    if (typeof pub.hdel === 'function') {
      Promise.resolve(pub.hdel(key, pbField)).catch(() => {});
    }
  } else if (typeof pub.hset === 'function') {
    const payload = JSON.stringify({
      kind: 'playback',
      instanceId: INSTANCE_ID,
      deviceId,
      playbackState: normalizedState,
      expiresAtMs: Date.now() + SSE_PRESENCE_TTL_SECONDS * 1000,
    });
    Promise.resolve(pub.hset(key, pbField, payload)).catch(() => {});
    if (typeof pub.expire === 'function') {
      Promise.resolve(pub.expire(key, SSE_PRESENCE_TTL_SECONDS)).catch(() => {});
    }
  }
  if (getLocalDeviceSummary(userId, deviceId)) {
    syncDevicePresenceToRedis(userId, deviceId);
  }
}

function pickNewerPlaybackState(current, candidate) {
  if (!candidate) return current || null;
  if (!current) return candidate;
  const curMs = Date.parse(current.updatedAt || 0);
  const candMs = Date.parse(candidate.updatedAt || 0);
  return candMs >= curMs ? candidate : current;
}

function deliverLocalUserEvent(userId, eventType, payload, excludeDeviceIds = null) {
  const eventId = recordUserHistoryEvent(userId, eventType, payload, null, excludeDeviceIds);
  const userStreams = streamsByUser.get(userId);
  if (!userStreams || userStreams.size === 0) {
    return 0;
  }

  const excludeSet = excludeDeviceIds && excludeDeviceIds.length > 0 ? new Set(excludeDeviceIds) : null;
  const frame = formatSseFrame(eventType, payload, eventId);
  let delivered = 0;
  for (const record of Array.from(userStreams)) {
    if (excludeSet && record.deviceId && excludeSet.has(record.deviceId)) {
      continue;
    }
    if (writeFrameSafe(record, frame)) {
      delivered += 1;
    }
  }
  return delivered;
}

function deliverLocalDeviceEvent(userId, targetDeviceId, eventType, payload) {
  const eventId = recordUserHistoryEvent(userId, eventType, payload, targetDeviceId);
  const userStreams = streamsByUser.get(userId);
  if (!userStreams || userStreams.size === 0) {
    return 0;
  }

  const frame = formatSseFrame(eventType, payload, eventId);
  let delivered = 0;
  for (const record of Array.from(userStreams)) {
    if (record.deviceId !== targetDeviceId) {
      continue;
    }
    if (writeFrameSafe(record, frame)) {
      delivered += 1;
    }
  }
  return delivered;
}

function deliverLocalSystemBroadcast(eventType, payload) {
  if (streamsByUser.size === 0) {
    return 0;
  }

  let delivered = 0;
  for (const [userId, userStreams] of Array.from(streamsByUser.entries())) {
    const eventId = recordUserHistoryEvent(userId, eventType, payload, null);
    const frame = formatSseFrame(eventType, payload, eventId);
    for (const record of Array.from(userStreams)) {
      if (writeFrameSafe(record, frame)) {
        delivered += 1;
      }
    }
  }
  return delivered;
}

function disconnectLocalUserDeviceStreams(cleanUserId, targetIds) {
  const userStreams = streamsByUser.get(cleanUserId);
  let disconnected = 0;
  if (userStreams && userStreams.size > 0) {
    for (const record of Array.from(userStreams)) {
      if (!record.deviceId || !targetIds.has(record.deviceId)) {
        continue;
      }
      record.unsubscribe();
      if (record.res && !record.res.writableEnded && !record.res.destroyed) {
        try {
          record.res.end();
        } catch {
          // Ignore already-closed stream errors during forced disconnect
        }
      }
      disconnected += 1;
    }
  }

  for (const targetId of targetIds) {
    setLocalDevicePlaybackState(cleanUserId, targetId, null);
    syncDevicePresenceToRedis(cleanUserId, targetId);
  }

  return disconnected;
}

function handleRedisPubSubMessage(channel, rawMessage) {
  if (typeof channel !== 'string') {
    return;
  }
  const isSystemChannel = channel === SSE_SYSTEM_BROADCAST_CHANNEL;
  const isUserChannel = channel.startsWith(SSE_REDIS_CHANNEL_PREFIX);
  if (!isSystemChannel && !isUserChannel) {
    return;
  }
  let parsed;
  try {
    parsed = JSON.parse(String(rawMessage));
  } catch {
    return;
  }
  if (!parsed || typeof parsed !== 'object') {
    return;
  }
  if (parsed.instanceId === INSTANCE_ID) {
    return;
  }

  if (
    isSystemChannel ||
    parsed.control === CONTROL_SYSTEM_BROADCAST ||
    parsed.eventType === CONTROL_SYSTEM_BROADCAST
  ) {
    const innerEventType =
      typeof parsed.broadcastEventType === 'string' && parsed.broadcastEventType.trim()
        ? parsed.broadcastEventType
        : typeof parsed.payload?.eventType === 'string' && parsed.payload.eventType.trim()
          ? parsed.payload.eventType
          : 'notification';
    const innerPayload =
      parsed.broadcastEventType !== undefined
        ? parsed.payload
        : parsed.payload && typeof parsed.payload === 'object' && 'payload' in parsed.payload
          ? parsed.payload.payload
          : parsed.payload;
    deliverLocalSystemBroadcast(innerEventType, innerPayload ?? {});
    return;
  }

  const userId =
    typeof parsed.userId === 'string' && parsed.userId.trim()
      ? parsed.userId.trim()
      : channel.slice(SSE_REDIS_CHANNEL_PREFIX.length);
  if (!userId) {
    return;
  }

  if (parsed.control === CONTROL_DISCONNECT_DEVICE || parsed.eventType === CONTROL_DISCONNECT_DEVICE) {
    const rawIds = Array.isArray(parsed.payload?.deviceIds)
      ? parsed.payload.deviceIds
      : Array.isArray(parsed.deviceIds)
        ? parsed.deviceIds
        : [];
    const targetIds = new Set();
    for (const candidate of rawIds) {
      const clean = sanitizeMetaString(candidate, 128);
      if (clean) {
        targetIds.add(clean);
      }
    }
    if (targetIds.size > 0) {
      disconnectLocalUserDeviceStreams(userId, targetIds);
    }
    return;
  }

  const targetDeviceId = sanitizeMetaString(parsed.targetDeviceId, 128);
  if (targetDeviceId) {
    deliverLocalDeviceEvent(userId, targetDeviceId, parsed.eventType, parsed.payload);
  } else {
    const excludeDeviceIds = normalizeExcludeDeviceIds(parsed.excludeDeviceIds);
    deliverLocalUserEvent(userId, parsed.eventType, parsed.payload, excludeDeviceIds);
  }
}

function attachSubMessageListener(subClient) {
  if (!subClient || attachedSubClients.has(subClient)) {
    return;
  }
  attachedSubClients.add(subClient);
  subClient.on?.('message', handleRedisPubSubMessage);
}

function ensureRedisPubSub() {
  if (testRedisPubSub) {
    attachSubMessageListener(testRedisPubSub.sub);
    return testRedisPubSub;
  }
  if (!env.redisUrl) {
    return null;
  }
  if (!redisPubClient) {
    redisPubClient = new Redis(env.redisUrl, {
      lazyConnect: true,
      maxRetriesPerRequest: 2,
      enableReadyCheck: true,
    });
    redisPubClient.on('error', () => {});
  }
  if (!redisSubClient) {
    redisSubClient = new Redis(env.redisUrl, {
      lazyConnect: true,
      maxRetriesPerRequest: 2,
      enableReadyCheck: true,
    });
    redisSubClient.on('error', () => {});
    redisSubClient.on('ready', () => {
      for (const ch of subscribedRedisChannels) {
        Promise.resolve(redisSubClient.subscribe(ch)).catch(() => {});
      }
    });
    attachSubMessageListener(redisSubClient);
    if (!subscribedRedisChannels.has(SSE_SYSTEM_BROADCAST_CHANNEL)) {
      subscribedRedisChannels.add(SSE_SYSTEM_BROADCAST_CHANNEL);
      Promise.resolve(redisSubClient.subscribe(SSE_SYSTEM_BROADCAST_CHANNEL)).catch(() => {
        subscribedRedisChannels.delete(SSE_SYSTEM_BROADCAST_CHANNEL);
      });
    }
  }
  return { pub: redisPubClient, sub: redisSubClient };
}

function subscribeRedisChannel(userId) {
  const clients = ensureRedisPubSub();
  if (!clients?.sub) {
    return;
  }
  const channel = getRedisChannel(userId);
  if (subscribedRedisChannels.has(channel)) {
    return;
  }
  subscribedRedisChannels.add(channel);
  Promise.resolve(clients.sub.subscribe(channel)).catch(() => {
    subscribedRedisChannels.delete(channel);
  });
}

function unsubscribeRedisChannel(userId) {
  const channel = getRedisChannel(userId);
  if (!subscribedRedisChannels.has(channel)) {
    return;
  }
  subscribedRedisChannels.delete(channel);
  const subClient = testRedisPubSub?.sub || redisSubClient;
  if (subClient && typeof subClient.unsubscribe === 'function') {
    Promise.resolve(subClient.unsubscribe(channel)).catch(() => {});
  }
}

function publishToRedis(userId, targetDeviceId, eventType, payload, excludeDeviceIds = null) {
  const clients = ensureRedisPubSub();
  if (!clients?.pub || typeof clients.pub.publish !== 'function') {
    return;
  }
  const channel = getRedisChannel(userId);
  const envelopeObj = {
    instanceId: INSTANCE_ID,
    userId,
    targetDeviceId: targetDeviceId || null,
    eventType: sanitizeEventType(eventType),
    payload: payload ?? {},
  };
  if (excludeDeviceIds && excludeDeviceIds.length > 0) {
    envelopeObj.excludeDeviceIds = excludeDeviceIds;
  }
  const envelope = JSON.stringify(envelopeObj);
  Promise.resolve(clients.pub.publish(channel, envelope)).catch(() => {});
}

function publishSystemBroadcastToRedis(eventType, payload) {
  const clients = ensureRedisPubSub();
  if (!clients?.pub || typeof clients.pub.publish !== 'function') {
    return;
  }
  const envelope = JSON.stringify({
    instanceId: INSTANCE_ID,
    control: CONTROL_SYSTEM_BROADCAST,
    eventType: CONTROL_SYSTEM_BROADCAST,
    broadcastEventType: sanitizeEventType(eventType),
    payload: payload ?? {},
  });
  Promise.resolve(clients.pub.publish(SSE_SYSTEM_BROADCAST_CHANNEL, envelope)).catch(() => {});
}

export function _setRedisPubSubForTests(clients) {
  if (clients && (clients.pub || clients.sub)) {
    testRedisPubSub = { pub: clients.pub || null, sub: clients.sub || null };
    if (testRedisPubSub.sub) {
      attachSubMessageListener(testRedisPubSub.sub);
    }
  } else {
    testRedisPubSub = null;
  }
}

export function getSseInstanceId() {
  return INSTANCE_ID;
}

export function subscribeUserEvents(userId, res, meta = {}) {
  const cleanUserId = typeof userId === 'string' ? userId.trim() : String(userId || '').trim();
  if (!cleanUserId) {
    throw new Error('userId is required to subscribe to SSE events');
  }

  let userStreams = streamsByUser.get(cleanUserId);
  if (!userStreams) {
    userStreams = new Set();
    streamsByUser.set(cleanUserId, userStreams);
  }

  while (userStreams.size >= MAX_CONNECTIONS_PER_USER) {
    const oldest = userStreams.values().next().value;
    if (!oldest) break;
    oldest.unsubscribe();
    if (!oldest.res.writableEnded && !oldest.res.destroyed) {
      try {
        oldest.res.end();
      } catch {
        // Ignore stream close errors during oldest-connection eviction
      }
    }
  }

  if (!res.headersSent) {
    res.setHeader('Content-Type', 'text/event-stream; charset=utf-8');
    res.setHeader('Cache-Control', 'no-cache, no-transform');
    res.setHeader('Connection', 'keep-alive');
    res.setHeader('X-Accel-Buffering', 'no');
    res.flushHeaders?.();
  }

  const options = meta && typeof meta === 'object' ? meta : {};
  const deviceId = sanitizeMetaString(options.deviceId, 128);
  const deviceName = sanitizeMetaString(options.deviceName, 120);
  const rawPlatform = sanitizeMetaString(options.platform, 32);
  const platform = rawPlatform ? rawPlatform.toLowerCase() : null;
  const lastEventId = parseLastEventId(options.lastEventId);
  const nowIso = new Date().toISOString();

  let closed = false;
  let keepaliveTimer = null;

  const record = {
    userId: cleanUserId,
    deviceId,
    deviceName,
    platform,
    connectedAt: nowIso,
    lastSeenAt: nowIso,
    res,
    unsubscribe: () => {},
  };

  const unsubscribe = () => {
    if (closed) {
      return;
    }
    closed = true;
    if (keepaliveTimer) {
      clearInterval(keepaliveTimer);
      keepaliveTimer = null;
    }
    res.off?.('close', unsubscribe);
    res.off?.('error', unsubscribe);
    const activeSet = streamsByUser.get(cleanUserId);
    if (activeSet) {
      activeSet.delete(record);
      if (activeSet.size === 0) {
        streamsByUser.delete(cleanUserId);
        unsubscribeRedisChannel(cleanUserId);
      }
    }
    if (deviceId) {
      if (!getLocalDeviceSummary(cleanUserId, deviceId)) {
        setLocalDevicePlaybackState(cleanUserId, deviceId, null);
      }
      syncDevicePresenceToRedis(cleanUserId, deviceId);
    }
  };

  record.unsubscribe = unsubscribe;
  userStreams.add(record);
  if (userStreams.size === 1) {
    subscribeRedisChannel(cleanUserId);
  }
  if (deviceId) {
    syncDevicePresenceToRedis(cleanUserId, deviceId);
  }

  res.on?.('close', unsubscribe);
  res.on?.('error', unsubscribe);

  keepaliveTimer = setInterval(() => {
    if (writeFrameSafe(record, ': ping\n\n') && deviceId) {
      syncDevicePresenceToRedis(cleanUserId, deviceId);
    }
  }, KEEPALIVE_INTERVAL_MS);
  keepaliveTimer.unref?.();

  writeFrameSafe(record, 'event: connected\ndata: {"ok":true}\n\n');

  if (lastEventId !== null) {
    const history = eventHistoryByUser.get(cleanUserId);
    if (Array.isArray(history) && history.length > 0) {
      for (const entry of history) {
        if (entry.id <= lastEventId) {
          continue;
        }
        if (entry.targetDeviceId && entry.targetDeviceId !== record.deviceId) {
          continue;
        }
        if (
          entry.excludeDeviceIds &&
          record.deviceId &&
          entry.excludeDeviceIds.includes(record.deviceId)
        ) {
          continue;
        }
        if (!writeFrameSafe(record, formatSseFrame(entry.eventType, entry.payload, entry.id))) {
          break;
        }
      }
    }
  }

  return unsubscribe;
}

export function updateDevicePlaybackState(userId, deviceId, state) {
  const cleanUserId = typeof userId === 'string' ? userId.trim() : String(userId || '').trim();
  const cleanDeviceId = sanitizeMetaString(deviceId, 128);
  if (!cleanUserId || !cleanDeviceId) {
    return null;
  }
  const normalized = normalizePlaybackState(state);
  setLocalDevicePlaybackState(cleanUserId, cleanDeviceId, normalized);
  const userStreams = streamsByUser.get(cleanUserId);
  if (userStreams) {
    const nowIso = normalized?.updatedAt || new Date().toISOString();
    for (const record of userStreams) {
      if (record.deviceId === cleanDeviceId) {
        record.lastSeenAt = nowIso;
      }
    }
  }
  syncDevicePlaybackToRedis(cleanUserId, cleanDeviceId, normalized);
  return normalized;
}

export function getDevicePlaybackState(userId, deviceId) {
  const cleanUserId = typeof userId === 'string' ? userId.trim() : String(userId || '').trim();
  const cleanDeviceId = sanitizeMetaString(deviceId, 128);
  if (!cleanUserId || !cleanDeviceId) {
    return null;
  }
  const state = playbackStateByUser.get(cleanUserId)?.get(cleanDeviceId);
  return state ? { ...state } : null;
}

export function publishUserEvent(userId, eventType, payload, options = null) {
  const cleanUserId = typeof userId === 'string' ? userId.trim() : String(userId || '').trim();
  if (!cleanUserId) {
    return 0;
  }
  const excludeDeviceIds = normalizeExcludeDeviceIds(options);
  const delivered = deliverLocalUserEvent(cleanUserId, eventType, payload, excludeDeviceIds);
  publishToRedis(cleanUserId, null, eventType, payload, excludeDeviceIds);
  return delivered;
}

export function publishDeviceEvent(userId, targetDeviceId, eventType, payload) {
  const cleanUserId = typeof userId === 'string' ? userId.trim() : String(userId || '').trim();
  const cleanTargetDeviceId = sanitizeMetaString(targetDeviceId, 128);
  if (!cleanUserId || !cleanTargetDeviceId) {
    return { delivered: 0 };
  }
  const delivered = deliverLocalDeviceEvent(cleanUserId, cleanTargetDeviceId, eventType, payload);
  publishToRedis(cleanUserId, cleanTargetDeviceId, eventType, payload);
  return { delivered };
}

export function disconnectUserDeviceStreams(userId, deviceIds) {
  const cleanUserId = typeof userId === 'string' ? userId.trim() : String(userId || '').trim();
  if (!cleanUserId) {
    return { disconnected: 0 };
  }
  const rawList = Array.isArray(deviceIds) ? deviceIds : [deviceIds];
  const targetIds = new Set();
  for (const candidate of rawList) {
    const clean = sanitizeMetaString(candidate, 128);
    if (clean) {
      targetIds.add(clean);
    }
  }
  if (targetIds.size === 0) {
    return { disconnected: 0 };
  }

  const disconnected = disconnectLocalUserDeviceStreams(cleanUserId, targetIds);
  publishToRedis(cleanUserId, null, CONTROL_DISCONNECT_DEVICE, {
    deviceIds: Array.from(targetIds),
  });
  return { disconnected };
}

export function listOnlineDevices(userId) {
  const cleanUserId = typeof userId === 'string' ? userId.trim() : String(userId || '').trim();
  if (!cleanUserId) {
    return [];
  }
  const userStreams = streamsByUser.get(cleanUserId);
  if (!userStreams || userStreams.size === 0) {
    return [];
  }

  const byDevice = new Map();
  for (const record of userStreams) {
    if (!record.deviceId) {
      continue;
    }
    const existing = byDevice.get(record.deviceId);
    if (!existing) {
      byDevice.set(record.deviceId, {
        deviceId: record.deviceId,
        deviceName: record.deviceName,
        platform: record.platform,
        connectedAt: record.connectedAt,
        lastSeenAt: record.lastSeenAt,
        connectionCount: 1,
        playbackState: getDevicePlaybackState(cleanUserId, record.deviceId),
      });
    } else {
      existing.connectionCount += 1;
      if (record.deviceName) {
        existing.deviceName = record.deviceName;
      }
      if (record.platform) {
        existing.platform = record.platform;
      }
      if (record.connectedAt < existing.connectedAt) {
        existing.connectedAt = record.connectedAt;
      }
      if (record.lastSeenAt > existing.lastSeenAt) {
        existing.lastSeenAt = record.lastSeenAt;
      }
    }
  }
  return Array.from(byDevice.values());
}

export async function listOnlineDevicesAsync(userId) {
  const cleanUserId = typeof userId === 'string' ? userId.trim() : String(userId || '').trim();
  if (!cleanUserId) {
    return [];
  }

  const byDevice = new Map();
  for (const local of listOnlineDevices(cleanUserId)) {
    byDevice.set(local.deviceId, { ...local });
  }

  const clients = ensureRedisPubSub();
  const pub = clients?.pub;
  if (!pub || typeof pub.hgetall !== 'function') {
    return Array.from(byDevice.values());
  }

  const presenceKey = getPresenceRedisKey(cleanUserId);
  let rawHash = null;
  try {
    rawHash = await pub.hgetall(presenceKey);
  } catch {
    return Array.from(byDevice.values());
  }
  if (!rawHash || typeof rawHash !== 'object') {
    return Array.from(byDevice.values());
  }

  const nowMs = Date.now();
  const staleFields = [];
  const remotePlaybackByDevice = new Map();

  for (const [field, rawVal] of Object.entries(rawHash)) {
    let parsed;
    try {
      parsed = JSON.parse(String(rawVal));
    } catch {
      staleFields.push(field);
      continue;
    }
    if (!parsed || typeof parsed !== 'object') {
      staleFields.push(field);
      continue;
    }
    const expiresAtMs = Number(parsed.expiresAtMs || 0);
    if (expiresAtMs > 0 && expiresAtMs <= nowMs) {
      staleFields.push(field);
      continue;
    }
    const deviceId = sanitizeMetaString(parsed.deviceId, 128);
    if (!deviceId) {
      staleFields.push(field);
      continue;
    }

    if (parsed.kind === 'playback') {
      const norm = normalizePlaybackState(parsed.playbackState);
      if (norm) {
        remotePlaybackByDevice.set(
          deviceId,
          pickNewerPlaybackState(remotePlaybackByDevice.get(deviceId), norm)
        );
      }
      continue;
    }

    if (parsed.kind !== 'connection' || parsed.instanceId === INSTANCE_ID) {
      continue;
    }

    const remotePlayback = normalizePlaybackState(parsed.playbackState);
    const connCount =
      Number.isInteger(parsed.connectionCount) && parsed.connectionCount > 0
        ? parsed.connectionCount
        : 1;
    const existing = byDevice.get(deviceId);
    if (!existing) {
      byDevice.set(deviceId, {
        deviceId,
        deviceName: sanitizeMetaString(parsed.deviceName, 120),
        platform: sanitizeMetaString(parsed.platform, 32),
        connectedAt: typeof parsed.connectedAt === 'string' ? parsed.connectedAt : null,
        lastSeenAt: typeof parsed.lastSeenAt === 'string' ? parsed.lastSeenAt : null,
        connectionCount: connCount,
        playbackState: pickNewerPlaybackState(
          getDevicePlaybackState(cleanUserId, deviceId),
          remotePlayback
        ),
      });
    } else {
      existing.connectionCount += connCount;
      if (!existing.deviceName && parsed.deviceName) {
        existing.deviceName = sanitizeMetaString(parsed.deviceName, 120);
      }
      if (!existing.platform && parsed.platform) {
        existing.platform = sanitizeMetaString(parsed.platform, 32);
      }
      if (parsed.connectedAt && (!existing.connectedAt || parsed.connectedAt < existing.connectedAt)) {
        existing.connectedAt = parsed.connectedAt;
      }
      if (parsed.lastSeenAt && (!existing.lastSeenAt || parsed.lastSeenAt > existing.lastSeenAt)) {
        existing.lastSeenAt = parsed.lastSeenAt;
      }
      existing.playbackState = pickNewerPlaybackState(existing.playbackState, remotePlayback);
    }
  }

  for (const [deviceId, playback] of remotePlaybackByDevice.entries()) {
    const existing = byDevice.get(deviceId);
    if (existing) {
      existing.playbackState = pickNewerPlaybackState(existing.playbackState, playback);
    }
  }

  if (staleFields.length > 0 && typeof pub.hdel === 'function') {
    Promise.resolve(pub.hdel(presenceKey, ...staleFields)).catch(() => {});
  }

  return Array.from(byDevice.values());
}

export function broadcastSystemEvent(eventType, payload) {
  const delivered = deliverLocalSystemBroadcast(eventType, payload);
  publishSystemBroadcastToRedis(eventType, payload);
  return delivered;
}

export function getActiveSseStats() {
  let activeConnections = 0;
  for (const userStreams of streamsByUser.values()) {
    activeConnections += userStreams.size;
  }
  return {
    activeUsers: streamsByUser.size,
    activeConnections,
  };
}

export const getSseStats = getActiveSseStats;

export async function closeAllSseConnections() {
  const allRecords = [];
  for (const userStreams of streamsByUser.values()) {
    for (const record of userStreams) {
      allRecords.push(record);
    }
  }
  for (const record of allRecords) {
    record.unsubscribe();
    if (record.res && !record.res.writableEnded && !record.res.destroyed) {
      try {
        record.res.end();
      } catch {
        // Ignore already-closed socket errors during shutdown
      }
    }
  }
  streamsByUser.clear();
  eventHistoryByUser.clear();
  playbackStateByUser.clear();
  nextEventId = Math.max(nextEventId, Date.now() * 1000);

  const activeChannels = Array.from(subscribedRedisChannels);
  subscribedRedisChannels.clear();

  const closeTasks = [];

  if (testRedisPubSub?.sub) {
    const testSub = testRedisPubSub.sub;
    closeTasks.push(
      (async () => {
        if (activeChannels.length > 0 && typeof testSub.unsubscribe === 'function') {
          await Promise.resolve(testSub.unsubscribe(...activeChannels)).catch(() => {});
        }
        if (typeof testSub.quit === 'function') {
          await Promise.resolve(testSub.quit()).catch(() => {
            try {
              testSub.disconnect?.();
            } catch {
              // Ignore already-disconnected client
            }
          });
        }
      })()
    );
  }

  if (testRedisPubSub?.pub && typeof testRedisPubSub.pub.quit === 'function') {
    const testPub = testRedisPubSub.pub;
    closeTasks.push(
      Promise.resolve(testPub.quit()).catch(() => {
        try {
          testPub.disconnect?.();
        } catch {
          // Ignore already-disconnected client
        }
      })
    );
  }

  if (redisSubClient) {
    const activeSub = redisSubClient;
    redisSubClient = null;
    closeTasks.push(
      (async () => {
        if (activeChannels.length > 0 && typeof activeSub.unsubscribe === 'function') {
          await Promise.resolve(activeSub.unsubscribe(...activeChannels)).catch(() => {});
        }
        try {
          if (typeof activeSub.quit === 'function') {
            await activeSub.quit();
          }
        } catch {
          try {
            activeSub.disconnect?.();
          } catch {
            // Ignore already-disconnected client
          }
        }
      })()
    );
  }

  if (redisPubClient) {
    const activePub = redisPubClient;
    redisPubClient = null;
    closeTasks.push(
      (async () => {
        try {
          if (typeof activePub.quit === 'function') {
            await activePub.quit();
          }
        } catch {
          try {
            activePub.disconnect?.();
          } catch {
            // Ignore already-disconnected client
          }
        }
      })()
    );
  }

  if (closeTasks.length > 0) {
    await Promise.allSettled(closeTasks);
  }
}

export const closeAllEventStreams = closeAllSseConnections;

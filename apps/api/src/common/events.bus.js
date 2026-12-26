import crypto from 'node:crypto';
import Redis from 'ioredis';
import { env } from '../config/env.js';

const MAX_CONNECTIONS_PER_USER = 5;
const KEEPALIVE_INTERVAL_MS = 25_000;
const MAX_HISTORY_PER_USER = 50;
const MAX_HISTORY_USERS = 2000;
const SSE_REDIS_CHANNEL_PREFIX = 'sse:user:';
const INSTANCE_ID = crypto.randomUUID();

const streamsByUser = new Map();
const eventHistoryByUser = new Map();
const subscribedRedisChannels = new Set();
const attachedSubClients = new WeakSet();

let nextEventId = 0;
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

function recordUserHistoryEvent(userId, eventType, payload, targetDeviceId = null) {
  nextEventId += 1;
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

function deliverLocalUserEvent(userId, eventType, payload) {
  const eventId = recordUserHistoryEvent(userId, eventType, payload, null);
  const userStreams = streamsByUser.get(userId);
  if (!userStreams || userStreams.size === 0) {
    return 0;
  }

  const frame = formatSseFrame(eventType, payload, eventId);
  let delivered = 0;
  for (const record of Array.from(userStreams)) {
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

function handleRedisPubSubMessage(channel, rawMessage) {
  if (typeof channel !== 'string' || !channel.startsWith(SSE_REDIS_CHANNEL_PREFIX)) {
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
  const userId =
    typeof parsed.userId === 'string' && parsed.userId.trim()
      ? parsed.userId.trim()
      : channel.slice(SSE_REDIS_CHANNEL_PREFIX.length);
  if (!userId) {
    return;
  }
  const targetDeviceId = sanitizeMetaString(parsed.targetDeviceId, 128);
  if (targetDeviceId) {
    deliverLocalDeviceEvent(userId, targetDeviceId, parsed.eventType, parsed.payload);
  } else {
    deliverLocalUserEvent(userId, parsed.eventType, parsed.payload);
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
    attachSubMessageListener(redisSubClient);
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

function publishToRedis(userId, targetDeviceId, eventType, payload) {
  const clients = ensureRedisPubSub();
  if (!clients?.pub || typeof clients.pub.publish !== 'function') {
    return;
  }
  const channel = getRedisChannel(userId);
  const envelope = JSON.stringify({
    instanceId: INSTANCE_ID,
    userId,
    targetDeviceId: targetDeviceId || null,
    eventType: sanitizeEventType(eventType),
    payload: payload ?? {},
  });
  Promise.resolve(clients.pub.publish(channel, envelope)).catch(() => {});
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
  };

  record.unsubscribe = unsubscribe;
  userStreams.add(record);
  if (userStreams.size === 1) {
    subscribeRedisChannel(cleanUserId);
  }

  res.on?.('close', unsubscribe);
  res.on?.('error', unsubscribe);

  keepaliveTimer = setInterval(() => {
    writeFrameSafe(record, ': ping\n\n');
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
        if (!writeFrameSafe(record, formatSseFrame(entry.eventType, entry.payload, entry.id))) {
          break;
        }
      }
    }
  }

  return unsubscribe;
}

export function publishUserEvent(userId, eventType, payload) {
  const cleanUserId = typeof userId === 'string' ? userId.trim() : String(userId || '').trim();
  if (!cleanUserId) {
    return 0;
  }
  const delivered = deliverLocalUserEvent(cleanUserId, eventType, payload);
  publishToRedis(cleanUserId, null, eventType, payload);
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

  const userStreams = streamsByUser.get(cleanUserId);
  if (!userStreams || userStreams.size === 0) {
    return { disconnected: 0 };
  }

  let disconnected = 0;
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

export function broadcastSystemEvent(eventType, payload) {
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
  nextEventId = 0;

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

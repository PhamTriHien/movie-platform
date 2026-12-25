import Redis from 'ioredis';
import { env } from '../config/env.js';

let redisClient = null;
let connectPromise = null;

const SESSION_LEASE_PREFIX = 'playback:session:';

const ACQUIRE_LEASE_LUA = `
local zkey = KEYS[1]
local skey = KEYS[2]
local dkey = KEYS[3]
local nowMs = tonumber(ARGV[1])
local expMs = tonumber(ARGV[2])
local sessionId = ARGV[3]
local maxStreams = tonumber(ARGV[4])
local ttlMs = tonumber(ARGV[5])
local payload = ARGV[6]
local deviceId = ARGV[7]
local sessionPrefix = ARGV[8]

redis.call('ZREMRANGEBYSCORE', zkey, '-inf', nowMs)
if deviceId and deviceId ~= '' then
  local prevSessionId = redis.call('HGET', dkey, deviceId)
  if prevSessionId and prevSessionId ~= sessionId then
    redis.call('ZREM', zkey, prevSessionId)
    redis.call('DEL', sessionPrefix .. prevSessionId)
  end
end
local existing = redis.call('ZSCORE', zkey, sessionId)
local activeCount = redis.call('ZCARD', zkey)
if not existing and activeCount >= maxStreams then
  return {0, activeCount}
end
redis.call('ZADD', zkey, expMs, sessionId)
redis.call('PEXPIRE', zkey, ttlMs)
redis.call('SET', skey, payload, 'PX', ttlMs)
if deviceId and deviceId ~= '' then
  redis.call('HSET', dkey, deviceId, sessionId)
  redis.call('PEXPIRE', dkey, ttlMs)
end
return {1, redis.call('ZCARD', zkey)}
`;

const RELEASE_DEVICE_LEASE_LUA = `
local zkey = KEYS[1]
local dkey = KEYS[2]
local deviceId = ARGV[1]
local sessionPrefix = ARGV[2]

local prevSessionId = redis.call('HGET', dkey, deviceId)
if not prevSessionId then
  return 0
end
redis.call('HDEL', dkey, deviceId)
redis.call('ZREM', zkey, prevSessionId)
redis.call('DEL', sessionPrefix .. prevSessionId)
return 1
`;

const INCREMENT_RATE_LIMIT_LUA = `
local count = redis.call('INCR', KEYS[1])
local windowMs = tonumber(ARGV[1])
if count == 1 then
  redis.call('PEXPIRE', KEYS[1], windowMs)
end
local ttl = redis.call('PTTL', KEYS[1])
if ttl < 0 then
  redis.call('PEXPIRE', KEYS[1], windowMs)
  ttl = windowMs
end
return {count, ttl}
`;

const RENEW_LEASE_LUA = `
local zkey = KEYS[1]
local skey = KEYS[2]
local nowMs = tonumber(ARGV[1])
local expMs = tonumber(ARGV[2])
local sessionId = ARGV[3]
local ttlMs = tonumber(ARGV[4])

redis.call('ZREMRANGEBYSCORE', zkey, '-inf', nowMs)
local existing = redis.call('ZSCORE', zkey, sessionId)
if not existing and redis.call('EXISTS', skey) == 0 then
  return 0
end
redis.call('ZADD', zkey, expMs, sessionId)
redis.call('PEXPIRE', zkey, ttlMs)
redis.call('PEXPIRE', skey, ttlMs)
return 1
`;

const RELEASE_LEASE_LUA = `
local zkey = KEYS[1]
local skey = KEYS[2]
local dkey = KEYS[3]
local sessionId = ARGV[1]
local deviceId = ARGV[2]

redis.call('ZREM', zkey, sessionId)
redis.call('DEL', skey)
if deviceId and deviceId ~= '' and redis.call('HGET', dkey, deviceId) == sessionId then
  redis.call('HDEL', dkey, deviceId)
end
return 1
`;

const COUNT_LEASES_LUA = `
local zkey = KEYS[1]
local nowMs = tonumber(ARGV[1])
redis.call('ZREMRANGEBYSCORE', zkey, '-inf', nowMs)
return redis.call('ZCARD', zkey)
`;

export function isConfigured() {
  return Boolean(env.redisUrl);
}

async function getClient() {
  if (!isConfigured()) {
    return null;
  }

  if (!redisClient) {
    redisClient = new Redis(env.redisUrl, {
      lazyConnect: true,
      maxRetriesPerRequest: 2,
      enableReadyCheck: true,
    });
    redisClient.on('error', (err) => {
      console.error('Redis client error:', err.message);
    });
  }

  if (redisClient.status === 'wait') {
    if (!connectPromise) {
      connectPromise = redisClient.connect().finally(() => {
        connectPromise = null;
      });
    }
    await connectPromise;
  }

  return redisClient;
}

export async function getJson(key) {
  const client = await getClient();
  if (!client) return null;
  const raw = await client.get(key);
  if (!raw) return null;
  try {
    return JSON.parse(raw);
  } catch {
    return null;
  }
}

export async function setJson(key, value, ttlSeconds) {
  const client = await getClient();
  if (!client) return false;
  const serialized = JSON.stringify(value);
  if (ttlSeconds && ttlSeconds > 0) {
    await client.set(key, serialized, 'EX', Math.ceil(ttlSeconds));
  } else {
    await client.set(key, serialized);
  }
  return true;
}

export async function hsetJson(key, field, value) {
  const client = await getClient();
  if (!client) return false;
  await client.hset(key, field, JSON.stringify(value));
  return true;
}

export async function del(key) {
  const client = await getClient();
  if (!client) return 0;
  return client.del(key);
}

export async function ping() {
  if (!isConfigured()) {
    return false;
  }
  try {
    const client = await getClient();
    if (!client) return false;
    const reply = await client.ping();
    return reply === 'PONG';
  } catch {
    return false;
  }
}

function userLeaseKey(userId) {
  return `playback:user_leases:${userId}`;
}

function userDeviceLeaseKey(userId) {
  return `playback:user_device_leases:${userId}`;
}

export function sessionLeaseKey(sessionId) {
  return `${SESSION_LEASE_PREFIX}${sessionId}`;
}

export async function incrementRateLimit({ key, windowMs }) {
  const client = await getClient();
  if (!client) return null;
  const safeWindowMs = Math.max(1000, Math.round(Number(windowMs) || 60_000));
  const [count, ttlMs] = await client.eval(
    INCREMENT_RATE_LIMIT_LUA,
    1,
    key,
    String(safeWindowMs)
  );
  return {
    count: Number(count),
    ttlMs: Math.max(0, Number(ttlMs)),
  };
}

export async function acquireLease({ userId, deviceId = '', sessionId, maxConcurrentStreams, ttlSeconds, sessionPayload }) {
  const client = await getClient();
  if (!client) return null;
  const nowMs = Date.now();
  const ttlMs = Math.max(1000, ttlSeconds * 1000);
  const expMs = nowMs + ttlMs;
  const normalizedDeviceId = typeof deviceId === 'string' ? deviceId.trim() : '';
  const [acquired, activeCount] = await client.eval(
    ACQUIRE_LEASE_LUA,
    3,
    userLeaseKey(userId),
    sessionLeaseKey(sessionId),
    userDeviceLeaseKey(userId),
    String(nowMs),
    String(expMs),
    sessionId,
    String(maxConcurrentStreams),
    String(ttlMs),
    JSON.stringify(sessionPayload),
    normalizedDeviceId,
    SESSION_LEASE_PREFIX
  );
  return {
    acquired: Number(acquired) === 1,
    activeCount: Number(activeCount),
  };
}

export async function renewLease({ userId, sessionId, ttlSeconds }) {
  const client = await getClient();
  if (!client) return null;
  const nowMs = Date.now();
  const ttlMs = Math.max(1000, ttlSeconds * 1000);
  const expMs = nowMs + ttlMs;
  const result = await client.eval(
    RENEW_LEASE_LUA,
    2,
    userLeaseKey(userId),
    sessionLeaseKey(sessionId),
    String(nowMs),
    String(expMs),
    sessionId,
    String(ttlMs)
  );
  return Number(result) === 1;
}

export async function releaseLease({ userId, sessionId, deviceId = '' }) {
  const client = await getClient();
  if (!client) return false;
  const normalizedDeviceId = typeof deviceId === 'string' ? deviceId.trim() : '';
  await client.eval(
    RELEASE_LEASE_LUA,
    3,
    userLeaseKey(userId),
    sessionLeaseKey(sessionId),
    userDeviceLeaseKey(userId),
    sessionId,
    normalizedDeviceId
  );
  return true;
}

export async function releaseDeviceLease({ userId, deviceId }) {
  const client = await getClient();
  const normalizedDeviceId = typeof deviceId === 'string' ? deviceId.trim() : '';
  if (!client || !userId || !normalizedDeviceId) return 0;
  const removed = await client.eval(
    RELEASE_DEVICE_LEASE_LUA,
    2,
    userLeaseKey(userId),
    userDeviceLeaseKey(userId),
    normalizedDeviceId,
    SESSION_LEASE_PREFIX
  );
  return Number(removed);
}

export async function countActiveLeases(userId) {
  const client = await getClient();
  if (!client) return 0;
  const count = await client.eval(
    COUNT_LEASES_LUA,
    1,
    userLeaseKey(userId),
    String(Date.now())
  );
  return Number(count);
}

export async function clearUserLeases(userId) {
  const client = await getClient();
  if (!client || !userId) return 0;
  const zkey = userLeaseKey(userId);
  const dkey = userDeviceLeaseKey(userId);
  const sessionIds = await client.zrange(zkey, 0, -1);
  if (Array.isArray(sessionIds) && sessionIds.length > 0) {
    const keys = sessionIds.map((id) => sessionLeaseKey(id));
    await client.del(...keys, zkey, dkey);
    return sessionIds.length;
  }
  await client.del(zkey, dkey);
  return 0;
}

export async function closeRedis() {
  if (redisClient) {
    const active = redisClient;
    redisClient = null;
    await active.quit();
  }
}

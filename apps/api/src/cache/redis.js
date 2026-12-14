import Redis from 'ioredis';
import { env } from '../config/env.js';

let redisClient = null;
let connectPromise = null;

const ACQUIRE_LEASE_LUA = `
local zkey = KEYS[1]
local skey = KEYS[2]
local nowMs = tonumber(ARGV[1])
local expMs = tonumber(ARGV[2])
local sessionId = ARGV[3]
local maxStreams = tonumber(ARGV[4])
local ttlMs = tonumber(ARGV[5])
local payload = ARGV[6]

redis.call('ZREMRANGEBYSCORE', zkey, '-inf', nowMs)
local existing = redis.call('ZSCORE', zkey, sessionId)
local activeCount = redis.call('ZCARD', zkey)
if not existing and activeCount >= maxStreams then
  return {0, activeCount}
end
redis.call('ZADD', zkey, expMs, sessionId)
redis.call('PEXPIRE', zkey, ttlMs)
redis.call('SET', skey, payload, 'PX', ttlMs)
return {1, redis.call('ZCARD', zkey)}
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
local sessionId = ARGV[1]

redis.call('ZREM', zkey, sessionId)
redis.call('DEL', skey)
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

export function sessionLeaseKey(sessionId) {
  return `playback:session:${sessionId}`;
}

export async function acquireLease({ userId, sessionId, maxConcurrentStreams, ttlSeconds, sessionPayload }) {
  const client = await getClient();
  if (!client) return null;
  const nowMs = Date.now();
  const ttlMs = Math.max(1000, ttlSeconds * 1000);
  const expMs = nowMs + ttlMs;
  const [acquired, activeCount] = await client.eval(
    ACQUIRE_LEASE_LUA,
    2,
    userLeaseKey(userId),
    sessionLeaseKey(sessionId),
    String(nowMs),
    String(expMs),
    sessionId,
    String(maxConcurrentStreams),
    String(ttlMs),
    JSON.stringify(sessionPayload)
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

export async function releaseLease({ userId, sessionId }) {
  const client = await getClient();
  if (!client) return false;
  await client.eval(
    RELEASE_LEASE_LUA,
    2,
    userLeaseKey(userId),
    sessionLeaseKey(sessionId),
    sessionId
  );
  return true;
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
  const sessionIds = await client.zrange(zkey, 0, -1);
  if (Array.isArray(sessionIds) && sessionIds.length > 0) {
    const keys = sessionIds.map((id) => sessionLeaseKey(id));
    await client.del(...keys, zkey);
    return sessionIds.length;
  }
  await client.del(zkey);
  return 0;
}

export async function closeRedis() {
  if (redisClient) {
    const active = redisClient;
    redisClient = null;
    await active.quit();
  }
}

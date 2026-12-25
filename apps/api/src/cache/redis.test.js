import assert from 'node:assert/strict';
import test from 'node:test';
import {
  ACQUIRE_LEASE_LUA,
  RELEASE_LEASE_LUA,
  RENEW_LEASE_LUA,
  acquireLease,
  listActiveLeases,
  releaseLease,
  renewLease,
  sessionLeaseKey,
  setRedisClientForTests,
} from './redis.js';

function createFakeLeaseRedis() {
  const zsets = new Map();
  const strings = new Map();
  const hashes = new Map();
  const ttls = new Map();
  const evalCalls = [];

  function getZset(key) {
    if (!zsets.has(key)) zsets.set(key, new Map());
    return zsets.get(key);
  }
  function getHash(key) {
    if (!hashes.has(key)) hashes.set(key, new Map());
    return hashes.get(key);
  }

  return {
    evalCalls,
    zsets,
    strings,
    hashes,
    ttls,
    async zremrangebyscore(key, _min, max) {
      const z = zsets.get(key);
      if (!z) return 0;
      const limit = Number(max);
      let removed = 0;
      for (const [member, score] of z.entries()) {
        if (score <= limit) {
          z.delete(member);
          removed += 1;
        }
      }
      return removed;
    },
    async zrange(key, start, stop) {
      const z = zsets.get(key);
      if (!z) return [];
      const sorted = Array.from(z.entries())
        .sort((a, b) => a[1] - b[1])
        .map(([member]) => member);
      const end = stop < 0 ? sorted.length + stop + 1 : stop + 1;
      return sorted.slice(start, end);
    },
    async mget(...keys) {
      return keys.map((k) => strings.get(k) ?? null);
    },
    async get(key) {
      return strings.get(key) ?? null;
    },
    async del(...keys) {
      let count = 0;
      for (const k of keys) {
        if (strings.delete(k) || zsets.delete(k) || hashes.delete(k)) {
          ttls.delete(k);
          count += 1;
        }
      }
      return count;
    },
    async eval(script, numKeys, ...rest) {
      const keys = rest.slice(0, numKeys);
      const args = rest.slice(numKeys);
      evalCalls.push({ script, numKeys, keys, args });

      if (script === ACQUIRE_LEASE_LUA) {
        assert.equal(numKeys, 3);
        const [zkey, skey, dkey] = keys;
        const [
          nowMsRaw,
          expMsRaw,
          sessionId,
          maxStreamsRaw,
          ttlMsRaw,
          payload,
          deviceId,
          sessionPrefix,
          forceTakeoverRaw,
        ] = args;
        const nowMs = Number(nowMsRaw);
        const expMs = Number(expMsRaw);
        const maxStreams = Number(maxStreamsRaw);
        const ttlMs = Number(ttlMsRaw);
        const forceTakeover = Number(forceTakeoverRaw || '0');

        await this.zremrangebyscore(zkey, '-inf', nowMs);
        const z = getZset(zkey);
        const h = getHash(dkey);

        if (deviceId) {
          const prevSessionId = h.get(deviceId);
          if (prevSessionId && prevSessionId !== sessionId) {
            z.delete(prevSessionId);
            strings.delete(`${sessionPrefix}${prevSessionId}`);
          }
        }

        const existing = z.has(sessionId);
        const activeCount = z.size;
        if (!existing && activeCount >= maxStreams) {
          if (forceTakeover === 1) {
            const toEvictCount = (activeCount - maxStreams) + 1;
            const oldest = await this.zrange(zkey, 0, toEvictCount - 1);
            for (const evictId of oldest) {
              z.delete(evictId);
              strings.delete(`${sessionPrefix}${evictId}`);
              for (const [devKey, mappedSid] of Array.from(h.entries())) {
                if (mappedSid === evictId) {
                  h.delete(devKey);
                }
              }
            }
          } else {
            return [0, activeCount];
          }
        }

        z.set(sessionId, expMs);
        ttls.set(zkey, ttlMs);
        strings.set(skey, payload);
        ttls.set(skey, ttlMs);
        if (deviceId) {
          h.set(deviceId, sessionId);
          ttls.set(dkey, ttlMs);
        }
        return [1, z.size];
      }

      if (script === RENEW_LEASE_LUA) {
        assert.equal(numKeys, 3);
        const [zkey, skey, dkey] = keys;
        const [nowMsRaw, expMsRaw, sessionId, ttlMsRaw, deviceId] = args;
        const nowMs = Number(nowMsRaw);
        const expMs = Number(expMsRaw);
        const ttlMs = Number(ttlMsRaw);

        await this.zremrangebyscore(zkey, '-inf', nowMs);
        const z = getZset(zkey);
        if (!z.has(sessionId) && !strings.has(skey)) {
          return 0;
        }
        z.set(sessionId, expMs);
        ttls.set(zkey, ttlMs);
        ttls.set(skey, ttlMs);
        if (deviceId) {
          getHash(dkey).set(deviceId, sessionId);
        }
        ttls.set(dkey, ttlMs);
        return 1;
      }

      if (script === RELEASE_LEASE_LUA) {
        assert.equal(numKeys, 3);
        const [zkey, skey, dkey] = keys;
        const [sessionId, deviceId] = args;
        getZset(zkey).delete(sessionId);
        strings.delete(skey);
        const h = getHash(dkey);
        if (deviceId && h.get(deviceId) === sessionId) {
          h.delete(deviceId);
        }
        return 1;
      }

      throw new Error('Unexpected Lua script');
    },
  };
}

test('RENEW_LEASE_LUA accepts KEYS[3] dkey and refreshes user_device_leases PEXPIRE', async () => {
  assert.match(RENEW_LEASE_LUA, /local dkey = KEYS\[3\]/);
  assert.match(RENEW_LEASE_LUA, /redis\.call\('PEXPIRE', dkey, ttlMs\)/);

  const fake = createFakeLeaseRedis();
  setRedisClientForTests(fake);
  try {
    const acquired = await acquireLease({
      userId: 'user-1',
      deviceId: 'dev-a',
      sessionId: 'sess-1',
      maxConcurrentStreams: 1,
      ttlSeconds: 120,
      sessionPayload: { sessionId: 'sess-1', userId: 'user-1', deviceId: 'dev-a' },
    });
    assert.deepEqual(acquired, { acquired: true, activeCount: 1 });

    fake.ttls.set('playback:user_device_leases:user-1', 500);

    const renewed = await renewLease({
      userId: 'user-1',
      sessionId: 'sess-1',
      deviceId: 'dev-a',
      ttlSeconds: 180,
    });
    assert.equal(renewed, true);

    const renewCall = fake.evalCalls.find((call) => call.script === RENEW_LEASE_LUA);
    assert.ok(renewCall);
    assert.equal(renewCall.numKeys, 3);
    assert.deepEqual(renewCall.keys, [
      'playback:user_leases:user-1',
      'playback:session:sess-1',
      'playback:user_device_leases:user-1',
    ]);
    assert.equal(fake.ttls.get('playback:user_device_leases:user-1'), 180000);
    assert.equal(fake.ttls.get('playback:user_leases:user-1'), 180000);
    assert.equal(fake.ttls.get('playback:session:sess-1'), 180000);
  } finally {
    setRedisClientForTests(null);
  }
});

test('ACQUIRE_LEASE_LUA enforces capacity and supports forceTakeover evicting oldest lease and device mapping', async () => {
  assert.match(ACQUIRE_LEASE_LUA, /local forceTakeover = tonumber\(ARGV\[9\] or '0'\)/);
  assert.match(ACQUIRE_LEASE_LUA, /if forceTakeover == 1 then/);

  const fake = createFakeLeaseRedis();
  setRedisClientForTests(fake);
  try {
    const first = await acquireLease({
      userId: 'user-2',
      deviceId: 'dev-1',
      sessionId: 'sess-old',
      maxConcurrentStreams: 1,
      ttlSeconds: 120,
      sessionPayload: {
        sessionId: 'sess-old',
        userId: 'user-2',
        deviceId: 'dev-1',
        deviceName: 'Living Room TV',
        episodeId: 'ep-1',
      },
    });
    assert.equal(first.acquired, true);

    const rejected = await acquireLease({
      userId: 'user-2',
      deviceId: 'dev-2',
      sessionId: 'sess-blocked',
      maxConcurrentStreams: 1,
      ttlSeconds: 120,
      sessionPayload: { sessionId: 'sess-blocked', userId: 'user-2', deviceId: 'dev-2' },
    });
    assert.deepEqual(rejected, { acquired: false, activeCount: 1 });

    const activeBefore = await listActiveLeases('user-2');
    assert.equal(activeBefore.length, 1);
    assert.equal(activeBefore[0].sessionId, 'sess-old');
    assert.equal(activeBefore[0].deviceName, 'Living Room TV');

    const takenOver = await acquireLease({
      userId: 'user-2',
      deviceId: 'dev-2',
      sessionId: 'sess-new',
      maxConcurrentStreams: 1,
      ttlSeconds: 120,
      forceTakeover: true,
      sessionPayload: {
        sessionId: 'sess-new',
        userId: 'user-2',
        deviceId: 'dev-2',
        deviceName: 'Pixel Phone',
        episodeId: 'ep-2',
      },
    });
    assert.deepEqual(takenOver, { acquired: true, activeCount: 1 });

    assert.equal(fake.strings.has(sessionLeaseKey('sess-old')), false);
    assert.equal(fake.hashes.get('playback:user_device_leases:user-2')?.has('dev-1'), false);
    assert.equal(fake.hashes.get('playback:user_device_leases:user-2')?.get('dev-2'), 'sess-new');

    const activeAfter = await listActiveLeases('user-2');
    assert.equal(activeAfter.length, 1);
    assert.equal(activeAfter[0].sessionId, 'sess-new');

    await releaseLease({ userId: 'user-2', sessionId: 'sess-new', deviceId: 'dev-2' });
    assert.deepEqual(await listActiveLeases('user-2'), []);
  } finally {
    setRedisClientForTests(null);
  }
});

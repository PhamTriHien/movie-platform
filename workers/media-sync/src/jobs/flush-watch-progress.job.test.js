import assert from 'node:assert/strict';
import test from 'node:test';
import {
  CONDITIONAL_HDEL_LUA,
  PENDING_PROGRESS_HASH,
  parsePendingProgressField,
  runFlushWatchProgressJob,
} from './flush-watch-progress.job.js';

test('parsePendingProgressField handles 3-part keys, legacy 2-part keys, item.profileId, and colons inside episodeId', () => {
  assert.equal(
    parsePendingProgressField('u1:kids:ep1', { userId: 'u1', episodeId: 'ep1' }),
    'kids'
  );
  assert.equal(
    parsePendingProgressField('u1:ep1', { userId: 'u1', episodeId: 'ep1' }),
    'default'
  );
  assert.equal(
    parsePendingProgressField('u1:kids:phimapi:slug-a:ep-1', {
      userId: 'u1',
      episodeId: 'phimapi:slug-a:ep-1',
    }),
    'kids'
  );
  assert.equal(
    parsePendingProgressField('u1:phimapi:slug-a:ep-1', {
      userId: 'u1',
      episodeId: 'phimapi:slug-a:ep-1',
    }),
    'default'
  );
  assert.equal(
    parsePendingProgressField('u1:ep1', {
      userId: 'u1',
      profileId: 'adult-2',
      episodeId: 'ep1',
    }),
    'adult-2'
  );
});

test('runFlushWatchProgressJob batches UNNEST upserts, skips malformed entries, and preserves concurrently updated Redis entries via Lua conditional HDEL', async () => {
  assert.match(CONDITIONAL_HDEL_LUA, /redis\.call\('HGET', hkey, field\)/);
  assert.match(CONDITIONAL_HDEL_LUA, /if current == expected then/);
  assert.match(CONDITIONAL_HDEL_LUA, /redis\.call\('HDEL', hkey, field\)/);

  const user1 = '11111111-1111-4111-8111-111111111111';
  const user2 = '22222222-2222-4222-8222-222222222222';
  const hashStore = new Map();
  const fieldUnchanged = `${user1}:kids:ep-1`;
  const fieldRaced = `${user2}:ep-2`;
  const fieldMalformed = 'bad:entry';
  const fieldBadUuid = 'not-a-uuid:ep-3';

  const payloadUnchanged = JSON.stringify({
    userId: user1,
    episodeId: 'ep-1',
    titleId: 'title-1',
    titleSlug: 'movie-one',
    titleName: 'Movie One',
    episodeTitle: 'Episode 1',
    positionSeconds: 960,
    durationSeconds: 1000,
    updatedAt: '2026-12-25T10:00:00.000Z',
  });
  const payloadRacedOld = JSON.stringify({
    userId: user2,
    episodeId: 'ep-2',
    titleId: 'title-2',
    titleSlug: 'movie-two',
    positionSeconds: 120,
    durationSeconds: 1000,
    updatedAt: 'not-a-valid-date',
  });
  const payloadRacedNewer = JSON.stringify({
    userId: user2,
    episodeId: 'ep-2',
    titleId: 'title-2',
    titleSlug: 'movie-two',
    positionSeconds: 240,
    durationSeconds: 1000,
    updatedAt: '2026-12-25T10:01:00.000Z',
  });

  hashStore.set(fieldUnchanged, payloadUnchanged);
  hashStore.set(fieldRaced, payloadRacedOld);
  hashStore.set(fieldMalformed, '{broken-json');
  hashStore.set(fieldBadUuid, JSON.stringify({ userId: 'not-a-uuid', episodeId: 'ep-3', titleId: 't3' }));

  const executedQueries = [];
  const evalCalls = [];
  let quitCalled = false;

  const fakeRedis = {
    async hgetall(key) {
      assert.equal(key, PENDING_PROGRESS_HASH);
      return Object.fromEntries(hashStore.entries());
    },
    async eval(script, numKeys, key, ...args) {
      evalCalls.push({ script, numKeys, key, args });
      assert.equal(script, CONDITIONAL_HDEL_LUA);
      assert.equal(numKeys, 1);
      assert.equal(key, PENDING_PROGRESS_HASH);
      let deleted = 0;
      for (let i = 0; i < args.length; i += 2) {
        const f = args[i];
        const expected = args[i + 1];
        if (hashStore.get(f) === expected) {
          hashStore.delete(f);
          deleted += 1;
        }
      }
      return deleted;
    },
    async quit() {
      quitCalled = true;
    },
  };

  const fakeWithTransaction = async (fn) => {
    const client = {
      async query(sql, params) {
        executedQueries.push({ sql, params });
        if (Array.isArray(params[0]) && params[0].includes(user2)) {
          hashStore.set(fieldRaced, payloadRacedNewer);
        }
        return { rowCount: Array.isArray(params[0]) ? params[0].length : 1, rows: [] };
      },
    };
    return fn(client);
  };

  const result = await runFlushWatchProgressJob({
    redisClient: fakeRedis,
    withTransactionFn: fakeWithTransaction,
    configOverride: { databaseUrl: 'postgres://localhost/test', redisUrl: 'redis://localhost' },
  });

  assert.equal(quitCalled, false);
  assert.deepEqual(result, { flushed: 4, deleted: 3 });
  assert.equal(executedQueries.length, 1);

  const batchQuery = executedQueries[0];
  assert.match(batchQuery.sql, /INSERT INTO movie\.live_watch_progress/i);
  assert.match(batchQuery.sql, /FROM UNNEST\(/i);
  assert.match(batchQuery.sql, /ON CONFLICT \(user_id, profile_id, episode_id\)/i);
  assert.match(batchQuery.sql, /WHERE movie\.live_watch_progress\.updated_at <= EXCLUDED\.updated_at/i);

  assert.deepEqual(batchQuery.params[0], [user1, user2]);
  assert.deepEqual(batchQuery.params[1], ['kids', 'default']);
  assert.deepEqual(batchQuery.params[11], [true, false]);
  assert.deepEqual(batchQuery.params[12], ['2026-12-25T10:00:00.000Z', null]);

  assert.equal(hashStore.has(fieldUnchanged), false);
  assert.equal(hashStore.has(fieldMalformed), false);
  assert.equal(hashStore.has(fieldBadUuid), false);
  assert.equal(hashStore.get(fieldRaced), payloadRacedNewer);
  assert.equal(evalCalls.length, 1);
});

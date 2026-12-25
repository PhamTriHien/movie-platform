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

test('runFlushWatchProgressJob writes to movie.live_watch_progress and preserves concurrently updated Redis entries via Lua conditional HDEL', async () => {
  assert.match(CONDITIONAL_HDEL_LUA, /redis\.call\('HGET', hkey, field\)/);
  assert.match(CONDITIONAL_HDEL_LUA, /if current == expected then/);
  assert.match(CONDITIONAL_HDEL_LUA, /redis\.call\('HDEL', hkey, field\)/);

  const hashStore = new Map();
  const fieldUnchanged = 'user-1:kids:ep-1';
  const fieldRaced = 'user-2:ep-2';
  const payloadUnchanged = JSON.stringify({
    userId: 'user-1',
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
    userId: 'user-2',
    episodeId: 'ep-2',
    titleId: 'title-2',
    titleSlug: 'movie-two',
    positionSeconds: 120,
    durationSeconds: 1000,
    updatedAt: '2026-12-25T10:00:00.000Z',
  });
  const payloadRacedNewer = JSON.stringify({
    userId: 'user-2',
    episodeId: 'ep-2',
    titleId: 'title-2',
    titleSlug: 'movie-two',
    positionSeconds: 240,
    durationSeconds: 1000,
    updatedAt: '2026-12-25T10:01:00.000Z',
  });

  hashStore.set(fieldUnchanged, payloadUnchanged);
  hashStore.set(fieldRaced, payloadRacedOld);

  const executedQueries = [];
  const evalCalls = [];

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
  };

  const fakeWithTransaction = async (fn) => {
    const client = {
      async query(sql, params) {
        executedQueries.push({ sql, params });
        // Simulate a concurrent heartbeat updating fieldRaced before transaction commits
        if (params[0] === 'user-2') {
          hashStore.set(fieldRaced, payloadRacedNewer);
        }
        return { rowCount: 1, rows: [] };
      },
    };
    return fn(client);
  };

  const result = await runFlushWatchProgressJob({
    redisClient: fakeRedis,
    withTransactionFn: fakeWithTransaction,
    configOverride: { databaseUrl: 'postgres://localhost/test', redisUrl: 'redis://localhost' },
  });

  assert.deepEqual(result, { flushed: 2, deleted: 1 });
  assert.equal(executedQueries.length, 2);

  for (const q of executedQueries) {
    assert.match(q.sql, /INSERT INTO movie\.live_watch_progress/i);
    assert.match(q.sql, /ON CONFLICT \(user_id, profile_id, episode_id\)/i);
    assert.match(q.sql, /WHERE movie\.live_watch_progress\.updated_at <= EXCLUDED\.updated_at/i);
  }

  assert.equal(executedQueries[0].params[1], 'kids');
  assert.equal(executedQueries[0].params[11], true);
  assert.equal(executedQueries[1].params[1], 'default');
  assert.equal(executedQueries[1].params[11], false);

  assert.equal(hashStore.has(fieldUnchanged), false);
  assert.equal(hashStore.get(fieldRaced), payloadRacedNewer);
  assert.equal(evalCalls.length, 1);
});

import assert from 'node:assert/strict';
import net from 'node:net';
import test from 'node:test';
import { config } from '../config.js';
import { closePool } from '../db.js';
import {
  fetchUpstreamEpisodeCurrent,
  isNewerEpisodeDrop,
  isSeriesFinished,
  normalizeEpisodeNumber,
  runCheckEpisodeDropsJob,
  stripProviderSlugPrefix,
} from './check-episode-drops.job.js';

function buildPgMessage(typeChar, payloadBuf) {
  const len = 4 + payloadBuf.length;
  const buf = Buffer.alloc(1 + len);
  buf[0] = typeChar.charCodeAt(0);
  buf.writeInt32BE(len, 1);
  payloadBuf.copy(buf, 5);
  return buf;
}

function buildAuthOkAndReady() {
  const authOk = Buffer.alloc(4);
  authOk.writeInt32BE(0, 0);
  const ready = Buffer.from('I', 'ascii');
  return Buffer.concat([buildPgMessage('R', authOk), buildPgMessage('Z', ready)]);
}

function buildRowDescription(columns) {
  const parts = [Buffer.alloc(2)];
  parts[0].writeInt16BE(columns.length, 0);
  for (const col of columns) {
    const nameBuf = Buffer.from(`${col}\0`, 'utf8');
    const meta = Buffer.alloc(18);
    meta.writeInt32BE(25, 6);
    meta.writeInt16BE(-1, 10);
    meta.writeInt32BE(-1, 12);
    parts.push(nameBuf, meta);
  }
  return buildPgMessage('T', Buffer.concat(parts));
}

function buildDataRow(values) {
  const parts = [Buffer.alloc(2)];
  parts[0].writeInt16BE(values.length, 0);
  for (const val of values) {
    if (val === null || val === undefined) {
      const lenBuf = Buffer.alloc(4);
      lenBuf.writeInt32BE(-1, 0);
      parts.push(lenBuf);
    } else {
      const raw = Buffer.from(String(val), 'utf8');
      const lenBuf = Buffer.alloc(4);
      lenBuf.writeInt32BE(raw.length, 0);
      parts.push(lenBuf, raw);
    }
  }
  return buildPgMessage('D', Buffer.concat(parts));
}

function buildErrorResponse(code, message) {
  return buildPgMessage(
    'E',
    Buffer.concat([
      Buffer.from('SERROR\0', 'utf8'),
      Buffer.from(`C${code}\0`, 'utf8'),
      Buffer.from(`M${message}\0`, 'utf8'),
      Buffer.from([0]),
    ])
  );
}

function parseBindParams(body) {
  let offset = body.indexOf(0) + 1;
  offset = body.indexOf(0, offset) + 1;
  const formatCount = body.readInt16BE(offset);
  offset += 2 + formatCount * 2;
  const paramCount = body.readInt16BE(offset);
  offset += 2;
  const params = [];
  for (let i = 0; i < paramCount; i += 1) {
    const len = body.readInt32BE(offset);
    offset += 4;
    if (len < 0) {
      params.push(null);
    } else {
      params.push(body.subarray(offset, offset + len).toString('utf8'));
      offset += len;
    }
  }
  return params;
}

function normalizeMockResponse(raw) {
  if (typeof raw === 'string') {
    return { tag: raw };
  }
  return raw || { tag: 'SELECT 0' };
}

function startMockPgServer(onQuery) {
  const server = net.createServer((socket) => {
    let startupDone = false;
    let buffer = Buffer.alloc(0);
    let pendingSql = '';
    let pendingParams = [];
    let pendingResult = null;
    let pendingErrored = false;

    socket.on('data', (chunk) => {
      buffer = Buffer.concat([buffer, chunk]);
      while (buffer.length > 0) {
        if (!startupDone) {
          if (buffer.length < 4) return;
          const len = buffer.readInt32BE(0);
          if (buffer.length < len) return;
          const packet = buffer.subarray(0, len);
          const code = len >= 8 ? packet.readInt32BE(4) : 0;
          buffer = buffer.subarray(len);
          if (code === 80877103) {
            socket.write(Buffer.from('N', 'ascii'));
            continue;
          }
          startupDone = true;
          socket.write(buildAuthOkAndReady());
          continue;
        }

        if (buffer.length < 5) return;
        const msgType = String.fromCharCode(buffer[0]);
        const msgLen = buffer.readInt32BE(1);
        if (buffer.length < 1 + msgLen) return;
        const body = buffer.subarray(5, 1 + msgLen);
        buffer = buffer.subarray(1 + msgLen);

        if (msgType === 'Q') {
          const sql = body.toString('utf8').replace(/\0+$/, '');
          const res = normalizeMockResponse(onQuery(sql, []));
          if (res.error) {
            socket.write(
              Buffer.concat([
                buildErrorResponse(res.error.code, res.error.message),
                buildPgMessage('Z', Buffer.from('I', 'ascii')),
              ])
            );
          } else {
            const frames = [];
            if (res.columns?.length) {
              frames.push(buildRowDescription(res.columns));
              for (const row of res.rows || []) frames.push(buildDataRow(row));
            }
            frames.push(
              buildPgMessage('C', Buffer.from(`${res.tag || 'OK'}\0`, 'utf8')),
              buildPgMessage('Z', Buffer.from('I', 'ascii'))
            );
            socket.write(Buffer.concat(frames));
          }
        } else if (msgType === 'P') {
          const firstNull = body.indexOf(0);
          const secondNull = body.indexOf(0, firstNull + 1);
          pendingSql = body.subarray(firstNull + 1, secondNull).toString('utf8');
          pendingParams = [];
          pendingErrored = false;
          socket.write(buildPgMessage('1', Buffer.alloc(0)));
        } else if (msgType === 'B') {
          pendingParams = parseBindParams(body);
          socket.write(buildPgMessage('2', Buffer.alloc(0)));
        } else if (msgType === 'D') {
          pendingResult = normalizeMockResponse(onQuery(pendingSql, pendingParams));
          if (pendingResult.error) {
            pendingErrored = true;
            socket.write(buildErrorResponse(pendingResult.error.code, pendingResult.error.message));
          } else if (pendingResult.columns?.length) {
            socket.write(buildRowDescription(pendingResult.columns));
          } else {
            socket.write(buildPgMessage('n', Buffer.alloc(0)));
          }
        } else if (msgType === 'E') {
          if (!pendingErrored) {
            const res = pendingResult || { tag: 'SELECT 0' };
            const frames = [];
            for (const row of res.rows || []) frames.push(buildDataRow(row));
            frames.push(buildPgMessage('C', Buffer.from(`${res.tag || 'SELECT 0'}\0`, 'utf8')));
            socket.write(Buffer.concat(frames));
          }
        } else if (msgType === 'S') {
          pendingResult = null;
          pendingErrored = false;
          socket.write(buildPgMessage('Z', Buffer.from('I', 'ascii')));
        } else if (msgType === 'X') {
          socket.end();
        }
      }
    });
  });

  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => {
      const addr = server.address();
      resolve({ server, port: addr.port });
    });
  });
}

test('normalizeEpisodeNumber and isNewerEpisodeDrop accurately compare episode progression', () => {
  assert.equal(normalizeEpisodeNumber('Tập 12'), 12);
  assert.equal(normalizeEpisodeNumber('Hoàn tất (14/14)'), 14);
  assert.equal(normalizeEpisodeNumber('Trailer'), null);
  assert.equal(isNewerEpisodeDrop('Tập 11', 'Tập 12'), true);
  assert.equal(isNewerEpisodeDrop('Tập 12', 'Tập 12'), false);
  assert.equal(isNewerEpisodeDrop('Tập 13', 'Hoàn tất (14/14)'), true);
  assert.equal(isNewerEpisodeDrop('Trailer', 'Tập 1'), true);
  assert.equal(isNewerEpisodeDrop('Tập 5', 'Trailer'), false);
});

test('runCheckEpisodeDropsJob skips gracefully when DATABASE_URL is not configured', async () => {
  const originalDbUrl = config.databaseUrl;
  config.databaseUrl = '';
  try {
    const summary = await runCheckEpisodeDropsJob();
    assert.deepEqual(summary, {
      checkedTitles: 0,
      matchedReminders: 0,
      notificationsCreated: 0,
      updatedReminders: 0,
      skipped: true,
    });
  } finally {
    config.databaseUrl = originalDbUrl;
  }
});

test('runCheckEpisodeDropsJob groups reminders by title_slug (1 lookup per series), inserts in-app notifications, and updates last_known_episode', async () => {
  const originalDbUrl = config.databaseUrl;
  const insertedNotifications = [];
  const updatedReminders = [];
  const upstreamCalls = new Map();

  const { server, port } = await startMockPgServer((sql, params) => {
    if (sql.includes('SET search_path')) return 'SET';
    if (sql.includes('FROM movie.title_reminders')) {
      return {
        columns: [
          'id',
          'user_id',
          'device_fingerprint',
          'title_slug',
          'title_name',
          'reminder_type',
          'release_date',
          'last_known_episode',
          'is_completed',
          'notified_at',
        ],
        rows: [
          ['rem-1', 'user-1', null, 'series-alpha', 'Series Alpha', 'new_episode', null, 'Tập 11', 'f', null],
          ['rem-2', 'user-2', null, 'series-alpha', 'Series Alpha', 'new_episode', null, 'Tập 11', 'f', null],
          ['rem-3', 'user-3', null, 'series-alpha', 'Series Alpha', 'new_episode', null, 'Tập 12', 'f', '2026-12-25T00:00:00Z'],
          ['rem-4', 'user-1', null, 'series-beta', 'Series Beta', 'new_episode', null, 'Tập 5', 'f', null],
        ],
        tag: 'SELECT 4',
      };
    }
    if (sql.includes('FROM movie.titles t')) {
      return {
        columns: ['slug', 'type', 'title', 'episode_current', 'max_episode_number'],
        rows: [
          ['series-alpha', 'series', 'Series Alpha', 'Tập 12', '12'],
          ['series-beta', 'series', 'Series Beta', 'Tập 5', '5'],
        ],
        tag: 'SELECT 2',
      };
    }
    if (sql.includes('INSERT INTO movie.user_notifications')) {
      insertedNotifications.push(params);
      return {
        columns: ['id', 'user_id', 'device_fingerprint', 'category', 'title', 'body', 'action_url', 'is_read', 'created_at'],
        rows: [['notif-' + insertedNotifications.length, params[0], params[1], 'episode_update', params[2], params[3], params[4], 'f', '2026-12-26T00:00:00Z']],
        tag: 'INSERT 0 1',
      };
    }
    if (sql.includes('UPDATE movie.title_reminders')) {
      updatedReminders.push({ sql, params });
      return 'UPDATE 1';
    }
    return 'SELECT 0';
  });

  await closePool();
  config.databaseUrl = `postgres://test:test@127.0.0.1:${port}/test?sslmode=disable`;

  try {
    const summary = await runCheckEpisodeDropsJob({
      fetchTitleDetail: async (slug) => {
        upstreamCalls.set(slug, (upstreamCalls.get(slug) || 0) + 1);
        if (slug === 'series-beta') {
          return { episodeCurrent: 'Tập 6', titleName: 'Series Beta' };
        }
        return { episodeCurrent: 'Tập 12', titleName: 'Series Alpha' };
      },
    });

    assert.deepEqual(summary, {
      checkedTitles: 2,
      matchedReminders: 4,
      notificationsCreated: 3,
      updatedReminders: 3,
      skipped: false,
    });

    // series-alpha progressed from DB alone (0 upstream calls); series-beta used 1 upstream call
    assert.equal(upstreamCalls.get('series-alpha') || 0, 0);
    assert.equal(upstreamCalls.get('series-beta'), 1);

    // 2 users notified for series-alpha Tập 12 (user-3 already at Tập 12), 1 user notified for series-beta Tập 6
    assert.equal(insertedNotifications.length, 3);
    assert.equal(insertedNotifications[0][0], 'user-1');
    assert.match(insertedNotifications[0][2], /Tập 12/);
    assert.equal(insertedNotifications[0][4], '/phim/series-alpha');
    assert.equal(insertedNotifications[1][0], 'user-2');
    assert.match(insertedNotifications[1][2], /Tập 12/);
    assert.equal(insertedNotifications[2][0], 'user-1');
    assert.match(insertedNotifications[2][2], /Tập 6/);
    assert.equal(insertedNotifications[2][4], '/phim/series-beta');

    const notifyUpdates = updatedReminders.filter((u) => u.sql.includes('notified_at = now()'));
    const touchUpdates = updatedReminders.filter((u) => u.sql.includes('WHERE id = ANY($1)'));
    assert.equal(notifyUpdates.length, 3);
    assert.deepEqual(notifyUpdates[0].params, ['rem-1', 'Tập 12', 'false']);
    assert.deepEqual(notifyUpdates[1].params, ['rem-2', 'Tập 12', 'false']);
    assert.deepEqual(notifyUpdates[2].params, ['rem-4', 'Tập 6', 'false']);
    assert.equal(touchUpdates.length, 1);
  } finally {
    await closePool();
    config.databaseUrl = originalDbUrl;
    await new Promise((resolve) => server.close(resolve));
  }
});

test('runCheckEpisodeDropsJob handles missing title_reminders table (42P01) gracefully', async () => {
  const originalDbUrl = config.databaseUrl;
  const { server, port } = await startMockPgServer((sql) => {
    if (sql.includes('SET search_path')) return 'SET';
    if (sql.includes('FROM movie.title_reminders')) {
      return { error: { code: '42P01', message: 'relation "movie.title_reminders" does not exist' } };
    }
    return 'SELECT 0';
  });

  await closePool();
  config.databaseUrl = `postgres://test:test@127.0.0.1:${port}/test?sslmode=disable`;

  try {
    const summary = await runCheckEpisodeDropsJob();
    assert.deepEqual(summary, {
      checkedTitles: 0,
      matchedReminders: 0,
      notificationsCreated: 0,
      updatedReminders: 0,
      skipped: false,
    });
  } finally {
    await closePool();
    config.databaseUrl = originalDbUrl;
    await new Promise((resolve) => server.close(resolve));
  }
});

test('check-episode-drops strips provider prefixes, handles upcoming_premiere release_date + wording, marks completed series, and publishes SSE Redis notifications', async () => {
  assert.equal(stripProviderSlugPrefix('nc:dao-hai-tac'), 'dao-hai-tac');
  assert.equal(stripProviderSlugPrefix('op:one-piece'), 'one-piece');
  assert.equal(stripProviderSlugPrefix('vs:naruto'), 'naruto');
  assert.equal(stripProviderSlugPrefix('nc-hanh-trinh'), 'hanh-trinh');
  assert.equal(isSeriesFinished('Hoàn tất (14/14)'), true);
  assert.equal(isSeriesFinished('Tập 14/14'), true);
  assert.equal(isSeriesFinished('Tập 12/14'), false);

  const originalFetch = globalThis.fetch;
  const originalPhimApi = config.phimApiBaseUrl;
  const originalNguonc = config.nguoncBaseUrl;
  const originalDbUrl = config.databaseUrl;
  const fetchedUrls = [];
  let cancelledBadBody = false;

  config.phimApiBaseUrl = 'https://phimapi.test';
  config.nguoncBaseUrl = 'https://nguonc.test';
  globalThis.fetch = async (url) => {
    fetchedUrls.push(String(url));
    if (String(url).includes('nguonc.test/api/film/my-series')) {
      return {
        ok: false,
        status: 500,
        body: { cancel: async () => { cancelledBadBody = true; } },
      };
    }
    if (String(url).includes('phimapi.test/phim/my-series')) {
      return {
        ok: true,
        status: 200,
        json: async () => ({
          movie: { name: 'My Series', episode_current: 'Hoàn tất (12/12)', status: 'completed' },
        }),
      };
    }
    return { ok: false, status: 404, body: { cancel: async () => {} } };
  };

  try {
    const upstream = await fetchUpstreamEpisodeCurrent('nc:my-series');
    assert.equal(upstream.episodeCurrent, 'Hoàn tất (12/12)');
    assert.equal(upstream.status, 'completed');
    assert.equal(cancelledBadBody, true);
    assert.deepEqual(fetchedUrls, [
      'https://nguonc.test/api/film/my-series',
      'https://phimapi.test/phim/my-series',
    ]);
  } finally {
    globalThis.fetch = originalFetch;
    config.phimApiBaseUrl = originalPhimApi;
    config.nguoncBaseUrl = originalNguonc;
  }

  const insertedNotifs = [];
  const updatedRows = [];
  const publishedSse = [];
  const { server, port } = await startMockPgServer((sql, params) => {
    if (sql.includes('SET search_path')) return 'SET';
    if (sql.includes('FROM movie.title_reminders')) {
      return {
        columns: [
          'id',
          'user_id',
          'device_fingerprint',
          'title_slug',
          'title_name',
          'reminder_type',
          'release_date',
          'last_known_episode',
          'is_completed',
          'notified_at',
        ],
        rows: [
          ['rem-future', 'user-a', null, 'future-film', 'Future Film', 'upcoming_premiere', '2099-01-01', null, 'f', null],
          ['rem-due', 'user-b', null, 'due-film', 'Due Film', 'upcoming_premiere', '2026-01-01', null, 'f', null],
          ['rem-final', 'user-c', null, 'nc:final-series', 'Final Series', 'new_episode', null, 'Tập 11', 'f', null],
        ],
        tag: 'SELECT 3',
      };
    }
    if (sql.includes('FROM movie.titles t')) {
      return { columns: ['slug', 'type', 'title', 'episode_current', 'max_episode_number'], rows: [], tag: 'SELECT 0' };
    }
    if (sql.includes('INSERT INTO movie.user_notifications')) {
      insertedNotifs.push(params);
      return {
        columns: ['id', 'user_id', 'device_fingerprint', 'category', 'title', 'body', 'action_url', 'is_read', 'created_at'],
        rows: [['n-' + insertedNotifs.length, params[0], params[1], 'episode_update', params[2], params[3], params[4], 'f', '2026-12-26T00:00:00Z']],
        tag: 'INSERT 0 1',
      };
    }
    if (sql.includes('UPDATE movie.title_reminders')) {
      updatedRows.push({ sql, params });
      return 'UPDATE 1';
    }
    return 'SELECT 0';
  });

  await closePool();
  config.databaseUrl = `postgres://test:test@127.0.0.1:${port}/test?sslmode=disable`;

  try {
    const summary = await runCheckEpisodeDropsJob({
      fetchTitleDetail: async (slug) => {
        if (slug === 'future-film') return { episodeCurrent: 'Full', titleName: 'Future Film' };
        if (slug === 'due-film') return { episodeCurrent: 'Full', titleName: 'Due Film' };
        if (slug === 'nc:final-series') {
          return { episodeCurrent: 'Hoàn tất (12/12)', titleName: 'Final Series', status: 'completed' };
        }
        return null;
      },
      redisClient: {
        publish: async (channel, raw) => {
          publishedSse.push({ channel, msg: JSON.parse(raw) });
        },
      },
    });

    assert.equal(summary.notificationsCreated, 2);
    assert.equal(insertedNotifs.length, 2);
    assert.equal(insertedNotifs[0][0], 'user-b');
    assert.match(insertedNotifs[0][2], /^Phim đã khởi chiếu: Due Film/);
    assert.equal(insertedNotifs[1][0], 'user-c');
    assert.match(insertedNotifs[1][2], /^Tập mới: Final Series \(Hoàn tất \(12\/12\)\)/);

    const completedUpdates = updatedRows.filter((u) => u.sql.includes('is_completed = $3'));
    assert.equal(completedUpdates.length, 2);
    assert.equal(completedUpdates[0].params[2], 'true');
    assert.equal(completedUpdates[1].params[2], 'true');

    assert.equal(publishedSse.length, 2);
    assert.equal(publishedSse[0].channel, 'sse:user:user-b');
    assert.equal(publishedSse[0].msg.eventType, 'notification');
    assert.equal(publishedSse[1].channel, 'sse:user:user-c');
  } finally {
    await closePool();
    config.databaseUrl = originalDbUrl;
    await new Promise((resolve) => server.close(resolve));
  }
});

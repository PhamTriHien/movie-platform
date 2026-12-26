import assert from 'node:assert/strict';
import net from 'node:net';
import test from 'node:test';
import { config } from '../config.js';
import { buildSslConfig, closePool, supportsStartupSearchPathOption } from '../db.js';
import { runExpireEntitlementsJob } from './expire-entitlements.job.js';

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

function normalizeMockResponse(raw) {
  if (typeof raw === 'string') {
    return { tag: raw };
  }
  return raw || { tag: 'SELECT 0' };
}

function parseStartupParams(packetBuf) {
  const params = {};
  const parts = packetBuf.subarray(8).toString('utf8').split('\0');
  for (let i = 0; i + 1 < parts.length; i += 2) {
    if (parts[i]) {
      params[parts[i]] = parts[i + 1];
    }
  }
  return params;
}

function startMockPgServer(onQuery, onStartup = null) {
  const server = net.createServer((socket) => {
    let startupDone = false;
    let buffer = Buffer.alloc(0);
    let pendingSql = '';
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
          if (typeof onStartup === 'function') {
            onStartup(parseStartupParams(packet));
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
          const res = normalizeMockResponse(onQuery(sql));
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
          pendingErrored = false;
          socket.write(buildPgMessage('1', Buffer.alloc(0)));
        } else if (msgType === 'B') {
          socket.write(buildPgMessage('2', Buffer.alloc(0)));
        } else if (msgType === 'D') {
          pendingResult = normalizeMockResponse(onQuery(pendingSql));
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

test('runExpireEntitlementsJob returns zeros when DATABASE_URL is not configured', async () => {
  const originalDbUrl = config.databaseUrl;
  config.databaseUrl = '';
  try {
    const summary = await runExpireEntitlementsJob();
    assert.deepEqual(summary, {
      expiredSubscriptions: 0,
      expiredDownloads: 0,
      purgedLeases: 0,
      expiredRentals: 0,
      expiredPendingRentals: 0,
      expiredAdRewardTokens: 0,
      expiredPendingTransactions: 0,
      releasedVouchers: 0,
    });
  } finally {
    config.databaseUrl = originalDbUrl;
  }
});

test('runExpireEntitlementsJob executes subscription, offline download, lease, rental, ad token, and stale pending tx + voucher cleanup queries', async () => {
  const originalDbUrl = config.databaseUrl;
  const seenSql = [];
  const startupParamsList = [];
  const { server, port } = await startMockPgServer((sql) => {
    seenSql.push(sql);
    if (sql.includes('SET search_path')) return 'SET';
    if (sql.includes('movie.user_subscriptions')) return 'UPDATE 3';
    if (sql.includes('movie.offline_downloads')) return 'UPDATE 2';
    if (sql.includes('movie.playback_leases')) return 'DELETE 5';
    if (sql.includes('movie.title_rentals') && sql.includes("status = 'pending'")) {
      return {
        columns: ['id', 'order_code'],
        rows: [['rent-pending-1', '100003']],
        tag: 'UPDATE 1',
      };
    }
    if (sql.includes('movie.title_rentals')) return 'UPDATE 4';
    if (sql.includes('movie.ad_reward_tokens')) return 'UPDATE 6';
    if (sql.includes('UPDATE movie.payment_transactions')) {
      assert.ok(sql.includes("status = 'canceled'"), 'Must use canceled directly without 23514 error');
      return {
        columns: ['id', 'order_code'],
        rows: [
          ['tx-1', '100001'],
          ['tx-2', '100002'],
        ],
        tag: 'UPDATE 2',
      };
    }
    if (sql.includes('DELETE FROM movie.voucher_redemptions')) {
      return {
        columns: ['release_count'],
        rows: [['3']],
        tag: 'UPDATE 1',
      };
    }
    return 'SELECT 1';
  }, (params) => {
    startupParamsList.push(params);
  });

  await closePool();
  config.databaseUrl = `postgres://test:test@127.0.0.1:${port}/test?sslmode=disable`;

  try {
    const summary = await runExpireEntitlementsJob();
    assert.deepEqual(summary, {
      expiredSubscriptions: 3,
      expiredDownloads: 2,
      purgedLeases: 5,
      expiredRentals: 4,
      expiredPendingRentals: 1,
      expiredAdRewardTokens: 6,
      expiredPendingTransactions: 2,
      releasedVouchers: 3,
    });
    assert.ok(seenSql.some((s) => s.includes('BEGIN')));
    assert.ok(seenSql.some((s) => s.includes('COMMIT')));
    assert.ok(startupParamsList.length > 0);
    assert.equal(startupParamsList[0].options, '-c search_path=movie,extensions,public');
    assert.ok(seenSql.some((s) => s.includes('UPDATE movie.user_subscriptions')));
    assert.ok(seenSql.some((s) => s.includes('UPDATE movie.offline_downloads')));
    assert.ok(seenSql.some((s) => s.includes('DELETE FROM movie.playback_leases')));
    assert.ok(seenSql.some((s) => s.includes('UPDATE movie.title_rentals')));
    assert.ok(seenSql.some((s) => s.includes('UPDATE movie.ad_reward_tokens')));
    assert.ok(seenSql.some((s) => s.includes('UPDATE movie.payment_transactions')));
    assert.ok(seenSql.some((s) => s.includes('DELETE FROM movie.voucher_redemptions')));
  } finally {
    await closePool();
    config.databaseUrl = originalDbUrl;
    await new Promise((resolve) => server.close(resolve));
  }
});

test('runExpireEntitlementsJob handles missing older tables (42P01) inside transaction and avoids pg DeprecationWarning on pooler onConnect', async () => {
  const originalDbUrl = config.databaseUrl;
  const seenSql = [];
  const warnings = [];
  const onWarning = (w) => {
    if (w?.name === 'DeprecationWarning') warnings.push(w.message);
  };
  process.on('warning', onWarning);
  const { server, port } = await startMockPgServer((sql) => {
    seenSql.push(sql);
    if (sql.includes('SET search_path')) return 'SET';
    if (sql.includes('movie.user_subscriptions')) return 'UPDATE 1';
    if (sql.includes('movie.offline_downloads')) return 'UPDATE 0';
    if (sql.includes('movie.playback_leases')) return 'DELETE 1';
    if (sql.includes('movie.title_rentals')) {
      return { error: { code: '42P01', message: 'relation "movie.title_rentals" does not exist' } };
    }
    if (sql.includes('movie.ad_reward_tokens')) {
      return { error: { code: '42P01', message: 'relation "movie.ad_reward_tokens" does not exist' } };
    }
    if (sql.includes('UPDATE movie.payment_transactions') && sql.includes("status = 'canceled'")) {
      return {
        columns: ['id', 'order_code'],
        rows: [['tx-stale', '200001']],
        tag: 'UPDATE 1',
      };
    }
    if (sql.includes('DELETE FROM movie.voucher_redemptions')) {
      return { columns: ['release_count'], rows: [['1']], tag: 'UPDATE 1' };
    }
    return 'SELECT 0';
  });

  await closePool();
  // Add ?options= to exercise the pooler onConnect path (supportsStartupSearchPathOption === false)
  config.databaseUrl = `postgres://test:test@127.0.0.1:${port}/test?sslmode=disable&options=`;

  try {
    const summary = await runExpireEntitlementsJob();
    assert.deepEqual(summary, {
      expiredSubscriptions: 1,
      expiredDownloads: 0,
      purgedLeases: 1,
      expiredRentals: 0,
      expiredPendingRentals: 0,
      expiredAdRewardTokens: 0,
      expiredPendingTransactions: 1,
      releasedVouchers: 1,
    });
    assert.ok(seenSql.some((s) => s.includes('SET search_path TO movie, extensions, public')));
    assert.ok(
      seenSql.some((s) => s.includes('UPDATE movie.payment_transactions') && s.includes("status = 'canceled'"))
    );
    assert.equal(seenSql.some((s) => s.includes("status = 'expired'") && s.includes('payment_transactions')), false);
    assert.equal(warnings.length, 0);
  } finally {
    process.off('warning', onWarning);
    await closePool();
    config.databaseUrl = originalDbUrl;
    await new Promise((resolve) => server.close(resolve));
  }
});

test('worker db supportsStartupSearchPathOption detects Supabase pooler hosts and custom options', () => {
  assert.equal(supportsStartupSearchPathOption('postgres://u:p@db.example.com:5432/postgres'), true);
  assert.equal(supportsStartupSearchPathOption('postgres://u:p@127.0.0.1:5432/test'), true);
  assert.equal(
    supportsStartupSearchPathOption('postgres://u:p@aws-0-ap-southeast-1.pooler.supabase.com:5432/postgres'),
    false
  );
  assert.equal(supportsStartupSearchPathOption('postgres://u:p@db.example.com:6543/postgres'), false);
  assert.equal(
    supportsStartupSearchPathOption('postgres://u:p@db.example.com:5432/postgres?options=-c%20search_path%3Dpublic'),
    false
  );
  assert.equal(supportsStartupSearchPathOption('not-a-valid-url'), false);
});

test('worker db buildSslConfig honors DATABASE_SSL_REJECT_UNAUTHORIZED and NODE_ENV defaults', () => {
  const origReject = process.env.DATABASE_SSL_REJECT_UNAUTHORIZED;
  const origNodeEnv = process.env.NODE_ENV;
  try {
    delete process.env.DATABASE_SSL_REJECT_UNAUTHORIZED;
    process.env.NODE_ENV = 'production';
    assert.deepEqual(buildSslConfig('postgres://u:p@db.supabase.co:5432/postgres'), {
      rejectUnauthorized: true,
    });

    process.env.NODE_ENV = 'development';
    assert.deepEqual(buildSslConfig('postgres://u:p@db.supabase.co:5432/postgres'), {
      rejectUnauthorized: false,
    });

    process.env.DATABASE_SSL_REJECT_UNAUTHORIZED = 'true';
    assert.deepEqual(buildSslConfig('postgres://u:p@db.supabase.co:5432/postgres'), {
      rejectUnauthorized: true,
    });

    process.env.NODE_ENV = 'production';
    process.env.DATABASE_SSL_REJECT_UNAUTHORIZED = 'false';
    assert.deepEqual(buildSslConfig('postgres://u:p@db.supabase.co:5432/postgres'), {
      rejectUnauthorized: false,
    });

    assert.equal(buildSslConfig('postgres://u:p@127.0.0.1:5432/postgres'), false);
    assert.equal(buildSslConfig('postgres://u:p@db.supabase.co:5432/postgres?sslmode=disable'), false);
  } finally {
    if (origReject === undefined) delete process.env.DATABASE_SSL_REJECT_UNAUTHORIZED;
    else process.env.DATABASE_SSL_REJECT_UNAUTHORIZED = origReject;
    if (origNodeEnv === undefined) delete process.env.NODE_ENV;
    else process.env.NODE_ENV = origNodeEnv;
  }
});

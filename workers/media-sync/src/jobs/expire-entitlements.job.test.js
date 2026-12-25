import assert from 'node:assert/strict';
import net from 'node:net';
import test from 'node:test';
import { config } from '../config.js';
import { buildSslConfig, closePool } from '../db.js';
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

function buildCommandCompleteAndReady(tag) {
  const tagBuf = Buffer.from(`${tag}\0`, 'utf8');
  const ready = Buffer.from('I', 'ascii');
  return Buffer.concat([buildPgMessage('C', tagBuf), buildPgMessage('Z', ready)]);
}

function startMockPgServer(onQuery) {
  const server = net.createServer((socket) => {
    let startupDone = false;
    let buffer = Buffer.alloc(0);

    socket.on('data', (chunk) => {
      buffer = Buffer.concat([buffer, chunk]);
      while (buffer.length > 0) {
        if (!startupDone) {
          if (buffer.length < 4) return;
          const len = buffer.readInt32BE(0);
          if (buffer.length < len) return;
          const code = len >= 8 ? buffer.readInt32BE(4) : 0;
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
          const tag = onQuery(sql);
          socket.write(buildCommandCompleteAndReady(tag));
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
    });
  } finally {
    config.databaseUrl = originalDbUrl;
  }
});

test('runExpireEntitlementsJob executes subscription, offline download, and playback lease cleanup queries', async () => {
  const originalDbUrl = config.databaseUrl;
  const seenSql = [];
  const { server, port } = await startMockPgServer((sql) => {
    seenSql.push(sql);
    if (sql.includes('SET search_path')) return 'SET';
    if (sql.includes('movie.user_subscriptions')) return 'UPDATE 3';
    if (sql.includes('movie.offline_downloads')) return 'UPDATE 2';
    if (sql.includes('movie.playback_leases')) return 'DELETE 5';
    return 'SELECT 1';
  });

  await closePool();
  config.databaseUrl = `postgres://test:test@127.0.0.1:${port}/test?sslmode=disable`;

  try {
    const summary = await runExpireEntitlementsJob();
    assert.deepEqual(summary, {
      expiredSubscriptions: 3,
      expiredDownloads: 2,
      purgedLeases: 5,
    });
    assert.ok(seenSql.some((s) => s.includes('UPDATE movie.user_subscriptions')));
    assert.ok(seenSql.some((s) => s.includes('UPDATE movie.offline_downloads')));
    assert.ok(seenSql.some((s) => s.includes('DELETE FROM movie.playback_leases')));
  } finally {
    await closePool();
    config.databaseUrl = originalDbUrl;
    await new Promise((resolve) => server.close(resolve));
  }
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

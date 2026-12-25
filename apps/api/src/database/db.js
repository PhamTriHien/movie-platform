import pg from 'pg';
import { env, requireDatabaseUrl } from '../config/env.js';

const { Pool } = pg;

let pool = null;

function resolveSslRejectUnauthorized() {
  const raw = String(process.env.DATABASE_SSL_REJECT_UNAUTHORIZED ?? '').trim().toLowerCase();
  if (raw === 'true' || raw === '1') {
    return true;
  }
  if (raw === 'false' || raw === '0') {
    return false;
  }
  const currentNodeEnv = String(process.env.NODE_ENV || env.nodeEnv || 'development')
    .trim()
    .toLowerCase();
  return currentNodeEnv === 'production';
}

export function buildSslConfig(connectionString) {
  const rejectUnauthorized = resolveSslRejectUnauthorized();
  try {
    const url = new URL(connectionString);
    const sslMode = url.searchParams.get('sslmode');
    if (sslMode === 'disable') {
      return false;
    }
    const host = url.hostname.toLowerCase();
    if (host === 'localhost' || host === '127.0.0.1' || host === '::1') {
      return false;
    }
    return { rejectUnauthorized };
  } catch {
    const currentNodeEnv = String(process.env.NODE_ENV || env.nodeEnv || 'development')
      .trim()
      .toLowerCase();
    return currentNodeEnv === 'production' ? { rejectUnauthorized } : false;
  }
}

function getPool() {
  const connectionString = requireDatabaseUrl();
  if (!pool) {
    pool = new Pool({
      connectionString,
      ssl: buildSslConfig(connectionString),
      max: 20,
      idleTimeoutMillis: 30000,
      connectionTimeoutMillis: 10000,
    });

    pool.on('connect', (client) => {
      client.query('SET search_path TO movie, extensions, public').catch((err) => {
        console.error('Failed to set PostgreSQL search_path:', err.message);
      });
    });

    pool.on('error', (err) => {
      console.error('PostgreSQL pool error:', err.message);
    });
  }
  return pool;
}

export async function query(text, params = []) {
  return getPool().query(text, params);
}

export async function withTransaction(fn) {
  const client = await getPool().connect();
  try {
    await client.query('BEGIN');
    const result = await fn(client);
    await client.query('COMMIT');
    return result;
  } catch (err) {
    try {
      await client.query('ROLLBACK');
    } catch {
      // Ignore rollback errors after failed query
    }
    throw err;
  } finally {
    client.release();
  }
}

export async function ping() {
  if (!env.databaseUrl) {
    return false;
  }
  try {
    await getPool().query('SELECT 1');
    return true;
  } catch {
    return false;
  }
}

export async function closePool() {
  if (pool) {
    const active = pool;
    pool = null;
    await active.end();
  }
}

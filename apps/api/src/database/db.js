import pg from 'pg';
import { logger } from '../common/logger.js';
import { env, requireDatabaseUrl } from '../config/env.js';

const { Pool } = pg;
const STATEMENT_TIMEOUT_MS = 15_000;
const QUERY_TIMEOUT_MS = 15_000;
const SLOW_QUERY_THRESHOLD_MS = 1000;
const DEFAULT_SEARCH_PATH_SCHEMAS = ['movie', 'extensions', 'public'];
const SCHEMA_IDENT_RE = /^[a-z_][a-z0-9_]*$/i;

let pool = null;

function resolveSearchPathSchemas() {
  const raw = String(process.env.DATABASE_SEARCH_PATH ?? '').trim();
  if (!raw) {
    return DEFAULT_SEARCH_PATH_SCHEMAS;
  }
  const parsed = raw
    .split(',')
    .map((part) => part.trim())
    .filter((part) => SCHEMA_IDENT_RE.test(part));
  return parsed.length > 0 ? parsed : DEFAULT_SEARCH_PATH_SCHEMAS;
}

function supportsStartupSearchPathOption(connectionString) {
  try {
    const url = new URL(connectionString);
    if (url.searchParams.has('options')) {
      return false;
    }
    const host = url.hostname.toLowerCase();
    const port = url.port;
    if (host.includes('pooler.supabase.com') || port === '6543') {
      return false;
    }
    return true;
  } catch {
    return false;
  }
}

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
    const searchPathSchemas = resolveSearchPathSchemas();
    const searchPathCsv = searchPathSchemas.join(',');
    const searchPathSql = `SET search_path TO ${searchPathSchemas.join(', ')}`;
    const poolConfig = {
      connectionString,
      ssl: buildSslConfig(connectionString),
      max: 20,
      idleTimeoutMillis: 30000,
      connectionTimeoutMillis: 10000,
      statement_timeout: STATEMENT_TIMEOUT_MS,
      query_timeout: QUERY_TIMEOUT_MS,
    };
    if (supportsStartupSearchPathOption(connectionString)) {
      poolConfig.options = `-c search_path=${searchPathCsv}`;
    }

    pool = new Pool(poolConfig);

    pool.on('connect', (client) => {
      client.query(searchPathSql).catch((err) => {
        logger.error('db_search_path_error', { error: err?.message || String(err) });
      });
    });

    pool.on('error', (err) => {
      logger.error('db_pool_error', { error: err?.message || String(err) });
    });
  }
  return pool;
}

export async function query(text, params = []) {
  const startedAtNs = process.hrtime.bigint();
  try {
    return await getPool().query(text, params);
  } finally {
    const durationMs = Math.round(Number(process.hrtime.bigint() - startedAtNs) / 1e6);
    if (durationMs > SLOW_QUERY_THRESHOLD_MS) {
      const rawSql = typeof text === 'string' ? text : String(text?.text || '');
      logger.warn('db_slow_query', {
        durationMs,
        sqlPreview: rawSql.replace(/\s+/g, ' ').trim().slice(0, 160),
      });
    }
  }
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

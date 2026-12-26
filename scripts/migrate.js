#!/usr/bin/env node
import crypto from 'node:crypto';
import fs from 'node:fs';
import fsp from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import pg from 'pg';

const { Client } = pg;

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const REPO_ROOT = path.resolve(__dirname, '..');
const DEFAULT_MIGRATIONS_DIR = path.join(REPO_ROOT, 'infra', 'supabase', 'migrations');
const MIGRATION_ADVISORY_LOCK_CLASS_ID = 1836021349;
const MIGRATION_ADVISORY_LOCK_OBJ_ID = 1001;

export function computeMigrationChecksum(sql) {
  return crypto.createHash('sha256').update(String(sql), 'utf8').digest('hex');
}

function loadEnvFileIfPresent(filePath) {
  if (!fs.existsSync(filePath)) {
    return;
  }
  const content = fs.readFileSync(filePath, 'utf8');
  for (const rawLine of content.split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!line || line.startsWith('#')) continue;
    const eqIndex = line.indexOf('=');
    if (eqIndex <= 0) continue;
    const key = line.slice(0, eqIndex).trim();
    if (!key || Object.hasOwn(process.env, key)) continue;
    let value = line.slice(eqIndex + 1).trim();
    if (
      (value.startsWith('"') && value.endsWith('"')) ||
      (value.startsWith("'") && value.endsWith("'"))
    ) {
      value = value.slice(1, -1);
    }
    process.env[key] = value;
  }
}

export function buildSslConfig(connectionString) {
  const rawReject = String(process.env.DATABASE_SSL_REJECT_UNAUTHORIZED ?? '').trim().toLowerCase();
  const rejectUnauthorized =
    rawReject === 'true' || rawReject === '1'
      ? true
      : rawReject === 'false' || rawReject === '0'
        ? false
        : String(process.env.NODE_ENV || '').trim().toLowerCase() === 'production';

  try {
    const url = new URL(connectionString);
    if (url.searchParams.get('sslmode') === 'disable') {
      return false;
    }
    const host = url.hostname.toLowerCase();
    if (host === 'localhost' || host === '127.0.0.1' || host === '::1') {
      return false;
    }
    return { rejectUnauthorized };
  } catch {
    return false;
  }
}

export function parseCliArgs(argv) {
  const flags = {
    status: false,
    dryRun: false,
    help: false,
    migrationsDir: DEFAULT_MIGRATIONS_DIR,
  };

  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === '--status') {
      flags.status = true;
    } else if (arg === '--dry-run') {
      flags.dryRun = true;
    } else if (arg === '--help' || arg === '-h') {
      flags.help = true;
    } else if (arg === '--dir' && argv[i + 1]) {
      flags.migrationsDir = path.resolve(argv[i + 1]);
      i += 1;
    } else {
      throw new Error(`Unknown argument: ${arg}`);
    }
  }

  return flags;
}

export async function listMigrationFiles(migrationsDir = DEFAULT_MIGRATIONS_DIR) {
  const entries = await fsp.readdir(migrationsDir, { withFileTypes: true });
  return entries
    .filter((entry) => entry.isFile() && entry.name.toLowerCase().endsWith('.sql'))
    .map((entry) => entry.name)
    .sort((a, b) => a.localeCompare(b));
}

export function computePendingMigrations(allFiles, appliedSet) {
  return allFiles.filter((filename) => !appliedSet.has(filename));
}

async function ensureMigrationsTable(client) {
  await client.query('CREATE SCHEMA IF NOT EXISTS movie');
  await client.query(`
    CREATE TABLE IF NOT EXISTS movie.schema_migrations (
      filename text PRIMARY KEY,
      applied_at timestamptz NOT NULL DEFAULT now(),
      checksum text
    )
  `);
  await client.query(
    'ALTER TABLE movie.schema_migrations ADD COLUMN IF NOT EXISTS checksum text'
  );
}

async function fetchAppliedMigrations(client, { createIfMissing }) {
  let hasChecksumColumn = true;
  if (createIfMissing) {
    await ensureMigrationsTable(client);
  } else {
    const existsRes = await client.query(`SELECT to_regclass('movie.schema_migrations') AS reg`);
    if (!existsRes.rows[0]?.reg) {
      return new Map();
    }
    const colRes = await client.query(
      `SELECT 1
       FROM information_schema.columns
       WHERE table_schema = 'movie'
         AND table_name = 'schema_migrations'
         AND column_name = 'checksum'`
    );
    hasChecksumColumn = colRes.rowCount > 0;
  }
  const result = await client.query(
    hasChecksumColumn
      ? 'SELECT filename, applied_at, checksum FROM movie.schema_migrations ORDER BY filename ASC'
      : 'SELECT filename, applied_at FROM movie.schema_migrations ORDER BY filename ASC'
  );
  const map = new Map();
  for (const row of result.rows) {
    map.set(row.filename, {
      appliedAt: row.applied_at,
      checksum: hasChecksumColumn ? row.checksum ?? null : null,
    });
  }
  return map;
}

function printUsage() {
  console.log(`Usage: node scripts/migrate.js [--status | --dry-run] [--dir <path>]

Options:
  --status    Show applied and pending SQL migrations without modifying the database.
  --dry-run   List pending SQL migrations that would be applied without executing them.
  --dir       Override migration directory (default: infra/supabase/migrations).
  -h, --help  Show this help message.

Environment:
  DATABASE_URL  PostgreSQL connection string (required).`);
}

export async function runMigrations({
  databaseUrl,
  migrationsDir = DEFAULT_MIGRATIONS_DIR,
  status = false,
  dryRun = false,
} = {}) {
  if (!databaseUrl || !String(databaseUrl).trim()) {
    throw new Error('DATABASE_URL environment variable is required.');
  }

  const allFiles = await listMigrationFiles(migrationsDir);
  const client = new Client({
    connectionString: databaseUrl,
    ssl: buildSslConfig(databaseUrl),
    connectionTimeoutMillis: 10_000,
  });

  await client.connect();
  let advisoryLockAcquired = false;
  try {
    const readOnlyMode = status || dryRun;
    if (!readOnlyMode) {
      await client.query('SELECT pg_advisory_lock($1, $2)', [
        MIGRATION_ADVISORY_LOCK_CLASS_ID,
        MIGRATION_ADVISORY_LOCK_OBJ_ID,
      ]);
      advisoryLockAcquired = true;
    }

    const appliedMap = await fetchAppliedMigrations(client, { createIfMissing: !readOnlyMode });
    const pending = computePendingMigrations(allFiles, appliedMap);

    if (status) {
      console.log(`Migrations directory: ${migrationsDir}`);
      console.log(`Total: ${allFiles.length} | Applied: ${appliedMap.size} | Pending: ${pending.length}`);
      for (const file of allFiles) {
        const record = appliedMap.get(file);
        let marker = 'PENDING';
        if (record) {
          const sql = await fsp.readFile(path.join(migrationsDir, file), 'utf8');
          const actualChecksum = computeMigrationChecksum(sql);
          const mismatch = record.checksum && record.checksum !== actualChecksum;
          marker = `APPLIED (${new Date(record.appliedAt).toISOString()})${mismatch ? ' [CHECKSUM MISMATCH]' : ''}`;
        }
        console.log(`  [${marker}] ${file}`);
      }
      return { total: allFiles.length, applied: appliedMap.size, pending };
    }

    if (dryRun) {
      console.log(`[dry-run] Pending migrations (${pending.length}/${allFiles.length}):`);
      for (const file of pending) {
        console.log(`  - ${file}`);
      }
      return { total: allFiles.length, applied: appliedMap.size, pending, dryRun: true };
    }

    for (const filename of allFiles) {
      const record = appliedMap.get(filename);
      if (!record) continue;
      const sql = await fsp.readFile(path.join(migrationsDir, filename), 'utf8');
      const actualChecksum = computeMigrationChecksum(sql);
      if (record.checksum && record.checksum !== actualChecksum) {
        throw new Error(
          `Migration checksum mismatch for ${filename}: expected ${record.checksum}, got ${actualChecksum}`
        );
      }
      if (!record.checksum) {
        await client.query(
          'UPDATE movie.schema_migrations SET checksum = $2 WHERE filename = $1 AND checksum IS NULL',
          [filename, actualChecksum]
        );
      }
    }

    if (pending.length === 0) {
      console.log(`Database is up to date (${allFiles.length} migrations applied).`);
      return { total: allFiles.length, applied: appliedMap.size, newlyApplied: [] };
    }

    const newlyApplied = [];
    for (const filename of pending) {
      const fullPath = path.join(migrationsDir, filename);
      const sql = await fsp.readFile(fullPath, 'utf8');
      const checksum = computeMigrationChecksum(sql);
      console.log(`Applying ${filename}...`);
      await client.query('BEGIN');
      try {
        await client.query(sql);
        await client.query(
          `INSERT INTO movie.schema_migrations (filename, checksum)
           VALUES ($1, $2)
           ON CONFLICT (filename)
           DO UPDATE SET checksum = COALESCE(movie.schema_migrations.checksum, EXCLUDED.checksum)`,
          [filename, checksum]
        );
        await client.query('COMMIT');
        newlyApplied.push(filename);
      } catch (err) {
        try {
          await client.query('ROLLBACK');
        } catch {
          // Ignore rollback failure
        }
        throw new Error(`Migration failed in ${filename}: ${err.message}`, { cause: err });
      }
    }

    console.log(`Applied ${newlyApplied.length} migration(s) successfully.`);
    return {
      total: allFiles.length,
      applied: appliedMap.size + newlyApplied.length,
      newlyApplied,
    };
  } finally {
    if (advisoryLockAcquired) {
      await client
        .query('SELECT pg_advisory_unlock($1, $2)', [
          MIGRATION_ADVISORY_LOCK_CLASS_ID,
          MIGRATION_ADVISORY_LOCK_OBJ_ID,
        ])
        .catch(() => {});
    }
    await client.end();
  }
}

async function main() {
  loadEnvFileIfPresent(path.join(REPO_ROOT, '.env'));
  loadEnvFileIfPresent(path.join(REPO_ROOT, 'apps', 'api', '.env'));

  const flags = parseCliArgs(process.argv.slice(2));
  if (flags.help) {
    printUsage();
    return;
  }

  await runMigrations({
    databaseUrl: process.env.DATABASE_URL,
    migrationsDir: flags.migrationsDir,
    status: flags.status,
    dryRun: flags.dryRun,
  });
}

if (process.argv[1] && path.resolve(process.argv[1]) === __filename) {
  main().catch((err) => {
    console.error(err.message);
    process.exit(1);
  });
}

#!/usr/bin/env node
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
      applied_at timestamptz NOT NULL DEFAULT now()
    )
  `);
}

async function fetchAppliedMigrations(client, { createIfMissing }) {
  if (createIfMissing) {
    await ensureMigrationsTable(client);
  } else {
    const existsRes = await client.query(`SELECT to_regclass('movie.schema_migrations') AS reg`);
    if (!existsRes.rows[0]?.reg) {
      return new Map();
    }
  }
  const result = await client.query(
    'SELECT filename, applied_at FROM movie.schema_migrations ORDER BY filename ASC'
  );
  const map = new Map();
  for (const row of result.rows) {
    map.set(row.filename, row.applied_at);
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
  try {
    const readOnlyMode = status || dryRun;
    const appliedMap = await fetchAppliedMigrations(client, { createIfMissing: !readOnlyMode });
    const pending = computePendingMigrations(allFiles, appliedMap);

    if (status) {
      console.log(`Migrations directory: ${migrationsDir}`);
      console.log(`Total: ${allFiles.length} | Applied: ${appliedMap.size} | Pending: ${pending.length}`);
      for (const file of allFiles) {
        const appliedAt = appliedMap.get(file);
        const marker = appliedAt ? `APPLIED (${new Date(appliedAt).toISOString()})` : 'PENDING';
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

    if (pending.length === 0) {
      console.log(`Database is up to date (${allFiles.length} migrations applied).`);
      return { total: allFiles.length, applied: appliedMap.size, newlyApplied: [] };
    }

    const newlyApplied = [];
    for (const filename of pending) {
      const fullPath = path.join(migrationsDir, filename);
      const sql = await fsp.readFile(fullPath, 'utf8');
      console.log(`Applying ${filename}...`);
      await client.query('BEGIN');
      try {
        await client.query(sql);
        await client.query(
          'INSERT INTO movie.schema_migrations (filename) VALUES ($1) ON CONFLICT (filename) DO NOTHING',
          [filename]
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

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import dotenv from 'dotenv';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rootEnvPath = path.resolve(__dirname, '../../../.env');

if (fs.existsSync(rootEnvPath)) {
  dotenv.config({ path: rootEnvPath, quiet: true });
}

function parsePositiveInt(raw, fallback) {
  const parsed = Number.parseInt(String(raw ?? ''), 10);
  return Number.isInteger(parsed) && parsed >= 1 ? parsed : fallback;
}

export const config = {
  nodeEnv: (process.env.NODE_ENV || 'development').trim(),
  databaseUrl: (process.env.DATABASE_URL || '').trim(),
  redisUrl: (process.env.REDIS_URL || '').trim(),
  meilisearchHost: (process.env.MEILISEARCH_HOST || '').trim().replace(/\/+$/, ''),
  meilisearchApiKey: (process.env.MEILISEARCH_API_KEY || '').trim(),
  externalCatalogApiUrl: (process.env.EXTERNAL_CATALOG_API_URL || '').trim(),
  tmdbApiKey: (process.env.TMDB_API_KEY || '').trim(),
  phimApiBaseUrl: (process.env.PHIMAPI_BASE_URL || 'https://phimapi.com').trim().replace(/\/+$/, ''),
  phimApiSyncPages: parsePositiveInt(process.env.PHIMAPI_SYNC_PAGES, 1),
  nguoncBaseUrl: (process.env.NGUONC_BASE_URL || 'https://phim.nguonc.com').trim().replace(/\/+$/, ''),
  nguoncSyncPages: parsePositiveInt(process.env.NGUONC_SYNC_PAGES, 1),
  enableInternetArchive: process.env.ENABLE_INTERNET_ARCHIVE === 'true',
};

import { Router } from 'express';
import * as redis from '../cache/redis.js';
import { env } from '../config/env.js';
import * as db from '../database/db.js';
import { pingMeilisearch } from '../modules/search/search.service.js';

export const healthRouter = Router();

healthRouter.get('/', async (_req, res) => {
  const [database, redisOk, meilisearch] = await Promise.all([
    db.ping(),
    redis.ping(),
    pingMeilisearch(),
  ]);

  const mode = env.hasDatabaseUrl
    ? 'database'
    : (env.supabaseRestEnabled ? 'supabase_rest' : 'live_only');

  res.json({
    status: database || env.phimApiBaseUrl ? 'ok' : 'degraded',
    mode,
    database,
    supabaseRest: Boolean(env.supabaseRestEnabled),
    redis: redisOk,
    meilisearch,
    timestamp: new Date().toISOString(),
  });
});

import { Router } from 'express';
import * as redis from '../cache/redis.js';
import { env } from '../config/env.js';
import * as db from '../database/db.js';
import { pingMeilisearch } from '../modules/search/search.service.js';

export const healthRouter = Router();

const SUPABASE_PING_TTL_MS = 15_000;
const SUPABASE_PING_TIMEOUT_MS = 4_000;

let supabasePingCache = {
  url: '',
  ok: false,
  latencyMs: null,
  checkedAtMs: 0,
};

export function clearHealthPingCacheForTests() {
  supabasePingCache = {
    url: '',
    ok: false,
    latencyMs: null,
    checkedAtMs: 0,
  };
}

async function pingSupabaseRest() {
  if (!env.supabaseRestEnabled || !env.supabaseUrl || !env.supabasePublishableKey) {
    return { configured: false, ok: false, latencyMs: null };
  }
  const nowMs = Date.now();
  if (
    supabasePingCache.url === env.supabaseUrl &&
    nowMs - supabasePingCache.checkedAtMs < SUPABASE_PING_TTL_MS
  ) {
    return {
      configured: true,
      ok: supabasePingCache.ok,
      latencyMs: supabasePingCache.latencyMs,
      cached: true,
    };
  }

  const endpoint = `${env.supabaseUrl}/rest/v1/plans?select=code&limit=1`;
  const headers = {
    apikey: env.supabasePublishableKey,
    Authorization: `Bearer ${env.supabasePublishableKey}`,
    'Accept-Profile': 'movie',
  };
  const startedAt = Date.now();
  let ok = false;
  try {
    let response = await fetch(endpoint, {
      method: 'HEAD',
      headers,
      signal: AbortSignal.timeout(SUPABASE_PING_TIMEOUT_MS),
    });
    if (response.status === 405 || response.status === 501) {
      response = await fetch(endpoint, {
        method: 'GET',
        headers,
        signal: AbortSignal.timeout(SUPABASE_PING_TIMEOUT_MS),
      });
    }
    response.body?.cancel?.().catch(() => {});
    ok = response.ok;
  } catch {
    ok = false;
  }
  const latencyMs = Date.now() - startedAt;
  supabasePingCache = {
    url: env.supabaseUrl,
    ok,
    latencyMs,
    checkedAtMs: Date.now(),
  };
  return { configured: true, ok, latencyMs, cached: false };
}

async function collectDiagnostics() {
  const diagnostics = {};
  try {
    const [playbackMod, prewarmMod] = await Promise.all([
      import('../modules/playback/playback.service.js'),
      import('../modules/playback/hls-prewarm.cache.js'),
    ]);
    if (typeof playbackMod.getPlaybackHealthDiagnostics === 'function') {
      diagnostics.playback = playbackMod.getPlaybackHealthDiagnostics();
    }
    if (typeof prewarmMod.getHlsPrewarmStats === 'function') {
      diagnostics.hlsPrewarm = prewarmMod.getHlsPrewarmStats();
    }
  } catch {
    // Diagnostics are non-fatal
  }

  try {
    const sourcesMod = await import('../integrations/video-provider/aggregator.sources.js');
    if (typeof sourcesMod.getCatalogSourcesStatus === 'function') {
      const list = sourcesMod.getCatalogSourcesStatus();
      if (Array.isArray(list)) {
        let enabled = 0;
        let degraded = 0;
        for (const item of list) {
          if (item?.enabled !== false) enabled += 1;
          if (item?.healthy === false || item?.status === 'degraded' || item?.circuitOpen) {
            degraded += 1;
          }
        }
        diagnostics.providers = {
          total: list.length,
          enabled,
          degraded,
        };
      }
    }
  } catch {
    // Diagnostics are non-fatal
  }

  return diagnostics;
}

healthRouter.get('/', async (_req, res) => {
  const [database, redisOk, meilisearch, supabaseRestCheck, diagnostics] = await Promise.all([
    db.ping(),
    redis.ping(),
    pingMeilisearch(),
    pingSupabaseRest(),
    collectDiagnostics(),
  ]);

  const mode = env.hasDatabaseUrl
    ? 'database'
    : env.supabaseRestEnabled
      ? 'supabase_rest'
      : 'live_only';

  const redisConfigured = redis.isConfigured();
  const redisHealthy = !redisConfigured || redisOk;

  let isHealthy = false;
  if (mode === 'database') {
    isHealthy = Boolean(database) && redisHealthy;
  } else if (mode === 'supabase_rest') {
    isHealthy = Boolean(supabaseRestCheck.ok) && redisHealthy;
  } else {
    isHealthy = Boolean(env.phimApiBaseUrl) && redisHealthy;
  }

  const mem = process.memoryUsage();
  const memory = {
    rssMb: Math.round((mem.rss / (1024 * 1024)) * 10) / 10,
    heapUsedMb: Math.round((mem.heapUsed / (1024 * 1024)) * 10) / 10,
  };

  res.json({
    status: isHealthy ? 'ok' : 'degraded',
    mode,
    database,
    supabaseRest: Boolean(supabaseRestCheck.ok),
    redis: redisOk,
    meilisearch,
    uptimeSeconds: Math.floor(process.uptime()),
    memory,
    checks: {
      database: { configured: Boolean(env.hasDatabaseUrl), ok: Boolean(database) },
      redis: { configured: redisConfigured, ok: Boolean(redisOk) },
      supabaseRest: {
        configured: Boolean(supabaseRestCheck.configured),
        ok: Boolean(supabaseRestCheck.ok),
        ...(supabaseRestCheck.latencyMs !== null ? { latencyMs: supabaseRestCheck.latencyMs } : {}),
      },
      meilisearch: { configured: Boolean(env.meilisearchHost), ok: Boolean(meilisearch) },
    },
    diagnostics,
    timestamp: new Date().toISOString(),
  });
});

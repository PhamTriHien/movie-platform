import { Router } from 'express';
import * as redis from '../cache/redis.js';
import { getActiveSseStats } from '../common/events.bus.js';
import { getHttpMetricsSnapshot } from '../common/http-metrics.js';
import { env } from '../config/env.js';
import * as db from '../database/db.js';
import { getProviderHealthSummary } from '../integrations/video-provider/provider-utils.js';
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
    const playbackMod = await import('../modules/playback/playback.service.js');
    if (typeof playbackMod.getPlaybackHealthDiagnostics === 'function') {
      diagnostics.playback = playbackMod.getPlaybackHealthDiagnostics();
    }
    if (typeof playbackMod.getCdnHealthSummary === 'function') {
      diagnostics.cdn = playbackMod.getCdnHealthSummary();
    }
  } catch {
    // Diagnostics are non-fatal
  }

  try {
    const sourcesMod = await import('../integrations/video-provider/aggregator.sources.js');
    const list =
      typeof sourcesMod.getCatalogSourcesStatus === 'function'
        ? sourcesMod.getCatalogSourcesStatus()
        : [];
    const healthSummary = getProviderHealthSummary();
    const degradedKeys = new Set();
    const circuitOpenKeys = new Set();

    let enabled = 0;
    if (Array.isArray(list)) {
      for (const item of list) {
        if (item?.available !== false && item?.enabled !== false) {
          enabled += 1;
        }
        const key = typeof item?.key === 'string' ? item.key.trim().toLowerCase() : '';
        if (item?.circuitOpen) {
          if (key) {
            circuitOpenKeys.add(key);
            degradedKeys.add(key);
          }
        } else if (item?.healthy === false || item?.status === 'degraded') {
          if (key) {
            degradedKeys.add(key);
          }
        }
      }
    }

    const slowEntries = [];
    for (const [providerKey, stats] of Object.entries(healthSummary)) {
      if (!stats || typeof stats !== 'object') continue;
      if (stats.state === 'open') {
        circuitOpenKeys.add(providerKey);
        degradedKeys.add(providerKey);
      } else if (stats.state === 'half-open' || stats.consecutiveFailures > 0) {
        degradedKeys.add(providerKey);
      }
      if (typeof stats.emaLatencyMs === 'number' && Number.isFinite(stats.emaLatencyMs)) {
        slowEntries.push({
          providerKey,
          emaLatencyMs: stats.emaLatencyMs,
          state: stats.state,
          failures: stats.failures,
          successes: stats.successes,
        });
      }
    }

    slowEntries.sort((a, b) => b.emaLatencyMs - a.emaLatencyMs);

    const degraded = degradedKeys.size;
    const circuitOpen = circuitOpenKeys.size;
    const healthy = Math.max(0, enabled - degraded);

    diagnostics.providers = {
      total: Array.isArray(list) ? list.length : 0,
      enabled,
      healthy,
      degraded,
      circuitOpen,
      topSlow: slowEntries.slice(0, 5),
    };
  } catch {
    // Diagnostics are non-fatal
  }

  const { routes: _routes, ...httpSummary } = getHttpMetricsSnapshot();
  diagnostics.http = httpSummary;
  diagnostics.sse = getActiveSseStats();

  return diagnostics;
}

export async function getHealthSnapshot() {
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

  return {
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
  };
}

healthRouter.get('/', async (_req, res) => {
  const snapshot = await getHealthSnapshot();
  const statusCode = snapshot.status === 'degraded' ? 503 : 200;
  res.status(statusCode).json(snapshot);
});

import { HttpError } from '../../common/errors.js';
import { fetchWithSafeRedirects } from '../../common/ssrf.js';

const MAX_TRACKED_ORIGINS = 200;
const MAX_PROBE_CACHE_ENTRIES = 200;
const DECAY_HALF_LIFE_MS = 10 * 60 * 1000;
const STALE_ORIGIN_TTL_MS = 30 * 60 * 1000;
const PROBE_CACHE_TTL_MS = 60 * 1000;
const DEFAULT_PROBE_TIMEOUT_MS = 1200;
const MAX_PROBED_CANDIDATES = 4;
const EMA_ALPHA = 0.3;
const NEUTRAL_HEALTH_SCORE = 75;

const originStats = new Map();
const manifestProbeCache = new Map();
const inFlightProbes = new Map();

export function extractCdnOrigin(rawUrl) {
  if (typeof rawUrl !== 'string' || !rawUrl.trim()) {
    return null;
  }
  try {
    const parsed = new URL(rawUrl.trim());
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
      return null;
    }
    return parsed.origin.toLowerCase();
  } catch {
    return null;
  }
}

function getDecayFactor(ageMs) {
  if (!Number.isFinite(ageMs) || ageMs <= 0) {
    return 1;
  }
  return Math.pow(0.5, ageMs / DECAY_HALF_LIFE_MS);
}

function decayOriginEntry(entry, nowMs) {
  const ageMs = Math.max(0, nowMs - entry.lastUpdatedAt);
  if (ageMs <= 0) {
    return;
  }
  const factor = getDecayFactor(ageMs);
  entry.successCount *= factor;
  entry.errorCount *= factor;
  entry.stallCount *= factor;
  if (entry.successCount + entry.errorCount + entry.stallCount < 0.01) {
    entry.successCount = 0;
    entry.errorCount = 0;
    entry.stallCount = 0;
    entry.emaLatencyMs = null;
  }
  entry.lastUpdatedAt = nowMs;
}

function computeOriginMetrics(entry, nowMs = Date.now()) {
  if (!entry) {
    return {
      healthScore: NEUTRAL_HEALTH_SCORE,
      latencyMs: null,
      sampleCount: 0,
      errorRate: 0,
      stallCount: 0,
    };
  }

  const ageMs = Math.max(0, nowMs - entry.lastUpdatedAt);
  if (ageMs >= STALE_ORIGIN_TTL_MS) {
    return {
      healthScore: NEUTRAL_HEALTH_SCORE,
      latencyMs: null,
      sampleCount: 0,
      errorRate: 0,
      stallCount: 0,
    };
  }

  const factor = getDecayFactor(ageMs);
  const okCount = entry.successCount * factor;
  const errCount = entry.errorCount * factor;
  const stallCount = entry.stallCount * factor;
  const total = okCount + errCount + stallCount;

  if (total < 0.05) {
    return {
      healthScore: NEUTRAL_HEALTH_SCORE,
      latencyMs: null,
      sampleCount: 0,
      errorRate: 0,
      stallCount: 0,
    };
  }

  const successRatio = okCount / total;
  const reliabilityScore = ((okCount + 0.5) / (total + 1.0)) * 70;

  let rawLatencyBonus = 15;
  const latencyMs =
    typeof entry.emaLatencyMs === 'number' && Number.isFinite(entry.emaLatencyMs)
      ? Math.round(entry.emaLatencyMs)
      : null;
  if (latencyMs !== null) {
    if (latencyMs <= 150) {
      rawLatencyBonus = 30;
    } else if (latencyMs >= 2500) {
      rawLatencyBonus = 0;
    } else {
      rawLatencyBonus = 30 * (1 - (latencyMs - 150) / 2350);
    }
  }
  const latencyScore = rawLatencyBonus * successRatio;
  const stallPenalty = Math.min(25, stallCount * 10);
  const healthScore = Math.max(
    0,
    Math.min(100, Math.round(reliabilityScore + latencyScore - stallPenalty))
  );

  return {
    healthScore,
    latencyMs,
    sampleCount: Math.round(total * 10) / 10,
    errorRate: Math.round(((errCount + stallCount) / total) * 1000) / 1000,
    stallCount: Math.round(stallCount * 10) / 10,
  };
}

function setBoundedLru(map, key, value, maxSize) {
  if (map.has(key)) {
    map.delete(key);
  } else if (map.size >= maxSize) {
    const oldestKey = map.keys().next().value;
    if (oldestKey !== undefined) {
      map.delete(oldestKey);
    }
  }
  map.set(key, value);
}

export function recordCdnOutcome(
  url,
  { ok = true, latencyMs = null, statusCode = null, stalled = false, nowMs = Date.now() } = {}
) {
  const origin = extractCdnOrigin(url);
  if (!origin) {
    return null;
  }

  let entry = originStats.get(origin);
  if (!entry || nowMs - entry.lastUpdatedAt >= STALE_ORIGIN_TTL_MS) {
    entry = {
      origin,
      emaLatencyMs: null,
      successCount: 0,
      errorCount: 0,
      stallCount: 0,
      lastStatusCode: null,
      lastUpdatedAt: nowMs,
    };
  } else {
    decayOriginEntry(entry, nowMs);
  }

  if (stalled) {
    entry.stallCount += 1;
  } else if (ok) {
    entry.successCount += 1;
  } else {
    entry.errorCount += 1;
  }

  if (statusCode !== null && statusCode !== undefined && Number.isFinite(Number(statusCode))) {
    entry.lastStatusCode = Number(statusCode);
  }

  if (ok && !stalled && latencyMs !== null && latencyMs !== undefined) {
    const parsedLat = Number(latencyMs);
    if (Number.isFinite(parsedLat) && parsedLat >= 0) {
      const clampedLat = Math.min(60_000, parsedLat);
      entry.emaLatencyMs =
        entry.emaLatencyMs === null
          ? clampedLat
          : entry.emaLatencyMs * (1 - EMA_ALPHA) + clampedLat * EMA_ALPHA;
    }
  }

  entry.lastUpdatedAt = nowMs;
  setBoundedLru(originStats, origin, entry, MAX_TRACKED_ORIGINS);

  const metrics = computeOriginMetrics(entry, nowMs);
  return {
    origin,
    healthScore: metrics.healthScore,
    latencyMs: metrics.latencyMs,
  };
}

export function getCdnOriginHealth(url, nowMs = Date.now()) {
  const origin = extractCdnOrigin(url);
  if (!origin) {
    return {
      origin: null,
      healthScore: null,
      latencyMs: null,
      sampleCount: 0,
      errorRate: 0,
      stallCount: 0,
    };
  }
  const entry = originStats.get(origin);
  if (entry && nowMs - entry.lastUpdatedAt >= STALE_ORIGIN_TTL_MS) {
    originStats.delete(origin);
    return {
      origin,
      healthScore: NEUTRAL_HEALTH_SCORE,
      latencyMs: null,
      sampleCount: 0,
      errorRate: 0,
      stallCount: 0,
    };
  }
  const metrics = computeOriginMetrics(entry, nowMs);
  return {
    origin,
    ...metrics,
  };
}

export async function probeManifestHealth(
  url,
  { headers = {}, timeoutMs = DEFAULT_PROBE_TIMEOUT_MS } = {}
) {
  const origin = extractCdnOrigin(url);
  if (!origin) {
    return { ok: null, statusCode: null, latencyMs: null, healthScore: null, cached: false };
  }

  const cacheKey = String(url).trim();
  const nowMs = Date.now();
  const cached = manifestProbeCache.get(cacheKey);
  if (cached && cached.expiresAt > nowMs) {
    const currentHealth = getCdnOriginHealth(cacheKey, nowMs);
    return {
      ...cached.value,
      healthScore: currentHealth.healthScore,
      latencyMs: currentHealth.latencyMs ?? cached.value.latencyMs,
      cached: true,
    };
  }
  if (cached) {
    manifestProbeCache.delete(cacheKey);
  }

  if (inFlightProbes.has(cacheKey)) {
    return inFlightProbes.get(cacheKey);
  }

  const safeTimeout = Math.max(100, Math.min(5000, Number(timeoutMs) || DEFAULT_PROBE_TIMEOUT_MS));
  const task = (async () => {
    const startedAt = Date.now();
    try {
      let { response } = await fetchWithSafeRedirects(cacheKey, {
        method: 'HEAD',
        headers,
        maxRedirects: 3,
        timeoutMs: safeTimeout,
      });
      if (response.status === 405 || response.status === 501) {
        response.body?.cancel?.().catch(() => {});
        const elapsed = Date.now() - startedAt;
        const remainingTimeout = Math.max(200, safeTimeout - elapsed);
        const fallback = await fetchWithSafeRedirects(cacheKey, {
          method: 'GET',
          headers: { ...headers, range: 'bytes=0-1023' },
          maxRedirects: 3,
          timeoutMs: remainingTimeout,
        });
        response = fallback.response;
      }
      response.body?.cancel?.().catch(() => {});
      const latencyMs = Math.max(1, Date.now() - startedAt);
      const ok = Boolean(response.ok);
      const outcome = recordCdnOutcome(cacheKey, {
        ok,
        latencyMs,
        statusCode: response.status,
      });
      const result = {
        ok,
        statusCode: response.status,
        latencyMs: ok ? outcome?.latencyMs ?? latencyMs : null,
        healthScore: outcome?.healthScore ?? NEUTRAL_HEALTH_SCORE,
        cached: false,
      };
      setBoundedLru(
        manifestProbeCache,
        cacheKey,
        { expiresAt: Date.now() + PROBE_CACHE_TTL_MS, value: result },
        MAX_PROBE_CACHE_ENTRIES
      );
      return result;
    } catch (err) {
      if (err instanceof HttpError && err.statusCode === 403) {
        return {
          ok: false,
          blocked: true,
          statusCode: 403,
          latencyMs: null,
          healthScore: 0,
          cached: false,
        };
      }
      const latencyMs = Math.max(1, Date.now() - startedAt);
      const outcome = recordCdnOutcome(cacheKey, {
        ok: false,
        latencyMs,
        statusCode: 0,
      });
      const result = {
        ok: false,
        statusCode: 0,
        latencyMs: null,
        healthScore: outcome?.healthScore ?? 20,
        cached: false,
      };
      setBoundedLru(
        manifestProbeCache,
        cacheKey,
        { expiresAt: Date.now() + PROBE_CACHE_TTL_MS, value: result },
        MAX_PROBE_CACHE_ENTRIES
      );
      return result;
    }
  })().finally(() => {
    inFlightProbes.delete(cacheKey);
  });

  inFlightProbes.set(cacheKey, task);
  return task;
}

export async function rankPlaybackCandidates(
  candidates,
  {
    preferredLanguage = null,
    headers = {},
    matchLanguageFn = null,
    probeTimeoutMs = DEFAULT_PROBE_TIMEOUT_MS,
    enableProbe = true,
  } = {}
) {
  if (!Array.isArray(candidates) || candidates.length === 0) {
    return [];
  }

  const playableTargets = [];
  const seenUrls = new Set();
  for (const item of candidates) {
    const isEmbed = Boolean(item?.isEmbed) || item?.streamType === 'embed';
    const url = typeof item?.manifestUrl === 'string' ? item.manifestUrl.trim() : '';
    if (!isEmbed && extractCdnOrigin(url) && !seenUrls.has(url)) {
      seenUrls.add(url);
      const candidateHeaders =
        item?.headers && typeof item.headers === 'object'
          ? { ...headers, ...item.headers }
          : headers;
      playableTargets.push({ url, headers: candidateHeaders });
    }
  }

  const probeResults = new Map();
  if (enableProbe && playableTargets.length > 1) {
    const targets = playableTargets.slice(0, MAX_PROBED_CANDIDATES);
    const settled = await Promise.all(
      targets.map(async (target) => {
        const res = await probeManifestHealth(target.url, {
          headers: target.headers,
          timeoutMs: probeTimeoutMs,
        });
        return [target.url, res];
      })
    );
    for (const [url, res] of settled) {
      probeResults.set(url, res);
    }
  }

  const nowMs = Date.now();
  const decorated = candidates.map((item, idx) => {
    const isEmbed = Boolean(item?.isEmbed) || item?.streamType === 'embed';
    const url = typeof item?.manifestUrl === 'string' ? item.manifestUrl.trim() : '';
    const langMatch =
      preferredLanguage && typeof matchLanguageFn === 'function'
        ? matchLanguageFn(item.source, preferredLanguage)
          ? 1
          : 0
        : 0;
    if (isEmbed || !extractCdnOrigin(url)) {
      return {
        ...item,
        idx,
        isEmbed: true,
        langMatch,
        probeOk: null,
        healthScore: null,
        latencyMs: null,
      };
    }
    const originHealth = getCdnOriginHealth(url, nowMs);
    const probe = probeResults.get(url) || null;
    return {
      ...item,
      idx,
      isEmbed: false,
      langMatch,
      probeOk: probe ? probe.ok : null,
      healthScore: originHealth.healthScore,
      latencyMs: originHealth.latencyMs,
    };
  });

  if (decorated.length <= 1) {
    return decorated;
  }

  decorated.sort((a, b) => {
    if (b.langMatch !== a.langMatch) {
      return b.langMatch - a.langMatch;
    }
    if (!a.isEmbed && !b.isEmbed) {
      if (a.probeOk === true && b.probeOk === false) return -1;
      if (b.probeOk === true && a.probeOk === false) return 1;

      const scoreA = a.healthScore ?? NEUTRAL_HEALTH_SCORE;
      const scoreB = b.healthScore ?? NEUTRAL_HEALTH_SCORE;
      if (scoreB !== scoreA) {
        return scoreB - scoreA;
      }

      if (a.latencyMs !== null && b.latencyMs !== null) {
        if (Math.abs(a.latencyMs - b.latencyMs) >= 25) {
          return a.latencyMs - b.latencyMs;
        }
      }
    }
    return a.idx - b.idx;
  });

  return decorated;
}

export function getCdnHealthSummary(nowMs = Date.now()) {
  const entries = [];
  for (const [origin, record] of originStats.entries()) {
    if (nowMs - record.lastUpdatedAt >= STALE_ORIGIN_TTL_MS) {
      originStats.delete(origin);
      continue;
    }
    const metrics = computeOriginMetrics(record, nowMs);
    if (metrics.sampleCount <= 0) {
      continue;
    }
    entries.push({
      origin,
      healthScore: metrics.healthScore,
      latencyMs: metrics.latencyMs,
      errorRate: metrics.errorRate,
      stallCount: metrics.stallCount,
    });
  }

  let healthyOrigins = 0;
  let degradedOrigins = 0;
  for (const entry of entries) {
    if (entry.healthScore >= 70) {
      healthyOrigins += 1;
    } else {
      degradedOrigins += 1;
    }
  }

  const topSlow = entries
    .filter((entry) => entry.latencyMs !== null)
    .sort((a, b) => (b.latencyMs ?? 0) - (a.latencyMs ?? 0))
    .slice(0, 5);

  const degraded = entries
    .filter((entry) => entry.healthScore < 70)
    .sort((a, b) => a.healthScore - b.healthScore)
    .slice(0, 5);

  return {
    trackedOrigins: entries.length,
    healthyOrigins,
    degradedOrigins,
    topSlow,
    degraded,
  };
}

export function clearCdnHealthForTests() {
  originStats.clear();
  manifestProbeCache.clear();
  inFlightProbes.clear();
}

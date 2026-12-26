const METRICS_WINDOW_MS = 5 * 60 * 1000;
const MAX_STORED_SAMPLES = 10_000;
const MAX_REPORTED_ROUTES = 50;
const MAX_ROUTE_KEY_LENGTH = 120;

const UUID_SEGMENT_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const NUMERIC_SEGMENT_RE = /^\d+$/;
const OPAQUE_TOKEN_SEGMENT_RE = /^[a-z0-9_-]{24,}$/i;

const samples = [];

function pruneOldSamples(nowMs) {
  const cutoff = nowMs - METRICS_WINDOW_MS;
  let dropCount = 0;
  while (dropCount < samples.length && samples[dropCount].ts < cutoff) {
    dropCount += 1;
  }
  if (dropCount > 0) {
    samples.splice(0, dropCount);
  }
}

function normalizePathname(rawUrl) {
  const qIdx = rawUrl.indexOf('?');
  const pathname = (qIdx >= 0 ? rawUrl.slice(0, qIdx) : rawUrl).trim() || '/';
  const segments = pathname.split('/').filter(Boolean);
  if (segments.length === 0) {
    return '/';
  }
  const normalized = segments.slice(0, 8).map((seg) => {
    if (UUID_SEGMENT_RE.test(seg) || NUMERIC_SEGMENT_RE.test(seg) || OPAQUE_TOKEN_SEGMENT_RE.test(seg)) {
      return ':id';
    }
    return seg;
  });
  return `/${normalized.join('/')}`;
}

function resolveRouteKey(req, rawUrl) {
  const method = String(req.method || 'GET').toUpperCase();
  let normalizedPath;
  if (typeof req.route?.path === 'string') {
    const base = typeof req.baseUrl === 'string' ? req.baseUrl : '';
    const combined = `${base}${req.route.path === '/' ? '' : req.route.path}` || '/';
    normalizedPath = combined.length > 1 ? combined.replace(/\/+$/, '') : combined;
  } else {
    normalizedPath = normalizePathname(rawUrl);
  }
  const full = `${method} ${normalizedPath}`;
  return full.length > MAX_ROUTE_KEY_LENGTH ? full.slice(0, MAX_ROUTE_KEY_LENGTH) : full;
}

function recordHttpSample({ ts, status, durationMs, route }) {
  pruneOldSamples(ts);
  if (samples.length >= MAX_STORED_SAMPLES) {
    samples.splice(0, samples.length - MAX_STORED_SAMPLES + 1);
  }
  samples.push({ ts, status, durationMs, route });
}

function percentile(sortedValues, ratio) {
  if (sortedValues.length === 0) {
    return 0;
  }
  const index = Math.min(
    sortedValues.length - 1,
    Math.max(0, Math.ceil(sortedValues.length * ratio) - 1)
  );
  return Math.round(sortedValues[index] * 100) / 100;
}

export function httpMetricsMiddleware(req, res, next) {
  const startedAtNs = process.hrtime.bigint();

  res.on('finish', () => {
    const contentType = String(res.getHeader?.('content-type') || '').toLowerCase();
    const rawUrl = String(req.originalUrl || req.url || '');
    if (contentType.startsWith('text/event-stream') || rawUrl.startsWith('/v1/events/stream')) {
      return;
    }
    const durationMs = Number(process.hrtime.bigint() - startedAtNs) / 1e6;
    recordHttpSample({
      ts: Date.now(),
      status: res.statusCode || 200,
      durationMs: Number.isFinite(durationMs) && durationMs >= 0 ? durationMs : 0,
      route: resolveRouteKey(req, rawUrl),
    });
  });

  return next();
}

export function getHttpMetricsSnapshot(nowMs = Date.now()) {
  pruneOldSamples(nowMs);
  const requests = samples.length;
  let errors4xx = 0;
  let errors5xx = 0;
  let durationSum = 0;
  const durations = new Array(requests);
  const byRoute = new Map();

  for (let i = 0; i < requests; i += 1) {
    const entry = samples[i];
    const isError = entry.status >= 400;
    if (entry.status >= 500) {
      errors5xx += 1;
    } else if (isError) {
      errors4xx += 1;
    }
    durationSum += entry.durationMs;
    durations[i] = entry.durationMs;

    const routeKey = entry.route || 'UNKNOWN';
    let bucket = byRoute.get(routeKey);
    if (!bucket) {
      bucket = { count: 0, errorCount: 0, durationSum: 0, durations: [] };
      byRoute.set(routeKey, bucket);
    }
    bucket.count += 1;
    if (isError) {
      bucket.errorCount += 1;
    }
    bucket.durationSum += entry.durationMs;
    bucket.durations.push(entry.durationMs);
  }

  durations.sort((a, b) => a - b);

  const routes = Array.from(byRoute.entries())
    .map(([route, bucket]) => {
      bucket.durations.sort((a, b) => a - b);
      return {
        route,
        count: bucket.count,
        errorCount: bucket.errorCount,
        avgMs: Math.round((bucket.durationSum / bucket.count) * 100) / 100,
        p95Ms: percentile(bucket.durations, 0.95),
      };
    })
    .sort((a, b) => b.count - a.count || b.p95Ms - a.p95Ms || a.route.localeCompare(b.route))
    .slice(0, MAX_REPORTED_ROUTES);

  return {
    windowSeconds: Math.round(METRICS_WINDOW_MS / 1000),
    requests,
    errors4xx,
    errors5xx,
    errorRate: requests > 0 ? Math.round(((errors4xx + errors5xx) / requests) * 10_000) / 10_000 : 0,
    avgMs: requests > 0 ? Math.round((durationSum / requests) * 100) / 100 : 0,
    p50Ms: percentile(durations, 0.5),
    p95Ms: percentile(durations, 0.95),
    p99Ms: percentile(durations, 0.99),
    routes,
  };
}

export function resetHttpMetricsForTests() {
  samples.length = 0;
}

const METRICS_WINDOW_MS = 5 * 60 * 1000;
const MAX_STORED_SAMPLES = 10_000;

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

function recordHttpSample({ ts, status, durationMs }) {
  pruneOldSamples(ts);
  if (samples.length >= MAX_STORED_SAMPLES) {
    samples.splice(0, samples.length - MAX_STORED_SAMPLES + 1);
  }
  samples.push({ ts, status, durationMs });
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

  for (let i = 0; i < requests; i += 1) {
    const entry = samples[i];
    if (entry.status >= 500) {
      errors5xx += 1;
    } else if (entry.status >= 400) {
      errors4xx += 1;
    }
    durationSum += entry.durationMs;
    durations[i] = entry.durationMs;
  }

  durations.sort((a, b) => a - b);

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
  };
}

export function resetHttpMetricsForTests() {
  samples.length = 0;
}

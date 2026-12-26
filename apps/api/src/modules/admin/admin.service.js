import { HttpError } from '../../common/errors.js';
import { getActiveSseStats } from '../../common/events.bus.js';
import { getHttpMetricsSnapshot } from '../../common/http-metrics.js';
import {
  clearAggregatorCache,
  getProviderHealthSummary,
  resetProviderCircuit,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import { getHealthSnapshot } from '../../routes/health.routes.js';
import { clearHlsPrewarmCache, getHlsPrewarmStats } from '../playback/hls-prewarm.cache.js';
import { getPlaybackHealthDiagnostics } from '../playback/playback.service.js';

function stateSortRank(state) {
  if (state === 'open') return 0;
  if (state === 'half-open') return 1;
  return 2;
}

export async function getAdminDiagnostics() {
  const health = await getHealthSnapshot();
  const providerSummary = getProviderHealthSummary();
  const providers = Object.entries(providerSummary)
    .map(([providerKey, stats]) => ({
      providerKey,
      ...stats,
    }))
    .sort((a, b) => {
      const rankDiff = stateSortRank(a.state) - stateSortRank(b.state);
      if (rankDiff !== 0) return rankDiff;
      return a.providerKey.localeCompare(b.providerKey);
    });

  const playbackDiag = getPlaybackHealthDiagnostics();
  const activePlaybackLeases =
    (Number(playbackDiag?.activeLiveLeases) || 0) + (Number(playbackDiag?.trackedDbLeases) || 0);

  return {
    status: health.status,
    uptimeSeconds: health.uptimeSeconds,
    memory: health.memory,
    checks: health.checks,
    providers,
    httpMetrics: getHttpMetricsSnapshot(),
    hlsPrewarm: getHlsPrewarmStats(),
    sse: getActiveSseStats(),
    activePlaybackLeases,
  };
}

export function resetAdminCaches() {
  clearAggregatorCache();
  clearHlsPrewarmCache();
  return {
    ok: true,
    cleared: ['aggregator', 'hlsPrewarm'],
  };
}

export function resetAdminProviderCircuits(providerKey = null) {
  let targetKey = null;
  if (providerKey !== undefined && providerKey !== null) {
    if (typeof providerKey !== 'string') {
      throw new HttpError(400, 'providerKey must be a string');
    }
    const trimmed = providerKey.trim();
    targetKey = trimmed || null;
  }

  resetProviderCircuit(targetKey);
  return {
    ok: true,
    providerKey: targetKey ?? 'all',
  };
}

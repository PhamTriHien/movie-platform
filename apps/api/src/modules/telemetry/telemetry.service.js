import crypto from 'node:crypto';
import path from 'node:path';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRpc } from '../../database/supabase-rest.js';
import { getBillingAdminCounts } from '../billing/billing.service.js';
import { countOpenReports } from '../reports/reports.service.js';
import { getWatchPartyStats } from '../watch-party/watch-party.service.js';

const VALID_EVENT_TYPES = new Set([
  'startup',
  'rebuffer',
  'error',
  'complete',
  'quality_switch',
  'paywall_view',
  'checkout_start',
]);

const telemetryStore = createJsonStore(
  () => path.join(env.dataDir, 'telemetry-events.json'),
  () => ({ events: [] })
);

export async function recordTelemetryEvent({
  eventType,
  titleSlug = null,
  episodeId = null,
  sourceId = null,
  provider = null,
  platform = null,
  durationMs = null,
  errorCode = null,
  metadata = {},
} = {}) {
  const cleanType = typeof eventType === 'string' ? eventType.trim() : '';
  if (!VALID_EVENT_TYPES.has(cleanType)) {
    throw new HttpError(400, 'Invalid telemetry eventType');
  }

  const parsedDuration =
    durationMs !== null && durationMs !== undefined && Number.isFinite(Number(durationMs))
      ? Math.max(0, Math.round(Number(durationMs)))
      : null;

  const entry = {
    id: crypto.randomUUID(),
    eventType: cleanType,
    titleSlug: typeof titleSlug === 'string' && titleSlug.trim() ? titleSlug.trim().slice(0, 160) : null,
    episodeId: typeof episodeId === 'string' && episodeId.trim() ? episodeId.trim().slice(0, 160) : null,
    sourceId: typeof sourceId === 'string' && sourceId.trim() ? sourceId.trim().slice(0, 120) : null,
    provider: typeof provider === 'string' && provider.trim() ? provider.trim().slice(0, 60) : null,
    platform: typeof platform === 'string' && platform.trim() ? platform.trim().slice(0, 30) : null,
    durationMs: parsedDuration,
    errorCode: typeof errorCode === 'string' && errorCode.trim() ? errorCode.trim().slice(0, 80) : null,
    metadata: metadata && typeof metadata === 'object' && !Array.isArray(metadata) ? metadata : {},
    createdAt: new Date().toISOString(),
  };

  if (isSupabaseRestEnabled()) {
    await supabaseRpc('rpc_record_telemetry_event', {
      p_event_type: cleanType,
      p_title_slug: entry.titleSlug,
      p_episode_id: entry.episodeId,
      p_source_id: entry.sourceId,
      p_startup_ms: cleanType === 'startup' ? entry.durationMs : null,
      p_rebuffer_ms: cleanType === 'rebuffer' ? entry.durationMs : null,
      p_error_code: entry.errorCode,
      p_platform: entry.platform,
      p_quality:
        typeof entry.metadata?.quality === 'string' ? entry.metadata.quality.slice(0, 40) : null,
    });
    return { accepted: true, id: entry.id };
  }

  if (env.hasDatabaseUrl) {
    await query(
      `INSERT INTO movie.playback_telemetry_events (
         id, event_type, title_slug, episode_id, source_id, provider, platform, duration_ms, error_code, metadata, created_at
       )
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10::jsonb, $11)`,
      [
        entry.id,
        entry.eventType,
        entry.titleSlug,
        entry.episodeId,
        entry.sourceId,
        entry.provider,
        entry.platform,
        entry.durationMs,
        entry.errorCode,
        JSON.stringify(entry.metadata),
        entry.createdAt,
      ]
    );
    return { accepted: true, id: entry.id };
  }

  await telemetryStore.mutate((state) => {
    if (!Array.isArray(state.events)) state.events = [];
    state.events.push(entry);
    if (state.events.length > 5000) {
      state.events = state.events.slice(-5000);
    }
    return true;
  });

  return { accepted: true, id: entry.id };
}

function summarizeEventList(events, days) {
  const cutoffMs = Date.now() - days * 24 * 60 * 60 * 1000;
  const recent = events.filter((item) => Date.parse(item.createdAt || 0) >= cutoffMs);

  const startups = recent.filter((e) => e.eventType === 'startup');
  const startupDurations = startups
    .map((e) => Number(e.durationMs))
    .filter((n) => Number.isFinite(n) && n >= 0);
  const avgStartupMs = startupDurations.length
    ? Math.round(startupDurations.reduce((a, b) => a + b, 0) / startupDurations.length)
    : null;

  const rebufferEvents = recent.filter((e) => e.eventType === 'rebuffer');
  const errorEvents = recent.filter((e) => e.eventType === 'error');
  const completeEvents = recent.filter((e) => e.eventType === 'complete');
  const paywallViews = recent.filter((e) => e.eventType === 'paywall_view').length;
  const checkoutStarts = recent.filter((e) => e.eventType === 'checkout_start').length;

  const bySourceMap = new Map();
  for (const e of recent) {
    if (!e.sourceId && !e.provider) continue;
    const key = e.sourceId || e.provider;
    if (!bySourceMap.has(key)) {
      bySourceMap.set(key, { source: key, starts: 0, errors: 0, rebuffers: 0 });
    }
    const bucket = bySourceMap.get(key);
    if (e.eventType === 'startup') bucket.starts += 1;
    if (e.eventType === 'error') bucket.errors += 1;
    if (e.eventType === 'rebuffer') bucket.rebuffers += 1;
  }

  const bySource = Array.from(bySourceMap.values()).sort((a, b) => b.starts + b.errors - (a.starts + a.errors));

  return {
    windowDays: days,
    totalEvents: recent.length,
    startupCount: startups.length,
    avgStartupMs,
    rebufferCount: rebufferEvents.length,
    errorCount: errorEvents.length,
    completeCount: completeEvents.length,
    errorRatePercent:
      startups.length > 0 ? Number(((errorEvents.length / startups.length) * 100).toFixed(2)) : 0,
    paywallViews,
    checkoutStarts,
    bySource: bySource.slice(0, 12),
  };
}

export async function getTelemetryAdminSummary({ days = 7, extraMetrics = {} } = {}) {
  const safeDays = Number.isInteger(days) && days >= 1 ? Math.min(days, 90) : 7;
  const [openReportsCount, billingCounts, watchPartyStats] = await Promise.all([
    countOpenReports().catch(() => 0),
    getBillingAdminCounts().catch(() => ({ activeVouchersCount: 0, activeRentalsCount: 0 })),
    Promise.resolve(getWatchPartyStats()),
  ]);
  const liveOverview = {
    openReportsCount,
    activeWatchPartyRooms: watchPartyStats.activeRooms,
    watchPartyParticipants: watchPartyStats.totalParticipants,
    ...billingCounts,
    ...extraMetrics,
  };

  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT event_type, source_id, provider, duration_ms, created_at
       FROM movie.playback_telemetry_events
       WHERE created_at >= now() - ($1 || ' days')::interval
       ORDER BY created_at DESC
       LIMIT 10000`,
      [String(safeDays)]
    );
    const events = res.rows.map((row) => ({
      eventType: row.event_type,
      sourceId: row.source_id,
      provider: row.provider,
      durationMs: row.duration_ms,
      createdAt: row.created_at instanceof Date ? row.created_at.toISOString() : row.created_at,
    }));
    return {
      ...summarizeEventList(events, safeDays),
      ...liveOverview,
    };
  }

  const state = await telemetryStore.read();
  const events = Array.isArray(state.events) ? state.events : [];
  return {
    ...summarizeEventList(events, safeDays),
    ...liveOverview,
  };
}

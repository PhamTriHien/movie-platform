import assert from 'node:assert/strict';
import dns from 'node:dns/promises';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { env } from '../../config/env.js';
import { clearAggregatorCache } from '../../integrations/video-provider/multi-source.aggregator.js';
import { clearPhimApiCache, getLiveTitleBySlug } from '../../integrations/video-provider/phimapi.live.js';
import { createPlaybackSession } from './playback.service.js';
import {
  _setSkipMarkersDbQueryForTests,
  clearAutoSkipCache,
  detectAutoSkipMarkers,
  getSkipMarkers,
  submitSkipMarkers,
} from './skip-markers.service.js';

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  });
}

test('skip-markers computes robust community median consensus, enforces admin override, and falls back to series-level markers', async () => {
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'skip-markers-test-'));
  const origDataDir = env.dataDir;
  const origHasDb = env.hasDatabaseUrl;

  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;

  try {
    assert.equal(await getSkipMarkers({ titleSlug: 'one-piece', episodeNumber: 1 }), null);

    // 3 unique community voters with one outlier -> median ignores outlier
    await submitSkipMarkers({
      user: { id: 'u1', role: 'viewer' },
      titleSlug: 'One-Piece',
      episodeNumber: 5,
      introStartSeconds: 10,
      introEndSeconds: 95,
      outroStartSeconds: 1320,
    });
    await submitSkipMarkers({
      user: { id: 'u2', role: 'viewer' },
      titleSlug: 'one-piece',
      episodeNumber: 5,
      introStartSeconds: 12,
      introEndSeconds: 98,
      outroStartSeconds: 1325,
    });
    const consensusRes = await submitSkipMarkers({
      user: { id: 'u3', role: 'viewer' },
      titleSlug: 'one-piece',
      episodeNumber: 5,
      introStartSeconds: 400,
      introEndSeconds: 590,
      outroStartSeconds: 2500,
    });

    assert.deepEqual(consensusRes.skipMarkers, {
      introStartSeconds: 12,
      introEndSeconds: 98,
      outroStartSeconds: 1325,
      source: 'community',
    });

    // Same user updating their vote replaces their previous vote instead of double-counting
    const updatedVoterRes = await submitSkipMarkers({
      user: { id: 'u3', role: 'viewer' },
      titleSlug: 'one-piece',
      episodeNumber: 5,
      introStartSeconds: 14,
      introEndSeconds: 100,
      outroStartSeconds: 1330,
    });
    assert.deepEqual(updatedVoterRes.skipMarkers, {
      introStartSeconds: 12,
      introEndSeconds: 98,
      outroStartSeconds: 1325,
      source: 'community',
    });

    // Even voter count computes rounded median
    const evenVoterRes = await submitSkipMarkers({
      user: { id: 'u4', role: 'viewer' },
      titleSlug: 'one-piece',
      episodeNumber: 5,
      introStartSeconds: 16,
      introEndSeconds: 104,
      outroStartSeconds: 1335,
    });
    assert.deepEqual(evenVoterRes.skipMarkers, {
      introStartSeconds: 13,
      introEndSeconds: 99,
      outroStartSeconds: 1328,
      source: 'community',
    });

    // Admin override becomes authoritative and cannot be overwritten by community votes
    const adminRes = await submitSkipMarkers({
      user: { id: 'admin-1', role: 'admin' },
      titleSlug: 'one-piece',
      episodeNumber: 5,
      introStartSeconds: 5,
      introEndSeconds: 90,
      outroStartSeconds: 1300,
    });
    assert.deepEqual(adminRes.skipMarkers, {
      introStartSeconds: 5,
      introEndSeconds: 90,
      outroStartSeconds: 1300,
      source: 'admin',
    });

    const postAdminVote = await submitSkipMarkers({
      user: { id: 'u5', role: 'viewer' },
      titleSlug: 'one-piece',
      episodeNumber: 5,
      introStartSeconds: 50,
      introEndSeconds: 180,
      outroStartSeconds: 1450,
    });
    assert.deepEqual(postAdminVote.skipMarkers, {
      introStartSeconds: 5,
      introEndSeconds: 90,
      outroStartSeconds: 1300,
      source: 'admin',
    });

    // Series-level markers (applyToSeries -> episodeNumber 0) serve as fallback for other episodes
    const seriesRes = await submitSkipMarkers({
      user: { id: 'admin-1', role: 'admin' },
      titleSlug: 'one-piece',
      episodeNumber: 99,
      applyToSeries: true,
      introStartSeconds: 0,
      introEndSeconds: 88,
      outroStartSeconds: 1310,
    });
    assert.equal(seriesRes.episodeNumber, 0);

    const ep12Fallback = await getSkipMarkers({ titleSlug: 'one-piece', episodeNumber: 12 });
    assert.deepEqual(ep12Fallback, {
      introStartSeconds: 0,
      introEndSeconds: 88,
      outroStartSeconds: 1310,
      source: 'admin',
    });

    // Exact episode 5 still takes precedence over series-level fallback
    const ep5Exact = await getSkipMarkers({ titleSlug: 'one-piece', episodeNumber: 5 });
    assert.deepEqual(ep5Exact, {
      introStartSeconds: 5,
      introEndSeconds: 90,
      outroStartSeconds: 1300,
      source: 'admin',
    });

    // Persisted atomically to skip-markers.json
    const diskRaw = await fs.readFile(path.join(tempDir, 'skip-markers.json'), 'utf8');
    const diskJson = JSON.parse(diskRaw);
    assert.ok(diskJson.entries['one-piece::5']);
    assert.ok(diskJson.entries['one-piece::0']);
  } finally {
    env.dataDir = origDataDir;
    env.hasDatabaseUrl = origHasDb;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('skip-markers validates bounds, auth requirements, and falls back gracefully on PG 42P01', async () => {
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'skip-markers-val-'));
  const origDataDir = env.dataDir;
  const origHasDb = env.hasDatabaseUrl;

  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;

  try {
    await assert.rejects(
      () =>
        submitSkipMarkers({
          user: null,
          titleSlug: 'test-show',
          episodeNumber: 1,
          introStartSeconds: 0,
          introEndSeconds: 90,
        }),
      (err) => err?.statusCode === 401
    );

    // Negative introStartSeconds
    await assert.rejects(
      () =>
        submitSkipMarkers({
          user: { id: 'u1', role: 'viewer' },
          titleSlug: 'test-show',
          episodeNumber: 1,
          introStartSeconds: -1,
          introEndSeconds: 90,
        }),
      (err) => err?.statusCode === 400
    );

    // introEndSeconds <= introStartSeconds + 5
    await assert.rejects(
      () =>
        submitSkipMarkers({
          user: { id: 'u1', role: 'viewer' },
          titleSlug: 'test-show',
          episodeNumber: 1,
          introStartSeconds: 10,
          introEndSeconds: 15,
        }),
      (err) => err?.statusCode === 400
    );

    // introEndSeconds > 600
    await assert.rejects(
      () =>
        submitSkipMarkers({
          user: { id: 'u1', role: 'viewer' },
          titleSlug: 'test-show',
          episodeNumber: 1,
          introStartSeconds: 10,
          introEndSeconds: 601,
        }),
      (err) => err?.statusCode === 400
    );

    // outroStartSeconds < 60
    await assert.rejects(
      () =>
        submitSkipMarkers({
          user: { id: 'u1', role: 'viewer' },
          titleSlug: 'test-show',
          episodeNumber: 1,
          outroStartSeconds: 59,
        }),
      (err) => err?.statusCode === 400
    );

    // Missing intro pair half
    await assert.rejects(
      () =>
        submitSkipMarkers({
          user: { id: 'u1', role: 'viewer' },
          titleSlug: 'test-show',
          episodeNumber: 1,
          introStartSeconds: 10,
        }),
      (err) => err?.statusCode === 400
    );

    // Empty submission
    await assert.rejects(
      () =>
        submitSkipMarkers({
          user: { id: 'u1', role: 'viewer' },
          titleSlug: 'test-show',
          episodeNumber: 1,
        }),
      (err) => err?.statusCode === 400
    );

    // Postgres table not yet migrated (42P01) falls back seamlessly to JSON store
    env.hasDatabaseUrl = true;
    let dbAttempts = 0;
    _setSkipMarkersDbQueryForTests(async () => {
      dbAttempts += 1;
      const pgErr = new Error('relation "movie.episode_skip_markers" does not exist');
      pgErr.code = '42P01';
      throw pgErr;
    });

    const saved = await submitSkipMarkers({
      user: { id: 'u1', role: 'viewer' },
      titleSlug: 'pg-fallback-show',
      episodeNumber: 2,
      introStartSeconds: 15,
      introEndSeconds: 95,
      outroStartSeconds: 1200,
    });
    assert.equal(dbAttempts, 1);
    assert.deepEqual(saved.skipMarkers, {
      introStartSeconds: 15,
      introEndSeconds: 95,
      outroStartSeconds: 1200,
      source: 'community',
    });

    const fetched = await getSkipMarkers({ titleSlug: 'pg-fallback-show', episodeNumber: 2 });
    assert.equal(dbAttempts, 2);
    assert.deepEqual(fetched, saved.skipMarkers);

    // Postgres primary path matching migration 0021 (movie.episode_skip_markers.submissions jsonb)
    const pgTable = new Map();
    _setSkipMarkersDbQueryForTests(async (sql, params) => {
      if (sql.includes('INSERT INTO movie.episode_skip_markers')) {
        const [slug, epNum, iStart, iEnd, oStart, submissionsJson, isAdminOverride] = params;
        pgTable.set(`${slug}::${epNum}`, {
          title_slug: slug,
          episode_number: epNum,
          intro_start_seconds: iStart,
          intro_end_seconds: iEnd,
          outro_start_seconds: oStart,
          submissions: JSON.parse(submissionsJson),
          is_admin_override: isAdminOverride,
          updated_at: new Date().toISOString(),
        });
        return { rows: [], rowCount: 1 };
      }
      if (sql.includes('episode_number IN ($2, 0)')) {
        const [slug, epNum] = params;
        const exact = pgTable.get(`${slug}::${epNum}`);
        const series = pgTable.get(`${slug}::0`);
        return { rows: exact ? [exact] : series ? [series] : [] };
      }
      const [slug, epNum] = params;
      const row = pgTable.get(`${slug}::${epNum ?? 0}`);
      return { rows: row ? [row] : [] };
    });

    await submitSkipMarkers({
      user: { id: 'pg-u1', role: 'viewer' },
      titleSlug: 'pg-native-show',
      episodeNumber: 3,
      introStartSeconds: 10,
      introEndSeconds: 90,
      outroStartSeconds: 1255,
    });
    await submitSkipMarkers({
      user: { id: 'pg-u2', role: 'viewer' },
      titleSlug: 'pg-native-show',
      episodeNumber: 3,
      introStartSeconds: 20,
      introEndSeconds: 100,
      outroStartSeconds: 1265,
    });
    const pgConsensus = await getSkipMarkers({ titleSlug: 'pg-native-show', episodeNumber: 3 });
    assert.deepEqual(pgConsensus, {
      introStartSeconds: 15,
      introEndSeconds: 95,
      outroStartSeconds: 1260,
      source: 'community',
    });
    assert.equal(pgTable.get('pg-native-show::3').submissions.length, 2);
  } finally {
    _setSkipMarkersDbQueryForTests(null);
    env.dataDir = origDataDir;
    env.hasDatabaseUrl = origHasDb;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('createLivePlaybackSession populates skipMarkers from exact episode and series fallback', async () => {
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'skip-markers-live-'));
  const origDataDir = env.dataDir;
  const origHasDb = env.hasDatabaseUrl;
  const origRest = env.supabaseRestEnabled;
  const origSecret = env.playbackSigningSecret;
  const origPhimApi = env.phimApiBaseUrl;
  const origFetch = globalThis.fetch;

  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.playbackSigningSecret = 'test-skip-markers-live-secret-32b';
  env.phimApiBaseUrl = 'https://phimapi.skip-test';
  clearPhimApiCache();
  clearAggregatorCache();

  globalThis.fetch = async (url) => {
    const pathname = new URL(url).pathname;
    if (pathname === '/phim/skip-live-anime') {
      return jsonResponse({
        status: true,
        movie: {
          slug: 'skip-live-anime',
          name: 'Skip Live Anime',
          origin_name: 'Skip Live Anime',
          type: 'series',
          year: 2025,
          poster_url: 'https://img.example.com/poster.jpg',
          thumb_url: 'https://img.example.com/thumb.jpg',
        },
        episodes: [
          {
            server_name: 'Vietsub #1',
            server_data: [
              {
                name: 'Tập 1',
                slug: 'tap-1',
                link_m3u8: 'https://cdn.example.com/skip-live/ep1.m3u8',
              },
              {
                name: 'Tập 2',
                slug: 'tap-2',
                link_m3u8: 'https://cdn.example.com/skip-live/ep2.m3u8',
              },
            ],
          },
        ],
      });
    }
    return new Response('not found', { status: 404 });
  };

  try {
    const detail = await getLiveTitleBySlug('skip-live-anime');
    const ep1 = detail.seasons[0].episodes[0];
    const ep2 = detail.seasons[0].episodes[1];

    // Before markers exist -> skipMarkers is null
    const sessionBefore = await createPlaybackSession({
      user: null,
      episodeId: ep1.id,
      titleSlug: 'skip-live-anime',
      deviceFingerprint: 'device-skip-01',
      platform: 'windows',
    });
    assert.equal(sessionBefore.skipMarkers, null);

    // Add series-level marker + exact ep1 marker
    await submitSkipMarkers({
      user: { id: 'admin-1', role: 'admin' },
      titleSlug: 'skip-live-anime',
      applyToSeries: true,
      introStartSeconds: 0,
      introEndSeconds: 85,
      outroStartSeconds: 1290,
    });
    await submitSkipMarkers({
      user: { id: 'viewer-1', role: 'viewer' },
      titleSlug: 'skip-live-anime',
      episodeNumber: 1,
      introStartSeconds: 12,
      introEndSeconds: 97,
      outroStartSeconds: 1315,
    });

    const sessionEp1 = await createPlaybackSession({
      user: null,
      episodeId: ep1.id,
      titleSlug: 'skip-live-anime',
      deviceFingerprint: 'device-skip-01',
      platform: 'windows',
    });
    assert.deepEqual(sessionEp1.skipMarkers, {
      introStartSeconds: 12,
      introEndSeconds: 97,
      outroStartSeconds: 1315,
      source: 'community',
    });

    const sessionEp2 = await createPlaybackSession({
      user: null,
      episodeId: ep2.id,
      titleSlug: 'skip-live-anime',
      deviceFingerprint: 'device-skip-01',
      platform: 'windows',
    });
    assert.deepEqual(sessionEp2.skipMarkers, {
      introStartSeconds: 0,
      introEndSeconds: 85,
      outroStartSeconds: 1290,
      source: 'admin',
    });
  } finally {
    globalThis.fetch = origFetch;
    env.dataDir = origDataDir;
    env.hasDatabaseUrl = origHasDb;
    env.supabaseRestEnabled = origRest;
    env.playbackSigningSecret = origSecret;
    env.phimApiBaseUrl = origPhimApi;
    clearPhimApiCache();
    clearAggregatorCache();
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('skip-markers supports optional recap bounds, community median consensus, admin clear, and PG 9-col / 42703 fallback', async () => {
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'skip-markers-recap-'));
  const origDataDir = env.dataDir;
  const origHasDb = env.hasDatabaseUrl;

  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;

  try {
    // Rejects invalid recap bounds
    await assert.rejects(
      () =>
        submitSkipMarkers({
          user: { id: 'u1', role: 'viewer' },
          titleSlug: 'recap-show',
          episodeNumber: 2,
          recapStartSeconds: 0,
        }),
      (err) => err?.statusCode === 400
    );
    await assert.rejects(
      () =>
        submitSkipMarkers({
          user: { id: 'u1', role: 'viewer' },
          titleSlug: 'recap-show',
          episodeNumber: 2,
          recapStartSeconds: 10,
          recapEndSeconds: 15,
        }),
      (err) => err?.statusCode === 400
    );
    await assert.rejects(
      () =>
        submitSkipMarkers({
          user: { id: 'u1', role: 'viewer' },
          titleSlug: 'recap-show',
          episodeNumber: 2,
          recapStartSeconds: 0,
          recapEndSeconds: 601,
        }),
      (err) => err?.statusCode === 400
    );

    // Recap-only submission + community median ignores outlier
    await submitSkipMarkers({
      user: { id: 'u1', role: 'viewer' },
      titleSlug: 'recap-show',
      episodeNumber: 2,
      recapStartSeconds: 0,
      recapEndSeconds: 45,
    });
    await submitSkipMarkers({
      user: { id: 'u2', role: 'viewer' },
      titleSlug: 'recap-show',
      episodeNumber: 2,
      recapStartSeconds: 2,
      recapEndSeconds: 48,
    });
    const recapConsensus = await submitSkipMarkers({
      user: { id: 'u3', role: 'viewer' },
      titleSlug: 'recap-show',
      episodeNumber: 2,
      recapStartSeconds: 300,
      recapEndSeconds: 500,
    });
    assert.deepEqual(recapConsensus.skipMarkers, {
      introStartSeconds: null,
      introEndSeconds: null,
      outroStartSeconds: null,
      recapStartSeconds: 2,
      recapEndSeconds: 48,
      source: 'community',
    });

    // Admin sets recap + intro, then clears recap cleanly
    const adminRecap = await submitSkipMarkers({
      user: { id: 'admin-1', role: 'admin' },
      titleSlug: 'recap-show',
      episodeNumber: 2,
      introStartSeconds: 50,
      introEndSeconds: 140,
      recapStartSeconds: 0,
      recapEndSeconds: 45,
    });
    assert.deepEqual(adminRecap.skipMarkers, {
      introStartSeconds: 50,
      introEndSeconds: 140,
      outroStartSeconds: null,
      recapStartSeconds: 0,
      recapEndSeconds: 45,
      source: 'admin',
    });

    const clearedRecap = await submitSkipMarkers({
      user: { id: 'admin-1', role: 'admin' },
      titleSlug: 'recap-show',
      episodeNumber: 2,
      introStartSeconds: 50,
      introEndSeconds: 140,
      recapStartSeconds: null,
      recapEndSeconds: null,
    });
    assert.deepEqual(clearedRecap.skipMarkers, {
      introStartSeconds: 50,
      introEndSeconds: 140,
      outroStartSeconds: null,
      source: 'admin',
    });

    // Postgres 9-column insert/select stores recap_start_seconds & recap_end_seconds
    env.hasDatabaseUrl = true;
    const pgTable = new Map();
    _setSkipMarkersDbQueryForTests(async (sql, params) => {
      if (sql.includes('INSERT INTO movie.episode_skip_markers')) {
        const [slug, epNum, iStart, iEnd, oStart, submissionsJson, isAdminOverride, rStart, rEnd] = params;
        pgTable.set(`${slug}::${epNum}`, {
          title_slug: slug,
          episode_number: epNum,
          intro_start_seconds: iStart,
          intro_end_seconds: iEnd,
          outro_start_seconds: oStart,
          recap_start_seconds: rStart ?? null,
          recap_end_seconds: rEnd ?? null,
          submissions: JSON.parse(submissionsJson),
          is_admin_override: isAdminOverride,
          updated_at: new Date().toISOString(),
        });
        return { rows: [], rowCount: 1 };
      }
      const [slug, epNum] = params;
      const row = pgTable.get(`${slug}::${epNum ?? 0}`);
      return { rows: row ? [row] : [] };
    });

    await submitSkipMarkers({
      user: { id: 'pg-admin', role: 'admin' },
      titleSlug: 'pg-recap-show',
      episodeNumber: 4,
      introStartSeconds: 60,
      introEndSeconds: 145,
      recapStartSeconds: 0,
      recapEndSeconds: 55,
      outroStartSeconds: 1320,
    });
    const pgRecap = await getSkipMarkers({ titleSlug: 'pg-recap-show', episodeNumber: 4 });
    assert.deepEqual(pgRecap, {
      introStartSeconds: 60,
      introEndSeconds: 145,
      outroStartSeconds: 1320,
      recapStartSeconds: 0,
      recapEndSeconds: 55,
      source: 'admin',
    });
  } finally {
    _setSkipMarkersDbQueryForTests(null);
    env.dataDir = origDataDir;
    env.hasDatabaseUrl = origHasDb;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('v1.0.31 Skip Markers Postgres FOR UPDATE quorum (>=2 agreeing within +-10s), 11-col vote_count/confidence_score, AniSkip cache, and cue-gap auto fallback', async () => {
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'skip-markers-v1031-'));
  const origDataDir = env.dataDir;
  const origHasDb = env.hasDatabaseUrl;
  const origFetch = globalThis.fetch;
  const origLookup = dns.lookup;

  env.dataDir = tempDir;
  env.hasDatabaseUrl = true;
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
  clearAutoSkipCache();

  try {
    const pgTable = new Map();
    let sawForUpdate = false;
    let lastVoteCount = null;
    let lastConfidence = null;

    _setSkipMarkersDbQueryForTests(async (sql, params) => {
      if (sql.includes('FOR UPDATE')) {
        sawForUpdate = true;
      }
      if (sql.includes('INSERT INTO movie.episode_skip_markers')) {
        const [
          slug,
          epNum,
          iStart,
          iEnd,
          oStart,
          submissionsJson,
          isAdminOverride,
          rStart,
          rEnd,
          voteCount,
          confidenceScore,
        ] = params;
        lastVoteCount = voteCount;
        lastConfidence = confidenceScore;
        pgTable.set(`${slug}::${epNum}`, {
          title_slug: slug,
          episode_number: epNum,
          intro_start_seconds: iStart,
          intro_end_seconds: iEnd,
          outro_start_seconds: oStart,
          recap_start_seconds: rStart ?? null,
          recap_end_seconds: rEnd ?? null,
          vote_count: voteCount ?? 0,
          confidence_score: confidenceScore ?? 0,
          submissions: JSON.parse(submissionsJson),
          is_admin_override: isAdminOverride,
          updated_at: new Date().toISOString(),
        });
        return { rows: [], rowCount: 1 };
      }
      if (sql.includes('episode_number IN ($2, 0)')) {
        const [slug, epNum] = params;
        const exact = pgTable.get(`${slug}::${epNum}`);
        const series = pgTable.get(`${slug}::0`);
        return { rows: exact ? [exact] : series ? [series] : [] };
      }
      const [slug, epNum] = params;
      const row = pgTable.get(`${slug}::${epNum ?? 0}`);
      return { rows: row ? [row] : [] };
    });

    // Single viewer vote on PG returns submitter preview cleanly, but stays non-authoritative (<2 quorum)
    const firstVote = await submitSkipMarkers({
      user: { id: 'v1', role: 'viewer' },
      titleSlug: 'quorum-anime',
      episodeNumber: 1,
      introStartSeconds: 10,
      introEndSeconds: 95,
      outroStartSeconds: 1320,
    });
    assert.equal(sawForUpdate, true);
    assert.equal(firstVote.skipMarkers.introStartSeconds, 10);
    assert.equal(await getSkipMarkers({ titleSlug: 'quorum-anime', episodeNumber: 1 }), null);

    // Second viewer vote disagreeing by >10s does NOT reach quorum
    await submitSkipMarkers({
      user: { id: 'v2', role: 'viewer' },
      titleSlug: 'quorum-anime',
      episodeNumber: 1,
      introStartSeconds: 45,
      introEndSeconds: 140,
      outroStartSeconds: 1380,
    });
    assert.equal(await getSkipMarkers({ titleSlug: 'quorum-anime', episodeNumber: 1 }), null);

    // Third viewer vote agreeing with v1 within +-10s satisfies quorum and persists vote_count + confidence_score
    await submitSkipMarkers({
      user: { id: 'v3', role: 'viewer' },
      titleSlug: 'quorum-anime',
      episodeNumber: 1,
      introStartSeconds: 14,
      introEndSeconds: 99,
      outroStartSeconds: 1326,
    });
    const authoritative = await getSkipMarkers({ titleSlug: 'quorum-anime', episodeNumber: 1 });
    assert.deepEqual(authoritative, {
      introStartSeconds: 14,
      introEndSeconds: 99,
      outroStartSeconds: 1326,
      source: 'community',
    });
    assert.equal(lastVoteCount, 3);
    assert.ok(lastConfidence > 0.5 && lastConfidence <= 1);

    // AniSkip lookup + 24h caching
    let aniskipCalls = 0;
    globalThis.fetch = async (url) => {
      if (String(url).startsWith('https://api.aniskip.com/v2/skip-times/21/5')) {
        aniskipCalls += 1;
        return jsonResponse({
          found: true,
          results: [
            { skipType: 'op', interval: { startTime: 85.4, endTime: 175.2 } },
            { skipType: 'ed', interval: { startTime: 1310.6, endTime: 1400.0 } },
          ],
        });
      }
      return jsonResponse({ found: false, results: [] }, 404);
    };

    const aniFirst = await detectAutoSkipMarkers({ malId: 21, episodeNumber: 5, durationSeconds: 1420 });
    assert.deepEqual(aniFirst, {
      introStartSeconds: 85,
      introEndSeconds: 175,
      outroStartSeconds: 1311,
      source: 'aniskip',
    });
    const aniCached = await detectAutoSkipMarkers({ malId: 21, episodeNumber: 5, durationSeconds: 1420 });
    assert.deepEqual(aniCached, aniFirst);
    assert.equal(aniskipCalls, 1);

    // Cue-gap trailing credits fallback when AniSkip unavailable + duration > 600s
    const cueGap = await detectAutoSkipMarkers({
      episodeNumber: 1,
      durationSeconds: 1440,
      cues: [
        { startSeconds: 5, endSeconds: 12, text: 'a' },
        { startSeconds: 100, endSeconds: 110, text: 'b' },
        { startSeconds: 600, endSeconds: 608, text: 'c' },
        { startSeconds: 1310, endSeconds: 1318, text: 'last line' },
      ],
    });
    assert.deepEqual(cueGap, {
      introStartSeconds: null,
      introEndSeconds: null,
      outroStartSeconds: 1320,
      source: 'auto',
    });

    // Short video (<= 600s) does not trigger cue-gap heuristic
    const shortCueGap = await detectAutoSkipMarkers({
      episodeNumber: 1,
      durationSeconds: 480,
      cues: [
        { startSeconds: 5, endSeconds: 10 },
        { startSeconds: 100, endSeconds: 110 },
        { startSeconds: 200, endSeconds: 210 },
        { startSeconds: 380, endSeconds: 390 },
      ],
    });
    assert.equal(shortCueGap, null);
  } finally {
    clearAutoSkipCache();
    _setSkipMarkersDbQueryForTests(null);
    globalThis.fetch = origFetch;
    dns.lookup = origLookup;
    env.dataDir = origDataDir;
    env.hasDatabaseUrl = origHasDb;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('v1.0.32 Skip Markers: SAVEPOINT prevents 25P02 on 42703 fallback, per-field quorum gates outro/recap independently, LIMIT 2 stops series-fallback shadowing, and AniSkip auto-fallback wires into live playback', async () => {
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'skip-markers-v1032-'));
  const origDataDir = env.dataDir;
  const origHasDb = env.hasDatabaseUrl;
  const origSigningSecret = env.playbackSigningSecret;
  const origFetch = globalThis.fetch;
  const origLookup = dns.lookup;
  const origPhimBase = env.phimApiBaseUrl;

  env.dataDir = tempDir;
  env.hasDatabaseUrl = true;
  env.playbackSigningSecret = 'test-skip-markers-signing-secret-v1032';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
  clearAutoSkipCache();

  try {
    const pgTable = new Map();
    let inSavepointScope = false;
    let txPoisoned = false;
    let savepointRollbackCount = 0;
    let sawLimit2 = false;

    _setSkipMarkersDbQueryForTests(async (sql, params = []) => {
      const trimmed = sql.trim();
      if (trimmed.startsWith('SAVEPOINT ')) {
        if (txPoisoned) {
          const err = new Error('current transaction is aborted, commands ignored until end of transaction block');
          err.code = '25P02';
          throw err;
        }
        inSavepointScope = true;
        return { rows: [] };
      }
      if (trimmed.startsWith('ROLLBACK TO SAVEPOINT ')) {
        txPoisoned = false;
        savepointRollbackCount += 1;
        return { rows: [] };
      }
      if (trimmed.startsWith('RELEASE SAVEPOINT ')) {
        if (txPoisoned) {
          const err = new Error('current transaction is aborted');
          err.code = '25P02';
          throw err;
        }
        inSavepointScope = false;
        return { rows: [] };
      }
      if (txPoisoned) {
        const err = new Error('current transaction is aborted, commands ignored until end of transaction block');
        err.code = '25P02';
        throw err;
      }
      if (sql.includes('vote_count') || sql.includes('confidence_score')) {
        if (inSavepointScope || sql.includes('FOR UPDATE') || sql.includes('INSERT INTO')) {
          txPoisoned = true;
        }
        const err = new Error('column "vote_count" does not exist');
        err.code = '42703';
        throw err;
      }
      if (sql.includes('INSERT INTO movie.episode_skip_markers')) {
        const [slug, epNum, iStart, iEnd, oStart, submissionsJson, isAdminOverride, rStart, rEnd] = params;
        pgTable.set(`${slug}::${epNum}`, {
          title_slug: slug,
          episode_number: epNum,
          intro_start_seconds: iStart,
          intro_end_seconds: iEnd,
          outro_start_seconds: oStart,
          recap_start_seconds: rStart ?? null,
          recap_end_seconds: rEnd ?? null,
          submissions: JSON.parse(submissionsJson),
          is_admin_override: isAdminOverride,
          updated_at: new Date().toISOString(),
        });
        return { rows: [], rowCount: 1 };
      }
      if (sql.includes('episode_number IN ($2, 0)')) {
        if (sql.includes('LIMIT 2')) {
          sawLimit2 = true;
        }
        const [slug, epNum] = params;
        const rows = [];
        const exact = pgTable.get(`${slug}::${epNum}`);
        const series = pgTable.get(`${slug}::0`);
        if (exact) rows.push(exact);
        if (series) rows.push(series);
        return { rows };
      }
      const [slug, epNum] = params;
      const row = pgTable.get(`${slug}::${epNum ?? 0}`);
      return { rows: row ? [row] : [] };
    });

    await submitSkipMarkers({
      user: { id: 'admin-1', role: 'admin' },
      titleSlug: 'savepoint-anime',
      applyToSeries: true,
      introStartSeconds: 10,
      introEndSeconds: 95,
      outroStartSeconds: 1320,
    });
    assert.ok(savepointRollbackCount >= 1, 'Expected ROLLBACK TO SAVEPOINT after 42703');
    assert.equal(txPoisoned, false);

    await submitSkipMarkers({
      user: { id: 'viewer-1', role: 'viewer' },
      titleSlug: 'savepoint-anime',
      episodeNumber: 4,
      introStartSeconds: 20,
      introEndSeconds: 100,
    });
    const ep4Fetched = await getSkipMarkers({ titleSlug: 'savepoint-anime', episodeNumber: 4 });
    assert.equal(sawLimit2, true);
    assert.deepEqual(ep4Fetched, {
      introStartSeconds: 10,
      introEndSeconds: 95,
      outroStartSeconds: 1320,
      source: 'admin',
    });

    await submitSkipMarkers({
      user: { id: 'u1', role: 'viewer' },
      titleSlug: 'per-field-quorum',
      episodeNumber: 2,
      introStartSeconds: 12,
      introEndSeconds: 92,
      recapStartSeconds: 0,
      recapEndSeconds: 30,
      outroStartSeconds: 1300,
    });
    await submitSkipMarkers({
      user: { id: 'u2', role: 'viewer' },
      titleSlug: 'per-field-quorum',
      episodeNumber: 2,
      introStartSeconds: 14,
      introEndSeconds: 94,
    });
    const introOnly = await getSkipMarkers({ titleSlug: 'per-field-quorum', episodeNumber: 2 });
    assert.deepEqual(introOnly, {
      introStartSeconds: 13,
      introEndSeconds: 93,
      outroStartSeconds: null,
      source: 'community',
    });

    await submitSkipMarkers({
      user: { id: 'u2', role: 'viewer' },
      titleSlug: 'per-field-quorum',
      episodeNumber: 2,
      outroStartSeconds: 1304,
    });
    const introAndOutro = await getSkipMarkers({ titleSlug: 'per-field-quorum', episodeNumber: 2 });
    assert.deepEqual(introAndOutro, {
      introStartSeconds: 13,
      introEndSeconds: 93,
      outroStartSeconds: 1302,
      source: 'community',
    });

    _setSkipMarkersDbQueryForTests(null);
    env.hasDatabaseUrl = false;
    env.phimApiBaseUrl = 'https://phimapi.aniskip-live.test';
    clearPhimApiCache();
    clearAggregatorCache();

    let bodyCancelledOn503 = false;
    globalThis.fetch = async (url) => {
      const strUrl = String(url);
      if (strUrl.startsWith('https://api.aniskip.com/v2/skip-times/999/1')) {
        return {
          ok: false,
          status: 503,
          headers: new Headers(),
          body: {
            cancel: async () => {
              bodyCancelledOn503 = true;
            },
          },
        };
      }
      if (strUrl.startsWith('https://api.aniskip.com/v2/skip-times/5114/1')) {
        return jsonResponse({
          found: true,
          results: [
            { skipType: 'op', interval: { startTime: 30, endTime: 120 } },
            { skipType: 'ed', interval: { startTime: 1330, endTime: 1420 } },
          ],
        });
      }
      if (strUrl === 'https://phimapi.aniskip-live.test/phim/fmab-live') {
        return jsonResponse({
          status: true,
          movie: {
            name: 'Fullmetal Alchemist',
            origin_name: 'FMAB',
            slug: 'fmab-live',
            type: 'series',
            year: 2009,
            poster_url: 'https://img.test/fmab.jpg',
            thumb_url: 'https://img.test/fmab.jpg',
            category: [{ name: 'Anime', slug: 'anime' }],
            country: [{ name: 'Nhật Bản', slug: 'nhat-ban' }],
          },
          episodes: [
            {
              server_name: 'Vietsub #1',
              server_data: [
                { name: '1', slug: '1', link_m3u8: 'https://cdn.example/fmab-ep1.m3u8' },
              ],
            },
          ],
        });
      }
      return jsonResponse({}, 404);
    };

    const transientErrRes = await detectAutoSkipMarkers({ malId: 999, episodeNumber: 1, durationSeconds: 1420 });
    assert.equal(transientErrRes, null);
    assert.equal(bodyCancelledOn503, true);

    const detail = await getLiveTitleBySlug('fmab-live');
    const session = await createPlaybackSession({
      user: null,
      episodeId: detail.episodes[0].id,
      titleSlug: 'fmab-live',
      deviceFingerprint: 'device-aniskip-live-1',
      platform: 'web',
      context: { malId: 5114 },
    });
    assert.deepEqual(session.skipMarkers, {
      introStartSeconds: 30,
      introEndSeconds: 120,
      outroStartSeconds: 1330,
      source: 'aniskip',
    });
  } finally {
    clearAutoSkipCache();
    clearPhimApiCache();
    clearAggregatorCache();
    _setSkipMarkersDbQueryForTests(null);
    globalThis.fetch = origFetch;
    dns.lookup = origLookup;
    env.dataDir = origDataDir;
    env.hasDatabaseUrl = origHasDb;
    env.playbackSigningSecret = origSigningSecret;
    env.phimApiBaseUrl = origPhimBase;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

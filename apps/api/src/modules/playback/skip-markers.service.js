import path from 'node:path';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { fetchWithSafeRedirects } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import { query, withTransaction } from '../../database/db.js';
import { canonicalTitleSlug } from '../../integrations/video-provider/multi-source.aggregator.js';
import { createTtlCache } from '../../integrations/video-provider/provider-utils.js';

const MAX_INTRO_END_SECONDS = 600;
const MIN_INTRO_DURATION_EXCLUSIVE = 5;
const MAX_RECAP_END_SECONDS = 600;
const MIN_RECAP_DURATION_EXCLUSIVE = 5;
const MIN_OUTRO_START_SECONDS = 60;
const MAX_OUTRO_START_SECONDS = 86400;
const MAX_EPISODE_NUMBER = 100000;
const QUORUM_TOLERANCE_SECONDS = 10;
const DEFAULT_PG_MIN_VOTES = 2;
const ANISKIP_TIMEOUT_MS = 2500;
const ANISKIP_CACHE_TTL_MS = 24 * 60 * 60 * 1000;
const ANISKIP_NEGATIVE_CACHE_TTL_MS = 60 * 60 * 1000;
const ANISKIP_TRANSIENT_ERROR_CACHE_TTL_MS = 3 * 60 * 1000;
const ANISKIP_NEGATIVE_SENTINEL = { __empty: true };
const FORBIDDEN_KEYS = new Set(['__proto__', 'constructor', 'prototype']);
const FALLBACK_PG_CODES = new Set([
  '42P01',
  '42703',
  '3F000',
  '28P01',
  '08000',
  '08003',
  '08006',
]);
const FALLBACK_NET_CODES = new Set(['ECONNREFUSED', 'ENOTFOUND', 'ETIMEDOUT', 'ECONNRESET']);

const skipMarkersStore = createJsonStore(
  () => path.join(env.dataDir, 'skip-markers.json'),
  () => ({ version: 1, entries: {} })
);
const aniskipCache = createTtlCache(500);

let dbQueryFn = query;
let dbWithTransactionFn = withTransaction;

function isFallbackableDbError(err) {
  const code = typeof err?.code === 'string' ? err.code : '';
  return FALLBACK_PG_CODES.has(code) || FALLBACK_NET_CODES.has(code);
}

export function normalizeSkipMarkerSlug(rawSlug) {
  const clean = typeof rawSlug === 'string' ? rawSlug.trim().toLowerCase() : '';
  if (
    !clean ||
    clean.length > 200 ||
    /[\u0000-\u001f\u007f\s]/.test(clean) ||
    FORBIDDEN_KEYS.has(clean)
  ) {
    throw new HttpError(400, 'Invalid titleSlug');
  }
  return clean;
}

export function normalizeSkipMarkerEpisodeNumber(rawEpisodeNumber, { applyToSeries = false } = {}) {
  if (applyToSeries) {
    return 0;
  }
  if (rawEpisodeNumber === undefined || rawEpisodeNumber === null || rawEpisodeNumber === '') {
    return 0;
  }
  const parsed = Number(rawEpisodeNumber);
  if (!Number.isInteger(parsed) || parsed < 0 || parsed > MAX_EPISODE_NUMBER) {
    throw new HttpError(400, 'episodeNumber must be a non-negative integer');
  }
  return parsed;
}

function makeStoreKey(titleSlug, episodeNumber) {
  return `${titleSlug}::${episodeNumber}`;
}

function computeMedian(values) {
  const sorted = [...values].sort((a, b) => a - b);
  const mid = Math.floor(sorted.length / 2);
  if (sorted.length % 2 === 1) {
    return sorted[mid];
  }
  return Math.round((sorted[mid - 1] + sorted[mid]) / 2);
}

function maxAgreeingClusterSize(items, agreesFn) {
  if (!Array.isArray(items) || items.length === 0) return 0;
  let best = 1;
  for (let i = 0; i < items.length; i += 1) {
    let count = 0;
    for (let j = 0; j < items.length; j += 1) {
      if (agreesFn(items[i], items[j])) {
        count += 1;
      }
    }
    if (count > best) {
      best = count;
    }
  }
  return best;
}

function validateSubmissionBounds({
  introStartSeconds,
  introEndSeconds,
  outroStartSeconds,
  recapStartSeconds,
  recapEndSeconds,
}) {
  const hasIntroStart = introStartSeconds !== undefined && introStartSeconds !== null;
  const hasIntroEnd = introEndSeconds !== undefined && introEndSeconds !== null;
  const hasIntro = hasIntroStart || hasIntroEnd;
  const clearIntro = introStartSeconds === null && introEndSeconds === null;

  let cleanIntroStart;
  let cleanIntroEnd;
  if (hasIntro) {
    if (!hasIntroStart || !hasIntroEnd) {
      throw new HttpError(
        400,
        'Both introStartSeconds and introEndSeconds are required when submitting intro markers'
      );
    }
    const startNum = Number(introStartSeconds);
    const endNum = Number(introEndSeconds);
    if (
      !Number.isFinite(startNum) ||
      !Number.isFinite(endNum) ||
      startNum < 0 ||
      endNum <= startNum + MIN_INTRO_DURATION_EXCLUSIVE ||
      endNum > MAX_INTRO_END_SECONDS
    ) {
      throw new HttpError(
        400,
        'Invalid intro bounds: introStartSeconds must be >= 0 and introEndSeconds must be > introStartSeconds + 5 and <= 600'
      );
    }
    cleanIntroStart = Math.round(startNum);
    cleanIntroEnd = Math.round(endNum);
    if (cleanIntroEnd <= cleanIntroStart + MIN_INTRO_DURATION_EXCLUSIVE || cleanIntroEnd > MAX_INTRO_END_SECONDS) {
      throw new HttpError(
        400,
        'Invalid intro bounds: introStartSeconds must be >= 0 and introEndSeconds must be > introStartSeconds + 5 and <= 600'
      );
    }
  } else if (clearIntro) {
    cleanIntroStart = null;
    cleanIntroEnd = null;
  }

  const hasRecapStart = recapStartSeconds !== undefined && recapStartSeconds !== null;
  const hasRecapEnd = recapEndSeconds !== undefined && recapEndSeconds !== null;
  const hasRecap = hasRecapStart || hasRecapEnd;
  const clearRecap = recapStartSeconds === null && recapEndSeconds === null;

  let cleanRecapStart;
  let cleanRecapEnd;
  if (hasRecap) {
    if (!hasRecapStart || !hasRecapEnd) {
      throw new HttpError(
        400,
        'Both recapStartSeconds and recapEndSeconds are required when submitting recap markers'
      );
    }
    const startNum = Number(recapStartSeconds);
    const endNum = Number(recapEndSeconds);
    if (
      !Number.isFinite(startNum) ||
      !Number.isFinite(endNum) ||
      startNum < 0 ||
      endNum <= startNum + MIN_RECAP_DURATION_EXCLUSIVE ||
      endNum > MAX_RECAP_END_SECONDS
    ) {
      throw new HttpError(
        400,
        'Invalid recap bounds: recapStartSeconds must be >= 0 and recapEndSeconds must be > recapStartSeconds + 5 and <= 600'
      );
    }
    cleanRecapStart = Math.round(startNum);
    cleanRecapEnd = Math.round(endNum);
    if (cleanRecapEnd <= cleanRecapStart + MIN_RECAP_DURATION_EXCLUSIVE || cleanRecapEnd > MAX_RECAP_END_SECONDS) {
      throw new HttpError(
        400,
        'Invalid recap bounds: recapStartSeconds must be >= 0 and recapEndSeconds must be > recapStartSeconds + 5 and <= 600'
      );
    }
  } else if (clearRecap) {
    cleanRecapStart = null;
    cleanRecapEnd = null;
  }

  const hasOutro = outroStartSeconds !== undefined && outroStartSeconds !== null;
  const clearOutro = outroStartSeconds === null;
  let cleanOutroStart;
  if (hasOutro) {
    const outroNum = Number(outroStartSeconds);
    if (
      !Number.isFinite(outroNum) ||
      outroNum < MIN_OUTRO_START_SECONDS ||
      outroNum > MAX_OUTRO_START_SECONDS
    ) {
      throw new HttpError(400, 'Invalid outro bounds: outroStartSeconds must be >= 60');
    }
    cleanOutroStart = Math.round(outroNum);
  } else if (clearOutro) {
    cleanOutroStart = null;
  }

  if (!hasIntro && !hasOutro && !hasRecap) {
    throw new HttpError(400, 'At least intro, recap, or outro timestamps must be provided');
  }

  return {
    hasIntro,
    clearIntro,
    introStartSeconds: cleanIntroStart,
    introEndSeconds: cleanIntroEnd,
    hasRecap,
    clearRecap,
    recapStartSeconds: cleanRecapStart,
    recapEndSeconds: cleanRecapEnd,
    hasOutro,
    clearOutro,
    outroStartSeconds: cleanOutroStart,
  };
}

function formatSkipMarkersRecord(record) {
  if (!record || typeof record !== 'object') {
    return null;
  }
  const introStartSeconds =
    Number.isFinite(Number(record.introStartSeconds)) && record.introStartSeconds !== null
      ? Math.round(Number(record.introStartSeconds))
      : null;
  const introEndSeconds =
    Number.isFinite(Number(record.introEndSeconds)) && record.introEndSeconds !== null
      ? Math.round(Number(record.introEndSeconds))
      : null;
  const outroStartSeconds =
    Number.isFinite(Number(record.outroStartSeconds)) && record.outroStartSeconds !== null
      ? Math.round(Number(record.outroStartSeconds))
      : null;
  const recapStartSeconds =
    Number.isFinite(Number(record.recapStartSeconds)) && record.recapStartSeconds !== null
      ? Math.round(Number(record.recapStartSeconds))
      : null;
  const recapEndSeconds =
    Number.isFinite(Number(record.recapEndSeconds)) && record.recapEndSeconds !== null
      ? Math.round(Number(record.recapEndSeconds))
      : null;

  const hasRecap = recapStartSeconds !== null && recapEndSeconds !== null;

  if (
    introStartSeconds === null &&
    introEndSeconds === null &&
    outroStartSeconds === null &&
    !hasRecap
  ) {
    return null;
  }

  const resolvedSource = record.isAdminOverride
    ? 'admin'
    : record.source === 'admin' || record.source === 'aniskip' || record.source === 'auto'
      ? record.source
      : 'community';

  return {
    introStartSeconds,
    introEndSeconds,
    outroStartSeconds,
    ...(hasRecap ? { recapStartSeconds, recapEndSeconds } : {}),
    source: resolvedSource,
  };
}

function recomputeCommunityConsensus(votesMap, { minVotes = 1 } = {}) {
  const votes = votesMap && typeof votesMap === 'object' ? Object.values(votesMap) : [];
  const introPairs = [];
  const recapPairs = [];
  const outroStarts = [];

  for (const vote of votes) {
    if (!vote || typeof vote !== 'object') continue;
    if (
      vote.introStartSeconds !== null &&
      vote.introStartSeconds !== undefined &&
      vote.introEndSeconds !== null &&
      vote.introEndSeconds !== undefined &&
      Number.isFinite(Number(vote.introStartSeconds)) &&
      Number.isFinite(Number(vote.introEndSeconds))
    ) {
      const s = Math.round(Number(vote.introStartSeconds));
      const e = Math.round(Number(vote.introEndSeconds));
      if (s >= 0 && e > s + MIN_INTRO_DURATION_EXCLUSIVE && e <= MAX_INTRO_END_SECONDS) {
        introPairs.push({ s, e, d: e - s });
      }
    }
    if (
      vote.recapStartSeconds !== null &&
      vote.recapStartSeconds !== undefined &&
      vote.recapEndSeconds !== null &&
      vote.recapEndSeconds !== undefined &&
      Number.isFinite(Number(vote.recapStartSeconds)) &&
      Number.isFinite(Number(vote.recapEndSeconds))
    ) {
      const s = Math.round(Number(vote.recapStartSeconds));
      const e = Math.round(Number(vote.recapEndSeconds));
      if (s >= 0 && e > s + MIN_RECAP_DURATION_EXCLUSIVE && e <= MAX_RECAP_END_SECONDS) {
        recapPairs.push({ s, e, d: e - s });
      }
    }
    if (
      vote.outroStartSeconds !== null &&
      vote.outroStartSeconds !== undefined &&
      Number.isFinite(Number(vote.outroStartSeconds))
    ) {
      const o = Math.round(Number(vote.outroStartSeconds));
      if (o >= MIN_OUTRO_START_SECONDS && o <= MAX_OUTRO_START_SECONDS) {
        outroStarts.push(o);
      }
    }
  }

  const introAgreement = maxAgreeingClusterSize(
    introPairs,
    (a, b) =>
      Math.abs(a.s - b.s) <= QUORUM_TOLERANCE_SECONDS &&
      Math.abs(a.e - b.e) <= QUORUM_TOLERANCE_SECONDS
  );
  const recapAgreement = maxAgreeingClusterSize(
    recapPairs,
    (a, b) =>
      Math.abs(a.s - b.s) <= QUORUM_TOLERANCE_SECONDS &&
      Math.abs(a.e - b.e) <= QUORUM_TOLERANCE_SECONDS
  );
  const outroAgreement = maxAgreeingClusterSize(
    outroStarts,
    (a, b) => Math.abs(a - b) <= QUORUM_TOLERANCE_SECONDS
  );

  const required = Math.max(1, Number.isInteger(minVotes) ? minVotes : 1);
  const introQuorum = introAgreement >= required;
  const recapQuorum = recapAgreement >= required;
  const outroQuorum = outroAgreement >= required;
  const maxAgreeing = Math.max(introAgreement, recapAgreement, outroAgreement);
  const quorumReached = votes.length > 0 && (introQuorum || recapQuorum || outroQuorum);
  const voteCount = votes.length;
  const confidenceScore =
    voteCount === 0
      ? 0
      : Math.round(
          Math.min(1, (maxAgreeing / Math.max(3, voteCount)) * (quorumReached ? 1 : 0.5)) * 100
        ) / 100;

  if (!quorumReached) {
    return {
      introStartSeconds: null,
      introEndSeconds: null,
      recapStartSeconds: null,
      recapEndSeconds: null,
      outroStartSeconds: null,
      voteCount,
      confidenceScore,
      quorumReached: false,
    };
  }

  let introStartSeconds = null;
  let introEndSeconds = null;
  if (introQuorum && introPairs.length > 0) {
    introStartSeconds = computeMedian(introPairs.map((p) => p.s));
    introEndSeconds = computeMedian(introPairs.map((p) => p.e));
    if (introEndSeconds <= introStartSeconds + MIN_INTRO_DURATION_EXCLUSIVE) {
      const medianDuration = Math.max(
        MIN_INTRO_DURATION_EXCLUSIVE + 1,
        computeMedian(introPairs.map((p) => p.d))
      );
      introEndSeconds = Math.min(MAX_INTRO_END_SECONDS, introStartSeconds + medianDuration);
    }
  }

  let recapStartSeconds = null;
  let recapEndSeconds = null;
  if (recapQuorum && recapPairs.length > 0) {
    recapStartSeconds = computeMedian(recapPairs.map((p) => p.s));
    recapEndSeconds = computeMedian(recapPairs.map((p) => p.e));
    if (recapEndSeconds <= recapStartSeconds + MIN_RECAP_DURATION_EXCLUSIVE) {
      const medianDuration = Math.max(
        MIN_RECAP_DURATION_EXCLUSIVE + 1,
        computeMedian(recapPairs.map((p) => p.d))
      );
      recapEndSeconds = Math.min(MAX_RECAP_END_SECONDS, recapStartSeconds + medianDuration);
    }
  }

  const outroStartSeconds = outroQuorum && outroStarts.length > 0 ? computeMedian(outroStarts) : null;

  return {
    introStartSeconds,
    introEndSeconds,
    recapStartSeconds,
    recapEndSeconds,
    outroStartSeconds,
    voteCount,
    confidenceScore,
    quorumReached: true,
  };
}

function applySubmissionToRecord(
  existing,
  { titleSlug, episodeNumber, userId, isAdmin, validated, minVotes = 1 }
) {
  const nowIso = new Date().toISOString();
  const base =
    existing && typeof existing === 'object'
      ? {
          titleSlug,
          episodeNumber,
          introStartSeconds: existing.introStartSeconds ?? null,
          introEndSeconds: existing.introEndSeconds ?? null,
          recapStartSeconds: existing.recapStartSeconds ?? null,
          recapEndSeconds: existing.recapEndSeconds ?? null,
          outroStartSeconds: existing.outroStartSeconds ?? null,
          source: existing.isAdminOverride ? 'admin' : existing.source || 'community',
          isAdminOverride: Boolean(existing.isAdminOverride),
          voteCount: Number(existing.voteCount ?? 0),
          confidenceScore: Number(existing.confidenceScore ?? 0),
          votes:
            existing.votes && typeof existing.votes === 'object' && !Array.isArray(existing.votes)
              ? { ...existing.votes }
              : {},
          updatedBy: existing.updatedBy ?? null,
          updatedAt: nowIso,
        }
      : {
          titleSlug,
          episodeNumber,
          introStartSeconds: null,
          introEndSeconds: null,
          recapStartSeconds: null,
          recapEndSeconds: null,
          outroStartSeconds: null,
          source: isAdmin ? 'admin' : 'community',
          isAdminOverride: Boolean(isAdmin),
          voteCount: 0,
          confidenceScore: 0,
          votes: {},
          updatedBy: null,
          updatedAt: nowIso,
        };

  if (isAdmin) {
    base.isAdminOverride = true;
    base.source = 'admin';
    if (validated.hasIntro) {
      base.introStartSeconds = validated.introStartSeconds;
      base.introEndSeconds = validated.introEndSeconds;
    } else if (validated.clearIntro) {
      base.introStartSeconds = null;
      base.introEndSeconds = null;
    }
    if (validated.hasRecap) {
      base.recapStartSeconds = validated.recapStartSeconds;
      base.recapEndSeconds = validated.recapEndSeconds;
    } else if (validated.clearRecap) {
      base.recapStartSeconds = null;
      base.recapEndSeconds = null;
    }
    if (validated.hasOutro) {
      base.outroStartSeconds = validated.outroStartSeconds;
    } else if (validated.clearOutro) {
      base.outroStartSeconds = null;
    }
    base.voteCount = Math.max(1, Object.keys(base.votes).length);
    base.confidenceScore = 1.0;
    base.updatedBy = userId;
    base.updatedAt = nowIso;
    return { record: base, quorumReached: true };
  }

  const prevVote =
    base.votes[userId] && typeof base.votes[userId] === 'object' ? base.votes[userId] : {};
  const userVote = {
    introStartSeconds: validated.hasIntro
      ? validated.introStartSeconds
      : prevVote.introStartSeconds ?? null,
    introEndSeconds: validated.hasIntro
      ? validated.introEndSeconds
      : prevVote.introEndSeconds ?? null,
    recapStartSeconds: validated.hasRecap
      ? validated.recapStartSeconds
      : prevVote.recapStartSeconds ?? null,
    recapEndSeconds: validated.hasRecap
      ? validated.recapEndSeconds
      : prevVote.recapEndSeconds ?? null,
    outroStartSeconds: validated.hasOutro
      ? validated.outroStartSeconds
      : prevVote.outroStartSeconds ?? null,
    updatedAt: nowIso,
  };
  base.votes[userId] = userVote;

  let quorumReached = true;
  if (!base.isAdminOverride) {
    const consensus = recomputeCommunityConsensus(base.votes, { minVotes });
    quorumReached = consensus.quorumReached;
    base.voteCount = consensus.voteCount;
    base.confidenceScore = consensus.confidenceScore;
    if (consensus.quorumReached) {
      base.introStartSeconds = consensus.introStartSeconds;
      base.introEndSeconds = consensus.introEndSeconds;
      base.recapStartSeconds = consensus.recapStartSeconds;
      base.recapEndSeconds = consensus.recapEndSeconds;
      base.outroStartSeconds = consensus.outroStartSeconds;
    }
    base.source = 'community';
    base.updatedBy = userId;
    base.updatedAt = nowIso;
  }

  return { record: base, quorumReached, submitterVote: userVote };
}

function parseSubmissionsToVotesMap(rawSubmissions) {
  let parsed = rawSubmissions;
  if (typeof parsed === 'string') {
    try {
      parsed = JSON.parse(parsed);
    } catch {
      return {};
    }
  }
  const votes = {};
  if (Array.isArray(parsed)) {
    for (const item of parsed) {
      if (!item || typeof item !== 'object') continue;
      const uid = typeof item.userId === 'string' ? item.userId.trim() : '';
      if (!uid || uid === '__admin_recap__' || FORBIDDEN_KEYS.has(uid)) continue;
      votes[uid] = {
        introStartSeconds: item.introStartSeconds ?? null,
        introEndSeconds: item.introEndSeconds ?? null,
        recapStartSeconds: item.recapStartSeconds ?? null,
        recapEndSeconds: item.recapEndSeconds ?? null,
        outroStartSeconds: item.outroStartSeconds ?? null,
        updatedAt: typeof item.updatedAt === 'string' ? item.updatedAt : new Date().toISOString(),
      };
    }
    return votes;
  }
  if (parsed && typeof parsed === 'object') {
    for (const [uid, item] of Object.entries(parsed)) {
      if (!uid || FORBIDDEN_KEYS.has(uid) || !item || typeof item !== 'object') continue;
      votes[uid] = {
        introStartSeconds: item.introStartSeconds ?? null,
        introEndSeconds: item.introEndSeconds ?? null,
        recapStartSeconds: item.recapStartSeconds ?? null,
        recapEndSeconds: item.recapEndSeconds ?? null,
        outroStartSeconds: item.outroStartSeconds ?? null,
        updatedAt: typeof item.updatedAt === 'string' ? item.updatedAt : new Date().toISOString(),
      };
    }
  }
  return votes;
}

function serializeVotesMapToSubmissionsArray(votesMap) {
  if (!votesMap || typeof votesMap !== 'object') return [];
  return Object.entries(votesMap)
    .filter(([uid, item]) => uid && !FORBIDDEN_KEYS.has(uid) && item && typeof item === 'object')
    .map(([userId, item]) => ({
      userId,
      introStartSeconds: item.introStartSeconds ?? null,
      introEndSeconds: item.introEndSeconds ?? null,
      recapStartSeconds: item.recapStartSeconds ?? null,
      recapEndSeconds: item.recapEndSeconds ?? null,
      outroStartSeconds: item.outroStartSeconds ?? null,
      updatedAt: typeof item.updatedAt === 'string' ? item.updatedAt : new Date().toISOString(),
    }));
}

function extractAdminRecapFromSubmissions(rawSubmissions) {
  let parsed = rawSubmissions;
  if (typeof parsed === 'string') {
    try {
      parsed = JSON.parse(parsed);
    } catch {
      return null;
    }
  }
  if (!Array.isArray(parsed)) return null;
  const entry = parsed.find((item) => item && item.userId === '__admin_recap__');
  if (!entry) return null;
  return {
    recapStartSeconds: entry.recapStartSeconds ?? null,
    recapEndSeconds: entry.recapEndSeconds ?? null,
  };
}

function mapDbRowToRecord(row) {
  if (!row) return null;
  const votes = parseSubmissionsToVotesMap(row.submissions);
  const hasRecapCols =
    Object.prototype.hasOwnProperty.call(row, 'recap_start_seconds') ||
    Object.prototype.hasOwnProperty.call(row, 'recap_end_seconds');
  let recapStartSeconds = row.recap_start_seconds ?? null;
  let recapEndSeconds = row.recap_end_seconds ?? null;
  if (!hasRecapCols) {
    if (row.is_admin_override) {
      const adminRecap = extractAdminRecapFromSubmissions(row.submissions);
      if (adminRecap) {
        recapStartSeconds = adminRecap.recapStartSeconds;
        recapEndSeconds = adminRecap.recapEndSeconds;
      }
    } else if (Object.keys(votes).length > 0) {
      const consensus = recomputeCommunityConsensus(votes, { minVotes: DEFAULT_PG_MIN_VOTES });
      if (consensus.quorumReached) {
        recapStartSeconds = consensus.recapStartSeconds;
        recapEndSeconds = consensus.recapEndSeconds;
      }
    }
  }
  return {
    titleSlug: row.title_slug,
    episodeNumber: Number(row.episode_number ?? 0),
    introStartSeconds: row.intro_start_seconds ?? null,
    introEndSeconds: row.intro_end_seconds ?? null,
    recapStartSeconds,
    recapEndSeconds,
    outroStartSeconds: row.outro_start_seconds ?? null,
    voteCount: Number(row.vote_count ?? Object.keys(votes).length),
    confidenceScore: Number(row.confidence_score ?? (row.is_admin_override ? 1.0 : 0)),
    source: row.is_admin_override ? 'admin' : 'community',
    isAdminOverride: Boolean(row.is_admin_override),
    votes,
    updatedAt: row.updated_at ? new Date(row.updated_at).toISOString() : new Date().toISOString(),
  };
}

async function querySkipMarkersFromPostgres(slugCandidates, episodeNumber) {
  for (const slug of slugCandidates) {
    let res;
    try {
      res =
        episodeNumber > 0
          ? await dbQueryFn(
              `SELECT title_slug, episode_number, intro_start_seconds, intro_end_seconds,
                      outro_start_seconds, recap_start_seconds, recap_end_seconds,
                      vote_count, confidence_score, is_admin_override
               FROM movie.episode_skip_markers
               WHERE title_slug = $1 AND episode_number IN ($2, 0)
               ORDER BY CASE WHEN episode_number = $2 THEN 0 ELSE 1 END
               LIMIT 2`,
              [slug, episodeNumber]
            )
          : await dbQueryFn(
              `SELECT title_slug, episode_number, intro_start_seconds, intro_end_seconds,
                      outro_start_seconds, recap_start_seconds, recap_end_seconds,
                      vote_count, confidence_score, is_admin_override
               FROM movie.episode_skip_markers
               WHERE title_slug = $1 AND episode_number = 0
               LIMIT 1`,
              [slug]
            );
    } catch (err) {
      if (err?.code !== '42703') {
        throw err;
      }
      try {
        res =
          episodeNumber > 0
            ? await dbQueryFn(
                `SELECT title_slug, episode_number, intro_start_seconds, intro_end_seconds,
                        outro_start_seconds, recap_start_seconds, recap_end_seconds, is_admin_override
                 FROM movie.episode_skip_markers
                 WHERE title_slug = $1 AND episode_number IN ($2, 0)
                 ORDER BY CASE WHEN episode_number = $2 THEN 0 ELSE 1 END
                 LIMIT 2`,
                [slug, episodeNumber]
              )
            : await dbQueryFn(
                `SELECT title_slug, episode_number, intro_start_seconds, intro_end_seconds,
                        outro_start_seconds, recap_start_seconds, recap_end_seconds, is_admin_override
                 FROM movie.episode_skip_markers
                 WHERE title_slug = $1 AND episode_number = 0
                 LIMIT 1`,
                [slug]
              );
      } catch (err2) {
        if (err2?.code !== '42703') {
          throw err2;
        }
        res =
          episodeNumber > 0
            ? await dbQueryFn(
                `SELECT title_slug, episode_number, intro_start_seconds, intro_end_seconds,
                        outro_start_seconds, submissions, is_admin_override
                 FROM movie.episode_skip_markers
                 WHERE title_slug = $1 AND episode_number IN ($2, 0)
                 ORDER BY CASE WHEN episode_number = $2 THEN 0 ELSE 1 END
                 LIMIT 2`,
                [slug, episodeNumber]
              )
            : await dbQueryFn(
                `SELECT title_slug, episode_number, intro_start_seconds, intro_end_seconds,
                        outro_start_seconds, submissions, is_admin_override
                 FROM movie.episode_skip_markers
                 WHERE title_slug = $1 AND episode_number = 0
                 LIMIT 1`,
                [slug]
              );
      }
    }

    const rows = Array.isArray(res?.rows) ? res.rows : [];
    for (const row of rows) {
      const formatted = formatSkipMarkersRecord(mapDbRowToRecord(row));
      if (formatted) {
        return formatted;
      }
    }
  }
  return null;
}

async function runInSkipMarkerTx(fn) {
  if (dbQueryFn !== query) {
    return fn({ query: dbQueryFn });
  }
  return dbWithTransactionFn(fn);
}

async function execWithSchemaSavepoint(execQuery, sql, params) {
  await execQuery('SAVEPOINT sp_skip_schema', []);
  try {
    const result = await execQuery(sql, params);
    await execQuery('RELEASE SAVEPOINT sp_skip_schema', []);
    return result;
  } catch (err) {
    if (err?.code === '42703') {
      await execQuery('ROLLBACK TO SAVEPOINT sp_skip_schema', []);
      await execQuery('RELEASE SAVEPOINT sp_skip_schema', []);
    }
    throw err;
  }
}

async function submitSkipMarkersToPostgres({
  titleSlug,
  episodeNumber,
  userId,
  isAdmin,
  validated,
  minVotes = DEFAULT_PG_MIN_VOTES,
}) {
  return runInSkipMarkerTx(async (client) => {
    const execQuery = (sql, params) => client.query(sql, params);
    let existingRes;
    let schemaLevel = 11;

    try {
      existingRes = await execWithSchemaSavepoint(
        execQuery,
        `SELECT title_slug, episode_number, intro_start_seconds, intro_end_seconds,
                outro_start_seconds, recap_start_seconds, recap_end_seconds,
                vote_count, confidence_score, submissions, is_admin_override, updated_at
         FROM movie.episode_skip_markers
         WHERE title_slug = $1 AND episode_number = $2
         LIMIT 1
         FOR UPDATE`,
        [titleSlug, episodeNumber]
      );
    } catch (err) {
      if (err?.code !== '42703') {
        throw err;
      }
      try {
        schemaLevel = 9;
        existingRes = await execWithSchemaSavepoint(
          execQuery,
          `SELECT title_slug, episode_number, intro_start_seconds, intro_end_seconds,
                  outro_start_seconds, recap_start_seconds, recap_end_seconds,
                  submissions, is_admin_override, updated_at
           FROM movie.episode_skip_markers
           WHERE title_slug = $1 AND episode_number = $2
           LIMIT 1
           FOR UPDATE`,
          [titleSlug, episodeNumber]
        );
      } catch (err2) {
        if (err2?.code !== '42703') {
          throw err2;
        }
        schemaLevel = 7;
        existingRes = await execQuery(
          `SELECT title_slug, episode_number, intro_start_seconds, intro_end_seconds,
                  outro_start_seconds, submissions, is_admin_override, updated_at
           FROM movie.episode_skip_markers
           WHERE title_slug = $1 AND episode_number = $2
           LIMIT 1
           FOR UPDATE`,
          [titleSlug, episodeNumber]
        );
      }
    }

    const existingRecord = mapDbRowToRecord(existingRes?.rows?.[0] || null);
    const { record: nextRecord, quorumReached, submitterVote } = applySubmissionToRecord(
      existingRecord,
      {
        titleSlug,
        episodeNumber,
        userId,
        isAdmin,
        validated,
        minVotes,
      }
    );
    const submissionsArray = serializeVotesMapToSubmissionsArray(nextRecord.votes);

    const buildReturn = () => {
      const authoritative = formatSkipMarkersRecord(nextRecord);
      if (authoritative) {
        return authoritative;
      }
      if (!quorumReached && submitterVote) {
        return formatSkipMarkersRecord({ ...submitterVote, source: 'community' });
      }
      return null;
    };

    if (schemaLevel === 11) {
      try {
        await execWithSchemaSavepoint(
          execQuery,
          `INSERT INTO movie.episode_skip_markers (
             title_slug,
             episode_number,
             intro_start_seconds,
             intro_end_seconds,
             outro_start_seconds,
             submissions,
             is_admin_override,
             recap_start_seconds,
             recap_end_seconds,
             vote_count,
             confidence_score,
             updated_at
           )
           VALUES ($1, $2, $3, $4, $5, $6::jsonb, $7, $8, $9, $10, $11, now())
           ON CONFLICT (title_slug, episode_number)
           DO UPDATE SET
             intro_start_seconds = EXCLUDED.intro_start_seconds,
             intro_end_seconds = EXCLUDED.intro_end_seconds,
             outro_start_seconds = EXCLUDED.outro_start_seconds,
             submissions = EXCLUDED.submissions,
             is_admin_override = EXCLUDED.is_admin_override,
             recap_start_seconds = EXCLUDED.recap_start_seconds,
             recap_end_seconds = EXCLUDED.recap_end_seconds,
             vote_count = EXCLUDED.vote_count,
             confidence_score = EXCLUDED.confidence_score,
             updated_at = now()`,
          [
            nextRecord.titleSlug,
            nextRecord.episodeNumber,
            nextRecord.introStartSeconds,
            nextRecord.introEndSeconds,
            nextRecord.outroStartSeconds,
            JSON.stringify(submissionsArray),
            nextRecord.isAdminOverride,
            nextRecord.recapStartSeconds,
            nextRecord.recapEndSeconds,
            nextRecord.voteCount,
            nextRecord.confidenceScore,
          ]
        );
        return buildReturn();
      } catch (err) {
        if (err?.code !== '42703') {
          throw err;
        }
        schemaLevel = 9;
      }
    }

    if (schemaLevel === 9) {
      try {
        await execWithSchemaSavepoint(
          execQuery,
          `INSERT INTO movie.episode_skip_markers (
             title_slug,
             episode_number,
             intro_start_seconds,
             intro_end_seconds,
             outro_start_seconds,
             submissions,
             is_admin_override,
             recap_start_seconds,
             recap_end_seconds,
             updated_at
           )
           VALUES ($1, $2, $3, $4, $5, $6::jsonb, $7, $8, $9, now())
           ON CONFLICT (title_slug, episode_number)
           DO UPDATE SET
             intro_start_seconds = EXCLUDED.intro_start_seconds,
             intro_end_seconds = EXCLUDED.intro_end_seconds,
             outro_start_seconds = EXCLUDED.outro_start_seconds,
             submissions = EXCLUDED.submissions,
             is_admin_override = EXCLUDED.is_admin_override,
             recap_start_seconds = EXCLUDED.recap_start_seconds,
             recap_end_seconds = EXCLUDED.recap_end_seconds,
             updated_at = now()`,
          [
            nextRecord.titleSlug,
            nextRecord.episodeNumber,
            nextRecord.introStartSeconds,
            nextRecord.introEndSeconds,
            nextRecord.outroStartSeconds,
            JSON.stringify(submissionsArray),
            nextRecord.isAdminOverride,
            nextRecord.recapStartSeconds,
            nextRecord.recapEndSeconds,
          ]
        );
        return buildReturn();
      } catch (err) {
        if (err?.code !== '42703') {
          throw err;
        }
      }
    }

    const fallbackSubmissions =
      nextRecord.isAdminOverride &&
      nextRecord.recapStartSeconds !== null &&
      nextRecord.recapEndSeconds !== null
        ? [
            ...submissionsArray,
            {
              userId: '__admin_recap__',
              recapStartSeconds: nextRecord.recapStartSeconds,
              recapEndSeconds: nextRecord.recapEndSeconds,
              updatedAt: nextRecord.updatedAt,
            },
          ]
        : submissionsArray;

    await execQuery(
      `INSERT INTO movie.episode_skip_markers (
         title_slug,
         episode_number,
         intro_start_seconds,
         intro_end_seconds,
         outro_start_seconds,
         submissions,
         is_admin_override,
         updated_at
       )
       VALUES ($1, $2, $3, $4, $5, $6::jsonb, $7, now())
       ON CONFLICT (title_slug, episode_number)
       DO UPDATE SET
         intro_start_seconds = EXCLUDED.intro_start_seconds,
         intro_end_seconds = EXCLUDED.intro_end_seconds,
         outro_start_seconds = EXCLUDED.outro_start_seconds,
         submissions = EXCLUDED.submissions,
         is_admin_override = EXCLUDED.is_admin_override,
         updated_at = now()`,
      [
        nextRecord.titleSlug,
        nextRecord.episodeNumber,
        nextRecord.introStartSeconds,
        nextRecord.introEndSeconds,
        nextRecord.outroStartSeconds,
        JSON.stringify(fallbackSubmissions),
        nextRecord.isAdminOverride,
      ]
    );

    return buildReturn();
  });
}

function resolveSlugCandidates(normalizedSlug) {
  const canonical = canonicalTitleSlug(normalizedSlug);
  if (canonical && canonical !== normalizedSlug && !FORBIDDEN_KEYS.has(canonical)) {
    return [normalizedSlug, canonical];
  }
  return [normalizedSlug];
}

export async function getSkipMarkers({ titleSlug, episodeNumber = 0 } = {}) {
  const normalizedSlug = normalizeSkipMarkerSlug(titleSlug);
  const normalizedEp = normalizeSkipMarkerEpisodeNumber(episodeNumber);
  const slugCandidates = resolveSlugCandidates(normalizedSlug);

  if (env.hasDatabaseUrl) {
    try {
      return await querySkipMarkersFromPostgres(slugCandidates, normalizedEp);
    } catch (err) {
      if (!isFallbackableDbError(err)) {
        throw err;
      }
    }
  }

  const state = await skipMarkersStore.read();
  const entries = state?.entries && typeof state.entries === 'object' ? state.entries : {};

  for (const slug of slugCandidates) {
    if (normalizedEp > 0) {
      const exactKey = makeStoreKey(slug, normalizedEp);
      if (Object.prototype.hasOwnProperty.call(entries, exactKey)) {
        const formatted = formatSkipMarkersRecord(entries[exactKey]);
        if (formatted) return formatted;
      }
    }
    const seriesKey = makeStoreKey(slug, 0);
    if (Object.prototype.hasOwnProperty.call(entries, seriesKey)) {
      const formatted = formatSkipMarkersRecord(entries[seriesKey]);
      if (formatted) return formatted;
    }
  }

  return null;
}

export async function submitSkipMarkers({
  user,
  titleSlug,
  episodeNumber = 0,
  introStartSeconds,
  introEndSeconds,
  recapStartSeconds,
  recapEndSeconds,
  outroStartSeconds,
  applyToSeries = false,
  minVotes = null,
} = {}) {
  const userId = typeof user?.id === 'string' && user.id.trim() ? user.id.trim() : '';
  if (!userId) {
    throw new HttpError(401, 'Authentication required', 'Unauthorized');
  }

  const normalizedSlug = normalizeSkipMarkerSlug(titleSlug);
  const normalizedEp = normalizeSkipMarkerEpisodeNumber(episodeNumber, {
    applyToSeries: Boolean(applyToSeries),
  });
  const validated = validateSubmissionBounds({
    introStartSeconds,
    introEndSeconds,
    recapStartSeconds,
    recapEndSeconds,
    outroStartSeconds,
  });
  const isAdmin =
    user?.role === 'admin' || user?.role === 'moderator' || user?.isAdmin === true;

  if (env.hasDatabaseUrl) {
    try {
      const pgMinVotes =
        Number.isInteger(minVotes) && minVotes >= 1 ? minVotes : DEFAULT_PG_MIN_VOTES;
      const skipMarkers = await submitSkipMarkersToPostgres({
        titleSlug: normalizedSlug,
        episodeNumber: normalizedEp,
        userId,
        isAdmin,
        validated,
        minVotes: pgMinVotes,
      });
      return {
        titleSlug: normalizedSlug,
        episodeNumber: normalizedEp,
        skipMarkers,
      };
    } catch (err) {
      if (!isFallbackableDbError(err)) {
        throw err;
      }
    }
  }

  const localMinVotes = Number.isInteger(minVotes) && minVotes >= 1 ? minVotes : 1;
  const skipMarkers = await skipMarkersStore.mutate((state) => {
    if (!state.entries || typeof state.entries !== 'object' || Array.isArray(state.entries)) {
      state.entries = {};
    }
    const storeKey = makeStoreKey(normalizedSlug, normalizedEp);
    const existing = Object.prototype.hasOwnProperty.call(state.entries, storeKey)
      ? state.entries[storeKey]
      : null;
    const { record: nextRecord, quorumReached, submitterVote } = applySubmissionToRecord(
      existing,
      {
        titleSlug: normalizedSlug,
        episodeNumber: normalizedEp,
        userId,
        isAdmin,
        validated,
        minVotes: localMinVotes,
      }
    );
    state.entries[storeKey] = nextRecord;
    const authoritative = formatSkipMarkersRecord(nextRecord);
    if (authoritative) {
      return authoritative;
    }
    if (!quorumReached && submitterVote) {
      return formatSkipMarkersRecord({ ...submitterVote, source: 'community' });
    }
    return null;
  });

  return {
    titleSlug: normalizedSlug,
    episodeNumber: normalizedEp,
    skipMarkers,
  };
}

async function fetchAniSkipMarkers({ malId, episodeNumber, durationSeconds = 0 }) {
  const parsedMalId = Number.parseInt(String(malId ?? '').trim(), 10);
  const parsedEp = Number.parseInt(String(episodeNumber ?? '').trim(), 10);
  if (!Number.isInteger(parsedMalId) || parsedMalId <= 0 || !Number.isInteger(parsedEp) || parsedEp <= 0) {
    return null;
  }

  const cacheKey = `aniskip:${parsedMalId}:${parsedEp}`;
  const cached = aniskipCache.get(cacheKey);
  if (cached) {
    return cached === ANISKIP_NEGATIVE_SENTINEL ? null : cached;
  }

  const params = new URLSearchParams();
  params.append('types', 'op');
  params.append('types', 'ed');
  const safeDur = Number(durationSeconds);
  if (Number.isFinite(safeDur) && safeDur > 0) {
    params.set('episodeLength', String(Math.round(safeDur)));
  }

  const endpoint = `https://api.aniskip.com/v2/skip-times/${parsedMalId}/${parsedEp}?${params.toString()}`;
  try {
    const { response } = await fetchWithSafeRedirects(endpoint, {
      headers: {
        accept: 'application/json',
        'user-agent': 'MoviePlatform/1.0',
      },
      maxRedirects: 2,
      timeoutMs: ANISKIP_TIMEOUT_MS,
    });
    if (!response.ok) {
      response.body?.cancel?.().catch(() => {});
      const ttl =
        response.status === 429 || response.status >= 500
          ? ANISKIP_TRANSIENT_ERROR_CACHE_TTL_MS
          : ANISKIP_NEGATIVE_CACHE_TTL_MS;
      aniskipCache.set(cacheKey, ANISKIP_NEGATIVE_SENTINEL, ttl);
      return null;
    }
    const payload = await response.json();
    const results = Array.isArray(payload?.results) ? payload.results : [];
    if (!payload?.found || results.length === 0) {
      aniskipCache.set(cacheKey, ANISKIP_NEGATIVE_SENTINEL, ANISKIP_NEGATIVE_CACHE_TTL_MS);
      return null;
    }

    let introStartSeconds = null;
    let introEndSeconds = null;
    let outroStartSeconds = null;

    for (const item of results) {
      const skipType = String(item?.skipType || '').toLowerCase();
      const startTime = Number(item?.interval?.startTime);
      const endTime = Number(item?.interval?.endTime);
      if (
        skipType === 'op' &&
        Number.isFinite(startTime) &&
        Number.isFinite(endTime) &&
        startTime >= 0 &&
        endTime > startTime + MIN_INTRO_DURATION_EXCLUSIVE &&
        endTime <= MAX_INTRO_END_SECONDS
      ) {
        introStartSeconds = Math.round(startTime);
        introEndSeconds = Math.round(endTime);
      } else if (
        skipType === 'ed' &&
        Number.isFinite(startTime) &&
        startTime >= MIN_OUTRO_START_SECONDS &&
        startTime <= MAX_OUTRO_START_SECONDS
      ) {
        outroStartSeconds = Math.round(startTime);
      }
    }

    const formatted = formatSkipMarkersRecord({
      introStartSeconds,
      introEndSeconds,
      outroStartSeconds,
      source: 'aniskip',
    });
    if (!formatted) {
      aniskipCache.set(cacheKey, ANISKIP_NEGATIVE_SENTINEL, ANISKIP_NEGATIVE_CACHE_TTL_MS);
      return null;
    }
    aniskipCache.set(cacheKey, formatted, ANISKIP_CACHE_TTL_MS);
    return formatted;
  } catch {
    aniskipCache.set(cacheKey, ANISKIP_NEGATIVE_SENTINEL, ANISKIP_TRANSIENT_ERROR_CACHE_TTL_MS);
    return null;
  }
}

function detectOutroFromCueGap({ cues, durationSeconds }) {
  const dur = Number(durationSeconds);
  if (!Number.isFinite(dur) || dur <= 600 || !Array.isArray(cues) || cues.length < 4) {
    return null;
  }

  let lastCueEnd = 0;
  for (const cue of cues) {
    const end = Number(cue?.endSeconds ?? cue?.end);
    if (Number.isFinite(end) && end > lastCueEnd && end <= dur) {
      lastCueEnd = end;
    }
  }
  if (lastCueEnd < MIN_OUTRO_START_SECONDS) {
    return null;
  }

  const trailingGap = dur - lastCueEnd;
  const maxCreditsWindow = Math.min(360, dur * 0.25);
  if (trailingGap < 35 || trailingGap > maxCreditsWindow) {
    return null;
  }

  const outroStartSeconds = Math.min(
    Math.round(dur - 5),
    Math.max(MIN_OUTRO_START_SECONDS, Math.round(lastCueEnd + 2))
  );
  return formatSkipMarkersRecord({
    introStartSeconds: null,
    introEndSeconds: null,
    outroStartSeconds,
    source: 'auto',
  });
}

export async function detectAutoSkipMarkers({
  episodeId: _episodeId = null,
  malId = null,
  episodeNumber = 1,
  durationSeconds = 0,
  cues = null,
} = {}) {
  if (malId) {
    const aniSkip = await fetchAniSkipMarkers({
      malId,
      episodeNumber,
      durationSeconds,
    });
    if (aniSkip) {
      return aniSkip;
    }
  }

  return detectOutroFromCueGap({ cues, durationSeconds });
}

export function clearAutoSkipCache() {
  aniskipCache.clear();
}

export function _setSkipMarkersDbQueryForTests(fn) {
  dbQueryFn = typeof fn === 'function' ? fn : query;
  dbWithTransactionFn = typeof fn === 'function' ? (cb) => cb({ query: fn }) : withTransaction;
}

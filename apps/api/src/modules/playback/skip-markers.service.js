import path from 'node:path';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { canonicalTitleSlug } from '../../integrations/video-provider/multi-source.aggregator.js';

const MAX_INTRO_END_SECONDS = 600;
const MIN_INTRO_DURATION_EXCLUSIVE = 5;
const MAX_RECAP_END_SECONDS = 600;
const MIN_RECAP_DURATION_EXCLUSIVE = 5;
const MIN_OUTRO_START_SECONDS = 60;
const MAX_OUTRO_START_SECONDS = 86400;
const MAX_EPISODE_NUMBER = 100000;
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

let dbQueryFn = query;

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

  return {
    introStartSeconds,
    introEndSeconds,
    outroStartSeconds,
    ...(hasRecap ? { recapStartSeconds, recapEndSeconds } : {}),
    source: record.isAdminOverride ? 'admin' : record.source === 'admin' ? 'admin' : 'community',
  };
}

function recomputeCommunityConsensus(votesMap) {
  const votes = votesMap && typeof votesMap === 'object' ? Object.values(votesMap) : [];
  const introStarts = [];
  const introEnds = [];
  const introDurations = [];
  const recapStarts = [];
  const recapEnds = [];
  const recapDurations = [];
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
        introStarts.push(s);
        introEnds.push(e);
        introDurations.push(e - s);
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
        recapStarts.push(s);
        recapEnds.push(e);
        recapDurations.push(e - s);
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

  let introStartSeconds = null;
  let introEndSeconds = null;
  if (introStarts.length > 0 && introEnds.length > 0) {
    introStartSeconds = computeMedian(introStarts);
    introEndSeconds = computeMedian(introEnds);
    if (introEndSeconds <= introStartSeconds + MIN_INTRO_DURATION_EXCLUSIVE) {
      const medianDuration = Math.max(
        MIN_INTRO_DURATION_EXCLUSIVE + 1,
        computeMedian(introDurations)
      );
      introEndSeconds = Math.min(MAX_INTRO_END_SECONDS, introStartSeconds + medianDuration);
    }
  }

  let recapStartSeconds = null;
  let recapEndSeconds = null;
  if (recapStarts.length > 0 && recapEnds.length > 0) {
    recapStartSeconds = computeMedian(recapStarts);
    recapEndSeconds = computeMedian(recapEnds);
    if (recapEndSeconds <= recapStartSeconds + MIN_RECAP_DURATION_EXCLUSIVE) {
      const medianDuration = Math.max(
        MIN_RECAP_DURATION_EXCLUSIVE + 1,
        computeMedian(recapDurations)
      );
      recapEndSeconds = Math.min(MAX_RECAP_END_SECONDS, recapStartSeconds + medianDuration);
    }
  }

  const outroStartSeconds = outroStarts.length > 0 ? computeMedian(outroStarts) : null;

  return {
    introStartSeconds,
    introEndSeconds,
    recapStartSeconds,
    recapEndSeconds,
    outroStartSeconds,
  };
}

function applySubmissionToRecord(existing, { titleSlug, episodeNumber, userId, isAdmin, validated }) {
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
    base.updatedBy = userId;
    base.updatedAt = nowIso;
    return base;
  }

  const prevVote =
    base.votes[userId] && typeof base.votes[userId] === 'object' ? base.votes[userId] : {};
  base.votes[userId] = {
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

  if (!base.isAdminOverride) {
    const consensus = recomputeCommunityConsensus(base.votes);
    base.introStartSeconds = consensus.introStartSeconds;
    base.introEndSeconds = consensus.introEndSeconds;
    base.recapStartSeconds = consensus.recapStartSeconds;
    base.recapEndSeconds = consensus.recapEndSeconds;
    base.outroStartSeconds = consensus.outroStartSeconds;
    base.source = 'community';
    base.updatedBy = userId;
    base.updatedAt = nowIso;
  }

  return base;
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
      const consensus = recomputeCommunityConsensus(votes);
      recapStartSeconds = consensus.recapStartSeconds;
      recapEndSeconds = consensus.recapEndSeconds;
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
                      outro_start_seconds, recap_start_seconds, recap_end_seconds, is_admin_override
               FROM movie.episode_skip_markers
               WHERE title_slug = $1 AND episode_number IN ($2, 0)
               ORDER BY CASE WHEN episode_number = $2 THEN 0 ELSE 1 END
               LIMIT 1`,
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
    } catch (err) {
      if (err?.code !== '42703') {
        throw err;
      }
      res =
        episodeNumber > 0
          ? await dbQueryFn(
              `SELECT title_slug, episode_number, intro_start_seconds, intro_end_seconds,
                      outro_start_seconds, submissions, is_admin_override
               FROM movie.episode_skip_markers
               WHERE title_slug = $1 AND episode_number IN ($2, 0)
               ORDER BY CASE WHEN episode_number = $2 THEN 0 ELSE 1 END
               LIMIT 1`,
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

    const row = res?.rows?.[0];
    if (row) {
      const formatted = formatSkipMarkersRecord(mapDbRowToRecord(row));
      if (formatted) {
        return formatted;
      }
    }
  }
  return null;
}

async function submitSkipMarkersToPostgres({ titleSlug, episodeNumber, userId, isAdmin, validated }) {
  let existingRes;
  let supportsRecapCols = true;
  try {
    existingRes = await dbQueryFn(
      `SELECT title_slug, episode_number, intro_start_seconds, intro_end_seconds,
              outro_start_seconds, recap_start_seconds, recap_end_seconds,
              submissions, is_admin_override, updated_at
       FROM movie.episode_skip_markers
       WHERE title_slug = $1 AND episode_number = $2
       LIMIT 1`,
      [titleSlug, episodeNumber]
    );
  } catch (err) {
    if (err?.code !== '42703') {
      throw err;
    }
    supportsRecapCols = false;
    existingRes = await dbQueryFn(
      `SELECT title_slug, episode_number, intro_start_seconds, intro_end_seconds,
              outro_start_seconds, submissions, is_admin_override, updated_at
       FROM movie.episode_skip_markers
       WHERE title_slug = $1 AND episode_number = $2
       LIMIT 1`,
      [titleSlug, episodeNumber]
    );
  }

  const existingRecord = mapDbRowToRecord(existingRes?.rows?.[0] || null);
  const nextRecord = applySubmissionToRecord(existingRecord, {
    titleSlug,
    episodeNumber,
    userId,
    isAdmin,
    validated,
  });
  const submissionsArray = serializeVotesMapToSubmissionsArray(nextRecord.votes);

  if (supportsRecapCols) {
    try {
      await dbQueryFn(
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
      return formatSkipMarkersRecord(nextRecord);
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

  await dbQueryFn(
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

  return formatSkipMarkersRecord(nextRecord);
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
  const isAdmin = user?.role === 'admin' || user?.isAdmin === true;

  if (env.hasDatabaseUrl) {
    try {
      const skipMarkers = await submitSkipMarkersToPostgres({
        titleSlug: normalizedSlug,
        episodeNumber: normalizedEp,
        userId,
        isAdmin,
        validated,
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

  const skipMarkers = await skipMarkersStore.mutate((state) => {
    if (!state.entries || typeof state.entries !== 'object' || Array.isArray(state.entries)) {
      state.entries = {};
    }
    const storeKey = makeStoreKey(normalizedSlug, normalizedEp);
    const existing = Object.prototype.hasOwnProperty.call(state.entries, storeKey)
      ? state.entries[storeKey]
      : null;
    const nextRecord = applySubmissionToRecord(existing, {
      titleSlug: normalizedSlug,
      episodeNumber: normalizedEp,
      userId,
      isAdmin,
      validated,
    });
    state.entries[storeKey] = nextRecord;
    return formatSkipMarkersRecord(nextRecord);
  });

  return {
    titleSlug: normalizedSlug,
    episodeNumber: normalizedEp,
    skipMarkers,
  };
}

export function _setSkipMarkersDbQueryForTests(fn) {
  dbQueryFn = typeof fn === 'function' ? fn : query;
}

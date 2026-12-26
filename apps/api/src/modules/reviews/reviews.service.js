import crypto from 'node:crypto';
import fs from 'node:fs';
import fsp from 'node:fs/promises';
import path from 'node:path';
import { validateAndSanitizeUserText } from '../../common/content-moderation.js';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest } from '../../database/supabase-rest.js';
import {
  getRatingsDatasetsStats,
  lookupCinemetaRating,
  lookupImdbRating,
  lookupMovieLensRating,
} from '../../integrations/ratings/ratings-dataset.service.js';
import {
  getArchiveCachedReviews,
  getArchiveTitleBySlug,
} from '../../integrations/video-provider/internet-archive.live.js';
import { getCachedTitleMeta } from '../../integrations/video-provider/multi-source.aggregator.js';
import { deterministicUuid } from '../../integrations/video-provider/provider-utils.js';
import { createNotification } from '../notifications/notifications.service.js';

let fileWriteQueue = Promise.resolve();
let episodeCommentsWriteQueue = Promise.resolve();

function getReviewsFilePath() {
  return path.join(env.dataDir, 'user-reviews.json');
}

function getEpisodeCommentsFilePath() {
  return path.join(env.dataDir, 'episode-comments.json');
}

async function readJsonReviewsStore() {
  const filePath = getReviewsFilePath();
  if (!fs.existsSync(filePath)) {
    return { reviews: [] };
  }
  try {
    const raw = await fsp.readFile(filePath, 'utf8');
    const parsed = JSON.parse(raw);
    return {
      reviews: Array.isArray(parsed?.reviews) ? parsed.reviews : [],
    };
  } catch {
    return { reviews: [] };
  }
}

async function writeJsonReviewsStore(store) {
  const filePath = getReviewsFilePath();
  await fsp.mkdir(path.dirname(filePath), { recursive: true });
  const tempPath = `${filePath}.${process.pid}.${Date.now()}.tmp`;
  await fsp.writeFile(tempPath, JSON.stringify(store, null, 2), 'utf8');
  await fsp.rename(tempPath, filePath);
}

function enqueueJsonMutation(fn) {
  const run = fileWriteQueue.then(fn, fn);
  fileWriteQueue = run.catch(() => {});
  return run;
}

async function readJsonEpisodeCommentsStore() {
  const filePath = getEpisodeCommentsFilePath();
  if (!fs.existsSync(filePath)) {
    return { comments: [] };
  }
  try {
    const raw = await fsp.readFile(filePath, 'utf8');
    const parsed = JSON.parse(raw);
    return {
      comments: Array.isArray(parsed?.comments) ? parsed.comments : [],
    };
  } catch {
    return { comments: [] };
  }
}

async function writeJsonEpisodeCommentsStore(store) {
  const filePath = getEpisodeCommentsFilePath();
  await fsp.mkdir(path.dirname(filePath), { recursive: true });
  const tempPath = `${filePath}.${process.pid}.${Date.now()}.tmp`;
  await fsp.writeFile(tempPath, JSON.stringify(store, null, 2), 'utf8');
  await fsp.rename(tempPath, filePath);
}

function enqueueEpisodeCommentsMutation(fn) {
  const run = episodeCommentsWriteQueue.then(fn, fn);
  episodeCommentsWriteQueue = run.catch(() => {});
  return run;
}

function computeUserSummary(appReviews) {
  const distribution = { 1: 0, 2: 0, 3: 0, 4: 0, 5: 0 };
  let sum = 0;

  for (const review of appReviews) {
    const score = Number.parseInt(String(review.rating), 10);
    if (score >= 1 && score <= 5) {
      distribution[score] += 1;
      sum += score;
    }
  }

  const totalReviews = appReviews.length;
  return {
    averageRating: totalReviews > 0 ? Number((sum / totalReviews).toFixed(1)) : null,
    totalReviews,
    distribution,
  };
}

function formatAppReview(row, { userId, deviceFingerprint }) {
  const isMine = Boolean(
    (userId && row.userId === userId) ||
      (!userId && deviceFingerprint && !row.userId && row.deviceFingerprint === deviceFingerprint)
  );
  return {
    id: row.id,
    titleSlug: row.titleSlug,
    authorName: row.authorName,
    rating: row.rating,
    title: null,
    comment: row.comment || '',
    origin: 'app',
    isMine,
    createdAt: row.createdAt,
    updatedAt: row.updatedAt,
  };
}

function parseArchiveDate(rawDate) {
  if (!rawDate) return new Date(0).toISOString();
  const normalized = String(rawDate).replace(' ', 'T') + (String(rawDate).includes('Z') ? '' : 'Z');
  const ts = Date.parse(normalized);
  if (Number.isFinite(ts)) {
    return new Date(ts).toISOString();
  }
  const fallbackTs = Date.parse(String(rawDate));
  return Number.isFinite(fallbackTs) ? new Date(fallbackTs).toISOString() : new Date(0).toISOString();
}

function formatCommunityArchiveReviews(slug, rawReviews) {
  return rawReviews.map((entry, idx) => {
    const isoDate = parseArchiveDate(entry.reviewdate);
    return {
      id: deterministicUuid(`ia:review:${slug}:${entry.reviewer}:${entry.reviewdate || idx}`),
      titleSlug: slug,
      authorName: entry.reviewer,
      rating: entry.stars,
      title: entry.reviewtitle || null,
      comment: entry.reviewbody || entry.reviewtitle || '',
      origin: 'community',
      isMine: false,
      createdAt: isoDate,
      updatedAt: isoDate,
    };
  });
}

async function resolveTitleMetadataForReviews(slug) {
  let meta = getCachedTitleMeta(slug);
  let archiveReviews = /^ia:/i.test(slug) ? getArchiveCachedReviews(slug) : [];

  if (/^ia:/i.test(slug) && (!meta || archiveReviews.length === 0)) {
    try {
      const archiveDetail = await getArchiveTitleBySlug(slug);
      meta = {
        id: archiveDetail.id,
        imdbId: archiveDetail.imdbId ?? null,
        tmdbId: archiveDetail.tmdbId ?? null,
        rating: archiveDetail.rating ?? null,
        voteCount: archiveDetail.voteCount ?? null,
        source: 'archive',
        archiveId: slug.replace(/^ia:/i, ''),
      };
      archiveReviews = getArchiveCachedReviews(slug);
    } catch {
      // Non-fatal Archive fetch failure
    }
  }

  if (!meta && env.hasDatabaseUrl) {
    try {
      const dbTitle = await query(
        `SELECT id, seo_meta
         FROM movie.titles
         WHERE slug = $1
         LIMIT 1`,
        [slug]
      );
      const row = dbTitle.rows[0];
      if (row) {
        const seo = row.seo_meta && typeof row.seo_meta === 'object' ? row.seo_meta : {};
        meta = {
          id: row.id,
          imdbId: typeof seo.imdbId === 'string' ? seo.imdbId : null,
          tmdbId: seo.tmdbId ? String(seo.tmdbId) : null,
          rating: typeof seo.rating === 'number' ? seo.rating : null,
          voteCount: typeof seo.voteCount === 'number' ? seo.voteCount : null,
          source: typeof seo.source === 'string' ? seo.source : null,
          archiveId: typeof seo.identifier === 'string' ? seo.identifier : null,
        };
      }
    } catch {
      // Non-fatal DB lookup failure
    }
  }

  return { meta, archiveReviews };
}

async function buildExternalRatings(slug, meta) {
  const externalRatings = [];
  const imdbId = meta?.imdbId || null;
  const tmdbId = meta?.tmdbId || null;

  if (meta?.source !== 'archive' && typeof meta?.rating === 'number' && meta.rating > 0) {
    externalRatings.push({
      source: 'tmdb',
      label: 'TMDB',
      rating: Number(meta.rating.toFixed(1)),
      scale: 10,
      votes: typeof meta.voteCount === 'number' ? meta.voteCount : null,
      imdbId,
    });
  }

  let dbExternalRow = null;
  if (env.hasDatabaseUrl && imdbId) {
    try {
      const res = await query(
        `SELECT imdb_id, tmdb_id, imdb_rating, imdb_votes, movielens_rating, movielens_votes, movielens_histogram, movielens_tags
         FROM movie.external_ratings
         WHERE imdb_id = $1
         LIMIT 1`,
        [imdbId]
      );
      dbExternalRow = res.rows[0] || null;
    } catch {
      dbExternalRow = null;
    }
  }

  if (imdbId) {
    let imdbEntry = lookupImdbRating(imdbId);
    if (!imdbEntry && dbExternalRow?.imdb_rating != null) {
      imdbEntry = {
        imdbId,
        rating: Number(dbExternalRow.imdb_rating),
        votes: dbExternalRow.imdb_votes ?? null,
      };
    }
    if (!imdbEntry) {
      imdbEntry = await lookupCinemetaRating(imdbId);
    }
    if (imdbEntry && imdbEntry.rating > 0) {
      externalRatings.push({
        source: 'imdb',
        label: 'IMDb',
        rating: imdbEntry.rating,
        scale: 10,
        votes: imdbEntry.votes ?? null,
        imdbId: imdbEntry.imdbId,
      });
    }
  }

  let mlEntry = lookupMovieLensRating({ imdbId, tmdbId });
  if (!mlEntry && dbExternalRow?.movielens_rating != null) {
    mlEntry = {
      rating: Number(dbExternalRow.movielens_rating),
      scale: 5,
      votes: dbExternalRow.movielens_votes ?? null,
      histogram: dbExternalRow.movielens_histogram || {},
      tags: Array.isArray(dbExternalRow.movielens_tags) ? dbExternalRow.movielens_tags : [],
    };
  }
  if (mlEntry && mlEntry.rating > 0) {
    externalRatings.push({
      source: 'movielens',
      label: 'Cộng đồng',
      rating: mlEntry.rating,
      scale: 5,
      votes: mlEntry.votes ?? null,
      histogram: mlEntry.histogram,
      tags: mlEntry.tags,
    });
  }

  if (/^ia:/i.test(slug) && typeof meta?.rating === 'number' && meta.rating > 0) {
    externalRatings.push({
      source: 'archive',
      label: 'Kho kinh điển',
      rating: Number(meta.rating.toFixed(1)),
      scale: 10,
      votes: typeof meta.voteCount === 'number' ? meta.voteCount : null,
    });
  }

  return externalRatings;
}

function validateSlug(slug) {
  const clean = typeof slug === 'string' ? slug.trim() : '';
  if (!clean) {
    throw new HttpError(400, 'Title slug is required');
  }
  return clean;
}

function validateAuthorIdentity({ userId, deviceFingerprint }) {
  const cleanFp = typeof deviceFingerprint === 'string' ? deviceFingerprint.trim() : '';
  if (!userId && cleanFp.length < 4) {
    throw new HttpError(400, 'Authentication or valid deviceFingerprint (min 4 chars) is required');
  }
  return { userId: userId || null, deviceFingerprint: cleanFp || null };
}

function mapTitleReviewRow(row) {
  return {
    id: row.id,
    titleSlug: row.title_slug,
    userId: row.user_id ?? null,
    deviceFingerprint: row.device_fingerprint ?? null,
    authorName: row.author_name,
    rating: Number(row.rating),
    comment: row.comment || '',
    createdAt: row.created_at instanceof Date ? row.created_at.toISOString() : row.created_at,
    updatedAt: row.updated_at instanceof Date ? row.updated_at.toISOString() : row.updated_at,
  };
}

async function fetchAppReviewsForSlug(slug) {
  if (isSupabaseRestEnabled()) {
    const [cloudRows, localStore] = await Promise.all([
      supabaseRestRequest('title_reviews', {
        method: 'GET',
        query: {
          title_slug: `eq.${slug}`,
          select: 'id,title_slug,user_id,device_fingerprint,author_name,rating,comment,created_at,updated_at',
          order: 'updated_at.desc,created_at.desc',
        },
      }),
      readJsonReviewsStore(),
    ]);
    const cloudMapped = (Array.isArray(cloudRows) ? cloudRows : []).map(mapTitleReviewRow);
    const seen = new Set(cloudMapped.map((r) => r.id));
    const localExtras = localStore.reviews.filter(
      (entry) => entry.titleSlug === slug && !entry.userId && !seen.has(entry.id)
    );
    return [...cloudMapped, ...localExtras].sort(
      (a, b) => Date.parse(b.updatedAt || b.createdAt || 0) - Date.parse(a.updatedAt || a.createdAt || 0)
    );
  }

  if (env.hasDatabaseUrl) {
    const result = await query(
      `SELECT id, title_slug, user_id, device_fingerprint, author_name, rating, comment, created_at, updated_at
       FROM movie.title_reviews
       WHERE title_slug = $1
       ORDER BY updated_at DESC, created_at DESC`,
      [slug]
    );
    return result.rows.map(mapTitleReviewRow);
  }

  const store = await readJsonReviewsStore();
  return store.reviews
    .filter((entry) => entry.titleSlug === slug)
    .sort((a, b) => Date.parse(b.updatedAt || b.createdAt || 0) - Date.parse(a.updatedAt || a.createdAt || 0));
}

export async function getDatasetsStatus() {
  return getRatingsDatasetsStats();
}

export async function getTitleReviews({
  slug,
  userId = null,
  deviceFingerprint = null,
  page = 1,
  limit = 20,
}) {
  const cleanSlug = validateSlug(slug);
  const cleanFp = typeof deviceFingerprint === 'string' && deviceFingerprint.trim() ? deviceFingerprint.trim() : null;
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 20;

  const [rawAppReviews, { meta, archiveReviews }] = await Promise.all([
    fetchAppReviewsForSlug(cleanSlug),
    resolveTitleMetadataForReviews(cleanSlug),
  ]);

  const externalRatings = await buildExternalRatings(cleanSlug, meta);
  const formattedAppReviews = rawAppReviews.map((row) =>
    formatAppReview(row, { userId, deviceFingerprint: cleanFp })
  );
  const userSummary = computeUserSummary(formattedAppReviews);
  const myReview = formattedAppReviews.find((entry) => entry.isMine) || null;
  const communityReviews = formatCommunityArchiveReviews(cleanSlug, archiveReviews);

  const combined = [...formattedAppReviews, ...communityReviews];
  const offset = (safePage - 1) * safeLimit;

  return {
    titleSlug: cleanSlug,
    userSummary,
    myReview,
    externalRatings,
    reviews: combined.slice(offset, offset + safeLimit),
    total: combined.length,
  };
}

export async function upsertTitleReview({
  slug,
  userId = null,
  deviceFingerprint = null,
  authorName,
  rating,
  comment = '',
  accessToken = null,
}) {
  const cleanSlug = validateSlug(slug);
  const identity = validateAuthorIdentity({ userId, deviceFingerprint });

  const parsedRating = Number(rating);
  if (!Number.isInteger(parsedRating) || parsedRating < 1 || parsedRating > 5) {
    throw new HttpError(400, 'rating must be an integer between 1 and 5');
  }

  const cleanAuthor = validateAndSanitizeUserText(authorName, {
    fieldName: 'authorName',
    minLength: 1,
    maxLength: 60,
  });

  const cleanComment = validateAndSanitizeUserText(comment, {
    fieldName: 'comment',
    minLength: 0,
    maxLength: 1000,
    allowEmpty: true,
  });

  if (isSupabaseRestEnabled() && accessToken && identity.userId) {
    const existingRows = await supabaseRestRequest('title_reviews', {
      method: 'GET',
      query: {
        title_slug: `eq.${cleanSlug}`,
        user_id: `eq.${identity.userId}`,
        select: 'id',
        limit: '1',
      },
      accessToken,
    });
    const existingRow = Array.isArray(existingRows) ? existingRows[0] : null;
    const nowIso = new Date().toISOString();
    let savedRows;
    if (existingRow?.id) {
      savedRows = await supabaseRestRequest('title_reviews', {
        method: 'PATCH',
        query: {
          id: `eq.${existingRow.id}`,
          user_id: `eq.${identity.userId}`,
        },
        body: {
          author_name: cleanAuthor,
          rating: parsedRating,
          comment: cleanComment,
          updated_at: nowIso,
        },
        accessToken,
        prefer: 'return=representation',
      });
    } else {
      savedRows = await supabaseRestRequest('title_reviews', {
        method: 'POST',
        body: {
          title_slug: cleanSlug,
          title_id: null,
          user_id: identity.userId,
          device_fingerprint: null,
          author_name: cleanAuthor,
          rating: parsedRating,
          comment: cleanComment,
        },
        accessToken,
        prefer: 'return=representation',
      });
    }
    const row = Array.isArray(savedRows) ? savedRows[0] : savedRows;
    const allReviews = await fetchAppReviewsForSlug(cleanSlug);
    return {
      review: formatAppReview(mapTitleReviewRow(row), identity),
      userSummary: computeUserSummary(allReviews),
    };
  }

  if (env.hasDatabaseUrl) {
    let titleId = null;
    try {
      const titleRes = await query(`SELECT id FROM movie.titles WHERE slug = $1 LIMIT 1`, [cleanSlug]);
      titleId = titleRes.rows[0]?.id ?? null;
    } catch {
      titleId = null;
    }

    const upsertRes = identity.userId
      ? await query(
          `INSERT INTO movie.title_reviews (
             title_slug, title_id, user_id, device_fingerprint, author_name, rating, comment
           )
           VALUES ($1, $2, $3, $4, $5, $6, $7)
           ON CONFLICT (title_slug, user_id) WHERE user_id IS NOT NULL
           DO UPDATE SET
             author_name = EXCLUDED.author_name,
             rating = EXCLUDED.rating,
             comment = EXCLUDED.comment,
             updated_at = now()
           RETURNING id, title_slug, user_id, device_fingerprint, author_name, rating, comment, created_at, updated_at`,
          [cleanSlug, titleId, identity.userId, identity.deviceFingerprint, cleanAuthor, parsedRating, cleanComment]
        )
      : await query(
          `INSERT INTO movie.title_reviews (
             title_slug, title_id, user_id, device_fingerprint, author_name, rating, comment
           )
           VALUES ($1, $2, NULL, $3, $4, $5, $6)
           ON CONFLICT (title_slug, device_fingerprint) WHERE user_id IS NULL AND device_fingerprint IS NOT NULL
           DO UPDATE SET
             author_name = EXCLUDED.author_name,
             rating = EXCLUDED.rating,
             comment = EXCLUDED.comment,
             updated_at = now()
           RETURNING id, title_slug, user_id, device_fingerprint, author_name, rating, comment, created_at, updated_at`,
          [cleanSlug, titleId, identity.deviceFingerprint, cleanAuthor, parsedRating, cleanComment]
        );

    const row = upsertRes.rows[0];
    const allReviews = await fetchAppReviewsForSlug(cleanSlug);
    return {
      review: formatAppReview(
        {
          id: row.id,
          titleSlug: row.title_slug,
          userId: row.user_id ?? null,
          deviceFingerprint: row.device_fingerprint ?? null,
          authorName: row.author_name,
          rating: Number(row.rating),
          comment: row.comment || '',
          createdAt: row.created_at instanceof Date ? row.created_at.toISOString() : row.created_at,
          updatedAt: row.updated_at instanceof Date ? row.updated_at.toISOString() : row.updated_at,
        },
        identity
      ),
      userSummary: computeUserSummary(allReviews),
    };
  }

  return enqueueJsonMutation(async () => {
    const store = await readJsonReviewsStore();
    const nowIso = new Date().toISOString();

    const existingIdx = store.reviews.findIndex((entry) => {
      if (entry.titleSlug !== cleanSlug) return false;
      if (identity.userId) return entry.userId === identity.userId;
      return !entry.userId && entry.deviceFingerprint === identity.deviceFingerprint;
    });

    let savedRecord;
    if (existingIdx >= 0) {
      savedRecord = {
        ...store.reviews[existingIdx],
        authorName: cleanAuthor,
        rating: parsedRating,
        comment: cleanComment,
        updatedAt: nowIso,
      };
      store.reviews[existingIdx] = savedRecord;
    } else {
      savedRecord = {
        id: crypto.randomUUID(),
        titleSlug: cleanSlug,
        userId: identity.userId,
        deviceFingerprint: identity.deviceFingerprint,
        authorName: cleanAuthor,
        rating: parsedRating,
        comment: cleanComment,
        createdAt: nowIso,
        updatedAt: nowIso,
      };
      store.reviews.push(savedRecord);
    }

    await writeJsonReviewsStore(store);

    const titleReviews = store.reviews
      .filter((entry) => entry.titleSlug === cleanSlug)
      .sort((a, b) => Date.parse(b.updatedAt || b.createdAt || 0) - Date.parse(a.updatedAt || a.createdAt || 0));

    return {
      review: formatAppReview(savedRecord, identity),
      userSummary: computeUserSummary(titleReviews),
    };
  });
}

export async function deleteTitleReview({
  slug,
  reviewId,
  userId = null,
  deviceFingerprint = null,
  isAdmin = false,
  accessToken = null,
}) {
  const cleanSlug = validateSlug(slug);
  const cleanReviewId = typeof reviewId === 'string' ? reviewId.trim() : '';
  if (!cleanReviewId) {
    throw new HttpError(400, 'reviewId is required');
  }
  const identity = isAdmin
    ? { userId: userId || null, deviceFingerprint: null }
    : validateAuthorIdentity({ userId, deviceFingerprint });

  if (isSupabaseRestEnabled() && accessToken && identity.userId) {
    const deletedRows = await supabaseRestRequest('title_reviews', {
      method: 'DELETE',
      query: {
        id: `eq.${cleanReviewId}`,
        title_slug: `eq.${cleanSlug}`,
        user_id: `eq.${identity.userId}`,
      },
      accessToken,
      prefer: 'return=representation',
    });
    if (!Array.isArray(deletedRows) || deletedRows.length === 0) {
      throw new HttpError(404, 'Review not found');
    }
    return { deleted: true };
  }

  if (env.hasDatabaseUrl) {
    const existingRes = await query(
      `SELECT id, user_id, device_fingerprint
       FROM movie.title_reviews
       WHERE id = $1 AND title_slug = $2
       LIMIT 1`,
      [cleanReviewId, cleanSlug]
    );
    const existing = existingRes.rows[0];
    if (!existing) {
      throw new HttpError(404, 'Review not found');
    }

    const isOwner = identity.userId
      ? existing.user_id === identity.userId
      : !existing.user_id && existing.device_fingerprint === identity.deviceFingerprint;
    if (!isAdmin && !isOwner) {
      throw new HttpError(403, 'You do not have permission to delete this review', 'Forbidden');
    }

    await query(`DELETE FROM movie.title_reviews WHERE id = $1 AND title_slug = $2`, [
      cleanReviewId,
      cleanSlug,
    ]);
    return { deleted: true };
  }

  return enqueueJsonMutation(async () => {
    const store = await readJsonReviewsStore();
    const idx = store.reviews.findIndex(
      (entry) => entry.id === cleanReviewId && entry.titleSlug === cleanSlug
    );
    if (idx < 0) {
      throw new HttpError(404, 'Review not found');
    }

    const existing = store.reviews[idx];
    const isOwner = identity.userId
      ? existing.userId === identity.userId
      : !existing.userId && existing.deviceFingerprint === identity.deviceFingerprint;
    if (!isAdmin && !isOwner) {
      throw new HttpError(403, 'You do not have permission to delete this review', 'Forbidden');
    }

    store.reviews.splice(idx, 1);
    await writeJsonReviewsStore(store);
    return { deleted: true };
  });
}

export async function listRecentReviewsAdmin({ page = 1, limit = 30 } = {}) {
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 100) : 30;
  const offset = (safePage - 1) * safeLimit;
  const datasets = getRatingsDatasetsStats();

  if (env.hasDatabaseUrl) {
    const [countRes, rowsRes] = await Promise.all([
      query(`SELECT count(*)::int AS total FROM movie.title_reviews`),
      query(
        `SELECT id, title_slug, user_id, device_fingerprint, author_name, rating, comment, created_at, updated_at
         FROM movie.title_reviews
         ORDER BY updated_at DESC, created_at DESC
         LIMIT $1 OFFSET $2`,
        [safeLimit, offset]
      ),
    ]);

    const reviews = rowsRes.rows.map((row) =>
      formatAppReview(
        {
          id: row.id,
          titleSlug: row.title_slug,
          userId: row.user_id ?? null,
          deviceFingerprint: row.device_fingerprint ?? null,
          authorName: row.author_name,
          rating: Number(row.rating),
          comment: row.comment || '',
          createdAt: row.created_at instanceof Date ? row.created_at.toISOString() : row.created_at,
          updatedAt: row.updated_at instanceof Date ? row.updated_at.toISOString() : row.updated_at,
        },
        { userId: null, deviceFingerprint: null }
      )
    );

    return {
      reviews,
      total: countRes.rows[0]?.total ?? 0,
      datasets,
    };
  }

  const store = await readJsonReviewsStore();
  const sorted = [...store.reviews].sort(
    (a, b) => Date.parse(b.updatedAt || b.createdAt || 0) - Date.parse(a.updatedAt || a.createdAt || 0)
  );
  const reviews = sorted
    .slice(offset, offset + safeLimit)
    .map((entry) => formatAppReview(entry, { userId: null, deviceFingerprint: null }));

  return {
    reviews,
    total: sorted.length,
    datasets,
  };
}

function validateEpisodeId(episodeId) {
  const cleanEpisodeId = typeof episodeId === 'string' ? episodeId.trim() : '';
  if (!cleanEpisodeId || cleanEpisodeId.length > 160) {
    throw new HttpError(400, 'Invalid episodeId', 'BadRequest');
  }
  return cleanEpisodeId;
}

function computeEpisodeCommentsSummary(items) {
  const rated = items.filter((item) => Number.isInteger(item.rating) && item.rating >= 1 && item.rating <= 5);
  const ratedCount = rated.length;
  const averageRating = ratedCount
    ? Number((rated.reduce((sum, item) => sum + item.rating, 0) / ratedCount).toFixed(1))
    : null;
  return {
    count: items.length,
    ratedCount,
    averageRating,
  };
}

function resolveActorKey({ userId, deviceFingerprint }) {
  if (userId) return `u:${userId}`;
  if (deviceFingerprint) return `fp:${deviceFingerprint}`;
  return null;
}

function formatEpisodeComment(row, { userId, deviceFingerprint, likedCommentIds = null } = {}) {
  const isMine = Boolean(
    (userId && row.userId && row.userId === userId) ||
    (!userId && deviceFingerprint && row.deviceFingerprint && row.deviceFingerprint === deviceFingerprint)
  );
  const actorKey = resolveActorKey({ userId, deviceFingerprint });
  const isLikedByMe = likedCommentIds
    ? likedCommentIds.has(row.id)
    : Boolean(actorKey && Array.isArray(row.likedActorKeys) && row.likedActorKeys.includes(actorKey));

  return {
    id: row.id,
    titleSlug: row.titleSlug,
    episodeId: row.episodeId,
    episodeNumber: row.episodeNumber ?? null,
    episodeTitle: row.episodeTitle ?? null,
    parentId: row.parentId ?? null,
    isSpoiler: Boolean(row.isSpoiler),
    likeCount: Number(row.likeCount ?? 0),
    isLikedByMe,
    authorName: row.authorName,
    rating: row.rating ?? null,
    comment: row.comment || '',
    createdAt: row.createdAt,
    updatedAt: row.updatedAt,
    isMine,
  };
}

function mapEpisodeCommentRow(row) {
  return {
    id: row.id,
    titleSlug: row.title_slug,
    episodeId: row.episode_id,
    episodeNumber: row.episode_number == null ? null : Number(row.episode_number),
    episodeTitle: row.episode_title ?? null,
    parentId: row.parent_id ?? null,
    isSpoiler: Boolean(row.is_spoiler),
    likeCount: Number(row.like_count ?? 0),
    userId: row.user_id ?? null,
    deviceFingerprint: row.device_fingerprint ?? null,
    authorName: row.author_name,
    rating: row.rating == null ? null : Number(row.rating),
    comment: row.comment || '',
    createdAt: row.created_at instanceof Date ? row.created_at.toISOString() : row.created_at,
    updatedAt: row.updated_at instanceof Date ? row.updated_at.toISOString() : row.updated_at,
  };
}

async function fetchEpisodeCommentsRows(slug, episodeId = null) {
  if (isSupabaseRestEnabled()) {
    const queryParams = {
      title_slug: `eq.${slug}`,
      select:
        'id,title_slug,episode_id,episode_number,episode_title,parent_id,is_spoiler,like_count,user_id,device_fingerprint,author_name,rating,comment,created_at,updated_at',
      order: 'created_at.desc',
    };
    if (episodeId) {
      queryParams.episode_id = `eq.${episodeId}`;
    }
    const [cloudRows, localStore] = await Promise.all([
      supabaseRestRequest('episode_comments', { method: 'GET', query: queryParams }),
      readJsonEpisodeCommentsStore(),
    ]);
    const cloudMapped = (Array.isArray(cloudRows) ? cloudRows : []).map(mapEpisodeCommentRow);
    if (cloudMapped.length > 0) {
      const commentIds = cloudMapped.map((c) => c.id);
      const likes = await supabaseRestRequest('episode_comment_likes', {
        method: 'GET',
        query: {
          comment_id: `in.(${commentIds.join(',')})`,
          select: 'comment_id',
        },
      }).catch(() => null);
      if (Array.isArray(likes)) {
        const countById = new Map();
        for (const row of likes) {
          countById.set(row.comment_id, (countById.get(row.comment_id) || 0) + 1);
        }
        for (const comment of cloudMapped) {
          comment.likeCount = countById.get(comment.id) ?? comment.likeCount;
        }
      }
    }
    const seen = new Set(cloudMapped.map((c) => c.id));
    const localExtras = localStore.comments.filter(
      (entry) =>
        entry.titleSlug === slug &&
        (!episodeId || entry.episodeId === episodeId) &&
        !entry.userId &&
        !seen.has(entry.id)
    );
    return [...cloudMapped, ...localExtras].sort(
      (a, b) => Date.parse(b.createdAt || 0) - Date.parse(a.createdAt || 0)
    );
  }

  if (env.hasDatabaseUrl) {
    const res = episodeId
      ? await query(
          `SELECT id, title_slug, episode_id, episode_number, episode_title, parent_id,
                  is_spoiler, like_count, user_id, device_fingerprint,
                  author_name, rating, comment, created_at, updated_at
           FROM movie.episode_comments
           WHERE title_slug = $1 AND episode_id = $2
           ORDER BY created_at DESC`,
          [slug, episodeId]
        )
      : await query(
          `SELECT id, title_slug, episode_id, episode_number, episode_title, parent_id,
                  is_spoiler, like_count, user_id, device_fingerprint,
                  author_name, rating, comment, created_at, updated_at
           FROM movie.episode_comments
           WHERE title_slug = $1
           ORDER BY created_at DESC`,
          [slug]
        );
    return res.rows.map(mapEpisodeCommentRow);
  }

  const store = await readJsonEpisodeCommentsStore();
  return store.comments
    .filter((entry) => entry.titleSlug === slug && (!episodeId || entry.episodeId === episodeId))
    .sort((a, b) => Date.parse(b.createdAt || 0) - Date.parse(a.createdAt || 0));
}

async function fetchLikedCommentIds({ actorKey, commentIds }) {
  if (!actorKey || !commentIds.length) {
    return null;
  }
  if (isSupabaseRestEnabled()) {
    const rows = await supabaseRestRequest('episode_comment_likes', {
      method: 'GET',
      query: {
        actor_key: `eq.${actorKey}`,
        comment_id: `in.(${commentIds.join(',')})`,
        select: 'comment_id',
      },
    }).catch(() => null);
    if (!Array.isArray(rows)) return null;
    return new Set(rows.map((r) => r.comment_id));
  }
  if (!env.hasDatabaseUrl) {
    return null;
  }
  const res = await query(
    `SELECT comment_id
     FROM movie.episode_comment_likes
     WHERE actor_key = $1 AND comment_id = ANY($2::uuid[])`,
    [actorKey, commentIds]
  );
  return new Set(res.rows.map((r) => r.comment_id));
}

export async function getEpisodeComments({
  slug,
  episodeId = null,
  userId = null,
  deviceFingerprint = null,
  page = 1,
  limit = 20,
}) {
  const cleanSlug = validateSlug(slug);
  const normalizedEpisodeId = typeof episodeId === 'string' && episodeId.trim() && episodeId.trim() !== 'all'
    ? validateEpisodeId(episodeId)
    : null;
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 20;
  const offset = (safePage - 1) * safeLimit;

  const rows = await fetchEpisodeCommentsRows(cleanSlug, normalizedEpisodeId);
  const summary = computeEpisodeCommentsSummary(rows);
  const actorKey = resolveActorKey({ userId, deviceFingerprint });
  const likedIds = await fetchLikedCommentIds({
    actorKey,
    commentIds: rows.map((r) => r.id),
  });

  const repliesByParent = new Map();
  const topLevel = [];
  for (const row of rows) {
    if (row.parentId) {
      if (!repliesByParent.has(row.parentId)) {
        repliesByParent.set(row.parentId, []);
      }
      repliesByParent.get(row.parentId).push(row);
    } else {
      topLevel.push(row);
    }
  }

  const comments = topLevel.slice(offset, offset + safeLimit).map((entry) => {
    const rawReplies = (repliesByParent.get(entry.id) || []).slice().sort(
      (a, b) => Date.parse(a.createdAt || 0) - Date.parse(b.createdAt || 0)
    );
    const formatted = formatEpisodeComment(entry, {
      userId,
      deviceFingerprint,
      likedCommentIds: likedIds,
    });
    const replies = rawReplies.map((rep) =>
      formatEpisodeComment(rep, { userId, deviceFingerprint, likedCommentIds: likedIds })
    );
    return {
      ...formatted,
      replyCount: replies.length,
      replies,
    };
  });

  return {
    titleSlug: cleanSlug,
    episodeId: normalizedEpisodeId,
    summary,
    comments,
    page: safePage,
    limit: safeLimit,
    total: topLevel.length,
  };
}

async function notifyParentCommentAuthor({
  parentUserId,
  replierUserId,
  authorName,
  titleSlug,
  episodeId,
}) {
  if (!parentUserId || parentUserId === replierUserId) {
    return;
  }
  try {
    const text = `${authorName} đã trả lời bình luận của bạn`;
    await createNotification({
      userId: parentUserId,
      type: 'comment_reply',
      category: 'comment_reply',
      title: 'Có phản hồi bình luận mới',
      message: text,
      body: text,
      actionUrl: `/watch/${titleSlug}?episodeId=${encodeURIComponent(episodeId)}`,
    });
  } catch {
    // Non-fatal: comment creation must succeed even if notification fails
  }
}

export async function createEpisodeComment({
  slug,
  titleId = null,
  episodeId,
  episodeNumber = null,
  episodeTitle = null,
  parentId = null,
  isSpoiler = false,
  userId = null,
  deviceFingerprint = null,
  authorName,
  rating = null,
  comment,
  accessToken = null,
}) {
  const cleanSlug = validateSlug(slug);
  const cleanEpisodeId = validateEpisodeId(episodeId);
  validateAuthorIdentity({ userId, deviceFingerprint });

  const cleanAuthor = validateAndSanitizeUserText(authorName, {
    fieldName: 'authorName',
    minLength: 1,
    maxLength: 60,
  });
  const cleanComment = validateAndSanitizeUserText(comment, {
    fieldName: 'comment',
    minLength: 1,
    maxLength: 1000,
  });

  let parsedRating = null;
  if (rating !== null && rating !== undefined && rating !== '') {
    const numericRating = Number(rating);
    if (!Number.isInteger(numericRating) || numericRating < 1 || numericRating > 5) {
      throw new HttpError(400, 'rating must be an integer between 1 and 5', 'BadRequest');
    }
    parsedRating = numericRating;
  }

  const cleanParentId = typeof parentId === 'string' && parentId.trim() ? parentId.trim() : null;
  const cleanSpoiler = Boolean(isSpoiler);
  const parsedEpisodeNumber =
    episodeNumber !== null && episodeNumber !== undefined && Number.isInteger(Number(episodeNumber))
      ? Number(episodeNumber)
      : null;
  const cleanEpisodeTitle =
    typeof episodeTitle === 'string' && episodeTitle.trim()
      ? episodeTitle.trim().slice(0, 120)
      : null;

  const now = new Date().toISOString();
  const cleanFp = userId ? null : deviceFingerprint;

  if (isSupabaseRestEnabled() && accessToken && userId) {
    let parentUserId = null;
    if (cleanParentId) {
      const parentRows = await supabaseRestRequest('episode_comments', {
        method: 'GET',
        query: {
          id: `eq.${cleanParentId}`,
          title_slug: `eq.${cleanSlug}`,
          episode_id: `eq.${cleanEpisodeId}`,
          select: 'id,user_id',
          limit: '1',
        },
        accessToken,
      });
      if (!Array.isArray(parentRows) || parentRows.length === 0) {
        throw new HttpError(404, 'Parent comment not found');
      }
      parentUserId = parentRows[0]?.user_id ?? null;
    }
    const resolvedTitleId =
      typeof titleId === 'string' && /^[0-9a-f-]{36}$/i.test(titleId.trim()) ? titleId.trim() : null;
    const insertedRows = await supabaseRestRequest('episode_comments', {
      method: 'POST',
      body: {
        title_slug: cleanSlug,
        title_id: resolvedTitleId,
        episode_id: cleanEpisodeId,
        episode_number: parsedEpisodeNumber,
        episode_title: cleanEpisodeTitle,
        parent_id: cleanParentId,
        is_spoiler: cleanSpoiler,
        like_count: 0,
        user_id: userId,
        device_fingerprint: null,
        author_name: cleanAuthor,
        rating: parsedRating,
        comment: cleanComment,
      },
      accessToken,
      prefer: 'return=representation',
    });
    const saved = mapEpisodeCommentRow(Array.isArray(insertedRows) ? insertedRows[0] : insertedRows);
    if (cleanParentId && parentUserId) {
      await notifyParentCommentAuthor({
        parentUserId,
        replierUserId: userId,
        authorName: cleanAuthor,
        titleSlug: cleanSlug,
        episodeId: cleanEpisodeId,
      });
    }
    const episodeRows = await fetchEpisodeCommentsRows(cleanSlug, cleanEpisodeId);
    return {
      comment: {
        ...formatEpisodeComment(saved, { userId, deviceFingerprint }),
        replyCount: 0,
        replies: [],
      },
      summary: computeEpisodeCommentsSummary(episodeRows),
    };
  }

  if (env.hasDatabaseUrl) {
    let parentUserId = null;
    if (cleanParentId) {
      const parentCheck = await query(
        `SELECT id, user_id FROM movie.episode_comments WHERE id = $1 AND title_slug = $2 AND episode_id = $3`,
        [cleanParentId, cleanSlug, cleanEpisodeId]
      );
      if (parentCheck.rowCount === 0) {
        throw new HttpError(404, 'Parent comment not found');
      }
      parentUserId = parentCheck.rows[0]?.user_id ?? null;
    }

    const resolvedTitleId = typeof titleId === 'string' && /^[0-9a-f-]{36}$/i.test(titleId.trim())
      ? titleId.trim()
      : null;
    const insertRes = await query(
      `INSERT INTO movie.episode_comments (
         title_slug, title_id, episode_id, episode_number, episode_title, parent_id,
         is_spoiler, like_count, user_id, device_fingerprint, author_name, rating, comment, created_at, updated_at
       ) VALUES ($1, $2, $3, $4, $5, $6, $7, 0, $8, $9, $10, $11, $12, $13, $13)
       RETURNING id, title_slug, episode_id, episode_number, episode_title, parent_id,
                 is_spoiler, like_count, user_id, device_fingerprint,
                 author_name, rating, comment, created_at, updated_at`,
      [
        cleanSlug,
        resolvedTitleId,
        cleanEpisodeId,
        parsedEpisodeNumber,
        cleanEpisodeTitle,
        cleanParentId,
        cleanSpoiler,
        userId ?? null,
        cleanFp,
        cleanAuthor,
        parsedRating,
        cleanComment,
        now,
      ]
    );
    const row = insertRes.rows[0];
    const saved = {
      id: row.id,
      titleSlug: row.title_slug,
      episodeId: row.episode_id,
      episodeNumber: row.episode_number == null ? null : Number(row.episode_number),
      episodeTitle: row.episode_title ?? null,
      parentId: row.parent_id ?? null,
      isSpoiler: Boolean(row.is_spoiler),
      likeCount: Number(row.like_count ?? 0),
      userId: row.user_id ?? null,
      deviceFingerprint: row.device_fingerprint ?? null,
      authorName: row.author_name,
      rating: row.rating == null ? null : Number(row.rating),
      comment: row.comment || '',
      createdAt: row.created_at instanceof Date ? row.created_at.toISOString() : row.created_at,
      updatedAt: row.updated_at instanceof Date ? row.updated_at.toISOString() : row.updated_at,
    };
    if (cleanParentId && parentUserId) {
      await notifyParentCommentAuthor({
        parentUserId,
        replierUserId: userId,
        authorName: cleanAuthor,
        titleSlug: cleanSlug,
        episodeId: cleanEpisodeId,
      });
    }
    const episodeRows = await fetchEpisodeCommentsRows(cleanSlug, cleanEpisodeId);
    return {
      comment: {
        ...formatEpisodeComment(saved, { userId, deviceFingerprint }),
        replyCount: 0,
        replies: [],
      },
      summary: computeEpisodeCommentsSummary(episodeRows),
    };
  }

  let jsonParentUserId = null;
  const result = await enqueueEpisodeCommentsMutation(async () => {
    const store = await readJsonEpisodeCommentsStore();
    if (cleanParentId) {
      const parentEntry = store.comments.find(
        (entry) =>
          entry.id === cleanParentId &&
          entry.titleSlug === cleanSlug &&
          entry.episodeId === cleanEpisodeId
      );
      if (!parentEntry) {
        throw new HttpError(404, 'Parent comment not found');
      }
      jsonParentUserId = parentEntry.userId ?? null;
    }

    const saved = {
      id: crypto.randomUUID(),
      titleSlug: cleanSlug,
      episodeId: cleanEpisodeId,
      episodeNumber: parsedEpisodeNumber,
      episodeTitle: cleanEpisodeTitle,
      parentId: cleanParentId,
      isSpoiler: cleanSpoiler,
      likeCount: 0,
      likedActorKeys: [],
      userId: userId ?? null,
      deviceFingerprint: cleanFp,
      authorName: cleanAuthor,
      rating: parsedRating,
      comment: cleanComment,
      createdAt: now,
      updatedAt: now,
    };
    store.comments.push(saved);
    await writeJsonEpisodeCommentsStore(store);

    const episodeRows = store.comments.filter(
      (entry) => entry.titleSlug === cleanSlug && entry.episodeId === cleanEpisodeId
    );
    return {
      comment: {
        ...formatEpisodeComment(saved, { userId, deviceFingerprint }),
        replyCount: 0,
        replies: [],
      },
      summary: computeEpisodeCommentsSummary(episodeRows),
    };
  });
  if (cleanParentId && jsonParentUserId) {
    await notifyParentCommentAuthor({
      parentUserId: jsonParentUserId,
      replierUserId: userId,
      authorName: cleanAuthor,
      titleSlug: cleanSlug,
      episodeId: cleanEpisodeId,
    });
  }
  return result;
}

export async function toggleEpisodeCommentLike({
  slug,
  commentId,
  userId = null,
  deviceFingerprint = null,
  accessToken = null,
}) {
  const cleanSlug = validateSlug(slug);
  const cleanCommentId = typeof commentId === 'string' ? commentId.trim() : '';
  if (!cleanCommentId) {
    throw new HttpError(400, 'Invalid commentId', 'BadRequest');
  }
  validateAuthorIdentity({ userId, deviceFingerprint });
  const actorKey = resolveActorKey({ userId, deviceFingerprint });

  if (isSupabaseRestEnabled() && accessToken && userId) {
    const existingComment = await supabaseRestRequest('episode_comments', {
      method: 'GET',
      query: {
        id: `eq.${cleanCommentId}`,
        title_slug: `eq.${cleanSlug}`,
        select: 'id',
        limit: '1',
      },
      accessToken,
    });
    if (!Array.isArray(existingComment) || existingComment.length === 0) {
      throw new HttpError(404, 'Comment not found', 'NotFound');
    }

    const existingLike = await supabaseRestRequest('episode_comment_likes', {
      method: 'GET',
      query: {
        comment_id: `eq.${cleanCommentId}`,
        actor_key: `eq.${actorKey}`,
        select: 'comment_id',
        limit: '1',
      },
      accessToken,
    });

    let liked = false;
    if (Array.isArray(existingLike) && existingLike.length > 0) {
      await supabaseRestRequest('episode_comment_likes', {
        method: 'DELETE',
        query: {
          comment_id: `eq.${cleanCommentId}`,
          actor_key: `eq.${actorKey}`,
        },
        accessToken,
      });
    } else {
      await supabaseRestRequest('episode_comment_likes', {
        method: 'POST',
        body: { comment_id: cleanCommentId, actor_key: actorKey },
        accessToken,
      });
      liked = true;
    }

    const allLikes = await supabaseRestRequest('episode_comment_likes', {
      method: 'GET',
      query: {
        comment_id: `eq.${cleanCommentId}`,
        select: 'comment_id',
      },
      accessToken,
    });
    return {
      commentId: cleanCommentId,
      liked,
      likeCount: Array.isArray(allLikes) ? allLikes.length : liked ? 1 : 0,
    };
  }

  if (env.hasDatabaseUrl) {
    const existing = await query(
      `SELECT id FROM movie.episode_comments WHERE id = $1 AND title_slug = $2`,
      [cleanCommentId, cleanSlug]
    );
    if (existing.rowCount === 0) {
      throw new HttpError(404, 'Comment not found', 'NotFound');
    }

    const delRes = await query(
      `DELETE FROM movie.episode_comment_likes WHERE comment_id = $1 AND actor_key = $2 RETURNING comment_id`,
      [cleanCommentId, actorKey]
    );
    let liked = false;
    if (delRes.rowCount === 0) {
      await query(
        `INSERT INTO movie.episode_comment_likes (comment_id, actor_key) VALUES ($1, $2) ON CONFLICT DO NOTHING`,
        [cleanCommentId, actorKey]
      );
      liked = true;
    }

    const countRes = await query(
      `UPDATE movie.episode_comments
       SET like_count = (SELECT count(*)::int FROM movie.episode_comment_likes WHERE comment_id = $1)
       WHERE id = $1
       RETURNING like_count`,
      [cleanCommentId]
    );

    return {
      commentId: cleanCommentId,
      liked,
      likeCount: Number(countRes.rows[0]?.like_count ?? 0),
    };
  }

  return enqueueEpisodeCommentsMutation(async () => {
    const store = await readJsonEpisodeCommentsStore();
    const target = store.comments.find(
      (entry) => entry.id === cleanCommentId && entry.titleSlug === cleanSlug
    );
    if (!target) {
      throw new HttpError(404, 'Comment not found', 'NotFound');
    }
    if (!Array.isArray(target.likedActorKeys)) {
      target.likedActorKeys = [];
    }
    const existingIdx = target.likedActorKeys.indexOf(actorKey);
    let liked = false;
    if (existingIdx >= 0) {
      target.likedActorKeys.splice(existingIdx, 1);
    } else {
      target.likedActorKeys.push(actorKey);
      liked = true;
    }
    target.likeCount = target.likedActorKeys.length;
    await writeJsonEpisodeCommentsStore(store);

    return {
      commentId: cleanCommentId,
      liked,
      likeCount: target.likeCount,
    };
  });
}

export async function deleteEpisodeComment({
  slug,
  commentId,
  userId = null,
  deviceFingerprint = null,
  isAdmin = false,
  accessToken = null,
}) {
  const cleanSlug = validateSlug(slug);
  const cleanCommentId = typeof commentId === 'string' ? commentId.trim() : '';
  if (!cleanCommentId) {
    throw new HttpError(400, 'Invalid commentId', 'BadRequest');
  }
  if (!isAdmin) {
    validateAuthorIdentity({ userId, deviceFingerprint });
  }

  if (isSupabaseRestEnabled() && accessToken && userId) {
    const deletedRows = await supabaseRestRequest('episode_comments', {
      method: 'DELETE',
      query: {
        id: `eq.${cleanCommentId}`,
        title_slug: `eq.${cleanSlug}`,
        user_id: `eq.${userId}`,
      },
      accessToken,
      prefer: 'return=representation',
    });
    if (!Array.isArray(deletedRows) || deletedRows.length === 0) {
      throw new HttpError(404, 'Comment not found', 'NotFound');
    }
    return { deleted: true };
  }

  if (env.hasDatabaseUrl) {
    const existing = await query(
      `SELECT id, user_id, device_fingerprint
       FROM movie.episode_comments
       WHERE id = $1 AND title_slug = $2`,
      [cleanCommentId, cleanSlug]
    );
    const row = existing.rows[0];
    if (!row) {
      throw new HttpError(404, 'Comment not found', 'NotFound');
    }
    const owns =
      isAdmin ||
      (userId && row.user_id === userId) ||
      (!userId && deviceFingerprint && row.device_fingerprint === deviceFingerprint);
    if (!owns) {
      throw new HttpError(403, 'You can only delete your own comment', 'Forbidden');
    }
    await query(`DELETE FROM movie.episode_comments WHERE id = $1`, [cleanCommentId]);
    return { deleted: true };
  }

  return enqueueEpisodeCommentsMutation(async () => {
    const store = await readJsonEpisodeCommentsStore();
    const idx = store.comments.findIndex(
      (entry) => entry.id === cleanCommentId && entry.titleSlug === cleanSlug
    );
    if (idx === -1) {
      throw new HttpError(404, 'Comment not found', 'NotFound');
    }
    const entry = store.comments[idx];
    const owns =
      isAdmin ||
      (userId && entry.userId === userId) ||
      (!userId && deviceFingerprint && entry.deviceFingerprint === deviceFingerprint);
    if (!owns) {
      throw new HttpError(403, 'You can only delete your own comment', 'Forbidden');
    }
    store.comments.splice(idx, 1);
    await writeJsonEpisodeCommentsStore(store);
    return { deleted: true };
  });
}

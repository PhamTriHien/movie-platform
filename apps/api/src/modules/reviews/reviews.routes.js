import { Router } from 'express';
import { HttpError } from '../../common/errors.js';
import { optionalAuth, requireAuth } from '../auth/supabase-auth.middleware.js';
import {
  createEpisodeComment,
  deleteEpisodeComment,
  deleteTitleReview,
  getDatasetsStatus,
  getEpisodeComments,
  getTitleReviews,
  listRecentReviewsAdmin,
  toggleEpisodeCommentLike,
  upsertTitleReview,
} from './reviews.service.js';

export const reviewsRouter = Router();

function extractDeviceFingerprint(req) {
  const headerFp = req.get('x-device-fingerprint');
  if (typeof headerFp === 'string' && headerFp.trim()) {
    return headerFp.trim();
  }
  if (typeof req.query.deviceFingerprint === 'string' && req.query.deviceFingerprint.trim()) {
    return req.query.deviceFingerprint.trim();
  }
  if (typeof req.body?.deviceFingerprint === 'string' && req.body.deviceFingerprint.trim()) {
    return req.body.deviceFingerprint.trim();
  }
  return null;
}

reviewsRouter.get('/datasets/status', async (_req, res) => {
  const stats = await getDatasetsStatus();
  res.json(stats);
});

reviewsRouter.get('/admin/recent', requireAuth, async (req, res) => {
  if (req.user?.role !== 'admin') {
    throw new HttpError(403, 'Admin role required', 'Forbidden');
  }
  const page = req.query.page !== undefined ? Number.parseInt(String(req.query.page), 10) : 1;
  const limit = req.query.limit !== undefined ? Number.parseInt(String(req.query.limit), 10) : 30;
  const payload = await listRecentReviewsAdmin({ page, limit });
  res.json(payload);
});

reviewsRouter.get('/titles/:slug/comments', optionalAuth, async (req, res) => {
  const page = req.query.page !== undefined ? Number.parseInt(String(req.query.page), 10) : 1;
  const limit = req.query.limit !== undefined ? Number.parseInt(String(req.query.limit), 10) : 20;
  const episodeId = typeof req.query.episodeId === 'string' ? req.query.episodeId : null;

  const payload = await getEpisodeComments({
    slug: req.params.slug,
    episodeId,
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    page,
    limit,
  });
  res.json(payload);
});

reviewsRouter.post('/titles/:slug/comments', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const payload = await createEpisodeComment({
    slug: req.params.slug,
    titleId: body.titleId ?? null,
    episodeId: body.episodeId,
    episodeNumber: body.episodeNumber ?? null,
    episodeTitle: body.episodeTitle ?? null,
    parentId: body.parentId ?? null,
    isSpoiler: body.isSpoiler === true,
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    authorName: body.authorName,
    rating: body.rating ?? null,
    comment: body.comment,
    accessToken: req.accessToken ?? null,
  });
  res.status(201).json(payload);
});

reviewsRouter.post('/titles/:slug/comments/:commentId/like', optionalAuth, async (req, res) => {
  const payload = await toggleEpisodeCommentLike({
    slug: req.params.slug,
    commentId: req.params.commentId,
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    accessToken: req.accessToken ?? null,
  });
  res.json(payload);
});

reviewsRouter.delete('/titles/:slug/comments/:commentId', optionalAuth, async (req, res) => {
  const payload = await deleteEpisodeComment({
    slug: req.params.slug,
    commentId: req.params.commentId,
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    isAdmin: req.user?.role === 'admin',
    accessToken: req.accessToken ?? null,
  });
  res.json(payload);
});

reviewsRouter.get('/titles/:slug', optionalAuth, async (req, res) => {
  const page = req.query.page !== undefined ? Number.parseInt(String(req.query.page), 10) : 1;
  const limit = req.query.limit !== undefined ? Number.parseInt(String(req.query.limit), 10) : 20;

  const payload = await getTitleReviews({
    slug: req.params.slug,
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    page,
    limit,
  });
  res.json(payload);
});

reviewsRouter.post('/titles/:slug', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const payload = await upsertTitleReview({
    slug: req.params.slug,
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    authorName: body.authorName,
    rating: body.rating,
    comment: body.comment,
    accessToken: req.accessToken ?? null,
  });
  res.json(payload);
});

reviewsRouter.delete('/titles/:slug/:reviewId', optionalAuth, async (req, res) => {
  const payload = await deleteTitleReview({
    slug: req.params.slug,
    reviewId: req.params.reviewId,
    userId: req.user?.id ?? null,
    deviceFingerprint: extractDeviceFingerprint(req),
    isAdmin: req.user?.role === 'admin',
    accessToken: req.accessToken ?? null,
  });
  res.json(payload);
});

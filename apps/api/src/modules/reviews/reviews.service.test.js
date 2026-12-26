import assert from 'node:assert/strict';
import dns from 'node:dns/promises';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import zlib from 'node:zlib';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import {
  loadImdbDatasetFromFile,
  resetRatingsDatasetsForTests,
} from '../../integrations/ratings/ratings-dataset.service.js';
import { clearArchiveCache } from '../../integrations/video-provider/internet-archive.live.js';
import { clearAggregatorCache } from '../../integrations/video-provider/multi-source.aggregator.js';
import { listNotifications } from '../notifications/notifications.service.js';
import {
  createEpisodeComment,
  deleteEpisodeComment,
  deleteTitleReview,
  getEpisodeComments,
  getTitleReviews,
  listRecentReviewsAdmin,
  upsertTitleReview,
} from './reviews.service.js';

test('reviews.service persists JSON reviews, enforces ownership, and aggregates external + community ratings', async () => {
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const originalArchiveBase = env.archiveBaseUrl;

  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'reviews-test-'));
  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.archiveBaseUrl = 'https://archive.test';
  resetRatingsDatasetsForTests();
  clearArchiveCache();
  clearAggregatorCache();

  try {
    await assert.rejects(
      () =>
        upsertTitleReview({
          slug: 'demo-movie',
          deviceFingerprint: 'dev123',
          authorName: 'Minh',
          rating: 6,
          comment: 'Too high',
        }),
      (err) => err instanceof HttpError && err.statusCode === 400
    );

    const created = await upsertTitleReview({
      slug: 'demo-movie',
      deviceFingerprint: 'device-alpha',
      authorName: 'Minh',
      rating: 5,
      comment: 'Phim rất hay',
    });
    assert.equal(created.review.rating, 5);
    assert.equal(created.review.origin, 'app');
    assert.equal(created.review.isMine, true);
    assert.equal(created.userSummary.averageRating, 5);
    assert.equal(created.userSummary.totalReviews, 1);

    const updated = await upsertTitleReview({
      slug: 'demo-movie',
      deviceFingerprint: 'device-alpha',
      authorName: 'Minh Nguyen',
      rating: 4,
      comment: 'Cập nhật đánh giá',
    });
    assert.equal(updated.review.id, created.review.id);
    assert.equal(updated.userSummary.averageRating, 4);
    assert.equal(updated.userSummary.totalReviews, 1);

    await upsertTitleReview({
      slug: 'demo-movie',
      deviceFingerprint: 'device-beta',
      authorName: 'Lan',
      rating: 2,
      comment: 'Bình thường',
    });

    const listAlpha = await getTitleReviews({
      slug: 'demo-movie',
      deviceFingerprint: 'device-alpha',
    });
    assert.equal(listAlpha.userSummary.totalReviews, 2);
    assert.equal(listAlpha.userSummary.averageRating, 3);
    assert.equal(listAlpha.myReview.id, created.review.id);
    assert.equal(listAlpha.reviews.length, 2);

    await assert.rejects(
      () =>
        deleteTitleReview({
          slug: 'demo-movie',
          reviewId: created.review.id,
          deviceFingerprint: 'device-beta',
        }),
      (err) => err instanceof HttpError && err.statusCode === 403
    );

    const deleted = await deleteTitleReview({
      slug: 'demo-movie',
      reviewId: created.review.id,
      deviceFingerprint: 'device-alpha',
    });
    assert.deepEqual(deleted, { deleted: true });

    const adminFeed = await listRecentReviewsAdmin({ page: 1, limit: 30 });
    assert.equal(adminFeed.total, 1);
    assert.equal(adminFeed.reviews[0].authorName, 'Lan');
    assert.ok(adminFeed.datasets && typeof adminFeed.datasets === 'object');

    const adminDeleted = await deleteTitleReview({
      slug: 'demo-movie',
      reviewId: adminFeed.reviews[0].id,
      userId: 'admin-user-id',
      isAdmin: true,
    });
    assert.deepEqual(adminDeleted, { deleted: true });

    const datasetsDir = path.join(tempDir, 'datasets');
    await fs.mkdir(datasetsDir, { recursive: true });
    const imdbPath = path.join(datasetsDir, 'imdb.title.ratings.tsv.gz');
    await fs.writeFile(
      imdbPath,
      zlib.gzipSync(Buffer.from('tconst\taverageRating\tnumVotes\ntt0111161\t9.3\t2900000\n', 'utf8'))
    );
    await loadImdbDatasetFromFile(imdbPath);

    dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
    globalThis.fetch = async (url) => {
      const pathname = new URL(url).pathname;
      if (pathname === '/metadata/Classic_Test') {
        return new Response(
          JSON.stringify({
            metadata: { title: 'Classic Test', year: 1960 },
            files: [{ name: 'classic.mp4', height: '720', size: '1000', length: '3600' }],
            reviews: [
              {
                reviewer: 'archive_fan',
                stars: '4',
                reviewtitle: 'Solid classic',
                reviewbody: 'Great restoration.',
                reviewdate: '2025-02-01 10:00:00',
              },
            ],
          }),
          { status: 200, headers: { 'content-type': 'application/json' } }
        );
      }
      return new Response('{}', { status: 404 });
    };

    const archiveReviewsPayload = await getTitleReviews({
      slug: 'ia:Classic_Test',
      deviceFingerprint: 'device-alpha',
    });
    assert.equal(archiveReviewsPayload.reviews.length, 1);
    assert.equal(archiveReviewsPayload.reviews[0].origin, 'community');
    assert.equal(archiveReviewsPayload.reviews[0].authorName, 'archive_fan');
    assert.ok(archiveReviewsPayload.externalRatings.some((r) => r.source === 'archive'));
  } finally {
    resetRatingsDatasetsForTests();
    clearArchiveCache();
    clearAggregatorCache();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.archiveBaseUrl = originalArchiveBase;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.dataDir = originalDataDir;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('reviews.service supports multi-comment per episode, optional rating, all-episode filter, and ownership delete', async () => {
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'episode-comments-test-'));

  try {
    env.dataDir = tempDir;
    env.hasDatabaseUrl = false;
    env.supabaseRestEnabled = false;

    const first = await createEpisodeComment({
      slug: 'bo-phim-thu-nghiem',
      episodeId: 'ep-1',
      episodeNumber: 1,
      episodeTitle: 'Tập 1',
      deviceFingerprint: 'device-a',
      authorName: 'Minh Anh',
      rating: 5,
      comment: 'Mở đầu rất cuốn!',
    });
    assert.equal(first.comment.rating, 5);
    assert.equal(first.comment.isMine, true);
    assert.equal(first.summary.count, 1);
    assert.equal(first.summary.averageRating, 5);

    const second = await createEpisodeComment({
      slug: 'bo-phim-thu-nghiem',
      episodeId: 'ep-1',
      episodeNumber: 1,
      episodeTitle: 'Tập 1',
      deviceFingerprint: 'device-a',
      authorName: 'Minh Anh',
      rating: null,
      comment: 'Nhạc nền đoạn cuối quá hay.',
    });
    assert.equal(second.comment.rating, null);
    assert.equal(second.summary.count, 2);
    assert.equal(second.summary.ratedCount, 1);
    assert.equal(second.summary.averageRating, 5);

    await createEpisodeComment({
      slug: 'bo-phim-thu-nghiem',
      episodeId: 'ep-2',
      episodeNumber: 2,
      episodeTitle: 'Tập 2',
      deviceFingerprint: 'device-b',
      authorName: 'Hoàng Nam',
      rating: 4,
      comment: 'Tập 2 kịch tính hơn hẳn.',
    });

    const ep1Only = await getEpisodeComments({
      slug: 'bo-phim-thu-nghiem',
      episodeId: 'ep-1',
      deviceFingerprint: 'device-a',
      page: 1,
      limit: 10,
    });
    assert.equal(ep1Only.total, 2);
    assert.equal(ep1Only.comments.every((item) => item.episodeId === 'ep-1'), true);

    const allEpisodes = await getEpisodeComments({
      slug: 'bo-phim-thu-nghiem',
      episodeId: null,
      deviceFingerprint: 'device-a',
      page: 1,
      limit: 2,
    });
    assert.equal(allEpisodes.total, 3);
    assert.equal(allEpisodes.comments.length, 2);
    assert.equal(allEpisodes.summary.ratedCount, 2);
    assert.equal(allEpisodes.summary.averageRating, 4.5);

    await assert.rejects(
      () =>
        deleteEpisodeComment({
          slug: 'bo-phim-thu-nghiem',
          commentId: first.comment.id,
          deviceFingerprint: 'device-b',
        }),
      (err) => err instanceof HttpError && err.statusCode === 403
    );

    const deleted = await deleteEpisodeComment({
      slug: 'bo-phim-thu-nghiem',
      commentId: first.comment.id,
      deviceFingerprint: 'device-a',
    });
    assert.equal(deleted.deleted, true);

    const afterDelete = await getEpisodeComments({
      slug: 'bo-phim-thu-nghiem',
      episodeId: 'ep-1',
      deviceFingerprint: 'device-a',
    });
    assert.equal(afterDelete.total, 1);
    assert.equal(afterDelete.comments[0].id, second.comment.id);
  } finally {
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.dataDir = originalDataDir;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('createEpisodeComment notifies parent author with comment_reply notification on cross-user reply but skips self-reply', async () => {
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'episode-comment-reply-notif-'));

  try {
    env.dataDir = tempDir;
    env.hasDatabaseUrl = false;
    env.supabaseRestEnabled = false;

    const parent = await createEpisodeComment({
      slug: 'phim-hanh-dong',
      episodeId: 'ep/12?raw',
      episodeNumber: 12,
      userId: 'user-parent-1',
      authorName: 'An',
      comment: 'Cảnh chiến đấu đỉnh quá!',
    });

    await createEpisodeComment({
      slug: 'phim-hanh-dong',
      episodeId: 'ep/12?raw',
      parentId: parent.comment.id,
      userId: 'user-parent-1',
      authorName: 'An',
      comment: 'Tự bổ sung thêm ý kiến',
    });

    const afterSelfReply = await listNotifications({ userId: 'user-parent-1' });
    assert.equal(afterSelfReply.items.length, 0);

    await createEpisodeComment({
      slug: 'phim-hanh-dong',
      episodeId: 'ep/12?raw',
      parentId: parent.comment.id,
      userId: 'user-replier-2',
      authorName: 'Bảo Ngọc',
      comment: 'Đồng ý hoàn toàn!',
    });

    const parentNotifs = await listNotifications({ userId: 'user-parent-1' });
    assert.equal(parentNotifs.items.length, 1);
    assert.equal(parentNotifs.items[0].category, 'comment_reply');
    assert.equal(parentNotifs.items[0].title, 'Có phản hồi bình luận mới');
    assert.equal(parentNotifs.items[0].body, 'Bảo Ngọc đã trả lời bình luận của bạn');
    assert.equal(
      parentNotifs.items[0].actionUrl,
      `/watch/phim-hanh-dong?episodeId=${encodeURIComponent('ep/12?raw')}`
    );

    const replierNotifs = await listNotifications({ userId: 'user-replier-2' });
    assert.equal(replierNotifs.items.length, 0);
  } finally {
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.dataDir = originalDataDir;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

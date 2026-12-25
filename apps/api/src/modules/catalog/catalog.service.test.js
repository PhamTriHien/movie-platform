import assert from 'node:assert/strict';
import dns from 'node:dns/promises';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { env } from '../../config/env.js';
import {
  clearAggregatorCache,
  indexTitleDetail,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import { clearPhimApiCache } from '../../integrations/video-provider/phimapi.live.js';
import { addToWatchlist, upsertWatchProgress } from '../activity/activity.service.js';
import { getCatalogRecommendations } from './catalog.service.js';

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  });
}

test('getCatalogRecommendations derives genres, countries, and completed exclusions from live watch history, watchlist, and 5-star reviews', async () => {
  const original = {
    dataDir: env.dataDir,
    hasDatabaseUrl: env.hasDatabaseUrl,
    supabaseRestEnabled: env.supabaseRestEnabled,
    phimApiBaseUrl: env.phimApiBaseUrl,
    nguoncBaseUrl: env.nguoncBaseUrl,
    vsmovBaseUrl: env.vsmovBaseUrl,
    archiveBaseUrl: env.archiveBaseUrl,
    fetch: globalThis.fetch,
    lookup: dns.lookup,
  };

  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'catalog-recs-test-'));
  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = '';
  env.vsmovBaseUrl = '';
  env.archiveBaseUrl = '';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
  clearPhimApiCache();
  clearAggregatorCache();

  const userId = '11111111-2222-4333-8444-555555555555';

  indexTitleDetail({
    id: 'watched-done-id',
    slug: 'watched-scifi-completed',
    title: 'Hành Tinh Đã Xem',
    type: 'movie',
    countryCode: 'han-quoc',
    countryName: 'Hàn Quốc',
    genres: [{ slug: 'vien-tuong', name: 'Viễn Tưởng' }],
    rating: 8.8,
  });
  indexTitleDetail({
    id: 'reviewed-hit-id',
    slug: 'reviewed-horror-hit',
    title: 'Ám Ảnh Đêm Khuya',
    type: 'movie',
    countryCode: 'han-quoc',
    countryName: 'Hàn Quốc',
    genres: [{ slug: 'kinh-di', name: 'Kinh Dị' }],
    rating: 8.4,
  });
  indexTitleDetail({
    id: 'candidate-1-id',
    slug: 'fresh-scifi-kr-pick',
    title: 'Du Hành Vũ Trụ Mới',
    type: 'movie',
    countryCode: 'han-quoc',
    countryName: 'Hàn Quốc',
    genres: [
      { slug: 'vien-tuong', name: 'Viễn Tưởng' },
      { slug: 'kinh-di', name: 'Kinh Dị' },
    ],
    rating: 9.1,
    source: 'phimapi',
    sourceLabel: 'KKPhim',
  });
  indexTitleDetail({
    id: 'candidate-2-id',
    slug: 'other-romance-pick',
    title: 'Mùa Thu Dịu Dàng',
    type: 'movie',
    countryCode: 'my',
    countryName: 'Mỹ',
    genres: [{ slug: 'tinh-cam', name: 'Tình Cảm' }],
    rating: 7.0,
  });

  await upsertWatchProgress({
    userId,
    episodeId: 'ep-done-1',
    titleId: 'watched-done-id',
    titleSlug: 'watched-scifi-completed',
    titleName: 'Hành Tinh Đã Xem',
    positionSeconds: 5900,
    durationSeconds: 6000,
    completed: true,
  });

  await addToWatchlist({
    userId,
    titleId: 'watchlist-scifi-id',
    titleSlug: 'watchlist-scifi-item',
    title: {
      id: 'watchlist-scifi-id',
      slug: 'watchlist-scifi-item',
      title: 'Hành Trình Tương Lai',
      type: 'movie',
      countryCode: 'han-quoc',
      genres: [{ slug: 'vien-tuong', name: 'Viễn Tưởng' }],
    },
  });

  await fs.writeFile(
    path.join(tempDir, 'user-reviews.json'),
    JSON.stringify({
      reviews: [
        {
          id: 'rev-1',
          titleSlug: 'reviewed-horror-hit',
          userId,
          rating: 5,
          comment: 'Rất cuốn',
          updatedAt: new Date().toISOString(),
        },
      ],
    }),
    'utf8'
  );

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.pathname === '/v1/api/the-loai/vien-tuong') {
      return jsonResponse({
        data: {
          items: [
            {
              slug: 'watched-scifi-completed',
              name: 'Hành Tinh Đã Xem',
              type: 'single',
              tmdb: { vote_average: 9.5, vote_count: 500 },
              category: [{ slug: 'vien-tuong', name: 'Viễn Tưởng' }],
              country: [{ slug: 'han-quoc', name: 'Hàn Quốc' }],
            },
            {
              slug: 'upstream-scifi-kr',
              name: 'Chiến Binh Không Gian',
              type: 'single',
              tmdb: { vote_average: 8.9, vote_count: 400 },
              category: [{ slug: 'vien-tuong', name: 'Viễn Tưởng' }],
              country: [{ slug: 'han-quoc', name: 'Hàn Quốc' }],
            },
          ],
          params: { pagination: { totalItems: 2 } },
        },
      });
    }
    if (parsed.pathname === '/v1/api/the-loai/kinh-di') {
      return jsonResponse({
        data: {
          items: [
            {
              slug: 'upstream-horror-kr',
              name: 'Ngôi Nhà Bóng Đêm',
              type: 'single',
              tmdb: { vote_average: 8.3, vote_count: 150 },
              category: [{ slug: 'kinh-di', name: 'Kinh Dị' }],
              country: [{ slug: 'han-quoc', name: 'Hàn Quốc' }],
            },
          ],
          params: { pagination: { totalItems: 1 } },
        },
      });
    }
    return jsonResponse({ data: { items: [], params: { pagination: { totalItems: 0 } } } });
  };

  try {
    const recs = await getCatalogRecommendations({
      userId,
      preferredGenres: [],
      preferredCountries: [],
      excludeSlugs: ['other-romance-pick'],
      limit: 6,
    });

    assert.ok(recs.reasonGenres.includes('vien-tuong'));
    assert.ok(recs.reasonGenres.includes('kinh-di'));
    assert.ok(!recs.items.some((item) => item.slug === 'watched-scifi-completed'));
    assert.ok(!recs.items.some((item) => item.slug === 'other-romance-pick'));
    assert.equal(recs.items[0].slug, 'fresh-scifi-kr-pick');
    for (const item of recs.items) {
      assert.equal('source' in item, false);
      assert.equal('sourceLabel' in item, false);
    }
  } finally {
    globalThis.fetch = original.fetch;
    dns.lookup = original.lookup;
    env.dataDir = original.dataDir;
    env.hasDatabaseUrl = original.hasDatabaseUrl;
    env.supabaseRestEnabled = original.supabaseRestEnabled;
    env.phimApiBaseUrl = original.phimApiBaseUrl;
    env.nguoncBaseUrl = original.nguoncBaseUrl;
    env.vsmovBaseUrl = original.vsmovBaseUrl;
    env.archiveBaseUrl = original.archiveBaseUrl;
    clearPhimApiCache();
    clearAggregatorCache();
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

import assert from 'node:assert/strict';
import test from 'node:test';
import { createApp } from '../../app.js';
import { env } from '../../config/env.js';
import {
  clearAggregatorCache,
  indexTitleDetail,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import { getSearchSuggestions, searchTitles } from './search.service.js';

function seedCatalogTitles() {
  const entries = [
    {
      id: 'title-1',
      slug: 'nguoi-nhen-khong-con-nha',
      title: 'Người Nhện: Không Còn Nhà',
      originalTitle: 'Spider-Man: No Way Home',
      type: 'movie',
      rating: 8.6,
      genres: [{ slug: 'hanh-dong', name: 'Hành Động' }],
    },
    {
      id: 'title-2',
      slug: 'avengers-endgame',
      title: 'Biệt Đội Siêu Anh Hùng: Hồi Kết',
      originalTitle: 'Avengers: Endgame',
      type: 'movie',
      rating: 8.9,
      genres: [{ slug: 'hanh-dong', name: 'Hành Động' }],
    },
    {
      id: 'title-3',
      slug: 'khanh-du-nien',
      title: 'Khánh Dư Niên',
      originalTitle: '庆余年',
      type: 'series',
      rating: 8.4,
      genres: [{ slug: 'co-trang', name: 'Cổ Trang' }],
    },
    {
      id: 'title-4',
      slug: 'dao-hai-tac',
      title: 'Đảo Hải Tặc',
      originalTitle: 'One Piece',
      type: 'series',
      rating: 9.0,
      genres: [{ slug: 'hoat-hinh', name: 'Hoạt Hình' }],
    },
  ];
  for (const item of entries) {
    indexTitleDetail(item);
  }
}

test('getSearchSuggestions returns trending, prefix suggestions, CJK-folded hits, and didYouMean on typos with zero upstream calls', async () => {
  const originalHasDb = env.hasDatabaseUrl;
  const originalFetch = globalThis.fetch;
  env.hasDatabaseUrl = false;
  clearAggregatorCache();
  seedCatalogTitles();

  let fetchCalls = 0;
  globalThis.fetch = async () => {
    fetchCalls += 1;
    throw new Error('getSearchSuggestions must not call upstream network');
  };

  try {
    const emptyRes = await getSearchSuggestions({ q: '', limit: 6 });
    assert.deepEqual(emptyRes.suggestions, []);
    assert.equal(emptyRes.didYouMean, null);
    assert.ok(emptyRes.trending.includes('Người Nhện: Không Còn Nhà'));
    assert.equal(fetchCalls, 0);

    const exactPrefix = await getSearchSuggestions({ q: 'nguoi nhen', limit: 6 });
    assert.equal(exactPrefix.suggestions[0], 'Người Nhện: Không Còn Nhà');
    assert.equal(exactPrefix.didYouMean, null);

    const typoVi = await getSearchSuggestions({ q: 'nguo nhen', limit: 6 });
    assert.ok(typoVi.suggestions.includes('Người Nhện: Không Còn Nhà'));
    assert.equal(typoVi.didYouMean, 'Người Nhện: Không Còn Nhà');

    const typoEn = await getSearchSuggestions({ q: 'avnger', limit: 6 });
    assert.ok(typoEn.suggestions.includes('Biệt Đội Siêu Anh Hùng: Hồi Kết'));
    assert.equal(typoEn.didYouMean, 'Biệt Đội Siêu Anh Hùng: Hồi Kết');

    const cjkTrad = await getSearchSuggestions({ q: '慶餘年', limit: 6 });
    assert.ok(cjkTrad.suggestions.includes('Khánh Dư Niên'));
    assert.equal(cjkTrad.didYouMean, null);
    assert.equal(fetchCalls, 0);
  } finally {
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    clearAggregatorCache();
  }
});

test('GET /v1/search/suggestions exposes suggestions payload with public Cache-Control header', async () => {
  const originalHasDb = env.hasDatabaseUrl;
  env.hasDatabaseUrl = false;
  clearAggregatorCache();
  seedCatalogTitles();

  const app = createApp();
  const server = await new Promise((resolve) => {
    const instance = app.listen(0, '127.0.0.1', () => resolve(instance));
  });
  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}`;

  try {
    const res = await fetch(`${baseUrl}/v1/search/suggestions?q=${encodeURIComponent('nguo nhen')}&limit=5`);
    assert.equal(res.status, 200);
    assert.match(res.headers.get('cache-control') || '', /public,\s*max-age=30/i);
    const body = await res.json();
    assert.ok(Array.isArray(body.suggestions));
    assert.ok(Array.isArray(body.trending));
    assert.equal(body.didYouMean, 'Người Nhện: Không Còn Nhà');
  } finally {
    await new Promise((resolve) => server.close(resolve));
    env.hasDatabaseUrl = originalHasDb;
    clearAggregatorCache();
  }
});

test('searchTitles routes category filters through Meilisearch when configured instead of bypassing', async () => {
  const originalHasDb = env.hasDatabaseUrl;
  const originalMeiliHost = env.meilisearchHost;
  const originalMeiliKey = env.meilisearchApiKey;
  const originalFetch = globalThis.fetch;

  env.hasDatabaseUrl = true;
  env.meilisearchHost = 'https://meili.test';
  env.meilisearchApiKey = 'test-key';

  const capturedBodies = [];
  globalThis.fetch = async (url, init) => {
    const target = String(url);
    assert.match(target, /^https:\/\/meili\.test\/indexes\/titles\/search/);
    capturedBodies.push(JSON.parse(String(init?.body || '{}')));
    return new Response(
      JSON.stringify({
        hits: [
          {
            id: 'm-1',
            slug: 'phim-viet-1',
            type: 'movie',
            title: 'Phim Việt Nam',
            countryCode: 'viet-nam',
            genres: [{ id: 'g-1', slug: 'hanh-dong', name: 'Hành Động' }],
            rating: 8.5,
          },
        ],
        estimatedTotalHits: 1,
      }),
      { status: 200, headers: { 'content-type': 'application/json' } }
    );
  };

  try {
    const vietnamRes = await searchTitles({ q: 'phim', category: 'vietnam', page: 1, limit: 10 });
    assert.equal(vietnamRes.items.length, 1);
    assert.equal(vietnamRes.items[0].slug, 'phim-viet-1');
    assert.match(capturedBodies[0].filter, /countryCode = "viet-nam"/);

    const animRes = await searchTitles({ q: 'anime', category: 'animation', page: 1, limit: 10 });
    assert.equal(animRes.items.length, 1);
    assert.match(capturedBodies[1].filter, /genreSlugs = "hoat-hinh"/);

    const topRatedRes = await searchTitles({ q: '', category: 'top-rated', page: 1, limit: 10 });
    assert.equal(topRatedRes.items.length, 1);
    assert.deepEqual(capturedBodies[2].sort, ['rating:desc', 'releaseYear:desc']);

    const conflictRes = await searchTitles({
      q: 'test',
      type: 'movie',
      category: 'series',
      page: 1,
      limit: 10,
    });
    assert.equal(conflictRes.items.length, 0);
    assert.equal(capturedBodies.length, 3);
  } finally {
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.meilisearchHost = originalMeiliHost;
    env.meilisearchApiKey = originalMeiliKey;
  }
});

test('GET /v1/search sets Cache-Control header and enforces fail-closed kids=1 filtering on search and suggestions', async () => {
  const originalHasDb = env.hasDatabaseUrl;
  const originalFetch = globalThis.fetch;
  env.hasDatabaseUrl = false;
  clearAggregatorCache();

  indexTitleDetail({
    id: 'kids-1',
    slug: 'doraemon-kids-search',
    title: 'Doraemon Chuyến Phiêu Lưu',
    type: 'movie',
    rating: 9.0,
    genres: [{ slug: 'hoat-hinh', name: 'Hoạt Hình' }],
  });
  indexTitleDetail({
    id: 'horror-1',
    slug: 'doraemon-horror-parody',
    title: 'Doraemon Kinh Dị',
    type: 'movie',
    ageRating: '18+',
    rating: 8.5,
    genres: [{ slug: 'kinh-di', name: 'Kinh Dị' }],
  });
  indexTitleDetail({
    id: 'nogenre-1',
    slug: 'secret-unlabeled-title',
    title: 'Chuyến Phiêu Lưu Bí Ẩn',
    type: 'movie',
    rating: 8.8,
    genres: [],
  });

  const app = createApp();
  const server = await new Promise((resolve) => {
    const instance = app.listen(0, '127.0.0.1', () => resolve(instance));
  });
  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}`;

  try {
    const kidsSug = await getSearchSuggestions({ q: 'doraemon', limit: 8, kids: true });
    assert.ok(kidsSug.suggestions.includes('Doraemon Chuyến Phiêu Lưu'));
    assert.ok(!kidsSug.suggestions.includes('Doraemon Kinh Dị'));
    assert.ok(!kidsSug.trending.includes('Doraemon Kinh Dị'));
    assert.ok(!kidsSug.trending.includes('Chuyến Phiêu Lưu Bí Ẩn'));

    const httpSugRes = await originalFetch(`${baseUrl}/v1/search/suggestions?q=chuyen&kids=1`);
    assert.equal(httpSugRes.status, 200);
    const httpSugBody = await httpSugRes.json();
    assert.ok(!httpSugBody.suggestions.includes('Chuyến Phiêu Lưu Bí Ẩn'));

    const httpSearchRes = await originalFetch(`${baseUrl}/v1/search?genre=kinh-di&kids=1`);
    assert.equal(httpSearchRes.status, 200);
    assert.equal(
      httpSearchRes.headers.get('cache-control'),
      'public, max-age=20, stale-while-revalidate=60'
    );
    const httpSearchBody = await httpSearchRes.json();
    assert.deepEqual(httpSearchBody.items, []);
  } finally {
    await new Promise((resolve) => server.close(resolve));
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    clearAggregatorCache();
  }
});

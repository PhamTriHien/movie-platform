import assert from 'node:assert/strict';
import test from 'node:test';
import { env } from '../../config/env.js';
import {
  clearPhimApiCache,
  deterministicUuid,
  getLiveHomeCatalog,
  getLivePhimApiCategory,
  getLiveTitleBySlug,
  listLiveTitles,
  resolveLiveEpisodeById,
  searchLiveTitles,
} from './phimapi.live.js';

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  });
}

test('getLiveHomeCatalog uses v3 latest endpoint and maps extended TitleSummary metadata', async () => {
  const originalFetch = globalThis.fetch;
  const originalBase = env.phimApiBaseUrl;
  env.phimApiBaseUrl = 'https://phimapi.test';
  clearPhimApiCache();

  globalThis.fetch = async (url) => {
    const pathname = new URL(url).pathname;
    if (pathname === '/danh-sach/phim-moi-cap-nhat-v3') {
      return jsonResponse({
        items: [
          {
            slug: 'home-film-1',
            name: 'Phim Moi 1',
            origin_name: 'Home Film 1',
            type: 'single',
            year: 2025,
            time: '139 phút',
            quality: 'FHD',
            lang: 'Vietsub',
            episode_current: 'Full',
            status: 'completed',
            chieurap: true,
            content: '<p>Câu chuyện &amp; &ldquo;hấp dẫn&rdquo;&#039;s<br/>Dòng hai&hellip;</p>',
            tmdb: { id: '550', vote_average: 8.34, vote_count: 1420 },
            imdb: { id: 'tt0137523' },
            modified: { time: '2026-11-26T17:24:13.000Z' },
            country: [{ slug: 'han-quoc', name: 'Hàn Quốc' }],
            category: [{ slug: 'hanh-dong', name: 'Hành Động' }],
            poster_url: 'upload/vod/poster.jpg',
            thumb_url: 'upload/vod/thumb.jpg',
          },
        ],
        pagination: { totalItems: 1 },
      });
    }
    if (pathname === '/v1/api/danh-sach/phim-chieu-rap') {
      return jsonResponse({
        data: {
          items: [{ slug: 'theater-1', name: 'Phim Chiếu Rạp 1', type: 'single' }],
          params: { pagination: { totalItems: 1 } },
        },
      });
    }
    if (pathname === '/the-loai') {
      return jsonResponse([{ slug: 'hanh-dong', name: 'Hành Động' }]);
    }
    if (pathname === '/quoc-gia') {
      return jsonResponse([
        { slug: 'han-quoc', name: 'Hàn Quốc' },
        { slug: 'my', name: 'Âu Mỹ' },
      ]);
    }
    return jsonResponse({ data: { items: [] } });
  };

  try {
    const catalog = await getLiveHomeCatalog();
    assert.equal(catalog.featured.slug, 'home-film-1');
    assert.equal(catalog.featured.quality, 'FHD');
    assert.equal(catalog.featured.lang, 'Vietsub');
    assert.equal(catalog.featured.episodeCurrent, 'Full');
    assert.equal(catalog.featured.rating, 8.3);
    assert.equal(catalog.featured.voteCount, 1420);
    assert.equal(catalog.featured.imdbId, 'tt0137523');
    assert.equal(catalog.featured.tmdbId, '550');
    assert.equal(catalog.featured.modifiedAt, '2026-11-26T17:24:13.000Z');
    assert.equal(catalog.featured.source, 'phimapi');
    assert.equal(catalog.featured.sourceLabel, 'KKPhim');
    assert.equal(catalog.featured.countryName, 'Hàn Quốc');
    assert.equal(catalog.featured.releaseDate, null);
    assert.equal(catalog.featured.releaseMonth, null);
    assert.equal(catalog.featured.releaseLabel, 'Năm 2025');
    assert.equal(catalog.featured.durationText, '139 phút');
    assert.equal(catalog.featured.durationMinutes, 139);
    assert.equal(catalog.featured.status, 'completed');
    assert.equal(catalog.featured.statusLabel, 'Hoàn tất');
    assert.equal(catalog.featured.isUpcoming, false);
    assert.equal(catalog.featured.isTheatrical, true);
    assert.equal(catalog.featured.synopsis, "Câu chuyện & “hấp dẫn”'s\nDòng hai…");
    assert.deepEqual(catalog.countries, [
      { id: deterministicUuid('country:han-quoc'), slug: 'han-quoc', name: 'Hàn Quốc' },
      { id: deterministicUuid('country:my'), slug: 'my', name: 'Âu Mỹ' },
    ]);

    const theaters = await getLivePhimApiCategory({ category: 'theaters', page: 1, limit: 12 });
    assert.equal(theaters.items.length, 1);
    assert.equal(theaters.items[0].slug, 'theater-1');
  } finally {
    clearPhimApiCache();
    globalThis.fetch = originalFetch;
    env.phimApiBaseUrl = originalBase;
  }
});

test('getLiveTitleBySlug aggregates multi-server sources, metadata, imdbId/tmdbId, and relatedTitles', async () => {
  const originalFetch = globalThis.fetch;
  const originalBase = env.phimApiBaseUrl;
  env.phimApiBaseUrl = 'https://phimapi.test';
  clearPhimApiCache();

  globalThis.fetch = async (url) => {
    const pathname = new URL(url).pathname;
    if (pathname === '/phim/multi-server-series') {
      return jsonResponse({
        status: true,
        APP_DOMAIN_CDN_IMAGE: 'https://cdn.phimapi.test',
        movie: {
          slug: 'multi-server-series',
          name: 'Bộ Phim Đa Server',
          origin_name: 'Multi Server Series',
          type: 'series',
          year: 2024,
          time: '45 phút/tập',
          quality: 'FHD',
          lang: 'Vietsub + Thuyết Minh',
          episode_current: 'Tập 2',
          episode_total: '16 Tập',
          status: 'ongoing',
          showtimes: '<p>Phát sóng 20:00 thứ Sáu hàng tuần từ 15/08/2024</p>',
          notify: '<div>Cập nhật bản đẹp</div>',
          alternative_names: ['Multi Series Alt', 'Đang cập nhật'],
          view: 15200,
          content: '<p>Đang cập nhật</p>',
          trailer_url: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
          actor: ['Diễn viên A', 'Đang cập nhật', ''],
          director: ['Đạo diễn B', 'Đang cập nhật'],
          tmdb: { id: 9988, vote_average: 7.9, vote_count: 320 },
          imdb: { id: 'tt1234567' },
          country: [{ slug: 'nhat-ban', name: 'Nhật Bản' }],
          category: [{ slug: 'hanh-dong-test', name: 'Hành Động' }],
          poster_url: 'poster.jpg',
          thumb_url: 'thumb.jpg',
        },
        episodes: [
          {
            server_name: 'Thuyết Minh #1',
            server_data: [
              {
                slug: 'tap-1',
                name: 'Tập 1',
                link_m3u8: 'https://stream.example.com/tm/ep1.m3u8',
              },
            ],
          },
          {
            server_name: 'Vietsub #1',
            server_data: [
              {
                slug: 'tap-1',
                name: 'Tập 1',
                link_m3u8: 'https://stream.example.com/vs/ep1.m3u8',
              },
            ],
          },
          {
            server_name: 'Vietsub #1',
            server_data: [
              {
                slug: 'tap-1',
                name: 'Tập 1',
                link_m3u8: 'https://stream.example.com/vs-dup/ep1.m3u8',
              },
            ],
          },
        ],
      });
    }
    if (pathname === '/v1/api/the-loai/hanh-dong-test') {
      return jsonResponse({
        data: {
          items: [
            { slug: 'multi-server-series', name: 'Bộ Phim Đa Server', type: 'series' },
            { slug: 'related-1', name: 'Phim Liên Quan 1', type: 'movie' },
            { slug: 'related-2', name: 'Phim Liên Quan 2', type: 'series' },
          ],
        },
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const detail = await getLiveTitleBySlug('multi-server-series');
    assert.equal(detail.imdbId, 'tt1234567');
    assert.equal(detail.tmdbId, '9988');
    assert.equal(detail.seoMeta.imdbId, 'tt1234567');
    assert.equal(detail.seoMeta.tmdbId, '9988');
    assert.equal(detail.trailerUrl, 'https://www.youtube.com/watch?v=dQw4w9WgXcQ');
    assert.deepEqual(detail.actors, ['Diễn viên A']);
    assert.deepEqual(detail.directors, ['Đạo diễn B']);
    assert.equal(detail.episodeTotal, '16 Tập');
    assert.equal(detail.synopsis, null);
    assert.equal(detail.durationText, '45 phút/tập');
    assert.equal(detail.durationMinutes, 45);
    assert.equal(detail.status, 'ongoing');
    assert.equal(detail.statusLabel, 'Đang chiếu');
    assert.equal(detail.isUpcoming, false);
    assert.equal(detail.isTheatrical, false);
    assert.equal(detail.releaseDate, null);
    assert.equal(detail.releaseMonth, null);
    assert.equal(detail.releaseLabel, 'Năm 2024');
    assert.equal(detail.showtimes, 'Phát sóng 20:00 thứ Sáu hàng tuần từ 15/08/2024');
    assert.equal(detail.notify, 'Cập nhật bản đẹp');
    assert.deepEqual(detail.alternativeNames, ['Multi Series Alt']);
    assert.equal(detail.viewCount, 15200);
    assert.equal(detail.awards, null);
    assert.deepEqual(detail.writers, []);
    assert.equal(detail.seoMeta.status, 'ongoing');
    assert.equal(detail.seoMeta.statusLabel, 'Đang chiếu');
    assert.equal(detail.seoMeta.isUpcoming, false);
    assert.equal(detail.seoMeta.durationText, '45 phút/tập');
    assert.equal(detail.seoMeta.showtimes, 'Phát sóng 20:00 thứ Sáu hàng tuần từ 15/08/2024');
    assert.equal(detail.seoMeta.notify, 'Cập nhật bản đẹp');
    assert.deepEqual(detail.countries, [
      { id: deterministicUuid('country:nhat-ban'), slug: 'nhat-ban', name: 'Nhật Bản' },
    ]);
    assert.equal(detail.episodes.length, 1);
    assert.deepEqual(detail.episodes[0].availableServers, ['Vietsub #1', 'Thuyết Minh #1']);

    const indexed = resolveLiveEpisodeById(detail.episodes[0].id);
    assert.ok(indexed);
    assert.equal(indexed.manifestUrl, 'https://stream.example.com/vs/ep1.m3u8');
    assert.equal(indexed.sources.length, 2);
    assert.equal(indexed.sources[0].serverName, 'Vietsub #1');
    assert.equal(indexed.sources[0].isDefault, true);
    assert.equal(indexed.sources[1].serverName, 'Thuyết Minh #1');
    assert.equal(indexed.sources[1].isDefault, false);

    assert.equal(detail.relatedTitles.length, 2);
    assert.ok(detail.relatedTitles.every((item) => item.slug !== 'multi-server-series'));
  } finally {
    clearPhimApiCache();
    globalThis.fetch = originalFetch;
    env.phimApiBaseUrl = originalBase;
  }
});

test('listLiveTitles and searchLiveTitles route and filter by country and year', async () => {
  const originalFetch = globalThis.fetch;
  const originalBase = env.phimApiBaseUrl;
  env.phimApiBaseUrl = 'https://phimapi.test';
  clearPhimApiCache();
  const requestedUrls = [];

  globalThis.fetch = async (url) => {
    requestedUrls.push(String(url));
    const parsed = new URL(url);
    if (parsed.pathname === '/v1/api/quoc-gia/han-quoc-test') {
      return jsonResponse({
        data: {
          items: [
            {
              slug: 'kr-2024',
              name: 'KR 2024',
              type: 'series',
              year: 2024,
              country: [{ slug: 'han-quoc-test', name: 'Hàn Quốc' }],
            },
            {
              slug: 'kr-2022',
              name: 'KR 2022',
              type: 'series',
              year: 2022,
              country: [{ slug: 'han-quoc-test', name: 'Hàn Quốc' }],
            },
          ],
          params: { pagination: { totalItems: 2 } },
        },
      });
    }
    if (parsed.pathname === '/v1/api/tim-kiem') {
      return jsonResponse({
        data: {
          items: [
            {
              slug: 'match-item',
              name: 'Match',
              type: 'single',
              year: 2023,
              country: [{ slug: 'nhat-ban', name: 'Nhật Bản' }],
              category: [{ slug: 'hanh-dong', name: 'Hành Động' }],
            },
            {
              slug: 'wrong-country',
              name: 'Wrong Country',
              type: 'single',
              year: 2023,
              country: [{ slug: 'my', name: 'Mỹ' }],
              category: [{ slug: 'hanh-dong', name: 'Hành Động' }],
            },
          ],
          params: { pagination: { totalItems: 2 } },
        },
      });
    }
    return jsonResponse({ data: { items: [] } });
  };

  try {
    const listResult = await listLiveTitles({ country: 'han-quoc-test', year: 2024 });
    assert.equal(listResult.items.length, 1);
    assert.equal(listResult.items[0].slug, 'kr-2024');
    assert.ok(requestedUrls[0].includes('/v1/api/quoc-gia/han-quoc-test?page=1&limit=20&year=2024'));

    const searchResult = await searchLiveTitles({
      q: 'match-query',
      type: 'movie',
      genre: 'hanh-dong',
      country: 'nhat-ban',
      year: 2023,
    });
    assert.equal(searchResult.items.length, 1);
    assert.equal(searchResult.items[0].slug, 'match-item');
    assert.ok(requestedUrls[1].includes('country=nhat-ban'));
    assert.ok(requestedUrls[1].includes('year=2023'));
  } finally {
    clearPhimApiCache();
    globalThis.fetch = originalFetch;
    env.phimApiBaseUrl = originalBase;
  }
});

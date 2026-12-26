import assert from 'node:assert/strict';
import dns from 'node:dns/promises';
import fs from 'node:fs/promises';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { createApp } from '../../app.js';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { closePool } from '../../database/db.js';
import {
  clearAggregatorCache,
  indexTitleDetail,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import { clearPhimApiCache } from '../../integrations/video-provider/phimapi.live.js';
import { addToWatchlist, upsertWatchProgress } from '../activity/activity.service.js';
import { buildPostgresKidsSafeSqlCondition } from './catalog-kids.js';
import {
  clearCatalogCreditsCache,
  getCatalogRecommendations,
  getPersonFilmography,
  getRandomTitle,
  getTitleBySlug,
  getWatchlistUpdates,
  isKidsSafeTitle,
  listTitles,
} from './catalog.service.js';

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

test('getWatchlistUpdates accepts both episodeCurrent and knownEpisodeCurrent and returns both updates and items', async () => {
  const original = {
    hasDatabaseUrl: env.hasDatabaseUrl,
    phimApiBaseUrl: env.phimApiBaseUrl,
    nguoncBaseUrl: env.nguoncBaseUrl,
    vsmovBaseUrl: env.vsmovBaseUrl,
    archiveBaseUrl: env.archiveBaseUrl,
    fetch: globalThis.fetch,
    lookup: dns.lookup,
  };

  env.hasDatabaseUrl = false;
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = '';
  env.vsmovBaseUrl = '';
  env.archiveBaseUrl = '';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
  clearPhimApiCache();
  clearAggregatorCache();

  globalThis.fetch = async (url) => {
    const pathname = new URL(url).pathname;
    if (pathname === '/phim/series-alpha') {
      return jsonResponse({
        status: true,
        movie: {
          _id: 'alpha-1',
          slug: 'series-alpha',
          name: 'Series Alpha',
          type: 'series',
          episode_current: 'Tập 12',
          category: [{ slug: 'hanh-dong', name: 'Hành Động' }],
        },
        episodes: [{ server_name: 'Vietsub', server_data: [{ name: 'Tập 12', slug: 'tap-12', link_m3u8: 'https://cdn.example.com/a12.m3u8' }] }],
      });
    }
    if (pathname === '/phim/series-beta') {
      return jsonResponse({
        status: true,
        movie: {
          _id: 'beta-1',
          slug: 'series-beta',
          name: 'Series Beta',
          type: 'series',
          episode_current: 'Tập 5',
          category: [{ slug: 'tinh-cam', name: 'Tình Cảm' }],
        },
        episodes: [{ server_name: 'Vietsub', server_data: [{ name: 'Tập 5', slug: 'tap-5', link_m3u8: 'https://cdn.example.com/b5.m3u8' }] }],
      });
    }
    return jsonResponse({ status: false }, 404);
  };

  try {
    const empty = await getWatchlistUpdates({ items: [] });
    assert.deepEqual(empty, { updates: [], items: [] });

    const res = await getWatchlistUpdates({
      items: [
        { slug: 'series-alpha', episodeCurrent: 'Tập 10' },
        { slug: 'series-beta', knownEpisodeCurrent: 'Tập 5' },
      ],
    });
    assert.deepEqual(res.items, res.updates);
    assert.equal(res.items.length, 2);
    assert.equal(res.items[0].slug, 'series-alpha');
    assert.equal(res.items[0].latestEpisodeCurrent, 'Tập 12');
    assert.equal(res.items[0].hasNewEpisode, true);
    assert.equal(res.items[1].slug, 'series-beta');
    assert.equal(res.items[1].hasNewEpisode, false);
  } finally {
    globalThis.fetch = original.fetch;
    dns.lookup = original.lookup;
    env.hasDatabaseUrl = original.hasDatabaseUrl;
    env.phimApiBaseUrl = original.phimApiBaseUrl;
    env.nguoncBaseUrl = original.nguoncBaseUrl;
    env.vsmovBaseUrl = original.vsmovBaseUrl;
    env.archiveBaseUrl = original.archiveBaseUrl;
    clearPhimApiCache();
    clearAggregatorCache();
  }
});

test('isKidsSafeTitle and catalog endpoints enforce fail-closed Kids mode, random mood picker, and person filmography without provider leaks', async () => {
  const original = {
    hasDatabaseUrl: env.hasDatabaseUrl,
    phimApiBaseUrl: env.phimApiBaseUrl,
    nguoncBaseUrl: env.nguoncBaseUrl,
    vsmovBaseUrl: env.vsmovBaseUrl,
    archiveBaseUrl: env.archiveBaseUrl,
    fetch: globalThis.fetch,
    lookup: dns.lookup,
  };

  env.hasDatabaseUrl = false;
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = '';
  env.vsmovBaseUrl = '';
  env.archiveBaseUrl = '';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
  clearPhimApiCache();
  clearAggregatorCache();
  clearCatalogCreditsCache();

  assert.equal(isKidsSafeTitle({ title: 'Doraemon', genres: [{ slug: 'hoat-hinh', name: 'Hoạt Hình' }] }), true);
  assert.equal(isKidsSafeTitle({ title: 'Phim Bạo Lực', ageRating: '16+', genres: [{ slug: 'hanh-dong', name: 'Hành Động' }] }), false);
  assert.equal(isKidsSafeTitle({ title: 'Mature Series', ageRating: 'TV-MA', genres: [{ slug: 'hoat-hinh', name: 'Hoạt Hình' }] }), false);
  assert.equal(isKidsSafeTitle({ title: 'Ám Ảnh', genres: [{ slug: 'kinh-di', name: 'Kinh Dị' }] }), false);
  assert.equal(isKidsSafeTitle({ title: 'Vụ Án', genres: [{ slug: 'hinh-su', name: 'Hình Sự' }] }), false);
  assert.equal(isKidsSafeTitle({ title: 'Phim Chưa Gắn Thể Loại', genres: [] }), false);
  assert.equal(isKidsSafeTitle({ title: 'Hoạt Hình Vui Nhộn', genres: [] }), true);

  indexTitleDetail({
    id: 'kids-anime-1',
    slug: 'doraemon-cuoc-phieu-luu',
    title: 'Doraemon: Cuộc Phiêu Lưu',
    type: 'movie',
    releaseYear: 2025,
    rating: 9.2,
    genres: [{ slug: 'hoat-hinh', name: 'Hoạt Hình' }, { slug: 'gia-dinh', name: 'Gia Đình' }],
    source: 'phimapi',
    sourceLabel: 'KKPhim',
  });
  indexTitleDetail({
    id: 'horror-1',
    slug: 'ngoi-nha-ma-am',
    title: 'Ngôi Nhà Ma Ám',
    type: 'movie',
    releaseYear: 2025,
    ageRating: '18+',
    rating: 8.7,
    genres: [{ slug: 'kinh-di', name: 'Kinh Dị' }],
    source: 'phimapi',
  });
  indexTitleDetail({
    id: 'unlabeled-1',
    slug: 'phim-bi-mat-khong-the-loai',
    title: 'Bí Mật Đêm Đen',
    type: 'movie',
    releaseYear: 2024,
    rating: 8.1,
    genres: [],
  });
  indexTitleDetail({
    id: 'season-2-id',
    slug: 'chu-meo-may-phan-2',
    title: 'Chú Mèo Máy Phần 2',
    type: 'series',
    releaseYear: 2026,
    rating: 8.9,
    genres: [{ slug: 'hoat-hinh', name: 'Hoạt Hình' }],
  });

  globalThis.fetch = async (url) => {
    const pathname = new URL(url).pathname;
    if (pathname === '/phim/ngoi-nha-ma-am') {
      return jsonResponse({
        status: true,
        movie: {
          _id: 'horror-1',
          slug: 'ngoi-nha-ma-am',
          name: 'Ngôi Nhà Ma Ám',
          type: 'single',
          year: 2025,
          category: [{ slug: 'kinh-di', name: 'Kinh Dị' }],
          director: ['Christopher Nolan'],
          actor: ['Cillian Murphy'],
        },
        episodes: [{ server_name: 'Vietsub', server_data: [{ name: 'Full', slug: 'full', link_m3u8: 'https://cdn.example.com/h.m3u8' }] }],
      });
    }
    if (pathname === '/phim/chu-meo-may-phan-1') {
      return jsonResponse({
        status: true,
        movie: {
          _id: 'season-1-id',
          slug: 'chu-meo-may-phan-1',
          name: 'Chú Mèo Máy Phần 1',
          type: 'series',
          year: 2025,
          category: [{ slug: 'hoat-hinh', name: 'Hoạt Hình' }],
          director: ['Christopher Nolan'],
          actor: ['Christopher Nolan', 'Cillian Murphy'],
        },
        episodes: [{ server_name: 'Vietsub', server_data: [{ name: 'Tập 1', slug: 'tap-1', link_m3u8: 'https://cdn.example.com/s1.m3u8' }] }],
      });
    }
    return jsonResponse({ data: { items: [], params: { pagination: { totalItems: 0 } } } });
  };

  const app = createApp();
  const server = await new Promise((resolve) => {
    const instance = app.listen(0, '127.0.0.1', () => resolve(instance));
  });
  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}`;

  try {
    const blockedList = await listTitles({ genre: 'kinh-di', kids: true });
    assert.deepEqual(blockedList.items, []);

    await assert.rejects(
      () => getTitleBySlug('ngoi-nha-ma-am', { kids: true }),
      (err) => err instanceof HttpError && err.statusCode === 403
    );

    const safeDetail = await getTitleBySlug('chu-meo-may-phan-1', { kids: true });
    assert.equal(safeDetail.slug, 'chu-meo-may-phan-1');
    assert.ok(Array.isArray(safeDetail.relatedSeasons));
    assert.ok(safeDetail.relatedSeasons.some((s) => s.slug === 'chu-meo-may-phan-2'));

    await getTitleBySlug('ngoi-nha-ma-am');

    const randomKids = await getRandomTitle({ mood: 'hoat-hinh', kids: true });
    assert.ok(randomKids.item);
    assert.equal(randomKids.mood, 'hoat-hinh');
    assert.ok(randomKids.totalCandidates >= 1);
    assert.equal('source' in randomKids.item, false);
    assert.equal('sourceLabel' in randomKids.item, false);

    const randomHorrorKids = await getRandomTitle({ mood: 'kinh-di', kids: true });
    assert.equal(randomHorrorKids.item, null);
    assert.equal(randomHorrorKids.totalCandidates, 0);

    const randomExcluded = await getRandomTitle({
      mood: 'hoat-hinh',
      kids: true,
      excludeSlugs: 'doraemon-cuoc-phieu-luu,chu-meo-may-phan-1,chu-meo-may-phan-2',
    });
    assert.equal(randomExcluded.item, null);

    const personAll = await getPersonFilmography('Christopher%20Nolan');
    assert.equal(personAll.name, 'Christopher Nolan');
    assert.ok(personAll.roles.includes('director'));
    assert.ok(personAll.roles.includes('actor'));
    assert.equal(personAll.totalTitles, 2);
    assert.equal(personAll.directed.length, 2);
    assert.equal(personAll.acted.length, 1);
    for (const item of personAll.items) {
      assert.equal('source' in item, false);
      assert.equal('provider' in item, false);
    }

    const personKidsRes = await original.fetch(`${baseUrl}/v1/catalog/people/Christopher%20Nolan?kids=1`);
    assert.equal(personKidsRes.status, 200);
    const personKidsBody = await personKidsRes.json();
    assert.equal(personKidsBody.totalTitles, 1);
    assert.equal(personKidsBody.items[0].slug, 'chu-meo-may-phan-1');

    const randomHttpRes = await original.fetch(`${baseUrl}/v1/catalog/random?mood=gia-dinh&kids=true`);
    assert.equal(randomHttpRes.status, 200);
    const randomHttpBody = await randomHttpRes.json();
    assert.ok(
      ['doraemon-cuoc-phieu-luu', 'chu-meo-may-phan-1', 'chu-meo-may-phan-2'].includes(
        randomHttpBody.item.slug
      )
    );

    const randomExactGenreRes = await original.fetch(
      `${baseUrl}/v1/catalog/random?mood=gia-dinh&genre=gia-dinh&kids=true`
    );
    assert.equal(randomExactGenreRes.status, 200);
    const randomExactGenreBody = await randomExactGenreRes.json();
    assert.equal(randomExactGenreBody.item.slug, 'doraemon-cuoc-phieu-luu');
  } finally {
    await new Promise((resolve) => server.close(resolve));
    globalThis.fetch = original.fetch;
    dns.lookup = original.lookup;
    env.hasDatabaseUrl = original.hasDatabaseUrl;
    env.phimApiBaseUrl = original.phimApiBaseUrl;
    env.nguoncBaseUrl = original.nguoncBaseUrl;
    env.vsmovBaseUrl = original.vsmovBaseUrl;
    env.archiveBaseUrl = original.archiveBaseUrl;
    clearPhimApiCache();
    clearAggregatorCache();
    clearCatalogCreditsCache();
  }
});

function buildCatalogPgMsg(typeChar, payloadBuf) {
  const len = 4 + payloadBuf.length;
  const buf = Buffer.alloc(1 + len);
  buf[0] = typeChar.charCodeAt(0);
  buf.writeInt32BE(len, 1);
  payloadBuf.copy(buf, 5);
  return buf;
}

function buildCatalogRowDesc(columns) {
  const parts = [Buffer.alloc(2)];
  parts[0].writeInt16BE(columns.length, 0);
  for (const col of columns) {
    const nameBuf = Buffer.from(`${col}\0`, 'utf8');
    const meta = Buffer.alloc(18);
    meta.writeInt32BE(0, 0);
    meta.writeInt16BE(0, 4);
    meta.writeInt32BE(col === 'total' ? 23 : 25, 6);
    meta.writeInt16BE(-1, 10);
    meta.writeInt32BE(-1, 12);
    meta.writeInt16BE(0, 16);
    parts.push(nameBuf, meta);
  }
  return buildCatalogPgMsg('T', Buffer.concat(parts));
}

function buildCatalogDataRow(values) {
  const parts = [Buffer.alloc(2)];
  parts[0].writeInt16BE(values.length, 0);
  for (const val of values) {
    if (val === null || val === undefined) {
      const lenBuf = Buffer.alloc(4);
      lenBuf.writeInt32BE(-1, 0);
      parts.push(lenBuf);
    } else {
      const raw = Buffer.from(String(val), 'utf8');
      const lenBuf = Buffer.alloc(4);
      lenBuf.writeInt32BE(raw.length, 0);
      parts.push(lenBuf, raw);
    }
  }
  return buildCatalogPgMsg('D', Buffer.concat(parts));
}

function startMockCatalogPgServer(onQuery) {
  const server = net.createServer((socket) => {
    let startupDone = false;
    let buffer = Buffer.alloc(0);
    let pendingSql = '';

    socket.on('data', (chunk) => {
      buffer = Buffer.concat([buffer, chunk]);
      while (buffer.length > 0) {
        if (!startupDone) {
          if (buffer.length < 4) return;
          const len = buffer.readInt32BE(0);
          if (buffer.length < len) return;
          const code = len >= 8 ? buffer.readInt32BE(4) : 0;
          buffer = buffer.subarray(len);
          if (code === 80877103) {
            socket.write(Buffer.from('N', 'ascii'));
            continue;
          }
          startupDone = true;
          const authOk = Buffer.alloc(4);
          authOk.writeInt32BE(0, 0);
          socket.write(
            Buffer.concat([
              buildCatalogPgMsg('R', authOk),
              buildCatalogPgMsg('Z', Buffer.from('I', 'ascii')),
            ])
          );
          continue;
        }

        if (buffer.length < 5) return;
        const msgType = String.fromCharCode(buffer[0]);
        const msgLen = buffer.readInt32BE(1);
        if (buffer.length < 1 + msgLen) return;
        const body = buffer.subarray(5, 1 + msgLen);
        buffer = buffer.subarray(1 + msgLen);

        if (msgType === 'Q') {
          const sql = body.toString('utf8').replace(/\0+$/, '');
          Promise.resolve(onQuery(sql)).then((res) => {
            const safeRes = res || { tag: 'OK' };
            const frames = [];
            if (safeRes.columns?.length) {
              frames.push(buildCatalogRowDesc(safeRes.columns));
              for (const row of safeRes.rows || []) frames.push(buildCatalogDataRow(row));
            }
            frames.push(
              buildCatalogPgMsg('C', Buffer.from(`${safeRes.tag || 'OK'}\0`, 'utf8')),
              buildCatalogPgMsg('Z', Buffer.from('I', 'ascii'))
            );
            socket.write(Buffer.concat(frames));
          });
        } else if (msgType === 'P') {
          const firstNull = body.indexOf(0);
          const secondNull = body.indexOf(0, firstNull + 1);
          pendingSql = body.subarray(firstNull + 1, secondNull).toString('utf8');
          socket.write(buildCatalogPgMsg('1', Buffer.alloc(0)));
        } else if (msgType === 'B') {
          socket.write(buildCatalogPgMsg('2', Buffer.alloc(0)));
        } else if (msgType === 'D') {
          // Defer response until Execute so async delay works cleanly
        } else if (msgType === 'E') {
          const sqlSnapshot = pendingSql;
          Promise.resolve(onQuery(sqlSnapshot)).then((res) => {
            const safeRes = res || { tag: 'SELECT 0' };
            const frames = [];
            if (safeRes.columns?.length) {
              frames.push(buildCatalogRowDesc(safeRes.columns));
              for (const row of safeRes.rows || []) frames.push(buildCatalogDataRow(row));
            } else {
              frames.push(buildCatalogPgMsg('n', Buffer.alloc(0)));
            }
            frames.push(
              buildCatalogPgMsg('C', Buffer.from(`${safeRes.tag || 'SELECT 0'}\0`, 'utf8')),
              buildCatalogPgMsg('Z', Buffer.from('I', 'ascii'))
            );
            socket.write(Buffer.concat(frames));
          });
        } else if (msgType === 'S') {
          // Z frame emitted after E completes
        } else if (msgType === 'X') {
          socket.end();
        }
      }
    });
  });

  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => resolve({ server, port: server.address().port }));
  });
}

test('v1.0.31 Catalog Postgres split runs listTitles count+items in parallel and short-circuits Kids-blocked getTitleBySlug early', async () => {
  const origHasDb = env.hasDatabaseUrl;
  const origDbUrl = env.databaseUrl;

  let inFlightCount = 0;
  let maxConcurrentListQueries = 0;
  const seenSql = [];

  const { server, port } = await startMockCatalogPgServer(async (sql) => {
    const cleanSql = sql.trim();
    if (!cleanSql.toUpperCase().startsWith('SET ')) {
      seenSql.push(cleanSql);
    }
    if (cleanSql.toLowerCase().includes('count(*)::int as total') || cleanSql.includes('ORDER BY t.release_year DESC')) {
      inFlightCount += 1;
      maxConcurrentListQueries = Math.max(maxConcurrentListQueries, inFlightCount);
      await new Promise((r) => setTimeout(r, 40));
      inFlightCount -= 1;
      if (cleanSql.toLowerCase().includes('count(*)::int as total')) {
        return { columns: ['total'], rows: [['1']], tag: 'SELECT 1' };
      }
      return {
        columns: [
          'id', 'slug', 'type', 'title', 'original_title', 'synopsis', 'release_year',
          'country_code', 'age_rating', 'poster_url', 'backdrop_url', 'seo_meta',
          'drm_protected', 'genres',
        ],
        rows: [[
          '00000000-0000-4000-8000-000000000001', 'parallel-pg-movie', 'movie', 'Parallel PG Movie',
          null, 'Synopsis', '2025', 'vn', 'PG', null, null, null, 'false', '[]',
        ]],
        tag: 'SELECT 1',
      };
    }
    if (cleanSql.includes('FROM movie.titles') && cleanSql.includes('t.slug = $1')) {
      return {
        columns: [
          'id', 'slug', 'type', 'title', 'original_title', 'synopsis', 'release_year',
          'country_code', 'age_rating', 'poster_url', 'backdrop_url', 'seo_meta',
          'drm_protected', 'genres',
        ],
        rows: [[
          '00000000-0000-4000-8000-000000000099', 'adult-pg-film', 'movie', 'Adult PG Film',
          null, 'Restricted', '2025', 'us', '18+', null, null, null, 'false', '[]',
        ]],
        tag: 'SELECT 1',
      };
    }
    return { columns: [], rows: [], tag: 'SELECT 0' };
  });

  try {
    await closePool();
    env.databaseUrl = `postgres://test:test@127.0.0.1:${port}/test?sslmode=disable`;
    env.hasDatabaseUrl = true;

    const listRes = await listTitles({ page: 1, limit: 20 });
    assert.equal(listRes.total, 1);
    assert.equal(listRes.items.length, 1);
    assert.equal(maxConcurrentListQueries, 2, 'Expected countResult and itemsResult to run in parallel via Promise.all');

    seenSql.length = 0;
    await assert.rejects(
      () => getTitleBySlug('adult-pg-film', { kids: true }),
      (err) => err instanceof HttpError && err.statusCode === 403
    );
    assert.equal(seenSql.length, 1, `Expected early Kids short-circuit with 1 query, got ${seenSql.length}`);
    assert.ok(!seenSql.some((s) => s.includes('movie.title_credits') || s.includes('FROM movie.seasons')));

    // v1.0.32 Kids SQL alignment + recommendations backfill exclusion + index-friendly joins
    const kidsSql = buildPostgresKidsSafeSqlCondition('t');
    assert.ok(kidsSql.includes('synopsis'), 'Expected Kids SQL filter to inspect synopsis/title text');
    assert.ok(kidsSql.includes('18\\+'), 'Expected Kids SQL filter to block 18+ text');
    assert.equal(isKidsSafeTitle({ title: 'Phim 18+ đặc biệt', genres: ['hai-huoc'] }), false);
    assert.equal(isKidsSafeTitle({ title: 'Doraemon tập mới', genres: [] }), true);

    seenSql.length = 0;
    await getCatalogRecommendations({
      userId: '00000000-0000-4000-8000-000000000055',
      excludeSlugs: ['already-watched-slug'],
      limit: 10,
      kids: true,
    });
    const prefQueries = seenSql.filter(
      (s) => s.includes('movie.live_watch_progress') || s.includes('movie.title_reviews')
    );
    assert.equal(prefQueries.length, 2);
    for (const q of prefQueries) {
      assert.ok(!q.includes(' OR t.'), `Expected index-friendly joins without OR join in: ${q}`);
    }
    const backfillQuery = seenSql.find(
      (s) => s.includes('FROM movie.titles t') && s.includes('NOT (lower(t.slug) = ANY($1::text[]))')
    );
    assert.ok(backfillQuery, 'Expected backfill query to exclude watched/excluded slugs in SQL');
  } finally {
    await closePool();
    await new Promise((resolve) => server.close(resolve));
    env.hasDatabaseUrl = origHasDb;
    env.databaseUrl = origDbUrl;
  }
});

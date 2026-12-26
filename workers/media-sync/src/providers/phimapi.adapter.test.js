import assert from 'node:assert/strict';
import test from 'node:test';
import { normalizePhimApiDetail, resolvePhimApiImageUrl } from './phimapi.adapter.js';

test('resolvePhimApiImageUrl resolves relative paths with APP_DOMAIN_CDN_IMAGE and preserves full URLs', () => {
  assert.equal(resolvePhimApiImageUrl('', 'https://phimimg.com'), null);
  assert.equal(resolvePhimApiImageUrl(null, 'https://phimimg.com'), null);
  assert.equal(
    resolvePhimApiImageUrl('https://cdn.example.com/poster.jpg', 'https://phimimg.com'),
    'https://cdn.example.com/poster.jpg'
  );
  assert.equal(
    resolvePhimApiImageUrl('uploads/movies/2026/demo-poster.webp', 'https://phimimg.com/'),
    'https://phimimg.com/uploads/movies/2026/demo-poster.webp'
  );
  assert.equal(
    resolvePhimApiImageUrl('/uploads/movies/2026/demo-thumb.webp', 'https://img.ophim.live'),
    'https://img.ophim.live/uploads/movies/2026/demo-thumb.webp'
  );
});

test('normalizePhimApiDetail deduplicates multi-server episodes into unified episodes with mediaAssets', () => {
  const raw = {
    status: true,
    movie: {
      _id: 'abc123',
      name: 'Hành Trình Bất Tận',
      origin_name: 'Endless Journey',
      slug: 'hanh-trinh-bat-tan',
      type: 'series',
      content: '<p>Nội dung <b>chi tiết</b> phim.</p>',
      poster_url: 'uploads/movies/hanh-trinh-poster.webp',
      thumb_url: 'uploads/movies/hanh-trinh-thumb.webp',
      time: '45 phút/tập',
      quality: 'FHD',
      episode_current: 'Tập 02',
      year: 2026,
      category: {
        0: { id: 'g1', name: 'Hành Động', slug: 'hanh-dong' },
        1: { id: 'g2', name: 'Phiêu Lưu', slug: 'phieu-luu' },
      },
      country: {
        0: { id: 'c1', name: 'Nhật Bản', slug: 'nhat-ban' },
      },
    },
    episodes: [
      {
        server_name: 'Vietsub #1',
        server_data: [
          {
            name: 'Tập 01',
            slug: 'tap-01',
            link_m3u8: 'https://cdn1.example.com/ep1/index.m3u8',
          },
          {
            name: 'Tập 02',
            slug: 'tap-02',
            link_m3u8: 'https://cdn1.example.com/ep2/index.m3u8',
          },
        ],
      },
      {
        server_name: 'Thuyết Minh',
        server_data: [
          {
            name: 'Tập 1',
            slug: 'tap-1',
            link_m3u8: 'https://cdn2.example.com/ep1/index.m3u8',
          },
          {
            name: 'Tập 02',
            slug: 'tap-02',
            link_m3u8: '',
          },
        ],
      },
      {
        server_name: 'English Dub',
        server_data: [
          {
            name: 'Episode 1',
            slug: 'episode-1',
            link_m3u8: 'https://cdn3.example.com/ep1/index.m3u8',
          },
        ],
      },
    ],
  };

  const normalized = normalizePhimApiDetail(raw, 'https://phimimg.com');
  assert.ok(normalized);
  assert.equal(normalized.type, 'series');
  assert.equal(normalized.externalSource, 'phimapi');
  assert.equal(normalized.externalId, 'abc123');
  assert.equal(normalized.synopsis, 'Nội dung chi tiết phim.');
  assert.equal(normalized.countryCode, 'nhat-ban');
  assert.equal(normalized.posterUrl, 'https://phimimg.com/uploads/movies/hanh-trinh-poster.webp');
  assert.equal(normalized.backdropUrl, 'https://phimimg.com/uploads/movies/hanh-trinh-thumb.webp');
  assert.equal(normalized.seoMeta.episodeCurrent, 'Tập 02');
  assert.deepEqual(normalized.genres, [
    { slug: 'hanh-dong', name: 'Hành Động' },
    { slug: 'phieu-luu', name: 'Phiêu Lưu' },
  ]);

  assert.equal(normalized.episodes.length, 2);
  const ep1 = normalized.episodes[0];
  assert.equal(ep1.episodeNumber, 1);
  assert.equal(ep1.durationSeconds, 2700);
  assert.equal(ep1.mediaAssets.length, 3);
  assert.deepEqual(
    ep1.mediaAssets.map((a) => ({
      providerType: a.providerType,
      providerName: a.providerName,
      audioLanguage: a.audioLanguage,
    })),
    [
      { providerType: 'external_hls', providerName: 'Vietsub #1', audioLanguage: 'vi' },
      { providerType: 'external_hls', providerName: 'Thuyết Minh', audioLanguage: 'vi' },
      { providerType: 'external_hls', providerName: 'English Dub', audioLanguage: 'en' },
    ]
  );

  const ep2 = normalized.episodes[1];
  assert.equal(ep2.episodeNumber, 2);
  assert.equal(ep2.mediaAssets.length, 1);
});

test('normalizePhimApiDetail maps single movie type to movie and handles Full episode', () => {
  const raw = {
    status: true,
    movie: {
      _id: 'single1',
      name: 'Phim Lẻ Mẫu',
      origin_name: 'Sample Feature',
      slug: 'phim-le-mau',
      type: 'single',
      poster_url: 'https://phimimg.com/poster.webp',
      thumb_url: '',
      time: '120 phút',
      quality: '4K',
      year: 2025,
      category: [{ slug: 'chinh-kich', name: 'Chính Kịch' }],
      country: [{ slug: 'my', name: 'Mỹ' }],
    },
    episodes: [
      {
        server_name: 'Lồng Tiếng',
        server_data: [
          {
            name: 'Full',
            slug: 'full',
            link_m3u8: 'https://cdn.example.com/movie/index.m3u8',
          },
        ],
      },
    ],
  };

  const normalized = normalizePhimApiDetail(raw, 'https://phimimg.com');
  assert.equal(normalized.type, 'movie');
  assert.equal(normalized.backdropUrl, 'https://phimimg.com/poster.webp');
  assert.equal(normalized.episodes.length, 1);
  assert.equal(normalized.episodes[0].episodeNumber, 1);
  assert.equal(normalized.episodes[0].mediaAssets[0].maxResolution, '2160p');
  assert.equal(normalized.episodes[0].mediaAssets[0].audioLanguage, 'vi');
});

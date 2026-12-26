import assert from 'node:assert/strict';
import test from 'node:test';
import { MediaSourceRegistry } from './media-source-registry.js';
import { normalizeNguonCDetail } from './nguonc.adapter.js';

test('normalizeNguonCDetail normalizes NguonC movie payload into movie.* schema', () => {
  const normalized = normalizeNguonCDetail({
    status: 'success',
    movie: {
      id: 'nc-99',
      slug: 'hanh-trinh-nguonc',
      name: 'Hành Trình Nguồn C',
      original_name: 'NguonC Journey',
      year: 2025,
      description: '<p>Chi tiết <b>phim</b>.</p>',
      time: '40 phút/tập',
      quality: 'FHD',
      language: 'Vietsub',
      current_episode: 'Tập 2',
      poster_url_webp: 'https://img.nguonc.com/poster.webp',
      thumb_url_webp: 'https://img.nguonc.com/thumb.webp',
      category: {
        1: { group: { name: 'Định dạng' }, list: [{ name: 'Phim bộ' }] },
        2: { group: { name: 'Thể loại' }, list: [{ name: 'Hành động' }] },
        4: { group: { name: 'Quốc gia' }, list: [{ name: 'Hàn Quốc' }] },
      },
      episodes: [
        {
          server_name: 'Vietsub #1',
          items: [
            { name: '1', slug: 'tap-1', m3u8: 'https://cdn.nguonc.test/ep1.m3u8' },
            { name: '2', slug: 'tap-2', embed: 'https://embed.nguonc.test/ep2' },
          ],
        },
      ],
    },
  });

  assert.ok(normalized);
  assert.equal(normalized.slug, 'nc-hanh-trinh-nguonc');
  assert.equal(normalized.type, 'series');
  assert.equal(normalized.externalSource, 'nguonc');
  assert.equal(normalized.externalId, 'nc-99');
  assert.equal(normalized.countryCode, 'han-quoc');
  assert.equal(normalized.posterUrl, 'https://img.nguonc.com/thumb.webp');
  assert.equal(normalized.backdropUrl, 'https://img.nguonc.com/poster.webp');
  assert.equal(normalized.seoMeta.episodeCurrent, 'Tập 2');
  assert.equal(normalized.episodes.length, 1);
  assert.equal(normalized.episodes[0].stillUrl, 'https://img.nguonc.com/poster.webp');
  assert.equal(normalized.episodes[0].mediaAssets[0].providerType, 'external_hls');
  assert.equal(normalized.episodes[0].mediaAssets[0].audioLanguage, 'vi');
});

test('MediaSourceRegistry enables nguonc when nguoncBaseUrl is configured', () => {
  const registry = new MediaSourceRegistry({
    phimApiBaseUrl: 'https://phimapi.com',
    nguoncBaseUrl: 'https://phim.nguonc.com',
    enableInternetArchive: false,
    externalCatalogApiUrl: '',
  });
  assert.deepEqual(registry.getEnabledProviders(), ['phimapi', 'nguonc']);
});

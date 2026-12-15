import assert from 'node:assert/strict';
import test from 'node:test';
import { deterministicUuid } from './provider-utils.js';
import {
  COUNTRY_FILTER_ALIASES,
  countryMatchesFilter,
  matchesCanonicalGenre,
  mergeCanonicalGenres,
  resolveNguonCGenreSlug,
  resolvePhimApiGenreSlug,
  resolveVsmovGenreSlug,
  SUPPLEMENTAL_GENRES,
} from './taxonomy.js';

const KKPHIM_26_GENRES = [
  { slug: 'hanh-dong', name: 'Hành Động' },
  { slug: 'mien-tay', name: 'Miền Tây' },
  { slug: 'tre-em', name: 'Trẻ Em' },
  { slug: 'lich-su', name: 'Lịch Sử' },
  { slug: 'co-trang', name: 'Cổ Trang' },
  { slug: 'chien-tranh', name: 'Chiến Tranh' },
  { slug: 'vien-tuong', name: 'Viễn Tưởng' },
  { slug: 'kinh-di', name: 'Kinh Dị' },
  { slug: 'tai-lieu', name: 'Tài Liệu' },
  { slug: 'bi-an', name: 'Bí Ẩn' },
  { slug: 'phim-18', name: 'Phim 18+' },
  { slug: 'tinh-cam', name: 'Tình Cảm' },
  { slug: 'tam-ly', name: 'Tâm Lý' },
  { slug: 'the-thao', name: 'Thể Thao' },
  { slug: 'phieu-luu', name: 'Phiêu Lưu' },
  { slug: 'am-nhac', name: 'Âm Nhạc' },
  { slug: 'gia-dinh', name: 'Gia Đình' },
  { slug: 'hoc-duong', name: 'Học Đường' },
  { slug: 'hai-huoc', name: 'Hài Hước' },
  { slug: 'hinh-su', name: 'Hình Sự' },
  { slug: 'vo-thuat', name: 'Võ Thuật' },
  { slug: 'khoa-hoc', name: 'Khoa Học' },
  { slug: 'than-thoai', name: 'Thần Thoại' },
  { slug: 'chinh-kich', name: 'Chính Kịch' },
  { slug: 'kinh-dien', name: 'Kinh Điển' },
  { slug: 'phim-ngan', name: 'Phim Ngắn' },
];

test('SUPPLEMENTAL_GENRES and mergeCanonicalGenres produce 44 sorted canonical genres', () => {
  assert.equal(SUPPLEMENTAL_GENRES.length, 18);
  assert.equal(new Set(SUPPLEMENTAL_GENRES.map((g) => g.slug)).size, 18);

  const merged = mergeCanonicalGenres(KKPHIM_26_GENRES);
  assert.equal(merged.length, 44);
  assert.equal(new Set(merged.map((g) => g.slug)).size, 44);

  for (const genre of merged) {
    assert.equal(genre.id, deterministicUuid(`genre:${genre.slug}`));
  }

  for (let i = 1; i < merged.length; i += 1) {
    assert.ok(
      merged[i - 1].name.localeCompare(merged[i].name, 'vi') <= 0,
      `Expected ${merged[i - 1].name} <= ${merged[i].name}`
    );
  }

  const deduped = mergeCanonicalGenres([
    ...KKPHIM_26_GENRES,
    { slug: 'hoat-hinh', name: 'Hoạt Hình' },
    { slug: 'tv-shows', name: 'TV Shows' },
  ]);
  assert.equal(deduped.length, 44);

  assert.equal(mergeCanonicalGenres([]).length, 18);
});

test('resolvePhimApiGenreSlug handles direct, aliased, and unsupported slugs', () => {
  assert.equal(resolvePhimApiGenreSlug('hanh-dong'), 'hanh-dong');
  assert.equal(resolvePhimApiGenreSlug('hoat-hinh'), 'hoat-hinh');
  assert.equal(resolvePhimApiGenreSlug('gia-tuong'), 'gia-tuong');
  assert.equal(resolvePhimApiGenreSlug('tv-shows'), 'tv-shows');

  assert.equal(resolvePhimApiGenreSlug('giat-gan'), 'hinh-su');
  assert.equal(resolvePhimApiGenreSlug('khoa-hoc-vien-tuong'), 'vien-tuong');
  assert.equal(resolvePhimApiGenreSlug('toi-pham'), 'hinh-su');
  assert.equal(resolvePhimApiGenreSlug('lang-man'), 'tinh-cam');
  assert.equal(resolvePhimApiGenreSlug('kiem-hiep'), 'vo-thuat');
  assert.equal(resolvePhimApiGenreSlug('tien-hiep'), 'co-trang');
  assert.equal(resolvePhimApiGenreSlug('thanh-xuan'), 'hoc-duong');
  assert.equal(resolvePhimApiGenreSlug('truyen-hinh-thuc-te'), 'tv-shows');
  assert.equal(resolvePhimApiGenreSlug('xa-hoi-den'), 'hinh-su');
  assert.equal(resolvePhimApiGenreSlug('vu-tru-khoa-hoc'), 'khoa-hoc');

  for (const unsupported of ['phim-ai', 'phim-doc-lap', 'tra-thu', 'lgbt', 'tieu-thuyet-chuyen-the', '']) {
    assert.equal(resolvePhimApiGenreSlug(unsupported), null);
  }
});

test('resolveNguonCGenreSlug handles direct, single-hop aliased, and unsupported slugs', () => {
  for (const direct of [
    'hanh-dong',
    'phieu-luu',
    'hoat-hinh',
    'gia-tuong',
    'bi-an',
    'chien-tranh',
    'chinh-kich',
    'co-trang',
    'gia-dinh',
    'hinh-su',
    'kinh-di',
    'tai-lieu',
    'tam-ly',
    'tinh-cam',
    'mien-tay',
    'phim-18',
    'tre-em',
    'lich-su',
    'tv-shows',
  ]) {
    assert.equal(resolveNguonCGenreSlug(direct), direct);
  }

  assert.equal(resolveNguonCGenreSlug('hai-huoc'), 'phim-hai');
  assert.equal(resolveNguonCGenreSlug('am-nhac'), 'phim-nhac');
  assert.equal(resolveNguonCGenreSlug('khoa-hoc'), 'khoa-hoc-vien-tuong');
  assert.equal(resolveNguonCGenreSlug('vien-tuong'), 'khoa-hoc-vien-tuong');
  assert.equal(resolveNguonCGenreSlug('giat-gan'), 'gay-can');
  assert.equal(resolveNguonCGenreSlug('toi-pham'), 'hinh-su');
  assert.equal(resolveNguonCGenreSlug('truyen-hinh-thuc-te'), 'tv-shows');
  assert.equal(resolveNguonCGenreSlug('thieu-nhi'), 'tre-em');
  assert.equal(resolveNguonCGenreSlug('kiem-hiep'), 'vo-thuat');
  assert.equal(resolveNguonCGenreSlug('vo-thuat'), 'hanh-dong');
  assert.equal(resolveNguonCGenreSlug('tien-hiep'), 'co-trang');
  assert.equal(resolveNguonCGenreSlug('thanh-xuan'), 'hoc-duong');
  assert.equal(resolveNguonCGenreSlug('hoc-duong'), 'chinh-kich');
  assert.equal(resolveNguonCGenreSlug('xa-hoi-den'), 'hinh-su');
  assert.equal(resolveNguonCGenreSlug('lang-man'), 'tinh-cam');
  assert.equal(resolveNguonCGenreSlug('than-thoai'), 'gia-tuong');
  assert.equal(resolveNguonCGenreSlug('kinh-dien'), 'tam-ly');
  assert.equal(resolveNguonCGenreSlug('phim-ngan'), 'tai-lieu');
  assert.equal(resolveNguonCGenreSlug('the-thao'), 'hanh-dong');

  for (const unsupported of [
    'phim-ai',
    'phim-doc-lap',
    'vu-tru-khoa-hoc',
    'tra-thu',
    'lgbt',
    'tieu-thuyet-chuyen-the',
  ]) {
    assert.equal(resolveNguonCGenreSlug(unsupported), null);
  }
});

test('resolveVsmovGenreSlug handles supported, aliased, and unsupported slugs', () => {
  for (const direct of [
    'action-adventure',
    'chinh-tri-chien-tranh',
    'giat-gan',
    'hon-nhan',
    'lang-man',
    'lgbt',
    'thuong-truong',
    'tieu-thuyet-chuyen-the',
    'tinh-ban',
    'tra-thu',
    'xa-hoi-den',
  ]) {
    assert.equal(resolveVsmovGenreSlug(direct), direct);
  }

  assert.equal(resolveVsmovGenreSlug('hai-huoc'), 'hai');
  assert.equal(resolveVsmovGenreSlug('am-nhac'), 'phim-nhac');
  assert.equal(resolveVsmovGenreSlug('tinh-cam'), 'lang-man');
  assert.equal(resolveVsmovGenreSlug('tre-em'), 'thieu-nhi');
  assert.equal(resolveVsmovGenreSlug('khoa-hoc'), 'khoa-hoc-vien-tuong');
  assert.equal(resolveVsmovGenreSlug('than-thoai'), 'gia-tuong');

  for (const unsupported of [
    'phim-ai',
    'phim-doc-lap',
    'vu-tru-khoa-hoc',
    'phim-18',
    'phim-ngan',
    'mien-tay',
    'the-thao',
    'kinh-dien',
    'lich-su',
    'tai-lieu',
    'tam-ly',
    'tv-shows',
  ]) {
    assert.equal(resolveVsmovGenreSlug(unsupported), null);
  }
});

test('matchesCanonicalGenre connects equivalence groups and rejects empty or mismatched genres', () => {
  assert.equal(matchesCanonicalGenre([], ''), true);
  assert.equal(matchesCanonicalGenre([], 'hanh-dong'), false);
  assert.equal(matchesCanonicalGenre([{ slug: 'phim-hai' }], 'hai-huoc'), true);
  assert.equal(matchesCanonicalGenre([{ slug: 'hai' }], 'hai-huoc'), true);
  assert.equal(matchesCanonicalGenre([{ slug: 'phim-nhac' }], 'am-nhac'), true);
  assert.equal(matchesCanonicalGenre([{ slug: 'lang-man' }], 'tinh-cam'), true);
  assert.equal(matchesCanonicalGenre([{ slug: 'toi-pham' }], 'hinh-su'), true);
  assert.equal(matchesCanonicalGenre([{ slug: 'xa-hoi-den' }], 'hinh-su'), true);
  assert.equal(matchesCanonicalGenre([{ slug: 'gay-can' }], 'giat-gan'), true);
  assert.equal(matchesCanonicalGenre([{ slug: 'co-dien' }], 'kinh-dien'), true);
  assert.equal(matchesCanonicalGenre([{ slug: 'thieu-nhi' }], 'tre-em'), true);
  assert.equal(matchesCanonicalGenre([{ slug: 'khoa-hoc-vien-tuong' }], 'vien-tuong'), true);
  assert.equal(matchesCanonicalGenre([{ slug: 'khoa-hoc' }], 'khoa-hoc-vien-tuong'), true);
  assert.equal(matchesCanonicalGenre([{ slug: 'kiem-hiep' }], 'vo-thuat'), true);
  assert.equal(matchesCanonicalGenre([{ slug: 'tien-hiep' }], 'co-trang'), true);
  assert.equal(matchesCanonicalGenre([{ slug: 'thanh-xuan' }], 'hoc-duong'), true);
  assert.equal(matchesCanonicalGenre([{ slug: 'truyen-hinh-thuc-te' }], 'tv-shows'), true);
  assert.equal(matchesCanonicalGenre([{ slug: 'than-thoai' }], 'gia-tuong'), true);
  assert.equal(matchesCanonicalGenre([{ slug: 'vien-tuong' }], 'vu-tru-khoa-hoc'), false);
});

test('COUNTRY_FILTER_ALIASES and countryMatchesFilter map ISO-2 and VN slugs accurately', () => {
  assert.equal(Object.keys(COUNTRY_FILTER_ALIASES).length, 20);
  assert.equal(countryMatchesFilter('us', 'au-my'), true);
  assert.equal(countryMatchesFilter('my', 'us'), true);
  assert.equal(countryMatchesFilter('gb', 'uk'), true);
  assert.equal(countryMatchesFilter('anh', 'gb'), true);
  assert.equal(countryMatchesFilter('vn', 'viet-nam'), true);
  assert.equal(countryMatchesFilter('cn', 'trung-quoc'), true);
  assert.equal(countryMatchesFilter('kr', 'han-quoc'), true);
  assert.equal(countryMatchesFilter('jp', 'nhat-ban'), true);
  assert.equal(countryMatchesFilter('fr', 'phap'), true);
  assert.equal(countryMatchesFilter('de', 'duc'), true);
  assert.equal(countryMatchesFilter('th', 'thai-lan'), true);
  assert.equal(countryMatchesFilter('in', 'an-do'), true);
  assert.equal(countryMatchesFilter('tw', 'dai-loan'), true);
  assert.equal(countryMatchesFilter('hk', 'hong-kong'), true);
  assert.equal(countryMatchesFilter('ca', 'canada'), true);
  assert.equal(countryMatchesFilter('au', 'uc'), true);
  assert.equal(countryMatchesFilter('es', 'tay-ban-nha'), true);
  assert.equal(countryMatchesFilter('it', 'y'), true);
  assert.equal(countryMatchesFilter('ru', 'nga'), true);
  assert.equal(countryMatchesFilter('nl', 'ha-lan'), true);
  assert.equal(countryMatchesFilter('vn', 'han-quoc'), false);
});

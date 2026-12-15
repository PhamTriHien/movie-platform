import { deterministicUuid } from './provider-utils.js';

const CANONICAL_GENRE_NAMES = {
  'hanh-dong': 'Hành Động',
  'phieu-luu': 'Phiêu Lưu',
  'bi-an': 'Bí Ẩn',
  'chien-tranh': 'Chiến Tranh',
  'chinh-kich': 'Chính Kịch',
  'co-trang': 'Cổ Trang',
  'gia-dinh': 'Gia Đình',
  'hinh-su': 'Hình Sự',
  'kinh-di': 'Kinh Dị',
  'tai-lieu': 'Tài Liệu',
  'tam-ly': 'Tâm Lý',
  'tinh-cam': 'Tình Cảm',
  'mien-tay': 'Miền Tây',
  'phim-18': 'Phim 18+',
  'tre-em': 'Trẻ Em',
  'lich-su': 'Lịch Sử',
  'hai-huoc': 'Hài Hước',
  'am-nhac': 'Âm Nhạc',
  'khoa-hoc': 'Khoa Học',
  'vien-tuong': 'Viễn Tưởng',
  'vo-thuat': 'Võ Thuật',
  'hoc-duong': 'Học Đường',
  'than-thoai': 'Thần Thoại',
  'kinh-dien': 'Kinh Điển',
  'phim-ngan': 'Phim Ngắn',
  'the-thao': 'Thể Thao',
  'hoat-hinh': 'Hoạt Hình',
  'gia-tuong': 'Giả Tưởng',
  'giat-gan': 'Giật Gân',
  'khoa-hoc-vien-tuong': 'Khoa Học Viễn Tưởng',
  'toi-pham': 'Tội Phạm',
  'lang-man': 'Lãng Mạn',
  'kiem-hiep': 'Kiếm Hiệp',
  'tien-hiep': 'Tiên Hiệp',
  'thanh-xuan': 'Thanh Xuân',
  'truyen-hinh-thuc-te': 'Truyền Hình Thực Tế',
  'tv-shows': 'TV Shows',
  'tra-thu': 'Trả Thù',
  'xa-hoi-den': 'Xã Hội Đen',
  lgbt: 'LGBT',
  'tieu-thuyet-chuyen-the': 'Chuyển Thể',
  'phim-ai': 'Phim AI',
  'phim-doc-lap': 'Phim Độc Lập',
  'vu-tru-khoa-hoc': 'Vũ Trụ & Khám Phá',
};

const SUPPLEMENTAL_GENRE_SPECS = [
  ['hoat-hinh', 'Hoạt Hình'],
  ['gia-tuong', 'Giả Tưởng'],
  ['giat-gan', 'Giật Gân'],
  ['khoa-hoc-vien-tuong', 'Khoa Học Viễn Tưởng'],
  ['toi-pham', 'Tội Phạm'],
  ['lang-man', 'Lãng Mạn'],
  ['kiem-hiep', 'Kiếm Hiệp'],
  ['tien-hiep', 'Tiên Hiệp'],
  ['thanh-xuan', 'Thanh Xuân'],
  ['truyen-hinh-thuc-te', 'Truyền Hình Thực Tế'],
  ['tv-shows', 'TV Shows'],
  ['tra-thu', 'Trả Thù'],
  ['xa-hoi-den', 'Xã Hội Đen'],
  ['lgbt', 'LGBT'],
  ['tieu-thuyet-chuyen-the', 'Chuyển Thể'],
  ['phim-ai', 'Phim AI'],
  ['phim-doc-lap', 'Phim Độc Lập'],
  ['vu-tru-khoa-hoc', 'Vũ Trụ & Khám Phá'],
];

export const SUPPLEMENTAL_GENRES = SUPPLEMENTAL_GENRE_SPECS.map(([slug, name]) => ({
  id: deterministicUuid(`genre:${slug}`),
  slug,
  name,
}));

export function toCanonicalGenreObjects(slugs) {
  const seen = new Set();
  const out = [];
  for (const rawSlug of Array.isArray(slugs) ? slugs : []) {
    const slug = typeof rawSlug === 'string' ? rawSlug.trim().toLowerCase() : '';
    if (!slug || seen.has(slug)) {
      continue;
    }
    seen.add(slug);
    out.push({
      id: deterministicUuid(`genre:${slug}`),
      slug,
      name: CANONICAL_GENRE_NAMES[slug] || slug,
    });
  }
  return out;
}

export function mergeCanonicalGenres(primaryGenres) {
  const bySlug = new Map();
  for (const entry of Array.isArray(primaryGenres) ? primaryGenres : []) {
    const slug = typeof entry?.slug === 'string' ? entry.slug.trim().toLowerCase() : '';
    const name = typeof entry?.name === 'string' ? entry.name.trim() : '';
    if (!slug || !name || bySlug.has(slug)) {
      continue;
    }
    bySlug.set(slug, {
      id: deterministicUuid(`genre:${slug}`),
      slug,
      name,
    });
  }

  for (const genre of SUPPLEMENTAL_GENRES) {
    if (!bySlug.has(genre.slug)) {
      bySlug.set(genre.slug, {
        id: deterministicUuid(`genre:${genre.slug}`),
        slug: genre.slug,
        name: genre.name,
      });
    }
  }

  return Array.from(bySlug.values()).sort((a, b) => a.name.localeCompare(b.name, 'vi'));
}

const PHIMAPI_DIRECT_SLUGS = new Set([
  'hanh-dong',
  'phieu-luu',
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
  'hai-huoc',
  'am-nhac',
  'khoa-hoc',
  'vien-tuong',
  'vo-thuat',
  'hoc-duong',
  'than-thoai',
  'kinh-dien',
  'phim-ngan',
  'the-thao',
  'hoat-hinh',
  'gia-tuong',
  'tv-shows',
]);

const PHIMAPI_GENRE_ALIASES = {
  'giat-gan': 'hinh-su',
  'khoa-hoc-vien-tuong': 'vien-tuong',
  'toi-pham': 'hinh-su',
  'lang-man': 'tinh-cam',
  'kiem-hiep': 'vo-thuat',
  'tien-hiep': 'co-trang',
  'thanh-xuan': 'hoc-duong',
  'truyen-hinh-thuc-te': 'tv-shows',
  'xa-hoi-den': 'hinh-su',
  'vu-tru-khoa-hoc': 'khoa-hoc',
};

const PHIMAPI_UNSUPPORTED_SLUGS = new Set([
  'phim-ai',
  'phim-doc-lap',
  'tra-thu',
  'lgbt',
  'tieu-thuyet-chuyen-the',
]);

export function resolvePhimApiGenreSlug(slug) {
  const clean = typeof slug === 'string' ? slug.trim().toLowerCase() : '';
  if (!clean || PHIMAPI_UNSUPPORTED_SLUGS.has(clean)) {
    return null;
  }
  if (Object.hasOwn(PHIMAPI_GENRE_ALIASES, clean)) {
    return PHIMAPI_GENRE_ALIASES[clean];
  }
  return PHIMAPI_DIRECT_SLUGS.has(clean) ? clean : null;
}

const NGUONC_DIRECT_SLUGS = new Set([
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
  'khoa-hoc-vien-tuong',
  'phim-hai',
  'phim-nhac',
  'gay-can',
]);

const NGUONC_GENRE_ALIASES = {
  'hai-huoc': 'phim-hai',
  'am-nhac': 'phim-nhac',
  'khoa-hoc': 'khoa-hoc-vien-tuong',
  'vien-tuong': 'khoa-hoc-vien-tuong',
  'giat-gan': 'gay-can',
  'toi-pham': 'hinh-su',
  'truyen-hinh-thuc-te': 'tv-shows',
  'thieu-nhi': 'tre-em',
  'kiem-hiep': 'vo-thuat',
  'tien-hiep': 'co-trang',
  'thanh-xuan': 'hoc-duong',
  'xa-hoi-den': 'hinh-su',
  'lang-man': 'tinh-cam',
  'vo-thuat': 'hanh-dong',
  'hoc-duong': 'chinh-kich',
  'than-thoai': 'gia-tuong',
  'kinh-dien': 'tam-ly',
  'phim-ngan': 'tai-lieu',
  'the-thao': 'hanh-dong',
};

const NGUONC_UNSUPPORTED_SLUGS = new Set([
  'phim-ai',
  'phim-doc-lap',
  'vu-tru-khoa-hoc',
  'tra-thu',
  'lgbt',
  'tieu-thuyet-chuyen-the',
]);

export function resolveNguonCGenreSlug(slug) {
  const clean = typeof slug === 'string' ? slug.trim().toLowerCase() : '';
  if (!clean || NGUONC_UNSUPPORTED_SLUGS.has(clean)) {
    return null;
  }
  if (Object.hasOwn(NGUONC_GENRE_ALIASES, clean)) {
    return NGUONC_GENRE_ALIASES[clean];
  }
  return NGUONC_DIRECT_SLUGS.has(clean) ? clean : null;
}

const VSMOV_DIRECT_SLUGS = new Set([
  'action-adventure',
  'bi-an',
  'chien-tranh',
  'chinh-kich',
  'chinh-tri-chien-tranh',
  'co-trang',
  'gia-dinh',
  'gia-tuong',
  'giat-gan',
  'hai',
  'hanh-dong',
  'hinh-su',
  'hoat-hinh',
  'hoc-duong',
  'hon-nhan',
  'khoa-hoc-vien-tuong',
  'kiem-hiep',
  'kinh-di',
  'lang-man',
  'lgbt',
  'phieu-luu',
  'phim-nhac',
  'thanh-xuan',
  'thieu-nhi',
  'thuong-truong',
  'tien-hiep',
  'tieu-thuyet-chuyen-the',
  'tinh-ban',
  'toi-pham',
  'tra-thu',
  'truyen-hinh-thuc-te',
  'vien-tuong',
  'vo-thuat',
  'xa-hoi-den',
]);

const VSMOV_GENRE_ALIASES = {
  'hai-huoc': 'hai',
  'am-nhac': 'phim-nhac',
  'tinh-cam': 'lang-man',
  'tre-em': 'thieu-nhi',
  'khoa-hoc': 'khoa-hoc-vien-tuong',
  'than-thoai': 'gia-tuong',
};

const VSMOV_UNSUPPORTED_SLUGS = new Set([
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
]);

export function resolveVsmovGenreSlug(slug) {
  const clean = typeof slug === 'string' ? slug.trim().toLowerCase() : '';
  if (!clean || VSMOV_UNSUPPORTED_SLUGS.has(clean)) {
    return null;
  }
  if (Object.hasOwn(VSMOV_GENRE_ALIASES, clean)) {
    return VSMOV_GENRE_ALIASES[clean];
  }
  return VSMOV_DIRECT_SLUGS.has(clean) ? clean : null;
}

const GENRE_EQUIVALENCE_GROUPS = [
  ['hai-huoc', 'phim-hai', 'hai'],
  ['am-nhac', 'phim-nhac'],
  ['tinh-cam', 'lang-man'],
  ['hinh-su', 'toi-pham', 'xa-hoi-den'],
  ['giat-gan', 'gay-can'],
  ['kinh-dien', 'co-dien'],
  ['tre-em', 'thieu-nhi'],
  ['vien-tuong', 'khoa-hoc', 'khoa-hoc-vien-tuong'],
  ['vo-thuat', 'kiem-hiep'],
  ['co-trang', 'tien-hiep'],
  ['hoc-duong', 'thanh-xuan'],
  ['tv-shows', 'truyen-hinh-thuc-te'],
  ['gia-tuong', 'than-thoai'],
];

const GENRE_EQUIVALENCE_MAP = new Map();
for (const group of GENRE_EQUIVALENCE_GROUPS) {
  const groupSet = new Set(group);
  for (const slug of group) {
    GENRE_EQUIVALENCE_MAP.set(slug, groupSet);
  }
}

export function matchesCanonicalGenre(itemGenres, requestedGenre) {
  const req = typeof requestedGenre === 'string' ? requestedGenre.trim().toLowerCase() : '';
  if (!req) {
    return true;
  }
  if (!Array.isArray(itemGenres) || itemGenres.length === 0) {
    return false;
  }

  const equivSet = GENRE_EQUIVALENCE_MAP.get(req);
  for (const entry of itemGenres) {
    const rawSlug = typeof entry === 'string' ? entry : entry?.slug;
    const itemSlug = typeof rawSlug === 'string' ? rawSlug.trim().toLowerCase() : '';
    if (!itemSlug) {
      continue;
    }
    if (itemSlug === req || (equivSet && equivSet.has(itemSlug))) {
      return true;
    }
  }
  return false;
}

export const COUNTRY_FILTER_ALIASES = {
  'au-my': 'my',
  us: 'my',
  uk: 'anh',
  gb: 'anh',
  vn: 'viet-nam',
  cn: 'trung-quoc',
  kr: 'han-quoc',
  jp: 'nhat-ban',
  fr: 'phap',
  de: 'duc',
  th: 'thai-lan',
  in: 'an-do',
  tw: 'dai-loan',
  hk: 'hong-kong',
  ca: 'canada',
  au: 'uc',
  es: 'tay-ban-nha',
  it: 'y',
  ru: 'nga',
  nl: 'ha-lan',
};

export function countryMatchesFilter(itemCountryCode, requestedCountry) {
  if (!itemCountryCode || !requestedCountry) {
    return true;
  }
  const itemLower = String(itemCountryCode).trim().toLowerCase();
  const reqLower = String(requestedCountry).trim().toLowerCase();
  if (itemLower === reqLower) {
    return true;
  }
  const normItem = COUNTRY_FILTER_ALIASES[itemLower] || itemLower;
  const normReq = COUNTRY_FILTER_ALIASES[reqLower] || reqLower;
  return normItem === normReq;
}

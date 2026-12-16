import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import {
  createBoundedMap,
  createTtlCache,
  deterministicUuid,
  fetchSafeJson,
  formatReleaseLabel,
  isValidHttpUrl,
  normalizeSynopsis,
  slugifyVi,
  toArray,
} from './provider-utils.js';
import { toCanonicalGenreObjects } from './taxonomy.js';

const LIST_CACHE_TTL_MS = 5 * 60 * 1000;
const DETAIL_CACHE_TTL_MS = 5 * 60 * 1000;
const VIDEO_ID_RE = /^[a-z0-9]{5,12}$/i;
const DM_FIELDS =
  'id,title,duration,thumbnail_720_url,thumbnail_1080_url,embed_url,created_time,description,views_total,language,country,tags,owner.screenname';

const responseCache = createTtlCache(800);
const episodeIndex = createBoundedMap(2500);

export const DAILYMOTION_CHANNEL_SOURCES = [
  { key: 'dm_phimle', username: 'phimle.dailymotion', label: 'Phim Lẻ Việt · DM' },
  { key: 'dm_vtc', username: 'VTCphim', label: 'VTC Phim · DM' },
  { key: 'dm_thaophim', username: 'thaophimthai', label: 'Phim Thái Vietsub · DM' },
  { key: 'dm_roses', username: 'rosesmedia', label: 'Roses Media Phim · DM' },
  { key: 'dm_yumi', username: 'yumi-anime21', label: 'Yumi Anime · DM' },
  { key: 'dm_lakorn', username: 'daravuthy2022', label: 'Thai Lakorn · DM' },
  { key: 'dm_shortdrama', username: 'shortdramax', label: 'Short DraMax · DM' },
  { key: 'dm_classic', username: 'Classic.cinema', label: 'Classic Cinema · DM' },
  { key: 'dm_hollywood', username: 'gangstawhitewind--', label: 'Hollywood Action · DM' },
  { key: 'dm_fullfilms', username: 'fullfilms', label: 'Full Films · DM' },
  { key: 'dm_horror', username: 'horrormovies', label: 'Horror Movies · DM' },
  { key: 'dm_filmow', username: 'filmow', label: 'Filmow Cinema · DM' },
  { key: 'dm_french', username: 'Entertainment09', label: 'French Cinema · DM' },
  { key: 'dm_dreamland', username: 'DreamlandMoviez', label: 'Dreamland Movies · DM' },
  { key: 'dm_bollywood', username: 'HindiBollywoodMoviesFree', label: 'Bollywood Free · DM' },
  { key: 'dm_southin', username: 'Sauthindianmovies', label: 'South Indian Movies · DM' },
  { key: 'dm_movexpress', username: 'blackC', label: 'Movie Express · DM' },
  { key: 'dm_hindihd', username: 'JaylaNielsen', label: 'Hindi Cinema · DM' },
  { key: 'dm_movedrama', username: 'Movedrama', label: 'Asia Drama · DM' },
  { key: 'dm_kshow', username: 'DasomUpdatestwt', label: 'Korean Shows · DM' },
  { key: 'dm_dwdoc', username: 'DW_English', label: 'DW Documentary · DM' },
  { key: 'dm_nature', username: 'gamzegul9766', label: 'Nature Docs · DM' },
  { key: 'dm_yoruba', username: 'Yorubahood', label: 'Nollywood Cinema · DM' },
  { key: 'dm_african', username: 'betsey-mosuan', label: 'African Cinema · DM' },
  { key: 'dm_cartoons', username: 'khmersokheang', label: 'Kids Cartoons · DM' },
  { key: 'dm_mangos', username: 'sardarahsan', label: 'South Asia Cinema · DM' },
  {
    key: 'dm_bphim',
    username: 'bphimb',
    label: 'B Phim Hoa Ngữ Vietsub · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['chinh-kich', 'tinh-cam'],
  },
  {
    key: 'dm_kiemhiep',
    username: 'mrtuanphuong',
    label: 'Kiếm Hiệp Kim Dung · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['kiem-hiep', 'vo-thuat', 'co-trang'],
  },
  {
    key: 'dm_cdrama_sub',
    username: 'chinese-series-subbed',
    label: 'C-Drama Multi-Sub · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['tinh-cam', 'chinh-kich'],
  },
  {
    key: 'dm_echodrama',
    username: 'EchoSquareDrama',
    label: 'Echo C-Drama · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['tinh-cam', 'chinh-kich'],
  },
  {
    key: 'dm_mymood_cdrama',
    username: 'MyMoodTV',
    label: 'MyMood C-Drama · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['tinh-cam', 'hanh-dong'],
  },
  {
    key: 'dm_cotrang_vn',
    username: 'becohoathoa',
    label: 'Cổ Trang Trung Quốc · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['co-trang', 'tinh-cam'],
  },
  {
    key: 'dm_tamquoc',
    username: 'duykhuongmedia',
    label: 'Phim Bộ Trung Quốc LT · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['lich-su', 'co-trang'],
  },
  {
    key: 'dm_phimbo_vn',
    username: 'phimbodangcapvietsub',
    label: 'Phim Bộ Hoa Ngữ Vietsub · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['chinh-kich', 'tinh-cam'],
  },
  {
    key: 'dm_history_cn',
    username: 'historyworld',
    label: 'Lịch Sử Trung Hoa · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['lich-su', 'chien-tranh'],
  },
  {
    key: 'dm_donghua3d',
    username: 'a2zflix',
    label: 'Hoạt Hình 3D Trung Quốc · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['hoat-hinh', 'tien-hiep'],
  },
  {
    key: 'dm_thuyhu',
    username: 'dacsanbinhdinhonline',
    label: 'Kinh Điển Trung Hoa · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['co-trang', 'vo-thuat'],
  },
  {
    key: 'dm_baothanhthien',
    username: 'phimA-Z',
    label: 'Cổ Trang Thuyết Minh · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['co-trang', 'bi-an'],
  },
  {
    key: 'dm_hk_popcorn',
    username: 'globalhkjeunesse',
    label: 'Điện Ảnh Hồng Kông · DM',
    countryCode: 'hong-kong',
    countryName: 'Hồng Kông',
    genres: ['hai-huoc', 'hanh-dong', 'kinh-dien'],
  },
  {
    key: 'dm_hk_cinema',
    username: 'jsw.realm',
    label: 'Hành Động Hồng Kông · DM',
    countryCode: 'hong-kong',
    countryName: 'Hồng Kông',
    genres: ['hanh-dong', 'hinh-su'],
  },
  {
    key: 'dm_cdramalife',
    username: 'wattahdrama',
    label: 'C-Drama Full HD · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['tinh-cam', 'chinh-kich'],
  },
  {
    key: 'dm_canyondrama',
    username: 'CanyonTowerDrama',
    label: 'Canyon Phim Ngắn TQ · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['phim-ngan', 'tinh-cam'],
  },
  {
    key: 'dm_quickshort',
    username: 'QuickShort',
    label: 'QuickShort Phim Ngắn TQ · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['phim-ngan', 'tinh-cam'],
  },
  {
    key: 'dm_reelshort',
    username: 'reelshort-drama-shorts',
    label: 'ReelShort Trung Quốc · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['phim-ngan', 'chinh-kich'],
  },
  {
    key: 'dm_amberdrama',
    username: 'AmberCinemaCadenza',
    label: 'Amber Phim Ngắn TQ · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['phim-ngan', 'tinh-cam'],
  },
  {
    key: 'dm_jenashort',
    username: 'jenasubphimngan',
    label: 'Phim Ngắn Hoa Ngữ Vietsub · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['phim-ngan', 'tinh-cam'],
  },
  {
    key: 'dm_hpmedia',
    username: 'HP-Media',
    label: 'HP Media Phim Việt · DM',
    countryCode: 'viet-nam',
    countryName: 'Việt Nam',
    genres: ['chinh-kich', 'gia-dinh'],
  },
  {
    key: 'dm_hdcmedia',
    username: 'hdcmedia',
    label: 'HDC Media Phim Việt · DM',
    countryCode: 'viet-nam',
    countryName: 'Việt Nam',
    genres: ['chinh-kich', 'hinh-su'],
  },
  {
    key: 'dm_thp3',
    username: 'Tonghopphim3',
    label: 'Tổng Hợp Phim Việt 3 · DM',
    countryCode: 'viet-nam',
    countryName: 'Việt Nam',
    genres: ['chinh-kich', 'tinh-cam'],
  },
  {
    key: 'dm_thp1',
    username: 'Tonghopphim1',
    label: 'Tổng Hợp Phim Việt 1 · DM',
    countryCode: 'viet-nam',
    countryName: 'Việt Nam',
    genres: ['chinh-kich'],
  },
  {
    key: 'dm_thp4',
    username: 'Tonghopphim4',
    label: 'Tổng Hợp Phim Việt 4 · DM',
    countryCode: 'viet-nam',
    countryName: 'Việt Nam',
    genres: ['chinh-kich', 'kinh-di'],
  },
  {
    key: 'dm_mpnt',
    username: 'mpnt2612',
    label: 'Phim Truyền Hình VTV · DM',
    countryCode: 'viet-nam',
    countryName: 'Việt Nam',
    genres: ['chinh-kich', 'gia-dinh'],
  },
  {
    key: 'dm_2mphim',
    username: 'nhahang0505',
    label: '2M Phim Việt & Á · DM',
    countryCode: 'viet-nam',
    countryName: 'Việt Nam',
    genres: ['chinh-kich', 'tinh-cam'],
  },
  {
    key: 'dm_phimhay_vn',
    username: 'phimhay101911',
    label: 'Phim Rạp Thuyết Minh · DM',
    countryCode: 'viet-nam',
    countryName: 'Việt Nam',
    genres: ['chinh-kich', 'hanh-dong'],
  },
  {
    key: 'dm_motchill',
    username: 'motchilltvco',
    label: 'MotChill Phim Bộ · DM',
    countryCode: 'viet-nam',
    countryName: 'Việt Nam',
    genres: ['chinh-kich', 'tinh-cam'],
  },
  {
    key: 'dm_vnmovies',
    username: 'vietnammovies',
    label: 'Phim Chiếu Rạp Việt · DM',
    countryCode: 'viet-nam',
    countryName: 'Việt Nam',
    genres: ['chinh-kich', 'tam-ly'],
  },
  {
    key: 'dm_ptvh',
    username: 'PhimTruyenHinhViet',
    label: 'Phim Truyền Hình Việt · DM',
    countryCode: 'viet-nam',
    countryName: 'Việt Nam',
    genres: ['chinh-kich'],
  },
  {
    key: 'dm_thvl',
    username: 'THVLPhim',
    label: 'THVL Phim Miền Tây · DM',
    countryCode: 'viet-nam',
    countryName: 'Việt Nam',
    genres: ['chinh-kich', 'gia-dinh'],
  },
  {
    key: 'dm_tuti',
    username: 'tutihealth',
    label: 'K-Drama Vietsub · DM',
    countryCode: 'han-quoc',
    countryName: 'Hàn Quốc',
    genres: ['tinh-cam', 'co-trang'],
  },
  {
    key: 'dm_siroco',
    username: 'siroco93',
    label: 'Phim Bộ Đài Loan Lồng Tiếng · DM',
    countryCode: 'dai-loan',
    countryName: 'Đài Loan',
    genres: ['chinh-kich', 'gia-dinh'],
  },
  {
    key: 'dm_chaua79',
    username: 'PhimHayChauA79',
    label: 'Phim Hay Châu Á · DM',
    countryCode: 'han-quoc',
    countryName: 'Hàn Quốc',
    genres: ['chinh-kich', 'tinh-cam'],
  },
  {
    key: 'dm_dongphim24',
    username: 'dongphim24',
    label: 'Động Phim Ngôn Tình · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['tinh-cam', 'lang-man'],
  },
  {
    key: 'dm_cayphimbo',
    username: 'cayphimbo',
    label: 'Cày Phim Bộ Châu Á · DM',
    countryCode: 'han-quoc',
    countryName: 'Hàn Quốc',
    genres: ['tinh-cam', 'chinh-kich'],
  },
  {
    key: 'dm_sieuthiphim',
    username: 'Sieuthiphimhay',
    label: 'Siêu Thị Phim Bộ · DM',
    countryCode: 'han-quoc',
    countryName: 'Hàn Quốc',
    genres: ['tinh-cam', 'chinh-kich'],
  },
  {
    key: 'dm_caticekr',
    username: 'caticekorean',
    label: 'Cat Ice K-Drama · DM',
    countryCode: 'han-quoc',
    countryName: 'Hàn Quốc',
    genres: ['tinh-cam', 'chinh-kich'],
  },
  {
    key: 'dm_duyenkiep',
    username: 'DuyenKiep',
    label: 'K-Drama VTV Thuyết Minh · DM',
    countryCode: 'han-quoc',
    countryName: 'Hàn Quốc',
    genres: ['chinh-kich', 'hanh-dong'],
  },
  {
    key: 'dm_kiemphim',
    username: 'Kiemphimhay',
    label: 'Kiếm Phim Thái Lồng Tiếng · DM',
    countryCode: 'thai-lan',
    countryName: 'Thái Lan',
    genres: ['tinh-cam', 'chinh-kich'],
  },
  {
    key: 'dm_nocnhathai',
    username: 'nocnhaphimthai',
    label: 'Nóc Nhà Phim Thái · DM',
    countryCode: 'thai-lan',
    countryName: 'Thái Lan',
    genres: ['tinh-cam', 'chinh-kich'],
  },
  {
    key: 'dm_topphimthai',
    username: 'topphimthai',
    label: 'Top Phim Thái · DM',
    countryCode: 'thai-lan',
    countryName: 'Thái Lan',
    genres: ['hai-huoc', 'tinh-cam'],
  },
  {
    key: 'dm_thai2022',
    username: 'phimthailan2022',
    label: 'Phim Thái Tuyển Chọn · DM',
    countryCode: 'thai-lan',
    countryName: 'Thái Lan',
    genres: ['tinh-cam', 'chinh-kich'],
  },
  {
    key: 'dm_trungkien',
    username: 'trungkienkd2024',
    label: 'Anime Nhật Vietsub · DM',
    countryCode: 'nhat-ban',
    countryName: 'Nhật Bản',
    genres: ['hoat-hinh'],
  },
  {
    key: 'dm_jplive',
    username: 'VietsubKorean',
    label: 'J-Drama & Live Action · DM',
    countryCode: 'nhat-ban',
    countryName: 'Nhật Bản',
    genres: ['chinh-kich', 'hoc-duong'],
  },
  {
    key: 'dm_cnfilms',
    username: 'ChineseFilms',
    label: 'Tu Tiên Thuyết Minh · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['hoat-hinh', 'tien-hiep'],
  },
  {
    key: 'dm_qmedia',
    username: 'gumq',
    label: 'QMedia Hoạt Hình 3D · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['hoat-hinh', 'hanh-dong'],
  },
  {
    key: 'dm_hhtqteam',
    username: 'hhtqteam',
    label: 'HHTQ Team Vietsub · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['hoat-hinh', 'tien-hiep'],
  },
  {
    key: 'dm_hhtq3d',
    username: 'hhtq3d',
    label: 'HHTQ 3D Cổ Trang · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['hoat-hinh', 'co-trang'],
  },
  {
    key: 'dm_ares3d',
    username: 'Ares.Studio.Media',
    label: 'Ares 3D Donghua · DM',
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    genres: ['hoat-hinh', 'tien-hiep'],
  },
  {
    key: 'dm_tvhay',
    username: 'PhimTVHAY',
    label: 'TVHay Chiếu Rạp · DM',
    countryCode: 'hong-kong',
    countryName: 'Hồng Kông',
    genres: ['gia-tuong', 'kinh-di'],
  },
  {
    key: 'dm_giaitri1',
    username: 'tvgiaitri544',
    label: 'Giải Trí TVB Lồng Tiếng · DM',
    countryCode: 'hong-kong',
    countryName: 'Hồng Kông',
    genres: ['hai-huoc', 'vo-thuat'],
  },
  {
    key: 'dm_jchp',
    username: 'JohnChiang1988',
    label: 'Điện Ảnh Hồng Kông Cổ Điển · DM',
    countryCode: 'hong-kong',
    countryName: 'Hồng Kông',
    genres: ['hanh-dong', 'kinh-dien'],
  },
  {
    key: 'dm_jinlong',
    username: 'jinlong',
    label: 'Hồng Kông Giang Hồ 90s · DM',
    countryCode: 'hong-kong',
    countryName: 'Hồng Kông',
    genres: ['hanh-dong', 'xa-hoi-den'],
  },
  {
    key: 'dm_kkstudio',
    username: 'KKStudioOfficial',
    label: 'Cương Thi & USLT Hồng Kông · DM',
    countryCode: 'hong-kong',
    countryName: 'Hồng Kông',
    genres: ['kinh-di', 'hai-huoc'],
  },
  {
    key: 'dm_chauvanan',
    username: 'chauvanan05',
    label: 'Kung Fu Hồng Kông 80s · DM',
    countryCode: 'hong-kong',
    countryName: 'Hồng Kông',
    genres: ['vo-thuat', 'hanh-dong'],
  },
  {
    key: 'dm_ffvn',
    username: 'mt-du',
    label: 'FFVN TVB Lồng Tiếng · DM',
    countryCode: 'hong-kong',
    countryName: 'Hồng Kông',
    genres: ['chinh-kich', 'vo-thuat'],
  },
  {
    key: 'dm_openmovies',
    username: 'OpenMoviesOnline',
    label: 'Hành Động Thuyết Minh · DM',
    countryCode: 'au-my',
    countryName: 'Âu Mỹ',
    genres: ['hanh-dong', 'chien-tranh'],
  },
  {
    key: 'dm_giaitri2',
    username: 'vsang8079',
    label: 'Hành Động Võ Thuật · DM',
    countryCode: 'au-my',
    countryName: 'Âu Mỹ',
    genres: ['hanh-dong', 'vo-thuat'],
  },
  {
    key: 'dm_dienanh',
    username: 'DienAnhChannel',
    label: 'Điện Ảnh Võ Thuật & Hài · DM',
    countryCode: 'au-my',
    countryName: 'Âu Mỹ',
    genres: ['hanh-dong', 'hai-huoc'],
  },
  {
    key: 'dm_kevinaq',
    username: 'kevinaq09',
    label: 'Hollywood Kinh Điển · DM',
    countryCode: 'au-my',
    countryName: 'Âu Mỹ',
    genres: ['kinh-dien', 'hanh-dong'],
  },
  {
    key: 'dm_pinkponk',
    username: 'pinkponk',
    label: 'Kinh Dị Châu Á Thuyết Minh · DM',
    countryCode: 'han-quoc',
    countryName: 'Hàn Quốc',
    genres: ['kinh-di', 'bi-an'],
  },
  {
    key: 'dm_ando_tv',
    username: 'PhimTruyenAnDo',
    label: 'Phim Bộ Ấn Độ THVL · DM',
    countryCode: 'an-do',
    countryName: 'Ấn Độ',
    genres: ['chinh-kich', 'gia-dinh'],
  },
  {
    key: 'dm_dienanh_in',
    username: 'dienanhando',
    label: 'Điện Ảnh Ấn Độ Lồng Tiếng · DM',
    countryCode: 'an-do',
    countryName: 'Ấn Độ',
    genres: ['chinh-kich', 'tinh-cam'],
  },
  {
    key: 'dm_cobo',
    username: 'cobo36',
    label: 'VTV Tài Liệu Việt Nam · DM',
    countryCode: 'viet-nam',
    countryName: 'Việt Nam',
    genres: ['tai-lieu', 'lich-su'],
  },
  {
    key: 'dm_thegioixanh',
    username: 'GiangHuong',
    label: 'Thế Giới Động Vật · DM',
    countryCode: 'viet-nam',
    countryName: 'Việt Nam',
    genres: ['tai-lieu'],
  },
];

const DAILYMOTION_CHANNEL_MAP = new Map(DAILYMOTION_CHANNEL_SOURCES.map((src) => [src.key, src]));
export const DAILYMOTION_CHANNEL_SOURCE_KEYS = DAILYMOTION_CHANNEL_SOURCES.map((src) => src.key);

export function isDailymotionChannelSource(sourceKey) {
  return typeof sourceKey === 'string' && DAILYMOTION_CHANNEL_MAP.has(sourceKey.trim().toLowerCase());
}

function getBaseUrl() {
  if (!env.dailymotionApiBaseUrl) {
    throw new HttpError(503, 'DAILYMOTION_API_URL is not configured', 'Service Unavailable');
  }
  return env.dailymotionApiBaseUrl;
}

function parseDailymotionSlug(slug) {
  if (!slug || typeof slug !== 'string') {
    throw new HttpError(400, 'Title slug is required');
  }
  const id = slug.trim().replace(/^dm:/i, '').trim();
  if (!VIDEO_ID_RE.test(id)) {
    throw new HttpError(400, 'Invalid Dailymotion title slug');
  }
  return id;
}

function parseCreatedTimestamp(createdTime) {
  const sec = Number(createdTime);
  if (!Number.isFinite(sec) || sec <= 0) {
    return {
      releaseYear: null,
      releaseMonth: null,
      releaseDate: null,
      modifiedAt: null,
    };
  }
  const date = new Date(sec * 1000);
  if (Number.isNaN(date.getTime())) {
    return {
      releaseYear: null,
      releaseMonth: null,
      releaseDate: null,
      modifiedAt: null,
    };
  }
  const releaseYear = date.getUTCFullYear();
  const releaseMonth = date.getUTCMonth() + 1;
  const releaseDay = date.getUTCDate();
  const mm = String(releaseMonth).padStart(2, '0');
  const dd = String(releaseDay).padStart(2, '0');
  return {
    releaseYear,
    releaseMonth,
    releaseDate: `${releaseYear}-${mm}-${dd}`,
    modifiedAt: date.toISOString(),
  };
}

function mapGenres(rawTags, defaultGenres = null) {
  const seen = new Set();
  const genres = [];

  for (const canonical of toCanonicalGenreObjects(defaultGenres)) {
    if (seen.has(canonical.slug)) continue;
    seen.add(canonical.slug);
    genres.push(canonical);
    if (genres.length >= 4) break;
  }

  for (const raw of toArray(rawTags)) {
    if (genres.length >= 4) break;
    if (typeof raw !== 'string') continue;
    const name = raw.trim();
    const slug = slugifyVi(name);
    if (!name || !slug || seen.has(slug)) continue;
    seen.add(slug);
    genres.push({
      id: deterministicUuid(`genre:${slug}`),
      slug,
      name,
    });
  }

  if (genres.length === 0) {
    genres.push({
      id: deterministicUuid('genre:phim-chon-loc'),
      slug: 'phim-chon-loc',
      name: 'Phim chọn lọc',
    });
  }
  return genres;
}

function normalizeLanguageLabel(rawLang) {
  if (typeof rawLang !== 'string' || !rawLang.trim()) {
    return null;
  }
  const clean = rawLang.trim().toLowerCase();
  if (clean === 'vi') {
    return 'Tiếng Việt';
  }
  return rawLang.trim().toUpperCase();
}

function mapSummaryItem(
  item,
  {
    source = 'dailymotion',
    sourceLabel = 'Dailymotion',
    defaultCountryCode = null,
    defaultCountryName = null,
    defaultGenres = null,
  } = {}
) {
  const videoId = String(item.id).trim();
  const slug = `dm:${videoId}`;
  const { releaseYear, releaseMonth, releaseDate, modifiedAt } = parseCreatedTimestamp(
    item.created_time
  );
  const durationSeconds = Math.max(0, Math.round(Number(item.duration) || 0));
  const durationMinutes = durationSeconds > 0 ? Math.max(1, Math.round(durationSeconds / 60)) : null;
  const durationText = durationMinutes ? `${durationMinutes} phút` : null;
  const posterUrl = isValidHttpUrl(item.thumbnail_720_url)
    ? item.thumbnail_720_url.trim()
    : isValidHttpUrl(item.thumbnail_1080_url)
      ? item.thumbnail_1080_url.trim()
      : null;
  const backdropUrl = isValidHttpUrl(item.thumbnail_1080_url)
    ? item.thumbnail_1080_url.trim()
    : posterUrl;
  const rawItemCountry =
    typeof item.country === 'string' && /^[a-z]{2}$/i.test(item.country.trim())
      ? item.country.trim().toLowerCase()
      : null;
  const countryCode = defaultCountryCode || rawItemCountry;
  const countryName =
    defaultCountryName ||
    (countryCode === 'vn'
      ? 'Việt Nam'
      : countryCode === 'trung-quoc'
        ? 'Trung Quốc'
        : countryCode === 'hong-kong'
          ? 'Hồng Kông'
          : countryCode
            ? countryCode.toUpperCase()
            : 'Quốc tế');

  return {
    id: deterministicUuid(`dailymotion:title:${videoId}`),
    slug,
    type: 'movie',
    title: String(item.title || videoId).trim(),
    originalTitle: null,
    synopsis: normalizeSynopsis(item.description),
    releaseYear,
    releaseDate,
    releaseMonth,
    releaseLabel: formatReleaseLabel({ releaseYear, releaseMonth }),
    durationText,
    durationMinutes,
    status: 'completed',
    statusLabel: 'Hoàn tất',
    isUpcoming: false,
    isTheatrical: false,
    countryCode,
    countryName,
    ageRating: null,
    posterUrl,
    backdropUrl,
    quality: 'HD',
    lang: normalizeLanguageLabel(item.language),
    episodeCurrent: 'Full',
    rating: null,
    voteCount: null,
    imdbId: null,
    tmdbId: null,
    modifiedAt,
    source,
    sourceLabel,
    drmProtected: false,
    genres: mapGenres(item.tags, defaultGenres),
  };
}

export async function getDailymotionFilms({ q = '', page = 1, limit = 24 } = {}) {
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 24;
  const keyword = typeof q === 'string' ? q.trim() : '';
  const baseUrl = getBaseUrl();

  let list = [];
  let total = 0;

  if (keyword) {
    const params = new URLSearchParams({
      channel: 'shortfilms',
      longer_than: '15',
      search: keyword,
      page: String(safePage),
      limit: String(safeLimit),
      sort: 'relevance',
      fields: DM_FIELDS,
    });
    const payload = await fetchSafeJson(`${baseUrl}/videos?${params.toString()}`, {
      cache: responseCache,
      cacheKey: `dm:search:${params.toString()}`,
      ttlMs: LIST_CACHE_TTL_MS,
      providerLabel: 'Dailymotion',
    });
    list = toArray(payload?.list).filter((item) => VIDEO_ID_RE.test(String(item?.id || '').trim()));
    total = Number(payload?.total) || list.length;
  } else {
    const viParams = new URLSearchParams({
      channel: 'shortfilms',
      longer_than: '20',
      languages: 'vi',
      page: String(safePage),
      limit: String(safeLimit),
      sort: 'visited-month',
      fields: DM_FIELDS,
    });
    const viPayload = await fetchSafeJson(`${baseUrl}/videos?${viParams.toString()}`, {
      cache: responseCache,
      cacheKey: `dm:list:vi:${viParams.toString()}`,
      ttlMs: LIST_CACHE_TTL_MS,
      providerLabel: 'Dailymotion',
    });
    const viList = toArray(viPayload?.list).filter((item) =>
      VIDEO_ID_RE.test(String(item?.id || '').trim())
    );
    total = Number(viPayload?.total) || viList.length;

    const seen = new Set(viList.map((item) => String(item.id).trim()));
    list = [...viList];

    if (list.length < 4) {
      const globalParams = new URLSearchParams({
        channel: 'shortfilms',
        longer_than: '20',
        page: String(safePage),
        limit: String(safeLimit),
        sort: 'visited-month',
        fields: DM_FIELDS,
      });
      const globalPayload = await fetchSafeJson(`${baseUrl}/videos?${globalParams.toString()}`, {
        cache: responseCache,
        cacheKey: `dm:list:global:${globalParams.toString()}`,
        ttlMs: LIST_CACHE_TTL_MS,
        providerLabel: 'Dailymotion',
      });
      for (const item of toArray(globalPayload?.list)) {
        const id = String(item?.id || '').trim();
        if (!VIDEO_ID_RE.test(id) || seen.has(id)) continue;
        seen.add(id);
        list.push(item);
      }
      total = Math.max(total, Number(globalPayload?.total) || list.length);
    }
  }

  return {
    items: list.map((item) => mapSummaryItem(item)).slice(0, safeLimit),
    total,
    page: safePage,
    limit: safeLimit,
  };
}

export async function getDailymotionChannelFilms({ sourceKey, q = '', page = 1, limit = 24 } = {}) {
  const cleanKey = typeof sourceKey === 'string' ? sourceKey.trim().toLowerCase() : '';
  const cfg = DAILYMOTION_CHANNEL_MAP.get(cleanKey);
  if (!cfg) {
    throw new HttpError(400, `Unsupported Dailymotion channel: ${sourceKey}`);
  }

  const baseUrl = getBaseUrl();
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 24;
  const keyword = typeof q === 'string' ? q.trim() : '';

  const params = new URLSearchParams({
    page: String(safePage),
    limit: String(safeLimit),
    sort: keyword ? 'relevance' : 'recent',
    fields: DM_FIELDS,
  });
  if (keyword) {
    params.set('search', keyword);
  }

  const url = `${baseUrl}/user/${encodeURIComponent(cfg.username)}/videos?${params.toString()}`;
  const payload = await fetchSafeJson(url, {
    cache: responseCache,
    cacheKey: `dm:user:${cfg.key}:${params.toString()}`,
    ttlMs: LIST_CACHE_TTL_MS,
    providerLabel: cfg.label,
  });

  const list = toArray(payload?.list).filter((item) =>
    VIDEO_ID_RE.test(String(item?.id || '').trim())
  );
  const total =
    Number(payload?.total) ||
    (payload?.has_more
      ? safePage * safeLimit + safeLimit
      : (safePage - 1) * safeLimit + list.length);

  return {
    items: list
      .map((item) =>
        mapSummaryItem(item, {
          source: cfg.key,
          sourceLabel: cfg.label,
          defaultCountryCode: cfg.countryCode || null,
          defaultCountryName: cfg.countryName || null,
          defaultGenres: cfg.genres || null,
        })
      )
      .slice(0, safeLimit),
    total,
    page: safePage,
    limit: safeLimit,
  };
}

export async function getDailymotionTitleBySlug(slug) {
  const id = parseDailymotionSlug(slug);
  const fullSlug = `dm:${id}`;
  const url = `${getBaseUrl()}/video/${encodeURIComponent(id)}?fields=${encodeURIComponent(DM_FIELDS)}`;

  const payload = await fetchSafeJson(url, {
    cache: responseCache,
    cacheKey: `dm:video:${id}`,
    ttlMs: DETAIL_CACHE_TTL_MS,
    providerLabel: 'Dailymotion',
  });

  if (!payload || payload.error || !payload.id) {
    throw new HttpError(404, 'Title not found on Dailymotion');
  }

  const summary = mapSummaryItem(payload);
  const durationSeconds = Math.max(0, Math.round(Number(payload.duration) || 0));
  const embedUrl = isValidHttpUrl(payload.embed_url)
    ? payload.embed_url.trim()
    : `https://geo.dailymotion.com/player.html?video=${encodeURIComponent(id)}`;
  const ownerName =
    typeof payload['owner.screenname'] === 'string' && payload['owner.screenname'].trim()
      ? payload['owner.screenname'].trim()
      : null;

  const titleId = summary.id;
  const episodeId = deterministicUuid(`dailymotion:episode:${id}:full`);
  const sourceId = deterministicUuid(`dailymotion:source:${id}:embed`);
  const sources = [
    {
      id: sourceId,
      serverName: 'Dailymotion',
      label: 'Dailymotion',
      manifestUrl: embedUrl,
      streamType: 'embed',
      isDefault: true,
    },
  ];

  episodeIndex.set(episodeId, {
    episodeId,
    titleId,
    titleSlug: fullSlug,
    titleType: 'movie',
    episodeSlug: `${fullSlug}-full`,
    episodeNumber: 1,
    manifestUrl: embedUrl,
    sources,
    streamType: 'embed',
    durationSeconds,
    isFreePreview: true,
    maxResolution: '1080p',
    headers: {},
  });

  return {
    ...summary,
    trailerUrl: null,
    actors: [],
    directors: ownerName ? [ownerName] : [],
    countries: [
      {
        id: deterministicUuid(`country:${summary.countryCode || 'quoc-te'}`),
        slug: summary.countryCode || 'quoc-te',
        name: summary.countryName,
      },
    ],
    episodeTotal: '1',
    showtimes: null,
    notify: null,
    alternativeNames: [],
    awards: null,
    writers: [],
    viewCount: Number.isInteger(payload.views_total) ? payload.views_total : null,
    relatedTitles: [],
    seoMeta: {
      source: 'dailymotion',
      videoId: id,
      status: 'completed',
      statusLabel: 'Hoàn tất',
      isUpcoming: false,
      durationText: summary.durationText,
    },
    seasons: [],
    episodes: [
      {
        id: episodeId,
        slug: `${fullSlug}-full`,
        seasonNumber: null,
        episodeNumber: 1,
        title: summary.title,
        synopsis: summary.synopsis,
        durationSeconds,
        stillUrl: summary.backdropUrl,
        isFreePreview: true,
        drmProtected: false,
        availableServers: ['Dailymotion'],
      },
    ],
  };
}

export function resolveDailymotionEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return episodeIndex.get(episodeId) || null;
}

export function clearDailymotionCache() {
  responseCache.clear();
  episodeIndex.clear();
}

import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import {
  parseMacCmsPlaySources,
  parseMacCmsTime,
  splitPeopleList,
} from './cn-ai-films.live.js';
import {
  createBoundedMap,
  createTtlCache,
  deterministicUuid,
  fetchSafeJson,
  formatReleaseLabel,
  normalizeSearchText,
  normalizeSynopsis,
  parseReleaseYear,
  resolveHttpsImage,
} from './provider-utils.js';

const LIST_CACHE_TTL_MS = 5 * 60 * 1000;
const DETAIL_CACHE_TTL_MS = 5 * 60 * 1000;
const VOD_ID_RE = /^\d{1,20}$/;

const EXCLUDE_ADULT_RE =
  /(?:伦理|福利|色情|情色|里番|擦边|写真|成人|无码|porn|nsfw|adult|xxx|nude)/i;

const PROVIDERS = {
  ffzy: {
    key: 'ffzy',
    prefix: 'ff',
    label: 'FeiFan',
    envKey: 'ffzyBaseUrl',
    blockedTypeIds: new Set([34]),
    categories: {
      theaters: [6, 7, 8, 9],
      international: [14, 15, 16],
      movies: [1, 6, 7, 8, 9, 10, 11, 12],
      series: [2, 13, 14, 15, 16, 21, 22],
      animation: [4, 29, 30, 31, 32, 33],
      shorts: [36],
    },
  },
  ikun: {
    key: 'ikun',
    prefix: 'ik',
    label: 'iKun',
    envKey: 'ikunBaseUrl',
    blockedTypeIds: new Set([5, 56]),
    categories: {
      theaters: [6, 7, 8, 9],
      international: [14, 15, 16, 18],
      movies: [1, 6, 7, 8, 9, 10, 11, 12],
      series: [2, 13, 14, 15, 16, 17, 18],
      animation: [4, 22, 35, 36, 37],
    },
  },
  suoni: {
    key: 'suoni',
    prefix: 'sn',
    label: 'SuoNi 4K',
    envKey: 'suoniBaseUrl',
    supportsServerSearch: false,
    fourKTypeIds: new Set([62]),
    blockedTypeIds: new Set([47, 48, 49, 50, 52, 55, 56, 57, 58, 59, 60, 61, 73]),
    categories: {
      latest: [62, 71, 6, 14],
      theaters: [62, 71],
      international: [71, 72, 14, 15, 16, 23],
      movies: [62, 71, 6, 7, 8, 9, 10, 11, 12],
      series: [72, 14, 15, 16, 13, 17, 18, 19, 23],
      animation: [30, 31, 29, 39, 44, 45],
    },
  },
  zuid: {
    key: 'zuid',
    prefix: 'zd',
    label: 'ZuiDa 4K',
    envKey: 'zuidBaseUrl',
    supportsServerSearch: false,
    fourKTypeIds: new Set([62]),
    blockedTypeIds: new Set([47, 48, 49, 50, 52, 55, 56, 57, 58, 59, 60, 61, 73]),
    categories: {
      latest: [62, 71, 6, 14],
      theaters: [62, 71],
      international: [71, 72, 14, 15, 16, 23],
      movies: [62, 71, 6, 7, 8, 9, 10, 11, 12],
      series: [72, 14, 15, 16, 13, 17, 18, 19, 23],
      animation: [30, 31, 29, 39, 44, 45],
    },
  },
  sdzy: {
    key: 'sdzy',
    prefix: 'sd',
    label: 'ShanDian 4K',
    envKey: 'sdzyBaseUrl',
    supportsServerSearch: false,
    fourKTypeIds: new Set([62]),
    blockedTypeIds: new Set([47, 48, 49, 50, 52, 55, 56, 57, 58, 59, 60, 61, 74]),
    categories: {
      latest: [62, 71, 6, 14],
      theaters: [62, 71],
      international: [71, 72, 14, 15, 16, 23],
      movies: [62, 71, 6, 7, 8, 9, 10, 11, 12],
      series: [72, 14, 15, 16, 13, 17, 18, 19, 23],
      animation: [30, 31, 29, 39, 44, 45],
    },
  },
  rycj: {
    key: 'rycj',
    prefix: 'ry',
    label: 'RuYi Cinema',
    envKey: 'rycjBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([34, 36, 37, 38, 39, 40]),
    categories: {
      latest: [6, 9, 16, 15],
      theaters: [6, 9, 7, 47],
      international: [16, 15, 22, 23, 24],
      movies: [6, 7, 8, 9, 10, 11, 12, 47],
      series: [16, 15, 22, 13, 14, 21, 23, 24],
      animation: [30, 31, 29, 47],
    },
  },
  niuniu: {
    key: 'niuniu',
    prefix: 'nn',
    label: 'NiuNiu 4K',
    envKey: 'niuniuBaseUrl',
    supportsServerSearch: false,
    fourKTypeIds: new Set([62]),
    blockedTypeIds: new Set([55, 56, 57, 58, 59, 60, 61, 73]),
    categories: {
      latest: [62, 71, 6, 14],
      theaters: [62, 71],
      international: [71, 72, 14, 15, 16, 19, 23],
      movies: [62, 71, 1, 6, 7, 8, 9, 10, 11, 12],
      series: [72, 2, 14, 15, 16, 13, 17, 18, 19, 23],
      animation: [4, 30, 31, 29, 39, 44, 45],
    },
  },
  wujin: {
    key: 'wujin',
    prefix: 'wj',
    label: 'WuJin Netflix',
    envKey: 'wujinBaseUrl',
    supportsServerSearch: false,
    blockedTypeIds: new Set([20, 47, 48, 49, 50, 51, 52, 62]),
    categories: {
      latest: [60, 61, 6, 16],
      theaters: [60, 6, 9, 35],
      international: [60, 61, 16, 22, 23, 24, 37],
      movies: [60, 1, 6, 7, 8, 9, 10, 11, 12, 32, 34, 35],
      series: [61, 2, 16, 22, 23, 24, 13, 14, 15, 37],
      animation: [4, 30, 31, 29, 33, 42, 43],
    },
  },
  bfzy: {
    key: 'bfzy',
    prefix: 'bf',
    label: 'BaoFeng',
    envKey: 'bfzyBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([29]),
    categories: {
      latest: [21, 24, 32, 34],
      theaters: [21, 24, 22, 26],
      international: [32, 34, 36, 37, 38],
      movies: [20, 21, 22, 23, 24, 25, 26, 27],
      series: [30, 31, 32, 33, 34, 35, 36, 37, 38],
      animation: [39, 40, 41, 42, 43, 44, 50],
      shorts: [58],
    },
  },
  lzi: {
    key: 'lzi',
    prefix: 'lz',
    label: 'LiangZi',
    envKey: 'lziBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([34]),
    categories: {
      latest: [6, 9, 16, 15],
      theaters: [6, 9, 7, 11],
      international: [16, 15, 22, 23, 24],
      movies: [1, 6, 7, 8, 9, 10, 11, 12],
      series: [2, 13, 14, 15, 16, 21, 22, 23, 24],
      animation: [4, 29, 30, 31, 32, 33, 49],
    },
  },
  dytt: {
    key: 'dytt',
    prefix: 'dy',
    label: 'DYTT Cinema',
    envKey: 'dyttBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([34]),
    categories: {
      latest: [6, 9, 16, 15],
      theaters: [6, 9, 7, 11],
      international: [16, 15, 22, 23, 24],
      movies: [1, 6, 7, 8, 9, 10, 11, 12],
      series: [2, 13, 14, 15, 16, 21, 22, 23, 24],
      animation: [4, 29, 30, 31, 32, 33, 37],
      shorts: [36],
    },
  },
  modu: {
    key: 'modu',
    prefix: 'md',
    label: 'MoDu Anime',
    envKey: 'moduBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([6, 39]),
    categories: {
      latest: [2, 1, 10, 29],
      theaters: [10, 13, 11, 5],
      international: [29, 28, 31, 32, 33],
      movies: [7, 10, 11, 12, 13, 14, 15, 16, 17, 21, 22, 23],
      series: [8, 26, 27, 28, 29, 30, 31, 32, 33],
      animation: [2, 1, 3, 4, 5],
    },
  },
  yzzy: {
    key: 'yzzy',
    prefix: 'yz',
    label: 'YouZhi HD',
    envKey: 'yzzyBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([19, 61, 118]),
    categories: {
      latest: [5, 8, 15, 14],
      theaters: [5, 8, 6, 10],
      international: [15, 14, 18, 54, 17],
      movies: [1, 5, 6, 7, 8, 9, 10, 11],
      series: [2, 12, 13, 14, 15, 16, 17, 18, 54],
      animation: [4, 67, 66, 68, 69, 70, 41],
    },
  },
  hongniu: {
    key: 'hongniu',
    prefix: 'hn',
    label: 'HongNiu HD',
    envKey: 'hongniuBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([21, 50]),
    categories: {
      latest: [5, 8, 15, 18],
      theaters: [5, 8, 6, 10],
      international: [15, 18, 14, 17],
      movies: [1, 5, 6, 7, 8, 9, 10, 11],
      series: [2, 12, 13, 14, 15, 16, 17, 18],
      animation: [4, 37, 36, 38, 20],
    },
  },
  hgyx: {
    key: 'hgyx',
    prefix: 'hg',
    label: 'HGYX Cinema',
    envKey: 'hgyxBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([]),
    categories: {
      latest: [1, 2, 4],
      movies: [1],
      series: [2],
      animation: [4],
    },
  },
  lovedan: {
    key: 'lovedan',
    prefix: 'ld',
    label: 'LoveDan HD',
    envKey: 'lovedanBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([
      5, 17, 18, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51,
      52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 65, 66, 67, 68,
    ]),
    categories: {
      latest: [6, 9, 15, 16],
      theaters: [6, 9, 7, 70],
      international: [15, 16, 30],
      movies: [1, 6, 7, 8, 9, 10, 11, 12, 20, 21, 70],
      series: [2, 13, 14, 15, 16, 30],
      animation: [4, 20, 26, 27, 28, 29],
    },
  },
  wsyzy: {
    key: 'wsyzy',
    prefix: 'ws',
    label: 'WSY 4K',
    envKey: 'wsyzyBaseUrl',
    supportsServerSearch: false,
    fourKTypeIds: new Set([62]),
    blockedTypeIds: new Set([55, 56, 57, 58, 59, 60, 61, 73]),
    categories: {
      latest: [62, 71, 6, 14],
      theaters: [62, 71],
      international: [71, 72, 14, 15, 16, 19, 23],
      movies: [62, 71, 1, 6, 7, 8, 9, 10, 11, 12, 70],
      series: [72, 2, 13, 14, 15, 16, 17, 18, 19, 23],
      animation: [4, 29, 30, 31, 39, 44, 45],
    },
  },
  kuaiche: {
    key: 'kuaiche',
    prefix: 'kc',
    label: 'KuaiChe 4K',
    envKey: 'kuaicheBaseUrl',
    supportsServerSearch: false,
    fourKTypeIds: new Set([62]),
    blockedTypeIds: new Set([55, 56, 57, 58, 59, 60, 61, 73]),
    categories: {
      latest: [62, 71, 6, 14],
      theaters: [62, 71],
      international: [71, 72, 14, 15, 16, 19, 23],
      movies: [62, 71, 1, 6, 7, 8, 9, 10, 11, 12, 70],
      series: [72, 2, 13, 14, 15, 16, 17, 18, 19, 23],
      animation: [4, 29, 30, 31, 39, 44, 45],
    },
  },
  okzy: {
    key: 'okzy',
    prefix: 'ok',
    label: 'OKZY 4K',
    envKey: 'okzyBaseUrl',
    supportsServerSearch: false,
    fourKTypeIds: new Set([62]),
    blockedTypeIds: new Set([55, 56, 57, 58, 59, 60, 61, 73]),
    categories: {
      latest: [62, 72, 6, 14],
      theaters: [62, 72],
      international: [72, 71, 14, 15, 16, 19, 23],
      movies: [62, 72, 1, 6, 7, 8, 9, 10, 11, 12, 70],
      series: [71, 2, 13, 14, 15, 16, 17, 18, 19, 23],
      animation: [4, 29, 30, 31, 39, 44, 45],
    },
  },
  yaya: {
    key: 'yaya',
    prefix: 'yy',
    label: 'YaYa 4K',
    envKey: 'yayaBaseUrl',
    supportsServerSearch: false,
    fourKTypeIds: new Set([62]),
    blockedTypeIds: new Set([55, 56, 57, 58, 59, 60, 61, 73]),
    categories: {
      latest: [62, 71, 6, 14],
      theaters: [62, 71],
      international: [71, 72, 14, 15, 16, 19, 23],
      movies: [62, 71, 1, 6, 7, 8, 9, 10, 11, 12, 70],
      series: [72, 2, 13, 14, 15, 16, 17, 18, 19, 23],
      animation: [4, 29, 30, 31, 39, 44, 45],
    },
  },
  xinlang: {
    key: 'xinlang',
    prefix: 'xl',
    label: 'XinLang HD',
    envKey: 'xinlangBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([22, 56]),
    categories: {
      latest: [6, 8, 16, 18],
      theaters: [6, 8, 12, 41],
      international: [16, 18, 20, 21],
      movies: [1, 6, 7, 8, 9, 10, 11, 12, 41, 42, 43, 44],
      series: [2, 13, 14, 15, 16, 18, 20, 21],
      animation: [3, 17, 38, 39, 40],
    },
  },
  guangsu: {
    key: 'guangsu',
    prefix: 'gs',
    label: 'GuangSu HD',
    envKey: 'guangsuBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([25, 51]),
    categories: {
      latest: [6, 9, 14, 16],
      theaters: [6, 9, 7, 20],
      international: [14, 16, 21, 23],
      movies: [1, 6, 7, 8, 9, 10, 11, 12, 20],
      series: [2, 13, 14, 15, 16, 21, 22, 23],
      animation: [4, 20, 41, 42, 43],
    },
  },
  jinying: {
    key: 'jinying',
    prefix: 'jy',
    label: 'JinYing HD',
    envKey: 'jinyingBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([8, 47]),
    categories: {
      latest: [9, 12, 3, 5],
      theaters: [9, 12, 11, 23],
      international: [3, 5, 6, 7],
      movies: [2, 9, 10, 11, 12, 13, 14, 15, 23],
      series: [1, 3, 4, 5, 6, 7, 20, 28],
      animation: [17, 23, 24, 25, 26],
    },
  },
  subo: {
    key: 'subo',
    prefix: 'sb',
    label: 'SuBo HD',
    envKey: 'suboBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([22, 44]),
    categories: {
      latest: [6, 8, 16, 17],
      theaters: [6, 8, 12, 13],
      international: [16, 17, 20, 21],
      movies: [1, 6, 7, 8, 9, 10, 11, 12, 13],
      series: [2, 14, 15, 16, 17, 18, 20, 21],
      animation: [3, 13, 24, 25, 26],
    },
  },
  huohu: {
    key: 'huohu',
    prefix: 'hh',
    label: 'HuoHu HD',
    envKey: 'huohuBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([8, 52]),
    categories: {
      latest: [9, 12, 3, 5],
      theaters: [9, 12, 11, 34],
      international: [3, 5, 6, 7],
      movies: [2, 9, 10, 11, 12, 13, 14, 15, 23, 34, 35, 36, 37],
      series: [1, 3, 4, 5, 6, 7, 20, 28],
      animation: [17, 23, 24, 25, 26],
    },
  },
  huya: {
    key: 'huya',
    prefix: 'hy',
    label: 'HuYa HD',
    envKey: 'huyaBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([8, 49]),
    categories: {
      latest: [9, 12, 3, 5],
      theaters: [9, 12, 11, 23],
      international: [3, 5, 6, 7],
      movies: [2, 9, 10, 11, 12, 13, 14, 15, 23],
      series: [1, 3, 4, 5, 6, 7, 20, 28],
      animation: [17, 23, 24, 25, 26],
    },
  },
  yinghua: {
    key: 'yinghua',
    prefix: 'yh',
    label: 'YingHua Anime',
    envKey: 'yinghuaBaseUrl',
    supportsServerSearch: false,
    blockedTypeIds: new Set([5, 17, 18, 34]),
    categories: {
      latest: [31, 30, 6, 16],
      theaters: [6, 9, 7, 22],
      international: [16, 23, 24, 25],
      movies: [1, 6, 7, 8, 9, 10, 11, 12, 20, 22],
      series: [2, 13, 14, 15, 16, 23, 24, 25],
      animation: [4, 22, 30, 31, 32, 33],
    },
  },
  xgzy: {
    key: 'xgzy',
    prefix: 'xg',
    label: 'XiGua HD',
    envKey: 'xgzyBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([34]),
    categories: {
      latest: [6, 9, 15, 16],
      theaters: [6, 9, 7, 37],
      international: [15, 16, 22, 23, 24],
      movies: [1, 6, 7, 8, 9, 10, 11, 12, 37],
      series: [2, 13, 14, 15, 16, 21, 22, 23, 24],
      animation: [4, 29, 30, 31, 32, 33, 37],
    },
  },
  dzzy: {
    key: 'dzzy',
    prefix: 'dz',
    label: 'DaZhong HD',
    envKey: 'dzzyBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([17, 18, 20]),
    categories: {
      latest: [40, 10, 15, 25],
      theaters: [40, 10, 8, 42],
      international: [15, 16, 25, 26, 44],
      movies: [1, 6, 7, 8, 9, 10, 11, 12, 23, 40, 41, 42],
      series: [2, 13, 14, 15, 16, 25, 26, 44],
      animation: [4, 23, 30, 31, 32, 43],
      shorts: [22],
    },
  },
  tianya: {
    key: 'tianya',
    prefix: 'ty',
    label: 'TianYa HD',
    envKey: 'tianyaBaseUrl',
    supportsServerSearch: false,
    blockedTypeIds: new Set([55]),
    categories: {
      latest: [6, 9, 14, 15],
      theaters: [6, 9, 7, 11],
      international: [14, 15, 16, 19, 23],
      movies: [1, 6, 7, 8, 9, 10, 11, 12],
      series: [2, 13, 14, 15, 16, 17, 18, 19, 23],
      animation: [4, 29, 30, 31, 39, 44, 45],
    },
  },
  uku: {
    key: 'uku',
    prefix: 'uk',
    label: 'Uku HD',
    envKey: 'ukuBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([25, 26, 27, 28, 30, 31]),
    categories: {
      latest: [6, 9, 16, 22],
      theaters: [6, 9, 7, 33],
      international: [15, 16, 22, 23, 35],
      movies: [1, 6, 7, 8, 9, 10, 11, 12, 20, 33, 34],
      series: [2, 13, 14, 15, 16, 21, 22, 23, 35],
      animation: [4, 20],
    },
  },
  diyi: {
    key: 'diyi',
    prefix: 'di',
    label: 'DiYi HD',
    envKey: 'diyiBaseUrl',
    supportsServerSearch: false,
    blockedTypeIds: new Set([55]),
    categories: {
      latest: [6, 9, 14, 15],
      theaters: [6, 9, 7, 11],
      international: [14, 15, 16, 19, 23],
      movies: [1, 6, 7, 8, 9, 10, 11, 12],
      series: [2, 13, 14, 15, 16, 17, 18, 19, 23],
      animation: [4, 29, 30, 31, 39, 44, 45],
    },
  },
  baidu: {
    key: 'baidu',
    prefix: 'bd',
    label: 'BaiDu HD',
    envKey: 'baiduBaseUrl',
    supportsServerSearch: true,
    fourKTypeIds: new Set([62]),
    blockedTypeIds: new Set([55, 56, 57, 58, 59, 60, 61]),
    categories: {
      latest: [6, 9, 14, 15],
      theaters: [6, 9, 7, 70],
      international: [14, 15, 16, 19, 23],
      movies: [1, 6, 7, 8, 9, 10, 11, 12, 39, 70],
      series: [2, 13, 14, 15, 16, 17, 18, 19, 23],
      animation: [4, 29, 30, 31, 39, 44, 45],
    },
  },
  jisu: {
    key: 'jisu',
    prefix: 'js',
    label: 'JiSu 4K',
    envKey: 'jisuBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([8, 53]),
    categories: {
      latest: [9, 12, 3, 5],
      theaters: [9, 12, 11, 14],
      international: [3, 5, 6, 7],
      movies: [2, 9, 10, 11, 12, 13, 14, 15, 34, 35, 36, 37],
      series: [1, 3, 4, 5, 6, 7, 20, 28],
      animation: [17, 23, 24, 25, 26],
    },
  },
  iqiyi: {
    key: 'iqiyi',
    prefix: 'iq',
    label: 'iQiYi ZY HD',
    envKey: 'iqiyiBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([6, 39]),
    categories: {
      latest: [10, 13, 29, 28],
      theaters: [10, 13, 11, 15],
      international: [29, 28, 31, 32, 33],
      movies: [7, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25],
      series: [8, 26, 27, 28, 29, 30, 31, 32, 33],
      animation: [1, 2, 3, 4, 5, 40],
    },
  },
  changzhang: {
    key: 'changzhang',
    prefix: 'cz',
    label: 'ChangZhang Trung Quốc HD',
    envKey: 'changzhangBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([109]),
    categories: {
      latest: [201, 101, 401, 502],
      theaters: [101, 102, 103, 106],
      international: [202, 204, 206, 207, 208],
      movies: [1, 101, 102, 103, 104, 105, 106, 107, 6],
      series: [201, 203, 205, 2, 202, 204, 206, 207, 208, 5, 501, 502, 503, 504, 505, 506, 507, 508],
      animation: [401, 4, 108, 402, 403, 404, 405],
      china: [201, 203, 205, 401, 502],
      shorts: [5],
    },
  },
  jiji: {
    key: 'jiji',
    prefix: 'jj',
    label: 'JiJi Trung Quốc HD',
    envKey: 'jijiBaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([34, 38]),
    categories: {
      latest: [13, 14, 29, 36],
      theaters: [6, 7, 9, 11],
      international: [15, 16, 22, 23, 24],
      movies: [1, 6, 7, 8, 9, 10, 11, 12, 20],
      series: [13, 14, 21, 2, 15, 16, 22, 23, 24, 36],
      animation: [29, 4, 37, 30, 31, 32, 33],
      china: [13, 14, 21, 29, 36],
      shorts: [36],
    },
  },
  zy360: {
    key: 'zy360',
    prefix: 'q3',
    label: '360ZY Trung Quốc HD',
    envKey: 'zy360BaseUrl',
    supportsServerSearch: true,
    blockedTypeIds: new Set([5]),
    categories: {
      latest: [13, 14, 38, 46],
      theaters: [6, 7, 9, 22],
      international: [15, 16, 31, 32, 33],
      movies: [1, 6, 7, 8, 9, 10, 11, 12, 20, 21, 22, 23, 24, 25, 26, 27, 28, 45],
      series: [13, 14, 30, 2, 15, 16, 31, 32, 33, 46, 47, 48, 49, 50, 51, 52, 53],
      animation: [38, 4, 29, 39, 40],
      china: [13, 14, 30, 38, 46],
    },
  },
  juliang: {
    key: 'juliang',
    prefix: 'jl',
    label: 'JuLiang 4K HD',
    envKey: 'juliangBaseUrl',
    fourKTypeIds: new Set([192]),
    blockedTypeIds: new Set([190, 191, 590]),
    categories: {
      latest: [501, 302, 5, 401],
      theaters: [192, 101, 102, 104],
      china: [201, 202, 203, 501, 502, 504],
      international: [204, 205, 206, 207],
      movies: [1, 192, 101, 102, 103, 104, 105, 106, 107, 108, 109, 110, 111, 112],
      series: [2, 201, 202, 203, 204, 205, 206, 207],
      animation: [3, 301, 302, 303, 304, 305, 306, 307, 701],
    },
  },
  ddzy: {
    key: 'ddzy',
    prefix: 'dd',
    label: 'DDZY HD',
    envKey: 'ddzyBaseUrl',
    blockedTypeIds: new Set([20]),
    categories: {
      movies: [21],
      series: [22, 25],
      china: [22, 25],
      animation: [24],
    },
  },
  qlys: {
    key: 'qlys',
    prefix: 'ql',
    label: 'QiLin HD',
    envKey: 'qlysBaseUrl',
    blockedTypeIds: new Set([]),
    categories: {
      movies: [1, 10, 11, 12, 13, 14, 15, 16, 17],
      series: [2, 3, 6, 7, 8, 9, 22],
      china: [6, 7, 3, 18],
      international: [8, 9, 22],
      animation: [4, 18, 19, 20, 21, 23, 24],
    },
  },
};

export const MACCMS_PROVIDER_KEYS = Object.keys(PROVIDERS);
export const SHORT_DRAMA_PROVIDER_KEYS = ['ffzy', 'bfzy', 'dzzy', 'changzhang', 'dytt', 'jiji'];
export const MACCMS_PROVIDERS_META = Object.values(PROVIDERS).map(({ key, label, envKey }) => ({
  key,
  label,
  envKey,
}));
export const MACCMS_PROVIDER_ENV_KEYS = Object.values(PROVIDERS).map((cfg) => cfg.envKey);

export function isMacCmsSlug(slug) {
  if (typeof slug !== 'string') {
    return false;
  }
  const clean = slug.trim().toLowerCase();
  return Object.values(PROVIDERS).some((cfg) => clean.startsWith(`${cfg.prefix}:`));
}

export function hasMacCmsServerSearch(providerKey) {
  const clean = typeof providerKey === 'string' ? providerKey.trim().toLowerCase() : '';
  return PROVIDERS[clean]?.supportsServerSearch !== false;
}

export function hasMacCmsCategory(providerKey, category) {
  const cleanProvider = typeof providerKey === 'string' ? providerKey.trim().toLowerCase() : '';
  const cleanCategory = typeof category === 'string' ? category.trim().toLowerCase() : '';
  const cfg = PROVIDERS[cleanProvider];
  if (!cfg || !cleanCategory) {
    return false;
  }
  return Array.isArray(cfg.categories?.[cleanCategory]) && cfg.categories[cleanCategory].length > 0;
}

const responseCache = createTtlCache(1000, { bypassOnRefresh: true });
const macCmsEpisodeIndex = createBoundedMap(10000);
const summaryThumbCache = createBoundedMap(2000);

const AREA_COUNTRY_RULES = [
  [/中国|大陆|内地/, 'trung-quoc', 'Trung Quốc'],
  [/香港/, 'hong-kong', 'Hồng Kông'],
  [/台湾/, 'dai-loan', 'Đài Loan'],
  [/日本/, 'nhat-ban', 'Nhật Bản'],
  [/韩国/, 'han-quoc', 'Hàn Quốc'],
  [/美国|欧美|英国|加拿大|法国|德国|澳洲/, 'au-my', 'Âu Mỹ'],
  [/泰国/, 'thai-lan', 'Thái Lan'],
  [/印度/, 'an-do', 'Ấn Độ'],
  [/越南/, 'viet-nam', 'Việt Nam'],
];

function mapAreaToCountry(rawArea) {
  const clean = typeof rawArea === 'string' ? rawArea.trim() : '';
  if (!clean) {
    return { countryCode: 'quoc-te', countryName: 'Quốc tế' };
  }
  for (const [pattern, countryCode, countryName] of AREA_COUNTRY_RULES) {
    if (pattern.test(clean)) {
      return { countryCode, countryName };
    }
  }
  return { countryCode: 'quoc-te', countryName: clean };
}

const TYPE_GENRE_RULES = [
  [/武侠/, 'kiem-hiep', 'Kiếm Hiệp'],
  [/仙侠/, 'tien-hiep', 'Tiên Hiệp'],
  [/动作|灾难/, 'hanh-dong', 'Hành Động'],
  [/喜剧/, 'hai-huoc', 'Hài Hước'],
  [/爱情|言情/, 'tinh-cam', 'Tình Cảm'],
  [/科幻/, 'khoa-hoc-vien-tuong', 'Khoa Học Viễn Tưởng'],
  [/恐怖/, 'kinh-di', 'Kinh Dị'],
  [/惊悚/, 'giat-gan', 'Giật Gân'],
  [/悬疑/, 'bi-an', 'Bí Ẩn'],
  [/犯罪/, 'toi-pham', 'Tội Phạm'],
  [/战争/, 'chien-tranh', 'Chiến Tranh'],
  [/动漫|动画|漫剧/, 'hoat-hinh', 'Hoạt Hình'],
  [/纪录|记录/, 'tai-lieu', 'Tài Liệu'],
  [/古装/, 'co-trang', 'Cổ Trang'],
  [/奇幻|魔幻/, 'gia-tuong', 'Giả Tưởng'],
  [/家庭/, 'gia-dinh', 'Gia Đình'],
  [/历史/, 'lich-su', 'Lịch Sử'],
  [/冒险/, 'phieu-luu', 'Phiêu Lưu'],
  [/音乐/, 'am-nhac', 'Âm Nhạc'],
  [/体育/, 'the-thao', 'Thể Thao'],
  [/综艺/, 'truyen-hinh-thuc-te', 'Truyền Hình Thực Tế'],
  [/短片|短剧/, 'phim-ngan', 'Phim Ngắn'],
  [/剧情|都市|连续剧/, 'chinh-kich', 'Chính Kịch'],
];

export function mapMacCmsGenres(rawTypeName, rawVodClass, providerKey = 'maccms') {
  const combined = [rawTypeName, rawVodClass]
    .filter((value) => typeof value === 'string' && value.trim())
    .join(' ');
  const genres = [];
  const seen = new Set();

  for (const [pattern, slug, name] of TYPE_GENRE_RULES) {
    if (pattern.test(combined) && !seen.has(slug)) {
      seen.add(slug);
      genres.push({ id: deterministicUuid(`genre:${slug}`), slug, name });
      if (genres.length >= 3) {
        break;
      }
    }
  }

  if (genres.length === 0) {
    genres.push({ id: deterministicUuid('genre:chinh-kich'), slug: 'chinh-kich', name: 'Chính Kịch' });
  }
  return genres;
}

function getProviderConfig(providerKey) {
  const cfg = PROVIDERS[providerKey];
  if (!cfg) {
    throw new HttpError(400, `Unsupported provider: ${providerKey}`);
  }
  const baseUrl = env[cfg.envKey];
  if (!baseUrl) {
    throw new HttpError(503, `${cfg.envKey} is not configured`, 'Service Unavailable');
  }
  return { cfg, baseUrl };
}

function isQualifiedItem(rawItem, cfg) {
  const vodId = String(rawItem?.vod_id ?? '').trim();
  const vodName = String(rawItem?.vod_name ?? '').trim();
  if (!VOD_ID_RE.test(vodId) || !vodName) {
    return false;
  }
  const typeId = Number(rawItem.type_id);
  if (Number.isInteger(typeId) && cfg.blockedTypeIds?.has(typeId)) {
    return false;
  }
  const haystack = [
    rawItem.type_name,
    vodName,
    rawItem.vod_remarks,
    rawItem.vod_blurb,
    rawItem.vod_content,
  ]
    .filter(Boolean)
    .join(' ');
  if (EXCLUDE_ADULT_RE.test(haystack)) {
    return false;
  }
  return Boolean(resolveHttpsImage(rawItem.vod_pic));
}

function buildSummaryItem(rawItem, cfg, forcedType = null) {
  const vodId = String(rawItem.vod_id).trim();
  const slug = `${cfg.prefix}:${vodId}`;
  const episodes = parseMacCmsPlaySources(
    rawItem.vod_play_from,
    rawItem.vod_play_url,
    cfg.label,
    `${cfg.prefix}:${vodId}`,
    { displayPrefix: cfg.label }
  );
  if (episodes.length === 0) {
    return null;
  }

  const resolvedType = forcedType || (episodes.length > 1 ? 'series' : 'movie');
  const remarks = String(rawItem.vod_remarks || '').trim();
  const typeId = Number(rawItem.type_id);
  const is4k =
    (cfg.fourKTypeIds?.has(typeId) ?? false) ||
    /4k/i.test(`${rawItem.type_name || ''} ${remarks}`);
  const isTheatrical = cfg.categories.theaters?.includes(typeId) ?? false;
  const isCompleted = /完结|全集|hd|full/i.test(remarks) || resolvedType === 'movie';
  const modifiedAt = parseMacCmsTime(rawItem.vod_time);
  const parsedYear =
    parseReleaseYear(rawItem.vod_year) ??
    (modifiedAt ? parseReleaseYear(modifiedAt.slice(0, 4)) : null);
  const thumb = resolveHttpsImage(rawItem.vod_pic);
  const backdrop = resolveHttpsImage(rawItem.vod_pic_slide, thumb);
  if (thumb || backdrop) {
    summaryThumbCache.set(slug, {
      posterUrl: thumb || backdrop,
      backdropUrl: backdrop || thumb,
    });
  }

  const { countryCode, countryName } = mapAreaToCountry(rawItem.vod_area);
  const genres = mapMacCmsGenres(rawItem.type_name, rawItem.vod_class, cfg.key);
  const durationMinutes = Number.parseInt(String(rawItem.vod_duration ?? ''), 10);
  const safeDurationMin =
    Number.isInteger(durationMinutes) && durationMinutes > 0 && durationMinutes <= 600
      ? durationMinutes
      : null;

  return {
    id: deterministicUuid(`${cfg.key}:title:${vodId}`),
    slug,
    type: resolvedType,
    title: String(rawItem.vod_name).trim(),
    originalTitle:
      typeof rawItem.vod_en === 'string' && rawItem.vod_en.trim()
        ? rawItem.vod_en.trim()
        : typeof rawItem.vod_sub === 'string' && rawItem.vod_sub.trim()
          ? rawItem.vod_sub.trim()
          : null,
    synopsis: normalizeSynopsis(rawItem.vod_content || rawItem.vod_blurb),
    releaseYear: parsedYear,
    releaseDate: null,
    releaseMonth: null,
    releaseLabel: formatReleaseLabel({ releaseYear: parsedYear }),
    durationText: safeDurationMin ? `${safeDurationMin} phút` : null,
    durationMinutes: safeDurationMin,
    status: isCompleted ? 'completed' : 'ongoing',
    statusLabel: isCompleted ? 'Hoàn tất' : 'Đang chiếu',
    isUpcoming: false,
    isTheatrical,
    countryCode,
    countryName,
    ageRating: null,
    posterUrl: thumb,
    backdropUrl: backdrop,
    quality: is4k ? '4K' : 'HD',
    lang:
      typeof rawItem.vod_lang === 'string' && rawItem.vod_lang.trim()
        ? rawItem.vod_lang.trim()
        : 'Phụ đề',
    episodeCurrent: remarks || (resolvedType === 'series' ? `Tập ${episodes.length}` : 'Full'),
    rating: null,
    voteCount: null,
    imdbId: null,
    tmdbId: null,
    modifiedAt,
    source: cfg.key,
    sourceLabel: cfg.label,
    drmProtected: false,
    genres,
  };
}

function buildUrl(baseUrl, params) {
  const sep = baseUrl.includes('?') ? '&' : '?';
  return `${baseUrl}${sep}${params.toString()}`;
}

export async function getMacCmsLatest({ providerKey, category = 'latest', page = 1, limit = 24 } = {}) {
  const { cfg, baseUrl } = getProviderConfig(providerKey);
  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 24;
  const cleanCat = typeof category === 'string' ? category.trim().toLowerCase() : 'latest';
  const typeList = cfg.categories[cleanCat] || null;
  const queryTypeIds = typeList ? typeList.slice(0, 2) : [null];
  const forcedType =
    cleanCat === 'movies' ? 'movie' : cleanCat === 'series' ? 'series' : null;

  const settled = await Promise.allSettled(
    queryTypeIds.map(async (typeId) => {
      const params = new URLSearchParams({ ac: 'detail', pg: String(safePage) });
      if (typeId !== null) {
        params.set('t', String(typeId));
      }
      const payload = await fetchSafeJson(buildUrl(baseUrl, params), {
        cache: responseCache,
        cacheKey: `${cfg.key}:list:${cleanCat}:${typeId ?? 'all'}:p${safePage}`,
        ttlMs: LIST_CACHE_TTL_MS,
        providerLabel: cfg.label,
        preserveLargeIds: true,
      });
      return {
        list: Array.isArray(payload?.list) ? payload.list : [],
        total: Number(payload?.total || 0),
      };
    })
  );

  const seenIds = new Set();
  const items = [];
  let maxTotal = 0;

  for (const outcome of settled) {
    if (outcome.status !== 'fulfilled') continue;
    maxTotal = Math.max(maxTotal, outcome.value.total);
    for (const rawItem of outcome.value.list) {
      const vodId = String(rawItem?.vod_id ?? '').trim();
      if (!vodId || seenIds.has(vodId) || !isQualifiedItem(rawItem, cfg)) continue;
      const summary = buildSummaryItem(rawItem, cfg, forcedType);
      if (!summary) continue;
      seenIds.add(vodId);
      items.push(summary);
      if (items.length >= safeLimit) break;
    }
    if (items.length >= safeLimit) break;
  }

  if (items.length === 0 && settled.every((o) => o.status === 'rejected')) {
    throw settled[0].reason;
  }

  return {
    items,
    total: maxTotal || items.length,
    page: safePage,
    limit: safeLimit,
  };
}

export async function searchMacCmsTitles({ providerKey, q = '', type, page = 1, limit = 20 } = {}) {
  const { cfg, baseUrl } = getProviderConfig(providerKey);
  const keyword = typeof q === 'string' ? q.trim() : '';
  if (!keyword) {
    const category = type === 'movie' ? 'movies' : type === 'series' ? 'series' : 'latest';
    return getMacCmsLatest({ providerKey, category, page, limit });
  }

  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 20;

  if (cfg.supportsServerSearch === false) {
    const settled = await Promise.allSettled(
      ['theaters', 'international', 'movies'].map((category) =>
        getMacCmsLatest({ providerKey, category, page: safePage, limit: 24 })
      )
    );
    if (settled.every((outcome) => outcome.status === 'rejected')) {
      throw settled[0].reason;
    }

    const seenSlugs = new Set();
    const pool = [];
    for (const outcome of settled) {
      if (outcome.status !== 'fulfilled') continue;
      for (const item of outcome.value?.items || []) {
        if (!item?.slug || seenSlugs.has(item.slug)) continue;
        seenSlugs.add(item.slug);
        pool.push(item);
      }
    }

    const normalizedKeyword = normalizeSearchText(keyword);
    const matches = pool.filter((item) => {
      if (type && item.type !== type) return false;
      const haystack = normalizeSearchText(
        [
          item.title,
          item.originalTitle,
          item.synopsis,
          item.countryName,
          ...(Array.isArray(item.genres) ? item.genres.map((g) => g?.name) : []),
        ]
          .filter(Boolean)
          .join(' ')
      );
      return haystack.includes(normalizedKeyword);
    });

    return {
      items: matches.slice(0, safeLimit),
      total: matches.length,
      page: safePage,
      limit: safeLimit,
    };
  }

  const params = new URLSearchParams({
    ac: 'detail',
    pg: String(safePage),
    wd: keyword,
  });

  const payload = await fetchSafeJson(buildUrl(baseUrl, params), {
    cache: responseCache,
    cacheKey: `${cfg.key}:search:${keyword.toLowerCase()}:p${safePage}`,
    ttlMs: LIST_CACHE_TTL_MS,
    providerLabel: cfg.label,
    preserveLargeIds: true,
  });

  const list = Array.isArray(payload?.list) ? payload.list : [];
  const items = [];
  for (const rawItem of list) {
    if (!isQualifiedItem(rawItem, cfg)) continue;
    const summary = buildSummaryItem(rawItem, cfg);
    if (!summary) continue;
    if (type && summary.type !== type) continue;
    items.push(summary);
    if (items.length >= safeLimit) break;
  }

  return {
    items,
    total: Number(payload?.total || items.length),
    page: safePage,
    limit: safeLimit,
  };
}

function parseMacCmsSlug(slug) {
  const clean = typeof slug === 'string' ? slug.trim() : '';
  for (const cfg of Object.values(PROVIDERS)) {
    const prefixToken = `${cfg.prefix}:`;
    if (clean.toLowerCase().startsWith(prefixToken)) {
      const vodId = clean.slice(prefixToken.length).trim();
      if (!VOD_ID_RE.test(vodId)) {
        throw new HttpError(400, `Invalid ${cfg.label} title slug`);
      }
      return { cfg, vodId, canonicalSlug: `${cfg.prefix}:${vodId}` };
    }
  }
  throw new HttpError(400, 'Invalid MacCMS title slug');
}

const JULIANG_HOTLINK_BLOCKED_RE = /^https?:\/\/jimaoys(?:94|96)\.com\//i;

function prioritizePlayableSources(cfg, sources) {
  if (
    cfg.key !== 'juliang' ||
    !Array.isArray(sources) ||
    sources.length < 2 ||
    sources[0]?.streamType !== 'hls' ||
    !JULIANG_HOTLINK_BLOCKED_RE.test(sources[0].manifestUrl || '')
  ) {
    return sources;
  }
  const embedIdx = sources.findIndex((s) => s?.streamType === 'embed' && s.manifestUrl);
  if (embedIdx <= 0) {
    return sources;
  }
  const reordered = [
    sources[embedIdx],
    ...sources.slice(0, embedIdx),
    ...sources.slice(embedIdx + 1),
  ];
  return reordered.map((src, idx) => ({
    ...src,
    isDefault: idx === 0,
  }));
}

export async function getMacCmsTitleBySlug(slug) {
  const { cfg, vodId, canonicalSlug } = parseMacCmsSlug(slug);
  const { baseUrl } = getProviderConfig(cfg.key);
  const params = new URLSearchParams({ ac: 'detail', ids: vodId });
  const payload = await fetchSafeJson(buildUrl(baseUrl, params), {
    cache: responseCache,
    cacheKey: `${cfg.key}:detail:${vodId}`,
    ttlMs: DETAIL_CACHE_TTL_MS,
    providerLabel: cfg.label,
    preserveLargeIds: true,
  });

  const rawItem = Array.isArray(payload?.list) ? payload.list[0] : null;
  if (!rawItem || !isQualifiedItem(rawItem, cfg)) {
    throw new HttpError(404, `Title not found on ${cfg.label}`);
  }

  const episodes = parseMacCmsPlaySources(
    rawItem.vod_play_from,
    rawItem.vod_play_url,
    cfg.label,
    `${cfg.prefix}:${vodId}`,
    { displayPrefix: cfg.label }
  );
  if (episodes.length === 0) {
    throw new HttpError(404, `No playable streams found on ${cfg.label}`);
  }

  const cachedThumb = summaryThumbCache.get(canonicalSlug);
  const summary = buildSummaryItem(rawItem, cfg);
  if (!summary) {
    throw new HttpError(404, `Title not found on ${cfg.label}`);
  }

  const posterUrl = resolveHttpsImage(rawItem.vod_pic, cachedThumb?.posterUrl);
  const cachedDistinctBackdrop =
    cachedThumb?.backdropUrl && cachedThumb.backdropUrl !== cachedThumb.posterUrl
      ? cachedThumb.backdropUrl
      : null;
  const backdropUrl =
    resolveHttpsImage(rawItem.vod_pic_slide, cachedDistinctBackdrop) ||
    posterUrl ||
    cachedThumb?.backdropUrl ||
    null;
  summary.posterUrl = posterUrl;
  summary.backdropUrl = backdropUrl;

  const isSeries = summary.type === 'series';
  const maxResolution = summary.quality === '4K' ? '2160p' : '1080p';
  const episodeDtos = episodes.map((ep) => {
    const episodeId = deterministicUuid(`${cfg.key}:episode:${vodId}:${ep.episodeNumber}`);
    const episodeSlug = `${canonicalSlug}-${ep.slugSuffix}`;
    const orderedSources = prioritizePlayableSources(cfg, ep.sources);
    const defaultSource = orderedSources[0];

    macCmsEpisodeIndex.set(episodeId, {
      episodeId,
      titleId: summary.id,
      titleSlug: canonicalSlug,
      titleType: summary.type,
      episodeSlug,
      episodeNumber: ep.episodeNumber,
      manifestUrl: defaultSource.manifestUrl,
      sources: orderedSources,
      streamType: defaultSource.streamType,
      durationSeconds: (summary.durationMinutes || 0) * 60,
      isFreePreview: ep.isFreePreview,
      maxResolution,
      headers: {},
    });

    return {
      id: episodeId,
      slug: episodeSlug,
      seasonNumber: isSeries ? 1 : null,
      episodeNumber: ep.episodeNumber,
      title: ep.title,
      synopsis: null,
      durationSeconds: (summary.durationMinutes || 0) * 60,
      stillUrl: backdropUrl,
      isFreePreview: ep.isFreePreview,
      drmProtected: false,
      availableServers: orderedSources.map((s) => s.serverName),
    };
  });

  const actors = splitPeopleList(rawItem.vod_actor);
  const directors = splitPeopleList(rawItem.vod_director);
  const seasons =
    isSeries && episodeDtos.length > 0
      ? [
          {
            id: deterministicUuid(`${cfg.key}:season:${vodId}:1`),
            seasonNumber: 1,
            name: 'Mùa 1',
            synopsis: null,
            episodes: episodeDtos,
          },
        ]
      : [];

  return {
    ...summary,
    trailerUrl: null,
    actors,
    directors,
    countries: [
      {
        id: deterministicUuid(`country:${summary.countryCode}`),
        slug: summary.countryCode,
        name: summary.countryName,
      },
    ],
    episodeTotal: String(episodeDtos.length),
    showtimes: null,
    notify: null,
    alternativeNames: [],
    awards: null,
    writers: [],
    viewCount: null,
    relatedTitles: [],
    seoMeta: {
      source: cfg.key,
      vodId,
      status: summary.status,
      statusLabel: summary.statusLabel,
      isUpcoming: false,
    },
    seasons,
    episodes: episodeDtos,
  };
}

export async function getMacCmsShortDramas({ providerKey, page = 1, limit = 12 } = {}) {
  const { cfg, baseUrl } = getProviderConfig(providerKey);
  const typeIds = cfg.categories.shorts;
  if (!Array.isArray(typeIds) || typeIds.length === 0) {
    throw new HttpError(400, `Provider does not support shorts: ${providerKey}`);
  }

  const safePage = Number.isInteger(page) && page >= 1 ? page : 1;
  const safeLimit = Number.isInteger(limit) && limit >= 1 ? Math.min(limit, 50) : 12;
  const typeId = typeIds[0];
  const params = new URLSearchParams({
    ac: 'detail',
    t: String(typeId),
    pg: String(safePage),
  });

  const payload = await fetchSafeJson(buildUrl(baseUrl, params), {
    cache: responseCache,
    cacheKey: `${cfg.key}:shorts:${typeId}:p${safePage}`,
    ttlMs: LIST_CACHE_TTL_MS,
    providerLabel: cfg.label,
    preserveLargeIds: true,
  });

  const list = Array.isArray(payload?.list) ? payload.list : [];
  const seenIds = new Set();
  const items = [];

  for (const rawItem of list) {
    const vodId = String(rawItem?.vod_id ?? '').trim();
    if (!vodId || seenIds.has(vodId) || !isQualifiedItem(rawItem, cfg)) {
      continue;
    }

    const parsedEpisodes = parseMacCmsPlaySources(
      rawItem.vod_play_from,
      rawItem.vod_play_url,
      cfg.label,
      `${cfg.prefix}:${vodId}`,
      { displayPrefix: cfg.label }
    );

    const directEpisodes = [];
    for (const ep of parsedEpisodes) {
      const directSources = prioritizePlayableSources(
        cfg,
        ep.sources.filter(
          (src) =>
            (src.streamType === 'hls' || src.streamType === 'mp4') &&
            typeof src.manifestUrl === 'string' &&
            src.manifestUrl.trim()
        )
      );
      if (directSources.length === 0) {
        continue;
      }
      directEpisodes.push({
        episodeNumber: ep.episodeNumber,
        slugSuffix: ep.slugSuffix,
        isFreePreview: ep.isFreePreview,
        sources: directSources,
        defaultSource: directSources[0],
      });
    }

    if (directEpisodes.length < 2) {
      continue;
    }

    seenIds.add(vodId);
    const titleId = deterministicUuid(`${cfg.key}:title:${vodId}`);
    const titleSlug = `${cfg.prefix}:${vodId}`;
    const thumb = resolveHttpsImage(rawItem.vod_pic);
    const backdrop = resolveHttpsImage(rawItem.vod_pic_slide, thumb);
    if (thumb || backdrop) {
      summaryThumbCache.set(titleSlug, {
        posterUrl: thumb || backdrop,
        backdropUrl: backdrop || thumb,
      });
    }

    const modifiedAt = parseMacCmsTime(rawItem.vod_time);
    const parsedYear =
      parseReleaseYear(rawItem.vod_year) ??
      (modifiedAt ? parseReleaseYear(modifiedAt.slice(0, 4)) : null);
    const durationMinutes = Number.parseInt(String(rawItem.vod_duration ?? ''), 10);
    const durationSeconds =
      Number.isInteger(durationMinutes) && durationMinutes > 0 && durationMinutes <= 600
        ? durationMinutes * 60
        : 0;
    const is4k =
      (cfg.fourKTypeIds?.has(Number(rawItem.type_id)) ?? false) ||
      /4k/i.test(`${rawItem.type_name || ''} ${rawItem.vod_remarks || ''}`);
    const maxResolution = is4k ? '2160p' : '1080p';

    const episodes = directEpisodes.map((ep) => {
      const episodeId = deterministicUuid(`${cfg.key}:episode:${vodId}:${ep.episodeNumber}`);
      const episodeSlug = `${titleSlug}-${ep.slugSuffix}`;
      macCmsEpisodeIndex.set(episodeId, {
        episodeId,
        titleId,
        titleSlug,
        titleType: 'series',
        episodeSlug,
        episodeNumber: ep.episodeNumber,
        manifestUrl: ep.defaultSource.manifestUrl,
        sources: ep.sources,
        streamType: ep.defaultSource.streamType,
        durationSeconds,
        isFreePreview: ep.isFreePreview,
        maxResolution,
        headers: {},
      });

      return {
        episodeId,
        episodeNumber: ep.episodeNumber,
        label: `Tập ${ep.episodeNumber}`,
        manifestUrl: ep.defaultSource.manifestUrl,
        streamType: ep.defaultSource.streamType,
        headers: {},
      };
    });

    items.push({
      titleId,
      titleSlug,
      title: String(rawItem.vod_name).trim(),
      originalTitle:
        typeof rawItem.vod_en === 'string' && rawItem.vod_en.trim()
          ? rawItem.vod_en.trim()
          : typeof rawItem.vod_sub === 'string' && rawItem.vod_sub.trim()
            ? rawItem.vod_sub.trim()
            : null,
      synopsis: normalizeSynopsis(rawItem.vod_content || rawItem.vod_blurb),
      posterUrl: thumb,
      backdropUrl: backdrop,
      releaseYear: parsedYear,
      countryCode: 'trung-quoc',
      countryName: 'Trung Quốc',
      episodes,
    });

    if (items.length >= safeLimit) {
      break;
    }
  }

  return items;
}

export function resolveMacCmsEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return macCmsEpisodeIndex.get(episodeId) || null;
}

export function clearMacCmsCache() {
  responseCache.clear();
  macCmsEpisodeIndex.clear();
  summaryThumbCache.clear();
}

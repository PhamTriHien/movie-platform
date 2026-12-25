import { localizeCatalogTitles } from '../metadata/title-translation.service.js';
import { env } from '../../config/env.js';
import { ACFUN_SOURCE_KEYS, ACFUN_SOURCES } from './acfun.live.js';
import { hasAnyAiSourceConfigured } from './ai-films.live.js';
import {
  BILIBILI_SOURCE_KEYS,
  BILIBILI_SOURCES,
  getBilibiliFilms,
  isBilibiliSource,
  isBilibiliUgcSource,
} from './bilibili.live.js';
import { DAILYMOTION_CHANNEL_SOURCES, isDailymotionChannelSource } from './dailymotion.live.js';
import { ARCHIVE_COLLECTION_SOURCES, isArchiveCollectionSource } from './internet-archive.live.js';
import {
  getMacCmsLatest,
  hasMacCmsServerSearch,
  MACCMS_PROVIDER_KEYS,
  MACCMS_PROVIDERS_META,
} from './maccms.live.js';
import { getK20Films, isK20Source, K20_SOURCE_KEYS, K20_SOURCES } from './k20-anime.live.js';
import { NASA_SOURCES } from './nasa.live.js';
import { isOdyseeSource, ODYSEE_SOURCES } from './odysee.live.js';
import { isPeerTubeInstanceSource, PEERTUBE_INSTANCE_SOURCES } from './peertube.live.js';
import { matchesSearchKeyword } from './provider-utils.js';
import { countryMatchesFilter, matchesCanonicalGenre } from './taxonomy.js';
import { normalizeTitleSummary } from './source-normalizer.js';
import { getVimeoFilms, isVimeoSource, VIMEO_SOURCES } from './vimeo.live.js';
import { getWikimediaFilms, isWikimediaSource, WIKIMEDIA_SOURCES } from './wikimedia.live.js';
import { getYouTubeFilms, isYouTubeSource, YOUTUBE_SOURCES } from './youtube.live.js';
import {
  searchableTitleCatalog,
  mergeAndDeduplicateItems,
  applySearchSort,
  indexItems,
} from './aggregator.state.js';

function buildSourceTargetLangMap() {
  const map = new Map([
    ['phimapi', 'vi'],
    ['nguonc', 'vi'],
    ['vsmov', 'vi'],
    ['ophim', 'vi'],
  ]);

  for (const key of K20_SOURCE_KEYS) {
    map.set(key, 'vi');
  }
  for (const key of MACCMS_PROVIDER_KEYS) {
    map.set(key, 'zh-CN');
  }
  for (const key of BILIBILI_SOURCE_KEYS) {
    map.set(key, 'zh-CN');
  }
  for (const key of ACFUN_SOURCE_KEYS) {
    map.set(key, 'zh-CN');
  }

  for (const src of YOUTUBE_SOURCES) {
    const langLower = String(src.lang || '').toLowerCase();
    if (src.countryCode === 'viet-nam' || langLower.includes('việt') || langLower === 'vietsub') {
      map.set(src.key, 'vi');
    } else if (src.countryCode === 'han-quoc') {
      map.set(src.key, 'ko');
    } else if (src.countryCode === 'nhat-ban') {
      map.set(src.key, 'ja');
    } else if (src.countryCode === 'nga') {
      map.set(src.key, 'ru');
    } else {
      map.set(src.key, 'en');
    }
  }

  for (const src of DAILYMOTION_CHANNEL_SOURCES) {
    const labelStr = String(src.label || '');
    if (
      src.countryCode === 'viet-nam' ||
      /vietsub|lồng tiếng|thuyết minh|việt|vtv|thvl|uslt/i.test(labelStr)
    ) {
      map.set(src.key, 'vi');
    } else if (
      src.countryCode === 'trung-quoc' ||
      src.countryCode === 'hong-kong' ||
      src.countryCode === 'dai-loan'
    ) {
      map.set(src.key, 'zh-CN');
    } else if (src.countryCode === 'nhat-ban') {
      map.set(src.key, 'ja');
    } else if (src.countryCode === 'han-quoc') {
      map.set(src.key, 'ko');
    } else if (src.countryCode === 'thai-lan') {
      map.set(src.key, 'th');
    } else {
      map.set(src.key, 'en');
    }
  }

  for (const src of ARCHIVE_COLLECTION_SOURCES) {
    if (src.countryCode === 'nga') {
      map.set(src.key, 'ru');
    } else if (src.countryCode === 'nhat-ban') {
      map.set(src.key, 'ja');
    } else if (src.countryCode === 'han-quoc') {
      map.set(src.key, 'ko');
    } else if (src.countryCode === 'thai-lan') {
      map.set(src.key, 'th');
    } else {
      map.set(src.key, 'en');
    }
  }

  for (const src of PEERTUBE_INSTANCE_SOURCES) {
    if (/peervideo\.ru|santic-zombie\.ru/i.test(src.host)) {
      map.set(src.key, 'ru');
    } else if (/slat\.org/i.test(src.host)) {
      map.set(src.key, 'zh-CN');
    } else {
      map.set(src.key, 'en');
    }
  }

  return map;
}

const SOURCE_TARGET_LANG_MAP = buildSourceTargetLangMap();

export function resolveSourceTargetLanguage(sourceKey) {
  if (typeof sourceKey !== 'string' || !sourceKey.trim()) {
    return null;
  }
  return SOURCE_TARGET_LANG_MAP.get(sourceKey.trim().toLowerCase()) ?? null;
}

const FEATURED_SOURCE_KEYS = new Set([
  'phimapi',
  'nguonc',
  'vsmov',
  'k20_anime',
  'suoni',
  'zuid',
  'rycj',
  'modu',
  'changzhang',
  'bilibili',
  'yt_muse_vn',
  'yt_vtv_giaitri',
  'dailymotion',
  'peertube',
  'archive',
  'ai',
  'odysee',
  'vimeo',
]);

function inferPeerTubeLang(host) {
  const clean = String(host || '').toLowerCase();
  if (/peervideo\.ru|santic-zombie\.ru|22x22\.ru/.test(clean)) return 'ru';
  if (/slat\.org/.test(clean)) return 'zh';
  if (/\.fr$|tedomum|domainepublic|indymotion|futuretic|cemea/.test(clean)) return 'fr';
  if (/kh-berlin|tchncs/.test(clean)) return 'de';
  if (/kinowolnosc/.test(clean)) return 'pl';
  if (/peertube\.uno/.test(clean)) return 'it';
  return 'en';
}

function inferArchiveLang(item) {
  switch (item?.countryCode) {
    case 'nga':
      return 'ru';
    case 'nhat-ban':
      return 'ja';
    case 'han-quoc':
      return 'ko';
    case 'thai-lan':
      return 'th';
    case 'duc':
      return 'de';
    case 'phap':
      return 'fr';
    case 'ha-lan':
      return 'nl';
    case 'hong-kong':
      return 'zh';
    default:
      return 'en';
  }
}

function inferDailymotionLang(item) {
  const label = String(item?.label || '');
  if (
    item?.countryCode === 'viet-nam' ||
    /vietsub|lồng tiếng|thuyết minh|việt|vtv|thvl|uslt/i.test(label)
  ) {
    return 'vi';
  }
  if (
    item?.countryCode === 'trung-quoc' ||
    item?.countryCode === 'hong-kong' ||
    item?.countryCode === 'dai-loan'
  ) {
    return 'zh';
  }
  if (item?.countryCode === 'nhat-ban') return 'ja';
  if (item?.countryCode === 'han-quoc') return 'ko';
  if (item?.countryCode === 'thai-lan') return 'th';
  return 'en';
}

function inferYouTubeLang(item) {
  const langLower = String(item?.lang || '').toLowerCase();
  if (
    item?.countryCode === 'viet-nam' ||
    langLower.includes('việt') ||
    langLower === 'vietsub' ||
    langLower === 'lồng tiếng'
  ) {
    return 'vi';
  }
  if (item?.countryCode === 'han-quoc') return 'ko';
  if (item?.countryCode === 'nhat-ban') return 'ja';
  if (item?.countryCode === 'nga') return 'ru';
  if (item?.countryCode === 'phap') return 'fr';
  return 'en';
}

function buildSourceMetaByKey() {
  const map = new Map();
  const register = (key, meta) => {
    map.set(key, {
      ...meta,
      isFeatured: FEATURED_SOURCE_KEYS.has(key),
    });
  };

  register('phimapi', {
    family: 'vi-cinema',
    familyLabel: 'Phim Việt & Quốc Tế',
    contentLanguage: 'vi',
    playbackMode: 'native',
    posterAspect: 'portrait',
    parentSource: null,
  });
  register('nguonc', {
    family: 'vi-cinema',
    familyLabel: 'Phim Việt & Quốc Tế',
    contentLanguage: 'vi',
    playbackMode: 'hybrid',
    posterAspect: 'portrait',
    parentSource: null,
  });
  register('vsmov', {
    family: 'vi-cinema',
    familyLabel: 'Phim Việt & Quốc Tế',
    contentLanguage: 'vi',
    playbackMode: 'hybrid',
    posterAspect: 'portrait',
    parentSource: null,
  });
  register('ophim', {
    family: 'vi-cinema',
    familyLabel: 'Phim Việt & Quốc Tế',
    contentLanguage: 'vi',
    playbackMode: 'native',
    posterAspect: 'portrait',
    parentSource: null,
  });

  for (const key of MACCMS_PROVIDER_KEYS) {
    register(key, {
      family: 'maccms',
      familyLabel: 'Kho Phim Châu Á & 4K',
      contentLanguage: 'zh',
      playbackMode: 'hybrid',
      posterAspect: 'portrait',
      parentSource: null,
    });
  }

  register('archive', {
    family: 'archive',
    familyLabel: 'Kho Kinh Điển (Archive)',
    contentLanguage: 'en',
    playbackMode: 'native',
    posterAspect: 'landscape',
    parentSource: null,
  });
  for (const item of ARCHIVE_COLLECTION_SOURCES) {
    register(item.key, {
      family: 'archive',
      familyLabel: 'Kho Kinh Điển (Archive)',
      contentLanguage: inferArchiveLang(item),
      playbackMode: 'native',
      posterAspect: 'landscape',
      parentSource: 'archive',
    });
  }

  register('peertube', {
    family: 'peertube',
    familyLabel: 'PeerTube Độc Lập',
    contentLanguage: 'en',
    playbackMode: 'hybrid',
    posterAspect: 'landscape',
    parentSource: null,
  });
  for (const item of PEERTUBE_INSTANCE_SOURCES) {
    register(item.key, {
      family: 'peertube',
      familyLabel: 'PeerTube Độc Lập',
      contentLanguage: inferPeerTubeLang(item.host),
      playbackMode: 'hybrid',
      posterAspect: 'landscape',
      parentSource: 'peertube',
    });
  }

  register('dailymotion', {
    family: 'dailymotion',
    familyLabel: 'Dailymotion',
    contentLanguage: 'vi',
    playbackMode: 'embed',
    posterAspect: 'landscape',
    parentSource: null,
  });
  for (const item of DAILYMOTION_CHANNEL_SOURCES) {
    register(item.key, {
      family: 'dailymotion',
      familyLabel: 'Dailymotion',
      contentLanguage: inferDailymotionLang(item),
      playbackMode: 'embed',
      posterAspect: 'landscape',
      parentSource: 'dailymotion',
    });
  }

  register('ai', {
    family: 'ai-cinema',
    familyLabel: 'Phim AI Tuyển Chọn',
    contentLanguage: 'multi',
    playbackMode: 'hybrid',
    posterAspect: 'landscape',
    parentSource: null,
  });

  for (const item of ODYSEE_SOURCES) {
    register(item.key, {
      family: 'odysee',
      familyLabel: 'Odysee',
      contentLanguage: 'en',
      playbackMode: 'hybrid',
      posterAspect: 'landscape',
      parentSource: item.key === 'odysee' ? null : 'odysee',
    });
  }

  for (const item of VIMEO_SOURCES) {
    register(item.key, {
      family: 'vimeo',
      familyLabel: 'Vimeo Tuyển Chọn',
      contentLanguage: 'en',
      playbackMode: 'embed',
      posterAspect: 'landscape',
      parentSource: item.key === 'vimeo' ? null : 'vimeo',
    });
  }

  for (const item of NASA_SOURCES) {
    register(item.key, {
      family: 'nasa',
      familyLabel: 'NASA & Vũ Trụ',
      contentLanguage: 'en',
      playbackMode: 'native',
      posterAspect: 'landscape',
      parentSource: item.key === 'nasa' ? null : 'nasa',
    });
  }

  for (const item of WIKIMEDIA_SOURCES) {
    register(item.key, {
      family: 'wikimedia',
      familyLabel: 'Wikimedia Kinh Điển',
      contentLanguage: 'en',
      playbackMode: 'native',
      posterAspect: 'landscape',
      parentSource: item.key === 'wikimedia' ? null : 'wikimedia',
    });
  }

  for (const item of ACFUN_SOURCES) {
    register(item.key, {
      family: 'acfun',
      familyLabel: 'AcFun',
      contentLanguage: 'zh',
      playbackMode: 'native',
      posterAspect: 'landscape',
      parentSource: item.key === 'acfun' ? null : 'acfun',
    });
  }

  for (const item of BILIBILI_SOURCES) {
    register(item.key, {
      family: 'bilibili',
      familyLabel: 'Bilibili & Hoa Ngữ',
      contentLanguage: item.countryCode === 'nhat-ban' ? 'ja' : 'zh',
      playbackMode: 'hybrid',
      posterAspect: item.mode === 'ugc' ? 'landscape' : 'portrait',
      parentSource: item.key === 'bilibili' ? null : 'bilibili',
    });
  }

  for (const item of K20_SOURCES) {
    register(item.key, {
      family: 'anime-vi',
      familyLabel: 'Anime Vietsub',
      contentLanguage: 'vi',
      playbackMode: 'native',
      posterAspect: 'portrait',
      parentSource: item.key === 'k20_anime' ? null : 'k20_anime',
    });
  }

  register('youtube', {
    family: 'youtube',
    familyLabel: 'YouTube Chính Thức',
    contentLanguage: 'multi',
    playbackMode: 'embed',
    posterAspect: 'landscape',
    parentSource: null,
  });
  for (const item of YOUTUBE_SOURCES) {
    register(item.key, {
      family: 'youtube',
      familyLabel: 'YouTube Chính Thức',
      contentLanguage: inferYouTubeLang(item),
      playbackMode: 'embed',
      posterAspect: 'landscape',
      parentSource: 'youtube',
    });
  }

  return map;
}

export const SOURCE_META_BY_KEY = buildSourceMetaByKey();

function withSourceMeta(entry) {
  const meta = SOURCE_META_BY_KEY.get(entry.key) || {
    family: 'other',
    familyLabel: 'Nguồn Khác',
    contentLanguage: 'multi',
    playbackMode: 'native',
    posterAspect: 'portrait',
    isFeatured: false,
    parentSource: null,
  };
  return {
    ...entry,
    family: meta.family,
    familyLabel: meta.familyLabel,
    contentLanguage: meta.contentLanguage,
    playbackMode: meta.playbackMode,
    posterAspect: meta.posterAspect,
    isFeatured: meta.isFeatured,
    parentSource: meta.parentSource,
  };
}

export function matchesSourceFilter(itemSource, cleanSource) {
  const requested = typeof cleanSource === 'string' ? cleanSource.trim().toLowerCase() : 'all';
  if (!requested || requested === 'all') {
    return true;
  }
  const actual = typeof itemSource === 'string' ? itemSource.trim().toLowerCase() : '';
  if (!actual) {
    return false;
  }
  if (actual === requested) {
    return true;
  }
  const meta = SOURCE_META_BY_KEY.get(actual);
  if (!meta) {
    return false;
  }
  return meta.parentSource === requested || meta.family === requested;
}

export function matchesCategoryFilter(item, cleanCategory) {
  if (!item || typeof item !== 'object') {
    return false;
  }
  const cat = typeof cleanCategory === 'string' ? cleanCategory.trim().toLowerCase() : 'latest';
  switch (cat) {
    case '':
    case 'latest':
    case 'top-rated':
      return true;
    case 'movies':
      return item.type === 'movie';
    case 'series':
      return item.type === 'series';
    case 'animation':
      return matchesCanonicalGenre(item.genres, 'hoat-hinh');
    case 'tv-shows':
      return (
        matchesCanonicalGenre(item.genres, 'tv-shows') ||
        matchesCanonicalGenre(item.genres, 'truyen-hinh-thuc-te')
      );
    case 'vietnam':
      return Boolean(item.countryCode) && countryMatchesFilter(item.countryCode, 'viet-nam');
    case 'international':
      return !item.countryCode || !countryMatchesFilter(item.countryCode, 'viet-nam');
    case 'theaters':
      return Boolean(item.isTheatrical);
    case 'upcoming':
      return Boolean(item.isUpcoming || item.status === 'upcoming');
    case 'archive': {
      const slug = String(item.slug || '').toLowerCase();
      return (
        item.source === 'archive' ||
        isArchiveCollectionSource(item.source) ||
        slug.startsWith('ia:')
      );
    }
    case 'ai':
      return (
        item.source === 'ai' ||
        String(item.slug || '').startsWith('ai:') ||
        matchesCanonicalGenre(item.genres, 'phim-ai')
      );
    case 'ultra-hd':
      return (
        /\b(?:4k|uhd|2k)\b/i.test(String(item.quality || '')) ||
        ['vsmov', 'suoni', 'zuid', 'niuniu', 'sdzy', 'yzzy'].includes(item.source)
      );
    case 'china':
      return (
        (Boolean(item.countryCode) && countryMatchesFilter(item.countryCode, 'trung-quoc')) ||
        isBilibiliSource(item.source) ||
        ['changzhang', 'hongniu', 'lzi', 'ikun'].includes(item.source)
      );
    case 'asia':
      return (
        (Boolean(item.countryCode) &&
          ['trung-quoc', 'han-quoc', 'nhat-ban', 'thai-lan', 'dai-loan', 'hong-kong', 'an-do'].some(
            (c) => countryMatchesFilter(item.countryCode, c)
          )) ||
        ['ffzy', 'wujin', 'rycj', 'bfzy', 'dytt'].includes(item.source)
      );
    case 'indie':
      return (
        ['peertube', 'dailymotion', 'youtube'].includes(item.source) ||
        isPeerTubeInstanceSource(item.source) ||
        isDailymotionChannelSource(item.source) ||
        isYouTubeSource(item.source) ||
        isOdyseeSource(item.source) ||
        isVimeoSource(item.source)
      );
    default:
      return true;
  }
}

export function getCatalogSourcesStatus() {
  const rawSources = [
    {
      key: 'phimapi',
      label: 'KKPhim',
      available: Boolean(env.phimApiBaseUrl),
      titleCount: null,
    },
    {
      key: 'nguonc',
      label: 'Nguồn C',
      available: Boolean(env.nguoncBaseUrl),
      titleCount: null,
    },
    {
      key: 'vsmov',
      label: 'Phim4K',
      available: Boolean(env.vsmovBaseUrl),
      titleCount: null,
    },
    {
      key: 'suoni',
      label: 'SuoNi 4K',
      available: Boolean(env.suoniBaseUrl),
      titleCount: null,
    },
    {
      key: 'zuid',
      label: 'ZuiDa 4K',
      available: Boolean(env.zuidBaseUrl),
      titleCount: null,
    },
    {
      key: 'sdzy',
      label: 'ShanDian 4K',
      available: Boolean(env.sdzyBaseUrl),
      titleCount: null,
    },
    {
      key: 'niuniu',
      label: 'NiuNiu 4K',
      available: Boolean(env.niuniuBaseUrl),
      titleCount: null,
    },
    {
      key: 'wujin',
      label: 'WuJin Netflix',
      available: Boolean(env.wujinBaseUrl),
      titleCount: null,
    },
    {
      key: 'rycj',
      label: 'RuYi Cinema',
      available: Boolean(env.rycjBaseUrl),
      titleCount: null,
    },
    {
      key: 'bfzy',
      label: 'BaoFeng',
      available: Boolean(env.bfzyBaseUrl),
      titleCount: null,
    },
    {
      key: 'lzi',
      label: 'LiangZi',
      available: Boolean(env.lziBaseUrl),
      titleCount: null,
    },
    {
      key: 'dytt',
      label: 'DYTT Cinema',
      available: Boolean(env.dyttBaseUrl),
      titleCount: null,
    },
    {
      key: 'modu',
      label: 'MoDu Anime',
      available: Boolean(env.moduBaseUrl),
      titleCount: null,
    },
    {
      key: 'yzzy',
      label: 'YouZhi HD',
      available: Boolean(env.yzzyBaseUrl),
      titleCount: null,
    },
    {
      key: 'hongniu',
      label: 'HongNiu HD',
      available: Boolean(env.hongniuBaseUrl),
      titleCount: null,
    },
    {
      key: 'ffzy',
      label: 'FeiFan',
      available: Boolean(env.ffzyBaseUrl),
      titleCount: null,
    },
    {
      key: 'ikun',
      label: 'iKun',
      available: Boolean(env.ikunBaseUrl),
      titleCount: null,
    },
    {
      key: 'archive',
      label: 'Kinh điển quốc tế',
      available: Boolean(env.archiveBaseUrl),
      titleCount: null,
    },
    {
      key: 'peertube',
      label: 'PeerTube',
      available: Boolean(env.peerTubeSearchBaseUrl),
      titleCount: null,
    },
    {
      key: 'dailymotion',
      label: 'Dailymotion',
      available: Boolean(env.dailymotionApiBaseUrl),
      titleCount: null,
    },
    {
      key: 'ai',
      label: 'Phim AI',
      available: hasAnyAiSourceConfigured(),
      titleCount: null,
    },
  ];

  const coreKeys = new Set(rawSources.map((s) => s.key));
  for (const meta of MACCMS_PROVIDERS_META) {
    if (coreKeys.has(meta.key)) continue;
    rawSources.push({
      key: meta.key,
      label: meta.label,
      available: Boolean(env[meta.envKey]),
      titleCount: null,
    });
  }

  const appendSources = (list, available) => {
    for (const item of list) {
      rawSources.push({
        key: item.key,
        label: item.label,
        available,
        titleCount: null,
      });
    }
  };

  appendSources(PEERTUBE_INSTANCE_SOURCES, Boolean(env.peerTubeSearchBaseUrl));
  appendSources(ARCHIVE_COLLECTION_SOURCES, Boolean(env.archiveBaseUrl));
  appendSources(DAILYMOTION_CHANNEL_SOURCES, Boolean(env.dailymotionApiBaseUrl));
  appendSources(ODYSEE_SOURCES, Boolean(env.odyseeApiBaseUrl));
  appendSources(VIMEO_SOURCES, Boolean(env.vimeoApiBaseUrl));
  appendSources(NASA_SOURCES, Boolean(env.nasaApiBaseUrl));
  appendSources(WIKIMEDIA_SOURCES, Boolean(env.wikimediaApiBaseUrl));
  appendSources(ACFUN_SOURCES, Boolean(env.acfunBaseUrl));
  appendSources(BILIBILI_SOURCES, Boolean(env.bilibiliApiBaseUrl));
  appendSources(K20_SOURCES, Boolean(env.k20AnimeBaseUrl));
  appendSources(YOUTUBE_SOURCES, Boolean(env.youtubeFeedBaseUrl));

  if (env.ophimBaseUrl) {
    rawSources.push({
      key: 'ophim',
      label: 'OPhim',
      available: true,
      titleCount: null,
    });
  }

  return rawSources.map(withSourceMeta);
}

export function rawSlugSearchText(slug) {
  return String(slug || '')
    .replace(/^[a-z0-9]+:/i, '')
    .replace(/[-_]+/g, ' ')
    .trim();
}

export function searchIndexedCatalog({
  queryVariants,
  source = 'all',
  type,
  genre,
  country,
  year,
  limit = 24,
}) {
  if (!Array.isArray(queryVariants) || queryVariants.length === 0) {
    return [];
  }
  const cleanSource = typeof source === 'string' && source.trim() ? source.trim().toLowerCase() : 'all';
  const hits = [];
  for (const item of searchableTitleCatalog.values()) {
    if (!matchesSourceFilter(item.source, cleanSource)) continue;
    if (type && item.type !== type) continue;
    if (genre && !matchesCanonicalGenre(item.genres, genre)) continue;
    if (country && (!item.countryCode || !countryMatchesFilter(item.countryCode, country))) continue;
    if (year !== undefined && item.releaseYear !== year) continue;
    if (
      !matchesSearchKeyword(
        [item.title, item.originalTitle, rawSlugSearchText(item.slug)],
        queryVariants
      )
    ) {
      continue;
    }
    hits.push(item);
    if (hits.length >= limit * 2) {
      break;
    }
  }
  return hits;
}

export function isLocallyFilteredSource(cleanSource) {
  if (isVimeoSource(cleanSource) || isWikimediaSource(cleanSource)) return true;
  if (isK20Source(cleanSource) || isYouTubeSource(cleanSource)) return true;
  if (isBilibiliSource(cleanSource) && !isBilibiliUgcSource(cleanSource)) return true;
  if (MACCMS_PROVIDER_KEYS.includes(cleanSource) && !hasMacCmsServerSearch(cleanSource)) return true;
  return false;
}

export async function fetchLocalPoolForSource({
  cleanSource,
  queryInfo,
  type,
  genre,
  country,
  parsedYear,
  sort,
  safePage,
  safeLimit,
}) {
  const rawPool = [];
  if (MACCMS_PROVIDER_KEYS.includes(cleanSource)) {
    const settled = await Promise.allSettled(
      ['theaters', 'international', 'movies'].map((cat) =>
        getMacCmsLatest({ providerKey: cleanSource, category: cat, page: safePage, limit: 24 })
      )
    );
    if (settled.every((o) => o.status === 'rejected')) {
      throw settled[0].reason;
    }
    for (const outcome of settled) {
      if (outcome.status === 'fulfilled' && Array.isArray(outcome.value?.items)) {
        rawPool.push(...outcome.value.items);
      }
    }
  } else if (isBilibiliSource(cleanSource)) {
    const tasks = [
      getBilibiliFilms({
        sourceKey: cleanSource,
        q: '',
        page: safePage,
        limit: Math.min(Math.max(safeLimit * 2, 36), 50),
      }),
    ];
    if (cleanSource === 'bilibili' && queryInfo.byLang['zh-CN']) {
      tasks.push(
        getBilibiliFilms({
          sourceKey: 'bilibili',
          q: queryInfo.byLang['zh-CN'],
          page: safePage,
          limit: safeLimit,
        })
      );
    }
    const settled = await Promise.allSettled(tasks);
    if (settled[0].status === 'rejected' && (settled.length === 1 || settled[1].status === 'rejected')) {
      throw settled[0].reason;
    }
    for (const outcome of settled) {
      if (outcome.status === 'fulfilled' && Array.isArray(outcome.value?.items)) {
        rawPool.push(...outcome.value.items);
      }
    }
  } else if (cleanSource === 'youtube' || isYouTubeSource(cleanSource)) {
    const res = await getYouTubeFilms({
      sourceKey: cleanSource === 'youtube' ? 'yt_muse_vn' : cleanSource,
      q: '',
      page: 1,
      limit: 50,
    });
    rawPool.push(...(res.items || []));
  } else if (isK20Source(cleanSource)) {
    const res = await getK20Films({ sourceKey: cleanSource, q: '', page: 1, limit: 50 });
    rawPool.push(...(res.items || []));
  } else if (isVimeoSource(cleanSource)) {
    const res = await getVimeoFilms({ sourceKey: cleanSource, q: '', page: safePage, limit: 50 });
    rawPool.push(...(res.items || []));
  } else if (isWikimediaSource(cleanSource)) {
    const res = await getWikimediaFilms({ sourceKey: cleanSource, q: '', page: 1, limit: 50 });
    rawPool.push(...(res.items || []));
  }

  const dedupedPool = mergeAndDeduplicateItems([], rawPool).filter(
    (item) => !type || item.type === type
  );
  const localizedPool = (await localizeCatalogTitles(dedupedPool, { maxUncached: 60 })).map((item) =>
    normalizeTitleSummary(item)
  );
  const indexedHits =
    safePage === 1
      ? searchIndexedCatalog({
          queryVariants: queryInfo.variants,
          source: cleanSource,
          type,
          genre,
          country,
          year: parsedYear,
          limit: safeLimit,
        })
      : [];
  const merged = mergeAndDeduplicateItems(localizedPool, indexedHits);

  const matches = merged.filter((item) => {
    if (type && item.type !== type) return false;
    if (genre && !matchesCanonicalGenre(item.genres, genre)) return false;
    if (country && item.countryCode && !countryMatchesFilter(item.countryCode, country)) return false;
    if (parsedYear !== undefined && item.releaseYear !== parsedYear) return false;
    const genreNames = Array.isArray(item.genres) ? item.genres.map((g) => g?.name) : [];
    return matchesSearchKeyword(
      [item.title, item.originalTitle, item.synopsis, item.countryName, ...genreNames],
      queryInfo.variants
    );
  });

  const sorted = applySearchSort(matches, {
    sort,
    hasQuery: true,
    queryVariants: queryInfo.variants,
  });
  const useClientOffset =
    cleanSource === 'youtube' ||
    isYouTubeSource(cleanSource) ||
    isK20Source(cleanSource) ||
    isWikimediaSource(cleanSource);
  const offset = useClientOffset ? (safePage - 1) * safeLimit : 0;
  const pageItems = sorted.slice(offset, offset + safeLimit);
  indexItems(pageItems);

  return {
    items: pageItems,
    total: sorted.length,
    page: safePage,
    limit: safeLimit,
  };
}

export function matchesAggregatedGenreFilter(item, cleanGenre, { hasQuery, phimGenre, ncGenre, vsGenre }) {
  if (!cleanGenre) {
    return true;
  }
  const itemGenres = Array.isArray(item.genres) ? item.genres : [];
  if (hasQuery && itemGenres.length === 0) {
    return false;
  }
  if (!hasQuery && itemGenres.length === 0) {
    return item.source === 'phimapi' || item.source === 'nguonc' || item.source === 'vsmov';
  }
  if (matchesCanonicalGenre(itemGenres, cleanGenre)) {
    return true;
  }
  if (item.source === 'phimapi' && phimGenre) {
    return matchesCanonicalGenre(itemGenres, phimGenre);
  }
  if (item.source === 'nguonc' && ncGenre) {
    return matchesCanonicalGenre(itemGenres, ncGenre);
  }
  if (item.source === 'vsmov' && vsGenre) {
    return matchesCanonicalGenre(itemGenres, vsGenre);
  }
  return false;
}

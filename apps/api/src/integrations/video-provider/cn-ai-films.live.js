import { HttpError } from '../../common/errors.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import {
  createBoundedMap,
  createTtlCache,
  deterministicUuid,
  fetchSafeJson,
  formatReleaseLabel,
  isHttpsUrl,
  matchesSearchKeyword,
  normalizeDurationFromSeconds,
  normalizeSynopsis,
  parseReleaseYear,
  resolveHttpsImage,
  toArray,
} from './provider-utils.js';

const LIST_CACHE_TTL_MS = 5 * 60 * 1000;
const DETAIL_CACHE_TTL_MS = 5 * 60 * 1000;
const PAGE_FETCH_TIMEOUT_MS = 8000;

const VOD_ID_RE = /^\d{1,12}$/;
const ACFUN_ID_RE = /^\d{4,12}$/;

const CN_AI_SIGNAL_RE =
  /(?:ai漫剧|ai短剧|ai动画|ai动漫|ai短片|ai电影|ai微电影|ai生成|aigc|可灵|即梦|海螺ai|vidu|kling|sora|runway|midjourney|ai版|\bai\b.*(?:剧|片|漫|影))/i;

export const EXCLUDE_CN_TITLE_RE =
  /(?:擦边|伦理|福利|色情|情色|里番|成人|无码|porn|nsfw|adult|xxx|nude|教程|教学|评测|测评|下载|安装|新闻|治理|提示词|变现|副业|卖课|搬运)/i;

const ACFUN_DEFAULT_QUERIES = ['AI短片', 'AI电影', 'AI漫剧'];

export const ACFUN_USER_AGENT =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

export const CN_MACCMS_SITES = [
  { key: 'bfzy', label: 'BaoFeng AI', envKey: 'cnAiBfzyBaseUrl', typeIds: [68] },
  { key: 'lzi', label: 'LiangZi AI', envKey: 'cnAiLziBaseUrl', typeIds: [52] },
  { key: 'modu', label: 'MoDu AI', envKey: 'cnAiModuBaseUrl', typeIds: [42] },
  { key: 'mtzy', label: 'MaoTai AI', envKey: 'cnAiMtzyBaseUrl', typeIds: [54, 56] },
  { key: 'wujin', label: 'WuJin AI', envKey: 'cnAiWujinBaseUrl', typeIds: [63] },
  { key: 'guangsu', label: 'GuangSu AI', envKey: 'cnAiGuangsuBaseUrl', typeIds: [52] },
  { key: 'jinying', label: 'JinYing AI', envKey: 'cnAiJinyingBaseUrl', typeIds: [48] },
  { key: 'subo', label: 'SuBo AI', envKey: 'cnAiSuboBaseUrl', typeIds: [45] },
  { key: 'bdzy', label: 'BaiDu AI', envKey: 'cnAiBdzyBaseUrl', typeIds: [54] },
  { key: 'xinlang', label: 'XinLang AI', envKey: 'cnAiXinlangBaseUrl', typeIds: [57] },
  { key: 'yzzy', label: 'YouZhi AI', envKey: 'cnAiYzzyBaseUrl', typeIds: [117] },
];

const responseCache = createTtlCache(300, { bypassOnRefresh: true });
const cnEpisodeIndex = createBoundedMap(3000);
const summaryThumbCache = createBoundedMap(1500);

export function hasConfiguredCnAiSources() {
  return CN_MACCMS_SITES.some((site) => Boolean(env[site.envKey])) || Boolean(env.cnAiAcfunBaseUrl);
}

export function formatEpochMillis(msValue) {
  const ms = Number(msValue);
  if (!Number.isFinite(ms) || ms <= 0) {
    return {
      releaseYear: null,
      releaseMonth: null,
      releaseDate: null,
      modifiedAt: null,
    };
  }
  const date = new Date(ms);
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

export function parseMacCmsTime(rawTime) {
  if (typeof rawTime !== 'string') {
    return null;
  }
  const trimmed = rawTime.trim();
  if (!trimmed) {
    return null;
  }
  const normalized = /^\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2}$/.test(trimmed)
    ? `${trimmed.replace(' ', 'T')}+08:00`
    : trimmed;
  const parsed = new Date(normalized);
  return Number.isNaN(parsed.getTime()) ? null : parsed.toISOString();
}

export function parseColonDuration(rawValue) {
  if (typeof rawValue === 'number' && Number.isFinite(rawValue)) {
    return Math.max(0, Math.round(rawValue));
  }
  if (typeof rawValue !== 'string') {
    return 0;
  }
  const trimmed = rawValue.trim();
  if (!trimmed) {
    return 0;
  }
  if (/^\d+$/.test(trimmed)) {
    return Number.parseInt(trimmed, 10);
  }
  const parts = trimmed.split(':').map((part) => Number.parseInt(part, 10));
  if (parts.some((n) => !Number.isFinite(n) || n < 0)) {
    return 0;
  }
  if (parts.length === 2) {
    return parts[0] * 60 + parts[1];
  }
  if (parts.length === 3) {
    return parts[0] * 3600 + parts[1] * 60 + parts[2];
  }
  return 0;
}

export function splitPeopleList(rawValue) {
  if (Array.isArray(rawValue)) {
    return rawValue.map((item) => String(item || '').trim()).filter(Boolean);
  }
  if (typeof rawValue !== 'string') {
    return [];
  }
  const trimmed = rawValue.trim();
  if (!trimmed) {
    return [];
  }
  const hasCjk = /[\u4e00-\u9fff]/.test(trimmed);
  const splitter = hasCjk ? /[,，、/|\s]+/ : /[,，、/|]+/;
  return trimmed
    .split(splitter)
    .map((item) => item.trim())
    .filter((item) => item && !/^(内详|未知|暂无|n\/a)$/i.test(item));
}

function aiGenres() {
  return [
    {
      id: deterministicUuid('genre:phim-ai'),
      slug: 'phim-ai',
      name: 'Phim AI',
    },
  ];
}

function buildCnAiSummary({
  seedKey,
  slug,
  type = 'movie',
  title,
  originalTitle = null,
  synopsis,
  releaseYear = null,
  releaseDate = null,
  releaseMonth = null,
  durationSeconds = 0,
  status = 'completed',
  statusLabel = 'Hoàn tất',
  posterUrl = null,
  backdropUrl = null,
  quality = 'HD',
  lang = 'Tiếng Trung',
  episodeCurrent = 'Full',
  modifiedAt = null,
  source = 'ai',
  sourceLabel = 'Phim AI',
  genres = aiGenres(),
}) {
  const { durationMinutes, durationText } = normalizeDurationFromSeconds(durationSeconds);
  const safePoster = posterUrl || backdropUrl || null;
  const safeBackdrop = backdropUrl || safePoster || null;

  if (safePoster || safeBackdrop) {
    summaryThumbCache.set(slug, { posterUrl: safePoster, backdropUrl: safeBackdrop });
  }

  return {
    id: deterministicUuid(seedKey),
    slug,
    type,
    title,
    originalTitle,
    synopsis: normalizeSynopsis(synopsis),
    releaseYear,
    releaseDate,
    releaseMonth,
    releaseLabel: formatReleaseLabel({ releaseYear, releaseMonth }),
    durationText,
    durationMinutes,
    status,
    statusLabel,
    isUpcoming: false,
    isTheatrical: false,
    countryCode: 'trung-quoc',
    countryName: 'Trung Quốc',
    ageRating: null,
    posterUrl: safePoster,
    backdropUrl: safeBackdrop,
    quality,
    lang,
    episodeCurrent,
    rating: null,
    voteCount: null,
    imdbId: null,
    tmdbId: null,
    modifiedAt,
    source,
    sourceLabel,
    drmProtected: false,
    genres,
  };
}

function streamPriority(streamType) {
  if (streamType === 'hls') return 0;
  if (streamType === 'mp4') return 1;
  return 2;
}

function classifyStreamUrl(rawUrl) {
  if (/\.m3u8(?:$|\?)/i.test(rawUrl)) return 'hls';
  if (/\.mp4(?:$|\?)/i.test(rawUrl)) return 'mp4';
  return 'embed';
}

export function parseMacCmsPlaySources(
  vodPlayFrom,
  vodPlayUrl,
  siteLabel,
  seedPrefix,
  { displayPrefix = `Phim AI (${siteLabel})` } = {}
) {
  const serverNames =
    typeof vodPlayFrom === 'string' && vodPlayFrom.trim() ? vodPlayFrom.split('$$$') : [];
  const rawGroups =
    typeof vodPlayUrl === 'string' && vodPlayUrl.trim() ? vodPlayUrl.split('$$$') : [];
  const episodeSlots = [];

  for (let groupIdx = 0; groupIdx < rawGroups.length; groupIdx += 1) {
    const serverTag = (serverNames[groupIdx] || `Server ${groupIdx + 1}`).trim();
    const rawEntries = rawGroups[groupIdx]
      .split('#')
      .map((entry) => entry.trim())
      .filter(Boolean);

    for (let epIdx = 0; epIdx < rawEntries.length; epIdx += 1) {
      const entry = rawEntries[epIdx];
      const dollarIdx = entry.indexOf('$');
      const rawLabel = dollarIdx >= 0 ? entry.slice(0, dollarIdx).trim() : '';
      const rawUrl = (dollarIdx >= 0 ? entry.slice(dollarIdx + 1) : entry).trim();
      if (!isHttpsUrl(rawUrl)) {
        continue;
      }

      const streamType = classifyStreamUrl(rawUrl);
      if (!episodeSlots[epIdx]) {
        episodeSlots[epIdx] = {
          episodeNumber: epIdx + 1,
          label: rawLabel || (rawEntries.length === 1 ? 'Full' : `Tập ${epIdx + 1}`),
          sources: [],
        };
      } else if (rawLabel && episodeSlots[epIdx].label === `Tập ${epIdx + 1}`) {
        episodeSlots[epIdx].label = rawLabel;
      }

      const typeLabel = streamType === 'hls' ? 'HLS' : streamType === 'mp4' ? 'MP4' : 'Embed';
      episodeSlots[epIdx].sources.push({
        id: deterministicUuid(`${seedPrefix}:ep:${epIdx + 1}:srv:${groupIdx}:${streamType}`),
        serverName: `${displayPrefix} • ${typeLabel}`,
        label: `${displayPrefix} • ${typeLabel}`,
        serverTag,
        manifestUrl: rawUrl,
        streamType,
      });
    }
  }

  const validSlots = episodeSlots.filter((slot) => slot && slot.sources.length > 0);
  const totalEpisodes = validSlots.length;

  return validSlots.map((slot, idx) => {
    const sorted = [...slot.sources].sort(
      (a, b) => streamPriority(a.streamType) - streamPriority(b.streamType)
    );
    const seenServerNames = new Set();
    const normalizedSources = sorted.map((src, srcIdx) => {
      let displayName = src.serverName;
      if (seenServerNames.has(displayName)) {
        displayName = `${src.serverName} (${src.serverTag})`;
      }
      seenServerNames.add(displayName);
      return {
        id: src.id,
        serverName: displayName,
        label: displayName,
        manifestUrl: src.manifestUrl,
        streamType: src.streamType,
        isDefault: srcIdx === 0,
      };
    });

    const episodeNumber = idx + 1;
    const isMovie = totalEpisodes <= 1;
    const displayTitle = isMovie
      ? slot.label || 'Full'
      : /^\d+$/.test(slot.label)
        ? `Tập ${slot.label}`
        : slot.label || `Tập ${episodeNumber}`;

    return {
      episodeNumber,
      title: displayTitle,
      slugSuffix: isMovie ? 'full' : `tap-${episodeNumber}`,
      isFreePreview: isMovie ? true : episodeNumber <= 3,
      sources: normalizedSources,
    };
  });
}

function isQualifiedMacCmsAiItem(rawItem, site) {
  const vodId = String(rawItem?.vod_id ?? '').trim();
  const vodName = String(rawItem?.vod_name ?? '').trim();
  if (!VOD_ID_RE.test(vodId) || !vodName) {
    return false;
  }

  const haystack = [
    vodName,
    rawItem.type_name,
    rawItem.vod_remarks,
    rawItem.vod_blurb,
    rawItem.vod_content,
  ]
    .filter(Boolean)
    .join(' ');
  if (EXCLUDE_CN_TITLE_RE.test(haystack)) {
    return false;
  }

  const typeId = Number(rawItem.type_id);
  const matchesSiteCategory = Number.isInteger(typeId) && site.typeIds.includes(typeId);
  if (!matchesSiteCategory && !CN_AI_SIGNAL_RE.test(haystack)) {
    return false;
  }

  return Boolean(resolveHttpsImage(rawItem.vod_pic));
}

function mapMacCmsItemSummary(rawItem, site) {
  const vodId = String(rawItem.vod_id).trim();
  const title = String(rawItem.vod_name).trim();
  const slug = `ai:cn~${site.key}~${vodId}`;
  const episodes = parseMacCmsPlaySources(
    rawItem.vod_play_from,
    rawItem.vod_play_url,
    site.label,
    `ai:cn:${site.key}:${vodId}`
  );
  if (episodes.length === 0) {
    return null;
  }

  const isSeries = episodes.length > 1;
  const remarks = String(rawItem.vod_remarks || '').trim();
  const isCompleted = /完结|全集|full/i.test(remarks) || !isSeries;
  const modifiedAt = parseMacCmsTime(rawItem.vod_time);
  const parsedYear =
    parseReleaseYear(rawItem.vod_year) ??
    (modifiedAt ? parseReleaseYear(modifiedAt.slice(0, 4)) : null);
  const thumb = resolveHttpsImage(rawItem.vod_pic);
  const backdropUrl = resolveHttpsImage(rawItem.vod_pic_slide, thumb);

  return buildCnAiSummary({
    seedKey: `ai:cn:title:${site.key}:${vodId}`,
    slug,
    type: isSeries ? 'series' : 'movie',
    title,
    originalTitle: typeof rawItem.vod_sub === 'string' && rawItem.vod_sub.trim() ? rawItem.vod_sub.trim() : null,
    synopsis: rawItem.vod_content || rawItem.vod_blurb,
    releaseYear: parsedYear,
    status: isCompleted ? 'completed' : 'ongoing',
    statusLabel: isCompleted ? 'Hoàn tất' : 'Đang chiếu',
    posterUrl: thumb,
    backdropUrl,
    quality: 'HD',
    lang: typeof rawItem.vod_lang === 'string' && rawItem.vod_lang.trim() ? rawItem.vod_lang.trim() : 'Tiếng Trung',
    episodeCurrent: remarks || (isSeries ? `Tập ${episodes.length}` : 'Full'),
    modifiedAt,
  });
}

async function fetchCnMacCmsBucket(site, keyword) {
  const baseUrl = env[site.envKey];
  if (!baseUrl) {
    return [];
  }

  const keywordLower = String(keyword || '').trim().toLowerCase();
  const typeSettled = await Promise.allSettled(
    site.typeIds.map(async (typeId) => {
      const params = new URLSearchParams({
        ac: 'detail',
        t: String(typeId),
        pg: '1',
      });
      if (keyword) {
        params.set('wd', keyword);
      }
      const sep = baseUrl.includes('?') ? '&' : '?';
      const url = `${baseUrl}${sep}${params.toString()}`;
      const payload = await fetchSafeJson(url, {
        cache: responseCache,
        cacheKey: `ai:cn:${site.key}:t:${typeId}:q:${keywordLower}`,
        ttlMs: LIST_CACHE_TTL_MS,
        providerLabel: `Phim AI (${site.label})`,
      });
      return Array.isArray(payload?.list) ? payload.list : [];
    })
  );

  const items = [];
  const seenIds = new Set();

  for (const outcome of typeSettled) {
    if (outcome.status !== 'fulfilled') {
      continue;
    }
    for (const rawItem of outcome.value) {
      const vodId = String(rawItem?.vod_id ?? '').trim();
      if (!vodId || seenIds.has(vodId)) {
        continue;
      }
      if (!isQualifiedMacCmsAiItem(rawItem, site)) {
        continue;
      }
      if (
        !matchesSearchKeyword(
          [
            rawItem.vod_name,
            rawItem.vod_sub,
            rawItem.vod_en,
            rawItem.vod_blurb,
            rawItem.vod_content,
            rawItem.vod_actor,
            rawItem.vod_director,
          ],
          keywordLower
        )
      ) {
        continue;
      }
      const summary = mapMacCmsItemSummary(rawItem, site);
      if (!summary) {
        continue;
      }
      seenIds.add(vodId);
      items.push(summary);
    }
  }

  if (items.length === 0 && typeSettled.every((outcome) => outcome.status === 'rejected')) {
    throw typeSettled[0].reason;
  }

  return items;
}

export async function getCnMacCmsAiDetail({ siteKey, vodId, canonicalSlug }) {
  const site = CN_MACCMS_SITES.find((entry) => entry.key === siteKey);
  if (!site) {
    throw new HttpError(404, 'Unknown Chinese AI film source');
  }
  const baseUrl = env[site.envKey];
  if (!baseUrl) {
    throw new HttpError(503, `${site.envKey} is not configured`, 'Service Unavailable');
  }

  const sep = baseUrl.includes('?') ? '&' : '?';
  const url = `${baseUrl}${sep}ac=detail&ids=${encodeURIComponent(vodId)}`;
  const payload = await fetchSafeJson(url, {
    cache: responseCache,
    cacheKey: `ai:cn:detail:${siteKey}:${vodId}`,
    ttlMs: DETAIL_CACHE_TTL_MS,
    providerLabel: `Phim AI (${site.label})`,
  });

  const rawItem = Array.isArray(payload?.list) ? payload.list[0] : null;
  if (!rawItem || EXCLUDE_CN_TITLE_RE.test(String(rawItem.vod_name || ''))) {
    throw new HttpError(404, 'Chinese AI film not found');
  }

  const episodes = parseMacCmsPlaySources(
    rawItem.vod_play_from,
    rawItem.vod_play_url,
    site.label,
    `ai:cn:${siteKey}:${vodId}`
  );
  if (episodes.length === 0) {
    throw new HttpError(404, 'No playable streams found for Chinese AI film');
  }

  const cachedThumb = summaryThumbCache.get(canonicalSlug);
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
  const isSeries = episodes.length > 1;
  const remarks = String(rawItem.vod_remarks || '').trim();
  const isCompleted = /完结|全集|full/i.test(remarks) || !isSeries;
  const modifiedAt = parseMacCmsTime(rawItem.vod_time);
  const parsedYear =
    parseReleaseYear(rawItem.vod_year) ??
    (modifiedAt ? parseReleaseYear(modifiedAt.slice(0, 4)) : null);

  const summary = buildCnAiSummary({
    seedKey: `ai:cn:title:${siteKey}:${vodId}`,
    slug: canonicalSlug,
    type: isSeries ? 'series' : 'movie',
    title: String(rawItem.vod_name || vodId).trim(),
    originalTitle:
      typeof rawItem.vod_sub === 'string' && rawItem.vod_sub.trim() ? rawItem.vod_sub.trim() : null,
    synopsis: rawItem.vod_content || rawItem.vod_blurb,
    releaseYear: parsedYear,
    status: isCompleted ? 'completed' : 'ongoing',
    statusLabel: isCompleted ? 'Hoàn tất' : 'Đang chiếu',
    posterUrl,
    backdropUrl,
    quality: 'HD',
    lang:
      typeof rawItem.vod_lang === 'string' && rawItem.vod_lang.trim()
        ? rawItem.vod_lang.trim()
        : 'Tiếng Trung',
    episodeCurrent: remarks || (isSeries ? `Tập ${episodes.length}` : 'Full'),
    modifiedAt,
  });

  const episodeDtos = episodes.map((ep) => {
    const episodeId = deterministicUuid(`ai:cn:episode:${siteKey}:${vodId}:${ep.episodeNumber}`);
    const episodeSlug = `${canonicalSlug}-${ep.slugSuffix}`;
    const defaultSource = ep.sources[0];

    cnEpisodeIndex.set(episodeId, {
      episodeId,
      titleId: summary.id,
      titleSlug: canonicalSlug,
      titleName: summary.title,
      synopsis: summary.synopsis || '',
      titleType: summary.type,
      episodeSlug,
      episodeNumber: ep.episodeNumber,
      manifestUrl: defaultSource.manifestUrl,
      sources: ep.sources,
      streamType: defaultSource.streamType,
      durationSeconds: 0,
      isFreePreview: ep.isFreePreview,
      maxResolution: '1080p',
      headers: {},
    });

    return {
      id: episodeId,
      slug: episodeSlug,
      seasonNumber: isSeries ? 1 : null,
      episodeNumber: ep.episodeNumber,
      title: ep.title,
      synopsis: null,
      durationSeconds: 0,
      stillUrl: summary.backdropUrl,
      isFreePreview: ep.isFreePreview,
      drmProtected: false,
      availableServers: ep.sources.map((s) => s.serverName),
    };
  });

  const actors = splitPeopleList(rawItem.vod_actor);
  const directors = splitPeopleList(rawItem.vod_director);

  return {
    ...summary,
    trailerUrl: null,
    actors,
    directors,
    countries: [
      {
        id: deterministicUuid('country:trung-quoc'),
        slug: 'trung-quoc',
        name: 'Trung Quốc',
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
      source: 'ai',
      subSource: `cn-${siteKey}`,
      siteKey,
      vodId,
      status: summary.status,
      statusLabel: summary.statusLabel,
      isUpcoming: false,
    },
    seasons:
      isSeries && episodeDtos.length > 0
        ? [
            {
              id: deterministicUuid(`ai:cn:season:${siteKey}:${vodId}:1`),
              seasonNumber: 1,
              name: 'Mùa 1',
              synopsis: null,
              episodes: episodeDtos,
            },
          ]
        : [],
    episodes: episodeDtos,
  };
}

// --- AcFun Chinese AI Short Films ---

function extractAssignedJsonObject(html, markers) {
  if (typeof html !== 'string' || !html) {
    return null;
  }
  for (const marker of markers) {
    let searchFrom = 0;
    while (searchFrom < html.length) {
      const markerIdx = html.indexOf(marker, searchFrom);
      if (markerIdx < 0) {
        break;
      }
      const startBrace = html.indexOf('{', markerIdx + marker.length);
      if (startBrace < 0 || startBrace - (markerIdx + marker.length) > 120) {
        searchFrom = markerIdx + marker.length;
        continue;
      }
      let depth = 0;
      let inString = false;
      let escaped = false;
      for (let idx = startBrace; idx < html.length; idx += 1) {
        const ch = html[idx];
        if (inString) {
          if (escaped) {
            escaped = false;
          } else if (ch === '\\') {
            escaped = true;
          } else if (ch === '"') {
            inString = false;
          }
          continue;
        }
        if (ch === '"') {
          inString = true;
        } else if (ch === '{') {
          depth += 1;
        } else if (ch === '}') {
          depth -= 1;
          if (depth === 0) {
            try {
              return JSON.parse(html.slice(startBrace, idx + 1));
            } catch {
              break;
            }
          }
        }
      }
      searchFrom = markerIdx + marker.length;
    }
  }
  return null;
}

function isQualifiedAcFunAiItem(item) {
  const contentId = String(item?.contentId ?? '').trim();
  const title = String(item?.title ?? '').trim();
  if (!ACFUN_ID_RE.test(contentId) || !title) {
    return false;
  }
  const durationSeconds = parseColonDuration(item.playDuration ?? item.duration);
  if (durationSeconds < 30 || durationSeconds > 7200) {
    return false;
  }
  const haystack = [title, item.decr, item.userName].filter(Boolean).join(' ');
  if (EXCLUDE_CN_TITLE_RE.test(haystack) || !CN_AI_SIGNAL_RE.test(haystack)) {
    return false;
  }
  return Boolean(resolveHttpsImage(item.coverUrl));
}

async function fetchAcFunAiBucket(keyword) {
  if (!env.cnAiAcfunBaseUrl) {
    return [];
  }

  const queries = keyword ? [keyword, `${keyword} AI短片`] : ACFUN_DEFAULT_QUERIES;
  const keywordLower = String(keyword || '').trim().toLowerCase();

  const settled = await Promise.allSettled(
    queries.map(async (qStr) => {
      const params = new URLSearchParams({
        keyword: qStr,
        pCursor: '1',
      });
      const url = `${env.cnAiAcfunBaseUrl}/rest/pc-direct/search/video?${params.toString()}`;
      const payload = await fetchSafeJson(url, {
        cache: responseCache,
        cacheKey: `ai:ac:q:${qStr.toLowerCase()}`,
        ttlMs: LIST_CACHE_TTL_MS,
        providerLabel: 'Phim AI (AcFun)',
        headers: { 'user-agent': ACFUN_USER_AGENT },
      });
      return Array.isArray(payload?.videoList) ? payload.videoList : [];
    })
  );

  const items = [];
  const seenIds = new Set();

  for (const outcome of settled) {
    if (outcome.status !== 'fulfilled') {
      continue;
    }
    for (const raw of outcome.value) {
      const contentId = String(raw?.contentId ?? '').trim();
      if (!contentId || seenIds.has(contentId) || !isQualifiedAcFunAiItem(raw)) {
        continue;
      }
      if (!matchesSearchKeyword([raw.title, raw.decr, raw.userName], keywordLower)) {
        continue;
      }
      seenIds.add(contentId);

      const coverUrl = resolveHttpsImage(raw.coverUrl);
      const parsedDate = formatEpochMillis(raw.ctime);
      const durationSeconds = parseColonDuration(raw.playDuration ?? raw.duration);

      items.push(
        buildCnAiSummary({
          seedKey: `ai:ac:title:${contentId}`,
          slug: `ai:ac~${contentId}`,
          type: 'movie',
          title: String(raw.title).trim(),
          synopsis: raw.decr,
          releaseYear: parsedDate.releaseYear,
          releaseDate: parsedDate.releaseDate,
          releaseMonth: parsedDate.releaseMonth,
          durationSeconds,
          posterUrl: coverUrl,
          backdropUrl: coverUrl,
          quality: 'FHD',
          lang: 'Tiếng Trung',
          episodeCurrent: 'Full',
          modifiedAt: parsedDate.modifiedAt,
        })
      );
    }
  }

  if (items.length === 0 && settled.every((outcome) => outcome.status === 'rejected')) {
    throw settled[0].reason;
  }

  return items;
}

function qualityScoreForAcFunRep(rep) {
  const label = String(rep?.qualityLabel || rep?.qualityType || '').toUpperCase();
  if (label === '1080P') return 60;
  if (label === '1080P60' || label.includes('1080')) return 55;
  if (label === '720P') return 45;
  if (label === '720P60' || label.includes('720')) return 40;
  if (label.includes('540')) return 25;
  if (label.includes('480')) return 20;
  return 10;
}

export async function getAcFunVideoDetail({
  contentId,
  canonicalSlug,
  source = 'ai',
  sourceLabel = 'Phim AI',
  genres,
  displayPrefix = 'Phim AI (AcFun)',
  episodeIndexOverride,
  baseUrlOverride,
}) {
  const baseUrl =
    baseUrlOverride ||
    (source === 'ai' ? env.cnAiAcfunBaseUrl : env.acfunBaseUrl || env.cnAiAcfunBaseUrl);
  if (!baseUrl) {
    throw new HttpError(
      503,
      source === 'ai' ? 'CN_AI_ACFUN_BASE_URL is not configured' : 'ACFUN_BASE_URL is not configured',
      'Service Unavailable'
    );
  }

  const cacheKey = `ac:detail:${baseUrl}:${contentId}`;
  let info = responseCache.get(cacheKey);
  if (!info) {
    const validatedUrl = await assertSafeExternalUrl(
      `${baseUrl}/v/ac${encodeURIComponent(contentId)}`
    );
    const response = await fetch(validatedUrl.toString(), {
      headers: {
        'user-agent': ACFUN_USER_AGENT,
        accept: 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      },
      signal: AbortSignal.timeout(PAGE_FETCH_TIMEOUT_MS),
    });

    if (response.status === 404) {
      throw new HttpError(404, 'AcFun film not found');
    }
    if (!response.ok) {
      throw new HttpError(502, `${displayPrefix} returned HTTP ${response.status}`, 'Bad Gateway');
    }

    const html = await response.text();
    info = extractAssignedJsonObject(html, ['window.videoInfo =', 'window.pageInfo =']);
    if (!info) {
      throw new HttpError(404, 'AcFun film metadata not found');
    }
    responseCache.set(cacheKey, info, DETAIL_CACHE_TTL_MS);
  }

  if (EXCLUDE_CN_TITLE_RE.test(String(info.title || ''))) {
    throw new HttpError(404, 'AcFun film is excluded');
  }

  let ksPlay = {};
  try {
    ksPlay =
      typeof info.currentVideoInfo?.ksPlayJson === 'string'
        ? JSON.parse(info.currentVideoInfo.ksPlayJson)
        : info.currentVideoInfo?.ksPlayJson || {};
  } catch {
    ksPlay = {};
  }

  const rawReps = toArray(ksPlay?.adaptationSet?.[0]?.representation).filter((rep) =>
    isHttpsUrl(rep?.url)
  );
  const sortedReps = [...rawReps].sort((a, b) => qualityScoreForAcFunRep(b) - qualityScoreForAcFunRep(a));

  const safeReps = [];
  let ssrfError = null;
  for (const rep of sortedReps) {
    try {
      await assertSafeExternalUrl(rep.url.trim());
      safeReps.push(rep);
      if (safeReps.length >= 2) break;
    } catch (err) {
      ssrfError = err;
    }
  }

  if (safeReps.length === 0) {
    if (ssrfError instanceof HttpError && ssrfError.statusCode === 403) {
      throw ssrfError;
    }
    throw new HttpError(404, 'No safe playable HLS stream found for AcFun film');
  }

  const seedScope = source === 'ai' ? 'ai:ac' : source;
  const sources = safeReps.map((rep, idx) => {
    const qLabel = String(rep.qualityLabel || rep.qualityType || 'HLS').trim();
    const label = idx === 0 ? `${displayPrefix} • ${qLabel}` : `${displayPrefix} • ${qLabel} (Dự phòng)`;
    return {
      id: deterministicUuid(`${seedScope}:source:${contentId}:${idx}:${qLabel}`),
      serverName: label,
      label,
      manifestUrl: rep.url.trim(),
      streamType: 'hls',
      isDefault: idx === 0,
    };
  });

  const cachedThumb = summaryThumbCache.get(canonicalSlug);
  const posterUrl = resolveHttpsImage(
    info.coverUrl || info.coverCdnUrls?.[0]?.url,
    cachedThumb?.posterUrl
  );
  const durationSeconds = Math.max(
    0,
    Math.round(Number(info.currentVideoInfo?.durationMillis || 0) / 1000)
  );
  const parsedDate = formatEpochMillis(info.createTimeMillis);
  const bestLabel = String(safeReps[0]?.qualityLabel || '').toUpperCase();
  const quality = bestLabel.includes('1080') ? 'FHD' : 'HD';

  const summary = buildCnAiSummary({
    seedKey: `${seedScope}:title:${contentId}`,
    slug: canonicalSlug,
    type: 'movie',
    title: String(info.title || `AcFun ${contentId}`).trim(),
    synopsis: info.description,
    releaseYear: parsedDate.releaseYear,
    releaseDate: parsedDate.releaseDate,
    releaseMonth: parsedDate.releaseMonth,
    durationSeconds,
    posterUrl,
    backdropUrl: posterUrl,
    quality,
    lang: 'Tiếng Trung',
    episodeCurrent: 'Full',
    modifiedAt: parsedDate.modifiedAt,
    source,
    sourceLabel,
    genres: Array.isArray(genres) && genres.length > 0 ? genres : aiGenres(),
  });

  const episodeId = deterministicUuid(`${seedScope}:episode:${contentId}:full`);
  const episodeSlug = `${canonicalSlug}-full`;
  const headers = { referer: 'https://www.acfun.cn/' };
  const targetIndex = episodeIndexOverride || cnEpisodeIndex;

  targetIndex.set(episodeId, {
    episodeId,
    titleId: summary.id,
    titleSlug: canonicalSlug,
    titleName: summary.title,
    synopsis: summary.synopsis || '',
    titleType: 'movie',
    episodeSlug,
    episodeNumber: 1,
    manifestUrl: sources[0].manifestUrl,
    sources,
    streamType: 'hls',
    durationSeconds,
    isFreePreview: true,
    maxResolution: '1080p',
    headers,
  });

  const creator = String(info.user?.name || '').trim();

  return {
    ...summary,
    trailerUrl: null,
    actors: [],
    directors: creator ? [creator] : [],
    countries: [
      {
        id: deterministicUuid('country:trung-quoc'),
        slug: 'trung-quoc',
        name: 'Trung Quốc',
      },
    ],
    episodeTotal: '1',
    showtimes: null,
    notify: null,
    alternativeNames: [],
    awards: null,
    writers: [],
    viewCount: Number.isInteger(info.viewCount) ? info.viewCount : null,
    relatedTitles: [],
    seoMeta: {
      source,
      subSource: 'acfun',
      contentId,
      status: 'completed',
      statusLabel: 'Hoàn tất',
      isUpcoming: false,
      durationText: summary.durationText,
    },
    seasons: [],
    episodes: [
      {
        id: episodeId,
        slug: episodeSlug,
        seasonNumber: null,
        episodeNumber: 1,
        title: summary.title,
        synopsis: summary.synopsis,
        durationSeconds,
        stillUrl: summary.backdropUrl,
        isFreePreview: true,
        drmProtected: false,
        availableServers: sources.map((s) => s.serverName),
      },
    ],
  };
}

export async function getAcFunAiDetail({ contentId, canonicalSlug }) {
  if (!env.cnAiAcfunBaseUrl) {
    throw new HttpError(503, 'CN_AI_ACFUN_BASE_URL is not configured', 'Service Unavailable');
  }
  return getAcFunVideoDetail({
    contentId,
    canonicalSlug,
    source: 'ai',
    sourceLabel: 'Phim AI',
    genres: aiGenres(),
    displayPrefix: 'Phim AI (AcFun)',
    baseUrlOverride: env.cnAiAcfunBaseUrl,
  });
}

export async function fetchAllCnAiBuckets(keyword = '') {
  const tasks = [];
  for (const site of CN_MACCMS_SITES) {
    if (env[site.envKey]) {
      tasks.push(fetchCnMacCmsBucket(site, keyword));
    }
  }
  if (env.cnAiAcfunBaseUrl) {
    tasks.push(fetchAcFunAiBucket(keyword));
  }

  if (tasks.length === 0) {
    return [];
  }

  const settled = await Promise.allSettled(tasks);
  const buckets = settled
    .filter((outcome) => outcome.status === 'fulfilled')
    .map((outcome) => outcome.value);

  if (buckets.length === 0) {
    const firstRejected = settled.find((outcome) => outcome.status === 'rejected');
    if (firstRejected) {
      throw firstRejected.reason;
    }
  }

  return buckets;
}

export function resolveCnAiFilmEpisodeById(episodeId) {
  if (!episodeId || typeof episodeId !== 'string') {
    return null;
  }
  return cnEpisodeIndex.get(episodeId) || null;
}

export function clearCnAiFilmsCache() {
  responseCache.clear();
  cnEpisodeIndex.clear();
  summaryThumbCache.clear();
}

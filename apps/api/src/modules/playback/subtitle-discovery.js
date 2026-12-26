import { spawn } from 'node:child_process';
import path from 'node:path';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';
import { HttpError } from '../../common/errors.js';
import {
  assertSafeExternalUrl,
  fetchWithSafeRedirects,
  readBufferWithLimit,
} from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import {
  isSquashedPinyin,
  VI_DIACRITIC_RE,
} from '../../integrations/metadata/title-translation.service.js';
import { sanitizeUpstreamHeaders } from '../../integrations/video-provider/external-hls.provider.js';
import {
  createTtlCache,
  deterministicUuid,
} from '../../integrations/video-provider/provider-utils.js';
import {
  SUBTITLE_HEADERS,
  buildSignedSubtitleUrl,
  fetchExternalSubtitleText,
  getCachedCustomVtt,
  mergeSubtitleHeaders,
  sanitizeSubtitleProxyHeaders,
  serveSignedSubtitleVtt,
} from './subtitle-proxy.js';
import { compactSubtitleContext } from './subtitle-translate.js';
import { parseWebVttCues, srtToWebVtt } from './subtitle-vtt.util.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ASR_SCRIPT_PATH = path.resolve(__dirname, '../../../scripts/asr_transcribe.py');

const DISCOVERY_CACHE_TTL_MS = 30 * 60 * 1000;
const NEGATIVE_DISCOVERY_CACHE_TTL_MS = 3 * 60 * 1000;
const DISCOVERY_TIMEOUT_MS = 6000;
const MAX_DISCOVERY_JSON_BYTES = 2 * 1024 * 1024;
const MAX_HLS_MANIFEST_BYTES = 4 * 1024 * 1024;
const AUTO_SYNC_MAX_SHIFT_SECONDS = 30;
const AUTO_SYNC_VAD_TIMEOUT_MS = 25_000;
const MAX_CONCURRENT_VAD_PROCS = 2;
const NEGATIVE_CACHE_SENTINEL = { __negative: true };
const VAD_HEADER_KEY_RE = /^[A-Za-z0-9!#$%&'*+.^_`|~-]+$/;

const HOST_RE = /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+$/i;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const IMDB_ID_RE = /^tt\d{4,12}$/i;
const TMDB_ID_RE = /^(?:tmdb:)?(\d{1,10})$/i;
const NON_LATIN_SCRIPT_RE = /[\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af\u0e00-\u0e7f]/;

const discoveryCache = createTtlCache(250);
const inFlightDiscovery = new Map();
let customAutoSyncVadRunner = null;
let activeVadProcs = 0;

function sanitizeVadHeaders(rawHeaders) {
  const filtered = sanitizeUpstreamHeaders(rawHeaders);
  const clean = {};
  for (const [key, value] of Object.entries(filtered)) {
    if (/[\u0000-\u001f\u007f]/.test(key)) continue;
    const cleanKey = key.trim();
    if (!cleanKey || !VAD_HEADER_KEY_RE.test(cleanKey)) continue;
    const cleanVal = String(value).replace(/[\u0000-\u001f\u007f\r\n]+/g, '').trim();
    if (cleanVal) {
      clean[cleanKey] = cleanVal;
    }
  }
  return clean;
}

function isEmptyDiscoveryPayload(payload) {
  if (!payload) return true;
  if (Array.isArray(payload)) return payload.length === 0;
  if (typeof payload !== 'object') return false;
  if (Array.isArray(payload.subtitles) && payload.subtitles.length === 0) return true;
  if (Array.isArray(payload.metas) && payload.metas.length === 0) return true;
  if (Array.isArray(payload.data) && payload.data.length === 0) return true;
  if (Array.isArray(payload.files) && payload.files.length === 0) return true;
  return false;
}

async function fetchJsonWithTimeout(url, timeoutMs = DISCOVERY_TIMEOUT_MS) {
  const cached = discoveryCache.get(url);
  if (cached) {
    return cached === NEGATIVE_CACHE_SENTINEL ? null : cached;
  }
  if (inFlightDiscovery.has(url)) {
    return inFlightDiscovery.get(url);
  }
  const task = (async () => {
    try {
      const { response } = await fetchWithSafeRedirects(url, {
        headers: {
          'user-agent': SUBTITLE_HEADERS['user-agent'],
          accept: 'application/json',
        },
        maxRedirects: 3,
        timeoutMs,
      });
      if (!response.ok) {
        response.body?.cancel?.().catch(() => {});
        discoveryCache.set(url, NEGATIVE_CACHE_SENTINEL, NEGATIVE_DISCOVERY_CACHE_TTL_MS);
        return null;
      }
      const rawBuf = await readBufferWithLimit(response, MAX_DISCOVERY_JSON_BYTES);
      const payload = JSON.parse(rawBuf.toString('utf8'));
      const ttl = isEmptyDiscoveryPayload(payload)
        ? NEGATIVE_DISCOVERY_CACHE_TTL_MS
        : DISCOVERY_CACHE_TTL_MS;
      discoveryCache.set(url, payload, ttl);
      return payload;
    } catch (err) {
      discoveryCache.set(url, NEGATIVE_CACHE_SENTINEL, NEGATIVE_DISCOVERY_CACHE_TTL_MS);
      throw err;
    }
  })().finally(() => {
    inFlightDiscovery.delete(url);
  });
  inFlightDiscovery.set(url, task);
  return task;
}

function isUsableSubtitleCandidate(url) {
  return typeof url === 'string' && /^https?:\/\//i.test(url.trim());
}

function scoreSubtitleCandidate(item) {
  const urlLower = String(item?.url || '').toLowerCase();
  const fmtLower = String(item?.format || '').toLowerCase();
  const encLower = String(item?.encoding || '').toLowerCase();

  let score = 0;
  if (fmtLower === 'vtt' || /\.vtt(?:$|\?)/i.test(urlLower) || /\/format-vtt\b/i.test(urlLower)) {
    score += 30;
  } else if (
    fmtLower === 'srt' ||
    /\.srt(?:$|\?)/i.test(urlLower) ||
    /\/format-srt\b/i.test(urlLower)
  ) {
    score += 25;
  } else if (
    fmtLower === 'ass' ||
    fmtLower === 'ssa' ||
    /\.(?:ass|ssa)(?:$|\?)/i.test(urlLower) ||
    /\/format-ass\b/i.test(urlLower)
  ) {
    score += 5;
  } else {
    score += 20;
  }

  if (encLower.includes('utf-8') || encLower.includes('utf8') || urlLower.includes('utf8')) {
    score += 15;
  }
  if (!item?.hi) {
    score += 2;
  }
  return score;
}

function buildRankedSubtitleUrls(candidates) {
  const ranked = candidates
    .filter((item) => isUsableSubtitleCandidate(item?.url))
    .sort((a, b) => scoreSubtitleCandidate(b) - scoreSubtitleCandidate(a));

  const seen = new Set();
  const ordered = [];
  for (const item of ranked) {
    const cleanUrl = String(item.url).trim();
    if (!seen.has(cleanUrl)) {
      seen.add(cleanUrl);
      ordered.push(item);
    }
  }
  return ordered;
}

function normalizeTmdbId(raw) {
  const str = String(raw ?? '').trim();
  const match = str.match(TMDB_ID_RE);
  return match ? match[1] : null;
}

function normalizeSubdlLanguage(rawLang) {
  const clean = String(rawLang || '').trim().toLowerCase();
  if (!clean) return '';
  if (clean === 'vi' || clean === 'vie' || clean.startsWith('viet')) return 'vi';
  if (clean === 'en' || clean === 'eng' || clean.startsWith('eng')) return 'en';
  return clean;
}

export async function fetchSubdlCandidates({
  imdbId = null,
  tmdbId = null,
  cleanImdb = null,
  cleanTmdb = null,
  titleType = 'movie',
  seasonNumber = 1,
  episodeNumber = 1,
} = {}) {
  const subdlApiKey = String(env.subdlApiKey || process.env.SUBDL_API_KEY || '').trim();
  if (!subdlApiKey) {
    return [];
  }
  const resolvedImdb =
    cleanImdb ||
    (IMDB_ID_RE.test(String(imdbId || '').trim()) ? String(imdbId).trim().toLowerCase() : null);
  const resolvedTmdb = cleanTmdb || (!resolvedImdb ? normalizeTmdbId(tmdbId) : null);
  if (!resolvedImdb && !resolvedTmdb) {
    return [];
  }

  const params = new URLSearchParams({
    api_key: subdlApiKey,
    type: titleType === 'series' ? 'tv' : 'movie',
    languages: 'VI,EN',
    subs_per_page: '10',
  });
  if (resolvedImdb) {
    params.set('imdb_id', resolvedImdb);
  } else if (resolvedTmdb) {
    params.set('tmdb_id', resolvedTmdb);
  }
  if (titleType === 'series') {
    params.set('season_number', String(seasonNumber));
    params.set('episode_number', String(episodeNumber));
  }

  const endpoint = `https://api.subdl.com/api/v1/subtitles?${params.toString()}`;
  const payload = await fetchJsonWithTimeout(endpoint).catch(() => null);
  if (!payload || payload.status === false) {
    return [];
  }
  const rawList = Array.isArray(payload.subtitles) ? payload.subtitles : [];
  const results = [];
  for (const item of rawList) {
    if (!item || typeof item !== 'object') continue;
    const rawUrl = typeof item.url === 'string' ? item.url.trim() : '';
    if (!rawUrl) continue;
    let resolvedUrl = rawUrl;
    if (!/^https?:\/\//i.test(resolvedUrl)) {
      try {
        resolvedUrl = new URL(
          resolvedUrl.startsWith('/') ? resolvedUrl : `/${resolvedUrl}`,
          'https://dl.subdl.com'
        ).toString();
      } catch {
        continue;
      }
    }
    if (!isUsableSubtitleCandidate(resolvedUrl)) continue;
    const lang = normalizeSubdlLanguage(item.lang || item.language);
    if (!lang) continue;
    const formatMatch = resolvedUrl.match(/\.(vtt|srt|ass|ssa|zip)(?:$|\?)/i);
    results.push({
      lang,
      url: resolvedUrl,
      format: formatMatch ? formatMatch[1].toLowerCase() : '',
      encoding: 'utf-8',
      hi: Boolean(item.hi || item.hearing_impaired),
    });
  }
  return results;
}

async function fetchWyzieFallbackCandidates({ cleanId, titleType, seasonNumber, episodeNumber }) {
  const params = new URLSearchParams({ id: cleanId });
  if (titleType === 'series') {
    params.set('season', String(seasonNumber));
    params.set('episode', String(episodeNumber));
  }
  const wyzieKey = String(process.env.WYZIE_API_KEY || '').trim();
  if (wyzieKey) {
    params.set('key', wyzieKey);
  }
  const wyzieUrl = `https://sub.wyzie.ru/search?${params.toString()}`;
  const payload = await fetchJsonWithTimeout(wyzieUrl).catch(() => null);
  const rawList = Array.isArray(payload)
    ? payload
    : Array.isArray(payload?.subtitles)
      ? payload.subtitles
      : [];
  return rawList
    .filter((item) => isUsableSubtitleCandidate(item?.url))
    .map((item) => ({
      lang: item.language || item.lang || '',
      url: item.url,
      format: item.format || '',
      encoding: item.encoding || '',
      hi: Boolean(item.isHearingImpaired),
    }));
}

function resolveSeasonNumber({ episode, titleMeta, context }) {
  if (Number.isInteger(episode?.seasonNumber) && episode.seasonNumber >= 1) {
    return episode.seasonNumber;
  }
  const candidates = [
    episode?.episodeSlug,
    titleMeta?.title,
    titleMeta?.originalTitle,
    context?.title,
    context?.originalTitle,
    episode?.titleName,
    episode?.titleSlug,
  ];
  for (const raw of candidates) {
    if (typeof raw !== 'string' || !raw.trim()) continue;
    const match = raw.match(
      /(?:^|[\s\-_.:/])(?:season|phần|phan|mùa|mua|part|s)\s*[-_.:]?\s*0*(\d{1,2})(?=$|[\s\-_.:/e])/iu
    );
    if (match) {
      const parsed = Number.parseInt(match[1], 10);
      if (Number.isInteger(parsed) && parsed >= 1 && parsed <= 99) {
        return parsed;
      }
    }
  }
  return 1;
}

async function discoverOpenSubtitles({
  imdbId,
  tmdbId = null,
  titleType,
  seasonNumber = 1,
  episodeNumber,
  apiPublicUrl,
  context = null,
}) {
  const cleanImdb = IMDB_ID_RE.test(String(imdbId || '').trim())
    ? String(imdbId).trim().toLowerCase()
    : null;
  const cleanTmdb = !cleanImdb ? normalizeTmdbId(tmdbId) : null;
  if (!cleanImdb && !cleanTmdb) {
    return [];
  }
  const sNum = Number.isInteger(seasonNumber) && seasonNumber >= 1 ? seasonNumber : 1;
  const epNum = Number.isInteger(episodeNumber) && episodeNumber >= 1 ? episodeNumber : 1;
  const lookupKeyId = cleanImdb || `tmdb:${cleanTmdb}`;
  const hasSubdlKey = Boolean(String(env.subdlApiKey || process.env.SUBDL_API_KEY || '').trim());

  const negKey = `os-empty:${hasSubdlKey ? 'sd:' : ''}${lookupKeyId}:${sNum}:${epNum}`;
  if (discoveryCache.get(negKey) === NEGATIVE_CACHE_SENTINEL) {
    return [];
  }

  let candidates = [];
  let sourceTag = 'osv3';
  if (cleanImdb) {
    const endpoint =
      titleType === 'series'
        ? `https://opensubtitles-v3.strem.io/subtitles/series/${cleanImdb}:${sNum}:${epNum}.json`
        : `https://opensubtitles-v3.strem.io/subtitles/movie/${cleanImdb}.json`;
    const payload = await fetchJsonWithTimeout(endpoint).catch(() => null);
    const rawOsList = Array.isArray(payload?.subtitles) ? payload.subtitles : [];
    candidates = rawOsList
      .filter((s) => isUsableSubtitleCandidate(s?.url))
      .map((s) => ({
        lang: s?.lang || s?.language || '',
        url: s.url,
        format: s?.format || '',
        encoding: s?.encoding || '',
        hi: Boolean(s?.isHearingImpaired),
      }));
  }

  const hasViCandidate = candidates.some((s) => /^(?:vi|vie)$/i.test(String(s.lang || '').trim()));
  if (candidates.length === 0) {
    const [wyzieList, subdlList] = await Promise.all([
      fetchWyzieFallbackCandidates({
        cleanId: cleanImdb || cleanTmdb,
        titleType,
        seasonNumber: sNum,
        episodeNumber: epNum,
      }),
      hasSubdlKey
        ? fetchSubdlCandidates({
            cleanImdb,
            cleanTmdb,
            titleType,
            seasonNumber: sNum,
            episodeNumber: epNum,
          })
        : Promise.resolve([]),
    ]);
    candidates = [...wyzieList, ...subdlList];
    if (candidates.length === 0) {
      discoveryCache.set(negKey, NEGATIVE_CACHE_SENTINEL, NEGATIVE_DISCOVERY_CACHE_TTL_MS);
      return [];
    }
    sourceTag = wyzieList.length > 0 ? 'wyzie' : 'subdl';
  } else if (!hasViCandidate && hasSubdlKey) {
    const subdlList = await fetchSubdlCandidates({
      cleanImdb,
      cleanTmdb,
      titleType,
      seasonNumber: sNum,
      episodeNumber: epNum,
    });
    if (subdlList.length > 0) {
      candidates = [...candidates, ...subdlList];
    }
  }

  const viRanked = buildRankedSubtitleUrls(
    candidates.filter((s) => /^(?:vi|vie)$/i.test(String(s.lang || '').trim()))
  );
  const enRanked = buildRankedSubtitleUrls(
    candidates.filter((s) => /^(?:en|eng)$/i.test(String(s.lang || '').trim()))
  );
  const otherRanked = buildRankedSubtitleUrls(
    candidates.filter((s) => !/^(?:vi|vie)$/i.test(String(s.lang || '').trim()))
  );

  const viTop = viRanked.slice(0, 3);
  const foreignCandidates = (enRanked.length > 0 ? enRanked : otherRanked).filter(
    (s) => viTop.length === 0 || s.url !== viTop[0].url
  );
  const foreignTop = foreignCandidates.slice(0, 3);

  const tracks = [];
  if (viTop.length > 0) {
    const viUrls = viTop.map((s) => s.url);
    tracks.push({
      id: deterministicUuid(`${sourceTag}:vi:${lookupKeyId}:${sNum}:${epNum}:${viUrls[0]}`),
      languageCode: 'vi',
      label: 'Tiếng Việt (Vietsub)',
      format: 'vtt',
      url: buildSignedSubtitleUrl({
        apiPublicUrl,
        upstreamUrl: viUrls[0],
        urls: viUrls,
      }),
      isDefault: true,
    });
  }

  if (foreignTop.length > 0) {
    const foreignUrls = foreignTop.map((s) => s.url);
    const primaryLang = String(foreignTop[0].lang || '').toLowerCase();
    if (viTop.length === 0) {
      tracks.push({
        id: deterministicUuid(`${sourceTag}:aivi:${lookupKeyId}:${sNum}:${epNum}:${foreignUrls[0]}`),
        languageCode: 'vi',
        label: 'Tiếng Việt (AI Vietsub)',
        format: 'vtt',
        url: buildSignedSubtitleUrl({
          apiPublicUrl,
          upstreamUrl: foreignUrls[0],
          urls: foreignUrls,
          translateTo: 'vi',
          context,
        }),
        isDefault: true,
      });
    }
    tracks.push({
      id: deterministicUuid(`${sourceTag}:orig:${lookupKeyId}:${sNum}:${epNum}:${foreignUrls[0]}`),
      languageCode: primaryLang.startsWith('en') ? 'en' : primaryLang || 'en',
      label: primaryLang.startsWith('en')
        ? 'Tiếng Anh'
        : `Phụ đề gốc (${foreignTop[0].lang || 'EN'})`,
      format: 'vtt',
      url: buildSignedSubtitleUrl({
        apiPublicUrl,
        upstreamUrl: foreignUrls[0],
        urls: foreignUrls,
      }),
      isDefault: false,
    });
  }

  return tracks;
}

function rankArchiveSubtitleFile(file) {
  const name = String(file?.name || '');
  const lower = name.toLowerCase();
  if (!/\.(vtt|srt|ass|ssa)$/i.test(lower)) return -1;
  if (/\.(word|char)\./i.test(lower)) return -1;
  let score = lower.endsWith('.vtt') ? 20 : lower.endsWith('.srt') ? 10 : 2;
  if (/(?:^|[._-])(vi|vie|viet)(?:[._-]|$)/i.test(lower)) score += 100;
  else if (/(?:^|[._-])(en|eng)(?:[._-]|$)/i.test(lower)) score += 30;
  if (!lower.includes('.asr.')) score += 15;
  return score;
}

async function discoverArchiveSubtitles({ titleSlug, apiPublicUrl, context = null }) {
  const match = String(titleSlug || '').match(/^(?:ia:|ai:ia~)(.+)$/i);
  if (!match) {
    return [];
  }
  const identifier = match[1].trim();
  const payload = await fetchJsonWithTimeout(
    `https://archive.org/metadata/${encodeURIComponent(identifier)}`
  ).catch(() => null);

  const files = Array.isArray(payload?.files) ? payload.files : [];
  const ranked = files
    .map((file) => ({ file, score: rankArchiveSubtitleFile(file) }))
    .filter((entry) => entry.score >= 0)
    .sort((a, b) => b.score - a.score);

  if (ranked.length === 0) {
    return [];
  }

  const best = ranked[0].file;
  const encodedPath = String(best.name)
    .split('/')
    .map((segment) => encodeURIComponent(segment))
    .join('/');
  const upstreamUrl = `https://archive.org/download/${encodeURIComponent(identifier)}/${encodedPath}`;
  const isNativeVi = /(?:^|[._-])(vi|vie|viet)(?:[._-]|$)/i.test(String(best.name));

  if (isNativeVi) {
    return [
      {
        id: deterministicUuid(`ia:vi:${identifier}:${best.name}`),
        languageCode: 'vi',
        label: 'Tiếng Việt (Vietsub)',
        format: 'vtt',
        url: buildSignedSubtitleUrl({ apiPublicUrl, upstreamUrl }),
        isDefault: true,
      },
    ];
  }

  return [
    {
      id: deterministicUuid(`ia:aivi:${identifier}:${best.name}`),
      languageCode: 'vi',
      label: 'Tiếng Việt (AI Vietsub)',
      format: 'vtt',
      url: buildSignedSubtitleUrl({ apiPublicUrl, upstreamUrl, translateTo: 'vi', context }),
      isDefault: true,
    },
    {
      id: deterministicUuid(`ia:en:${identifier}:${best.name}`),
      languageCode: 'en',
      label: 'Tiếng Anh',
      format: 'vtt',
      url: buildSignedSubtitleUrl({ apiPublicUrl, upstreamUrl }),
      isDefault: false,
    },
  ];
}

async function discoverPeerTubeSubtitles({ titleSlug, apiPublicUrl, context = null }) {
  const match = String(titleSlug || '').match(/^(?:pt:|ai:pt~)([^~]+)~([0-9a-f-]+)$/i);
  if (!match) {
    return [];
  }
  const host = match[1].trim().toLowerCase();
  const uuid = match[2].trim().toLowerCase();
  if (!HOST_RE.test(host) || !UUID_RE.test(uuid)) {
    return [];
  }

  const payload = await fetchJsonWithTimeout(
    `https://${host}/api/v1/videos/${uuid}/captions`
  ).catch(() => null);
  const captions = Array.isArray(payload?.data) ? payload.data : [];
  if (captions.length === 0) {
    return [];
  }

  const validCaptions = captions.filter(
    (c) => typeof c?.captionPath === 'string' && c.captionPath.trim()
  );
  if (validCaptions.length === 0) {
    return [];
  }

  const viCap = validCaptions.find((c) => /^vi\b/i.test(String(c?.language?.id || '').trim()));
  const preferredSourceCap = !viCap
    ? validCaptions.find((c) => /^en\b/i.test(String(c?.language?.id || '').trim())) ||
      validCaptions[0]
    : null;
  const tracks = [];

  for (const cap of validCaptions) {
    const langId = String(cap.language?.id || 'und').trim().toLowerCase();
    const langLabel = String(cap.language?.label || langId.toUpperCase()).trim();
    const upstreamUrl = new URL(cap.captionPath, `https://${host}`).toString();

    if (langId.startsWith('vi')) {
      tracks.push({
        id: deterministicUuid(`pt:vi:${host}:${uuid}:${langId}`),
        languageCode: 'vi',
        label: 'Tiếng Việt (Vietsub)',
        format: 'vtt',
        url: buildSignedSubtitleUrl({ apiPublicUrl, upstreamUrl }),
        isDefault: true,
      });
    } else {
      if (!viCap && cap === preferredSourceCap) {
        tracks.push({
          id: deterministicUuid(`pt:aivi:${host}:${uuid}:${langId}`),
          languageCode: 'vi',
          label: 'Tiếng Việt (AI Vietsub)',
          format: 'vtt',
          url: buildSignedSubtitleUrl({ apiPublicUrl, upstreamUrl, translateTo: 'vi', context }),
          isDefault: true,
        });
      }
      tracks.push({
        id: deterministicUuid(`pt:orig:${host}:${uuid}:${langId}`),
        languageCode: langId,
        label: langLabel,
        format: 'vtt',
        url: buildSignedSubtitleUrl({ apiPublicUrl, upstreamUrl }),
        isDefault: false,
      });
    }
  }

  return tracks;
}

function parseHlsMediaAttributes(attrBlob) {
  const attrs = {};
  const attrRe = /([A-Z0-9-]+)=("([^"]*)"|[^,\s]*)/gi;
  let match;
  while ((match = attrRe.exec(attrBlob)) !== null) {
    const key = match[1].toUpperCase();
    const val = match[3] !== undefined ? match[3] : match[2];
    attrs[key] = val;
  }
  return attrs;
}

function extractEpisodeHlsUrl(episode) {
  if (!episode || typeof episode !== 'object') return null;
  if (typeof episode.hlsUrl === 'string' && episode.hlsUrl.trim()) {
    return episode.hlsUrl.trim();
  }
  if (
    String(episode.streamType || '').toLowerCase() === 'hls' &&
    typeof episode.manifestUrl === 'string' &&
    episode.manifestUrl.trim()
  ) {
    return episode.manifestUrl.trim();
  }
  if (Array.isArray(episode.sources)) {
    const hlsSource = episode.sources.find(
      (s) =>
        String(s?.streamType || '').toLowerCase() === 'hls' &&
        typeof s?.manifestUrl === 'string' &&
        s.manifestUrl.trim()
    );
    if (hlsSource) {
      return hlsSource.manifestUrl.trim();
    }
  }
  return null;
}

async function discoverHlsManifestSubtitles({
  manifestUrl,
  headers = {},
  apiPublicUrl,
  context = null,
}) {
  if (!manifestUrl || !/^https?:\/\//i.test(manifestUrl)) {
    return [];
  }
  const safeHeaders = sanitizeSubtitleProxyHeaders(headers);
  const cacheKey = `hls-subs:${manifestUrl}`;
  const cachedEntries = discoveryCache.get(cacheKey);
  let entries = Array.isArray(cachedEntries) ? cachedEntries : null;

  if (!entries) {
    const { response, finalUrl } = await fetchWithSafeRedirects(manifestUrl, {
      headers: mergeSubtitleHeaders(safeHeaders || headers),
      maxRedirects: 3,
      timeoutMs: 3500,
    });
    if (!response.ok) {
      response.body?.cancel?.().catch(() => {});
      return [];
    }
    const manifestBuf = await readBufferWithLimit(response, MAX_HLS_MANIFEST_BYTES);
    const manifestText = manifestBuf.toString('utf8');
    if (!/^#EXTM3U\b/m.test(manifestText)) {
      return [];
    }
    entries = [];
    for (const rawLine of manifestText.split(/\r?\n/)) {
      const line = rawLine.trim();
      if (!/^#EXT-X-MEDIA:/i.test(line)) continue;
      const attrs = parseHlsMediaAttributes(line.slice(13));
      if (String(attrs.TYPE || '').toUpperCase() !== 'SUBTITLES' || !attrs.URI) continue;
      try {
        const subUrl = new URL(attrs.URI, finalUrl).toString();
        entries.push({
          uri: subUrl,
          language: String(attrs.LANGUAGE || 'und').trim().toLowerCase() || 'und',
          name: String(attrs.NAME || attrs.LANGUAGE || 'Phụ đề').trim(),
        });
      } catch {
        // Ignore malformed relative URI
      }
    }
    discoveryCache.set(
      cacheKey,
      entries,
      entries.length > 0 ? DISCOVERY_CACHE_TTL_MS : NEGATIVE_DISCOVERY_CACHE_TTL_MS
    );
  }

  if (entries.length === 0) {
    return [];
  }

  const viEntry = entries.find((e) => /^vi\b/i.test(e.language));
  const preferredSource = !viEntry
    ? entries.find((e) => /^en\b/i.test(e.language)) || entries[0]
    : null;

  const tracks = [];
  for (const entry of entries) {
    if (/^vi\b/i.test(entry.language)) {
      tracks.push({
        id: deterministicUuid(`hls:vi:${entry.uri}`),
        languageCode: 'vi',
        label: 'Tiếng Việt (Vietsub)',
        format: 'vtt',
        url: buildSignedSubtitleUrl({
          apiPublicUrl,
          upstreamUrl: entry.uri,
          headers: safeHeaders,
        }),
        isDefault: true,
      });
    } else {
      if (!viEntry && entry === preferredSource) {
        tracks.push({
          id: deterministicUuid(`hls:aivi:${entry.uri}`),
          languageCode: 'vi',
          label: 'Tiếng Việt (AI Vietsub)',
          format: 'vtt',
          url: buildSignedSubtitleUrl({
            apiPublicUrl,
            upstreamUrl: entry.uri,
            translateTo: 'vi',
            context,
            headers: safeHeaders,
          }),
          isDefault: true,
        });
      }
      tracks.push({
        id: deterministicUuid(`hls:orig:${entry.uri}`),
        languageCode: entry.language,
        label: entry.name,
        format: 'vtt',
        url: buildSignedSubtitleUrl({
          apiPublicUrl,
          upstreamUrl: entry.uri,
          headers: safeHeaders,
        }),
        isDefault: false,
      });
    }
  }
  return tracks;
}

function normalizeSearchTitle(rawTitle) {
  return String(rawTitle || '')
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]+/gu, ' ')
    .trim();
}

function stripSeasonAndYearSuffixes(raw, targetYear = null) {
  let cleaned = String(raw || '').trim();
  let prev;
  do {
    prev = cleaned;
    cleaned = cleaned
      .replace(
        /\s*(?:\(\s*(?:19|20)\d{2}(?:\s*[-–—]\s*(?:(?:19|20)?\d{2,4})?)?\s*\)|\[\s*(?:19|20)\d{2}\s*\])\s*$/u,
        ''
      )
      .replace(/\s*(?:[-–—:|]\s*)?(?:season|phần|phan|mùa|mua)\s*0*\d{1,2}\s*$/iu, '')
      .replace(/\s*(?:[-–—:|]\s*)?\bs0*\d{1,2}\s*$/iu, '')
      .trim();

    const trailingYear = cleaned.match(/^(.*?)\s+(?:[-–—]\s*)?((?:19|20)\d{2})$/);
    if (trailingYear) {
      const yearNum = Number.parseInt(trailingYear[2], 10);
      const hasDashSep = /\s+[-–—]\s+(?:19|20)\d{2}$/.test(cleaned);
      if (
        hasDashSep ||
        (Number.isInteger(targetYear) && Math.abs(yearNum - targetYear) <= 1)
      ) {
        cleaned = trailingYear[1].trim();
      }
    }
  } while (cleaned !== prev);
  return cleaned;
}

function pickLatinQuery(originalTitle, title, releaseYear = null) {
  const parsedYear = Number.parseInt(String(releaseYear || ''), 10);
  const targetYear = Number.isInteger(parsedYear) && parsedYear > 1900 ? parsedYear : null;
  for (const candidate of [originalTitle, title]) {
    const clean = stripSeasonAndYearSuffixes(candidate, targetYear);
    if (!clean) continue;
    if (VI_DIACRITIC_RE.test(clean)) continue;
    if (isSquashedPinyin(clean)) continue;
    const asciiLetters = (clean.match(/[a-z]/gi) || []).length;
    if (asciiLetters >= 2) {
      return clean;
    }
  }
  return '';
}

function extractSlugQuery(titleSlug, targetYear = null) {
  const raw = String(titleSlug || '').trim();
  if (!raw) return '';
  let tail = raw.replace(/^(?:[a-z0-9_-]{1,16}:)+/i, '');
  if (tail.includes('~')) {
    const parts = tail.split('~').filter(Boolean);
    tail = parts[parts.length - 1] || '';
  }
  if (!tail || /^\d+$/.test(tail) || /^[0-9a-f]{16,}$/i.test(tail)) {
    return '';
  }
  const tokenized = tail.replace(/[-_]+/g, ' ').replace(/\s+/g, ' ').trim();
  const clean = stripSeasonAndYearSuffixes(tokenized, targetYear);
  if (!clean || isSquashedPinyin(clean)) return '';
  const asciiLetters = (clean.match(/[a-z]/gi) || []).length;
  return asciiLetters >= 3 ? clean : '';
}

function buildCinemetaQueryCandidates({ originalTitle, title, titleSlug, releaseYear = null }) {
  const parsedYear = Number.parseInt(String(releaseYear || ''), 10);
  const targetYear = Number.isInteger(parsedYear) && parsedYear > 1900 ? parsedYear : null;
  const queries = [];
  const seen = new Set();

  const pushQuery = (q, isNonLatin = false) => {
    const clean = String(q || '').trim();
    if (!clean) return;
    const key = clean.toLowerCase();
    if (seen.has(key)) return;
    seen.add(key);
    queries.push({ query: clean, isNonLatin });
  };

  const latin = pickLatinQuery(originalTitle, title, targetYear);
  if (latin) {
    pushQuery(latin, false);
  }

  const slugQuery = extractSlugQuery(titleSlug, targetYear);
  if (slugQuery) {
    pushQuery(slugQuery, false);
  }

  for (const raw of [originalTitle, title]) {
    const clean = stripSeasonAndYearSuffixes(raw, targetYear);
    if (!clean) continue;
    if (NON_LATIN_SCRIPT_RE.test(clean) && !VI_DIACRITIC_RE.test(clean)) {
      pushQuery(clean, true);
    }
  }

  return queries;
}

function cinemetaYearMatches(releaseInfoRaw, targetYear) {
  if (!Number.isInteger(targetYear) || targetYear <= 1900) {
    return true;
  }
  const raw = String(releaseInfoRaw || '').trim();
  if (!raw) {
    return true;
  }
  const rangeMatch = raw.match(/(\d{4})\s*[-–—]\s*(\d{4})?/);
  if (rangeMatch) {
    const startYear = Number.parseInt(rangeMatch[1], 10);
    if (rangeMatch[2]) {
      const endYear = Number.parseInt(rangeMatch[2], 10);
      return targetYear >= startYear - 1 && targetYear <= endYear + 1;
    }
    return targetYear >= startYear - 1;
  }
  const singleMatch = raw.match(/\d{4}/);
  if (!singleMatch) {
    return true;
  }
  const metaYear = Number.parseInt(singleMatch[0], 10);
  return Math.abs(metaYear - targetYear) <= 1;
}

async function queryCinemetaCatalog(
  baseUrl,
  catalogType,
  query,
  normalizedQuery,
  targetYear,
  { allowNonLatinYearMatch = false } = {}
) {
  const endpoint = `${baseUrl}/catalog/${catalogType}/top/search=${encodeURIComponent(query)}.json`;
  const payload = await fetchJsonWithTimeout(endpoint, 4000).catch(() => null);
  const metas = Array.isArray(payload?.metas) ? payload.metas : [];
  if (metas.length === 0) {
    return null;
  }

  for (const meta of metas) {
    const imdbId = String(meta?.id || '').trim();
    if (!IMDB_ID_RE.test(imdbId)) continue;
    if (!cinemetaYearMatches(meta?.releaseInfo || meta?.year, targetYear)) continue;

    const namesToCheck = [
      meta?.name,
      ...(Array.isArray(meta?.aliases) ? meta.aliases : []),
    ];
    const matchedByName = namesToCheck.some((name) => {
      const metaTitle = normalizeSearchTitle(name);
      if (!metaTitle || !normalizedQuery) return false;
      return (
        metaTitle === normalizedQuery ||
        metaTitle.startsWith(`${normalizedQuery} `) ||
        normalizedQuery.startsWith(`${metaTitle} `)
      );
    });
    if (matchedByName) {
      return imdbId.toLowerCase();
    }
  }

  if (allowNonLatinYearMatch) {
    for (const meta of metas) {
      const imdbId = String(meta?.id || '').trim();
      if (!IMDB_ID_RE.test(imdbId)) continue;
      if (Number.isInteger(targetYear) && targetYear > 1900) {
        const releaseRaw = String(meta?.releaseInfo || meta?.year || '').trim();
        if (releaseRaw && cinemetaYearMatches(releaseRaw, targetYear)) {
          return imdbId.toLowerCase();
        }
      } else if (metas.length === 1) {
        return imdbId.toLowerCase();
      }
    }
  }

  return null;
}

async function resolveImdbFromTmdbMeta(baseUrl, catalogTypes, cleanTmdb) {
  for (const catalogType of catalogTypes) {
    const endpoint = `${baseUrl}/meta/${catalogType}/tmdb:${encodeURIComponent(cleanTmdb)}.json`;
    const payload = await fetchJsonWithTimeout(endpoint, 4000).catch(() => null);
    const candidate = String(
      payload?.meta?.imdb_id || payload?.meta?.imdbId || payload?.meta?.id || ''
    ).trim();
    if (IMDB_ID_RE.test(candidate)) {
      return candidate.toLowerCase();
    }
  }
  return null;
}

export async function discoverImdbIdFromCinemeta({
  title,
  originalTitle,
  releaseYear,
  titleType = 'movie',
  titleSlug = null,
  tmdbId = null,
} = {}) {
  const baseUrl = String(env.cinemetaBaseUrl || '').trim().replace(/\/+$/, '');
  if (!baseUrl) {
    return null;
  }

  const primaryType = titleType === 'series' ? 'series' : 'movie';
  const secondaryType = primaryType === 'series' ? 'movie' : 'series';
  const cleanTmdb = normalizeTmdbId(tmdbId);
  if (cleanTmdb) {
    const tmdbMatch = await resolveImdbFromTmdbMeta(
      baseUrl,
      [primaryType, secondaryType],
      cleanTmdb
    );
    if (tmdbMatch) {
      return tmdbMatch;
    }
  }

  const candidates = buildCinemetaQueryCandidates({
    originalTitle,
    title,
    titleSlug,
    releaseYear,
  });
  if (candidates.length === 0) {
    return null;
  }

  const targetYear = Number.parseInt(String(releaseYear || ''), 10);
  for (const { query, isNonLatin } of candidates) {
    const normalizedQuery = normalizeSearchTitle(query);
    const primaryMatch = await queryCinemetaCatalog(
      baseUrl,
      primaryType,
      query,
      normalizedQuery,
      targetYear,
      { allowNonLatinYearMatch: isNonLatin }
    );
    if (primaryMatch) {
      return primaryMatch;
    }

    const secondaryMatch = await queryCinemetaCatalog(
      baseUrl,
      secondaryType,
      query,
      normalizedQuery,
      targetYear,
      { allowNonLatinYearMatch: isNonLatin }
    );
    if (secondaryMatch) {
      return secondaryMatch;
    }
  }

  return null;
}

export async function resolveSubtitlesForEpisode({
  episode,
  titleMeta = null,
  context = null,
  apiPublicUrl = 'http://localhost:4000',
}) {
  if (!episode) {
    return [];
  }

  const effectiveContext = compactSubtitleContext({
    ...(context && typeof context === 'object' ? context : {}),
    ...(titleMeta && typeof titleMeta === 'object' ? titleMeta : {}),
    ...(episode.titleName ? { title: titleMeta?.title || episode.titleName } : {}),
    ...(episode.titleSlug ? { titleSlug: episode.titleSlug } : {}),
  });
  const lookupMeta = titleMeta || context || null;

  let imdbId =
    titleMeta?.imdbId ||
    context?.imdbId ||
    episode.imdbId ||
    titleMeta?.externalIds?.imdbId ||
    null;
  const tmdbId =
    titleMeta?.tmdbId ||
    context?.tmdbId ||
    episode.tmdbId ||
    titleMeta?.externalIds?.tmdbId ||
    null;
  const titleSlug = episode.titleSlug || '';
  const titleType = episode.titleType || titleMeta?.type || 'movie';
  const episodeNumber = episode.episodeNumber ?? 1;
  const seasonNumber = resolveSeasonNumber({ episode, titleMeta, context });

  if (
    !imdbId &&
    (lookupMeta?.originalTitle || lookupMeta?.title || titleSlug || tmdbId)
  ) {
    imdbId = await discoverImdbIdFromCinemeta({
      title: lookupMeta?.title || episode.titleName,
      originalTitle: lookupMeta?.originalTitle,
      releaseYear: lookupMeta?.releaseYear ?? titleMeta?.releaseYear,
      titleType,
      titleSlug,
      tmdbId,
    }).catch(() => null);
  }

  const tasks = [];
  if (imdbId || normalizeTmdbId(tmdbId)) {
    tasks.push(
      discoverOpenSubtitles({
        imdbId,
        tmdbId,
        titleType,
        seasonNumber,
        episodeNumber,
        apiPublicUrl,
        context: effectiveContext,
      })
    );
  }
  if (/^(?:ia:|ai:ia~)/i.test(titleSlug)) {
    tasks.push(
      discoverArchiveSubtitles({ titleSlug, apiPublicUrl, context: effectiveContext })
    );
  }
  if (/^(?:pt:|ai:pt~)/i.test(titleSlug)) {
    tasks.push(
      discoverPeerTubeSubtitles({ titleSlug, apiPublicUrl, context: effectiveContext })
    );
  }

  const settled = tasks.length > 0 ? await Promise.allSettled(tasks) : [];
  const merged = [];
  const seenIds = new Set();

  for (const outcome of settled) {
    if (outcome.status !== 'fulfilled' || !Array.isArray(outcome.value)) continue;
    for (const track of outcome.value) {
      if (!track?.id || seenIds.has(track.id)) continue;
      seenIds.add(track.id);
      merged.push(track);
    }
  }

  const hasViTrack = merged.some((track) => track.languageCode === 'vi');
  const hlsManifestUrl = !hasViTrack ? extractEpisodeHlsUrl(episode) : null;
  if (hlsManifestUrl) {
    const hlsTracks = await discoverHlsManifestSubtitles({
      manifestUrl: hlsManifestUrl,
      headers: episode.headers || {},
      apiPublicUrl,
      context: effectiveContext,
    }).catch(() => []);
    for (const track of hlsTracks) {
      if (!track?.id || seenIds.has(track.id)) continue;
      seenIds.add(track.id);
      merged.push(track);
    }
  }

  merged.sort((a, b) => Number(Boolean(b.isDefault)) - Number(Boolean(a.isDefault)));
  return merged;
}

function normalizeTimeIntervals(rawList) {
  if (!Array.isArray(rawList)) return [];
  const intervals = [];
  for (const entry of rawList) {
    let start = null;
    let end = null;
    if (typeof entry === 'number' && Number.isFinite(entry) && entry >= 0) {
      start = entry;
      end = entry + 1.5;
    } else if (Array.isArray(entry) && entry.length >= 2) {
      start = Number(entry[0]);
      end = Number(entry[1]);
    } else if (entry && typeof entry === 'object') {
      start = Number(entry.startSeconds ?? entry.start);
      end = Number(entry.endSeconds ?? entry.end ?? (Number.isFinite(start) ? start + 1.5 : NaN));
    }
    if (Number.isFinite(start) && Number.isFinite(end) && start >= 0 && end > start) {
      intervals.push({ start, end });
    }
  }
  intervals.sort((a, b) => a.start - b.start);
  return intervals;
}

export function estimateSubtitleShiftFromOnsets(
  rawCues,
  rawSpeechIntervals,
  { maxShiftSeconds = AUTO_SYNC_MAX_SHIFT_SECONDS } = {}
) {
  const speech = normalizeTimeIntervals(rawSpeechIntervals);
  const allCues = normalizeTimeIntervals(rawCues);
  if (speech.length === 0 || allCues.length === 0) {
    return { shiftSeconds: 0, confidence: 0, matchedOnsets: 0 };
  }

  const safeMaxShift = Math.max(1, Math.min(30, Number(maxShiftSeconds) || AUTO_SYNC_MAX_SHIFT_SECONDS));
  const maxSpeechEnd = speech[speech.length - 1].end;
  const evalCues = allCues.filter((c) => c.start <= maxSpeechEnd + safeMaxShift + 2);
  if (evalCues.length === 0) {
    return { shiftSeconds: 0, confidence: 0, matchedOnsets: 0 };
  }

  const mergedSpeech = [];
  for (const sp of speech) {
    const prev = mergedSpeech[mergedSpeech.length - 1];
    if (prev && sp.start <= prev.end) {
      if (sp.end > prev.end) prev.end = sp.end;
    } else {
      mergedSpeech.push({ start: sp.start, end: sp.end });
    }
  }

  const scoreDelta = (delta) => {
    let score = 0;
    let matchedOnsets = 0;
    let onsetIdx = 0;
    let ovIdx = 0;
    const speechLen = speech.length;
    const mergedLen = mergedSpeech.length;

    for (let cIdx = 0; cIdx < evalCues.length; cIdx += 1) {
      const cue = evalCues[cIdx];
      const shiftedStart = cue.start + delta;
      const shiftedEnd = cue.end + delta;
      if (shiftedEnd < 0 || shiftedStart > maxSpeechEnd + 2) continue;

      while (onsetIdx < speechLen && speech[onsetIdx].start < shiftedStart) {
        onsetIdx += 1;
      }
      let bestOnsetDiff = Infinity;
      if (onsetIdx < speechLen) {
        bestOnsetDiff = Math.abs(shiftedStart - speech[onsetIdx].start);
      }
      if (onsetIdx > 0) {
        const prevDiff = Math.abs(shiftedStart - speech[onsetIdx - 1].start);
        if (prevDiff < bestOnsetDiff) {
          bestOnsetDiff = prevDiff;
        }
      }

      while (ovIdx < mergedLen && mergedSpeech[ovIdx].end <= shiftedStart) {
        ovIdx += 1;
      }
      let overlapSec = 0;
      for (let j = ovIdx; j < mergedLen && mergedSpeech[j].start < shiftedEnd; j += 1) {
        const ovStart = shiftedStart > mergedSpeech[j].start ? shiftedStart : mergedSpeech[j].start;
        const ovEnd = shiftedEnd < mergedSpeech[j].end ? shiftedEnd : mergedSpeech[j].end;
        if (ovEnd > ovStart) {
          overlapSec += ovEnd - ovStart;
        }
      }

      const cueDur = Math.max(0.2, shiftedEnd - shiftedStart);
      const overlapRatio = Math.min(1, overlapSec / cueDur);
      const onsetKernel =
        bestOnsetDiff <= 1.25 ? Math.exp(-0.5 * (bestOnsetDiff / 0.35) ** 2) : 0;
      score += onsetKernel + 0.35 * overlapRatio;
      if (bestOnsetDiff <= 0.6 || overlapRatio >= 0.5) {
        matchedOnsets += 1;
      }
    }
    return { score, matchedOnsets };
  };

  const coarseStep = 0.25;
  const coarseScores = [];
  for (let d = -safeMaxShift; d <= safeMaxShift + 1e-6; d += coarseStep) {
    const delta = Math.round(d * 100) / 100;
    const res = scoreDelta(delta);
    coarseScores.push({ delta, score: res.score, matchedOnsets: res.matchedOnsets });
  }

  const sortedByScore = [...coarseScores].sort((a, b) => b.score - a.score);
  const topPeaks = sortedByScore.slice(0, 3);
  let best = topPeaks[0] || { delta: 0, score: 0, matchedOnsets: 0 };

  for (const peak of topPeaks) {
    for (let offset = -0.5; offset <= 0.5 + 1e-6; offset += 0.05) {
      const cand = Math.max(-safeMaxShift, Math.min(safeMaxShift, Math.round((peak.delta + offset) * 100) / 100));
      const res = scoreDelta(cand);
      if (
        res.score > best.score + 1e-6 ||
        (Math.abs(res.score - best.score) <= 1e-6 && Math.abs(cand) < Math.abs(best.delta))
      ) {
        best = { delta: cand, score: res.score, matchedOnsets: res.matchedOnsets };
      }
    }
  }

  const scoresOnly = coarseScores.map((c) => c.score).sort((a, b) => a - b);
  const medianScore = scoresOnly[Math.floor(scoresOnly.length / 2)] || 0;
  const matchRatio = Math.min(1, best.matchedOnsets / Math.max(1, Math.min(evalCues.length, speech.length)));
  const distinctiveness =
    best.score > 0.01 ? Math.max(0, Math.min(1, (best.score - medianScore) / best.score)) : 0;
  const confidence =
    best.matchedOnsets > 0
      ? Math.round(Math.max(0, Math.min(1, 0.55 * matchRatio + 0.45 * distinctiveness)) * 1000) / 1000
      : 0;

  return {
    shiftSeconds: Math.round(Math.max(-safeMaxShift, Math.min(safeMaxShift, best.delta)) * 100) / 100,
    confidence,
    matchedOnsets: best.matchedOnsets,
  };
}

async function runPythonVadOnStream({ streamUrl, streamType = '', headers = null, maxDurationSeconds = 60 }) {
  if (activeVadProcs >= MAX_CONCURRENT_VAD_PROCS) {
    throw new HttpError(
      429,
      'Too many concurrent audio auto-sync requests, please retry shortly',
      'Too Many Requests'
    );
  }
  const safeHeaders = sanitizeVadHeaders(headers);
  activeVadProcs += 1;
  try {
    if (customAutoSyncVadRunner) {
      return await customAutoSyncVadRunner({
        streamUrl,
        streamType,
        headers: safeHeaders,
        maxDurationSeconds,
      });
    }
    await assertSafeExternalUrl(streamUrl);
    const pythonBin = env.asrPythonBin || 'python';
    return await new Promise((resolve, reject) => {
      const proc = spawn(pythonBin, [ASR_SCRIPT_PATH, '--vad-only'], {
        stdio: ['pipe', 'pipe', 'pipe'],
        windowsHide: true,
      });
      proc.stdin?.on('error', () => {});
    let settled = false;
    let vadPayload = null;
    let workerError = null;
    let stderrTail = '';

    const finish = (err, value) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      if (err) reject(err);
      else resolve(value);
    };

    const timer = setTimeout(() => {
      try {
        proc.kill();
      } catch {}
      finish(new HttpError(504, 'Audio VAD analysis timed out', 'Gateway Timeout'));
    }, AUTO_SYNC_VAD_TIMEOUT_MS);

    if (proc.stdout) {
      const rl = readline.createInterface({ input: proc.stdout, crlfDelay: Infinity });
      rl.on('line', (line) => {
        const trimmed = String(line || '').trim();
        if (!trimmed || !trimmed.startsWith('{')) return;
        try {
          const msg = JSON.parse(trimmed);
          if (msg.type === 'vad' && Array.isArray(msg.intervals)) {
            vadPayload = msg;
          } else if (msg.type === 'error' && msg.message) {
            workerError = String(msg.message);
          }
        } catch {}
      });
    }

    if (proc.stderr) {
      proc.stderr.on('data', (chunk) => {
        stderrTail = (stderrTail + String(chunk || '')).slice(-512);
      });
    }

    proc.on('error', (err) => {
      finish(new HttpError(502, `Audio VAD worker unavailable: ${err?.message || 'spawn failed'}`, 'Bad Gateway'));
    });

    proc.on('close', (code) => {
      if (vadPayload) {
        finish(null, vadPayload.intervals);
        return;
      }
      const detail = workerError || stderrTail.trim() || `VAD exited with code ${code}`;
      finish(new HttpError(422, `Unable to analyze stream audio for auto-sync: ${detail}`, 'Unprocessable Entity'));
    });

      try {
        proc.stdin.write(
          `${JSON.stringify({
            streamUrl,
            streamType,
            headers: safeHeaders,
            maxDurationSeconds,
          })}\n`
        );
        proc.stdin.end();
      } catch (err) {
        finish(new HttpError(502, err?.message || 'Failed to send stream to VAD worker', 'Bad Gateway'));
      }
    });
  } finally {
    activeVadProcs = Math.max(0, activeVadProcs - 1);
  }
}

async function resolveAutoSyncCueIntervals({ vttText, vttUrl, cueTimestamps }) {
  if (Array.isArray(cueTimestamps) && cueTimestamps.length > 0) {
    const normalized = normalizeTimeIntervals(cueTimestamps);
    if (normalized.length > 0) {
      return normalized;
    }
  }
  if (typeof vttText === 'string' && vttText.trim()) {
    const parsed = parseWebVttCues(srtToWebVtt(vttText));
    if (parsed.length > 0) {
      return parsed.map((c) => ({ start: c.startSeconds, end: c.endSeconds }));
    }
  }
  if (typeof vttUrl === 'string' && vttUrl.trim()) {
    const trimmed = vttUrl.trim();
    let parsedUrl;
    try {
      parsedUrl = trimmed.startsWith('/') ? new URL(trimmed, 'http://localhost') : new URL(trimmed);
    } catch {
      throw new HttpError(400, 'Invalid vttUrl');
    }
    let text;
    if (parsedUrl.pathname.endsWith('/v1/playback/subtitles/vtt')) {
      const token = parsedUrl.searchParams.get('token');
      if (!token) throw new HttpError(400, 'Missing subtitle token in vttUrl');
      text = await serveSignedSubtitleVtt(token);
    } else {
      const cachedMatch = parsedUrl.pathname.match(/\/v1\/playback\/subtitles\/cached\/([0-9a-f-]+)\.vtt$/i);
      if (cachedMatch) {
        text = getCachedCustomVtt(cachedMatch[1]);
      } else {
        text = await fetchExternalSubtitleText(trimmed);
      }
    }
    const parsed = parseWebVttCues(srtToWebVtt(text));
    if (parsed.length > 0) {
      return parsed.map((c) => ({ start: c.startSeconds, end: c.endSeconds }));
    }
  }
  throw new HttpError(400, 'Valid subtitle cues (vttText, vttUrl, or cueTimestamps) are required');
}

export async function autoSyncSubtitles({
  streamUrl = null,
  episodeId = null,
  sourceId = null,
  titleSlug = null,
  vttText = null,
  vttUrl = null,
  cueTimestamps = null,
  speechIntervals = null,
  headers = null,
} = {}) {
  const cueIntervals = await resolveAutoSyncCueIntervals({ vttText, vttUrl, cueTimestamps });

  let referenceIntervals = null;
  let method = 'cue-onset';

  if (Array.isArray(speechIntervals) && speechIntervals.length > 0) {
    const normalized = normalizeTimeIntervals(speechIntervals);
    if (normalized.length > 0) {
      referenceIntervals = normalized;
      method = 'speech-intervals';
    }
  }

  if (!referenceIntervals && typeof episodeId === 'string' && episodeId.trim()) {
    try {
      const asrMod = await import('./asr-subtitle.service.js');
      if (typeof asrMod.getCachedAsrCuesForEpisode === 'function') {
        const cachedAsrCues = asrMod.getCachedAsrCuesForEpisode(episodeId.trim());
        if (Array.isArray(cachedAsrCues) && cachedAsrCues.length > 0) {
          referenceIntervals = cachedAsrCues
            .filter((c) => c.startSeconds <= 90)
            .map((c) => ({ start: c.startSeconds, end: c.endSeconds }));
          if (referenceIntervals.length > 0) {
            method = 'asr-cues';
          }
        }
      }
    } catch {
      // Proceed to stream VAD analysis
    }
  }

  if (!referenceIntervals) {
    let targetStreamUrl = typeof streamUrl === 'string' && streamUrl.trim() ? streamUrl.trim() : '';
    let targetStreamType = '';
    let targetHeaders = headers;

    if (!targetStreamUrl && typeof episodeId === 'string' && episodeId.trim()) {
      const asrMod = await import('./asr-subtitle.service.js');
      if (typeof asrMod.resolveEpisodeStreamForSync === 'function') {
        const resolved = await asrMod.resolveEpisodeStreamForSync({
          episodeId: episodeId.trim(),
          sourceId,
          titleSlug,
        });
        targetStreamUrl = resolved.streamUrl;
        targetStreamType = resolved.streamType;
        targetHeaders = resolved.headers;
      }
    }

    if (!targetStreamUrl) {
      throw new HttpError(
        400,
        'streamUrl, episodeId, or speechIntervals is required for subtitle auto-sync'
      );
    }

    const vadIntervals = await runPythonVadOnStream({
      streamUrl: targetStreamUrl,
      streamType: targetStreamType,
      headers: targetHeaders,
      maxDurationSeconds: 60,
    });
    const normalizedVad = normalizeTimeIntervals(vadIntervals);
    if (normalizedVad.length === 0) {
      throw new HttpError(
        422,
        'No speech intervals detected in the first 60 seconds of stream audio',
        'Unprocessable Entity'
      );
    }
    referenceIntervals = normalizedVad;
    method = 'audio-vad';
  }

  const aligned = estimateSubtitleShiftFromOnsets(cueIntervals, referenceIntervals, {
    maxShiftSeconds: AUTO_SYNC_MAX_SHIFT_SECONDS,
  });

  return {
    shiftSeconds: aligned.shiftSeconds,
    confidence: aligned.confidence,
    matchedOnsets: aligned.matchedOnsets,
    method,
  };
}

export function _setAutoSyncVadRunnerForTests(fn) {
  customAutoSyncVadRunner = typeof fn === 'function' ? fn : null;
}

export function clearDiscoveryCaches() {
  discoveryCache.clear();
  inFlightDiscovery.clear();
}

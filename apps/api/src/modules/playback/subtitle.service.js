import crypto from 'node:crypto';
import { HttpError } from '../../common/errors.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import {
  createTtlCache,
  deterministicUuid,
} from '../../integrations/video-provider/provider-utils.js';
import {
  signSubtitleProxyToken,
  verifySubtitleProxyToken,
} from './playback-token.service.js';
import {
  detectFilmRegister,
  localizeVietnameseFilmLines,
  preprocessSourceLinesForTranslation,
  resolveGoogleSourceLang,
  translateBatchWithLlm,
} from './subtitle-context-translator.js';

const DISCOVERY_CACHE_TTL_MS = 30 * 60 * 1000;
const VTT_CACHE_TTL_MS = 60 * 60 * 1000;
const CUSTOM_VTT_TTL_MS = 2 * 60 * 60 * 1000;
const TRANSLATE_CACHE_TTL_MS = 60 * 60 * 1000;
const UPSTREAM_TIMEOUT_MS = 7000;
const DISCOVERY_TIMEOUT_MS = 2500;
const MAX_SUBTITLE_BYTES = 2 * 1024 * 1024;
const MAX_TRANSLATE_CUES = 1800;
const TRANSLATE_BATCH_CHARS = 1100;
const TRANSLATE_CONCURRENCY = 4;

const HOST_RE = /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+$/i;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const IMDB_ID_RE = /^tt\d{4,12}$/i;

const discoveryCache = createTtlCache(250);
const vttCache = createTtlCache(200);
const customVttCache = createTtlCache(100);
const translateCache = createTtlCache(400);
const inFlightVtt = new Map();

const SUBTITLE_HEADERS = {
  'user-agent':
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
  accept: 'text/vtt, application/x-subrip, text/plain, */*',
};

function pad2(value) {
  return String(value).padStart(2, '0');
}

function pad3(value) {
  return String(value).padStart(3, '0');
}

function normalizeCueTimestamp(rawTs) {
  const clean = String(rawTs || '').trim().replace(',', '.');
  const match = clean.match(/^(?:(\d{1,2}):)?(\d{1,2}):(\d{1,2})(?:\.(\d{1,3}))?$/);
  if (!match) {
    return null;
  }
  const hasHours = match[1] !== undefined;
  const hours = hasHours ? Number.parseInt(match[1], 10) : 0;
  const minutes = Number.parseInt(match[2], 10);
  const seconds = Number.parseInt(match[3], 10);
  const millis = Number.parseInt((match[4] || '0').padEnd(3, '0'), 10);
  if (minutes >= 60 || seconds >= 60) {
    return null;
  }
  return `${pad2(hours)}:${pad2(minutes)}:${pad2(seconds)}.${pad3(millis)}`;
}

export function formatVttTimestamp(totalSeconds) {
  const safeMs = Math.max(0, Math.round(Number(totalSeconds || 0) * 1000));
  const hours = Math.floor(safeMs / 3600000);
  const minutes = Math.floor((safeMs % 3600000) / 60000);
  const seconds = Math.floor((safeMs % 60000) / 1000);
  const millis = safeMs % 1000;
  return `${pad2(hours)}:${pad2(minutes)}:${pad2(seconds)}.${pad3(millis)}`;
}

export function parseVttTimestampToSeconds(rawTs) {
  const normalized = normalizeCueTimestamp(rawTs);
  if (!normalized) {
    return null;
  }
  const [hh, mm, ssMs] = normalized.split(':');
  const [ss, ms] = ssMs.split('.');
  return (
    Number.parseInt(hh, 10) * 3600 +
    Number.parseInt(mm, 10) * 60 +
    Number.parseInt(ss, 10) +
    Number.parseInt(ms, 10) / 1000
  );
}

function cleanCueLine(line) {
  return String(line || '')
    .replace(/\{\\[^}]*\}/g, '')
    .replace(/<[^>]+>/g, '')
    .replace(/[ \t]+/g, ' ')
    .trim();
}

export function srtToWebVtt(rawText) {
  if (typeof rawText !== 'string') {
    return 'WEBVTT\n\n';
  }
  const normalized = rawText.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n').trim();
  if (!normalized) {
    return 'WEBVTT\n\n';
  }

  const lines = normalized.split('\n');
  const out = [];
  let inMetadataBlock = false;

  for (let idx = 0; idx < lines.length; idx += 1) {
    const rawLine = lines[idx];
    const trimmed = rawLine.trim();

    if (idx === 0 && /^WEBVTT(?:\s|$)/i.test(trimmed)) {
      continue;
    }
    if (!trimmed) {
      inMetadataBlock = false;
      out.push('');
      continue;
    }
    if (/^(?:NOTE|STYLE|REGION)(?:\s|$)/i.test(trimmed)) {
      inMetadataBlock = true;
      continue;
    }
    if (inMetadataBlock) {
      continue;
    }

    const nextTrimmed = (lines[idx + 1] || '').trim();
    if (/^\d+$/.test(trimmed) && nextTrimmed.includes('-->')) {
      continue;
    }

    const tsMatch = trimmed.match(
      /^(\d{1,2}:)?\d{1,2}:\d{1,2}[,.]\d{1,3}\s*-->\s*(\d{1,2}:)?\d{1,2}:\d{1,2}[,.]\d{1,3}(.*)$/
    );
    if (tsMatch) {
      const arrowIdx = trimmed.indexOf('-->');
      const startPart = normalizeCueTimestamp(trimmed.slice(0, arrowIdx));
      const restPart = trimmed.slice(arrowIdx + 3).trim();
      const restTokens = restPart.split(/\s+/);
      const endPart = normalizeCueTimestamp(restTokens[0]);
      if (startPart && endPart) {
        const settings = restTokens.slice(1).join(' ');
        out.push(settings ? `${startPart} --> ${endPart} ${settings}` : `${startPart} --> ${endPart}`);
        continue;
      }
    }

    out.push(rawLine.replace(/\{\\[^}]*\}/g, ''));
  }

  const body = out.join('\n').replace(/\n{3,}/g, '\n\n').trim();
  return body ? `WEBVTT\n\n${body}\n` : 'WEBVTT\n\n';
}

export function parseWebVttCues(vttText) {
  const safeVtt = srtToWebVtt(vttText);
  const blocks = safeVtt
    .replace(/^WEBVTT[^\n]*\n+/i, '')
    .split(/\n{2,}/)
    .map((block) => block.trim())
    .filter(Boolean);

  const cues = [];
  for (const block of blocks) {
    const lines = block.split('\n').map((line) => line.trim());
    const timingIdx = lines.findIndex((line) => line.includes('-->'));
    if (timingIdx < 0) {
      continue;
    }

    const timingLine = lines[timingIdx];
    const arrowIdx = timingLine.indexOf('-->');
    const startSeconds = parseVttTimestampToSeconds(timingLine.slice(0, arrowIdx));
    const endToken = timingLine.slice(arrowIdx + 3).trim().split(/\s+/)[0];
    const endSeconds = parseVttTimestampToSeconds(endToken);
    if (startSeconds === null || endSeconds === null || endSeconds <= startSeconds) {
      continue;
    }

    const text = lines
      .slice(timingIdx + 1)
      .map(cleanCueLine)
      .filter(Boolean)
      .join(' ')
      .replace(/\s+/g, ' ')
      .trim();
    if (!text) {
      continue;
    }

    const prev = cues[cues.length - 1];
    if (prev && prev.text === text && Math.abs(startSeconds - prev.endSeconds) <= 0.15) {
      prev.endSeconds = Math.max(prev.endSeconds, endSeconds);
      continue;
    }

    cues.push({
      index: cues.length,
      startSeconds,
      endSeconds,
      text,
    });
  }

  cues.sort((a, b) => a.startSeconds - b.startSeconds);
  return cues.map((cue, idx) => ({ ...cue, index: idx }));
}

export function serializeWebVttCues(cues) {
  if (!Array.isArray(cues) || cues.length === 0) {
    return 'WEBVTT\n\n';
  }
  const blocks = cues
    .filter((cue) => cue && typeof cue.text === 'string' && cue.text.trim())
    .map((cue) => {
      const start = formatVttTimestamp(cue.startSeconds);
      const end = formatVttTimestamp(cue.endSeconds);
      return `${start} --> ${end}\n${cue.text.trim()}`;
    });
  return blocks.length > 0 ? `WEBVTT\n\n${blocks.join('\n\n')}\n` : 'WEBVTT\n\n';
}

async function fetchGoogleTranslateBatch(joinedText, sourceLang = 'auto') {
  const safeSl = String(sourceLang || 'auto').trim() || 'auto';
  const cacheKey = crypto.createHash('sha1').update(`${safeSl}:${joinedText}`).digest('hex');
  const cached = translateCache.get(cacheKey);
  if (cached) {
    return cached;
  }

  const url =
    `https://translate.googleapis.com/translate_a/single?client=gtx&sl=${encodeURIComponent(safeSl)}&tl=vi&dt=t&q=` +
    encodeURIComponent(joinedText);

  const response = await fetch(url, {
    headers: { 'user-agent': SUBTITLE_HEADERS['user-agent'] },
    signal: AbortSignal.timeout(UPSTREAM_TIMEOUT_MS),
  });
  if (!response.ok) {
    throw new HttpError(502, `Translation service returned HTTP ${response.status}`, 'Bad Gateway');
  }

  const payload = await response.json();
  const segments = Array.isArray(payload?.[0]) ? payload[0] : [];
  const translated = segments
    .map((seg) => (Array.isArray(seg) && typeof seg[0] === 'string' ? seg[0] : ''))
    .join('');

  translateCache.set(cacheKey, translated, TRANSLATE_CACHE_TTL_MS);
  return translated;
}

async function translateLineGroup(lines, sourceLang = 'auto') {
  if (lines.length === 0) {
    return [];
  }
  const singleLineTexts = lines.map((line) => line.replace(/[\r\n]+/g, ' ').trim());
  if (singleLineTexts.length === 1) {
    const out = await fetchGoogleTranslateBatch(singleLineTexts[0], sourceLang);
    return [out.replace(/[\r\n]+/g, ' ').trim() || singleLineTexts[0]];
  }

  const translatedJoined = await fetchGoogleTranslateBatch(singleLineTexts.join('\n'), sourceLang);
  const splitLines = translatedJoined
    .replace(/\r\n?/g, '\n')
    .split('\n')
    .map((line) => line.trim());

  if (splitLines.length === singleLineTexts.length) {
    return splitLines.map((line, idx) => line || singleLineTexts[idx]);
  }

  const mid = Math.ceil(singleLineTexts.length / 2);
  const [left, right] = await Promise.all([
    translateLineGroup(singleLineTexts.slice(0, mid), sourceLang),
    translateLineGroup(singleLineTexts.slice(mid), sourceLang),
  ]);
  return [...left, ...right];
}

export async function translateTextsToVietnamese(texts, context = {}) {
  if (!Array.isArray(texts) || texts.length === 0) {
    return [];
  }

  const cleanList = texts.map((item) => String(item || '').replace(/[\r\n]+/g, ' ').trim());
  const register = detectFilmRegister(context, cleanList);
  const sourceLang = resolveGoogleSourceLang(context.sourceLanguage, cleanList);
  const preparedList = preprocessSourceLinesForTranslation(cleanList, {
    register,
    sourceLanguage: context.sourceLanguage,
  });

  const batches = [];
  let currentBatch = [];
  let currentLen = 0;

  for (let idx = 0; idx < cleanList.length; idx += 1) {
    const rawText = cleanList[idx];
    if (!rawText) continue;
    const prepText = preparedList[idx] || rawText;
    const itemLen = prepText.length + 1;
    if (currentBatch.length > 0 && currentLen + itemLen > TRANSLATE_BATCH_CHARS) {
      batches.push(currentBatch);
      currentBatch = [];
      currentLen = 0;
    }
    currentBatch.push({ idx, rawText, prepText });
    currentLen += itemLen;
  }
  if (currentBatch.length > 0) {
    batches.push(currentBatch);
  }

  const output = [...cleanList];
  let cursor = 0;
  let rollingPrev = Array.isArray(context.previousLines) ? [...context.previousLines] : [];
  await Promise.all(
    Array.from({ length: Math.min(TRANSLATE_CONCURRENCY, batches.length) }, async () => {
      while (cursor < batches.length) {
        const batchIdx = cursor;
        cursor += 1;
        const batch = batches[batchIdx];
        const rawBatchTexts = batch.map((entry) => entry.rawText);
        const llmLines = await translateBatchWithLlm(rawBatchTexts, {
          ...context,
          register,
          previousLines: rollingPrev,
        });
        let finalBatchLines;
        if (llmLines) {
          finalBatchLines = llmLines;
        } else {
          const translatedLines = await translateLineGroup(
            batch.map((entry) => entry.prepText),
            sourceLang
          );
          finalBatchLines = localizeVietnameseFilmLines(translatedLines, rawBatchTexts, {
            register,
          });
        }
        for (let i = 0; i < batch.length; i += 1) {
          output[batch[i].idx] = finalBatchLines[i] || batch[i].rawText;
        }
        rollingPrev = finalBatchLines.slice(-4);
      }
    })
  );

  return output;
}

async function fetchExternalSubtitleText(rawUrl) {
  const validated = await assertSafeExternalUrl(rawUrl);
  const response = await fetch(validated.toString(), {
    headers: SUBTITLE_HEADERS,
    signal: AbortSignal.timeout(UPSTREAM_TIMEOUT_MS),
  });
  if (response.status === 404) {
    throw new HttpError(404, 'Subtitle file not found');
  }
  if (!response.ok) {
    throw new HttpError(502, `Subtitle upstream returned HTTP ${response.status}`, 'Bad Gateway');
  }

  const text = await response.text();
  if (Buffer.byteLength(text, 'utf8') > MAX_SUBTITLE_BYTES) {
    throw new HttpError(413, 'Subtitle file exceeds size limit');
  }
  if (/^\s*(?:<!doctype|<html\b)/i.test(text)) {
    throw new HttpError(502, 'Subtitle upstream returned HTML instead of subtitle data', 'Bad Gateway');
  }
  return text;
}

function buildSignedSubtitleUrl({ apiPublicUrl, upstreamUrl, translateTo = null }) {
  const base = String(apiPublicUrl || 'http://localhost:4000').replace(/\/+$/, '');
  const token = signSubtitleProxyToken({
    url: upstreamUrl,
    ...(translateTo ? { translateTo } : {}),
  });
  return `${base}/v1/playback/subtitles/vtt?token=${encodeURIComponent(token)}`;
}

async function convertAndMaybeTranslateToVtt(rawText, { translateToVi = false } = {}) {
  const baseVtt = srtToWebVtt(rawText);
  const cues = parseWebVttCues(baseVtt);
  if (cues.length === 0) {
    throw new HttpError(422, 'No valid subtitle cues found');
  }
  if (!translateToVi) {
    return {
      vtt: serializeWebVttCues(cues),
      cueCount: cues.length,
      translated: false,
    };
  }

  const boundedCues = cues.slice(0, MAX_TRANSLATE_CUES);
  const translatedTexts = await translateTextsToVietnamese(boundedCues.map((c) => c.text));
  const translatedCues = boundedCues.map((cue, idx) => ({
    ...cue,
    text: translatedTexts[idx] || cue.text,
  }));

  return {
    vtt: serializeWebVttCues(translatedCues),
    cueCount: translatedCues.length,
    translated: true,
  };
}

export async function serveSignedSubtitleVtt(token) {
  const payload = verifySubtitleProxyToken(token);
  const upstreamUrl = typeof payload.url === 'string' ? payload.url.trim() : '';
  const translateToVi = payload.translateTo === 'vi';
  if (!upstreamUrl) {
    throw new HttpError(400, 'Subtitle token is missing upstream URL');
  }

  const cacheKey = `${translateToVi ? 'vi' : 'orig'}:${upstreamUrl}`;
  const cached = vttCache.get(cacheKey);
  if (cached) {
    return cached;
  }

  if (inFlightVtt.has(cacheKey)) {
    return inFlightVtt.get(cacheKey);
  }

  const task = (async () => {
    const rawText = await fetchExternalSubtitleText(upstreamUrl);
    const { vtt } = await convertAndMaybeTranslateToVtt(rawText, { translateToVi });
    vttCache.set(cacheKey, vtt, VTT_CACHE_TTL_MS);
    return vtt;
  })().finally(() => {
    inFlightVtt.delete(cacheKey);
  });

  inFlightVtt.set(cacheKey, task);
  return task;
}

export async function createCustomVietsubTrack({
  url,
  content,
  label,
  translateToVi = true,
  apiPublicUrl = 'http://localhost:4000',
}) {
  const cleanUrl = typeof url === 'string' ? url.trim() : '';
  const rawContent = typeof content === 'string' ? content : '';

  let sourceText = '';
  if (cleanUrl) {
    sourceText = await fetchExternalSubtitleText(cleanUrl);
  } else if (rawContent.trim()) {
    if (Buffer.byteLength(rawContent, 'utf8') > MAX_SUBTITLE_BYTES) {
      throw new HttpError(413, 'Subtitle content exceeds size limit');
    }
    sourceText = rawContent;
  } else {
    throw new HttpError(400, 'Subtitle url or content is required');
  }

  const { vtt, cueCount, translated } = await convertAndMaybeTranslateToVtt(sourceText, {
    translateToVi: Boolean(translateToVi),
  });

  const cacheId = crypto.randomUUID();
  customVttCache.set(cacheId, vtt, CUSTOM_VTT_TTL_MS);

  const cleanLabel =
    typeof label === 'string' && label.trim()
      ? label.trim().slice(0, 64)
      : translated
        ? 'Tiếng Việt (AI Vietsub)'
        : 'Phụ đề ngoài';
  const base = String(apiPublicUrl || 'http://localhost:4000').replace(/\/+$/, '');

  return {
    track: {
      id: deterministicUuid(`custom-sub:${cacheId}`),
      languageCode: translated ? 'vi' : 'und',
      label: cleanLabel,
      format: 'vtt',
      url: `${base}/v1/playback/subtitles/cached/${cacheId}.vtt`,
      isDefault: true,
    },
    cueCount,
    translated,
  };
}

export function storeCustomVtt(cacheId, vttText) {
  const cleanId = String(cacheId || '').trim();
  if (!UUID_RE.test(cleanId)) {
    throw new HttpError(400, 'Invalid subtitle id');
  }
  customVttCache.set(cleanId, String(vttText || 'WEBVTT\n\n'), CUSTOM_VTT_TTL_MS);
}

export function getCachedCustomVtt(cacheId) {
  if (!UUID_RE.test(String(cacheId || '').trim())) {
    throw new HttpError(400, 'Invalid subtitle id');
  }
  const vtt = customVttCache.get(cacheId.trim());
  if (!vtt) {
    throw new HttpError(404, 'Custom subtitle expired or not found');
  }
  return vtt;
}

async function fetchJsonWithTimeout(url, timeoutMs = DISCOVERY_TIMEOUT_MS) {
  const cached = discoveryCache.get(url);
  if (cached) {
    return cached;
  }
  const validated = await assertSafeExternalUrl(url);
  const response = await fetch(validated.toString(), {
    headers: {
      'user-agent': SUBTITLE_HEADERS['user-agent'],
      accept: 'application/json',
    },
    signal: AbortSignal.timeout(timeoutMs),
  });
  if (!response.ok) {
    return null;
  }
  const payload = await response.json();
  discoveryCache.set(url, payload, DISCOVERY_CACHE_TTL_MS);
  return payload;
}

function isUsableSubtitleCandidate(url) {
  if (typeof url !== 'string' || !/^https?:\/\//i.test(url.trim())) {
    return false;
  }
  return !/\/format-ass\b/i.test(url);
}

async function discoverOpenSubtitles({ imdbId, titleType, episodeNumber, apiPublicUrl }) {
  if (!IMDB_ID_RE.test(String(imdbId || '').trim())) {
    return [];
  }
  const cleanImdb = imdbId.trim().toLowerCase();
  const epNum = Number.isInteger(episodeNumber) && episodeNumber >= 1 ? episodeNumber : 1;
  const endpoint =
    titleType === 'series'
      ? `https://opensubtitles-v3.strem.io/subtitles/series/${cleanImdb}:1:${epNum}.json`
      : `https://opensubtitles-v3.strem.io/subtitles/movie/${cleanImdb}.json`;

  const payload = await fetchJsonWithTimeout(endpoint).catch(() => null);
  const list = Array.isArray(payload?.subtitles) ? payload.subtitles : [];
  if (list.length === 0) {
    return [];
  }

  const viMatch = list.find(
    (s) => /^(?:vi|vie)$/i.test(String(s?.lang || '').trim()) && isUsableSubtitleCandidate(s?.url)
  );
  const enMatch =
    list.find(
      (s) => /^(?:en|eng)$/i.test(String(s?.lang || '').trim()) && isUsableSubtitleCandidate(s?.url)
    ) ||
    list.find((s) => isUsableSubtitleCandidate(s?.url));

  const tracks = [];
  if (viMatch) {
    tracks.push({
      id: deterministicUuid(`osv3:vi:${cleanImdb}:${epNum}:${viMatch.url}`),
      languageCode: 'vi',
      label: 'Tiếng Việt (Vietsub)',
      format: 'vtt',
      url: buildSignedSubtitleUrl({ apiPublicUrl, upstreamUrl: viMatch.url }),
      isDefault: true,
    });
  }

  if (enMatch && (!viMatch || enMatch.url !== viMatch.url)) {
    const enLang = String(enMatch.lang || '').toLowerCase();
    if (!viMatch) {
      tracks.push({
        id: deterministicUuid(`osv3:aivi:${cleanImdb}:${epNum}:${enMatch.url}`),
        languageCode: 'vi',
        label: 'Tiếng Việt (AI Vietsub)',
        format: 'vtt',
        url: buildSignedSubtitleUrl({
          apiPublicUrl,
          upstreamUrl: enMatch.url,
          translateTo: 'vi',
        }),
        isDefault: true,
      });
    }
    tracks.push({
      id: deterministicUuid(`osv3:orig:${cleanImdb}:${epNum}:${enMatch.url}`),
      languageCode: enLang.startsWith('en') ? 'en' : enLang || 'en',
      label: enLang.startsWith('en') ? 'Tiếng Anh' : `Phụ đề gốc (${enMatch.lang || 'EN'})`,
      format: 'vtt',
      url: buildSignedSubtitleUrl({ apiPublicUrl, upstreamUrl: enMatch.url }),
      isDefault: false,
    });
  }

  return tracks;
}

function rankArchiveSubtitleFile(file) {
  const name = String(file?.name || '');
  const lower = name.toLowerCase();
  if (!/\.(vtt|srt)$/i.test(lower)) return -1;
  if (/\.(word|char)\./i.test(lower)) return -1;
  let score = lower.endsWith('.vtt') ? 20 : 10;
  if (/(?:^|[._-])(vi|vie|viet)(?:[._-]|$)/i.test(lower)) score += 100;
  else if (/(?:^|[._-])(en|eng)(?:[._-]|$)/i.test(lower)) score += 30;
  if (!lower.includes('.asr.')) score += 15;
  return score;
}

async function discoverArchiveSubtitles({ titleSlug, apiPublicUrl }) {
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
      url: buildSignedSubtitleUrl({ apiPublicUrl, upstreamUrl, translateTo: 'vi' }),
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

async function discoverPeerTubeSubtitles({ titleSlug, apiPublicUrl }) {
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

  const viCap = captions.find(
    (c) => /^vi\b/i.test(String(c?.language?.id || '')) && typeof c?.captionPath === 'string'
  );
  const tracks = [];

  for (const cap of captions) {
    if (typeof cap?.captionPath !== 'string' || !cap.captionPath.trim()) continue;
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
      if (!viCap && tracks.length === 0) {
        tracks.push({
          id: deterministicUuid(`pt:aivi:${host}:${uuid}:${langId}`),
          languageCode: 'vi',
          label: 'Tiếng Việt (AI Vietsub)',
          format: 'vtt',
          url: buildSignedSubtitleUrl({ apiPublicUrl, upstreamUrl, translateTo: 'vi' }),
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

function normalizeSearchTitle(rawTitle) {
  return String(rawTitle || '')
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, ' ')
    .trim();
}

function pickLatinQuery(originalTitle, title) {
  for (const candidate of [originalTitle, title]) {
    const clean = String(candidate || '').trim();
    const asciiLetters = (clean.match(/[a-z]/gi) || []).length;
    if (asciiLetters >= 2) {
      return clean;
    }
  }
  return '';
}

export async function discoverImdbIdFromCinemeta({
  title,
  originalTitle,
  releaseYear,
  titleType = 'movie',
} = {}) {
  const baseUrl = String(env.cinemetaBaseUrl || '').trim().replace(/\/+$/, '');
  const query = pickLatinQuery(originalTitle, title);
  if (!baseUrl || !query) {
    return null;
  }

  const catalogType = titleType === 'series' ? 'series' : 'movie';
  const endpoint = `${baseUrl}/catalog/${catalogType}/top/search=${encodeURIComponent(query)}.json`;
  const payload = await fetchJsonWithTimeout(endpoint, 2000).catch(() => null);
  const metas = Array.isArray(payload?.metas) ? payload.metas : [];
  if (metas.length === 0) {
    return null;
  }

  const normalizedQuery = normalizeSearchTitle(query);
  const targetYear = Number.parseInt(String(releaseYear || ''), 10);

  for (const meta of metas) {
    const imdbId = String(meta?.id || '').trim();
    if (!IMDB_ID_RE.test(imdbId)) continue;
    const metaTitle = normalizeSearchTitle(meta?.name);
    if (!metaTitle) continue;
    const titleMatch =
      metaTitle === normalizedQuery ||
      metaTitle.startsWith(`${normalizedQuery} `) ||
      normalizedQuery.startsWith(`${metaTitle} `);
    if (!titleMatch) continue;

    if (Number.isInteger(targetYear) && targetYear > 1900) {
      const yearMatch = String(meta?.releaseInfo || meta?.year || '').match(/\d{4}/);
      if (yearMatch) {
        const metaYear = Number.parseInt(yearMatch[0], 10);
        if (Math.abs(metaYear - targetYear) > 1) continue;
      }
    }
    return imdbId.toLowerCase();
  }

  return null;
}

export async function resolveSubtitlesForEpisode({
  episode,
  titleMeta = null,
  apiPublicUrl = 'http://localhost:4000',
}) {
  if (!episode) {
    return [];
  }

  let imdbId = titleMeta?.imdbId || episode.imdbId || null;
  const titleSlug = episode.titleSlug || '';
  const titleType = episode.titleType || titleMeta?.type || 'movie';
  const episodeNumber = episode.episodeNumber ?? 1;

  if (
    !imdbId &&
    titleMeta &&
    !/^(?:ai:cn~|ai:ac~)/i.test(titleSlug) &&
    (titleMeta.originalTitle || titleMeta.title)
  ) {
    imdbId = await discoverImdbIdFromCinemeta({
      title: titleMeta.title,
      originalTitle: titleMeta.originalTitle,
      releaseYear: titleMeta.releaseYear,
      titleType,
    }).catch(() => null);
  }

  const tasks = [];
  if (imdbId) {
    tasks.push(discoverOpenSubtitles({ imdbId, titleType, episodeNumber, apiPublicUrl }));
  }
  if (/^(?:ia:|ai:ia~)/i.test(titleSlug)) {
    tasks.push(discoverArchiveSubtitles({ titleSlug, apiPublicUrl }));
  }
  if (/^(?:pt:|ai:pt~)/i.test(titleSlug)) {
    tasks.push(discoverPeerTubeSubtitles({ titleSlug, apiPublicUrl }));
  }

  if (tasks.length === 0) {
    return [];
  }

  const settled = await Promise.allSettled(tasks);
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

  merged.sort((a, b) => Number(Boolean(b.isDefault)) - Number(Boolean(a.isDefault)));
  return merged;
}

export function clearSubtitleCaches() {
  discoveryCache.clear();
  vttCache.clear();
  customVttCache.clear();
  translateCache.clear();
  inFlightVtt.clear();
}

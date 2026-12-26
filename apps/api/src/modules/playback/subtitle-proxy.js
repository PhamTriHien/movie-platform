import crypto from 'node:crypto';
import { gunzipSync, inflateRawSync } from 'node:zlib';
import { HttpError } from '../../common/errors.js';
import {
  fetchWithSafeRedirects,
  readBufferWithLimit,
} from '../../common/ssrf.js';
import {
  createTtlCache,
  deterministicUuid,
} from '../../integrations/video-provider/provider-utils.js';
import {
  signSubtitleProxyToken,
  verifySubtitleProxyToken,
} from './playback-token.service.js';
import {
  applyUserGlossaryToStoryBible,
  loadUserStoryBibleGlossary,
} from './story-bible-store.service.js';
import { createEpisodeStoryBible } from './subtitle-context-translator.js';
import {
  MAX_TRANSLATE_CUES,
  compactSubtitleContext,
  translateTextsWithMeta,
} from './subtitle-translate.js';
import {
  decodeSubtitleBuffer,
  deduplicateOverlappingCues,
  parseWebVttCues,
  parseXTimestampMapOffset,
  serializeWebVttCues,
  shiftWebVttCues,
  shiftWebVttText,
  srtToWebVtt,
} from './subtitle-vtt.util.js';

const VTT_CACHE_TTL_MS = 60 * 60 * 1000;
const CUSTOM_VTT_TTL_MS = 6 * 60 * 60 * 1000;
const PARTIAL_CUSTOM_VTT_TTL_MS = 5 * 60 * 1000;
const UPSTREAM_TIMEOUT_MS = 7000;
const MAX_SUBTITLE_BYTES = 2 * 1024 * 1024;
const MAX_HLS_SUBTITLE_SEGMENTS = 2400;
const MAX_HLS_SUBTITLE_TOTAL_BYTES = 16 * 1024 * 1024;
const HLS_SEGMENT_CONCURRENCY = 6;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ALLOWED_SUBTITLE_PROXY_HEADERS = new Map([
  ['referer', 'Referer'],
  ['origin', 'Origin'],
  ['user-agent', 'User-Agent'],
]);

export const SUBTITLE_HEADERS = {
  'user-agent':
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
  accept: 'text/vtt, application/x-subrip, text/plain, */*',
};

const vttCache = createTtlCache(400);
const customVttCache = createTtlCache(400);
const inFlightVtt = new Map();

export function sanitizeSubtitleProxyHeaders(rawHeaders) {
  if (!rawHeaders || typeof rawHeaders !== 'object' || Array.isArray(rawHeaders)) {
    return null;
  }
  const clean = {};
  for (const [key, value] of Object.entries(rawHeaders)) {
    if (typeof value !== 'string') continue;
    const canonical = ALLOWED_SUBTITLE_PROXY_HEADERS.get(key.trim().toLowerCase());
    if (!canonical) continue;
    const safeVal = value.replace(/[\r\n]+/g, '').trim().slice(0, 512);
    if (safeVal) {
      clean[canonical] = safeVal;
    }
  }
  return Object.keys(clean).length > 0 ? clean : null;
}

export function mergeSubtitleHeaders(extraHeaders = {}) {
  const merged = { ...SUBTITLE_HEADERS };
  if (!extraHeaders || typeof extraHeaders !== 'object' || Array.isArray(extraHeaders)) {
    return merged;
  }
  for (const [key, value] of Object.entries(extraHeaders)) {
    if (typeof value !== 'string') continue;
    const safeVal = value.replace(/[\r\n]+/g, '').trim();
    if (!safeVal) continue;
    const lower = key.trim().toLowerCase();
    if (lower === 'user-agent') {
      merged['user-agent'] = safeVal;
    } else if (lower === 'accept') {
      merged.accept = safeVal;
    } else {
      merged[key] = safeVal;
    }
  }
  return merged;
}

function extractSubtitleFromZipBuffer(zipBuf) {
  let eocdOffset = -1;
  const minOffset = Math.max(0, zipBuf.length - 65557);
  for (let i = zipBuf.length - 22; i >= minOffset; i -= 1) {
    if (zipBuf.readUInt32LE(i) === 0x06054b50) {
      eocdOffset = i;
      break;
    }
  }
  if (eocdOffset === -1) {
    throw new HttpError(502, 'Invalid zipped subtitle archive', 'Bad Gateway');
  }

  const cdOffset = zipBuf.readUInt32LE(eocdOffset + 16);
  const entryCount = zipBuf.readUInt16LE(eocdOffset + 10);
  const candidates = [];
  let sawOversizedSubtitle = false;
  let cursor = cdOffset;

  for (let idx = 0; idx < entryCount && cursor + 46 <= zipBuf.length; idx += 1) {
    if (zipBuf.readUInt32LE(cursor) !== 0x02014b50) break;
    const compressionMethod = zipBuf.readUInt16LE(cursor + 10);
    const compressedSize = zipBuf.readUInt32LE(cursor + 20);
    const uncompressedSize = zipBuf.readUInt32LE(cursor + 24);
    const nameLen = zipBuf.readUInt16LE(cursor + 28);
    const extraLen = zipBuf.readUInt16LE(cursor + 30);
    const commentLen = zipBuf.readUInt16LE(cursor + 32);
    const localHeaderOffset = zipBuf.readUInt32LE(cursor + 42);
    const fileName = zipBuf.subarray(cursor + 46, cursor + 46 + nameLen).toString('utf8');
    cursor += 46 + nameLen + extraLen + commentLen;

    const lowerName = fileName.toLowerCase();
    if (
      fileName.endsWith('/') ||
      lowerName.includes('__macosx/') ||
      !/\.(?:vtt|srt|ass|ssa)$/i.test(lowerName)
    ) {
      continue;
    }
    if (uncompressedSize > MAX_SUBTITLE_BYTES) {
      sawOversizedSubtitle = true;
      continue;
    }
    const formatPriority = lowerName.endsWith('.vtt')
      ? 3
      : lowerName.endsWith('.srt')
        ? 2
        : 1;
    candidates.push({
      compressionMethod,
      compressedSize,
      localHeaderOffset,
      formatPriority,
    });
  }

  if (candidates.length === 0) {
    if (sawOversizedSubtitle) {
      throw new HttpError(413, 'Subtitle file exceeds size limit');
    }
    throw new HttpError(422, 'No subtitle files found in archive');
  }

  candidates.sort((a, b) => b.formatPriority - a.formatPriority);
  let lastExtractError = null;
  for (const best of candidates) {
    if (
      best.localHeaderOffset + 30 > zipBuf.length ||
      zipBuf.readUInt32LE(best.localHeaderOffset) !== 0x04034b50
    ) {
      lastExtractError = new HttpError(502, 'Corrupted zip subtitle header', 'Bad Gateway');
      continue;
    }
    const localNameLen = zipBuf.readUInt16LE(best.localHeaderOffset + 26);
    const localExtraLen = zipBuf.readUInt16LE(best.localHeaderOffset + 28);
    const dataStart = best.localHeaderOffset + 30 + localNameLen + localExtraLen;
    const dataEnd = dataStart + best.compressedSize;
    if (dataEnd > zipBuf.length) {
      lastExtractError = new HttpError(502, 'Truncated zip subtitle payload', 'Bad Gateway');
      continue;
    }

    const slice = zipBuf.subarray(dataStart, dataEnd);
    if (best.compressionMethod === 0) {
      if (slice.byteLength > MAX_SUBTITLE_BYTES) {
        sawOversizedSubtitle = true;
        continue;
      }
      return slice;
    }
    if (best.compressionMethod === 8) {
      try {
        const inflated = inflateRawSync(slice, { maxOutputLength: MAX_SUBTITLE_BYTES + 1 });
        if (inflated.byteLength > MAX_SUBTITLE_BYTES) {
          sawOversizedSubtitle = true;
          continue;
        }
        return inflated;
      } catch (err) {
        if (err?.code === 'ERR_BUFFER_TOO_LARGE') {
          sawOversizedSubtitle = true;
          continue;
        }
        lastExtractError = new HttpError(
          502,
          'Failed to decompress zipped subtitle payload',
          'Bad Gateway'
        );
        continue;
      }
    }
    lastExtractError = new HttpError(
      502,
      'Unsupported zip compression method for subtitle',
      'Bad Gateway'
    );
  }

  if (sawOversizedSubtitle) {
    throw new HttpError(413, 'Subtitle file exceeds size limit');
  }
  throw lastExtractError || new HttpError(502, 'Failed to extract zipped subtitle payload', 'Bad Gateway');
}

async function fetchSingleSubtitlePayload(rawUrl, extraHeaders = {}) {
  const { response, finalUrl } = await fetchWithSafeRedirects(rawUrl, {
    headers: mergeSubtitleHeaders(extraHeaders),
    maxRedirects: 3,
    timeoutMs: UPSTREAM_TIMEOUT_MS,
  });
  if (response.status === 404) {
    response.body?.cancel?.().catch(() => {});
    throw new HttpError(404, 'Subtitle file not found');
  }
  if (!response.ok) {
    response.body?.cancel?.().catch(() => {});
    throw new HttpError(502, `Subtitle upstream returned HTTP ${response.status}`, 'Bad Gateway');
  }

  const rawBuf = await readBufferWithLimit(response, MAX_SUBTITLE_BYTES);

  let decodedBuf = rawBuf;
  if (rawBuf.length >= 2 && rawBuf[0] === 0x1f && rawBuf[1] === 0x8b) {
    try {
      decodedBuf = gunzipSync(rawBuf, { maxOutputLength: MAX_SUBTITLE_BYTES + 1 });
    } catch (err) {
      if (err?.code === 'ERR_BUFFER_TOO_LARGE') {
        throw new HttpError(413, 'Subtitle file exceeds size limit');
      }
      throw new HttpError(502, 'Invalid gzipped subtitle payload', 'Bad Gateway');
    }
    if (decodedBuf.byteLength > MAX_SUBTITLE_BYTES) {
      throw new HttpError(413, 'Subtitle file exceeds size limit');
    }
  } else if (
    rawBuf.length >= 4 &&
    rawBuf[0] === 0x50 &&
    rawBuf[1] === 0x4b &&
    rawBuf[2] === 0x03 &&
    rawBuf[3] === 0x04
  ) {
    decodedBuf = extractSubtitleFromZipBuffer(rawBuf);
  }

  const text = decodeSubtitleBuffer(decodedBuf, response.headers.get('content-type') || '');
  if (Buffer.byteLength(text, 'utf8') > MAX_SUBTITLE_BYTES) {
    throw new HttpError(413, 'Subtitle file exceeds size limit');
  }
  if (/^\s*(?:<!doctype|<html\b)/i.test(text)) {
    throw new HttpError(502, 'Subtitle upstream returned HTML instead of subtitle data', 'Bad Gateway');
  }
  return { text, finalUrl };
}

export async function fetchExternalSubtitleText(rawUrl, extraHeaders = {}) {
  const { text, finalUrl } = await fetchSingleSubtitlePayload(rawUrl, extraHeaders);
  if (/^#EXTM3U\b/m.test(text) && /#EXTINF:/m.test(text) && !/#EXT-X-STREAM-INF/m.test(text)) {
    const segUrls = [];
    for (const rawLine of text.split(/\r?\n/)) {
      const trimmed = rawLine.trim();
      if (!trimmed || trimmed.startsWith('#')) continue;
      segUrls.push(new URL(trimmed, finalUrl).toString());
    }
    if (segUrls.length > 0) {
      const limitedSegUrls = segUrls.slice(0, MAX_HLS_SUBTITLE_SEGMENTS);
      const segResults = new Array(limitedSegUrls.length).fill(null);
      let segCursor = 0;
      let totalBytes = 0;
      let budgetExceeded = false;
      await Promise.all(
        Array.from(
          { length: Math.min(HLS_SEGMENT_CONCURRENCY, limitedSegUrls.length) },
          async () => {
            while (!budgetExceeded && segCursor < limitedSegUrls.length) {
              const i = segCursor;
              segCursor += 1;
              const segPayload = await fetchSingleSubtitlePayload(
                limitedSegUrls[i],
                extraHeaders
              ).catch(() => null);
              if (!segPayload?.text) continue;
              const bytes = Buffer.byteLength(segPayload.text, 'utf8');
              if (totalBytes + bytes > MAX_HLS_SUBTITLE_TOTAL_BYTES) {
                budgetExceeded = true;
                break;
              }
              totalBytes += bytes;
              segResults[i] = segPayload.text;
            }
          }
        )
      );
      const cues = [];
      for (const segText of segResults) {
        if (!segText) continue;
        const offsetSec = parseXTimestampMapOffset(segText);
        const segCues = parseWebVttCues(segText);
        cues.push(...(offsetSec !== 0 ? shiftWebVttCues(segCues, offsetSec) : segCues));
      }
      if (cues.length > 0) {
        return serializeWebVttCues(deduplicateOverlappingCues(cues));
      }
    }
  }
  return text;
}

export function buildSignedSubtitleUrl({
  apiPublicUrl,
  upstreamUrl,
  urls = null,
  translateTo = null,
  context = null,
  headers = null,
  shiftSeconds = 0,
}) {
  const base = String(apiPublicUrl || 'http://localhost:4000').replace(/\/+$/, '');
  const cleanUrls = Array.isArray(urls)
    ? Array.from(new Set(urls.map((u) => String(u || '').trim()).filter(Boolean))).slice(0, 3)
    : [];
  const compactCtx = compactSubtitleContext(context);
  const safeHeaders = sanitizeSubtitleProxyHeaders(headers);
  const parsedShift = Number(shiftSeconds);
  const clampedShift =
    Number.isFinite(parsedShift) && parsedShift !== 0
      ? Math.max(-3600, Math.min(3600, parsedShift))
      : 0;
  const token = signSubtitleProxyToken({
    url: upstreamUrl,
    ...(cleanUrls.length > 1 ? { urls: cleanUrls } : {}),
    ...(translateTo ? { translateTo } : {}),
    ...(compactCtx ? { context: compactCtx } : {}),
    ...(safeHeaders ? { headers: safeHeaders } : {}),
    ...(clampedShift !== 0 ? { shiftSeconds: clampedShift } : {}),
  });
  return `${base}/v1/playback/subtitles/vtt?token=${encodeURIComponent(token)}`;
}

async function convertAndMaybeTranslateToVtt(
  rawText,
  { translateToVi = false, context = {}, shiftSeconds = 0, preloadedUserGlossary = undefined } = {}
) {
  const baseVtt = srtToWebVtt(rawText);
  const rawCues = parseWebVttCues(baseVtt);
  if (rawCues.length === 0) {
    throw new HttpError(422, 'No valid subtitle cues found');
  }
  const cues = shiftSeconds ? shiftWebVttCues(rawCues, shiftSeconds) : rawCues;
  if (cues.length === 0) {
    throw new HttpError(422, 'No valid subtitle cues found');
  }
  if (!translateToVi) {
    return {
      vtt: serializeWebVttCues(cues),
      cueCount: cues.length,
      translated: false,
      partialFailure: false,
    };
  }

  const storyBible =
    context?.storyBible && typeof context.storyBible === 'object'
      ? context.storyBible
      : createEpisodeStoryBible();
  let userGlossaryApplied = Boolean(context?._userGlossaryApplied);
  if (!userGlossaryApplied && preloadedUserGlossary !== undefined) {
    if (preloadedUserGlossary?.entries?.length > 0) {
      applyUserGlossaryToStoryBible(storyBible, preloadedUserGlossary);
    }
    userGlossaryApplied = true;
  } else if (
    !userGlossaryApplied &&
    typeof context?.titleSlug === 'string' &&
    context.titleSlug.trim()
  ) {
    const userGlossary = await loadUserStoryBibleGlossary(context.titleSlug);
    if (userGlossary.entries.length > 0) {
      applyUserGlossaryToStoryBible(storyBible, userGlossary);
    }
    userGlossaryApplied = true;
  }
  const effectiveContext = {
    ...(context && typeof context === 'object' ? context : {}),
    storyBible,
    _userGlossaryApplied: userGlossaryApplied,
  };

  const headCues = cues.slice(0, MAX_TRANSLATE_CUES);
  const tailCues = cues.slice(MAX_TRANSLATE_CUES);
  const headSpeakers = headCues.some((cue) => cue.speaker || cue.gender)
    ? headCues.map((cue) =>
        cue.speaker || cue.gender
          ? {
              ...(cue.speaker ? { speaker: cue.speaker } : {}),
              ...(cue.gender ? { gender: cue.gender } : {}),
            }
          : null
      )
    : null;
  const { lines: translatedTexts, partialFailure } = await translateTextsWithMeta(
    headCues.map((c) => c.text),
    {
      ...effectiveContext,
      ...(headSpeakers ? { speakers: headSpeakers } : {}),
    }
  );
  const mergedCues = [
    ...headCues.map((cue, idx) => ({
      ...cue,
      text: translatedTexts[idx] || cue.text,
    })),
    ...tailCues,
  ];

  return {
    vtt: serializeWebVttCues(mergedCues),
    cueCount: mergedCues.length,
    translated: true,
    partialFailure,
  };
}

export async function loadSubtitleCuesFromInput({ url, content } = {}) {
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

  const cues = parseWebVttCues(srtToWebVtt(sourceText));
  if (cues.length === 0) {
    throw new HttpError(422, 'No valid subtitle cues found');
  }
  return { sourceText, cues };
}

export async function serveSignedSubtitleVtt(token, { shiftSeconds } = {}) {
  const payload = verifySubtitleProxyToken(token);
  const upstreamUrl = typeof payload.url === 'string' ? payload.url.trim() : '';
  const candidateUrls = Array.from(
    new Set(
      [
        ...(Array.isArray(payload.urls) ? payload.urls : []),
        upstreamUrl,
      ]
        .map((u) => (typeof u === 'string' ? u.trim() : ''))
        .filter(Boolean)
    )
  ).slice(0, 3);
  const translateToVi = payload.translateTo === 'vi';
  const context = compactSubtitleContext(payload.context) || {};
  const safeHeaders = sanitizeSubtitleProxyHeaders(payload.headers);
  const parsedOptShift =
    shiftSeconds !== undefined && shiftSeconds !== null && shiftSeconds !== ''
      ? Number(shiftSeconds)
      : Number(payload.shiftSeconds || 0);
  const effectiveShift = Number.isFinite(parsedOptShift)
    ? Math.max(-3600, Math.min(3600, parsedOptShift))
    : 0;

  if (candidateUrls.length === 0) {
    throw new HttpError(400, 'Subtitle token is missing upstream URL');
  }

  const userGlossary =
    translateToVi && context.titleSlug
      ? await loadUserStoryBibleGlossary(context.titleSlug)
      : null;
  const glossaryKey = userGlossary?.versionHash ? `:g=${userGlossary.versionHash}` : '';
  const ctxKey = Object.keys(context).length > 0
    ? crypto.createHash('sha1').update(JSON.stringify(context)).digest('hex').slice(0, 8)
    : '';
  const hdrKey = safeHeaders
    ? crypto.createHash('sha1').update(JSON.stringify(safeHeaders)).digest('hex').slice(0, 8)
    : '';
  const cacheKey = `${translateToVi ? 'vi' : 'orig'}:${ctxKey}:${hdrKey}${glossaryKey}:${candidateUrls.join('|')}`;
  const cached = vttCache.get(cacheKey);
  if (cached) {
    return effectiveShift !== 0 ? shiftWebVttText(cached, effectiveShift) : cached;
  }

  if (inFlightVtt.has(cacheKey)) {
    const baseVtt = await inFlightVtt.get(cacheKey);
    return effectiveShift !== 0 ? shiftWebVttText(baseVtt, effectiveShift) : baseVtt;
  }

  const task = (async () => {
    let lastError = null;
    for (const candidateUrl of candidateUrls) {
      try {
        const rawText = await fetchExternalSubtitleText(candidateUrl, safeHeaders || {});
        const { vtt, partialFailure } = await convertAndMaybeTranslateToVtt(rawText, {
          translateToVi,
          context,
          preloadedUserGlossary: userGlossary,
        });
        if (!partialFailure) {
          vttCache.set(cacheKey, vtt, VTT_CACHE_TTL_MS);
        }
        return vtt;
      } catch (err) {
        if (err instanceof HttpError && err.statusCode === 403) {
          throw err;
        }
        lastError = err;
      }
    }
    throw lastError || new HttpError(502, 'Unable to fetch subtitle payload', 'Bad Gateway');
  })().finally(() => {
    inFlightVtt.delete(cacheKey);
  });

  inFlightVtt.set(cacheKey, task);
  const baseVtt = await task;
  return effectiveShift !== 0 ? shiftWebVttText(baseVtt, effectiveShift) : baseVtt;
}

export async function createCustomVietsubTrack({
  url,
  content,
  label,
  translateToVi = true,
  apiPublicUrl = 'http://localhost:4000',
  titleSlug = null,
  context = null,
  shiftSeconds = 0,
}) {
  const { sourceText } = await loadSubtitleCuesFromInput({ url, content });

  const compactCtx =
    compactSubtitleContext({
      ...(titleSlug ? { titleSlug } : {}),
      ...(context && typeof context === 'object' ? context : {}),
    }) || {};
  const { vtt, cueCount, translated, partialFailure } = await convertAndMaybeTranslateToVtt(
    sourceText,
    {
      translateToVi: Boolean(translateToVi),
      context: compactCtx,
      shiftSeconds,
    }
  );

  const cacheId = crypto.randomUUID();
  customVttCache.set(
    cacheId,
    vtt,
    partialFailure ? PARTIAL_CUSTOM_VTT_TTL_MS : CUSTOM_VTT_TTL_MS
  );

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

export function clearProxyCaches() {
  vttCache.clear();
  customVttCache.clear();
  inFlightVtt.clear();
}

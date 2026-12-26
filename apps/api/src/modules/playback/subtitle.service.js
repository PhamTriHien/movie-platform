import crypto from 'node:crypto';
import path from 'node:path';
import { gunzipSync } from 'node:zlib';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { assertSafeExternalUrl, clearSsrfDnsCache } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import {
  isSquashedPinyin,
  VI_DIACRITIC_RE,
} from '../../integrations/metadata/title-translation.service.js';
import { fetchWithSafeRedirects } from '../../integrations/video-provider/external-hls.provider.js';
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
import {
  applyConsistentTermsFromBible,
  createEpisodeStoryBible,
  detectFilmRegister,
  isLlmCircuitOpen,
  isLlmTranslationConfigured,
  localizeVietnameseFilmLines,
  mergeStoryBibleGlossary,
  preprocessSourceLinesForTranslation,
  resetLlmCircuitBreaker,
  resolveGoogleSourceLang,
  translateBatchWithLlmResult,
} from './subtitle-context-translator.js';

const DISCOVERY_CACHE_TTL_MS = 30 * 60 * 1000;
const NEGATIVE_DISCOVERY_CACHE_TTL_MS = 3 * 60 * 1000;
const VTT_CACHE_TTL_MS = 60 * 60 * 1000;
const CUSTOM_VTT_TTL_MS = 6 * 60 * 60 * 1000;
const PARTIAL_CUSTOM_VTT_TTL_MS = 5 * 60 * 1000;
const TRANSLATE_CACHE_TTL_MS = 60 * 60 * 1000;
const LINE_TRANSLATE_CACHE_TTL_MS = 24 * 60 * 60 * 1000;
const MAX_LINE_CACHE_ENTRIES = 15000;
const DISK_FLUSH_DEBOUNCE_MS = 1500;
const UPSTREAM_TIMEOUT_MS = 7000;
const DISCOVERY_TIMEOUT_MS = 6000;
const MAX_SUBTITLE_BYTES = 2 * 1024 * 1024;
const MAX_HLS_SUBTITLE_SEGMENTS = 2400;
const MAX_HLS_SUBTITLE_TOTAL_BYTES = 16 * 1024 * 1024;
export const MAX_TRANSLATE_CUES = 6000;
const TRANSLATE_BATCH_CHARS = 3600;
const TRANSLATE_CONCURRENCY = 2;
const HLS_SEGMENT_CONCURRENCY = 6;
const DEFAULT_TRANSLATE_BASE_URL = 'https://translate.googleapis.com/translate_a/single';
const CLIENTS5_TRANSLATE_BASE_URL = 'https://clients5.google.com/translate_a/t';
const FALLBACK_TRANSLATE_BASE_URL = 'https://translate.google.com/translate_a/single';
const NEGATIVE_CACHE_SENTINEL = { __negative: true };

const HOST_RE = /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+$/i;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const IMDB_ID_RE = /^tt\d{4,12}$/i;
const TMDB_ID_RE = /^(?:tmdb:)?(\d{1,10})$/i;
const NON_LATIN_SCRIPT_RE = /[\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af\u0e00-\u0e7f]/;
const ALLOWED_SUBTITLE_PROXY_HEADERS = new Map([
  ['referer', 'Referer'],
  ['origin', 'Origin'],
  ['user-agent', 'User-Agent'],
]);

const discoveryCache = createTtlCache(250);
const vttCache = createTtlCache(400);
const customVttCache = createTtlCache(400);
const translateCache = createTtlCache(2000);
const lineTranslateCache = createTtlCache(MAX_LINE_CACHE_ENTRIES);
const inFlightVtt = new Map();
const inFlightTranslate = new Map();
const inFlightDiscovery = new Map();
let google429CooldownUntilMs = 0;
let google429Streak = 0;
let gtxCooldownUntilMs = 0;
let clients5CooldownUntilMs = 0;

const lineDiskStore = createJsonStore(
  () => path.join(env.dataDir, 'subtitle-translations.v1.json'),
  () => ({ version: 1, entries: {} })
);
const lineDiskMap = new Map();
let lineDiskLoaded = false;
let lineDiskLoadedDir = null;
let lineDiskLoadPromise = null;
let lineDiskFlushTimer = null;
let lineDiskFlushPromise = null;
let lineDiskDirty = false;

function isDefaultTranslateBaseUrl() {
  const raw = String(env.titleTranslateBaseUrl || DEFAULT_TRANSLATE_BASE_URL).trim();
  if (!raw) return true;
  try {
    return new URL(raw).hostname.toLowerCase() === 'translate.googleapis.com';
  } catch {
    return false;
  }
}

function shouldUseLineDiskCache() {
  return process.env.NODE_ENV !== 'test' && isDefaultTranslateBaseUrl();
}

function pruneLineDiskMap() {
  if (lineDiskMap.size <= MAX_LINE_CACHE_ENTRIES) {
    return;
  }
  const sorted = Array.from(lineDiskMap.entries()).sort(
    (a, b) => (b[1]?.updatedAt || 0) - (a[1]?.updatedAt || 0)
  );
  lineDiskMap.clear();
  for (const [key, val] of sorted.slice(0, MAX_LINE_CACHE_ENTRIES)) {
    lineDiskMap.set(key, val);
  }
}

function resetLineDiskState() {
  if (lineDiskFlushTimer) {
    clearTimeout(lineDiskFlushTimer);
    lineDiskFlushTimer = null;
  }
  lineDiskMap.clear();
  lineDiskDirty = false;
  lineDiskLoaded = false;
  lineDiskLoadedDir = null;
  lineDiskLoadPromise = null;
}

async function ensureLineDiskLoaded() {
  if (!shouldUseLineDiskCache()) {
    return;
  }
  const targetDir = env.dataDir;
  if (lineDiskLoaded && lineDiskLoadedDir === targetDir) {
    return;
  }
  if (lineDiskLoadedDir !== null && lineDiskLoadedDir !== targetDir) {
    resetLineDiskState();
  }
  if (!lineDiskLoadPromise) {
    const readDir = targetDir;
    lineDiskLoadPromise = (async () => {
      try {
        const data = await lineDiskStore.read();
        if (env.dataDir !== readDir) {
          return;
        }
        const entries =
          data && typeof data.entries === 'object' && data.entries !== null ? data.entries : {};
        for (const [key, entry] of Object.entries(entries)) {
          if (entry && typeof entry.vi === 'string' && entry.vi.trim()) {
            const updatedAt = Number.isFinite(entry.updatedAt) ? entry.updatedAt : 0;
            lineDiskMap.set(key, { vi: entry.vi, updatedAt });
            lineTranslateCache.set(key, entry.vi, LINE_TRANSLATE_CACHE_TTL_MS);
          }
        }
        pruneLineDiskMap();
        lineDiskLoaded = true;
        lineDiskLoadedDir = readDir;
      } finally {
        lineDiskLoadPromise = null;
      }
    })();
  }
  await lineDiskLoadPromise;
}

async function flushLineDiskCache() {
  if (lineDiskFlushTimer) {
    clearTimeout(lineDiskFlushTimer);
    lineDiskFlushTimer = null;
  }
  if (lineDiskFlushPromise) {
    await lineDiskFlushPromise;
  }
  if (!lineDiskDirty || !shouldUseLineDiskCache()) {
    return;
  }
  const run = (async () => {
    while (lineDiskDirty) {
      lineDiskDirty = false;
      pruneLineDiskMap();
      const snapshot = Array.from(lineDiskMap.entries());
      await lineDiskStore.mutate((state) => {
        state.version = 1;
        const merged =
          state.entries && typeof state.entries === 'object' && state.entries !== null
            ? { ...state.entries }
            : {};
        for (const [key, entry] of snapshot) {
          const existing = merged[key];
          if (!existing || (entry.updatedAt || 0) >= (existing.updatedAt || 0)) {
            merged[key] = { vi: entry.vi, updatedAt: entry.updatedAt || 0 };
          }
        }
        const keys = Object.keys(merged);
        if (keys.length > MAX_LINE_CACHE_ENTRIES) {
          const sorted = Object.entries(merged)
            .sort((a, b) => (b[1]?.updatedAt || 0) - (a[1]?.updatedAt || 0))
            .slice(0, MAX_LINE_CACHE_ENTRIES);
          state.entries = Object.fromEntries(sorted);
        } else {
          state.entries = merged;
        }
      });
    }
  })();
  lineDiskFlushPromise = run;
  try {
    await run;
  } finally {
    if (lineDiskFlushPromise === run) {
      lineDiskFlushPromise = null;
    }
  }
}

function scheduleLineDiskFlush() {
  if (lineDiskFlushTimer) {
    return;
  }
  lineDiskFlushTimer = setTimeout(() => {
    lineDiskFlushTimer = null;
    void flushLineDiskCache().catch(() => {});
  }, DISK_FLUSH_DEBOUNCE_MS);
  lineDiskFlushTimer.unref?.();
}

function setLineCacheEntry(key, value) {
  if (!key || typeof value !== 'string' || !value.trim()) {
    return;
  }
  lineTranslateCache.set(key, value, LINE_TRANSLATE_CACHE_TTL_MS);
  if (shouldUseLineDiskCache()) {
    lineDiskMap.set(key, { vi: value, updatedAt: Date.now() });
    lineDiskDirty = true;
    scheduleLineDiskFlush();
  }
}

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

function splitAssFields(rawPayload, maxParts) {
  const parts = [];
  let start = 0;
  for (let i = 0; i < maxParts - 1; i += 1) {
    const commaIdx = rawPayload.indexOf(',', start);
    if (commaIdx === -1) {
      parts.push(rawPayload.slice(start));
      start = rawPayload.length;
      break;
    }
    parts.push(rawPayload.slice(start, commaIdx));
    start = commaIdx + 1;
  }
  if (parts.length < maxParts) {
    parts.push(rawPayload.slice(start));
  }
  return parts;
}

export function assToWebVtt(rawText) {
  if (typeof rawText !== 'string') {
    return 'WEBVTT\n\n';
  }
  const normalized = rawText.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n').trim();
  if (!normalized) {
    return 'WEBVTT\n\n';
  }

  const lines = normalized.split('\n');
  let inEvents = false;
  let fields = ['layer', 'start', 'end', 'style', 'name', 'marginl', 'marginr', 'marginv', 'effect', 'text'];
  let startIdx = 1;
  let endIdx = 2;
  let textIdx = 9;
  const blocks = [];

  for (const rawLine of lines) {
    const trimmed = rawLine.trim();
    if (!trimmed) continue;

    if (/^\[[^\]]+\]$/.test(trimmed)) {
      inEvents = /^\[Events\]$/i.test(trimmed);
      continue;
    }
    if (!inEvents) continue;

    if (/^Format:/i.test(trimmed)) {
      fields = trimmed
        .slice(7)
        .split(',')
        .map((field) => field.trim().toLowerCase());
      const sIdx = fields.indexOf('start');
      const eIdx = fields.indexOf('end');
      const tIdx = fields.indexOf('text');
      if (sIdx >= 0) startIdx = sIdx;
      if (eIdx >= 0) endIdx = eIdx;
      if (tIdx >= 0) textIdx = tIdx;
      continue;
    }

    if (!/^Dialogue:/i.test(trimmed)) continue;
    const payload = trimmed.slice(9).trimStart();
    const parts = splitAssFields(payload, Math.max(fields.length, textIdx + 1));
    const startTs = normalizeCueTimestamp(parts[startIdx]);
    const endTs = normalizeCueTimestamp(parts[endIdx]);
    if (!startTs || !endTs) continue;

    const startSec = parseVttTimestampToSeconds(startTs);
    const endSec = parseVttTimestampToSeconds(endTs);
    if (startSec === null || endSec === null || endSec <= startSec) continue;

    const rawDialogue = parts[textIdx] || '';
    if (/\{\\[^}]*p[1-9][^}]*\}/i.test(rawDialogue) && !/\{\\[^}]*p0[^}]*\}/i.test(rawDialogue)) {
      continue;
    }

    const cleanedText = rawDialogue
      .replace(/\{[^}]*\}/g, '')
      .replace(/\\[Nn]/g, '\n')
      .replace(/\\h/g, ' ')
      .split('\n')
      .map((line) => line.replace(/[ \t]+/g, ' ').trim())
      .filter(Boolean)
      .join('\n');

    if (!cleanedText) continue;
    blocks.push(`${startTs} --> ${endTs}\n${cleanedText}`);
  }

  return blocks.length > 0 ? `WEBVTT\n\n${blocks.join('\n\n')}\n` : 'WEBVTT\n\n';
}

export function srtToWebVtt(rawText) {
  if (typeof rawText !== 'string') {
    return 'WEBVTT\n\n';
  }
  const normalized = rawText.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n').trim();
  if (!normalized) {
    return 'WEBVTT\n\n';
  }
  if (/\[Events\]/i.test(normalized) && /^Dialogue:/im.test(normalized)) {
    return assToWebVtt(normalized);
  }

  const lines = normalized.split('\n');
  const out = [];
  let inMetadataBlock = false;
  let inCue = false;

  for (let idx = 0; idx < lines.length; idx += 1) {
    const rawLine = lines[idx];
    const trimmed = rawLine.trim();

    if (idx === 0 && /^WEBVTT(?:\s|$)/i.test(trimmed)) {
      continue;
    }
    if (!trimmed) {
      inMetadataBlock = false;
      inCue = false;
      out.push('');
      continue;
    }
    if (!inCue && /^(?:NOTE|STYLE|REGION)(?:\s|$)/i.test(trimmed)) {
      inMetadataBlock = true;
      continue;
    }
    if (!inCue && /^X-TIMESTAMP-MAP\s*=/i.test(trimmed)) {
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
        inCue = true;
        inMetadataBlock = false;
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

export function parseXTimestampMapOffset(vttText) {
  if (typeof vttText !== 'string' || !vttText) return 0;
  const head = vttText.slice(0, 1024);
  const match = head.match(/^X-TIMESTAMP-MAP\s*=\s*(.+)$/im);
  if (!match) return 0;
  const value = match[1];
  const mpegtsMatch = value.match(/MPEGTS\s*:\s*(-?\d+)/i);
  if (!mpegtsMatch) return 0;
  const mpegtsTicks = Number(mpegtsMatch[1]);
  if (!Number.isFinite(mpegtsTicks)) return 0;
  const localMatch = value.match(
    /LOCAL\s*:\s*(\d{1,2}:\d{2}:\d{2}(?:[.,]\d{1,3})?|\d{1,2}:\d{2}(?:[.,]\d{1,3})?)/i
  );
  const localSec = localMatch ? parseVttTimestampToSeconds(localMatch[1]) ?? 0 : 0;
  return mpegtsTicks / 90000 - localSec;
}

export function shiftWebVttCues(cues, shiftSeconds = 0) {
  if (!Array.isArray(cues) || cues.length === 0) {
    return [];
  }
  const shift = Number(shiftSeconds);
  if (!Number.isFinite(shift) || shift === 0) {
    return cues;
  }
  const shifted = [];
  for (const cue of cues) {
    const rawStart = Number(cue.startSeconds || 0) + shift;
    const rawEnd = Number(cue.endSeconds || 0) + shift;
    if (rawEnd <= 0) {
      continue;
    }
    const startSeconds = Math.max(0, Math.round(rawStart * 1000) / 1000);
    const endSeconds = Math.max(startSeconds + 0.05, Math.round(rawEnd * 1000) / 1000);
    shifted.push({
      ...cue,
      index: shifted.length,
      startSeconds,
      endSeconds,
    });
  }
  return shifted;
}

function shiftWebVttText(vttText, shiftSeconds = 0) {
  const shift = Number(shiftSeconds);
  if (!Number.isFinite(shift) || shift === 0) {
    return vttText;
  }
  const cues = parseWebVttCues(vttText);
  return serializeWebVttCues(shiftWebVttCues(cues, shift));
}

function deduplicateOverlappingCues(cues) {
  if (!Array.isArray(cues) || cues.length <= 1) {
    return Array.isArray(cues) ? cues : [];
  }
  const sorted = [...cues].sort(
    (a, b) => a.startSeconds - b.startSeconds || a.endSeconds - b.endSeconds
  );
  const deduped = [];
  for (const cue of sorted) {
    const normText = String(cue.text || '').replace(/\s+/g, ' ').trim().toLowerCase();
    if (!normText) continue;
    let merged = false;
    const checkStart = Math.max(0, deduped.length - 6);
    for (let i = deduped.length - 1; i >= checkStart; i -= 1) {
      const existing = deduped[i];
      if (
        existing._norm === normText &&
        cue.startSeconds <= existing.endSeconds + 0.25 &&
        cue.endSeconds >= existing.startSeconds - 0.25
      ) {
        existing.startSeconds = Math.min(existing.startSeconds, cue.startSeconds);
        existing.endSeconds = Math.max(existing.endSeconds, cue.endSeconds);
        merged = true;
        break;
      }
    }
    if (!merged) {
      deduped.push({
        startSeconds: cue.startSeconds,
        endSeconds: cue.endSeconds,
        text: cue.text,
        _norm: normText,
      });
    }
  }
  return deduped.map(({ startSeconds, endSeconds, text }, idx) => ({
    index: idx,
    startSeconds,
    endSeconds,
    text,
  }));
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

function formatSrtTimestampFromVtt(rawTs) {
  const normalized = normalizeCueTimestamp(rawTs);
  return normalized ? normalized.replace('.', ',') : null;
}

export function convertWebVttToSrt(vttText) {
  if (typeof vttText !== 'string') {
    return '';
  }
  const normalized = vttText.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n');
  if (!normalized.trim()) {
    return '';
  }

  const lines = normalized.split('\n');
  const cues = [];
  let idx = 0;

  if (/^WEBVTT(?:\s|$)/i.test(lines[0].trim())) {
    idx = 1;
    while (idx < lines.length && lines[idx].trim() !== '' && !lines[idx].includes('-->')) {
      idx += 1;
    }
  }

  let inMetadataBlock = false;
  let currentCue = null;

  const flushCue = () => {
    if (!currentCue) return;
    const text = currentCue.lines.join('\n').trim();
    if (text) {
      cues.push({
        start: currentCue.start,
        end: currentCue.end,
        text,
      });
    }
    currentCue = null;
  };

  for (; idx < lines.length; idx += 1) {
    const rawLine = lines[idx];
    const trimmed = rawLine.trim();

    if (!trimmed) {
      flushCue();
      inMetadataBlock = false;
      continue;
    }

    if (!currentCue) {
      if (inMetadataBlock) {
        continue;
      }
      if (/^(?:NOTE|STYLE|REGION)(?:\s|$)/i.test(trimmed)) {
        inMetadataBlock = true;
        continue;
      }
      if (/^X-TIMESTAMP-MAP\s*=/i.test(trimmed)) {
        continue;
      }

      const arrowIdx = trimmed.indexOf('-->');
      if (arrowIdx > 0) {
        const startPart = formatSrtTimestampFromVtt(trimmed.slice(0, arrowIdx));
        const restPart = trimmed.slice(arrowIdx + 3).trim();
        const endToken = restPart.split(/\s+/)[0];
        const endPart = formatSrtTimestampFromVtt(endToken);
        if (startPart && endPart) {
          const startSec = parseVttTimestampToSeconds(startPart);
          const endSec = parseVttTimestampToSeconds(endPart);
          if (startSec !== null && endSec !== null && endSec > startSec) {
            currentCue = { start: startPart, end: endPart, lines: [] };
          }
        }
        continue;
      }

      continue;
    }

    const cleaned = rawLine.replace(/\{\\[^}]*\}/g, '').replace(/[ \t]+$/g, '');
    if (cleaned.trim()) {
      currentCue.lines.push(cleaned);
    }
  }

  flushCue();

  if (cues.length === 0) {
    return '';
  }

  return `${cues
    .map((cue, cueIdx) => `${cueIdx + 1}\n${cue.start} --> ${cue.end}\n${cue.text}`)
    .join('\n\n')}\n`;
}

function parseRetryAfterMs(headerVal, attempt) {
  const backoff = Math.min(5000, 300 * 2 ** attempt);
  if (!headerVal) return backoff;
  const trimmed = String(headerVal).trim();
  const seconds = Number(trimmed);
  if (Number.isFinite(seconds) && seconds >= 0) {
    return Math.min(5000, Math.max(50, Math.round(seconds * 1000)));
  }
  const dateMs = Date.parse(trimmed);
  if (Number.isFinite(dateMs)) {
    return Math.min(5000, Math.max(50, dateMs - Date.now()));
  }
  return backoff;
}

async function sleepUnref(ms) {
  if (ms <= 0) return;
  await new Promise((resolve) => {
    setTimeout(resolve, ms);
  });
}

function parseGoogleTranslatePayload(payload, isDictEndpoint) {
  if (isDictEndpoint) {
    if (!Array.isArray(payload)) {
      return '';
    }
    return payload
      .map((item) => (Array.isArray(item) ? String(item[0] || '') : typeof item === 'string' ? item : ''))
      .join('');
  }
  return Array.isArray(payload?.[0])
    ? payload[0].map((seg) => (Array.isArray(seg) && typeof seg[0] === 'string' ? seg[0] : '')).join('')
    : '';
}

function isTranslateCandidateCooled(candidate, now) {
  if (!candidate) return true;
  if (candidate.kind === 'gtx') return now < gtxCooldownUntilMs;
  if (candidate.kind === 'clients5') return now < clients5CooldownUntilMs;
  return false;
}

async function fetchGoogleTranslateBatch(joinedText, sourceLang = 'auto') {
  const safeSl = String(sourceLang || 'auto').trim() || 'auto';
  const cacheKey = crypto.createHash('sha1').update(`${safeSl}:${joinedText}`).digest('hex');
  const cached = translateCache.get(cacheKey);
  if (cached) {
    return cached;
  }
  if (inFlightTranslate.has(cacheKey)) {
    return inFlightTranslate.get(cacheKey);
  }

  const configuredBaseUrl =
    String(env.titleTranslateBaseUrl || DEFAULT_TRANSLATE_BASE_URL)
      .trim()
      .replace(/\/+$/, '') || DEFAULT_TRANSLATE_BASE_URL;
  const defaultMode = isDefaultTranslateBaseUrl();
  const candidates = defaultMode
    ? (() => {
        const defaultGtx = { url: DEFAULT_TRANSLATE_BASE_URL, isDict: false, kind: 'gtx' };
        const clients5 = { url: CLIENTS5_TRANSLATE_BASE_URL, isDict: true, kind: 'clients5' };
        const fallbackGoogleGtx = { url: FALLBACK_TRANSLATE_BASE_URL, isDict: false, kind: 'gtx' };
        return Date.now() < gtxCooldownUntilMs
          ? [clients5, defaultGtx, fallbackGoogleGtx]
          : [defaultGtx, clients5, fallbackGoogleGtx];
      })()
    : [{ url: configuredBaseUrl, isDict: false, kind: 'custom' }];
  const body = new URLSearchParams({ q: joinedText }).toString();

  const task = (async () => {
    let lastError = null;
    for (let attempt = 0; attempt < 3; attempt += 1) {
      const nowBeforeAttempt = Date.now();
      const bothDefaultCooled =
        nowBeforeAttempt < gtxCooldownUntilMs && nowBeforeAttempt < clients5CooldownUntilMs;
      if (!defaultMode || bothDefaultCooled) {
        const remainingCooldown = google429CooldownUntilMs - Date.now();
        if (remainingCooldown > 0) {
          await sleepUnref(remainingCooldown);
        }
      }

      const candidate = candidates[attempt % candidates.length];
      const endpointUrl = new URL(candidate.url);
      if (candidate.isDict) {
        endpointUrl.searchParams.set('client', 'dict-chrome-ex');
        endpointUrl.searchParams.set('sl', safeSl);
        endpointUrl.searchParams.set('tl', 'vi');
      } else {
        endpointUrl.searchParams.set('client', 'gtx');
        endpointUrl.searchParams.set('sl', safeSl);
        endpointUrl.searchParams.set('tl', 'vi');
        endpointUrl.searchParams.set('dt', 't');
      }

      try {
        const response = await fetch(endpointUrl.toString(), {
          method: 'POST',
          headers: {
            'content-type': 'application/x-www-form-urlencoded;charset=UTF-8',
            'user-agent': SUBTITLE_HEADERS['user-agent'],
          },
          body,
          signal: AbortSignal.timeout(UPSTREAM_TIMEOUT_MS),
        });

        if (response.status === 429 || response.status >= 500) {
          lastError = new HttpError(
            502,
            `Translation service returned HTTP ${response.status}`,
            'Bad Gateway'
          );
          const retryAfterRaw = response.headers.get('retry-after');
          const isExplicitZeroRetry =
            retryAfterRaw !== null && String(retryAfterRaw).trim() === '0';
          const now = Date.now();

          if (defaultMode) {
            if (response.status === 429 && !isExplicitZeroRetry) {
              if (candidate.kind === 'gtx') {
                gtxCooldownUntilMs = Math.max(gtxCooldownUntilMs, now + 60_000);
              } else if (candidate.kind === 'clients5') {
                clients5CooldownUntilMs = Math.max(clients5CooldownUntilMs, now + 60_000);
              }
            }
            const nextCandidate = attempt < 2 ? candidates[(attempt + 1) % candidates.length] : null;
            if (nextCandidate && !isTranslateCandidateCooled(nextCandidate, now)) {
              continue;
            }
          }

          if (response.status === 429 && !isExplicitZeroRetry) {
            const cooldownMs = Math.min(5000, 600 * 2 ** Math.min(google429Streak, 3));
            google429CooldownUntilMs = Math.max(
              google429CooldownUntilMs,
              now + cooldownMs
            );
            google429Streak += 1;
          }
          if (attempt < 2) {
            const waitMs = parseRetryAfterMs(retryAfterRaw, attempt);
            await sleepUnref(waitMs);
            continue;
          }
          throw lastError;
        }

        if (!response.ok) {
          throw new HttpError(
            502,
            `Translation service returned HTTP ${response.status}`,
            'Bad Gateway'
          );
        }

        google429Streak = 0;
        if (candidate.kind === 'gtx') {
          gtxCooldownUntilMs = 0;
        } else if (candidate.kind === 'clients5') {
          clients5CooldownUntilMs = 0;
        }
        const payload = await response.json();
        const translated = parseGoogleTranslatePayload(payload, candidate.isDict);

        translateCache.set(cacheKey, translated, TRANSLATE_CACHE_TTL_MS);
        return translated;
      } catch (err) {
        if (err instanceof HttpError && err.statusCode !== 502) {
          throw err;
        }
        lastError =
          err instanceof HttpError
            ? err
            : new HttpError(502, err?.message || 'Translation request failed', 'Bad Gateway');
        if (attempt < 2 && !(err instanceof HttpError && err.message.includes('HTTP 4'))) {
          const waitMs = Math.min(5000, 300 * 2 ** attempt);
          await sleepUnref(waitMs);
          continue;
        }
        throw lastError;
      }
    }

    throw lastError || new HttpError(502, 'Translation service unavailable', 'Bad Gateway');
  })().finally(() => {
    inFlightTranslate.delete(cacheKey);
  });

  inFlightTranslate.set(cacheKey, task);
  return task;
}

async function translateLineGroup(lines, sourceLang = 'auto', depth = 0) {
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

  if (depth >= 4) {
    return singleLineTexts.map((src, idx) => splitLines[idx] || src);
  }

  const mid = Math.ceil(singleLineTexts.length / 2);
  const [left, right] = await Promise.all([
    translateLineGroup(singleLineTexts.slice(0, mid), sourceLang, depth + 1),
    translateLineGroup(singleLineTexts.slice(mid), sourceLang, depth + 1),
  ]);
  return [...left, ...right];
}

export async function translateTextsWithMeta(texts, context = {}) {
  if (!Array.isArray(texts) || texts.length === 0) {
    return { lines: [], partialFailure: false, engine: 'none' };
  }

  await ensureLineDiskLoaded();

  let effectiveContext = context && typeof context === 'object' ? context : {};
  if (
    typeof effectiveContext.titleSlug === 'string' &&
    effectiveContext.titleSlug.trim() &&
    !effectiveContext._userGlossaryApplied
  ) {
    const userGlossary = await loadUserStoryBibleGlossary(effectiveContext.titleSlug);
    if (userGlossary.entries.length > 0) {
      const targetBible =
        effectiveContext.storyBible && typeof effectiveContext.storyBible === 'object'
          ? effectiveContext.storyBible
          : createEpisodeStoryBible();
      applyUserGlossaryToStoryBible(targetBible, userGlossary);
      effectiveContext = {
        ...effectiveContext,
        storyBible: targetBible,
        _userGlossaryApplied: true,
      };
    }
  }

  const cleanList = texts.map((item) => String(item || '').replace(/[\r\n]+/g, ' ').trim());
  const register = detectFilmRegister(effectiveContext, cleanList);
  const sourceLang = resolveGoogleSourceLang(effectiveContext.sourceLanguage, cleanList);
  const preparedList = preprocessSourceLinesForTranslation(cleanList, {
    register,
    sourceLanguage: effectiveContext.sourceLanguage,
  });

  const userGlossaryHash =
    typeof effectiveContext.storyBible?._userGlossaryHash === 'string' &&
    effectiveContext.storyBible._userGlossaryHash
      ? effectiveContext.storyBible._userGlossaryHash
      : '';

  const engineTag = isLlmTranslationConfigured() && !isLlmCircuitOpen() ? 'llm' : 'mt';
  const output = [...cleanList];
  const uniqueUncachedByKey = new Map();
  let usedLlmCount = 0;
  let usedMtCount = 0;

  for (let idx = 0; idx < cleanList.length; idx += 1) {
    const rawText = cleanList[idx];
    if (!rawText) continue;
    const baseSuffix = userGlossaryHash
      ? `${sourceLang}:${register}:g=${userGlossaryHash}:${rawText}`
      : `${sourceLang}:${register}:${rawText}`;
    const lineKey = `v2:${engineTag}:${baseSuffix}`;
    const cachedLine = lineTranslateCache.get(lineKey);
    if (typeof cachedLine === 'string' && cachedLine.trim()) {
      output[idx] = cachedLine;
      if (engineTag === 'llm') {
        usedLlmCount += 1;
      } else {
        usedMtCount += 1;
      }
      continue;
    }
    const existing = uniqueUncachedByKey.get(lineKey);
    if (existing) {
      existing.indices.push(idx);
      continue;
    }
    uniqueUncachedByKey.set(lineKey, {
      llmKey: `v2:llm:${baseSuffix}`,
      mtKey: `v2:mt:${baseSuffix}`,
      rawText,
      prepText: preparedList[idx] || rawText,
      indices: [idx],
    });
  }

  if (uniqueUncachedByKey.size === 0) {
    const cachedEngine =
      usedLlmCount > 0 ? (usedMtCount > 0 ? 'mixed' : 'llm') : 'google-fallback';
    return { lines: output, partialFailure: false, engine: cachedEngine };
  }

  const batches = [];
  let currentBatch = [];
  let currentLen = 0;

  for (const entry of uniqueUncachedByKey.values()) {
    const itemLen = entry.prepText.length + 1;
    if (currentBatch.length > 0 && currentLen + itemLen > TRANSLATE_BATCH_CHARS) {
      batches.push(currentBatch);
      currentBatch = [];
      currentLen = 0;
    }
    currentBatch.push(entry);
    currentLen += itemLen;
  }
  if (currentBatch.length > 0) {
    batches.push(currentBatch);
  }

  let cursor = 0;
  let succeededBatches = 0;
  let failedBatches = 0;
  let lastBatchError = null;
  const initialPrev = Array.isArray(effectiveContext.previousLines)
    ? effectiveContext.previousLines.slice(-4)
    : [];
  const batchTranslatedLines = new Array(batches.length).fill(null);
  const batchStoryUpdates = new Array(batches.length).fill(null);
  let nextStoryCommitIdx = 0;

  const flushStoryBibleCommits = () => {
    while (nextStoryCommitIdx < batches.length && batchStoryUpdates[nextStoryCommitIdx] !== null) {
      const update = batchStoryUpdates[nextStoryCommitIdx];
      nextStoryCommitIdx += 1;
      if (
        !update ||
        update.failed ||
        !effectiveContext.storyBible ||
        typeof effectiveContext.storyBible !== 'object'
      ) {
        continue;
      }
      if (update.glossary && Object.keys(update.glossary).length > 0) {
        mergeStoryBibleGlossary(effectiveContext.storyBible, update.glossary);
      }
      if (Array.isArray(update.pairs) && update.pairs.length > 0) {
        const existingPairs = Array.isArray(effectiveContext.storyBible.recentPairs)
          ? effectiveContext.storyBible.recentPairs
          : [];
        effectiveContext.storyBible.recentPairs = [...existingPairs, ...update.pairs].slice(-4);
      }
    }
  };

  const resolvePreviousTranslatedLines = (batchIdx) => {
    for (let prevIdx = batchIdx - 1; prevIdx >= 0; prevIdx -= 1) {
      const priorLines = batchTranslatedLines[prevIdx];
      if (Array.isArray(priorLines) && priorLines.length > 0) {
        return priorLines.slice(-4);
      }
    }
    return initialPrev;
  };

  await Promise.all(
    Array.from({ length: Math.min(TRANSLATE_CONCURRENCY, batches.length) }, async () => {
      while (cursor < batches.length) {
        const batchIdx = cursor;
        cursor += 1;
        const batch = batches[batchIdx];
        const rawBatchTexts = batch.map((entry) => entry.rawText);
        const previousLines = resolvePreviousTranslatedLines(batchIdx);
        try {
          const llmResult = await translateBatchWithLlmResult(rawBatchTexts, {
            ...effectiveContext,
            register,
            previousLines,
          });
          let finalBatchLines;
          let batchUsedLlm = false;
          if (llmResult) {
            finalBatchLines = llmResult.lines;
            batchUsedLlm = true;
            usedLlmCount += 1;
            const nextPairs = rawBatchTexts
              .map((raw, i) => ({ raw, vi: String(finalBatchLines[i] || '').trim() }))
              .filter((pair) => pair.raw && pair.vi);
            batchStoryUpdates[batchIdx] = {
              glossary: llmResult.glossary || null,
              pairs: nextPairs,
            };
          } else {
            usedMtCount += 1;
            const translatedLines = await translateLineGroup(
              batch.map((entry) => entry.prepText),
              sourceLang
            );
            finalBatchLines = localizeVietnameseFilmLines(translatedLines, rawBatchTexts, {
              register,
            });
            if (effectiveContext.storyBible && typeof effectiveContext.storyBible === 'object') {
              finalBatchLines = applyConsistentTermsFromBible(
                finalBatchLines,
                rawBatchTexts,
                effectiveContext.storyBible
              );
            }
            batchStoryUpdates[batchIdx] = { glossary: null, pairs: [] };
          }
          batchTranslatedLines[batchIdx] = finalBatchLines
            .map((line) => String(line || '').trim())
            .filter(Boolean);
          flushStoryBibleCommits();
          for (let i = 0; i < batch.length; i += 1) {
            const entry = batch[i];
            const translated = String(finalBatchLines[i] || '').trim();
            const resolved = translated || entry.rawText;
            for (const targetIdx of entry.indices) {
              output[targetIdx] = resolved;
            }
            if (translated) {
              setLineCacheEntry(batchUsedLlm ? entry.llmKey : entry.mtKey, translated);
            }
          }
          succeededBatches += 1;
        } catch (err) {
          batchStoryUpdates[batchIdx] = { failed: true };
          flushStoryBibleCommits();
          failedBatches += 1;
          lastBatchError = err;
        }
      }
    })
  );
  flushStoryBibleCommits();

  const engine = usedLlmCount > 0 ? (usedMtCount > 0 ? 'mixed' : 'llm') : 'google-fallback';

  if (failedBatches > 0) {
    const partialOk =
      batches.length >= 2 && succeededBatches >= Math.ceil(batches.length * 0.5);
    if (!partialOk) {
      throw lastBatchError instanceof HttpError
        ? lastBatchError
        : new HttpError(502, lastBatchError?.message || 'Translation service unavailable', 'Bad Gateway');
    }
    return { lines: output, partialFailure: true, engine };
  }

  return { lines: output, partialFailure: false, engine };
}

export async function translateTextsToVietnamese(texts, context = {}) {
  const result = await translateTextsWithMeta(texts, context);
  return result.lines;
}

export function buildProgressiveWindowOrder(cues, startSeconds = 0, windowSize = 90) {
  if (!Array.isArray(cues) || cues.length === 0) {
    return [];
  }
  const total = cues.length;
  const safeSize = Math.max(1, Math.min(windowSize, total));
  if (total <= Math.min(40, safeSize)) {
    return [Array.from({ length: total }, (_, idx) => idx)];
  }

  const playhead = Math.max(0, Number(startSeconds) || 0);
  const windowStartSec = playhead - 10;
  const windowEndSec = playhead + 180;

  let firstInWindow = -1;
  let lastInWindow = -1;
  let closestIdx = 0;
  let closestDist = Number.POSITIVE_INFINITY;

  for (let i = 0; i < total; i += 1) {
    const start = Number(cues[i]?.startSeconds || 0);
    const end = Number(cues[i]?.endSeconds || start);
    const dist =
      playhead >= start && playhead <= end
        ? 0
        : Math.min(Math.abs(start - playhead), Math.abs(end - playhead));
    if (dist < closestDist) {
      closestDist = dist;
      closestIdx = i;
    }
    if (end >= windowStartSec && start <= windowEndSec) {
      if (firstInWindow === -1) firstInWindow = i;
      lastInWindow = i;
    }
  }

  let minP;
  let maxP;
  if (firstInWindow === -1) {
    minP = closestIdx;
    maxP = closestIdx;
  } else {
    minP = firstInWindow;
    maxP = Math.min(lastInWindow, firstInWindow + safeSize - 1);
  }

  const minPriorityCount = Math.min(40, safeSize, total);
  while (maxP - minP + 1 < minPriorityCount) {
    if (maxP + 1 < total) {
      maxP += 1;
    } else if (minP - 1 >= 0) {
      minP -= 1;
    } else {
      break;
    }
  }

  const windows = [];
  const priorityChunk = [];
  for (let i = minP; i <= maxP; i += 1) {
    priorityChunk.push(i);
  }
  windows.push(priorityChunk);

  let leftCursor = minP - 1;
  let rightCursor = maxP + 1;

  while (leftCursor >= 0 || rightCursor < total) {
    if (rightCursor < total) {
      const end = Math.min(total - 1, rightCursor + safeSize - 1);
      const chunk = [];
      for (let i = rightCursor; i <= end; i += 1) {
        chunk.push(i);
      }
      windows.push(chunk);
      rightCursor = end + 1;
    }
    if (leftCursor >= 0) {
      const start = Math.max(0, leftCursor - safeSize + 1);
      const chunk = [];
      for (let i = start; i <= leftCursor; i += 1) {
        chunk.push(i);
      }
      windows.push(chunk);
      leftCursor = start - 1;
    }
  }

  return windows;
}

function decodeSubtitleBuffer(buf, contentType = '') {
  if (!Buffer.isBuffer(buf) || buf.length === 0) {
    return '';
  }
  if (buf.length >= 3 && buf[0] === 0xef && buf[1] === 0xbb && buf[2] === 0xbf) {
    return new TextDecoder('utf-8').decode(buf.subarray(3));
  }
  if (buf.length >= 2 && buf[0] === 0xff && buf[1] === 0xfe) {
    return new TextDecoder('utf-16le').decode(buf.subarray(2));
  }
  if (buf.length >= 2 && buf[0] === 0xfe && buf[1] === 0xff) {
    return new TextDecoder('utf-16be').decode(buf.subarray(2));
  }

  try {
    return new TextDecoder('utf-8', { fatal: true }).decode(buf);
  } catch {
    // Non-UTF-8 payload; try declared charset or legacy encodings
  }

  const charsetMatch = String(contentType || '').match(/charset\s*=\s*["']?([^;"'\s]+)/i);
  const declaredCharset = charsetMatch ? charsetMatch[1].trim().toLowerCase() : '';
  if (declaredCharset && declaredCharset !== 'utf-8' && declaredCharset !== 'utf8') {
    try {
      return new TextDecoder(declaredCharset, { fatal: true }).decode(buf);
    } catch {
      try {
        return new TextDecoder(declaredCharset).decode(buf);
      } catch {
        // Unsupported charset label
      }
    }
  }

  let highBytes = 0;
  let consecutiveHighPairs = 0;
  for (let i = 0; i < buf.length; i += 1) {
    if (buf[i] >= 0x80) {
      highBytes += 1;
      if (i + 1 < buf.length && buf[i + 1] >= 0x80) {
        consecutiveHighPairs += 1;
        i += 1;
        highBytes += 1;
      }
    }
  }

  if (highBytes > 0 && (consecutiveHighPairs >= 4 || consecutiveHighPairs * 2 >= highBytes * 0.5)) {
    try {
      return new TextDecoder('gb18030', { fatal: true }).decode(buf);
    } catch {
      // Fall back to windows-1252 below
    }
  }

  return new TextDecoder('windows-1252').decode(buf);
}

function sanitizeSubtitleProxyHeaders(rawHeaders) {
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

function mergeSubtitleHeaders(extraHeaders = {}) {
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

async function fetchSingleSubtitlePayload(rawUrl, extraHeaders = {}) {
  const { response, finalUrl } = await fetchWithSafeRedirects(
    rawUrl,
    mergeSubtitleHeaders(extraHeaders),
    3,
    { timeoutMs: UPSTREAM_TIMEOUT_MS }
  );
  if (response.status === 404) {
    throw new HttpError(404, 'Subtitle file not found');
  }
  if (!response.ok) {
    throw new HttpError(502, `Subtitle upstream returned HTTP ${response.status}`, 'Bad Gateway');
  }

  const rawBuf = Buffer.from(await response.arrayBuffer());
  if (rawBuf.byteLength > MAX_SUBTITLE_BYTES) {
    throw new HttpError(413, 'Subtitle file exceeds size limit');
  }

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

export function compactSubtitleContext(rawContext = {}) {
  if (!rawContext || typeof rawContext !== 'object') return null;
  const compact = {};
  if (typeof rawContext.title === 'string' && rawContext.title.trim()) {
    compact.title = rawContext.title.trim().slice(0, 120);
  }
  if (typeof rawContext.originalTitle === 'string' && rawContext.originalTitle.trim()) {
    compact.originalTitle = rawContext.originalTitle.trim().slice(0, 120);
  }
  if (typeof rawContext.synopsis === 'string' && rawContext.synopsis.trim()) {
    compact.synopsis = rawContext.synopsis.replace(/\s+/g, ' ').trim().slice(0, 500);
  }
  if (Array.isArray(rawContext.genres) && rawContext.genres.length > 0) {
    const genres = rawContext.genres
      .map((g) => (typeof g === 'string' ? g.trim() : g?.name || g?.slug || ''))
      .filter(Boolean)
      .slice(0, 8);
    if (genres.length > 0) {
      compact.genres = genres;
    }
  }
  if (typeof rawContext.sourceLanguage === 'string' && rawContext.sourceLanguage.trim()) {
    compact.sourceLanguage = rawContext.sourceLanguage.trim().slice(0, 16);
  }
  if (typeof rawContext.countryName === 'string' && rawContext.countryName.trim()) {
    compact.countryName = rawContext.countryName.trim().slice(0, 60);
  }
  if (typeof rawContext.titleSlug === 'string' && rawContext.titleSlug.trim()) {
    compact.titleSlug = rawContext.titleSlug.trim().slice(0, 200);
  }
  return Object.keys(compact).length > 0 ? compact : null;
}

function buildSignedSubtitleUrl({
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
  { translateToVi = false, context = {}, shiftSeconds = 0 } = {}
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
  if (!userGlossaryApplied && typeof context?.titleSlug === 'string' && context.titleSlug.trim()) {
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
  const { lines: translatedTexts, partialFailure } = await translateTextsWithMeta(
    headCues.map((c) => c.text),
    effectiveContext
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
    const validated = await assertSafeExternalUrl(url);
    try {
      const response = await fetch(validated.toString(), {
        headers: {
          'user-agent': SUBTITLE_HEADERS['user-agent'],
          accept: 'application/json',
        },
        signal: AbortSignal.timeout(timeoutMs),
      });
      if (!response.ok) {
        discoveryCache.set(url, NEGATIVE_CACHE_SENTINEL, NEGATIVE_DISCOVERY_CACHE_TTL_MS);
        return null;
      }
      const payload = await response.json();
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

  const negKey = `os-empty:${lookupKeyId}:${sNum}:${epNum}`;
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

  if (candidates.length === 0) {
    candidates = await fetchWyzieFallbackCandidates({
      cleanId: cleanImdb || cleanTmdb,
      titleType,
      seasonNumber: sNum,
      episodeNumber: epNum,
    });
    if (candidates.length === 0) {
      discoveryCache.set(negKey, NEGATIVE_CACHE_SENTINEL, NEGATIVE_DISCOVERY_CACHE_TTL_MS);
      return [];
    }
    sourceTag = 'wyzie';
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
    const { response, finalUrl } = await fetchWithSafeRedirects(
      manifestUrl,
      mergeSubtitleHeaders(safeHeaders || headers),
      3,
      { timeoutMs: 3500 }
    );
    if (!response.ok) {
      return [];
    }
    const manifestText = await response.text();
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

export function clearSubtitleCaches() {
  discoveryCache.clear();
  vttCache.clear();
  customVttCache.clear();
  translateCache.clear();
  lineTranslateCache.clear();
  inFlightVtt.clear();
  inFlightTranslate.clear();
  inFlightDiscovery.clear();
  google429CooldownUntilMs = 0;
  google429Streak = 0;
  gtxCooldownUntilMs = 0;
  clients5CooldownUntilMs = 0;
  resetLineDiskState();
  resetLlmCircuitBreaker();
  clearSsrfDnsCache();
}

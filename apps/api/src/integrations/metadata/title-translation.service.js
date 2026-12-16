import crypto from 'node:crypto';
import path from 'node:path';
import { createJsonStore } from '../../common/json-store.js';
import { env } from '../../config/env.js';
import { isMacCmsSlug } from '../video-provider/maccms.live.js';
import { createTtlCache, normalizeSearchText, stripHtml } from '../video-provider/provider-utils.js';
import { cleanEpisodeTitle } from '../video-provider/source-normalizer.js';

const CJK_HAN_RE = /[\u4e00-\u9fff\u3400-\u4dbf]/;
const KANA_RE = /[\u3040-\u309f\u30a0-\u30ff]/;
const HANGUL_RE = /[\uac00-\ud7af\u1100-\u11ff\u3130-\u318f]/;
const THAI_RE = /[\u0e00-\u0e7f]/;
const CYRILLIC_RE = /[\u0400-\u04ff]/;
const ARABIC_RE = /[\u0600-\u06ff]/;
const DEVANAGARI_RE = /[\u0900-\u097f]/;
const FOREIGN_SCRIPT_RE =
  /[\u4e00-\u9fff\u3400-\u4dbf\u3040-\u30ff\uac00-\ud7af\u1100-\u11ff\u3130-\u318f\u0e00-\u0e7f\u0400-\u04ff\u0600-\u06ff\u0900-\u097f]/;
const FOREIGN_SCRIPT_GLOBAL_RE = new RegExp(FOREIGN_SCRIPT_RE.source, 'g');

export const VI_DIACRITIC_RE =
  /[àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ]/i;

const LATIN_LETTER_RE = /[a-zA-Z\u00c0-\u024f\u1e00-\u1eff]/;
const LATIN_LETTER_GLOBAL_RE = /[a-zA-Z\u00c0-\u024f\u1e00-\u1eff]/g;

const CHINESE_INDEXED_SLUG_RE =
  /^(?:bl|ac|ai:cn|ff|ik|sn|zd|sd|ry|nn|wj|bf|lz|dt|md|yz|hn|hg|ld|ws|kc|ok|yy|xl|gs|jy|sb|hh|hy|yh|xg|dz|ty|uk|di|bd|js|iq|cz|jj|q3|jl|dd|ql):/i;

const CHINESE_NOISE_TAIL_RE =
  /\s*(?:[\[【(（]?(?:4K|2K|1080P|720P|HDR|蓝光|超清|高清|抢先版|未删减版?|导演剪辑版|加长版|修复版|重制版|完整版|国语|粤语|英语|日语|韩语|中字|双语|普通话|原声|TC|TS|HD|BD|DVD)[\]】)）]?)\s*$/iu;

const MAX_PERSISTENT_ENTRIES = 15000;
const MAX_SYNOPSIS_PERSISTENT_ENTRIES = 3000;
const MAX_DETAIL_EPISODE_TRANSLATE = 24;
const MAX_BATCH_ITEMS = 25;
const MAX_BATCH_CHARS = 900;
const TRANSLATE_CONCURRENCY = 4;
const DEFAULT_TITLE_TIMEOUT_MS = 4500;
const DEFAULT_PROSE_TIMEOUT_MS = 3000;
const DEFAULT_QUERY_TIMEOUT_MS = 2500;
const NEGATIVE_CACHE_TTL_MS = 2 * 60 * 1000;
const QUERY_CACHE_TTL_MS = 6 * 60 * 60 * 1000;
const RATE_LIMIT_COOLDOWN_MS = 60 * 1000;
const DISK_FLUSH_DEBOUNCE_MS = 1500;

const TARGET_SCRIPT_CHECKERS = {
  'zh-CN': CJK_HAN_RE,
  ja: /[\u3040-\u30ff\u4e00-\u9fff\u3400-\u4dbf]/,
  ko: HANGUL_RE,
  th: THAI_RE,
  ru: CYRILLIC_RE,
  vi: LATIN_LETTER_RE,
};

function createPersistentTranslationCache({ filename, maxEntries }) {
  const store = createJsonStore(
    () => path.join(env.dataDir, filename),
    () => ({ version: 1, entries: {} })
  );
  const map = new Map();
  let loaded = false;
  let loadedDataDir = null;
  let loadPromise = null;
  let flushTimer = null;
  let inFlightFlush = null;
  let dirty = false;

  function pruneInMemory() {
    if (map.size <= maxEntries) {
      return;
    }
    const sorted = Array.from(map.entries()).sort(
      (a, b) => (b[1]?.updatedAt || 0) - (a[1]?.updatedAt || 0)
    );
    map.clear();
    for (const [key, val] of sorted.slice(0, maxEntries)) {
      map.set(key, val);
    }
  }

  function clear() {
    if (flushTimer) {
      clearTimeout(flushTimer);
      flushTimer = null;
    }
    map.clear();
    dirty = false;
    loaded = false;
    loadedDataDir = null;
    loadPromise = null;
  }

  async function ensureLoaded() {
    const targetDir = env.dataDir;
    if (loaded && loadedDataDir === targetDir) {
      return;
    }

    if (loadedDataDir !== null && loadedDataDir !== targetDir) {
      clear();
      negativeCache.clear();
      queryCache.clear();
    }

    if (!loadPromise) {
      const readDir = targetDir;
      loadPromise = (async () => {
        try {
          const data = await store.read();
          if (env.dataDir !== readDir) {
            return;
          }
          const entries =
            data && typeof data.entries === 'object' && data.entries !== null ? data.entries : {};
          for (const [key, entry] of Object.entries(entries)) {
            if (entry && typeof entry.vi === 'string' && entry.vi.trim()) {
              map.set(key, {
                vi: entry.vi,
                updatedAt: Number.isFinite(entry.updatedAt) ? entry.updatedAt : 0,
              });
            }
          }
          pruneInMemory();
          loaded = true;
          loadedDataDir = readDir;
        } finally {
          loadPromise = null;
        }
      })();
    }

    await loadPromise;
  }

  async function flush() {
    if (flushTimer) {
      clearTimeout(flushTimer);
      flushTimer = null;
    }
    if (inFlightFlush) {
      await inFlightFlush;
    }
    if (!dirty) {
      return;
    }

    const run = (async () => {
      while (dirty) {
        dirty = false;
        pruneInMemory();
        const snapshot = Array.from(map.entries());
        await store.mutate((state) => {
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
          if (keys.length > maxEntries) {
            const sorted = Object.entries(merged)
              .sort((a, b) => (b[1]?.updatedAt || 0) - (a[1]?.updatedAt || 0))
              .slice(0, maxEntries);
            state.entries = Object.fromEntries(sorted);
          } else {
            state.entries = merged;
          }
        });
      }
    })();

    inFlightFlush = run;
    try {
      await run;
    } finally {
      if (inFlightFlush === run) {
        inFlightFlush = null;
      }
    }
  }

  function scheduleFlush() {
    if (flushTimer) {
      return;
    }
    flushTimer = setTimeout(() => {
      flushTimer = null;
      void flush().catch(() => {});
    }, DISK_FLUSH_DEBOUNCE_MS);
    if (typeof flushTimer.unref === 'function') {
      flushTimer.unref();
    }
  }

  return {
    get(key) {
      return map.get(key);
    },
    set(key, vi) {
      map.set(key, { vi, updatedAt: Date.now() });
      dirty = true;
    },
    isDirty() {
      return dirty;
    },
    ensureLoaded,
    scheduleFlush,
    flush,
    clear,
  };
}

const titleCache = createPersistentTranslationCache({
  filename: 'title-translations.v1.json',
  maxEntries: MAX_PERSISTENT_ENTRIES,
});
const synopsisCache = createPersistentTranslationCache({
  filename: 'detail-synopsis-translations.v1.json',
  maxEntries: MAX_SYNOPSIS_PERSISTENT_ENTRIES,
});
const negativeCache = createTtlCache(5000);
const queryCache = createTtlCache(2000);

let rateLimitedUntil = 0;

export function isSquashedPinyin(text) {
  if (typeof text !== 'string') {
    return false;
  }
  const stripped = text.trim().replace(/(?:4k|hd|bd|dvd)$/i, '');
  return /^[a-z0-9]{8,}$/.test(stripped);
}

export function needsVietnameseTitleTranslation(title) {
  if (typeof title !== 'string' || !title.trim() || !FOREIGN_SCRIPT_RE.test(title)) {
    return false;
  }
  const latinCount = (title.match(LATIN_LETTER_GLOBAL_RE) || []).length;
  const foreignCount = (title.match(FOREIGN_SCRIPT_GLOBAL_RE) || []).length;
  if (VI_DIACRITIC_RE.test(title) && latinCount >= 6 && latinCount >= foreignCount) {
    return false;
  }
  return foreignCount >= 1;
}

export function detectTitleSourceLanguage(title, context = {}) {
  if (typeof title !== 'string' || !title.trim()) {
    return null;
  }
  const ctx = context && typeof context === 'object' ? context : {};

  if (KANA_RE.test(title)) return 'ja';
  if (HANGUL_RE.test(title)) return 'ko';
  if (THAI_RE.test(title)) return 'th';
  if (CYRILLIC_RE.test(title)) return 'ru';
  if (ARABIC_RE.test(title)) return 'ar';
  if (DEVANAGARI_RE.test(title)) return 'hi';

  if (CJK_HAN_RE.test(title)) {
    const slug = String(ctx.slug || '');
    const lang = String(ctx.lang || '');
    const isChineseSlug =
      isMacCmsSlug(slug) ||
      CHINESE_INDEXED_SLUG_RE.test(slug) ||
      /^(?:bl|ac|ai:cn|ai:ac)[:~]/i.test(slug);
    if (isChineseSlug || /trung|国语|粤语|中字|普通话/i.test(lang)) {
      return 'zh-CN';
    }
    if (ctx.countryCode === 'nhat-ban' || /nhật|japanese/i.test(lang)) {
      return 'ja';
    }
    return 'zh-CN';
  }

  return null;
}

function unwrapWholeBrackets(text) {
  const match = text.match(/^(?:《([^《》]+)》|「([^「」]+)」|『([^『』]+)』)$/);
  if (!match) {
    return text;
  }
  const inner = (match[1] ?? match[2] ?? match[3] ?? '').trim();
  return inner || text;
}

export function cleanRawTitleForTranslation(rawTitle, sourceLang) {
  if (typeof rawTitle !== 'string') {
    return '';
  }
  let cleaned = rawTitle.replace(/\s+/g, ' ').trim();
  if (!cleaned) {
    return '';
  }
  cleaned = unwrapWholeBrackets(cleaned);

  if (sourceLang === 'zh-CN') {
    while (true) {
      const next = cleaned.replace(CHINESE_NOISE_TAIL_RE, '').trim();
      if (!next || next === cleaned || next.length < 2) {
        break;
      }
      cleaned = next;
    }
    cleaned = unwrapWholeBrackets(cleaned);
  }

  return cleaned;
}

export function formatVietnameseTitle(translated, rawTitle) {
  if (typeof translated !== 'string') {
    return null;
  }

  let formatted = translated
    .replace(/\s+/g, ' ')
    .replace(/：/g, ': ')
    .replace(/，/g, ', ')
    .replace(/（/g, ' (')
    .replace(/）/g, ')')
    .replace(/[《》]/g, '')
    .replace(/\s+([:,)])/g, '$1')
    .replace(/\(\s+/g, '(')
    .replace(/\)(?=[\p{L}\p{N}])/gu, ') ')
    .replace(/\s+/g, ' ')
    .trim();

  if (!formatted) {
    return null;
  }

  formatted = formatted.replace(/(^|:\s|\s-\s|\s—\s|\()(\p{L})/gu, (_, prefix, ch) => {
    return prefix + ch.toLocaleUpperCase('vi');
  });

  const rawTrimmed = typeof rawTitle === 'string' ? rawTitle.trim() : '';
  if (rawTrimmed && formatted === rawTrimmed) {
    return null;
  }
  if (rawTrimmed && FOREIGN_SCRIPT_RE.test(rawTrimmed) && !LATIN_LETTER_RE.test(formatted)) {
    return null;
  }

  return formatted;
}

export function recoverAccentedVietnamesePhrase(rawQuery, candidateTitles = []) {
  const normTokens = normalizeSearchText(rawQuery).split(' ').filter(Boolean);
  if (normTokens.length === 0 || !Array.isArray(candidateTitles)) {
    return null;
  }

  for (const candidate of candidateTitles) {
    if (typeof candidate !== 'string' || !VI_DIACRITIC_RE.test(candidate)) {
      continue;
    }

    const flatTokens = [];
    for (const match of candidate.matchAll(/[\p{L}\p{M}\p{N}]+/gu)) {
      const start = match.index;
      const end = start + match[0].length;
      const parts = normalizeSearchText(match[0]).split(' ').filter(Boolean);
      for (const token of parts) {
        flatTokens.push({ token, start, end });
      }
    }

    if (flatTokens.length < normTokens.length) {
      continue;
    }

    for (let i = 0; i <= flatTokens.length - normTokens.length; i += 1) {
      let matched = true;
      for (let j = 0; j < normTokens.length; j += 1) {
        if (flatTokens[i + j].token !== normTokens[j]) {
          matched = false;
          break;
        }
      }
      if (!matched) {
        continue;
      }
      const slice = candidate.slice(flatTokens[i].start, flatTokens[i + normTokens.length - 1].end);
      if (VI_DIACRITIC_RE.test(slice)) {
        return slice;
      }
    }
  }

  return null;
}

export async function flushTitleTranslationCache() {
  await Promise.all([titleCache.flush(), synopsisCache.flush()]);
}

export function clearTitleTranslationCache() {
  titleCache.clear();
  synopsisCache.clear();
  negativeCache.clear();
  queryCache.clear();
  rateLimitedUntil = 0;
}

async function fetchTranslateRaw(text, sourceLang, targetLang, timeoutMs) {
  if (typeof text !== 'string' || !text.trim()) {
    return null;
  }
  if (Date.now() < rateLimitedUntil) {
    return null;
  }
  const baseUrl = String(env.titleTranslateBaseUrl || '').trim().replace(/\/+$/, '');
  if (!baseUrl) {
    return null;
  }

  try {
    const url = new URL(baseUrl);
    url.searchParams.set('client', 'gtx');
    url.searchParams.set('sl', sourceLang || 'auto');
    url.searchParams.set('tl', targetLang);
    url.searchParams.set('dt', 't');
    url.searchParams.set('q', text);

    const response = await fetch(url.toString(), {
      headers: {
        accept: 'application/json',
        'user-agent': 'Mozilla/5.0',
      },
      signal: AbortSignal.timeout(Math.max(100, Number(timeoutMs) || DEFAULT_TITLE_TIMEOUT_MS)),
    });

    if (response.status === 429 || response.status === 403) {
      rateLimitedUntil = Date.now() + RATE_LIMIT_COOLDOWN_MS;
      return null;
    }
    if (!response.ok) {
      return null;
    }

    const payload = await response.json();
    const segments = Array.isArray(payload?.[0]) ? payload[0] : null;
    if (!segments) {
      return null;
    }

    const translatedText = segments
      .map((seg) => (Array.isArray(seg) && typeof seg[0] === 'string' ? seg[0] : ''))
      .join('');
    if (!translatedText) {
      return null;
    }

    const detectedSourceLang =
      typeof payload?.[2] === 'string' && payload[2].trim()
        ? payload[2].trim()
        : typeof payload?.[8]?.[0]?.[0] === 'string' && payload[8][0][0].trim()
          ? payload[8][0][0].trim()
          : null;

    return { text: translatedText, detectedSourceLang };
  } catch {
    return null;
  }
}

async function translateGroupToVi(cleanedList, sourceLang, timeoutMs, depth = 0) {
  if (!Array.isArray(cleanedList) || cleanedList.length === 0) {
    return [];
  }
  if (cleanedList.length === 1) {
    const res = await fetchTranslateRaw(cleanedList[0], sourceLang, 'vi', timeoutMs);
    return [res?.text ?? null];
  }

  const joined = cleanedList.map((entry) => entry.replace(/[\r\n]+/g, ' ').trim()).join('\n');
  const res = await fetchTranslateRaw(joined, sourceLang, 'vi', timeoutMs);
  if (!res?.text) {
    return new Array(cleanedList.length).fill(null);
  }

  const lines = res.text.replace(/\r\n?/g, '\n').split('\n');
  if (lines.length === cleanedList.length) {
    return lines;
  }

  if (depth < 3 && cleanedList.length > 1) {
    const mid = Math.ceil(cleanedList.length / 2);
    const [left, right] = await Promise.all([
      translateGroupToVi(cleanedList.slice(0, mid), sourceLang, timeoutMs, depth + 1),
      translateGroupToVi(cleanedList.slice(mid), sourceLang, timeoutMs, depth + 1),
    ]);
    return [...left, ...right];
  }

  return new Array(cleanedList.length).fill(null);
}

async function runWithConcurrency(tasks, concurrency, worker) {
  if (tasks.length === 0) {
    return;
  }
  let nextIndex = 0;
  const workerCount = Math.min(concurrency, tasks.length);
  await Promise.all(
    Array.from({ length: workerCount }, async () => {
      while (nextIndex < tasks.length) {
        const current = tasks[nextIndex];
        nextIndex += 1;
        await worker(current);
      }
    })
  );
}

export function applyTranslatedTitleToItem(item, translatedVi) {
  if (!item || typeof item !== 'object' || typeof translatedVi !== 'string' || !translatedVi.trim()) {
    return item;
  }

  const next = {
    ...item,
    title: translatedVi,
    originalTitle: item.title,
  };

  if (Array.isArray(item.alternativeNames)) {
    const seen = new Set();
    const deduped = [];
    for (const name of item.alternativeNames) {
      const trimmed = typeof name === 'string' ? name.trim() : '';
      if (!trimmed || seen.has(trimmed)) {
        continue;
      }
      seen.add(trimmed);
      deduped.push(trimmed);
    }

    const prevOriginal = typeof item.originalTitle === 'string' ? item.originalTitle.trim() : '';
    if (
      prevOriginal &&
      prevOriginal !== item.title &&
      prevOriginal !== translatedVi &&
      !isSquashedPinyin(prevOriginal) &&
      !seen.has(prevOriginal)
    ) {
      seen.add(prevOriginal);
      deduped.push(prevOriginal);
    }

    next.alternativeNames = deduped;
  }

  return next;
}

export async function localizeCatalogTitles(
  items,
  { timeoutMs = DEFAULT_TITLE_TIMEOUT_MS, maxUncached = 180 } = {}
) {
  if (!Array.isArray(items) || items.length === 0) {
    return Array.isArray(items) ? items : [];
  }
  if (!String(env.titleTranslateBaseUrl || '').trim()) {
    return [...items];
  }

  await titleCache.ensureLoaded();

  const output = [...items];
  const pendingByKey = new Map();

  for (let idx = 0; idx < items.length; idx += 1) {
    const item = items[idx];
    if (!item || typeof item !== 'object' || !needsVietnameseTitleTranslation(item.title)) {
      continue;
    }

    const sourceLang = detectTitleSourceLanguage(item.title, item);
    if (!sourceLang) {
      continue;
    }

    const cleaned = cleanRawTitleForTranslation(item.title, sourceLang);
    if (!cleaned) {
      continue;
    }

    const cacheKey = `${sourceLang}:${cleaned}`;
    const cached = titleCache.get(cacheKey);
    if (cached) {
      const formatted = formatVietnameseTitle(cached.vi, item.title);
      if (formatted) {
        output[idx] = applyTranslatedTitleToItem(item, formatted);
      }
      continue;
    }

    if (negativeCache.get(cacheKey) === true) {
      continue;
    }

    let task = pendingByKey.get(cacheKey);
    if (!task) {
      if (pendingByKey.size >= maxUncached) {
        continue;
      }
      task = {
        cacheKey,
        sourceLang,
        cleaned,
        entries: [],
      };
      pendingByKey.set(cacheKey, task);
    }
    task.entries.push({ idx, rawTitle: item.title });
  }

  if (pendingByKey.size === 0 || Date.now() < rateLimitedUntil) {
    return output;
  }

  const byLang = new Map();
  for (const task of pendingByKey.values()) {
    let group = byLang.get(task.sourceLang);
    if (!group) {
      group = [];
      byLang.set(task.sourceLang, group);
    }
    group.push(task);
  }

  const batches = [];
  for (const [sourceLang, tasks] of byLang.entries()) {
    let currentBatch = [];
    let currentChars = 0;

    for (const task of tasks) {
      const addedChars = task.cleaned.length + (currentBatch.length > 0 ? 1 : 0);
      if (
        currentBatch.length > 0 &&
        (currentBatch.length >= MAX_BATCH_ITEMS || currentChars + addedChars > MAX_BATCH_CHARS)
      ) {
        batches.push({ sourceLang, tasks: currentBatch });
        currentBatch = [];
        currentChars = 0;
      }
      currentBatch.push(task);
      currentChars += task.cleaned.length + (currentBatch.length > 1 ? 1 : 0);
    }

    if (currentBatch.length > 0) {
      batches.push({ sourceLang, tasks: currentBatch });
    }
  }

  await runWithConcurrency(batches, TRANSLATE_CONCURRENCY, async (batch) => {
    const cleanedList = batch.tasks.map((task) => task.cleaned);
    const translatedLines = await translateGroupToVi(cleanedList, batch.sourceLang, timeoutMs);

    for (let i = 0; i < batch.tasks.length; i += 1) {
      const task = batch.tasks[i];
      const rawTranslated = translatedLines[i];
      const canonicalVi = rawTranslated ? formatVietnameseTitle(rawTranslated, task.cleaned) : null;

      if (!canonicalVi) {
        if (Date.now() >= rateLimitedUntil) {
          negativeCache.set(task.cacheKey, true, NEGATIVE_CACHE_TTL_MS);
        }
        continue;
      }

      titleCache.set(task.cacheKey, canonicalVi);

      for (const entry of task.entries) {
        const formatted = formatVietnameseTitle(rawTranslated, entry.rawTitle) ?? canonicalVi;
        if (formatted && formatted !== String(entry.rawTitle || '').trim()) {
          output[entry.idx] = applyTranslatedTitleToItem(output[entry.idx], formatted);
        }
      }
    }
  });

  if (titleCache.isDirty()) {
    titleCache.scheduleFlush();
  }

  return output;
}

function cleanProseForTranslation(rawText) {
  if (typeof rawText !== 'string' || !rawText.trim()) {
    return '';
  }
  const stripped = stripHtml(rawText) || '';
  if (!stripped) {
    return '';
  }
  const withoutUrls = stripped
    .replace(/https?:\/\/\S+/gi, '')
    .replace(/\bwww\.[a-z0-9-]+(?:\.[a-z0-9-]+)+\S*/gi, '');
  const lines = withoutUrls
    .replace(/\r\n?/g, '\n')
    .split('\n')
    .map((line) => line.replace(/[ \t]+/g, ' ').trim())
    .filter(Boolean);
  return lines.join('\n\n').trim();
}

function splitLongParagraph(paragraph, maxChars) {
  if (paragraph.length <= maxChars) {
    return [paragraph];
  }
  const sentences = paragraph.split(/(?<=[.!?。！？])\s+/u).filter(Boolean);
  const chunks = [];
  let current = '';

  const pushSentence = (seg) => {
    if (seg.length <= maxChars) {
      if (!current) {
        current = seg;
      } else if (current.length + 1 + seg.length <= maxChars) {
        current = `${current} ${seg}`;
      } else {
        chunks.push(current);
        current = seg;
      }
      return;
    }
    if (current) {
      chunks.push(current);
      current = '';
    }
    for (let i = 0; i < seg.length; i += maxChars) {
      chunks.push(seg.slice(i, i + maxChars));
    }
  };

  for (const sentence of sentences) {
    pushSentence(sentence);
  }
  if (current) {
    chunks.push(current);
  }
  return chunks;
}

function chunkProseParagraphs(text, maxChars = MAX_BATCH_CHARS) {
  const paragraphs = text.split(/\n+/).map((p) => p.trim()).filter(Boolean);
  const units = paragraphs.flatMap((p) => splitLongParagraph(p, maxChars));
  const batches = [];
  let current = [];
  let currentLen = 0;

  for (const unit of units) {
    const added = unit.length + (current.length > 0 ? 1 : 0);
    if (current.length > 0 && currentLen + added > maxChars) {
      batches.push(current.join('\n'));
      current = [];
      currentLen = 0;
    }
    current.push(unit);
    currentLen += unit.length + (current.length > 1 ? 1 : 0);
  }

  if (current.length > 0) {
    batches.push(current.join('\n'));
  }
  return batches;
}

function formatNaturalVietnameseProse(translated) {
  if (typeof translated !== 'string') {
    return null;
  }
  const lines = translated
    .replace(/\r\n?/g, '\n')
    .split('\n')
    .map((line) =>
      line
        .replace(/：/g, ': ')
        .replace(/，/g, ', ')
        .replace(/。/g, '. ')
        .replace(/[ \t]+/g, ' ')
        .replace(/\s+([,.:;!?])/g, '$1')
        .trim()
    )
    .filter(Boolean);
  return lines.length > 0 ? lines.join('\n\n') : null;
}

function isAlreadyVietnameseText(text) {
  if (!text) return false;
  const latinCount = (text.match(LATIN_LETTER_GLOBAL_RE) || []).length;
  const foreignCount = (text.match(FOREIGN_SCRIPT_GLOBAL_RE) || []).length;
  return VI_DIACRITIC_RE.test(text) && latinCount >= foreignCount;
}

function shouldTranslateSynopsisProse(cleaned) {
  if (!cleaned) return false;
  if (isAlreadyVietnameseText(cleaned)) return false;
  if (FOREIGN_SCRIPT_RE.test(cleaned)) return true;
  return cleaned.length > 20 && /[a-zA-Z]/.test(cleaned);
}

export async function translateProseToVi(
  text,
  sourceLang = 'auto',
  { timeoutMs = DEFAULT_PROSE_TIMEOUT_MS } = {}
) {
  const cleaned = cleanProseForTranslation(text);
  if (!cleaned) {
    return null;
  }
  if (isAlreadyVietnameseText(cleaned)) {
    return cleaned;
  }
  if (sourceLang === 'vi' && !FOREIGN_SCRIPT_RE.test(cleaned)) {
    return cleaned;
  }
  if (!String(env.titleTranslateBaseUrl || '').trim()) {
    return cleaned;
  }

  const effectiveLang =
    sourceLang && sourceLang !== 'auto'
      ? sourceLang
      : detectTitleSourceLanguage(cleaned) || 'auto';
  const cacheKey = crypto.createHash('sha1').update(`${effectiveLang}:${cleaned}`).digest('hex');

  await synopsisCache.ensureLoaded();
  const cached = synopsisCache.get(cacheKey);
  if (cached?.vi) {
    return cached.vi;
  }
  if (negativeCache.get(`syn:${cacheKey}`) === true || Date.now() < rateLimitedUntil) {
    return cleaned;
  }

  const batches = chunkProseParagraphs(cleaned, MAX_BATCH_CHARS);
  const translatedParts = [];

  for (const batch of batches) {
    if (Date.now() < rateLimitedUntil) {
      return cleaned;
    }
    const res = await fetchTranslateRaw(batch, effectiveLang, 'vi', timeoutMs);
    if (!res?.text) {
      if (Date.now() >= rateLimitedUntil) {
        negativeCache.set(`syn:${cacheKey}`, true, NEGATIVE_CACHE_TTL_MS);
      }
      return cleaned;
    }
    translatedParts.push(res.text);
  }

  const formatted = formatNaturalVietnameseProse(translatedParts.join('\n\n'));
  if (
    !formatted ||
    (FOREIGN_SCRIPT_RE.test(cleaned) && !LATIN_LETTER_RE.test(formatted))
  ) {
    if (Date.now() >= rateLimitedUntil) {
      negativeCache.set(`syn:${cacheKey}`, true, NEGATIVE_CACHE_TTL_MS);
    }
    return cleaned;
  }

  synopsisCache.set(cacheKey, formatted);
  synopsisCache.scheduleFlush();
  return formatted;
}

const SKIP_EPISODE_SUBTITLE_RE =
  /^(?:full|trailer|teaser|ova|special|bonus|ending|opening|preview|tập\s*\d+|part\s*\d+|season\s*\d+|\d+)$/i;

function splitEpisodeTitleParts(epTitle) {
  const clean = typeof epTitle === 'string' ? epTitle.replace(/\s+/g, ' ').trim() : '';
  if (!clean) {
    return { prefix: '', inner: '' };
  }
  const match = clean.match(/^(Tập\s+\d+\s*[:\-–—·]\s*)(.+)$/i);
  if (match) {
    return {
      prefix: `Tập ${Number.parseInt(match[1].match(/\d+/)[0], 10)}: `,
      inner: match[2].trim(),
    };
  }
  return { prefix: '', inner: clean };
}

function needsEpisodeSubtitleTranslation(inner) {
  if (!inner || SKIP_EPISODE_SUBTITLE_RE.test(inner)) {
    return false;
  }
  if (isAlreadyVietnameseText(inner)) {
    return false;
  }
  if (FOREIGN_SCRIPT_RE.test(inner)) {
    return true;
  }
  return inner.length > 3 && /[a-zA-Z]/.test(inner);
}

function formatEpisodeSubtitleVi(translated, rawInner) {
  if (typeof translated !== 'string') {
    return null;
  }
  const cleaned = translated.replace(/\s+/g, ' ').trim();
  if (!cleaned || cleaned === rawInner) {
    return null;
  }
  if (FOREIGN_SCRIPT_RE.test(rawInner) && !LATIN_LETTER_RE.test(cleaned)) {
    return null;
  }
  return cleaned.charAt(0).toLocaleUpperCase('vi') + cleaned.slice(1);
}

async function translateDetailEpisodes(detail, originalDetailTitle, timeoutMs) {
  const episodes = Array.isArray(detail.episodes) ? detail.episodes : [];
  if (episodes.length === 0) {
    return detail;
  }

  const isSingleMovie = detail.type === 'movie' && episodes.length <= 1;
  const cleanedEpisodes = episodes.map((ep) => ({
    ...ep,
    title: cleanEpisodeTitle(ep.title, ep.episodeNumber, {
      title: detail.title,
      originalTitle: detail.originalTitle,
      isSingleMovie,
    }),
  }));

  if (!String(env.titleTranslateBaseUrl || '').trim()) {
    return syncEpisodeTitlesToSeasons(detail, cleanedEpisodes);
  }

  await titleCache.ensureLoaded();

  const pendingByKey = new Map();
  const translatedByIndex = new Map();

  for (let i = 0; i < cleanedEpisodes.length; i += 1) {
    const ep = cleanedEpisodes[i];
    const { prefix, inner } = splitEpisodeTitleParts(ep.title);
    if (!needsEpisodeSubtitleTranslation(inner)) {
      continue;
    }

    if (
      isSingleMovie &&
      originalDetailTitle &&
      inner === originalDetailTitle &&
      detail.title &&
      detail.title !== originalDetailTitle
    ) {
      translatedByIndex.set(i, `${prefix}${detail.title}`);
      continue;
    }

    const sourceLang = FOREIGN_SCRIPT_RE.test(inner)
      ? detectTitleSourceLanguage(inner, detail) || 'zh-CN'
      : 'auto';
    const cleanedInner = cleanRawTitleForTranslation(inner, sourceLang);
    if (!cleanedInner) {
      continue;
    }

    const cacheKey = `${sourceLang}:${cleanedInner}`;
    const cached = titleCache.get(cacheKey);
    if (cached?.vi) {
      const formatted = formatEpisodeSubtitleVi(cached.vi, inner);
      if (formatted) {
        translatedByIndex.set(i, `${prefix}${formatted}`);
      }
      continue;
    }

    if (negativeCache.get(cacheKey) === true) {
      continue;
    }

    let task = pendingByKey.get(cacheKey);
    if (!task) {
      if (pendingByKey.size >= MAX_DETAIL_EPISODE_TRANSLATE) {
        continue;
      }
      task = {
        cacheKey,
        sourceLang,
        cleaned: cleanedInner,
        entries: [],
      };
      pendingByKey.set(cacheKey, task);
    }
    task.entries.push({ idx: i, prefix, rawInner: inner });
  }

  if (pendingByKey.size > 0 && Date.now() >= rateLimitedUntil) {
    const byLang = new Map();
    for (const task of pendingByKey.values()) {
      let group = byLang.get(task.sourceLang);
      if (!group) {
        group = [];
        byLang.set(task.sourceLang, group);
      }
      group.push(task);
    }

    const batches = [];
    for (const [sourceLang, tasks] of byLang.entries()) {
      let currentBatch = [];
      let currentChars = 0;
      for (const task of tasks) {
        const addedChars = task.cleaned.length + (currentBatch.length > 0 ? 1 : 0);
        if (
          currentBatch.length > 0 &&
          (currentBatch.length >= MAX_BATCH_ITEMS || currentChars + addedChars > MAX_BATCH_CHARS)
        ) {
          batches.push({ sourceLang, tasks: currentBatch });
          currentBatch = [];
          currentChars = 0;
        }
        currentBatch.push(task);
        currentChars += task.cleaned.length + (currentBatch.length > 1 ? 1 : 0);
      }
      if (currentBatch.length > 0) {
        batches.push({ sourceLang, tasks: currentBatch });
      }
    }

    await runWithConcurrency(batches, TRANSLATE_CONCURRENCY, async (batch) => {
      const cleanedList = batch.tasks.map((task) => task.cleaned);
      const translatedLines = await translateGroupToVi(cleanedList, batch.sourceLang, timeoutMs);

      for (let i = 0; i < batch.tasks.length; i += 1) {
        const task = batch.tasks[i];
        const rawTranslated = translatedLines[i];
        const canonicalVi = rawTranslated ? formatEpisodeSubtitleVi(rawTranslated, task.cleaned) : null;

        if (!canonicalVi) {
          if (Date.now() >= rateLimitedUntil) {
            negativeCache.set(task.cacheKey, true, NEGATIVE_CACHE_TTL_MS);
          }
          continue;
        }

        titleCache.set(task.cacheKey, canonicalVi);
        for (const entry of task.entries) {
          const formatted = formatEpisodeSubtitleVi(rawTranslated, entry.rawInner) ?? canonicalVi;
          if (formatted) {
            translatedByIndex.set(entry.idx, `${entry.prefix}${formatted}`);
          }
        }
      }
    });

    if (titleCache.isDirty()) {
      titleCache.scheduleFlush();
    }
  }

  const finalEpisodes = cleanedEpisodes.map((ep, idx) => {
    const translatedTitle = translatedByIndex.get(idx);
    if (!translatedTitle) {
      return ep;
    }
    return {
      ...ep,
      title: cleanEpisodeTitle(translatedTitle, ep.episodeNumber, {
        title: detail.title,
        originalTitle: detail.originalTitle,
        isSingleMovie,
      }),
    };
  });

  return syncEpisodeTitlesToSeasons(detail, finalEpisodes);
}

function syncEpisodeTitlesToSeasons(detail, updatedEpisodes) {
  const byId = new Map(updatedEpisodes.map((ep) => [ep.id, ep]));
  const updatedSeasons = Array.isArray(detail.seasons)
    ? detail.seasons.map((season) => {
        if (!season || typeof season !== 'object') {
          return season;
        }
        const seasonEps = Array.isArray(season.episodes)
          ? season.episodes.map((ep) => {
              const match = ep?.id ? byId.get(ep.id) : null;
              return match ? { ...ep, title: match.title } : ep;
            })
          : [];
        return { ...season, episodes: seasonEps };
      })
    : detail.seasons;

  return {
    ...detail,
    episodes: updatedEpisodes,
    ...(Array.isArray(detail.seasons) ? { seasons: updatedSeasons } : {}),
  };
}

export async function localizeTitleDetail(detail, options = {}) {
  if (!detail || typeof detail !== 'object') {
    return detail;
  }
  const originalDetailTitle = typeof detail.title === 'string' ? detail.title.trim() : '';
  const related = Array.isArray(detail.relatedTitles) ? detail.relatedTitles : [];
  const localized = await localizeCatalogTitles([detail, ...related], options);
  let localizedDetail = localized[0];
  if (Array.isArray(detail.relatedTitles)) {
    localizedDetail = {
      ...localizedDetail,
      relatedTitles: localized.slice(1),
    };
  }

  const detailTimeoutMs = Math.min(Number(options.timeoutMs) || DEFAULT_PROSE_TIMEOUT_MS, DEFAULT_PROSE_TIMEOUT_MS);

  if (typeof localizedDetail.synopsis === 'string' && localizedDetail.synopsis.trim()) {
    const cleanedSyn = cleanProseForTranslation(localizedDetail.synopsis);
    if (shouldTranslateSynopsisProse(cleanedSyn)) {
      const synLang = FOREIGN_SCRIPT_RE.test(cleanedSyn)
        ? detectTitleSourceLanguage(cleanedSyn, localizedDetail) || 'auto'
        : 'auto';
      const translatedSyn = await translateProseToVi(cleanedSyn, synLang, {
        timeoutMs: detailTimeoutMs,
      });
      if (translatedSyn) {
        localizedDetail = {
          ...localizedDetail,
          synopsis: translatedSyn,
        };
      }
    }
  }

  localizedDetail = await translateDetailEpisodes(
    localizedDetail,
    originalDetailTitle,
    detailTimeoutMs
  );

  return localizedDetail;
}

export async function translateSearchQuery(
  rawKeyword,
  targetLangs = [],
  { recoveredAccented = null, timeoutMs = DEFAULT_QUERY_TIMEOUT_MS } = {}
) {
  const original = typeof rawKeyword === 'string' ? rawKeyword.trim() : '';
  if (!original) {
    return {
      original: '',
      detectedScriptLang: null,
      byLang: {},
      variants: [],
    };
  }

  const detectedScriptLang = detectTitleSourceLanguage(original);
  const recovered =
    typeof recoveredAccented === 'string' && VI_DIACRITIC_RE.test(recoveredAccented)
      ? recoveredAccented.trim()
      : null;

  let effectiveQuery = original;
  let sourceLang = 'auto';

  if (detectedScriptLang) {
    sourceLang = detectedScriptLang;
  } else if (VI_DIACRITIC_RE.test(original)) {
    sourceLang = 'vi';
  } else if (recovered) {
    effectiveQuery = recovered;
    sourceLang = 'vi';
  }

  const uniqueTargets = [];
  const seenTargets = new Set();
  for (const lang of Array.isArray(targetLangs) ? targetLangs : []) {
    const trimmed = typeof lang === 'string' ? lang.trim() : '';
    if (!trimmed || seenTargets.has(trimmed)) {
      continue;
    }
    seenTargets.add(trimmed);
    uniqueTargets.push(trimmed);
  }

  const byLang = {};
  if (/\p{L}/u.test(effectiveQuery) && uniqueTargets.length > 0) {
    await Promise.all(
      uniqueTargets.map(async (tl) => {
        if (tl === sourceLang) {
          return;
        }

        const cacheKey = `${sourceLang}->${tl}:${effectiveQuery}`;
        const cached = queryCache.get(cacheKey);
        if (typeof cached === 'string' && cached) {
          byLang[tl] = cached;
          return;
        }
        if (negativeCache.get(`q:${cacheKey}`) === true) {
          return;
        }

        const res = await fetchTranslateRaw(effectiveQuery, sourceLang, tl, timeoutMs);
        if (!res?.text) {
          if (Date.now() >= rateLimitedUntil) {
            negativeCache.set(`q:${cacheKey}`, true, NEGATIVE_CACHE_TTL_MS);
          }
          return;
        }

        const checker = TARGET_SCRIPT_CHECKERS[tl];
        if (sourceLang === 'auto') {
          if (res.detectedSourceLang !== 'en' || (checker && !checker.test(res.text))) {
            negativeCache.set(`q:${cacheKey}`, true, NEGATIVE_CACHE_TTL_MS);
            return;
          }
        } else if (checker && !checker.test(res.text)) {
          negativeCache.set(`q:${cacheKey}`, true, NEGATIVE_CACHE_TTL_MS);
          return;
        }

        const formatted =
          tl === 'vi'
            ? formatVietnameseTitle(res.text, effectiveQuery)
            : res.text.replace(/\s+/g, ' ').trim();

        if (!formatted || formatted.toLowerCase() === effectiveQuery.toLowerCase()) {
          negativeCache.set(`q:${cacheKey}`, true, NEGATIVE_CACHE_TTL_MS);
          return;
        }

        queryCache.set(cacheKey, formatted, QUERY_CACHE_TTL_MS);
        byLang[tl] = formatted;
      })
    );
  }

  const variants = [];
  const seenVariants = new Set();
  const pushVariant = (value) => {
    const trimmed = typeof value === 'string' ? value.trim() : '';
    if (!trimmed || seenVariants.has(trimmed)) {
      return;
    }
    seenVariants.add(trimmed);
    variants.push(trimmed);
  };

  pushVariant(original);
  if (recovered) {
    pushVariant(recovered);
  }
  for (const tl of uniqueTargets) {
    if (byLang[tl]) {
      pushVariant(byLang[tl]);
    }
  }

  return {
    original,
    detectedScriptLang,
    byLang,
    variants,
  };
}

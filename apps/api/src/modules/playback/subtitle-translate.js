import crypto from 'node:crypto';
import path from 'node:path';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { env } from '../../config/env.js';
import { createTtlCache } from '../../integrations/video-provider/provider-utils.js';
import {
  applyUserGlossaryToStoryBible,
  extractSeedTermsFromMetadata,
  loadUserStoryBibleGlossary,
  mergeAutoExtractedStoryBibleEntries,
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

export const MAX_TRANSLATE_CUES = 6000;
const TRANSLATE_CACHE_TTL_MS = 60 * 60 * 1000;
const LINE_TRANSLATE_CACHE_TTL_MS = 24 * 60 * 60 * 1000;
const MAX_LINE_CACHE_ENTRIES = 15000;
const DISK_FLUSH_DEBOUNCE_MS = 1500;
const UPSTREAM_TIMEOUT_MS = 7000;
const TRANSLATE_BATCH_CHARS = 3600;
const TRANSLATE_CONCURRENCY = 2;
const DEFAULT_TRANSLATE_BASE_URL = 'https://translate.googleapis.com/translate_a/single';
const CLIENTS5_TRANSLATE_BASE_URL = 'https://clients5.google.com/translate_a/t';
const FALLBACK_TRANSLATE_BASE_URL = 'https://translate.google.com/translate_a/single';

const TRANSLATE_USER_AGENT =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

const translateCache = createTtlCache(2000);
const lineTranslateCache = createTtlCache(MAX_LINE_CACHE_ENTRIES);
const inFlightTranslate = new Map();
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

export function resetLineDiskState() {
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

export async function flushLineDiskCache() {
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

async function sleepMs(ms) {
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
    const triedIndices = new Set();
    for (let attempt = 0; attempt < 3; attempt += 1) {
      const nowBeforeAttempt = Date.now();
      let chosenIdx = -1;
      if (defaultMode) {
        for (let i = 0; i < candidates.length; i += 1) {
          if (!triedIndices.has(i) && !isTranslateCandidateCooled(candidates[i], nowBeforeAttempt)) {
            chosenIdx = i;
            break;
          }
        }
        if (chosenIdx === -1) {
          for (let i = 0; i < candidates.length; i += 1) {
            if (!isTranslateCandidateCooled(candidates[i], nowBeforeAttempt)) {
              chosenIdx = i;
              break;
            }
          }
        }
      }
      const allDefaultCooled = defaultMode && chosenIdx === -1;
      if (!defaultMode || allDefaultCooled) {
        const remainingCooldown = google429CooldownUntilMs - Date.now();
        if (remainingCooldown > 0) {
          await sleepMs(remainingCooldown);
        }
      }
      if (chosenIdx === -1) {
        chosenIdx = attempt % candidates.length;
      }
      triedIndices.add(chosenIdx);

      const candidate = candidates[chosenIdx];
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
            'user-agent': TRANSLATE_USER_AGENT,
          },
          body,
          signal: AbortSignal.timeout(UPSTREAM_TIMEOUT_MS),
        });

        if (response.status === 429 || response.status >= 500) {
          response.body?.cancel?.().catch(() => {});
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
            const hasUncooledAlternate =
              attempt < 2 &&
              candidates.some(
                (cand, idx) => !triedIndices.has(idx) && !isTranslateCandidateCooled(cand, now)
              );
            if (hasUncooledAlternate) {
              continue;
            }
          }

          if (response.status === 429 && !isExplicitZeroRetry) {
            const cooldownMs = Math.min(5000, 600 * 2 ** Math.min(google429Streak, 3));
            google429CooldownUntilMs = Math.max(google429CooldownUntilMs, now + cooldownMs);
            google429Streak += 1;
          }
          if (attempt < 2) {
            const waitMs = parseRetryAfterMs(retryAfterRaw, attempt);
            await sleepMs(waitMs);
            continue;
          }
          throw lastError;
        }

        if (!response.ok) {
          response.body?.cancel?.().catch(() => {});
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
          await sleepMs(waitMs);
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

function collectHighConfidenceExtractedGlossary(glossaryMap, sourceLines) {
  if (!glossaryMap || typeof glossaryMap !== 'object' || Array.isArray(glossaryMap)) {
    return [];
  }
  const combinedSource = Array.isArray(sourceLines) ? sourceLines.join('\n').toLowerCase() : '';
  const entries = [];
  for (const [rawSrc, rawTgt] of Object.entries(glossaryMap)) {
    const source = String(rawSrc || '').replace(/[\r\n]+/g, ' ').trim();
    const target = String(rawTgt || '').replace(/[\r\n]+/g, ' ').trim();
    if (!source || !target) continue;
    if (source.length < 2 || source.length > 40 || target.length < 2 || target.length > 40) continue;
    if (source.toLowerCase() === target.toLowerCase()) continue;
    if (combinedSource && !combinedSource.includes(source.toLowerCase())) continue;
    entries.push({ source, target, note: '' });
  }
  return entries;
}

export async function translateTextsWithMeta(texts, context = {}) {
  if (!Array.isArray(texts) || texts.length === 0) {
    return { lines: [], partialFailure: false, engine: 'none' };
  }

  await ensureLineDiskLoaded();

  let effectiveContext = context && typeof context === 'object' ? context : {};
  const cleanTitleSlug =
    typeof effectiveContext.titleSlug === 'string' && effectiveContext.titleSlug.trim()
      ? effectiveContext.titleSlug.trim()
      : '';
  const metadataSeedCandidates = cleanTitleSlug
    ? extractSeedTermsFromMetadata(effectiveContext)
    : [];

  if (cleanTitleSlug && !effectiveContext._userGlossaryApplied) {
    const userGlossary = await loadUserStoryBibleGlossary(cleanTitleSlug);
    const targetBible =
      effectiveContext.storyBible && typeof effectiveContext.storyBible === 'object'
        ? effectiveContext.storyBible
        : createEpisodeStoryBible();
    if (userGlossary.entries.length > 0) {
      applyUserGlossaryToStoryBible(targetBible, userGlossary);
    }
    if (metadataSeedCandidates.length > 0) {
      const existingLower = new Set(
        Object.keys(targetBible.glossary || {}).map((k) => k.toLowerCase())
      );
      for (const seed of metadataSeedCandidates) {
        if (!existingLower.has(seed.source.toLowerCase())) {
          targetBible.glossary[seed.source] = seed.target;
          if (seed.note) {
            targetBible.glossaryNotes[seed.source] = seed.note;
          }
          existingLower.add(seed.source.toLowerCase());
        }
      }
    }
    if (userGlossary.entries.length > 0 || metadataSeedCandidates.length > 0) {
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
      speaker: Array.isArray(effectiveContext.speakers) ? effectiveContext.speakers[idx] || null : null,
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
  const extractedGlossaryCandidates = [];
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

  const processSingleBatch = async (batchIdx) => {
    const batch = batches[batchIdx];
    const rawBatchTexts = batch.map((entry) => entry.rawText);
    const batchSpeakers = batch.some((entry) => entry.speaker)
      ? batch.map((entry) => entry.speaker || null)
      : null;
    const previousLines = resolvePreviousTranslatedLines(batchIdx);
    try {
      const llmResult = await translateBatchWithLlmResult(rawBatchTexts, {
        ...effectiveContext,
        register,
        previousLines,
        ...(batchSpeakers ? { speakers: batchSpeakers } : {}),
      });
      let finalBatchLines;
      let batchUsedLlm = false;
      const missingSet = new Set();

      if (llmResult) {
        finalBatchLines = [...llmResult.lines];
        batchUsedLlm = true;
        usedLlmCount += 1;

        if (llmResult.glossary && Object.keys(llmResult.glossary).length > 0) {
          extractedGlossaryCandidates.push(
            ...collectHighConfidenceExtractedGlossary(llmResult.glossary, cleanList)
          );
        }

        if (Array.isArray(llmResult.missingIndices) && llmResult.missingIndices.length > 0) {
          for (const mIdx of llmResult.missingIndices) {
            missingSet.add(mIdx);
          }
          try {
            const missingPrep = llmResult.missingIndices.map((mIdx) => batch[mIdx].prepText);
            const missingRaw = llmResult.missingIndices.map((mIdx) => batch[mIdx].rawText);
            const fallbackTranslated = await translateLineGroup(missingPrep, sourceLang);
            let localizedMissing = localizeVietnameseFilmLines(fallbackTranslated, missingRaw, {
              register,
            });
            if (effectiveContext.storyBible && typeof effectiveContext.storyBible === 'object') {
              localizedMissing = applyConsistentTermsFromBible(
                localizedMissing,
                missingRaw,
                effectiveContext.storyBible
              );
            }
            usedMtCount += 1;
            for (let pos = 0; pos < llmResult.missingIndices.length; pos += 1) {
              const targetSlot = llmResult.missingIndices[pos];
              finalBatchLines[targetSlot] = localizedMissing[pos] || batch[targetSlot].rawText;
            }
          } catch {
            for (const mIdx of llmResult.missingIndices) {
              finalBatchLines[mIdx] = batch[mIdx].rawText;
            }
          }
        }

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
          const usedLlmForLine = batchUsedLlm && !missingSet.has(i);
          setLineCacheEntry(usedLlmForLine ? entry.llmKey : entry.mtKey, translated);
        }
      }
      succeededBatches += 1;
    } catch (err) {
      batchStoryUpdates[batchIdx] = { failed: true };
      flushStoryBibleCommits();
      failedBatches += 1;
      lastBatchError = err;
    }
  };

  if (batches.length > 0) {
    await processSingleBatch(0);
    cursor = 1;
  }

  if (batches.length > 1) {
    await Promise.all(
      Array.from({ length: Math.min(TRANSLATE_CONCURRENCY, batches.length - 1) }, async () => {
        while (cursor < batches.length) {
          const batchIdx = cursor;
          cursor += 1;
          await processSingleBatch(batchIdx);
        }
      })
    );
  }
  flushStoryBibleCommits();

  if (cleanTitleSlug && (extractedGlossaryCandidates.length > 0 || metadataSeedCandidates.length > 0)) {
    const persistCandidates = [...metadataSeedCandidates, ...extractedGlossaryCandidates];
    await mergeAutoExtractedStoryBibleEntries({
      titleSlug: cleanTitleSlug,
      candidates: persistCandidates,
    }).catch(() => {});
  }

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
  if (Array.isArray(rawContext.actors) && rawContext.actors.length > 0) {
    const actors = rawContext.actors
      .map((name) => (typeof name === 'string' ? name.trim() : ''))
      .filter(Boolean)
      .slice(0, 10);
    if (actors.length > 0) {
      compact.actors = actors;
    }
  }
  if (Array.isArray(rawContext.directors) && rawContext.directors.length > 0) {
    const directors = rawContext.directors
      .map((name) => (typeof name === 'string' ? name.trim() : ''))
      .filter(Boolean)
      .slice(0, 4);
    if (directors.length > 0) {
      compact.directors = directors;
    }
  }
  return Object.keys(compact).length > 0 ? compact : null;
}

export function clearTranslateCaches() {
  translateCache.clear();
  lineTranslateCache.clear();
  inFlightTranslate.clear();
  google429CooldownUntilMs = 0;
  google429Streak = 0;
  gtxCooldownUntilMs = 0;
  clients5CooldownUntilMs = 0;
  resetLineDiskState();
  resetLlmCircuitBreaker();
}

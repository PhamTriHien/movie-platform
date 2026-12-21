import crypto from 'node:crypto';
import { HttpError } from '../../common/errors.js';
import {
  extractFirstHlsSegmentUrls,
  extractHlsPrimaryVariantUrl,
  fetchWithSafeRedirects,
  findDisguisedMpegTsOffset,
  sanitizeUpstreamHeaders,
} from '../../integrations/video-provider/external-hls.provider.js';

export const MAX_PLAYLIST_ENTRIES = 96;
export const PLAYLIST_TTL_MS = 120_000;
export const MAX_SEGMENT_ENTRIES = 32;
export const MAX_SEGMENT_CACHE_BYTES = 24 * 1024 * 1024;
export const MAX_SINGLE_SEGMENT_BYTES = 2.5 * 1024 * 1024;
export const SEGMENT_TTL_MS = 90_000;
export const MAX_PREWARM_CONCURRENCY = 4;

const RANGE_HEADER_RE = /^bytes=(?:\d+-\d*|-\d+)$/;

const playlistCache = new Map();
const segmentCache = new Map();
const inFlightPlaylists = new Map();
const inFlightSegments = new Map();

let totalSegmentBytes = 0;
let activePrewarms = 0;

function canonicalizeUrl(rawUrl) {
  const clean = typeof rawUrl === 'string' ? rawUrl.trim() : String(rawUrl || '').trim();
  if (!clean) {
    return '';
  }
  try {
    return new URL(clean).toString();
  } catch {
    return clean;
  }
}

function hashHeaders(headers = {}) {
  const clean = sanitizeUpstreamHeaders(headers);
  const sorted = Object.entries(clean)
    .map(([key, value]) => [key.toLowerCase(), value])
    .sort(([a], [b]) => a.localeCompare(b));
  return crypto.createHash('sha1').update(JSON.stringify(sorted)).digest('hex');
}

function normalizeRange(rangeHeader) {
  if (typeof rangeHeader !== 'string') {
    return '';
  }
  const clean = rangeHeader.trim().toLowerCase();
  return RANGE_HEADER_RE.test(clean) ? clean : '';
}

function buildPlaylistKey(url, headers = {}) {
  return `${canonicalizeUrl(url)}\n${hashHeaders(headers)}`;
}

function buildSegmentKey(url, headers = {}, rangeHeader = null) {
  return `${canonicalizeUrl(url)}\n${hashHeaders(headers)}\n${normalizeRange(rangeHeader)}`;
}

function pruneExpiredPlaylists(nowMs = Date.now()) {
  for (const [key, entry] of playlistCache.entries()) {
    if (entry.expiresAt <= nowMs) {
      playlistCache.delete(key);
    }
  }
}

function deleteSegmentKey(key) {
  const existing = segmentCache.get(key);
  if (!existing) {
    return;
  }
  totalSegmentBytes = Math.max(0, totalSegmentBytes - existing.body.byteLength);
  segmentCache.delete(key);
}

function pruneExpiredSegments(nowMs = Date.now()) {
  for (const [key, entry] of segmentCache.entries()) {
    if (entry.expiresAt <= nowMs) {
      deleteSegmentKey(key);
    }
  }
}

function normalizeSegmentEntry(entry, nowMs = Date.now()) {
  if (!entry || (!Buffer.isBuffer(entry.body) && !(entry.body instanceof Uint8Array))) {
    return null;
  }
  let body = Buffer.isBuffer(entry.body)
    ? entry.body
    : Buffer.from(entry.body.buffer, entry.body.byteOffset, entry.body.byteLength);
  let contentType =
    typeof entry.contentType === 'string' && entry.contentType.trim()
      ? entry.contentType.trim()
      : 'application/octet-stream';
  let acceptRanges = typeof entry.acceptRanges === 'string' ? entry.acceptRanges : null;
  let contentRange = typeof entry.contentRange === 'string' ? entry.contentRange : null;

  if (contentType.toLowerCase().startsWith('image/')) {
    const tsOffset = findDisguisedMpegTsOffset(body);
    if (tsOffset !== -1) {
      // Copy past the image wrapper so the retained Buffer frees the disguised prefix bytes.
      body = Buffer.from(body.subarray(tsOffset));
      contentType = 'video/mp2t';
      acceptRanges = null;
      contentRange = null;
    }
  }

  if (body.byteLength > MAX_SINGLE_SEGMENT_BYTES) {
    return null;
  }

  const expiresAt =
    typeof entry.expiresAt === 'number' && Number.isFinite(entry.expiresAt)
      ? entry.expiresAt
      : nowMs + SEGMENT_TTL_MS;
  if (expiresAt <= nowMs) {
    return null;
  }

  return {
    status: entry.status === 206 ? 206 : 200,
    contentType,
    body,
    acceptRanges,
    contentRange,
    expiresAt,
  };
}

function raceWithAbort(promise, signal) {
  if (!signal) {
    return promise;
  }
  if (signal.aborted) {
    return Promise.reject(
      new HttpError(504, 'Upstream media request timed out', 'Gateway Timeout')
    );
  }
  return new Promise((resolve, reject) => {
    const onAbort = () => {
      reject(new HttpError(504, 'Upstream media request timed out', 'Gateway Timeout'));
    };
    signal.addEventListener('abort', onAbort, { once: true });
    promise.then(
      (value) => {
        signal.removeEventListener('abort', onAbort);
        resolve(value);
      },
      (err) => {
        signal.removeEventListener('abort', onAbort);
        reject(err);
      }
    );
  });
}

async function readBufferWithLimit(response, maxBytes) {
  if (response.body && typeof response.body.getReader === 'function') {
    const reader = response.body.getReader();
    const chunks = [];
    let total = 0;
    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) {
          break;
        }
        if (!value || value.byteLength === 0) {
          continue;
        }
        total += value.byteLength;
        if (total > maxBytes) {
          await reader.cancel().catch(() => {});
          return null;
        }
        chunks.push(Buffer.from(value));
      }
    } finally {
      reader.releaseLock?.();
    }
    return Buffer.concat(chunks, total);
  }

  const buf = Buffer.from(await response.arrayBuffer());
  return buf.byteLength > maxBytes ? null : buf;
}

async function runWithPrewarmSlot(task) {
  if (activePrewarms >= MAX_PREWARM_CONCURRENCY) {
    return { skipped: true, value: null };
  }
  activePrewarms += 1;
  try {
    return { skipped: false, value: await task() };
  } finally {
    activePrewarms -= 1;
  }
}

export function getCachedPlaylist(url, headers = {}) {
  const key = buildPlaylistKey(url, headers);
  if (!key) {
    return null;
  }
  const entry = playlistCache.get(key);
  if (!entry) {
    return null;
  }
  if (entry.expiresAt <= Date.now()) {
    playlistCache.delete(key);
    return null;
  }
  playlistCache.delete(key);
  playlistCache.set(key, entry);
  return { ...entry };
}

export function setCachedPlaylist(url, headers = {}, entry) {
  if (!entry || typeof entry.finalUrl !== 'string' || typeof entry.manifestText !== 'string') {
    return false;
  }
  const nowMs = Date.now();
  const expiresAt =
    typeof entry.expiresAt === 'number' && Number.isFinite(entry.expiresAt)
      ? entry.expiresAt
      : nowMs + PLAYLIST_TTL_MS;
  if (expiresAt <= nowMs) {
    return false;
  }
  const key = buildPlaylistKey(url, headers);
  if (!key) {
    return false;
  }

  pruneExpiredPlaylists(nowMs);
  if (playlistCache.has(key)) {
    playlistCache.delete(key);
  } else {
    while (playlistCache.size >= MAX_PLAYLIST_ENTRIES) {
      const oldestKey = playlistCache.keys().next().value;
      if (oldestKey === undefined) {
        break;
      }
      playlistCache.delete(oldestKey);
    }
  }

  playlistCache.set(key, {
    finalUrl: entry.finalUrl,
    manifestText: entry.manifestText,
    expiresAt,
  });
  return true;
}

export function getOrFetchPlaylist({
  url,
  headers = {},
  signal = null,
  fetchFn = fetchWithSafeRedirects,
}) {
  const cached = getCachedPlaylist(url, headers);
  if (cached) {
    return Promise.resolve(cached);
  }

  const key = buildPlaylistKey(url, headers);
  const existing = inFlightPlaylists.get(key);
  if (existing) {
    return raceWithAbort(existing, signal);
  }

  const safeHeaders = sanitizeUpstreamHeaders(headers);
  const sharedPromise = (async () => {
    const { response, finalUrl } = await fetchFn(url, safeHeaders, 3, { signal: null });
    if (!response.ok) {
      throw new HttpError(502, `Upstream HLS origin returned HTTP ${response.status}`, 'Bad Gateway');
    }
    const manifestText = await response.text();
    const entry = {
      finalUrl,
      manifestText,
      expiresAt: Date.now() + PLAYLIST_TTL_MS,
    };
    if (manifestText.trimStart().startsWith('#EXTM3U')) {
      setCachedPlaylist(url, safeHeaders, entry);
    }
    return entry;
  })().finally(() => {
    if (inFlightPlaylists.get(key) === sharedPromise) {
      inFlightPlaylists.delete(key);
    }
  });

  inFlightPlaylists.set(key, sharedPromise);
  if (signal) {
    sharedPromise.catch(() => {});
  }
  return raceWithAbort(sharedPromise, signal);
}

export function getCachedSegment(url, headers = {}, rangeHeader = null) {
  const key = buildSegmentKey(url, headers, rangeHeader);
  const entry = segmentCache.get(key);
  if (!entry) {
    return null;
  }
  if (entry.expiresAt <= Date.now()) {
    deleteSegmentKey(key);
    return null;
  }
  segmentCache.delete(key);
  segmentCache.set(key, entry);
  return { ...entry };
}

export function setCachedSegment(url, headers = {}, rangeHeader = null, entry) {
  const nowMs = Date.now();
  const normalized = normalizeSegmentEntry(entry, nowMs);
  if (!normalized) {
    return false;
  }
  const key = buildSegmentKey(url, headers, rangeHeader);
  pruneExpiredSegments(nowMs);
  deleteSegmentKey(key);

  while (
    segmentCache.size >= MAX_SEGMENT_ENTRIES ||
    totalSegmentBytes + normalized.body.byteLength > MAX_SEGMENT_CACHE_BYTES
  ) {
    const oldestKey = segmentCache.keys().next().value;
    if (oldestKey === undefined) {
      break;
    }
    deleteSegmentKey(oldestKey);
  }

  segmentCache.set(key, normalized);
  totalSegmentBytes += normalized.body.byteLength;
  return true;
}

export function waitForInFlightSegment(url, headers = {}, rangeHeader = null, signal = null) {
  const key = buildSegmentKey(url, headers, rangeHeader);
  const existing = inFlightSegments.get(key);
  if (!existing) {
    return null;
  }
  return raceWithAbort(existing, signal);
}

export function getOrFetchSegment({
  url,
  headers = {},
  rangeHeader = null,
  signal = null,
  fetchFn = fetchWithSafeRedirects,
}) {
  const cleanRange = normalizeRange(rangeHeader);
  const cached = getCachedSegment(url, headers, cleanRange);
  if (cached) {
    return Promise.resolve(cached);
  }

  const key = buildSegmentKey(url, headers, cleanRange);
  const existing = inFlightSegments.get(key);
  if (existing) {
    return raceWithAbort(existing, signal);
  }

  const safeHeaders = sanitizeUpstreamHeaders(headers);
  const upstreamHeaders = cleanRange ? { ...safeHeaders, range: cleanRange } : safeHeaders;

  const sharedPromise = (async () => {
    const { response } = await fetchFn(url, upstreamHeaders, 3, { signal: null });
    if (!response.ok) {
      response.body?.cancel?.().catch(() => {});
      return null;
    }

    const upstreamEncoding = (response.headers?.get?.('content-encoding') || '').trim().toLowerCase();
    const rawLength =
      upstreamEncoding && upstreamEncoding !== 'identity'
        ? null
        : response.headers?.get?.('content-length') || null;
    const parsedLength = rawLength !== null ? Number.parseInt(rawLength, 10) : null;
    if (parsedLength !== null && !Number.isNaN(parsedLength) && parsedLength > MAX_SINGLE_SEGMENT_BYTES) {
      response.body?.cancel?.().catch(() => {});
      return null;
    }

    const contentType = response.headers?.get?.('content-type') || 'application/octet-stream';
    const lowerContentType = contentType.trim().toLowerCase();
    const acceptRanges =
      response.headers?.get?.('accept-ranges') ||
      (response.status === 206 || lowerContentType.includes('mp4') || lowerContentType.includes('webm')
        ? 'bytes'
        : null);
    const contentRange = response.headers?.get?.('content-range') || null;

    const rawBuf = await readBufferWithLimit(response, MAX_SINGLE_SEGMENT_BYTES);
    if (!rawBuf) {
      return null;
    }

    const normalized = normalizeSegmentEntry({
      status: response.status === 206 ? 206 : 200,
      contentType,
      body: rawBuf,
      acceptRanges,
      contentRange,
      expiresAt: Date.now() + SEGMENT_TTL_MS,
    });
    if (!normalized) {
      return null;
    }
    if (!setCachedSegment(url, safeHeaders, cleanRange, normalized)) {
      return null;
    }
    return { ...normalized };
  })().finally(() => {
    if (inFlightSegments.get(key) === sharedPromise) {
      inFlightSegments.delete(key);
    }
  });

  inFlightSegments.set(key, sharedPromise);
  if (signal) {
    sharedPromise.catch(() => {});
  }
  return raceWithAbort(sharedPromise, signal);
}

export async function prewarmHlsStream({
  url,
  headers = {},
  maxResolutionHeight = 1080,
  segmentsToWarm = 2,
  fetchFn = fetchWithSafeRedirects,
} = {}) {
  if (!url || typeof url !== 'string') {
    return { masterHit: false, childWarmed: false, segmentsWarmed: 0 };
  }

  const slot = await runWithPrewarmSlot(async () => {
    const masterHit = getCachedPlaylist(url, headers) !== null;
    const masterEntry = await getOrFetchPlaylist({ url, headers, signal: null, fetchFn });

    let childWarmed = false;
    let mediaEntry = masterEntry;
    const primaryVariantUrl = extractHlsPrimaryVariantUrl(
      masterEntry.manifestText,
      masterEntry.finalUrl,
      maxResolutionHeight
    );
    if (primaryVariantUrl) {
      mediaEntry = await getOrFetchPlaylist({
        url: primaryVariantUrl,
        headers,
        signal: null,
        fetchFn,
      });
      childWarmed = true;
    }

    const segmentUrls = extractFirstHlsSegmentUrls(
      mediaEntry.manifestText,
      mediaEntry.finalUrl,
      segmentsToWarm
    );
    let segmentsWarmed = 0;
    if (segmentUrls.length > 0) {
      const settled = await Promise.allSettled(
        segmentUrls.map((segmentUrl) =>
          getOrFetchSegment({
            url: segmentUrl,
            headers,
            rangeHeader: null,
            signal: null,
            fetchFn,
          })
        )
      );
      for (const outcome of settled) {
        if (outcome.status === 'fulfilled' && outcome.value) {
          segmentsWarmed += 1;
        }
      }
    }

    return { masterHit, childWarmed, segmentsWarmed };
  });

  return slot.skipped
    ? { masterHit: false, childWarmed: false, segmentsWarmed: 0 }
    : slot.value;
}

export async function prewarmMp4Stream({
  url,
  headers = {},
  initialBytes = 524288,
  fetchFn = fetchWithSafeRedirects,
} = {}) {
  if (!url || typeof url !== 'string') {
    return { warmed: false, bytes: 0 };
  }
  const safeBytes = Math.min(
    Math.max(1, Number.isInteger(initialBytes) ? initialBytes : 524288),
    MAX_SINGLE_SEGMENT_BYTES
  );
  const slot = await runWithPrewarmSlot(() =>
    getOrFetchSegment({
      url,
      headers,
      rangeHeader: `bytes=0-${safeBytes - 1}`,
      signal: null,
      fetchFn,
    })
  );
  if (slot.skipped || !slot.value) {
    return { warmed: false, bytes: 0 };
  }
  return { warmed: true, bytes: slot.value.body.byteLength };
}

export function getHlsPrewarmStats() {
  const nowMs = Date.now();
  pruneExpiredPlaylists(nowMs);
  pruneExpiredSegments(nowMs);
  return {
    playlists: playlistCache.size,
    segments: segmentCache.size,
    segmentBytes: totalSegmentBytes,
    maxSegmentBytes: MAX_SEGMENT_CACHE_BYTES,
    inFlightPlaylists: inFlightPlaylists.size,
    inFlightSegments: inFlightSegments.size,
    activePrewarms,
  };
}

export function clearHlsPrewarmCache() {
  playlistCache.clear();
  segmentCache.clear();
  inFlightPlaylists.clear();
  inFlightSegments.clear();
  totalSegmentBytes = 0;
}

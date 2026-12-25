import crypto from 'node:crypto';
import sharp from 'sharp';
import { HttpError } from '../../common/errors.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';

const CACHE_TTL_MS = 15 * 60 * 1000;
const CACHE_SWEEP_INTERVAL_MS = 60_000;
const RAW_CACHE_MAX_ENTRIES = 150;
const RAW_CACHE_MAX_BYTES = 40 * 1024 * 1024;
const RESIZED_CACHE_MAX_ENTRIES = 1200;
const RESIZED_CACHE_MAX_BYTES = 100 * 1024 * 1024;
const MAX_CONCURRENT_FETCHES = 12;
const MAX_SHARP_CONCURRENCY = 6;
const MAX_SINGLE_IMAGE_BYTES = 12 * 1024 * 1024;
const MAX_REDIRECTS = 3;
const FETCH_DEADLINE_MS = 12_000;
const RAW_CACHE_CONTROL = 'public, max-age=86400';
const RESIZED_CACHE_CONTROL = 'public, max-age=604800, immutable';
const MIN_RESIZE_DIMENSION = 64;
const MAX_RESIZE_DIMENSION = 2560;
const MIN_WEBP_QUALITY = 50;
const MAX_WEBP_QUALITY = 92;
const DEFAULT_WEBP_QUALITY = 82;
const DIMENSION_BUCKETS = [160, 240, 320, 480, 640, 720, 960, 1280, 1600];
const QUALITY_BUCKETS = [70, 80, 82, 85];

const ALLOWED_IMAGE_MIME_TYPES = new Set([
  'image/jpeg',
  'image/jpg',
  'image/png',
  'image/webp',
  'image/avif',
  'image/gif',
]);

const BARE_IMAGE_MIME_ALIASES = new Map([
  ['jpg', 'image/jpeg'],
  ['jpeg', 'image/jpeg'],
  ['png', 'image/png'],
  ['webp', 'image/webp'],
  ['avif', 'image/avif'],
  ['gif', 'image/gif'],
  ['image/jpg', 'image/jpeg'],
]);

function normalizeImageContentType(rawContentType) {
  const token = String(rawContentType || '')
    .split(';')[0]
    .trim()
    .toLowerCase();
  const normalized = BARE_IMAGE_MIME_ALIASES.get(token) || token;
  return ALLOWED_IMAGE_MIME_TYPES.has(normalized) ? normalized : '';
}

const IMAGE_REQUEST_HEADERS = {
  accept: 'image/avif,image/webp,image/png,image/jpeg,image/*;q=0.8',
  'user-agent': 'MoviePlatformImageProxy/1.0 (https://github.com/PhamTriHien/movie-platform)',
};

function createSemaphore(limit) {
  let active = 0;
  const queue = [];

  function acquire() {
    if (active < limit) {
      active += 1;
      return Promise.resolve();
    }
    return new Promise((resolve) => queue.push(resolve));
  }

  function release() {
    const next = queue.shift();
    if (next) {
      next();
      return;
    }
    active = Math.max(0, active - 1);
  }

  return async function run(task) {
    await acquire();
    try {
      return await task();
    } finally {
      release();
    }
  };
}

function computeImageEtag(variantKey, byteLength) {
  const digest = crypto
    .createHash('sha1')
    .update(`${variantKey}:${byteLength}`)
    .digest('hex')
    .slice(0, 16);
  return `"${digest}"`;
}

function createImageCache({ maxEntries, maxBytes, ttlMs, sweepIntervalMs }) {
  const entries = new Map();
  let totalBytes = 0;
  let lastSweepAt = Date.now();

  function remove(key) {
    const existing = entries.get(key);
    if (!existing) {
      return;
    }
    totalBytes = Math.max(0, totalBytes - existing.buffer.length);
    entries.delete(key);
  }

  function sweepExpired(now) {
    if (now - lastSweepAt < sweepIntervalMs) {
      return;
    }
    lastSweepAt = now;
    for (const [entryKey, entry] of entries.entries()) {
      if (now > entry.expiresAt) {
        remove(entryKey);
      }
    }
  }

  function get(key) {
    const entry = entries.get(key);
    if (!entry) {
      return null;
    }
    if (Date.now() > entry.expiresAt) {
      remove(key);
      return null;
    }
    entries.delete(key);
    entries.set(key, entry);
    return {
      contentType: entry.contentType,
      buffer: entry.buffer,
      cacheControl: entry.cacheControl,
      etag: entry.etag,
    };
  }

  function set(key, value) {
    if (
      !Buffer.isBuffer(value.buffer) ||
      value.buffer.length > MAX_SINGLE_IMAGE_BYTES ||
      value.buffer.length > maxBytes
    ) {
      return;
    }

    remove(key);

    const now = Date.now();
    sweepExpired(now);

    while (entries.size >= maxEntries || totalBytes + value.buffer.length > maxBytes) {
      const oldestKey = entries.keys().next().value;
      if (oldestKey === undefined) {
        break;
      }
      remove(oldestKey);
    }

    entries.set(key, {
      contentType: value.contentType,
      buffer: value.buffer,
      cacheControl: value.cacheControl,
      etag: value.etag,
      expiresAt: now + ttlMs,
    });
    totalBytes += value.buffer.length;
  }

  function clear() {
    entries.clear();
    totalBytes = 0;
    lastSweepAt = Date.now();
  }

  return { get, set, clear };
}

const fetchSemaphore = createSemaphore(MAX_CONCURRENT_FETCHES);
const transformSemaphore = createSemaphore(MAX_SHARP_CONCURRENCY);
const rawImageCache = createImageCache({
  maxEntries: RAW_CACHE_MAX_ENTRIES,
  maxBytes: RAW_CACHE_MAX_BYTES,
  ttlMs: CACHE_TTL_MS,
  sweepIntervalMs: CACHE_SWEEP_INTERVAL_MS,
});
const resizedImageCache = createImageCache({
  maxEntries: RESIZED_CACHE_MAX_ENTRIES,
  maxBytes: RESIZED_CACHE_MAX_BYTES,
  ttlMs: CACHE_TTL_MS,
  sweepIntervalMs: CACHE_SWEEP_INTERVAL_MS,
});
const inFlightImages = new Map();
const inFlightRawImages = new Map();

async function readLimitedBuffer(response, maxBytes) {
  const declaredLength = Number.parseInt(response.headers.get('content-length') || '', 10);
  if (Number.isFinite(declaredLength) && declaredLength > maxBytes) {
    throw new HttpError(413, 'Remote image exceeds maximum allowed size', 'Payload Too Large');
  }

  if (response.body && typeof response.body.getReader === 'function') {
    const reader = response.body.getReader();
    const chunks = [];
    let receivedBytes = 0;

    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) {
          break;
        }
        if (!value || value.byteLength === 0) {
          continue;
        }
        receivedBytes += value.byteLength;
        if (receivedBytes > maxBytes) {
          await reader.cancel().catch(() => {});
          throw new HttpError(413, 'Remote image exceeds maximum allowed size', 'Payload Too Large');
        }
        chunks.push(Buffer.from(value.buffer, value.byteOffset, value.byteLength));
      }
    } finally {
      reader.releaseLock();
    }

    return Buffer.concat(chunks, receivedBytes);
  }

  const buffer = Buffer.from(await response.arrayBuffer());
  if (buffer.length > maxBytes) {
    throw new HttpError(413, 'Remote image exceeds maximum allowed size', 'Payload Too Large');
  }
  return buffer;
}

export function getImageFallbackUrls(urlStr) {
  let parsed;
  try {
    parsed = new URL(urlStr);
  } catch {
    return [];
  }

  const candidates = [];
  const host = parsed.hostname.toLowerCase();
  const pathname = parsed.pathname;

  const ytMatch = pathname.match(/^(\/vi(?:_webp)?\/[A-Za-z0-9_-]{11}\/)(maxresdefault|hq720|sddefault)(\.(?:jpg|webp))$/i);
  if (host === 'i.ytimg.com' && ytMatch) {
    const [, prefix, tier, ext] = ytMatch;
    const lowerTier = tier.toLowerCase();
    const fallbacks =
      lowerTier === 'maxresdefault'
        ? ['hq720', 'sddefault', 'hqdefault']
        : lowerTier === 'hq720'
          ? ['sddefault', 'hqdefault']
          : ['hqdefault'];
    for (const nextTier of fallbacks) {
      const next = new URL(parsed.toString());
      next.pathname = `${prefix}${nextTier}${ext}`;
      candidates.push(next.toString());
    }
  } else if (host === 'images-assets.nasa.gov' && /~large(\.[a-z0-9]+)$/i.test(pathname)) {
    for (const size of ['~medium', '~thumb']) {
      const next = new URL(parsed.toString());
      next.pathname = pathname.replace(/~large(\.[a-z0-9]+)$/i, `${size}$1`);
      candidates.push(next.toString());
    }
  } else if (host === 'i.vimeocdn.com' && /_1280(?=(?:x\d+)?(?:\.[a-z0-9]+)?$)/i.test(pathname)) {
    const next = new URL(parsed.toString());
    next.pathname = pathname.replace(/_1280(?=(?:x\d+)?(?:\.[a-z0-9]+)?$)/i, '_640');
    candidates.push(next.toString());
  } else if (
    (host === 'images.metahub.space' || host === 'live.metahub.space') &&
    pathname.startsWith('/poster/large/')
  ) {
    for (const tier of ['/poster/medium/', '/poster/small/']) {
      const next = new URL(parsed.toString());
      next.pathname = pathname.replace('/poster/large/', tier);
      candidates.push(next.toString());
    }
  }

  return candidates.filter((candidate, idx, arr) => candidate !== urlStr && arr.indexOf(candidate) === idx);
}

async function fetchImagePayload(startUrl) {
  return fetchSemaphore(async () => {
    const deadline = Date.now() + FETCH_DEADLINE_MS;
    let currentUrl = startUrl;
    for (let hop = 0; hop <= MAX_REDIRECTS; hop += 1) {
      if (deadline - Date.now() <= 0) {
        throw new HttpError(504, 'Remote image request timed out', 'Gateway Timeout');
      }
      const validatedUrl = await assertSafeExternalUrl(currentUrl);
      const remainingMs = deadline - Date.now();
      if (remainingMs <= 0) {
        throw new HttpError(504, 'Remote image request timed out', 'Gateway Timeout');
      }
      let response;
      try {
        response = await fetch(validatedUrl.toString(), {
          method: 'GET',
          headers: IMAGE_REQUEST_HEADERS,
          redirect: 'manual',
          signal: AbortSignal.timeout(Math.max(500, remainingMs)),
        });
      } catch (err) {
        if (err instanceof HttpError) {
          throw err;
        }
        if (err?.name === 'TimeoutError' || err?.name === 'AbortError') {
          throw new HttpError(504, 'Remote image request timed out', 'Gateway Timeout');
        }
        throw new HttpError(
          502,
          `Unable to fetch remote image: ${err?.message || 'network error'}`,
          'Bad Gateway'
        );
      }

      if (response.status >= 300 && response.status < 400) {
        const location = response.headers.get('location');
        if (!location) {
          throw new HttpError(502, 'Upstream image redirect missing location header', 'Bad Gateway');
        }
        if (hop === MAX_REDIRECTS) {
          throw new HttpError(502, 'Too many upstream image redirects', 'Bad Gateway');
        }
        currentUrl = new URL(location, validatedUrl).toString();
        continue;
      }

      if (!response.ok) {
        const err = new HttpError(502, `Upstream image origin returned HTTP ${response.status}`, 'Bad Gateway');
        err.upstreamStatus = response.status;
        throw err;
      }

      const rawContentType = response.headers.get('content-type') || '';
      const contentType = normalizeImageContentType(rawContentType);
      if (!contentType) {
        const rawToken = rawContentType.split(';')[0].trim().toLowerCase();
        throw new HttpError(
          415,
          `Unsupported image content type: ${rawToken || 'unknown'}`,
          'Unsupported Media Type'
        );
      }

      let buffer;
      try {
        buffer = await readLimitedBuffer(response, MAX_SINGLE_IMAGE_BYTES);
      } catch (err) {
        if (err instanceof HttpError) {
          throw err;
        }
        if (err?.name === 'TimeoutError' || err?.name === 'AbortError') {
          throw new HttpError(504, 'Remote image request timed out', 'Gateway Timeout');
        }
        throw err;
      }
      return {
        contentType,
        buffer,
        cacheControl: RAW_CACHE_CONTROL,
      };
    }

    throw new HttpError(502, 'Failed to fetch remote image', 'Bad Gateway');
  });
}

function parseBoundedInt(rawValue, min, max, fallback) {
  if (typeof rawValue !== 'number' && typeof rawValue !== 'string') {
    return fallback;
  }
  if (typeof rawValue === 'string' && !rawValue.trim()) {
    return fallback;
  }
  const numeric = typeof rawValue === 'number' ? rawValue : Number(rawValue.trim());
  if (!Number.isFinite(numeric) || numeric <= 0) {
    return fallback;
  }
  const rounded = Math.round(numeric);
  if (rounded <= 0) {
    return fallback;
  }
  return Math.min(max, Math.max(min, rounded));
}

export function normalizeResizeOptions(options = {}) {
  if (!options || typeof options !== 'object') {
    return null;
  }

  const width = parseBoundedInt(options.width, MIN_RESIZE_DIMENSION, MAX_RESIZE_DIMENSION, null);
  const height = parseBoundedInt(options.height, MIN_RESIZE_DIMENSION, MAX_RESIZE_DIMENSION, null);
  if (!width && !height) {
    return null;
  }

  const rawFit = typeof options.fit === 'string' ? options.fit.trim().toLowerCase() : '';
  const defaultFit = width && height ? 'cover' : 'inside';
  const fit = rawFit === 'cover' || rawFit === 'inside' ? rawFit : defaultFit;
  const quality = parseBoundedInt(
    options.quality,
    MIN_WEBP_QUALITY,
    MAX_WEBP_QUALITY,
    DEFAULT_WEBP_QUALITY
  );

  return { width, height, fit, quality };
}

function snapDimensionBucket(value) {
  if (!value) {
    return null;
  }
  for (const bucket of DIMENSION_BUCKETS) {
    if (value <= bucket) {
      return bucket;
    }
  }
  return DIMENSION_BUCKETS[DIMENSION_BUCKETS.length - 1];
}

function snapQualityBucket(value) {
  let best = QUALITY_BUCKETS[0];
  let bestDiff = Math.abs(value - best);
  for (let i = 1; i < QUALITY_BUCKETS.length; i += 1) {
    const diff = Math.abs(value - QUALITY_BUCKETS[i]);
    if (diff < bestDiff) {
      best = QUALITY_BUCKETS[i];
      bestDiff = diff;
    }
  }
  return best;
}

function quantizeResizeOptions(resize) {
  if (!resize) {
    return null;
  }
  return {
    width: snapDimensionBucket(resize.width),
    height: snapDimensionBucket(resize.height),
    fit: resize.fit,
    quality: snapQualityBucket(resize.quality),
  };
}

async function resolveRawImage(cacheKey) {
  const cached = rawImageCache.get(cacheKey);
  if (cached) {
    return cached;
  }

  const existingInFlight = inFlightRawImages.get(cacheKey);
  if (existingInFlight) {
    return await existingInFlight;
  }

  const fetchPromise = (async () => {
    try {
      const raw = await fetchImagePayload(cacheKey);
      const payload = { ...raw, etag: computeImageEtag(cacheKey, raw.buffer.byteLength) };
      rawImageCache.set(cacheKey, payload);
      return payload;
    } catch (primaryErr) {
      const status = primaryErr?.upstreamStatus;
      if (status !== 404 && status !== 410) {
        throw primaryErr;
      }

      const fallbacks = getImageFallbackUrls(cacheKey);
      for (const fallbackUrl of fallbacks) {
        try {
          const raw = await fetchImagePayload(fallbackUrl);
          const payload = { ...raw, etag: computeImageEtag(cacheKey, raw.buffer.byteLength) };
          rawImageCache.set(cacheKey, payload);
          return payload;
        } catch {
          // Try next resolution tier
        }
      }

      throw primaryErr;
    }
  })();

  inFlightRawImages.set(cacheKey, fetchPromise);
  try {
    return await fetchPromise;
  } finally {
    if (inFlightRawImages.get(cacheKey) === fetchPromise) {
      inFlightRawImages.delete(cacheKey);
    }
  }
}

async function resizeImagePayload(rawPayload, resize, variantKey) {
  if (!resize || rawPayload.contentType === 'image/gif') {
    return rawPayload;
  }

  try {
    const resizedBuffer = await transformSemaphore(() =>
      sharp(rawPayload.buffer)
        .rotate()
        .resize({
          width: resize.width || undefined,
          height: resize.height || undefined,
          fit: resize.fit,
          position: 'centre',
          withoutEnlargement: true,
        })
        .webp({ quality: resize.quality, effort: 3 })
        .toBuffer()
    );

    return {
      contentType: 'image/webp',
      buffer: resizedBuffer,
      cacheControl: RESIZED_CACHE_CONTROL,
      etag: computeImageEtag(variantKey, resizedBuffer.byteLength),
    };
  } catch {
    return rawPayload;
  }
}

export async function proxyRemoteImage(rawUrl, options = {}) {
  if (typeof rawUrl !== 'string' || !rawUrl.trim()) {
    throw new HttpError(400, 'url query parameter is required');
  }

  let parsed;
  try {
    parsed = new URL(rawUrl.trim());
  } catch {
    throw new HttpError(400, 'Invalid external URL');
  }

  if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
    throw new HttpError(400, 'Only HTTP and HTTPS protocols are permitted');
  }
  if (parsed.username || parsed.password) {
    throw new HttpError(400, 'Credentials in URL are not permitted');
  }

  const cacheKey = parsed.toString();
  const resize = quantizeResizeOptions(normalizeResizeOptions(options));
  if (!resize) {
    return resolveRawImage(cacheKey);
  }

  const variantKey = `${cacheKey}|w=${resize.width || 0}|h=${resize.height || 0}|fit=${resize.fit}|q=${resize.quality}`;
  const cached = resizedImageCache.get(variantKey);
  if (cached) {
    return cached;
  }

  const existingInFlight = inFlightImages.get(variantKey);
  if (existingInFlight) {
    return await existingInFlight;
  }

  const workPromise = (async () => {
    const rawPayload = await resolveRawImage(cacheKey);
    if (rawPayload.contentType === 'image/gif') {
      return rawPayload;
    }

    const outputPayload = await resizeImagePayload(rawPayload, resize, variantKey);
    if (outputPayload !== rawPayload) {
      resizedImageCache.set(variantKey, outputPayload);
    }
    return outputPayload;
  })();

  inFlightImages.set(variantKey, workPromise);
  try {
    return await workPromise;
  } finally {
    if (inFlightImages.get(variantKey) === workPromise) {
      inFlightImages.delete(variantKey);
    }
  }
}

export function clearImageProxyCache() {
  rawImageCache.clear();
  resizedImageCache.clear();
  inFlightImages.clear();
  inFlightRawImages.clear();
}

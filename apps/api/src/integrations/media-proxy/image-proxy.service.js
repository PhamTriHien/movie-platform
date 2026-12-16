import { HttpError } from '../../common/errors.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';

const MAX_CACHE_ENTRIES = 450;
const CACHE_TTL_MS = 15 * 60 * 1000;
const MAX_CACHE_BYTES = 120 * 1024 * 1024;
const MAX_SINGLE_IMAGE_BYTES = 12 * 1024 * 1024;
const MAX_REDIRECTS = 3;
const REQUEST_TIMEOUT_MS = 15000;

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

const imageCache = new Map();
const inFlightImages = new Map();
let totalCacheBytes = 0;

function deleteCacheEntry(key) {
  const existing = imageCache.get(key);
  if (!existing) {
    return;
  }
  totalCacheBytes = Math.max(0, totalCacheBytes - existing.buffer.length);
  imageCache.delete(key);
}

function getCachedImage(key) {
  const entry = imageCache.get(key);
  if (!entry) {
    return null;
  }
  if (Date.now() > entry.expiresAt) {
    deleteCacheEntry(key);
    return null;
  }
  imageCache.delete(key);
  imageCache.set(key, entry);
  return {
    contentType: entry.contentType,
    buffer: entry.buffer,
    cacheControl: entry.cacheControl,
  };
}

function setCachedImage(key, value) {
  if (!Buffer.isBuffer(value.buffer) || value.buffer.length > MAX_SINGLE_IMAGE_BYTES) {
    return;
  }

  deleteCacheEntry(key);

  const now = Date.now();
  for (const [entryKey, entry] of imageCache.entries()) {
    if (now > entry.expiresAt) {
      deleteCacheEntry(entryKey);
    }
  }

  while (
    imageCache.size >= MAX_CACHE_ENTRIES ||
    totalCacheBytes + value.buffer.length > MAX_CACHE_BYTES
  ) {
    const oldestKey = imageCache.keys().next().value;
    if (oldestKey === undefined) {
      break;
    }
    deleteCacheEntry(oldestKey);
  }

  imageCache.set(key, {
    contentType: value.contentType,
    buffer: value.buffer,
    cacheControl: value.cacheControl,
    expiresAt: now + CACHE_TTL_MS,
  });
  totalCacheBytes += value.buffer.length;
}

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
  let currentUrl = startUrl;
  for (let hop = 0; hop <= MAX_REDIRECTS; hop += 1) {
    const validatedUrl = await assertSafeExternalUrl(currentUrl);
    let response;
    try {
      response = await fetch(validatedUrl.toString(), {
        method: 'GET',
        headers: IMAGE_REQUEST_HEADERS,
        redirect: 'manual',
        signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
      });
    } catch (err) {
      if (err instanceof HttpError) {
        throw err;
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

    const buffer = await readLimitedBuffer(response, MAX_SINGLE_IMAGE_BYTES);
    return {
      contentType,
      buffer,
      cacheControl: 'public, max-age=86400',
    };
  }

  throw new HttpError(502, 'Failed to fetch remote image', 'Bad Gateway');
}

export async function proxyRemoteImage(rawUrl) {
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
  const cached = getCachedImage(cacheKey);
  if (cached) {
    return cached;
  }

  const existingInFlight = inFlightImages.get(cacheKey);
  if (existingInFlight) {
    return await existingInFlight;
  }

  const fetchPromise = (async () => {
    try {
      const payload = await fetchImagePayload(cacheKey);
      setCachedImage(cacheKey, payload);
      return payload;
    } catch (primaryErr) {
      const status = primaryErr?.upstreamStatus;
      if (status !== 404 && status !== 410) {
        throw primaryErr;
      }

      const fallbacks = getImageFallbackUrls(cacheKey);
      for (const fallbackUrl of fallbacks) {
        try {
          const payload = await fetchImagePayload(fallbackUrl);
          setCachedImage(cacheKey, payload);
          return payload;
        } catch {
          // Try next resolution tier
        }
      }

      throw primaryErr;
    }
  })();

  inFlightImages.set(cacheKey, fetchPromise);
  try {
    return await fetchPromise;
  } finally {
    if (inFlightImages.get(cacheKey) === fetchPromise) {
      inFlightImages.delete(cacheKey);
    }
  }
}

export function clearImageProxyCache() {
  imageCache.clear();
  inFlightImages.clear();
  totalCacheBytes = 0;
}

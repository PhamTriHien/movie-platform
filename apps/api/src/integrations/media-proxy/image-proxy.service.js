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
    let currentUrl = cacheKey;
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
        throw new HttpError(502, `Upstream image origin returned HTTP ${response.status}`, 'Bad Gateway');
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
      const payload = {
        contentType,
        buffer,
        cacheControl: 'public, max-age=86400',
      };
      setCachedImage(cacheKey, payload);
      return payload;
    }

    throw new HttpError(502, 'Failed to fetch remote image', 'Bad Gateway');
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

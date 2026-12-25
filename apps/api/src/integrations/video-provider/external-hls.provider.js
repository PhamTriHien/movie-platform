import { HttpError } from '../../common/errors.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';

const FORBIDDEN_FORWARD_HEADERS = new Set([
  'host',
  'connection',
  'content-length',
  'transfer-encoding',
  'cookie',
  'authorization',
]);

export function sanitizeUpstreamHeaders(rawHeaders) {
  if (!rawHeaders || typeof rawHeaders !== 'object' || Array.isArray(rawHeaders)) {
    return {};
  }
  const clean = {};
  for (const [key, value] of Object.entries(rawHeaders)) {
    if (typeof value !== 'string') continue;
    const lower = key.toLowerCase();
    if (FORBIDDEN_FORWARD_HEADERS.has(lower)) continue;
    clean[key] = value;
  }
  return clean;
}

export function normalizeExternalHlsAsset(asset) {
  if (!asset || !asset.manifest_url) {
    throw new HttpError(404, 'No playable HLS asset found');
  }
  return {
    id: asset.id,
    providerType: asset.provider_type,
    providerName: asset.provider_name,
    manifestUrl: asset.manifest_url,
    drmProtected: Boolean(asset.drm_protected),
    maxResolution: asset.max_resolution || '1080p',
    audioLanguage: asset.audio_language || 'vi',
    headers: sanitizeUpstreamHeaders(asset.headers_json),
  };
}

export function parseResolutionHeight(label) {
  if (typeof label === 'number' && Number.isInteger(label) && label > 0) {
    return label;
  }
  if (typeof label !== 'string') {
    return null;
  }
  const normalized = label.trim().toLowerCase();
  if (!normalized) {
    return null;
  }
  if (normalized === '4k' || normalized === 'uhd') {
    return 2160;
  }
  const match = normalized.match(/^(\d{3,4})p?$/);
  if (!match) {
    return null;
  }
  const height = Number.parseInt(match[1], 10);
  return Number.isInteger(height) && height > 0 ? height : null;
}

export function buildProxiedHlsUrl({ apiPublicUrl, token }) {
  const base = String(apiPublicUrl || '').replace(/\/+$/, '');
  return `${base}/v1/playback/hls-proxy?token=${encodeURIComponent(token)}`;
}

function filterMasterVariantsByHeight(lines, maxResolutionHeight) {
  const parsed = [];
  const variants = [];

  for (let i = 0; i < lines.length; i += 1) {
    const line = lines[i];
    const trimmed = line.trim();

    if (trimmed.startsWith('#EXT-X-STREAM-INF')) {
      let uriIdx = -1;
      for (let j = i + 1; j < lines.length; j += 1) {
        const candidate = lines[j].trim();
        if (candidate !== '' && !candidate.startsWith('#')) {
          uriIdx = j;
          break;
        }
      }
      if (uriIdx !== -1) {
        const resMatch = trimmed.match(/RESOLUTION=\s*\d+\s*x\s*(\d+)/i);
        const height = resMatch ? Number.parseInt(resMatch[1], 10) : null;
        const variant = {
          type: 'variant',
          infLine: line,
          extraLines: lines.slice(i + 1, uriIdx),
          uriLine: lines[uriIdx],
          height: Number.isInteger(height) && height > 0 ? height : null,
        };
        variants.push(variant);
        parsed.push(variant);
        i = uriIdx;
        continue;
      }
    }

    parsed.push({ type: 'line', line });
  }

  if (variants.length === 0) {
    return lines;
  }

  const videoVariants = variants.filter((v) => v.height !== null);
  const nonVideoVariants = variants.filter((v) => v.height === null);
  const withinCap = videoVariants.filter((v) => v.height <= maxResolutionHeight);
  let keptSet;
  if (withinCap.length > 0) {
    keptSet = new Set([...withinCap, ...nonVideoVariants]);
  } else if (videoVariants.length > 0) {
    const sortedByHeight = [...videoVariants].sort((a, b) => a.height - b.height);
    keptSet = new Set([sortedByHeight[0], ...nonVideoVariants]);
  } else {
    keptSet = new Set(variants);
  }

  const out = [];
  for (const entry of parsed) {
    if (entry.type === 'line') {
      out.push(entry.line);
    } else if (keptSet.has(entry)) {
      out.push(entry.infLine, ...entry.extraLines, entry.uriLine);
    }
  }
  return out;
}

function normalizeMediaDiscontinuities(lines) {
  const out = [];
  let seenSegment = false;
  let lastWasDiscontinuity = false;

  for (const line of lines) {
    const trimmed = line.trim();
    if (!trimmed) {
      out.push(line);
      continue;
    }
    if (trimmed === '#EXT-X-DISCONTINUITY') {
      if (!seenSegment || lastWasDiscontinuity) {
        continue;
      }
      lastWasDiscontinuity = true;
      out.push(line);
      continue;
    }
    if (trimmed.startsWith('#EXTINF') || !trimmed.startsWith('#')) {
      seenSegment = true;
      lastWasDiscontinuity = false;
    }
    out.push(line);
  }

  return out;
}

const PNG_MAGIC = Buffer.from([0x89, 0x50, 0x4e, 0x47]);
const PNG_IEND = Buffer.from('IEND', 'ascii');
const GIF87A_MAGIC = Buffer.from('GIF87a', 'ascii');
const GIF89A_MAGIC = Buffer.from('GIF89a', 'ascii');
const TS_SYNC_BYTE = 0x47;
const TS_PACKET_SIZE = 188;
const IMAGE_TS_SCAN_WINDOW = 65536;
const NON_PROXIED_URI_SCHEME_RE = /^(?:data|skd|blob):/i;
const RETRYABLE_UPSTREAM_STATUSES = new Set([502, 503, 504]);
const RETRYABLE_NETWORK_CODES = new Set([
  'ECONNRESET',
  'ETIMEDOUT',
  'UND_ERR_SOCKET',
  'UND_ERR_CONNECT_TIMEOUT',
  'EPIPE',
]);
const RETRYABLE_NETWORK_MSG_RE =
  /ECONNRESET|ETIMEDOUT|UND_ERR_SOCKET|other side closed|socket hang up/i;

export const DISGUISED_TS_MAX_PREFIX_BYTES = IMAGE_TS_SCAN_WINDOW + TS_PACKET_SIZE * 3;

function toNodeBuffer(rawBuf) {
  if (!rawBuf) return null;
  return Buffer.isBuffer(rawBuf)
    ? rawBuf
    : Buffer.from(rawBuf.buffer, rawBuf.byteOffset, rawBuf.byteLength);
}

export function hasDisguisedImageMagic(rawBuf) {
  const buf = toNodeBuffer(rawBuf);
  if (!buf || buf.length < 2) {
    return false;
  }
  if (buf.length >= 4 && buf.subarray(0, 4).equals(PNG_MAGIC)) {
    return true;
  }
  if (buf.length >= 3 && buf[0] === 0xff && buf[1] === 0xd8 && buf[2] === 0xff) {
    return true;
  }
  if (
    buf.length >= 6 &&
    (buf.subarray(0, 6).equals(GIF87A_MAGIC) || buf.subarray(0, 6).equals(GIF89A_MAGIC))
  ) {
    return true;
  }
  if (buf[0] === 0x42 && buf[1] === 0x4d) {
    return true;
  }
  return false;
}

export function findDisguisedMpegTsOffset(rawBuf) {
  const buf = toNodeBuffer(rawBuf);
  if (!buf || buf.length < 3) {
    return -1;
  }
  let startOffset = -1;
  if (buf.length >= 8 && buf.subarray(0, 4).equals(PNG_MAGIC)) {
    const iendIdx = buf.indexOf(PNG_IEND, 8);
    startOffset = iendIdx !== -1 ? iendIdx + 8 : 8;
  } else if (buf[0] === 0xff && buf[1] === 0xd8 && buf[2] === 0xff) {
    startOffset = 2;
  } else if (
    buf.length >= 6 &&
    (buf.subarray(0, 6).equals(GIF87A_MAGIC) || buf.subarray(0, 6).equals(GIF89A_MAGIC))
  ) {
    startOffset = 6;
  } else if (buf[0] === 0x42 && buf[1] === 0x4d) {
    startOffset = 2;
  }
  if (startOffset < 0) {
    return -1;
  }
  const maxOffset = Math.min(
    buf.length - (TS_PACKET_SIZE * 2 + 1),
    startOffset + IMAGE_TS_SCAN_WINDOW
  );
  for (let p = startOffset; p <= maxOffset; p += 1) {
    if (
      buf[p] === TS_SYNC_BYTE &&
      buf[p + TS_PACKET_SIZE] === TS_SYNC_BYTE &&
      buf[p + TS_PACKET_SIZE * 2] === TS_SYNC_BYTE
    ) {
      return p;
    }
  }
  return -1;
}

export function extractHlsPrimaryVariantUrl(manifestText, baseUrl, maxResolutionHeight = null) {
  let lines = String(manifestText || '').split(/\r?\n/);
  if (!lines.some((line) => line.trim().startsWith('#EXT-X-STREAM-INF'))) {
    return null;
  }
  if (Number.isInteger(maxResolutionHeight) && maxResolutionHeight > 0) {
    lines = filterMasterVariantsByHeight(lines, maxResolutionHeight);
  }

  const candidates = [];
  for (let i = 0; i < lines.length; i += 1) {
    const trimmed = lines[i].trim();
    if (!trimmed.startsWith('#EXT-X-STREAM-INF')) {
      continue;
    }
    let uri = '';
    for (let j = i + 1; j < lines.length; j += 1) {
      const candidate = lines[j].trim();
      if (candidate !== '' && !candidate.startsWith('#')) {
        uri = candidate;
        i = j;
        break;
      }
    }
    if (!uri) {
      continue;
    }
    try {
      const resolved = new URL(uri, baseUrl).toString();
      const resMatch = trimmed.match(/RESOLUTION=\s*\d+\s*x\s*(\d+)/i);
      const bwMatch = trimmed.match(/BANDWIDTH=\s*(\d+)/i);
      const height = resMatch ? Number.parseInt(resMatch[1], 10) : 0;
      const bandwidth = bwMatch ? Number.parseInt(bwMatch[1], 10) : 0;
      candidates.push({
        url: resolved,
        height: Number.isInteger(height) && height > 0 ? height : 0,
        bandwidth: Number.isInteger(bandwidth) && bandwidth > 0 ? bandwidth : 0,
      });
    } catch {
      // Skip malformed variant URI
    }
  }

  if (candidates.length === 0) {
    return null;
  }
  candidates.sort((a, b) => {
    if (b.height !== a.height) return b.height - a.height;
    if (b.bandwidth !== a.bandwidth) return b.bandwidth - a.bandwidth;
    return 0;
  });
  return candidates[0].url;
}

export function extractFirstHlsSegmentUrls(manifestText, baseUrl, count = 2) {
  const safeCount = Number.isInteger(count) && count > 0 ? count : 0;
  if (safeCount === 0) {
    return [];
  }
  const lines = String(manifestText || '').split(/\r?\n/);
  if (lines.some((line) => line.trim().startsWith('#EXT-X-STREAM-INF'))) {
    return [];
  }

  const urls = [];
  for (const line of lines) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith('#')) {
      continue;
    }
    try {
      urls.push(new URL(trimmed, baseUrl).toString());
      if (urls.length >= safeCount) {
        break;
      }
    } catch {
      // Skip malformed segment URI
    }
  }
  return urls;
}

export function rewriteHlsManifest({
  manifestText,
  baseUrl,
  signUrl,
  maxResolutionHeight = null,
}) {
  let lines = String(manifestText).split(/\r?\n/);
  const isMasterPlaylist = lines.some((line) => line.trim().startsWith('#EXT-X-STREAM-INF'));

  if (isMasterPlaylist) {
    if (Number.isInteger(maxResolutionHeight) && maxResolutionHeight > 0) {
      lines = filterMasterVariantsByHeight(lines, maxResolutionHeight);
    }
  } else {
    lines = normalizeMediaDiscontinuities(lines);
  }

  const rewritten = lines.map((line) => {
    const trimmed = line.trim();
    if (!trimmed) {
      return line;
    }

    if (trimmed.startsWith('#')) {
      return line.replace(/URI="([^"]+)"/g, (_match, rawUri) => {
        if (NON_PROXIED_URI_SCHEME_RE.test(rawUri.trim())) {
          return `URI="${rawUri}"`;
        }
        try {
          const resolved = new URL(rawUri, baseUrl).toString();
          return `URI="${signUrl(resolved)}"`;
        } catch {
          return `URI="${rawUri}"`;
        }
      });
    }

    if (NON_PROXIED_URI_SCHEME_RE.test(trimmed)) {
      return line;
    }

    try {
      const resolved = new URL(trimmed, baseUrl).toString();
      return signUrl(resolved);
    } catch {
      return line;
    }
  });

  return rewritten.join('\n');
}

function isRetryableNetworkError(err, callerSignal) {
  if (callerSignal?.aborted || err instanceof HttpError) {
    return false;
  }
  if (err?.name === 'TimeoutError') {
    return true;
  }
  const code = err?.code || err?.cause?.code || '';
  if (typeof code === 'string' && RETRYABLE_NETWORK_CODES.has(code)) {
    return true;
  }
  const msg = `${err?.message || ''} ${err?.cause?.message || ''}`;
  return RETRYABLE_NETWORK_MSG_RE.test(msg);
}

function waitRetryDelay(baseMs, signal) {
  const jitter = Math.floor(Math.random() * 35);
  const delayMs = Math.max(0, baseMs + jitter);
  return new Promise((resolve, reject) => {
    if (signal?.aborted) {
      reject(new HttpError(504, 'Upstream media request timed out', 'Gateway Timeout'));
      return;
    }
    const onAbort = () => {
      clearTimeout(timer);
      reject(new HttpError(504, 'Upstream media request timed out', 'Gateway Timeout'));
    };
    const timer = setTimeout(() => {
      signal?.removeEventListener('abort', onAbort);
      resolve();
    }, delayMs);
    timer.unref?.();
    signal?.addEventListener('abort', onAbort, { once: true });
  });
}

export async function fetchWithSafeRedirects(
  rawUrl,
  headers = {},
  maxRedirects = 3,
  { timeoutMs = 15000, signal = null, method = 'GET', retries, retryDelayMs = 180 } = {}
) {
  const normalizedMethod = String(method || 'GET').trim().toUpperCase();
  const isIdempotent = normalizedMethod === 'GET' || normalizedMethod === 'HEAD';
  const maxRetries = Number.isInteger(retries)
    ? Math.max(0, retries)
    : isIdempotent
      ? 1
      : 0;
  const safeHeaders = sanitizeUpstreamHeaders(headers);
  const hasAcceptEncoding = Object.keys(safeHeaders).some(
    (k) => k.toLowerCase() === 'accept-encoding'
  );
  if (!hasAcceptEncoding) {
    safeHeaders['accept-encoding'] = 'identity';
  }

  for (let attempt = 0; attempt <= maxRetries; attempt += 1) {
    let currentUrl = rawUrl;
    let shouldRetry = false;

    for (let hop = 0; hop <= maxRedirects; hop += 1) {
      const validatedUrl = await assertSafeExternalUrl(currentUrl);
      const controller = new AbortController();
      const onCallerAbort = () => controller.abort(signal.reason);
      if (signal) {
        if (signal.aborted) {
          controller.abort(signal.reason);
        } else {
          signal.addEventListener('abort', onCallerAbort, { once: true });
        }
      }
      const timer = setTimeout(() => {
        controller.abort(new DOMException('Upstream media request timed out', 'TimeoutError'));
      }, timeoutMs);
      timer.unref?.();

      let response;
      try {
        response = await fetch(validatedUrl, {
          method: normalizedMethod,
          headers: safeHeaders,
          redirect: 'manual',
          signal: controller.signal,
        });
      } catch (err) {
        clearTimeout(timer);
        signal?.removeEventListener('abort', onCallerAbort);
        if (attempt < maxRetries && isRetryableNetworkError(err, signal)) {
          shouldRetry = true;
          break;
        }
        if (err instanceof HttpError) {
          throw err;
        }
        if (err?.name === 'TimeoutError' || err?.name === 'AbortError') {
          throw new HttpError(504, 'Upstream media request timed out', 'Gateway Timeout');
        }
        throw new HttpError(
          502,
          `Failed to fetch upstream media stream: ${err?.message || 'network error'}`,
          'Bad Gateway'
        );
      }

      clearTimeout(timer);

      if (response.status >= 300 && response.status < 400) {
        signal?.removeEventListener('abort', onCallerAbort);
        const location = response.headers.get('location');
        if (!location) {
          throw new HttpError(502, 'Upstream redirect missing location header', 'Bad Gateway');
        }
        if (hop === maxRedirects) {
          throw new HttpError(502, 'Too many upstream redirects', 'Bad Gateway');
        }
        currentUrl = new URL(location, validatedUrl).toString();
        continue;
      }

      if (
        attempt < maxRetries &&
        !signal?.aborted &&
        RETRYABLE_UPSTREAM_STATUSES.has(response.status)
      ) {
        signal?.removeEventListener('abort', onCallerAbort);
        response.body?.cancel?.().catch(() => {});
        shouldRetry = true;
        break;
      }

      return { response, finalUrl: validatedUrl.toString() };
    }

    if (shouldRetry) {
      await waitRetryDelay(retryDelayMs, signal);
      continue;
    }

    throw new HttpError(502, 'Failed to fetch upstream media stream', 'Bad Gateway');
  }

  throw new HttpError(502, 'Failed to fetch upstream media stream', 'Bad Gateway');
}

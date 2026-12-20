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
        try {
          const resolved = new URL(rawUri, baseUrl).toString();
          return `URI="${signUrl(resolved)}"`;
        } catch {
          return `URI="${rawUri}"`;
        }
      });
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

export async function fetchWithSafeRedirects(
  rawUrl,
  headers = {},
  maxRedirects = 3,
  { timeoutMs = 15000, signal = null } = {}
) {
  let currentUrl = rawUrl;
  const safeHeaders = sanitizeUpstreamHeaders(headers);
  const hasAcceptEncoding = Object.keys(safeHeaders).some(
    (k) => k.toLowerCase() === 'accept-encoding'
  );
  if (!hasAcceptEncoding) {
    safeHeaders['accept-encoding'] = 'identity';
  }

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
        method: 'GET',
        headers: safeHeaders,
        redirect: 'manual',
        signal: controller.signal,
      });
    } catch (err) {
      clearTimeout(timer);
      signal?.removeEventListener('abort', onCallerAbort);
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

    return { response, finalUrl: validatedUrl.toString() };
  }

  throw new HttpError(502, 'Failed to fetch upstream media stream', 'Bad Gateway');
}

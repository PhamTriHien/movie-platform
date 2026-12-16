import { AsyncLocalStorage } from 'node:async_hooks';
import crypto from 'node:crypto';
import { HttpError } from '../../common/errors.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';

export const REQUEST_TIMEOUT_MS = 10000;
const providerCacheBypassStorage = new AsyncLocalStorage();

export function runWithProviderCacheBypass(fn) {
  return providerCacheBypassStorage.run(true, fn);
}

export function deterministicUuid(seed) {
  const hex = crypto.createHash('sha256').update(String(seed)).digest('hex');
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-4${hex.slice(13, 16)}-8${hex.slice(17, 20)}-${hex.slice(20, 32)}`;
}

export function createBoundedMap(maxEntries = 1000) {
  const store = new Map();
  return {
    get(key) {
      return store.get(key);
    },
    set(key, value) {
      if (store.has(key)) {
        store.delete(key);
      } else if (store.size >= maxEntries) {
        const oldestKey = store.keys().next().value;
        if (oldestKey !== undefined) {
          store.delete(oldestKey);
        }
      }
      store.set(key, value);
    },
    has(key) {
      return store.has(key);
    },
    clear() {
      store.clear();
    },
  };
}

export function createTtlCache(maxEntries = 200, { bypassOnRefresh = false } = {}) {
  const store = new Map();
  return {
    get(key) {
      if (bypassOnRefresh && providerCacheBypassStorage.getStore() === true) {
        return null;
      }
      const entry = store.get(key);
      if (!entry) {
        return null;
      }
      if (Date.now() > entry.expiresAt) {
        store.delete(key);
        return null;
      }
      store.delete(key);
      store.set(key, entry);
      return entry.value;
    },
    set(key, value, ttlMs) {
      if (store.has(key)) {
        store.delete(key);
      } else if (store.size >= maxEntries) {
        const oldestKey = store.keys().next().value;
        if (oldestKey !== undefined) {
          store.delete(oldestKey);
        }
      }
      store.set(key, { value, expiresAt: Date.now() + ttlMs });
    },
    clear() {
      store.clear();
    },
  };
}

export function toArray(value) {
  if (Array.isArray(value)) {
    return value;
  }
  if (value && typeof value === 'object') {
    return Object.values(value);
  }
  return [];
}

const HTML_ENTITY_MAP = {
  nbsp: ' ',
  amp: '&',
  quot: '"',
  apos: "'",
  lt: '<',
  gt: '>',
  ldquo: '\u201c',
  rdquo: '\u201d',
  lsquo: '\u2018',
  rsquo: '\u2019',
  ndash: '\u2013',
  mdash: '\u2014',
  hellip: '\u2026',
};

const PLACEHOLDER_SYNOPSIS_RE =
  /^(phim\s+)?(chưa\s+có\s+(nội\s+dung|mô\s+tả|thông\s+tin)|đang\s+cập\s+nhật|no\s+description|n\/a)[\s.!…]*$/i;

function decodeHtmlEntities(text) {
  return text.replace(
    /&(nbsp|amp|quot|apos|lt|gt|ldquo|rdquo|lsquo|rsquo|ndash|mdash|hellip|#\d+|#x[0-9a-fA-F]+);/gi,
    (full, entity) => {
      const lower = entity.toLowerCase();
      if (Object.hasOwn(HTML_ENTITY_MAP, lower)) {
        return HTML_ENTITY_MAP[lower];
      }
      if (lower.startsWith('#x')) {
        const code = Number.parseInt(lower.slice(2), 16);
        if (Number.isInteger(code) && code >= 0 && code <= 0x10ffff) {
          return String.fromCodePoint(code);
        }
        return full;
      }
      if (lower.startsWith('#')) {
        const code = Number.parseInt(lower.slice(1), 10);
        if (Number.isInteger(code) && code >= 0 && code <= 0x10ffff) {
          return String.fromCodePoint(code);
        }
        return full;
      }
      return full;
    }
  );
}

export function stripHtml(text) {
  if (typeof text !== 'string') {
    return null;
  }
  const withBreaks = text
    .replace(/\r\n?/g, '\n')
    .replace(/<\/(?:p|div|li)>/gi, '\n')
    .replace(/<br\s*\/?>/gi, '\n')
    .replace(/<[^>]*>/g, '');
  const decoded = decodeHtmlEntities(withBreaks);
  const normalized = decoded
    .split('\n')
    .map((line) => line.replace(/[ \t]+/g, ' ').trim())
    .join('\n')
    .replace(/\n{3,}/g, '\n\n')
    .trim();
  return normalized || null;
}

export function normalizeSynopsis(rawText) {
  const cleaned = stripHtml(rawText);
  if (!cleaned || PLACEHOLDER_SYNOPSIS_RE.test(cleaned)) {
    return null;
  }
  return cleaned;
}

export function cleanDurationText(rawTime) {
  if (typeof rawTime !== 'string') {
    return null;
  }
  const trimmed = rawTime.replace(/\s+/g, ' ').trim();
  if (!trimmed || /^(\?|n\/a|đang\s+cập\s+nhật)$/i.test(trimmed)) {
    return null;
  }
  return trimmed;
}

export function parseDurationMinutes(rawTime) {
  if (typeof rawTime === 'number') {
    if (Number.isInteger(rawTime) && rawTime >= 1 && rawTime <= 1000) {
      return rawTime;
    }
    return null;
  }
  if (typeof rawTime !== 'string') {
    return null;
  }
  const match = rawTime.match(/(\d+)/);
  if (!match) {
    return null;
  }
  const minutes = Number.parseInt(match[1], 10);
  return Number.isInteger(minutes) && minutes >= 1 && minutes <= 1000 ? minutes : null;
}

export function parseReleaseYear(rawYear) {
  const parsed = Number.parseInt(String(rawYear ?? ''), 10);
  if (Number.isInteger(parsed) && parsed >= 1888 && parsed <= 2100) {
    return parsed;
  }
  return null;
}

function buildParsedReleaseDate(releaseYear, releaseMonth, releaseDay = null) {
  if (!Number.isInteger(releaseYear) || releaseYear < 1888 || releaseYear > 2100) {
    return null;
  }
  if (!Number.isInteger(releaseMonth) || releaseMonth < 1 || releaseMonth > 12) {
    return null;
  }
  const mm = String(releaseMonth).padStart(2, '0');
  if (Number.isInteger(releaseDay) && releaseDay >= 1 && releaseDay <= 31) {
    const dd = String(releaseDay).padStart(2, '0');
    return {
      releaseDate: `${releaseYear}-${mm}-${dd}`,
      releaseYear,
      releaseMonth,
      releaseDay,
    };
  }
  return {
    releaseDate: `${releaseYear}-${mm}`,
    releaseYear,
    releaseMonth,
    releaseDay: null,
  };
}

export function parseIsoReleaseDate(raw) {
  if (typeof raw !== 'string') {
    return null;
  }
  const trimmed = raw.trim();
  const match = trimmed.match(/^(\d{4})-(\d{2})(?:-(\d{2}))?(?:$|T|\s)/);
  if (!match) {
    return null;
  }
  const year = Number.parseInt(match[1], 10);
  const month = Number.parseInt(match[2], 10);
  const day = match[3] !== undefined ? Number.parseInt(match[3], 10) : null;
  return buildParsedReleaseDate(year, month, day);
}

export function extractDateFromVietnameseText(text) {
  if (typeof text !== 'string' || !text.trim()) {
    return null;
  }
  const clean = text.trim();

  const isoMatch = clean.match(/\b(\d{4})-(\d{1,2})-(\d{1,2})\b/);
  if (isoMatch) {
    const parsed = buildParsedReleaseDate(
      Number.parseInt(isoMatch[1], 10),
      Number.parseInt(isoMatch[2], 10),
      Number.parseInt(isoMatch[3], 10)
    );
    if (parsed) return parsed;
  }

  const dmyMatch = clean.match(/\b(\d{1,2})[/-](\d{1,2})[/-](\d{4})\b/);
  if (dmyMatch) {
    const parsed = buildParsedReleaseDate(
      Number.parseInt(dmyMatch[3], 10),
      Number.parseInt(dmyMatch[2], 10),
      Number.parseInt(dmyMatch[1], 10)
    );
    if (parsed) return parsed;
  }

  const monthYearMatch = clean.match(/tháng\s+(\d{1,2})(?:\s*[/-]\s*|\s+năm\s+)(\d{4})\b/i);
  if (monthYearMatch) {
    const parsed = buildParsedReleaseDate(
      Number.parseInt(monthYearMatch[2], 10),
      Number.parseInt(monthYearMatch[1], 10),
      null
    );
    if (parsed) return parsed;
  }

  return null;
}

export function formatReleaseLabel({ releaseYear, releaseMonth } = {}) {
  const validYear = Number.isInteger(releaseYear) && releaseYear >= 1888 && releaseYear <= 2100;
  const validMonth = Number.isInteger(releaseMonth) && releaseMonth >= 1 && releaseMonth <= 12;
  if (validYear && validMonth) {
    return `Tháng ${String(releaseMonth).padStart(2, '0')}/${releaseYear}`;
  }
  if (validYear) {
    return `Năm ${releaseYear}`;
  }
  return null;
}

export function inferTitleStatus({ rawStatus, episodeCurrent, isUpcomingHint = false } = {}) {
  const ep = typeof episodeCurrent === 'string' ? episodeCurrent.trim() : '';
  const raw = typeof rawStatus === 'string' ? rawStatus.trim() : '';

  if (isUpcomingHint || /sắp\s*chiếu|trailer/i.test(ep) || /upcoming|trailer/i.test(raw)) {
    return { status: 'upcoming', statusLabel: 'Sắp công chiếu', isUpcoming: true };
  }
  if (/completed/i.test(raw) || /hoàn\s*tất|full/i.test(ep)) {
    return { status: 'completed', statusLabel: 'Hoàn tất', isUpcoming: false };
  }
  if (/ongoing/i.test(raw) || /tập\s*\d+/i.test(ep)) {
    return { status: 'ongoing', statusLabel: 'Đang chiếu', isUpcoming: false };
  }
  return { status: null, statusLabel: null, isUpcoming: false };
}

export function parseDurationSeconds(rawTime) {
  if (typeof rawTime !== 'string') {
    return 0;
  }
  const match = rawTime.match(/(\d+)/);
  if (!match) {
    return 0;
  }
  const minutes = Number.parseInt(match[1], 10);
  return Number.isInteger(minutes) && minutes > 0 ? minutes * 60 : 0;
}

export function inferMaxResolution(quality) {
  const normalized = String(quality || '').toUpperCase();
  if (normalized.includes('4K') || normalized.includes('2160')) return '2160p';
  if (normalized.includes('FHD') || normalized.includes('1080')) return '1080p';
  if (normalized.includes('HD') || normalized.includes('720')) return '720p';
  if (normalized.includes('SD') || normalized.includes('480')) return '480p';
  return '1080p';
}

export function normalizeEpisodeKey(rawSlug, rawName, fallbackNumber) {
  const slugCandidate = String(rawSlug || '').trim().toLowerCase();
  const nameCandidate = String(rawName || '').trim().toLowerCase();
  const combined = slugCandidate || nameCandidate;

  if (combined === 'full' || combined === 'tap-full' || combined === 'tập full') {
    return { key: 'full', episodeNumber: 1 };
  }

  const slugDigits = slugCandidate.match(/(\d+)/);
  if (slugDigits) {
    const num = Math.max(1, Number.parseInt(slugDigits[1], 10));
    return { key: `ep-${num}`, episodeNumber: num };
  }

  const nameDigits = nameCandidate.match(/(\d+)/);
  if (nameDigits) {
    const num = Math.max(1, Number.parseInt(nameDigits[1], 10));
    return { key: `ep-${num}`, episodeNumber: num };
  }

  const safeSlug = slugCandidate.replace(/[^a-z0-9-]+/g, '-').replace(/^-+|-+$/g, '');
  return {
    key: safeSlug || `ep-${fallbackNumber}`,
    episodeNumber: fallbackNumber,
  };
}

export function isValidHttpUrl(value) {
  if (typeof value !== 'string') {
    return false;
  }
  const trimmed = value.trim();
  if (!/^https?:\/\//i.test(trimmed)) {
    return false;
  }
  try {
    const parsed = new URL(trimmed);
    return parsed.protocol === 'http:' || parsed.protocol === 'https:';
  } catch {
    return false;
  }
}

export function isHttpsUrl(rawUrl) {
  if (typeof rawUrl !== 'string') {
    return false;
  }
  try {
    return new URL(rawUrl.trim()).protocol === 'https:';
  } catch {
    return false;
  }
}

export function resolveHttpsImage(primary, fallback = null) {
  if (isHttpsUrl(primary)) return primary.trim();
  if (isHttpsUrl(fallback)) return fallback.trim();
  return null;
}

export function optimizeOdyseeThumbnailUrl(rawUrl, fallback = null) {
  const resolved = resolveHttpsImage(rawUrl, fallback);
  if (!resolved) {
    return null;
  }
  if (/^https:\/\/thumbs\.odycdn\.com\//i.test(resolved)) {
    return `https://thumbnails.odycdn.com/optimize/s:1280:0/quality:85/plain/${resolved}`;
  }
  return resolved;
}

export function normalizeDurationFromSeconds(rawSeconds) {
  const durationSeconds = Math.max(0, Math.round(Number(rawSeconds) || 0));
  const durationMinutes = durationSeconds > 0 ? Math.max(1, Math.round(durationSeconds / 60)) : null;
  const durationText = durationMinutes ? `${durationMinutes} phút` : null;
  return { durationSeconds, durationMinutes, durationText };
}

export function formatUnixTimestamp(secValue) {
  const sec = Number(secValue);
  if (!Number.isFinite(sec) || sec <= 0) {
    return {
      releaseYear: null,
      releaseMonth: null,
      releaseDate: null,
      modifiedAt: null,
    };
  }
  const date = new Date(sec * 1000);
  if (Number.isNaN(date.getTime())) {
    return {
      releaseYear: null,
      releaseMonth: null,
      releaseDate: null,
      modifiedAt: null,
    };
  }
  const releaseYear = date.getUTCFullYear();
  const releaseMonth = date.getUTCMonth() + 1;
  const releaseDay = date.getUTCDate();
  const mm = String(releaseMonth).padStart(2, '0');
  const dd = String(releaseDay).padStart(2, '0');
  return {
    releaseYear,
    releaseMonth,
    releaseDate: `${releaseYear}-${mm}-${dd}`,
    modifiedAt: date.toISOString(),
  };
}

export function inferQualityFromHeight(height) {
  if (height >= 2160) return '4K';
  if (height >= 1080) return 'FHD';
  if (height >= 720) return 'HD';
  if (height > 0) return 'SD';
  return 'HD';
}

export function resolutionStringFromHeight(height) {
  if (height >= 2160) return '2160p';
  if (height >= 1080) return '1080p';
  if (height >= 720) return '720p';
  if (height > 0 && height < 720) return '480p';
  return '1080p';
}

export function normalizeSearchText(text) {
  return String(text || '')
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/đ/g, 'd')
    .replace(/Đ/g, 'D')
    .toLowerCase()
    .replace(/[^\p{L}\p{N}\s]+/gu, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

export function matchesSearchKeyword(rawParts, keywordOrList) {
  const rawCandidates = Array.isArray(keywordOrList) ? keywordOrList : [keywordOrList];
  const candidates = [];
  const seen = new Set();

  for (const entry of rawCandidates) {
    const trimmed = String(entry ?? '').trim();
    if (!trimmed || seen.has(trimmed)) {
      continue;
    }
    seen.add(trimmed);
    candidates.push(trimmed);
  }

  if (candidates.length === 0) {
    return true;
  }

  const rawHaystack = (Array.isArray(rawParts) ? rawParts : [rawParts]).filter(Boolean).join(' ');
  const rawHaystackLower = rawHaystack.toLowerCase();
  const normHaystack = normalizeSearchText(rawHaystack);

  for (const q of candidates) {
    if (rawHaystackLower.includes(q.toLowerCase())) {
      return true;
    }
    const normQ = normalizeSearchText(q);
    if (normQ && normHaystack.includes(normQ)) {
      return true;
    }
    if (normQ) {
      const tokens = normQ.split(' ').filter((token) => token.length >= 2);
      if (tokens.length >= 2 && tokens.every((tok) => normHaystack.includes(tok))) {
        return true;
      }
    }
  }

  return false;
}

export async function probeDirectStreamPlayable(rawUrl, timeoutMs = 3500) {
  if (!isHttpsUrl(rawUrl)) {
    return false;
  }
  try {
    const validated = await assertSafeExternalUrl(rawUrl);
    const response = await fetch(validated.toString(), {
      method: 'GET',
      headers: { Range: 'bytes=0-0' },
      signal: AbortSignal.timeout(timeoutMs),
    });
    return response.status === 200 || response.status === 206;
  } catch {
    return false;
  }
}

export function slugifyVi(text) {
  return String(text || '')
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/đ/g, 'd')
    .replace(/Đ/g, 'D')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '');
}

export function normalizeImdbId(raw) {
  if (typeof raw !== 'string') {
    return null;
  }
  const trimmed = raw.trim();
  return /^tt\d+$/i.test(trimmed) ? trimmed.toLowerCase() : null;
}

export function normalizeTmdbId(raw) {
  if (raw === null || raw === undefined) {
    return null;
  }
  const trimmed = String(raw).trim();
  if (!trimmed || trimmed === '0' || trimmed === 'null' || trimmed === 'undefined') {
    return null;
  }
  return trimmed;
}

export async function fetchSafeJson(
  url,
  {
    cache,
    cacheKey,
    ttlMs,
    providerLabel = 'Upstream catalog',
    method = 'GET',
    body,
    headers,
    preserveLargeIds = false,
  } = {}
) {
  if (cache && cacheKey) {
    const cached = cache.get(cacheKey);
    if (cached) {
      return cached;
    }
  }

  const validatedUrl = await assertSafeExternalUrl(url);
  const resolvedMethod = body !== undefined && method === 'GET' ? 'POST' : method;
  const requestHeaders = {
    accept: 'application/json',
    ...headers,
  };
  let serializedBody;
  if (body !== undefined) {
    serializedBody = typeof body === 'string' ? body : JSON.stringify(body);
    if (!requestHeaders['content-type'] && !requestHeaders['Content-Type']) {
      requestHeaders['content-type'] = 'application/json';
    }
  }

  const response = await fetch(validatedUrl.toString(), {
    method: resolvedMethod,
    headers: requestHeaders,
    body: serializedBody,
    signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
  });

  if (response.status === 404) {
    throw new HttpError(404, `Resource not found on ${providerLabel}`);
  }
  if (!response.ok) {
    throw new HttpError(502, `${providerLabel} returned HTTP ${response.status}`, 'Bad Gateway');
  }

  const payload = preserveLargeIds
    ? JSON.parse((await response.text()).replace(/("vod_id"\s*:\s*)(\d{16,20})(?=[,\s}])/g, '$1"$2"'))
    : await response.json();
  if (cache && cacheKey && ttlMs > 0) {
    cache.set(cacheKey, payload, ttlMs);
  }
  return payload;
}

import { AsyncLocalStorage } from 'node:async_hooks';
import crypto from 'node:crypto';
import { HttpError } from '../../common/errors.js';
import { assertSafeExternalUrl } from '../../common/ssrf.js';

export const REQUEST_TIMEOUT_MS = 10000;
const CIRCUIT_FAILURE_THRESHOLD = 3;
const CIRCUIT_BASE_COOLDOWN_MS = 30 * 1000;
const CIRCUIT_MAX_COOLDOWN_MS = 5 * 60 * 1000;
const HALF_OPEN_PROBE_TIMEOUT_MS = 4000;
const MIN_EFFECTIVE_TIMEOUT_MS = 2500;
const EMA_LATENCY_ALPHA = 0.25;
const DEFAULT_PROVIDER_PRIORITY = 75;
const MAX_PROVIDER_HEALTH_ENTRIES = 512;

const providerCacheBypassStorage = new AsyncLocalStorage();
const providerCircuitContextStorage = new AsyncLocalStorage();
const providerHealthMap = new Map();
const inFlightJsonRequests = new Map();

export function runWithProviderCacheBypass(fn) {
  return providerCacheBypassStorage.run(true, fn);
}

function normalizeProviderKey(rawKey) {
  if (typeof rawKey !== 'string') return '';
  return rawKey.trim().toLowerCase();
}

function getOrCreateProviderHealth(key) {
  let entry = providerHealthMap.get(key);
  if (!entry) {
    if (providerHealthMap.size >= MAX_PROVIDER_HEALTH_ENTRIES) {
      const oldestKey = providerHealthMap.keys().next().value;
      if (oldestKey !== undefined) {
        providerHealthMap.delete(oldestKey);
      }
    }
    entry = {
      failures: 0,
      successes: 0,
      consecutiveFailures: 0,
      openCount: 0,
      openUntil: 0,
      halfOpenInFlight: false,
      emaLatencyMs: null,
      lastSuccessAt: 0,
      lastFailureAt: 0,
      lastError: null,
    };
    providerHealthMap.set(key, entry);
  }
  return entry;
}

export function isCircuitBreakerFailure(err) {
  if (!err) return true;
  if (err instanceof HttpError) {
    return err.statusCode >= 500 || err.statusCode === 408 || err.statusCode === 429;
  }
  if (typeof err.statusCode === 'number') {
    return err.statusCode >= 500 || err.statusCode === 408 || err.statusCode === 429;
  }
  return true;
}

export function recordProviderSuccess(key, latencyMs = null, now = Date.now()) {
  const normalized = normalizeProviderKey(key);
  if (!normalized) return;
  const entry = getOrCreateProviderHealth(normalized);
  entry.successes += 1;
  entry.consecutiveFailures = 0;
  entry.openCount = 0;
  entry.openUntil = 0;
  entry.halfOpenInFlight = false;
  entry.lastSuccessAt = now;
  entry.lastError = null;
  if (typeof latencyMs === 'number' && Number.isFinite(latencyMs) && latencyMs >= 0) {
    entry.emaLatencyMs =
      entry.emaLatencyMs === null
        ? latencyMs
        : entry.emaLatencyMs * (1 - EMA_LATENCY_ALPHA) + latencyMs * EMA_LATENCY_ALPHA;
  }
}

export function recordProviderFailure(key, error = null, now = Date.now()) {
  const normalized = normalizeProviderKey(key);
  if (!normalized) return;
  const entry = getOrCreateProviderHealth(normalized);
  const wasHalfOpen = entry.openUntil > 0 && now >= entry.openUntil;
  const wasAlreadyOpen = entry.openUntil > now;
  entry.failures += 1;
  entry.consecutiveFailures += 1;
  entry.lastFailureAt = now;
  entry.lastError = typeof error === 'string' ? error : error?.message || 'upstream error';
  entry.halfOpenInFlight = false;

  if (wasHalfOpen || (!wasAlreadyOpen && entry.consecutiveFailures >= CIRCUIT_FAILURE_THRESHOLD)) {
    entry.openCount += 1;
    const cooldownMs = Math.min(
      CIRCUIT_MAX_COOLDOWN_MS,
      CIRCUIT_BASE_COOLDOWN_MS * 2 ** (entry.openCount - 1)
    );
    entry.openUntil = now + cooldownMs;
  }
}

function markProviderHalfOpenProbe(key, now = Date.now()) {
  const normalized = normalizeProviderKey(key);
  if (!normalized) return false;
  const entry = providerHealthMap.get(normalized);
  if (entry && entry.openUntil > 0 && now >= entry.openUntil) {
    entry.halfOpenInFlight = true;
    return true;
  }
  return false;
}

function releaseProviderHalfOpenProbe(key) {
  const normalized = normalizeProviderKey(key);
  if (!normalized) return;
  const entry = providerHealthMap.get(normalized);
  if (entry) {
    entry.halfOpenInFlight = false;
  }
}

export function shouldSkipProvider(key, now = Date.now()) {
  const normalized = normalizeProviderKey(key);
  if (!normalized) return false;
  const entry = providerHealthMap.get(normalized);
  if (!entry) return false;
  if (entry.openUntil > now) {
    return true;
  }
  if (entry.openUntil > 0 && now >= entry.openUntil && entry.halfOpenInFlight) {
    return true;
  }
  return false;
}

export function getProviderEffectiveTimeoutMs(key, baseMs = REQUEST_TIMEOUT_MS, now = Date.now()) {
  const safeBase = Number.isFinite(baseMs) && baseMs > 0 ? Math.round(baseMs) : REQUEST_TIMEOUT_MS;
  const normalized = normalizeProviderKey(key);
  if (!normalized) return safeBase;
  const entry = providerHealthMap.get(normalized);
  if (!entry) return safeBase;

  if (entry.openUntil > 0 && now >= entry.openUntil) {
    return Math.min(safeBase, HALF_OPEN_PROBE_TIMEOUT_MS);
  }

  const floorMs = Math.min(safeBase, MIN_EFFECTIVE_TIMEOUT_MS);
  let timeout = safeBase;
  if (entry.emaLatencyMs !== null && entry.successes >= 2) {
    const adaptive = Math.round(entry.emaLatencyMs * 3 + 1500);
    timeout = Math.min(safeBase, Math.max(floorMs, adaptive));
  }
  if (entry.consecutiveFailures > 0) {
    timeout = Math.max(floorMs, Math.round(timeout * 0.75));
  }
  return timeout;
}

export function getProviderPriorityScore(key, now = Date.now()) {
  const normalized = normalizeProviderKey(key);
  if (!normalized) return DEFAULT_PROVIDER_PRIORITY;
  const entry = providerHealthMap.get(normalized);
  if (!entry) return DEFAULT_PROVIDER_PRIORITY;
  if (shouldSkipProvider(normalized, now)) {
    return 0;
  }
  const total = entry.successes + entry.failures;
  const successRate = total > 0 ? entry.successes / total : 1;
  const latencyPenalty =
    entry.emaLatencyMs !== null ? Math.min(35, (entry.emaLatencyMs / 4000) * 35) : 10;
  const failurePenalty = entry.consecutiveFailures * 15;
  const halfOpenPenalty = entry.openUntil > 0 && now >= entry.openUntil ? 25 : 0;
  const raw = successRate * 100 - latencyPenalty - failurePenalty - halfOpenPenalty;
  return Math.max(1, Math.round(raw * 10) / 10);
}

export function getProviderHealthSummary(now = Date.now()) {
  const summary = {};
  for (const [key, entry] of providerHealthMap.entries()) {
    let state = 'closed';
    if (entry.openUntil > now) {
      state = 'open';
    } else if (entry.openUntil > 0 && now >= entry.openUntil) {
      state = 'half-open';
    }
    summary[key] = {
      state,
      failures: entry.failures,
      successes: entry.successes,
      consecutiveFailures: entry.consecutiveFailures,
      openUntil: entry.openUntil > now ? entry.openUntil : 0,
      emaLatencyMs: entry.emaLatencyMs !== null ? Math.round(entry.emaLatencyMs) : null,
      priorityScore: getProviderPriorityScore(key, now),
    };
  }
  return summary;
}

export function resetProviderCircuit(providerKey = null) {
  if (providerKey === null || providerKey === undefined || providerKey === '') {
    providerHealthMap.clear();
    return;
  }
  const normalized = normalizeProviderKey(providerKey);
  if (!normalized) {
    return;
  }
  providerHealthMap.delete(normalized);
}

export function resetProviderHealthForTests() {
  resetProviderCircuit(null);
  inFlightJsonRequests.clear();
}

export async function runWithProviderCircuit(
  providerKey,
  fn,
  { fallbackValue, rethrow = true } = {}
) {
  const normalized = normalizeProviderKey(providerKey);
  if (!normalized) {
    return fn();
  }
  if (shouldSkipProvider(normalized)) {
    if (rethrow) {
      throw new HttpError(503, 'Upstream provider temporarily unavailable', 'Service Unavailable');
    }
    return fallbackValue;
  }

  let recordedByInnerFetch = false;
  const ctx = {
    providerKey: normalized,
    markRecorded() {
      recordedByInnerFetch = true;
    },
  };
  const startedAt = Date.now();
  const startedProbe = markProviderHalfOpenProbe(normalized, startedAt);

  try {
    const result = await providerCircuitContextStorage.run(ctx, fn);
    if (!recordedByInnerFetch) {
      recordProviderSuccess(normalized, Date.now() - startedAt);
    }
    return result;
  } catch (err) {
    if (!recordedByInnerFetch) {
      if (isCircuitBreakerFailure(err)) {
        recordProviderFailure(normalized, err);
      } else if (startedProbe) {
        releaseProviderHalfOpenProbe(normalized);
      }
    }
    if (rethrow) {
      throw err;
    }
    return fallbackValue;
  }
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

const CJK_TRAD_TO_SIMP_PAIRS = [
  ['龍', '龙'], ['鳳', '凤'], ['國', '国'], ['戰', '战'], ['記', '记'], ['傳', '传'],
  ['劍', '剑'], ['俠', '侠'], ['滅', '灭'], ['殺', '杀'], ['獵', '猎'], ['夢', '梦'],
  ['愛', '爱'], ['戀', '恋'], ['緣', '缘'], ['華', '华'], ['東', '东'], ['飛', '飞'],
  ['雲', '云'], ['風', '风'], ['電', '电'], ['視', '视'], ['劇', '剧'], ['戲', '戏'],
  ['畫', '画'], ['動', '动'], ['遊', '游'], ['機', '机'], ['關', '关'], ['開', '开'],
  ['門', '门'], ['問', '问'], ['間', '间'], ['時', '时'], ['實', '实'], ['體', '体'],
  ['學', '学'], ['園', '园'], ['師', '师'], ['長', '长'], ['紅', '红'], ['藍', '蓝'],
  ['綠', '绿'], ['黃', '黄'], ['銀', '银'], ['鐵', '铁'], ['鋼', '钢'], ['鏡', '镜'],
  ['鐘', '钟'], ['錄', '录'], ['錯', '错'], ['鎮', '镇'], ['離', '离'], ['難', '难'],
  ['雙', '双'], ['雜', '杂'], ['雞', '鸡'], ['靈', '灵'], ['靜', '静'], ['響', '响'],
  ['頁', '页'], ['頂', '顶'], ['項', '项'], ['順', '顺'], ['預', '预'], ['領', '领'],
  ['頭', '头'], ['題', '题'], ['顏', '颜'], ['願', '愿'], ['顛', '颠'], ['類', '类'],
  ['顧', '顾'], ['顯', '显'], ['飲', '饮'], ['飯', '饭'], ['飾', '饰'], ['館', '馆'],
  ['餘', '余'], ['馬', '马'], ['馳', '驰'], ['驅', '驱'], ['驕', '骄'], ['驚', '惊'],
  ['驗', '验'], ['騙', '骗'], ['騎', '骑'], ['髮', '发'], ['鬥', '斗'], ['鬧', '闹'],
  ['鬱', '郁'], ['魚', '鱼'], ['魯', '鲁'], ['鮮', '鲜'], ['鳥', '鸟'], ['鳴', '鸣'],
  ['鴉', '鸦'], ['鴻', '鸿'], ['鶴', '鹤'], ['鷹', '鹰'], ['鹽', '盐'], ['麗', '丽'],
  ['麥', '麦'], ['麵', '面'], ['點', '点'], ['黨', '党'], ['齊', '齐'], ['齋', '斋'],
  ['齒', '齿'], ['齡', '龄'], ['龜', '龟'], ['萬', '万'], ['與', '与'], ['專', '专'],
  ['業', '业'], ['叢', '丛'], ['絲', '丝'], ['兩', '两'], ['嚴', '严'], ['喪', '丧'],
  ['個', '个'], ['豐', '丰'], ['臨', '临'], ['為', '为'], ['舉', '举'], ['義', '义'],
  ['烏', '乌'], ['樂', '乐'], ['喬', '乔'], ['習', '习'], ['鄉', '乡'], ['書', '书'],
  ['買', '买'], ['亂', '乱'], ['爭', '争'], ['亞', '亚'], ['產', '产'], ['親', '亲'],
  ['億', '亿'], ['僅', '仅'], ['從', '从'], ['倫', '伦'], ['倉', '仓'], ['儀', '仪'],
  ['們', '们'], ['價', '价'], ['眾', '众'], ['優', '优'], ['會', '会'], ['偉', '伟'],
  ['傷', '伤'], ['偽', '伪'], ['偵', '侦'], ['側', '侧'], ['傑', '杰'], ['備', '备'],
  ['傾', '倾'], ['兒', '儿'], ['兌', '兑'], ['蘭', '兰'], ['興', '兴'], ['冊', '册'],
  ['寫', '写'], ['軍', '军'], ['農', '农'], ['決', '决'], ['況', '况'], ['凍', '冻'],
  ['淨', '净'], ['涼', '凉'], ['減', '减'], ['凱', '凯'], ['擊', '击'], ['創', '创'],
  ['劃', '划'], ['劉', '刘'], ['劑', '剂'], ['辦', '办'], ['勸', '劝'], ['務', '务'],
  ['勝', '胜'], ['勞', '劳'], ['勢', '势'], ['勳', '勋'], ['勵', '励'], ['區', '区'],
  ['醫', '医'], ['協', '协'], ['單', '单'], ['賣', '卖'], ['衛', '卫'], ['卻', '却'],
  ['廠', '厂'], ['廳', '厅'], ['歷', '历'], ['厲', '厉'], ['壓', '压'], ['厭', '厌'],
  ['參', '参'], ['發', '发'], ['變', '变'], ['敘', '叙'], ['疊', '叠'], ['葉', '叶'],
  ['號', '号'], ['嘆', '叹'], ['嗎', '吗'], ['聽', '听'], ['啟', '启'], ['吳', '吴'],
  ['員', '员'], ['啞', '哑'], ['喚', '唤'], ['喲', '哟'], ['嗆', '呛'], ['嘗', '尝'],
  ['噴', '喷'], ['嚇', '吓'], ['囉', '啰'], ['團', '团'], ['圍', '围'], ['圖', '图'],
  ['圓', '圆'], ['聖', '圣'], ['場', '场'], ['塊', '块'], ['堅', '坚'], ['壇', '坛'],
  ['壩', '坝'], ['壞', '坏'], ['壯', '壮'], ['壺', '壶'], ['壽', '寿'], ['夠', '够'],
  ['夥', '伙'], ['夾', '夹'], ['奪', '夺'], ['奮', '奋'], ['獎', '奖'], ['奧', '奥'],
  ['妝', '妆'], ['婦', '妇'], ['媽', '妈'], ['娛', '娱'], ['嬰', '婴'], ['孫', '孙'],
  ['寧', '宁'], ['寶', '宝'], ['審', '审'], ['寬', '宽'], ['寵', '宠'], ['將', '将'],
  ['尋', '寻'], ['對', '对'], ['導', '导'], ['層', '层'], ['屆', '届'], ['屬', '属'],
  ['岡', '冈'], ['島', '岛'], ['峽', '峡'], ['嵐', '岚'], ['嶺', '岭'], ['嶽', '岳'],
  ['巔', '巅'], ['幣', '币'], ['帥', '帅'], ['帳', '帐'], ['帶', '带'], ['幫', '帮'],
  ['幹', '干'], ['幾', '几'], ['廣', '广'], ['慶', '庆'], ['庫', '库'], ['應', '应'],
  ['龐', '庞'], ['廢', '废'], ['廟', '庙'], ['異', '异'], ['棄', '弃'], ['張', '张'],
  ['強', '强'], ['彈', '弹'], ['歸', '归'], ['當', '当'], ['彥', '彦'], ['後', '后'],
  ['徑', '径'], ['復', '复'], ['徵', '征'], ['徹', '彻'], ['憶', '忆'], ['憂', '忧'],
  ['態', '态'], ['懷', '怀'], ['總', '总'], ['惡', '恶'], ['惱', '恼'], ['悅', '悦'],
  ['懸', '悬'], ['悶', '闷'], ['懼', '惧'], ['慾', '欲'], ['憐', '怜'], ['憑', '凭'],
  ['憲', '宪'], ['懶', '懒'], ['戶', '户'], ['撲', '扑'], ['執', '执'], ['擴', '扩'],
  ['掃', '扫'], ['揚', '扬'], ['換', '换'], ['揮', '挥'], ['損', '损'], ['搖', '摇'],
  ['搶', '抢'], ['護', '护'], ['報', '报'], ['擔', '担'], ['據', '据'], ['擠', '挤'],
  ['擬', '拟'], ['攏', '拢'], ['攔', '拦'], ['擇', '择'], ['擋', '挡'], ['擺', '摆'],
  ['擾', '扰'], ['攝', '摄'], ['攤', '摊'], ['攪', '搅'], ['攬', '揽'], ['敵', '敌'],
  ['數', '数'], ['斂', '敛'], ['斷', '断'], ['無', '无'], ['晉', '晋'], ['晝', '昼'],
  ['暈', '晕'], ['暢', '畅'], ['暫', '暂'], ['曆', '历'], ['曉', '晓'], ['曖', '暧'],
  ['曠', '旷'], ['曬', '晒'], ['朧', '胧'], ['術', '术'], ['權', '权'], ['條', '条'],
  ['來', '来'], ['楊', '杨'], ['極', '极'], ['構', '构'], ['槍', '枪'], ['楓', '枫'],
  ['榮', '荣'], ['樓', '楼'], ['標', '标'], ['樞', '枢'], ['樣', '样'], ['樹', '树'],
  ['橋', '桥'], ['橫', '横'], ['檔', '档'], ['檢', '检'], ['櫻', '樱'], ['欄', '栏'],
  ['歡', '欢'], ['歐', '欧'], ['歲', '岁'], ['殘', '残'], ['殞', '陨'], ['殼', '壳'],
  ['毀', '毁'], ['氣', '气'], ['漢', '汉'], ['沒', '没'], ['沖', '冲'], ['淚', '泪'],
  ['澤', '泽'], ['潔', '洁'], ['淺', '浅'], ['漿', '浆'], ['澆', '浇'], ['濁', '浊'],
  ['測', '测'], ['濟', '济'], ['瀏', '浏'], ['渾', '浑'], ['濃', '浓'], ['湧', '涌'],
  ['湯', '汤'], ['準', '准'], ['溝', '沟'], ['溫', '温'], ['滄', '沧'], ['漁', '渔'],
  ['滲', '渗'], ['滿', '满'], ['漲', '涨'], ['漸', '渐'], ['潛', '潜'], ['潤', '润'],
  ['澀', '涩'], ['濤', '涛'], ['濫', '滥'], ['濱', '滨'], ['貓', '猫'], ['獻', '献'],
  ['獸', '兽'], ['獨', '独'], ['獲', '获'], ['獄', '狱'], ['獅', '狮'], ['環', '环'],
  ['現', '现'], ['瑪', '玛'], ['瑤', '瑶'], ['璽', '玺'], ['瓊', '琼'], ['瘋', '疯'],
  ['癡', '痴'], ['療', '疗'], ['監', '监'], ['盤', '盘'], ['盧', '卢'], ['盡', '尽'],
  ['睜', '睁'], ['瞞', '瞒'], ['瞭', '了'], ['矚', '瞩'], ['矯', '矫'], ['確', '确'],
  ['碼', '码'], ['礦', '矿'], ['礎', '础'], ['礫', '砾'], ['禍', '祸'], ['禪', '禅'],
  ['禮', '礼'], ['稱', '称'], ['種', '种'], ['積', '积'], ['穩', '稳'], ['窮', '穷'],
  ['窺', '窥'], ['竄', '窜'], ['競', '竞'], ['筆', '笔'], ['節', '节'], ['範', '范'],
  ['築', '筑'], ['簡', '简'], ['簽', '签'], ['籌', '筹'], ['籃', '篮'], ['籠', '笼'],
  ['粵', '粤'], ['約', '约'], ['級', '级'], ['紀', '纪'], ['紙', '纸'], ['紛', '纷'],
  ['細', '细'], ['紳', '绅'], ['紹', '绍'], ['終', '终'], ['組', '组'], ['結', '结'],
  ['絕', '绝'], ['絞', '绞'], ['統', '统'], ['經', '经'], ['綜', '综'], ['維', '维'],
  ['綱', '纲'], ['網', '网'], ['緊', '紧'], ['緒', '绪'], ['線', '线'], ['編', '编'],
  ['緩', '缓'], ['緬', '缅'], ['緯', '纬'], ['練', '练'], ['縛', '缚'], ['縣', '县'],
  ['縫', '缝'], ['縮', '缩'], ['縱', '纵'], ['績', '绩'], ['織', '织'], ['繞', '绕'],
  ['繪', '绘'], ['繩', '绳'], ['繫', '系'], ['繼', '继'], ['續', '续'], ['纏', '缠'],
  ['罰', '罚'], ['羅', '罗'], ['聞', '闻'], ['聯', '联'], ['聰', '聪'], ['聲', '声'],
  ['職', '职'], ['肅', '肃'], ['脈', '脉'], ['脫', '脱'], ['脹', '胀'], ['腎', '肾'],
  ['腦', '脑'], ['腳', '脚'], ['腸', '肠'], ['膚', '肤'], ['膠', '胶'], ['膩', '腻'],
  ['膽', '胆'], ['臉', '脸'], ['臘', '腊'], ['臟', '脏'], ['臺', '台'], ['舊', '旧'],
  ['艦', '舰'], ['艙', '舱'], ['艱', '艰'], ['艷', '艳'], ['藝', '艺'], ['莊', '庄'],
  ['萊', '莱'], ['蔥', '葱'], ['蔣', '蒋'], ['蒼', '苍'], ['蓋', '盖'], ['蓮', '莲'],
  ['薩', '萨'], ['藥', '药'], ['蘇', '苏'], ['處', '处'], ['虛', '虚'], ['虧', '亏'],
  ['蟲', '虫'], ['蟻', '蚁'], ['蠅', '蝇'], ['蠱', '蛊'], ['蠻', '蛮'], ['衝', '冲'],
  ['補', '补'], ['裝', '装'], ['裡', '里'], ['製', '制'], ['複', '复'], ['褲', '裤'],
  ['襲', '袭'], ['見', '见'], ['規', '规'], ['覺', '觉'], ['覽', '览'], ['觀', '观'],
  ['觸', '触'], ['訂', '订'], ['計', '计'], ['訊', '讯'], ['討', '讨'], ['訓', '训'],
  ['託', '托'], ['訪', '访'], ['設', '设'], ['許', '许'], ['訴', '诉'], ['診', '诊'],
  ['註', '注'], ['證', '证'], ['評', '评'], ['詛', '诅'], ['詞', '词'], ['詠', '咏'],
  ['詢', '询'], ['試', '试'], ['詩', '诗'], ['話', '话'], ['該', '该'], ['詳', '详'],
  ['誇', '夸'], ['認', '认'], ['誕', '诞'], ['誘', '诱'], ['語', '语'], ['誠', '诚'],
  ['誤', '误'], ['說', '说'], ['誰', '谁'], ['課', '课'], ['誼', '谊'], ['調', '调'],
  ['談', '谈'], ['請', '请'], ['論', '论'], ['諦', '谛'], ['諧', '谐'], ['謀', '谋'],
  ['謂', '谓'], ['謊', '谎'], ['謎', '谜'], ['謝', '谢'], ['謠', '谣'], ['謙', '谦'],
  ['講', '讲'], ['識', '识'], ['譜', '谱'], ['譯', '译'], ['議', '议'], ['譽', '誉'],
  ['讀', '读'], ['讓', '让'], ['讚', '赞'], ['負', '负'], ['財', '财'], ['貢', '贡'],
  ['貧', '贫'], ['貨', '货'], ['販', '贩'], ['貪', '贪'], ['貫', '贯'], ['責', '责'],
  ['貴', '贵'], ['貸', '贷'], ['費', '费'], ['貼', '贴'], ['貿', '贸'], ['賀', '贺'],
  ['賄', '贿'], ['資', '资'], ['賈', '贾'], ['賊', '贼'], ['賓', '宾'], ['賜', '赐'],
  ['賞', '赏'], ['賠', '赔'], ['賢', '贤'], ['賦', '赋'], ['質', '质'], ['賬', '账'],
  ['賭', '赌'], ['賴', '赖'], ['賺', '赚'], ['購', '购'], ['賽', '赛'], ['贊', '赞'],
  ['贈', '赠'], ['贏', '赢'], ['贖', '赎'], ['趙', '赵'], ['趕', '赶'], ['趨', '趋'],
  ['躍', '跃'], ['軌', '轨'], ['軒', '轩'], ['軟', '软'], ['較', '较'], ['載', '载'],
  ['輔', '辅'], ['輕', '轻'], ['輛', '辆'], ['輝', '辉'], ['輩', '辈'], ['輪', '轮'],
  ['輯', '辑'], ['輸', '输'], ['轉', '转'], ['轟', '轰'], ['辭', '辞'], ['辯', '辩'],
  ['過', '过'], ['運', '运'], ['違', '违'], ['遙', '遥'], ['遠', '远'], ['適', '适'],
  ['遲', '迟'], ['遷', '迁'], ['選', '选'], ['遺', '遗'], ['邁', '迈'], ['還', '还'],
  ['邊', '边'], ['邏', '逻'], ['鄧', '邓'], ['鄭', '郑'], ['鄰', '邻'], ['釋', '释'],
  ['鑑', '鉴'], ['鑒', '鉴'], ['針', '针'], ['釣', '钓'], ['鈴', '铃'], ['銅', '铜'],
  ['銘', '铭'], ['銳', '锐'], ['銷', '销'], ['鋒', '锋'], ['錦', '锦'], ['錢', '钱'],
  ['錫', '锡'], ['鍵', '键'], ['鍾', '钟'], ['鏈', '链'], ['鑄', '铸'], ['鑽', '钻'],
  ['閃', '闪'], ['閉', '闭'], ['閒', '闲'], ['閣', '阁'], ['閱', '阅'], ['闇', '暗'],
  ['闊', '阔'], ['闖', '闯'], ['隊', '队'], ['階', '阶'], ['陽', '阳'], ['陰', '阴'],
  ['陳', '陈'], ['陸', '陆'], ['際', '际'], ['險', '险'], ['隱', '隐'], ['韓', '韩'],
  ['韻', '韵'], ['須', '须'], ['頑', '顽'], ['頓', '顿'], ['頻', '频'], ['顆', '颗'],
  ['額', '额'], ['飽', '饱'], ['餅', '饼'], ['養', '养'], ['餓', '饿'], ['駁', '驳'],
  ['駐', '驻'], ['駕', '驾'], ['駝', '驼'], ['駛', '驶'], ['騷', '骚'], ['驟', '骤'],
  ['鴨', '鸭'], ['進', '进'], ['滸', '浒'], ['盜', '盗'],
];

const CJK_TRAD_TO_SIMP_MAP = new Map(CJK_TRAD_TO_SIMP_PAIRS);

export function foldCjkVariants(text) {
  const str = String(text || '');
  if (!str) return '';
  let out = '';
  let changed = false;
  for (const ch of str) {
    const mapped = CJK_TRAD_TO_SIMP_MAP.get(ch);
    if (mapped !== undefined) {
      out += mapped;
      changed = true;
    } else {
      out += ch;
    }
  }
  return changed ? out : str;
}

export function normalizeSearchText(text) {
  return foldCjkVariants(String(text || ''))
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/đ/g, 'd')
    .replace(/Đ/g, 'D')
    .toLowerCase()
    .replace(/[^\p{L}\p{N}\s]+/gu, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

export function damerauLevenshteinBounded(a, b, maxDist) {
  const s1 = String(a || '');
  const s2 = String(b || '');
  const limit = Number.isInteger(maxDist) && maxDist >= 0 ? maxDist : 0;
  if (s1 === s2) return 0;
  const len1 = s1.length;
  const len2 = s2.length;
  if (Math.abs(len1 - len2) > limit) return limit + 1;
  if (len1 === 0) return len2 <= limit ? len2 : limit + 1;
  if (len2 === 0) return len1 <= limit ? len1 : limit + 1;

  let prevPrev = new Array(len2 + 1);
  let prev = new Array(len2 + 1);
  let curr = new Array(len2 + 1);

  for (let j = 0; j <= len2; j += 1) {
    prev[j] = j;
  }

  for (let i = 1; i <= len1; i += 1) {
    curr[0] = i;
    let rowMin = i;
    const ch1 = s1[i - 1];
    for (let j = 1; j <= len2; j += 1) {
      const ch2 = s2[j - 1];
      const cost = ch1 === ch2 ? 0 : 1;
      let val = Math.min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost);
      if (i > 1 && j > 1 && ch1 === s2[j - 2] && s1[i - 2] === ch2) {
        const transpose = prevPrev[j - 2] + 1;
        if (transpose < val) val = transpose;
      }
      curr[j] = val;
      if (val < rowMin) rowMin = val;
    }
    if (rowMin > limit) {
      return limit + 1;
    }
    const tmp = prevPrev;
    prevPrev = prev;
    prev = curr;
    curr = tmp;
  }

  return prev[len2] <= limit ? prev[len2] : limit + 1;
}

export function getFuzzyTokenMaxDistance(tokenLength) {
  if (tokenLength >= 7) return 2;
  if (tokenLength >= 4) return 1;
  return 0;
}

export function matchTokenFuzzy(queryToken, haystackTokens, normHaystack = '') {
  if (!queryToken) return { matched: false, exact: false, distance: Infinity };
  if (normHaystack && normHaystack.includes(queryToken)) {
    return { matched: true, exact: true, distance: 0 };
  }
  const maxDist = getFuzzyTokenMaxDistance(queryToken.length);
  if (maxDist <= 0 || !Array.isArray(haystackTokens) || haystackTokens.length === 0) {
    return { matched: false, exact: false, distance: Infinity };
  }

  let bestDist = maxDist + 1;
  for (const hTok of haystackTokens) {
    if (!hTok) continue;
    if (hTok.includes(queryToken)) {
      return { matched: true, exact: true, distance: 0 };
    }
    if (Math.abs(hTok.length - queryToken.length) <= maxDist) {
      const dist = damerauLevenshteinBounded(queryToken, hTok, maxDist);
      if (dist < bestDist) {
        bestDist = dist;
        if (bestDist === 1) break;
      }
    }
    if (hTok.length > queryToken.length && queryToken.length >= 5 && queryToken[0] === hTok[0]) {
      const prefixMaxLen = Math.min(hTok.length, queryToken.length + 1);
      const prefixDist = damerauLevenshteinBounded(queryToken, hTok.slice(0, prefixMaxLen), 1);
      if (prefixDist < bestDist) {
        bestDist = prefixDist;
        if (bestDist === 1) break;
      }
    }
  }

  return bestDist <= maxDist
    ? { matched: true, exact: false, distance: bestDist }
    : { matched: false, exact: false, distance: Infinity };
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
  const haystackTokens = normHaystack ? normHaystack.split(' ').filter(Boolean) : [];

  for (const q of candidates) {
    if (rawHaystackLower.includes(q.toLowerCase())) {
      return true;
    }
    const normQ = normalizeSearchText(q);
    if (!normQ) continue;
    if (normHaystack.includes(normQ)) {
      return true;
    }
    const allTokens = normQ.split(' ').filter(Boolean);
    if (allTokens.length === 0) continue;
    if (allTokens.length === 1) {
      if (allTokens[0].length < 2) continue;
      const singleRes = matchTokenFuzzy(allTokens[0], haystackTokens, normHaystack);
      if (singleRes.matched) {
        return true;
      }
      continue;
    }
    const meaningfulTokens = allTokens.filter((token) => token.length >= 2);
    if (meaningfulTokens.length === 0) continue;
    if (
      allTokens.every((tok) =>
        tok.length < 2
          ? haystackTokens.includes(tok)
          : matchTokenFuzzy(tok, haystackTokens, normHaystack).matched
      )
    ) {
      return true;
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

function inferProviderKey(providerKey, validatedUrl, providerLabel, cacheKey) {
  const explicit = normalizeProviderKey(providerKey);
  if (explicit) return explicit;
  const activeCtx = providerCircuitContextStorage.getStore();
  if (activeCtx?.providerKey) return activeCtx.providerKey;
  if (typeof cacheKey === 'string' && cacheKey.includes(':')) {
    const prefix = normalizeProviderKey(cacheKey.split(':')[0]);
    if (prefix && /^[a-z0-9_-]{2,32}$/.test(prefix)) {
      return prefix;
    }
  }
  if (validatedUrl?.hostname) {
    return normalizeProviderKey(validatedUrl.hostname);
  }
  return normalizeProviderKey(providerLabel) || 'upstream';
}

export async function fetchWithTimeout(
  url,
  {
    providerKey,
    providerLabel = 'Upstream catalog',
    cacheKey,
    method = 'GET',
    body,
    headers,
    timeoutMs = REQUEST_TIMEOUT_MS,
  } = {}
) {
  const validatedUrl = await assertSafeExternalUrl(url);
  const activeCtx = providerCircuitContextStorage.getStore();
  const resolvedKey = inferProviderKey(providerKey, validatedUrl, providerLabel, cacheKey);

  if (shouldSkipProvider(resolvedKey)) {
    throw new HttpError(
      503,
      `${providerLabel} temporarily unavailable`,
      'Service Unavailable'
    );
  }

  const effectiveTimeoutMs = getProviderEffectiveTimeoutMs(resolvedKey, timeoutMs);
  const startedAt = Date.now();
  const startedProbe = markProviderHalfOpenProbe(resolvedKey, startedAt);

  let response;
  try {
    response = await fetch(validatedUrl.toString(), {
      method,
      headers,
      body,
      signal: AbortSignal.timeout(effectiveTimeoutMs),
    });
  } catch (err) {
    recordProviderFailure(resolvedKey, err);
    if (activeCtx && activeCtx.providerKey === resolvedKey) {
      activeCtx.markRecorded();
    }
    throw err;
  }

  const elapsedMs = Date.now() - startedAt;
  if (response.status >= 500 || response.status === 408 || response.status === 429) {
    recordProviderFailure(resolvedKey, `HTTP ${response.status}`);
    if (activeCtx && activeCtx.providerKey === resolvedKey) {
      activeCtx.markRecorded();
    }
  } else if (response.ok) {
    recordProviderSuccess(resolvedKey, elapsedMs);
    if (activeCtx && activeCtx.providerKey === resolvedKey) {
      activeCtx.markRecorded();
    }
  } else if (startedProbe) {
    releaseProviderHalfOpenProbe(resolvedKey);
  }

  return response;
}

export async function fetchJsonWithTimeout(
  url,
  {
    cache,
    cacheKey,
    ttlMs,
    providerKey,
    providerLabel = 'Upstream catalog',
    method = 'GET',
    body,
    headers,
    timeoutMs = REQUEST_TIMEOUT_MS,
    preserveLargeIds = false,
  } = {}
) {
  if (cache && cacheKey) {
    const cached = cache.get(cacheKey);
    if (cached) {
      return cached;
    }
  }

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

  const isCacheBypass = providerCacheBypassStorage.getStore() === true;
  const hasSensitiveHeaders = Boolean(
    headers &&
      Object.keys(headers).some((key) => {
        const lower = key.toLowerCase();
        return lower === 'authorization' || lower === 'cookie' || lower === 'x-api-key';
      })
  );
  const canCoalesce =
    !isCacheBypass &&
    resolvedMethod.toUpperCase() === 'GET' &&
    body === undefined &&
    !hasSensitiveHeaders;
  const singleflightKey = canCoalesce
    ? `${preserveLargeIds ? 'lid:' : ''}${cacheKey || String(url)}`
    : null;

  if (singleflightKey && inFlightJsonRequests.has(singleflightKey)) {
    return inFlightJsonRequests.get(singleflightKey);
  }

  let promise;
  const executeFetch = async () => {
    try {
      const response = await fetchWithTimeout(url, {
        providerKey,
        providerLabel,
        cacheKey,
        method: resolvedMethod,
        headers: requestHeaders,
        body: serializedBody,
        timeoutMs,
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
    } finally {
      if (singleflightKey && inFlightJsonRequests.get(singleflightKey) === promise) {
        inFlightJsonRequests.delete(singleflightKey);
      }
    }
  };

  promise = executeFetch();
  if (singleflightKey) {
    inFlightJsonRequests.set(singleflightKey, promise);
  }
  return promise;
}

export async function fetchSafeJson(url, options = {}) {
  return fetchJsonWithTimeout(url, options);
}

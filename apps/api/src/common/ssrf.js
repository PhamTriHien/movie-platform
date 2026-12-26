import dns from 'node:dns/promises';
import net from 'node:net';
import { HttpError } from './errors.js';

const BLOCKED_HOSTNAMES = new Set([
  'localhost',
  'localhost.localdomain',
  'ip6-localhost',
  'ip6-loopback',
  'metadata.google.internal',
  'metadata.goog',
]);

const SAFE_DNS_CACHE_TTL_MS = 60 * 1000;
const SAFE_DNS_CACHE_MAX_ENTRIES = 500;
const safeDnsCache = new Map();
let cachedLookupRef = dns.lookup;

export function clearSsrfDnsCache() {
  safeDnsCache.clear();
  cachedLookupRef = dns.lookup;
}

function ipv4ToInt(ip) {
  const parts = ip.split('.').map(Number);
  return (
    ((parts[0] << 24) >>> 0) +
    ((parts[1] << 16) >>> 0) +
    ((parts[2] << 8) >>> 0) +
    (parts[3] >>> 0)
  );
}

function inCidr4(ipInt, network, prefix) {
  const netInt = ipv4ToInt(network);
  const mask = prefix === 0 ? 0 : (0xffffffff << (32 - prefix)) >>> 0;
  return (ipInt & mask) === (netInt & mask);
}

export function isBlockedIpv4(ip) {
  if (net.isIPv4(ip) === false) {
    return true;
  }
  const n = ipv4ToInt(ip);
  return (
    inCidr4(n, '0.0.0.0', 8) ||
    inCidr4(n, '10.0.0.0', 8) ||
    inCidr4(n, '100.64.0.0', 10) ||
    inCidr4(n, '127.0.0.0', 8) ||
    inCidr4(n, '169.254.0.0', 16) ||
    inCidr4(n, '172.16.0.0', 12) ||
    inCidr4(n, '192.0.0.0', 24) ||
    inCidr4(n, '192.0.2.0', 24) ||
    inCidr4(n, '192.168.0.0', 16) ||
    inCidr4(n, '198.18.0.0', 15) ||
    inCidr4(n, '198.51.100.0', 24) ||
    inCidr4(n, '203.0.113.0', 24) ||
    inCidr4(n, '224.0.0.0', 4) ||
    inCidr4(n, '240.0.0.0', 4)
  );
}

function expandIpv6(ip) {
  const zoneIdx = ip.indexOf('%');
  const clean = zoneIdx >= 0 ? ip.slice(0, zoneIdx) : ip;
  const halves = clean.split('::');
  if (halves.length > 2) {
    return null;
  }

  const parseSide = (side) => {
    if (!side) return [];
    const tokens = side.split(':');
    const out = [];
    for (const token of tokens) {
      if (token.includes('.')) {
        if (!net.isIPv4(token)) return null;
        const [a, b, c, d] = token.split('.').map(Number);
        out.push((a << 8) | b, (c << 8) | d);
      } else {
        if (!/^[0-9a-fA-F]{1,4}$/.test(token)) return null;
        out.push(Number.parseInt(token, 16));
      }
    }
    return out;
  };

  const left = parseSide(halves[0]);
  if (!left) return null;
  if (halves.length === 1) {
    return left.length === 8 ? left : null;
  }

  const right = parseSide(halves[1]);
  if (!right) return null;
  const missing = 8 - left.length - right.length;
  if (missing < 0) return null;
  return [...left, ...new Array(missing).fill(0), ...right];
}

export function isBlockedIpv6(ip) {
  const groups = expandIpv6(ip);
  if (!groups) return true;

  const isUnspecified = groups.every((g) => g === 0);
  if (isUnspecified) return true;

  const isLoopback = groups.slice(0, 7).every((g) => g === 0) && groups[7] === 1;
  if (isLoopback) return true;

  const isV4Mapped =
    groups.slice(0, 5).every((g) => g === 0) &&
    (groups[5] === 0xffff || groups[5] === 0);
  if (isV4Mapped) {
    const a = (groups[6] >> 8) & 0xff;
    const b = groups[6] & 0xff;
    const c = (groups[7] >> 8) & 0xff;
    const d = groups[7] & 0xff;
    return isBlockedIpv4(`${a}.${b}.${c}.${d}`);
  }

  // NAT64 well-known (64:ff9b::/96) and local-use (64:ff9b:1::/48)
  if (groups[0] === 0x0064 && groups[1] === 0xff9b) {
    const isWellKnownNat64 =
      groups[2] === 0 && groups[3] === 0 && groups[4] === 0 && groups[5] === 0;
    const isLocalUseNat64 = groups[2] === 0x0001;
    if (isWellKnownNat64 || isLocalUseNat64) return true;
  }

  // 6to4 (2002::/16) and Teredo (2001:0000::/32)
  if (groups[0] === 0x2002) return true;
  if (groups[0] === 0x2001 && groups[1] === 0x0000) return true;

  const first = groups[0];
  if ((first & 0xfe00) === 0xfc00) return true;
  if ((first & 0xffc0) === 0xfe80) return true;
  if ((first & 0xffc0) === 0xfec0) return true;
  if ((first & 0xff00) === 0xff00) return true;
  if (first === 0x0100 && groups[1] === 0 && groups[2] === 0 && groups[3] === 0) return true;

  return false;
}

export function isBlockedIp(address) {
  const ipType = net.isIP(address);
  if (ipType === 4) return isBlockedIpv4(address);
  if (ipType === 6) return isBlockedIpv6(address);
  return true;
}

export async function assertSafeExternalUrl(rawUrl) {
  let parsed;
  try {
    parsed = new URL(rawUrl);
  } catch {
    throw new HttpError(400, 'Invalid external URL');
  }

  if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
    throw new HttpError(400, 'Only HTTP and HTTPS protocols are permitted');
  }

  if (parsed.username || parsed.password) {
    throw new HttpError(400, 'Credentials in URL are not permitted');
  }

  const hostname = parsed.hostname.replace(/^\[|\]$/g, '').toLowerCase();
  if (
    !hostname ||
    BLOCKED_HOSTNAMES.has(hostname) ||
    hostname.endsWith('.localhost') ||
    hostname.endsWith('.local') ||
    hostname.endsWith('.internal')
  ) {
    throw new HttpError(403, 'Target host is not permitted');
  }

  if (net.isIP(hostname) !== 0) {
    if (isBlockedIp(hostname)) {
      throw new HttpError(403, 'Target IP address is not permitted');
    }
    return parsed;
  }

  if (dns.lookup !== cachedLookupRef) {
    safeDnsCache.clear();
    cachedLookupRef = dns.lookup;
  }

  const now = Date.now();
  const cachedDns = safeDnsCache.get(hostname);
  if (cachedDns && cachedDns.expiresAt > now) {
    safeDnsCache.delete(hostname);
    safeDnsCache.set(hostname, cachedDns);
    return parsed;
  }
  if (cachedDns) {
    safeDnsCache.delete(hostname);
  }

  let resolved;
  try {
    resolved = await dns.lookup(hostname, { all: true, verbatim: true });
  } catch {
    throw new HttpError(400, 'Unable to resolve target host');
  }

  if (!Array.isArray(resolved) || resolved.length === 0) {
    throw new HttpError(400, 'Unable to resolve target host');
  }

  for (const record of resolved) {
    if (isBlockedIp(record.address)) {
      throw new HttpError(403, 'Resolved IP address is not permitted');
    }
  }

  if (safeDnsCache.size >= SAFE_DNS_CACHE_MAX_ENTRIES) {
    const oldestKey = safeDnsCache.keys().next().value;
    if (oldestKey !== undefined) {
      safeDnsCache.delete(oldestKey);
    }
  }
  safeDnsCache.set(hostname, { expiresAt: Date.now() + SAFE_DNS_CACHE_TTL_MS });

  return parsed;
}

const REDIRECT_STATUS_CODES = new Set([301, 302, 303, 307, 308]);
const SENSITIVE_REDIRECT_HEADERS = new Set(['authorization', 'cookie', 'proxy-authorization']);
const BODY_HEADERS = new Set(['content-length', 'content-type']);

function cloneHeadersEntries(headers) {
  if (!headers) return null;
  if (headers instanceof Headers) {
    return Array.from(headers.entries());
  }
  if (Array.isArray(headers)) {
    return headers.map(([k, v]) => [String(k), String(v)]);
  }
  if (typeof headers === 'object') {
    return Object.entries(headers)
      .filter(([, v]) => v !== undefined)
      .map(([k, v]) => [String(k), String(v)]);
  }
  return null;
}

function filterHeaderEntries(entries, blockedLowerSet) {
  if (!entries) return null;
  return entries.filter(([k]) => !blockedLowerSet.has(k.toLowerCase()));
}

function entriesToHeadersObject(entries) {
  if (!entries) return undefined;
  const obj = {};
  for (const [k, v] of entries) {
    obj[k] = v;
  }
  return obj;
}

function buildEffectiveSignal(timeoutMs, signal) {
  const hasTimeout = Number.isFinite(timeoutMs) && timeoutMs > 0;
  if (hasTimeout && signal) {
    return AbortSignal.any([signal, AbortSignal.timeout(timeoutMs)]);
  }
  if (hasTimeout) {
    return AbortSignal.timeout(timeoutMs);
  }
  return signal;
}

export async function fetchWithSafeRedirects(rawUrl, options = {}) {
  const {
    maxRedirects = 5,
    timeoutMs,
    signal,
    headers,
    method = 'GET',
    body,
    fetchImpl = null,
  } = options;

  const safeMaxRedirects =
    Number.isInteger(maxRedirects) && maxRedirects >= 0 ? maxRedirects : 5;
  const effectiveSignal = buildEffectiveSignal(timeoutMs, signal);
  const fetchFn = typeof fetchImpl === 'function' ? fetchImpl : globalThis.fetch;

  let currentUrl = String(rawUrl);
  let currentMethod = String(method || 'GET').toUpperCase();
  let currentBody = body;
  let currentHeaderEntries = cloneHeadersEntries(headers);

  for (let hop = 0; hop <= safeMaxRedirects; hop += 1) {
    const validated = await assertSafeExternalUrl(currentUrl);
    const fetchInit = {
      method: currentMethod,
      redirect: 'manual',
    };
    const resolvedHeaders = entriesToHeadersObject(currentHeaderEntries);
    if (resolvedHeaders !== undefined) {
      fetchInit.headers = resolvedHeaders;
    }
    if (currentBody !== undefined) {
      fetchInit.body = currentBody;
    }
    if (effectiveSignal !== undefined) {
      fetchInit.signal = effectiveSignal;
    }

    const response = await fetchFn(validated.toString(), fetchInit);
    const location = response.headers?.get?.('location');
    if (REDIRECT_STATUS_CODES.has(response.status) && location) {
      response.body?.cancel?.().catch(() => {});
      if (hop >= safeMaxRedirects) {
        throw new HttpError(502, 'Too many redirects', 'Bad Gateway');
      }
      let nextUrl;
      try {
        nextUrl = new URL(location, validated.toString());
      } catch {
        throw new HttpError(502, 'Invalid redirect location', 'Bad Gateway');
      }
      if (nextUrl.origin !== validated.origin) {
        currentHeaderEntries = filterHeaderEntries(
          currentHeaderEntries,
          SENSITIVE_REDIRECT_HEADERS
        );
      }
      if (
        response.status === 303 ||
        ((response.status === 301 || response.status === 302) && currentMethod === 'POST')
      ) {
        currentMethod = 'GET';
        currentBody = undefined;
        currentHeaderEntries = filterHeaderEntries(currentHeaderEntries, BODY_HEADERS);
      }
      currentUrl = nextUrl.toString();
      continue;
    }

    return { response, finalUrl: validated.toString() };
  }

  throw new HttpError(502, 'Too many redirects', 'Bad Gateway');
}

export async function readBufferWithLimit(response, maxBytes) {
  if (!Number.isFinite(maxBytes) || maxBytes <= 0) {
    throw new HttpError(400, 'maxBytes must be a positive number');
  }

  const contentLengthRaw = response?.headers?.get?.('content-length');
  if (contentLengthRaw !== null && contentLengthRaw !== undefined && contentLengthRaw !== '') {
    const declaredLength = Number.parseInt(String(contentLengthRaw), 10);
    if (Number.isFinite(declaredLength) && declaredLength > maxBytes) {
      response.body?.cancel?.().catch(() => {});
      throw new HttpError(413, 'Upstream response exceeded maximum allowed size', 'Payload Too Large');
    }
  }

  if (!response?.body) {
    if (typeof response?.arrayBuffer === 'function') {
      const buf = Buffer.from(await response.arrayBuffer());
      if (buf.length > maxBytes) {
        throw new HttpError(413, 'Upstream response exceeded maximum allowed size', 'Payload Too Large');
      }
      return buf;
    }
    return Buffer.alloc(0);
  }

  const chunks = [];
  let totalBytes = 0;

  if (typeof response.body.getReader === 'function') {
    const reader = response.body.getReader();
    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        if (!value || value.byteLength === 0) continue;
        totalBytes += value.byteLength;
        if (totalBytes > maxBytes) {
          await reader.cancel().catch(() => {});
          throw new HttpError(
            413,
            'Upstream response exceeded maximum allowed size',
            'Payload Too Large'
          );
        }
        chunks.push(Buffer.from(value.buffer, value.byteOffset, value.byteLength));
      }
    } finally {
      reader.releaseLock();
    }
    return Buffer.concat(chunks, totalBytes);
  }

  for await (const rawChunk of response.body) {
    const chunk = Buffer.isBuffer(rawChunk) ? rawChunk : Buffer.from(rawChunk);
    if (chunk.length === 0) continue;
    totalBytes += chunk.length;
    if (totalBytes > maxBytes) {
      response.body?.destroy?.();
      throw new HttpError(
        413,
        'Upstream response exceeded maximum allowed size',
        'Payload Too Large'
      );
    }
    chunks.push(chunk);
  }
  return Buffer.concat(chunks, totalBytes);
}

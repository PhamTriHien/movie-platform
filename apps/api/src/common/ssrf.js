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

  const first = groups[0];
  if ((first & 0xfe00) === 0xfc00) return true;
  if ((first & 0xffc0) === 0xfe80) return true;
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

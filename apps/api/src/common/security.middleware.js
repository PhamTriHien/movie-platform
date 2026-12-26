import * as redis from '../cache/redis.js';
import { HttpError } from './errors.js';

const bucketsByLimiter = new Map();

export function resetRateLimitersForTests() {
  for (const map of bucketsByLimiter.values()) {
    map.clear();
  }
}

export function securityHeadersMiddleware(req, res, next) {
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.setHeader('X-Frame-Options', 'SAMEORIGIN');
  res.setHeader('Referrer-Policy', 'strict-origin-when-cross-origin');
  res.setHeader('Permissions-Policy', 'camera=(), microphone=(), geolocation=()');

  if (req.secure || req.get('x-forwarded-proto') === 'https') {
    res.setHeader('Strict-Transport-Security', 'max-age=31536000; includeSubDomains');
  }

  if (req.path.startsWith('/docs')) {
    res.setHeader(
      'Content-Security-Policy',
      "default-src 'self' 'unsafe-inline' data:; img-src 'self' data: https:;"
    );
  } else if (req.path.startsWith('/v1/auth/oauth/callback/')) {
    res.setHeader(
      'Content-Security-Policy',
      "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; frame-ancestors 'none';"
    );
  } else {
    res.setHeader(
      'Content-Security-Policy',
      "default-src 'none'; frame-ancestors 'self';"
    );
  }

  next();
}

export function requireAdmin(req, _res, next) {
  if (!req.user?.id) {
    return next(new HttpError(401, 'Authentication required', 'Unauthorized'));
  }
  if (req.user.role !== 'admin') {
    return next(new HttpError(403, 'Admin role required', 'Forbidden'));
  }
  return next();
}

export function createRateLimitActorMiddleware(optionalAuthFn, { skip = null } = {}) {
  return async function rateLimitActorMiddleware(req, res, next) {
    if (req.user?.id) {
      return next();
    }
    if (typeof skip === 'function' && skip(req)) {
      return next();
    }
    const authHeader = req.headers?.authorization;
    const hasBearer =
      typeof authHeader === 'string' && authHeader.toLowerCase().startsWith('bearer ') && authHeader.slice(7).trim().length > 0;
    const hasCookie =
      typeof req.cookies?.movie_access_token === 'string' && req.cookies.movie_access_token.trim().length > 0;
    if (!hasBearer && !hasCookie) {
      return next();
    }
    try {
      await new Promise((resolve) => {
        Promise.resolve(optionalAuthFn(req, res, () => resolve())).catch(() => resolve());
      });
    } catch {
      // Fall back to IP rate limiting when auth backend is unavailable or token is invalid
    }
    return next();
  };
}

export function defaultKeyGenerator(req) {
  if (req.user?.id) {
    return `u:${req.user.id}`;
  }
  return `ip:${req.ip || req.socket?.remoteAddress || 'unknown'}`;
}

function sendRateLimitExceeded(res, retryAfterSec) {
  res.setHeader('Retry-After', String(retryAfterSec));
  return res.status(429).json({
    statusCode: 429,
    code: 'RATE_LIMITED',
    message: 'Too many requests. Please slow down and try again shortly.',
    error: 'Too Many Requests',
  });
}

function applyRateLimitOutcome(res, next, { count, ttlMs, max }) {
  const remaining = Math.max(0, max - count);
  const retryAfterSec = Math.max(1, Math.ceil(ttlMs / 1000));
  res.setHeader('RateLimit-Limit', String(max));
  res.setHeader('RateLimit-Remaining', String(remaining));
  res.setHeader('RateLimit-Reset', String(retryAfterSec));
  if (count > max) {
    return sendRateLimitExceeded(res, retryAfterSec);
  }
  return next();
}

const DEFAULT_MAX_LOCAL_ENTRIES = 10_000;

export function createRateLimiter({
  windowMs = 60_000,
  max = 60,
  keyPrefix = 'global',
  keyGenerator = defaultKeyGenerator,
  skip = null,
  maxEntries = DEFAULT_MAX_LOCAL_ENTRIES,
} = {}) {
  const store = new Map();
  const cap =
    Number.isInteger(maxEntries) && maxEntries > 0 ? maxEntries : DEFAULT_MAX_LOCAL_ENTRIES;
  bucketsByLimiter.set(keyPrefix, store);

  function applyLocalLimit(rawKey, res, next) {
    const now = Date.now();
    let entry = store.get(rawKey);
    if (entry) {
      store.delete(rawKey);
      if (entry.resetAt <= now) {
        entry = { count: 0, resetAt: now + windowMs };
      }
      store.set(rawKey, entry);
    } else {
      let pruned = 0;
      while (store.size >= cap && pruned < 32) {
        const oldestKey = store.keys().next().value;
        if (oldestKey === undefined) break;
        const oldestEntry = store.get(oldestKey);
        store.delete(oldestKey);
        pruned += 1;
        if (!oldestEntry || oldestEntry.resetAt > now) {
          break;
        }
      }
      if (store.size >= cap) {
        const oldestKey = store.keys().next().value;
        if (oldestKey !== undefined) {
          store.delete(oldestKey);
        }
      }
      entry = { count: 0, resetAt: now + windowMs };
      store.set(rawKey, entry);
    }

    entry.count += 1;
    return applyRateLimitOutcome(res, next, {
      count: entry.count,
      ttlMs: entry.resetAt - now,
      max,
    });
  }

  return function rateLimitMiddleware(req, res, next) {
    if (typeof skip === 'function' && skip(req)) {
      return next();
    }

    const rawKey = `${keyPrefix}:${keyGenerator(req)}`;
    if (redis.isConfigured()) {
      redis
        .incrementRateLimit({ key: `rl:${rawKey}`, windowMs })
        .then((result) => {
          if (!result) {
            applyLocalLimit(rawKey, res, next);
            return;
          }
          applyRateLimitOutcome(res, next, {
            count: result.count,
            ttlMs: result.ttlMs,
            max,
          });
        })
        .catch(() => {
          applyLocalLimit(rawKey, res, next);
        });
      return undefined;
    }

    return applyLocalLimit(rawKey, res, next);
  };
}

import crypto from 'node:crypto';

const VALID_REQUEST_ID_RE = /^[A-Za-z0-9._:-]{1,128}$/;

const NOISY_ROUTE_PREFIXES = [
  '/v1/health',
  '/v1/playback/hls-proxy',
  '/v1/catalog/image-proxy',
  '/v1/playback/ai-dub/tts',
  '/v1/playback/subtitles/vtt',
  '/v1/playback/subtitles/cached',
];

function serializeValue(value) {
  if (value instanceof Error) {
    return {
      name: value.name,
      message: value.message,
      ...(value.code !== undefined ? { code: value.code } : {}),
      ...(value.statusCode !== undefined ? { statusCode: value.statusCode } : {}),
    };
  }
  return value;
}

function sanitizeMeta(meta) {
  if (!meta || typeof meta !== 'object' || Array.isArray(meta)) {
    return {};
  }
  const clean = {};
  for (const [key, value] of Object.entries(meta)) {
    if (value === undefined) continue;
    clean[key] = serializeValue(value);
  }
  return clean;
}

function isSilent() {
  return String(process.env.LOG_LEVEL || '').trim().toLowerCase() === 'silent';
}

function emit(level, message, meta) {
  if (isSilent()) {
    return;
  }
  const entry = {
    timestamp: new Date().toISOString(),
    level,
    message: typeof message === 'string' ? message : String(message ?? ''),
    ...sanitizeMeta(meta),
  };
  const line = JSON.stringify(entry);
  if (level === 'error') {
    console.error(line);
  } else if (level === 'warn') {
    console.warn(line);
  } else {
    console.log(line);
  }
}

export function info(message, meta) {
  emit('info', message, meta);
}

export function warn(message, meta) {
  emit('warn', message, meta);
}

export function error(message, meta) {
  emit('error', message, meta);
}

export const logger = { info, warn, error };

function isNoisyRoute(routePath) {
  return NOISY_ROUTE_PREFIXES.some((prefix) => routePath.startsWith(prefix));
}

function resolveRequestId(req) {
  const raw =
    typeof req.get === 'function'
      ? req.get('x-request-id')
      : req.headers?.['x-request-id'];
  if (typeof raw === 'string') {
    const trimmed = raw.trim();
    if (VALID_REQUEST_ID_RE.test(trimmed)) {
      return trimmed;
    }
  }
  return crypto.randomUUID();
}

export function requestContextMiddleware(req, res, next) {
  const requestId = resolveRequestId(req);
  req.requestId = requestId;
  res.setHeader('X-Request-Id', requestId);

  const startedAtNs = process.hrtime.bigint();
  res.on('finish', () => {
    const routePath = String(req.originalUrl || req.url || req.path || '/').split('?')[0];
    const status = res.statusCode;
    if (status < 400 && isNoisyRoute(routePath)) {
      return;
    }
    const durationMs = Math.round(Number(process.hrtime.bigint() - startedAtNs) / 1e4) / 100;
    const meta = {
      requestId,
      method: req.method,
      path: routePath,
      status,
      durationMs,
    };
    if (status >= 500) {
      error('http_request', meta);
    } else if (status >= 400) {
      warn('http_request', meta);
    } else {
      info('http_request', meta);
    }
  });

  next();
}

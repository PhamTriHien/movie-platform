import crypto from 'node:crypto';
import zlib from 'node:zlib';

const MIN_COMPRESS_BYTES = 2048;

const COMPRESSIBLE_MEDIA_TYPES = new Set([
  'application/json',
  'text/vtt',
  'application/vnd.apple.mpegurl',
  'application/x-mpegurl',
  'text/plain',
  'text/html',
]);

export function computeWeakEtag(buffer) {
  const hash = crypto.createHash('sha256').update(buffer).digest('hex').slice(0, 16);
  return `W/"${buffer.length}-${hash}"`;
}

export function matchesIfNoneMatch(ifNoneMatchHeader, etag) {
  if (typeof ifNoneMatchHeader !== 'string' || !ifNoneMatchHeader.trim() || !etag) {
    return false;
  }
  const normalizedTarget = String(etag).trim().replace(/^W\//, '');
  const candidates = ifNoneMatchHeader.split(',');
  for (const candidate of candidates) {
    const trimmed = candidate.trim();
    if (!trimmed) continue;
    if (trimmed === '*') {
      return true;
    }
    if (trimmed.replace(/^W\//, '') === normalizedTarget) {
      return true;
    }
  }
  return false;
}

export function selectEncoding(acceptEncodingHeader) {
  if (typeof acceptEncodingHeader !== 'string' || !acceptEncodingHeader.trim()) {
    return null;
  }

  let brQ = null;
  let gzipQ = null;
  let wildcardQ = null;

  for (const part of acceptEncodingHeader.split(',')) {
    const segments = part.trim().toLowerCase().split(';');
    const coding = segments[0]?.trim();
    if (!coding) continue;

    let q = 1;
    for (let i = 1; i < segments.length; i += 1) {
      const param = segments[i].trim();
      if (param.startsWith('q=')) {
        const parsed = Number.parseFloat(param.slice(2));
        if (Number.isFinite(parsed) && parsed >= 0 && parsed <= 1) {
          q = parsed;
        } else {
          q = 0;
        }
      }
    }

    if (coding === 'br') {
      brQ = brQ === null ? q : Math.max(brQ, q);
    } else if (coding === 'gzip' || coding === 'x-gzip') {
      gzipQ = gzipQ === null ? q : Math.max(gzipQ, q);
    } else if (coding === '*') {
      wildcardQ = wildcardQ === null ? q : Math.max(wildcardQ, q);
    }
  }

  const effectiveBr = brQ !== null ? brQ : wildcardQ ?? 0;
  const effectiveGzip = gzipQ !== null ? gzipQ : wildcardQ ?? 0;

  if (effectiveBr <= 0 && effectiveGzip <= 0) {
    return null;
  }
  if (effectiveBr > 0 && effectiveBr >= effectiveGzip) {
    return 'br';
  }
  return effectiveGzip > 0 ? 'gzip' : null;
}

export function isCompressibleContentType(contentTypeHeader) {
  if (typeof contentTypeHeader !== 'string' || !contentTypeHeader.trim()) {
    return false;
  }
  const mediaType = contentTypeHeader.split(';')[0].trim().toLowerCase();
  if (COMPRESSIBLE_MEDIA_TYPES.has(mediaType)) {
    return true;
  }
  return mediaType.endsWith('+json');
}

function getHeaderSafe(res, name) {
  if (typeof res.getHeader !== 'function') {
    return undefined;
  }
  return res.getHeader(name);
}

function hasNoTransformDirective(res) {
  const cc = getHeaderSafe(res, 'cache-control');
  if (typeof cc !== 'string') {
    return false;
  }
  return /\bno-transform\b/i.test(cc);
}

function setVaryAcceptEncoding(res) {
  if (typeof res.vary === 'function') {
    res.vary('Accept-Encoding');
    return;
  }
  const existing = getHeaderSafe(res, 'vary');
  if (typeof existing === 'string' && existing.trim()) {
    const parts = existing.split(',').map((p) => p.trim().toLowerCase());
    if (!parts.includes('accept-encoding')) {
      res.setHeader('Vary', `${existing}, Accept-Encoding`);
    }
    return;
  }
  res.setHeader('Vary', 'Accept-Encoding');
}

function handleConditionalGet(req, res, rawBuffer) {
  const method = String(req.method || 'GET').toUpperCase();
  if (method !== 'GET' && method !== 'HEAD') {
    return false;
  }
  const statusCode = typeof res.statusCode === 'number' ? res.statusCode : 200;
  if (statusCode < 200 || statusCode >= 300) {
    return false;
  }

  let etag = getHeaderSafe(res, 'etag');
  if (!etag) {
    etag = computeWeakEtag(rawBuffer);
    res.setHeader('ETag', etag);
  }

  const ifNoneMatch = req.headers?.['if-none-match'];
  if (!matchesIfNoneMatch(ifNoneMatch, etag)) {
    return false;
  }

  setVaryAcceptEncoding(res);
  res.removeHeader?.('Content-Length');
  res.removeHeader?.('Content-Encoding');
  res.removeHeader?.('Content-Type');
  res.statusCode = 304;
  res.end();
  return true;
}

function compressBufferAsync(rawBuffer, encoding, callback) {
  if (encoding === 'br') {
    zlib.brotliCompress(
      rawBuffer,
      {
        params: {
          [zlib.constants.BROTLI_PARAM_QUALITY]: 4,
        },
      },
      callback
    );
    return;
  }
  zlib.gzip(rawBuffer, { level: 4 }, callback);
}

export function jsonCompressionMiddleware(req, res, next) {
  const method = String(req.method || 'GET').toUpperCase();
  const encoding = method === 'HEAD' ? null : selectEncoding(req.headers?.['accept-encoding']);

  let bypassingSend = false;

  if (typeof res.json === 'function') {
    const originalJson = res.json.bind(res);
    const callOriginalJson = (payload) => {
      bypassingSend = true;
      try {
        return originalJson(payload);
      } finally {
        bypassingSend = false;
      }
    };

    res.json = (body) => {
      if (res.headersSent) {
        return callOriginalJson(body);
      }

      const replacer = req.app?.get?.('json replacer');
      const spaces = req.app?.get?.('json spaces');
      const serialized = JSON.stringify(body, replacer, spaces);
      if (serialized === undefined) {
        return callOriginalJson(body);
      }

      const rawBuffer = Buffer.from(serialized, 'utf8');
      if (handleConditionalGet(req, res, rawBuffer)) {
        return res;
      }

      const sendRawJson = () => {
        if (!getHeaderSafe(res, 'content-type')) {
          res.setHeader('Content-Type', 'application/json; charset=utf-8');
        }
        res.removeHeader?.('Content-Length');
        res.setHeader('Content-Length', String(rawBuffer.length));
        if (method === 'HEAD') {
          res.end();
          return res;
        }
        res.end(rawBuffer);
        return res;
      };

      const isEligibleForCompression =
        rawBuffer.length >= MIN_COMPRESS_BYTES &&
        !getHeaderSafe(res, 'content-encoding') &&
        !hasNoTransformDirective(res);

      if (isEligibleForCompression) {
        setVaryAcceptEncoding(res);
      }

      if (!isEligibleForCompression || !encoding) {
        return sendRawJson();
      }

      compressBufferAsync(rawBuffer, encoding, (err, compressed) => {
        if (res.destroyed || res.writableEnded || res.headersSent) {
          return;
        }
        if (err) {
          sendRawJson();
          return;
        }
        res.setHeader('Content-Type', 'application/json; charset=utf-8');
        res.setHeader('Content-Encoding', encoding);
        setVaryAcceptEncoding(res);
        res.removeHeader?.('Content-Length');
        res.setHeader('Content-Length', String(compressed.length));
        res.end(compressed);
      });

      return res;
    };
  }

  if (typeof res.send === 'function') {
    const originalSend = res.send.bind(res);

    res.send = (body) => {
      if (bypassingSend || res.headersSent) {
        return originalSend(body);
      }
      if (typeof body !== 'string' && !Buffer.isBuffer(body)) {
        return originalSend(body);
      }
      if (getHeaderSafe(res, 'content-encoding')) {
        return originalSend(body);
      }

      const existingContentType = getHeaderSafe(res, 'content-type');
      const effectiveContentType = existingContentType
        ? String(existingContentType)
        : typeof body === 'string'
          ? 'text/html; charset=utf-8'
          : 'application/octet-stream';

      if (!isCompressibleContentType(effectiveContentType)) {
        return originalSend(body);
      }

      const rawBuffer = Buffer.isBuffer(body) ? body : Buffer.from(body, 'utf8');
      if (handleConditionalGet(req, res, rawBuffer)) {
        return res;
      }

      const isEligibleForCompression =
        rawBuffer.length >= MIN_COMPRESS_BYTES && !hasNoTransformDirective(res);

      if (isEligibleForCompression) {
        setVaryAcceptEncoding(res);
      }

      if (!isEligibleForCompression || !encoding) {
        return originalSend(body);
      }

      compressBufferAsync(rawBuffer, encoding, (err, compressed) => {
        if (res.destroyed || res.writableEnded || res.headersSent) {
          return;
        }
        if (err) {
          originalSend(body);
          return;
        }
        if (!existingContentType) {
          res.setHeader('Content-Type', effectiveContentType);
        }
        res.setHeader('Content-Encoding', encoding);
        setVaryAcceptEncoding(res);
        res.removeHeader?.('Content-Length');
        res.setHeader('Content-Length', String(compressed.length));
        res.end(compressed);
      });

      return res;
    };
  }

  return next();
}

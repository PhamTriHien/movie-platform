import zlib from 'node:zlib';

const MIN_COMPRESS_BYTES = 2048;

/**
 * Compresses large JSON payloads with gzip when supported by the client
 * without altering streaming media, proxy, or binary DRM responses.
 */
export function jsonCompressionMiddleware(req, res, next) {
  if (req.method === 'HEAD') {
    return next();
  }

  const acceptEncoding = String(req.headers['accept-encoding'] || '').toLowerCase();
  if (!acceptEncoding.includes('gzip')) {
    return next();
  }

  const originalJson = res.json.bind(res);

  res.json = (body) => {
    if (res.headersSent) {
      return originalJson(body);
    }

    const replacer = req.app?.get?.('json replacer');
    const spaces = req.app?.get?.('json spaces');
    const serialized = JSON.stringify(body, replacer, spaces);
    if (serialized === undefined) {
      return originalJson(body);
    }

    const rawBuffer = Buffer.from(serialized, 'utf8');
    if (rawBuffer.length < MIN_COMPRESS_BYTES) {
      return originalJson(body);
    }

    zlib.gzip(rawBuffer, { level: 4 }, (err, compressed) => {
      if (res.headersSent) {
        return;
      }
      if (err) {
        originalJson(body);
        return;
      }
      res.setHeader('Content-Type', 'application/json; charset=utf-8');
      res.setHeader('Content-Encoding', 'gzip');
      if (typeof res.vary === 'function') {
        res.vary('Accept-Encoding');
      } else {
        res.setHeader('Vary', 'Accept-Encoding');
      }
      res.removeHeader('Content-Length');
      res.setHeader('Content-Length', String(compressed.length));
      res.end(compressed);
    });

    return res;
  };

  return next();
}

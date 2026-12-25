import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import zlib from 'node:zlib';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rootDir = path.resolve(__dirname, '..');
const webRoot = path.join(rootDir, 'apps', 'client-app', 'build', 'web');
const indexFile = path.join(webRoot, 'index.html');
const port = Number(process.env.WEB_PORT || process.env.PORT || 3000);
const localApiBaseUrl = String(process.env.API_INTERNAL_URL || 'http://127.0.0.1:4000').replace(
  /\/+$/,
  ''
);

const COMPRESSIBLE_EXTENSIONS = new Set(['.js', '.mjs', '.wasm', '.json', '.css', '.html', '.svg']);
const MAX_COMPRESSED_CACHE_ENTRIES = 128;
const MAX_COMPRESSED_CACHE_BYTES = 48 * 1024 * 1024;
const OG_FETCH_TIMEOUT_MS = 350;
const compressedCache = new Map();
let compressedCacheBytes = 0;

const MIME_TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.mjs': 'application/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.wasm': 'application/wasm',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.svg': 'image/svg+xml',
  '.ico': 'image/x-icon',
  '.ttf': 'font/ttf',
  '.otf': 'font/otf',
  '.woff': 'font/woff',
  '.woff2': 'font/woff2',
  '.map': 'application/json; charset=utf-8',
};

if (!fs.existsSync(indexFile)) {
  console.error(`Flutter Web build not found at ${webRoot}. Run: npm run web:build`);
  process.exit(1);
}

function escapeHtml(raw) {
  return String(raw || '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

function pickEncoding(req, ext) {
  if (!COMPRESSIBLE_EXTENSIONS.has(ext)) {
    return null;
  }
  const accept = String(req.headers['accept-encoding'] || '').toLowerCase();
  if (accept.includes('br')) return 'br';
  if (accept.includes('gzip')) return 'gzip';
  return null;
}

function matchesIfNoneMatch(headerValue, etag) {
  if (!etag || !headerValue) {
    return false;
  }
  const normalizeTag = (tag) => tag.trim().replace(/^W\//, '');
  const target = normalizeTag(etag);
  return String(headerValue)
    .split(',')
    .some((token) => {
      const candidate = token.trim();
      return candidate === '*' || normalizeTag(candidate) === target;
    });
}

function compressBuffer(buffer, encoding) {
  return new Promise((resolve, reject) => {
    const cb = (err, output) => {
      if (err) reject(err);
      else resolve(output);
    };
    if (encoding === 'br') {
      zlib.brotliCompress(
        buffer,
        { params: { [zlib.constants.BROTLI_PARAM_QUALITY]: 5 } },
        cb
      );
      return;
    }
    zlib.gzip(buffer, { level: 6 }, cb);
  });
}

function getCachedCompressed(key) {
  const hit = compressedCache.get(key);
  if (!hit) return null;
  compressedCache.delete(key);
  compressedCache.set(key, hit);
  return hit;
}

function setCachedCompressed(key, buffer) {
  if (!Buffer.isBuffer(buffer) || buffer.byteLength > MAX_COMPRESSED_CACHE_BYTES) {
    return;
  }
  const existing = compressedCache.get(key);
  if (existing) {
    compressedCacheBytes = Math.max(0, compressedCacheBytes - existing.byteLength);
    compressedCache.delete(key);
  }
  while (
    compressedCache.size >= MAX_COMPRESSED_CACHE_ENTRIES ||
    compressedCacheBytes + buffer.byteLength > MAX_COMPRESSED_CACHE_BYTES
  ) {
    const oldestKey = compressedCache.keys().next().value;
    if (oldestKey === undefined) break;
    const oldestBuf = compressedCache.get(oldestKey);
    compressedCacheBytes = Math.max(0, compressedCacheBytes - (oldestBuf?.byteLength || 0));
    compressedCache.delete(oldestKey);
  }
  compressedCache.set(key, buffer);
  compressedCacheBytes += buffer.byteLength;
}

async function sendBuffer(req, res, { buffer, contentType, cacheControl, etag, ext, method }) {
  const encoding = pickEncoding(req, ext);
  const fullEtag = encoding ? `${etag.slice(0, -1)}-${encoding}"` : etag;
  const headers = {
    'Content-Type': contentType,
    'X-Content-Type-Options': 'nosniff',
    'Cache-Control': cacheControl,
    ETag: fullEtag,
  };
  if (COMPRESSIBLE_EXTENSIONS.has(ext)) {
    headers.Vary = 'Accept-Encoding';
  }
  if (matchesIfNoneMatch(req.headers['if-none-match'], fullEtag)) {
    res.writeHead(304, headers);
    res.end();
    return;
  }
  let payload = buffer;
  if (encoding) {
    payload = await compressBuffer(buffer, encoding);
    headers['Content-Encoding'] = encoding;
  }
  headers['Content-Length'] = payload.byteLength;
  res.writeHead(200, headers);
  if (method === 'HEAD') {
    res.end();
    return;
  }
  res.end(payload);
}

async function sendFile(req, res, filePath, method) {
  const ext = path.extname(filePath).toLowerCase();
  const contentType = MIME_TYPES[ext] || 'application/octet-stream';
  const stat = fs.statSync(filePath);
  const isImmutableAsset =
    filePath.includes(`${path.sep}assets${path.sep}`) ||
    filePath.includes(`${path.sep}canvaskit${path.sep}`) ||
    ext === '.wasm' ||
    ext === '.ttf' ||
    ext === '.otf';
  const cacheControl = isImmutableAsset ? 'public, max-age=86400' : 'no-cache';
  const baseEtag = `W/"${stat.size.toString(16)}-${Math.floor(stat.mtimeMs).toString(16)}"`;
  const encoding = pickEncoding(req, ext);
  const fullEtag = encoding ? `W/"${stat.size.toString(16)}-${Math.floor(stat.mtimeMs).toString(16)}-${encoding}"` : baseEtag;

  const headers = {
    'Content-Type': contentType,
    'X-Content-Type-Options': 'nosniff',
    'Cache-Control': cacheControl,
    ETag: fullEtag,
  };
  if (COMPRESSIBLE_EXTENSIONS.has(ext)) {
    headers.Vary = 'Accept-Encoding';
  }

  if (matchesIfNoneMatch(req.headers['if-none-match'], fullEtag)) {
    res.writeHead(304, headers);
    res.end();
    return;
  }

  if (encoding) {
    const cacheKey = `${filePath}|${Math.floor(stat.mtimeMs)}|${stat.size}|${encoding}`;
    let compressed = getCachedCompressed(cacheKey);
    if (!compressed) {
      const raw = await fs.promises.readFile(filePath);
      compressed = await compressBuffer(raw, encoding);
      setCachedCompressed(cacheKey, compressed);
    }
    headers['Content-Encoding'] = encoding;
    headers['Content-Length'] = compressed.byteLength;
    res.writeHead(200, headers);
    if (method === 'HEAD') {
      res.end();
      return;
    }
    res.end(compressed);
    return;
  }

  headers['Content-Length'] = stat.size;
  res.writeHead(200, headers);
  if (method === 'HEAD') {
    res.end();
    return;
  }
  fs.createReadStream(filePath).pipe(res);
}

async function tryRenderTitleOgHtml(slug) {
  let titleMeta;
  try {
    const response = await fetch(
      `${localApiBaseUrl}/v1/catalog/titles/${encodeURIComponent(slug)}`,
      { signal: AbortSignal.timeout(OG_FETCH_TIMEOUT_MS) }
    );
    if (!response.ok) return null;
    titleMeta = await response.json();
  } catch {
    return null;
  }
  const title = typeof titleMeta?.title === 'string' ? titleMeta.title.trim() : '';
  if (!title) return null;

  const description = String(
    titleMeta?.synopsis || `Xem phim ${title} trực tuyến HD trên Rạp Phim Trực Tuyến.`
  )
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, 200);
  const escapedTitle = escapeHtml(`${title} - Rạp Phim Trực Tuyến`);
  const escapedOgTitle = escapeHtml(title);
  const escapedDesc = escapeHtml(description);
  const posterUrl =
    typeof titleMeta?.posterUrl === 'string' && /^https:\/\//i.test(titleMeta.posterUrl)
      ? escapeHtml(titleMeta.posterUrl)
      : '';

  const baseHtml = await fs.promises.readFile(indexFile, 'utf8');
  const ogTags = [
    `<meta property="og:title" content="${escapedOgTitle}">`,
    `<meta property="og:description" content="${escapedDesc}">`,
    ...(posterUrl ? [`<meta property="og:image" content="${posterUrl}">`] : []),
  ].join('\n  ');
  return baseHtml
    .replace(/<title>[^<]*<\/title>/i, `<title>${escapedTitle}</title>`)
    .replace('</head>', `  ${ogTags}\n</head>`);
}

const server = http.createServer(async (req, res) => {
  const method = req.method || 'GET';
  if (method !== 'GET' && method !== 'HEAD') {
    res.writeHead(405, { 'Content-Type': 'text/plain; charset=utf-8' });
    res.end('Method Not Allowed');
    return;
  }

  let pathname = '/';
  try {
    pathname = decodeURIComponent(new URL(req.url || '/', `http://localhost:${port}`).pathname);
  } catch {
    pathname = '/';
  }

  const normalized = path.posix.normalize(pathname).replace(/^\/+/, '');
  const candidate = path.resolve(webRoot, normalized);

  if (!candidate.startsWith(webRoot)) {
    res.writeHead(403, { 'Content-Type': 'text/plain; charset=utf-8' });
    res.end('Forbidden');
    return;
  }

  try {
    if (fs.existsSync(candidate) && fs.statSync(candidate).isFile()) {
      await sendFile(req, res, candidate, method);
      return;
    }

    const titleMatch = pathname.match(/^\/title\/([^/?#]+)$/);
    if (titleMatch && method === 'GET') {
      const injectedHtml = await tryRenderTitleOgHtml(titleMatch[1]);
      if (injectedHtml) {
        const htmlBuffer = Buffer.from(injectedHtml, 'utf8');
        await sendBuffer(req, res, {
          buffer: htmlBuffer,
          contentType: 'text/html; charset=utf-8',
          cacheControl: 'no-cache',
          etag: `W/"og-${htmlBuffer.byteLength.toString(16)}"`,
          ext: '.html',
          method,
        });
        return;
      }
    }

    await sendFile(req, res, indexFile, method);
  } catch {
    if (!res.headersSent) {
      res.writeHead(500, { 'Content-Type': 'text/plain; charset=utf-8' });
    }
    res.end('Internal Server Error');
  }
});

server.listen(port, () => {
  console.log(`Flutter Unified Web listening on http://localhost:${port}`);
});

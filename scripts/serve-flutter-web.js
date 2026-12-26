import crypto from 'node:crypto';
import fs from 'node:fs';
import fsp from 'node:fs/promises';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import zlib from 'node:zlib';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const defaultRootDir = path.resolve(__dirname, '..');
const defaultWebRoot = path.join(defaultRootDir, 'apps', 'client-app', 'build', 'web');
const defaultPort = Number(process.env.WEB_PORT || process.env.PORT || 3000);
const defaultLocalApiBaseUrl = String(
  process.env.API_INTERNAL_URL || 'http://127.0.0.1:4000'
).replace(/\/+$/, '');

const COMPRESSIBLE_EXTENSIONS = new Set(['.js', '.mjs', '.wasm', '.json', '.css', '.html', '.svg']);
const NO_STORE_FILES = new Set([
  'index.html',
  'flutter_service_worker.js',
  'flutter_bootstrap.js',
  'sw.js',
]);
const ASSET_EXTENSIONS = new Set(['.wasm', '.ttf', '.otf', '.woff', '.woff2']);
const MAX_COMPRESSED_CACHE_ENTRIES = 128;
const MAX_COMPRESSED_CACHE_BYTES = 48 * 1024 * 1024;
const MAX_OG_CACHE_ENTRIES = 100;
const OG_CACHE_TTL_MS = 5 * 60 * 1000;
const OG_FETCH_TIMEOUT_MS = 350;

export const CONTENT_SECURITY_POLICY = [
  "default-src 'self' https: http://localhost:* http://127.0.0.1:* blob: data:",
  "script-src 'self' 'unsafe-inline' 'unsafe-eval' 'wasm-unsafe-eval' blob: https:",
  "style-src 'self' 'unsafe-inline' https:",
  "img-src 'self' data: blob: https: http://localhost:* http://127.0.0.1:*",
  "media-src 'self' blob: data: https: http://localhost:* http://127.0.0.1:*",
  "font-src 'self' data: https:",
  "connect-src 'self' https: http://localhost:* http://127.0.0.1:* ws: wss: blob: data:",
  "frame-src 'self' https: http://localhost:* http://127.0.0.1:*",
  "worker-src 'self' blob:",
  "object-src 'none'",
  "base-uri 'self'",
].join('; ');

export const SECURITY_HEADERS = Object.freeze({
  'X-Content-Type-Options': 'nosniff',
  'X-Frame-Options': 'SAMEORIGIN',
  'Referrer-Policy': 'strict-origin-when-cross-origin',
  'Permissions-Policy': 'camera=(), microphone=(self), geolocation=()',
  'Content-Security-Policy': CONTENT_SECURITY_POLICY,
});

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

export function escapeHtml(raw) {
  return String(raw || '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

export function resolveSafeWebPath(rootDir, pathname) {
  if (typeof pathname !== 'string' || pathname.includes('\0')) {
    return null;
  }
  const resolvedRoot = path.resolve(rootDir);
  const sanitized = pathname.replace(/\\/g, '/').replace(/^\/+/, '');
  const candidate = path.resolve(resolvedRoot, sanitized);
  if (candidate === resolvedRoot || candidate.startsWith(resolvedRoot + path.sep)) {
    return candidate;
  }
  return null;
}

export function isStaticAssetPath(pathname) {
  const normalized = String(pathname || '/').replace(/\\/g, '/');
  if (/^\/(?:assets|canvaskit|vendor|icons)\//i.test(normalized)) {
    return true;
  }
  if (/^\/(?:title|phim|watch|xem-phim|search|tim-kiem|shorts|phim-ngan)\//i.test(normalized)) {
    return false;
  }
  const base = path.posix.basename(normalized);
  return /\.[a-z0-9]{1,8}$/i.test(base);
}

export function getCacheControl(filePath, webRoot) {
  const resolvedRoot = path.resolve(webRoot);
  const relative = path.relative(resolvedRoot, path.resolve(filePath)).replace(/\\/g, '/');
  const basename = path.basename(filePath).toLowerCase();
  const ext = path.extname(filePath).toLowerCase();

  if (NO_STORE_FILES.has(basename)) {
    return 'no-store, must-revalidate';
  }
  if (relative.startsWith('canvaskit/') || relative.startsWith('vendor/')) {
    return 'public, max-age=3600, stale-while-revalidate=86400';
  }
  if (relative.startsWith('assets/') || ASSET_EXTENSIONS.has(ext)) {
    return 'public, max-age=86400';
  }
  return 'no-cache';
}

export function computeOgEtag(htmlBuffer) {
  const digest = crypto.createHash('sha256').update(htmlBuffer).digest('hex').slice(0, 16);
  return `W/"og-${digest}"`;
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

async function statFileSafe(filePath) {
  try {
    const stat = await fsp.stat(filePath);
    return stat.isFile() ? stat : null;
  } catch {
    return null;
  }
}

export function createWebServer(options = {}) {
  const webRoot = path.resolve(options.webRoot || defaultWebRoot);
  const indexFile = path.join(webRoot, 'index.html');
  const localApiBaseUrl = String(options.apiBaseUrl || defaultLocalApiBaseUrl).replace(/\/+$/, '');
  const fetchImpl = options.fetchImpl || globalThis.fetch;
  const ogCacheTtlMs = options.ogCacheTtlMs ?? OG_CACHE_TTL_MS;
  const maxOgCacheEntries = options.maxOgCacheEntries ?? MAX_OG_CACHE_ENTRIES;

  const compressedCache = new Map();
  const inFlightCompress = new Map();
  let compressedCacheBytes = 0;
  const ogHtmlCache = new Map();
  let cachedIndexTemplate = null;
  const configuredPublicOrigin = String(options.publicOrigin || process.env.WEB_PUBLIC_URL || '')
    .trim()
    .replace(/\/+$/, '');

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

  function getCachedOgEntry(slug) {
    const hit = ogHtmlCache.get(slug);
    if (!hit) return null;
    if (Date.now() >= hit.expiresAt) {
      ogHtmlCache.delete(slug);
      return null;
    }
    ogHtmlCache.delete(slug);
    ogHtmlCache.set(slug, hit);
    return hit;
  }

  function setCachedOgEntry(slug, htmlBuffer, etag) {
    if (ogHtmlCache.has(slug)) {
      ogHtmlCache.delete(slug);
    }
    while (ogHtmlCache.size >= maxOgCacheEntries) {
      const oldestKey = ogHtmlCache.keys().next().value;
      if (oldestKey === undefined) break;
      ogHtmlCache.delete(oldestKey);
    }
    ogHtmlCache.set(slug, {
      htmlBuffer,
      etag,
      expiresAt: Date.now() + ogCacheTtlMs,
    });
  }

  async function readIndexTemplate() {
    const stat = await fsp.stat(indexFile);
    if (
      cachedIndexTemplate &&
      cachedIndexTemplate.mtimeMs === stat.mtimeMs &&
      cachedIndexTemplate.size === stat.size
    ) {
      return cachedIndexTemplate.html;
    }
    const html = await fsp.readFile(indexFile, 'utf8');
    cachedIndexTemplate = {
      mtimeMs: stat.mtimeMs,
      size: stat.size,
      html,
    };
    return html;
  }

  async function sendBuffer(req, res, { buffer, contentType, cacheControl, etag, ext, method }) {
    const encoding = pickEncoding(req, ext);
    const fullEtag = encoding ? `${etag.slice(0, -1)}-${encoding}"` : etag;
    const headers = {
      ...SECURITY_HEADERS,
      'Content-Type': contentType,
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

  async function sendFile(req, res, filePath, method, existingStat = null) {
    const ext = path.extname(filePath).toLowerCase();
    const contentType = MIME_TYPES[ext] || 'application/octet-stream';
    const stat = existingStat || (await fsp.stat(filePath));
    const cacheControl = getCacheControl(filePath, webRoot);
    const baseEtag = `W/"${stat.size.toString(16)}-${Math.floor(stat.mtimeMs).toString(16)}"`;
    const encoding = pickEncoding(req, ext);
    const fullEtag = encoding
      ? `W/"${stat.size.toString(16)}-${Math.floor(stat.mtimeMs).toString(16)}-${encoding}"`
      : baseEtag;

    const basename = path.basename(filePath).toLowerCase();
    const headers = {
      ...SECURITY_HEADERS,
      'Content-Type': contentType,
      'Cache-Control': cacheControl,
      ETag: fullEtag,
    };
    if (basename === 'sw.js') {
      headers['Service-Worker-Allowed'] = '/';
    }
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
        let pending = inFlightCompress.get(cacheKey);
        if (!pending) {
          pending = (async () => {
            const raw = await fsp.readFile(filePath);
            const output = await compressBuffer(raw, encoding);
            setCachedCompressed(cacheKey, output);
            return output;
          })().finally(() => {
            inFlightCompress.delete(cacheKey);
          });
          inFlightCompress.set(cacheKey, pending);
        }
        compressed = await pending;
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
    const fileStream = fs.createReadStream(filePath);
    const onClose = () => {
      if (!fileStream.destroyed) {
        fileStream.destroy();
      }
    };
    res.once('close', onClose);
    fileStream.once('error', () => {
      res.off('close', onClose);
      if (!res.headersSent) {
        res.writeHead(500, {
          ...SECURITY_HEADERS,
          'Content-Type': 'text/plain; charset=utf-8',
        });
      }
      if (!res.writableEnded) {
        res.end();
      }
    });
    fileStream.once('end', () => {
      res.off('close', onClose);
    });
    fileStream.pipe(res);
  }

  function resolvePublicOrigin(req) {
    if (configuredPublicOrigin) {
      return configuredPublicOrigin;
    }
    const rawProto = String(req?.headers?.['x-forwarded-proto'] || '').split(',')[0].trim().toLowerCase();
    const proto = rawProto === 'https' || rawProto === 'http' ? rawProto : 'http';
    const rawHost = String(req?.headers?.['x-forwarded-host'] || req?.headers?.host || '')
      .split(',')[0]
      .trim();
    const safeHost = rawHost && !/[\s\r\n\/@]/.test(rawHost) ? rawHost : `localhost:${defaultPort}`;
    return `${proto}://${safeHost}`;
  }

  function upsertMetaTag(html, attrName, attrValue, escapedContent, appendedTags) {
    const escapedAttr = attrValue.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const pattern = new RegExp(`<meta\\b[^>]*\\b${attrName}=["']${escapedAttr}["'][^>]*>`, 'i');
    const replacementTag = `<meta ${attrName}="${attrValue}" content="${escapedContent}">`;
    if (pattern.test(html)) {
      return html.replace(pattern, () => replacementTag);
    }
    appendedTags.push(replacementTag);
    return html;
  }

  async function tryRenderTitleOgHtml(slug, req, pathname) {
    const publicOrigin = resolvePublicOrigin(req);
    const cacheKey = `${publicOrigin}|${pathname}`;
    const cached = getCachedOgEntry(cacheKey);
    if (cached) {
      return cached;
    }

    let titleMeta;
    try {
      const response = await fetchImpl(
        `${localApiBaseUrl}/v1/catalog/titles/${encodeURIComponent(slug)}`,
        { signal: AbortSignal.timeout(OG_FETCH_TIMEOUT_MS) }
      );
      if (!response.ok) {
        response.body?.cancel?.().catch(() => {});
        return null;
      }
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
    const absolutePageUrl = escapeHtml(`${publicOrigin}${pathname}`);
    const resolvedPosterUrl =
      typeof titleMeta?.posterUrl === 'string' && /^https?:\/\//i.test(titleMeta.posterUrl.trim())
        ? escapeHtml(titleMeta.posterUrl.trim())
        : escapeHtml(`${publicOrigin}/icons/Icon-512.png`);
    const ogType = titleMeta?.type === 'series' ? 'video.tv_show' : 'video.movie';

    let renderedHtml = await readIndexTemplate();
    const appendedTags = [];
    renderedHtml = renderedHtml.replace(/<title>[^<]*<\/title>/i, () => `<title>${escapedTitle}</title>`);
    renderedHtml = upsertMetaTag(renderedHtml, 'name', 'description', escapedDesc, appendedTags);
    renderedHtml = upsertMetaTag(renderedHtml, 'property', 'og:type', ogType, appendedTags);
    renderedHtml = upsertMetaTag(renderedHtml, 'property', 'og:url', absolutePageUrl, appendedTags);
    renderedHtml = upsertMetaTag(renderedHtml, 'property', 'og:title', escapedOgTitle, appendedTags);
    renderedHtml = upsertMetaTag(renderedHtml, 'property', 'og:description', escapedDesc, appendedTags);
    renderedHtml = upsertMetaTag(renderedHtml, 'property', 'og:image', resolvedPosterUrl, appendedTags);
    renderedHtml = upsertMetaTag(renderedHtml, 'name', 'twitter:card', 'summary_large_image', appendedTags);
    renderedHtml = upsertMetaTag(renderedHtml, 'name', 'twitter:title', escapedOgTitle, appendedTags);
    renderedHtml = upsertMetaTag(renderedHtml, 'name', 'twitter:description', escapedDesc, appendedTags);
    renderedHtml = upsertMetaTag(renderedHtml, 'name', 'twitter:image', resolvedPosterUrl, appendedTags);

    if (appendedTags.length > 0) {
      const injected = appendedTags.join('\n  ');
      renderedHtml = renderedHtml.replace(/<\/head>/i, () => `  ${injected}\n</head>`);
    }
    const htmlBuffer = Buffer.from(renderedHtml, 'utf8');
    const etag = computeOgEtag(htmlBuffer);
    setCachedOgEntry(cacheKey, htmlBuffer, etag);
    return { htmlBuffer, etag };
  }

  return http.createServer(async (req, res) => {
    const method = req.method || 'GET';
    if (method !== 'GET' && method !== 'HEAD') {
      res.writeHead(405, {
        ...SECURITY_HEADERS,
        'Content-Type': 'text/plain; charset=utf-8',
      });
      res.end('Method Not Allowed');
      return;
    }

    const rawUrl = String(req.url || '/');
    const rawPath = rawUrl.split('?')[0] || '/';
    let pathname;
    try {
      pathname = decodeURIComponent(rawPath);
    } catch {
      res.writeHead(400, {
        ...SECURITY_HEADERS,
        'Content-Type': 'text/plain; charset=utf-8',
      });
      res.end('Bad Request');
      return;
    }

    const candidate = resolveSafeWebPath(webRoot, pathname);
    if (!candidate) {
      res.writeHead(403, {
        ...SECURITY_HEADERS,
        'Content-Type': 'text/plain; charset=utf-8',
      });
      res.end('Forbidden');
      return;
    }

    try {
      const candidateStat = await statFileSafe(candidate);
      if (candidateStat) {
        await sendFile(req, res, candidate, method, candidateStat);
        return;
      }

      if (isStaticAssetPath(pathname)) {
        res.writeHead(404, {
          ...SECURITY_HEADERS,
          'Content-Type': 'text/plain; charset=utf-8',
        });
        res.end(method === 'HEAD' ? undefined : 'Not Found');
        return;
      }

      const titleMatch = pathname.match(/^(?:\/title|\/phim)\/([^/?#]+)$/);
      if (titleMatch && (method === 'GET' || method === 'HEAD')) {
        const rendered = await tryRenderTitleOgHtml(titleMatch[1], req, pathname);
        if (rendered) {
          await sendBuffer(req, res, {
            buffer: rendered.htmlBuffer,
            contentType: 'text/html; charset=utf-8',
            cacheControl: 'no-cache',
            etag: rendered.etag,
            ext: '.html',
            method,
          });
          return;
        }
      }

      const indexStat = await statFileSafe(indexFile);
      if (!indexStat) {
        res.writeHead(404, {
          ...SECURITY_HEADERS,
          'Content-Type': 'text/plain; charset=utf-8',
        });
        res.end('Not Found');
        return;
      }
      await sendFile(req, res, indexFile, method, indexStat);
    } catch {
      if (!res.headersSent) {
        res.writeHead(500, {
          ...SECURITY_HEADERS,
          'Content-Type': 'text/plain; charset=utf-8',
        });
      }
      res.end('Internal Server Error');
    }
  });
}

async function startCliServer() {
  const indexFile = path.join(defaultWebRoot, 'index.html');
  const indexStat = await statFileSafe(indexFile);
  if (!indexStat) {
    console.error(`Flutter Web build not found at ${defaultWebRoot}. Run: npm run web:build`);
    process.exit(1);
  }
  const server = createWebServer({
    webRoot: defaultWebRoot,
    apiBaseUrl: defaultLocalApiBaseUrl,
  });
  server.listen(defaultPort, () => {
    console.log(`Flutter Unified Web listening on http://localhost:${defaultPort}`);
  });
}

const isEntrypoint =
  process.argv[1] && path.resolve(process.argv[1]) === path.resolve(__filename);
if (isEntrypoint) {
  startCliServer();
}

import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rootDir = path.resolve(__dirname, '..');
const webRoot = path.join(rootDir, 'apps', 'client-app', 'build', 'web');
const indexFile = path.join(webRoot, 'index.html');
const port = Number(process.env.WEB_PORT || process.env.PORT || 3000);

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

function sendFile(res, filePath, method) {
  const ext = path.extname(filePath).toLowerCase();
  const contentType = MIME_TYPES[ext] || 'application/octet-stream';
  const stat = fs.statSync(filePath);
  const isImmutableAsset =
    filePath.includes(`${path.sep}assets${path.sep}`) ||
    filePath.includes(`${path.sep}canvaskit${path.sep}`) ||
    ext === '.wasm' ||
    ext === '.ttf' ||
    ext === '.otf';

  res.writeHead(200, {
    'Content-Type': contentType,
    'Content-Length': stat.size,
    'X-Content-Type-Options': 'nosniff',
    'Cache-Control': isImmutableAsset ? 'public, max-age=3600' : 'no-cache',
  });

  if (method === 'HEAD') {
    res.end();
    return;
  }

  fs.createReadStream(filePath).pipe(res);
}

const server = http.createServer((req, res) => {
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

  if (fs.existsSync(candidate) && fs.statSync(candidate).isFile()) {
    sendFile(res, candidate, method);
    return;
  }

  // Fallback to Flutter SPA entrypoint for all client-side GoRouter paths
  sendFile(res, indexFile, method);
});

server.listen(port, () => {
  console.log(`Flutter Unified Web listening on http://localhost:${port}`);
});

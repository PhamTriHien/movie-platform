import assert from 'node:assert/strict';
import fsp from 'node:fs/promises';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { after, before, describe, it } from 'node:test';

import {
  computeOgEtag,
  createWebServer,
  getCacheControl,
  resolveSafeWebPath,
  SECURITY_HEADERS,
} from './serve-flutter-web.js';

function rawRequest(port, reqPath, headers = {}) {
  return new Promise((resolve, reject) => {
    const req = http.request(
      {
        host: '127.0.0.1',
        port,
        path: reqPath,
        method: 'GET',
        headers,
      },
      (res) => {
        const chunks = [];
        res.on('data', (chunk) => chunks.push(chunk));
        res.on('end', () => {
          resolve({
            status: res.statusCode,
            headers: res.headers,
            body: Buffer.concat(chunks).toString('utf8'),
          });
        });
      }
    );
    req.on('error', reject);
    req.end();
  });
}

describe('serve-flutter-web', () => {
  let tmpBase;
  let webRoot;
  let siblingOldRoot;
  let server;
  let port;
  let fetchCalls;

  before(async () => {
    tmpBase = await fsp.mkdtemp(path.join(os.tmpdir(), 'movie-web-host-'));
    webRoot = path.join(tmpBase, 'web');
    siblingOldRoot = path.join(tmpBase, 'web-old');

    await fsp.mkdir(path.join(webRoot, 'vendor'), { recursive: true });
    await fsp.mkdir(path.join(webRoot, 'canvaskit'), { recursive: true });
    await fsp.mkdir(path.join(webRoot, 'assets'), { recursive: true });
    await fsp.mkdir(siblingOldRoot, { recursive: true });

    await fsp.writeFile(
      path.join(webRoot, 'index.html'),
      '<!DOCTYPE html><html><head><title>Rạp Phim Trực Tuyến</title></head><body>ok</body></html>'
    );
    await fsp.writeFile(
      path.join(webRoot, 'flutter_service_worker.js'),
      'self.addEventListener("fetch", () => {});'
    );
    await fsp.writeFile(
      path.join(webRoot, 'sw.js'),
      'self.addEventListener("fetch", () => {});'
    );
    await fsp.writeFile(path.join(webRoot, 'flutter_bootstrap.js'), 'console.log("boot");');
    await fsp.writeFile(path.join(webRoot, 'vendor', 'hls.min.js'), 'window.Hls={};');
    await fsp.writeFile(path.join(webRoot, 'canvaskit', 'canvaskit.wasm'), Buffer.from([0, 97, 115, 109]));
    await fsp.writeFile(path.join(webRoot, 'assets', 'app.json'), '{"ok":true}');
    await fsp.writeFile(path.join(siblingOldRoot, 'secret.txt'), 'TOP_SECRET');

    fetchCalls = new Map();
    const titles = {
      'slug-a': {
        title: 'Phim AAAA',
        synopsis: 'Mô tả phim AAAA có độ dài bằng nhau.',
        posterUrl: 'https://cdn.example.com/a.jpg',
      },
      'slug-b': {
        title: 'Phim BBBB',
        synopsis: 'Mô tả phim BBBB có độ dài bằng nhau.',
        posterUrl: 'https://cdn.example.com/b.jpg',
      },
    };

    const fetchImpl = async (url) => {
      const slug = decodeURIComponent(String(url).split('/').pop() || '');
      fetchCalls.set(slug, (fetchCalls.get(slug) || 0) + 1);
      const data = titles[slug];
      if (!data) {
        return { ok: false, status: 404, json: async () => ({}) };
      }
      return { ok: true, status: 200, json: async () => data };
    };

    server = createWebServer({
      webRoot,
      apiBaseUrl: 'http://127.0.0.1:4000',
      fetchImpl,
      ogCacheTtlMs: 60_000,
    });
    await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
    port = server.address().port;
  });

  after(async () => {
    if (server) {
      await new Promise((resolve) => server.close(resolve));
    }
    if (tmpBase) {
      await fsp.rm(tmpBase, { recursive: true, force: true });
    }
  });

  it('rejects sibling-prefix path traversal in helper and HTTP handler', async () => {
    assert.equal(resolveSafeWebPath(webRoot, '../web-old/secret.txt'), null);
    assert.equal(resolveSafeWebPath(webRoot, '..\\web-old\\secret.txt'), null);
    assert.equal(resolveSafeWebPath(webRoot, '/assets/../../web-old/secret.txt'), null);
    assert.equal(resolveSafeWebPath(webRoot, '/index.html'), path.join(webRoot, 'index.html'));

    const resRaw = await rawRequest(port, '/../web-old/secret.txt');
    assert.equal(resRaw.status, 403);
    assert.equal(resRaw.body.includes('TOP_SECRET'), false);

    const resEncoded = await rawRequest(port, '/%2e%2e/web-old/secret.txt');
    assert.equal(resEncoded.status, 403);
    assert.equal(resEncoded.body.includes('TOP_SECRET'), false);
  });

  it('applies full security headers on HTML and static files', async () => {
    const res = await rawRequest(port, '/');
    assert.equal(res.status, 200);
    for (const [headerName, expectedValue] of Object.entries(SECURITY_HEADERS)) {
      assert.equal(res.headers[headerName.toLowerCase()], expectedValue);
    }

    const vendorRes = await rawRequest(port, '/vendor/hls.min.js');
    assert.equal(vendorRes.status, 200);
    assert.equal(vendorRes.headers['x-content-type-options'], 'nosniff');
    assert.equal(vendorRes.headers['x-frame-options'], 'SAMEORIGIN');
  });

  it('allows same-origin microphone in Permissions-Policy while blocking camera and geolocation', async () => {
    const policy = SECURITY_HEADERS['Permissions-Policy'];
    assert.equal(policy, 'camera=(), microphone=(self), geolocation=()');

    const htmlRes = await rawRequest(port, '/');
    assert.equal(htmlRes.status, 200);
    assert.equal(
      htmlRes.headers['permissions-policy'],
      'camera=(), microphone=(self), geolocation=()'
    );
    assert.match(htmlRes.headers['permissions-policy'], /\bmicrophone=\(self\)/);
    assert.match(htmlRes.headers['permissions-policy'], /\bcamera=\(\)/);
    assert.match(htmlRes.headers['permissions-policy'], /\bgeolocation=\(\)/);
  });

  it('serves service worker, bootstrap, and index with no-store and immutable for vendor/canvaskit', async () => {
    const swRes = await rawRequest(port, '/flutter_service_worker.js');
    assert.equal(swRes.status, 200);
    assert.equal(swRes.headers['cache-control'], 'no-store, must-revalidate');

    const customSwRes = await rawRequest(port, '/sw.js');
    assert.equal(customSwRes.status, 200);
    assert.equal(customSwRes.headers['cache-control'], 'no-store, must-revalidate');
    assert.equal(customSwRes.headers['service-worker-allowed'], '/');
    assert.equal(customSwRes.headers['content-type'], 'application/javascript; charset=utf-8');
    assert.equal(
      getCacheControl(path.join(webRoot, 'sw.js'), webRoot),
      'no-store, must-revalidate'
    );

    const bootRes = await rawRequest(port, '/flutter_bootstrap.js');
    assert.equal(bootRes.status, 200);
    assert.equal(bootRes.headers['cache-control'], 'no-store, must-revalidate');

    const indexRes = await rawRequest(port, '/index.html');
    assert.equal(indexRes.status, 200);
    assert.equal(indexRes.headers['cache-control'], 'no-store, must-revalidate');

    const vendorRes = await rawRequest(port, '/vendor/hls.min.js');
    assert.equal(vendorRes.headers['cache-control'], 'public, max-age=31536000, immutable');

    const ckRes = await rawRequest(port, '/canvaskit/canvaskit.wasm');
    assert.equal(ckRes.headers['cache-control'], 'public, max-age=31536000, immutable');

    assert.equal(
      getCacheControl(path.join(webRoot, 'assets', 'app.json'), webRoot),
      'public, max-age=86400'
    );
  });

  it('computes unique SHA-256 ETags for equal-length OG titles and caches OG renders', async () => {
    const etagA = computeOgEtag(Buffer.from('<title>Phim AAAA</title>'));
    const etagB = computeOgEtag(Buffer.from('<title>Phim BBBB</title>'));
    assert.notEqual(etagA, etagB);
    assert.match(etagA, /^W\/"og-[a-f0-9]{16}"$/);

    const resA = await rawRequest(port, '/title/slug-a');
    const resB = await rawRequest(port, '/title/slug-b');
    assert.equal(resA.status, 200);
    assert.equal(resB.status, 200);
    assert.equal(resA.body.length, resB.body.length);
    assert.notEqual(resA.headers.etag, resB.headers.etag);
    assert.match(resA.body, /og:title" content="Phim AAAA"/);

    const cachedA = await rawRequest(port, '/title/slug-a', {
      'If-None-Match': resA.headers.etag,
    });
    assert.equal(cachedA.status, 304);
    assert.equal(fetchCalls.get('slug-a'), 1);
  });
});

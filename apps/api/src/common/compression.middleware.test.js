import assert from 'node:assert/strict';
import http from 'node:http';
import test from 'node:test';
import zlib from 'node:zlib';
import express from 'express';
import {
  computeWeakEtag,
  isCompressibleContentType,
  jsonCompressionMiddleware,
  matchesIfNoneMatch,
  selectEncoding,
} from './compression.middleware.js';

function rawRequest(port, reqPath, { method = 'GET', headers = {} } = {}) {
  return new Promise((resolve, reject) => {
    const req = http.request(
      {
        host: '127.0.0.1',
        port,
        path: reqPath,
        method,
        headers,
      },
      (res) => {
        const chunks = [];
        res.on('data', (chunk) => chunks.push(chunk));
        res.on('end', () => {
          resolve({
            status: res.statusCode,
            headers: res.headers,
            body: Buffer.concat(chunks),
          });
        });
      }
    );
    req.on('error', reject);
    req.end();
  });
}

test('helper functions handle weak ETag, If-None-Match lists, Accept-Encoding negotiation, and content types', () => {
  const etag = computeWeakEtag(Buffer.from('{"ok":true}', 'utf8'));
  assert.match(etag, /^W\/"11-[a-f0-9]{16}"$/);
  assert.equal(matchesIfNoneMatch(etag, etag), true);
  assert.equal(matchesIfNoneMatch(`"other", ${etag}`, etag), true);
  assert.equal(matchesIfNoneMatch(etag.replace(/^W\//, ''), etag), true);
  assert.equal(matchesIfNoneMatch('*', etag), true);
  assert.equal(matchesIfNoneMatch('W/"99-0000000000000000"', etag), false);

  assert.equal(selectEncoding('gzip, deflate, br'), 'br');
  assert.equal(selectEncoding('br, gzip'), 'br');
  assert.equal(selectEncoding('gzip, deflate'), 'gzip');
  assert.equal(selectEncoding('br;q=0, gzip;q=0.8'), 'gzip');
  assert.equal(selectEncoding('br;q=0, gzip;q=0'), null);
  assert.equal(selectEncoding('identity'), null);

  assert.equal(isCompressibleContentType('application/json; charset=utf-8'), true);
  assert.equal(isCompressibleContentType('text/vtt; charset=utf-8'), true);
  assert.equal(isCompressibleContentType('application/vnd.apple.mpegurl'), true);
  assert.equal(isCompressibleContentType('application/x-mpegurl'), true);
  assert.equal(isCompressibleContentType('text/plain'), true);
  assert.equal(isCompressibleContentType('text/html; charset=utf-8'), true);
  assert.equal(isCompressibleContentType('text/event-stream'), false);
  assert.equal(isCompressibleContentType('application/octet-stream'), false);
  assert.equal(isCompressibleContentType('image/jpeg'), false);
});

test('jsonCompressionMiddleware handles ETag/304, Brotli preference, gzip fallback, WebVTT/m3u8, and small-body bypass', async () => {
  const app = express();
  app.use(jsonCompressionMiddleware);

  const largeJson = {
    items: Array.from({ length: 80 }, (_, index) => ({
      id: `item-${index}`,
      title: `Movie Title Number ${index} With Detailed Description`,
    })),
  };
  const smallJson = { ok: true, count: 3 };
  const largeVtt = [
    'WEBVTT',
    '',
    ...Array.from(
      { length: 60 },
      (_, idx) =>
        `${idx + 1}\n00:00:${String(idx % 60).padStart(2, '0')}.000 --> 00:00:${String((idx + 1) % 60).padStart(2, '0')}.500\nXin chào đây là dòng phụ đề tiếng Việt số ${idx + 1}\n`
    ),
  ].join('\n');
  const largeM3u8 = [
    '#EXTM3U',
    '#EXT-X-VERSION:3',
    '#EXT-X-TARGETDURATION:6',
    ...Array.from({ length: 80 }, (_, idx) => `#EXTINF:6.000,\nhttps://cdn.example.com/hls/seg-${idx}.ts`),
    '#EXT-X-ENDLIST',
  ].join('\n');
  const binaryPayload = Buffer.alloc(4096, 0xab);

  app.get('/large-json', (_req, res) => res.json(largeJson));
  app.get('/small-json', (_req, res) => res.json(smallJson));
  app.get('/subtitle.vtt', (_req, res) => {
    res.setHeader('Content-Type', 'text/vtt; charset=utf-8');
    res.status(200).send(largeVtt);
  });
  app.get('/playlist.m3u8', (_req, res) => {
    res.setHeader('Content-Type', 'application/vnd.apple.mpegurl');
    res.status(200).send(largeM3u8);
  });
  app.get('/binary.bin', (_req, res) => {
    res.setHeader('Content-Type', 'application/octet-stream');
    res.status(200).send(binaryPayload);
  });

  const server = http.createServer(app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();

  try {
    const brRes = await rawRequest(port, '/large-json', {
      headers: { 'Accept-Encoding': 'gzip, deflate, br' },
    });
    assert.equal(brRes.status, 200);
    assert.equal(brRes.headers['content-encoding'], 'br');
    assert.match(brRes.headers.etag || '', /^W\/"\d+-[a-f0-9]{16}"$/);
    assert.match(brRes.headers.vary || '', /Accept-Encoding/i);
    assert.deepEqual(JSON.parse(zlib.brotliDecompressSync(brRes.body).toString('utf8')), largeJson);

    const notModRes = await rawRequest(port, '/large-json', {
      headers: {
        'Accept-Encoding': 'br, gzip',
        'If-None-Match': brRes.headers.etag,
      },
    });
    assert.equal(notModRes.status, 304);
    assert.equal(notModRes.headers.etag, brRes.headers.etag);
    assert.match(notModRes.headers.vary || '', /Accept-Encoding/i);
    assert.equal(notModRes.body.length, 0);

    const commaNotMod = await rawRequest(port, '/large-json', {
      headers: {
        'If-None-Match': `W/"1-0000000000000000", ${brRes.headers.etag.replace(/^W\//, '')}`,
      },
    });
    assert.equal(commaNotMod.status, 304);
    assert.equal(commaNotMod.body.length, 0);

    const gzipRes = await rawRequest(port, '/large-json', {
      headers: { 'Accept-Encoding': 'gzip' },
    });
    assert.equal(gzipRes.status, 200);
    assert.equal(gzipRes.headers['content-encoding'], 'gzip');
    assert.equal(gzipRes.headers.etag, brRes.headers.etag);
    assert.deepEqual(JSON.parse(zlib.gunzipSync(gzipRes.body).toString('utf8')), largeJson);

    const smallRes = await rawRequest(port, '/small-json', {
      headers: { 'Accept-Encoding': 'br, gzip' },
    });
    assert.equal(smallRes.status, 200);
    assert.equal(smallRes.headers['content-encoding'], undefined);
    assert.match(smallRes.headers.etag || '', /^W\/"\d+-[a-f0-9]{16}"$/);
    assert.deepEqual(JSON.parse(smallRes.body.toString('utf8')), smallJson);

    const small304 = await rawRequest(port, '/small-json', {
      headers: { 'If-None-Match': smallRes.headers.etag },
    });
    assert.equal(small304.status, 304);
    assert.equal(small304.body.length, 0);

    const vttBrRes = await rawRequest(port, '/subtitle.vtt', {
      headers: { 'Accept-Encoding': 'br, gzip' },
    });
    assert.equal(vttBrRes.status, 200);
    assert.equal(vttBrRes.headers['content-encoding'], 'br');
    assert.match(vttBrRes.headers.etag || '', /^W\/"\d+-[a-f0-9]{16}"$/);
    assert.equal(zlib.brotliDecompressSync(vttBrRes.body).toString('utf8'), largeVtt);

    const vttGzipRes = await rawRequest(port, '/subtitle.vtt', {
      headers: { 'Accept-Encoding': 'gzip' },
    });
    assert.equal(vttGzipRes.status, 200);
    assert.equal(vttGzipRes.headers['content-encoding'], 'gzip');
    assert.equal(zlib.gunzipSync(vttGzipRes.body).toString('utf8'), largeVtt);

    const vtt304 = await rawRequest(port, '/subtitle.vtt', {
      headers: { 'If-None-Match': vttBrRes.headers.etag },
    });
    assert.equal(vtt304.status, 304);

    const m3u8Res = await rawRequest(port, '/playlist.m3u8', {
      headers: { 'Accept-Encoding': 'br, gzip' },
    });
    assert.equal(m3u8Res.status, 200);
    assert.equal(m3u8Res.headers['content-encoding'], 'br');
    assert.equal(zlib.brotliDecompressSync(m3u8Res.body).toString('utf8'), largeM3u8);

    const binRes = await rawRequest(port, '/binary.bin', {
      headers: { 'Accept-Encoding': 'br, gzip' },
    });
    assert.equal(binRes.status, 200);
    assert.equal(binRes.headers['content-encoding'], undefined);
    assert.equal(binRes.body.length, binaryPayload.length);

    const uncompressedLargeJson = await rawRequest(port, '/large-json');
    assert.equal(uncompressedLargeJson.status, 200);
    assert.equal(uncompressedLargeJson.headers['content-encoding'], undefined);
    assert.match(uncompressedLargeJson.headers.vary || '', /Accept-Encoding/i);
    assert.deepEqual(JSON.parse(uncompressedLargeJson.body.toString('utf8')), largeJson);

    const uncompressedLargeVtt = await rawRequest(port, '/subtitle.vtt');
    assert.equal(uncompressedLargeVtt.status, 200);
    assert.equal(uncompressedLargeVtt.headers['content-encoding'], undefined);
    assert.match(uncompressedLargeVtt.headers.vary || '', /Accept-Encoding/i);
    assert.equal(uncompressedLargeVtt.body.toString('utf8'), largeVtt);
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
});

test('jsonCompressionMiddleware serializes JSON only once for uncompressed responses and guards destroyed async responses', async () => {
  const app = express();
  app.use(jsonCompressionMiddleware);

  let smallSerializeCount = 0;
  let largeSerializeCount = 0;

  app.get('/once-small', (_req, res) => {
    res.json({
      toJSON() {
        smallSerializeCount += 1;
        return { ok: true };
      },
    });
  });

  app.get('/once-large', (_req, res) => {
    res.json({
      toJSON() {
        largeSerializeCount += 1;
        return { pad: 'x'.repeat(3000) };
      },
    });
  });

  const server = http.createServer(app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();

  try {
    const smallRes = await rawRequest(port, '/once-small', {
      headers: { 'Accept-Encoding': 'br, gzip' },
    });
    assert.equal(smallRes.status, 200);
    assert.equal(smallSerializeCount, 1);

    const largeRes = await rawRequest(port, '/once-large');
    assert.equal(largeRes.status, 200);
    assert.match(largeRes.headers.vary || '', /Accept-Encoding/i);
    assert.equal(largeSerializeCount, 1);

    let endCalls = 0;
    const fakeReq = { method: 'GET', headers: { 'accept-encoding': 'gzip' }, app: { get: () => undefined } };
    const fakeHeaders = new Map();
    const fakeRes = {
      statusCode: 200,
      headersSent: false,
      writableEnded: false,
      destroyed: false,
      getHeader: (k) => fakeHeaders.get(k.toLowerCase()),
      setHeader: (k, v) => fakeHeaders.set(k.toLowerCase(), v),
      removeHeader: (k) => fakeHeaders.delete(k.toLowerCase()),
      json: () => fakeRes,
      send: () => fakeRes,
      end: () => {
        endCalls += 1;
      },
    };
    jsonCompressionMiddleware(fakeReq, fakeRes, () => {});
    fakeRes.json({ blob: 'a'.repeat(4000) });
    fakeRes.destroyed = true;
    await new Promise((resolve) => setTimeout(resolve, 40));
    assert.equal(endCalls, 0);
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
});

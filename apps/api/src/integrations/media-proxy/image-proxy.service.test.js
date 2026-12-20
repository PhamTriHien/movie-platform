import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import dns from 'node:dns/promises';
import http from 'node:http';
import test from 'node:test';
import sharp from 'sharp';
import { createApp } from '../../app.js';
import { clearSsrfDnsCache } from '../../common/ssrf.js';
import { clearImageProxyCache, proxyRemoteImage } from './image-proxy.service.js';

function expectedEtag(key, byteLength) {
  const digest = crypto.createHash('sha1').update(`${key}:${byteLength}`).digest('hex').slice(0, 16);
  return `"${digest}"`;
}

async function createSamplePng(width = 64, height = 64) {
  return sharp({
    create: {
      width,
      height,
      channels: 4,
      background: { r: 24, g: 120, b: 220, alpha: 1 },
    },
  })
    .png()
    .toBuffer();
}

function stubNetwork(fetchImpl) {
  const originalLookup = dns.lookup;
  const originalFetch = globalThis.fetch;
  clearSsrfDnsCache();
  clearImageProxyCache();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
  globalThis.fetch = fetchImpl;

  return () => {
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    clearSsrfDnsCache();
    clearImageProxyCache();
  };
}

test('split caches isolate resized WebP variants from raw eviction and emit ETags', async () => {
  const samplePng = await createSamplePng();
  const fetchCounts = new Map();
  const restore = stubNetwork(async (url) => {
    const key = String(url);
    fetchCounts.set(key, (fetchCounts.get(key) || 0) + 1);
    return new Response(samplePng, {
      status: 200,
      headers: { 'content-type': 'image/png' },
    });
  });

  try {
    const hotUrl = 'https://images.example.com/hot.png';
    const resized = await proxyRemoteImage(hotUrl, { width: 120 });
    const variantKey = `${hotUrl}|w=120|h=0|fit=inside|q=82`;

    assert.equal(resized.contentType, 'image/webp');
    assert.equal(resized.cacheControl, 'public, max-age=604800, immutable');
    assert.equal(resized.etag, expectedEtag(variantKey, resized.buffer.byteLength));
    assert.equal(fetchCounts.get(hotUrl), 1);

    const firstRawUrl = 'https://images.example.com/raw-0.png';
    const firstRaw = await proxyRemoteImage(firstRawUrl);
    assert.equal(firstRaw.contentType, 'image/png');
    assert.equal(firstRaw.cacheControl, 'public, max-age=86400');
    assert.equal(firstRaw.etag, expectedEtag(firstRawUrl, firstRaw.buffer.byteLength));

    for (let i = 1; i < 160; i += 1) {
      await proxyRemoteImage(`https://images.example.com/raw-${i}.png`);
    }

    const resizedAgain = await proxyRemoteImage(hotUrl, { width: 120 });
    assert.equal(resizedAgain.etag, resized.etag);
    assert.equal(fetchCounts.get(hotUrl), 1);

    await proxyRemoteImage(firstRawUrl);
    assert.equal(fetchCounts.get(firstRawUrl), 2);
  } finally {
    restore();
  }
});

test('fetch and sharp transform semaphores bound peak concurrency', async () => {
  const samplePng = await createSamplePng(400, 400);
  let activeFetches = 0;
  let peakFetches = 0;

  const restore = stubNetwork(async () => {
    activeFetches += 1;
    peakFetches = Math.max(peakFetches, activeFetches);
    await new Promise((resolve) => setTimeout(resolve, 30));
    activeFetches -= 1;
    return new Response(samplePng, {
      status: 200,
      headers: { 'content-type': 'image/png' },
    });
  });

  try {
    await Promise.all(
      Array.from({ length: 20 }, (_, idx) =>
        proxyRemoteImage(`https://images.example.com/burst-${idx}.png`)
      )
    );
    assert.equal(peakFetches, 12);

    const transformUrl = 'https://images.example.com/transform-source.png';
    await proxyRemoteImage(transformUrl);

    let peakSharpOps = 0;
    const sampler = setInterval(() => {
      const counters = sharp.counters();
      peakSharpOps = Math.max(peakSharpOps, counters.process + counters.queue);
    }, 1);

    try {
      const outputs = await Promise.all(
        Array.from({ length: 12 }, (_, idx) =>
          proxyRemoteImage(transformUrl, { width: 120 + idx * 8, quality: 80 })
        )
      );
      assert.equal(outputs.length, 12);
      for (const output of outputs) {
        assert.equal(output.contentType, 'image/webp');
      }
      assert.ok(peakSharpOps <= 3, `expected sharp ops <= 3, observed ${peakSharpOps}`);
    } finally {
      clearInterval(sampler);
    }
  } finally {
    restore();
  }
});

test('fetchImagePayload enforces a shared 12s deadline across redirects', async () => {
  const originalDateNow = Date.now;
  const originalTimeout = AbortSignal.timeout;
  let fakeNow = 1_000_000;
  const observedTimeouts = [];

  Date.now = () => fakeNow;
  AbortSignal.timeout = (ms) => {
    observedTimeouts.push(ms);
    return originalTimeout.call(AbortSignal, ms);
  };

  let hop = 0;
  const restore = stubNetwork(async () => {
    hop += 1;
    fakeNow += 5_000;
    return new Response(null, {
      status: 302,
      headers: { location: `https://images.example.com/hop-${hop}.png` },
    });
  });

  try {
    await assert.rejects(
      () => proxyRemoteImage('https://images.example.com/start.png'),
      (err) => err?.statusCode === 504
    );
    assert.deepEqual(observedTimeouts, [12_000, 7_000, 2_000]);
  } finally {
    restore();
    Date.now = originalDateNow;
    AbortSignal.timeout = originalTimeout;
  }
});

test('GET /v1/catalog/image-proxy returns 304 on matching If-None-Match', async () => {
  const samplePng = await createSamplePng();
  const realFetch = globalThis.fetch;
  let upstreamFetches = 0;

  const targetUrl = 'https://images.example.com/poster.png';
  const restore = stubNetwork(async (url, init) => {
    if (String(url).startsWith('http://127.0.0.1:')) {
      return realFetch(url, init);
    }
    upstreamFetches += 1;
    return new Response(samplePng, {
      status: 200,
      headers: { 'content-type': 'image/png' },
    });
  });

  const app = createApp();
  const server = http.createServer(app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const address = server.address();
  const endpoint = `http://127.0.0.1:${address.port}/v1/catalog/image-proxy?url=${encodeURIComponent(targetUrl)}&w=64`;

  try {
    const first = await realFetch(endpoint);
    assert.equal(first.status, 200);
    assert.equal(first.headers.get('content-type'), 'image/webp');
    assert.equal(first.headers.get('cache-control'), 'public, max-age=604800, immutable');
    assert.equal(first.headers.get('access-control-allow-origin'), '*');
    assert.equal(first.headers.get('cross-origin-resource-policy'), 'cross-origin');
    const etag = first.headers.get('etag');
    assert.match(etag || '', /^"[0-9a-f]{16}"$/);
    assert.ok((await first.arrayBuffer()).byteLength > 0);

    const exactMatch = await realFetch(endpoint, { headers: { 'If-None-Match': etag } });
    assert.equal(exactMatch.status, 304);
    assert.equal(exactMatch.headers.get('etag'), etag);
    assert.equal(exactMatch.headers.get('cache-control'), 'public, max-age=604800, immutable');
    assert.equal(exactMatch.headers.get('access-control-allow-origin'), '*');
    assert.equal(exactMatch.headers.get('cross-origin-resource-policy'), 'cross-origin');
    assert.equal((await exactMatch.arrayBuffer()).byteLength, 0);

    const weakListMatch = await realFetch(endpoint, {
      headers: { 'If-None-Match': `"other", W/${etag}` },
    });
    assert.equal(weakListMatch.status, 304);
    assert.equal((await weakListMatch.arrayBuffer()).byteLength, 0);

    const mismatch = await realFetch(endpoint, { headers: { 'If-None-Match': '"0000000000000000"' } });
    assert.equal(mismatch.status, 200);
    assert.ok((await mismatch.arrayBuffer()).byteLength > 0);

    assert.equal(upstreamFetches, 1);
  } finally {
    await new Promise((resolve) => server.close(resolve));
    restore();
  }
});

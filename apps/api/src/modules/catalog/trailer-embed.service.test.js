import assert from 'node:assert/strict';
import http from 'node:http';
import test from 'node:test';
import { createApp } from '../../app.js';
import {
  extractYouTubeVideoId,
  renderTrailerEmbedHtml,
  resolveTrailerEmbedUrl,
} from './trailer-embed.service.js';

test('trailer-embed.service extracts YouTube IDs and resolves safe embed URLs', () => {
  assert.equal(
    extractYouTubeVideoId('https://www.youtube.com/watch?v=oQwCYDTFvBI'),
    'oQwCYDTFvBI'
  );
  assert.equal(
    extractYouTubeVideoId('https://youtu.be/dQw4w9WgXcQ?t=10'),
    'dQw4w9WgXcQ'
  );
  assert.equal(
    extractYouTubeVideoId('https://www.youtube.com/shorts/AbCdEf12345'),
    'AbCdEf12345'
  );
  assert.equal(
    extractYouTubeVideoId('https://www.youtube-nocookie.com/embed/oQwCYDTFvBI'),
    'oQwCYDTFvBI'
  );
  assert.equal(extractYouTubeVideoId('javascript:alert(1)'), null);

  assert.equal(
    resolveTrailerEmbedUrl('https://www.youtube.com/watch?v=oQwCYDTFvBI'),
    'https://www.youtube-nocookie.com/embed/oQwCYDTFvBI?autoplay=1&rel=0&playsinline=1&modestbranding=1'
  );
  assert.equal(
    resolveTrailerEmbedUrl('https://vimeo.com/76979871'),
    'https://player.vimeo.com/video/76979871?autoplay=1&dnt=1'
  );
  assert.equal(
    resolveTrailerEmbedUrl('https://www.dailymotion.com/video/x8abcde_trailer'),
    'https://geo.dailymotion.com/player.html?video=x8abcde'
  );
  assert.equal(
    resolveTrailerEmbedUrl('https://dai.ly/x8abcde'),
    'https://geo.dailymotion.com/player.html?video=x8abcde'
  );
  assert.equal(
    resolveTrailerEmbedUrl('https://example.com/custom/embed/clip-1'),
    'https://example.com/custom/embed/clip-1'
  );

  assert.equal(resolveTrailerEmbedUrl('javascript:alert(1)'), null);
  assert.equal(resolveTrailerEmbedUrl('https://example.com/watch?id=1'), null);

  const html = renderTrailerEmbedHtml(
    'https://www.youtube-nocookie.com/embed/oQwCYDTFvBI?a=1&b="bad"'
  );
  assert.match(html, /<!DOCTYPE html>/);
  assert.match(html, /oQwCYDTFvBI\?a=1&amp;b=&quot;bad&quot;/);
  assert.doesNotMatch(html, /"bad"/);
});

test('GET /v1/catalog/trailer-embed renders safe HTML with frame-src CSP and validates URLs', async () => {
  const app = createApp();
  const server = http.createServer(app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const address = server.address();
  const baseUrl = `http://127.0.0.1:${address.port}`;

  try {
    const validResp = await fetch(
      `${baseUrl}/v1/catalog/trailer-embed?url=${encodeURIComponent(
        'https://www.youtube.com/watch?v=oQwCYDTFvBI'
      )}`
    );
    assert.equal(validResp.status, 200);
    assert.match(validResp.headers.get('content-type') || '', /^text\/html/);
    assert.match(
      validResp.headers.get('content-security-policy') || '',
      /frame-src https:\/\/www\.youtube-nocookie\.com/
    );
    const body = await validResp.text();
    assert.match(
      body,
      /src="https:\/\/www\.youtube-nocookie\.com\/embed\/oQwCYDTFvBI\?autoplay=1&amp;rel=0&amp;playsinline=1&amp;modestbranding=1"/
    );

    const missingResp = await fetch(`${baseUrl}/v1/catalog/trailer-embed`);
    assert.equal(missingResp.status, 400);

    const unsupportedResp = await fetch(
      `${baseUrl}/v1/catalog/trailer-embed?url=${encodeURIComponent(
        'https://evil.example.com/phish'
      )}`
    );
    assert.equal(unsupportedResp.status, 400);
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
});

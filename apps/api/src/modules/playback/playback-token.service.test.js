import assert from 'node:assert/strict';
import test from 'node:test';
import {
  signDrmToken,
  signHlsProxyToken,
  verifyDrmToken,
  verifyHlsProxyToken,
} from './playback-token.service.js';

const TEST_SECRET = 'test-playback-signing-secret-32-bytes';

test('signHlsProxyToken and verifyHlsProxyToken round-trip valid claims', () => {
  const token = signHlsProxyToken(
    {
      url: 'https://cdn.example.com/stream/master.m3u8',
      episodeId: '50000000-0000-0000-0000-000000000002',
    },
    { secret: TEST_SECRET, ttlSeconds: 120 }
  );

  const verified = verifyHlsProxyToken(token, { secret: TEST_SECRET });
  assert.equal(verified.typ, 'hls');
  assert.equal(verified.url, 'https://cdn.example.com/stream/master.m3u8');
  assert.equal(verified.episodeId, '50000000-0000-0000-0000-000000000002');
});

test('verifyHlsProxyToken rejects tampered signature and wrong token type', () => {
  const hlsToken = signHlsProxyToken(
    { url: 'https://cdn.example.com/stream/master.m3u8' },
    { secret: TEST_SECRET, ttlSeconds: 120 }
  );
  const [payload, sig] = hlsToken.split('.');
  const tampered = `${payload}.${sig.slice(0, -1)}${sig.endsWith('a') ? 'b' : 'a'}`;

  assert.throws(() => verifyHlsProxyToken(tampered, { secret: TEST_SECRET }), {
    statusCode: 401,
  });

  assert.throws(() => verifyDrmToken(hlsToken, { secret: TEST_SECRET }), {
    statusCode: 401,
  });
});

test('signDrmToken and verifyDrmToken enforce expiration', () => {
  const expiredToken = signDrmToken(
    { licenseUrl: 'https://license.example.com/widevine' },
    { secret: TEST_SECRET, ttlSeconds: -10 }
  );

  assert.throws(() => verifyDrmToken(expiredToken, { secret: TEST_SECRET }), {
    statusCode: 401,
  });
});

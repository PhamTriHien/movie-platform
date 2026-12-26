import assert from 'node:assert/strict';
import dns from 'node:dns/promises';
import test from 'node:test';
import { HttpError } from '../../common/errors.js';
import {
  clearSsrfDnsCache,
  fetchWithSafeRedirects,
  isBlockedIpv6,
  readBufferWithLimit,
} from '../../common/ssrf.js';
import {
  damerauLevenshteinBounded,
  fetchJsonWithTimeout,
  fetchSafeJson,
  fetchWithTimeout,
  probeDirectStreamPlayable,
  foldCjkVariants,
  getProviderEffectiveTimeoutMs,
  getProviderHealthSummary,
  getProviderPriorityScore,
  matchesSearchKeyword,
  normalizeSearchText,
  recordProviderFailure,
  recordProviderSuccess,
  resetProviderHealthForTests,
  runWithProviderCircuit,
  shouldSkipProvider,
} from './provider-utils.js';

test('provider circuit breaker opens after 3 failures, backs off exponentially up to 5m, and recovers after half-open probe', () => {
  resetProviderHealthForTests();
  const t0 = 1_700_000_000_000;

  assert.equal(shouldSkipProvider('suoni', t0), false);
  recordProviderFailure('suoni', 'timeout', t0);
  recordProviderFailure('suoni', 'HTTP 502', t0 + 100);
  assert.equal(shouldSkipProvider('suoni', t0 + 200), false);

  recordProviderFailure('suoni', 'HTTP 503', t0 + 300);
  assert.equal(shouldSkipProvider('suoni', t0 + 301), true);

  let summary = getProviderHealthSummary(t0 + 1000);
  assert.equal(summary.suoni.state, 'open');
  assert.equal(summary.suoni.failures, 3);
  assert.equal(summary.suoni.consecutiveFailures, 3);
  assert.equal(summary.suoni.openUntil, t0 + 300 + 30_000);
  assert.equal(getProviderPriorityScore('suoni', t0 + 1000), 0);

  const halfOpenTime1 = t0 + 300 + 30_000;
  assert.equal(shouldSkipProvider('suoni', halfOpenTime1), false);
  assert.equal(getProviderHealthSummary(halfOpenTime1).suoni.state, 'half-open');
  assert.equal(getProviderEffectiveTimeoutMs('suoni', 10_000, halfOpenTime1), 4000);

  recordProviderFailure('suoni', 'probe failed', halfOpenTime1 + 50);
  assert.equal(shouldSkipProvider('suoni', halfOpenTime1 + 100), true);
  assert.equal(
    getProviderHealthSummary(halfOpenTime1 + 100).suoni.openUntil,
    halfOpenTime1 + 50 + 60_000
  );

  const halfOpenTime2 = halfOpenTime1 + 50 + 60_000;
  recordProviderFailure('suoni', 'probe failed 2', halfOpenTime2);
  assert.equal(
    getProviderHealthSummary(halfOpenTime2 + 10).suoni.openUntil,
    halfOpenTime2 + 120_000
  );

  const halfOpenTime3 = halfOpenTime2 + 120_000;
  recordProviderFailure('suoni', 'probe failed 3', halfOpenTime3);
  assert.equal(
    getProviderHealthSummary(halfOpenTime3 + 10).suoni.openUntil,
    halfOpenTime3 + 240_000
  );

  const halfOpenTime4 = halfOpenTime3 + 240_000;
  recordProviderFailure('suoni', 'probe failed 4', halfOpenTime4);
  assert.equal(
    getProviderHealthSummary(halfOpenTime4 + 10).suoni.openUntil,
    halfOpenTime4 + 300_000
  );

  const halfOpenTime5 = halfOpenTime4 + 300_000;
  recordProviderFailure('suoni', 'probe failed 5', halfOpenTime5);
  assert.equal(
    getProviderHealthSummary(halfOpenTime5 + 10).suoni.openUntil,
    halfOpenTime5 + 300_000
  );

  const recoveryTime = halfOpenTime5 + 300_000;
  assert.equal(shouldSkipProvider('suoni', recoveryTime), false);
  recordProviderSuccess('suoni', 180, recoveryTime + 20);
  summary = getProviderHealthSummary(recoveryTime + 20);
  assert.equal(summary.suoni.state, 'closed');
  assert.equal(summary.suoni.consecutiveFailures, 0);
  assert.equal(summary.suoni.openUntil, 0);
  assert.equal(summary.suoni.emaLatencyMs, 180);

  resetProviderHealthForTests();
});

test('EMA latency updates smoothly and ranks fast healthy providers ahead of slow or degraded providers', () => {
  resetProviderHealthForTests();
  const now = 1_700_000_500_000;

  recordProviderSuccess('fast-node', 120, now);
  recordProviderSuccess('fast-node', 200, now + 10);
  recordProviderSuccess('fast-node', 160, now + 20);

  recordProviderSuccess('slow-node', 3200, now);
  recordProviderSuccess('slow-node', 3600, now + 10);

  recordProviderSuccess('flaky-node', 300, now);
  recordProviderFailure('flaky-node', 'HTTP 502', now + 10);

  const summary = getProviderHealthSummary(now + 30);
  assert.equal(summary['fast-node'].emaLatencyMs, Math.round((120 * 0.75 + 200 * 0.25) * 0.75 + 160 * 0.25));
  assert.ok(getProviderPriorityScore('fast-node', now + 30) > getProviderPriorityScore('unknown-node', now + 30));
  assert.ok(getProviderPriorityScore('fast-node', now + 30) > getProviderPriorityScore('slow-node', now + 30));
  assert.ok(getProviderPriorityScore('slow-node', now + 30) > getProviderPriorityScore('flaky-node', now + 30));

  const fastTimeout = getProviderEffectiveTimeoutMs('fast-node', 10_000, now + 30);
  const slowTimeout = getProviderEffectiveTimeoutMs('slow-node', 10_000, now + 30);
  assert.ok(fastTimeout < slowTimeout);
  assert.ok(fastTimeout >= 2500);
  assert.equal(slowTimeout, 10_000);

  resetProviderHealthForTests();
});

test('fetchJsonWithTimeout automatically tracks circuit health, skips open providers, and ignores 404 for outage count', async () => {
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  resetProviderHealthForTests();
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];

  let calls = 0;
  globalThis.fetch = async (url) => {
    calls += 1;
    const u = String(url);
    if (u.includes('/missing')) {
      return new Response('not found', { status: 404 });
    }
    if (u.includes('/broken')) {
      return new Response('bad gateway', { status: 502 });
    }
    return new Response(JSON.stringify({ ok: true }), {
      status: 200,
      headers: { 'content-type': 'application/json' },
    });
  };

  try {
    await assert.rejects(
      () => fetchJsonWithTimeout('https://alpha.test/missing', { providerKey: 'alpha' }),
      (err) => err instanceof HttpError && err.statusCode === 404
    );
    assert.equal(shouldSkipProvider('alpha'), false);
    assert.equal(getProviderHealthSummary().alpha, undefined);

    for (let i = 0; i < 3; i += 1) {
      await assert.rejects(
        () => fetchSafeJson('https://alpha.test/broken', { providerKey: 'alpha' }),
        (err) => err instanceof HttpError && err.statusCode === 502
      );
    }
    assert.equal(shouldSkipProvider('alpha'), true);
    const callsBeforeSkip = calls;

    await assert.rejects(
      () => fetchSafeJson('https://alpha.test/ok', { providerKey: 'alpha' }),
      (err) => err instanceof HttpError && err.statusCode === 503
    );
    assert.equal(calls, callsBeforeSkip);

    const fallback = await runWithProviderCircuit('alpha', () => fetchSafeJson('https://alpha.test/ok'), {
      fallbackValue: { items: [] },
      rethrow: false,
    });
    assert.deepEqual(fallback, { items: [] });
    assert.equal(calls, callsBeforeSkip);

    const okPayload = await fetchJsonWithTimeout('https://beta.test/ok', { providerKey: 'beta' });
    assert.deepEqual(okPayload, { ok: true });
    assert.equal(getProviderHealthSummary().beta.successes, 1);
  } finally {
    globalThis.fetch = originalFetch;
    dns.lookup = originalLookup;
    resetProviderHealthForTests();
  }
});

test('CJK variant folding and bounded Damerau-Levenshtein fuzzy matching handle typos without short-token false positives', () => {
  assert.equal(foldCjkVariants('慶餘年'), '庆余年');
  assert.equal(foldCjkVariants('進擊的巨人'), '进击的巨人');
  assert.equal(foldCjkVariants('鬼滅之刃'), '鬼灭之刃');
  assert.equal(normalizeSearchText('鬥羅大陸'), normalizeSearchText('斗罗大陆'));

  assert.equal(damerauLevenshteinBounded('avnger', 'avenger', 1), 1);
  assert.equal(damerauLevenshteinBounded('avnegers', 'avengers', 1), 1);
  assert.equal(damerauLevenshteinBounded('nguo', 'nguoi', 1), 1);
  assert.equal(damerauLevenshteinBounded('completely', 'different', 2), 3);

  assert.equal(matchesSearchKeyword(['Người Nhện: Không Còn Nhà'], 'nguo nhen'), true);
  assert.equal(matchesSearchKeyword(['Avengers: Endgame'], 'avnger'), true);
  assert.equal(matchesSearchKeyword(['Avengers: Endgame'], 'avnegers'), true);
  assert.equal(matchesSearchKeyword(['庆余年'], '慶餘年'), true);
  assert.equal(matchesSearchKeyword(['鬼灭之刃'], '鬼滅之刃'), true);

  assert.equal(matchesSearchKeyword(['Mắt Biếc'], 'cat'), false);
  assert.equal(matchesSearchKeyword(['Dune'], 'xyz'), false);
});

test('SSRF guard blocks NAT64/6to4/Teredo/site-local IPv6, validates redirect hops, and enforces streaming byte limits', async () => {
  assert.equal(isBlockedIpv6('64:ff9b::127.0.0.1'), true);
  assert.equal(isBlockedIpv6('64:ff9b:1::1'), true);
  assert.equal(isBlockedIpv6('2002:7f00:0001::'), true);
  assert.equal(isBlockedIpv6('2001:0000:4136:e378:8000:63bf:3fff:fdd2'), true);
  assert.equal(isBlockedIpv6('fec0::1'), true);
  assert.equal(isBlockedIpv6('2606:4700:4700::1111'), false);

  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  clearSsrfDnsCache();
  resetProviderHealthForTests();

  dns.lookup = async (host) => {
    if (host === 'internal.evil.test') {
      return [{ address: '127.0.0.1', family: 4 }];
    }
    return [{ address: '93.184.216.34', family: 4 }];
  };

  const seenHeadersByUrl = new Map();
  globalThis.fetch = async (url, init) => {
    const target = String(url);
    seenHeadersByUrl.set(target, init?.headers || {});
    if (target === 'https://start.example.test/hop') {
      return new Response('', {
        status: 302,
        headers: { location: 'https://cdn.other.test/final' },
      });
    }
    if (target === 'https://cdn.other.test/final') {
      return new Response('ok-body', { status: 200 });
    }
    if (target === 'https://start.example.test/to-local') {
      return new Response('', {
        status: 302,
        headers: { location: 'http://internal.evil.test/secret' },
      });
    }
    if (target === 'https://start.example.test/loop') {
      return new Response('', {
        status: 302,
        headers: { location: 'https://start.example.test/loop' },
      });
    }
    return new Response('not found', { status: 404 });
  };

  try {
    const { response, finalUrl } = await fetchWithSafeRedirects('https://start.example.test/hop', {
      headers: { Authorization: 'Bearer secret', 'X-Custom': 'keep' },
    });
    assert.equal(response.status, 200);
    assert.equal(finalUrl, 'https://cdn.other.test/final');
    assert.equal(seenHeadersByUrl.get('https://cdn.other.test/final').Authorization, undefined);
    assert.equal(seenHeadersByUrl.get('https://cdn.other.test/final')['X-Custom'], 'keep');

    await assert.rejects(
      () => fetchWithTimeout('https://start.example.test/to-local', { providerKey: 'redir-test' }),
      (err) => err instanceof HttpError && err.statusCode === 403
    );

    assert.equal(await probeDirectStreamPlayable('https://start.example.test/to-local'), false);
    assert.equal(await probeDirectStreamPlayable('https://start.example.test/hop'), true);

    await assert.rejects(
      () => fetchWithSafeRedirects('https://start.example.test/loop', { maxRedirects: 2 }),
      (err) => err instanceof HttpError && err.statusCode === 502
    );

    const smallBuf = await readBufferWithLimit(new Response('hello world'), 64);
    assert.equal(smallBuf.toString('utf8'), 'hello world');

    const chunkedStream = new ReadableStream({
      start(controller) {
        controller.enqueue(new Uint8Array(60));
        controller.enqueue(new Uint8Array(60));
        controller.close();
      },
    });
    await assert.rejects(
      () => readBufferWithLimit(new Response(chunkedStream), 100),
      (err) => err instanceof HttpError && err.statusCode === 413
    );
  } finally {
    globalThis.fetch = originalFetch;
    dns.lookup = originalLookup;
    clearSsrfDnsCache();
    resetProviderHealthForTests();
  }
});

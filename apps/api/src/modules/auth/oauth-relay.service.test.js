import assert from 'node:assert/strict';
import http from 'node:http';
import test from 'node:test';
import { createApp } from '../../app.js';
import { HttpError } from '../../common/errors.js';
import { resetRateLimitersForTests } from '../../common/security.middleware.js';
import { env } from '../../config/env.js';
import {
  cancelOAuthRelaySession,
  canLaunchSystemBrowser,
  completeOAuthRelaySession,
  createOAuthRelaySession,
  isLoopbackAddress,
  openSystemBrowserForRelaySession,
  renderOAuthCallbackHtml,
  resetOAuthRelayStoreForTests,
  waitForOAuthRelaySession,
} from './oauth-relay.service.js';

function withEnvOverrides(overrides, fn) {
  const previous = {};
  for (const key of Object.keys(overrides)) {
    previous[key] = env[key];
    env[key] = overrides[key];
  }
  const restore = () => {
    for (const key of Object.keys(overrides)) {
      env[key] = previous[key];
    }
  };
  try {
    const result = fn();
    if (result && typeof result.then === 'function') {
      return result.finally(restore);
    }
    restore();
    return result;
  } catch (err) {
    restore();
    throw err;
  }
}

test('isLoopbackAddress and canLaunchSystemBrowser normalize addresses and enforce guards', () => {
  assert.equal(isLoopbackAddress('127.0.0.1'), true);
  assert.equal(isLoopbackAddress('  ::1  '), true);
  assert.equal(isLoopbackAddress('::FFFF:127.0.0.1'), true);
  assert.equal(isLoopbackAddress('::1%lo0'), true);
  assert.equal(isLoopbackAddress('192.168.1.25'), false);
  assert.equal(isLoopbackAddress('fe80::1%eth0'), false);
  assert.equal(isLoopbackAddress(''), false);
  assert.equal(isLoopbackAddress(null), false);

  withEnvOverrides({ supabaseUrl: 'https://demo.supabase.co', nodeEnv: 'development' }, () => {
    assert.equal(canLaunchSystemBrowser({ remoteAddress: '::ffff:127.0.0.1' }), true);
    assert.equal(canLaunchSystemBrowser({ remoteAddress: '203.0.113.42' }), false);
    assert.equal(canLaunchSystemBrowser({ remoteAddress: '127.0.0.1', nodeEnv: 'production' }), false);
  });

  withEnvOverrides({ supabaseUrl: '', nodeEnv: 'development' }, () => {
    assert.equal(canLaunchSystemBrowser({ remoteAddress: '127.0.0.1' }), false);
  });
});

test('createOAuthRelaySession resolves callbackUrl and canOpenSystemBrowser, and evicts oldest at capacity', async () => {
  resetOAuthRelayStoreForTests();

  await withEnvOverrides(
    {
      port: 4123,
      apiPublicUrl: 'https://api.example.com',
      supabaseUrl: 'https://proj.supabase.co',
      nodeEnv: 'development',
    },
    async () => {
      const localSession = createOAuthRelaySession({
        req: { hostname: 'LocalHost', ip: '::1' },
      });
      assert.equal(
        localSession.callbackUrl,
        `http://127.0.0.1:4123/v1/auth/oauth/callback/${localSession.sessionId}`
      );
      assert.equal(localSession.expiresInSeconds, 300);
      assert.equal(localSession.canOpenSystemBrowser, true);
      assert.ok(localSession.pollToken.length >= 32);

      const publicSession = createOAuthRelaySession({
        req: { hostname: 'api.example.com', ip: '203.0.113.10' },
      });
      assert.equal(
        publicSession.callbackUrl,
        `https://api.example.com/v1/auth/oauth/callback/${publicSession.sessionId}`
      );
      assert.equal(publicSession.canOpenSystemBrowser, false);

      let latestSession = null;
      for (let i = 0; i < 499; i += 1) {
        latestSession = createOAuthRelaySession({
          req: { hostname: '127.0.0.1', ip: '127.0.0.1' },
        });
      }

      const firstStatus = await waitForOAuthRelaySession({
        sessionId: localSession.sessionId,
        pollToken: localSession.pollToken,
      });
      assert.deepEqual(firstStatus, { status: 'expired' });

      const latestStatus = await waitForOAuthRelaySession({
        sessionId: latestSession.sessionId,
        pollToken: latestSession.pollToken,
      });
      assert.deepEqual(latestStatus, { status: 'pending' });
    }
  );

  resetOAuthRelayStoreForTests();
});

test('waitForOAuthRelaySession wakes immediately on completion and enforces one-time pickup', async () => {
  resetOAuthRelayStoreForTests();

  const session = createOAuthRelaySession({
    req: { hostname: '127.0.0.1', ip: '127.0.0.1' },
  });

  const pendingWait = waitForOAuthRelaySession({
    sessionId: session.sessionId,
    pollToken: session.pollToken,
    waitMs: 5_000,
  });

  const completed = completeOAuthRelaySession({
    sessionId: session.sessionId,
    code: '  pkce-code-abc  ',
    error: '   ',
  });
  assert.deepEqual(completed, { ok: true, hasError: false });

  const firstPoll = await pendingWait;
  assert.deepEqual(firstPoll, {
    status: 'ready',
    code: 'pkce-code-abc',
    error: null,
    errorDescription: null,
  });

  const secondPoll = await waitForOAuthRelaySession({
    sessionId: session.sessionId,
    pollToken: session.pollToken,
  });
  assert.deepEqual(secondPoll, { status: 'expired' });

  const missingComplete = completeOAuthRelaySession({
    sessionId: session.sessionId,
    code: 'late-code',
  });
  assert.deepEqual(missingComplete, { ok: false, expired: true });

  resetOAuthRelayStoreForTests();
});

test('missing or mismatched pollToken throws HttpError(401) across relay operations', async () => {
  resetOAuthRelayStoreForTests();

  await withEnvOverrides(
    { supabaseUrl: 'https://proj.supabase.co', nodeEnv: 'development' },
    async () => {
      const session = createOAuthRelaySession({
        req: { hostname: 'localhost', ip: '127.0.0.1' },
      });

      await assert.rejects(
        () => waitForOAuthRelaySession({ sessionId: session.sessionId, pollToken: '' }),
        (err) => err instanceof HttpError && err.statusCode === 401
      );
      await assert.rejects(
        () =>
          waitForOAuthRelaySession({
            sessionId: session.sessionId,
            pollToken: 'wrong-token',
          }),
        (err) => err instanceof HttpError && err.statusCode === 401
      );

      assert.throws(
        () => cancelOAuthRelaySession({ sessionId: session.sessionId, pollToken: null }),
        (err) => err instanceof HttpError && err.statusCode === 401
      );
      assert.throws(
        () =>
          cancelOAuthRelaySession({
            sessionId: session.sessionId,
            pollToken: `${session.pollToken}x`,
          }),
        (err) => err instanceof HttpError && err.statusCode === 401
      );

      const validUrl = `https://proj.supabase.co/auth/v1/authorize?provider=google&redirect_to=${encodeURIComponent(
        session.callbackUrl
      )}`;
      await assert.rejects(
        () =>
          openSystemBrowserForRelaySession({
            sessionId: session.sessionId,
            pollToken: '   ',
            authorizeUrl: validUrl,
            remoteAddress: '127.0.0.1',
            launcher: async () => {},
          }),
        (err) => err instanceof HttpError && err.statusCode === 401
      );
      await assert.rejects(
        () =>
          openSystemBrowserForRelaySession({
            sessionId: session.sessionId,
            pollToken: 'bad-token',
            authorizeUrl: validUrl,
            remoteAddress: '127.0.0.1',
            launcher: async () => {},
          }),
        (err) => err instanceof HttpError && err.statusCode === 401
      );
    }
  );

  resetOAuthRelayStoreForTests();
});

test('openSystemBrowserForRelaySession validates target, environment, and deduplicates launches', async () => {
  resetOAuthRelayStoreForTests();

  await withEnvOverrides(
    {
      port: 4000,
      supabaseUrl: 'https://proj.supabase.co',
      nodeEnv: 'development',
    },
    async () => {
      const session = createOAuthRelaySession({
        req: { hostname: 'localhost', ip: '127.0.0.1' },
      });
      const validAuthorizeUrl = `https://proj.supabase.co/auth/v1/authorize?provider=google&redirect_to=${encodeURIComponent(
        session.callbackUrl
      )}`;
      const launchedUrls = [];
      const stubLauncher = async (url) => {
        launchedUrls.push(url);
      };

      await assert.rejects(
        () =>
          openSystemBrowserForRelaySession({
            sessionId: session.sessionId,
            pollToken: session.pollToken,
            authorizeUrl: `https://evil.example/auth/v1/authorize?redirect_to=${encodeURIComponent(
              session.callbackUrl
            )}`,
            remoteAddress: '127.0.0.1',
            launcher: stubLauncher,
          }),
        (err) => err instanceof HttpError && err.statusCode === 403
      );

      await assert.rejects(
        () =>
          openSystemBrowserForRelaySession({
            sessionId: session.sessionId,
            pollToken: session.pollToken,
            authorizeUrl:
              'https://proj.supabase.co/auth/v1/authorize?redirect_to=http://127.0.0.1:4000/other',
            remoteAddress: '127.0.0.1',
            launcher: stubLauncher,
          }),
        (err) => err instanceof HttpError && err.statusCode === 403
      );

      await assert.rejects(
        () =>
          openSystemBrowserForRelaySession({
            sessionId: session.sessionId,
            pollToken: session.pollToken,
            authorizeUrl: 'not a valid url',
            remoteAddress: '127.0.0.1',
            launcher: stubLauncher,
          }),
        (err) => err instanceof HttpError && err.statusCode === 400
      );

      await assert.rejects(
        () =>
          openSystemBrowserForRelaySession({
            sessionId: session.sessionId,
            pollToken: session.pollToken,
            authorizeUrl: validAuthorizeUrl,
            remoteAddress: '198.51.100.20',
            launcher: stubLauncher,
          }),
        (err) => err instanceof HttpError && err.statusCode === 403
      );

      await withEnvOverrides({ nodeEnv: 'production' }, async () => {
        await assert.rejects(
          () =>
            openSystemBrowserForRelaySession({
              sessionId: session.sessionId,
              pollToken: session.pollToken,
              authorizeUrl: validAuthorizeUrl,
              remoteAddress: '127.0.0.1',
              launcher: stubLauncher,
            }),
          (err) => err instanceof HttpError && err.statusCode === 403
        );
      });

      await assert.rejects(
        () =>
          openSystemBrowserForRelaySession({
            sessionId: session.sessionId,
            pollToken: session.pollToken,
            authorizeUrl: validAuthorizeUrl,
            remoteAddress: '127.0.0.1',
            launcher: async () => {
              throw new Error('launcher failure');
            },
          }),
        /launcher failure/
      );

      const firstOpen = await openSystemBrowserForRelaySession({
        sessionId: session.sessionId,
        pollToken: session.pollToken,
        authorizeUrl: validAuthorizeUrl,
        remoteAddress: '127.0.0.1',
        launcher: stubLauncher,
      });
      assert.deepEqual(firstOpen, { launched: true, alreadyOpened: false });
      assert.deepEqual(launchedUrls, [validAuthorizeUrl]);

      const secondOpen = await openSystemBrowserForRelaySession({
        sessionId: session.sessionId,
        pollToken: session.pollToken,
        authorizeUrl: validAuthorizeUrl,
        remoteAddress: '127.0.0.1',
        launcher: stubLauncher,
      });
      assert.deepEqual(secondOpen, { launched: true, alreadyOpened: true });
      assert.equal(launchedUrls.length, 1);
    }
  );

  resetOAuthRelayStoreForTests();
});

test('renderOAuthCallbackHtml renders dark Vietnamese UI and escapes XSS payloads', () => {
  const okHtml = renderOAuthCallbackHtml({ ok: true });
  assert.ok(okHtml.includes('#0B0F17'));
  assert.ok(okHtml.includes('Đăng nhập thành công'));
  assert.ok(okHtml.includes('Bạn có thể đóng tab này và quay lại ứng dụng.'));
  assert.ok(okHtml.includes('Đóng cửa sổ'));
  assert.ok(okHtml.includes("type: 'movie_oauth_complete', ok: true"));

  const xssHtml = renderOAuthCallbackHtml({
    ok: false,
    errorMessage: '<script>alert("xss")</script> & \'test\'',
  });
  assert.ok(xssHtml.includes('Đăng nhập không thành công'));
  assert.equal(xssHtml.includes('<script>alert'), false);
  assert.ok(
    xssHtml.includes('&lt;script&gt;alert(&quot;xss&quot;)&lt;/script&gt; &amp; &#39;test&#39;')
  );
  assert.ok(xssHtml.includes("type: 'movie_oauth_complete', ok: false"));
});

test('cancelOAuthRelaySession wakes pending long-poll cleanly and deletes session', async () => {
  resetOAuthRelayStoreForTests();

  const session = createOAuthRelaySession({
    req: { hostname: '127.0.0.1', ip: '127.0.0.1' },
  });

  const pendingPoll = waitForOAuthRelaySession({
    sessionId: session.sessionId,
    pollToken: session.pollToken,
    waitMs: 5_000,
  });

  const cancelResult = cancelOAuthRelaySession({
    sessionId: session.sessionId,
    pollToken: session.pollToken,
  });
  assert.deepEqual(cancelResult, { cancelled: true });

  const pollAfterCancel = await pendingPoll;
  assert.deepEqual(pollAfterCancel, { status: 'expired' });

  const secondCancel = cancelOAuthRelaySession({
    sessionId: session.sessionId,
    pollToken: session.pollToken,
  });
  assert.deepEqual(secondCancel, { cancelled: false, expired: true });

  resetOAuthRelayStoreForTests();
});

test('HTTP OAuth relay routes integrate with rate limiter bypass and callback CSP headers', async () => {
  resetOAuthRelayStoreForTests();
  resetRateLimitersForTests();

  const app = createApp();
  const server = http.createServer(app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}/v1/auth`;

  try {
    const createRes = await fetch(`${baseUrl}/oauth/sessions`, { method: 'POST' });
    assert.equal(createRes.status, 201);
    const created = await createRes.json();
    assert.ok(created.sessionId);
    assert.ok(created.pollToken);
    assert.equal(created.expiresInSeconds, 300);

    for (let i = 0; i < 40; i += 1) {
      const pollRes = await fetch(`${baseUrl}/oauth/sessions/${created.sessionId}`, {
        headers: { 'x-oauth-relay-token': created.pollToken },
      });
      assert.equal(pollRes.status, 200);
      const pollBody = await pollRes.json();
      assert.deepEqual(pollBody, { status: 'pending' });
    }

    const longPollPromise = fetch(`${baseUrl}/oauth/sessions/${created.sessionId}?wait=1`, {
      headers: { 'x-oauth-relay-token': created.pollToken },
    });

    const callbackRes = await fetch(
      `${baseUrl}/oauth/callback/${created.sessionId}?code=http-pkce-code`
    );
    assert.equal(callbackRes.status, 200);
    assert.equal(callbackRes.headers.get('cache-control'), 'no-store');
    assert.equal(
      callbackRes.headers.get('content-security-policy'),
      "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; frame-ancestors 'none';"
    );
    assert.match(callbackRes.headers.get('content-type') || '', /^text\/html/i);
    const callbackHtml = await callbackRes.text();
    assert.ok(callbackHtml.includes('Đăng nhập thành công'));

    const longPollRes = await longPollPromise;
    assert.equal(longPollRes.status, 200);
    assert.equal(longPollRes.headers.get('cache-control'), 'no-store');
    assert.deepEqual(await longPollRes.json(), {
      status: 'ready',
      code: 'http-pkce-code',
      error: null,
      errorDescription: null,
    });

    const stalePollRes = await fetch(`${baseUrl}/oauth/sessions/${created.sessionId}`, {
      headers: { 'x-oauth-relay-token': created.pollToken },
    });
    assert.equal(stalePollRes.status, 200);
    assert.deepEqual(await stalePollRes.json(), { status: 'expired' });

    const expiredCallbackRes = await fetch(`${baseUrl}/oauth/callback/${created.sessionId}?code=late`);
    assert.equal(expiredCallbackRes.status, 410);

    const errSessionRes = await fetch(`${baseUrl}/oauth/sessions`, { method: 'POST' });
    const errSession = await errSessionRes.json();
    const errCallbackRes = await fetch(
      `${baseUrl}/oauth/callback/${errSession.sessionId}?error=access_denied&error_description=${encodeURIComponent(
        '<img src=x onerror=alert(1)>'
      )}`
    );
    assert.equal(errCallbackRes.status, 400);
    const errHtml = await errCallbackRes.text();
    assert.ok(errHtml.includes('&lt;img src=x onerror=alert(1)&gt;'));

    const cancelSessionRes = await fetch(`${baseUrl}/oauth/sessions`, { method: 'POST' });
    const cancelSession = await cancelSessionRes.json();

    const unauthOpenRes = await fetch(
      `${baseUrl}/oauth/sessions/${cancelSession.sessionId}/open-browser`,
      {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ authorizeUrl: 'https://evil.example/auth/v1/authorize' }),
      }
    );
    assert.equal(unauthOpenRes.status, 401);

    const badUrlOpenRes = await withEnvOverrides(
      { supabaseUrl: 'https://proj.supabase.co', nodeEnv: 'development' },
      () =>
        fetch(`${baseUrl}/oauth/sessions/${cancelSession.sessionId}/open-browser`, {
          method: 'POST',
          headers: {
            'content-type': 'application/json',
            'x-oauth-relay-token': cancelSession.pollToken,
          },
          body: JSON.stringify({ authorizeUrl: 'not-a-url' }),
        })
    );
    assert.equal(badUrlOpenRes.status, 400);

    const invalidUrlOpenRes = await withEnvOverrides(
      { supabaseUrl: 'https://proj.supabase.co', nodeEnv: 'development' },
      () =>
        fetch(`${baseUrl}/oauth/sessions/${cancelSession.sessionId}/open-browser`, {
          method: 'POST',
          headers: {
            'content-type': 'application/json',
            'x-oauth-relay-token': cancelSession.pollToken,
          },
          body: JSON.stringify({ authorizeUrl: 'https://evil.example/auth/v1/authorize' }),
        })
    );
    assert.equal(invalidUrlOpenRes.status, 403);

    const abortController = new AbortController();
    const abortTimer = setTimeout(() => abortController.abort(), 50);
    await assert.rejects(
      () =>
        fetch(`${baseUrl}/oauth/sessions/${cancelSession.sessionId}?wait=1`, {
          headers: { 'x-oauth-relay-token': cancelSession.pollToken },
          signal: abortController.signal,
        }),
      (err) => err.name === 'AbortError'
    );
    clearTimeout(abortTimer);

    const deleteRes = await fetch(`${baseUrl}/oauth/sessions/${cancelSession.sessionId}`, {
      method: 'DELETE',
      headers: { 'x-oauth-relay-token': cancelSession.pollToken },
    });
    assert.equal(deleteRes.status, 204);
  } finally {
    server.closeAllConnections?.();
    await new Promise((resolve) => server.close(resolve));
    resetOAuthRelayStoreForTests();
    resetRateLimitersForTests();
  }
});

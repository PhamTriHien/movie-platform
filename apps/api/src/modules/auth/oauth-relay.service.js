import { execFile } from 'node:child_process';
import crypto from 'node:crypto';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';

const TTL_MS = 300_000;
const EXPIRES_IN_SECONDS = 300;
const MAX_SESSIONS = 500;
const MAX_WAIT_MS = 15_000;
const CALLBACK_CSP =
  "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; frame-ancestors 'none';";

const sessions = new Map();

function notifyWaiters(session) {
  if (!session?.waiters?.size) {
    return;
  }
  const waiters = [...session.waiters];
  session.waiters.clear();
  for (const resolveWaiter of waiters) {
    resolveWaiter();
  }
}

function pruneExpiredSessions(now = Date.now()) {
  for (const [sessionId, session] of sessions.entries()) {
    if (session.expiresAt <= now) {
      sessions.delete(sessionId);
      notifyWaiters(session);
    }
  }
}

function evictOldestSessionIfFull() {
  while (sessions.size >= MAX_SESSIONS) {
    const oldestKey = sessions.keys().next().value;
    if (oldestKey === undefined) {
      break;
    }
    const oldestSession = sessions.get(oldestKey);
    sessions.delete(oldestKey);
    notifyWaiters(oldestSession);
  }
}

function getActiveSession(sessionId, now = Date.now()) {
  if (typeof sessionId !== 'string' || !sessionId) {
    return null;
  }
  const session = sessions.get(sessionId);
  if (!session) {
    return null;
  }
  if (session.expiresAt <= now) {
    sessions.delete(sessionId);
    notifyWaiters(session);
    return null;
  }
  return session;
}

function normalizeOptionalText(value) {
  if (typeof value !== 'string') {
    return null;
  }
  const trimmed = value.trim();
  return trimmed.length > 0 ? trimmed : null;
}

function assertPollTokenProvided(pollToken) {
  if (typeof pollToken !== 'string' || !pollToken.trim()) {
    throw new HttpError(401, 'Invalid OAuth relay token', 'Unauthorized');
  }
}

function verifyPollToken(session, pollToken) {
  const expected = Buffer.from(session.pollToken, 'utf8');
  const provided = Buffer.from(pollToken, 'utf8');
  if (expected.length !== provided.length || !crypto.timingSafeEqual(expected, provided)) {
    throw new HttpError(401, 'Invalid OAuth relay token', 'Unauthorized');
  }
}

function takeReadyResult(session) {
  const payload = {
    status: 'ready',
    code: session.code,
    error: session.error,
    errorDescription: session.errorDescription,
  };
  sessions.delete(session.id);
  return payload;
}

function escapeHtml(value) {
  return String(value)
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');
}

function launchExternalUrlInSystemBrowser(url) {
  const onLaunchError = (err) => {
    if (err) {
      console.error('Failed to launch system browser for OAuth:', err.message);
    }
  };

  let child;
  if (process.platform === 'win32') {
    child = execFile(
      'powershell.exe',
      [
        '-NoProfile',
        '-NonInteractive',
        '-WindowStyle',
        'Hidden',
        '-Command',
        'Start-Process -FilePath $env:OAUTH_LAUNCH_URL',
      ],
      {
        env: { ...process.env, OAUTH_LAUNCH_URL: url },
        windowsHide: true,
      },
      onLaunchError
    );
  } else if (process.platform === 'darwin') {
    child = execFile('open', [url], onLaunchError);
  } else {
    child = execFile('xdg-open', [url], onLaunchError);
  }

  child?.unref?.();
}

export function isLoopbackAddress(remoteAddress) {
  if (typeof remoteAddress !== 'string' || !remoteAddress.trim()) {
    return false;
  }
  const normalized = remoteAddress.trim().toLowerCase().replace(/%.*$/, '');
  return (
    normalized === '127.0.0.1' ||
    normalized === '::1' ||
    normalized === '::ffff:127.0.0.1'
  );
}

export function canLaunchSystemBrowser({ remoteAddress, nodeEnv = env.nodeEnv } = {}) {
  return (
    String(nodeEnv || '').trim().toLowerCase() !== 'production' &&
    isLoopbackAddress(remoteAddress) &&
    Boolean(env.supabaseUrl)
  );
}

export function createOAuthRelaySession({ req } = {}) {
  const now = Date.now();
  pruneExpiredSessions(now);
  evictOldestSessionIfFull();

  const sessionId = crypto.randomUUID();
  const pollToken = crypto.randomBytes(24).toString('base64url');
  const hostname = typeof req?.hostname === 'string' ? req.hostname.trim().toLowerCase() : '';
  const publicBaseUrl = String(env.apiPublicUrl || '').replace(/\/+$/, '');
  const callbackUrl =
    hostname === 'localhost' || hostname === '127.0.0.1'
      ? `http://127.0.0.1:${env.port}/v1/auth/oauth/callback/${sessionId}`
      : `${publicBaseUrl}/v1/auth/oauth/callback/${sessionId}`;

  const remoteAddress = req?.ip || req?.socket?.remoteAddress || '';
  const canOpenSystemBrowser = canLaunchSystemBrowser({
    remoteAddress,
    nodeEnv: env.nodeEnv,
  });

  sessions.set(sessionId, {
    id: sessionId,
    pollToken,
    callbackUrl,
    status: 'pending',
    code: null,
    error: null,
    errorDescription: null,
    browserOpened: false,
    createdAt: now,
    expiresAt: now + TTL_MS,
    waiters: new Set(),
  });

  return {
    sessionId,
    pollToken,
    callbackUrl,
    expiresInSeconds: EXPIRES_IN_SECONDS,
    canOpenSystemBrowser,
  };
}

export function completeOAuthRelaySession({
  sessionId,
  code,
  error,
  errorDescription,
} = {}) {
  const session = getActiveSession(sessionId);
  if (!session) {
    return { ok: false, expired: true };
  }

  session.status = 'ready';
  session.code = normalizeOptionalText(code);
  session.error = normalizeOptionalText(error);
  session.errorDescription = normalizeOptionalText(errorDescription);
  notifyWaiters(session);

  return {
    ok: true,
    hasError: Boolean(session.error || session.errorDescription),
  };
}

export async function waitForOAuthRelaySession({
  sessionId,
  pollToken,
  waitMs = 0,
  signal,
} = {}) {
  assertPollTokenProvided(pollToken);

  const session = getActiveSession(sessionId);
  if (!session) {
    return { status: 'expired' };
  }

  verifyPollToken(session, pollToken);

  if (session.status === 'ready') {
    return takeReadyResult(session);
  }

  const effectiveWaitMs = Number.isFinite(waitMs)
    ? Math.min(Math.max(0, Math.trunc(waitMs)), MAX_WAIT_MS)
    : 0;
  if (effectiveWaitMs <= 0 || signal?.aborted) {
    return { status: 'pending' };
  }

  let wakeRef = null;
  let timer = null;
  try {
    await new Promise((resolve) => {
      let settled = false;
      const finish = () => {
        if (settled) {
          return;
        }
        settled = true;
        resolve();
      };

      wakeRef = finish;
      session.waiters.add(finish);
      if (signal) {
        signal.addEventListener('abort', finish, { once: true });
      }
      timer = setTimeout(finish, effectiveWaitMs);
      if (typeof timer.unref === 'function') {
        timer.unref();
      }
    });
  } finally {
    if (timer !== null) {
      clearTimeout(timer);
    }
    if (wakeRef) {
      session.waiters.delete(wakeRef);
      if (signal) {
        signal.removeEventListener('abort', wakeRef);
      }
    }
  }

  const currentSession = getActiveSession(sessionId);
  if (!currentSession) {
    return { status: 'expired' };
  }
  if (currentSession.status === 'ready') {
    return takeReadyResult(currentSession);
  }
  return { status: 'pending' };
}

export function cancelOAuthRelaySession({ sessionId, pollToken } = {}) {
  assertPollTokenProvided(pollToken);

  const session = getActiveSession(sessionId);
  if (!session) {
    return { cancelled: false, expired: true };
  }

  verifyPollToken(session, pollToken);
  sessions.delete(session.id);
  notifyWaiters(session);

  return { cancelled: true };
}

export async function openSystemBrowserForRelaySession({
  sessionId,
  pollToken,
  authorizeUrl,
  remoteAddress,
  launcher,
} = {}) {
  assertPollTokenProvided(pollToken);

  const session = getActiveSession(sessionId);
  if (session) {
    verifyPollToken(session, pollToken);
  }

  if (!canLaunchSystemBrowser({ remoteAddress, nodeEnv: env.nodeEnv })) {
    throw new HttpError(403, 'System browser launch is disabled for this request', 'Forbidden');
  }

  if (!session) {
    throw new HttpError(404, 'OAuth session not found or expired', 'Not Found');
  }

  if (typeof authorizeUrl !== 'string' || !authorizeUrl.trim()) {
    throw new HttpError(400, 'authorizeUrl must be a valid URL', 'Bad Request');
  }

  let parsed;
  try {
    parsed = new URL(authorizeUrl.trim());
  } catch {
    throw new HttpError(400, 'authorizeUrl must be a valid URL', 'Bad Request');
  }

  const supabaseBase = String(env.supabaseUrl || '').replace(/\/+$/, '');
  const expectedAuthorizeUrl = `${supabaseBase}/auth/v1/authorize`;
  const redirectTargets = parsed.searchParams.getAll('redirect_to');
  const isAuthorizedTarget =
    Boolean(supabaseBase) &&
    !parsed.username &&
    !parsed.password &&
    `${parsed.origin}${parsed.pathname}` === expectedAuthorizeUrl &&
    redirectTargets.length === 1 &&
    redirectTargets[0] === session.callbackUrl;

  if (!isAuthorizedTarget) {
    throw new HttpError(403, 'Unauthorized OAuth authorize URL', 'Forbidden');
  }

  if (session.browserOpened) {
    return { launched: true, alreadyOpened: true };
  }

  session.browserOpened = true;
  try {
    if (launcher) {
      await launcher(parsed.toString());
    } else {
      launchExternalUrlInSystemBrowser(parsed.toString());
    }
  } catch (err) {
    session.browserOpened = false;
    throw err;
  }

  return { launched: true, alreadyOpened: false };
}

export function renderOAuthCallbackHtml({ ok, errorMessage } = {}) {
  const isSuccess = Boolean(ok);
  const title = isSuccess ? 'Đăng nhập thành công' : 'Đăng nhập không thành công';
  const bodyText = isSuccess
    ? 'Bạn có thể đóng tab này và quay lại ứng dụng.'
    : escapeHtml(
        normalizeOptionalText(errorMessage) || 'Liên kết xác thực đã hết hạn hoặc không hợp lệ.'
      );
  const accentColor = isSuccess ? '#22C55E' : '#EF4444';
  const iconMarkup = isSuccess
    ? '<svg width="28" height="28" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M20 6 9 17l-5-5"/></svg>'
    : '<svg width="28" height="28" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M18 6 6 18"/><path d="m6 6 12 12"/></svg>';

  return `<!doctype html>
<html lang="vi">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>${title}</title>
  <style>
    * { box-sizing: border-box; }
    body {
      margin: 0;
      min-height: 100vh;
      display: flex;
      align-items: center;
      justify-content: center;
      padding: 24px;
      background: #0B0F17;
      color: #F8FAFC;
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
    }
    main {
      width: 100%;
      max-width: 420px;
      padding: 32px 28px;
      border-radius: 16px;
      background: #131A26;
      border: 1px solid rgba(255, 255, 255, 0.08);
      text-align: center;
    }
    .icon {
      width: 56px;
      height: 56px;
      margin: 0 auto 20px;
      border-radius: 999px;
      display: flex;
      align-items: center;
      justify-content: center;
      color: ${accentColor};
      background: rgba(255, 255, 255, 0.05);
      border: 1px solid rgba(255, 255, 255, 0.1);
    }
    h1 {
      margin: 0 0 12px;
      font-size: 20px;
      font-weight: 600;
    }
    p {
      margin: 0 0 24px;
      font-size: 14px;
      line-height: 1.6;
      color: #94A3B8;
      word-break: break-word;
    }
    button {
      width: 100%;
      padding: 12px 16px;
      border: 0;
      border-radius: 10px;
      background: #2563EB;
      color: #FFFFFF;
      font-size: 14px;
      font-weight: 600;
      cursor: pointer;
    }
    button:hover {
      background: #1D4ED8;
    }
  </style>
</head>
<body>
  <main>
    <div class="icon">${iconMarkup}</div>
    <h1>${title}</h1>
    <p>${bodyText}</p>
    <button id="close-btn" type="button">Đóng cửa sổ</button>
  </main>
  <script>
    (function () {
      var btn = document.getElementById('close-btn');
      if (btn) {
        btn.addEventListener('click', function () {
          try { window.close(); } catch (_) {}
        });
      }
      try {
        if (window.opener) {
          window.opener.postMessage({ type: 'movie_oauth_complete', ok: ${isSuccess} }, '*');
        }
      } catch (_) {}
      setTimeout(function () {
        try { window.close(); } catch (_) {}
      }, 400);
    })();
  </script>
</body>
</html>`;
}

export function getOAuthCallbackCspHeader() {
  return CALLBACK_CSP;
}

export function resetOAuthRelayStoreForTests() {
  for (const session of sessions.values()) {
    notifyWaiters(session);
  }
  sessions.clear();
}

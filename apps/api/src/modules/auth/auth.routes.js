import { Router } from 'express';
import { HttpError } from '../../common/errors.js';
import { deleteOwnAccountData, updateUserProfile } from './auth.service.js';
import {
  cancelOAuthRelaySession,
  completeOAuthRelaySession,
  createOAuthRelaySession,
  getOAuthCallbackCspHeader,
  openSystemBrowserForRelaySession,
  renderOAuthCallbackHtml,
  waitForOAuthRelaySession,
} from './oauth-relay.service.js';
import { requireAuth } from './supabase-auth.middleware.js';

export const authRouter = Router();

authRouter.post('/oauth/sessions', (req, res) => {
  const session = createOAuthRelaySession({ req });
  res.setHeader('Cache-Control', 'no-store');
  res.status(201).json(session);
});

authRouter.get('/oauth/callback/:sessionId', (req, res) => {
  const code = typeof req.query.code === 'string' ? req.query.code : undefined;
  const error = typeof req.query.error === 'string' ? req.query.error : undefined;
  const errorDescription =
    typeof req.query.error_description === 'string' ? req.query.error_description : undefined;

  const result = completeOAuthRelaySession({
    sessionId: req.params.sessionId,
    code,
    error,
    errorDescription,
  });

  const rawErrorMessage =
    (errorDescription && errorDescription.trim()) || (error && error.trim()) || undefined;

  const html = renderOAuthCallbackHtml({
    ok: result.ok && !result.hasError,
    errorMessage: result.expired ? undefined : rawErrorMessage,
  });

  res.setHeader('Content-Type', 'text/html; charset=utf-8');
  res.setHeader('Cache-Control', 'no-store');
  res.setHeader('Content-Security-Policy', getOAuthCallbackCspHeader());
  res.status(result.expired ? 410 : result.hasError ? 400 : 200).send(html);
});

authRouter.get('/oauth/sessions/:sessionId', async (req, res) => {
  const pollToken = req.get('x-oauth-relay-token');
  const waitMs = req.query.wait === '1' ? 15_000 : 0;
  const ac = new AbortController();
  const onClose = () => ac.abort();

  req.on('close', onClose);
  try {
    const result = await waitForOAuthRelaySession({
      sessionId: req.params.sessionId,
      pollToken,
      waitMs,
      signal: ac.signal,
    });
    if (ac.signal.aborted || res.headersSent) {
      return;
    }
    res.setHeader('Cache-Control', 'no-store');
    res.json(result);
  } finally {
    req.off('close', onClose);
  }
});

authRouter.post('/oauth/sessions/:sessionId/open-browser', async (req, res) => {
  const result = await openSystemBrowserForRelaySession({
    sessionId: req.params.sessionId,
    pollToken: req.get('x-oauth-relay-token'),
    authorizeUrl: req.body?.authorizeUrl,
    remoteAddress: req.ip || req.socket?.remoteAddress || '',
  });
  res.setHeader('Cache-Control', 'no-store');
  res.json(result);
});

authRouter.delete('/oauth/sessions/:sessionId', (req, res) => {
  cancelOAuthRelaySession({
    sessionId: req.params.sessionId,
    pollToken: req.get('x-oauth-relay-token'),
  });
  res.status(204).end();
});

authRouter.get('/me', requireAuth, (req, res) => {
  res.json({
    id: req.user.id,
    email: req.user.email,
    displayName: req.user.displayName,
    avatarUrl: req.user.avatarUrl,
    role: req.user.role,
  });
});

authRouter.patch('/me', requireAuth, async (req, res) => {
  const body = req.body || {};
  const updated = await updateUserProfile({
    user: req.user,
    displayName: body.displayName,
    avatarUrl: body.avatarUrl,
    accessToken: req.accessToken ?? null,
  });
  res.json(updated);
});

authRouter.delete('/me', requireAuth, async (req, res) => {
  if (req.body?.confirm !== true) {
    throw new HttpError(400, 'confirm must be true to delete account data');
  }
  const result = await deleteOwnAccountData({
    user: req.user,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

import { Router } from 'express';
import { subscribeUserEvents } from '../../common/events.bus.js';
import { requireAuth, verifyAndLoadUser } from '../auth/supabase-auth.middleware.js';

export const eventsRouter = Router();

async function authenticateSseStream(req, res, next) {
  const authHeader = req.headers?.authorization;
  const hasBearer =
    typeof authHeader === 'string' &&
    authHeader.toLowerCase().startsWith('bearer ') &&
    authHeader.slice(7).trim().length > 0;
  const hasCookie =
    typeof req.cookies?.movie_access_token === 'string' &&
    req.cookies.movie_access_token.trim().length > 0;

  if (!hasBearer && !hasCookie) {
    const queryToken =
      typeof req.query?.access_token === 'string' ? req.query.access_token.trim() : '';
    if (queryToken) {
      try {
        req.user = await verifyAndLoadUser(queryToken);
        req.accessToken = queryToken;
        return next();
      } catch (err) {
        return next(err);
      }
    }
  }

  try {
    return await requireAuth(req, res, next);
  } catch (err) {
    return next(err);
  }
}

eventsRouter.get('/stream', authenticateSseStream, (req, res) => {
  req.setTimeout?.(0);
  res.setTimeout?.(0);
  const unsubscribe = subscribeUserEvents(req.user.id, res);
  req.on('close', unsubscribe);
});

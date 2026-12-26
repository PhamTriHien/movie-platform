import crypto from 'node:crypto';
import { Router } from 'express';
import { HttpError } from '../../common/errors.js';
import { subscribeUserEvents } from '../../common/events.bus.js';
import { requireAuth, verifyAndLoadUser } from '../auth/supabase-auth.middleware.js';

export const SSE_TICKET_TTL_SECONDS = 30;
const SSE_TICKET_TTL_MS = SSE_TICKET_TTL_SECONDS * 1000;
const MAX_SSE_TICKETS = 5000;
const PRUNE_SWEEP_THRESHOLD = 250;

const sseTickets = new Map();

function pruneExpiredTickets(nowMs = Date.now()) {
  for (const [token, entry] of sseTickets.entries()) {
    if (!entry || entry.expiresAtMs <= nowMs) {
      sseTickets.delete(token);
    }
  }
}

export function mintSseTicket({
  userId,
  email = null,
  role = 'viewer',
  displayName = null,
  avatarUrl = null,
  accessToken = null,
  ttlMs = SSE_TICKET_TTL_MS,
}) {
  const cleanUserId = typeof userId === 'string' ? userId.trim() : '';
  if (!cleanUserId) {
    throw new HttpError(401, 'Authentication required', 'Unauthorized');
  }

  const nowMs = Date.now();
  if (sseTickets.size >= PRUNE_SWEEP_THRESHOLD) {
    pruneExpiredTickets(nowMs);
  }
  while (sseTickets.size >= MAX_SSE_TICKETS) {
    const oldestKey = sseTickets.keys().next().value;
    if (oldestKey === undefined) break;
    sseTickets.delete(oldestKey);
  }

  const safeTtlMs = Number.isFinite(Number(ttlMs)) && Number(ttlMs) > 0 ? Number(ttlMs) : SSE_TICKET_TTL_MS;
  const ticket = crypto.randomBytes(24).toString('base64url');
  sseTickets.set(ticket, {
    userId: cleanUserId,
    email: typeof email === 'string' ? email : null,
    role: typeof role === 'string' && role.trim() ? role.trim() : 'viewer',
    displayName: typeof displayName === 'string' ? displayName : null,
    avatarUrl: typeof avatarUrl === 'string' ? avatarUrl : null,
    accessToken: typeof accessToken === 'string' ? accessToken : null,
    expiresAtMs: nowMs + safeTtlMs,
  });

  return {
    ticket,
    expiresInSeconds: Math.max(1, Math.round(safeTtlMs / 1000)),
  };
}

export function consumeSseTicket(rawTicket) {
  const ticket = typeof rawTicket === 'string' ? rawTicket.trim() : '';
  if (!ticket) {
    return null;
  }
  const entry = sseTickets.get(ticket);
  if (!entry) {
    return null;
  }
  sseTickets.delete(ticket);
  if (entry.expiresAtMs <= Date.now()) {
    return null;
  }
  return entry;
}

export function clearSseTicketsForTests() {
  sseTickets.clear();
}

export const eventsRouter = Router();

eventsRouter.post('/ticket', requireAuth, (req, res) => {
  const minted = mintSseTicket({
    userId: req.user.id,
    email: req.user.email ?? null,
    role: req.user.role ?? 'viewer',
    displayName: req.user.displayName ?? null,
    avatarUrl: req.user.avatarUrl ?? null,
    accessToken: req.accessToken ?? null,
  });
  res.setHeader('Cache-Control', 'no-store');
  res.json(minted);
});

async function authenticateSseStream(req, res, next) {
  const rawTicket = typeof req.query?.ticket === 'string' ? req.query.ticket.trim() : '';
  if (rawTicket) {
    const consumed = consumeSseTicket(rawTicket);
    if (!consumed) {
      return next(new HttpError(401, 'Invalid or expired SSE ticket', 'Unauthorized'));
    }
    req.user = {
      id: consumed.userId,
      email: consumed.email,
      role: consumed.role,
      displayName: consumed.displayName,
      avatarUrl: consumed.avatarUrl,
    };
    req.accessToken = consumed.accessToken;
    return next();
  }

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
  const deviceId = typeof req.query?.deviceId === 'string' ? req.query.deviceId.trim() : '';
  const deviceName = typeof req.query?.deviceName === 'string' ? req.query.deviceName.trim() : '';
  const platform = typeof req.query?.platform === 'string' ? req.query.platform.trim() : '';
  const lastEventIdHeader =
    typeof req.get === 'function'
      ? req.get('last-event-id')
      : req.headers?.['last-event-id'];
  const lastEventIdQuery =
    typeof req.query?.lastEventId === 'string' ? req.query.lastEventId.trim() : '';
  const lastEventId =
    typeof lastEventIdHeader === 'string' && lastEventIdHeader.trim()
      ? lastEventIdHeader.trim()
      : lastEventIdQuery;

  const unsubscribe = subscribeUserEvents(req.user.id, res, {
    deviceId: deviceId || undefined,
    deviceName: deviceName || undefined,
    platform: platform || undefined,
    lastEventId: lastEventId || undefined,
  });
  req.on('close', unsubscribe);
});

import crypto from 'node:crypto';
import { validateAndSanitizeUserText } from '../../common/content-moderation.js';
import { HttpError } from '../../common/errors.js';

const ROOM_TTL_MS = 2 * 60 * 60 * 1000;
export const MAX_WATCH_PARTY_ROOMS = 500;
export const IDLE_ROOM_EVICTION_MS = 30 * 60 * 1000;
export const ROOM_EVICTED_CLOSE_CODE = 4004;
const MAX_ROOMS = MAX_WATCH_PARTY_ROOMS;
const ROOM_ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
export const ALLOWED_WATCH_PARTY_REACTIONS = Object.freeze([
  '🔥',
  '😂',
  '😮',
  '❤️',
  '👏',
  '😢',
  '🍿',
  '⚡',
]);
export const WATCH_PARTY_REACTION_COOLDOWN_MS = 400;
const ALLOWED_REACTION_SET = new Set(ALLOWED_WATCH_PARTY_REACTIONS);

const rooms = new Map();

function pruneExpiredRooms() {
  const cutoff = Date.now() - ROOM_TTL_MS;
  for (const [code, room] of rooms.entries()) {
    if (room.clients.size === 0 && room.updatedAtMs < cutoff) {
      rooms.delete(code);
    }
  }
}

export function evictWatchPartyRoom(room) {
  if (!room) {
    return;
  }
  rooms.delete(room.code);
  for (const client of Array.from(room.clients.values())) {
    client.evicted = true;
    const ws = client.ws;
    if (!ws) continue;
    try {
      if (ws.readyState === 1) {
        ws.send(
          JSON.stringify({
            type: 'room_evicted',
            code: room.code,
            reason: 'room_evicted',
          })
        );
      }
    } catch {
      // Ignore send errors on closing socket
    }
    try {
      ws.close(ROOM_EVICTED_CLOSE_CODE, 'room_evicted');
    } catch {
      try {
        ws.terminate?.();
      } catch {
        // Ignore terminate errors on already-closed socket
      }
    }
  }
  room.clients.clear();
}

function generateRoomCode() {
  let code = '';
  for (let i = 0; i < 6; i += 1) {
    code += ROOM_ALPHABET[crypto.randomInt(0, ROOM_ALPHABET.length)];
  }
  return code;
}

export function normalizeRoomCode(rawCode) {
  const clean = typeof rawCode === 'string' ? rawCode.trim().toUpperCase() : '';
  if (!/^[A-Z0-9]{4,12}$/.test(clean)) {
    throw new HttpError(400, 'Invalid room code');
  }
  return clean;
}

export function createWatchPartyRoom({
  titleSlug,
  episodeId,
  episodeNumber = null,
  hostName = 'Chủ phòng',
  titleName = '',
}) {
  const cleanSlug = typeof titleSlug === 'string' ? titleSlug.trim() : '';
  const cleanEpId = typeof episodeId === 'string' ? episodeId.trim() : '';
  if (!cleanSlug || !cleanEpId) {
    throw new HttpError(400, 'titleSlug and episodeId are required');
  }

  pruneExpiredRooms();
  if (rooms.size >= MAX_ROOMS) {
    const nowMs = Date.now();
    let oldestEmpty = null;
    for (const candidate of rooms.values()) {
      if (candidate.clients.size === 0) {
        if (!oldestEmpty || candidate.updatedAtMs < oldestEmpty.updatedAtMs) {
          oldestEmpty = candidate;
        }
      }
    }

    if (oldestEmpty) {
      rooms.delete(oldestEmpty.code);
    } else {
      let oldestIdle = null;
      for (const candidate of rooms.values()) {
        if (nowMs - candidate.updatedAtMs >= IDLE_ROOM_EVICTION_MS) {
          if (!oldestIdle || candidate.updatedAtMs < oldestIdle.updatedAtMs) {
            oldestIdle = candidate;
          }
        }
      }

      if (oldestIdle) {
        evictWatchPartyRoom(oldestIdle);
      } else {
        throw new HttpError(
          503,
          'Watch party room capacity reached. Please try again later.',
          'Service Unavailable'
        );
      }
    }
  }

  let code = generateRoomCode();
  while (rooms.has(code)) {
    code = generateRoomCode();
  }

  const nowMs = Date.now();
  const safeHost =
    typeof hostName === 'string' && hostName.trim() ? hostName.trim().slice(0, 40) : 'Chủ phòng';

  const room = {
    code,
    titleSlug: cleanSlug,
    titleName: typeof titleName === 'string' ? titleName.trim().slice(0, 140) : cleanSlug,
    episodeId: cleanEpId,
    episodeNumber: Number.isInteger(Number(episodeNumber)) ? Number(episodeNumber) : null,
    hostName: safeHost,
    hostToken: crypto.randomBytes(24).toString('base64url'),
    hostClientClaimed: false,
    state: {
      playing: false,
      isPlaying: false,
      positionSeconds: 0,
      playbackRate: 1.0,
      episodeId: cleanEpId,
      updatedBy: safeHost,
      serverTimeMs: nowMs,
    },
    messages: [],
    clients: new Map(),
    createdAtMs: nowMs,
    updatedAtMs: nowMs,
  };

  rooms.set(code, room);
  return {
    ...formatRoomSnapshot(room),
    hostToken: room.hostToken,
  };
}

export function verifyWatchPartyHostToken(room, rawToken) {
  if (!room || typeof room.hostToken !== 'string' || !room.hostToken) {
    return false;
  }
  if (typeof rawToken !== 'string' || !rawToken.trim()) {
    return false;
  }
  const expectedBuf = Buffer.from(room.hostToken, 'utf8');
  const providedBuf = Buffer.from(rawToken.trim(), 'utf8');
  if (expectedBuf.length !== providedBuf.length) {
    return false;
  }
  return crypto.timingSafeEqual(expectedBuf, providedBuf);
}

export function rotateWatchPartyHostToken(room) {
  const nextToken = crypto.randomBytes(24).toString('base64url');
  room.hostToken = nextToken;
  room.hostClientClaimed = true;
  room.updatedAtMs = Date.now();
  return nextToken;
}

export function isAllowedWatchPartyReaction(emoji) {
  return typeof emoji === 'string' && ALLOWED_REACTION_SET.has(emoji.trim());
}

export function getWatchPartyRoom(rawCode) {
  pruneExpiredRooms();
  const code = normalizeRoomCode(rawCode);
  const room = rooms.get(code);
  if (!room) {
    throw new HttpError(404, 'Watch party room not found or expired');
  }
  return formatRoomSnapshot(room);
}

export function getInternalWatchPartyRoom(rawCode) {
  pruneExpiredRooms();
  const code = normalizeRoomCode(rawCode);
  return rooms.get(code) || null;
}

export function formatRoomParticipants(room) {
  return Array.from(room.clients.values()).map((c) => ({
    clientId: c.clientId,
    id: c.clientId,
    displayName: c.displayName,
    name: c.displayName,
    isHost: Boolean(c.isHost),
    joinedAt: c.joinedAt,
  }));
}

export function formatRoomSnapshot(room) {
  const nowMs = Date.now();
  const participants = formatRoomParticipants(room);
  const isPlaying = Boolean(room.state?.isPlaying ?? room.state?.playing);
  const playbackRate = Number.isFinite(Number(room.state?.playbackRate))
    ? Number(room.state.playbackRate)
    : 1.0;
  const basePosition = Number.isFinite(Number(room.state?.positionSeconds))
    ? Number(room.state.positionSeconds)
    : 0;
  const elapsedSeconds =
    isPlaying && Number.isFinite(Number(room.state?.serverTimeMs))
      ? Math.max(0, (nowMs - Number(room.state.serverTimeMs)) / 1000) * playbackRate
      : 0;
  const livePositionSeconds = Math.round((basePosition + elapsedSeconds) * 1000) / 1000;

  return {
    code: room.code,
    titleSlug: room.titleSlug,
    titleName: room.titleName,
    episodeId: room.episodeId,
    episodeNumber: room.episodeNumber,
    hostName: room.hostName,
    participantCount: participants.length,
    participants,
    serverTimeMs: nowMs,
    state: {
      ...room.state,
      playing: isPlaying,
      isPlaying,
      positionSeconds: livePositionSeconds,
      playbackRate,
      serverTimeMs: nowMs,
    },
    messages: room.messages.slice(-40),
  };
}

export function appendWatchPartyChat(room, { senderName, text }) {
  const safeSender =
    typeof senderName === 'string' && senderName.trim() ? senderName.trim().slice(0, 40) : 'Khán giả';
  const cleanText = validateAndSanitizeUserText(text, {
    fieldName: 'message',
    minLength: 1,
    maxLength: 400,
  });

  const msg = {
    id: crypto.randomUUID(),
    senderName: safeSender,
    text: cleanText,
    createdAt: new Date().toISOString(),
  };
  room.messages.push(msg);
  if (room.messages.length > 80) {
    room.messages = room.messages.slice(-80);
  }
  room.updatedAtMs = Date.now();
  return msg;
}

export function getWatchPartyStats() {
  pruneExpiredRooms();
  let totalParticipants = 0;
  for (const room of rooms.values()) {
    totalParticipants += room.clients.size;
  }
  return {
    activeRooms: rooms.size,
    totalParticipants,
  };
}

export function clearWatchPartyRoomsForTests() {
  rooms.clear();
}

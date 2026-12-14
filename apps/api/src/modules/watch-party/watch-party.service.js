import crypto from 'node:crypto';
import { validateAndSanitizeUserText } from '../../common/content-moderation.js';
import { HttpError } from '../../common/errors.js';

const ROOM_TTL_MS = 2 * 60 * 60 * 1000;
const MAX_ROOMS = 500;
const ROOM_ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

const rooms = new Map();

function pruneExpiredRooms() {
  const cutoff = Date.now() - ROOM_TTL_MS;
  for (const [code, room] of rooms.entries()) {
    if (room.clients.size === 0 && room.updatedAtMs < cutoff) {
      rooms.delete(code);
    }
  }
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
    const oldest = rooms.keys().next().value;
    if (oldest) rooms.delete(oldest);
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

export function getWatchPartyRoom(rawCode) {
  const code = normalizeRoomCode(rawCode);
  const room = rooms.get(code);
  if (!room) {
    throw new HttpError(404, 'Watch party room not found or expired');
  }
  return formatRoomSnapshot(room);
}

export function getInternalWatchPartyRoom(rawCode) {
  const code = normalizeRoomCode(rawCode);
  return rooms.get(code) || null;
}

export function formatRoomSnapshot(room) {
  const participants = Array.from(room.clients.values()).map((c) => ({
    id: c.id,
    name: c.name,
    isHost: c.isHost,
  }));

  return {
    code: room.code,
    titleSlug: room.titleSlug,
    titleName: room.titleName,
    episodeId: room.episodeId,
    episodeNumber: room.episodeNumber,
    hostName: room.hostName,
    participantCount: participants.length,
    participants,
    state: {
      ...room.state,
      serverTimeMs: Date.now(),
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

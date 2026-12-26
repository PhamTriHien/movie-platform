import crypto from 'node:crypto';
import { WebSocketServer } from 'ws';
import { env } from '../../config/env.js';
import {
  WATCH_PARTY_REACTION_COOLDOWN_MS,
  appendWatchPartyChat,
  formatRoomParticipants,
  formatRoomSnapshot,
  getInternalWatchPartyRoom,
  isAllowedWatchPartyReaction,
  rotateWatchPartyHostToken,
  verifyWatchPartyHostToken,
} from './watch-party.service.js';

const MAX_ROOM_CLIENTS = 50;
const HEARTBEAT_INTERVAL_MS = 30_000;
const KICKED_CLOSE_CODE = 4003;
const KICKED_REASON_MESSAGE = 'Chủ phòng đã mời bạn khỏi phòng xem chung.';
const DEFAULT_MAX_UPGRADES_PER_MINUTE = 60;
const DEFAULT_UPGRADE_WINDOW_MS = 60_000;
const MAX_TRACKED_UPGRADE_IPS = 5000;

function safeSend(ws, payload) {
  if (ws.readyState === 1) {
    ws.send(JSON.stringify(payload));
  }
}

function broadcastRoom(room, payload, excludeClientId = null) {
  const serialized = JSON.stringify(payload);
  for (const client of room.clients.values()) {
    if (excludeClientId && client.clientId === excludeClientId) continue;
    if (client.ws.readyState === 1) {
      client.ws.send(serialized);
    }
  }
}

function isAllowedWsOrigin(rawOrigin) {
  if (!rawOrigin || env.corsOrigins.includes('*')) {
    return true;
  }
  const normalized = String(rawOrigin).trim().replace(/\/+$/, '');
  if (!normalized) {
    return true;
  }
  return env.corsOrigins.some((origin) => origin.trim().replace(/\/+$/, '') === normalized);
}

function resolveTrustedProxyHops(trustProxy) {
  if (trustProxy === true) {
    return 1;
  }
  if (typeof trustProxy === 'number') {
    return Number.isInteger(trustProxy) && trustProxy >= 1 ? trustProxy : 0;
  }
  if (typeof trustProxy === 'string') {
    const trimmed = trustProxy.trim();
    if (/^\d+$/.test(trimmed)) {
      const parsed = Number.parseInt(trimmed, 10);
      return parsed >= 1 ? parsed : 0;
    }
    if (trimmed.length > 0 && trimmed.toLowerCase() !== 'false') {
      return 1;
    }
  }
  return 0;
}

export function resolveUpgradeClientIp(request) {
  const hops = resolveTrustedProxyHops(env.trustProxy);
  if (hops >= 1) {
    const rawForwarded = request.headers?.['x-forwarded-for'];
    const forwarded = Array.isArray(rawForwarded) ? rawForwarded.join(',') : rawForwarded;
    if (typeof forwarded === 'string' && forwarded.trim()) {
      const parts = forwarded
        .split(',')
        .map((part) => part.trim())
        .filter(Boolean);
      if (parts.length > 0) {
        return parts[Math.max(0, parts.length - hops)];
      }
    }
  }
  return request.socket?.remoteAddress || 'unknown';
}

export function attachWatchPartyWebSocketServer(httpServer, options = {}) {
  const wss = new WebSocketServer({ noServer: true, maxPayload: 64 * 1024 });
  const maxUpgradesPerMinute =
    Number.isFinite(Number(options.maxUpgradesPerMinute)) && Number(options.maxUpgradesPerMinute) > 0
      ? Math.floor(Number(options.maxUpgradesPerMinute))
      : DEFAULT_MAX_UPGRADES_PER_MINUTE;
  const upgradeWindowMs =
    Number.isFinite(Number(options.upgradeWindowMs)) && Number(options.upgradeWindowMs) >= 1000
      ? Math.floor(Number(options.upgradeWindowMs))
      : DEFAULT_UPGRADE_WINDOW_MS;
  const upgradeBuckets = new Map();

  function consumeUpgradeQuota(clientIp) {
    const nowMs = Date.now();
    if (upgradeBuckets.size >= MAX_TRACKED_UPGRADE_IPS) {
      for (const [ip, entry] of upgradeBuckets.entries()) {
        if (entry.resetAtMs <= nowMs) {
          upgradeBuckets.delete(ip);
        }
      }
      while (upgradeBuckets.size >= MAX_TRACKED_UPGRADE_IPS) {
        const oldestKey = upgradeBuckets.keys().next().value;
        if (oldestKey === undefined) break;
        upgradeBuckets.delete(oldestKey);
      }
    }

    let entry = upgradeBuckets.get(clientIp);
    if (!entry || entry.resetAtMs <= nowMs) {
      entry = { count: 0, resetAtMs: nowMs + upgradeWindowMs };
      upgradeBuckets.set(clientIp, entry);
    }
    entry.count += 1;
    const retryAfterSec = Math.max(1, Math.ceil((entry.resetAtMs - nowMs) / 1000));
    return {
      allowed: entry.count <= maxUpgradesPerMinute,
      retryAfterSec,
    };
  }

  const upgradeHandler = (request, socket, head) => {
    let url;
    try {
      url = new URL(request.url || '/', 'http://localhost');
    } catch {
      socket.destroy();
      return;
    }

    if (url.pathname !== '/v1/watch-party/ws') {
      return;
    }

    if (!isAllowedWsOrigin(request.headers.origin)) {
      socket.write('HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n');
      socket.destroy();
      return;
    }

    const clientIp = resolveUpgradeClientIp(request);
    const quota = consumeUpgradeQuota(clientIp);
    if (!quota.allowed) {
      socket.write(
        `HTTP/1.1 429 Too Many Requests\r\nRetry-After: ${quota.retryAfterSec}\r\nConnection: close\r\n\r\n`
      );
      socket.destroy();
      return;
    }

    const code = url.searchParams.get('code') || '';
    let room = null;
    try {
      room = getInternalWatchPartyRoom(code);
    } catch {
      room = null;
    }

    if (!room) {
      socket.write('HTTP/1.1 404 Not Found\r\nConnection: close\r\n\r\n');
      socket.destroy();
      return;
    }

    if (room.clients.size >= MAX_ROOM_CLIENTS) {
      socket.write('HTTP/1.1 429 Too Many Requests\r\nConnection: close\r\n\r\n');
      socket.destroy();
      return;
    }

    wss.handleUpgrade(request, socket, head, (ws) => {
      wss.emit('connection', ws, request, room, url);
    });
  };

  httpServer.on('upgrade', upgradeHandler);

  const heartbeatTimer = setInterval(() => {
    for (const ws of wss.clients) {
      if (ws.isAlive === false) {
        ws.terminate();
        continue;
      }
      ws.isAlive = false;
      if (ws.readyState === 1) {
        ws.ping();
      }
    }
  }, HEARTBEAT_INTERVAL_MS);
  if (typeof heartbeatTimer.unref === 'function') {
    heartbeatTimer.unref();
  }

  wss.on('connection', (ws, _request, room, url) => {
    ws.on('error', () => {
      try {
        ws.terminate();
      } catch {
        // Ignore termination failures on broken sockets
      }
    });

    if (room.clients.size >= MAX_ROOM_CLIENTS) {
      ws.close(1013, 'Room is full');
      return;
    }

    ws.isAlive = true;
    ws.on('pong', () => {
      ws.isAlive = true;
    });

    let clientId = crypto.randomUUID().slice(0, 12);
    while (room.clients.has(clientId)) {
      clientId = crypto.randomUUID().slice(0, 12);
    }
    const rawName = (url.searchParams.get('name') || '').trim();
    const hasRoomHostToken = typeof room.hostToken === 'string' && room.hostToken.length > 0;
    const hasValidHostToken = verifyWatchPartyHostToken(room, url.searchParams.get('hostToken'));
    const requestedHost = url.searchParams.get('role') === 'host';
    const hasExistingHost = Array.from(room.clients.values()).some((c) => c.isHost);
    const isHost = hasRoomHostToken
      ? hasValidHostToken
      : !hasExistingHost && !room.hostClientClaimed && room.clients.size === 0 && requestedHost;
    if (isHost) {
      for (const other of room.clients.values()) {
        if (other.isHost) {
          other.isHost = false;
        }
      }
      room.hostClientClaimed = true;
    }
    const displayName = rawName
      ? rawName.slice(0, 40)
      : isHost
        ? room.hostName
        : `Khách ${room.clients.size + 1}`;
    const joinedAt = new Date().toISOString();

    const clientRecord = {
      clientId,
      id: clientId,
      displayName,
      name: displayName,
      isHost,
      joinedAt,
      ws,
      lastChatAt: 0,
      lastReactionAt: 0,
      kicked: false,
      evicted: false,
    };
    room.clients.set(clientId, clientRecord);
    room.updatedAtMs = Date.now();

    const initialSnapshot = formatRoomSnapshot(room);
    safeSend(ws, {
      type: 'room_snapshot',
      selfClientId: clientId,
      selfIsHost: isHost,
      serverTimeMs: initialSnapshot.serverTimeMs,
      participantCount: initialSnapshot.participantCount,
      participants: initialSnapshot.participants,
      state: initialSnapshot.state,
      room: initialSnapshot,
    });

    broadcastRoom(
      room,
      {
        type: 'participants_update',
        participantCount: room.clients.size,
        participants: initialSnapshot.participants,
      },
      clientId
    );

    ws.on('message', (rawData) => {
      let msg;
      try {
        msg = JSON.parse(rawData.toString());
      } catch {
        return;
      }
      if (!msg || typeof msg !== 'object') return;

      if (msg.type === 'auth') {
        if (!verifyWatchPartyHostToken(room, msg.hostToken)) {
          safeSend(ws, {
            type: 'auth_error',
            code: 'INVALID_HOST_TOKEN',
            message: 'Mã xác thực chủ phòng không hợp lệ.',
          });
          return;
        }
        for (const other of room.clients.values()) {
          if (other.clientId !== clientRecord.clientId && other.isHost) {
            other.isHost = false;
          }
        }
        clientRecord.isHost = true;
        room.hostClientClaimed = true;
        room.hostName = clientRecord.displayName;
        room.updatedAtMs = Date.now();

        safeSend(ws, {
          type: 'auth_ok',
          selfClientId: clientId,
          selfIsHost: true,
          isHost: true,
          serverTimeMs: Date.now(),
        });

        broadcastRoom(room, {
          type: 'participants_update',
          participantCount: room.clients.size,
          participants: formatRoomParticipants(room),
        });
        return;
      }

      if (msg.type === 'clock_ping') {
        const clientSentAtMs =
          msg.clientSentAtMs !== undefined &&
          msg.clientSentAtMs !== null &&
          Number.isFinite(Number(msg.clientSentAtMs))
            ? Number(msg.clientSentAtMs)
            : null;
        safeSend(ws, {
          type: 'clock_pong',
          clientSentAtMs,
          serverTimeMs: Date.now(),
        });
        return;
      }

      if (msg.type === 'ping') {
        safeSend(ws, { type: 'pong', serverTimeMs: Date.now() });
        return;
      }

      if (msg.type === 'room_state' || msg.type === 'request_sync') {
        const snapshot = formatRoomSnapshot(room);
        safeSend(ws, {
          type: 'room_state',
          selfClientId: clientId,
          selfIsHost: clientRecord.isHost,
          serverTimeMs: snapshot.serverTimeMs,
          participantCount: snapshot.participantCount,
          participants: snapshot.participants,
          state: snapshot.state,
          room: snapshot,
        });
        return;
      }

      if (msg.type === 'state_sync') {
        if (!clientRecord.isHost) {
          return;
        }
        const isPlaying = Boolean(msg.isPlaying !== undefined ? msg.isPlaying : msg.playing);
        const positionSeconds = Number.isFinite(Number(msg.positionSeconds))
          ? Math.max(0, Number(msg.positionSeconds))
          : room.state.positionSeconds;
        const playbackRate = Number.isFinite(Number(msg.playbackRate))
          ? Math.min(2.0, Math.max(0.5, Number(msg.playbackRate)))
          : room.state.playbackRate;
        const nextEpisodeId =
          typeof msg.episodeId === 'string' && msg.episodeId.trim()
            ? msg.episodeId.trim()
            : room.state.episodeId;
        const nowMs = Date.now();

        room.episodeId = nextEpisodeId;
        room.state = {
          playing: isPlaying,
          isPlaying,
          positionSeconds,
          playbackRate,
          episodeId: nextEpisodeId,
          updatedBy: clientRecord.displayName,
          serverTimeMs: nowMs,
        };
        room.updatedAtMs = nowMs;

        broadcastRoom(
          room,
          {
            type: 'state_sync',
            serverTimeMs: nowMs,
            playing: isPlaying,
            isPlaying,
            positionSeconds,
            playbackRate,
            episodeId: nextEpisodeId,
            state: room.state,
          },
          clientId
        );
        return;
      }

      if (msg.type === 'reaction') {
        const emoji = typeof msg.emoji === 'string' ? msg.emoji.trim() : '';
        if (!isAllowedWatchPartyReaction(emoji)) {
          safeSend(ws, {
            type: 'error',
            code: 'INVALID_REACTION',
            message: 'Biểu cảm không được hỗ trợ.',
          });
          return;
        }
        const nowMs = Date.now();
        if (nowMs - clientRecord.lastReactionAt < WATCH_PARTY_REACTION_COOLDOWN_MS) {
          safeSend(ws, {
            type: 'error',
            code: 'REACTION_RATE_LIMITED',
            message: 'Bạn đang gửi biểu cảm quá nhanh.',
          });
          return;
        }
        clientRecord.lastReactionAt = nowMs;
        room.updatedAtMs = nowMs;
        broadcastRoom(room, {
          type: 'reaction',
          clientId: clientRecord.clientId,
          displayName: clientRecord.displayName,
          emoji,
          serverTimeMs: nowMs,
        });
        return;
      }

      if (msg.type === 'kick_participant') {
        if (!clientRecord.isHost) {
          safeSend(ws, {
            type: 'error',
            code: 'HOST_ONLY',
            message: 'Chỉ chủ phòng mới có quyền mời thành viên ra khỏi phòng.',
          });
          return;
        }
        const targetClientId =
          typeof msg.targetClientId === 'string' ? msg.targetClientId.trim() : '';
        const target = targetClientId ? room.clients.get(targetClientId) : null;
        if (!target) {
          safeSend(ws, {
            type: 'error',
            code: 'PARTICIPANT_NOT_FOUND',
            message: 'Không tìm thấy thành viên trong phòng.',
          });
          return;
        }
        if (target.clientId === clientRecord.clientId || target.isHost) {
          safeSend(ws, {
            type: 'error',
            code: 'CANNOT_KICK_HOST',
            message: 'Không thể mời chủ phòng ra khỏi phòng.',
          });
          return;
        }

        target.kicked = true;
        room.clients.delete(target.clientId);
        room.updatedAtMs = Date.now();

        safeSend(target.ws, {
          type: 'kicked',
          reason: KICKED_REASON_MESSAGE,
        });
        target.ws.close(KICKED_CLOSE_CODE, 'Kicked by host');

        broadcastRoom(room, {
          type: 'participants_update',
          participantCount: room.clients.size,
          participants: formatRoomParticipants(room),
        });
        return;
      }

      if (msg.type === 'transfer_host') {
        if (!clientRecord.isHost) {
          safeSend(ws, {
            type: 'error',
            code: 'HOST_ONLY',
            message: 'Chỉ chủ phòng mới có quyền chuyển quyền chủ phòng.',
          });
          return;
        }
        const targetClientId =
          typeof msg.targetClientId === 'string' ? msg.targetClientId.trim() : '';
        const target = targetClientId ? room.clients.get(targetClientId) : null;
        if (!target) {
          safeSend(ws, {
            type: 'error',
            code: 'PARTICIPANT_NOT_FOUND',
            message: 'Không tìm thấy thành viên trong phòng.',
          });
          return;
        }
        if (target.clientId === clientRecord.clientId) {
          safeSend(ws, {
            type: 'error',
            code: 'ALREADY_HOST',
            message: 'Bạn đã là chủ phòng.',
          });
          return;
        }

        clientRecord.isHost = false;
        target.isHost = true;
        room.hostName = target.displayName;
        const freshHostToken = rotateWatchPartyHostToken(room);

        safeSend(target.ws, {
          type: 'host_promoted',
          isHost: true,
          hostToken: freshHostToken,
        });

        broadcastRoom(room, {
          type: 'host_changed',
          newHostClientId: target.clientId,
          newHostName: target.displayName,
          serverTimeMs: Date.now(),
        });

        broadcastRoom(room, {
          type: 'participants_update',
          participantCount: room.clients.size,
          participants: formatRoomParticipants(room),
        });
        return;
      }

      if (msg.type === 'chat_message') {
        const now = Date.now();
        if (now - clientRecord.lastChatAt < 800) {
          safeSend(ws, { type: 'error', message: 'Bạn đang gửi tin nhắn quá nhanh.' });
          return;
        }
        clientRecord.lastChatAt = now;
        try {
          const saved = appendWatchPartyChat(room, {
            senderName: clientRecord.displayName,
            text: msg.text,
          });
          broadcastRoom(room, {
            type: 'chat_message',
            message: saved,
          });
        } catch (err) {
          safeSend(ws, { type: 'error', message: err?.message || 'Tin nhắn không hợp lệ.' });
        }
      }
    });

    ws.on('close', () => {
      if (clientRecord.kicked || clientRecord.evicted) {
        return;
      }
      const wasHost = clientRecord.isHost;
      room.clients.delete(clientId);
      room.updatedAtMs = Date.now();

      const hasRemainingHost = Array.from(room.clients.values()).some((c) => c.isHost);
      if (wasHost && !hasRemainingHost && room.clients.size > 0) {
        const nextHost = room.clients.values().next().value;
        if (nextHost) {
          nextHost.isHost = true;
          room.hostName = nextHost.displayName;
          const freshHostToken = rotateWatchPartyHostToken(room);
          safeSend(nextHost.ws, {
            type: 'host_promoted',
            isHost: true,
            hostToken: freshHostToken,
          });
          broadcastRoom(room, {
            type: 'host_changed',
            newHostClientId: nextHost.clientId,
            newHostName: nextHost.displayName,
            serverTimeMs: Date.now(),
          });
        }
      }

      broadcastRoom(room, {
        type: 'participants_update',
        participantCount: room.clients.size,
        participants: formatRoomParticipants(room),
      });
    });
  });

  return {
    close() {
      clearInterval(heartbeatTimer);
      upgradeBuckets.clear();
      httpServer.off('upgrade', upgradeHandler);
      wss.close();
    },
  };
}

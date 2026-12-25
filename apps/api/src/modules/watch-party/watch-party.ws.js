import crypto from 'node:crypto';
import { WebSocketServer } from 'ws';
import { env } from '../../config/env.js';
import {
  appendWatchPartyChat,
  formatRoomSnapshot,
  getInternalWatchPartyRoom,
  verifyWatchPartyHostToken,
} from './watch-party.service.js';

const MAX_ROOM_CLIENTS = 50;
const HEARTBEAT_INTERVAL_MS = 30_000;

function safeSend(ws, payload) {
  if (ws.readyState === 1) {
    ws.send(JSON.stringify(payload));
  }
}

function broadcastRoom(room, payload, excludeClientId = null) {
  const serialized = JSON.stringify(payload);
  for (const client of room.clients.values()) {
    if (excludeClientId && client.id === excludeClientId) continue;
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

export function attachWatchPartyWebSocketServer(httpServer) {
  const wss = new WebSocketServer({ noServer: true, maxPayload: 64 * 1024 });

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
    if (room.clients.size >= MAX_ROOM_CLIENTS) {
      ws.close(1013, 'Room is full');
      return;
    }

    ws.isAlive = true;
    ws.on('pong', () => {
      ws.isAlive = true;
    });

    const clientId = crypto.randomUUID();
    const rawName = (url.searchParams.get('name') || '').trim();
    const hasTokenParam = url.searchParams.has('hostToken');
    const hasValidHostToken = verifyWatchPartyHostToken(room, url.searchParams.get('hostToken'));
    const requestedHost = url.searchParams.get('role') === 'host';
    const hasExistingHost = Array.from(room.clients.values()).some((c) => c.isHost);
    const isHost = hasTokenParam
      ? hasValidHostToken
      : (!hasExistingHost && !room.hostClientClaimed && room.clients.size === 0 && requestedHost);
    if (isHost) {
      room.hostClientClaimed = true;
    }
    const name = rawName ? rawName.slice(0, 40) : isHost ? room.hostName : `Khách ${room.clients.size + 1}`;

    const clientRecord = { id: clientId, name, isHost, ws, lastChatAt: 0 };
    room.clients.set(clientId, clientRecord);
    room.updatedAtMs = Date.now();

    safeSend(ws, {
      type: 'room_snapshot',
      selfClientId: clientId,
      selfIsHost: isHost,
      room: formatRoomSnapshot(room),
    });

    broadcastRoom(
      room,
      {
        type: 'participants_update',
        participantCount: room.clients.size,
        participants: formatRoomSnapshot(room).participants,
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

      if (msg.type === 'ping') {
        safeSend(ws, { type: 'pong', serverTimeMs: Date.now() });
        return;
      }

      if (msg.type === 'state_sync') {
        if (!clientRecord.isHost) {
          return;
        }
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

        room.episodeId = nextEpisodeId;
        room.state = {
          playing: Boolean(msg.playing),
          positionSeconds,
          playbackRate,
          episodeId: nextEpisodeId,
          updatedBy: clientRecord.name,
          serverTimeMs: Date.now(),
        };
        room.updatedAtMs = Date.now();

        broadcastRoom(
          room,
          {
            type: 'state_sync',
            state: room.state,
          },
          clientId
        );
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
            senderName: clientRecord.name,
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
      const wasHost = clientRecord.isHost;
      room.clients.delete(clientId);
      room.updatedAtMs = Date.now();

      if (wasHost && room.clients.size > 0) {
        const nextHost = room.clients.values().next().value;
        if (nextHost) {
          nextHost.isHost = true;
          room.hostName = nextHost.name;
          safeSend(nextHost.ws, { type: 'host_promoted', isHost: true });
        }
      }

      broadcastRoom(room, {
        type: 'participants_update',
        participantCount: room.clients.size,
        participants: formatRoomSnapshot(room).participants,
      });
    });
  });

  return {
    close() {
      clearInterval(heartbeatTimer);
      httpServer.off('upgrade', upgradeHandler);
      wss.close();
    },
  };
}

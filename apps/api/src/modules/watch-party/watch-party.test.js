import assert from 'node:assert/strict';
import http from 'node:http';
import test from 'node:test';
import WebSocket from 'ws';
import { HttpError } from '../../common/errors.js';
import {
  ALLOWED_WATCH_PARTY_REACTIONS,
  IDLE_ROOM_EVICTION_MS,
  MAX_WATCH_PARTY_ROOMS,
  ROOM_EVICTED_CLOSE_CODE,
  clearWatchPartyRoomsForTests,
  createWatchPartyRoom,
  getInternalWatchPartyRoom,
  getWatchPartyRoom,
  verifyWatchPartyHostToken,
} from './watch-party.service.js';
import { env } from '../../config/env.js';
import { attachWatchPartyWebSocketServer, resolveUpgradeClientIp } from './watch-party.ws.js';

function waitMs(ms) {
  return new Promise((resolve) => {
    setTimeout(resolve, ms);
  });
}

function connectClient(url) {
  const ws = new WebSocket(url);
  const messages = [];
  const waiters = [];

  ws.on('message', (raw) => {
    const parsed = JSON.parse(raw.toString());
    messages.push(parsed);
    for (let i = waiters.length - 1; i >= 0; i -= 1) {
      const waiter = waiters[i];
      if (waiter.predicate(parsed)) {
        waiters.splice(i, 1);
        clearTimeout(waiter.timer);
        waiter.resolve(parsed);
      }
    }
  });

  function nextMessage(predicate, timeoutMs = 2000) {
    const existing = messages.find(predicate);
    if (existing) {
      return Promise.resolve(existing);
    }
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        const idx = waiters.findIndex((w) => w.resolve === resolve);
        if (idx >= 0) waiters.splice(idx, 1);
        reject(new Error(`Timed out waiting for WS message. Seen: ${JSON.stringify(messages)}`));
      }, timeoutMs);
      waiters.push({ predicate, resolve, timer });
    });
  }

  const closePromise = new Promise((resolve) => {
    ws.on('close', (code, reason) => {
      resolve({ code, reason: reason?.toString() || '' });
    });
  });

  return { ws, messages, nextMessage, closePromise };
}

test('Watch Party 2.0 emits single authoritative room_snapshot on connect, assigns 12-char clientId roster, projects live playhead, and handles clock_ping/clock_pong', async () => {
  clearWatchPartyRoomsForTests();
  const created = createWatchPartyRoom({
    titleSlug: 'attack-on-titan',
    titleName: 'Attack on Titan',
    episodeId: 'ep-1',
    episodeNumber: 1,
    hostName: 'Lan',
  });

  const server = http.createServer();
  const wsBridge = attachWatchPartyWebSocketServer(server);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();

  const host = connectClient(
    `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=Lan&hostToken=${encodeURIComponent(created.hostToken)}`
  );
  const guest = connectClient(
    `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=Minh`
  );

  try {
    const hostSnap = await host.nextMessage((m) => m.type === 'room_snapshot');
    const guestSnap = await guest.nextMessage((m) => m.type === 'room_snapshot');

    await waitMs(40);
    // Single authoritative room_snapshot on connect (no duplicate room_state emitted immediately)
    assert.equal(host.messages.some((m) => m.type === 'room_state'), false);
    assert.equal(guest.messages.some((m) => m.type === 'room_state'), false);

    assert.equal(hostSnap.selfClientId.length, 12);
    assert.equal(guestSnap.selfClientId.length, 12);
    assert.notEqual(hostSnap.selfClientId, guestSnap.selfClientId);
    assert.equal(typeof hostSnap.serverTimeMs, 'number');
    assert.equal(typeof guestSnap.state.serverTimeMs, 'number');
    assert.equal(hostSnap.participantCount, 1);

    // Explicit request_sync still returns room_state on demand
    guest.ws.send(JSON.stringify({ type: 'request_sync' }));
    const explicitState = await guest.nextMessage((m) => m.type === 'room_state');
    assert.equal(explicitState.selfClientId, guestSnap.selfClientId);

    // Lightweight clock calibration via clock_ping -> clock_pong
    const clientSentAtMs = Date.now() - 1234;
    guest.ws.send(JSON.stringify({ type: 'clock_ping', clientSentAtMs }));
    const clockPong = await guest.nextMessage((m) => m.type === 'clock_pong');
    assert.equal(clockPong.clientSentAtMs, clientSentAtMs);
    assert.equal(typeof clockPong.serverTimeMs, 'number');
    assert.ok(clockPong.serverTimeMs > 0);

    const rosterUpdate = await host.nextMessage(
      (m) => m.type === 'participants_update' && m.participants.length === 2
    );
    for (const p of rosterUpdate.participants) {
      assert.equal(typeof p.clientId, 'string');
      assert.equal(p.clientId.length, 12);
      assert.equal(typeof p.displayName, 'string');
      assert.equal(typeof p.isHost, 'boolean');
      assert.ok(!Number.isNaN(Date.parse(p.joinedAt)));
    }
    assert.ok(rosterUpdate.participants.some((p) => p.displayName === 'Lan' && p.isHost));
    assert.ok(rosterUpdate.participants.some((p) => p.displayName === 'Minh' && !p.isHost));

    const beforeSyncMs = Date.now();
    host.ws.send(
      JSON.stringify({
        type: 'state_sync',
        isPlaying: true,
        positionSeconds: 120.5,
        playbackRate: 1.0,
        episodeId: 'ep-1',
      })
    );

    const syncMsg = await guest.nextMessage((m) => m.type === 'state_sync');
    assert.equal(syncMsg.isPlaying, true);
    assert.equal(syncMsg.state.playing, true);
    assert.equal(syncMsg.state.isPlaying, true);
    assert.equal(syncMsg.state.positionSeconds, 120.5);
    assert.ok(syncMsg.serverTimeMs >= beforeSyncMs);
    assert.equal(syncMsg.serverTimeMs, syncMsg.state.serverTimeMs);

    await waitMs(250);
    const lateGuest = connectClient(
      `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=Hoa`
    );
    try {
      const lateSnap = await lateGuest.nextMessage((m) => m.type === 'room_snapshot');
      assert.equal(lateSnap.state.isPlaying, true);
      assert.ok(
        lateSnap.state.positionSeconds >= 120.65,
        `Expected projected position >= 120.65, got ${lateSnap.state.positionSeconds}`
      );
      assert.ok(lateSnap.serverTimeMs >= syncMsg.serverTimeMs + 200);
    } finally {
      lateGuest.ws.close();
    }
  } finally {
    host.ws.close();
    guest.ws.close();
    wsBridge.close();
    await new Promise((resolve) => server.close(resolve));
  }
});

test('Watch Party 2.0 blocks unauthenticated ?role=host first-join hijack and supports WS auth frame with hostToken', async () => {
  clearWatchPartyRoomsForTests();
  const created = createWatchPartyRoom({
    titleSlug: 'one-piece',
    titleName: 'One Piece',
    episodeId: 'ep-1000',
    hostName: 'RealHost',
  });

  const server = http.createServer();
  const wsBridge = attachWatchPartyWebSocketServer(server);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();

  // Attacker connects FIRST with ?role=host and no hostToken -> MUST NOT gain host
  const attacker = connectClient(
    `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=Attacker&role=host`
  );
  // Real host connects without token in URL, then authenticates via initial { type: 'auth', hostToken } frame
  const realHost = connectClient(
    `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=RealHost`
  );

  try {
    const attackerSnap = await attacker.nextMessage((m) => m.type === 'room_snapshot');
    assert.equal(attackerSnap.selfIsHost, false);

    const realHostSnap = await realHost.nextMessage((m) => m.type === 'room_snapshot');
    assert.equal(realHostSnap.selfIsHost, false);

    // Invalid auth frame rejected
    attacker.ws.send(JSON.stringify({ type: 'auth', hostToken: 'wrong-token' }));
    const authErr = await attacker.nextMessage((m) => m.type === 'auth_error');
    assert.equal(authErr.code, 'INVALID_HOST_TOKEN');

    // Attacker state_sync is ignored
    attacker.ws.send(JSON.stringify({ type: 'state_sync', isPlaying: true, positionSeconds: 999 }));

    // Real host authenticates via WS frame
    realHost.ws.send(JSON.stringify({ type: 'auth', hostToken: created.hostToken }));
    const authOk = await realHost.nextMessage((m) => m.type === 'auth_ok');
    assert.equal(authOk.selfIsHost, true);
    assert.equal(authOk.isHost, true);

    realHost.ws.send(JSON.stringify({ type: 'state_sync', isPlaying: true, positionSeconds: 33.5 }));
    const synced = await attacker.nextMessage(
      (m) => m.type === 'state_sync' && m.state.positionSeconds === 33.5
    );
    assert.equal(synced.state.updatedBy, 'RealHost');
    assert.equal(
      realHost.messages.some((m) => m.type === 'state_sync' && m.state.positionSeconds === 999),
      false
    );
  } finally {
    attacker.ws.close();
    realHost.ws.close();
    wsBridge.close();
    await new Promise((resolve) => server.close(resolve));
  }
});

test('Watch Party 2.0 enforces reaction emoji allowlist and 400ms per-socket rate limit', async () => {
  clearWatchPartyRoomsForTests();
  const created = createWatchPartyRoom({
    titleSlug: 'jujutsu-kaisen',
    titleName: 'Jujutsu Kaisen',
    episodeId: 'ep-10',
    hostName: 'HostA',
  });

  const server = http.createServer();
  const wsBridge = attachWatchPartyWebSocketServer(server);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();

  const host = connectClient(
    `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=HostA&hostToken=${encodeURIComponent(created.hostToken)}`
  );
  const guest = connectClient(
    `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=GuestB`
  );

  try {
    await host.nextMessage((m) => m.type === 'room_snapshot');
    const guestSnap = await guest.nextMessage((m) => m.type === 'room_snapshot');
    assert.deepEqual(ALLOWED_WATCH_PARTY_REACTIONS, ['🔥', '😂', '😮', '❤️', '👏', '😢', '🍿', '⚡']);

    guest.ws.send(JSON.stringify({ type: 'reaction', emoji: '💩' }));
    const invalidErr = await guest.nextMessage(
      (m) => m.type === 'error' && m.code === 'INVALID_REACTION'
    );
    assert.ok(invalidErr.message);

    guest.ws.send(JSON.stringify({ type: 'reaction', emoji: '🔥' }));
    const hostReaction = await host.nextMessage((m) => m.type === 'reaction' && m.emoji === '🔥');
    const guestReaction = await guest.nextMessage((m) => m.type === 'reaction' && m.emoji === '🔥');
    assert.equal(hostReaction.clientId, guestSnap.selfClientId);
    assert.equal(hostReaction.displayName, 'GuestB');
    assert.equal(typeof hostReaction.serverTimeMs, 'number');
    assert.equal(guestReaction.emoji, '🔥');

    guest.ws.send(JSON.stringify({ type: 'reaction', emoji: '😂' }));
    const rateErr = await guest.nextMessage(
      (m) => m.type === 'error' && m.code === 'REACTION_RATE_LIMITED'
    );
    assert.ok(rateErr.message);
    assert.equal(
      host.messages.some((m) => m.type === 'reaction' && m.emoji === '😂'),
      false
    );

    await waitMs(430);
    guest.ws.send(JSON.stringify({ type: 'reaction', emoji: '⚡' }));
    const secondReaction = await host.nextMessage((m) => m.type === 'reaction' && m.emoji === '⚡');
    assert.equal(secondReaction.clientId, guestSnap.selfClientId);
  } finally {
    host.ws.close();
    guest.ws.close();
    wsBridge.close();
    await new Promise((resolve) => server.close(resolve));
  }
});

test('Watch Party 2.0 supports host-only kick_participant (code 4003) and transfer_host with fresh hostToken', async () => {
  clearWatchPartyRoomsForTests();
  const created = createWatchPartyRoom({
    titleSlug: 'demon-slayer',
    titleName: 'Demon Slayer',
    episodeId: 'ep-3',
    hostName: 'An',
  });

  const server = http.createServer();
  const wsBridge = attachWatchPartyWebSocketServer(server);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();

  const host = connectClient(
    `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=An&hostToken=${encodeURIComponent(created.hostToken)}`
  );
  const guest1 = connectClient(
    `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=Binh`
  );
  const guest2 = connectClient(
    `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=Chi`
  );

  try {
    const hostSnap = await host.nextMessage((m) => m.type === 'room_snapshot');
    const guest1Snap = await guest1.nextMessage((m) => m.type === 'room_snapshot');
    const guest2Snap = await guest2.nextMessage((m) => m.type === 'room_snapshot');

    guest1.ws.send(
      JSON.stringify({ type: 'kick_participant', targetClientId: guest2Snap.selfClientId })
    );
    const kickDenied = await guest1.nextMessage(
      (m) => m.type === 'error' && m.code === 'HOST_ONLY'
    );
    assert.ok(kickDenied.message);

    host.ws.send(
      JSON.stringify({ type: 'kick_participant', targetClientId: hostSnap.selfClientId })
    );
    const selfKickErr = await host.nextMessage(
      (m) => m.type === 'error' && m.code === 'CANNOT_KICK_HOST'
    );
    assert.ok(selfKickErr.message);

    host.ws.send(
      JSON.stringify({ type: 'kick_participant', targetClientId: guest1Snap.selfClientId })
    );
    const kickedMsg = await guest1.nextMessage((m) => m.type === 'kicked');
    assert.equal(kickedMsg.reason, 'Chủ phòng đã mời bạn khỏi phòng xem chung.');
    const closeInfo = await guest1.closePromise;
    assert.equal(closeInfo.code, 4003);

    const afterKickUpdate = await guest2.nextMessage(
      (m) =>
        m.type === 'participants_update' &&
        m.participantCount === 2 &&
        !m.participants.some((p) => p.clientId === guest1Snap.selfClientId)
    );
    assert.equal(afterKickUpdate.participants.length, 2);

    const oldToken = created.hostToken;
    host.ws.send(
      JSON.stringify({ type: 'transfer_host', targetClientId: guest2Snap.selfClientId })
    );

    const promoted = await guest2.nextMessage((m) => m.type === 'host_promoted');
    assert.equal(promoted.isHost, true);
    assert.ok(typeof promoted.hostToken === 'string' && promoted.hostToken.length >= 20);
    assert.notEqual(promoted.hostToken, oldToken);

    const roomObj = getInternalWatchPartyRoom(created.code);
    assert.equal(verifyWatchPartyHostToken(roomObj, oldToken), false);
    assert.equal(verifyWatchPartyHostToken(roomObj, promoted.hostToken), true);

    const hostChanged = await host.nextMessage((m) => m.type === 'host_changed');
    assert.equal(hostChanged.newHostClientId, guest2Snap.selfClientId);
    assert.equal(hostChanged.newHostName, 'Chi');

    const afterTransferRoster = await host.nextMessage(
      (m) =>
        m.type === 'participants_update' &&
        m.participants.some((p) => p.clientId === guest2Snap.selfClientId && p.isHost) &&
        m.participants.some((p) => p.clientId === hostSnap.selfClientId && !p.isHost)
    );
    assert.equal(afterTransferRoster.participants.length, 2);

    host.ws.send(JSON.stringify({ type: 'state_sync', isPlaying: true, positionSeconds: 777 }));
    guest2.ws.send(JSON.stringify({ type: 'state_sync', isPlaying: true, positionSeconds: 55.5 }));

    const newHostSync = await host.nextMessage(
      (m) => m.type === 'state_sync' && m.state.positionSeconds === 55.5
    );
    assert.equal(newHostSync.state.updatedBy, 'Chi');
    assert.equal(
      guest2.messages.some((m) => m.type === 'state_sync' && m.state.positionSeconds === 777),
      false
    );
  } finally {
    host.ws.close();
    guest1.ws.close();
    guest2.ws.close();
    wsBridge.close();
    await new Promise((resolve) => server.close(resolve));
  }
});

test('Watch Party 2.0 MAX_ROOMS evicts empty rooms first, closes evicted idle room sockets with code 4004, and throws 503 when all rooms are actively occupied', async () => {
  clearWatchPartyRoomsForTests();

  const server = http.createServer();
  const wsBridge = attachWatchPartyWebSocketServer(server);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();

  const liveSocketRoom = createWatchPartyRoom({
    titleSlug: 'idle-room-movie',
    episodeId: 'ep-1',
    hostName: 'IdleHost',
  });
  const liveClient = connectClient(
    `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${liveSocketRoom.code}&name=IdleHost&hostToken=${encodeURIComponent(liveSocketRoom.hostToken)}`
  );

  try {
    await liveClient.nextMessage((m) => m.type === 'room_snapshot');

    const emptyRoom = createWatchPartyRoom({
      titleSlug: 'empty-room-movie',
      episodeId: 'ep-1',
      hostName: 'EmptyHost',
    });
    const emptyInternal = getInternalWatchPartyRoom(emptyRoom.code);
    emptyInternal.updatedAtMs = Date.now() - 10_000;

    // Fill remaining 498 slots with actively occupied rooms
    const occupiedCodes = [];
    for (let i = 0; i < MAX_WATCH_PARTY_ROOMS - 2; i += 1) {
      const r = createWatchPartyRoom({
        titleSlug: `movie-${i}`,
        episodeId: 'ep-1',
      });
      const internal = getInternalWatchPartyRoom(r.code);
      internal.clients.set(`stub-${i}`, {
        clientId: `stub-${i}`,
        displayName: 'Viewer',
        isHost: true,
        joinedAt: new Date().toISOString(),
        ws: { readyState: 1, send() {}, close() {} },
        kicked: false,
        evicted: false,
      });
      occupiedCodes.push(r.code);
    }

    // 1. At capacity with 1 empty room -> evicts the empty room, leaving occupied live room untouched
    const replacement = createWatchPartyRoom({
      titleSlug: 'new-room-1',
      episodeId: 'ep-1',
    });
    assert.equal(getInternalWatchPartyRoom(emptyRoom.code), null);
    assert.ok(getInternalWatchPartyRoom(liveSocketRoom.code));

    // Occupy replacement room too so ALL 500 rooms now have active clients
    const repInternal = getInternalWatchPartyRoom(replacement.code);
    repInternal.clients.set('stub-rep', {
      clientId: 'stub-rep',
      displayName: 'Viewer',
      isHost: true,
      joinedAt: new Date().toISOString(),
      ws: { readyState: 1, send() {}, close() {} },
      kicked: false,
      evicted: false,
    });

    // 2. All 500 rooms are actively occupied (none idle) -> throws 503 cleanly
    assert.throws(
      () => createWatchPartyRoom({ titleSlug: 'overflow', episodeId: 'ep-1' }),
      (err) => err instanceof HttpError && err.statusCode === 503
    );

    // 3. Age liveSocketRoom past IDLE_ROOM_EVICTION_MS -> evicted cleanly with WS close code 4004
    const liveInternal = getInternalWatchPartyRoom(liveSocketRoom.code);
    liveInternal.updatedAtMs = Date.now() - IDLE_ROOM_EVICTION_MS - 5_000;

    const afterIdleEvict = createWatchPartyRoom({
      titleSlug: 'new-room-2',
      episodeId: 'ep-1',
    });
    assert.ok(afterIdleEvict.code);
    assert.equal(getInternalWatchPartyRoom(liveSocketRoom.code), null);

    const evictedClose = await liveClient.closePromise;
    assert.equal(evictedClose.code, ROOM_EVICTED_CLOSE_CODE);
    assert.equal(evictedClose.reason, 'room_evicted');
  } finally {
    liveClient.ws.close();
    clearWatchPartyRoomsForTests();
    wsBridge.close();
    await new Promise((resolve) => server.close(resolve));
  }
});

test('Watch Party 2.0 enforces per-IP WebSocket upgrade rate limiter with HTTP 429', async () => {
  clearWatchPartyRoomsForTests();
  const created = createWatchPartyRoom({
    titleSlug: 'rate-limit-movie',
    episodeId: 'ep-1',
  });

  const server = http.createServer();
  const wsBridge = attachWatchPartyWebSocketServer(server, {
    maxUpgradesPerMinute: 3,
    upgradeWindowMs: 60_000,
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();

  const sockets = [];
  try {
    for (let i = 0; i < 3; i += 1) {
      const ws = new WebSocket(
        `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=Peer${i}`
      );
      await new Promise((resolve, reject) => {
        ws.on('open', resolve);
        ws.on('error', reject);
      });
      sockets.push(ws);
    }

    const rejected = await new Promise((resolve) => {
      const overflow = new WebSocket(
        `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=PeerBlocked`
      );
      overflow.on('unexpected-response', (_req, res) => {
        resolve({ statusCode: res.statusCode, retryAfter: res.headers['retry-after'] });
      });
      overflow.on('error', () => {});
    });

    assert.equal(rejected.statusCode, 429);
    assert.ok(Number(rejected.retryAfter) >= 1);
  } finally {
    for (const ws of sockets) {
      ws.close();
    }
    clearWatchPartyRoomsForTests();
    wsBridge.close();
    await new Promise((resolve) => server.close(resolve));
  }
});

test('Watch Party 2.0 ignores spoofed leftmost X-Forwarded-For values using trustProxy hop count', async () => {
  clearWatchPartyRoomsForTests();
  const originalTrustProxy = env.trustProxy;
  const created = createWatchPartyRoom({
    titleSlug: 'xff-rate-limit-movie',
    episodeId: 'ep-1',
  });

  const server = http.createServer();
  const wsBridge = attachWatchPartyWebSocketServer(server, {
    maxUpgradesPerMinute: 2,
    upgradeWindowMs: 60_000,
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();

  const sockets = [];
  try {
    env.trustProxy = 1;
    assert.equal(
      resolveUpgradeClientIp({
        headers: { 'x-forwarded-for': '1.1.1.1, 203.0.113.5' },
        socket: { remoteAddress: '127.0.0.1' },
      }),
      '203.0.113.5'
    );
    assert.equal(
      resolveUpgradeClientIp({
        headers: { 'x-forwarded-for': '2.2.2.2, 203.0.113.5' },
        socket: { remoteAddress: '127.0.0.1' },
      }),
      '203.0.113.5'
    );

    env.trustProxy = 2;
    assert.equal(
      resolveUpgradeClientIp({
        headers: { 'x-forwarded-for': '9.9.9.9, 203.0.113.5, 10.0.0.1' },
        socket: { remoteAddress: '127.0.0.1' },
      }),
      '203.0.113.5'
    );

    env.trustProxy = false;
    assert.equal(
      resolveUpgradeClientIp({
        headers: { 'x-forwarded-for': '1.1.1.1, 203.0.113.5' },
        socket: { remoteAddress: '198.51.100.7' },
      }),
      '198.51.100.7'
    );

    env.trustProxy = 1;
    for (const spoofedLeft of ['1.1.1.1', '2.2.2.2']) {
      const ws = new WebSocket(
        `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=Spoof`,
        { headers: { 'x-forwarded-for': `${spoofedLeft}, 203.0.113.5` } }
      );
      await new Promise((resolve, reject) => {
        ws.on('open', resolve);
        ws.on('error', reject);
      });
      sockets.push(ws);
    }

    const blocked = await new Promise((resolve) => {
      const overflow = new WebSocket(
        `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=SpoofBlocked`,
        { headers: { 'x-forwarded-for': '3.3.3.3, 203.0.113.5' } }
      );
      overflow.on('unexpected-response', (_req, res) => {
        resolve({ statusCode: res.statusCode, retryAfter: res.headers['retry-after'] });
      });
      overflow.on('error', () => {});
    });

    assert.equal(blocked.statusCode, 429);
    assert.ok(Number(blocked.retryAfter) >= 1);
  } finally {
    env.trustProxy = originalTrustProxy;
    for (const ws of sockets) {
      ws.close();
    }
    clearWatchPartyRoomsForTests();
    wsBridge.close();
    await new Promise((resolve) => server.close(resolve));
  }
});

test('v1.0.32 Watch Party: multi-tab ?hostToken reconnect clears old tab isHost without rotating token on old tab close, and getWatchPartyRoom prunes expired rooms', async () => {
  clearWatchPartyRoomsForTests();
  const created = createWatchPartyRoom({
    titleSlug: 'multi-tab-host-movie',
    episodeId: 'ep-1',
    hostName: 'HostMain',
  });
  const originalHostToken = created.hostToken;

  const server = http.createServer();
  const wsBridge = attachWatchPartyWebSocketServer(server);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();

  const tab1 = connectClient(
    `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=HostTab1&hostToken=${encodeURIComponent(originalHostToken)}`
  );
  const guest = connectClient(
    `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=Guest1`
  );

  let tab2 = null;
  try {
    const tab1Snap = await tab1.nextMessage((m) => m.type === 'room_snapshot');
    const guestSnap = await guest.nextMessage((m) => m.type === 'room_snapshot');
    assert.equal(tab1Snap.selfIsHost, true);
    assert.equal(guestSnap.selfIsHost, false);

    tab2 = connectClient(
      `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=HostTab2&hostToken=${encodeURIComponent(originalHostToken)}`
    );
    const tab2Snap = await tab2.nextMessage((m) => m.type === 'room_snapshot');
    assert.equal(tab2Snap.selfIsHost, true);
    const roomObj = getInternalWatchPartyRoom(created.code);
    const hostsAfterTab2 = Array.from(roomObj.clients.values()).filter((c) => c.isHost);
    assert.equal(hostsAfterTab2.length, 1);
    assert.equal(hostsAfterTab2[0].clientId, tab2Snap.selfClientId);

    tab1.ws.close();
    await tab2.nextMessage((m) => m.type === 'participants_update' && m.participantCount === 2);
    assert.equal(verifyWatchPartyHostToken(roomObj, originalHostToken), true);
    assert.equal(roomObj.clients.get(guestSnap.selfClientId)?.isHost, false);
    assert.equal(roomObj.clients.get(tab2Snap.selfClientId)?.isHost, true);

    tab2.ws.send(JSON.stringify({ type: 'state_sync', isPlaying: true, positionSeconds: 75 }));
    const synced = await guest.nextMessage((m) => m.type === 'state_sync');
    assert.equal(synced.isPlaying, true);
    assert.equal(synced.positionSeconds, 75);

    const stale = createWatchPartyRoom({ titleSlug: 'stale-room', episodeId: 'ep-9' });
    const staleInternal = getInternalWatchPartyRoom(stale.code);
    staleInternal.updatedAtMs = Date.now() - 3 * 60 * 60 * 1000;
    assert.throws(
      () => getWatchPartyRoom(stale.code),
      (err) => err instanceof HttpError && err.statusCode === 404
    );
  } finally {
    tab1.ws.close();
    guest.ws.close();
    tab2?.ws.close();
    clearWatchPartyRoomsForTests();
    wsBridge.close();
    await new Promise((resolve) => server.close(resolve));
  }
});

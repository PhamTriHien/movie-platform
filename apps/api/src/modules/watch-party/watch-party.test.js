import assert from 'node:assert/strict';
import http from 'node:http';
import test from 'node:test';
import WebSocket from 'ws';
import {
  ALLOWED_WATCH_PARTY_REACTIONS,
  clearWatchPartyRoomsForTests,
  createWatchPartyRoom,
  getInternalWatchPartyRoom,
  verifyWatchPartyHostToken,
} from './watch-party.service.js';
import { attachWatchPartyWebSocketServer } from './watch-party.ws.js';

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

test('Watch Party 2.0 assigns 12-char clientId roster, stamps serverTimeMs, and projects live clock-drift playhead', async () => {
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
    const hostState = await host.nextMessage((m) => m.type === 'room_state');
    const guestState = await guest.nextMessage((m) => m.type === 'room_state');

    assert.equal(hostState.selfClientId.length, 12);
    assert.equal(guestState.selfClientId.length, 12);
    assert.notEqual(hostState.selfClientId, guestState.selfClientId);
    assert.equal(typeof hostState.serverTimeMs, 'number');
    assert.equal(typeof guestState.state.serverTimeMs, 'number');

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

    // Wait 250ms then connect a late joiner -> room_state projects live playhead forward
    await waitMs(250);
    const lateGuest = connectClient(
      `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=Hoa`
    );
    try {
      const lateState = await lateGuest.nextMessage((m) => m.type === 'room_state');
      assert.equal(lateState.state.isPlaying, true);
      assert.ok(
        lateState.state.positionSeconds >= 120.65,
        `Expected projected position >= 120.65, got ${lateState.state.positionSeconds}`
      );
      assert.ok(lateState.serverTimeMs >= syncMsg.serverTimeMs + 200);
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
    await host.nextMessage((m) => m.type === 'room_state');
    const guestState = await guest.nextMessage((m) => m.type === 'room_state');
    assert.deepEqual(ALLOWED_WATCH_PARTY_REACTIONS, ['🔥', '😂', '😮', '❤️', '👏', '😢', '🍿', '⚡']);

    // Disallowed emoji rejected and never broadcast
    guest.ws.send(JSON.stringify({ type: 'reaction', emoji: '💩' }));
    const invalidErr = await guest.nextMessage(
      (m) => m.type === 'error' && m.code === 'INVALID_REACTION'
    );
    assert.ok(invalidErr.message);

    // Valid allowlisted emoji broadcasts to entire room (both guest & host)
    guest.ws.send(JSON.stringify({ type: 'reaction', emoji: '🔥' }));
    const hostReaction = await host.nextMessage((m) => m.type === 'reaction' && m.emoji === '🔥');
    const guestReaction = await guest.nextMessage((m) => m.type === 'reaction' && m.emoji === '🔥');
    assert.equal(hostReaction.clientId, guestState.selfClientId);
    assert.equal(hostReaction.displayName, 'GuestB');
    assert.equal(typeof hostReaction.serverTimeMs, 'number');
    assert.equal(guestReaction.emoji, '🔥');

    // Immediate second reaction within 400ms is rate-limited
    guest.ws.send(JSON.stringify({ type: 'reaction', emoji: '😂' }));
    const rateErr = await guest.nextMessage(
      (m) => m.type === 'error' && m.code === 'REACTION_RATE_LIMITED'
    );
    assert.ok(rateErr.message);
    assert.equal(
      host.messages.some((m) => m.type === 'reaction' && m.emoji === '😂'),
      false
    );

    // After 430ms cooldown, next reaction succeeds
    await waitMs(430);
    guest.ws.send(JSON.stringify({ type: 'reaction', emoji: '⚡' }));
    const secondReaction = await host.nextMessage((m) => m.type === 'reaction' && m.emoji === '⚡');
    assert.equal(secondReaction.clientId, guestState.selfClientId);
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
    const hostState = await host.nextMessage((m) => m.type === 'room_state');
    const guest1State = await guest1.nextMessage((m) => m.type === 'room_state');
    const guest2State = await guest2.nextMessage((m) => m.type === 'room_state');

    // Non-host cannot kick or transfer host
    guest1.ws.send(
      JSON.stringify({ type: 'kick_participant', targetClientId: guest2State.selfClientId })
    );
    const kickDenied = await guest1.nextMessage(
      (m) => m.type === 'error' && m.code === 'HOST_ONLY'
    );
    assert.ok(kickDenied.message);

    // Host cannot kick themselves
    host.ws.send(
      JSON.stringify({ type: 'kick_participant', targetClientId: hostState.selfClientId })
    );
    const selfKickErr = await host.nextMessage(
      (m) => m.type === 'error' && m.code === 'CANNOT_KICK_HOST'
    );
    assert.ok(selfKickErr.message);

    // Host kicks guest1 -> receives kicked event + close code 4003, room gets participants_update
    host.ws.send(
      JSON.stringify({ type: 'kick_participant', targetClientId: guest1State.selfClientId })
    );
    const kickedMsg = await guest1.nextMessage((m) => m.type === 'kicked');
    assert.equal(kickedMsg.reason, 'Chủ phòng đã mời bạn khỏi phòng xem chung.');
    const closeInfo = await guest1.closePromise;
    assert.equal(closeInfo.code, 4003);

    const afterKickUpdate = await guest2.nextMessage(
      (m) =>
        m.type === 'participants_update' &&
        m.participantCount === 2 &&
        !m.participants.some((p) => p.clientId === guest1State.selfClientId)
    );
    assert.equal(afterKickUpdate.participants.length, 2);

    // Host transfers host role to guest2 -> fresh hostToken issued, old hostToken invalidated
    const oldToken = created.hostToken;
    host.ws.send(
      JSON.stringify({ type: 'transfer_host', targetClientId: guest2State.selfClientId })
    );

    const promoted = await guest2.nextMessage((m) => m.type === 'host_promoted');
    assert.equal(promoted.isHost, true);
    assert.ok(typeof promoted.hostToken === 'string' && promoted.hostToken.length >= 20);
    assert.notEqual(promoted.hostToken, oldToken);

    const roomObj = getInternalWatchPartyRoom(created.code);
    assert.equal(verifyWatchPartyHostToken(roomObj, oldToken), false);
    assert.equal(verifyWatchPartyHostToken(roomObj, promoted.hostToken), true);

    const hostChanged = await host.nextMessage((m) => m.type === 'host_changed');
    assert.equal(hostChanged.newHostClientId, guest2State.selfClientId);
    assert.equal(hostChanged.newHostName, 'Chi');

    const afterTransferRoster = await host.nextMessage(
      (m) =>
        m.type === 'participants_update' &&
        m.participants.some((p) => p.clientId === guest2State.selfClientId && p.isHost) &&
        m.participants.some((p) => p.clientId === hostState.selfClientId && !p.isHost)
    );
    assert.equal(afterTransferRoster.participants.length, 2);

    // Demoted old host can no longer sync playback; promoted new host can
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

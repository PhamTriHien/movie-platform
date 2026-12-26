const MAX_CONNECTIONS_PER_USER = 5;
const KEEPALIVE_INTERVAL_MS = 25_000;

const streamsByUser = new Map();

function sanitizeEventType(eventType) {
  const clean = String(eventType || 'message').replace(/[\r\n]+/g, ' ').trim();
  return clean || 'message';
}

function formatSseFrame(eventType, payload) {
  const safeType = sanitizeEventType(eventType);
  const serialized = JSON.stringify(payload ?? {});
  return `event: ${safeType}\ndata: ${serialized}\n\n`;
}

function writeFrameSafe(record, frame) {
  const { res } = record;
  if (!res || res.writableEnded || res.destroyed) {
    record.unsubscribe();
    return false;
  }
  try {
    res.write(frame);
    return true;
  } catch {
    record.unsubscribe();
    return false;
  }
}

export function subscribeUserEvents(userId, res) {
  const cleanUserId = typeof userId === 'string' ? userId.trim() : String(userId || '').trim();
  if (!cleanUserId) {
    throw new Error('userId is required to subscribe to SSE events');
  }

  let userStreams = streamsByUser.get(cleanUserId);
  if (!userStreams) {
    userStreams = new Set();
    streamsByUser.set(cleanUserId, userStreams);
  }

  while (userStreams.size >= MAX_CONNECTIONS_PER_USER) {
    const oldest = userStreams.values().next().value;
    if (!oldest) break;
    oldest.unsubscribe();
    if (!oldest.res.writableEnded && !oldest.res.destroyed) {
      try {
        oldest.res.end();
      } catch {
        // Ignore stream close errors during oldest-connection eviction
      }
    }
  }

  if (!res.headersSent) {
    res.setHeader('Content-Type', 'text/event-stream; charset=utf-8');
    res.setHeader('Cache-Control', 'no-cache, no-transform');
    res.setHeader('Connection', 'keep-alive');
    res.setHeader('X-Accel-Buffering', 'no');
    res.flushHeaders?.();
  }

  let closed = false;
  let keepaliveTimer = null;

  const record = {
    userId: cleanUserId,
    res,
    unsubscribe: () => {},
  };

  const unsubscribe = () => {
    if (closed) {
      return;
    }
    closed = true;
    if (keepaliveTimer) {
      clearInterval(keepaliveTimer);
      keepaliveTimer = null;
    }
    res.off?.('close', unsubscribe);
    res.off?.('error', unsubscribe);
    const activeSet = streamsByUser.get(cleanUserId);
    if (activeSet) {
      activeSet.delete(record);
      if (activeSet.size === 0) {
        streamsByUser.delete(cleanUserId);
      }
    }
  };

  record.unsubscribe = unsubscribe;
  userStreams.add(record);

  res.on?.('close', unsubscribe);
  res.on?.('error', unsubscribe);

  keepaliveTimer = setInterval(() => {
    writeFrameSafe(record, ': ping\n\n');
  }, KEEPALIVE_INTERVAL_MS);
  keepaliveTimer.unref?.();

  writeFrameSafe(record, 'event: connected\ndata: {"ok":true}\n\n');

  return unsubscribe;
}

export function publishUserEvent(userId, eventType, payload) {
  const cleanUserId = typeof userId === 'string' ? userId.trim() : String(userId || '').trim();
  if (!cleanUserId) {
    return 0;
  }
  const userStreams = streamsByUser.get(cleanUserId);
  if (!userStreams || userStreams.size === 0) {
    return 0;
  }

  const frame = formatSseFrame(eventType, payload);
  let delivered = 0;
  for (const record of Array.from(userStreams)) {
    if (writeFrameSafe(record, frame)) {
      delivered += 1;
    }
  }
  return delivered;
}

export function broadcastSystemEvent(eventType, payload) {
  if (streamsByUser.size === 0) {
    return 0;
  }

  const frame = formatSseFrame(eventType, payload);
  let delivered = 0;
  for (const userStreams of Array.from(streamsByUser.values())) {
    for (const record of Array.from(userStreams)) {
      if (writeFrameSafe(record, frame)) {
        delivered += 1;
      }
    }
  }
  return delivered;
}

export function getActiveSseStats() {
  let activeConnections = 0;
  for (const userStreams of streamsByUser.values()) {
    activeConnections += userStreams.size;
  }
  return {
    activeUsers: streamsByUser.size,
    activeConnections,
  };
}

export function closeAllSseConnections() {
  const allRecords = [];
  for (const userStreams of streamsByUser.values()) {
    for (const record of userStreams) {
      allRecords.push(record);
    }
  }
  for (const record of allRecords) {
    record.unsubscribe();
    if (record.res && !record.res.writableEnded && !record.res.destroyed) {
      try {
        record.res.end();
      } catch {
        // Ignore already-closed socket errors during shutdown
      }
    }
  }
  streamsByUser.clear();
}

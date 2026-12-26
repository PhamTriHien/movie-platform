import assert from 'node:assert/strict';
import dns from 'node:dns/promises';
import { EventEmitter } from 'node:events';
import fs from 'node:fs/promises';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { exportJWK, generateKeyPair, SignJWT } from 'jose';
import { createApp } from '../../app.js';
import { closeAllSseConnections, subscribeUserEvents } from '../../common/events.bus.js';
import { resetRateLimitersForTests } from '../../common/security.middleware.js';
import { clearSsrfDnsCache } from '../../common/ssrf.js';
import { env } from '../../config/env.js';
import {
  clearAggregatorCache,
  flushEpisodeSlugIndex,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import { clearPhimApiCache } from '../../integrations/video-provider/phimapi.live.js';
import { invalidateUserProfileCache } from '../auth/supabase-auth.middleware.js';
import {
  clearReminderTitleCacheForTests,
  createNotification,
  deletePushSubscription,
  getPushDeliveryStatus,
  listNotifications,
  listTitleReminders,
  listUserPushSubscriptions,
  syncTitleReminderAlerts,
  upsertPushSubscription,
  upsertTitleReminder,
} from './notifications.service.js';

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  });
}

function createMockSseResponse() {
  const emitter = new EventEmitter();
  const chunks = [];
  return {
    headers: {},
    headersSent: false,
    writableEnded: false,
    destroyed: false,
    chunks,
    setHeader(name, value) {
      this.headers[name.toLowerCase()] = value;
    },
    flushHeaders() {
      this.headersSent = true;
    },
    write(chunk) {
      chunks.push(String(chunk));
      return true;
    },
    end() {
      this.writableEnded = true;
      emitter.emit('close');
    },
    on(event, listener) {
      emitter.on(event, listener);
    },
    off(event, listener) {
      emitter.off(event, listener);
    },
  };
}

function makePhimApiDetail({ slug, name, type = 'series', status = 'ongoing', episodeCurrent, episodeCount }) {
  const episodes = Array.from({ length: episodeCount }, (_, idx) => ({
    name: `Tập ${idx + 1}`,
    slug: `tap-${idx + 1}`,
    link_m3u8: `https://cdn.example.com/${slug}/ep-${idx + 1}.m3u8`,
  }));
  return {
    status: true,
    movie: {
      _id: `id-${slug}`,
      slug,
      name,
      origin_name: name,
      type,
      status,
      episode_current: episodeCurrent,
      episode_total: type === 'series' ? '14 Tập' : '1 Tập',
      year: 2026,
      category: [{ slug: 'hoat-hinh', name: 'Hoạt Hình' }],
      country: [{ slug: 'nhat-ban', name: 'Nhật Bản' }],
    },
    episodes: [
      {
        server_name: 'Vietsub #1',
        server_data: episodes,
      },
    ],
  };
}

test('syncTitleReminderAlerts repeatedly fires episode_update alerts for ongoing series until completed and stops after single movie premiere', async () => {
  const original = {
    dataDir: env.dataDir,
    hasDatabaseUrl: env.hasDatabaseUrl,
    supabaseRestEnabled: env.supabaseRestEnabled,
    phimApiBaseUrl: env.phimApiBaseUrl,
    nguoncBaseUrl: env.nguoncBaseUrl,
    vsmovBaseUrl: env.vsmovBaseUrl,
    archiveBaseUrl: env.archiveBaseUrl,
    fetch: globalThis.fetch,
    lookup: dns.lookup,
  };

  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'notifications-reminders-test-'));
  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = '';
  env.vsmovBaseUrl = '';
  env.archiveBaseUrl = '';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
  clearPhimApiCache();
  clearAggregatorCache();
  clearReminderTitleCacheForTests();

  const userId = 'user-reminder-series-1';
  let currentSeriesEpisode = 'Tập 12';
  let currentSeriesStatus = 'ongoing';
  let currentSeriesCount = 12;
  let detailFetchCalls = 0;

  globalThis.fetch = async (url) => {
    const pathname = new URL(url).pathname;
    if (pathname === '/phim/phim-bo-dang-chieu') {
      detailFetchCalls += 1;
      return jsonResponse(
        makePhimApiDetail({
          slug: 'phim-bo-dang-chieu',
          name: 'Hành Trình Kỳ Diệu',
          type: 'series',
          status: currentSeriesStatus,
          episodeCurrent: currentSeriesEpisode,
          episodeCount: currentSeriesCount,
        })
      );
    }
    if (pathname === '/phim/phim-le-cong-chieu') {
      detailFetchCalls += 1;
      return jsonResponse(
        makePhimApiDetail({
          slug: 'phim-le-cong-chieu',
          name: 'Chuyến Phiêu Lưu Mùa Hè',
          type: 'single',
          status: 'completed',
          episodeCurrent: 'Full',
          episodeCount: 1,
        })
      );
    }
    return jsonResponse({ status: false }, 404);
  };

  try {
    const savedSeries = await upsertTitleReminder({
      userId,
      titleSlug: 'phim-bo-dang-chieu',
      titleName: 'Hành Trình Kỳ Diệu',
      reminderType: 'new_episode',
      lastKnownEpisode: 'Tập 11',
    });
    assert.equal(savedSeries.lastKnownEpisode, 'Tập 11');
    assert.equal(savedSeries.isCompleted, false);

    await upsertTitleReminder({
      userId,
      titleSlug: 'phim-le-cong-chieu',
      titleName: 'Chuyến Phiêu Lưu Mùa Hè',
      reminderType: 'upcoming_premiere',
    });

    const firstSync = await syncTitleReminderAlerts({ userId });
    assert.equal(firstSync.triggeredCount, 2);
    assert.ok(firstSync.notifications.every((n) => n.category === 'episode_update'));
    assert.ok(firstSync.notifications.some((n) => n.title.includes('Tập 12')));

    const afterFirst = await listTitleReminders({ userId });
    const seriesAfterFirst = afterFirst.items.find((r) => r.titleSlug === 'phim-bo-dang-chieu');
    const movieAfterFirst = afterFirst.items.find((r) => r.titleSlug === 'phim-le-cong-chieu');
    assert.equal(seriesAfterFirst.lastKnownEpisode, 'Tập 12');
    assert.equal(seriesAfterFirst.isCompleted, false);
    assert.ok(seriesAfterFirst.notifiedAt);
    assert.equal(movieAfterFirst.isCompleted, true);

    clearPhimApiCache();
    clearReminderTitleCacheForTests();
    const secondSyncSameEpisode = await syncTitleReminderAlerts({ userId });
    assert.equal(secondSyncSameEpisode.triggeredCount, 0);

    currentSeriesEpisode = 'Tập 13';
    currentSeriesCount = 13;
    clearPhimApiCache();
    clearReminderTitleCacheForTests();
    const thirdSyncNewEpisode = await syncTitleReminderAlerts({ userId });
    assert.equal(thirdSyncNewEpisode.triggeredCount, 1);
    assert.match(thirdSyncNewEpisode.notifications[0].title, /Tập 13/);

    const afterThird = await listTitleReminders({ userId });
    const seriesAfterThird = afterThird.items.find((r) => r.titleSlug === 'phim-bo-dang-chieu');
    assert.equal(seriesAfterThird.lastKnownEpisode, 'Tập 13');
    assert.equal(seriesAfterThird.isCompleted, false);

    currentSeriesEpisode = 'Hoàn tất (14/14)';
    currentSeriesStatus = 'completed';
    currentSeriesCount = 14;
    clearPhimApiCache();
    clearReminderTitleCacheForTests();
    const fourthSyncFinal = await syncTitleReminderAlerts({ userId });
    assert.equal(fourthSyncFinal.triggeredCount, 1);
    assert.match(fourthSyncFinal.notifications[0].title, /14/);

    const afterFourth = await listTitleReminders({ userId });
    const seriesAfterFourth = afterFourth.items.find((r) => r.titleSlug === 'phim-bo-dang-chieu');
    assert.equal(seriesAfterFourth.isCompleted, true);
    assert.equal(seriesAfterFourth.lastKnownEpisode, 'Hoàn tất (14/14)');

    const callsBeforeFifth = detailFetchCalls;
    clearPhimApiCache();
    clearReminderTitleCacheForTests();
    const fifthSyncAfterCompleted = await syncTitleReminderAlerts({ userId });
    assert.equal(fifthSyncAfterCompleted.triggeredCount, 0);
    assert.equal(detailFetchCalls, callsBeforeFifth);
  } finally {
    await flushEpisodeSlugIndex().catch(() => {});
    globalThis.fetch = original.fetch;
    dns.lookup = original.lookup;
    env.dataDir = original.dataDir;
    env.hasDatabaseUrl = original.hasDatabaseUrl;
    env.supabaseRestEnabled = original.supabaseRestEnabled;
    env.phimApiBaseUrl = original.phimApiBaseUrl;
    env.nguoncBaseUrl = original.nguoncBaseUrl;
    env.vsmovBaseUrl = original.vsmovBaseUrl;
    env.archiveBaseUrl = original.archiveBaseUrl;
    clearPhimApiCache();
    clearAggregatorCache();
    await fs.rm(tempDir, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
  }
});

test('createNotification persists comment_reply category and emits realtime SSE notification event to subscribed user', async () => {
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'notifications-sse-test-'));

  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;

  const userId = 'user-sse-notif-1';
  const mockRes = createMockSseResponse();
  const unsubscribe = subscribeUserEvents(userId, mockRes);

  try {
    const created = await createNotification({
      userId,
      type: 'comment_reply',
      title: 'Có phản hồi bình luận mới',
      message: 'Lan đã trả lời bình luận của bạn',
      actionUrl: '/watch/phim-test?episodeId=ep-1',
    });

    assert.equal(created.category, 'comment_reply');
    assert.equal(created.title, 'Có phản hồi bình luận mới');
    assert.equal(created.body, 'Lan đã trả lời bình luận của bạn');
    assert.equal(created.actionUrl, '/watch/phim-test?episodeId=ep-1');

    // Allow microtask dynamic import to deliver SSE frame
    await new Promise((resolve) => setTimeout(resolve, 25));

    const sseOutput = mockRes.chunks.join('');
    assert.match(sseOutput, /event: notification/);
    assert.match(sseOutput, /"category":"comment_reply"/);
    assert.match(sseOutput, /Có phản hồi bình luận mới/);

    const listed = await listNotifications({ userId, limit: 10 });
    assert.equal(listed.unreadCount, 1);
    assert.equal(listed.items[0].id, created.id);
  } finally {
    unsubscribe();
    closeAllSseConnections();
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('syncTitleReminderAlerts bounds title lookup concurrency to 4 and reuses short-TTL lookup cache', async () => {
  const original = {
    dataDir: env.dataDir,
    hasDatabaseUrl: env.hasDatabaseUrl,
    supabaseRestEnabled: env.supabaseRestEnabled,
    phimApiBaseUrl: env.phimApiBaseUrl,
    nguoncBaseUrl: env.nguoncBaseUrl,
    vsmovBaseUrl: env.vsmovBaseUrl,
    archiveBaseUrl: env.archiveBaseUrl,
    fetch: globalThis.fetch,
    lookup: dns.lookup,
  };

  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'notifications-concurrency-test-'));
  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = '';
  env.vsmovBaseUrl = '';
  env.archiveBaseUrl = '';
  dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
  clearPhimApiCache();
  clearAggregatorCache();
  clearReminderTitleCacheForTests();

  let activeRequests = 0;
  let maxObservedConcurrency = 0;
  let totalFetches = 0;

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname !== 'phimapi.test' || !parsed.pathname.startsWith('/phim/')) {
      return jsonResponse({ status: false }, 404);
    }
    const slug = parsed.pathname.replace(/^\/phim\//, '');
    activeRequests += 1;
    totalFetches += 1;
    if (activeRequests > maxObservedConcurrency) {
      maxObservedConcurrency = activeRequests;
    }
    await new Promise((resolve) => setTimeout(resolve, 25));
    activeRequests -= 1;
    return jsonResponse(
      makePhimApiDetail({
        slug,
        name: `Series ${slug}`,
        type: 'series',
        status: 'ongoing',
        episodeCurrent: 'Tập 5',
        episodeCount: 5,
      })
    );
  };

  try {
    const userId = 'user-concurrency-test';
    for (let i = 1; i <= 8; i += 1) {
      await upsertTitleReminder({
        userId,
        titleSlug: `series-conc-${i}`,
        titleName: `Series ${i}`,
        reminderType: 'new_episode',
        lastKnownEpisode: 'Tập 5',
      });
    }

    await syncTitleReminderAlerts({ userId });
    assert.equal(totalFetches, 8);
    assert.ok(maxObservedConcurrency >= 2 && maxObservedConcurrency <= 4);

    clearPhimApiCache();
    await syncTitleReminderAlerts({ userId });
    assert.equal(totalFetches, 8);
  } finally {
    await flushEpisodeSlugIndex().catch(() => {});
    globalThis.fetch = original.fetch;
    dns.lookup = original.lookup;
    env.dataDir = original.dataDir;
    env.hasDatabaseUrl = original.hasDatabaseUrl;
    env.supabaseRestEnabled = original.supabaseRestEnabled;
    env.phimApiBaseUrl = original.phimApiBaseUrl;
    env.nguoncBaseUrl = original.nguoncBaseUrl;
    env.vsmovBaseUrl = original.vsmovBaseUrl;
    env.archiveBaseUrl = original.archiveBaseUrl;
    clearPhimApiCache();
    clearAggregatorCache();
    clearReminderTitleCacheForTests();
    await fs.rm(tempDir, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
  }
});

test('Web Push subscriptions validate endpoints via SSRF guard, persist in push-subscriptions.json, and report honest VAPID delivery status', async () => {
  const original = {
    dataDir: env.dataDir,
    hasDatabaseUrl: env.hasDatabaseUrl,
    supabaseRestEnabled: env.supabaseRestEnabled,
    supabaseUrl: env.supabaseUrl,
    supabaseJwtAud: env.supabaseJwtAud,
    fetch: globalThis.fetch,
    lookup: dns.lookup,
    vapidPublic: process.env.VAPID_PUBLIC_KEY,
    vapidPrivate: process.env.VAPID_PRIVATE_KEY,
    vapidSubject: process.env.VAPID_SUBJECT,
  };

  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'notifications-push-test-'));
  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  delete process.env.VAPID_PUBLIC_KEY;
  delete process.env.VAPID_PRIVATE_KEY;
  delete process.env.VAPID_SUBJECT;
  clearSsrfDnsCache();
  resetRateLimitersForTests();
  invalidateUserProfileCache();

  dns.lookup = async (hostname) => {
    if (hostname === 'fcm.googleapis.com' || hostname === 'push.example.org') {
      return [{ address: '142.250.190.78', family: 4 }];
    }
    return [{ address: '127.0.0.1', family: 4 }];
  };

  const { publicKey, privateKey } = await generateKeyPair('ES256');
  const jwk = await exportJWK(publicKey);
  jwk.kid = 'push-test-key';
  jwk.alg = 'ES256';
  jwk.use = 'sig';

  const testSupabaseUrl = 'https://push-test.supabase.test';
  env.supabaseUrl = testSupabaseUrl;
  env.supabaseJwtAud = 'authenticated';

  const tokenUserA = await new SignJWT({
    email: 'push-a@example.com',
    app_metadata: { role: 'viewer' },
  })
    .setProtectedHeader({ alg: 'ES256', kid: 'push-test-key' })
    .setSubject('push-user-a')
    .setIssuer(`${testSupabaseUrl}/auth/v1`)
    .setAudience('authenticated')
    .setExpirationTime('10m')
    .sign(privateKey);

  globalThis.fetch = async (url, init) => {
    const parsed = new URL(String(url));
    if (parsed.origin === testSupabaseUrl && parsed.pathname === '/auth/v1/.well-known/jwks.json') {
      return jsonResponse({ keys: [jwk] });
    }
    return original.fetch(url, init);
  };

  const app = createApp();
  const server = http.createServer(app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}`;

  try {
    assert.deepEqual(getPushDeliveryStatus(), {
      configured: false,
      provider: 'unconfigured',
      publicKey: null,
      hasPrivateKey: false,
      subject: null,
    });

    const unauthRes = await original.fetch(`${baseUrl}/v1/notifications/push-subscription`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        endpoint: 'https://fcm.googleapis.com/fcm/send/sub-1',
        keys: {
          p256dh: 'BOr7_9p256dhKeyExample1234567890abcdef',
          auth: 'AuthSecretKey123456',
        },
      }),
    });
    assert.equal(unauthRes.status, 401);

    // SSRF guard blocks loopback/private endpoints
    const ssrfRes = await original.fetch(`${baseUrl}/v1/notifications/push-subscription`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${tokenUserA}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        endpoint: 'https://127.0.0.1/fcm/send/private',
        keys: {
          p256dh: 'BOr7_9p256dhKeyExample1234567890abcdef',
          auth: 'AuthSecretKey123456',
        },
      }),
    });
    assert.equal(ssrfRes.status, 403);

    // Invalid keys rejected with 400
    const badKeysRes = await original.fetch(`${baseUrl}/v1/notifications/push-subscription`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${tokenUserA}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        endpoint: 'https://fcm.googleapis.com/fcm/send/sub-1',
        keys: { p256dh: 'short', auth: '' },
      }),
    });
    assert.equal(badKeysRes.status, 400);

    // Valid subscription persists to push-subscriptions.json
    const saveRes = await original.fetch(`${baseUrl}/v1/notifications/push-subscription`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${tokenUserA}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        endpoint: 'https://fcm.googleapis.com/fcm/send/sub-1',
        keys: {
          p256dh: 'BOr7_9p256dhKeyExample1234567890abcdef',
          auth: 'AuthSecretKey123456',
        },
        deviceLabel: 'Chrome on Windows',
      }),
    });
    assert.equal(saveRes.status, 200);
    const savedBody = await saveRes.json();
    assert.equal(savedBody.endpoint, 'https://fcm.googleapis.com/fcm/send/sub-1');
    assert.equal(savedBody.deviceLabel, 'Chrome on Windows');
    assert.equal(savedBody.delivery.configured, false);

    // Verify file on disk and listUserPushSubscriptions
    const rawDisk = await fs.readFile(path.join(tempDir, 'push-subscriptions.json'), 'utf8');
    assert.match(rawDisk, /fcm\.googleapis\.com\/fcm\/send\/sub-1/);

    const subs = await listUserPushSubscriptions('push-user-a');
    assert.equal(subs.length, 1);
    assert.equal(subs[0].keys.p256dh, 'BOr7_9p256dhKeyExample1234567890abcdef');

    // Configured VAPID status reports honestly without leaking private key
    process.env.VAPID_PUBLIC_KEY = 'BPublicVapidKeyExample1234567890';
    process.env.VAPID_PRIVATE_KEY = 'SecretPrivateVapidKeyNeverExposed';
    process.env.VAPID_SUBJECT = 'mailto:ops@example.com';
    const status = getPushDeliveryStatus();
    assert.deepEqual(status, {
      configured: true,
      provider: 'web-push-vapid',
      publicKey: 'BPublicVapidKeyExample1234567890',
      hasPrivateKey: true,
      subject: 'mailto:ops@example.com',
    });

    // Upsert same endpoint updates keys without duplicating
    const updated = await upsertPushSubscription({
      userId: 'push-user-a',
      endpoint: 'https://fcm.googleapis.com/fcm/send/sub-1',
      keys: {
        p256dh: 'BUpdatedP256dhKeyExample1234567890abcd',
        auth: 'UpdatedAuthSecret99',
      },
      deviceLabel: 'Edge Desktop',
    });
    assert.equal(updated.delivery.configured, true);
    const afterUpsert = await listUserPushSubscriptions('push-user-a');
    assert.equal(afterUpsert.length, 1);
    assert.equal(afterUpsert[0].deviceLabel, 'Edge Desktop');
    assert.equal(afterUpsert[0].keys.auth, 'UpdatedAuthSecret99');

    // DELETE removes the subscription
    const delRes = await original.fetch(`${baseUrl}/v1/notifications/push-subscription`, {
      method: 'DELETE',
      headers: {
        Authorization: `Bearer ${tokenUserA}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ endpoint: 'https://fcm.googleapis.com/fcm/send/sub-1' }),
    });
    assert.equal(delRes.status, 200);
    const delBody = await delRes.json();
    assert.deepEqual(delBody, { deleted: true, removedCount: 1 });
    assert.equal((await listUserPushSubscriptions('push-user-a')).length, 0);

    // Direct delete on non-existent endpoint succeeds idempotently with removedCount 0
    const delAgain = await deletePushSubscription({
      userId: 'push-user-a',
      endpoint: 'https://fcm.googleapis.com/fcm/send/sub-1',
    });
    assert.deepEqual(delAgain, { deleted: true, removedCount: 0 });
  } finally {
    await new Promise((resolve) => server.close(resolve));
    globalThis.fetch = original.fetch;
    dns.lookup = original.lookup;
    env.dataDir = original.dataDir;
    env.hasDatabaseUrl = original.hasDatabaseUrl;
    env.supabaseRestEnabled = original.supabaseRestEnabled;
    env.supabaseUrl = original.supabaseUrl;
    env.supabaseJwtAud = original.supabaseJwtAud;
    if (original.vapidPublic === undefined) delete process.env.VAPID_PUBLIC_KEY;
    else process.env.VAPID_PUBLIC_KEY = original.vapidPublic;
    if (original.vapidPrivate === undefined) delete process.env.VAPID_PRIVATE_KEY;
    else process.env.VAPID_PRIVATE_KEY = original.vapidPrivate;
    if (original.vapidSubject === undefined) delete process.env.VAPID_SUBJECT;
    else process.env.VAPID_SUBJECT = original.vapidSubject;
    clearSsrfDnsCache();
    invalidateUserProfileCache();
    await fs.rm(tempDir, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
  }
});

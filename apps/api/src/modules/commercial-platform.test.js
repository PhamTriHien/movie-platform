import assert from 'node:assert/strict';
import http from 'node:http';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { WebSocket } from 'ws';
import { validateAndSanitizeUserText } from '../common/content-moderation.js';
import { HttpError } from '../common/errors.js';
import {
  createRateLimiter,
  resetRateLimitersForTests,
  securityHeadersMiddleware,
} from '../common/security.middleware.js';
import { env } from '../config/env.js';
import {
  createAdminAdCampaign,
  getAdSchedule,
  recordAdImpression,
} from './ads/ads.service.js';
import {
  clearBillingPlansCacheForTests,
  createAdminVoucher,
  getOrCreateReferralSummary,
  listAdminVouchers,
  redeemReferralCode,
  toggleAdminVoucher,
  validateVoucher,
} from './billing/billing.service.js';
import {
  deleteTitleReminder,
  listNotifications,
  listTitleReminders,
  markAllNotificationsRead,
  markNotificationRead,
  syncTitleReminderAlerts,
  upsertTitleReminder,
} from './notifications/notifications.service.js';
import {
  createContentReport,
  listAdminAuditLogs,
  listAdminReports,
  resolveAdminReport,
} from './reports/reports.service.js';
import {
  createEpisodeComment,
  getEpisodeComments,
  toggleEpisodeCommentLike,
} from './reviews/reviews.service.js';
import { getTelemetryAdminSummary, recordTelemetryEvent } from './telemetry/telemetry.service.js';
import {
  clearWatchPartyRoomsForTests,
  createWatchPartyRoom,
  getWatchPartyRoom,
  getWatchPartyStats,
} from './watch-party/watch-party.service.js';
import { attachWatchPartyWebSocketServer } from './watch-party/watch-party.ws.js';

test('security middleware adds headers and rate limiter enforces 429', () => {
  resetRateLimitersForTests();
  const headers = {};
  let nextCalled = false;
  securityHeadersMiddleware(
    { path: '/v1/catalog/home', secure: false, get: () => '' },
    { setHeader: (k, v) => { headers[k] = v; } },
    () => { nextCalled = true; }
  );
  assert.equal(nextCalled, true);
  assert.equal(headers['X-Content-Type-Options'], 'nosniff');
  assert.equal(headers['X-Frame-Options'], 'SAMEORIGIN');

  const limiter = createRateLimiter({ windowMs: 60_000, max: 2, keyPrefix: 'test-limit' });
  const req = { ip: '127.0.0.1', get: () => '' };
  const makeRes = () => ({
    code: 200,
    headers: {},
    setHeader(k, v) { this.headers[k] = v; },
    status(c) { this.code = c; return this; },
    json(b) { this.body = b; return this; },
  });

  let passes = 0;
  limiter(req, makeRes(), () => { passes += 1; });
  limiter(req, makeRes(), () => { passes += 1; });
  const blockedRes = makeRes();
  limiter(req, blockedRes, () => { passes += 1; });

  assert.equal(passes, 2);
  assert.equal(blockedRes.code, 429);

  const untrustedLimiter = createRateLimiter({ windowMs: 60_000, max: 1, keyPrefix: 'untrusted-xff' });
  const untrustedPasses = [];
  untrustedLimiter(
    { ip: '10.0.0.1', get: (h) => (h === 'x-forwarded-for' ? '1.1.1.1' : '') },
    makeRes(),
    () => untrustedPasses.push(1)
  );
  const blockedSpoof = makeRes();
  untrustedLimiter(
    { ip: '10.0.0.1', get: (h) => (h === 'x-forwarded-for' ? '2.2.2.2' : '') },
    blockedSpoof,
    () => untrustedPasses.push(2)
  );
  assert.equal(untrustedPasses.length, 1);
  assert.equal(blockedSpoof.code, 429);

  const trustedLimiter = createRateLimiter({ windowMs: 60_000, max: 1, keyPrefix: 'trusted-xff' });
  const trustedPasses = [];
  const trustedApp = { get: (k) => k === 'trust proxy' };
  trustedLimiter(
    { ip: '10.0.0.1', app: trustedApp, get: (h) => (h === 'x-forwarded-for' ? '1.1.1.1' : '') },
    makeRes(),
    () => trustedPasses.push(1)
  );
  const trustedSpoofBlocked = makeRes();
  trustedLimiter(
    { ip: '10.0.0.1', app: trustedApp, get: (h) => (h === 'x-forwarded-for' ? '2.2.2.2' : '') },
    trustedSpoofBlocked,
    () => trustedPasses.push(2)
  );
  assert.equal(trustedPasses.length, 1);
  assert.equal(trustedSpoofBlocked.code, 429);
  trustedLimiter(
    { ip: '10.0.0.2', app: trustedApp, get: () => '' },
    makeRes(),
    () => trustedPasses.push(3)
  );
  assert.equal(trustedPasses.length, 2);
});

test('content moderation rejects spam links and masks blocked terms', () => {
  assert.throws(
    () => validateAndSanitizeUserText('https://a.com https://b.com https://c.com', { fieldName: 'comment' }),
    (err) => err instanceof HttpError && err.statusCode === 400
  );
  const clean = validateAndSanitizeUserText('Phim hay nhung dung spam bet88 nhe', {
    fieldName: 'comment',
  });
  assert.equal(clean.includes('bet88'), false);
  assert.equal(clean.includes('*'), true);
});

test('commercial backend suite: vouchers, referrals, rich comments, reports, notifications, telemetry, ads', async () => {
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalSupabaseUrl = env.supabaseUrl;
  const originalSupabaseKey = env.supabasePublishableKey;
  const originalFetch = globalThis.fetch;

  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'commercial-suite-'));
  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.supabaseUrl = 'https://supabase.test';
  env.supabasePublishableKey = 'anon-key';
  clearBillingPlansCacheForTests();

  globalThis.fetch = async (url) => {
    if (String(url).includes('/rest/v1/plans')) {
      return new Response(
        JSON.stringify([
          {
            id: 'p-free',
            code: 'free',
            name: 'Miễn phí',
            price_vnd: 0,
            billing_cycle_days: 0,
            max_concurrent_streams: 1,
            max_resolution: '720p',
            allow_offline_download: false,
            max_offline_downloads: 0,
          },
          {
            id: 'p-std',
            code: 'standard_monthly',
            name: 'Tiêu chuẩn',
            price_vnd: 49000,
            billing_cycle_days: 30,
            max_concurrent_streams: 2,
            max_resolution: '1080p',
            allow_offline_download: true,
            max_offline_downloads: 5,
          },
        ]),
        { status: 200, headers: { 'content-type': 'application/json' } }
      );
    }
    return new Response('{}', { status: 404 });
  };

  try {
    // 1. Vouchers
    const voucher = await createAdminVoucher({
      adminUserId: 'admin-1',
      code: 'VIP50',
      discountType: 'percent',
      discountValue: 50,
      maxDiscountVnd: 20000,
      applicablePlanCodes: ['standard_monthly'],
    });
    assert.equal(voucher.code, 'VIP50');

    const preview = await validateVoucher({ planCode: 'standard_monthly', voucherCode: 'vip50' });
    assert.equal(preview.discountVnd, 20000);
    assert.equal(preview.finalAmountVnd, 29000);

    const toggled = await toggleAdminVoucher({
      adminUserId: 'admin-1',
      voucherId: voucher.id,
      isActive: false,
    });
    assert.equal(toggled.isActive, false);
    assert.equal((await listAdminVouchers()).length, 1);

    // 2. Referrals & Notifications
    const refSummary = await getOrCreateReferralSummary('user-host');
    assert.ok(refSummary.code.startsWith('CINE'));
    const redeemRes = await redeemReferralCode({ userId: 'user-guest', code: refSummary.code });
    assert.equal(redeemRes.redeemed, true);
    assert.equal(redeemRes.rewardDays, 7);

    const guestNotifs = await listNotifications({ userId: 'user-guest' });
    assert.ok(guestNotifs.unreadCount >= 1);
    await markNotificationRead({ notificationId: guestNotifs.items[0].id, userId: 'user-guest' });
    await markAllNotificationsRead({ userId: 'user-guest' });

    // 3. Rich comments (spoiler + reply + like)
    const parent = await createEpisodeComment({
      slug: 'phim-a',
      episodeId: 'ep-1',
      episodeNumber: 1,
      deviceFingerprint: 'fp-1',
      authorName: 'An',
      rating: 5,
      isSpoiler: true,
      comment: 'Nhân vật chính quay lại ở phút cuối!',
    });
    assert.equal(parent.comment.isSpoiler, true);

    const liked = await toggleEpisodeCommentLike({
      slug: 'phim-a',
      commentId: parent.comment.id,
      deviceFingerprint: 'fp-2',
    });
    assert.equal(liked.liked, true);
    assert.equal(liked.likeCount, 1);

    await createEpisodeComment({
      slug: 'phim-a',
      episodeId: 'ep-1',
      episodeNumber: 1,
      parentId: parent.comment.id,
      deviceFingerprint: 'fp-2',
      authorName: 'Bình',
      comment: 'Đoạn đó đỉnh thật!',
    });

    const commentsPayload = await getEpisodeComments({
      slug: 'phim-a',
      episodeId: 'ep-1',
      deviceFingerprint: 'fp-2',
    });
    assert.equal(commentsPayload.comments.length, 1);
    assert.equal(commentsPayload.comments[0].isLikedByMe, true);
    assert.equal(commentsPayload.comments[0].replyCount, 1);
    assert.equal(commentsPayload.comments[0].replies[0].authorName, 'Bình');

    // 4. Reports + Moderation + Audit Log
    const report = await createContentReport({
      reportType: 'comment_abuse',
      titleSlug: 'phim-a',
      targetId: parent.comment.id,
      deviceFingerprint: 'fp-2',
      reason: 'Tiết lộ nội dung',
      details: 'Chưa bật che spoiler.',
    });
    const queue = await listAdminReports({ status: 'open' });
    assert.equal(queue.total, 1);

    const resolved = await resolveAdminReport({
      reportId: report.id,
      adminUserId: 'admin-1',
      status: 'resolved',
      resolutionNote: 'Đã gỡ bình luận vi phạm',
      deleteTarget: true,
    });
    assert.equal(resolved.deletedTarget, true);
    const logs = await listAdminAuditLogs();
    assert.ok(logs.some((l) => l.action === 'report_resolved'));

    // 5. Telemetry & AVOD Ads
    await recordTelemetryEvent({
      eventType: 'startup',
      titleSlug: 'phim-a',
      sourceId: 'srv-1',
      durationMs: 420,
    });
    const adCamp = await createAdminAdCampaign({
      adminUserId: 'admin-1',
      name: 'Pre-roll 1',
      mediaUrl: 'https://cdn.example.com/ad.mp4',
      durationSeconds: 15,
      skipAfterSeconds: 5,
    });
    const freeSchedule = await getAdSchedule({ user: null, titleSlug: 'phim-a' });
    assert.equal(freeSchedule.adFree, false);
    assert.equal(freeSchedule.slots.length, 1);
    const vipSchedule = await getAdSchedule({ user: { id: 'user-guest' }, titleSlug: 'phim-a' });
    assert.equal(vipSchedule.adFree, true);
    await recordAdImpression({ campaignId: adCamp.id, eventType: 'impression' });

    const summary = await getTelemetryAdminSummary({ days: 7 });
    assert.equal(summary.avgStartupMs, 420);
    assert.equal(summary.bySource[0].source, 'srv-1');
  } finally {
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.supabaseUrl = originalSupabaseUrl;
    env.supabasePublishableKey = originalSupabaseKey;
    clearBillingPlansCacheForTests();
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('watch-party REST and WebSocket server sync state and chat cleanly', async () => {
  clearWatchPartyRoomsForTests();
  const room = createWatchPartyRoom({
    titleSlug: 'phim-a',
    titleName: 'Phim A',
    episodeId: 'ep-1',
    episodeNumber: 1,
    hostName: 'Host',
  });
  assert.equal(room.code.length, 6);

  const server = http.createServer();
  const wsBridge = attachWatchPartyWebSocketServer(server);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();

  const hostWs = new WebSocket(
    `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${room.code}&name=Host&role=host&hostToken=${encodeURIComponent(room.hostToken)}`
  );
  const guestWs = new WebSocket(`ws://127.0.0.1:${port}/v1/watch-party/ws?code=${room.code}&name=Guest`);

  const guestMessages = [];
  try {
    await new Promise((resolve) => {
      let openCount = 0;
      const onOpen = () => {
        openCount += 1;
        if (openCount === 2) resolve();
      };
      hostWs.on('open', onOpen);
      guestWs.on('open', onOpen);
      guestWs.on('message', (data) => {
        guestMessages.push(JSON.parse(data.toString()));
      });
    });

    hostWs.send(
      JSON.stringify({
        type: 'state_sync',
        playing: true,
        positionSeconds: 42.5,
        playbackRate: 1.25,
        episodeId: 'ep-1',
      })
    );
    hostWs.send(JSON.stringify({ type: 'chat_message', text: 'Chào cả nhà!' }));

    await new Promise((resolve) => setTimeout(resolve, 120));
    assert.ok(guestMessages.some((m) => m.type === 'state_sync' && m.state.positionSeconds === 42.5));
    assert.ok(guestMessages.some((m) => m.type === 'chat_message' && m.message.text === 'Chào cả nhà!'));
    assert.equal(getWatchPartyStats().activeRooms, 1);
  } finally {
    hostWs.close();
    guestWs.close();
    wsBridge.close();
    await new Promise((resolve) => server.close(resolve));
  }
});

test('watch-party blocks ?role=host hijack without hostToken, allows valid hostToken, and enforces 50-client limit', async () => {
  clearWatchPartyRoomsForTests();
  const created = createWatchPartyRoom({
    titleSlug: 'phim-b',
    titleName: 'Phim B',
    episodeId: 'ep-2',
    hostName: 'Creator',
  });
  assert.ok(typeof created.hostToken === 'string' && created.hostToken.length >= 20);
  const publicSnapshot = getWatchPartyRoom(created.code);
  assert.equal('hostToken' in publicSnapshot, false);

  const server = http.createServer();
  const wsBridge = attachWatchPartyWebSocketServer(server);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();

  const hijackAttemptMessages = [];

  try {
    const earlyGuest = new WebSocket(`ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=EarlyGuest`);
    const earlySnap = await new Promise((resolve) => {
      earlyGuest.on('message', (raw) => resolve(JSON.parse(raw.toString())));
    });
    assert.equal(earlySnap.selfIsHost, false);

    const attackerWs = new WebSocket(`ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=Attacker&role=host`);
    const attackerSnap = await new Promise((resolve) => {
      attackerWs.on('message', (raw) => resolve(JSON.parse(raw.toString())));
    });
    assert.equal(attackerSnap.selfIsHost, false);

    const badTokenWs = new WebSocket(`ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=BadTok&hostToken=wrong-token`);
    const badSnap = await new Promise((resolve) => {
      badTokenWs.on('message', (raw) => resolve(JSON.parse(raw.toString())));
    });
    assert.equal(badSnap.selfIsHost, false);

    const creatorWs = new WebSocket(
      `ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=Creator&hostToken=${encodeURIComponent(created.hostToken)}`
    );
    const creatorSnap = await new Promise((resolve) => {
      creatorWs.on('message', (raw) => {
        const msg = JSON.parse(raw.toString());
        if (msg.type === 'room_snapshot') resolve(msg);
      });
    });
    assert.equal(creatorSnap.selfIsHost, true);

    earlyGuest.on('message', (raw) => hijackAttemptMessages.push(JSON.parse(raw.toString())));
    attackerWs.send(JSON.stringify({ type: 'state_sync', playing: true, positionSeconds: 999 }));
    creatorWs.send(JSON.stringify({ type: 'chat_message', text: 'Sync barrier' }));
    await new Promise((resolve) => setTimeout(resolve, 80));
    assert.equal(hijackAttemptMessages.some((m) => m.type === 'state_sync'), false);

    const extraSockets = [];
    for (let i = 0; i < 46; i += 1) {
      const sock = new WebSocket(`ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=Peer${i}`);
      await new Promise((resolve) => sock.on('open', resolve));
      extraSockets.push(sock);
    }

    const rejectedStatus = await new Promise((resolve) => {
      const overflowWs = new WebSocket(`ws://127.0.0.1:${port}/v1/watch-party/ws?code=${created.code}&name=Overflow`);
      overflowWs.on('unexpected-response', (_req, res) => resolve(res.statusCode));
      overflowWs.on('error', () => {});
    });
    assert.equal(rejectedStatus, 429);

    earlyGuest.close();
    attackerWs.close();
    badTokenWs.close();
    creatorWs.close();
    for (const sock of extraSockets) {
      sock.close();
    }
  } finally {
    wsBridge.close();
    await new Promise((resolve) => server.close(resolve));
  }
});

test('ads RPC eventType stays q25, VAST SSRF is blocked, and title reminders + broadcast notifications work', async () => {
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'hardening-ads-notifs-'));
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalRest = env.supabaseRestEnabled;
  const originalUrl = env.supabaseUrl;
  const originalKey = env.supabasePublishableKey;
  const originalVast = env.vastTagUrl;
  const originalFetch = globalThis.fetch;

  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = true;
  env.supabaseUrl = 'https://cloud-hardening.supabase.test';
  env.supabasePublishableKey = 'sb_publishable_key';
  env.vastTagUrl = 'http://127.0.0.1:9999/vast.xml';

  try {
    let recordedAdEvent = null;
    let notificationsQuery = null;

    globalThis.fetch = async (url, init) => {
      const parsed = new URL(url);
      if (parsed.hostname === '127.0.0.1') {
        throw new Error('SSRF guard failed to block local VAST URL');
      }
      if (parsed.pathname === '/rest/v1/ad_campaigns') {
        return new Response(JSON.stringify([]), { status: 200, headers: { 'content-type': 'application/json' } });
      }
      if (parsed.pathname === '/rest/v1/rpc/rpc_record_ad_impression') {
        recordedAdEvent = JSON.parse(init.body);
        return new Response(JSON.stringify({ recorded: true }), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        });
      }
      if (parsed.pathname === '/rest/v1/user_notifications') {
        notificationsQuery = parsed.searchParams.get('or');
        return new Response(
          JSON.stringify([
            {
              id: 'n-broadcast',
              user_id: null,
              category: 'system',
              title: 'Thông báo chung',
              body: 'Bảo trì hoàn tất',
              is_read: false,
              created_at: '2026-12-01T00:00:00.000Z',
            },
          ]),
          { status: 200, headers: { 'content-type': 'application/json' } }
        );
      }
      return new Response('[]', { status: 200, headers: { 'content-type': 'application/json' } });
    };

    const adSchedule = await getAdSchedule({ user: null });
    assert.equal(adSchedule.slots.length, 0);

    await recordAdImpression({
      campaignId: '11111111-1111-1111-1111-111111111111',
      eventType: 'q25',
      platform: 'web',
    });
    assert.equal(recordedAdEvent.p_event_type, 'q25');

    const cloudNotifs = await listNotifications({
      userId: 'user-broadcast-1',
      accessToken: 'user-jwt',
    });
    assert.equal(
      notificationsQuery,
      '(user_id.eq.user-broadcast-1,and(user_id.is.null,device_fingerprint.is.null))',
    );
    assert.equal(cloudNotifs.items[0].id, 'n-broadcast');

    env.supabaseRestEnabled = false;
    await upsertTitleReminder({
      deviceFingerprint: 'guest-rem-01',
      titleSlug: 'due-film',
      titleName: 'Phim Đã Chiếu',
      releaseDate: '2025-01-10',
    });
    await upsertTitleReminder({
      deviceFingerprint: 'guest-rem-01',
      titleSlug: 'future-film',
      titleName: 'Phim Tương Lai',
      releaseDate: '2099-12-31',
    });

    const remindersBefore = await listTitleReminders({ deviceFingerprint: 'guest-rem-01' });
    assert.equal(remindersBefore.items.length, 2);

    const sync1 = await syncTitleReminderAlerts({ deviceFingerprint: 'guest-rem-01' });
    assert.equal(sync1.triggeredCount, 1);
    assert.equal(sync1.notifications[0].actionUrl, '/phim/due-film');

    const sync2 = await syncTitleReminderAlerts({ deviceFingerprint: 'guest-rem-01' });
    assert.equal(sync2.triggeredCount, 0);

    const guestNotifs = await listNotifications({ deviceFingerprint: 'guest-rem-01' });
    assert.equal(guestNotifs.items.length, 1);

    await deleteTitleReminder({ deviceFingerprint: 'guest-rem-01', titleSlug: 'future-film' });
    const remindersAfter = await listTitleReminders({ deviceFingerprint: 'guest-rem-01' });
    assert.equal(remindersAfter.items.length, 1);
  } finally {
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalRest;
    env.supabaseUrl = originalUrl;
    env.supabasePublishableKey = originalKey;
    env.vastTagUrl = originalVast;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

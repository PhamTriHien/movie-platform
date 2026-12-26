import assert from 'node:assert/strict';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { env } from '../../config/env.js';
import { closePool } from '../../database/db.js';
import {
  clearAggregatorCache,
  getAggregatedTitleBySlug,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import { clearPhimApiCache, getLiveTitleBySlug } from '../../integrations/video-provider/phimapi.live.js';
import {
  clearBillingPlansCacheForTests,
  getTitleRentalStatus,
  getUserSubscriptionStatus,
  grantSubscriptionDays,
  hasActiveTitleRental,
} from '../billing/billing.service.js';
import { createPlaybackSession } from '../playback/playback.service.js';
import {
  completeAdReward,
  getWalletSummary,
  hasUnlockedEpisode,
  listRewardItems,
  listUnlockedEpisodesForTitle,
  mergeGuestWalletToUser,
  performDailyCheckIn,
  redeemRewardItem,
  startAdReward,
  unlockEpisodeWithCoins,
} from './coins.service.js';

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  });
}

const TEST_PLANS = [
  {
    id: '20000000-0000-0000-0000-000000000001',
    code: 'free',
    name: 'Miễn phí',
    description: 'Xem 3 tập đầu ở độ phân giải tối đa 720p.',
    price_vnd: 0,
    billing_cycle_days: 0,
    max_concurrent_streams: 1,
    max_resolution: '720p',
    allow_offline_download: false,
    max_offline_downloads: 0,
    google_play_product_id: null,
  },
  {
    id: '20000000-0000-0000-0000-000000000002',
    code: 'standard_monthly',
    name: 'Tiêu chuẩn',
    description: 'Full HD 1080p không giới hạn tập.',
    price_vnd: 49000,
    billing_cycle_days: 30,
    max_concurrent_streams: 2,
    max_resolution: '1080p',
    allow_offline_download: true,
    max_offline_downloads: 5,
    google_play_product_id: null,
  },
  {
    id: '20000000-0000-0000-0000-000000000003',
    code: 'premium_monthly',
    name: 'Premium',
    description: '4K Ultra HD không quảng cáo và tải ngoại tuyến.',
    price_vnd: 89000,
    billing_cycle_days: 30,
    max_concurrent_streams: 4,
    max_resolution: '2160p',
    allow_offline_download: true,
    max_offline_downloads: 20,
    google_play_product_id: null,
  },
];

test('Free tier limits: first 3 episodes open at 720p, ep 4+ locked behind 20 coins / ad / Premium', async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'movie-coins-ep-gate-'));
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalSupabaseUrl = env.supabaseUrl;
  const originalSupabaseKey = env.supabasePublishableKey;
  const originalSecret = env.playbackSigningSecret;
  const originalBase = env.phimApiBaseUrl;
  const originalFetch = globalThis.fetch;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.supabaseUrl = 'https://demo-project.supabase.co';
  env.supabasePublishableKey = 'sb_publishable_test_key';
  env.playbackSigningSecret = 'test-playback-signing-secret-32-bytes';
  env.phimApiBaseUrl = 'https://phimapi.test';
  clearBillingPlansCacheForTests();

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'demo-project.supabase.co' && parsed.pathname === '/rest/v1/plans') {
      return jsonResponse(TEST_PLANS);
    }
    if (parsed.pathname === '/phim/series-coin-gate-test') {
      return jsonResponse({
        status: true,
        movie: {
          slug: 'series-coin-gate-test',
          name: 'Series Coin Gate Test',
          type: 'series',
          quality: '4K',
          category: [],
          country: [],
        },
        episodes: [
          {
            server_name: 'Vietsub #1',
            server_data: [1, 2, 3, 4, 5].map((num) => ({
              slug: `tap-${num}`,
              name: `Tập ${num}`,
              link_m3u8: `https://cdn.example.com/series/ep${num}.m3u8`,
            })),
          },
        ],
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const detail = await getLiveTitleBySlug('series-coin-gate-test');
    assert.equal(detail.episodes.length, 5);
    assert.equal(detail.episodes[0].isFreePreview, true);
    assert.equal(detail.episodes[2].isFreePreview, true);
    assert.equal(detail.episodes[3].isFreePreview, false);
    assert.equal(detail.episodes[4].isFreePreview, false);

    const fp = 'device-free-tester-01';

    const ep1Session = await createPlaybackSession({
      user: null,
      episodeId: detail.episodes[0].id,
      deviceFingerprint: fp,
      platform: 'web',
    });
    assert.equal(ep1Session.maxResolution, '720p');
    assert.equal(ep1Session.entitlement.isPremium, false);
    assert.equal(ep1Session.entitlement.planCode, 'free');

    await assert.rejects(
      () =>
        createPlaybackSession({
          user: null,
          episodeId: detail.episodes[3].id,
          deviceFingerprint: fp,
          platform: 'web',
        }),
      (err) => {
        assert.equal(err.statusCode, 402);
        assert.equal(err.details?.code, 'EPISODE_LOCKED');
        assert.equal(err.details?.requiredCoins, 20);
        return true;
      }
    );

    const adSession = await startAdReward({
      deviceFingerprint: fp,
      episodeId: detail.episodes[3].id,
      titleSlug: 'series-coin-gate-test',
      minWatchSecondsOverride: 2,
    });
    await assert.rejects(
      () =>
        completeAdReward({
          deviceFingerprint: fp,
          tokenId: adSession.tokenId,
        }),
      (err) => err.statusCode === 400
    );

    await new Promise((resolve) => setTimeout(resolve, 1150));
    const rewardRes = await completeAdReward({
      deviceFingerprint: fp,
      tokenId: adSession.tokenId,
      autoUnlockEpisodeId: detail.episodes[3].id,
      titleSlug: 'series-coin-gate-test',
      episodeNumber: 4,
    });
    assert.equal(rewardRes.awardedCoins, 20);
    assert.equal(rewardRes.unlockedEpisodeId, detail.episodes[3].id);
    assert.equal(rewardRes.wallet.balance, 0);

    const ep4UnlockedSession = await createPlaybackSession({
      user: null,
      episodeId: detail.episodes[3].id,
      deviceFingerprint: fp,
      platform: 'web',
    });
    assert.equal(ep4UnlockedSession.maxResolution, '720p');
    assert.equal(ep4UnlockedSession.entitlement.unlockedByCoins, true);

    const vipUser = { id: 'vip-user-coin-test' };
    await grantSubscriptionDays({
      userId: vipUser.id,
      planCode: 'premium_monthly',
      days: 7,
      reason: 'test',
    });
    const ep5VipSession = await createPlaybackSession({
      user: vipUser,
      episodeId: detail.episodes[4].id,
      deviceFingerprint: fp,
      platform: 'web',
    });
    assert.equal(ep5VipSession.entitlement.isPremium, true);
    assert.equal(ep5VipSession.maxResolution, '2160p');
  } finally {
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.supabaseUrl = originalSupabaseUrl;
    env.supabasePublishableKey = originalSupabaseKey;
    env.playbackSigningSecret = originalSecret;
    env.phimApiBaseUrl = originalBase;
    clearBillingPlansCacheForTests();
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test('Coin check-in, manual episode unlock, and redeeming VIP days + voucher', async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'movie-coins-redeem-'));
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalSupabaseUrl = env.supabaseUrl;
  const originalSupabaseKey = env.supabasePublishableKey;
  const originalFetch = globalThis.fetch;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.supabaseUrl = 'https://demo-project.supabase.co';
  env.supabasePublishableKey = 'sb_publishable_test_key';
  clearBillingPlansCacheForTests();

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'demo-project.supabase.co' && parsed.pathname === '/rest/v1/plans') {
      return jsonResponse(TEST_PLANS);
    }
    return jsonResponse({}, 404);
  };

  try {
    const userId = 'coin-member-01';

    const checkin1 = await performDailyCheckIn({ userId });
    assert.equal(checkin1.awardedCoins, 10);
    assert.equal(checkin1.streakDays, 1);
    await assert.rejects(
      () => performDailyCheckIn({ userId }),
      (err) => err.statusCode === 409
    );

    for (let i = 0; i < 15; i += 1) {
      const ad = await startAdReward({ userId, minWatchSecondsOverride: 1 });
      await new Promise((resolve) => setTimeout(resolve, 40));
      await completeAdReward({ userId, tokenId: ad.tokenId });
    }

    const beforeRedeem = await getWalletSummary({ userId });
    assert.equal(beforeRedeem.balance, 310);

    const unlockRes = await unlockEpisodeWithCoins({
      userId,
      titleSlug: 'demo-series',
      episodeId: 'ep-0006',
      episodeNumber: 6,
    });
    assert.equal(unlockRes.unlocked, true);
    assert.equal(unlockRes.coinsSpent, 20);
    assert.equal(unlockRes.wallet.balance, 290);

    const rewards = await listRewardItems();
    assert.ok(rewards.some((item) => item.code === 'vip_1_day'));
    assert.ok(rewards.some((item) => item.code === 'voucher_20k'));

    const vipRedeem = await redeemRewardItem({ userId, rewardCode: 'vip_1_day' });
    assert.equal(vipRedeem.redeemed, true);
    assert.equal(vipRedeem.wallet.balance, 190);

    const subStatus = await getUserSubscriptionStatus(userId);
    assert.equal(subStatus.active, true);
    assert.equal(subStatus.plan.code, 'premium_monthly');

    const voucherRedeem = await redeemRewardItem({ userId, rewardCode: 'voucher_20k' });
    assert.equal(voucherRedeem.redeemed, true);
    assert.ok(voucherRedeem.resultCode.startsWith('XU'));
    assert.equal(voucherRedeem.wallet.balance, 10);
  } finally {
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.supabaseUrl = originalSupabaseUrl;
    env.supabasePublishableKey = originalSupabaseKey;
    clearBillingPlansCacheForTests();
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test('mergeGuestWalletToUser allows at most one distinct guest device coin merge per user', async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'movie-coins-merge-limit-'));
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalUrl = env.supabaseUrl;
  const originalKey = env.supabasePublishableKey;
  const originalFetch = globalThis.fetch;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;

  try {
    const userId = 'user-merge-limit-1';
    const fp1 = 'guest-device-alpha';
    const fp2 = 'guest-device-beta';

    await performDailyCheckIn({ deviceFingerprint: fp1 });
    await performDailyCheckIn({ deviceFingerprint: fp2 });
    const ad2 = await startAdReward({ deviceFingerprint: fp2, minWatchSecondsOverride: 1 });
    await new Promise((r) => setTimeout(r, 30));
    await completeAdReward({ deviceFingerprint: fp2, tokenId: ad2.tokenId });

    const firstMerge = await mergeGuestWalletToUser({ userId, deviceFingerprint: fp1 });
    assert.equal(firstMerge.merged, true);
    assert.equal(firstMerge.mergedCoins, 10);
    assert.equal(firstMerge.wallet.balance, 10);

    const secondDeviceMerge = await mergeGuestWalletToUser({ userId, deviceFingerprint: fp2 });
    assert.equal(secondDeviceMerge.merged, false);
    assert.equal(secondDeviceMerge.reason, 'already_merged');
    assert.equal(secondDeviceMerge.mergedCoins, 0);
    assert.equal(secondDeviceMerge.mergedUnlocks, 0);
    assert.equal(secondDeviceMerge.wallet.balance, 10);

    env.supabaseRestEnabled = true;
    env.supabaseUrl = 'https://cloud-coins.supabase.test';
    env.supabasePublishableKey = 'sb_publishable_key';
    globalThis.fetch = async (url) => {
      assert.equal(url, 'https://cloud-coins.supabase.test/rest/v1/rpc/rpc_coin_merge_guest_to_user');
      return jsonResponse({
        merged: false,
        reason: 'already_merged',
        mergedCoins: 0,
        mergedUnlocks: 0,
        wallet: { balance: 10 },
      });
    };

    const restBlocked = await mergeGuestWalletToUser({
      userId,
      deviceFingerprint: fp2,
      accessToken: 'user-jwt',
    });
    assert.equal(restBlocked.merged, false);
    assert.equal(restBlocked.reason, 'already_merged');
    assert.equal(restBlocked.mergedCoins, 0);
  } finally {
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.supabaseUrl = originalUrl;
    env.supabasePublishableKey = originalKey;
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test('canonicalTitleSlug matches coin unlocks and title rentals across nc:/vs: mirrors and resolves missing episodeNumber', async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'movie-coins-canonical-'));
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalPhimApiBase = env.phimApiBaseUrl;
  const originalNguoncBase = env.nguoncBaseUrl;
  const originalVsmovBase = env.vsmovBaseUrl;
  const originalOphimBase = env.ophimBaseUrl;
  const originalFetch = globalThis.fetch;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.phimApiBaseUrl = 'https://phimapi.test';
  env.nguoncBaseUrl = 'https://nguonc.test';
  env.vsmovBaseUrl = 'https://vsmov.test';
  env.ophimBaseUrl = '';
  clearPhimApiCache();
  clearAggregatorCache();

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    if (parsed.hostname === 'phimapi.test' && parsed.pathname === '/phim/kanojo-wa') {
      return jsonResponse({
        status: true,
        movie: {
          slug: 'kanojo-wa',
          name: 'Kanojo Wa',
          type: 'series',
          poster_url: 'https://cdn.example.com/kanojo.jpg',
          category: [],
          country: [],
        },
        episodes: [
          {
            server_name: 'Vietsub #1',
            server_data: [1, 2, 3, 4, 5].map((n) => ({
              slug: `tap-${n}`,
              name: `Tập ${n}`,
              link_m3u8: `https://cdn.example.com/kanojo/${n}.m3u8`,
            })),
          },
        ],
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const detail = await getAggregatedTitleBySlug('kanojo-wa');
    const ep5 = detail.episodes.find((ep) => ep.episodeNumber === 5);
    assert.ok(ep5);

    const fp = 'canon-guest-fp-1';
    await performDailyCheckIn({ deviceFingerprint: fp });
    const ad = await startAdReward({ deviceFingerprint: fp, minWatchSecondsOverride: 1 });
    await new Promise((r) => setTimeout(r, 30));
    await completeAdReward({ deviceFingerprint: fp, tokenId: ad.tokenId });

    const unlockRes = await unlockEpisodeWithCoins({
      deviceFingerprint: fp,
      episodeId: ep5.id,
    });
    assert.equal(unlockRes.unlocked, true);
    assert.equal(unlockRes.alreadyUnlocked, false);
    assert.equal(unlockRes.coinsSpent, 20);
    assert.equal(unlockRes.wallet.balance, 10);

    const mirrorUnlocked = await hasUnlockedEpisode({
      deviceFingerprint: fp,
      episodeId: 'nguonc:different-mirror-id',
      titleSlug: 'nc:kanojo-wa',
      episodeNumber: 5,
    });
    assert.equal(mirrorUnlocked, true);

    const listed = await listUnlockedEpisodesForTitle({
      deviceFingerprint: fp,
      titleSlug: 'vs:kanojo-wa',
    });
    assert.ok(listed.unlockedEpisodeIds.includes(ep5.id));
    assert.deepEqual(listed.unlockedEpisodeNumbers, [5]);

    const secondUnlock = await unlockEpisodeWithCoins({
      deviceFingerprint: fp,
      episodeId: 'nguonc:different-mirror-id',
      titleSlug: 'nc:kanojo-wa',
      episodeNumber: 5,
    });
    assert.equal(secondUnlock.alreadyUnlocked, true);
    assert.equal(secondUnlock.coinsSpent, 0);
    assert.equal(secondUnlock.wallet.balance, 10);

    const rentalUserId = 'rental-user-canon-1';
    fs.writeFileSync(
      path.join(tmpDir, 'billing-local.json'),
      JSON.stringify({
        vouchers: [],
        redemptions: [],
        rentals: [
          {
            id: 'rent-1',
            userId: rentalUserId,
            titleSlug: 'nc:rent-canonical-film',
            status: 'active',
            expiresAt: new Date(Date.now() + 3600_000).toISOString(),
          },
        ],
        referrals: [],
        referralRedemptions: [],
        subscriptions: [],
        transactions: [],
      })
    );

    assert.equal(await hasActiveTitleRental(rentalUserId, 'vs:rent-canonical-film'), true);
    const rentalStatus = await getTitleRentalStatus({
      userId: rentalUserId,
      slug: 'rent-canonical-film',
    });
    assert.equal(rentalStatus.rented, true);
  } finally {
    clearPhimApiCache();
    clearAggregatorCache();
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.phimApiBaseUrl = originalPhimApiBase;
    env.nguoncBaseUrl = originalNguoncBase;
    env.vsmovBaseUrl = originalVsmovBase;
    env.ophimBaseUrl = originalOphimBase;
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

function buildPgMsg(typeChar, payloadBuf) {
  const len = 4 + payloadBuf.length;
  const buf = Buffer.alloc(1 + len);
  buf[0] = typeChar.charCodeAt(0);
  buf.writeInt32BE(len, 1);
  payloadBuf.copy(buf, 5);
  return buf;
}

function buildPgRowDesc(columns) {
  const parts = [Buffer.alloc(2)];
  parts[0].writeInt16BE(columns.length, 0);
  for (const col of columns) {
    const nameBuf = Buffer.from(`${col}\0`, 'utf8');
    const meta = Buffer.alloc(18);
    meta.writeInt32BE(25, 6);
    meta.writeInt16BE(-1, 10);
    meta.writeInt32BE(-1, 12);
    parts.push(nameBuf, meta);
  }
  return buildPgMsg('T', Buffer.concat(parts));
}

function buildPgDataRow(values) {
  const parts = [Buffer.alloc(2)];
  parts[0].writeInt16BE(values.length, 0);
  for (const val of values) {
    if (val === null || val === undefined) {
      const lenBuf = Buffer.alloc(4);
      lenBuf.writeInt32BE(-1, 0);
      parts.push(lenBuf);
    } else {
      const raw = Buffer.from(String(val), 'utf8');
      const lenBuf = Buffer.alloc(4);
      lenBuf.writeInt32BE(raw.length, 0);
      parts.push(lenBuf, raw);
    }
  }
  return buildPgMsg('D', Buffer.concat(parts));
}

function startMockCoinsPgServer(onQuery) {
  const server = net.createServer((socket) => {
    let startupDone = false;
    let buffer = Buffer.alloc(0);
    let pendingSql = '';
    let pendingResult = null;

    socket.on('data', (chunk) => {
      buffer = Buffer.concat([buffer, chunk]);
      while (buffer.length > 0) {
        if (!startupDone) {
          if (buffer.length < 4) return;
          const len = buffer.readInt32BE(0);
          if (buffer.length < len) return;
          const code = len >= 8 ? buffer.readInt32BE(4) : 0;
          buffer = buffer.subarray(len);
          if (code === 80877103) {
            socket.write(Buffer.from('N', 'ascii'));
            continue;
          }
          startupDone = true;
          const authOk = Buffer.alloc(4);
          authOk.writeInt32BE(0, 0);
          socket.write(
            Buffer.concat([buildPgMsg('R', authOk), buildPgMsg('Z', Buffer.from('I', 'ascii'))])
          );
          continue;
        }
        if (buffer.length < 5) return;
        const msgType = String.fromCharCode(buffer[0]);
        const msgLen = buffer.readInt32BE(1);
        if (buffer.length < 1 + msgLen) return;
        const body = buffer.subarray(5, 1 + msgLen);
        buffer = buffer.subarray(1 + msgLen);

        if (msgType === 'Q') {
          const sql = body.toString('utf8').replace(/\0+$/, '');
          const res = onQuery(sql) || { tag: 'OK' };
          socket.write(
            Buffer.concat([
              buildPgMsg('C', Buffer.from(`${res.tag || 'OK'}\0`, 'utf8')),
              buildPgMsg('Z', Buffer.from('I', 'ascii')),
            ])
          );
        } else if (msgType === 'P') {
          const firstNull = body.indexOf(0);
          const secondNull = body.indexOf(0, firstNull + 1);
          pendingSql = body.subarray(firstNull + 1, secondNull).toString('utf8');
          socket.write(buildPgMsg('1', Buffer.alloc(0)));
        } else if (msgType === 'B') {
          socket.write(buildPgMsg('2', Buffer.alloc(0)));
        } else if (msgType === 'D') {
          pendingResult = onQuery(pendingSql) || { tag: 'SELECT 0' };
          if (pendingResult.columns?.length) {
            socket.write(buildPgRowDesc(pendingResult.columns));
          } else {
            socket.write(buildPgMsg('n', Buffer.alloc(0)));
          }
        } else if (msgType === 'E') {
          const res = pendingResult || { tag: 'SELECT 0' };
          const frames = [];
          for (const row of res.rows || []) frames.push(buildPgDataRow(row));
          frames.push(buildPgMsg('C', Buffer.from(`${res.tag || 'SELECT 0'}\0`, 'utf8')));
          socket.write(Buffer.concat(frames));
        } else if (msgType === 'S') {
          pendingResult = null;
          socket.write(buildPgMsg('Z', Buffer.from('I', 'ascii')));
        } else if (msgType === 'X') {
          socket.end();
        }
      }
    });
  });
  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => resolve({ server, port: server.address().port }));
  });
}

test('unlockEpisodeWithCoins locks coin_wallets FOR UPDATE before checking episode_unlocks and stays idempotent under concurrent unlocks', async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'movie-coins-lock-order-'));
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalDbUrl = env.databaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;

  env.dataDir = tmpDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;

  try {
    // 1. Concurrent local unlocks for the same episode charge coins strictly once
    const userId = 'concurrent-unlock-user';
    for (let i = 0; i < 2; i += 1) {
      const ad = await startAdReward({ userId, minWatchSecondsOverride: 1 });
      await new Promise((resolve) => setTimeout(resolve, 35));
      await completeAdReward({ userId, tokenId: ad.tokenId });
    }

    const [first, second] = await Promise.all([
      unlockEpisodeWithCoins({
        userId,
        titleSlug: 'race-series',
        episodeId: 'race-ep-5',
        episodeNumber: 5,
      }),
      unlockEpisodeWithCoins({
        userId,
        titleSlug: 'race-series',
        episodeId: 'race-ep-5',
        episodeNumber: 5,
      }),
    ]);

    assert.equal(first.unlocked, true);
    assert.equal(second.unlocked, true);
    assert.equal(first.coinsSpent + second.coinsSpent, 20);
    assert.deepEqual([first.alreadyUnlocked, second.alreadyUnlocked].sort(), [false, true]);
    const summaryAfter = await getWalletSummary({ userId });
    assert.equal(summaryAfter.balance, 20);

    // 2. Postgres SQL path acquires FOR UPDATE wallet lock strictly BEFORE checking episode_unlocks
    const queryOrder = [];
    let hasUnlockRow = false;
    let walletBalance = 60;
    const { server, port } = await startMockCoinsPgServer((sql) => {
      queryOrder.push(sql);
      if (sql.includes('INSERT INTO movie.coin_wallets')) {
        return { tag: 'INSERT 0 1' };
      }
      if (sql.includes('FROM movie.coin_wallets') && sql.includes('FOR UPDATE')) {
        return {
          columns: ['actor_key', 'balance', 'lifetime_earned', 'lifetime_spent', 'daily_checkin_date', 'streak_days'],
          rows: [['user:pg-lock-user', String(walletBalance), '60', '0', null, '0']],
          tag: 'SELECT 1',
        };
      }
      if (sql.includes('SELECT id FROM movie.episode_unlocks')) {
        return hasUnlockRow
          ? { columns: ['id'], rows: [['unlock-existing-1']], tag: 'SELECT 1' }
          : { columns: ['id'], rows: [], tag: 'SELECT 0' };
      }
      if (sql.includes('UPDATE movie.coin_wallets')) {
        walletBalance -= 20;
        return { tag: 'UPDATE 1' };
      }
      if (sql.includes('INSERT INTO movie.episode_unlocks')) {
        hasUnlockRow = true;
        return { tag: 'INSERT 0 1' };
      }
      if (sql.includes('INSERT INTO movie.coin_transactions')) {
        return { tag: 'INSERT 0 1' };
      }
      if (sql.includes('FROM movie.coin_wallets')) {
        return {
          columns: ['actor_key', 'balance', 'lifetime_earned', 'lifetime_spent', 'daily_checkin_date', 'streak_days'],
          rows: [['user:pg-lock-user', String(walletBalance), '60', String(60 - walletBalance), null, '0']],
          tag: 'SELECT 1',
        };
      }
      if (sql.includes('FROM movie.coin_transactions') || sql.includes('FROM movie.episode_unlocks')) {
        return { columns: ['count'], rows: [['0']], tag: 'SELECT 1' };
      }
      return { tag: 'OK' };
    });

    try {
      await closePool();
      env.databaseUrl = `postgres://test:test@127.0.0.1:${port}/test?sslmode=disable`;
      env.hasDatabaseUrl = true;

      const pgFirst = await unlockEpisodeWithCoins({
        userId: 'pg-lock-user',
        titleSlug: 'lock-order-drama',
        episodeId: 'pg-ep-4',
        episodeNumber: 4,
      });
      assert.equal(pgFirst.unlocked, true);
      assert.equal(pgFirst.alreadyUnlocked, false);
      assert.equal(pgFirst.coinsSpent, 20);

      const lockIdx = queryOrder.findIndex(
        (sql) => sql.includes('FROM movie.coin_wallets') && sql.includes('FOR UPDATE')
      );
      const checkIdx = queryOrder.findIndex((sql) => sql.includes('SELECT id FROM movie.episode_unlocks'));
      assert.ok(lockIdx >= 0, 'Expected SELECT ... FROM movie.coin_wallets ... FOR UPDATE');
      assert.ok(checkIdx >= 0, 'Expected SELECT id FROM movie.episode_unlocks');
      assert.ok(
        lockIdx < checkIdx,
        `Expected wallet FOR UPDATE lock (index ${lockIdx}) before episode_unlocks check (index ${checkIdx})`
      );

      // Second call sees existing unlock under the wallet lock and skips deduction
      const beforeSecondLen = queryOrder.length;
      const pgSecond = await unlockEpisodeWithCoins({
        userId: 'pg-lock-user',
        titleSlug: 'lock-order-drama',
        episodeId: 'pg-ep-4',
        episodeNumber: 4,
      });
      assert.equal(pgSecond.alreadyUnlocked, true);
      assert.equal(pgSecond.coinsSpent, 0);
      assert.equal(walletBalance, 40);
      const secondQueries = queryOrder.slice(beforeSecondLen);
      assert.equal(secondQueries.some((sql) => sql.includes('UPDATE movie.coin_wallets')), false);
    } finally {
      await closePool();
      await new Promise((resolve) => server.close(resolve));
    }
  } finally {
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.databaseUrl = originalDbUrl;
    env.supabaseRestEnabled = originalSupabaseRest;
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

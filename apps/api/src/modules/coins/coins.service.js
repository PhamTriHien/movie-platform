import crypto from 'node:crypto';
import path from 'node:path';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { env } from '../../config/env.js';
import { query, withTransaction } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest, supabaseRpc } from '../../database/supabase-rest.js';
import {
  canonicalTitleSlug,
  resolveAnyLiveEpisodeById,
  resolveAnyLiveEpisodeByIdAsync,
} from '../../integrations/video-provider/multi-source.aggregator.js';
import { getAdSchedule } from '../ads/ads.service.js';
import { createSingleUseRewardVoucher, grantSubscriptionDays } from '../billing/billing.service.js';

export const FREE_EPISODE_LIMIT = 3;
export const FREE_MAX_RESOLUTION = '720p';
export const EPISODE_UNLOCK_COST_COINS = 20;
export const AD_REWARD_COINS = 20;
export const AD_REWARD_MIN_WATCH_SECONDS = 10;
export const DAILY_AD_REWARD_LIMIT = 20;

function parseEpisodeNumber(value) {
  if (value === null || value === undefined || value === '') return null;
  const n = Number(value);
  return Number.isInteger(n) ? n : null;
}

function isActiveUnlockRecord(unlock, nowMs = Date.now()) {
  if (!unlock) return false;
  return !unlock.expiresAt || Date.parse(unlock.expiresAt) > nowMs;
}

function matchesCanonicalUnlock(unlock, episodeId, canonSlug, episodeNumber, nowMs = Date.now()) {
  if (!isActiveUnlockRecord(unlock, nowMs)) return false;
  if (episodeId && unlock.episodeId === episodeId) return true;
  const recordNum = parseEpisodeNumber(unlock.episodeNumber);
  if (canonSlug && episodeNumber !== null && recordNum !== null) {
    return canonicalTitleSlug(unlock.titleSlug) === canonSlug && recordNum === episodeNumber;
  }
  return false;
}

async function resolveUnlockTargetMetadata({
  episodeId,
  titleSlug = null,
  episodeNumber = null,
}) {
  let cleanSlug =
    typeof titleSlug === 'string' && titleSlug.trim() && titleSlug.trim() !== 'unknown'
      ? titleSlug.trim()
      : '';
  let parsedNumber = parseEpisodeNumber(episodeNumber);
  if (parsedNumber === null || !cleanSlug) {
    const liveEp = await resolveAnyLiveEpisodeByIdAsync(episodeId, {
      titleSlug: cleanSlug || null,
    }).catch(() => null);
    if (liveEp) {
      if (parsedNumber === null) {
        parsedNumber = parseEpisodeNumber(liveEp.episodeNumber);
      }
      if (!cleanSlug && typeof liveEp.titleSlug === 'string' && liveEp.titleSlug.trim()) {
        cleanSlug = liveEp.titleSlug.trim();
      }
    }
  }
  return {
    titleSlug: cleanSlug || 'unknown',
    episodeNumber: parsedNumber,
  };
}

const DEFAULT_REWARD_ITEMS = [
  {
    code: 'vip_1_day',
    name: '1 ngày Premium',
    description: 'Mở khóa toàn bộ tập phim, 4K Ultra HD và không quảng cáo trong 24 giờ.',
    rewardType: 'vip_days',
    costCoins: 100,
    rewardValue: 1,
    isActive: true,
    sortOrder: 1,
  },
  {
    code: 'vip_3_days',
    name: '3 ngày Premium',
    description: 'Trải nghiệm gói Premium 4K trong 3 ngày liên tiếp.',
    rewardType: 'vip_days',
    costCoins: 250,
    rewardValue: 3,
    isActive: true,
    sortOrder: 2,
  },
  {
    code: 'vip_7_days',
    name: '7 ngày Premium',
    description: 'Trọn tuần xem phim 4K không giới hạn tập.',
    rewardType: 'vip_days',
    costCoins: 500,
    rewardValue: 7,
    isActive: true,
    sortOrder: 3,
  },
  {
    code: 'voucher_20k',
    name: 'Mã giảm giá 20.000đ',
    description: 'Voucher giảm trực tiếp 20.000đ khi nâng cấp gói hoặc thuê phim lẻ.',
    rewardType: 'voucher_fixed',
    costCoins: 180,
    rewardValue: 20000,
    isActive: true,
    sortOrder: 4,
  },
];

const coinsStore = createJsonStore(
  () => path.join(env.dataDir, 'coins-local.json'),
  () => ({
    wallets: [],
    transactions: [],
    unlocks: [],
    adTokens: [],
    redemptions: [],
  })
);

function todayUtcDateString() {
  return new Date().toISOString().slice(0, 10);
}

function yesterdayUtcDateString() {
  return new Date(Date.now() - 24 * 60 * 60 * 1000).toISOString().slice(0, 10);
}

export function resolveCoinActor({ userId = null, deviceFingerprint = null } = {}) {
  const cleanUser = typeof userId === 'string' && userId.trim() ? userId.trim() : null;
  const cleanFp =
    typeof deviceFingerprint === 'string' && deviceFingerprint.trim().length >= 4
      ? deviceFingerprint.trim()
      : null;
  if (!cleanUser && !cleanFp) {
    throw new HttpError(400, 'Authentication or x-device-fingerprint is required');
  }
  return {
    actorKey: cleanUser ? `u:${cleanUser}` : `fp:${cleanFp}`,
    userId: cleanUser,
    deviceFingerprint: cleanUser ? null : cleanFp,
  };
}

export function getCoinPolicy() {
  return {
    freeEpisodeLimit: FREE_EPISODE_LIMIT,
    freeMaxResolution: FREE_MAX_RESOLUTION,
    episodeUnlockCostCoins: EPISODE_UNLOCK_COST_COINS,
    adRewardCoins: AD_REWARD_COINS,
    adRewardMinWatchSeconds: AD_REWARD_MIN_WATCH_SECONDS,
    dailyAdRewardLimit: DAILY_AD_REWARD_LIMIT,
  };
}

function computeCheckInRewardForStreak(streakDays) {
  return 10 + Math.min(Math.max(0, streakDays - 1), 4) * 5;
}

function mapTransactionRow(row) {
  return {
    id: row.id,
    txType: row.tx_type ?? row.txType,
    amount: Number(row.amount),
    balanceAfter: Number(row.balance_after ?? row.balanceAfter),
    refType: row.ref_type ?? row.refType ?? null,
    refId: row.ref_id ?? row.refId ?? null,
    description: row.description,
    createdAt:
      row.created_at instanceof Date ? row.created_at.toISOString() : row.created_at ?? row.createdAt,
  };
}

function mapRewardRow(row) {
  return {
    code: row.code,
    name: row.name,
    description: row.description,
    rewardType: row.reward_type ?? row.rewardType,
    costCoins: Number(row.cost_coins ?? row.costCoins),
    rewardValue: Number(row.reward_value ?? row.rewardValue),
    isActive: row.is_active !== undefined ? Boolean(row.is_active) : Boolean(row.isActive),
  };
}

function normalizeRpcWallet(raw = {}) {
  const today = todayUtcDateString();
  const txs = Array.isArray(raw?.transactions) ? raw.transactions.map(mapTransactionRow) : [];
  const dailyAdRewardsUsed = txs.filter(
    (t) => t.txType === 'watch_ad_reward' && String(t.createdAt || '').slice(0, 10) === today
  ).length;
  const streakDays = Number(raw?.streakDays ?? 0);
  const canCheckInToday = raw?.canCheckInToday !== undefined ? Boolean(raw.canCheckInToday) : true;
  return {
    balance: Number(raw?.balance ?? 0),
    lifetimeEarned: Number(raw?.lifetimeEarned ?? 0),
    lifetimeSpent: Number(raw?.lifetimeSpent ?? 0),
    streakDays,
    canCheckInToday,
    nextCheckInReward: Number(
      raw?.nextCheckInReward ?? raw?.nextCheckInRewardCoins ?? computeCheckInRewardForStreak(streakDays + 1)
    ),
    dailyAdRewardsUsed: Number(raw?.dailyAdRewardsUsed ?? dailyAdRewardsUsed),
    dailyAdRewardLimit: Number(raw?.dailyAdRewardLimit ?? DAILY_AD_REWARD_LIMIT),
    policy: getCoinPolicy(),
    recentTransactions: txs,
    unlockedEpisodeIds: Array.isArray(raw?.unlockedEpisodeIds) ? raw.unlockedEpisodeIds : [],
    redemptions: Array.isArray(raw?.redemptions) ? raw.redemptions : [],
  };
}

function getOrCreateLocalWallet(state, actor) {
  if (!Array.isArray(state.wallets)) state.wallets = [];
  let wallet = state.wallets.find((w) => w.actorKey === actor.actorKey);
  if (!wallet) {
    wallet = {
      actorKey: actor.actorKey,
      userId: actor.userId,
      deviceFingerprint: actor.deviceFingerprint,
      balance: 0,
      lifetimeEarned: 0,
      lifetimeSpent: 0,
      dailyCheckinDate: null,
      streakDays: 0,
      updatedAt: new Date().toISOString(),
    };
    state.wallets.push(wallet);
  }
  return wallet;
}

export async function getWalletBalance({
  userId = null,
  deviceFingerprint = null,
  accessToken = null,
} = {}) {
  const actor = resolveCoinActor({ userId, deviceFingerprint });
  if (isSupabaseRestEnabled()) {
    const wallet = await supabaseRpc(
      'rpc_coin_get_wallet',
      { p_device_fp: actor.userId ? null : actor.deviceFingerprint },
      { accessToken }
    );
    return Number(wallet?.balance ?? 0);
  }
  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT balance FROM movie.coin_wallets WHERE actor_key = $1 LIMIT 1`,
      [actor.actorKey]
    );
    return Number(res.rows[0]?.balance ?? 0);
  }
  const state = await coinsStore.read();
  const wallet = (Array.isArray(state.wallets) ? state.wallets : []).find(
    (w) => w.actorKey === actor.actorKey
  );
  return Number(wallet?.balance ?? 0);
}

export async function getWalletSummary({
  userId = null,
  deviceFingerprint = null,
  accessToken = null,
} = {}) {
  const actor = resolveCoinActor({ userId, deviceFingerprint });
  const today = todayUtcDateString();
  const yesterday = yesterdayUtcDateString();

  if (isSupabaseRestEnabled()) {
    const wallet = await supabaseRpc(
      'rpc_coin_get_wallet',
      { p_device_fp: actor.userId ? null : actor.deviceFingerprint },
      { accessToken }
    );
    return normalizeRpcWallet(wallet);
  }

  if (env.hasDatabaseUrl) {
    const [walletRes, txRes, adsTodayRes] = await Promise.all([
      query(`SELECT * FROM movie.coin_wallets WHERE actor_key = $1 LIMIT 1`, [actor.actorKey]),
      query(
        `SELECT * FROM movie.coin_transactions
         WHERE actor_key = $1
         ORDER BY created_at DESC
         LIMIT 25`,
        [actor.actorKey]
      ),
      query(
        `SELECT count(*)::int AS total
         FROM movie.coin_transactions
         WHERE actor_key = $1
           AND tx_type = 'watch_ad_reward'
           AND created_at::date = current_date`,
        [actor.actorKey]
      ),
    ]);
    const w = walletRes.rows[0];
    const lastCheckin = w?.daily_checkin_date
      ? String(
          w.daily_checkin_date instanceof Date
            ? w.daily_checkin_date.toISOString()
            : w.daily_checkin_date
        ).slice(0, 10)
      : null;
    const rawStreak = Number(w?.streak_days ?? 0);
    const effectiveStreak = lastCheckin === today || lastCheckin === yesterday ? rawStreak : 0;
    const canCheckInToday = lastCheckin !== today;
    const dailyAdRewardsUsed = Number(adsTodayRes.rows[0]?.total ?? 0);

    return {
      balance: Number(w?.balance ?? 0),
      lifetimeEarned: Number(w?.lifetime_earned ?? 0),
      lifetimeSpent: Number(w?.lifetime_spent ?? 0),
      streakDays: effectiveStreak,
      canCheckInToday,
      nextCheckInReward: computeCheckInRewardForStreak(effectiveStreak + 1),
      dailyAdRewardsUsed,
      dailyAdRewardLimit: DAILY_AD_REWARD_LIMIT,
      policy: getCoinPolicy(),
      recentTransactions: txRes.rows.map(mapTransactionRow),
    };
  }

  const state = await coinsStore.read();
  const wallet = (Array.isArray(state.wallets) ? state.wallets : []).find(
    (w) => w.actorKey === actor.actorKey
  );
  const txs = (Array.isArray(state.transactions) ? state.transactions : []).filter(
    (t) => t.actorKey === actor.actorKey
  );
  const lastCheckin = wallet?.dailyCheckinDate ?? null;
  const rawStreak = Number(wallet?.streakDays ?? 0);
  const effectiveStreak = lastCheckin === today || lastCheckin === yesterday ? rawStreak : 0;
  const canCheckInToday = lastCheckin !== today;
  const dailyAdRewardsUsed = txs.filter(
    (t) => t.txType === 'watch_ad_reward' && String(t.createdAt || '').slice(0, 10) === today
  ).length;

  return {
    balance: Number(wallet?.balance ?? 0),
    lifetimeEarned: Number(wallet?.lifetimeEarned ?? 0),
    lifetimeSpent: Number(wallet?.lifetimeSpent ?? 0),
    streakDays: effectiveStreak,
    canCheckInToday,
    nextCheckInReward: computeCheckInRewardForStreak(effectiveStreak + 1),
    dailyAdRewardsUsed,
    dailyAdRewardLimit: DAILY_AD_REWARD_LIMIT,
    policy: getCoinPolicy(),
    recentTransactions: txs.slice(0, 25).map(mapTransactionRow),
  };
}

export async function performDailyCheckIn({
  userId = null,
  deviceFingerprint = null,
  accessToken = null,
} = {}) {
  const actor = resolveCoinActor({ userId, deviceFingerprint });
  const today = todayUtcDateString();
  const yesterday = yesterdayUtcDateString();

  if (isSupabaseRestEnabled()) {
    const res = await supabaseRpc(
      'rpc_coin_checkin',
      { p_device_fp: actor.userId ? null : actor.deviceFingerprint },
      { accessToken }
    );
    return {
      awardedCoins: Number(res?.awardedCoins ?? 0),
      streakDays: Number(res?.streakDays ?? 1),
      balance: Number(res?.balance ?? 0),
      wallet: normalizeRpcWallet(res?.wallet),
    };
  }

  if (env.hasDatabaseUrl) {
    const result = await withTransaction(async (client) => {
      await client.query(
        `INSERT INTO movie.coin_wallets (actor_key, user_id, device_fingerprint)
         VALUES ($1, $2, $3)
         ON CONFLICT (actor_key) DO NOTHING`,
        [actor.actorKey, actor.userId, actor.deviceFingerprint]
      );
      const wRes = await client.query(
        `SELECT * FROM movie.coin_wallets WHERE actor_key = $1 FOR UPDATE`,
        [actor.actorKey]
      );
      const w = wRes.rows[0];
      const lastDate = w.daily_checkin_date
        ? String(
            w.daily_checkin_date instanceof Date
              ? w.daily_checkin_date.toISOString()
              : w.daily_checkin_date
          ).slice(0, 10)
        : null;
      if (lastDate === today) {
        throw new HttpError(409, 'Hôm nay bạn đã điểm danh nhận xu rồi.', 'Conflict', {
          code: 'ALREADY_CHECKED_IN',
        });
      }
      const nextStreak = lastDate === yesterday ? Number(w.streak_days || 0) + 1 : 1;
      const reward = computeCheckInRewardForStreak(nextStreak);
      const nextBalance = Number(w.balance) + reward;
      await client.query(
        `UPDATE movie.coin_wallets
         SET balance = $2,
             lifetime_earned = lifetime_earned + $3,
             daily_checkin_date = $4,
             streak_days = $5,
             updated_at = now()
         WHERE actor_key = $1`,
        [actor.actorKey, nextBalance, reward, today, nextStreak]
      );
      await client.query(
        `INSERT INTO movie.coin_transactions (
           actor_key, user_id, tx_type, amount, balance_after, ref_type, ref_id, description
         )
         VALUES ($1, $2, 'daily_checkin', $3, $4, 'checkin', $5, $6)`,
        [
          actor.actorKey,
          actor.userId,
          reward,
          nextBalance,
          today,
          `Điểm danh ngày (chuỗi ${nextStreak} ngày)`,
        ]
      );
      return { awardedCoins: reward, streakDays: nextStreak, balance: nextBalance };
    });

    const summary = await getWalletSummary({ userId, deviceFingerprint });
    return { ...result, wallet: summary };
  }

  const outcome = await coinsStore.mutate((state) => {
    const wallet = getOrCreateLocalWallet(state, actor);
    if (wallet.dailyCheckinDate === today) {
      throw new HttpError(409, 'Hôm nay bạn đã điểm danh nhận xu rồi.', 'Conflict', {
        code: 'ALREADY_CHECKED_IN',
      });
    }
    const nextStreak = wallet.dailyCheckinDate === yesterday ? (wallet.streakDays || 0) + 1 : 1;
    const reward = computeCheckInRewardForStreak(nextStreak);
    wallet.balance += reward;
    wallet.lifetimeEarned += reward;
    wallet.dailyCheckinDate = today;
    wallet.streakDays = nextStreak;
    wallet.updatedAt = new Date().toISOString();

    if (!Array.isArray(state.transactions)) state.transactions = [];
    state.transactions.unshift({
      id: crypto.randomUUID(),
      actorKey: actor.actorKey,
      userId: actor.userId,
      txType: 'daily_checkin',
      amount: reward,
      balanceAfter: wallet.balance,
      refType: 'checkin',
      refId: today,
      description: `Điểm danh ngày (chuỗi ${nextStreak} ngày)`,
      createdAt: wallet.updatedAt,
    });
    return { awardedCoins: reward, streakDays: nextStreak, balance: wallet.balance };
  });

  const summary = await getWalletSummary({ userId, deviceFingerprint });
  return { ...outcome, wallet: summary };
}

export async function startAdReward({
  userId = null,
  deviceFingerprint = null,
  episodeId = null,
  titleSlug = null,
  minWatchSecondsOverride = null,
  accessToken = null,
} = {}) {
  const actor = resolveCoinActor({ userId, deviceFingerprint });
  const today = todayUtcDateString();
  const minWatchSeconds =
    Number.isInteger(minWatchSecondsOverride) && minWatchSecondsOverride >= 1
      ? minWatchSecondsOverride
      : AD_REWARD_MIN_WATCH_SECONDS;

  let adSlot = null;
  try {
    const schedule = await getAdSchedule({ user: null, titleSlug, episodeId });
    adSlot = Array.isArray(schedule.slots) && schedule.slots.length > 0 ? schedule.slots[0] : null;
  } catch {
    adSlot = null;
  }

  if (isSupabaseRestEnabled()) {
    const res = await supabaseRpc(
      'rpc_coin_start_ad_reward',
      {
        p_device_fp: actor.userId ? null : actor.deviceFingerprint,
        p_episode_id: episodeId ?? null,
        p_title_slug: titleSlug ?? null,
        p_campaign_id: adSlot?.campaignId ?? null,
        p_min_watch_seconds: minWatchSeconds,
      },
      { accessToken }
    );
    return {
      tokenId: res?.tokenId,
      rewardCoins: Number(res?.rewardCoins ?? AD_REWARD_COINS),
      minWatchSeconds: Number(res?.minWatchSeconds ?? minWatchSeconds),
      remainingToday: Number(res?.remainingToday ?? DAILY_AD_REWARD_LIMIT),
      dailyLimit: Number(res?.dailyLimit ?? DAILY_AD_REWARD_LIMIT),
      adSlot,
    };
  }

  const tokenId = crypto.randomUUID();
  const issuedAt = new Date();
  const expiresAt = new Date(issuedAt.getTime() + 15 * 60 * 1000).toISOString();

  if (env.hasDatabaseUrl) {
    const countRes = await query(
      `SELECT count(*)::int AS total
       FROM movie.coin_transactions
       WHERE actor_key = $1
         AND tx_type = 'watch_ad_reward'
         AND created_at::date = current_date`,
      [actor.actorKey]
    );
    const usedToday = Number(countRes.rows[0]?.total ?? 0);
    if (usedToday >= DAILY_AD_REWARD_LIMIT) {
      throw new HttpError(429, 'Bạn đã đạt giới hạn nhận xu từ quảng cáo hôm nay.', 'Too Many Requests');
    }

    await query(
      `INSERT INTO movie.ad_reward_tokens (
         id, actor_key, user_id, campaign_id, episode_id, reward_coins, min_watch_seconds, status, issued_at, expires_at
       )
       VALUES ($1, $2, $3, $4, $5, $6, $7, 'issued', $8, $9)`,
      [
        tokenId,
        actor.actorKey,
        actor.userId,
        adSlot?.campaignId ?? null,
        episodeId ?? null,
        AD_REWARD_COINS,
        minWatchSeconds,
        issuedAt.toISOString(),
        expiresAt,
      ]
    );

    return {
      tokenId,
      rewardCoins: AD_REWARD_COINS,
      minWatchSeconds,
      remainingToday: Math.max(0, DAILY_AD_REWARD_LIMIT - usedToday),
      dailyLimit: DAILY_AD_REWARD_LIMIT,
      adSlot,
    };
  }

  return coinsStore.mutate((state) => {
    const txs = Array.isArray(state.transactions) ? state.transactions : [];
    const usedToday = txs.filter(
      (t) =>
        t.actorKey === actor.actorKey &&
        t.txType === 'watch_ad_reward' &&
        String(t.createdAt || '').slice(0, 10) === today
    ).length;
    if (usedToday >= DAILY_AD_REWARD_LIMIT) {
      throw new HttpError(429, 'Bạn đã đạt giới hạn nhận xu từ quảng cáo hôm nay.', 'Too Many Requests');
    }

    if (!Array.isArray(state.adTokens)) state.adTokens = [];
    state.adTokens.unshift({
      id: tokenId,
      actorKey: actor.actorKey,
      userId: actor.userId,
      campaignId: adSlot?.campaignId ?? null,
      episodeId: episodeId ?? null,
      rewardCoins: AD_REWARD_COINS,
      minWatchSeconds,
      status: 'issued',
      issuedAt: issuedAt.toISOString(),
      completedAt: null,
      expiresAt,
    });
    if (state.adTokens.length > 500) state.adTokens.length = 500;

    return {
      tokenId,
      rewardCoins: AD_REWARD_COINS,
      minWatchSeconds,
      remainingToday: Math.max(0, DAILY_AD_REWARD_LIMIT - usedToday),
      dailyLimit: DAILY_AD_REWARD_LIMIT,
      adSlot,
    };
  });
}

export async function completeAdReward({
  userId = null,
  deviceFingerprint = null,
  tokenId,
  autoUnlockEpisodeId = null,
  titleSlug = null,
  episodeNumber = null,
  accessToken = null,
} = {}) {
  const actor = resolveCoinActor({ userId, deviceFingerprint });
  const cleanTokenId = typeof tokenId === 'string' ? tokenId.trim() : '';
  if (!cleanTokenId) {
    throw new HttpError(400, 'tokenId is required');
  }

  const autoUnlockMeta =
    typeof autoUnlockEpisodeId === 'string' && autoUnlockEpisodeId.trim()
      ? await resolveUnlockTargetMetadata({
          episodeId: autoUnlockEpisodeId.trim(),
          titleSlug,
          episodeNumber,
        })
      : null;

  if (isSupabaseRestEnabled()) {
    const res = await supabaseRpc(
      'rpc_coin_complete_ad_reward',
      {
        p_token_id: cleanTokenId,
        p_device_fp: actor.userId ? null : actor.deviceFingerprint,
        p_auto_unlock_episode_id:
          typeof autoUnlockEpisodeId === 'string' && autoUnlockEpisodeId.trim()
            ? autoUnlockEpisodeId.trim()
            : null,
        p_title_slug: autoUnlockMeta ? autoUnlockMeta.titleSlug : (titleSlug ?? null),
        p_episode_number: autoUnlockMeta ? autoUnlockMeta.episodeNumber : parseEpisodeNumber(episodeNumber),
      },
      { accessToken }
    );
    return {
      awardedCoins: Number(res?.awardedCoins ?? AD_REWARD_COINS),
      balance: Number(res?.balance ?? 0),
      unlockedEpisodeId: res?.unlockedEpisodeId ?? null,
      wallet: normalizeRpcWallet(res?.wallet),
    };
  }

  let result;
  if (env.hasDatabaseUrl) {
    result = await withTransaction(async (client) => {
      const tokenRes = await client.query(
        `SELECT * FROM movie.ad_reward_tokens WHERE id = $1 AND actor_key = $2 FOR UPDATE`,
        [cleanTokenId, actor.actorKey]
      );
      const token = tokenRes.rows[0];
      if (!token) {
        throw new HttpError(404, 'Ad reward session not found');
      }
      if (token.status !== 'issued') {
        throw new HttpError(409, 'Phiên quảng cáo đã được xác nhận trước đó.', 'Conflict');
      }
      if (Date.parse(token.expires_at) <= Date.now()) {
        throw new HttpError(400, 'Phiên quảng cáo đã hết hạn.');
      }

      const elapsedSeconds = (Date.now() - Date.parse(token.issued_at)) / 1000;
      if (elapsedSeconds < Number(token.min_watch_seconds) - 1) {
        throw new HttpError(400, 'Vui lòng xem đủ thời lượng quảng cáo để nhận xu.');
      }

      await client.query(
        `INSERT INTO movie.coin_wallets (actor_key, user_id, device_fingerprint)
         VALUES ($1, $2, $3)
         ON CONFLICT (actor_key) DO NOTHING`,
        [actor.actorKey, actor.userId, actor.deviceFingerprint]
      );
      const wRes = await client.query(
        `SELECT * FROM movie.coin_wallets WHERE actor_key = $1 FOR UPDATE`,
        [actor.actorKey]
      );
      const wallet = wRes.rows[0];
      const rewardCoins = Number(token.reward_coins);
      const balanceAfterReward = Number(wallet.balance) + rewardCoins;

      await client.query(
        `UPDATE movie.ad_reward_tokens SET status = 'completed', completed_at = now() WHERE id = $1`,
        [cleanTokenId]
      );
      await client.query(
        `UPDATE movie.coin_wallets
         SET balance = $2, lifetime_earned = lifetime_earned + $3, updated_at = now()
         WHERE actor_key = $1`,
        [actor.actorKey, balanceAfterReward, rewardCoins]
      );
      await client.query(
        `INSERT INTO movie.coin_transactions (
           actor_key, user_id, tx_type, amount, balance_after, ref_type, ref_id, description
         )
         VALUES ($1, $2, 'watch_ad_reward', $3, $4, 'ad_token', $5, $6)`,
        [
          actor.actorKey,
          actor.userId,
          rewardCoins,
          balanceAfterReward,
          cleanTokenId,
          'Xem quảng cáo nhận xu thưởng',
        ]
      );

      let finalBalance = balanceAfterReward;
      let unlockedEpisodeId = null;

      if (typeof autoUnlockEpisodeId === 'string' && autoUnlockEpisodeId.trim()) {
        const cleanEp = autoUnlockEpisodeId.trim();
        const unlockSlug = autoUnlockMeta?.titleSlug || titleSlug || 'unknown';
        const unlockNum = autoUnlockMeta?.episodeNumber ?? parseEpisodeNumber(episodeNumber);
        const canonUnlockSlug = canonicalTitleSlug(unlockSlug === 'unknown' ? '' : unlockSlug);
        const existingUnlock = await client.query(
          `SELECT id FROM movie.episode_unlocks
           WHERE actor_key = $1
             AND (expires_at IS NULL OR expires_at > now())
             AND (
               episode_id = $2
               OR ($3 <> '' AND $4::integer IS NOT NULL
                   AND regexp_replace(lower(title_slug), '^(nc|vs|op):', '') = $3
                   AND episode_number = $4::integer)
             )
           LIMIT 1`,
          [actor.actorKey, cleanEp, canonUnlockSlug, unlockNum]
        );
        if (existingUnlock.rowCount === 0 && finalBalance >= EPISODE_UNLOCK_COST_COINS) {
          finalBalance -= EPISODE_UNLOCK_COST_COINS;
          unlockedEpisodeId = cleanEp;
          await client.query(
            `UPDATE movie.coin_wallets
             SET balance = $2, lifetime_spent = lifetime_spent + $3, updated_at = now()
             WHERE actor_key = $1`,
            [actor.actorKey, finalBalance, EPISODE_UNLOCK_COST_COINS]
          );
          await client.query(
            `INSERT INTO movie.episode_unlocks (
               actor_key, user_id, title_slug, episode_id, episode_number, unlock_method, coins_spent
             )
             VALUES ($1, $2, $3, $4, $5, 'ad_direct', $6)
             ON CONFLICT (actor_key, episode_id) DO NOTHING`,
            [
              actor.actorKey,
              actor.userId,
              unlockSlug,
              cleanEp,
              unlockNum,
              EPISODE_UNLOCK_COST_COINS,
            ]
          );
          await client.query(
            `INSERT INTO movie.coin_transactions (
               actor_key, user_id, tx_type, amount, balance_after, ref_type, ref_id, description
             )
             VALUES ($1, $2, 'unlock_episode', $3, $4, 'episode', $5, $6)`,
            [
              actor.actorKey,
              actor.userId,
              -EPISODE_UNLOCK_COST_COINS,
              finalBalance,
              cleanEp,
              unlockNum ? `Mở khóa Tập ${unlockNum}` : 'Mở khóa tập phim',
            ]
          );
        } else if (existingUnlock.rowCount > 0) {
          unlockedEpisodeId = cleanEp;
        }
      }

      return { awardedCoins: rewardCoins, balance: finalBalance, unlockedEpisodeId };
    });
  } else {
    result = await coinsStore.mutate((state) => {
      const tokens = Array.isArray(state.adTokens) ? state.adTokens : [];
      const token = tokens.find((t) => t.id === cleanTokenId && t.actorKey === actor.actorKey);
      if (!token) {
        throw new HttpError(404, 'Ad reward session not found');
      }
      if (token.status !== 'issued') {
        throw new HttpError(409, 'Phiên quảng cáo đã được xác nhận trước đó.', 'Conflict');
      }
      if (Date.parse(token.expiresAt) <= Date.now()) {
        throw new HttpError(400, 'Phiên quảng cáo đã hết hạn.');
      }

      const elapsedSeconds = (Date.now() - Date.parse(token.issuedAt)) / 1000;
      if (elapsedSeconds < Number(token.minWatchSeconds) - 1) {
        throw new HttpError(400, 'Vui lòng xem đủ thời lượng quảng cáo để nhận xu.');
      }

      const wallet = getOrCreateLocalWallet(state, actor);
      const rewardCoins = Number(token.rewardCoins);
      wallet.balance += rewardCoins;
      wallet.lifetimeEarned += rewardCoins;
      wallet.updatedAt = new Date().toISOString();
      token.status = 'completed';
      token.completedAt = wallet.updatedAt;

      if (!Array.isArray(state.transactions)) state.transactions = [];
      state.transactions.unshift({
        id: crypto.randomUUID(),
        actorKey: actor.actorKey,
        userId: actor.userId,
        txType: 'watch_ad_reward',
        amount: rewardCoins,
        balanceAfter: wallet.balance,
        refType: 'ad_token',
        refId: cleanTokenId,
        description: 'Xem quảng cáo nhận xu thưởng',
        createdAt: wallet.updatedAt,
      });

      let unlockedEpisodeId = null;
      if (typeof autoUnlockEpisodeId === 'string' && autoUnlockEpisodeId.trim()) {
        const cleanEp = autoUnlockEpisodeId.trim();
        const unlockSlug = autoUnlockMeta?.titleSlug || titleSlug || 'unknown';
        const unlockNum = autoUnlockMeta?.episodeNumber ?? parseEpisodeNumber(episodeNumber);
        const canonUnlockSlug = canonicalTitleSlug(unlockSlug === 'unknown' ? '' : unlockSlug);
        if (!Array.isArray(state.unlocks)) state.unlocks = [];
        const already = state.unlocks.some(
          (u) => u.actorKey === actor.actorKey && matchesCanonicalUnlock(u, cleanEp, canonUnlockSlug, unlockNum)
        );
        if (already) {
          unlockedEpisodeId = cleanEp;
        } else if (wallet.balance >= EPISODE_UNLOCK_COST_COINS) {
          wallet.balance -= EPISODE_UNLOCK_COST_COINS;
          wallet.lifetimeSpent += EPISODE_UNLOCK_COST_COINS;
          unlockedEpisodeId = cleanEp;
          state.unlocks.push({
            id: crypto.randomUUID(),
            actorKey: actor.actorKey,
            userId: actor.userId,
            titleSlug: unlockSlug,
            episodeId: cleanEp,
            episodeNumber: unlockNum,
            unlockMethod: 'ad_direct',
            coinsSpent: EPISODE_UNLOCK_COST_COINS,
            unlockedAt: new Date().toISOString(),
          });
          state.transactions.unshift({
            id: crypto.randomUUID(),
            actorKey: actor.actorKey,
            userId: actor.userId,
            txType: 'unlock_episode',
            amount: -EPISODE_UNLOCK_COST_COINS,
            balanceAfter: wallet.balance,
            refType: 'episode',
            refId: cleanEp,
            description: unlockNum ? `Mở khóa Tập ${unlockNum}` : 'Mở khóa tập phim',
            createdAt: new Date().toISOString(),
          });
        }
      }

      return { awardedCoins: rewardCoins, balance: wallet.balance, unlockedEpisodeId };
    });
  }

  const wallet = await getWalletSummary({ userId, deviceFingerprint });
  return { ...result, wallet };
}

export async function hasUnlockedEpisode({
  userId = null,
  deviceFingerprint = null,
  episodeId,
  titleSlug = null,
  episodeNumber = null,
  accessToken = null,
} = {}) {
  const cleanEp = typeof episodeId === 'string' ? episodeId.trim() : '';
  if (!cleanEp || (!userId && (!deviceFingerprint || deviceFingerprint.trim().length < 4))) {
    return false;
  }
  const actor = resolveCoinActor({ userId, deviceFingerprint });

  let cleanSlug =
    typeof titleSlug === 'string' && titleSlug.trim() && titleSlug.trim() !== 'unknown'
      ? titleSlug.trim()
      : '';
  let parsedNum = parseEpisodeNumber(episodeNumber);
  if (!cleanSlug || parsedNum === null) {
    const indexed = resolveAnyLiveEpisodeById(cleanEp);
    if (indexed) {
      if (!cleanSlug && indexed.titleSlug) {
        cleanSlug = String(indexed.titleSlug).trim();
      }
      if (parsedNum === null) {
        parsedNum = parseEpisodeNumber(indexed.episodeNumber);
      }
    }
  }
  const canonSlug = canonicalTitleSlug(cleanSlug);

  if (isSupabaseRestEnabled()) {
    const unlocked = await supabaseRpc(
      'rpc_coin_has_unlocked',
      {
        p_episode_id: cleanEp,
        p_device_fp: actor.userId ? null : actor.deviceFingerprint,
        p_title_slug: cleanSlug || null,
        p_episode_number: parsedNum,
      },
      { accessToken }
    );
    return Boolean(unlocked);
  }
  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT id
       FROM movie.episode_unlocks
       WHERE actor_key = $1
         AND (expires_at IS NULL OR expires_at > now())
         AND (
           episode_id = $2
           OR ($3 <> '' AND $4::integer IS NOT NULL
               AND regexp_replace(lower(title_slug), '^(nc|vs|op):', '') = $3
               AND episode_number = $4::integer)
         )
       LIMIT 1`,
      [actor.actorKey, cleanEp, canonSlug, parsedNum]
    );
    return res.rowCount > 0;
  }

  const state = await coinsStore.read();
  return (Array.isArray(state.unlocks) ? state.unlocks : []).some(
    (u) => u.actorKey === actor.actorKey && matchesCanonicalUnlock(u, cleanEp, canonSlug, parsedNum)
  );
}

export async function listUnlockedEpisodesForTitle({
  userId = null,
  deviceFingerprint = null,
  titleSlug,
  accessToken = null,
} = {}) {
  const cleanSlug = typeof titleSlug === 'string' ? titleSlug.trim() : '';
  if (!cleanSlug) {
    throw new HttpError(400, 'titleSlug is required');
  }
  const canonSlug = canonicalTitleSlug(cleanSlug);

  if (!userId && (!deviceFingerprint || deviceFingerprint.trim().length < 4)) {
    return {
      titleSlug: cleanSlug,
      freeEpisodeLimit: FREE_EPISODE_LIMIT,
      unlockCostCoins: EPISODE_UNLOCK_COST_COINS,
      unlockedEpisodeIds: [],
      unlockedEpisodeNumbers: [],
    };
  }

  const actor = resolveCoinActor({ userId, deviceFingerprint });
  if (isSupabaseRestEnabled()) {
    const res = await supabaseRpc(
      'rpc_coin_list_unlocks',
      {
        p_title_slug: cleanSlug,
        p_device_fp: actor.userId ? null : actor.deviceFingerprint,
      },
      { accessToken }
    );
    return {
      titleSlug: res?.titleSlug || cleanSlug,
      freeEpisodeLimit: Number(res?.freeEpisodeLimit ?? FREE_EPISODE_LIMIT),
      unlockCostCoins: Number(res?.unlockCostCoins ?? EPISODE_UNLOCK_COST_COINS),
      unlockedEpisodeIds: Array.isArray(res?.unlockedEpisodeIds) ? res.unlockedEpisodeIds : [],
      unlockedEpisodeNumbers: Array.isArray(res?.unlockedEpisodeNumbers)
        ? res.unlockedEpisodeNumbers.map(Number).filter((n) => Number.isInteger(n))
        : [],
    };
  }
  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT episode_id, episode_number
       FROM movie.episode_unlocks
       WHERE actor_key = $1
         AND regexp_replace(lower(title_slug), '^(nc|vs|op):', '') = $2
         AND (expires_at IS NULL OR expires_at > now())`,
      [actor.actorKey, canonSlug]
    );
    const unlockedEpisodeIds = res.rows.map((r) => r.episode_id);
    const unlockedEpisodeNumbers = Array.from(
      new Set(res.rows.map((r) => parseEpisodeNumber(r.episode_number)).filter((n) => n !== null))
    );
    return {
      titleSlug: cleanSlug,
      freeEpisodeLimit: FREE_EPISODE_LIMIT,
      unlockCostCoins: EPISODE_UNLOCK_COST_COINS,
      unlockedEpisodeIds,
      unlockedEpisodeNumbers,
    };
  }

  const state = await coinsStore.read();
  const matching = (Array.isArray(state.unlocks) ? state.unlocks : []).filter(
    (u) =>
      u.actorKey === actor.actorKey &&
      isActiveUnlockRecord(u) &&
      canonicalTitleSlug(u.titleSlug) === canonSlug
  );
  const unlockedEpisodeIds = matching.map((u) => u.episodeId);
  const unlockedEpisodeNumbers = Array.from(
    new Set(matching.map((u) => parseEpisodeNumber(u.episodeNumber)).filter((n) => n !== null))
  );

  return {
    titleSlug: cleanSlug,
    freeEpisodeLimit: FREE_EPISODE_LIMIT,
    unlockCostCoins: EPISODE_UNLOCK_COST_COINS,
    unlockedEpisodeIds,
    unlockedEpisodeNumbers,
  };
}

export async function unlockEpisodeWithCoins({
  userId = null,
  deviceFingerprint = null,
  titleSlug = 'unknown',
  episodeId,
  episodeNumber = null,
  accessToken = null,
} = {}) {
  const actor = resolveCoinActor({ userId, deviceFingerprint });
  const cleanEp = typeof episodeId === 'string' ? episodeId.trim() : '';
  if (!cleanEp) {
    throw new HttpError(400, 'episodeId is required');
  }

  const resolvedMeta = await resolveUnlockTargetMetadata({
    episodeId: cleanEp,
    titleSlug,
    episodeNumber,
  });
  const effectiveTitleSlug = resolvedMeta.titleSlug;
  const parsedNumber = resolvedMeta.episodeNumber;
  const canonSlug = canonicalTitleSlug(effectiveTitleSlug === 'unknown' ? '' : effectiveTitleSlug);

  if (isSupabaseRestEnabled()) {
    const res = await supabaseRpc(
      'rpc_coin_unlock_episode',
      {
        p_episode_id: cleanEp,
        p_title_slug: effectiveTitleSlug,
        p_episode_number: parsedNumber,
        p_device_fp: actor.userId ? null : actor.deviceFingerprint,
      },
      { accessToken }
    );
    return {
      unlocked: Boolean(res?.unlocked ?? true),
      episodeId: res?.episodeId || cleanEp,
      alreadyUnlocked: Boolean(res?.alreadyUnlocked),
      coinsSpent: Number(res?.coinsSpent ?? 0),
      wallet: normalizeRpcWallet(res?.wallet),
    };
  }

  if (parsedNumber !== null && parsedNumber <= FREE_EPISODE_LIMIT) {
    const wallet = await getWalletSummary({ userId, deviceFingerprint });
    return { unlocked: true, episodeId: cleanEp, alreadyUnlocked: true, coinsSpent: 0, wallet };
  }

  if (env.hasDatabaseUrl) {
    const res = await withTransaction(async (client) => {
      await client.query(
        `INSERT INTO movie.coin_wallets (actor_key, user_id, device_fingerprint)
         VALUES ($1, $2, $3)
         ON CONFLICT (actor_key) DO NOTHING`,
        [actor.actorKey, actor.userId, actor.deviceFingerprint]
      );
      const wRes = await client.query(
        `SELECT * FROM movie.coin_wallets WHERE actor_key = $1 FOR UPDATE`,
        [actor.actorKey]
      );

      const existing = await client.query(
        `SELECT id FROM movie.episode_unlocks
         WHERE actor_key = $1
           AND (expires_at IS NULL OR expires_at > now())
           AND (
             episode_id = $2
             OR ($3 <> '' AND $4::integer IS NOT NULL
                 AND regexp_replace(lower(title_slug), '^(nc|vs|op):', '') = $3
                 AND episode_number = $4::integer)
           )
         LIMIT 1`,
        [actor.actorKey, cleanEp, canonSlug, parsedNumber]
      );
      if (existing.rowCount > 0) {
        return { unlocked: true, episodeId: cleanEp, alreadyUnlocked: true, coinsSpent: 0 };
      }

      const wallet = wRes.rows[0];
      const balance = Number(wallet.balance);
      if (balance < EPISODE_UNLOCK_COST_COINS) {
        throw new HttpError(
          402,
          `Cần ${EPISODE_UNLOCK_COST_COINS} Xu để mở khóa tập này (hiện có ${balance} Xu).`,
          'Payment Required',
          {
            code: 'INSUFFICIENT_COINS',
            requiredCoins: EPISODE_UNLOCK_COST_COINS,
            currentBalance: balance,
          }
        );
      }

      const nextBalance = balance - EPISODE_UNLOCK_COST_COINS;
      await client.query(
        `UPDATE movie.coin_wallets
         SET balance = $2, lifetime_spent = lifetime_spent + $3, updated_at = now()
         WHERE actor_key = $1`,
        [actor.actorKey, nextBalance, EPISODE_UNLOCK_COST_COINS]
      );
      await client.query(
        `INSERT INTO movie.episode_unlocks (
           actor_key, user_id, title_slug, episode_id, episode_number, unlock_method, coins_spent
         )
         VALUES ($1, $2, $3, $4, $5, 'coins', $6)`,
        [actor.actorKey, actor.userId, effectiveTitleSlug, cleanEp, parsedNumber, EPISODE_UNLOCK_COST_COINS]
      );
      await client.query(
        `INSERT INTO movie.coin_transactions (
           actor_key, user_id, tx_type, amount, balance_after, ref_type, ref_id, description
         )
         VALUES ($1, $2, 'unlock_episode', $3, $4, 'episode', $5, $6)`,
        [
          actor.actorKey,
          actor.userId,
          -EPISODE_UNLOCK_COST_COINS,
          nextBalance,
          cleanEp,
          parsedNumber ? `Mở khóa Tập ${parsedNumber}` : 'Mở khóa tập phim',
        ]
      );
      return {
        unlocked: true,
        episodeId: cleanEp,
        alreadyUnlocked: false,
        coinsSpent: EPISODE_UNLOCK_COST_COINS,
      };
    });

    const wallet = await getWalletSummary({ userId, deviceFingerprint });
    return { ...res, wallet };
  }

  const outcome = await coinsStore.mutate((state) => {
    if (!Array.isArray(state.unlocks)) state.unlocks = [];
    if (
      state.unlocks.some(
        (u) => u.actorKey === actor.actorKey && matchesCanonicalUnlock(u, cleanEp, canonSlug, parsedNumber)
      )
    ) {
      return { unlocked: true, episodeId: cleanEp, alreadyUnlocked: true, coinsSpent: 0 };
    }

    const wallet = getOrCreateLocalWallet(state, actor);
    if (wallet.balance < EPISODE_UNLOCK_COST_COINS) {
      throw new HttpError(
        402,
        `Cần ${EPISODE_UNLOCK_COST_COINS} Xu để mở khóa tập này (hiện có ${wallet.balance} Xu).`,
        'Payment Required',
        {
          code: 'INSUFFICIENT_COINS',
          requiredCoins: EPISODE_UNLOCK_COST_COINS,
          currentBalance: wallet.balance,
        }
      );
    }

    wallet.balance -= EPISODE_UNLOCK_COST_COINS;
    wallet.lifetimeSpent += EPISODE_UNLOCK_COST_COINS;
    wallet.updatedAt = new Date().toISOString();

    state.unlocks.push({
      id: crypto.randomUUID(),
      actorKey: actor.actorKey,
      userId: actor.userId,
      titleSlug: effectiveTitleSlug,
      episodeId: cleanEp,
      episodeNumber: parsedNumber,
      unlockMethod: 'coins',
      coinsSpent: EPISODE_UNLOCK_COST_COINS,
      unlockedAt: wallet.updatedAt,
    });

    if (!Array.isArray(state.transactions)) state.transactions = [];
    state.transactions.unshift({
      id: crypto.randomUUID(),
      actorKey: actor.actorKey,
      userId: actor.userId,
      txType: 'unlock_episode',
      amount: -EPISODE_UNLOCK_COST_COINS,
      balanceAfter: wallet.balance,
      refType: 'episode',
      refId: cleanEp,
      description: parsedNumber ? `Mở khóa Tập ${parsedNumber}` : 'Mở khóa tập phim',
      createdAt: wallet.updatedAt,
    });

    return {
      unlocked: true,
      episodeId: cleanEp,
      alreadyUnlocked: false,
      coinsSpent: EPISODE_UNLOCK_COST_COINS,
    };
  });

  const wallet = await getWalletSummary({ userId, deviceFingerprint });
  return { ...outcome, wallet };
}

export async function listRewardItems() {
  if (isSupabaseRestEnabled()) {
    const rows = await supabaseRestRequest('reward_items', {
      method: 'GET',
      query: {
        is_active: 'eq.true',
        order: 'sort_order.asc,cost_coins.asc',
      },
    });
    if (Array.isArray(rows) && rows.length > 0) {
      return rows.map(mapRewardRow);
    }
  }
  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT * FROM movie.reward_items WHERE is_active = true ORDER BY sort_order ASC, cost_coins ASC`
    );
    if (res.rowCount > 0) {
      return res.rows.map(mapRewardRow);
    }
  }
  return DEFAULT_REWARD_ITEMS.map(mapRewardRow);
}

export async function redeemRewardItem({
  userId = null,
  deviceFingerprint = null,
  rewardCode,
  accessToken = null,
} = {}) {
  const actor = resolveCoinActor({ userId, deviceFingerprint });
  const cleanCode = typeof rewardCode === 'string' ? rewardCode.trim() : '';
  if (!cleanCode) {
    throw new HttpError(400, 'rewardCode is required');
  }

  if (isSupabaseRestEnabled()) {
    const res = await supabaseRpc(
      'rpc_coin_redeem_reward',
      {
        p_reward_code: cleanCode,
        p_device_fp: actor.userId ? null : actor.deviceFingerprint,
      },
      { accessToken }
    );
    return {
      redeemed: Boolean(res?.redeemed ?? true),
      reward: res?.reward ? mapRewardRow(res.reward) : null,
      resultCode: res?.resultCode ?? null,
      resultSummary: res?.resultSummary ?? '',
      wallet: normalizeRpcWallet(res?.wallet),
    };
  }

  const rewards = await listRewardItems();
  const reward = rewards.find((r) => r.code === cleanCode && r.isActive);
  if (!reward) {
    throw new HttpError(404, 'Phần thưởng không tồn tại hoặc đã ngừng áp dụng.');
  }

  if (reward.rewardType === 'vip_days' && !actor.userId) {
    throw new HttpError(401, 'Vui lòng đăng nhập tài khoản để đổi ngày Premium.', 'Unauthorized');
  }

  const currentBalance = await getWalletBalance({ userId, deviceFingerprint });
  if (currentBalance < reward.costCoins) {
    throw new HttpError(
      402,
      `Cần ${reward.costCoins} Xu để đổi "${reward.name}" (hiện có ${currentBalance} Xu).`,
      'Payment Required',
      {
        code: 'INSUFFICIENT_COINS',
        requiredCoins: reward.costCoins,
        currentBalance,
      }
    );
  }

  let resultCode = null;
  let resultSummary = '';

  if (reward.rewardType === 'vip_days') {
    const granted = await grantSubscriptionDays({
      userId: actor.userId,
      planCode: 'premium_monthly',
      days: reward.rewardValue,
      reason: `Đổi ${reward.costCoins} Xu`,
    });
    resultCode = granted.planCode;
    resultSummary = `Đã cộng ${reward.rewardValue} ngày Premium vào tài khoản.`;
  } else {
    const voucher = await createSingleUseRewardVoucher({
      discountValue: reward.rewardValue,
      userId: actor.userId,
    });
    resultCode = voucher.code;
    resultSummary = `Mã giảm giá ${voucher.code} (-${reward.rewardValue.toLocaleString('vi-VN')}đ) đã sẵn sàng sử dụng.`;
  }

  if (env.hasDatabaseUrl) {
    await withTransaction(async (client) => {
      const wRes = await client.query(
        `SELECT * FROM movie.coin_wallets WHERE actor_key = $1 FOR UPDATE`,
        [actor.actorKey]
      );
      const wallet = wRes.rows[0];
      const balance = Number(wallet?.balance ?? 0);
      if (balance < reward.costCoins) {
        throw new HttpError(402, 'Số dư xu không đủ.', 'Payment Required', {
          code: 'INSUFFICIENT_COINS',
          requiredCoins: reward.costCoins,
          currentBalance: balance,
        });
      }
      const nextBalance = balance - reward.costCoins;
      await client.query(
        `UPDATE movie.coin_wallets
         SET balance = $2, lifetime_spent = lifetime_spent + $3, updated_at = now()
         WHERE actor_key = $1`,
        [actor.actorKey, nextBalance, reward.costCoins]
      );
      await client.query(
        `INSERT INTO movie.coin_transactions (
           actor_key, user_id, tx_type, amount, balance_after, ref_type, ref_id, description
         )
         VALUES ($1, $2, 'redeem_reward', $3, $4, 'reward', $5, $6)`,
        [
          actor.actorKey,
          actor.userId,
          -reward.costCoins,
          nextBalance,
          reward.code,
          `Đổi thưởng: ${reward.name}`,
        ]
      );
      await client.query(
        `INSERT INTO movie.reward_redemptions (
           actor_key, user_id, reward_code, cost_coins, result_code, result_summary
         )
         VALUES ($1, $2, $3, $4, $5, $6)`,
        [actor.actorKey, actor.userId, reward.code, reward.costCoins, resultCode, resultSummary]
      );
    });
  } else {
    await coinsStore.mutate((state) => {
      const wallet = getOrCreateLocalWallet(state, actor);
      if (wallet.balance < reward.costCoins) {
        throw new HttpError(402, 'Số dư xu không đủ.', 'Payment Required', {
          code: 'INSUFFICIENT_COINS',
          requiredCoins: reward.costCoins,
          currentBalance: wallet.balance,
        });
      }
      wallet.balance -= reward.costCoins;
      wallet.lifetimeSpent += reward.costCoins;
      wallet.updatedAt = new Date().toISOString();

      if (!Array.isArray(state.transactions)) state.transactions = [];
      state.transactions.unshift({
        id: crypto.randomUUID(),
        actorKey: actor.actorKey,
        userId: actor.userId,
        txType: 'redeem_reward',
        amount: -reward.costCoins,
        balanceAfter: wallet.balance,
        refType: 'reward',
        refId: reward.code,
        description: `Đổi thưởng: ${reward.name}`,
        createdAt: wallet.updatedAt,
      });

      if (!Array.isArray(state.redemptions)) state.redemptions = [];
      state.redemptions.unshift({
        id: crypto.randomUUID(),
        actorKey: actor.actorKey,
        userId: actor.userId,
        rewardCode: reward.code,
        costCoins: reward.costCoins,
        resultCode,
        resultSummary,
        createdAt: wallet.updatedAt,
      });
      return true;
    });
  }

  const wallet = await getWalletSummary({ userId, deviceFingerprint });
  return {
    redeemed: true,
    reward,
    resultCode,
    resultSummary,
    wallet,
  };
}

export async function mergeGuestWalletToUser({
  userId,
  deviceFingerprint,
  accessToken = null,
} = {}) {
  const cleanUser = typeof userId === 'string' ? userId.trim() : '';
  if (!cleanUser) {
    throw new HttpError(401, 'Authentication required', 'Unauthorized');
  }

  const cleanFp =
    typeof deviceFingerprint === 'string' && deviceFingerprint.trim().length >= 4
      ? deviceFingerprint.trim()
      : null;

  if (!cleanFp) {
    const wallet = await getWalletSummary({ userId: cleanUser, accessToken });
    return { mergedCoins: 0, mergedUnlocks: 0, wallet };
  }

  if (isSupabaseRestEnabled()) {
    const res = await supabaseRpc(
      'rpc_coin_merge_guest_to_user',
      { p_device_fp: cleanFp },
      { accessToken }
    );
    return {
      merged: res?.merged !== false,
      ...(res?.reason ? { reason: res.reason } : {}),
      mergedCoins: Number(res?.mergedCoins ?? 0),
      mergedUnlocks: Number(res?.mergedUnlocks ?? 0),
      wallet: normalizeRpcWallet(res?.wallet),
    };
  }

  const guestKey = `fp:${cleanFp}`;
  const userKey = `u:${cleanUser}`;

  if (env.hasDatabaseUrl) {
    const merged = await withTransaction(async (client) => {
      const priorMergeRes = await client.query(
        `SELECT 1
         FROM movie.coin_transactions
         WHERE actor_key = $1
           AND ref_type = 'device'
           AND COALESCE(ref_id, '') <> $2
         LIMIT 1`,
        [userKey, cleanFp]
      );
      if (priorMergeRes.rowCount > 0) {
        return {
          merged: false,
          reason: 'already_merged',
          mergedCoins: 0,
          mergedUnlocks: 0,
        };
      }

      let mergedCoins = 0;
      const guestRes = await client.query(
        `SELECT * FROM movie.coin_wallets WHERE actor_key = $1 FOR UPDATE`,
        [guestKey]
      );
      const guest = guestRes.rows[0];
      if (guest && Number(guest.balance) > 0) {
        mergedCoins = Number(guest.balance);
        await client.query(
          `INSERT INTO movie.coin_wallets (actor_key, user_id, device_fingerprint)
           VALUES ($1, $2, NULL)
           ON CONFLICT (actor_key) DO NOTHING`,
          [userKey, cleanUser]
        );
        const userRes = await client.query(
          `SELECT * FROM movie.coin_wallets WHERE actor_key = $1 FOR UPDATE`,
          [userKey]
        );
        const userWallet = userRes.rows[0];
        const nextBalance = Number(userWallet.balance) + mergedCoins;
        await client.query(
          `UPDATE movie.coin_wallets
           SET balance = $2,
               lifetime_earned = lifetime_earned + $3,
               streak_days = GREATEST(streak_days, $4),
               daily_checkin_date = GREATEST(daily_checkin_date, $5),
               updated_at = now()
           WHERE actor_key = $1`,
          [userKey, nextBalance, mergedCoins, Number(guest.streak_days || 0), guest.daily_checkin_date]
        );
        await client.query(
          `UPDATE movie.coin_wallets
           SET balance = 0, lifetime_spent = lifetime_spent + $2, updated_at = now()
           WHERE actor_key = $1`,
          [guestKey, mergedCoins]
        );
        await client.query(
          `INSERT INTO movie.coin_transactions (
             actor_key, user_id, tx_type, amount, balance_after, ref_type, ref_id, description
           )
           VALUES ($1, $2, 'admin_grant', $3, $4, 'device', $5, 'Đồng bộ xu từ thiết bị vào tài khoản')`,
          [userKey, cleanUser, mergedCoins, nextBalance, cleanFp]
        );
      }

      const migrated = await client.query(
        `UPDATE movie.episode_unlocks AS src
         SET actor_key = $1,
             user_id = $2
         WHERE src.actor_key = $3
           AND NOT EXISTS (
             SELECT 1 FROM movie.episode_unlocks AS dst
             WHERE dst.actor_key = $1 AND dst.episode_id = src.episode_id
           )
         RETURNING 1`,
        [userKey, cleanUser, guestKey]
      );
      return { merged: true, mergedCoins, mergedUnlocks: migrated.rowCount || 0 };
    });

    const wallet = await getWalletSummary({ userId: cleanUser });
    return { ...merged, wallet };
  }

  const merged = await coinsStore.mutate((state) => {
    if (!Array.isArray(state.wallets)) state.wallets = [];
    if (!Array.isArray(state.transactions)) state.transactions = [];
    if (!Array.isArray(state.unlocks)) state.unlocks = [];

    const userActor = { actorKey: userKey, userId: cleanUser, deviceFingerprint: null };
    const userWallet = getOrCreateLocalWallet(state, userActor);
    const hasMergedOtherTx = state.transactions.some(
      (tx) => tx.actorKey === userKey && tx.refType === 'device' && String(tx.refId || '') !== cleanFp
    );
    const hasMergedOtherRecorded =
      Boolean(userWallet.mergedDeviceFingerprint) && userWallet.mergedDeviceFingerprint !== cleanFp;

    if (hasMergedOtherTx || hasMergedOtherRecorded) {
      return {
        merged: false,
        reason: 'already_merged',
        mergedCoins: 0,
        mergedUnlocks: 0,
      };
    }

    let mergedCoins = 0;
    const guestWallet = state.wallets.find((w) => w.actorKey === guestKey);
    const nowIso = new Date().toISOString();

    if (guestWallet && Number(guestWallet.balance) > 0) {
      mergedCoins = Number(guestWallet.balance);
      userWallet.balance += mergedCoins;
      userWallet.lifetimeEarned += mergedCoins;
      userWallet.streakDays = Math.max(userWallet.streakDays || 0, guestWallet.streakDays || 0);
      if (guestWallet.dailyCheckinDate && (!userWallet.dailyCheckinDate || guestWallet.dailyCheckinDate > userWallet.dailyCheckinDate)) {
        userWallet.dailyCheckinDate = guestWallet.dailyCheckinDate;
      }
      userWallet.updatedAt = nowIso;

      guestWallet.balance = 0;
      guestWallet.lifetimeSpent += mergedCoins;
      guestWallet.updatedAt = nowIso;

      state.transactions.unshift({
        id: crypto.randomUUID(),
        actorKey: userKey,
        userId: cleanUser,
        txType: 'guest_merge',
        amount: mergedCoins,
        balanceAfter: userWallet.balance,
        refType: 'device',
        refId: cleanFp,
        description: 'Đồng bộ xu từ thiết bị vào tài khoản',
        createdAt: nowIso,
      });
    }

    const existingUserUnlockIds = new Set(
      state.unlocks.filter((u) => u.actorKey === userKey).map((u) => u.episodeId)
    );
    let mergedUnlocks = 0;
    for (const unlock of state.unlocks) {
      if (unlock.actorKey === guestKey && !existingUserUnlockIds.has(unlock.episodeId)) {
        unlock.actorKey = userKey;
        unlock.userId = cleanUser;
        existingUserUnlockIds.add(unlock.episodeId);
        mergedUnlocks += 1;
      }
    }

    if (mergedCoins > 0 || mergedUnlocks > 0) {
      userWallet.mergedDeviceFingerprint = cleanFp;
    }

    return { merged: true, mergedCoins, mergedUnlocks };
  });

  const wallet = await getWalletSummary({ userId: cleanUser });
  return { ...merged, wallet };
}

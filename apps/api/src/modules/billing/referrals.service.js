import crypto from 'node:crypto';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query, withTransaction } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRpc } from '../../database/supabase-rest.js';
import { createNotification } from '../notifications/notifications.service.js';
import {
  REFERRAL_ALPHABET,
  billingLocalStore,
  normalizeVoucherCode,
  toIsoTimestamp,
} from './vouchers.service.js';

function generateReferralCodeString() {
  let code = 'CINE';
  for (let i = 0; i < 6; i += 1) {
    code += REFERRAL_ALPHABET[crypto.randomInt(0, REFERRAL_ALPHABET.length)];
  }
  return code;
}

export async function getOrCreateReferralSummary(userId, { accessToken = null } = {}) {
  if (isSupabaseRestEnabled() && accessToken) {
    const res = await supabaseRpc('rpc_billing_ensure_referral_code', {}, { accessToken });
    return {
      code: res?.code,
      rewardDays: Number(res?.rewardDays ?? 7),
      usesCount: Number(res?.usesCount ?? 0),
    };
  }

  if (env.hasDatabaseUrl) {
    const existing = await query(
      `SELECT code, reward_days, uses_count, created_at
       FROM movie.referral_codes
       WHERE owner_user_id = $1
       LIMIT 1`,
      [userId]
    );
    if (existing.rowCount > 0) {
      const row = existing.rows[0];
      return {
        code: row.code,
        rewardDays: Number(row.reward_days),
        usesCount: Number(row.uses_count),
        createdAt: toIsoTimestamp(row.created_at),
      };
    }

    const code = generateReferralCodeString();
    const inserted = await query(
      `INSERT INTO movie.referral_codes (code, owner_user_id, reward_days, uses_count)
       VALUES ($1, $2, 7, 0)
       ON CONFLICT (owner_user_id) DO NOTHING
       RETURNING code, reward_days, uses_count, created_at`,
      [code, userId]
    );
    let row = inserted.rows[0];
    if (!row) {
      const refetched = await query(
        `SELECT code, reward_days, uses_count, created_at
         FROM movie.referral_codes
         WHERE owner_user_id = $1
         LIMIT 1`,
        [userId]
      );
      row = refetched.rows[0];
    }
    return {
      code: row.code,
      rewardDays: Number(row.reward_days),
      usesCount: Number(row.uses_count),
      createdAt: toIsoTimestamp(row.created_at),
    };
  }

  return billingLocalStore.mutate((state) => {
    if (!Array.isArray(state.referrals)) state.referrals = [];
    const existing = state.referrals.find((r) => r.ownerUserId === userId);
    if (existing) {
      return {
        code: existing.code,
        rewardDays: existing.rewardDays,
        usesCount: existing.usesCount,
        createdAt: existing.createdAt,
      };
    }
    const created = {
      code: generateReferralCodeString(),
      ownerUserId: userId,
      rewardDays: 7,
      usesCount: 0,
      createdAt: new Date().toISOString(),
    };
    state.referrals.push(created);
    return {
      code: created.code,
      rewardDays: created.rewardDays,
      usesCount: created.usesCount,
      createdAt: created.createdAt,
    };
  });
}

export async function redeemReferralCode({ userId, code, accessToken = null }) {
  const cleanCode = normalizeVoucherCode(code);
  if (!cleanCode) {
    throw new HttpError(400, 'Referral code is required');
  }

  if (isSupabaseRestEnabled() && accessToken) {
    const res = await supabaseRpc(
      'rpc_billing_redeem_referral',
      { p_code: cleanCode },
      { accessToken }
    );
    return {
      redeemed: Boolean(res?.redeemed ?? true),
      rewardDays: Number(res?.rewardDays ?? 7),
      code: res?.code ?? cleanCode,
    };
  }

  if (!env.hasDatabaseUrl) {
    let ownerId = null;
    let rewardDays = 7;

    await billingLocalStore.mutate((state) => {
      if (!Array.isArray(state.referrals)) state.referrals = [];
      if (!Array.isArray(state.referralRedemptions)) state.referralRedemptions = [];
      if (!Array.isArray(state.subscriptions)) state.subscriptions = [];

      const ref = state.referrals.find((r) => r.code === cleanCode);
      if (!ref) {
        throw new HttpError(404, 'Referral code not found');
      }
      if (ref.ownerUserId === userId) {
        throw new HttpError(400, 'You cannot redeem your own referral code');
      }
      if (state.referralRedemptions.some((red) => red.referredUserId === userId)) {
        throw new HttpError(409, 'You have already redeemed a referral code', 'Conflict');
      }

      rewardDays = ref.rewardDays || 7;
      ownerId = ref.ownerUserId;
      ref.usesCount = (ref.usesCount || 0) + 1;
      state.referralRedemptions.push({
        id: crypto.randomUUID(),
        code: cleanCode,
        referredUserId: userId,
        rewardedAt: new Date().toISOString(),
      });

      const extendUser = (uid) => {
        const now = new Date();
        const existingSub = state.subscriptions.find(
          (s) =>
            s.userId === uid &&
            (s.status === 'active' || s.status === 'grace_period' || s.status === 'canceled') &&
            Date.parse(s.currentPeriodEnd || 0) > now.getTime()
        );
        const baseStart = existingSub ? new Date(existingSub.currentPeriodEnd) : now;
        const periodEnd = new Date(baseStart.getTime() + rewardDays * 24 * 60 * 60 * 1000).toISOString();
        if (existingSub) {
          existingSub.currentPeriodEnd = periodEnd;
        } else {
          state.subscriptions.push({
            id: crypto.randomUUID(),
            userId: uid,
            planCode: 'standard_monthly',
            provider: 'system',
            status: 'active',
            currentPeriodStart: now.toISOString(),
            currentPeriodEnd: periodEnd,
          });
        }
      };

      extendUser(userId);
      extendUser(ownerId);
      return true;
    });

    await Promise.allSettled([
      createNotification({
        userId,
        category: 'billing',
        title: 'Nhận thưởng giới thiệu',
        body: `Bạn đã được cộng thêm ${rewardDays} ngày VIP từ mã giới thiệu ${cleanCode}.`,
        actionUrl: '/goi-cuoc',
      }),
      createNotification({
        userId: ownerId,
        category: 'billing',
        title: 'Bạn bè đã nhập mã giới thiệu',
        body: `Bạn vừa được cộng thêm ${rewardDays} ngày VIP thưởng.`,
        actionUrl: '/goi-cuoc',
      }),
    ]);

    return { redeemed: true, rewardDays };
  }

  let ownerUserId = null;
  let rewardDays = 7;

  await withTransaction(async (client) => {
    const refRes = await client.query(
      `SELECT code, owner_user_id, reward_days FROM movie.referral_codes WHERE code = $1 FOR UPDATE`,
      [cleanCode]
    );
    const ref = refRes.rows[0];
    if (!ref) {
      throw new HttpError(404, 'Referral code not found');
    }
    if (ref.owner_user_id === userId) {
      throw new HttpError(400, 'You cannot redeem your own referral code');
    }

    const alreadyRes = await client.query(
      `SELECT id FROM movie.referral_redemptions WHERE referred_user_id = $1`,
      [userId]
    );
    if (alreadyRes.rowCount > 0) {
      throw new HttpError(409, 'You have already redeemed a referral code', 'Conflict');
    }

    ownerUserId = ref.owner_user_id;
    rewardDays = Number(ref.reward_days) || 7;

    await client.query(`UPDATE movie.referral_codes SET uses_count = uses_count + 1 WHERE code = $1`, [
      cleanCode,
    ]);
    await client.query(
      `INSERT INTO movie.referral_redemptions (code, referred_user_id) VALUES ($1, $2)`,
      [cleanCode, userId]
    );

    const planRes = await client.query(
      `SELECT id
       FROM movie.plans
       WHERE is_active = true AND code <> 'free'
       ORDER BY CASE WHEN code = 'standard_monthly' THEN 0 ELSE 1 END, price_vnd ASC
       LIMIT 1`
    );
    const fallbackPlanId = planRes.rows[0]?.id;
    if (!fallbackPlanId) return;

    const grantDays = async (uid) => {
      const subRes = await client.query(
        `SELECT id, current_period_end
         FROM movie.user_subscriptions
         WHERE user_id = $1
           AND status IN ('active', 'grace_period', 'canceled')
           AND current_period_end > now()
         ORDER BY current_period_end DESC
         LIMIT 1
         FOR UPDATE`,
        [uid]
      );
      if (subRes.rowCount > 0) {
        await client.query(
          `UPDATE movie.user_subscriptions
           SET current_period_end = current_period_end + ($2 || ' days')::interval,
               updated_at = now()
           WHERE id = $1`,
          [subRes.rows[0].id, String(rewardDays)]
        );
      } else {
        await client.query(
          `INSERT INTO movie.user_subscriptions (
             user_id, plan_id, provider, status, current_period_start, current_period_end
           )
           VALUES ($1, $2, 'system', 'active', now(), now() + ($3 || ' days')::interval)`,
          [uid, fallbackPlanId, String(rewardDays)]
        );
      }
    };

    const orderedUserIds = userId < ownerUserId ? [userId, ownerUserId] : [ownerUserId, userId];
    for (const targetUid of orderedUserIds) {
      await grantDays(targetUid);
    }
  });

  await Promise.allSettled([
    createNotification({
      userId,
      category: 'billing',
      title: 'Nhận thưởng giới thiệu',
      body: `Bạn đã được cộng thêm ${rewardDays} ngày VIP từ mã giới thiệu ${cleanCode}.`,
      actionUrl: '/goi-cuoc',
    }),
    createNotification({
      userId: ownerUserId,
      category: 'billing',
      title: 'Bạn bè đã nhập mã giới thiệu',
      body: `Bạn vừa được cộng thêm ${rewardDays} ngày VIP thưởng.`,
      actionUrl: '/goi-cuoc',
    }),
  ]);

  return { redeemed: true, rewardDays };
}

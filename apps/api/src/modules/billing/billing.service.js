import crypto from 'node:crypto';
import path from 'node:path';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { env } from '../../config/env.js';
import { query, withTransaction } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest, supabaseRpc } from '../../database/supabase-rest.js';
import { canonicalTitleSlug } from '../../integrations/video-provider/multi-source.aggregator.js';
import { createNotification } from '../notifications/notifications.service.js';
import { writeAdminAuditLog } from '../reports/reports.service.js';
import * as googlePlayProvider from './google-play.provider.js';
import * as payosProvider from './payos.provider.js';

const PLANS_CACHE_TTL_MS = 5 * 60 * 1000;
const DEFAULT_RENTAL_PRICE_VND = 29000;
const DEFAULT_RENTAL_HOURS = 72;
const REFERRAL_ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

let plansRestCache = null;

const billingLocalStore = createJsonStore(
  () => path.join(env.dataDir, 'billing-local.json'),
  () => ({
    vouchers: [],
    redemptions: [],
    rentals: [],
    referrals: [],
    referralRedemptions: [],
    subscriptions: [],
    transactions: [],
  })
);

export function clearBillingPlansCacheForTests() {
  plansRestCache = null;
}

function mapPlanRow(row) {
  return {
    id: row.id,
    code: row.code,
    name: row.name,
    description: row.description ?? null,
    priceVnd: row.price_vnd,
    billingCycleDays: row.billing_cycle_days,
    maxConcurrentStreams: row.max_concurrent_streams,
    maxResolution: row.max_resolution,
    allowOfflineDownload: Boolean(row.allow_offline_download),
    maxOfflineDownloads: row.max_offline_downloads,
    googlePlayProductId: row.google_play_product_id ?? null,
  };
}

function generateOrderCode() {
  const timePart = Math.floor(Date.now() / 1000);
  const randPart = crypto.randomInt(100, 999);
  return Number(`${timePart}${randPart}`);
}

function toIsoTimestamp(value) {
  if (!value) return null;
  return value instanceof Date ? value.toISOString() : value;
}

function normalizeVoucherCode(rawCode) {
  return typeof rawCode === 'string' ? rawCode.trim().toUpperCase() : '';
}

function generateReferralCodeString() {
  let code = 'CINE';
  for (let i = 0; i < 6; i += 1) {
    code += REFERRAL_ALPHABET[crypto.randomInt(0, REFERRAL_ALPHABET.length)];
  }
  return code;
}

export async function fetchActivePlansFromSupabaseRest() {
  if (!env.supabaseUrl || !env.supabasePublishableKey) {
    throw new HttpError(
      503,
      'Supabase REST plans configuration is missing (SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY are required)',
      'Service Unavailable'
    );
  }

  const nowMs = Date.now();
  if (
    plansRestCache &&
    plansRestCache.baseUrl === env.supabaseUrl &&
    nowMs < plansRestCache.expiresAt
  ) {
    return plansRestCache.plans;
  }

  const endpoint = `${env.supabaseUrl}/rest/v1/plans?is_active=eq.true&order=price_vnd.asc,billing_cycle_days.asc`;
  let response;
  try {
    response = await fetch(endpoint, {
      method: 'GET',
      headers: {
        apikey: env.supabasePublishableKey,
        Authorization: `Bearer ${env.supabasePublishableKey}`,
        'Accept-Profile': 'movie',
        Accept: 'application/json',
      },
      signal: AbortSignal.timeout(10000),
    });
  } catch (err) {
    throw new HttpError(
      503,
      `Unable to reach Supabase REST plans endpoint: ${err?.message || 'network error'}`,
      'Service Unavailable'
    );
  }

  const rawText = await response.text();
  let parsedBody = null;
  if (rawText) {
    try {
      parsedBody = JSON.parse(rawText);
    } catch {
      parsedBody = null;
    }
  }

  if (!response.ok) {
    const postgrestCode = typeof parsedBody?.code === 'string' ? parsedBody.code : '';
    const postgrestMessage =
      typeof parsedBody?.message === 'string'
        ? parsedBody.message
        : rawText || `HTTP ${response.status}`;

    if (
      postgrestCode === 'PGRST106' ||
      /schema must be one of|accept-profile/i.test(postgrestMessage)
    ) {
      throw new HttpError(
        503,
        `Supabase PostgREST schema "movie" is not exposed (${postgrestCode || response.status}): ${postgrestMessage}`,
        'Service Unavailable'
      );
    }

    throw new HttpError(
      502,
      `Failed to load plans from Supabase REST (${response.status}): ${postgrestMessage}`,
      'Bad Gateway'
    );
  }

  if (!Array.isArray(parsedBody)) {
    throw new HttpError(502, 'Invalid plans payload returned from Supabase REST', 'Bad Gateway');
  }

  const plans = parsedBody.map(mapPlanRow);
  plansRestCache = {
    baseUrl: env.supabaseUrl,
    expiresAt: Date.now() + PLANS_CACHE_TTL_MS,
    plans,
  };
  return plans;
}

export async function listActivePlans() {
  if (!env.hasDatabaseUrl) {
    return fetchActivePlansFromSupabaseRest();
  }

  const result = await query(
    `SELECT
       id, code, name, description, price_vnd, billing_cycle_days,
       max_concurrent_streams, max_resolution, allow_offline_download,
       max_offline_downloads, google_play_product_id
     FROM movie.plans
     WHERE is_active = true
     ORDER BY price_vnd ASC, billing_cycle_days ASC`
  );
  return result.rows.map(mapPlanRow);
}

export async function getUserSubscriptionStatus(userId, { accessToken = null } = {}) {
  if (!env.hasDatabaseUrl) {
    const plans = await fetchActivePlansFromSupabaseRest();
    const fallbackPlan = plans.find((item) => item.code === 'free') ?? plans[0] ?? null;
    if (!fallbackPlan) {
      throw new HttpError(503, 'No active subscription plans available', 'Service Unavailable');
    }

    if (isSupabaseRestEnabled() && accessToken) {
      const rows = await supabaseRestRequest('user_subscriptions', {
        method: 'GET',
        query: {
          user_id: `eq.${userId}`,
          status: 'in.(active,grace_period,canceled)',
          current_period_end: `gt.${new Date().toISOString()}`,
          order: 'current_period_end.desc',
          limit: '1',
        },
        accessToken,
      });
      const row = Array.isArray(rows) ? rows[0] : null;
      if (row) {
        const matchedPlan = plans.find((p) => p.id === row.plan_id || p.code === row.plan_code) ?? fallbackPlan;
        return {
          active: true,
          subscriptionId: row.id,
          provider: row.provider || 'system',
          status: row.status,
          currentPeriodEnd: toIsoTimestamp(row.current_period_end),
          plan: matchedPlan,
        };
      }
      return {
        active: false,
        subscriptionId: null,
        provider: null,
        status: null,
        currentPeriodEnd: null,
        plan: fallbackPlan,
      };
    }

    const localState = await billingLocalStore.read();
    const subs = Array.isArray(localState.subscriptions) ? localState.subscriptions : [];
    const nowMs = Date.now();
    const activeLocal = subs
      .filter(
        (s) =>
          s.userId === userId &&
          (s.status === 'active' || s.status === 'grace_period' || s.status === 'canceled') &&
          Date.parse(s.currentPeriodEnd || 0) > nowMs
      )
      .sort((a, b) => Date.parse(b.currentPeriodEnd || 0) - Date.parse(a.currentPeriodEnd || 0))[0];

    if (activeLocal) {
      const matchedPlan = plans.find((p) => p.code === activeLocal.planCode) ?? fallbackPlan;
      return {
        active: true,
        subscriptionId: activeLocal.id,
        provider: activeLocal.provider || 'system',
        status: activeLocal.status,
        currentPeriodEnd: activeLocal.currentPeriodEnd,
        plan: matchedPlan,
      };
    }

    return {
      active: false,
      subscriptionId: null,
      provider: null,
      status: null,
      currentPeriodEnd: null,
      plan: fallbackPlan,
    };
  }

  const activeResult = await query(
    `SELECT
       s.id AS subscription_id,
       s.provider,
       s.status,
       s.current_period_end,
       p.id, p.code, p.name, p.description, p.price_vnd, p.billing_cycle_days,
       p.max_concurrent_streams, p.max_resolution, p.allow_offline_download,
       p.max_offline_downloads, p.google_play_product_id
     FROM movie.user_subscriptions s
     JOIN movie.plans p ON p.id = s.plan_id
     WHERE s.user_id = $1
       AND s.status IN ('active', 'grace_period', 'canceled')
       AND s.current_period_end > now()
     ORDER BY s.current_period_end DESC
     LIMIT 1`,
    [userId]
  );

  if (activeResult.rowCount > 0) {
    const row = activeResult.rows[0];
    return {
      active: true,
      subscriptionId: row.subscription_id,
      provider: row.provider,
      status: row.status,
      currentPeriodEnd: toIsoTimestamp(row.current_period_end),
      plan: mapPlanRow(row),
    };
  }

  const freeResult = await query(
    `SELECT
       id, code, name, description, price_vnd, billing_cycle_days,
       max_concurrent_streams, max_resolution, allow_offline_download,
       max_offline_downloads, google_play_product_id
     FROM movie.plans
     WHERE code = 'free'
     LIMIT 1`
  );

  if (freeResult.rowCount === 0) {
    throw new HttpError(500, 'Default free plan is missing in database');
  }

  return {
    active: false,
    subscriptionId: null,
    provider: null,
    status: null,
    currentPeriodEnd: null,
    plan: mapPlanRow(freeResult.rows[0]),
  };
}

export async function cancelUserSubscription(userId) {
  if (!env.hasDatabaseUrl) {
    let canceledSub = null;
    await billingLocalStore.mutate((state) => {
      if (!Array.isArray(state.subscriptions)) state.subscriptions = [];
      const nowMs = Date.now();
      const target = state.subscriptions.find(
        (s) =>
          s.userId === userId &&
          (s.status === 'active' || s.status === 'grace_period') &&
          Date.parse(s.currentPeriodEnd || 0) > nowMs
      );
      if (!target) {
        throw new HttpError(404, 'No active subscription to cancel');
      }
      target.status = 'canceled';
      target.canceledAt = new Date().toISOString();
      canceledSub = { ...target };
      return target;
    });

    await createNotification({
      userId,
      category: 'billing',
      title: 'Đã hủy gia hạn gói',
      body: `Gói thành viên đã tắt tự động gia hạn và vẫn sử dụng đến hết ${String(canceledSub.currentPeriodEnd).slice(0, 10)}.`,
      actionUrl: '/goi-cuoc',
    }).catch(() => {});

    return getUserSubscriptionStatus(userId);
  }

  const updateRes = await query(
    `UPDATE movie.user_subscriptions
     SET status = 'canceled', canceled_at = now(), updated_at = now()
     WHERE id = (
       SELECT id
       FROM movie.user_subscriptions
       WHERE user_id = $1
         AND status IN ('active', 'grace_period')
         AND current_period_end > now()
       ORDER BY current_period_end DESC
       LIMIT 1
     )
     RETURNING id, current_period_end`,
    [userId]
  );

  if (updateRes.rowCount === 0) {
    throw new HttpError(404, 'No active subscription to cancel');
  }

  await createNotification({
    userId,
    category: 'billing',
    title: 'Đã hủy gia hạn gói',
    body: 'Tự động gia hạn đã được tắt. Quyền lợi của bạn vẫn còn hiệu lực đến hết chu kỳ hiện tại.',
    actionUrl: '/goi-cuoc',
  }).catch(() => {});

  return getUserSubscriptionStatus(userId);
}

function mapVoucherRow(row) {
  return {
    id: row.id,
    code: row.code,
    discountType: row.discount_type ?? row.discountType,
    discountValue: Number(row.discount_value ?? row.discountValue),
    minAmountVnd: Number(row.min_amount_vnd ?? row.minAmountVnd ?? 0),
    maxDiscountVnd:
      row.max_discount_vnd != null || row.maxDiscountVnd != null
        ? Number(row.max_discount_vnd ?? row.maxDiscountVnd)
        : null,
    maxUses:
      row.max_uses != null || row.maxUses != null
        ? Number(row.max_uses ?? row.maxUses)
        : null,
    usedCount: Number(row.used_count ?? row.usedCount ?? 0),
    applicablePlanCodes: Array.isArray(row.applicable_plan_codes ?? row.applicablePlanCodes)
      ? row.applicable_plan_codes ?? row.applicablePlanCodes
      : [],
    expiresAt: toIsoTimestamp(row.expires_at ?? row.expiresAt),
    isActive: Boolean(row.is_active ?? row.isActive),
    createdAt: toIsoTimestamp(row.created_at ?? row.createdAt),
  };
}

function evaluateVoucherDiscount(voucher, { planCode = null, baseAmountVnd }) {
  if (!voucher || !voucher.isActive) {
    throw new HttpError(404, 'Voucher is invalid or inactive');
  }
  if (voucher.expiresAt && Date.parse(voucher.expiresAt) <= Date.now()) {
    throw new HttpError(400, 'Voucher has expired');
  }
  if (voucher.maxUses !== null && voucher.usedCount >= voucher.maxUses) {
    throw new HttpError(400, 'Voucher usage limit reached');
  }
  if (
    planCode &&
    Array.isArray(voucher.applicablePlanCodes) &&
    voucher.applicablePlanCodes.length > 0 &&
    !voucher.applicablePlanCodes.includes(planCode)
  ) {
    throw new HttpError(400, 'Voucher does not apply to this plan');
  }
  if (baseAmountVnd < voucher.minAmountVnd) {
    throw new HttpError(400, `Minimum order amount for this voucher is ${voucher.minAmountVnd} VND`);
  }

  let discountVnd =
    voucher.discountType === 'percent'
      ? Math.round((baseAmountVnd * voucher.discountValue) / 100)
      : voucher.discountValue;

  if (voucher.maxDiscountVnd !== null) {
    discountVnd = Math.min(discountVnd, voucher.maxDiscountVnd);
  }
  discountVnd = Math.max(0, Math.min(discountVnd, baseAmountVnd));
  const finalAmountVnd = Math.max(0, baseAmountVnd - discountVnd);

  return {
    valid: true,
    voucherId: voucher.id,
    code: voucher.code,
    discountType: voucher.discountType,
    discountValue: voucher.discountValue,
    originalAmountVnd: baseAmountVnd,
    discountVnd,
    finalAmountVnd,
  };
}

export async function validateVoucher({
  planCode = null,
  titleSlug = null,
  baseAmountVnd = null,
  voucherCode,
  accessToken = null,
}) {
  const code = normalizeVoucherCode(voucherCode);
  if (!code) {
    throw new HttpError(400, 'voucherCode is required');
  }

  let resolvedBaseAmount =
    baseAmountVnd !== null && baseAmountVnd !== undefined && Number.isFinite(Number(baseAmountVnd))
      ? Math.max(0, Math.round(Number(baseAmountVnd)))
      : null;

  if (resolvedBaseAmount === null && planCode) {
    const plans = await listActivePlans();
    const matched = plans.find((p) => p.code === planCode.trim());
    if (!matched) {
      throw new HttpError(404, 'Subscription plan not found');
    }
    resolvedBaseAmount = matched.priceVnd;
  } else if (resolvedBaseAmount === null && titleSlug) {
    resolvedBaseAmount = DEFAULT_RENTAL_PRICE_VND;
  }

  if (resolvedBaseAmount === null) {
    throw new HttpError(400, 'planCode, titleSlug, or baseAmountVnd is required');
  }

  if (isSupabaseRestEnabled()) {
    const rpcRes = await supabaseRpc(
      'rpc_billing_validate_voucher',
      {
        p_code: code,
        p_plan_code: typeof planCode === 'string' && planCode.trim() ? planCode.trim() : null,
        p_amount_vnd: resolvedBaseAmount,
      },
      { accessToken }
    );
    return {
      valid: Boolean(rpcRes?.valid ?? true),
      voucherId: rpcRes?.voucherId ?? null,
      code: rpcRes?.code ?? code,
      discountType: rpcRes?.discountType ?? 'fixed',
      discountValue: Number(rpcRes?.discountValue ?? 0),
      originalAmountVnd: resolvedBaseAmount,
      discountVnd: Number(rpcRes?.discountVnd ?? 0),
      finalAmountVnd: Number(rpcRes?.finalAmountVnd ?? resolvedBaseAmount),
      expiresAt: rpcRes?.expiresAt ?? null,
    };
  }

  let voucher;
  if (env.hasDatabaseUrl) {
    const res = await query(`SELECT * FROM movie.vouchers WHERE code = $1 LIMIT 1`, [code]);
    if (res.rowCount === 0) {
      throw new HttpError(404, 'Voucher not found');
    }
    voucher = mapVoucherRow(res.rows[0]);
  } else {
    const state = await billingLocalStore.read();
    const raw = (Array.isArray(state.vouchers) ? state.vouchers : []).find((v) => v.code === code);
    if (!raw) {
      throw new HttpError(404, 'Voucher not found');
    }
    voucher = mapVoucherRow(raw);
  }

  return evaluateVoucherDiscount(voucher, { planCode, baseAmountVnd: resolvedBaseAmount });
}

export async function listAdminVouchers() {
  if (env.hasDatabaseUrl) {
    const res = await query(`SELECT * FROM movie.vouchers ORDER BY created_at DESC LIMIT 100`);
    return res.rows.map(mapVoucherRow);
  }
  const state = await billingLocalStore.read();
  return (Array.isArray(state.vouchers) ? state.vouchers : []).map(mapVoucherRow);
}

export async function createAdminVoucher({
  adminUserId,
  code,
  discountType = 'percent',
  discountValue,
  minAmountVnd = 0,
  maxDiscountVnd = null,
  maxUses = null,
  applicablePlanCodes = [],
  expiresAt = null,
}) {
  const cleanCode = normalizeVoucherCode(code);
  if (!/^[A-Z0-9_-]{3,32}$/.test(cleanCode)) {
    throw new HttpError(400, 'Voucher code must be 3-32 alphanumeric characters');
  }
  const cleanType = discountType === 'fixed' ? 'fixed' : 'percent';
  const cleanValue = Number.parseInt(String(discountValue), 10);
  if (!Number.isInteger(cleanValue) || cleanValue <= 0) {
    throw new HttpError(400, 'discountValue must be a positive integer');
  }
  if (cleanType === 'percent' && cleanValue > 100) {
    throw new HttpError(400, 'Percent discountValue cannot exceed 100');
  }

  const parsedMin = Math.max(0, Number.parseInt(String(minAmountVnd ?? 0), 10) || 0);
  const parsedMaxDiscount =
    maxDiscountVnd != null && Number.parseInt(String(maxDiscountVnd), 10) > 0
      ? Number.parseInt(String(maxDiscountVnd), 10)
      : null;
  const parsedMaxUses =
    maxUses != null && Number.parseInt(String(maxUses), 10) > 0
      ? Number.parseInt(String(maxUses), 10)
      : null;
  const planCodes = Array.isArray(applicablePlanCodes)
    ? applicablePlanCodes.map((c) => String(c).trim()).filter(Boolean)
    : [];
  const cleanExpires = expiresAt && Date.parse(expiresAt) ? new Date(expiresAt).toISOString() : null;

  let created;
  if (env.hasDatabaseUrl) {
    const res = await query(
      `INSERT INTO movie.vouchers (
         code, discount_type, discount_value, min_amount_vnd, max_discount_vnd,
         max_uses, applicable_plan_codes, expires_at, is_active
       )
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, true)
       RETURNING *`,
      [
        cleanCode,
        cleanType,
        cleanValue,
        parsedMin,
        parsedMaxDiscount,
        parsedMaxUses,
        planCodes,
        cleanExpires,
      ]
    );
    created = mapVoucherRow(res.rows[0]);
  } else {
    created = await billingLocalStore.mutate((state) => {
      if (!Array.isArray(state.vouchers)) state.vouchers = [];
      if (state.vouchers.some((v) => v.code === cleanCode)) {
        throw new HttpError(409, 'Voucher code already exists', 'Conflict');
      }
      const entry = {
        id: crypto.randomUUID(),
        code: cleanCode,
        discountType: cleanType,
        discountValue: cleanValue,
        minAmountVnd: parsedMin,
        maxDiscountVnd: parsedMaxDiscount,
        maxUses: parsedMaxUses,
        usedCount: 0,
        applicablePlanCodes: planCodes,
        expiresAt: cleanExpires,
        isActive: true,
        createdAt: new Date().toISOString(),
      };
      state.vouchers.unshift(entry);
      return entry;
    });
  }

  await writeAdminAuditLog({
    adminUserId,
    action: 'voucher_create',
    entityType: 'voucher',
    entityId: created.id,
    metadata: { code: created.code, discountType: created.discountType, discountValue: created.discountValue },
  });

  return created;
}

export async function toggleAdminVoucher({ adminUserId, voucherId, isActive }) {
  let updated;
  if (env.hasDatabaseUrl) {
    const res = await query(
      `UPDATE movie.vouchers
       SET is_active = $2, updated_at = now()
       WHERE id = $1
       RETURNING *`,
      [voucherId, Boolean(isActive)]
    );
    if (res.rowCount === 0) {
      throw new HttpError(404, 'Voucher not found');
    }
    updated = mapVoucherRow(res.rows[0]);
  } else {
    updated = await billingLocalStore.mutate((state) => {
      const target = (Array.isArray(state.vouchers) ? state.vouchers : []).find((v) => v.id === voucherId);
      if (!target) {
        throw new HttpError(404, 'Voucher not found');
      }
      target.isActive = Boolean(isActive);
      return mapVoucherRow(target);
    });
  }

  await writeAdminAuditLog({
    adminUserId,
    action: 'voucher_toggle',
    entityType: 'voucher',
    entityId: voucherId,
    metadata: { isActive: updated.isActive },
  });

  return updated;
}

export async function consumeVoucherUsage(
  { voucherId, userId, orderCode, discountVnd },
  { client = null } = {}
) {
  if (!voucherId) return { consumed: false };
  if (env.hasDatabaseUrl) {
    const runConsume = async (txClient) => {
      const updateRes = await txClient.query(
        `UPDATE movie.vouchers
         SET used_count = used_count + 1, updated_at = now()
         WHERE id = $1
           AND is_active = true
           AND (expires_at IS NULL OR expires_at > now())
           AND (max_uses IS NULL OR used_count < max_uses)
         RETURNING id`,
        [voucherId]
      );
      if (updateRes.rowCount === 0) {
        throw new HttpError(409, 'Voucher usage limit reached', 'Conflict');
      }
      await txClient.query(
        `INSERT INTO movie.voucher_redemptions (voucher_id, user_id, order_code, discount_vnd)
         VALUES ($1, $2, $3, $4)`,
        [voucherId, userId, orderCode, discountVnd]
      );
    };
    if (client) {
      await runConsume(client);
    } else {
      await withTransaction(runConsume);
    }
    return { consumed: true };
  }

  await billingLocalStore.mutate((state) => {
    const voucher = (Array.isArray(state.vouchers) ? state.vouchers : []).find(
      (v) => v.id === voucherId
    );
    if (
      !voucher ||
      !voucher.isActive ||
      (voucher.expiresAt && Date.parse(voucher.expiresAt) <= Date.now()) ||
      (voucher.maxUses !== null &&
        voucher.maxUses !== undefined &&
        (Number(voucher.usedCount) || 0) >= voucher.maxUses)
    ) {
      throw new HttpError(409, 'Voucher usage limit reached', 'Conflict');
    }
    voucher.usedCount = (Number(voucher.usedCount) || 0) + 1;
    if (!Array.isArray(state.redemptions)) state.redemptions = [];
    state.redemptions.push({
      id: crypto.randomUUID(),
      voucherId,
      userId,
      orderCode,
      discountVnd,
      redeemedAt: new Date().toISOString(),
    });
    return true;
  });
  return { consumed: true };
}

export async function releaseVoucherUsage(voucherId, { orderCode = null, client = null } = {}) {
  if (!voucherId) return { released: false };
  if (env.hasDatabaseUrl) {
    const runRelease = async (txClient) => {
      if (orderCode !== null && orderCode !== undefined) {
        const deleted = await txClient.query(
          `DELETE FROM movie.voucher_redemptions
           WHERE voucher_id = $1 AND order_code = $2
           RETURNING id`,
          [voucherId, orderCode]
        );
        if (deleted.rowCount === 0) {
          return { released: false };
        }
      }
      const updated = await txClient.query(
        `UPDATE movie.vouchers
         SET used_count = GREATEST(used_count - 1, 0), updated_at = now()
         WHERE id = $1
         RETURNING id, used_count`,
        [voucherId]
      );
      return {
        released: updated.rowCount > 0,
        usedCount: updated.rows[0]?.used_count ?? null,
      };
    };
    if (client) {
      return runRelease(client);
    }
    return withTransaction(runRelease);
  }

  return billingLocalStore.mutate((state) => {
    if (orderCode !== null && orderCode !== undefined) {
      if (!Array.isArray(state.redemptions)) state.redemptions = [];
      const idx = state.redemptions.findIndex(
        (r) => r.voucherId === voucherId && Number(r.orderCode) === Number(orderCode)
      );
      if (idx === -1) {
        return { released: false };
      }
      state.redemptions.splice(idx, 1);
    }
    const voucher = (Array.isArray(state.vouchers) ? state.vouchers : []).find(
      (v) => v.id === voucherId
    );
    if (!voucher) {
      return { released: false };
    }
    voucher.usedCount = Math.max(0, (Number(voucher.usedCount) || 0) - 1);
    return { released: true, usedCount: voucher.usedCount };
  });
}

export async function createPayosCheckout({
  userId,
  planCode,
  voucherCode = null,
  returnUrl,
  cancelUrl,
}) {
  if (!planCode || typeof planCode !== 'string') {
    throw new HttpError(400, 'planCode is required');
  }

  let plan;
  if (env.hasDatabaseUrl) {
    const planResult = await query(
      `SELECT id, code, name, price_vnd, billing_cycle_days
       FROM movie.plans
       WHERE code = $1 AND is_active = true`,
      [planCode.trim()]
    );
    plan = planResult.rows[0]
      ? {
          id: planResult.rows[0].id,
          code: planResult.rows[0].code,
          name: planResult.rows[0].name,
          priceVnd: planResult.rows[0].price_vnd,
          billingCycleDays: planResult.rows[0].billing_cycle_days,
        }
      : null;
  } else {
    const plans = await listActivePlans();
    plan = plans.find((p) => p.code === planCode.trim()) ?? null;
  }

  if (!plan) {
    throw new HttpError(404, 'Subscription plan not found');
  }
  if (plan.priceVnd <= 0 || plan.billingCycleDays <= 0) {
    throw new HttpError(400, 'Free plan does not require payment');
  }

  let finalAmountVnd = plan.priceVnd;
  let appliedVoucher = null;
  if (typeof voucherCode === 'string' && voucherCode.trim()) {
    appliedVoucher = await validateVoucher({
      planCode: plan.code,
      baseAmountVnd: plan.priceVnd,
      voucherCode,
    });
    finalAmountVnd = Math.max(1000, appliedVoucher.finalAmountVnd);
  }

  const orderCode = generateOrderCode();
  const idempotencyKey = crypto.randomUUID();
  const description = `Goi ${plan.code}`.slice(0, 25);

  const paymentLink = await payosProvider.createPaymentRequest({
    orderCode,
    amount: finalAmountVnd,
    description,
    returnUrl,
    cancelUrl,
    items: [
      {
        name: plan.name,
        quantity: 1,
        price: finalAmountVnd,
      },
    ],
  });

  if (env.hasDatabaseUrl) {
    const row = await withTransaction(async (client) => {
      if (appliedVoucher) {
        await consumeVoucherUsage(
          {
            voucherId: appliedVoucher.voucherId,
            userId,
            orderCode: paymentLink.orderCode,
            discountVnd: appliedVoucher.discountVnd,
          },
          { client }
        );
      }
      const insertResult = await client.query(
        `INSERT INTO movie.payment_transactions (
           user_id, plan_id, provider, order_code, provider_tx_id, idempotency_key,
           amount_vnd, currency, status, checkout_url, qr_code
         )
         VALUES ($1, $2, 'payos', $3, $4, $5, $6, 'VND', 'pending', $7, $8)
         RETURNING id, order_code, amount_vnd, checkout_url, qr_code`,
        [
          userId,
          plan.id,
          paymentLink.orderCode,
          paymentLink.paymentLinkId,
          idempotencyKey,
          paymentLink.amountVnd,
          paymentLink.checkoutUrl,
          paymentLink.qrCode,
        ]
      );
      return insertResult.rows[0];
    });
    return {
      transactionId: row.id,
      orderCode: Number(row.order_code),
      amountVnd: row.amount_vnd,
      discountVnd: appliedVoucher?.discountVnd ?? 0,
      voucherCode: appliedVoucher?.code ?? null,
      checkoutUrl: row.checkout_url,
      qrCode: row.qr_code ?? null,
    };
  }

  if (appliedVoucher) {
    await consumeVoucherUsage({
      voucherId: appliedVoucher.voucherId,
      userId,
      orderCode: paymentLink.orderCode,
      discountVnd: appliedVoucher.discountVnd,
    });
  }

  const txId = crypto.randomUUID();
  await billingLocalStore.mutate((state) => {
    if (!Array.isArray(state.transactions)) state.transactions = [];
    state.transactions.unshift({
      id: txId,
      userId,
      planCode: plan.code,
      planName: plan.name,
      billingCycleDays: plan.billingCycleDays,
      provider: 'payos',
      orderCode: paymentLink.orderCode,
      amountVnd: paymentLink.amountVnd,
      voucherId: appliedVoucher?.voucherId ?? null,
      status: 'pending',
      checkoutUrl: paymentLink.checkoutUrl,
      qrCode: paymentLink.qrCode ?? null,
      createdAt: new Date().toISOString(),
      paidAt: null,
    });
    return true;
  });

  return {
    transactionId: txId,
    orderCode: Number(paymentLink.orderCode),
    amountVnd: paymentLink.amountVnd,
    discountVnd: appliedVoucher?.discountVnd ?? 0,
    voucherCode: appliedVoucher?.code ?? null,
    checkoutUrl: paymentLink.checkoutUrl,
    qrCode: paymentLink.qrCode ?? null,
  };
}

export async function hasActiveTitleRental(userId, titleSlug, { accessToken = null } = {}) {
  if (!userId || !titleSlug) return false;
  const canonSlug = canonicalTitleSlug(titleSlug);
  if (!canonSlug) return false;

  if (isSupabaseRestEnabled() && accessToken) {
    const rows = await supabaseRestRequest('title_rentals', {
      method: 'GET',
      query: {
        user_id: `eq.${userId}`,
        status: 'eq.active',
        expires_at: `gt.${new Date().toISOString()}`,
        select: 'id,title_slug',
        limit: '100',
      },
      accessToken,
    });
    return Array.isArray(rows) && rows.some((r) => canonicalTitleSlug(r.title_slug) === canonSlug);
  }
  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT id
       FROM movie.title_rentals
       WHERE user_id = $1
         AND regexp_replace(lower(title_slug), '^(nc|vs|op):', '') = $2
         AND status = 'active'
         AND expires_at > now()
       LIMIT 1`,
      [userId, canonSlug]
    );
    return res.rowCount > 0;
  }

  const state = await billingLocalStore.read();
  const rentals = Array.isArray(state.rentals) ? state.rentals : [];
  const nowMs = Date.now();
  return rentals.some(
    (r) =>
      r.userId === userId &&
      canonicalTitleSlug(r.titleSlug) === canonSlug &&
      r.status === 'active' &&
      Date.parse(r.expiresAt || 0) > nowMs
  );
}

export async function getTitleRentalStatus({ userId = null, slug, accessToken = null }) {
  const cleanSlug = typeof slug === 'string' ? slug.trim() : '';
  if (!cleanSlug) {
    throw new HttpError(400, 'slug is required');
  }
  const canonSlug = canonicalTitleSlug(cleanSlug);

  if (!userId) {
    return {
      titleSlug: cleanSlug,
      rented: false,
      status: null,
      expiresAt: null,
      priceVnd: DEFAULT_RENTAL_PRICE_VND,
      rentalHours: DEFAULT_RENTAL_HOURS,
    };
  }

  if (isSupabaseRestEnabled() && accessToken) {
    const rows = await supabaseRestRequest('title_rentals', {
      method: 'GET',
      query: {
        user_id: `eq.${userId}`,
        status: 'eq.active',
        expires_at: `gt.${new Date().toISOString()}`,
        order: 'expires_at.desc',
        limit: '100',
      },
      accessToken,
    });
    const row = Array.isArray(rows)
      ? rows.find((r) => canonicalTitleSlug(r.title_slug) === canonSlug) || null
      : null;
    return {
      titleSlug: cleanSlug,
      rented: Boolean(row),
      status: row?.status ?? null,
      expiresAt: row ? toIsoTimestamp(row.expires_at) : null,
      priceVnd: DEFAULT_RENTAL_PRICE_VND,
      rentalHours: DEFAULT_RENTAL_HOURS,
    };
  }

  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT status, expires_at
       FROM movie.title_rentals
       WHERE user_id = $1
         AND regexp_replace(lower(title_slug), '^(nc|vs|op):', '') = $2
         AND status = 'active'
         AND expires_at > now()
       ORDER BY expires_at DESC
       LIMIT 1`,
      [userId, canonSlug]
    );
    const row = res.rows[0];
    return {
      titleSlug: cleanSlug,
      rented: Boolean(row),
      status: row?.status ?? null,
      expiresAt: row ? toIsoTimestamp(row.expires_at) : null,
      priceVnd: DEFAULT_RENTAL_PRICE_VND,
      rentalHours: DEFAULT_RENTAL_HOURS,
    };
  }

  const state = await billingLocalStore.read();
  const nowMs = Date.now();
  const active = (Array.isArray(state.rentals) ? state.rentals : []).find(
    (r) =>
      r.userId === userId &&
      canonicalTitleSlug(r.titleSlug) === canonSlug &&
      r.status === 'active' &&
      Date.parse(r.expiresAt || 0) > nowMs
  );
  return {
    titleSlug: cleanSlug,
    rented: Boolean(active),
    status: active?.status ?? null,
    expiresAt: active?.expiresAt ?? null,
    priceVnd: DEFAULT_RENTAL_PRICE_VND,
    rentalHours: DEFAULT_RENTAL_HOURS,
  };
}

export async function listMyRentals(userId, { accessToken = null } = {}) {
  if (isSupabaseRestEnabled() && accessToken) {
    const rows = await supabaseRestRequest('title_rentals', {
      method: 'GET',
      query: {
        user_id: `eq.${userId}`,
        order: 'created_at.desc',
        limit: '50',
      },
      accessToken,
    });
    return (Array.isArray(rows) ? rows : []).map((row) => ({
      id: row.id,
      titleSlug: row.title_slug,
      orderCode: row.order_code != null ? Number(row.order_code) : null,
      amountVnd: row.amount_vnd,
      rentalHours: row.rental_hours,
      status: row.status,
      expiresAt: toIsoTimestamp(row.expires_at),
      createdAt: toIsoTimestamp(row.created_at),
    }));
  }

  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT id, title_slug, order_code, amount_vnd, rental_hours, status, expires_at, created_at
       FROM movie.title_rentals
       WHERE user_id = $1
       ORDER BY created_at DESC
       LIMIT 50`,
      [userId]
    );
    return res.rows.map((row) => ({
      id: row.id,
      titleSlug: row.title_slug,
      orderCode: row.order_code != null ? Number(row.order_code) : null,
      amountVnd: row.amount_vnd,
      rentalHours: row.rental_hours,
      status: row.status,
      expiresAt: toIsoTimestamp(row.expires_at),
      createdAt: toIsoTimestamp(row.created_at),
    }));
  }

  const state = await billingLocalStore.read();
  return (Array.isArray(state.rentals) ? state.rentals : [])
    .filter((r) => r.userId === userId)
    .slice(0, 50);
}

export async function createTitleRentalCheckout({
  userId,
  slug,
  voucherCode = null,
  returnUrl,
  cancelUrl,
}) {
  const cleanSlug = typeof slug === 'string' ? slug.trim() : '';
  if (!cleanSlug) {
    throw new HttpError(400, 'slug is required');
  }

  let finalAmountVnd = DEFAULT_RENTAL_PRICE_VND;
  let appliedVoucher = null;
  if (typeof voucherCode === 'string' && voucherCode.trim()) {
    appliedVoucher = await validateVoucher({
      titleSlug: cleanSlug,
      baseAmountVnd: DEFAULT_RENTAL_PRICE_VND,
      voucherCode,
    });
    finalAmountVnd = Math.max(1000, appliedVoucher.finalAmountVnd);
  }

  const orderCode = generateOrderCode();
  const description = `Thue ${cleanSlug}`.slice(0, 25);

  const paymentLink = await payosProvider.createPaymentRequest({
    orderCode,
    amount: finalAmountVnd,
    description,
    returnUrl,
    cancelUrl,
    items: [
      {
        name: `Thue phim ${cleanSlug}`.slice(0, 60),
        quantity: 1,
        price: finalAmountVnd,
      },
    ],
  });

  if (env.hasDatabaseUrl) {
    const row = await withTransaction(async (client) => {
      if (appliedVoucher) {
        await consumeVoucherUsage(
          {
            voucherId: appliedVoucher.voucherId,
            userId,
            orderCode: paymentLink.orderCode,
            discountVnd: appliedVoucher.discountVnd,
          },
          { client }
        );
      }
      const res = await client.query(
        `INSERT INTO movie.title_rentals (
           user_id, title_slug, order_code, amount_vnd, rental_hours, status, checkout_url, qr_code
         )
         VALUES ($1, $2, $3, $4, $5, 'pending', $6, $7)
         RETURNING id, order_code, amount_vnd, rental_hours, checkout_url, qr_code`,
        [
          userId,
          cleanSlug,
          paymentLink.orderCode,
          paymentLink.amountVnd,
          DEFAULT_RENTAL_HOURS,
          paymentLink.checkoutUrl,
          paymentLink.qrCode,
        ]
      );
      return res.rows[0];
    });
    return {
      transactionId: row.id,
      orderCode: Number(row.order_code),
      amountVnd: row.amount_vnd,
      rentalHours: row.rental_hours,
      discountVnd: appliedVoucher?.discountVnd ?? 0,
      voucherCode: appliedVoucher?.code ?? null,
      checkoutUrl: row.checkout_url,
      qrCode: row.qr_code ?? null,
    };
  }

  if (appliedVoucher) {
    await consumeVoucherUsage({
      voucherId: appliedVoucher.voucherId,
      userId,
      orderCode: paymentLink.orderCode,
      discountVnd: appliedVoucher.discountVnd,
    });
  }

  const rentalId = crypto.randomUUID();
  await billingLocalStore.mutate((state) => {
    if (!Array.isArray(state.rentals)) state.rentals = [];
    state.rentals.unshift({
      id: rentalId,
      userId,
      titleSlug: cleanSlug,
      orderCode: paymentLink.orderCode,
      amountVnd: paymentLink.amountVnd,
      voucherId: appliedVoucher?.voucherId ?? null,
      rentalHours: DEFAULT_RENTAL_HOURS,
      status: 'pending',
      checkoutUrl: paymentLink.checkoutUrl,
      qrCode: paymentLink.qrCode ?? null,
      expiresAt: null,
      createdAt: new Date().toISOString(),
    });
    return true;
  });

  return {
    transactionId: rentalId,
    orderCode: Number(paymentLink.orderCode),
    amountVnd: paymentLink.amountVnd,
    rentalHours: DEFAULT_RENTAL_HOURS,
    discountVnd: appliedVoucher?.discountVnd ?? 0,
    voucherCode: appliedVoucher?.code ?? null,
    checkoutUrl: paymentLink.checkoutUrl,
    qrCode: paymentLink.qrCode ?? null,
  };
}

function classifyPayosWebhookOutcome(payload, data) {
  const rawStatus = String(data?.status || payload?.status || '').trim().toLowerCase();
  const isExplicitFailure =
    rawStatus === 'failed' ||
    rawStatus === 'cancelled' ||
    rawStatus === 'canceled' ||
    rawStatus === 'expired';
  if (payload.success === true && data.code === '00' && !isExplicitFailure) {
    return { isPaid: true, failureStatus: null };
  }
  if (rawStatus === 'cancelled' || rawStatus === 'canceled') {
    return { isPaid: false, failureStatus: 'canceled' };
  }
  if (rawStatus === 'expired') {
    return { isPaid: false, failureStatus: 'expired' };
  }
  return { isPaid: false, failureStatus: 'failed' };
}

export async function processPayosWebhook(payload) {
  if (!payosProvider.verifyWebhookSignature(payload)) {
    throw new HttpError(401, 'Invalid PayOS webhook signature', 'Unauthorized');
  }

  const data = payload.data;
  const orderCode = Number(data.orderCode);
  if (!Number.isInteger(orderCode) || orderCode <= 0) {
    throw new HttpError(400, 'Invalid PayOS webhook orderCode');
  }

  const { isPaid, failureStatus } = classifyPayosWebhookOutcome(payload, data);
  const pgTxFailureStatus = failureStatus === 'canceled' ? 'canceled' : 'failed';
  const pgRentalFailureStatus = failureStatus === 'expired' ? 'expired' : 'canceled';

  if (!env.hasDatabaseUrl) {
    let paidUserId = null;
    let paidTitle = null;
    let voucherToRelease = null;

    await billingLocalStore.mutate((state) => {
      if (!Array.isArray(state.transactions)) state.transactions = [];
      if (!Array.isArray(state.subscriptions)) state.subscriptions = [];
      if (!Array.isArray(state.rentals)) state.rentals = [];
      if (!Array.isArray(state.redemptions)) state.redemptions = [];

      const findReservedVoucher = (record) => {
        const redemption = state.redemptions.find((r) => Number(r.orderCode) === orderCode);
        const voucherId = redemption?.voucherId || record?.voucherId || null;
        return voucherId ? { voucherId, hasRedemption: Boolean(redemption) } : null;
      };

      const tx = state.transactions.find((t) => Number(t.orderCode) === orderCode);
      if (tx && tx.status !== 'paid') {
        if (!isPaid) {
          if (tx.status === 'pending') {
            tx.status = failureStatus;
            voucherToRelease = findReservedVoucher(tx);
          }
          return true;
        }
        if (Number(data.amount) !== tx.amountVnd) {
          throw new HttpError(400, 'PayOS webhook amount mismatch');
        }
        const now = new Date();
        const cycleDays = Math.max(1, Number(tx.billingCycleDays) || 30);
        const existingSub = state.subscriptions.find(
          (s) =>
            s.userId === tx.userId &&
            (s.status === 'active' || s.status === 'grace_period') &&
            Date.parse(s.currentPeriodEnd || 0) > now.getTime()
        );
        const baseStart = existingSub ? new Date(existingSub.currentPeriodEnd) : now;
        const periodEnd = new Date(baseStart.getTime() + cycleDays * 24 * 60 * 60 * 1000).toISOString();
        if (existingSub) {
          existingSub.planCode = tx.planCode;
          existingSub.provider = 'payos';
          existingSub.status = 'active';
          existingSub.currentPeriodEnd = periodEnd;
        } else {
          state.subscriptions.push({
            id: crypto.randomUUID(),
            userId: tx.userId,
            planCode: tx.planCode,
            provider: 'payos',
            status: 'active',
            currentPeriodStart: now.toISOString(),
            currentPeriodEnd: periodEnd,
          });
        }
        tx.status = 'paid';
        tx.paidAt = now.toISOString();
        paidUserId = tx.userId;
        paidTitle = `Gói ${tx.planName}`;
        return true;
      }

      const rental = state.rentals.find((r) => Number(r.orderCode) === orderCode);
      if (rental && rental.status === 'pending') {
        if (!isPaid) {
          rental.status = pgRentalFailureStatus;
          voucherToRelease = findReservedVoucher(rental);
          return true;
        }
        if (Number(data.amount) !== rental.amountVnd) {
          throw new HttpError(400, 'PayOS webhook amount mismatch');
        }
        const expiresAt = new Date(Date.now() + rental.rentalHours * 3600 * 1000).toISOString();
        rental.status = 'active';
        rental.expiresAt = expiresAt;
        paidUserId = rental.userId;
        paidTitle = `Thuê phim ${rental.titleSlug}`;
      }
      return true;
    });

    if (voucherToRelease) {
      await releaseVoucherUsage(voucherToRelease.voucherId, {
        orderCode: voucherToRelease.hasRedemption ? orderCode : null,
      });
    }

    if (paidUserId && paidTitle) {
      await createNotification({
        userId: paidUserId,
        category: 'billing',
        title: 'Thanh toán thành công',
        body: `${paidTitle} đã được kích hoạt.`,
        actionUrl: '/goi-cuoc',
      }).catch(() => {});
    }
    return { received: true };
  }

  let notifyUserId = null;
  let notifyBody = null;

  await withTransaction(async (client) => {
    const releaseOrderVouchers = async () => {
      const redemptions = await client.query(
        `SELECT voucher_id
         FROM movie.voucher_redemptions
         WHERE order_code = $1`,
        [orderCode]
      );
      for (const row of redemptions.rows) {
        await releaseVoucherUsage(row.voucher_id, { orderCode, client });
      }
    };

    const txResult = await client.query(
      `SELECT
         pt.id,
         pt.user_id,
         pt.plan_id,
         pt.amount_vnd,
         pt.status,
         p.billing_cycle_days,
         p.name AS plan_name
       FROM movie.payment_transactions pt
       JOIN movie.plans p ON p.id = pt.plan_id
       WHERE pt.order_code = $1
       FOR UPDATE`,
      [orderCode]
    );

    const tx = txResult.rows[0];
    if (tx) {
      if (tx.status === 'paid') {
        return;
      }

      if (!isPaid) {
        if (tx.status !== 'pending') {
          return;
        }
        await client.query(
          `UPDATE movie.payment_transactions
           SET status = $2, raw_webhook = $3::jsonb
           WHERE id = $1`,
          [tx.id, pgTxFailureStatus, JSON.stringify(payload)]
        );
        await releaseOrderVouchers();
        return;
      }

      if (Number(data.amount) !== tx.amount_vnd) {
        throw new HttpError(400, 'PayOS webhook amount mismatch');
      }

      const activeSubResult = await client.query(
        `SELECT id, current_period_end
         FROM movie.user_subscriptions
         WHERE user_id = $1
           AND status IN ('active', 'grace_period')
           AND current_period_end > now()
         ORDER BY current_period_end DESC
         LIMIT 1
         FOR UPDATE`,
        [tx.user_id]
      );

      const cycleDays = Math.max(1, Number(tx.billing_cycle_days) || 30);
      const now = new Date();
      const baseStart =
        activeSubResult.rowCount > 0 && new Date(activeSubResult.rows[0].current_period_end) > now
          ? new Date(activeSubResult.rows[0].current_period_end)
          : now;
      const periodEnd = new Date(baseStart.getTime() + cycleDays * 24 * 60 * 60 * 1000);

      let subscriptionId;
      if (activeSubResult.rowCount > 0) {
        const updatedSub = await client.query(
          `UPDATE movie.user_subscriptions
           SET plan_id = $2,
               provider = 'payos',
               provider_subscription_id = $3,
               status = 'active',
               current_period_end = $4
           WHERE id = $1
           RETURNING id`,
          [
            activeSubResult.rows[0].id,
            tx.plan_id,
            data.reference || String(orderCode),
            periodEnd.toISOString(),
          ]
        );
        subscriptionId = updatedSub.rows[0].id;
      } else {
        const insertedSub = await client.query(
          `INSERT INTO movie.user_subscriptions (
             user_id, plan_id, provider, provider_subscription_id, status,
             current_period_start, current_period_end
           )
           VALUES ($1, $2, 'payos', $3, 'active', $4, $5)
           RETURNING id`,
          [
            tx.user_id,
            tx.plan_id,
            data.reference || String(orderCode),
            now.toISOString(),
            periodEnd.toISOString(),
          ]
        );
        subscriptionId = insertedSub.rows[0].id;
      }

      await client.query(
        `UPDATE movie.payment_transactions
         SET status = 'paid',
             subscription_id = $2,
             provider_tx_id = COALESCE($3, provider_tx_id),
             raw_webhook = $4::jsonb,
             paid_at = now()
         WHERE id = $1`,
        [tx.id, subscriptionId, data.reference || null, JSON.stringify(payload)]
      );
      notifyUserId = tx.user_id;
      notifyBody = `Gói ${tx.plan_name} đã được kích hoạt thành công.`;
      return;
    }

    const rentalRes = await client.query(
      `SELECT id, user_id, title_slug, amount_vnd, rental_hours, status
       FROM movie.title_rentals
       WHERE order_code = $1
       FOR UPDATE`,
      [orderCode]
    );
    const rental = rentalRes.rows[0];
    if (!rental || rental.status === 'active') {
      return;
    }

    if (!isPaid) {
      if (rental.status !== 'pending') {
        return;
      }
      await client.query(
        `UPDATE movie.title_rentals SET status = $2, updated_at = now() WHERE id = $1`,
        [rental.id, pgRentalFailureStatus]
      );
      await releaseOrderVouchers();
      return;
    }

    if (Number(data.amount) !== rental.amount_vnd) {
      throw new HttpError(400, 'PayOS webhook amount mismatch');
    }

    await client.query(
      `UPDATE movie.title_rentals
       SET status = 'active',
           expires_at = now() + ($2 || ' hours')::interval,
           updated_at = now()
       WHERE id = $1`,
      [rental.id, String(rental.rental_hours)]
    );
    notifyUserId = rental.user_id;
    notifyBody = `Phim thuê đã sẵn sàng xem trong ${rental.rental_hours} giờ.`;
  });

  if (notifyUserId && notifyBody) {
    await createNotification({
      userId: notifyUserId,
      category: 'billing',
      title: 'Thanh toán thành công',
      body: notifyBody,
      actionUrl: '/goi-cuoc',
    }).catch(() => {});
  }

  return { received: true };
}

export async function verifyGooglePlayPurchase({ userId, planCode, purchaseToken, productId }) {
  if (!planCode || !purchaseToken || !productId) {
    throw new HttpError(400, 'planCode, purchaseToken, and productId are required');
  }

  const planResult = await query(
    `SELECT id, code, price_vnd, google_play_product_id
     FROM movie.plans
     WHERE code = $1 AND is_active = true`,
    [planCode.trim()]
  );

  const plan = planResult.rows[0];
  if (!plan) {
    throw new HttpError(404, 'Subscription plan not found');
  }
  if (plan.google_play_product_id && plan.google_play_product_id !== productId) {
    throw new HttpError(400, 'productId does not match the selected plan');
  }

  const verification = await googlePlayProvider.verifySubscriptionPurchase({
    productId,
    purchaseToken,
  });

  const idempotencyKey = `google_play:${purchaseToken}`;

  await withTransaction(async (client) => {
    const existingTx = await client.query(
      `SELECT id, user_id
       FROM movie.payment_transactions
       WHERE idempotency_key = $1
       FOR UPDATE`,
      [idempotencyKey]
    );

    if (existingTx.rowCount > 0 && existingTx.rows[0].user_id !== userId) {
      throw new HttpError(409, 'Purchase token already claimed by another account', 'Conflict');
    }

    const existingSub = await client.query(
      `SELECT id
       FROM movie.user_subscriptions
       WHERE user_id = $1
         AND provider = 'google_play'
         AND provider_subscription_id = $2
       FOR UPDATE`,
      [userId, purchaseToken]
    );

    let subscriptionId;
    if (existingSub.rowCount > 0) {
      const updated = await client.query(
        `UPDATE movie.user_subscriptions
         SET plan_id = $2,
             status = $3,
             current_period_end = $4
         WHERE id = $1
         RETURNING id`,
        [
          existingSub.rows[0].id,
          plan.id,
          verification.status,
          verification.currentPeriodEnd.toISOString(),
        ]
      );
      subscriptionId = updated.rows[0].id;
    } else {
      const inserted = await client.query(
        `INSERT INTO movie.user_subscriptions (
           user_id, plan_id, provider, provider_subscription_id, status,
           current_period_start, current_period_end
         )
         VALUES ($1, $2, 'google_play', $3, $4, $5, $6)
         RETURNING id`,
        [
          userId,
          plan.id,
          purchaseToken,
          verification.status,
          verification.currentPeriodStart.toISOString(),
          verification.currentPeriodEnd.toISOString(),
        ]
      );
      subscriptionId = inserted.rows[0].id;
    }

    if (existingTx.rowCount === 0) {
      await client.query(
        `INSERT INTO movie.payment_transactions (
           user_id, plan_id, subscription_id, provider, provider_tx_id,
           idempotency_key, amount_vnd, currency, status, paid_at
         )
         VALUES ($1, $2, $3, 'google_play', $4, $5, $6, 'VND', 'paid', now())`,
        [
          userId,
          plan.id,
          subscriptionId,
          verification.latestOrderId,
          idempotencyKey,
          plan.price_vnd,
        ]
      );
    }
  });

  return getUserSubscriptionStatus(userId);
}

export async function getPayosOrderStatus({ userId, orderCode }) {
  const rawOrderCode = typeof orderCode === 'string' ? orderCode.trim() : orderCode;
  const parsedOrderCode =
    typeof rawOrderCode === 'number'
      ? rawOrderCode
      : /^\d+$/.test(String(rawOrderCode ?? ''))
        ? Number(rawOrderCode)
        : NaN;

  if (!Number.isSafeInteger(parsedOrderCode) || parsedOrderCode <= 0) {
    throw new HttpError(400, 'orderCode must be a positive integer');
  }

  if (!env.hasDatabaseUrl) {
    const state = await billingLocalStore.read();
    const tx = (Array.isArray(state.transactions) ? state.transactions : []).find(
      (t) => t.userId === userId && Number(t.orderCode) === parsedOrderCode
    );
    if (tx) {
      return {
        orderCode: Number(tx.orderCode),
        status: tx.status,
        amountVnd: tx.amountVnd,
        paidAt: tx.paidAt ?? null,
      };
    }
    const rental = (Array.isArray(state.rentals) ? state.rentals : []).find(
      (r) => r.userId === userId && Number(r.orderCode) === parsedOrderCode
    );
    if (rental) {
      return {
        orderCode: Number(rental.orderCode),
        status: rental.status === 'active' ? 'paid' : rental.status,
        amountVnd: rental.amountVnd,
        paidAt: rental.status === 'active' ? rental.createdAt : null,
      };
    }
    throw new HttpError(404, 'Order not found');
  }

  const result = await query(
    `SELECT order_code, status, amount_vnd, paid_at
     FROM movie.payment_transactions
     WHERE user_id = $1 AND order_code = $2
     LIMIT 1`,
    [userId, parsedOrderCode]
  );

  if (result.rowCount > 0) {
    const row = result.rows[0];
    return {
      orderCode: Number(row.order_code),
      status: row.status,
      amountVnd: row.amount_vnd,
      paidAt: toIsoTimestamp(row.paid_at),
    };
  }

  const rentalResult = await query(
    `SELECT order_code, status, amount_vnd, updated_at
     FROM movie.title_rentals
     WHERE user_id = $1 AND order_code = $2
     LIMIT 1`,
    [userId, parsedOrderCode]
  );
  if (rentalResult.rowCount === 0) {
    throw new HttpError(404, 'Order not found');
  }
  const rentalRow = rentalResult.rows[0];
  return {
    orderCode: Number(rentalRow.order_code),
    status: rentalRow.status === 'active' ? 'paid' : rentalRow.status,
    amountVnd: rentalRow.amount_vnd,
    paidAt: rentalRow.status === 'active' ? toIsoTimestamp(rentalRow.updated_at) : null,
  };
}

export async function listUserTransactions(userId, { accessToken = null } = {}) {
  if (isSupabaseRestEnabled() && accessToken) {
    const [plans, rows] = await Promise.all([
      fetchActivePlansFromSupabaseRest().catch(() => []),
      supabaseRestRequest('payment_transactions', {
        method: 'GET',
        query: {
          user_id: `eq.${userId}`,
          order: 'created_at.desc',
          limit: '50',
        },
        accessToken,
      }),
    ]);
    const plansById = new Map(plans.map((p) => [p.id, p]));
    return (Array.isArray(rows) ? rows : []).map((row) => {
      const plan = plansById.get(row.plan_id);
      return {
        id: row.id,
        orderCode: row.order_code != null ? Number(row.order_code) : null,
        planCode: plan?.code ?? row.plan_code ?? null,
        planName: plan?.name ?? row.plan_name ?? null,
        provider: row.provider,
        amountVnd: row.amount_vnd,
        status: row.status,
        createdAt: toIsoTimestamp(row.created_at),
        paidAt: toIsoTimestamp(row.paid_at),
      };
    });
  }

  if (!env.hasDatabaseUrl) {
    const state = await billingLocalStore.read();
    return (Array.isArray(state.transactions) ? state.transactions : [])
      .filter((t) => t.userId === userId)
      .slice(0, 50)
      .map((t) => ({
        id: t.id,
        orderCode: t.orderCode ?? null,
        planCode: t.planCode,
        planName: t.planName,
        provider: t.provider,
        amountVnd: t.amountVnd,
        status: t.status,
        createdAt: t.createdAt,
        paidAt: t.paidAt ?? null,
      }));
  }

  const result = await query(
    `SELECT
       pt.id,
       pt.order_code,
       p.code AS plan_code,
       p.name AS plan_name,
       pt.provider,
       pt.amount_vnd,
       pt.status,
       pt.created_at,
       pt.paid_at
     FROM movie.payment_transactions pt
     JOIN movie.plans p ON p.id = pt.plan_id
     WHERE pt.user_id = $1
     ORDER BY pt.created_at DESC
     LIMIT 50`,
    [userId]
  );

  return result.rows.map((row) => ({
    id: row.id,
    orderCode:
      row.order_code !== null && row.order_code !== undefined ? Number(row.order_code) : null,
    planCode: row.plan_code,
    planName: row.plan_name,
    provider: row.provider,
    amountVnd: row.amount_vnd,
    status: row.status,
    createdAt: toIsoTimestamp(row.created_at),
    paidAt: toIsoTimestamp(row.paid_at),
  }));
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
       RETURNING code, reward_days, uses_count, created_at`,
      [code, userId]
    );
    const row = inserted.rows[0];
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
            (s.status === 'active' || s.status === 'grace_period') &&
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
      `SELECT id FROM movie.plans WHERE is_active = true ORDER BY price_vnd DESC LIMIT 1`
    );
    const fallbackPlanId = planRes.rows[0]?.id;
    if (!fallbackPlanId) return;

    const grantDays = async (uid) => {
      const subRes = await client.query(
        `SELECT id, current_period_end
         FROM movie.user_subscriptions
         WHERE user_id = $1 AND status IN ('active', 'grace_period') AND current_period_end > now()
         ORDER BY current_period_end DESC
         LIMIT 1
         FOR UPDATE`,
        [uid]
      );
      if (subRes.rowCount > 0) {
        await client.query(
          `UPDATE movie.user_subscriptions
           SET current_period_end = current_period_end + ($2 || ' days')::interval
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

    await grantDays(userId);
    await grantDays(ownerUserId);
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

export async function getBillingAdminCounts() {
  if (env.hasDatabaseUrl) {
    const [vouchersRes, rentalsRes] = await Promise.all([
      query(`SELECT count(*)::int AS total FROM movie.vouchers WHERE is_active = true`),
      query(`SELECT count(*)::int AS total FROM movie.title_rentals WHERE status = 'active' AND expires_at > now()`),
    ]);
    return {
      activeVouchersCount: vouchersRes.rows[0]?.total ?? 0,
      activeRentalsCount: rentalsRes.rows[0]?.total ?? 0,
    };
  }
  const state = await billingLocalStore.read();
  const nowMs = Date.now();
  return {
    activeVouchersCount: (Array.isArray(state.vouchers) ? state.vouchers : []).filter((v) => v.isActive).length,
    activeRentalsCount: (Array.isArray(state.rentals) ? state.rentals : []).filter(
      (r) => r.status === 'active' && Date.parse(r.expiresAt || 0) > nowMs
    ).length,
  };
}

export async function grantSubscriptionDays({
  userId,
  planCode = 'premium_monthly',
  days = 1,
  reason = 'coin_reward',
}) {
  if (!userId) {
    throw new HttpError(401, 'Vui lòng đăng nhập để nhận gói Premium', 'Unauthorized');
  }
  const safeDays = Math.max(1, Math.min(365, Number.parseInt(String(days), 10) || 1));

  if (!env.hasDatabaseUrl) {
    const updatedSub = await billingLocalStore.mutate((state) => {
      if (!Array.isArray(state.subscriptions)) state.subscriptions = [];
      const now = new Date();
      const existing = state.subscriptions.find(
        (s) =>
          s.userId === userId &&
          (s.status === 'active' || s.status === 'grace_period') &&
          Date.parse(s.currentPeriodEnd || 0) > now.getTime()
      );
      const baseStart = existing ? new Date(existing.currentPeriodEnd) : now;
      const periodEnd = new Date(baseStart.getTime() + safeDays * 24 * 60 * 60 * 1000).toISOString();
      if (existing) {
        existing.planCode = planCode;
        existing.currentPeriodEnd = periodEnd;
        return { ...existing };
      }
      const created = {
        id: crypto.randomUUID(),
        userId,
        planCode,
        provider: 'system',
        status: 'active',
        currentPeriodStart: now.toISOString(),
        currentPeriodEnd: periodEnd,
      };
      state.subscriptions.push(created);
      return created;
    });

    await createNotification({
      userId,
      category: 'billing',
      title: 'Nhận quyền lợi Premium',
      body: `Tài khoản đã được cộng thêm ${safeDays} ngày Premium (${reason}).`,
      actionUrl: '/goi-cuoc',
    }).catch(() => {});

    return {
      planCode: updatedSub.planCode,
      daysAdded: safeDays,
      currentPeriodEnd: updatedSub.currentPeriodEnd,
    };
  }

  let periodEndIso = null;
  let resolvedPlanCode = planCode;

  await withTransaction(async (client) => {
    const planRes = await client.query(
      `SELECT id, code FROM movie.plans
       WHERE is_active = true
       ORDER BY CASE WHEN code = $1 THEN 0 WHEN code LIKE 'premium%' THEN 1 ELSE 2 END, price_vnd DESC
       LIMIT 1`,
      [planCode]
    );
    const plan = planRes.rows[0];
    if (!plan) {
      throw new HttpError(404, 'Subscription plan not found');
    }
    resolvedPlanCode = plan.code;

    const existingRes = await client.query(
      `SELECT id, current_period_end
       FROM movie.user_subscriptions
       WHERE user_id = $1 AND status IN ('active', 'grace_period') AND current_period_end > now()
       ORDER BY current_period_end DESC
       LIMIT 1
       FOR UPDATE`,
      [userId]
    );
    if (existingRes.rowCount > 0) {
      const upd = await client.query(
        `UPDATE movie.user_subscriptions
         SET plan_id = $2,
             current_period_end = current_period_end + ($3 || ' days')::interval,
             updated_at = now()
         WHERE id = $1
         RETURNING current_period_end`,
        [existingRes.rows[0].id, plan.id, String(safeDays)]
      );
      periodEndIso = toIsoTimestamp(upd.rows[0].current_period_end);
    } else {
      const ins = await client.query(
        `INSERT INTO movie.user_subscriptions (
           user_id, plan_id, provider, status, current_period_start, current_period_end
         )
         VALUES ($1, $2, 'system', 'active', now(), now() + ($3 || ' days')::interval)
         RETURNING current_period_end`,
        [userId, plan.id, String(safeDays)]
      );
      periodEndIso = toIsoTimestamp(ins.rows[0].current_period_end);
    }
  });

  await createNotification({
    userId,
    category: 'billing',
    title: 'Nhận quyền lợi Premium',
    body: `Tài khoản đã được cộng thêm ${safeDays} ngày Premium (${reason}).`,
    actionUrl: '/goi-cuoc',
  }).catch(() => {});

  return {
    planCode: resolvedPlanCode,
    daysAdded: safeDays,
    currentPeriodEnd: periodEndIso,
  };
}

export async function createSingleUseRewardVoucher({ discountValue, userId = null }) {
  const cleanValue = Math.max(1000, Number.parseInt(String(discountValue), 10) || 20000);
  const suffix = Array.from({ length: 6 }, () =>
    REFERRAL_ALPHABET[crypto.randomInt(0, REFERRAL_ALPHABET.length)]
  ).join('');
  const code = `XU${suffix}`;
  const expiresAt = new Date(Date.now() + 30 * 24 * 60 * 60 * 1000).toISOString();

  if (env.hasDatabaseUrl) {
    const res = await query(
      `INSERT INTO movie.vouchers (
         code, discount_type, discount_value, min_amount_vnd, max_uses, applicable_plan_codes, expires_at, is_active
       )
       VALUES ($1, 'fixed', $2, 0, 1, '{}', $3, true)
       RETURNING *`,
      [code, cleanValue, expiresAt]
    );
    if (userId) {
      await createNotification({
        userId,
        category: 'billing',
        title: 'Đổi mã giảm giá thành công',
        body: `Mã ${code} trị giá ${cleanValue.toLocaleString('vi-VN')}đ đã sẵn sàng dùng tại trang Gói cước.`,
        actionUrl: '/goi-cuoc',
      }).catch(() => {});
    }
    return mapVoucherRow(res.rows[0]);
  }

  const created = await billingLocalStore.mutate((state) => {
    if (!Array.isArray(state.vouchers)) state.vouchers = [];
    const entry = {
      id: crypto.randomUUID(),
      code,
      discountType: 'fixed',
      discountValue: cleanValue,
      minAmountVnd: 0,
      maxDiscountVnd: null,
      maxUses: 1,
      usedCount: 0,
      applicablePlanCodes: [],
      expiresAt,
      isActive: true,
      createdAt: new Date().toISOString(),
    };
    state.vouchers.unshift(entry);
    return mapVoucherRow(entry);
  });

  if (userId) {
    await createNotification({
      userId,
      category: 'billing',
      title: 'Đổi mã giảm giá thành công',
      body: `Mã ${code} trị giá ${cleanValue.toLocaleString('vi-VN')}đ đã sẵn sàng dùng tại trang Gói cước.`,
      actionUrl: '/goi-cuoc',
    }).catch(() => {});
  }

  return created;
}

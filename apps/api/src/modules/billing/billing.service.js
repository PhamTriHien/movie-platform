import crypto from 'node:crypto';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query, withTransaction } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest } from '../../database/supabase-rest.js';
import { createNotification } from '../notifications/notifications.service.js';
import * as googlePlayProvider from './google-play.provider.js';
import * as payosProvider from './payos.provider.js';
import {
  billingLocalStore,
  consumeVoucherUsage,
  createAdminVoucher,
  createSingleUseRewardVoucher,
  generateOrderCode,
  listAdminVouchers,
  releaseVoucherUsage,
  setActivePlansLoader,
  toIsoTimestamp,
  toggleAdminVoucher,
  validateVoucher,
} from './vouchers.service.js';
import {
  createTitleRentalCheckout,
  getTitleRentalStatus,
  hasActiveTitleRental,
  listMyRentals,
} from './rentals.service.js';
import {
  getOrCreateReferralSummary,
  redeemReferralCode,
} from './referrals.service.js';

export {
  validateVoucher,
  listAdminVouchers,
  createAdminVoucher,
  toggleAdminVoucher,
  consumeVoucherUsage,
  releaseVoucherUsage,
  createSingleUseRewardVoucher,
  hasActiveTitleRental,
  getTitleRentalStatus,
  listMyRentals,
  createTitleRentalCheckout,
  getOrCreateReferralSummary,
  redeemReferralCode,
};

const PLANS_CACHE_TTL_MS = 5 * 60 * 1000;

let plansRestCache = null;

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

setActivePlansLoader(listActivePlans);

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

export async function cancelUserSubscription(userId, { accessToken = null } = {}) {
  if (isSupabaseRestEnabled() && accessToken) {
    const nowIso = new Date().toISOString();
    const rows = await supabaseRestRequest('user_subscriptions', {
      method: 'GET',
      query: {
        user_id: `eq.${userId}`,
        status: 'in.(active,grace_period)',
        current_period_end: `gt.${nowIso}`,
        order: 'current_period_end.desc',
        limit: '1',
      },
      accessToken,
    });
    const target = Array.isArray(rows) ? rows[0] : rows;
    if (!target?.id) {
      throw new HttpError(404, 'No active subscription to cancel');
    }
    const patched = await supabaseRestRequest('user_subscriptions', {
      method: 'PATCH',
      query: {
        id: `eq.${target.id}`,
        user_id: `eq.${userId}`,
      },
      body: {
        status: 'canceled',
        canceled_at: nowIso,
        updated_at: nowIso,
      },
      accessToken,
      prefer: 'return=representation',
    });
    const updatedRow = Array.isArray(patched) ? patched[0] : patched;
    if (!updatedRow) {
      throw new HttpError(404, 'No active subscription to cancel');
    }
    const periodEndDate = String(updatedRow.current_period_end ?? target.current_period_end ?? '').slice(0, 10);
    await createNotification({
      userId,
      category: 'billing',
      title: 'Đã hủy gia hạn gói',
      body: periodEndDate
        ? `Gói thành viên đã tắt tự động gia hạn và vẫn sử dụng đến hết ${periodEndDate}.`
        : 'Tự động gia hạn đã được tắt. Quyền lợi của bạn vẫn còn hiệu lực đến hết chu kỳ hiện tại.',
      actionUrl: '/goi-cuoc',
      accessToken,
    }).catch(() => {});

    return getUserSubscriptionStatus(userId, { accessToken });
  }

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

export async function createPayosCheckout({
  userId,
  planCode,
  voucherCode = null,
  returnUrl,
  cancelUrl,
  accessToken = null,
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
      accessToken,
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
            (s.status === 'active' || s.status === 'grace_period' || s.status === 'canceled') &&
            Date.parse(s.currentPeriodEnd || 0) > now.getTime()
        );
        const baseStart = existingSub ? new Date(existingSub.currentPeriodEnd) : now;
        const periodEnd = new Date(baseStart.getTime() + cycleDays * 24 * 60 * 60 * 1000).toISOString();
        if (existingSub) {
          existingSub.planCode = tx.planCode;
          existingSub.provider = 'payos';
          existingSub.status = 'active';
          existingSub.canceledAt = null;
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
           AND status IN ('active', 'grace_period', 'canceled')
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
               canceled_at = NULL,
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

function resolveLocalPlanRank(code, plansByCode) {
  const matched = plansByCode.get(code);
  if (matched && Number.isFinite(Number(matched.priceVnd))) {
    return Number(matched.priceVnd);
  }
  const normalized = String(code || '').trim().toLowerCase();
  if (!normalized || normalized === 'free') return 0;
  let score = 10_000;
  if (normalized.includes('premium') || normalized.includes('vip') || normalized.includes('ultra')) {
    score = 100_000;
  } else if (normalized.includes('standard')) {
    score = 50_000;
  } else if (normalized.includes('basic')) {
    score = 25_000;
  }
  if (normalized.includes('year') || normalized.includes('annual')) {
    score += 5_000;
  }
  return score;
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
    const activePlans = await listActivePlans().catch(() => []);
    const plansByCode = new Map(activePlans.map((p) => [p.code, p]));
    const updatedSub = await billingLocalStore.mutate((state) => {
      if (!Array.isArray(state.subscriptions)) state.subscriptions = [];
      const now = new Date();
      const existing = state.subscriptions.find(
        (s) =>
          s.userId === userId &&
          (s.status === 'active' || s.status === 'grace_period' || s.status === 'canceled') &&
          Date.parse(s.currentPeriodEnd || 0) > now.getTime()
      );
      const baseStart = existing ? new Date(existing.currentPeriodEnd) : now;
      const periodEnd = new Date(baseStart.getTime() + safeDays * 24 * 60 * 60 * 1000).toISOString();
      if (existing) {
        const existingRank = resolveLocalPlanRank(existing.planCode, plansByCode);
        const grantRank = resolveLocalPlanRank(planCode, plansByCode);
        if (grantRank > existingRank) {
          existing.planCode = planCode;
        }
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
      `SELECT id, code, price_vnd FROM movie.plans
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
      `SELECT s.id, s.plan_id, s.current_period_end, p.code AS plan_code, p.price_vnd AS plan_price_vnd
       FROM movie.user_subscriptions s
       JOIN movie.plans p ON p.id = s.plan_id
       WHERE s.user_id = $1
         AND s.status IN ('active', 'grace_period', 'canceled')
         AND s.current_period_end > now()
       ORDER BY s.current_period_end DESC
       LIMIT 1
       FOR UPDATE OF s`,
      [userId]
    );
    if (existingRes.rowCount > 0) {
      const existingRow = existingRes.rows[0];
      const keepExistingPlan = Number(existingRow.plan_price_vnd || 0) > Number(plan.price_vnd || 0);
      const targetPlanId = keepExistingPlan ? existingRow.plan_id : plan.id;
      resolvedPlanCode = keepExistingPlan ? existingRow.plan_code : plan.code;
      const upd = await client.query(
        `UPDATE movie.user_subscriptions
         SET plan_id = $2,
             current_period_end = current_period_end + ($3 || ' days')::interval,
             updated_at = now()
         WHERE id = $1
         RETURNING current_period_end`,
        [existingRow.id, targetPlanId, String(safeDays)]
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

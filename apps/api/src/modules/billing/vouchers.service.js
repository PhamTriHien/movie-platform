import crypto from 'node:crypto';
import path from 'node:path';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { env } from '../../config/env.js';
import { query, withTransaction } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRpc } from '../../database/supabase-rest.js';
import { createNotification } from '../notifications/notifications.service.js';
import { writeAdminAuditLog } from '../reports/reports.service.js';

export const DEFAULT_RENTAL_PRICE_VND = 29000;
export const DEFAULT_RENTAL_HOURS = 72;
export const REFERRAL_ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

export const billingLocalStore = createJsonStore(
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

let activePlansLoader = null;

export function setActivePlansLoader(loader) {
  activePlansLoader = typeof loader === 'function' ? loader : null;
}

export function generateOrderCode() {
  const timePart = Math.floor(Date.now() / 1000);
  const randPart = crypto.randomInt(10000, 99999);
  return Number(`${timePart}${randPart}`);
}

export function toIsoTimestamp(value) {
  if (!value) return null;
  return value instanceof Date ? value.toISOString() : value;
}

export function normalizeVoucherCode(rawCode) {
  return typeof rawCode === 'string' ? rawCode.trim().toUpperCase() : '';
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

async function resolvePlanPriceVnd(planCode) {
  if (activePlansLoader) {
    const plans = await activePlansLoader();
    const matched = plans.find((p) => p.code === planCode);
    return matched ? matched.priceVnd : null;
  }
  if (env.hasDatabaseUrl) {
    const res = await query(
      `SELECT price_vnd FROM movie.plans WHERE code = $1 AND is_active = true LIMIT 1`,
      [planCode]
    );
    return res.rows[0] ? res.rows[0].price_vnd : null;
  }
  return null;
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
    const priceVnd = await resolvePlanPriceVnd(planCode.trim());
    if (priceVnd === null || priceVnd === undefined) {
      throw new HttpError(404, 'Subscription plan not found');
    }
    resolvedBaseAmount = priceVnd;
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

import crypto from 'node:crypto';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { query, withTransaction } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest } from '../../database/supabase-rest.js';
import { canonicalTitleSlug } from '../../integrations/video-provider/multi-source.aggregator.js';
import * as payosProvider from './payos.provider.js';
import {
  DEFAULT_RENTAL_HOURS,
  DEFAULT_RENTAL_PRICE_VND,
  billingLocalStore,
  consumeVoucherUsage,
  generateOrderCode,
  toIsoTimestamp,
  validateVoucher,
} from './vouchers.service.js';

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
  accessToken = null,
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
      accessToken,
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

import { Router } from 'express';
import { HttpError } from '../../common/errors.js';
import { optionalAuth, requireAuth } from '../auth/supabase-auth.middleware.js';
import {
  cancelUserSubscription,
  createAdminVoucher,
  createPayosCheckout,
  createTitleRentalCheckout,
  getOrCreateReferralSummary,
  getPayosOrderStatus,
  getTitleRentalStatus,
  getUserSubscriptionStatus,
  listActivePlans,
  listAdminVouchers,
  listMyRentals,
  listUserTransactions,
  processPayosWebhook,
  redeemReferralCode,
  toggleAdminVoucher,
  validateVoucher,
  verifyGooglePlayPurchase,
} from './billing.service.js';

export const billingRouter = Router();

billingRouter.get('/plans', async (_req, res) => {
  const plans = await listActivePlans();
  res.json(plans);
});

billingRouter.get('/subscription', requireAuth, async (req, res) => {
  const status = await getUserSubscriptionStatus(req.user.id, {
    accessToken: req.accessToken ?? null,
  });
  res.json(status);
});

billingRouter.post('/subscriptions/cancel', requireAuth, async (req, res) => {
  const status = await cancelUserSubscription(req.user.id, {
    accessToken: req.accessToken ?? null,
  });
  res.json(status);
});

billingRouter.get('/transactions', requireAuth, async (req, res) => {
  const transactions = await listUserTransactions(req.user.id, {
    accessToken: req.accessToken ?? null,
  });
  res.json(transactions);
});

billingRouter.post('/vouchers/validate', optionalAuth, async (req, res) => {
  const body = req.body || {};
  const result = await validateVoucher({
    planCode: body.planCode ?? null,
    titleSlug: body.titleSlug ?? null,
    baseAmountVnd: body.baseAmountVnd ?? null,
    voucherCode: body.voucherCode,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

billingRouter.get('/admin/vouchers', requireAuth, async (req, res) => {
  if (req.user?.role !== 'admin') {
    throw new HttpError(403, 'Admin role required', 'Forbidden');
  }
  const items = await listAdminVouchers();
  res.json({ items });
});

billingRouter.post('/admin/vouchers', requireAuth, async (req, res) => {
  if (req.user?.role !== 'admin') {
    throw new HttpError(403, 'Admin role required', 'Forbidden');
  }
  const body = req.body || {};
  const created = await createAdminVoucher({
    adminUserId: req.user.id,
    code: body.code,
    discountType: body.discountType || 'percent',
    discountValue: body.discountValue,
    minAmountVnd: body.minAmountVnd ?? 0,
    maxDiscountVnd: body.maxDiscountVnd ?? null,
    maxUses: body.maxUses ?? null,
    applicablePlanCodes: body.applicablePlanCodes ?? [],
    expiresAt: body.expiresAt ?? null,
  });
  res.status(201).json(created);
});

billingRouter.patch('/admin/vouchers/:id', requireAuth, async (req, res) => {
  if (req.user?.role !== 'admin') {
    throw new HttpError(403, 'Admin role required', 'Forbidden');
  }
  const body = req.body || {};
  const updated = await toggleAdminVoucher({
    adminUserId: req.user.id,
    voucherId: req.params.id,
    isActive: body.isActive,
  });
  res.json(updated);
});

billingRouter.get('/rentals', requireAuth, async (req, res) => {
  const items = await listMyRentals(req.user.id, {
    accessToken: req.accessToken ?? null,
  });
  res.json({ items });
});

billingRouter.get('/rentals/:slug', optionalAuth, async (req, res) => {
  const status = await getTitleRentalStatus({
    userId: req.user?.id ?? null,
    slug: req.params.slug,
    accessToken: req.accessToken ?? null,
  });
  res.json(status);
});

billingRouter.post('/rentals/:slug/checkout', requireAuth, async (req, res) => {
  const body = req.body || {};
  const result = await createTitleRentalCheckout({
    userId: req.user.id,
    slug: req.params.slug,
    voucherCode: body.voucherCode ?? null,
    returnUrl: body.returnUrl,
    cancelUrl: body.cancelUrl,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

billingRouter.get('/referral', requireAuth, async (req, res) => {
  const summary = await getOrCreateReferralSummary(req.user.id, {
    accessToken: req.accessToken ?? null,
  });
  res.json(summary);
});

billingRouter.post('/referral/redeem', requireAuth, async (req, res) => {
  const body = req.body || {};
  const result = await redeemReferralCode({
    userId: req.user.id,
    code: body.code,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

billingRouter.post('/checkout/payos', requireAuth, async (req, res) => {
  const body = req.body || {};
  const result = await createPayosCheckout({
    userId: req.user.id,
    planCode: body.planCode,
    voucherCode: body.voucherCode ?? null,
    returnUrl: body.returnUrl,
    cancelUrl: body.cancelUrl,
    accessToken: req.accessToken ?? null,
  });
  res.json(result);
});

billingRouter.get('/checkout/payos/:orderCode', requireAuth, async (req, res) => {
  const result = await getPayosOrderStatus({
    userId: req.user.id,
    orderCode: req.params.orderCode,
  });
  res.json(result);
});

billingRouter.post('/webhooks/payos', async (req, res) => {
  const result = await processPayosWebhook(req.body);
  res.json(result);
});

billingRouter.post('/verify/google-play', requireAuth, async (req, res) => {
  const body = req.body || {};
  const status = await verifyGooglePlayPurchase({
    userId: req.user.id,
    planCode: body.planCode,
    purchaseToken: body.purchaseToken,
    productId: body.productId,
  });
  res.json(status);
});

import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs/promises';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { closePool } from '../../database/db.js';
import {
  cancelUserSubscription,
  clearBillingPlansCacheForTests,
  consumeVoucherUsage,
  createAdminVoucher,
  createPayosCheckout,
  createSingleUseRewardVoucher,
  createTitleRentalCheckout,
  fetchActivePlansFromSupabaseRest,
  getOrCreateReferralSummary,
  getPayosOrderStatus,
  getTitleRentalStatus,
  getUserSubscriptionStatus,
  grantSubscriptionDays,
  hasActiveTitleRental,
  listActivePlans,
  listAdminVouchers,
  listMyRentals,
  listUserTransactions,
  processPayosWebhook,
  redeemReferralCode,
  releaseVoucherUsage,
  validateVoucher,
} from './billing.service.js';
import * as referralsMod from './referrals.service.js';
import * as rentalsMod from './rentals.service.js';
import * as vouchersMod from './vouchers.service.js';
import { buildWebhookSignatureData } from './payos.provider.js';

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  });
}

test('billing.service loads and caches plans from Supabase REST when DATABASE_URL is unset', async () => {
  const originalFetch = globalThis.fetch;
  const originalHasDb = env.hasDatabaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalSupabaseUrl = env.supabaseUrl;
  const originalPublishableKey = env.supabasePublishableKey;

  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.supabaseUrl = 'https://demo-project.supabase.co';
  env.supabasePublishableKey = 'sb_publishable_test_key';
  clearBillingPlansCacheForTests();

  let fetchCalls = 0;
  globalThis.fetch = async (url, init) => {
    fetchCalls += 1;
    assert.equal(
      url,
      'https://demo-project.supabase.co/rest/v1/plans?is_active=eq.true&order=price_vnd.asc,billing_cycle_days.asc'
    );
    assert.equal(init.headers.apikey, 'sb_publishable_test_key');
    assert.equal(init.headers.Authorization, 'Bearer sb_publishable_test_key');
    assert.equal(init.headers['Accept-Profile'], 'movie');

    return jsonResponse([
      {
        id: '20000000-0000-0000-0000-000000000001',
        code: 'free',
        name: 'Miễn phí',
        description: 'Gói cơ bản',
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
        description: 'Full HD',
        price_vnd: 49000,
        billing_cycle_days: 30,
        max_concurrent_streams: 2,
        max_resolution: '1080p',
        allow_offline_download: true,
        max_offline_downloads: 5,
        google_play_product_id: 'movie_standard_monthly',
      },
    ]);
  };

  try {
    const plans = await listActivePlans();
    assert.equal(plans.length, 2);
    assert.equal(plans[0].code, 'free');
    assert.equal(plans[1].priceVnd, 49000);
    assert.equal(plans[1].allowOfflineDownload, true);
    assert.equal(fetchCalls, 1);

    const cachedPlans = await fetchActivePlansFromSupabaseRest();
    assert.equal(cachedPlans.length, 2);
    assert.equal(fetchCalls, 1);

    const status = await getUserSubscriptionStatus('11111111-1111-1111-1111-111111111111');
    assert.equal(status.active, false);
    assert.equal(status.subscriptionId, null);
    assert.equal(status.plan.code, 'free');

    clearBillingPlansCacheForTests();
    globalThis.fetch = async () =>
      jsonResponse(
        {
          code: 'PGRST106',
          message: 'The schema must be one of the following: public, graphql_public',
        },
        406
      );

    await assert.rejects(
      () => fetchActivePlansFromSupabaseRest(),
      (err) => err instanceof HttpError && err.statusCode === 503 && err.message.includes('PGRST106')
    );

    const txs = await listUserTransactions('11111111-1111-1111-1111-111111111111');
    assert.deepEqual(txs, []);

    await assert.rejects(
      () => getPayosOrderStatus({ userId: '11111111-1111-1111-1111-111111111111', orderCode: 'abc' }),
      (err) => err instanceof HttpError && err.statusCode === 400
    );

    await assert.rejects(
      () => getPayosOrderStatus({ userId: '11111111-1111-1111-1111-111111111111', orderCode: 123456 }),
      (err) => err instanceof HttpError && err.statusCode === 404
    );
  } finally {
    clearBillingPlansCacheForTests();
    globalThis.fetch = originalFetch;
    env.hasDatabaseUrl = originalHasDb;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.supabaseUrl = originalSupabaseUrl;
    env.supabasePublishableKey = originalPublishableKey;
  }
});

function buildPgMessage(typeChar, payloadBuf) {
  const len = 4 + payloadBuf.length;
  const buf = Buffer.alloc(1 + len);
  buf[0] = typeChar.charCodeAt(0);
  buf.writeInt32BE(len, 1);
  payloadBuf.copy(buf, 5);
  return buf;
}

function buildRowDescription(columns) {
  const parts = [Buffer.alloc(2)];
  parts[0].writeInt16BE(columns.length, 0);
  for (const col of columns) {
    const nameBuf = Buffer.from(`${col}\0`, 'utf8');
    const meta = Buffer.alloc(18);
    meta.writeInt32BE(0, 0);
    meta.writeInt16BE(0, 4);
    meta.writeInt32BE(25, 6);
    meta.writeInt16BE(-1, 10);
    meta.writeInt32BE(-1, 12);
    meta.writeInt16BE(0, 16);
    parts.push(nameBuf, meta);
  }
  return buildPgMessage('T', Buffer.concat(parts));
}

function buildDataRow(values) {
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
  return buildPgMessage('D', Buffer.concat(parts));
}

function startMockExtendedPgServer(onQuery) {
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
            Buffer.concat([
              buildPgMessage('R', authOk),
              buildPgMessage('Z', Buffer.from('I', 'ascii')),
            ])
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
          const frames = [];
          if (res.columns?.length) {
            frames.push(buildRowDescription(res.columns));
            for (const row of res.rows || []) frames.push(buildDataRow(row));
          }
          frames.push(
            buildPgMessage('C', Buffer.from(`${res.tag || 'OK'}\0`, 'utf8')),
            buildPgMessage('Z', Buffer.from('I', 'ascii'))
          );
          socket.write(Buffer.concat(frames));
        } else if (msgType === 'P') {
          const firstNull = body.indexOf(0);
          const secondNull = body.indexOf(0, firstNull + 1);
          pendingSql = body.subarray(firstNull + 1, secondNull).toString('utf8');
          socket.write(buildPgMessage('1', Buffer.alloc(0)));
        } else if (msgType === 'B') {
          socket.write(buildPgMessage('2', Buffer.alloc(0)));
        } else if (msgType === 'D') {
          pendingResult = onQuery(pendingSql) || { tag: 'SELECT 0' };
          if (pendingResult.columns?.length) {
            socket.write(buildRowDescription(pendingResult.columns));
          } else {
            socket.write(buildPgMessage('n', Buffer.alloc(0)));
          }
        } else if (msgType === 'E') {
          const res = pendingResult || onQuery(pendingSql) || { tag: 'SELECT 0' };
          const frames = [];
          for (const row of res.rows || []) {
            frames.push(buildDataRow(row));
          }
          frames.push(buildPgMessage('C', Buffer.from(`${res.tag || 'SELECT 0'}\0`, 'utf8')));
          socket.write(Buffer.concat(frames));
        } else if (msgType === 'S') {
          pendingResult = null;
          socket.write(buildPgMessage('Z', Buffer.from('I', 'ascii')));
        } else if (msgType === 'X') {
          socket.end();
        }
      }
    });
  });

  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => {
      resolve({ server, port: server.address().port });
    });
  });
}

test('billing.service enforces atomic voucher capacity limit and releases voucher usage on failed/cancelled PayOS webhook', async () => {
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'billing-voucher-race-'));
  const originalFetch = globalThis.fetch;
  const originalDataDir = env.dataDir;
  const originalHasDb = env.hasDatabaseUrl;
  const originalDbUrl = env.databaseUrl;
  const originalSupabaseRest = env.supabaseRestEnabled;
  const originalSupabaseUrl = env.supabaseUrl;
  const originalPublishableKey = env.supabasePublishableKey;
  const originalPayos = { ...env.payos };

  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.supabaseUrl = 'https://demo-project.supabase.co';
  env.supabasePublishableKey = 'sb_publishable_test_key';
  env.payos.clientId = 'test-client-id';
  env.payos.apiKey = 'test-api-key';
  env.payos.checksumKey = 'test-checksum-key-32-bytes-secret';
  clearBillingPlansCacheForTests();

  let nextOrderSeq = 900100;
  globalThis.fetch = async (url, init) => {
    const href = String(url);
    if (href.includes('/rest/v1/plans')) {
      return jsonResponse([
        {
          id: '20000000-0000-0000-0000-000000000002',
          code: 'standard_monthly',
          name: 'Tiêu chuẩn',
          description: 'Full HD',
          price_vnd: 49000,
          billing_cycle_days: 30,
          max_concurrent_streams: 2,
          max_resolution: '1080p',
          allow_offline_download: true,
          max_offline_downloads: 5,
          google_play_product_id: null,
        },
      ]);
    }
    if (href.includes('payos.vn/v2/payment-requests')) {
      const reqBody = JSON.parse(String(init?.body || '{}'));
      nextOrderSeq += 1;
      const orderCode = nextOrderSeq;
      return jsonResponse({
        code: '00',
        data: {
          orderCode,
          amount: reqBody.amount,
          checkoutUrl: `https://payos.test/checkout/${orderCode}`,
          qrCode: 'qr-demo',
          paymentLinkId: `plink-${orderCode}`,
        },
      });
    }
    return jsonResponse({}, 404);
  };

  const signWebhook = (data, { success = false, status } = {}) => {
    const canonical = buildWebhookSignatureData(data);
    const signature = crypto
      .createHmac('sha256', env.payos.checksumKey)
      .update(canonical)
      .digest('hex');
    return {
      code: data.code,
      success,
      ...(status ? { status } : {}),
      data,
      signature,
    };
  };

  try {
    const voucher = await createAdminVoucher({
      adminUserId: 'admin-1',
      code: 'ONCE10K',
      discountType: 'fixed',
      discountValue: 10000,
      maxUses: 1,
    });

    const [firstOutcome, secondOutcome] = await Promise.allSettled([
      createPayosCheckout({ userId: 'user-race-1', planCode: 'standard_monthly', voucherCode: 'ONCE10K' }),
      createPayosCheckout({ userId: 'user-race-2', planCode: 'standard_monthly', voucherCode: 'ONCE10K' }),
    ]);

    const fulfilled = [firstOutcome, secondOutcome].filter((r) => r.status === 'fulfilled');
    const rejected = [firstOutcome, secondOutcome].filter((r) => r.status === 'rejected');
    assert.equal(fulfilled.length, 1);
    assert.equal(rejected.length, 1);
    assert.ok(rejected[0].reason instanceof HttpError);
    assert.equal(rejected[0].reason.statusCode, 409);
    assert.equal(rejected[0].reason.message, 'Voucher usage limit reached');

    const reservedCheckout = fulfilled[0].value;
    let vouchers = await listAdminVouchers();
    assert.equal(vouchers.find((v) => v.id === voucher.id).usedCount, 1);

    // Payment webhook reports cancelled -> voucher reservation must be released
    await processPayosWebhook(
      signWebhook(
        {
          orderCode: reservedCheckout.orderCode,
          amount: reservedCheckout.amountVnd,
          code: '01',
          status: 'CANCELLED',
        },
        { success: false, status: 'CANCELLED' }
      )
    );

    vouchers = await listAdminVouchers();
    assert.equal(vouchers.find((v) => v.id === voucher.id).usedCount, 0);

    // Duplicate failure webhook must not double-decrement or go negative
    await processPayosWebhook(
      signWebhook(
        {
          orderCode: reservedCheckout.orderCode,
          amount: reservedCheckout.amountVnd,
          code: '01',
          status: 'FAILED',
        },
        { success: false, status: 'FAILED' }
      )
    );
    vouchers = await listAdminVouchers();
    assert.equal(vouchers.find((v) => v.id === voucher.id).usedCount, 0);

    // Released voucher can now be claimed again by another checkout
    const retriedCheckout = await createPayosCheckout({
      userId: 'user-race-2',
      planCode: 'standard_monthly',
      voucherCode: 'ONCE10K',
    });
    assert.equal(retriedCheckout.voucherCode, 'ONCE10K');
    vouchers = await listAdminVouchers();
    assert.equal(vouchers.find((v) => v.id === voucher.id).usedCount, 1);

    // Direct releaseVoucherUsage decrements and clamps at 0
    const directRelease = await releaseVoucherUsage(voucher.id);
    assert.equal(directRelease.released, true);
    assert.equal(directRelease.usedCount, 0);
    const floorRelease = await releaseVoucherUsage(voucher.id);
    assert.equal(floorRelease.usedCount, 0);

    // Verify Postgres SQL path executes atomic conditional UPDATE and GREATEST(used_count - 1, 0)
    const seenSql = [];
    let pgUsedCount = 0;
    const pgMaxUses = 1;
    const { server, port } = await startMockExtendedPgServer((sql) => {
      seenSql.push(sql);
      if (sql.includes('UPDATE movie.vouchers') && sql.includes('used_count < max_uses')) {
        if (pgUsedCount < pgMaxUses) {
          pgUsedCount += 1;
          return { columns: ['id'], rows: [[voucher.id]], tag: 'UPDATE 1' };
        }
        return { columns: ['id'], rows: [], tag: 'UPDATE 0' };
      }
      if (sql.includes('INSERT INTO movie.voucher_redemptions')) {
        return { tag: 'INSERT 0 1' };
      }
      if (sql.includes('UPDATE movie.vouchers') && sql.includes('GREATEST(used_count - 1, 0)')) {
        pgUsedCount = Math.max(0, pgUsedCount - 1);
        return { columns: ['id', 'used_count'], rows: [[voucher.id, String(pgUsedCount)]], tag: 'UPDATE 1' };
      }
      return { tag: 'OK' };
    });

    try {
      await closePool();
      env.databaseUrl = `postgres://test:test@127.0.0.1:${port}/test?sslmode=disable`;
      env.hasDatabaseUrl = true;

      const okConsume = await consumeVoucherUsage({
        voucherId: voucher.id,
        userId: '11111111-1111-4111-8111-111111111111',
        orderCode: 999001,
        discountVnd: 10000,
      });
      assert.equal(okConsume.consumed, true);

      await assert.rejects(
        () =>
          consumeVoucherUsage({
            voucherId: voucher.id,
            userId: '22222222-2222-4222-8222-222222222222',
            orderCode: 999002,
            discountVnd: 10000,
          }),
        (err) => err instanceof HttpError && err.statusCode === 409 && err.message === 'Voucher usage limit reached'
      );

      const pgReleased = await releaseVoucherUsage(voucher.id);
      assert.equal(pgReleased.released, true);
      assert.equal(pgUsedCount, 0);
      assert.ok(
        seenSql.some(
          (sql) =>
            sql.includes('UPDATE movie.vouchers') &&
            sql.includes('is_active = true') &&
            sql.includes('used_count < max_uses') &&
            sql.includes('RETURNING id')
        )
      );
      assert.ok(
        seenSql.some(
          (sql) =>
            sql.includes('UPDATE movie.vouchers') && sql.includes('GREATEST(used_count - 1, 0)')
        )
      );
    } finally {
      await closePool();
      await new Promise((resolve) => server.close(resolve));
    }
  } finally {
    clearBillingPlansCacheForTests();
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.hasDatabaseUrl = originalHasDb;
    env.databaseUrl = originalDbUrl;
    env.supabaseRestEnabled = originalSupabaseRest;
    env.supabaseUrl = originalSupabaseUrl;
    env.supabasePublishableKey = originalPublishableKey;
    Object.assign(env.payos, originalPayos);
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('v1.0.31 Billing split modules (vouchers, rentals, referrals) maintain facade parity and end-to-end flows', async () => {
  assert.strictEqual(validateVoucher, vouchersMod.validateVoucher);
  assert.strictEqual(createSingleUseRewardVoucher, vouchersMod.createSingleUseRewardVoucher);
  assert.strictEqual(hasActiveTitleRental, rentalsMod.hasActiveTitleRental);
  assert.strictEqual(getTitleRentalStatus, rentalsMod.getTitleRentalStatus);
  assert.strictEqual(listMyRentals, rentalsMod.listMyRentals);
  assert.strictEqual(createTitleRentalCheckout, rentalsMod.createTitleRentalCheckout);
  assert.strictEqual(getOrCreateReferralSummary, referralsMod.getOrCreateReferralSummary);
  assert.strictEqual(redeemReferralCode, referralsMod.redeemReferralCode);

  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'billing-split-e2e-'));
  const origDataDir = env.dataDir;
  const origHasDb = env.hasDatabaseUrl;
  const origSupabaseRest = env.supabaseRestEnabled;
  const origFetch = globalThis.fetch;
  const origPayos = { ...env.payos };

  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.payos.clientId = 'test-client-id';
  env.payos.apiKey = 'test-api-key';
  env.payos.checksumKey = 'test-checksum-key-32-bytes-secret';

  globalThis.fetch = async (url, init) => {
    if (String(url).includes('payos.vn/v2/payment-requests')) {
      const reqBody = JSON.parse(String(init?.body || '{}'));
      return jsonResponse({
        code: '00',
        data: {
          orderCode: reqBody.orderCode,
          amount: reqBody.amount,
          checkoutUrl: `https://payos.test/rental/${reqBody.orderCode}`,
          qrCode: 'qr-rental',
          paymentLinkId: `plink-${reqBody.orderCode}`,
        },
      });
    }
    return jsonResponse({}, 404);
  };

  try {
    const reward = await createSingleUseRewardVoucher({ discountValue: 5000, userId: 'u-reward' });
    assert.ok(reward.code.startsWith('XU'));
    const checked = await validateVoucher({ titleSlug: 'rent-film', voucherCode: reward.code });
    assert.equal(checked.discountVnd, 5000);
    assert.equal(checked.finalAmountVnd, 24000);

    const checkout = await createTitleRentalCheckout({
      userId: 'u-rent-1',
      slug: 'rent-film',
      voucherCode: reward.code,
    });
    assert.equal(checkout.amountVnd, 24000);
    const rentals = await listMyRentals('u-rent-1');
    assert.equal(rentals.length, 1);
    const statusBefore = await getTitleRentalStatus({ userId: 'u-rent-1', slug: 'rent-film' });
    assert.equal(statusBefore.rented, false);

    const refSummary = await getOrCreateReferralSummary('u-owner-1');
    assert.ok(refSummary.code.startsWith('CINE'));
    const redeemed = await redeemReferralCode({ userId: 'u-friend-1', code: refSummary.code });
    assert.equal(redeemed.redeemed, true);
    assert.equal(redeemed.rewardDays, 7);
    const updatedSummary = await getOrCreateReferralSummary('u-owner-1');
    assert.equal(updatedSummary.usesCount, 1);
  } finally {
    globalThis.fetch = origFetch;
    env.dataDir = origDataDir;
    env.hasDatabaseUrl = origHasDb;
    env.supabaseRestEnabled = origSupabaseRest;
    Object.assign(env.payos, origPayos);
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

test('v1.0.32 billing fixes: canceled-but-paid retention, grantSubscriptionDays no downgrade, REST cancel & accessToken, referral conflict/ordering, and 5-digit orderCode', async () => {
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'billing-v1032-'));
  const orig = {
    dataDir: env.dataDir,
    hasDb: env.hasDatabaseUrl,
    dbUrl: env.databaseUrl,
    rest: env.supabaseRestEnabled,
    url: env.supabaseUrl,
    key: env.supabasePublishableKey,
    fetch: globalThis.fetch,
    payos: { ...env.payos },
  };

  env.dataDir = tempDir;
  env.hasDatabaseUrl = false;
  env.supabaseRestEnabled = false;
  env.supabaseUrl = 'https://billing-v1032.supabase.test';
  env.supabasePublishableKey = 'sb_publishable_test';
  env.payos.clientId = 'cid';
  env.payos.apiKey = 'akey';
  env.payos.checksumKey = 'ckey-32-bytes-secret';
  clearBillingPlansCacheForTests();

  const planFixture = [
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
    {
      id: 'p-prem',
      code: 'premium_monthly',
      name: 'Cao cấp',
      price_vnd: 99000,
      billing_cycle_days: 30,
      max_concurrent_streams: 4,
      max_resolution: '2160p',
      allow_offline_download: true,
      max_offline_downloads: 20,
    },
  ];

  globalThis.fetch = async (url) => {
    if (String(url).includes('/rest/v1/plans')) {
      return jsonResponse(planFixture);
    }
    return jsonResponse({}, 404);
  };

  try {
    // 1. generateOrderCode produces 5-digit suffix within safe integer bounds
    const orderCode = vouchersMod.generateOrderCode();
    assert.equal(Number.isSafeInteger(orderCode), true);
    assert.ok(String(orderCode).length >= 15);

    // 2. grantSubscriptionDays preserves higher-tier plan and extends canceled-but-paid subscriptions
    const userId = 'u-tier-preserve';
    const initial = await grantSubscriptionDays({
      userId,
      planCode: 'premium_monthly',
      days: 10,
      reason: 'vip_grant',
    });
    assert.equal(initial.planCode, 'premium_monthly');

    const downgradedAttempt = await grantSubscriptionDays({
      userId,
      planCode: 'standard_monthly',
      days: 5,
      reason: 'coin_reward',
    });
    assert.equal(downgradedAttempt.planCode, 'premium_monthly');
    assert.ok(Date.parse(downgradedAttempt.currentPeriodEnd) > Date.parse(initial.currentPeriodEnd));

    // Cancel auto-renew -> still active until currentPeriodEnd, and grantSubscriptionDays extends it
    const canceledStatus = await cancelUserSubscription(userId);
    assert.equal(canceledStatus.active, true);
    assert.equal(canceledStatus.status, 'canceled');
    assert.equal(canceledStatus.plan.code, 'premium_monthly');

    const extendedCanceled = await grantSubscriptionDays({
      userId,
      planCode: 'standard_monthly',
      days: 3,
      reason: 'bonus',
    });
    assert.equal(extendedCanceled.planCode, 'premium_monthly');
    assert.ok(
      Date.parse(extendedCanceled.currentPeriodEnd) > Date.parse(downgradedAttempt.currentPeriodEnd)
    );

    // 3. cancelUserSubscription works cleanly in supabase_rest mode & validateVoucher receives accessToken
    env.supabaseRestEnabled = true;
    clearBillingPlansCacheForTests();
    let restCancelPatched = false;
    let restSubStatus = 'active';
    const voucherAuthHeaders = [];
    globalThis.fetch = async (url, init) => {
      const href = String(url);
      if (href.includes('/rest/v1/plans')) {
        return jsonResponse(planFixture);
      }
      if (href.includes('/rest/v1/user_subscriptions') && init.method === 'GET') {
        return jsonResponse([
          {
            id: 'sub-rest-1',
            user_id: 'u-rest-1',
            plan_id: 'p-prem',
            provider: 'payos',
            status: restSubStatus,
            current_period_end: new Date(Date.now() + 10 * 86400_000).toISOString(),
          },
        ]);
      }
      if (href.includes('/rest/v1/user_subscriptions') && init.method === 'PATCH') {
        restCancelPatched = true;
        restSubStatus = 'canceled';
        const body = JSON.parse(init.body);
        assert.equal(body.status, 'canceled');
        assert.equal(init.headers.Authorization, 'Bearer rest-user-jwt');
        return jsonResponse([
          {
            id: 'sub-rest-1',
            status: 'canceled',
            current_period_end: new Date(Date.now() + 10 * 86400_000).toISOString(),
          },
        ]);
      }
      if (href.includes('/rest/v1/user_notifications')) {
        return jsonResponse([{ id: 'n-1', category: 'billing', title: 'ok', body: 'ok', created_at: new Date().toISOString() }]);
      }
      if (href.includes('/rest/v1/rpc/rpc_billing_validate_voucher')) {
        voucherAuthHeaders.push(init.headers.Authorization);
        return jsonResponse({
          valid: true,
          code: 'REST10',
          discountType: 'fixed',
          discountValue: 10000,
          discountVnd: 10000,
          finalAmountVnd: 39000,
        });
      }
      if (href.includes('payos.vn/v2/payment-requests')) {
        const reqBody = JSON.parse(init.body);
        return jsonResponse({
          code: '00',
          data: {
            orderCode: reqBody.orderCode,
            amount: reqBody.amount,
            checkoutUrl: 'https://payos.test/c',
            qrCode: 'qr',
            paymentLinkId: 'plink',
          },
        });
      }
      return jsonResponse({}, 404);
    };

    const restCancelRes = await cancelUserSubscription('u-rest-1', { accessToken: 'rest-user-jwt' });
    assert.equal(restCancelPatched, true);
    assert.equal(restCancelRes.status, 'canceled');
    assert.equal(restCancelRes.active, true);

    await createPayosCheckout({
      userId: 'u-rest-1',
      planCode: 'standard_monthly',
      voucherCode: 'REST10',
      accessToken: 'jwt-checkout-sub',
    });
    await createTitleRentalCheckout({
      userId: 'u-rest-1',
      slug: 'movie-rent-rest',
      voucherCode: 'REST10',
      accessToken: 'jwt-checkout-rental',
    });
    assert.deepEqual(voucherAuthHeaders, ['Bearer jwt-checkout-sub', 'Bearer jwt-checkout-rental']);

    // 4. Postgres path: referral ON CONFLICT + sorted lock order + standard_monthly plan + zero pg DeprecationWarning
    env.supabaseRestEnabled = false;
    const pgSql = [];
    const deprecationWarnings = [];
    const onWarning = (w) => {
      if (w?.name === 'DeprecationWarning') deprecationWarnings.push(w.message);
    };
    process.on('warning', onWarning);

    const { server, port } = await startMockExtendedPgServer((sql) => {
      pgSql.push(sql);
      if (sql.includes('FROM movie.referral_codes') && sql.includes('WHERE owner_user_id')) {
        if (pgSql.some((s) => s.includes('ON CONFLICT (owner_user_id) DO NOTHING'))) {
          return {
            columns: ['code', 'reward_days', 'uses_count', 'created_at'],
            rows: [['CINECONFL1', '7', '0', '2026-12-26T00:00:00Z']],
            tag: 'SELECT 1',
          };
        }
        return { columns: ['code', 'reward_days', 'uses_count', 'created_at'], rows: [], tag: 'SELECT 0' };
      }
      if (sql.includes('INSERT INTO movie.referral_codes') && sql.includes('ON CONFLICT (owner_user_id) DO NOTHING')) {
        return { columns: ['code', 'reward_days', 'uses_count', 'created_at'], rows: [], tag: 'INSERT 0 0' };
      }
      if (sql.includes('FROM movie.referral_codes') && sql.includes('FOR UPDATE')) {
        return {
          columns: ['code', 'owner_user_id', 'reward_days'],
          rows: [['CINECONFL1', 'aaaa-owner', '7']],
          tag: 'SELECT 1',
        };
      }
      if (sql.includes('FROM movie.referral_redemptions')) {
        return { columns: ['id'], rows: [], tag: 'SELECT 0' };
      }
      if (sql.includes("CASE WHEN code = 'standard_monthly' THEN 0")) {
        return { columns: ['id'], rows: [['p-std-uuid']], tag: 'SELECT 1' };
      }
      if (sql.includes('FROM movie.plans') && sql.includes('price_vnd DESC')) {
        return {
          columns: ['id', 'code', 'price_vnd'],
          rows: [['p-std-uuid', 'standard_monthly', '49000']],
          tag: 'SELECT 1',
        };
      }
      if (sql.includes('JOIN movie.plans p ON p.id = s.plan_id') && sql.includes('FOR UPDATE OF s')) {
        return {
          columns: ['id', 'plan_id', 'current_period_end', 'plan_code', 'plan_price_vnd'],
          rows: [['sub-prem-1', 'p-prem-uuid', '2027-01-15T00:00:00Z', 'premium_monthly', '99000']],
          tag: 'SELECT 1',
        };
      }
      if (sql.includes('UPDATE movie.user_subscriptions') && sql.includes('RETURNING current_period_end')) {
        return {
          columns: ['current_period_end'],
          rows: [['2027-01-20T00:00:00Z']],
          tag: 'UPDATE 1',
        };
      }
      if (sql.includes('FROM movie.user_subscriptions') && sql.includes('FOR UPDATE')) {
        return { columns: ['id', 'current_period_end'], rows: [], tag: 'SELECT 0' };
      }
      return { tag: 'OK' };
    });

    try {
      await closePool();
      env.databaseUrl = `postgres://test:test@127.0.0.1:${port}/test?sslmode=disable&options=`;
      env.hasDatabaseUrl = true;

      const refSummary = await getOrCreateReferralSummary('aaaa-owner');
      assert.equal(refSummary.code, 'CINECONFL1');
      assert.ok(pgSql.some((s) => s.includes('SET search_path TO movie, extensions, public')));
      assert.ok(pgSql.some((s) => s.includes('ON CONFLICT (owner_user_id) DO NOTHING')));

      const redeemed = await redeemReferralCode({ userId: 'zzzz-referred', code: 'CINECONFL1' });
      assert.equal(redeemed.redeemed, true);
      assert.ok(pgSql.some((s) => s.includes("CASE WHEN code = 'standard_monthly' THEN 0")));
      assert.ok(pgSql.some((s) => s.includes("status IN ('active', 'grace_period', 'canceled')")));

      const pgGrant = await grantSubscriptionDays({
        userId: 'aaaa-owner',
        planCode: 'standard_monthly',
        days: 5,
        reason: 'coin_reward',
      });
      assert.equal(pgGrant.planCode, 'premium_monthly');
      assert.equal(deprecationWarnings.length, 0);
    } finally {
      process.off('warning', onWarning);
      await closePool();
      await new Promise((resolve) => server.close(resolve));
    }
  } finally {
    clearBillingPlansCacheForTests();
    globalThis.fetch = orig.fetch;
    env.dataDir = orig.dataDir;
    env.hasDatabaseUrl = orig.hasDb;
    env.databaseUrl = orig.dbUrl;
    env.supabaseRestEnabled = orig.rest;
    env.supabaseUrl = orig.url;
    env.supabasePublishableKey = orig.key;
    Object.assign(env.payos, orig.payos);
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});

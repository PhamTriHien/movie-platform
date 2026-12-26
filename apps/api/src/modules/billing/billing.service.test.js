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

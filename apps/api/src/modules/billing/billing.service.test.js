import assert from 'node:assert/strict';
import test from 'node:test';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import {
  clearBillingPlansCacheForTests,
  fetchActivePlansFromSupabaseRest,
  getPayosOrderStatus,
  getUserSubscriptionStatus,
  listActivePlans,
  listUserTransactions,
} from './billing.service.js';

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

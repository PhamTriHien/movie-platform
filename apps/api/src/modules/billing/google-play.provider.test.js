import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import test from 'node:test';
import { HttpError } from '../../common/errors.js';
import { env } from '../../config/env.js';
import { verifySubscriptionPurchase } from './google-play.provider.js';

function createTestServiceAccount() {
  const { privateKey } = crypto.generateKeyPairSync('rsa', {
    modulusLength: 2048,
    privateKeyEncoding: { type: 'pkcs8', format: 'pem' },
    publicKeyEncoding: { type: 'spki', format: 'pem' },
  });
  return {
    client_email: 'billing-verifier@movie-platform.iam.gserviceaccount.com',
    private_key: privateKey,
  };
}

function jsonResp(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  });
}

test('verifySubscriptionPurchase validates active and grace-period subscriptions using raw and base64 service accounts', async () => {
  const originalFetch = globalThis.fetch;
  const originalSa = env.googlePlay.serviceAccountJson;
  const originalPkg = env.googlePlay.packageName;
  const sa = createTestServiceAccount();
  const futureExpiry = new Date(Date.now() + 30 * 24 * 3600 * 1000).toISOString();
  const startTime = new Date(Date.now() - 3600 * 1000).toISOString();

  env.googlePlay.packageName = 'com.movieplatform.app';

  const seenRequests = [];
  let subscriptionState = 'SUBSCRIPTION_STATE_ACTIVE';

  globalThis.fetch = async (url, init) => {
    const urlStr = String(url);
    seenRequests.push({ url: urlStr, method: init?.method, headers: init?.headers });
    if (urlStr === 'https://oauth2.googleapis.com/token') {
      return jsonResp({ access_token: 'ya29.test-token', expires_in: 300 });
    }
    if (urlStr.includes('/purchases/subscriptionsv2/tokens/')) {
      return jsonResp({
        subscriptionState,
        startTime,
        latestOrderId: 'GPA.1234-5678-9012',
        lineItems: [{ productId: 'premium_monthly', expiryTime: futureExpiry }],
      });
    }
    return jsonResp({ error: { message: 'not found' } }, 404);
  };

  try {
    env.googlePlay.serviceAccountJson = JSON.stringify(sa);
    const active = await verifySubscriptionPurchase({
      productId: 'premium_monthly',
      purchaseToken: 'tok-active-1',
    });
    assert.equal(active.status, 'active');
    assert.equal(active.latestOrderId, 'GPA.1234-5678-9012');
    assert.equal(active.currentPeriodEnd.toISOString(), futureExpiry);
    assert.equal(
      seenRequests[1].url,
      'https://androidpublisher.googleapis.com/androidpublisher/v3/applications/com.movieplatform.app/purchases/subscriptionsv2/tokens/tok-active-1'
    );
    assert.equal(seenRequests[1].headers.authorization, 'Bearer ya29.test-token');

    env.googlePlay.serviceAccountJson = Buffer.from(JSON.stringify(sa), 'utf8').toString('base64');
    subscriptionState = 'SUBSCRIPTION_STATE_IN_GRACE_PERIOD';
    const grace = await verifySubscriptionPurchase({
      productId: 'premium_monthly',
      purchaseToken: 'tok-grace-2',
    });
    assert.equal(grace.status, 'grace_period');
  } finally {
    globalThis.fetch = originalFetch;
    env.googlePlay.serviceAccountJson = originalSa;
    env.googlePlay.packageName = originalPkg;
  }
});

test('verifySubscriptionPurchase rejects mismatched productId, expired/canceled state, OAuth errors, and invalid credentials', async () => {
  const originalFetch = globalThis.fetch;
  const originalSa = env.googlePlay.serviceAccountJson;
  const originalPkg = env.googlePlay.packageName;
  const sa = createTestServiceAccount();
  const futureExpiry = new Date(Date.now() + 86400 * 1000).toISOString();
  const pastExpiry = new Date(Date.now() - 86400 * 1000).toISOString();

  env.googlePlay.packageName = 'com.movieplatform.app';

  try {
    env.googlePlay.serviceAccountJson = 'not-valid-json-or-base64';
    await assert.rejects(
      () => verifySubscriptionPurchase({ productId: 'premium_monthly', purchaseToken: 't1' }),
      (err) => err instanceof HttpError && err.statusCode === 503
    );

    env.googlePlay.serviceAccountJson = JSON.stringify(sa);

    globalThis.fetch = async (url) => {
      if (String(url).includes('oauth2.googleapis.com')) {
        return jsonResp({ error: 'invalid_grant' }, 400);
      }
      return jsonResp({}, 500);
    };
    await assert.rejects(
      () => verifySubscriptionPurchase({ productId: 'premium_monthly', purchaseToken: 't2' }),
      (err) => err instanceof HttpError && err.statusCode === 502
    );

    globalThis.fetch = async (url) => {
      if (String(url).includes('oauth2.googleapis.com')) {
        return jsonResp({ access_token: 'ya29.ok' });
      }
      return jsonResp({
        subscriptionState: 'SUBSCRIPTION_STATE_ACTIVE',
        lineItems: [{ productId: 'other_plan', expiryTime: futureExpiry }],
      });
    };
    await assert.rejects(
      () => verifySubscriptionPurchase({ productId: 'premium_monthly', purchaseToken: 't3' }),
      (err) => err instanceof HttpError && err.statusCode === 400
    );

    globalThis.fetch = async (url) => {
      if (String(url).includes('oauth2.googleapis.com')) {
        return jsonResp({ access_token: 'ya29.ok' });
      }
      return jsonResp({
        subscriptionState: 'SUBSCRIPTION_STATE_CANCELED',
        lineItems: [{ productId: 'premium_monthly', expiryTime: futureExpiry }],
      });
    };
    await assert.rejects(
      () => verifySubscriptionPurchase({ productId: 'premium_monthly', purchaseToken: 't4' }),
      (err) => err instanceof HttpError && err.statusCode === 403
    );

    globalThis.fetch = async (url) => {
      if (String(url).includes('oauth2.googleapis.com')) {
        return jsonResp({ access_token: 'ya29.ok' });
      }
      return jsonResp({
        subscriptionState: 'SUBSCRIPTION_STATE_ACTIVE',
        lineItems: [{ productId: 'premium_monthly', expiryTime: pastExpiry }],
      });
    };
    await assert.rejects(
      () => verifySubscriptionPurchase({ productId: 'premium_monthly', purchaseToken: 't5' }),
      (err) => err instanceof HttpError && err.statusCode === 403
    );
  } finally {
    globalThis.fetch = originalFetch;
    env.googlePlay.serviceAccountJson = originalSa;
    env.googlePlay.packageName = originalPkg;
  }
});

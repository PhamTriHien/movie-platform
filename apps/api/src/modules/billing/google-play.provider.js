import { importPKCS8, SignJWT } from 'jose';
import { HttpError } from '../../common/errors.js';
import { requireGooglePlayConfig } from '../../config/env.js';

const GOOGLE_TOKEN_URL = 'https://oauth2.googleapis.com/token';
const ANDROID_PUBLISHER_SCOPE = 'https://www.googleapis.com/auth/androidpublisher';

function parseServiceAccount(raw) {
  let parsed = null;
  try {
    parsed = JSON.parse(raw);
  } catch {
    try {
      const decoded = Buffer.from(raw, 'base64').toString('utf8');
      parsed = JSON.parse(decoded);
    } catch {
      throw new HttpError(503, 'Invalid GOOGLE_PLAY_SERVICE_ACCOUNT_JSON format', 'Service Unavailable');
    }
  }

  if (!parsed?.client_email || !parsed?.private_key) {
    throw new HttpError(
      503,
      'Google Play service account JSON is missing client_email or private_key',
      'Service Unavailable'
    );
  }
  return parsed;
}

async function fetchGoogleAccessToken(serviceAccount) {
  const privateKey = await importPKCS8(serviceAccount.private_key, 'RS256');
  const assertion = await new SignJWT({ scope: ANDROID_PUBLISHER_SCOPE })
    .setProtectedHeader({ alg: 'RS256', typ: 'JWT' })
    .setIssuer(serviceAccount.client_email)
    .setSubject(serviceAccount.client_email)
    .setAudience(GOOGLE_TOKEN_URL)
    .setIssuedAt()
    .setExpirationTime('5m')
    .sign(privateKey);

  const response = await fetch(GOOGLE_TOKEN_URL, {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion,
    }),
  });

  const payload = await response.json().catch(() => null);
  if (!response.ok || !payload?.access_token) {
    throw new HttpError(502, 'Failed to obtain Google OAuth2 access token', 'Bad Gateway');
  }

  return payload.access_token;
}

export async function verifySubscriptionPurchase({ productId, purchaseToken }) {
  const { serviceAccountJson, packageName } = requireGooglePlayConfig();
  const serviceAccount = parseServiceAccount(serviceAccountJson);
  const accessToken = await fetchGoogleAccessToken(serviceAccount);

  const url =
    `https://androidpublisher.googleapis.com/androidpublisher/v3/applications/` +
    `${encodeURIComponent(packageName)}/purchases/subscriptionsv2/tokens/${encodeURIComponent(purchaseToken)}`;

  const response = await fetch(url, {
    method: 'GET',
    headers: {
      authorization: `Bearer ${accessToken}`,
      accept: 'application/json',
    },
  });

  const data = await response.json().catch(() => null);
  if (!response.ok || !data) {
    throw new HttpError(
      400,
      data?.error?.message || `Google Play verification failed (HTTP ${response.status})`
    );
  }

  const lineItems = Array.isArray(data.lineItems) ? data.lineItems : [];
  const matchedLineItem = lineItems.find((item) => item.productId === productId) || lineItems[0];
  if (!matchedLineItem || (productId && matchedLineItem.productId !== productId)) {
    throw new HttpError(400, 'Google Play purchase token does not match requested productId');
  }

  const state = data.subscriptionState;
  const isGrace = state === 'SUBSCRIPTION_STATE_IN_GRACE_PERIOD';
  const isActive = state === 'SUBSCRIPTION_STATE_ACTIVE' || isGrace;
  if (!isActive) {
    throw new HttpError(403, `Google Play subscription is not active (${state || 'unknown'})`, 'Forbidden');
  }

  const currentPeriodEnd = matchedLineItem.expiryTime
    ? new Date(matchedLineItem.expiryTime)
    : null;
  if (!currentPeriodEnd || Number.isNaN(currentPeriodEnd.getTime()) || currentPeriodEnd <= new Date()) {
    throw new HttpError(403, 'Google Play subscription has expired', 'Forbidden');
  }

  const currentPeriodStart = data.startTime ? new Date(data.startTime) : new Date();
  return {
    status: isGrace ? 'grace_period' : 'active',
    currentPeriodStart,
    currentPeriodEnd,
    latestOrderId: data.latestOrderId || null,
  };
}

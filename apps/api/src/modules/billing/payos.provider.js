import crypto from 'node:crypto';
import { HttpError } from '../../common/errors.js';
import { requirePayosConfig } from '../../config/env.js';

const PAYOS_PAYMENT_REQUESTS_URL = 'https://api-merchant.payos.vn/v2/payment-requests';

export function buildCheckoutSignature(
  { amount, cancelUrl, description, orderCode, returnUrl },
  checksumKey
) {
  const key = checksumKey ?? requirePayosConfig().checksumKey;
  const canonical =
    `amount=${amount}&cancelUrl=${cancelUrl}&description=${description}` +
    `&orderCode=${orderCode}&returnUrl=${returnUrl}`;
  return crypto.createHmac('sha256', key).update(canonical).digest('hex');
}

export function sortObjDataByKey(obj) {
  if (Array.isArray(obj)) {
    return obj.map((item) => (item && typeof item === 'object' ? sortObjDataByKey(item) : item));
  }
  if (!obj || typeof obj !== 'object') {
    return obj;
  }
  const ordered = {};
  for (const key of Object.keys(obj).sort()) {
    const val = obj[key];
    ordered[key] = val && typeof val === 'object' ? sortObjDataByKey(val) : val;
  }
  return ordered;
}

export function buildWebhookSignatureData(data) {
  const sorted = sortObjDataByKey(data || {});
  return Object.keys(sorted)
    .map((key) => {
      let value = sorted[key];
      if (value === null || value === undefined || value === 'undefined' || value === 'null') {
        value = '';
      } else if (Array.isArray(value) || typeof value === 'object') {
        value = JSON.stringify(value);
      } else {
        value = String(value);
      }
      return `${key}=${value}`;
    })
    .join('&');
}

export function verifyWebhookSignature(payload, checksumKeyOverride) {
  const checksumKey = checksumKeyOverride ?? requirePayosConfig().checksumKey;
  if (!payload || typeof payload !== 'object' || !payload.data || typeof payload.data !== 'object') {
    return false;
  }
  if (typeof payload.signature !== 'string' || !payload.signature.trim()) {
    return false;
  }

  const canonical = buildWebhookSignatureData(payload.data);
  const expectedHex = crypto.createHmac('sha256', checksumKey).update(canonical).digest('hex');
  const providedHex = payload.signature.trim().toLowerCase();

  const expectedBuf = Buffer.from(expectedHex, 'utf8');
  const providedBuf = Buffer.from(providedHex, 'utf8');
  if (expectedBuf.length !== providedBuf.length) {
    return false;
  }
  return crypto.timingSafeEqual(expectedBuf, providedBuf);
}

export async function createPaymentRequest({
  orderCode,
  amount,
  description,
  returnUrl,
  cancelUrl,
  items,
}) {
  const { clientId, apiKey, checksumKey, returnUrl: defaultReturnUrl, cancelUrl: defaultCancelUrl } =
    requirePayosConfig();

  const finalReturnUrl = returnUrl || defaultReturnUrl;
  const finalCancelUrl = cancelUrl || defaultCancelUrl;
  const signature = buildCheckoutSignature(
    {
      amount,
      cancelUrl: finalCancelUrl,
      description,
      orderCode,
      returnUrl: finalReturnUrl,
    },
    checksumKey
  );

  const requestPayload = {
    orderCode,
    amount,
    description,
    returnUrl: finalReturnUrl,
    cancelUrl: finalCancelUrl,
    signature,
  };
  if (Array.isArray(items) && items.length > 0) {
    requestPayload.items = items;
  }

  const response = await fetch(PAYOS_PAYMENT_REQUESTS_URL, {
    method: 'POST',
    headers: {
      'x-client-id': clientId,
      'x-api-key': apiKey,
      'content-type': 'application/json',
    },
    body: JSON.stringify(requestPayload),
  });

  const bodyText = await response.text();
  let parsed;
  try {
    parsed = JSON.parse(bodyText);
  } catch {
    throw new HttpError(502, 'Invalid response from PayOS', 'Bad Gateway');
  }

  if (!response.ok || parsed.code !== '00' || !parsed.data?.checkoutUrl) {
    throw new HttpError(
      502,
      parsed?.desc || `PayOS payment request failed (HTTP ${response.status})`,
      'Bad Gateway'
    );
  }

  return {
    orderCode: Number(parsed.data.orderCode ?? orderCode),
    amountVnd: Number(parsed.data.amount ?? amount),
    checkoutUrl: parsed.data.checkoutUrl,
    qrCode: parsed.data.qrCode ?? null,
    paymentLinkId: parsed.data.paymentLinkId ?? null,
  };
}

import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import test from 'node:test';
import {
  buildCheckoutSignature,
  buildWebhookSignatureData,
  verifyWebhookSignature,
} from './payos.provider.js';

const CHECKSUM_KEY = 'test-payos-checksum-key-1234567890';

test('buildCheckoutSignature produces deterministic alphabetical HMAC-SHA256', () => {
  const params = {
    amount: 49000,
    cancelUrl: 'http://localhost:3000/goi-cuoc?status=cancelled',
    description: 'Thanh toan goi Tieu chuan',
    orderCode: 1732620000123,
    returnUrl: 'http://localhost:3000/goi-cuoc?status=success',
  };

  const expectedCanonical =
    `amount=${params.amount}&cancelUrl=${params.cancelUrl}&description=${params.description}` +
    `&orderCode=${params.orderCode}&returnUrl=${params.returnUrl}`;
  const expectedSig = crypto
    .createHmac('sha256', CHECKSUM_KEY)
    .update(expectedCanonical)
    .digest('hex');

  assert.equal(buildCheckoutSignature(params, CHECKSUM_KEY), expectedSig);
});

test('verifyWebhookSignature validates deep alphabetically sorted PayOS webhook payload', () => {
  const data = {
    orderCode: 1732620000123,
    amount: 49000,
    description: 'Thanh toan goi Tieu chuan',
    accountNumber: '0123456789',
    reference: 'FT263300001',
    transactionDateTime: '2026-11-26 22:00:00',
    currency: 'VND',
    paymentLinkId: 'plink_123',
    code: '00',
    desc: 'success',
    counterAccountBankId: null,
    virtualAccountName: undefined,
    metadata: { b: 2, a: 1 },
  };

  const canonical = buildWebhookSignatureData(data);
  const signature = crypto.createHmac('sha256', CHECKSUM_KEY).update(canonical).digest('hex');

  assert.equal(verifyWebhookSignature({ code: '00', success: true, data, signature }, CHECKSUM_KEY), true);
  assert.equal(
    verifyWebhookSignature(
      { code: '00', success: true, data: { ...data, amount: 99000 }, signature },
      CHECKSUM_KEY
    ),
    false
  );
  assert.equal(
    verifyWebhookSignature({ code: '00', success: true, data, signature: '0'.repeat(64) }, CHECKSUM_KEY),
    false
  );
});

import { test, describe, before } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';

const SECRET = 'test-secret';
const PAY_URL = 'https://sandbox.example/pay';

// Independent oracle: sort keys, join as key=value&..., HMAC-SHA512.
// Written by hand (not via qs) so the test does not reuse the code under test.
const sign = (params) => {
  const signData = Object.keys(params)
    .sort()
    .map((key) => `${key}=${params[key]}`)
    .join('&');
  return crypto.createHmac('sha512', SECRET).update(signData).digest('hex');
};

let VNPayHelper;

before(async () => {
  // config/environment.js reads process.env once, at import time,
  // so the fake config must exist BEFORE the module is loaded.
  process.env.VNP_HASHSECRET = SECRET;
  process.env.VNP_TMNCODE = 'TESTCODE';
  process.env.VNP_URL = PAY_URL;
  process.env.VNP_RETURNURL = 'https://api.example/return';
  ({ default: VNPayHelper } = await import('../config/vnpay.js'));
});

describe('VNPayHelper.buildPaymentUrl', () => {
  test('signs the sorted parameter string with HMAC-SHA512', () => {
    const url = VNPayHelper.buildPaymentUrl(50000, 'abc123');

    assert.ok(url.startsWith(`${PAY_URL}?`));
    const [signData, hash] = url.slice(PAY_URL.length + 1).split('&vnp_SecureHash=');
    const expected = crypto.createHmac('sha512', SECRET).update(signData).digest('hex');
    assert.equal(hash, expected);

    const keys = signData.split('&').map((pair) => pair.split('=')[0]);
    assert.deepEqual(keys, [...keys].sort(), 'parameters must be sorted before signing');
  });

  test('sends the amount in the smallest unit (x100) and the payment id as TxnRef', () => {
    const url = VNPayHelper.buildPaymentUrl(50000, 'abc123');
    assert.match(url, /[?&]vnp_Amount=5000000&/);
    assert.match(url, /[?&]vnp_TxnRef=abc123&/);
    assert.match(url, /[?&]vnp_TmnCode=TESTCODE&/);
  });
});

describe('VNPayHelper.verifySignature', () => {
  const params = {
    vnp_Amount: '5000000',
    vnp_ResponseCode: '00',
    vnp_TmnCode: 'TESTCODE',
    vnp_TransactionNo: '14123456',
    vnp_TxnRef: 'abc123',
  };

  // verifySignature deletes vnp_SecureHash from the object it receives,
  // so every call gets a fresh copy.
  test('accepts a callback signed with the shared secret', () => {
    assert.equal(VNPayHelper.verifySignature({ ...params, vnp_SecureHash: sign(params) }), true);
  });

  test('ignores vnp_SecureHashType when computing the signature', () => {
    const callback = { ...params, vnp_SecureHash: sign(params), vnp_SecureHashType: 'HmacSHA512' };
    assert.equal(VNPayHelper.verifySignature(callback), true);
  });

  test('rejects a callback whose amount was tampered with', () => {
    const callback = { ...params, vnp_SecureHash: sign(params), vnp_Amount: '100' };
    assert.equal(VNPayHelper.verifySignature(callback), false);
  });

  test('rejects a callback signed with a different secret', () => {
    const forged = crypto
      .createHmac('sha512', 'attacker-secret')
      .update(Object.keys(params).sort().map((k) => `${k}=${params[k]}`).join('&'))
      .digest('hex');
    assert.equal(VNPayHelper.verifySignature({ ...params, vnp_SecureHash: forged }), false);
  });

  test('rejects a callback with no signature', () => {
    assert.equal(VNPayHelper.verifySignature({ ...params }), false);
  });
});

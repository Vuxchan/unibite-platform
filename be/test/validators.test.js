import { test, describe } from 'node:test';
import assert from 'node:assert/strict';
import { validatePasswordStrength, validatePhone } from '../utils/validators.js';

describe('validatePasswordStrength', () => {
  test('accepts a password meeting every rule', () => {
    assert.deepEqual(validatePasswordStrength('Abcdef1!'), { valid: true });
  });

  // Each case breaks exactly one rule, so a failure points at that rule's branch.
  const cases = [
    ['too short', 'Ab1!', /8 characters/],
    ['no uppercase', 'abcdefg1!', /uppercase/],
    ['no lowercase', 'ABCDEFG1!', /lowercase/],
    ['no number', 'Abcdefgh!', /number/],
    ['no special character', 'Abcdefg1', /special/],
  ];

  for (const [name, password, expected] of cases) {
    test(`rejects password with ${name}`, () => {
      const result = validatePasswordStrength(password);
      assert.equal(result.valid, false);
      assert.match(result.message, expected);
    });
  }
});

describe('validatePhone', () => {
  test('accepts a Vietnamese mobile number', () => {
    assert.deepEqual(validatePhone('0912345678'), { valid: true });
  });

  for (const input of ['', null, undefined, 123, 'abc', '0912']) {
    test(`rejects ${JSON.stringify(input) ?? 'undefined'}`, () => {
      assert.equal(validatePhone(input).valid, false);
    });
  }
});

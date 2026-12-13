import { test, describe } from 'node:test';
import assert from 'node:assert/strict';
import { createIdempotencyMiddleware } from '../middleware/idempotencyMiddleware.js';

// Records what the middleware sends back; status() and json() return res so they can be chained.
const fakeRes = () => {
  const res = { statusCode: null, body: null };
  res.status = (code) => { res.statusCode = code; return res; };
  res.json = (body) => { res.body = body; return res; };
  return res;
};

// A Redis stand-in whose get/set results each test controls, and which remembers how it was called.
const fakeRedis = ({ getResult = null, setResult = 'OK', getThrows = false } = {}) => {
  const calls = { get: [], set: [] };
  return {
    calls,
    get: async (key) => {
      calls.get.push(key);
      if (getThrows) throw new Error('redis down');
      return getResult;
    },
    set: async (key, value, options) => {
      calls.set.push({ key, value, options });
      return setResult;
    },
  };
};

const fakeReq = ({ key = 'k1', userId = 'u1' } = {}) => ({
  headers: key ? { 'idempotency-key': key } : {},
  user: userId ? { id: userId } : undefined,
});

// Runs the middleware once and reports whether next() was called.
const run = async (redis, req = fakeReq()) => {
  const middleware = createIdempotencyMiddleware({ getClient: () => redis });
  const res = fakeRes();
  let nextCalled = false;
  await middleware(req, res, () => { nextCalled = true; });
  return { req, res, nextCalled };
};

describe('idempotencyMiddleware', () => {
  test('passes through without touching Redis when there is no Idempotency-Key header', async () => {
    const redis = fakeRedis();
    const { nextCalled } = await run(redis, fakeReq({ key: null }));
    assert.equal(nextCalled, true);
    assert.equal(redis.calls.get.length, 0);
  });

  test('passes through when the request is not authenticated', async () => {
    const redis = fakeRedis();
    const { nextCalled } = await run(redis, fakeReq({ userId: null }));
    assert.equal(nextCalled, true);
    assert.equal(redis.calls.get.length, 0);
  });

  test('replays the stored response when the first request already succeeded', async () => {
    const redis = fakeRedis({ getResult: JSON.stringify({ status: 'SUCCESS', response: { id: 1 } }) });
    const { res, nextCalled } = await run(redis);
    assert.equal(nextCalled, false);
    assert.equal(res.statusCode, 200);
    assert.deepEqual(res.body.data, { id: 1 });
  });

  test('returns 409 while the first request is still processing', async () => {
    const redis = fakeRedis({ getResult: JSON.stringify({ status: 'PROCESSING' }) });
    const { res, nextCalled } = await run(redis);
    assert.equal(nextCalled, false);
    assert.equal(res.statusCode, 409);
  });

  test('returns 409 when another request wins the NX lock between get and set', async () => {
    const redis = fakeRedis({ getResult: null, setResult: null });
    const { res, nextCalled } = await run(redis);
    assert.equal(nextCalled, false);
    assert.equal(res.statusCode, 409);
  });

  test('takes the lock with NX + 60s expiry and hands the key to the controller', async () => {
    const redis = fakeRedis();
    const { req, nextCalled } = await run(redis);
    assert.equal(nextCalled, true);
    assert.equal(req.idemKey, 'idem:u1:k1');
    assert.equal(redis.calls.set.length, 1);
    assert.equal(redis.calls.set[0].key, 'idem:u1:k1');
    assert.deepEqual(redis.calls.set[0].options, { NX: true, EX: 60 });
    assert.deepEqual(JSON.parse(redis.calls.set[0].value), { status: 'PROCESSING' });
  });

  test('fails open: lets the payment through when Redis errors', async () => {
    const redis = fakeRedis({ getThrows: true });
    const { res, nextCalled } = await run(redis);
    assert.equal(nextCalled, true);
    assert.equal(res.statusCode, null);
  });
});

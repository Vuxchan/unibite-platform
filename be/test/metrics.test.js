import { test, describe, before, after } from 'node:test';
import assert from 'node:assert/strict';
import express from 'express';
import { metricsMiddleware, metricsHandler, register } from '../middleware/metrics.js';

// app.js starts the server and connects to the DB on import, so build a minimal app with the same wiring.
describe('metrics', () => {
  let server;
  let baseUrl;

  before(async () => {
    const app = express();
    app.use(metricsMiddleware);
    const foods = express.Router();
    foods.get('/:id', (req, res) => res.json({ id: req.params.id }));
    foods.post('/', (req, res, next) => next(new Error('boom'))); // like paymentController: errors go to the app error handler
    app.use('/api/foods', foods);
    app.get('/metrics', metricsHandler);
    app.use((err, req, res, next) => res.status(500).json({ success: false }));
    await new Promise((resolve) => { server = app.listen(0, '127.0.0.1', resolve); });
    baseUrl = `http://127.0.0.1:${server.address().port}`;
  });

  after(() => new Promise((resolve) => server.close(resolve)));

  const get = async (path) => {
    const res = await fetch(baseUrl + path);
    return { res, body: await res.text() };
  };

  const routeLabels = (body) =>
    [...new Set([...body.matchAll(/route="([^"]*)"/g)].map((m) => m[1]))].sort();

  test('labels routes by template, never by raw URL', async () => {
    await get('/api/foods/123');
    await get('/api/foods/456');
    await get('/nope');
    await get('/metrics'); // the scrape itself must not be measured
    const { body } = await get('/metrics');

    // Exactly two series families: every food id collapses into one, every unknown path into "unmatched".
    assert.deepEqual(routeLabels(body), ['/api/foods/:id', 'unmatched']);
  });

  // Relies on the requests made by the previous test (counters are cumulative).
  test('records method and status for each request', async () => {
    const { values } = await register.getSingleMetric('http_request_duration_seconds').get();
    // Compare as sorted "k=v" strings so label order and number-vs-string status don't matter.
    const key = (labels) => Object.entries(labels).map(([k, v]) => `${k}=${v}`).sort().join(',');
    const count = (labels) =>
      values.find((v) => v.metricName === 'http_request_duration_seconds_count' && key(v.labels) === key(labels))?.value;

    assert.equal(count({ method: 'GET', route: '/api/foods/:id', status: 200 }), 2);
    assert.equal(count({ method: 'GET', route: 'unmatched', status: 404 }), 1);
  });

  // Express resets req.baseUrl when an error leaves a router, so a naive label becomes "/" and
  // merges the failing route with every other router's "/" (cart, orders, payments...).
  test('keeps the full route template when the handler fails through the error handler', async () => {
    await fetch(baseUrl + '/api/foods', { method: 'POST' }).then((r) => r.text());
    const { values } = await register.getSingleMetric('http_request_duration_seconds').get();
    const failed = values.filter((v) => v.metricName === 'http_request_duration_seconds_count' && String(v.labels.status) === '500');
    // baseUrl + route.path = '/api/foods' + '/' — same label the success path would get.
    assert.deepEqual(failed.map((v) => v.labels.route), ['/api/foods/']);
  });

  test('exposes default process metrics', async () => {
    const { body } = await get('/metrics');
    assert.match(body, /nodejs_eventloop_lag_seconds/);
  });

  test('serves the Prometheus text format content type', async () => {
    const { res } = await get('/metrics');
    assert.equal(res.status, 200);
    assert.equal(res.headers.get('content-type'), register.contentType);
  });
});

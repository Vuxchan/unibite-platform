import client from 'prom-client';

export const register = new client.Registry();

client.collectDefaultMetrics({ register });

const httpRequestDuration = new client.Histogram({
  name: 'http_request_duration_seconds',
  help: 'Duration of HTTP requests in seconds',
  labelNames: ['method', 'route', 'status'],
  buckets: [0.05, 0.1, 0.25, 0.5, 1, 2.5, 5],
  registers: [register],
});

export function metricsMiddleware(req, res, next) {
  // Skip /metrics so Prometheus scrapes do not pollute app traffic metrics
  if (req.path === '/metrics') {
    return next();
  }

  const end = httpRequestDuration.startTimer();

  // Capture baseUrl + route.path when Express assigns req.route,
  // before router unwinding can reset req.baseUrl
  let matchedRoute = 'unmatched';
  let currentRoute;
  Object.defineProperty(req, 'route', {
    configurable: true,
    enumerable: true,
    get: () => currentRoute,
    set: (value) => {
      currentRoute = value;
      if (value?.path) {
        matchedRoute = `${req.baseUrl}${value.path}`;
      }
    },
  });

  res.on('finish', () => {
    end({
      method: req.method,
      route: matchedRoute,
      status: String(res.statusCode),
    });
  });

  next();
}

export async function metricsHandler(req, res, next) {
  try {
    res.set('Content-Type', register.contentType);
    res.end(await register.metrics());
  } catch (err) {
    next(err);
  }
}
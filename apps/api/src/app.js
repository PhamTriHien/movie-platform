import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import cookieParser from 'cookie-parser';
import cors from 'cors';
import express from 'express';
import yaml from 'js-yaml';
import swaggerUi from 'swagger-ui-express';
import { errorHandler, notFoundHandler } from './common/errors.js';
import { jsonCompressionMiddleware } from './common/compression.middleware.js';
import { httpMetricsMiddleware } from './common/http-metrics.js';
import { requestContextMiddleware } from './common/logger.js';
import {
  createRateLimitActorMiddleware,
  createRateLimiter,
  securityHeadersMiddleware,
} from './common/security.middleware.js';
import { env } from './config/env.js';
import { activityRouter } from './modules/activity/activity.routes.js';
import { adminRouter } from './modules/admin/admin.routes.js';
import { adsRouter } from './modules/ads/ads.routes.js';
import { authRouter } from './modules/auth/auth.routes.js';
import { devicesRouter } from './modules/auth/devices.routes.js';
import { optionalAuth } from './modules/auth/supabase-auth.middleware.js';
import { billingRouter } from './modules/billing/billing.routes.js';
import { catalogRouter } from './modules/catalog/catalog.routes.js';
import { coinsRouter } from './modules/coins/coins.routes.js';
import { eventsRouter } from './modules/events/events.routes.js';
import { notificationsRouter } from './modules/notifications/notifications.routes.js';
import { offlineRouter } from './modules/offline/offline.routes.js';
import { drmLicenseHandler, playbackRouter } from './modules/playback/playback.routes.js';
import { reportsRouter } from './modules/reports/reports.routes.js';
import { reviewsRouter } from './modules/reviews/reviews.routes.js';
import { searchRouter } from './modules/search/search.routes.js';
import { shortsRouter } from './modules/shorts/shorts.routes.js';
import { telemetryRouter } from './modules/telemetry/telemetry.routes.js';
import { watchPartyRouter } from './modules/watch-party/watch-party.routes.js';
import { healthRouter } from './routes/health.routes.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const openApiPath = path.resolve(__dirname, '../../../contracts/openapi.yaml');

function loadOpenApiSpec() {
  const raw = fs.readFileSync(openApiPath, 'utf8');
  return yaml.load(raw);
}

function isDocsEnabled() {
  const flag = String(process.env.ENABLE_DOCS ?? '').trim().toLowerCase();
  const currentNodeEnv = String(process.env.NODE_ENV || env.nodeEnv || 'development')
    .trim()
    .toLowerCase();
  if (currentNodeEnv === 'production') {
    return flag === 'true';
  }
  return flag !== 'false';
}

function clientIpKeyGenerator(req) {
  return `ip:${req.ip || req.socket?.remoteAddress || 'unknown'}`;
}

export function createApp() {
  const app = express();
  app.disable('x-powered-by');
  app.set('trust proxy', env.trustProxy);
  app.use(requestContextMiddleware);
  app.use(httpMetricsMiddleware);
  app.use(securityHeadersMiddleware);

  const authRateLimiter = createRateLimiter({
    windowMs: 60_000,
    max: 35,
    keyPrefix: 'auth',
    skip: (req) =>
      req.path.startsWith('/oauth/callback/') ||
      (req.method === 'GET' && req.path.startsWith('/oauth/sessions/')) ||
      (req.method === 'DELETE' && req.path.startsWith('/oauth/sessions/')),
  });
  const devicesRateLimiter = createRateLimiter({
    windowMs: 60_000,
    max: 120,
    keyPrefix: 'devices',
  });
  const writeRateLimiter = createRateLimiter({
    windowMs: 60_000,
    max: 45,
    keyPrefix: 'write',
    skip: (req) => {
      const pathOnly = req.path || '';
      const original = req.originalUrl || '';
      return (
        req.method === 'GET' ||
        req.method === 'HEAD' ||
        pathOnly.startsWith('/webhooks/') ||
        original.startsWith('/v1/billing/webhooks/') ||
        (req.baseUrl === '/v1/shorts' && pathOnly === '/prewarm') ||
        original.startsWith('/v1/shorts/prewarm')
      );
    },
  });
  const shortsPrewarmLimiter = createRateLimiter({
    windowMs: 60_000,
    max: 60,
    keyPrefix: 'shorts-prewarm',
    keyGenerator: clientIpKeyGenerator,
  });
  const imageProxyLimiter = createRateLimiter({
    windowMs: 60_000,
    max: 360,
    keyPrefix: 'img-proxy',
    keyGenerator: clientIpKeyGenerator,
  });
  const aiPostLimiter = createRateLimiter({
    windowMs: 60_000,
    max: 15,
    keyPrefix: 'ai-post',
  });
  const aiTtsLimiter = createRateLimiter({
    windowMs: 60_000,
    max: 180,
    keyPrefix: 'ai-tts',
  });
  const generalApiLimiter = createRateLimiter({
    windowMs: 60_000,
    max: 240,
    keyPrefix: 'api',
    skip: (req) => {
      const pathOnly = req.path || '';
      const original = req.originalUrl || '';
      const isGet = req.method === 'GET';
      return (
        pathOnly.startsWith('/health') ||
        pathOnly.startsWith('/billing/webhooks') ||
        pathOnly.startsWith('/catalog/image-proxy') ||
        pathOnly.startsWith('/playback/hls-proxy') ||
        pathOnly.startsWith('/playback/embed-frame') ||
        pathOnly.startsWith('/playback/ai-dub/tts') ||
        pathOnly.startsWith('/playback/subtitles/vtt') ||
        pathOnly.startsWith('/playback/subtitles/cached') ||
        pathOnly.startsWith('/shorts/prewarm') ||
        (isGet && pathOnly.startsWith('/playback/subtitles/auto-generate')) ||
        (isGet && pathOnly.startsWith('/playback/trickplay/')) ||
        original.startsWith('/v1/health') ||
        original.startsWith('/v1/billing/webhooks') ||
        original.startsWith('/v1/catalog/image-proxy') ||
        original.startsWith('/v1/playback/hls-proxy') ||
        original.startsWith('/v1/playback/embed-frame') ||
        original.startsWith('/v1/playback/ai-dub/tts') ||
        original.startsWith('/v1/playback/subtitles/vtt') ||
        original.startsWith('/v1/playback/subtitles/cached') ||
        original.startsWith('/v1/shorts/prewarm') ||
        (isGet && original.startsWith('/v1/playback/subtitles/auto-generate')) ||
        (isGet && original.startsWith('/v1/playback/trickplay/'))
      );
    },
  });

  const isWildcardCors = env.corsOrigins.includes('*');
  app.use(
    cors({
      origin: isWildcardCors ? '*' : env.corsOrigins,
      credentials: !isWildcardCors,
      exposedHeaders: ['X-Request-Id'],
    })
  );

  const rateLimitActorMiddleware = createRateLimitActorMiddleware(optionalAuth, {
    skip: (req) => {
      const pathOnly = req.path || '';
      const original = req.originalUrl || '';
      const isGet = req.method === 'GET';
      return (
        pathOnly.startsWith('/health') ||
        pathOnly.startsWith('/billing/webhooks') ||
        pathOnly.startsWith('/catalog/image-proxy') ||
        pathOnly.startsWith('/playback/hls-proxy') ||
        pathOnly.startsWith('/playback/embed-frame') ||
        pathOnly.startsWith('/playback/ai-dub/tts') ||
        pathOnly.startsWith('/playback/subtitles/vtt') ||
        pathOnly.startsWith('/playback/subtitles/cached') ||
        (isGet && pathOnly.startsWith('/playback/trickplay/')) ||
        pathOnly.startsWith('/events/stream') ||
        original.startsWith('/v1/health') ||
        original.startsWith('/v1/billing/webhooks') ||
        original.startsWith('/v1/catalog/image-proxy') ||
        original.startsWith('/v1/playback/hls-proxy') ||
        original.startsWith('/v1/playback/embed-frame') ||
        original.startsWith('/v1/playback/ai-dub/tts') ||
        original.startsWith('/v1/playback/subtitles/vtt') ||
        original.startsWith('/v1/playback/subtitles/cached') ||
        (isGet && original.startsWith('/v1/playback/trickplay/')) ||
        original.startsWith('/v1/events/stream')
      );
    },
  });

  app.use(cookieParser());
  app.use(jsonCompressionMiddleware);
  app.use('/v1', rateLimitActorMiddleware, generalApiLimiter);

  // Widevine license challenges arrive as binary octet-stream payloads and must stay a raw Buffer.
  app.post(
    '/v1/playback/drm/license',
    express.raw({ type: '*/*', limit: '2mb' }),
    drmLicenseHandler
  );

  app.use('/v1/playback/subtitles/vietsub', express.json({ limit: '4mb' }));
  app.use('/v1/playback/ai-dub/cues', express.json({ limit: '4mb' }));
  app.use(express.json({ limit: '1mb' }));

  if (isDocsEnabled()) {
    const openApiDocument = loadOpenApiSpec();
    app.use('/docs', swaggerUi.serve, swaggerUi.setup(openApiDocument));
  }

  app.use('/v1/health', healthRouter);
  app.use('/v1/auth', authRateLimiter, authRouter);
  app.use('/v1/devices', devicesRateLimiter, devicesRouter);
  app.use('/v1/catalog/image-proxy', imageProxyLimiter);
  app.use('/v1/catalog', catalogRouter);
  app.use('/v1/search', searchRouter);
  app.post('/v1/playback/subtitles/vietsub', aiPostLimiter);
  app.post('/v1/playback/subtitles/auto-generate', aiPostLimiter);
  app.post('/v1/playback/subtitles/auto-sync', aiPostLimiter);
  app.post('/v1/playback/ai-dub/cues', aiPostLimiter);
  app.post('/v1/playback/trickplay/generate', aiPostLimiter);
  app.get('/v1/playback/ai-dub/tts', aiTtsLimiter);
  app.use('/v1/playback', playbackRouter);
  app.use('/v1/billing', writeRateLimiter, billingRouter);
  app.use('/v1/coins', writeRateLimiter, coinsRouter);
  app.use('/v1/activity', activityRouter);
  app.use('/v1/offline', offlineRouter);
  app.use('/v1/reviews', writeRateLimiter, reviewsRouter);
  app.post('/v1/shorts/prewarm', shortsPrewarmLimiter);
  app.use('/v1/shorts', writeRateLimiter, shortsRouter);
  app.use('/v1/reports', writeRateLimiter, reportsRouter);
  app.use('/v1/notifications', notificationsRouter);
  app.use('/v1/watch-party', writeRateLimiter, watchPartyRouter);
  app.use('/v1/telemetry', telemetryRouter);
  app.use('/v1/ads', adsRouter);
  app.use('/v1/events', eventsRouter);
  app.use('/v1/admin', adminRouter);

  app.use(notFoundHandler);
  app.use(errorHandler);

  return app;
}

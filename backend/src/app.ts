import Fastify, { type FastifyInstance } from 'fastify';
import cors from '@fastify/cors';
import helmet from '@fastify/helmet';
import rateLimit from '@fastify/rate-limit';
import type { Config } from './config/env.js';
import { systemClock, type Clock } from './common/clock.js';
import { errorHandler } from './common/errors.js';
import { safeEqualString } from './common/crypto.js';
import { Db } from './database/db.js';
import { AuthService } from './auth/auth.service.js';
import { makeGuards, type Guards } from './auth/guards.js';
import { TokenService } from './auth/jwt.js';
import { authRoutes } from './auth/auth.routes.js';
import { userRoutes } from './users/users.routes.js';
import { siteRoutes } from './sites/sites.routes.js';
import { poleRoutes } from './poles/poles.routes.js';
import { PolesService } from './poles/poles.service.js';
import { parameterRoutes } from './parameters/parameters.routes.js';
import { ParametersService } from './parameters/parameters.service.js';
import { AlertEngine, AlertRulesCache } from './alerts/alert.engine.js';
import { alertRoutes } from './alerts/alerts.routes.js';
import { StatusService } from './status/status.service.js';
import { IngestionService } from './ingestion/ingestion.service.js';
import { ingestionRoutes } from './ingestion/http.adapter.js';
import { NotificationService } from './notifications/notification.service.js';
import { notificationRoutes } from './notifications/notifications.routes.js';
import { createPushProvider, type PushProvider } from './notifications/push.provider.js';
import { MemoryEventBus, PgEventBus, type EventBus } from './realtime/event-bus.js';
import { RealtimeServer } from './realtime/socket.server.js';
import { BackgroundJobs, type JobDeps } from './jobs/background.js';
import { createMetrics, type Metrics } from './monitoring/metrics.js';

export interface AppContext {
  config: Config;
  db: Db;
  clock: Clock;
  bus: EventBus;
  tokens: TokenService;
  guards: Guards;
  auth: AuthService;
  parameters: ParametersService;
  alertRules: AlertRulesCache;
  alerts: AlertEngine;
  status: StatusService;
  poles: PolesService;
  ingestion: IngestionService;
  notifier: NotificationService;
  metrics: Metrics;
  jobs: BackgroundJobs;
  realtime: RealtimeServer;
  jobDeps: JobDeps;
}

export interface BuildOptions {
  clock?: Clock;
  pushProvider?: PushProvider;
  bus?: EventBus;
  db?: Db;
}

export const VERSION = '1.0.0';

export async function buildApp(config: Config, opts: BuildOptions = {}): Promise<{ app: FastifyInstance; ctx: AppContext }> {
  const app = Fastify({
    logger: {
      level: config.LOG_LEVEL,
      redact: ['req.headers.authorization', 'req.headers["x-device-key"]', 'req.headers["x-gateway-key"]', 'req.headers.cookie'],
    },
    trustProxy: config.TRUST_PROXY,
    bodyLimit: 256 * 1024,
  });

  const clock = opts.clock ?? systemClock;
  const db = opts.db ?? Db.fromConfig(config);
  const metrics = createMetrics();
  const bus = opts.bus ?? (config.EVENT_BUS === 'memory'
    ? new MemoryEventBus()
    : new PgEventBus(config.DATABASE_URL, config.DATABASE_SSL, (m, e) => app.log.warn({ err: e }, m)));
  const tokens = new TokenService(config.JWT_SECRET, config.JWT_ISSUER, config.ACCESS_TOKEN_TTL_SECONDS);
  const guards = makeGuards(db, tokens);
  const auth = new AuthService(db, tokens, config.REFRESH_TOKEN_TTL_DAYS, clock);
  const parameters = new ParametersService(db);
  const alertRules = new AlertRulesCache(db);
  const alerts = new AlertEngine(alertRules, bus, clock);
  const provider = opts.pushProvider
    ?? createPushProvider(config.FCM_CREDENTIALS_PATH, config.FCM_PROJECT_ID, app.log);
  const notifier = new NotificationService(db, provider, app.log, metrics);
  const status = new StatusService(db, config, parameters, alerts, bus, clock);
  const poles = new PolesService(db, status, bus, notifier, clock);
  const ingestion = new IngestionService(db, config, parameters, status, alerts, bus, notifier, clock, metrics);
  const realtime = new RealtimeServer(app.server, { db, tokens, bus, metrics, corsOrigins: config.CORS_ORIGINS, log: app.log });
  const jobDeps: JobDeps = { db, cfg: config, clock, status, alerts, alertRules, notifier, log: app.log, metrics };
  const jobs = new BackgroundJobs(jobDeps);

  const ctx: AppContext = {
    config, db, clock, bus, tokens, guards, auth, parameters, alertRules, alerts, status, poles, ingestion, notifier, metrics, jobs, realtime, jobDeps,
  };

  await app.register(helmet, { contentSecurityPolicy: false, crossOriginResourcePolicy: { policy: 'cross-origin' } });
  await app.register(cors, {
    origin: config.CORS_ORIGINS.length ? config.CORS_ORIGINS : false,
    methods: ['GET', 'POST', 'PUT', 'PATCH', 'DELETE'],
    allowedHeaders: ['Authorization', 'Content-Type'],
  });
  await app.register(rateLimit, { global: true, max: 600, timeWindow: '1 minute' });
  app.setErrorHandler(errorHandler);

  // Health & monitoring (unauthenticated liveness/readiness for load balancers)
  app.get('/health/live', { config: { rateLimit: false } }, async () => ({ status: 'ok', version: VERSION }));
  app.get('/health/ready', { config: { rateLimit: false } }, async (_req, reply) => {
    const dbOk = await db.query('SELECT 1').then(() => true, () => false);
    const busOk = bus.healthy();
    const ok = dbOk && busOk;
    return reply.status(ok ? 200 : 503).send({ status: ok ? 'ready' : 'degraded', checks: { database: dbOk, eventBus: busOk }, version: VERSION });
  });
  app.get('/metrics', { config: { rateLimit: false } }, async (req, reply) => {
    if (config.METRICS_TOKEN) {
      const h = req.headers.authorization ?? '';
      if (!h.startsWith('Bearer ') || !safeEqualString(h.slice(7), config.METRICS_TOKEN)) return reply.status(401).send();
    }
    return reply.type(metrics.registry.contentType).send(await metrics.registry.metrics());
  });

  // Device ingestion (separate prefix; device credentials, not user sessions)
  await app.register(async (s) => ingestionRoutes(s, ctx));

  // User-facing REST API
  await app.register(async (api) => {
    api.get('/meta', async () => ({
      version: VERSION,
      serverTime: clock.now().toISOString(),
      statusFreshnessSecondsDefault: config.STATUS_FRESHNESS_SECONDS,
      statusSweepIntervalSeconds: config.STATUS_SWEEP_INTERVAL_SECONDS,
      pushProvider: notifier.providerName,
      statuses: ['active', 'partial', 'offline'],
    }));
    await authRoutes(api, ctx);
    await userRoutes(api, ctx);
    await siteRoutes(api, ctx);
    await poleRoutes(api, ctx);
    await parameterRoutes(api, ctx);
    await alertRoutes(api, ctx);
    await notificationRoutes(api, ctx);
  }, { prefix: '/api/v1' });

  app.addHook('onClose', async () => {
    jobs.stop();
    await realtime.close();
    await notifier.idle();
    await bus.stop();
    if (!opts.db) await db.close();
  });

  return { app, ctx };
}

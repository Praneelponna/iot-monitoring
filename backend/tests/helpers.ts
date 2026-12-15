import type { FastifyInstance, LightMyRequestResponse } from 'fastify';
import { loadConfig, loadDotenv, type Config } from '../src/config/env.js';
import { buildApp, type AppContext } from '../src/app.js';
import { FakeClock } from '../src/common/clock.js';
import { hashPassword } from '../src/auth/password.js';
import { RecordingPushProvider } from '../src/notifications/push.provider.js';
import { Db } from '../src/database/db.js';
import { runStatusSweep } from '../src/jobs/background.js';

loadDotenv();

export const TEST_PASSWORD = 'correct-horse-battery-staple';
const PASSWORD_HASH = hashPassword(TEST_PASSWORD);

export interface TestEnv {
  app: FastifyInstance;
  ctx: AppContext;
  clock: FakeClock;
  push: RecordingPushProvider;
  db: Db;
  close(): Promise<void>;
}

export function testConfig(overrides: Record<string, string> = {}): Config {
  return loadConfig({
    NODE_ENV: 'test',
    LOG_LEVEL: 'silent',
    DATABASE_URL: process.env.TEST_DATABASE_URL!,
    JWT_SECRET: 'test-secret-test-secret-test-secret-0123456789',
    STATUS_FRESHNESS_SECONDS: '60',
    AUTH_RATE_LIMIT_PER_MINUTE: '10000',
    INGEST_RATE_LIMIT_PER_MINUTE: '10000',
    ENABLE_BACKGROUND_JOBS: 'false',
    IOT_INGESTION_API_KEY: 'gateway-key-gateway-key-gateway-key-0123',
    ...overrides,
  });
}

export async function createTestEnv(overrides: Record<string, string> = {}): Promise<TestEnv> {
  const config = testConfig(overrides);
  const clock = new FakeClock(new Date('2026-12-09T08:00:00.000Z'));
  const push = new RecordingPushProvider();
  const db = Db.fromConfig(config);
  const { app, ctx } = await buildApp(config, { clock, pushProvider: push, db });
  await ctx.bus.start();
  ctx.realtime.start();
  await app.ready();
  return {
    app, ctx, clock, push, db,
    async close() { await app.close(); await db.close(); },
  };
}

/** Wipes all mutable data between tests (keeps the parameter registry), and restores default alert rules. */
export async function resetDb(db: Db): Promise<void> {
  await db.query(`TRUNCATE iot.notification_deliveries, iot.notification_tokens, iot.notification_preferences, iot.alerts,
    iot.device_ingestion_log, iot.pole_status_history, iot.pole_readings, iot.pole_latest_state, iot.poles,
    auth.user_site_assignments, auth.refresh_tokens, auth.users, iot.sites, audit.audit_logs RESTART IDENTITY CASCADE`);
  await db.query(`UPDATE iot.alert_rules SET enabled = (type <> 'pm_threshold'), push = (type NOT IN ('missing_sensor_data','pm_threshold')),
    cooldown_seconds = CASE type WHEN 'pole_recovered' THEN 0 WHEN 'device_communication_failure' THEN 1800 WHEN 'pm_threshold' THEN 1800 ELSE 900 END,
    settings = CASE type WHEN 'missing_sensor_data' THEN '{"afterSeconds": 900}'::jsonb
                         WHEN 'device_communication_failure' THEN '{"rejectionThreshold": 5, "windowSeconds": 600}'::jsonb
                         WHEN 'pm_threshold' THEN '{"thresholds": {}}'::jsonb ELSE '{}'::jsonb END`);
}

export async function createUser(db: Db, opts: { email: string; role: 'admin' | 'site_worker'; siteIds?: string[]; status?: 'active' | 'disabled' }) {
  const r = await db.one<{ id: string }>(
    `INSERT INTO auth.users (name, email, password_hash, role, status) VALUES ($1, $2, $3, $4, $5) RETURNING id`,
    [opts.email.split('@')[0], opts.email, await PASSWORD_HASH, opts.role, opts.status ?? 'active'],
  );
  for (const s of opts.siteIds ?? []) await db.query('INSERT INTO auth.user_site_assignments (user_id, site_id) VALUES ($1, $2)', [r!.id, s]);
  return r!.id;
}

export async function createSite(db: Db, code: string): Promise<string> {
  const r = await db.one<{ id: string }>(`INSERT INTO iot.sites (code, name, latitude, longitude) VALUES ($1, $1, 17.4, 78.4) RETURNING id`, [code]);
  return r!.id;
}

export async function login(app: FastifyInstance, email: string, password = TEST_PASSWORD) {
  const res = await app.inject({ method: 'POST', url: '/api/v1/auth/login', payload: { email, password } });
  if (res.statusCode !== 200) throw new Error(`login failed: ${res.statusCode} ${res.body}`);
  return res.json() as { accessToken: string; refreshToken: string; user: { id: string; role: string } };
}

export const bearer = (token: string) => ({ authorization: `Bearer ${token}` });

/** Creates a pole through the admin API (exercises the real code path) and returns its device key. */
export async function createPole(
  app: FastifyInstance, adminToken: string,
  body: Record<string, unknown>,
): Promise<{ id: string; deviceId: string; deviceKey: string }> {
  const res = await app.inject({ method: 'POST', url: '/api/v1/poles', headers: bearer(adminToken), payload: body });
  if (res.statusCode !== 201) throw new Error(`createPole failed: ${res.statusCode} ${res.body}`);
  const j = res.json();
  return { id: j.pole.id, deviceId: j.deviceCredentials.deviceId, deviceKey: j.deviceCredentials.deviceKey };
}

export const ALL = { pm10_inlet: 52.1, pm10_outlet: 21.4, pm25_inlet: 33.3, pm25_outlet: 12.8, fan_in: 1, fan_out: 1 };

export function ingest(app: FastifyInstance, dev: { deviceId: string; deviceKey: string }, payload: unknown): Promise<LightMyRequestResponse> {
  return app.inject({
    method: 'POST', url: '/ingest/v1/readings',
    headers: { 'x-device-id': dev.deviceId, 'x-device-key': dev.deviceKey },
    payload: payload as Record<string, unknown>,
  });
}

export async function sweep(env: TestEnv) {
  const r = await runStatusSweep(env.ctx.jobDeps);
  await env.ctx.notifier.idle();
  return r;
}

export async function poleState(db: Db, poleId: string) {
  return (await db.one<{ status: string; status_reason: string; missing_parameters: string[] }>(
    'SELECT status, status_reason, missing_parameters FROM iot.pole_latest_state WHERE pole_id = $1', [poleId],
  ))!;
}

export async function waitFor<T>(fn: () => T | undefined | Promise<T | undefined>, timeoutMs = 5000): Promise<T> {
  const start = Date.now();
  for (;;) {
    const v = await fn();
    if (v !== undefined && v !== null && v !== false) return v as T;
    if (Date.now() - start > timeoutMs) throw new Error('waitFor timed out');
    await new Promise((r) => setTimeout(r, 25));
  }
}

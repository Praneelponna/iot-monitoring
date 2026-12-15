import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { ALL, bearer, createPole, createSite, createTestEnv, createUser, ingest, login, poleState, resetDb, sweep, type TestEnv } from './helpers.js';

let env: TestEnv;
let admin: string;
let worker: string;
let dev: { id: string; deviceId: string; deviceKey: string };
const PARTIAL_READINGS = { pm10_inlet: 40, pm10_outlet: 20, pm25_inlet: 30, pm25_outlet: 10 };

beforeAll(async () => { env = await createTestEnv(); });
afterAll(async () => { await env.close(); });
beforeEach(async () => {
  await resetDb(env.db);
  env.push.sent.length = 0;
  const site = await createSite(env.db, 'SITE-A');
  const adminId = await createUser(env.db, { email: 'admin@test.local', role: 'admin' });
  const workerId = await createUser(env.db, { email: 'worker@test.local', role: 'site_worker', siteIds: [site] });
  await createUser(env.db, { email: 'other@test.local', role: 'site_worker' }); // not assigned: must not be notified
  admin = (await login(env.app, 'admin@test.local')).accessToken;
  worker = (await login(env.app, 'worker@test.local')).accessToken;
  for (const [uid, token] of [[adminId, 'admin-fcm-token-0001'], [workerId, 'worker-fcm-token-0001']] as const) {
    await env.db.query(`INSERT INTO iot.notification_tokens (user_id, token, platform) VALUES ($1, $2, 'android')`, [uid, token]);
  }
  dev = await createPole(env.app, admin, { poleCode: 'P-100', name: 'Gate', locationText: 'Gate 1', siteId: site, latitude: 17.4, longitude: 78.4 });
});

const alerts = () => env.db.query<{ type: string; severity: string; resolved_at: Date | null; resolution: string | null; notification_state: string; occurrence_count: number }>(
  'SELECT type, severity, resolved_at, resolution, notification_state, occurrence_count FROM iot.alerts ORDER BY created_at, type');
const history = () => env.db.query<{ previous_status: string; new_status: string; reason: string }>(
  'SELECT previous_status, new_status, reason FROM iot.pole_status_history ORDER BY id');

describe('status lifecycle (Active → Partial → Offline → Active)', () => {
  it('records each transition with a reason in the pole history', async () => {
    await ingest(env.app, dev, { readings: ALL });
    expect((await poleState(env.db, dev.id)).status).toBe('active');

    env.clock.advance(5_000);
    await ingest(env.app, dev, { readings: PARTIAL_READINGS });
    // fan values from the first packet are still fresh (within 60s) → still ACTIVE
    expect((await poleState(env.db, dev.id)).status).toBe('active');

    env.clock.advance(58_000); // fan data now 63s old → stale
    await sweep(env);
    expect(await poleState(env.db, dev.id)).toMatchObject({ status: 'partial', missing_parameters: ['fan_in', 'fan_out'] });

    env.clock.advance(120_000); // nothing fresh any more
    await sweep(env);
    expect(await poleState(env.db, dev.id)).toMatchObject({ status: 'offline', status_reason: 'no_recent_data' });

    await ingest(env.app, dev, { readings: ALL });
    expect((await poleState(env.db, dev.id)).status).toBe('active');

    expect(await history()).toEqual([
      { previous_status: 'offline', new_status: 'active', reason: 'all_parameters_fresh' },
      { previous_status: 'active', new_status: 'partial', reason: 'missing_parameters' },
      { previous_status: 'partial', new_status: 'offline', reason: 'no_recent_data' },
      { previous_status: 'offline', new_status: 'active', reason: 'all_parameters_fresh' },
    ]);
  });

  it('the status endpoint reflects stale readings as not fresh', async () => {
    await ingest(env.app, dev, { readings: ALL });
    env.clock.advance(90_000);
    const res = await env.app.inject({ method: 'GET', url: `/api/v1/poles/${dev.id}`, headers: bearer(admin) });
    const readings = res.json().pole.state.readings;
    expect(readings.pm10_inlet).toMatchObject({ value: 52.1, fresh: false });
  });
});

describe('alert engine', () => {
  it('creates an OFFLINE alert, notifies admin + assigned worker only, and resolves it on recovery', async () => {
    await ingest(env.app, dev, { readings: ALL });
    await env.ctx.notifier.idle();
    expect(await alerts()).toEqual([]); // first report of a new pole is not an alert

    env.clock.advance(61_000);
    await sweep(env);
    let a = await alerts();
    expect(a).toHaveLength(1);
    expect(a[0]).toMatchObject({ type: 'pole_offline', severity: 'critical', resolved_at: null, notification_state: 'sent' });
    expect(env.push.sent).toHaveLength(1);
    expect(env.push.sent[0]!.tokens.sort()).toEqual(['admin-fcm-token-0001', 'worker-fcm-token-0001']);
    expect(env.push.sent[0]!.message.title).toBe('Pole P-100 is OFFLINE');

    await ingest(env.app, dev, { readings: ALL });
    await env.ctx.notifier.idle();
    a = await alerts();
    expect(a.map((x) => [x.type, x.resolution])).toEqual([['pole_offline', 'auto_recovered'], ['pole_recovered', 'auto_recovered']]);
    expect(env.push.sent.map((s) => s.message.title)).toEqual(['Pole P-100 is OFFLINE', 'Pole P-100 recovered']);
  });

  it('creates a PARTIAL alert listing the missing parameters', async () => {
    await ingest(env.app, dev, { readings: PARTIAL_READINGS });
    await env.ctx.notifier.idle();
    const a = await env.db.one<{ type: string; message: string }>('SELECT type, message FROM iot.alerts');
    expect(a).toMatchObject({ type: 'pole_partial' });
    expect(a!.message).toContain('Fan In, Fan Out');
  });

  it('does not create new alerts or pushes for repeated offline evaluations (deduplication)', async () => {
    await ingest(env.app, dev, { readings: ALL });
    env.clock.advance(61_000);
    await sweep(env);
    for (let i = 0; i < 5; i++) { env.clock.advance(30_000); await sweep(env); }
    expect(await alerts()).toHaveLength(1);
    expect(env.push.sent).toHaveLength(1);
  });

  it('suppresses pushes for a flapping pole within the cooldown (alert still recorded)', async () => {
    await ingest(env.app, dev, { readings: ALL });
    env.clock.advance(61_000); await sweep(env);            // offline #1 (pushed)
    await ingest(env.app, dev, { readings: ALL });           // recovered (pushed)
    env.clock.advance(61_000); await sweep(env);            // offline #2 within 15 min cooldown
    await env.ctx.notifier.idle();
    const offline = (await alerts()).filter((x) => x.type === 'pole_offline');
    expect(offline.map((x) => x.notification_state)).toEqual(['sent', 'suppressed_cooldown']);
    await ingest(env.app, dev, { readings: ALL });           // recovery from a suppressed problem → no push
    await env.ctx.notifier.idle();
    expect(env.push.sent.map((s) => s.message.title)).toEqual(['Pole P-100 is OFFLINE', 'Pole P-100 recovered']);
  });

  it('raises a missing-sensor alert when one parameter stays missing beyond the configured time', async () => {
    await ingest(env.app, dev, { readings: ALL });
    for (let t = 0; t < 16; t++) {               // 16 minutes of readings without fan_out
      env.clock.advance(60_000);
      await ingest(env.app, dev, { readings: { ...ALL, fan_out: null } });
      await sweep(env);
    }
    const keys = await env.db.query<{ dedupe_key: string }>(`SELECT dedupe_key FROM iot.alerts WHERE resolved_at IS NULL ORDER BY dedupe_key`);
    expect(keys.map((k) => k.dedupe_key)).toEqual(['missing_sensor_data:fan_out', 'pole_partial']);
    await ingest(env.app, dev, { readings: ALL });
    expect(await env.db.query(`SELECT 1 FROM iot.alerts WHERE resolved_at IS NULL`)).toHaveLength(0);
  });

  it('raises a device communication failure after repeated rejected submissions', async () => {
    for (let i = 0; i < 5; i++) await ingest(env.app, { deviceId: dev.deviceId, deviceKey: 'bad-key-bad-key-bad-key-bad-key-bad-key-x' }, { readings: ALL });
    await sweep(env);
    const a = await env.db.query<{ type: string }>(`SELECT type FROM iot.alerts WHERE resolved_at IS NULL`);
    expect(a.map((x) => x.type)).toContain('device_communication_failure');
  });

  it('PM threshold alerts stay disabled until thresholds are configured', async () => {
    await ingest(env.app, dev, { readings: { ...ALL, pm10_outlet: 9999 } });
    expect(await env.db.query(`SELECT 1 FROM iot.alerts WHERE type = 'pm_threshold'`)).toHaveLength(0);
    const patch = await env.app.inject({
      method: 'PATCH', url: '/api/v1/alert-rules/pm_threshold', headers: bearer(admin),
      payload: { enabled: true, settings: { thresholds: { pm10_outlet: 100 } } },
    });
    expect(patch.statusCode).toBe(200);
    await ingest(env.app, dev, { readings: { ...ALL, pm10_outlet: 150 } });
    expect(await env.db.query(`SELECT 1 FROM iot.alerts WHERE type = 'pm_threshold' AND resolved_at IS NULL`)).toHaveLength(1);
  });

  it('acknowledge (worker) and resolve (admin only) update alert state', async () => {
    await ingest(env.app, dev, { readings: PARTIAL_READINGS });
    const list = await env.app.inject({ method: 'GET', url: '/api/v1/alerts', headers: bearer(worker) });
    const id = list.json().alerts[0].id;
    const ack = await env.app.inject({ method: 'POST', url: `/api/v1/alerts/${id}/acknowledge`, headers: bearer(worker) });
    expect(ack.json().alert).toMatchObject({ state: 'acknowledged' });
    expect((await env.app.inject({ method: 'POST', url: `/api/v1/alerts/${id}/resolve`, headers: bearer(worker), payload: {} })).statusCode).toBe(403);
    const res = await env.app.inject({ method: 'POST', url: `/api/v1/alerts/${id}/resolve`, headers: bearer(admin), payload: { note: 'Fan replaced' } });
    expect(res.json().alert).toMatchObject({ state: 'resolved', resolution: 'manual', resolutionNote: 'Fan replaced' });
  });

  it('respects notification preferences (muted types)', async () => {
    await env.app.inject({ method: 'PUT', url: '/api/v1/notifications/preferences', headers: bearer(worker), payload: { pushEnabled: true, minSeverity: 'info', mutedTypes: ['pole_partial'] } });
    await ingest(env.app, dev, { readings: PARTIAL_READINGS });
    await env.ctx.notifier.idle();
    expect(env.push.sent[0]!.tokens).toEqual(['admin-fcm-token-0001']);
  });

  it('dashboard summary counts statuses and unresolved alerts', async () => {
    await ingest(env.app, dev, { readings: PARTIAL_READINGS });
    const s = (await env.app.inject({ method: 'GET', url: '/api/v1/dashboard/summary', headers: bearer(admin) })).json();
    expect(s.poles).toEqual({ total: 1, active: 0, partial: 1, offline: 0 });
    expect(s.unresolvedAlerts.total).toBe(1);
  });
});

import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { ALL, bearer, createPole, createTestEnv, createUser, ingest, login, poleState, resetDb, type TestEnv } from './helpers.js';

let env: TestEnv;
let admin: string;
let dev: { id: string; deviceId: string; deviceKey: string };

beforeAll(async () => { env = await createTestEnv(); });
afterAll(async () => { await env.close(); });
beforeEach(async () => {
  await resetDb(env.db);
  await createUser(env.db, { email: 'admin@test.local', role: 'admin' });
  admin = (await login(env.app, 'admin@test.local')).accessToken;
  dev = await createPole(env.app, admin, { poleCode: 'P-001', locationText: 'Test location 1', latitude: 17.44, longitude: 78.35 });
});

describe('device ingestion', () => {
  it('accepts a valid complete reading, stores it and marks the pole ACTIVE', async () => {
    const res = await ingest(env.app, dev, { messageId: 'm1', readings: ALL });
    expect(res.statusCode).toBe(201);
    const body = res.json();
    expect(body).toMatchObject({ ack: true, duplicate: false, poleStatus: 'active', validationStatus: 'complete', missingParameters: [] });
    const rows = await env.db.query('SELECT pm10_inlet, fan_out, validation_status FROM iot.pole_readings WHERE pole_id = $1', [dev.id]);
    expect(rows).toEqual([{ pm10_inlet: 52.1, fan_out: 1, validation_status: 'complete' }]);
    expect((await poleState(env.db, dev.id)).status).toBe('active');
  });

  it('rejects invalid payloads with 400 and logs them for connectivity investigation', async () => {
    const res = await ingest(env.app, dev, { readings: { pm10_inlet: 'high' } });
    expect(res.statusCode).toBe(400);
    expect(res.json().error.code).toBe('invalid_payload');
    const log = await env.db.query(`SELECT outcome FROM iot.device_ingestion_log WHERE pole_id = $1`, [dev.id]);
    expect(log).toEqual([{ outcome: 'rejected_validation' }]);
    expect(await env.db.query('SELECT 1 FROM iot.pole_readings')).toHaveLength(0);
  });

  it('rejects unexpected top-level fields (strict schema)', async () => {
    expect((await ingest(env.app, dev, { readings: ALL, sneaky: true })).statusCode).toBe(400);
  });

  it('treats a repeated messageId as a duplicate (stored once, acknowledged)', async () => {
    expect((await ingest(env.app, dev, { messageId: 'dup-1', readings: ALL })).statusCode).toBe(201);
    const again = await ingest(env.app, dev, { messageId: 'dup-1', readings: ALL });
    expect(again.statusCode).toBe(200);
    expect(again.json()).toMatchObject({ ack: true, duplicate: true });
    expect(await env.db.query('SELECT id FROM iot.pole_readings')).toHaveLength(1);
  });

  it('rejects unknown devices with 401', async () => {
    const res = await ingest(env.app, { deviceId: 'no-such-device', deviceKey: 'x'.repeat(43) }, { readings: ALL });
    expect(res.statusCode).toBe(401);
    const log = await env.db.query(`SELECT outcome, device_id FROM iot.device_ingestion_log`);
    expect(log).toEqual([{ outcome: 'rejected_unknown_device', device_id: 'no-such-device' }]);
  });

  it('rejects a known device with a wrong key (401) without storing data', async () => {
    const res = await ingest(env.app, { deviceId: dev.deviceId, deviceKey: 'wrong-key-wrong-key-wrong-key-wrong-key-xx' }, { readings: ALL });
    expect(res.statusCode).toBe(401);
    expect(await env.db.query('SELECT 1 FROM iot.pole_readings')).toHaveLength(0);
    expect(await env.db.query(`SELECT outcome FROM iot.device_ingestion_log`)).toEqual([{ outcome: 'rejected_auth' }]);
  });

  it('rejects requests with no credentials', async () => {
    const res = await env.app.inject({ method: 'POST', url: '/ingest/v1/readings', payload: { readings: ALL } });
    expect(res.statusCode).toBe(401);
  });

  it('accepts the optional gateway key for registered devices', async () => {
    const res = await env.app.inject({
      method: 'POST', url: '/ingest/v1/readings',
      headers: { 'x-device-id': dev.deviceId, 'x-gateway-key': 'gateway-key-gateway-key-gateway-key-0123' },
      payload: { readings: ALL },
    });
    expect(res.statusCode).toBe(201);
  });

  it('rejects submissions for poles with monitoring disabled (403)', async () => {
    await env.app.inject({ method: 'PATCH', url: `/api/v1/poles/${dev.id}`, headers: bearer(admin), payload: { monitoringEnabled: false } });
    expect((await ingest(env.app, dev, { readings: ALL })).statusCode).toBe(403);
  });

  it('missing fields produce an incomplete reading and a PARTIAL pole; missing values are NULL not 0', async () => {
    const res = await ingest(env.app, dev, { readings: { pm10_inlet: 40, pm10_outlet: 20, pm25_inlet: 30, pm25_outlet: 10 } });
    expect(res.json()).toMatchObject({ poleStatus: 'partial', validationStatus: 'incomplete', missingParameters: ['fan_in', 'fan_out'] });
    const r = await env.db.one<{ fan_in: number | null }>('SELECT fan_in FROM iot.pole_readings');
    expect(r!.fan_in).toBeNull();
  });

  it('handles timestamp inconsistencies: future timestamps are flagged and replaced by receive time', async () => {
    const future = new Date(env.clock.now().getTime() + 3600_000).toISOString();
    const res = await ingest(env.app, dev, { deviceTimestamp: future, readings: ALL });
    expect(res.json().notes).toContain('device_ts_in_future');
    expect(res.json().effectiveTimestamp).toBe(env.clock.now().toISOString());
  });

  it('a backfilled (old but plausible) reading is stored in history but does not make the pole ACTIVE', async () => {
    const old = new Date(env.clock.now().getTime() - 2 * 3600_000).toISOString();
    const res = await ingest(env.app, dev, { deviceTimestamp: old, readings: ALL });
    expect(res.statusCode).toBe(201);
    expect(res.json().poleStatus).toBe('offline');
  });

  it('an out-of-order older reading never overwrites newer latest values', async () => {
    await ingest(env.app, dev, { readings: { ...ALL, pm10_inlet: 99 } });
    const older = new Date(env.clock.now().getTime() - 30_000).toISOString();
    await ingest(env.app, dev, { deviceTimestamp: older, readings: { ...ALL, pm10_inlet: 11 } });
    const s = await env.db.one<{ pm10_inlet: number }>('SELECT pm10_inlet FROM iot.pole_latest_state WHERE pole_id = $1', [dev.id]);
    expect(s!.pm10_inlet).toBe(99);
  });

  it('batch submission processes items in order and reports per-item results', async () => {
    const res = await env.app.inject({
      method: 'POST', url: '/ingest/v1/readings/batch',
      headers: { 'x-device-id': dev.deviceId, 'x-device-key': dev.deviceKey },
      payload: { items: [{ messageId: 'b1', readings: ALL }, { messageId: 'b1', readings: ALL }, { readings: { pm10_inlet: 'x' } }] },
    });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toMatchObject({ accepted: 1, duplicates: 1, rejected: 1 });
  });

  it('a rotated device key invalidates the old key immediately', async () => {
    const rot = await env.app.inject({ method: 'POST', url: `/api/v1/poles/${dev.id}/rotate-device-key`, headers: bearer(admin) });
    expect(rot.statusCode).toBe(200);
    expect((await ingest(env.app, dev, { readings: ALL })).statusCode).toBe(401);
    expect((await ingest(env.app, { deviceId: dev.deviceId, deviceKey: rot.json().deviceKey }, { readings: ALL })).statusCode).toBe(201);
  });
});

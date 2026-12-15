import { createRequire } from 'node:module';
import type { Socket } from 'socket.io-client';
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { ALL, bearer, createPole, createSite, createTestEnv, createUser, ingest, login, resetDb, sweep, waitFor, type TestEnv } from './helpers.js';

let env: TestEnv;
let url: string;
let admin: string;
let worker: string;
let workerId: string;
let poleA: { id: string; deviceId: string; deviceKey: string };
let poleB: { id: string; deviceId: string; deviceKey: string };
const sockets: Socket[] = [];
// Load the CommonJS build: the ESM build hits a require(esm) cycle under Vitest on Node 24.
const { io: connect } = createRequire(import.meta.url)('socket.io-client') as typeof import('socket.io-client');

function open(token: string | undefined): Promise<{ socket: Socket; events: { name: string; data: any }[] }> {
  const socket = connect(url, { path: '/realtime', auth: token ? { token } : {}, transports: ['websocket'], reconnection: false });
  sockets.push(socket);
  const events: { name: string; data: any }[] = [];
  socket.onAny((name, data) => events.push({ name, data }));
  return new Promise((resolve, reject) => {
    socket.on('connect', () => resolve({ socket, events }));
    socket.on('connect_error', (err) => reject(err));
  });
}

beforeAll(async () => {
  env = await createTestEnv();
  await env.app.listen({ port: 0, host: '127.0.0.1' });
  const addr = env.app.server.address();
  url = `http://127.0.0.1:${typeof addr === 'object' && addr ? addr.port : 0}`;
});
afterAll(async () => { await env.close(); });
beforeEach(async () => {
  await resetDb(env.db);
  const siteA = await createSite(env.db, 'SITE-A');
  const siteB = await createSite(env.db, 'SITE-B');
  await createUser(env.db, { email: 'admin@test.local', role: 'admin' });
  workerId = await createUser(env.db, { email: 'worker@test.local', role: 'site_worker', siteIds: [siteA] });
  admin = (await login(env.app, 'admin@test.local')).accessToken;
  worker = (await login(env.app, 'worker@test.local')).accessToken;
  poleA = await createPole(env.app, admin, { poleCode: 'RT-A', locationText: 'A', siteId: siteA });
  poleB = await createPole(env.app, admin, { poleCode: 'RT-B', locationText: 'B', siteId: siteB });
});
afterEach(() => { while (sockets.length) sockets.pop()!.close(); });

describe('realtime (Socket.IO) events', () => {
  it('rejects unauthenticated and invalid-token connections', async () => {
    await expect(open(undefined)).rejects.toThrow(/unauthorized/);
    await expect(open('not-a-jwt')).rejects.toThrow(/unauthorized/);
  });

  it('pushes reading + status events from ingestion to the admin', async () => {
    const { events } = await open(admin);
    await ingest(env.app, poleA, { readings: ALL });
    const reading = await waitFor(() => events.find((e) => e.name === 'pole.reading.updated'));
    expect(reading.data).toMatchObject({ poleId: poleA.id, poleCode: 'RT-A', state: { status: 'active' } });
    expect(reading.data.state.readings.pm10_inlet.value).toBe(52.1);
    const changed = await waitFor(() => events.find((e) => e.name === 'pole.status.changed'));
    expect(changed.data).toMatchObject({ previousStatus: 'offline', status: 'active' });
    await waitFor(() => events.find((e) => e.name === 'pole.active'));
  });

  it('emits pole.partial / pole.offline and alert.created / alert.resolved', async () => {
    const { events } = await open(admin);
    await ingest(env.app, poleA, { readings: { pm10_inlet: 5 } });
    await waitFor(() => events.find((e) => e.name === 'pole.partial'));
    const created = await waitFor(() => events.find((e) => e.name === 'alert.created'));
    expect(created.data).toMatchObject({ type: 'pole_partial', poleCode: 'RT-A', state: 'open' });
    env.clock.advance(120_000);
    await sweep(env);
    await waitFor(() => events.find((e) => e.name === 'pole.offline'));
    const resolved = await waitFor(() => events.find((e) => e.name === 'alert.resolved'));
    expect(resolved.data).toMatchObject({ type: 'pole_partial', resolution: 'superseded' });
  });

  it('site workers only receive events for poles in their assigned sites', async () => {
    const w = await open(worker);
    const a = await open(admin);
    await ingest(env.app, poleB, { readings: ALL });
    await ingest(env.app, poleA, { readings: ALL });
    await waitFor(() => a.events.filter((e) => e.name === 'pole.reading.updated').length === 2);
    await waitFor(() => w.events.find((e) => e.name === 'pole.reading.updated'));
    await new Promise((r) => setTimeout(r, 150));
    const workerPoles = w.events.filter((e) => e.name.startsWith('pole.')).map((e) => e.data.poleId);
    expect(new Set(workerPoles)).toEqual(new Set([poleA.id]));
  });

  it('disconnects a user’s sockets when their access is revoked', async () => {
    const { socket } = await open(worker);
    const gone = new Promise<string>((resolve) => socket.on('disconnect', (reason) => resolve(reason)));
    await env.app.inject({ method: 'PATCH', url: `/api/v1/users/${workerId}`, headers: bearer(admin), payload: { status: 'disabled' } });
    expect(await gone).toBe('io server disconnect');
  });
});

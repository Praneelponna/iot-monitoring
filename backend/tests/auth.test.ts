import { SignJWT } from 'jose';
import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { ALL, TEST_PASSWORD, bearer, createPole, createSite, createTestEnv, createUser, ingest, login, resetDb, type TestEnv } from './helpers.js';

let env: TestEnv;
let siteA: string;
let siteB: string;

beforeAll(async () => { env = await createTestEnv(); });
afterAll(async () => { await env.close(); });
beforeEach(async () => {
  await resetDb(env.db);
  siteA = await createSite(env.db, 'SITE-A');
  siteB = await createSite(env.db, 'SITE-B');
  await createUser(env.db, { email: 'admin@test.local', role: 'admin' });
  await createUser(env.db, { email: 'worker@test.local', role: 'site_worker', siteIds: [siteA] });
});

describe('authentication', () => {
  it('logs in with valid credentials and returns tokens + profile (no password hash)', async () => {
    const res = await env.app.inject({ method: 'POST', url: '/api/v1/auth/login', payload: { email: 'ADMIN@test.local', password: TEST_PASSWORD } });
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.user).toMatchObject({ email: 'admin@test.local', role: 'admin' });
    expect(body.accessToken).toBeTypeOf('string');
    expect(JSON.stringify(body)).not.toContain('argon2');
  });

  it('rejects invalid credentials with a generic message (unknown email and wrong password look identical)', async () => {
    const a = await env.app.inject({ method: 'POST', url: '/api/v1/auth/login', payload: { email: 'admin@test.local', password: 'wrong-password' } });
    const b = await env.app.inject({ method: 'POST', url: '/api/v1/auth/login', payload: { email: 'nobody@test.local', password: 'wrong-password' } });
    expect(a.statusCode).toBe(401);
    expect(b.statusCode).toBe(401);
    expect(a.json()).toEqual(b.json());
  });

  it('stores passwords only as argon2id hashes', async () => {
    const r = await env.db.one<{ password_hash: string }>(`SELECT password_hash FROM auth.users WHERE email = 'admin@test.local'`);
    expect(r!.password_hash.startsWith('$argon2id$')).toBe(true);
  });

  it('rejects expired access tokens with token_expired', async () => {
    const expired = await new SignJWT({ role: 'admin', typ: 'access' })
      .setProtectedHeader({ alg: 'HS256' }).setSubject('00000000-0000-0000-0000-000000000000')
      .setIssuer('iot-pole-monitoring').setAudience('iot-pole-monitoring-app')
      .setIssuedAt(Math.floor(Date.now() / 1000) - 3600).setExpirationTime(Math.floor(Date.now() / 1000) - 60)
      .sign(new TextEncoder().encode(env.ctx.config.JWT_SECRET));
    const res = await env.app.inject({ method: 'GET', url: '/api/v1/auth/me', headers: bearer(expired) });
    expect(res.statusCode).toBe(401);
    expect(res.json().error.code).toBe('token_expired');
  });

  it('rejects tampered tokens', async () => {
    const { accessToken } = await login(env.app, 'admin@test.local');
    const tampered = accessToken.slice(0, -4) + 'AAAA';
    expect((await env.app.inject({ method: 'GET', url: '/api/v1/auth/me', headers: bearer(tampered) })).statusCode).toBe(401);
  });

  it('rotates refresh tokens and revokes the chain when an old token is reused', async () => {
    const s1 = await login(env.app, 'admin@test.local');
    const r1 = await env.app.inject({ method: 'POST', url: '/api/v1/auth/refresh', payload: { refreshToken: s1.refreshToken } });
    expect(r1.statusCode).toBe(200);
    const s2 = r1.json();
    expect(s2.refreshToken).not.toBe(s1.refreshToken);
    const reuse = await env.app.inject({ method: 'POST', url: '/api/v1/auth/refresh', payload: { refreshToken: s1.refreshToken } });
    expect(reuse.statusCode).toBe(401);
    expect(reuse.json().error.code).toBe('refresh_token_reused');
    // the stolen-chain response also kills the newer token
    expect((await env.app.inject({ method: 'POST', url: '/api/v1/auth/refresh', payload: { refreshToken: s2.refreshToken } })).statusCode).toBe(401);
  });

  it('logout revokes the refresh token', async () => {
    const s = await login(env.app, 'admin@test.local');
    expect((await env.app.inject({ method: 'POST', url: '/api/v1/auth/logout', payload: { refreshToken: s.refreshToken } })).statusCode).toBe(204);
    expect((await env.app.inject({ method: 'POST', url: '/api/v1/auth/refresh', payload: { refreshToken: s.refreshToken } })).statusCode).toBe(401);
  });

  it('disabling an account blocks login and immediately invalidates existing access tokens', async () => {
    const adminTok = (await login(env.app, 'admin@test.local')).accessToken;
    const w = await login(env.app, 'worker@test.local');
    const res = await env.app.inject({ method: 'PATCH', url: `/api/v1/users/${w.user.id}`, headers: bearer(adminTok), payload: { status: 'disabled' } });
    expect(res.statusCode).toBe(200);
    expect((await env.app.inject({ method: 'GET', url: '/api/v1/poles', headers: bearer(w.accessToken) })).json().error.code).toBe('account_disabled');
    const relog = await env.app.inject({ method: 'POST', url: '/api/v1/auth/login', payload: { email: 'worker@test.local', password: TEST_PASSWORD } });
    expect(relog.statusCode).toBe(403);
    expect((await env.app.inject({ method: 'POST', url: '/api/v1/auth/refresh', payload: { refreshToken: w.refreshToken } })).statusCode).toBe(401);
    const auditRows = await env.db.query<{ action: string }>(`SELECT action FROM audit.audit_logs WHERE entity_type = 'user'`);
    expect(auditRows.map((r) => r.action)).toContain('user.disable');
  });

  it('prevents an admin from disabling their own account', async () => {
    const s = await login(env.app, 'admin@test.local');
    const res = await env.app.inject({ method: 'PATCH', url: `/api/v1/users/${s.user.id}`, headers: bearer(s.accessToken), payload: { status: 'disabled' } });
    expect(res.statusCode).toBe(400);
  });
});

describe('role-based access', () => {
  it('admin-only endpoints reject site workers with 403 and anonymous users with 401', async () => {
    const w = (await login(env.app, 'worker@test.local')).accessToken;
    expect((await env.app.inject({ method: 'GET', url: '/api/v1/users', headers: bearer(w) })).statusCode).toBe(403);
    expect((await env.app.inject({ method: 'POST', url: '/api/v1/poles', headers: bearer(w), payload: { poleCode: 'X', locationText: 'y' } })).statusCode).toBe(403);
    expect((await env.app.inject({ method: 'GET', url: '/api/v1/poles' })).statusCode).toBe(401);
  });

  it('site workers only see poles (and alerts) in their assigned sites', async () => {
    const admin = (await login(env.app, 'admin@test.local')).accessToken;
    const a = await createPole(env.app, admin, { poleCode: 'A-1', locationText: 'Site A pole', siteId: siteA, latitude: 17.44, longitude: 78.35 });
    const b = await createPole(env.app, admin, { poleCode: 'B-1', locationText: 'Site B pole', siteId: siteB, latitude: 17.40, longitude: 78.47 });
    await ingest(env.app, b, { readings: { pm10_inlet: 1 } }); // creates a partial alert on site B
    const w = (await login(env.app, 'worker@test.local')).accessToken;

    const list = (await env.app.inject({ method: 'GET', url: '/api/v1/poles', headers: bearer(w) })).json();
    expect(list.poles.map((p: { poleCode: string }) => p.poleCode)).toEqual(['A-1']);
    expect(list.poles[0].deviceId).toBeUndefined(); // device identifiers are admin-only
    expect((await env.app.inject({ method: 'GET', url: `/api/v1/poles/${b.id}`, headers: bearer(w) })).statusCode).toBe(404);
    expect((await env.app.inject({ method: 'GET', url: `/api/v1/poles/${a.id}`, headers: bearer(w) })).statusCode).toBe(200);
    expect((await env.app.inject({ method: 'GET', url: '/api/v1/alerts', headers: bearer(w) })).json().alerts).toHaveLength(0);
    expect((await env.app.inject({ method: 'GET', url: '/api/v1/alerts', headers: bearer(admin) })).json().alerts).toHaveLength(1);

    const adminList = (await env.app.inject({ method: 'GET', url: '/api/v1/poles', headers: bearer(admin) })).json();
    expect(adminList.total).toBe(2);
  });

  it('nearby search returns in-scope poles sorted by distance, within the radius', async () => {
    const admin = (await login(env.app, 'admin@test.local')).accessToken;
    await createPole(env.app, admin, { poleCode: 'FAR', locationText: 'far', siteId: siteA, latitude: 17.50, longitude: 78.35 });
    await createPole(env.app, admin, { poleCode: 'NEAR', locationText: 'near', siteId: siteA, latitude: 17.441, longitude: 78.351 });
    await createPole(env.app, admin, { poleCode: 'NOCOORD', locationText: 'no coordinates', siteId: siteA });
    const w = (await login(env.app, 'worker@test.local')).accessToken;
    const res = await env.app.inject({ method: 'POST', url: '/api/v1/poles/nearby', headers: bearer(w), payload: { latitude: 17.44, longitude: 78.35, radiusKm: 10 } });
    const poles = res.json().poles;
    expect(poles.map((p: { poleCode: string }) => p.poleCode)).toEqual(['NEAR', 'FAR']);
    expect(poles[0].distanceKm).toBeLessThan(0.2);
    const small = await env.app.inject({ method: 'POST', url: '/api/v1/poles/nearby', headers: bearer(w), payload: { latitude: 17.44, longitude: 78.35, radiusKm: 1 } });
    expect(small.json().poles.map((p: { poleCode: string }) => p.poleCode)).toEqual(['NEAR']);
  });

  it('pole create/update is audited and filters + search work', async () => {
    const admin = (await login(env.app, 'admin@test.local')).accessToken;
    const p = await createPole(env.app, admin, { poleCode: 'S-77', locationText: 'Main gate north', siteId: siteA });
    await ingest(env.app, p, { readings: ALL });
    await createPole(env.app, admin, { poleCode: 'S-78', locationText: 'Car park', siteId: siteA });
    const q = (await env.app.inject({ method: 'GET', url: '/api/v1/poles?q=gate', headers: bearer(admin) })).json();
    expect(q.poles.map((x: { poleCode: string }) => x.poleCode)).toEqual(['S-77']);
    const off = (await env.app.inject({ method: 'GET', url: '/api/v1/poles?status=offline', headers: bearer(admin) })).json();
    expect(off.poles.map((x: { poleCode: string }) => x.poleCode)).toEqual(['S-78']);
    const actions = await env.db.query<{ action: string }>(`SELECT action FROM audit.audit_logs ORDER BY id`);
    expect(actions.map((a) => a.action)).toEqual(['pole.create', 'pole.create']);
    expect(JSON.stringify(await env.db.query('SELECT changes FROM audit.audit_logs'))).not.toMatch(/deviceKey"\s*:\s*"[A-Za-z0-9_-]{20}/);
  });
});

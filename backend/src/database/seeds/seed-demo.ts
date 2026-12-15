/**
 * DEMO DATA ONLY — registers clearly-labelled demo sites, demo poles and demo accounts
 * for the IoT simulator. Nothing here is a real pole, location or measurement.
 *
 *   npm run seed:demo
 *
 * Writes (git-ignored):
 *   simulator/configuration/devices.local.json       device ids + keys for the simulator
 *   simulator/configuration/demo-accounts.local.json demo login credentials
 * Re-running rotates the demo device keys and demo account passwords.
 * Refuses to run when NODE_ENV=production unless ALLOW_DEMO_SEED=true.
 */
import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { randomSecret, sha256 } from '../../common/crypto.js';
import { PARAMETER_KEYS } from '../../common/parameters.js';
import { hashPassword } from '../../auth/password.js';
import { loadDotenv } from '../../config/env.js';
import { Db } from '../db.js';

loadDotenv();
if (process.env.NODE_ENV === 'production' && process.env.ALLOW_DEMO_SEED !== 'true') {
  console.error('Refusing to seed demo data in production (set ALLOW_DEMO_SEED=true to override).');
  process.exit(1);
}
const url = process.env.DATABASE_URL;
if (!url) { console.error('DATABASE_URL is not set'); process.exit(1); }

const here = dirname(fileURLToPath(import.meta.url));
const outDir = resolve(process.env.SIMULATOR_CONFIG_DIR ?? resolve(here, '..', '..', '..', '..', 'simulator', 'configuration'));

// Demo coordinates are synthetic points in the Hyderabad (Telangana) area, used only so the map
// can be demonstrated. They are flagged coordinates_verified = false and is_demo = true.
const SITES = [
  { code: 'DEMO-SITE-A', name: 'DEMO Site A (simulated)', lat: 17.4401, lng: 78.3489 },
  { code: 'DEMO-SITE-B', name: 'DEMO Site B (simulated)', lat: 17.4065, lng: 78.4772 },
];
const POLES = [
  { code: 'DEMO-A01', site: 0, dLat: 0.0012, dLng: 0.0008, scenario: 'healthy' },
  { code: 'DEMO-A02', site: 0, dLat: -0.0009, dLng: 0.0015, scenario: 'healthy' },
  { code: 'DEMO-A03', site: 0, dLat: 0.0021, dLng: -0.0011, scenario: 'partial' },
  { code: 'DEMO-A04', site: 0, dLat: -0.0018, dLng: -0.0019, scenario: 'offline-then-recover' },
  { code: 'DEMO-A05', site: 0, dLat: 0.0004, dLng: 0.0027, scenario: 'flaky-fans' },
  { code: 'DEMO-B01', site: 1, dLat: 0.0010, dLng: 0.0010, scenario: 'healthy' },
  { code: 'DEMO-B02', site: 1, dLat: -0.0014, dLng: 0.0006, scenario: 'offline' },
  { code: 'DEMO-B03', site: 1, dLat: 0.0007, dLng: -0.0021, scenario: 'bad-credentials' },
];
const DEMO_CONFIG = { freshnessSeconds: 30, expectedIntervalSeconds: 5 };

const db = new Db(url, { ssl: process.env.DATABASE_SSL === 'true' });
try {
  const devices: unknown[] = [];
  const accounts: Record<string, unknown>[] = [];
  await db.tx(async (c) => {
    const siteIds: string[] = [];
    for (const s of SITES) {
      const r = await c.query<{ id: string }>(
        `INSERT INTO iot.sites (code, name, description, latitude, longitude, is_demo)
         VALUES ($1, $2, 'Demo site for the IoT simulator — not a real location', $3, $4, true)
         ON CONFLICT (code) DO UPDATE SET name = EXCLUDED.name RETURNING id`,
        [s.code, s.name, s.lat, s.lng],
      );
      siteIds.push(r.rows[0]!.id);
    }
    for (const [i, p] of POLES.entries()) {
      const site = SITES[p.site]!;
      const key = randomSecret(32);
      const r = await c.query<{ id: string }>(
        `INSERT INTO iot.poles (pole_code, name, location_text, latitude, longitude, coordinates_verified, site_id, device_id,
                                device_key_hash, config, is_demo, installation_notes)
         VALUES ($1, $2, $3, $4, $5, false, $6, $7, $8, $9, true, 'Simulated demo pole')
         ON CONFLICT (pole_code) DO UPDATE SET device_key_hash = EXCLUDED.device_key_hash, device_key_rotated_at = now(),
                config = EXCLUDED.config, monitoring_enabled = true
         RETURNING id`,
        [p.code, `Demo pole ${i + 1}`, `DEMO — simulated location ${p.code} (${site.name})`, site.lat + p.dLat, site.lng + p.dLng,
          siteIds[p.site], `sim-${p.code.toLowerCase()}`, sha256(key), JSON.stringify(DEMO_CONFIG)],
      );
      await c.query(
        `INSERT INTO iot.pole_latest_state (pole_id, status, status_reason, missing_parameters, required_parameters, freshness_seconds)
         VALUES ($1, 'offline', 'never_reported', $2, $2, $3) ON CONFLICT (pole_id) DO NOTHING`,
        [r.rows[0]!.id, PARAMETER_KEYS, DEMO_CONFIG.freshnessSeconds],
      );
      devices.push({ poleCode: p.code, deviceId: `sim-${p.code.toLowerCase()}`, deviceKey: key, scenario: p.scenario, isDemo: true });
    }

    const users = [
      { email: 'demo.admin@iot-demo.test', name: 'Demo Administrator', role: 'admin', sites: [] as number[] },
      { email: 'demo.worker@iot-demo.test', name: 'Demo Site Worker (Site A)', role: 'site_worker', sites: [0] },
    ];
    for (const u of users) {
      const password = randomSecret(12);
      const r = await c.query<{ id: string }>(
        `INSERT INTO auth.users (name, email, password_hash, role) VALUES ($1, $2, $3, $4)
         ON CONFLICT (email) DO UPDATE SET password_hash = EXCLUDED.password_hash, status = 'active', password_changed_at = now()
         RETURNING id`,
        [u.name, u.email, await hashPassword(password), u.role],
      );
      const id = r.rows[0]!.id;
      await c.query('DELETE FROM auth.user_site_assignments WHERE user_id = $1', [id]);
      for (const s of u.sites) await c.query('INSERT INTO auth.user_site_assignments (user_id, site_id) VALUES ($1, $2)', [id, siteIds[s]]);
      accounts.push({ email: u.email, password, role: u.role, sites: u.sites.map((s) => SITES[s]!.code) });
    }
    await c.query(`INSERT INTO audit.audit_logs (action, entity_type, changes) VALUES ('demo.seed', 'system', $1)`,
      [JSON.stringify({ poles: POLES.length, sites: SITES.length })]);
  });

  mkdirSync(outDir, { recursive: true });
  writeFileSync(resolve(outDir, 'devices.local.json'), JSON.stringify({ warning: 'DEMO device credentials — do not commit', devices }, null, 2));
  writeFileSync(resolve(outDir, 'demo-accounts.local.json'), JSON.stringify({ warning: 'DEMO accounts — do not commit', accounts }, null, 2));
  console.log(`Seeded ${SITES.length} demo sites, ${POLES.length} demo poles, ${accounts.length} demo accounts.`);
  console.log(`Device credentials → ${resolve(outDir, 'devices.local.json')}`);
  console.log(`Demo accounts      → ${resolve(outDir, 'demo-accounts.local.json')}`);
} finally {
  await db.close();
}

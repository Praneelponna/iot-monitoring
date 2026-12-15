/**
 * Creates the first administrator account (idempotent).
 *   ADMIN_EMAIL=ops@example.com ADMIN_NAME="Ops Admin" [ADMIN_PASSWORD=...] npm run seed:admin
 * If ADMIN_PASSWORD is not set a strong random password is generated and printed ONCE.
 */
import { randomSecret } from '../../common/crypto.js';
import { hashPassword } from '../../auth/password.js';
import { loadDotenv } from '../../config/env.js';
import { Db } from '../db.js';

loadDotenv();
const url = process.env.DATABASE_URL;
const email = process.env.ADMIN_EMAIL?.trim().toLowerCase();
if (!url || !email) {
  console.error('Set DATABASE_URL and ADMIN_EMAIL (optionally ADMIN_NAME, ADMIN_PASSWORD).');
  process.exit(1);
}
const db = new Db(url, { ssl: process.env.DATABASE_SSL === 'true' });
try {
  const existing = await db.one('SELECT id FROM auth.users WHERE email = $1', [email]);
  if (existing) {
    console.log(`Administrator ${email} already exists — nothing changed.`);
  } else {
    const generated = !process.env.ADMIN_PASSWORD;
    const password = process.env.ADMIN_PASSWORD ?? randomSecret(15);
    if (password.length < 10) throw new Error('ADMIN_PASSWORD must be at least 10 characters');
    await db.query(
      `INSERT INTO auth.users (name, email, password_hash, role) VALUES ($1, $2, $3, 'admin')`,
      [process.env.ADMIN_NAME ?? 'Administrator', email, await hashPassword(password)],
    );
    await db.query(`INSERT INTO audit.audit_logs (action, entity_type, entity_id, changes) VALUES ('user.seed_admin', 'user', $1, '{}')`, [email]);
    console.log(`Created administrator ${email}`);
    if (generated) console.log(`Generated password (shown once, change it after first login): ${password}`);
  }
} finally {
  await db.close();
}

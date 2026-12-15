import pg from 'pg';
import { loadDotenv } from '../src/config/env.js';
import { migrate } from '../src/database/migrate.js';

/** Rebuilds the test database schema once per test run. Requires TEST_DATABASE_URL. */
export default async function setup() {
  loadDotenv();
  const url = process.env.TEST_DATABASE_URL;
  if (!url) throw new Error('TEST_DATABASE_URL must point at a disposable PostgreSQL database');
  if (!/test/i.test(new URL(url).pathname)) throw new Error('TEST_DATABASE_URL database name must contain "test" (safety guard)');
  const c = new pg.Client({ connectionString: url });
  await c.connect();
  await c.query('DROP SCHEMA IF EXISTS audit CASCADE; DROP SCHEMA IF EXISTS iot CASCADE; DROP SCHEMA IF EXISTS auth CASCADE; DROP TABLE IF EXISTS public.schema_migrations;');
  await c.end();
  await migrate(url);
}

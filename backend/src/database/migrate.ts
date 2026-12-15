import { createHash } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import pg from 'pg';

const here = dirname(fileURLToPath(import.meta.url));
/** backend/migrations — resolves the same from src/database and dist/database. */
export const MIGRATIONS_DIR = resolve(here, '..', '..', 'migrations');
const LOCK_KEY = 72_410_001; // advisory lock so concurrent instances never migrate twice

export interface MigrationResult { applied: string[]; skipped: string[] }

export async function migrate(connectionString: string, opts: { ssl?: boolean; log?: (m: string) => void } = {}): Promise<MigrationResult> {
  const log = opts.log ?? (() => undefined);
  const client = new pg.Client({ connectionString, ssl: opts.ssl ? { rejectUnauthorized: true } : undefined });
  await client.connect();
  const result: MigrationResult = { applied: [], skipped: [] };
  try {
    await client.query('SELECT pg_advisory_lock($1)', [LOCK_KEY]);
    await client.query(`CREATE TABLE IF NOT EXISTS public.schema_migrations (
      version text PRIMARY KEY, checksum text NOT NULL, applied_at timestamptz NOT NULL DEFAULT now())`);
    const done = new Map(
      (await client.query<{ version: string; checksum: string }>('SELECT version, checksum FROM public.schema_migrations'))
        .rows.map((r) => [r.version, r.checksum]),
    );
    const files = readdirSync(MIGRATIONS_DIR).filter((f) => /^\d{4}_.+\.sql$/.test(f)).sort();
    for (const file of files) {
      const sql = readFileSync(join(MIGRATIONS_DIR, file), 'utf8');
      const checksum = createHash('sha256').update(sql).digest('hex');
      const prior = done.get(file);
      if (prior) {
        if (prior !== checksum) throw new Error(`Migration ${file} was modified after being applied (checksum mismatch)`);
        result.skipped.push(file);
        continue;
      }
      log(`applying ${file}`);
      await client.query('BEGIN');
      try {
        await client.query(sql);
        await client.query('INSERT INTO public.schema_migrations (version, checksum) VALUES ($1, $2)', [file, checksum]);
        await client.query('COMMIT');
        result.applied.push(file);
      } catch (err) {
        await client.query('ROLLBACK');
        throw new Error(`Migration ${file} failed: ${(err as Error).message}`);
      }
    }
  } finally {
    await client.query('SELECT pg_advisory_unlock($1)', [LOCK_KEY]).catch(() => undefined);
    await client.end();
  }
  return result;
}

// CLI: `npm run migrate`
if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  const { loadDotenv } = await import('../config/env.js');
  loadDotenv();
  const url = process.env.DATABASE_URL;
  if (!url || /^YOUR_/.test(url)) {
    console.error('DATABASE_URL is not set');
    process.exit(1);
  }
  try {
    const r = await migrate(url, { ssl: process.env.DATABASE_SSL === 'true', log: (m) => console.log(`[migrate] ${m}`) });
    console.log(`[migrate] done — ${r.applied.length} applied, ${r.skipped.length} already up to date`);
  } catch (err) {
    console.error(`[migrate] ${(err as Error).message}`);
    process.exit(1);
  }
}

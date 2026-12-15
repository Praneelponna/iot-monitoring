import pg from 'pg';
import type { Config } from '../config/env.js';

// int8 (bigint ids, counts) → JS number. Ids stay far below 2^53.
pg.types.setTypeParser(pg.types.builtins.INT8, (v) => Number(v));
// numeric → number (only used for aggregates)
pg.types.setTypeParser(pg.types.builtins.NUMERIC, (v) => Number(v));

export type Queryable = pg.Pool | pg.PoolClient;
export type Tx = pg.PoolClient;

export class Db {
  readonly pool: pg.Pool;

  constructor(connectionString: string, opts: { ssl?: boolean; max?: number } = {}) {
    this.pool = new pg.Pool({
      connectionString,
      max: opts.max ?? 10,
      ssl: opts.ssl ? { rejectUnauthorized: true } : undefined,
      idleTimeoutMillis: 30_000,
      connectionTimeoutMillis: 10_000,
      application_name: 'iot-pole-monitoring',
    });
  }

  static fromConfig(cfg: Config): Db {
    return new Db(cfg.DATABASE_URL, { ssl: cfg.DATABASE_SSL, max: cfg.DATABASE_POOL_MAX });
  }

  async query<T extends pg.QueryResultRow = pg.QueryResultRow>(text: string, params: unknown[] = []): Promise<T[]> {
    const res = await this.pool.query<T>(text, params);
    return res.rows;
  }

  async one<T extends pg.QueryResultRow = pg.QueryResultRow>(text: string, params: unknown[] = []): Promise<T | undefined> {
    const rows = await this.query<T>(text, params);
    return rows[0];
  }

  /** Runs `fn` in a transaction. Rolls back on any thrown error. */
  async tx<T>(fn: (client: Tx) => Promise<T>): Promise<T> {
    const client = await this.pool.connect();
    try {
      await client.query('BEGIN');
      const result = await fn(client);
      await client.query('COMMIT');
      return result;
    } catch (err) {
      await client.query('ROLLBACK').catch(() => undefined);
      throw err;
    } finally {
      client.release();
    }
  }

  async close(): Promise<void> {
    await this.pool.end();
  }
}

export async function q<T extends pg.QueryResultRow = pg.QueryResultRow>(
  c: Queryable,
  text: string,
  params: unknown[] = [],
): Promise<T[]> {
  const res = await c.query<T>(text, params);
  return res.rows;
}

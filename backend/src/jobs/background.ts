import type { FastifyBaseLogger } from 'fastify';
import type { Config } from '../config/env.js';
import type { Clock } from '../common/clock.js';
import type { Db } from '../database/db.js';
import type { AlertEngine, AlertRulesCache, PendingPush, PoleRef } from '../alerts/alert.engine.js';
import type { NotificationService } from '../notifications/notification.service.js';
import { poleLabel, type StatusService } from '../status/status.service.js';
import type { Metrics } from '../monitoring/metrics.js';

const SWEEP_LOCK = 72_410_002;
const RETENTION_LOCK = 72_410_003;

export interface JobDeps {
  db: Db; cfg: Config; clock: Clock; status: StatusService; alerts: AlertEngine; alertRules: AlertRulesCache;
  notifier: NotificationService; log: FastifyBaseLogger; metrics?: Metrics;
}

/** Runs `fn` only if this instance wins the advisory lock (one sweeper across all replicas). */
async function withLock(db: Db, key: number, fn: () => Promise<void>): Promise<boolean> {
  const client = await db.pool.connect();
  try {
    const got = (await client.query<{ ok: boolean }>('SELECT pg_try_advisory_lock($1) AS ok', [key])).rows[0]?.ok;
    if (!got) return false;
    try { await fn(); } finally { await client.query('SELECT pg_advisory_unlock($1)', [key]); }
    return true;
  } finally {
    client.release();
  }
}

/**
 * Periodic status sweep: data going stale is a *time* event (no packet arrives to trigger it),
 * so poles are re-evaluated on an interval to detect Partial / Offline.
 */
export async function runStatusSweep(d: JobDeps): Promise<{ evaluated: number; changed: number }> {
  let evaluated = 0;
  let changed = 0;
  const end = d.metrics?.sweepDuration.startTimer();
  await withLock(d.db, SWEEP_LOCK, async () => {
    for (const poleId of await d.status.sweepCandidates()) {
      try {
        const { outcome, pending } = await d.status.evaluate(poleId);
        evaluated++;
        if (outcome?.changed) { changed++; d.metrics?.transitions.inc({ to: outcome.result.status }); }
        d.notifier.dispatch(pending);
      } catch (err) {
        d.log.error({ err, poleId }, 'status evaluation failed');
      }
    }
    await runCommunicationCheck(d);
  });
  end?.();
  return { evaluated, changed };
}

/**
 * Device communication failure: repeated rejected submissions (bad credentials or invalid
 * payloads) from a registered device within the rule's window.
 */
export async function runCommunicationCheck(d: JobDeps): Promise<void> {
  const rule = (await d.alertRules.all()).get('device_communication_failure');
  if (!rule?.enabled) return;
  const threshold = Number(rule.settings.rejectionThreshold ?? 5);
  const windowSeconds = Number(rule.settings.windowSeconds ?? 600);
  const since = new Date(d.clock.now().getTime() - windowSeconds * 1000);

  const failing = await d.db.query<{ pole_id: string; pole_code: string; name: string | null; site_id: string | null; n: number; outcomes: string[] }>(
    `SELECT l.pole_id, p.pole_code, p.name, p.site_id, count(*)::int AS n, array_agg(DISTINCT l.outcome) AS outcomes
       FROM iot.device_ingestion_log l JOIN iot.poles p ON p.id = l.pole_id
      WHERE l.created_at >= $1 AND l.outcome IN ('rejected_auth', 'rejected_validation')
      GROUP BY l.pole_id, p.pole_code, p.name, p.site_id
     HAVING count(*) >= $2`,
    [since, threshold],
  );
  const open = await d.db.query<{ pole_id: string; pole_code: string; name: string | null; site_id: string | null }>(
    `SELECT a.pole_id, p.pole_code, p.name, p.site_id FROM iot.alerts a JOIN iot.poles p ON p.id = a.pole_id
      WHERE a.resolved_at IS NULL AND a.dedupe_key = 'device_communication_failure'`,
  );
  const failingIds = new Set(failing.map((f) => f.pole_id));
  const openIds = new Set(open.map((o) => o.pole_id));

  for (const f of failing) {
    if (openIds.has(f.pole_id)) continue;
    const ref: PoleRef = { id: f.pole_id, poleCode: f.pole_code, siteId: f.site_id, label: poleLabel(f.pole_code, f.name) };
    const pending: PendingPush = [];
    const what = f.outcomes.includes('rejected_auth') ? 'failed authentication' : 'invalid payloads';
    await d.db.tx((c) => d.alerts.raise(c, ref, {
      type: 'device_communication_failure', dedupeKey: 'device_communication_failure',
      message: `${ref.label}: ${f.n} rejected submissions (${what}) in the last ${Math.round(windowSeconds / 60)} min.`,
      metadata: { rejections: f.n, outcomes: f.outcomes, windowSeconds },
    }, pending));
    d.notifier.dispatch(pending);
  }
  // Resolve once the window passes with rejections below the threshold.
  for (const o of open) {
    if (failingIds.has(o.pole_id)) continue;
    const ref: PoleRef = { id: o.pole_id, poleCode: o.pole_code, siteId: o.site_id, label: poleLabel(o.pole_code, o.name) };
    await d.db.tx((c) => d.alerts.resolve(c, ref, ['device_communication_failure'], 'auto_recovered'));
  }
}

/** Deletes data past its retention period (readings, connectivity log, refresh tokens, deliveries). */
export async function runRetention(d: JobDeps): Promise<void> {
  await withLock(d.db, RETENTION_LOCK, async () => {
    const now = d.clock.now().getTime();
    const readingsBefore = new Date(now - d.cfg.READINGS_RETENTION_DAYS * 86_400_000);
    const logBefore = new Date(now - d.cfg.INGESTION_LOG_RETENTION_DAYS * 86_400_000);
    // Batched deletes keep locks and WAL bursts small on large tables.
    for (;;) {
      const r = await d.db.pool.query(
        `DELETE FROM iot.pole_readings WHERE id IN (
           SELECT id FROM iot.pole_readings WHERE received_at < $1 LIMIT 10000)
           AND id NOT IN (SELECT last_reading_id FROM iot.pole_latest_state WHERE last_reading_id IS NOT NULL)`,
        [readingsBefore],
      );
      if (!r.rowCount || r.rowCount < 10_000) break;
    }
    await d.db.query('DELETE FROM iot.device_ingestion_log WHERE created_at < $1', [logBefore]);
    await d.db.query('DELETE FROM iot.notification_deliveries WHERE created_at < $1', [logBefore]);
    await d.db.query(`DELETE FROM auth.refresh_tokens WHERE expires_at < now() - interval '7 days'`);
  });
}

export class BackgroundJobs {
  private timers: NodeJS.Timeout[] = [];
  private running = false;
  constructor(private readonly d: JobDeps) {}

  start(): void {
    const sweepMs = this.d.cfg.STATUS_SWEEP_INTERVAL_SECONDS * 1000;
    this.timers.push(setInterval(() => void this.tick(), sweepMs));
    this.timers.push(setInterval(() => void runRetention(this.d).catch((err) => this.d.log.error({ err }, 'retention failed')), 6 * 3600_000));
    setTimeout(() => void runRetention(this.d).catch((err) => this.d.log.error({ err }, 'retention failed')), 60_000).unref();
    for (const t of this.timers) t.unref();
  }

  private async tick(): Promise<void> {
    if (this.running) return; // never overlap sweeps
    this.running = true;
    try { await runStatusSweep(this.d); } catch (err) { this.d.log.error({ err }, 'status sweep failed'); } finally { this.running = false; }
  }

  stop(): void {
    for (const t of this.timers) clearInterval(t);
    this.timers = [];
  }
}

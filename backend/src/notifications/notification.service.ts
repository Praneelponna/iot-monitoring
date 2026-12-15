import type { FastifyBaseLogger } from 'fastify';
import type { Db } from '../database/db.js';
import { SEVERITY_RANK, type Severity } from '../alerts/alert.engine.js';
import type { Metrics } from '../monitoring/metrics.js';
import type { PushProvider } from './push.provider.js';

interface AlertForPush {
  id: string; type: string; severity: Severity; message: string; pole_id: string; pole_code: string; site_id: string | null;
  notification_state: string;
}

interface Recipient { user_id: string; token_id: string; token: string; push_enabled: boolean; min_severity: Severity; muted_types: string[] }

const TITLES: Record<string, (code: string) => string> = {
  pole_offline: (c) => `Pole ${c} is OFFLINE`,
  pole_partial: (c) => `Pole ${c} is PARTIAL`,
  pole_recovered: (c) => `Pole ${c} recovered`,
  missing_sensor_data: (c) => `Pole ${c}: sensor data missing`,
  device_communication_failure: (c) => `Pole ${c}: communication problem`,
  pm_threshold: (c) => `Pole ${c}: PM threshold exceeded`,
};

/**
 * Delivers push notifications for alerts after their transaction commits.
 * Recipients: active admins (all poles) + active site workers assigned to the pole's site,
 * filtered by each user's notification preferences.
 */
export class NotificationService {
  private inflight = new Set<Promise<void>>();

  constructor(
    private readonly db: Db,
    private readonly provider: PushProvider,
    private readonly log: FastifyBaseLogger | Console,
    private readonly metrics?: Metrics,
  ) {}

  get providerName(): string { return this.provider.name; }

  /** Fire-and-forget; failures are logged and recorded, never thrown into the ingestion path. */
  dispatch(alertIds: string[]): void {
    for (const id of alertIds) {
      const p = this.deliver(id)
        .catch((err) => this.log.error({ err, alertId: id }, 'push dispatch failed'))
        .finally(() => this.inflight.delete(p));
      this.inflight.add(p);
    }
  }

  /** Resolves when all in-flight deliveries finish (tests, graceful shutdown). */
  async idle(): Promise<void> {
    while (this.inflight.size) await Promise.allSettled([...this.inflight]);
  }

  async recipientsFor(siteId: string | null): Promise<Recipient[]> {
    return this.db.query<Recipient>(
      `SELECT u.id AS user_id, t.id AS token_id, t.token,
              COALESCE(np.push_enabled, true) AS push_enabled,
              COALESCE(np.min_severity, 'info') AS min_severity,
              COALESCE(np.muted_types, '{}') AS muted_types
         FROM auth.users u
         JOIN iot.notification_tokens t ON t.user_id = u.id
         LEFT JOIN iot.notification_preferences np ON np.user_id = u.id
        WHERE u.status = 'active'
          AND (u.role = 'admin'
               OR ($1::uuid IS NOT NULL AND EXISTS (
                     SELECT 1 FROM auth.user_site_assignments a WHERE a.user_id = u.id AND a.site_id = $1::uuid)))`,
      [siteId],
    );
  }

  private async deliver(alertId: string): Promise<void> {
    const alert = await this.db.one<AlertForPush>(
      `SELECT a.id, a.type, a.severity, a.message, a.pole_id, a.notification_state, p.pole_code, p.site_id
         FROM iot.alerts a JOIN iot.poles p ON p.id = a.pole_id WHERE a.id = $1`,
      [alertId],
    );
    if (!alert || alert.notification_state !== 'pending') return;

    const recipients = (await this.recipientsFor(alert.site_id)).filter((r) =>
      r.push_enabled && SEVERITY_RANK[alert.severity] >= SEVERITY_RANK[r.min_severity] && !r.muted_types.includes(alert.type));

    if (!recipients.length) return this.finish(alertId, 'no_recipients');

    if (!this.provider.configured) {
      await this.recordDeliveries(alertId, recipients.map((r) => ({ r, status: 'skipped_not_configured', error: null })));
      return this.finish(alertId, 'not_configured');
    }

    const title = (TITLES[alert.type] ?? ((c: string) => `Pole ${c}`))(alert.pole_code);
    const results = await this.provider.send(recipients.map((r) => r.token), {
      title,
      body: alert.message,
      critical: alert.severity === 'critical',
      data: { alertId: alert.id, poleId: alert.pole_id, poleCode: alert.pole_code, type: alert.type, severity: alert.severity, dedupeTag: `${alert.pole_id}:${alert.type}` },
    });
    const byToken = new Map(results.map((r) => [r.token, r]));
    const rows = recipients.map((r) => {
      const res = byToken.get(r.token);
      return { r, status: res?.ok ? 'sent' : res?.invalidToken ? 'token_invalid' : 'failed', error: res?.error ?? null };
    });
    await this.recordDeliveries(alertId, rows);
    const invalid = rows.filter((x) => x.status === 'token_invalid').map((x) => x.r.token_id);
    if (invalid.length) await this.db.query('DELETE FROM iot.notification_tokens WHERE id = ANY($1::uuid[])', [invalid]);
    const sent = rows.filter((x) => x.status === 'sent').length;
    return this.finish(alertId, sent === rows.length ? 'sent' : sent > 0 ? 'partial_failure' : 'failed');
  }

  private async recordDeliveries(alertId: string, rows: { r: Recipient; status: string; error: string | null }[]): Promise<void> {
    if (!rows.length) return;
    const values: unknown[] = [];
    const tuples = rows.map((x, i) => {
      values.push(alertId, x.r.user_id, x.r.token_id, x.status, x.error);
      const b = i * 5;
      return `($${b + 1}, $${b + 2}, $${b + 3}, $${b + 4}, $${b + 5})`;
    });
    await this.db.query(
      `INSERT INTO iot.notification_deliveries (alert_id, user_id, token_id, status, error) VALUES ${tuples.join(', ')}`,
      values,
    );
  }

  private async finish(alertId: string, state: string): Promise<void> {
    this.metrics?.alerts.inc({ state });
    await this.db.query(`UPDATE iot.alerts SET notification_state = $2 WHERE id = $1 AND notification_state = 'pending'`, [alertId, state]);
  }
}

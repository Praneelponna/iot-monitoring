import type { Db, Queryable, Tx } from '../database/db.js';
import type { Clock } from '../common/clock.js';
import type { EventBus } from '../realtime/event-bus.js';
import type { ParamKey, PoleStatus } from '../common/parameters.js';

export type AlertType =
  | 'pole_offline' | 'pole_partial' | 'pole_recovered' | 'missing_sensor_data' | 'device_communication_failure' | 'pm_threshold';
export type Severity = 'critical' | 'warning' | 'info';
export const SEVERITY_RANK: Record<Severity, number> = { info: 0, warning: 1, critical: 2 };

export interface AlertRule {
  type: AlertType;
  enabled: boolean;
  severity: Severity;
  push: boolean;
  cooldownSeconds: number;
  settings: Record<string, unknown>;
}

export interface PoleRef { id: string; poleCode: string; siteId: string | null; label: string }

export interface AlertRow {
  id: string; pole_id: string; type: AlertType; severity: Severity; message: string; dedupe_key: string;
  metadata: Record<string, unknown>; occurrence_count: number; created_at: Date; last_occurred_at: Date;
  acknowledged_at: Date | null; acknowledged_by: string | null; resolved_at: Date | null; resolved_by: string | null;
  resolution: string | null; resolution_note: string | null; notification_state: string;
  pole_code?: string; site_id?: string | null; pole_name?: string | null; location_text?: string;
  acknowledged_by_name?: string | null; resolved_by_name?: string | null;
}

export function toAlertDto(a: AlertRow) {
  return {
    id: a.id,
    poleId: a.pole_id,
    poleCode: a.pole_code ?? null,
    poleName: a.pole_name ?? null,
    locationText: a.location_text ?? null,
    siteId: a.site_id ?? null,
    type: a.type,
    severity: a.severity,
    message: a.message,
    metadata: a.metadata,
    occurrenceCount: a.occurrence_count,
    createdAt: a.created_at.toISOString(),
    lastOccurredAt: a.last_occurred_at.toISOString(),
    acknowledgedAt: a.acknowledged_at?.toISOString() ?? null,
    acknowledgedBy: a.acknowledged_by ? { id: a.acknowledged_by, name: a.acknowledged_by_name ?? null } : null,
    resolvedAt: a.resolved_at?.toISOString() ?? null,
    resolvedBy: a.resolved_by ? { id: a.resolved_by, name: a.resolved_by_name ?? null } : null,
    resolution: a.resolution,
    resolutionNote: a.resolution_note,
    notificationState: a.notification_state,
    state: a.resolved_at ? 'resolved' : a.acknowledged_at ? 'acknowledged' : 'open',
  };
}
export type AlertDto = ReturnType<typeof toAlertDto>;

/** Alerts created inside a transaction that still need a push notification after COMMIT. */
export type PendingPush = string[];

const PARAM_LABEL: Record<ParamKey, string> = {
  pm10_inlet: 'PM10 Inlet', pm10_outlet: 'PM10 Outlet', pm25_inlet: 'PM2.5 Inlet',
  pm25_outlet: 'PM2.5 Outlet', fan_in: 'Fan In', fan_out: 'Fan Out',
};
export const paramLabel = (k: string) => PARAM_LABEL[k as ParamKey] ?? k;

export class AlertRulesCache {
  private cache: { at: number; rules: Map<AlertType, AlertRule> } | null = null;
  constructor(private readonly db: Db, private readonly ttlMs = 15_000) {}

  async all(): Promise<Map<AlertType, AlertRule>> {
    if (this.cache && Date.now() - this.cache.at < this.ttlMs) return this.cache.rules;
    const rows = await this.db.query<{ type: AlertType; enabled: boolean; severity: Severity; push: boolean; cooldown_seconds: number; settings: Record<string, unknown> }>(
      'SELECT type, enabled, severity, push, cooldown_seconds, settings FROM iot.alert_rules',
    );
    const rules = new Map(rows.map((r) => [r.type, {
      type: r.type, enabled: r.enabled, severity: r.severity, push: r.push, cooldownSeconds: r.cooldown_seconds, settings: r.settings,
    }]));
    this.cache = { at: Date.now(), rules };
    return rules;
  }
  invalidate(): void { this.cache = null; }
}

/**
 * Creates, updates and resolves alerts. All writes happen inside the caller's transaction
 * so alert state never disagrees with pole status. Push delivery happens after COMMIT.
 *
 * Anti-spam:
 *  - Dedupe: one unresolved alert per (pole, dedupe key) — enforced by a unique partial index.
 *    Repeats increment occurrence_count instead of creating new alerts or pushes.
 *  - Cooldown: an alert re-raised within the rule's cooldown after being resolved is recorded
 *    but not pushed (flapping protection).
 *  - Recovery pushes are only sent when the user was actually notified of the problem.
 */
export class AlertEngine {
  constructor(private readonly rules: AlertRulesCache, private readonly bus: EventBus, private readonly clock: Clock) {}

  async openKeys(c: Queryable, poleId: string): Promise<Set<string>> {
    const r = await c.query<{ dedupe_key: string }>('SELECT dedupe_key FROM iot.alerts WHERE pole_id = $1 AND resolved_at IS NULL', [poleId]);
    return new Set(r.rows.map((x) => x.dedupe_key));
  }

  async raise(
    c: Tx,
    pole: PoleRef,
    input: { type: AlertType; dedupeKey: string; message: string; metadata?: Record<string, unknown> },
    pending: PendingPush,
  ): Promise<AlertRow | null> {
    const rule = (await this.rules.all()).get(input.type);
    if (!rule?.enabled) return null;
    const now = this.clock.now();
    const res = await c.query<AlertRow & { inserted: boolean; prev_message: string | null }>(
      `WITH prev AS (
         SELECT message FROM iot.alerts WHERE pole_id = $1 AND dedupe_key = $4 AND resolved_at IS NULL
       )
       INSERT INTO iot.alerts (pole_id, type, severity, message, dedupe_key, metadata, created_at, last_occurred_at)
       VALUES ($1, $2, $3, $5, $4, $6, $7, $7)
       ON CONFLICT (pole_id, dedupe_key) WHERE resolved_at IS NULL
       DO UPDATE SET occurrence_count = iot.alerts.occurrence_count + 1,
                     last_occurred_at = EXCLUDED.last_occurred_at,
                     message = EXCLUDED.message,
                     metadata = EXCLUDED.metadata
       RETURNING iot.alerts.*, (xmax = 0) AS inserted, (SELECT message FROM prev) AS prev_message`,
      [pole.id, input.type, rule.severity, input.dedupeKey, input.message, JSON.stringify(input.metadata ?? {}), now],
    );
    const row = res.rows[0]!;
    if (row.inserted) {
      let state = 'pending';
      if (!rule.push) state = 'suppressed_rule';
      else if (rule.cooldownSeconds > 0) {
        const recent = await c.query(
          `SELECT 1 FROM iot.alerts WHERE pole_id = $1 AND dedupe_key = $2 AND id <> $3
             AND resolved_at IS NOT NULL AND resolved_at > $4 LIMIT 1`,
          [pole.id, input.dedupeKey, row.id, new Date(now.getTime() - rule.cooldownSeconds * 1000)],
        );
        if (recent.rowCount) state = 'suppressed_cooldown';
      }
      if (state !== 'pending') await c.query('UPDATE iot.alerts SET notification_state = $2 WHERE id = $1', [row.id, state]);
      else pending.push(row.id);
      row.notification_state = state;
      await this.publish(c, 'alert.created', pole, row);
    } else if (row.prev_message !== row.message) {
      await this.publish(c, 'alert.updated', pole, row);
    }
    return row;
  }

  async resolve(
    c: Tx,
    pole: PoleRef,
    dedupeKeys: string[],
    resolution: 'auto_recovered' | 'superseded',
  ): Promise<AlertRow[]> {
    if (!dedupeKeys.length) return [];
    const res = await c.query<AlertRow>(
      `UPDATE iot.alerts SET resolved_at = $3, resolution = $4
        WHERE pole_id = $1 AND dedupe_key = ANY($2::text[]) AND resolved_at IS NULL
        RETURNING *`,
      [pole.id, dedupeKeys, this.clock.now(), resolution],
    );
    for (const row of res.rows) await this.publish(c, 'alert.resolved', pole, row);
    return res.rows;
  }

  /** Applies alert rules for a status transition (called inside the status transaction). */
  async onStatusTransition(
    c: Tx,
    pole: PoleRef,
    t: { previous: PoleStatus; previousReason: string; next: PoleStatus; reason: string; missing: string[] },
    open: Set<string>,
    pending: PendingPush,
  ): Promise<void> {
    const missingText = t.missing.map(paramLabel).join(', ');
    const sensorKeys = [...open].filter((k) => k.startsWith('missing_sensor_data:'));

    if (t.next === 'offline') {
      await this.resolve(c, pole, ['pole_partial', ...sensorKeys], 'superseded');
      const why = t.reason === 'connected_no_valid_parameters'
        ? 'the device is connecting but sending no valid parameters'
        : 'no parameters have been received within the monitoring window';
      await this.raise(c, pole, {
        type: 'pole_offline', dedupeKey: 'pole_offline',
        message: `${pole.label} is OFFLINE — ${why}.`,
        metadata: { previousStatus: t.previous, reason: t.reason, missingParameters: t.missing },
      }, pending);
      return;
    }

    if (t.next === 'partial') {
      if (t.previous === 'offline') await this.resolve(c, pole, ['pole_offline'], 'superseded');
      await this.raise(c, pole, {
        type: 'pole_partial', dedupeKey: 'pole_partial',
        message: `${pole.label} is PARTIAL — not receiving: ${missingText}.`,
        metadata: { previousStatus: t.previous, reason: t.reason, missingParameters: t.missing },
      }, pending);
      return;
    }

    // → active
    const resolved = await this.resolve(c, pole, ['pole_offline', 'pole_partial', ...sensorKeys], 'auto_recovered');
    if (t.previousReason === 'never_reported') return; // first report of a new pole is not a "recovery"
    const problemWasNotified = resolved.some((a) =>
      (a.type === 'pole_offline' || a.type === 'pole_partial') && !['suppressed_cooldown', 'suppressed_rule'].includes(a.notification_state));
    const rule = (await this.rules.all()).get('pole_recovered');
    if (!rule?.enabled) return;
    const now = this.clock.now();
    const state = !rule.push ? 'suppressed_rule' : problemWasNotified ? 'pending' : 'suppressed_cooldown';
    const res = await c.query<AlertRow>(
      `INSERT INTO iot.alerts (pole_id, type, severity, message, dedupe_key, metadata, created_at, last_occurred_at,
                               resolved_at, resolution, notification_state)
       VALUES ($1, 'pole_recovered', $2, $3, 'pole_recovered', $4, $5, $5, $5, 'auto_recovered', $6)
       RETURNING *`,
      [pole.id, rule.severity, `${pole.label} has RECOVERED — all required parameters are being received again.`,
        JSON.stringify({ previousStatus: t.previous }), now, state],
    );
    const row = res.rows[0]!;
    if (state === 'pending') pending.push(row.id);
    await this.publish(c, 'alert.created', pole, row);
  }

  /**
   * Missing-sensor alerts: a required parameter missing for longer than the rule's
   * `afterSeconds` while the pole is PARTIAL (persistent sensor fault needing maintenance).
   */
  async evaluateMissingSensors(
    c: Tx,
    pole: PoleRef,
    s: { status: PoleStatus; missing: string[]; fresh: string[]; paramLastSeen: Record<string, string>; statusChangedAt: Date },
    open: Set<string>,
    pending: PendingPush,
  ): Promise<void> {
    const rule = (await this.rules.all()).get('missing_sensor_data');
    const toResolve = s.fresh.map((k) => `missing_sensor_data:${k}`).filter((k) => open.has(k));
    if (toResolve.length) await this.resolve(c, pole, toResolve, 'auto_recovered');
    if (!rule?.enabled || s.status !== 'partial') return;
    const afterMs = Number(rule.settings.afterSeconds ?? 900) * 1000;
    const now = this.clock.now().getTime();
    for (const key of s.missing) {
      const dedupe = `missing_sensor_data:${key}`;
      if (open.has(dedupe)) continue;
      const since = s.paramLastSeen[key] ? new Date(s.paramLastSeen[key]!).getTime() : s.statusChangedAt.getTime();
      if (now - since < afterMs) continue;
      await this.raise(c, pole, {
        type: 'missing_sensor_data', dedupeKey: dedupe,
        message: `${pole.label}: no ${paramLabel(key)} data for over ${Math.round(afterMs / 60000)} min while other parameters arrive.`,
        metadata: { parameter: key, lastSeenAt: s.paramLastSeen[key] ?? null },
      }, pending);
      open.add(dedupe);
    }
  }

  /** PM threshold alerts — only when an administrator has configured approved thresholds. */
  async evaluateThresholds(c: Tx, pole: PoleRef, values: Partial<Record<ParamKey, number | null>>, open: Set<string>, pending: PendingPush): Promise<void> {
    const rule = (await this.rules.all()).get('pm_threshold');
    if (!rule?.enabled) return;
    const thresholds = (rule.settings.thresholds ?? {}) as Partial<Record<ParamKey, number>>;
    for (const [key, limit] of Object.entries(thresholds)) {
      if (typeof limit !== 'number') continue;
      const v = values[key as ParamKey];
      if (v === null || v === undefined) continue;
      const dedupe = `pm_threshold:${key}`;
      if (v > limit && !open.has(dedupe)) {
        await this.raise(c, pole, {
          type: 'pm_threshold', dedupeKey: dedupe,
          message: `${pole.label}: ${paramLabel(key)} reading ${v} is above the configured threshold ${limit}.`,
          metadata: { parameter: key, value: v, threshold: limit },
        }, pending);
        open.add(dedupe);
      } else if (v <= limit && open.has(dedupe)) {
        await this.resolve(c, pole, [dedupe], 'auto_recovered');
        open.delete(dedupe);
      }
    }
  }

  private async publish(c: Queryable, type: 'alert.created' | 'alert.updated' | 'alert.resolved', pole: PoleRef, row: AlertRow) {
    await this.bus.publish(c, {
      type, poleId: pole.id, siteId: pole.siteId,
      data: toAlertDto({ ...row, pole_code: pole.poleCode, site_id: pole.siteId }) as unknown as Record<string, unknown>,
    });
  }
}

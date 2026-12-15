import type { Config } from '../config/env.js';
import type { Clock } from '../common/clock.js';
import type { Db, Tx } from '../database/db.js';
import type { PoleStatus } from '../common/parameters.js';
import type { EventBus } from '../realtime/event-bus.js';
import { paramLabel, type AlertEngine, type PendingPush, type PoleRef } from '../alerts/alert.engine.js';
import type { ParametersService } from '../parameters/parameters.service.js';
import type { PoleConfig } from '../poles/pole.mapper.js';
import { evaluateStatus, normaliseRequired, sameMembers, type StatusResult } from './status.engine.js';

interface LockedRow {
  pole_id: string; pole_code: string; name: string | null; site_id: string | null; config: PoleConfig;
  monitoring_enabled: boolean;
  status: PoleStatus; status_reason: string; status_changed_at: Date; missing_parameters: string[]; required_parameters: string[];
  param_last_seen: Record<string, string>; last_contact_at: Date | null; freshness_seconds: number;
}

export interface EvaluationOutcome {
  poleId: string;
  previousStatus: PoleStatus;
  result: StatusResult;
  changed: boolean;
}

export const poleLabel = (code: string, name: string | null) => (name ? `Pole ${code} (${name})` : `Pole ${code}`);

/**
 * Applies the status engine to stored pole state and records the consequences
 * (status history, alerts, realtime events) atomically.
 */
export class StatusService {
  constructor(
    private readonly db: Db,
    private readonly cfg: Pick<Config, 'STATUS_FRESHNESS_SECONDS'>,
    private readonly parameters: ParametersService,
    private readonly alerts: AlertEngine,
    private readonly bus: EventBus,
    private readonly clock: Clock,
  ) {}

  async effectiveConfig(config: PoleConfig): Promise<{ required: string[]; freshnessSeconds: number }> {
    const required = normaliseRequired(config.requiredParameters?.length ? config.requiredParameters : await this.parameters.defaultRequired());
    const freshnessSeconds = config.freshnessSeconds ?? this.cfg.STATUS_FRESHNESS_SECONDS;
    return { required, freshnessSeconds };
  }

  /**
   * Evaluates one pole inside `c`. Locks the pole's state row (FOR UPDATE) so ingestion
   * and the periodic sweeper can never apply conflicting transitions.
   */
  async evaluateInTx(c: Tx, poleId: string, pending: PendingPush): Promise<EvaluationOutcome | null> {
    const row = (await c.query<LockedRow>(
      `SELECT s.pole_id, p.pole_code, p.name, p.site_id, p.config, p.monitoring_enabled,
              s.status, s.status_reason, s.status_changed_at, s.missing_parameters, s.required_parameters,
              s.param_last_seen, s.last_contact_at, s.freshness_seconds
         FROM iot.pole_latest_state s JOIN iot.poles p ON p.id = s.pole_id
        WHERE s.pole_id = $1
        FOR UPDATE OF s`,
      [poleId],
    )).rows[0];
    if (!row) return null;

    const now = this.clock.now();
    const { required, freshnessSeconds } = await this.effectiveConfig(row.config ?? {});
    const result = evaluateStatus({
      requiredParameters: required as never,
      paramLastSeen: row.param_last_seen ?? {},
      lastContactAt: row.last_contact_at,
      freshnessSeconds,
      now,
    });

    const pole: PoleRef = { id: row.pole_id, poleCode: row.pole_code, siteId: row.site_id, label: poleLabel(row.pole_code, row.name) };
    const changed = result.status !== row.status;
    const missingChanged = !sameMembers(result.missing, row.missing_parameters);
    const open = await this.alerts.openKeys(c, poleId);

    await c.query(
      `UPDATE iot.pole_latest_state
          SET status = $2, status_reason = $3, missing_parameters = $4, required_parameters = $5,
              freshness_seconds = $6, last_evaluated_at = $7, updated_at = $7,
              status_changed_at = CASE WHEN $8 THEN $7 ELSE status_changed_at END
        WHERE pole_id = $1`,
      [poleId, result.status, result.reason, result.missing, required, freshnessSeconds, now, changed],
    );

    if (changed) {
      await c.query(
        `INSERT INTO iot.pole_status_history (pole_id, previous_status, new_status, reason, missing_parameters, changed_at)
         VALUES ($1, $2, $3, $4, $5, $6)`,
        [poleId, row.status, result.status, result.reason, result.missing, now],
      );
      await this.alerts.onStatusTransition(c, pole, {
        previous: row.status, previousReason: row.status_reason, next: result.status, reason: result.reason, missing: result.missing,
      }, open, pending);
      await this.bus.publish(c, {
        type: 'pole.status.changed', poleId, siteId: row.site_id,
        data: {
          poleId, poleCode: row.pole_code, siteId: row.site_id, previousStatus: row.status, status: result.status,
          reason: result.reason, missingParameters: result.missing, changedAt: now.toISOString(),
        },
      });
    } else if (missingChanged && result.status === 'partial') {
      // Still partial but a different set of parameters is missing: update the open alert, no new push.
      await this.alerts.raise(c, pole, {
        type: 'pole_partial', dedupeKey: 'pole_partial',
        message: `${pole.label} is PARTIAL — not receiving: ${result.missing.map(paramLabel).join(', ')}.`,
        metadata: { reason: result.reason, missingParameters: result.missing },
      }, pending);
    }

    const refreshedOpen = changed ? await this.alerts.openKeys(c, poleId) : open;
    await this.alerts.evaluateMissingSensors(c, pole, {
      status: result.status, missing: result.missing, fresh: result.fresh,
      paramLastSeen: row.param_last_seen ?? {}, statusChangedAt: changed ? now : row.status_changed_at,
    }, refreshedOpen, pending);

    return { poleId, previousStatus: row.status, result, changed };
  }

  /** Convenience wrapper: own transaction, returns pushes to dispatch. */
  async evaluate(poleId: string): Promise<{ outcome: EvaluationOutcome | null; pending: PendingPush }> {
    const pending: PendingPush = [];
    const outcome = await this.db.tx((c) => this.evaluateInTx(c, poleId, pending));
    return { outcome, pending };
  }

  /**
   * Candidates for the periodic sweep: poles whose stored status/missing set no longer matches
   * what the engine computes *now* (data went stale), plus partial poles and poles with open
   * per-sensor alerts (time-based escalation / recovery).
   */
  async sweepCandidates(): Promise<string[]> {
    const rows = await this.db.query<LockedRow & { has_sensor_alerts: boolean }>(
      `SELECT s.pole_id, p.config, s.status, s.status_reason, s.missing_parameters, s.param_last_seen, s.last_contact_at,
              EXISTS (SELECT 1 FROM iot.alerts a WHERE a.pole_id = s.pole_id AND a.resolved_at IS NULL
                         AND a.dedupe_key LIKE 'missing_sensor_data:%') AS has_sensor_alerts
         FROM iot.pole_latest_state s JOIN iot.poles p ON p.id = s.pole_id
        WHERE p.monitoring_enabled`,
    );
    const now = this.clock.now();
    const out: string[] = [];
    for (const r of rows) {
      const { required, freshnessSeconds } = await this.effectiveConfig(r.config ?? {});
      const res = evaluateStatus({ requiredParameters: required as never, paramLastSeen: r.param_last_seen ?? {}, lastContactAt: r.last_contact_at, freshnessSeconds, now });
      if (res.status !== r.status || res.reason !== r.status_reason || !sameMembers(res.missing, r.missing_parameters)
        || res.status === 'partial' || r.has_sensor_alerts) {
        out.push(r.pole_id);
      }
    }
    return out;
  }
}

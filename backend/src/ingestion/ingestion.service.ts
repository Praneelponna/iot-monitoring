import type { Config } from '../config/env.js';
import type { Clock } from '../common/clock.js';
import { safeEqualHex, safeEqualString, sha256 } from '../common/crypto.js';
import type { Db, Tx } from '../database/db.js';
import { PARAMETER_KEYS, type ParamKey, type PoleStatus } from '../common/parameters.js';
import type { EventBus } from '../realtime/event-bus.js';
import type { AlertEngine, PendingPush, PoleRef } from '../alerts/alert.engine.js';
import type { NotificationService } from '../notifications/notification.service.js';
import type { ParametersService } from '../parameters/parameters.service.js';
import { POLE_COLUMNS, POLE_FROM, toStateDto, type PoleConfig, type PoleRow } from '../poles/pole.mapper.js';
import { poleLabel, type StatusService } from '../status/status.service.js';
import type { Metrics } from '../monitoring/metrics.js';
import { ReadingPayloadSchema, normaliseReading, type ReadingPayload } from './payload.js';

export interface DeviceCredentials {
  deviceId: string | undefined;
  /** Per-device secret issued when the pole is registered. */
  deviceKey?: string;
  /** Optional shared gateway key (IOT_INGESTION_API_KEY) for gateways submitting on behalf of devices. */
  gatewayKey?: string;
}

export interface IngestMeta { transport: string; remoteAddr?: string }

export type IngestResult =
  | {
      ok: true; duplicate: false; readingId: number; poleId: string; poleCode: string; receivedAt: string; effectiveTimestamp: string;
      validationStatus: string; notes: string[]; poleStatus: PoleStatus; missingParameters: string[];
    }
  | { ok: true; duplicate: true; poleId: string; poleCode: string; receivedAt: string }
  | { ok: false; httpStatus: 400 | 401 | 403; code: string; message: string; details?: unknown };

interface DevicePole {
  id: string; pole_code: string; name: string | null; site_id: string | null; device_key_hash: string;
  monitoring_enabled: boolean; config: PoleConfig;
}

const DEVICE_ID_RE = /^[A-Za-z0-9][A-Za-z0-9:._-]{2,127}$/;

/**
 * Transport-independent ingestion pipeline:
 *   authenticate → validate → store raw reading → merge latest state → evaluate status
 *   → alerts → realtime events (on commit) → push notifications (after commit)
 * Every transport adapter (HTTP now, MQTT later) calls `ingest()`.
 */
export class IngestionService {
  private unknownLogged = new Map<string, number>();

  constructor(
    private readonly db: Db,
    private readonly cfg: Pick<Config, 'IOT_INGESTION_API_KEY' | 'INGEST_MAX_CLOCK_SKEW_SECONDS' | 'INGEST_MAX_BACKFILL_SECONDS'>,
    private readonly parameters: ParametersService,
    private readonly status: StatusService,
    private readonly alerts: AlertEngine,
    private readonly bus: EventBus,
    private readonly notifier: NotificationService,
    private readonly clock: Clock,
    private readonly metrics?: Metrics,
  ) {}

  async authenticate(creds: DeviceCredentials, meta: IngestMeta): Promise<{ ok: true; pole: DevicePole } | Extract<IngestResult, { ok: false }>> {
    const deviceId = creds.deviceId?.trim();
    const fail = { ok: false as const, httpStatus: 401 as const, code: 'invalid_device_credentials', message: 'Invalid device credentials' };
    if (!deviceId || !DEVICE_ID_RE.test(deviceId)) return fail;

    const pole = await this.db.one<DevicePole>(
      'SELECT id, pole_code, name, site_id, device_key_hash, monitoring_enabled, config FROM iot.poles WHERE device_id = $1',
      [deviceId],
    );
    if (!pole) {
      await this.logUnknown(deviceId, meta);
      return fail;
    }
    const gatewayOk = !!(creds.gatewayKey && this.cfg.IOT_INGESTION_API_KEY && safeEqualString(creds.gatewayKey, this.cfg.IOT_INGESTION_API_KEY));
    const deviceOk = !!(creds.deviceKey && safeEqualHex(sha256(creds.deviceKey), pole.device_key_hash));
    if (!gatewayOk && !deviceOk) {
      await this.logOutcome(pole.id, deviceId, 'rejected_auth', creds.deviceKey || creds.gatewayKey ? 'key mismatch' : 'no key supplied', meta);
      return fail;
    }
    if (!pole.monitoring_enabled) {
      await this.logOutcome(pole.id, deviceId, 'rejected_disabled', 'monitoring disabled for this pole', meta);
      return { ok: false, httpStatus: 403, code: 'monitoring_disabled', message: 'Monitoring is disabled for this pole' };
    }
    return { ok: true, pole };
  }

  async ingest(creds: DeviceCredentials, body: unknown, meta: IngestMeta): Promise<IngestResult> {
    const timer = this.metrics?.ingestionLatency.startTimer();
    try {
      const auth = await this.authenticate(creds, meta);
      if (!auth.ok) { this.count(auth.code, meta); return auth; }
      return await this.ingestForPole(auth.pole, creds.deviceId!, body, meta);
    } finally {
      timer?.();
    }
  }

  /** Store-and-forward devices may submit up to 100 readings at once; each is processed in order. */
  async ingestBatch(creds: DeviceCredentials, items: unknown[], meta: IngestMeta): Promise<IngestResult[] | Extract<IngestResult, { ok: false }>> {
    const auth = await this.authenticate(creds, meta);
    if (!auth.ok) { this.count(auth.code, meta); return auth; }
    const out: IngestResult[] = [];
    for (const item of items) out.push(await this.ingestForPole(auth.pole, creds.deviceId!, item, meta));
    return out;
  }

  private async ingestForPole(pole: DevicePole, deviceId: string, body: unknown, meta: IngestMeta): Promise<IngestResult> {
    const parsed = ReadingPayloadSchema.safeParse(body);
    if (!parsed.success) {
      const details = parsed.error.issues.map((i) => ({ path: i.path.join('.'), message: i.message }));
      await this.logOutcome(pole.id, deviceId, 'rejected_validation', JSON.stringify(details).slice(0, 500), meta);
      this.count('rejected_validation', meta);
      return { ok: false, httpStatus: 400, code: 'invalid_payload', message: 'Payload failed validation', details };
    }
    const payload: ReadingPayload = parsed.data;
    const receivedAt = this.clock.now();
    const defs = await this.parameters.byKey();
    const { required } = await this.status.effectiveConfig(pole.config ?? {});
    const n = normaliseReading(payload, defs, required as ParamKey[], receivedAt, {
      maxClockSkewSeconds: this.cfg.INGEST_MAX_CLOCK_SKEW_SECONDS,
      maxBackfillSeconds: this.cfg.INGEST_MAX_BACKFILL_SECONDS,
    });

    const pending: PendingPush = [];
    const ref: PoleRef = { id: pole.id, poleCode: pole.pole_code, siteId: pole.site_id, label: poleLabel(pole.pole_code, pole.name) };

    const result = await this.db.tx(async (c): Promise<IngestResult> => {
      const ins = await c.query<{ id: number }>(
        `INSERT INTO iot.pole_readings
           (pole_id, pm10_inlet, pm10_outlet, pm25_inlet, pm25_outlet, fan_in, fan_out, received_at, device_ts, effective_ts,
            dedupe_key, validation_status, validation_notes, present_parameters, transport, raw_payload)
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16)
         ON CONFLICT (pole_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING
         RETURNING id`,
        [pole.id, n.values.pm10_inlet, n.values.pm10_outlet, n.values.pm25_inlet, n.values.pm25_outlet, n.values.fan_in, n.values.fan_out,
          receivedAt, n.deviceTs, n.effectiveTs, n.dedupeKey, n.validationStatus, n.notes, n.present, meta.transport, JSON.stringify(payload)],
      );
      const readingId = ins.rows[0]?.id;
      if (readingId === undefined) {
        return { ok: true, duplicate: true, poleId: pole.id, poleCode: pole.pole_code, receivedAt: receivedAt.toISOString() };
      }

      const isNewest = await this.mergeLatestState(c, pole.id, readingId, n, receivedAt);
      if (isNewest) {
        const open = await this.alerts.openKeys(c, pole.id);
        await this.alerts.evaluateThresholds(c, ref, n.values, open, pending);
      }
      const outcome = await this.status.evaluateInTx(c, pole.id, pending);

      const row = (await c.query<PoleRow>(`SELECT ${POLE_COLUMNS} ${POLE_FROM} WHERE p.id = $1`, [pole.id])).rows[0]!;
      await this.bus.publish(c, {
        type: 'pole.reading.updated', poleId: pole.id, siteId: pole.site_id,
        data: { poleId: pole.id, poleCode: pole.pole_code, siteId: pole.site_id, readingId, validationStatus: n.validationStatus, state: toStateDto(row, receivedAt) },
      });
      if (outcome?.changed) this.metrics?.transitions.inc({ to: outcome.result.status });

      return {
        ok: true, duplicate: false, readingId, poleId: pole.id, poleCode: pole.pole_code,
        receivedAt: receivedAt.toISOString(), effectiveTimestamp: n.effectiveTs.toISOString(),
        validationStatus: n.validationStatus, notes: n.notes,
        poleStatus: outcome?.result.status ?? row.status, missingParameters: outcome?.result.missing ?? row.missing_parameters,
      };
    });

    if (result.ok && result.duplicate) {
      await this.logOutcome(pole.id, deviceId, 'duplicate', n.dedupeKey, meta);
      this.count('duplicate', meta);
    } else {
      this.count('accepted', meta);
    }
    this.notifier.dispatch(pending);
    return result;
  }

  /**
   * Merges a reading into pole_latest_state per parameter: a value only replaces the stored one
   * when its timestamp is newer, so out-of-order / backfilled readings never overwrite live data.
   * Returns true when this reading is the newest data for the pole.
   */
  private async mergeLatestState(c: Tx, poleId: string, readingId: number, n: ReturnType<typeof normaliseReading>, receivedAt: Date): Promise<boolean> {
    const state = (await c.query<{ param_last_seen: Record<string, string>; last_reading_at: Date | null } & Record<ParamKey, number | null>>(
      `SELECT param_last_seen, last_reading_at, pm10_inlet, pm10_outlet, pm25_inlet, pm25_outlet, fan_in, fan_out
         FROM iot.pole_latest_state WHERE pole_id = $1 FOR UPDATE`,
      [poleId],
    )).rows[0];
    if (!state) throw new Error(`pole_latest_state missing for pole ${poleId}`);

    const seen = { ...(state.param_last_seen ?? {}) };
    const values: Record<ParamKey, number | null> = {
      pm10_inlet: state.pm10_inlet, pm10_outlet: state.pm10_outlet, pm25_inlet: state.pm25_inlet,
      pm25_outlet: state.pm25_outlet, fan_in: state.fan_in, fan_out: state.fan_out,
    };
    const ts = n.effectiveTs.getTime();
    for (const k of n.present) {
      const prev = seen[k] ? new Date(seen[k]!).getTime() : -Infinity;
      if (ts >= prev) { seen[k] = n.effectiveTs.toISOString(); values[k] = n.values[k]; }
    }
    const hasData = n.present.length > 0;
    const isNewest = hasData && (!state.last_reading_at || ts >= state.last_reading_at.getTime());

    await c.query(
      `UPDATE iot.pole_latest_state
          SET pm10_inlet = $2, pm10_outlet = $3, pm25_inlet = $4, pm25_outlet = $5, fan_in = $6, fan_out = $7,
              param_last_seen = $8,
              last_contact_at = GREATEST(COALESCE(last_contact_at, $9), $9),
              last_reading_at = CASE WHEN $10 THEN $11 ELSE last_reading_at END,
              last_reading_id = CASE WHEN $10 THEN $12 ELSE last_reading_id END,
              updated_at = $9
        WHERE pole_id = $1`,
      [poleId, ...PARAMETER_KEYS.map((k) => values[k]), JSON.stringify(seen), receivedAt, isNewest, n.effectiveTs, readingId],
    );
    return isNewest;
  }

  private count(outcome: string, meta: IngestMeta) {
    this.metrics?.ingestion.inc({ outcome, transport: meta.transport });
  }

  private async logOutcome(poleId: string | null, deviceId: string, outcome: string, detail: string | null, meta: IngestMeta) {
    await this.db.query(
      `INSERT INTO iot.device_ingestion_log (pole_id, device_id, outcome, detail, transport, remote_addr, created_at)
       VALUES ($1, $2, $3, $4, $5, $6, $7)`,
      [poleId, deviceId.slice(0, 128), outcome, detail, meta.transport, meta.remoteAddr ?? null, this.clock.now()],
    );
  }

  /** Unknown device ids are logged at most once per minute each, so floods cannot bloat the log. */
  private async logUnknown(deviceId: string, meta: IngestMeta) {
    const now = Date.now();
    const last = this.unknownLogged.get(deviceId);
    if (last && now - last < 60_000) return;
    if (this.unknownLogged.size > 10_000) this.unknownLogged.clear();
    this.unknownLogged.set(deviceId, now);
    await this.logOutcome(null, deviceId, 'rejected_unknown_device', 'device id not registered', meta);
  }
}

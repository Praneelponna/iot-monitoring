import type { FastifyRequest } from 'fastify';
import { z } from 'zod';
import { badRequest, conflict, notFound } from '../common/errors.js';
import type { Clock } from '../common/clock.js';
import { randomSecret, sha256 } from '../common/crypto.js';
import { PARAMETER_KEYS, type PoleStatus } from '../common/parameters.js';
import type { Db, Tx } from '../database/db.js';
import { audit } from '../audit/audit.service.js';
import { isAdmin, poleScope, type Principal } from '../auth/principal.js';
import type { EventBus } from '../realtime/event-bus.js';
import type { PendingPush } from '../alerts/alert.engine.js';
import type { NotificationService } from '../notifications/notification.service.js';
import type { StatusService } from '../status/status.service.js';
import { POLE_COLUMNS, POLE_FROM, toPoleDto, type PoleRow } from './pole.mapper.js';

const CODE_RE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/;
const DEVICE_RE = /^[A-Za-z0-9][A-Za-z0-9:._-]{2,127}$/;

export const PoleConfigSchema = z.object({
  requiredParameters: z.array(z.enum(PARAMETER_KEYS)).min(1).max(6).optional(),
  freshnessSeconds: z.number().int().min(10).max(7 * 86_400).optional(),
  expectedIntervalSeconds: z.number().int().min(1).max(86_400).optional(),
}).strict();

const coords = {
  latitude: z.number().min(-90).max(90).nullable().optional(),
  longitude: z.number().min(-180).max(180).nullable().optional(),
};

export const CreatePoleSchema = z.object({
  poleCode: z.string().trim().regex(CODE_RE, 'Pole ID may contain letters, digits, . _ - (max 64)'),
  name: z.string().trim().max(120).nullable().optional(),
  locationText: z.string().trim().min(1).max(300),
  ...coords,
  coordinatesVerified: z.boolean().optional(),
  siteId: z.uuid().nullable().optional(),
  deviceId: z.string().trim().regex(DEVICE_RE, 'Device id may contain letters, digits, : . _ - (3–128)').optional(),
  installationDate: z.iso.date().nullable().optional(),
  installationNotes: z.string().max(1000).nullable().optional(),
  config: PoleConfigSchema.optional(),
  monitoringEnabled: z.boolean().optional(),
  isDemo: z.boolean().optional(),
}).strict();

export const UpdatePoleSchema = CreatePoleSchema.omit({ poleCode: true, deviceId: true, isDemo: true }).partial().strict();

export const ListQuerySchema = z.object({
  status: z.enum(['all', 'active', 'partial', 'offline']).default('all'),
  q: z.string().trim().max(100).optional(),
  siteId: z.uuid().optional(),
  includeDisabled: z.enum(['true', 'false']).default('false').transform((v) => v === 'true'),
  sort: z.enum(['status', 'code', 'updated']).default('status'),
  limit: z.coerce.number().int().min(1).max(1000).default(500),
  offset: z.coerce.number().int().min(0).default(0),
});

const STATUS_ORDER = `CASE s.status WHEN 'offline' THEN 0 WHEN 'partial' THEN 1 ELSE 2 END`;

function checkCoords(lat: number | null | undefined, lng: number | null | undefined) {
  if ((lat === undefined) !== (lng === undefined) || (lat === null) !== (lng === null)) {
    throw badRequest('latitude and longitude must be provided together');
  }
}

export class PolesService {
  constructor(
    private readonly db: Db,
    private readonly status: StatusService,
    private readonly bus: EventBus,
    private readonly notifier: NotificationService,
    private readonly clock: Clock,
  ) {}

  async list(p: Principal, query: z.infer<typeof ListQuerySchema>) {
    const params: unknown[] = [];
    const where = [poleScope(p, 'p', params)];
    if (!query.includeDisabled || !isAdmin(p)) where.push('p.monitoring_enabled');
    if (query.status !== 'all') { params.push(query.status); where.push(`s.status = $${params.length}`); }
    if (query.siteId) { params.push(query.siteId); where.push(`p.site_id = $${params.length}`); }
    if (query.q) {
      params.push(`%${query.q.replace(/[\\%_]/g, (m) => `\\${m}`)}%`);
      const i = params.length;
      where.push(`(p.pole_code ILIKE $${i} OR p.name ILIKE $${i} OR p.location_text ILIKE $${i} OR st.name ILIKE $${i})`);
    }
    const order = query.sort === 'code' ? 'p.pole_code' : query.sort === 'updated' ? 's.last_reading_at DESC NULLS LAST, p.pole_code' : `${STATUS_ORDER}, p.pole_code`;
    const countParams = [...params];
    params.push(query.limit, query.offset);
    const [rows, total] = await Promise.all([
      this.db.query<PoleRow>(
        `SELECT ${POLE_COLUMNS} ${POLE_FROM} WHERE ${where.join(' AND ')} ORDER BY ${order} LIMIT $${params.length - 1} OFFSET $${params.length}`,
        params,
      ),
      this.db.one<{ n: number }>(`SELECT count(*)::int AS n ${POLE_FROM} WHERE ${where.join(' AND ')}`, countParams),
    ]);
    const now = this.clock.now();
    return { poles: rows.map((r) => toPoleDto(r, now, { admin: isAdmin(p) })), total: total?.n ?? 0, limit: query.limit, offset: query.offset, serverTime: now.toISOString() };
  }

  async getRow(p: Principal, id: string): Promise<PoleRow> {
    const params: unknown[] = [id];
    const scope = poleScope(p, 'p', params);
    const row = await this.db.one<PoleRow>(`SELECT ${POLE_COLUMNS} ${POLE_FROM} WHERE p.id = $1 AND ${scope}`, params);
    if (!row) throw notFound('Pole'); // also for out-of-scope poles: existence is not revealed
    return row;
  }

  async get(p: Principal, id: string) {
    return toPoleDto(await this.getRow(p, id), this.clock.now(), { admin: isAdmin(p) });
  }

  async summary(p: Principal) {
    const params: unknown[] = [];
    const scope = poleScope(p, 'p', params);
    const counts = await this.db.one<{ total: number; active: number; partial: number; offline: number }>(
      `SELECT count(*)::int AS total,
              count(*) FILTER (WHERE s.status = 'active')::int AS active,
              count(*) FILTER (WHERE s.status = 'partial')::int AS partial,
              count(*) FILTER (WHERE s.status = 'offline')::int AS offline
         FROM iot.poles p JOIN iot.pole_latest_state s ON s.pole_id = p.id
        WHERE p.monitoring_enabled AND ${scope}`,
      params,
    );
    const alerts = await this.db.one<{ total: number; critical: number; warning: number; info: number; unacknowledged: number }>(
      `SELECT count(*)::int AS total,
              count(*) FILTER (WHERE a.severity = 'critical')::int AS critical,
              count(*) FILTER (WHERE a.severity = 'warning')::int AS warning,
              count(*) FILTER (WHERE a.severity = 'info')::int AS info,
              count(*) FILTER (WHERE a.acknowledged_at IS NULL)::int AS unacknowledged
         FROM iot.alerts a JOIN iot.poles p ON p.id = a.pole_id
        WHERE a.resolved_at IS NULL AND ${scope}`,
      params,
    );
    return {
      poles: counts ?? { total: 0, active: 0, partial: 0, offline: 0 },
      unresolvedAlerts: alerts ?? { total: 0, critical: 0, warning: 0, info: 0, unacknowledged: 0 },
      serverTime: this.clock.now().toISOString(),
    };
  }

  /**
   * Poles with verified-or-registered coordinates within `radiusKm`, nearest first.
   * The caller's location is used only for this query: it is not stored or logged.
   */
  async nearby(p: Principal, lat: number, lng: number, radiusKm: number, limit: number) {
    const params: unknown[] = [lat, lng, radiusKm];
    const scope = poleScope(p, 'p', params);
    const dLat = radiusKm / 111.0;
    const dLng = radiusKm / (111.0 * Math.max(Math.cos((lat * Math.PI) / 180), 0.01));
    params.push(lat - dLat, lat + dLat, lng - dLng, lng + dLng, limit);
    const rows = await this.db.query<PoleRow>(
      `SELECT * FROM (
         SELECT ${POLE_COLUMNS},
                6371.0088 * 2 * asin(sqrt(
                  power(sin(radians(p.latitude - $1) / 2), 2) +
                  cos(radians($1)) * cos(radians(p.latitude)) * power(sin(radians(p.longitude - $2) / 2), 2))) AS distance_km
           ${POLE_FROM}
          WHERE p.monitoring_enabled AND p.latitude IS NOT NULL AND ${scope}
            AND p.latitude BETWEEN $${params.length - 4} AND $${params.length - 3}
            AND p.longitude BETWEEN $${params.length - 2} AND $${params.length - 1}
       ) x WHERE x.distance_km <= $3 ORDER BY x.distance_km LIMIT $${params.length}`,
      params,
    );
    const now = this.clock.now();
    return { poles: rows.map((r) => toPoleDto(r, now, { admin: isAdmin(p) })), radiusKm, serverTime: now.toISOString() };
  }

  async create(actor: Principal, req: FastifyRequest, input: z.infer<typeof CreatePoleSchema>) {
    checkCoords(input.latitude, input.longitude);
    const deviceKey = randomSecret(32);
    const deviceId = input.deviceId ?? input.poleCode;
    const pending: PendingPush = [];
    const id = await this.db.tx(async (c) => {
      const dup = await c.query('SELECT 1 FROM iot.poles WHERE pole_code = $1 OR device_id = $2', [input.poleCode, deviceId]);
      if (dup.rowCount) throw conflict('A pole with this Pole ID or device id already exists');
      if (input.siteId) await this.assertSite(c, input.siteId);
      const config = input.config ?? {};
      const eff = await this.status.effectiveConfig(config);
      const r = await c.query<{ id: string }>(
        `INSERT INTO iot.poles (pole_code, name, location_text, latitude, longitude, coordinates_verified, site_id, device_id, device_key_hash,
                                installation_date, installation_notes, config, monitoring_enabled, is_demo)
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14) RETURNING id`,
        [input.poleCode, input.name ?? null, input.locationText, input.latitude ?? null, input.longitude ?? null,
          input.coordinatesVerified ?? false, input.siteId ?? null, deviceId, sha256(deviceKey), input.installationDate ?? null,
          input.installationNotes ?? null, JSON.stringify(config), input.monitoringEnabled ?? true, input.isDemo ?? false],
      );
      const poleId = r.rows[0]!.id;
      await c.query(
        `INSERT INTO iot.pole_latest_state (pole_id, status, status_reason, status_changed_at, missing_parameters, required_parameters, freshness_seconds)
         VALUES ($1, 'offline', 'never_reported', $2, $3, $3, $4)`,
        [poleId, this.clock.now(), eff.required, eff.freshnessSeconds],
      );
      await audit(c, actor, req, { action: 'pole.create', entityType: 'pole', entityId: poleId, changes: { ...input, deviceId } });
      await this.publishMetadata(c, poleId, input.siteId ?? null, null);
      return poleId;
    });
    this.notifier.dispatch(pending);
    return { pole: await this.get(actor, id), deviceCredentials: { deviceId, deviceKey, note: 'Store this key securely — it is shown only once.' } };
  }

  async update(actor: Principal, req: FastifyRequest, id: string, patch: z.infer<typeof UpdatePoleSchema>) {
    if (patch.latitude !== undefined || patch.longitude !== undefined) checkCoords(patch.latitude, patch.longitude);
    const pending: PendingPush = [];
    await this.db.tx(async (c) => {
      const before = (await c.query<{ site_id: string | null; config: Record<string, unknown> }>('SELECT site_id, config FROM iot.poles WHERE id = $1 FOR UPDATE', [id])).rows[0];
      if (!before) throw notFound('Pole');
      if (patch.siteId) await this.assertSite(c, patch.siteId);
      const map: Record<string, [string, (v: unknown) => unknown]> = {
        name: ['name', (v) => v], locationText: ['location_text', (v) => v], latitude: ['latitude', (v) => v], longitude: ['longitude', (v) => v],
        coordinatesVerified: ['coordinates_verified', (v) => v], siteId: ['site_id', (v) => v], installationDate: ['installation_date', (v) => v],
        installationNotes: ['installation_notes', (v) => v], config: ['config', (v) => JSON.stringify(v)], monitoringEnabled: ['monitoring_enabled', (v) => v],
      };
      const sets: string[] = [];
      const params: unknown[] = [id];
      for (const [k, v] of Object.entries(patch)) {
        if (v === undefined || !map[k]) continue;
        const [col, conv] = map[k]!;
        params.push(conv(v));
        sets.push(`${col} = $${params.length}`);
      }
      if (sets.length) await c.query(`UPDATE iot.poles SET ${sets.join(', ')} WHERE id = $1`, params);
      await audit(c, actor, req, { action: 'pole.update', entityType: 'pole', entityId: id, changes: { before, patch } });
      if (patch.config !== undefined || patch.monitoringEnabled !== undefined) await this.status.evaluateInTx(c, id, pending);
      const siteId = patch.siteId !== undefined ? patch.siteId : before.site_id;
      await this.publishMetadata(c, id, siteId, before.site_id !== siteId ? before.site_id : null);
    });
    this.notifier.dispatch(pending);
    return this.get(actor, id);
  }

  async rotateKey(actor: Principal, req: FastifyRequest, id: string) {
    const deviceKey = randomSecret(32);
    const row = await this.db.tx(async (c) => {
      const r = await c.query<{ device_id: string }>(
        'UPDATE iot.poles SET device_key_hash = $2, device_key_rotated_at = now() WHERE id = $1 RETURNING device_id',
        [id, sha256(deviceKey)],
      );
      if (!r.rowCount) throw notFound('Pole');
      await audit(c, actor, req, { action: 'pole.rotate_device_key', entityType: 'pole', entityId: id });
      return r.rows[0]!;
    });
    return { deviceId: row.device_id, deviceKey, note: 'The previous key stops working immediately. Store this key securely — it is shown only once.' };
  }

  async readings(p: Principal, id: string, q: { from?: string; to?: string; resolution: 'auto' | 'raw' }) {
    await this.getRow(p, id);
    const to = q.to ? new Date(q.to) : this.clock.now();
    const from = q.from ? new Date(q.from) : new Date(to.getTime() - 24 * 3600_000);
    if (Number.isNaN(from.getTime()) || Number.isNaN(to.getTime()) || from >= to) throw badRequest('Invalid time range');
    const rangeSec = (to.getTime() - from.getTime()) / 1000;
    if (rangeSec > 400 * 86_400) throw badRequest('Time range too large (max 400 days)');
    const cols = PARAMETER_KEYS.join(', ');

    if (q.resolution === 'raw' || rangeSec <= 3 * 3600) {
      const rows = await this.db.query<Record<string, unknown> & { effective_ts: Date; id: number }>(
        `SELECT id, effective_ts, received_at, device_ts, ${cols}, validation_status, validation_notes
           FROM iot.pole_readings WHERE pole_id = $1 AND effective_ts >= $2 AND effective_ts < $3
          ORDER BY effective_ts ASC LIMIT 5001`,
        [id, from, to],
      );
      if (rows.length <= 5000 || q.resolution === 'raw') {
        return {
          poleId: id, from: from.toISOString(), to: to.toISOString(), resolution: 'raw', bucketSeconds: null,
          truncated: rows.length > 5000,
          points: rows.slice(0, 5000).map((r) => ({
            t: r.effective_ts.toISOString(), readingId: r.id,
            values: Object.fromEntries(PARAMETER_KEYS.map((k) => [k, r[k] ?? null])),
            validationStatus: r.validation_status, notes: r.validation_notes,
          })),
        };
      }
    }
    const nice = [60, 120, 300, 600, 900, 1800, 3600, 7200, 10_800, 21_600, 43_200, 86_400];
    const bucket = nice.find((b) => rangeSec / b <= 300) ?? 86_400;
    const agg = PARAMETER_KEYS.map((k) => `avg(${k}) AS ${k}_avg, min(${k}) AS ${k}_min, max(${k}) AS ${k}_max`).join(', ');
    const rows = await this.db.query<Record<string, number | null> & { bucket: Date; n: number }>(
      `SELECT date_bin(make_interval(secs => $4), effective_ts, $2::timestamptz) AS bucket, count(*)::int AS n, ${agg}
         FROM iot.pole_readings WHERE pole_id = $1 AND effective_ts >= $2 AND effective_ts < $3
        GROUP BY 1 ORDER BY 1`,
      [id, from, to, bucket],
    );
    return {
      poleId: id, from: from.toISOString(), to: to.toISOString(), resolution: 'bucket', bucketSeconds: bucket, truncated: false,
      points: rows.map((r) => ({
        t: r.bucket.toISOString(), count: r.n,
        values: Object.fromEntries(PARAMETER_KEYS.map((k) => [k, r[`${k}_avg`] ?? null])),
        min: Object.fromEntries(PARAMETER_KEYS.map((k) => [k, r[`${k}_min`] ?? null])),
        max: Object.fromEntries(PARAMETER_KEYS.map((k) => [k, r[`${k}_max`] ?? null])),
      })),
    };
  }

  async statusHistory(p: Principal, id: string, limit: number, before?: string) {
    await this.getRow(p, id);
    const params: unknown[] = [id, limit];
    let cond = '';
    if (before) { params.push(new Date(before)); cond = `AND changed_at < $3`; }
    const rows = await this.db.query<{ id: number; previous_status: PoleStatus | null; new_status: PoleStatus; reason: string; missing_parameters: string[]; changed_at: Date }>(
      `SELECT id, previous_status, new_status, reason, missing_parameters, changed_at
         FROM iot.pole_status_history WHERE pole_id = $1 ${cond} ORDER BY changed_at DESC, id DESC LIMIT $2`,
      params,
    );
    return {
      history: rows.map((r) => ({
        id: r.id, previousStatus: r.previous_status, status: r.new_status, reason: r.reason, missingParameters: r.missing_parameters,
        changedAt: r.changed_at.toISOString(),
        restored: r.new_status === 'active' && (r.previous_status === 'offline' || r.previous_status === 'partial'),
      })),
    };
  }

  /** Admin view for investigating device connectivity problems. */
  async connectivity(p: Principal, id: string) {
    const pole = await this.getRow(p, id);
    const now = this.clock.now();
    const dayAgo = new Date(now.getTime() - 86_400_000);
    const hourAgo = new Date(now.getTime() - 3_600_000);
    const [stats, outcomes, recent, notes] = await Promise.all([
      this.db.one<{ last_hour: number; last_day: number; incomplete_day: number; avg_lag_s: number | null; max_lag_s: number | null }>(
        `SELECT count(*) FILTER (WHERE received_at >= $3)::int AS last_hour,
                count(*)::int AS last_day,
                count(*) FILTER (WHERE validation_status <> 'complete')::int AS incomplete_day,
                avg(extract(epoch FROM received_at - device_ts)) FILTER (WHERE device_ts IS NOT NULL) AS avg_lag_s,
                max(extract(epoch FROM received_at - device_ts)) FILTER (WHERE device_ts IS NOT NULL) AS max_lag_s
           FROM iot.pole_readings WHERE pole_id = $1 AND received_at >= $2`,
        [id, dayAgo, hourAgo],
      ),
      this.db.query<{ outcome: string; n: number }>(
        `SELECT outcome, count(*)::int AS n FROM iot.device_ingestion_log WHERE pole_id = $1 AND created_at >= $2 GROUP BY outcome`,
        [id, dayAgo],
      ),
      this.db.query<{ outcome: string; detail: string | null; transport: string; remote_addr: string | null; created_at: Date }>(
        `SELECT outcome, detail, transport, remote_addr, created_at FROM iot.device_ingestion_log
          WHERE pole_id = $1 ORDER BY created_at DESC LIMIT 25`,
        [id],
      ),
      this.db.query<{ note: string; n: number }>(
        `SELECT note, count(*)::int AS n FROM iot.pole_readings, unnest(validation_notes) AS note
          WHERE pole_id = $1 AND received_at >= $2 GROUP BY note ORDER BY n DESC LIMIT 20`,
        [id, dayAgo],
      ),
    ]);
    const expected = pole.config?.expectedIntervalSeconds;
    return {
      poleId: id,
      deviceId: pole.device_id,
      status: pole.status,
      statusReason: pole.status_reason,
      lastContactAt: pole.last_contact_at?.toISOString() ?? null,
      lastReadingAt: pole.last_reading_at?.toISOString() ?? null,
      freshnessSeconds: pole.freshness_seconds,
      expectedIntervalSeconds: expected ?? null,
      readingsLastHour: stats?.last_hour ?? 0,
      expectedReadingsPerHour: expected ? Math.floor(3600 / expected) : null,
      readingsLast24h: stats?.last_day ?? 0,
      incompleteReadingsLast24h: stats?.incomplete_day ?? 0,
      deviceClockLagSeconds: { average: stats?.avg_lag_s ?? null, max: stats?.max_lag_s ?? null },
      rejectionsLast24h: Object.fromEntries(outcomes.map((o) => [o.outcome, o.n])),
      validationNotesLast24h: Object.fromEntries(notes.map((n) => [n.note, n.n])),
      recentEvents: recent.map((r) => ({ ...r, created_at: undefined, createdAt: r.created_at.toISOString() })),
      serverTime: now.toISOString(),
    };
  }

  private async assertSite(c: Tx, siteId: string) {
    const r = await c.query('SELECT 1 FROM iot.sites WHERE id = $1', [siteId]);
    if (!r.rowCount) throw badRequest('Unknown siteId');
  }

  private async publishMetadata(c: Tx, poleId: string, siteId: string | null, previousSiteId: string | null) {
    await this.bus.publish(c, { type: 'pole.metadata.updated', poleId, siteId, data: { poleId, siteId, previousSiteId } });
  }
}

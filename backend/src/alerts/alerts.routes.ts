import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import { AppError, notFound, parse } from '../common/errors.js';
import { audit } from '../audit/audit.service.js';
import { principalOf } from '../auth/guards.js';
import { poleScope, type Principal } from '../auth/principal.js';
import type { Queryable } from '../database/db.js';
import type { AppContext } from '../app.js';
import { toAlertDto, type AlertRow } from './alert.engine.js';

const ALERT_SELECT = `
  SELECT a.*, p.pole_code, p.name AS pole_name, p.location_text, p.site_id,
         ua.name AS acknowledged_by_name, ur.name AS resolved_by_name
    FROM iot.alerts a
    JOIN iot.poles p ON p.id = a.pole_id
    LEFT JOIN auth.users ua ON ua.id = a.acknowledged_by
    LEFT JOIN auth.users ur ON ur.id = a.resolved_by`;

const ListQuery = z.object({
  state: z.enum(['open', 'acknowledged', 'unresolved', 'resolved', 'all']).default('unresolved'),
  severity: z.enum(['critical', 'warning', 'info']).optional(),
  type: z.enum(['pole_offline', 'pole_partial', 'pole_recovered', 'missing_sensor_data', 'device_communication_failure', 'pm_threshold']).optional(),
  poleId: z.uuid().optional(),
  limit: z.coerce.number().int().min(1).max(500).default(100),
  before: z.iso.datetime({ offset: true }).optional(),
});

const RulePatch = z.object({
  enabled: z.boolean().optional(),
  severity: z.enum(['critical', 'warning', 'info']).optional(),
  push: z.boolean().optional(),
  cooldownSeconds: z.number().int().min(0).max(7 * 86_400).optional(),
  settings: z.record(z.string(), z.unknown()).optional(),
}).strict();

async function loadScoped(c: Queryable, p: Principal, id: string, lock = false): Promise<AlertRow> {
  const params: unknown[] = [id];
  const scope = poleScope(p, 'p', params);
  const r = await c.query<AlertRow>(`${ALERT_SELECT} WHERE a.id = $1 AND ${scope}${lock ? ' FOR UPDATE OF a' : ''}`, params);
  if (!r.rows[0]) throw notFound('Alert');
  return r.rows[0];
}

export async function alertRoutes(app: FastifyInstance, ctx: AppContext) {
  const auth = { preHandler: ctx.guards.authenticate };
  const admin = { preHandler: ctx.guards.requireAdmin };

  app.get('/alerts', auth, async (req) => {
    const p = principalOf(req);
    const q = parse(ListQuery, req.query);
    const params: unknown[] = [];
    const where = [poleScope(p, 'p', params)];
    if (q.state === 'open') where.push('a.resolved_at IS NULL AND a.acknowledged_at IS NULL');
    if (q.state === 'acknowledged') where.push('a.resolved_at IS NULL AND a.acknowledged_at IS NOT NULL');
    if (q.state === 'unresolved') where.push('a.resolved_at IS NULL');
    if (q.state === 'resolved') where.push('a.resolved_at IS NOT NULL');
    if (q.severity) { params.push(q.severity); where.push(`a.severity = $${params.length}`); }
    if (q.type) { params.push(q.type); where.push(`a.type = $${params.length}`); }
    if (q.poleId) { params.push(q.poleId); where.push(`a.pole_id = $${params.length}`); }
    if (q.before) { params.push(new Date(q.before)); where.push(`a.created_at < $${params.length}`); }
    params.push(q.limit);
    const rows = await ctx.db.query<AlertRow>(
      `${ALERT_SELECT} WHERE ${where.join(' AND ')}
        ORDER BY CASE a.severity WHEN 'critical' THEN 0 WHEN 'warning' THEN 1 ELSE 2 END * (CASE WHEN a.resolved_at IS NULL THEN 1 ELSE 0 END),
                 a.created_at DESC
        LIMIT $${params.length}`,
      params,
    );
    return { alerts: rows.map(toAlertDto) };
  });

  app.get('/alerts/:id', auth, async (req) => {
    const { id } = parse(z.object({ id: z.uuid() }), req.params);
    return { alert: toAlertDto(await loadScoped(ctx.db.pool, principalOf(req), id)) };
  });

  // Site workers and admins can acknowledge alerts for poles they can see.
  app.post('/alerts/:id/acknowledge', auth, async (req) => {
    const { id } = parse(z.object({ id: z.uuid() }), req.params);
    const p = principalOf(req);
    const row = await ctx.db.tx(async (c) => {
      const a = await loadScoped(c, p, id, true);
      if (a.resolved_at) throw new AppError(409, 'alert_resolved', 'Alert is already resolved');
      if (!a.acknowledged_at) {
        await c.query('UPDATE iot.alerts SET acknowledged_at = now(), acknowledged_by = $2 WHERE id = $1', [id, p.id]);
        await audit(c, p, req, { action: 'alert.acknowledge', entityType: 'alert', entityId: id });
      }
      const out = await loadScoped(c, p, id);
      await ctx.bus.publish(c, { type: 'alert.updated', poleId: out.pole_id, siteId: out.site_id ?? null, data: toAlertDto(out) as never });
      return out;
    });
    return { alert: toAlertDto(row) };
  });

  // Manual resolution is an administrator action (automatic resolution happens on recovery).
  app.post('/alerts/:id/resolve', admin, async (req) => {
    const { id } = parse(z.object({ id: z.uuid() }), req.params);
    const body = parse(z.object({ note: z.string().trim().max(1000).optional() }).strict(), req.body ?? {});
    const p = principalOf(req);
    const row = await ctx.db.tx(async (c) => {
      const a = await loadScoped(c, p, id, true);
      if (a.resolved_at) return a;
      await c.query(
        `UPDATE iot.alerts SET resolved_at = now(), resolved_by = $2, resolution = 'manual', resolution_note = $3,
                acknowledged_at = COALESCE(acknowledged_at, now()), acknowledged_by = COALESCE(acknowledged_by, $2)
          WHERE id = $1`,
        [id, p.id, body.note ?? null],
      );
      await audit(c, p, req, { action: 'alert.resolve', entityType: 'alert', entityId: id, changes: { note: body.note } });
      const out = await loadScoped(c, p, id);
      await ctx.bus.publish(c, { type: 'alert.resolved', poleId: out.pole_id, siteId: out.site_id ?? null, data: toAlertDto(out) as never });
      return out;
    });
    return { alert: toAlertDto(row) };
  });

  app.get('/alert-rules', auth, async () => {
    const rules = await ctx.db.query('SELECT type, enabled, severity, push, cooldown_seconds AS "cooldownSeconds", settings, updated_at AS "updatedAt" FROM iot.alert_rules ORDER BY type');
    return { rules };
  });

  app.patch('/alert-rules/:type', admin, async (req) => {
    const { type } = parse(z.object({ type: z.enum(['pole_offline', 'pole_partial', 'pole_recovered', 'missing_sensor_data', 'device_communication_failure', 'pm_threshold']) }), req.params);
    const b = parse(RulePatch, req.body);
    if (type === 'pm_threshold' && b.settings) {
      parse(z.object({ thresholds: z.partialRecord(z.enum(['pm10_inlet', 'pm10_outlet', 'pm25_inlet', 'pm25_outlet']), z.number().finite().min(0)) }).strict(), b.settings);
    }
    const cols: Record<string, string> = { enabled: 'enabled', severity: 'severity', push: 'push', cooldownSeconds: 'cooldown_seconds', settings: 'settings' };
    const sets: string[] = [];
    const params: unknown[] = [type];
    for (const [k, v] of Object.entries(b)) {
      if (v === undefined) continue;
      params.push(k === 'settings' ? JSON.stringify(v) : v);
      sets.push(`${cols[k]} = $${params.length}`);
    }
    const rule = await ctx.db.tx(async (c) => {
      if (sets.length) await c.query(`UPDATE iot.alert_rules SET ${sets.join(', ')} WHERE type = $1`, params);
      await audit(c, principalOf(req), req, { action: 'alert_rule.update', entityType: 'alert_rule', entityId: type, changes: b });
      return (await c.query('SELECT type, enabled, severity, push, cooldown_seconds AS "cooldownSeconds", settings, updated_at AS "updatedAt" FROM iot.alert_rules WHERE type = $1', [type])).rows[0];
    });
    ctx.alertRules.invalidate();
    return { rule };
  });
}

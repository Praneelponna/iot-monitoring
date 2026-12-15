import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import { notFound, parse } from '../common/errors.js';
import { audit } from '../audit/audit.service.js';
import { principalOf } from '../auth/guards.js';
import { isAdmin } from '../auth/principal.js';
import type { AppContext } from '../app.js';

const SiteBody = z.object({
  code: z.string().trim().regex(/^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/),
  name: z.string().trim().min(1).max(160),
  description: z.string().max(1000).nullable().optional(),
  latitude: z.number().min(-90).max(90).nullable().optional(),
  longitude: z.number().min(-180).max(180).nullable().optional(),
}).strict();

interface SiteRow {
  id: string; code: string; name: string; description: string | null; latitude: number | null; longitude: number | null;
  is_demo: boolean; pole_count: number; created_at: Date; updated_at: Date;
}
const toDto = (r: SiteRow) => ({
  id: r.id, code: r.code, name: r.name, description: r.description, latitude: r.latitude, longitude: r.longitude,
  isDemo: r.is_demo, poleCount: r.pole_count, createdAt: r.created_at.toISOString(), updatedAt: r.updated_at.toISOString(),
});
const SELECT = `SELECT s.*, (SELECT count(*)::int FROM iot.poles p WHERE p.site_id = s.id) AS pole_count FROM iot.sites s`;
const COLS: Record<string, string> = { code: 'code', name: 'name', description: 'description', latitude: 'latitude', longitude: 'longitude' };

export async function siteRoutes(app: FastifyInstance, ctx: AppContext) {
  app.get('/sites', { preHandler: ctx.guards.authenticate }, async (req) => {
    const p = principalOf(req);
    const rows = isAdmin(p)
      ? await ctx.db.query<SiteRow>(`${SELECT} ORDER BY s.name`)
      : await ctx.db.query<SiteRow>(`${SELECT} WHERE s.id = ANY($1::uuid[]) ORDER BY s.name`, [p.siteIds]);
    return { sites: rows.map(toDto) };
  });

  app.post('/sites', { preHandler: ctx.guards.requireAdmin }, async (req, reply) => {
    const b = parse(SiteBody, req.body);
    const row = await ctx.db.tx(async (c) => {
      const r = await c.query<{ id: string }>(
        'INSERT INTO iot.sites (code, name, description, latitude, longitude) VALUES ($1,$2,$3,$4,$5) RETURNING id',
        [b.code, b.name, b.description ?? null, b.latitude ?? null, b.longitude ?? null],
      );
      await audit(c, principalOf(req), req, { action: 'site.create', entityType: 'site', entityId: r.rows[0]!.id, changes: b });
      return (await c.query<SiteRow>(`${SELECT} WHERE s.id = $1`, [r.rows[0]!.id])).rows[0]!;
    });
    return reply.status(201).send({ site: toDto(row) });
  });

  app.patch('/sites/:id', { preHandler: ctx.guards.requireAdmin }, async (req) => {
    const { id } = parse(z.object({ id: z.uuid() }), req.params);
    const b = parse(SiteBody.partial().strict(), req.body);
    const sets: string[] = [];
    const params: unknown[] = [id];
    for (const [k, v] of Object.entries(b)) {
      if (v === undefined) continue;
      params.push(v);
      sets.push(`${COLS[k]} = $${params.length}`);
    }
    const row = await ctx.db.tx(async (c) => {
      if (sets.length) {
        const r = await c.query(`UPDATE iot.sites SET ${sets.join(', ')} WHERE id = $1`, params);
        if (!r.rowCount) throw notFound('Site');
      }
      await audit(c, principalOf(req), req, { action: 'site.update', entityType: 'site', entityId: id, changes: b });
      const out = (await c.query<SiteRow>(`${SELECT} WHERE s.id = $1`, [id])).rows[0];
      if (!out) throw notFound('Site');
      return out;
    });
    return { site: toDto(row) };
  });
}

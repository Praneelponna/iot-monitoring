import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import { notFound, parse } from '../common/errors.js';
import { PARAMETER_KEYS } from '../common/parameters.js';
import { audit } from '../audit/audit.service.js';
import { principalOf } from '../auth/guards.js';
import type { AppContext } from '../app.js';

const Patch = z.object({
  label: z.string().trim().min(1).max(60).optional(),
  shortLabel: z.string().trim().min(1).max(20).optional(),
  valueType: z.enum(['number', 'boolean']).optional(),
  unit: z.string().trim().max(20).nullable().optional(),
  unitConfirmed: z.boolean().optional(),
  requiredByDefault: z.boolean().optional(),
  minValid: z.number().finite().nullable().optional(),
  maxValid: z.number().finite().nullable().optional(),
  description: z.string().max(500).nullable().optional(),
}).strict();

const COLS: Record<string, string> = {
  label: 'label', shortLabel: 'short_label', valueType: 'value_type', unit: 'unit', unitConfirmed: 'unit_confirmed',
  requiredByDefault: 'required_by_default', minValid: 'min_valid', maxValid: 'max_valid', description: 'description',
};

export async function parameterRoutes(app: FastifyInstance, ctx: AppContext) {
  app.get('/parameters', { preHandler: ctx.guards.authenticate }, async () => ({ parameters: await ctx.parameters.list() }));

  app.patch('/parameters/:key', { preHandler: ctx.guards.requireAdmin }, async (req) => {
    const { key } = parse(z.object({ key: z.enum(PARAMETER_KEYS) }), req.params);
    const body = parse(Patch, req.body);
    const sets: string[] = [];
    const params: unknown[] = [key];
    for (const [k, v] of Object.entries(body)) {
      if (v === undefined) continue;
      params.push(v);
      sets.push(`${COLS[k]} = $${params.length}`);
    }
    if (!sets.length) return { parameter: (await ctx.parameters.byKey()).get(key) };
    const updated = await ctx.db.tx(async (c) => {
      const r = await c.query(`UPDATE iot.parameter_definitions SET ${sets.join(', ')} WHERE key = $1 RETURNING key`, params);
      if (!r.rowCount) throw notFound('Parameter');
      await audit(c, principalOf(req), req, { action: 'parameter.update', entityType: 'parameter', entityId: key, changes: body });
      return true;
    });
    if (updated) ctx.parameters.invalidate();
    return { parameter: (await ctx.parameters.byKey()).get(key) };
  });
}

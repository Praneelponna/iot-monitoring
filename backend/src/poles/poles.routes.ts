import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import { parse } from '../common/errors.js';
import { principalOf } from '../auth/guards.js';
import type { AppContext } from '../app.js';
import { CreatePoleSchema, ListQuerySchema, UpdatePoleSchema } from './poles.service.js';

const IdParams = z.object({ id: z.uuid() });

export async function poleRoutes(app: FastifyInstance, ctx: AppContext) {
  const auth = { preHandler: ctx.guards.authenticate };
  const admin = { preHandler: ctx.guards.requireAdmin };

  app.get('/dashboard/summary', auth, async (req) => ctx.poles.summary(principalOf(req)));

  app.get('/poles', auth, async (req) => ctx.poles.list(principalOf(req), parse(ListQuerySchema, req.query)));

  // POST so the worker's location never appears in URLs / access logs.
  app.post('/poles/nearby', auth, async (req) => {
    const b = parse(z.object({
      latitude: z.number().min(-90).max(90),
      longitude: z.number().min(-180).max(180),
      radiusKm: z.number().min(0.1).max(100).default(5),
      limit: z.number().int().min(1).max(200).default(50),
    }).strict(), req.body);
    return ctx.poles.nearby(principalOf(req), b.latitude, b.longitude, b.radiusKm, b.limit);
  });

  app.get('/poles/:id', auth, async (req) => ({ pole: await ctx.poles.get(principalOf(req), parse(IdParams, req.params).id) }));

  app.get('/poles/:id/status', auth, async (req) => {
    const pole = await ctx.poles.get(principalOf(req), parse(IdParams, req.params).id);
    return { poleId: pole.id, poleCode: pole.poleCode, ...pole.state };
  });

  app.get('/poles/:id/readings/latest', auth, async (req) => {
    const pole = await ctx.poles.get(principalOf(req), parse(IdParams, req.params).id);
    return { poleId: pole.id, readings: pole.state.readings, lastReadingAt: pole.state.lastReadingAt, freshnessSeconds: pole.state.freshnessSeconds };
  });

  app.get('/poles/:id/readings', auth, async (req) => {
    const q = parse(z.object({
      from: z.iso.datetime({ offset: true }).optional(),
      to: z.iso.datetime({ offset: true }).optional(),
      resolution: z.enum(['auto', 'raw']).default('auto'),
    }), req.query);
    return ctx.poles.readings(principalOf(req), parse(IdParams, req.params).id, q);
  });

  app.get('/poles/:id/status-history', auth, async (req) => {
    const q = parse(z.object({
      limit: z.coerce.number().int().min(1).max(500).default(100),
      before: z.iso.datetime({ offset: true }).optional(),
    }), req.query);
    return ctx.poles.statusHistory(principalOf(req), parse(IdParams, req.params).id, q.limit, q.before);
  });

  app.get('/poles/:id/connectivity', admin, async (req) => ctx.poles.connectivity(principalOf(req), parse(IdParams, req.params).id));

  app.post('/poles', admin, async (req, reply) => {
    const created = await ctx.poles.create(principalOf(req), req, parse(CreatePoleSchema, req.body));
    return reply.status(201).send(created);
  });

  app.patch('/poles/:id', admin, async (req) => ({
    pole: await ctx.poles.update(principalOf(req), req, parse(IdParams, req.params).id, parse(UpdatePoleSchema, req.body)),
  }));

  app.post('/poles/:id/rotate-device-key', admin, async (req) => ctx.poles.rotateKey(principalOf(req), req, parse(IdParams, req.params).id));
}

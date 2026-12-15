import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify';
import { z } from 'zod';
import type { AppContext } from '../app.js';
import type { DeviceCredentials, IngestResult } from './ingestion.service.js';

/**
 * HTTP device ingestion.
 *   POST /ingest/v1/readings        single reading
 *   POST /ingest/v1/readings/batch  { "items": [ ... up to 100 ... ] }
 * Auth headers:  X-Device-Id + X-Device-Key   (per-device key, recommended)
 *           or:  X-Device-Id + X-Gateway-Key  (shared IOT_INGESTION_API_KEY, if configured)
 * Must be served over HTTPS in production (TLS terminates at the reverse proxy).
 */
function credentials(req: FastifyRequest): DeviceCredentials {
  const h = (name: string) => {
    const v = req.headers[name];
    return Array.isArray(v) ? v[0] : v;
  };
  return { deviceId: h('x-device-id'), deviceKey: h('x-device-key'), gatewayKey: h('x-gateway-key') };
}

function send(reply: FastifyReply, r: IngestResult) {
  if (!r.ok) return reply.status(r.httpStatus).send({ error: { code: r.code, message: r.message, details: r.details } });
  return reply.status(r.duplicate ? 200 : 201).send({ ack: true, ...r });
}

export async function ingestionRoutes(app: FastifyInstance, ctx: AppContext) {
  const rateLimit = {
    max: ctx.config.INGEST_RATE_LIMIT_PER_MINUTE,
    timeWindow: '1 minute',
    keyGenerator: (req: FastifyRequest) => `${req.ip}|${String(req.headers['x-device-id'] ?? '')}`,
  };

  app.post('/ingest/v1/readings', { config: { rateLimit }, bodyLimit: 64 * 1024 }, async (req, reply) => {
    const r = await ctx.ingestion.ingest(credentials(req), req.body, { transport: 'http', remoteAddr: req.ip });
    return send(reply, r);
  });

  app.post('/ingest/v1/readings/batch', { config: { rateLimit }, bodyLimit: 512 * 1024 }, async (req, reply) => {
    const parsed = z.object({ items: z.array(z.unknown()).min(1).max(100) }).safeParse(req.body);
    if (!parsed.success) {
      return reply.status(400).send({ error: { code: 'invalid_payload', message: 'Body must be { "items": [ 1..100 readings ] }' } });
    }
    const r = await ctx.ingestion.ingestBatch(credentials(req), parsed.data.items, { transport: 'http', remoteAddr: req.ip });
    if (!Array.isArray(r)) return send(reply, r);
    return reply.status(200).send({
      ack: true,
      accepted: r.filter((x) => x.ok && !x.duplicate).length,
      duplicates: r.filter((x) => x.ok && x.duplicate).length,
      rejected: r.filter((x) => !x.ok).length,
      results: r,
    });
  });
}

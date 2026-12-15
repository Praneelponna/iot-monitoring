import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import { notFound, parse } from '../common/errors.js';
import type { AppContext } from '../app.js';
import { principalOf } from './guards.js';
import { USER_SELECT, toUserDto } from './auth.service.js';

const LoginBody = z.object({ email: z.string().trim().min(3).max(254), password: z.string().min(1).max(256) });
const RefreshBody = z.object({ refreshToken: z.string().min(20).max(200) });

export async function authRoutes(app: FastifyInstance, ctx: AppContext) {
  const meta = (req: { ip: string; headers: Record<string, unknown> }) => ({ ip: req.ip, userAgent: String(req.headers['user-agent'] ?? '') });

  app.post('/auth/login', { config: { rateLimit: { max: ctx.config.AUTH_RATE_LIMIT_PER_MINUTE, timeWindow: '1 minute' } } }, async (req) => {
    const body = parse(LoginBody, req.body);
    return ctx.auth.login(body.email, body.password, meta(req));
  });

  app.post('/auth/refresh', { config: { rateLimit: { max: ctx.config.AUTH_RATE_LIMIT_PER_MINUTE * 3, timeWindow: '1 minute' } } }, async (req) => {
    const body = parse(RefreshBody, req.body);
    return ctx.auth.refresh(body.refreshToken, meta(req));
  });

  app.post('/auth/logout', async (req, reply) => {
    const body = parse(z.object({ refreshToken: z.string().min(20).max(200), pushToken: z.string().max(4096).optional() }), req.body);
    await ctx.auth.logout(body.refreshToken);
    if (body.pushToken) await ctx.db.query('DELETE FROM iot.notification_tokens WHERE token = $1', [body.pushToken]);
    return reply.status(204).send();
  });

  app.get('/auth/me', { preHandler: ctx.guards.authenticate }, async (req) => {
    const p = principalOf(req);
    const row = await ctx.db.one(`${USER_SELECT} WHERE u.id = $1 GROUP BY u.id`, [p.id]);
    if (!row) throw notFound('User');
    return { user: toUserDto(row as never) };
  });
}

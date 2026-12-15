import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import { badRequest, conflict, notFound, parse } from '../common/errors.js';
import { audit } from '../audit/audit.service.js';
import { principalOf } from '../auth/guards.js';
import { USER_SELECT, toUserDto } from '../auth/auth.service.js';
import { PASSWORD_POLICY, hashPassword } from '../auth/password.js';
import type { Tx } from '../database/db.js';
import type { AppContext } from '../app.js';

const password = z.string().min(PASSWORD_POLICY.minLength, `Password must be at least ${PASSWORD_POLICY.minLength} characters`).max(PASSWORD_POLICY.maxLength);

const CreateUser = z.object({
  name: z.string().trim().min(1).max(120),
  email: z.email().max(254).transform((e) => e.toLowerCase()),
  password,
  role: z.enum(['admin', 'site_worker']),
  siteIds: z.array(z.uuid()).max(200).default([]),
}).strict();

const UpdateUser = z.object({
  name: z.string().trim().min(1).max(120).optional(),
  role: z.enum(['admin', 'site_worker']).optional(),
  status: z.enum(['active', 'disabled']).optional(),
  siteIds: z.array(z.uuid()).max(200).optional(),
  password: password.optional(),
}).strict();

async function setSites(c: Tx, userId: string, siteIds: string[]) {
  if (siteIds.length) {
    const found = await c.query<{ n: number }>('SELECT count(*)::int AS n FROM iot.sites WHERE id = ANY($1::uuid[])', [siteIds]);
    if (found.rows[0]!.n !== new Set(siteIds).size) throw badRequest('One or more siteIds do not exist');
  }
  await c.query('DELETE FROM auth.user_site_assignments WHERE user_id = $1', [userId]);
  if (siteIds.length) {
    await c.query(
      'INSERT INTO auth.user_site_assignments (user_id, site_id) SELECT $1, unnest($2::uuid[]) ON CONFLICT DO NOTHING',
      [userId, [...new Set(siteIds)]],
    );
  }
}

export async function userRoutes(app: FastifyInstance, ctx: AppContext) {
  const admin = { preHandler: ctx.guards.requireAdmin };

  app.get('/users', admin, async () => {
    const rows = await ctx.db.query(`${USER_SELECT} GROUP BY u.id ORDER BY u.role, u.name`);
    return { users: rows.map((r) => toUserDto(r as never)) };
  });

  app.post('/users', admin, async (req, reply) => {
    const b = parse(CreateUser, req.body);
    const hash = await hashPassword(b.password);
    const user = await ctx.db.tx(async (c) => {
      const exists = await c.query('SELECT 1 FROM auth.users WHERE email = $1', [b.email]);
      if (exists.rowCount) throw conflict('A user with this email already exists');
      const r = await c.query<{ id: string }>(
        'INSERT INTO auth.users (name, email, password_hash, role) VALUES ($1, $2, $3, $4) RETURNING id',
        [b.name, b.email, hash, b.role],
      );
      const id = r.rows[0]!.id;
      await setSites(c, id, b.siteIds);
      await audit(c, principalOf(req), req, { action: 'user.create', entityType: 'user', entityId: id, changes: { ...b, password: undefined } });
      return (await c.query(`${USER_SELECT} WHERE u.id = $1 GROUP BY u.id`, [id])).rows[0];
    });
    return reply.status(201).send({ user: toUserDto(user as never) });
  });

  app.patch('/users/:id', admin, async (req) => {
    const { id } = parse(z.object({ id: z.uuid() }), req.params);
    const b = parse(UpdateUser, req.body);
    const actor = principalOf(req);
    if (id === actor.id && (b.status === 'disabled' || b.role === 'site_worker')) {
      throw badRequest('You cannot disable or demote your own account');
    }
    const hash = b.password ? await hashPassword(b.password) : null;
    let revoke = false;
    const user = await ctx.db.tx(async (c) => {
      const before = (await c.query<{ role: string; status: string }>('SELECT role, status FROM auth.users WHERE id = $1 FOR UPDATE', [id])).rows[0];
      if (!before) throw notFound('User');
      if (before.role === 'admin' && (b.role === 'site_worker' || b.status === 'disabled')) {
        const admins = await c.query<{ n: number }>(`SELECT count(*)::int AS n FROM auth.users WHERE role = 'admin' AND status = 'active' AND id <> $1`, [id]);
        if (admins.rows[0]!.n === 0) throw badRequest('At least one active administrator is required');
      }
      const sets: string[] = [];
      const params: unknown[] = [id];
      const push = (col: string, v: unknown) => { params.push(v); sets.push(`${col} = $${params.length}`); };
      if (b.name !== undefined) push('name', b.name);
      if (b.role !== undefined) push('role', b.role);
      if (b.status !== undefined) push('status', b.status);
      if (hash) { push('password_hash', hash); sets.push('password_changed_at = now()'); }
      if (sets.length) await c.query(`UPDATE auth.users SET ${sets.join(', ')} WHERE id = $1`, params);
      if (b.siteIds) await setSites(c, id, b.siteIds);

      // Disabling, a role change, or a password reset ends existing sessions.
      revoke = b.status === 'disabled' || (b.role !== undefined && b.role !== before.role) || !!hash;
      if (revoke) await ctx.auth.revokeAllForUser(id, c);
      // Any access change disconnects live sockets so they rejoin with the new site rooms.
      if (revoke || b.siteIds !== undefined) await ctx.bus.publish(c, { type: 'user.sessions.revoked', userId: id });
      await audit(c, actor, req, { action: b.status === 'disabled' ? 'user.disable' : 'user.update', entityType: 'user', entityId: id, changes: { before, patch: { ...b, password: b.password ? '[changed]' : undefined } } });
      return (await c.query(`${USER_SELECT} WHERE u.id = $1 GROUP BY u.id`, [id])).rows[0];
    });
    return { user: toUserDto(user as never) };
  });

  app.get('/audit-logs', admin, async (req) => {
    const q = parse(z.object({
      limit: z.coerce.number().int().min(1).max(500).default(100),
      before: z.coerce.number().int().optional(),
      entityType: z.string().max(40).optional(),
    }), req.query);
    const params: unknown[] = [q.limit];
    const where: string[] = [];
    if (q.before) { params.push(q.before); where.push(`id < $${params.length}`); }
    if (q.entityType) { params.push(q.entityType); where.push(`entity_type = $${params.length}`); }
    const rows = await ctx.db.query<{ id: number; actor_user_id: string | null; actor_email: string | null; action: string; entity_type: string; entity_id: string | null; changes: unknown; ip: string | null; created_at: Date }>(
      `SELECT id, actor_user_id, actor_email, action, entity_type, entity_id, changes, ip, created_at FROM audit.audit_logs
        ${where.length ? `WHERE ${where.join(' AND ')}` : ''} ORDER BY id DESC LIMIT $1`,
      params,
    );
    return {
      entries: rows.map((r) => ({
        id: r.id, actorUserId: r.actor_user_id, actorEmail: r.actor_email, action: r.action, entityType: r.entity_type,
        entityId: r.entity_id, changes: r.changes, ip: r.ip, createdAt: r.created_at.toISOString(),
      })),
    };
  });
}

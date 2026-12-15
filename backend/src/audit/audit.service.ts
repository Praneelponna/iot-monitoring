import type { FastifyRequest } from 'fastify';
import type { Queryable } from '../database/db.js';
import type { Principal } from '../auth/principal.js';

export interface AuditEntry {
  action: string;
  entityType: string;
  entityId?: string | null;
  changes?: unknown;
}

const SECRET_KEYS = /password|token|secret|key_hash|device_key/i;

function redact(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(redact);
  if (value && typeof value === 'object') {
    return Object.fromEntries(
      Object.entries(value as Record<string, unknown>).map(([k, v]) => [k, SECRET_KEYS.test(k) ? '[redacted]' : redact(v)]),
    );
  }
  return value;
}

export async function audit(c: Queryable, actor: Principal | null, req: FastifyRequest | null, entry: AuditEntry): Promise<void> {
  await c.query(
    `INSERT INTO audit.audit_logs (actor_user_id, actor_email, action, entity_type, entity_id, changes, ip, user_agent)
     VALUES ($1, $2, $3, $4, $5, $6, $7, $8)`,
    [
      actor?.id ?? null,
      actor?.email ?? null,
      entry.action,
      entry.entityType,
      entry.entityId ?? null,
      entry.changes === undefined ? null : JSON.stringify(redact(entry.changes)),
      req?.ip ?? null,
      (req?.headers['user-agent'] ?? '').slice(0, 300) || null,
    ],
  );
}

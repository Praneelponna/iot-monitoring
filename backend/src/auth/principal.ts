import type { Db } from '../database/db.js';
import type { Role } from './jwt.js';

/** The authenticated user for a request, loaded fresh so disabled accounts lose access immediately. */
export interface Principal {
  id: string;
  name: string;
  email: string;
  role: Role;
  siteIds: string[];
}

export const isAdmin = (p: Principal) => p.role === 'admin';

export async function loadPrincipal(db: Db, userId: string): Promise<Principal | null> {
  const row = await db.one<{ id: string; name: string; email: string; role: Role; status: string; site_ids: string[] }>(
    `SELECT u.id, u.name, u.email, u.role, u.status,
            COALESCE(array_agg(a.site_id) FILTER (WHERE a.site_id IS NOT NULL), '{}') AS site_ids
       FROM auth.users u
       LEFT JOIN auth.user_site_assignments a ON a.user_id = u.id
      WHERE u.id = $1
      GROUP BY u.id`,
    [userId],
  );
  if (!row || row.status !== 'active') return null;
  return { id: row.id, name: row.name, email: row.email, role: row.role, siteIds: row.site_ids };
}

/**
 * SQL predicate restricting poles to what the principal may see.
 * Admins: every pole. Site workers: poles in their assigned sites only.
 * Returns a fragment referencing the given pole alias, plus params appended to `params`.
 */
export function poleScope(p: Principal, alias: string, params: unknown[]): string {
  if (isAdmin(p)) return 'TRUE';
  params.push(p.siteIds);
  return `${alias}.site_id = ANY($${params.length}::uuid[])`;
}

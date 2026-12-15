import { randomUUID } from 'node:crypto';
import { AppError } from '../common/errors.js';
import type { Clock } from '../common/clock.js';
import { randomSecret, sha256 } from '../common/crypto.js';
import type { Db } from '../database/db.js';
import type { TokenService, Role } from './jwt.js';
import { burnPasswordCheck, verifyPassword } from './password.js';

export interface SessionTokens {
  accessToken: string;
  accessTokenExpiresAt: string;
  refreshToken: string;
  refreshTokenExpiresAt: string;
}

export interface UserDto {
  id: string;
  name: string;
  email: string;
  role: Role;
  status: 'active' | 'disabled';
  siteIds: string[];
  lastLoginAt: string | null;
  createdAt: string;
  updatedAt: string;
}

interface UserRow {
  id: string; name: string; email: string; role: Role; status: 'active' | 'disabled'; password_hash: string;
  last_login_at: Date | null; created_at: Date; updated_at: Date; site_ids: string[];
}

export const USER_SELECT = `
  SELECT u.id, u.name, u.email, u.role, u.status, u.password_hash, u.last_login_at, u.created_at, u.updated_at,
         COALESCE(array_agg(a.site_id ORDER BY a.site_id) FILTER (WHERE a.site_id IS NOT NULL), '{}') AS site_ids
    FROM auth.users u
    LEFT JOIN auth.user_site_assignments a ON a.user_id = u.id`;

export function toUserDto(r: Omit<UserRow, 'password_hash'> & { password_hash?: string }): UserDto {
  return {
    id: r.id, name: r.name, email: r.email, role: r.role, status: r.status, siteIds: r.site_ids,
    lastLoginAt: r.last_login_at?.toISOString() ?? null,
    createdAt: r.created_at.toISOString(), updatedAt: r.updated_at.toISOString(),
  };
}

const invalidCredentials = () => new AppError(401, 'invalid_credentials', 'Email or password is incorrect');

export class AuthService {
  constructor(
    private readonly db: Db,
    private readonly tokens: TokenService,
    private readonly refreshTtlDays: number,
    private readonly clock: Clock,
  ) {}

  async login(email: string, password: string, meta: { ip?: string; userAgent?: string }): Promise<{ user: UserDto } & SessionTokens> {
    const row = await this.db.one<UserRow>(`${USER_SELECT} WHERE u.email = $1 GROUP BY u.id`, [email.trim().toLowerCase()]);
    if (!row) {
      await burnPasswordCheck(password);
      throw invalidCredentials();
    }
    const ok = await verifyPassword(row.password_hash, password);
    if (!ok) throw invalidCredentials();
    // Checked after the password so a disabled state is only revealed to someone who knows the password.
    if (row.status !== 'active') throw new AppError(403, 'account_disabled', 'This account has been disabled. Contact an administrator.');

    await this.db.query('UPDATE auth.users SET last_login_at = $2 WHERE id = $1', [row.id, this.clock.now()]);
    const session = await this.issue(row, randomUUID(), meta);
    return { user: toUserDto({ ...row, last_login_at: this.clock.now() }), ...session };
  }

  /** Rotates a refresh token. Presenting an already-rotated token revokes the whole chain (theft signal). */
  async refresh(refreshToken: string, meta: { ip?: string; userAgent?: string }): Promise<{ user: UserDto } & SessionTokens> {
    const hash = sha256(refreshToken);
    const outcome = await this.db.tx(async (c) => {
      const tok = (await c.query<{ id: string; user_id: string; family_id: string; expires_at: Date; revoked_at: Date | null }>(
        'SELECT id, user_id, family_id, expires_at, revoked_at FROM auth.refresh_tokens WHERE token_hash = $1 FOR UPDATE',
        [hash],
      )).rows[0];
      if (!tok) throw new AppError(401, 'invalid_refresh_token', 'Session is no longer valid — sign in again');
      if (tok.revoked_at) {
        // Reuse of a rotated token: likely theft. Revoke the whole chain (committed, not rolled back).
        await c.query('UPDATE auth.refresh_tokens SET revoked_at = now() WHERE family_id = $1 AND revoked_at IS NULL', [tok.family_id]);
        return { reused: true as const };
      }
      if (tok.expires_at.getTime() <= this.clock.now().getTime()) {
        throw new AppError(401, 'session_expired', 'Session expired — sign in again');
      }
      const user = (await c.query<UserRow>(`${USER_SELECT} WHERE u.id = $1 GROUP BY u.id`, [tok.user_id])).rows[0];
      if (!user || user.status !== 'active') throw new AppError(401, 'account_disabled', 'Account is disabled');

      const session = await this.issue(user, tok.family_id, meta, c);
      const newId = (await c.query<{ id: string }>('SELECT id FROM auth.refresh_tokens WHERE token_hash = $1', [sha256(session.refreshToken)])).rows[0]?.id;
      await c.query('UPDATE auth.refresh_tokens SET revoked_at = now(), replaced_by = $2 WHERE id = $1', [tok.id, newId]);
      return { reused: false as const, result: { user: toUserDto(user), ...session } };
    });
    if (outcome.reused) throw new AppError(401, 'refresh_token_reused', 'Session is no longer valid — sign in again');
    return outcome.result;
  }

  async logout(refreshToken: string): Promise<void> {
    await this.db.query('UPDATE auth.refresh_tokens SET revoked_at = now() WHERE token_hash = $1 AND revoked_at IS NULL', [sha256(refreshToken)]);
  }

  async revokeAllForUser(userId: string, c: { query: Db['pool']['query'] } = this.db.pool): Promise<void> {
    await c.query('UPDATE auth.refresh_tokens SET revoked_at = now() WHERE user_id = $1 AND revoked_at IS NULL', [userId]);
  }

  private async issue(
    user: Pick<UserRow, 'id' | 'role' | 'name' | 'email'>,
    familyId: string,
    meta: { ip?: string; userAgent?: string },
    c: { query: Db['pool']['query'] } = this.db.pool,
  ): Promise<SessionTokens> {
    const access = await this.tokens.signAccess({ sub: user.id, role: user.role, name: user.name, email: user.email });
    const refreshToken = randomSecret(32);
    const refreshExpires = new Date(this.clock.now().getTime() + this.refreshTtlDays * 86_400_000);
    await c.query(
      `INSERT INTO auth.refresh_tokens (user_id, family_id, token_hash, expires_at, user_agent, ip)
       VALUES ($1, $2, $3, $4, $5, $6)`,
      [user.id, familyId, sha256(refreshToken), refreshExpires, meta.userAgent?.slice(0, 300) ?? null, meta.ip ?? null],
    );
    return {
      accessToken: access.token,
      accessTokenExpiresAt: access.expiresAt.toISOString(),
      refreshToken,
      refreshTokenExpiresAt: refreshExpires.toISOString(),
    };
  }
}

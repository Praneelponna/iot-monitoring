import type { FastifyReply, FastifyRequest } from 'fastify';
import { AppError, forbidden, unauthorized } from '../common/errors.js';
import type { Db } from '../database/db.js';
import type { TokenService } from './jwt.js';
import { loadPrincipal, type Principal } from './principal.js';

declare module 'fastify' {
  interface FastifyRequest { principal?: Principal }
}

export function makeGuards(db: Db, tokens: TokenService) {
  async function authenticate(req: FastifyRequest, _reply: FastifyReply): Promise<void> {
    const header = req.headers.authorization;
    if (!header?.startsWith('Bearer ')) throw unauthorized();
    const result = await tokens.verifyAccess(header.slice(7).trim());
    if (!result.ok) {
      throw result.reason === 'expired'
        ? new AppError(401, 'token_expired', 'Session expired — refresh your token')
        : unauthorized('Invalid access token');
    }
    const principal = await loadPrincipal(db, result.claims.sub);
    if (!principal) throw new AppError(401, 'account_disabled', 'Account is disabled or no longer exists');
    req.principal = principal;
  }

  async function requireAdmin(req: FastifyRequest, reply: FastifyReply): Promise<void> {
    await authenticate(req, reply);
    if (req.principal?.role !== 'admin') throw forbidden('Administrator access required');
  }

  return { authenticate, requireAdmin };
}

export type Guards = ReturnType<typeof makeGuards>;

export function principalOf(req: FastifyRequest): Principal {
  if (!req.principal) throw unauthorized();
  return req.principal;
}

import { SignJWT, jwtVerify, errors } from 'jose';

export type Role = 'admin' | 'site_worker';
export interface AccessClaims { sub: string; role: Role; name: string; email: string }

export class TokenService {
  private readonly key: Uint8Array;
  constructor(secret: string, private readonly issuer: string, private readonly ttlSeconds: number) {
    this.key = new TextEncoder().encode(secret);
  }

  async signAccess(claims: AccessClaims): Promise<{ token: string; expiresAt: Date }> {
    const expiresAt = new Date(Date.now() + this.ttlSeconds * 1000);
    const token = await new SignJWT({ role: claims.role, name: claims.name, email: claims.email, typ: 'access' })
      .setProtectedHeader({ alg: 'HS256' })
      .setSubject(claims.sub)
      .setIssuer(this.issuer)
      .setAudience('iot-pole-monitoring-app')
      .setIssuedAt()
      .setExpirationTime(Math.floor(expiresAt.getTime() / 1000))
      .sign(this.key);
    return { token, expiresAt };
  }

  /** Returns claims or a reason; never throws for bad tokens. */
  async verifyAccess(token: string): Promise<{ ok: true; claims: AccessClaims; exp: number } | { ok: false; reason: 'expired' | 'invalid' }> {
    try {
      const { payload } = await jwtVerify(token, this.key, {
        issuer: this.issuer,
        audience: 'iot-pole-monitoring-app',
        algorithms: ['HS256'],
      });
      if (payload.typ !== 'access' || typeof payload.sub !== 'string') return { ok: false, reason: 'invalid' };
      return {
        ok: true,
        exp: payload.exp ?? 0,
        claims: { sub: payload.sub, role: payload.role as Role, name: String(payload.name ?? ''), email: String(payload.email ?? '') },
      };
    } catch (err) {
      return { ok: false, reason: err instanceof errors.JWTExpired ? 'expired' : 'invalid' };
    }
  }
}

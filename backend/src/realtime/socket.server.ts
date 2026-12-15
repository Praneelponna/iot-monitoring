import type { Server as HttpServer } from 'node:http';
import { Server, type Socket } from 'socket.io';
import type { FastifyBaseLogger } from 'fastify';
import type { Db } from '../database/db.js';
import type { TokenService } from '../auth/jwt.js';
import { loadPrincipal, type Principal } from '../auth/principal.js';
import type { Metrics } from '../monitoring/metrics.js';
import type { EventBus } from './event-bus.js';

/**
 * Authenticated Socket.IO endpoint (path /realtime).
 * Clients connect with `auth: { token: <access token> }`. Rooms:
 *   admins          — every pole event (administrators)
 *   site:<siteId>   — events for poles in that site (site workers assigned to it)
 *   user:<userId>   — per-user control messages
 * Sockets are disconnected when the access token expires or the user's access changes;
 * clients then reconnect with a refreshed token and refetch authoritative state.
 */
export class RealtimeServer {
  readonly io: Server;
  private unsubscribe: (() => void) | null = null;

  constructor(
    http: HttpServer,
    private readonly deps: { db: Db; tokens: TokenService; bus: EventBus; metrics?: Metrics; corsOrigins: string[]; log: FastifyBaseLogger },
  ) {
    this.io = new Server(http, {
      path: '/realtime',
      cors: { origin: deps.corsOrigins.length ? deps.corsOrigins : false },
      pingInterval: 20_000,
      pingTimeout: 15_000,
      maxHttpBufferSize: 16 * 1024, // clients send almost nothing
      connectionStateRecovery: { maxDisconnectionDuration: 60_000, skipMiddlewares: false },
    });

    this.io.use(async (socket, next) => {
      const token = (socket.handshake.auth as { token?: unknown })?.token;
      if (typeof token !== 'string' || !token) return next(Object.assign(new Error('unauthorized'), { data: { code: 'unauthorized' } }));
      const v = await deps.tokens.verifyAccess(token);
      if (!v.ok) return next(Object.assign(new Error(v.reason === 'expired' ? 'token_expired' : 'unauthorized'), { data: { code: v.reason === 'expired' ? 'token_expired' : 'unauthorized' } }));
      const principal = await loadPrincipal(deps.db, v.claims.sub).catch(() => null);
      if (!principal) return next(Object.assign(new Error('account_disabled'), { data: { code: 'account_disabled' } }));
      socket.data.principal = principal;
      socket.data.exp = v.exp;
      next();
    });

    this.io.on('connection', (socket) => this.onConnection(socket));
  }

  private onConnection(socket: Socket) {
    const p = socket.data.principal as Principal;
    void socket.join(`user:${p.id}`);
    if (p.role === 'admin') void socket.join('admins');
    else for (const s of p.siteIds) void socket.join(`site:${s}`);
    this.deps.metrics?.sockets.inc();

    const msLeft = (socket.data.exp as number) * 1000 - Date.now();
    const timer = setTimeout(() => {
      socket.emit('session.expired', { reason: 'token_expired' });
      socket.disconnect(true);
    }, Math.max(msLeft, 0));
    timer.unref();

    socket.emit('server.hello', { serverTime: new Date().toISOString(), role: p.role, siteIds: p.siteIds });
    // Lightweight clock sync / liveness check used by the app's "last synchronised" indicator.
    socket.on('client.ping', (ack?: unknown) => {
      if (typeof ack === 'function') (ack as (r: unknown) => void)({ serverTime: new Date().toISOString() });
    });
    socket.on('disconnect', () => {
      clearTimeout(timer);
      this.deps.metrics?.sockets.dec();
    });
  }

  start(): void {
    this.unsubscribe = this.deps.bus.subscribe((e) => {
      if (e.type === 'user.sessions.revoked') {
        this.io.in(`user:${e.userId}`).emit('session.revoked', { reason: 'access_changed' });
        this.io.in(`user:${e.userId}`).disconnectSockets(true);
        return;
      }
      const rooms = ['admins'];
      if (e.siteId) rooms.push(`site:${e.siteId}`);
      const prev = (e.data as { previousSiteId?: string | null }).previousSiteId;
      if (e.type === 'pole.metadata.updated' && prev) rooms.push(`site:${prev}`);
      this.io.to(rooms).emit(e.type, e.data);
      if (e.type === 'pole.status.changed') this.io.to(rooms).emit(`pole.${e.data.status}`, e.data);
    });
  }

  async close(): Promise<void> {
    this.unsubscribe?.();
    await new Promise<void>((resolve) => this.io.close(() => resolve()));
  }
}

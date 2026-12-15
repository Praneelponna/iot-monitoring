import pg from 'pg';
import type { Queryable } from '../database/db.js';
import type { BusEvent } from './events.js';

type Listener = (e: BusEvent) => void;

export interface EventBus {
  /**
   * Publishes an event. When `client` is inside a transaction the event is only
   * delivered after COMMIT (PostgreSQL NOTIFY semantics), so clients never see
   * changes that were rolled back.
   */
  publish(client: Queryable, event: BusEvent): Promise<void>;
  subscribe(fn: Listener): () => void;
  start(): Promise<void>;
  stop(): Promise<void>;
  healthy(): boolean;
}

const CHANNEL = 'iot_events';
const MAX_NOTIFY_BYTES = 7900; // PostgreSQL NOTIFY payload limit is 8000 bytes

/**
 * LISTEN/NOTIFY bus: every backend instance listens, so WebSocket clients connected
 * to any instance receive events produced by any other instance (horizontal scaling
 * without Redis).
 */
export class PgEventBus implements EventBus {
  private listeners = new Set<Listener>();
  private client: pg.Client | null = null;
  private stopped = false;
  private connected = false;
  private retryMs = 500;

  constructor(private readonly connectionString: string, private readonly ssl = false, private readonly log: (m: string, e?: unknown) => void = () => undefined) {}

  async publish(client: Queryable, event: BusEvent): Promise<void> {
    let payload = JSON.stringify(event);
    if (Buffer.byteLength(payload) > MAX_NOTIFY_BYTES) {
      // Fall back to a slim event; clients refetch details.
      payload = JSON.stringify({ ...event, data: { truncated: true } });
    }
    await client.query('SELECT pg_notify($1, $2)', [CHANNEL, payload]);
  }

  subscribe(fn: Listener): () => void {
    this.listeners.add(fn);
    return () => this.listeners.delete(fn);
  }

  async start(): Promise<void> {
    this.stopped = false;
    await this.connect();
  }

  private async connect(): Promise<void> {
    const client = new pg.Client({ connectionString: this.connectionString, ssl: this.ssl ? { rejectUnauthorized: true } : undefined });
    client.on('notification', (msg) => {
      if (msg.channel !== CHANNEL || !msg.payload) return;
      let event: BusEvent;
      try { event = JSON.parse(msg.payload) as BusEvent; } catch { return; }
      for (const l of this.listeners) {
        try { l(event); } catch (err) { this.log('event listener failed', err); }
      }
    });
    client.on('error', (err) => {
      this.log('event bus connection error', err);
      this.connected = false;
      void client.end().catch(() => undefined);
      this.scheduleReconnect();
    });
    try {
      await client.connect();
      await client.query(`LISTEN ${CHANNEL}`);
      this.client = client;
      this.connected = true;
      this.retryMs = 500;
    } catch (err) {
      this.connected = false;
      this.log('event bus connect failed', err);
      await client.end().catch(() => undefined);
      this.scheduleReconnect();
    }
  }

  private scheduleReconnect(): void {
    if (this.stopped) return;
    const wait = this.retryMs;
    this.retryMs = Math.min(this.retryMs * 2, 15_000);
    setTimeout(() => { if (!this.stopped) void this.connect(); }, wait).unref();
  }

  async stop(): Promise<void> {
    this.stopped = true;
    this.connected = false;
    if (this.client) await this.client.end().catch(() => undefined);
    this.client = null;
  }

  healthy(): boolean { return this.connected; }
}

/** Single-process bus (tests / local tooling). Delivers immediately, not on commit. */
export class MemoryEventBus implements EventBus {
  private listeners = new Set<Listener>();
  async publish(_client: Queryable, event: BusEvent): Promise<void> {
    const copy = JSON.parse(JSON.stringify(event)) as BusEvent;
    queueMicrotask(() => { for (const l of this.listeners) l(copy); });
  }
  subscribe(fn: Listener): () => void { this.listeners.add(fn); return () => this.listeners.delete(fn); }
  async start(): Promise<void> {}
  async stop(): Promise<void> {}
  healthy(): boolean { return true; }
}

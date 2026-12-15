import client from 'prom-client';

/** Prometheus metrics (scraped from GET /metrics). */
export function createMetrics() {
  const registry = new client.Registry();
  client.collectDefaultMetrics({ register: registry, prefix: 'iotpole_' });
  return {
    registry,
    ingestion: new client.Counter({
      name: 'iotpole_ingestion_total', help: 'Device submissions by outcome', labelNames: ['outcome', 'transport'] as const, registers: [registry],
    }),
    ingestionLatency: new client.Histogram({
      name: 'iotpole_ingestion_seconds', help: 'Ingestion processing time', buckets: [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2], registers: [registry],
    }),
    transitions: new client.Counter({
      name: 'iotpole_status_transitions_total', help: 'Pole status transitions', labelNames: ['to'] as const, registers: [registry],
    }),
    alerts: new client.Counter({
      name: 'iotpole_push_dispatch_total', help: 'Push dispatch outcomes per alert', labelNames: ['state'] as const, registers: [registry],
    }),
    sockets: new client.Gauge({ name: 'iotpole_websocket_clients', help: 'Connected realtime clients', registers: [registry] }),
    sweepDuration: new client.Histogram({
      name: 'iotpole_status_sweep_seconds', help: 'Status sweep duration', buckets: [0.01, 0.05, 0.1, 0.5, 1, 5, 10], registers: [registry],
    }),
  };
}
export type Metrics = ReturnType<typeof createMetrics>;

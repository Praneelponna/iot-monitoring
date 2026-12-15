import type { IngestionAdapter } from './adapter.js';
import type { IngestionService } from './ingestion.service.js';

/**
 * MQTT adapter — NOT ENABLED and NOT TESTED. A documented starting point only.
 *
 * The physical IoT protocol has not been confirmed. If the poles turn out to publish over MQTT,
 * implement this adapter with an MQTT client library (e.g. `mqtt`), subscribing to a topic such
 * as `poles/{deviceId}/readings`, authenticating devices at the broker (per-device credentials
 * or client certificates), and calling:
 *
 *   await service.ingest({ deviceId, gatewayKey: <broker-authenticated marker> }, JSON.parse(payload), { transport: 'mqtt' })
 *
 * Everything after that call — validation, storage, status, alerts, realtime — is shared with HTTP.
 */
export class MqttIngestionAdapter implements IngestionAdapter {
  readonly transport = 'mqtt';
  async start(_service: IngestionService): Promise<void> {
    throw new Error('MQTT ingestion is not implemented: confirm the device protocol first (see docs/architecture.md).');
  }
  async stop(): Promise<void> {}
}

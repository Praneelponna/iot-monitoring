import type { IngestionService } from './ingestion.service.js';

/**
 * A transport adapter receives device messages from some protocol and hands them to the
 * transport-independent IngestionService. HTTP is implemented (http.adapter.ts).
 * Other transports (MQTT, LoRaWAN network-server webhooks, vendor clouds) implement this
 * interface once the hardware's protocol is documented — none is assumed here.
 */
export interface IngestionAdapter {
  readonly transport: string;
  start(service: IngestionService): Promise<void>;
  stop(): Promise<void>;
}

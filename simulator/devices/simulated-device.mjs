// SIMULATED DEVICE — generates DEMO data only. These are not sensor measurements.
import { randomUUID } from 'node:crypto';

export const PARAMS = ['pm10_inlet', 'pm10_outlet', 'pm25_inlet', 'pm25_outlet', 'fan_in', 'fan_out'];

/** Bounded random walk so demo charts look plausible without claiming real-world values. */
function walk(value, { min, max, step }) {
  const next = value + (Math.random() * 2 - 1) * step;
  return Math.round(Math.min(max, Math.max(min, next)) * 10) / 10;
}

/**
 * Modes:
 *   healthy        — sends all six parameters
 *   partial        — omits the parameters in `missing`
 *   silent         — sends nothing (communication lost → OFFLINE after the freshness window)
 *   bad-credentials— sends with a wrong key (→ device communication failure alert)
 */
export class SimulatedDevice {
  constructor({ poleCode, deviceId, deviceKey }, api, log = console.log) {
    this.poleCode = poleCode;
    this.deviceId = deviceId;
    this.deviceKey = deviceKey;
    this.api = api.replace(/\/$/, '');
    this.log = log;
    this.mode = 'healthy';
    this.missing = new Set();
    this.sent = 0;
    this.failed = 0;
    // Demo values: inlet a little higher than outlet. No unit or efficiency is implied.
    this.v = { pm10_inlet: 60 + Math.random() * 20, pm10_outlet: 25 + Math.random() * 10, pm25_inlet: 35 + Math.random() * 10, pm25_outlet: 12 + Math.random() * 5, fan_in: 70, fan_out: 68 };
  }

  setMode(mode, missing = []) {
    if (this.mode !== mode || [...this.missing].join() !== missing.join()) {
      this.log(`[${this.poleCode}] mode → ${mode}${missing.length ? ` (missing: ${missing.join(', ')})` : ''}`);
    }
    this.mode = mode;
    this.missing = new Set(missing);
  }

  nextReadings() {
    this.v.pm10_inlet = walk(this.v.pm10_inlet, { min: 20, max: 140, step: 4 });
    this.v.pm10_outlet = walk(this.v.pm10_outlet, { min: 5, max: 60, step: 2 });
    this.v.pm25_inlet = walk(this.v.pm25_inlet, { min: 10, max: 90, step: 3 });
    this.v.pm25_outlet = walk(this.v.pm25_outlet, { min: 2, max: 40, step: 1.5 });
    this.v.fan_in = walk(this.v.fan_in, { min: 55, max: 85, step: 1 });
    this.v.fan_out = walk(this.v.fan_out, { min: 55, max: 85, step: 1 });
    const readings = {};
    for (const k of PARAMS) if (!this.missing.has(k)) readings[k] = this.v[k];
    return readings;
  }

  async tick() {
    if (this.mode === 'silent') return { skipped: true };
    const body = {
      messageId: randomUUID(),
      deviceTimestamp: new Date().toISOString(),
      readings: this.nextReadings(),
      firmwareVersion: 'simulator-1.0',
      meta: { source: 'simulator', demo: true },
    };
    const key = this.mode === 'bad-credentials' ? 'simulated-wrong-key-simulated-wrong-key-00' : this.deviceKey;
    try {
      const res = await fetch(`${this.api}/ingest/v1/readings`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-device-id': this.deviceId, 'x-device-key': key },
        body: JSON.stringify(body),
        signal: AbortSignal.timeout(10_000),
      });
      const json = await res.json().catch(() => ({}));
      if (res.ok) this.sent++; else this.failed++;
      return { status: res.status, poleStatus: json.poleStatus, error: json.error?.code };
    } catch (err) {
      this.failed++;
      return { status: 0, error: err.message };
    }
  }
}

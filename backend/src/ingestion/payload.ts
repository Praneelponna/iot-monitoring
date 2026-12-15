import { createHash } from 'node:crypto';
import { z } from 'zod';
import { PARAMETER_KEYS, emptyValues, isParamKey, type ParamKey, type ParamValues, type ParameterDefinition } from '../common/parameters.js';

/**
 * Device payload, version 1 (transport independent — HTTP today, MQTT etc. later).
 *
 * {
 *   "messageId": "optional unique id per message (enables duplicate detection)",
 *   "deviceTimestamp": "2026-12-09T10:00:00Z" | 1765274400000,   // optional
 *   "readings": { "pm10_inlet": 41.2, "pm10_outlet": 18.9, "pm25_inlet": 22.0,
 *                 "pm25_outlet": 9.4, "fan_in": 1, "fan_out": 1 },  // any subset; null = missing
 *   "firmwareVersion": "optional", "meta": { ...optional, stored raw }
 * }
 * A payload without `readings` is a heartbeat (contact only).
 */
export const ReadingPayloadSchema = z.object({
  messageId: z.string().trim().min(1).max(128).optional(),
  deviceTimestamp: z.union([z.string().trim().min(1).max(64), z.number().finite()]).optional(),
  readings: z.record(z.string().max(64), z.union([z.number(), z.boolean(), z.null()])).optional(),
  firmwareVersion: z.string().max(64).optional(),
  meta: z.record(z.string(), z.unknown()).optional(),
}).strict();

export type ReadingPayload = z.infer<typeof ReadingPayloadSchema>;

export interface NormalisedReading {
  values: ParamValues;
  present: ParamKey[];
  notes: string[];
  deviceTs: Date | null;
  effectiveTs: Date;
  dedupeKey: string | null;
  validationStatus: 'complete' | 'incomplete' | 'empty';
}

export interface TimeRules { maxClockSkewSeconds: number; maxBackfillSeconds: number }

function parseDeviceTs(v: string | number | undefined): Date | null | 'invalid' {
  if (v === undefined) return null;
  if (typeof v === 'number') {
    // Accept epoch milliseconds, or epoch seconds (values below year ~2286 in seconds)
    const ms = v < 1e11 ? v * 1000 : v;
    const d = new Date(ms);
    return Number.isNaN(d.getTime()) ? 'invalid' : d;
  }
  if (!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:?\d{2})$/.test(v)) return 'invalid';
  const d = new Date(v);
  return Number.isNaN(d.getTime()) ? 'invalid' : d;
}

/**
 * Validates parameter values against the registry and decides the reading's timestamp.
 * Invalid values are treated as missing (never coerced to 0) and noted.
 */
export function normaliseReading(
  payload: ReadingPayload,
  defs: Map<ParamKey, ParameterDefinition>,
  required: readonly ParamKey[],
  receivedAt: Date,
  rules: TimeRules,
): NormalisedReading {
  const values = emptyValues();
  const present: ParamKey[] = [];
  const notes: string[] = [];

  for (const [rawKey, raw] of Object.entries(payload.readings ?? {})) {
    if (!isParamKey(rawKey)) { notes.push(`unknown_parameter:${rawKey}`); continue; }
    if (raw === null) continue;
    const def = defs.get(rawKey);
    let num: number;
    if (typeof raw === 'boolean') {
      if (def?.valueType !== 'boolean') { notes.push(`invalid_type:${rawKey}`); continue; }
      num = raw ? 1 : 0;
    } else {
      if (!Number.isFinite(raw)) { notes.push(`invalid_value:${rawKey}`); continue; }
      if (def?.valueType === 'boolean' && raw !== 0 && raw !== 1) { notes.push(`invalid_value:${rawKey}`); continue; }
      num = raw;
    }
    if (def?.minValid !== null && def?.minValid !== undefined && num < def.minValid) { notes.push(`out_of_range:${rawKey}`); continue; }
    if (def?.maxValid !== null && def?.maxValid !== undefined && num > def.maxValid) { notes.push(`out_of_range:${rawKey}`); continue; }
    values[rawKey] = num;
    present.push(rawKey);
  }

  // Timestamp handling: trust the device clock only within plausible bounds.
  const parsed = parseDeviceTs(payload.deviceTimestamp);
  let deviceTs: Date | null = null;
  let effectiveTs = receivedAt;
  if (parsed === 'invalid') {
    notes.push('device_ts_invalid');
  } else if (parsed) {
    deviceTs = parsed;
    const delta = parsed.getTime() - receivedAt.getTime();
    if (delta > rules.maxClockSkewSeconds * 1000) notes.push('device_ts_in_future');
    else if (-delta > rules.maxBackfillSeconds * 1000) notes.push('device_ts_too_old');
    else effectiveTs = delta > 0 ? receivedAt : parsed; // never later than receipt
  }

  const orderedPresent = PARAMETER_KEYS.filter((k) => present.includes(k));
  const requiredPresent = required.filter((k) => orderedPresent.includes(k)).length;
  const validationStatus = orderedPresent.length === 0 ? 'empty' : requiredPresent === required.length ? 'complete' : 'incomplete';

  // Duplicate detection: an explicit messageId, or (trusted device time + identical values) for
  // devices that retransmit without ids. Values are part of the key so a stuck device clock can
  // never cause genuinely new readings to be discarded.
  let dedupeKey: string | null = null;
  if (payload.messageId) dedupeKey = `msg:${payload.messageId}`;
  else if (deviceTs && effectiveTs.getTime() === deviceTs.getTime()) {
    dedupeKey = `ts:${deviceTs.toISOString()}:${createHash('sha256').update(JSON.stringify(values)).digest('hex').slice(0, 16)}`;
  }

  return { values, present: orderedPresent, notes, deviceTs, effectiveTs, dedupeKey, validationStatus };
}

import { describe, expect, it } from 'vitest';
import { normaliseReading } from '../src/ingestion/payload.js';
import { PARAMETER_KEYS, type ParamKey, type ParameterDefinition } from '../src/common/parameters.js';

const defs = new Map<ParamKey, ParameterDefinition>(PARAMETER_KEYS.map((k, i) => [k, {
  key: k, label: k, shortLabel: k, category: k.startsWith('fan') ? 'fan' : 'particulate', valueType: 'number', unit: null,
  unitConfirmed: false, requiredByDefault: true, minValid: k.startsWith('pm') ? 0 : null, maxValid: null, displayOrder: i, description: null,
}]));
const rules = { maxClockSkewSeconds: 300, maxBackfillSeconds: 86_400 };
const received = new Date('2026-12-09T10:00:00Z');
const run = (payload: Parameters<typeof normaliseReading>[0]) => normaliseReading(payload, defs, PARAMETER_KEYS, received, rules);

describe('payload normalisation', () => {
  it('missing values stay null — never 0', () => {
    const n = run({ readings: { pm10_inlet: 10, fan_in: null } });
    expect(n.values.fan_in).toBeNull();
    expect(n.values.pm10_outlet).toBeNull();
    expect(n.present).toEqual(['pm10_inlet']);
    expect(n.validationStatus).toBe('incomplete');
  });

  it('heartbeat without readings is "empty"', () => {
    expect(run({}).validationStatus).toBe('empty');
  });

  it('negative PM values are rejected as out of range and treated as missing', () => {
    const n = run({ readings: { pm10_inlet: -5 } });
    expect(n.values.pm10_inlet).toBeNull();
    expect(n.notes).toContain('out_of_range:pm10_inlet');
  });

  it('booleans are rejected for numeric parameters (no silent ON/OFF assumption)', () => {
    const n = run({ readings: { fan_in: true } });
    expect(n.values.fan_in).toBeNull();
    expect(n.notes).toContain('invalid_type:fan_in');
  });

  it('booleans are accepted when the parameter is configured as boolean', () => {
    const boolDefs = new Map(defs);
    boolDefs.set('fan_in', { ...defs.get('fan_in')!, valueType: 'boolean' });
    const n = normaliseReading({ readings: { fan_in: true } }, boolDefs, PARAMETER_KEYS, received, rules);
    expect(n.values.fan_in).toBe(1);
  });

  it('unknown parameters are noted and ignored', () => {
    expect(run({ readings: { humidity: 50 } }).notes).toContain('unknown_parameter:humidity');
  });

  it('plausible device timestamps are used; future ones are flagged and replaced by receive time', () => {
    expect(run({ deviceTimestamp: '2026-12-09T09:59:30Z' }).effectiveTs.toISOString()).toBe('2026-12-09T09:59:30.000Z');
    const future = run({ deviceTimestamp: '2026-12-09T11:00:00Z' });
    expect(future.notes).toContain('device_ts_in_future');
    expect(future.effectiveTs).toEqual(received);
  });

  it('implausibly old timestamps (reset clocks) are flagged and replaced', () => {
    const n = run({ deviceTimestamp: '1970-01-01T00:00:00Z' });
    expect(n.notes).toContain('device_ts_too_old');
    expect(n.effectiveTs).toEqual(received);
  });

  it('epoch seconds and milliseconds are both accepted', () => {
    const s = Date.parse('2026-12-09T09:59:00Z') / 1000;
    expect(run({ deviceTimestamp: s }).effectiveTs.toISOString()).toBe('2026-12-09T09:59:00.000Z');
    expect(run({ deviceTimestamp: s * 1000 }).effectiveTs.toISOString()).toBe('2026-12-09T09:59:00.000Z');
  });

  it('malformed timestamps are flagged', () => {
    expect(run({ deviceTimestamp: 'yesterday' }).notes).toContain('device_ts_invalid');
  });

  it('dedupe key: messageId, or trusted timestamp + values', () => {
    expect(run({ messageId: 'abc' }).dedupeKey).toBe('msg:abc');
    const a = run({ deviceTimestamp: '2026-12-09T09:59:30Z', readings: { pm10_inlet: 1 } }).dedupeKey;
    const b = run({ deviceTimestamp: '2026-12-09T09:59:30Z', readings: { pm10_inlet: 2 } }).dedupeKey;
    expect(a).not.toBe(b); // stuck clock with new values is not treated as duplicate
    expect(run({ readings: { pm10_inlet: 1 } }).dedupeKey).toBeNull();
  });
});

import { describe, expect, it } from 'vitest';
import { evaluateStatus, normaliseRequired } from '../src/status/status.engine.js';
import { PARAMETER_KEYS } from '../src/common/parameters.js';

const now = new Date('2026-12-09T10:00:00Z');
const ago = (s: number) => new Date(now.getTime() - s * 1000).toISOString();
const allSeen = (s: number) => Object.fromEntries(PARAMETER_KEYS.map((k) => [k, ago(s)]));
const base = { requiredParameters: [...PARAMETER_KEYS], freshnessSeconds: 60, now };

describe('status engine (pure)', () => {
  it('complete fresh parameters produce ACTIVE', () => {
    const r = evaluateStatus({ ...base, paramLastSeen: allSeen(10), lastContactAt: new Date(ago(10)) });
    expect(r).toMatchObject({ status: 'active', reason: 'all_parameters_fresh', missing: [] });
  });

  it('some missing parameters produce PARTIAL and list what is missing', () => {
    const seen = allSeen(10);
    delete seen.fan_out;
    delete seen.pm25_outlet;
    const r = evaluateStatus({ ...base, paramLastSeen: seen, lastContactAt: new Date(ago(10)) });
    expect(r.status).toBe('partial');
    expect(r.missing).toEqual(['pm25_outlet', 'fan_out']);
  });

  it('a parameter that went stale counts as missing (PARTIAL)', () => {
    const seen = { ...allSeen(10), fan_in: ago(61) };
    expect(evaluateStatus({ ...base, paramLastSeen: seen, lastContactAt: new Date(ago(10)) })).toMatchObject({ status: 'partial', missing: ['fan_in'] });
  });

  it('no fresh parameters produce OFFLINE (stale data)', () => {
    const r = evaluateStatus({ ...base, paramLastSeen: allSeen(120), lastContactAt: new Date(ago(120)) });
    expect(r).toMatchObject({ status: 'offline', reason: 'no_recent_data' });
  });

  it('a single missed packet inside the window does not flip to OFFLINE', () => {
    // last reading 59s ago with a 60s window — still ACTIVE
    expect(evaluateStatus({ ...base, paramLastSeen: allSeen(59), lastContactAt: new Date(ago(59)) }).status).toBe('active');
  });

  it('never-reported pole is OFFLINE with reason never_reported', () => {
    expect(evaluateStatus({ ...base, paramLastSeen: {}, lastContactAt: null })).toMatchObject({ status: 'offline', reason: 'never_reported' });
  });

  it('device connecting but sending no valid parameters is OFFLINE with a distinct reason', () => {
    const r = evaluateStatus({ ...base, paramLastSeen: {}, lastContactAt: new Date(ago(5)) });
    expect(r).toMatchObject({ status: 'offline', reason: 'connected_no_valid_parameters' });
  });

  it('fresh readings again restore ACTIVE', () => {
    expect(evaluateStatus({ ...base, paramLastSeen: allSeen(1), lastContactAt: new Date(ago(1)) }).status).toBe('active');
  });

  it('only required parameters are considered (configurable)', () => {
    const seen = { pm10_inlet: ago(5), pm10_outlet: ago(5) };
    const r = evaluateStatus({ ...base, requiredParameters: ['pm10_inlet', 'pm10_outlet'], paramLastSeen: seen, lastContactAt: new Date(ago(5)) });
    expect(r.status).toBe('active');
  });

  it('invalid / empty required config falls back to all six parameters', () => {
    expect(normaliseRequired([])).toEqual([...PARAMETER_KEYS]);
    expect(normaliseRequired(['nope', 'fan_in', 'fan_in'])).toEqual(['fan_in']);
  });
});

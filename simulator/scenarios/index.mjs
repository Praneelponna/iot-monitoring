// Scenario timelines. Each scenario maps (device, elapsedSeconds) → [mode, missingParams].
// Freshness for demo poles is 30 s (set by seed:demo), so a "silent" device turns OFFLINE ~30 s later.

const cycle = (t, len) => t % len;

/** Scenario 1 — Healthy pole: all configured parameters arrive → ACTIVE. */
export const healthy = () => ['healthy', []];

/** Scenario 2 — Missing parameters: after 20 s, Fan Out and PM2.5 Outlet stop arriving → PARTIAL. */
export const partial = (_d, t) => (t < 20 ? ['healthy', []] : ['partial', ['fan_out', 'pm25_outlet']]);

/** Scenario 3 — Lost communication: after 20 s the device goes silent → OFFLINE once data is stale. */
export const offline = (_d, t) => (t < 20 ? ['healthy', []] : ['silent', []]);

/** Scenario 4 — Device recovery: silent from 20 s to 80 s, then complete readings resume → ACTIVE. */
export const recovery = (_d, t) => (t < 20 || t >= 80 ? ['healthy', []] : ['silent', []]);

/** Communication failure: wrong credentials from 10 s to 60 s → device_communication_failure alert. */
export const badCredentials = (_d, t) => (t >= 10 && t < 60 ? ['bad-credentials', []] : ['healthy', []]);

/**
 * Full demo — every demo pole runs the behaviour assigned by seed:demo, repeating on a
 * 4-minute cycle, so ACTIVE / PARTIAL / OFFLINE / recovery and alerts all appear together.
 */
export function demo(device, t) {
  const c = cycle(t, 240);
  switch (device.scenario) {
    case 'partial': return c < 20 ? ['healthy', []] : ['partial', ['fan_out']];
    case 'offline-then-recover': return c >= 40 && c < 130 ? ['silent', []] : ['healthy', []];
    case 'flaky-fans': return c >= 60 && c < 150 ? ['partial', ['fan_in', 'fan_out']] : ['healthy', []];
    case 'offline': return t < 15 ? ['healthy', []] : ['silent', []];
    case 'bad-credentials': return c >= 30 && c < 90 ? ['bad-credentials', []] : ['healthy', []];
    default: return ['healthy', []];
  }
}

export const SCENARIOS = { demo, healthy, partial, offline, recovery, 'bad-credentials': badCredentials };

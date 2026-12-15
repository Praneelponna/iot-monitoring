#!/usr/bin/env node
/**
 * IoT pole simulator — DEMO DATA ONLY.
 *
 * Sends simulated readings for the demo poles registered by `npm run seed:demo`, through the
 * SAME authenticated ingestion endpoint real devices use (POST /ingest/v1/readings), so the whole
 * pipeline (validation → storage → status engine → alerts → realtime) is exercised.
 *
 *   node simulator/index.mjs --scenario demo --api http://localhost:8080 --interval 5
 *   node simulator/index.mjs --scenario recovery --only DEMO-A01 --duration 120
 *
 * Scenarios: demo | healthy | partial | offline | recovery | bad-credentials
 */
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { SimulatedDevice } from './devices/simulated-device.mjs';
import { SCENARIOS } from './scenarios/index.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const { values: args } = parseArgs({
  options: {
    scenario: { type: 'string', default: process.env.SIM_SCENARIO ?? 'demo' },
    api: { type: 'string', default: process.env.SIM_API_URL ?? process.env.API_BASE_URL ?? 'http://localhost:8080' },
    interval: { type: 'string', default: process.env.SIM_INTERVAL_SECONDS ?? '5' },
    duration: { type: 'string', default: process.env.SIM_DURATION_SECONDS ?? '0' },
    devices: { type: 'string', default: process.env.SIM_DEVICES_FILE ?? resolve(here, 'configuration', 'devices.local.json') },
    only: { type: 'string' },
    quiet: { type: 'boolean', default: false },
  },
});

const scenario = SCENARIOS[args.scenario];
if (!scenario) {
  console.error(`Unknown scenario "${args.scenario}". Choose: ${Object.keys(SCENARIOS).join(', ')}`);
  process.exit(1);
}
let file;
try {
  file = JSON.parse(readFileSync(args.devices, 'utf8'));
} catch {
  console.error(`Cannot read ${args.devices}. Run "npm run seed:demo" in backend/ first.`);
  process.exit(1);
}
const only = args.only ? new Set(args.only.split(',').map((s) => s.trim())) : null;
const entries = file.devices.filter((d) => d.isDemo === true && (!only || only.has(d.poleCode)));
if (!entries.length) { console.error('No demo devices selected.'); process.exit(1); }

const intervalMs = Math.max(1, Number(args.interval)) * 1000;
const durationS = Number(args.duration);
const log = args.quiet ? () => {} : (m) => console.log(`${new Date().toISOString()} ${m}`);
const devices = entries.map((e) => Object.assign(new SimulatedDevice(e, args.api, log), { scenario: e.scenario }));

console.log(`SIMULATOR — DEMO DATA ONLY. Scenario "${args.scenario}", ${devices.length} device(s), every ${intervalMs / 1000}s → ${args.api}`);
const started = Date.now();
let stopping = false;

async function tick() {
  const t = (Date.now() - started) / 1000;
  await Promise.all(devices.map(async (d) => {
    const [mode, missing] = scenario(d, t);
    d.setMode(mode, missing);
    const r = await d.tick();
    if (!r.skipped && r.status !== 201 && r.status !== 200) log(`[${d.poleCode}] HTTP ${r.status} ${r.error ?? ''}`);
  }));
}

function summary() {
  const parts = devices.map((d) => `${d.poleCode}:${d.mode}(${d.sent} ok/${d.failed} err)`);
  console.log(`${new Date().toISOString()} summary ${parts.join('  ')}`);
}

const timer = setInterval(() => {
  if (stopping) return;
  void tick();
  if (durationS > 0 && (Date.now() - started) / 1000 >= durationS) stop();
}, intervalMs);
const sumTimer = setInterval(summary, 30_000);
void tick();

function stop() {
  if (stopping) return;
  stopping = true;
  clearInterval(timer);
  clearInterval(sumTimer);
  summary();
  setTimeout(() => process.exit(0), 300);
}
process.on('SIGINT', stop);
process.on('SIGTERM', stop);

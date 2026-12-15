import { loadConfig, loadDotenv } from './config/env.js';
import { migrate } from './database/migrate.js';
import { buildApp } from './app.js';

loadDotenv();
const config = loadConfig();

if (process.env.MIGRATE_ON_START === 'true') {
  const r = await migrate(config.DATABASE_URL, { ssl: config.DATABASE_SSL });
  if (r.applied.length) console.log(`[migrate] applied ${r.applied.join(', ')}`);
}

const { app, ctx } = await buildApp(config);
await ctx.bus.start();
ctx.realtime.start();
if (config.ENABLE_BACKGROUND_JOBS) ctx.jobs.start();

await app.listen({ host: config.HOST, port: config.PORT });
app.log.info(
  { push: ctx.notifier.providerName, freshnessSeconds: config.STATUS_FRESHNESS_SECONDS, sweepSeconds: config.STATUS_SWEEP_INTERVAL_SECONDS },
  'IoT pole monitoring API ready',
);

let shuttingDown = false;
for (const signal of ['SIGTERM', 'SIGINT'] as const) {
  process.on(signal, () => {
    if (shuttingDown) return;
    shuttingDown = true;
    app.log.info({ signal }, 'shutting down');
    const force = setTimeout(() => process.exit(1), 15_000);
    force.unref();
    app.close().then(() => process.exit(0), () => process.exit(1));
  });
}

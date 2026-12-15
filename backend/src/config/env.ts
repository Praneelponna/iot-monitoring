import { existsSync } from 'node:fs';
import { resolve } from 'node:path';
import dotenv from 'dotenv';
import { z } from 'zod';

/**
 * Loads `.env` from the backend folder first, then the repository root.
 * Real environment variables always win over files.
 */
export function loadDotenv(): void {
  for (const candidate of [resolve(process.cwd(), '.env'), resolve(process.cwd(), '..', '.env')]) {
    if (existsSync(candidate)) dotenv.config({ path: candidate, quiet: true });
  }
}

const bool = z
  .enum(['true', 'false', '1', '0', 'yes', 'no'])
  .transform((v) => v === 'true' || v === '1' || v === 'yes');

const csv = z
  .string()
  .transform((v) => v.split(',').map((s) => s.trim()).filter(Boolean));

const EnvSchema = z.object({
  NODE_ENV: z.enum(['development', 'test', 'production']).default('development'),
  HOST: z.string().default('0.0.0.0'),
  PORT: z.coerce.number().int().min(1).max(65535).default(8080),
  LOG_LEVEL: z.enum(['fatal', 'error', 'warn', 'info', 'debug', 'trace', 'silent']).default('info'),
  TRUST_PROXY: bool.default(false),

  DATABASE_URL: z.string().min(1, 'DATABASE_URL is required'),
  DATABASE_SSL: bool.default(false),
  DATABASE_POOL_MAX: z.coerce.number().int().min(1).max(200).default(10),

  JWT_SECRET: z.string().min(32, 'JWT_SECRET must be at least 32 characters'),
  JWT_ISSUER: z.string().default('iot-pole-monitoring'),
  ACCESS_TOKEN_TTL_SECONDS: z.coerce.number().int().min(60).max(86_400).default(900),
  REFRESH_TOKEN_TTL_DAYS: z.coerce.number().int().min(1).max(365).default(30),

  CORS_ORIGINS: csv.default([]),

  /** Optional shared key for an IoT gateway that submits on behalf of registered devices. */
  IOT_INGESTION_API_KEY: z.string().optional(),
  INGEST_RATE_LIMIT_PER_MINUTE: z.coerce.number().int().min(1).default(120),
  AUTH_RATE_LIMIT_PER_MINUTE: z.coerce.number().int().min(1).default(10),
  INGEST_MAX_CLOCK_SKEW_SECONDS: z.coerce.number().int().min(0).default(300),
  INGEST_MAX_BACKFILL_SECONDS: z.coerce.number().int().min(0).default(7 * 86_400),

  /** Default freshness window — a configurable assumption, NOT a hardware requirement. */
  STATUS_FRESHNESS_SECONDS: z.coerce.number().int().min(5).default(300),
  STATUS_SWEEP_INTERVAL_SECONDS: z.coerce.number().int().min(1).default(15),

  READINGS_RETENTION_DAYS: z.coerce.number().int().min(1).default(400),
  INGESTION_LOG_RETENTION_DAYS: z.coerce.number().int().min(1).default(30),

  FCM_PROJECT_ID: z.string().optional(),
  FCM_CREDENTIALS_PATH: z.string().optional(),

  METRICS_TOKEN: z.string().optional(),
  EVENT_BUS: z.enum(['postgres', 'memory']).default('postgres'),
  ENABLE_BACKGROUND_JOBS: bool.default(true),
});

export type Config = z.infer<typeof EnvSchema>;

function isPlaceholder(v: string | undefined): boolean {
  return !v || /^YOUR_/i.test(v);
}

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  const parsed = EnvSchema.safeParse(env);
  if (!parsed.success) {
    const problems = parsed.error.issues.map((i) => `  - ${i.path.join('.')}: ${i.message}`).join('\n');
    throw new Error(`Invalid environment configuration:\n${problems}`);
  }
  const cfg = parsed.data;
  if (isPlaceholder(cfg.IOT_INGESTION_API_KEY)) cfg.IOT_INGESTION_API_KEY = undefined;
  if (isPlaceholder(cfg.FCM_CREDENTIALS_PATH)) cfg.FCM_CREDENTIALS_PATH = undefined;
  if (isPlaceholder(cfg.FCM_PROJECT_ID)) cfg.FCM_PROJECT_ID = undefined;
  if (isPlaceholder(cfg.METRICS_TOKEN)) cfg.METRICS_TOKEN = undefined;
  if (/^YOUR_/i.test(cfg.JWT_SECRET)) throw new Error('JWT_SECRET is still the placeholder value');
  if (/^YOUR_/i.test(cfg.DATABASE_URL)) throw new Error('DATABASE_URL is still the placeholder value');
  if (cfg.IOT_INGESTION_API_KEY && cfg.IOT_INGESTION_API_KEY.length < 32) {
    throw new Error('IOT_INGESTION_API_KEY must be at least 32 characters when set');
  }
  return cfg;
}

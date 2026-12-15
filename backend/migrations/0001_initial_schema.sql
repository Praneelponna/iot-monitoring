-- =====================================================================
-- 0001 — Initial schema for the IoT Pole & Fan Monitoring system
--
-- The presentation asks for two databases:
--   "Database 1" — pole + IoT data, split into constant and changing data
--   "Database 2" — login information
-- They are implemented as separate PostgreSQL schemas in one database:
--   auth.*   login / session data            (Database 2)
--   iot.*    poles, readings, status, alerts (Database 1)
--   audit.*  administrative audit trail
-- Separate DB roles can be granted per schema (see infrastructure/database/roles.sql).
-- =====================================================================

CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS iot;
CREATE SCHEMA IF NOT EXISTS audit;

CREATE OR REPLACE FUNCTION iot.touch_updated_at() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

-- ---------------------------------------------------------------------
-- auth: users & sessions ("Database 2: log in info")
-- ---------------------------------------------------------------------
CREATE TABLE auth.users (
  id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name                text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  email               text NOT NULL CHECK (email = lower(email) AND email ~ '^[^@\s]+@[^@\s]+$'),
  password_hash       text NOT NULL,                         -- argon2id, never plaintext
  role                text NOT NULL CHECK (role IN ('admin', 'site_worker')),
  status              text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'disabled')),
  last_login_at       timestamptz,
  password_changed_at timestamptz NOT NULL DEFAULT now(),
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX users_email_key ON auth.users (email);
CREATE TRIGGER users_touch BEFORE UPDATE ON auth.users
  FOR EACH ROW EXECUTE FUNCTION iot.touch_updated_at();

-- Opaque refresh tokens, stored only as SHA-256 hashes, rotated on every use.
-- family_id groups a rotation chain so reuse of a revoked token revokes the chain.
CREATE TABLE auth.refresh_tokens (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  family_id   uuid NOT NULL,
  token_hash  text NOT NULL UNIQUE,
  expires_at  timestamptz NOT NULL,
  revoked_at  timestamptz,
  replaced_by uuid,
  user_agent  text,
  ip          text,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX refresh_tokens_user_active_idx ON auth.refresh_tokens (user_id) WHERE revoked_at IS NULL;
CREATE INDEX refresh_tokens_family_idx ON auth.refresh_tokens (family_id);
CREATE INDEX refresh_tokens_expires_idx ON auth.refresh_tokens (expires_at);

-- ---------------------------------------------------------------------
-- iot: sites (work sites that group poles; site workers are assigned to sites)
-- ---------------------------------------------------------------------
CREATE TABLE iot.sites (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code        text NOT NULL UNIQUE CHECK (code ~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$'),
  name        text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 160),
  description text,
  latitude    double precision CHECK (latitude BETWEEN -90 AND 90),
  longitude   double precision CHECK (longitude BETWEEN -180 AND 180),
  is_demo     boolean NOT NULL DEFAULT false,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  CHECK ((latitude IS NULL) = (longitude IS NULL))
);
CREATE TRIGGER sites_touch BEFORE UPDATE ON iot.sites
  FOR EACH ROW EXECUTE FUNCTION iot.touch_updated_at();

CREATE TABLE auth.user_site_assignments (
  user_id    uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  site_id    uuid NOT NULL REFERENCES iot.sites (id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, site_id)
);
CREATE INDEX user_site_assignments_site_idx ON auth.user_site_assignments (site_id);

-- ---------------------------------------------------------------------
-- iot: parameter registry
-- The six IoT parameters from the presentation. Units and the physical meaning of
-- Fan In / Fan Out are NOT known yet, so they are configuration, not assumptions.
-- ---------------------------------------------------------------------
CREATE TABLE iot.parameter_definitions (
  key                 text PRIMARY KEY
                      CHECK (key IN ('pm10_inlet', 'pm10_outlet', 'pm25_inlet', 'pm25_outlet', 'fan_in', 'fan_out')),
  label               text NOT NULL,
  short_label         text NOT NULL,
  category            text NOT NULL CHECK (category IN ('particulate', 'fan')),
  value_type          text NOT NULL DEFAULT 'number' CHECK (value_type IN ('number', 'boolean')),
  unit                text,                                  -- NULL until confirmed against sensor specs
  unit_confirmed      boolean NOT NULL DEFAULT false,
  required_by_default boolean NOT NULL DEFAULT true,
  min_valid           double precision,                      -- optional sanity bounds (NULL = unbounded)
  max_valid           double precision,
  display_order       integer NOT NULL,
  description         text,
  updated_at          timestamptz NOT NULL DEFAULT now(),
  CHECK (min_valid IS NULL OR max_valid IS NULL OR min_valid <= max_valid)
);
CREATE TRIGGER parameter_definitions_touch BEFORE UPDATE ON iot.parameter_definitions
  FOR EACH ROW EXECUTE FUNCTION iot.touch_updated_at();

INSERT INTO iot.parameter_definitions
  (key, label, short_label, category, value_type, unit, unit_confirmed, required_by_default, min_valid, max_valid, display_order, description)
VALUES
  ('pm10_inlet',  'PM10 Inlet',   'PM10 In',   'particulate', 'number', NULL, false, true, 0, NULL, 1,
   'PM10 reading at the pole inlet. Unit to be confirmed against the sensor datasheet.'),
  ('pm10_outlet', 'PM10 Outlet',  'PM10 Out',  'particulate', 'number', NULL, false, true, 0, NULL, 2,
   'PM10 reading at the pole outlet. Unit to be confirmed against the sensor datasheet.'),
  ('pm25_inlet',  'PM2.5 Inlet',  'PM2.5 In',  'particulate', 'number', NULL, false, true, 0, NULL, 3,
   'PM2.5 reading at the pole inlet. Unit to be confirmed against the sensor datasheet.'),
  ('pm25_outlet', 'PM2.5 Outlet', 'PM2.5 Out', 'particulate', 'number', NULL, false, true, 0, NULL, 4,
   'PM2.5 reading at the pole outlet. Unit to be confirmed against the sensor datasheet.'),
  ('fan_in',      'Fan In',       'Fan In',    'fan',         'number', NULL, false, true, NULL, NULL, 5,
   'Fan In value. Physical meaning (state, speed, airflow…) not yet confirmed by hardware specs.'),
  ('fan_out',     'Fan Out',      'Fan Out',   'fan',         'number', NULL, false, true, NULL, NULL, 6,
   'Fan Out value. Physical meaning (state, speed, airflow…) not yet confirmed by hardware specs.');

-- ---------------------------------------------------------------------
-- iot.poles — CONSTANT pole data ("sub table 1")
-- ---------------------------------------------------------------------
CREATE TABLE iot.poles (
  id                    uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  pole_code             text NOT NULL UNIQUE CHECK (pole_code ~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$'), -- "Pole ID"
  name                  text,
  location_text         text NOT NULL CHECK (length(btrim(location_text)) BETWEEN 1 AND 300),  -- "Pole Location"
  latitude              double precision CHECK (latitude BETWEEN -90 AND 90),
  longitude             double precision CHECK (longitude BETWEEN -180 AND 180),
  coordinates_verified  boolean NOT NULL DEFAULT false,
  site_id               uuid REFERENCES iot.sites (id) ON DELETE SET NULL,
  device_id             text NOT NULL UNIQUE CHECK (device_id ~ '^[A-Za-z0-9][A-Za-z0-9:._-]{2,127}$'),
  device_key_hash       text NOT NULL,                       -- SHA-256 of a 256-bit random key
  device_key_rotated_at timestamptz NOT NULL DEFAULT now(),
  installation_date     date,
  installation_notes    text,
  config                jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(config) = 'object'),
  monitoring_enabled    boolean NOT NULL DEFAULT true,
  is_demo               boolean NOT NULL DEFAULT false,      -- simulator/demo poles are always labelled
  created_at            timestamptz NOT NULL DEFAULT now(),
  updated_at            timestamptz NOT NULL DEFAULT now(),
  CHECK ((latitude IS NULL) = (longitude IS NULL))
);
CREATE INDEX poles_site_idx ON iot.poles (site_id);
CREATE INDEX poles_coords_idx ON iot.poles (latitude, longitude) WHERE latitude IS NOT NULL;
CREATE TRIGGER poles_touch BEFORE UPDATE ON iot.poles
  FOR EACH ROW EXECUTE FUNCTION iot.touch_updated_at();

-- ---------------------------------------------------------------------
-- iot.pole_readings — CHANGING data received from IoT devices ("sub table 2")
-- Missing parameters are NULL, never 0.
-- ---------------------------------------------------------------------
CREATE TABLE iot.pole_readings (
  id                 bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  pole_id            uuid NOT NULL REFERENCES iot.poles (id),
  pm10_inlet         double precision,
  pm10_outlet        double precision,
  pm25_inlet         double precision,
  pm25_outlet        double precision,
  fan_in             double precision,
  fan_out            double precision,
  received_at        timestamptz NOT NULL,                   -- server receive time (authoritative)
  device_ts          timestamptz,                            -- device-supplied time, if any
  effective_ts       timestamptz NOT NULL,                   -- time used for history & freshness
  dedupe_key         text,                                   -- messageId or device timestamp
  validation_status  text NOT NULL CHECK (validation_status IN ('complete', 'incomplete', 'empty')),
  validation_notes   text[] NOT NULL DEFAULT '{}',
  present_parameters text[] NOT NULL DEFAULT '{}',
  transport          text NOT NULL DEFAULT 'http',
  raw_payload        jsonb NOT NULL
);
CREATE UNIQUE INDEX pole_readings_dedupe_key ON iot.pole_readings (pole_id, dedupe_key) WHERE dedupe_key IS NOT NULL;
CREATE INDEX pole_readings_pole_time_idx ON iot.pole_readings (pole_id, effective_ts DESC);
CREATE INDEX pole_readings_received_brin ON iot.pole_readings USING brin (received_at);

-- ---------------------------------------------------------------------
-- iot.pole_latest_state — one row per pole, current status & last values
-- ---------------------------------------------------------------------
CREATE TABLE iot.pole_latest_state (
  pole_id             uuid PRIMARY KEY REFERENCES iot.poles (id),
  status              text NOT NULL DEFAULT 'offline' CHECK (status IN ('active', 'partial', 'offline')),
  status_reason       text NOT NULL DEFAULT 'never_reported',
  status_changed_at   timestamptz NOT NULL DEFAULT now(),
  missing_parameters  text[] NOT NULL DEFAULT '{}',
  required_parameters text[] NOT NULL DEFAULT '{}',
  pm10_inlet          double precision,
  pm10_outlet         double precision,
  pm25_inlet          double precision,
  pm25_outlet         double precision,
  fan_in              double precision,
  fan_out             double precision,
  param_last_seen     jsonb NOT NULL DEFAULT '{}'::jsonb,    -- {"pm10_inlet": "<iso ts>", ...}
  last_reading_id     bigint,
  last_reading_at     timestamptz,                           -- newest reading with ≥1 valid parameter
  last_contact_at     timestamptz,                           -- newest authenticated packet of any kind
  last_evaluated_at   timestamptz,
  freshness_seconds   integer NOT NULL,
  updated_at          timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX pole_latest_state_status_idx ON iot.pole_latest_state (status);

-- ---------------------------------------------------------------------
-- iot.pole_status_history — every Active/Partial/Offline transition
-- ---------------------------------------------------------------------
CREATE TABLE iot.pole_status_history (
  id                 bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  pole_id            uuid NOT NULL REFERENCES iot.poles (id),
  previous_status    text CHECK (previous_status IN ('active', 'partial', 'offline')),
  new_status         text NOT NULL CHECK (new_status IN ('active', 'partial', 'offline')),
  reason             text NOT NULL,
  missing_parameters text[] NOT NULL DEFAULT '{}',
  changed_at         timestamptz NOT NULL
);
CREATE INDEX pole_status_history_pole_time_idx ON iot.pole_status_history (pole_id, changed_at DESC);

-- ---------------------------------------------------------------------
-- iot.alert_rules — configurable alert behaviour (admin editable)
-- ---------------------------------------------------------------------
CREATE TABLE iot.alert_rules (
  type             text PRIMARY KEY CHECK (type IN ('pole_offline', 'pole_partial', 'pole_recovered',
                                                     'missing_sensor_data', 'device_communication_failure', 'pm_threshold')),
  enabled          boolean NOT NULL DEFAULT true,
  severity         text NOT NULL CHECK (severity IN ('critical', 'warning', 'info')),
  push             boolean NOT NULL DEFAULT true,
  cooldown_seconds integer NOT NULL DEFAULT 900 CHECK (cooldown_seconds >= 0),
  settings         jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(settings) = 'object'),
  updated_at       timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER alert_rules_touch BEFORE UPDATE ON iot.alert_rules
  FOR EACH ROW EXECUTE FUNCTION iot.touch_updated_at();

INSERT INTO iot.alert_rules (type, enabled, severity, push, cooldown_seconds, settings) VALUES
  ('pole_offline',                 true,  'critical', true,  900, '{}'),
  ('pole_partial',                 true,  'warning',  true,  900, '{}'),
  ('pole_recovered',               true,  'info',     true,  0,   '{}'),
  ('missing_sensor_data',          true,  'warning',  false, 900, '{"afterSeconds": 900}'),
  ('device_communication_failure', true,  'warning',  true,  1800, '{"rejectionThreshold": 5, "windowSeconds": 600}'),
  -- Disabled until approved PM thresholds are supplied (no thresholds are invented here).
  ('pm_threshold',                 false, 'warning',  false, 1800, '{"thresholds": {}}');

-- ---------------------------------------------------------------------
-- iot.alerts
-- ---------------------------------------------------------------------
CREATE TABLE iot.alerts (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  pole_id            uuid NOT NULL REFERENCES iot.poles (id),
  type               text NOT NULL REFERENCES iot.alert_rules (type),
  severity           text NOT NULL CHECK (severity IN ('critical', 'warning', 'info')),
  message            text NOT NULL,
  dedupe_key         text NOT NULL,
  metadata           jsonb NOT NULL DEFAULT '{}'::jsonb,
  occurrence_count   integer NOT NULL DEFAULT 1,
  created_at         timestamptz NOT NULL,
  last_occurred_at   timestamptz NOT NULL,
  acknowledged_at    timestamptz,
  acknowledged_by    uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  resolved_at        timestamptz,
  resolved_by        uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  resolution         text CHECK (resolution IN ('auto_recovered', 'manual', 'superseded')),
  resolution_note    text,
  notification_state text NOT NULL DEFAULT 'pending'
                     CHECK (notification_state IN ('pending', 'sent', 'partial_failure', 'failed', 'suppressed_cooldown',
                                                   'suppressed_rule', 'no_recipients', 'not_configured')),
  CHECK ((resolved_at IS NULL) = (resolution IS NULL))
);
-- Deduplication: at most one unresolved alert per pole + dedupe key.
CREATE UNIQUE INDEX alerts_open_dedupe_key ON iot.alerts (pole_id, dedupe_key) WHERE resolved_at IS NULL;
CREATE INDEX alerts_pole_time_idx ON iot.alerts (pole_id, created_at DESC);
CREATE INDEX alerts_unresolved_idx ON iot.alerts (created_at DESC) WHERE resolved_at IS NULL;
CREATE INDEX alerts_time_idx ON iot.alerts (created_at DESC);
CREATE INDEX alerts_dedupe_resolved_idx ON iot.alerts (pole_id, dedupe_key, resolved_at DESC);

-- ---------------------------------------------------------------------
-- Notifications
-- ---------------------------------------------------------------------
CREATE TABLE iot.notification_tokens (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id      uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  token        text NOT NULL UNIQUE CHECK (length(token) BETWEEN 10 AND 4096),
  platform     text NOT NULL CHECK (platform IN ('android', 'ios', 'web')),
  device_label text,
  created_at   timestamptz NOT NULL DEFAULT now(),
  last_seen_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX notification_tokens_user_idx ON iot.notification_tokens (user_id);

CREATE TABLE iot.notification_preferences (
  user_id      uuid PRIMARY KEY REFERENCES auth.users (id) ON DELETE CASCADE,
  push_enabled boolean NOT NULL DEFAULT true,
  min_severity text NOT NULL DEFAULT 'info' CHECK (min_severity IN ('critical', 'warning', 'info')),
  muted_types  text[] NOT NULL DEFAULT '{}',
  updated_at   timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER notification_preferences_touch BEFORE UPDATE ON iot.notification_preferences
  FOR EACH ROW EXECUTE FUNCTION iot.touch_updated_at();

CREATE TABLE iot.notification_deliveries (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  alert_id   uuid NOT NULL REFERENCES iot.alerts (id) ON DELETE CASCADE,
  user_id    uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  token_id   uuid,
  channel    text NOT NULL DEFAULT 'fcm',
  status     text NOT NULL CHECK (status IN ('sent', 'failed', 'token_invalid', 'skipped_not_configured')),
  error      text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX notification_deliveries_alert_idx ON iot.notification_deliveries (alert_id);
CREATE INDEX notification_deliveries_time_brin ON iot.notification_deliveries USING brin (created_at);

-- ---------------------------------------------------------------------
-- Device connectivity investigation: rejected / duplicate submissions
-- (accepted packets live in pole_readings; this log stays small)
-- ---------------------------------------------------------------------
CREATE TABLE iot.device_ingestion_log (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  pole_id     uuid REFERENCES iot.poles (id) ON DELETE SET NULL,
  device_id   text,
  outcome     text NOT NULL CHECK (outcome IN ('duplicate', 'rejected_auth', 'rejected_unknown_device',
                                               'rejected_validation', 'rejected_disabled')),
  detail      text,
  transport   text NOT NULL DEFAULT 'http',
  remote_addr text,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX device_ingestion_log_pole_idx ON iot.device_ingestion_log (pole_id, created_at DESC);
CREATE INDEX device_ingestion_log_device_idx ON iot.device_ingestion_log (device_id, created_at DESC);
CREATE INDEX device_ingestion_log_time_brin ON iot.device_ingestion_log USING brin (created_at);

-- ---------------------------------------------------------------------
-- audit: administrative changes
-- ---------------------------------------------------------------------
CREATE TABLE audit.audit_logs (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  actor_user_id uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  actor_email   text,
  action        text NOT NULL,
  entity_type   text NOT NULL,
  entity_id     text,
  changes       jsonb,
  ip            text,
  user_agent    text,
  created_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX audit_logs_time_idx ON audit.audit_logs (created_at DESC);
CREATE INDEX audit_logs_entity_idx ON audit.audit_logs (entity_type, entity_id);

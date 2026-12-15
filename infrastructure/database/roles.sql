-- =============================================================================
-- Least-privilege runtime role for the IoT pole monitoring API.
--
--   owner     (e.g. iot_owner)  owns the schemas and tables; runs migrations and backups
--   app_user  (e.g. iot_app)    used by the API at runtime:
--               * SELECT/INSERT/UPDATE/DELETE on auth.* and iot.*
--               * SELECT/INSERT only on audit.* (the audit log is append-only)
--               * no DDL, no access to public.schema_migrations
--
-- Safe to run before OR after the migrations, and safe to re-run (it also resets the
-- app password). Run it as the owner (or a superuser):
--
--   psql "$OWNER_DATABASE_URL" -v ON_ERROR_STOP=1 \
--        -v owner=iot_owner -v app_user=iot_app -v app_password="$APP_DB_PASSWORD" \
--        -v db_name=iot_monitoring -f infrastructure/database/roles.sql
--
-- The docker compose stack runs it automatically on first start (init/10-app-role.sh).
-- =============================================================================

SELECT NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'app_user') AS create_app_role \gset
\if :create_app_role
  CREATE ROLE :"app_user" LOGIN PASSWORD :'app_password' NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION;
\else
  ALTER ROLE :"app_user" LOGIN PASSWORD :'app_password' NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION;
\endif

-- Guard rails for runaway queries / abandoned transactions (idle LISTEN connections are unaffected).
ALTER ROLE :"app_user" SET statement_timeout = '30s';
ALTER ROLE :"app_user" SET idle_in_transaction_session_timeout = '60s';

REVOKE ALL ON DATABASE :"db_name" FROM PUBLIC;
GRANT CONNECT, TEMPORARY ON DATABASE :"db_name" TO :"owner";
GRANT CONNECT ON DATABASE :"db_name" TO :"app_user";
REVOKE CREATE ON SCHEMA public FROM PUBLIC;

-- The migrations use CREATE SCHEMA IF NOT EXISTS, so pre-creating them here is harmless.
CREATE SCHEMA IF NOT EXISTS auth AUTHORIZATION :"owner";
CREATE SCHEMA IF NOT EXISTS iot AUTHORIZATION :"owner";
CREATE SCHEMA IF NOT EXISTS audit AUTHORIZATION :"owner";
REVOKE ALL ON SCHEMA auth, iot, audit FROM PUBLIC;
GRANT USAGE ON SCHEMA auth, iot, audit TO :"app_user";

-- Tables that already exist (when run after the migrations) ...
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA auth, iot TO :"app_user";
GRANT SELECT, INSERT ON ALL TABLES IN SCHEMA audit TO :"app_user";
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA auth, iot, audit TO :"app_user";

-- ... and tables created later by the owner's migrations.
ALTER DEFAULT PRIVILEGES FOR ROLE :"owner" IN SCHEMA auth, iot
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO :"app_user";
ALTER DEFAULT PRIVILEGES FOR ROLE :"owner" IN SCHEMA audit
  GRANT SELECT, INSERT ON TABLES TO :"app_user";
ALTER DEFAULT PRIVILEGES FOR ROLE :"owner" IN SCHEMA auth, iot, audit
  GRANT USAGE, SELECT ON SEQUENCES TO :"app_user";

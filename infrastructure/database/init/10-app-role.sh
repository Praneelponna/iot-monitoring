#!/bin/sh
# Runs once, when the PostgreSQL container initialises an empty data directory
# (official image: /docker-entrypoint-initdb.d). Creates the least-privilege API role.
: "${APP_DB_USER:?APP_DB_USER must be set}"
: "${APP_DB_PASSWORD:?APP_DB_PASSWORD must be set}"

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" \
  -v owner="$POSTGRES_USER" \
  -v app_user="$APP_DB_USER" \
  -v app_password="$APP_DB_PASSWORD" \
  -v db_name="$POSTGRES_DB" \
  -f /opt/iot/roles.sql

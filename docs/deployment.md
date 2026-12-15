# Deployment

> **Status:** these configurations are written and statically checked, but **no production deployment has been performed**.
>
> - Docker was not available on the build machine, so the compose stack and images have **not been run**.
> - What *was* verified: the production TypeScript build, the least-privilege database role script against PostgreSQL 18 (with the API running under that role), and the YAML syntax.
>
> Treat the first deployment as a staging exercise.

## Option A — any cloud VM with Docker (recommended)

Works on any provider (AWS EC2 / Lightsail, Azure, GCP, DigitalOcean, Hetzner, an on-premises
server), because it only needs Docker and a public IP.

```
Internet ──443──▶ caddy (TLS, HSTS) ──▶ backend :8080 ──▶ db :5432   (internal network, no ports)
                                           │                  ▲
                                           └─▶ FCM (outbound) │ backup (nightly pg_dump)
```

| Service | Purpose | Exposed |
|---|---|---|
| `db` | PostgreSQL 18, data in volume `pgdata` | **no** (internal network only) |
| `migrate` | Applies SQL migrations as the schema owner, then exits | no |
| `backend` | API, running as the least-privilege `APP_DB_USER` | no (only through Caddy) |
| `caddy` | HTTPS with automatic certificates; blocks `/metrics` | 80, 443 |
| `backup` | Nightly `pg_dump`, keeping `BACKUP_RETENTION_DAYS` of dumps | no |
| `prometheus` | *(profile `monitoring`)* scrapes `/metrics`, with rules in `infrastructure/monitoring/alerts.yml` | no |
| `simulator` | *(profile `demo`)* DEMO DATA ONLY | no |

### Steps

1. **Server:**
   - Use Ubuntu 24.04 LTS or similar with Docker Engine and the Compose plugin; 2 vCPU and 2–4 GB RAM is enough to start.
   - Firewall: allow 22 (SSH, preferably restricted to your IPs), 80 and 443 only.
2. **DNS:** create an `A`/`AAAA` record, for example `api.example.com`, pointing to the server.
3. **Configure:**
   ```bash
   git clone <your-repo> iot-monitoring && cd iot-monitoring
   cp .env.example .env && chmod 600 .env
   # Fill in every YOUR_* value. Generate secrets with: openssl rand -hex 32
   ```
   The required values are:
   - `JWT_SECRET`
   - `POSTGRES_PASSWORD`
   - `APP_DB_PASSWORD`
   - `API_DOMAIN`
   - `ACME_EMAIL`

   The optional ones are:
   - `IOT_INGESTION_API_KEY`
   - `FCM_PROJECT_ID`
   - `FCM_CREDENTIALS_PATH`
   - `METRICS_TOKEN`
   - `CORS_ORIGINS` (only needed for browser clients)
4. **Push (optional):**
   - Copy the Firebase service-account JSON to `secrets/fcm-service-account.json`, then run `chmod 600` on it.
   - Set `FCM_CREDENTIALS_PATH=/run/secrets/iot/fcm-service-account.json`.
   - If the file is missing or invalid, the API logs a warning and runs with push disabled.
5. **Start:**
   ```bash
   docker compose up -d --build
   docker compose ps                  # backend should become "healthy"
   curl https://api.example.com/health/ready
   ```
6. **First administrator.** The password is generated and printed once. Store it in a password manager.
   ```bash
   docker compose run --rm -e ADMIN_EMAIL=ops@example.com -e ADMIN_NAME="Ops Admin" \
     backend node dist/database/seeds/seed-admin.js
   ```
7. **Sites, poles and users:** sign in to the app as the administrator and add sites, poles and site workers.
   - Enter each pole's real location text. Add coordinates only when they are known.
   - Leave "coordinates verified" off until the location has been checked on site.

### Connecting real devices

To register a device:
1. In **Manage → Poles → Add pole**, enter the Pole ID, location, required parameters and freshness window. The window should match the device's real reporting interval once it is known.
2. Save. The app shows the **Device ID and Device key once**. Copy them into the device or gateway configuration.
3. The device sends each reading over HTTPS:
   ```
   POST https://api.example.com/ingest/v1/readings
   X-Device-Id: <device id>
   X-Device-Key: <device key>
   Content-Type: application/json

   {"messageId":"<unique>","deviceTimestamp":"<ISO-8601>","readings":{"pm10_inlet":…,"pm10_outlet":…,"pm25_inlet":…,"pm25_outlet":…,"fan_in":…,"fan_out":…}}
   ```
4. If a key leaks, use **Rotate device key** on the pole. The old key stops working immediately.

**Before going live**, confirm the following with the hardware team and update the parameter
registry with `PATCH /api/v1/parameters/:key` (admin only; the app does not include an editor for this yet):
- the units
- the valid ranges
- what "Fan In" and "Fan Out" values mean (speed, current, on/off)
- the reporting interval

If devices cannot do HTTPS or use MQTT, add a gateway, or implement
`backend/src/ingestion/mqtt.adapter.ts`, which is stubbed.

### Mobile app release

```bash
cd mobile
cp config/dart_defines.example.json config/dart_defines.prod.json   # API_BASE_URL=https://api.example.com
flutter build appbundle --release --dart-define-from-file=config/dart_defines.prod.json   # Android (Play Store)
flutter build ipa       --release --dart-define-from-file=config/dart_defines.prod.json   # iOS (App Store / TestFlight)
```

Before the first store release:
- Set your own application id and bundle id.
- Set up Android signing (`android/key.properties` plus an upload keystore, both git-ignored) and an Apple team.
- Add app icons.
- For push, add the Firebase config and the APNs key; see [setup.md](setup.md#4-mobile-app).

### Operations

| Task | Command |
|---|---|
| Logs | `docker compose logs -f backend` (JSON lines) |
| Update | `git pull && docker compose up -d --build` (`migrate` runs before the new backend starts) |
| Backups | Written to `infrastructure/docker/backups/iot-<timestamp>.dump`. **Copy them off the server**, for example to object storage. |
| Restore | `docker compose exec -T db pg_restore --clean --if-exists -U "$POSTGRES_USER" -d "$POSTGRES_DB" < infrastructure/docker/backups/<file>.dump`. Rehearse this on staging. |
| Monitoring | `docker compose --profile monitoring up -d`. Point Alertmanager or Grafana at Prometheus over a private network or an SSH tunnel. |
| Rotate `JWT_SECRET` | Change it in `.env` and run `docker compose up -d backend`. Everyone signs in again. |
| Rotate DB passwords | `ALTER ROLE … PASSWORD …` as the owner, then update `.env` and restart. |

The database role script `infrastructure/database/roles.sql` runs automatically when the
database is first created. For an existing or managed database, run it by hand. The command is at
the top of the file.

### Demo mode (never on a production database)

```bash
docker compose run --rm --user "$(id -u):$(id -g)" \
  -e ALLOW_DEMO_SEED=true -e SIMULATOR_CONFIG_DIR=/sim-config \
  -v "$PWD/simulator/configuration:/sim-config" \
  backend node dist/database/seeds/seed-demo.js
docker compose --profile demo up -d simulator
```

Demo poles are flagged `is_demo`, and the app labels them **DEMO** everywhere.

## Option B — Render (managed)

[`infrastructure/deployment/render.yaml`](../infrastructure/deployment/render.yaml) describes:
- a Docker web service for the API, with migrations as a pre-deploy step
- a managed PostgreSQL database with **no public access**

It has **not been applied to a Render account**, so check plan names and the region before using it.

After the first deploy:
1. Open a shell on the web service and run `roles.sql` with `psql "$OWNER_DATABASE_URL"`. Pass the same `-v` variables as in the comment at the top of the file.
2. Set `DATABASE_URL` to the internal URL for `iot_app`.
3. Create the administrator with `node dist/database/seeds/seed-admin.js`.

Render terminates TLS, and `TRUST_PROXY=true` is already set. `/metrics` is public on Render,
so the blueprint generates a `METRICS_TOKEN`.

## Production security checklist

- [ ] `.env` is `chmod 600`, never committed. Secrets are random, 32 characters or more.
- [ ] Only 80/443 are open (and SSH restricted). The database has no published port.
- [ ] The API uses `APP_DB_USER`, not the owner role.
- [ ] HTTPS only. Devices use per-device keys, and `IOT_INGESTION_API_KEY` is set only if a gateway needs it.
- [ ] `CORS_ORIGINS` is empty unless a browser client is deployed.
- [ ] Backups are copied off the server, and a restore has been tested.
- [ ] No demo data in production: `SELECT count(*) FROM iot.poles WHERE is_demo;` returns 0.
- [ ] Parameter units, ranges and freshness windows have been confirmed against the real hardware.
- [ ] Worker location notice: the app reads location only on request and does not store it. Confirm this meets your organisation's policy.

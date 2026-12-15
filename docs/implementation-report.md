# Implementation report

**Date:** 9 December 2026
**Scope:** the IoT Pole & Fan Monitoring system built from *Dashboard App.pptx*, which specifies:
- A single dashboard app.
- Site workers see nearby poles; admins see all poles.
- Three statuses: Active, Offline, Partial.
- A pole data DB, split into constant and changing data, plus a login DB.
- The flow IoT poles → DB → API → app, with alerts and push.
- Flutter, Node.js and SQL.

## 1. Summary

| | Result |
|---|---|
| Backend (Node.js 24, TypeScript, Fastify, PostgreSQL 18) | Built. **70/70 tests pass** against a real PostgreSQL database. Typecheck and production build are clean. |
| Mobile app (Flutter 3.50.2) | Built. **27/27 tests pass**, `flutter analyze` reports no issues. Runs end to end as a web build against the live API. |
| Simulator | Built. Drives 8 DEMO poles through the real ingestion endpoint. |
| End-to-end pipeline | **Verified locally:** simulator → ingestion → PostgreSQL → status engine → alerts → Socket.IO → Flutter UI, with live updates and no refresh. |
| Deployment configuration | Written: Docker, compose, Caddy, PostgreSQL roles, Prometheus, Render. The **DB role script was verified**; **the Docker stack has not been run** (no Docker on the build machine). |
| Push notifications (FCM) | Implemented on both ends. **Not verified**: no Firebase project was available. |
| Native Android/iOS builds, real hardware, cloud hosting | **Not verified.** See §7. |

## 2. Deliverables

| # | Deliverable | Status | Where |
|---|---|---|---|
| 1 | Flutter Android/iOS source | Done | `mobile/`. Not compiled for devices here; see §7. |
| 2 | Node.js backend | Done | `backend/src` |
| 3 | SQL schema | Done | `backend/migrations/0001_initial_schema.sql`. Schemas: `auth`, `iot` (constant and changing data kept separate), `audit`. |
| 4 | Migrations | Done | `npm run migrate`. Checksummed and idempotent. |
| 5 | Authentication and roles | Done | <ul><li>argon2id passwords</li><li>JWT plus rotating refresh tokens with reuse detection</li><li>`admin` / `site_worker` roles, with site scoping in REST and in realtime</li><li>tokens kept in secure storage on the device</li></ul> |
| 6 | IoT ingestion | Done (HTTP) | `/ingest/v1/readings` and `/batch`: <ul><li>per-device keys</li><li>validation; missing values stored as NULL, never 0</li><li>duplicate handling</li><li>clock-skew and backfill rules</li></ul>The MQTT adapter is a documented stub until the device protocol is known. |
| 7 | Active/Partial/Offline engine | Done | Pure function plus sweep. Every transition is recorded with a reason and the missing parameters. |
| 8 | Real-time updates | Done | PostgreSQL LISTEN/NOTIFY → Socket.IO `/realtime` with JWT and per-role rooms. The app reconnects and re-syncs. |
| 9 | Monitoring dashboard | Done | KPIs (Total / Active / Partial / Offline / Unresolved alerts) from live API data, a live/stale/offline sync indicator, problems listed first. |
| 10 | Interactive pole list | Done | Search (Pole ID, name, location, site), status filters, KPI tiles that act as filters, pull to refresh. |
| 11 | Pole detail screens | Done | <ul><li>the six readings, with "Unavailable" plus the last value when stale</li><li>inlet/outlet comparison</li><li>charts, status timeline, alerts</li><li>admin: connectivity, edit, rotate device key</li></ul> |
| 12 | Map support | Done | OpenStreetMap via `flutter_map`: status markers, "near me" radius, directions. Poles without coordinates are listed, never placed. Unverified coordinates are flagged. Demo coordinates are synthetic points near Hyderabad, labelled DEMO. |
| 13 | Historical charts | Done | PM10, PM2.5 and Fans over 1 h / 6 h / 24 h / 7 d. Gaps break the line. A table view is available. Bucketed aggregation on the server. |
| 14 | Alert management | Done | Six alert types with deduplication, cooldowns and auto-resolve. Acknowledge (any user in scope) and resolve with a note (admin). Rules are configurable. |
| 15 | Push integration | Implemented, **not verified** | The backend uses FCM via `firebase-admin`; the app uses `firebase_messaging`. Off unless configured. Deliveries are recorded. |
| 16 | IoT simulator | Done | `simulator/`: scenarios healthy, partial, offline, recovery, flaky, bad credentials. Every output is labelled DEMO. |
| 17 | Responsive layouts | Done | Phone: bottom bar. Tablet: rail. 1024 px and wider: master-detail (iPad landscape). Checked in widget tests and in the browser. |
| 18 | Error handling and offline states | Done | <ul><li>offline cache labelled as stale</li><li>"Live updates paused" banner</li><li>retry states</li><li>token-expiry handling</li><li>location denial handled</li></ul> |
| 19 | Secure API endpoints | Done | <ul><li>role guards on every route, with site scoping (out-of-scope returns 404)</li><li>strict schemas</li><li>rate limits, helmet</li><li>CORS off by default</li><li>audit log</li><li>least-privilege DB role</li></ul> |
| 20 | Cloud deployment config | Written, **not run** | `docker-compose.yml`, `backend/Dockerfile`, `infrastructure/`. See [deployment.md](deployment.md). |
| 21 | API documentation | Done | [api.md](api.md) |
| 22 | Automated tests | Done | 70 backend tests plus 27 Flutter tests. See §4. |
| 23 | Sample test accounts | Done | `npm run seed:demo` generates them with random passwords. See §5. |
| 24 | Setup instructions | Done | [setup.md](setup.md), [deployment.md](deployment.md), [README](../README.md) |
| 25 | Final report | This document | |

## 3. Phases

| Phase | Outcome |
|---|---|
| 1 Initialisation | Monorepo: `backend/`, `mobile/`, `simulator/`, `infrastructure/`, `docs/`. `.gitignore` and `.env.example` files, with no credentials in the repo. |
| 2 Database | The migration covers: <ul><li>users, refresh tokens and site assignments</li><li>sites, poles, parameter registry, readings, latest state</li><li>status history, alert rules, alerts</li><li>notification tokens, preferences and deliveries</li><li>ingestion log, audit log</li></ul>Least-privilege runtime role in `infrastructure/database/roles.sql`. |
| 3 Backend foundation | Fastify 5 with zod 4, validated env config, structured logs, health and readiness checks, Prometheus metrics. |
| 4 IoT ingestion | HTTP adapter plus a transport-independent service. 15 integration tests. |
| 5 Status engine | Pure engine (10 tests) plus service, sweep and transition history. |
| 6 Simulator | Posts through the real API. Bad-credential and offline scenarios exercise the failure paths. |
| 7 Real-time | Socket.IO with JWT. Room scoping, revocation and expiry tested (5 tests). |
| 8 Flutter app | All the screens listed above. Riverpod state, go_router, secure storage, cache. |
| 9 Map | flutter_map with OSM tiles and a configurable tile provider. One-shot location only. |
| 10 Alert engine | 12 tests: dedupe, cooldown, recovery, missing sensor, communication failure, preferences, scoping. |
| 11 Historical data | Raw readings for ranges up to 3 h, buckets beyond. Charts and a table in the app. |
| 12 Responsiveness | Phone, tablet and iPad layouts. Reduced-motion fallbacks. Narrow-tile overflow fixed. |
| 13 Deployment | Compose stack, Dockerfiles, Caddy, Render blueprint. The mobile app points at a hosted API through `--dart-define API_BASE_URL`. **No hosted backend exists yet.** |
| 14 QA | Automated suites plus a manual end-to-end run in the browser. See §4. |

## 4. Verification performed

**Automated**

| Suite | Result |
|---|---|
| `backend: npm run typecheck` | clean (source and tests) |
| `backend: npm test` (Vitest, real PostgreSQL 18) | **70 passed, 0 failed**:<ul><li>auth 13</li><li>ingestion 15</li><li>payload 11</li><li>push provider 4</li><li>realtime 5</li><li>status/alerts 12</li><li>status engine 10</li></ul> |
| `backend: npm run build` | clean; emits `dist/main.js`, `dist/database/migrate.js` and the seeds |
| `mobile: flutter analyze` | no issues |
| `mobile: flutter test` | **27 passed**: models 11, controllers 9, widgets 7 |

**Database least privilege.** Run against PostgreSQL 18 with a throwaway database:
1. Applied `roles.sql` before the migrations.
2. Migrated as the owner.
3. Seeded and ran the API **as the restricted role**.

Login, the summary, ingestion, the status sweep (Active → Offline) and alert creation all worked.
The restricted role was refused each of these:
- `CREATE TABLE`
- `DROP TABLE`
- `CREATE SCHEMA`
- `UPDATE` / `DELETE` on `audit.audit_logs`
- reading `schema_migrations`

Re-running the script was idempotent.

**End-to-end, manual.** Simulator → API → Flutter web build, in a browser:
- **Admin dashboard:** showed 8 DEMO poles, and the KPIs changed live as scenarios cycled. The indicator stayed at "Live · updated just now".
- **Offline pole (DEMO-B02):** showed "Unavailable" with the last values and their times.
- **Partial pole (DEMO-A03):** showed "Not receiving: Fan Out".
- **Trend chart (DEMO-A01):** continuous lines for inlet and outlet, with a crosshair tooltip.
- **Map:** status markers on OSM tiles.
- **Alerts tab:** listed offline, partial and communication-failure alerts. Acknowledging set "Acknowledged by Demo Administrator" and lowered the badge count.
- **Demo site worker:** saw only the 5 Site A poles and the "Poles near me" panel, with no Manage tab.
- **Account switch:** after switching, the dashboard state reset.

**Defects found by this verification and fixed**

| Defect | Fix |
|---|---|
| Realtime events were silently dropped: `socket_io_client` 3.x wraps payloads in a list | `realtimePayload()` plus a regression test |
| Dashboard filter, search and selected pole carried over to the next account after sign-out | The providers reset when the user changes; regression test added |
| A missing or invalid FCM credentials file would crash the API at startup (unhandled rejection) | Validated at startup, falling back to "push disabled" with a warning; 4 tests |
| Debug Android builds could not reach a local HTTP backend | Debug-only network security config. iOS gets `NSAllowsLocalNetworking`. |
| Reading tiles overflowed on narrow screens; the login logo stretched | Layout fixes |

## 5. Sample test accounts

No credentials are committed. `npm run seed:demo` creates the accounts below with random
passwords. They are written to the git-ignored `simulator/configuration/demo-accounts.local.json`,
and re-running the seed rotates them.

| Email | Role | Scope |
|---|---|---|
| `demo.admin@iot-demo.test` | admin | all poles, the Manage tab |
| `demo.worker@iot-demo.test` | site_worker | DEMO Site A (5 poles) |

The seed also creates 8 demo poles, 2 demo sites and per-device keys, written to
`simulator/configuration/devices.local.json`.

`seed:demo` refuses to run when `NODE_ENV=production`, unless `ALLOW_DEMO_SEED=true` is set
explicitly. For real use, run `npm run seed:admin` instead.

## 6. Assumptions (all configurable)

- **Freshness window:** defaults to 300 s, adjustable per pole. Demo poles use 30 s with readings every 5 s. **The real device reporting interval has not been supplied.**
- **Required parameters:** all six by default, adjustable per pole.
- **Units:** not confirmed. They are stored as `unit_confirmed = false` and the app says so.
- **Valid ranges:** the only one set is PM ≥ 0. No physical sensor limits were invented.
- **PM threshold alerts:** disabled, because no approved thresholds were supplied.
- **"Fan In" / "Fan Out":** treated as numeric readings. Their meaning (speed, current or on/off) is to be confirmed.
- **Device transport:** HTTPS with JSON. MQTT is a stub until the protocol is confirmed.
- **Locations:** no real pole locations were provided. Demo coordinates are synthetic, flagged unverified and labelled DEMO. Real poles are entered by admins.
- **Worker location:** used only on demand, never stored or tracked in the background. There is no background location permission.

## 7. Not verified, and why

| Item | Reason / what is needed |
|---|---|
| FCM push delivery (Android and iOS) | Needs a Firebase project, a service-account JSON, client config and an APNs key. The code paths are tested with a recording provider only. |
| Native Android build (APK/AAB) and the manifest merge | No Android SDK on the build machine. |
| iOS build | Needs macOS with Xcode. |
| Docker images and `docker-compose.yml` | Docker not installed. Only the YAML syntax and `npm run build` were checked. |
| Cloud deployment (VM or Render) | No hosting account used. Nothing has been deployed. |
| Physical IoT devices | No hardware or specification available. The simulator stands in for them. |
| Token expiry → live socket re-authentication in the app | Covered by unit and server tests, but not watched live for a full 15-minute expiry. |
| OpenStreetMap public tiles for production traffic | They are for light use only. Use a tile provider account for production. |
| Location permission flows on real devices | Tested with a fake location service. The web build only shows the browser prompt path. |

## 8. Credentials needed for external services

| Service | Values | Where |
|---|---|---|
| Firebase (push) | `FCM_PROJECT_ID`, a service-account JSON (`FCM_CREDENTIALS_PATH`); app `FCM_API_KEY`, `FCM_APP_ID`, `FCM_SENDER_ID`, `FCM_PROJECT_ID`; an APNs key for iOS | backend `.env` and secret file; mobile dart-defines |
| TLS certificates | `API_DOMAIN`, `ACME_EMAIL` (Caddy obtains them automatically) | `.env` |
| Map tiles (production) | `MAPS_TILE_URL`, optionally `MAPS_API_KEY` | mobile dart-defines |
| Optional IoT gateway | `IOT_INGESTION_API_KEY` | `.env` |
| App stores | Android upload keystore, Apple developer team | local, git-ignored |

## 9. Recommended next steps

1. Get the device specification: transport, payload, interval, units, ranges and the meaning of the fan values. Then set the parameter registry and freshness windows, and implement MQTT if needed.
2. Deploy the compose stack to a staging VM, run the end-to-end check from [setup.md](setup.md#end-to-end-check-simulator--api--app) against it, and rehearse a backup restore.
3. Create the Firebase project and verify push on a real Android and iOS device.
4. Build signed Android and iOS releases and test them on devices: location prompts, background/foreground push, tablet layouts.
5. Add an admin screen for the parameter registry and alert rules; today these are API-only.
6. Migrate the app and backend together from FCM registration tokens to FIDs (`register()` / `onRegistered`) once that path has been validated.

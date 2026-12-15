# Architecture

This follows the presentation's workflow: **IoT poles → database → API → mobile app**, with
**API → alert engine → push notifications** alongside it.

```mermaid
flowchart LR
  subgraph Field
    P[IoT pole / gateway]
    S[Simulator<br/>DEMO DATA ONLY]
  end
  subgraph Server["Node.js API (Fastify + TypeScript)"]
    I[Ingestion<br/>/ingest/v1]
    V[Validation +<br/>normalisation]
    SE[Status engine<br/>Active / Partial / Offline]
    AE[Alert engine]
    N[Notification service]
    R[REST /api/v1]
    WS[Socket.IO /realtime]
    J[Background jobs<br/>sweep, retention]
  end
  DB[(PostgreSQL<br/>auth · iot · audit)]
  FCM[Firebase Cloud Messaging]
  APP[Flutter app<br/>Android · iOS]

  P -- HTTPS + device key --> I
  S -- same endpoint --> I
  I --> V --> DB
  V --> SE
  J --> SE
  SE --> DB
  SE --> AE --> DB
  AE --> N --> FCM --> APP
  DB -- LISTEN/NOTIFY --> WS
  R <--> DB
  APP -- JWT --> R
  APP -- JWT --> WS
```

The Flutter app never connects to the database. Everything goes through the authenticated API.

## Components

| Component | Where | Responsibility |
|---|---|---|
| Ingestion | `backend/src/ingestion` | Authenticates devices with a per-device key (or an optional gateway key). Validates against the parameter registry and stores raw readings. Detects duplicates (`messageId`) and applies clock-skew and backfill rules. The HTTP adapter is implemented. An MQTT adapter is stubbed until the device protocol is confirmed. |
| Status engine | `backend/src/status/status.engine.ts` | A pure function, unit-tested: required parameters plus the freshness window give a status and a reason. |
| Status service | `backend/src/status/status.service.ts` | Runs after every reading and on a periodic sweep. Writes `pole_latest_state`, records every transition in `pole_status_history`, and publishes events. |
| Alert engine | `backend/src/alerts` | Turns transitions into alerts (offline, partial, recovered, missing data, communication failure, PM threshold). Deduplicates, applies cooldowns, and auto-resolves on recovery. |
| Notifications | `backend/src/notifications` | Sends push for each alert to users in scope who opted in (FCM). Records every delivery and drops invalid tokens. Push is optional: if it is not configured, deliveries are recorded as skipped. |
| Realtime | `backend/src/realtime` | PostgreSQL `LISTEN/NOTIFY` event bus, so multiple API instances stay consistent. Socket.IO server at `/realtime` with JWT auth and per-role rooms. |
| REST API | `backend/src/*/…routes.ts` | Covers auth, users, sites, poles, readings, history, alerts, parameters, notification settings and audit. |
| Jobs | `backend/src/jobs` | Status sweep, which catches poles that simply stop sending. Data retention. |
| Mobile app | `mobile/` | Flutter app: Riverpod state, go_router navigation, secure token storage, offline cache, realtime updates, map, charts. |
| Simulator | `simulator/` | A zero-dependency Node script. Posts demo readings through the real ingestion endpoint. |

## Status model (exactly three states)

For each pole, a set of **required parameters** (by default all six) and a **freshness window**
(per pole, defaulting to `STATUS_FRESHNESS_SECONDS`):

| Status | Rule | Colour + label |
|---|---|---|
| **ACTIVE** | every required parameter has a valid value inside the window | green + check icon |
| **PARTIAL** | at least one is fresh and at least one is missing | amber + warning icon |
| **OFFLINE** | none are fresh | red + cloud-off icon |

Rules that apply to every status:
- An invalid value (wrong type, out of the configured valid range, unknown key) counts as **missing**. It is never coerced to 0.
- The offline *reason* separates `never_reported`, `no_recent_data` and `connected_no_valid_parameters`.
- Every transition is stored in `iot.pole_status_history`, with the missing parameters at that moment.
- The periodic sweep (`STATUS_SWEEP_INTERVAL_SECONDS`) turns poles that stop reporting into Partial or Offline without needing a new reading.

The freshness window and expected interval are **configurable assumptions**. The real device
reporting interval has not been supplied, so no hardware timing is assumed.

## Data model

Constant pole data is kept separate from changing readings, and authentication is kept in its own schema.

| Schema | Tables | Notes |
|---|---|---|
| `auth` | `users`, `refresh_tokens`, `user_site_assignments` | argon2id password hashes. Refresh tokens are stored only as SHA-256 hashes, rotate on every use, and a reused token revokes its whole family. |
| `iot` (constant) | `sites`, `poles`, `parameter_definitions`, `alert_rules` | **Pole ID** (`pole_code`) and **Pole Location** (`location_text`, optional lat/lng plus a `coordinates_verified` flag). Device id and a key *hash*. Per-pole config. |
| `iot` (changing) | `pole_readings`, `pole_latest_state`, `pole_status_history`, `alerts`, `device_ingestion_log` | `pole_readings` holds **PM10 Inlet, PM10 Outlet, PM2.5 Inlet, PM2.5 Outlet, Fan In, Fan Out**, plus device and received timestamps and validation notes. `pole_latest_state` holds **Pole Status** and the last-seen time of each parameter. |
| `iot` (notifications) | `notification_tokens`, `notification_preferences`, `notification_deliveries` | |
| `audit` | `audit_logs` | Append-only for the API role. |

The full DDL is in `backend/migrations/0001_initial_schema.sql`. Units are stored in
`parameter_definitions` with `unit_confirmed = false` until the sensor datasheet confirms them,
so the app shows "unit not yet confirmed" instead of guessing.

## Security

- **Users:**
  - JWT access tokens (15 min).
  - Opaque, rotating refresh tokens (30 days), stored hashed.
  - Role checks on every route (`admin` or `site_worker`).
  - Site workers are limited to poles on their assigned sites, in the API *and* in realtime rooms.
- **Devices:**
  - A per-device random key, of which only the SHA-256 is stored. It can be rotated from the admin UI and the new key is shown once.
  - An optional shared gateway key for trusted gateways.
  - Rate limited per IP and device.
  - Rejected attempts are logged for the connectivity view.
- **Transport:** TLS terminates at the reverse proxy (Caddy in the compose stack). Production uses HSTS.
- **Database:**
  - No public port.
  - The API runs as a least-privilege role: DML only, and the audit log is append-only (`infrastructure/database/roles.sql`).
  - Migrations run as the owner.
- **Secrets:**
  - Only environment variables or mounted files; nothing is hard-coded.
  - Startup refuses placeholder or short `JWT_SECRET` values.
  - The mobile app keeps tokens in Keychain/Keystore (`flutter_secure_storage`).
- **Privacy:**
  - A worker's location is read once, only when they tap "Find poles near me".
  - It is sent in a POST body, so it never appears in URLs or access logs, and it is not stored.
  - There is no background location permission.
- **Audit:** user, site, pole, key-rotation, alert and parameter changes are written to `audit.audit_logs`.

## Realtime

Clients connect to `/realtime` (Socket.IO) with `auth: { token: <access token> }`. Rooms:
- `admins`
- `site:<id>` (site workers)
- `user:<id>`

When the access token expires the server emits `session.expired`. The app refreshes the token and
reconnects, then re-fetches the authoritative state so it recovers any missed events. Events are
listed in [api.md](api.md#realtime-events).

## Mobile app structure

```
mobile/lib/
  app/        router (role-aware), shell (bottom bar / rail), app theme wiring
  core/       config (dart-defines), API client (token refresh), realtime, cache, providers
  models/     Pole, PoleState, AlertItem, … (null-safe parsing: missing never becomes 0)
  services/   repositories, location (one-shot), push, directions
  features/   authentication, dashboard, poles (details, charts), map, alerts, admin, settings
  widgets/    status badge, KPI tiles, sync indicator, empty/error states
  theme/      light/dark themes, status colours
```

Layouts:

| Width | Layout |
|---|---|
| Below 600 px | Bottom navigation bar |
| 600 px and above | Navigation rail |
| 1024 px and above | Master-detail (pole list beside the details) |
| 1224 px and above | Extended navigation rail |

Animations respect the platform's reduce-motion setting.

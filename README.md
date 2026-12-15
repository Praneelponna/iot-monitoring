# IoT Pole & Fan Monitoring

**Site workers** see the poles and fans near them. **Administrators** monitor the whole network.

IoT poles report six parameters:
- PM10 Inlet
- PM10 Outlet
- PM2.5 Inlet
- PM2.5 Outlet
- Fan In
- Fan Out

The backend turns those reports into exactly three states:

| Status | Meaning |
|---|---|
| **Active** | All required parameters received |
| **Partial** | Some missing |
| **Offline** | None received |

It records the history, raises alerts, and pushes live updates to a Flutter app for Android and iOS.

```
IoT poles ──HTTPS──▶ Node.js API ──▶ PostgreSQL
                         │  ├──▶ Socket.IO ──▶ Flutter app (Android · iOS)
                         └──▶ Alert engine ──▶ Push (FCM)
```

| Folder | What |
|---|---|
| [`backend/`](backend) | Node.js 22+ / TypeScript / Fastify API: ingestion, status engine, alerts, realtime, auth, REST |
| [`mobile/`](mobile) | Flutter app: dashboard, nearby poles, map, pole details with charts, alerts, admin |
| [`simulator/`](simulator) | IoT simulator that posts **demo** data through the real ingestion API |
| [`infrastructure/`](infrastructure) | Database roles, Caddy, Prometheus, Render blueprint, dev web server |
| [`docs/`](docs) | [Architecture](docs/architecture.md) · [API](docs/api.md) · [Setup](docs/setup.md) · [Deployment](docs/deployment.md) · [Implementation report](docs/implementation-report.md) |
| `docker-compose.yml` | Single-host production stack (PostgreSQL internal, HTTPS via Caddy, backups) |

## Quick start (local, with demo data)

**Windows, with PostgreSQL already installed:** one command, run from this folder. It asks for your
PostgreSQL password, creates the databases and `backend/.env`, creates the tables and adds demo data:

```powershell
powershell -ExecutionPolicy Bypass -File .\setup-local.ps1
```

Then start the API with `cd backend; npm run dev` and continue from step 2 below.

**Manual setup (any OS):**

```bash
# 1. API (needs PostgreSQL; see docs/setup.md)
cd backend && npm ci && cp .env.example .env   # edit DATABASE_URL + JWT_SECRET
npm run migrate && npm run seed:demo && npm run dev

# 2. Simulator — DEMO DATA ONLY
cd ../simulator && node index.mjs --scenario demo --api http://localhost:8080

# 3. App
cd ../mobile && flutter pub get
flutter run --dart-define=API_BASE_URL=http://10.0.2.2:8080   # Android emulator
```

## Test accounts

No credentials are stored in this repository.
- `npm run seed:demo` creates two **demo** accounts with **random passwords**. It writes them to the git-ignored `simulator/configuration/demo-accounts.local.json`.
- Re-running the seed rotates the passwords.

| Email | Role | Sees |
|---|---|---|
| `demo.admin@iot-demo.test` | Administrator | All 8 demo poles, Manage tab, connectivity, audit log |
| `demo.worker@iot-demo.test` | Site worker | Only the 5 poles of "DEMO Site A", Nearby, no Manage tab |

For a real deployment, create the first administrator with `npm run seed:admin`. See
[docs/deployment.md](docs/deployment.md).

## Tests

| Suite | Command |
|---|---|
| Backend | `cd backend && npm test` (Vitest, against a real PostgreSQL test database) and `npm run typecheck` |
| Mobile | `cd mobile && flutter analyze && flutter test` |

Results and what has and has not been verified are in the
[implementation report](docs/implementation-report.md).

## Honesty notes

- Demo poles, coordinates and readings are **simulated** and labelled **DEMO** throughout.
- No physical sensor specifications, units or thresholds have been invented. Units show as "not yet confirmed" until they are set.
- Push delivery, the Docker stack, cloud deployment, real devices and native Android/iOS builds were **not verified** in this build. See the report.

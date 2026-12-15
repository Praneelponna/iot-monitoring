# Local setup

## Prerequisites

| Tool | Version | Notes |
|---|---|---|
| Node.js | 22 or newer | Tested with Node 24 |
| PostgreSQL | 13 or newer | Tested with PostgreSQL 18. Any local or Docker instance works. |
| Flutter | 3.50 or newer (Dart 3.14) | Tested with Flutter 3.50.2. Android Studio and/or Xcode are needed for device builds. |

## Windows shortcut: `setup-local.ps1`

If PostgreSQL is installed locally, this one command does sections 1 and 2 for you (databases,
`backend/.env` with a random `JWT_SECRET`, `npm install` if needed, migrations, demo data):

```powershell
powershell -ExecutionPolicy Bypass -File .\setup-local.ps1
```

- It asks for the password of the PostgreSQL user `postgres`, the one chosen when PostgreSQL was installed.
- For another user, port or database name, pass `-DbUser`, `-DbPort` or `-Database`. Pass `-NoDemo` to skip the demo data.
- It is safe to run again. If `backend/.env` exists, it updates only the two database lines and keeps your `JWT_SECRET`.
- Each run of the demo seed issues new demo passwords. It prints them and saves them in `simulator/configuration/demo-accounts.local.json`.
- It connects as the PostgreSQL superuser, which is fine on a development PC. Servers should use the least-privilege roles in [deployment.md](deployment.md).

## 1. Database

Create a database and a user for development. For production, see the least-privilege roles in
[deployment.md](deployment.md).

```sql
CREATE ROLE iot_dev LOGIN PASSWORD 'choose-a-password';
CREATE DATABASE iot_monitoring OWNER iot_dev;
CREATE DATABASE iot_monitoring_test OWNER iot_dev;   -- used by `npm test` (it truncates data)
```

## 2. Backend API

```bash
cd backend
npm ci
cp .env.example .env          # set DATABASE_URL, TEST_DATABASE_URL and a random JWT_SECRET
npm run migrate               # applies backend/migrations/*.sql (idempotent, checksummed)
```

Then create accounts using **one** of these options.

**Option A, real use:** create the first administrator. Without `ADMIN_PASSWORD`, a strong password is generated and printed once.

```bash
ADMIN_EMAIL=ops@example.com ADMIN_NAME="Ops Admin" npm run seed:admin
```

**Option B, demo:** create the DEMO sites, poles and accounts used with the simulator.

```bash
npm run seed:demo
```

Option B writes two git-ignored files:
- `simulator/configuration/devices.local.json` (device keys)
- `simulator/configuration/demo-accounts.local.json` (demo logins)

Then start the API:

```bash
npm run dev                   # http://localhost:8080  (watch mode)
```

Check it with `curl http://localhost:8080/health/ready`. It should return `{"status":"ready",…}`.

Useful scripts:

| Script | Purpose |
|---|---|
| `npm run typecheck` | Type-check the source and the tests |
| `npm test` | Run the Vitest suite. Needs `TEST_DATABASE_URL`. |
| `npm run build` | Compile to `dist/`, as used by the Docker image |

## 3. Simulator (DEMO DATA ONLY)

The simulator posts through the same authenticated ingestion endpoint that real devices use.

```bash
cd simulator
node index.mjs --scenario demo --api http://localhost:8080 --interval 5
```

**Scenarios**

| Scenario | Behaviour |
|---|---|
| `demo` | Each demo pole runs its own story: healthy, partial, offline-then-recover, flaky fans, offline, bad credentials |
| `healthy`, `partial`, `offline`, `recovery`, `bad-credentials` | Every selected pole follows that one behaviour |

**Options**

| Option | Purpose |
|---|---|
| `--only DEMO-A01,DEMO-A02` | Simulate only these poles |
| `--duration 120` | Stop after this many seconds |
| `--quiet` | Suppress per-reading log lines |

The simulator refuses to send for poles that are not flagged `isDemo`.

## 4. Mobile app

```bash
cd mobile
flutter pub get
cp config/dart_defines.example.json config/dart_defines.local.json   # git-ignored; edit API_BASE_URL
flutter run --dart-define-from-file=config/dart_defines.local.json
```

`API_BASE_URL` depends on where the app runs:

| Running on | `API_BASE_URL` |
|---|---|
| Android emulator | `http://10.0.2.2:8080`. The debug build allows HTTP to this address only. |
| Android device over USB | Run `adb reverse tcp:8080 tcp:8080`, then use `http://localhost:8080` |
| iOS simulator | `http://localhost:8080` |
| Physical device on Wi-Fi | `http://<your-computer's-LAN-IP>:8080`, with the backend bound to `HOST=0.0.0.0`. On Android, also add that IP to `android/app/src/debug/res/xml/network_security_config.xml`. |
| Production | `https://api.your-domain` (HTTPS only) |

**Build-time configuration** (`--dart-define`): none of these are secrets that grant server access.

| Key | Default | Purpose |
|---|---|---|
| `API_BASE_URL` | `http://localhost:8080` | REST and ingestion origin |
| `WEBSOCKET_URL` | *(API_BASE_URL)* | Socket.IO origin, if different |
| `MAPS_TILE_URL` | OpenStreetMap | Tile template. `{apiKey}` is replaced with `MAPS_API_KEY`. |
| `MAPS_API_KEY` | – | For a commercial tile provider |
| `MAPS_ATTRIBUTION` | © OpenStreetMap contributors | Shown on the map |
| `ENABLE_PUSH` + `FCM_API_KEY`, `FCM_APP_ID`, `FCM_SENDER_ID`, `FCM_PROJECT_ID` | off | Firebase client options. Push stays off unless all are set. |

> **Map tiles:** OpenStreetMap's public tile servers are for light use only, under their
> [tile usage policy](https://operations.osmfoundation.org/policies/tiles/). For a production
> fleet, point `MAPS_TILE_URL` at a tile provider you have an account with.

**Push notifications (optional).** Before push can work:

1. Create a Firebase project.
2. Add the Android app (`com.iotpole.iot_pole_monitor`) and the iOS app (`com.iotpole.iotPoleMonitor`) to it. Change both ids to your organisation's before publishing.
3. For iOS, upload an APNs key in Firebase and enable the Push Notifications and Background Modes → Remote notifications capabilities in Xcode.
4. Supply the client values above.
5. Give the backend `FCM_CREDENTIALS_PATH`, pointing to a service-account JSON.

**Push has not been tested end to end in this build** (no Firebase project was available).

**Running the app tests**

```bash
flutter analyze
flutter test
```

**Web build (for demos only):**

```bash
flutter build web --dart-define-from-file=config/dart_defines.local.json
node ../infrastructure/dev/serve-web.mjs build/web 8090   # http://localhost:8090
```

Add `http://localhost:8090` to the backend's `CORS_ORIGINS`. Location, push and secure storage
behave differently on the web; the supported targets are Android and iOS.

### Windows: long paths

Some Flutter steps fail with `PathNotFoundException` or shader-compiler errors when the project
sits under a very deep folder. Either:
- enable Windows long-path support, **or**
- open the project from a short path (for example a junction: `mklink /J C:\src\pole C:\deep\path\iot-monitoring`) and run Flutter there.

## End-to-end check (simulator → API → app)

1. Start the API, then the simulator with `--scenario demo`.
2. Sign in to the app with the demo admin from `simulator/configuration/demo-accounts.local.json`.
3. Check that all of these hold:
   - The dashboard shows 8 DEMO poles, and the KPIs change within seconds as scenarios progress, with no manual refresh. The indicator reads **Live**.
   - DEMO-B02 is **Offline**. Its readings show **Unavailable**, never 0, with the last value and its time.
   - DEMO-A03 is **Partial**: "Not receiving: Fan Out".
   - The Alerts tab lists offline, partial and communication-failure alerts. DEMO-B03 is using bad credentials.
   - Acknowledging an alert updates it for every connected user.
4. Sign in as the demo site worker. Only Site A's poles are shown. "Find poles near me" asks for location once, and there is no Manage tab.

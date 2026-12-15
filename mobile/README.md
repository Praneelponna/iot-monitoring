# Pole Monitor — Flutter app

The Android and iOS client for the IoT pole and fan monitoring system. It talks only to the API
(REST and Socket.IO) and never to the database.

```bash
flutter pub get
cp config/dart_defines.example.json config/dart_defines.local.json   # set API_BASE_URL
flutter run --dart-define-from-file=config/dart_defines.local.json
flutter analyze && flutter test
```

| Area | Where |
|---|---|
| Configuration (`--dart-define`) | `lib/core/config.dart` |
| API client with token refresh, realtime, offline cache | `lib/core/` |
| Dashboard (KPIs, search, filters, nearby), master-detail on tablets | `lib/features/dashboard/` |
| Pole details (6 readings, inlet/outlet, trend charts, history, alerts) | `lib/features/poles/` |
| Map (status markers, near me, directions) | `lib/features/map/` |
| Alerts (acknowledge / resolve) | `lib/features/alerts/` |
| Admin (poles, users, sites, audit) | `lib/features/admin/` |

Full setup, device URLs (emulator, simulator, LAN) and push configuration are in
[`../docs/setup.md`](../docs/setup.md).

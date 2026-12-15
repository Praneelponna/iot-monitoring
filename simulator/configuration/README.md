# Simulator configuration

`npm run seed:demo` (in `backend/`) writes two **git-ignored** files here:

| File | Contents |
|---|---|
| `devices.local.json` | Demo device ids + per-device keys used by the simulator |
| `demo-accounts.local.json` | Demo admin / site-worker logins (random passwords) |

Both are regenerated (keys rotated, passwords reset) every time the seed runs.
They contain DEMO credentials only and must never be committed or used in production.

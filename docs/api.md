# API reference

The base URL is `https://<API_DOMAIN>` in production and `http://localhost:8080` in development.

- **JSON:** all bodies are JSON, and every timestamp is ISO-8601 UTC.
- **Unknown fields:** request bodies are strict, so any field not listed here is rejected with `400`.
- **Errors** share one shape:

```json
{ "error": { "code": "invalid_credentials", "message": "Email or password is incorrect", "details": {} } }
```

**Common error codes**

| Code | Meaning |
|---|---|
| `bad_request`, `validation_failed` | 400 — the request is malformed or fails validation (`details` lists each field) |
| `unauthorized`, `invalid_credentials` | 401 — missing or invalid token, or wrong email/password |
| `token_expired` | 401 — access token expired; refresh it and retry |
| `account_disabled` | 401/403 — the account has been disabled |
| `forbidden` | 403 — role or site scope does not allow this |
| `not_found` | 404 |
| `conflict` | 409 — duplicate Pole ID, email, and so on |
| `rate_limited` | 429 |
| `payload_too_large` | 413 |
| `internal_error` | 500 |

**Authentication:** user routes need `Authorization: Bearer <accessToken>`.

| Column | Meaning |
|---|---|
| Auth: `user` | any signed-in user |
| Auth: `admin` | administrators only |
| Scope | Site workers only ever see poles, readings, alerts and events for **their assigned sites**. Anything outside scope returns `404` rather than `403`. |

---

## Health and operations (no prefix, no auth)

| Method | Path | Notes |
|---|---|---|
| GET | `/health/live` | Process is up. Body: `{ status, version }`. |
| GET | `/health/ready` | Database and event bus reachable. Returns `200` when ready and `503` when degraded. |
| GET | `/metrics` | Prometheus metrics. Needs a bearer `METRICS_TOKEN` when one is set. Blocked at the public proxy in the compose stack. |

## Device ingestion — `/ingest/v1`

These routes use device credentials, not user sessions. Production must serve them over HTTPS.

| Header | Value |
|---|---|
| `X-Device-Id` | the pole's device id (set when the pole is registered) |
| `X-Device-Key` | per-device key, shown once on registration or rotation (recommended) |
| `X-Gateway-Key` | instead of `X-Device-Key`: the shared `IOT_INGESTION_API_KEY`, for a trusted gateway |

**POST `/ingest/v1/readings`** (max 64 KB)

```json
{
  "messageId": "a1b2c3-0001",
  "deviceTimestamp": "2026-12-09T10:00:00Z",
  "readings": {
    "pm10_inlet": 41.2, "pm10_outlet": 18.9,
    "pm25_inlet": 22.0, "pm25_outlet": 9.4,
    "fan_in": 1, "fan_out": 1
  },
  "firmwareVersion": "optional",
  "meta": { "anything": "stored raw" }
}
```

How the body is interpreted:
- **`readings`:** any subset of the six keys may be sent.
  - `null` or an absent key means that parameter is *missing*.
  - A value that fails validation (wrong type, outside the configured `minValid`/`maxValid`, unknown key) is treated as missing and noted. It is never coerced to 0.
  - A body without `readings` is a **heartbeat**: it records contact only.
- **`deviceTimestamp`:** optional. Accepts ISO-8601, epoch seconds or epoch milliseconds. It is used when within `INGEST_MAX_CLOCK_SKEW_SECONDS` of server time; otherwise the server receive time is used. Backfill is allowed up to `INGEST_MAX_BACKFILL_SECONDS`.
- **`messageId`:** optional. When present, resending the same message returns `200` with `"duplicate": true` and stores nothing.

Responses: `201` on accept, or `200` for a duplicate.

```json
{ "ack": true, "ok": true, "duplicate": false, "readingId": 1, "poleId": "…", "poleCode": "DEMO-A01",
  "receivedAt": "…", "effectiveTimestamp": "…", "validationStatus": "complete",
  "notes": [], "poleStatus": "active", "missingParameters": [] }
```

Failures:
- `401` — unknown device or wrong key. Every attempt is logged for the connectivity view.
- `400 invalid_payload` — the body does not match the payload schema.
- `403 monitoring_disabled` — monitoring is disabled for this pole.
- `429` — rate limited.

**POST `/ingest/v1/readings/batch`** — `{ "items": [ …1–100 payloads… ] }` (max 512 KB).
Returns `{ accepted, duplicates, rejected, results[] }`.

The parameter keys map to the presentation's names:

| Key | Name |
|---|---|
| `pm10_inlet` | PM10 Inlet |
| `pm10_outlet` | PM10 Outlet |
| `pm25_inlet` | PM2.5 Inlet |
| `pm25_outlet` | PM2.5 Outlet |
| `fan_in` | Fan In |
| `fan_out` | Fan Out |

Units are not confirmed yet (`GET /api/v1/parameters` → `unitConfirmed: false`).

---

## User API — `/api/v1`

### Auth

| Method | Path | Auth | Body / notes |
|---|---|---|---|
| POST | `/auth/login` | — | `{ email, password }` → `{ user, accessToken, accessTokenExpiresAt, refreshToken, refreshTokenExpiresAt }`. Rate limited (`AUTH_RATE_LIMIT_PER_MINUTE`). |
| POST | `/auth/refresh` | — | `{ refreshToken }` → a new token pair. The refresh token **rotates** on every use. Reusing an old one revokes the whole session (`401 refresh_token_reused`). |
| POST | `/auth/logout` | — | `{ refreshToken, pushToken? }` → `204`. Revokes the session and unregisters the device's push token. |
| GET | `/auth/me` | user | Current user. |
| GET | `/meta` | — | Server time, default freshness, sweep interval, push provider (`fcm` or `disabled`), statuses. |

### Poles and readings

| Method | Path | Auth | Notes |
|---|---|---|---|
| GET | `/dashboard/summary` | user | `{ poles: { total, active, partial, offline }, unresolvedAlerts: { total, critical, warning, info, unacknowledged }, serverTime }` |
| GET | `/poles` | user | Query: `status=all\|active\|partial\|offline`, `q` (Pole ID / name / location / site), `siteId`, `sort=status\|code\|updated`, `limit` ≤1000, `offset`, `includeDisabled=true` (admin). Returns `{ poles, total, limit, offset, serverTime }`. |
| POST | `/poles/nearby` | user | `{ latitude, longitude, radiusKm (0.1–100, default 5), limit }` → poles in scope with `distanceKm`. Uses POST so the location never appears in URLs or logs. Only poles with coordinates are included. |
| GET | `/poles/:id` | user | `{ pole }` (see the Pole object below). |
| GET | `/poles/:id/status` | user | Latest state only. |
| GET | `/poles/:id/readings/latest` | user | The last stored reading. |
| GET | `/poles/:id/readings` | user | Query: `from`, `to` (ISO), `resolution=auto\|raw`. Ranges up to 3 h, or `raw`, return individual readings (max 5000). Longer ranges return time buckets (`bucketSeconds`). Each point has `values` (the average), plus `min` and `max`, per parameter. Missing values stay `null`. |
| GET | `/poles/:id/status-history` | user | Query: `limit` ≤500, `before`. Every transition: `previousStatus`, `newStatus`, `reason`, `missingParameters`, `changedAt`. |
| GET | `/poles/:id/connectivity` | admin | Ingestion outcomes, recent rejections (for example bad credentials), last contact. |
| POST | `/poles` | admin | Body fields: <ul><li>`poleCode`, `locationText` (both required)</li><li>`name`, `latitude` + `longitude` (both or neither), `coordinatesVerified`</li><li>`siteId`, `deviceId`, `installationDate`, `installationNotes`</li><li>`config { requiredParameters, freshnessSeconds, expectedIntervalSeconds }`</li><li>`monitoringEnabled`, `isDemo`</li></ul>Returns the pole **and its device key, shown once**. |
| PATCH | `/poles/:id` | admin | Any create field except `poleCode`, `deviceId` and `isDemo`. The status is re-evaluated when the config changes. |
| POST | `/poles/:id/rotate-device-key` | admin | Returns a new key, shown once. The old key stops working immediately. |

**Pole object**

```json
{
  "id": "uuid", "poleCode": "P-0001", "name": "…", "locationText": "…",
  "latitude": 17.44, "longitude": 78.35, "coordinatesVerified": false,
  "site": { "id": "uuid", "code": "SITE-A", "name": "…" },
  "monitoringEnabled": true, "isDemo": false,
  "config": { "requiredParameters": ["pm10_inlet", "…"], "freshnessSeconds": 300 },
  "state": {
    "status": "partial", "statusReason": "missing_parameters", "statusChangedAt": "…",
    "missingParameters": ["fan_out"], "requiredParameters": ["…"],
    "readings": { "pm10_inlet": { "value": 41.2, "receivedAt": "…", "fresh": true },
                  "fan_out":    { "value": null, "receivedAt": null, "fresh": false } },
    "lastReadingAt": "…", "lastContactAt": "…", "freshnessSeconds": 300
  }
}
```

Admins also receive `deviceId` and `deviceKeyRotatedAt`. The device key itself is never returned again.

### Sites, users, parameters, audit

| Method | Path | Auth | Notes |
|---|---|---|---|
| GET | `/sites` | user | Sites in scope, with `poleCount`. |
| POST / PATCH | `/sites`, `/sites/:id` | admin | `{ code, name, description?, latitude?, longitude? }` |
| GET | `/users` | admin | |
| POST | `/users` | admin | `{ name, email, password (≥10), role: admin\|site_worker, siteIds[] }` |
| PATCH | `/users/:id` | admin | `{ name?, role?, status: active\|disabled, siteIds?, password? }`. Disabling a user, or changing their role or password, revokes their sessions. Any change to their access (including sites) also ends their live connections, which reconnect with the new scope. |
| GET | `/parameters` | user | Parameter registry: labels, units, `unitConfirmed`, valid range, required-by-default. |
| PATCH | `/parameters/:key` | admin | Confirm units or valid ranges once the sensor datasheet is available. |
| GET | `/audit-logs` | admin | Query: `limit`, `before`, `entityType`. |

### Alerts

| Method | Path | Auth | Notes |
|---|---|---|---|
| GET | `/alerts` | user | Query: `state=open\|acknowledged\|unresolved\|resolved\|all` (default `unresolved`), `severity`, `type`, `poleId`, `limit`, `before`. |
| GET | `/alerts/:id` | user | |
| POST | `/alerts/:id/acknowledge` | user (in scope) | Records who acknowledged it and when. |
| POST | `/alerts/:id/resolve` | admin | `{ note? }`. Alerts for a pole that recovers also auto-resolve. |
| GET | `/alert-rules` | user | |
| PATCH | `/alert-rules/:type` | admin | `{ enabled?, severity?, push?, cooldownSeconds?, settings? }`. For `pm_threshold`, `settings.thresholds` takes per-parameter limits. It is **disabled by default**, because no approved thresholds were supplied. |

Alert types:

| Type | Default severity |
|---|---|
| `pole_offline` | critical |
| `pole_partial` | warning |
| `pole_recovered` | info |
| `missing_sensor_data` | warning |
| `device_communication_failure` | warning (5 rejected submissions within 10 minutes) |
| `pm_threshold` | disabled |

### Push notifications

| Method | Path | Auth | Notes |
|---|---|---|---|
| POST | `/notifications/tokens` | user | `{ token, platform: android\|ios\|web, deviceLabel? }` → `204` |
| DELETE | `/notifications/tokens` | user | `{ token }` → `204` |
| GET / PUT | `/notifications/preferences` | user | `{ pushEnabled, minSeverity, mutedTypes[] }` |

---

## Realtime events

Connect with Socket.IO to the API origin:

```js
io(API_BASE_URL, { path: '/realtime', transports: ['websocket'], auth: { token: accessToken } })
```

The server sends `server.hello { serverTime, role, siteIds }` on connect. Clients use it to correct for clock offset.

| Event | Payload (summary) | Sent to |
|---|---|---|
| `pole.reading.updated` | `{ poleId, poleCode, siteId, readingId, validationStatus, state }` | admins, the pole's site |
| `pole.status.changed` | `{ poleId, poleCode, siteId, previousStatus, status, reason, missingParameters, changedAt }` | admins, site |
| `pole.active`, `pole.partial`, `pole.offline` | same as `pole.status.changed`, under the event named for the new status | admins, site |
| `pole.metadata.updated` | `{ poleId, siteId, previousSiteId }` (also sent to the previous site when a pole moves) | admins, site(s) |
| `alert.created`, `alert.updated`, `alert.resolved` | the alert object (same shape as `GET /alerts/:id`) | admins, site |
| `session.expired` | `{ reason }` — refresh the token and reconnect | that connection |
| `session.revoked` | `{ reason: "access_changed" }` | that user |

`client.ping` (with an ack) returns the server time. After any reconnect, clients should re-fetch
`/poles` and `/dashboard/summary`, because events are not replayed.

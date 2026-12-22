# RoomAlert Render Cloud Server (`server/`) — Agent Guide

Multi-tenant Node.js + TypeScript + Express backend and built-in Web Portal designed for one-click deployment on **Render** (`../render.yaml`).

## Database Support
- **Production (Render):** Automatically uses PostgreSQL via `DATABASE_URL` (`pg`).
- **Local Dev / Tests:** Automatically falls back to Node's built-in `node:sqlite` (`./roomalert-local.sqlite` or `:memory:` in tests) when `DATABASE_URL` is unset.
- Tables auto-migrate on startup in `src/db.ts`: `companies`, `users`, `devices`, `telemetry_logs`, `alerts`, `firmware_releases`.
- Uploaded OTA `.bin` firmware files are stored directly in `firmware_releases.binary_data` (`BYTEA`/`BLOB`) so Render's ephemeral container disk never loses binaries across redeploys or restarts.

- **SSL** is chosen automatically (Render internal host: off, external host: on). Override with `DATABASE_SSL=true|false`. `PG_POOL_MAX` (default 10) sizes the pool.
- New columns go in `COLUMN_MIGRATIONS`, so existing databases upgrade on startup.

## Background jobs (`src/index.ts`)
- **Offline watchdog**, every 60 s: raises an `offline` alert when a device has been silent for its company's `offline_alert_minutes` (default 15, 0 = off). It closes itself when data returns.
- **Retention**, every 6 h: deletes telemetry older than `TELEMETRY_RETENTION_DAYS`. Off by default (0 = keep forever).
- Render's free web plan sleeps when idle, and the watchdog sleeps with it. Any reporting device keeps it awake; if *every* device goes silent, alerts wait until the next request. Use a paid instance or an uptime pinger on `/health` if that matters.

## Alert rules
One open alert per device/port/type. Acknowledging silences it; it is marked `resolved_at` once the reading is 0.5 °C back inside the band, and only then can a new one be raised.

## Key API Endpoints (`src/app.ts`)

| Method & Path | Auth | Purpose |
|---|---|---|
| `GET /health` | Public | Render health check |
| `GET /api/auth/status` | Public | Returns `{ needsSetup: boolean }` |
| `POST /api/auth/setup` | Public (0 users only) | Creates initial operator company + `superadmin` |
| `POST /api/auth/login` | Public | Returns `{ token, user }` (7-day JWT) |
| `GET /api/auth/me` | JWT | Current user & company |
| `POST /api/auth/password` | JWT | Change own password (`403` if the current one is wrong) |
| `PATCH /api/companies/:id` | JWT (own company, or `superadmin`) | `name`, `offlineAlertMinutes`, `plan` (superadmin) |
| `DELETE /api/users/:id` | JWT (admin) | Remove a user; their token stops working at once |
| `GET/POST /api/companies` | JWT (`superadmin` to create) | Manage client companies |
| `GET /api/users`, `POST /api/companies/:id/users` | JWT (`superadmin`/`company_admin`) | Manage users per company |
| `GET/POST /api/devices`, `PATCH/DELETE /api/devices/:deviceId` | JWT (company-scoped) | Fleet CRUD; `POST` returns one-time `deviceKey` |
| `POST /api/devices/:deviceId/rotate-key` | JWT (admin) | Rotates `X-Device-Key` |
| `POST /api/telemetry` | `X-Device-Key` (or `ALLOW_UNCLAIMED_INGEST=true`) | ESP32 telemetry ingest + threshold alert detection |
| `GET /api/telemetry?deviceId=..&limit=..&from=..&to=..&sample=1` | JWT (company-scoped) | Telemetry history. `sample=1` spreads `limit` points over the whole range (`stride` in the reply) |
| `GET /api/telemetry/export?deviceId=..&from=..&to=..` | JWT (company-scoped) | CSV, one column per probe, max 50,000 rows (`X-Export-Truncated` header if cut) |
| `GET /api/alerts`, `POST /api/alerts/:id/ack` | JWT (company-scoped) | View & acknowledge (admins) temperature and offline alerts |
| `GET /api/firmware/latest` | Public (optional `X-Device-Key`) | ESP32 pull-OTA check (`{ version, url, md5 }`) |
| `GET /api/firmware/download/:id` | Public | Streams `.bin` binary with `Content-Length` + `ETag` |
| `GET/POST/PATCH/DELETE /api/firmware/releases` | JWT (`superadmin` for writes) | Upload `.bin` (multipart field `firmware`) or external URL |

## Web Portal (`public/`)
Served directly at `/` (`index.html`, `styles.css`, `app.js`):
- First-run Superadmin initialization or Login
- Fleet overview with KPI cards, search, live sensor pills, and a multi-zone history chart (24 h / 7 d / 30 d / custom, limits, tooltip, table view, CSV download)
- One-time device credentials with copy buttons (URL, ID, key, or all three)
- Alerts table with one-click Acknowledge, recovery state and offline alerts
- Companies & Users management, offline-alert delay per company, change password
- OTA Firmware release upload & rollout pause/activate

## Commands

```bash
cd server
npm install
npm run dev        # local hot-reload (uses SQLite unless DATABASE_URL is set)
npm run typecheck  # tsc --noEmit
npm test           # vitest integration suite (in-memory SQLite)
# Same suite against a disposable Postgres (all its data is wiped):
TEST_DATABASE_URL=postgres://user:pass@localhost/test npx vitest run --no-file-parallelism
npm run build      # compiles TypeScript to dist/
npm start          # runs dist/index.js
```

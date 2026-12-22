# RoomAlert Render Cloud Server (`server/`) — Agent Guide

Multi-tenant Node.js + TypeScript + Express backend and built-in Web Portal designed for one-click deployment on **Render** (`../render.yaml`).

## Database Support
- **Production (Render):** Automatically uses PostgreSQL via `DATABASE_URL` (`pg`).
- **Local Dev / Tests:** Automatically falls back to Node's built-in `node:sqlite` (`./roomalert-local.sqlite` or `:memory:` in tests) when `DATABASE_URL` is unset.
- Tables auto-migrate on startup in `src/db.ts`: `companies`, `users`, `devices`, `telemetry_logs`, `alerts`, `firmware_releases`.
- Uploaded OTA `.bin` firmware files are stored directly in `firmware_releases.binary_data` (`BYTEA`/`BLOB`) so Render's ephemeral container disk never loses binaries across redeploys or restarts.

## Key API Endpoints (`src/app.ts`)

| Method & Path | Auth | Purpose |
|---|---|---|
| `GET /health` | Public | Render health check |
| `GET /api/auth/status` | Public | Returns `{ needsSetup: boolean }` |
| `POST /api/auth/setup` | Public (0 users only) | Creates initial operator company + `superadmin` |
| `POST /api/auth/login` | Public | Returns `{ token, user }` (7-day JWT) |
| `GET /api/auth/me` | JWT | Current user & company |
| `GET/POST /api/companies` | JWT (`superadmin` to create) | Manage client companies |
| `GET /api/users`, `POST /api/companies/:id/users` | JWT (`superadmin`/`company_admin`) | Manage users per company |
| `GET/POST /api/devices`, `PATCH/DELETE /api/devices/:deviceId` | JWT (company-scoped) | Fleet CRUD; `POST` returns one-time `deviceKey` |
| `POST /api/devices/:deviceId/rotate-key` | JWT (admin) | Rotates `X-Device-Key` |
| `POST /api/telemetry` | `X-Device-Key` (or `ALLOW_UNCLAIMED_INGEST=true`) | ESP32 telemetry ingest + threshold alert detection |
| `GET /api/telemetry?deviceId=..&limit=..` | JWT (company-scoped) | Telemetry history for Flutter app & web portal |
| `GET /api/alerts`, `POST /api/alerts/:id/ack` | JWT (company-scoped) | View & acknowledge temperature breach alerts |
| `GET /api/firmware/latest` | Public (optional `X-Device-Key`) | ESP32 pull-OTA check (`{ version, url, md5 }`) |
| `GET /api/firmware/download/:id` | Public | Streams `.bin` binary with `Content-Length` + `ETag` |
| `GET/POST/PATCH/DELETE /api/firmware/releases` | JWT (`superadmin` for writes) | Upload `.bin` (multipart field `firmware`) or external URL |

## Web Portal (`public/`)
Served directly at `/` (`index.html`, `styles.css`, `app.js`):
- First-run Superadmin initialization or Login
- Fleet overview with KPI cards, search, live sensor pills, and SVG temperature trend chart
- Alerts table with one-click Acknowledge
- Companies & Users management
- OTA Firmware release upload & rollout pause/activate

## Commands

```bash
cd server
npm install
npm run dev        # local hot-reload (uses SQLite unless DATABASE_URL is set)
npm run typecheck  # tsc --noEmit
npm test           # vitest integration suite (multi-tenant + OTA)
npm run build      # compiles TypeScript to dist/
npm start          # runs dist/index.js
```

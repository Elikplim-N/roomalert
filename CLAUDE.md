# RoomAlert Monorepo — Claude Code Handoff & Index

This repository is the complete **RoomAlert** multi-company temperature monitoring platform.

- **GitHub Repository:** `https://github.com/Elikplim-N/roomalert`
- **Local Workspace:** `/home/elikplim/Documents/rtech works/roomalert`
- **Default Branch:** `main`

---

## Architecture Overview (4 Folders)

| Path | Stack | Role | Detailed Guide |
|---|---|---|---|
| `firmware/` | ESP32 / Arduino C++ (`v1.2.0`) | Unified single-binary firmware for all board sizes (1–6 probes). All pins (probes, LEDs, relay, relay polarity, buzzer) are runtime-configurable, stored in NVS + SD, with GPIO probe scanning, pin testing, and pull-OTA. | [`firmware/AGENTS.md`](firmware/AGENTS.md) |
| `server/` | Node.js 22 + Express + TypeScript + PostgreSQL (Render) / `node:sqlite` (local) | **Primary cloud backend & Web Portal.** Multi-company tenant isolation, JWT auth, per-device secret keys (`X-Device-Key`), telemetry storage, threshold alerts, and OTA `.bin` firmware hosting (stored in DB `BYTEA` so Render restarts never lose files). | [`server/AGENTS.md`](server/AGENTS.md) |
| `app/` | Flutter / Dart | Cross-platform technician & monitoring app (**T-Sense**). Supports **Direct LAN/AP** mode (live telemetry + manual pin mapping, presets, auto-scan probes, pin tester, cloud uplink provisioning) AND **Render Cloud** mode. | [`app/AGENTS.md`](app/AGENTS.md) |
| `cloud/` | Cloudflare Worker + D1 | Legacy single-tenant telemetry receiver (kept intact for backward compatibility). | [`cloud/AGENTS.md`](cloud/AGENTS.md) |
| `render.yaml` | Render Blueprint | One-click deploy of `roomalert-cloud` web service + `roomalert-db` PostgreSQL database. | — |

---

## Field Workflow (Flashing Unknown Deployed Boards)

1. Flash the unified `firmware/mrichbiggerDevice.ino` (`v1.2.0`) to any ESP32 board (2W/4W/5W/6W/custom).
2. Connect phone/laptop to the board's AP (`RoomAlert` / `12345678`) or LAN IP and open the **T-Sense** Flutter app (`Settings`).
3. In **Hardware Pin Mapping & Discovery**:
   - Tap **Auto-Scan Probes** (`POST /api/pin_scan`) to detect which GPIOs have DS18B20 probes attached.
   - Use **Pin Tester** (`POST /api/pin_test`) to blink/pulse GPIOs to identify LEDs, relay, and buzzer on undocumented boards.
   - Choose a Quick Preset or set exact pins (or `Disabled` = `-1` for missing relay/buzzer) and relay Active-LOW/HIGH polarity.
   - Tap **Save Pins & Reboot Board** (`POST /api/device_config`) — saves to ESP32 NVS (survives SD swaps & OTA) and `/device.txt`.
4. In **Render Cloud Uplink Provisioning**, paste the Render URL, Device ID, and one-time `ra_live_...` Device Key generated from the Render Web Portal (`POST /api/cloud_config`).

---

## Deploying to Render (2 Minutes)

1. Go to [Render Dashboard](https://dashboard.render.com/) -> **New +** -> **Blueprint**.
2. Connect GitHub repo `Elikplim-N/roomalert` (branch `main`).
3. Render reads [`render.yaml`](render.yaml) and provisions `roomalert-db` (Postgres) + `roomalert-cloud` (Node Web Service) automatically.
4. Open the deployed URL (`https://roomalert-cloud.onrender.com` or your custom domain) — the first-run screen lets you create the operator company & Superadmin account.

---

## Verified Build & Test Commands

```bash
# 1. Render Cloud Server (typecheck + integration tests + build)
cd server && npm ci && npm run typecheck && npm test && npm run build

# 2. Flutter App (static analysis + unit tests)
cd app && flutter pub get && flutter analyze && flutter test

# 3. ESP32 Firmware (Arduino CLI — copy to matching sketch folder first)
mkdir -p /tmp/ra_build/mrichbiggerDevice && \
  cp firmware/mrichbiggerDevice.ino firmware/webpage.h /tmp/ra_build/mrichbiggerDevice/ && \
  arduino-cli compile --fqbn esp32:esp32:esp32 /tmp/ra_build/mrichbiggerDevice
```

---

## Recommended Next Steps for Claude Code

- [ ] **Firmware embedded web UI (`firmware/dashboard.html` & `firmware/webpage.h`):** Mirror the new Pin Configurator, Probe Scanner, Pin Tester, and Cloud Uplink forms in the onboard HTML page (and regenerate `webpage.h`) so technicians can also configure pins from a plain browser without the Flutter app.
- [ ] **Firmware partition & flash headroom:** Currently 95% of default 1.3 MB app partition (`esp32:esp32:esp32`). Consider documenting/using `PartitionScheme=min_spiffs` (1.9 MB app with OTA) or gzipping `webpage.h` to drop flash usage from 95% to ~65%.
- [ ] **Firmware TLS pinning / signed OTA:** `uploadToCloud()` and `checkForUpdate()` currently use `client.setInsecure()` (MD5 verifies integrity, `X-Device-Key` authenticates ingest, but adding Render's root CA cert in `WiFiClientSecure::setCACert(...)` will harden OTA against MITM).
- [ ] **Render Server enhancements:**
  - Add email/WhatsApp/SMS alert notifications when a new `alerts` row is created.
  - Add CSV telemetry export endpoint (`GET /api/telemetry/export?deviceId=...`) and date-range filters in the portal.
  - Add remote command queue (e.g. toggle relay or trigger OTA from the Render portal on next device heartbeat).
  - Add company-level offline watchdog (cron/interval check marking an alert if a device misses uploads for > N minutes).
- [ ] **Flutter App (`app/`):**
  - Replace hardcoded admin/customer `_LoginScreen` credentials with real Render Cloud login (while keeping an offline "Direct Local LAN Setup" shortcut button on the login screen for onsite technicians!).
  - Add multi-device switcher bar on the main dashboard when in Render Cloud mode, plus an in-app **Alerts** feed fetched from `GET /api/alerts`.
  - Add OTA `.bin` local upload button from the app for offline boards (`POST /api/ota`).
- [ ] **Security housekeeping:** Earlier session noted an old GitHub token in `~/Arduino/mrichsmallerDevice/roomalert-2W-mini` remote URL — make sure it is revoked on GitHub.

# RoomAlert Monorepo — Claude Code Handoff & Index

This repository is the complete **RoomAlert** multi-company temperature monitoring platform.

- **GitHub Repository:** `https://github.com/Elikplim-N/roomalert`
- **Local Workspace:** `/home/elikplim/Documents/rtech works/roomalert`
- **Default Branch:** `main`

---

## Architecture Overview (4 Folders)

| Path | Stack | Role | Detailed Guide |
|---|---|---|---|
| `firmware/` | ESP32 / Arduino C++ (`v1.3.2`) | Unified single-binary firmware for all board sizes (1–6 probes). All pins (probes, LEDs, relay, relay polarity, buzzer) are runtime-configurable, stored in NVS + SD, with GPIO probe scanning, pin testing, and pull-OTA. | [`firmware/AGENTS.md`](firmware/AGENTS.md) |
| `server/` | Node.js 22 + Express + TypeScript + PostgreSQL (Render) / `node:sqlite` (local) | **Primary cloud backend & Web Portal.** Multi-company tenant isolation, JWT auth, per-device secret keys (`X-Device-Key`), telemetry storage, threshold alerts, and OTA `.bin` firmware hosting (stored in DB `BYTEA` so Render restarts never lose files). | [`server/AGENTS.md`](server/AGENTS.md) |
| `app/` | Flutter / Dart | Cross-platform technician & monitoring app (**T-Sense**). Supports **Direct LAN/AP** mode (live telemetry + manual pin mapping, presets, auto-scan probes, pin tester, cloud uplink provisioning) AND **Render Cloud** mode. | [`app/AGENTS.md`](app/AGENTS.md) |
| `cloud/` | Cloudflare Worker + D1 | Legacy single-tenant telemetry receiver (kept intact for backward compatibility). | [`cloud/AGENTS.md`](cloud/AGENTS.md) |
| `render.yaml` | Render Blueprint | One-click deploy of `roomalert-cloud` web service + `roomalert-db` PostgreSQL database. | — |

---

## Field Workflow (Flashing Unknown Deployed Boards)

1. Flash the unified `firmware/mrichbiggerDevice.ino` (`v1.3.2`) to any ESP32 board (2W/4W/5W/6W/custom).
   Use the `min_spiffs` partition scheme when flashing over USB (see [`firmware/AGENTS.md`](firmware/AGENTS.md)).
2. Join the device's Wi-Fi (`RoomAlert` / `12345678`) or use its LAN IP. Open the **T-Sense** app and choose **Connect to it over Wi-Fi**, or open `http://192.168.4.1` in a browser. The first visit to **Settings** asks you to create the settings PIN.
3. In **Settings > Wiring**:
   - **Find probes** (`POST /api/pin_scan`) detects which pins have DS18B20 probes attached; **Use these pins** fills them in.
   - **Test** (`POST /api/pin_test`) pulses a pin to identify lights, relay and buzzer on undocumented boards.
   - Pick a board type or set exact pins (`None` = `-1` for a missing relay/buzzer), and tick **Relay works backwards** for active-HIGH relays.
   - **Save and restart** (`POST /api/device_config`) saves to ESP32 NVS (survives SD swaps & OTA) and `/device.txt`.
4. In **Settings > Website link**, paste the server address, device ID and one-time `ra_live_...` key from the web portal (`POST /api/cloud_config`).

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
  cp firmware/mrichbiggerDevice.ino firmware/*.h /tmp/ra_build/mrichbiggerDevice/ && \
  arduino-cli compile --fqbn esp32:esp32:esp32 /tmp/ra_build/mrichbiggerDevice
```

---

## What Changed in v1.3.2

- **Runs cooler:** the main loop now pauses 10 ms per pass instead of spinning, and the processor runs at 160 MHz instead of 240 MHz. Nothing else changes: the page, relay, lights and uploads stay on all the time.
- **No deep sleep, on purpose:** it would drop the device's Wi-Fi and page, the relay and the warning lights between readings. 80 MHz was rejected because of DS18B20 read timing (see the note at `CPU_MHZ`).
- The always-on RoomAlert Wi-Fi is now the largest remaining heat source in software. Turning it off while the router link is up is possible but changes how people connect on site.

---

## What Changed in v1.3.1

- **Device page and app redesigned** around the same two places: **Temperatures** and **Settings** (plus **Alerts** with an account). The top line says what is wrong in words. Shared look: `firmware/dashboard.html` CSS variables and `app/lib/ui.dart`.
- **Who can change what:** on the device, the password only shows readings; every change also needs the **settings PIN**, enforced by the firmware (`X-Settings-Pin`, five tries then a one-minute block). In an account, `viewer` users have no settings at all.
- **Wording:** plain language for users ("device", "pin 13", "website"). Keep it that way; no GPIO, NVS or uplink in the interface.
- The device does not beep on a temperature breach, by decision of the owner. Do not write text that says it does.

**Upgrade note:** until a PIN is created, 1.3.1 behaves like 1.3.0. Once it is, older app versions can read the device but not change it.

---

## What Changed in v1.3

- **Firmware:** Setup tab in the on-board web page (pin mapping, probe scan, pin tester, cloud uplink); page stored gzipped. Scan and pin test moved off the network task (they could trip the watchdog). Verified TLS for uploads and OTA. Changeable board password. Settings kept in NVS as well as SD. Router Wi-Fi reconnects by itself. DS18B20 85 °C power-on readings ignored.
- **Server:** CSV export, date ranges, offline alerts, alert recovery, optional retention, login rate limiting, password change, user removal, input validation, SSL auto-detection. Closed two access gaps: a re-registered device ID exposed the previous company's history, and a removed user's token kept working.
- **Portal:** multi-zone chart, copy buttons, CSV download, offline settings, clear error messages.
- **App:** real cloud sign-in plus On-site setup (demo logins removed), device switcher, alerts feed, commands report real outcomes. Android release builds now have the `INTERNET` permission.

**Upgrade notes:** 1.2 clients that expect `POST /api/pin_scan` to return results directly must poll `GET` instead (the app handles both). Passwords for new accounts need 8+ characters; existing ones still work. Telemetry is kept forever unless you set `TELEMETRY_RETENTION_DAYS`.

---

## Recommended Next Steps for Claude Code

- [ ] **Test v1.3.2 firmware on real hardware** before publishing it as an OTA release. It has only been compiled, not run on a board.
- [ ] **Signed OTA images** (TLS verification and MD5 are in place; signing would also protect against a compromised server).
- [ ] **Alert notifications** by email/WhatsApp/SMS when an `alerts` row is created.
- [ ] **Remote command queue** (toggle relay or trigger OTA from the portal on the next device heartbeat).
- [ ] **App:** upload an OTA `.bin` to offline boards (`POST /api/ota`); register a device in the cloud and send its key to the board in one step.
- [ ] **Security housekeeping:** an old GitHub token was noted in the `~/Arduino/mrichsmallerDevice/roomalert-2W-mini` remote URL — make sure it is revoked on GitHub.

# RoomAlert Monorepo — Agent Handoff

See [`CLAUDE.md`](CLAUDE.md) for the complete architecture index, field workflow, Render deployment instructions, and prioritized next steps.

## Folders

| Folder | Stack | Detailed guide |
|---|---|---|
| `firmware/` | ESP32 / Arduino C++ (`v1.3.1`) | [`firmware/AGENTS.md`](firmware/AGENTS.md) |
| `server/` | Node.js 22 + Express + TypeScript + PostgreSQL (Render) | [`server/AGENTS.md`](server/AGENTS.md) |
| `app/` | Flutter / Dart | [`app/AGENTS.md`](app/AGENTS.md) |
| `cloud/` | Legacy Cloudflare Worker + D1 | [`cloud/AGENTS.md`](cloud/AGENTS.md) |

## Golden Rule: Shared Data Contract

A device reports 1–6 sensor ports. Disconnected ports = `temp: null, conn: false`.

- **Firmware -> Cloud (`POST <cloudUrl>/api/telemetry`, header `X-Device-Key`):**
  `{ deviceId, mac, fw, model, relay, uptime, thresholds: { min, max }, timestamp, rssi, ip, sensors: [{ port, name, temp, conn }] }`
- **Cloud -> App (`GET /api/telemetry?deviceId=X&limit=50`, header `Authorization: Bearer <jwt>`):**
  `{ deviceId, count, stride, readings: [{ id, deviceId, timestamp, createdAt, relay, sensors: [{ port, name, temp, conn }] }] }`
- **Device -> App Direct (`GET /api/status`, Basic Auth `admin` + board password):**
  `{ deviceId, mac, fw, model, time, uptime, sd, relay, ip, thresholds, logInterval, autoUpdate, wifi, cloud, config: { sensors, sensorPins, ledPins, relayPin, relayActiveLow, buzzerPin, autoUpdate, cloudUrl, deviceId, hasDeviceKey }, offsets, ports: [{ id, name, temp, conn }] }`
- **OTA Check (`GET /api/firmware/latest?deviceId=..&model=..&fw=..&mac=..`):**
  `{ version, url, md5, notes, sizeBytes }`

## Build & Verify Commands

```sh
# Render cloud backend
cd server && npm ci && npm run typecheck && npm test && npm run build

# Flutter app
cd app && flutter pub get && flutter analyze && flutter test

# ESP32 firmware
mkdir -p /tmp/ra_build/mrichbiggerDevice && \
  cp firmware/mrichbiggerDevice.ino firmware/*.h /tmp/ra_build/mrichbiggerDevice/ && \
  arduino-cli compile --fqbn esp32:esp32:esp32 /tmp/ra_build/mrichbiggerDevice

# Legacy Cloudflare Worker
cd cloud && npm install && npm test && npx tsc --noEmit
```

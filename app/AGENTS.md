# T-Sense Flutter App (`app/`) — Agent Guide

Cross-platform Flutter dashboard and field-commissioning app for **RoomAlert** (`Android`, `iOS`, `Web`, `Desktop`).

## Connection Modes (`lib/gateway_provider.dart`)
1. **Direct LAN / AP Mode (`ConnectionMode.lan`)** — polls `GET http://<ip>/api/status` with Basic Auth (`admin`/`admin`). Used for local monitoring, relay/buzzer control, calibration, SD management, **Hardware Pin Configuration**, **Probe Auto-Scanning**, **Pin Testing**, and **Render Cloud Uplink Provisioning**.
2. **Render Cloud Mode (`ConnectionMode.cloud`)** — signs in via `POST <renderUrl>/api/auth/login` (JWT), lists company devices (`GET /api/devices`), and polls `GET /api/telemetry?deviceId=<id>&limit=50`.

## Key Files
- `lib/gateway_provider.dart` — state management, LAN/Cloud pollers, `DeviceHardwareConfig`, `ScannedProbe`, `CloudDeviceSummary`, and all ESP32/Render API calls.
- `lib/hardware_config_card.dart` — three dedicated Settings cards:
  - `RenderCloudMonitorCard`: switch between Local LAN & Render Cloud monitoring, sign in, pick company device.
  - `HardwarePinConfigCard`: 1-tap board presets (`2W Mini`, `2W Classic`, `5W`, `6W Standard`, `6W Legacy`), **Auto-Scan Probes**, **Pin Tester**, per-zone probe/LED GPIO dropdowns, relay GPIO + active-LOW/HIGH polarity, buzzer GPIO, duplicate-pin guard, OTA check, and **Save Pins & Reboot Board**.
  - `CloudUplinkCard`: push Render URL, Device ID, and `X-Device-Key` to the ESP32 over local Wi-Fi.
- `lib/main.dart` — main dashboard, charts, alerts, settings views, and login screen.
- `test/hardware_config_test.dart` — unit tests for hardware config & cloud device parsing.

## Commands
```bash
cd app
flutter pub get
flutter analyze
flutter test
flutter run -d chrome   # or target device
```

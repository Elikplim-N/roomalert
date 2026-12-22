# T-Sense Flutter App (`app/`) — Agent Guide

Cross-platform Flutter dashboard and field-commissioning app for **RoomAlert** (`Android`, `iOS`, `Web`, `Desktop`).

## Sign-in (`lib/login_screen.dart`)
- **Cloud account** — server URL + email + password. The token is saved and resumed on the next start; a `401` returns to this screen. `viewer` gets the read-only dashboard, admins get the full one.
- **On-site setup** — board IP (default `192.168.4.1`) + board password, no account needed. Opens Settings directly.
- There are no built-in accounts. The server URL is never prefilled with a guess, so a password cannot be sent to a stranger's server.

## Connection Modes (`lib/gateway_provider.dart`)
1. **Direct LAN / AP Mode (`ConnectionMode.lan`)** — polls `GET http://<ip>/api/status` with Basic Auth (`admin` + board password). Used for local monitoring, relay/buzzer control, calibration, SD management, **Hardware Pin Configuration**, **Probe Auto-Scanning**, **Pin Testing**, and **Render Cloud Uplink Provisioning**.
2. **Render Cloud Mode (`ConnectionMode.cloud`)** — signs in via `POST <renderUrl>/api/auth/login` (JWT), lists company devices (`GET /api/devices`), and polls `GET /api/telemetry?deviceId=<id>&limit=50` and `GET /api/alerts` every 15 s. Board commands are refused with a message in this mode.

## Key Files
- `lib/gateway_provider.dart` — state management, LAN/Cloud pollers, `DeviceHardwareConfig`, `ScannedProbe`, `CloudDeviceSummary`, and all ESP32/Render API calls.
- `lib/hardware_config_card.dart` — three dedicated Settings cards:
  - `RenderCloudMonitorCard`: switch between Local LAN & Render Cloud monitoring, sign in, pick company device.
  - `HardwarePinConfigCard`: 1-tap board presets (`2W Mini`, `2W Classic`, `5W`, `6W Standard`, `6W Legacy`), **Auto-Scan Probes**, **Pin Tester**, per-zone probe/LED GPIO dropdowns, relay GPIO + active-LOW/HIGH polarity, buzzer GPIO, duplicate-pin guard, OTA check, and **Save Pins & Reboot Board**.
  - `CloudUplinkCard`: push Render URL, Device ID, and `X-Device-Key` to the ESP32 over local Wi-Fi.
- `lib/cloud_views.dart` — device switcher bar, cloud alerts feed, connection banner, `reportAction()` (snackbar with the real outcome of a command).
- `lib/main.dart` — main dashboard, charts, LAN alerts, settings views, viewer dashboard.
- `test/provider_test.dart` — provider tests with a mock board/cloud, and phone-width widget tests that fail on layout overflow.
- `test/hardware_config_test.dart` — unit tests for hardware config & cloud device parsing.

## Conventions
- Board commands go through `_board()` / `_command()` and return `null` or a readable error. Don't swallow failures.
- After every `await` in a poller, check `_isCurrent(gen)` before touching state.
- `INTERNET` (Android), local network usage (iOS) and `network.client` (macOS) are declared; release builds need them.

## Commands
```bash
cd app
flutter pub get
flutter analyze
flutter test
flutter run -d chrome   # or target device
```

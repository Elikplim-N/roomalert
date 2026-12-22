# T-Sense Flutter App (`app/`) — Agent Guide

Cross-platform Flutter dashboard and field-commissioning app for **RoomAlert** (`Android`, `iOS`, `Web`, `Desktop`).

## Sign-in (`lib/login_screen.dart`)
- **Cloud account** — server URL + email + password. The token is saved and resumed on the next start; a `401` returns to this screen. Everyone sees the same screens; `viewer` cannot acknowledge alerts or set up devices.
- **Connect to it over Wi-Fi** — device address (default `192.168.4.1`) + device password, no account needed.
- There are no built-in accounts. The server URL is never prefilled with a guess, so a password cannot be sent to a stranger's server.

## Connection Modes (`lib/gateway_provider.dart`)
1. **Direct LAN / AP Mode (`ConnectionMode.lan`)** — polls `GET http://<ip>/api/status` with Basic Auth (`admin` + board password). Reading needs only the password. Changing anything also needs the settings PIN on firmware 1.3.1+ (`settingsLocked`, `unlockSettings()`, sent as `X-Settings-Pin`, held in memory, forgotten after 5 idle minutes).
2. **Render Cloud Mode (`ConnectionMode.cloud`)** — signs in via `POST <renderUrl>/api/auth/login` (JWT), lists company devices (`GET /api/devices`), and polls `GET /api/telemetry?deviceId=<id>&limit=50` and `GET /api/alerts` every 15 s. Board commands are refused with a message in this mode.

## Key Files
- `lib/gateway_provider.dart` — state management, LAN/Cloud pollers, `DeviceHardwareConfig`, `ScannedProbe`, `CloudDeviceSummary`, and all ESP32/Render API calls.
- `lib/ui.dart` — colours, text styles, theme and shared widgets (`Group`, `ValueRow`, `Labeled`, `Notice`, `BusyButton`, `report()`). Use these instead of styling a page by hand.
- `lib/main.dart` — app and tab shell: Temperatures, Alerts (account only), Settings/Account. Bottom bar on phones, top bar from 800 px.
- `lib/temperatures_page.dart` — status sentence, probe rows, relay, history chart, device picker.
- `lib/alerts_page.dart` — alerts kept by the server, with Acknowledge for admins.
- `lib/settings_page.dart` — settings list, one page per topic, and the PIN screen.
- `lib/wiring_page.dart` — installer page: find probes, board types, pins, pin test.
- `test/provider_test.dart` — provider tests with a mock board/cloud, and phone-width widget tests that fail on layout overflow.
- `test/hardware_config_test.dart` — unit tests for hardware config & cloud device parsing.

## Conventions
- Plain words in the interface: "device", "pin 13", "website". One main button per page; red only for something wrong, blue only for things to tap.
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

# RoomAlert ESP32 Firmware (`firmware/`) — Agent Guide

Unified ESP32 (Arduino C++) firmware (`v1.2.0`) for **all** RoomAlert hardware variants (2W, 4W, 5W, 6W, and custom-wired deployed boards).

## Key Capabilities (`mrichbiggerDevice.ino`)
- **Full Runtime Pin Configuration (NVS + SD):**
  - Active sensor count (`1–6`), per-zone `sensorPins`, per-zone `ledPins`, `relayPin` (`-1` = disabled), `relayActiveLow` (`true`/`false`), `buzzerPin` (`-1` = disabled), and `autoUpdate` are ALL runtime settings.
  - Stored in **ESP32 NVS (`Preferences` namespace `"roomalert"`)** so pinouts survive SD card removal/swaps and OTA flashes, AND mirrored to `/device.txt` on the SD card.
- **On-Site Discovery for Unknown Deployed Boards:**
  - `POST /api/pin_scan` — scans safe GPIOs with OneWire and returns every pin where a DS18B20 probe responded + its live temperature.
  - `POST /api/pin_test?pin=<gpio>&mode=blink|high|low` — non-blocking 1.5s test pulse on any safe GPIO to physically identify LEDs, relay, or buzzer.
- **Cloud Uplink & Multi-Tenant Auth:**
  - `POST /api/cloud_config?url=...&device_id=...&device_key=...` — configures Render URL, Device ID, and `X-Device-Key` without pulling the SD card (saved to NVS + `/cloud.txt`).
  - `uploadToCloud()` POSTs rich telemetry (`deviceId`, `mac`, `fw`, `model`, `relay`, `uptime`, `thresholds`, `timestamp`, `sensors[]`) to `<cloudUrl>/api/telemetry` with `X-Device-Key`.
- **Pull-OTA Remote Updates:**
  - Checks `<cloudUrl>/api/firmware/latest?deviceId=..&model=..&fw=..&mac=..` ~30s after boot and every 6h (plus `POST /api/check_update`), verifies 32-char MD5, flashes, and reboots.

## Allowed vs Reserved GPIOs
- **Reserved bus pins (cannot be reassigned):** `5` (SD CS), `18/19/23` (SD SPI), `21/22` (I2C DS3231 RTC), `6–11` (internal flash), `34–39` (input-only).
- **Allowed configurable pins:** `0, 2, 3, 4, 12, 13, 14, 15, 16, 17, 25, 26, 27, 32, 33`.

## Local API Surface (Basic Auth `admin`/`admin`)
- `GET /api/status` — live temperatures, uptime, SD usage, relay, thresholds, offsets, and full `config` object.
- `GET /api/device_config` / `POST /api/device_config` — read/update `sensors`, `sensor_pins`, `led_pins`, `relay_pin`, `relay_active_low`, `buzzer_pin`, `auto_update`, `reboot`.
- `POST /api/cloud_config` — update `url`, `device_id`, `device_key`.
- `POST /api/pin_scan` — scan GPIOs for DS18B20 probes.
- `POST /api/pin_test` — blink/pulse a GPIO for 1.5s.
- `POST /api/check_update` — trigger immediate remote OTA check.
- `POST /api/relay`, `/api/buzzer`, `/api/thresholds`, `/api/rename`, `/api/offset`, `/api/log_interval`, `/api/sync_time`, `/api/wifi`, `/api/sd/clear`, `GET /api/sd/download`, `POST /api/reboot`, `POST /api/ota`.

## Compiling with Arduino CLI / Arduino IDE
- Board: **ESP32 Dev Module** (`esp32:esp32:esp32`, tested on core `3.3.5`).
- Recommended Partition Scheme for extra OTA headroom: **Minimal SPIFFS (1.9MB APP with OTA / 190KB SPIFFS)** (also compiles on default 1.3MB partition at 95% flash).
- Keep `webpage.h` next to `mrichbiggerDevice.ino`.
```bash
mkdir -p /tmp/ra_build/mrichbiggerDevice
cp firmware/mrichbiggerDevice.ino firmware/webpage.h /tmp/ra_build/mrichbiggerDevice/
arduino-cli compile --fqbn esp32:esp32:esp32 /tmp/ra_build/mrichbiggerDevice
```

# RoomAlert ESP32 Firmware (`firmware/`) — Agent Guide

Unified ESP32 (Arduino C++) firmware (`v1.3.2`) for **all** RoomAlert hardware variants (2W, 4W, 5W, 6W, and custom-wired deployed boards).

## Key Capabilities (`mrichbiggerDevice.ino`)
- **Full Runtime Pin Configuration (NVS + SD):**
  - Active sensor count (`1–6`), per-zone `sensorPins`, per-zone `ledPins`, `relayPin` (`-1` = disabled), `relayActiveLow` (`true`/`false`), `buzzerPin` (`-1` = disabled), and `autoUpdate` are ALL runtime settings.
  - Stored in **ESP32 NVS (`Preferences` namespace `"roomalert"`)** so pinouts survive SD card removal/swaps and OTA flashes, AND mirrored to `/device.txt` on the SD card.
- **On-Site Discovery for Unknown Deployed Boards:**
  - `POST /api/pin_scan[?all=1]` starts a background scan (`202 {"status":"scanning"}`); poll `GET /api/pin_scan` until `status` is `ok` for `found[{pin,count,temp,configured}]` and `skipped[]`. Relay/buzzer pins are skipped unless `all=1`.
  - `POST /api/pin_test?pin=<gpio>&mode=blink|high|low[&ms=200..5000]` — test pulse on any allowed GPIO; the pin's normal role is restored afterwards.
- **On-board web UI:** `dashboard.html` has two pages: Temperatures (anyone with the device password) and Settings (also needs the settings PIN). Settings holds the same topics as the app, with pin mapping, scan and tester under Wiring. Run `python3 tools/embed_webpage.py` after editing it.
- **Never block in an HTTP handler.** Handlers run on the async_tcp task, which the watchdog monitors. Queue work and do it in `loop()` (scan, pin test, reboot, upload all do this).
- **Cloud Uplink & Multi-Tenant Auth:**
  - `POST /api/cloud_config?url=...&device_id=...&device_key=...` — configures Render URL, Device ID, and `X-Device-Key` without pulling the SD card (saved to NVS + `/cloud.txt`).
  - `uploadToCloud()` POSTs rich telemetry (`deviceId`, `mac`, `fw`, `model`, `relay`, `uptime`, `thresholds`, `timestamp`, `sensors[]`, `rssi`, `ip`) to `<cloudUrl>/api/telemetry` with `X-Device-Key`.
  - **TLS (`tls=auto|strict|insecure`, NVS key `tls`):** `auto` (default) verifies the certificate and, for telemetry only, falls back to an unverified connection if the certificate check fails (e.g. a proxy, or a new CA). `strict` never falls back. **OTA images are only ever installed over a verified connection**, unless `insecure` is chosen explicitly.
- **Pull-OTA Remote Updates:**
  - Checks `<cloudUrl>/api/firmware/latest?deviceId=..&model=..&fw=..&mac=..` ~30s after boot and every 6h (plus `POST /api/check_update`), verifies TLS + 32-char MD5, flashes, and reboots.

## Allowed vs Reserved GPIOs
- **Reserved bus pins (cannot be reassigned):** `5` (SD CS), `18/19/23` (SD SPI), `21/22` (I2C DS3231 RTC), `6–11` (internal flash), `34–39` (input-only).
- **Allowed configurable pins:** `0, 2, 3, 4, 12, 13, 14, 15, 16, 17, 25, 26, 27, 32, 33`.

## Local API Surface (Basic Auth `admin` / board password, default `admin`)
- `GET /api/status` — live temperatures, uptime, SD usage, relay, thresholds, offsets, and full `config` object.
- `GET /api/device_config` / `POST /api/device_config` — read/update `sensors`, `sensor_pins`, `led_pins`, `relay_pin`, `relay_active_low`, `buzzer_pin`, `auto_update`, `reboot`.
- `POST /api/cloud_config` — update `url`, `device_id`, `device_key`, `tls`. Sends a test reading at once; the result shows in `/api/status` → `cloud`.
- `POST /api/admin_password?password=` — change the board password (4–64 chars). Forgotten? Put an empty `/reset_password.txt` on the SD card and reboot. This also removes the settings PIN.
- **Settings PIN:** `POST /api/settings_pin?pin=<4-8 digits>` sets or changes it; `POST /api/unlock` checks it. Once set, every request that changes something must carry `X-Settings-Pin`, else `403 {"code":"pin"}`; five wrong tries give `429` for a minute. New endpoints that change anything must call `canChange()`, read-only ones `isAuthorized()`. `pinSet` in `/api/status` says whether one exists.
- `POST` / `GET /api/pin_scan` — start / poll the DS18B20 scan.
- `POST /api/pin_test` — blink/pulse a GPIO for 1.5s.
- `POST /api/check_update` — trigger immediate remote OTA check.
- `POST /api/relay`, `/api/buzzer`, `/api/thresholds`, `/api/rename`, `/api/offset`, `/api/log_interval`, `/api/sync_time`, `/api/wifi`, `/api/sd/clear`, `GET /api/sd/download`, `POST /api/reboot`, `POST /api/ota`.

## Compiling with Arduino CLI / Arduino IDE
- Board: **ESP32 Dev Module** (`esp32:esp32:esp32`, tested on core `3.3.5`).
- **Use Partition Scheme "Minimal SPIFFS (1.9MB APP with OTA)"** (`PartitionScheme=min_spiffs`) for every board you flash over USB.

| Partition scheme | Flash used | CA certificates |
|---|---|---|
| `min_spiffs` (recommended) | 1.33 MB of 1.97 MB (67%) | full Mozilla bundle |
| default | 1.27 MB of 1.31 MB (97%) | 8 common roots (`cloud_ca.h`: Let's Encrypt, Google, DigiCert, Sectigo, Amazon) |

- **OTA cannot change the partition table.** Boards already in the field on the default layout must keep getting default-scheme `.bin` files (the min_spiffs image does not fit) until someone re-flashes them over USB. Publish the default-scheme build for a mixed fleet.
- Keep `webpage.h` and `cloud_ca.h` next to `mrichbiggerDevice.ino`. Both are generated:
  - after editing `dashboard.html`: `python3 firmware/tools/embed_webpage.py` (gzips it, 70 KB → 17 KB)
  - to refresh the roots: `python3 firmware/tools/embed_ca_roots.py`
```bash
mkdir -p /tmp/ra_build/mrichbiggerDevice
cp firmware/mrichbiggerDevice.ino firmware/*.h /tmp/ra_build/mrichbiggerDevice/
arduino-cli compile --fqbn esp32:esp32:esp32:PartitionScheme=min_spiffs /tmp/ra_build/mrichbiggerDevice
```

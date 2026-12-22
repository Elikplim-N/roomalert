#include "webpage.h" // Gzipped dashboard (generated from dashboard.html by tools/embed_webpage.py)
#include <Preferences.h> // Built-in ESP32 NVS (survives SD swaps & OTA)
#include <Update.h>      // Built-in ESP32 OTA flash-writing helper
#include <DallasTemperature.h>
#include <ESPAsyncWebServer.h>
#include <HTTPClient.h>       // Outbound POST to the cloud receiver
#include <OneWire.h>
#include <RTClib.h>
#include <SD.h>
#include <SPI.h>
#include <WiFi.h>
#include <WiFiClientSecure.h> // HTTPS transport for the cloud receiver
#include <time.h>             // NTP time sync via configTime()

// ---------------------------------------------------------------------------
// Device Configuration (Runtime-configurable & NVS/SD persisted)
// ---------------------------------------------------------------------------
// ONE unified firmware image for every variant (2W/4W/5W/6W and custom boards).
// MAX_SENSORS is the hardware ceiling (6 physical ports on the main board).
// Sensor count, sensor GPIOs, LED GPIOs, relay GPIO/polarity, and buzzer GPIO
// are ALL runtime settings saved in ESP32 NVS (Preferences) and mirrored to
// /device.txt on the SD card, configurable directly from the T-Sense app:
//     sensors=2
//     sensor_pins=13,14,27,16,4,17
//     led_pins=2,15,15,26,25,12
//     relay_pin=33
//     relay_active_low=1
//     buzzer_pin=32
//     auto_update=1
// Set relay_pin=-1 or buzzer_pin=-1 if a board does not have that peripheral.
#define MAX_SENSORS 6
#define DEFAULT_NUM_SENSORS 6
int numSensors = DEFAULT_NUM_SENSORS;
bool autoUpdate = true; // periodically pull firmware from the cloud (see checkForUpdate)
bool updateCheckRequested = false; // set by POST /api/check_update
unsigned long lastUpdateCheck = 0;
uint8_t sensorPins[MAX_SENSORS] = {13, 14, 27, 16, 4, 17};
uint8_t ledPins[MAX_SENSORS] = {2, 3, 15, 26, 25, 12}; // Zone 1-6 LEDs
int8_t relayPin = 33;          // -1 = disabled
bool relayActiveLow = true;    // true = LOW activates relay, false = HIGH activates
int8_t buzzerPin = 32;         // -1 = disabled

// Fixed bus pins (SPI SD card + I2C RTC)
#define SD_CS 5

Preferences nvs;
bool sdMounted = false;

// Deferred reboot: HTTP handlers run on the async_tcp task, so they must never
// delay()/restart inline (the response would never leave the socket). They
// schedule a reboot instead and loop() performs it once the reply is flushed.
unsigned long rebootAt = 0;
void scheduleReboot(unsigned long inMs = 800) { rebootAt = millis() + inMs; if (rebootAt == 0) rebootAt = 1; }

// Non-blocking hardware pin tester state (for identifying unknown boards).
// The HTTP handler only queues a request; loop() owns every GPIO write.
int8_t activeTestPin = -1;
unsigned long activeTestEnd = 0;
bool activeTestBlink = false;
bool activeTestHigh = true;
unsigned long activeTestToggleAt = 0;
volatile int8_t pendingTestPin = -1;
volatile uint8_t pendingTestMode = 0; // 0 = blink, 1 = high, 2 = low
volatile uint16_t pendingTestMs = 1500;

// Asynchronous DS18B20 probe scanner (POST /api/pin_scan starts it, GET polls).
// Scanning blocks for ~750 ms per probe, which would trip the async_tcp task
// watchdog if done inside the HTTP handler, so loop() runs it instead.
enum ScanState : uint8_t { SCAN_IDLE = 0, SCAN_PENDING, SCAN_RUNNING, SCAN_DONE };
volatile ScanState scanState = SCAN_IDLE;
volatile bool scanIncludeOutputs = false; // also probe the configured relay/buzzer pins
String scanResultJson = "[]";
String scanSkippedJson = "[]";
unsigned long scanFinishedAt = 0;

// Local admin credentials for the web UI / T-Sense app (Basic Auth). The
// password lives in NVS; put a file named /reset_password.txt on the SD card
// and reboot to restore the factory default "admin".
#define DEFAULT_ADMIN_PASSWORD "admin"
String adminPassword = DEFAULT_ADMIN_PASSWORD;

// Settings PIN (4-8 digits, NVS "set_pin"). Once set, the password above only
// lets someone look at readings; everything that changes the device also needs
// this PIN in an X-Settings-Pin header. Empty = not chosen yet, no second check.
String settingsPin = "";
#define PIN_MAX_TRIES 5
#define PIN_LOCKOUT_MS 60000UL
uint8_t pinFailures = 0;
unsigned long pinLockedAt = 0; // 0 = not locked out

int relayOnLevel()  { return relayActiveLow ? LOW : HIGH; }
int relayOffLevel() { return relayActiveLow ? HIGH : LOW; }

void setRelayOutput(bool on) {
  if (relayPin < 0) return;
  digitalWrite(relayPin, on ? relayOnLevel() : relayOffLevel());
}

void setBuzzerOutput(bool on) {
  if (buzzerPin < 0) return;
  digitalWrite(buzzerPin, on ? HIGH : LOW);
}

// ---------------------------------------------------------------------------
// Cloud Telemetry Configuration
// ---------------------------------------------------------------------------
// The device POSTs readings to the Render cloud server (or legacy Cloudflare
// Worker) so the mobile app & web portal can monitor this unit remotely.
// Uploads only happen when connected to a router (STA mode); AP-only operation
// stays fully local. Leave cloudUrl empty to disable cloud uploads entirely.
#define CLOUD_URL "https://roomalert-receiver.elikplim-iot.workers.dev"
#define CLOUD_UPLOAD_INTERVAL_MS 60000UL   // how often to push (default 60s)
#define FW_VERSION "1.3.2"
// Heat: 160 MHz is plenty here. Do not go to 80 MHz without checking probes on
// real boards: OneWire must sample within 15 us and already waits 13 us, so the
// slower clock's call overhead can cause false "disconnected" readings.
#define CPU_MHZ 160
#define LOOP_PAUSE_MS 10 // lets the CPU idle between passes instead of spinning

String cloudUrl = CLOUD_URL;
// Unique id for this unit in the cloud DB. Defaults to "roomAlert-<last 3 MAC
// bytes>" (set in setup()); NVS or /cloud.txt can override it.
String cloudDeviceId = "";
// Per-device secret key issued by the Render cloud server (sent as X-Device-Key).
String cloudDeviceKey = "";

// HTTPS certificate verification for cloud uploads + pull-OTA:
//   TLS_AUTO     (default) verify the server against trusted root CAs. If the
//                chain can't be verified, telemetry still falls back to an
//                unverified connection (the data is authenticated by
//                X-Device-Key), but firmware is NEVER flashed unless verified.
//   TLS_STRICT   verify everything; never fall back.
//   TLS_INSECURE legacy v1.2 behaviour (no verification; MD5 integrity only).
enum TlsMode : uint8_t { TLS_AUTO = 0, TLS_STRICT = 1, TLS_INSECURE = 2 };
uint8_t cloudTlsMode = TLS_AUTO;
const char *tlsModeName(uint8_t m) { return m == TLS_STRICT ? "strict" : (m == TLS_INSECURE ? "insecure" : "auto"); }

// Cloud uplink diagnostics, surfaced in /api/status so technicians get
// immediate feedback after provisioning.
int lastCloudCode = 0;              // HTTP status of last upload (<0 = transport error)
unsigned long lastCloudAttemptAt = 0;
unsigned long lastCloudOkAt = 0;
bool lastCloudVerified = false;     // was the last upload over a verified TLS chain?
bool cloudUploadRequested = false;  // set after /api/cloud_config to push immediately
String lastOtaResult = "";

String defaultDeviceId() {
    uint64_t mac = ESP.getEfuseMac();
    char buf[24];
    snprintf(buf, sizeof(buf), "roomAlert-%02X%02X%02X",
             (unsigned)((mac >> 24) & 0xFF), (unsigned)((mac >> 32) & 0xFF),
             (unsigned)((mac >> 40) & 0xFF));
    return String(buf);
}

// Model name follows the active port count, e.g. "roomAlert-2W".
String modelName() { return "roomAlert-" + String(numSensors) + "W"; }

String escapeJson(const String &in) {
    String out;
    out.reserve(in.length() + 4);
    for (size_t i = 0; i < in.length(); i++) {
        char c = in[i];
        if (c == '"' || c == '\\') out += '\\';
        if (c >= 0x20) out += c;
    }
    return out;
}

// Percent-encode a query-string value (device IDs/MACs sent to the cloud).
String urlEncode(const String &in) {
    static const char *hex = "0123456789ABCDEF";
    String out;
    out.reserve(in.length() * 3);
    for (size_t i = 0; i < in.length(); i++) {
        uint8_t c = (uint8_t)in[i];
        if (isalnum(c) || c == '-' || c == '_' || c == '.' || c == '~') {
            out += (char)c;
        } else {
            out += '%';
            out += hex[c >> 4];
            out += hex[c & 0x0F];
        }
    }
    return out;
}

// Canonical cloud base URL: trimmed, no trailing slashes, no trailing
// /api/telemetry (some technicians paste the full ingest URL). Returns false
// for anything that isn't empty (= cloud disabled) or an http(s):// URL.
bool normalizeCloudUrl(String &u) {
    u.trim();
    while (u.endsWith("/")) u.remove(u.length() - 1);
    if (u.endsWith("/api/telemetry")) u.remove(u.length() - 14);
    while (u.endsWith("/")) u.remove(u.length() - 1);
    if (u.length() == 0) return true;
    if (u.length() > 200) return false;
    return u.startsWith("https://") || u.startsWith("http://");
}

// Zone names live one-per-line in /names.txt and inside JSON, so strip control
// characters and cap the length.
String sanitizeName(String s) {
    String out;
    for (size_t i = 0; i < s.length() && out.length() < 32; i++) {
        char c = s[i];
        if ((uint8_t)c >= 0x20 && c != 0x7F) out += c;
    }
    out.trim();
    return out;
}

void saveCloudConfig() {
    if (nvs.begin("roomalert", false)) {
        nvs.putString("cloud_url", cloudUrl);
        nvs.putString("device_id", cloudDeviceId);
        nvs.putString("device_key", cloudDeviceKey);
        nvs.putUChar("tls", cloudTlsMode);
        nvs.end();
    }
    if (sdMounted) {
        SD.remove("/cloud.txt");
        File f = SD.open("/cloud.txt", FILE_WRITE);
        if (f) {
            f.println(cloudUrl);
            f.println(cloudDeviceId);
            if (cloudDeviceKey.length() > 0) f.println(cloudDeviceKey);
            f.close();
        }
    }
}

void loadCloudConfig() {
    if (!sdMounted) return;
    if (!SD.exists("/cloud.txt")) {
        saveCloudConfig();
        Serial.println("[SD] Created /cloud.txt from active cloud config");
        return;
    }
    File f = SD.open("/cloud.txt");
    if (f) {
        bool hasUrlLine = f.available();
        String u = hasUrlLine ? f.readStringUntil('\n') : "";
        String id = f.available() ? f.readStringUntil('\n') : "";
        String key = f.available() ? f.readStringUntil('\n') : "";
        f.close();
        u.trim(); id.trim(); key.trim();
        // A present-but-blank first line means "cloud disabled" on purpose.
        if (hasUrlLine && normalizeCloudUrl(u)) cloudUrl = u;
        if (id.length() > 0) cloudDeviceId = id;
        if (key.length() > 0) cloudDeviceKey = key;
        // Mirror into NVS so config survives SD card removal
        if (nvs.begin("roomalert", false)) {
            nvs.putString("cloud_url", cloudUrl);
            nvs.putString("device_id", cloudDeviceId);
            nvs.putString("device_key", cloudDeviceKey);
            nvs.putUChar("tls", cloudTlsMode);
            nvs.end();
        }
        Serial.println("[SD] Loaded /cloud.txt cloud config");
    }
}

// ---------------------------------------------------------------------------
// Hardware Pin Validation & Persistence (NVS + SD)
// ---------------------------------------------------------------------------
// GPIOs safe for sensors, LEDs, relay, or buzzer: output-capable, not flash
// (6-11), not input-only (34-39), and not claimed by fixed SD SPI / I2C buses.
// Explicit allow-list: GPIO 1 (UART TX / serial log), 20, 24 and 28-31 (do not
// exist on the ESP32) are rejected even though they sit inside 0-33.
const uint8_t ALLOWED_PINS[] = {0, 2, 3, 4, 12, 13, 14, 15, 16, 17, 25, 26, 27, 32, 33};
bool pinAllowed(int p) {
  for (uint8_t a : ALLOWED_PINS) if (p == a) return true;
  return false;
}

// Parse "a,b,..." into out[0..parsed-1], requiring at least minCount and at most
// MAX_SENSORS entries. Unspecified trailing slots keep their previous values.
bool parsePinList(const String &csv, uint8_t *out, int minCount) {
  int start = 0, n = 0;
  while (n < MAX_SENSORS) {
    int comma = csv.indexOf(',', start);
    String tok = csv.substring(start, comma < 0 ? csv.length() : comma);
    tok.trim();
    if (tok.length() == 0) {
      if (comma < 0 && n >= minCount) break;
      return false;
    }
    int p = tok.toInt();
    if (!pinAllowed(p)) return false;
    out[n++] = (uint8_t)p;
    if (comma < 0) break;
    start = comma + 1;
  }
  return n >= minCount;
}

// True if all active sensor pins, active LED pins, relayPin (>=0), and
// buzzerPin (>=0) are pairwise unique.
bool pinsUnique(const uint8_t *s, const uint8_t *l, int n, int8_t rPin, int8_t bPin) {
  for (int i = 0; i < n; i++) {
    if (!pinAllowed(s[i]) || !pinAllowed(l[i])) return false;
    if (rPin >= 0 && (s[i] == rPin || l[i] == rPin)) return false;
    if (bPin >= 0 && (s[i] == bPin || l[i] == bPin)) return false;
    for (int j = 0; j < n; j++) {
      if (i != j && (s[i] == s[j] || l[i] == l[j])) return false;
      if (s[i] == l[j]) return false;
    }
  }
  if (rPin >= 0 && !pinAllowed(rPin)) return false;
  if (bPin >= 0 && !pinAllowed(bPin)) return false;
  if (rPin >= 0 && bPin >= 0 && rPin == bPin) return false;
  return true;
}

String pinsToCsv(const uint8_t *pins, int count) {
  String out;
  for (int i = 0; i < count; i++) {
    out += String(pins[i]);
    if (i < count - 1) out += ",";
  }
  return out;
}

void saveDeviceConfigToNvs() {
  if (!nvs.begin("roomalert", false)) return;
  nvs.putBool("has_cfg", true);
  nvs.putInt("sensors", numSensors);
  nvs.putBool("auto_upd", autoUpdate);
  nvs.putBytes("sp", sensorPins, MAX_SENSORS);
  nvs.putBytes("lp", ledPins, MAX_SENSORS);
  nvs.putChar("r_pin", relayPin);
  nvs.putBool("r_act_low", relayActiveLow);
  nvs.putChar("b_pin", buzzerPin);
  nvs.end();
}

void loadConfigFromNvs() {
  if (!nvs.begin("roomalert", true)) return;
  if (nvs.getBool("has_cfg", false)) {
    int n = nvs.getInt("sensors", DEFAULT_NUM_SENSORS);
    uint8_t sp[MAX_SENSORS], lp[MAX_SENSORS];
    memcpy(sp, sensorPins, sizeof(sp));
    memcpy(lp, ledPins, sizeof(lp));
    nvs.getBytes("sp", sp, MAX_SENSORS);
    nvs.getBytes("lp", lp, MAX_SENSORS);
    int8_t rPin = nvs.getChar("r_pin", relayPin);
    bool rActLow = nvs.getBool("r_act_low", relayActiveLow);
    int8_t bPin = nvs.getChar("b_pin", buzzerPin);
    autoUpdate = nvs.getBool("auto_upd", true);
    if (n >= 1 && n <= MAX_SENSORS && pinsUnique(sp, lp, n, rPin, bPin)) {
      numSensors = n;
      memcpy(sensorPins, sp, sizeof(sp));
      memcpy(ledPins, lp, sizeof(lp));
      relayPin = rPin;
      relayActiveLow = rActLow;
      buzzerPin = bPin;
      Serial.printf("[NVS] Loaded hardware config: %d sensors, relay=%d(%s), buzzer=%d\n",
                    numSensors, relayPin, relayActiveLow ? "active-LOW" : "active-HIGH", buzzerPin);
    }
  }
  // isKey(): an explicitly saved empty URL means "cloud disabled", so it must
  // not fall back to the compiled-in default.
  if (nvs.isKey("cloud_url")) {
    String u = nvs.getString("cloud_url", "");
    if (normalizeCloudUrl(u)) cloudUrl = u;
  }
  String id = nvs.getString("device_id", "");
  String key = nvs.getString("device_key", "");
  if (id.length() > 0) cloudDeviceId = id;
  if (key.length() > 0) cloudDeviceKey = key;
  cloudTlsMode = nvs.getUChar("tls", TLS_AUTO);
  if (cloudTlsMode > TLS_INSECURE) cloudTlsMode = TLS_AUTO;
  String pw = nvs.getString("admin_pw", "");
  if (pw.length() >= 4) adminPassword = pw;
  settingsPin = nvs.getString("set_pin", "");
  nvs.end();
}

void saveDeviceConfig() {
  saveDeviceConfigToNvs();
  if (!sdMounted) return;
  SD.remove("/device.txt");
  File f = SD.open("/device.txt", FILE_WRITE);
  if (!f) return;
  f.printf("sensors=%d\n", numSensors);
  f.printf("auto_update=%d\n", autoUpdate ? 1 : 0);
  f.printf("sensor_pins=%s\n", pinsToCsv(sensorPins, MAX_SENSORS).c_str());
  f.printf("led_pins=%s\n", pinsToCsv(ledPins, MAX_SENSORS).c_str());
  f.printf("relay_pin=%d\n", (int)relayPin);
  f.printf("relay_active_low=%d\n", relayActiveLow ? 1 : 0);
  f.printf("buzzer_pin=%d\n", (int)buzzerPin);
  f.close();
}

// Load variant settings from SD. If /device.txt does not exist, mirror active
// NVS/default config to SD. Invalid values are ignored.
void loadDeviceConfig() {
  if (!sdMounted) return;
  if (!SD.exists("/device.txt")) {
    saveDeviceConfig(); // write active config so the file is visible/editable
    Serial.printf("[SD] Created /device.txt (sensors=%d)\n", numSensors);
    return;
  }
  File f = SD.open("/device.txt");
  if (!f) return;
  uint8_t sp[MAX_SENSORS], lp[MAX_SENSORS];
  memcpy(sp, sensorPins, sizeof(sp));
  memcpy(lp, ledPins, sizeof(lp));
  int n = numSensors;
  int8_t rPin = relayPin;
  bool rActLow = relayActiveLow;
  int8_t bPin = buzzerPin;
  String rawSp = "", rawLp = "";
  while (f.available()) {
    String line = f.readStringUntil('\n');
    line.trim();
    int eq = line.indexOf('=');
    if (eq < 0) continue;
    String key = line.substring(0, eq), val = line.substring(eq + 1);
    key.trim(); val.trim();
    if (key == "sensors") {
      int v = val.toInt();
      if (v >= 1 && v <= MAX_SENSORS) n = v; else Serial.println("[CFG] sensors out of range, ignored");
    } else if (key == "auto_update") {
      autoUpdate = (val != "0");
    } else if (key == "sensor_pins") {
      rawSp = val;
    } else if (key == "led_pins") {
      rawLp = val;
    } else if (key == "relay_pin") {
      int v = val.toInt();
      if (v == -1 || pinAllowed(v)) rPin = (int8_t)v; else Serial.println("[CFG] bad relay_pin, ignored");
    } else if (key == "relay_active_low") {
      rActLow = (val != "0" && val != "false");
    } else if (key == "buzzer_pin") {
      int v = val.toInt();
      if (v == -1 || pinAllowed(v)) bPin = (int8_t)v; else Serial.println("[CFG] bad buzzer_pin, ignored");
    }
  }
  f.close();
  if (rawSp.length() > 0 && !parsePinList(rawSp, sp, n)) Serial.println("[CFG] bad sensor_pins, ignored");
  if (rawLp.length() > 0 && !parsePinList(rawLp, lp, n)) Serial.println("[CFG] bad led_pins, ignored");
  if (pinsUnique(sp, lp, n, rPin, bPin)) {
    memcpy(sensorPins, sp, sizeof(sp));
    memcpy(ledPins, lp, sizeof(lp));
    numSensors = n;
    relayPin = rPin;
    relayActiveLow = rActLow;
    buzzerPin = bPin;
    saveDeviceConfigToNvs();
  } else {
    Serial.println("[CFG] duplicate/conflicting pins in /device.txt, keeping previous config");
  }
  Serial.printf("[SD] Device config: %d sensor(s), relay=%d, buzzer=%d\n", numSensors, relayPin, buzzerPin);
}

String buildDeviceConfigJson() {
  String j = "{";
  j += "\"sensors\":" + String(numSensors) + ",";
  j += "\"sensorPins\":[";
  for (int i = 0; i < MAX_SENSORS; i++) {
    j += String(sensorPins[i]);
    if (i < MAX_SENSORS - 1) j += ",";
  }
  j += "],\"ledPins\":[";
  for (int i = 0; i < MAX_SENSORS; i++) {
    j += String(ledPins[i]);
    if (i < MAX_SENSORS - 1) j += ",";
  }
  j += "],\"relayPin\":" + String((int)relayPin) + ",";
  j += "\"relayActiveLow\":" + String(relayActiveLow ? "true" : "false") + ",";
  j += "\"buzzerPin\":" + String((int)buzzerPin) + ",";
  j += "\"autoUpdate\":" + String(autoUpdate ? "true" : "false") + ",";
  j += "\"cloudUrl\":\"" + escapeJson(cloudUrl) + "\",";
  j += "\"deviceId\":\"" + escapeJson(cloudDeviceId) + "\",";
  j += "\"hasDeviceKey\":" + String(cloudDeviceKey.length() > 0 ? "true" : "false") + ",";
  j += "\"tlsMode\":\"" + String(tlsModeName(cloudTlsMode)) + "\"";
  j += "}";
  return j;
}

// ---------------------------------------------------------------------------
// Objects & State
// ---------------------------------------------------------------------------
const char *ssid = "RoomAlert";
const char *pass = "12345678";

AsyncWebServer server(80);
RTC_DS3231 rtc;
unsigned long buzzerOffTime = 0;

// Discrete OneWire instances, one per physical bus. Pins are bound at runtime
// in setup() via begin(sensorPins[i]) once the device config has been loaded.
OneWire oneWire_bus[MAX_SENSORS];
DallasTemperature sensors[MAX_SENSORS] = {
    DallasTemperature(&oneWire_bus[0]), DallasTemperature(&oneWire_bus[1]),
    DallasTemperature(&oneWire_bus[2]), DallasTemperature(&oneWire_bus[3]),
    DallasTemperature(&oneWire_bus[4]), DallasTemperature(&oneWire_bus[5])};

float currentTemps[MAX_SENSORS];
bool relayState = false;
float globalMaxTemp = 125.0;
float globalMinTemp = -55.0;
unsigned long lastBlink = 0;
bool blinkState = false;
char cachedTime[12] = "00:00:00";
char cachedDate[12] = "1970-01-01";
bool rtcValid = false;          // true when DS3231 holds sane date/time
bool ds3231Broken = false;      // true if DS3231 writes fail (hardware fault)
bool ntpSynced = false;         // true once ESP32 internal clock has NTP time
String zoneNames[MAX_SENSORS] = {"Zone 1", "Zone 2", "Zone 3", "Zone 4", "Zone 5", "Zone 6"};
float sensorOffsets[MAX_SENSORS] = {0.0, 0.0, 0.0, 0.0, 0.0, 0.0};
long savedTzOffset = 0;
long loggingIntervalSecs = 30;

// ---------------------------------------------------------------------------
// RTC Validation — reject garbage register reads from an uninitialised DS3231
// ---------------------------------------------------------------------------
bool isDateTimeValid(const DateTime &dt) {
  return dt.year() >= 2024 && dt.year() <= 2099
      && dt.month() >= 1   && dt.month() <= 12
      && dt.day()   >= 1   && dt.day()   <= 31
      && dt.hour()  <= 23
      && dt.minute() <= 59
      && dt.second() <= 59;
}

// Try to write a DateTime to the DS3231, then read back to verify it took.
// Returns true if the DS3231 now holds a valid date within ±2 seconds.
bool adjustAndVerify(const DateTime &target) {
  rtc.adjust(target);
  delay(20); // give I2C time to settle (slightly increased for extra stability)
  DateTime readback = rtc.now();
  if (!isDateTimeValid(readback)) {
    Serial.printf("[RTC] VERIFY FAILED — readback invalid: %04d-%02d-%02d %02d:%02d:%02d\n",
                  readback.year(), readback.month(), readback.day(),
                  readback.hour(), readback.minute(), readback.second());
    return false;
  }
  // Check the readback is close to what we wrote (within 2 seconds)
  long diff = abs((long)readback.unixtime() - (long)target.unixtime());
  if (diff > 2) {
    Serial.printf("[RTC] VERIFY FAILED — wrote %04d-%02d-%02d %02d:%02d:%02d (%lu) but read %04d-%02d-%02d %02d:%02d:%02d (%lu) (diff=%lds)\n",
                  target.year(), target.month(), target.day(), target.hour(), target.minute(), target.second(), (unsigned long)target.unixtime(),
                  readback.year(), readback.month(), readback.day(), readback.hour(), readback.minute(), readback.second(), (unsigned long)readback.unixtime(), diff);
    return false;
  }
  Serial.println("[RTC] VERIFY OK — DS3231 write confirmed");
  return true;
}

// Get the best available UTC date/time. Tries DS3231 first; falls back to
// the ESP32's internal clock (NTP-synced to UTC).
// Returns true if a valid time was obtained from either source.
bool getBestTimeUTC(int &yr, int &mo, int &dy, int &hr, int &mi, int &sc) {
  // Source 1: DS3231 hardware RTC (stores UTC)
  DateTime dt = rtc.now();
  if (isDateTimeValid(dt)) {
    yr = dt.year(); mo = dt.month(); dy = dt.day();
    hr = dt.hour(); mi = dt.minute(); sc = dt.second();
    return true;
  }
  // Source 2: ESP32 internal clock (set by NTP or by /api/sync_time, also in UTC)
  struct tm tm;
  if (getLocalTime(&tm, 10) && tm.tm_year > 100) {
    yr = tm.tm_year + 1900; mo = tm.tm_mon + 1; dy = tm.tm_mday;
    hr = tm.tm_hour; mi = tm.tm_min; sc = tm.tm_sec;
    return true;
  }
  return false; // no valid time source
}

// Sync the DS3231 AND the ESP32 internal clock from NTP.
void syncRtcFromNtp() {
  Serial.println("[NTP] Requesting UTC time from pool.ntp.org ...");
  configTime(0, 0, "pool.ntp.org", "time.nist.gov"); // Apply 0 offset for UTC
  struct tm tm;
  unsigned long start = millis();
  while (!getLocalTime(&tm, 100) && millis() - start < 8000) {
    delay(250);
  }
  if (tm.tm_year > 100) {
    ntpSynced = true;
    Serial.printf("[NTP] ESP32 internal clock set to UTC: %04d-%02d-%02d %02d:%02d:%02d\n",
                  tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday,
                  tm.tm_hour, tm.tm_min, tm.tm_sec);
    // Also try to program the DS3231 so it keeps time across reboots
    DateTime ntpTime(tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday,
                     tm.tm_hour, tm.tm_min, tm.tm_sec);
    if (adjustAndVerify(ntpTime)) {
      rtcValid = true;
    } else {
      rtcValid = false;
      Serial.println("[NTP] DS3231 hardware verify failed — using ESP32 internal clock only");
    }
  } else {
    Serial.println("[NTP] Failed to get time from NTP servers");
  }
}

// ---------------------------------------------------------------------------
// SD Card Helpers
// ---------------------------------------------------------------------------
void saveSettingsNvs(); // defined below (needs Wi-Fi globals)

void saveZoneNames() {
    saveSettingsNvs();
    if (!sdMounted) return;
    File f = SD.open("/names.txt", FILE_WRITE);
    if (f) {
        for (int i = 0; i < numSensors; i++) { f.println(zoneNames[i]); }
        f.close();
    }
}
void loadZoneNames() {
    if (!SD.exists("/names.txt")) return;
    File f = SD.open("/names.txt");
    if (f) {
        for (int i = 0; i < numSensors; i++) {
            if (f.available()) {
                String n = sanitizeName(f.readStringUntil('\n'));
                if (n.length() > 0) zoneNames[i] = n;
            }
        }
        f.close();
    }
}
void saveOffsets() {
    saveSettingsNvs();
    if (!sdMounted) return;
    File f = SD.open("/offsets.txt", FILE_WRITE);
    if (f) {
        for (int i = 0; i < numSensors; i++) { f.println(sensorOffsets[i], 2); }
        f.close();
    }
}
void loadOffsets() {
    if (!SD.exists("/offsets.txt")) return;
    File f = SD.open("/offsets.txt");
    if (f) {
        for (int i = 0; i < numSensors; i++) {
            if (f.available()) {
                String line = f.readStringUntil('\n');
                line.trim();
                sensorOffsets[i] = line.toFloat();
            }
        }
        f.close();
    }
}

String savedWifiSsid = "";
String savedWifiPass = "";

void saveWifi(String s, String p) {
    savedWifiSsid = s;
    savedWifiPass = p;
    saveSettingsNvs();
    if (!sdMounted) return;
    File f = SD.open("/wifi.txt", FILE_WRITE);
    if (f) { f.println(s); f.println(p); f.close(); }
}
void loadWifi() {
    if (!SD.exists("/wifi.txt")) return;
    File f = SD.open("/wifi.txt");
    if (f) {
        if (f.available()) savedWifiSsid = f.readStringUntil('\n');
        if (f.available()) savedWifiPass = f.readStringUntil('\n');
        f.close();
        savedWifiSsid.trim();
        savedWifiPass.trim();
    }
}

void loadTimezone() {
    if (!SD.exists("/timezone.txt")) return;
    File f = SD.open("/timezone.txt");
    if (f) {
        if (f.available()) {
            String line = f.readStringUntil('\n');
            line.trim();
            savedTzOffset = line.toInt();
            Serial.printf("[SD] Loaded timezone offset: %ld seconds\n", savedTzOffset);
        }
        f.close();
    }
}

void saveLoggingInterval() {
    saveSettingsNvs();
    if (!sdMounted) return;
    File f = SD.open("/log_interval.txt", FILE_WRITE);
    if (f) { f.println(loggingIntervalSecs); f.close(); }
}
void loadLoggingInterval() {
    if (!SD.exists("/log_interval.txt")) return;
    File f = SD.open("/log_interval.txt");
    if (f) {
        if (f.available()) {
            String line = f.readStringUntil('\n');
            line.trim();
            loggingIntervalSecs = line.toInt();
            if (loggingIntervalSecs < 1 || loggingIntervalSecs > 3600) loggingIntervalSecs = 30;
            Serial.printf("[SD] Loaded logging interval: %ld seconds\n", loggingIntervalSecs);
        }
        f.close();
    }
}

// ---------------------------------------------------------------------------
// NVS mirror of runtime settings — a unit with a dead/missing SD card keeps its
// thresholds, zone names, calibration, router Wi-Fi, timezone & log interval.
// ---------------------------------------------------------------------------
void saveSettingsNvs() {
    if (!nvs.begin("roomalert", false)) return;
    nvs.putFloat("th_max", globalMaxTemp);
    nvs.putFloat("th_min", globalMinTemp);
    nvs.putBytes("offs", sensorOffsets, sizeof(sensorOffsets));
    for (int i = 0; i < MAX_SENSORS; i++) {
        char k[6];
        snprintf(k, sizeof(k), "zn%d", i);
        nvs.putString(k, zoneNames[i]);
    }
    nvs.putString("wifi_ssid", savedWifiSsid);
    nvs.putString("wifi_pass", savedWifiPass);
    nvs.putLong("tz", savedTzOffset);
    nvs.putLong("log_int", loggingIntervalSecs);
    nvs.end();
}

void loadSettingsNvs() {
    if (!nvs.begin("roomalert", true)) return;
    float mx = nvs.getFloat("th_max", globalMaxTemp);
    float mn = nvs.getFloat("th_min", globalMinTemp);
    if (mn < mx && mn >= -55.0f && mx <= 125.0f) { globalMaxTemp = mx; globalMinTemp = mn; }
    if (nvs.getBytesLength("offs") == sizeof(sensorOffsets)) nvs.getBytes("offs", sensorOffsets, sizeof(sensorOffsets));
    for (int i = 0; i < MAX_SENSORS; i++) {
        char k[6];
        snprintf(k, sizeof(k), "zn%d", i);
        String n = sanitizeName(nvs.getString(k, ""));
        if (n.length() > 0) zoneNames[i] = n;
    }
    savedWifiSsid = nvs.getString("wifi_ssid", "");
    savedWifiPass = nvs.getString("wifi_pass", "");
    savedTzOffset = nvs.getLong("tz", savedTzOffset);
    long li = nvs.getLong("log_int", loggingIntervalSecs);
    if (li >= 1 && li <= 3600) loggingIntervalSecs = li;
    nvs.end();
}

// One-shot admin password recovery: drop /reset_password.txt on the SD card.
void checkPasswordResetFile() {
    if (!sdMounted || !SD.exists("/reset_password.txt")) return;
    adminPassword = DEFAULT_ADMIN_PASSWORD;
    settingsPin = "";
    if (nvs.begin("roomalert", false)) { nvs.remove("admin_pw"); nvs.remove("set_pin"); nvs.end(); }
    SD.remove("/reset_password.txt");
    Serial.println("[AUTH] /reset_password.txt found - password reset to default, settings PIN removed");
}

// ---------------------------------------------------------------------------
// Async Logic: Handlers
// ---------------------------------------------------------------------------

// Helper: Basic Authentication Check
bool isAuthorized(AsyncWebServerRequest *request) {
  if (!request->authenticate("admin", adminPassword.c_str())) {
    request->requestAuthentication("Hub Admin Access");
    return false;
  }
  return true;
}

bool settingsPinMatches(AsyncWebServerRequest *request) {
  if (settingsPin.length() == 0) return true;
  return request->hasHeader("X-Settings-Pin") &&
         request->getHeader("X-Settings-Pin")->value() == settingsPin;
}

// For every request that changes something: the password plus the settings PIN.
// Five wrong PINs block further tries for a minute. Always replies when false.
bool canChange(AsyncWebServerRequest *request) {
  if (!isAuthorized(request)) return false;
  if (settingsPin.length() == 0) return true;
  if (!request->hasHeader("X-Settings-Pin")) {
    request->send(403, "application/json", "{\"status\":\"error\",\"code\":\"pin\",\"msg\":\"Enter the settings PIN first.\"}");
    return false;
  }
  if (pinLockedAt != 0 && millis() - pinLockedAt < PIN_LOCKOUT_MS) {
    request->send(429, "application/json", "{\"status\":\"error\",\"code\":\"pin\",\"msg\":\"Too many wrong PINs. Wait a minute and try again.\"}");
    return false;
  }
  pinLockedAt = 0;
  if (settingsPinMatches(request)) {
    pinFailures = 0;
    return true;
  }
  if (++pinFailures >= PIN_MAX_TRIES) {
    pinFailures = 0;
    pinLockedAt = millis() | 1; // never 0
  }
  request->send(403, "application/json", "{\"status\":\"error\",\"code\":\"pin\",\"msg\":\"That PIN is not right.\"}");
  return false;
}

void setupServer() {
  // 1. Serve the Main UI
  // Served pre-gzipped (~70% smaller in flash and over the air).
  server.on("/", HTTP_GET, [](AsyncWebServerRequest *request) {
    AsyncWebServerResponse *response = request->beginResponse(
        200, "text/html", dashboard_html_gz, dashboard_html_gz_len);
    response->addHeader("Content-Encoding", "gzip");
    response->addHeader("Cache-Control", "no-cache");
    request->send(response);
  });

  // 2. API Status Endpoint (JSON)
  server.on("/api/status", HTTP_GET, [](AsyncWebServerRequest *request) {
    if (!isAuthorized(request))
      return;

    unsigned long uptimeSecs = millis() / 1000;

    // Add SD status
    uint64_t cardSize = sdMounted ? SD.cardSize() / (1024 * 1024 * 1024) : 0; // GB
    uint64_t usedSpace = sdMounted ? SD.usedBytes() / (1024 * 1024) : 0;      // MB
    uint64_t totalSpace = sdMounted ? SD.totalBytes() / (1024 * 1024) : 0;    // MB
    int percentUsed = (totalSpace > 0) ? (usedSpace * 100) / totalSpace : 0;
    bool staUp = WiFi.status() == WL_CONNECTED;

    String json = "{";
    json += "\"deviceId\":\"" + escapeJson(cloudDeviceId) + "\",";
    json += "\"mac\":\"" + WiFi.macAddress() + "\",";
    json += "\"fw\":\"" + String(FW_VERSION) + "\",";
    json += "\"model\":\"" + modelName() + "\",";
    json += "\"time\":\"" + String(cachedTime) + "\",";
    json += "\"uptime\":" + String(uptimeSecs) + ",";
    json += "\"sd\":{\"cap\":" + String((unsigned long)cardSize) +
            ",\"used\":" + String(percentUsed) + ",\"mounted\":" + String(sdMounted ? "true" : "false") + "},";
    json += "\"wifi\":{\"ssid\":\"" + escapeJson(savedWifiSsid) + "\",\"connected\":" + String(staUp ? "true" : "false") +
            ",\"rssi\":" + String(staUp ? WiFi.RSSI() : 0) + ",\"apClients\":" + String(WiFi.softAPgetStationNum()) + "},";
    unsigned long nowMs = millis();
    json += "\"cloud\":{\"enabled\":" + String(cloudUrl.length() > 0 ? "true" : "false") +
            ",\"lastCode\":" + String(lastCloudCode) +
            ",\"lastAttemptAgo\":" + String(lastCloudAttemptAt ? (long)((nowMs - lastCloudAttemptAt) / 1000) : -1) +
            ",\"lastOkAgo\":" + String(lastCloudOkAt ? (long)((nowMs - lastCloudOkAt) / 1000) : -1) +
            ",\"verified\":" + String(lastCloudVerified ? "true" : "false") +
            ",\"tlsMode\":\"" + String(tlsModeName(cloudTlsMode)) + "\"" +
            ",\"ota\":\"" + escapeJson(lastOtaResult) + "\"},";
    json += "\"pinSet\":" + String(settingsPin.length() > 0 ? "true" : "false") + ",";
    json += "\"relay\":" + String(relayState ? "true" : "false") + ",";
    json += "\"ip\":\"" + (WiFi.status() == WL_CONNECTED ? WiFi.localIP().toString() : WiFi.softAPIP().toString()) + "\",";
    json += "\"thresholds\":{\"max\":" + String(globalMaxTemp) + ",\"min\":" + String(globalMinTemp) + "},";
    json += "\"logInterval\":" + String(loggingIntervalSecs) + ",";
    json += "\"autoUpdate\":" + String(autoUpdate ? "true" : "false") + ",";
    json += "\"config\":" + buildDeviceConfigJson() + ",";
    json += "\"offsets\":[";
    for (int i = 0; i < numSensors; i++) {
      json += String(sensorOffsets[i], 2);
      if (i < numSensors - 1) json += ",";
    }
    json += "],";
    json += "\"ports\":[";
    for (int i = 0; i < numSensors; i++) {
      bool conn = (currentTemps[i] > -100.0);
      json += "{\"id\":" + String(i + 1) + ",\"name\":\"" + escapeJson(zoneNames[i]) + "\",\"temp\":" + String(conn ? currentTemps[i] : 0.0) + ",\"conn\":" + (conn ? "true" : "false") +
              ",\"pin\":" + String(sensorPins[i]) + "}";
      if (i < numSensors - 1)
        json += ",";
    }
    json += "]}";
    request->send(200, "application/json", json);
  });

  // 3. Relay Control (reads ?state=1 or ?state=0)
  server.on("/api/relay", HTTP_POST, [](AsyncWebServerRequest *request) {
    Serial.println("[RELAY] Endpoint hit");
    if (!canChange(request)) {
      Serial.println("[RELAY] AUTH FAILED");
      return;
    }
    Serial.println("[RELAY] Auth OK");
    if (request->hasParam("state")) {
      String val = request->getParam("state")->value();
      relayState = (val == "1");
      Serial.printf("[RELAY] state='%s' -> %s\n", val.c_str(), relayState ? "ON" : "OFF");
    } else {
      relayState = !relayState;
      Serial.printf("[RELAY] toggled -> %s\n", relayState ? "ON" : "OFF");
    }
    int pinVal = relayState ? relayOnLevel() : relayOffLevel();
    Serial.printf("[RELAY] pin %d = %s\n", (int)relayPin, pinVal == LOW ? "LOW" : "HIGH");
    setRelayOutput(relayState);
    String resp = "{\"status\":\"ok\",\"relay\":" +
                  String(relayState ? "true" : "false") + ",\"available\":" + String(relayPin >= 0 ? "true" : "false") + "}";
    request->send(200, "application/json", resp);
  });

  // 3.5 Buzzer Test
  server.on("/api/buzzer", HTTP_POST, [](AsyncWebServerRequest *request) {
    if (!canChange(request))
      return;
    if (buzzerPin < 0) {
      request->send(409, "application/json", "{\"status\":\"error\",\"msg\":\"no buzzer configured\"}");
      return;
    }
    setBuzzerOutput(true);
    buzzerOffTime = millis() + 500; // Turn off non-blocking in loop after 500ms
    request->send(200, "application/json", "{\"status\":\"ok\"}");
  });

  // 3.6 Threshold Control
  server.on("/api/thresholds", HTTP_POST, [](AsyncWebServerRequest *request) {
    if (!canChange(request)) return;
    float mx = request->hasParam("max") ? request->getParam("max")->value().toFloat() : globalMaxTemp;
    float mn = request->hasParam("min") ? request->getParam("min")->value().toFloat() : globalMinTemp;
    if (!(mn < mx) || mn < -55.0f || mx > 125.0f) {
      request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"need -55 <= min < max <= 125\"}");
      return;
    }
    globalMaxTemp = mx;
    globalMinTemp = mn;
    saveSettingsNvs(); // persist across reboots (was RAM-only before v1.3)
    request->send(200, "application/json", "{\"status\":\"ok\",\"min\":" + String(mn, 2) + ",\"max\":" + String(mx, 2) + "}");
  });

  // 3.7 Zone Rename (saves to SD card)
  server.on("/api/rename", HTTP_POST, [](AsyncWebServerRequest *request) {
    if (!canChange(request)) return;
    if (request->hasParam("id") && request->hasParam("name")) {
        int idx = request->getParam("id")->value().toInt() - 1;
        String n = sanitizeName(request->getParam("name")->value());
        if (idx >= 0 && idx < numSensors && n.length() > 0) {
            zoneNames[idx] = n;
            saveZoneNames();
            request->send(200, "application/json", "{\"status\":\"ok\",\"name\":\"" + escapeJson(n) + "\"}");
            return;
        }
    }
    request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"id and non-empty name required\"}");
  });

  // 3.8 Sensor Calibration Offset
  server.on("/api/offset", HTTP_POST, [](AsyncWebServerRequest *request) {
    if (!canChange(request)) return;
    if (request->hasParam("id") && request->hasParam("val")) {
        int idx = request->getParam("id")->value().toInt() - 1;
        float v = request->getParam("val")->value().toFloat();
        if (idx >= 0 && idx < numSensors && v >= -20.0f && v <= 20.0f) {
            sensorOffsets[idx] = v;
            saveOffsets();
            request->send(200, "application/json", "{\"status\":\"ok\"}");
            return;
        }
    }
    request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"id and offset (-20..20) required\"}");
  });

  // 3.85 Data Logging Interval Control (in seconds, saves to SD card)
  server.on("/api/log_interval", HTTP_POST, [](AsyncWebServerRequest *request) {
    if (!canChange(request)) return;
    if (request->hasParam("val")) {
        long val = request->getParam("val")->value().toInt();
        if (val >= 1 && val <= 3600) {
            loggingIntervalSecs = val;
            saveLoggingInterval();
            request->send(200, "application/json", "{\"status\":\"ok\",\"interval\":" + String(loggingIntervalSecs) + "}");
            return;
        }
    }
    request->send(400, "application/json", "{\"status\":\"error\"}");
  });

  // 3.86 Read current hardware & cloud config
  server.on("/api/device_config", HTTP_GET, [](AsyncWebServerRequest *request) {
    if (!isAuthorized(request)) return;
    request->send(200, "application/json", buildDeviceConfigJson());
  });

  // 3.86b Variant & Pin config:
  // POST /api/device_config?sensors=2&sensor_pins=13,14&led_pins=2,15&relay_pin=33&relay_active_low=1&buzzer_pin=32
  // Saves to ESP32 NVS + /device.txt and reboots to apply (unless reboot=0).
  server.on("/api/device_config", HTTP_POST, [](AsyncWebServerRequest *request) {
    if (!canChange(request)) return;
    auto getP = [&](const char *name, String &out) -> bool {
      if (request->hasParam(name, true)) { out = request->getParam(name, true)->value(); return true; }
      if (request->hasParam(name))       { out = request->getParam(name)->value();       return true; }
      return false;
    };
    int n = numSensors;
    uint8_t sp[MAX_SENSORS], lp[MAX_SENSORS];
    memcpy(sp, sensorPins, sizeof(sp));
    memcpy(lp, ledPins, sizeof(lp));
    int8_t rPin = relayPin;
    bool rActLow = relayActiveLow;
    int8_t bPin = buzzerPin;
    String val;
    if (getP("sensors", val)) {
      n = val.toInt();
      if (n < 1 || n > MAX_SENSORS) {
        request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"sensors must be 1-6\"}");
        return;
      }
    }
    if (getP("sensor_pins", val) && !parsePinList(val, sp, n)) {
      request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"bad sensor_pins\"}");
      return;
    }
    if (getP("led_pins", val) && !parsePinList(val, lp, n)) {
      request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"bad led_pins\"}");
      return;
    }
    if (getP("relay_pin", val)) {
      val.trim();
      int v = (val == "none" || val == "-1") ? -1 : val.toInt();
      if (v != -1 && !pinAllowed(v)) {
        request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"bad relay_pin\"}");
        return;
      }
      rPin = (int8_t)v;
    }
    if (getP("relay_active_low", val)) {
      val.trim();
      rActLow = (val != "0" && val != "false");
    }
    if (getP("buzzer_pin", val)) {
      val.trim();
      int v = (val == "none" || val == "-1") ? -1 : val.toInt();
      if (v != -1 && !pinAllowed(v)) {
        request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"bad buzzer_pin\"}");
        return;
      }
      bPin = (int8_t)v;
    }
    if (!pinsUnique(sp, lp, n, rPin, bPin)) {
      request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"duplicate or reserved pins\"}");
      return;
    }
    if (getP("auto_update", val)) {
      autoUpdate = (val != "0" && val != "false");
    }
    bool doReboot = true;
    if (getP("reboot", val)) {
      doReboot = (val != "0" && val != "false");
    }
    numSensors = n;
    memcpy(sensorPins, sp, sizeof(sp));
    memcpy(ledPins, lp, sizeof(lp));
    relayPin = rPin;
    relayActiveLow = rActLow;
    buzzerPin = bPin;
    saveDeviceConfig();
    request->send(200, "application/json",
                  "{\"status\":\"" + String(doReboot ? "rebooting" : "ok") + "\",\"config\":" + buildDeviceConfigJson() + "}");
    if (doReboot) scheduleReboot();
  });

  // 3.86c Cloud Uplink Config:
  //   POST /api/cloud_config?url=...&device_id=...&device_key=...&tls=auto|strict|insecure
  // url="" disables uploads; device_key="" clears the key; omitted params are kept.
  server.on("/api/cloud_config", HTTP_POST, [](AsyncWebServerRequest *request) {
    if (!canChange(request)) return;
    auto getP = [&](const char *name, String &out) -> bool {
      if (request->hasParam(name, true)) { out = request->getParam(name, true)->value(); return true; }
      if (request->hasParam(name))       { out = request->getParam(name)->value();       return true; }
      return false;
    };
    String val;
    String newUrl = cloudUrl, newId = cloudDeviceId, newKey = cloudDeviceKey;
    uint8_t newTls = cloudTlsMode;
    if (getP("url", val)) {
      if (!normalizeCloudUrl(val)) {
        request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"url must start with https:// (or http:// for a LAN server)\"}");
        return;
      }
      newUrl = val;
    }
    if (getP("device_id", val)) {
      val.trim();
      if (val.length() > 48) {
        request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"device_id too long\"}");
        return;
      }
      if (val.length() > 0) newId = val;
    }
    if (getP("device_key", val)) {
      val.trim();
      newKey = val;
    }
    if (getP("tls", val)) {
      val.trim();
      if (val == "auto") newTls = TLS_AUTO;
      else if (val == "strict") newTls = TLS_STRICT;
      else if (val == "insecure") newTls = TLS_INSECURE;
      else {
        request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"tls must be auto, strict or insecure\"}");
        return;
      }
    }
    cloudUrl = newUrl;
    cloudDeviceId = newId;
    cloudDeviceKey = newKey;
    cloudTlsMode = newTls;
    saveCloudConfig();
    lastCloudCode = 0;
    lastCloudOkAt = 0;
    cloudUploadRequested = true; // push a reading right away so the result shows in /api/status
    request->send(200, "application/json",
                  "{\"status\":\"ok\",\"cloudUrl\":\"" + escapeJson(cloudUrl) +
                  "\",\"deviceId\":\"" + escapeJson(cloudDeviceId) +
                  "\",\"hasDeviceKey\":" + String(cloudDeviceKey.length() > 0 ? "true" : "false") +
                  ",\"tlsMode\":\"" + String(tlsModeName(cloudTlsMode)) + "\"}");
  });

  // 3.86d Hardware Probe Scanner: auto-detect DS18B20 temperature probes across safe GPIOs.
  // Helpful when flashing an existing deployed board whose exact pinout is unknown.
  //   POST /api/pin_scan[?all=1] -> 202 {"status":"scanning"}   (starts a scan in loop())
  //   GET  /api/pin_scan          -> {"status":"idle|scanning|ok","found":[{pin,count,temp}],"skipped":[..]}
  // The configured relay & buzzer pins are skipped unless all=1, because the
  // OneWire reset pulse would briefly energise an active-LOW relay.
  server.on("/api/pin_scan", HTTP_POST, [](AsyncWebServerRequest *request) {
    if (!canChange(request)) return;
    if (scanState != SCAN_PENDING && scanState != SCAN_RUNNING) {
      scanIncludeOutputs = request->hasParam("all") && request->getParam("all")->value() == "1";
      scanState = SCAN_PENDING;
    }
    request->send(202, "application/json", "{\"status\":\"scanning\"}");
  });
  server.on("/api/pin_scan", HTTP_GET, [](AsyncWebServerRequest *request) {
    if (!canChange(request)) return;
    ScanState st = scanState;
    if (st == SCAN_DONE) {
      request->send(200, "application/json",
                    "{\"status\":\"ok\",\"found\":" + scanResultJson + ",\"skipped\":" + scanSkippedJson +
                    ",\"age\":" + String((millis() - scanFinishedAt) / 1000) + "}");
    } else {
      request->send(200, "application/json",
                    String("{\"status\":\"") + (st == SCAN_IDLE ? "idle" : "scanning") + "\",\"found\":[]}");
    }
  });

  // 3.86e Hardware Pin Tester: pulse or blink a single safe GPIO (default 1.5s,
  // max 5s) to identify LEDs, relays, or buzzers on an undocumented board.
  // POST /api/pin_test?pin=<gpio>&mode=blink|high|low[&ms=1500]
  server.on("/api/pin_test", HTTP_POST, [](AsyncWebServerRequest *request) {
    if (!canChange(request)) return;
    if (!request->hasParam("pin")) {
      request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"pin required\"}");
      return;
    }
    String pinStr = request->getParam("pin")->value();
    int p = pinStr.toInt();
    if ((p == 0 && pinStr != "0") || !pinAllowed(p)) {
      request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"pin not allowed\"}");
      return;
    }
    String mode = request->hasParam("mode") ? request->getParam("mode")->value() : "blink";
    uint8_t m;
    if (mode == "blink") m = 0;
    else if (mode == "high") m = 1;
    else if (mode == "low") m = 2;
    else {
      request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"mode must be blink, high or low\"}");
      return;
    }
    long ms = request->hasParam("ms") ? request->getParam("ms")->value().toInt() : 1500;
    if (ms < 200) ms = 200;
    if (ms > 5000) ms = 5000;
    pendingTestMode = m;
    pendingTestMs = (uint16_t)ms;
    pendingTestPin = (int8_t)p; // loop() picks this up within a few ms
    request->send(200, "application/json",
                  "{\"status\":\"ok\",\"pin\":" + String(p) + ",\"mode\":\"" + mode + "\",\"ms\":" + String(ms) + "}");
  });

  // 3.86f Local admin password (Basic Auth user stays "admin").
  // POST /api/admin_password?password=<new>  (min 4 chars)
  server.on("/api/admin_password", HTTP_POST, [](AsyncWebServerRequest *request) {
    if (!canChange(request)) return;
    String pw;
    if (request->hasParam("password", true)) pw = request->getParam("password", true)->value();
    else if (request->hasParam("password")) pw = request->getParam("password")->value();
    if (pw.length() < 4 || pw.length() > 64) {
      request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"password must be 4-64 characters\"}");
      return;
    }
    adminPassword = pw;
    if (nvs.begin("roomalert", false)) { nvs.putString("admin_pw", pw); nvs.end(); }
    request->send(200, "application/json", "{\"status\":\"ok\"}");
  });

  // 3.86g Settings PIN. POST /api/unlock checks the X-Settings-Pin header;
  // POST /api/settings_pin?pin=<4-8 digits> sets it (needs the current one, if any).
  server.on("/api/unlock", HTTP_POST, [](AsyncWebServerRequest *request) {
    if (canChange(request)) request->send(200, "application/json", "{\"status\":\"ok\"}");
  });
  server.on("/api/settings_pin", HTTP_POST, [](AsyncWebServerRequest *request) {
    if (!canChange(request)) return;
    String pin = request->hasParam("pin") ? request->getParam("pin")->value() : "";
    bool ok = pin.length() >= 4 && pin.length() <= 8;
    for (size_t i = 0; ok && i < pin.length(); i++) ok = isDigit(pin[i]);
    if (!ok) {
      request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"The PIN must be 4 to 8 digits.\"}");
      return;
    }
    settingsPin = pin;
    if (nvs.begin("roomalert", false)) { nvs.putString("set_pin", pin); nvs.end(); }
    request->send(200, "application/json", "{\"status\":\"ok\"}");
  });

  // 3.87 Trigger a firmware update check now (device must have internet).
  server.on("/api/check_update", HTTP_POST, [](AsyncWebServerRequest *request) {
    if (!canChange(request)) return;
    updateCheckRequested = true;
    request->send(200, "application/json", "{\"status\":\"checking\"}");
  });

  // 3.9 WiFi Config
  server.on("/api/wifi", HTTP_POST, [](AsyncWebServerRequest *request) {
    if (!canChange(request)) return;
    if (request->hasParam("ssid") && request->hasParam("pass")) {
        String s = request->getParam("ssid")->value();
        String p = request->getParam("pass")->value();
        s.trim();
        if (s.length() > 32 || p.length() > 64) {
            request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"ssid max 32, pass max 64 chars\"}");
            return;
        }
        saveWifi(s, p); // empty ssid = forget router, AP-only
        request->send(200, "application/json", "{\"status\":\"ok\"}");
        scheduleReboot(); // Reboot to apply Wi-Fi settings
    } else {
        request->send(400, "application/json", "{\"status\":\"error\"}");
    }
  });

  // 4. Catch-all for Auth
  server.on("/api/auth", HTTP_POST, [](AsyncWebServerRequest *request) {
    if (isAuthorized(request))
      request->send(200, "application/json", "{\"status\":\"ok\"}");
  });

  // 5. SD Clear
  server.on("/api/sd/clear", HTTP_POST, [](AsyncWebServerRequest *request) {
    if (!canChange(request))
      return;
    if (sdMounted) SD.remove("/datalog.csv");
    request->send(200, "application/json", String("{\"status\":\"") + (sdMounted ? "ok" : "no_sd") + "\"}");
  });

  // 5.5 RTC Time Sync — JSON body {"unixtime": <utc epoch>, "tz_offset": <seconds>}
  // The body callback only buffers; the request callback (which always runs
  // last, even for an empty body) parses and replies exactly once.
  server.on("/api/sync_time", HTTP_POST, [](AsyncWebServerRequest *request) {
    String body;
    if (request->_tempObject != nullptr) {
      String *bodyPtr = (String *)request->_tempObject;
      body = *bodyPtr;
      delete bodyPtr;
      request->_tempObject = nullptr; // the request destructor free()s non-null _tempObject
    }
    // Anyone signed in may set a clock that has no time yet; correcting a clock
    // that is already running changes the records, so it needs the PIN.
    bool clockUnset = !rtcValid && !ntpSynced;
    if (clockUnset ? !isAuthorized(request) : !canChange(request)) return;

    auto readNumber = [&](const char *key, bool allowSign) -> long {
      int idx = body.indexOf(key);
      if (idx < 0) return LONG_MIN;
      int start = idx + strlen(key);
      while (start < (int)body.length() && (body[start] == ' ' || body[start] == ':')) start++;
      int end = start;
      if (allowSign && end < (int)body.length() && (body[end] == '-' || body[end] == '+')) end++;
      while (end < (int)body.length() && isDigit(body[end])) end++;
      return body.substring(start, end).toInt();
    };
    long epochL = readNumber("\"unixtime\"", false);
    long tz = readNumber("\"tz_offset\"", true);
    // Reject anything before 2024-01-01 (1704067200) — a garbage or missing clock.
    if (epochL == LONG_MIN || epochL < 1704067200L) {
      request->send(400, "application/json", "{\"status\":\"error\",\"msg\":\"unixtime required\"}");
      return;
    }
    uint32_t epoch = (uint32_t)epochL;
    savedTzOffset = (tz == LONG_MIN || tz < -14 * 3600L || tz > 14 * 3600L) ? 0 : tz;
    if (sdMounted) {
      File f = SD.open("/timezone.txt", FILE_WRITE);
      if (f) { f.println(savedTzOffset); f.close(); }
    }
    saveSettingsNvs();

    // Set ESP32 internal clock to UTC epoch
    struct timeval tv = { .tv_sec = (time_t)epoch, .tv_usec = 0 };
    settimeofday(&tv, NULL);
    ntpSynced = true; // treat manual sync same as NTP
    Serial.printf("[RTC] Clock set via API to UTC %u, tz offset %ld s\n", epoch, savedTzOffset);

    // Adjust DS3231 RTC to UTC epoch
    rtcValid = adjustAndVerify(DateTime(epoch));
    request->send(200, "application/json", String("{\"status\":\"ok\",\"rtc\":") + (rtcValid ? "true" : "false") + "}");
  }, NULL, [](AsyncWebServerRequest *request, uint8_t *data, size_t len, size_t index, size_t total) {
    if (total > 512) return; // ignore oversized bodies (handled as missing unixtime)
    if (index == 0 && request->_tempObject == nullptr) request->_tempObject = new String();
    String *bodyPtr = (String *)request->_tempObject;
    if (bodyPtr == nullptr) return;
    for (size_t i = 0; i < len; i++) *bodyPtr += (char)data[i];
  });

  // 6. SD Download — Dynamically prepend header row with current zone names
  server.on("/api/sd/download", HTTP_GET, [](AsyncWebServerRequest *request) {
    if (!isAuthorized(request))
      return;
    if (!SD.exists("/datalog.csv")) {
      request->send(404, "text/plain", "Log is empty or missing");
      return;
    }

    // Build header row using latest zone names
    String header = "Date,Time";
    for (int i = 0; i < numSensors; i++) {
      header += "," + zoneNames[i] + " (°C)";
    }
    header += "\n";

    File dataFile = SD.open("/datalog.csv");
    if (!dataFile) {
      request->send(500, "text/plain", "Failed to open log file");
      return;
    }

    size_t fileSize = dataFile.size();
    size_t totalSize = header.length() + fileSize;
    dataFile.close();

    // Generate a timestamped filename for the download
    DateTime now = rtc.now();
    char dlName[40];
    sprintf(dlName, "RoomAlert_%04d-%02d-%02d.csv", now.year(), now.month(), now.day());

    AsyncWebServerResponse *response = request->beginResponse(
        "text/csv", totalSize,
        [header, fileSize](uint8_t *buffer, size_t maxLen, size_t index) -> size_t {
          size_t headerLen = header.length();
          size_t written = 0;

          // Serve header bytes first
          if (index < headerLen) {
            size_t toCopy = headerLen - index;
            if (toCopy > maxLen) toCopy = maxLen;
            memcpy(buffer, header.c_str() + index, toCopy);
            written += toCopy;
            maxLen -= toCopy;
          }

          // Then serve file bytes
          if (maxLen > 0 && index + written >= headerLen) {
            size_t fileOffset = (index + written) - headerLen;
            File f = SD.open("/datalog.csv");
            if (f) {
              f.seek(fileOffset);
              size_t toRead = (fileSize - fileOffset);
              if (toRead > maxLen) toRead = maxLen;
              written += f.read(buffer + written, toRead);
              f.close();
            }
          }
          return written;
        });
    String disposition = "attachment; filename=\"" + String(dlName) + "\"";
    response->addHeader("Content-Disposition", disposition);
    request->send(response);
  });

  // 7. Reboot
  server.on("/api/reboot", HTTP_POST, [](AsyncWebServerRequest *request) {
    if (!canChange(request))
      return;
    request->send(200, "application/json", "{\"status\":\"rebooting\"}");
    scheduleReboot(); // loop() restarts once the reply has been flushed
  });

  // 8. OTA Firmware Update — upload a compiled .bin and reflash over Wi-Fi.
  // Completion handler: runs after the whole upload, reports result, reboots.
  server.on(
      "/api/ota", HTTP_POST,
      [](AsyncWebServerRequest *request) {
        if (!canChange(request))
          return;
        bool ok = !Update.hasError() && Update.isFinished();
        AsyncWebServerResponse *response = request->beginResponse(
            ok ? 200 : 500, "application/json",
            ok ? "{\"status\":\"ok\"}" : "{\"status\":\"error\",\"msg\":\"update failed - see serial log\"}");
        response->addHeader("Connection", "close");
        request->send(response);
        if (ok) scheduleReboot(1000);
      },
      // Upload handler: receives the .bin in chunks and streams it to flash.
      [](AsyncWebServerRequest *request, String filename, size_t index,
         uint8_t *data, size_t len, bool final) {
        if (!request->authenticate("admin", adminPassword.c_str()) || !settingsPinMatches(request))
          return; // reject uploads without password and PIN before touching flash
        if (index == 0) {
          Serial.printf("[OTA] Starting update: %s\n", filename.c_str());
          if (Update.isRunning()) Update.abort();
          // Reject anything that isn't an ESP32 app image (magic byte 0xE9).
          if (len == 0 || data[0] != 0xE9) {
            Serial.println("[OTA] Not an ESP32 firmware image - rejected");
            return;
          }
          if (!Update.begin(UPDATE_SIZE_UNKNOWN))
            Update.printError(Serial);
        }
        if (!Update.isRunning()) return;
        if (Update.write(data, len) != len)
          Update.printError(Serial);
        if (final) {
          if (Update.end(true)) {
            Serial.printf("[OTA] Success: %u bytes. Rebooting.\n", index + len);
            lastOtaResult = "local upload ok";
          } else {
            Update.printError(Serial);
            lastOtaResult = "local upload failed";
          }
        }
      });

  // Catch preflights and 404s cleanly to prevent Internal Errors
  server.onNotFound([](AsyncWebServerRequest *request) {
    if (request->method() == HTTP_OPTIONS) {
      request->send(200);
    } else {
      request->send(404, "text/plain", "Not found");
    }
  });

  server.begin();
}

// ---------------------------------------------------------------------------
// HTTPS trust store
// ---------------------------------------------------------------------------
// Default 1.3 MB app partition: a compact set of the roots Render, Cloudflare,
// GitHub and AWS chain to (~11 KB, firmware/cloud_ca.h). Any larger app
// partition (e.g. PartitionScheme=min_spiffs, recommended): the full Mozilla
// CA bundle that ships inside the ESP32 core (~69 KB). Build with
// -DRA_FORCE_COMPACT_CA to force the compact set on any partition.
#if defined(ARDUINO_PARTITION_default) || defined(ARDUINO_PARTITION_defaultffat) || defined(RA_FORCE_COMPACT_CA)
#define RA_USE_COMPACT_CA 1
#include "cloud_ca.h"
#else
#define RA_USE_COMPACT_CA 0
extern const uint8_t x509_crt_bundle_start[] asm("_binary_x509_crt_bundle_start");
extern const uint8_t x509_crt_bundle_end[] asm("_binary_x509_crt_bundle_end");
#endif

void configureTls(WiFiClientSecure &client, bool verify) {
  if (!verify) {
    client.setInsecure();
    return;
  }
#if RA_USE_COMPACT_CA
  client.setCACert(RA_ROOT_CAS);
#else
  client.setCACertBundle(x509_crt_bundle_start, x509_crt_bundle_end - x509_crt_bundle_start);
#endif
}

// mbedTLS X.509 errors live in -0x2000..-0x2FFF (e.g. CERT_VERIFY_FAILED = -0x2700).
bool isCertError(WiFiClientSecure &client) {
  char buf[8];
  int e = client.lastError(buf, sizeof(buf));
  return e <= -0x2000 && e > -0x3000;
}

// One HTTP(S) request to the cloud. GET when body == nullptr. Sets certError
// when a verified connection failed because the chain wasn't trusted.
int cloudRequest(const String &url, const String *body, bool verify, bool &certError, String *response = nullptr) {
  certError = false;
  HTTPClient http;
  http.setConnectTimeout(8000);
  http.setTimeout(10000);
  WiFiClientSecure secure;
  WiFiClient plain;
  bool https = url.startsWith("https://");
  if (https) {
    configureTls(secure, verify);
    secure.setHandshakeTimeout(15);
    if (!http.begin(secure, url)) return HTTPC_ERROR_CONNECTION_REFUSED;
  } else {
    if (!http.begin(plain, url)) return HTTPC_ERROR_CONNECTION_REFUSED;
  }
  if (cloudDeviceKey.length() > 0) http.addHeader("X-Device-Key", cloudDeviceKey);
  int code;
  if (body != nullptr) {
    http.addHeader("Content-Type", "application/json");
    code = http.POST(*body);
  } else {
    code = http.GET();
  }
  if (code > 0 && response != nullptr) *response = http.getString();
  if (code < 0 && https && verify) certError = isCertError(secure);
  http.end();
  return code;
}

// ---------------------------------------------------------------------------
// Cloud Upload
// ---------------------------------------------------------------------------
// Build the telemetry payload and POST it to the cloud. Disconnected ports
// report temp:null/conn:false so the cloud mirrors exactly numSensors ports.
void uploadToCloud() {
  if (cloudUrl.length() == 0) return;        // cloud disabled
  if (WiFi.status() != WL_CONNECTED) return; // no upstream link (AP-only)

  char isoTime[25];
  int yr, mo, dy, hr, mi, sc;
  if (getBestTimeUTC(yr, mo, dy, hr, mi, sc)) {
    sprintf(isoTime, "%04d-%02d-%02dT%02d:%02d:%02dZ", yr, mo, dy, hr, mi, sc);
  } else {
    strcpy(isoTime, "1970-01-01T00:00:00Z"); // server substitutes its own receive time
  }

  String payload = "{\"deviceId\":\"" + escapeJson(cloudDeviceId) + "\",\"mac\":\"" + WiFi.macAddress() +
                   "\",\"fw\":\"" + String(FW_VERSION) + "\",\"model\":\"" + modelName() +
                   "\",\"relay\":" + String(relayState ? "true" : "false") +
                   ",\"uptime\":" + String(millis() / 1000) +
                   ",\"rssi\":" + String(WiFi.RSSI()) +
                   ",\"ip\":\"" + WiFi.localIP().toString() + "\"" +
                   ",\"thresholds\":{\"min\":" + String(globalMinTemp, 2) + ",\"max\":" + String(globalMaxTemp, 2) + "}" +
                   ",\"timestamp\":\"";
  payload += isoTime;
  payload += "\",\"sensors\":[";
  for (int i = 0; i < numSensors; i++) {
    bool conn = (currentTemps[i] > -100.0);
    payload += "{\"port\":" + String(i + 1) + ",\"name\":\"" + escapeJson(zoneNames[i]) + "\",\"temp\":";
    payload += conn ? String(currentTemps[i], 2) : "null";
    payload += ",\"conn\":";
    payload += conn ? "true" : "false";
    payload += "}";
    if (i < numSensors - 1) payload += ",";
  }
  payload += "]}";

  String targetUrl = cloudUrl + "/api/telemetry";
  bool https = targetUrl.startsWith("https://");
  bool verify = https && cloudTlsMode != TLS_INSECURE;
  bool certError = false;
  int code = cloudRequest(targetUrl, &payload, verify, certError);
  bool verified = verify && code > 0;
  if (code < 0 && certError && cloudTlsMode == TLS_AUTO) {
    // Keep telemetry flowing (it is authenticated by X-Device-Key), but flag it.
    Serial.println("[CLOUD] Certificate not trusted - retrying unverified (tls=auto). OTA stays blocked.");
    code = cloudRequest(targetUrl, &payload, false, certError);
    verified = false;
  }
  lastCloudCode = code;
  lastCloudAttemptAt = millis();
  lastCloudVerified = verified;
  if (code >= 200 && code < 300) lastCloudOkAt = lastCloudAttemptAt;
  Serial.printf("[CLOUD] POST %s -> %d (%s)\n", targetUrl.c_str(), code,
                https ? (verified ? "TLS verified" : "TLS unverified") : "plain HTTP");
}

// ---------------------------------------------------------------------------
// Remote (pull) OTA — the device asks the cloud for the latest firmware and
// flashes itself. Needs Wi-Fi with internet (STA mode) and a cloud URL.
//   GET <cloudUrl>/api/firmware/latest?deviceId=..&model=..&fw=..&mac=..
//   -> { "version": "1.3.0", "url": "https://.../fw.bin", "md5": "<32 hex>" }
// Updates only when `version` is NEWER than FW_VERSION, `url` is https, `md5`
// is present (the flash is rejected if the image does not match it) AND both
// the manifest and the binary came over a VERIFIED TLS connection — unless the
// operator explicitly chose tls=insecure.
// ---------------------------------------------------------------------------
#define UPDATE_CHECK_INTERVAL_MS (6UL * 3600UL * 1000UL) // every 6 h (+ once ~30 s after boot)

// Minimal JSON field reader (string or bare value) — avoids an ArduinoJson dependency.
String jsonField(const String &body, const char *key) {
  String k = String("\"") + key + "\"";
  int i = body.indexOf(k);
  if (i < 0) return "";
  i = body.indexOf(':', i + k.length());
  if (i < 0) return "";
  i++;
  while (i < (int)body.length() && body[i] == ' ') i++;
  if (i >= (int)body.length()) return "";
  if (body[i] == '"') {
    int e = body.indexOf('"', i + 1);
    return e < 0 ? "" : body.substring(i + 1, e);
  }
  int e = i;
  while (e < (int)body.length() && body[e] != ',' && body[e] != '}') e++;
  String v = body.substring(i, e);
  v.trim();
  return v;
}

// Compare dotted versions ("1.2.0", optional leading v). <0 a<b, 0 equal, >0 a>b.
int compareVersions(String a, String b) {
  a.trim(); b.trim();
  if (a.startsWith("v") || a.startsWith("V")) a = a.substring(1);
  if (b.startsWith("v") || b.startsWith("V")) b = b.substring(1);
  for (int part = 0; part < 3; part++) {
    int ia = a.toInt(), ib = b.toInt();
    if (ia != ib) return ia < ib ? -1 : 1;
    int da = a.indexOf('.'), db = b.indexOf('.');
    a = da < 0 ? "0" : a.substring(da + 1);
    b = db < 0 ? "0" : b.substring(db + 1);
  }
  return 0;
}

bool isHex32(const String &s) {
  if (s.length() != 32) return false;
  for (size_t i = 0; i < s.length(); i++) if (!isxdigit((unsigned char)s[i])) return false;
  return true;
}

bool applyRemoteUpdate(const String &url, const String &md5, bool verify) {
  Serial.printf("[OTA] Downloading %s (%s)\n", url.c_str(), verify ? "TLS verified" : "TLS unverified");
  WiFiClientSecure client;
  configureTls(client, verify);
  client.setHandshakeTimeout(15);
  HTTPClient http;
  http.setFollowRedirects(HTTPC_FORCE_FOLLOW_REDIRECTS); // GitHub/R2 links redirect
  http.setConnectTimeout(10000);
  http.setTimeout(20000);
  if (!http.begin(client, url)) { lastOtaResult = "download begin failed"; return false; }
  int code = http.GET();
  if (code != 200) {
    Serial.printf("[OTA] Download HTTP %d\n", code);
    lastOtaResult = (code < 0 && verify && isCertError(client)) ? "download TLS not trusted" : "download HTTP " + String(code);
    http.end();
    return false;
  }
  int total = http.getSize(); // -1 if chunked/unknown
  if (!Update.begin(total > 0 ? (size_t)total : UPDATE_SIZE_UNKNOWN)) {
    Update.printError(Serial);
    lastOtaResult = "image too large for OTA partition";
    http.end();
    return false;
  }
  Update.setMD5(md5.c_str()); // end() fails if the image doesn't match
  size_t written = Update.writeStream(*http.getStreamPtr());
  http.end();
  if (total > 0 && written != (size_t)total) {
    Serial.printf("[OTA] Short download: %u of %d bytes\n", (unsigned)written, total);
    Update.abort();
    lastOtaResult = "short download";
    return false;
  }
  if (!Update.end() || !Update.isFinished()) {
    Update.printError(Serial);
    lastOtaResult = "md5/image verification failed";
    return false;
  }
  Serial.printf("[OTA] Remote update OK (%u bytes). Rebooting.\n", (unsigned)written);
  lastOtaResult = "updated - rebooting";
  scheduleReboot(500);
  return true;
}

void checkForUpdate() {
  if (cloudUrl.length() == 0) { lastOtaResult = "cloud disabled"; return; }
  if (WiFi.status() != WL_CONNECTED) { lastOtaResult = "no internet (router not connected)"; return; }
  String q = cloudUrl + "/api/firmware/latest?deviceId=" + urlEncode(cloudDeviceId) + "&model=" + urlEncode(modelName()) +
             "&fw=" + String(FW_VERSION) + "&mac=" + urlEncode(WiFi.macAddress());
  bool verify = cloudTlsMode != TLS_INSECURE;
  if (verify && !q.startsWith("https://")) {
    Serial.println("[OTA] Skipping update check: plain-http cloud URL (set tls=insecure to allow)");
    lastOtaResult = "skipped: cloud URL is not https";
    return;
  }
  String body;
  bool certError = false;
  int code = cloudRequest(q, nullptr, verify, certError, &body);
  if (code != 200) {
    Serial.printf("[OTA] Update check HTTP %d%s\n", code, certError ? " (certificate not trusted)" : "");
    lastOtaResult = certError ? "check blocked: certificate not trusted" : (code == 404 ? "no release published" : "check HTTP " + String(code));
    return;
  }

  String version = jsonField(body, "version");
  String url = jsonField(body, "url");
  String md5 = jsonField(body, "md5");
  if (version.length() == 0 || url.length() == 0) { Serial.println("[OTA] No update info"); lastOtaResult = "no update info"; return; }
  if (compareVersions(version, FW_VERSION) <= 0) {
    Serial.printf("[OTA] Up to date (running %s, latest %s)\n", FW_VERSION, version.c_str());
    lastOtaResult = "up to date (" + version + ")";
    return;
  }
  if (!url.startsWith("https://") || !isHex32(md5)) {
    Serial.println("[OTA] Refusing update: need https url and 32-char hex md5");
    lastOtaResult = "refused: need https url + md5";
    return;
  }
  Serial.printf("[OTA] New firmware %s available (running %s)\n", version.c_str(), FW_VERSION);
  applyRemoteUpdate(url, md5, verify);
}

// ---------------------------------------------------------------------------
// Core Loops
// ---------------------------------------------------------------------------
void setup() {
  setCpuFrequencyMhz(CPU_MHZ); // before Wi-Fi starts: this re-locks the PLL
  Serial.begin(115200);
  delay(2000); // CRITICAL: Let power rails and capacitors charge up
  Serial.println("\n--- [System Booting] ---");

  // 0. Load NVS config FIRST so runtime relay/buzzer/sensor/LED pins are known
  //    immediately (even if no SD card is inserted).
  cloudDeviceId = defaultDeviceId(); // MAC-derived; NVS or /cloud.txt may override
  loadConfigFromNvs();
  loadSettingsNvs(); // thresholds, names, offsets, Wi-Fi, timezone (works without SD)

  // Initialize relay + buzzer early so the relay starts OFF ASAP.
  if (relayPin >= 0) {
    pinMode(relayPin, OUTPUT);
    setRelayOutput(false); // Start relay OFF (respects active-low/high)
  }
  if (buzzerPin >= 0) {
    pinMode(buzzerPin, OUTPUT);
    setBuzzerOutput(true);
    delay(200);
    setBuzzerOutput(false);
  }

  // 1. Initialize I2C (RTC) - DO THIS FIRST while power is cleanest
  Wire.begin(21, 22);
  delay(100);
  if (!rtc.begin()) {
    Serial.println("!!! RTC Fail - Check pins 21/22 and 3.3V");
    ds3231Broken = true;
  } else {
    Serial.println("RTC: Online.");

    // Read what the DS3231 currently holds
    DateTime now = rtc.now();
    Serial.printf("[RTC] Raw read: %04d-%02d-%02d %02d:%02d:%02d\n",
                  now.year(), now.month(), now.day(),
                  now.hour(), now.minute(), now.second());

    if (isDateTimeValid(now) && !rtc.lostPower()) {
      // DS3231 has a good date and didn't lose power — trust it
      rtcValid = true;
      ds3231Broken = false;
      Serial.println("[RTC] Valid date — using DS3231");
    } else {
      // Try to fix it with compile time
      Serial.println("[RTC] Bad date or power loss — attempting compile-time reset...");
      if (adjustAndVerify(DateTime(F(__DATE__), F(__TIME__)))) {
        rtcValid = true;
        ds3231Broken = false;
        Serial.println("[RTC] DS3231 fixed with compile time");
      } else {
        // DS3231 is truly broken — writes don't stick
        ds3231Broken = true;
        rtcValid = false;
        Serial.println("[RTC] *** DS3231 HARDWARE FAULT — writes do not persist ***");
        Serial.println("[RTC] Will use ESP32 internal clock (NTP or app sync) instead");
      }
    }
  }

  // 2. Initialize SPI (SD) - Do this before turning on the "Noisy" WiFi
  if (!SD.begin(SD_CS)) {
    sdMounted = false;
    Serial.println("!!! SD Fail - Check CS Pin 5 and Card Voltage (using NVS config)");
  } else {
    sdMounted = true;
    Serial.println("SD Card: Online.");
    loadDeviceConfig(); // Variant: sensor count + GPIO maps (must precede the loaders below)
    loadZoneNames();   // Restore custom zone names from SD
    loadOffsets();     // Restore sensor calibration offsets from SD
    loadWifi();        // Restore router Wi-Fi credentials from SD
    loadCloudConfig(); // Restore cloud configuration from SD
    loadTimezone();    // Restore timezone offset from SD
    loadLoggingInterval(); // Restore logging interval from SD
    checkPasswordResetFile();
    saveSettingsNvs();     // mirror SD-provided settings so they survive card removal
    configTime(0, 0, "pool.ntp.org", "time.nist.gov"); // Apply 0 offset for UTC timezone
  }

  // Re-apply relay/buzzer outputs in case /device.txt overrode NVS pins
  if (relayPin >= 0) {
    pinMode(relayPin, OUTPUT);
    setRelayOutput(false);
  }
  if (buzzerPin >= 0) {
    pinMode(buzzerPin, OUTPUT);
    setBuzzerOutput(false);
  }

  // 2b. Initialize sensors + LEDs for THIS variant (numSensors / pins now final)
  Serial.printf("[SENSORS] Initializing %d bus(es) for %s...\n", numSensors, modelName().c_str());
  for (int i = 0; i < numSensors; i++) {
    oneWire_bus[i].begin(sensorPins[i]);
    sensors[i].begin();
    int count = sensors[i].getDeviceCount();
    Serial.printf("  - Port %d (%s on GPIO %d): Found %d device(s)\n", i + 1, zoneNames[i].c_str(), sensorPins[i], count);
    sensors[i].setWaitForConversion(false); // Non-blocking!
    sensors[i].requestTemperatures();       // Start the first 750ms conversion
    currentTemps[i] = -127.0;               // Assume disconnected at boot
  }
  for (int i = 0; i < numSensors; i++) {
    pinMode(ledPins[i], OUTPUT);
    digitalWrite(ledPins[i], LOW);
  }

  // 3. Setup WiFi Mode (AP + Station fallback logic). If the router is down at
  //    boot (typical after a power cut), loop() keeps retrying in the background.
  WiFi.persistent(false);
  if (savedWifiSsid.length() > 0) {
      WiFi.mode(WIFI_AP_STA);
      WiFi.setAutoReconnect(true);
      WiFi.begin(savedWifiSsid.c_str(), savedWifiPass.c_str());
      unsigned long startM = millis();
      Serial.print("Connecting to router: ");
      Serial.print(savedWifiSsid);
      while (WiFi.status() != WL_CONNECTED && millis() - startM < 8000) {
          delay(500);
          Serial.print(".");
      }
      Serial.println();
      if(WiFi.status() == WL_CONNECTED) {
          Serial.print("Router Connected! Local IP: ");
          Serial.println(WiFi.localIP());
          // Sync the DS3231 from NTP now that we have internet
          syncRtcFromNtp();
      } else {
          Serial.println("Router Connection Failed. AP-only for now; will retry in the background.");
          WiFi.disconnect(false);
          WiFi.mode(WIFI_AP);
      }
  } else {
      WiFi.mode(WIFI_AP);
  }
  delay(100);

  // 4. Start SoftAP (Always active so you never lose control)
  if (WiFi.softAP(ssid, pass)) {
    Serial.println("Access Point: Active");
  }

  // 5. THE "TCP LOCK" FIX
  // We wait a full second to let the LWIP (network) stack stabilize
  // before we let AsyncWebServer touch it.
  Serial.println("Waiting for network stack lock...");
  delay(1500);

  // 6. Start Server
  setupServer();
  Serial.println("--- [System Ready] ---");
  Serial.print("AP IP:     "); Serial.println(WiFi.softAPIP());
  if (WiFi.status() == WL_CONNECTED) {
    Serial.print("Router IP: "); Serial.println(WiFi.localIP());
  }
}

// ---------------------------------------------------------------------------
// Loop helpers
// ---------------------------------------------------------------------------
bool pinIsLed(int p) {
  for (int i = 0; i < numSensors; i++) if (ledPins[i] == p) return true;
  return false;
}
int sensorIndexForPin(int p) {
  for (int i = 0; i < numSensors; i++) if (sensorPins[i] == p) return i;
  return -1;
}

// Put a pin back into its configured role (or high-impedance if it has none) —
// after a pin test or probe scan. Unknown pins return to INPUT rather than
// LOW so an undocumented active-LOW relay isn't left energised.
void restorePinRole(int p) {
  if (p < 0) return;
  if (p == relayPin) { pinMode(p, OUTPUT); setRelayOutput(relayState); return; }
  if (p == buzzerPin) { pinMode(p, OUTPUT); setBuzzerOutput(buzzerOffTime > 0); return; }
  if (pinIsLed(p)) { pinMode(p, OUTPUT); digitalWrite(p, LOW); return; } // LED loop repaints it
  int si = sensorIndexForPin(p);
  if (si >= 0) {
    oneWire_bus[si].begin(sensorPins[si]);
    sensors[si].begin();
    sensors[si].setWaitForConversion(false);
    sensors[si].requestTemperatures();
    return;
  }
  pinMode(p, INPUT);
}

void servicePinTest() {
  int8_t req = pendingTestPin;
  if (req >= 0) {
    pendingTestPin = -1;
    if (activeTestPin >= 0 && activeTestPin != req) restorePinRole(activeTestPin); // end previous test cleanly
    activeTestPin = req;
    activeTestBlink = (pendingTestMode == 0);
    activeTestHigh = (pendingTestMode != 2);
    activeTestEnd = millis() + pendingTestMs;
    activeTestToggleAt = millis() + 250;
    pinMode(activeTestPin, OUTPUT);
    digitalWrite(activeTestPin, activeTestHigh ? HIGH : LOW);
    Serial.printf("[PINTEST] GPIO %d mode=%u for %u ms\n", activeTestPin, pendingTestMode, pendingTestMs);
  }
  if (activeTestPin < 0) return;
  if ((long)(millis() - activeTestEnd) >= 0) {
    int8_t p = activeTestPin;
    activeTestPin = -1;
    restorePinRole(p);
  } else if (activeTestBlink && (long)(millis() - activeTestToggleAt) >= 0) {
    activeTestHigh = !activeTestHigh;
    digitalWrite(activeTestPin, activeTestHigh ? HIGH : LOW);
    activeTestToggleAt = millis() + 250;
  }
}

void runPinScan() {
  static const uint8_t candidates[] = {2, 4, 12, 13, 14, 15, 16, 17, 25, 26, 27, 32, 33};
  scanState = SCAN_RUNNING;
  if (activeTestPin >= 0) { int8_t p = activeTestPin; activeTestPin = -1; restorePinRole(p); }
  Serial.println("[SCAN] Probing candidate GPIOs for DS18B20 probes...");
  String found = "[", skipped = "[";
  bool firstFound = true, firstSkip = true;
  for (uint8_t pin : candidates) {
    bool isOutput = (pin == relayPin || pin == buzzerPin);
    if (isOutput && !scanIncludeOutputs) {
      if (!firstSkip) skipped += ",";
      firstSkip = false;
      skipped += String(pin);
      continue;
    }
    OneWire ow(pin);
    if (ow.reset() == 1) {
      DallasTemperature dt(&ow);
      dt.begin();
      int count = dt.getDeviceCount();
      if (count > 0) {
        dt.setWaitForConversion(true);
        dt.requestTemperatures();
        float t = dt.getTempCByIndex(0);
        if (!firstFound) found += ",";
        firstFound = false;
        found += "{\"pin\":" + String(pin) + ",\"count\":" + String(count) + ",\"temp\":";
        found += (t > -100.0 && t != 85.0) ? String(t, 2) : "null";
        found += ",\"configured\":" + String(sensorIndexForPin(pin) >= 0 ? "true" : "false") + "}";
        Serial.printf("[SCAN]   GPIO %u: %d probe(s), %.2f C\n", pin, count, t);
      }
    }
    restorePinRole(pin);
  }
  scanResultJson = found + "]";
  scanSkippedJson = skipped + "]";
  // Re-assert every configured output in case a shared line was disturbed.
  for (int i = 0; i < numSensors; i++) restorePinRole(sensorPins[i]);
  if (relayPin >= 0) restorePinRole(relayPin);
  if (buzzerPin >= 0) restorePinRole(buzzerPin);
  scanFinishedAt = millis();
  scanState = SCAN_DONE;
  Serial.println("[SCAN] Done.");
}

// Background router reconnect. A STA connection attempt makes the radio hop
// channels, which knocks phones off the SoftAP, so retries only happen while
// nobody is connected to the AP (or every 10 minutes regardless).
void serviceWifi() {
  static bool attempting = false;
  static unsigned long attemptStart = 0;
  static unsigned long nextRetry = 60000UL;
  static unsigned long lastForced = 0;
  static bool wasConnected = false;
  if (savedWifiSsid.length() == 0) return;
  bool connected = WiFi.status() == WL_CONNECTED;
  if (connected) {
    if (!wasConnected) {
      Serial.printf("[WIFI] Router link up: %s\n", WiFi.localIP().toString().c_str());
      if (!ntpSynced) syncRtcFromNtp();
      cloudUploadRequested = true;
    }
    wasConnected = true;
    attempting = false;
    return;
  }
  wasConnected = false;
  unsigned long now = millis();
  if (attempting) {
    if (now - attemptStart > 15000UL) {
      Serial.println("[WIFI] Router still unreachable - back to AP-only");
      WiFi.disconnect(false);
      WiFi.mode(WIFI_AP);
      attempting = false;
      nextRetry = now + 120000UL;
    }
    return;
  }
  if ((long)(now - nextRetry) < 0) return;
  bool apIdle = WiFi.softAPgetStationNum() == 0;
  bool forced = now - lastForced > 600000UL;
  if (!apIdle && !forced) { nextRetry = now + 30000UL; return; }
  if (forced) lastForced = now;
  // If the STA interface is already up (link dropped after a connection) the
  // driver's auto-reconnect is already trying; give it time before forcing.
  if (WiFi.getMode() == WIFI_AP_STA) { attempting = true; attemptStart = now; return; }
  Serial.printf("[WIFI] Retrying router '%s'...\n", savedWifiSsid.c_str());
  WiFi.mode(WIFI_AP_STA);
  WiFi.begin(savedWifiSsid.c_str(), savedWifiPass.c_str());
  attempting = true;
  attemptStart = now;
}

void loop() {
  static unsigned long lastUpdate = 0;
  static unsigned long lastLog = 0;
  static unsigned long lastCloud = 0;

  if (rebootAt != 0 && (long)(millis() - rebootAt) >= 0) {
    Serial.println("[SYS] Scheduled reboot");
    delay(50);
    ESP.restart();
  }

  if (scanState == SCAN_PENDING) runPinScan();

  // Update Sensors every 2 seconds (Non-blocking & Hot-swappable)
  if (millis() - lastUpdate > 2000) {
    Serial.println("\n--- [Sensor Telemetry] ---");
    for (int i = 0; i < numSensors; i++) {
      if (sensorPins[i] == activeTestPin) continue; // bus is being pulsed by the pin tester
      // 1. Read the conversion requested 2 seconds ago
      float t = sensors[i].getTempCByIndex(0);
      if (t == DEVICE_DISCONNECTED_C) {
        currentTemps[i] = -127.0;
      } else if (t == 85.0f && currentTemps[i] < 80.0) {
        // 85.000 C is the DS18B20 power-on reset value (conversion not done /
        // brown-out), not a real reading. Keep the previous value instead of
        // raising a false high-temperature alarm.
      } else {
        currentTemps[i] = t + sensorOffsets[i];
      }

      // 2. Scan and print bus device count and temperature
      int devCount = sensors[i].getDeviceCount();
      Serial.printf("  - Port %d (%s on GPIO %d): ", i + 1, zoneNames[i].c_str(), sensorPins[i]);
      if (currentTemps[i] <= -100.0) {
        Serial.printf("DISCONNECTED (Devices found on bus: %d)\n", devCount);
      } else {
        Serial.printf("%.2f C (Devices found on bus: %d)\n", currentTemps[i], devCount);
      }

      // 3. Re-scan bus to detect newly plugged/unplugged sensors (Hot-swap!)
      sensors[i].begin();
      sensors[i].setWaitForConversion(
          false); // begin() resets this to true, so we MUST disable it again

      // 4. Request the NEXT conversion (takes 750ms in the background)
      sensors[i].requestTemperatures();
    }

    int yr, mo, dy, hr, mi, sc;
    if (getBestTimeUTC(yr, mo, dy, hr, mi, sc)) {
      rtcValid = true;
      DateTime utc(yr, mo, dy, hr, mi, sc);
      DateTime local = utc + TimeSpan(savedTzOffset);
      sprintf(cachedTime, "%02d:%02d:%02d", local.hour(), local.minute(), local.second());
      sprintf(cachedDate, "%04d-%02d-%02d", local.year(), local.month(), local.day());
    } else {
      rtcValid = false;
      // No valid clock source — use millis()-based uptime
      unsigned long secs = millis() / 1000;
      sprintf(cachedTime, "%02lu:%02lu:%02lu", secs / 3600, (secs / 60) % 60, secs % 60);
      strcpy(cachedDate, "0000-00-00");
    }
    lastUpdate = millis();
  }

  // Handle non-blocking pin test pulse (/api/pin_test)
  servicePinTest();

  // Update LED indicators (non-blocking, 500ms blink for out of bounds)
  if (millis() - lastBlink > 500) {
    blinkState = !blinkState;
    lastBlink  = millis();
  }
  for (int i = 0; i < numSensors; i++) {
    if (ledPins[i] == activeTestPin) continue; // don't fight an active pin test
    if (currentTemps[i] <= -100.0) {
      digitalWrite(ledPins[i], LOW); // Disconnected = OFF
    } else if (currentTemps[i] > globalMaxTemp || currentTemps[i] < globalMinTemp) {
      digitalWrite(ledPins[i], blinkState ? HIGH : LOW); // Out of bounds = FLASH
    } else {
      digitalWrite(ledPins[i], HIGH); // Normal = ON
    }
  }

  // Handle Buzzer non-blocking timeout
  if (buzzerOffTime > 0 && millis() > buzzerOffTime) {
    setBuzzerOutput(false);
    buzzerOffTime = 0;
  }

  // Log to SD every loggingIntervalSecs seconds
  if (millis() - lastLog > (unsigned long)(loggingIntervalSecs * 1000)) {
    File dataFile = sdMounted ? SD.open("/datalog.csv", FILE_APPEND) : File();
    if (dataFile) {
      // Write date + time (use cached validated values)
      dataFile.print(cachedDate);
      dataFile.print(",");
      dataFile.print(cachedTime);
      // Write temperature values (empty cell if sensor disconnected)
      for (int i = 0; i < numSensors; i++) {
        dataFile.print(",");
        if (currentTemps[i] > -100.0) {
          dataFile.print(currentTemps[i], 1);
        }
        // else: leave cell empty for disconnected sensor
      }
      dataFile.println();
      dataFile.close();
    }
    lastLog = millis();
  }

  serviceWifi();

  // Push telemetry to the cloud on its own interval (no-op if the cloud URL
  // is empty or we're not connected to a router). A freshly provisioned
  // uplink pushes once right away (after the first sensor read) so the
  // technician sees the result in /api/status.
  if (millis() - lastCloud > CLOUD_UPLOAD_INTERVAL_MS ||
      (cloudUploadRequested && millis() > 5000UL)) {
    cloudUploadRequested = false;
    uploadToCloud();
    lastCloud = millis();
  }

  // Remote OTA: first check ~30 s after boot (Wi-Fi/NTP settled), then every
  // UPDATE_CHECK_INTERVAL_MS. A manual trigger (/api/check_update) works even
  // when auto-update is off.
  if (updateCheckRequested ||
      (autoUpdate && millis() > 30000UL &&
       (lastUpdateCheck == 0 || millis() - lastUpdateCheck > UPDATE_CHECK_INTERVAL_MS))) {
    updateCheckRequested = false;
    lastUpdateCheck = millis();
    checkForUpdate();
  }

  delay(LOOP_PAUSE_MS);
}

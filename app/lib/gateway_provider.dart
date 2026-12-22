import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

// Hardware ceiling shared with the firmware (RoomAlert 6W) and the cloud
// receiver: a unit reports between 1 and this many DS18B20 ports.
const int maxSensors = 6;

// ESP32 GPIOs safe for sensors, LEDs, relay, or buzzer (excludes flash 6-11,
// input-only 34-39, SD SPI 5/18/19/23, and I2C RTC 21/22).
const List<int> allowedEsp32Pins = [
  0, 2, 3, 4, 12, 13, 14, 15, 16, 17, 25, 26, 27, 32, 33,
];

enum GatewayState { disconnected, connecting, connected, error }

enum ConnectionMode { lan, cloud }

/// Who is using the app: nobody yet, a technician talking straight to a board
/// over Wi-Fi, or a user signed in to a Render Cloud account.
enum SessionKind { none, technician, cloud }

/// Cleans up a typed cloud URL. Returns null when it is unusable. A missing
/// scheme becomes https://, and plain http:// is only accepted for local
/// servers so account passwords never travel unencrypted over the internet.
String? normalizeCloudUrl(String input) {
  var url = input.trim().replaceAll(RegExp(r'/+$'), '');
  if (url.isEmpty) return null;
  final isLocal = RegExp(
    r'^(https?://)?(localhost|127\.|10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)',
  ).hasMatch(url);
  if (!url.contains('://')) url = '${isLocal ? 'http' : 'https'}://$url';
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty) return null;
  if (uri.scheme != 'https' && !(uri.scheme == 'http' && isLocal)) return null;
  return url.replaceAll(RegExp(r'/api/telemetry$'), '');
}

/// Turns a raw network exception into something a technician can act on.
String friendlyNetworkError(Object e, {required bool cloud}) {
  if (e is TimeoutException) {
    return cloud
        ? 'The server did not answer in time. It may be waking up; try again in a minute.'
        : 'The device did not answer. Check that this phone is on the RoomAlert Wi-Fi (or the same network) and the IP is right.';
  }
  if (e is FormatException) return 'Unexpected reply. Is this address really a RoomAlert ${cloud ? 'server' : 'device'}?';
  return cloud
      ? 'Could not reach the server. Check the address and your internet connection.'
      : 'Could not reach the device. Join its Wi-Fi (RoomAlert) or check the IP address.';
}

/// Detected probe pins win: any LED on one of them is moved to a free GPIO and
/// a colliding relay/buzzer is disabled. Mirrors applyScan() in dashboard.html.
({List<int> sensorPins, List<int> ledPins, int relayPin, int buzzerPin}) applyDetectedPins({
  required List<int> detected,
  required List<int> sensorPins,
  required List<int> ledPins,
  required int relayPin,
  required int buzzerPin,
}) {
  final found = detected.take(maxSensors).toList();
  final sensors = List<int>.from(sensorPins);
  final leds = List<int>.from(ledPins);
  for (int i = 0; i < found.length; i++) {
    sensors[i] = found[i];
  }
  if (found.contains(relayPin)) relayPin = -1;
  if (found.contains(buzzerPin)) buzzerPin = -1;
  // Bootstrap-sensitive pins come last; GPIO 0 (boot button) is never chosen.
  const preferred = [25, 26, 27, 32, 33, 16, 17, 4, 13, 14, 15, 2, 12];
  for (int i = 0; i < found.length; i++) {
    if (!found.contains(leds[i])) continue;
    final inUse = {...found, ...leds.take(found.length), relayPin, buzzerPin};
    for (final pin in preferred) {
      if (!inUse.contains(pin)) {
        leds[i] = pin;
        break;
      }
    }
  }
  return (sensorPins: sensors, ledPins: leds, relayPin: relayPin, buzzerPin: buzzerPin);
}

class SensorPort {
  final int port;
  final String name;
  final double? temp; // null when the port is disconnected
  final bool conn;

  SensorPort({
    required this.port,
    required this.name,
    required this.temp,
    required this.conn,
  });
}

class TelemetrySnapshot {
  final DateTime timestamp;
  final List<SensorPort> ports;

  TelemetrySnapshot({required this.timestamp, required this.ports});

  SensorPort? portById(int id) {
    for (final p in ports) {
      if (p.port == id) return p;
    }
    return null;
  }
}

class DeviceHardwareConfig {
  final int sensors;
  final List<int> sensorPins;
  final List<int> ledPins;
  final int relayPin; // -1 = disabled
  final bool relayActiveLow;
  final int buzzerPin; // -1 = disabled
  final bool autoUpdate;
  final String cloudUrl;
  final String deviceId;
  final bool hasDeviceKey;

  const DeviceHardwareConfig({
    this.sensors = 6,
    this.sensorPins = const [13, 14, 27, 16, 4, 17],
    this.ledPins = const [2, 3, 15, 26, 25, 12],
    this.relayPin = 33,
    this.relayActiveLow = true,
    this.buzzerPin = 32,
    this.autoUpdate = true,
    this.cloudUrl = '',
    this.deviceId = '',
    this.hasDeviceKey = false,
  });

  factory DeviceHardwareConfig.fromJson(Map<String, dynamic> m) {
    List<int> parsePins(dynamic raw, List<int> fallback) {
      if (raw is List && raw.isNotEmpty) {
        final list = raw.map((e) => (e as num).toInt()).toList();
        while (list.length < maxSensors) {
          list.add(fallback[list.length]);
        }
        return list.take(maxSensors).toList();
      }
      return List<int>.from(fallback);
    }

    return DeviceHardwareConfig(
      sensors: ((m['sensors'] as num?)?.toInt() ?? 6).clamp(1, maxSensors),
      sensorPins: parsePins(m['sensorPins'], const [13, 14, 27, 16, 4, 17]),
      ledPins: parsePins(m['ledPins'], const [2, 3, 15, 26, 25, 12]),
      relayPin: (m['relayPin'] as num?)?.toInt() ?? 33,
      relayActiveLow: m['relayActiveLow'] != false,
      buzzerPin: (m['buzzerPin'] as num?)?.toInt() ?? 32,
      autoUpdate: m['autoUpdate'] != false,
      cloudUrl: m['cloudUrl']?.toString() ?? '',
      deviceId: m['deviceId']?.toString() ?? '',
      hasDeviceKey: m['hasDeviceKey'] == true,
    );
  }
}

class ScannedProbe {
  final int pin;
  final int count;
  final double? temp;
  final bool configured; // already assigned to a zone on the board

  ScannedProbe({required this.pin, required this.count, this.temp, this.configured = false});

  factory ScannedProbe.fromJson(Map<String, dynamic> m) => ScannedProbe(
        pin: (m['pin'] as num).toInt(),
        count: (m['count'] as num?)?.toInt() ?? 1,
        temp: (m['temp'] as num?)?.toDouble(),
        configured: m['configured'] == true,
      );
}

class ProbeScanResult {
  final List<ScannedProbe> found;
  final List<int> skipped; // relay/buzzer pins left alone unless includeOutputs
  ProbeScanResult({required this.found, this.skipped = const []});
}

/// How the board's own cloud uploads are going (`cloud` in /api/status, fw 1.3+).
class UplinkStatus {
  final bool enabled;
  final int lastCode;
  final int? lastOkAgoSecs;
  final bool attempted;

  UplinkStatus({required this.enabled, required this.lastCode, required this.attempted, this.lastOkAgoSecs});

  factory UplinkStatus.fromJson(Map<String, dynamic> m) {
    final okAgo = (m['lastOkAgo'] as num?)?.toInt() ?? -1;
    final attemptAgo = (m['lastAttemptAgo'] as num?)?.toInt() ?? -1;
    return UplinkStatus(
      enabled: m['enabled'] == true,
      lastCode: (m['lastCode'] as num?)?.toInt() ?? 0,
      attempted: attemptAgo >= 0,
      lastOkAgoSecs: okAgo >= 0 ? okAgo : null,
    );
  }

  bool get ok => enabled && attempted && lastCode >= 200 && lastCode < 300;

  String get message {
    if (!enabled) return 'This device is not sending readings to the website.';
    if (!attempted) return 'Saved. Waiting for the first upload...';
    if (ok) return 'Linked. Last reading sent ${lastOkAgoSecs ?? 0} seconds ago.';
    if (lastCode == 401 || lastCode == 403) {
      return 'The website did not accept this device. Check the device ID and secret key.';
    }
    if (lastCode == 404) return 'Server found, but not a RoomAlert server. Check the address.';
    if (lastCode > 0) return 'The server answered with an error (HTTP $lastCode). The device will keep trying.';
    return 'The device cannot reach the server. Check its Wi-Fi and the address.';
  }
}

class CloudAlert {
  final int id;
  final String deviceId;
  final String deviceName;
  final String companyName;
  final int port;
  final String zoneName;
  final double? temp;
  final String type; // high | low | offline
  final double limit;
  final DateTime? createdAt;
  final bool acknowledged;
  final bool resolved;

  CloudAlert({
    required this.id,
    required this.deviceId,
    required this.deviceName,
    required this.companyName,
    required this.port,
    required this.zoneName,
    required this.temp,
    required this.type,
    required this.limit,
    required this.createdAt,
    required this.acknowledged,
    required this.resolved,
  });

  factory CloudAlert.fromJson(Map<String, dynamic> m) => CloudAlert(
        id: (m['id'] as num).toInt(),
        deviceId: m['device_id']?.toString() ?? '',
        deviceName: (m['device_name'] ?? m['device_id'])?.toString() ?? '',
        companyName: m['company_name']?.toString() ?? '',
        port: (m['port'] as num?)?.toInt() ?? 0,
        zoneName: m['zone_name']?.toString() ?? '',
        temp: (m['temp'] as num?)?.toDouble(),
        type: m['threshold_type']?.toString() ?? '',
        limit: (m['threshold_value'] as num?)?.toDouble() ?? 0,
        createdAt: DateTime.tryParse(m['created_at']?.toString() ?? '')?.toLocal(),
        acknowledged: (m['acknowledged'] as num?)?.toInt() == 1 || m['acknowledged'] == true,
        resolved: m['resolved_at'] != null,
      );

  String get title => switch (type) {
        'offline' => '$deviceName stopped reporting',
        'high' => '$zoneName was too hot',
        'low' => '$zoneName was too cold',
        _ => zoneName,
      };

  String get detail => type == 'offline'
      ? 'No data for more than ${limit.toInt()} minutes'
      : '${temp?.toStringAsFixed(1) ?? '--'}°C at $deviceName, limit ${limit.toStringAsFixed(1)}°C';
}

class CloudDeviceSummary {
  final String deviceId;
  final String name;
  final String location;
  final String model;
  final String fwVersion;
  final String companyName;
  final bool online;
  final DateTime? lastSeenAt;
  final double? minTemp;
  final double? maxTemp;
  final bool relayOn;
  final int uptimeSecs;
  final String mac;
  final String lastIp;

  CloudDeviceSummary({
    required this.deviceId,
    required this.name,
    required this.location,
    required this.model,
    required this.fwVersion,
    required this.companyName,
    required this.online,
    this.lastSeenAt,
    this.minTemp,
    this.maxTemp,
    this.relayOn = false,
    this.uptimeSecs = 0,
    this.mac = '',
    this.lastIp = '',
  });

  factory CloudDeviceSummary.fromJson(Map<String, dynamic> m) {
    return CloudDeviceSummary(
      deviceId: m['deviceId']?.toString() ?? '',
      name: m['name']?.toString() ?? '',
      location: m['location']?.toString() ?? '',
      model: m['model']?.toString() ?? '',
      fwVersion: m['fwVersion']?.toString() ?? '',
      companyName: m['companyName']?.toString() ?? '',
      online: m['online'] == true,
      lastSeenAt: DateTime.tryParse(m['lastSeenAt']?.toString() ?? '')?.toLocal(),
      minTemp: ((m['thresholds'] as Map?)?['min'] as num?)?.toDouble(),
      maxTemp: ((m['thresholds'] as Map?)?['max'] as num?)?.toDouble(),
      relayOn: m['relayState'] == true,
      uptimeSecs: (m['uptimeSecs'] as num?)?.toInt() ?? 0,
      mac: m['mac']?.toString() ?? '',
      lastIp: m['lastIp']?.toString() ?? '',
    );
  }
}

class GatewayProvider extends ChangeNotifier {
  GatewayState _state = GatewayState.disconnected;
  ConnectionMode _mode = ConnectionMode.lan;

  // Direct Wi-Fi (LAN) settings — defaults match the firmware's SoftAP + auth.
  String _ipAddress = '192.168.4.1';
  String _wifiUser = 'admin';
  String _wifiPass = 'admin';

  // Render Cloud Mode settings
  String _cloudBaseUrl = '';
  String _cloudToken = '';
  String _cloudUserEmail = '';
  String _cloudSelectedDeviceId = '';
  List<CloudDeviceSummary> _cloudDevices = [];
  List<CloudAlert> _cloudAlerts = [];
  String _cloudRole = 'viewer';
  String _cloudUserName = '';
  String _cloudCompany = '';

  final http.Client _http;
  final Duration _scanPollInterval;
  SessionKind _session = SessionKind.none;
  bool _ready = false;
  bool _disposed = false;
  String? _sessionNotice; // e.g. "session expired", shown on the login screen
  UplinkStatus? _uplink;
  DateTime? _alarmEditAt;

  // Device identity & hardware config fields
  String _deviceId = '';
  String _macAddress = '';
  String _fwVersion = '';
  String _modelName = '';
  DateTime? _lastSeen;
  DeviceHardwareConfig _hardwareConfig = const DeviceHardwareConfig();

  final List<TelemetrySnapshot> _history = [];
  TelemetrySnapshot? _current;
  int _selectedPort = 1;
  bool _isPolling = false;
  int _pollGeneration = 0;
  String? _lastError;

  // C++ Hardware Telemetry Fields
  bool _relayState = false;
  bool? _pinSet;
  String _settingsPin = ''; // kept in memory only
  DateTime _settingsTouchedAt = DateTime.now();
  int _uptimeSecs = 0;
  int _sdCap = 0;
  int _sdUsed = 0;
  double _alarmMax = 25.0;
  double _alarmMin = 10.0;
  List<double> _offsets = List.filled(maxSensors, 0.0);
  int _logIntervalSecs = 30;

  bool get relayState => isCloudMode ? (selectedCloudDevice?.relayOn ?? false) : _relayState;
  int get uptimeSecs => isCloudMode ? (selectedCloudDevice?.uptimeSecs ?? 0) : _uptimeSecs;
  int get sdCap => _sdCap;
  int get sdUsed => _sdUsed;
  double get alarmMax => isCloudMode ? (selectedCloudDevice?.maxTemp ?? _alarmMax) : _alarmMax;
  double get alarmMin => isCloudMode ? (selectedCloudDevice?.minTemp ?? _alarmMin) : _alarmMin;
  List<double> get offsets => _offsets;
  int get logIntervalSecs => _logIntervalSecs;
  DeviceHardwareConfig get hardwareConfig => _hardwareConfig;

  // Device identity getters
  String get deviceId => _deviceId;
  String get macAddress => _macAddress;
  String get fwVersion => _fwVersion;
  String get modelName => _modelName;
  DateTime? get lastSeen => _lastSeen;

  // Cloud getters
  ConnectionMode get mode => _mode;
  bool get isCloudMode => _mode == ConnectionMode.cloud;
  String get cloudBaseUrl => _cloudBaseUrl;
  String get cloudToken => _cloudToken;
  String get cloudUserEmail => _cloudUserEmail;
  String get cloudSelectedDeviceId => _cloudSelectedDeviceId;
  List<CloudDeviceSummary> get cloudDevices => _cloudDevices;
  List<CloudAlert> get cloudAlerts => _cloudAlerts;
  int get openCloudAlertCount => _cloudAlerts.where((a) => !a.acknowledged).length;
  String get cloudUserName => _cloudUserName;
  String get cloudCompany => _cloudCompany;
  bool get isCloudAdmin => _cloudRole == 'superadmin' || _cloudRole == 'company_admin';
  CloudDeviceSummary? get selectedCloudDevice {
    for (final d in _cloudDevices) {
      if (d.deviceId == _cloudSelectedDeviceId) return d;
    }
    return null;
  }

  SessionKind get session => _session;

  /// False until saved settings (and any saved cloud session) have been checked.
  bool get ready => _ready;
  String? get sessionNotice => _sessionNotice;
  UplinkStatus? get uplink => _uplink;

  /// Whether the monitored device itself is reporting (not just the server).
  bool get deviceOnline => isCloudMode
      ? (selectedCloudDevice?.online ?? false)
      : _state == GatewayState.connected;

  GatewayProvider({http.Client? client, Duration scanPollInterval = const Duration(seconds: 1)})
      : _http = client ?? http.Client(),
        _scanPollInterval = scanPollInterval {
    _loadSettings();
  }

  @override
  void dispose() {
    _disposed = true;
    _isPolling = false;
    _pollGeneration++;
    _http.close();
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  String get _basicAuthHeader =>
      'Basic ${base64Encode(utf8.encode('$_wifiUser:$_wifiPass'))}';

  Future<void> _loadSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _ipAddress = prefs.getString('ip_address') ?? '192.168.4.1';
      _wifiUser = prefs.getString('wifi_user') ?? 'admin';
      _wifiPass = prefs.getString('wifi_pass') ?? 'admin';
      _alarmMax = prefs.getDouble('alarm_max') ?? 25.0;
      _alarmMin = prefs.getDouble('alarm_min') ?? 10.0;
      _cloudBaseUrl = prefs.getString('cloud_base_url') ?? '';
      _cloudToken = prefs.getString('cloud_token') ?? '';
      _cloudUserEmail = prefs.getString('cloud_email') ?? '';
      _cloudSelectedDeviceId = prefs.getString('cloud_device_id') ?? '';
      _cloudRole = prefs.getString('cloud_role') ?? 'viewer';
      _cloudUserName = prefs.getString('cloud_name') ?? '';
      _cloudCompany = prefs.getString('cloud_company') ?? '';
      if (_cloudBaseUrl.isNotEmpty && _cloudToken.isNotEmpty) {
        // Resume straight away with the saved role; the first poll confirms the
        // token and signs out if the server says it is no longer valid.
        _enterCloudSession();
        unawaited(_refreshCloudProfile());
      }
    } catch (e) {
      debugPrint('Error loading settings: $e');
    }
    _ready = true;
    notifyListeners();
  }

  /// Leaves a direct device session for the account that is still signed in.
  void returnToCloud() {
    if (_cloudToken.isNotEmpty) _enterCloudSession();
  }

  void _enterCloudSession() {
    _session = SessionKind.cloud;
    _sessionNotice = null;
    _mode = ConnectionMode.cloud;
    _clearReadings();
    connect();
  }

  void _clearReadings() {
    _history.clear();
    _current = null;
    _lastSeen = null;
    _deviceId = '';
    _macAddress = '';
    _fwVersion = '';
    _modelName = '';
    _uplink = null;
    _pinSet = null;
    _settingsPin = '';
  }

  Future<void> _refreshCloudProfile() async {
    try {
      final res = await _http.get(
        Uri.parse('$_cloudBaseUrl/api/auth/me'),
        headers: {'Authorization': 'Bearer $_cloudToken'},
      ).timeout(const Duration(seconds: 75));
      if (res.statusCode == 401) {
        await _expireCloudSession();
      } else if (res.statusCode == 200) {
        final data = json.decode(res.body) as Map<String, dynamic>;
        await _applyProfile(
          data['user'] as Map<String, dynamic>? ?? const {},
          (data['company'] as Map<String, dynamic>?)?['name']?.toString(),
        );
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Could not refresh cloud profile: $e');
    }
  }

  Future<void> _applyProfile(Map<String, dynamic> user, String? company) async {
    _cloudRole = user['role']?.toString() ?? 'viewer';
    _cloudUserName = user['name']?.toString() ?? '';
    _cloudCompany = company ?? '';
    await _saveSetting('cloud_role', _cloudRole);
    await _saveSetting('cloud_name', _cloudUserName);
    await _saveSetting('cloud_company', _cloudCompany);
  }

  Future<void> _expireCloudSession() async {
    if (_session != SessionKind.cloud) return;
    await signOut();
    _sessionNotice = 'Your session has expired. Please sign in again.';
    notifyListeners();
  }

  /// Ends the current session. Cloud tokens are erased; the board's saved IP stays.
  Future<void> signOut() async {
    disconnect();
    _session = SessionKind.none;
    _sessionNotice = null;
    _cloudToken = '';
    _cloudRole = 'viewer';
    _cloudDevices = [];
    _cloudAlerts = [];
    _cloudSelectedDeviceId = '';
    _clearReadings();
    notifyListeners();
    await _saveSetting('cloud_token', '');
    await _saveSetting('cloud_device_id', '');
  }

  /// Opens a direct session with a board. Returns null on success, otherwise a
  /// message explaining what to fix.
  Future<String?> connectTechnician(String ip, String password) async {
    final host = ip.trim().replaceAll(RegExp(r'^https?://|/+$'), '');
    if (!RegExp(r'^[A-Za-z0-9.-]+(:\d+)?$').hasMatch(host)) {
      return 'Enter the device\'s IP address, e.g. 192.168.4.1';
    }
    final pass = password.isEmpty ? 'admin' : password;
    try {
      final res = await _http.get(
        Uri.parse('http://$host/api/status'),
        headers: {'Authorization': 'Basic ${base64Encode(utf8.encode('admin:$pass'))}'},
      ).timeout(const Duration(seconds: 6));
      if (res.statusCode == 401) return 'Wrong device password. The factory default is "admin".';
      if (res.statusCode != 200) return 'The device answered with an error (HTTP ${res.statusCode}).';
      if ((json.decode(res.body) as Map)['ports'] is! List) throw const FormatException();
    } catch (e) {
      return friendlyNetworkError(e, cloud: false);
    }
    setIpAddress(host);
    setWifiCredentials('admin', pass);
    _session = SessionKind.technician;
    _sessionNotice = null;
    _mode = ConnectionMode.lan;
    _clearReadings();
    connect();
    return null;
  }

  Future<void> _saveSetting(String key, dynamic value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (value is String) {
        await prefs.setString(key, value);
      } else if (value is int) {
        await prefs.setInt(key, value);
      } else if (value is double) {
        await prefs.setDouble(key, value);
      }
    } catch (e) {
      debugPrint('Error saving setting $key: $e');
    }
  }

  GatewayState get state => _state;
  String get ipAddress => _ipAddress;
  String get wifiUser => _wifiUser;
  String get wifiPass => _wifiPass;
  TelemetrySnapshot? get current => _current;
  List<TelemetrySnapshot> get history => _history;
  int get selectedPort => _selectedPort;
  String? get lastError => _lastError;

  // --- Settings PIN (firmware 1.3.1+; the device itself enforces it) --------

  static const _autoLock = Duration(minutes: 5);

  /// Null until the first reading, and on older firmware, which has no PIN.
  bool? get pinSet => _pinSet;
  bool get settingsLocked => _pinSet != null && _settingsPin.isEmpty;
  bool get canLockSettings => _settingsPin.isNotEmpty;

  /// Call on activity in Settings, so they do not lock while being used.
  void touchSettings() => _settingsTouchedAt = DateTime.now();

  void lockSettings() {
    _settingsPin = '';
    notifyListeners();
  }

  Future<String?> unlockSettings(String pin) async {
    _settingsPin = pin;
    final err = await _command('/api/unlock');
    if (err != null) _settingsPin = '';
    touchSettings();
    notifyListeners();
    return err;
  }

  Future<String?> saveSettingsPin(String pin) async {
    final err = await _command('/api/settings_pin', query: {'pin': pin});
    if (err == null) {
      _settingsPin = pin;
      _pinSet = true;
      touchSettings();
      notifyListeners();
    }
    return err;
  }

  List<SensorPort> get ports => _current?.ports ?? const [];
  int get connectedCount => ports.where((p) => p.conn).length;

  bool isHot(double? temp) => temp != null && temp > alarmMax;
  bool isCold(double? temp) => temp != null && temp < alarmMin;
  bool isOutOfRange(double? temp) => isHot(temp) || isCold(temp);

  void setConnectionMode(ConnectionMode mode) {
    if (_mode == mode) return;
    _mode = mode;
    _clearReadings();
    notifyListeners();
    if (_state != GatewayState.disconnected) {
      connect();
    }
  }

  void setIpAddress(String ip) {
    _ipAddress = ip;
    _saveSetting('ip_address', ip);
    notifyListeners();
  }

  void setWifiCredentials(String user, String pass) {
    _wifiUser = user;
    _wifiPass = pass;
    _saveSetting('wifi_user', user);
    _saveSetting('wifi_pass', pass);
    notifyListeners();
  }

  void selectCloudDevice(String deviceId) {
    if (deviceId == _cloudSelectedDeviceId) return;
    _cloudSelectedDeviceId = deviceId;
    _saveSetting('cloud_device_id', deviceId);
    _clearReadings();
    _selectedPort = 1;
    notifyListeners();
    if (_mode == ConnectionMode.cloud && _state != GatewayState.disconnected) {
      connect();
    }
  }

  void setSelectedPort(int port) {
    _selectedPort = port;
    notifyListeners();
  }

  Future<void> connect() async {
    _state = GatewayState.connecting;
    _lastError = null;

    final gen = ++_pollGeneration;
    _isPolling = true;
    notifyListeners();

    if (_mode == ConnectionMode.cloud) {
      _startCloudPolling(gen);
    } else {
      _startWifiPolling(gen);
    }
    notifyListeners();
  }

  void disconnect() {
    _isPolling = false;
    _pollGeneration++;
    _state = GatewayState.disconnected;
    notifyListeners();
  }

  bool _isCurrent(int gen) => _isPolling && gen == _pollGeneration;

  void _pushSnapshot(TelemetrySnapshot snapshot) {
    _current = snapshot;
    _history.add(snapshot);
    if (_history.length > 50) _history.removeAt(0);
    if (snapshot.ports.isNotEmpty && snapshot.portById(_selectedPort) == null) {
      _selectedPort = snapshot.ports.first.port;
    }
    notifyListeners();
  }

  // --- Direct Wi-Fi (device /api/status) -----------------------------------

  void _startWifiPolling(int gen) async {
    while (_isCurrent(gen)) {
      try {
        final res = await _http.get(
          Uri.parse('http://$_ipAddress/api/status'),
          headers: {'Authorization': _basicAuthHeader},
        ).timeout(const Duration(seconds: 5));
        // The user may have switched device or mode while this was in flight.
        if (!_isCurrent(gen)) return;

        if (res.statusCode == 200) {
          final data = json.decode(res.body) as Map<String, dynamic>;

          _deviceId = data['deviceId']?.toString() ?? '';
          _macAddress = data['mac']?.toString() ?? '';
          _fwVersion = data['fw']?.toString() ?? '';
          _modelName = data['model']?.toString() ?? '';
          _lastSeen = DateTime.now();

          _pinSet = data['pinSet'] is bool ? data['pinSet'] as bool : null;
          if (DateTime.now().difference(_settingsTouchedAt) > _autoLock) _settingsPin = '';
          _relayState = data['relay'] == true;
          _uptimeSecs = (data['uptime'] as num?)?.toInt() ?? 0;
          if (data['logInterval'] != null) {
            _logIntervalSecs = (data['logInterval'] as num).toInt();
          }
          if (data['config'] is Map<String, dynamic>) {
            _hardwareConfig = DeviceHardwareConfig.fromJson(
              data['config'] as Map<String, dynamic>,
            );
          }
          if (data['sd'] != null) {
            final sdData = data['sd'] as Map<String, dynamic>;
            _sdCap = (sdData['cap'] as num?)?.toInt() ?? 0;
            _sdUsed = (sdData['used'] as num?)?.toInt() ?? 0;
          }
          _uplink = data['cloud'] is Map<String, dynamic>
              ? UplinkStatus.fromJson(data['cloud'] as Map<String, dynamic>)
              : null;
          // Don't yank the sliders back while they are being dragged/saved.
          final editing = _alarmEditAt != null &&
              DateTime.now().difference(_alarmEditAt!) < const Duration(seconds: 5);
          if (data['thresholds'] != null && !editing) {
            final th = data['thresholds'] as Map<String, dynamic>;
            _alarmMax = (th['max'] as num?)?.toDouble() ?? 125.0;
            _alarmMin = (th['min'] as num?)?.toDouble() ?? -55.0;
          }
          if (data['offsets'] != null) {
            final rawOffsets = data['offsets'] as List;
            _offsets = rawOffsets.map((o) => (o as num).toDouble()).toList();
          }

          final rawPorts = (data['ports'] as List?) ?? const [];
          final ports = rawPorts.map((p) {
            final m = p as Map<String, dynamic>;
            final conn = m['conn'] == true;
            return SensorPort(
              port: (m['id'] as num).toInt(),
              name: (m['name'] ?? 'Zone ${m['id']}').toString(),
              temp: conn ? (m['temp'] as num?)?.toDouble() : null,
              conn: conn,
            );
          }).toList();
          _markConnected();
          _pushSnapshot(
              TelemetrySnapshot(timestamp: DateTime.now(), ports: ports));
        } else {
          _markError(res.statusCode == 401
              ? 'Wrong device password. Update it in Settings, Connection.'
              : 'The device answered with an error (HTTP ${res.statusCode}).');
        }
      } catch (e) {
        if (!_isCurrent(gen)) return;
        _markError(friendlyNetworkError(e, cloud: false));
      }
      await Future.delayed(const Duration(seconds: 2));
    }
  }

  // --- Render Cloud Mode ---------------------------------------------------

  Future<String?> loginCloud(String baseUrl, String email, String password) async {
    final cleanUrl = normalizeCloudUrl(baseUrl);
    if (cleanUrl == null) {
      return 'Enter your server address starting with https:// (e.g. https://your-service.onrender.com)';
    }
    if (email.trim().isEmpty || password.isEmpty) return 'Enter your email and password.';
    try {
      final res = await _http
          .post(
            Uri.parse('$cleanUrl/api/auth/login'),
            headers: {'Content-Type': 'application/json'},
            body: json.encode({'email': email.trim(), 'password': password}),
          )
          // Free Render services sleep when idle and need up to a minute to wake.
          .timeout(const Duration(seconds: 75));
      if (res.statusCode >= 502 && res.statusCode <= 504) {
        return 'The server is starting up. Try again in a minute.';
      }
      final body = json.decode(res.body) as Map<String, dynamic>;
      if (res.statusCode != 200 || body['token'] == null) {
        return body['error']?.toString() ?? 'Sign-in failed (HTTP ${res.statusCode})';
      }
      final sameAccount = cleanUrl == _cloudBaseUrl && email.trim() == _cloudUserEmail;
      if (!sameAccount) _cloudSelectedDeviceId = '';
      _cloudBaseUrl = cleanUrl;
      _cloudToken = body['token'].toString();
      _cloudUserEmail = email.trim();
      _cloudDevices = [];
      _cloudAlerts = [];
      final user = body['user'] as Map<String, dynamic>? ?? const {};
      await _applyProfile(user, user['companyName']?.toString());
      await _saveSetting('cloud_base_url', _cloudBaseUrl);
      await _saveSetting('cloud_token', _cloudToken);
      await _saveSetting('cloud_email', _cloudUserEmail);
      _enterCloudSession();
      return null;
    } catch (e) {
      return friendlyNetworkError(e, cloud: true);
    }
  }

  /// GET helper for authenticated cloud calls. Signs out on 401.
  Future<Map<String, dynamic>?> _cloudGet(String path) async {
    final token = _cloudToken;
    final res = await _http.get(
      Uri.parse('$_cloudBaseUrl$path'),
      headers: {'Authorization': 'Bearer $token'},
    ).timeout(const Duration(seconds: 75));
    if (token != _cloudToken) return null; // signed out / switched account meanwhile
    if (res.statusCode == 401) {
      await _expireCloudSession();
      return null;
    }
    if (res.statusCode >= 502 && res.statusCode <= 504) {
      throw Exception('The server is starting up. Retrying automatically.');
    }
    final data = json.decode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) throw Exception(data['error']?.toString() ?? 'HTTP ${res.statusCode}');
    return data;
  }

  Future<void> refreshCloudDevices() async {
    final data = await _cloudGet('/api/devices');
    if (data == null) return;
    _cloudDevices = (data['devices'] as List? ?? const [])
        .map((d) => CloudDeviceSummary.fromJson(d as Map<String, dynamic>))
        .toList();
    // First run, or the selected device was deleted / moved to another company.
    if (selectedCloudDevice == null) {
      _cloudSelectedDeviceId = _cloudDevices.isEmpty ? '' : _cloudDevices.first.deviceId;
      _clearReadings();
      unawaited(_saveSetting('cloud_device_id', _cloudSelectedDeviceId));
    }
    notifyListeners();
  }

  Future<void> refreshCloudAlerts() async {
    final data = await _cloudGet('/api/alerts');
    if (data == null) return;
    _cloudAlerts = (data['alerts'] as List? ?? const [])
        .map((a) => CloudAlert.fromJson(a as Map<String, dynamic>))
        .toList();
    notifyListeners();
  }

  Future<String?> acknowledgeAlert(int id) async {
    try {
      final res = await _http.post(
        Uri.parse('$_cloudBaseUrl/api/alerts/$id/ack'),
        headers: {'Authorization': 'Bearer $_cloudToken'},
      ).timeout(const Duration(seconds: 20));
      if (res.statusCode == 401) {
        await _expireCloudSession();
        return 'Your session has expired.';
      }
      if (res.statusCode != 200) {
        return (json.decode(res.body) as Map)['error']?.toString() ?? 'HTTP ${res.statusCode}';
      }
      await refreshCloudAlerts();
      return null;
    } catch (e) {
      return friendlyNetworkError(e, cloud: true);
    }
  }

  void _startCloudPolling(int gen) async {
    if (_cloudBaseUrl.isEmpty || _cloudToken.isEmpty) {
      _markError('Sign in to your cloud account first.');
      return;
    }
    while (_isCurrent(gen)) {
      try {
        await Future.wait([refreshCloudDevices(), refreshCloudAlerts()]);
        if (!_isCurrent(gen)) return;
        final device = selectedCloudDevice;
        if (device != null) {
          final data = await _cloudGet(
              '/api/telemetry?deviceId=${Uri.encodeComponent(device.deviceId)}&limit=50');
          if (!_isCurrent(gen) || data == null) return;
          _deviceId = device.deviceId;
          _modelName = device.model;
          _fwVersion = device.fwVersion;
          _macAddress = device.mac;
          _lastSeen = device.lastSeenAt;
          final readings = (data['readings'] as List?) ?? const [];
          final snapshots = readings.reversed
              .map((r) => _snapshotFromCloud(r as Map<String, dynamic>))
              .toList();
          _history
            ..clear()
            ..addAll(snapshots);
          _current = snapshots.isEmpty ? null : snapshots.last;
          if (_current != null &&
              _current!.ports.isNotEmpty &&
              _current!.portById(_selectedPort) == null) {
            _selectedPort = _current!.ports.first.port;
          }
        }
        _markConnected();
        notifyListeners();
      } catch (e) {
        if (!_isCurrent(gen)) return;
        final text = e.toString();
        _markError(text.startsWith('Exception: ')
            ? text.substring('Exception: '.length)
            : friendlyNetworkError(e, cloud: true));
      }
      await Future.delayed(const Duration(seconds: 15));
    }
  }

  TelemetrySnapshot _snapshotFromCloud(Map<String, dynamic> r) {
    final rawSensors = (r['sensors'] as List?) ?? const [];
    final ports = <SensorPort>[];
    for (int i = 0; i < rawSensors.length; i++) {
      final m = rawSensors[i] as Map<String, dynamic>;
      final conn = m['conn'] == true;
      final port = (m['port'] as num?)?.toInt() ?? (i + 1);
      ports.add(SensorPort(
        port: port,
        name: (m['name'] ?? 'Zone $port').toString(),
        temp: conn ? (m['temp'] as num?)?.toDouble() : null,
        conn: conn,
      ));
    }
    final ts = DateTime.tryParse(r['createdAt']?.toString() ?? '') ??
        DateTime.tryParse(r['timestamp']?.toString() ?? '') ??
        DateTime.now();
    return TelemetrySnapshot(timestamp: ts.toLocal(), ports: ports);
  }

  void _markConnected() {
    if (_state != GatewayState.connected) {
      _state = GatewayState.connected;
      _lastError = null;
    }
  }

  void _markError(String message) {
    if (_state == GatewayState.disconnected) return;
    if (_state == GatewayState.error && _lastError == message) return;
    _lastError = message;
    _state = GatewayState.error;
    notifyListeners();
  }

  // --- Direct board commands -------------------------------------------------

  /// Sends a command to the board. Returns the decoded JSON reply; throws a
  /// [BoardException] with a readable message on any failure.
  Future<Map<String, dynamic>> _board(
    String method,
    String path, {
    Map<String, String>? query,
    Object? jsonBody,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    if (isCloudMode) {
      throw BoardException('Connect to the device over Wi-Fi to do this.');
    }
    final http.Response res;
    try {
      final uri = Uri.parse('http://$_ipAddress$path')
          .replace(queryParameters: (query == null || query.isEmpty) ? null : query);
      final headers = {
        'Authorization': _basicAuthHeader,
        if (_settingsPin.isNotEmpty) 'X-Settings-Pin': _settingsPin,
        if (jsonBody != null) 'Content-Type': 'application/json',
      };
      res = await (method == 'GET'
              ? _http.get(uri, headers: headers)
              : _http.post(uri, headers: headers, body: jsonBody == null ? null : json.encode(jsonBody)))
          .timeout(timeout);
    } catch (e) {
      throw BoardException(friendlyNetworkError(e, cloud: false));
    }
    Map<String, dynamic> data = const {};
    try {
      final decoded = json.decode(res.body);
      if (decoded is Map<String, dynamic>) data = decoded;
    } catch (_) {
      // Some replies (e.g. 401) are plain text.
    }
    if (res.statusCode == 401) throw BoardException('Wrong device password. Update it in Settings, Connection.');
    if (data['code'] == 'pin' && _settingsPin.isNotEmpty) {
      _settingsPin = '';
      notifyListeners();
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw BoardException((data['msg'] ?? data['error'])?.toString() ??
          'The device refused the request (HTTP ${res.statusCode}).');
    }
    return data;
  }

  /// Like [_board] for fire-and-report actions: null on success, else a message.
  Future<String?> _command(String path, {Map<String, String>? query, Object? jsonBody}) async {
    try {
      await _board('POST', path, query: query, jsonBody: jsonBody);
      return null;
    } on BoardException catch (e) {
      return e.message;
    }
  }

  Future<String?> saveDeviceConfig({
    required int sensors,
    required List<int> sensorPins,
    required List<int> ledPins,
    required int relayPin,
    required bool relayActiveLow,
    required int buzzerPin,
    required bool autoUpdate,
    bool reboot = true,
  }) async {
    try {
      final data = await _board('POST', '/api/device_config', query: {
        'sensors': sensors.toString(),
        'sensor_pins': sensorPins.join(','),
        'led_pins': ledPins.join(','),
        'relay_pin': relayPin.toString(),
        'relay_active_low': relayActiveLow ? '1' : '0',
        'buzzer_pin': buzzerPin.toString(),
        'auto_update': autoUpdate ? '1' : '0',
        'reboot': reboot ? '1' : '0',
      });
      if (data['config'] is Map<String, dynamic>) {
        _hardwareConfig = DeviceHardwareConfig.fromJson(data['config'] as Map<String, dynamic>);
        notifyListeners();
      }
      return null;
    } on BoardException catch (e) {
      return e.message;
    }
  }

  /// Waits for the board to answer again after a reboot.
  Future<bool> waitForBoard({Duration timeout = const Duration(seconds: 60)}) async {
    final deadline = DateTime.now().add(timeout);
    await Future.delayed(_scanPollInterval * 4); // let it actually go down first
    while (DateTime.now().isBefore(deadline)) {
      try {
        await _board('GET', '/api/status', timeout: const Duration(seconds: 3));
        return true;
      } on BoardException {
        await Future.delayed(_scanPollInterval * 2);
      }
    }
    return false;
  }

  Future<String?> saveCloudUplink({
    required String url,
    required String deviceId,
    String? deviceKey,
  }) async {
    final key = deviceKey?.trim() ?? '';
    return _command('/api/cloud_config', query: {
      'url': url.trim(),
      'device_id': deviceId.trim(),
      if (key.isNotEmpty) 'device_key': key,
    });
  }

  /// Scans candidate GPIOs for DS18B20 probes. Firmware 1.3+ scans in the
  /// background (start, then poll); 1.2 answered the POST with the result.
  Future<ProbeScanResult> scanForProbes({bool includeOutputs = false}) async {
    var data = await _board(
      'POST',
      '/api/pin_scan',
      query: includeOutputs ? {'all': '1'} : null,
      timeout: const Duration(seconds: 20),
    );
    int failures = 0;
    for (int i = 0; data['status'] == 'scanning'; i++) {
      if (i >= 40) throw BoardException('The scan did not finish. Please try again.');
      await Future.delayed(_scanPollInterval);
      try {
        data = await _board('GET', '/api/pin_scan');
        failures = 0;
      } on BoardException {
        if (++failures >= 5) rethrow; // tolerate a few dropped Wi-Fi packets
      }
    }
    if (data['status'] == 'idle') {
      throw BoardException('The device restarted during the scan. Please try again.');
    }
    return ProbeScanResult(
      found: (data['found'] as List? ?? const [])
          .map((m) => ScannedProbe.fromJson(m as Map<String, dynamic>))
          .toList(),
      skipped: (data['skipped'] as List? ?? const []).map((p) => (p as num).toInt()).toList(),
    );
  }

  Future<String?> testGpioPin(int pin, {String mode = 'blink'}) =>
      _command('/api/pin_test', query: {'pin': '$pin', 'mode': mode});

  Future<String?> triggerUpdateCheck() => _command('/api/check_update');

  Future<String?> toggleRelay() async {
    final previous = _relayState;
    _relayState = !previous;
    notifyListeners();
    try {
      final data = await _board('POST', '/api/relay', query: {'state': _relayState ? '1' : '0'});
      _relayState = data['relay'] == true;
      return null;
    } on BoardException catch (e) {
      _relayState = previous; // never show a state the relay isn't in
      return e.message;
    } finally {
      notifyListeners();
    }
  }

  Future<String?> testBuzzer() => _command('/api/buzzer');

  /// Moves the alarm sliders locally; nothing is sent until [saveAlarmRules].
  void previewAlarmRules(double maxT, double minT) {
    _alarmEditAt = DateTime.now();
    _alarmMax = maxT;
    _alarmMin = minT;
    notifyListeners();
  }

  Future<String?> saveAlarmRules(double maxT, double minT) async {
    previewAlarmRules(maxT, minT);
    final err = await _command('/api/thresholds',
        query: {'max': maxT.toStringAsFixed(1), 'min': minT.toStringAsFixed(1)});
    if (err == null) {
      unawaited(_saveSetting('alarm_max', maxT));
      unawaited(_saveSetting('alarm_min', minT));
    } else {
      _alarmEditAt = null; // let the next poll restore the device's real limits
    }
    return err;
  }

  Future<String?> saveLogInterval(int secs) async {
    try {
      final data = await _board('POST', '/api/log_interval', query: {'val': '$secs'});
      _logIntervalSecs = (data['interval'] as num?)?.toInt() ?? secs;
      notifyListeners();
      return null;
    } on BoardException catch (e) {
      return e.message;
    }
  }

  Future<String?> saveOffset(int portId, double offsetVal) async {
    final err = await _command('/api/offset', query: {'id': '$portId', 'val': '$offsetVal'});
    if (err == null && portId >= 1 && portId <= _offsets.length) {
      _offsets[portId - 1] = offsetVal;
      notifyListeners();
    }
    return err;
  }

  Future<String?> renamePort(int portId, String newName) =>
      _command('/api/rename', query: {'id': '$portId', 'name': newName});

  Future<String?> clearSDLog() async {
    final err = await _command('/api/sd/clear');
    if (err == null) {
      _sdUsed = 0;
      notifyListeners();
    }
    return err;
  }

  Future<String?> syncTime() {
    final now = DateTime.now();
    return _command('/api/sync_time', jsonBody: {
      'unixtime': now.millisecondsSinceEpoch ~/ 1000,
      'tz_offset': now.timeZoneOffset.inSeconds,
    });
  }

  Future<String?> rebootHub() => _command('/api/reboot');

  Future<String?> saveWifiConfig(String ssid, String pass) =>
      _command('/api/wifi', query: {'ssid': ssid, 'pass': pass});

  /// Changes the board's own admin password and keeps using the new one.
  Future<String?> changeBoardPassword(String newPassword) async {
    final err = await _command('/api/admin_password', query: {'password': newPassword});
    if (err == null) setWifiCredentials(_wifiUser, newPassword);
    return err;
  }
}

class BoardException implements Exception {
  final String message;
  BoardException(this.message);
  @override
  String toString() => message;
}

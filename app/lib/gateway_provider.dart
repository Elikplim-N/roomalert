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

  ScannedProbe({required this.pin, required this.count, this.temp});
}

class CloudDeviceSummary {
  final String deviceId;
  final String name;
  final String location;
  final String model;
  final String fwVersion;
  final String companyName;
  final bool online;

  CloudDeviceSummary({
    required this.deviceId,
    required this.name,
    required this.location,
    required this.model,
    required this.fwVersion,
    required this.companyName,
    required this.online,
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
  int _uptimeSecs = 0;
  int _sdCap = 0;
  int _sdUsed = 0;
  double _alarmMax = 25.0;
  double _alarmMin = 10.0;
  List<double> _offsets = List.filled(maxSensors, 0.0);
  int _logIntervalSecs = 30;

  bool get relayState => _relayState;
  int get uptimeSecs => _uptimeSecs;
  int get sdCap => _sdCap;
  int get sdUsed => _sdUsed;
  double get alarmMax => _alarmMax;
  double get alarmMin => _alarmMin;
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

  GatewayProvider() {
    _loadSettings();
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
      final savedMode = prefs.getString('connection_mode');
      if (savedMode == 'cloud' && _cloudBaseUrl.isNotEmpty && _cloudToken.isNotEmpty) {
        _mode = ConnectionMode.cloud;
      }
      notifyListeners();
    } catch (e) {
      debugPrint('Error loading settings: $e');
    }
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

  List<SensorPort> get ports => _current?.ports ?? const [];
  int get connectedCount => ports.where((p) => p.conn).length;

  bool isHot(double? temp) => temp != null && temp > _alarmMax;
  bool isCold(double? temp) => temp != null && temp < _alarmMin;
  bool isOutOfRange(double? temp) => isHot(temp) || isCold(temp);

  void setConnectionMode(ConnectionMode mode) {
    if (_mode == mode) return;
    _mode = mode;
    _saveSetting('connection_mode', mode == ConnectionMode.cloud ? 'cloud' : 'lan');
    _history.clear();
    _current = null;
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

  void setCloudBaseUrl(String url) {
    _cloudBaseUrl = url.trim().replaceAll(RegExp(r'/+$'), '');
    _saveSetting('cloud_base_url', _cloudBaseUrl);
    notifyListeners();
  }

  void selectCloudDevice(String deviceId) {
    _cloudSelectedDeviceId = deviceId;
    _saveSetting('cloud_device_id', deviceId);
    _history.clear();
    _current = null;
    notifyListeners();
    if (_mode == ConnectionMode.cloud && _state != GatewayState.disconnected) {
      connect();
    }
  }

  void setSelectedPort(int port) {
    _selectedPort = port;
    notifyListeners();
  }

  Future<void> saveLogInterval(int secs) async {
    _logIntervalSecs = secs;
    notifyListeners();
    try {
      final res = await http.post(
        Uri.parse('http://$_ipAddress/api/log_interval?val=$secs'),
        headers: {'Authorization': _basicAuthHeader},
      ).timeout(const Duration(seconds: 3));
      if (res.statusCode == 200) {
        final data = json.decode(res.body) as Map<String, dynamic>;
        if (data['interval'] != null) {
          _logIntervalSecs = (data['interval'] as num).toInt();
        }
      }
    } catch (e) {
      debugPrint('Error saving logging interval: $e');
    }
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
    if (_selectedPort > snapshot.ports.length && snapshot.ports.isNotEmpty) {
      _selectedPort = snapshot.ports.first.port;
    }
    notifyListeners();
  }

  // --- Direct Wi-Fi (device /api/status) -----------------------------------

  void _startWifiPolling(int gen) async {
    while (_isCurrent(gen)) {
      try {
        final res = await http.get(
          Uri.parse('http://$_ipAddress/api/status'),
          headers: {'Authorization': _basicAuthHeader},
        ).timeout(const Duration(seconds: 3));

        if (res.statusCode == 200) {
          final data = json.decode(res.body) as Map<String, dynamic>;

          _deviceId = data['deviceId']?.toString() ?? '';
          _macAddress = data['mac']?.toString() ?? '';
          _fwVersion = data['fw']?.toString() ?? '';
          _modelName = data['model']?.toString() ?? '';
          _lastSeen = DateTime.now();

          _relayState = data['relay'] == true;
          _uptimeSecs = data['uptime'] as int? ?? 0;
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
          if (data['thresholds'] != null) {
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
          _markError('HTTP ${res.statusCode}');
        }
      } catch (e) {
        _markError(e.toString());
      }
      await Future.delayed(const Duration(seconds: 2));
    }
  }

  // --- Render Cloud Mode ---------------------------------------------------

  Future<String?> loginCloud(String baseUrl, String email, String password) async {
    final cleanUrl = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (cleanUrl.isEmpty) return 'Enter your Render server URL (e.g. https://roomalert-cloud.onrender.com)';
    try {
      final res = await http
          .post(
            Uri.parse('$cleanUrl/api/auth/login'),
            headers: {'Content-Type': 'application/json'},
            body: json.encode({'email': email.trim(), 'password': password}),
          )
          .timeout(const Duration(seconds: 12));
      final body = json.decode(res.body) as Map<String, dynamic>;
      if (res.statusCode != 200 || body['token'] == null) {
        return body['error']?.toString() ?? 'Login failed (HTTP ${res.statusCode})';
      }
      _cloudBaseUrl = cleanUrl;
      _cloudToken = body['token'].toString();
      _cloudUserEmail = email.trim();
      await _saveSetting('cloud_base_url', _cloudBaseUrl);
      await _saveSetting('cloud_token', _cloudToken);
      await _saveSetting('cloud_email', _cloudUserEmail);
      await refreshCloudDevices();
      _mode = ConnectionMode.cloud;
      await _saveSetting('connection_mode', 'cloud');
      notifyListeners();
      connect();
      return null;
    } catch (e) {
      return 'Connection failed: $e';
    }
  }

  Future<void> refreshCloudDevices() async {
    if (_cloudBaseUrl.isEmpty || _cloudToken.isEmpty) return;
    try {
      final res = await http.get(
        Uri.parse('$_cloudBaseUrl/api/devices'),
        headers: {'Authorization': 'Bearer $_cloudToken'},
      ).timeout(const Duration(seconds: 10));
      if (res.statusCode == 200) {
        final data = json.decode(res.body) as Map<String, dynamic>;
        final list = (data['devices'] as List? ?? const [])
            .map((d) => CloudDeviceSummary.fromJson(d as Map<String, dynamic>))
            .toList();
        _cloudDevices = list;
        if (_cloudSelectedDeviceId.isEmpty && list.isNotEmpty) {
          _cloudSelectedDeviceId = list.first.deviceId;
          _saveSetting('cloud_device_id', _cloudSelectedDeviceId);
        }
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Error fetching cloud devices: $e');
    }
  }

  void _startCloudPolling(int gen) async {
    if (_cloudBaseUrl.isEmpty || _cloudToken.isEmpty) {
      _markError('Sign in to your Render Cloud server first.');
      return;
    }
    await refreshCloudDevices();
    while (_isCurrent(gen)) {
      try {
        if (_cloudSelectedDeviceId.isEmpty) {
          _markError('No devices registered in your Render Cloud account yet.');
          await Future.delayed(const Duration(seconds: 10));
          await refreshCloudDevices();
          continue;
        }
        final res = await http.get(
          Uri.parse(
              '$_cloudBaseUrl/api/telemetry?deviceId=${Uri.encodeComponent(_cloudSelectedDeviceId)}&limit=50'),
          headers: {'Authorization': 'Bearer $_cloudToken'},
        ).timeout(const Duration(seconds: 10));

        if (res.statusCode == 200) {
          final data = json.decode(res.body) as Map<String, dynamic>;
          final readings = (data['readings'] as List?) ?? const [];

          // Populate metadata from selected cloud device summary
          for (final d in _cloudDevices) {
            if (d.deviceId == _cloudSelectedDeviceId) {
              _deviceId = d.deviceId;
              _modelName = d.model;
              _fwVersion = d.fwVersion;
              break;
            }
          }

          final snapshots = readings.reversed.map((r) {
            final rm = r as Map<String, dynamic>;
            final rawSensors = (rm['sensors'] as List?) ?? const [];
            final ports = rawSensors.asMap().entries.map((entry) {
              final idx = entry.key;
              final sm = entry.value as Map<String, dynamic>;
              final conn = sm['conn'] == true;
              final portNum = (sm['port'] as num?)?.toInt() ?? (idx + 1);
              return SensorPort(
                port: portNum,
                name: (sm['name'] ?? 'Zone $portNum').toString(),
                temp: conn ? (sm['temp'] as num?)?.toDouble() : null,
                conn: conn,
              );
            }).toList();
            final ts = DateTime.tryParse(rm['timestamp']?.toString() ?? '') ??
                DateTime.now();
            return TelemetrySnapshot(timestamp: ts, ports: ports);
          }).toList();

          _history
            ..clear()
            ..addAll(snapshots);
          if (snapshots.isNotEmpty) {
            _current = snapshots.last;
            _lastSeen = snapshots.last.timestamp;
            if (_selectedPort > _current!.ports.length &&
                _current!.ports.isNotEmpty) {
              _selectedPort = _current!.ports.first.port;
            }
          }
          _markConnected();
          notifyListeners();
        } else {
          _markError('Cloud HTTP ${res.statusCode}');
        }
      } catch (e) {
        _markError(e.toString());
      }
      await Future.delayed(const Duration(seconds: 10));
    }
  }

  void _markConnected() {
    if (_state != GatewayState.connected) {
      _state = GatewayState.connected;
      _lastError = null;
    }
  }

  void _markError(String message) {
    _lastError = message;
    if (_state == GatewayState.connected || _state == GatewayState.connecting) {
      _state = GatewayState.error;
      notifyListeners();
    }
  }

  // --- ESP32 Hardware Pin Config & Discovery -------------------------------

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
      final uri = Uri.parse('http://$_ipAddress/api/device_config').replace(
        queryParameters: {
          'sensors': sensors.toString(),
          'sensor_pins': sensorPins.join(','),
          'led_pins': ledPins.join(','),
          'relay_pin': relayPin.toString(),
          'relay_active_low': relayActiveLow ? '1' : '0',
          'buzzer_pin': buzzerPin.toString(),
          'auto_update': autoUpdate ? '1' : '0',
          'reboot': reboot ? '1' : '0',
        },
      );
      final res = await http.post(
        uri,
        headers: {'Authorization': _basicAuthHeader},
      ).timeout(const Duration(seconds: 5));
      if (res.statusCode == 200) {
        final data = json.decode(res.body) as Map<String, dynamic>;
        if (data['config'] is Map<String, dynamic>) {
          _hardwareConfig = DeviceHardwareConfig.fromJson(
            data['config'] as Map<String, dynamic>,
          );
          notifyListeners();
        }
        return null;
      }
      final data = json.decode(res.body) as Map<String, dynamic>;
      return data['msg']?.toString() ?? 'Failed (HTTP ${res.statusCode})';
    } catch (e) {
      return 'Could not reach device: $e';
    }
  }

  Future<String?> saveCloudUplink({
    required String url,
    required String deviceId,
    String? deviceKey,
  }) async {
    try {
      final params = <String, String>{
        'url': url.trim(),
        'device_id': deviceId.trim(),
      };
      if (deviceKey != null && deviceKey.trim().isNotEmpty) {
        params['device_key'] = deviceKey.trim();
      }
      final uri = Uri.parse('http://$_ipAddress/api/cloud_config')
          .replace(queryParameters: params);
      final res = await http.post(
        uri,
        headers: {'Authorization': _basicAuthHeader},
      ).timeout(const Duration(seconds: 5));
      if (res.statusCode == 200) {
        return null;
      }
      return 'Failed (HTTP ${res.statusCode})';
    } catch (e) {
      return 'Could not reach device: $e';
    }
  }

  Future<List<ScannedProbe>> scanForProbes() async {
    final res = await http.post(
      Uri.parse('http://$_ipAddress/api/pin_scan'),
      headers: {'Authorization': _basicAuthHeader},
    ).timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      throw Exception('Scan failed (HTTP ${res.statusCode})');
    }
    final data = json.decode(res.body) as Map<String, dynamic>;
    final raw = (data['found'] as List?) ?? const [];
    return raw.map((item) {
      final m = item as Map<String, dynamic>;
      return ScannedProbe(
        pin: (m['pin'] as num).toInt(),
        count: (m['count'] as num?)?.toInt() ?? 1,
        temp: (m['temp'] as num?)?.toDouble(),
      );
    }).toList();
  }

  Future<String?> testGpioPin(int pin, {String mode = 'blink'}) async {
    try {
      final res = await http.post(
        Uri.parse('http://$_ipAddress/api/pin_test?pin=$pin&mode=$mode'),
        headers: {'Authorization': _basicAuthHeader},
      ).timeout(const Duration(seconds: 4));
      if (res.statusCode == 200) return null;
      final data = json.decode(res.body) as Map<String, dynamic>;
      return data['msg']?.toString() ?? 'Pin test failed (HTTP ${res.statusCode})';
    } catch (e) {
      return 'Pin test error: $e';
    }
  }

  Future<String?> triggerUpdateCheck() async {
    try {
      final res = await http.post(
        Uri.parse('http://$_ipAddress/api/check_update'),
        headers: {'Authorization': _basicAuthHeader},
      ).timeout(const Duration(seconds: 4));
      return res.statusCode == 200 ? null : 'HTTP ${res.statusCode}';
    } catch (e) {
      return e.toString();
    }
  }

  // --- ESP32 Hardware Remote Actions --------------------------------------

  Future<void> toggleRelay() async {
    _relayState = !_relayState;
    notifyListeners();
    try {
      final stateVal = _relayState ? '1' : '0';
      final res = await http.post(
        Uri.parse('http://$_ipAddress/api/relay?state=$stateVal'),
        headers: {'Authorization': _basicAuthHeader},
      ).timeout(const Duration(seconds: 3));
      if (res.statusCode == 200) {
        final data = json.decode(res.body) as Map<String, dynamic>;
        _relayState = data['relay'] == true;
      }
    } catch (e) {
      debugPrint('Error toggling relay: $e');
    }
    notifyListeners();
  }

  Future<void> testBuzzer() async {
    try {
      await http.post(
        Uri.parse('http://$_ipAddress/api/buzzer'),
        headers: {'Authorization': _basicAuthHeader},
      ).timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('Error testing buzzer: $e');
    }
  }

  Future<void> saveAlarmRules(double maxT, double minT) async {
    _alarmMax = maxT;
    _alarmMin = minT;
    _saveSetting('alarm_max', maxT);
    _saveSetting('alarm_min', minT);
    notifyListeners();
    try {
      await http.post(
        Uri.parse('http://$_ipAddress/api/thresholds?max=$maxT&min=$minT'),
        headers: {'Authorization': _basicAuthHeader},
      ).timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('Error saving thresholds: $e');
    }
  }

  Future<void> saveOffset(int portId, double offsetVal) async {
    if (portId >= 1 && portId <= _offsets.length) {
      _offsets[portId - 1] = offsetVal;
      notifyListeners();
    }
    try {
      await http.post(
        Uri.parse('http://$_ipAddress/api/offset?id=$portId&val=$offsetVal'),
        headers: {'Authorization': _basicAuthHeader},
      ).timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('Error saving offset: $e');
    }
  }

  Future<void> renamePort(int portId, String newName) async {
    try {
      await http.post(
        Uri.parse('http://$_ipAddress/api/rename?id=$portId&name=${Uri.encodeComponent(newName)}'),
        headers: {'Authorization': _basicAuthHeader},
      ).timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('Error renaming port: $e');
    }
  }

  Future<void> clearSDLog() async {
    _sdUsed = 0;
    notifyListeners();
    try {
      await http.post(
        Uri.parse('http://$_ipAddress/api/sd/clear'),
        headers: {'Authorization': _basicAuthHeader},
      ).timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('Error clearing SD log: $e');
    }
  }

  Future<void> syncTime() async {
    try {
      final epoch = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final tzOffset = DateTime.now().timeZoneOffset.inSeconds;
      await http.post(
        Uri.parse('http://$_ipAddress/api/sync_time'),
        headers: {
          'Authorization': _basicAuthHeader,
          'Content-Type': 'application/json',
        },
        body: json.encode({
          'unixtime': epoch,
          'tz_offset': tzOffset,
        }),
      ).timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('Error syncing clock: $e');
    }
  }

  Future<void> rebootHub() async {
    try {
      await http.post(
        Uri.parse('http://$_ipAddress/api/reboot'),
        headers: {'Authorization': _basicAuthHeader},
      ).timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('Error rebooting hub: $e');
    }
  }

  Future<void> saveWifiConfig(String ssid, String pass) async {
    try {
      await http.post(
        Uri.parse(
            'http://$_ipAddress/api/wifi?ssid=${Uri.encodeComponent(ssid)}&pass=${Uri.encodeComponent(pass)}'),
        headers: {'Authorization': _basicAuthHeader},
      ).timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('Error saving Wi-Fi: $e');
    }
  }
}

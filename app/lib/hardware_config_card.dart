import 'package:flutter/material.dart';
import 'gateway_provider.dart';

const _cardBg = Colors.white;
const _borderColor = Color(0xFFE2E8F0);
const _accent = Color(0xFF10B981);
const _danger = Color(0xFFEF4444);
const _slate = Color(0xFF1E293B);
const _muted = Color(0xFF64748B);

class _BoardPreset {
  final String label;
  final int sensors;
  final List<int> sensorPins;
  final List<int> ledPins;
  final int relayPin;
  final bool relayActiveLow;
  final int buzzerPin;

  const _BoardPreset({
    required this.label,
    required this.sensors,
    required this.sensorPins,
    required this.ledPins,
    required this.relayPin,
    required this.relayActiveLow,
    required this.buzzerPin,
  });
}

const _presets = [
  _BoardPreset(
    label: '2W Mini (LEDs 2,15)',
    sensors: 2,
    sensorPins: [13, 14, 27, 16, 4, 17],
    ledPins: [2, 15, 3, 26, 25, 12],
    relayPin: 33,
    relayActiveLow: true,
    buzzerPin: 32,
  ),
  _BoardPreset(
    label: '2W Classic (LEDs 26,25)',
    sensors: 2,
    sensorPins: [13, 14, 27, 16, 4, 17],
    ledPins: [26, 25, 15, 2, 3, 12],
    relayPin: -1,
    relayActiveLow: true,
    buzzerPin: 32,
  ),
  _BoardPreset(
    label: '5W Standard',
    sensors: 5,
    sensorPins: [13, 14, 27, 16, 4, 17],
    ledPins: [2, 3, 15, 26, 25, 12],
    relayPin: 33,
    relayActiveLow: true,
    buzzerPin: 32,
  ),
  _BoardPreset(
    label: '6W Standard (4,17)',
    sensors: 6,
    sensorPins: [13, 14, 27, 16, 4, 17],
    ledPins: [2, 3, 15, 26, 25, 12],
    relayPin: 33,
    relayActiveLow: true,
    buzzerPin: 32,
  ),
  _BoardPreset(
    label: '6W Legacy (17,4)',
    sensors: 6,
    sensorPins: [13, 14, 27, 16, 17, 4],
    ledPins: [2, 3, 15, 26, 25, 12],
    relayPin: 33,
    relayActiveLow: true,
    buzzerPin: 32,
  ),
];

/// Full runtime pin configurator + probe scanner + pin tester for deployed
/// boards whose exact wiring isn't known in advance.
class HardwarePinConfigCard extends StatefulWidget {
  final GatewayProvider gateway;
  const HardwarePinConfigCard({super.key, required this.gateway});

  @override
  State<HardwarePinConfigCard> createState() => _HardwarePinConfigCardState();
}

class _HardwarePinConfigCardState extends State<HardwarePinConfigCard> {
  late int _sensors;
  late List<int> _sensorPins;
  late List<int> _ledPins;
  late int _relayPin;
  late bool _relayActiveLow;
  late int _buzzerPin;
  late bool _autoUpdate;

  bool _dirty = false;
  bool _saving = false;
  bool _scanning = false;
  List<ScannedProbe> _scanned = [];
  int _finderPin = 2;
  String _finderMode = 'blink';

  @override
  void initState() {
    super.initState();
    _syncFromGateway();
  }

  @override
  void didUpdateWidget(covariant HardwarePinConfigCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dirty) {
      _syncFromGateway();
    }
  }

  void _syncFromGateway() {
    final c = widget.gateway.hardwareConfig;
    _sensors = c.sensors;
    _sensorPins = List<int>.from(c.sensorPins);
    _ledPins = List<int>.from(c.ledPins);
    _relayPin = c.relayPin;
    _relayActiveLow = c.relayActiveLow;
    _buzzerPin = c.buzzerPin;
    _autoUpdate = c.autoUpdate;
  }

  String? _validateDuplicates() {
    final used = <int, String>{};
    String? add(int pin, String label) {
      if (pin < 0) return null;
      if (used.containsKey(pin)) {
        return 'GPIO $pin is assigned to both ${used[pin]} and $label';
      }
      used[pin] = label;
      return null;
    }

    for (int i = 0; i < _sensors; i++) {
      final err1 = add(_sensorPins[i], 'Probe ${i + 1}');
      if (err1 != null) return err1;
      final err2 = add(_ledPins[i], 'Zone ${i + 1} LED');
      if (err2 != null) return err2;
    }
    final errR = add(_relayPin, 'Relay');
    if (errR != null) return errR;
    final errB = add(_buzzerPin, 'Buzzer');
    if (errB != null) return errB;
    return null;
  }

  void _applyPreset(_BoardPreset p) {
    setState(() {
      _dirty = true;
      _sensors = p.sensors;
      _sensorPins = List<int>.from(p.sensorPins);
      _ledPins = List<int>.from(p.ledPins);
      _relayPin = p.relayPin;
      _relayActiveLow = p.relayActiveLow;
      _buzzerPin = p.buzzerPin;
    });
  }

  Future<void> _runScan() async {
    setState(() {
      _scanning = true;
      _scanned = [];
    });
    try {
      final results = await widget.gateway.scanForProbes();
      if (!mounted) return;
      setState(() => _scanned = results);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(results.isEmpty
              ? 'No DS18B20 probes responded on any candidate GPIO.'
              : 'Found ${results.length} probe pin(s)!'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Probe scan failed: $e'), behavior: SnackBarBehavior.floating),
      );
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _testPin(int pin, {String mode = 'blink'}) async {
    if (pin < 0) return;
    final err = await widget.gateway.testGpioPin(pin, mode: mode);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(err ?? 'Pulsing GPIO $pin ($mode) for 1.5s...'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _save() async {
    final conflict = _validateDuplicates();
    if (conflict != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(conflict), backgroundColor: _danger, behavior: SnackBarBehavior.floating),
      );
      return;
    }
    setState(() => _saving = true);
    final err = await widget.gateway.saveDeviceConfig(
      sensors: _sensors,
      sensorPins: _sensorPins,
      ledPins: _ledPins,
      relayPin: _relayPin,
      relayActiveLow: _relayActiveLow,
      buzzerPin: _buzzerPin,
      autoUpdate: _autoUpdate,
      reboot: true,
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (err == null) _dirty = false;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(err ?? 'Pin layout saved to NVS + SD! Device is rebooting...'),
        backgroundColor: err == null ? _accent : _danger,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final conflict = _validateDuplicates();
    final isCloud = widget.gateway.isCloudMode;

    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Hardware Pin Mapping & Discovery',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: _slate),
                    ),
                    SizedBox(height: 3),
                    Text(
                      'Configure probe, LED, relay, and buzzer GPIOs directly after flashing any board. Saved to permanent NVS memory + SD.',
                      style: TextStyle(fontSize: 11, color: _muted),
                    ),
                  ],
                ),
              ),
              if (_dirty)
                TextButton(
                  onPressed: () => setState(() {
                    _dirty = false;
                    _syncFromGateway();
                  }),
                  child: const Text('Reset'),
                ),
            ],
          ),
          if (isCloud) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFFFFBEB),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFFFDE68A)),
              ),
              child: const Text(
                'Switch to Direct LAN/AP Mode to configure GPIO pins or run hardware pin discovery on a local board.',
                style: TextStyle(fontSize: 12, color: Color(0xFF92400E)),
              ),
            ),
          ] else ...[
            const SizedBox(height: 16),
            const Text('Quick Board Presets', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: _slate)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _presets
                  .map((p) => ActionChip(
                        label: Text(p.label, style: const TextStyle(fontSize: 11)),
                        backgroundColor: const Color(0xFFF8FAFC),
                        side: const BorderSide(color: _borderColor),
                        onPressed: () => _applyPreset(p),
                      ))
                  .toList(),
            ),
            const Divider(color: _borderColor, height: 28),

            // Auto-scan + Pin Finder tools
            Wrap(
              spacing: 12,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _accent.withOpacity(0.1),
                    foregroundColor: _accent,
                    elevation: 0,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: _scanning ? null : _runScan,
                  icon: _scanning
                      ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.radar, size: 16),
                  label: Text(_scanning ? 'Scanning GPIOs...' : 'Auto-Scan Probes',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Pin Tester: ', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    DropdownButton<int>(
                      value: _finderPin,
                      underline: const SizedBox(),
                      items: allowedEsp32Pins
                          .map((p) => DropdownMenuItem(value: p, child: Text('GPIO $p', style: const TextStyle(fontSize: 12))))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _finderPin = v);
                      },
                    ),
                    const SizedBox(width: 6),
                    DropdownButton<String>(
                      value: _finderMode,
                      underline: const SizedBox(),
                      items: const [
                        DropdownMenuItem(value: 'blink', child: Text('Blink', style: TextStyle(fontSize: 12))),
                        DropdownMenuItem(value: 'high', child: Text('HIGH', style: TextStyle(fontSize: 12))),
                        DropdownMenuItem(value: 'low', child: Text('LOW', style: TextStyle(fontSize: 12))),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _finderMode = v);
                      },
                    ),
                    const SizedBox(width: 6),
                    OutlinedButton(
                      onPressed: () => _testPin(_finderPin, mode: _finderMode),
                      child: const Text('Pulse', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ],
            ),

            if (_scanned.isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFECFDF5),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFA7F3D0)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Detected ${_scanned.length} probe bus(es):',
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF065F46)),
                        ),
                        TextButton(
                          onPressed: () {
                            setState(() {
                              _dirty = true;
                              _sensors = _scanned.length.clamp(1, maxSensors);
                              for (int i = 0; i < _sensors; i++) {
                                _sensorPins[i] = _scanned[i].pin;
                              }
                            });
                          },
                          child: const Text('Apply Detected Pins', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: _scanned
                          .map((s) => Chip(
                                label: Text(
                                  'GPIO ${s.pin} (${s.temp != null ? '${s.temp!.toStringAsFixed(1)}°C' : 'detected'})',
                                  style: const TextStyle(fontSize: 11),
                                ),
                              ))
                          .toList(),
                    ),
                  ],
                ),
              ),
            ],

            const Divider(color: _borderColor, height: 28),

            // Sensor count selector
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Active Sensor Ports', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                SegmentedButton<int>(
                  segments: const [
                    ButtonSegment(value: 1, label: Text('1')),
                    ButtonSegment(value: 2, label: Text('2')),
                    ButtonSegment(value: 3, label: Text('3')),
                    ButtonSegment(value: 4, label: Text('4')),
                    ButtonSegment(value: 5, label: Text('5')),
                    ButtonSegment(value: 6, label: Text('6')),
                  ],
                  selected: {_sensors},
                  onSelectionChanged: (sel) {
                    setState(() {
                      _dirty = true;
                      _sensors = sel.first;
                    });
                  },
                ),
              ],
            ),
            const SizedBox(height: 16),

            // Zone Probe + LED pin rows
            ...List.generate(_sensors, (i) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  children: [
                    SizedBox(
                      width: 64,
                      child: Text('Zone ${i + 1}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                    ),
                    Expanded(
                      child: _pinDropdown(
                        label: 'Probe GPIO',
                        value: _sensorPins[i],
                        allowDisable: false,
                        onChanged: (v) => setState(() {
                          _dirty = true;
                          _sensorPins[i] = v;
                        }),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _pinDropdown(
                        label: 'LED GPIO',
                        value: _ledPins[i],
                        allowDisable: false,
                        onChanged: (v) => setState(() {
                          _dirty = true;
                          _ledPins[i] = v;
                        }),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Blink Zone ${i + 1} LED',
                      icon: const Icon(Icons.lightbulb_outline, size: 18, color: _accent),
                      onPressed: () => _testPin(_ledPins[i], mode: 'blink'),
                    ),
                  ],
                ),
              );
            }),

            const Divider(color: _borderColor, height: 24),

            // Relay + Buzzer configuration
            Row(
              children: [
                Expanded(
                  child: _pinDropdown(
                    label: 'Relay GPIO',
                    value: _relayPin,
                    allowDisable: true,
                    onChanged: (v) => setState(() {
                      _dirty = true;
                      _relayPin = v;
                    }),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _pinDropdown(
                    label: 'Buzzer GPIO',
                    value: _buzzerPin,
                    allowDisable: true,
                    onChanged: (v) => setState(() {
                      _dirty = true;
                      _buzzerPin = v;
                    }),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Relay Active-LOW Polarity', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                      Text('Enable if LOW turns the relay ON (most opto-isolated relay boards).',
                          style: TextStyle(fontSize: 11, color: _muted)),
                    ],
                  ),
                ),
                Switch.adaptive(
                  value: _relayActiveLow,
                  activeColor: _accent,
                  onChanged: (v) => setState(() {
                    _dirty = true;
                    _relayActiveLow = v;
                  }),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Automatic Remote OTA Updates', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                      Text('Check Render Cloud every 6 hours and self-update when a newer release is published.',
                          style: TextStyle(fontSize: 11, color: _muted)),
                    ],
                  ),
                ),
                Switch.adaptive(
                  value: _autoUpdate,
                  activeColor: _accent,
                  onChanged: (v) => setState(() {
                    _dirty = true;
                    _autoUpdate = v;
                  }),
                ),
              ],
            ),

            if (conflict != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFFEF2F2),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFFECACA)),
                ),
                child: Text(conflict, style: const TextStyle(fontSize: 12, color: _danger, fontWeight: FontWeight.w600)),
              ),
            ],

            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _accent,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    onPressed: (_saving || conflict != null) ? null : _save,
                    icon: const Icon(Icons.save, size: 16),
                    label: Text(_saving ? 'Saving...' : 'Save Pins & Reboot Board',
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ),
                const SizedBox(width: 12),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: () async {
                    final err = await widget.gateway.triggerUpdateCheck();
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(err ?? 'Requested immediate OTA firmware check on device!'),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  },
                  icon: const Icon(Icons.system_update, size: 16),
                  label: const Text('Check OTA'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _pinDropdown({
    required String label,
    required int value,
    required bool allowDisable,
    required ValueChanged<int> onChanged,
  }) {
    final items = <DropdownMenuItem<int>>[
      if (allowDisable)
        const DropdownMenuItem(value: -1, child: Text('Disabled', style: TextStyle(fontSize: 12, color: _muted))),
      ...allowedEsp32Pins.map(
        (p) => DropdownMenuItem(value: p, child: Text('GPIO $p', style: const TextStyle(fontSize: 12))),
      ),
    ];
    final safeValue = items.any((it) => it.value == value)
        ? value
        : (allowDisable ? -1 : allowedEsp32Pins.first);

    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(fontSize: 11),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          value: safeValue,
          isDense: true,
          isExpanded: true,
          items: items,
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }
}

/// Configures the ESP32's Render Cloud uplink URL, Device ID, and Device Secret Key
/// directly from the app over local Wi-Fi (no need to pull out the SD card).
class CloudUplinkCard extends StatefulWidget {
  final GatewayProvider gateway;
  const CloudUplinkCard({super.key, required this.gateway});

  @override
  State<CloudUplinkCard> createState() => _CloudUplinkCardState();
}

class _CloudUplinkCardState extends State<CloudUplinkCard> {
  final _urlCtrl = TextEditingController();
  final _idCtrl = TextEditingController();
  final _keyCtrl = TextEditingController();
  bool _initialized = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _populate();
  }

  @override
  void didUpdateWidget(covariant CloudUplinkCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_initialized && widget.gateway.hardwareConfig.deviceId.isNotEmpty) {
      _populate();
    }
  }

  void _populate() {
    final c = widget.gateway.hardwareConfig;
    if (c.cloudUrl.isNotEmpty || c.deviceId.isNotEmpty) {
      _urlCtrl.text = c.cloudUrl;
      _idCtrl.text = c.deviceId.isNotEmpty ? c.deviceId : widget.gateway.deviceId;
      _initialized = true;
    }
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _idCtrl.dispose();
    _keyCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cfg = widget.gateway.hardwareConfig;
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Render Cloud Uplink Provisioning',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: _slate)),
                    SizedBox(height: 3),
                    Text('Link this physical board to a company in your Render Cloud portal.',
                        style: TextStyle(fontSize: 11, color: _muted)),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: (cfg.hasDeviceKey ? _accent : const Color(0xFFF59E0B)).withOpacity(0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  cfg.hasDeviceKey ? 'KEY SET' : 'NO KEY',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    color: cfg.hasDeviceKey ? _accent : const Color(0xFFD97706),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _urlCtrl,
            decoration: InputDecoration(
              labelText: 'Render Server URL',
              hintText: 'https://roomalert-cloud.onrender.com',
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _idCtrl,
            decoration: InputDecoration(
              labelText: 'Device ID',
              hintText: 'roomAlert-A1B2C3',
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _keyCtrl,
            obscureText: true,
            decoration: InputDecoration(
              labelText: 'Device Secret Key (X-Device-Key)',
              hintText: cfg.hasDeviceKey ? 'Leave blank to keep existing key' : 'ra_live_...',
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF2563EB),
                foregroundColor: Colors.white,
                elevation: 0,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: (_saving || widget.gateway.isCloudMode)
                  ? null
                  : () async {
                      setState(() => _saving = true);
                      final err = await widget.gateway.saveCloudUplink(
                        url: _urlCtrl.text,
                        deviceId: _idCtrl.text,
                        deviceKey: _keyCtrl.text,
                      );
                      if (!context.mounted) return;
                      setState(() => _saving = false);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(err ?? 'Cloud uplink saved to ESP32 NVS + SD!'),
                          backgroundColor: err == null ? _accent : _danger,
                          behavior: SnackBarBehavior.floating,
                        ),
                      );
                    },
              icon: const Icon(Icons.cloud_upload, size: 16),
              label: Text(_saving ? 'Saving...' : 'Save Cloud Uplink to Device',
                  style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
          ),
        ],
      ),
    );
  }
}

/// Allows switching the Flutter app itself into Render Cloud monitoring mode
/// to view any device registered to the signed-in company.
class RenderCloudMonitorCard extends StatefulWidget {
  final GatewayProvider gateway;
  const RenderCloudMonitorCard({super.key, required this.gateway});

  @override
  State<RenderCloudMonitorCard> createState() => _RenderCloudMonitorCardState();
}

class _RenderCloudMonitorCardState extends State<RenderCloudMonitorCard> {
  final _urlCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _urlCtrl.text = widget.gateway.cloudBaseUrl;
    _emailCtrl.text = widget.gateway.cloudUserEmail;
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _emailCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gw = widget.gateway;
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Data Source Mode (Local LAN vs Render Cloud)',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: _slate)),
                    SizedBox(height: 3),
                    Text('Use Local LAN/AP to configure hardware pins on-site, or Render Cloud to monitor devices remotely.',
                        style: TextStyle(fontSize: 11, color: _muted)),
                  ],
                ),
              ),
              SegmentedButton<ConnectionMode>(
                segments: const [
                  ButtonSegment(value: ConnectionMode.lan, label: Text('Local LAN')),
                  ButtonSegment(value: ConnectionMode.cloud, label: Text('Render Cloud')),
                ],
                selected: {gw.mode},
                onSelectionChanged: (sel) => gw.setConnectionMode(sel.first),
              ),
            ],
          ),
          if (gw.isCloudMode) ...[
            const SizedBox(height: 16),
            TextField(
              controller: _urlCtrl,
              decoration: InputDecoration(
                labelText: 'Render Cloud URL',
                hintText: 'https://roomalert-cloud.onrender.com',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _emailCtrl,
                    decoration: InputDecoration(
                      labelText: 'Account Email',
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _passCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: 'Password',
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _accent,
                    foregroundColor: Colors.white,
                    elevation: 0,
                  ),
                  onPressed: _loading
                      ? null
                      : () async {
                          setState(() => _loading = true);
                          final err = await gw.loginCloud(_urlCtrl.text, _emailCtrl.text, _passCtrl.text);
                          if (!context.mounted) return;
                          setState(() => _loading = false);
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(err ?? 'Signed in to Render Cloud!'),
                              backgroundColor: err == null ? _accent : _danger,
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                        },
                  icon: const Icon(Icons.login, size: 16),
                  label: Text(_loading ? 'Signing in...' : 'Sign In & Load Devices'),
                ),
                const SizedBox(width: 12),
                if (gw.cloudDevices.isNotEmpty)
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      value: gw.cloudDevices.any((d) => d.deviceId == gw.cloudSelectedDeviceId)
                          ? gw.cloudSelectedDeviceId
                          : gw.cloudDevices.first.deviceId,
                      decoration: InputDecoration(
                        labelText: 'Active Cloud Device',
                        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      items: gw.cloudDevices
                          .map((d) => DropdownMenuItem(
                                value: d.deviceId,
                                child: Text('${d.name} (${d.deviceId}) ${d.online ? "●" : "○"}',
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12)),
                              ))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) gw.selectCloudDevice(v);
                      },
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

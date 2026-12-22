import 'package:flutter/material.dart';
import 'gateway_provider.dart';
import 'ui.dart';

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
    label: '2W Mini',
    sensors: 2,
    sensorPins: [13, 14, 27, 16, 4, 17],
    ledPins: [2, 15, 3, 26, 25, 12],
    relayPin: 33,
    relayActiveLow: true,
    buzzerPin: 32,
  ),
  _BoardPreset(
    label: '2W Classic',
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
    label: '6W Standard',
    sensors: 6,
    sensorPins: [13, 14, 27, 16, 4, 17],
    ledPins: [2, 3, 15, 26, 25, 12],
    relayPin: 33,
    relayActiveLow: true,
    buzzerPin: 32,
  ),
  _BoardPreset(
    label: '6W Older board',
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
class WiringPage extends StatefulWidget {
  final GatewayProvider gateway;
  const WiringPage({super.key, required this.gateway});

  @override
  State<WiringPage> createState() => _WiringPageState();
}

class _WiringPageState extends State<WiringPage> {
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
  bool _scanOutputs = false;
  String? _status; // outcome of the last scan/save, shown inline
  bool _statusIsError = false;
  int _finderPin = 2;
  String _finderMode = 'blink';

  @override
  void initState() {
    super.initState();
    _syncFromGateway();
  }

  @override
  void didUpdateWidget(covariant WiringPage oldWidget) {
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
        return 'Pin $pin is used for both ${used[pin]} and $label.';
      }
      used[pin] = label;
      return null;
    }

    for (int i = 0; i < _sensors; i++) {
      final err1 = add(_sensorPins[i], 'probe ${i + 1}');
      if (err1 != null) return err1;
      final err2 = add(_ledPins[i], 'light ${i + 1}');
      if (err2 != null) return err2;
    }
    final errR = add(_relayPin, 'the relay');
    if (errR != null) return errR;
    final errB = add(_buzzerPin, 'the buzzer');
    if (errB != null) return errB;
    return null;
  }

  void _setStatus(String text, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _status = text;
      _statusIsError = error;
    });
  }

  void _applyDetected() {
    final before = List<int>.from(_ledPins);
    final hadRelay = _relayPin, hadBuzzer = _buzzerPin;
    final pins = applyDetectedPins(
      detected: _scanned.map((p) => p.pin).toList(),
      sensorPins: _sensorPins,
      ledPins: _ledPins,
      relayPin: _relayPin,
      buzzerPin: _buzzerPin,
    );
    setState(() {
      _dirty = true;
      _sensors = _scanned.length.clamp(1, maxSensors);
      _sensorPins = pins.sensorPins;
      _ledPins = pins.ledPins;
      _relayPin = pins.relayPin;
      _buzzerPin = pins.buzzerPin;
    });
    final moved = [
      for (int i = 0; i < _sensors; i++)
        if (before[i] != _ledPins[i]) 'light ${i + 1} moved to pin ${_ledPins[i]}',
      if (hadRelay != _relayPin) 'relay turned off',
      if (hadBuzzer != _buzzerPin) 'buzzer turned off',
    ];
    _setStatus('Pins filled in but not saved yet.'
        '${moved.isEmpty ? '' : ' To avoid conflicts: ${moved.join(', ')}.'}'
        ' Test the lights, then save.');
  }

  static String _describe(ScannedProbe p) =>
      'pin ${p.pin}${p.temp == null ? '' : ' (${p.temp!.toStringAsFixed(1)}°C)'}'
      '${p.count > 1 ? ', ${p.count} probes on one pin' : ''}';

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
      _status = null;
    });
    try {
      final result = await widget.gateway.scanForProbes(includeOutputs: _scanOutputs);
      if (!mounted) return;
      setState(() => _scanned = result.found);
      final skipped = result.skipped.isEmpty
          ? ''
          : ' Not checked: relay and buzzer pins ${result.skipped.join(', ')}.';
      if (result.found.isEmpty) {
        _setStatus('No probes answered.$skipped Check that each probe is connected properly.', error: true);
      } else {
        _setStatus('Found ${result.found.length}: ${result.found.map(_describe).join(', ')}.$skipped');
      }
    } on BoardException catch (e) {
      _setStatus(e.message, error: true);
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _testPin(int pin, {String mode = 'blink'}) async {
    if (pin < 0) return;
    final err = await widget.gateway.testGpioPin(pin, mode: mode);
    if (!mounted) return;
    showMessage(context, err ?? 'Testing pin $pin. Watch the device.', error: err != null);
  }

  Future<void> _save() async {
    final conflict = _validateDuplicates();
    if (conflict != null) {
      showMessage(context, conflict, error: true);
      return;
    }
    if (!await confirm(context, 'Save the wiring?', 'The device restarts and is back in about 15 seconds.', 'Save')) return;
    if (!mounted) return;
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
    if (err != null) {
      setState(() => _saving = false);
      _setStatus('Not saved: $err', error: true);
      return;
    }
    setState(() => _dirty = false);
    _setStatus('Saved. The device is restarting…');
    final back = await widget.gateway.waitForBoard();
    if (!mounted) return;
    setState(() => _saving = false);
    if (back) {
      _setStatus('Done. The device is back with the new wiring.');
    } else {
      _setStatus('Saved, but the device has not come back yet. Your phone may have left its Wi-Fi: join "RoomAlert" again.',
          error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final conflict = _validateDuplicates();
    return PageBody(
      children: [
        const Text('Tells the device where each part is connected. Changing this wrongly stops the probes from reading.', style: body),
        const SizedBox(height: 24),
        const Text('Find probes', style: rowTitle),
        const Text('Looks for connected probes. Takes about 10 seconds.', style: body),
        _check('Also check the relay and buzzer pins (they may click or beep)', _scanOutputs,
            _scanning ? null : (v) => setState(() => _scanOutputs = v)),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
              onPressed: _scanning || _saving ? null : _runScan, child: Text(_scanning ? 'Looking…' : 'Find probes')),
        ),
        if (_status != null) Notice(_status!, tone: _statusIsError ? Tone.error : Tone.info),
        if (_scanned.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(onPressed: _applyDetected, child: const Text('Use these pins')),
          ),
        const Padding(padding: EdgeInsets.only(top: 28, bottom: 4), child: Divider()),
        Labeled(
          'Number of probes',
          child: SegmentedButton<int>(
            showSelectedIcon: false,
            segments: [for (int n = 1; n <= maxSensors; n++) ButtonSegment(value: n, label: Text('$n'))],
            selected: {_sensors},
            onSelectionChanged: (s) => _edit(() => _sensors = s.first),
          ),
        ),
        Labeled(
          'Fill in from a board type',
          child: DropdownButtonFormField<_BoardPreset>(
            isExpanded: true,
            hint: const Text('Choose…'),
            items: [for (final p in _presets) DropdownMenuItem(value: p, child: Text(p.label))],
            onChanged: (p) => p == null ? null : _applyPreset(p),
          ),
        ),
        const SizedBox(height: 24),
        const Row(children: [
          SizedBox(width: 56),
          Expanded(child: Text('Probe pin', style: small)),
          SizedBox(width: 8),
          Expanded(child: Text('Light pin', style: small)),
          SizedBox(width: 64),
        ]),
        for (int i = 0; i < _sensors; i++)
          _pinRow('${i + 1}', [
            _pin(_sensorPins[i], (v) => _sensorPins[i] = v),
            _pin(_ledPins[i], (v) => _ledPins[i] = v),
          ], () => _testPin(_ledPins[i])),
        _pinRow('Relay', [_pin(_relayPin, (v) => _relayPin = v, none: true), const SizedBox()],
            _relayPin < 0 ? null : () => _testPin(_relayPin)),
        _pinRow('Buzzer', [_pin(_buzzerPin, (v) => _buzzerPin = v, none: true), const SizedBox()],
            _buzzerPin < 0 ? null : () => _testPin(_buzzerPin, mode: 'high')),
        const SizedBox(height: 8),
        _check('Relay works backwards (tick this if it is on when it should be off)', !_relayActiveLow,
            (v) => _edit(() => _relayActiveLow = !v)),
        if (conflict != null) Notice(conflict, tone: Tone.error),
        ButtonRow([
          FilledButton(
              onPressed: _saving || conflict != null ? null : _save, child: Text(_saving ? 'Saving…' : 'Save and restart')),
          if (_dirty && !_saving)
            OutlinedButton(
              onPressed: () => setState(() {
                _dirty = false;
                _status = null;
                _syncFromGateway();
              }),
              child: const Text('Undo changes'),
            ),
        ]),
        const Padding(padding: EdgeInsets.symmetric(vertical: 28), child: Divider()),
        const Text('Test a single pin', style: rowTitle),
        const Text('Switches one pin for a moment so you can see which light, relay or buzzer it controls.', style: body),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: _select(_finderPin, {for (final p in allowedEsp32Pins) p: 'Pin $p'}, (v) => setState(() => _finderPin = v))),
          const SizedBox(width: 12),
          Expanded(
              child: _select(_finderMode, const {'blink': 'Blink', 'high': 'Switch on', 'low': 'Switch off'},
                  (v) => setState(() => _finderMode = v))),
        ]),
        ButtonRow([OutlinedButton(onPressed: () => _testPin(_finderPin, mode: _finderMode), child: const Text('Test pin'))]),
      ],
    );
  }

  void _edit(VoidCallback change) => setState(() {
        _dirty = true;
        change();
      });

  Widget _check(String text, bool value, ValueChanged<bool>? onChanged) => CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(text, style: body.copyWith(color: ink)),
        value: value,
        onChanged: onChanged == null ? null : (v) => onChanged(v ?? false),
      );

  Widget _pinRow(String label, List<Widget> fields, VoidCallback? test) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(children: [
          SizedBox(width: 56, child: Text(label, style: rowTitle.copyWith(fontSize: 15))),
          Expanded(child: fields[0]),
          const SizedBox(width: 8),
          Expanded(child: fields[1]),
          SizedBox(
            width: 64,
            child: TextButton(
                style: TextButton.styleFrom(padding: EdgeInsets.zero), onPressed: test, child: const Text('Test')),
          ),
        ]),
      );

  Widget _pin(int value, ValueChanged<int> set, {bool none = false}) {
    final items = {if (none) -1: 'None', for (final p in allowedEsp32Pins) p: 'Pin $p'};
    return _select(items.containsKey(value) ? value : items.keys.first, items, (v) => _edit(() => set(v)));
  }

  Widget _select<T>(T value, Map<T, String> items, ValueChanged<T> onChanged) => InputDecorator(
        decoration: const InputDecoration(contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 12)),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<T>(
            value: value,
            isDense: true,
            isExpanded: true,
            style: const TextStyle(fontSize: 15, color: ink),
            items: [
              for (final e in items.entries)
                DropdownMenuItem(value: e.key, child: Text(e.value, maxLines: 1, softWrap: false, overflow: TextOverflow.fade)),
            ],
            onChanged: (v) {
              if (v != null) onChanged(v);
            },
          ),
        ),
      );
}

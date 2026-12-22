import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'gateway_provider.dart';
import 'login_screen.dart';
import 'temperatures_page.dart' show hasLimits, limitsText;
import 'ui.dart';
import 'wiring_page.dart';

/// A short list that opens one page per topic. In a cloud session only the
/// account and device details apply: a device is configured on site.
class SettingsPage extends StatelessWidget {
  final GatewayProvider gateway;
  const SettingsPage({super.key, required this.gateway});

  void _open(BuildContext context, String title, Widget Function(GatewayProvider) page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text(title)),
          body: Consumer<GatewayProvider>(
            builder: (_, gw, __) => Listener(
              onPointerDown: (_) => gw.touchSettings(),
              child: !gw.isCloudMode && gw.settingsLocked ? _PinPage(gw) : page(gw),
            ),
          ),
        ),
      ));

  @override
  Widget build(BuildContext context) => gateway.isCloudMode
      ? _account(context)
      : gateway.settingsLocked
          ? _PinPage(gateway, atRoot: true)
          : _device(context);

  Widget _device(BuildContext context) {
    final gw = gateway;
    final uplink = gw.uplink;
    final link = uplink == null
        ? ''
        : !uplink.enabled
            ? 'Off'
            : uplink.ok
                ? 'Linked'
                : uplink.attempted
                    ? 'Problem'
                    : 'Waiting';
    return PageBody(children: [
      const Text('Settings', style: headline),
      const SizedBox(height: 24),
      Group(title: 'Temperatures', children: [
        ValueRow('Probes', gw.ports.isEmpty ? '' : '${gw.connectedCount} of ${gw.ports.length} connected',
            onTap: () => _open(context, 'Probes', (gw) => _ProbesPage(gw))),
        ValueRow('Limits', hasLimits(gw) ? limitsText(gw) : 'Not set',
            onTap: () => _open(context, 'Limits', (gw) => _LimitsPage(gw))),
        ValueRow('Records', gw.sdCap > 0 ? '${gw.sdUsed}% full' : '',
            onTap: () => _open(context, 'Records', (gw) => _RecordsPage(gw))),
      ]),
      const SizedBox(height: 24),
      Group(title: 'Connection', children: [
        ValueRow('Wi-Fi', '', onTap: () => _open(context, 'Wi-Fi', (gw) => _WifiPage(gw))),
        ValueRow('Website link', link, onTap: () => _open(context, 'Website link', (gw) => _LinkPage(gw))),
        ValueRow('Connection', gw.ipAddress,
            onTap: () => _open(
                context,
                'Connection',
                (gw) => PageBody(children: [
                      Builder(builder: (context) => DeviceConnectForm(onConnected: () => Navigator.pop(context))),
                    ]))),
      ]),
      const SizedBox(height: 24),
      Group(title: 'This device', children: [
        ValueRow('Password and PIN', '', onTap: () => _open(context, 'Password and PIN', (gw) => _PasswordPage(gw))),
        ValueRow('Software', gw.fwVersion, onTap: () => _open(context, 'Software', (gw) => _SoftwarePage(gw))),
        ValueRow('Clock and restart', '', onTap: () => _open(context, 'Clock and restart', (gw) => _ClockPage(gw))),
      ]),
      const SizedBox(height: 24),
      Group(title: 'For installers', children: [
        ValueRow('Wiring', '', onTap: () => _open(context, 'Wiring', (gw) => WiringPage(gateway: gw))),
      ]),
      ButtonRow([
        if (gw.canLockSettings) OutlinedButton(onPressed: gw.lockSettings, child: const Text('Lock settings')),
        if (gw.cloudToken.isNotEmpty)
          OutlinedButton(onPressed: gw.returnToCloud, child: const Text('Back to my account'))
        else
          OutlinedButton(onPressed: gw.signOut, child: const Text('Disconnect')),
      ]),
    ]);
  }

  Widget _account(BuildContext context) {
    final gw = gateway;
    final d = gw.selectedCloudDevice;
    return PageBody(children: [
      const Text('Account', style: headline),
      const SizedBox(height: 24),
      Group(children: [
        ValueRow('Email', gw.cloudUserEmail),
        if (gw.cloudCompany.isNotEmpty) ValueRow('Company', gw.cloudCompany),
        ValueRow('Website', Uri.tryParse(gw.cloudBaseUrl)?.host ?? gw.cloudBaseUrl),
      ]),
      if (d != null) ...[
        const SizedBox(height: 24),
        Group(title: d.name, children: [
          ValueRow('Limits', hasLimits(gw) ? limitsText(gw) : 'Not set'),
          if (d.location.isNotEmpty) ValueRow('Location', d.location),
          ValueRow('Last seen', timeAgo(d.lastSeenAt)),
          if (gw.isCloudAdmin) ...[
            ValueRow('Device ID', d.deviceId),
            if (d.fwVersion.isNotEmpty) ValueRow('Software', d.fwVersion),
            if (d.lastIp.isNotEmpty) ValueRow('Address', d.lastIp),
          ],
        ]),
      ],
      if (gw.isCloudAdmin) ...[
        const SizedBox(height: 24),
        Group(title: 'On site', children: [
          ValueRow('Set up a device', '',
              onTap: () => _open(
                  context,
                  'Set up a device',
                  (gw) => PageBody(children: [
                        Builder(builder: (context) => DeviceConnectForm(onConnected: () => Navigator.pop(context))),
                      ]))),
        ]),
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text('Names, limits, Wi-Fi and wiring are set while standing next to the device. People are added on the website.',
              style: small),
        ),
      ],
      ButtonRow([OutlinedButton(onPressed: gw.signOut, child: const Text('Sign out'))]),
    ]);
  }
}

/// Asks for the settings PIN, or for a new one the first time.
class _PinPage extends StatefulWidget {
  final GatewayProvider gw;
  final bool atRoot;
  const _PinPage(this.gw, {this.atRoot = false});

  @override
  State<_PinPage> createState() => _PinPageState();
}

class _PinPageState extends _FormState<_PinPage> {
  String? _error;

  Future<void> _submit() async {
    final gw = widget.gw;
    final pin = field('a').text;
    final creating = gw.pinSet == false;
    final messenger = ScaffoldMessenger.of(context);
    final err = creating ? await _changePin(gw, pin, field('b').text) : await gw.unlockSettings(pin);
    if (creating && err == null) {
      messenger.showSnackBar(const SnackBar(content: Text('PIN saved. Write it down somewhere safe.')));
    }
    if (!mounted) return;
    field('a').clear();
    if (creating) field('b').clear();
    setState(() => _error = err);
  }

  @override
  Widget build(BuildContext context) {
    final gw = widget.gw;
    final creating = gw.pinSet == false;
    return PageBody(maxWidth: 400, children: [
      Text(creating ? 'Create a settings PIN' : 'Settings are locked', style: headline),
      const SizedBox(height: 6),
      Text(
          creating
              ? 'Only people who know this PIN can change the settings. Everyone else can only look at the temperatures.'
              : 'Enter the settings PIN to make changes.',
          style: body),
      Labeled(creating ? 'New PIN' : 'Settings PIN',
          help: creating ? '4 to 8 digits.' : null, child: _pinField(field('a'), creating ? null : _submit)),
      if (creating) Labeled('Repeat PIN', child: _pinField(field('b'), _submit)),
      if (_error != null) Notice(_error!, tone: Tone.error),
      ButtonRow([
        BusyButton(creating ? 'Save PIN' : 'Unlock', onPressed: _submit),
        if (widget.atRoot)
          gw.cloudToken.isNotEmpty
              ? OutlinedButton(onPressed: gw.returnToCloud, child: const Text('Back to my account'))
              : OutlinedButton(onPressed: gw.signOut, child: const Text('Disconnect')),
      ]),
    ]);
  }
}

Future<String?> _changePin(GatewayProvider gw, String pin, String repeat) async {
  if (!RegExp(r'^\d{4,8}$').hasMatch(pin)) return 'The PIN must be 4 to 8 digits.';
  if (pin != repeat) return 'The two PINs are different.';
  return gw.saveSettingsPin(pin);
}

Widget _pinField(TextEditingController controller, VoidCallback? onSubmit) => TextField(
      controller: controller,
      obscureText: true,
      keyboardType: TextInputType.number,
      maxLength: 8,
      decoration: const InputDecoration(counterText: ''),
      onSubmitted: onSubmit == null ? null : (_) => onSubmit(),
    );

double? _number(String text) => double.tryParse(text.trim().replaceAll(',', '.'));

/// Text boxes filled once from the device, so live updates never overwrite
/// what someone is typing.
abstract class _FormState<T extends StatefulWidget> extends State<T> {
  final _fields = <String, TextEditingController>{};

  TextEditingController field(String key, [String initial = '']) =>
      _fields.putIfAbsent(key, () => TextEditingController(text: initial));

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }
}

const _signedDecimal = TextInputType.numberWithOptions(decimal: true, signed: true);

class _ProbesPage extends StatefulWidget {
  final GatewayProvider gw;
  const _ProbesPage(this.gw);

  @override
  State<_ProbesPage> createState() => _ProbesPageState();
}

class _ProbesPageState extends _FormState<_ProbesPage> {
  double _offset(int port) => port <= widget.gw.offsets.length ? widget.gw.offsets[port - 1] : 0;

  Future<void> _save() async {
    final gw = widget.gw;
    var saved = 0;
    String? err;
    for (final p in gw.ports) {
      final name = field('n${p.port}', p.name).text.trim();
      final offset = _number(field('o${p.port}').text);
      if (name.isEmpty) err = 'Every probe needs a name.';
      if (offset == null || offset.abs() > 20) err ??= 'A correction must be a number from -20 to 20.';
      if (err != null) break;
      if (name != p.name) {
        err = await gw.renamePort(p.port, name);
        if (err != null) break;
        saved++;
      }
      if ((offset! - _offset(p.port)).abs() > 0.04) {
        err = await gw.saveOffset(p.port, offset);
        if (err != null) break;
        saved++;
      }
    }
    if (!mounted) return;
    showMessage(context, err ?? (saved > 0 ? 'Probes saved' : 'Nothing to save'), error: err != null);
  }

  @override
  Widget build(BuildContext context) => PageBody(children: [
        const Text(
            'Give each probe a name people will recognise. Use the correction only if a trusted thermometer shows a different temperature.',
            style: body),
        if (widget.gw.ports.isEmpty) const Notice('Waiting for the device…'),
        for (final p in widget.gw.ports)
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Labeled('Probe ${p.port}',
                  child: TextField(
                      controller: field('n${p.port}', p.name),
                      maxLength: 32,
                      decoration: const InputDecoration(counterText: ''))),
            ),
            const SizedBox(width: 12),
            SizedBox(
              width: 116,
              child: Labeled('Correction °C',
                  child: TextField(
                      controller: field('o${p.port}', _offset(p.port).toStringAsFixed(1)), keyboardType: _signedDecimal)),
            ),
          ]),
        ButtonRow([BusyButton('Save', onPressed: widget.gw.ports.isEmpty ? null : _save)]),
      ]);
}

class _LimitsPage extends StatefulWidget {
  final GatewayProvider gw;
  const _LimitsPage(this.gw);

  @override
  State<_LimitsPage> createState() => _LimitsPageState();
}

class _LimitsPageState extends _FormState<_LimitsPage> {
  Future<void> _save() async {
    final lo = _number(field('lo').text), hi = _number(field('hi').text);
    final problem = lo == null || hi == null
        ? 'Fill in both temperatures.'
        : lo >= hi
            ? 'The lowest must be below the highest.'
            : lo < -55 || hi > 125
                ? 'The probes work from -55 to 125°C.'
                : null;
    if (problem != null) return showMessage(context, problem, error: true);
    await report(context, widget.gw.saveAlarmRules(hi!, lo!), 'Limits saved');
  }

  @override
  Widget build(BuildContext context) {
    final set = hasLimits(widget.gw);
    return PageBody(children: [
      const Text(
          'When a probe goes outside these temperatures its light flashes, and the website shows an alert. The device does not beep. The limits apply to every probe on this device.',
          style: body),
      Row(children: [
        Expanded(
          child: Labeled('Lowest °C',
              child: TextField(
                  controller: field('lo', set ? widget.gw.alarmMin.toStringAsFixed(1) : ''), keyboardType: _signedDecimal)),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Labeled('Highest °C',
              child: TextField(
                  controller: field('hi', set ? widget.gw.alarmMax.toStringAsFixed(1) : ''), keyboardType: _signedDecimal)),
        ),
      ]),
      ButtonRow([BusyButton('Save', onPressed: _save)]),
    ]);
  }
}

class _RecordsPage extends StatefulWidget {
  final GatewayProvider gw;
  const _RecordsPage(this.gw);

  @override
  State<_RecordsPage> createState() => _RecordsPageState();
}

class _RecordsPageState extends _FormState<_RecordsPage> {
  Future<void> _save() async {
    final v = int.tryParse(field('iv').text.trim());
    if (v == null || v < 1 || v > 3600) return showMessage(context, 'Choose from 1 to 3600 seconds.', error: true);
    await report(context, widget.gw.saveLogInterval(v), 'Saved');
  }

  Future<void> _delete() async {
    final yes = await confirm(context, 'Delete all records?',
        'Every reading on the memory card will be erased. This cannot be undone.', 'Delete', danger: true);
    if (yes && mounted) await report(context, widget.gw.clearSDLog(), 'Records deleted');
  }

  @override
  Widget build(BuildContext context) {
    final gw = widget.gw;
    return PageBody(children: [
      Text(
          gw.sdCap > 0
              ? 'The device saves its readings to the memory card, even when the internet is down. ${gw.sdUsed}% of ${gw.sdCap} GB is used.'
              : 'No memory card was reported. Without one the device does not keep its own records.',
          style: body),
      Labeled('Save a reading every (seconds)',
          child: TextField(controller: field('iv', '${gw.logIntervalSecs}'), keyboardType: TextInputType.number)),
      ButtonRow([BusyButton('Save', onPressed: _save)]),
      const Padding(padding: EdgeInsets.symmetric(vertical: 28), child: Divider()),
      const Text('Download', style: rowTitle),
      Text('Open http://${gw.ipAddress} in a browser and choose Download records.', style: body),
      if (gw.sdCap > 0) ButtonRow([BusyButton('Delete all records', primary: false, danger: true, onPressed: _delete)]),
    ]);
  }
}

class _WifiPage extends StatefulWidget {
  final GatewayProvider gw;
  const _WifiPage(this.gw);

  @override
  State<_WifiPage> createState() => _WifiPageState();
}

class _WifiPageState extends _FormState<_WifiPage> {
  Future<void> _save() async {
    final ssid = field('ssid').text.trim(), pass = field('pass').text;
    if (ssid.isEmpty) return showMessage(context, 'Enter the network name.', error: true);
    if (pass.isEmpty &&
        !await confirm(context, 'Save without a password?', 'Only do this if "$ssid" is an open network.', 'Save')) {
      return;
    }
    if (!mounted) return;
    await report(context, widget.gw.saveWifiConfig(ssid, pass),
        'Saved. The device is restarting. Join the RoomAlert Wi-Fi again in a minute.');
  }

  @override
  Widget build(BuildContext context) => PageBody(children: [
        const Text('Connect the device to your Wi-Fi so it can send readings to the website.', style: body),
        Labeled('Network name',
            help: 'Must be a 2.4 GHz network.', child: TextField(controller: field('ssid'), autocorrect: false)),
        Labeled('Network password', child: TextField(controller: field('pass'), obscureText: true)),
        ButtonRow([BusyButton('Save and restart', onPressed: _save)]),
      ]);
}

class _LinkPage extends StatefulWidget {
  final GatewayProvider gw;
  const _LinkPage(this.gw);

  @override
  State<_LinkPage> createState() => _LinkPageState();
}

class _LinkPageState extends _FormState<_LinkPage> {
  Future<void> _save() async {
    final ok = await report(
        context,
        widget.gw.saveCloudUplink(
            url: field('url').text, deviceId: field('id').text, deviceKey: field('key').text),
        'Saved. Sending a test reading.');
    if (ok) field('key').clear();
  }

  @override
  Widget build(BuildContext context) {
    final cfg = widget.gw.hardwareConfig;
    final up = widget.gw.uplink;
    return PageBody(children: [
      const Text('Paste the three values shown when this device was registered on the website.', style: body),
      if (up != null)
        Notice(up.message, tone: up.ok ? Tone.ok : up.enabled && up.attempted ? Tone.error : Tone.info),
      Labeled('Website address',
          child: TextField(
              controller: field('url', cfg.cloudUrl),
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(hintText: 'https://'))),
      Labeled('Device ID',
          child: TextField(
              controller: field('id', cfg.deviceId.isEmpty ? widget.gw.deviceId : cfg.deviceId), autocorrect: false)),
      Labeled('Secret key',
          child: TextField(
              controller: field('key'),
              obscureText: true,
              decoration: InputDecoration(hintText: cfg.hasDeviceKey ? 'Saved. Leave empty to keep it' : 'Paste the key'))),
      ButtonRow([BusyButton('Save and test', onPressed: _save)]),
    ]);
  }
}

class _PasswordPage extends StatefulWidget {
  final GatewayProvider gw;
  const _PasswordPage(this.gw);

  @override
  State<_PasswordPage> createState() => _PasswordPageState();
}

class _PasswordPageState extends _FormState<_PasswordPage> {
  Future<void> _save() async {
    final p = field('a').text;
    if (p.length < 4 || p.length > 64) return showMessage(context, 'Use 4 to 64 characters.', error: true);
    if (p != field('b').text) return showMessage(context, 'The two passwords are different.', error: true);
    final ok = await report(
        context, widget.gw.changeBoardPassword(p), 'Password changed. Write it down somewhere safe.');
    if (ok) {
      field('a').clear();
      field('b').clear();
    }
  }

  Future<void> _savePin() async {
    final ok = await report(context, _changePin(widget.gw, field('p').text, field('q').text),
        'PIN changed. Write it down somewhere safe.');
    if (ok) {
      field('p').clear();
      field('q').clear();
    }
  }

  @override
  Widget build(BuildContext context) => PageBody(children: [
        const Text(
            'If you forget either, put a file named reset_password.txt on the memory card and restart the device.',
            style: body),
        if (widget.gw.pinSet != null) ...[
          const SizedBox(height: 24),
          const Text('Settings PIN', style: rowTitle),
          const Text('Needed to change anything on this device.', style: body),
          Labeled('New PIN', help: '4 to 8 digits.', child: _pinField(field('p'), null)),
          Labeled('Repeat new PIN', child: _pinField(field('q'), null)),
          ButtonRow([BusyButton('Change PIN', onPressed: _savePin)]),
          const Padding(padding: EdgeInsets.symmetric(vertical: 28), child: Divider()),
          const Text('Viewing password', style: rowTitle),
          const Text('Lets someone look at the temperatures. Give this one to caretakers.', style: body),
        ],
        Labeled('New password', child: TextField(controller: field('a'), obscureText: true)),
        Labeled('Repeat new password', child: TextField(controller: field('b'), obscureText: true)),
        ButtonRow([BusyButton('Change password', onPressed: _save)]),
      ]);
}

class _SoftwarePage extends StatelessWidget {
  final GatewayProvider gw;
  const _SoftwarePage(this.gw);

  @override
  Widget build(BuildContext context) {
    final c = gw.hardwareConfig;
    return PageBody(children: [
      Text('This device runs version ${gw.fwVersion.isEmpty ? 'unknown' : gw.fwVersion}.', style: body),
      const SizedBox(height: 20),
      Group(children: [
        SwitchListTile(
          title: const Text('Automatic updates', style: rowTitle),
          subtitle: const Text('Installs new versions from the website', style: small),
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          value: c.autoUpdate,
          onChanged: (v) => report(
              context,
              gw.saveDeviceConfig(
                sensors: c.sensors,
                sensorPins: c.sensorPins,
                ledPins: c.ledPins,
                relayPin: c.relayPin,
                relayActiveLow: c.relayActiveLow,
                buzzerPin: c.buzzerPin,
                autoUpdate: v,
                reboot: false,
              ),
              'Saved'),
        ),
      ]),
      ButtonRow([
        BusyButton('Check for updates',
            primary: false,
            onPressed: () => report(context, gw.triggerUpdateCheck(),
                'Checking. If there is an update, the device installs it and restarts.')),
      ]),
    ]);
  }
}

class _ClockPage extends StatelessWidget {
  final GatewayProvider gw;
  const _ClockPage(this.gw);

  @override
  Widget build(BuildContext context) => PageBody(children: [
        const Text('Clock', style: rowTitle),
        const Text('Saved readings carry the time. Set it from this phone if it is wrong.', style: body),
        ButtonRow([
          BusyButton('Set clock now', primary: false, onPressed: () => report(context, gw.syncTime(), 'Clock set')),
        ]),
        const Padding(padding: EdgeInsets.symmetric(vertical: 28), child: Divider()),
        const Text('Restart', style: rowTitle),
        const Text('Takes about 15 seconds. Nothing is lost.', style: body),
        ButtonRow([
          BusyButton('Restart the device', primary: false, onPressed: () async {
            if (await confirm(context, 'Restart the device?', 'It will be back in about 15 seconds.', 'Restart') &&
                context.mounted) {
              await report(context, gw.rebootHub(), 'The device is restarting');
            }
          }),
        ]),
      ]);
}

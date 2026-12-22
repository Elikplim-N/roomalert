import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'gateway_provider.dart';
import 'ui.dart';

/// Two ways in: an account (monitor from anywhere), or a direct Wi-Fi link to
/// one device for on-site setup, which needs no account.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  bool _onSite = false;

  @override
  Widget build(BuildContext context) {
    final notice = context.watch<GatewayProvider>().sessionNotice;
    return SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('T-Sense', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -0.3)),
                const SizedBox(height: 32),
                Text(_onSite ? 'Connect to a device' : 'Sign in', style: headline),
                if (notice != null && !_onSite) Notice(notice),
                _onSite ? const DeviceConnectForm() : const _AccountForm(),
                const SizedBox(height: 32),
                const Divider(),
                const SizedBox(height: 16),
                Text(_onSite ? 'Have an account?' : 'Next to the device?', style: small),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    style: TextButton.styleFrom(padding: EdgeInsets.zero),
                    onPressed: () => setState(() => _onSite = !_onSite),
                    child: Text(_onSite ? 'Sign in instead' : 'Connect to it over Wi-Fi'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AccountForm extends StatefulWidget {
  const _AccountForm();

  @override
  State<_AccountForm> createState() => _AccountFormState();
}

class _AccountFormState extends State<_AccountForm> {
  late final TextEditingController _url, _email;
  final _password = TextEditingController();
  late bool _editServer;
  bool _slow = false, _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final gw = context.read<GatewayProvider>();
    _url = TextEditingController(text: gw.cloudBaseUrl);
    _email = TextEditingController(text: gw.cloudUserEmail);
    _editServer = gw.cloudBaseUrl.isEmpty;
  }

  @override
  void dispose() {
    for (final c in [_url, _email, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _slow = false;
      _error = null;
    });
    Future.delayed(const Duration(seconds: 6), () {
      if (mounted && _busy) setState(() => _slow = true);
    });
    final err = await context.read<GatewayProvider>().loginCloud(_url.text, _email.text, _password.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  @override
  Widget build(BuildContext context) => AutofillGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_editServer)
              Labeled('Website address',
                  child: TextField(
                      controller: _url,
                      enabled: !_busy,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(hintText: 'https://')))
            else
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Text(Uri.tryParse(_url.text)?.host ?? _url.text, style: body),
                  TextButton(onPressed: () => setState(() => _editServer = true), child: const Text('Change')),
                ]),
              ),
            Labeled('Email',
                child: TextField(
                    controller: _email,
                    enabled: !_busy,
                    keyboardType: TextInputType.emailAddress,
                    autocorrect: false,
                    autofillHints: const [AutofillHints.username],
                    textInputAction: TextInputAction.next)),
            Labeled('Password',
                child: TextField(
                    controller: _password,
                    enabled: !_busy,
                    obscureText: true,
                    autofillHints: const [AutofillHints.password],
                    onSubmitted: (_) => _submit())),
            if (_error != null) Notice(_error!, tone: Tone.error),
            if (_slow && _busy)
              const Notice('Still connecting. The website can take up to a minute to wake up if nobody has used it recently.'),
            const SizedBox(height: 24),
            BusyButton('Sign in', onPressed: _submit),
          ],
        ),
      );
}

/// Address and password of one device. Also used from Settings.
class DeviceConnectForm extends StatefulWidget {
  final VoidCallback? onConnected;
  const DeviceConnectForm({super.key, this.onConnected});

  @override
  State<DeviceConnectForm> createState() => _DeviceConnectFormState();
}

class _DeviceConnectFormState extends State<DeviceConnectForm> {
  late final TextEditingController _ip;
  final _password = TextEditingController();
  String? _error;

  @override
  void initState() {
    super.initState();
    _ip = TextEditingController(text: context.read<GatewayProvider>().ipAddress);
  }

  @override
  void dispose() {
    _ip.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    setState(() => _error = null);
    final err = await context.read<GatewayProvider>().connectTechnician(_ip.text, _password.text);
    if (!mounted) return;
    if (err == null) {
      widget.onConnected?.call();
    } else {
      setState(() => _error = err);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('First join its Wi-Fi: network "RoomAlert", password "12345678".', style: body),
          ),
          Labeled('Address',
              help: 'Keep 192.168.4.1 when you are on the RoomAlert Wi-Fi.',
              child: TextField(controller: _ip, keyboardType: TextInputType.url, autocorrect: false)),
          Labeled('Device password',
              help: 'A new device uses "admin".',
              child: TextField(controller: _password, obscureText: true, onSubmitted: (_) => _submit())),
          if (_error != null) Notice(_error!, tone: Tone.error),
          const SizedBox(height: 24),
          BusyButton('Connect', onPressed: _submit),
        ],
      );
}

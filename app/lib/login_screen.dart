import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'gateway_provider.dart';
import 'main.dart' show TSenseLogo;

const _blue = Color(0xFF1D4ED8);
const _muted = Color(0xFF64748B);
const _slate = Color(0xFF1E293B);

/// Two ways in: a Render Cloud account (monitor from anywhere), or a direct
/// Wi-Fi link to one board for on-site setup, which needs no account.
class LoginScreen extends StatefulWidget {
  final VoidCallback onTechnicianConnected;
  const LoginScreen({super.key, required this.onTechnicianConnected});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  late final TextEditingController _url;
  late final TextEditingController _email;
  late final TextEditingController _ip;
  final _password = TextEditingController();
  final _boardPassword = TextEditingController();

  bool _technician = false;
  bool _busy = false;
  bool _slow = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final gw = context.read<GatewayProvider>();
    _url = TextEditingController(text: gw.cloudBaseUrl);
    _email = TextEditingController(text: gw.cloudUserEmail);
    _ip = TextEditingController(text: gw.ipAddress);
  }

  @override
  void dispose() {
    for (final c in [_url, _email, _ip, _password, _boardPassword]) {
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
    final gw = context.read<GatewayProvider>();
    final technician = _technician;
    final err = technician
        ? await gw.connectTechnician(_ip.text, _boardPassword.text)
        : await gw.loginCloud(_url.text, _email.text, _password.text);
    if (err == null && technician) widget.onTechnicianConnected();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  @override
  Widget build(BuildContext context) {
    final notice = context.watch<GatewayProvider>().sessionNotice;
    return SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: AutofillGroup(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Center(child: TSenseLogo(width: 220, height: 70)),
                  const SizedBox(height: 28),
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: false, icon: Icon(Icons.cloud_outlined), label: Text('Cloud account')),
                      ButtonSegment(value: true, icon: Icon(Icons.wifi), label: Text('On-site setup')),
                    ],
                    selected: {_technician},
                    onSelectionChanged: _busy
                        ? null
                        : (v) => setState(() {
                              _technician = v.first;
                              _error = null;
                            }),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    _technician ? 'Connect to a board' : 'Sign in',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: _slate),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _technician
                        ? 'Join the board\'s Wi-Fi first: network "RoomAlert", password "12345678". No account needed.'
                        : 'See all your company\'s devices from anywhere.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 13, color: _muted, height: 1.4),
                  ),
                  const SizedBox(height: 22),
                  if (notice != null && _error == null) ...[
                    _MessageBox(text: notice, color: const Color(0xFF92400E), background: const Color(0xFFFFFBEB)),
                    const SizedBox(height: 14),
                  ],
                  ...(_technician ? _technicianFields() : _cloudFields()),
                  if (_error != null) ...[
                    const SizedBox(height: 14),
                    _MessageBox(text: _error!, color: const Color(0xFFB91C1C), background: const Color(0xFFFEF2F2)),
                  ],
                  if (_slow && !_technician) ...[
                    const SizedBox(height: 14),
                    const _MessageBox(
                      text: 'Still connecting. The server can take up to a minute to wake up if nobody has used it recently.',
                      color: Color(0xFF1E40AF),
                      background: Color(0xFFEFF6FF),
                    ),
                  ],
                  const SizedBox(height: 20),
                  SizedBox(
                    height: 48,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _blue,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onPressed: _busy ? null : _submit,
                      child: _busy
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : Text(_technician ? 'Connect to Board' : 'Sign In',
                              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    _technician
                        ? 'Already on the office network? Use the board\'s own IP address instead.'
                        : 'No account? Ask your company administrator to create one in the web portal.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 12, color: _muted),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _cloudFields() => [
        _field(_url, 'Server address', Icons.dns_outlined,
            hint: 'https://your-service.onrender.com', type: TextInputType.url),
        const SizedBox(height: 14),
        _field(_email, 'Email', Icons.email_outlined,
            type: TextInputType.emailAddress, autofill: const [AutofillHints.username]),
        const SizedBox(height: 14),
        _field(_password, 'Password', Icons.lock_outline,
            obscure: true, submit: true, autofill: const [AutofillHints.password]),
      ];

  List<Widget> _technicianFields() => [
        _field(_ip, 'Board IP address', Icons.router_outlined, hint: '192.168.4.1', type: TextInputType.url),
        const SizedBox(height: 14),
        _field(_boardPassword, 'Board password', Icons.lock_outline,
            hint: 'Leave blank for the factory default', obscure: true, submit: true),
      ];

  Widget _field(
    TextEditingController controller,
    String label,
    IconData icon, {
    String? hint,
    TextInputType? type,
    bool obscure = false,
    bool submit = false,
    List<String>? autofill,
  }) {
    return TextField(
      key: ValueKey(label),
      controller: controller,
      enabled: !_busy,
      keyboardType: type,
      obscureText: obscure,
      autocorrect: false,
      enableSuggestions: false,
      autofillHints: autofill,
      textInputAction: submit ? TextInputAction.done : TextInputAction.next,
      onSubmitted: submit ? (_) => _submit() : null,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: Icon(icon, size: 20),
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }
}

class _MessageBox extends StatelessWidget {
  final String text;
  final Color color;
  final Color background;
  const _MessageBox({required this.text, required this.color, required this.background});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(10)),
        child: Text(text, style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w500)),
      );
}

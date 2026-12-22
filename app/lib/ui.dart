import 'package:flutter/material.dart';

// The same palette as the device's own page (firmware/dashboard.html). Red is
// only for something that is wrong; blue is only for things you can tap.
const ink = Color(0xFF17202B);
const muted = Color(0xFF5A6572);
const line = Color(0xFFE1E5E9);
const ground = Color(0xFFF5F6F7);
const action = Color(0xFF1D4596);
const bad = Color(0xFFB3261E);
const good = Color(0xFF1B7A4B);
const band = Color(0xFFC9D6EC);

const headline = TextStyle(fontSize: 26, height: 1.2, fontWeight: FontWeight.w600, letterSpacing: -0.4, color: ink);
const rowTitle = TextStyle(fontSize: 16, letterSpacing: 0, fontWeight: FontWeight.w600, color: ink);
const body = TextStyle(fontSize: 15, letterSpacing: 0, height: 1.45, color: muted);
const small = TextStyle(fontSize: 14, letterSpacing: 0, height: 1.4, color: muted);

ThemeData appTheme() {
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(8));
  const label = TextStyle(fontSize: 16, letterSpacing: 0, fontWeight: FontWeight.w600);
  OutlineInputBorder border(Color c, [double w = 1]) =>
      OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: c, width: w));
  return ThemeData(
    useMaterial3: true,
    colorScheme: const ColorScheme.light(
      primary: action,
      onSurface: ink,
      onSurfaceVariant: muted,
      outline: Color(0xFFC5CCD4),
      outlineVariant: line,
      secondaryContainer: Color(0xFFE3EAF6),
      onSecondaryContainer: ink,
      error: bad,
    ),
    scaffoldBackgroundColor: ground,
    dividerTheme: const DividerThemeData(color: line, thickness: 1, space: 1),
    appBarTheme: const AppBarTheme(
      backgroundColor: ground,
      surfaceTintColor: Colors.transparent,
      foregroundColor: ink,
      centerTitle: false,
      titleTextStyle: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: ink),
    ),
    filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(minimumSize: const Size(64, 48), shape: shape, textStyle: label)),
    outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
            minimumSize: const Size(64, 48), shape: shape, textStyle: label, foregroundColor: ink, backgroundColor: Colors.white)),
    segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(minimumSize: const Size(40, 44), backgroundColor: Colors.white, shape: shape)),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(shape: shape, textStyle: label)),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      hintStyle: const TextStyle(color: Color(0xFF7A8592)),
      border: border(const Color(0xFFC5CCD4)),
      enabledBorder: border(const Color(0xFFC5CCD4)),
      focusedBorder: border(action, 2),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      indicatorColor: const Color(0xFFE3EAF6),
      height: 68,
      labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
          fontSize: 13, fontWeight: FontWeight.w600, color: s.contains(WidgetState.selected) ? ink : muted)),
    ),
    snackBarTheme: SnackBarThemeData(behavior: SnackBarBehavior.floating, backgroundColor: ink, shape: shape),
    dialogTheme: DialogThemeData(
        backgroundColor: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
  );
}

/// Scrolling page content, kept to a readable width on tablets and desktops.
class PageBody extends StatelessWidget {
  final List<Widget> children;
  final double maxWidth;
  const PageBody({super.key, required this.children, this.maxWidth = 640});

  @override
  Widget build(BuildContext context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 40),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
            ),
          ),
        ),
      );
}

/// One white panel holding rows separated by hairlines, with an optional title.
class Group extends StatelessWidget {
  final String? title;
  final List<Widget> children;
  const Group({super.key, this.title, required this.children});

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(title!, style: small.copyWith(fontWeight: FontWeight.w600)),
            ),
          Material(
            color: Colors.white,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10), side: const BorderSide(color: line)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, c) in children.indexed) ...[if (i > 0) const Divider(), c],
              ],
            ),
          ),
        ],
      );
}

/// Label on the left, current value on the right; tappable when [onTap] is set.
class ValueRow extends StatelessWidget {
  final String label;
  final String value;
  final VoidCallback? onTap;
  const ValueRow(this.label, this.value, {super.key, this.onTap});

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Text(label, style: onTap == null ? body.copyWith(fontSize: 16) : rowTitle),
              const SizedBox(width: 16),
              Expanded(
                child: Text(value,
                    textAlign: TextAlign.end,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: body.copyWith(color: onTap == null ? ink : muted)),
              ),
              if (onTap != null) ...[
                const SizedBox(width: 6),
                const Icon(Icons.chevron_right, size: 20, color: Color(0xFF8A95A1)),
              ],
            ],
          ),
        ),
      );
}

/// An input with its label above it, so the label stays readable while typing.
class Labeled extends StatelessWidget {
  final String label;
  final Widget child;
  final String? help;
  const Labeled(this.label, {super.key, required this.child, this.help});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(label, style: small.copyWith(fontWeight: FontWeight.w600, color: ink)),
            const SizedBox(height: 6),
            child,
            if (help != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(help!, style: small)),
          ],
        ),
      );
}

enum Tone { info, ok, error }

class Notice extends StatelessWidget {
  final String text;
  final Tone tone;
  final Widget? trailing;
  const Notice(this.text, {super.key, this.tone = Tone.info, this.trailing});

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(top: 16),
        padding: EdgeInsets.fromLTRB(14, trailing == null ? 12 : 4, trailing == null ? 14 : 4, trailing == null ? 12 : 4),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          color: switch (tone) {
            Tone.info => const Color(0xFFE9EDF3),
            Tone.ok => const Color(0xFFE9F4EE),
            Tone.error => const Color(0xFFFCEFEE),
          },
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(text,
                  style: body.copyWith(
                      color: switch (tone) {
                    Tone.info => ink,
                    Tone.ok => const Color(0xFF135C38),
                    Tone.error => bad,
                  })),
            ),
            if (trailing != null) trailing!,
          ],
        ),
      );
}

/// A button that disables itself and shows progress while its work runs.
class BusyButton extends StatefulWidget {
  final String label;
  final Future<void> Function()? onPressed;
  final bool primary;
  final bool danger;
  const BusyButton(this.label, {super.key, required this.onPressed, this.primary = true, this.danger = false});

  @override
  State<BusyButton> createState() => _BusyButtonState();
}

class _BusyButtonState extends State<BusyButton> {
  bool _busy = false;

  Future<void> _run() async {
    setState(() => _busy = true);
    try {
      await widget.onPressed!();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final onPressed = _busy || widget.onPressed == null ? null : _run;
    final child = _busy
        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
        : Text(widget.label);
    if (widget.primary) return FilledButton(onPressed: onPressed, child: child);
    return OutlinedButton(
      onPressed: onPressed,
      style: widget.danger ? OutlinedButton.styleFrom(foregroundColor: bad) : null,
      child: child,
    );
  }
}

/// Buttons under a form: left-aligned, wrapping on narrow screens.
class ButtonRow extends StatelessWidget {
  final List<Widget> children;
  const ButtonRow(this.children, {super.key});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 24),
        child: Wrap(spacing: 12, runSpacing: 12, children: children),
      );
}

void showMessage(BuildContext context, String text, {bool error = false}) =>
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), backgroundColor: error ? bad : null));

/// Runs a command and reports its real outcome. True when it worked.
Future<bool> report(BuildContext context, Future<String?> command, String success) async {
  final messenger = ScaffoldMessenger.of(context);
  final err = await command;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(err ?? success), backgroundColor: err == null ? null : bad));
  return err == null;
}

Future<bool> confirm(BuildContext context, String title, String text, String yes, {bool danger = false}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title, style: rowTitle.copyWith(fontSize: 20)),
        content: Text(text, style: body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            style: danger ? FilledButton.styleFrom(backgroundColor: bad) : null,
            onPressed: () => Navigator.pop(context, true),
            child: Text(yes),
          ),
        ],
      ),
    ) ??
    false;

String timeAgo(DateTime? t, {DateTime? now}) {
  if (t == null) return 'never';
  final d = (now ?? DateTime.now()).difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 48) return '${d.inHours} h ago';
  return '${d.inDays} days ago';
}

import 'package:flutter/material.dart';
import 'gateway_provider.dart';
import 'ui.dart';

/// Company-wide alert history from the server, with acknowledge for admins.
class AlertsPage extends StatefulWidget {
  final GatewayProvider gateway;
  const AlertsPage({super.key, required this.gateway});

  @override
  State<AlertsPage> createState() => _AlertsPageState();
}

class _AlertsPageState extends State<AlertsPage> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final gw = widget.gateway;
    final open = gw.openCloudAlertCount;
    final items = _all ? gw.cloudAlerts : gw.cloudAlerts.where((a) => !a.acknowledged).toList();
    return PageBody(
      maxWidth: 880,
      children: [
        Text(open == 0 ? 'Nothing to review' : '$open ${open == 1 ? 'alert' : 'alerts'} to review', style: headline),
        if (gw.state == GatewayState.error)
          Notice(gw.lastError ?? 'The connection was lost.',
              tone: Tone.error, trailing: TextButton(onPressed: gw.connect, child: const Text('Retry'))),
        if (items.isNotEmpty) ...[
          const SizedBox(height: 24),
          Group(children: [for (final a in items) _AlertRow(gw, a, key: ValueKey(a.id))]),
        ],
        if (_all && items.isEmpty)
          const Padding(padding: EdgeInsets.only(top: 12), child: Text('No alerts have been recorded.', style: body)),
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              onPressed: () => setState(() => _all = !_all),
              child: Text(_all ? 'Show only alerts to review' : 'Show earlier alerts'),
            ),
          ),
        ),
      ],
    );
  }
}

class _AlertRow extends StatefulWidget {
  final GatewayProvider gw;
  final CloudAlert alert;
  const _AlertRow(this.gw, this.alert, {super.key});

  @override
  State<_AlertRow> createState() => _AlertRowState();
}

class _AlertRowState extends State<_AlertRow> {
  bool _busy = false;

  Future<void> _acknowledge() async {
    setState(() => _busy = true);
    await report(context, widget.gw.acknowledgeAlert(widget.alert.id), 'Alert acknowledged');
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.alert;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(a.title, style: rowTitle.copyWith(color: a.resolved ? ink : bad)),
            const SizedBox(height: 2),
            Text(a.detail, style: small),
            Text('${timeAgo(a.createdAt)}, ${a.resolved ? 'back to normal' : 'still happening'}', style: small),
          ]),
        ),
        if (!a.acknowledged && widget.gw.isCloudAdmin)
          TextButton(onPressed: _busy ? null : _acknowledge, child: const Text('Acknowledge')),
      ]),
    );
  }
}

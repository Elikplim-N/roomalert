import 'package:flutter/material.dart';
import 'gateway_provider.dart';

const _border = Color(0xFFE2E8F0);
const _slate = Color(0xFF1E293B);
const _muted = Color(0xFF64748B);
const _green = Color(0xFF10B981);
const _red = Color(0xFFEF4444);
const _amber = Color(0xFFD97706);

String timeAgo(DateTime? t, {DateTime? now}) {
  if (t == null) return 'never';
  final d = (now ?? DateTime.now()).difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 48) return '${d.inHours} h ago';
  return '${d.inDays} days ago';
}

/// Runs a board/cloud action and reports the outcome in a snackbar.
Future<void> reportAction(BuildContext context, Future<String?> action, String success) async {
  final messenger = ScaffoldMessenger.of(context);
  final err = await action;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(err ?? success),
      backgroundColor: err == null ? null : _red,
      behavior: SnackBarBehavior.floating,
    ));
}

/// Shown above every view while the board or server cannot be reached.
class ConnectionBanner extends StatelessWidget {
  final GatewayProvider gateway;
  const ConnectionBanner({super.key, required this.gateway});

  @override
  Widget build(BuildContext context) {
    if (gateway.state != GatewayState.error) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF2F2),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFECACA)),
      ),
      child: Row(
        children: [
          const Icon(Icons.wifi_off, size: 18, color: _red),
          const SizedBox(width: 12),
          Expanded(
            child: Text(gateway.lastError ?? 'Connection lost.',
                style: const TextStyle(fontSize: 13, color: Color(0xFF991B1B))),
          ),
          TextButton(onPressed: gateway.connect, child: const Text('Retry')),
        ],
      ),
    );
  }
}

/// Horizontally scrolling device picker for cloud mode.
class DeviceSwitcherBar extends StatelessWidget {
  final GatewayProvider gateway;
  const DeviceSwitcherBar({super.key, required this.gateway});

  @override
  Widget build(BuildContext context) {
    if (!gateway.isCloudMode) return const SizedBox.shrink();
    final devices = gateway.cloudDevices;
    if (devices.isEmpty) {
      if (gateway.state != GatewayState.connected) return const SizedBox.shrink();
      return Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _border),
        ),
        child: Text(
          gateway.isCloudAdmin
              ? 'No devices yet. Register one in the web portal, then paste its key into the board using On-site setup.'
              : 'No devices have been assigned to your company yet.',
          style: const TextStyle(fontSize: 13, color: _muted),
        ),
      );
    }
    final alertsBy = <String, int>{};
    for (final a in gateway.cloudAlerts) {
      if (!a.acknowledged) alertsBy[a.deviceId] = (alertsBy[a.deviceId] ?? 0) + 1;
    }
    return Container(
      height: 58,
      margin: const EdgeInsets.only(bottom: 16),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: devices.length,
        separatorBuilder: (_, __) => const SizedBox(width: 10),
        itemBuilder: (context, i) {
          final d = devices[i];
          final selected = d.deviceId == gateway.cloudSelectedDeviceId;
          final alerts = alertsBy[d.deviceId] ?? 0;
          return Material(
            color: selected ? const Color(0xFFECFDF5) : Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: selected ? _green : _border, width: selected ? 1.5 : 1),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => gateway.selectCloudDevice(d.deviceId),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.circle, size: 9, color: d.online ? _green : const Color(0xFF94A3B8)),
                    const SizedBox(width: 10),
                    Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(d.name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: _slate)),
                        Text(
                          d.online
                              ? (d.location.isEmpty ? 'Online' : d.location)
                              : (d.lastSeenAt == null ? 'Waiting for first data' : 'Offline, seen ${timeAgo(d.lastSeenAt)}'),
                          style: const TextStyle(fontSize: 11, color: _muted),
                        ),
                      ],
                    ),
                    if (alerts > 0) ...[
                      const SizedBox(width: 10),
                      Badge(label: Text('$alerts'), backgroundColor: _red),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Company-wide alert history from the server, with acknowledge for admins.
class CloudAlertsView extends StatefulWidget {
  final GatewayProvider gateway;
  const CloudAlertsView({super.key, required this.gateway});

  @override
  State<CloudAlertsView> createState() => _CloudAlertsViewState();
}

class _CloudAlertsViewState extends State<CloudAlertsView> {
  bool _openOnly = true;
  final _busy = <int>{};

  Future<void> _ack(CloudAlert a) async {
    setState(() => _busy.add(a.id));
    await reportAction(context, widget.gateway.acknowledgeAlert(a.id), 'Alert acknowledged');
    if (mounted) setState(() => _busy.remove(a.id));
  }

  @override
  Widget build(BuildContext context) {
    final all = widget.gateway.cloudAlerts;
    final items = _openOnly ? all.where((a) => !a.acknowledged).toList() : all;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text('Alerts', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: _slate)),
            FilterChip(
              label: Text('To review (${widget.gateway.openCloudAlertCount})'),
              selected: _openOnly,
              onSelected: (_) => setState(() => _openOnly = true),
            ),
            FilterChip(
              label: const Text('All'),
              selected: !_openOnly,
              onSelected: (_) => setState(() => _openOnly = false),
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 60),
            child: Center(
              child: Column(
                children: [
                  const Icon(Icons.check_circle_outline, color: _green, size: 48),
                  const SizedBox(height: 16),
                  Text(_openOnly ? 'Nothing to review.' : 'No alerts recorded.',
                      style: const TextStyle(color: _muted, fontSize: 14)),
                ],
              ),
            ),
          )
        else
          for (final a in items) _tile(a),
      ],
    );
  }

  Widget _tile(CloudAlert a) {
    final color = a.type == 'offline' ? _amber : _red;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            switch (a.type) {
              'offline' => Icons.cloud_off,
              'low' => Icons.ac_unit,
              _ => Icons.local_fire_department_outlined,
            },
            color: color,
            size: 22,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(a.title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: _slate)),
                const SizedBox(height: 3),
                Text(a.detail, style: const TextStyle(fontSize: 12, color: _muted)),
                const SizedBox(height: 3),
                Text(
                  '${timeAgo(a.createdAt)} · ${a.resolved ? 'Recovered' : 'Ongoing'}${a.acknowledged ? ' · Acknowledged' : ''}',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: a.resolved ? const Color(0xFF059669) : color),
                ),
              ],
            ),
          ),
          if (!a.acknowledged && widget.gateway.isCloudAdmin)
            TextButton(
              onPressed: _busy.contains(a.id) ? null : () => _ack(a),
              child: const Text('Acknowledge'),
            ),
        ],
      ),
    );
  }
}

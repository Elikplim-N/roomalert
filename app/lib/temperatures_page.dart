import 'dart:math' as math;
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'gateway_provider.dart';
import 'ui.dart';

/// One colour per probe number, so a probe keeps its colour in every view.
const seriesColors = [
  Color(0xFF257DE0),
  Color(0xFFF47230),
  Color(0xFF00B894),
  Color(0xFFF2A600),
  Color(0xFFEE7FAC),
  Color(0xFF008A17),
];

/// The factory limits are the sensor's own range, which means "never warn".
bool hasLimits(GatewayProvider gw) {
  if (gw.isCloudMode) {
    final d = gw.selectedCloudDevice;
    if (d?.minTemp == null || d?.maxTemp == null) return false;
  }
  return gw.alarmMin > -55 || gw.alarmMax < 125;
}

String limitsText(GatewayProvider gw) =>
    '${gw.alarmMin.toStringAsFixed(1)} to ${gw.alarmMax.toStringAsFixed(1)}°C';

class TemperaturesPage extends StatelessWidget {
  final GatewayProvider gateway;
  const TemperaturesPage({super.key, required this.gateway});

  @override
  Widget build(BuildContext context) {
    final gw = gateway;
    final hasRelay = !gw.isCloudMode && gw.hardwareConfig.relayPin >= 0;
    return PageBody(
      maxWidth: 880,
      children: [
        if (gw.isCloudMode && gw.cloudDevices.isNotEmpty) _DevicePicker(gw),
        _Summary(gw),
        if (gw.state == GatewayState.error)
          Notice(gw.lastError ?? 'The connection was lost.',
              tone: Tone.error, trailing: TextButton(onPressed: gw.connect, child: const Text('Retry'))),
        if (gw.ports.isNotEmpty) ...[
          const SizedBox(height: 24),
          Group(children: [for (final p in gw.ports) _ProbeRow(gw, p)]),
          if (hasRelay) ...[const SizedBox(height: 16), _RelayRow(gw)],
          const SizedBox(height: 32),
          HistoryChart(gateway: gw),
        ],
      ],
    );
  }
}

class _Summary extends StatelessWidget {
  final GatewayProvider gw;
  const _Summary(this.gw);

  ({String title, String text, bool alarm}) _status() {
    final limits = hasLimits(gw);
    final device = gw.selectedCloudDevice;
    if (gw.isCloudMode && gw.cloudDevices.isEmpty && gw.state == GatewayState.connected) {
      return (
        title: 'No devices yet',
        text: gw.isCloudAdmin
            ? 'Register a device on the website, then paste its key into the device under Settings, Website link.'
            : 'No devices have been assigned to your company yet.',
        alarm: false,
      );
    }
    if (gw.ports.isEmpty) {
      if (gw.state == GatewayState.error) return (title: 'Not connected', text: '', alarm: true);
      if (device != null && gw.state == GatewayState.connected) {
        return (title: 'Waiting for the first reading', text: 'This device has not sent any temperatures yet.', alarm: false);
      }
      return (title: 'Connecting…', text: '', alarm: false);
    }
    if (gw.isCloudMode && !gw.deviceOnline) {
      return (
        title: 'Device is offline',
        text: 'Last seen ${timeAgo(gw.lastSeen)}. The temperatures below are from then.',
        alarm: true,
      );
    }
    final out = limits ? gw.ports.where((p) => gw.isOutOfRange(p.temp)).toList() : const <SensorPort>[];
    final off = gw.ports.where((p) => !p.conn).toList();
    final range = limits
        ? 'Limits are ${limitsText(gw)}.'
        : gw.isCloudMode && !gw.isCloudAdmin
            ? 'Ask your administrator to set the lowest and highest temperature allowed.'
            : 'Set the lowest and highest temperature you allow${gw.isCloudMode ? ' at the device, under Settings, Limits,' : ' in Settings'} to be warned.';
    if (out.length > 1) return (title: '${out.length} probes are outside the limits', text: range, alarm: true);
    if (out.length == 1) {
      return (title: '${out[0].name} is too ${gw.isHot(out[0].temp) ? 'hot' : 'cold'}', text: range, alarm: true);
    }
    if (off.length == gw.ports.length) return (title: 'No probes connected', text: range, alarm: true);
    if (off.length > 1) return (title: '${off.length} probes are not connected', text: range, alarm: true);
    if (off.length == 1) return (title: '${off[0].name} is not connected', text: range, alarm: true);
    if (!limits) return (title: 'No temperature limits set', text: range, alarm: false);
    final n = gw.ports.length;
    return (title: n > 1 ? 'All $n probes are within limits' : 'Temperature is within limits', text: range, alarm: false);
  }

  @override
  Widget build(BuildContext context) {
    final s = _status();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          liveRegion: true,
          child: Text(s.title, style: headline.copyWith(color: s.alarm ? bad : ink)),
        ),
        if (s.text.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(s.text, style: body)),
      ],
    );
  }
}

class _ProbeRow extends StatelessWidget {
  final GatewayProvider gw;
  final SensorPort port;
  const _ProbeRow(this.gw, this.port);

  @override
  Widget build(BuildContext context) {
    final limits = hasLimits(gw);
    final temp = port.conn ? port.temp : null;
    final hot = limits && gw.isHot(temp), cold = limits && gw.isCold(temp);
    final alarm = hot || cold;
    final note = temp == null
        ? 'Not connected'
        : hot
            ? '${(temp - gw.alarmMax).toStringAsFixed(1)}° above the limit'
            : cold
                ? '${(gw.alarmMin - temp).toStringAsFixed(1)}° below the limit'
                : 'Probe ${port.port}';
    final gauge = limits && temp != null
        ? _RangeBar(temp: temp, min: gw.alarmMin, max: gw.alarmMax, alarm: alarm)
        : null;

    final name = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(port.name, style: rowTitle.copyWith(fontSize: 17)),
        const SizedBox(height: 2),
        Text(note, style: small.copyWith(color: alarm ? bad : muted)),
      ],
    );
    final value = Text.rich(
      TextSpan(
        text: temp?.toStringAsFixed(1) ?? '–',
        children: [if (temp != null) TextSpan(text: ' °C', style: body.copyWith(fontSize: 16, letterSpacing: 0))],
      ),
      style: TextStyle(
        fontSize: 32,
        height: 1.1,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.6,
        fontFeatures: const [FontFeature.tabularFigures()],
        color: temp == null ? const Color(0xFF98A2AD) : alarm ? bad : ink,
      ),
    );

    return LayoutBuilder(
      builder: (context, box) => box.maxWidth >= 600
          ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18),
              child: Row(children: [
                Expanded(flex: 5, child: name),
                const SizedBox(width: 24),
                Expanded(flex: 6, child: gauge ?? const SizedBox()),
                SizedBox(width: 150, child: Align(alignment: Alignment.centerRight, child: value)),
              ]),
            )
          : Padding(
              padding: const EdgeInsets.all(16),
              child: Column(children: [
                Row(children: [Expanded(child: name), const SizedBox(width: 12), value]),
                if (gauge != null) Padding(padding: const EdgeInsets.only(top: 12), child: gauge),
              ]),
            ),
    );
  }
}

/// Where the reading sits against the allowed range (the shaded middle half).
class _RangeBar extends StatelessWidget {
  final double temp, min, max;
  final bool alarm;
  const _RangeBar({required this.temp, required this.min, required this.max, required this.alarm});

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: SizedBox(
          height: 18,
          child: CustomPaint(
            size: Size.infinite,
            painter: _RangePainter((0.25 + (temp - min) / math.max(0.1, max - min) * 0.5).clamp(0.01, 0.99), alarm ? bad : ink),
          ),
        ),
      );
}

class _RangePainter extends CustomPainter {
  final double at;
  final Color color;
  _RangePainter(this.at, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    void bar(double left, double right, double h, Color c) => canvas.drawRRect(
        RRect.fromLTRBR(left, (size.height - h) / 2, right, (size.height + h) / 2, const Radius.circular(3)), Paint()..color = c);
    bar(0, size.width, 2, line);
    bar(size.width * 0.25, size.width * 0.75, 6, band);
    bar(size.width * at - 2, size.width * at + 2, size.height, color);
  }

  @override
  bool shouldRepaint(_RangePainter old) => old.at != at || old.color != color;
}

class _RelayRow extends StatelessWidget {
  final GatewayProvider gw;
  const _RelayRow(this.gw);

  @override
  Widget build(BuildContext context) => Group(children: [
        // Without the settings PIN the state is shown but cannot be changed.
        if (gw.settingsLocked)
          ValueRow('Relay', gw.relayState ? 'On' : 'Off')
        else
          SwitchListTile(
          title: const Text('Relay', style: rowTitle),
          subtitle: Text(gw.relayState ? 'On' : 'Off', style: small),
          value: gw.relayState,
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          onChanged: gw.state != GatewayState.connected
              ? null
              : (_) async {
                  final messenger = ScaffoldMessenger.of(context);
                  final err = await gw.toggleRelay();
                  if (err != null) messenger.showSnackBar(SnackBar(content: Text(err), backgroundColor: bad));
                },
        ),
      ]);
}

/// Shows which device is on screen; opens the list when there are several.
class _DevicePicker extends StatelessWidget {
  final GatewayProvider gw;
  const _DevicePicker(this.gw);

  Future<void> _open(BuildContext context) async {
    final id = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.white,
      isScrollControlled: true,
      constraints: BoxConstraints(maxWidth: 560, maxHeight: MediaQuery.sizeOf(context).height * 0.8),
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 12),
          children: [
            const Padding(padding: EdgeInsets.fromLTRB(20, 8, 20, 8), child: Text('Devices', style: rowTitle)),
            for (final d in gw.cloudDevices)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                title: Text(d.name, style: rowTitle),
                subtitle: Text(_describe(d), style: small.copyWith(color: _needsAttention(d) ? bad : muted)),
                trailing: d.deviceId == gw.cloudSelectedDeviceId ? const Icon(Icons.check, color: action) : null,
                onTap: () => Navigator.pop(context, d.deviceId),
              ),
          ],
        ),
      ),
    );
    if (id != null) gw.selectCloudDevice(id);
  }

  int _alerts(CloudDeviceSummary d) =>
      gw.cloudAlerts.where((a) => !a.acknowledged && a.deviceId == d.deviceId).length;

  bool _needsAttention(CloudDeviceSummary d) => _alerts(d) > 0 || (!d.online && d.lastSeenAt != null);

  String _describe(CloudDeviceSummary d) {
    final n = _alerts(d);
    return [
      d.online ? 'Online' : d.lastSeenAt == null ? 'Waiting for the first reading' : 'Offline, last seen ${timeAgo(d.lastSeenAt)}',
      if (n > 0) '$n ${n == 1 ? 'alert' : 'alerts'} to review',
      if (n == 0 && d.location.isNotEmpty) d.location,
    ].join('. ');
  }

  @override
  Widget build(BuildContext context) {
    final several = gw.cloudDevices.length > 1;
    final name = gw.selectedCloudDevice?.name ?? 'Choose a device';
    return Align(
      alignment: Alignment.centerLeft,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: several ? () => _open(context) : null,
        child: Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 12),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(
              child: Text(name, overflow: TextOverflow.ellipsis, style: rowTitle.copyWith(color: several ? action : muted)),
            ),
            if (several) const Icon(Icons.expand_more, color: action, size: 22),
          ]),
        ),
      ),
    );
  }
}

class HistoryChart extends StatelessWidget {
  final GatewayProvider gateway;
  const HistoryChart({super.key, required this.gateway});

  static String clock(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  static String _stamp(DateTime t, DateTime end) {
    final sameDay = t.year == end.year && t.month == end.month && t.day == end.day;
    return sameDay ? clock(t) : '${t.day}/${t.month} ${clock(t)}';
  }

  @override
  Widget build(BuildContext context) {
    final snaps = gateway.history;
    final lines = <int, List<FlSpot>>{};
    for (final s in snaps) {
      for (final p in s.ports) {
        if (p.conn && p.temp != null) {
          lines.putIfAbsent(p.port, () => []).add(FlSpot(s.timestamp.millisecondsSinceEpoch / 1000, p.temp!));
        }
      }
    }
    lines.removeWhere((_, spots) => spots.length < 2);
    if (lines.isEmpty) return const SizedBox.shrink();

    final temps = [for (final l in lines.values) for (final s in l) s.y];
    final lo = temps.reduce(math.min), hi = temps.reduce(math.max);
    // Bring a limit into view only when it is near the data, so a far-away
    // limit cannot flatten the line.
    final near = math.max(4.0, (hi - lo) * 1.5);
    final limits = [
      if (hasLimits(gateway))
        for (final l in [gateway.alarmMin, gateway.alarmMax])
          if (l > lo - near && l < hi + near) l,
    ];
    final minY = ([lo, ...limits].reduce(math.min) - 1).floorToDouble();
    final maxY = ([hi, ...limits].reduce(math.max) + 1).ceilToDouble();
    final step = math.max(1.0, ((maxY - minY) / 4).ceilToDouble());
    final names = {for (final p in gateway.ports) p.port: p.name};
    Color color(int port) => seriesColors[(port - 1) % seriesColors.length];
    final first = snaps.first.timestamp, last = snaps.last.timestamp;
    final bars = lines.entries.toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Recent temperatures', style: rowTitle),
        if (bars.length > 1)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(spacing: 16, runSpacing: 4, children: [
              for (final b in bars)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Container(width: 14, height: 3, color: color(b.key)),
                  const SizedBox(width: 6),
                  Flexible(child: Text(names[b.key] ?? 'Probe ${b.key}', style: small, overflow: TextOverflow.ellipsis)),
                ]),
            ]),
          ),
        const SizedBox(height: 16),
        SizedBox(
          height: 220,
          child: LineChart(LineChartData(
            minY: minY,
            maxY: maxY,
            borderData: FlBorderData(show: false),
            gridData: FlGridData(
              drawVerticalLine: false,
              horizontalInterval: step,
              getDrawingHorizontalLine: (_) => const FlLine(color: line, strokeWidth: 1),
            ),
            titlesData: FlTitlesData(
              topTitles: const AxisTitles(),
              rightTitles: const AxisTitles(),
              bottomTitles: const AxisTitles(),
              leftTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: 36,
                  interval: step,
                  minIncluded: false,
                  maxIncluded: false,
                  getTitlesWidget: (v, _) => Text('${v.toInt()}°', style: small.copyWith(fontSize: 13)),
                ),
              ),
            ),
            extraLinesData: ExtraLinesData(horizontalLines: [
              for (final l in limits)
                HorizontalLine(
                  y: l,
                  color: muted,
                  strokeWidth: 1,
                  dashArray: const [4, 4],
                  label: HorizontalLineLabel(
                    show: true,
                    alignment: Alignment.topRight,
                    style: small.copyWith(fontSize: 13),
                    labelResolver: (_) => 'Limit ${l.toStringAsFixed(1)}°',
                  ),
                ),
            ]),
            lineTouchData: LineTouchData(
              touchTooltipData: LineTouchTooltipData(
                getTooltipColor: (_) => ink,
                fitInsideHorizontally: true,
                fitInsideVertically: true,
                getTooltipItems: (spots) => [
                  for (final (i, s) in spots.indexed)
                    LineTooltipItem(
                      '${i == 0 ? '${_stamp(DateTime.fromMillisecondsSinceEpoch((s.x * 1000).round()), last)}\n' : ''}'
                      '${names[bars[s.barIndex].key] ?? 'Probe ${bars[s.barIndex].key}'}  ${s.y.toStringAsFixed(1)}°C',
                      const TextStyle(color: Colors.white, fontSize: 13, height: 1.5),
                    ),
                ],
              ),
            ),
            lineBarsData: [
              for (final b in bars)
                LineChartBarData(
                  spots: b.value,
                  color: color(b.key),
                  barWidth: 2,
                  isStrokeCapRound: true,
                  dotData: const FlDotData(show: false),
                ),
            ],
          )),
        ),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.only(left: 36),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text(_stamp(first, last), style: small.copyWith(fontSize: 13)),
            Text(clock(last), style: small.copyWith(fontSize: 13)),
          ]),
        ),
      ],
    );
  }
}

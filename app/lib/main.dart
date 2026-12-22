import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'alerts_page.dart';
import 'gateway_provider.dart';
import 'login_screen.dart';
import 'settings_page.dart';
import 'temperatures_page.dart';
import 'ui.dart';

void main() => runApp(
      ChangeNotifierProvider(create: (_) => GatewayProvider(), child: const TSenseApp()),
    );

class TSenseApp extends StatelessWidget {
  const TSenseApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'T-Sense',
        debugShowCheckedModeBanner: false,
        theme: appTheme(),
        home: const HomeShell(),
      );
}

enum HomeTab {
  temperatures('Temperatures', Icons.thermostat_outlined),
  alerts('Alerts', Icons.notifications_none),
  settings('Settings', Icons.settings_outlined);

  final String label;
  final IconData icon;
  const HomeTab(this.label, this.icon);

  /// An account has nothing to configure here, so the tab is not "Settings".
  String title(GatewayProvider gw) => this == settings && gw.isCloudMode ? 'Account' : label;
}

/// Signed out: the sign-in screen. Signed in: two or three tabs, at the bottom
/// on phones and along the top on wide screens.
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  HomeTab _tab = HomeTab.temperatures;

  @override
  Widget build(BuildContext context) {
    final gw = context.watch<GatewayProvider>();
    if (!gw.ready) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (gw.session == SessionKind.none) {
      _tab = HomeTab.temperatures;
      return const Scaffold(body: LoginScreen());
    }

    // Alerts are kept by the cloud server; a device on its own has no list.
    final tabs = [for (final t in HomeTab.values) if (t != HomeTab.alerts || gw.isCloudMode) t];
    final tab = tabs.contains(_tab) ? _tab : HomeTab.temperatures;
    final wide = MediaQuery.sizeOf(context).width >= 800;
    final openAlerts = gw.isCloudMode ? gw.openCloudAlertCount : 0;

    return Scaffold(
      appBar: wide
          ? PreferredSize(
              preferredSize: const Size.fromHeight(64),
              child: _TopBar(titleOf: (t) => t.title(gw), tabs: tabs, current: tab, openAlerts: openAlerts, onSelect: (t) => setState(() => _tab = t)),
            )
          : null,
      body: switch (tab) {
        HomeTab.temperatures => TemperaturesPage(gateway: gw),
        HomeTab.alerts => AlertsPage(gateway: gw),
        HomeTab.settings => SettingsPage(gateway: gw),
      },
      bottomNavigationBar: wide
          ? null
          : DecoratedBox(
              decoration: const BoxDecoration(border: Border(top: BorderSide(color: line))),
              child: NavigationBar(
                selectedIndex: tabs.indexOf(tab),
                onDestinationSelected: (i) => setState(() => _tab = tabs[i]),
                destinations: [
                  for (final t in tabs)
                    NavigationDestination(
                      icon: Badge(
                        isLabelVisible: t == HomeTab.alerts && openAlerts > 0,
                        label: Text('$openAlerts'),
                        backgroundColor: bad,
                        child: Icon(t == HomeTab.settings && gw.isCloudMode ? Icons.person_outline : t.icon),
                      ),
                      label: t.title(gw),
                    ),
                ],
              ),
            ),
    );
  }
}

class _TopBar extends StatelessWidget {
  final List<HomeTab> tabs;
  final HomeTab current;
  final int openAlerts;
  final ValueChanged<HomeTab> onSelect;
  final String Function(HomeTab) titleOf;
  const _TopBar({required this.tabs, required this.current, required this.openAlerts, required this.onSelect, required this.titleOf});

  @override
  Widget build(BuildContext context) => Container(
        decoration: const BoxDecoration(color: Colors.white, border: Border(bottom: BorderSide(color: line))),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.center,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 880),
          child: Row(
            children: [
              const Text('T-Sense', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -0.3)),
              const Spacer(),
              for (final t in tabs)
                InkWell(
                  onTap: () => onSelect(t),
                  child: Container(
                    height: 64,
                    margin: const EdgeInsets.only(left: 24),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      border: Border(
                        top: const BorderSide(color: Colors.transparent, width: 2),
                        bottom: BorderSide(color: t == current ? action : Colors.transparent, width: 2),
                      ),
                    ),
                    child: Row(
                      children: [
                        Text(titleOf(t), style: rowTitle.copyWith(color: t == current ? ink : muted)),
                        if (t == HomeTab.alerts && openAlerts > 0) ...[
                          const SizedBox(width: 8),
                          Badge(label: Text('$openAlerts'), backgroundColor: bad),
                        ],
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
}

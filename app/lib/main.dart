import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:fl_chart/fl_chart.dart';
import 'gateway_provider.dart';
import 'hardware_config_card.dart';
import 'cloud_views.dart';
import 'login_screen.dart';

void main() {
  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => GatewayProvider()),
      ],
      child: const TSenseApp(),
    ),
  );
}

// Elegant Light Theme Palette (Matches User Screenshot)
const bgColor = Color(0xFFF4F7F6);
const sidebarColor = Colors.white;
const cardColor = Colors.white;
const glassBorder = Color(0xFFE2E8F0);
const accentColor = Color(0xFF10B981); // Emerald/Green from screenshot
const successColor = Color(0xFF10B981);
const warningColor = Color(0xFFFB923C);
const dangerColor = Color(0xFFEF4444);

class TSenseApp extends StatelessWidget {
  const TSenseApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'T-Sense',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.light,
      theme: ThemeData.light().copyWith(
        scaffoldBackgroundColor: bgColor,
        primaryColor: accentColor,
        appBarTheme: const AppBarTheme(
          backgroundColor: Colors.white,
          foregroundColor: Color(0xFF1E293B),
          elevation: 0,
        ),
        colorScheme: const ColorScheme.light(
          primary: accentColor,
          secondaryContainer: Color(0xFFD1FAE5),
          onSecondaryContainer: Color(0xFF065F46),
          outline: Color(0xFFCBD5E1),
          surface: cardColor,
          background: bgColor,
        ),
        textTheme: ThemeData.light().textTheme.apply(
              fontFamily: 'Inter',
              bodyColor: const Color(0xFF1E293B),
              displayColor: const Color(0xFF1E293B),
            ),
      ),
      home: const DashboardScreen(),
    );
  }
}

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  int _activeNavIndex = 0; // 0: Dashboard, 1: Devices, 2: Alerts, 3: Settings

  void _logout(GatewayProvider gateway) {
    setState(() => _activeNavIndex = 0);
    gateway.signOut();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Consumer<GatewayProvider>(
        builder: (context, gateway, _) {
          if (!gateway.ready) {
            return const Center(child: CircularProgressIndicator());
          }
          if (gateway.session == SessionKind.none) {
            return LoginScreen(
              // Technicians are here to commission a board: open Settings first.
              onTechnicianConnected: () => setState(() => _activeNavIndex = 3),
            );
          }
          if (gateway.session == SessionKind.cloud && !gateway.isCloudAdmin) {
            return _CustomerDashboard(onLogout: () => _logout(gateway));
          }

          return LayoutBuilder(
            builder: (context, constraints) {
              final isDesktop = constraints.maxWidth > 950;
              final isTablet = constraints.maxWidth > 650 && constraints.maxWidth <= 950;

              // Build App Layout
              return Row(
                children: [
                  // Desktop Sidebar
                  if (isDesktop) _buildSidebar(context, gateway),
                  
                  // Main Body
                  Expanded(
                    child: Column(
                      children: [
                        // Glassmorphic Top Header
                        _buildHeader(context, gateway, isDesktop),
                        
                        // Main Scrollable View Dashboard
                        Expanded(
                          child: SingleChildScrollView(
                            physics: const BouncingScrollPhysics(),
                            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                ConnectionBanner(gateway: gateway),
                                if (_activeNavIndex < 2) DeviceSwitcherBar(gateway: gateway),
                                switch (_activeNavIndex) {
                                  0 => _buildDashboardView(gateway, isDesktop, isTablet),
                                  1 => _buildDevicesView(gateway),
                                  2 => gateway.isCloudMode
                                      ? CloudAlertsView(gateway: gateway)
                                      : _buildAlertsView(gateway),
                                  _ => _buildSettingsView(gateway),
                                },
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
      bottomNavigationBar: Consumer<GatewayProvider>(
        builder: (context, gateway, _) {
          final fullDashboard = gateway.session == SessionKind.technician ||
              (gateway.session == SessionKind.cloud && gateway.isCloudAdmin);
          if (fullDashboard && MediaQuery.sizeOf(context).width <= 950) {
            return _buildMobileNavBar(gateway);
          }
          return const SizedBox.shrink();
        },
      ),
    );
  }

  // --- Layout Helper Builders ---

  Widget _buildSidebar(BuildContext context, GatewayProvider gateway) {
    return Container(
      width: 260,
      padding: const EdgeInsets.all(24),
      decoration: const BoxDecoration(
        color: sidebarColor,
        border: Border(right: BorderSide(color: glassBorder)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Logo & Brand Header
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFF0ABFBC), Color(0xFF2563EB)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: [
                    BoxShadow(
                      color: accentColor.withOpacity(0.3),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: const Icon(Icons.thermostat, color: Colors.white, size: 24),
              ),
              const SizedBox(width: 14),
              const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'T-Sense',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.5,
                      color: Color(0xFF1E293B),
                    ),
                  ),
                  Text(
                    'GATEWAY NODE',
                    style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.5,
                      color: Color(0xFF8A99AD),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 40),

          // Sidebar Navigation Items
          _buildSidebarNavItem(0, Icons.dashboard_outlined, Icons.dashboard, 'Dashboard'),
          _buildSidebarNavItem(1, Icons.lan_outlined, Icons.lan, 'Devices & Nodes'),
          _buildSidebarNavItem(2, Icons.notifications_none, Icons.notifications, 'Active Alerts'),
          _buildSidebarNavItem(3, Icons.settings_outlined, Icons.settings, 'Connection Settings'),

          const Spacer(),

          // Bottom Gateway Status Box
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _buildPulseIndicator(gateway),
                    const SizedBox(width: 8),
                    Text(
                      switch (gateway.state) {
                        GatewayState.connected => gateway.deviceOnline ? 'LIVE' : 'DEVICE OFFLINE',
                        GatewayState.error => 'NO CONNECTION',
                        _ => 'CONNECTING',
                      },
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.5,
                        color: gateway.deviceOnline ? successColor : warningColor,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  gateway.isCloudMode
                      ? (gateway.cloudCompany.isEmpty ? 'Cloud account' : gateway.cloudCompany)
                      : 'Direct to board',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Color(0xFF475569)),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 4.0),
                  child: Text(
                    gateway.isCloudMode
                        ? (gateway.cloudSelectedDeviceId.isNotEmpty
                            ? 'Device: ${gateway.cloudSelectedDeviceId}'
                            : 'Cloud: ${gateway.cloudBaseUrl}')
                        : 'IP: ${gateway.ipAddress}',
                    style: const TextStyle(fontSize: 10, color: Color(0xFF94A3B8)),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSidebarNavItem(int index, IconData outlineIcon, IconData filledIcon, String label) {
    final isActive = _activeNavIndex == index;
    return GestureDetector(
      onTap: () => setState(() => _activeNavIndex = index),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: isActive ? accentColor.withOpacity(0.08) : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isActive ? accentColor.withOpacity(0.15) : Colors.transparent,
          ),
        ),
        child: Row(
          children: [
            Icon(
              isActive ? filledIcon : outlineIcon,
              color: isActive ? accentColor : const Color(0xFF64748B),
              size: 20,
            ),
            const SizedBox(width: 14),
            Text(
              label,
              style: TextStyle(
                color: isActive ? accentColor : const Color(0xFF475569),
                fontWeight: isActive ? FontWeight.bold : FontWeight.w500,
                fontSize: 14,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMobileNavBar(GatewayProvider gateway) {
    return Container(
      decoration: BoxDecoration(
        color: sidebarColor,
        border: const Border(top: BorderSide(color: glassBorder)),
      ),
      child: BottomNavigationBar(
        currentIndex: _activeNavIndex,
        onTap: (index) => setState(() => _activeNavIndex = index),
        backgroundColor: Colors.transparent,
        elevation: 0,
        selectedItemColor: accentColor,
        unselectedItemColor: const Color(0xFF94A3B8),
        showUnselectedLabels: true,
        type: BottomNavigationBarType.fixed,
        selectedLabelStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
        unselectedLabelStyle: const TextStyle(fontSize: 11),
        items: [
          const BottomNavigationBarItem(icon: Icon(Icons.dashboard), label: 'Dashboard'),
          const BottomNavigationBarItem(icon: Icon(Icons.lan), label: 'Devices'),
          BottomNavigationBarItem(
            icon: Badge(
              isLabelVisible: gateway.isCloudMode && gateway.openCloudAlertCount > 0,
              label: Text('${gateway.openCloudAlertCount}'),
              child: const Icon(Icons.notifications),
            ),
            label: 'Alerts',
          ),
          const BottomNavigationBarItem(icon: Icon(Icons.settings), label: 'Settings'),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context, GatewayProvider gateway, bool isDesktop) {
    final hasError = gateway.state == GatewayState.error;
    final connectedPorts = gateway.connectedCount;
    final totalPorts = gateway.ports.length;
    final healthy = gateway.deviceOnline &&
        totalPorts > 0 &&
        connectedPorts == totalPorts &&
        !gateway.ports.any((p) => gateway.isOutOfRange(p.temp));

    return Container(
      height: 76,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: const BoxDecoration(
        color: sidebarColor,
        border: Border(bottom: BorderSide(color: glassBorder)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          if (!isDesktop) ...[
            Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFF0ABFBC), Color(0xFF2563EB)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(Icons.thermostat, color: Colors.white, size: 20),
                ),
                const SizedBox(width: 8),
                const Text(
                  'T-SENSE',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, letterSpacing: 1),
                ),
              ],
            ),
          ] else ...[
            // Desktop Section Header Info
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  _activeNavIndex == 0
                      ? 'SYSTEM MONITORING'
                      : _activeNavIndex == 1
                          ? 'GATEWAY CONTROLLER'
                          : _activeNavIndex == 2
                              ? 'SYSTEM ALERTS'
                              : 'GATEWAY SETTINGS',
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 2,
                    color: Color(0xFF64748B),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _activeNavIndex == 0
                      ? 'Live Telemetry Dashboard'
                      : _activeNavIndex == 1
                          ? 'Manage Nodes & Sensors'
                          : _activeNavIndex == 2
                              ? 'Active Warnings & Events'
                              : 'Configure System Uplinks',
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFF1E293B)),
                ),
              ],
            ),
          ],

          // Right Header Widgets
          Row(
            children: [
              // System Health Indicator Widget
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: (hasError
                          ? dangerColor
                          : healthy
                              ? successColor
                              : warningColor)
                      .withOpacity(0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: (hasError
                            ? dangerColor
                            : healthy
                                ? successColor
                                : warningColor)
                        .withOpacity(0.15),
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: hasError
                            ? dangerColor
                            : healthy
                                ? successColor
                                : warningColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      hasError
                          ? 'NO CONNECTION'
                          : healthy
                              ? 'HEALTHY'
                              : 'CHECK DEVICE',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: hasError
                            ? dangerColor
                            : healthy
                                ? successColor
                                : warningColor,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(width: 12),
              
              IconButton(
                icon: const Icon(Icons.logout, color: Colors.redAccent),
                tooltip: 'Log Out',
                onPressed: () => _logout(gateway),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // --- Subviews ---

  Widget _buildDashboardView(GatewayProvider gateway, bool isDesktop, bool isTablet) {
    final selectedPortData = gateway.ports.firstWhere(
      (p) => p.port == gateway.selectedPort,
      orElse: () => SensorPort(port: gateway.selectedPort, name: 'Zone ${gateway.selectedPort}', temp: null, conn: false),
    );

    if (isDesktop) {
      // Desktop Grid Layout
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Stat Cards
          Row(
            children: [
              Expanded(
                child: _buildQuickStatCard(
                  Icons.thermostat,
                  'Active Temp',
                  selectedPortData.conn && selectedPortData.temp != null
                      ? '${selectedPortData.temp!.toStringAsFixed(1)}°C'
                      : '--.-',
                  'Zone ${gateway.selectedPort} selected',
                  accentColor,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: _buildQuickStatCard(
                  Icons.online_prediction,
                  'Sensors Status',
                  '${gateway.connectedCount} / ${gateway.ports.length}',
                  'Hardware ports report online',
                  successColor,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: _buildQuickStatCard(
                  Icons.dns_outlined,
                  'Device',
                  gateway.deviceOnline ? 'Online' : 'Offline',
                  gateway.isCloudMode
                      ? 'Last data ${timeAgo(gateway.selectedCloudDevice?.lastSeenAt)}'
                      : (gateway.modelName.isEmpty ? gateway.ipAddress : gateway.modelName),
                  gateway.deviceOnline ? successColor : warningColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),

          // Main split dashboard layout
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Left Panel (Sensor Grid + Relay Controller)
              Expanded(
                flex: 4,
                child: Column(
                  children: [
                    _buildPortsCard(gateway),
                    const SizedBox(height: 16),
                    _buildRelayCard(gateway),
                  ],
                ),
              ),
              const SizedBox(width: 20),

              // Right Panel (Trend + Alert Stream)
              Expanded(
                flex: 5,
                child: Column(
                  children: [
                    _buildTrendCard(gateway),
                    const SizedBox(height: 16),
                    _buildMiniAlertStream(gateway),
                  ],
                ),
              ),
            ],
          ),
        ],
      );
    } else {
      // Mobile / Tablet Stacked Layout
      return Column(
        children: [

          _buildPortsCard(gateway),
          const SizedBox(height: 16),
          _buildRelayCard(gateway),
          const SizedBox(height: 16),
          _buildTrendCard(gateway),
          const SizedBox(height: 16),
          _buildMiniAlertStream(gateway),
        ],
      );
    }
  }

  Widget _buildDevicesView(GatewayProvider gateway) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Physical Node Config',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Color(0xFF1E293B)),
        ),
        const SizedBox(height: 8),
        const Text(
          'T-Sense reads between 1 and 6 high-precision digital DS18B20 temperature probes. Below is the mapping of online channels and their zone renaming rules.',
          style: TextStyle(color: Color(0xFF64748B), fontSize: 13),
        ),
        const SizedBox(height: 24),
        if (gateway.isCloudMode)
          const Padding(
            padding: EdgeInsets.only(bottom: 16),
            child: Text(
              'Zone names are stored on the board. To rename one, connect with On-site setup.',
              style: TextStyle(color: warningColor, fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 420,
            crossAxisSpacing: 16,
            mainAxisSpacing: 16,
            mainAxisExtent: 170,
          ),
          itemCount: gateway.ports.length,
          itemBuilder: (context, idx) => _PortRenameCard(
            key: ValueKey('rename_${gateway.ports[idx].port}'),
            port: gateway.ports[idx],
            gateway: gateway,
          ),
        ),
      ],
    );
  }

  Widget _buildAlertsView(GatewayProvider gateway) {
    final alertItems = _generateAlertItems(gateway);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'Event Logger',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Color(0xFF1E293B)),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: dangerColor.withOpacity(0.1),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: dangerColor.withOpacity(0.2)),
              ),
              child: Text(
                '${alertItems.where((a) => a.type == 'error').length} ACTIVE WARNINGS',
                style: const TextStyle(color: dangerColor, fontWeight: FontWeight.bold, fontSize: 9, letterSpacing: 0.5),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'Safe range is ${gateway.alarmMin.toStringAsFixed(1)}°C – ${gateway.alarmMax.toStringAsFixed(1)}°C. Probes outside this band are recorded below in real-time.',
          style: const TextStyle(color: Color(0xFF64748B), fontSize: 13),
        ),
        const SizedBox(height: 24),
        if (alertItems.isEmpty)
          const Center(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 60),
              child: Column(
                children: [
                  Icon(Icons.check_circle_outline, color: successColor, size: 48),
                  SizedBox(height: 16),
                  Text('No anomalies detected in the system.', style: TextStyle(color: Color(0xFF64748B), fontSize: 14)),
                ],
              ),
            ),
          )
        else
          ListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: alertItems.length,
            itemBuilder: (context, idx) {
              final a = alertItems[idx];
              final isErr = a.type == 'error';
              return Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: cardColor,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: glassBorder),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: (isErr ? dangerColor : successColor).withOpacity(0.08),
                        shape: BoxShape.circle,
                        border: Border.all(color: (isErr ? dangerColor : successColor).withOpacity(0.15)),
                      ),
                      child: Icon(
                        isErr ? Icons.warning_amber_rounded : Icons.check_circle_outline,
                        color: isErr ? dangerColor : successColor,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(a.title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                              Text(a.time, style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 11)),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(a.desc, style: const TextStyle(color: Color(0xFF64748B), fontSize: 12)),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _buildSettingsView(GatewayProvider gateway) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'System Configurations',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Color(0xFF1E293B)),
        ),
        const SizedBox(height: 8),
        const Text(
          'Manage device uplinks, storage bounds, alarm rules thresholds, and hardware diagnostics.',
          style: TextStyle(color: Color(0xFF64748B), fontSize: 13),
        ),
        const SizedBox(height: 24),
        if (gateway.isCloudMode) ...[
          RenderCloudMonitorCard(gateway: gateway),
          const SizedBox(height: 20),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: cardColor,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: glassBorder),
            ),
            child: const Text(
              'Pins, alarm limits, calibration and Wi-Fi are stored on the board itself. '
              'To change them, stand near the board and use On-site setup (log out, or switch to Local LAN above).',
              style: TextStyle(fontSize: 13, color: Color(0xFF64748B)),
            ),
          ),
        ] else ...[
          // Commissioning steps first, in the order a technician does them.
          HardwarePinConfigCard(gateway: gateway),
          const SizedBox(height: 20),
          CloudUplinkCard(gateway: gateway),
          const SizedBox(height: 20),
          _buildAlarmRulesCard(gateway),
          const SizedBox(height: 20),
          _buildCalibrationCard(gateway),
          const SizedBox(height: 20),
          _buildSystemUtilitiesCard(gateway),
          const SizedBox(height: 20),
          _buildSDStorageCard(gateway),
          const SizedBox(height: 20),
          _buildSettingsForm(gateway),
          const SizedBox(height: 20),
          RenderCloudMonitorCard(gateway: gateway),
        ],
      ],
    );
  }

  Widget _buildRelayCard(GatewayProvider gateway) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'AUXILIARY CONTROL RELAY',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF475569),
                  letterSpacing: 1.0,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: (gateway.relayState ? successColor : warningColor).withOpacity(0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  gateway.relayState ? 'CLOSED / ON' : 'OPEN / OFF',
                  style: TextStyle(
                    fontSize: 10,
                    color: gateway.relayState ? successColor : warningColor,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Aux Relay Switch',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      gateway.isCloudMode
                          ? 'Shown for information. Switch it on site.'
                          : gateway.hardwareConfig.relayPin < 0
                              ? 'This board has no relay configured.'
                              : gateway.relayState
                                  ? 'Relay switch contacts are closed (powering load).'
                                  : 'Relay switch contacts are open (load disconnected).',
                      style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                    ),
                  ],
                ),
              ),
              Switch.adaptive(
                value: gateway.relayState,
                activeColor: successColor,
                onChanged: gateway.isCloudMode || gateway.hardwareConfig.relayPin < 0
                    ? null
                    : (val) => reportAction(
                          context,
                          gateway.toggleRelay(),
                          val ? 'Relay switched on' : 'Relay switched off',
                        ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAlarmRulesCard(GatewayProvider gateway) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: glassBorder),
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
                    Text('Temperature Limits', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                    SizedBox(height: 2),
                    Text('Set the lowest and highest temperature allowed for every probe on this board.', style: TextStyle(fontSize: 11, color: Color(0xFF64748B))),
                  ],
                ),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: accentColor.withOpacity(0.08),
                  foregroundColor: accentColor,
                  elevation: 0,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () => reportAction(context, gateway.testBuzzer(), 'The buzzer should be sounding now'),
                icon: const Icon(Icons.volume_up, size: 16),
                label: const Text('Test Buzzer', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Min limit', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        Text('${gateway.alarmMin.toStringAsFixed(1)}°C', style: const TextStyle(fontSize: 12, color: dangerColor, fontWeight: FontWeight.bold)),
                      ],
                    ),
                    Slider(
                      value: gateway.alarmMin.clamp(-55.0, 125.0),
                      min: -55.0,
                      max: 125.0,
                      activeColor: dangerColor,
                      inactiveColor: const Color(0xFFE2E8F0),
                      divisions: 360,
                      onChanged: (val) =>
                          gateway.previewAlarmRules(gateway.alarmMax, val.clamp(-55.0, gateway.alarmMax - 1)),
                      onChangeEnd: (_) => reportAction(
                          context, gateway.saveAlarmRules(gateway.alarmMax, gateway.alarmMin), 'Alarm limits saved'),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 24),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Max limit', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        Text('${gateway.alarmMax.toStringAsFixed(1)}°C', style: const TextStyle(fontSize: 12, color: dangerColor, fontWeight: FontWeight.bold)),
                      ],
                    ),
                    Slider(
                      value: gateway.alarmMax.clamp(-55.0, 125.0),
                      min: -55.0,
                      max: 125.0,
                      activeColor: dangerColor,
                      inactiveColor: const Color(0xFFE2E8F0),
                      divisions: 360,
                      onChanged: (val) =>
                          gateway.previewAlarmRules(val.clamp(gateway.alarmMin + 1, 125.0), gateway.alarmMin),
                      onChangeEnd: (_) => reportAction(
                          context, gateway.saveAlarmRules(gateway.alarmMax, gateway.alarmMin), 'Alarm limits saved'),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            'If a probe goes below ${gateway.alarmMin.toStringAsFixed(1)}°C or above ${gateway.alarmMax.toStringAsFixed(1)}°C, its light on the board flashes. The buzzer does not sound.',
            style: const TextStyle(fontSize: 11, fontStyle: FontStyle.italic, color: Color(0xFF94A3B8)),
          ),
        ],
      ),
    );
  }

  Widget _buildSDStorageCard(GatewayProvider gateway) {
    final uptimeHrs = gateway.uptimeSecs ~/ 3600;
    final uptimeMins = (gateway.uptimeSecs % 3600) ~/ 60;
    final uptimeS = gateway.uptimeSecs % 60;
    final capMB = gateway.sdCap;
    final usedMB = gateway.sdUsed;
    final double pct = capMB > 0 ? (usedMB / capMB).clamp(0.0, 1.0) : 0.0;

    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('SD Card Telemetry Storage', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
          const SizedBox(height: 2),
          const Text('View local SD log files capacity, system uptime status, and log exports.', style: TextStyle(fontSize: 11, color: Color(0xFF64748B))),
          const SizedBox(height: 20),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 24,
            runSpacing: 12,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('System Uptime', style: TextStyle(fontSize: 11, color: Color(0xFF64748B), fontWeight: FontWeight.bold)),
                  const SizedBox(height: 4),
                  Text('$uptimeHrs hrs $uptimeMins mins $uptimeS secs', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
                ],
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  const Text('SD Card Size', style: TextStyle(fontSize: 11, color: Color(0xFF64748B), fontWeight: FontWeight.bold)),
                  const SizedBox(height: 4),
                  Text(capMB > 0 ? '$capMB MB total' : 'No SD Card detected', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (capMB > 0) ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('SD Storage Fullness', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                Text('$usedMB MB / $capMB MB (${(pct * 100).toStringAsFixed(1)}%)', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: pct,
                backgroundColor: const Color(0xFFE2E8F0),
                valueColor: AlwaysStoppedAnimation<Color>(pct > 0.9 ? dangerColor : accentColor),
                minHeight: 8,
              ),
            ),
            const SizedBox(height: 20),
          ],
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: accentColor,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  onPressed: () async {
                    final link = 'http://${gateway.ipAddress}/api/sd/download';
                    await Clipboard.setData(ClipboardData(text: link));
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Download link copied. Paste it into your browser (user "admin", your board password).'),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  },
                  icon: const Icon(Icons.download, size: 16),
                  label: const Text('Copy CSV Link', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: dangerColor,
                    side: const BorderSide(color: dangerColor),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  onPressed: () {
                    showDialog(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('Clear SD Card Log?'),
                        content: const Text('This permanently deletes every temperature logged on the SD card.'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                          TextButton(
                            onPressed: () {
                              Navigator.pop(ctx);
                              reportAction(context, gateway.clearSDLog(), 'SD card log cleared');
                            },
                            child: const Text('Clear SD Log', style: TextStyle(color: dangerColor)),
                          ),
                        ],
                      ),
                    );
                  },
                  icon: const Icon(Icons.delete_forever, size: 16),
                  label: const Text('Clear SD Log', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCalibrationCard(GatewayProvider gateway) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Sensor Calibration Offsets', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
          const SizedBox(height: 2),
          const Text('Fine-tune individual port temperature values to calibrate external probe sensors.', style: TextStyle(fontSize: 11, color: Color(0xFF64748B))),
          const SizedBox(height: 20),
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: gateway.ports.length,
            separatorBuilder: (context, index) => const Divider(color: Color(0xFFE2E8F0), height: 24),
            itemBuilder: (context, idx) {
              final p = gateway.ports[idx];
              final currentOffset = gateway.offsets.length > idx ? gateway.offsets[idx] : 0.0;
              return _CalibrationRow(
                key: ValueKey('cal_${p.port}'),
                port: p,
                offset: currentOffset,
                gateway: gateway,
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSystemUtilitiesCard(GatewayProvider gateway) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('System Utilities & Maintenance', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
          const SizedBox(height: 2),
          const Text('Manage device clocks, network credentials routers config, and reboot controls.', style: TextStyle(fontSize: 11, color: Color(0xFF64748B))),
          const SizedBox(height: 20),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('RTC Hardware Clock Sync', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                    SizedBox(height: 2),
                    Text('Synchronize device internal RTC time with this machine local clock.', style: TextStyle(fontSize: 11, color: Color(0xFF64748B))),
                  ],
                ),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: accentColor.withOpacity(0.08),
                  foregroundColor: accentColor,
                  elevation: 0,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () => reportAction(context, gateway.syncTime(), 'Board clock set to this device\'s time'),
                icon: const Icon(Icons.sync, size: 16),
                label: const Text('Sync RTC Clock', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
          const Divider(color: Color(0xFFE2E8F0), height: 32),
          const Text('Update Wi-Fi Station Mode Router Credentials', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          const Text('Provide SSID and Password to connect the node to local network routers.', style: TextStyle(fontSize: 11, color: Color(0xFF64748B))),
          const SizedBox(height: 16),
          _WifiCredsForm(gateway: gateway),
          const Divider(color: Color(0xFFE2E8F0), height: 32),
          const Text('Board Password', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          const Text('Replace the factory default "admin" so nobody else on the network can change settings.',
              style: TextStyle(fontSize: 11, color: Color(0xFF64748B))),
          const SizedBox(height: 16),
          _BoardPasswordForm(gateway: gateway),
          const Divider(color: Color(0xFFE2E8F0), height: 32),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Reboot Gateway Hub', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: dangerColor)),
                    SizedBox(height: 2),
                    Text('Warning: This reboots the micro-controller, causing brief telemetries loss.', style: TextStyle(fontSize: 11, color: Color(0xFF64748B))),
                  ],
                ),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: dangerColor,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                ),
                onPressed: () {
                  showDialog(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('Reboot Hub Device?'),
                      content: const Text('Are you sure you want to reboot the gateway controller hardware? Direct WiFi polling will disconnect briefly.'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                        TextButton(
                          onPressed: () {
                            Navigator.pop(ctx);
                            reportAction(context, gateway.rebootHub(), 'The board is rebooting');
                          },
                          child: const Text('Reboot Hub', style: TextStyle(color: dangerColor)),
                        ),
                      ],
                    ),
                  );
                },
                icon: const Icon(Icons.restart_alt, size: 16),
                label: const Text('Reboot Hub', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // --- Widget Elements ---

  Widget _buildQuickStatCard(IconData icon, String label, String value, String description, Color color) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                label.toUpperCase(),
                style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: Color(0xFF64748B), letterSpacing: 1.5),
              ),
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: color.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(icon, color: color, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(value, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: Color(0xFF1E293B))),
          const SizedBox(height: 4),
          Text(description, style: const TextStyle(fontSize: 10, color: Color(0xFF64748B))),
        ],
      ),
    );
  }

  Widget _buildPortsCard(GatewayProvider gateway) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('SENSOR PORT GRID', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Color(0xFF475569))),
              Text(
                '${gateway.connectedCount}/${gateway.ports.length} ONLINE',
                style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
              ),
            ],
          ),
          const SizedBox(height: 16),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 170,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
              mainAxisExtent: 88,
            ),
            itemCount: gateway.ports.length,
            itemBuilder: (context, idx) {
              final p = gateway.ports[idx];
              final isSel = p.port == gateway.selectedPort;
              final isHot = gateway.isOutOfRange(p.temp);

              return GestureDetector(
                onTap: () => gateway.setSelectedPort(p.port),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: isSel ? accentColor.withOpacity(0.08) : Colors.transparent,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: isSel
                          ? accentColor
                          : p.conn
                              ? const Color(0xFFE2E8F0)
                              : dangerColor.withOpacity(0.2),
                      width: isSel ? 1.5 : 1.0,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: p.conn ? (isHot ? warningColor : successColor) : dangerColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                          Text('#${p.port}', style: const TextStyle(fontSize: 10, color: Color(0xFF94A3B8), fontWeight: FontWeight.bold)),
                        ],
                      ),
                      Text(
                        p.conn && p.temp != null ? '${p.temp!.toStringAsFixed(1)}°C' : '--.-',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w900,
                          color: p.conn ? const Color(0xFF1E293B) : const Color(0xFFCBD5E1),
                        ),
                      ),
                      Text(
                        p.name,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 10, color: Color(0xFF64748B)),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildTrendCard(GatewayProvider gateway) {
    final spots = <FlSpot>[];
    for (int i = 0; i < gateway.history.length; i++) {
      final t = gateway.history[i].portById(gateway.selectedPort)?.temp;
      if (t != null) spots.add(FlSpot(i.toDouble(), t));
    }

    return Container(
      height: 300,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'ZONE ${gateway.selectedPort} THERMAL TREND',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF475569)),
                  ),
                  const SizedBox(height: 2),
                  const Text('Real-time DS18B20 micro-fluctuations', style: TextStyle(fontSize: 10, color: Color(0xFF64748B))),
                ],
              ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: accentColor.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(gateway.isCloudMode ? 'Last 50 readings' : 'Live', style: const TextStyle(fontSize: 10, color: accentColor, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
          const SizedBox(height: 24),
          Expanded(
            child: spots.length < 2
                ? const Center(child: Text('Collecting enough samples…', style: TextStyle(color: Color(0xFF64748B), fontSize: 13)))
                : LineChart(
                    LineChartData(
                      gridData: FlGridData(
                        show: true,
                        drawVerticalLine: false,
                        getDrawingHorizontalLine: (v) => FlLine(
                          color: const Color(0xFFE2E8F0),
                          strokeWidth: 1,
                        ),
                      ),
                      titlesData: FlTitlesData(
                        show: true,
                        topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                        rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                        bottomTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                        leftTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            reservedSize: 32,
                            getTitlesWidget: (v, meta) => Text(
                              '${v.toInt()}°',
                              style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 10, fontWeight: FontWeight.bold),
                            ),
                          ),
                        ),
                      ),
                      borderData: FlBorderData(show: false),
                      lineBarsData: [
                        LineChartBarData(
                          spots: spots,
                          isCurved: true,
                          color: accentColor,
                          barWidth: 3,
                          isStrokeCapRound: true,
                          dotData: const FlDotData(show: false),
                          belowBarData: BarAreaData(
                            show: true,
                            gradient: LinearGradient(
                              colors: [
                                accentColor.withOpacity(0.2),
                                accentColor.withOpacity(0.0),
                              ],
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildMiniAlertStream(GatewayProvider gateway) {
    final alertItems = _generateAlertItems(gateway);
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('ACTIVE SYSTEM EVENTS', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF475569))),
              TextButton(
                onPressed: () => setState(() => _activeNavIndex = 2),
                child: const Text('View Logs', style: TextStyle(color: accentColor, fontSize: 11)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (alertItems.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Center(
                child: Text('Normal parameters. No alerts active.', style: TextStyle(color: Color(0xFF64748B), fontSize: 12)),
              ),
            )
          else
            Column(
              children: alertItems.take(2).map((a) {
                final isErr = a.type == 'error';
                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        isErr ? Icons.warning_amber_rounded : Icons.check_circle_outline,
                        color: isErr ? dangerColor : successColor,
                        size: 16,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(a.title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                            const SizedBox(height: 2),
                            Text(a.desc, style: const TextStyle(color: Color(0xFF64748B), fontSize: 10), maxLines: 1, overflow: TextOverflow.ellipsis),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(a.time, style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 9)),
                    ],
                  ),
                );
              }).toList(),
            ),
        ],
      ),
    );
  }

  // --- Alert Generation Logic ---
  
  List<AlertLogItem> _generateAlertItems(GatewayProvider gateway) {
    final list = <AlertLogItem>[];
    for (final p in gateway.ports) {
      if (!p.conn) {
        list.add(AlertLogItem(
          title: 'Sensor Offline',
          time: 'Active',
          desc: '${p.name} (Port #${p.port}) connection lost.',
          type: 'error',
        ));
      } else if (gateway.isHot(p.temp)) {
        list.add(AlertLogItem(
          title: 'High Temp Warning',
          time: 'Active',
          desc: '${p.name} temperature reached ${p.temp!.toStringAsFixed(1)}°C (Max: ${gateway.alarmMax.toStringAsFixed(1)}°C)',
          type: 'error',
        ));
      } else if (gateway.isCold(p.temp)) {
        list.add(AlertLogItem(
          title: 'Low Temp Warning',
          time: 'Active',
          desc: '${p.name} temperature dropped to ${p.temp!.toStringAsFixed(1)}°C (Min: ${gateway.alarmMin.toStringAsFixed(1)}°C)',
          type: 'error',
        ));
      }
    }
    return list;
  }

  // --- Settings Form ---

  Widget _buildSettingsForm(GatewayProvider gateway) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Connection Settings', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Color(0xFF475569))),
          const SizedBox(height: 24),

          _field('Device IP Address', gateway.ipAddress, gateway.setIpAddress),
          const SizedBox(height: 12),
          _field('Board Password', gateway.wifiPass, (v) => gateway.setWifiCredentials(gateway.wifiUser, v), obscure: true),
          const SizedBox(height: 12),
          _LogIntervalForm(gateway: gateway),

          const SizedBox(height: 32),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: accentColor,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: () {
                reportAction(
                  context,
                  gateway.connectTechnician(gateway.ipAddress, gateway.wifiPass),
                  'Connected to the board',
                );
              },
              child: const Text('SAVE & RECONNECT', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ),
        ],
      ),
    );
  }

  // --- Helper Pulse Widget ---

  Widget _buildPulseIndicator(GatewayProvider gateway) {
    if (gateway.state != GatewayState.connected) {
      return Container(width: 8, height: 8, decoration: const BoxDecoration(color: warningColor, shape: BoxShape.circle));
    }
    return const _PulseDot();
  }
}

class _PulseDot extends StatefulWidget {
  const _PulseDot();

  @override
  State<_PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<_PulseDot> with SingleTickerProviderStateMixin {
  late AnimationController _anim;

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(vsync: this, duration: const Duration(seconds: 1))..repeat(reverse: true);
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _anim,
      builder: (context, _) {
        return Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: successColor.withOpacity(0.3 + 0.7 * _anim.value),
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: successColor.withOpacity(0.5 * _anim.value),
                blurRadius: 4 * _anim.value,
                spreadRadius: 1 * _anim.value,
              ),
            ],
          ),
        );
      },
    );
  }
}



// --- Field Helpers ---

Widget _field(String label, String value, ValueChanged<String> onChanged, {bool obscure = false, String? hint}) {
  return _LiveSettingField(label: label, value: value, onChanged: onChanged, obscure: obscure, hint: hint);
}

// A text field that owns a stable controller so live telemetry rebuilds (which
// fire every couple of seconds) don't recreate the controller and wipe what the
// user is typing or jump the cursor to the end.
class _LiveSettingField extends StatefulWidget {
  final String label;
  final String value;
  final ValueChanged<String> onChanged;
  final bool obscure;
  final String? hint;
  const _LiveSettingField({
    required this.label,
    required this.value,
    required this.onChanged,
    this.obscure = false,
    this.hint,
  });

  @override
  State<_LiveSettingField> createState() => _LiveSettingFieldState();
}

class _LiveSettingFieldState extends State<_LiveSettingField> {
  late final TextEditingController _controller;
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.value);
  }

  @override
  void didUpdateWidget(covariant _LiveSettingField old) {
    super.didUpdateWidget(old);
    // Pick up external changes only when the user isn't actively editing.
    if (!_focus.hasFocus && widget.value != _controller.text) {
      _controller.text = widget.value;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _controller,
      focusNode: _focus,
      obscureText: widget.obscure,
      onChanged: widget.onChanged,
      style: const TextStyle(fontSize: 14, color: Color(0xFF1E293B)),
      decoration: InputDecoration(
        labelText: widget.label,
        hintText: widget.hint,
        labelStyle: const TextStyle(color: Color(0xFF64748B), fontSize: 13),
        hintStyle: const TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: glassBorder)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: glassBorder)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: accentColor)),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      ),
    );
  }
}

class _LogIntervalForm extends StatefulWidget {
  final GatewayProvider gateway;
  const _LogIntervalForm({required this.gateway});

  @override
  State<_LogIntervalForm> createState() => _LogIntervalFormState();
}

class _LogIntervalFormState extends State<_LogIntervalForm> {
  String? _edited;

  @override
  Widget build(BuildContext context) {
    final secs = int.tryParse(_edited ?? '');
    return Row(
      children: [
        Expanded(
          child: _field('Data Logging Interval (seconds)', _edited ?? '${widget.gateway.logIntervalSecs}',
              (v) => setState(() => _edited = v)),
        ),
        const SizedBox(width: 12),
        OutlinedButton(
          onPressed: secs == null || secs <= 0
              ? null
              : () async {
                  await reportAction(context, widget.gateway.saveLogInterval(secs), 'Logging interval saved');
                  if (mounted) setState(() => _edited = null);
                },
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _BoardPasswordForm extends StatefulWidget {
  final GatewayProvider gateway;
  const _BoardPasswordForm({required this.gateway});

  @override
  State<_BoardPasswordForm> createState() => _BoardPasswordFormState();
}

class _BoardPasswordFormState extends State<_BoardPasswordForm> {
  String _password = '';

  @override
  Widget build(BuildContext context) {
    final valid = _password.length >= 4 && _password.length <= 64;
    return Row(
      children: [
        Expanded(
          child: _field('New password (4 to 64 characters)', _password, (v) => setState(() => _password = v),
              obscure: true),
        ),
        const SizedBox(width: 12),
        OutlinedButton(
          onPressed: !valid
              ? null
              : () async {
                  FocusScope.of(context).unfocus();
                  final done = widget.gateway.changeBoardPassword(_password);
                  await reportAction(context, done, 'Board password changed. Write it down.');
                  if (await done == null && mounted) setState(() => _password = '');
                },
          child: const Text('Change'),
        ),
      ],
    );
  }
}

class AlertLogItem {
  final String title;
  final String time;
  final String desc;
  final String type;

  AlertLogItem({required this.title, required this.time, required this.desc, required this.type});
}

// Devices view: one card per port with a stable rename field.
class _PortRenameCard extends StatefulWidget {
  final SensorPort port;
  final GatewayProvider gateway;
  const _PortRenameCard({super.key, required this.port, required this.gateway});

  @override
  State<_PortRenameCard> createState() => _PortRenameCardState();
}

class _PortRenameCardState extends State<_PortRenameCard> {
  late final TextEditingController _controller;
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.port.name);
  }

  @override
  void didUpdateWidget(covariant _PortRenameCard old) {
    super.didUpdateWidget(old);
    if (!_focus.hasFocus && widget.port.name != _controller.text) {
      _controller.text = widget.port.name;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.port;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: p.conn ? const Color(0xFF10B981) : const Color(0xFFEF4444),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'PORT #${p.port}',
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF8A99AD),
                    ),
                  ),
                ],
              ),
              Text(
                p.conn && p.temp != null ? '${p.temp!.toStringAsFixed(1)}°C' : '--.-',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w900,
                  color: p.conn ? const Color(0xFF1E293B) : const Color(0xFFCBD5E1),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _controller,
            focusNode: _focus,
            decoration: InputDecoration(
              labelText: 'Zone Name',
              labelStyle: const TextStyle(color: Color(0xFF8A99AD), fontSize: 11),
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: const BorderSide(color: Color(0xFF10B981)),
              ),
            ),
            style: const TextStyle(fontSize: 13, color: Color(0xFF1E293B)),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            height: 32,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF10B981),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                elevation: 0,
              ),
              onPressed: widget.gateway.isCloudMode ? null : () {
                final newName = _controller.text.trim();
                if (newName.isNotEmpty) {
                  FocusScope.of(context).unfocus();
                  reportAction(context, widget.gateway.renamePort(p.port, newName), 'Zone renamed to "$newName"');
                }
              },
              child: const Text('Save Name', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
            ),
          ),
        ],
      ),
    );
  }
}

// Settings view: one calibration row per port with a stable offset field.
class _CalibrationRow extends StatefulWidget {
  final SensorPort port;
  final double offset;
  final GatewayProvider gateway;
  const _CalibrationRow({super.key, required this.port, required this.offset, required this.gateway});

  @override
  State<_CalibrationRow> createState() => _CalibrationRowState();
}

class _CalibrationRowState extends State<_CalibrationRow> {
  late final TextEditingController _controller;
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.offset.toStringAsFixed(2));
  }

  @override
  void didUpdateWidget(covariant _CalibrationRow old) {
    super.didUpdateWidget(old);
    if (!_focus.hasFocus && widget.offset != old.offset) {
      _controller.text = widget.offset.toStringAsFixed(2);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.port;
    return Row(
      children: [
        Expanded(
          flex: 2,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Port #${p.port} (${p.name})', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
              const SizedBox(height: 2),
              Text(
                p.conn && p.temp != null
                    ? 'Active Raw Temp: ${(p.temp! - widget.offset).toStringAsFixed(1)}°C'
                    : 'Sensor disconnected',
                style: const TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        SizedBox(
          width: 100,
          height: 38,
          child: TextField(
            controller: _controller,
            focusNode: _focus,
            keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
            decoration: InputDecoration(
              suffixText: '°C',
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: const BorderSide(color: accentColor),
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: accentColor,
            foregroundColor: Colors.white,
            elevation: 0,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          ),
          onPressed: () {
            final val = double.tryParse(_controller.text);
            if (val != null) {
              FocusScope.of(context).unfocus();
              reportAction(
                context,
                widget.gateway.saveOffset(p.port, val),
                'Port #${p.port} offset saved: ${val > 0 ? "+" : ""}${val.toStringAsFixed(2)}°C',
              );
            } else {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Enter a valid number for the offset.'), behavior: SnackBarBehavior.floating),
              );
            }
          },
          child: const Text('Save', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
        ),
      ],
    );
  }
}

// Settings view: Wi-Fi station credentials with stable input fields.
class _WifiCredsForm extends StatefulWidget {
  final GatewayProvider gateway;
  const _WifiCredsForm({required this.gateway});

  @override
  State<_WifiCredsForm> createState() => _WifiCredsFormState();
}

class _WifiCredsFormState extends State<_WifiCredsForm> {
  final _ssidController = TextEditingController();
  final _passController = TextEditingController();

  @override
  void dispose() {
    _ssidController.dispose();
    _passController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: _ssidController,
            style: const TextStyle(fontSize: 13),
            decoration: InputDecoration(
              labelText: 'Wi-Fi SSID',
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: const BorderSide(color: Color(0xFFE2E8F0))),
              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: const BorderSide(color: accentColor)),
            ),
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: TextField(
            controller: _passController,
            obscureText: true,
            style: const TextStyle(fontSize: 13),
            decoration: InputDecoration(
              labelText: 'Wi-Fi Password',
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: const BorderSide(color: Color(0xFFE2E8F0))),
              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: const BorderSide(color: accentColor)),
            ),
          ),
        ),
        const SizedBox(width: 16),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: accentColor,
            foregroundColor: Colors.white,
            elevation: 0,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          ),
          onPressed: () {
            final ssid = _ssidController.text.trim();
            final pass = _passController.text; // spaces are valid in Wi-Fi passwords
            if (ssid.isNotEmpty) {
              FocusScope.of(context).unfocus();
              reportAction(
                context,
                widget.gateway.saveWifiConfig(ssid, pass),
                'Saved. The board is rebooting and will join "$ssid".',
              );
              _ssidController.clear();
              _passController.clear();
            } else {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('SSID field cannot be empty!'), behavior: SnackBarBehavior.floating),
              );
            }
          },
          child: const Text('Save Wi-Fi', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
        ),
      ],
    );
  }
}

class TSenseLogo extends StatelessWidget {
  final double width;
  final double height;
  const TSenseLogo({super.key, this.width = 220, this.height = 70});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: height,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // Rounded-square icon with teal-to-blue gradient
          Container(
            width: height * 0.78,
            height: height * 0.78,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF0ABFBC), Color(0xFF2563EB)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(height * 0.22),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF0ABFBC).withOpacity(0.25),
                  blurRadius: 14,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Icon(
              Icons.thermostat,
              color: Colors.white,
              size: height * 0.42,
            ),
          ),
          SizedBox(width: height * 0.22),
          // Text block
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'T-Sense',
                style: TextStyle(
                  fontSize: height * 0.38,
                  fontWeight: FontWeight.w700,
                  color: const Color(0xFF1E293B),
                  letterSpacing: -0.5,
                  height: 1.1,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'GATEWAY NODE',
                style: TextStyle(
                  fontSize: height * 0.14,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 2.0,
                  color: const Color(0xFF8A99AD),
                  height: 1.0,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _CustomerDashboard extends StatelessWidget {
  final VoidCallback onLogout;
  const _CustomerDashboard({required this.onLogout});

  @override
  Widget build(BuildContext context) {
    return Consumer<GatewayProvider>(
      builder: (context, gateway, _) {
        final isOffline = !gateway.deviceOnline;
        final device = gateway.selectedCloudDevice;

        return Scaffold(
          backgroundColor: const Color(0xFFF4F7F6),
          appBar: AppBar(
            backgroundColor: Colors.white,
            elevation: 0.5,
            title: Text(
              device?.name ?? 'T-Sense',
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Color(0xFF2C3E50),
                fontSize: 18,
                fontWeight: FontWeight.w600,
              ),
            ),
            actions: [
              // Pill badge for Offline/Online status matching screenshot
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE2E8F0).withOpacity(0.5),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: isOffline ? const Color(0xFF94A3B8) : const Color(0xFF10B981),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        isOffline ? 'Offline' : 'Online',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF64748B),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                icon: const Icon(Icons.logout, color: Colors.redAccent, size: 20),
                tooltip: 'Log Out',
                onPressed: onLogout,
              ),
              const SizedBox(width: 8),
            ],
          ),
          body: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.all(20),
            child: Center(
              child: Container(
                constraints: const BoxConstraints(maxWidth: 900),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ConnectionBanner(gateway: gateway),
                    DeviceSwitcherBar(gateway: gateway),

                    // Sensors Section Title
                    const Text(
                      'Sensors',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF1E293B),
                      ),
                    ),
                    const SizedBox(height: 12),

                    // 3. Sensor Cards Row/Grid
                    _buildSensorsGrid(gateway),
                    const SizedBox(height: 24),

                    // Temperature History Card
                    _buildTemperatureHistoryCard(gateway),
                    const SizedBox(height: 24),

                    CloudAlertsView(gateway: gateway),
                    const SizedBox(height: 24),
                    _buildDeviceInfoCard(gateway),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildDeviceInfoCard(GatewayProvider gateway) {
    final lastIp = gateway.selectedCloudDevice?.lastIp ?? '';
    final ip = lastIp.isEmpty ? '--' : lastIp;
    final model = gateway.modelName.isEmpty ? '--' : gateway.modelName;
    final fw = gateway.fwVersion.isEmpty ? '--' : gateway.fwVersion;
    final deviceId = gateway.deviceId.isEmpty ? '--' : gateway.deviceId;
    final mac = gateway.macAddress.isEmpty ? '--' : gateway.macAddress;

    final lastSeenStr = timeAgo(gateway.lastSeen);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.01),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Device Info',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.bold,
              color: Color(0xFF1E293B),
            ),
          ),
          const SizedBox(height: 16),
          _buildInfoRow('Model', model),
          const SizedBox(height: 10),
          _buildInfoRow('Firmware', fw),
          const SizedBox(height: 10),
          _buildInfoRow('IP Address', ip),
          const SizedBox(height: 10),
          _buildInfoRow('MAC Address', mac),
          const SizedBox(height: 10),
          _buildInfoRow('Last Seen', lastSeenStr),
          const SizedBox(height: 10),
          _buildInfoRow('Device ID', deviceId),
        ],
      ),
    );
  }

  Widget _buildInfoRow(String label, String value) {
    return Row(
      children: [
        SizedBox(
          width: 120,
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 13,
              color: Color(0xFF8A99AD),
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: const TextStyle(
              fontSize: 13,
              color: Color(0xFF2D3748),
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSensorsGrid(GatewayProvider gateway) {
    final ports = gateway.ports;
    if (ports.isEmpty) {
      return const Text('No readings yet.', style: TextStyle(color: Color(0xFF8A99AD), fontSize: 13));
    }

    return Wrap(
      spacing: 16,
      runSpacing: 16,
      children: ports.map((p) {
        final double? temp = p.temp;
        final bool isConn = p.conn;

        return Container(
          width: 170,
          height: 130,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFE2E8F0)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.01),
                blurRadius: 4,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'PORT ${p.port}',
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF8A99AD),
                  letterSpacing: 0.5,
                ),
              ),
              Text(
                isConn && temp != null ? '${temp.toStringAsFixed(1)}°C' : '--',
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w900,
                  color: gateway.isOutOfRange(temp) ? const Color(0xFFDC2626) : const Color(0xFF10B981),
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isConn ? 'Connected' : 'Disconnected',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: isConn ? const Color(0xFF10B981) : const Color(0xFFEF4444),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    p.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      color: Color(0xFF64748B),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      }).toList(),
    );
  }

  Widget _buildTemperatureHistoryCard(GatewayProvider gateway) {
    // Fit the axis to the data: a fixed 15-40°C range hid every cold room.
    final temps = [
      for (final snap in gateway.history)
        for (final p in snap.ports)
          if (p.conn && p.temp != null) p.temp!,
    ];
    final minY = temps.isEmpty ? 0.0 : (temps.reduce(math.min) - 1).floorToDouble();
    final maxY = temps.isEmpty ? 1.0 : (temps.reduce(math.max) + 1).ceilToDouble();
    final yInterval = math.max(1.0, ((maxY - minY) / 5).ceilToDouble());
    final xInterval = math.max(1.0, (gateway.history.length / 4).floorToDouble());

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.01),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Temperature History',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.bold,
              color: Color(0xFF1E293B),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            'Last ${gateway.history.length} readings',
            style: const TextStyle(
              fontSize: 11,
              color: Color(0xFF8A99AD),
            ),
          ),
          const SizedBox(height: 24),
          SizedBox(
            height: 220,
            child: temps.length < 2 || gateway.history.length < 2
                ? const Center(
                    child: Text(
                      'No temperature readings available.',
                      style: TextStyle(color: Color(0xFF8A99AD), fontSize: 13),
                    ),
                  )
                : LineChart(
                    LineChartData(
                      gridData: FlGridData(
                        show: true,
                        drawVerticalLine: false,
                        getDrawingHorizontalLine: (value) => FlLine(
                          color: const Color(0xFFE2E8F0),
                          strokeWidth: 1,
                        ),
                      ),
                      titlesData: FlTitlesData(
                        show: true,
                        rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                        topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                        leftTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            interval: yInterval,
                            getTitlesWidget: (value, meta) {
                              return Text(
                                '${value.toInt()}°C',
                                style: const TextStyle(
                                  color: Color(0xFF8A99AD),
                                  fontSize: 10,
                                ),
                              );
                            },
                            reservedSize: 32,
                          ),
                        ),
                        bottomTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            interval: xInterval,
                            getTitlesWidget: (value, meta) {
                              final int idx = value.toInt();
                              if (idx % xInterval.toInt() == 0 && idx < gateway.history.length) {
                                final t = gateway.history[idx].timestamp;
                                return Text(
                                  '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}',
                                  style: const TextStyle(
                                    color: Color(0xFF8A99AD),
                                    fontSize: 9,
                                  ),
                                );
                              }
                              return const SizedBox.shrink();
                            },
                          ),
                        ),
                      ),
                      borderData: FlBorderData(show: false),
                      minX: 0,
                      maxX: (gateway.history.length - 1).toDouble(),
                      minY: minY,
                      maxY: maxY,
                      lineBarsData: _buildHistoryLineBars(gateway),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  List<LineChartBarData> _buildHistoryLineBars(GatewayProvider gateway) {
    final Map<int, List<FlSpot>> portSpots = {};
    for (int i = 0; i < gateway.history.length; i++) {
      final snapshot = gateway.history[i];
      for (final p in snapshot.ports) {
        if (p.conn && p.temp != null) {
          portSpots.putIfAbsent(p.port, () => []).add(FlSpot(i.toDouble(), p.temp!));
        }
      }
    }

    final List<Color> colors = [
      const Color(0xFF1E3E72), // Navy blue (Port 1)
      const Color(0xFF10B981), // Emerald green (Port 2)
      const Color(0xFF3B82F6), // Sky blue (Port 3)
      const Color(0xFFF59E0B), // Amber (Port 4)
      const Color(0xFF8B5CF6), // Purple (Port 5)
      const Color(0xFFEC4899), // Pink (Port 6)
    ];

    return portSpots.entries.map((entry) {
      final portIdx = entry.key - 1;
      final Color lineBarColor = colors[portIdx % colors.length];

      return LineChartBarData(
        spots: entry.value,
        color: lineBarColor,
        barWidth: 2,
        isStrokeCapRound: true,
        dotData: const FlDotData(show: false),
        belowBarData: BarAreaData(
          show: true,
          color: lineBarColor.withOpacity(0.04),
        ),
      );
    }).toList();
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tsense/gateway_provider.dart';
import 'package:tsense/main.dart';

http.Response _json(Object body, [int status = 200]) =>
    http.Response.bytes(utf8.encode(json.encode(body)), status, headers: {'content-type': 'application/json'});

Map<String, dynamic> _boardStatus({bool relay = false, bool? pinSet}) => {
      'deviceId': 'roomAlert-A1',
      'mac': 'AA:BB',
      'fw': '1.3.0',
      'model': 'roomAlert-2W',
      'relay': relay,
      if (pinSet != null) 'pinSet': pinSet,
      'uptime': 90,
      'logInterval': 30,
      'thresholds': {'min': 2, 'max': 8},
      'offsets': [0, 0],
      'sd': {'cap': 0, 'used': 0, 'mounted': false},
      'cloud': {'enabled': true, 'lastCode': 401, 'lastAttemptAgo': 5, 'lastOkAgo': -1},
      'config': {
        'sensors': 2,
        'sensorPins': [13, 14, 27, 16, 4, 17],
        'ledPins': [2, 15, 3, 26, 25, 12],
        'relayPin': 33,
        'buzzerPin': 32,
        'deviceId': 'roomAlert-A1',
        'cloudUrl': 'https://x.example.com',
        'hasDeviceKey': true,
      },
      'ports': [
        {'id': 1, 'name': 'Chiller with a fairly long name', 'temp': 9.5, 'conn': true},
        {'id': 2, 'name': 'Freezer', 'temp': null, 'conn': false},
      ],
    };

/// Minimal fake of the RoomAlert cloud API.
class FakeCloud {
  FakeCloud({this.role = 'company_admin'});
  String role;
  bool tokenValid = true;
  final acked = <String>[];

  Future<http.Response> call(http.Request req) async {
    final path = req.url.path;
    if (path == '/api/auth/login') {
      final body = json.decode(req.body) as Map;
      if (body['password'] != 'good-password') return _json({'error': 'Invalid email or password'}, 401);
      return _json({
        'token': 'tok',
        'user': {'role': role, 'name': 'Ada', 'companyName': 'Acme'},
      });
    }
    if (!tokenValid || req.headers['Authorization'] != 'Bearer tok') return _json({'error': 'Unauthorized'}, 401);
    if (path == '/api/auth/me') {
      return _json({
        'user': {'role': role, 'name': 'Ada'},
        'company': {'name': 'Acme'},
      });
    }
    if (path == '/api/devices') {
      return _json({
        'devices': [
          for (final n in ['1', '2'])
            {
              'deviceId': 'dev-$n',
              'name': 'Cold room $n',
              'online': n == '1',
              'thresholds': {'min': -5, 'max': 4},
              'lastSeenAt': DateTime.now().toUtc().toIso8601String(),
              'relayState': true,
            },
        ],
      });
    }
    if (path == '/api/alerts') {
      return _json({
        'alerts': [
          {
            'id': 7,
            'device_id': 'dev-2',
            'device_name': 'Cold room 2',
            'port': 0,
            'zone_name': 'x',
            'temp': null,
            'threshold_type': 'offline',
            'threshold_value': 15,
            'created_at': DateTime.now().toUtc().toIso8601String(),
            'acknowledged': acked.isEmpty ? 0 : 1,
            'resolved_at': null,
          },
        ],
      });
    }
    if (path == '/api/alerts/7/ack') {
      acked.add('7');
      return _json({'success': true});
    }
    if (path == '/api/telemetry') {
      final id = req.url.queryParameters['deviceId'];
      return _json({
        'readings': [
          for (int i = 0; i < 12; i++)
            {
              'createdAt': DateTime.now().toUtc().subtract(Duration(minutes: i)).toIso8601String(),
              'sensors': [
                {'port': 1, 'name': 'Shelf $id', 'temp': 3.0 + i * 0.1, 'conn': true},
              ],
            },
        ],
      });
    }
    return _json({'error': 'not found'}, 404);
  }
}

Future<void> _until(bool Function() test) async {
  for (int i = 0; i < 200 && !test(); i++) {
    await Future.delayed(const Duration(milliseconds: 5));
  }
  expect(test(), isTrue, reason: 'condition not reached');
}

Future<GatewayProvider> _provider(Future<http.Response> Function(http.Request) handler) async {
  final gw = GatewayProvider(client: MockClient(handler), scanPollInterval: const Duration(milliseconds: 1));
  await _until(() => gw.ready);
  return gw;
}

/// The default test font is twice as wide as real text; use Roboto so layout
/// overflows found here are ones users would see.
Future<void> _loadRealFont() async {
  final file = File('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf');
  if (!file.existsSync()) return;
  final bytes = ByteData.view((await file.readAsBytes()).buffer);
  for (final family in ['Inter', 'Roboto']) {
    await (FontLoader(family)..addFont(Future.value(bytes))).load();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadRealFont);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('normalizeCloudUrl adds https, trims, and refuses insecure public hosts', () {
    expect(normalizeCloudUrl(' my-app.onrender.com/ '), 'https://my-app.onrender.com');
    expect(normalizeCloudUrl('https://a.b/api/telemetry'), 'https://a.b');
    expect(normalizeCloudUrl('192.168.1.5:3000'), 'http://192.168.1.5:3000');
    expect(normalizeCloudUrl('http://localhost:3000'), 'http://localhost:3000');
    expect(normalizeCloudUrl('http://my-app.onrender.com'), isNull);
    expect(normalizeCloudUrl('ftp://a.b'), isNull);
    expect(normalizeCloudUrl(''), isNull);
  });

  test('applyDetectedPins resolves collisions without using GPIO 0', () {
    final r = applyDetectedPins(
      detected: [2, 33, 15],
      sensorPins: [13, 14, 27, 16, 4, 17],
      ledPins: [2, 15, 3, 26, 25, 12],
      relayPin: 33,
      buzzerPin: 32,
    );
    expect(r.sensorPins.take(3), [2, 33, 15]);
    expect(r.relayPin, -1);
    expect(r.buzzerPin, 32);
    final used = [...r.sensorPins.take(3), ...r.ledPins.take(3), r.buzzerPin];
    expect(used.toSet().length, used.length);
    expect(used.contains(0), isFalse);
  });

  group('board', () {
    test('technician login explains a wrong password and connects with the right one', () async {
      final gw = await _provider((req) async =>
          req.headers['Authorization'] == 'Basic ${base64Encode(utf8.encode('admin:secret'))}'
              ? _json(_boardStatus())
              : http.Response('Unauthorized', 401));
      expect(await gw.connectTechnician('192.168.4.1', 'nope'), contains('Wrong device password'));
      expect(gw.session, SessionKind.none);
      expect(await gw.connectTechnician('not an ip!', ''), contains('IP address'));
      expect(await gw.connectTechnician('http://192.168.4.1/', 'secret'), isNull);
      expect(gw.session, SessionKind.technician);
      await _until(() => gw.state == GatewayState.connected);
      expect(gw.isHot(9.5), isTrue);
      expect(gw.uplink!.ok, isFalse);
      expect(gw.uplink!.message, contains('did not accept'));
      gw.dispose();
    });

    test('scan polls the async firmware API and tolerates a dropped poll', () async {
      int polls = 0;
      final gw = await _provider((req) async {
        if (req.url.path != '/api/pin_scan') return _json(_boardStatus());
        if (req.method == 'POST') {
          expect(req.url.queryParameters['all'], '1');
          return _json({'status': 'scanning'}, 202);
        }
        polls++;
        if (polls == 1) throw http.ClientException('dropped');
        if (polls < 4) return _json({'status': 'scanning'});
        return _json({
          'status': 'ok',
          'found': [
            {'pin': 13, 'count': 1, 'temp': 4.5, 'configured': true},
          ],
          'skipped': [33],
        });
      });
      final r = await gw.scanForProbes(includeOutputs: true);
      expect(polls, 4);
      expect(r.found.single.pin, 13);
      expect(r.found.single.configured, isTrue);
      expect(r.skipped, [33]);
      gw.dispose();
    });

    test('scan still understands the synchronous 1.2 firmware reply', () async {
      final gw = await _provider((req) async => _json({
            'status': 'ok',
            'found': [
              {'pin': 27, 'count': 1, 'temp': 1.0},
            ],
          }));
      expect((await gw.scanForProbes()).found.single.pin, 27);
      gw.dispose();
    });

    test('a failed relay command restores the previous state and reports why', () async {
      final gw = await _provider((req) async => _json({'msg': 'Relay is disabled'}, 409));
      expect(gw.relayState, isFalse);
      expect(await gw.toggleRelay(), 'Relay is disabled');
      expect(gw.relayState, isFalse);
      gw.dispose();
    });
  });

  group('cloud', () {
    test('signs in, loads devices/alerts, uses device limits and acknowledges', () async {
      final cloud = FakeCloud();
      final gw = await _provider(cloud.call);
      expect(await gw.loginCloud('https://c.test', 'a@b.c', 'bad'), 'Invalid email or password');
      expect(await gw.loginCloud('https://c.test', 'a@b.c', 'good-password'), isNull);
      expect(gw.session, SessionKind.cloud);
      expect(gw.isCloudAdmin, isTrue);
      await _until(() => gw.current != null);
      expect(gw.cloudSelectedDeviceId, 'dev-1');
      expect(gw.history.length, 12);
      expect(gw.alarmMax, 4);
      expect(gw.openCloudAlertCount, 1);
      expect(await gw.acknowledgeAlert(7), isNull);
      expect(gw.openCloudAlertCount, 0);
      expect(await gw.testBuzzer(), contains('over Wi-Fi'));
      gw.dispose();
    });

    test('a slow reply for the previous device never overwrites the new one', () async {
      final cloud = FakeCloud();
      final gate = Completer<void>();
      final gw = await _provider((req) async {
        if (req.url.path == '/api/telemetry' && req.url.queryParameters['deviceId'] == 'dev-1') await gate.future;
        return cloud.call(req);
      });
      await gw.loginCloud('https://c.test', 'a@b.c', 'good-password');
      await _until(() => gw.cloudDevices.length == 2);
      gw.selectCloudDevice('dev-2');
      await _until(() => gw.current != null);
      gate.complete();
      await Future.delayed(const Duration(milliseconds: 30));
      expect(gw.ports.single.name, 'Shelf dev-2');
      gw.dispose();
    });

    test('resumes a saved session, and an expired token returns to login', () async {
      final saved = {
        'cloud_base_url': 'https://c.test',
        'cloud_token': 'tok',
        'cloud_role': 'viewer',
      };
      SharedPreferences.setMockInitialValues(saved);
      final gw = await _provider(FakeCloud(role: 'viewer').call);
      expect(gw.session, SessionKind.cloud);
      expect(gw.isCloudAdmin, isFalse);
      gw.dispose();

      SharedPreferences.setMockInitialValues(saved);
      final expired = await _provider((FakeCloud()..tokenValid = false).call);
      await _until(() => expired.session == SessionKind.none);
      expect(expired.sessionNotice, contains('expired'));
      expect((await SharedPreferences.getInstance()).getString('cloud_token'), '');
      expired.dispose();
    });
  });

  group('screens fit a small phone', () {
    Future<GatewayProvider> pump(WidgetTester tester, Future<http.Response> Function(http.Request) handler) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final gw = GatewayProvider(client: MockClient(handler), scanPollInterval: const Duration(milliseconds: 1));
      await tester.pumpWidget(ChangeNotifierProvider.value(value: gw, child: const TSenseApp()));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      return gw;
    }

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 16; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    Future<void> open(WidgetTester tester, String row) async {
      await tester.ensureVisible(find.text(row).last);
      await tester.pump();
      await tester.tap(find.text(row).last);
      await settle(tester);
      expect(find.byType(BackButton), findsOneWidget, reason: row);
    }

    Future<void> finish(WidgetTester tester, GatewayProvider gw) async {
      await tester.pumpWidget(const SizedBox());
      gw.dispose();
      await tester.pump(const Duration(seconds: 90)); // drain timers
    }

    testWidgets('technician can reach every setting and apply a scan', (tester) async {
      Map<String, String>? limits;
      final gw = await pump(tester, (req) async {
        if (req.url.path == '/api/thresholds') limits = req.url.queryParameters;
        if (req.url.path == '/api/pin_scan') {
          return _json({
            'status': 'ok',
            'found': [
              {'pin': 2, 'count': 1, 'temp': 4.5},
            ],
          });
        }
        return _json(_boardStatus());
      });
      expect(find.text('Sign in'), findsNWidgets(2)); // heading and button
      expect(find.byType(NavigationBar), findsNothing);
      await tester.tap(find.text('Connect to it over Wi-Fi'));
      await tester.pump();
      await tester.tap(find.text('Connect'));
      await settle(tester);
      expect(find.text('Chiller with a fairly long name is too hot'), findsOneWidget);
      expect(find.text('1.5° above the limit'), findsOneWidget);
      expect(find.text('Not connected'), findsOneWidget);
      expect(find.text('Alerts'), findsNothing); // kept by the server only

      await tester.tap(find.text('Settings'));
      await settle(tester);
      // Every page opens and fits.
      for (final page in ['Probes', 'Limits', 'Records', 'Wi-Fi', 'Website link', 'Connection', 'Password and PIN', 'Software', 'Clock and restart']) {
        await open(tester, page);
        await tester.tap(find.byType(BackButton));
        await settle(tester);
      }

      await open(tester, 'Limits');
      await tester.enterText(find.byType(TextField).first, '9');
      await tester.tap(find.text('Save'));
      await settle(tester);
      expect(find.text('The lowest must be below the highest.'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, '-3,5');
      await tester.tap(find.text('Save'));
      await settle(tester);
      expect(limits, {'max': '8.0', 'min': '-3.5'});
      await tester.tap(find.byType(BackButton));
      await settle(tester);

      await open(tester, 'Wiring');
      await tester.tap(find.text('Find probes').last);
      await settle(tester);
      expect(find.textContaining('pin 2 (4.5°C)'), findsOneWidget);
      await tester.ensureVisible(find.text('Use these pins'));
      await tester.pump();
      await tester.tap(find.text('Use these pins'));
      await tester.pump();
      expect(find.textContaining('light 1 moved to pin'), findsOneWidget);
      await finish(tester, gw);
    });

    testWidgets('a caretaker cannot open settings without the PIN', (tester) async {
      String? pin = '2468';
      final refused = <String>[];
      final gw = await pump(tester, (req) async {
        if (req.method == 'GET') return _json(_boardStatus(pinSet: pin != null));
        if (pin != null && req.headers['X-Settings-Pin'] != pin) {
          refused.add(req.url.path);
          return _json({'code': 'pin', 'msg': 'That PIN is not right.'}, 403);
        }
        if (req.url.path == '/api/settings_pin') pin = req.url.queryParameters['pin'];
        return _json({'status': 'ok', 'relay': true});
      });
      await gw.connectTechnician('192.168.4.1', '');
      await settle(tester);
      expect(find.byType(Switch), findsNothing); // relay is shown, not switchable
      await tester.tap(find.text('Settings'));
      await settle(tester);
      expect(find.text('Settings are locked'), findsOneWidget);
      expect(find.text('Wiring'), findsNothing);
      expect(find.text('Disconnect'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '1111');
      await tester.tap(find.text('Unlock'));
      await settle(tester);
      expect(find.text('That PIN is not right.'), findsOneWidget);
      expect(gw.settingsLocked, isTrue);
      expect(await gw.saveAlarmRules(9, 1), isNotNull); // refused by the device too
      expect(refused, ['/api/unlock', '/api/thresholds']);

      await tester.enterText(find.byType(TextField), '2468');
      await tester.tap(find.text('Unlock'));
      await settle(tester);
      expect(find.text('Wiring'), findsOneWidget);
      await open(tester, 'Password and PIN');
      await tester.enterText(find.byType(TextField).at(0), '9753');
      await tester.enterText(find.byType(TextField).at(1), '9753');
      await tester.tap(find.text('Change PIN'));
      await settle(tester);
      expect(pin, '9753');
      expect(await gw.saveAlarmRules(9, 1), isNull); // keeps working with the new PIN
      gw.lockSettings();
      await settle(tester);
      expect(find.text('Settings are locked'), findsWidgets); // open pages lock as well
      await finish(tester, gw);
    });

    testWidgets('the first visit to settings creates the PIN', (tester) async {
      String? pin;
      final gw = await pump(tester, (req) async {
        if (req.url.path == '/api/settings_pin') pin = req.url.queryParameters['pin'];
        return _json(_boardStatus(pinSet: pin != null));
      });
      await gw.connectTechnician('192.168.4.1', '');
      await settle(tester);
      await tester.tap(find.text('Settings'));
      await settle(tester);
      expect(find.text('Create a settings PIN'), findsOneWidget);
      await tester.enterText(find.byType(TextField).at(0), '2468');
      await tester.enterText(find.byType(TextField).at(1), '2469');
      await tester.tap(find.text('Save PIN'));
      await settle(tester);
      expect(find.text('The two PINs are different.'), findsOneWidget);
      await tester.enterText(find.byType(TextField).at(0), '2468');
      await tester.enterText(find.byType(TextField).at(1), '2468');
      await tester.tap(find.text('Save PIN'));
      await settle(tester);
      expect(pin, '2468');
      expect(find.text('Wiring'), findsOneWidget);
      await finish(tester, gw);
    });

    testWidgets('cloud admin sees switcher, alerts and no board controls', (tester) async {
      final cloud = FakeCloud();
      SharedPreferences.setMockInitialValues(
          {'cloud_base_url': 'https://c.test', 'cloud_token': 'tok', 'cloud_role': 'company_admin'});
      final gw = await pump(tester, cloud.call);
      await tester.tap(find.text('Cold room 1'));
      await settle(tester);
      await tester.tap(find.text('Cold room 2'));
      await settle(tester);
      expect(gw.cloudSelectedDeviceId, 'dev-2');
      await tester.tap(find.text('Alerts'));
      await settle(tester);
      expect(find.text('Cold room 2 stopped reporting'), findsOneWidget);
      await tester.tap(find.text('Acknowledge'));
      await settle(tester);
      expect(cloud.acked, ['7']);
      expect(find.text('Nothing to review'), findsOneWidget);
      await tester.tap(find.text('Account'));
      await settle(tester);
      expect(find.text('Wiring'), findsNothing);
      expect(find.text('Acme'), findsOneWidget);
      await open(tester, 'Set up a device');
      await finish(tester, gw);
    });

    testWidgets('viewer gets the same screens, read-only', (tester) async {
      SharedPreferences.setMockInitialValues(
          {'cloud_base_url': 'https://c.test', 'cloud_token': 'tok', 'cloud_role': 'viewer'});
      final gw = await pump(tester, FakeCloud(role: 'viewer').call);
      expect(find.text('Cold room 1'), findsOneWidget);
      await tester.tap(find.text('Alerts'));
      await settle(tester);
      expect(find.text('Cold room 2 stopped reporting'), findsOneWidget);
      expect(find.text('Acknowledge'), findsNothing);
      expect(find.text('Settings'), findsNothing);
      await tester.tap(find.text('Account'));
      await settle(tester);
      expect(find.text('Set up a device'), findsNothing);
      await finish(tester, gw);
    });
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:tsense/gateway_provider.dart';

void main() {
  test('DeviceHardwareConfig parses runtime pin map including disabled relay/buzzer', () {
    final cfg = DeviceHardwareConfig.fromJson({
      'sensors': 2,
      'sensorPins': [13, 14],
      'ledPins': [2, 15],
      'relayPin': -1,
      'relayActiveLow': false,
      'buzzerPin': 32,
      'autoUpdate': true,
      'cloudUrl': 'https://roomalert-cloud.onrender.com',
      'deviceId': 'roomAlert-2W-01',
      'hasDeviceKey': true,
    });

    expect(cfg.sensors, 2);
    expect(cfg.sensorPins.take(2).toList(), [13, 14]);
    expect(cfg.ledPins.take(2).toList(), [2, 15]);
    expect(cfg.relayPin, -1);
    expect(cfg.relayActiveLow, false);
    expect(cfg.buzzerPin, 32);
    expect(cfg.cloudUrl, 'https://roomalert-cloud.onrender.com');
    expect(cfg.hasDeviceKey, true);
  });

  test('CloudDeviceSummary parses server device list entries', () {
    final dev = CloudDeviceSummary.fromJson({
      'deviceId': 'roomAlert-A1B2C3',
      'name': 'Main Cold Room',
      'location': 'Accra',
      'model': 'roomAlert-2W',
      'fwVersion': '1.2.0',
      'companyName': 'Acme Cold Storage',
      'online': true,
    });

    expect(dev.deviceId, 'roomAlert-A1B2C3');
    expect(dev.name, 'Main Cold Room');
    expect(dev.online, true);
  });
}

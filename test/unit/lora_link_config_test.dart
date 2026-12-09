import 'package:dtm_app/core/transport/lora/lora_link_config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('WifiLoraLink', () {
    test('round-trips through JSON', () {
      final link = WifiLoraLink.tryCreate(host: '192.168.1.1', port: 4403)!;
      final decoded = LoraLinkConfig.decode(link.encode());
      expect(decoded, isA<WifiLoraLink>());
      expect((decoded! as WifiLoraLink).host, '192.168.1.1');
      expect((decoded as WifiLoraLink).port, 4403);
      expect(decoded.key, 'wifi:192.168.1.1:4403');
      expect(decoded.describe, '192.168.1.1:4403');
      expect(decoded.priority, 1);
    });

    test('parses the legacy host setting with and without a port', () {
      expect(WifiLoraLink.tryParse('192.168.1.100')!.port, 4403);
      expect(WifiLoraLink.tryParse('192.168.1.100:4404')!.port, 4404);
      expect(WifiLoraLink.tryParse('  node.local:4403  ')!.host, 'node.local');
    });

    test('refuses schemes, paths, spaces and out-of-range ports', () {
      for (final bad in [
        '',
        '   ',
        'ws://192.168.1.1:4403',
        '192.168.1.1/4403',
        '192.168.1.1 4403',
        '192.168.1.1:0',
        '192.168.1.1:70000',
        '192.168.1.1:notaport',
        '${'a' * 300}:4403',
      ]) {
        expect(WifiLoraLink.tryParse(bad), isNull, reason: bad);
      }
    });
  });

  group('UsbLoraLink', () {
    test('identity prefers the vendor/product pair over the port path', () {
      final first = UsbLoraLink.tryCreate(
        vendorId: 0x303A,
        productId: 0x1001,
        portName: '/dev/ttyACM0',
      )!;
      final second = UsbLoraLink.tryCreate(
        vendorId: 0x303A,
        productId: 0x1001,
        portName: '/dev/ttyACM7',
      )!;
      expect(first.key, 'usb:12346:4097');
      expect(first.key, second.key);
      expect(first.priority, 0);
      expect(first.describe, contains('/dev/ttyACM0'));
    });

    test('falls back to the port path when the ids are unknown', () {
      final link = UsbLoraLink.tryCreate(portName: '/dev/ttyUSB0')!;
      expect(link.key, 'usb:/dev/ttyUSB0');
      final decoded = LoraLinkConfig.decode(link.encode())!;
      expect(decoded, isA<UsbLoraLink>());
      expect((decoded as UsbLoraLink).portName, '/dev/ttyUSB0');
    });

    test('refuses an empty or oversized identity', () {
      expect(UsbLoraLink.tryCreate(), isNull);
      expect(UsbLoraLink.tryCreate(portName: 'x' * 300), isNull);
      expect(UsbLoraLink.tryCreate(vendorId: 0x10000), isNull);
    });
  });

  group('BleLoraLink', () {
    test('round-trips and keys by the platform device id', () {
      final link = BleLoraLink.tryCreate(
        deviceId: 'AA:BB:CC:DD:EE:FF',
        name: 'Meshtastic_1234',
      )!;
      expect(link.key, 'ble:AA:BB:CC:DD:EE:FF');
      expect(link.priority, 2);
      expect(link.describe, 'Meshtastic_1234');
      final decoded = LoraLinkConfig.decode(link.encode())!;
      expect(decoded, isA<BleLoraLink>());
      expect((decoded as BleLoraLink).deviceId, 'AA:BB:CC:DD:EE:FF');
      expect(decoded.name, 'Meshtastic_1234');
    });

    test('refuses an empty or oversized id', () {
      expect(BleLoraLink.tryCreate(deviceId: '  '), isNull);
      expect(BleLoraLink.tryCreate(deviceId: 'a' * 200), isNull);
      expect(
        BleLoraLink.tryCreate(deviceId: 'id', name: 'n' * 200),
        isNull,
      );
    });
  });

  group('LoraLinkConfig.decode', () {
    test('hostile input collapses to null', () {
      for (final raw in [
        null,
        '',
        'not json',
        '[]',
        '{"kind":"wifi"}',
        '{"kind":"wifi","host":"1.2.3.4","port":"4403"}',
        '{"kind":"usb","vid":"x"}',
        '{"kind":"future"}',
        '{"kind":"wifi","host":"${'a' * 300}","port":4403}',
      ]) {
        expect(LoraLinkConfig.decode(raw), isNull, reason: '$raw');
      }
    });

    test('an oversized blob is refused before parsing', () {
      expect(LoraLinkConfig.decode('x' * 600), isNull);
    });
  });
}

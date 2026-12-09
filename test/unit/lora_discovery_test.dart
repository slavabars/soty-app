import 'package:dtm_app/core/net/lora_discovery.dart';
import 'package:dtm_app/core/transport/lora/lora_link_config.dart';
import 'package:dtm_app/core/transport/lora/lora_probe.dart';
import 'package:dtm_app/core/transport/lora/meshtastic_ble_link.dart';
import 'package:dtm_app/core/transport/lora/meshtastic_discovery.dart';
import 'package:dtm_app/core/transport/lora/serial_link.dart';
import 'package:flutter_test/flutter_test.dart';

LoraCandidate candidate(
  LoraLinkConfig config, {
  int? nodeNum,
  String? detail,
}) {
  return LoraCandidate(config: config, nodeNum: nodeNum, detail: detail);
}

void main() {
  group('mergeCandidates', () {
    test('one radio over USB and Wi-Fi collapses to the USB link', () {
      final usb = candidate(
        UsbLoraLink.tryCreate(vendorId: 0x303A, productId: 0x1001)!,
        nodeNum: 7,
      );
      final wifi = candidate(
        WifiLoraLink.tryCreate(host: '192.168.1.100', port: 4403)!,
        nodeNum: 7,
      );
      final merged = LoraDiscovery.mergeCandidates([wifi, usb]);
      expect(merged, hasLength(1));
      expect(merged.single.config, isA<UsbLoraLink>());
    });

    test('different nodes stay separate and are ordered by priority', () {
      final wifi = candidate(
        WifiLoraLink.tryCreate(host: '192.168.1.1', port: 4403)!,
        nodeNum: 1,
      );
      final usb = candidate(
        UsbLoraLink.tryCreate(portName: '/dev/ttyACM0')!,
        nodeNum: 2,
      );
      final merged = LoraDiscovery.mergeCandidates([wifi, usb]);
      expect(merged.map((c) => c.nodeNum), [2, 1]);
    });

    test('without a node number the channel key is the identity', () {
      final first = candidate(
        WifiLoraLink.tryCreate(host: '192.168.1.1', port: 4403)!,
      );
      final same = candidate(
        WifiLoraLink.tryCreate(host: '192.168.1.1', port: 4403)!,
      );
      final other = candidate(
        WifiLoraLink.tryCreate(host: '192.168.1.2', port: 4403)!,
      );
      expect(
        LoraDiscovery.mergeCandidates([first, same, other]),
        hasLength(2),
      );
    });
  });

  group('discover', () {
    test('verifies Wi-Fi candidates and drops public addresses', () async {
      final probed = <String>[];
      final discovery = LoraDiscovery(
        wifiScan: () async => const [
          MeshtasticEndpoint('192.168.1.100', 4403),
          MeshtasticEndpoint('8.8.8.8', 4403),
          MeshtasticEndpoint('10.0.0.5', 4403),
        ],
        usbScan: () async => const [],
        wifiProbe: (host, port) async {
          probed.add(host);
          if (host == '10.0.0.5') return null;
          return const LoraProbeResult(nodeNum: 42);
        },
        usbProbe: (_) async => null,
      );
      final found = await discovery.discover(usb: false);
      expect(probed, ['192.168.1.100', '10.0.0.5']);
      expect(found, hasLength(1));
      expect(found.single.config, isA<WifiLoraLink>());
      expect(found.single.nodeNum, 42);
    });

    test('USB scan filters non-Meshtastic ports and needs a probe', () async {
      final discovery = LoraDiscovery(
        wifiScan: () async => const [],
        usbScan: () async => const [
          SerialPortInfo(name: '/dev/ttyUSB0', vendorId: 0x0403),
          SerialPortInfo(
            name: '/dev/ttyACM0',
            description: 'Heltec V4',
            vendorId: 0x303A,
            productId: 0x1001,
          ),
        ],
        wifiProbe: (_, _) async => null,
        usbProbe: (port) async =>
            port.name == '/dev/ttyACM0' ? const LoraProbeResult(nodeNum: 9) : null,
      );
      final found = await discovery.discover(wifi: false, usb: true);
      expect(found, hasLength(1));
      expect(found.single.config, isA<UsbLoraLink>());
      expect(found.single.detail, 'Heltec V4');
      expect(found.single.nodeNum, 9);
    });

    test('BLE candidates are verified and sorted after Wi-Fi', () async {
      final discovery = LoraDiscovery(
        wifiScan: () async => const [
          MeshtasticEndpoint('192.168.1.100', 4403),
        ],
        usbScan: () async => const [],
        wifiProbe: (_, _) async => const LoraProbeResult(nodeNum: 5),
        usbProbe: (_) async => null,
        bleScan: () async => const [
          BleDeviceInfo(id: 'AA:BB', name: 'Meshtastic_1'),
          BleDeviceInfo(id: 'CC:DD', name: 'Headphones'),
        ],
        bleProbe: (device) async => device.id == 'AA:BB'
            ? const LoraProbeResult(nodeNum: 6)
            : null,
      );
      final found = await discovery.discover(
        wifi: true,
        ble: true,
      );
      expect(found, hasLength(2));
      expect(found.first.config, isA<WifiLoraLink>());
      expect(found.last.config, isA<BleLoraLink>());
    });

    test('one radio over BLE and Wi-Fi keeps the better link', () async {
      final discovery = LoraDiscovery(
        wifiScan: () async => const [
          MeshtasticEndpoint('192.168.1.100', 4403),
        ],
        usbScan: () async => const [],
        wifiProbe: (_, _) async => const LoraProbeResult(nodeNum: 5),
        usbProbe: (_) async => null,
        bleScan: () async => const [BleDeviceInfo(id: 'AA:BB')],
        bleProbe: (_) async => const LoraProbeResult(nodeNum: 5),
      );
      final found = await discovery.discover(wifi: true, ble: true);
      expect(found, hasLength(2));
      final merged = LoraDiscovery.mergeCandidates(found);
      expect(merged, hasLength(1));
      expect(merged.single.config, isA<WifiLoraLink>());
    });

    test('a plain Wi-Fi pass never scans BLE or USB', () async {
      var bleScanned = false;
      final discovery = LoraDiscovery(
        wifiScan: () async => const [],
        usbScan: () async => const [],
        wifiProbe: (_, _) async => null,
        usbProbe: (_) async => null,
        bleScan: () async {
          bleScanned = true;
          return const [];
        },
        bleProbe: (_) async => null,
      );
      await discovery.discover();
      expect(bleScanned, isFalse);
    });

    test('a plain Wi-Fi pass never touches the USB bus', () async {
      var usbScanned = false;
      final discovery = LoraDiscovery(
        wifiScan: () async => const [],
        usbScan: () async {
          usbScanned = true;
          return const [];
        },
        wifiProbe: (_, _) async => null,
        usbProbe: (_) async => null,
      );
      await discovery.discover(usb: false);
      expect(usbScanned, isFalse);
    });

    test('a broken source is swallowed, not thrown at the UI', () async {
      final discovery = LoraDiscovery(
        wifiScan: () async => throw StateError('no socket'),
        usbScan: () async => throw StateError('no usb'),
        wifiProbe: (_, _) async => null,
        usbProbe: (_) async => null,
      );
      expect(await discovery.discover(usb: true), isEmpty);
    });
  });
}

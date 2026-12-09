import 'package:dtm_app/core/net/lora_discovery.dart';
import 'package:dtm_app/core/net/lora_watcher.dart';
import 'package:dtm_app/core/transport/lora/lora_link_config.dart';
import 'package:flutter_test/flutter_test.dart';

LoraCandidate wifi(String host, {int? nodeNum}) => LoraCandidate(
  config: WifiLoraLink.tryCreate(host: host, port: 4403)!,
  nodeNum: nodeNum,
);

void main() {
  late bool enabled;
  late bool ready;
  late LoraLinkConfig? current;
  late Set<String> declined;
  late int scans;
  late int lastUsbFlag;
  late int lastBleFlag;
  late List<LoraCandidate> discovered;
  late List<List<LoraCandidate>> offered;
  late LoraWatcher watcher;

  setUp(() {
    enabled = true;
    ready = false;
    current = null;
    declined = <String>{};
    scans = 0;
    lastUsbFlag = 0;
    lastBleFlag = 0;
    discovered = [wifi('192.168.1.1', nodeNum: 1)];
    offered = [];
    watcher = LoraWatcher(
      enabled: () => enabled,
      current: () => current,
      ready: () => ready,
      discover: ({bool usb = false, bool ble = false}) async {
        scans++;
        if (usb) lastUsbFlag = 1;
        if (ble) lastBleFlag = 1;
        return discovered;
      },
      declined: (key) => declined.contains(key),
      onFound: (found) async => offered.add(found),
    );
  });

  test('a disabled radio never scans', () async {
    enabled = false;
    await watcher.check(networkKey: 'lan');
    expect(scans, 0);
    expect(offered, isEmpty);
  });

  test('a ready saved channel is not replaced', () async {
    ready = true;
    current = WifiLoraLink.tryCreate(host: '192.168.1.1', port: 4403);
    await watcher.check(networkKey: 'lan', force: true);
    expect(scans, 0);
    expect(offered, isEmpty);
  });

  test('one scan per network, force bypasses the cache', () async {
    await watcher.check(networkKey: 'lan');
    await watcher.check(networkKey: 'lan');
    expect(scans, 1);
    await watcher.check(networkKey: 'lan', force: true);
    expect(scans, 2);
  });

  test('a new network scans again', () async {
    await watcher.check(networkKey: 'lan-1');
    await watcher.check(networkKey: 'lan-2');
    expect(scans, 2);
  });

  test('the current and declined channels are not offered', () async {
    current = WifiLoraLink.tryCreate(host: '192.168.1.1', port: 4403);
    declined = {'wifi:192.168.1.2:4403'};
    discovered = [
      wifi('192.168.1.1', nodeNum: 1),
      wifi('192.168.1.2', nodeNum: 2),
      wifi('192.168.1.3', nodeNum: 3),
    ];
    await watcher.check(networkKey: 'lan', force: true);
    expect(offered, hasLength(1));
    expect(offered.single.map((c) => c.address).toList(), ['192.168.1.3:4403']);
  });

  test('the suggestion list is bounded', () async {
    discovered = [for (var i = 1; i <= 10; i++) wifi('192.168.1.$i')];
    await watcher.check(networkKey: 'lan');
    expect(offered.single, hasLength(4));
  });

  test('a declined link leaves the same radio via its alternate', () async {
    // The node advertises itself and is also reachable through the router
    // gateway; the lexicographically first key is the node's own Wi-Fi.
    final direct = LoraCandidate(
      config: WifiLoraLink.tryCreate(host: '192.168.1.100', port: 4403)!,
      nodeNum: 7,
    );
    final gateway = LoraCandidate(
      config: WifiLoraLink.tryCreate(host: '192.168.1.1', port: 4403)!,
      nodeNum: 7,
    );
    declined = {'wifi:192.168.1.100:4403'};
    discovered = [direct, gateway];
    await watcher.check(networkKey: 'lan', force: true);
    expect(offered, hasLength(1));
    expect(
      offered.single.map((c) => c.config.key).toList(),
      ['wifi:192.168.1.1:4403'],
    );
  });

  test('a forced scan reports again; the caller decides to decline', () async {
    await watcher.check(networkKey: 'lan', force: true);
    await watcher.check(networkKey: 'lan', force: true);
    expect(offered, hasLength(2));
    expect(offered.last, isNotEmpty);
  });

  test('the USB and BLE flags reach the discovery pass', () async {
    await watcher.check(networkKey: 'lan', usb: true, ble: true);
    expect(lastUsbFlag, 1);
    expect(lastBleFlag, 1);
  });

  test('resetNetwork scans the same network again', () async {
    await watcher.check(networkKey: 'lan');
    watcher.resetNetwork();
    await watcher.check(networkKey: 'lan');
    expect(scans, 2);
  });
}

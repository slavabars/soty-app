import 'package:dtm_app/core/host/host_link.dart';
import 'package:dtm_app/core/net/lan_relay_discovery.dart';
import 'package:dtm_app/core/net/lan_relay_watcher.dart';
import 'package:dtm_app/core/storage/database.dart';
import 'package:dtm_app/core/storage/settings_dao.dart';
import 'package:dtm_app/core/transport/host/host_transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late HostTransport host;
  late List<List<LanRelayCandidate>> suggestions;
  late int scans;

  const key =
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const candidate = LanRelayCandidate(
    endpoint: HostEndpoint(addr: 'ws://192.168.1.5:3100/ws', edPubKey: key),
    version: '1.7.23+41',
  );

  setUp(() {
    db = AppDatabase.inMemory();
    host = HostTransport(
      settings: SettingsDao(db),
      lastTimestamp: () async => null,
    );
    suggestions = [];
    scans = 0;
  });

  tearDown(() => db.close());

  LanRelayWatcher watcher({
    List<LanRelayCandidate> found = const [candidate],
  }) =>
      LanRelayWatcher(
        host: host,
        discover: () async {
          scans++;
          return found;
        },
        onFound: (fresh) async => suggestions.add(fresh),
      );

  test('a fresh relay is suggested once per network', () async {
    final w = watcher();

    await w.check(networkKey: 'home');
    await w.check(networkKey: 'home');

    expect(scans, 1);
    expect(suggestions, hasLength(1));
    expect(suggestions.single.single.addr, candidate.addr);
  });

  test('a different network is scanned again', () async {
    final w = watcher();

    await w.check(networkKey: 'home');
    await w.check(networkKey: 'cafe');

    expect(scans, 2);
  });

  test('an already configured relay is not suggested', () async {
    await host.addHost(candidate.endpoint);
    final w = watcher();

    await w.check(networkKey: 'home');

    expect(suggestions, isEmpty);
  });

  test('a removed relay is not suggested again', () async {
    await host.removeHost(candidate.endpoint.addr);
    final w = watcher();

    await w.check(networkKey: 'home');

    expect(suggestions, isEmpty);
  });

  test('a declined relay is not suggested again', () async {
    await host.declineHost(candidate.endpoint);
    final w = watcher();

    await w.check(networkKey: 'home');

    expect(suggestions, isEmpty);
  });

  test('a scan without a network key still filters known relays', () async {
    await host.declineHost(candidate.endpoint);
    final w = watcher();

    await w.check();
    await w.check();

    expect(scans, 2);
    expect(suggestions, isEmpty);
  });
}

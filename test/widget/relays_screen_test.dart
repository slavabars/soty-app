import 'package:dtm_app/core/host/host_link.dart';
import 'package:dtm_app/core/i18n/soty_l10n.dart';
import 'package:dtm_app/core/net/lan_relay_discovery.dart';
import 'package:dtm_app/core/storage/database.dart';
import 'package:dtm_app/core/storage/settings_dao.dart';
import 'package:dtm_app/core/transport/host/default_relay.dart';
import 'package:dtm_app/core/transport/host/host_transport.dart';
import 'package:dtm_app/features/settings/relays_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late HostTransport host;

  setUp(() {
    db = AppDatabase.inMemory();
    host = HostTransport(
      settings: SettingsDao(db),
      lastTimestamp: () async => null,
    );
  });

  tearDown(() => db.close());

  Widget wrap(Widget child) => MaterialApp(
    builder: (context, w) =>
        SotyL10n(locale: const Locale('en'), child: w ?? const SizedBox()),
    home: child,
  );

  testWidgets('shows active, removed and declined relays', (tester) async {
    const active = HostEndpoint(
      addr: 'ws://192.168.1.2:3100/ws',
      edPubKey:
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    );
    const removed = HostEndpoint(
      addr: 'ws://192.168.1.3:3100/ws',
      edPubKey:
          'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
    );
    const declined = HostEndpoint(
      addr: 'ws://192.168.1.4:3100/ws',
      edPubKey:
          'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
    );
    await host.addHost(active);
    await host.addHost(removed);
    await host.removeHost(removed.addr);
    await host.declineHost(declined);

    await tester.pumpWidget(
      wrap(RelaysScreen(host: host, changes: const Stream<void>.empty())),
    );
    await tester.pumpAndSettle();

    expect(find.text('Active relays'), findsOneWidget);
    expect(find.text('Removed relays'), findsOneWidget);
    expect(find.text('Declined invitations'), findsOneWidget);
    expect(find.text(active.addr), findsOneWidget);
    expect(find.text(removed.addr), findsOneWidget);
    expect(find.text(declined.addr), findsOneWidget);
    expect(find.textContaining('Offline'), findsOneWidget);
  });

  testWidgets('connect re-adds a removed relay and clears the mark', (
    tester,
  ) async {
    const removed = HostEndpoint(
      addr: 'ws://192.168.1.3:3100/ws',
      edPubKey:
          'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
    );
    await host.removeHost(removed.addr);

    await tester.pumpWidget(
      wrap(RelaysScreen(host: host, changes: const Stream<void>.empty())),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Connect'));
    await tester.pumpAndSettle();

    expect(host.hosts.map((h) => h.addr), contains(removed.addr));
    expect(host.removedHosts, isEmpty);
    expect(find.text('Active relays'), findsOneWidget);
    expect(find.text(removed.addr), findsOneWidget);
  });

  testWidgets('forget drops a declined invitation', (tester) async {
    const declined = HostEndpoint(
      addr: 'ws://192.168.1.4:3100/ws',
      edPubKey:
          'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
    );
    await host.declineHost(declined);

    await tester.pumpWidget(
      wrap(RelaysScreen(host: host, changes: const Stream<void>.empty())),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Forget'));
    await tester.pumpAndSettle();

    expect(host.declinedHosts, isEmpty);
    expect(host.removedHosts, isEmpty);
    expect(find.text(declined.addr), findsNothing);
  });

  testWidgets('a relay is shared only after opting in', (tester) async {
    const active = HostEndpoint(
      addr: 'wss://relay.example/ws',
      edPubKey:
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    );
    await host.addHost(active);

    await tester.pumpWidget(
      wrap(RelaysScreen(host: host, changes: const Stream<void>.empty())),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(active.addr));
    await tester.pumpAndSettle();
    expect(find.text('Private relay'), findsOneWidget);
    expect(find.text('Share'), findsNothing);

    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();

    expect(host.isShareable(active.addr), isTrue);
    expect(find.text('Share'), findsOneWidget);
    expect(find.textContaining('soty://host'), findsOneWidget);
  });

  testWidgets('the default relay is offered when nothing is configured', (
    tester,
  ) async {
    final defaultRelay = defaultRelayEndpoint();
    expect(defaultRelay, isNotNull);

    await tester.pumpWidget(
      wrap(RelaysScreen(host: host, changes: const Stream<void>.empty())),
    );
    await tester.pumpAndSettle();

    expect(find.text('Restore default relay'), findsOneWidget);

    await tester.tap(find.text('Restore default relay'));
    await tester.pumpAndSettle();

    expect(host.hosts.map((h) => h.addr), contains(defaultRelay!.addr));
    expect(find.text('Restore default relay'), findsNothing);
    expect(find.text(defaultRelay.addr), findsOneWidget);
  });

  testWidgets('an empty list says so instead of showing nothing', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrap(RelaysScreen(host: host, changes: const Stream<void>.empty())),
    );
    await tester.pumpAndSettle();

    expect(find.text('Nothing here'), findsNWidgets(3));
  });

  testWidgets('the search action lists a relay found on the LAN', (
    tester,
  ) async {
    const found = LanRelayCandidate(
      endpoint: HostEndpoint(
        addr: 'ws://192.168.1.9:3100/ws',
        edPubKey:
            'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd',
      ),
      version: '1.7.23+41',
    );
    await tester.pumpWidget(
      wrap(
        RelaysScreen(
          host: host,
          changes: const Stream<void>.empty(),
          discoverLan: () async => const [found],
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Search in local network'));
    await tester.pumpAndSettle();

    expect(find.text('Found on your network'), findsOneWidget);
    expect(find.text(found.addr), findsOneWidget);

    await tester.tap(find.byTooltip('Connect'));
    await tester.pumpAndSettle();

    expect(host.hosts.map((h) => h.addr), contains(found.addr));
  });

  testWidgets('a manual search without results says so', (tester) async {
    await tester.pumpWidget(
      wrap(
        RelaysScreen(
          host: host,
          changes: const Stream<void>.empty(),
          discoverLan: () async => const [],
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Search in local network'));
    await tester.pumpAndSettle();

    expect(find.text('No relays found'), findsOneWidget);
  });
}

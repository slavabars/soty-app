import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dtm_app/core/crypto/envelope_crypto.dart';
import 'package:dtm_app/core/crypto/handshake.dart';
import 'package:dtm_app/core/crypto/keypair.dart';
import 'package:dtm_app/core/host/host_link.dart';
import 'package:dtm_app/core/host/relay_share.dart';
import 'package:dtm_app/core/security_limits.dart'
    show
        hostPoolMaxFailures,
        maxFallbackDials,
        maxFrameBytes,
        maxHosts,
        maxRememberedRelayAge,
        maxRememberedRelays,
        trackerStopPeerListCount;
import 'package:dtm_app/core/storage/database.dart';
import 'package:dtm_app/core/storage/message_dao.dart';
import 'package:dtm_app/core/storage/settings_dao.dart';
import 'package:dtm_app/core/sync/gossip_message.dart';
import 'package:dtm_app/core/transport/host/host_transport.dart';
import 'package:dtm_app/core/transport/transport.dart';
import 'package:dtm_app/models/envelope.dart';
import 'package:dtm_app/models/peer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('HostTransport', () {
    final identityHex = List.filled(64, 'e').join();

    late _FakeHost fake;
    late AppDatabase db;
    late SettingsDao settings;
    late MessageDao messageDao;
    late DtmKeyPair device;
    late _RecordingSink sink;

    setUp(() async {
      fake = _FakeHost(identityHex: identityHex);
      await fake.start();
      db = AppDatabase.inMemory();
      settings = SettingsDao(db);
      messageDao = MessageDao(db);
      device = await DtmKeyPair.generate();
      sink = _RecordingSink();
    });

    tearDown(() async {
      await fake.stop();
      await db.close();
    });

Future<HostTransport> makeTransport({
    PeerImportable? peerImport,
    int Function()? peerCount,
    HostEndpoint? bootstrapHost,
    Set<String> retiredHosts = const <String>{},
    Duration reconnectBase = const Duration(seconds: 2),
    int? maxHostFailures,
    bool allowLoopbackHosts = true,
    bool allowPrivateShared = false,
    Duration presenceRefresh = const Duration(seconds: 30),
    Future<WebSocket> Function(String, Duration)? webSocketConnector,
  }) async {
    final transport = HostTransport(
      settings: settings,
      lastTimestamp: messageDao.latestTimestamp,
      peerImport: peerImport,
      peerCount: peerCount,
      bootstrapHost: bootstrapHost,
      retiredHosts: retiredHosts,
      reconnectBase: reconnectBase,
      maxHostFailures: maxHostFailures ?? hostPoolMaxFailures,
      allowLoopbackHosts: allowLoopbackHosts,
      allowPrivateShared: allowPrivateShared,
      presenceRefresh: presenceRefresh,
      webSocketConnector: webSocketConnector,
    );
    transport.setEnvelopeSink(sink);
    await transport.start(
      myEdPubKey: await device.ed25519PublicKeyHex,
      myXPubKey: await device.x25519PublicKeyHex,
      displayName: 'tester',
    );
    // Production defaults to manual; these fixtures exercise tracker
    // discovery unless the test explicitly stores a mode.
    if (await settings.get('soty.relayMode') == null) {
      await transport.setRelayMode(RelayMode.auto);
    }
    addTearDown(transport.stop);
    return transport;
  }

    test('unions the baked-in relay and drops a retired address', () async {
      const retired = HostEndpoint(addr: 'ws://10.0.0.1:3100/ws');
      const manual = HostEndpoint(addr: 'wss://example.test/ws');
      await settings.set(
        'soty.hosts',
        jsonEncode([retired.toJson(), manual.toJson()]),
      );
      final fresh = HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws');

      final transport = await makeTransport(
        bootstrapHost: fresh,
        retiredHosts: {retired.addr},
      );
      await _until(
        () => transport.connectedHosts.any((h) => h.addr == fresh.addr),
      );

      final stored = HostLink.decodeStoredList(
        (await settings.get('soty.hosts'))!,
      );
      final addrs = stored.map((h) => h.addr).toSet();
      expect(addrs, contains(fresh.addr));
      expect(addrs, contains(manual.addr));
      expect(addrs, isNot(contains(retired.addr)));
    });

    test('drops a retired address from learned hosts and the visible list',
        () async {
      const retired = HostEndpoint(addr: 'ws://10.0.0.9:3100/ws');
      await settings.set(
        'soty.hosts',
        jsonEncode([retired.toJson()]),
      );
      await settings.set('soty.learnedHosts', jsonEncode([retired.addr]));

      final transport = await makeTransport(retiredHosts: {retired.addr});

      expect(
        transport.visibleHosts.map((h) => h.addr),
        isNot(contains(retired.addr)),
      );
      final learned =
          jsonDecode((await settings.get('soty.learnedHosts'))!) as List;
      expect(learned, isNot(contains(retired.addr)));
    });

    test('does not duplicate a bootstrap host that is already stored',
        () async {
      final endpoint = HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws');
      await settings.set(
        'soty.hosts',
        jsonEncode([endpoint.toJson()]),
      );

      final transport = await makeTransport(bootstrapHost: endpoint);
      await _until(
        () => transport.connectedHosts.any((h) => h.addr == endpoint.addr),
      );

      final stored = HostLink.decodeStoredList(
        (await settings.get('soty.hosts'))!,
      );
      expect(stored.map((h) => h.addr), [endpoint.addr]);
    });

    test('subscribes with the inbound-only cursor, never an outbound one',
        () async {
      final peer = await DtmKeyPair.generate();
      final deviceX = await device.x25519PublicKeyHex;
      final deviceEd = await device.ed25519PublicKeyHex;
      final peerX = await peer.x25519PublicKeyHex;

      final inbound = await createEnvelopeForPubKey(
        sender: peer,
        recipientX25519PubKeyHex: deviceX,
        plaintext: 'mine',
        timestamp: 2000,
      );
      final outbound = await createEnvelopeForPubKey(
        sender: device,
        recipientX25519PubKeyHex: peerX,
        plaintext: 'me newer',
        timestamp: 4000,
      );
      await messageDao.insertIfAbsent(inbound, source: 'p2p');
      await messageDao.insertIfAbsent(outbound, source: 'local');

      final transport = HostTransport(
        settings: settings,
        lastTimestamp: () =>
            messageDao.latestInboundTimestamp(deviceX, deviceEd),
        bootstrapHost: HostEndpoint(
          addr: 'ws://127.0.0.1:${fake.port}/ws',
        ),
      );
      transport.setEnvelopeSink(sink);
      await transport.start(
        myEdPubKey: deviceEd,
        myXPubKey: deviceX,
        displayName: 'tester',
      );
      addTearDown(transport.stop);

      await _until(() => fake.inbounds.any((m) => m is SubscribeMessage));
      final subscribe = fake.inbounds.whereType<SubscribeMessage>().single;
      expect(await messageDao.latestTimestamp(), 4000);
      expect(await messageDao.latestInboundTimestamp(deviceX, deviceEd), 2000);
      // The own outbound (global max) must never push the backfill cursor.
      expect(subscribe.since, 2000);
    });

    test('adds a host, subscribes with the own X key, and persists it',
        () async {
      final transport = await makeTransport();
      final endpoint = HostEndpoint(
        addr: 'ws://127.0.0.1:${fake.port}/ws',
      );

      expect(await transport.addHost(endpoint), isTrue);
      await _until(() => fake.inbounds.any((m) => m is SubscribeMessage));

      final subscribe = fake.inbounds.whereType<SubscribeMessage>().single;
      expect(subscribe.keys, [await device.x25519PublicKeyHex]);
      expect(transport.hosts.single.addr, endpoint.addr);
      expect(transport.connectedHosts.map((h) => h.addr), [endpoint.addr]);

      final persisted = jsonDecode((await settings.get('soty.hosts'))!);
      expect(persisted, isA<List<dynamic>>());
      expect(persisted.first['addr'], endpoint.addr);
    });

    test('relayed envelopes reach the sink with source and hops', () async {
      final sender = await DtmKeyPair.generate();
      final envelope = await createEnvelopeForPubKey(
        sender: sender,
        recipientX25519PubKeyHex: await device.x25519PublicKeyHex,
        plaintext: 'relayed',
      );
      fake.relayOnSubscribe = [
        [envelope],
      ];

      final transport = await makeTransport();
      await transport.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws'),
      );

      await _until(() => sink.received.isNotEmpty);
      final (got, source, hops) = sink.received.single;
      expect(got.id, envelope.id);
      expect(source, TransportSource.host);
      expect(hops, 0);
    });

    test('send resolves on the published ack', () async {
      final transport = await makeTransport();
      await transport.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws'),
      );
      await _until(() => transport.connectedHosts.isNotEmpty);

      final peer = await DtmKeyPair.generate();
      final ok = await createEnvelopeForPubKey(
        sender: device,
        recipientX25519PubKeyHex: await peer.x25519PublicKeyHex,
        plaintext: 'ack me',
      );
      expect(await transport.send(ok), Channel.host);

      fake.acceptPublished = false;
      final rejected = await createEnvelopeForPubKey(
        sender: device,
        recipientX25519PubKeyHex: await peer.x25519PublicKeyHex,
        plaintext: 'reject me',
      );
      expect(await transport.send(rejected), isNull);
    });

    test('a direct-only slice is published live, never stored', () async {
      final transport = await makeTransport();
      await transport.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws'),
      );
      await _until(() => transport.connectedHosts.isNotEmpty);
      final peer = await DtmKeyPair.generate();
      final envelope = await createEnvelopeForPubKey(
        sender: device,
        recipientX25519PubKeyHex: await peer.x25519PublicKeyHex,
        plaintext: 'live slice',
      );

      expect(await transport.send(envelope, directOnly: true), Channel.host);
      expect(
        fake.inbounds.whereType<PublishLiveMessage>(),
        hasLength(1),
      );
      expect(fake.inbounds.whereType<PublishMessage>(), isEmpty);
    });

    test('a relay that connects later receives a previously accepted envelope',
        () async {
      final second = _FakeHost(identityHex: identityHex);
      await second.start();
      addTearDown(second.stop);
      final transport = await makeTransport();
      var readyEvents = 0;
      final readySub = transport.readyEvents.listen((_) => readyEvents++);
      addTearDown(readySub.cancel);

      await transport.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws'),
      );
      await _until(() => transport.connectedHosts.isNotEmpty);
      expect(readyEvents, 1);

      final peer = await DtmKeyPair.generate();
      final envelope = await createEnvelopeForPubKey(
        sender: device,
        recipientX25519PubKeyHex: await peer.x25519PublicKeyHex,
        plaintext: 'reach the second relay',
      );
      expect(await transport.send(envelope), Channel.host);
      expect(fake.inbounds.whereType<PublishMessage>(), hasLength(1));

      await transport.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${second.port}/ws'),
      );
      await _until(() => transport.connectedHosts.length == 2);
      expect(readyEvents, 2);

      // A retry publishes to the newly connected relay, while the first one
      // is not spammed with the same envelope again on this connection.
      expect(await transport.send(envelope), Channel.host);
      expect(second.inbounds.whereType<PublishMessage>(), hasLength(1));
      expect(fake.inbounds.whereType<PublishMessage>(), hasLength(1));
    });

    test('send returns false with nothing connected', () async {
      final transport = await makeTransport();
      final peer = await DtmKeyPair.generate();
      final envelope = await createEnvelopeForPubKey(
        sender: device,
        recipientX25519PubKeyHex: await peer.x25519PublicKeyHex,
        plaintext: 'nobody home',
      );
      expect(await transport.send(envelope), isNull);
    });

    test('a pinned host whose identity mismatches is dropped', () async {
      final transport = await makeTransport();
      final pinned = HostEndpoint(
        addr: 'ws://127.0.0.1:${fake.port}/ws',
        edPubKey: List.filled(64, 'f').join(),
      );

      await transport.addHost(pinned);
      await _until(
        () => fake.helloCount >= 1 && transport.connectedHosts.isEmpty,
      );

      expect(fake.inbounds.any((m) => m is SubscribeMessage), isFalse);

      final peer = await DtmKeyPair.generate();
      final envelope = await createEnvelopeForPubKey(
        sender: device,
        recipientX25519PubKeyHex: await peer.x25519PublicKeyHex,
        plaintext: 'dropped',
      );
      expect(await transport.send(envelope), isNull);
    });

    test('persisted hosts reconnect on a later start', () async {
      final first = await makeTransport();
      await first.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws'),
      );
      await _until(() => fake.helloCount >= 1);
      await first.stop();

      final second = await makeTransport();
      await _until(() => fake.helloCount >= 2);
      await _until(() => second.connectedHosts.isNotEmpty);
    });

    test('re-subscribes after its socket is dropped and resumes live relay',
        () async {
      final transport = await makeTransport();
      await transport.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws'),
      );
      await _until(() => fake.subscriptions >= 1);

      await fake.dropAll();
      await _until(() => fake.subscriptions >= 2);

      final sender = await DtmKeyPair.generate();
      final envelope = await createEnvelopeForPubKey(
        sender: sender,
        recipientX25519PubKeyHex: await device.x25519PublicKeyHex,
        plaintext: 'after reconnect',
      );
      fake.relayToAll(envelope);

      await _until(() => sink.received.isNotEmpty);
      expect(sink.received.single.$1.id, envelope.id);
      expect(sink.received.single.$2, TransportSource.host);
    });

    test('a garbage greeting drops the connection', () async {
      fake.garbageGreeting = true;
      final transport = await makeTransport();
      await transport.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws'),
      );
      await _until(
        () => fake.helloCount >= 1 && transport.connectedHosts.isEmpty,
      );

      final peer = await DtmKeyPair.generate();
      final envelope = await createEnvelopeForPubKey(
        sender: device,
        recipientX25519PubKeyHex: await peer.x25519PublicKeyHex,
        plaintext: 'garbage',
      );
      expect(await transport.send(envelope), isNull);
    });

    test('requests PEER_LIST only from tracker-capable hosts', () async {
      fake.trackerCapable = false;
      final transport = await makeTransport();
      await transport.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws'),
      );
      await _until(() => fake.subscriptions >= 1);
      expect(transport.trackerRequestsSent, 0);

      fake.trackerCapable = true;
      await fake.dropAll();
      await _until(() => fake.peerListRequests >= 1);
      expect(transport.trackerRequestsSent, greaterThanOrEqualTo(1));
    });

    test('imports tracker peers into the p2p book via peerImport', () async {
      final importer = _RecordingImporter();
      final refPeer = await DtmKeyPair.generate();
      final otherPeer = await DtmKeyPair.generate();
      fake.peerListReply = [
        PeerRef(
          xPubKey: await refPeer.x25519PublicKeyHex,
          peerId: '12D3KooWEXAMPLE',
        ),
        PeerRef(
          xPubKey: await otherPeer.x25519PublicKeyHex,
          peerId: '12D3KooWOTHER',
          addrs: const ['/ip4/10.0.2.2/tcp/5011'],
        ),
      ];

      final transport = await makeTransport(peerImport: importer);
      await transport.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws'),
      );

      await _until(() => importer.imported.isNotEmpty);
      expect(importer.imported.map((p) => p.pubKey), [
        await refPeer.x25519PublicKeyHex,
        await otherPeer.x25519PublicKeyHex,
      ]);
      expect(importer.imported.last.peerId, '12D3KooWOTHER');
      expect(importer.imported.last.addrs.single,
          '/ip4/10.0.2.2/tcp/5011');
      expect(importer.imported.last.isContact, isFalse);
      expect(transport.peersImported, 2);
    });

    test('a later peer list refreshes a known peer\u0027s addresses', () async {
      final importer = _RecordingImporter();
      final peer = await DtmKeyPair.generate();
      final xPub = await peer.x25519PublicKeyHex;
      fake.peerListReply = [PeerRef(xPubKey: xPub, peerId: '12D3KooWONE')];

      final transport = await makeTransport(peerImport: importer);
      await transport.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws'),
      );
      await _until(() => importer.imported.isNotEmpty);
      expect(importer.imported.single.addrs, isEmpty);
      expect(transport.peersImported, 1);

      fake.peerListReply = [
        PeerRef(
          xPubKey: xPub,
          peerId: '12D3KooWONE',
          addrs: const ['/ip4/10.0.2.2/tcp/5011'],
        ),
      ];
      await transport.reannounce();

      await _until(() => importer.imported.length >= 2);
      expect(importer.imported.last.addrs, ['/ip4/10.0.2.2/tcp/5011']);
      expect(transport.peersImported, 1);
    });

    test('learned tracker hosts join the pool and get subscribed', () async {
      final second = _FakeHost(identityHex: identityHex);
      await second.start();
      addTearDown(second.stop);
      fake.hostListReply = [
        HostEndpoint(addr: 'ws://127.0.0.1:${second.port}/ws'),
      ];

      final transport = await makeTransport();
      await transport.setRelayMode(RelayMode.auto);
      await transport.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws'),
      );

      await _until(() => second.subscriptions >= 1);
      expect(transport.hosts.map((h) => h.addr), [
        'ws://127.0.0.1:${fake.port}/ws',
        'ws://127.0.0.1:${second.port}/ws',
      ]);
    });

    test(
        'auto mode with a full p2p book still learns hosts but skips peers',
        () async {
      final importer = _RecordingImporter();
      final second = _FakeHost(identityHex: identityHex);
      await second.start();
      addTearDown(second.stop);
      fake.peerListReply = [
        PeerRef(
          xPubKey: List.filled(64, 'b').join(),
          peerId: '12D3KooWFULLBOOK',
        ),
      ];
      fake.hostListReply = [
        HostEndpoint(addr: 'ws://127.0.0.1:${second.port}/ws'),
      ];

      final transport = await makeTransport(
        peerCount: () => trackerStopPeerListCount + 10,
        peerImport: importer,
      );
      await transport.setRelayMode(RelayMode.auto);
      await transport.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws'),
      );

      await _until(() => fake.peerListRequests >= 1);
      await _until(() => second.subscriptions >= 1);
      expect(transport.trackerRequestsSent, greaterThanOrEqualTo(1));
      expect(importer.imported, isEmpty);
      expect(transport.hosts.map((h) => h.addr), [
        'ws://127.0.0.1:${fake.port}/ws',
        'ws://127.0.0.1:${second.port}/ws',
      ]);
    });

    test('refuses a loopback endpoint learned from the tracker', () async {
      final second = _FakeHost(identityHex: identityHex);
      await second.start();
      addTearDown(second.stop);
      fake.hostListReply = [
        HostEndpoint(addr: 'ws://127.0.0.1:${second.port}/ws'),
      ];

      final transport = await makeTransport(allowLoopbackHosts: false);
      await transport.setRelayMode(RelayMode.auto);
      await transport.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws'),
      );
      await _until(() => fake.peerListRequests >= 1);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(transport.hosts.map((h) => h.addr), [
        'ws://127.0.0.1:${fake.port}/ws',
      ]);
      expect(second.subscriptions, 0);
    });

    test('a pinned relay signs WELCOME and is accepted', () async {
      final signer = await DtmKeyPair.generate();
      final pub = await signer.ed25519PublicKeyHex;
      final signed = _FakeHost(identityHex: pub, signer: signer);
      await signed.start();
      addTearDown(signed.stop);

      final transport = await makeTransport(
        bootstrapHost: HostEndpoint(
          addr: 'ws://127.0.0.1:${signed.port}/ws',
          edPubKey: pub,
        ),
      );
      await _until(() => signed.subscriptions >= 1);
      expect(transport.connectedHosts, hasLength(1));
    });

    test('a pinned relay without a WELCOME signature is rejected', () async {
      final signer = await DtmKeyPair.generate();
      final pub = await signer.ed25519PublicKeyHex;
      final unsigned = _FakeHost(identityHex: pub);
      await unsigned.start();
      addTearDown(unsigned.stop);

      final transport = await makeTransport(
        bootstrapHost: HostEndpoint(
          addr: 'ws://127.0.0.1:${unsigned.port}/ws',
          edPubKey: pub,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(transport.connectedHosts, isEmpty);
      expect(unsigned.subscriptions, 0);
    });

    test('manual mode never requests discovery or dials tracker hosts',
        () async {
      final second = _FakeHost(identityHex: identityHex);
      await second.start();
      addTearDown(second.stop);
      fake.hostListReply = [
        HostEndpoint(addr: 'ws://127.0.0.1:${second.port}/ws'),
      ];

      final transport = await makeTransport(
        peerCount: () => trackerStopPeerListCount + 10,
      );
      await transport.setRelayMode(RelayMode.manual);
      await transport.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws'),
      );
      await _until(() => fake.subscriptions >= 1);

      expect(transport.relayMode, RelayMode.manual);
      expect(fake.peerListRequests, 0);
      expect(second.subscriptions, 0);
      expect(transport.hosts, hasLength(1));
      expect(transport.visibleHosts.map((h) => h.addr), [
        'ws://127.0.0.1:${fake.port}/ws',
      ]);
    });

    test('a remembered tracker relay waits until the configured relay fails',
        () async {
      final signer = await DtmKeyPair.generate();
      final pub = await signer.ed25519PublicKeyHex;
      final second = _FakeHost(identityHex: pub, signer: signer);
      await second.start();
      addTearDown(second.stop);
      final secondEndpoint = HostEndpoint(
        addr: 'ws://127.0.0.1:${second.port}/ws',
        edPubKey: pub,
      );
      final fakeEndpoint = HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws');
      fake.hostListReply = [secondEndpoint];

      final transport = await makeTransport(
        reconnectBase: const Duration(milliseconds: 20),
      );
      await transport.setRelayMode(RelayMode.auto);
      await transport.addHost(fakeEndpoint);
      await _until(() => second.subscriptions >= 1);
      await _until(() => transport.usedHosts.length == 1);
      expect(transport.connectedHosts, hasLength(2));

      // Manual mode is a fallback: with the configured relay healthy the
      // remembered tracker relay is dropped, but stays visible and known.
      await transport.setRelayMode(RelayMode.manual);
      await _until(() => transport.connectedHosts.length == 1);
      expect(transport.visibleHosts, hasLength(2));
      final learned =
          jsonDecode((await settings.get('soty.learnedHosts'))!) as List;
      expect(learned, contains(secondEndpoint.addr));

      // The primary dies: the remembered relay is dialled.
      await fake.dropAll();
      await fake.stop();
      await _until(() => second.subscriptions >= 2);
      expect(
        transport.connectedHosts.map((h) => h.addr),
        contains(secondEndpoint.addr),
      );
    });

    test('an unpinned session is never remembered', () async {
      final unsigned = _FakeHost(identityHex: identityHex);
      await unsigned.start();
      addTearDown(unsigned.stop);

      final transport = await makeTransport();
      await transport.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${unsigned.port}/ws'),
      );
      await _until(() => unsigned.subscriptions >= 1);
      expect(transport.usedHosts, isEmpty);
    });

    test(
        'manual drains a learned relay that never carried traffic and auto '
        'redials it', () async {
      final second = _FakeHost(identityHex: identityHex);
      await second.start();
      addTearDown(second.stop);
      fake.hostListReply = [
        HostEndpoint(addr: 'ws://127.0.0.1:${second.port}/ws'),
      ];

      final transport = await makeTransport(
        reconnectBase: const Duration(milliseconds: 20),
      );
      await transport.setRelayMode(RelayMode.auto);
      await transport.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws'),
      );
      await _until(() => second.subscriptions >= 1);
      // Unpinned: it completes a session but is never remembered.
      expect(transport.usedHosts, isEmpty);

      await transport.setRelayMode(RelayMode.manual);
      await _until(() => transport.connectedHosts.length == 1);
      expect(transport.visibleHosts, hasLength(1));

      await transport.setRelayMode(RelayMode.auto);
      await _until(() => transport.connectedHosts.length == 2);
    });

    test('a learned relay that never carried traffic stays off in manual',
        () async {
      final second = _FakeHost(identityHex: identityHex);
      await second.start();
      addTearDown(second.stop);
      final addr = 'ws://127.0.0.1:${second.port}/ws';
      await settings.set('soty.relayMode', 'manual');
      await settings.set(
        'soty.hosts',
        jsonEncode([HostEndpoint(addr: addr).toJson()]),
      );
      await settings.set('soty.learnedHosts', jsonEncode([addr]));

      final transport = await makeTransport();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(second.subscriptions, 0);
      expect(transport.connectedHosts, isEmpty);
    });

    test('connecting a learned relay explicitly dials it in manual mode',
        () async {
      final second = _FakeHost(identityHex: identityHex);
      await second.start();
      addTearDown(second.stop);
      final addr = 'ws://127.0.0.1:${second.port}/ws';
      await settings.set('soty.relayMode', 'manual');
      await settings.set(
        'soty.hosts',
        jsonEncode([HostEndpoint(addr: addr).toJson()]),
      );
      await settings.set('soty.learnedHosts', jsonEncode([addr]));

      final transport = await makeTransport();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(second.subscriptions, 0);

      await transport.addHost(HostEndpoint(addr: addr));
      await _until(() => second.subscriptions >= 1);
    });

    test('connecting a learned relay missing from the pool drops the mark',
        () async {
      final second = _FakeHost(identityHex: identityHex);
      await second.start();
      addTearDown(second.stop);
      final addr = 'ws://127.0.0.1:${second.port}/ws';
      await settings.set('soty.relayMode', 'manual');
      await settings.set('soty.learnedHosts', jsonEncode([addr]));

      final transport = await makeTransport();
      await transport.addHost(HostEndpoint(addr: addr));
      await _until(() => second.subscriptions >= 1);
      final learned =
          jsonDecode((await settings.get('soty.learnedHosts'))!) as List;
      expect(learned, isNot(contains(addr)));
    });

    test('a session is remembered across a restart and dialled in manual',
        () async {
      final signer = await DtmKeyPair.generate();
      final pub = await signer.ed25519PublicKeyHex;
      final second = _FakeHost(identityHex: pub, signer: signer);
      await second.start();
      addTearDown(second.stop);
      final addr = 'ws://127.0.0.1:${second.port}/ws';

      final first = await makeTransport();
      await first.addHost(HostEndpoint(addr: addr, edPubKey: pub));
      await _until(() => second.subscriptions >= 1);
      await _until(() => first.usedHosts.length == 1);
      await first.stop();

      // A later start knows the address only as a relay this device used:
      // the tracker marked it learned and the configured list is empty.
      await settings.set('soty.relayMode', 'manual');
      await settings.set('soty.hosts', jsonEncode(const <Object>[]));
      await settings.set('soty.learnedHosts', jsonEncode([addr]));

      final restarted = await makeTransport();
      expect(restarted.relayMode, RelayMode.manual);
      await _until(() => second.subscriptions >= 2);
      expect(
        restarted.connectedHosts.map((h) => h.addr),
        contains(addr),
      );
    });

    test('removing a remembered relay clears the memory', () async {
      final signer = await DtmKeyPair.generate();
      final pub = await signer.ed25519PublicKeyHex;
      final second = _FakeHost(identityHex: pub, signer: signer);
      await second.start();
      addTearDown(second.stop);
      final addr = 'ws://127.0.0.1:${second.port}/ws';

      final transport = await makeTransport();
      await transport.addHost(HostEndpoint(addr: addr, edPubKey: pub));
      await _until(() => transport.usedHosts.length == 1);

      await transport.removeHost(addr);
      expect(transport.usedHosts, isEmpty);
      final stored = (await settings.get('soty.relay.used')) ?? '[]';
      expect(jsonDecode(stored), isEmpty);
    });

    test('a relay that fails the pin check is never remembered', () async {
      final second = _FakeHost(identityHex: identityHex);
      await second.start();
      addTearDown(second.stop);
      final addr = 'ws://127.0.0.1:${second.port}/ws';
      await settings.set('soty.relayMode', 'auto');
      await settings.set(
        'soty.hosts',
        jsonEncode([
          HostEndpoint(addr: addr, edPubKey: List.filled(64, 'a').join())
              .toJson(),
        ]),
      );
      await settings.set('soty.learnedHosts', jsonEncode([addr]));

      final transport = await makeTransport();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(second.subscriptions, 0);
      expect(transport.connectedHosts, isEmpty);
      expect(transport.usedHosts, isEmpty);
      final learned =
          jsonDecode((await settings.get('soty.learnedHosts'))!) as List;
      expect(learned, contains(addr));
    });

    test('hostile relay memory is dropped and capped', () async {
      final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
      final valid = <Object>[
        for (var i = 0; i < 40; i++)
          <String, Object>{
            'addr': 'wss://relay$i.example/ws',
            'edPubKey': List.filled(64, 'b').join(),
            'lastOkMs': nowMs - i * 1000,
          },
        'not-an-object',
        <String, Object>{
          'addr': 'ftp://nope/ws',
          'edPubKey': '',
          'lastOkMs': 1,
        },
        <String, Object>{
          'addr': 'wss://shortkey.example/ws',
          'edPubKey': 'zz',
          'lastOkMs': 1,
        },
        <String, Object>{
          'addr': 'wss://unpinned.example/ws',
          'edPubKey': '',
          'lastOkMs': 1,
        },
      ];
      await settings.set('soty.relayMode', 'manual');
      await settings.set('soty.relay.used', jsonEncode(valid));

      var dials = 0;
      final transport = await makeTransport(
        webSocketConnector: (url, interval) async {
          dials++;
          throw const WebSocketException('refused');
        },
      );
      expect(
        transport.usedHosts.length,
        lessThanOrEqualTo(maxRememberedRelays),
      );
      expect(
        transport.usedHosts.map((h) => h.addr),
        isNot(contains('ftp://nope/ws')),
      );
      expect(
        transport.usedHosts.map((h) => h.addr),
        isNot(contains('wss://unpinned.example/ws')),
      );
      expect(transport.hosts.length, lessThanOrEqualTo(maxHosts));
      // Freshest records win: the oldest ones are trimmed, not the newest.
      final kept = transport.usedHosts.map((h) => h.addr).toSet();
      expect(kept.every((addr) => addr.contains('relay')), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(dials, greaterThanOrEqualTo(1));
    });

    test('a remembered relay older than the TTL is forgotten on load',
        () async {
      final now = DateTime.now().toUtc().millisecondsSinceEpoch;
      final key = List.filled(64, 'b').join();
      await settings.set('soty.relayMode', 'manual');
      await settings.set(
        'soty.learnedHosts',
        jsonEncode(['wss://old.example/ws', 'wss://new.example/ws']),
      );
      await settings.set(
        'soty.relay.used',
        jsonEncode([
          <String, Object>{
            'addr': 'wss://old.example/ws',
            'edPubKey': key,
            'lastOkMs': now - maxRememberedRelayAge.inMilliseconds - 1000,
          },
          <String, Object>{
            'addr': 'wss://new.example/ws',
            'edPubKey': key,
            'lastOkMs': now - 1000,
          },
        ]),
      );

      final dials = <String>[];
      final transport = await makeTransport(
        webSocketConnector: (url, interval) async {
          dials.add(url);
          throw const WebSocketException('refused');
        },
      );
      expect(
        transport.usedHosts.map((h) => h.addr),
        ['wss://new.example/ws'],
      );
      expect(dials, isNot(contains('wss://old.example/ws')));
    });

    test('four failed probes forget a remembered relay', () async {
      final signer = await DtmKeyPair.generate();
      final pub = await signer.ed25519PublicKeyHex;
      final second = _FakeHost(identityHex: pub, signer: signer);
      await second.start();
      addTearDown(second.stop);
      final addr = 'ws://127.0.0.1:${second.port}/ws';

      final transport = await makeTransport(
        reconnectBase: const Duration(milliseconds: 20),
      );
      await transport.addHost(HostEndpoint(addr: addr, edPubKey: pub));
      await _until(() => transport.usedHosts.length == 1);

      await second.dropAll();
      await second.stop();
      await _until(
        () => transport.usedHosts.isEmpty,
        timeout: const Duration(seconds: 15),
      );
      // The configured relay stays in the pool; only the memory is dropped.
      expect(transport.hosts.map((h) => h.addr), contains(addr));
    });

    test('one fallback pass dials at most maxFallbackDials relays', () async {
      final now = DateTime.now().toUtc().millisecondsSinceEpoch;
      final key = List.filled(64, 'b').join();
      final addrs = [
        for (var i = 0; i < 5; i++) 'wss://relay$i.example/ws',
      ];
      await settings.set('soty.relayMode', 'manual');
      await settings.set('soty.learnedHosts', jsonEncode(addrs));
      await settings.set(
        'soty.relay.used',
        jsonEncode([
          for (final addr in addrs)
            <String, Object>{
              'addr': addr,
              'edPubKey': key,
              'lastOkMs': now,
            },
        ]),
      );

      var started = 0;
      final gate = Completer<WebSocket>();
      await makeTransport(
        webSocketConnector: (url, interval) {
          started++;
          return gate.future;
        },
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(started, maxFallbackDials);
      gate.completeError(const WebSocketException('done'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });

    test('a successful session resets the failure counter', () async {
      final signer = await DtmKeyPair.generate();
      final pub = await signer.ed25519PublicKeyHex;
      final second = _FakeHost(identityHex: pub, signer: signer);
      await second.start();
      addTearDown(second.stop);
      final addr = 'ws://127.0.0.1:${second.port}/ws';
      final now = DateTime.now().toUtc().millisecondsSinceEpoch;
      await settings.set('soty.relayMode', 'manual');
      await settings.set(
        'soty.hosts',
        jsonEncode([HostEndpoint(addr: addr, edPubKey: pub).toJson()]),
      );
      await settings.set(
        'soty.relay.used',
        jsonEncode([
          <String, Object>{
            'addr': addr,
            'edPubKey': pub,
            'lastOkMs': now - 1000,
            'failures': 3,
          },
        ]),
      );

      await makeTransport();
      await _until(() => second.subscriptions >= 1);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final stored =
          jsonDecode((await settings.get('soty.relay.used'))!) as List;
      final entry = stored.single as Map<String, dynamic>;
      expect(entry['failures'], 0);
    });

    test('sharing is opt-in and only for public wss relays', () async {
      const key =
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
      const public = HostEndpoint(
        addr: 'wss://relay.example/ws',
        edPubKey: key,
      );
      const lan = HostEndpoint(
        addr: 'ws://192.168.1.2:3100/ws',
        edPubKey: key,
      );
      final transport = await makeTransport(
        webSocketConnector: (url, interval) async {
          throw const WebSocketException('refused');
        },
      );
      await transport.addHost(public);
      await transport.addHost(lan);

      expect(transport.isShareable(public.addr), isFalse);
      expect(transport.shareableHosts, isEmpty);
      expect(await transport.setShareable(lan.addr, true), isFalse);
      expect(await transport.setShareable(public.addr, true), isTrue);

      expect(transport.isShareable(public.addr), isTrue);
      expect(
        transport.shareableHosts.map((h) => h.addr),
        [public.addr],
      );
      final stored =
          jsonDecode((await settings.get(shareableHostsKey))!) as List;
      expect(stored, [public.addr]);
    });

    test('a shared relay is stored but not dialled', () async {
      final transport = await makeTransport(
        allowPrivateShared: true,
        webSocketConnector: (url, interval) async {
          throw const WebSocketException('refused');
        },
      );
      final added = await transport.importSharedRelays(
        'c' * 64,
        const [
          SharedRelay(
            addr: 'ws://192.168.1.9:3100/ws',
            edPubKey:
                'dddddddddddddddddddddddddddddddd'
                'dddddddddddddddddddddddddddddddd',
            lastOkMs: 1,
          ),
        ],
      );
      expect(added, 1);
      expect(transport.sharedHosts, hasLength(1));
      // Importing is not a reason to dial: only a fallback pass probes it.
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(transport.usedHosts, isEmpty);
    });

    test('shared relays are refused without the private test flag', () async {
      final transport = await makeTransport();
      final added = await transport.importSharedRelays(
        'c' * 64,
        const [
          SharedRelay(
            addr: 'ws://192.168.1.9:3100/ws',
            edPubKey:
                'dddddddddddddddddddddddddddddddd'
                'dddddddddddddddddddddddddddddddd',
            lastOkMs: 1,
          ),
        ],
      );
      expect(added, 0);
      expect(transport.sharedHosts, isEmpty);
    });

    test('a shared relay is promoted after a verified session', () async {
      final signer = await DtmKeyPair.generate();
      final pub = await signer.ed25519PublicKeyHex;
      final second = _FakeHost(identityHex: pub, signer: signer);
      await second.start();
      addTearDown(second.stop);
      final addr = 'ws://127.0.0.1:${second.port}/ws';
      final now = DateTime.now().toUtc().millisecondsSinceEpoch;
      await settings.set('soty.relayMode', 'manual');
      await settings.set(
        'soty.relay.shared',
        jsonEncode([
          <String, Object>{
            'addr': addr,
            'edPubKey': pub,
            'source': 'c' * 64,
            'receivedAt': now,
            'failures': 0,
          },
        ]),
      );

      final transport = await makeTransport(allowPrivateShared: true);
      await _until(() => second.subscriptions >= 1);
      await _until(() => transport.usedHosts.length == 1);
      expect(transport.usedHosts.single.addr, addr);
      expect(transport.sharedHosts, isEmpty);
    });

    test('a shared relay is dropped after two failed probes', () async {
      final dead = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final addr = 'ws://127.0.0.1:${dead.port}/ws';
      await dead.close(force: true);
      final now = DateTime.now().toUtc().millisecondsSinceEpoch;
      await settings.set('soty.relayMode', 'manual');
      await settings.set(
        'soty.relay.shared',
        jsonEncode([
          <String, Object>{
            'addr': addr,
            'edPubKey': 'd' * 64,
            'source': 'c' * 64,
            'receivedAt': now,
            'failures': 0,
          },
        ]),
      );

      final transport = await makeTransport(
        allowPrivateShared: true,
        reconnectBase: const Duration(milliseconds: 20),
      );
      await _until(
        () => transport.sharedHosts.isEmpty,
        timeout: const Duration(seconds: 10),
      );
    });

    test('relay mode is read from persisted settings on start', () async {
      await settings.set('soty.relayMode', 'manual');
      final transport = await makeTransport();
      expect(transport.relayMode, RelayMode.manual);
    });

    test('evicts an unresponsive learned host after maxHostFailures',
        () async {
      final dead = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final deadAddr = 'ws://127.0.0.1:${dead.port}/ws';
      await dead.close(force: true);
      fake.hostListReply = [HostEndpoint(addr: deadAddr)];

      final transport = await makeTransport(
        reconnectBase: const Duration(milliseconds: 500),
        maxHostFailures: 2,
        peerImport: _RecordingImporter(),
      );
      await transport.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws'),
      );

      await _until(() => transport.hosts.any((h) => h.addr == deadAddr));
      await _until(() => !transport.hosts.any((h) => h.addr == deadAddr));

      expect(transport.hosts.map((h) => h.addr), [
        'ws://127.0.0.1:${fake.port}/ws',
      ]);
    });

    test('announces the presence capability in HELLO', () async {
      final transport = await makeTransport();
      await transport.addHost(fake.endpoint);
      await _until(() => fake.helloCount > 0);
      expect(fake.helloCapabilities, contains(dtmPresence));
    });

    test('a PRESENCE feed flips a peer online and back offline', () async {
      final transport = await makeTransport();
      await transport.addHost(fake.endpoint);
      final seen = <DtmPeer>[];
      final sub = transport.peers.listen(seen.add);
      addTearDown(sub.cancel);

      await _until(() => transport.connectedHosts.isNotEmpty);
      final peerX = List.filled(64, 'a').join();
      fake.sendPresence([peerX]);
      await _until(() => seen.any((p) => p.pubKey == peerX && p.online));
      expect(seen.firstWhere((p) => p.pubKey == peerX).online, isTrue);

      fake.sendPresence([]);
      await _until(
        () => seen.any((p) => p.pubKey == peerX && !p.online),
      );
    });

    test('a listener that subscribes after the feed still sees the peers',
        () async {
      final transport = await makeTransport();
      await transport.addHost(fake.endpoint);
      await _until(() => transport.connectedHosts.isNotEmpty);

      final peerX = List.filled(64, 'a').join();
      fake.sendPresence([peerX]);
      await Future<void>.delayed(const Duration(milliseconds: 200));

      final seen = <DtmPeer>[];
      final sub = transport.peers.listen(seen.add);
      addTearDown(sub.cancel);
      await _until(() => seen.isNotEmpty);

      expect(seen.first.pubKey, peerX);
      expect(seen.first.online, isTrue);
    });

    test('presence from one host keeps a peer online while another lists it',
        () async {
      final second = _FakeHost(identityHex: List.filled(64, 'f').join());
      await second.start();
      addTearDown(second.stop);

      final transport = await makeTransport();
      final seen = <DtmPeer>[];
      final sub = transport.peers.listen(seen.add);
      addTearDown(sub.cancel);
      await transport.addHost(fake.endpoint);
      await transport.addHost(
        HostEndpoint(addr: 'ws://127.0.0.1:${second.port}/ws'),
      );
      await _until(() => transport.connectedHosts.length == 2);

      final peerX = List.filled(64, 'b').join();
      fake.sendPresence([peerX]);
      second.sendPresence([peerX]);
      await _until(() => seen.where((p) => p.pubKey == peerX).isNotEmpty);
      expect(
        seen.lastWhere((p) => p.pubKey == peerX).online,
        isTrue,
      );

      fake.sendPresence([]);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(
        seen.lastWhere((p) => p.pubKey == peerX).online,
        isTrue,
        reason: 'the second host still lists the peer',
      );

      second.sendPresence([]);
      await _until(
        () => seen.any((p) => p.pubKey == peerX && !p.online),
      );
    });

    test('a dropped host socket takes its presence claims with it', () async {
      final transport = await makeTransport();
      await transport.addHost(fake.endpoint);
      final seen = <DtmPeer>[];
      final sub = transport.peers.listen(seen.add);
      addTearDown(sub.cancel);

      await _until(() => transport.connectedHosts.isNotEmpty);
      final peerX = List.filled(64, 'c').join();
      fake.sendPresence([peerX]);
      await _until(() => seen.any((p) => p.pubKey == peerX && p.online));

      await fake.dropAll();
      await _until(
        () => seen.any((p) => p.pubKey == peerX && !p.online),
      );
    });

    test('a repeated online feed refreshes lastSeen', () async {
      final transport = await makeTransport(presenceRefresh: Duration.zero);
      await transport.addHost(fake.endpoint);
      final seen = <DtmPeer>[];
      final sub = transport.peers.listen(seen.add);
      addTearDown(sub.cancel);

      await _until(() => transport.connectedHosts.isNotEmpty);
      final peerX = List.filled(64, 'f').join();
      fake.sendPresence([peerX]);
      await _until(() => seen.any((p) => p.pubKey == peerX && p.online));
      final first = seen.lastWhere((p) => p.pubKey == peerX).lastSeen;

      await Future<void>.delayed(const Duration(milliseconds: 10));
      fake.sendPresence([peerX]);
      await _until(
        () => seen.where((p) => p.pubKey == peerX && p.online).length >= 2,
      );
      final second = seen.lastWhere((p) => p.pubKey == peerX).lastSeen;

      expect(second.isBefore(first), isFalse);
    });

    test('a presence feed never reports the device itself as a peer',
        () async {
      final transport = await makeTransport();
      await transport.addHost(fake.endpoint);
      final seen = <DtmPeer>[];
      final sub = transport.peers.listen(seen.add);
      addTearDown(sub.cancel);

      await _until(() => transport.connectedHosts.isNotEmpty);
      final myX = await device.x25519PublicKeyHex;
      fake.sendPresence([myX]);
      fake.sendPresence([List.filled(64, 'd').join()]);
      await _until(() => seen.isNotEmpty);
      expect(seen.any((p) => p.pubKey == myX), isFalse);
    });

    test(
      'a removed relay is not readded by the bootstrap on restart',
      () async {
        final endpoint = HostEndpoint(addr: 'ws://127.0.0.1:${fake.port}/ws');
        final first = await makeTransport(bootstrapHost: endpoint);
        expect(first.hosts.map((h) => h.addr), contains(endpoint.addr));

        await first.removeHost(endpoint.addr);
        expect(first.hosts, isEmpty);
        expect(
          first.removedHosts.map((h) => h.addr),
          contains(endpoint.addr),
        );
        await first.stop();

        final second = await makeTransport(bootstrapHost: endpoint);
        expect(second.hosts, isEmpty);
        expect(
          second.removedHosts.map((h) => h.addr),
          contains(endpoint.addr),
        );
      },
    );

    test('removing a relay persists the ban in settings', () async {
      final transport = await makeTransport();
      final endpoint = fake.endpoint;
      await transport.addHost(endpoint);

      await transport.removeHost(endpoint.addr);

      final raw = await settings.get('soty.relay.removed');
      expect(raw, isNotNull);
      expect(_storedAddrs(raw!), contains(endpoint.addr));
    });

    test('a transient eviction does not blacklist the address', () async {
      final transport = await makeTransport();
      final endpoint = fake.endpoint;
      await transport.addHost(endpoint);

      await transport.removeHost(endpoint.addr, remember: false);

      expect(
        transport.removedHosts.map((h) => h.addr),
        isNot(contains(endpoint.addr)),
      );
      expect(await transport.addHost(endpoint), isTrue);
    });

    test('adding a removed relay clears the ban', () async {
      final transport = await makeTransport();
      final endpoint = fake.endpoint;
      await transport.addHost(endpoint);
      await transport.removeHost(endpoint.addr);
      expect(
        transport.removedHosts.map((h) => h.addr),
        contains(endpoint.addr),
      );

      expect(await transport.addHost(endpoint), isTrue);

      expect(
        transport.removedHosts.map((h) => h.addr),
        isNot(contains(endpoint.addr)),
      );
      expect(
        _storedAddrs((await settings.get('soty.relay.removed'))!),
        isNot(contains(endpoint.addr)),
      );
      expect(transport.hosts.map((h) => h.addr), contains(endpoint.addr));
    });

    test('a removed relay is not relearned from the tracker', () async {
      final second = _FakeHost(identityHex: identityHex);
      await second.start();
      addTearDown(second.stop);
      fake.hostListReply = [
        HostEndpoint(addr: 'ws://127.0.0.1:${second.port}/ws'),
      ];

      final transport = await makeTransport();
      await transport.setRelayMode(RelayMode.auto);
      await transport.addHost(fake.endpoint);
      await _until(() => second.subscriptions >= 1);
      final learnedAddr = 'ws://127.0.0.1:${second.port}/ws';

      await transport.removeHost(learnedAddr);
      expect(
        transport.hosts.map((h) => h.addr),
        isNot(contains(learnedAddr)),
      );

      await transport.reannounce();
      await _until(() => fake.peerListRequests >= 1);
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(
        transport.hosts.map((h) => h.addr),
        isNot(contains(learnedAddr)),
      );
      expect(second.subscriptions, 1);
    });

    test('a declined relay is remembered and cleared by adding it', () async {
      final transport = await makeTransport();
      final endpoint = HostEndpoint(
        addr: 'ws://127.0.0.1:${fake.port}/ws',
        edPubKey: List.filled(64, 'a').join(),
      );

      await transport.declineHost(endpoint);
      expect(
        transport.declinedHosts.map((h) => h.addr),
        contains(endpoint.addr),
      );
      expect(
        _storedAddrs((await settings.get('soty.relay.declined'))!),
        contains(endpoint.addr),
      );

      expect(await transport.addHost(endpoint), isTrue);
      expect(
        transport.declinedHosts.map((h) => h.addr),
        isNot(contains(endpoint.addr)),
      );
    });

    test('forgetting a relay drops it from both lists', () async {
      final transport = await makeTransport();
      final endpoint = HostEndpoint(
        addr: 'ws://127.0.0.1:${fake.port}/ws',
        edPubKey: List.filled(64, 'a').join(),
      );
      await transport.declineHost(endpoint);
      await transport.addHost(endpoint);
      await transport.removeHost(endpoint.addr);
      expect(
        transport.removedHosts.map((h) => h.addr),
        contains(endpoint.addr),
      );

      await transport.forgetHost(endpoint.addr);

      expect(
        transport.removedHosts.map((h) => h.addr),
        isNot(contains(endpoint.addr)),
      );
      expect(
        transport.declinedHosts.map((h) => h.addr),
        isNot(contains(endpoint.addr)),
      );
    });
  });
}

class _RecordingImporter implements PeerImportable {
  final List<DtmPeer> imported = [];

  @override
  void importPeer(DtmPeer peer) {
    imported.add(peer);
  }
}

class _RecordingSink implements EnvelopeSink {
  final List<(Envelope, TransportSource, int)> received = [];

  @override
  Future<void> process(
    Envelope envelope, {
    required TransportSource source,
    required int hops,
  }) async {
    received.add((envelope, source, hops));
  }
}

class _FakeHost {
  final String identityHex;
  final DtmKeyPair? signer;
  _FakeHost({required this.identityHex, this.signer});

  bool acceptPublished = true;
  bool garbageGreeting = false;
  bool trackerCapable = true;
  bool liveCapable = true;
  List<PeerRef> peerListReply = const [];
  List<HostEndpoint> hostListReply = const [];
  List<List<Envelope>> relayOnSubscribe = const [];
  final List<GossipMessage> inbounds = [];
  final Set<WebSocket> _sockets = {};
  int helloCount = 0;
  List<String> helloCapabilities = const [];
  int subscriptions = 0;
  int peerListRequests = 0;
  HttpServer? _server;

  int get port => _server!.port;

  HostEndpoint get endpoint => HostEndpoint(addr: 'ws://127.0.0.1:$port/ws');

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen((request) async {
      if (request.method == 'GET' && request.uri.path == '/ws') {
        final ws = await WebSocketTransformer.upgrade(request);
        _sockets.add(ws);
        unawaited(_serve(ws));
      } else {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      }
    });
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    if (server != null) await server.close(force: true);
    _sockets.clear();
  }

  Future<void> dropAll() async {
    final wsList = _sockets.toList(growable: false);
    _sockets.clear();
    for (final ws in wsList) {
      await ws.close();
    }
  }

  void sendPresence(List<String> online) {
    for (final ws in _sockets.toList(growable: false)) {
      ws.add(
        jsonEncode(
          PresenceMessage(
            online: online,
            at: DateTime.now().toUtc().millisecondsSinceEpoch,
          ).toJson(),
        ),
      );
    }
  }

  void relayToAll(Envelope envelope) {
    for (final ws in _sockets.toList(growable: false)) {
      ws.add(
        jsonEncode(
          EnvelopesMessage(envelopes: [envelope], done: false).toJson(),
        ),
      );
    }
  }

  Future<void> _serve(WebSocket ws) async {
    await for (final frame in ws) {
      final text = frame is String
          ? frame
          : utf8.decode(frame as List<int>);
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) continue;
      final message = GossipMessage.fromJson(decoded);
      inbounds.add(message);
      switch (message) {
        case HelloMessage(:final capabilities, :final nonce):
          helloCount++;
          helloCapabilities = capabilities;
          if (garbageGreeting) {
            ws.add('this is not gossip json');
          } else {
            final caps = [
              if (trackerCapable) 'dtm-tracker',
              if (liveCapable) 'dtm-live',
            ];
            final identity = signer == null
                ? identityHex
                : await signer!.ed25519PublicKeyHex;
            final proof = signer == null || nonce == null
                ? null
                : await signHandshakeData(
                    signer!,
                    welcomeProofData(
                      nonce: nonce,
                      serverTime: 0,
                      identity: identity,
                      capabilities: caps,
                    ),
                  );
            ws.add(
              jsonEncode(
                WelcomeMessage(
                  serverTime: 0,
                  retentionSeconds: 3600,
                  maxEnvelopeSize: maxFrameBytes,
                  identity: identity,
                  capabilities: caps,
                  proof: proof,
                ).toJson(),
              ),
            );
          }
        case SubscribeMessage():
          subscriptions++;
          for (final batch in relayOnSubscribe) {
            ws.add(
              jsonEncode(EnvelopesMessage(envelopes: batch).toJson()),
            );
          }
        case PublishMessage(:final envelope):
          ws.add(
            jsonEncode(
              PublishedMessage(
                id: envelope.id,
                accepted: acceptPublished,
              ).toJson(),
            ),
          );
        case PublishLiveMessage(:final envelope):
          ws.add(
            jsonEncode(
              PublishedMessage(
                id: envelope.id,
                accepted: acceptPublished,
              ).toJson(),
            ),
          );
        case WantMessage():
          ws.add(jsonEncode(const HaveMessage(ids: []).toJson()));
        case PeerListRequestMessage():
          peerListRequests++;
          ws.add(
            jsonEncode(
              PeerListMessage(
                peers: peerListReply,
                hosts: hostListReply,
              ).toJson(),
            ),
          );
        case WelcomeMessage() ||
              EnvelopesMessage() ||
              PublishedMessage() ||
              HaveMessage() ||
              GetMessage() ||
              PeerListMessage() ||
              NetworkMessage() ||
              PresenceMessage():
          break;
      }
    }
  }
}

Future<void> _until(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

List<String> _storedAddrs(String raw) => (jsonDecode(raw) as List)
    .map((e) => (e as Map<dynamic, dynamic>)['addr'] as String)
    .toList();

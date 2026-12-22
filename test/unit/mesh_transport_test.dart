import 'dart:async';

import 'package:dtm_app/core/crypto/envelope_crypto.dart';
import 'package:dtm_app/core/crypto/keypair.dart';
import 'package:dtm_app/core/host/relay_share.dart';
import 'package:dtm_app/core/security_limits.dart';
import 'package:dtm_app/core/sync/envelope_processor.dart' show maxRelayHops;
import 'package:dtm_app/core/transport/mesh/mesh_transport.dart';
import 'package:dtm_app/core/transport/transport.dart';
import 'package:dtm_app/models/envelope.dart';
import 'package:dtm_app/models/peer.dart';
import 'package:flutter_mesh_network/flutter_mesh_network.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeMeshSession implements MeshSession {
  final _messages = StreamController<MeshMessage>.broadcast();
  final _nodes = StreamController<MeshNode>.broadcast();
  final List<String> sent = [];
  bool started = false;
  bool failSend = false;

  @override
  Stream<MeshMessage> get onMessage => _messages.stream;

  @override
  Stream<MeshNode> get onNodeChanged => _nodes.stream;

  @override
  Future<void> start({required String userId, required String userName}) async {
    started = true;
  }

  @override
  Future<void> stop() async {
    started = false;
  }

  @override
  Future<void> sendText(String message) async {
    if (failSend) throw StateError('mesh is down');
    sent.add(message);
  }

  void deliver(MeshMessage message) => _messages.add(message);

  void changeNode(MeshNode node) => _nodes.add(node);

  Future<void> dispose() async {
    await _messages.close();
    await _nodes.close();
  }
}

class CountingMeshSession extends FakeMeshSession
    implements MeshDeliveryCount {
  CountingMeshSession({this.delivered = 0});

  int delivered;
  int countCalls = 0;

  @override
  Future<int> sendTextWithCount(String message) async {
    countCalls++;
    if (failSend) throw StateError('mesh is down');
    sent.add(message);
    return delivered;
  }
}

class GatedMeshSession extends FakeMeshSession
    implements MeshBleScanGate {
  int pauses = 0;
  int resumes = 0;

  @override
  Future<void> pauseBleScan() async => pauses++;

  @override
  Future<void> resumeBleScan() async => resumes++;
}

class RecordingSink implements EnvelopeSink {
  final List<Envelope> envelopes = [];
  final List<int> hopCounts = [];

  @override
  Future<void> process(
    Envelope envelope, {
    required TransportSource source,
    required int hops,
  }) async {
    envelopes.add(envelope);
    hopCounts.add(hops);
  }
}

MeshMessage messageFor(
  String payload, {
  int hopCount = 0,
  String senderId = 'sender',
}) => MeshMessage(
  id: 'mesh-$payload',
  senderId: senderId,
  senderName: 'Sender',
  type: MessageType.text,
  priority: MessagePriority.normal,
  payload: payload,
  hopCount: hopCount,
  createdAt: DateTime.now(),
  expiresAt: DateTime.now().add(const Duration(hours: 1)),
);

void main() {
  late FakeMeshSession session;
  late MeshTransport transport;
  late RecordingSink sink;
  late Envelope envelope;

  setUp(() async {
    session = FakeMeshSession();
    transport = MeshTransport(session: session);
    sink = RecordingSink();
    transport.setEnvelopeSink(sink);
    final sender = await DtmKeyPair.generate();
    final recipient = await DtmKeyPair.generate();
    envelope = await createEnvelopeForPubKey(
      sender: sender,
      recipientX25519PubKeyHex: await recipient.x25519PublicKeyHex,
      plaintext: 'hello',
    );
  });

  tearDown(() async {
    await transport.dispose();
    await session.dispose();
  });

  Future<void> start() =>
      transport.start(myEdPubKey: 'ed', myXPubKey: 'x', displayName: 'Me');

  group('relay sharing', () {
    const ed =
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    final relays = [
      const SharedRelay(
        addr: 'wss://relay.example/ws',
        edPubKey: ed,
        lastOkMs: 1,
      ),
    ];
    late List<SharedRelay> received;
    late String from;

    Future<void> startSharing({bool enabled = true}) async {
      received = const <SharedRelay>[];
      transport.relayShareEnabled = () => enabled;
      transport.relayShareSource = () => relays;
      transport.onRelayList = (sender, list) {
        from = sender;
        received = list;
      };
      await start();
    }

    test('a new neighbour receives the shareable list once', () async {
      await startSharing();
      session.changeNode(
        MeshNode(id: 'node-1', name: 'N', lastSeen: DateTime.now()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(session.sent, hasLength(1));
      expect(session.sent.single, startsWith(meshRelayFramePrefix));

      session.changeNode(
        MeshNode(id: 'node-1', name: 'N', lastSeen: DateTime.now()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(session.sent, hasLength(1), reason: 'cooldown per neighbour');
    });

    test('our own echoed frame is ignored', () async {
      await startSharing();
      session.deliver(
        messageFor(
          encodeMeshRelayFrame(relays),
          hopCount: 0,
          senderId: 'x',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(received, isEmpty);
    });

    test('sharing off sends nothing', () async {
      await startSharing(enabled: false);
      session.changeNode(
        MeshNode(id: 'node-2', name: 'N', lastSeen: DateTime.now()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(session.sent, isEmpty);
    });

    test('a direct neighbour frame is accepted and never stored', () async {
      await startSharing();
      session.deliver(
        messageFor(encodeMeshRelayFrame(relays), hopCount: 0),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(received, hasLength(1));
      expect(from, 'sender');
      expect(
        sink.envelopes,
        isEmpty,
        reason: 'a control frame is not a message',
      );

      session.deliver(
        messageFor(encodeMeshRelayFrame(relays), hopCount: 2),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(received, hasLength(1), reason: 'forwarded frames are dropped');
    });
  });

  group('send', () {
    test('is a no-op before start', () async {
      expect(await transport.send(envelope), isNull);
      expect(session.sent, isEmpty);
    });

    test('wraps the envelope in the mesh payload once', () async {
      await start();
      expect(await transport.send(envelope), Channel.mesh);
      expect(session.sent, hasLength(1));
      expect(Envelope.decode(session.sent.single).id, envelope.id);

      expect(await transport.send(envelope), Channel.mesh);
      expect(session.sent, hasLength(1), reason: 'dedup by envelope id');
    });

    test('a failed send clears dedup so a retry can succeed', () async {
      await start();
      session.failSend = true;
      expect(await transport.send(envelope), isNull);

      session.failSend = false;
      expect(await transport.send(envelope), Channel.mesh);
      expect(session.sent, hasLength(1));
    });

    test('a direct-only slice is refused when the recipient is not in the mesh',
        () async {
      await start();
      expect(await transport.send(envelope, directOnly: true), isNull);
      expect(
        session.sent,
        isEmpty,
        reason: 'a slice broadcast to strangers cannot be delivered',
      );
    });

    test('a direct-only slice goes to a known recipient node', () async {
      await start();
      session.changeNode(
        MeshNode(
          id: envelope.recipientPubKey,
          name: 'Recipient',
          lastSeen: DateTime.now(),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(await transport.send(envelope, directOnly: true), Channel.mesh);
      expect(session.sent, hasLength(1));
    });
  });

  group('receive', () {
    test('forwards a valid frame with its hop count', () async {
      await start();
      session.deliver(messageFor(envelope.encode(), hopCount: 2));
      await Future<void>.delayed(Duration.zero);

      expect(sink.envelopes, hasLength(1));
      expect(sink.envelopes.single.id, envelope.id);
      expect(sink.hopCounts.single, 2);
    });

    test('drops frames beyond the hop ladder', () async {
      await start();
      session.deliver(
        messageFor(envelope.encode(), hopCount: maxRelayHops + 1),
      );
      await Future<void>.delayed(Duration.zero);
      expect(sink.envelopes, isEmpty);
    });

    test('drops oversized payloads before parsing', () async {
      await start();
      session.deliver(messageFor('x' * (maxFrameBytes + 1)));
      await Future<void>.delayed(Duration.zero);
      expect(sink.envelopes, isEmpty);
    });

    test('drops payloads that are not DTM envelopes', () async {
      await start();
      session.deliver(messageFor('{"hello":"mesh"}'));
      await Future<void>.delayed(Duration.zero);
      expect(sink.envelopes, isEmpty);
    });

    test('does not deliver a duplicate frame twice', () async {
      await start();
      session.deliver(messageFor(envelope.encode()));
      await Future<void>.delayed(Duration.zero);
      session.deliver(messageFor(envelope.encode()));
      await Future<void>.delayed(Duration.zero);
      expect(sink.envelopes, hasLength(1));
    });

    test('stops delivering after stop()', () async {
      await start();
      await transport.stop();
      session.deliver(messageFor(envelope.encode()));
      await Future<void>.delayed(Duration.zero);
      expect(sink.envelopes, isEmpty);
    });
  });

  group('node changes', () {
    late FakeMeshSession nodeSession;
    late MeshTransport nodeTransport;
    late List<DtmPeer> seen;

    Future<void> runWith(
      Future<bool> Function(String id)? isKnownPeer,
    ) async {
      nodeSession = FakeMeshSession();
      nodeTransport = MeshTransport(
        session: nodeSession,
        isKnownPeer: isKnownPeer,
      );
      nodeTransport.setEnvelopeSink(sink);
      seen = <DtmPeer>[];
      final sub = nodeTransport.peers.listen(seen.add);
      addTearDown(sub.cancel);
      await nodeTransport.start(
        myEdPubKey: 'ed',
        myXPubKey: 'x',
        displayName: 'Me',
      );
      nodeSession.changeNode(
        MeshNode(id: 'node-1', name: 'Nina', lastSeen: DateTime.now()),
      );
      await Future<void>.delayed(Duration.zero);
    }

    tearDown(() async {
      await nodeTransport.dispose();
      await nodeSession.dispose();
    });

    test('a node the peer book knows surfaces as a peer', () async {
      await runWith((id) async => id == 'node-1');

      expect(seen, hasLength(1));
      expect(seen.single.pubKey, 'node-1');
      expect(seen.single.displayName, 'Nina');
      expect(seen.single.online, isTrue);
      expect(nodeTransport.status.nodeCount, 1);
    });

    test('an unknown node id stays out of the peer book', () async {
      await runWith((id) async => false);

      expect(seen, isEmpty);
      expect(nodeTransport.status.nodeCount, 1,
          reason: 'the radio still heard the node');
    });

    test('visible devices include nodes unknown to the peer book', () async {
      await runWith((id) async => false);
      expect(seen, isEmpty);
      expect(nodeTransport.visibleDevices.map((n) => n.id), ['node-1']);
      expect(nodeTransport.visibleDevices.single.name, 'Nina');

      final newer = DateTime.now().add(const Duration(seconds: 1));
      nodeSession.changeNode(
        MeshNode(id: 'node-2', name: 'Boris', lastSeen: newer),
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        nodeTransport.visibleDevices.map((n) => n.id),
        ['node-2', 'node-1'],
      );
    });

    test('a failing peer lookup swallows the node instead of crashing',
        () async {
      await runWith((id) async => throw StateError('db closed'));

      expect(seen, isEmpty);
      expect(nodeTransport.status.nodeCount, 1);
    });

    test('without a filter every node surfaces, as before', () async {
      await runWith(null);

      expect(seen, hasLength(1));
      expect(seen.single.pubKey, 'node-1');
    });
  });

  group('BLE scan sharing', () {
    test('pauses and resumes a gated session', () async {
      final gated = GatedMeshSession();
      final gatedTransport = MeshTransport(session: gated);
      addTearDown(gatedTransport.dispose);
      addTearDown(gated.dispose);

      await gatedTransport.pauseBleScan();
      expect(gated.pauses, 1);
      await gatedTransport.resumeBleScan();
      expect(gated.resumes, 1);
    });

    test('a session without a gate is a no-op', () async {
      await transport.pauseBleScan();
      await transport.resumeBleScan();
    });
  });

  test('a mesh broadcast delivered to zero receivers is not accepted',
      () async {
    final counting = CountingMeshSession(delivered: 0);
    final mesh = MeshTransport(session: counting);
    addTearDown(mesh.dispose);
    addTearDown(counting.dispose);
    await mesh.start(
      myEdPubKey: 'ed',
      myXPubKey: 'x',
      displayName: 'Me',
    );

    final first = await mesh.send(envelope);
    expect(first, isNull);
    expect(counting.sent, hasLength(1));
    expect(await mesh.send(envelope), isNull,
        reason: 'a zero-delivery attempt must not poison the seen set');
    expect(counting.sent, hasLength(2));

    counting.delivered = 1;
    expect(await mesh.send(envelope), Channel.mesh);
    expect(counting.countCalls, 3);
  });

}

import 'dart:async';

import 'package:dtm_app/core/transport/mesh/mesh_transport.dart';
import 'package:dtm_app/core/transport/p2p/p2p_transport.dart';
import 'package:dtm_app/features/settings/mesh_devices_screen.dart';
import 'package:dtm_app/features/settings/p2p_devices_screen.dart';
import 'package:dtm_app/models/peer.dart';
import 'package:flutter_mesh_network/flutter_mesh_network.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_fixture.dart';

class _FakeMeshSession implements MeshSession {
  final _messages = StreamController<MeshMessage>.broadcast();
  final _nodes = StreamController<MeshNode>.broadcast();

  @override
  Stream<MeshMessage> get onMessage => _messages.stream;

  @override
  Stream<MeshNode> get onNodeChanged => _nodes.stream;

  @override
  Future<void> start({
    required String userId,
    required String userName,
  }) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> sendText(String message) async {}

  void emitNode(MeshNode node) => _nodes.add(node);

  Future<void> dispose() async {
    await _messages.close();
    await _nodes.close();
  }
}

void main() {
  testWidgets('Mesh devices lists visible nodes even without a contact',
      (tester) async {
    final f = await makeFixture();
    final session = _FakeMeshSession();
    final mesh = MeshTransport(session: session);
    addTearDown(mesh.dispose);
    addTearDown(session.dispose);
    mesh.setEnvelopeSink(f.processor);

    await tester.pumpWidget(
      wrap(MeshDevicesScreen(transport: mesh, messenger: f.controller)),
    );
    await tester.pump();
    expect(find.text('No devices visible yet.'), findsOneWidget);

    session.emitNode(
      MeshNode(
        id: 'mesh-node-1',
        name: 'Mesh Pal',
        lastSeen: DateTime.now(),
        signalStrength: -55,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('Mesh Pal'), findsOneWidget);
    expect(find.textContaining('online'), findsOneWidget);
    expect(find.text('-55 dBm'), findsOneWidget);
  });

  testWidgets('P2P devices lists known peers and follows online updates',
      (tester) async {
    final f = await makeFixture();
    final p2p = P2PTransport(ed25519SeedHex: 'a' * 64);
    const peerId = '12D3KooWABCDEFGHIJKLMNOPQRSTUVWXYZ1234567890';
    p2p.importPeer(
      DtmPeer(
        pubKey: f.peerX,
        displayName: 'P2P Pal',
        peerId: peerId,
        addrs: const ['/ip4/192.168.1.10/tcp/4010'],
        lastSeen: DateTime.now(),
        online: true,
      ),
    );

    await tester.pumpWidget(
      wrap(P2PDevicesScreen(transport: p2p, messenger: f.controller)),
    );
    await tester.pump();
    expect(find.text('P2P Pal'), findsOneWidget);
    expect(find.textContaining('online'), findsOneWidget);
    expect(find.textContaining('/ip4/192.168.1.10/tcp/4010'), findsOneWidget);

    p2p.importPeer(
      DtmPeer(
        pubKey: f.peerX,
        displayName: 'P2P Pal',
        peerId: peerId,
        addrs: const ['/ip4/192.168.1.10/tcp/4010'],
        lastSeen: DateTime.now(),
        online: false,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Offline'), findsOneWidget);
  });

  testWidgets('empty P2P devices screen shows the empty state', (tester) async {
    final f = await makeFixture();
    final p2p = P2PTransport(ed25519SeedHex: 'a' * 64);
    await tester.pumpWidget(
      wrap(P2PDevicesScreen(transport: p2p, messenger: f.controller)),
    );
    await tester.pump();
    expect(find.text('No devices visible yet.'), findsOneWidget);
  });
}

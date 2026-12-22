import 'dart:typed_data';

import 'package:dtm_app/core/transport/lora/lora_link.dart';
import 'package:dtm_app/core/transport/lora/meshtastic_proto.dart';
import 'package:dtm_app/core/transport/lora/meshtastic_tcp_link.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_meshtastic_node.dart';

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('condition was not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

MeshtasticTcpLink _link(int port) => MeshtasticTcpLink(
  host: '127.0.0.1',
  port: port,
  configTimeout: const Duration(seconds: 1),
  reconnectBase: const Duration(milliseconds: 20),
  reconnectMax: const Duration(milliseconds: 100),
);

void main() {
  test('connects, asks for config and becomes ready', () async {
    final node = await FakeMeshtasticNode.start(echo: true);
    addTearDown(node.close);
    final link = _link(node.port);
    addTearDown(link.dispose);

    await link.start();
    await _waitFor(() => link.state == LoraLinkState.ready);

    expect(link.myNodeNum, 1);
    expect(link.describe, '127.0.0.1:${node.port}');
    expect(node.connections, 1);
  });

  test('sends a PRIVATE_APP packet and receives one', () async {
    final node = await FakeMeshtasticNode.start(echo: true);
    addTearDown(node.close);
    final link = _link(node.port);
    addTearDown(link.dispose);
    await link.start();
    await _waitFor(() => link.state == LoraLinkState.ready);

    final inbound = link.inbound.first;
    await link.send(Uint8List.fromList(<int>[1, 2, 3]));
    await _waitFor(() => node.received.isNotEmpty);

    final sent = node.received.single;
    expect(sent.portnum, meshtasticPrivateAppPortnum);
    expect(sent.to, meshtasticBroadcastAddress);
    expect(sent.payload, <int>[1, 2, 3]);

    final packet = await inbound.timeout(const Duration(seconds: 2));
    expect(packet.from, 0x1000);
    expect(packet.payload, <int>[1, 2, 3]);
    expect(packet.hopLimit, 3);
  });

  test('ignores packets addressed to a foreign portnum', () async {
    final node = await FakeMeshtasticNode.start();
    addTearDown(node.close);
    final link = _link(node.port);
    addTearDown(link.dispose);
    await link.start();
    await _waitFor(() => link.state == LoraLinkState.ready);

    final received = <List<int>>[];
    final sub = link.inbound.listen((p) => received.add(p.payload));
    addTearDown(sub.cancel);

    node.sendPacket(
      portnum: 1, // TEXT_MESSAGE_APP, not Soty's PRIVATE_APP
      payload: Uint8List.fromList(<int>[1, 2, 3]),
    );
    node.sendPacket(
      portnum: meshtasticPrivateAppPortnum,
      payload: Uint8List.fromList(<int>[4, 5, 6]),
    );
    await _waitFor(() => received.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(received, <List<int>>[
      <int>[4, 5, 6],
    ]);
  });

  test('reports a device that never completes config', () async {
    final node = await FakeMeshtasticNode.start(echo: true);
    addTearDown(node.close);
    node.respondToConfig = false;
    final link = MeshtasticTcpLink(
      host: '127.0.0.1',
      port: node.port,
      configTimeout: const Duration(milliseconds: 200),
      reconnectBase: const Duration(seconds: 5),
      reconnectMax: const Duration(seconds: 5),
    );
    addTearDown(link.dispose);

    await link.start();
    await _waitFor(() => link.lastError != null);
    expect(link.state, LoraLinkState.disconnected);
    expect(link.lastError, contains('config_complete_id'));
  });

  test('reconnects after the device drops the connection', () async {
    final node = await FakeMeshtasticNode.start(echo: true);
    addTearDown(node.close);
    final link = _link(node.port);
    addTearDown(link.dispose);

    await link.start();
    await _waitFor(() => link.state == LoraLinkState.ready);
    expect(node.connections, 1);

    node.dropClients();
    await _waitFor(() => node.connections >= 2);
    await _waitFor(() => link.state == LoraLinkState.ready);
  });

  test('stop cancels the connection and the reconnect loop', () async {
    final node = await FakeMeshtasticNode.start(echo: true);
    addTearDown(node.close);
    final link = _link(node.port);

    await link.start();
    await _waitFor(() => link.state == LoraLinkState.ready);
    await link.dispose();
    expect(link.state, LoraLinkState.disconnected);

    final connections = node.connections;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(node.connections, connections);
  });
}

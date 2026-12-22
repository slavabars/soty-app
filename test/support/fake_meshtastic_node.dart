import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dtm_app/core/transport/lora/meshtastic_frame.dart';
import 'package:dtm_app/core/transport/lora/meshtastic_proto.dart';

/// Minimal Meshtastic Stream API server used by unit/integration tests and by
/// `tool/fake_meshtastic_node.dart`. It answers `want_config`, decodes
/// `ToRadio.packet` and forwards each PRIVATE_APP payload to the other clients
/// (or back to the sender when [echo] is true).
class FakeMeshtasticNode {
  FakeMeshtasticNode._(this._server) {
    _acceptSubscription = _server.listen(_accept);
  }

  final ServerSocket _server;
  late final StreamSubscription<Socket> _acceptSubscription;
  final _clients = <Socket>{};
  final _nodes = <Socket, int>{};
  final List<MeshtasticPacket> received = <MeshtasticPacket>[];
  int connections = 0;
  int _nextNode = 0x1000;
  bool respondToConfig = true;
  bool echo = false;

  int get port => _server.port;

  static Future<FakeMeshtasticNode> start({bool echo = false}) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    return FakeMeshtasticNode._(server)..echo = echo;
  }

  void _accept(Socket socket) {
    connections++;
    _clients.add(socket);
    _nodes[socket] = _nextNode++;
    final decoder = MeshtasticFrameDecoder(maxFrameBytes: 4096);
    socket.listen(
      (data) {
        for (final frame in decoder.add(data)) {
          final want = parseWantConfigId(frame);
          if (want != null) {
            if (!respondToConfig) continue;
            _send(socket, _fromRadioMyInfo(1));
            _send(socket, _fromRadioConfigComplete(want));
            continue;
          }
          final packet = parseToRadioPacket(frame);
          if (packet == null) continue;
          received.add(packet);
          for (final target in _clients) {
            if (target == socket && !echo) continue;
            _send(
              target,
              _fromRadioPacket(
                from: _nodes[socket] ?? 1,
                id: packet.id,
                portnum: packet.portnum,
                payload: packet.payload,
              ),
            );
          }
        }
      },
      onError: (_) {},
      onDone: () {
        _clients.remove(socket);
        _nodes.remove(socket);
      },
    );
  }

  void _send(Socket socket, Uint8List payload) {
    try {
      socket.add(encodeMeshtasticFrame(payload));
    } catch (_) {
      // The client's onDone handler removes it.
    }
  }

  /// Sends one FromRadio MeshPacket to every connected client, so a test can
  /// inject a packet with a foreign portnum or a hostile payload.
  void sendPacket({
    required int portnum,
    required Uint8List payload,
    int from = 0x1000,
    int id = 1,
  }) {
    final wire = _fromRadioPacket(
      from: from,
      id: id,
      portnum: portnum,
      payload: payload,
    );
    for (final client in _clients.toList()) {
      _send(client, wire);
    }
  }

  void dropClients() {
    for (final client in _clients.toList()) {
      client.destroy();
    }
    _clients.clear();
    _nodes.clear();
  }

  Future<void> close() async {
    dropClients();
    await _acceptSubscription.cancel();
    await _server.close();
  }
}

Uint8List _fromRadioMyInfo(int nodeNum) {
  return (ProtoWriter()..message(
    3,
    ProtoWriter()..uint32(1, nodeNum),
  )).takeBytes();
}

Uint8List _fromRadioConfigComplete(int id) {
  return (ProtoWriter()..uint32(7, id)).takeBytes();
}

Uint8List _fromRadioPacket({
  required int from,
  required int id,
  required int portnum,
  required Uint8List payload,
}) {
  final data = ProtoWriter()
    ..uint32(1, portnum)
    ..bytes(2, payload);
  final meshPacket = ProtoWriter()
    ..fixed32(1, from)
    ..fixed32(2, meshtasticBroadcastAddress)
    ..message(4, data)
    ..fixed32(6, id)
    ..uint32(9, 3);
  return (ProtoWriter()..message(2, meshPacket)).takeBytes();
}

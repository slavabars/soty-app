// Fake Meshtastic node for app development without a second radio.
//
// It speaks the Meshtastic Stream API over TCP, answers `want_config`, and
// forwards each PRIVATE_APP packet to every other connected client (or back to
// the sender with --echo). Two app instances can therefore exchange real
// fragments and envelopes over TCP while the production LoraTransport code
// runs unchanged.
//
//   dart run tool/fake_meshtastic_node.dart --port 14403
//   flutter run --dart-define=SOTY_LORA_HOST=10.0.2.2:14403
//
// This is a development tool, not shipped in the app. It never prints payload
// contents.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dtm_app/core/transport/lora/meshtastic_frame.dart';
import 'package:dtm_app/core/transport/lora/meshtastic_proto.dart';

Future<void> main(List<String> args) async {
  var port = 14403;
  var echo = false;
  var verbose = false;
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--port':
        port = int.parse(args[++i]);
      case '--echo':
        echo = true;
      case '--verbose':
        verbose = true;
      case '--help':
        stdout.writeln(
          'Usage: dart run tool/fake_meshtastic_node.dart '
          '[--port 14403] [--echo] [--verbose]',
        );
        return;
      default:
        stderr.writeln('unknown option: ${args[i]}');
        exitCode = 64;
        return;
    }
  }

  final server = await ServerSocket.bind(InternetAddress.anyIPv4, port);
  final clients = <Socket, int>{};
  var nextNode = 0x1000;
  stdout.writeln(
    'fake Meshtastic node on 0.0.0.0:${server.port} '
    '(echo=$echo, verbose=$verbose)',
  );

  server.listen((socket) {
    final node = nextNode++;
    clients[socket] = node;
    stdout.writeln('client ${socket.remoteAddress.address}:'
        '${socket.remotePort} -> node $node');
    final decoder = MeshtasticFrameDecoder(maxFrameBytes: 4096);
    socket.listen(
      (data) {
        for (final frame in decoder.add(data)) {
          final want = parseWantConfigId(frame);
          if (want != null) {
            _send(socket, _myInfo(node));
            _send(socket, _configComplete(want));
            if (verbose) stdout.writeln('node $node configured');
            continue;
          }
          final packet = parseToRadioPacket(frame);
          if (packet == null) continue;
          if (verbose) {
            stdout.writeln(
              'node $node sent ${packet.payload.length} bytes '
              '(port ${packet.portnum})',
            );
          }
          final targets = clients.entries
              .where((entry) => entry.key != socket || echo)
              .toList();
          for (final target in targets) {
            _send(
              target.key,
              _packetFrom(
                from: node,
                id: packet.id,
                portnum: packet.portnum,
                payload: packet.payload,
              ),
            );
          }
        }
      },
      onError: (Object error) {
        if (verbose) stderr.writeln('node $node error: $error');
      },
      onDone: () {
        clients.remove(socket);
        stdout.writeln('node $node disconnected');
      },
      cancelOnError: false,
    );
  });

  await ProcessSignal.sigint.watch().first;
  for (final socket in clients.keys.toList()) {
    socket.destroy();
  }
  await server.close();
}

void _send(Socket socket, Uint8List payload) {
  try {
    socket.add(encodeMeshtasticFrame(payload));
  } catch (_) {
    // A closed client is removed by its onDone handler.
  }
}

Uint8List _myInfo(int node) {
  return (ProtoWriter()..message(
    3,
    ProtoWriter()..uint32(1, node),
  )).takeBytes();
}

Uint8List _configComplete(int id) {
  return (ProtoWriter()..uint32(7, id)).takeBytes();
}

Uint8List _packetFrom({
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

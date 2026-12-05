// Live probe for the LoRa modem path: connect to a Meshtastic Stream API
// endpoint, wait for config, optionally send one PRIVATE_APP payload, and
// report what the link heard. Development tool; it never prints payload bytes.
//
//   dart run tool/lora_probe.dart 192.168.1.100:4403 --send 200
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dtm_app/core/transport/lora/lora_link.dart';
import 'package:dtm_app/core/transport/lora/meshtastic_tcp_link.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty || args.first == '--help') {
    stdout.writeln(
      'Usage: dart run tool/lora_probe.dart <host[:port]> [--send bytes]',
    );
    return;
  }

  final endpoint = args.first.split(':');
  final host = endpoint.first;
  final port = endpoint.length > 1 ? int.tryParse(endpoint[1]) : null;
  if (host.isEmpty || (endpoint.length > 1 && port == null)) {
    stderr.writeln('invalid endpoint: ${args.first}');
    exitCode = 64;
    return;
  }

  final link = MeshtasticTcpLink(host: host, port: port ?? 4403);
  final states = link.states.listen((state) => stdout.writeln('state: $state'));
  final inbound = link.inbound.listen(
    (packet) => stdout.writeln(
      'inbound PRIVATE_APP from=${packet.from} bytes=${packet.payload.length}',
    ),
  );

  await link.start();
  final deadline = DateTime.now().add(const Duration(seconds: 12));
  while (link.state != LoraLinkState.ready) {
    if (DateTime.now().isAfter(deadline)) {
      stderr.writeln('not ready: ${link.lastError}');
      await states.cancel();
      await inbound.cancel();
      await link.dispose();
      exitCode = 1;
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  stdout.writeln(
    'ready: ${link.describe} node=${link.myNodeNum} '
    'error=${link.lastError}',
  );

  if (args.length > 1 && args[1] == '--send') {
    final size = args.length > 2 ? int.tryParse(args[2]) : 200;
    if (size == null || size <= 0 || size > 233) {
      stderr.writeln('send size must be 1..233');
      exitCode = 64;
      return;
    }
    final payload = Uint8List(size)..fillRange(0, size, 0x41);
    await link.send(payload);
    stdout.writeln('sent $size bytes');
  }

  await Future<void>.delayed(const Duration(seconds: 3));
  await states.cancel();
  await inbound.cancel();
  await link.dispose();
}

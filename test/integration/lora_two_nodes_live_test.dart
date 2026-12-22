import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dtm_app/core/transport/lora/lora_link.dart';
import 'package:dtm_app/core/transport/lora/serial_link.dart';
import 'package:flutter_test/flutter_test.dart';

/// Live two-node radio test over USB serial: sends one PRIVATE_APP payload
/// from the first node and waits for it on the second. Without
/// `SOTY_TEST_TX_TTY` and `SOTY_TEST_RX_TTY` this test is a no-op.
///
/// Run with:
///   LIBSERIALPORT_PATH=<...>/libserialport.so \
///   SOTY_TEST_TX_TTY=/dev/ttyACM1 SOTY_TEST_RX_TTY=/dev/ttyACM0 \
///     flutter test test/integration/lora_two_nodes_live_test.dart
void main() {
  test('two real Meshtastic nodes exchange a 200-byte PRIVATE_APP', () async {
    final txPath = Platform.environment['SOTY_TEST_TX_TTY'];
    final rxPath = Platform.environment['SOTY_TEST_RX_TTY'];
    if (txPath == null || rxPath == null) return;
    final backend = LinuxSerialBackend();

    Future<MeshtasticSerialLink> connect(String path) async {
      final link = MeshtasticSerialLink(
        backend: backend,
        port: SerialPortInfo(name: path),
      );
      addTearDown(link.dispose);
      await link.start();
      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while (link.state != LoraLinkState.ready) {
        if (DateTime.now().isAfter(deadline)) {
          fail('$path not ready: ${link.lastError}');
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(link.myNodeNum, isNotNull, reason: '$path myNodeNum');
      return link;
    }

    final tx = await connect(txPath);
    final rx = await connect(rxPath);
    expect(tx.myNodeNum, isNot(rx.myNodeNum));
    final payload = Uint8List(200)..fillRange(0, 200, 0x41);
    final heard = Completer<void>();
    final sub = rx.inbound.listen((packet) {
      expect(packet.payload.length, payload.length);
      expect(packet.payload, payload);
      if (!heard.isCompleted) heard.complete();
    });
    addTearDown(sub.cancel);
    await tx.send(payload);
    await heard.future.timeout(const Duration(seconds: 20));
  }, timeout: const Timeout(Duration(seconds: 60)));
}

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dtm_app/core/transport/lora/lora_link.dart';
import 'package:dtm_app/core/transport/lora/serial_link.dart';
import 'package:flutter_test/flutter_test.dart';

/// Real Linux serial backend over a PTY. The PTY master is driven by
/// `tool`-side Python during the hardware run; without `SOTY_TEST_TTY` this
/// test is a no-op so ordinary CI does not need a serial device.
///
/// Run with:
///   LIBSERIALPORT_PATH=/tmp/libserialport.so SOTY_TEST_TTY=/dev/pts/N \
///     flutter test test/integration/lora_serial_linux_test.dart
void main() {
  test('Linux serial backend completes config and sends over a PTY', () async {
    final path = Platform.environment['SOTY_TEST_TTY'];
    if (path == null || path.isEmpty) return;

    final link = MeshtasticSerialLink(
      backend: LinuxSerialBackend(),
      port: SerialPortInfo(name: path),
    );
    addTearDown(link.dispose);

    await link.start();
    final deadline = DateTime.now().add(const Duration(seconds: 12));
    while (link.state != LoraLinkState.ready) {
      if (DateTime.now().isAfter(deadline)) {
        fail('serial link not ready: ${link.lastError}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }

    expect(link.myNodeNum, isNotNull);
    final payload = Uint8List(200)..fillRange(0, 200, 0x41);
    await link.send(payload);
  });
}

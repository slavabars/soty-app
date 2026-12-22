import 'dart:typed_data';

import 'package:dtm_app/core/crypto/hex.dart' show hexToBytes;
import 'package:dtm_app/core/transport/lora/meshtastic_discovery.dart';
import 'package:flutter_test/flutter_test.dart';

/// A captured `_meshtastic._tcp.local.` response from a Heltec V4: PTR, SRV,
/// TXT and A records, with a compression pointer in the A owner name.
const String _responseHex =
    '0000840000000003000000010b5f6d657368746173746963045f746370'
    '056c6f63616c00000c00010000119400230a4d6573687461737469630b'
    '5f6d657368746173746963045f746370056c6f63616c000a4d65736874'
    '6173746963c00c002100010000007800130000000011330a4d65736874'
    '6173746963c01d0a4d657368746173746963c00c0010000100001194'
    '002e1170696f5f656e763d68656c7465632d76340c69643d2139323534'
    '666633300e73686f72746e616d653d42415253c06e0001000100000078'
    '0004c0a80164';

void main() {
  test('parses a captured Heltec mDNS response', () {
    final endpoints = MeshtasticDiscovery.parseMdnsResponse(
      Uint8List.fromList(hexToBytes(_responseHex)),
    );
    expect(endpoints, hasLength(1));
    expect(endpoints.single.host, '192.168.1.100');
    expect(endpoints.single.port, 4403);
    expect(endpoints.single.authority, '192.168.1.100:4403');
  });

  test('ignores a response without the service records', () {
    expect(
      MeshtasticDiscovery.parseMdnsResponse(
        Uint8List.fromList(<int>[0, 0, 0x84, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
      ),
      isEmpty,
    );
  });

  test('rejects an answer count above the record cap', () {
    expect(
      () => MeshtasticDiscovery.parseMdnsResponse(
        Uint8List.fromList(
          <int>[0, 0, 0x84, 0, 0, 65, 0, 0, 0, 0, 0, 0],
        ),
      ),
      throwsFormatException,
    );
  });

  test('ignores a malformed datagram and keeps valid answers', () {
    final endpoints = <MeshtasticEndpoint>[];
    final seen = <String>{};
    // A compression pointer that points at itself must not loop or abort.
    MeshtasticDiscovery.addDatagram(
      Uint8List.fromList(
        <int>[0, 0, 0x84, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0xC0, 0x0C],
      ),
      endpoints,
      seen,
    );
    expect(endpoints, isEmpty);

    MeshtasticDiscovery.addDatagram(
      Uint8List.fromList(hexToBytes(_responseHex)),
      endpoints,
      seen,
    );
    expect(endpoints, hasLength(1));
    expect(endpoints.single.authority, '192.168.1.100:4403');
  });

  test('rejects a truncated record instead of reading past the buffer', () {
    expect(
      () => MeshtasticDiscovery.parseMdnsResponse(
        Uint8List.fromList(<int>[0, 0, 0x84, 0, 0, 1, 0, 0, 0, 0, 0, 0, 5]),
      ),
      throwsFormatException,
    );
  });
}

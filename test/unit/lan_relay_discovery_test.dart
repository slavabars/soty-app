import 'dart:convert';
import 'dart:typed_data';

import 'package:dtm_app/core/net/lan_relay_discovery.dart';
import 'package:dtm_app/core/net/mdns.dart';
import 'package:flutter_test/flutter_test.dart';

List<int> _name(String name) => [
  for (final label in name.split('.')) ...<int>[
    label.length,
    ...label.codeUnits,
  ],
  0,
];

List<int> _record(String name, int type, List<int> data, {int ttl = 120}) {
  final ttlBytes = [
    (ttl >> 24) & 0xFF,
    (ttl >> 16) & 0xFF,
    (ttl >> 8) & 0xFF,
    ttl & 0xFF,
  ];
  return [
    ..._name(name),
    type >> 8,
    type & 0xFF,
    0,
    1,
    ...ttlBytes,
    data.length >> 8,
    data.length & 0xFF,
    ...data,
  ];
}

List<int> _txt(List<String> entries) => [
  for (final entry in entries) ...[entry.length, ...utf8.encode(entry)],
];

Uint8List _response({
  String instance = 'Soty relay._soty._tcp.local',
  String host = 'soty-relay.local',
  String address = '192.168.1.1',
  int port = 3100,
  String? ed,
  String version = '1.7.23+41',
  String path = '/ws',
}) {
  final txt = <String>[if (ed != null) 'ed=$ed', 'v=$version', 'path=$path'];
  final records = [
    ..._record('_soty._tcp.local', 12, _name(instance)),
    ..._record(instance, 33, [
      0, 0, // priority
      0, 0, // weight
      port >> 8,
      port & 0xFF,
      ..._name(host),
    ]),
    ..._record(instance, 16, _txt(txt)),
    ..._record(host, 1, [
      for (final part in address.split('.')) int.parse(part),
    ]),
  ];
  return Uint8List.fromList([
    0, 0, 0x84, 0x00, // response, authoritative
    0, 0, // questions
    0, 4, // answers
    0, 0, 0, 0,
    ...records,
  ]);
}

void main() {
  const ed = 'fad55cc762eda3f6cbc9c6522030ce8ec29e87143c9c78f452038d24143a4e82';

  test('a relay with a pinned key becomes a candidate', () {
    final candidates = LanRelayDiscovery.parseResponse(_response(ed: ed));

    expect(candidates, hasLength(1));
    expect(candidates.single.addr, 'ws://192.168.1.1:3100/ws');
    expect(candidates.single.endpoint.edPubKey, ed);
    expect(candidates.single.version, '1.7.23+41');
  });

  test('a relay address comes from the A record, not from the instance', () {
    final candidates = LanRelayDiscovery.parseResponse(
      _response(ed: ed, address: '10.0.2.15', port: 4100, path: '/ws'),
    );

    expect(candidates.single.addr, 'ws://10.0.2.15:4100/ws');
  });

  test('a response without the Ed25519 pin is ignored', () {
    expect(LanRelayDiscovery.parseResponse(_response()), isEmpty);
  });

  test('a malformed pin is ignored', () {
    expect(LanRelayDiscovery.parseResponse(_response(ed: 'zz')), isEmpty);
  });

  test('a public plaintext address is refused', () {
    expect(
      LanRelayDiscovery.parseResponse(
        _response(ed: ed, address: '77.246.145.113'),
      ),
      isEmpty,
    );
  });

  test('a hostile service path falls back to the default route', () {
    final candidates = LanRelayDiscovery.parseResponse(
      _response(ed: ed, path: '/../etc'),
    );
    expect(candidates.single.addr, 'ws://192.168.1.1:3100/ws');
  });

  test('a truncated packet yields no candidates instead of throwing', () {
    final packet = _response(ed: ed).sublist(0, 30);
    expect(
      LanRelayDiscovery.parseResponse(Uint8List.fromList(packet)),
      isEmpty,
    );
  });

  test('a relay advertisement round-trips through the parser', () {
    const instance = 'Soty relay._soty._tcp.local';
    final answer = mdnsAnswer([
      MdnsAnswerRecord(
        name: '_soty._tcp.local',
        type: 12,
        data: dnsName(instance),
      ),
      MdnsAnswerRecord(
        name: instance,
        type: 33,
        data: [0, 0, 0, 0, 12, 28, ...dnsName('soty-relay.local')],
      ),
      MdnsAnswerRecord(
        name: instance,
        type: 16,
        data: _txt(['ed=$ed', 'v=1.7.23+41', 'path=/ws']),
      ),
      const MdnsAnswerRecord(
        name: 'soty-relay.local',
        type: 1,
        data: [192, 168, 1, 1],
      ),
    ]);

    final candidates = LanRelayDiscovery.parseResponse(answer);

    expect(candidates.single.addr, 'ws://192.168.1.1:3100/ws');
    expect(candidates.single.endpoint.edPubKey, ed);
  });

  test('a query is recognised and a response is not', () {
    final query = mdnsQuery('_soty._tcp.local');
    expect(mdnsQueriesService(query, '_soty._tcp.local'), isTrue);
    expect(mdnsQueriesService(query, '_meshtastic._tcp.local'), isFalse);
    expect(mdnsQueriesService(_response(ed: ed), '_soty._tcp.local'), isFalse);
    expect(
      mdnsQueriesService(Uint8List.fromList([0, 0]), '_soty._tcp.local'),
      isFalse,
    );
  });
}

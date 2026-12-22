import 'dart:async';
import 'dart:typed_data';

import 'package:dtm_app/core/transport/lora/lora_link.dart';
import 'package:dtm_app/core/transport/lora/meshtastic_frame.dart';
import 'package:dtm_app/core/transport/lora/meshtastic_proto.dart';
import 'package:dtm_app/core/transport/lora/serial_link.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeSerialConnection implements SerialConnection {
  final _input = StreamController<Uint8List>.broadcast();
  final List<Uint8List> sent = <Uint8List>[];
  bool opened = false;
  bool closed = false;

  @override
  Stream<Uint8List> get input => _input.stream;

  @override
  Future<void> open() async => opened = true;

  @override
  Future<void> write(Uint8List bytes) async => sent.add(bytes);

  @override
  Future<void> close() async {
    closed = true;
    if (!_input.isClosed) await _input.close();
  }

  void receive(Uint8List bytes) {
    if (!_input.isClosed) _input.add(bytes);
  }

  @override
  String get describe => '/dev/ttyTEST (Heltec V4)';
}

class FakeSerialBackend implements SerialBackend {
  final List<FakeSerialConnection> connections = <FakeSerialConnection>[];
  List<SerialPortInfo> ports = <SerialPortInfo>[
    const SerialPortInfo(
      name: '/dev/ttyTEST',
      description: 'Heltec V4',
      vendorId: 0x303A,
      productId: 0x1001,
    ),
  ];
  bool denyPermission = false;

  @override
  Future<List<SerialPortInfo>> listPorts() async => ports;

  @override
  Future<SerialConnection> open(
    SerialPortInfo port, {
    int baud = 115200,
  }) async {
    if (denyPermission) {
      throw const LoraLinkException('USB permission denied');
    }
    final connection = FakeSerialConnection();
    connections.add(connection);
    return connection;
  }
}

Uint8List _frame(List<int> payload) =>
    encodeMeshtasticFrame(Uint8List.fromList(payload));

Uint8List _payloadOf(Uint8List wire) =>
    MeshtasticFrameDecoder().add(wire).single;

Uint8List _myInfo(int node) =>
    (ProtoWriter()..message(3, ProtoWriter()..uint32(1, node))).takeBytes();

Uint8List _configComplete(int id) =>
    (ProtoWriter()..uint32(7, id)).takeBytes();

Uint8List _privateAppPacket(int from, Uint8List payload) {
  final data = ProtoWriter()
    ..uint32(1, meshtasticPrivateAppPortnum)
    ..bytes(2, payload);
  final mesh = ProtoWriter()
    ..fixed32(1, from)
    ..fixed32(2, meshtasticBroadcastAddress)
    ..message(4, data)
    ..fixed32(6, 7)
    ..uint32(9, 3);
  return (ProtoWriter()..message(2, mesh)).takeBytes();
}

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

MeshtasticSerialLink _link(FakeSerialBackend backend) => MeshtasticSerialLink(
  backend: backend,
  reconnectBase: const Duration(milliseconds: 20),
  reconnectMax: const Duration(milliseconds: 100),
);

void main() {
  test('recognizes the Heltec V3/V4 USB bridges', () {
    expect(
      const SerialPortInfo(name: 'a', vendorId: 0x303A, productId: 0x1001)
          .looksLikeMeshtastic,
      isTrue,
    );
    expect(
      const SerialPortInfo(name: 'b', vendorId: 0x10C4, productId: 0xEA60)
          .looksLikeMeshtastic,
      isTrue,
    );
    expect(
      const SerialPortInfo(name: 'c', vendorId: 0x1A86, productId: 0x7523)
          .looksLikeMeshtastic,
      isTrue,
    );
    expect(
      const SerialPortInfo(name: 'd', vendorId: 0x1234, productId: 0x0001)
          .looksLikeMeshtastic,
      isFalse,
    );
  });

  test('finds a Heltec by VID, completes config and sends a packet', () async {
    final backend = FakeSerialBackend();
    final link = _link(backend);
    addTearDown(link.dispose);

    await link.start();
    await _waitFor(() => backend.connections.isNotEmpty);
    final connection = backend.connections.single;
    await _waitFor(() => connection.sent.isNotEmpty);
    expect(connection.opened, isTrue);
    expect(link.describe, contains('ttyTEST'));

    final want = parseWantConfigId(_payloadOf(connection.sent.single));
    expect(want, isNotNull);
    connection.receive(_frame(_myInfo(0x1002)));
    connection.receive(_frame(_configComplete(want!)));
    await _waitFor(() => link.state == LoraLinkState.ready);
    expect(link.myNodeNum, 0x1002);

    final payload = Uint8List.fromList(<int>[1, 2, 3]);
    await link.send(payload);
    final sent = parseToRadioPacket(_payloadOf(connection.sent.last));
    expect(sent, isNotNull);
    expect(sent!.payload, payload);
    expect(sent.portnum, meshtasticPrivateAppPortnum);
  });

  test('skips serial console text and emits PRIVATE_APP packets', () async {
    final backend = FakeSerialBackend();
    final link = _link(backend);
    addTearDown(link.dispose);

    await link.start();
    await _waitFor(() => backend.connections.isNotEmpty);
    final connection = backend.connections.single;
    await _waitFor(() => connection.sent.isNotEmpty);
    final want = parseWantConfigId(_payloadOf(connection.sent.single))!;
    connection.receive(_frame(_configComplete(want)));
    await _waitFor(() => link.state == LoraLinkState.ready);

    final inbound = link.inbound.first;
    connection.receive(
      Uint8List.fromList(
        <int>[...'\x1b[32mINFO\x1b[0m log\r\n'.codeUnits],
      ),
    );
    connection.receive(
      _frame(_privateAppPacket(99, Uint8List.fromList(<int>[9, 8, 7]))),
    );
    final packet = await inbound.timeout(const Duration(seconds: 2));
    expect(packet.from, 99);
    expect(packet.payload, <int>[9, 8, 7]);
  });

  test('ignores a malformed serial frame and keeps emitting packets', () async {
    final backend = FakeSerialBackend();
    final link = _link(backend);
    addTearDown(link.dispose);

    await link.start();
    await _waitFor(() => backend.connections.isNotEmpty);
    final connection = backend.connections.single;
    await _waitFor(() => connection.sent.isNotEmpty);
    final want = parseWantConfigId(_payloadOf(connection.sent.single))!;
    connection.receive(_frame(_configComplete(want)));
    await _waitFor(() => link.state == LoraLinkState.ready);

    final inbound = link.inbound.first;
    // A valid framing header around a truncated protobuf field must be
    // dropped without tearing down the link.
    connection.receive(_frame(<int>[0x12, 0x05, 0x01, 0x02]));
    connection.receive(
      _frame(_privateAppPacket(77, Uint8List.fromList(<int>[6, 5, 4]))),
    );
    final packet = await inbound.timeout(const Duration(seconds: 2));
    expect(packet.from, 77);
    expect(packet.payload, <int>[6, 5, 4]);
    expect(link.state, LoraLinkState.ready);
  });

  test('reports a missing port without crashing', () async {
    final backend = FakeSerialBackend()..ports = <SerialPortInfo>[];
    final link = _link(backend);
    addTearDown(link.dispose);

    await link.start();
    await _waitFor(() => link.lastError != null);
    expect(link.state, LoraLinkState.disconnected);
    expect(link.lastError, contains('no Heltec'));
  });

  test('a denied Android USB permission is a readable error', () async {
    final backend = FakeSerialBackend()..denyPermission = true;
    final link = _link(backend);
    addTearDown(link.dispose);

    await link.start();
    await _waitFor(() => link.lastError != null);
    expect(link.state, LoraLinkState.disconnected);
    expect(link.lastError, contains('permission'));
  });

  test('reconnects to a replugged serial device', () async {
    final backend = FakeSerialBackend();
    final link = _link(backend);
    addTearDown(link.dispose);

    await link.start();
    await _waitFor(() => backend.connections.isNotEmpty);
    final first = backend.connections.single;
    await _waitFor(() => first.sent.isNotEmpty);
    final want = parseWantConfigId(_payloadOf(first.sent.single))!;
    first.receive(_frame(_configComplete(want)));
    await _waitFor(() => link.state == LoraLinkState.ready);

    await first.close();
    await _waitFor(() => backend.connections.length >= 2);
    final second = backend.connections.last;
    await _waitFor(() => second.sent.isNotEmpty);
    final nextWant = parseWantConfigId(_payloadOf(second.sent.single))!;
    second.receive(_frame(_configComplete(nextWant)));
    await _waitFor(() => link.state == LoraLinkState.ready);
  });
}

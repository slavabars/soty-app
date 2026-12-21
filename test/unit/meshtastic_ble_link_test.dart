import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:dtm_app/core/security_limits.dart';
import 'package:dtm_app/core/transport/lora/lora_link.dart';
import 'package:dtm_app/core/transport/lora/meshtastic_ble_link.dart';
import 'package:dtm_app/core/transport/lora/meshtastic_proto.dart';
import 'package:flutter_test/flutter_test.dart';

const device = BleDeviceInfo(id: 'AA:BB:CC:DD:EE:FF', name: 'Meshtastic_1234');

class FakeBleConnection implements BleConnection {
  final fromNumController = StreamController<void>.broadcast();
  final reads = Queue<Uint8List>();
  final writes = <Uint8List>[];
  bool disconnected = false;

  @override
  Stream<void> get fromNum => fromNumController.stream;

  @override
  Future<Uint8List> readFromRadio() async =>
      reads.isEmpty ? Uint8List(0) : reads.removeFirst();

  @override
  Future<void> writeToRadio(Uint8List bytes) async {
    writes.add(Uint8List.fromList(bytes));
  }

  @override
  Future<void> setMtu(int mtu) async {}

  @override
  String get describe => 'fake';

  @override
  Future<void> disconnect() async {
    disconnected = true;
    if (!fromNumController.isClosed) await fromNumController.close();
  }
}

class FakeBleBackend implements BleBackend {
  FakeBleBackend(this.connection);

  final FakeBleConnection connection;
  int connects = 0;

  @override
  Future<BleConnection> connect(
    BleDeviceInfo device, {
    Duration timeout = Duration.zero,
  }) async {
    connects++;
    return connection;
  }

  @override
  Future<List<BleDeviceInfo>> scan({Duration timeout = Duration.zero}) async =>
      const [device];
}

Uint8List fromRadioConfig(int id) =>
    (ProtoWriter()..uint32(7, id)).takeBytes();

Uint8List fromRadioMyInfo(int node) => (ProtoWriter()
      ..message(3, ProtoWriter()..uint32(1, node)))
    .takeBytes();

Uint8List fromRadioPrivateApp({
  int from = 1,
  int to = 0xFFFFFFFF,
  int id = 7,
  List<int> payload = const [1, 2, 3],
}) {
  final data = ProtoWriter()
    ..uint32(1, meshtasticPrivateAppPortnum)
    ..bytes(2, Uint8List.fromList(payload));
  final mesh = ProtoWriter()
    ..fixed32(1, from)
    ..fixed32(2, to)
    ..fixed32(6, id)
    ..message(4, data);
  return (ProtoWriter()..message(2, mesh)).takeBytes();
}

void main() {
  late FakeBleConnection connection;
  late FakeBleBackend backend;
  late MeshtasticBleLink link;

  setUp(() {
    connection = FakeBleConnection();
    backend = FakeBleBackend(connection);
    link = MeshtasticBleLink(
      device: device,
      backend: backend,
      configTimeout: const Duration(milliseconds: 200),
      reconnectBase: const Duration(milliseconds: 10),
      reconnectMax: const Duration(milliseconds: 10),
    );
  });

  tearDown(() async {
    await link.dispose();
    if (!connection.fromNumController.isClosed) {
      await connection.fromNumController.close();
    }
  });

  test('start writes want_config and becomes ready on config_complete',
      () async {
    final ready = link.states.firstWhere((s) => s == LoraLinkState.ready);
    await link.start();
    await _until(() => connection.writes.isNotEmpty);
    final configId = parseWantConfigId(connection.writes.first);
    expect(configId, isNotNull);
    expect(
      MeshtasticFromRadio.parse(connection.writes.first).packet,
      isNull,
      reason: 'a want_config message carries no packet',
    );

    connection.reads
      ..add(fromRadioMyInfo(0x1234))
      ..add(fromRadioConfig(configId!));
    connection.fromNumController.add(null);
    await ready.timeout(const Duration(seconds: 1));
    expect(link.isReady, isTrue);
    expect(link.myNodeNum, 0x1234);
  });

  test('config handshake polls FROMRADIO while FROMNUM is gated', () async {
    final ready = link.states.firstWhere((s) => s == LoraLinkState.ready);
    await link.start();
    await _until(() => connection.writes.isNotEmpty);
    final configId = parseWantConfigId(connection.writes.first)!;
    connection.reads
      ..add(fromRadioMyInfo(0x1234))
      ..add(fromRadioConfig(configId));
    // No fromNumController.add: firmware stays silent until STATE_SEND_PACKETS.
    await ready.timeout(const Duration(seconds: 1));
    expect(link.isReady, isTrue);
    expect(link.myNodeNum, 0x1234);
  });

  test('the largest fragment fits one acknowledged BLE write', () {
    final fragment = Uint8List(
      loraFragmentHeaderBytes + loraMaxFragmentPayload,
    );
    final wire = encodePrivateApp(packetId: 1, payload: fragment);
    expect(wire.length, lessThanOrEqualTo(247 - 3));
  });

  test('an inbound PRIVATE_APP reaches the envelope sink', () async {
    await _startReady(connection, link);
    final packets = <LoraPacket>[];
    final sub = link.inbound.listen(packets.add);
    addTearDown(sub.cancel);

    connection.reads.add(fromRadioPrivateApp(payload: [9, 8, 7]));
    connection.fromNumController.add(null);
    await _until(() => packets.isNotEmpty);
    expect(packets.single.payload, [9, 8, 7]);
  });

  test('send writes one ToRadio packet with the payload', () async {
    await _startReady(connection, link);
    final before = connection.writes.length;
    await link.send(Uint8List.fromList([4, 5, 6]));
    expect(connection.writes, hasLength(before + 1));
    final packet = parseToRadioPacket(connection.writes.last);
    expect(packet, isNotNull);
    expect(packet!.portnum, meshtasticPrivateAppPortnum);
    expect(packet.payload, [4, 5, 6]);
  });

  test('a malformed BLE message is dropped, the link stays ready', () async {
    await _startReady(connection, link);
    connection.reads.add(Uint8List.fromList([0xFF, 0xFF, 0xFF]));
    connection.fromNumController.add(null);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(link.isReady, isTrue);
  });

  test('a disconnect schedules a reconnect', () async {
    await _startReady(connection, link);
    expect(backend.connects, 1);
    await connection.fromNumController.close();
    await _until(() => backend.connects >= 2);
    expect(link.isReady, isFalse);
  });

  test('stop disconnects the peripheral', () async {
    await _startReady(connection, link);
    await link.stop();
    expect(connection.disconnected, isTrue);
    expect(link.state, LoraLinkState.disconnected);
  });
}

Future<void> _startReady(
  FakeBleConnection connection,
  MeshtasticBleLink link,
) async {
  await link.start();
  await _until(() => connection.writes.isNotEmpty);
  final configId = parseWantConfigId(connection.writes.first)!;
  connection.reads.add(fromRadioConfig(configId));
  connection.fromNumController.add(null);
  await _until(() => link.isReady);
}

Future<void> _until(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 1));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('condition not met in time');
    }
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

import 'dart:typed_data';

import 'package:dtm_app/core/transport/lora/meshtastic_frame.dart';
import 'package:dtm_app/core/transport/lora/meshtastic_proto.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _frame(List<int> payload) =>
    Uint8List.fromList(<int>[0x94, 0xC3, 0, payload.length, ...payload]);

void main() {
  group('MeshtasticFrameDecoder', () {
    test('skips console text before and between frames', () {
      final decoder = MeshtasticFrameDecoder(maxFrameBytes: 64);
      final input = <int>[
        ...'\x1b[32mINFO\x1b[0m hello\r\n'.codeUnits,
        ..._frame(<int>[1, 2, 3]),
        ...'DEBUG | packet sent\r\n'.codeUnits,
        ..._frame(<int>[4, 5]),
      ];
      final frames = decoder.add(input);
      expect(frames, hasLength(2));
      expect(frames[0], <int>[1, 2, 3]);
      expect(frames[1], <int>[4, 5]);
    });

    test('reassembles a frame split across chunks', () {
      final decoder = MeshtasticFrameDecoder(maxFrameBytes: 64);
      final wire = _frame(<int>[9, 8, 7, 6]);
      final frames = <Uint8List>[];
      for (final byte in wire) {
        frames.addAll(decoder.add(<int>[byte]));
      }
      expect(frames, hasLength(1));
      expect(frames.single, <int>[9, 8, 7, 6]);
    });

    test('drops a frame with an impossible length and keeps scanning', () {
      final decoder = MeshtasticFrameDecoder(maxFrameBytes: 32);
      final frames = decoder.add(<int>[
        0x94, 0xC3, 0xFF, 0xFF,
        ...'no marker here'.codeUnits,
        ..._frame(<int>[7]),
      ]);
      expect(frames, hasLength(1));
      expect(frames.single, <int>[7]);
    });

    test('drops a zero-length frame and keeps scanning', () {
      final decoder = MeshtasticFrameDecoder(maxFrameBytes: 32);
      final frames = decoder.add(<int>[
        0x94, 0xC3, 0, 0,
        ..._frame(<int>[1]),
      ]);
      expect(frames, hasLength(1));
      expect(frames.single, <int>[1]);
    });

    test('resynchronises after a split marker and an oversize header', () {
      final decoder = MeshtasticFrameDecoder(maxFrameBytes: 32);
      expect(decoder.add(<int>[0x94]), isEmpty);
      expect(decoder.add(<int>[0xC3, 0, 2, 1, 2]), <Uint8List>[
        Uint8List.fromList(<int>[1, 2]),
      ]);

      final frames = decoder.add(<int>[
        0x94, 0xC3, 0xFF, 0xFF,
        ...'junk'.codeUnits,
        0x94, 0xC3, 0, 1, 9,
      ]);
      expect(frames, hasLength(1));
      expect(frames.single, <int>[9]);
    });

    test('round-trips a frame through the encoder', () {
      final encoder = <int>[0x94, 0xC3];
      final wire = encodeMeshtasticFrame(Uint8List.fromList(<int>[1, 2, 3]));
      expect(wire, <int>[...encoder, 0, 3, 1, 2, 3]);
      final decoder = MeshtasticFrameDecoder(maxFrameBytes: 32);
      expect(decoder.add(wire).single, <int>[1, 2, 3]);
    });
  });

  group('Meshtastic protobuf', () {
    test('encodes and parses one PRIVATE_APP ToRadio packet', () {
      final payload = Uint8List.fromList(<int>[1, 2, 3, 4]);
      final wire = encodePrivateApp(packetId: 42, payload: payload);
      final packet = parseToRadioPacket(wire);
      expect(packet, isNotNull);
      expect(packet!.to, meshtasticBroadcastAddress);
      expect(packet.id, 42);
      expect(packet.portnum, meshtasticPrivateAppPortnum);
      expect(packet.payload, payload);
      expect(packet.hopLimit, 3);
    });

    test('encodes and parses want_config_id', () {
      expect(parseWantConfigId(encodeWantConfig(4242)), 4242);
    });

    test('matches the reference Meshtastic wire layout', () {
      // Reference fields from firmware 2.7.x: `from`/`to`/`id` are fixed32,
      // `channel`/`hop_limit` are varints. The explicit zero channel is
      // semantically identical to the reference encoder, which omits it.
      final wire = encodePrivateApp(
        packetId: 123,
        payload: Uint8List.fromList(<int>[1, 2, 3]),
      );
      expect(
        wire,
        <int>[
          0x0a, 0x18, 0x15, 0xff, 0xff, 0xff, 0xff, 0x18, 0x00, 0x22, 0x08,
          0x08, 0x80, 0x02, 0x12, 0x03, 0x01, 0x02, 0x03, 0x35, 0x7b, 0x00,
          0x00, 0x00, 0x48, 0x03,
        ],
      );
    });

    test('parses my_info and config_complete_id from FromRadio', () {
      final myInfo = ProtoWriter()..uint32(1, 1234);
      final fromRadio = ProtoWriter()
        ..message(3, myInfo)
        ..uint32(7, 777);
      final parsed = MeshtasticFromRadio.parse(fromRadio.takeBytes());
      expect(parsed.myNodeNum, 1234);
      expect(parsed.configCompleteId, 777);
    });

    test('parses a PRIVATE_APP packet from FromRadio', () {
      final data = ProtoWriter()
        ..uint32(1, meshtasticPrivateAppPortnum)
        ..bytes(2, Uint8List.fromList(<int>[9, 8, 7]));
      final meshPacket = ProtoWriter()
        ..fixed32(1, 55)
        ..fixed32(2, meshtasticBroadcastAddress)
        ..message(4, data)
        ..fixed32(6, 66)
        ..uint32(9, 2);
      final fromRadio = ProtoWriter()..message(2, meshPacket);

      final parsed = MeshtasticFromRadio.parse(fromRadio.takeBytes());
      expect(parsed.packet, isNotNull);
      expect(parsed.packet!.from, 55);
      expect(parsed.packet!.to, meshtasticBroadcastAddress);
      expect(parsed.packet!.id, 66);
      expect(parsed.packet!.portnum, meshtasticPrivateAppPortnum);
      expect(parsed.packet!.payload, <int>[9, 8, 7]);
      expect(parsed.packet!.hopLimit, 2);
    });

    test('skips unknown fields', () {
      final fromRadio = ProtoWriter()
        ..uint32(99, 123)
        ..message(3, ProtoWriter()..uint32(1, 7))
        ..uint32(7, 8);
      final parsed = MeshtasticFromRadio.parse(fromRadio.takeBytes());
      expect(parsed.myNodeNum, 7);
      expect(parsed.configCompleteId, 8);
    });

    test('rejects an out-of-range hop limit', () {
      final data = ProtoWriter()
        ..uint32(1, meshtasticPrivateAppPortnum)
        ..bytes(2, <int>[1]);
      final mesh = ProtoWriter()
        ..fixed32(1, 1)
        ..fixed32(2, meshtasticBroadcastAddress)
        ..message(4, data)
        ..fixed32(6, 1)
        ..uint32(9, 300);
      final raw = (ProtoWriter()..message(2, mesh)).takeBytes();
      expect(
        () => MeshtasticFromRadio.parse(raw),
        throwsFormatException,
      );
    });

    test('rejects a truncated length-delimited field', () {
      final truncated = Uint8List.fromList(<int>[0x12, 0x05, 0x01]);
      expect(
        () => MeshtasticFromRadio.parse(truncated),
        throwsFormatException,
      );
    });

    test('rejects an out-of-range uint32', () {
      expect(
        () => ProtoWriter()..uint32(1, 0x100000000),
        throwsArgumentError,
      );
    });
  });
}

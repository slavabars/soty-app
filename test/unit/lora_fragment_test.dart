import 'dart:typed_data';

import 'package:dtm_app/core/security_limits.dart';
import 'package:dtm_app/core/transport/lora/lora_fragment.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('LoraFragment', () {
    test('splits and reassembles a multi-fragment envelope', () {
      final envelope = Uint8List.fromList(
        List<int>.generate(600, (i) => i & 0xFF),
      );
      final fragments = LoraFragment.split(envelope, 0x01020304);
      expect(fragments, hasLength(3));
      expect(
        fragments.first.length,
        loraFragmentHeaderBytes + loraMaxFragmentPayload,
      );
      expect(fragments.last.length, lessThanOrEqualTo(
        loraFragmentHeaderBytes + loraMaxFragmentPayload,
      ));

      final assembly = LoraAssembly(
        total: LoraFragment.parse(fragments.first).total,
        startedAt: DateTime.now(),
      );
      var complete = false;
      for (final raw in fragments) {
        complete = assembly.add(LoraFragment.parse(raw));
      }
      expect(complete, isTrue);
      expect(assembly.assemble(), envelope);
    });

    test('one fragment is enough for a short envelope', () {
      final envelope = Uint8List.fromList(<int>[1, 2, 3]);
      final fragments = LoraFragment.split(envelope, 7);
      expect(fragments, hasLength(1));
      final parsed = LoraFragment.parse(fragments.single);
      expect(parsed.index, 0);
      expect(parsed.total, 1);
      expect(parsed.messageId, 7);
      expect(parsed.payload, envelope);
    });

    test('refuses an envelope that exceeds the fragment ceiling', () {
      final tooLong = Uint8List(
        maxLoraFragments * loraMaxFragmentPayload + 1,
      );
      expect(
        () => LoraFragment.split(tooLong, 1),
        throwsArgumentError,
      );
    });

    test('rejects a wrong magic, version, flags and message id', () {
      final raw = LoraFragment.split(Uint8List.fromList(<int>[1]), 1).single;
      for (final index in <int>[0, 1, 2]) {
        final bad = Uint8List.fromList(raw);
        bad[index] = 0;
        expect(() => LoraFragment.parse(bad), throwsFormatException);
      }
      final badFlags = Uint8List.fromList(raw);
      badFlags[3] = 1;
      expect(() => LoraFragment.parse(badFlags), throwsFormatException);
      final zeroId = Uint8List.fromList(raw);
      for (var i = 4; i < 8; i++) {
        zeroId[i] = 0;
      }
      expect(() => LoraFragment.parse(zeroId), throwsFormatException);
    });

    test('rejects an index outside the declared total', () {
      final raw = LoraFragment.split(Uint8List.fromList(<int>[1, 2]), 1).single;
      raw[8] = 2;
      raw[9] = 1;
      expect(() => LoraFragment.parse(raw), throwsFormatException);
    });

    test('rejects a total above the fragment ceiling', () {
      final raw = LoraFragment.split(Uint8List.fromList(<int>[1, 2]), 1).single;
      raw[9] = maxLoraFragments + 1;
      expect(() => LoraFragment.parse(raw), throwsFormatException);
    });

    test('rejects an empty fragment payload', () {
      final raw = Uint8List(loraFragmentHeaderBytes);
      raw[0] = LoraFragment.magic0;
      raw[1] = LoraFragment.magic1;
      raw[2] = LoraFragment.version;
      raw[4] = 1;
      raw[9] = 1;
      expect(() => LoraFragment.parse(raw), throwsFormatException);
    });

    test('rejects a fragment payload above the fragment ceiling', () {
      final raw = Uint8List(
        loraFragmentHeaderBytes + loraMaxFragmentPayload + 1,
      );
      raw[0] = LoraFragment.magic0;
      raw[1] = LoraFragment.magic1;
      raw[2] = LoraFragment.version;
      raw[4] = 1;
      raw[9] = 1;
      expect(() => LoraFragment.parse(raw), throwsFormatException);
    });

    test('accepts a byte-identical duplicate and rejects a conflict', () {
      final fragments = LoraFragment.split(
        Uint8List.fromList(List<int>.generate(300, (i) => i)),
        5,
      );
      final assembly = LoraAssembly(
        total: fragments.length,
        startedAt: DateTime.now(),
      );
      final first = LoraFragment.parse(fragments.first);
      expect(assembly.add(first), isFalse);
      expect(assembly.add(first), isFalse, reason: 'identical duplicate');

      final conflicting = LoraFragment(
        messageId: first.messageId,
        index: first.index,
        total: first.total,
        payload: Uint8List.fromList(<int>[0]),
      );
      expect(() => assembly.add(conflicting), throwsFormatException);
    });

    test('rejects a total change mid-assembly', () {
      final fragments = LoraFragment.split(
        Uint8List.fromList(List<int>.generate(300, (i) => i)),
        6,
      );
      final assembly = LoraAssembly(
        total: fragments.length,
        startedAt: DateTime.now(),
      );
      final first = LoraFragment.parse(fragments.first);
      assembly.add(first);
      final changed = LoraFragment(
        messageId: first.messageId,
        index: first.index,
        total: first.total + 1,
        payload: first.payload,
      );
      expect(() => assembly.add(changed), throwsFormatException);
    });
  });
}

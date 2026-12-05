import 'dart:convert';
import 'dart:typed_data';

import 'package:dtm_app/core/crypto/envelope_crypto.dart';
import 'package:dtm_app/core/crypto/keypair.dart';
import 'package:dtm_app/core/security_limits.dart';
import 'package:dtm_app/core/transport/lora/lora_codec.dart';
import 'package:dtm_app/core/transport/lora/lora_fragment.dart';
import 'package:dtm_app/models/envelope.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late DtmKeyPair sender;
  late DtmKeyPair recipient;

  setUp(() async {
    sender = await DtmKeyPair.generate();
    recipient = await DtmKeyPair.generate();
  });

  Future<Envelope> envelopeFor(String text, {String? chainLink}) async {
    return createEnvelopeForPubKey(
      sender: sender,
      recipientX25519PubKeyHex: await recipient.x25519PublicKeyHex,
      plaintext: text,
      chainLink: chainLink ?? '',
    );
  }

  test('round-trips every envelope field', () async {
    final envelope = await envelopeFor('compact profile');
    final wire = LoraEnvelopeCodec.encode(envelope);
    final decoded = LoraEnvelopeCodec.decode(wire);

    expect(decoded.id, envelope.id);
    expect(decoded.senderPubKey, envelope.senderPubKey);
    expect(decoded.recipientPubKey, envelope.recipientPubKey);
    expect(decoded.timestamp, envelope.timestamp);
    expect(decoded.ciphertext, envelope.ciphertext);
    expect(decoded.ephemeralPubKey, envelope.ephemeralPubKey);
    expect(decoded.signature, envelope.signature);
    expect(decoded.chainLink, envelope.chainLink);
  });

  test('carries a non-empty chain link', () async {
    final envelope = await createEnvelopeForPubKey(
      sender: sender,
      recipientX25519PubKeyHex: await recipient.x25519PublicKeyHex,
      plaintext: 'reply',
      chainLink: 'ab' * 32,
    );
    final decoded = LoraEnvelopeCodec.decode(
      LoraEnvelopeCodec.encode(envelope),
    );
    expect(decoded.chainLink, envelope.chainLink);
  });

  test('is substantially smaller than JSON and saves fragments', () async {
    final envelope = await createEnvelopeForPubKey(
      sender: sender,
      recipientX25519PubKeyHex: await recipient.x25519PublicKeyHex,
      plaintext: 'x' * 200,
    );
    final compact = LoraEnvelopeCodec.encode(envelope);
    final json = utf8.encode(envelope.encode());
    expect(compact.length, lessThan(json.length));
    expect(
      LoraFragment.split(compact, 1).length,
      lessThanOrEqualTo(LoraFragment.split(
        Uint8List.fromList(json),
        2,
      ).length),
    );
  });

  test('still accepts a JSON envelope from an older sender', () async {
    final envelope = await envelopeFor('legacy json');
    final decoded = LoraEnvelopeCodec.decode(
      Uint8List.fromList(utf8.encode(envelope.encode())),
    );
    expect(decoded.id, envelope.id);
    expect(decoded.ciphertext, envelope.ciphertext);
  });

  test('rejects an empty payload, wrong magic, version and flags', () async {
    final envelope = await envelopeFor('wire');
    final wire = LoraEnvelopeCodec.encode(envelope);
    expect(
      () => LoraEnvelopeCodec.decode(Uint8List(0)),
      throwsFormatException,
    );
    for (final index in <int>[0, 1]) {
      final bad = Uint8List.fromList(wire)..[index] = 0;
      expect(
        () => LoraEnvelopeCodec.decode(bad),
        throwsFormatException,
      );
    }
    final badVersion = Uint8List.fromList(wire)..[2] = 99;
    expect(
      () => LoraEnvelopeCodec.decode(badVersion),
      throwsFormatException,
    );
    final badFlags = Uint8List.fromList(wire)..[3] = 0x80;
    expect(
      () => LoraEnvelopeCodec.decode(badFlags),
      throwsFormatException,
    );
  });

  test('rejects a truncated field and trailing bytes', () async {
    final envelope = await envelopeFor('truncate me');
    final wire = LoraEnvelopeCodec.encode(envelope);
    expect(
      () => LoraEnvelopeCodec.decode(
        Uint8List.sublistView(wire, 0, wire.length - 1),
      ),
      throwsFormatException,
    );
    final trailing = Uint8List(wire.length + 1)
      ..setRange(0, wire.length, wire);
    expect(
      () => LoraEnvelopeCodec.decode(trailing),
      throwsFormatException,
    );
    expect(
      () => LoraEnvelopeCodec.decode(Uint8List(maxLoraAssemblyBytes + 1)),
      throwsFormatException,
    );
  });

  test('a compact envelope stays under the assembly ceiling', () async {
    final envelope = await createEnvelopeForPubKey(
      sender: sender,
      recipientX25519PubKeyHex: await recipient.x25519PublicKeyHex,
      plaintext: 'y' * loraMaxTextBytes,
    );
    final wire = LoraEnvelopeCodec.encode(envelope);
    expect(wire.length, lessThanOrEqualTo(maxLoraAssemblyBytes));
    expect(
      LoraFragment.split(wire, 1).length,
      lessThanOrEqualTo(maxLoraFragments),
    );
  });
}

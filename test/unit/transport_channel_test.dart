import 'package:dtm_app/core/security_limits.dart' show maxPlaintextBytes;
import 'package:dtm_app/core/transport/transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Channel', () {
    test('names every delivery path, radio included', () {
      expect(
        Channel.values.map((channel) => channel.wireName),
        ['p2p', 'mesh', 'host', 'lora'],
      );
    });

    test('parses a persisted name and rejects an unknown one', () {
      expect(Channel.fromWireName('host'), Channel.host);
      expect(Channel.fromWireName('lora'), Channel.lora);
      expect(Channel.fromWireName('carrier-pigeon'), isNull);
    });

    test('inbound provenance covers the same paths as outbound channels', () {
      final sources = TransportSource.values.map((source) => source.name);
      expect(sources, ['mesh', 'p2p', 'host', 'lora']);
      for (final channel in Channel.values) {
        expect(
          sources,
          contains(channel.wireName),
          reason: 'an inbound ${channel.wireName} envelope must be expressible',
        );
      }
    });
  });

  group('TransportCapabilities', () {
    test('defaults to text and media at the shared plaintext ceiling', () {
      const capabilities = TransportCapabilities();
      expect(capabilities.media, isTrue);
      expect(capabilities.maxTextBytes, maxPlaintextBytes);
      expect(capabilities.canCarryText(maxPlaintextBytes), isTrue);
      expect(capabilities.canCarryText(maxPlaintextBytes + 1), isFalse);
    });

    test('a text-only channel refuses media and a shorter text', () {
      const capabilities = TransportCapabilities(
        media: false,
        maxTextBytes: 200,
      );
      expect(capabilities.media, isFalse);
      expect(capabilities.canCarryText(200), isTrue);
      expect(capabilities.canCarryText(201), isFalse);
    });
  });

  group('SendOutcome', () {
    test('reports no acceptance when no channel took the envelope', () {
      const outcome = SendOutcome(envelopeId: 'e1', channels: []);
      expect(outcome.envelopeId, 'e1');
      expect(outcome.accepted, isFalse);
      expect(outcome.firstChannel, isNull);
    });

    test('keeps attempt order and exposes the first channel', () {
      const outcome = SendOutcome(
        envelopeId: 'e1',
        channels: [Channel.p2p, Channel.host],
      );
      expect(outcome.accepted, isTrue);
      expect(outcome.firstChannel, Channel.p2p);
      expect(outcome.channels, [Channel.p2p, Channel.host]);
    });
  });
}

import 'dart:async';
import 'dart:typed_data';

import 'package:dtm_app/core/crypto/envelope_crypto.dart';
import 'package:dtm_app/core/crypto/keypair.dart';
import 'package:dtm_app/core/security_limits.dart';
import 'package:dtm_app/core/transport/lora/lora_codec.dart';
import 'package:dtm_app/core/transport/lora/lora_fragment.dart';
import 'package:dtm_app/core/transport/lora/lora_link.dart';
import 'package:dtm_app/core/transport/lora/lora_transport.dart';
import 'package:dtm_app/core/transport/lora/meshtastic_proto.dart';
import 'package:dtm_app/core/transport/transport.dart';
import 'package:dtm_app/models/envelope.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeLoraLink implements LoraLink {
  final _inbound = StreamController<LoraPacket>.broadcast();
  final _states = StreamController<LoraLinkState>.broadcast();
  final List<Uint8List> sent = <Uint8List>[];
  final List<DateTime> sentAt = <DateTime>[];
  LoraLinkState _state = LoraLinkState.disconnected;
  bool failSend = false;
  bool disposed = false;

  @override
  Stream<LoraPacket> get inbound => _inbound.stream;

  @override
  Stream<LoraLinkState> get states => _states.stream;

  @override
  LoraLinkState get state => _state;

  @override
  bool get isReady => _state == LoraLinkState.ready;

  @override
  String get describe => 'fake:4403';

  @override
  String? get lastError => null;

  @override
  Future<void> start() async => setState(LoraLinkState.ready);

  @override
  Future<void> stop() async => setState(LoraLinkState.disconnected);

  @override
  Future<void> send(Uint8List payload) async {
    if (failSend) throw StateError('fake link is down');
    sent.add(payload);
    sentAt.add(DateTime.now());
  }

  @override
  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
    await _inbound.close();
    await _states.close();
  }

  void setState(LoraLinkState state) {
    _state = state;
    if (!_states.isClosed) _states.add(state);
  }

  void receive(LoraPacket packet) {
    if (!_inbound.isClosed) _inbound.add(packet);
  }
}

class RecordingSink implements EnvelopeSink {
  final List<Envelope> envelopes = <Envelope>[];
  final List<TransportSource> sources = <TransportSource>[];
  final List<int> hops = <int>[];

  @override
  Future<void> process(
    Envelope envelope, {
    required TransportSource source,
    required int hops,
  }) async {
    envelopes.add(envelope);
    sources.add(source);
    this.hops.add(hops);
  }
}

Future<void> flush() => Future<void>.delayed(Duration.zero);

void main() {
  late DtmKeyPair sender;
  late DtmKeyPair recipient;
  late Envelope envelope;

  setUp(() async {
    sender = await DtmKeyPair.generate();
    recipient = await DtmKeyPair.generate();
    envelope = await createEnvelopeForPubKey(
      sender: sender,
      recipientX25519PubKeyHex: await recipient.x25519PublicKeyHex,
      plaintext: 'hello over LoRa',
    );
  });

  Future<(LoraTransport, FakeLoraLink, RecordingSink)> makeTransport({
    Duration assemblyTtl = loraAssemblyTtl,
    Duration sweepInterval = loraAssemblySweep,
    Duration fragmentGap = Duration.zero,
    int messageId = 1234,
  }) async {
    final link = FakeLoraLink();
    final transport = LoraTransport(
      link: link,
      assemblyTtl: assemblyTtl,
      sweepInterval: sweepInterval,
      fragmentGap: fragmentGap,
      messageId: () => messageId,
    );
    final sink = RecordingSink();
    transport.setEnvelopeSink(sink);
    await transport.start(myEdPubKey: 'ed', myXPubKey: 'x', displayName: 'Me');
    addTearDown(transport.dispose);
    return (transport, link, sink);
  }

  group('capabilities and lifecycle', () {
    test('is text-only with the LoRa plaintext ceiling', () async {
      final (transport, _, _) = await makeTransport();
      expect(transport.capabilities.media, isFalse);
      expect(transport.capabilities.maxTextBytes, loraMaxTextBytes);
      expect(transport.capabilities.canCarryText(loraMaxTextBytes), isTrue);
      expect(
        transport.capabilities.canCarryText(loraMaxTextBytes + 1),
        isFalse,
      );
      expect(transport.channel, Channel.lora);
    });

    test('does not send before the link is ready', () async {
      final link = FakeLoraLink();
      final transport = LoraTransport(link: link);
      final sink = RecordingSink();
      transport.setEnvelopeSink(sink);
      addTearDown(transport.dispose);

      expect(await transport.send(envelope), isNull);
      expect(link.sent, isEmpty);
    });

    test('a disconnected link stops accepting sends', () async {
      final (transport, link, _) = await makeTransport();
      expect(transport.isRunning, isTrue);
      link.setState(LoraLinkState.disconnected);
      await flush();
      expect(transport.isRunning, isFalse);
      expect(await transport.send(envelope), isNull);
    });
  });

  group('mode', () {
    test('off keeps the link stopped, fallback starts it', () async {
      final link = FakeLoraLink();
      final transport = LoraTransport(link: link, mode: LoraMode.off);
      addTearDown(transport.dispose);
      await transport.start(
        myEdPubKey: 'ed',
        myXPubKey: 'x',
        displayName: 'Me',
      );
      expect(transport.isRunning, isFalse);
      expect(link.state, LoraLinkState.disconnected);

      await transport.setMode(LoraMode.fallback);
      expect(transport.isFallback, isTrue);
      expect(transport.isRunning, isTrue);

      await transport.setMode(LoraMode.always);
      expect(transport.isFallback, isFalse);
      expect(transport.isRunning, isTrue);

      await transport.setMode(LoraMode.off);
      expect(transport.isRunning, isFalse);
      expect(link.state, LoraLinkState.disconnected);
    });
  });

  group('send', () {
    test('splits a long envelope into bounded fragments', () async {
      final (transport, link, _) = await makeTransport();
      final longEnvelope = await createEnvelopeForPubKey(
        sender: sender,
        recipientX25519PubKeyHex: await recipient.x25519PublicKeyHex,
        plaintext: 'x' * 400,
      );

      expect(await transport.send(longEnvelope), Channel.lora);
      expect(link.sent.length, greaterThan(1));
      for (final fragment in link.sent) {
        expect(fragment.length, lessThanOrEqualTo(loraMeshtasticMaxPayload));
        expect(fragment[0], LoraFragment.magic0);
        expect(fragment[1], LoraFragment.magic1);
      }

      final assembly = LoraAssembly(
        total: LoraFragment.parse(link.sent.first).total,
        startedAt: DateTime.now(),
      );
      for (final raw in link.sent) {
        assembly.add(LoraFragment.parse(raw));
      }
      expect(assembly.assemble(), LoraEnvelopeCodec.encode(longEnvelope));
    });

    test(
      'paces consecutive fragments so serial ToRadio frames do not coalesce',
      () async {
        final gap = const Duration(milliseconds: 30);
        final (transport, link, _) = await makeTransport(fragmentGap: gap);
        final longEnvelope = await createEnvelopeForPubKey(
          sender: sender,
          recipientX25519PubKeyHex: await recipient.x25519PublicKeyHex,
          plaintext: 'p' * 400,
        );

        expect(await transport.send(longEnvelope), Channel.lora);
        expect(link.sent.length, greaterThan(1));
        for (var i = 1; i < link.sentAt.length; i++) {
          final delta = link.sentAt[i].difference(link.sentAt[i - 1]);
          expect(delta, greaterThanOrEqualTo(const Duration(milliseconds: 25)));
        }
        expect(loraFragmentGap, const Duration(seconds: 2));
      },
    );

    test('dedups by envelope id', () async {
      final (transport, link, _) = await makeTransport();
      expect(await transport.send(envelope), Channel.lora);
      final firstLength = link.sent.length;
      expect(await transport.send(envelope), Channel.lora);
      expect(link.sent.length, firstLength);
    });

    test('refuses a direct-only send because the radio is broadcast', () async {
      final (transport, link, _) = await makeTransport();
      expect(await transport.send(envelope, directOnly: true), isNull);
      expect(link.sent, isEmpty);
    });

    test('returns null and clears dedup when a fragment write fails', () async {
      final (transport, link, _) = await makeTransport();
      link.failSend = true;
      expect(await transport.send(envelope), isNull);
      link.failSend = false;
      expect(await transport.send(envelope), Channel.lora);
    });

    test(
      'refuses an envelope that does not fit the fragment ceiling',
      () async {
        final (transport, link, _) = await makeTransport();
        final huge = await createEnvelopeForPubKey(
          sender: sender,
          recipientX25519PubKeyHex: await recipient.x25519PublicKeyHex,
          plaintext: 'z' * 4000,
        );
        expect(await transport.send(huge), isNull);
        expect(link.sent, isEmpty);
      },
    );

    test('refuses an envelope above the compact text ceiling', () async {
      final (transport, link, _) = await makeTransport();
      final tooLong = await createEnvelopeForPubKey(
        sender: sender,
        recipientX25519PubKeyHex: await recipient.x25519PublicKeyHex,
        plaintext: 'x' * 800,
      );
      expect(await transport.send(tooLong), isNull);
      expect(link.sent, isEmpty);
    });

    test('lora_never_carries_media', () async {
      final (transport, link, _) = await makeTransport();
      final media = await createEnvelopeForPubKey(
        sender: sender,
        recipientX25519PubKeyHex: await recipient.x25519PublicKeyHex,
        plaintext: 'm' * (20 * 1024),
      );
      expect(transport.capabilities.media, isFalse);
      expect(await transport.send(media), isNull);
      expect(link.sent, isEmpty);
    });
  });

  group('receive', () {
    test('reassembles fragments and delivers the envelope', () async {
      final (senderTransport, senderLink, _) = await makeTransport(
        messageId: 777,
      );
      final (_, receiverLink, sink) = await makeTransport(messageId: 777);

      final longEnvelope = await createEnvelopeForPubKey(
        sender: sender,
        recipientX25519PubKeyHex: await recipient.x25519PublicKeyHex,
        plaintext: 'y' * 400,
      );
      expect(await senderTransport.send(longEnvelope), Channel.lora);

      for (final raw in senderLink.sent) {
        receiverLink.receive(
          LoraPacket(
            from: 99,
            to: meshtasticBroadcastAddress,
            id: 1,
            payload: raw,
            hopLimit: 3,
          ),
        );
      }
      await flush();

      expect(sink.envelopes, hasLength(1));
      expect(sink.envelopes.single.id, longEnvelope.id);
      expect(sink.sources.single, TransportSource.lora);
      expect(sink.hops.single, 3);
    });

    test('drops a duplicate delivery by envelope id', () async {
      final (senderTransport, senderLink, _) = await makeTransport(
        messageId: 888,
      );
      final (_, receiverLink, sink) = await makeTransport(messageId: 888);
      expect(await senderTransport.send(envelope), Channel.lora);

      for (var round = 0; round < 2; round++) {
        for (final raw in senderLink.sent) {
          receiverLink.receive(
            LoraPacket(
              from: 99,
              to: meshtasticBroadcastAddress,
              id: round,
              payload: raw,
              hopLimit: 3,
            ),
          );
        }
        await flush();
      }
      expect(sink.envelopes, hasLength(1));
    });

    test('drops malformed fragments without touching the sink', () async {
      final (transport, link, sink) = await makeTransport();
      link.receive(
        LoraPacket(
          from: 99,
          to: meshtasticBroadcastAddress,
          id: 1,
          payload: Uint8List.fromList(<int>[1, 2, 3]),
          hopLimit: 3,
        ),
      );
      await flush();
      expect(sink.envelopes, isEmpty);
      expect(transport.status.droppedFragments, 1);
    });

    test('drops an assembly whose total changes', () async {
      final (senderTransport, senderLink, _) = await makeTransport(
        messageId: 999,
      );
      final (_, receiverLink, sink) = await makeTransport(messageId: 999);
      final longEnvelope = await createEnvelopeForPubKey(
        sender: sender,
        recipientX25519PubKeyHex: await recipient.x25519PublicKeyHex,
        plaintext: 'q' * 300,
      );
      expect(await senderTransport.send(longEnvelope), Channel.lora);

      final first = senderLink.sent.first;
      receiverLink.receive(
        LoraPacket(
          from: 99,
          to: meshtasticBroadcastAddress,
          id: 1,
          payload: first,
          hopLimit: 3,
        ),
      );
      final conflicting = Uint8List.fromList(first);
      conflicting[9] = conflicting[9] + 1;
      receiverLink.receive(
        LoraPacket(
          from: 99,
          to: meshtasticBroadcastAddress,
          id: 2,
          payload: conflicting,
          hopLimit: 3,
        ),
      );
      await flush();
      expect(sink.envelopes, isEmpty);
    });

    test('sweeps an expired partial assembly', () async {
      final (senderTransport, senderLink, _) = await makeTransport(
        messageId: 111,
      );
      final (transport, receiverLink, sink) = await makeTransport(
        messageId: 111,
        assemblyTtl: const Duration(milliseconds: 10),
        sweepInterval: const Duration(milliseconds: 10),
      );
      final longEnvelope = await createEnvelopeForPubKey(
        sender: sender,
        recipientX25519PubKeyHex: await recipient.x25519PublicKeyHex,
        plaintext: 'w' * 300,
      );
      expect(await senderTransport.send(longEnvelope), Channel.lora);
      expect(senderLink.sent.length, greaterThan(1));

      receiverLink.receive(
        LoraPacket(
          from: 99,
          to: meshtasticBroadcastAddress,
          id: 1,
          payload: senderLink.sent.first,
          hopLimit: 3,
        ),
      );
      await flush();
      expect(transport.status.assemblies, 1);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(transport.status.assemblies, 0);
      expect(sink.envelopes, isEmpty);
    });

    test('rate-limits inbound fragments per sender', () async {
      final (transport, link, sink) = await makeTransport();
      final fragments = LoraFragment.split(
        Uint8List.fromList(List<int>.generate(300, (i) => i)),
        1,
      );
      for (var i = 0; i < 130; i++) {
        link.receive(
          LoraPacket(
            from: 99,
            to: meshtasticBroadcastAddress,
            id: i,
            payload: fragments.first,
            hopLimit: 3,
          ),
        );
      }
      await flush();
      expect(
        transport.status.receivedFragments,
        lessThanOrEqualTo(loraInboundPerWindow),
      );
      expect(transport.status.droppedFragments, greaterThan(0));
      expect(sink.envelopes, isEmpty);
    });

    test('bounds concurrent assemblies per sender and globally', () async {
      final (transport, link, _) = await makeTransport(
        messageId: 1,
        assemblyTtl: const Duration(minutes: 10),
        sweepInterval: const Duration(minutes: 10),
      );

      // Each message id contributes a first fragment only; the sender cap
      // must evict older partials instead of growing the map.
      for (var id = 1; id <= 6; id++) {
        final fragments = LoraFragment.split(
          Uint8List.fromList(List<int>.generate(300, (i) => i)),
          id,
        );
        link.receive(
          LoraPacket(
            from: 99,
            to: meshtasticBroadcastAddress,
            id: id,
            payload: fragments.first,
            hopLimit: 3,
          ),
        );
        await flush();
        expect(
          transport.status.assemblies,
          lessThanOrEqualTo(maxLoraAssembliesPerSender),
        );
      }

      // A second and third sender must stay within the global cap.
      for (var sender = 100; sender <= 110; sender++) {
        link.receive(
          LoraPacket(
            from: sender,
            to: meshtasticBroadcastAddress,
            id: sender,
            payload: LoraFragment.split(
              Uint8List.fromList(List<int>.generate(300, (i) => i)),
              sender,
            ).first,
            hopLimit: 3,
          ),
        );
        await flush();
        expect(
          transport.status.assemblies,
          lessThanOrEqualTo(maxLoraAssemblies),
        );
      }
    });
  });
}

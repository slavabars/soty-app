
import 'package:dtm_app/core/crypto/envelope_crypto.dart';
import 'package:dtm_app/core/crypto/keypair.dart';
import 'package:dtm_app/core/transport/lora/lora_transport.dart';
import 'package:dtm_app/core/transport/lora/meshtastic_tcp_link.dart';
import 'package:dtm_app/core/transport/transport.dart';
import 'package:dtm_app/models/envelope.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_meshtastic_node.dart';

class RecordingSink implements EnvelopeSink {
  final List<Envelope> envelopes = <Envelope>[];

  @override
  Future<void> process(
    Envelope envelope, {
    required TransportSource source,
    required int hops,
  }) async {
    envelopes.add(envelope);
  }
}

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('condition was not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

MeshtasticTcpLink _link(int port) => MeshtasticTcpLink(
  host: '127.0.0.1',
  port: port,
  configTimeout: const Duration(seconds: 1),
  reconnectBase: const Duration(milliseconds: 20),
  reconnectMax: const Duration(milliseconds: 100),
);

void main() {
  test('two transports exchange a multi-fragment envelope over TCP', () async {
    final node = await FakeMeshtasticNode.start();
    addTearDown(node.close);

    final senderLink = _link(node.port);
    final receiverLink = _link(node.port);
    final sender = LoraTransport(link: senderLink);
    final receiver = LoraTransport(link: receiverLink);
    final senderSink = RecordingSink();
    final receiverSink = RecordingSink();
    sender.setEnvelopeSink(senderSink);
    receiver.setEnvelopeSink(receiverSink);
    addTearDown(sender.dispose);
    addTearDown(receiver.dispose);

    await sender.start(myEdPubKey: 'ed-a', myXPubKey: 'x-a', displayName: 'A');
    await receiver.start(
      myEdPubKey: 'ed-b',
      myXPubKey: 'x-b',
      displayName: 'B',
    );
    await _waitFor(() => sender.isRunning && receiver.isRunning);

    final senderKeys = await DtmKeyPair.generate();
    final receiverKeys = await DtmKeyPair.generate();
    final envelope = await createEnvelopeForPubKey(
      sender: senderKeys,
      recipientX25519PubKeyHex: await receiverKeys.x25519PublicKeyHex,
      plaintext: 'a long message that needs several LoRa fragments ' * 6,
    );

    expect(await sender.send(envelope), Channel.lora);
    await _waitFor(() => receiverSink.envelopes.isNotEmpty);

    expect(receiverSink.envelopes.single.id, envelope.id);
    expect(senderSink.envelopes, isEmpty);
  });
}

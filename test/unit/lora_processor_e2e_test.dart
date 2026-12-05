import 'package:dtm_app/core/crypto/envelope_crypto.dart';
import 'package:dtm_app/core/crypto/keypair.dart';
import 'package:dtm_app/core/storage/database.dart';
import 'package:dtm_app/core/storage/message_dao.dart';
import 'package:dtm_app/core/sync/envelope_processor.dart';
import 'package:dtm_app/core/transport/lora/lora_transport.dart';
import 'package:dtm_app/core/transport/lora/meshtastic_tcp_link.dart';
import 'package:dtm_app/core/transport/transport.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_meshtastic_node.dart';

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
  test('the full processor pipeline decrypts a LoRa envelope', () async {
    final node = await FakeMeshtasticNode.start();
    addTearDown(node.close);

    final db = AppDatabase.inMemory();
    addTearDown(db.close);
    final dao = MessageDao(db);
    final receiver = await DtmKeyPair.generate();
    final sender = await DtmKeyPair.generate();
    final processor = EnvelopeProcessor(identity: receiver, dao: dao);

    final receiverLink = _link(node.port);
    final senderLink = _link(node.port);
    final receiverTransport = LoraTransport(link: receiverLink);
    final senderTransport = LoraTransport(link: senderLink);
    processor.registerTransport(receiverTransport);
    addTearDown(receiverTransport.dispose);
    addTearDown(senderTransport.dispose);

    await senderTransport.start(
      myEdPubKey: await sender.ed25519PublicKeyHex,
      myXPubKey: await sender.x25519PublicKeyHex,
      displayName: 'Sender',
    );
    await receiverTransport.start(
      myEdPubKey: await receiver.ed25519PublicKeyHex,
      myXPubKey: await receiver.x25519PublicKeyHex,
      displayName: 'Receiver',
    );
    await _waitFor(
      () => senderTransport.isRunning && receiverTransport.isRunning,
    );

    final decrypted = <String>[];
    final subscription = processor.onDecrypted.listen(
      (message) => decrypted.add(message.plaintext),
    );
    addTearDown(subscription.cancel);

    final envelope = await createEnvelopeForPubKey(
      sender: sender,
      recipientX25519PubKeyHex: await receiver.x25519PublicKeyHex,
      plaintext:
          'a message long enough to exercise several LoRa fragments and the '
          'full verify, dedup and decrypt pipeline',
    );
    expect(await senderTransport.send(envelope), Channel.lora);
    await _waitFor(() => decrypted.isNotEmpty);

    expect(decrypted.single, startsWith('a message long enough'));
    expect(await db.select(db.messages).get(), hasLength(1));
  });
}

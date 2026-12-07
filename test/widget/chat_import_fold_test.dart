import 'package:dtm_app/core/crypto/envelope_crypto.dart';
import 'package:dtm_app/core/crypto/keypair.dart';
import 'package:dtm_app/core/transport/transport.dart';
import 'package:dtm_app/models/peer.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_fixture.dart';

void main() {
  testWidgets(
    'a reply to an imported sender appears without reopening the chat',
    (tester) async {
      final f = await makeFixture();
      final sender = await DtmKeyPair.generate();
      final senderEd = await sender.ed25519PublicKeyHex;
      final senderX = await sender.x25519PublicKeyHex;

      final inbound = await createEnvelopeForPubKey(
        sender: sender,
        recipientX25519PubKeyHex: f.controller.myXPubKey,
        plaintext: 'stranger',
      );
      await f.processor.process(inbound, source: TransportSource.mesh, hops: 0);

      await tester.pumpWidget(wrap(chat(f, conversationId: senderEd)));
      await tester.pump();
      await tester.pump();
      expect(find.text('stranger'), findsOneWidget);

      await f.controller.importPeer(
        DtmPeer(
          pubKey: senderX,
          edPubKey: senderEd,
          displayName: 'Sender',
          lastSeen: DateTime.now(),
        ),
      );
      await tester.pump();
      await f.controller.sendToConversation(
        conversationId: senderEd,
        text: 'reply',
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('reply'), findsOneWidget);
      expect(find.text('Sender'), findsWidgets);
    },
  );
}

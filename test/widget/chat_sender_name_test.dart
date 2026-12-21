import 'package:dtm_app/core/crypto/envelope_crypto.dart';
import 'package:dtm_app/core/crypto/keypair.dart';
import 'package:dtm_app/core/transport/transport.dart';
import 'package:dtm_app/models/message_payload.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_fixture.dart';

void main() {
  testWidgets('a group bubble prefers the local contact name over the payload',
      (tester) async {
    final f = await makeFixture();
    final group = await makeGroup(f);
    await sendGroupMemberMessage(
      f,
      group,
      'привет',
      senderName: 'Alice',
    );
    await tester.pumpWidget(wrap(chat(f, conversationId: group.groupId)));
    await tester.pumpAndSettle();

    expect(find.text('привет'), findsOneWidget);
    expect(find.text('Member'), findsOneWidget);
    expect(find.text('Alice'), findsNothing);
  });

  testWidgets('a group bubble uses the payload name when no local name exists',
      (tester) async {
    final f = await makeFixture();
    final group = await makeGroup(f);
    await f.controller.renamePeer(group.memberX, '');
    await sendGroupMemberMessage(
      f,
      group,
      'от чужого',
      senderName: 'Alice',
    );
    await tester.pumpWidget(wrap(chat(f, conversationId: group.groupId)));
    await tester.pumpAndSettle();

    expect(find.text('от чужого'), findsOneWidget);
    expect(find.text('Alice'), findsOneWidget);
  });

  testWidgets('an unknown 1:1 sender shows the name from the message',
      (tester) async {
    final f = await makeFixture();
    final stranger = await DtmKeyPair.generate();
    final strangerX = await stranger.x25519PublicKeyHex;
    final strangerEd = await stranger.ed25519PublicKeyHex;
    final envelope = await createEnvelopeForPubKey(
      sender: stranger,
      recipientX25519PubKeyHex: f.controller.myXPubKey,
      plaintext: MessagePayload.composeDirect(
        senderX: strangerX,
        text: 'from nowhere',
        senderName: 'Neo',
      ),
    );
    await f.processor.process(
      envelope,
      source: TransportSource.mesh,
      hops: 0,
    );
    await tester.pumpWidget(
      wrap(chat(f, conversationId: strangerEd)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('from nowhere'), findsOneWidget);
    expect(find.text('Neo'), findsWidgets);
  });
}

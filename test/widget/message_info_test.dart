import 'package:dtm_app/models/message_status.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_fixture.dart';

Future<void> openInfo(WidgetTester tester, Finder bubble) async {
  await tester.longPress(bubble);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Message info'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('an inbound message shows where and how it arrived',
      (tester) async {
    final f = await makeFixture();
    await sendInbound(f, 'original');
    await tester.pumpWidget(wrap(chat(f)));
    await tester.pumpAndSettle();

    await openInfo(tester, find.text('original'));

    expect(find.text('Message info'), findsWidgets);
    expect(find.text('Incoming'), findsOneWidget);
    expect(find.text('From'), findsOneWidget);
    expect(find.text('To'), findsOneWidget);
    expect(find.text('Received via'), findsOneWidget);
    expect(find.textContaining('mesh'), findsWidgets);
    expect(find.textContaining('1 hop'), findsNothing);
  });

  testWidgets('an outgoing message shows its delivery timeline',
      (tester) async {
    final f = await makeFixture();
    await f.controller.sendToConversation(
      conversationId: f.peerX,
      text: 'mine',
    );
    await tester.pumpWidget(wrap(chat(f)));
    await tester.pumpAndSettle();

    await openInfo(tester, find.text('mine'));

    expect(find.text('Outgoing'), findsOneWidget);
    expect(find.text('Queued'), findsWidgets);
    expect(find.text('Message ID'), findsOneWidget);
  });

  testWidgets('a delivery event shows the channel that carried the receipt',
      (tester) async {
    final f = await makeFixture();
    await f.controller.sendToConversation(
      conversationId: f.peerX,
      text: 'via radio',
    );
    final id = (await f.controller.messagesFor(f.peerX)).single.id;
    await f.controller.dao.setStatus(id, MessageStatus.sent);
    await f.controller.dao.setStatus(
      id,
      MessageStatus.delivered,
      channel: 'lora',
    );
    await tester.pumpWidget(wrap(chat(f)));
    await tester.pumpAndSettle();

    await openInfo(tester, find.text('via radio'));

    expect(find.textContaining('Delivered'), findsWidgets);
    expect(find.textContaining('Radio'), findsWidgets);
  });

  testWidgets('the message id can be copied', (tester) async {
    final f = await makeFixture();
    await sendInbound(f, 'copy me');
    await tester.pumpWidget(wrap(chat(f)));
    await tester.pumpAndSettle();

    String? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    await openInfo(tester, find.text('copy me'));
    await tester.tap(find.byIcon(Icons.copy).first);
    await tester.pumpAndSettle();

    final messages = await f.controller.messagesFor(f.peerX);
    expect(copied, messages.single.id);
  });

  testWidgets('the info sheet shows the sender name', (tester) async {
    final f = await makeFixture();
    await sendInbound(f, 'named', senderName: 'Alice');
    await tester.pumpWidget(wrap(chat(f)));
    await tester.pumpAndSettle();

    await openInfo(tester, find.text('named'));

    expect(find.text('Sender'), findsOneWidget);
    expect(find.text('Zora'), findsWidgets);
  });

}

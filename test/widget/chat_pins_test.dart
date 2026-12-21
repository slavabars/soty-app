import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_fixture.dart';

Future<void> pinViaMenu(WidgetTester tester, Finder message) async {
  await tester.longPress(message);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Pin'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the message menu pins a message and shows the pinned bar',
      (tester) async {
    final f = await makeFixture();
    await sendInbound(f, 'pin me', timestamp: 100);
    await tester.pumpWidget(wrap(chat(f)));
    await tester.pumpAndSettle();

    await tester.longPress(find.text('pin me'));
    await tester.pumpAndSettle();
    expect(find.text('Pin'), findsOneWidget);

    await tester.tap(find.text('Pin'));
    await tester.pumpAndSettle();

    expect(
      await f.controller.pinnedMessageIds(f.peerX),
      hasLength(1),
    );
    expect(find.text('pin me'), findsWidgets);
    expect(find.text('1/1'), findsOneWidget);
    expect(find.byIcon(Icons.push_pin), findsWidgets);

    await tester.longPress(find.text('pin me').last);
    await tester.pumpAndSettle();
    expect(find.text('Unpin'), findsOneWidget);
    await tester.tap(find.text('Unpin'));
    await tester.pumpAndSettle();
    expect(await f.controller.pinnedMessageIds(f.peerX), isEmpty);
    expect(find.text('1/1'), findsNothing);
  });

  testWidgets('the pinned bar cycles newest-to-oldest and highlights the row',
      (tester) async {
    final f = await makeFixture();
    await sendInbound(f, 'first', timestamp: 100);
    await sendInbound(f, 'second', timestamp: 200);
    await sendInbound(f, 'third', timestamp: 300);
    await tester.pumpWidget(wrap(chat(f)));
    await tester.pumpAndSettle();

    await pinViaMenu(tester, find.text('first'));
    await pinViaMenu(tester, find.text('third'));

    final messages = await f.controller.messagesFor(f.peerX);
    final firstId = messages.firstWhere((m) => m.body == 'first').id;
    final thirdId = messages.firstWhere((m) => m.body == 'third').id;
    expect(
      await f.controller.pinnedMessageIds(f.peerX),
      [thirdId, firstId],
    );
    expect(find.text('1/2'), findsOneWidget);

    await tester.tap(find.text('1/2'));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('highlight-$thirdId')), findsOneWidget);
    expect(find.text('2/2'), findsOneWidget);

    await tester.tap(find.text('2/2'));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('highlight-$firstId')), findsOneWidget);
    expect(find.text('1/2'), findsOneWidget);
  });

  testWidgets('long pressing the pinned bar opens the pinned list and unpins',
      (tester) async {
    final f = await makeFixture();
    await sendInbound(f, 'list pin', timestamp: 100);
    await tester.pumpWidget(wrap(chat(f)));
    await tester.pumpAndSettle();
    await pinViaMenu(tester, find.text('list pin'));

    await tester.longPress(find.text('1/1'));
    await tester.pumpAndSettle();
    expect(find.text('Pinned messages'), findsOneWidget);
    expect(find.byTooltip('Unpin'), findsOneWidget);

    await tester.tap(find.byTooltip('Unpin'));
    await tester.pumpAndSettle();
    expect(await f.controller.pinnedMessageIds(f.peerX), isEmpty);
  });

  testWidgets('tapping a pin bar for an older page loads and highlights it',
      (tester) async {
    final f = await makeFixture();
    for (var i = 1; i <= 60; i++) {
      await sendInbound(f, 'message $i', timestamp: i);
    }
    final messages = await f.controller.messagesFor(f.peerX);
    final oldest = messages.first;
    final pinned = await f.controller.pinMessage(
      conversationId: f.peerX,
      messageId: oldest.id,
      pinned: true,
    );
    expect(pinned, isTrue);
    expect(messages.length, greaterThan(50));

    await tester.pumpWidget(wrap(chat(f)));
    await tester.pumpAndSettle();
    expect(find.text('1/1'), findsOneWidget);

    await tester.tap(find.text('1/1'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(ValueKey('highlight-${oldest.id}')),
      findsOneWidget,
    );
  });

}

import 'package:dtm_app/core/i18n/app_prefs.dart';
import 'package:dtm_app/features/messenger/chats_tab.dart';
import 'package:dtm_app/models/conversation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_fixture.dart';

void main() {
  testWidgets('Favorites is hidden until the first favorite is added',
      (tester) async {
    final f = await makeFixture();
    await tester.pumpWidget(
      wrap(
        Scaffold(
          body: ChatsTab(messenger: f.controller, prefs: AppPrefs()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Favorites'), findsNothing);
    expect(find.byIcon(Icons.bookmark), findsNothing);

    await sendInbound(f, 'first favorite', timestamp: 100);
    final message = (await f.controller.messagesFor(f.peerX)).single;
    expect(
      await f.controller.addFavorite(
        conversationId: f.peerX,
        message: message,
      ),
      isTrue,
    );
    await tester.pumpAndSettle();

    expect(find.text('Favorites'), findsOneWidget);
    expect(find.byIcon(Icons.bookmark), findsOneWidget);
    expect(find.text('1 favorites'), findsOneWidget);
    await tester.tap(find.text('Favorites'));
    await tester.pumpAndSettle();

    expect(find.text('Favorites'), findsWidgets);
    expect(find.text('No favorites yet.'), findsNothing);
    expect(find.text('first favorite'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Import contact'), findsNothing);
  });

  testWidgets('the favorites chat searches its local snapshots',
      (tester) async {
    final f = await makeFixture();
    await sendInbound(f, 'keep the needle', timestamp: 100);
    await sendInbound(f, 'ordinary message', timestamp: 200);
    final messages = await f.controller.messagesFor(f.peerX);
    final kept = messages.firstWhere((m) => m.body == 'keep the needle');
    expect(
      await f.controller.addFavorite(
        conversationId: f.peerX,
        message: kept,
      ),
      isTrue,
    );
    await f.controller.dao.deleteMessages([kept.id]);

    await tester.pumpWidget(
      wrap(chat(f, conversationId: favoritesConversationId)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    expect(find.text('Search in this chat'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'needle');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('keep the needle'), findsOneWidget);
    expect(find.text('Favorites'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'ordinary');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('No messages found'), findsOneWidget);
  });

  testWidgets('the message menu adds and removes a favorite with a bubble mark',
      (tester) async {
    final f = await makeFixture();
    await sendInbound(f, 'keep me', timestamp: 100);
    await tester.pumpWidget(wrap(chat(f)));
    await tester.pumpAndSettle();
    final id = (await f.controller.messagesFor(f.peerX)).single.id;

    await tester.longPress(find.text('keep me'));
    await tester.pumpAndSettle();
    expect(find.text('Add to favorites'), findsOneWidget);
    await tester.tap(find.text('Add to favorites'));
    await tester.pumpAndSettle();

    expect(await f.controller.isFavorite(id), isTrue);
    expect(find.byIcon(Icons.bookmark), findsOneWidget);

    await tester.longPress(find.text('keep me').last);
    await tester.pumpAndSettle();
    expect(find.text('Remove from favorites'), findsOneWidget);
    await tester.tap(find.text('Remove from favorites'));
    await tester.pumpAndSettle();
    expect(await f.controller.isFavorite(id), isFalse);
    expect(find.byIcon(Icons.bookmark), findsNothing);
  });

  testWidgets(
      'the favorites chat shows author, timestamp and removes on long press',
      (tester) async {
    final f = await makeFixture();
    await sendInbound(f, 'kept', timestamp: 1000);
    final message = (await f.controller.messagesFor(f.peerX)).single;
    expect(
      await f.controller.addFavorite(
        conversationId: f.peerX,
        message: message,
      ),
      isTrue,
    );

    await tester.pumpWidget(
      wrap(chat(f, conversationId: favoritesConversationId)),
    );
    await tester.pumpAndSettle();

    expect(find.text('kept'), findsOneWidget);
    expect(find.text('Zora'), findsWidgets);
    expect(find.byKey(ValueKey('timestamp-${message.id}')), findsOneWidget);
    expect(find.byIcon(Icons.bookmark), findsOneWidget);
    expect(find.byType(TextField), findsNothing);

    await tester.longPress(find.text('kept'));
    await tester.pumpAndSettle();
    expect(find.text('Remove from favorites'), findsOneWidget);
    await tester.tap(find.text('Remove from favorites'));
    await tester.pumpAndSettle();

    expect(await f.controller.favorites(), isEmpty);
    expect(find.text('kept'), findsNothing);
    expect(find.text('No favorites yet.'), findsOneWidget);
  });

  testWidgets('tapping a favorite opens the source chat when it still exists',
      (tester) async {
    final f = await makeFixture();
    await sendInbound(f, 'source text', timestamp: 1000);
    final message = (await f.controller.messagesFor(f.peerX)).single;
    await f.controller.addFavorite(
      conversationId: f.peerX,
      message: message,
    );

    await tester.pumpWidget(
      wrap(chat(f, conversationId: favoritesConversationId)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('source text'));
    await tester.pumpAndSettle();

    expect(find.text('Zora'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('tapping a favorite whose source was deleted says so and stays',
      (tester) async {
    final f = await makeFixture();
    await sendInbound(f, 'gone', timestamp: 1000);
    final message = (await f.controller.messagesFor(f.peerX)).single;
    await f.controller.addFavorite(
      conversationId: f.peerX,
      message: message,
    );
    await f.controller.dao.deleteMessages([message.id]);

    await tester.pumpWidget(
      wrap(chat(f, conversationId: favoritesConversationId)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('gone'));
    await tester.pumpAndSettle();

    expect(
      find.text('Source message is no longer available.'),
      findsOneWidget,
    );
    expect(find.text('Favorites'), findsWidgets);
    expect(find.text('gone'), findsOneWidget);
  });
}

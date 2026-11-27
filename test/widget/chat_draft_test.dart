import 'dart:async';

import 'package:dtm_app/core/transport/transport.dart';
import 'package:dtm_app/models/envelope.dart';
import 'package:dtm_app/models/peer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_fixture.dart';

String composerText(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField)).controller!.text;

/// A transport that is up but has no reachable peer: it refuses every send,
/// so a queued envelope is waiting for the peer rather than blocked.
class IdleTransport implements Transport {
  @override
  Channel get channel => Channel.host;

  @override
  String get name => 'host';

  @override
  TransportCapabilities get capabilities => const TransportCapabilities();

  @override
  bool get isRunning => true;

  @override
  Stream<DtmPeer> get peers => const Stream.empty();

  @override
  void setEnvelopeSink(EnvelopeSink sink) {}

  @override
  Future<void> start({
    required String myEdPubKey,
    required String myXPubKey,
    required String displayName,
  }) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<Channel?> send(Envelope envelope, {bool directOnly = false}) async =>
      null;
}

void main() {
  testWidgets('a stored draft is restored into the composer', (tester) async {
    final f = await makeFixture();
    await f.controller.saveDraft(f.peerX, 'half a thought');

    await tester.pumpWidget(wrap(chat(f)));
    await tester.pumpAndSettle();

    expect(composerText(tester), 'half a thought');
  });

  testWidgets('typing is persisted as a draft after the debounce',
      (tester) async {
    final f = await makeFixture();
    await tester.pumpWidget(wrap(chat(f)));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'not sent yet');
    await tester.pump(const Duration(milliseconds: 500));

    expect(await f.controller.draftFor(f.peerX), 'not sent yet');
  });

  testWidgets('a freshly queued message does not flash the queue banner',
      (tester) async {
    final f = await makeFixture();
    await tester.pumpWidget(wrap(chat(f)));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'into the void');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();

    // No transports are wired, so the envelope stays queued, but a normal
    // send is still inside the grace window: no banner yet.
    expect(find.text('No channel can carry this message (1)'), findsNothing);
    // The text is no longer a draft: it is a stored envelope now.
    expect(await f.controller.draftFor(f.peerX), isNull);
  });

  testWidgets('a blocked envelope names the missing channel and can be '
      'cancelled', (tester) async {
    final f = await makeFixture();
    await tester.pumpWidget(wrap(chat(f)));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'into the void');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();

    // Age the envelope, then let the delayed check run: the banner appears.
    await f.db.customStatement(
      'UPDATE messages SET timestamp = ?',
      [DateTime.now().millisecondsSinceEpoch - 60000],
    );
    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();

    expect(find.text('No channel can carry this message (1)'), findsOneWidget);
    expect(
      find.text(
        'Soty keeps it and sends it when a channel that can carry it '
        'appears.',
      ),
      findsOneWidget,
    );
    // Nothing could carry it, so retrying is pointless: only the two
    // deliberate choices are offered.
    expect(find.text('Retry'), findsNothing);
    expect(find.text('Leave in queue'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.text('No channel can carry this message (1)'), findsNothing);
    expect(await f.controller.messagesFor(f.peerX), isEmpty);
  });

  testWidgets('leaving a blocked envelope in the queue hides the banner',
      (tester) async {
    final f = await makeFixture();
    await tester.pumpWidget(wrap(chat(f)));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'keep it');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();
    await f.db.customStatement(
      'UPDATE messages SET timestamp = ?',
      [DateTime.now().millisecondsSinceEpoch - 60000],
    );
    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();
    expect(find.text('No channel can carry this message (1)'), findsOneWidget);

    await tester.tap(find.text('Leave in queue'));
    await tester.pumpAndSettle();

    expect(find.text('No channel can carry this message (1)'), findsNothing);
    // The envelope is still stored: leaving it means exactly that.
    expect(await f.controller.messagesFor(f.peerX), hasLength(1));
  });

  testWidgets('a running transport turns the banner into waiting for the peer',
      (tester) async {
    final idle = IdleTransport();
    final f = await makeFixture(transports: [idle]);
    await tester.pumpWidget(wrap(chat(f)));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'wait for me');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();
    await f.db.customStatement(
      'UPDATE messages SET timestamp = ?',
      [DateTime.now().millisecondsSinceEpoch - 60000],
    );
    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();

    expect(find.text('Waiting for the peer (1)'), findsOneWidget);
    expect(
      find.text('Soty will send it as soon as the peer is reachable.'),
      findsOneWidget,
    );
    // A capable channel exists, so a retry is offered next to the choices.
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text('Leave in queue'), findsOneWidget);
  });
}

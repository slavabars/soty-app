import 'package:dtm_app/core/i18n/soty_l10n.dart';
import 'package:dtm_app/features/messenger/chat_screen.dart';
import 'package:dtm_app/features/messenger/messenger_controller.dart';
import 'package:dtm_app/models/message_payload.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget wrap(Widget child) => MaterialApp(
  builder: (context, inner) => SotyL10n(
    locale: const Locale('en'),
    child: inner ?? const SizedBox.shrink(),
  ),
  home: Scaffold(body: child),
);

TransferInfo waitingTransfer() => const TransferInfo(
  transferId: 'ab',
  kind: MediaKind.file,
  mime: 'application/octet-stream',
  byteCount: 1000,
  receivedBytes: 0,
  durationMs: 0,
  started: true,
  senderOnline: true,
);

void main() {
  testWidgets('a waiting file on a text-only radio shows the waiting chip',
      (tester) async {
    await tester.pumpWidget(
      wrap(TransferBubble(transfer: waitingTransfer(), mediaCapable: false)),
    );
    expect(find.text('Waiting for network'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('a media-capable channel still shows progress', (tester) async {
    await tester.pumpWidget(
      wrap(TransferBubble(transfer: waitingTransfer(), mediaCapable: true)),
    );
    expect(find.text('Waiting for network'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });
}

import 'dart:async';

import 'package:dtm_app/core/net/lora_discovery.dart';
import 'package:dtm_app/core/transport/lora/lora_link_config.dart';
import 'package:dtm_app/features/settings/lora_suggestion_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final wifi = WifiLoraLink.tryCreate(host: '192.168.1.1', port: 4403)!;
  final usb = UsbLoraLink.tryCreate(
    vendorId: 0x303A,
    productId: 0x1001,
    portName: '/dev/ttyACM0',
  )!;
  final candidates = [
    LoraCandidate(config: usb, nodeNum: 1),
    LoraCandidate(config: wifi, nodeNum: 2),
  ];

  Future<Completer<LoraLinkConfig?>> open(
    WidgetTester tester, {
    LoraLinkConfig? current,
  }) async {
    final completer = Completer<LoraLinkConfig?>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                completer.complete(
                  await showLoraSuggestionDialog(
                    context,
                    candidates: candidates,
                    current: current,
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(completer.isCompleted, isFalse);
    return completer;
  }

  testWidgets('lists both channels and returns the selected one', (
    tester,
  ) async {
    final result = await open(tester);
    expect(find.text('Radio found on your network'), findsOneWidget);
    expect(find.text('USB · USB /dev/ttyACM0'), findsOneWidget);
    expect(find.text('Wi-Fi · 192.168.1.1:4403'), findsOneWidget);
    expect(find.textContaining('Current channel'), findsNothing);

    await tester.tap(find.text('Wi-Fi · 192.168.1.1:4403'));
    await tester.pump();
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(find.text('Radio found on your network'), findsNothing);
    expect(await result.future, wifi);
  });

  testWidgets('shows the saved channel and returns null on not now', (
    tester,
  ) async {
    final result = await open(tester, current: wifi);
    expect(
      find.textContaining('Current channel: 192.168.1.1:4403'),
      findsOneWidget,
    );
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(find.text('Radio found on your network'), findsNothing);
    expect(await result.future, isNull);
  });
}

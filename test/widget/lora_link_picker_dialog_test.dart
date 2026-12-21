import 'dart:async';

import 'package:dtm_app/core/net/lora_discovery.dart';
import 'package:dtm_app/core/transport/lora/lora_link_config.dart';
import 'package:dtm_app/features/settings/lora_link_picker_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final usbLink = UsbLoraLink.tryCreate(
    vendorId: 0x303A,
    productId: 0x1001,
    portName: '/dev/ttyACM0',
    description: 'Heltec V4',
  )!;
  final bleLink = BleLoraLink.tryCreate(
    deviceId: 'AA:BB:CC:DD:EE:FF',
    name: 'MSH_Bars-V4',
  )!;
  final wifiLink = WifiLoraLink.tryCreate(host: '192.168.1.1', port: 4403)!;

  Future<Completer<LoraLinkPickerResult?>> open(
    WidgetTester tester, {
    LoraLinkConfig? current,
    LoraDiscover? discover,
  }) async {
    final completer = Completer<LoraLinkPickerResult?>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                completer.complete(
                  await showLoraLinkPickerDialog(
                    context,
                    current: current,
                    discover: discover,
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

  testWidgets('Wi-Fi rejects an invalid host and connects a valid one', (
    tester,
  ) async {
    final result = await open(tester);
    expect(find.text('Connection'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'ws://bad host');
    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a valid host:port'), findsOneWidget);
    expect(result.isCompleted, isFalse);

    await tester.enterText(find.byType(TextField), '192.168.1.1:4403');
    await tester.pump();
    expect(find.text('Enter a valid host:port'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await tester.pumpAndSettle();
    final chosen = await result.future;
    expect(chosen, isNotNull);
    expect(chosen!.disconnect, isFalse);
    expect(chosen.link, wifiLink);
  });

  testWidgets('USB scans only USB and connects the chosen port', (
    tester,
  ) async {
    final calls = <String>[];
    final result = await open(
      tester,
      discover: ({required wifi, required usb, required ble}) async {
        calls.add('$wifi,$usb,$ble');
        return [
          LoraCandidate(
            config: usbLink,
            nodeNum: 7,
            detail: 'Heltec V4',
          ),
        ];
      },
    );

    await tester.tap(find.text('USB'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Scan'));
    await tester.pumpAndSettle();
    expect(calls, ['false,true,false']);
    expect(find.textContaining('/dev/ttyACM0'), findsOneWidget);

    await tester.tap(find.textContaining('/dev/ttyACM0'));
    await tester.pumpAndSettle();
    final chosen = await result.future;
    expect(chosen, isNotNull);
    expect(chosen!.link, usbLink);
  });

  testWidgets('Bluetooth scans only BLE and opens on the saved BLE tab', (
    tester,
  ) async {
    final calls = <String>[];
    final result = await open(
      tester,
      current: bleLink,
      discover: ({required wifi, required usb, required ble}) async {
        calls.add('$wifi,$usb,$ble');
        return [
          LoraCandidate(
            config: bleLink,
            nodeNum: 9,
            detail: bleLink.name,
          ),
        ];
      },
    );

    await tester.tap(find.text('Scan'));
    await tester.pumpAndSettle();
    expect(calls, ['false,false,true']);
    expect(find.textContaining('MSH_Bars-V4'), findsWidgets);

    await tester.tap(find.textContaining('MSH_Bars-V4').first);
    await tester.pumpAndSettle();
    final chosen = await result.future;
    expect(chosen!.link, bleLink);
  });

  testWidgets('an empty or failing scan says no radio was found', (
    tester,
  ) async {
    var fail = false;
    await open(
      tester,
      discover: ({required wifi, required usb, required ble}) async {
        if (fail) throw StateError('bluetooth off');
        return const <LoraCandidate>[];
      },
    );

    await tester.tap(find.text('Bluetooth'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Scan'));
    await tester.pumpAndSettle();
    expect(find.text('No radio found'), findsOneWidget);

    fail = true;
    await tester.tap(find.text('Scan'));
    await tester.pumpAndSettle();
    expect(find.text('No radio found'), findsOneWidget);
  });

  testWidgets('a saved channel offers Disconnect', (tester) async {
    final result = await open(tester, current: usbLink);
    await tester.tap(find.widgetWithText(TextButton, 'Disconnect'));
    await tester.pumpAndSettle();
    final chosen = await result.future;
    expect(chosen, isNotNull);
    expect(chosen!.disconnect, isTrue);
    expect(chosen.link, isNull);
  });

  testWidgets('Cancel returns null without disconnecting', (tester) async {
    final result = await open(tester, current: wifiLink);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(await result.future, isNull);
  });
}

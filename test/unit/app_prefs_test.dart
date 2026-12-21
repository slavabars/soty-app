import 'dart:convert';

import 'package:dtm_app/core/i18n/app_prefs.dart';
import 'package:dtm_app/core/security_limits.dart' show maxEmojiRecents;
import 'package:dtm_app/core/storage/database.dart';
import 'package:dtm_app/core/storage/settings_dao.dart';
import 'package:dtm_app/core/transport/host/host_transport.dart'
    show RelayMode, relayModeSettingsKey;
import 'package:dtm_app/core/transport/lora/lora_link_config.dart';
import 'package:dtm_app/core/transport/lora/lora_transport.dart'
    show LoraMode;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AppPrefs', () {
    test('defaults to english and system theme', () {
      final prefs = AppPrefs();
      expect(prefs.locale, const Locale('en'));
      expect(prefs.theme, SotyTheme.system);
      expect(prefs.theme.toThemeMode(), ThemeMode.system);
      expect(prefs.storeOutgoing, isFalse);
      expect(prefs.batteryPrompted, isFalse);
      expect(prefs.sendOnEnter, isTrue);
      expect(prefs.relayMode, RelayMode.manual);
      expect(prefs.relayShare, isFalse);
      expect(prefs.loraEnabled, isFalse);
      expect(prefs.loraMode, LoraMode.fallback);
      expect(prefs.loraHost, isEmpty);
    });

    test('the first launch picks a supported system language', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final prefs = AppPrefs(
        systemLocales: () => const [Locale('sv'), Locale('ru')],
      )..attach(SettingsDao(db));
      await prefs.load();
      expect(prefs.locale, const Locale('ru'));
    });

    test('an unsupported system language falls back to english', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final prefs = AppPrefs(
        systemLocales: () => const [Locale('sv'), Locale('fi')],
      )..attach(SettingsDao(db));
      await prefs.load();
      expect(prefs.locale, const Locale('en'));
    });

    test('a stored choice wins over the system language', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final dao = SettingsDao(db);
      await dao.set(AppPrefs.localeKey, 'ru');
      final prefs = AppPrefs(
        systemLocales: () => const [Locale('zh')],
      )..attach(dao);
      await prefs.load();
      expect(prefs.locale, const Locale('ru'));
    });

    test('setLocale and setTheme notify and persist', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final dao = SettingsDao(db);
      var notified = 0;
      final prefs = AppPrefs()..attach(dao);
      prefs.addListener(() => notified++);

      await prefs.setLocale(const Locale('ru'));
      expect(prefs.locale, const Locale('ru'));
      expect(await dao.get(AppPrefs.localeKey), 'ru');

      await prefs.setTheme(SotyTheme.dark);
      expect(prefs.theme, SotyTheme.dark);
      expect(prefs.theme.toThemeMode(), ThemeMode.dark);
      expect(await dao.get(AppPrefs.themeKey), 'dark');

      await prefs.setStoreOutgoing(true);
      expect(prefs.storeOutgoing, isTrue);
      expect(await dao.get(AppPrefs.storeOutgoingKey), 'true');

      await prefs.setRelayMode(RelayMode.manual);
      expect(prefs.relayMode, RelayMode.manual);
      expect(await dao.get(relayModeSettingsKey), 'manual');

      await prefs.setRelayShare(true);
      expect(prefs.relayShare, isTrue);
      expect(await dao.get(AppPrefs.relayShareKey), 'true');

      expect(notified, 5);
    });

    test('load restores persisted values', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final dao = SettingsDao(db);
      await dao.set(AppPrefs.localeKey, 'ru');
      await dao.set(AppPrefs.themeKey, 'light');
      await dao.set(AppPrefs.storeOutgoingKey, 'true');
      await dao.set(relayModeSettingsKey, 'manual');
      await dao.set(AppPrefs.relayShareKey, 'true');

      final restored = AppPrefs()..attach(SettingsDao(db));
      await restored.load();
      expect(restored.locale, const Locale('ru'));
      expect(restored.theme, SotyTheme.light);
      expect(restored.storeOutgoing, isTrue);
      expect(restored.relayMode, RelayMode.manual);
      expect(restored.relayShare, isTrue);
    });

    test('LoRa settings notify and survive a restart', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final dao = SettingsDao(db);
      final prefs = AppPrefs()..attach(dao);

      await prefs.setLoraEnabled(true);
      await prefs.setLoraMode(LoraMode.always);
      await prefs.setLoraHost('  192.168.1.100:4403  ');
      expect(await dao.get(AppPrefs.loraEnabledKey), 'true');
      expect(await dao.get(AppPrefs.loraModeKey), 'always');
      expect(await dao.get(AppPrefs.loraHostKey), '192.168.1.100:4403');

      final restored = AppPrefs()..attach(SettingsDao(db));
      await restored.load();
      expect(restored.loraEnabled, isTrue);
      expect(restored.loraMode, LoraMode.always);
      expect(restored.loraHost, '192.168.1.100:4403');
    });

    test('a channel, declines and manual edits are persisted', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final dao = SettingsDao(db);
      final prefs = AppPrefs()..attach(dao);

      final usb = UsbLoraLink.tryCreate(
        vendorId: 0x303A,
        productId: 0x1001,
        portName: '/dev/ttyACM0',
      )!;
      await prefs.setLoraLink(usb);
      expect(prefs.loraHost, isEmpty);
      final restored = AppPrefs()..attach(SettingsDao(db));
      await restored.load();
      expect(restored.loraLink, isA<UsbLoraLink>());

      final wifi = WifiLoraLink.tryCreate(host: '192.168.1.1', port: 4403)!;
      await restored.setLoraLink(wifi);
      expect(restored.loraHost, '192.168.1.1:4403');

      expect(await restored.declineLoraLink('wifi:192.168.1.9:4403'), isTrue);
      expect(
        await restored.declineLoraLink('wifi:192.168.1.9:4403'),
        isFalse,
        reason: 'the same key is remembered once',
      );
      final again = AppPrefs()..attach(SettingsDao(db));
      await again.load();
      expect(again.loraDeclined, ['wifi:192.168.1.9:4403']);

      await again.setLoraHost('10.0.0.2:4403');
      expect(again.loraLink, isA<WifiLoraLink>());
      expect(again.loraDeclined, isEmpty);
      expect(await dao.get(AppPrefs.loraLinkKey), '');
    });

    test('clearing a channel removes both link and legacy host', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final dao = SettingsDao(db);
      final prefs = AppPrefs()..attach(dao);
      final wifi = WifiLoraLink.tryCreate(host: '192.168.1.1', port: 4403)!;
      await prefs.setLoraLink(wifi);
      expect(prefs.loraHost, '192.168.1.1:4403');

      await prefs.setLoraLink(null);
      expect(prefs.loraLink, isNull);
      expect(prefs.loraHost, isEmpty);
      final restored = AppPrefs()..attach(SettingsDao(db));
      await restored.load();
      expect(restored.loraLink, isNull);
      expect(restored.loraHost, isEmpty);
    });

    test('picking a channel drops its old decline mark', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final prefs = AppPrefs()..attach(SettingsDao(db));
      final ble = BleLoraLink.tryCreate(deviceId: 'AA:BB')!;
      await prefs.declineLoraLink(ble.key);
      await prefs.declineLoraLink('wifi:192.168.1.9:4403');
      await prefs.setLoraLink(ble);
      expect(prefs.loraDeclined, isNot(contains(ble.key)));
      expect(prefs.loraDeclined, contains('wifi:192.168.1.9:4403'));
    });

    test('hostile declined-channel JSON is reduced to a clean list', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final dao = SettingsDao(db);
      await dao.set(
        AppPrefs.loraDeclinedKey,
        '["ok:1", 7, "", "${'x' * 600}", "ok:1", "ok:2"]',
      );
      final prefs = AppPrefs()..attach(SettingsDao(db));
      await prefs.load();
      expect(prefs.loraDeclined, ['ok:1', 'ok:2']);
    });

    test('load ignores unknown stored values', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final dao = SettingsDao(db);
      await dao.set(AppPrefs.localeKey, 'sv');
      await dao.set(AppPrefs.themeKey, 'neon');
      await dao.set(relayModeSettingsKey, 'quantum');

      final restored = AppPrefs()..attach(SettingsDao(db));
      await restored.load();
      expect(restored.locale, const Locale('en'));
      expect(restored.theme, SotyTheme.system);
      expect(restored.relayMode, RelayMode.manual);
    });

    test('setBatteryPrompted notifies and persists', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final dao = SettingsDao(db);
      final prefs = AppPrefs()..attach(dao);
      var notified = 0;
      prefs.addListener(() => notified++);

      await prefs.setBatteryPrompted(true);
      expect(prefs.batteryPrompted, isTrue);
      expect(await dao.get(AppPrefs.batteryPromptedKey), 'true');

      expect(notified, 1);
    });

    test('setSendOnEnter notifies and persists', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final dao = SettingsDao(db);
      final prefs = AppPrefs()..attach(dao);
      var notified = 0;
      prefs.addListener(() => notified++);

      await prefs.setSendOnEnter(false);
      expect(prefs.sendOnEnter, isFalse);
      expect(await dao.get(AppPrefs.sendOnEnterKey), 'false');

      expect(notified, 1);
    });

    test('load restores a disabled send-on-enter toggle', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final dao = SettingsDao(db);
      await dao.set(AppPrefs.sendOnEnterKey, 'false');

      final restored = AppPrefs()..attach(SettingsDao(db));
      await restored.load();
      expect(restored.sendOnEnter, isFalse);
    });

    test('load keeps send-on-enter on when the key is absent', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final restored = AppPrefs()..attach(SettingsDao(db));
      await restored.load();
      expect(restored.sendOnEnter, isTrue);
    });

    test('the battery hint starts unseen', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final restored = AppPrefs()..attach(SettingsDao(db));
      await restored.load();
      expect(restored.batteryPrompted, isFalse);
    });

    test('read receipts default on', () {
      expect(AppPrefs().readReceipts, isTrue);
    });

    test('setReadReceipts notifies and persists', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final dao = SettingsDao(db);
      final prefs = AppPrefs()..attach(dao);
      var notified = 0;
      prefs.addListener(() => notified++);

      await prefs.setReadReceipts(false);
      expect(prefs.readReceipts, isFalse);
      expect(await dao.get(AppPrefs.readReceiptsKey), 'false');

      expect(notified, 1);
    });

    test('load restores a disabled read-receipts toggle', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final dao = SettingsDao(db);
      await dao.set(AppPrefs.readReceiptsKey, 'false');

      final restored = AppPrefs()..attach(SettingsDao(db));
      await restored.load();
      expect(restored.readReceipts, isFalse);
    });

    test('load keeps read receipts on when the key is absent', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final restored = AppPrefs()..attach(SettingsDao(db));
      await restored.load();
      expect(restored.readReceipts, isTrue);
    });

    test('load restores a battery hint already shown', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final dao = SettingsDao(db);
      await dao.set(AppPrefs.batteryPromptedKey, 'true');

      final restored = AppPrefs()..attach(SettingsDao(db));
      await restored.load();
      expect(restored.batteryPrompted, isTrue);
    });

    test('unattached prefs still notify but do not persist', () async {
      final prefs = AppPrefs();
      var notified = 0;
      prefs.addListener(() => notified++);
      await prefs.setLocale(const Locale('ru'));
      expect(prefs.locale, const Locale('ru'));
      expect(notified, 1);
    });

    test('emoji recents start empty', () {
      expect(AppPrefs().emojiRecents, isEmpty);
    });

    test('noteEmoji moves to front, dedupes and clamps', () async {
      final prefs = AppPrefs();
      for (var i = 0; i < maxEmojiRecents + 5; i++) {
        await prefs.noteEmoji('e$i');
      }
      expect(prefs.emojiRecents, hasLength(maxEmojiRecents));
      expect(prefs.emojiRecents.first, 'e${maxEmojiRecents + 4}');

      await prefs.noteEmoji('e10');
      expect(prefs.emojiRecents.first, 'e10');
      expect(prefs.emojiRecents.where((e) => e == 'e10'), hasLength(1));
    });

    test('noteEmoji persists and load restores it', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final dao = SettingsDao(db);
      final prefs = AppPrefs()..attach(dao);
      await prefs.noteEmoji('😀');
      await prefs.noteEmoji('🔥');
      expect(prefs.emojiRecents, ['🔥', '😀']);

      final restored = AppPrefs()..attach(SettingsDao(db));
      await restored.load();
      expect(restored.emojiRecents, ['🔥', '😀']);
    });

    test('load turns broken recents JSON into an empty list', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final dao = SettingsDao(db);
      await dao.set(AppPrefs.emojiRecentsKey, 'not json at all');

      final restored = AppPrefs()..attach(SettingsDao(db));
      await restored.load();
      expect(restored.emojiRecents, isEmpty);
    });

    test('load rejects a non-list recents payload', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final dao = SettingsDao(db);
      await dao.set(AppPrefs.emojiRecentsKey, '{"a":1}');

      final restored = AppPrefs()..attach(SettingsDao(db));
      await restored.load();
      expect(restored.emojiRecents, isEmpty);
    });

    test('load drops non-string members and clamps the list', () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      final dao = SettingsDao(db);
      final encoded = jsonEncode([
        1,
        '😀',
        null,
        '',
        for (var i = 0; i < maxEmojiRecents + 5; i++) 'x$i',
      ]);
      await dao.set(AppPrefs.emojiRecentsKey, encoded);

      final restored = AppPrefs()..attach(SettingsDao(db));
      await restored.load();
      expect(restored.emojiRecents, hasLength(maxEmojiRecents));
      expect(restored.emojiRecents.first, '😀');
      expect(restored.emojiRecents, isNot(contains('')));
    });
  });
}
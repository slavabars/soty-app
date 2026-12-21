import 'dart:convert';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';

import '../security_limits.dart'
    show
        maxDeclinedLoraLinks,
        maxEmojiRecents,
        retentionOptionsDays,
        retentionSettingsKey;
import '../storage/settings_dao.dart';
import '../transport/host/host_transport.dart'
    show RelayMode, relayModeSettingsKey;
import '../transport/lora/lora_link_config.dart';
import '../transport/lora/lora_transport.dart' show LoraMode;
import 'soty_l10n.dart';

/// Persisted app preferences: language, color theme and message retention.
class AppPrefs extends ChangeNotifier {
  /// How the first launch picks a language: the first system locale the app
  /// ships, else English. A stored choice always wins over this.
  AppPrefs({
    List<Locale> Function()? systemLocales,
  }) : _systemLocales =
           systemLocales ?? (() => PlatformDispatcher.instance.locales);

  static const String localeKey = 'soty.locale';
  static const String themeKey = 'soty.theme';
  static const String storeOutgoingKey = 'soty.storeOutgoing';
  static const String batteryPromptedKey = 'soty.batteryPrompted';
  static const String sendOnEnterKey = 'soty.sendOnEnter';
  static const String readReceiptsKey = 'soty.readReceipts';
  static const String emojiRecentsKey = 'soty.emojiRecents';
  static const String relayShareKey = 'soty.relayShare';
  static const String loraEnabledKey = 'soty.lora.enabled';
  static const String loraModeKey = 'soty.lora.mode';
  static const String loraHostKey = 'soty.lora.host';
  static const String loraLinkKey = 'soty.lora.link';
  static const String loraDeclinedKey = 'soty.lora.declined';

  final List<Locale> Function() _systemLocales;
  SettingsDao? _settings;
  Locale _locale = supportedLocales.first;
  SotyTheme _theme = SotyTheme.system;
  int _retentionDays = 30;
  bool _storeOutgoing = false;
  bool _batteryPrompted = false;
  bool _sendOnEnter = true;
  bool _readReceipts = true;
  RelayMode _relayMode = RelayMode.manual;
  bool _relayShare = false;
  bool _loraEnabled = false;
  LoraMode _loraMode = LoraMode.fallback;
  String _loraHost = '';
  LoraLinkConfig? _loraLink;
  List<String> _loraDeclined = const [];
  List<String> _emojiRecents = const [];

  Locale get locale => _locale;
  SotyTheme get theme => _theme;

  /// How long (in days) this device keeps its own conversations; 0 keeps
  /// them forever.
  int get retentionDays => _retentionDays;

  /// Whether the device keeps the plaintext of its own sent messages in the
  /// local database so they stay readable after a restart. Off by default.
  bool get storeOutgoing => _storeOutgoing;

  /// Whether the one-time battery-optimization hint was already shown. The
  /// hint is informational: background delivery itself is always on.
  bool get batteryPrompted => _batteryPrompted;

  /// Whether pressing Enter in the composer sends the message instead of
  /// inserting a new line. On by default.
  bool get sendOnEnter => _sendOnEnter;

  /// Whether opening a chat tells the counterpart their messages were read.
  /// On by default; turning it off only stops the outgoing receipts.
  bool get readReceipts => _readReceipts;

  /// How the device handles relays learned from tracker-capable hosts.
  RelayMode get relayMode => _relayMode;

  /// Whether this device offers its public relays to identified peers and
  /// accepts theirs. Off by default: it reveals which relays you use.
  bool get relayShare => _relayShare;

  /// The most recently used emoji, newest first, for the picker's recents row.
  List<String> get emojiRecents => List.unmodifiable(_emojiRecents);

  /// Whether the optional LoRa modem is enabled. Off by default.
  bool get loraEnabled => _loraEnabled;

  /// `off`/`fallback`/`always`; fallback is the safe default.
  LoraMode get loraMode => _loraMode;

  /// `host:port` of the Meshtastic node or the USB gateway. Empty means no
  /// device is configured.
  String get loraHost => _loraHost;

  /// The selected channel (Wi-Fi, USB, BLE later). Falls back to the legacy
  /// `host:port` setting so an upgraded install keeps its radio.
  LoraLinkConfig? get loraLink {
    final saved = _loraLink;
    if (saved != null) return saved;
    return WifiLoraLink.tryParse(_loraHost);
  }

  /// Channels the user declined in the discovery dialog. Bounded; cleared by
  /// editing the channel by hand.
  List<String> get loraDeclined => List.unmodifiable(_loraDeclined);

  /// Binds the persistence backend once the database is open.
  void attach(SettingsDao settings) => _settings = settings;

  Future<void> load() async {
    final settings = _settings;
    if (settings == null) return;
    final localeRaw = await settings.get(localeKey);
    final themeRaw = await settings.get(themeKey);
    final retentionRaw = await settings.get(retentionSettingsKey);
    if (localeRaw != null) {
      for (final candidate in supportedLocales) {
        if (candidate.languageCode == localeRaw) {
          _locale = candidate;
          break;
        }
      }
    } else {
      _locale = _localeFromSystem();
    }
    _theme = SotyTheme.values.firstWhere(
      (t) => t.name == themeRaw,
      orElse: () => SotyTheme.system,
    );
    final parsedRetention = int.tryParse(retentionRaw ?? '');
    if (parsedRetention != null &&
        retentionOptionsDays.contains(parsedRetention)) {
      _retentionDays = parsedRetention;
    }
    final storeOutgoingRaw = await settings.get(storeOutgoingKey);
    _storeOutgoing = storeOutgoingRaw == 'true';
    _batteryPrompted = await settings.get(batteryPromptedKey) == 'true';
    final sendOnEnterRaw = await settings.get(sendOnEnterKey);
    _sendOnEnter = sendOnEnterRaw != 'false';
    final readReceiptsRaw = await settings.get(readReceiptsKey);
    _readReceipts = readReceiptsRaw != 'false';
    final relayModeRaw = await settings.get(relayModeSettingsKey);
    _relayMode = RelayMode.values.firstWhere(
      (mode) => mode.name == relayModeRaw,
      orElse: () => RelayMode.manual,
    );
    _relayShare = await settings.get(relayShareKey) == 'true';
    _loraEnabled = await settings.get(loraEnabledKey) == 'true';
    final loraModeRaw = await settings.get(loraModeKey);
    _loraMode = LoraMode.values.firstWhere(
      (mode) => mode.name == loraModeRaw,
      orElse: () => LoraMode.fallback,
    );
    _loraHost = (await settings.get(loraHostKey) ?? '').trim();
    _loraLink = LoraLinkConfig.decode(await settings.get(loraLinkKey));
    _loraDeclined = _parseLinkKeys(await settings.get(loraDeclinedKey));
    _emojiRecents = _parseRecents(await settings.get(emojiRecentsKey));
    notifyListeners();
  }

  Locale _localeFromSystem() {
    for (final system in _systemLocales()) {
      for (final candidate in supportedLocales) {
        if (candidate.languageCode == system.languageCode) return candidate;
      }
    }
    return supportedLocales.first;
  }

  /// Decodes a stored recents list, tolerating anything hostile or corrupt:
  /// non-JSON, a non-list, non-string members and oversized lists all reduce
  /// to a clean, bounded list of strings.
  /// Decodes a stored declined-channel list with the same hostile-input rules
  /// as the emoji recents: non-JSON, non-list, non-string and oversized values
  /// collapse to a clean bounded list.
  static List<String> _parseLinkKeys(String? raw) {
    if (raw == null || raw.isEmpty || raw.length > 4096) return const [];
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return const [];
    }
    if (decoded is! List) return const [];
    final out = <String>[];
    for (final item in decoded) {
      if (item is! String) continue;
      final clean = item.trim();
      if (clean.isEmpty || clean.length > 512) continue;
      if (!out.contains(clean)) out.add(clean);
      if (out.length >= maxDeclinedLoraLinks) break;
    }
    return out;
  }

  static List<String> _parseRecents(String? raw) {
    if (raw == null) return const [];
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return const [];
    }
    if (decoded is! List) return const [];
    final out = <String>[];
    for (final item in decoded) {
      if (out.length >= maxEmojiRecents) break;
      if (item is String && item.isNotEmpty) out.add(item);
    }
    return out;
  }

  Future<void> setLocale(Locale locale) async {
    _locale = locale;
    notifyListeners();
    await _settings?.set(localeKey, locale.languageCode);
  }

  Future<void> setTheme(SotyTheme theme) async {
    _theme = theme;
    notifyListeners();
    await _settings?.set(themeKey, theme.name);
  }

  /// Persists the own-conversation retention (days, 0 = forever) and notifies
  /// listeners so the pruning policy is re-applied.
  Future<void> setRetentionDays(int days) async {
    _retentionDays = days;
    notifyListeners();
    await _settings?.set(retentionSettingsKey, '$days');
  }

  Future<void> setStoreOutgoing(bool value) async {
    _storeOutgoing = value;
    notifyListeners();
    await _settings?.set(storeOutgoingKey, '$value');
  }

  Future<void> setBatteryPrompted(bool value) async {
    _batteryPrompted = value;
    notifyListeners();
    await _settings?.set(batteryPromptedKey, '$value');
  }

  Future<void> setSendOnEnter(bool value) async {
    _sendOnEnter = value;
    notifyListeners();
    await _settings?.set(sendOnEnterKey, '$value');
  }

  Future<void> setReadReceipts(bool value) async {
    _readReceipts = value;
    notifyListeners();
    await _settings?.set(readReceiptsKey, '$value');
  }

  Future<void> setRelayMode(RelayMode mode) async {
    _relayMode = mode;
    notifyListeners();
    await _settings?.set(relayModeSettingsKey, mode.name);
  }

  Future<void> setRelayShare(bool value) async {
    _relayShare = value;
    notifyListeners();
    await _settings?.set(relayShareKey, '$value');
  }

  Future<void> setLoraEnabled(bool value) async {
    _loraEnabled = value;
    notifyListeners();
    await _settings?.set(loraEnabledKey, '$value');
  }

  Future<void> setLoraMode(LoraMode mode) async {
    _loraMode = mode;
    notifyListeners();
    await _settings?.set(loraModeKey, mode.name);
  }

  Future<void> setLoraHost(String host) async {
    _loraHost = host.trim();
    // A manual edit is a deliberate channel choice: drop any discovered USB
    // channel and the "not now" marks so the user can pick the address again.
    _loraLink = null;
    _loraDeclined = const [];
    notifyListeners();
    await _settings?.set(loraHostKey, _loraHost);
    await _settings?.set(loraLinkKey, '');
    await _settings?.set(loraDeclinedKey, '[]');
  }

  /// Stores a channel picked in Settings or the discovery dialog. A Wi-Fi
  /// channel keeps the `host:port` setting in sync so the editor shows the
  /// same address; clearing or picking USB/BLE clears it.
  Future<void> setLoraLink(LoraLinkConfig? link) async {
    _loraLink = link;
    if (link is WifiLoraLink) {
      _loraHost = link.describe;
    } else {
      _loraHost = '';
    }
    final key = link?.key;
    if (key != null && _loraDeclined.contains(key)) {
      _loraDeclined = _loraDeclined
          .where((declined) => declined != key)
          .toList(growable: false);
      await _settings?.set(loraDeclinedKey, jsonEncode(_loraDeclined));
    }
    notifyListeners();
    await _settings?.set(loraLinkKey, link?.encode() ?? '');
    await _settings?.set(loraHostKey, _loraHost);
  }

  /// Remembers a declined channel, bounded so a hostile responder cannot grow
  /// the list. Returns whether it was added.
  Future<bool> declineLoraLink(String key) async {
    final clean = key.trim();
    if (clean.isEmpty || clean.length > 512) return false;
    if (_loraDeclined.contains(clean)) return false;
    if (_loraDeclined.length >= maxDeclinedLoraLinks) {
      _loraDeclined = _loraDeclined.sublist(1);
    }
    _loraDeclined = [..._loraDeclined, clean];
    notifyListeners();
    await _settings?.set(loraDeclinedKey, jsonEncode(_loraDeclined));
    return true;
  }

  Future<void> clearLoraDeclined() async {
    _loraDeclined = const [];
    notifyListeners();
    await _settings?.set(loraDeclinedKey, '[]');
  }

  /// Records [emoji] as the most recently used one: it moves to the front,
  /// duplicates collapse and the list is trimmed to [maxEmojiRecents].
  Future<void> noteEmoji(String emoji) async {
    if (emoji.isEmpty) return;
    final next = <String>[
      emoji,
      for (final existing in _emojiRecents)
        if (existing != emoji) existing,
    ];
    _emojiRecents = next.length > maxEmojiRecents
        ? next.sublist(0, maxEmojiRecents)
        : next;
    notifyListeners();
    await _settings?.set(emojiRecentsKey, jsonEncode(_emojiRecents));
  }
}

/// Appearance modes offered by the theme selector.
enum SotyTheme { system, light, dark }

extension SotyThemeMode on SotyTheme {
  ThemeMode toThemeMode() => switch (this) {
    SotyTheme.system => ThemeMode.system,
    SotyTheme.light => ThemeMode.light,
    SotyTheme.dark => ThemeMode.dark,
  };
}
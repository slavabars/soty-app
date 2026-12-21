import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'app/soty_core.dart';
import 'app/ui_bridge.dart';
import 'core/background/background_service.dart';
import 'core/build_info.dart';
import 'core/channel.dart';
import 'core/crypto/identity_claim.dart';
import 'core/deep_link_inbox.dart';
import 'core/host/host_link.dart';
import 'core/i18n/app_prefs.dart';
import 'core/i18n/soty_l10n.dart';
import 'core/invite_link.dart';
import 'core/net/lan_relay_discovery.dart';
import 'core/net/lora_discovery.dart';
import 'core/security_limits.dart';
import 'core/soty_route.dart';
import 'core/transport/host/host_transport.dart';
import 'core/update/release_notes.dart';
import 'core/update/update_client.dart';
import 'core/update/update_controller.dart';
import 'features/identity/identity_recovery_screen.dart';
import 'features/identity/identity_screen.dart';
import 'features/identity/onboarding_screen.dart';
import 'features/messenger/chat_screen.dart';
import 'features/messenger/chats_tab.dart';
import 'features/messenger/home_screen.dart';
import 'features/messenger/messenger_controller.dart';
import 'features/settings/app_lock_controller.dart';
import 'features/settings/biometric_auth.dart';
import 'features/settings/lock_screen.dart';
import 'features/settings/lora_suggestion_dialog.dart';
import 'features/settings/settings_screen.dart';

/// Release feed override for the update check, e.g.
/// `--dart-define=SOTY_UPDATE_URL=http://10.0.2.2:8099/latest`. Empty means
/// the project's own GitHub "latest release" endpoint.
const String _updateUrlDefine = String.fromEnvironment('SOTY_UPDATE_URL');

/// Keeps `debugPrint` alive in a release build. Only a hardware test build
/// passes `--dart-define=SOTY_VERBOSE_LOG=true`; a shipped build never does.
const bool _verboseLog = bool.fromEnvironment('SOTY_VERBOSE_LOG');

final ThemeData _lightTheme = ThemeData(
  colorSchemeSeed: Colors.teal,
  useMaterial3: true,
);

final ThemeData _darkTheme = ThemeData(
  colorSchemeSeed: Colors.teal,
  brightness: Brightness.dark,
  useMaterial3: true,
);

void main() {
  // A release build must not write to stdout. During a chunked transfer the
  // transport logs several lines per slice; on desktop stdout is a socket
  // nobody drains, and a full buffer blocks the UI isolate. There is nothing
  // a release user can do with those lines anyway.
  if (kReleaseMode && !_verboseLog) {
    debugPrint = (String? message, {int? wrapWidth}) {};
  }
  WidgetsFlutterBinding.ensureInitialized();
  // The engine can be started by the foreground service with no Activity, so
  // the delivery stack comes up first and widgets are attached later — or
  // never, when the process only has to receive a message.
  final ui = UiBridge()..listen();
  final core = SotyCore();
  unawaited(core.boot());
  unawaited(_runUi(ui, core));
}

Future<void> _runUi(UiBridge ui, SotyCore core) async {
  if (!await ui.probe()) await ui.whenAttached;
  core.attachUi();
  runApp(DtmApp(core: core));
}

/// The widget layer around [SotyCore]: navigation, the app lock, deep links
/// and the update banner. Delivery itself lives in the core, which also runs
/// when no Activity (and therefore no widget tree) exists.
class DtmApp extends StatefulWidget {
  const DtmApp({super.key, required this.core});

  final SotyCore core;

  @override
  State<DtmApp> createState() => _DtmAppState();
}

class _DtmAppState extends State<DtmApp> with WidgetsBindingObserver {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  final GlobalKey<ScaffoldMessengerState> _messengerKey =
      GlobalKey<ScaffoldMessengerState>();
  final GlobalKey<ChatsTabState> _chatsTabKey = GlobalKey<ChatsTabState>();
  AppLockController? _appLock;
  Object? _appLockDao;
  UpdateController? _update;
  ReleaseNotesService? _releaseNotes;
  IdentityClaim? _pendingInvite;
  String? _pendingChatPeer;
  bool _locked = false;
  bool _batteryOfferShown = false;
  bool _loraDialogOpen = false;
  bool _syncing = false;
  bool _syncAgain = false;
  late final DeepLinkInbox _deepLinks = DeepLinkInbox(
    isLocked: () => _locked,
    onRoute: _applyRoute,
  );

  SotyCore get _core => widget.core;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _core.addListener(_onCoreChanged);
    _core.onNotificationTap = _openChatFromNotification;
    _core.onLanRelaysFound = _suggestLanRelays;
    _core.onLoraFound = _suggestLora;
    unawaited(_syncCore());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _core.removeListener(_onCoreChanged);
    _core.onNotificationTap = null;
    _core.onLanRelaysFound = null;
    _core.onLoraFound = null;
    _update?.dispose();
    super.dispose();
  }

  void _onCoreChanged() {
    if (!mounted) return;
    setState(() {});
    unawaited(_syncCore());
  }

  Future<void> _syncCore() async {
    if (_syncing) {
      _syncAgain = true;
      return;
    }
    _syncing = true;
    do {
      _syncAgain = false;
      await _applyCoreState();
    } while (_syncAgain && mounted);
    _syncing = false;
  }

  /// Builds the UI-only controllers once the core has an identity, and
  /// rebuilds them after a restore replaced that identity (and its DAO).
  Future<void> _applyCoreState() async {
    if (!mounted || !_core.ready) return;
    final dao = _core.settingsDao;
    if (dao == null || identical(_appLockDao, dao)) return;
    final appLock = AppLockController(dao, biometric: LocalBiometricAuth());
    await appLock.load();
    if (!mounted) return;
    _update?.dispose();
    final feed = UpdateClient(
      currentVersion: kSotyVersion,
      releaseUrl: _updateUrlDefine.isEmpty
          ? null
          : Uri.tryParse(_updateUrlDefine),
    );
    final update = !kSelfUpdate
        ? null
        : UpdateController(client: feed, settings: dao);
    if (update != null) {
      await update.load();
      unawaited(update.checkIfDue());
    }
    if (!mounted) return;
    setState(() {
      _appLock = appLock;
      _appLockDao = dao;
      _releaseNotes = ReleaseNotesService(feed: feed, settings: dao);
      _update = update;
      _locked = appLock.isEnabled;
    });
    if (appLock.recoveredFromCorruptVerifier) {
      _showSnack(SotyL10n.forLocale(_core.prefs.locale, appLockResetNotice));
    }
    final firstReady = !_batteryOfferShown;
    _batteryOfferShown = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (firstReady) {
        unawaited(_maybeOfferBatteryPermission());
        unawaited(_checkDeepLink());
      }
      final pending = _core.takePendingChatPeer();
      if (pending != null) _openChatFromNotification(pending);
    });
  }

  /// One short, dismissible hint, not a modal: Android can hold messages back
  /// until Soty is exempt from battery optimization. Background delivery is on
  /// regardless; the hint only offers the exemption, once per install.
  Future<void> _maybeOfferBatteryPermission() async {
    if (!mounted ||
        defaultTargetPlatform != TargetPlatform.android ||
        _core.prefs.batteryPrompted) {
      return;
    }
    final background = BackgroundService();
    final exempt = await background.isIgnoringBatteryOptimizations();
    await _core.prefs.setBatteryPrompted(true);
    if (exempt || !mounted) return;
    final messenger = _messengerKey.currentState;
    if (messenger == null) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          SotyL10n.forLocale(
            _core.prefs.locale,
            'Android may delay messages. Allow Soty to run without battery '
            'restrictions.',
          ),
        ),
        duration: const Duration(seconds: 10),
        action: SnackBarAction(
          label: SotyL10n.forLocale(_core.prefs.locale, 'Allow'),
          onPressed: () =>
              unawaited(background.requestIgnoreBatteryOptimizations()),
        ),
      ),
    );
  }

  /// A `soty://` link delivered to the already-running app (`singleTop` plus
  /// `flutter_deeplinking_enabled` turn a new intent into a pushed route).
  /// The default implementation rebuilds the route from its path only, which
  /// would drop the `soty:` scheme, so the raw URI is used here.
  @override
  Future<bool> didPushRouteInformation(
    RouteInformation routeInformation,
  ) async {
    final uri = routeInformation.uri;
    if (isSotyRoute(uri)) {
      await _handleRoute(uri.toString());
      return true;
    }
    return super.didPushRouteInformation(routeInformation);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Backgrounded, no chat is on screen even though the widget is still
    // mounted: its messages must stay unread and raise a banner.
    final messenger = _core.messenger;
    if (messenger != null) {
      unawaited(messenger.setForeground(state == AppLifecycleState.resumed));
    }
    _core.setForeground(state == AppLifecycleState.resumed);
    if (state == AppLifecycleState.paused) {
      // START_STICKY covers a kill, but a user or an OEM cleaner can stop the
      // service outright; going to the background is the last moment the app
      // is allowed to start it again.
      if (_core.ready) unawaited(BackgroundService().start());
    }
    if (state == AppLifecycleState.resumed) {
      // A new Wi-Fi network may hold a relay or a LoRa node, the LAN addresses
      // may have changed, and who is online is worth refreshing now.
      unawaited(_core.onResume());
      // Coming back is a natural moment to notice a release; the daily gate
      // inside the controller keeps it to one request per day.
      final update = _update;
      if (update != null) unawaited(update.checkIfDue());
    }
    final appLock = _appLock;
    if (state != AppLifecycleState.resumed ||
        appLock == null ||
        !appLock.isEnabled ||
        _locked ||
        _core.messenger == null) {
      return;
    }
    final lastBio = appLock.lastBiometricUnlockAt;
    final justUnlocked =
        lastBio != null &&
        DateTime.now().difference(lastBio).inMilliseconds <
            biometricResumeLockGraceMs;
    if (justUnlocked) return;
    _navigatorKey.currentState?.popUntil((route) => route.isFirst);
    setState(() => _locked = true);
  }

  /// Reads the `soty://invite?claim=...` route (and `soty://host` relay-host
  /// links) the engine delivered and queues the result for the UI.
  Future<void> _checkDeepLink() async {
    final route = WidgetsBinding.instance.platformDispatcher.defaultRouteName;
    await _handleRoute(route);
  }

  /// Accepts a `soty://` deep-link route, whether the platform launched the
  /// app with it or the user tapped one inside a message body. While the app
  /// lock is up the route is held and replayed after the unlock, so a link can
  /// never add a relay host or open a chat behind the lock.
  Future<void> _handleRoute(String route) => _deepLinks.submit(route);

  /// Applies an accepted route. Routes that are not one of our links are
  /// ignored.
  Future<void> _applyRoute(String route) async {
    final messenger = _core.messenger;
    if (messenger == null) return;
    debugPrint('Soty deep link route: $route');

    final HostEndpoint? hostEndpoint;
    try {
      hostEndpoint = HostLink.fromRoute(route);
    } on FormatException {
      _showInviteError('Invalid relay host link');
      return;
    }
    if (hostEndpoint != null) {
      // A relay link is an external intent: any page or app can launch it.
      // Require a pinned identity and explicit user consent before a hostile
      // link can add and dial an endpoint.
      if (hostEndpoint.edPubKey == null) {
        _showInviteError('Relay link must include a pinned key');
        return;
      }
      if (!mounted) return;
      final endpoint = hostEndpoint;
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Add relay host?'),
          content: Text(
            '${endpoint.addr}\n\n'
            'Identity: ${endpoint.edPubKey}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Add'),
            ),
          ],
        ),
      );
      final host = _findHostTransport(messenger);
      if (approved != true) {
        // A declined invitation is remembered so the relay manager can show
        // it and the same address is never suggested again automatically.
        await host?.declineHost(endpoint);
        return;
      }
      if (host == null) return;
      final added = await host.addHost(endpoint);
      if (mounted) {
        _showInviteError(
          added ? 'Relay host added' : 'Relay host list is full',
        );
      }
      return;
    }

    final String? raw;
    try {
      raw = InviteLink.claimFromRoute(route);
    } on FormatException {
      _showInviteError('Invalid invite link');
      return;
    }
    if (raw == null) return;
    final IdentityClaim claim;
    try {
      claim = IdentityClaim.decode(raw);
    } on FormatException {
      _showInviteError('Invalid invite link');
      return;
    }
    final status = await claim.check();
    if (!mounted) return;
    if (status != ClaimStatus.valid) {
      _showInviteError('Insecure or expired invite');
      return;
    }
    setState(() => _pendingInvite = claim);
    if (mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_flushPendingInvite());
      });
    }
  }

  HostTransport? _findHostTransport(MessengerController messenger) {
    for (final transport in messenger.transports) {
      if (transport is HostTransport) return transport;
    }
    return null;
  }

  /// Hands the queued invite to the chat list once it is mounted; re-queues
  /// while the app lock is still covering the screen.
  Future<void> _flushPendingInvite() async {
    final claim = _pendingInvite;
    final chatsState = _chatsTabKey.currentState;
    if (claim == null || chatsState == null || !mounted) return;
    setState(() => _pendingInvite = null);
    // A link can be tapped inside a chat, so the invite must not open a second
    // copy of a chat on top of the one already on screen: return to the root
    // first and open the target conversation from the chat list.
    _navigatorKey.currentState?.popUntil((route) => route.isFirst);
    await chatsState.openInvite(claim);
  }

  void _showInviteError(String message) {
    if (!mounted) return;
    _showSnack(SotyL10n.forLocale(_core.prefs.locale, message));
  }

  void _showSnack(String text) {
    _messengerKey.currentState?.showSnackBar(SnackBar(content: Text(text)));
  }

  /// Opens (or queues behind the app lock) the chat for a tapped notification.
  void _openChatFromNotification(String peerPubKey) {
    final messenger = _core.messenger;
    if (!mounted || messenger == null) return;
    if (_locked) {
      _pendingChatPeer = peerPubKey;
      return;
    }
    _navigatorKey.currentState?.push(
      MaterialPageRoute<void>(
        builder: (_) => ChatScreen(
          conversationId: peerPubKey,
          messenger: messenger,
          prefs: _core.prefs,
          onSotyLink: _handleRoute,
        ),
      ),
    );
  }

  void _flushPendingChatPeer() {
    final peer = _pendingChatPeer;
    if (peer == null || !mounted) return;
    _pendingChatPeer = null;
    _openChatFromNotification(peer);
  }

  /// Offers the verified LoRa channels. "Connect" saves the chosen channel and
  /// restarts the transport; "Not now" remembers every shown channel so the
  /// same nodes are not suggested again until the user edits the channel.
  Future<void> _suggestLora(List<LoraCandidate> found) async {
    if (_loraDialogOpen || !mounted) return;
    final context = _navigatorKey.currentContext;
    if (context == null) return;
    _loraDialogOpen = true;
    try {
      final chosen = await showLoraSuggestionDialog(
        context,
        candidates: found,
        current: _core.prefs.loraLink,
      );
      if (!mounted) return;
      if (chosen != null) {
        debugPrint(
          'Soty LoRa channel selected: ${chosen.kindKey} ${chosen.describe}',
        );
        await _core.prefs.setLoraLink(chosen);
        await _core.applyLoraSettings();
      } else {
        for (final candidate in found) {
          await _core.prefs.declineLoraLink(candidate.key);
        }
      }
    } finally {
      _loraDialogOpen = false;
    }
  }

  /// Offers the first relay discovered on this network. "Connect" pins and
  /// adds it; "Not now" records a decline so it is never suggested again.
  Future<void> _suggestLanRelays(
    HostTransport host,
    List<LanRelayCandidate> found,
  ) async {
    final context = _navigatorKey.currentContext;
    if (context == null || !mounted || found.isEmpty) return;
    final candidate = found.first;
    final locale = _core.prefs.locale;
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          SotyL10n.forLocale(locale, 'Relay found on your network'),
        ),
        content: Text(
          '${candidate.addr}\n\nIdentity: ${candidate.endpoint.edPubKey}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(SotyL10n.forLocale(locale, 'Not now')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(SotyL10n.forLocale(locale, 'Connect')),
          ),
        ],
      ),
    );
    if (approved == true) {
      await host.addHost(candidate.endpoint);
    } else {
      await host.declineHost(candidate.endpoint);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_core, _core.prefs]),
      builder: (context, _) {
        return MaterialApp(
          title: 'Soty',
          debugShowCheckedModeBanner: false,
          navigatorKey: _navigatorKey,
          scaffoldMessengerKey: _messengerKey,
          locale: _core.prefs.locale,
          supportedLocales: supportedLocales,
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: _lightTheme,
          darkTheme: _darkTheme,
          themeMode: _core.prefs.theme.toThemeMode(),
          builder: (context, child) => SotyL10n(
            locale: _core.prefs.locale,
            child: child ?? const SizedBox.shrink(),
          ),
          home: _buildHome(),
        );
      },
    );
  }

  Widget _buildHome() {
    final prefs = _core.prefs;
    if (_core.identityUnavailable) {
      return IdentityRecoveryScreen(
        onRetry: () async {
          await _core.retry();
        },
        onStartOver: () async {
          await _core.startOver();
        },
      );
    }
    final bootError = _core.error;
    if (bootError != null) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              SotyL10n.forLocale(
                prefs.locale,
                'Failed to start Soty:\n{error}',
                {'error': '$bootError'},
              ),
            ),
          ),
        ),
      );
    }
    if (_core.needsOnboarding) {
      final identity = _core.identity;
      if (identity == null) {
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      return OnboardingScreen(
        identity: identity,
        onContinue: () => unawaited(_core.finishOnboarding()),
      );
    }
    final messenger = _core.messenger;
    final keyPair = _core.keyPair;
    final identity = _core.identity;
    if (messenger == null || keyPair == null || identity == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final appLock = _appLock;
    if (appLock == null) {
      // The delivery stack is ready but the lock settings are still loading;
      // Settings needs a controller, so show the gate instead of a crash.
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_locked) {
      return LockScreen(
        appLock: appLock,
        onUnlocked: () {
          setState(() => _locked = false);
          _flushPendingChatPeer();
          unawaited(_deepLinks.release());
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) unawaited(_flushPendingInvite());
          });
        },
      );
    }
    return HomeScreen(
      messenger: messenger,
      prefs: prefs,
      chatsTabKey: _chatsTabKey,
      update: _update,
      onSotyLink: _handleRoute,
      onIdentity: () {
        _navigatorKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => IdentityScreen(
              identity: identity,
              messenger: messenger,
              transports: _core.transports,
            ),
          ),
        );
      },
      onSettings: () {
        _navigatorKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => SettingsScreen(
              identity: identity,
              messenger: messenger,
              appLock: _appLock!,
              settingsDao: _core.settingsDao,
              update: _update,
              releaseNotes: _releaseNotes,
              p2pTransport: _core.p2p,
              meshTransport: _core.mesh,
              loraTransport: _core.lora,
              loraTransportOf: () => _core.lora,
              onLoraSettingsChanged: _core.applyLoraSettings,
              onLoraActivated: () async {
                _core.resetLoraScan();
                await _core.checkLora(usb: true, ble: true, force: true);
              },
              onFindLora: () async {
                _core.resetLoraScan();
                await _core.checkLora(usb: true, ble: true, force: true);
              },
              discoverLora: _core.discoverLora,
              notifications: _core.notificationService,
              prefs: prefs,
              onIdentityRestored: _core.restart,
            ),
          ),
        );
      },
    );
  }
}

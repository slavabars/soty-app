import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:usb_serial/usb_serial.dart' as usb;

import '../core/background/background_service.dart';
import '../core/backup/backup_crypto.dart';
import '../core/backup/backup_service.dart';
import '../core/crypto/hex.dart';
import '../core/crypto/identity_claim.dart';
import '../core/crypto/keypair.dart';
import '../core/host/host_link.dart';
import '../core/host/relay_share.dart';
import '../core/i18n/app_prefs.dart';
import '../core/i18n/soty_l10n.dart';
import '../core/net/lan_addrs.dart';
import '../core/net/lan_relay_discovery.dart';
import '../core/net/lan_relay_watcher.dart';
import '../core/net/lora_discovery.dart';
import '../core/net/lora_watcher.dart';
import '../core/net/optional_bind.dart';
import '../core/notifications/chat_notifications.dart';
import '../core/notifications/local_notifications.dart';
import '../core/security_limits.dart';
import '../core/storage/conversation_dao.dart';
import '../core/storage/database.dart';
import '../core/storage/identity_dao.dart';
import '../core/storage/identity_reset.dart';
import '../core/storage/media_dao.dart';
import '../core/storage/message_dao.dart';
import '../core/storage/peer_dao.dart';
import '../core/storage/pruned_roots_dao.dart';
import '../core/storage/secure_identity_store.dart';
import '../core/storage/settings_dao.dart';
import '../core/sync/envelope_processor.dart';
import '../core/transport/host/default_relay.dart';
import '../core/transport/host/host_transport.dart';
import '../core/transport/lora/lora_link_config.dart';
import '../core/transport/lora/lora_transport.dart';
import '../core/transport/lora/meshtastic_ble_link.dart';
import '../core/transport/lora/meshtastic_tcp_link.dart';
import '../core/transport/lora/serial_link.dart';
import '../core/transport/mesh/mesh_transport.dart';
import '../core/transport/p2p/p2p_transport.dart';
import '../core/transport/transport.dart';
import '../features/identity/identity_controller.dart';
import '../features/messenger/messenger_controller.dart';
import '../models/message_payload.dart';
import '../models/peer.dart';

const String _bootstrapHostDefine = String.fromEnvironment(
  'SOTY_BOOTSTRAP_HOST',
);

/// Multiaddr advertised to trackers (what peers can dial us at), e.g.
/// `--dart-define=SOTY_ADVERTISE_ADDR=/ip4/10.0.2.2/tcp:5010`.
const String _advertiseAddrDefine = String.fromEnvironment(
  'SOTY_ADVERTISE_ADDR',
);

/// Development LoRa modem endpoint, e.g.
/// `--dart-define=SOTY_LORA_HOST=10.0.2.2:14403` for the fake node or
/// `SOTY_LORA_HOST=192.168.1.100:4403` for a real Heltec. Empty keeps the
/// radio off.
const String _loraHostDefine = String.fromEnvironment('SOTY_LORA_HOST');

/// Debug-only isolation for the fake-node e2e: register only the LoRa
/// transport, so a message cannot be accepted by p2p, mesh or a relay first.
/// Production builds leave this false.
const bool _loraOnly = bool.fromEnvironment('SOTY_LORA_ONLY');

/// Development override for the USB serial link: `SOTY_LORA_USB=true` uses a
/// Heltec V3/V4 on the local USB bus instead of a Wi-Fi TCP endpoint. The
/// optional `SOTY_LORA_USB_DEVICE` pins one tty path.
const bool _loraUsb = bool.fromEnvironment('SOTY_LORA_USB');
const String _loraUsbDevice = String.fromEnvironment('SOTY_LORA_USB_DEVICE');

/// Where the whole delivery stack is: the database and identity it needs
/// before it can run, and the error that stopped it.
enum SotyStatus { booting, ready, onboarding, identityUnavailable, error }

/// The transport, storage, crypto and notification stack, with no widgets.
///
/// A Flutter engine can be started by the foreground service before (or
/// without) an Activity, so everything a message needs to arrive — identity,
/// transports, decryption and notifications — has to work without a UI. The
/// UI attaches later and only adds navigation, dialogs and the app lock;
/// [attachUi] starts the parts that genuinely need a screen (LAN/LoRa
/// suggestions) and registers the callbacks below.
class SotyCore extends ChangeNotifier {
  SotyCore({AppDatabase? database, SecureIdentityStore? secureIdentityStore})
    : _database = database,
      _secureIdentityStore = secureIdentityStore;

  final AppDatabase? _database;
  final SecureIdentityStore? _secureIdentityStore;

  SotyStatus status = SotyStatus.booting;

  /// The error that put [status] into [SotyStatus.error].
  Object? error;

  final AppPrefs prefs = AppPrefs();
  AppDatabase? db;
  DtmKeyPair? keyPair;
  IdentityController? identity;
  MessengerController? messenger;
  SettingsDao? settingsDao;
  P2PTransport? p2p;
  MeshTransport? mesh;
  HostTransport? host;
  LoraTransport? lora;
  LocalNotificationService? notificationService;
  ChatNotifications? chatNotifications;
  final List<Transport> transports = [];
  final LanAddrs lanAddrs = LanAddrs();

  /// Whether the UI is on screen. Set by [attachUi]; false while the core is
  /// running for the foreground service only.
  bool uiAttached = false;

  /// Called when the user taps a notification. Without a UI the peer key is
  /// kept in [pendingChatPeer] and delivered by [takePendingChatPeer].
  void Function(String peerPubKey)? onNotificationTap;

  /// LAN relay and LoRa suggestions need a dialog; in headless mode the hooks
  /// are null and the discovery passes are not started at all.
  Future<void> Function(HostTransport host, List<LanRelayCandidate> found)?
      onLanRelaysFound;
  Future<void> Function(List<LoraCandidate> found)? onLoraFound;

  String? pendingChatPeer;

  // Cancelled by _stop; the field keeps the tap stream alive between boots.
  // ignore: cancel_subscriptions
  StreamSubscription<String>? _tapSub;
  Future<void> _firstPrune = Future<void>.value();
  Timer? _pruneTimer;
  Timer? _lanRefreshTimer;
  Timer? _presenceTimer;
  LanRelayWatcher? _lanWatcher;
  LoraWatcher? _loraWatcher;
  LoraDiscovery? _loraDiscovery;
  // ignore: cancel_subscriptions
  StreamSubscription<usb.UsbEvent>? _usbSub;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  DateTime? _lastLoraScan;
  bool _loraInitialScanDone = false;
  Future<void> _loraScanChain = Future<void>.value();
  bool _foreground = false;
  bool _uiFeaturesStarted = false;

  bool get ready => status == SotyStatus.ready;

  /// Completes when the first retention pass of this boot finished. The app
  /// itself never waits on it; tests and diagnostics use it to avoid closing
  /// the database under an in-flight prune.
  Future<void> get firstPrune => _firstPrune;

  bool get needsOnboarding => status == SotyStatus.onboarding;

  bool get identityUnavailable =>
      status == SotyStatus.identityUnavailable;

  /// Opens the database, loads the identity and brings the stack up. Also
  /// called after an onboarding or a restore replaced the identity.
  ///
  /// [startTransports] is false in tests: everything else (storage, identity,
  /// notification wiring) is exercised without binding a socket.
  Future<void> boot({bool startTransports = true}) async {
    status = SotyStatus.booting;
    error = null;
    try {
      final dir = await _dataDir();
      final db = _database ?? await AppDatabase.open(dir.path);
      this.db = db;
      final identity = IdentityController(
        IdentityDao(db, secureStore: _secureIdentityStore),
      );
      try {
        await identity.load();
      } on IdentityUnavailableException catch (error) {
        // A restore without the Keystore key: the history is unreadable and
        // nothing in the app can repair it. Offer restore-or-start-over.
        debugPrint('Soty identity unavailable: $error');
        await db.close();
        this.db = null;
        status = SotyStatus.identityUnavailable;
        await _stopDeliveryService();
        notifyListeners();
        return;
      }
      this.identity = identity;
      if (identity.keyPair == null) {
        status = SotyStatus.onboarding;
        await _stopDeliveryService();
        notifyListeners();
        return;
      }
      await _startMessaging(db, identity, startTransports: startTransports);
      status = SotyStatus.ready;
    } catch (e, stack) {
      debugPrint('Soty bootstrap failed: $e\n$stack');
      error = e;
      status = SotyStatus.error;
    }
    notifyListeners();
  }

  /// Rebuilds every controller around the identity a restore just wrote.
  ///
  /// A restore replaces the seeds, so the running controller still holds the
  /// old key pair and transports authenticated with it. Stopping them and
  /// re-running the bootstrap is the only way to guarantee nothing keeps
  /// signing with the replaced identity.
  Future<void> restart() async {
    await _stop();
    status = SotyStatus.booting;
    notifyListeners();
    await boot();
  }

  Future<void> retry() async {
    await _stop();
    status = SotyStatus.booting;
    await boot();
  }

  /// Erases the unreadable identity together with the local database and
  /// media, then bootstraps into onboarding, where a Soty backup file can be
  /// restored.
  Future<void> startOver() async {
    await _stop();
    status = SotyStatus.booting;
    notifyListeners();
    final dir = await _dataDir();
    await eraseLocalIdentityData(
      support: dir,
      secure: PlatformSecureIdentityStore(),
    );
    await boot();
  }

  /// Completes onboarding once the user picked a name: the identity exists,
  /// the history is empty, and the stack can come up.
  Future<void> finishOnboarding() async {
    final db = this.db;
    final identity = this.identity;
    if (db == null || identity == null) return;
    if (identity.keyPair == null) return;
    await _startMessaging(db, identity);
    status = SotyStatus.ready;
    notifyListeners();
  }

  /// Starts the features that need a screen. Idempotent: a boot that finished
  /// before the UI appeared calls this from the end of [_startMessaging].
  void attachUi() {
    final firstAttach = !uiAttached;
    uiAttached = true;
    if (firstAttach) {
      // The permission prompt needs an Activity; a boot-started service has
      // none. Asking on the first attach is the same moment the old code did.
      final service = notificationService;
      if (service != null) unawaited(service.handleUiAttached());
    }
    _startUiFeatures();
  }

  void detachUi() {
    uiAttached = false;
  }

  String? takePendingChatPeer() {
    final peer = pendingChatPeer;
    pendingChatPeer = null;
    return peer;
  }

  /// The app moved between foreground and background. Presence probing is the
  /// only cadence that depends on it.
  void setForeground(bool value) {
    if (_foreground == value) return;
    _foreground = value;
    final p2p = this.p2p;
    if (p2p != null) _startPresenceRefresh(p2p);
  }

  /// Everything a resume needs: a new Wi-Fi network may have a relay and a
  /// LoRa node, the LAN addresses may have changed, and who is online is
  /// worth refreshing now instead of waiting for the next message.
  Future<void> onResume() async {
    await refreshLanAddrs();
    await checkLanRelays();
    await checkLora(usb: true, ble: true, force: true, throttle: true);
    final p2p = this.p2p;
    if (p2p != null) await p2p.refreshPresence();
  }

  void _startUiFeatures() {
    if (_uiFeaturesStarted || !ready) return;
    _uiFeaturesStarted = true;
    unawaited(_startLanWatcher());
    _startLoraWatcher();
    if (prefs.loraEnabled && prefs.loraLink == null) {
      // First start after the user enabled the radio without a channel: look
      // once, after the first frame, so the dialog has a context.
      unawaited(
        Future<void>.delayed(
          const Duration(seconds: 2),
          () {
            if (!_loraInitialScanDone) {
              unawaited(checkLora(usb: true, ble: true, force: true));
            }
          },
        ),
      );
    }
  }

  Future<void> _startMessaging(
    AppDatabase db,
    IdentityController identity, {
    bool startTransports = true,
  }) async {
    final keyPair = identity.keyPair!;
    this.keyPair = keyPair;

    final messageDao = MessageDao(db);
    final peerDao = PeerDao(db);
    final prunedRootsDao = PrunedRootsDao(db);
    final settingsDao = SettingsDao(db);
    final conversationDao = ConversationDao(db);
    final mediaDao = MediaDao(db);
    this.settingsDao = settingsDao;
    prefs.attach(settingsDao);
    await prefs.load();

    final maxActiveRaw = await settingsDao.get('soty.maxActivePeers');
    final maxActivePeers =
        int.tryParse(maxActiveRaw ?? '')?.clamp(1, maxActivePeersCeiling) ??
        maxActivePeersDefault;

    final processor = EnvelopeProcessor(identity: keyPair, dao: messageDao);

    final edPub = await keyPair.ed25519PublicKeyHex;
    final xPub = await keyPair.x25519PublicKeyHex;
    final displayName = identity.displayName;

    final mesh = MeshTransport(isKnownPeer: (id) => peerDao.hasPubKey(id));
    this.mesh = mesh;
    final myClaim = await IdentityClaim.forIdentity(
      identity: keyPair,
      displayName: displayName,
    );
    final p2p = P2PTransport(
      ed25519SeedHex: await keyPair.ed25519SeedHex,
      myClaim: myClaim,
      selfAddrs: _advertiseAddrs,
      maxActivePeers: maxActivePeers,
    );
    final host = HostTransport(
      settings: settingsDao,
      lastTimestamp: () => messageDao.latestInboundTimestamp(xPub, edPub),
      peerIdProvider: () => p2p.localPeerId ?? '',
      advertiseAddrs: _advertiseAddrs,
      peerImport: p2p,
      peerCount: () => p2p.knownPeers.length,
      bootstrapHost: _bootstrapHost,
      retiredHosts: kRetiredRelayHosts,
    );
    this.host = host;
    List<SharedRelay> shareableRelays() {
      final current = this.host;
      if (current == null) return const <SharedRelay>[];
      return [
        for (final endpoint in current.shareableHosts)
          if (endpoint.edPubKey != null)
            SharedRelay(
              addr: endpoint.addr,
              edPubKey: endpoint.edPubKey!,
              lastOkMs:
                  current.usedAt(endpoint.addr)?.millisecondsSinceEpoch ?? 0,
            ),
      ];
    }

    Future<void> importRelays(String from, List<SharedRelay> relays) async {
      final current = this.host;
      if (current == null) {
        debugPrint('[relay-share] dropped: host transport not ready');
        return;
      }
      final added = await current.importSharedRelays(from, relays);
      debugPrint(
        '[relay-share] imported=$added of ${relays.length} '
        'from=${from.length} chars shared=${current.sharedHosts.length}',
      );
    }

    p2p.relayShareEnabled = () => prefs.relayShare;
    p2p.relayShareSource = shareableRelays;
    p2p.onRelayList = importRelays;
    mesh.relayShareEnabled = () => prefs.relayShare;
    mesh.relayShareSource = shareableRelays;
    mesh.onRelayList = (sender, relays) => unawaited(
      importRelays(sender, relays),
    );
    _lanWatcher = LanRelayWatcher(
      host: host,
      discover: LanRelayDiscovery().discover,
      onFound: (found) async {
        final handler = onLanRelaysFound;
        if (handler != null) await handler(host, found);
      },
    );
    final loraTransport = _createLoraTransport();
    if (loraTransport != null) lora = loraTransport;
    final onlyLora = _loraOnly && loraTransport != null;

    if (!onlyLora) {
      processor.registerTransport(mesh);
      processor.registerTransport(p2p);
      processor.registerTransport(host);
      transports.add(mesh);
      transports.add(p2p);
      transports.add(host);
    }
    if (loraTransport != null) {
      processor.registerTransport(loraTransport);
      transports.add(loraTransport);
    }

    if (startTransports) {
      // Transports are best-effort: unsupported platforms stay offline.
      if (!onlyLora) {
        try {
          await mesh.start(
            myEdPubKey: edPub,
            myXPubKey: xPub,
            displayName: displayName,
          );
        } catch (e, stack) {
          debugPrint('mesh transport unavailable: $e\n$stack');
        }
        try {
          await p2p.start(
            myEdPubKey: edPub,
            myXPubKey: xPub,
            displayName: displayName,
          );
          debugPrint('Soty p2p ready: peerId ${p2p.localPeerId}');
        } catch (e, stack) {
          debugPrint('p2p transport unavailable: $e\n$stack');
        }
        await lanAddrs.refresh();
        try {
          await host.start(
            myEdPubKey: edPub,
            myXPubKey: xPub,
            displayName: displayName,
          );
        } catch (e, stack) {
          debugPrint('host transport unavailable: $e\n$stack');
        }
      }
      if (loraTransport != null &&
          (_loraUsb ||
              _loraHostDefine.isNotEmpty ||
              prefs.loraEnabled)) {
        try {
          await loraTransport.start(
            myEdPubKey: edPub,
            myXPubKey: xPub,
            displayName: displayName,
          );
          debugPrint('Soty LoRa configured: ${loraTransport.link.describe}');
        } catch (e, stack) {
          debugPrint('lora transport unavailable: $e\n$stack');
        }
      }
      if (!onlyLora) _startLanRefresh();
    }

    final messenger = MessengerController(
      processor: processor,
      dao: messageDao,
      peerDao: peerDao,
      conversationDao: conversationDao,
      prunedRootsDao: prunedRootsDao,
      mediaDao: mediaDao,
      identity: keyPair,
      transports: transports,
      storeOutgoing: () => prefs.storeOutgoing,
      readReceipts: () => prefs.readReceipts,
      myDisplayName: () => identity.displayName,
    );
    this.messenger = messenger;
    this.p2p = p2p;
    await messenger.init();
    messenger.startListening();
    if (startTransports && !onlyLora) _startPresenceRefresh(p2p);

    _registerDevExtensions(messenger);
    _startNotifications(messenger, processor);
    await _startDeliveryService();
    _startPruning(messenger);
    if (uiAttached) _startUiFeatures();
  }

  /// Background delivery is not optional: Soty has no push channel, so the
  /// foreground service is the only way a message reaches the device while
  /// the app is not on screen.
  Future<void> _startDeliveryService() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await BackgroundService().start();
    } catch (e, stack) {
      debugPrint('background service unavailable: $e\n$stack');
    }
  }

  Future<void> _stopDeliveryService() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await BackgroundService().stop();
    } catch (e, stack) {
      debugPrint('background service unavailable: $e\n$stack');
    }
  }

  void _startNotifications(
    MessengerController messenger,
    EnvelopeProcessor processor,
  ) {
    final service = LocalNotificationService();
    notificationService = service;
    unawaited(
      service
          .initialize(
            actionLabel: SotyL10n.forLocale(prefs.locale, 'Open'),
            requestPermission: uiAttached,
          )
          .onError((Object error, StackTrace stack) {
        debugPrint('notifications unavailable: $error\n$stack');
      }),
    );
    final chatNotifications = ChatNotifications(
      service: service,
      onDecrypted: () => processor.onDecrypted,
      resolvePeerPubKey: (ed) => messenger.peerByEdPubKey(ed)?.pubKey ?? ed,
      resolveTitle: (ed) {
        final peer = messenger.peerByEdPubKey(ed);
        if (peer?.displayName.isNotEmpty == true) return peer!.displayName;
        return _shortenKey(ed);
      },
      resolveLocalName: (ed) {
        final peer = messenger.peerByEdPubKey(ed);
        return peer?.displayName;
      },
      resolveGroup: messenger.groupTarget,
      isConversationVisible: (peerPubKey) =>
          messenger.visibleConversationId == peerPubKey,
      encryptedBody: SotyL10n.forLocale(prefs.locale, 'Encrypted message'),
      mediaBody: (kind) => SotyL10n.forLocale(
        prefs.locale,
        kind == MediaKind.voice
            ? 'Voice message'
            : kind == MediaKind.video
                ? 'Video'
                : kind == MediaKind.file
                    ? 'File'
                    : 'Photo',
      ),
    );
    chatNotifications.start();
    _tapSub = service.onNotificationTap.listen((peerPubKey) {
      final handler = onNotificationTap;
      if (handler == null) {
        pendingChatPeer = peerPubKey;
        return;
      }
      handler(peerPubKey);
    });
    messenger.onConversationRead = (conversationId) =>
        unawaited(chatNotifications.cancel(conversationId));
    this.chatNotifications = chatNotifications;
  }

  void _startPruning(MessengerController controller) {
    Future<void> run() async {
      try {
        await controller.reapplyRetention(retentionDays: prefs.retentionDays);
      } catch (e, stack) {
        debugPrint('Pruning failed: $e\n$stack');
      }
    }

    _firstPrune = run();
    unawaited(_firstPrune);
    _pruneTimer = Timer.periodic(
      const Duration(hours: 24),
      (_) => unawaited(run()),
    );
  }

  /// Re-enumerates the local LAN addresses and, when the set changed,
  /// announces the new list to every relay so its peer list is fresh.
  Future<void> refreshLanAddrs() async {
    final host = this.host;
    final before = lanAddrs.current;
    await lanAddrs.refresh();
    if (host == null || _sameAddrSet(before, lanAddrs.current)) return;
    try {
      await host.reannounce();
    } catch (e, stack) {
      debugPrint('LAN reannounce failed: $e\n$stack');
    }
  }

  static bool _sameAddrSet(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    final set = a.toSet();
    return b.every(set.contains);
  }

  /// Watches Wi-Fi changes so a relay found on the local network can be
  /// offered once. Nothing polls: the event stream and app resume are the only
  /// triggers, and [LanRelayWatcher] suppresses repeat scans of one network.
  Future<void> _startLanWatcher() async {
    await _connectivitySub?.cancel();
    try {
      _connectivitySub = Connectivity().onConnectivityChanged.listen(
        (results) {
          if (results.contains(ConnectivityResult.wifi) ||
              results.contains(ConnectivityResult.ethernet)) {
            unawaited(checkLanRelays());
            unawaited(checkLora());
          }
        },
        onError: (Object error) =>
            debugPrint('Soty connectivity stream failed: $error'),
      );
    } catch (error) {
      debugPrint('Soty connectivity unavailable: $error');
    }
    await checkLanRelays();
  }

  Future<void> checkLanRelays() async {
    final watcher = _lanWatcher;
    if (watcher == null) return;
    final network = await _lanNetworkKey();
    if (network == null) return;
    await watcher.check(networkKey: network);
  }

  void _startLoraWatcher() {
    final discovery = _loraDiscovery ??= LoraDiscovery();
    _loraWatcher ??= LoraWatcher(
      enabled: () => prefs.loraEnabled,
      current: () => prefs.loraLink,
      ready: () => lora?.link.isReady == true,
      discover: ({bool usb = false, bool ble = false}) =>
          _discoverLora(discovery, wifi: true, usb: usb, ble: ble),
      declined: (key) => prefs.loraDeclined.contains(key),
      onFound: (found) async {
        final handler = onLoraFound;
        if (handler != null) await handler(found);
      },
    );
    if (Platform.isAndroid) {
      try {
        _usbSub ??= usb.UsbSerial.usbEventStream?.listen(
          (event) {
            if (event.event != usb.UsbEvent.ACTION_USB_ATTACHED) return;
            _lastLoraScan = null;
            unawaited(checkLora(usb: true, ble: true, force: true));
          },
          onError: (Object error) =>
              debugPrint('Soty USB events failed: $error'),
        );
      } catch (error) {
        debugPrint('Soty USB events unavailable: $error');
      }
    }
  }

  /// Forgets the last scan and the network memo, so the next pass looks for
  /// every link again. Used by the settings "find" button.
  void resetLoraScan() {
    _lastLoraScan = null;
    _loraWatcher?.resetNetwork();
  }

  /// One-shot discovery for the Settings connection picker. Serialized with
  /// the watcher so two radio scans cannot run at the same time.
  Future<List<LoraCandidate>> discoverLora({
    required bool wifi,
    required bool usb,
    required bool ble,
  }) {
    final discovery = _loraDiscovery ??= LoraDiscovery();
    final scan = _loraScanChain.then(
      (_) => _discoverLora(discovery, wifi: wifi, usb: usb, ble: ble),
    );
    _loraScanChain = scan.then<void>((_) {}, onError: (Object _) {});
    return scan;
  }

  /// Meshtastic BLE discovery and the mesh transport share one platform BLE
  /// scanner, so the mesh scan is paused while a BLE probe owns the radio.
  Future<List<LoraCandidate>> _discoverLora(
    LoraDiscovery discovery, {
    required bool wifi,
    required bool usb,
    required bool ble,
  }) async {
    final mesh = this.mesh;
    if (!ble || mesh == null) {
      return discovery.discover(wifi: wifi, usb: usb, ble: ble);
    }
    await mesh.pauseBleScan();
    try {
      return await discovery.discover(wifi: wifi, usb: usb, ble: true);
    } finally {
      await mesh.resumeBleScan();
    }
  }

  /// Runs one LoRa discovery pass when the radio is on and no development
  /// override owns the channel. [throttle] is used on resume so a phone that
  /// wakes often cannot turn discovery into polling.
  Future<void> checkLora({
    bool usb = false,
    bool ble = false,
    bool force = false,
    bool throttle = false,
  }) async {
    if (!prefs.loraEnabled || _loraUsb || _loraHostDefine.isNotEmpty) return;
    final watcher = _loraWatcher;
    if (watcher == null) return;
    if (!_loraInitialScanDone) {
      // The first pass of a process must cover every link, even when the
      // trigger was a plain Wi-Fi event.
      _loraInitialScanDone = true;
      usb = true;
      ble = true;
      force = true;
    }
    if (throttle) {
      final last = _lastLoraScan;
      if (last != null &&
          DateTime.now().difference(last) < loraDiscoveryCooldown) {
        return;
      }
    }
    _lastLoraScan = DateTime.now();
    final network = await _lanNetworkKey() ?? 'lan';
    // Scans are serialized: a forced full pass must not be dropped just
    // because a Wi-Fi-only pass is still running.
    _loraScanChain = _loraScanChain.then(
      (_) => watcher.check(
        networkKey: network,
        usb: usb,
        ble: ble,
        force: force,
      ),
    );
    await _loraScanChain;
  }

  /// A stable key for "the network we are on": the sorted non-loopback IPv4
  /// addresses. A Wi-Fi switch changes it, so the next network is scanned once.
  Future<String?> _lanNetworkKey() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final addresses = <String>[
        for (final interface in interfaces)
          if (interface.name.startsWith('wlan') ||
              interface.name == 'en0' ||
              interface.name.startsWith('wlp') ||
              interface.name.startsWith('eth'))
            for (final address in interface.addresses) address.address,
      ]..sort();
      return addresses.isEmpty ? null : addresses.join(',');
    } catch (error) {
      debugPrint('Soty LAN interfaces unavailable: $error');
      return null;
    }
  }

  /// Probes known peers on launch and every two minutes, so online state and
  /// `lastSeen` do not depend on both devices opening at the same moment.
  void _startPresenceRefresh(P2PTransport p2p) {
    _presenceTimer?.cancel();
    unawaited(
      Future<void>.delayed(
        const Duration(seconds: 3),
        p2p.refreshPresence,
      ),
    );
    _presenceTimer = Timer.periodic(
      _foreground
          ? presenceProbeIntervalForeground
          : presenceProbeIntervalBackground,
      (_) => unawaited(p2p.refreshPresence()),
    );
  }

  void _startLanRefresh() {
    _lanRefreshTimer?.cancel();
    _lanRefreshTimer = Timer.periodic(
      const Duration(seconds: 45),
      (_) => unawaited(refreshLanAddrs()),
    );
  }

  List<String> _advertiseAddrs() {
    final fromDefine = _advertiseAddrDefine.isEmpty
        ? const <String>[]
        : <String>[_advertiseAddrDefine];
    return mergeAdvertisedAddrs(lanAddrs.current, fromDefine);
  }

  /// Builds the optional LoRa modem transport from `SOTY_LORA_HOST` (a
  /// development override), `SOTY_LORA_USB`, or the persisted channel. An
  /// empty channel keeps radio off; the mode is applied even when the switch
  /// is off so a later toggle starts with the right behaviour.
  LoraTransport? _createLoraTransport() {
    if (_loraUsb) {
      return LoraTransport(
        link: MeshtasticSerialLink(
          port: _loraUsbDevice.isEmpty
              ? null
              : const SerialPortInfo(name: _loraUsbDevice),
        ),
        mode: prefs.loraMode,
      );
    }
    final define = _loraHostDefine.trim();
    if (define.isNotEmpty) {
      final channel = WifiLoraLink.tryParse(define);
      if (channel == null) return null;
      return LoraTransport(
        link: MeshtasticTcpLink(host: channel.host, port: channel.port),
        mode: prefs.loraMode,
      );
    }
    final channel = prefs.loraLink;
    if (channel == null) return null;
    switch (channel) {
      case WifiLoraLink(:final host, :final port):
        return LoraTransport(
          link: MeshtasticTcpLink(host: host, port: port),
          mode: prefs.loraMode,
        );
      case UsbLoraLink():
        // The tty path changes across replugs; the serial link rescans by VID,
        // so a saved USB channel connects to whichever Heltec is attached.
        return LoraTransport(
          link: MeshtasticSerialLink(),
          mode: prefs.loraMode,
        );
      case BleLoraLink(:final deviceId, :final name):
        return LoraTransport(
          link: MeshtasticBleLink(
            device: BleDeviceInfo(id: deviceId, name: name),
          ),
          mode: prefs.loraMode,
        );
    }
  }

  /// Rebuilds the LoRa transport after a settings change. Returns the new
  /// instance so the settings card can show the live status; null means no
  /// endpoint is configured.
  Future<LoraTransport?> applyLoraSettings() async {
    final messenger = this.messenger;
    final keyPair = this.keyPair;
    final identity = this.identity;
    if (messenger == null || keyPair == null || identity == null) return lora;
    final old = lora;
    if (old != null) {
      messenger.processor.unregisterTransport(old);
      await old.stop();
      await old.dispose();
      transports.remove(old);
    }
    final next = _createLoraTransport();
    lora = next;
    if (next == null) return null;
    messenger.processor.registerTransport(next);
    transports.add(next);
    if (_loraUsb || _loraHostDefine.isNotEmpty || prefs.loraEnabled) {
      try {
        await next.start(
          myEdPubKey: await keyPair.ed25519PublicKeyHex,
          myXPubKey: await keyPair.x25519PublicKeyHex,
          displayName: identity.displayName,
        );
      } catch (e, stack) {
        debugPrint('lora transport unavailable: $e\n$stack');
      }
    }
    return next;
  }

  static String _shortenKey(String key) => key.length <= 16
      ? key
      : '${key.substring(0, 8)}…${key.substring(key.length - 6)}';

  static HostEndpoint? get _bootstrapHost {
    if (_bootstrapHostDefine.isEmpty) return defaultRelayEndpoint();
    final raw = _bootstrapHostDefine;
    try {
      final fromLink = HostLink.fromRoute(raw);
      if (fromLink != null) return fromLink;
      return HostEndpoint.fromJson({'addr': raw, 'edPubKey': ''});
    } on FormatException {
      return null;
    }
  }

  Future<Directory> _dataDir() async {
    if (kIsWeb) {
      return Directory.systemTemp;
    }
    try {
      final support = await getApplicationSupportDirectory();
      return support;
    } catch (_) {
      return Directory.systemTemp;
    }
  }

  Future<void> _stop() async {
    _pruneTimer?.cancel();
    _pruneTimer = null;
    _lanRefreshTimer?.cancel();
    _lanRefreshTimer = null;
    _presenceTimer?.cancel();
    _presenceTimer = null;
    final connectivity = _connectivitySub;
    _connectivitySub = null;
    if (connectivity != null) await connectivity.cancel();
    final usbEvents = _usbSub;
    _usbSub = null;
    if (usbEvents != null) await usbEvents.cancel();
    final tapSub = _tapSub;
    _tapSub = null;
    if (tapSub != null) await tapSub.cancel();
    final messenger = this.messenger;
    this.messenger = null;
    if (messenger != null) {
      await messenger.dispose();
      await messenger.processor.dispose();
    }
    await chatNotifications?.stop();
    chatNotifications = null;
    notificationService = null;
    for (final transport in transports) {
      await transport.stop();
    }
    transports.clear();
    host = null;
    p2p = null;
    mesh = null;
    lora = null;
    _lanWatcher = null;
    _loraWatcher = null;
    _loraInitialScanDone = false;
    _uiFeaturesStarted = false;
    settingsDao = null;
    keyPair = null;
    identity = null;
    final db = this.db;
    this.db = null;
    await db?.close();
  }

  void _registerDevExtensions(MessengerController messenger) {
    // Debug builds are still installable artifacts; a loopback seed server is
    // only enabled when the e2e build explicitly asks for it. A plain debug
    // APK must not hand edSeedHex/xSeedHex to another app on the device.
    const devHttp = bool.fromEnvironment('SOTY_DEV_HTTP');
    if (!kDebugMode || !devHttp) return;
    bindOptional(
      InternetAddress.loopbackIPv4,
      4701,
      onWarning: (error) =>
          debugPrint('dev extensions unavailable on port 4701: $error'),
    ).then((s) {
      if (s == null) return;
      s.listen(
        (request) async {
          try {
            final body = await utf8.decoder.bind(request).join();
            final data = jsonDecode(body) as Map<String, dynamic>;
            if (data['action'] == 'backupExport') {
              // Debug-only helper for the two-device backup e2e: builds the
              // real document from the live identity and contact book.
              final password = data['password'];
              final db = this.db;
              if (password is! String || db == null) {
                request.response.statusCode = HttpStatus.badRequest;
                request.response.write('bad request');
              } else {
                try {
                  final service = BackupService(
                    identityDao: IdentityDao(db),
                    peerDao: messenger.peerDao,
                  );
                  final raw = await service.exportBackup(password: password);
                  request.response.write(jsonEncode({'backup': raw}));
                } catch (e) {
                  request.response.statusCode = HttpStatus.badRequest;
                  request.response.write('export failed: $e');
                }
              }
              await request.response.close();
              return;
            }
            if (data['action'] == 'locale') {
              // Debug-only helper for the locale e2e: switches the whole app
              // to a shipped locale so the rendered labels can be inspected.
              final code = data['code'];
              if (code is! String || !SotyL10n.isSupported(Locale(code))) {
                request.response.statusCode = HttpStatus.badRequest;
                request.response.write('bad locale');
              } else {
                await prefs.setLocale(Locale(code));
                request.response.write(
                  jsonEncode({'ok': true, 'locale': code}),
                );
              }
              await request.response.close();
              return;
            }
            if (data['action'] == 'backupExportStream') {
              final password = data['password'];
              final db = this.db;
              if (password is! String || db == null) {
                request.response.statusCode = HttpStatus.badRequest;
                request.response.write('bad request');
              } else {
                try {
                  final dir = await Directory.systemTemp.createTemp(
                    'soty-e2e-backup',
                  );
                  final path = '${dir.path}/backup.soty';
                  final service = BackupService(
                    identityDao: IdentityDao(db),
                    peerDao: messenger.peerDao,
                  );
                  await service.exportBackupToFile(
                    path: path,
                    password: password,
                  );
                  request.response.write(
                    jsonEncode({
                      'path': path,
                      'size': await File(path).length(),
                    }),
                  );
                } catch (e) {
                  request.response.statusCode = HttpStatus.badRequest;
                  request.response.write('export failed: $e');
                }
              }
              await request.response.close();
              return;
            }
            if (data['action'] == 'backupImportStream') {
              final path = data['path'];
              final password = data['password'];
              final db = this.db;
              if (path is! String ||
                  password is! String ||
                  db == null) {
                request.response.statusCode = HttpStatus.badRequest;
                request.response.write('bad request');
              } else {
                try {
                  final service = BackupService(
                    identityDao: IdentityDao(db),
                    peerDao: messenger.peerDao,
                  );
                  await service.restoreBackupFromFile(
                    path: path,
                    password: password,
                    replaceExisting: true,
                  );
                  request.response.write(jsonEncode({'ok': true}));
                } on BackupAuthFailure {
                  request.response.statusCode = HttpStatus.badRequest;
                  request.response.write('bad password');
                } on FormatException catch (e) {
                  request.response.statusCode = HttpStatus.badRequest;
                  request.response.write('bad backup: ${e.message}');
                }
              }
              await request.response.close();
              return;
            }
            if (data['action'] == 'backupImport') {
              final password = data['password'];
              final backup = data['backup'];
              final db = this.db;
              if (password is! String || backup is! String || db == null) {
                request.response.statusCode = HttpStatus.badRequest;
                request.response.write('bad request');
              } else {
                try {
                  final service = BackupService(
                    identityDao: IdentityDao(db),
                    peerDao: messenger.peerDao,
                  );
                  final payload = await service.readBackup(
                    raw: backup,
                    password: password,
                  );
                  await service.restore(payload, replaceExisting: true);
                  request.response.write(jsonEncode({'ok': true}));
                } on BackupAuthFailure {
                  request.response.statusCode = HttpStatus.badRequest;
                  request.response.write('bad password');
                } on FormatException catch (e) {
                  request.response.statusCode = HttpStatus.badRequest;
                  request.response.write('bad backup: ${e.message}');
                }
              }
              await request.response.close();
              return;
            }
            if (data['action'] == 'identity') {
              // Debug builds only. The seeds live in the Android Keystore
              // (T-72), so the offline e2e tools cannot read them from a
              // pulled database; loopback on the emulator is the equivalent.
              final identity = this.identity;
              final kp = identity?.keyPair;
              if (kp == null) {
                request.response.statusCode = HttpStatus.badRequest;
                request.response.write('no identity');
              } else {
                request.response.write(
                  jsonEncode({
                    'displayName': identity!.displayName,
                    'edSeedHex': await kp.ed25519SeedHex,
                    'xSeedHex': await kp.x25519SeedHex,
                  }),
                );
              }
              await request.response.close();
              return;
            }
            if (data['action'] == 'fileGen') {
              // Debug-only helper for the streaming e2e: writes a pattern file
              // into the app cache and sends it by path, without base64.
              final to = data['to'];
              final kindRaw = data['kind'];
              final mime = data['mime'];
              final size = data['size'];
              final kind = MediaKind.values
                  .where((candidate) => candidate.name == kindRaw)
                  .firstOrNull;
              if (to is! String ||
                  !isHexOfLength(to, 32) ||
                  kind == null ||
                  mime is! String ||
                  size is! int ||
                  size <= 0 ||
                  size > maxTransferBytes) {
                request.response.statusCode = HttpStatus.badRequest;
                request.response.write('bad request');
                await request.response.close();
                return;
              }
              try {
                final dir = await getTemporaryDirectory();
                final file = File(
                  '${dir.path}/soty-e2e-'
                  '${DateTime.now().millisecondsSinceEpoch}.bin',
                );
                final sink = file.openWrite();
                const chunk = 64 * 1024;
                var left = size;
                var seed = 0;
                while (left > 0) {
                  final n = left < chunk ? left : chunk;
                  final block = Uint8List(n);
                  for (var i = 0; i < n; i++) {
                    block[i] = (seed + i) % 251;
                  }
                  sink.add(block);
                  seed += n;
                  left -= n;
                }
                await sink.close();
                await messenger.sendFileToConversation(
                  conversationId: to,
                  kind: kind,
                  mime: mime,
                  path: file.path,
                  durationMs: 0,
                );
                request.response.write(
                  jsonEncode({'ok': true, 'size': size, 'path': file.path}),
                );
              } catch (e) {
                request.response.statusCode = HttpStatus.badRequest;
                request.response.write('send failed: $e');
              }
              await request.response.close();
              return;
            }
            if (data['action'] == 'file') {
              // Debug-only helper for the media e2e: sends a chunked file
              // exactly like the composer does, without a gallery picker.
              final to = data['to'];
              final kindRaw = data['kind'];
              final mime = data['mime'];
              final raw = data['data'];
              final kind = MediaKind.values
                  .where((candidate) => candidate.name == kindRaw)
                  .firstOrNull;
              if (to is! String ||
                  !isHexOfLength(to, 32) ||
                  kind == null ||
                  mime is! String ||
                  raw is! String) {
                request.response.statusCode = HttpStatus.badRequest;
                request.response.write('bad request');
                await request.response.close();
                return;
              }
              final List<int> bytes;
              try {
                bytes = base64Decode(raw);
              } on FormatException {
                request.response.statusCode = HttpStatus.badRequest;
                request.response.write('bad base64');
                await request.response.close();
                return;
              }
              await messenger.sendFileToConversation(
                conversationId: to,
                kind: kind,
                mime: mime,
                bytes: Uint8List.fromList(bytes),
                durationMs: (data['durationMs'] as int?) ?? 0,
              );
              request.response.write('ok');
              await request.response.close();
              return;
            }
            if (data['action'] == 'lora') {
              // Debug-only status for the radio e2e; never includes keys or
              // payload contents.
              final lora = this.lora;
              request.response.write(
                jsonEncode(<String, Object?>{
                  'configured': lora != null,
                  'mode': lora?.mode.name,
                  'state': lora?.link.state.name,
                  'running': lora?.isRunning,
                  'error': lora?.link.lastError,
                  'sent': lora?.status.sentFragments,
                  'received': lora?.status.receivedFragments,
                }),
              );
              await request.response.close();
              return;
            }
            if (data['action'] == 'import') {
              final pubKey = data['pubKey'];
              if (pubKey is! String || !isHexOfLength(pubKey, 32)) {
                request.response.statusCode = HttpStatus.badRequest;
              } else {
                final addrs =
                    (data['addrs'] as List?)?.cast<String>() ?? const [];
                final imported = await messenger.importPeer(
                  DtmPeer(
                    pubKey: pubKey,
                    edPubKey: data['edPubKey'] as String?,
                    displayName: data['displayName'] as String? ?? '',
                    peerId: data['peerId'] as String?,
                    addrs: addrs,
                    lastSeen: DateTime.now(),
                  ),
                );
                request.response.write(imported ? 'ok' : 'rejected');
              }
              await request.response.close();
              return;
            }
            final to = data['to'];
            final text = data['text'];
            if (to is! String || text is! String || !isHexOfLength(to, 32)) {
              request.response.statusCode = HttpStatus.badRequest;
              await request.response.close();
              return;
            }
            final rawQuote = data['quote'];
            QuoteRef? quote;
            if (rawQuote is Map<String, dynamic>) {
              final refId = rawQuote['refId'];
              final authorX = rawQuote['authorX'];
              final preview = rawQuote['preview'];
              if (refId is! String ||
                  authorX is! String ||
                  preview is! String ||
                  !isHexOfLength(refId, 32) ||
                  !isHexOfLength(authorX, 32)) {
                request.response.statusCode = HttpStatus.badRequest;
                await request.response.close();
                return;
              }
              quote = QuoteRef(
                refId: refId,
                authorX: authorX,
                preview: preview,
              );
            }
            await messenger.sendText(
              recipientPubKey: to,
              plaintext: text,
              quote: quote,
            );
            request.response.write('ok');
          } catch (e) {
            request.response.statusCode = HttpStatus.internalServerError;
            request.response.write('$e');
          }
          await request.response.close();
        },
        onError: (Object error) =>
            debugPrint('dev extensions request failed: $error'),
      );
    });
  }

  /// Releases every timer, socket and database handle. Callers that keep the
  /// process alive (the service) call [boot] again afterwards.
  Future<void> shutdown() async {
    await _stop();
    dispose();
  }
}

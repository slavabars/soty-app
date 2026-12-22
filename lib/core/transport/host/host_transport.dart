import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;

import '../../../models/envelope.dart';
import '../../../models/peer.dart';
import '../../crypto/handshake.dart';
import '../../crypto/hex.dart' show isHexOfLength;
import '../../host/host_link.dart';
import '../../host/relay_share.dart';
import '../../security_limits.dart';
import '../../storage/settings_dao.dart';
import '../../sync/gossip_message.dart';
import '../../util/capped_set.dart';
import '../transport.dart';

const Duration _connectTimeout = Duration(seconds: 8);
const Duration _ackTimeout = Duration(seconds: 5);
const Duration _reconnectBase = Duration(seconds: 2);
const Duration _reconnectMax = Duration(seconds: 60);

/// A remembered relay's timestamp is refreshed at most this often, so a relay
/// that reconnects in a loop cannot rewrite the settings on every handshake.
const Duration _usedRefresh = Duration(hours: 1);

/// Upper bound on entries read from the persisted used list, so a malformed
/// or hostile value cannot allocate an unbounded array before it is capped.
const int _maxUsedScan = 512;

/// Protocol-level WebSocket ping interval. Keeps NAT/midbox sockets from going
/// idle-stale and turns silent relay drop into an exception the reconnect
/// backoff can act on within one interval.
const Duration keepAliveInterval = Duration(seconds: 25);
const String _settingsKey = 'soty.hosts';
const String _learnedKey = 'soty.learnedHosts';

/// Relay addresses the user removed. Persisted so neither the bootstrap seed,
/// a tracker nor a restart can silently re-add them.
const String removedHostsKey = 'soty.relay.removed';

/// Relay invitations the user declined (a deep link or a LAN suggestion).
const String declinedHostsKey = 'soty.relay.declined';

/// Relays the user allowed to share with other people.
const String shareableHostsKey = 'soty.relay.shareable';

/// Relays received from other devices. They are never dialled until the
/// primary and remembered relays are unavailable, and only after a successful
/// probe are they promoted to the used list.
const String sharedHostsKey = 'soty.relay.shared';

/// Relays that completed a verified handshake and a subscription. Kept
/// separately from configured and tracker-learned addresses so a blocked
/// primary relay never leaves the device without an address it has already
/// used successfully.
const String usedHostsKey = 'soty.relay.used';

/// Settings key holding the relay failover mode.
const String relayModeSettingsKey = 'soty.relayMode';

/// How the device treats relays it learned from tracker-capable hosts.
enum RelayMode {
  /// Only relays the user configured are dialed; tracker hosts are ignored.
  manual,
  /// Tracker-advertised relays join the pool, so an unreachable configured
  /// relay is replaced by whatever is still reachable.
  auto,
}

/// Tracks peers over operator-run hosts used as tracker+redundant-relay.
///
/// A host that advertises the `dtm-tracker` capability is asked for a
/// PEER_LIST; discovered peers are folded into the device-to-device transport
/// so direct connections make the host unnecessary for delivery. The host is
/// treated as untrusted storage: everything it hands back is verified by the
/// envelope pipeline (skew → signature → id) before it is stored, and the
/// client never shares more than its X25519 identity, which is public anyway.
class HostTransport implements Transport {
  final SettingsDao settings;
  final Future<int?> Function() lastTimestamp;

  /// Resolves the libp2p PeerId to advertise (HELLO myPeerId). Falls back to
  /// the Ed25519 pubkey when the p2p transport is absent.
  final String Function()? peerIdProvider;

  /// Multiaddrs the device believes it is reachable at (HELLO myAddrs).
  final List<String> Function()? advertiseAddrs;

  /// Sink for peers discovered via the tracker.
  final PeerImportable? peerImport;

  /// Current known-peer count; at or above [stopTrackerPeers] the tracker is
  /// no longer polled for peers (hosts are still kept in the pool).
  final int Function()? peerCount;
  final int stopTrackerPeers;

  /// Baked-in default host (dart-define SOTY_BOOTSTRAP_HOST): seeded into the
  /// pool when nothing else is known.
  final HostEndpoint? bootstrapHost;

  /// Relay addresses that must never be dialed again. A relay that moved to a
  /// new IP is retired here so an updated client drops the dead endpoint
  /// instead of retrying it forever; the baked-in [bootstrapHost] replaces it.
  final Set<String> retiredHosts;

  /// Consecutive failed connects before a learned host is evicted from the
  /// pool.
  final int maxHostFailures;
  final Duration reconnectBase;
  final Duration reconnectMax;

  /// While a host still lists a peer as online, its lastSeen is refreshed at
  /// most once per this interval, so relay evidence stays fresh enough to
  /// compete with a direct p2p probe instead of freezing at the moment the
  /// peer first came online.
  final Duration presenceRefresh;

  /// Test-only: allow loopback endpoints learned from a tracker. Production
  /// clients reject them so a hostile PEER_LIST cannot probe local services.
  final bool allowLoopbackHosts;

  /// Test-only: accept a plaintext loopback relay received from a peer, so
  /// the promotion and drop paths can be exercised without a public host.
  final bool allowPrivateShared;

  /// Test seam: how a host websocket is opened. The default keeps the socket
  /// alive with [keepAliveInterval] protocol pings; tests inject a stub and
  /// assert the interval is passed through.
  final Future<WebSocket> Function(String url, Duration keepAliveInterval)?
      webSocketConnector;

  final Map<String, HostEndpoint> _hosts = <String, HostEndpoint>{};
  final Map<String, _HostConnection> _conns = <String, _HostConnection>{};
  final Set<String> _learnedAddrs = <String>{};

  /// Endpoints the user removed or declined, keyed by address. Both block
  /// automatic re-adding; only an explicit [addHost] clears them. The full
  /// endpoint is kept so the relay manager can reconnect with its pinned key.
  final Map<String, HostEndpoint> _removed = <String, HostEndpoint>{};
  final Map<String, HostEndpoint> _declined = <String, HostEndpoint>{};

  /// Relays this device has actually worked with, keyed by address, with the
  /// moment of the last verified session. Unlike [_learnedAddrs] they stay
  /// dialable in [RelayMode.manual], which is what keeps other relays in
  /// reach when the configured primary is blocked.
  final Map<String, HostEndpoint> _used = <String, HostEndpoint>{};
  final Map<String, int> _usedAt = <String, int>{};
  final Map<String, int> _usedPersistedAt = <String, int>{};
  final Map<String, int> _usedFailures = <String, int>{};
  final Set<String> _shareable = <String>{};
  final Map<String, _SharedRelay> _shared = <String, _SharedRelay>{};
  final StreamController<void> _readyController =
      StreamController<void>.broadcast();
  /// Tracker peers already imported, so the import counter counts each device
  /// once. Addresses are re-imported on every peer list: a peer that had only
  /// an unreachable address when first seen would otherwise stay undialable
  /// after it joins the reachable network.
  final CappedSet<String> _discoveredPeerKeys = CappedSet<String>();

  /// Full peer state mirrored from the hosts' PRESENCE feeds, keyed by X25519
  /// pubkey. The book is kept whole because the controller replaces a peer
  /// record with whatever a transport emits: a presence update has to carry
  /// the name, peer id and addresses learned earlier, or it would wipe them.
  final Map<String, DtmPeer> _presenceBook = <String, DtmPeer>{};
  final Map<String, Set<String>> _presenceByHost = <String, Set<String>>{};

  /// Union of every connected host's current feed, i.e. the keys the relay
  /// mesh currently sees subscribed.
  final Set<String> _onlineKeys = <String>{};

  /// Created in the constructor: it replays the presence book on listen, and
  /// an instance field initializer cannot reach back into `this` to do that.
  late final StreamController<DtmPeer> _peerController;
  EnvelopeSink? _sink;
  String? _myEdPubKey;
  String? _myXPubKey;
  String? _myPeerId;
  RelayMode _relayMode = RelayMode.manual;
  bool _running = false;
  bool _stopping = false;

  /// Observability counters (tests + settings screen show them).
  int trackerRequestsSent = 0;
  int peersImported = 0;

  HostTransport({
    required this.settings,
    required this.lastTimestamp,
    this.peerIdProvider,
    this.advertiseAddrs,
    this.peerImport,
    this.peerCount,
    this.stopTrackerPeers = trackerStopPeerListCount,
    this.bootstrapHost,
    this.retiredHosts = const <String>{},
    this.maxHostFailures = hostPoolMaxFailures,
    this.reconnectBase = _reconnectBase,
    this.reconnectMax = _reconnectMax,
    this.presenceRefresh = const Duration(seconds: 30),
    this.allowLoopbackHosts = false,
    this.allowPrivateShared = false,
    this.webSocketConnector,
  }) {
    _peerController = StreamController<DtmPeer>.broadcast(
      onListen: _replayPresence,
    );
  }

  /// The messenger subscribes to [peers] only once `start()` has already
  /// kicked off the reconnect loop, so the first presence feed can land before
  /// anyone is listening — a broadcast stream drops it, and because the peer
  /// book only ever emits *changes* the "online" state would stay invisible
  /// until the peer flickered away and back. Hand the current book to every
  /// first listener instead.
  void _replayPresence() {
    if (_peerController.isClosed) return;
    for (final peer in _presenceBook.values) {
      _peerController.add(peer);
    }
  }

  @override
  Channel get channel => Channel.host;

  @override
  String get name => channel.wireName;

  /// A relay stores text envelopes for offline delivery and forwards a media
  /// slice live (`directOnly`), so it can carry media without keeping it.
  @override
  TransportCapabilities get capabilities => const TransportCapabilities();

  @override
  bool get isRunning => _running;

  @override
  Stream<DtmPeer> get peers => _peerController.stream;

  /// Fires after a relay completes WELCOME + SUBSCRIBE. The controller uses it
  /// to fan out still-undelivered envelopes to the relay that just joined.
  Stream<void> get readyEvents => _readyController.stream;

  @override
  void setEnvelopeSink(EnvelopeSink sink) {
    _sink = sink;
  }

  /// Hosts the app knows about, in insertion order.
  List<HostEndpoint> get hosts => List.unmodifiable(_hosts.values);

  /// Hosts currently connected (subscribed ready for relay).
  List<HostEndpoint> get connectedHosts {
    return _hosts.values
        .where((h) => _conns[h.addr]?.connected ?? false)
        .toList(growable: false);
  }

  /// How the device treats relays learned from tracker-capable hosts.
  RelayMode get relayMode => _relayMode;

  /// Relays the user removed. They stay out of the pool until an explicit
  /// [addHost], even across restarts and tracker replies.
  List<HostEndpoint> get removedHosts =>
      List.unmodifiable(_removed.values.toList(growable: false));

  /// Relay invitations the user declined (deep link or LAN suggestion). Kept
  /// for the relay manager so the choice can be reversed later.
  List<HostEndpoint> get declinedHosts =>
      List.unmodifiable(_declined.values.toList(growable: false));

  /// Relays that have already carried a verified session. Unlike configured
  /// relays they may still be marked as tracker-learned, but they stay
  /// dialable in [RelayMode.manual] as a fallback.
  List<HostEndpoint> get usedHosts =>
      List.unmodifiable(_used.values.toList(growable: false));

  /// Whether the user allowed sharing [addr]. Only a public `wss://` relay
  /// with a pinned key can ever be shared, so a LAN relay cannot leak by
  /// accident.
  bool isShareable(String addr) =>
      _shareable.contains(addr) && HostEndpoint.isPublicAddr(addr);

  /// Relays the device may hand to another person or peer.
  List<HostEndpoint> get shareableHosts => _hosts.values
      .where(
        (h) =>
            _shareable.contains(h.addr) &&
            HostEndpoint.isPublicAddr(h.addr) &&
            (h.edPubKey?.isNotEmpty ?? false),
      )
      .toList(growable: false);

  /// Turns sharing for one relay on or off. A relay that is not a public
  /// `wss://` endpoint is refused: the user can only opt out of leaking a
  /// private address, never opt in.
  Future<bool> setShareable(String addr, bool shareable) async {
    if (shareable) {
      if (!HostEndpoint.isPublicAddr(addr)) return false;
      _shareable.add(addr);
    } else {
      _shareable.remove(addr);
    }
    await _persistShareable();
    return true;
  }

  /// Relays received from other devices that have not been promoted yet.
  List<HostEndpoint> get sharedHosts => List.unmodifiable(
    _shared.values.map((entry) => entry.endpoint).toList(growable: false),
  );

  /// Takes relay addresses from an identified peer. Entries are validated,
  /// deduplicated against configured/used/removed/declined relays and stored
  /// as untrusted fallbacks: nothing is dialled or promoted here.
  Future<int> importSharedRelays(
    String fromXPubKey,
    List<SharedRelay> relays,
  ) async {
    if (!isHexOfLength(fromXPubKey, 32)) return 0;
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    var added = 0;
    var changed = false;
    for (final relay in relays.take(maxSharedRelays)) {
      if (!_validSharedAddr(relay.addr) ||
          !isHexOfLength(relay.edPubKey, 32)) {
        debugPrint('[relay-share] skip ${relay.addr}: not shareable');
        continue;
      }
      final addr = relay.addr;
      if (_removed.containsKey(addr) ||
          _declined.containsKey(addr) ||
          _hosts.containsKey(addr) ||
          _used.containsKey(addr)) {
        debugPrint('[relay-share] skip $addr: already known');
        continue;
      }
      final existing = _shared[addr];
      if (existing != null) {
        existing
          ..source = fromXPubKey
          ..receivedAt = now;
        changed = true;
        continue;
      }
      if (_shared.length >= maxRememberedRelays) break;
      _shared[addr] = _SharedRelay(
        endpoint: HostEndpoint(addr: addr, edPubKey: relay.edPubKey),
        source: fromXPubKey,
        receivedAt: now,
      );
      added++;
    }
    if (added > 0 || changed) await _persistShared();
    return added;
  }

  /// When [addr] last carried a verified session, or `null` if it never did.
  DateTime? usedAt(String addr) {
    final ms = _usedAt[addr];
    if (ms == null || ms <= 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }

  /// Hosts shown in settings: in [RelayMode.manual] a relay is visible only
  /// when it was configured or has already carried a session. Addresses a
  /// tracker merely advertised stay remembered but are never dialled.
  List<HostEndpoint> get visibleHosts {
    return _hosts.values
        .where(_isRelayActive)
        .toList(growable: false);
  }

  Future<void> _loadPersisted() async {
    final modeRaw = await settings.get(relayModeSettingsKey);
    _relayMode = RelayMode.values.firstWhere(
      (mode) => mode.name == modeRaw,
      orElse: () => RelayMode.manual,
    );
    final raw = await settings.get(_settingsKey);
    if (raw != null && raw.isNotEmpty) {
      for (final endpoint in HostLink.decodeStoredList(raw)) {
        _hosts.putIfAbsent(endpoint.addr, () => endpoint);
      }
    }
    final learnedRaw = await settings.get(_learnedKey);
    if (learnedRaw != null && learnedRaw.isNotEmpty) {
      final decoded = _decodeLearned(learnedRaw);
      if (decoded != null) {
        _learnedAddrs.addAll(decoded);
      }
    }
    final removedRaw = await settings.get(removedHostsKey);
    if (removedRaw != null) {
      for (final endpoint in HostLink.decodeStoredList(removedRaw)) {
        _removed.putIfAbsent(endpoint.addr, () => endpoint);
      }
    }
    final declinedRaw = await settings.get(declinedHostsKey);
    if (declinedRaw != null) {
      for (final endpoint in HostLink.decodeStoredList(declinedRaw)) {
        _declined.putIfAbsent(endpoint.addr, () => endpoint);
      }
    }
    final shareableRaw = await settings.get(shareableHostsKey);
    if (shareableRaw != null && shareableRaw.isNotEmpty) {
      final decoded = _decodeLearned(shareableRaw);
      if (decoded != null) {
        _shareable.addAll(decoded.where(HostEndpoint.isPublicAddr));
      }
    }
    final usedRaw = await settings.get(usedHostsKey);
    if (usedRaw != null && usedRaw.isNotEmpty) {
      var dropped = false;
      final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
      final decoded = _decodeUsed(usedRaw)
        ..sort((a, b) => b.lastOkMs.compareTo(a.lastOkMs));
      for (final entry in decoded.take(maxRememberedRelays)) {
        final endpoint = entry.endpoint;
        // Only pinned relays are ever remembered; a record without a key can
        // only come from an older build or a hand-edited database.
        if ((endpoint.edPubKey?.isNotEmpty ?? false) == false) {
          dropped = true;
          continue;
        }
        if (_removed.containsKey(endpoint.addr) ||
            _declined.containsKey(endpoint.addr)) {
          dropped = true;
          continue;
        }
        // A backwards clock jump makes the age negative and keeps the
        // record; only a genuine age drops it.
        if (entry.lastOkMs > 0 &&
            nowMs - entry.lastOkMs >
                maxRememberedRelayAge.inMilliseconds) {
          dropped = true;
          continue;
        }
        _used[endpoint.addr] = endpoint;
        _usedAt[endpoint.addr] = entry.lastOkMs;
        _usedPersistedAt[endpoint.addr] = entry.lastOkMs;
        _usedFailures[endpoint.addr] = entry.failures;
        _hosts.putIfAbsent(endpoint.addr, () => endpoint);
      }
      if (dropped) await _persistUsed();
    }
    final sharedRaw = await settings.get(sharedHostsKey);
    if (sharedRaw != null && sharedRaw.isNotEmpty) {
      var dropped = false;
      final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
      for (final entry in _decodeShared(sharedRaw)) {
        final endpoint = entry.endpoint;
        if (entry.receivedAt > 0 &&
            nowMs - entry.receivedAt > maxSharedRelayAge.inMilliseconds) {
          dropped = true;
          continue;
        }
        if (_removed.containsKey(endpoint.addr) ||
            _declined.containsKey(endpoint.addr) ||
            _hosts.containsKey(endpoint.addr) ||
            _used.containsKey(endpoint.addr)) {
          dropped = true;
          continue;
        }
        _shared[endpoint.addr] = entry;
      }
      if (dropped) await _persistShared();
    }
  }

  Future<void> _persistRemembered(
    String key,
    Map<String, HostEndpoint> endpoints,
  ) async {
    while (endpoints.length > maxRememberedRelays) {
      endpoints.remove(endpoints.keys.first);
    }
    await settings.set(
      key,
      jsonEncode(
        endpoints.values.map((e) => e.toJson()).toList(growable: false),
      ),
    );
  }

  Future<void> _persistLearned() async {
    await settings.set(
      _learnedKey,
      jsonEncode(_learnedAddrs.toList(growable: false)),
    );
  }

  static List<String>? _decodeLearned(String raw) {
    final dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (decoded is! List) return null;
    return decoded.whereType<String>().toList(growable: false);
  }

  Future<void> _persistUsed() async {
    await settings.set(
      usedHostsKey,
      jsonEncode([
        for (final endpoint in _used.values)
          <String, dynamic>{
            ...endpoint.toJson(),
            'lastOkMs': _usedAt[endpoint.addr] ?? 0,
            'failures': _usedFailures[endpoint.addr] ?? 0,
          },
      ]),
    );
  }

  Future<void> _persistShareable() async {
    await settings.set(
      shareableHostsKey,
      jsonEncode(_shareable.toList(growable: false)),
    );
  }

  Future<void> _persistShared() async {
    await settings.set(
      sharedHostsKey,
      jsonEncode([
        for (final entry in _shared.values)
          <String, dynamic>{
            ...entry.endpoint.toJson(),
            'source': entry.source,
            'receivedAt': entry.receivedAt,
            'failures': entry.failures,
          },
      ]),
    );
  }

  /// Only a public `wss://` relay may be shared in production. The test flag
  /// also accepts a plaintext loopback address so the promotion path can be
  /// exercised against the fake host.
  bool _validSharedAddr(String addr) {
    if (allowPrivateShared) {
      return (addr.startsWith('ws://') || addr.startsWith('wss://')) &&
          addr.length <= maxAddrLength;
    }
    return HostEndpoint.isPublicAddr(addr);
  }

  List<_SharedRelay> _decodeShared(String raw) {
    final dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return const <_SharedRelay>[];
    }
    if (decoded is! List) return const <_SharedRelay>[];
    final out = <_SharedRelay>[];
    var scanned = 0;
    for (final item in decoded) {
      if (++scanned > _maxUsedScan) break;
      if (item is! Map) continue;
      try {
        final endpoint = HostEndpoint.fromJson(item.cast<String, dynamic>());
        final validAddr = _validSharedAddr(endpoint.addr);
        if (!validAddr || !(endpoint.edPubKey?.isNotEmpty ?? false)) {
          continue;
        }
        final source = item['source'];
        final receivedAt = item['receivedAt'];
        final failures = item['failures'];
        out.add(
          _SharedRelay(
            endpoint: endpoint,
            source: source is String ? source : '',
            receivedAt: receivedAt is int ? receivedAt : 0,
            failures: failures is int && failures > 0 ? failures : 0,
          ),
        );
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    return out;
  }

  static List<_UsedRelay> _decodeUsed(String raw) {
    final dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return const <_UsedRelay>[];
    }
    if (decoded is! List) return const <_UsedRelay>[];
    final out = <_UsedRelay>[];
    var scanned = 0;
    for (final item in decoded) {
      if (++scanned > _maxUsedScan) break;
      if (item is! Map) continue;
      try {
        final endpoint =
            HostEndpoint.fromJson(item.cast<String, dynamic>());
        final at = item['lastOkMs'];
        final failures = item['failures'];
        out.add(
          _UsedRelay(
            endpoint: endpoint,
            lastOkMs: at is int ? at : 0,
            failures: failures is int && failures > 0 ? failures : 0,
          ),
        );
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    return out;
  }

  Future<void> _persist() async {
    final payload = jsonEncode(
      _hosts.values.map((h) => h.toJson()).toList(growable: false),
    );
    await settings.set(_settingsKey, payload);
  }

  /// A relay that completed a verified handshake and a subscription has
  /// earned a place in the pool: it is remembered as used and, unlike an
  /// address a tracker merely advertised, stays dialable in
  /// [RelayMode.manual]. That is what keeps other relays reachable after the
  /// configured primary is blocked.
  ///
  /// Only a pinned endpoint whose WELCOME carried a valid proof is recorded,
  /// so a tracker cannot plant an unauthenticated address that survives
  /// restarts. The `learned` marker is kept: the relay manager still shows
  /// where the address came from, and [RelayMode.manual] keeps dialling it
  /// only because it has already carried traffic.
  Future<void> _rememberUsed(_HostConnection conn) async {
    final endpoint = conn.endpoint;
    final addr = endpoint.addr;
    if (conn.closing ||
        _removed.containsKey(addr) ||
        _declined.containsKey(addr)) {
      return;
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final persisted = _usedPersistedAt[addr];
    final isNew = !_used.containsKey(addr);
    final stale = persisted == null ||
        now - persisted >= _usedRefresh.inMilliseconds;
    _used[addr] = endpoint;
    _usedAt[addr] = now;
    final failuresReset = (_usedFailures[addr] ?? 0) != 0;
    _usedFailures[addr] = 0;
    final promoted = _shared.remove(addr) != null;
    if (promoted) await _persistShared();
    final evicted = _evictOldestUsed();
    if (!isNew && !stale && !evicted && !failuresReset) return;
    try {
      await _persistUsed();
      _usedPersistedAt[addr] = now;
    } catch (error) {
      debugPrint('[host] could not persist used relays: $error');
    }
  }

  /// Keeps the remembered list bounded, dropping the least recently used
  /// address. Returns whether anything was removed.
  bool _evictOldestUsed() {
    var removed = false;
    while (_used.length > maxRememberedRelays) {
      String? oldest;
      var oldestAt = 1 << 62;
      for (final addr in _used.keys) {
        final at = _usedAt[addr] ?? 0;
        if (at <= oldestAt) {
          oldest = addr;
          oldestAt = at;
        }
      }
      if (oldest == null) break;
      _used.remove(oldest);
      _usedAt.remove(oldest);
      _usedPersistedAt.remove(oldest);
      _usedFailures.remove(oldest);
      removed = true;
    }
    return removed;
  }

  @override
  Future<void> start({
    required String myEdPubKey,
    required String myXPubKey,
    required String displayName,
  }) async {
    if (_running) return;
    _running = true;
    _stopping = false;
    _myEdPubKey = myEdPubKey;
    _myXPubKey = myXPubKey;
    final resolvedPeerId = peerIdProvider?.call();
    _myPeerId = resolvedPeerId ?? myEdPubKey;
    await _loadPersisted();
    // Union rather than seed-on-empty: an existing install already has a host
    // list, so a relay that moved would otherwise never be added. Retired
    // addresses are dropped in the same pass.
    var changed = false;
    var usedChanged = false;
    for (final addr in retiredHosts) {
      if (_hosts.remove(addr) != null) changed = true;
      if (_learnedAddrs.remove(addr)) changed = true;
      if (_shareable.remove(addr)) changed = true;
      if (_used.remove(addr) != null) usedChanged = true;
      if (_usedAt.remove(addr) != null) usedChanged = true;
    }
    final seed = bootstrapHost;
    if (seed != null &&
        !_removed.containsKey(seed.addr) &&
        !_hosts.containsKey(seed.addr)) {
      _hosts[seed.addr] = seed;
      changed = true;
    }
    if (changed) {
      await _persist();
      await _persistLearned();
    }
    if (usedChanged) await _persistUsed();
    await _trimPool();
    final manual = _relayMode == RelayMode.manual;
    final hasConfigured =
        _hosts.keys.any((addr) => !_learnedAddrs.contains(addr));
    var fallbackDials = 0;
    for (final endpoint in _hosts.values) {
      // In manual mode a remembered tracker relay is a fallback: it is
      // dialled when the configured relays fail, not alongside them, and only
      // a few at a time.
      final fallback = _used.containsKey(endpoint.addr) &&
          _learnedAddrs.contains(endpoint.addr);
      if (manual && fallback) {
        if (hasConfigured || fallbackDials >= maxFallbackDials) continue;
        fallbackDials++;
      }
      unawaited(_ensureConnected(endpoint));
    }
    if (manual && !hasConfigured && _used.isEmpty && _shared.isNotEmpty) {
      // Nothing else is dialable: a relay received from a peer is the only
      // remaining chance, and it is still probed before being trusted.
      unawaited(_dialFallbacks());
    }
  }

  /// Caps the pool at [maxHosts]. Tracker addresses that never carried
  /// traffic go first, then the oldest remembered relays, then relays the
  /// user configured. Remembered addresses dropped here are forgotten too, so
  /// a trimmed address is not resurrected on the next start.
  Future<void> _trimPool() async {
    if (_hosts.length <= maxHosts) return;
    final learnedOnly = _hosts.keys
        .where(
          (addr) =>
              _learnedAddrs.contains(addr) && !_used.containsKey(addr),
        )
        .toList(growable: false);
    final usedFirst = _hosts.keys
        .where((addr) => _used.containsKey(addr))
        .toList(growable: false)
      ..sort(
        (a, b) => (_usedAt[a] ?? 0).compareTo(_usedAt[b] ?? 0),
      );
    final configured = _hosts.keys
        .where(
          (addr) =>
              !_learnedAddrs.contains(addr) && !_used.containsKey(addr),
        )
        .toList(growable: false);
    var excess = _hosts.length - maxHosts;
    var usedChanged = false;
    for (final addr in [...learnedOnly, ...usedFirst, ...configured]) {
      if (excess <= 0) break;
      if (_hosts.remove(addr) == null) continue;
      if (_used.remove(addr) != null) {
        _usedAt.remove(addr);
        _usedPersistedAt.remove(addr);
        usedChanged = true;
      }
      excess--;
    }
    await _persist();
    if (usedChanged) await _persistUsed();
  }

  /// Whether at least one relay the user configured is connected. Tracker
  /// addresses are not counted: in manual mode they are only a fallback.
  bool _hasConnectedConfigured() {
    for (final endpoint in _hosts.values) {
      if (_learnedAddrs.contains(endpoint.addr)) continue;
      if (_conns[endpoint.addr]?.connected ?? false) return true;
    }
    return false;
  }

  /// Dials remembered relays when no configured relay is connected. A
  /// connection that already exists (including one waiting out its backoff)
  /// is left alone, so repeated failures cannot hammer it.
  Future<void> _dialFallbacks() async {
    if (_stopping || _relayMode != RelayMode.manual) return;
    if (_hasConnectedConfigured()) return;
    var dials = 0;
    for (final endpoint in _hosts.values) {
      if (dials >= maxFallbackDials) break;
      if (!_used.containsKey(endpoint.addr)) continue;
      if (_conns.containsKey(endpoint.addr)) continue;
      unawaited(_ensureConnected(endpoint));
      dials++;
    }
    if (dials > 0) return;
    // Nothing remembered worked: try at most one relay received from a peer.
    for (final entry in _shared.values) {
      if (entry.failures >= maxSharedRelayProbes) continue;
      if (_conns.containsKey(entry.endpoint.addr)) continue;
      unawaited(_ensureConnected(entry.endpoint, shared: true));
      break;
    }
  }

  /// Drops a remembered relay that kept failing. A configured relay stays in
  /// the pool; only the fallback memory goes away.
  Future<void> _forgetUsed(String addr) async {
    final removedUsed = _used.remove(addr) != null;
    final removedAt = _usedAt.remove(addr) != null;
    _usedPersistedAt.remove(addr);
    _usedFailures.remove(addr);
    if (removedUsed || removedAt) await _persistUsed();
  }

  /// Adds a host (e.g. from a `soty://host` deep link), persists it, and
  /// connects. Returns `false` when the endpoint is malformed or the host
  /// count ceiling is already reached. An explicit add always clears the
  /// removed/declined marks: the user's latest choice wins.
  Future<bool> addHost(
    HostEndpoint endpoint, {
    bool userInitiated = true,
  }) async {
    // An explicit connect is a user decision: a relay that a tracker only
    // advertised stops being "learned" and is dialled even in manual mode,
    // including when a previous pool trim dropped it from `_hosts`. A relay
    // the tracker itself is adding keeps the mark.
    if (userInitiated && _learnedAddrs.remove(endpoint.addr)) {
      await _persistLearned();
    }
    if (_hosts.containsKey(endpoint.addr)) {
      await _clearRemembered(endpoint.addr);
      unawaited(_ensureConnected(endpoint));
      return true;
    }
    if (_hosts.length >= maxHosts) return false;
    await _clearRemembered(endpoint.addr);
    _hosts[endpoint.addr] = endpoint;
    await _persist();
    if (_running || _stopping) {
      unawaited(_ensureConnected(endpoint));
    }
    return true;
  }

  /// Forgets an address in both local lists without adding it. Used by the
  /// relay manager's "Forget" action.
  Future<void> forgetHost(String addr) => _clearRemembered(addr);

  /// Records a declined invitation (a deep link or a LAN suggestion) and keeps
  /// the address out of the pool, so it is not dialled or re-suggested.
  Future<void> declineHost(HostEndpoint endpoint) async {
    await removeHost(endpoint.addr);
    _declined.putIfAbsent(endpoint.addr, () => endpoint);
    await _persistRemembered(declinedHostsKey, _declined);
  }

  Future<void> _clearRemembered(String addr) async {
    final removed = _removed.remove(addr);
    final declined = _declined.remove(addr);
    if (removed != null) {
      await _persistRemembered(removedHostsKey, _removed);
    }
    if (declined != null) {
      await _persistRemembered(declinedHostsKey, _declined);
    }
  }

  /// Removes a host by address, persists the removal, and tears its connection
  /// down. [remember] keeps the address out of the pool across restarts and
  /// tracker replies; an internal eviction passes `false` so a temporary
  /// network failure never turns into a permanent ban.
  Future<void> removeHost(String addr, {bool remember = true}) async {
    final existing = _hosts.remove(addr);
    final existed = existing != null;
    if (remember) {
      _removed.putIfAbsent(addr, () => existing ?? HostEndpoint(addr: addr));
    }
    final hadLearned = _learnedAddrs.remove(addr);
    final hadShareable = _shareable.remove(addr);
    if (hadShareable) await _persistShareable();
    final hadUsed = _used.remove(addr) != null;
    final hadUsedAt = _usedAt.remove(addr) != null;
    _usedPersistedAt.remove(addr);
    if (existed) await _persist();
    if (hadLearned) await _persistLearned();
    if (hadUsed || hadUsedAt) await _persistUsed();
    if (remember) await _persistRemembered(removedHostsKey, _removed);
    if (!existed) return;
    final conn = _conns.remove(addr);
    if (conn != null) {
      conn.closing = true;
      conn.reconnect?.cancel();
      final ws = conn.ws;
      if (ws != null) {
        await ws.close();
      }
      for (final pending in conn.pending.values) {
        if (!pending.isCompleted) pending.complete(false);
      }
    }
  }

  /// Applies the failover mode live. Persisting the choice is the caller's
  /// job ([AppPrefs.setRelayMode]); switching to [RelayMode.manual] drains
  /// learned connections, back to [RelayMode.auto] redials them.
  Future<void> setRelayMode(RelayMode mode) async {
    if (_relayMode == mode) return;
    _relayMode = mode;
    if (mode == RelayMode.manual) {
      final keepFallback = !_hasConnectedConfigured();
      for (final addr in _learnedAddrs.toList(growable: false)) {
        // A remembered relay stays connected only when no configured relay
        // is up: it is the emergency path, not a second permanent socket.
        if (_used.containsKey(addr) && keepFallback) continue;
        final conn = _conns.remove(addr);
        if (conn == null) continue;
        conn.closing = true;
        conn.reconnect?.cancel();
        final ws = conn.ws;
        if (ws != null) {
          await ws.close();
        }
        for (final pending in conn.pending.values) {
          if (!pending.isCompleted) pending.complete(false);
        }
      }
      if (keepFallback) unawaited(_dialFallbacks());
      return;
    }
    for (final endpoint in _hosts.values) {
      if (!_learnedAddrs.contains(endpoint.addr)) continue;
      if (_conns[endpoint.addr]?.connected ?? false) continue;
      unawaited(_ensureConnected(endpoint));
    }
  }

  @override
  Future<void> stop() async {
    _running = false;
    _stopping = true;
    for (final conn in _conns.values) {
      conn.closing = true;
      conn.reconnect?.cancel();
      final ws = conn.ws;
      if (ws != null) {
        await ws.close();
      }
      for (final pending in conn.pending.values) {
        if (!pending.isCompleted) pending.complete(false);
      }
    }
    _conns.clear();
    await _markAllOffline();
  }

  /// A host going away invalidates its presence claims: without a feed we can
  /// no longer vouch that the peers it listed are still reachable, so they
  /// drop back to offline instead of being shown as online forever.
  Future<void> _markAllOffline() async {
    if (_onlineKeys.isEmpty) return;
    _presenceByHost.clear();
    _recomputePresence();
  }

  @override
  Future<Channel?> send(Envelope envelope, {bool directOnly = false}) async {
    if (directOnly) {
      // Direct-only slices are never stored by a relay. A relay that
      // advertises dtm-live may forward one to an online subscriber.
      final live = _conns.values
          .where(
            (c) =>
                c.connected &&
                c.liveCapable &&
                c.ws != null &&
                !c.closing,
          )
          .toList(growable: false);
      if (live.isEmpty) return null;
      final answers = await Future.wait(
        live.map((conn) => _publishAndWait(conn, envelope, live: true)),
      );
      return answers.any((ok) => ok) ? Channel.host : null;
    }
    final candidates = _conns.values
        .where((c) => c.connected)
        .toList(growable: false);
    if (candidates.isEmpty) {
      unawaited(_dialFallbacks());
      return null;
    }
    final alreadyAccepted = candidates.any(
      (conn) => conn.acceptedEnvelopeIds.contains(envelope.id),
    );
    final missing = candidates
        .where((c) => !c.acceptedEnvelopeIds.contains(envelope.id))
        .toList(growable: false);
    if (missing.isEmpty) return Channel.host;
    // Publish to every connected relay that has not accepted this envelope
    // yet. A relay that connects later gets a retry from the controller; the
    // per-connection set keeps older connections from receiving duplicates.
    final answers = await Future.wait(
      missing.map((conn) => _publishAndWait(conn, envelope)),
    );
    for (var i = 0; i < missing.length; i++) {
      if (answers[i]) missing[i].acceptedEnvelopeIds.add(envelope.id);
    }
    final acceptedAny = answers.any((ok) => ok);
    return acceptedAny || alreadyAccepted ? Channel.host : null;
  }

  Future<bool> _publishAndWait(
    _HostConnection conn,
    Envelope envelope, {
    bool live = false,
  }) async {
    if (conn.ws == null) return false;
    final completer = Completer<bool>();
    conn.pending[envelope.id] = completer;
    try {
      final message = live
          ? PublishLiveMessage(envelope: envelope)
          : PublishMessage(envelope: envelope);
      conn.ws!.add(jsonEncode(message.toJson()));
    } catch (_) {
      conn.pending.remove(envelope.id);
      return false;
    }
    final ack = await completer.future.timeout(_ackTimeout, onTimeout: () {
      conn.pending.remove(envelope.id);
      return false;
    });
    conn.pending.remove(envelope.id);
    return ack;
  }

  Future<void> _ensureConnected(
    HostEndpoint endpoint, {
    bool shared = false,
  }) async {
    if (!shared && !_isRelayActive(endpoint)) return;
    var conn = _conns[endpoint.addr];
    if (conn != null && conn.connected) return;
    conn = _HostConnection(endpoint: endpoint)..shared = shared;
    _conns[endpoint.addr] = conn;
    await _connect(conn);
  }

  bool _isRelayActive(HostEndpoint endpoint) {
    if (_relayMode == RelayMode.auto) return true;
    if (_used.containsKey(endpoint.addr)) return true;
    return !_learnedAddrs.contains(endpoint.addr);
  }

  static Future<WebSocket> _webSocketDefault(
    String url,
    Duration keepAlive,
  ) async {
    final ws = await WebSocket.connect(url);
    ws.pingInterval = keepAlive;
    return ws;
  }

  Future<void> _connect(_HostConnection conn) async {
    if (_stopping || conn.closing) return;
    if (!conn.shared && !_isRelayActive(conn.endpoint)) return;
    conn.pinnedOk = null;
    try {
      final connector = webSocketConnector ?? _webSocketDefault;
      final ws = await connector(
        conn.endpoint.addr,
        keepAliveInterval,
      ).timeout(_connectTimeout);
      conn.ws = ws;
      conn.attempt = 0;
      final myEd = _myEdPubKey;
      if (myEd == null) {
        await ws.close();
        return;
      }
      final myPeerId = _myPeerId ?? myEd;
      final addrs = advertiseAddrs?.call() ?? const <String>[];
      conn.clientNonce = randomHandshakeNonce();
      ws.add(
        jsonEncode(
          HelloMessage(
            myPeerId: myPeerId,
            capabilities: const [dtmPresence],
            myAddrs: addrs.take(maxPeerAddrsOnWire).toList(growable: false),
            nonce: conn.clientNonce,
          ).toJson(),
        ),
      );
      await for (final frame in ws) {
        if (conn.closing || _stopping) break;
        // Reject the raw frame before decoding/allocating: a hostile relay
        // must not make the client UTF-8-decode a multi-megabyte message.
        final String text;
        if (frame is String) {
          if (frame.length > maxFrameBytes) break;
          text = frame;
        } else if (frame is List<int>) {
          if (frame.length > maxFrameBytes) break;
          text = utf8.decode(frame);
        } else {
          break;
        }
        if (text.length > maxFrameBytes) break;
        final decoded = jsonDecode(text);
        if (decoded is! Map<String, dynamic>) break;
        final message = GossipMessage.fromJson(decoded);
        await _handleInbound(conn, message, ws);
      }
    } on FormatException {
      debugPrint('[host] format error, drop+reconnect');
      // Hostile/corrupt reply: drop and reconnect later.
    } on WebSocketException {
      debugPrint('[host] ws exception, reconnect');
      // Host offline.
    } catch (e) {
      debugPrint('[host] connect error: $e');
      // Timeout / any residual failure: reconnect later.
    } finally {
      conn.connected = false;
      conn.ws = null;
      _forgetPresence(conn.endpoint.addr);
      for (final pending in conn.pending.values) {
        if (!pending.isCompleted) pending.complete(false);
      }
      conn.pending.clear();
      if (!_stopping && !conn.closing) {
        _noteFailure(conn);
        final delay = _backoff(conn.attempt++);
        debugPrint('[host] reconnect in ${delay.inSeconds}s');
        conn.reconnect?.cancel();
        conn.reconnect = Timer(delay, () => unawaited(_connect(conn)));
      }
    }
  }

  /// One failed eager connect: after [maxHostFailures] in a row a host the
  /// device only knows from a tracker is dropped from the pool. Pinned or
  /// otherwise manually added hosts keep retrying.
  void _noteFailure(_HostConnection conn) {
    conn.failures++;
    final addr = conn.endpoint.addr;
    final shared = _shared[addr];
    if (shared != null) {
      shared.failures++;
      if (shared.failures >= maxSharedRelayProbes) {
        _shared.remove(addr);
      }
      unawaited(_persistShared());
    }
    if (_used.containsKey(addr)) {
      final failures = (_usedFailures[addr] ?? 0) + 1;
      _usedFailures[addr] = failures;
      if (failures >= maxRememberedRelayFailures) {
        unawaited(_forgetUsed(addr));
      } else {
        unawaited(_persistUsed());
      }
    }
    if (!_learnedAddrs.contains(addr)) {
      unawaited(_dialFallbacks());
    }
    if (conn.failures < maxHostFailures) return;
    if (!_learnedAddrs.contains(conn.endpoint.addr)) return;
    if (_used.containsKey(conn.endpoint.addr)) return;
    debugPrint('[host] evict unresponsive learned host ${conn.endpoint.addr}');
    unawaited(removeHost(conn.endpoint.addr, remember: false));
  }

  Duration _backoff(int attempt) {
    final shift = attempt < 6 ? attempt : 6;
    final ms = reconnectBase.inMilliseconds * (1 << shift);
    final capped = ms > reconnectMax.inMilliseconds
        ? reconnectMax.inMilliseconds
        : ms;
    return Duration(milliseconds: capped);
  }

  Future<void> _handleInbound(
    _HostConnection conn,
    GossipMessage message,
    WebSocket ws,
  ) async {
    switch (message) {
      case WelcomeMessage(
          :final identity,
          :final capabilities,
          :final proof,
          :final serverTime,
        ):
        conn.trackerCapable = capabilities.contains('dtm-tracker');
        conn.liveCapable = capabilities.contains('dtm-live');
        final expected = conn.endpoint.edPubKey;
        if (identity != null && conn.clientNonce != null) {
          if (proof != null) {
            final ok = await verifyHandshakeData(
              publicKeyHex: identity,
              data: welcomeProofData(
                nonce: conn.clientNonce!,
                serverTime: serverTime,
                identity: identity,
                capabilities: capabilities,
              ),
              signatureHex: proof,
            );
            if (!ok) {
              debugPrint('[host] signed WELCOME is invalid');
              await _dropAndWait(conn);
              return;
            }
          } else if (expected != null) {
            // A pinned relay must prove it owns the key; a bare string is not
            // authentication (F-42).
            debugPrint('[host] pinned relay sent an unsigned WELCOME');
            await _dropAndWait(conn);
            return;
          }
        } else if (expected != null) {
          debugPrint('[host] pinned relay sent no identity');
          await _dropAndWait(conn);
          return;
        }
        if (identity != null && conn.pinnedOk == null) {
          conn.pinnedOk = expected == null || expected == identity;
          debugPrint(
            '[host] welcome identity=$identity pinned=${conn.pinnedOk}',
          );
          if (conn.pinnedOk != true) {
            await _dropAndWait(conn);
            return;
          }
          await _subscribe(conn, ws);
        }
      case PublishLiveMessage():
        // Live frames travel device → relay → device; a device never receives
        // one from a relay.
        break;
      case EnvelopesMessage(:final envelopes, :final hops):
        final sink = _sink;
        if (sink == null) return;
        for (final envelope in envelopes) {
          try {
            await sink.process(
              envelope,
              source: TransportSource.host,
              hops: hops,
            );
          } catch (e) {
            debugPrint('[host] envelope rejected: $e');
          }
        }
      case PublishedMessage(:final id, :final accepted):
        final completer = conn.pending.remove(id);
        if (completer != null && !completer.isCompleted) {
          completer.complete(accepted);
        }
      case PeerListMessage(:final peers, :final hosts):
        await _onPeerList(conn, peers, hosts);
      case PresenceMessage(:final online):
        _applyPresence(conn, online);
      case HelloMessage() || WantMessage() || HaveMessage() ||
            GetMessage() || PublishMessage() || SubscribeMessage() ||
            PeerListRequestMessage() || NetworkMessage():
        break;
    }
  }

  /// One host's presence feed is authoritative for the keys it lists and says
  /// nothing about the rest, so a peer stays online while any other host
  /// still lists it. Feeds are unioned per host into a running [online set];
  /// a peer is online while at least one connected host lists it, and goes
  /// offline the moment the last host stops listing it.
  void _applyPresence(_HostConnection conn, List<String> online) {
    _presenceByHost[conn.endpoint.addr] = online.toSet();
    _recomputePresence();
  }

  void _forgetPresence(String addr) {
    _presenceByHost.remove(addr);
    _recomputePresence();
  }

  void _recomputePresence() {
    final now = DateTime.now();
    final union = <String>{
      for (final set in _presenceByHost.values) ...set,
    };
    final wentOffline = _onlineKeys.difference(union);
    _onlineKeys
      ..clear()
      ..addAll(union);
    // Emit for every key that is still online as well: _emitPresence
    // rate-limits the refresh, and a frozen lastSeen would otherwise lose
    // against a newer p2p probe and leave the peer flickering offline.
    for (final key in union) {
      _emitPresence(key, online: true, at: now);
    }
    for (final key in wentOffline) {
      _emitPresence(key, online: false, at: now);
    }
  }

  void _emitPresence(String key, {required bool online, required DateTime at}) {
    if (_myXPubKey == key) return;
    final known = _presenceBook[key];
    if (known != null && known.online == online) {
      if (!online) return;
      if (at.difference(known.lastSeen) < presenceRefresh) return;
    }
    final updated = _presenceBook[key] =
        (known ?? DtmPeer(pubKey: key, lastSeen: at)).copyWith(
          online: online,
          // Going offline keeps the last moment we had evidence it was alive.
          lastSeen: online ? at : known?.lastSeen ?? at,
        );
    if (!_peerController.isClosed) _peerController.add(updated);
  }

  /// Seeded peers become dialable, tracker-host adds grow the pool. Both are
  /// bounded: peers go through the p2p book (maxActivePeers) and hosts
  /// through [maxHosts].
  Future<void> _onPeerList(
    _HostConnection conn,
    List<PeerRef> peers,
    List<HostEndpoint> hosts,
  ) async {
    final importer = peerImport;
    final count = peerCount?.call();
    final bookFull = count != null && count >= stopTrackerPeers;
    if (importer != null && !bookFull) {
      var added = 0;
      var refreshed = 0;
      for (final ref in peers) {
        if (ref.xPubKey == _myXPubKey) continue;
        final known = _discoveredPeerKeys.contains(ref.xPubKey);
        try {
          importer.importPeer(
            DtmPeer(
              pubKey: ref.xPubKey,
              peerId: ref.peerId,
              addrs: ref.addrs,
              lastSeen: ref.lastSeen == null
                  ? DateTime.now()
                  : DateTime.fromMillisecondsSinceEpoch(
                      ref.lastSeen!,
                      isUtc: true,
                    ),
            ),
          );
          _discoveredPeerKeys.add(ref.xPubKey);
          if (known) {
            refreshed++;
          } else {
            peersImported++;
            added++;
          }
        } catch (e) {
          debugPrint('[host] import peer failed: $e');
        }
      }
      debugPrint(
        '[host] peerList peers=${peers.length} imported=$added '
        'refreshed=$refreshed',
      );
    }
    if (_relayMode != RelayMode.auto) return;
    for (final endpoint in hosts) {
      if (_removed.containsKey(endpoint.addr)) continue;
      if (_hosts.containsKey(endpoint.addr)) continue;
      if (!HostEndpoint.isSafeLearnedAddr(
        endpoint.addr,
        allowLoopback: allowLoopbackHosts,
      )) {
        debugPrint('[host] refused unsafe learned endpoint: ${endpoint.addr}');
        continue;
      }
      final ok = await addHost(endpoint, userInitiated: false);
      if (!ok) continue;
      _learnedAddrs.add(endpoint.addr);
      await _persistLearned();
    }
  }

  /// Asks a tracker-capable host for peers, unless the device already knows
  /// enough devices to dial directly. In [RelayMode.auto] the request always
  /// goes out so tracker-advertised relays are learned even when the p2p book
  /// is full (peer import itself stays bounded by the book).
  void _maybeRequestDiscovery(_HostConnection conn, WebSocket ws) {
    if (!conn.trackerCapable) return;
    final count = peerCount?.call();
    if (_relayMode != RelayMode.auto &&
        count != null &&
        count >= stopTrackerPeers) {
      return;
    }
    ws.add(jsonEncode(const PeerListRequestMessage().toJson()));
    trackerRequestsSent++;
  }

  /// Re-sends our identity with the current advertised addresses on every
  /// live connection, so the trackers (and thus their peer lists) learn a
  /// changed LAN/network layout without waiting for a drop and reconnect.
  /// Used by the periodic LAN-address refresh.
  Future<void> reannounce() async {
    if (_stopping) return;
    final myEd = _myEdPubKey;
    if (myEd == null) return;
    final myPeerId = _myPeerId ?? myEd;
    final addrs = advertiseAddrs?.call() ?? const <String>[];
    final wire = addrs.take(maxPeerAddrsOnWire).toList(growable: false);
    for (final conn in _conns.values) {
      final ws = conn.ws;
      if (ws == null || !conn.connected || conn.closing) continue;
      try {
        ws.add(
          jsonEncode(
            HelloMessage(
              myPeerId: myPeerId,
              capabilities: const [dtmPresence],
              myAddrs: wire,
            ).toJson(),
          ),
        );
      } catch (_) {
        continue;
      }
      _maybeRequestDiscovery(conn, ws);
    }
  }

  Future<void> _subscribe(_HostConnection conn, WebSocket ws) async {
    final xPub = _myXPubKey;
    if (xPub == null) return;
    final since = await lastTimestamp();
    debugPrint('[host] subscribe since=$since keys=${xPub.substring(0, 8)}');
    ws.add(
      jsonEncode(
        SubscribeMessage(
          since: since ?? 0,
          keys: [xPub],
        ).toJson(),
      ),
    );
    conn.connected = true;
    conn.failures = 0;
    if (conn.pinnedOk == true &&
        (conn.endpoint.edPubKey?.isNotEmpty ?? false)) {
      unawaited(_rememberUsed(conn));
    }
    _maybeRequestDiscovery(conn, ws);
    if (!_readyController.isClosed) _readyController.add(null);
  }

  Future<void> _dropAndWait(_HostConnection conn) async {
    final ws = conn.ws;
    if (ws != null) {
      await ws.close();
    }
  }
}

class _UsedRelay {
  final HostEndpoint endpoint;
  final int lastOkMs;
  final int failures;

  const _UsedRelay({
    required this.endpoint,
    required this.lastOkMs,
    this.failures = 0,
  });
}

class _SharedRelay {
  _SharedRelay({
    required this.endpoint,
    required this.source,
    required this.receivedAt,
    this.failures = 0,
  });

  final HostEndpoint endpoint;
  String source;
  int receivedAt;
  int failures;
}

class _HostConnection {
  final HostEndpoint endpoint;
  WebSocket? ws;

  /// Dialled as an untrusted relay received from a peer, not from the pool.
  bool shared = false;
  bool connected = false;
  bool closing = false;
  int attempt = 0;
  int failures = 0;
  bool trackerCapable = false;
  bool liveCapable = false;
  bool? pinnedOk;
  String? clientNonce;
  Timer? reconnect;
  final Map<String, Completer<bool>> pending = {};

  /// Envelopes already accepted by this relay on this connection.
  final CappedSet<String> acceptedEnvelopeIds = CappedSet<String>();

  _HostConnection({required this.endpoint});
}
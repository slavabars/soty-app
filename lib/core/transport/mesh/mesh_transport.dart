import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_mesh_network/flutter_mesh_network.dart';

import '../../../models/envelope.dart';
import '../../../models/peer.dart';
import '../../host/relay_share.dart';
import '../../security_limits.dart' as limits;
import '../../sync/envelope_processor.dart' show maxRelayHops;
import '../../util/capped_set.dart';
import '../transport.dart';
import 'mesh_permissions.dart';

/// Short prefix of a public key for a log line; never a secret.
String _keyTag(String id) => id.length > 8 ? id.substring(0, 8) : id;

/// Backend of [MeshTransport] — the real plugin or a test fake. Keeping this
/// behind an interface makes every mesh rule (dedup, hop ladder, size caps)
/// unit-testable without Bluetooth hardware.
abstract class MeshSession {
  Stream<MeshMessage> get onMessage;

  Stream<MeshNode> get onNodeChanged;

  Future<void> start({required String userId, required String userName});

  Future<void> stop();

  Future<void> sendText(String message);
}

/// Optional capability for a [MeshSession] that shares the platform BLE
/// scanner and can pause/resume its mesh scan around another BLE operation.
abstract class MeshBleScanGate {
  Future<void> pauseBleScan();
  Future<void> resumeBleScan();
}

/// Optional capability for a [MeshSession] that can report how many transport
/// receivers accepted a broadcast. A zero count means nobody heard it.
abstract class MeshDeliveryCount {
  Future<int> sendTextWithCount(String message);
}

/// Default [MeshSession] wrapping `flutter_mesh_network`'s [MeshNetwork].
class RealMeshSession
    implements MeshSession, MeshBleScanGate, MeshDeliveryCount {
  final MeshNetwork _mesh;

  RealMeshSession({MeshConfig? config})
    : _mesh = MeshNetwork(
        config:
            config ??
            const MeshConfig(
              serviceName: 'dtm-mesh',
              maxHops: maxRelayHops + 1,
              messageTtl: Duration(hours: 6),
              enableLogging: kDebugMode,
            ),
      );

  @override
  Stream<MeshMessage> get onMessage => _mesh.onMessage;

  @override
  Stream<MeshNode> get onNodeChanged => _mesh.onNodeChanged;

  @override
  Future<void> start({required String userId, required String userName}) async {
    // The X25519 public key doubles as the stable mesh node id so peers can
    // address us by our transport key.
    await _mesh.start(userId: userId, userName: userName);
  }

  @override
  Future<void> stop() async {
    await _mesh.stop();
  }

  @override
  Future<void> sendText(String message) => _mesh.sendText(message);

  @override
  Future<int> sendTextWithCount(String message) =>
      _mesh.sendTextWithCount(message);

  @override
  Future<void> pauseBleScan() => _mesh.pauseBleScan();

  @override
  Future<void> resumeBleScan() => _mesh.resumeBleScan();
}

/// Offline transport over BLE / Wi-Fi Direct via `flutter_mesh_network`.
///
/// Relay-only: envelopes are carried inside the mesh payload verbatim and are
/// never decrypted here. Dedup + hop-limit follow the mesh-transport skill.
class MeshTransport implements Transport {
  final MeshSession _session;
  final CappedSet<String> _seenIds = CappedSet();
  final _peers = StreamController<DtmPeer>.broadcast();

  EnvelopeSink? _sink;
  bool _running = false;
  StreamSubscription<MeshMessage>? _msgSub;
  StreamSubscription<MeshNode>? _nodeSub;
  final MeshPermissions _permissions;
  final Future<bool> Function(String id)? _isKnownPeer;

  /// Relays this device may offer to a direct neighbour, and where received
  /// ones go. Off unless the settings callback says otherwise.
  List<SharedRelay> Function()? relayShareSource;
  bool Function()? relayShareEnabled;
  void Function(String senderId, List<SharedRelay> relays)? onRelayList;
  final Map<String, DateTime> _relaySentTo = {};
  String? _myXPubKey;

  /// Visible mesh nodes by transport address, oldest first so the oldest
  /// entry can be evicted when the cap is reached. Bounded: a hostile or busy
  /// environment must not grow this without limit.
  final Map<String, MeshNode> _nodes = <String, MeshNode>{};
  final StreamController<MeshNode> _deviceEvents =
      StreamController<MeshNode>.broadcast();

  MeshPermissionStatus? _permissionStatus;
  String? _lastError;

  MeshTransport({
    MeshSession? session,
    MeshConfig? config,
    MeshPermissions? permissions,
    Future<bool> Function(String id)? isKnownPeer,
  }) : _session = session ?? RealMeshSession(config: config),
       _permissions = permissions ?? MeshPermissions(),
       _isKnownPeer = isKnownPeer;

  @override
  Channel get channel => Channel.mesh;

  @override
  String get name => channel.wireName;

  /// The mesh carries any envelope that fits [maxFrameBytes]; it has no
  /// per-message media class, so text and media share the same ceiling.
  @override
  TransportCapabilities get capabilities => const TransportCapabilities();

  @override
  bool get isRunning => _running;

  @override
  Stream<DtmPeer> get peers => _peers.stream;

  /// What the offline transport is actually doing, for the settings screen
  /// and for log diagnostics. Nothing here is secret: transport addresses and
  /// platform permission names only.
  MeshStatus get status => MeshStatus(
    running: _running,
    permissions: _permissionStatus,
    nodeCount: _nodes.length,
    lastError: _lastError,
  );

  /// Every node the radio has heard, including devices that are not in the
  /// contact book. Newest seen first; never exposes anything beyond the
  /// transport-level node metadata.
  List<MeshNode> get visibleDevices {
    final out = _nodes.values.toList(growable: false);
    out.sort((a, b) => b.lastSeen.compareTo(a.lastSeen));
    return out;
  }

  /// Fires for every node announcement/update so the devices screen can
  /// refresh without polling the transport.
  Stream<MeshNode> get deviceEvents => _deviceEvents.stream;

  @override
  void setEnvelopeSink(EnvelopeSink sink) {
    _sink = sink;
    _msgSub = _session.onMessage.listen(_onMessage);
    _nodeSub = _session.onNodeChanged.listen(_onNodeChanged);
  }

  @override
  Future<void> start({
    required String myEdPubKey,
    required String myXPubKey,
    required String displayName,
  }) async {
    // Permissions first: without them the plugin starts happily and then
    // swallows every SecurityException, which reads as a working mesh that
    // simply never sees anybody.
    try {
      final status = await _permissions.request();
      _permissionStatus = status;
      debugPrint('Soty mesh permissions ok=${status.ok} $status');
    } catch (e) {
      _permissionStatus = null;
      debugPrint('Soty mesh permissions unavailable: $e');
    }
    _myXPubKey = myXPubKey;
    try {
      await _session.start(userId: myXPubKey, userName: displayName);
      debugPrint('[mesh] started user=${_keyTag(myXPubKey)}');
      _running = true;
      _lastError = null;
      debugPrint('Soty mesh ready: nodes=${_nodes.length}');
    } catch (e) {
      _running = false;
      _lastError = e.toString();
      rethrow;
    }
  }

  @override
  Future<void> stop() async {
    _running = false;
    await _msgSub?.cancel();
    await _nodeSub?.cancel();
    await _session.stop();
  }

  /// Pauses the mesh BLE scan while LoRa owns the shared BLE central.
  Future<void> pauseBleScan() async {
    final session = _session;
    if (session is MeshBleScanGate) {
      await (session as MeshBleScanGate).pauseBleScan();
    }
  }

  /// Releases a pause taken with [pauseBleScan].
  Future<void> resumeBleScan() async {
    final session = _session;
    if (session is MeshBleScanGate) {
      await (session as MeshBleScanGate).resumeBleScan();
    }
  }

  @override
  Future<Channel?> send(Envelope envelope, {bool directOnly = false}) async {
    if (!_running) return null;
    if (directOnly && !_nodes.containsKey(envelope.recipientPubKey)) {
      // Mesh is a broadcast medium: sendText succeeds even when nobody in
      // radio range holds the file. Claiming a direct-only slice was delivered
      // would stop the caller before it tries the relay's live channel, so
      // only a recipient that actually announced itself over the mesh counts.
      return null;
    }
    if (_seenIds.contains(envelope.id)) {
      // Already relayed through the mesh — do not flood the network.
      return Channel.mesh;
    }
    _seenIds.add(envelope.id);
    final payload = envelope.encode();
    try {
      // A bulk slice is base64-heavy and takes much longer over BLE than a
      // text frame; the processor gives it a matching budget.
      final timeout = payload.length > 4096
          ? const Duration(seconds: 120)
          : const Duration(seconds: 15);
      final session = _session;
      final int delivered;
      if (session is MeshDeliveryCount) {
        delivered = await (session as MeshDeliveryCount)
            .sendTextWithCount(payload)
            .timeout(timeout);
      } else {
        await session.sendText(payload).timeout(timeout);
        // A session without delivery counts keeps the historical contract
        // (custom test sessions are treated as accepted).
        delivered = 1;
      }
      if (delivered <= 0) {
        debugPrint(
          '[mesh] no receiver accepted id=${envelope.id} '
          'bytes=${payload.length}',
        );
        _seenIds.remove(envelope.id);
        return null;
      }
      debugPrint(
        '[mesh] send dispatched id=${envelope.id} bytes=${payload.length} '
        'receivers=$delivered',
      );
      return Channel.mesh;
    } catch (e) {
      debugPrint('[mesh] send FAILED id=${envelope.id} err=$e');
      _seenIds.remove(envelope.id);
      return null;
    }
  }

  Future<void> _onMessage(MeshMessage msg) async {
    // Mesh library may auto-forward; enforce the hop ladder explicitly.
    if (msg.hopCount > maxRelayHops) return;

    // Reject oversized payloads before JSON parsing (H2/H4 in the audit).
    if (msg.payload.length > limits.maxFrameBytes) return;

    if (msg.payload.startsWith(meshRelayFramePrefix)) {
      _onRelayFrame(msg);
      return;
    }

    Envelope? envelope;
    try {
      envelope = Envelope.decode(msg.payload);
    } catch (_) {
      // Not a DTM envelope (e.g. plugin beacon) — ignore.
      return;
    }
    if (!_seenIds.add(envelope.id)) return;

    debugPrint(
      '[mesh] recv id=${envelope.id} hops=${msg.hopCount} '
      'from=${msg.senderId}',
    );

    final sink = _sink;
    if (sink != null && _running) {
      await sink.process(
        envelope,
        source: TransportSource.mesh,
        hops: msg.hopCount,
      );
    }
  }

  void _onNodeChanged(MeshNode node) {
    _nodes.remove(node.id);
    _nodes[node.id] = node;
    while (_nodes.length > limits.maxSeenIds) {
      _nodes.remove(_nodes.keys.first);
    }
    debugPrint('[mesh] node seen nodes=${_nodes.length}');
    // Cooldown timestamps are per transport address; a hostile or busy radio
    // can invent new ids forever, so drop entries the node book no longer has.
    if (_relaySentTo.length > limits.maxSeenIds) {
      _relaySentTo.removeWhere((id, _) => !_nodes.containsKey(id));
    }
    if (!_deviceEvents.isClosed) _deviceEvents.add(node);
    unawaited(_publishNode(node));
    unawaited(_maybeShareRelays(node.id));
  }

  /// A control frame is never stored, never relayed by us and accepted only
  /// from a direct neighbour (the library may forward, so hops are checked).
  void _onRelayFrame(MeshMessage msg) {
    if (relayShareEnabled?.call() != true) return;
    // The plugin reflects a broadcast back to its sender; our own list is not
    // something to import as if it came from somebody else.
    if (msg.senderId == _myXPubKey) return;
    final List<SharedRelay> relays;
    try {
      relays = decodeMeshRelayFrame(msg.payload, hops: msg.hopCount);
    } on FormatException {
      return;
    }
    if (relays.isEmpty) return;
    debugPrint(
      '[mesh] relay frame n=${relays.length} hops=${msg.hopCount} '
      'from=${_keyTag(msg.senderId)} '
      '${relays.map((r) => r.addr).join(',')}',
    );
    onRelayList?.call(msg.senderId, relays);
  }

  Future<void> _maybeShareRelays(String nodeId) async {
    if (relayShareEnabled?.call() != true) return;
    final source = relayShareSource?.call() ?? const <SharedRelay>[];
    final relays = source
        .where((relay) => relay.isShareable)
        .take(limits.maxSharedRelays)
        .toList(growable: false);
    if (relays.isEmpty) return;
    final now = DateTime.now();
    final last = _relaySentTo[nodeId];
    if (last != null && now.difference(last) < limits.relayShareCooldown) {
      return;
    }
    _relaySentTo[nodeId] = now;
    try {
      await _session.sendText(encodeMeshRelayFrame(relays));
      debugPrint(
        '[mesh] relay frame sent n=${relays.length} '
        '${relays.map((r) => r.addr).join(',')}',
      );
    } catch (e) {
      // Best-effort, like every other mesh send.
      debugPrint('[mesh] relay frame send failed: $e');
    }
  }

  /// A mesh node id is a transport address — a MAC on some radios — and only
  /// identities already imported count as peers, so a stranger's handset must
  /// not show up in the peer list just because it was heard over the mesh.
  Future<void> _publishNode(MeshNode node) async {
    final isKnown = _isKnownPeer;
    if (isKnown != null) {
      try {
        if (!await isKnown(node.id)) return;
      } catch (_) {
        return;
      }
    }
    _peers.add(
      DtmPeer(
        pubKey: node.id,
        displayName: node.name,
        lastSeen: node.lastSeen,
        online: node.isOnline(),
      ),
    );
  }

  Future<void> dispose() async {
    await stop();
    await _peers.close();
    await _deviceEvents.close();
  }
}

/// Snapshot of the offline transport, so the UI can tell "mesh is off" from
/// "mesh is on but nobody is in range" without guessing from a peer count.
class MeshStatus {
  final bool running;
  final MeshPermissionStatus? permissions;
  final int nodeCount;
  final String? lastError;

  const MeshStatus({
    required this.running,
    required this.permissions,
    required this.nodeCount,
    required this.lastError,
  });

  /// True when the radio is live and allowed to use it.
  bool get usable => running && (permissions?.ok ?? true);

  @override
  String toString() =>
      'MeshStatus(running: $running, nodes: $nodeCount, '
      'permissions: $permissions, lastError: $lastError)';
}

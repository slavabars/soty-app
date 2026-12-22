import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;

import '../../../models/envelope.dart';
import '../../../models/peer.dart';
import '../../host/rate_limiter.dart';
import '../../security_limits.dart' as limits;
import '../../util/capped_set.dart';
import '../transport.dart';
import 'lora_codec.dart';
import 'lora_fragment.dart';
import 'lora_link.dart';

/// How a running LoRa transport participates in dispatch.
enum LoraMode {
  /// Radio is off: the link is stopped and nothing is sent.
  off,

  /// Radio is tried only when no primary transport accepted the envelope.
  fallback,

  /// Radio is tried in parallel with every other running transport.
  always,
}

/// LoRa transport: fragments one Soty envelope into Meshtastic `PRIVATE_APP`
/// payloads and reassembles envelopes heard on the radio.
///
/// It is text-only and broadcast: media never enters this channel, and a
/// `directOnly` send is refused because the radio cannot promise a particular
/// recipient heard it. Authenticity still comes from the envelope signature,
/// never from the Meshtastic node number.
class LoraTransport implements FallbackTransport {
  LoraTransport({
    required this.link,
    LoraMode mode = LoraMode.fallback,
    Duration assemblyTtl = limits.loraAssemblyTtl,
    Duration sweepInterval = limits.loraAssemblySweep,
    Duration fragmentGap = limits.loraFragmentGap,
    int Function()? messageId,
  }) : _mode = mode,
       _assemblyTtl = assemblyTtl,
       _sweepInterval = sweepInterval,
       _fragmentGap = fragmentGap,
       _messageId = messageId;

  final LoraLink link;
  final Duration _assemblyTtl;
  final Duration _sweepInterval;
  final Duration _fragmentGap;
  final int Function()? _messageId;
  LoraMode _mode;

  final CappedSet<String> _seenIds = CappedSet<String>();
  final CappedSet<String> _completedAssemblies = CappedSet<String>();
  final RateLimiter _inboundPerSender = RateLimiter(
    limitPerWindow: limits.loraInboundPerWindow,
    windowSeconds: 60,
    maxKeys: 256,
  );
  final RateLimiter _inboundGlobal = RateLimiter(
    limitPerWindow: limits.loraInboundGlobalPerWindow,
    windowSeconds: 60,
    maxKeys: 1,
  );
  final Map<String, _AssemblyEntry> _assemblies = <String, _AssemblyEntry>{};
  final _peers = StreamController<DtmPeer>.broadcast();
  final _random = Random();

  EnvelopeSink? _sink;
  StreamSubscription<LoraPacket>? _packetSub;
  StreamSubscription<LoraLinkState>? _stateSub;
  Timer? _sweepTimer;
  bool _running = false;
  bool _disposed = false;
  LoraLinkState _linkState = LoraLinkState.disconnected;
  int _sentFragments = 0;
  int _receivedFragments = 0;
  int _droppedFragments = 0;
  String? _lastError;

  @override
  Channel get channel => Channel.lora;

  @override
  String get name => channel.wireName;

  /// Text only, with the LoRa plaintext ceiling. This is what keeps a photo or
  /// a voice note from ever reaching the radio.
  @override
  TransportCapabilities get capabilities => const TransportCapabilities(
    media: false,
    maxTextBytes: limits.loraMaxTextBytes,
  );

  @override
  bool get isRunning =>
      _running && _mode != LoraMode.off && _linkState == LoraLinkState.ready;

  LoraMode get mode => _mode;

  @override
  bool get isFallback => _mode == LoraMode.fallback;

  @override
  Stream<DtmPeer> get peers => _peers.stream;

  LoraStatus get status => LoraStatus(
    running: _running,
    link: _linkState,
    endpoint: link.describe,
    sentFragments: _sentFragments,
    receivedFragments: _receivedFragments,
    droppedFragments: _droppedFragments,
    assemblies: _assemblies.length,
    lastError: _lastError ?? link.lastError,
  );

  @override
  void setEnvelopeSink(EnvelopeSink sink) {
    _sink = sink;
    _linkState = link.state;
    _packetSub ??= link.inbound.listen(_onPacket);
  }

  @override
  Future<void> start({
    required String myEdPubKey,
    required String myXPubKey,
    required String displayName,
  }) async {
    if (_disposed || _running) return;
    _running = true;
    _linkState = link.state;
    // Track the link even when no sink is attached: `isRunning` is part of
    // dispatch and must not depend on a consumer subscribing first.
    _stateSub ??= link.states.listen(_onLinkState);
    _sweepTimer ??= Timer.periodic(_sweepInterval, (_) => _sweep());
    if (_mode != LoraMode.off) {
      await link.start();
      _linkState = link.state;
    }
  }

  /// Applies a settings change without recreating the transport. Turning the
  /// radio off stops the link; turning fallback/always back on reconnects.
  Future<void> setMode(LoraMode mode) async {
    if (_mode == mode) return;
    _mode = mode;
    if (mode == LoraMode.off) {
      await link.stop();
      _linkState = LoraLinkState.disconnected;
      return;
    }
    if (_running && !link.isReady) {
      await link.start();
      _linkState = link.state;
    }
  }

  @override
  Future<void> stop() async {
    _running = false;
    _sweepTimer?.cancel();
    _sweepTimer = null;
    _assemblies.clear();
    await link.stop();
    _linkState = LoraLinkState.disconnected;
  }

  @override
  Future<Channel?> send(Envelope envelope, {bool directOnly = false}) async {
    if (!isRunning) return null;
    // The radio broadcasts; it cannot promise that one particular recipient
    // heard a direct-only slice. Never claim that guarantee.
    if (directOnly) return null;
    if (_seenIds.contains(envelope.id)) return Channel.lora;

    final Uint8List encoded;
    try {
      encoded = LoraEnvelopeCodec.encode(envelope);
    } catch (_) {
      return null;
    }
    if (encoded.length > limits.loraMaxEnvelopeBytes) {
      _lastError = 'envelope is larger than the LoRa text ceiling';
      return null;
    }

    final List<Uint8List> fragments;
    try {
      fragments = LoraFragment.split(encoded, _nextMessageId());
    } on ArgumentError {
      return null;
    }
    if (fragments.length > limits.maxLoraFragments) return null;

    try {
      for (var index = 0; index < fragments.length; index++) {
        if (index > 0 && _fragmentGap > Duration.zero) {
          await Future<void>.delayed(_fragmentGap);
        }
        await link.send(fragments[index]).timeout(limits.loraSendTimeout);
        _sentFragments++;
      }
    } catch (error) {
      _lastError = error.toString();
      debugPrint('[lora] send FAILED id=${envelope.id} err=$error');
      return null;
    }

    _seenIds.add(envelope.id);
    debugPrint(
      '[lora] send id=${envelope.id} bytes=${encoded.length} '
      'fragments=${fragments.length}',
    );
    return Channel.lora;
  }

  void _onPacket(LoraPacket packet) {
    if (!_running) return;
    if (!_inboundPerSender.allow('${packet.from}') ||
        !_inboundGlobal.allow('global')) {
      _drop();
      return;
    }
    _receivedFragments++;

    final LoraFragment fragment;
    try {
      fragment = LoraFragment.parse(packet.payload);
    } catch (_) {
      _drop();
      return;
    }

    final key = '${packet.from}:${fragment.messageId}';
    if (_completedAssemblies.contains(key)) return;

    var entry = _assemblies[key];
    if (entry == null) {
      if (!_makeRoom(packet.from)) {
        _drop();
        return;
      }
      entry = _AssemblyEntry(
        sender: packet.from,
        assembly: LoraAssembly(
          total: fragment.total,
          startedAt: DateTime.now(),
        ),
      );
      _assemblies[key] = entry;
    }

    final bool complete;
    try {
      complete = entry.assembly.add(fragment);
    } catch (_) {
      _drop(key);
      return;
    }
    if (!complete) return;

    final Uint8List bytes;
    try {
      bytes = entry.assembly.assemble();
    } catch (_) {
      _drop(key);
      return;
    }
    _assemblies.remove(key);
    _completedAssemblies.add(key);

    final Envelope envelope;
    try {
      envelope = LoraEnvelopeCodec.decode(bytes);
    } catch (_) {
      _drop();
      return;
    }
    if (!_seenIds.add(envelope.id)) return;

    final sink = _sink;
    if (sink != null) {
      unawaited(
        sink
            .process(
              envelope,
              source: TransportSource.lora,
              hops: packet.hopLimit,
            )
            .catchError((Object _) {}),
      );
    }
  }

  bool _makeRoom(int sender) {
    if (_assemblies.length >= limits.maxLoraAssemblies) _evictOldest();
    var fromSender = 0;
    for (final entry in _assemblies.values) {
      if (entry.sender == sender) fromSender++;
    }
    if (fromSender >= limits.maxLoraAssembliesPerSender) {
      _evictOldest(sender: sender);
    }
    return _assemblies.length < limits.maxLoraAssemblies;
  }

  void _evictOldest({int? sender}) {
    String? oldestKey;
    DateTime? oldestAt;
    for (final entry in _assemblies.entries) {
      if (sender != null && entry.value.sender != sender) continue;
      final started = entry.value.assembly.startedAt;
      if (oldestAt == null || started.isBefore(oldestAt)) {
        oldestAt = started;
        oldestKey = entry.key;
      }
    }
    if (oldestKey != null) _assemblies.remove(oldestKey);
  }

  void _sweep() {
    final cutoff = DateTime.now().subtract(_assemblyTtl);
    final expired = <String>[
      for (final entry in _assemblies.entries)
        if (entry.value.assembly.startedAt.isBefore(cutoff)) entry.key,
    ];
    for (final key in expired) {
      _assemblies.remove(key);
    }
  }

  void _drop([String? key]) {
    _droppedFragments++;
    if (key != null) _assemblies.remove(key);
  }

  void _onLinkState(LoraLinkState state) {
    _linkState = state;
    if (state == LoraLinkState.ready) _lastError = null;
  }

  int _nextMessageId() {
    final custom = _messageId;
    if (custom != null) {
      final value = custom();
      if (value > 0 && value <= 0xFFFFFFFF) return value;
    }
    return _random.nextInt(0x7FFFFFFF) + 1;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await stop();
    await _packetSub?.cancel();
    _packetSub = null;
    await _stateSub?.cancel();
    _stateSub = null;
    await link.dispose();
    if (!_peers.isClosed) await _peers.close();
  }
}

class _AssemblyEntry {
  _AssemblyEntry({required this.sender, required this.assembly});

  final int sender;
  final LoraAssembly assembly;
}

/// Snapshot for the settings card and logs. Nothing here is secret: endpoint,
/// counters and the last transport error only.
class LoraStatus {
  const LoraStatus({
    required this.running,
    required this.link,
    required this.endpoint,
    required this.sentFragments,
    required this.receivedFragments,
    required this.droppedFragments,
    required this.assemblies,
    required this.lastError,
  });

  final bool running;
  final LoraLinkState link;
  final String endpoint;
  final int sentFragments;
  final int receivedFragments;
  final int droppedFragments;
  final int assemblies;
  final String? lastError;

  bool get usable => running && link == LoraLinkState.ready;

  @override
  String toString() =>
      'LoraStatus(running: $running, link: $link, endpoint: $endpoint, '
      'sent: $sentFragments, received: $receivedFragments, '
      'dropped: $droppedFragments, assemblies: $assemblies, '
      'lastError: $lastError)';
}

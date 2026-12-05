import '../../models/envelope.dart';
import '../../models/peer.dart';
import '../security_limits.dart' show maxPlaintextBytes;

/// Outbound delivery channel: which network path carried an envelope.
///
/// [TransportSource] mirrors these values for inbound provenance, so one
/// vocabulary describes both directions and a channel can be compared with the
/// source an envelope arrived from.
enum Channel {
  p2p('p2p'),
  mesh('mesh'),
  host('host'),
  lora('lora');

  const Channel(this.wireName);

  /// Stable name used in logs and persisted provenance.
  final String wireName;

  /// Parses a persisted or logged channel name; unknown names return `null`
  /// instead of silently mapping to a live channel.
  static Channel? fromWireName(String name) {
    for (final channel in Channel.values) {
      if (channel.wireName == name) return channel;
    }
    return null;
  }
}

/// Where an envelope arrived from.
enum TransportSource { mesh, p2p, host, lora }

/// What a transport can carry.
///
/// Callers filter candidates by these before attempting a send: media never
/// goes to a channel with [media] false, and a text larger than [maxTextBytes]
/// is rejected before it reaches the wire.
class TransportCapabilities {
  const TransportCapabilities({
    this.media = true,
    this.maxTextBytes = maxPlaintextBytes,
  });

  /// Whether this channel can carry a media container (voice, photo, file).
  final bool media;

  /// Largest UTF-8 plaintext this channel accepts in one envelope.
  final int maxTextBytes;

  bool canCarryText(int bytes) => bytes <= maxTextBytes;
}

/// Result of one outbound dispatch attempt over every running transport.
///
/// A send may be accepted by more than one transport; [channels] keeps the
/// attempt order so a caller can record which channel carried the message
/// first without losing the alternatives.
class SendOutcome {
  const SendOutcome({required this.envelopeId, required this.channels});

  final String envelopeId;

  /// Channels that accepted the envelope, in the order they accepted it:
  /// [firstChannel] is the one that actually carried it first, so a badge can
  /// name it while slower transports are still dialling.
  final List<Channel> channels;

  bool get accepted => channels.isNotEmpty;

  Channel? get firstChannel => channels.isEmpty ? null : channels.first;
}

/// Anything that can ingest an incoming envelope (today: [EnvelopeProcessor]).
abstract class EnvelopeSink {
  Future<void> process(
    Envelope envelope, {
    required TransportSource source,
    required int hops,
  });
}

/// A relay-only transport: it moves opaque [Envelope]s and never decrypts.
abstract class Transport {
  /// The channel this transport represents.
  Channel get channel;

  /// Log and provenance name. Real transports return [Channel.wireName];
  /// a test double may use a custom label.
  String get name;

  /// What this transport can carry.
  TransportCapabilities get capabilities;

  bool get isRunning;

  Future<void> start({
    required String myEdPubKey,
    required String myXPubKey,
    required String displayName,
  });

  Future<void> stop();

  /// Best-effort delivery of [envelope] to its recipient (or to the mesh).
  /// Returns the [Channel] that accepted it, or `null` when it was not
  /// accepted. Implementations MUST dedup by envelope [id] to avoid loops.
  /// When [directOnly] is set, the envelope may only go to its direct
  /// recipient: no relay-by-any-online-peer fallback, because a media slice
  /// must not be stored or forwarded by an uninvolved device.
  Future<Channel?> send(Envelope envelope, {bool directOnly = false});

  /// Peers discovered/reachable via this transport.
  Stream<DtmPeer> get peers;

  /// Who receives envelopes heard on this transport.
  void setEnvelopeSink(EnvelopeSink sink);
}

/// A transport that is only tried after no primary transport accepted an
/// envelope within the dispatch window. The classic case is LoRa in
/// `fallback` mode: a message goes to the radio only when p2p, mesh and every
/// relay all missed it.
abstract class FallbackTransport implements Transport {
  bool get isFallback;
}

/// Transport that exposes a synchronous peer-import method (QR / paste).
abstract class PeerImportable {
  void importPeer(DtmPeer peer);
}

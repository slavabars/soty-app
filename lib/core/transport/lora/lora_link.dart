import 'dart:typed_data';

/// One inbound `PRIVATE_APP` packet after the Meshtastic protobuf has been
/// decoded. The transport does not trust [from] for identity: it is only a
/// reassembly key, while authenticity comes from the envelope signature.
class LoraPacket {
  const LoraPacket({
    required this.from,
    required this.to,
    required this.id,
    required this.payload,
    required this.hopLimit,
  });

  final int from;
  final int to;
  final int id;
  final Uint8List payload;
  final int hopLimit;
}

enum LoraLinkState { disconnected, connecting, configuring, ready }

/// A link to one Meshtastic node: Wi-Fi TCP today, USB serial/BLE later.
/// Keeping it behind an interface makes the transport testable with a fake
/// node and lets the same fragmentation logic sit on every physical link.
abstract class LoraLink {
  Stream<LoraPacket> get inbound;

  Stream<LoraLinkState> get states;

  LoraLinkState get state;

  bool get isReady => state == LoraLinkState.ready;

  /// Human-readable endpoint for the settings card, never a secret.
  String get describe;

  String? get lastError;

  Future<void> start();

  Future<void> stop();

  /// Sends one PRIVATE_APP payload. The caller has already checked the
  /// Meshtastic payload ceiling.
  Future<void> send(Uint8List payload);

  /// Releases the link and its stream controllers.
  Future<void> dispose();
}

class LoraLinkException implements Exception {
  const LoraLinkException(this.message);

  final String message;

  @override
  String toString() => 'LoraLinkException: $message';
}

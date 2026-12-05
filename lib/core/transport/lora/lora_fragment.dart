import 'dart:math' as math;
import 'dart:typed_data';

import '../../security_limits.dart'
    show
        loraFragmentHeaderBytes,
        loraMaxFragmentPayload,
        maxLoraAssemblyBytes,
        maxLoraFragments;

/// One Soty envelope slice carried inside a Meshtastic `PRIVATE_APP` payload.
///
/// The Meshtastic frame has no application-level message id, so Soty adds a
/// small header and reassembles on the other side. The header is intentionally
/// tiny: every byte spent here is airtime on a duty-cycled shared medium.
class LoraFragment {
  const LoraFragment({
    required this.messageId,
    required this.index,
    required this.total,
    required this.payload,
  });

  static const int magic0 = 0x53; // 'S'
  static const int magic1 = 0x4C; // 'L'
  static const int version = 1;

  final int messageId;
  final int index;
  final int total;
  final Uint8List payload;

  /// Splits one encoded envelope into [maxLoraFragments]-bounded fragments.
  /// Throws [ArgumentError] when the envelope does not fit; callers reject
  /// that message instead of spending unbounded airtime.
  static List<Uint8List> split(Uint8List envelope, int messageId) {
    if (envelope.isEmpty) {
      throw ArgumentError.value(envelope, 'envelope', 'empty envelope');
    }
    if (messageId <= 0 || messageId > 0xFFFFFFFF) {
      throw ArgumentError.value(messageId, 'messageId', 'uint32 required');
    }
    final total = (envelope.length + loraMaxFragmentPayload - 1) ~/
        loraMaxFragmentPayload;
    if (total > maxLoraFragments) {
      throw ArgumentError.value(
        envelope.length,
        'envelope',
        'needs $total fragments, cap is $maxLoraFragments',
      );
    }

    final out = <Uint8List>[];
    for (var index = 0; index < total; index++) {
      final start = index * loraMaxFragmentPayload;
      final end = math.min(start + loraMaxFragmentPayload, envelope.length);
      final fragment = Uint8List(loraFragmentHeaderBytes + (end - start));
      fragment[0] = magic0;
      fragment[1] = magic1;
      fragment[2] = version;
      fragment[3] = 0;
      fragment[4] = (messageId >> 24) & 0xFF;
      fragment[5] = (messageId >> 16) & 0xFF;
      fragment[6] = (messageId >> 8) & 0xFF;
      fragment[7] = messageId & 0xFF;
      fragment[8] = index;
      fragment[9] = total;
      fragment.setRange(
        loraFragmentHeaderBytes,
        fragment.length,
        envelope,
        start,
      );
      out.add(fragment);
    }
    return out;
  }

  /// Strict parser for the untrusted radio path. A malformed fragment throws
  /// [FormatException] and is dropped by the transport.
  static LoraFragment parse(Uint8List data) {
    if (data.length < loraFragmentHeaderBytes) {
      throw const FormatException('fragment is shorter than its header');
    }
    if (data[0] != magic0 || data[1] != magic1) {
      throw const FormatException('fragment magic is wrong');
    }
    if (data[2] != version) {
      throw const FormatException('fragment version is unsupported');
    }
    if (data[3] != 0) {
      throw const FormatException('fragment flags are unsupported');
    }
    final messageId = (data[4] << 24) |
        (data[5] << 16) |
        (data[6] << 8) |
        data[7];
    if (messageId == 0) {
      throw const FormatException('fragment message id is zero');
    }
    final total = data[9];
    if (total == 0 || total > maxLoraFragments) {
      throw const FormatException('fragment total is out of bounds');
    }
    final index = data[8];
    if (index >= total) {
      throw const FormatException('fragment index is out of range');
    }
    final payloadLength = data.length - loraFragmentHeaderBytes;
    if (payloadLength <= 0 || payloadLength > loraMaxFragmentPayload) {
      throw const FormatException('fragment payload is out of bounds');
    }
    return LoraFragment(
      messageId: messageId,
      index: index,
      total: total,
      payload: Uint8List.sublistView(data, loraFragmentHeaderBytes),
    );
  }
}

/// Bounded accumulator for one envelope. The transport owns the sender and
/// message-id key; this class owns only the parts and the byte budget.
class LoraAssembly {
  LoraAssembly({required this.total, required this.startedAt});

  final int total;
  final DateTime startedAt;
  final Map<int, Uint8List> _parts = <int, Uint8List>{};
  int _bytes = 0;

  int get bytes => _bytes;
  int get partCount => _parts.length;

  /// Adds one fragment. Returns true when every part is present.
  ///
  /// A duplicate index is accepted only with byte-identical data; a conflicting
  /// duplicate throws so the transport can discard the whole assembly instead
  /// of mixing two messages.
  bool add(LoraFragment fragment) {
    if (fragment.total != total) {
      throw const FormatException('fragment total changed mid-assembly');
    }
    final existing = _parts[fragment.index];
    if (existing != null) {
      if (!_bytesEqual(existing, fragment.payload)) {
        throw const FormatException('conflicting fragment payload');
      }
      return _parts.length == total;
    }
    _bytes += fragment.payload.length;
    if (_bytes > maxLoraAssemblyBytes) {
      throw const FormatException('assembly exceeds its byte cap');
    }
    _parts[fragment.index] = fragment.payload;
    return _parts.length == total;
  }

  /// Concatenates the parts in wire order. Call only after [add] returned true.
  Uint8List assemble() {
    if (_parts.length != total) {
      throw StateError('assembly is incomplete');
    }
    final builder = BytesBuilder(copy: false);
    for (var index = 0; index < total; index++) {
      final part = _parts[index];
      if (part == null) {
        throw StateError('assembly is missing fragment $index');
      }
      builder.add(part);
    }
    return builder.takeBytes();
  }
}

bool _bytesEqual(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

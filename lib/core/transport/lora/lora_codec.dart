import 'dart:convert';
import 'dart:typed_data';

import '../../../models/envelope.dart';
import '../../crypto/hex.dart' show bytesToHex, hexToBytes, isHexOfLength;
import '../../security_limits.dart' show maxFrameBytes, maxLoraAssemblyBytes;

/// Compact binary envelope profile for LoRa.
///
/// JSON costs ~570 bytes of fixed overhead; the radio has only ~210 bytes per
/// fragment. This profile stores keys as raw bytes and the base64 ciphertext
/// as raw bytes, which roughly halves a short envelope. A JSON envelope is
/// still accepted on receive for older senders; the first byte distinguishes
/// the two (`{` for JSON, the magic below for compact).
class LoraEnvelopeCodec {
  static const int magic0 = 0x53; // 'S'
  static const int magic1 = 0x43; // 'C'
  static const int version = 1;

  static const int _flagChainLink = 0x01;

  /// Encodes one envelope. Throws [ArgumentError] when a field is malformed or
  /// the result would exceed the LoRa assembly ceiling.
  static Uint8List encode(Envelope envelope) {
    if (!isHexOfLength(envelope.id, 32)) {
      throw ArgumentError.value(envelope.id, 'id', '32-byte hex required');
    }
    if (!isHexOfLength(envelope.senderPubKey, 32) ||
        !isHexOfLength(envelope.recipientPubKey, 32) ||
        !isHexOfLength(envelope.ephemeralPubKey, 32)) {
      throw ArgumentError('envelope keys must be 32-byte hex');
    }
    if (!isHexOfLength(envelope.signature, 64)) {
      throw ArgumentError.value(envelope.signature, 'signature', '64-byte hex');
    }
    final hasChain = envelope.chainLink.isNotEmpty;
    if (hasChain && !isHexOfLength(envelope.chainLink, 32)) {
      throw ArgumentError('chainLink must be 32-byte hex');
    }
    if (envelope.ciphertext.length > maxLoraAssemblyBytes) {
      throw ArgumentError.value(
        envelope.ciphertext.length,
        'ciphertext',
        'ciphertext exceeds the LoRa assembly cap',
      );
    }
    final ciphertext = base64Decode(envelope.ciphertext);
    if (ciphertext.isEmpty) {
      throw ArgumentError('ciphertext is empty');
    }

    final writer = _Writer()
      ..byte(magic0)
      ..byte(magic1)
      ..byte(version)
      ..byte(hasChain ? _flagChainLink : 0)
      ..bytes(hexToBytes(envelope.id))
      ..bytes(hexToBytes(envelope.senderPubKey))
      ..bytes(hexToBytes(envelope.recipientPubKey))
      ..varint(envelope.timestamp)
      ..bytes(hexToBytes(envelope.ephemeralPubKey))
      ..bytes(hexToBytes(envelope.signature))
      ..varint(ciphertext.length)
      ..bytes(ciphertext);
    if (hasChain) writer.bytes(hexToBytes(envelope.chainLink));

    final out = writer.take();
    if (out.length > maxLoraAssemblyBytes) {
      throw ArgumentError.value(
        out.length,
        'envelope',
        'compact envelope exceeds the LoRa assembly cap',
      );
    }
    return out;
  }

  /// Decodes either the compact profile or a JSON envelope. Every length is
  /// checked before allocation and malformed input throws [FormatException].
  static Envelope decode(Uint8List data) {
    if (data.isEmpty) {
      throw const FormatException('empty LoRa envelope');
    }
    if (data.length > maxLoraAssemblyBytes) {
      throw const FormatException('LoRa envelope exceeds the assembly cap');
    }
    if (data[0] == 0x7B) {
      return Envelope.decode(utf8.decode(data), maxBytes: maxLoraAssemblyBytes);
    }
    if (data.length < 4 || data[0] != magic0 || data[1] != magic1) {
      throw const FormatException('LoRa envelope magic is wrong');
    }
    if (data[2] != version) {
      throw const FormatException('LoRa envelope version is unsupported');
    }
    final flags = data[3];
    if ((flags & ~_flagChainLink) != 0) {
      throw const FormatException('LoRa envelope flags are unsupported');
    }

    final reader = _Reader(Uint8List.sublistView(data, 4));
    final id = bytesToHex(reader.take(32));
    final sender = bytesToHex(reader.take(32));
    final recipient = bytesToHex(reader.take(32));
    final timestamp = reader.varint();
    if (timestamp < 0) {
      throw const FormatException('LoRa envelope timestamp is negative');
    }
    final ephemeral = bytesToHex(reader.take(32));
    final signature = bytesToHex(reader.take(64));
    final ciphertextLength = reader.varint();
    if (ciphertextLength <= 0 || ciphertextLength > maxFrameBytes) {
      throw const FormatException('LoRa envelope ciphertext is out of bounds');
    }
    final ciphertext = base64Encode(reader.take(ciphertextLength));
    final chainLink =
        (flags & _flagChainLink) != 0 ? bytesToHex(reader.take(32)) : '';
    if (!reader.isDone) {
      throw const FormatException('trailing bytes after the LoRa envelope');
    }

    // Reuse the same strict field validation and hex checks as JSON.
    return Envelope.fromJson(<String, dynamic>{
      'id': id,
      'senderPubKey': sender,
      'recipientPubKey': recipient,
      'timestamp': timestamp,
      'ciphertext': ciphertext,
      'ephemeralPubKey': ephemeral,
      'signature': signature,
      'chainLink': chainLink,
    });
  }
}

class _Writer {
  final BytesBuilder _out = BytesBuilder(copy: false);

  void byte(int value) => _out.addByte(value & 0xFF);

  void bytes(List<int> value) => _out.add(value);

  void varint(int value) {
    if (value < 0) throw ArgumentError.value(value, 'value', 'negative varint');
    var v = value;
    while (v >= 0x80) {
      _out.addByte((v & 0x7F) | 0x80);
      v >>= 7;
    }
    _out.addByte(v);
  }

  Uint8List take() => _out.takeBytes();
}

class _Reader {
  _Reader(this._data);

  final Uint8List _data;
  int _offset = 0;

  bool get isDone => _offset >= _data.length;

  Uint8List take(int length) {
    if (length < 0 || _offset + length > _data.length) {
      throw const FormatException('truncated LoRa envelope field');
    }
    final out = Uint8List.sublistView(_data, _offset, _offset + length);
    _offset += length;
    return out;
  }

  int varint() {
    var result = 0;
    var shift = 0;
    while (true) {
      if (_offset >= _data.length) {
        throw const FormatException('truncated LoRa envelope varint');
      }
      final byte = _data[_offset++];
      result |= (byte & 0x7F) << shift;
      if ((byte & 0x80) == 0) return result;
      shift += 7;
      if (shift > 63) {
        throw const FormatException('LoRa envelope varint is too long');
      }
    }
  }
}

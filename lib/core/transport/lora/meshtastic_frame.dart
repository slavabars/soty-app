import 'dart:typed_data';

import '../../security_limits.dart' show loraMaxStreamFrameBytes;

const int _frameStart0 = 0x94;
const int _frameStart1 = 0xC3;
const int _frameHeaderBytes = 4;

/// Frames one Meshtastic Stream API message the way the USB serial and TCP
/// ports do: `0x94 0xC3`, a big-endian uint16 length, then the protobuf.
///
/// The decoder is shared by the TCP link and a future serial link. It discards
/// console text before the marker, so a USB stream that interleaves ANSI log
/// lines with frames still yields clean messages.
class MeshtasticFrameDecoder {
  MeshtasticFrameDecoder({this.maxFrameBytes = loraMaxStreamFrameBytes});

  final int maxFrameBytes;
  final List<int> _buffer = <int>[];

  /// Consumes [chunk] and returns every complete frame now available.
  List<Uint8List> add(List<int> chunk) {
    if (chunk.isEmpty) return const <Uint8List>[];
    _buffer.addAll(chunk);

    final frames = <Uint8List>[];
    var scanFrom = 0;
    while (true) {
      final marker = _findMarker(scanFrom);
      if (marker < 0) {
        // Keep a trailing 0x94: the next chunk may start with 0xC3.
        scanFrom = _buffer.isNotEmpty && _buffer.last == _frameStart0
            ? _buffer.length - 1
            : _buffer.length;
        break;
      }
      if (_buffer.length < marker + _frameHeaderBytes) {
        scanFrom = marker;
        break;
      }
      final length = (_buffer[marker + 2] << 8) | _buffer[marker + 3];
      if (length == 0 || length > maxFrameBytes) {
        // The declared length cannot be trusted. Drop only the marker and
        // rescan; the "length" bytes may contain the next valid marker.
        scanFrom = marker + 1;
        continue;
      }
      final end = marker + _frameHeaderBytes + length;
      if (_buffer.length < end) {
        scanFrom = marker;
        break;
      }
      frames.add(Uint8List.fromList(_buffer.sublist(
        marker + _frameHeaderBytes,
        end,
      )));
      scanFrom = end;
    }

    if (scanFrom > 0) _buffer.removeRange(0, scanFrom);
    return frames;
  }

  void reset() => _buffer.clear();

  int _findMarker(int from) {
    for (var i = from; i + 1 < _buffer.length; i++) {
      if (_buffer[i] == _frameStart0 && _buffer[i + 1] == _frameStart1) {
        return i;
      }
    }
    return -1;
  }
}

/// Wraps one protobuf message in the Stream API frame.
Uint8List encodeMeshtasticFrame(Uint8List payload) {
  if (payload.isEmpty) {
    throw ArgumentError.value(payload, 'payload', 'empty frame');
  }
  if (payload.length > 0xFFFF) {
    throw ArgumentError.value(payload, 'payload', 'frame is too large');
  }
  final out = Uint8List(_frameHeaderBytes + payload.length);
  out[0] = _frameStart0;
  out[1] = _frameStart1;
  out[2] = payload.length >> 8;
  out[3] = payload.length & 0xFF;
  out.setRange(_frameHeaderBytes, out.length, payload);
  return out;
}

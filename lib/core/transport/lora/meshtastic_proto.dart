import 'dart:typed_data';

/// Meshtastic `PortNum` value for opaque application payloads. Soty uses it
/// as a modem: the envelope is carried byte-for-byte and Meshtastic identity,
/// channels and encryption are never used by the app.
const int meshtasticPrivateAppPortnum = 256;

/// Broadcast address used for every LoRa envelope. LoRa is a shared medium;
/// addressing is done by the X25519 recipient key inside the envelope.
const int meshtasticBroadcastAddress = 0xFFFFFFFF;

/// The subset of Meshtastic protobufs the modem path needs. A hand-written
/// codec keeps the app free of generated code and makes every length and
/// varint bound explicit.
class ProtoWriter {
  final BytesBuilder _out = BytesBuilder(copy: false);

  void _varint(int value) {
    if (value < 0) {
      throw ArgumentError.value(value, 'value', 'varint must be non-negative');
    }
    var v = value;
    while (v >= 0x80) {
      _out.addByte((v & 0x7F) | 0x80);
      v >>= 7;
    }
    _out.addByte(v);
  }

  void _tag(int field, int wireType) {
    if (field <= 0) {
      throw ArgumentError.value(field, 'field', 'field numbers start at 1');
    }
    _varint((field << 3) | wireType);
  }

  void uint32(int field, int value) {
    if (value < 0 || value > 0xFFFFFFFF) {
      throw ArgumentError.value(value, 'value', 'uint32 out of range');
    }
    _tag(field, 0);
    _varint(value);
  }

  void bytes(int field, List<int> value) {
    _tag(field, 2);
    _varint(value.length);
    _out.add(value);
  }

  void fixed32(int field, int value) {
    if (value < 0 || value > 0xFFFFFFFF) {
      throw ArgumentError.value(value, 'value', 'fixed32 out of range');
    }
    _tag(field, 5);
    _out.addByte(value & 0xFF);
    _out.addByte((value >> 8) & 0xFF);
    _out.addByte((value >> 16) & 0xFF);
    _out.addByte((value >> 24) & 0xFF);
  }

  void message(int field, ProtoWriter value) => bytes(field, value.takeBytes());

  Uint8List takeBytes() => _out.takeBytes();
}

class ProtoReader {
  ProtoReader(this._data);

  final Uint8List _data;
  int _offset = 0;

  bool get isDone => _offset >= _data.length;

  int readVarint() {
    var result = 0;
    var shift = 0;
    while (true) {
      if (_offset >= _data.length) {
        throw const FormatException('truncated varint');
      }
      final byte = _data[_offset++];
      result |= (byte & 0x7F) << shift;
      if ((byte & 0x80) == 0) return result;
      shift += 7;
      if (shift > 63) {
        throw const FormatException('varint is too long');
      }
    }
  }

  int readTag() => readVarint();

  int readFixed32() {
    if (_offset + 4 > _data.length) {
      throw const FormatException('truncated fixed32 field');
    }
    final value = _data[_offset] |
        (_data[_offset + 1] << 8) |
        (_data[_offset + 2] << 16) |
        (_data[_offset + 3] << 24);
    _offset += 4;
    return value;
  }

  Uint8List readBytes() {
    final length = readVarint();
    if (length < 0 || length > _data.length - _offset) {
      throw const FormatException('truncated length-delimited field');
    }
    final out = Uint8List.sublistView(_data, _offset, _offset + length);
    _offset += length;
    return out;
  }

  void skip(int wireType) {
    switch (wireType) {
      case 0:
        readVarint();
        return;
      case 1:
        _advance(8);
        return;
      case 2:
        readBytes();
        return;
      case 5:
        _advance(4);
        return;
      default:
        throw FormatException('unsupported wire type $wireType');
    }
  }

  void _advance(int length) {
    if (length < 0 || length > _data.length - _offset) {
      throw const FormatException('truncated fixed-width field');
    }
    _offset += length;
  }
}

int _uint32(int value, String field) {
  if (value < 0 || value > 0xFFFFFFFF) {
    throw FormatException('$field is not a uint32');
  }
  return value;
}

/// One `MeshPacket` decoded from a `FromRadio` frame. Only the fields the Soty
/// modem path consumes are kept; everything else is skipped by the protobuf
/// reader.
class MeshtasticPacket {
  const MeshtasticPacket({
    required this.from,
    required this.to,
    required this.id,
    required this.portnum,
    required this.payload,
    required this.hopLimit,
  });

  final int from;
  final int to;
  final int id;
  final int portnum;
  final Uint8List payload;
  final int hopLimit;

  static MeshtasticPacket parse(Uint8List data) {
    final reader = ProtoReader(data);
    var from = 0;
    var to = 0;
    var id = 0;
    var hopLimit = 0;
    var portnum = 0;
    var payload = Uint8List(0);

    while (!reader.isDone) {
      final tag = reader.readTag();
      final field = tag >> 3;
      final wire = tag & 7;
      if (field == 1 && wire == 5) {
        from = reader.readFixed32();
      } else if (field == 2 && wire == 5) {
        to = reader.readFixed32();
      } else if (field == 4 && wire == 2) {
        final decoded = _parseData(reader.readBytes());
        portnum = decoded.portnum;
        payload = decoded.payload;
      } else if (field == 6 && wire == 5) {
        id = reader.readFixed32();
      } else if (field == 9 && wire == 0) {
        final value = reader.readVarint();
        if (value < 0 || value > 255) {
          throw const FormatException('hop_limit is out of range');
        }
        hopLimit = value;
      } else if (field == 3 && wire == 0) {
        _uint32(reader.readVarint(), 'channel');
      } else if (field == 10 && wire == 0) {
        reader.readVarint();
      } else {
        reader.skip(wire);
      }
    }

    return MeshtasticPacket(
      from: from,
      to: to,
      id: id,
      portnum: portnum,
      payload: payload,
      hopLimit: hopLimit,
    );
  }
}

class _DecodedData {
  const _DecodedData(this.portnum, this.payload);

  final int portnum;
  final Uint8List payload;
}

_DecodedData _parseData(Uint8List data) {
  final reader = ProtoReader(data);
  var portnum = 0;
  var payload = Uint8List(0);
  while (!reader.isDone) {
    final tag = reader.readTag();
    final field = tag >> 3;
    final wire = tag & 7;
    if (field == 1 && wire == 0) {
      portnum = reader.readVarint();
    } else if (field == 2 && wire == 2) {
      payload = reader.readBytes();
    } else {
      reader.skip(wire);
    }
  }
  return _DecodedData(portnum, payload);
}

/// One `FromRadio` frame. Config frames are mostly ignored; the modem path
/// needs the config-complete marker and, for diagnostics, the local node
/// number.
class MeshtasticFromRadio {
  const MeshtasticFromRadio({
    this.packet,
    this.configCompleteId,
    this.myNodeNum,
  });

  final MeshtasticPacket? packet;
  final int? configCompleteId;
  final int? myNodeNum;

  static MeshtasticFromRadio parse(Uint8List data) {
    final reader = ProtoReader(data);
    MeshtasticPacket? packet;
    int? configCompleteId;
    int? myNodeNum;

    while (!reader.isDone) {
      final tag = reader.readTag();
      final field = tag >> 3;
      final wire = tag & 7;
      if (field == 2 && wire == 2) {
        packet = MeshtasticPacket.parse(reader.readBytes());
      } else if (field == 3 && wire == 2) {
        myNodeNum = _parseMyInfo(reader.readBytes());
      } else if (field == 7 && wire == 0) {
        configCompleteId = reader.readVarint();
      } else {
        reader.skip(wire);
      }
    }

    return MeshtasticFromRadio(
      packet: packet,
      configCompleteId: configCompleteId,
      myNodeNum: myNodeNum,
    );
  }
}

int? _parseMyInfo(Uint8List data) {
  final reader = ProtoReader(data);
  int? nodeNum;
  while (!reader.isDone) {
    final tag = reader.readTag();
    final field = tag >> 3;
    final wire = tag & 7;
    if (field == 1 && wire == 0) {
      nodeNum = _uint32(reader.readVarint(), 'my_node_num');
    } else {
      reader.skip(wire);
    }
  }
  return nodeNum;
}

/// Parses the `packet` field of a `ToRadio` frame. Used by tests and by the
/// fake node; production code only writes `ToRadio`.
MeshtasticPacket? parseToRadioPacket(Uint8List data) {
  final reader = ProtoReader(data);
  while (!reader.isDone) {
    final tag = reader.readTag();
    final field = tag >> 3;
    final wire = tag & 7;
    if (field == 1 && wire == 2) {
      return MeshtasticPacket.parse(reader.readBytes());
    }
    reader.skip(wire);
  }
  return null;
}

/// Parses a `want_config_id` request. Used by the fake node in tests.
int? parseWantConfigId(Uint8List data) {
  final reader = ProtoReader(data);
  while (!reader.isDone) {
    final tag = reader.readTag();
    final field = tag >> 3;
    final wire = tag & 7;
    if (field == 3 && wire == 0) return reader.readVarint();
    reader.skip(wire);
  }
  return null;
}

Uint8List encodeWantConfig(int id) {
  return (ProtoWriter()..uint32(3, id)).takeBytes();
}

/// Encodes one `ToRadio.packet` carrying a PRIVATE_APP payload. `from` is
/// deliberately omitted: the firmware fills the local node number.
Uint8List encodePrivateApp({
  required int packetId,
  required Uint8List payload,
  int to = meshtasticBroadcastAddress,
  int channel = 0,
  int hopLimit = 3,
}) {
  if (packetId <= 0) {
    throw ArgumentError.value(
      packetId,
      'packetId',
      'packet id must be positive',
    );
  }
  final data = ProtoWriter()
    ..uint32(1, meshtasticPrivateAppPortnum)
    ..bytes(2, payload);
  final packet = ProtoWriter()
    ..fixed32(2, to)
    ..uint32(3, channel)
    ..message(4, data)
    ..fixed32(6, packetId)
    ..uint32(9, hopLimit);
  return (ProtoWriter()..message(1, packet)).takeBytes();
}

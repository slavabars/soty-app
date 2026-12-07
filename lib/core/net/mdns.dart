import 'dart:convert';
import 'dart:typed_data';

/// One parsed mDNS record. Only the fields its [type] uses are meaningful;
/// `A`/`AAAA` fill [addresses], `PTR`/`SRV` fill [target], `SRV` fills [port]
/// and `TXT` fills [txt].
class MdnsRecord {
  MdnsRecord({
    required this.name,
    required this.type,
    this.target = '',
    this.port = 0,
    List<String>? addresses,
    Map<String, String>? txt,
  })  : addresses = addresses ?? const <String>[],
        txt = txt ?? const <String, String>{};

  final String name;
  final int type;
  final String target;
  final int port;
  final List<String> addresses;
  final Map<String, String> txt;
}

/// A service instance assembled from its PTR, SRV, TXT and address records.
class MdnsService {
  const MdnsService({
    required this.instance,
    required this.host,
    required this.port,
    required this.txt,
    required this.addresses,
  });

  /// The PTR target, e.g. `soty relay._soty._tcp.local`.
  final String instance;

  /// The SRV target host name.
  final String host;
  final int port;
  final Map<String, String> txt;
  final List<String> addresses;
}

/// Bounded parser for the subset of DNS-SD Soty needs. Every length is checked
/// before it is used, name compression is depth-limited, and record counts are
/// capped, so a hostile datagram cannot exhaust memory or loop.
class MdnsPacket {
  MdnsPacket(this.records);

  final List<MdnsRecord> records;

  static const int _typeA = 1;
  static const int _typePtr = 12;
  static const int _typeTxt = 16;
  static const int _typeAaaa = 28;
  static const int _typeSrv = 33;

  static MdnsPacket parse(Uint8List data) {
    final reader = _DnsReader(data);
    reader.u16(); // id
    reader.u16(); // flags
    final questions = reader.u16();
    if (questions > 16) {
      throw const FormatException('too many DNS questions');
    }
    final answers = reader.u16();
    final authority = reader.u16();
    final additional = reader.u16();
    for (var i = 0; i < questions; i++) {
      reader.name();
      reader.u16();
      reader.u16();
    }
    final total = answers + authority + additional;
    if (total > 64) {
      throw const FormatException('too many DNS records');
    }
    final records = <MdnsRecord>[];
    for (var i = 0; i < total; i++) {
      final name = reader.name();
      final type = reader.u16();
      reader.u16(); // class
      reader.u32(); // ttl
      final length = reader.u16();
      final end = reader.offset + length;
      if (end > data.length) {
        throw const FormatException('truncated DNS record');
      }
      switch (type) {
        case _typePtr:
          records.add(
            MdnsRecord(name: name, type: type, target: reader.name()),
          );
        case _typeSrv:
          reader.u16(); // priority
          reader.u16(); // weight
          final port = reader.u16();
          records.add(
            MdnsRecord(
              name: name,
              type: type,
              port: port,
              target: reader.name(),
            ),
          );
        case _typeTxt:
          records.add(
            MdnsRecord(
              name: name,
              type: type,
              txt: _txt(data, reader.offset, end),
            ),
          );
        case _typeA when length == 4:
          records.add(
            MdnsRecord(
              name: name,
              type: type,
              addresses: [
                '${data[reader.offset]}.${data[reader.offset + 1]}.'
                    '${data[reader.offset + 2]}.${data[reader.offset + 3]}',
              ],
            ),
          );
        case _typeAaaa when length == 16:
          records.add(
            MdnsRecord(
              name: name,
              type: type,
              addresses: [
                formatIpv6(data.sublist(reader.offset, reader.offset + 16)),
              ],
            ),
          );
      }
      reader.offset = end;
    }
    return MdnsPacket(records);
  }

  /// Instances advertised under [service] (e.g. `_soty._tcp.local`), with the
  /// best-effort address list for each SRV target. An instance without a valid
  /// SRV or without any address is skipped.
  List<MdnsService> services(String service) {
    final pointers = <String>[];
    final servers = <String, MdnsRecord>{};
    final txt = <String, Map<String, String>>{};
    final addresses = <String, List<String>>{};
    for (final record in records) {
      if (record.type == _typePtr && record.name == service) {
        pointers.add(record.target);
      } else if (record.type == _typeSrv) {
        servers[record.name] = record;
      } else if (record.type == _typeTxt) {
        txt[record.name] = record.txt;
      } else if (record.type == _typeA || record.type == _typeAaaa) {
        addresses.putIfAbsent(record.name, () => <String>[])
            .addAll(record.addresses);
      }
    }
    final out = <MdnsService>[];
    for (final instance in pointers) {
      final server = servers[instance];
      if (server == null) continue;
      final hosts = addresses[server.target];
      if (hosts == null || hosts.isEmpty) continue;
      out.add(
        MdnsService(
          instance: instance,
          host: server.target,
          port: server.port,
          txt: txt[instance] ?? const <String, String>{},
          addresses: List.unmodifiable(hosts),
        ),
      );
    }
    return out;
  }

  static Map<String, String> _txt(Uint8List data, int start, int end) {
    final out = <String, String>{};
    var offset = start;
    while (offset < end && out.length < 32) {
      final length = data[offset++];
      if (length == 0 || offset + length > end) break;
      final entry = utf8.decode(
        data.sublist(offset, offset + length),
        allowMalformed: true,
      );
      offset += length;
      final separator = entry.indexOf('=');
      if (separator <= 0) continue;
      out[entry.substring(0, separator)] = entry.substring(separator + 1);
    }
    return out;
  }
}

/// A one-shot PTR query for [service] (labels separated by dots).
Uint8List mdnsQuery(String service) {
  final builder = BytesBuilder(copy: false);
  builder.add(<int>[0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
  for (final label in service.split('.')) {
    if (label.isEmpty || label.length > 63) continue;
    builder.addByte(label.length);
    builder.add(label.codeUnits);
  }
  builder.addByte(0);
  builder.add(<int>[0, 12, 0, 1]); // PTR, IN
  return builder.takeBytes();
}

String formatIpv6(Uint8List bytes) {
  final parts = <String>[];
  for (var i = 0; i < 16; i += 2) {
    parts.add(((bytes[i] << 8) | bytes[i + 1]).toRadixString(16));
  }
  return parts.join(':');
}


/// One answer to put in a response. [data] is the RDATA payload of [type].
class MdnsAnswerRecord {
  const MdnsAnswerRecord({
    required this.name,
    required this.type,
    required this.data,
    this.ttl = 120,
  });

  final String name;
  final int type;
  final List<int> data;
  final int ttl;
}

/// DNS label encoding of [name] (`a.b` → `1a1b0`).
List<int> dnsName(String name) {
  final out = <int>[];
  for (final label in name.split('.')) {
    if (label.isEmpty) continue;
    final bytes = utf8.encode(label);
    if (bytes.length > 63) {
      throw const FormatException('DNS label too long');
    }
    out.add(bytes.length);
    out.addAll(bytes);
  }
  out.add(0);
  return out;
}

/// Encodes a DNS-SD response with [records] as answers. The header is marked
/// as an authoritative response; query id 0 matches the one-shot queries Soty
/// sends.
Uint8List mdnsAnswer(List<MdnsAnswerRecord> records) {
  final builder = BytesBuilder(copy: false);
  builder.add(<int>[0, 0, 0x84, 0x00, 0, 0]);
  builder.add(<int>[records.length >> 8, records.length & 0xFF]);
  builder.add(<int>[0, 0, 0, 0]);
  for (final record in records) {
    builder.add(dnsName(record.name));
    builder.add(<int>[record.type >> 8, record.type & 0xFF, 0, 1]);
    builder.add(<int>[
      (record.ttl >> 24) & 0xFF,
      (record.ttl >> 16) & 0xFF,
      (record.ttl >> 8) & 0xFF,
      record.ttl & 0xFF,
    ]);
    builder.add(<int>[record.data.length >> 8, record.data.length & 0xFF]);
    builder.add(record.data);
  }
  return builder.takeBytes();
}

/// Whether [data] is a query (not a response) that asks for [service].
/// Bounds-checked and count-capped, so a stray datagram on 5353 is cheap.
bool mdnsQueriesService(Uint8List data, String service) {
  if (data.length < 12) return false;
  final flags = (data[2] << 8) | data[3];
  if ((flags & 0x8000) != 0) return false; // a response, not a query
  final questions = (data[4] << 8) | data[5];
  if (questions == 0 || questions > 16) return false;
  final reader = _DnsReader(data);
  reader.u16();
  reader.u16();
  reader.u16();
  reader.u16();
  reader.u16();
  reader.u16();
  for (var i = 0; i < questions; i++) {
    String name;
    try {
      name = reader.name();
      reader.u16();
      reader.u16();
    } on FormatException {
      return false;
    }
    if (name == service) return true;
  }
  return false;
}

class _DnsReader {
  _DnsReader(this.data);

  final Uint8List data;
  int offset = 0;

  int u16() {
    if (offset + 2 > data.length) {
      throw const FormatException('truncated DNS integer');
    }
    final value = (data[offset] << 8) | data[offset + 1];
    offset += 2;
    return value;
  }

  int u32() {
    if (offset + 4 > data.length) {
      throw const FormatException('truncated DNS integer');
    }
    final value = (data[offset] << 24) |
        (data[offset + 1] << 16) |
        (data[offset + 2] << 8) |
        data[offset + 3];
    offset += 4;
    return value;
  }

  String name() => _name(0);

  String _name(int depth) {
    if (depth > 8) {
      throw const FormatException('DNS name compression loop');
    }
    final labels = <String>[];
    while (true) {
      if (offset >= data.length) {
        throw const FormatException('truncated DNS name');
      }
      final length = data[offset++];
      if (length == 0) break;
      if ((length & 0xC0) == 0xC0) {
        if (offset >= data.length) {
          throw const FormatException('truncated DNS pointer');
        }
        final pointer = ((length & 0x3F) << 8) | data[offset++];
        final saved = offset;
        if (pointer >= data.length) {
          throw const FormatException('DNS pointer out of range');
        }
        offset = pointer;
        labels.add(_name(depth + 1));
        offset = saved;
        break;
      }
      if (length > 63 || offset + length > data.length) {
        throw const FormatException('truncated DNS label');
      }
      labels.add(utf8.decode(data.sublist(offset, offset + length)));
      offset += length;
    }
    return labels.join('.').toLowerCase();
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// One `_meshtastic._tcp` service found on the LAN.
class MeshtasticEndpoint {
  const MeshtasticEndpoint(this.host, this.port);

  final String host;
  final int port;

  String get authority => '$host:$port';

  @override
  String toString() => authority;
}

/// Discovers Meshtastic nodes that advertise `_meshtastic._tcp.local.` on the
/// LAN. A one-shot mDNS query is sent from an ephemeral UDP port; the device
/// answers unicast, so the app does not need a multicast receive lock.
class MeshtasticDiscovery {
  MeshtasticDiscovery({this.timeout = const Duration(seconds: 3)});

  final Duration timeout;

  Future<List<MeshtasticEndpoint>> discover() async {
    final RawDatagramSocket socket;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    } on SocketException {
      return const <MeshtasticEndpoint>[];
    }
    final endpoints = <MeshtasticEndpoint>[];
    final seen = <String>{};
    final subscription = socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      Datagram? datagram;
      while ((datagram = socket.receive()) != null) {
        if (endpoints.length >= 16) return;
        try {
          for (final endpoint in parseMdnsResponse(datagram!.data)) {
            if (endpoints.length >= 16) break;
            if (seen.add(endpoint.authority)) endpoints.add(endpoint);
          }
        } on FormatException {
          // A malformed or unrelated datagram is ignored.
        }
      }
    });
    try {
      socket.multicastHops = 255;
      socket.send(_query(), InternetAddress('224.0.0.251'), 5353);
      await Future<void>.delayed(timeout);
    } finally {
      await subscription.cancel();
      socket.close();
    }
    return endpoints;
  }

  /// Parses one mDNS response. Public so the parser can be tested against a
  /// captured device response without opening a socket.
  static List<MeshtasticEndpoint> parseMdnsResponse(Uint8List data) {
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

    final pointers = <String>[];
    final services = <String, _Service>{};
    final addresses = <String, List<String>>{};
    final total = answers + authority + additional;
    if (total > 64) {
      throw const FormatException('too many DNS records');
    }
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
      if (type == 12) {
        pointers.add(reader.name());
      } else if (type == 33) {
        reader.u16(); // priority
        reader.u16(); // weight
        final port = reader.u16();
        services[name] = _Service(reader.name(), port);
      } else if (type == 1 && length == 4) {
        addresses.putIfAbsent(name, () => <String>[]).add(
          '${data[reader.offset]}.${data[reader.offset + 1]}.'
          '${data[reader.offset + 2]}.${data[reader.offset + 3]}',
        );
      } else if (type == 28 && length == 16) {
        final bytes = data.sublist(reader.offset, reader.offset + 16);
        addresses.putIfAbsent(name, () => <String>[]).add(
          _formatIpv6(bytes),
        );
      }
      reader.offset = end;
    }

    final endpoints = <MeshtasticEndpoint>[];
    final seen = <String>{};
    for (final pointer in pointers) {
      final service = services[pointer];
      if (service == null) continue;
      final host = addresses[service.target];
      if (host == null) continue;
      for (final address in host) {
        if (endpoints.length >= 16) break;
        final endpoint = MeshtasticEndpoint(address, service.port);
        if (seen.add(endpoint.authority)) endpoints.add(endpoint);
      }
    }
    return endpoints;
  }

  static Uint8List _query() {
    final builder = BytesBuilder(copy: false);
    builder.add(<int>[0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
    for (final label in <String>['_meshtastic', '_tcp', 'local']) {
      builder.addByte(label.length);
      builder.add(label.codeUnits);
    }
    builder.addByte(0);
    builder.add(<int>[0, 12, 0, 1]); // PTR, IN
    return builder.takeBytes();
  }

  static String _formatIpv6(Uint8List bytes) {
    final parts = <String>[];
    for (var i = 0; i < 16; i += 2) {
      parts.add(
        ((bytes[i] << 8) | bytes[i + 1]).toRadixString(16),
      );
    }
    return parts.join(':');
  }
}

class _Service {
  const _Service(this.target, this.port);

  final String target;
  final int port;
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

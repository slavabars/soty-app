import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../../net/mdns.dart';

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
        addDatagram(datagram!.data, endpoints, seen);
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

  /// Adds every endpoint in one datagram to [endpoints]. A malformed or
  /// unrelated datagram is ignored without throwing, so one hostile packet
  /// cannot stop the listener from accepting the next valid answer.
  static void addDatagram(
    Uint8List data,
    List<MeshtasticEndpoint> endpoints,
    Set<String> seen,
  ) {
    if (endpoints.length >= 16) return;
    try {
      for (final endpoint in parseMdnsResponse(data)) {
        if (endpoints.length >= 16) break;
        if (seen.add(endpoint.authority)) endpoints.add(endpoint);
      }
    } on FormatException {
      // A malformed or unrelated datagram is ignored.
    }
  }

  /// Parses one mDNS response. Public so the parser can be tested against a
  /// captured device response without opening a socket.
  static List<MeshtasticEndpoint> parseMdnsResponse(Uint8List data) {
    final endpoints = <MeshtasticEndpoint>[];
    final seen = <String>{};
    for (final service in MdnsPacket.parse(data).services(_service)) {
      for (final address in service.addresses) {
        if (endpoints.length >= 16) break;
        final endpoint = MeshtasticEndpoint(address, service.port);
        if (seen.add(endpoint.authority)) endpoints.add(endpoint);
      }
    }
    return endpoints;
  }

  static const String _service = '_meshtastic._tcp.local';

  static Uint8List _query() => mdnsQuery(_service);
}


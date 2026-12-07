import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../crypto/hex.dart' show isHexOfLength;
import '../host/host_link.dart';
import 'mdns.dart';

/// A relay advertised on the local network.
class LanRelayCandidate {
  const LanRelayCandidate({required this.endpoint, required this.version});

  final HostEndpoint endpoint;
  final String version;

  String get addr => endpoint.addr;
}

/// One-shot mDNS discovery of relays advertising `_soty._tcp.local`.
///
/// A query is sent from an ephemeral UDP port; the relay answers unicast, so
/// the app needs no multicast receive lock and no background listener. The
/// TXT record must carry the relay's pinned Ed25519 key (`ed`), so a hostile
/// responder cannot redirect a client to its own relay.
class LanRelayDiscovery {
  LanRelayDiscovery({this.timeout = const Duration(seconds: 3)});

  final Duration timeout;

  static const String service = '_soty._tcp.local';
  static const String _defaultPath = '/ws';

  Future<List<LanRelayCandidate>> discover() async {
    final RawDatagramSocket socket;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    } on SocketException {
      return const <LanRelayCandidate>[];
    }
    final found = <LanRelayCandidate>[];
    final seen = <String>{};
    final subscription = socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      Datagram? datagram;
      while ((datagram = socket.receive()) != null) {
        if (found.length >= 16) return;
        for (final candidate in parseResponse(datagram!.data)) {
          if (found.length >= 16) break;
          if (seen.add(candidate.addr)) found.add(candidate);
        }
      }
    });
    try {
      socket.multicastHops = 255;
      socket.send(mdnsQuery(service), InternetAddress('224.0.0.251'), 5353);
      await Future<void>.delayed(timeout);
    } finally {
      await subscription.cancel();
      socket.close();
    }
    return found;
  }

  static final RegExp _pathPattern = RegExp(r'^/[A-Za-z0-9._/-]{0,63}$');

  /// The websocket route the relay advertises, or `/ws`. A route may not be
  /// relative and may not walk up (`..`), so a hostile TXT cannot point the
  /// client anywhere but a path on the same relay.
  static String _safePath(String? advertised) {
    if (advertised == null) return _defaultPath;
    if (!_pathPattern.hasMatch(advertised) || advertised.contains('..')) {
      return _defaultPath;
    }
    return advertised;
  }

  /// Pure parser for one mDNS response. Public so tests can drive it without
  /// opening a socket.
  static List<LanRelayCandidate> parseResponse(Uint8List data) {
    final out = <LanRelayCandidate>[];
    final List<MdnsService> services;
    try {
      services = MdnsPacket.parse(data).services(service);
    } on FormatException {
      return const <LanRelayCandidate>[];
    }
    for (final service in services) {
      final ed = service.txt['ed']?.toLowerCase();
      if (ed == null || !isHexOfLength(ed, 32)) continue;
      final path = _safePath(service.txt['path']);
      final version = service.txt['v'] ?? '';
      for (final address in service.addresses) {
        if (out.length >= 16) break;
        final addr = 'ws://$address:${service.port}$path';
        if (!HostEndpoint.isValidAddr(addr)) continue;
        out.add(
          LanRelayCandidate(
            endpoint: HostEndpoint(addr: addr, edPubKey: ed),
            version: version,
          ),
        );
      }
    }
    return out;
  }
}

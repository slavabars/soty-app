import 'dart:async';

import '../transport/host/host_transport.dart';
import 'lan_relay_discovery.dart';

/// Turns a Wi-Fi event into at most one LAN scan per network, and only asks
/// the UI about relays the user has not already added, removed or declined.
///
/// Battery: nothing here polls. The caller invokes [check] on a connectivity
/// event or on resume, and [networkKey] suppresses repeat scans of the same
/// network for the lifetime of the watcher.
class LanRelayWatcher {
  LanRelayWatcher({
    required this.host,
    required Future<List<LanRelayCandidate>> Function() discover,
    this.onFound,
  }) : _discover = discover;

  final HostTransport host;
  final Future<void> Function(List<LanRelayCandidate> found)? onFound;
  final Future<List<LanRelayCandidate>> Function() _discover;

  String? _lastNetworkKey;
  bool _busy = false;

  /// Scans once for [networkKey], unless that network was already scanned or a
  /// scan is in flight. [onFound] receives only fresh candidates.
  Future<void> check({String? networkKey}) async {
    if (_busy) return;
    if (networkKey != null && networkKey == _lastNetworkKey) return;
    _busy = true;
    try {
      final found = await _discover();
      if (networkKey != null) _lastNetworkKey = networkKey;
      final known = <String>{
        for (final endpoint in host.hosts) endpoint.addr,
        for (final endpoint in host.removedHosts) endpoint.addr,
        for (final endpoint in host.declinedHosts) endpoint.addr,
      };
      final fresh = found
          .where((candidate) => !known.contains(candidate.addr))
          .toList(growable: false);
      if (fresh.isNotEmpty) await onFound?.call(fresh);
    } finally {
      _busy = false;
    }
  }

  /// Forgets the last network, so the next [check] scans again (the relay
  /// manager's manual "search" uses its own discovery call).
  void resetNetwork() => _lastNetworkKey = null;
}

import '../../host/host_link.dart';

/// Relays that no longer exist. Existing installs keep their persisted host
/// list, so the dead addresses are removed explicitly on the next start.
/// `85.198.75.50` was decommissioned with its server (November 2026),
/// `77.246.145.113` moved behind TLS on `soty.su`, and `price.dcns.ru` was
/// shut down with its hosting in December 2026. Keep them here until installs
/// from before the corresponding release have upgraded.
const Set<String> kRetiredRelayHosts = <String>{
  'ws://85.198.75.50:3100/ws',
  'ws://77.246.145.113:3100/ws',
  'wss://price.dcns.ru/soty-ws',
};

/// Baked-in default relay: the operator-run host on `soty.su` with its pinned
/// Ed25519 identity. Shared by the bootstrap seed in `main.dart` and the relay
/// settings, so "restore default" can never drift from the build-time default.
const String kDefaultRelayRoute = 'soty://host?addr=wss://soty.su/soty-ws'
    '&pk=fad55cc762eda3f6cbc9c6522030ce8ec29e87143c9c78f452038d24143a4e82';

/// The parsed [kDefaultRelayRoute], or `null` if the constant is malformed
/// (which a release test catches; the app simply has no default then).
HostEndpoint? defaultRelayEndpoint() {
  try {
    return HostLink.fromRoute(kDefaultRelayRoute);
  } on FormatException {
    return null;
  }
}

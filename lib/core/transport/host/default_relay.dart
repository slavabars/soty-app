import '../../host/host_link.dart';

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

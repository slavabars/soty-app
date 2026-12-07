// ignore_for_file: avoid_print

import 'package:dtm_app/core/net/lan_relay_discovery.dart';

/// One-shot LAN relay discovery, for live checks on a desktop:
///   `dart run tool/lan_probe.dart`
Future<void> main(List<String> args) async {
  final timeout = args.isEmpty ? 3 : int.tryParse(args.first) ?? 3;
  final discovery = LanRelayDiscovery(timeout: Duration(seconds: timeout));
  final found = await discovery.discover();
  if (found.isEmpty) {
    print('no relays found');
    return;
  }
  for (final candidate in found) {
    print('${candidate.addr}  ed=${candidate.endpoint.edPubKey} '
        'v=${candidate.version}');
  }
}

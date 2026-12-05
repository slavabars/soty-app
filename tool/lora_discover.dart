// Lists Meshtastic nodes advertising _meshtastic._tcp on the LAN.
//
//   dart run tool/lora_discover.dart
import 'dart:io';

import 'package:dtm_app/core/transport/lora/meshtastic_discovery.dart';

Future<void> main() async {
  final endpoints = await MeshtasticDiscovery().discover();
  if (endpoints.isEmpty) {
    stdout.writeln('no _meshtastic._tcp service found');
    return;
  }
  for (final endpoint in endpoints) {
    stdout.writeln(endpoint.authority);
  }
}

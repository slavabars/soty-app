import 'dart:io';

import 'package:flutter/foundation.dart';

import '../host/host_link.dart';
import '../transport/lora/ble_flutter_backend.dart';
import '../transport/lora/lora_link_config.dart';
import '../transport/lora/lora_probe.dart';
import '../transport/lora/meshtastic_ble_link.dart';
import '../transport/lora/meshtastic_discovery.dart';
import '../transport/lora/serial_link.dart';

/// One verified way to reach a Meshtastic node.
class LoraCandidate {
  const LoraCandidate({required this.config, this.nodeNum, this.detail});

  final LoraLinkConfig config;

  /// Meshtastic node number from `my_info`, when the handshake returned it.
  /// Used to collapse the same radio found over several links.
  final int? nodeNum;

  /// Extra human text, e.g. the USB product name.
  final String? detail;

  String get key => config.key;

  int get priority => config.priority;

  String get address {
    final link = config;
    if (link is WifiLoraLink) return '${link.host}:${link.port}';
    return link.describe;
  }

  String get kindKey => config.kindKey;
}

/// Finds Meshtastic nodes over the links this build supports (USB serial and
/// Wi-Fi TCP today, BLE when T-117 lands). Every candidate is verified with a
/// `want_config` handshake; the result is deduplicated so one radio reachable
/// through a cable and a gateway is offered once, with the better link.
///
/// All discovery is one-shot: the caller decides when to scan, there is no
/// timer and no background listener here.
class LoraDiscovery {
  LoraDiscovery({
    LoraProbe? probe,
    SerialBackend? serial,
    Future<List<MeshtasticEndpoint>> Function()? wifiScan,
    Future<List<SerialPortInfo>> Function()? usbScan,
    Future<LoraProbeResult?> Function(String host, int port)? wifiProbe,
    Future<LoraProbeResult?> Function(SerialPortInfo port)? usbProbe,
    Future<List<BleDeviceInfo>> Function()? bleScan,
    Future<LoraProbeResult?> Function(BleDeviceInfo device)? bleProbe,
  }) {
    final prober = probe ?? LoraProbe();
    final backend = serial ?? defaultSerialBackend();
    _wifiScan = wifiScan ?? MeshtasticDiscovery().discover;
    _usbScan = usbScan ?? backend.listPorts;
    _wifiProbe = wifiProbe ?? prober.tcp;
    _usbProbe = usbProbe ?? prober.serial;
    _bleScan = bleScan ?? (() => defaultBleBackend().scan());
    _bleProbe = bleProbe ?? prober.ble;
  }

  late final Future<List<MeshtasticEndpoint>> Function() _wifiScan;
  late final Future<List<SerialPortInfo>> Function() _usbScan;
  late final Future<LoraProbeResult?> Function(String host, int port)
  _wifiProbe;
  late final Future<LoraProbeResult?> Function(SerialPortInfo port) _usbProbe;
  late final Future<List<BleDeviceInfo>> Function() _bleScan;
  late final Future<LoraProbeResult?> Function(BleDeviceInfo device) _bleProbe;

  /// Runs one discovery pass. [usb] is off for plain Wi-Fi events so a denied
  /// Android permission prompt is not repeated on every network change.
  Future<List<LoraCandidate>> discover({
    bool wifi = true,
    bool usb = false,
    bool ble = false,
  }) async {
    final found = <LoraCandidate>[];
    if (usb) found.addAll(await _discoverUsb());
    if (wifi) found.addAll(await _discoverWifi());
    if (ble) found.addAll(await _discoverBle());
    found.sort((a, b) {
      final byPriority = a.priority.compareTo(b.priority);
      if (byPriority != 0) return byPriority;
      return a.key.compareTo(b.key);
    });
    // Dedupe happens in the watcher, after declined/current channels are
    // filtered: if the preferred link of a radio is refused, its alternate
    // (e.g. the gateway) must still be offerable.
    return found;
  }

  Future<List<LoraCandidate>> _discoverUsb() async {
    final List<SerialPortInfo> ports;
    try {
      ports = await _usbScan();
    } catch (_) {
      return const [];
    }
    final out = <LoraCandidate>[];
    for (final port in ports.take(8)) {
      if (!port.looksLikeMeshtastic) continue;
      final result = await _usbProbe(port);
      if (result == null) continue;
      final config = UsbLoraLink.tryCreate(
        vendorId: port.vendorId,
        productId: port.productId,
        portName: port.name,
        description: port.description,
      );
      if (config == null) continue;
      out.add(
        LoraCandidate(
          config: config,
          nodeNum: result.nodeNum,
          detail: port.description.isEmpty ? null : port.description,
        ),
      );
    }
    return out;
  }

  Future<List<LoraCandidate>> _discoverWifi() async {
    final List<MeshtasticEndpoint> endpoints;
    try {
      endpoints = await _wifiScan();
    } catch (_) {
      return const [];
    }
    debugPrint(
      '[lora] wifi endpoints=${endpoints.map((e) => e.authority).join(',')}',
    );
    final out = <LoraCandidate>[];
    for (final endpoint in endpoints.take(16)) {
      // A hostile mDNS answer must not point the radio at a public host.
      final ip = InternetAddress.tryParse(endpoint.host);
      if (ip == null || !HostEndpoint.isPrivateAddress(ip)) {
        debugPrint('[lora] skip non-LAN ${endpoint.authority}');
        continue;
      }
      final result = await _wifiProbe(endpoint.host, endpoint.port);
      if (result == null) {
        debugPrint('[lora] probe failed ${endpoint.authority}');
        continue;
      }
      debugPrint(
        '[lora] probe ok ${endpoint.authority} node=${result.nodeNum}',
      );
      final config = WifiLoraLink.tryCreate(
        host: endpoint.host,
        port: endpoint.port,
      );
      if (config == null) continue;
      out.add(LoraCandidate(config: config, nodeNum: result.nodeNum));
    }
    return out;
  }

  Future<List<LoraCandidate>> _discoverBle() async {
    final List<BleDeviceInfo> devices;
    try {
      devices = await _bleScan();
    } catch (error) {
      debugPrint('[lora] ble scan failed: $error');
      return const [];
    }
    debugPrint(
      '[lora] ble devices=${devices.map((d) => d.label).join(',')}',
    );
    final out = <LoraCandidate>[];
    for (final device in devices.take(8)) {
      final result = await _bleProbe(device);
      if (result == null) {
        debugPrint('[lora] ble probe failed ${device.label}');
        continue;
      }
      debugPrint(
        '[lora] ble probe ok ${device.label} node=${result.nodeNum}',
      );
      final config = BleLoraLink.tryCreate(
        deviceId: device.id,
        name: device.name,
      );
      if (config == null) continue;
      out.add(
        LoraCandidate(
          config: config,
          nodeNum: result.nodeNum,
          detail: device.name,
        ),
      );
    }
    return out;
  }

  /// Collapses candidates that describe the same radio. The node number is
  /// the identity when the handshake returned one; otherwise the channel key
  /// is used. A lower [LoraCandidate.priority] wins (`usb` → `wifi` → `ble`).
  static List<LoraCandidate> mergeCandidates(List<LoraCandidate> found) {
    final byNode = <String, LoraCandidate>{};
    for (final candidate in found) {
      final identity = candidate.nodeNum != null
          ? 'node:${candidate.nodeNum}'
          : 'link:${candidate.key}';
      final existing = byNode[identity];
      if (existing == null ||
          candidate.priority < existing.priority ||
          (candidate.priority == existing.priority &&
              candidate.key.compareTo(existing.key) < 0)) {
        byNode[identity] = candidate;
      }
    }
    final out = byNode.values.toList(growable: false)
      ..sort((a, b) {
        final byPriority = a.priority.compareTo(b.priority);
        if (byPriority != 0) return byPriority;
        return a.key.compareTo(b.key);
      });
    return out;
  }
}

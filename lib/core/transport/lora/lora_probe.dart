import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../security_limits.dart'
    show loraBleProbeTimeout, loraProbeTimeout;
import 'ble_flutter_backend.dart';
import 'lora_link.dart';
import 'meshtastic_ble_link.dart';
import 'meshtastic_tcp_link.dart';
import 'serial_link.dart';

/// What a successful probe learned about a Meshtastic node. Only the node
/// number is kept: it is a public radio identifier, never a key.
class LoraProbeResult {
  const LoraProbeResult({this.nodeNum});

  final int? nodeNum;
}

/// Connects to a discovered endpoint just far enough to prove it speaks the
/// Meshtastic Stream API (`want_config` → `config_complete_id`), then closes
/// the link again. A candidate that does not answer is never offered to the
/// user.
class LoraProbe {
  LoraProbe({
    this.timeout = loraProbeTimeout,
    this.bleTimeout = loraBleProbeTimeout,
    BleBackend? bleBackend,
  }) : _bleBackend = bleBackend ?? defaultBleBackend();

  final Duration timeout;
  final Duration bleTimeout;
  final BleBackend _bleBackend;

  Future<LoraProbeResult?> tcp(String host, int port) {
    return _probe<MeshtasticTcpLink>(
      MeshtasticTcpLink(
        host: host,
        port: port,
        configTimeout: timeout,
        reconnectBase: timeout,
        reconnectMax: timeout,
      ),
      (link) => link.myNodeNum,
    );
  }

  Future<LoraProbeResult?> ble(BleDeviceInfo device) {
    return _probe<MeshtasticBleLink>(
      MeshtasticBleLink(
        device: device,
        backend: _bleBackend,
        configTimeout: bleTimeout,
        reconnectBase: bleTimeout,
        reconnectMax: bleTimeout,
      ),
      (link) => link.myNodeNum,
      wait: bleTimeout + const Duration(seconds: 5),
    );
  }

  Future<LoraProbeResult?> serial(SerialPortInfo port) {
    return _probe<MeshtasticSerialLink>(
      MeshtasticSerialLink(
        port: port,
        configTimeout: timeout,
        reconnectBase: timeout,
        reconnectMax: timeout,
      ),
      (link) => link.myNodeNum,
    );
  }

  Future<LoraProbeResult?> _probe<T extends LoraLink>(
    T link,
    int? Function(T link) nodeNum, {
    Duration? wait,
  }) async {
    try {
      final ready = link.states
          .firstWhere((state) => state == LoraLinkState.ready)
          .then((_) => true)
          // Disposing the link closes the state stream; a pending firstWhere
          // then completes with an error, which must not escape as unhandled.
          .catchError((Object _) => false);
      await link.start();
      final connected = await ready.timeout(
        wait ?? timeout * 2,
        onTimeout: () => false,
      );
      if (!connected) return null;
      return LoraProbeResult(nodeNum: nodeNum(link));
    } catch (error) {
      // A refused socket, a busy node and a denied USB permission all mean
      // "not a usable channel right now"; the caller simply offers nothing.
      debugPrint('[lora] probe error: $error');
      return null;
    } finally {
      await link.stop();
      await link.dispose();
    }
  }
}

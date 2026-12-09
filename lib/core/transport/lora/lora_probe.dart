import 'dart:async';

import '../../security_limits.dart' show loraProbeTimeout;
import 'lora_link.dart';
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
  LoraProbe({this.timeout = loraProbeTimeout});

  final Duration timeout;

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
    int? Function(T link) nodeNum,
  ) async {
    try {
      final ready = link.states
          .firstWhere((state) => state == LoraLinkState.ready)
          .then((_) => true)
          // Disposing the link closes the state stream; a pending firstWhere
          // then completes with an error, which must not escape as unhandled.
          .catchError((Object _) => false);
      await link.start();
      final connected = await ready.timeout(
        timeout * 2,
        onTimeout: () => false,
      );
      if (!connected) return null;
      return LoraProbeResult(nodeNum: nodeNum(link));
    } catch (_) {
      // A refused socket, a busy node and a denied USB permission all mean
      // "not a usable channel right now"; the caller simply offers nothing.
      return null;
    } finally {
      await link.stop();
      await link.dispose();
    }
  }
}

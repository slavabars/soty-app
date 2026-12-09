import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../../security_limits.dart'
    show
        loraConfigTimeout,
        loraMeshtasticMaxPayload,
        loraReconnectBase,
        loraReconnectMax,
        loraSendTimeout;
import 'lora_link.dart';
import 'meshtastic_frame.dart';
import 'meshtastic_proto.dart';

/// TCP transport for one Meshtastic Stream API endpoint (Wi-Fi node or the
/// USB-to-TCP gateway). Reconnects with exponential backoff and asks for the
/// config again, so a rebooted node or a restarted gateway heals itself.
class MeshtasticTcpLink implements LoraLink {
  MeshtasticTcpLink({
    required this.host,
    this.port = 4403,
    this.configTimeout = loraConfigTimeout,
    this.reconnectBase = loraReconnectBase,
    this.reconnectMax = loraReconnectMax,
    this.sendTimeout = loraSendTimeout,
  });

  final String host;
  final int port;
  final Duration configTimeout;
  final Duration reconnectBase;
  final Duration reconnectMax;
  final Duration sendTimeout;

  final _inbound = StreamController<LoraPacket>.broadcast();
  final _states = StreamController<LoraLinkState>.broadcast();
  final _frameDecoder = MeshtasticFrameDecoder();
  final _random = Random();

  LoraLinkState _state = LoraLinkState.disconnected;
  Socket? _socket;
  StreamSubscription<Uint8List>? _subscription; // ignore: cancel_subscriptions
  Completer<void>? _configCompleter;
  Timer? _reconnectTimer;
  bool _running = false;
  int _generation = 0;
  int _configId = 0;
  int _lastPacketId = 0;
  int _attempt = 0;
  String? _lastError;
  int? _myNodeNum;

  @override
  bool get isReady => _state == LoraLinkState.ready;

  @override
  Stream<LoraPacket> get inbound => _inbound.stream;

  @override
  Stream<LoraLinkState> get states => _states.stream;

  @override
  LoraLinkState get state => _state;

  @override
  String get describe => '$host:$port';

  @override
  String? get lastError => _lastError;

  /// Local Meshtastic node number, learned from `my_info`. Diagnostics only;
  /// it is not a Soty identity.
  int? get myNodeNum => _myNodeNum;

  @override
  Future<void> start() async {
    if (_running) return;
    _running = true;
    _attempt = 0;
    unawaited(_connect());
  }

  Future<void> _connect() async {
    if (!_running) return;
    final generation = ++_generation;
    _setState(LoraLinkState.connecting);

    final Socket socket;
    try {
      socket = await Socket.connect(host, port, timeout: configTimeout);
    } catch (error) {
      if (generation == _generation) _fail(error);
      return;
    }
    if (!_running || generation != _generation) {
      socket.destroy();
      return;
    }

    socket.setOption(SocketOption.tcpNoDelay, true);
    _socket = socket;
    // The sink's `done` future also completes with the socket error; without
    // a listener an unhandled SocketException escapes to the zone.
    unawaited(socket.done.catchError((Object _) {}));
    _configId = _nextPacketId();
    final ready = Completer<void>();
    _configCompleter = ready;
    // stop() and a probe timeout may fail this completer after _connect has
    // returned; a listener keeps that from becoming an unhandled error.
    unawaited(ready.future.then<void>((_) {}, onError: (Object _) {}));
    _frameDecoder.reset();
    _setState(LoraLinkState.configuring);
    _subscription = socket.listen(
      (data) {
        if (generation == _generation) _onData(data);
      },
      onError: (Object error, StackTrace stack) {
        if (generation == _generation) _fail(error);
      },
      onDone: () {
        if (generation == _generation) {
          _fail(const LoraLinkException('device closed the connection'));
        }
      },
      cancelOnError: false,
    );

    try {
      _writeFrame(encodeWantConfig(_configId));
    } catch (error) {
      if (generation == _generation) _fail(error);
      return;
    }

    try {
      await ready.future.timeout(configTimeout);
    } catch (error) {
      if (generation == _generation) {
        _fail(
          LoraLinkException(
            'no config_complete_id: the device may be busy or not a '
            'Meshtastic Stream API ($error)',
          ),
        );
      }
      return;
    }
    if (!_running || generation != _generation) return;

    _attempt = 0;
    _lastError = null;
    _setState(LoraLinkState.ready);
  }

  void _onData(Uint8List chunk) {
    for (final frame in _frameDecoder.add(chunk)) {
      final MeshtasticFromRadio message;
      try {
        message = MeshtasticFromRadio.parse(frame);
      } catch (_) {
        _lastError = 'malformed Meshtastic frame';
        continue;
      }
      final complete = message.configCompleteId;
      if (complete != null && complete == _configId) {
        final completer = _configCompleter;
        if (completer != null && !completer.isCompleted) {
          completer.complete();
        }
      }
      final node = message.myNodeNum;
      if (node != null) _myNodeNum = node;
      final packet = message.packet;
      if (packet != null && packet.portnum == meshtasticPrivateAppPortnum) {
        if (!_inbound.isClosed) {
          _inbound.add(
            LoraPacket(
              from: packet.from,
              to: packet.to,
              id: packet.id,
              payload: packet.payload,
              hopLimit: packet.hopLimit,
            ),
          );
        }
      }
    }
  }

  @override
  Future<void> send(Uint8List payload) async {
    if (!isReady || _socket == null) {
      throw const LoraLinkException('link is not ready');
    }
    if (payload.isEmpty) {
      throw ArgumentError.value(payload, 'payload', 'empty LoRa payload');
    }
    if (payload.length > loraMeshtasticMaxPayload) {
      throw ArgumentError.value(
        payload.length,
        'payload',
        'exceeds the $loraMeshtasticMaxPayload-byte Meshtastic payload',
      );
    }
    final packetId = _nextPacketId();
    try {
      _writeFrame(encodePrivateApp(packetId: packetId, payload: payload));
      await _socket!.flush().timeout(sendTimeout);
    } catch (error) {
      _fail(error);
      rethrow;
    }
  }

  void _writeFrame(Uint8List payload) {
    final socket = _socket;
    if (socket == null) throw const LoraLinkException('not connected');
    socket.add(encodeMeshtasticFrame(payload));
  }

  void _fail(Object error) {
    _generation++;
    _lastError = error is LoraLinkException
        ? error.message
        : error.toString();
    final completer = _configCompleter;
    _configCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.completeError(error);
    }
    final subscription = _subscription;
    _subscription = null;
    unawaited(subscription?.cancel());
    final socket = _socket;
    _socket = null;
    socket?.destroy();
    _setState(LoraLinkState.disconnected);
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (!_running || _reconnectTimer != null) return;
    final exponent = _attempt.clamp(0, 6);
    final millis = reconnectBase.inMilliseconds * (1 << exponent);
    final delay = Duration(
      milliseconds: millis.clamp(
        reconnectBase.inMilliseconds,
        reconnectMax.inMilliseconds,
      ),
    );
    _attempt++;
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      unawaited(_connect());
    });
  }

  void _setState(LoraLinkState next) {
    if (_state == next) return;
    _state = next;
    if (!_states.isClosed) _states.add(next);
  }

  int _nextPacketId() {
    var id = _random.nextInt(0x7FFFFFFF) + 1;
    if (id == _lastPacketId) {
      id = id == 0x7FFFFFFF ? 1 : id + 1;
    }
    _lastPacketId = id;
    return id;
  }

  @override
  Future<void> stop() async {
    _running = false;
    _generation++;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final completer = _configCompleter;
    _configCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.completeError(const LoraLinkException('link stopped'));
    }
    final subscription = _subscription;
    _subscription = null;
    await subscription?.cancel();
    final socket = _socket;
    _socket = null;
    socket?.destroy();
    _setState(LoraLinkState.disconnected);
  }

  @override
  Future<void> dispose() async {
    await stop();
    if (!_inbound.isClosed) await _inbound.close();
    if (!_states.isClosed) await _states.close();
  }
}

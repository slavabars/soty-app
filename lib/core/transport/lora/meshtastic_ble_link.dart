import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../security_limits.dart'
    show
        loraConfigTimeout,
        loraMaxStreamFrameBytes,
        loraMeshtasticMaxPayload,
        loraReconnectBase,
        loraReconnectMax,
        loraSendTimeout;
import 'ble_flutter_backend.dart';
import 'lora_link.dart';
import 'meshtastic_proto.dart';

/// One Meshtastic peripheral seen over BLE.
class BleDeviceInfo {
  const BleDeviceInfo({required this.id, this.name, this.rssi});

  /// Platform device id (Android MAC, iOS UUID).
  final String id;
  final String? name;
  final int? rssi;

  String get label => name == null || name!.isEmpty ? id : name!;

  @override
  bool operator ==(Object other) => other is BleDeviceInfo && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// GATT operations behind an interface, so the Meshtastic BLE state machine is
/// testable without a radio.
abstract class BleBackend {
  Future<List<BleDeviceInfo>> scan({Duration timeout});

  Future<BleConnection> connect(BleDeviceInfo device, {Duration timeout});
}

abstract class BleConnection {
  /// Fires when the node raises its FROMNUM counter: the client should read
  /// FROMRADIO until it returns an empty value.
  Stream<void> get fromNum;

  Future<Uint8List> readFromRadio();

  Future<void> writeToRadio(Uint8List bytes);

  /// Best-effort ATT MTU negotiation; a failure keeps the default.
  Future<void> setMtu(int mtu);

  String get describe;

  Future<void> disconnect();
}

/// Meshtastic Stream API over BLE GATT.
///
/// The protocol is not the `0x94 0xC3` TCP stream: TORADIO takes a raw
/// `ToRadio` protobuf (write with response) and FROMRADIO returns raw
/// `FromRadio` messages, one per read, signalled by the FROMNUM counter.
class MeshtasticBleLink implements LoraLink {
  MeshtasticBleLink({
    required this.device,
    BleBackend? backend,
    this.configTimeout = loraConfigTimeout,
    this.reconnectBase = loraReconnectBase,
    this.reconnectMax = loraReconnectMax,
    this.sendTimeout = loraSendTimeout,
  }) : _backend = backend ?? defaultBleBackend();

  final BleDeviceInfo device;
  final BleBackend _backend;
  final Duration configTimeout;
  final Duration reconnectBase;
  final Duration reconnectMax;
  final Duration sendTimeout;

  final _inbound = StreamController<LoraPacket>.broadcast();
  final _states = StreamController<LoraLinkState>.broadcast();
  final _random = Random();

  LoraLinkState _state = LoraLinkState.disconnected;
  BleConnection? _connection;
  // ignore: cancel_subscriptions
  StreamSubscription<void>? _fromNumSub;
  Completer<void>? _configCompleter;
  Timer? _reconnectTimer;
  Timer? _configPoll;
  bool _draining = false;
  bool _drainAgain = false;
  bool _running = false;
  bool _closing = false;
  int _generation = 0;
  int _configId = 0;
  int _lastPacketId = 0;
  int _attempt = 0;
  String? _lastError;
  int? _myNodeNum;

  @override
  Stream<LoraPacket> get inbound => _inbound.stream;

  @override
  Stream<LoraLinkState> get states => _states.stream;

  @override
  LoraLinkState get state => _state;

  @override
  bool get isReady => _state == LoraLinkState.ready;

  @override
  String get describe => device.label;

  @override
  String? get lastError => _lastError;

  int? get myNodeNum => _myNodeNum;

  void _setState(LoraLinkState next) {
    if (_state == next) return;
    _state = next;
    if (!_states.isClosed) _states.add(next);
  }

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

    final BleConnection connection;
    try {
      connection = await _backend.connect(device, timeout: configTimeout);
    } catch (error) {
      if (generation == _generation) _fail(error);
      return;
    }
    if (!_running || generation != _generation) {
      await connection.disconnect();
      return;
    }
    _connection = connection;
    _fromNumSub = connection.fromNum.listen(
      (_) => unawaited(_drain()),
      onError: (Object error, StackTrace stack) {
        if (generation == _generation) _fail(error);
      },
      onDone: () {
        if (generation == _generation && !_closing) {
          _fail(const LoraLinkException('BLE device disconnected'));
        }
      },
    );
    try {
      await connection.setMtu(512);
    } catch (_) {
      // The default ATT MTU still carries a fragment; a read may be split.
    }

    _configId = _nextPacketId();
    final ready = Completer<void>();
    _configCompleter = ready;
    unawaited(ready.future.then<void>((_) {}, onError: (Object _) {}));
    _setState(LoraLinkState.configuring);

    try {
      await connection.writeToRadio(encodeWantConfig(_configId));
    } catch (error) {
      if (generation == _generation) _fail(error);
      return;
    }
    // FROMNUM notifications are gated until the node reaches
    // STATE_SEND_PACKETS, so the config dump must be drained by polling.
    unawaited(_drain());

    try {
      await ready.future.timeout(configTimeout);
    } catch (error) {
      if (generation == _generation) {
        _fail(
          LoraLinkException(
            'no config_complete_id over BLE: the device may be busy or not a '
            'Meshtastic node ($error)',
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

  /// Reads FROMRADIO until it is empty. The node signals availability through
  /// FROMNUM once the handshake is done; during the config dump notifications
  /// are gated, so the poll timer keeps draining until config_complete.
  Future<void> _drain() async {
    final connection = _connection;
    if (connection == null) return;
    if (_draining) {
      _drainAgain = true;
      return;
    }
    _draining = true;
    try {
      do {
        _drainAgain = false;
        for (var i = 0; i < 32; i++) {
          final data = await connection.readFromRadio();
          if (!identical(_connection, connection)) return;
          if (data.isEmpty) break;
          if (data.length > loraMaxStreamFrameBytes) {
            _lastError = 'oversized BLE message dropped';
            continue;
          }
          _onMessage(data);
          if (i == 31) _drainAgain = true;
        }
      } while (_drainAgain && !_closing && identical(_connection, connection));
    } catch (error) {
      if (identical(_connection, connection)) _fail(error);
      return;
    } finally {
      _draining = false;
    }
    if (!isReady &&
        _configCompleter != null &&
        _running &&
        !_closing &&
        identical(_connection, connection)) {
      _scheduleConfigPoll();
    }
  }

  void _scheduleConfigPoll() {
    _configPoll?.cancel();
    _configPoll = Timer(const Duration(milliseconds: 50), () {
      _configPoll = null;
      if (_configCompleter == null || isReady || !_running || _closing) return;
      unawaited(_drain());
    });
  }

  void _onMessage(Uint8List data) {
    final MeshtasticFromRadio message;
    try {
      message = MeshtasticFromRadio.parse(data);
    } catch (_) {
      _lastError = 'malformed Meshtastic BLE message';
      return;
    }
    final complete = message.configCompleteId;
    if (complete != null && complete == _configId) {
      _configPoll?.cancel();
      _configPoll = null;
      final completer = _configCompleter;
      if (completer != null && !completer.isCompleted) completer.complete();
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

  @override
  Future<void> send(Uint8List payload) async {
    final connection = _connection;
    if (!isReady || connection == null) {
      throw const LoraLinkException('BLE link is not ready');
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
      await connection
          .writeToRadio(
            encodePrivateApp(packetId: packetId, payload: payload),
          )
          .timeout(sendTimeout);
    } catch (error) {
      _fail(error);
      rethrow;
    }
  }

  @override
  Future<void> stop() async {
    _running = false;
    _closing = true;
    _generation++;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _configPoll?.cancel();
    _configPoll = null;
    final completer = _configCompleter;
    _configCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.completeError(const LoraLinkException('link stopped'));
    }
    final subscription = _fromNumSub;
    _fromNumSub = null;
    await subscription?.cancel();
    final connection = _connection;
    _connection = null;
    try {
      await connection?.disconnect();
    } catch (_) {
      // A device that already vanished needs no second disconnect.
    }
    _closing = false;
    _setState(LoraLinkState.disconnected);
  }

  @override
  Future<void> dispose() async {
    await stop();
    if (!_inbound.isClosed) await _inbound.close();
    if (!_states.isClosed) await _states.close();
  }

  void _fail(Object error) {
    debugPrint('[ble] link failed: $error');
    _generation++;
    _configPoll?.cancel();
    _configPoll = null;
    _lastError = error is LoraLinkException
        ? error.message
        : error.toString();
    final completer = _configCompleter;
    _configCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.completeError(error);
    }
    final subscription = _fromNumSub;
    _fromNumSub = null;
    unawaited(subscription?.cancel());
    final connection = _connection;
    _connection = null;
    if (connection != null) unawaited(connection.disconnect());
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
      if (_running) unawaited(_connect());
    });
  }

  int _nextPacketId() {
    final candidate = _random.nextInt(0x7FFFFFFF) + 1;
    if (candidate == _lastPacketId) return _nextPacketId();
    _lastPacketId = candidate;
    return candidate;
  }
}

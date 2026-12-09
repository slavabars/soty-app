import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_libserialport/flutter_libserialport.dart';
import 'package:usb_serial/usb_serial.dart' as usb;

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

/// One serial port that may carry a Meshtastic node.
class SerialPortInfo {
  const SerialPortInfo({
    required this.name,
    this.description = '',
    this.vendorId,
    this.productId,
  });

  final String name;
  final String description;
  final int? vendorId;
  final int? productId;

  /// Heltec V3/V4 expose an ESP32-S3 native USB CDC, CP210x or CH340 bridge.
  /// The firmware identity is confirmed later from `my_info`; this is only a
  /// port-selection hint.
  bool get looksLikeMeshtastic {
    if (vendorId == 0x303A) return true; // Espressif native USB
    if (vendorId == 0x10C4 && productId == 0xEA60) return true; // CP210x
    if (vendorId == 0x1A86 &&
        (productId == 0x7523 || productId == 0x55D4)) {
      return true; // CH340/CH343
    }
    final text = '$description $name'.toLowerCase();
    return text.contains('heltec') ||
        text.contains('meshtastic') ||
        text.contains('usb jtag') ||
        text.contains('cp210') ||
        text.contains('ch340');
  }

  @override
  String toString() => description.isEmpty ? name : '$name ($description)';
}

/// A raw serial byte pipe. Linux and Android have different USB stacks, but
/// the Meshtastic framing above this layer is identical.
abstract class SerialConnection {
  Stream<Uint8List> get input;

  Future<void> open();

  Future<void> write(Uint8List bytes);

  Future<void> close();

  String get describe;
}

abstract class SerialBackend {
  Future<List<SerialPortInfo>> listPorts();

  Future<SerialConnection> open(
    SerialPortInfo port, {
    int baud = 115200,
  });
}

/// Linux/desktop backend built on libserialport. It finds a node by USB VID or
/// by the port description, then uses a non-blocking read loop.
class LinuxSerialBackend implements SerialBackend {
  @override
  Future<List<SerialPortInfo>> listPorts() async {
    final result = <SerialPortInfo>[];
    for (final name in SerialPort.availablePorts) {
      SerialPort? probe;
      try {
        probe = SerialPort(name);
        result.add(
          SerialPortInfo(
            name: name,
            description: probe.description ?? '',
            vendorId: probe.vendorId,
            productId: probe.productId,
          ),
        );
      } catch (_) {
        // A port can disappear between enumeration and inspection.
      } finally {
        probe?.dispose();
      }
    }
    return result;
  }

  @override
  Future<SerialConnection> open(
    SerialPortInfo port, {
    int baud = 115200,
  }) async {
    final serial = SerialPort(port.name);
    if (!serial.openReadWrite()) {
      serial.dispose();
      throw const LoraLinkException('cannot open the serial port');
    }
    final config = SerialPortConfig()
      ..baudRate = baud
      ..bits = 8
      ..parity = SerialPortParity.none
      ..stopBits = 1;
    try {
      // The SerialPort takes ownership of the config and disposes it with the
      // port; disposing it here would double free the native struct.
      serial.config = config;
    } catch (error) {
      serial.close();
      serial.dispose();
      throw LoraLinkException('cannot configure the serial port: $error');
    }
    return _LinuxSerialConnection(serial, port.name);
  }
}

class _LinuxSerialConnection implements SerialConnection {
  _LinuxSerialConnection(this._port, this._name);

  final SerialPort _port;
  final String _name;
  final _input = StreamController<Uint8List>.broadcast();
  Timer? _reader;
  bool _closed = false;

  @override
  Stream<Uint8List> get input => _input.stream;

  @override
  String get describe => _name;

  @override
  Future<void> open() async {
    if (_closed) throw const LoraLinkException('serial connection is closed');
    _reader = Timer.periodic(const Duration(milliseconds: 10), (_) {
      if (_closed) return;
      try {
        final data = _port.read(512);
        if (data.isNotEmpty && !_input.isClosed) _input.add(data);
      } catch (error) {
        _fail(error);
      }
    });
  }

  @override
  Future<void> write(Uint8List bytes) async {
    if (_closed) throw const LoraLinkException('serial connection is closed');
    final written = _port.write(bytes, timeout: 1500);
    if (written != bytes.length) {
      throw const LoraLinkException('short serial write');
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _reader?.cancel();
    _reader = null;
    _port.close();
    _port.dispose();
    if (!_input.isClosed) await _input.close();
  }

  void _fail(Object error) {
    if (_closed) return;
    _closed = true;
    _reader?.cancel();
    _reader = null;
    _port.close();
    _port.dispose();
    if (!_input.isClosed) {
      _input.addError(error);
      unawaited(_input.close());
    }
  }
}

/// Android backend built on `usb_serial`. `UsbDevice.create` triggers the
/// system USB-host permission prompt; a denied permission returns null and is
/// surfaced as a readable error instead of crashing.
class AndroidSerialBackend implements SerialBackend {
  @override
  Future<List<SerialPortInfo>> listPorts() async {
    final devices = await usb.UsbSerial.listDevices();
    return [
      for (final device in devices)
        SerialPortInfo(
          name: device.deviceName,
          description: device.productName ?? device.manufacturerName ?? '',
          vendorId: device.vid,
          productId: device.pid,
        ),
    ];
  }

  @override
  Future<SerialConnection> open(
    SerialPortInfo port, {
    int baud = 115200,
  }) async {
    final devices = await usb.UsbSerial.listDevices();
    usb.UsbDevice? device;
    for (final candidate in devices) {
      if (candidate.deviceName == port.name &&
          candidate.vid == port.vendorId &&
          candidate.pid == port.productId) {
        device = candidate;
        break;
      }
    }
    if (device == null) {
      throw const LoraLinkException('USB device is no longer attached');
    }
    final opened = await device.create();
    if (opened == null) {
      throw const LoraLinkException(
        'USB permission denied for the Meshtastic node',
      );
    }
    if (!await opened.open()) {
      throw const LoraLinkException('cannot open the USB serial port');
    }
    await opened.setPortParameters(
      baud,
      usb.UsbPort.DATABITS_8,
      usb.UsbPort.STOPBITS_1,
      usb.UsbPort.PARITY_NONE,
    );
    await opened.setDTR(true);
    return _AndroidSerialConnection(
      opened,
      device.deviceName,
      port.description,
    );
  }
}

class _AndroidSerialConnection implements SerialConnection {
  _AndroidSerialConnection(this._port, this._name, this._description);

  final usb.UsbPort _port;
  final String _name;
  final String _description;

  @override
  Stream<Uint8List> get input => _port.inputStream!;

  @override
  String get describe =>
      _description.isEmpty ? _name : '$_name ($_description)';

  @override
  Future<void> open() async {}

  @override
  Future<void> write(Uint8List bytes) => _port.write(bytes);

  @override
  Future<void> close() async {
    await _port.close();
  }
}

SerialBackend defaultSerialBackend() =>
    Platform.isAndroid ? AndroidSerialBackend() : LinuxSerialBackend();

/// A Meshtastic Stream API link over USB serial. It reuses the same framing,
/// config handshake and reconnect policy as the TCP link, and re-scans the USB
/// bus after a disconnect so a replugged Heltec V3/V4 is found again.
class MeshtasticSerialLink implements LoraLink {
  MeshtasticSerialLink({
    SerialBackend? backend,
    this.port,
    this.baud = 115200,
    this.configTimeout = loraConfigTimeout,
    this.reconnectBase = loraReconnectBase,
    this.reconnectMax = loraReconnectMax,
    this.sendTimeout = loraSendTimeout,
  }) : _backend = backend ?? defaultSerialBackend();

  final SerialBackend _backend;
  final SerialPortInfo? port;
  final int baud;
  final Duration configTimeout;
  final Duration reconnectBase;
  final Duration reconnectMax;
  final Duration sendTimeout;

  final _inbound = StreamController<LoraPacket>.broadcast();
  final _states = StreamController<LoraLinkState>.broadcast();
  final _frameDecoder = MeshtasticFrameDecoder();

  LoraLinkState _state = LoraLinkState.disconnected;
  SerialConnection? _connection;
  StreamSubscription<Uint8List>? _subscription; // ignore: cancel_subscriptions
  Completer<void>? _configCompleter;
  Timer? _reconnectTimer;
  bool _running = false;
  int _generation = 0;
  int _configId = 0;
  int _attempt = 0;
  String? _lastError;
  int? _myNodeNum;
  SerialPortInfo? _selected;

  @override
  Stream<LoraPacket> get inbound => _inbound.stream;

  @override
  Stream<LoraLinkState> get states => _states.stream;

  @override
  LoraLinkState get state => _state;

  @override
  bool get isReady => _state == LoraLinkState.ready;

  @override
  String get describe => _connection?.describe ??
      _selected?.toString() ??
      port?.toString() ??
      'usb serial';

  @override
  String? get lastError => _lastError;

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

    final SerialPortInfo selected;
    try {
      selected = await _choosePort();
    } catch (error) {
      if (generation == _generation) _fail(error);
      return;
    }
    if (generation != _generation) return;
    _selected = selected;

    SerialConnection? connection;
    try {
      connection = await _backend.open(selected, baud: baud);
      await connection.open();
    } catch (error) {
      unawaited(connection?.close());
      if (generation == _generation) _fail(error);
      return;
    }
    if (!_running || generation != _generation) {
      await connection.close();
      return;
    }

    _connection = connection;
    _configId = _nextPacketId();
    final ready = Completer<void>();
    _configCompleter = ready;
    // A probe timeout calls stop(), which fails this completer after _connect
    // has returned; keep the error from escaping as unhandled.
    unawaited(ready.future.then<void>((_) {}, onError: (Object _) {}));
    _frameDecoder.reset();
    _setState(LoraLinkState.configuring);
    _subscription = connection.input.listen(
      (data) {
        if (generation == _generation) _onData(data);
      },
      onError: (Object error, StackTrace stack) {
        if (generation == _generation) _fail(error);
      },
      onDone: () {
        if (generation == _generation) {
          _fail(const LoraLinkException('serial device closed the link'));
        }
      },
      cancelOnError: false,
    );
    try {
      await _writeFrame(encodeWantConfig(_configId));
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
            'no config_complete_id over USB: the device may be busy or not a '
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

  Future<SerialPortInfo> _choosePort() async {
    final explicit = port;
    if (explicit != null) return explicit;
    final ports = await _backend.listPorts();
    for (final candidate in ports) {
      if (candidate.looksLikeMeshtastic) return candidate;
    }
    throw const LoraLinkException(
      'no Heltec/Meshtastic USB serial port found',
    );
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
    if (!isReady || _connection == null) {
      throw const LoraLinkException('serial link is not ready');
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
    try {
      await _writeFrame(
        encodePrivateApp(packetId: _nextPacketId(), payload: payload),
      );
    } catch (error) {
      _fail(error);
      rethrow;
    }
  }

  Future<void> _writeFrame(Uint8List payload) async {
    final connection = _connection;
    if (connection == null) {
      throw const LoraLinkException('not connected');
    }
    // The frame write already waits for the driver; the extra zero-length
    // write above is only a timeout fence for platforms whose write is lazy.
    await connection.write(encodeMeshtasticFrame(payload)).timeout(sendTimeout);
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
    final connection = _connection;
    _connection = null;
    unawaited(connection?.close());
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
    final now = DateTime.now().microsecondsSinceEpoch;
    return (now & 0x7FFFFFFF) | 1;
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
    final connection = _connection;
    _connection = null;
    await connection?.close();
    _setState(LoraLinkState.disconnected);
  }

  @override
  Future<void> dispose() async {
    await stop();
    if (!_inbound.isClosed) await _inbound.close();
    if (!_states.isClosed) await _states.close();
  }
}

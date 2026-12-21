import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'lora_link.dart' show LoraLinkException;
import 'meshtastic_ble_link.dart';

/// The GATT service a Meshtastic node exposes. These UUIDs are the firmware's
/// public contract, the same ones the official Python and Android clients use.
const String meshtasticBleService = '6ba1b218-15a8-461f-9fa8-5dcae273eafd';
const String meshtasticBleToRadio = 'f75c76d2-129e-4dad-a1dd-7866124401e7';
const String meshtasticBleFromRadio = '2c55e69e-4993-11ed-b878-0242ac120002';
const String meshtasticBleFromNum = 'ed9da18c-a800-4f66-a670-aa7547e34453';

/// Real GATT backend. Scanning is one-shot and filtered by the service, so a
/// phone with dozens of BLE devices does not list them all.
class FlutterBleBackend implements BleBackend {
  static const Duration defaultScanTimeout = Duration(seconds: 10);

  @override
  Future<List<BleDeviceInfo>> scan({
    Duration timeout = defaultScanTimeout,
  }) async {
    final found = <String, BleDeviceInfo>{};
    // Not every Meshtastic firmware puts the service UUID in the primary
    // advertisement (some only in the scan response), and Android's service
    // filter then hides it. Scan unfiltered for the short window and keep only
    // devices that look like a Meshtastic node; the GATT probe proves it.
    final subscription = FlutterBluePlus.onScanResults.listen((results) {
      for (final result in results) {
        final name = result.device.advName.isNotEmpty
            ? result.device.advName
            : result.device.platformName;
        final looksMeshtastic =
            result.advertisementData.serviceUuids.contains(
              Guid(meshtasticBleService),
            ) ||
            name.toLowerCase().startsWith('msh') ||
            name.toLowerCase().contains('meshtastic');
        if (!looksMeshtastic) continue;
        final id = result.device.remoteId.str;
        found[id] = BleDeviceInfo(
          id: id,
          name: name.isEmpty ? null : name,
          rssi: result.rssi,
        );
      }
    });
    try {
      await FlutterBluePlus.startScan(timeout: timeout);
      await Future<void>.delayed(timeout);
    } finally {
      await subscription.cancel();
      try {
        await FlutterBluePlus.stopScan();
      } catch (_) {
        // The scan already stopped on its timeout.
      }
    }
    return found.values.toList(growable: false);
  }

  @override
  Future<BleConnection> connect(
    BleDeviceInfo info, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final device = BluetoothDevice.fromId(info.id);
    var connected = false;
    try {
      await device.connect(license: License.nonprofit, timeout: timeout);
      connected = true;
      final services = await device.discoverServices();
      BluetoothCharacteristic? toRadio;
      BluetoothCharacteristic? fromRadio;
      BluetoothCharacteristic? fromNum;
      for (final service in services) {
        if (service.uuid != Guid(meshtasticBleService)) continue;
        for (final characteristic in service.characteristics) {
          final uuid = characteristic.uuid.str.toLowerCase();
          if (uuid == meshtasticBleToRadio) toRadio = characteristic;
          if (uuid == meshtasticBleFromRadio) fromRadio = characteristic;
          if (uuid == meshtasticBleFromNum) fromNum = characteristic;
        }
      }
      if (toRadio == null || fromRadio == null || fromNum == null) {
        throw const LoraLinkException(
          'the device does not expose the Meshtastic BLE service',
        );
      }
      await fromNum.setNotifyValue(true);
      return _FlutterBleConnection(device, info, toRadio, fromRadio, fromNum);
    } catch (error) {
      if (connected) {
        try {
          await device.disconnect();
        } catch (_) {
          // The device may already be gone.
        }
      }
      rethrow;
    }
  }
}

class _FlutterBleConnection implements BleConnection {
  _FlutterBleConnection(
    this._device,
    this._info,
    this._toRadio,
    this._fromRadio,
    this._fromNum,
  );

  final BluetoothDevice _device;
  final BleDeviceInfo _info;
  final BluetoothCharacteristic _toRadio;
  final BluetoothCharacteristic _fromRadio;
  final BluetoothCharacteristic _fromNum;

  @override
  Stream<void> get fromNum => _fromNum.onValueReceived.map<void>((_) {});

  @override
  Future<Uint8List> readFromRadio() async {
    final value = await _fromRadio.read();
    return Uint8List.fromList(value);
  }

  @override
  Future<void> writeToRadio(Uint8List bytes) => _toRadio.write(
    bytes,
    withoutResponse: false,
    // A fragment normally fits the negotiated MTU; a long write lets a
    // smaller-MTU fallback still deliver one ToRadio message atomically.
    allowLongWrite: true,
  );

  @override
  Future<void> setMtu(int mtu) async {
    await _device.requestMtu(mtu);
  }

  @override
  String get describe => _info.label;

  @override
  Future<void> disconnect() async {
    try {
      await _fromNum.setNotifyValue(false);
    } catch (_) {
      // Notifications stop with the connection anyway.
    }
    await _device.disconnect();
  }
}

/// Production entry point; tests inject their own [BleBackend].
BleBackend defaultBleBackend() => FlutterBleBackend();

import 'dart:convert';

import '../../security_limits.dart' show maxAddrLength;

/// One saved way to reach a Meshtastic node. A device may be reachable over
/// several links (USB on the phone, Wi-Fi through a gateway, BLE later), so the
/// channel identity is stored separately from the radio settings.
sealed class LoraLinkConfig {
  const LoraLinkConfig();

  /// Stable identity used for "already known" checks and declined channels.
  String get key;

  /// Human-readable address for the settings card and discovery dialog.
  String get describe;

  /// i18n key for the transport kind (`Wi-Fi`, `USB`, `Bluetooth`).
  String get kindKey;

  /// `usb` < `wifi` < `ble`: a direct USB cable wins over the LAN gateway and
  /// both win over a shared BLE connection.
  int get priority;

  Map<String, Object?> toJson();

  String encode() => jsonEncode(toJson());

  /// Parses a stored JSON channel. Anything malformed, oversized or of an
  /// unknown kind yields null instead of a half-valid channel.
  static LoraLinkConfig? decode(String? raw) {
    if (raw == null || raw.isEmpty || raw.length > 512) return null;
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    return fromJson(decoded);
  }

  static LoraLinkConfig? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final kind = raw['kind'];
    if (kind is! String) return null;
    switch (kind) {
      case WifiLoraLink.kind:
        final host = raw['host'];
        final port = raw['port'];
        if (host is! String || port is! int) return null;
        return WifiLoraLink.tryCreate(host: host, port: port);
      case BleLoraLink.kind:
        final id = raw['id'];
        final name = raw['name'];
        if (id is! String) return null;
        if (name != null && name is! String) return null;
        return BleLoraLink.tryCreate(deviceId: id, name: name as String?);
      case UsbLoraLink.kind:
        final vendorId = raw['vid'];
        final productId = raw['pid'];
        final name = raw['name'];
        final description = raw['desc'];
        if (vendorId != null && vendorId is! int) return null;
        if (productId != null && productId is! int) return null;
        if (name != null && name is! String) return null;
        if (description != null && description is! String) return null;
        return UsbLoraLink.tryCreate(
          vendorId: vendorId as int?,
          productId: productId as int?,
          portName: name as String?,
          description: description as String?,
        );
      default:
        // A channel written by a newer build is ignored, not guessed at.
        return null;
    }
  }
}

/// TCP to a Meshtastic node with native Wi-Fi or to a USB-to-TCP gateway.
class WifiLoraLink extends LoraLinkConfig {
  const WifiLoraLink({required this.host, this.port = 4403});

  static const String kind = 'wifi';

  final String host;
  final int port;

  /// Parses the legacy settings format `host[:port]`, or a full `host:port`
  /// typed by the user. Returns null for a blank, oversized, scheme-carrying
  /// or out-of-range value.
  static WifiLoraLink? tryParse(String raw) {
    final text = raw.trim();
    if (text.isEmpty || text.length > maxAddrLength) return null;
    if (text.contains('://') || text.contains('/') || text.contains(' ')) {
      return null;
    }
    final separator = text.lastIndexOf(':');
    if (separator < 0) return tryCreate(host: text, port: 4403);
    final host = text.substring(0, separator);
    final port = int.tryParse(text.substring(separator + 1));
    if (port == null) return null;
    return tryCreate(host: host, port: port);
  }

  static WifiLoraLink? tryCreate({required String host, required int port}) {
    final clean = host.trim();
    if (clean.isEmpty || clean.length > maxAddrLength) return null;
    if (port <= 0 || port > 65535) return null;
    return WifiLoraLink(host: clean, port: port);
  }

  @override
  String get key => 'wifi:$host:$port';

  @override
  String get describe => '$host:$port';

  @override
  String get kindKey => 'Wi-Fi';

  @override
  int get priority => 1;

  @override
  Map<String, Object?> toJson() => {
    'kind': kind,
    'host': host,
    'port': port,
  };

  @override
  bool operator ==(Object other) => other is WifiLoraLink && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

/// A Meshtastic node attached over USB serial (OTG on Android). The port path
/// may change across replugs, so the vendor/product pair is the identity when
/// it is known.
class UsbLoraLink extends LoraLinkConfig {
  const UsbLoraLink({
    this.vendorId,
    this.productId,
    this.portName,
    this.description,
  });

  static const String kind = 'usb';

  final int? vendorId;
  final int? productId;
  final String? portName;
  final String? description;

  static UsbLoraLink? tryCreate({
    int? vendorId,
    int? productId,
    String? portName,
    String? description,
  }) {
    if (vendorId != null && (vendorId < 0 || vendorId > 0xFFFF)) return null;
    if (productId != null && (productId < 0 || productId > 0xFFFF)) return null;
    if (portName != null && portName.length > maxAddrLength) return null;
    if (description != null && description.length > maxAddrLength) return null;
    if (vendorId == null && productId == null && portName == null) return null;
    return UsbLoraLink(
      vendorId: vendorId,
      productId: productId,
      portName: portName,
      description: description,
    );
  }

  @override
  String get key => vendorId != null && productId != null
      ? 'usb:$vendorId:$productId'
      : 'usb:${portName ?? 'meshtastic'}';

  @override
  String get describe {
    final name = portName;
    final label = description;
    if (name != null && label != null && label.isNotEmpty) {
      return '$name ($label)';
    }
    if (name != null) return name;
    if (label != null && label.isNotEmpty) return label;
    return 'Meshtastic';
  }

  @override
  String get kindKey => 'USB';

  @override
  int get priority => 0;

  @override
  Map<String, Object?> toJson() => {
    'kind': kind,
    'vid': vendorId,
    'pid': productId,
    'name': portName,
    'desc': description,
  };

  @override
  bool operator ==(Object other) => other is UsbLoraLink && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

/// A Meshtastic node reached over BLE GATT. The platform id is the identity;
/// names are only for the dialog.
class BleLoraLink extends LoraLinkConfig {
  const BleLoraLink({required this.deviceId, this.name});

  static const String kind = 'ble';

  final String deviceId;
  final String? name;

  static BleLoraLink? tryCreate({required String deviceId, String? name}) {
    final clean = deviceId.trim();
    if (clean.isEmpty || clean.length > 128) return null;
    final label = name?.trim();
    if (label != null && label.length > 128) return null;
    return BleLoraLink(
      deviceId: clean,
      name: label == null || label.isEmpty ? null : label,
    );
  }

  @override
  String get key => 'ble:$deviceId';

  @override
  String get describe => name ?? deviceId;

  @override
  String get kindKey => 'Bluetooth';

  @override
  int get priority => 2;

  @override
  Map<String, Object?> toJson() => {
    'kind': kind,
    'id': deviceId,
    'name': name,
  };

  @override
  bool operator ==(Object other) => other is BleLoraLink && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

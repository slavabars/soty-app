import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import '../crypto/handshake.dart' show verifyHandshakeData;
import '../crypto/hex.dart';
import '../security_limits.dart';
import 'host_link.dart';

/// libp2p protocol used to exchange relay addresses between two identified
/// peers. The message is signed with the sender's Ed25519 identity, so a
/// recipient verifies it against the key learned in the identify exchange.
const String relayShareProtocolId = '/dtm/relay-list/1.0.0';

/// One relay offered by another device. It is data, not trust: the recipient
/// still has to probe it before using it.
class SharedRelay {
  const SharedRelay({
    required this.addr,
    required this.edPubKey,
    required this.lastOkMs,
  });

  final String addr;
  final String edPubKey;
  final int lastOkMs;

  /// Only a public `wss://` relay with a pinned key may be offered. A LAN
  /// address or an unpinned relay is dropped rather than shared.
  bool get isShareable =>
      HostEndpoint.isPublicAddr(addr) && isHexOfLength(edPubKey, 32);

  Map<String, dynamic> toJson() => {
    'addr': addr,
    'ed': edPubKey,
    'lastOkMs': lastOkMs,
  };

  factory SharedRelay.fromJson(Map<String, dynamic> json) {
    final addr = json['addr'];
    final ed = json['ed'];
    if (addr is! String || ed is! String) {
      throw const FormatException('relay entry is mistyped');
    }
    if (!HostEndpoint.isPublicAddr(addr)) {
      throw const FormatException('relay entry is not a public wss address');
    }
    if (!isHexOfLength(ed, 32)) {
      throw const FormatException('relay entry key is not 32-byte hex');
    }
    final lastOk = json['lastOkMs'];
    return SharedRelay(
      addr: addr,
      edPubKey: ed.toLowerCase(),
      lastOkMs: lastOk is int && lastOk > 0 ? lastOk : 0,
    );
  }
}

/// Canonical bytes a sender signs and a recipient verifies. Domain-separated
/// and ordered, so two devices can never disagree about what was signed.
List<int> relaySharePayload(List<SharedRelay> relays, int ts) {
  final body = relays.map((r) => '${r.addr}|${r.edPubKey}|${r.lastOkMs}');
  return utf8.encode('dtm-relay-share-v1|$ts|${body.join(';')}');
}

class RelayListMessage {
  RelayListMessage({
    required this.relays,
    required this.ts,
    required this.sig,
  });

  final List<SharedRelay> relays;
  final int ts;
  final String sig;

  String encode() => jsonEncode({
    'v': 1,
    'ts': ts,
    'relays': relays.map((r) => r.toJson()).toList(growable: false),
    'sig': sig,
  });

  /// Strict parser: a malformed or oversized message throws [FormatException]
  /// instead of being partially used.
  factory RelayListMessage.decode(String raw) {
    final dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      throw const FormatException('relay list is not JSON');
    }
    if (decoded is! Map) {
      throw const FormatException('relay list is not an object');
    }
    final ts = decoded['ts'];
    final sig = decoded['sig'];
    final rawRelays = decoded['relays'];
    if (ts is! int || sig is! String || rawRelays is! List) {
      throw const FormatException('relay list is mistyped');
    }
    if (rawRelays.length > maxSharedRelays) {
      throw const FormatException('relay list is too long');
    }
    final relays = <SharedRelay>[];
    for (final item in rawRelays) {
      if (item is! Map) {
        throw const FormatException('relay entry is not an object');
      }
      relays.add(SharedRelay.fromJson(item.cast<String, dynamic>()));
    }
    return RelayListMessage(relays: relays, ts: ts, sig: sig.toLowerCase());
  }
}

/// Prefix of a relay-list control frame carried by the mesh. The frame is
/// never an envelope, is never stored and is accepted only from a direct
/// neighbour.
const String meshRelayFramePrefix = 'SR1 ';

String encodeMeshRelayFrame(List<SharedRelay> relays) =>
    meshRelayFramePrefix +
    jsonEncode(relays.map((relay) => relay.toJson()).toList(growable: false));

/// Parses a mesh relay frame. Throws [FormatException] for anything that a
/// direct neighbour could not legitimately have sent: a frame that hopped,
/// an oversized or malformed body, or an entry that is not shareable.
List<SharedRelay> decodeMeshRelayFrame(
  String payload, {
  required int hops,
}) {
  if (hops > 1) {
    throw const FormatException('relay frame was forwarded');
  }
  if (!payload.startsWith(meshRelayFramePrefix)) {
    throw const FormatException('not a relay frame');
  }
  final body = payload.substring(meshRelayFramePrefix.length);
  if (body.length > maxFrameBytes) {
    throw const FormatException('relay frame is oversized');
  }
  final dynamic decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    throw const FormatException('relay frame is not JSON');
  }
  if (decoded is! List) {
    throw const FormatException('relay frame is not a list');
  }
  if (decoded.length > maxSharedRelays) {
    throw const FormatException('relay frame is too long');
  }
  final out = <SharedRelay>[];
  for (final item in decoded) {
    if (item is! Map) {
      throw const FormatException('relay entry is not an object');
    }
    out.add(SharedRelay.fromJson(item.cast<String, dynamic>()));
  }
  return out;
}

/// Signs [payload] with the device Ed25519 seed. Only the signature is
/// returned; the recipient already knows the public key from identify.
Future<String> signRelayShare(List<int> payload, String edSeedHex) async {
  final ed = Ed25519();
  final keyPair = await ed.newKeyPairFromSeed(hexToBytes(edSeedHex));
  final signature = await ed.sign(payload, keyPair: keyPair);
  return bytesToHex(signature.bytes);
}

Future<bool> verifyRelayShare({
  required String edPubKeyHex,
  required List<int> payload,
  required String sigHex,
}) =>
    verifyHandshakeData(
      publicKeyHex: edPubKeyHex,
      data: payload,
      signatureHex: sigHex,
    );

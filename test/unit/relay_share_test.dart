import 'package:dtm_app/core/crypto/keypair.dart';
import 'package:dtm_app/core/host/relay_share.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const ed =
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

  SharedRelay relay(String addr, {String key = ed}) =>
      SharedRelay(addr: addr, edPubKey: key, lastOkMs: 1000);

  test('a relay list round-trips through JSON', () {
    final message = RelayListMessage(
      relays: [relay('wss://relay.example/ws')],
      ts: 1796759000000,
      sig: 'ff' * 64,
    );

    final decoded = RelayListMessage.decode(message.encode());

    expect(decoded.ts, message.ts);
    expect(decoded.relays.single.addr, 'wss://relay.example/ws');
    expect(decoded.relays.single.edPubKey, ed);
  });

  test('private, unpinned and plaintext relays are refused on the wire', () {
    expect(
      () => SharedRelay.fromJson({
        'addr': 'ws://192.168.1.2:3100/ws',
        'ed': ed,
      }),
      throwsFormatException,
    );
    expect(
      () => SharedRelay.fromJson({
        'addr': 'wss://relay.example/ws',
        'ed': '',
      }),
      throwsFormatException,
    );
    expect(
      () => SharedRelay.fromJson({
        'addr': 'wss://relay.example/ws',
        'ed': 'zz',
      }),
      throwsFormatException,
    );
  });

  test('more than maxSharedRelays entries are rejected instead of trimmed', () {
    final relays = [
      for (var i = 0; i < 9; i++) relay('wss://relay$i.example/ws'),
    ];
    final raw = RelayListMessage(
      relays: relays,
      ts: 1,
      sig: 'ff' * 64,
    ).encode();

    expect(() => RelayListMessage.decode(raw), throwsFormatException);
  });

  test('a signature verifies against the sender key and not another', () async {
    final signer = await DtmKeyPair.generate();
    final pub = await signer.ed25519PublicKeyHex;
    final relays = [relay('wss://relay.example/ws')];
    final payload = relaySharePayload(relays, 42);
    final sig = await signRelayShare(payload, await signer.ed25519SeedHex);

    expect(
      await verifyRelayShare(edPubKeyHex: pub, payload: payload, sigHex: sig),
      isTrue,
    );
    expect(
      await verifyRelayShare(
        edPubKeyHex: 'b' * 64,
        payload: payload,
        sigHex: sig,
      ),
      isFalse,
    );
    expect(
      await verifyRelayShare(
        edPubKeyHex: pub,
        payload: relaySharePayload(relays, 43),
        sigHex: sig,
      ),
      isFalse,
    );
  });

  test('broken JSON is rejected', () {
    expect(() => RelayListMessage.decode('not json'), throwsFormatException);
    expect(() => RelayListMessage.decode('[]'), throwsFormatException);
    expect(
      () => RelayListMessage.decode('{"ts":1,"sig":"x","relays":[1]}'),
      throwsFormatException,
    );
  });
}

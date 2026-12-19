import 'package:dtm_app/core/transport/host/default_relay.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the baked-in default relay keeps the production address and pin', () {
    final endpoint = defaultRelayEndpoint();
    expect(endpoint, isNotNull);
    expect(endpoint!.addr, 'wss://soty.su/soty-ws');
    expect(
      endpoint.edPubKey,
      'fad55cc762eda3f6cbc9c6522030ce8ec29e87143c9c78f452038d24143a4e82',
    );
  });

  test('the retired second relay is never kept as the default', () {
    expect(
      kRetiredRelayHosts,
      contains('wss://price.dcns.ru/soty-ws'),
    );
    expect(kRetiredRelayHosts, isNot(contains('wss://soty.su/soty-ws')));
  });
}

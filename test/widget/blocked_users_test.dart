import 'package:dtm_app/core/storage/database.dart';
import 'package:dtm_app/core/storage/peer_dao.dart';
import 'package:dtm_app/features/settings/blocked_users_screen.dart';
import 'package:dtm_app/models/peer.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_fixture.dart';

void main() {
  testWidgets('an empty blocked-users list shows the empty state',
      (tester) async {
    final f = await makeFixture();
    await tester.pumpWidget(
      wrap(BlockedUsersScreen(messenger: f.controller)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Blocked users'), findsOneWidget);
    expect(find.text('No blocked users'), findsOneWidget);
    expect(find.text('Unblock'), findsNothing);
  });

  testWidgets('a blocked contact shows name and short key and can be unblocked',
      (tester) async {
    final f = await makeFixture();
    await sendInbound(f, 'history survives');
    await f.controller.setPeerBlocked(f.peerX, true);
    expect(f.controller.isPeerBlocked(f.peerX), isTrue);
    expect(f.controller.blockedContacts.map((p) => p.pubKey), [f.peerX]);

    await tester.pumpWidget(
      wrap(BlockedUsersScreen(messenger: f.controller)),
    );
    await tester.pumpAndSettle();

    final short =
        '${f.peerX.substring(0, 8)}…${f.peerX.substring(f.peerX.length - 6)}';
    expect(find.text('Zora'), findsOneWidget);
    expect(find.text(short), findsOneWidget);
    expect(find.text('Unblock'), findsOneWidget);

    await tester.tap(find.text('Unblock'));
    await tester.pumpAndSettle();

    expect(f.controller.isPeerBlocked(f.peerX), isFalse);
    expect(f.controller.blockedContacts, isEmpty);
    expect(find.text('No blocked users'), findsOneWidget);
    expect(f.controller.contacts.map((p) => p.pubKey), contains(f.peerX));
    expect(
      (await f.controller.messagesFor(f.peerX)).map((m) => m.body),
      contains('history survives'),
    );
  });

  test('block state round-trips through the peer book and survives upsert',
      () async {
    final db = AppDatabase.inMemory();
    addTearDown(db.close);
    final dao = PeerDao(db);
    final remote = await makeFixture();
    final key = remote.peerX;
    await dao.upsert(
      DtmPeer(pubKey: key, displayName: 'Zora', lastSeen: DateTime.now()),
    );
    await dao.setBlocked(key, true);
    final found = await dao.find(key);
    expect(found!.blocked, isTrue);

    // A learned presence update re-upserts the peer with its default flag.
    await dao.upsert(
      DtmPeer(
        pubKey: key,
        displayName: 'Zora',
        lastSeen: DateTime.now(),
        online: true,
      ),
    );
    expect((await dao.find(key))!.blocked, isTrue);
    expect(await dao.blockedPubKeys(), {key});
  });
}

import 'package:dtm_app/core/crypto/keypair.dart';
import 'package:dtm_app/core/security_limits.dart';
import 'package:dtm_app/core/storage/database.dart';
import 'package:dtm_app/core/storage/message_dao.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late MessageDao dao;

  setUp(() {
    db = AppDatabase.inMemory();
    dao = MessageDao(db);
  });

  tearDown(() => db.close());

  Future<void> seedMessage(String id, {int ts = 1}) async {
    await db.into(db.messages).insert(
      MessagesCompanion.insert(
        id: id,
        senderPubKey: 'e' * 64,
        recipientPubKey: 'x' * 64,
        timestamp: ts,
        ciphertext: 'c',
        ephemeralPubKey: 'k',
        signature: 's',
        source: 'seed',
      ),
    );
  }

  const conv =
      '1111111111111111111111111111111111111111111111111111111111111111';
  final msgA = 'a' * 64;
  final msgB = 'b' * 64;
  const actorA =
      '2222222222222222222222222222222222222222222222222222222222222222';
  const actorB =
      '3333333333333333333333333333333333333333333333333333333333333333';

  test('pin and unpin events apply idempotently with LWW', () async {
    await seedMessage(msgA, ts: 10);
    await seedMessage(msgB, ts: 20);
    expect(
      await dao.applyPinEvent(
        conversationId: conv,
        messageId: msgA,
        actor: actorA,
        eventTs: 100,
        pinned: true,
      ),
      isTrue,
    );
    expect(
      await dao.applyPinEvent(
        conversationId: conv,
        messageId: msgA,
        actor: actorA,
        eventTs: 100,
        pinned: true,
      ),
      isFalse,
      reason: 'same event is idempotent',
    );
    expect(await dao.activePinsFor(conv), [msgA]);

    await dao.applyPinEvent(
      conversationId: conv,
      messageId: msgB,
      actor: actorB,
      eventTs: 90,
      pinned: true,
    );
    expect(await dao.activePinsFor(conv), [msgB, msgA]);

    // Older operation cannot undo a newer pin/unpin.
    expect(
      await dao.applyPinEvent(
        conversationId: conv,
        messageId: msgA,
        actor: actorA,
        eventTs: 99,
        pinned: false,
      ),
      isFalse,
    );
    expect(await dao.activePinsFor(conv), [msgB, msgA]);

    await dao.applyPinEvent(
      conversationId: conv,
      messageId: msgA,
      actor: actorB,
      eventTs: 110,
      pinned: false,
    );
    expect(await dao.activePinsFor(conv), [msgB]);
    expect(await dao.isPinned(conv, msgA), isFalse);

    // A replayed older pin cannot resurrect the unpinned message.
    expect(
      await dao.applyPinEvent(
        conversationId: conv,
        messageId: msgA,
        actor: actorA,
        eventTs: 100,
        pinned: true,
      ),
      isFalse,
    );
    expect(await dao.activePinsFor(conv), [msgB]);
  });

  test('pins are capped per conversation', () async {
    for (var i = 0; i < maxPinnedPerConversation; i++) {
      final id = i.toRadixString(16).padLeft(64, '0');
      await seedMessage(id, ts: i + 1);
      expect(
        await dao.applyPinEvent(
          conversationId: conv,
          messageId: id,
          actor: actorA,
          eventTs: i + 1,
          pinned: true,
        ),
        isTrue,
      );
    }
    final extra = 'f' * 64;
    await seedMessage(extra, ts: 999);
    expect(
      await dao.applyPinEvent(
        conversationId: conv,
        messageId: extra,
        actor: actorA,
        eventTs: 999,
        pinned: true,
      ),
      isFalse,
    );
    expect(await dao.activePinsFor(conv), hasLength(maxPinnedPerConversation));
  });

  test('deleting or pruning a message removes its pin', () async {
    final key = await DtmKeyPair.generate();
    await seedMessage(msgA, ts: 1);
    await seedMessage(msgB, ts: 2);
    await dao.applyPinEvent(
      conversationId: conv,
      messageId: msgA,
      actor: actorA,
      eventTs: 10,
      pinned: true,
    );
    await dao.applyPinEvent(
      conversationId: conv,
      messageId: msgB,
      actor: actorA,
      eventTs: 11,
      pinned: true,
    );
    await dao.deleteMessages([msgA]);
    expect(await dao.activePinsFor(conv), [msgB]);

    await dao.pruneOlderThan(Duration.zero, deviceKey: key);
    expect(await dao.activePinsFor(conv), isEmpty);
  });
}

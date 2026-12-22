import 'package:dtm_app/core/crypto/keypair.dart';
import 'package:dtm_app/core/storage/database.dart';
import 'package:dtm_app/core/storage/message_dao.dart';
import 'package:dtm_app/core/transport/transport.dart';
import 'package:dtm_app/models/message_status.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late MessageDao dao;

  const myEd = 'e';
  const myX = 'x';
  const peerX = 'p';
  const peerEd = 'q';

  setUp(() {
    db = AppDatabase.inMemory();
    dao = MessageDao(db);
  });

  tearDown(() => db.close());

  Future<void> seedMessage(
    String id, {
    required int ts,
    String sender = peerEd,
    String recipient = myX,
  }) async {
    await db.into(db.messages).insert(
      MessagesCompanion.insert(
        id: id,
        senderPubKey: sender,
        recipientPubKey: recipient,
        timestamp: ts,
        ciphertext: 'c',
        ephemeralPubKey: 'e',
        signature: 's',
        source: 'seed',
      ),
    );
  }

  group('delivery status', () {
    test('an unknown id has no status', () async {
      expect(await dao.statusFor('a' * 64), isNull);
    });

    test('a status is inserted and read back', () async {
      await seedMessage('a' * 64, ts: 1);
      await dao.setStatus('a' * 64, MessageStatus.sent);
      expect(await dao.statusFor('a' * 64), MessageStatus.sent);
    });

    test('status only ever moves forward', () async {
      await seedMessage('a' * 64, ts: 1);
      await dao.setStatus('a' * 64, MessageStatus.read);
      await dao.setStatus('a' * 64, MessageStatus.sent);
      await dao.setStatus('a' * 64, MessageStatus.delivered);
      expect(await dao.statusFor('a' * 64), MessageStatus.read);
    });

    test('the same status applied twice is idempotent', () async {
      await seedMessage('a' * 64, ts: 1);
      await dao.setStatus('a' * 64, MessageStatus.delivered);
      await dao.setStatus('a' * 64, MessageStatus.delivered);
      expect(await dao.statusFor('a' * 64), MessageStatus.delivered);
    });

    test('statusesFor returns only the ids that have a status', () async {
      await seedMessage('a' * 64, ts: 1);
      await seedMessage('b' * 64, ts: 2);
      await dao.setStatus('a' * 64, MessageStatus.sent);

      final map = await dao.statusesFor(['a' * 64, 'b' * 64, 'c' * 64]);
      expect(map, {'a' * 64: MessageStatus.sent});
    });

    test('pendingOutboundIds lists unsent ids in timestamp order', () async {
      await seedMessage('a' * 64, ts: 30);
      await seedMessage('b' * 64, ts: 10);
      await seedMessage('c' * 64, ts: 20);
      await dao.setStatus('a' * 64, MessageStatus.queued);
      await dao.setStatus('b' * 64, MessageStatus.queued);
      await dao.setStatus('c' * 64, MessageStatus.sent);

      expect(await dao.pendingOutboundIds(), ['b' * 64, 'a' * 64]);
      expect(await dao.pendingOutboundIds(limit: 1), ['b' * 64]);
    });

    test('sentOutboundIds lists undelivered sent ids newest first', () async {
      await seedMessage('a' * 64, ts: 30);
      await seedMessage('b' * 64, ts: 10);
      await seedMessage('c' * 64, ts: 20);
      await seedMessage('d' * 64, ts: 40);
      await dao.setStatus('a' * 64, MessageStatus.sent);
      await dao.setStatus('b' * 64, MessageStatus.sent);
      await dao.setStatus('c' * 64, MessageStatus.delivered);
      await dao.setStatus('d' * 64, MessageStatus.queued);

      expect(await dao.sentOutboundIds(), ['a' * 64, 'b' * 64]);
      expect(await dao.sentOutboundIds(limit: 1), ['a' * 64]);
    });

    test('a message without a status row is never pending', () async {
      await seedMessage('a' * 64, ts: 1);
      expect(await dao.pendingOutboundIds(), isEmpty);
    });
  });

  group('control flag', () {
    test('an ordinary message is not control', () async {
      await seedMessage('a' * 64, ts: 1);
      expect(await dao.isControl('a' * 64), isFalse);
    });

    test('markControl flags the row', () async {
      await seedMessage('a' * 64, ts: 1);
      await dao.markControl('a' * 64);
      expect(await dao.isControl('a' * 64), isTrue);
    });

    test('a control message never shows in a dm conversation', () async {
      await seedMessage('a' * 64, ts: 1, sender: peerEd, recipient: myX);
      await seedMessage('b' * 64, ts: 2, sender: peerEd, recipient: myX);
      await dao.markControl('b' * 64);

      final messages = await dao.messagesFor(
        peerX,
        myXPubKey: myX,
        myEdPubKey: myEd,
        peerEdPubKey: peerEd,
      );
      expect(messages.map((m) => m.id), ['a' * 64]);
    });
  });

  group('pruning', () {
    test('pruning deletes the matching status rows', () async {
      final deviceKey = await DtmKeyPair.generate();
      await seedMessage('a' * 64, ts: 1, sender: myEd, recipient: peerX);
      await dao.setStatus('a' * 64, MessageStatus.sent);

      await dao.pruneOlderThan(
        Duration.zero,
        deviceKey: deviceKey,
      );

      expect(await dao.statusFor('a' * 64), isNull);
    });

    test('pruning deletes the status timeline too', () async {
      final deviceKey = await DtmKeyPair.generate();
      await seedMessage('a' * 64, ts: 1, sender: myEd, recipient: peerX);
      await dao.setStatus('a' * 64, MessageStatus.sent);

      await dao.pruneOlderThan(
        Duration.zero,
        deviceKey: deviceKey,
      );

      expect(await dao.statusEventsFor('a' * 64), isEmpty);
    });
  });

  group('status timeline', () {
    test('every forward transition is recorded once, with its time', () async {
      await seedMessage('a' * 64, ts: 1);
      await dao.setStatus('a' * 64, MessageStatus.queued);
      await dao.setStatus('a' * 64, MessageStatus.sent);
      await dao.setStatus('a' * 64, MessageStatus.delivered);
      await dao.setStatus('a' * 64, MessageStatus.read);

      final events = await dao.statusEventsFor('a' * 64);
      expect(
        events.map((e) => e.status),
        [
          MessageStatus.queued,
          MessageStatus.sent,
          MessageStatus.delivered,
          MessageStatus.read,
        ],
      );
      expect(events.every((e) => e.at > 0), isTrue);
      for (var i = 1; i < events.length; i++) {
        expect(events[i].at, greaterThanOrEqualTo(events[i - 1].at));
      }
    });

    test('a receipt-backed transition records its channel', () async {
      await seedMessage('a' * 64, ts: 1);
      await dao.setStatus('a' * 64, MessageStatus.sent);
      await dao.setStatus(
        'a' * 64,
        MessageStatus.delivered,
        channel: 'lora',
      );
      final events = await dao.statusEventsFor('a' * 64);
      expect(events.map((e) => e.channel), ['', 'lora']);
    });

    test('setChannels unions accepted channels and keeps order', () async {
      await seedMessage('a' * 64, ts: 1);
      await dao.setStatus('a' * 64, MessageStatus.sent);
      await dao.setChannels('a' * 64, [Channel.host]);
      await dao.setChannels('a' * 64, [Channel.host, Channel.p2p]);
      await dao.setChannels('a' * 64, [Channel.lora]);
      expect(await dao.channelsFor(['a' * 64]), {
        'a' * 64: [Channel.host, Channel.p2p, Channel.lora],
      });
    });

    test('a repeated or older status adds no event', () async {
      await seedMessage('a' * 64, ts: 1);
      await dao.setStatus('a' * 64, MessageStatus.read);
      await dao.setStatus('a' * 64, MessageStatus.sent);
      await dao.setStatus('a' * 64, MessageStatus.read);

      final events = await dao.statusEventsFor('a' * 64);
      expect(events, hasLength(1));
      expect(events.single.status, MessageStatus.read);
    });

    test('an unknown id has no timeline', () async {
      expect(await dao.statusEventsFor('b' * 64), isEmpty);
    });

    test('cancelling a queued message deletes its timeline', () async {
      await seedMessage('a' * 64, ts: 1, sender: myEd, recipient: peerX);
      await dao.setStatus('a' * 64, MessageStatus.queued);

      await dao.deleteMessages(['a' * 64]);

      expect(await dao.statusEventsFor('a' * 64), isEmpty);
    });

    test('the stored status timestamp is exposed for older rows', () async {
      await seedMessage('a' * 64, ts: 1);
      expect(await dao.statusUpdatedAtFor('a' * 64), isNull);
      await dao.setStatus('a' * 64, MessageStatus.sent);
      expect(await dao.statusUpdatedAtFor('a' * 64), isNotNull);
    });
  });

  group('message metadata', () {
    test('messageMeta exposes the receiving transport and chain evidence',
        () async {
      await seedMessage('a' * 64, ts: 7);
      final meta = await dao.messageMeta('a' * 64);
      expect(meta, isNotNull);
      expect(meta!.id, 'a' * 64);
      expect(meta.source, 'seed');
      expect(meta.hops, 0);
      expect(meta.forked, isFalse);
      expect(meta.control, isFalse);
      expect(meta.senderPubKey, peerEd);
      expect(meta.recipientPubKey, myX);
      expect(meta.timestamp, 7);
    });

    test('messageMeta is null for an unknown id', () async {
      expect(await dao.messageMeta('b' * 64), isNull);
    });
  });
}

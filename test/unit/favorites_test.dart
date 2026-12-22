import 'package:dtm_app/core/crypto/envelope_crypto.dart';
import 'package:dtm_app/core/crypto/keypair.dart';
import 'package:dtm_app/core/search/message_search.dart';
import 'package:dtm_app/core/security_limits.dart';
import 'package:dtm_app/core/storage/conversation_dao.dart';
import 'package:dtm_app/core/storage/database.dart';
import 'package:dtm_app/core/storage/favorites_dao.dart';
import 'package:dtm_app/core/storage/media_dao.dart';
import 'package:dtm_app/core/storage/message_dao.dart';
import 'package:dtm_app/core/storage/peer_dao.dart';
import 'package:dtm_app/core/storage/pruned_roots_dao.dart';
import 'package:dtm_app/core/sync/envelope_processor.dart';
import 'package:dtm_app/core/transport/transport.dart';
import 'package:dtm_app/features/messenger/messenger_controller.dart';
import 'package:dtm_app/models/conversation.dart';
import 'package:dtm_app/models/message_payload.dart';
import 'package:dtm_app/models/peer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late MessageDao dao;
  late ConversationDao conversationDao;
  late PeerDao peerDao;
  late MediaDao mediaDao;
  late FavoritesDao favoritesDao;
  late DtmKeyPair identity;
  late EnvelopeProcessor processor;
  late MessengerController controller;
  late String myXPubKey;
  late DtmKeyPair remote;
  late String remoteX;

  setUp(() async {
    db = AppDatabase.inMemory();
    dao = MessageDao(db);
    conversationDao = ConversationDao(db);
    peerDao = PeerDao(db);
    mediaDao = MediaDao(db);
    favoritesDao = FavoritesDao(db);
    identity = await DtmKeyPair.generate();
    processor = EnvelopeProcessor(identity: identity, dao: dao);
    controller = MessengerController(
      processor: processor,
      dao: dao,
      peerDao: peerDao,
      conversationDao: conversationDao,
      prunedRootsDao: PrunedRootsDao(db),
      mediaDao: mediaDao,
      favoritesDao: favoritesDao,
      identity: identity,
      transports: const [],
      storeOutgoing: () => true,
      myDisplayName: () => 'Me',
    );
    await controller.init();
    myXPubKey = controller.myXPubKey;
    remote = await DtmKeyPair.generate();
    remoteX = await remote.x25519PublicKeyHex;
    await controller.importPeer(
      DtmPeer(
        pubKey: remoteX,
        edPubKey: await remote.ed25519PublicKeyHex,
        displayName: 'Zora',
        lastSeen: DateTime.now(),
      ),
    );
  });

  tearDown(() async {
    await controller.dispose();
    await processor.dispose();
    await db.close();
  });

  Future<String> receive(String text, {int timestamp = 100}) async {
    final envelope = await createEnvelopeForPubKey(
      sender: remote,
      recipientX25519PubKeyHex: myXPubKey,
      plaintext: MessagePayload.composeDirect(
        senderX: remoteX,
        text: text,
        senderName: 'Alice',
      ),
      timestamp: timestamp,
    );
    await processor.process(envelope, source: TransportSource.mesh, hops: 0);
    return envelope.id;
  }

  test('the favorites chat is hidden until a favorite exists and is read-only',
      () async {
    expect(
      controller.conversationList.any((c) => c.isFavorites),
      isFalse,
    );
    expect(controller.isFavoritesConversation(favoritesConversationId), isTrue);
    expect(controller.canSendTo(favoritesConversationId), isFalse);
    expect(
      await controller.sendToConversation(
        conversationId: favoritesConversationId,
        text: 'nope',
      ),
      isFalse,
    );
    await controller.renameConversation(favoritesConversationId, 'Hacked');
    expect(
      () => conversationDao.rename(favoritesConversationId, 'Hacked'),
      throwsStateError,
    );
    expect(
      () => conversationDao.deleteConversation(favoritesConversationId),
      throwsStateError,
    );

    final id = await receive('keep', timestamp: 100);
    final message = (await controller.messagesFor(remoteX))
        .firstWhere((m) => m.id == id);
    expect(
      await controller.addFavorite(
        conversationId: remoteX,
        message: message,
      ),
      isTrue,
    );
    expect(controller.conversationList.first.id, favoritesConversationId);
    expect(
      controller.conversationList.first.kind,
      ConversationKind.favorites,
    );
    expect(controller.conversationList.first.title, isEmpty);

    await controller.removeFavorite(id);
    expect(
      controller.conversationList.any((c) => c.isFavorites),
      isFalse,
    );
  });

  test('searching favorites matches local snapshots after source deletion',
      () async {
    final firstId = await receive('favorite alpha', timestamp: 100);
    await receive('other beta', timestamp: 200);
    final message = (await controller.messagesFor(remoteX))
        .firstWhere((m) => m.id == firstId);
    expect(
      await controller.addFavorite(
        conversationId: remoteX,
        message: message,
      ),
      isTrue,
    );
    await dao.deleteMessages([firstId]);

    final hits = await controller.searchMessages(
      const MessageSearch(
        text: 'alpha',
        conversationId: favoritesConversationId,
      ),
    );
    expect(hits, hasLength(1));
    expect(hits.single.id, firstId);
    expect(hits.single.body, 'favorite alpha');
    expect(hits.single.conversationId, favoritesConversationId);

    final nonFavorite = await controller.searchMessages(
      const MessageSearch(
        text: 'beta',
        conversationId: favoritesConversationId,
      ),
    );
    expect(nonFavorite, isEmpty);
  });

  test('favorites are local snapshots sorted newest first and survive delete',
      () async {
    controller.startListening();
    final firstId = await receive('first', timestamp: 100);
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final secondId = await receive('second', timestamp: 200);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final first = (await controller.messagesFor(remoteX))
        .firstWhere((m) => m.id == firstId);
    final second = (await controller.messagesFor(remoteX))
        .firstWhere((m) => m.id == secondId);
    final envelopeCount = (await db.select(db.messages).get()).length;

    expect(
      await controller.addFavorite(
        conversationId: remoteX,
        message: first,
      ),
      isTrue,
    );
    await Future<void>.delayed(const Duration(milliseconds: 3));
    expect(
      await controller.addFavorite(
        conversationId: remoteX,
        message: second,
      ),
      isTrue,
    );
    // Idempotent: a repeated add keeps one snapshot.
    expect(
      await controller.addFavorite(
        conversationId: remoteX,
        message: first,
      ),
      isTrue,
    );
    expect(await favoritesDao.count(), 2);
    expect((await db.select(db.messages).get()).length, envelopeCount);

    final list = await controller.favorites();
    expect(list.map((f) => f.sourceMessageId), [secondId, firstId]);
    expect(list.first.authorName, 'Zora');
    expect(list.first.authorPubKey, remoteX);
    expect(list.first.sourceConversationId, remoteX);
    expect(list.first.messageTimestamp, 200);
    expect(await controller.favoriteMessageIds(), {firstId, secondId});
    expect(
      (await controller.messagesFor(favoritesConversationId))
          .map((m) => m.body),
      ['first', 'second'],
    );

    await dao.deleteMessages([firstId]);
    expect(await controller.isFavorite(firstId), isTrue);
    expect(await controller.favoriteSourceAvailable(firstId), isFalse);
    await dao.pruneOlderThan(Duration.zero, deviceKey: identity);
    expect(await controller.isFavorite(secondId), isTrue);
    expect(
      (await controller.messagesFor(favoritesConversationId))
          .map((m) => m.body),
      ['first', 'second'],
    );

    expect(await controller.removeFavorite(firstId), isTrue);
    expect(await controller.isFavorite(firstId), isFalse);
    expect(await controller.removeFavorite(firstId), isFalse);
    expect(await controller.favorites(), hasLength(1));
  });

  test('a media favorite snapshots its blob and removes the copy on unfavorite',
      () async {
    final envelope = await createEnvelopeForPubKey(
      sender: remote,
      recipientX25519PubKeyHex: myXPubKey,
      plaintext: MessagePayload.composeMediaDirect(
        senderX: remoteX,
        blobId: 'b' * 64,
        kind: MediaKind.photo,
        mime: 'image/png',
        byteCount: 3,
        durationMs: 0,
        dataBase64: 'AAAA',
        senderName: 'Alice',
      ),
      timestamp: 300,
    );
    await processor.process(envelope, source: TransportSource.mesh, hops: 0);
    final message = (await controller.messagesFor(remoteX)).single;
    expect(message.media?.dataBase64, 'AAAA');

    expect(
      await controller.addFavorite(
        conversationId: remoteX,
        message: message,
      ),
      isTrue,
    );
    final entry = (await controller.favorites()).single;
    expect(entry.mediaKind, MediaKind.photo);
    expect(entry.mediaBytes, 3);
    final snapshotId = entry.mediaBlobId;
    expect(snapshotId, isNotEmpty);
    expect(snapshotId, isNot('b' * 64));
    expect((await mediaDao.get(snapshotId))?.dataBase64, 'AAAA');

    // Deleting the original and pruning the media cache leaves the snapshot.
    await dao.deleteMessages([envelope.id]);
    await mediaDao.pruneBefore(
      DateTime.now().millisecondsSinceEpoch + 1000000,
    );
    expect((await mediaDao.get(snapshotId))?.dataBase64, 'AAAA');
    final favoriteMessages =
        await controller.messagesFor(favoritesConversationId);
    expect(favoriteMessages.single.media?.dataBase64, 'AAAA');

    expect(await controller.removeFavorite(envelope.id), isTrue);
    expect(await mediaDao.get(snapshotId), isNull);
  });

  test('an oversized media favorite is rejected without touching storage',
      () async {
    final message = UiMessage(
      id: 'f' * 64,
      outgoing: false,
      timestamp: 1,
      body: '',
      senderX: remoteX,
      senderName: 'Zora',
      media: MediaAttachment(
        blobId: 'a' * 64,
        kind: MediaKind.file,
        mime: 'application/octet-stream',
        byteCount: maxFavoriteMediaBlobBytes + 1,
        durationMs: 0,
        dataBase64: '',
      ),
    );
    expect(
      await controller.addFavorite(
        conversationId: remoteX,
        message: message,
      ),
      isFalse,
    );
    expect(await controller.favorites(), isEmpty);
  });

  test('an outgoing favorite stores our own name and author key', () async {
    final message = UiMessage(
      id: 'c' * 64,
      outgoing: true,
      timestamp: 77,
      body: 'mine',
      senderX: myXPubKey,
      senderName: 'Me',
    );
    expect(
      await controller.addFavorite(
        conversationId: remoteX,
        message: message,
      ),
      isTrue,
    );
    final entry = (await controller.favorites()).single;
    expect(entry.authorName, 'Me');
    expect(entry.authorPubKey, myXPubKey);
    expect(entry.body, 'mine');
    expect(
      (await controller.messagesFor(favoritesConversationId)).single.outgoing,
      isTrue,
    );
  });
}

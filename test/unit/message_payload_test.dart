import 'package:dtm_app/core/media/chunked_transfer.dart' show ChunkManifest;
import 'package:dtm_app/core/security_limits.dart'
    show maxDisplayNameLength, maxReceiptIds;
import 'package:dtm_app/models/group_payload.dart'
    show GroupContainerKind;
import 'package:dtm_app/models/message_payload.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final key = 'a' * 64;
  final key2 = 'b' * 64;
  final conv = 'c' * 64;
  final corr = 'd' * 64;

  group('MessagePayload.parse', () {
    test('plain text is a text payload', () {
      final payload = MessagePayload.parse('hello');
      expect(payload, isA<TextPayload>());
      expect((payload as TextPayload).text, 'hello');
    });

    test('empty plaintext is a text payload', () {
      expect(MessagePayload.parse(''), isA<TextPayload>());
    });

    test('a direct header yields the sender X key and the body', () {
      final payload = MessagePayload.parse('x1 $key\nhi there');
      expect(payload, isA<DirectPayload>());
      final direct = payload as DirectPayload;
      expect(direct.senderX, key);
      expect(direct.text, 'hi there');
    });

    test('a direct body may span newlines', () {
      final direct =
          MessagePayload.parse('x1 $key\nline1\nline2') as DirectPayload;
      expect(direct.text, 'line1\nline2');
    });

    test('a direct header with a bad key falls back to text', () {
      const raw = 'x1 nothex\nhi';
      final payload = MessagePayload.parse(raw);
      expect(payload, isA<TextPayload>());
      expect((payload as TextPayload).text, raw);
    });

    test('a delivered receipt parses its ids', () {
      final payload = MessagePayload.parse('d1\n$key,$key2');
      expect(payload, isA<ReceiptPayload>());
      final receipt = payload as ReceiptPayload;
      expect(receipt.kind, ReceiptKind.delivered);
      expect(receipt.ids, [key, key2]);
    });

    test('a read receipt parses its ids', () {
      final receipt = MessagePayload.parse('r1\n$key2') as ReceiptPayload;
      expect(receipt.kind, ReceiptKind.read);
      expect(receipt.ids, [key2]);
    });

    test('a malformed receipt is control, never a text bubble', () {
      final empty = MessagePayload.parse('d1\n');
      expect(empty, isA<ReceiptPayload>());
      expect((empty as ReceiptPayload).ids, isEmpty);

      final garbage = MessagePayload.parse('r1\nnothex');
      expect(garbage, isA<ReceiptPayload>());
      expect((garbage as ReceiptPayload).ids, isEmpty);
    });

    test('a truncated receipt keeps the ids it did carry', () {
      final payload = MessagePayload.parse('d1\n$key,bad') as ReceiptPayload;
      expect(payload.ids, [key]);
    });

    test('a receipt id list is clamped to the limit', () {
      final ids = List.generate(
        maxReceiptIds + 5,
        (i) => i.toRadixString(16).padLeft(64, '0'),
      );
      final receipt = MessagePayload.parse('d1\n${ids.join(',')}')
          as ReceiptPayload;
      expect(receipt.ids, hasLength(maxReceiptIds));
      expect(receipt.ids.first, ids.first);
    });

    test('a group message carries conversation, correlation and sender', () {
      final payload =
          MessagePayload.parse('g2 $conv $corr $key\nhello team');
      expect(payload, isA<GroupMessagePayload>());
      final group = payload as GroupMessagePayload;
      expect(group.conversationId, conv);
      expect(group.corrId, corr);
      expect(group.senderX, key);
      expect(group.kind, GroupContainerKind.message);
      expect(group.value, 'hello team');
    });

    test('a group title parses', () {
      final title = MessagePayload.parse('t1 $conv $key\nNew name')
          as GroupMessagePayload;
      expect(title.kind, GroupContainerKind.title);
      expect(title.conversationId, conv);
      expect(title.senderX, key);
      expect(title.value, 'New name');
    });

    test('a malformed group header falls back to text', () {
      final raw = 'g2 $conv short $key\nhello';
      expect(MessagePayload.parse(raw), isA<TextPayload>());
    });

    test('legacy g1/m1 containers still parse', () {
      final message = MessagePayload.parse('g1$conv\nhi');
      expect(message, isA<GroupMessagePayload>());
      final group = message as GroupMessagePayload;
      expect(group.conversationId, conv);
      expect(group.corrId, '');
      expect(group.senderX, '');
      expect(group.kind, GroupContainerKind.message);
      expect(group.value, 'hi');

      final title = MessagePayload.parse('m1$conv\nTeam')
          as GroupMessagePayload;
      expect(title.kind, GroupContainerKind.title);
      expect(title.value, 'Team');
    });
  });

  group('compose round-trips through parse', () {
    test('direct', () {
      final raw = MessagePayload.composeDirect(senderX: key, text: 'hi');
      final direct = MessagePayload.parse(raw) as DirectPayload;
      expect(direct.senderX, key);
      expect(direct.text, 'hi');
    });

    test('group message', () {
      final raw = MessagePayload.composeGroupMessage(
        conversationId: conv,
        corrId: corr,
        senderX: key,
        text: 'all hands',
      );
      final group = MessagePayload.parse(raw) as GroupMessagePayload;
      expect(group.conversationId, conv);
      expect(group.corrId, corr);
      expect(group.senderX, key);
      expect(group.value, 'all hands');
    });

    test('group title', () {
      final title = MessagePayload.parse(
        MessagePayload.composeGroupTitle(
          conversationId: conv,
          senderX: key,
          title: 'New name',
        ),
      ) as GroupMessagePayload;
      expect(title.kind, GroupContainerKind.title);
      expect(title.value, 'New name');
    });

    test('receipt', () {
      final payload = MessagePayload.parse(
        MessagePayload.composeReceipt(
          kind: ReceiptKind.read,
          ids: [key, key2],
        ),
      ) as ReceiptPayload;
      expect(payload.kind, ReceiptKind.read);
      expect(payload.ids, [key, key2]);
    });

    test('one receipt frame never exceeds the id cap', () {
      final ids = List.generate(
        maxReceiptIds + 3,
        (i) => '$i'.padLeft(64, '0'),
      );
      final encoded = MessagePayload.composeReceipt(
        kind: ReceiptKind.delivered,
        ids: ids,
      );
      final receipt = MessagePayload.parse(encoded) as ReceiptPayload;
      expect(receipt.ids, hasLength(maxReceiptIds));
    });

    test('composeReceipts splits a long batch, never dropping the tail', () {
      final ids = List.generate(
        maxReceiptIds * 2 + 7,
        (i) => '$i'.padLeft(64, '0'),
      );
      final frames = MessagePayload.composeReceipts(
        kind: ReceiptKind.read,
        ids: ids,
      );
      expect(frames, hasLength(3));
      final acked = <String>[];
      for (final frame in frames) {
        final receipt = MessagePayload.parse(frame) as ReceiptPayload;
        expect(receipt.ids.length, lessThanOrEqualTo(maxReceiptIds));
        acked.addAll(receipt.ids);
      }
      expect(acked, ids);
    });

    test('a batch of only malformed ids produces no receipt frame', () {
      expect(
        MessagePayload.composeReceipts(
          kind: ReceiptKind.delivered,
          ids: const ['', 'zz'],
        ),
        isEmpty,
      );
    });
  });

  group('replies', () {
    final ref = '1' * 64;
    final quoteX = '2' * 64;
    final conv = 'c' * 64;
    final corr = 'd' * 64;

    test('x2 parses a reply with quote and preview', () {
      final payload = MessagePayload.parse(
        'x2 $key $ref $quoteX\nquoted line\nactual body',
      ) as DirectPayload;
      expect(payload.senderX, key);
      expect(payload.text, 'actual body');
      final quote = payload.quote!;
      expect(quote.refId, ref);
      expect(quote.authorX, quoteX);
      expect(quote.preview, 'quoted line');
    });

    test('x2 with missing second newline keeps the text, drops the quote', () {
      final raw = 'x2 $key $ref $quoteX\nquoted only';
      final payload = MessagePayload.parse(raw) as DirectPayload;
      expect(payload.senderX, key);
      expect(payload.text, 'quoted only');
      expect(payload.quote, isNull);
    });

    test('x2 with bad ref id falls back to text', () {
      final raw = 'x2 $key badhex $quoteX\nq\nb';
      expect(MessagePayload.parse(raw), isA<TextPayload>());
    });

    test('x2 with bad quote author falls back to text', () {
      final raw = 'x2 $key $ref nothex\nq\nb';
      expect(MessagePayload.parse(raw), isA<TextPayload>());
    });

    test('g3 parses a group reply', () {
      final payload = MessagePayload.parse(
        'g3 $conv $corr $key $ref $quoteX\npreview\nbody',
      ) as GroupMessagePayload;
      expect(payload.kind, GroupContainerKind.message);
      expect(payload.conversationId, conv);
      expect(payload.corrId, corr);
      expect(payload.senderX, key);
      expect(payload.value, 'body');
      expect(payload.quote?.refId, ref);
      expect(payload.quote?.preview, 'preview');
    });

    test('g3 with wrong part count falls back to text', () {
      final raw = 'g3 $conv $corr $key $ref\np\nb';
      expect(MessagePayload.parse(raw), isA<TextPayload>());
    });

    test('g3 with no preview line stays a group message, quote dropped', () {
      final raw = 'g3 $conv $corr $key $ref $quoteX\nonly one line';
      final payload = MessagePayload.parse(raw) as GroupMessagePayload;
      expect(payload.kind, GroupContainerKind.message);
      expect(payload.conversationId, conv);
      expect(payload.corrId, corr);
      expect(payload.senderX, key);
      expect(payload.value, 'only one line');
      expect(payload.quote, isNull);
    });

    test('composeDirect with quote produces x2 and round-trips', () {
      final raw = MessagePayload.composeDirect(
        senderX: key,
        text: 'reply text',
        quote: QuoteRef(
          refId: ref,
          authorX: quoteX,
          preview: 'quoted',
        ),
      );
      expect(raw.startsWith('x2'), isTrue);
      final parsed = MessagePayload.parse(raw) as DirectPayload;
      expect(parsed.text, 'reply text');
      expect(parsed.quote?.preview, 'quoted');
    });

    test('compose falls back to x1 when quote ids are invalid', () {
      final raw = MessagePayload.composeDirect(
        senderX: key,
        text: 'hi',
        quote: QuoteRef(
          refId: 'bad',
          authorX: quoteX,
          preview: 'q',
        ),
      );
      expect(raw.startsWith('x1'), isTrue);
    });

    test('compose strips newlines from preview and clamps it', () {
      final long = 'a' * 200;
      final raw = MessagePayload.composeGroupMessage(
        conversationId: conv,
        corrId: corr,
        senderX: key,
        text: 'body',
        quote: QuoteRef(
          refId: ref,
          authorX: quoteX,
          preview: 'line1\nline2\r$long',
        ),
      );
      expect(raw.startsWith('g3'), isTrue);
      final parsed = MessagePayload.parse(raw) as GroupMessagePayload;
      expect(parsed.quote?.preview, contains('line1 line2'));
      expect(parsed.quote!.preview.runes.length, 160);
    });
  });

  group('pin sync payload', () {
    test('round-trips pin and unpin operations', () {
      final raw = MessagePayload.composePinSync(
        conversationId: conv,
        messageId: key2,
        actorX: key,
        eventTs: 123456789,
        pinned: true,
      );
      final parsed = MessagePayload.parse(raw);
      expect(parsed, isA<PinSyncPayload>());
      final pin = parsed as PinSyncPayload;
      expect(pin.conversationId, conv);
      expect(pin.messageId, key2);
      expect(pin.actorX, key);
      expect(pin.eventTs, 123456789);
      expect(pin.pinned, isTrue);

      final unpin = MessagePayload.parse(
        MessagePayload.composePinSync(
          conversationId: conv,
          messageId: key2,
          actorX: key,
          eventTs: 123456790,
          pinned: false,
        ),
      ) as PinSyncPayload;
      expect(unpin.pinned, isFalse);
    });

    test('malformed pin sync is dropped, never rendered as text', () {
      expect(
        MessagePayload.parse('d1\np1:pin:bad:$key2:$key:1'),
        isA<DroppedPayload>(),
      );
      expect(
        MessagePayload.parse('d1\np1:pin:$conv:$key2:$key:not-a-time'),
        isA<DroppedPayload>(),
      );
      expect(
        MessagePayload.parse('d1\np1:nope:$conv:$key2:$key:1'),
        isA<DroppedPayload>(),
      );
    });

    test('ordinary delivered and read receipts still parse', () {
      final delivered = MessagePayload.parse('d1\n$key,$key2');
      expect(delivered, isA<ReceiptPayload>());
      expect((delivered as ReceiptPayload).kind, ReceiptKind.delivered);
      expect(delivered.ids, [key, key2]);
      final read = MessagePayload.parse('r1\n$key');
      expect((read as ReceiptPayload).kind, ReceiptKind.read);
    });
  });


  group('sender name in every container', () {
    test('direct and reply round-trip the sender name and keep the text', () {
      final direct = MessagePayload.parse(
        MessagePayload.composeDirect(
          senderX: key,
          text: 'hello',
          senderName: 'Alice',
        ),
      ) as DirectPayload;
      expect(direct.senderX, key);
      expect(direct.text, 'hello');
      expect(direct.senderName, 'Alice');

      final reply = MessagePayload.parse(
        MessagePayload.composeDirect(
          senderX: key,
          text: 'answer',
          senderName: 'Alice',
          quote: QuoteRef(
            refId: key2,
            authorX: conv,
            preview: 'quoted',
          ),
        ),
      ) as DirectPayload;
      expect(reply.text, 'answer');
      expect(reply.quote?.preview, 'quoted');
      expect(reply.senderName, 'Alice');
    });

    test('group message round-trips the sender name', () {
      final raw = MessagePayload.composeGroupMessage(
        conversationId: conv,
        corrId: corr,
        senderX: key,
        text: 'team',
        senderName: 'Ann',
      );
      final group = MessagePayload.parse(raw) as GroupMessagePayload;
      expect(group.value, 'team');
      expect(group.senderName, 'Ann');
    });

    test('media and file manifests round-trip the sender name', () {
      final media = MessagePayload.parse(
        MessagePayload.composeMediaDirect(
          senderX: key,
          blobId: key2,
          kind: MediaKind.photo,
          mime: 'image/png',
          byteCount: 3,
          durationMs: 0,
          dataBase64: 'AAAA',
          senderName: 'Alice',
        ),
      ) as MediaPayload;
      expect(media.senderName, 'Alice');
      expect(media.dataBase64, 'AAAA');

      final groupMedia = MessagePayload.parse(
        MessagePayload.composeMediaGroup(
          conversationId: conv,
          corrId: corr,
          senderX: key,
          blobId: key2,
          kind: MediaKind.photo,
          mime: 'image/png',
          byteCount: 3,
          durationMs: 0,
          dataBase64: 'AAAA',
          senderName: 'Alice',
        ),
      ) as MediaPayload;
      expect(groupMedia.senderName, 'Alice');

      final manifest = ChunkManifest(
        transferId: key,
        blobId: key2,
        kind: 'file',
        mime: 'application/pdf',
        byteCount: 3,
        chunkSize: 3,
        chunkCount: 1,
        sha256: key,
        durationMs: 0,
      );
      final file = MessagePayload.parse(
        MessagePayload.composeFileManifestDirect(
          senderX: key,
          manifest: manifest,
          senderName: 'Alice',
        ),
      ) as FileManifestPayload;
      expect(file.senderName, 'Alice');
      expect(file.manifest.mime, 'application/pdf');

      final groupFile = MessagePayload.parse(
        MessagePayload.composeFileManifestGroup(
          conversationId: conv,
          corrId: corr,
          senderX: key,
          manifest: manifest,
          senderName: 'Alice',
        ),
      ) as FileManifestPayload;
      expect(groupFile.senderName, 'Alice');
    });

    test('the name is normalized, clamped and cannot inject lines', () {
      final raw = MessagePayload.composeDirect(
        senderX: key,
        text: 'text',
        senderName: '  Alice\n\t  Smith \u0000 ${'x' * 100}  ',
      );
      final payload = MessagePayload.parse(raw) as DirectPayload;
      expect(payload.senderName, startsWith('Alice Smith '));
      expect(payload.senderName.contains('\n'), isFalse);
      expect(payload.senderName.runes.length, maxDisplayNameLength);
      expect(payload.text, 'text');
    });

    test('an empty or blank name is omitted', () {
      final raw = MessagePayload.composeDirect(
        senderX: key,
        text: 'text',
        senderName: ' \n\t ',
      );
      expect(raw, 'x1 $key\ntext');
      expect((MessagePayload.parse(raw) as DirectPayload).senderName, isEmpty);
    });

    test('old containers without a name still parse normally', () {
      final old = MessagePayload.parse('x1 $key\nhi') as DirectPayload;
      expect(old.text, 'hi');
      expect(old.senderName, isEmpty);
      final group = MessagePayload.parse(
        'g2 $conv $corr $key\nhi',
      ) as GroupMessagePayload;
      expect(group.senderName, isEmpty);
    });

    test('a malformed name marker still keeps the message text', () {
      final raw = 'x1 $key\nhi\n\u2063\u2063';
      final payload = MessagePayload.parse(raw) as DirectPayload;
      expect(payload.text, 'hi');
      expect(payload.senderName, isEmpty);
    });

    test('new containers keep the legacy header, never an unknown tag', () {
      final raw = MessagePayload.composeDirect(
        senderX: key,
        text: 'hi',
        senderName: 'Alice',
      );
      expect(raw.startsWith('x1 $key\nhi\n'), isTrue);
      // A legacy parser splits at the first newline and sees the same
      // container header; it never receives an unknown protocol tag.
      expect(raw.split('\n').first, 'x1 $key');
    });
  });

}

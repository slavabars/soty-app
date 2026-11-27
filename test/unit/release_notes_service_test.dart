import 'package:dtm_app/core/security_limits.dart';
import 'package:dtm_app/core/storage/database.dart';
import 'package:dtm_app/core/storage/settings_dao.dart';
import 'package:dtm_app/core/update/release_notes.dart';
import 'package:dtm_app/core/update/update_client.dart';
import 'package:flutter_test/flutter_test.dart';

final class _FakeNotesFeed implements ReleaseNotesFeed {
  String? notes;
  bool fail = false;
  int calls = 0;
  String? lastVersion;

  @override
  Future<String?> fetchTagNotes(String version) async {
    calls++;
    lastVersion = version;
    if (fail) throw const UpdateCheckException('offline');
    return notes;
  }
}

void main() {
  late AppDatabase db;
  late SettingsDao settings;
  late _FakeNotesFeed feed;
  late ReleaseNotesService service;

  setUp(() {
    db = AppDatabase.inMemory();
    settings = SettingsDao(db);
    feed = _FakeNotesFeed();
    service = ReleaseNotesService(feed: feed, settings: settings);
  });

  tearDown(() => db.close());

  test('a fetched changelog is trimmed and cached for offline use', () async {
    feed.notes = '  ## Что нового\n\n- Исправление\n';

    final notes = await service.fetch('1.7.21+39');

    expect(notes, '## Что нового\n\n- Исправление');
    expect(feed.lastVersion, '1.7.21+39');
    expect(await service.cached('1.7.21+39'), notes);
  });

  test('a failed request keeps the previously cached text', () async {
    await settings.set(
      ReleaseNotesService.cacheKey('1.7.21+39'),
      '## Что нового\n\n- Из кэша',
    );
    feed.fail = true;

    expect(await service.fetch('1.7.21+39'), isNull);
    expect(await service.cached('1.7.21+39'), '## Что нового\n\n- Из кэша');
  });

  test('an empty answer is not cached', () async {
    feed.notes = '   ';

    expect(await service.fetch('1.7.21+39'), isNull);
    expect(await service.cached('1.7.21+39'), isNull);
  });

  test('a corrupted or oversized cache entry is ignored', () async {
    await settings.set(
      ReleaseNotesService.cacheKey('1.7.21+39'),
      'x' * (maxUpdateNotesChars + 1),
    );

    expect(await service.cached('1.7.21+39'), isNull);
  });

  test('a malformed version never reaches the feed', () async {
    feed.notes = 'notes';
    for (final version in ['', '   ', 'v' * 200, 'х' * 65]) {
      expect(await service.fetch(version), isNull, reason: version);
    }
    expect(feed.calls, 0);
  });
}

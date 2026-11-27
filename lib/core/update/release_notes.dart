import '../security_limits.dart' show maxUpdateNotesChars;
import '../storage/settings_dao.dart';
import 'update_client.dart' show ReleaseNotesFeed;

/// Loads the changelog of the installed build and remembers the last
/// successful answer.
///
/// Depends on [ReleaseNotesFeed], not on the full update feed: this path can
/// read a public release body but can never download or install an APK, so it
/// is safe in the Play build. The cached text is what the version dialog shows
/// when GitHub is unreachable.
class ReleaseNotesService {
  ReleaseNotesService({
    required ReleaseNotesFeed feed,
    required SettingsDao settings,
  }) : _feed = feed,
       _settings = settings;

  static const String cacheKeyPrefix = 'soty.update.notes.';

  /// The tag injected by the build (`X.Y.Z+N` and similar); the same bound as
  /// [UpdateClient.fetchTagNotes] so a corrupt value never becomes a giant
  /// settings key.
  static final RegExp _versionPattern = RegExp(
    r'^[0-9A-Za-z][0-9A-Za-z.+_-]{0,63}$',
  );

  final ReleaseNotesFeed _feed;
  final SettingsDao _settings;

  /// Key under which the notes of [version] are stored in `app_settings`.
  static String cacheKey(String version) => '$cacheKeyPrefix$version';

  static bool _isUsableVersion(String version) =>
      _versionPattern.hasMatch(version);

  /// Notes remembered from an earlier successful fetch, or `null`.
  ///
  /// The stored blob is on-device state and could be corrupt, so an oversized
  /// or empty value is ignored instead of rendered.
  Future<String?> cached(String version) async {
    if (!_isUsableVersion(version)) return null;
    final text = await _settings.get(cacheKey(version));
    if (text == null || text.isEmpty || text.length > maxUpdateNotesChars) {
      return null;
    }
    return text;
  }

  /// Fetches the notes of [version] and caches them.
  ///
  /// A network failure, a missing tag or an empty body returns `null`; the
  /// cached copy, if any, is left untouched so the dialog can still show it.
  Future<String?> fetch(String version) async {
    if (!_isUsableVersion(version)) return null;
    try {
      final raw = await _feed.fetchTagNotes(version);
      final notes = raw?.trim();
      if (notes == null || notes.isEmpty) return null;
      final bounded = notes.length > maxUpdateNotesChars
          ? notes.substring(0, maxUpdateNotesChars)
          : notes;
      await _settings.set(cacheKey(version), bounded);
      return bounded;
    } on Exception {
      return null;
    }
  }
}

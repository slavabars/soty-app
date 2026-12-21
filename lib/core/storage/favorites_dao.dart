import 'package:drift/drift.dart';

import '../../models/message_payload.dart' show MediaKind;
import 'database.dart';

/// One local favorites snapshot as the controller and UI consume it.
class FavoriteEntry {
  final String id;
  final String sourceMessageId;
  final String sourceConversationId;
  final String authorName;
  final String authorPubKey;
  final String body;
  final int messageTimestamp;
  final int addedAt;
  final MediaKind? mediaKind;
  final String mediaMime;
  final int mediaBytes;
  final int mediaDurationMs;
  final String mediaBlobId;

  const FavoriteEntry({
    required this.id,
    required this.sourceMessageId,
    required this.sourceConversationId,
    required this.authorName,
    required this.authorPubKey,
    required this.body,
    required this.messageTimestamp,
    required this.addedAt,
    this.mediaKind,
    this.mediaMime = '',
    this.mediaBytes = 0,
    this.mediaDurationMs = 0,
    this.mediaBlobId = '',
  });
}

/// Local-only storage of favorites. Rows are ordered by [addedAt] descending
/// (newest favorite first); snapshots are never synced or relayed.
class FavoritesDao extends DatabaseAccessor<AppDatabase> {
  FavoritesDao(super.db);

  Future<List<FavoriteEntry>> all() async {
    final rows = await (select(db.favorites)..orderBy([
          (f) => OrderingTerm.desc(f.addedAt),
          (f) => OrderingTerm.desc(f.id),
        ]))
        .get();
    return [for (final row in rows) _fromRow(row)];
  }

  Future<List<FavoriteEntry>> oldestFirst() async {
    final rows = await (select(db.favorites)..orderBy([
          (f) => OrderingTerm.asc(f.addedAt),
          (f) => OrderingTerm.asc(f.id),
        ]))
        .get();
    return [for (final row in rows) _fromRow(row)];
  }

  Future<FavoriteEntry?> byId(String sourceMessageId) async {
    final row = await (select(db.favorites)
          ..where((f) => f.id.equals(sourceMessageId)))
        .getSingleOrNull();
    return row == null ? null : _fromRow(row);
  }

  Future<bool> exists(String sourceMessageId) async {
    final row = await (select(db.favorites)
          ..where((f) => f.id.equals(sourceMessageId))
          ..limit(1))
        .getSingleOrNull();
    return row != null;
  }

  Future<Set<String>> sourceIds() async {
    final rows = await select(db.favorites).get();
    return {for (final row in rows) row.sourceMessageId};
  }

  Future<void> insert(FavoriteEntry entry) async {
    await into(db.favorites).insert(
      FavoritesCompanion.insert(
        id: entry.id,
        sourceMessageId: entry.sourceMessageId,
        sourceConversationId: entry.sourceConversationId,
        authorName: Value(entry.authorName),
        authorPubKey: Value(entry.authorPubKey),
        body: Value(entry.body),
        messageTimestamp: entry.messageTimestamp,
        addedAt: entry.addedAt,
        mediaKind: Value(entry.mediaKind?.name ?? ''),
        mediaMime: Value(entry.mediaMime),
        mediaBytes: Value(entry.mediaBytes),
        mediaDurationMs: Value(entry.mediaDurationMs),
        mediaBlobId: Value(entry.mediaBlobId),
      ),
    );
  }

  Future<bool> deleteFavorite(String sourceMessageId) async {
    final removed = await (delete(db.favorites)
          ..where((f) => f.id.equals(sourceMessageId)))
        .go();
    return removed > 0;
  }

  Future<int> count() async {
    final countExp = db.favorites.id.count();
    final row = await (selectOnly(db.favorites)..addColumns([countExp]))
        .getSingle();
    return row.read(countExp) ?? 0;
  }

  Future<int> totalMediaBytes() async {
    final sum = db.favorites.mediaBytes.sum();
    final row = await (selectOnly(db.favorites)..addColumns([sum])).getSingle();
    return row.read(sum) ?? 0;
  }

  FavoriteEntry _fromRow(Favorite row) => FavoriteEntry(
        id: row.id,
        sourceMessageId: row.sourceMessageId,
        sourceConversationId: row.sourceConversationId,
        authorName: row.authorName,
        authorPubKey: row.authorPubKey,
        body: row.body,
        messageTimestamp: row.messageTimestamp,
        addedAt: row.addedAt,
        mediaKind: row.mediaKind.isEmpty
            ? null
            : MediaKind.values.firstWhere(
                (kind) => kind.name == row.mediaKind,
                orElse: () => MediaKind.photo,
              ),
        mediaMime: row.mediaMime,
        mediaBytes: row.mediaBytes,
        mediaDurationMs: row.mediaDurationMs,
        mediaBlobId: row.mediaBlobId,
      );
}

part of '../../heart_db.dart';

/// One stored body entry: [pending] for a change or a removal the server
/// hasn't taken, [deleted] for one removed here.
typedef StoredSealedEntry = ({SealedEntry entry, bool pending, bool deleted});

/// Body entries (heart-of-yours#910), kept as ciphertext so they show
/// offline, and where this device's read of the server's feed of them stands.
mixin _SealedEntries on _LocalDatabase {
  static String _cursorKey(String userId) => 'sealed_entries:$userId';

  /// Every entry of [userId]'s, removed ones included.
  Future<List<StoredSealedEntry>> getSealedEntries(String userId) async {
    final rows = await _db.query(_sealedEntries, where: 'user_id = ?', whereArgs: [userId]);
    return [
      for (final row in rows)
        (
          entry: SealedEntry(
            id: row['id'] as String,
            content: row['content'] as String,
            updatedAt: DateTime.parse(row['updated_at'] as String),
          ),
          pending: row['pending'] == 1,
          deleted: row['deleted'] == 1,
        ),
    ];
  }

  /// Adds [entries], or replaces those already here by id.
  Future<void> storeSealedEntries(String userId, Iterable<StoredSealedEntry> entries) {
    return _db.transaction((txn) async {
      final batch = txn.batch();
      for (final each in entries) {
        batch.insert(_sealedEntries, _sealedEntryRow(userId, each), conflictAlgorithm: .replace);
      }
      await batch.commit(noResult: true);
    });
  }

  /// Takes one page of the server's feed: [entries] as they stand there,
  /// [removed] gone there, and [cursor] as where the next read starts, all in
  /// one transaction, so the place in the feed never runs ahead of the rows.
  /// A change made here that waits to be sent stays as it is, and so does an
  /// entry here that changed later than what the page says of it: the feed
  /// moves on past the page either way, so anything else in it is taken.
  Future<void> takeSealedEntries(
    String userId, {
    required Iterable<SealedEntry> entries,
    required Iterable<({String id, DateTime deletedAt})> removed,
    required String? cursor,
  }) {
    return _db.transaction((txn) async {
      final rows = await txn.query(
        _sealedEntries,
        columns: ['id', 'pending', 'updated_at'],
        where: 'user_id = ?',
        whereArgs: [userId],
      );
      final held = {
        for (final row in rows)
          row['id'] as String: (pending: row['pending'] == 1, at: DateTime.parse(row['updated_at'] as String)),
      };
      // what this device holds outlives a change made before it
      bool stays(String id, DateTime incoming) => switch (held[id]) {
        (pending: true, at: _) => true,
        (pending: false, :final at) => at.isAfter(incoming),
        null => false,
      };
      final batch = txn.batch();
      for (final (:id, :deletedAt) in removed) {
        if (stays(id, deletedAt)) continue;
        batch.delete(_sealedEntries, where: 'user_id = ? AND id = ?', whereArgs: [userId, id]);
      }
      for (final entry in entries) {
        if (stays(entry.id, entry.updatedAt)) continue;
        batch.insert(
          _sealedEntries,
          _sealedEntryRow(userId, (entry: entry, pending: false, deleted: false)),
          conflictAlgorithm: .replace,
        );
      }
      switch (cursor) {
        case final String cursor:
          batch.insert(
            _syncs,
            {
              'table_name': _cursorKey(userId),
              'version': cursor,
              'synced_at': DateTime.now().toUtc().toIso8601String(),
            },
            conflictAlgorithm: .replace,
          );
        case null:
          batch.delete(_syncs, where: 'table_name = ?', whereArgs: [_cursorKey(userId)]);
      }
      await batch.commit(noResult: true);
    });
  }

  /// Where [userId]'s next read of the feed starts, null for the beginning.
  Future<String?> getSealedEntriesCursor(String userId) async {
    final rows = await _db.query(
      _syncs,
      columns: ['version'],
      where: 'table_name = ?',
      whereArgs: [_cursorKey(userId)],
    );
    return switch (rows) {
      [{'version': final String cursor}] => cursor,
      _ => null,
    };
  }

  /// Forgets where the feed stands, so the next read starts from the
  /// beginning (`stale_cursor`). Every row stays until that read is whole.
  Future<void> forgetSealedEntriesCursor(String userId) {
    return _db.delete(_syncs, where: 'table_name = ?', whereArgs: [_cursorKey(userId)]);
  }

  /// After a whole read from the beginning: forgets every entry the server
  /// no longer has, all but [listed] and what waits to be sent.
  Future<void> keepListedSealedEntries(String userId, Set<String> listed) {
    return _db.transaction((txn) async {
      final rows = await txn.query(
        _sealedEntries,
        columns: ['id'],
        where: 'user_id = ? AND pending = 0',
        whereArgs: [userId],
      );
      final batch = txn.batch();
      for (final row in rows) {
        final id = row['id'] as String;
        if (listed.contains(id)) continue;
        batch.delete(_sealedEntries, where: 'user_id = ? AND id = ?', whereArgs: [userId, id]);
      }
      await batch.commit(noResult: true);
    });
  }

  /// Forgets the entry [id]: one the server no longer holds.
  Future<void> deleteSealedEntry(String userId, String id) {
    return _db.delete(_sealedEntries, where: 'user_id = ? AND id = ?', whereArgs: [userId, id]);
  }

  Map<String, Object?> _sealedEntryRow(String userId, StoredSealedEntry stored) {
    final (:entry, :pending, :deleted) = stored;
    return {
      'user_id': userId,
      'id': entry.id,
      'content': entry.content,
      'updated_at': entry.updatedAt.toUtc().toIso8601String(),
      'pending': pending ? 1 : 0,
      'deleted': deleted ? 1 : 0,
    };
  }
}

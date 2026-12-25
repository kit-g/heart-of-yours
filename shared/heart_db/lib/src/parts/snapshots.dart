part of '../../heart_db.dart';

/// The last copy of a list only the server holds (#918): a coach's roster,
/// their connections, their library's list, the push settings. Kept as the
/// server sent it, so a cold start shows it at once and the read behind it
/// only refreshes. One JSON document per uid and kind, in `syncs`.
mixin _Snapshots on _LocalDatabase {
  static String prefix(String userId) => 'snapshot:$userId:';

  static String _key(String userId, String kind) => '${prefix(userId)}$kind';

  /// [userId]'s last copy of [kind], as stored; null when there is none.
  Future<String?> getSnapshot(String userId, String kind) async {
    final rows = await _db.query(
      _syncs,
      columns: ['version'],
      where: 'table_name = ?',
      whereArgs: [_key(userId, kind)],
    );
    return switch (rows) {
      [{'version': final String json}] => json,
      _ => null,
    };
  }

  /// Forgets every copy [userId] kept: on an account's deletion, whose
  /// connections and clients must not stay on the device after it.
  Future<void> forgetSnapshots(String userId) {
    return _db.delete(
      _syncs,
      where: 'substr(table_name, 1, ?) = ?',
      whereArgs: [prefix(userId).length, prefix(userId)],
    );
  }

  /// Keeps [json] as [userId]'s copy of [kind], over the last one.
  Future<void> storeSnapshot(String userId, String kind, String json) {
    return _db.insert(
      _syncs,
      {
        'table_name': _key(userId, kind),
        'version': json,
        'synced_at': DateTime.now().toUtc().toIso8601String(),
      },
      conflictAlgorithm: .replace,
    );
  }
}

part of '../../heart_db.dart';

/// The last copy of a list only the server holds (#918): a coach's roster,
/// their connections, their library's list, the push settings. Kept as the
/// server sent it, so a cold start shows it at once and the read behind it
/// only refreshes. One JSON document per uid and kind, in `syncs`.
mixin _Snapshots on _LocalDatabase {
  static String _key(String userId, String kind) => 'snapshot:$userId:$kind';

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

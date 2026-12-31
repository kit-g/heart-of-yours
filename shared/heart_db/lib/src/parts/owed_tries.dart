part of '../../heart_db.dart';

/// The launches an owed row went unsent on for a reason on this build
/// (heart-of-yours#917): counted here so the count outlives the launch, and
/// kept with the [build] that counted it. Another build's count is its own
/// bug's: read as none, and counted again from one.
mixin _OwedTries on _LocalDatabase {
  /// Counts one more launch for [rowId] of [kind] on [build], and answers
  /// the count.
  Future<int> countOwedTry(String kind, String rowId, String userId, {required String build}) {
    return _db.transaction((txn) async {
      await txn.rawInsert(sql.countOwedTry, [userId, kind, rowId, build]);
      final rows = await txn.query(
        _owedTries,
        columns: ['tries'],
        where: 'user_id = ? AND kind = ? AND row_id = ?',
        whereArgs: [userId, kind, rowId],
      );
      return rows.first['tries'] as int;
    });
  }

  /// Forgets the count of [rowId] of [kind]: it has had its answer.
  Future<void> forgetOwedTries(String kind, String rowId, String userId) {
    return _db.delete(_owedTries, where: 'user_id = ? AND kind = ? AND row_id = ?', whereArgs: [userId, kind, rowId]);
  }

  /// The rows of [kind] with a count for [userId] on [build].
  Future<Set<String>> getOwedTryRows(String kind, String userId, {required String build}) async {
    final rows = await _db.query(
      _owedTries,
      columns: ['row_id'],
      where: 'user_id = ? AND kind = ? AND build = ?',
      whereArgs: [userId, kind, build],
    );
    return {for (final row in rows) row['row_id'] as String};
  }
}

part of '../../heart_db.dart';

/// The launches an owed row went unsent on for a reason on this build
/// (heart-of-yours#917): counted here so the count outlives the launch.
mixin _OwedTries on _LocalDatabase {
  /// Counts one more launch for [rowId] of [kind], and answers the count.
  Future<int> countOwedTry(String kind, String rowId, String userId) {
    return _db.transaction((txn) async {
      await txn.rawInsert(sql.countOwedTry, [userId, kind, rowId]);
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

  /// The rows of [kind] with a count for [userId].
  Future<Set<String>> getOwedTryRows(String kind, String userId) async {
    final rows = await _db.query(
      _owedTries,
      columns: ['row_id'],
      where: 'user_id = ? AND kind = ?',
      whereArgs: [userId, kind],
    );
    return {for (final row in rows) row['row_id'] as String};
  }
}

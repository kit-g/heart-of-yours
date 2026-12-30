part of '../../heart_db.dart';

/// One stored check-in: [pending] for one sent or taken back here that the
/// server hasn't taken, [deleted] for one taken back here.
typedef StoredCheckIn = ({CheckIn checkIn, bool pending, bool deleted});

/// Check-in schedules and check-ins (heart-of-yours#910), as ciphertext.
mixin _CheckIns on _LocalDatabase {
  static String _cursorKey(String userId, String connectionId) => 'check_ins:$userId:$connectionId';

  Future<List<CheckInSchedule>> getCheckInSchedules(String userId) async {
    final rows = await _db.query(_checkInSchedules, where: 'user_id = ?', whereArgs: [userId]);
    return [
      for (final row in rows)
        if (_readSchedule(row['body'] as String) case final CheckInSchedule schedule) schedule,
    ];
  }

  static CheckInSchedule? _readSchedule(String body) {
    try {
      return CheckInSchedule.fromJson(jsonDecode(body) as Map);
    } catch (_) {
      return null;
    }
  }

  /// Makes [schedules] every schedule of [userId]'s: one missing was stopped.
  Future<void> replaceCheckInSchedules(String userId, Iterable<CheckInSchedule> schedules) {
    return _db.transaction((txn) async {
      final batch = txn.batch()..delete(_checkInSchedules, where: 'user_id = ?', whereArgs: [userId]);
      for (final schedule in schedules) {
        batch.insert(_checkInSchedules, {
          'user_id': userId,
          'connection_id': schedule.connectionId,
          'body': jsonEncode(schedule.toMap()),
        }, conflictAlgorithm: .replace);
      }
      await batch.commit(noResult: true);
    });
  }

  Future<List<StoredCheckIn>> getCheckIns(String userId) async {
    final rows = await _db.query(_checkIns, where: 'user_id = ?', whereArgs: [userId]);
    return [
      for (final row in rows)
        if (_readCheckIn(row['body'] as String) case final CheckIn checkIn)
          (checkIn: checkIn, pending: row['pending'] == 1, deleted: row['deleted'] == 1),
    ];
  }

  static CheckIn? _readCheckIn(String body) {
    try {
      return CheckIn.fromJson(jsonDecode(body) as Map);
    } catch (_) {
      return null;
    }
  }

  Future<void> storeCheckIns(String userId, Iterable<StoredCheckIn> checkIns) {
    return _db.transaction((txn) async {
      final batch = txn.batch();
      for (final each in checkIns) {
        batch.insert(_checkIns, _checkInRow(userId, each), conflictAlgorithm: .replace);
      }
      await batch.commit(noResult: true);
    });
  }

  /// One page of [connectionId]'s feed, with where the next starts, in one
  /// transaction. What waits to be sent stays, and so do those [keep] names.
  Future<void> takeCheckIns(
    String userId,
    String connectionId, {
    required Iterable<CheckIn> checkIns,
    required Iterable<String> removed,
    required String? cursor,
    Set<String> keep = const {},
  }) {
    return _db.transaction((txn) async {
      final rows = await txn.query(
        _checkIns,
        columns: ['id'],
        where: 'user_id = ? AND pending = 1',
        whereArgs: [userId],
      );
      final waiting = {...keep, for (final row in rows) row['id'] as String};
      final batch = txn.batch();
      for (final id in removed.where((id) => !waiting.contains(id))) {
        batch.delete(_checkIns, where: 'user_id = ? AND id = ?', whereArgs: [userId, id]);
      }
      for (final checkIn in checkIns.where((each) => !waiting.contains(each.id))) {
        batch.insert(
          _checkIns,
          _checkInRow(userId, (checkIn: checkIn, pending: false, deleted: false)),
          conflictAlgorithm: .replace,
        );
      }
      final key = _cursorKey(userId, connectionId);
      switch (cursor) {
        case final String cursor:
          batch.insert(_syncs, {
            'table_name': key,
            'version': cursor,
            'synced_at': DateTime.now().toUtc().toIso8601String(),
          }, conflictAlgorithm: .replace);
        case null:
          batch.delete(_syncs, where: 'table_name = ?', whereArgs: [key]);
      }
      await batch.commit(noResult: true);
    });
  }

  Future<String?> getCheckInsCursor(String userId, String connectionId) async {
    final rows = await _db.query(
      _syncs,
      columns: ['version'],
      where: 'table_name = ?',
      whereArgs: [_cursorKey(userId, connectionId)],
    );
    return switch (rows) {
      [{'version': final String cursor}] => cursor,
      _ => null,
    };
  }

  /// Forgets [connectionId]'s place in the feed and what the server placed.
  Future<void> restartCheckIns(String userId, String connectionId) {
    return _db.transaction((txn) async {
      await txn.delete(
        _checkIns,
        where: 'user_id = ? AND connection_id = ? AND pending = 0',
        whereArgs: [userId, connectionId],
      );
      await txn.delete(_syncs, where: 'table_name = ?', whereArgs: [_cursorKey(userId, connectionId)]);
    });
  }

  Future<void> deleteCheckIn(String userId, String id) {
    return _db.delete(_checkIns, where: 'user_id = ? AND id = ?', whereArgs: [userId, id]);
  }

  Map<String, Object?> _checkInRow(String userId, StoredCheckIn stored) {
    final (:checkIn, :pending, :deleted) = stored;
    return {
      'user_id': userId,
      'id': checkIn.id,
      'connection_id': checkIn.connectionId,
      'body': jsonEncode(checkIn.toMap()),
      'pending': pending ? 1 : 0,
      'deleted': deleted ? 1 : 0,
    };
  }
}

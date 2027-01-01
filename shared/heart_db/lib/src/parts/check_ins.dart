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
    String? cursor,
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

  static String _remindersKey(String userId) => 'check_in_reminders:$userId';

  static String _choicesKey(String userId) => 'check_in_choices:$userId';

  static String _draftsKey(String userId) => 'check_in_drafts:$userId';

  static String _openedKey(String userId) => 'check_in_opened:$userId';

  static String _allowedKey(String userId) => 'check_in_allowed:$userId';

  static String _owedSchedulesKey(String userId) => 'check_in_owed_schedules:$userId';

  static String _schedulesReadKey(String userId) => 'check_in_schedules_read:$userId';

  /// Every key a user's check-in state is kept under, one a store: what
  /// erasing the account takes, never a list kept apart that can drift.
  static List<String> blobKeys(String userId) => [
    _remindersKey(userId),
    _choicesKey(userId),
    _draftsKey(userId),
    _openedKey(userId),
    _allowedKey(userId),
    _owedSchedulesKey(userId),
    _schedulesReadKey(userId),
  ];

  /// A coach's schedule changes made here and not yet on the server, by
  /// connection: ciphertext and dates only.
  Future<Map<String, Map<String, dynamic>>> getOwedSchedules(String userId) async {
    return switch (await _blob(_owedSchedulesKey(userId))) {
      final Map map => {
        for (final MapEntry(:key, :value) in map.entries)
          if (value is Map) '$key': value.cast<String, dynamic>(),
      },
      _ => {},
    };
  }

  Future<void> storeOwedSchedules(String userId, Map<String, Map<String, dynamic>> owed) {
    return _keepBlob(_owedSchedulesKey(userId), owed, empty: owed.isEmpty);
  }

  /// The day the schedules were last read from the server here: what says a
  /// date they left out fell in a pause, offline too. Null where never.
  Future<DateTime?> getSchedulesReadOn(String userId) async {
    return switch (await _blob(_schedulesReadKey(userId))) {
      final String on => DateTime.tryParse(on),
      _ => null,
    };
  }

  Future<void> storeSchedulesReadOn(String userId, DateTime on) =>
      _keepBlob(_schedulesReadKey(userId), on.toIso8601String(), empty: false);

  /// Whether this device last let the server remind: null where it never did.
  Future<bool?> getRemindersAllowed(String userId) async {
    return switch (await _blob(_allowedKey(userId))) {
      final bool allowed => allowed,
      _ => null,
    };
  }

  Future<void> storeRemindersAllowed(String userId, bool allowed) =>
      _keepBlob(_allowedKey(userId), allowed, empty: false);

  /// What each schedule asked for, as last opened on this device: field names
  /// and the content they came from, by connection. No values.
  Future<Map<String, Map<String, dynamic>>> getOpenedSchedules(String userId) async {
    return switch (await _blob(_openedKey(userId))) {
      final Map map => {
        for (final MapEntry(:key, :value) in map.entries)
          if (value is Map) '$key': value.cast<String, dynamic>(),
      },
      _ => {},
    };
  }

  Future<void> storeOpenedSchedules(String userId, Map<String, Map<String, dynamic>> opened) {
    return _keepBlob(_openedKey(userId), opened, empty: opened.isEmpty);
  }

  Future<Object?> _blob(String key) async {
    final rows = await _db.query(_syncs, columns: ['version'], where: 'table_name = ?', whereArgs: [key]);
    return switch (rows) {
      [{'version': final String body}] => jsonDecode(body),
      _ => null,
    };
  }

  Future<void> _keepBlob(String key, Object? value, {required bool empty}) {
    return switch (empty) {
      true => _db.delete(_syncs, where: 'table_name = ?', whereArgs: [key]),
      false => _db.insert(_syncs, {'table_name': key, 'version': jsonEncode(value)}, conflictAlgorithm: .replace),
    };
  }

  /// Whether this client wants reminders, by connection: the choice itself,
  /// whatever the server was last told.
  Future<Map<String, ({bool on, DateTime at})>> getReminderChoices(String userId) async {
    return switch (await _blob(_choicesKey(userId))) {
      final Map map => {
        for (final MapEntry(:key, :value) in map.entries)
          if (value case {'on': final bool on, 'at': final String at}) '$key': (on: on, at: DateTime.parse(at)),
      },
      _ => {},
    };
  }

  Future<void> storeReminderChoices(String userId, Map<String, ({bool on, DateTime at})> choices) {
    return _keepBlob(_choicesKey(userId), {
      for (final MapEntry(:key, value: (:on, :at)) in choices.entries)
        key: {'on': on, 'at': at.toUtc().toIso8601String()},
    }, empty: choices.isEmpty);
  }

  /// Check-ins filled in here that couldn't be sealed yet, as their owner
  /// wrote them: on this device only, as any health value kept here.
  Future<List<Map<String, dynamic>>> getCheckInDrafts(String userId) async {
    return switch (await _blob(_draftsKey(userId))) {
      final List list => [
        for (final each in list)
          if (each is Map) each.cast<String, dynamic>(),
      ],
      _ => [],
    };
  }

  Future<void> storeCheckInDrafts(String userId, List<Map<String, dynamic>> drafts) {
    return _keepBlob(_draftsKey(userId), drafts, empty: drafts.isEmpty);
  }

  /// The reminder choices made here and not yet on the server, by connection.
  Future<Map<String, ({bool on, DateTime at})>> getOwedReminders(String userId) async {
    final rows = await _db.query(
      _syncs,
      columns: ['version'],
      where: 'table_name = ?',
      whereArgs: [_remindersKey(userId)],
    );
    return switch (rows) {
      [{'version': final String body}] => {
        for (final MapEntry(:key, :value) in (jsonDecode(body) as Map).entries)
          if (value case {'on': final bool on, 'at': final String at}) '$key': (on: on, at: DateTime.parse(at)),
      },
      _ => {},
    };
  }

  Future<void> storeOwedReminders(String userId, Map<String, ({bool on, DateTime at})> owed) {
    return switch (owed.isEmpty) {
      true => _db.delete(_syncs, where: 'table_name = ?', whereArgs: [_remindersKey(userId)]),
      false => _db.insert(_syncs, {
        'table_name': _remindersKey(userId),
        'version': jsonEncode({
          for (final MapEntry(:key, value: (:on, :at)) in owed.entries)
            key: {'on': on, 'at': at.toUtc().toIso8601String()},
        }),
      }, conflictAlgorithm: .replace),
    };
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

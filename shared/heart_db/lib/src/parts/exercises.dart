part of '../../heart_db.dart';

String? _encoded(Map<String, dynamic>? json) {
  return switch (json) {
    Map<String, dynamic> json => jsonEncode(json),
    null => null,
  };
}

// `exercises.pending_edit`: nothing owed, an edit, an edit that renamed, or
// the exercise itself, made with the server out of reach (#917)
const _editPending = 1;
const _renamePending = 2;
const _createPending = 3;
const _createRefused = 4;

/// What an own exercise owes the account (#616, #917).
enum OwedExercise {
  /// An edit, the name as the server last gave it.
  edited,

  /// An edit that renamed it.
  renamed,

  /// The exercise itself: the server has never had it.
  created,

  /// The exercise itself, which the server would not take as it is.
  refused,
}

mixin _Exercises on _LocalDatabase
    implements ExerciseService, ExerciseHistoryService, ExercisesMetricsService, PreviousExerciseService {
  @override
  Future<(DateTime?, Iterable<Exercise>)> getExercises({String? userId}) async {
    return _db.transaction<(DateTime?, Iterable<Exercise>)>(
      (txn) async {
        final rows = await txn.query(
          'exercises',
          // one only learned from what named it is no part of the catalog
          // yet (#776)
          where: '(user_id IS NULL OR user_id = ?) AND learned = 0',
          whereArgs: [userId],
        );

        final exercises = _readable(
          rows,
          (row) {
            final each = row.toCamel();
            switch (each['muscles']) {
              case String s:
                each['muscles'] = jsonDecode(s);
              case null:
                each['muscles'] = {};
            }

            switch (each['movement']) {
              case String s:
                each['movement'] = jsonDecode(s);
              case null:
                each['movement'] = {};
            }

            switch (each['health']) {
              case String s:
                each['health'] = jsonDecode(s);
              case null:
                each['health'] = {};
            }

            if (each['aliases'] case String s) each['aliases'] = jsonDecode(s);

            return Exercise.fromJson(each);
          },
          what: 'exercise',
        );

        final syncRows = await txn.query(
          _syncs,
          where: 'table_name = ?',
          whereArgs: [_exercises],
        );

        if (syncRows case [Map row]) {
          return (DateTime.tryParse(row['synced_at'] ?? ''), exercises);
        }
        return (null, exercises);
      },
    );
  }

  /// What the cached catalog rows are a copy of, as the CDN identifies it —
  /// the manifest `version`, the locale file, that file's ETag. Null until a
  /// library has been stored with one.
  Future<({String version, String locale, String? etag})?> getCatalogStamp() async {
    final rows = await _db.query(
      _syncs,
      columns: ['version', 'locale', 'etag'],
      where: 'table_name = ?',
      whereArgs: [_exercises],
    );

    return switch (rows) {
      [{'version': String version, 'locale': String locale, 'etag': String? etag}] => (
        version: version,
        locale: locale,
        etag: etag,
      ),
      _ => null,
    };
  }

  /// The search glossary stored with the catalog it came in, in its
  /// published form; null until a library carrying one has been stored.
  Future<Map<String, dynamic>?> getSearchGlossary() async {
    final rows = await _db.query(_syncs, columns: ['glossary'], where: 'table_name = ?', whereArgs: [_exercises]);
    return switch (rows) {
      [{'glossary': String json}] => jsonDecode(json) as Map<String, dynamic>,
      _ => null,
    };
  }

  /// [locale], [version] and [etag] together are the catalog stamp — see
  /// [getCatalogStamp]; the interface has no notion of them, so a caller that
  /// stores one user-created exercise passes none and the stamp stays put.
  /// [glossary] travels with a catalog write; a write without one keeps the
  /// glossary already stored.
  @override
  Future<void> storeExercises(
    Iterable<Exercise> exercises, {
    String? userId,
    String? locale,
    String? version,
    String? etag,
    Map<String, dynamic>? glossary,
  }) async {
    return _db.transaction(
      (txn) async {
        final batch = txn.batch();
        for (final each in exercises) {
          final row = await _exerciseRow(txn, each, userId);
          // `name` is in the update set on purpose: it is localized display
          // copy now, and refreshing it in place — same id, new language — is
          // how a locale change lands.
          batch.rawInsert(sql.upsertExercise(row.keys), row.values.toList());
        }

        // The stamp is part of the cache key: localized columns are only as
        // fresh as the locale file they came from, and version + ETag are
        // what the next launch shows the CDN. An upsert rather than REPLACE so
        // a stamp-less write — storing one user-created exercise — bumps the
        // timestamp and leaves the stamp alone. A catalog write replaces the
        // ETag even with null: a stale one would vouch for rows it never
        // described, and the next conditional fetch would 304 against them.
        txn.rawInsert(
          '''
          INSERT INTO $_syncs (table_name, locale, version, etag, glossary) VALUES (?, ?, ?, ?, ?)
          ON CONFLICT(table_name) DO UPDATE SET
            synced_at = (datetime('now') || '+00:00'),
            locale = coalesce(EXCLUDED.locale, locale),
            version = coalesce(EXCLUDED.version, version),
            etag = CASE WHEN EXCLUDED.version IS NULL THEN etag ELSE EXCLUDED.etag END,
            glossary = coalesce(EXCLUDED.glossary, glossary)
          ''',
          [_exercises, locale, version, etag, _encoded(glossary)],
        );

        await batch.commit(noResult: true);
      },
    );
  }

  @override
  Future<void> setExerciseUnit({
    // the exercise's uuid since v11 — the parameter keeps the interface's
    // (stale) name until the next heart_models major
    required String exerciseName,
    required String userId,
    required MeasurementUnit? unit,
  }) {
    return _db.transaction(
      (txn) async {
        final rows = await txn.query(
          _exerciseDetails,
          where: 'exercise_id = ? AND user_id = ?',
          whereArgs: [exerciseName, userId],
        );

        switch (rows) {
          case [Map _]: // exists
            txn.update(
              _exerciseDetails,
              {'unit_system': unit?.name},
              where: 'exercise_id = ? AND user_id = ?',
              whereArgs: [exerciseName, userId],
            );
          default: // new
            txn.insert(
              _exerciseDetails,
              {
                'unit_system': unit?.name,
                'exercise_id': exerciseName,
                'user_id': userId,
              },
              conflictAlgorithm: .replace,
            );
        }
      },
    );
  }

  Future<Map<String, String>> getExerciseNotes(String userId) async {
    final rows = await _db.query(
      _exerciseDetails,
      columns: ['exercise_id', 'note'],
      where: 'user_id = ? AND note IS NOT NULL',
      whereArgs: [userId],
    );
    return {for (final row in rows) row['exercise_id'] as String: row['note'] as String};
  }

  /// Pins [note] on [exerciseId], or takes it off for null. [pending] is an
  /// anonymous session's, whose backup must send it again; [owed] an
  /// account's, whose server could not be told (heart-of-yours#917).
  Future<void> setExerciseNote(
    String exerciseId,
    String userId,
    String? note, {
    bool pending = false,
    bool owed = false,
  }) async {
    await _db.transaction((txn) async {
      if (pending) {
        await txn.delete(
          _upsync,
          where: 'user_id = ? AND resource = ? AND id = ?',
          whereArgs: [userId, 'note', exerciseId],
        );
      }
      final count = await txn.update(
        _exerciseDetails,
        {'note': note, 'note_owed': owed ? 1 : 0},
        where: 'exercise_id = ? AND user_id = ?',
        whereArgs: [exerciseId, userId],
      );
      if (count == 0 && (note != null || owed)) {
        await txn.insert(_exerciseDetails, {
          'exercise_id': exerciseId,
          'user_id': userId,
          'note': note,
          'note_owed': owed ? 1 : 0,
        });
      }
    });
  }

  /// [exerciseId]'s unit owed to the account, or settled (#917).
  Future<void> setExerciseUnitOwed(String exerciseId, String userId, {required bool owed}) {
    return _db.transaction((txn) async {
      final count = await txn.update(
        _exerciseDetails,
        {'unit_owed': owed ? 1 : 0},
        where: 'exercise_id = ? AND user_id = ?',
        whereArgs: [exerciseId, userId],
      );
      if (count == 0 && owed) {
        await txn.insert(_exerciseDetails, {'exercise_id': exerciseId, 'user_id': userId, 'unit_owed': 1});
      }
    });
  }

  /// [userId]'s exercises whose unit the server has yet to have (#917).
  Future<Set<String>> getOwedExerciseUnits(String userId) async {
    final rows = await _db.query(
      _exerciseDetails,
      columns: ['exercise_id'],
      where: 'user_id = ? AND unit_owed = 1',
      whereArgs: [userId],
    );
    return {for (final row in rows) row['exercise_id'] as String};
  }

  /// [userId]'s pins the server has yet to be told of, by exercise: the note,
  /// or null for one taken off.
  Future<Map<String, String?>> getOwedExerciseNotes(String userId) async {
    final rows = await _db.query(
      _exerciseDetails,
      columns: ['exercise_id', 'note'],
      where: 'user_id = ? AND note_owed = 1',
      whereArgs: [userId],
    );
    return {for (final row in rows) row['exercise_id'] as String: row['note'] as String?};
  }

  /// The server has [exerciseId]'s pin as the device does.
  Future<void> settleExerciseNote(String exerciseId, String userId) {
    return _db.update(
      _exerciseDetails,
      {'note_owed': 0},
      where: 'exercise_id = ? AND user_id = ?',
      whereArgs: [exerciseId, userId],
    );
  }

  /// [userId]'s own exercises the account is owed (#616, #917), by id, each
  /// with what it is owed.
  Future<Map<String, OwedExercise>> getPendingExerciseEdits(String userId) async {
    final rows = await _db.query(
      _exercises,
      columns: ['id', 'pending_edit'],
      where: 'user_id = ? AND pending_edit > 0',
      whereArgs: [userId],
    );
    return {
      for (final row in rows)
        row['id'] as String: switch (row['pending_edit']) {
          _renamePending => .renamed,
          _createPending => .created,
          _createRefused => .refused,
          _ => .edited,
        },
    };
  }

  /// [exercise]'s row, written over the one with its id.
  Future<void> _upsertExercise(Transaction txn, Exercise exercise, String userId) async {
    final row = await _exerciseRow(txn, exercise, userId);
    await txn.rawInsert(sql.upsertExercise(row.keys), row.values.toList());
  }

  /// Keeps [exercise], made here, as [userId]'s own and owed to the account
  /// as made (heart-of-yours#917): the row and its mark in one write, so an
  /// app killed between them never holds one it would not send.
  Future<void> storeMadeExercise(Exercise exercise, String userId) {
    return _db.transaction((txn) async {
      await _upsertExercise(txn, exercise.copyWith(isMine: true), userId);
      await txn.rawUpdate(sql.markExerciseMade, [_createPending, exercise.id, userId]);
    });
  }

  /// [storeMadeExercise], for one the user gave a new name: the name it was
  /// numbered from is forgotten in the same write (heart-of-yours#917).
  Future<void> storeRemadeExercise(Exercise exercise, String userId) {
    return _db.transaction((txn) async {
      await _upsertExercise(txn, exercise.copyWith(isMine: true), userId);
      await txn.rawUpdate(sql.markExerciseMade, [_createPending, exercise.id, userId]);
      await txn.rawUpdate(sql.numberExercise, [null, exercise.id, userId]);
    });
  }

  /// Keeps [exercise], numbered by this device, with [base], the name it was
  /// numbered from, in one write (#917).
  Future<void> storeNumberedExercise(Exercise exercise, String userId, String base) {
    return _db.transaction((txn) async {
      await _upsertExercise(txn, exercise.copyWith(isMine: true), userId);
      await txn.rawUpdate(sql.numberExercise, [base, exercise.id, userId]);
    });
  }

  /// The name each of [userId]'s own exercises was numbered from by this
  /// device (#917), the account having one by it already: what a resend
  /// numbers again, never the number itself.
  Future<Map<String, String>> getNumberedExercises(String userId) async {
    final rows = await _db.query(
      _exercises,
      columns: ['id', 'numbered_from'],
      where: 'user_id = ? AND numbered_from IS NOT NULL',
      whereArgs: [userId],
    );
    return {for (final row in rows) row['id'] as String: row['numbered_from'] as String};
  }

  /// [exerciseId] numbered from [base] by this device, or no longer, for null.
  Future<void> setExerciseNumberedFrom(String exerciseId, String userId, String? base) {
    return _db.update(
      _exercises,
      {'numbered_from': base},
      where: 'id = ? AND user_id = ?',
      whereArgs: [exerciseId, userId],
    );
  }

  /// [exerciseIds], own exercises the account no longer has (heart-of-yours
  /// #948), no longer [userId]'s: a move of their history on another device
  /// deleted them there. Each goes out of the library and every picker, with
  /// its marks and its preference row (unit, rest timer, pin), as the
  /// server dropped or moved that row too.
  ///
  /// The row itself stays, `learned` and nobody's, as [_learnExercises]
  /// writes one: what names it (a workout logged here, a template) is never
  /// taken with it. The server has already re-keyed those onto the move's
  /// target, and their own reads bring that over them; a cascade here would
  /// drop sets the server still has, and an owed workout holding them would
  /// send them as gone.
  Future<void> letGoOfOwnExercises(Iterable<String> exerciseIds, String userId) {
    final ids = exerciseIds.toSet().toList();
    if (ids.isEmpty) return Future.value();
    final marks = List.filled(ids.length, '?').join(', ');
    return _db.transaction((txn) async {
      await txn.rawUpdate(
        '''
        UPDATE $_exercises SET own = 0, user_id = NULL, learned = 1, landed = 0, pending_edit = 0, numbered_from = NULL
        WHERE user_id = ? AND id IN ($marks)
        ''',
        [userId, ...ids],
      );
      await txn.rawDelete(
        'DELETE FROM $_exerciseDetails WHERE user_id = ? AND exercise_id IN ($marks)',
        [userId, ...ids],
      );
    });
  }

  /// [userId]'s own exercises the device has seen the account have
  /// (heart-of-yours#948): the only ones [letGoOfOwnExercises] is asked for.
  Future<Set<String>> getLandedExercises(String userId) async {
    final rows = await _db.query(_exercises, columns: ['id'], where: 'user_id = ? AND landed = 1', whereArgs: [userId]);
    return {for (final row in rows) row['id'] as String};
  }

  /// [exerciseIds], seen on the account: on its list, or in a create's
  /// answer (heart-of-yours#948).
  Future<void> setExercisesLanded(Iterable<String> exerciseIds, String userId) {
    final ids = exerciseIds.toSet().toList();
    if (ids.isEmpty) return Future.value();
    final marks = List.filled(ids.length, '?').join(', ');
    return _db.rawUpdate(
      'UPDATE $_exercises SET landed = 1 WHERE user_id = ? AND id IN ($marks)',
      [userId, ...ids],
    );
  }

  /// Marks [userId]'s own exercise as owing the account [owed], or nothing
  /// for null.
  Future<void> setExerciseEditPending(String exerciseId, String userId, OwedExercise? owed) async {
    await _db.update(
      _exercises,
      {
        'pending_edit': switch (owed) {
          null => 0,
          .edited => _editPending,
          .renamed => _renamePending,
          .created => _createPending,
          .refused => _createRefused,
        },
      },
      where: 'id = ? AND user_id = ?',
      whereArgs: [exerciseId, userId],
    );
  }

  @override
  Future<Map<String, MeasurementUnit>> getExerciseUnits(String userId) async {
    final rows = await _db.query(
      _exerciseDetails,
      columns: ['exercise_id', 'unit_system'],
      where: 'user_id = ? AND unit_system IS NOT NULL',
      whereArgs: [userId],
    );

    return Map.fromEntries(
      _readable(
        rows,
        (row) {
          return MapEntry(
            row['exercise_id'] as String,
            MeasurementUnit.fromString(row['unit_system'] as String),
          );
        },
        what: 'unit preference',
      ),
    );
  }

  @override
  /// [exercise]'s sessions, newest first by start (#966); [pageSize], the
  /// latest that many. No caller pages by [anchor] yet, and it is not read.
  Future<Iterable<ExerciseAct>> getExerciseHistory(
    String userId,
    Exercise exercise, {
    int? pageSize,
    String? anchor,
  }) async {
    final rows = await _db.rawQuery(sql.getExerciseHistory, [exercise.id, userId, exercise.id, userId, pageSize ?? -1]);
    // by workout, in the rows' order: newest first
    final grouped = rows.fold<Map<String, List<Map<String, dynamic>>>>({}, (acc, row) {
      // the set reads its type under the stored name, which toCamel renames
      final converted = {...row.toCamel(), 'set_type': row['set_type']};
      acc.putIfAbsent(converted['workoutId'].toString(), () => []).add(converted);
      return acc;
    });
    return _readable(
      grouped.values,
      (group) => _StartedAct(ExerciseAct.fromRows(exercise, group), _startOf(group.first)),
      what: 'exercise history',
    );
  }

  @override
  Future<Map?> getRecord(String userId, Exercise exercise) {
    return _db
        .rawQuery(_counted(sql.recordSets), [userId, exercise.id])
        .then(
          (rows) => _foldRecords(exercise.category, rows),
        );
  }

  /// [getRecord] as it stood when [workoutId] was done: that workout and
  /// every earlier one, so a record day stays one after a later session
  /// beats it. Null when the exercise had not been performed by then.
  Future<Map?> getRecordAsOf(String userId, Exercise exercise, String workoutId) {
    return _db
        .rawQuery(_counted(sql.recordSetsAsOf), [userId, exercise.id, workoutId, workoutId])
        .then((rows) => _foldRecords(exercise.category, rows));
  }

  /// [getRecord] without [workoutId]'s sets: the records a workout in
  /// progress has to beat (#160). Null when nothing else holds the exercise.
  Future<Map?> getRecordWithout(String userId, Exercise exercise, String workoutId) {
    return _db
        .rawQuery(_counted(sql.recordSetsWithout), [userId, exercise.id, workoutId])
        .then((rows) => _foldRecords(exercise.category, rows));
  }

  /// [getRecord] over the workouts started at [since] or later: the bests of
  /// a year, read beside the all-time ones (#550). Null when the exercise has
  /// not been performed since.
  Future<Map?> getRecordSince(String userId, Exercise exercise, DateTime since) async {
    final rows = await _db.rawQuery(
      _counted(sql.recordSetsSince),
      [userId, exercise.id, since.toUtc().toIso8601String()],
    );
    return _foldRecords(exercise.category, rows);
  }

  @override
  Future<Map<ExerciseId, List<Map<String, dynamic>>>> getPreviousSets(
    String userId,
  ) {
    return _db.rawQuery(sql.getPreviousExercises, [userId]).then(_previousByExercise);
  }

  /// How many finished workouts each exercise was done in, working sets only;
  /// an exercise never done is absent.
  Future<Map<ExerciseId, int>> getSessionCounts(String userId) async {
    final rows = await _db.rawQuery(_counted(sql.sessionsPerExercise), [userId]);
    return {
      for (final row in rows) row['exercise_id'] as String: row['sessions'] as int,
    };
  }

  /// [getPreviousSets] as of [before]: each exercise's last finished session
  /// that started earlier — "last time" from a past workout's point of view.
  Future<Map<ExerciseId, List<Map<String, dynamic>>>> getPreviousSetsBefore(String userId, DateTime before) {
    return _db
        .rawQuery(sql.getPreviousExercisesBefore, [userId, before.toUtc().toIso8601String()])
        .then(_previousByExercise);
  }

  /// [getPreviousSets] within one template (#172): each exercise's sets from
  /// the last finished workout started from [templateId], and, with [before],
  /// one that started earlier than it.
  Future<Map<ExerciseId, List<Map<String, dynamic>>>> getPreviousSetsInTemplate(
    String userId,
    String templateId, {
    DateTime? before,
  }) {
    final (query, arguments) = switch (before) {
      DateTime before => (
        sql.getPreviousExercisesInTemplateBefore,
        [userId, templateId, before.toUtc().toIso8601String()],
      ),
      null => (sql.getPreviousExercisesInTemplate, [userId, templateId]),
    };
    return _db.rawQuery(query, arguments).then(_previousByExercise);
  }

  static Map<ExerciseId, List<Map<String, dynamic>>> _previousByExercise(List<Map<String, Object?>> rows) {
    return Map.fromEntries(
      rows.map(
        (row) => MapEntry(
          row['exerciseId'] as String,
          List.castFrom<dynamic, Map<String, dynamic>>(jsonDecode(row['sets'] as String) as List),
        ),
      ),
    );
  }

  @override
  Future<List<(num, DateTime)>> getRepsHistory(
    String userId,
    Exercise exercise, {
    int? limit,
  }) {
    return _getMetric(userId, exercise, sql.getRepsHistory, limit: limit);
  }

  @override
  Future<List<(num, DateTime)>> getDistanceHistory(
    String userId,
    Exercise exercise, {
    int? limit,
  }) {
    return _getMetric(userId, exercise, sql.getDistanceHistory, limit: limit);
  }

  @override
  Future<List<(num, DateTime)>> getDurationHistory(
    String userId,
    Exercise exercise, {
    int? limit,
  }) {
    return _getMetric(userId, exercise, sql.getDurationHistory, limit: limit);
  }

  @override
  Future<List<(num, DateTime)>> getWeightHistory(
    String userId,
    Exercise exercise, {
    int? limit,
  }) {
    return _getMetric(userId, exercise, sql.getWeightHistory, limit: limit);
  }

  Future<List<(num, DateTime)>> _getMetric(
    String userId,
    Exercise exercise,
    String query, {
    int? limit,
  }) {
    return _db.rawQuery(_counted(query), [userId, exercise.id, limit ?? 30]).then(
      (rows) {
        return rows.map(
          (row) {
            return switch (row) {
              {'value': num value, 'when': String id} => (
                value,
                DateTime.parse(id),
              ),
              _ => throw ArgumentError('_getMetric: $row'),
            };
          },
        ).toList();
      },
    );
  }

  @override
  Future<List<(num, DateTime)>?> getExerciseMetics(
    String userId,
    ChartPreferenceType type,
    String exerciseName, {
    int limit = 8,
  }) {
    final query = switch (type) {
      .maxConsecutiveReps => metrics.getMaxConsecutiveRepsHistory,
      .topSetWeight => metrics.getTopSetWeightHistory,
      .estimatedOneRepMax => metrics.getEstimatedOneRepMaxHistory,
      .totalVolume => metrics.getTotalVolumeHistory,
      .averageWorkingWeight => metrics.getAverageWorkingWeightHistory,
      .assistanceWeight => metrics.getAssistanceWeightHistory,
      .totalReps => metrics.getTotalRepsHistory,
      .cardioDistance => metrics.getCardioDistanceHistory,
      .cardioDuration => metrics.getCardioDurationHistory,
      .averagePace => metrics.getAveragePaceHistory,
      .totalTimeUnderTension => metrics.getTotalTimeUnderTensionHistory,
    };

    return _db.rawQuery(_counted(query), [userId, exerciseName, limit]).then(
      (rows) {
        return rows.map(
          (row) {
            return switch (row) {
              {'value': num value, 'when': String id} => (
                value,
                DateTime.parse(id),
              ),
              _ => throw ArgumentError('getExerciseMetics: $row'),
            };
          },
        ).toList();
      },
    );
  }
}

/// Folds the [sql.recordSets] rows — one per completed set, oldest workout
/// first — into the map [ExerciseService.getRecord] hands the app. Null when
/// the exercise has never been performed.
///
/// The fold itself is heart_models' [PersonalRecords.toPersonalRecords] (#291),
/// the one definition of a record that `/me/records` and MCP compute too, so
/// the app shows what an assistant reports.
///
/// A drop holds no record (#614): the records are folded from the other sets,
/// while what adds up a lifetime (the totals, the sessions, the first time)
/// is folded from every set, drops included.
Map? _foldRecords(Category category, List<Map<String, dynamic>> rows) {
  final all = _readable(rows, RecordSet.fromRow, what: 'record set').toPersonalRecords(category);
  if (all == null || !rows.any((row) => row['is_drop'] == 1)) return all;
  final undropped = rows.where((row) => row['is_drop'] != 1).toList();
  return {
    ...?_readable(undropped, RecordSet.fromRow, what: 'record set').toPersonalRecords(category),
    for (final key in _lifetime)
      if (all[key] case final Object value) key: value,
  };
}

/// What [_foldRecords] reads over every set: what a lifetime adds up to.
const _lifetime = ['totalVolume', 'totalReps', 'totalDuration', 'totalDistance', 'sessions', 'firstAt'];

/// Exercise rows, for every part that writes one: the catalog's own store and
/// the stores of what names an exercise.
extension _ExerciseRows on _LocalDatabase {
  /// The row [each] is stored as, for the account [userId].
  Future<Map<String, Object?>> _exerciseRow(DatabaseExecutor txn, Exercise each, String? userId) async {
    var row = <String, Object?>{
      for (final MapEntry(:key, :value) in each.toMap().entries) key.toSnake(): value,
    };
    // unconditional for the same reason as the blobs below — and it has
    // to clear as well as set: an exercise promoted from someone's
    // custom into the shared catalog must shed its old owner on the
    // conflict-update, or the row lands on own = 0 with a stale
    // user_id and trips CHECK (own = 1 OR user_id IS NULL).
    row['user_id'] = switch (each.isMine) {
      true => userId,
      false => null,
    };
    row['muscles'] = jsonEncode(each.muscles.toMap());
    // both blobs are omitted by `toMap()` when empty, so set them
    // unconditionally — the row is built generically from its keys, and a
    // missing one would leave the column untouched on conflict-update.
    row['movement'] = jsonEncode(each.movement.toMap());
    row['health'] = jsonEncode(each.health.toMap());
    // unconditional for a sharper reason than the blobs: `toMap()` omits
    // the key when null, and null is a meaning, not an absence — a row
    // demoted from reviewed copy to machine copy (or to none, when it
    // goes library → custom) must not keep a stale flag on the
    // conflict-update.
    row['validated'] = switch (each.validated) {
      true => 1,
      false => 0,
      null => null,
    };
    // same trap for the slug: absent on a custom, and a row promoted
    // into someone's customs must shed it rather than keep a stale one
    row['key'] = each.key;
    // and for instructions, which an own exercise's edit can clear
    // (#621): absent, the conflict-update kept the old text
    row['instructions'] = each.instructions;
    // a list is no column value, and an empty one must clear the old
    row['aliases'] = each.aliases.isNotEmpty ? jsonEncode([...each.aliases]) : null;
    // the unit preference is per-user (exercise_details), not a column on
    // the shared catalog row — see setExerciseUnit / getExerciseUnits.
    row.remove('unit_system');
    // a read of the catalog or of the account's own is the exercise itself:
    // on the conflict-update it takes over a row that was only learned (#776)
    row['learned'] = 0;

    // The row is built from every key the model emits, so a field added
    // in heart_models arrives here with no column behind it — see
    // [_fitToSchema]. This is the write that made that fatal.
    return _fitToSchema(txn, _exercises, row);
  }

  /// Stores the exercises [named] by something from the server that this
  /// store holds no row for, as the little the payload says of them.
  ///
  /// A workout's or a template's exercise row points at its exercise, and the
  /// database refuses one that points at nothing: the whole write fails, and
  /// with it every other workout of the page (#776). The device can be behind
  /// the server here in ordinary ways. An own exercise made on another device,
  /// or copied in from a coach's with a program or a logged session, is read
  /// only when the app starts, while history and programs are read again on
  /// every return to it.
  ///
  /// The payload gives a name, a category and a target, and not whose the
  /// exercise is. So the row is marked `learned` and belongs to nobody: it
  /// lets the workout be stored and read back with its exercise named, and
  /// [getExercises] leaves it out, so it is in no library and no picker, and
  /// still counts as one the device has no copy of. The catalog's read, or
  /// the account's own, is what makes it an exercise, over this row.
  ///
  /// Only what is missing is written, never over a row already held.
  Future<void> _learnExercises(DatabaseExecutor txn, Iterable<Exercise> named) async {
    final byId = {for (final each in named) each.id: each};
    if (byId.isEmpty) return;

    // one statement: a page names tens of exercises, and all the exercises
    // there are stay far under SQLite's limit on a statement's variables
    final rows = await txn.rawQuery(sql.heldExercises(byId.length), [...byId.keys]);
    final held = {for (final row in rows) row['id']};

    for (final MapEntry(key: id, value: exercise) in byId.entries) {
      if (held.contains(id)) continue;
      final row = await _exerciseRow(txn, exercise, null);
      await txn.insert(
        _exercises,
        // nobody's until a read says whose: `own` with no owner is refused
        {...row, 'own': 0, 'user_id': null, 'learned': 1},
        conflictAlgorithm: .ignore,
      );
    }
  }
}

/// A session's workout start, as the history query reads it (#966).
DateTime? _startOf(Map<String, dynamic> row) {
  return switch (row['workoutStart']) {
    String start => DateTime.tryParse(start),
    _ => null,
  };
}

/// [_act] dated, and so ordered, by its workout's start (#966), falling back
/// to what it read itself. `ExerciseAct.fromRows` reads the moment off the
/// exercise entry's id, which is when the entry was made: a workout moved in
/// History, or logged after the fact, was done at another time.
class _StartedAct with Iterable<ExerciseSet> implements ExerciseAct {
  final ExerciseAct _act;
  final DateTime? _start;

  new(this._act, this._start);

  @override
  DateTime? get start => _start ?? _act.start;

  @override
  String? get workoutName => _act.workoutName;

  @override
  String get workoutId => _act.workoutId;

  @override
  Iterator<ExerciseSet> get iterator => _act.iterator;

  @override
  int compareTo(ExerciseAct other) {
    return switch ((start, other.start)) {
      (DateTime one, DateTime two) => two.compareTo(one),
      _ => 0,
    };
  }

  @override
  String toString() => '$workoutName on $start, $length sets';
}

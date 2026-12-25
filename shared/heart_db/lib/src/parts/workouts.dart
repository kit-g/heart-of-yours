part of '../../heart_db.dart';

mixin _Workouts on _LocalDatabase implements GalleryService, WorkoutService {
  static String? _encodeImages(Iterable<WorkoutImage>? images) {
    if (images == null) return null;
    return jsonEncode(images.map((each) => each.toRow()).toList());
  }

  /// A workout's closed pauses as stored: JSON, null for none, as on every row
  /// from before pauses existed (#134).
  static String? _encodePauses(List<WorkoutPause> pauses) {
    if (pauses.isEmpty) return null;
    return jsonEncode(pauses.map((pause) => pause.toMap()).toList());
  }

  /// [set]'s row. `toRow` predates set types, RPE, the tick's time, targets
  /// and sides, and leaves them out, so every write of a set goes through
  /// here to keep them (#151, #134, #173, #624).
  ///
  /// [kept] is the target the mirror already holds for it, written when [set]
  /// says nothing about one — a server copy, which carries none.
  static Map<String, Object?> _setRow(ExerciseSet set, {String? kept}) {
    return {
      ...set.toRow(),
      'set_type': _setType(set),
      'rpe': set.rpe,
      'completed_at': set.completedAt?.toIso8601String(),
      'target': switch (_speaksTarget(set)) {
        true => _encodeTarget(set),
        false => kept,
      },
      'sides': _sides(set),
    };
  }

  /// Both sides have no word, as on the server and in every row from before
  /// sides existed: one shape for "both", not two. The word the set carries,
  /// not its parsed sides: a word a newer build added reads here as both, and
  /// storing that would rewrite it as both on the next save (#624).
  static String? _sides(ExerciseSet set) {
    return switch (set.sidesValue) {
      final word when word == SetSides.both.value => null,
      final word => word,
    };
  }

  /// Whether [set] says anything about its target, a cleared one included:
  /// heart_models writes the key only then.
  static bool _speaksTarget(ExerciseSet set) => set.toMap().containsKey('target');

  /// [set]'s target as stored: JSON, null for none (#173). What a newer build
  /// wrote and this one can't read is in `toMap` too, so it is kept.
  static String? _encodeTarget(ExerciseSet set) {
    return switch (set.target) {
      final SetTarget target => jsonEncode(target.toMap()),
      null => null,
    };
  }

  /// A plain set has no type, as on the server and in every row from before
  /// types existed: one shape for "normal", not two. The word the set carries,
  /// not its parsed type: a type a newer build added reads here as normal, and
  /// storing that would rewrite it as normal on the next save (#277).
  static String? _setType(ExerciseSet set) {
    return switch (set.setTypeValue) {
      final word when word == SetType.normal.value => null,
      final word => word,
    };
  }

  /// The keys of a template exercise's plan (heart-api#230, #232, #234): rest,
  /// superset, an open slot's pattern, a rep total.
  static const _planKeys = ['rest', 'superset', 'pattern', 'totalReps'];

  /// What [exercise] plans beyond its sets, as stored: JSON of the keys it
  /// speaks about, a null among them included, so the read gives heart_models
  /// back exactly what it had to send; null when it speaks about none (#346).
  ///
  /// [noted] keeps the exercise's note there too: a template's exercise has no
  /// column of its own for one, and a note left out of the mirror was gone at
  /// the next read of it, and could not be told from a note never written
  /// (#448). A workout's exercise keeps its note in its own column.
  static String? _encodePlan(WorkoutExercise exercise, {bool noted = false}) {
    final map = exercise.toMap();
    final plan = {
      for (final key in _planKeys)
        if (map.containsKey(key)) key: map[key],
      if (noted) 'note': ?map['note'],
    };
    if (plan.isEmpty) return null;
    return jsonEncode(plan);
  }

  /// What this build could not read, as stored: JSON, null for nothing (#277).
  static String? _encodeUnread(List<Map> unread) {
    if (unread.isEmpty) return null;
    return jsonEncode(unread);
  }

  /// Whether [workout] carries its own detail — at least one set somewhere.
  ///
  /// A finished workout cannot legitimately be empty: finishing requires a
  /// completed set, and the client never sends a set-less exercise. So a
  /// server copy with no sets at all is a *shallow* one — a list page, a PATCH
  /// echo, a shape the parser could not fully read — and says nothing about
  /// the exercises the mirror already holds for it.
  ///
  /// What this build could not read counts: a workout whose exercises are all
  /// of a kind a newer build added iterates as empty, and is still whole.
  static bool _carriesDetail(Workout workout) {
    return workout.unread.isNotEmpty || workout.any((exercise) => exercise.isNotEmpty || exercise.unread.isNotEmpty);
  }

  /// Writes [workout] into the mirror, updating the row in place.
  ///
  /// The row used to be written with `INSERT OR REPLACE`, whose implicit
  /// delete cascaded the workout's exercises and sets away. That silently
  /// stripped every workout re-stored without its exercises
  /// (heart-of-yours#85) — history, charts and records went empty, and the
  /// Done screen crowned new "records" against nothing.
  ///
  /// [replaceExercises] says the payload is authoritative for the children:
  /// what it lists is the whole of them, so anything the mirror had beyond it
  /// (an exercise dropped by an edit, a set left unfinished) is removed. When
  /// false, the children are left exactly as they are.
  static void _storeWorkout(
    Batch batch,
    Workout workout,
    String userId, {
    required bool synced,
    required bool replaceExercises,
    Map<String, String> keptTargets = const {},
  }) {
    final Workout(
      id: workoutId,
      :start,
      :name,
      :end,
      :images,
      :note,
      :pauses,
      :templateId,
      :programId,
      :loggedBy,
      :loggedByName,
    ) = workout;
    // every column, nulls included, so the row ends up exactly as REPLACE
    // used to leave it — only without the delete underneath
    batch.rawInsert(sql.upsertWorkout, [
      workoutId,
      start.toIso8601String(),
      userId,
      name,
      end?.toIso8601String(),
      _encodeImages(images?.values),
      synced ? 1 : 0,
      note,
      _encodePauses(pauses),
      templateId,
      programId,
      // only a payload authoritative for the children speaks for what it
      // could not read; a shallow one leaves the stored list alone
      replaceExercises ? _encodeUnread(workout.unread) : null,
      loggedBy,
      loggedByName,
      replaceExercises ? 1 : 0,
      replaceExercises ? 1 : 0,
      replaceExercises ? 1 : 0,
    ]);

    if (!replaceExercises) return;

    // the one cascade that is meant: the payload's exercises are the whole
    // set, so what the mirror had goes, sets included
    batch.delete(_workoutExercises, where: 'workout_id = ?', whereArgs: [workoutId]);

    for (final each in workout.indexed) {
      var (order, exercise) = each;
      final exerciseRow = {
        'workout_id': workoutId,
        'exercise_id': exercise.exercise.id,
        'note': ?exercise.note,
        'exercise_order': order,
        'id': exercise.id,
        'unread': _encodeUnread(exercise.unread),
        'plan': _encodePlan(exercise),
      };

      batch.insert(_workoutExercises, exerciseRow, conflictAlgorithm: .replace);

      for (final set in exercise) {
        final setRow = {
          'exercise_id': exercise.id,
          ..._setRow(set, kept: keptTargets[set.id]),
        };

        batch.insert(_sets, setRow, conflictAlgorithm: .replace);
      }
    }
  }

  @override
  Future<void> updateWorkout({
    required String workoutId,
    String? name,
    Iterable<WorkoutImage>? images,
  }) {
    final row = {'name': name, 'images': _encodeImages(images)};
    assert(row.isNotEmpty, 'Provide at least one attribute');
    return _db.update(_workouts, row, where: 'id = ?', whereArgs: [workoutId]);
  }

  @override
  Future<void> startWorkout(Workout workout, String userId) {
    return _db.transaction(
      (txn) async {
        final batch = txn.batch();
        // local write only — not yet confirmed on the server
        _storeWorkout(batch, workout, userId, synced: false, replaceExercises: true);
        await batch.commit(noResult: true);
      },
    );
  }

  /// The program bases and advances the workout moved go with it, as on the
  /// server: their cause is gone (#346).
  @override
  Future<void> deleteWorkout(String workoutId) {
    return _db.transaction(
      (txn) async {
        await txn.delete(_programBases, where: 'workout_id = ?', whereArgs: [workoutId]);
        // and a ladder's advance it caused (heart-api#231)
        await txn.delete(_programActions, where: 'workout_id = ?', whereArgs: [workoutId]);
        await txn.delete(_workouts, where: 'id = ?', whereArgs: [workoutId]);
      },
    );
  }

  @override
  Future<void> finishWorkout(Workout workout, String userId) {
    return _db.transaction(
      (txn) async {
        final batch = txn.batch();

        // local write only — not yet confirmed on the server. The in-memory
        // workout is the truth here: an exercise `removeEmptySets` dropped
        // must go from the mirror too.
        _storeWorkout(batch, workout, userId, synced: false, replaceExercises: true);
        // finished, it is paused no longer: the pause it was in is closed
        // among its pauses
        batch.update(_workouts, {'paused_at': null}, where: 'id = ?', whereArgs: [workout.id]);

        await batch.commit(noResult: true);

        // we'll remove all the exercises that are not marked as finished
        await txn.rawDelete(sql.removeUnfinished, [workout.id]);
      },
    );
  }

  /// An edit of a finished workout, the device's truth until the server has
  /// it (#916): the row unsynced, as a finish writes it, but every set kept
  /// as it stands, unticked ones too, which a finish drops.
  Future<void> storeWorkoutEdit(Workout workout, String userId) {
    return _db.transaction((txn) async {
      final batch = txn.batch();
      _storeWorkout(batch, workout, userId, synced: false, replaceExercises: true);
      await batch.commit(noResult: true);
    });
  }

  @override
  Future<void> startExercise(String workoutId, WorkoutExercise exercise) {
    return _db.transaction<void>(
      (txn) async {
        final row = {
          'workout_id': workoutId,
          'exercise_id': exercise.exercise.id,
          'note': ?exercise.note,
          'id': exercise.id,
          'plan': ?_encodePlan(exercise),
          // a freshly started exercise lands at the end of the workout
          'exercise_order': await _nextExerciseOrder(txn, workoutId),
        };

        await txn.insert(_workoutExercises, row);

        final batch = txn.batch();

        for (final each in exercise) {
          final row = {
            'exercise_id': exercise.id,
            'id': each.id,
            'completed': each.isCompleted ? 1 : 0,
            // a template's warm-ups start as warm-ups
            'set_type': _setType(each),
          };

          batch.insert(_sets, row);
        }

        await batch.commit(noResult: true);
      },
    );
  }

  Future<void> setWorkoutExerciseNote(String id, String? note) async {
    await _db.update(_workoutExercises, {'note': note}, where: 'id = ?', whereArgs: [id]);
  }

  /// What [exercise] plans beyond its sets, as it now stands: a superset it
  /// joined or left mid-workout (#159).
  Future<void> setWorkoutExercisePlan(WorkoutExercise exercise) async {
    await _db.update(_workoutExercises, {'plan': _encodePlan(exercise)}, where: 'id = ?', whereArgs: [exercise.id]);
  }

  /// The note on the whole session (#235), apart from [updateWorkout], which
  /// writes every column it names and would clear this one on a rename.
  Future<void> setWorkoutNote(String workoutId, String? note) async {
    await _db.update(_workouts, {'note': note}, where: 'id = ?', whereArgs: [workoutId]);
  }

  /// The active workout's pauses (#134): the closed ones, and the one open now,
  /// or null while it runs. Apart from [_storeWorkout], which leaves the open
  /// one alone: it is this device's, and no copy from the server knows it.
  Future<void> setWorkoutPauses(String workoutId, List<WorkoutPause> pauses, DateTime? pausedAt) async {
    await _db.update(
      _workouts,
      {'pauses': _encodePauses(pauses), 'paused_at': pausedAt?.toIso8601String()},
      where: 'id = ?',
      whereArgs: [workoutId],
    );
  }

  /// When [workoutId] was paused, if it still is: what a cold start comes back
  /// to.
  Future<DateTime?> getPausedAt(String workoutId) async {
    final rows = await _db.query(_workouts, columns: ['paused_at'], where: 'id = ?', whereArgs: [workoutId]);
    return switch (rows) {
      [{'paused_at': String at}] => DateTime.tryParse(at),
      _ => null,
    };
  }

  Future<int> _nextExerciseOrder(DatabaseExecutor txn, String workoutId) async {
    final rows = await txn.rawQuery(
      'SELECT COALESCE(MAX(exercise_order), -1) + 1 AS next FROM $_workoutExercises WHERE workout_id = ?',
      [workoutId],
    );
    return switch (rows) {
      [{'next': int next}] => next,
      _ => 0,
    };
  }

  @override
  Future<void> saveExerciseOrder(Iterable<String> orderedIds, String workoutId) {
    return _db.transaction(
      (txn) async {
        final batch = txn.batch();
        for (final (index, id) in orderedIds.indexed) {
          batch.update(
            _workoutExercises,
            {'exercise_order': index},
            where: 'id = ? AND workout_id = ?',
            whereArgs: [id, workoutId],
          );
        }
        await batch.commit(noResult: true);
      },
    );
  }

  @override
  Future<void> addSet(WorkoutExercise exercise, ExerciseSet set) {
    final row = {
      'exercise_id': exercise.id,
      ..._setRow(set),
    };
    return _db.insert(_sets, row);
  }

  @override
  Future<void> removeSet(ExerciseSet set) {
    return _db.delete(_sets, where: 'id = ?', whereArgs: [set.id]);
  }

  @override
  Future<void> removeExercise(WorkoutExercise exercise) {
    return _db.delete(
      _workoutExercises,
      where: 'id = ?',
      whereArgs: [exercise.id],
    );
  }

  @override
  Future<void> storeMeasurements(ExerciseSet set) {
    return _db.update(_sets, _setRow(set), where: 'id = ?', whereArgs: [set.id]);
  }

  Future<void> _markSet(ExerciseSet set, bool status) {
    final row = {'completed': status ? 1 : 0, 'completed_at': set.completedAt?.toIso8601String()};
    return _db.update(_sets, row, where: 'id = ?', whereArgs: [set.id]);
  }

  @override
  Future<void> markSetAsComplete(ExerciseSet set) {
    return _markSet(set, true);
  }

  @override
  Future<void> markSetAsIncomplete(ExerciseSet set) {
    return _markSet(set, false);
  }

  @override
  Future<Workout?> getActiveWorkout(String? userId) async {
    final rows = await _db.rawQuery(sql.activeWorkout, [userId]);
    return switch (rows) {
      [Map row] => _readOne(() => Workout.fromJson(row.toWorkout()), what: 'active workout'),
      _ => null,
    };
  }

  @override
  Future<Workout?> getWorkout(String? userId, String workoutId) {
    return _db.rawQuery(sql.getWorkout, [workoutId, userId]).then<Workout?>(
      (rows) {
        return switch (rows) {
          [Map row] => _readOne(() => Workout.fromJson(row.toWorkout()), what: 'workout'),
          _ => null,
        };
      },
    );
  }

  @override
  Future<void> storeWorkoutHistory(Iterable<Workout> history, String userId) {
    return _db.transaction(
      (txn) async {
        // history comes from the server (or a just-confirmed save). A copy
        // with detail replaces the mirror's; a shallow one only touches the
        // row, leaving whatever exercises the mirror already holds.
        final shallow = {
          for (final each in history)
            if (!_carriesDetail(each)) each.id,
        };
        if (shallow.isNotEmpty) await _reportShallow(txn, shallow);

        // the server keeps no target on a workout's sets, so its copy would
        // wipe the ones a program session wrote; read them first, only for
        // workouts with a set that says nothing about its target
        final kept = <String, String>{};
        for (final each in history) {
          if (shallow.contains(each.id)) continue;
          if (!each.any((exercise) => exercise.any((set) => !_speaksTarget(set)))) continue;
          for (final row in await txn.rawQuery(sql.setTargetsOfWorkout, [each.id])) {
            if ((row['id'], row['target']) case (final String id, final String target)) kept[id] = target;
          }
        }

        // an exercise the server knows and this store does not yet (#776)
        await _learnExercises(txn, history.expand((each) => each.map((exercise) => exercise.exercise)));

        final batch = txn.batch();

        for (final each in history) {
          _storeWorkout(
            batch,
            each,
            userId,
            synced: true,
            replaceExercises: !shallow.contains(each.id),
            keptTargets: kept,
          );
        }

        await batch.commit();
      },
    );
  }

  /// Names each of the [shallow] workouts — arrived without detail — that the
  /// mirror holds some for: the exact write that used to strip it.
  ///
  /// Diagnostic only: the write above already keeps the mirror's copy. This is
  /// how the payloads that arrive shallow get pinned down, per
  /// heart-of-yours#85, so the contract can be settled with the server.
  Future<void> _reportShallow(DatabaseExecutor txn, Set<String> shallow) async {
    // release builds log nothing, so they should not pay for the query either
    if (!_logger.isLoggable(Level.WARNING)) return;

    final rows = await txn.rawQuery(
      '''
      SELECT workout_id, count(*) AS exercises
      FROM $_workoutExercises
      WHERE workout_id IN (${List.filled(shallow.length, '?').join(', ')})
      GROUP BY workout_id
      ''',
      shallow.toList(),
    );

    for (final row in rows) {
      _logger.warning(
        'Workout ${row['workout_id']} arrived without exercises; '
        'the mirror keeps the ${row['exercises']} it has (heart-of-yours#85)',
      );
    }
  }

  @override
  Future<Iterable<Workout>?> getWorkoutHistory(String userId) async {
    final rows = await _db.rawQuery(sql.history, [userId]);
    return _readable(rows, (each) => Workout.fromJson(each.toWorkout()), what: 'workout');
  }

  @override
  Future<ProgressGalleryResponse> getWorkoutGallery({
    String? cursor,
    String? userId,
  }) async {
    final rows = await _db.query(
      _workouts,
      columns: ['images'],
      where: 'images IS NOT NULL AND user_id = ?',
      whereArgs: [?userId],
    );
    return ProgressGalleryResponse(
      images: rows
          .map(
            (row) {
              return switch (row['images']) {
                String j => _readOne(() => jsonDecode(j) as List, what: 'workout images') ?? const [],
                _ => const [],
              };
            },
          )
          .expand((images) => _readable(images, (each) => WorkoutImage.fromJson(each), what: 'workout image'))
          .toList(),
    );
  }
}

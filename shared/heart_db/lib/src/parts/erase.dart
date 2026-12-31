part of '../../heart_db.dart';

/// "Erase my data": everything the store holds under one uid, gone.
///
/// An anonymous session has no account to delete and nothing on a server, so
/// the device store is the whole of what the user holds — and the one place
/// it can be wiped from. Rows keyed to another uid, and the shared catalog
/// (`user_id IS NULL`), are not touched: a phone that signs an account in and
/// out again keeps that account's mirror.
mixin _Erase on _LocalDatabase {
  /// Deletes every row under [userId], in one transaction.
  ///
  /// Children go before parents on purpose. The schema cascades `workouts →
  /// workout_exercises → sets` and `templates → template_exercises`, but only
  /// while `PRAGMA foreign_keys` is on — a per-connection setting [init] asks
  /// for and nothing else guarantees. A wipe that leaves orphaned sets behind
  /// on a connection without it would be silent, so the cascade is spelled
  /// out instead of relied on.
  ///
  /// The health backfill markers live in `syncs` under a key carrying the uid
  /// (see [_Health]), so they are cleared here too: a fresh uid re-reads the
  /// device store from scratch, as a first launch does.
  Future<void> eraseUser(String userId) {
    return _db.transaction(
      (txn) async {
        final batch = txn.batch();
        batch.rawDelete(
          '''
          DELETE FROM $_sets
          WHERE exercise_id IN (
            SELECT we.id FROM $_workoutExercises we
            JOIN $_workouts w ON w.id = we.workout_id
            WHERE w.user_id = ?
          )
          ''',
          [userId],
        );
        batch.rawDelete(
          'DELETE FROM $_workoutExercises WHERE workout_id IN (SELECT id FROM $_workouts WHERE user_id = ?)',
          [userId],
        );
        batch.delete(_workoutPlans, where: 'user_id = ?', whereArgs: [userId]);
        batch.delete(_workouts, where: 'user_id = ?', whereArgs: [userId]);
        batch.rawDelete(
          'DELETE FROM $_templatesExercises WHERE template_id IN (SELECT id FROM $_templates WHERE user_id = ?)',
          [userId],
        );
        batch.delete(_templates, where: 'user_id = ?', whereArgs: [userId]);
        for (final table in [_programBases, _programActions]) {
          batch.rawDelete(
            'DELETE FROM $table WHERE program_id IN (SELECT id FROM $_programs WHERE user_id = ?)',
            [userId],
          );
        }
        batch.delete(_programs, where: 'user_id = ?', whereArgs: [userId]);
        batch.delete(_programsOwed, where: 'user_id = ?', whereArgs: [userId]);
        batch.delete(_dayPlans, where: 'user_id = ?', whereArgs: [userId]);
        batch.delete(_skips, where: 'user_id = ?', whereArgs: [userId]);
        batch.delete(_skipSnapshots, where: 'user_id = ?', whereArgs: [userId]);
        batch.delete(_anomalies, where: 'user_id = ?', whereArgs: [userId]);
        batch.delete(_threads, where: 'user_id = ?', whereArgs: [userId]);
        batch.delete(_threadItems, where: 'user_id = ?', whereArgs: [userId]);
        batch.delete(_coachNotes, where: 'user_id = ?', whereArgs: [userId]);
        batch.delete(_sealedEntries, where: 'user_id = ?', whereArgs: [userId]);
        batch.delete(_checkInSchedules, where: 'user_id = ?', whereArgs: [userId]);
        batch.delete(_checkIns, where: 'user_id = ?', whereArgs: [userId]);
        // by its prefix, as written: an id's own _ or % is no wildcard
        batch.delete(
          _syncs,
          where: 'substr(table_name, 1, length(?)) = ?',
          whereArgs: ['check_ins:$userId:', 'check_ins:$userId:'],
        );
        for (final key in [
          'check_in_reminders',
          'check_in_choices',
          'check_in_drafts',
          'check_in_opened',
          'check_in_allowed',
        ]) {
          batch.delete(_syncs, where: 'table_name = ?', whereArgs: ['$key:$userId']);
        }
        batch.delete(_syncs, where: 'table_name = ?', whereArgs: [_SealedEntries._cursorKey(userId)]);
        batch.delete(_templateFolders, where: 'user_id = ?', whereArgs: [userId]);
        // per-exercise rest timers and unit overrides
        batch.delete(_exerciseDetails, where: 'user_id = ?', whereArgs: [userId]);
        // the user's own exercises; the catalog has no uid and stays
        batch.delete(_exercises, where: 'user_id = ?', whereArgs: [userId]);
        batch.delete(_charts, where: 'user_id = ?', whereArgs: [userId]);
        batch.delete(_goals, where: 'user_id = ?', whereArgs: [userId]);
        batch.delete(_healthSamples, where: 'user_id = ?', whereArgs: [userId]);
        batch.delete(_goEasy, where: 'user_id = ?', whereArgs: [userId]);
        batch.delete(_syncs, where: 'table_name LIKE ?', whereArgs: ['health_backfill:$userId:%']);
        // a replay owed to the uid, and how far it got — nothing left to replay
        batch.delete(_upsync, where: 'user_id = ?', whereArgs: [userId]);
        batch.delete(_syncs, where: 'table_name = ?', whereArgs: [_Upsync._owedKey(userId)]);
        // the claim that this device holds the whole history: it holds none of
        // it now, and the next sign-in has to page it down again
        batch.delete(_syncs, where: 'table_name = ?', whereArgs: [_Mirror.historyBackfillKey(userId)]);
        // deletes the server was still owed (#801): the rows they kept out
        // are gone with everything else
        batch.delete(
          _syncs,
          where: 'substr(table_name, 1, ?) = ?',
          whereArgs: [_Mirror._owedDeleteKey(userId).length, _Mirror._owedDeleteKey(userId)],
        );
        // the place in the workout change feed, and the copies it found out
        // of date (#885): the workouts they speak of are gone, and the next
        // sign-in reads the feed from the beginning
        batch.delete(_syncs, where: 'table_name = ?', whereArgs: [_Mirror._workoutFeedKey(userId)]);
        batch.delete(
          _syncs,
          where: 'substr(table_name, 1, ?) = ?',
          whereArgs: [_Mirror._outdatedKey(userId).length, _Mirror._outdatedKey(userId)],
        );
        // how far into the server's program history the mirror reached: the
        // programs it described are gone
        batch.delete(_syncs, where: 'table_name = ?', whereArgs: [_Programs.programHistoryKey(userId)]);
        // when the flagged entries were last read: the list read is gone, and
        // the next sign-in reads it again
        batch.delete(_syncs, where: 'table_name = ?', whereArgs: [_Anomalies.anomaliesReadKey(userId)]);
        // the last copies of what only the server holds (#918)
        batch.delete(
          _syncs,
          where: 'substr(table_name, 1, ?) = ?',
          whereArgs: [_Snapshots.prefix(userId).length, _Snapshots.prefix(userId)],
        );
        await batch.commit(noResult: true);
      },
    );
  }
}

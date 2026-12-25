import 'package:heart_api/heart_api.dart';
import 'package:heart_db/heart_db.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

/// Presents [Api] as the [RemoteAccountSummaryService] [Backfill] wants — the
/// account CRUD travels as `AccountService`, which [Api] implements itself,
/// and this carries the one read that server-shared interface cannot grow:
/// the server counts, and the app has no counting to implement.
class RemoteAccountSummary implements RemoteAccountSummaryService {
  final Api _api;

  const new(this._api);

  @override
  Future<AccountSummary> getAccountSummary() => _api.getAccountSummary();
}

/// Presents [LocalDatabase] as the [LocalMirrorService] [Backfill] wants —
/// the mirror's own side of the same count, and the mark that says it is
/// whole. Exists for the same reason [LocalGoals] does: the app is the one
/// place that sees `heart_db` and `heart_state` at once.
class LocalMirror implements LocalMirrorService {
  final LocalDatabase _db;

  const new(this._db);

  @override
  Future<AccountSummary> mirrorSummary(String userId) => _db.mirrorSummary(userId);

  @override
  Future<bool> isHistoryBackfilled(String userId) => _db.isHistoryBackfilled(userId);

  @override
  Future<void> markHistoryBackfilled(String userId) => _db.markHistoryBackfilled(userId);

  @override
  Future<void> clearHistoryBackfilled(String userId) => _db.clearHistoryBackfilled(userId);
}

/// Presents [LocalDatabase] as where [Workouts] reads what this device still
/// owes the server about its workouts (#801). Pure delegation, as
/// [LocalMirror] is.
class LocalOwedWorkouts implements LocalOwedWorkoutService {
  final LocalDatabase _db;

  const new(this._db);

  @override
  Future<Set<String>> unsentWorkouts(String userId) => _db.unsentWorkouts(userId);

  @override
  Future<void> oweWorkoutEdit(Workout workout, String userId) => _db.storeWorkoutEdit(workout, userId);

  @override
  Future<void> oweWorkoutDelete(String workoutId, String userId) => _db.oweWorkoutDelete(workoutId, userId);

  @override
  Future<void> settleWorkoutDelete(String workoutId, String userId) => _db.settleWorkoutDelete(workoutId, userId);

  @override
  Future<Set<String>> owedWorkoutDeletes(String userId) => _db.owedWorkoutDeletes(userId);
}

/// Presents [LocalDatabase] as where [Workouts] keeps its place in the
/// workout change feed and the copies it found out of date (#885). Pure
/// delegation, as [LocalMirror] is.
class LocalWorkoutFeed implements LocalWorkoutFeedService {
  final LocalDatabase _db;

  /// The running build, which a copy it could not read is marked with: read
  /// on use, since `AppInfo` fills in after this is made.
  final String Function() build;

  const new(this._db, {required this.build});

  @override
  Future<String?> getWorkoutFeedCursor(String userId) => _db.getWorkoutFeedCursor(userId);

  @override
  Future<void> storeWorkoutFeedCursor(String userId, String? cursor) => _db.storeWorkoutFeedCursor(userId, cursor);

  @override
  Future<void> markWorkoutsOutdated(Iterable<String> workoutIds, String userId, {bool retry = false}) {
    return _db.markWorkoutsOutdated(
      workoutIds,
      userId,
      build: switch (retry) {
        true => null,
        false => build(),
      },
    );
  }

  @override
  Future<void> settleOutdatedWorkouts(Iterable<String> workoutIds, String userId) {
    return _db.settleOutdatedWorkouts(workoutIds, userId);
  }

  @override
  Future<Set<String>> outdatedWorkouts(String userId) => _db.outdatedWorkouts(userId, build: build());

  @override
  Future<Set<String>> heldWorkouts(Iterable<String> workoutIds, String userId) {
    return _db.heldWorkouts(workoutIds, userId);
  }
}

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

// hide Page: heart_models' pagination Page collides with Flutter's navigator Page.
import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart' hide Page;
import 'package:provider/provider.dart';

import 'analytics.dart';
import 'backfill.dart';
import 'drop_sets.dart';
import 'owed_workouts.dart';
import 'remote.dart';
import 'set_stopwatch.dart';
import 'supersets.dart';
import 'sync_worker.dart';
import 'warmups.dart';
import 'workout_feed.dart';
import 'workout_plans.dart';

typedef WorkoutId = String;

/// A workout logged after the fact (#530), the user's own or a coach's for a
/// client (#560): it goes into a history as what was done, and nothing else.
extension LoggedAfter on Workout {
  /// Drops what wasn't done: a set ticked with nothing in it is no set, so it
  /// goes with the unticked ones, and an exercise left with no set goes too.
  void keepDone() {
    expand((exercise) => exercise).where((set) => !set.canBeCompleted).forEach((set) => set.isCompleted = false);
    removeEmptySets();
  }
}

class Workouts with ChangeNotifier implements SignOutStateSentry {
  final _workouts = <WorkoutId, Workout>{};
  final void Function(dynamic error, {dynamic stacktrace})? onError;
  final WorkoutService _localService;
  final RemoteWorkoutService _remoteService;
  final RemoteAccess _remote;
  final Future<void> Function(String id, String? note)? _persistNote;
  final Future<void> Function(String workoutId, String? note)? _persistWorkoutNote;

  /// Stores what an exercise of the active workout plans beyond its sets —
  /// its superset (#159) — apart from [WorkoutService], which writes it only
  /// with the whole exercise.
  final Future<void> Function(WorkoutExercise exercise)? _persistPlan;

  /// Stores the active workout's pauses, closed and open (#134), and reads the
  /// open one back. Apart from [WorkoutService], which has no word for a pause
  /// that has not ended.
  final Future<void> Function(String workoutId, List<WorkoutPause> pauses, DateTime? pausedAt)? _persistPauses;
  final Future<DateTime?> Function(String workoutId)? _pausedAtOf;
  final String? Function(String exerciseId)? _noteFor;

  /// Where a program workout's plan waits until its workout is on the server,
  /// and the route that takes it (#566). Absent in tests that don't need them.
  final LocalWorkoutPlanService? _localPlans;
  final RemoteWorkoutPlanService? _remotePlans;

  /// What the store knows this device still owes the server (#801): unsent
  /// edits, and deletes the server could not be told of. Absent in tests that
  /// owe nothing, where a page is taken as it comes.
  final LocalOwedWorkoutService? _owed;

  /// A create with the server's word on whether it made the workout or found
  /// it already there; see [_sendPending]. Absent in tests that never resend.
  final Future<({Workout row, bool created})> Function(Workout workout)? _replay;

  /// Where the server's workout change feed was left, and which copies it
  /// found out of date (#885). Absent in tests that never follow it, where
  /// coming back reads nothing.
  final LocalWorkoutFeedService? _feed;
  final _progress = SplayTreeSet<WorkoutImage>(_compareImages);

  /// Ids of sets in the active workout the user has typed a measurement into.
  ///
  /// The difference between a set the user logged and one a template merely
  /// prescribed, and there is nothing on the model that tells them apart: a
  /// template's sets arrive carrying its weights and reps (`Template.toWorkout`
  /// copies them), so "carries values" would credit someone with fifteen sets
  /// when they did three. Only an edit through the set row lands here.
  final _edited = <String>{};

  final SetStopwatch stopwatch;

  new({
    SetStopwatch? stopwatch,
    required WorkoutService service,
    required this._remoteService,
    this.onError,
    this._persistNote,
    this._persistWorkoutNote,
    this._persistPlan,
    this._persistPauses,
    this._pausedAtOf,
    this._noteFor,
    this._localPlans,
    this._remotePlans,
    this._owed,
    this._replay,
    this._feed,
    this.analytics,
    RemoteAccess? remote,
    SyncWorker? worker,
  }) : _localService = service,
       _injectedWorker = worker,
       _remote = remote ?? RemoteAccess(),
       stopwatch = stopwatch ?? SetStopwatch() {
    this.stopwatch.addListener(notifyListeners);
  }

  /// The habit loop is reported from here: started, finished, abandoned. Only
  /// this class knows how a workout began by the time it ends. Absent in
  /// tests.
  final Analytics? analytics;

  /// How the active workout was started, held so that finishing it can say so
  /// too — by then the template it came from is long gone. A workout restored
  /// from the store on launch has no answer here, and reports [.blank]:
  /// guessing would be worse than the one case being slightly under-counted.
  WorkoutSource _startedFrom = WorkoutSource.blank;

  @override
  void onSignOut() {
    stopwatch.clear();
    _workouts.clear();
    _edited.clear();
    _activeWorkoutId = null;
    _pausedAt = null;
    userId = null;
    historyInitialized = false;
    _localHistory = null;
    _historyCursor = null;
    _hasMoreHistory = true;
    _loadingMoreHistory = false;
    _historyPageError = false;
    _notifiedOfActiveWorkout = false;
    _hasResolvedActiveWorkout = false;
    _latestMarkedSet = null;
    _progress.clear();
    _healChecked.clear();
    _healAsking.clear();
    _refreshedAt = null;
    _refusals.clear();
    _untold.clear();
    _onServer.clear();
    _owedHere.clear();
    _reported.clear();
    _reportedDeletes.clear();
    _reportedTimes.clear();
    _unheard.clear();
    // what the worker queued is the old session's: let go, and the answer
    // out is applied to nothing
    _worker.drain();
    _attempts.clear();
    _followed = null;
    // a pass still running is the old user's; it checks for that at every
    // step, and the next sign-in must not wait on it
    _healing = null;
    _following = null;
    notifyListeners();
  }

  @override
  void dispose() {
    // once: a screen, or a test, that lets go of it twice lets go once
    if (_disposed) return;
    _disposed = true;
    _worker.dispose();
    stopwatch.removeListener(notifyListeners);
    stopwatch.dispose();
    super.dispose();
  }

  /// A send behind the device's copy can land after the app is gone (#917):
  /// there is nobody left to tell.
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  static Workouts of(BuildContext context) {
    return Provider.of<Workouts>(context, listen: false);
  }

  static Workouts watch(BuildContext context) {
    return Provider.of<Workouts>(context, listen: true);
  }

  /// The session's account. Another, or none, is another session: the worker
  /// is drained (docs/owed-writes.md), and nothing of the last one's goes up
  /// or lands after.
  String? get userId => _userId;
  set userId(String? value) {
    if (value != _userId) {
      _worker.drain();
      _attempts.clear();
      _timesBefore.clear();
      _movedEnds.clear();
      _stripMoves.clear();
      _stripMoved.clear();
      _stripAnswers.clear();
      // the next session heals its own rows, never waiting on the last's
      _healing = null;
    }
    _userId = value;
  }

  String? _userId;

  /// What the sends to the server wait behind (#917): the user's own
  /// exercises made offline, which the server refuses a row to name before
  /// it has them, and the folders a row is filed in. Answers whether what
  /// names the exercises given (any, for null) may go now; false leaves the
  /// row owed, for the next send. Set by the app; it
  /// never throws.
  Future<bool> Function(Iterable<ExerciseId>? named)? namedFirst;

  WorkoutId? _activeWorkoutId;

  /// Whether History has what the device holds: set once the mirror is read,
  /// before the server's page (#915).
  bool historyInitialized = false;

  /// Completes once [historyInitialized] is, for this session: what reads
  /// the mirror can go then, without waiting for the server's page.
  Future<void> get historyShown => (_localHistory ??= Completer<void>()).future;
  Completer<void>? _localHistory;

  /// History has something to show: what the device holds, or the server's
  /// first page where it held nothing.
  void _shown() {
    historyInitialized = true;
    final shown = _localHistory ??= Completer<void>();
    if (!shown.isCompleted) shown.complete();
  }

  /// Workouts requested per history page from the backend.
  static const _historyPageSize = 20;

  /// Keyset cursor for the next history page, straight from the backend. Kept
  /// independent of the local cache — the cache is only a display accelerator
  /// (and is empty on a fresh device), so it must not drive pagination.
  String? _historyCursor;

  /// Flips to false once the backend hands back a short page — nothing older left.
  bool _hasMoreHistory = true;

  bool get hasMoreHistory => _hasMoreHistory;

  bool _loadingMoreHistory = false;

  bool get loadingMoreHistory => _loadingMoreHistory;

  /// True when the last [loadMoreHistory] attempt failed. The tail shows a retry
  /// affordance and auto-paging pauses until the user retries.
  bool _historyPageError = false;

  bool get historyPageError => _historyPageError;

  Workout? get activeWorkout => _workouts[_activeWorkoutId];

  bool _notifiedOfActiveWorkout = false;

  bool get hasActiveWorkout => _activeWorkoutId != null;

  bool _hasResolvedActiveWorkout = false;

  /// Whether [init] has looked for an unfinished workout. Until it has,
  /// [hasActiveWorkout] being false means "not loaded yet", not "none" — the
  /// difference between tearing down a lock-screen workout left over from a
  /// killed process and re-attaching to it.
  bool get hasResolvedActiveWorkout => _hasResolvedActiveWorkout;

  bool get hasUnNotifiedActiveWorkout => hasActiveWorkout && !_notifiedOfActiveWorkout;

  /// When the active workout was paused, while it is (#134). The open pause is
  /// this device's own: it never goes on the wire, and joins [Workout.pauses]
  /// only once it is closed.
  DateTime? _pausedAt;

  DateTime? get pausedAt => _pausedAt;

  bool get isPaused => _pausedAt != null;

  /// Whether [pause] would stop the clock: a workout is running, and it is
  /// under [Workout.maxPauses], past which the server refuses the workout.
  /// A control that pauses shows only while this holds.
  bool get canPause {
    return switch (activeWorkout) {
      Workout workout => !isPaused && workout.pauses.length < Workout.maxPauses,
      null => false,
    };
  }

  /// Where the active workout's clock counts from: its start, moved on by each
  /// pause it has closed. What a clock that ticks by itself — the lock screen,
  /// the watch — is handed, with [pausedAt] to stop it at. Exact, so two
  /// readings of the same state compare equal.
  DateTime? get clockStart {
    return switch (activeWorkout) {
      Workout workout => workout.start.add(_closedPauses(workout)),
      null => null,
    };
  }

  /// How long the active workout has run, less every pause — heart_models
  /// leaves out the closed ones, and the open one is subtracted here, the one
  /// place that knows it. A clock drawn by the app or the platform reads
  /// [clockStart] and [pausedAt] instead, so it can tick by itself.
  Duration? get elapsed {
    return switch ((activeWorkout, _pausedAt)) {
      (Workout workout, DateTime at) => at.difference(workout.start) - _closedPauses(workout),
      (Workout workout, null) => workout.elapsed(),
      _ => null,
    };
  }

  /// When the active workout's last set was ticked; null with none ticked, or
  /// none ticked since ticks were timed. A workout left running is offered to
  /// finish here, not when it was noticed (#134).
  DateTime? get lastTickedAt {
    final ticks = activeWorkout
        ?.expand((exercise) => exercise)
        .where((set) => set.isCompleted)
        .map(
          (set) => set.completedAt,
        );
    return ticks?.nonNulls.fold<DateTime?>(null, (latest, at) => latest != null && latest.isAfter(at) ? latest : at);
  }

  static Duration _closedPauses(Workout workout) {
    return workout.pauses.fold(Duration.zero, (sum, pause) => sum + pause.duration);
  }

  Iterable<Workout> get history => _workouts.values.where((workout) => workout.isCompleted);

  /// Moves each time a finished workout is written to the store or deleted
  /// from it, after the write: what a reader of the stored history (a
  /// program's position, #346) compares, rather than rescanning [history] on
  /// every notification — the set stopwatch alone notifies every second.
  int get historyRevision => _historyRevision;
  int _historyRevision = 0;

  /// The store's history changed: [historyRevision] moves, and listeners hear.
  void _historyWritten() {
    _historyRevision++;
    notifyListeners();
  }

  Map<String, List<Workout>> get byMonth {
    final result = SplayTreeMap<String, List<Workout>>((a, b) => b.compareTo(a));
    return history.fold<Map<String, List<Workout>>>(
      result,
      (map, workout) {
        // the user's month: a start is UTC, and an evening at the end of a
        // month west of Greenwich is already the next one there
        final date = workout.start.toLocal();
        final monthKey = '${date.year}-${date.month.toString().padLeft(2, '0')}';
        return map..putIfAbsent(monthKey, () => []).add(workout);
      },
    )..forEach(
      // by recency, stated directly — ids only break ties for a stable
      // order. Id-order *currently* matches start-order (uuid v7, and since
      // heart-api#56 imports backdate theirs to the workout's start), but
      // that is a server invariant this code cannot see, and the one time it
      // broke, months rendered shuffled. Recency is what this list means, so
      // recency is what it sorts by.
      (key, workouts) => workouts.sort(
        (one, two) => switch (two.start.compareTo(one.start)) {
          0 => two.id.compareTo(one.id),
          final byStart => byStart,
        },
      ),
    );
  }

  /// The progress photos, newest session first by its start (#966): a
  /// workout moved in History keeps the id it was made with. The set keeps
  /// them by id; a start moves, so it orders them as they are read. A photo
  /// of a workout not held is placed by the moment in its workout's id.
  List<WorkoutImage> get images {
    DateTime? started(WorkoutImage image) => _workouts[image.workoutId]?.start ?? image.timestamp;
    int newestFirst(WorkoutImage one, WorkoutImage two) {
      return switch ((started(one), started(two))) {
        (final DateTime a, final DateTime b) when a != b => b.compareTo(a),
        (DateTime _, null) => -1,
        (null, DateTime _) => 1,
        _ => _compareImages(one, two),
      };
    }

    return UnmodifiableListView([..._progress]..sort(newestFirst));
  }

  (WorkoutExercise exercise, ExerciseSet set)? _latestMarkedSet;

  /// The set most recently ticked in this session, and its exercise — where
  /// "next" is counted from. In memory only: null again after a restart.
  (WorkoutExercise, ExerciseSet)? get latestMarkedSet => _latestMarkedSet;

  (WorkoutExercise, ExerciseSet)? get nextIncomplete {
    return switch (_latestMarkedSet) {
      (WorkoutExercise exercise, ExerciseSet set) => switch (activeWorkout) {
        // counted from a set that is in the workout, or not at all
        Workout workout when workout.contains(exercise) && exercise.contains(set) => _nextIncomplete(
          workout,
          exercise,
          set,
        ),
        _ => null,
      },
      null => null,
    };
  }

  /// Drops the set last ticked once it is no longer in the workout: with its
  /// own [set], or the whole of its [exercise]. "Next" has nowhere to be
  /// counted from then, and looking for it among the sets left threw.
  void _forgetTicked({ExerciseSet? set, WorkoutExercise? exercise}) {
    if (_latestMarkedSet case (final of, final ticked) when ticked == set || of == exercise) {
      _latestMarkedSet = null;
    }
  }

  /// What follows [set] of [exercise]: by its group's order in a superset
  /// (#159), then whatever follows the group.
  static (WorkoutExercise, ExerciseSet)? _nextIncomplete(Workout workout, WorkoutExercise exercise, ExerciseSet set) {
    if (workout.nextInGroup(exercise) case final next?) return next;
    return switch (workout.groupOf(exercise).last) {
      WorkoutExercise last when last != exercise && last.isNotEmpty => workout.nextIncomplete(last, last.last),
      _ => workout.nextIncomplete(exercise, set),
    };
  }

  set _activeWorkout(Workout? value) {
    // a tick is of the workout it was made in
    if (value?.id != _activeWorkoutId) _latestMarkedSet = null;
    if (value case Workout workout) {
      _activeWorkoutId = workout.id;
      _workouts[workout.id] = workout;
    } else {
      _activeWorkoutId = null;
    }
    notifyListeners();
  }

  ExerciseId? _pointedAtExercise;

  ExerciseId? get pointedAtExercise => _pointedAtExercise;

  set pointedAtExercise(ExerciseId? value) {
    _pointedAtExercise = value;
    notifyListeners();
  }

  Future<void> pointAt(ExerciseId exerciseId) {
    pointedAtExercise = exerciseId;
    return Future.delayed(const Duration(milliseconds: 300), () => pointedAtExercise = null);
  }

  Future<void> init() async {
    if (userId case String id) {
      final active = await _getActiveWorkout(id);
      final pausedAt = switch (active) {
        Workout workout => await _restorePause(workout.id),
        null => null,
      };
      // the session ended while the mirror was read (#671): this is the last
      // one's workout, and the state has been cleared for the next
      if (userId != id) return;
      // a workout started before this ran (a start-up that waited for the
      // exercise library, #723) is the one in progress, and stays as it is
      if (hasActiveWorkout) {
        _hasResolvedActiveWorkout = true;
        notifyListeners();
        return;
      }
      _pausedAt = pausedAt;
      _hasResolvedActiveWorkout = true;
      // the setter notifies, so listeners see both at once
      _activeWorkout = active;
      await stopwatch.restore(active);
    }
  }

  /// Resolves one workout, local mirror first, then the server.
  ///
  /// The mirror only holds what has been paged in — twenty workouts on the
  /// first launch — so "not here" is usually "not downloaded", not "gone".
  /// Without the remote leg a deep link into older history dead-ends, a web
  /// client with no warm mirror can resolve nothing at all, and a connection's
  /// session is unreachable by construction: [initHistory] only ever pulls the
  /// signed-in user's own list.
  ///
  /// [ownerId] is whose workout it is, defaulting to the signed-in user. Passing
  /// someone else's asks the server on their behalf; it answers only for an
  /// active connection, and refuses otherwise.
  ///
  /// Returns whether the workout could be resolved at all, so a caller can tell
  /// a missing workout from one it simply has not fetched yet.
  Future<bool> fetchWorkout(String workoutId, {String? ownerId}) async {
    if (userId case String id) {
      // a copy read for a row changed here since, or owed, never lands over
      // it: its mirror read is the device's own, never a job of the worker
      final readAt = _touches[workoutId] ?? 0;
      bool adopt(Workout workout, {required int changedAt}) {
        final held = _workouts[workoutId];
        if (userId != id) return false;
        if ((_touches[workoutId] ?? 0) != changedAt || (_owedHere.contains(workoutId) && workout.synced)) {
          return held != null;
        }
        _absorb([workout]);
        notifyListeners();
        return true;
      }

      final local = await _localService.getWorkout(id, workoutId);
      // a stripped copy is worth less than the server's, so it only answers
      // when the server cannot
      if (local != null && !_isStripped(local)) return adopt(local, changedAt: readAt);
      bool fallback() => switch (local) {
        Workout stripped => adopt(stripped, changedAt: readAt),
        null => false,
      };

      // without the remote leg the mirror is all there is — a stripped copy
      // included, since no server is going to fill it in
      if (!_remote.allowed) return fallback();

      // the server's copy, a read of the worker's: nothing of the area lands
      // while it is out. One read of a workout however many ask while it is
      // out: each hears the one answer
      final key = 'fetch:${ownerId ?? id}:$workoutId';
      final resolved = await (_fetches[key] ??= _fetched(key, () => _fetchRemote(key, id, workoutId, ownerId, adopt)));
      return resolved ?? fallback();
    }

    return false;
  }

  /// The fetches out, by key, each the one answer for all who ask.
  final _fetches = <String, Future<bool?>>{};

  /// [fetch], let go of under [key] once it has answered.
  Future<bool?> _fetched(String key, Future<bool?> Function() fetch) async {
    try {
      return await fetch();
    } finally {
      _fetches.remove(key);
    }
  }

  /// [workoutId] read from the server, as a job of the worker: answers
  /// whether it is held now, or null when nothing came of the read.
  Future<bool?> _fetchRemote(
    String key,
    String id,
    String workoutId,
    String? ownerId,
    bool Function(Workout workout, {required int changedAt}) adopt,
  ) async {
    bool? resolved;
    await _worker.enqueue(key, (session) async {
      // the gate as it runs (rule 4)
      if (!_remote.allowed) return .done;
      // what is held as the request goes: a write here since is newer
      final changedAt = _touches[workoutId] ?? 0;
      final Workout remote;
      try {
        remote = await _remoteService.getTargetWorkout(
          requesterId: id,
          targetUserId: ownerId ?? id,
          workoutId: workoutId,
        );
        _worker.heard();
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
        return .done;
      }
      if (!session.current) return .done;
      // cached only when it is the user's own — the mirror is theirs, and
      // storing a connection's session in it would leak into their history,
      // their aggregation and every goal measured against it
      if ((ownerId ?? id) == id) {
        // written here since, or owed: the device's copy stands
        final touched = (_touches[workoutId] ?? 0) != changedAt;
        if (touched || (_workouts.containsKey(workoutId) && _owedHere.contains(workoutId))) {
          resolved = _workouts.containsKey(workoutId);
          return .done;
        }
        // checked and taken in one step, the mirror after (rule 1)
        resolved = adopt(remote, changedAt: changedAt);
        if (resolved != true) return .done;
        await _mirrorFromJob([workoutId], () => _localService.storeWorkoutHistory([remote], id));
        // heard once the mirror holds it: what reads the mirror on the
        // revision reads it then (#950)
        if (userId == id) _historyWritten();
        return .done;
      }
      resolved = adopt(remote, changedAt: changedAt);
      return .done;
    }, read: true);
    return resolved;
  }

  /// A key for each read job: two reads are never the one job.
  int _readJobs = 0;

  /// [body], a read (or a request a screen waits on) as a job of the worker:
  /// answers what it answered, or null when the worker let it go (stopped,
  /// or the session over). What it throws is thrown here.
  ///
  /// The gate is read as it runs (docs/owed-writes.md, rule 4): closed by
  /// then, it answers null. [background]: a walk no one waits on, behind
  /// every other job (rule 3).
  Future<T?> _ask<T>(String kind, Future<T?> Function(SyncSession session) body, {bool background = false}) async {
    T? result;
    (Object, StackTrace)? failed;
    await _worker.enqueue(
      '$kind:${_readJobs++}',
      (session) async {
        if (!_remote.allowed) return .done;
        try {
          result = await body(session);
        } catch (error, stacktrace) {
          failed = (error, stacktrace);
        }
        return .done;
      },
      read: true,
      background: background,
    );
    if (failed case (final Object error, final StackTrace stacktrace)) Error.throwWithStackTrace(error, stacktrace);
    return result;
  }

  /// [workoutId]'s workout, when what is held is the whole of it: null for a
  /// mirror row that lost its detail (#85), which only a fetch can fill.
  Workout? lookupWhole(String workoutId) {
    return switch (lookup(workoutId)) {
      Workout workout when !_isStripped(workout) => workout,
      _ => null,
    };
  }

  /// Whether [workout] is a mirror row that lost its detail.
  ///
  /// A finished workout the server confirmed cannot legitimately be empty:
  /// finishing needs a completed set, and the client never sends a set-less
  /// exercise. So one with no sets at all is what heart-of-yours#85 left
  /// behind — the row survived a re-store, its exercises did not — and the
  /// server's copy is the real one. An unsynced workout is never a candidate:
  /// the mirror is its only copy, empty or not.
  static bool _isStripped(Workout workout) {
    return workout.isCompleted && workout.synced && !_carriesDetail(workout);
  }

  /// At least one set somewhere — the same test `heart_db` applies before it
  /// lets a server copy replace the mirror's exercises. What this build could
  /// not read counts (#277): a workout of exercises a newer build added
  /// iterates as empty and is still whole.
  static bool _carriesDetail(Workout workout) {
    return workout.unread.isNotEmpty || workout.any((exercise) => exercise.isNotEmpty || exercise.unread.isNotEmpty);
  }

  /// [source] is stated by the caller rather than inferred from [template],
  /// because the three template cases are indistinguishable from here: a
  /// sample, one of the user's own, and a past workout being repeated all
  /// arrive as a `Workout`. Which one it was is the question retention turns
  /// on, and only the surface that offered it knows.
  ///
  /// [plan] is what a program's session was asked to be (#566): kept beside
  /// the workout, and sent once the workout is on the server.
  Future<void> startWorkout({
    required WorkoutSource source,
    String? name,
    Workout? template,
    WorkoutPlan? plan,
    bool applyPinnedNotes = false,
  }) async {
    assert(name == null || template == null, 'Pass only the name or the full workout');
    // Checked before any state moves. Without a session the workout could
    // never reach the mirror, and a half-started one — live in memory, absent
    // from SQLite — fails every set insert on a foreign key and then fails
    // the finish.
    final uid = userId;
    if (uid == null) return;
    // One at a time (#228). Starting over an active workout used to orphan it:
    // still unfinished in the mirror, and back as "active" the moment the new
    // one finished. Callers ask the user and [cancelActiveWorkout] first.
    assert(!hasActiveWorkout, 'Cancel the active workout before starting another');
    if (hasActiveWorkout) return;
    final workout = template ?? Workout(name: name);
    _startedFrom = source;
    _untickedAtPrompt = 0;
    analytics?.workoutStarted(source: source, pinnedNotes: applyPinnedNotes);
    if (applyPinnedNotes) {
      for (final exercise in workout) {
        exercise.note ??= _noteFor?.call(exercise.exercise.id);
      }
    }
    workout.end = null;
    _edited.clear();
    _pausedAt = null;
    _latestMarkedSet = null;
    _workouts[workout.id] = workout;
    _activeWorkoutId = workout.id;

    notifyListeners();
    await _localService.startWorkout(workout, uid);
    if (plan != null) await _keepPlan(workout.id, uid, plan);
  }

  /// A plan not kept is a comparison lost, never a workout lost: the start
  /// goes on whatever happens here.
  Future<void> _keepPlan(String workoutId, String uid, WorkoutPlan plan) async {
    try {
      await _localPlans?.storeWorkoutPlan(workoutId, uid, plan.plan);
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// Sends the plans of workouts the server already has (#566), as a job of
  /// the worker. The server keeps the first plan it gets, so a retry is
  /// harmless. One it refused as malformed is dropped, since sending it
  /// again can't help; anything else, an outage or a workout it hasn't got
  /// yet, waits for the next try.
  Future<void> sendWorkoutPlans() => _queuePlans();

  /// Each owed plan a job of its own (`plan:id`), read from the store, a
  /// local read, never one of the worker's.
  Future<void> _queuePlans() async {
    final (local, uid) = (_localPlans, userId);
    if (local == null || uid == null || !_remote.allowed) return;
    final List<({String workoutId, Map<String, dynamic> plan})> owed;
    try {
      owed = await local.getUnsentWorkoutPlans(uid);
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      return;
    }
    if (userId != uid) return;
    await Future.wait([
      for (final (:workoutId, plan: _) in owed)
        _worker.enqueue('plan:$workoutId', (session) => _sendPlan(workoutId, session), row: 'plan:$workoutId'),
    ]);
  }

  /// [workoutId]'s plan, owed (the store keeps those of workouts it has
  /// synced), as the store holds it when the job runs. A workout landing
  /// sends its own as a step of its send ([_send]).
  Future<JobOutcome> _sendPlan(String workoutId, SyncSession session) async {
    final (local, remote, uid) = (_localPlans, _remotePlans, userId);
    if (local == null || remote == null || uid == null || !session.current) return .done;
    if (!_remote.allowed) return .offline;
    final Map<String, dynamic>? plan;
    try {
      plan = (await local.getUnsentWorkoutPlans(uid)).where((each) => each.workoutId == workoutId).firstOrNull?.plan;
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      return .done;
    }
    if (plan == null || !session.current) return .done;
    // closed while the store was read: held, for the wake that opens it
    if (!_remote.allowed) return .offline;
    try {
      await remote.saveWorkoutPlan(workoutId, WorkoutPlan(plan));
    } catch (error, stacktrace) {
      // a 2xx this build couldn't read: the server has it, as sent. Said
      // once, as it lands
      if (_remote.landedUnread(error)) {
        onError?.call(error, stacktrace: stacktrace);
      } else {
        switch ((error, _remote.owedAnswerOf(error))) {
          // malformed: sending it again can't help
          case (ServerRefusal(code: 'invalid_plan'), _):
            break;
          // nothing reached the server: the rest would fare the same
          case (_, OwedAnswer.offline):
            return .offline;
          // it may pass next time: no fault to report
          case (_, OwedAnswer.later):
            return .later;
          // another refusal, or this build's own failure: said, and kept
          // for the next sync
          case (_, OwedAnswer.refused || OwedAnswer.skip):
            onError?.call(error, stacktrace: stacktrace);
            return .done;
        }
      }
    }
    await local.markWorkoutPlanSent(workoutId);
    return .done;
  }

  /// The finish most recently started, or null before one this session.
  ///
  /// Exposed because the workout summary is pushed the moment finishing starts,
  /// not when it lands — and anything reading the workout back out of the
  /// database (goal progress, most of all) has to wait for the write.
  /// The finish most recently started, completing with the workout as it ended
  /// up — or null if there was nothing active to finish.
  Future<Workout?>? get finishing => _finishing;

  Future<Workout?>? _finishing;

  /// Ends the active workout [at] — now, unless the finish was decided
  /// earlier than it arrived (a watch that was out of the phone's reach, #206).
  Future<Workout?> finishActiveWorkout({DateTime? at}) {
    return _finishing = _finishActiveWorkout(at: at);
  }

  /// Sets the user filled in but never ticked.
  ///
  /// `Workout.removeEmptySets` drops every set that is not complete, so one of
  /// these is thrown away by the save unless something marks it done first —
  /// and the finish dialog used to offer no way to finish at all when they were
  /// the only sets there. Whether they count is not the app's guess to make:
  /// the dialog puts the choice to the user and calls [completeTypedSets] only
  /// if they take it.
  Iterable<ExerciseSet> get _typedButUnticked {
    return switch (activeWorkout) {
      Workout workout => workout.expand(
        (exercise) => exercise.where(
          (set) => !set.isCompleted && set.canBeCompleted && _edited.contains(set.id),
        ),
      ),
      null => const <ExerciseSet>[],
    };
  }

  /// Whether finishing now would keep anything — a ticked set, or one the user
  /// typed into and did not tick.
  bool get activeWorkoutHasContent {
    return (activeWorkout?.isStarted ?? false) || _typedButUnticked.isNotEmpty;
  }

  /// Whether the user left anything filled in but unticked, which the finish
  /// has to ask about before it either keeps it or throws it away.
  bool get hasTypedButUntickedSets => _typedButUnticked.isNotEmpty;

  /// Takes the user at their word: what they typed counts as done.
  ///
  /// Called only from the finish dialog's "save them" answer — the save drops
  /// these sets otherwise, which is the other answer.
  void completeTypedSets() {
    final typed = _typedButUnticked.toList();
    // Counted here because this is the only place it survives: taking the
    // prompt's offer ticks every one of them, so by the time the workout
    // finishes there is nothing left to count and the smell this measures —
    // sets filled in but never ticked — would read as zero on the very path
    // that proves it happened.
    _untickedAtPrompt = typed.length;
    for (final set in typed) {
      set.isCompleted = true;
    }
    notifyListeners();
  }

  /// How many typed-but-unticked sets the finish prompt found, if it ran.
  /// Reset with each workout, so it never carries into the next one.
  int _untickedAtPrompt = 0;

  Future<Workout?> _finishActiveWorkout({DateTime? at}) async {
    // Both branches of the finish prompt, added: whatever it ticked on the
    // user's behalf, plus whatever is still unticked because they chose to
    // finish without it. Counted before `_edited` is cleared, which is what
    // empties the second half.
    final unticked = _untickedAtPrompt + _typedButUnticked.length;
    _edited.clear();

    final active = activeWorkout;
    if (active == null) return null;

    final end = at?.toUtc() ?? DateTime.timestamp();
    // finished while paused: the pause ends with the workout — or, begun after
    // a finish placed back in time, was never part of it
    _closePause(active, end);
    _pausedAt = null;
    active
      ..finish(end)
      // a finish placed back in time — the idle offer's, a late watch's — ends
      // the workout before pauses taken since; the server refuses any pause
      // outside the workout, so they are cut to it
      ..pauses = _clipPauses(active.pauses, active.start, end);

    final saved = await saveWorkout(active);

    // Measured after the save, and off `active` rather than `saved`, because
    // `saveWorkout` opens with `removeEmptySets` — which drops every set that
    // was never ticked, and then any exercise left holding none. What survives
    // is the workout that gets stored and shown in history, so it is the only
    // honest answer to "how much did they log": counting first would credit a
    // template's fifteen prescribed sets to someone who ticked three. What was
    // set up and abandoned is [unticked]'s job, counted above.
    _reportFinished(active, unticked: unticked);

    stopwatch.clear();
    _activeWorkout = null;
    return saved;
  }

  void _reportFinished(Workout workout, {required int unticked}) {
    analytics?.workoutFinished(
      source: _startedFrom,
      exerciseCount: workout.length,
      setCount: workout.expand((exercise) => exercise).length,
      // the time trained: paused time is not in it (#134)
      durationMin: workout.duration?.inMinutes ?? 0,
      untickedSets: unticked,
    );
  }

  /// Returns the workout as the device now holds it: in the mirror and in
  /// History, unsynced. Nothing here waits on the server (#916). The push
  /// follows behind ([sending]), and its copy replaces this one when it
  /// lands, unless the workout was edited meanwhile.
  ///
  /// The server keeps the id the app minted (heart-api#66), so the two copies
  /// share it; what differs is `synced`, and whatever the server filled in.
  ///
  /// With the remote leg closed, or a push that met a dead network, the local
  /// copy stays unsynced, and [syncPendingWorkouts] picks it up once there is
  /// an account and a network to push it to.
  ///
  /// [plan] is kept with the mirror's row, before anything is sent: it is the
  /// account's that saved it, however long the server takes.
  Future<Workout> saveWorkout(Workout active, {WorkoutPlan? plan}) async {
    final uid = userId;
    if (uid == null) return active;
    active.removeEmptySets();
    await _mirror([active.id], () => _localService.finishWorkout(active, uid));
    if (plan != null) await _keepPlan(active.id, uid, plan);
    // the session's: one that ended while the mirror was written holds
    // nothing of it in memory
    if (userId != uid) return active;
    _workouts[active.id] = active;
    _owedHere.add(active.id);
    _wrote(active.id);
    _historyWritten();
    // written here again: what was counted of it before is past
    await _forgetCounts(active.id, uid);
    if (_remote.allowed && userId == uid) _queueSend(active.id, written: true);
    return active;
  }

  /// This area's one worker (docs/owed-writes.md): every server call of the
  /// workouts goes through it, one at a time.
  late final SyncWorker _worker =
      _injectedWorker ?? SyncWorker(onError: (error, {stacktrace}) => onError?.call(error, stacktrace: stacktrace));

  /// The worker given ([SyncWorker]'s backoff and deadline a test's own).
  final SyncWorker? _injectedWorker;

  /// Each row's mirror writes still going, the last of them
  /// (docs/owed-writes.md, rule 2).
  final _mirrorWrites = <String, Future<void>>{};

  /// [write] to the mirror for [rows], after every write of theirs still
  /// going: the mirror ends in the order memory changed. Local I/O only,
  /// never a call of the server. What it throws is the caller's; the next
  /// write of the rows goes regardless.
  Future<void> _mirror(Iterable<String> rows, Future<void> Function() write) {
    final ids = rows.toSet();
    final before = [for (final id in ids) ?_mirrorWrites[id]];
    // registered as the rows' last before anything is awaited
    final done = _after(before, write);
    final tail = _quietly(done);
    for (final id in ids) {
      _mirrorWrites[id] = tail;
    }
    unawaited(_letGo(ids, tail));
    return done;
  }

  /// [write], once each of [before] has gone, failed or not.
  static Future<void> _after(List<Future<void>> before, Future<void> Function() write) async {
    await Future.wait(before);
    await write();
  }

  /// [write], its failure the caller's: the next of the rows goes regardless.
  static Future<void> _quietly(Future<void> write) async {
    try {
      await write;
    } catch (_) {}
  }

  /// [rows]' last mirror write forgotten once [tail] has gone, unless a
  /// later one is theirs by then.
  Future<void> _letGo(Set<String> rows, Future<void> tail) async {
    await tail;
    for (final id in rows) {
      if (identical(_mirrorWrites[id], tail)) _mirrorWrites.remove(id);
    }
  }

  /// Whether memory holds a copy of [workoutId] written here that the
  /// mirror may not: one written this session and owed still (its mirror
  /// write may have failed), or one whose mirror write is still going. A
  /// read of the server never lands over it. One the mirror alone says is
  /// unsent, from an earlier launch, is the mirror's to say ([_owedIds]).
  bool _heldHere(String workoutId) => _mirroring(workoutId) || _editedHere(workoutId);

  /// Whether a mirror write of [workoutId] is still going, a photo's say,
  /// with nothing owed of it: what a read skips for it is asked again.
  bool _mirroring(String workoutId) => _mirrorWrites.containsKey(workoutId) && !_editedHere(workoutId);

  /// Whether [workoutId] was written here this session and is owed still:
  /// its send answers the server's word on it.
  bool _editedHere(String workoutId) => _owedHere.contains(workoutId) && _writes.containsKey(workoutId);

  /// [write], a job's to the mirror for [rows], ordered as [_mirror] orders
  /// it. One that fails is reported, and memory stands: the truth until the
  /// next launch reads the mirror again.
  Future<void> _mirrorFromJob(Iterable<String> rows, Future<void> Function() write) async {
    try {
      await _mirror(rows, write);
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// The attempts each row's jobs still have to make, its send, its times
  /// and its delete alike: what [landed] waits for.
  final _attempts = <String, Set<Future<void>>>{};

  /// Queues [workoutId]'s send: one however many writes ask, sending the row
  /// as the device holds it when its turn comes. [written]: a write here just
  /// asked for it, which wakes the worker and starts the row's backoff over.
  Future<void> _queueSend(String workoutId, {bool written = false}) {
    if (written) _worker.wake();
    return _attempt(
      workoutId,
      _worker.enqueue('send:$workoutId', (session) => _send(workoutId, session), row: workoutId, fresh: written),
    );
  }

  /// Queues [workoutId]'s delete in place of any send of it still queued.
  Future<void> _queueDelete(String workoutId) {
    _worker
      ..remove('send:$workoutId')
      ..remove('times:$workoutId')
      // its plan goes with it: the server would have no workout for it
      ..remove('plan:$workoutId');
    _forgetTimes(workoutId);
    return _attempt(
      workoutId,
      _worker.enqueue('delete:$workoutId', (session) => _sendDelete(workoutId, session), row: workoutId),
    );
  }

  Future<void> _attempt(String workoutId, Future<void> attempt) {
    final outstanding = _attempts.putIfAbsent(workoutId, () => {})..add(attempt);
    unawaited(_letGoOf(workoutId, outstanding, attempt));
    return attempt;
  }

  Future<void> _letGoOf(String workoutId, Set<Future<void>> outstanding, Future<void> attempt) async {
    try {
      await attempt;
    } catch (_) {
      // its caller's to hear
    }
    outstanding.remove(attempt);
    if (outstanding.isEmpty && identical(_attempts[workoutId], outstanding)) _attempts.remove(workoutId);
  }

  /// Completes once the server has heard what this device wrote of
  /// [workoutId] so far, or failed to (#916): a goal credited to a workout,
  /// or a program step taken by one, is refused for one the server hasn't
  /// got. At once when nothing of it is queued.
  Future<void> landed(String workoutId) async {
    // every one out or queued now, a send and a time move alike
    await Future.wait([...?_attempts[workoutId]]);
  }

  /// Once the worker has nothing it can run now. For tests.
  @visibleForTesting
  Future<void> get sending => _worker.settled;

  /// [workoutId] to the server as the device holds it now: its create when the
  /// server has yet to have it, its edit otherwise. The answer is applied
  /// before the worker's next job: the server's copy into memory and the
  /// mirror, unless a write here moved the row's counter meanwhile, which
  /// is owed and sent next.
  Future<JobOutcome> _send(String workoutId, SyncSession session) async {
    final uid = userId;
    final named = _workouts[workoutId];
    if (uid == null || named == null || !_owedHere.contains(workoutId)) return .done;
    // refused with nobody to tell: held till the next launch, or a write
    if (_unheard.contains(workoutId)) return .parked;
    if (!_remote.allowed) return .offline;
    // one the server refused stays the device's until it is written again
    if (await _isRefused(workoutId, uid)) return .done;
    // what it names, an exercise made offline, goes first: until then it
    // waits, never counted as an attempt (#917)
    if (namedFirst case final first? when !await first([for (final each in named) each.exercise.id])) {
      return .parked;
    }
    // the row as it goes, read again and counted as it goes, after every
    // await: nothing awaited between (docs/owed-writes.md, rule 1)
    final workout = _workouts[workoutId];
    if (!session.current || workout == null || !_owedHere.contains(workoutId)) return .done;
    // closed while it waited: held, for the wake that opens it
    if (!_remote.allowed) return .offline;
    final sentAt = _writes[workoutId] ?? 0;
    Workout saved;
    try {
      saved = switch (_onServer.contains(workoutId)) {
        true => await _remoteService.editWorkout(workout),
        false => await _create(workout),
      };
      _worker.heard();
    } on Object catch (error, stacktrace) {
      if (!session.current) return .done;
      if (!_remote.landedUnread(error)) {
        return switch (await _noteAnswer(workout, error, stacktrace, uid, sentAt: sentAt)) {
          .offline => .offline,
          .later => .later,
          // this build's own failure, counted once a launch: the same at
          // every try, so held for the next sync, never tried again behind
          .skip => .parked,
          .refused => .done,
          null => .parked,
        };
      }
      // a 2xx this build couldn't read: the server has it, as sent. Said
      // once: it lands, so it never comes again
      onError?.call(error, stacktrace: stacktrace);
      saved = _landed(workout);
    }
    if (!session.current) return .done;
    _onServer.add(workoutId);
    // checked and taken in one step: written here since, that copy is owed,
    // and goes again
    final landed = (_writes[workoutId] ?? 0) == sentAt && _workouts.containsKey(workoutId);
    // the mirror queued in the same step, so a write here after it goes
    // after it; failing, it is reported: the device's own store failing is
    // no answer of the server's
    final stored = switch (landed) {
      true => _mirrorFromJob([workoutId, saved.id], () => _localService.storeWorkoutHistory([saved], uid)),
      false => null,
    };
    if (landed) {
      _absorb([saved]);
      if (saved.id != workoutId) _workouts.remove(workoutId);
      // its times with it: what the server had before them is past
      _forgetTimes(workoutId);
    }
    await _forgetCounts(workoutId, uid);
    await stored;
    // heard once the mirror holds it (#950)
    if (landed && userId == uid) _historyWritten();
    // the workout is there now, so its plan follows it, before anything
    // behind it can stop the worker. Its own only: the rest are their own
    // jobs
    await _sendPlan(workoutId, session);
    if (!landed && session.current && _owedHere.contains(workoutId)) return .again;
    return .done;
  }

  /// Whether the server refused [workoutId] as it is now, by its word or for
  /// this build's skips.
  Future<bool> _isRefused(String workoutId, String uid) async {
    final refused = {
      ...await _remote.counted(_refusedKind, uid),
      ...await _remote.counted(_skipRefusedKind, uid),
    };
    return refused.contains(workoutId);
  }

  /// [workout]'s create.
  ///
  /// A create the server already holds the id of changes nothing there and
  /// answers its old copy: that is an unsent *edit*, and stored it would undo
  /// the edit and call it sent (#801). So an ignored create is followed by the
  /// edit it was. Without [_replay] there is no telling the two apart, and the
  /// create's answer is taken as it always was.
  Future<Workout> _create(Workout workout) async {
    final replay = _replay;
    if (replay == null) return _remoteService.saveWorkout(workout);
    final Workout row;
    final bool created;
    try {
      (:row, :created) = await replay(workout);
    } on Object catch (error) {
      // a 2xx this build couldn't read: taken, but whether as a create or as
      // a row already there is unknown. The edit goes after it: one already
      // had is still owed, and a create sent again as an edit lands once
      if (!_remote.landedUnread(error)) rethrow;
      return _remoteService.editWorkout(workout);
    }
    if (created) return row;
    return _remoteService.editWorkout(workout);
  }

  /// Told that the server refused [workout] as it is (#917): it stays the
  /// device's, kept and shown, and goes again only once it is written again.
  /// Once. Set by the app; answers whether it was said, and one said before
  /// it is set, or that couldn't be, is told then.
  bool Function(Workout workout)? get onWorkoutRefused => _onWorkoutRefused;
  set onWorkoutRefused(bool Function(Workout workout)? tell) {
    _onWorkoutRefused = tell;
    if (tell != null) {
      final waiting = [..._untold];
      _untold
        ..clear()
        ..addAll(waiting.where((each) => !each()));
    }
  }

  bool Function(Workout workout)? _onWorkoutRefused;

  /// Whether the app tells the user of a refused workout ([onWorkoutRefused])
  /// (#917): set where it is wired, before its teller is up, so a refusal
  /// at launch waits for it. Without, a refusal is never kept, as nobody
  /// would ever hear of it: the workout stays owed, and is sent again.
  bool hearsRefusals = false;

  /// What was to be told before anyone could hear it.
  final _untold = <bool Function()>[];

  void _say(bool Function() tell) {
    if (!tell()) _untold.add(tell);
  }

  /// How many times each workout was written on the device: an answer from
  /// the server for an earlier write must not land over a later one. Never
  /// cleared, so a number is never handed out twice for one workout.
  final _writes = <String, int>{};

  int _wrote(String workoutId) {
    _touched(workoutId);
    // written again: a refusal nobody heard was of the copy before
    _unheard.remove(workoutId);
    return _writes[workoutId] = (_writes[workoutId] ?? 0) + 1;
  }

  /// How many times each workout was changed in memory, by a write here or
  /// by a copy taken in (an answer, the feed, a heal): a read of the mirror
  /// or the server asked for before is older than it ([_asked],
  /// [_writtenSince]). Never cleared.
  final _touches = <String, int>{};

  void _touched(String workoutId) => _touches[workoutId] = (_touches[workoutId] ?? 0) + 1;

  /// Every row's [_touches] as a read is asked for.
  Map<String, int> _asked() => {..._touches};

  /// Every row's [_writes] as a read of the server is asked for: a read
  /// job never lands between a send and its answer, so only a write here
  /// since stands over what it brings ([_writtenHereSince]).
  Map<String, int> _writtenAt() => {..._writes};

  /// Whether [workoutId] was written here since [writtenAt] ([_writtenAt]).
  bool _writtenHereSince(String workoutId, Map<String, int> writtenAt) {
    return (_writes[workoutId] ?? 0) != (writtenAt[workoutId] ?? 0);
  }

  bool _isLast(String workoutId, int written) => _writes[workoutId] == written;

  /// Puts [workout], one that already happened, into this user's history: a
  /// workout logged after the fact (#530) rather than lived through. It was
  /// never the active workout, so the one in progress, if any, is left exactly
  /// as it was, and nothing a live session runs (the clock, rest, the lock
  /// screen, the watch) hears of it.
  ///
  /// It lands as a finish does, through [saveWorkout]: the mirror, the server
  /// for an account (an anonymous session keeps it for [syncPendingWorkouts]),
  /// and every reader of [historyRevision]. Returns it as it ended up.
  ///
  /// Only what was done goes in: see [LoggedAfter.keepDone]. [plan] is what a
  /// program's session was asked to be, kept and sent as [startWorkout]'s is.
  Future<Workout> logWorkout(Workout workout, {WorkoutPlan? plan}) async {
    assert(workout.end != null, 'A workout logged after the fact has ended');
    assert(workout.id != _activeWorkoutId, 'The active workout finishes, it is not logged');
    workout.keepDone();
    final saved = await saveWorkout(workout, plan: plan);
    // counted after the save, as a finish is: what history holds
    analytics?.workoutLogged(
      exerciseCount: saved.length,
      setCount: saved.expand((exercise) => exercise).length,
      durationMin: saved.duration?.inMinutes ?? 0,
    );
    return saved;
  }

  /// Sends whatever the device owes the server: each finished workout it
  /// holds unconfirmed, each delete owed, and the plans behind them, as jobs
  /// of the worker, which is woken first: whoever asks may know the server is
  /// back. Answers once the worker has nothing it can run now. Nothing is
  /// ever deleted here: the server keeps the id it is sent, so a confirmed
  /// copy lands on the row it came from.
  Future<void> syncPendingWorkouts() async => _sentOwed(await _queueOwed());

  /// [_queueOwed]'s sends, landed or let go, and what they wrote said.
  Future<void> _sentOwed(({String id, bool any, Future<void> planning})? queued) async {
    if (queued == null) return;
    await _worker.settled;
    await queued.planning;
    if (userId == queued.id && queued.any) _historyWritten();
  }

  /// What the device owes the server, queued as jobs of the worker, which is
  /// woken first: answers once it is queued, never waiting on the network.
  /// Null when nothing is asked.
  Future<({String id, bool any, Future<void> planning})?> _queueOwed() async {
    if (!_remote.allowed) return null;
    if (userId case String id) {
      _worker.wake();
      final asked = _asked();
      final local = await _localService.getWorkoutHistory(id);
      if (local != null) _merge(local, asked, id);
      if (userId != id) return null;
      final pending = [
        for (final workout in _workouts.values)
          if (workout.isCompleted && _owedHere.contains(workout.id)) workout.id,
      ];
      for (final workoutId in pending) {
        unawaited(_queueSend(workoutId));
      }
      // the moves of stripped copies held while the remote leg was closed
      for (final workoutId in [..._stripMoves.keys]) {
        unawaited(_sendStripMove(workoutId, id).catchError((Object _) {}));
      }
      final owed = _owed;
      if (owed != null) {
        for (final workoutId in await owed.owedWorkoutDeletes(id)) {
          if (userId != id) return null;
          unawaited(_queueDelete(workoutId));
        }
      }
      // its store read first: the plans' jobs queued before settling is
      // waited for
      final planning = _queuePlans();
      return (id: id, any: pending.isNotEmpty, planning: planning);
    }
    return null;
  }

  /// The edit lands in memory and the mirror first, owed to the server
  /// (#916): an app killed while the request is out keeps it, and
  /// [syncPendingWorkouts] sends it if this one doesn't land.
  Future<void> editWorkout(Workout workout) async {
    analytics?.workoutEdited(field: .sets);
    final uid = userId;
    _workouts[workout.id] = workout;
    _owedHere.add(workout.id);
    // a time move still to go is the edit's to carry now: owed whole, the
    // move's echo lands only its times, never the edit's rest over it
    if (_timesBefore[workout.id] case final before?) {
      _timesBefore[workout.id] = (start: before.start, end: before.end, pauses: before.pauses, owedBefore: true);
    }
    _wrote(workout.id);
    notifyListeners();

    // The one empty copy that is authoritative: the user took every set out.
    // The mirror keeps a workout's exercises whenever a copy arrives without
    // any — that is what stops a shallow payload stripping it
    // (heart-of-yours#85) — so an edit that emptied it has to say so by
    // dropping the row, children and all, before the empty one is written.
    // in the row's order of mirror writes (docs/owed-writes.md, rule 2)
    await _mirror([workout.id], () async {
      if (uid != null && !_carriesDetail(workout)) {
        await _localService.deleteWorkout(workout.id);
        // the session's still: the next one's mirror takes none of it
        if (userId != uid) return;
      }
      await _storeLocally(workout, uid);
    });
    // written here again: what was counted of it before is past
    if (uid == null || userId != uid) return;
    await _forgetCounts(workout.id, uid);
    if (_remote.allowed && userId == uid) _queueSend(workout.id, written: true);
  }

  /// Writes an edit to a finished workout that the server has not seen: the
  /// row unsynced, a local truth still owed to a server, whenever there is an
  /// account to owe it to.
  ///
  /// Through the owed store's own write where there is one, which keeps every
  /// set as it stands, unticked ones too: History's editor keeps them. A
  /// finish's write, the fallback, drops them.
  /// [workout], written here, into [uid]'s mirror, owed: never the
  /// session's that came after it.
  Future<void> _storeLocally(Workout workout, String? uid) async {
    if (uid case String id when userId == id) {
      switch (_owed) {
        case final LocalOwedWorkoutService owed:
          await owed.oweWorkoutEdit(workout, id);
        case null:
          await _localService.finishWorkout(workout, id);
      }
    }
    _historyWritten();
  }

  /// Moves a finished workout's [start] and/or [end]. The mirror's copy is
  /// edited in place and shown at once (#916), owed to the server; the
  /// dedicated times PATCH follows behind, and its copy replaces this one
  /// when it lands. One that doesn't land stays owed: the row is unsynced, and
  /// [syncPendingWorkouts] sends the whole workout, its times with it.
  ///
  /// Returns the workout as the device now holds it, or null if nothing was
  /// requested or there is no such workout here.
  ///
  /// A copy the mirror holds stripped (#85), whose sets only the server has,
  /// is never written here as the device's truth: an empty one owed would wipe
  /// them there. It waits for the PATCH, as it always did.
  Future<Workout?> editWorkoutTimes(String workoutId, {DateTime? start, DateTime? end}) async {
    analytics?.workoutEdited(field: .times);
    if (start == null && end == null) return null;
    final uid = userId;
    if (_workouts[workoutId] case final Workout held when _isStripped(held) && uid != null) {
      // the move kept with the row, never in the job: one made before the
      // job runs goes with it (rule 1)
      final asked = _stripMoves[workoutId];
      _stripMoves[workoutId] = (start: start ?? asked?.start, end: end ?? asked?.end);
      _stripMoved[workoutId] = (_stripMoved[workoutId] ?? 0) + 1;
      // a stripped copy is never owed: a PUT of it would send no exercises.
      // The move is held as a PATCH until one lands, shown here at once; with
      // the remote leg closed (a launch before sign-in is done), sent once it
      // opens
      if (start != null) held.start = start;
      if (end != null) held.end = end;
      notifyListeners();
      if (!_remote.allowed) return held;
      try {
        await _sendStripMove(workoutId, uid);
      } on JobStillGoing {
        // still out: what the device holds now, the server's times to come
        return _workouts[workoutId];
      }
      return _stripAnswers[workoutId] ?? _workouts[workoutId];
    }
    final workout = _workouts[workoutId];
    if (workout == null || uid == null) return null;
    // as the server last had it, should it refuse the move, and whether a
    // fuller write of it was owed then, which stays owed when the PATCH
    // lands. The first move's: later ones before it lands go with it
    _timesBefore[workoutId] ??= (
      start: workout.start,
      end: workout.end,
      pauses: workout.pauses,
      owedBefore: _owedHere.contains(workoutId),
    );
    // the ends moved, kept with the row: the PATCH sends those alone, never
    // an end moved elsewhere put back
    final moved = _movedEnds[workoutId];
    _movedEnds[workoutId] = (
      start: start != null || (moved?.start ?? false),
      end: end != null || (moved?.end ?? false),
    );
    if (start != null) workout.start = start;
    if (end != null) workout.end = end;
    // what the server does to a PATCH that moves either end
    if (workout.end case DateTime end) {
      workout.pauses = _clipPauses(workout.pauses, workout.start, end);
    }
    _wrote(workoutId);
    _owedHere.add(workoutId);
    await _mirror([workoutId], () => _storeLocally(workout, uid));
    if (userId != uid) return null;
    await _forgetCounts(workoutId, uid);
    if (!_remote.allowed || userId != uid) return workout;
    _worker.wake();
    unawaited(
      _attempt(
        workoutId,
        _worker.enqueue(
          'times:$workoutId',
          (session) => _patchTimes(workoutId, uid, session),
          row: workoutId,
          fresh: true,
        ),
      ),
    );
    return workout;
  }

  /// Which ends of each workout's times were moved here and not yet sent
  /// ([editWorkoutTimes]).
  final _movedEnds = <String, ({bool start, bool end})>{};

  /// [workoutId]'s time move let go: landed, refused, or gone with it.
  void _forgetTimes(String workoutId) {
    _timesBefore.remove(workoutId);
    _movedEnds.remove(workoutId);
  }

  /// The time moves of stripped copies not yet sent ([editWorkoutTimes]),
  /// read by their job when it runs.
  final _stripMoves = <String, ({DateTime? start, DateTime? end})>{};

  /// What the last move of each stripped copy came to: the copy as it is
  /// now, or null when the server didn't take it.
  final _stripAnswers = <String, Workout?>{};

  /// What the server last had of each workout whose time move is owed, and
  /// whether a fuller write of it was owed then ([editWorkoutTimes]).
  final _timesBefore = <String, ({DateTime start, DateTime? end, List<WorkoutPause> pauses, bool owedBefore})>{};

  /// [workoutId]'s times to the server, as the device holds them when the
  /// job runs: never a move carried in the job, so a second move made before
  /// it ran goes with the first.
  Future<JobOutcome> _patchTimes(String workoutId, String uid, SyncSession session) async {
    if (!_remote.allowed) return .offline;
    final workout = _workouts[workoutId];
    final before = _timesBefore[workoutId];
    if (!session.current || workout == null || before == null) return .done;
    // read and counted as it goes, nothing awaited between
    final written = _writes[workoutId] ?? 0;
    // the ends moved here, as the device holds them now; none other
    final moved = _movedEnds[workoutId];
    final start = (moved?.start ?? false) ? workout.start : null;
    final end = (moved?.end ?? false) ? workout.end : null;
    Workout patched;
    try {
      patched = await _remoteService.patchWorkout(workoutId, start: start, end: end);
      _worker.heard();
    } on Object catch (error, stacktrace) {
      if (!session.current) return .done;
      if (!_remote.landedUnread(error)) return _patchFailed(workoutId, uid, written, error, stacktrace, before: before);
      // a 2xx this build couldn't read: the server moved them, as sent. Said
      // once
      onError?.call(error, stacktrace: stacktrace);
      patched = _landed(workout);
    }
    if (!session.current) return .done;
    await _patched(workoutId, patched, uid, written, owedBefore: before.owedBefore);
    return .done;
  }

  Future<JobOutcome> _patchFailed(
    String workoutId,
    String uid,
    int written,
    Object error,
    StackTrace stacktrace, {
    required ({DateTime start, DateTime? end, List<WorkoutPause> pauses, bool owedBefore}) before,
  }) async {
    // a 404 of one the server has yet to have is expected: owed, and the
    // next sync sends the whole workout, its times with it, unreported
    if (_remote.isGone(error) && !_onServer.contains(workoutId)) {
      _forgetTimes(workoutId);
      return .done;
    }
    // nothing reached the server, or it may pass: held, the server's times
    // as they were, and tried again
    switch (_remote.owedAnswerOf(error)) {
      case .offline:
        return .offline;
      case .later:
        if (_reportedTimes.add(workoutId)) onError?.call(error, stacktrace: stacktrace);
        return .later;
      // this build's own failure: the same at every try, held for the next
      // sync, which sends the whole workout, its times with it
      case .skip:
        if (_reportedTimes.add(workoutId)) onError?.call(error, stacktrace: stacktrace);
        return .parked;
      case .refused:
        onError?.call(error, stacktrace: stacktrace);
    }
    // refused: the server's word on the times stands, and the move is
    // taken back rather than owed for ever
    // taken back only if nothing was written of it since: checked and taken
    // back in one step, the mirror after
    final now = _workouts[workoutId];
    if (!_isLast(workoutId, written) || now == null) return .done;
    _forgetTimes(workoutId);
    now
      ..start = before.start
      ..end = before.end
      ..pauses = before.pauses;
    _wrote(workoutId);
    // nothing else of it owed before the move: it is the server's copy
    // again, synced, never a whole workout owed over edits made elsewhere
    if (!before.owedBefore) {
      _owedHere.remove(workoutId);
      await _mirrorFromJob([workoutId], () => _localService.storeWorkoutHistory([now], uid));
      // taken back in the mirror: heard, as any write of it is (#950)
      if (userId == uid) _historyWritten();
      return .done;
    }
    await _mirrorFromJob([workoutId], () => _storeLocally(now, uid));
    return .done;
  }

  /// [patched], the server's answer to moving [workoutId]'s times, applied if
  /// [written] is still its last write: checked and applied in one step, the
  /// mirror after.
  Future<void> _patched(String workoutId, Workout patched, String uid, int written, {required bool owedBefore}) async {
    final held = _workouts[workoutId];
    if (held == null) return;
    // moved again since: the server has these, and the next move's job
    // sends the newer
    if (!_isLast(workoutId, written)) {
      _timesBefore[workoutId] = (
        start: patched.start,
        end: patched.end,
        pauses: patched.pauses,
        owedBefore: owedBefore,
      );
      return;
    }
    _forgetTimes(workoutId);
    // the times are the server's now, but an edit of the sets owed before
    // them is not: only the times are taken from the echo, the row stays
    // owed, and the next sync sends it whole
    if (owedBefore) {
      _touched(workoutId);
      held
        ..start = patched.start
        ..end = patched.end
        ..pauses = patched.pauses;
      _historyWritten();
      return;
    }
    _absorb([patched]);
    await _mirrorFromJob([workoutId], () => _localService.storeWorkoutHistory([patched], uid));
    // heard once the mirror holds it (#950)
    if (userId == uid) _historyWritten();
  }

  /// The times of a stripped copy, the server's way: its answer replaces it.
  /// [workoutId]'s held time move ([_stripMoves]) as a PATCH, a job the
  /// editor waits on, as on a read: never held by a stop over what is owed,
  /// and the user acting is a moment to try. Fresh: after one of it out,
  /// never joined to it. Past the deadline it throws [JobStillGoing], its
  /// answer applied as it lands, never sent twice.
  Future<void> _sendStripMove(String workoutId, String uid) {
    _worker.wake();
    return _worker.enqueue(
      'patch:$workoutId',
      (session) async {
        final move = _stripMoves[workoutId];
        if (move == null) return .done;
        final moved = _stripMoved[workoutId];
        final (answer, outcome) = await _patchStripped(workoutId, uid, session, start: move.start, end: move.end);
        if (!session.current) return .done;
        // held until one lands, or is refused: moved again meanwhile, the
        // newer goes after it
        final newer = _stripMoved[workoutId] != moved;
        if (outcome == .done && !newer) {
          _stripMoves.remove(workoutId);
          _stripMoved.remove(workoutId);
        }
        _stripAnswers[workoutId] = answer;
        return switch ((outcome, newer)) {
          (.done, true) => .again,
          _ => outcome,
        };
      },
      row: workoutId,
      fresh: true,
      onDeadline: .carriesOn,
    );
  }

  /// How many times each stripped copy's times were moved here ([_stripMoves]).
  final _stripMoved = <String, int>{};

  /// [workoutId]'s times PATCHed: its copy as the device holds it after, and
  /// the job's outcome. Not reached, or an answer that may pass: held, and
  /// tried again. Refused: the move is let go, said once (done).
  Future<(Workout?, JobOutcome)> _patchStripped(
    String workoutId,
    String uid,
    SyncSession session, {
    DateTime? start,
    DateTime? end,
  }) async {
    if (!_remote.allowed) return (null, JobOutcome.offline);
    final Workout patched;
    try {
      patched = await _remoteService.patchWorkout(workoutId, start: start, end: end);
      _worker.heard();
    } catch (error, stacktrace) {
      final outcome = switch (_remote.owedAnswerOf(error)) {
        .offline => JobOutcome.offline,
        .later => JobOutcome.later,
        .skip => JobOutcome.parked,
        .refused => JobOutcome.done,
      };
      if (outcome != .offline) onError?.call(error, stacktrace: stacktrace);
      return (_workouts[workoutId], outcome);
    }
    if (!session.current || !_workouts.containsKey(workoutId)) return (null, JobOutcome.done);
    // checked and taken in one step, the mirror after
    _wrote(workoutId);
    _absorb([patched]);
    await _mirrorFromJob([workoutId], () => _localService.storeWorkoutHistory([patched], uid));
    // heard once the mirror holds it (#950): a move across a week moves the
    // week it is counted in only then
    if (userId == uid) _historyWritten();
    return (_workouts[workoutId], JobOutcome.done);
  }

  Future<void> cancelActiveWorkout() async {
    stopwatch.clear();
    // Both read off the workout that is about to be removed, so they are taken
    // while there is still something to read.
    analytics?.workoutCancelled(
      hadContent: activeWorkoutHasContent,
      exerciseCount: activeWorkout?.length ?? 0,
    );
    _edited.clear();
    _pausedAt = null;
    if (_activeWorkoutId case String id) {
      _workouts.remove(id);
      try {
        await _localService.deleteWorkout(id);
        // gone here: owed, and the server told behind it (#916)
        if (userId case final String uid) {
          // an anonymous session owes the server nothing: its store goes
          // up whole
          if (_remote.account) {
            await _owed?.oweWorkoutDelete(id, uid);
            if (userId == uid) unawaited(_queueDelete(id));
          }
        }
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
      }
    }
    _activeWorkoutId = null;
    _latestMarkedSet = null;
    notifyListeners();
  }

  /// [workoutId]'s delete, gone here already. Done when it lands, or the
  /// API's 404 of it; anything else, the gateway's 404 among it, a refusal
  /// or this build's own failure, is owed (#801): noted in the store, kept
  /// out of every page that still lists the workout, and sent again. A delete
  /// never gives up: let go, the workout would come back with the next read.
  /// One refused, or skipped three launches, is reported once and stays owed;
  /// one with no answer, or one the server keeps failing, once a launch.
  Future<JobOutcome> _sendDelete(String workoutId, SyncSession session) async {
    final uid = userId;
    if (uid == null) return .done;
    final owed = _owed;
    if (!_remote.allowed) {
      // an account whose server is closed to it for now (a token on its
      // way, a replay running): owed, or the workout comes back with the
      // next read. An anonymous session owes nothing
      if (_remote.account) await owed?.oweWorkoutDelete(workoutId, uid);
      return .offline;
    }
    try {
      await _remoteService.deleteWorkout(workoutId);
      _worker.heard();
    } on Object catch (error, stacktrace) {
      // owed to the session it was made in, whatever came since
      if (!_remote.landedUnread(error)) {
        final answer = await _remote.owedAnswerFor(error, kind: _owedDeleteKind, rowId: workoutId, userId: uid);
        final spent = answer == .refused && _remote.owedAnswerOf(error) == .skip;
        final done = answer == .refused && _remote.isGone(error) && !spent;
        if (!done) {
          await owed?.oweWorkoutDelete(workoutId, uid);
          if (!session.current) return .done;
          switch (answer) {
            case .refused:
              if (await _remote.firstTime(kind: _deleteSpentKind, rowId: workoutId, userId: uid)) {
                onError?.call(error, stacktrace: stacktrace);
              }
              // owed: the next sync asks again, once
              return .parked;
            case .later:
              // said once a launch: the same answer comes at every pass
              if (_reportedDeletes.add(workoutId)) onError?.call(error, stacktrace: stacktrace);
              return .later;
            // this build's own failure, the same at every try: held for the
            // next sync, owed
            case .skip:
              if (_reportedDeletes.add(workoutId)) onError?.call(error, stacktrace: stacktrace);
              return .parked;
            case .offline:
              if (_reportedDeletes.add(workoutId)) onError?.call(error, stacktrace: stacktrace);
              return .offline;
          }
        }
      } else {
        // a 2xx this build couldn't read: done, as one it could. Said once
        onError?.call(error, stacktrace: stacktrace);
      }
    }
    await _remote.answered(kind: _owedDeleteKind, rowId: workoutId, userId: uid);
    await _remote.answered(kind: _deleteSpentKind, rowId: workoutId, userId: uid);
    await _forgetCounts(workoutId, uid);
    await owed?.settleWorkoutDelete(workoutId, uid);
    return .done;
  }

  /// Forgets [workoutId] here, on the device, then on the server. A device
  /// that refuses keeps it: it comes back to memory as it was, and the error
  /// goes to the caller to say so.
  Future<void> deleteWorkout(String workoutId) async {
    final uid = userId;
    // an answer for a write still out must not bring it back
    _wrote(workoutId);
    final removed = _workouts.remove(workoutId);
    final wasOwed = _owedHere.remove(workoutId);
    final images = _progress.where((image) => image.workoutId == workoutId).toList();
    _progress.removeWhere((image) => image.workoutId == workoutId);
    try {
      await _mirror([workoutId], () => _localService.deleteWorkout(workoutId));
    } catch (_) {
      // back as it was, for the session it was deleted in only
      if (userId == uid) {
        if (removed != null) _workouts[workoutId] = removed;
        if (wasOwed) _owedHere.add(workoutId);
        _progress.addAll(images);
        _historyWritten();
      }
      rethrow;
    }
    _historyWritten();
    if (userId != uid || uid == null) return;
    // owed in the mirror as it is made, for an account: a session that ends
    // before the worker reaches it still owes it (docs/owed-writes.md)
    // A mirror that won't keep the mark costs the delete nothing: it is
    // reported, and goes this session all the same
    if (_remote.account) {
      try {
        await _owed?.oweWorkoutDelete(workoutId, uid);
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
      }
    }
    // an anonymous session owes the server nothing: its store goes up whole
    if (userId != uid || !_remote.account) return;
    _worker.wake();
    // in place of a send of it still queued; one out goes first, its answer
    // applied to nothing. Never waited on: the delete is the device's now,
    // and the server's in the worker's time
    unawaited(_queueDelete(workoutId));
  }

  Future<void> startExercise(Exercise exercise) async {
    if (activeWorkout case Workout workout) {
      final starter = workout.add(exercise)..note = _noteFor?.call(exercise.id);
      return _heard(_localService.startExercise(workout.id, starter));
    }
  }

  /// Puts [exercise] in [slot]'s place (#349): an open slot takes any exercise
  /// of its pattern. The plan moves across, set by set (types, targets) with
  /// the slot's rest, group and totals; what was typed stays behind, being of
  /// the other exercise. Only before a set of [slot] is ticked: after that the
  /// slot holds what was done.
  Future<void> replaceExercise(WorkoutExercise slot, Exercise exercise) async {
    final workout = activeWorkout;
    if (workout == null || !workout.contains(slot) || slot.isStarted) return;
    final sets = [
      for (final set in slot)
        // a side planned is kept where the new exercise has sides to speak of
        switch (ExerciseSet(exercise, setType: set.setType, target: set.target)) {
          final moved when exercise.oneSided && set.sides != .both => moved..sides = set.sides,
          final moved => moved,
        },
    ];
    final replacement = WorkoutExercise(starter: sets.first)
      ..note = _noteFor?.call(exercise.id)
      ..rest = slot.rest
      ..superset = slot.superset
      ..pattern = slot.pattern
      ..totalReps = slot.totalReps;
    for (final set in sets.skip(1)) {
      replacement.add(set);
    }
    if (slot.any(stopwatch.isTiming)) stopwatch.clear();
    workout
      ..append(replacement)
      ..swap(replacement, slot)
      ..remove(slot);
    notifyListeners();
    await _localService.removeExercise(slot);
    await _localService.startExercise(workout.id, replacement);
    // the targets, which a started exercise's rows do not take
    await Future.wait(replacement.map(_localService.storeMeasurements));
    await _saveExerciseOrder(workout);
  }

  /// The user typed a measurement into [set]. See [_edited].
  void markEdited(ExerciseSet set) => _edited.add(set.id);

  Future<void> setNote(WorkoutExercise exercise, String? note) async {
    if (!(activeWorkout?.contains(exercise) ?? false)) return;
    await _persistNote?.call(exercise.id, note);
    exercise.note = note;
    notifyListeners();
  }

  /// The note on the whole active workout (#235): trimmed, blank is none.
  /// Stored on the device; the finish carries it to the server with the rest.
  Future<void> setWorkoutNote(String? value) async {
    final workout = activeWorkout;
    if (workout == null) return;
    final note = switch (value?.trim()) {
      null || '' => null,
      final text => text,
    };
    // the server counts code points, not UTF-16 units
    if (note != null && note.runes.length > Workout.maxNoteLength) throw ArgumentError('Note too long');
    await _persistWorkoutNote?.call(workout.id, note);
    workout.note = note;
    notifyListeners();
  }

  void _forExercise(WorkoutExercise exercise, void Function(WorkoutExercise) action, {bool notifies = true}) {
    activeWorkout?.where((each) => each == exercise).forEach(action);
    if (notifies) {
      notifyListeners();
    }
  }

  /// adds a new set to this exercise
  /// tries to copy the previous set
  /// or makes an empty one
  Future<void>? addSet(WorkoutExercise exercise) {
    // a plain set, whatever the last one was: a warm-up is not what comes
    // after a warm-up (Strong and Hevy agree)
    final set = switch (exercise.lastOrNull) {
      ExerciseSet last => last.copy()..setType = .normal,
      null => ExerciseSet(exercise.exercise),
    };
    _forExercise(exercise, (each) => each.add(set), notifies: false);
    return _heard(_localService.addSet(exercise, set));
  }

  /// Adds a drop to the effort [set] is part of (#614): after its last drop,
  /// with that one's load to retype, and unticked.
  Future<void> addDrop(WorkoutExercise exercise, ExerciseSet set) async {
    final workout = activeWorkout;
    if (workout == null || !workout.contains(exercise)) return;
    if (addDropTo(exercise, set) case (:final drop, :final after)) {
      // the store hears before the listeners do: they read it back (#842)
      await _heard(_rewrite(exercise, [drop], after));
    }
  }

  /// Writes [added] to [exercise], then each of [after] again behind them:
  /// the device reads an exercise's sets back in the order they were written.
  Future<void> _rewrite(WorkoutExercise exercise, List<ExerciseSet> added, List<ExerciseSet> after) async {
    final writes = [
      for (final set in added) _localService.addSet(exercise, set),
      for (final set in after) ...[_localService.removeSet(set), _localService.addSet(exercise, set)],
    ];
    await Future.wait(writes);
  }

  /// Puts [sets] before every other set of [exercise] as warm-ups (#158): the
  /// ramp to its first working set. Afterwards each is a warm-up like one
  /// marked by hand, to edit or remove.
  ///
  /// The device reads an exercise's sets back in the order they were written,
  /// and the server in the order they started, so the warm-ups start just
  /// before the first set and the sets already there are written again after
  /// them.
  Future<void> addWarmups(WorkoutExercise exercise, Iterable<WarmupSet> sets) async {
    final workout = activeWorkout;
    if (workout == null || !workout.contains(exercise) || sets.isEmpty) return;
    final after = exercise.toList();
    final first = after.map((set) => set.start).fold(DateTime.timestamp(), (a, b) => b.isBefore(a) ? b : a);
    final count = sets.length;
    final warmups = [
      for (final (index, (:weight, :reps)) in sets.indexed)
        ExerciseSet(
          exercise.exercise,
          weight: weight,
          reps: reps,
          setType: .warmup,
          start: first.subtract(Duration(milliseconds: count - index)),
        ),
    ];
    after.forEach(exercise.remove);
    [...warmups, ...after].forEach(exercise.add);
    await _heard(_rewrite(exercise, warmups, after));
  }

  Future<void>? removeSet(WorkoutExercise exercise, ExerciseSet set) {
    if (stopwatch.isTiming(set)) stopwatch.clear();
    // out of the workout before the store is asked: a store that refuses
    // outright must not leave a row its list has already dismissed
    _forExercise(exercise, (each) => each.remove(set), notifies: false);
    _forgetTicked(set: set);
    return _heard(_localService.removeSet(set));
  }

  Future<void> removeExercise(WorkoutExercise exercise) async {
    if (exercise.any(stopwatch.isTiming)) stopwatch.clear();
    final workout = activeWorkout;
    workout?.remove(exercise);
    // a superset left with one member is no superset
    final regrouped = workout?.settle() ?? const {};
    _forgetTicked(exercise: exercise);
    await _heard(_localService.removeExercise(exercise));
    await _storePlans(regrouped);
  }

  /// Joins [exercise] and [neighbour] of the active workout in a superset
  /// (#159), or [exercise] into the one [neighbour] is in.
  Future<void> group(WorkoutExercise exercise, WorkoutExercise neighbour) async {
    final workout = activeWorkout;
    if (workout == null || !workout.contains(exercise) || !workout.contains(neighbour)) return;
    final changed = workout.group(exercise, neighbour);
    await _heard(_storePlans(changed));
  }

  /// Takes [exercise] of the active workout out of its superset (#159).
  Future<void> leaveGroup(WorkoutExercise exercise) async {
    final workout = activeWorkout;
    if (workout == null || !workout.contains(exercise)) return;
    final changed = workout.leave(exercise);
    await _heard(_storePlans(changed));
  }

  Future<void> _storePlans(Iterable<WorkoutExercise> exercises) async {
    if (_persistPlan case final persist?) await Future.wait(exercises.map(persist));
  }

  /// Ticks [set] [at] — now, unless it was ticked earlier than it arrived (a
  /// watch out of the phone's reach). Ticking a set is getting back to work, so
  /// a paused workout resumes then (#134).
  Future<void>? markSetAsComplete(WorkoutExercise exercise, ExerciseSet set, {DateTime? at}) {
    final ticked = at?.toUtc() ?? DateTime.timestamp();
    final resumed = switch (activeWorkout) {
      Workout workout when workout.any((each) => each.contains(set)) => _closePause(workout, ticked),
      _ => false,
    };
    if (stopwatch.isTiming(set)) stopwatch.clear();
    set
      ..isCompleted = true
      ..completedAt = ticked;
    _latestMarkedSet = (exercise, set);
    final stored = _localService.markSetAsComplete(set);
    notifyListeners();
    if (!resumed) return stored;
    return Future.wait([stored, _storePauses()]);
  }

  Future<void>? markSetAsIncomplete(WorkoutExercise exercise, ExerciseSet set) {
    set
      ..isCompleted = false
      ..completedAt = null;
    return _heard(_localService.markSetAsIncomplete(set));
  }

  /// Stops the active workout's clock [at] — now, unless the pause was decided
  /// earlier than it arrived (a watch out of the phone's reach). Nothing to
  /// stop while paused already, and nothing past [Workout.maxPauses], which
  /// the server would refuse along with the whole workout.
  Future<void> pause({DateTime? at}) async {
    final workout = activeWorkout;
    if (workout == null || !canPause) return;

    // never inside the last pause, nor before the workout began: pauses that
    // overlap are refused too. Nor before the last tick: a pause decided on a
    // watch out of reach arrives late, and a set ticked since was work
    final from = [
      at?.toUtc() ?? DateTime.timestamp(),
      workout.start,
      ...workout.pauses.map((pause) => pause.end),
      ?lastTickedAt,
    ].reduce((a, b) => a.isAfter(b) ? a : b);

    _pausedAt = from;
    notifyListeners();
    // a set being timed stops with the workout; resuming leaves it to the
    // user, who may not be back at that set
    await Future.wait([_storePauses(), stopwatch.pause()]);
  }

  /// Starts the active workout's clock again [at], keeping the pause among the
  /// workout's own — they are what its duration leaves out.
  Future<void> resume({DateTime? at}) async {
    final workout = activeWorkout;
    if (workout == null || !isPaused) return;
    // a pause that never lasted (begun at a skewed watch's later clock) is
    // not kept, but the clock runs again all the same
    if (!_closePause(workout, at?.toUtc() ?? DateTime.timestamp())) _pausedAt = null;
    notifyListeners();
    await _storePauses();
  }

  /// Ends the open pause at [at], if there is one and [at] comes after it, and
  /// says whether it did. A pause that never lasted is not kept: the server
  /// refuses one that ends where it starts.
  bool _closePause(Workout workout, DateTime at) {
    final from = _pausedAt;
    if (from == null || !at.isAfter(from)) return false;
    workout.pauses.add(WorkoutPause(start: from, end: at));
    _pausedAt = null;
    return true;
  }

  /// Errors go to [onError]: a pause is taken on a tap or a watch command, and
  /// nobody up the call awaits it.
  Future<void> _storePauses() async {
    if (activeWorkout case Workout workout) {
      try {
        await _persistPauses?.call(workout.id, workout.pauses, _pausedAt);
      } catch (error, s) {
        onError?.call(error, stacktrace: s);
      }
    }
  }

  Future<DateTime?> _restorePause(String workoutId) async {
    try {
      return await _pausedAtOf?.call(workoutId);
    } catch (error, s) {
      onError?.call(error, stacktrace: s);
      return null;
    }
  }

  /// Stores what [set] already holds — a row's own typing, which wrote the
  /// value into the set before calling. And says so (#282): the row is not
  /// the only one showing the set — the watch and the lock screen show the set
  /// up next, and hear of a change only this way. The row itself follows
  /// `_syncFromSet`, which leaves a field being typed into alone.
  Future<void> storeMeasurements(ExerciseSet set) {
    return _heard(_localService.storeMeasurements(set));
  }

  /// Says a set changed once its [write] is with the store, never before
  /// (#842): whoever hears reads the store back (an exercise's records, the
  /// year's bests), and the store answers in the order it was asked. Told
  /// first, they read the set as it was, and showed it until the next change.
  Future<void> _heard(Future<void> write) {
    notifyListeners();
    return write;
  }

  /// Makes [set] a warm-up, a drop or a failure set, or a plain one again.
  ///
  /// Not an edit in [markEdited]'s sense: a type says what the set was, not
  /// what was lifted, so a template's prescribed set retyped still finishes
  /// as one the user never touched.
  Future<void> setSetType(ExerciseSet set, SetType type) {
    set.setType = type;
    return _heard(_localService.storeMeasurements(set));
  }

  /// Says which sides [set] did, on an exercise done one side at a time
  /// (#624): both, or the left or the right alone, which its volume then
  /// counts once. What was lifted, never why. Like a type, not a measurement
  /// edit ([markEdited]).
  Future<void> setSides(ExerciseSet set, SetSides sides) {
    set.sides = sides;
    return _heard(_localService.storeMeasurements(set));
  }

  /// Rates [set] (#234): 1–10 in half steps, or null to clear it. Like a type,
  /// a rating is not a measurement edit ([markEdited]).
  Future<void> setRpe(ExerciseSet set, double? rpe) {
    set.rpe = rpe;
    return _heard(_localService.storeMeasurements(set));
  }

  /// Sets [set]'s measurements — [weight] and [distance] metric, [duration]
  /// in seconds — from outside its row: the watch (#183), a column header's
  /// fill (#225). And says so: the row follows what it hears. A row's own
  /// typing writes the set itself and goes through [storeMeasurements].
  ///
  /// Counts as the user's edit ([markEdited]). A measurement not passed, or
  /// one the set does not take, is left as it was, as
  /// [ExerciseSet.setMeasurements] leaves it.
  Future<void> editSet(ExerciseSet set, {double? weight, int? reps, int? duration, double? distance}) {
    markEdited(set);
    set.setMeasurements(
      weight: weight ?? set.weight,
      reps: reps ?? set.reps,
      duration: duration ?? set.duration,
      distance: distance ?? set.distance,
    );
    return _heard(_localService.storeMeasurements(set));
  }

  /// Fills each measure [set] holds no value for from its target, at the
  /// target's lowest (#173): a tick on a ghost row takes the target as the set,
  /// and claims no more than the least it asked for. A value already there,
  /// typed or prescribed, stays; with nothing to fill this is no edit.
  Future<void> acceptTarget(ExerciseSet set) async {
    final target = set.target;
    if (target == null) return;
    num? missing(TargetMeasure measure, num? value) {
      return switch (value) {
        null => target[measure]?.min,
        _ => null,
      };
    }

    final weight = missing(.weight, set.weight);
    final reps = missing(.reps, set.reps);
    final duration = missing(.duration, set.duration);
    final distance = missing(.distance, set.distance);
    if ([weight, reps, duration, distance].every((each) => each == null)) return;
    await editSet(
      set,
      weight: weight?.toDouble(),
      reps: reps?.toInt(),
      duration: duration?.toInt(),
      distance: distance?.toDouble(),
    );
  }

  /// Places [toInsert] before [before]. The caller decides what "before" means
  /// for a given drop — see `WorkoutDetail._onDrop`, which resolves drag
  /// direction into this and [append].
  Future<void> swap(WorkoutExercise toInsert, WorkoutExercise before) async {
    if (activeWorkout case Workout workout) {
      workout.swap(toInsert, before);
      final regrouped = workout.settle(moved: toInsert);
      notifyListeners();
      await _saveExerciseOrder(workout);
      await _storePlans(regrouped);
    }
  }

  Future<void> append(WorkoutExercise exercise) async {
    if (activeWorkout case Workout workout) {
      workout.append(exercise);
      final regrouped = workout.settle(moved: exercise);
      notifyListeners();
      await _saveExerciseOrder(workout);
      await _storePlans(regrouped);
    }
  }

  /// An active workout is only pushed to the server once it's finished, so a
  /// reorder mid-workout survives a restart only if it's written locally.
  Future<void> _saveExerciseOrder(Workout workout) {
    return _localService.saveExerciseOrder(
      workout.map((each) => each.id).toList(),
      workout.id,
    );
  }

  Future<void>? renameWorkout(String name) async {
    activeWorkout?.name = name;
    if (activeWorkout case Workout workout) {
      _localService.updateWorkout(workoutId: workout.id, name: name);
    }
    notifyListeners();
  }

  Future<Workout?> _getActiveWorkout(String userId) async {
    try {
      return await _localService.getActiveWorkout(userId);
    } catch (error, s) {
      onError?.call(error, stacktrace: s);
      return null;
    }
  }

  Future<Iterable<Workout>?> _getRemoteHistory(String userId, {int pageSize = _historyPageSize, String? since}) async {
    if (!_remote.allowed) return null;
    try {
      final page = await _remoteService.getWorkouts(userId, pageSize: pageSize, since: since);
      _worker.heard();
      return page;
    } catch (error, s) {
      onError?.call(error, stacktrace: s);
      return null;
    }
  }

  Future<void> initHistory() async {
    if (userId case String id) {
      // a launch, a sign-in, a replay just closed: the server may be back
      _worker.wake();
      // each step reports its own failure and the next still runs: History
      // initializes whatever happened, and the chain behind it (previous sets,
      // stats, backfill) is never held back by one step it does not need.
      //
      // A read that lands after the session ended (#671) belongs to the last
      // one: the state has been cleared for the next, and nothing of it goes
      // back in. Every step checks the uid again once it has awaited.
      await _step(() async {
        final mirrorAsked = _asked();
        final local = await _localService.getWorkoutHistory(id);
        if (userId != id) return;
        _merge(local ?? const [], mirrorAsked, id);
      });
      if (userId != id) return;
      await _step(() async {
        final gallery = await _localService.getWorkoutGallery(userId: id);
        if (userId == id) _progress.addAll(gallery);
      });
      if (userId != id) return;
      // with no server to page from, the mirror is the whole history
      if (!_remote.allowed) _hasMoreHistory = false;
      // History shows what the device holds now, and the server's page
      // lands over it (#915): offline, or on a slow network, it never waits.
      // An empty mirror that has a server to ask is no answer yet, though: a
      // new device would say "no workouts" until the page came.
      if (_workouts.isNotEmpty || !_remote.allowed) _shown();
      notifyListeners();

      // the first page is out: an older one asked meanwhile would be this one
      _loadingMoreHistory = true;
      await _step(() async {
        if (!_remote.allowed) return;
        // a read of the worker's: nothing of the area lands while it is out
        await _worker.enqueue('page:${_readJobs++}', (session) async {
          // the gate as it runs (rule 4)
          if (!_remote.allowed) return .done;
          final asked = _writtenAt();
          final workouts = await _getRemoteHistory(id);
          if (workouts != null && session.current) {
            await _take(workouts, id, writtenAt: asked);
            _advanceHistory(workouts);
            _historyRevision++;
          }
          return .done;
        }, read: true);
      });
      if (userId != id) return;
      _loadingMoreHistory = false;
      _shown();

      // heal workouts stranded locally by an earlier failed network save
      // queued, never waited on: the launch waits on no send
      await _step(() async => unawaited(_sentOwed(await _queueOwed()).catchError(_reportOf)));
      if (userId != id) return;
      notifyListeners();

      // Without the remote leg there is nobody to ask: what follows waits
      // for an account, like every other remote call.
      if (!_remote.allowed) return;
      // the stripped copies healed first, queued before the feed's walk:
      // this can be a request per workout, and the list should not wait for
      // it. One pass at a time — History's own visit runs this too, and would
      // otherwise start a second over the same rows.
      final healing = _healing ??= _heal(id);
      // what changed since the last read, the whole history over: the page
      // above is where History's list starts, and says nothing of a workout
      // deleted elsewhere or changed further back (#885). Not awaited: a
      // first read walks the whole account, and neither the list nor what
      // reads the mirror after it should wait. [historyFollowed] says when
      // it lands, and whether it changed anything
      _followed = refreshHistory().catchError((Object error, StackTrace stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
        return false;
      });
      await healing;
    }
  }

  Future<void>? _healing;

  /// One heal pass, which lets go of [_healing] when it ends, unless a later
  /// session's pass holds it by then.
  Future<void> _heal(String id) {
    late final Future<void> heal;
    Future<void> healing() async {
      try {
        await _healStrippedHistory(id);
      } finally {
        if (identical(_healing, heal)) _healing = null;
      }
    }

    return heal = healing();
  }

  /// Follows the server's workout change feed from where this device left
  /// it (#885): coming back to the app, and opening History, where a workout
  /// logged, changed or deleted elsewhere — by their coach (#560), another
  /// device, or an assistant they connected (#801) — may be waiting. At most
  /// once in [freshFor], counted from the last read that landed, and one at
  /// a time. Paging is left where it was: the feed speaks for the whole
  /// history, not a page of it.
  ///
  /// Answers whether the history changed by it: a workout gained or lost, or
  /// one whose copy is different now (an edit made elsewhere). What reads the
  /// mirror need not read again for a read that only confirmed it.
  Future<bool> refreshHistory({DateTime? now, Duration freshFor = const Duration(minutes: 1)}) async {
    final at = now ?? DateTime.now();
    final last = _refreshedAt;
    if (last != null && at.difference(last) < freshFor) return false;
    final (id, feed) = (userId, _feed);
    if (id == null || feed == null || !_remote.allowed) return false;
    // coming back to the app: the server may be back
    _worker.wake();
    // taken now, so a second resume meanwhile doesn't read it again
    _refreshedAt = at;
    final (:read, :changed) = await (_following ??= _walk(feed, id));
    if (userId != id) return false;
    // not read: the next time back tries again
    if (!read) _refreshedAt = last;
    return changed;
  }

  DateTime? _refreshedAt;

  Future<({bool read, bool changed})>? _following;

  /// The read of the feed the last [initHistory] started; null before one.
  Future<bool>? _followed;

  /// Whether the read of the feed the last [initHistory] started changed the
  /// history, once it lands: what reads the mirror reads it again then. False
  /// at once when none was started.
  Future<bool> get historyFollowed => _followed ?? Future.value(false);

  /// One walk of the feed, which lets go of [_following] when it ends, unless
  /// a later session's walk holds it by then.
  Future<({bool read, bool changed})> _walk(LocalWorkoutFeedService feed, String id) {
    late final Future<({bool read, bool changed})> walk;
    walk = _follow(feed, id).whenComplete(() {
      if (identical(_following, walk)) _following = null;
    });
    return walk;
  }

  /// The most pages one read of the feed follows. A page holds up to a
  /// hundred changes, so a first read, from the beginning, takes five
  /// thousand at most and the next carries on from where it stopped.
  static const _feedPages = 50;

  /// How often the store may refuse one page of the feed before the page is
  /// taken workout by workout, so one that it will never take doesn't hold
  /// back every change after it.
  static const _refusalsBeforePiecewise = 3;

  /// How often the store refused the page after each place this session,
  /// keyed by the place ('' for the beginning).
  final _refusals = <String, int>{};

  /// Reads the feed page after page from the place kept for [id], takes each,
  /// and keeps the place past it, then asks again for the copies it found
  /// out of date. Answers whether a page was read at all, and whether the
  /// history changed.
  ///
  /// The place moves only past a page taken, so a read cut short carries on
  /// from there. Without a place the feed starts from the beginning: a first
  /// read is every workout the account has, and every one it deleted.
  ///
  /// A held row the server lost without a deletion (a database restored to an
  /// earlier point) is not dropped by a walk from the beginning that never
  /// lists it: the feed leaves out a workout whose last change committed
  /// while an older transaction was still running, and lists it at a later
  /// read, so "not listed" is not "gone", and dropping it would take the
  /// program steps it caused with it.
  ///
  /// Each page is a job of the worker's of its own, in the background lane:
  /// what a user waits on goes between two pages (docs/owed-writes.md,
  /// rule 3), and the gate is read as each runs (rule 4).
  Future<({bool read, bool changed})> _follow(LocalWorkoutFeedService feed, String id) async {
    var since = await feed.getWorkoutFeedCursor(id);
    var read = false;
    var changed = false;
    void change() => changed = true;
    // copies the store refused on this read: asked for at the next one
    final refused = <String>{};
    try {
      for (final _ in Iterable<void>.generate(_feedPages)) {
        if (userId != id) break;
        // whether the walk goes on to another page
        var going = false;
        await _worker.enqueue(
          'feed:${_readJobs++}',
          (session) async {
            if (!_remote.allowed || !session.current || userId != id) return .done;
            final WorkoutChangesPage page;
            // each row's write counter as the page was asked for (rule 1)
            final asked = _writtenAt();
            try {
              page = await _remoteService.getWorkoutChanges(since: since);
              _worker.heard();
            } catch (error, stacktrace) {
              if ((since, error) case (String(), ServerRefusal(status: 400, :final code))) {
                // a cursor the server gave and now refuses, it refuses at every
                // launch: the place goes, and the read starts over. A stale one is
                // from before the server's database moved, and is no fault
                if (code != 'stale_cursor') onError?.call(error, stacktrace: stacktrace);
                await feed.storeWorkoutFeedCursor(id, null);
                since = null;
                going = true;
                return .done;
              }
              onError?.call(error, stacktrace: stacktrace);
              return .done;
            }
            if (userId != id || !session.current) return .done;
            read = true;
            final place = since ?? '';
            try {
              await _apply(page, feed, id, changed: change, writtenAt: asked);
              _refusals.remove(place);
            } catch (error, stacktrace) {
              final refusals = (_refusals[place] ?? 0) + 1;
              _refusals[place] = refusals;
              // said once: the same page is refused the same way each time back
              if (refusals == 1) onError?.call(error, stacktrace: stacktrace);
              // not taken, so the place stays before it and the next read tries
              // again, until the page is taken a workout at a time
              if (refusals < _refusalsBeforePiecewise) return .done;
              refused.addAll(await _applyPiecewise(page, feed, id, changed: change, writtenAt: asked));
              _refusals.remove(place);
            }
            if (userId != id) return .done;
            final next = page.cursor;
            if (next != null && next != since) await feed.storeWorkoutFeedCursor(id, next);
            // no further page, or a server that says there is one where this one was
            going = page.hasMore && next != null && next != since;
            since = next;
            return .done;
          },
          read: true,
          background: true,
        );
        if (!going) break;
      }
      if (read && userId == id) await _rereadOutdated(feed, id, skip: refused, changed: change);
    } finally {
      // what was taken before anything threw is taken, and said
      if (changed && userId == id) _historyWritten();
    }
    return (read: read, changed: changed && userId == id);
  }

  /// Takes one [page] of the feed: a changed workout replaces the copy held,
  /// a deleted one goes, and one this build cannot read leaves the copy held
  /// as it is, marked out of date. What this device still owes the server
  /// outranks the page, as it does every page of history (#801): a workout
  /// with an unsent edit is neither replaced nor deleted, and a delete the
  /// server was owed is settled by the server's own. [changed] hears of each
  /// change as it is made, so one made before a throw still counts.
  Future<void> _apply(
    WorkoutChangesPage page,
    LocalWorkoutFeedService feed,
    String id, {
    required void Function() changed,
    required Map<String, int> writtenAt,
  }) async {
    final WorkoutChangesPage(:workouts, :deleted, :unread) = page;
    await _takeWhole(workouts, feed, id, changed: changed, writtenAt: writtenAt);
    await _dropDeleted(deleted.map((each) => each.id), feed, id, changed: changed, writtenAt: writtenAt);
    await _markUnread(unread, feed, id);
  }

  /// [_apply], a workout at a time, for a page the store keeps refusing: a
  /// copy it refuses is kept out of date, to be asked for at the next read,
  /// and a delete it refuses stays undone. The rest of the page goes in, and
  /// the place moves past it. Answers the copies refused.
  Future<Set<String>> _applyPiecewise(
    WorkoutChangesPage page,
    LocalWorkoutFeedService feed,
    String id, {
    required void Function() changed,
    required Map<String, int> writtenAt,
  }) async {
    final WorkoutChangesPage(:workouts, :deleted, :unread) = page;
    final refused = <String>{};
    for (final workout in workouts) {
      if (userId != id) return refused;
      try {
        await _takeWhole([workout], feed, id, changed: changed, writtenAt: writtenAt);
      } catch (_) {
        refused.add(workout.id);
        await feed.markWorkoutsOutdated([workout.id], id, retry: true);
      }
    }
    for (final each in deleted) {
      if (userId != id) return refused;
      try {
        await _dropDeleted([each.id], feed, id, changed: changed, writtenAt: writtenAt);
      } catch (_) {
        // reported with the page's first refusal
      }
    }
    await _markUnread(unread, feed, id);
    return refused;
  }

  /// Takes the feed's [copies] as they are: whole workouts, so one that
  /// arrives with no exercises had them all taken out elsewhere. The mirror
  /// keeps a row's exercises when a copy brings none (heart-of-yours#85), so
  /// such a row goes first, as for an edit here that empties one. Less what
  /// this device still owes the server, as [_take] leaves out; a copy taken
  /// settles its out-of-date mark, and only one taken does.
  Future<void> _takeWhole(
    Iterable<Workout> copies,
    LocalWorkoutFeedService feed,
    String id, {
    required void Function() changed,
    required Map<String, int> writtenAt,
  }) async {
    if (copies.isEmpty) return;
    final owed = await _owedIds(id);
    if (userId != id) return;
    // one a mirror write of is still going is asked again, never let go:
    // marked after memory is changed, nothing awaited before it (rule 1)
    final mirroring = copies.map((workout) => workout.id).where(_mirroring).toList();
    final taken = copies.where((workout) => !owed.contains(workout.id) && !_heldHere(workout.id)).toList();
    if (taken.isEmpty) {
      await _askAgain(mirroring, feed, id);
      return;
    }
    // one written here since the feed was asked for is the device's, and
    // stays. The rest are stored in one write
    // checked and taken in one step, the mirror after (rule 1)
    final settled = taken.where((workout) => !_writtenHereSince(workout.id, writtenAt)).toList();
    if (settled.isNotEmpty) {
      final differs = settled.any((workout) => _reads(_workouts[workout.id]) != _reads(workout));
      for (final workout in settled) {
        _touched(workout.id);
        _workouts[workout.id] = workout;
        _onServer.add(workout.id);
        _owedHere.remove(workout.id);
      }
      if (differs) changed();
      // what it throws is the page's: refused, it is taken again piecewise
      final storing = _mirror(settled.map((workout) => workout.id), () async {
        for (final workout in settled.where((workout) => !_carriesDetail(workout))) {
          await _localService.deleteWorkout(workout.id);
        }
        await _localService.storeWorkoutHistory(settled, id);
      });
      await storing;
    }
    if (userId != id) return;
    await _askAgain(mirroring, feed, id);
    await feed.settleOutdatedWorkouts(settled.map((workout) => workout.id), id);
    // one written here since stays the device's for now, and the server's
    // word on it is asked again ([_rereadOutdated]), never let go of
    await _askAgain(
      taken.map((workout) => workout.id).where((each) => !settled.any((done) => done.id == each)),
      feed,
      id,
    );
  }

  /// Marks [workoutIds] out of date, for a later read to ask the server of
  /// them again: what the feed said of each was not taken, a write made
  /// here since standing over it.
  Future<void> _askAgain(Iterable<String> workoutIds, LocalWorkoutFeedService feed, String id) async {
    final again = workoutIds.toList();
    if (again.isEmpty || userId != id) return;
    await feed.markWorkoutsOutdated(again, id, retry: true);
  }

  /// Drops the workouts the feed says were deleted, less one with an unsent
  /// edit here and the one in progress. A row only the store holds, one this
  /// build cannot read, counts as a change too: the mirror's totals had it.
  Future<void> _dropDeleted(
    Iterable<String> workoutIds,
    LocalWorkoutFeedService feed,
    String id, {
    required void Function() changed,
    required Map<String, int> writtenAt,
  }) async {
    final (unsent, owedDeletes) = switch (_owed) {
      final LocalOwedWorkoutService owed => (await owed.unsentWorkouts(id), await owed.owedWorkoutDeletes(id)),
      null => (const <String>{}, const <String>{}),
    };
    if (userId != id) return;
    // one a mirror write of is still going is asked again, never let go
    await _askAgain(workoutIds.where(_mirroring), feed, id);
    final gone = [
      for (final workoutId in workoutIds)
        if (!unsent.contains(workoutId) && !_heldHere(workoutId) && workoutId != _activeWorkoutId) workoutId,
    ];
    if (gone.isEmpty) return;
    final stored = await feed.heldWorkouts(gone, id);
    if (userId != id) return;
    // one written here since the feed was read is the device's, and stays.
    // Answers whether it was dropped
    Future<bool> drop(String workoutId) {
      return () async {
        if (userId != id || _writtenHereSince(workoutId, writtenAt)) return false;
        // gone: a read of the mirror asked for before is older than this
        _touched(workoutId);
        _onServer.remove(workoutId);
        _owedHere.remove(workoutId);
        if (_workouts.remove(workoutId) != null || stored.contains(workoutId)) changed();
        _progress.removeWhere((image) => image.workoutId == workoutId);
        await _mirror([workoutId], () => _localService.deleteWorkout(workoutId));
        if (owedDeletes.contains(workoutId)) await _owed?.settleWorkoutDelete(workoutId, id);
        return true;
      }();
    }

    final dropped = {
      for (final workoutId in gone)
        if (await drop(workoutId)) workoutId,
    };
    if (userId != id) return;
    await feed.settleOutdatedWorkouts(dropped, id);
    // kept for a write made here since: the server is asked of it again
    await _askAgain(gone.where((each) => !dropped.contains(each)), feed, id);
  }

  /// Marks what the feed brought in a shape this build cannot read: the copy
  /// held stays as it is, and a later build asks for it again. Marked even
  /// when no copy is held, so that build still gets the workout.
  Future<void> _markUnread(List<Map> unread, LocalWorkoutFeedService feed, String id) async {
    final outdated = [
      for (final json in unread)
        if (json['id'] case final String workoutId) workoutId,
    ];
    if (outdated.isNotEmpty) await feed.markWorkoutsOutdated(outdated, id);
  }

  /// What this device still owes the server for [id]: unsent edits, and
  /// deletes not yet sent.
  Future<Set<String>> _owedIds(String id) async {
    return switch (_owed) {
      final LocalOwedWorkoutService owed => {...await owed.unsentWorkouts(id), ...await owed.owedWorkoutDeletes(id)},
      null => const <String>{},
    };
  }

  /// Asks the server again for each copy due (#885): one an earlier build
  /// could not read, or one the store refused. A build that can read the
  /// server's copy takes it; one that still cannot keeps what it holds and is
  /// not asked again until the build is another. A few at a time; not
  /// reaching the server ends the pass, and the next read tries again.
  Future<void> _rereadOutdated(
    LocalWorkoutFeedService feed,
    String id, {
    Set<String> skip = const {},
    required void Function() changed,
  }) async {
    final due = (await feed.outdatedWorkouts(id)).difference(skip).toList();
    // a batch a job, in the background lane, the gate and the session read
    // as each runs (docs/owed-writes.md, rules 3 and 4)
    for (var offset = 0; offset < due.length; offset += _healBatch) {
      if (userId != id) return;
      final chunk = due.skip(offset).take(_healBatch).toList();
      // a batch let go at its deadline ends the walk: the next launch's goes on
      var going = false;
      await _worker.enqueue(
        'outdated:${_readJobs++}',
        (session) async {
          going = await _rereadBatch(chunk, feed, id, session, changed: changed);
          return .done;
        },
        read: true,
        background: true,
      );
      if (!going) return;
    }
  }

  /// One batch of [_rereadOutdated]: answers whether the pass goes on.
  Future<bool> _rereadBatch(
    List<String> chunk,
    LocalWorkoutFeedService feed,
    String id,
    SyncSession session, {
    required void Function() changed,
  }) async {
    if (!_remote.allowed || !session.current || userId != id) return false;
    final asked = _writtenAt();
    final List<({Workout? copy, bool gone})> answers;
    try {
      answers = await Future.wait(chunk.map((workoutId) => _readOf(id, workoutId)));
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      return false;
    }
    if (userId != id || !session.current) return false;
    final fresh = answers.map((each) => each.copy).nonNulls.toList();
    final readable = fresh.map((workout) => workout.id).toSet();
    // gone from the server: dropped as the feed's delete would be, unless
    // the device owes an edit of it, which stays, and whose send the
    // server answers for. Either way not asked for again
    final gone = [
      for (final (index, answer) in answers.indexed)
        if (answer.gone) chunk[index],
    ];
    if (gone.isNotEmpty) {
      // dropped, it is settled there; one with an edit owed is its send's
      // to hear of, and asked no more. One written since is asked again
      await _dropDeleted(gone, feed, id, changed: changed, writtenAt: asked);
      // kept for an edit the device owes, this launch's or an earlier one's
      final owed = await _owedIds(id);
      await feed.settleOutdatedWorkouts(gone.where((each) => _editedHere(each) || owed.contains(each)), id);
    }
    // still not readable here
    final unreadable = chunk.where((workoutId) => !readable.contains(workoutId) && !gone.contains(workoutId)).toList();
    if (unreadable.isNotEmpty) await feed.markWorkoutsOutdated(unreadable, id);
    for (final workout in fresh) {
      try {
        await _takeWhole([workout], feed, id, changed: changed, writtenAt: asked);
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
        // refused again: not asked for again until the build is another
        await feed.markWorkoutsOutdated([workout.id], id);
      }
    }
    return true;
  }

  /// Puts what the store holds in memory, less what the feed deleted since
  /// the read began.
  ///
  /// Against [writtenAt], each row's change counter as the
  /// mirror was asked: one written here since is the device's, and stays.
  /// The mirror's own flag is the truth of what it owes: a copy from it is
  /// what [_owedHere] and [_onServer] are read from, never an editor's.
  ///
  /// [uid]'s rows: a session that changed while they were read takes none. A
  /// read of the device's own mirror, never a job of the worker (local first:
  /// it never waits on the network), so it stands back for any row changed in
  /// memory since it was asked: a write, an answer, a copy the feed brought,
  /// a delete the feed made.
  void _merge(Iterable<Workout> local, Map<String, int> writtenAt, String uid) {
    if (userId != uid) return;
    // nor over a copy written here the mirror may not have yet (#917)
    for (final workout in local.where((workout) => !_writtenSince(workout.id, writtenAt) && !_heldHere(workout.id))) {
      _workouts[workout.id] = workout;
      if (workout.synced) {
        _onServer.add(workout.id);
        _owedHere.remove(workout.id);
      } else {
        _owedHere.add(workout.id);
      }
    }
  }

  /// Whether [workoutId] was written here, or took in a copy, since
  /// [writtenAt] was taken ([_asked]).
  bool _writtenSince(String workoutId, Map<String, int> writtenAt) {
    return (_touches[workoutId] ?? 0) != (writtenAt[workoutId] ?? 0);
  }

  /// The workouts the server is known to have (#917): the mirror's synced
  /// rows and every copy the server answered with. Never read from a
  /// workout's own `synced`, which a copy made for an editor always says.
  final _onServer = <String>{};

  /// The workouts written here that the server has yet to hear of (#917):
  /// what a pass sends. Read from the mirror's flag, and kept as writes
  /// land and answers come; never from a copy's `synced`.
  final _owedHere = <String>{};

  /// Runs one step of [initHistory], reporting what it throws instead of
  /// letting it cost the steps after it.
  /// [error], reported: what a send nobody waits on threw.
  void _reportOf(Object error, StackTrace stacktrace) => onError?.call(error, stacktrace: stacktrace);

  Future<void> _step(Future<void> Function() body) async {
    try {
      await body();
    } catch (error, s) {
      onError?.call(error, stacktrace: s);
    }
  }

  /// Workouts the repair pass has already asked the server about this
  /// session. One the server has nothing more for — or no longer has — stays
  /// stripped in memory, and [initHistory] runs on every visit to History,
  /// so without this it would be asked for again on each.
  final _healChecked = <String>{};

  /// The stripped workouts a heal batch is asking for now: no other walk
  /// asks for them meanwhile.
  final _healAsking = <String>{};

  /// Requests in flight at once during the repair pass: enough that a mirror
  /// stripped across a hundred workouts heals in seconds rather than a
  /// serial minute, few enough not to crowd out the rest of start-up.
  static const _healBatch = 5;

  /// Refetches every workout the mirror holds without its detail.
  ///
  /// The repair path for heart-of-yours#85: a mirror stripped before the store
  /// stopped cascading has its rows but not their exercises, and nothing else
  /// would ever put them back — [initHistory] only re-pages the newest twenty,
  /// and only a full copy overwrites. One request per stripped workout, a few
  /// at a time. Not reaching the server ends the pass, since the rest would
  /// fail the same way and the next launch retries; anything it did answer,
  /// and anything the mirror refuses, is skipped and not asked again.
  ///
  /// A batch a job of the worker's, in the background lane, queued again
  /// behind what waits (docs/owed-writes.md, rule 3).
  Future<void> _healStrippedHistory(String id) async {
    final stripped = [
      for (final workout in _workouts.values)
        if (_isStripped(workout) && !_healChecked.contains(workout.id) && !_healAsking.contains(workout.id)) workout.id,
    ];
    for (var offset = 0; offset < stripped.length; offset += _healBatch) {
      if (userId != id) return;
      final chunk = stripped.skip(offset).take(_healBatch).toList();
      // a batch let go at its deadline ends the walk: the next visit's goes on
      var going = false;
      await _worker.enqueue(
        'heal:${_readJobs++}',
        (session) async {
          going = await _healBatchOf(chunk, id, session);
          return .done;
        },
        read: true,
        background: true,
      );
      if (!going) return;
    }
  }

  /// One batch of [_healStrippedHistory]: answers whether the pass goes on.
  Future<bool> _healBatchOf(List<String> chunk, String id, SyncSession session) async {
    _healAsking.addAll(chunk);
    try {
      return await _healAnswered(chunk, id, session);
    } finally {
      _healAsking.removeAll(chunk);
    }
  }

  /// [_healBatchOf]'s asking and taking.
  Future<bool> _healAnswered(List<String> chunk, String id, SyncSession session) async {
    // the gate as it runs (rule 4)
    if (!_remote.allowed || !session.current) return false;
    final writtenAt = _writtenAt();
    final List<Workout?> answers;
    try {
      answers = await Future.wait(chunk.map((workoutId) => _detailOf(id, workoutId)));
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      // not answered, so not checked: a later visit to History, once the
      // network is back, should ask again
      return false;
    }
    // what the mirror says the device owes (an edit unsent, a delete): the
    // device's, as a page leaves it ([_take])
    final owed = await _owedIds(id);
    // signed out mid-pass, or let go at the deadline: whatever came back
    // applies to nothing, and is asked again
    if (userId != id || !session.current) return false;
    // answered: checked, and never asked again this session
    _healChecked.addAll(chunk);
    final healed = [
      for (final answer in answers)
        if (answer != null && _carriesDetail(answer) && !owed.contains(answer.id) && !_heldHere(answer.id)) answer,
    ];
    // checked and taken in one step, against a write made here since it was
    // asked; the mirror after (rule 1)
    final passing = healed.where((answer) => !_writtenHereSince(answer.id, writtenAt)).toList();
    if (passing.isEmpty) return true;
    _absorb(passing);
    notifyListeners();
    // the mirror's problem with these rows, not the server's with the rest
    await _mirrorFromJob(passing.map((answer) => answer.id), () => _localService.storeWorkoutHistory(passing, id));
    return true;
  }

  /// The server's copy of one of the user's own workouts, or null when the
  /// server answered with anything but the workout — a refusal is still an
  /// answer about this one, and so is a workout this build cannot read, the
  /// whole answer or its shape: asking again would get the same one. Not
  /// reaching it, or a server that failed or asked to wait, throws, and the
  /// pass is tried again later.
  Future<Workout?> _detailOf(String id, String workoutId) async => (await _readOf(id, workoutId)).copy;

  /// [_detailOf], saying too whether the server has no such workout: a 404,
  /// with a code or without.
  Future<({Workout? copy, bool gone})> _readOf(String id, String workoutId) async {
    try {
      final copy = await _remoteService.getTargetWorkout(requesterId: id, targetUserId: id, workoutId: workoutId);
      _worker.heard();
      return (copy: copy, gone: false);
    } catch (error) {
      switch (_remote.failureOf(error)) {
        // a 404 the API answered of the row (a code naming it): gone. The
        // gateway's (a route a deploy dropped, a code-less 404) says nothing
        // of it, and it stays as it is, out of date
        case .gone:
          return (copy: null, gone: _remote.owedAnswerOf(error) == .refused);
        // a refusal, an answer this build cannot read: asking again would
        // get the same one
        case .answered:
          return (copy: null, gone: false);
        case .transient || .unanswered:
          rethrow;
      }
    }
  }

  /// Fetches the next, older page of workouts, keyed off [_historyCursor]. The
  /// backend reports `hasMore` authoritatively, so paging stops the moment a page
  /// says there is nothing older.
  Future<void> loadMoreHistory() async {
    if (_loadingMoreHistory || !_hasMoreHistory || !_remote.allowed) return;
    if (userId case String id) {
      _loadingMoreHistory = true;
      _historyPageError = false;
      notifyListeners();

      // a read of the worker's. A null page means the fetch threw, or the
      // worker is stopped (a valid page is a possibly-empty list) — surfaced
      // so the tail can offer a retry
      final taken = await _ask('page', (session) async {
        // read as it runs: a page that went while this waited may have been
        // the last, and a null cursor would ask for the first again
        if (!_hasMoreHistory) return true;
        final asked = _writtenAt();
        final workouts = await _getRemoteHistory(id, since: _historyCursor);
        if (workouts == null || !session.current) return null;
        await _take(workouts, id, writtenAt: asked);
        _advanceHistory(workouts);
        _historyRevision++;
        return true;
      });
      // the last session's page (#671)
      if (userId != id) return;
      if (taken == null) _historyPageError = true;

      _loadingMoreHistory = false;
      notifyListeners();
    }
  }

  /// One older page, for the background backfill (heart-of-yours#113).
  ///
  /// The same fetch, store and absorb [loadMoreHistory] does, without
  /// [loadingMoreHistory] — that flag puts a spinner on History's tail, and a
  /// page nobody asked for must not look like one the user is waiting on. The
  /// cursor is shared with [loadMoreHistory] on purpose: whichever of the two
  /// pages next, the other carries on from there rather than re-walking rows.
  ///
  /// Throws when the page could not be fetched, so the caller can stop the run
  /// and leave the mirror unmarked; `hasMore` is the server's word, and a list
  /// with no paging in it (a test double) ends the walk.
  Future<BackfillPage> backfillPage() async {
    if (!_hasMoreHistory || !_remote.allowed) return (stored: 0, more: false);

    if (userId case String id) {
      // a read of the worker's
      final stored = await _ask('page', (session) async {
        // read as it runs: none left is an empty page, never the first again
        if (!_hasMoreHistory) return 0;
        final asked = _writtenAt();
        final page = await _getRemoteHistory(id, since: _historyCursor);
        if (page == null || !session.current) return null;
        await _take(page, id, writtenAt: asked);
        _advanceHistory(page);
        _historyWritten();
        return page.length;
      }, background: true);
      // the last session's page (#671); Backfill stops on its own uid check
      if (userId != id) return (stored: 0, more: false);
      if (stored == null) throw const HistoryUnavailable();
      return (stored: stored, more: _hasMoreHistory);
    }

    return (stored: 0, more: false);
  }

  /// Stores and absorbs a [page] of the server's history, less what this
  /// device still owes the server about it (#801): a finished workout whose
  /// edit has not been sent keeps its row, which is the newer of the two, and
  /// one deleted here whose delete has not been sent stays deleted. The
  /// store's write marks its rows synced, so taking either would also strike
  /// it off what [syncPendingWorkouts] sends.
  ///
  /// Answers whether it changed what is held: a workout that was not there,
  /// or one whose copy reads differently now. Nothing is taken for a session
  /// that ended while the store was being asked (#671).
  ///
  /// [writtenAt] is each row's write counter as the page was asked for: one
  /// written here since is the device's.
  Future<bool> _take(Iterable<Workout> page, String id, {required Map<String, int> writtenAt}) async {
    final owed = switch (_owed) {
      final LocalOwedWorkoutService owed => {
        ...await owed.unsentWorkouts(id),
        ...await owed.owedWorkoutDeletes(id),
      },
      null => const <String>{},
    };
    if (userId != id) return false;
    final taken = page.where((workout) => !owed.contains(workout.id) && !_heldHere(workout.id)).toList();
    if (taken.isEmpty) return false;
    // one written here since the page was asked for is the device's, and
    // stays. The rest go in one write
    final passing = taken.where((workout) => !_writtenHereSince(workout.id, writtenAt)).toList();
    if (passing.isEmpty) return false;
    final changed = passing.any((workout) => _reads(_workouts[workout.id]) != _reads(workout));
    // checked and taken in one step, the mirror after (rule 1)
    _absorb(passing);
    await _mirrorFromJob(passing.map((workout) => workout.id), () => _localService.storeWorkoutHistory(passing, id));
    return changed;
  }

  /// A workout as it is sent: two copies that read the same say the same.
  /// Less each exercise's start, which a copy read from JSON does not carry
  /// and stamps with the moment it was read.
  static String? _reads(Workout? workout) => switch (workout) {
    final Workout workout => jsonEncode(switch (workout.toMap()) {
      {'exercises': final List exercises} && final map => {
        ...map,
        'exercises': [
          for (final exercise in exercises)
            switch (exercise) {
              final Map exercise => {...exercise}..remove('start'),
              _ => exercise,
            },
        ],
      },
      final map => map,
    }),
    null => null,
  };

  /// Updates paging state from a freshly fetched [page]. `hasMore` is
  /// authoritative (the backend fetches `limit + 1`); the next keyset cursor is
  /// the id of the last — oldest — workout in the page. That id is the backend's
  /// own cursor (`cursorOf: (w) => w.id`), read off the server-ordered page and
  /// never off the local cache, so gaps in the cache can't skew it. A plain list
  /// (e.g. a test double) carries no `hasMore`, so paging stops.
  void _advanceHistory(Iterable<Workout> page) {
    final more = switch (page) {
      Page<Workout>(:final hasMore) => hasMore,
      _ => false,
    };
    // the cursor is the page's last workout, so a page that held nothing this
    // build could read has none to give: it ends the history rather than
    // starting it over from the top, page after page
    _hasMoreHistory = more && page.isNotEmpty;
    _historyCursor = more && page.isNotEmpty ? page.last.id : null;
  }

  /// Every server copy enters memory through here, and is taken the way the
  /// mirror takes it: one that arrives without its detail — a list page, a
  /// PATCH echo — updates what its row carries and keeps the exercises
  /// already held. Otherwise a shallow copy would blank the list the mirror
  /// just kept intact, and hand the repair pass the same "stripped" workouts
  /// to refetch on every launch.
  ///
  /// The fields copied over are the row's: what a shallow payload can carry.
  /// Images are not among them — the gallery is its own feed — and `synced`
  /// is final, which is fine: a held copy the server has just listed is
  /// re-read from the mirror, where the store already marked it, before
  /// anything decides what to push.
  void _absorb(Iterable<Workout> copies) {
    for (final incoming in copies) {
      _touched(incoming.id);
      final held = _workouts[incoming.id];
      if (held != null && _carriesDetail(held) && _isStripped(incoming)) {
        held
          ..start = incoming.start
          ..end = incoming.end
          ..name = incoming.name
          ..calories = incoming.calories
          ..pauses = incoming.pauses;
        // the server's copy, its sets kept: what it says of the server holds
        // all the same
        if (incoming.synced) {
          _onServer.add(incoming.id);
          _owedHere.remove(incoming.id);
        }
        continue;
      }
      _workouts[incoming.id] = incoming;
      if (incoming.synced) {
        _onServer.add(incoming.id);
        _owedHere.remove(incoming.id);
      } else {
        _owedHere.add(incoming.id);
      }
    }
  }

  /// Reads every held workout that names [exerciseId] from the mirror again:
  /// the rows were re-keyed under them (an exercise's history moved, #338).
  /// The workout in progress is left alone; nothing moves while there is one.
  ///
  /// With [active], it is read again too: the exercise was renamed (#616),
  /// and a workout holds the copy it was built with. It comes back as a
  /// relaunch brings it back, every set under the id it had, so the pause,
  /// the stopwatch and what was typed still find theirs.
  Future<void> reread(ExerciseId exerciseId, {bool active = false}) async {
    if (userId case String id) {
      bool names(Workout workout) => workout.any((each) => each.exercise.id == exerciseId);
      final holding = _workouts.values
          .where((workout) => workout.id != _activeWorkoutId && names(workout))
          .map((workout) => workout.id)
          .toList();
      for (final workoutId in holding) {
        // an edit made while the mirror is read is newer than what it gives
        final touchedAt = _touches[workoutId] ?? 0;
        final fresh = await _localService.getWorkout(id, workoutId);
        if (userId != id || (_touches[workoutId] ?? 0) != touchedAt) continue;
        if ((fresh, _workouts[workoutId]) case (final Workout fresh, final Workout held)) {
          _keepEnergy(fresh, from: held);
          _workouts[workoutId] = fresh;
        }
      }
      final swapped = active && await _rereadActive(id, names);
      if (holding.isNotEmpty || swapped) notifyListeners();
    }
  }

  /// Swaps the workout in progress for the mirror's copy of it, when it
  /// [names] the exercise. Answers whether it did.
  ///
  /// Only for a copy that says what the held one says ([_logged]): the two
  /// part ways while a change is on its way to the mirror (a set ticked from
  /// the watch during the read, warm-ups written one row at a time, a note
  /// stored before it shows), and the mirror's copy would then lose it, for
  /// good once the workout is finished. The read is taken again, [attempts]
  /// times at most, and given up on rather than swap such a copy in: the
  /// name then waits for the next launch.
  Future<bool> _rereadActive(String id, bool Function(Workout) names, {int attempts = 3}) async {
    final current = activeWorkout;
    if (attempts == 0 || current == null || !names(current)) return false;
    final fresh = await _getActiveWorkout(id);
    // signed out, finished or cancelled meanwhile
    if (fresh == null || userId != id || !identical(activeWorkout, current) || fresh.id != current.id) return false;
    if (_logged(fresh) != _logged(current)) return _rereadActive(id, names, attempts: attempts - 1);
    _keepEnergy(fresh, from: current);
    _workouts[fresh.id] = fresh;
    // "next" is counted from the set last ticked, by the copies now held
    _latestMarkedSet = switch (_latestMarkedSet) {
      (_, final ExerciseSet ticked) =>
        fresh
            .expand((exercise) => exercise.map((set) => (exercise, set)))
            .where((each) => each.$2.id == ticked.id)
            .firstOrNull,
      null => null,
    };
    return true;
  }

  /// What [workout] holds of the session as logged, apart from the copies of
  /// its exercises: each exercise in order with its note, and each of its
  /// sets with what was typed, ticked and rated.
  static String _logged(Workout workout) {
    return [
      workout.note,
      for (final exercise in workout) ...[
        exercise.id,
        exercise.exercise.id,
        exercise.note,
        for (final set in exercise)
          [
            set.id,
            set.weight,
            set.reps,
            set.duration,
            set.distance,
            set.isCompleted,
            set.setTypeValue,
            set.rpe,
            set.sidesValue,
          ],
      ],
    ].join('|');
  }

  /// The energy estimates the mirror does not keep (a session's calories, an
  /// exercise's MET), carried from the [from] copy onto the one read in its
  /// place.
  static void _keepEnergy(Workout fresh, {required Workout from}) {
    fresh.calories ??= from.calories;
    final held = {for (final each in from) each.id: each.met};
    for (final exercise in fresh) {
      exercise.met ??= held[exercise.id];
    }
  }

  void notifyOfActiveWorkout() {
    if (!_notifiedOfActiveWorkout) {
      _notifiedOfActiveWorkout = true;
    }
  }

  Workout? lookup(String id) => _workouts[id];

  /// What a failed send of [workout] says of it (#917). An exercise it
  /// names that the device still owes is that exercise's to answer for:
  /// held, the workout goes after it, and its refusal is not the workout's.
  ///
  /// Reported here: a refusal once, across launches, and anything else as
  /// it comes. Answers what was said, null for a send held back.
  ///
  /// [sentAt] is the row's write counter as the copy was read to send: a
  /// refusal of an older copy is no refusal of the row as it is now.
  Future<OwedAnswer?> _noteAnswer(
    Workout workout,
    Object error,
    StackTrace stacktrace,
    String uid, {
    required int sentAt,
  }) async {
    final answer = await _remote.owedAnswerFor(error, kind: _owedKind, rowId: workout.id, userId: uid);
    if (answer != .refused) {
      // said once a launch: the same answer comes at every pass
      if (_reported.add(workout.id)) onError?.call(error, stacktrace: stacktrace);
      return answer;
    }
    // what it names unknown: the exercise's to answer for, when something
    // can (owed, it holds the workout, never refused for it)
    final unknownNamed = switch (error) {
      ServerRefusal(code: 'unknown_exercise') => true,
      _ => false,
    };
    if (unknownNamed) {
      if (namedFirst case final first? when !await first([for (final exercise in workout) exercise.exercise.id])) {
        return null;
      }
    }
    // against the counter it was sent at, and for the session it was sent in:
    // written since, the copy refused is not the one there, and the new one
    // goes, never held or counted for the older's refusal
    bool stands() => userId == uid && (_writes[workout.id] ?? 0) == sentAt && _workouts.containsKey(workout.id);
    if (!stands()) return .later;
    // with nobody to tell, or nothing to say whether what it names is on the
    // server yet, a refusal is never kept silently: owed, held until the
    // next launch's sync, unless written again ([hearsRefusals]). Reported
    // once
    if (!hearsRefusals || (unknownNamed && namedFirst == null)) {
      // said once while it stands, across launches, as a refusal heard is
      if (await _remote.firstTime(kind: RemoteAccess.workoutUnheardKind, rowId: workout.id, userId: uid)) {
        onError?.call(error, stacktrace: stacktrace);
      }
      _unheard.add(workout.id);
      return null;
    }
    // the server's word is the server's whatever the build; this build's
    // skips are this build's, and a new one starts again on them
    final kind = switch (_remote.owedAnswerOf(error)) {
      .skip => _skipRefusedKind,
      .offline || .later || .refused => _refusedKind,
    };
    // counted, and told, only for the session that can hear it. Its skip
    // count is kept: refused for its skips, it stays refused until it lands
    // or is deleted ([_forgetCounts])
    if (await _remote.firstTime(kind: kind, rowId: workout.id, userId: uid) && stands()) {
      onError?.call(error, stacktrace: stacktrace);
      // it will never reach the account as it is: the user hears, once
      _say(() => _onWorkoutRefused?.call(workout) ?? false);
    }
    return .refused;
  }

  /// The rows whose failed send was reported this launch (#917).
  final _reported = <String>{};

  /// The rows refused with nobody to tell (#917): held this launch, sent
  /// again at the next, or once written again here ([_wrote]).
  final _unheard = <String>{};

  /// The time moves whose failed PATCH was reported this launch (#917).
  final _reportedTimes = <String>{};

  /// The owed deletes whose failed send was reported this launch (#917).
  final _reportedDeletes = <String>{};

  /// [sent], answered with a 2xx this build couldn't read: the server has
  /// it, and its copy is the device's (#917). The next read reconciles.
  Workout _landed(Workout sent) => Workout.fromJson({...sent.toMap(), 'synced': true});

  /// The kinds a workout's owed sends are counted under ([RemoteAccess.owedAnswerFor]).
  static const _owedKind = 'workout';
  static const _owedDeleteKind = 'workout delete';
  static const _refusedKind = RemoteAccess.workoutRefusedKind;
  static const _skipRefusedKind = 'workout refused for its skips';
  static const _deleteSpentKind = 'workout delete spent';

  /// [workoutId] landed, or is gone: its skips and its refusal are forgotten,
  /// so a refusal after a later write is a new one, and reported.
  Future<void> _forgetCounts(String workoutId, String uid) async {
    await _remote.answered(kind: _owedKind, rowId: workoutId, userId: uid);
    await _remote.answered(kind: _refusedKind, rowId: workoutId, userId: uid);
    await _remote.answered(kind: _skipRefusedKind, rowId: workoutId, userId: uid);
    await _remote.answered(kind: RemoteAccess.workoutUnheardKind, rowId: workoutId, userId: uid);
    // what it says next is said anew
    _reported.remove(workoutId);
  }

  /// Photos live in the server's bucket, so there is nowhere to put one without
  /// the remote leg — the callers hide the affordance in that case, and this
  /// answers null should one slip through.
  Future<WorkoutImage?> attachImageToWorkout(
    Workout workout,
    (Uint8List, {String? mimeType, String? name}) image,
  ) async {
    if (!_remote.allowed) return null;
    // destinationUrl is where the image will be available once saved
    final (PreSignedUrl?, String?) link;
    try {
      link = await _ask('link', (_) => _remoteService.getWorkoutUploadLink(workout.id)) ?? (null, null);
    } catch (error, stacktrace) {
      // no link: the photo stays off the workout, and the failure is reported
      onError?.call(error, stacktrace: stacktrace);
      return null;
    }
    final (cred, destinationUrl) = link;
    if (cred != null) {
      // upload file
      final upload = ('file', image.$1, contentType: image.mimeType, filename: image.name);
      // straight to the bucket, never a job of the worker: slow by nature,
      // and naming no row of the area, it would hold every job behind it
      bool uploaded;
      try {
        uploaded = await _remoteService.uploadFile(cred, upload);
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
        uploaded = false;
      }
      if (uploaded && destinationUrl != null) {
        // we'll continue working with the local image for now, by parsing the URL for the data we need
        final local = WorkoutImage.local(destinationUrl, workout.id, image.$1);
        // save it locally
        workout.images?[local.id] = local;
        await _mirror(
          [workout.id],
          () => _localService.updateWorkout(workoutId: workout.id, images: workout.images?.values, name: workout.name),
        );
        // and finally update state - the workouts and the progress gallery
        _progress.add(local);

        notifyListeners();
        return local;
      }
    }

    return null;
  }

  Future<WorkoutImage?> attachImageToActiveWorkout((Uint8List, {String? mimeType, String? name}) image) async {
    if (!_remote.allowed) return null;
    if (activeWorkout == null) return null;
    // the workout as it is when the job runs, never a copy carried in
    final saved = await _ask(
      'save',
      (_) async => switch (activeWorkout) {
        final Workout workout => await _remoteService.saveWorkout(workout),
        null => null,
      },
    );
    if (saved == null) return null;
    return attachImageToWorkout(saved, image);
  }

  Future<void> detachImageFromWorkout(Workout workout, WorkoutImage image) async {
    if (!_remote.allowed) return;
    final bool detached;
    try {
      detached = await _ask('detach', (_) => _remoteService.deleteWorkoutImage(workout.id, image.key)) ?? false;
    } catch (error, stacktrace) {
      // still on the server, so still on the workout: reported, not thrown
      onError?.call(error, stacktrace: stacktrace);
      return;
    }
    if (detached) {
      _workouts[workout.id]?.images?.remove(image.id);
      _progress.removeWhere((each) => each.id == image.id);
      await _mirror(
        [workout.id],
        () => _localService.updateWorkout(workoutId: workout.id, images: workout.images?.values, name: workout.name),
      );
      notifyListeners();
    }
  }

  Future<void> detachImageFromActiveWorkout(WorkoutImage image) async {
    if (activeWorkout case Workout workout) {
      detachImageFromWorkout(workout, image);
    }
  }
}

/// [pauses] cut to the window [start]..[end] the way the server cuts them
/// (heart-api#95): a pause that crosses either end is shortened to it, and one
/// left with no length is dropped.
List<WorkoutPause> _clipPauses(Iterable<WorkoutPause> pauses, DateTime start, DateTime end) {
  return [
    for (final pause in pauses)
      if (pause.start.isBefore(end) && pause.end.isAfter(start))
        WorkoutPause(
          start: pause.start.isBefore(start) ? start : pause.start,
          end: pause.end.isAfter(end) ? end : pause.end,
        ),
  ];
}

/// Compares two [WorkoutImage] instances: what keeps them apart in the set,
/// and the order of two from sessions that started together ([Workouts.images]).
///
/// By workout ID in descending order, then by image ID in ascending order
/// within the same workout.
///
/// Returns:
/// - A negative value if [one] should come before [two]
/// - Zero if they are considered equal
/// - A positive value if [one] should come after [two]
int _compareImages(WorkoutImage one, WorkoutImage two) {
  final byWorkout = two.workoutId.compareTo(one.workoutId);
  if (byWorkout != 0) return byWorkout;
  return one.id.compareTo(two.id);
}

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
  }) : _localService = service,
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
    _refreshedAt = null;
    _deletedByFeed.clear();
    _refusals.clear();
    _untold.clear();
    _onServer.clear();
    _owedHere.clear();
    _reported.clear();
    _reportedDeletes.clear();
    // what the pass queued is the old session's: let go, never waited on
    for (final MapEntry(key: workoutId, value: out) in {..._queuedPass}.entries) {
      _release(workoutId, out);
    }
    _queuedPass.clear();
    _followed = null;
    // a pass still running is the old user's; it checks for that at every
    // step, and the next sign-in must not wait on it
    _healing = null;
    _following = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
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

  String? userId;

  /// What the sends to the server wait behind (#917): the user's own
  /// exercises made offline, which the server refuses a row to name before
  /// it has them, and the folders a row is filed in. Answers whether what
  /// names the exercises given (any, for null) may go now; false leaves the
  /// row owed, for the next send ([NamedNotYetSent]). Set by the app; it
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

  List<WorkoutImage> get images => UnmodifiableListView(_progress);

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
      // a copy read for a row written here since, or owed, never lands over it
      // (docs/owed-writes.md): taken in the row's turn
      final writtenAt = _touches[workoutId] ?? 0;
      Future<bool> adopt(Workout workout) => _turns.run(workoutId, () {
        final held = _workouts[workoutId];
        // the session's, read for it: another's takes nothing of it
        if (userId != id) return false;
        if ((_touches[workoutId] ?? 0) != writtenAt || (_owedHere.contains(workoutId) && workout.synced)) {
          return held != null;
        }
        _absorb([workout]);
        notifyListeners();
        return true;
      });

      final local = await _localService.getWorkout(id, workoutId);
      // a stripped copy is worth less than the server's, so it only answers
      // when the server cannot
      if (local != null && !_isStripped(local)) return adopt(local);

      // without the remote leg the mirror is all there is — a stripped copy
      // included, since no server is going to fill it in
      if (!_remote.allowed) {
        return switch (local) {
          Workout stripped => adopt(stripped),
          null => false,
        };
      }

      try {
        final remote = await _remoteService.getTargetWorkout(
          requesterId: id,
          targetUserId: ownerId ?? id,
          workoutId: workoutId,
        );
        // cached only when it is the user's own — the mirror is theirs, and
        // storing a connection's session in it would leak into their history,
        // their aggregation and every goal measured against it
        if ((ownerId ?? id) == id) {
          final kept = await _turns.run(workoutId, () async {
            final held = _workouts[workoutId];
            // owed here, or written since: the device's copy stands
            if (userId != id) return false;
            final touched = (_touches[workoutId] ?? 0) != writtenAt;
            if (touched || (held != null && _owedHere.contains(workoutId))) return false;
            await _localService.storeWorkoutHistory([remote], id);
            if (userId != id) return false;
            _historyRevision++;
            return true;
          });
          if (!kept) return _workouts.containsKey(workoutId);
        }
        return await adopt(remote);
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
        return switch (local) {
          Workout stripped => adopt(stripped),
          null => false,
        };
      }
    }

    return false;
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

  /// Sends the plans of workouts the server already has (#566). The server
  /// keeps the first plan it gets, so a retry is harmless. One it refused as
  /// malformed is dropped, since sending it again can't help; anything else,
  /// an outage or a workout it hasn't got yet, waits for the next try.
  Future<void> sendWorkoutPlans() async {
    if (!_remote.allowed) return;
    final (local, remote, uid) = (_localPlans, _remotePlans, userId);
    if (local == null || remote == null || uid == null) return;
    final List<({String workoutId, Map<String, dynamic> plan})> owed;
    try {
      owed = await local.getUnsentWorkoutPlans(uid);
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      return;
    }
    for (final (:workoutId, :plan) in owed) {
      try {
        await remote.saveWorkoutPlan(workoutId, WorkoutPlan(plan));
        await local.markWorkoutPlanSent(workoutId);
      } catch (error, stacktrace) {
        switch (error) {
          // malformed: sending it again can't help
          case ServerRefusal(code: 'invalid_plan'):
            await local.markWorkoutPlanSent(workoutId);
          default:
            onError?.call(error, stacktrace: stacktrace);
        }
      }
    }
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
    // in the row's turn (docs/owed-writes.md): after any answer of it still
    // being applied, and before the next
    final written = await _turns.run(active.id, () async {
      // the session's: one that ended while the turn was waited for, or the
      // mirror written, holds nothing of it in memory
      if (userId != uid) return null;
      await _localService.finishWorkout(active, uid);
      if (plan != null) await _keepPlan(active.id, uid, plan);
      if (userId != uid) return null;
      _workouts[active.id] = active;
      _owedHere.add(active.id);
      final written = _wrote(active.id);
      _historyWritten();
      // written here again: what was counted of it before is past
      await _forgetCounts(active.id, uid);
      return written;
    });

    if (written == null || !_remote.allowed) return active;
    _behind(active.id, _push(active, uid, written));
    return active;
  }

  /// [active] to the server, and the server's copy into the mirror and
  /// History, if [written] is still the last write of it.
  Future<void> _push(Workout active, String uid, int written) async {
    Workout saved;
    // sent again: what the server says of it now is what counts
    try {
      if (_namedSent(active) case final wait?) await wait;
      // the session's still: never sent under the next one's token
      if (userId != uid) return;
      saved = await _remoteService.saveWorkout(active);
    } on Object catch (error, stacktrace) {
      // a 2xx this build couldn't read: the server has it, as the device does
      if (_remote.landedUnread(error)) {
        // said, once: it lands, so it never comes again
        onError?.call(error, stacktrace: stacktrace);
        saved = _landed(active);
      } else {
        // what it names is still owed: the workout is too, and goes with the
        // next send (#917)
        await _noteAnswer(active, error, stacktrace, uid, sentAt: written);
        return;
      }
    }
    // the answer in a turn of its own, the row read again: a write made
    // since wins, and stays owed
    await _turns.run(active.id, () async {
      if (userId != uid) return;
      _onServer.add(active.id);
      if (_isLast(active.id, written) && _workouts.containsKey(active.id)) {
        // landed: a page asked for before is older than it
        _holdHere(saved.id);
        _absorb([saved]);
        _historyWritten();
        await _localService.storeWorkoutHistory([saved], uid);
      }
      await _forgetCounts(active.id, uid);
    });
    if (userId != uid) return;
    // the workout is there now, so its plan can follow
    await sendWorkoutPlans();
  }

  /// Completes once the server has heard what this device wrote of
  /// [workoutId] so far, or failed to (#916): a goal credited to a workout,
  /// or a program step taken by one, is refused for one the server hasn't
  /// got. At once when nothing of it is out.
  Future<void> landed(String workoutId) {
    final out = _sendingOf[workoutId];
    if (out == null || out.isEmpty) return Future.value();
    return Future.wait<void>([...out]);
  }

  /// The writes to the server still out, behind what the device already
  /// shows (#916). For tests.
  @visibleForTesting
  Future<void> get sending => Future.wait<void>([for (final out in _sendingOf.values) ...out]);
  final _sendingOf = <String, Set<Future<void>>>{};

  /// Each row's turn (docs/owed-writes.md).
  final _turns = RowTurns();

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

  /// The resend pass's place for each workout it listed and has yet to send
  /// (#917): a delete cancels it, rather than waiting for the pass to reach
  /// it.
  final _queuedPass = <String, Completer<void>>{};

  /// Lets go of [out], [workoutId]'s place in what is out.
  void _release(String workoutId, Completer<void> out) {
    if (identical(_queuedPass[workoutId], out)) _queuedPass.remove(workoutId);
    if (out.isCompleted) return;
    out.complete();
    final sends = _sendingOf[workoutId];
    if (sends == null) return;
    sends.remove(out.future);
    if (sends.isEmpty) _sendingOf.remove(workoutId);
  }

  /// [write] of [workoutId], to the server, behind the device's copy. What it
  /// throws is reported: nobody awaits it.
  void _behind(String workoutId, Future<void> write) {
    final held = write.catchError((Object error, StackTrace stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    });
    final out = _sendingOf.putIfAbsent(workoutId, () => {})..add(held);
    held.whenComplete(() {
      out.remove(held);
      if (out.isEmpty && identical(_sendingOf[workoutId], out)) _sendingOf.remove(workoutId);
    });
  }

  /// How many times each workout was written on the device: an answer from
  /// the server for an earlier write must not land over a later one. Never
  /// cleared, so a number is never handed out twice for one workout.
  final _writes = <String, int>{};

  int _wrote(String workoutId) {
    _touched(workoutId);
    _holdHere(workoutId);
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

  /// What a read of the server stands back for, row by row: a write made
  /// here, or a feed's delete taken here ([_heldHere]). A server copy taken
  /// in meanwhile is no newer than what the server says now.
  final _heldHere = <String, int>{};

  void _holdHere(String workoutId) => _heldHere[workoutId] = (_heldHere[workoutId] ?? 0) + 1;

  /// Every row's [_heldHere] as a read of the server is asked for.
  Map<String, int> _writesAsked() => {..._heldHere};

  /// Whether [workoutId] was written here, or deleted by the feed, since
  /// [writtenAt] was taken ([_writesAsked]): a page asked for before a
  /// feed's delete never brings the workout back.
  bool _writtenHereSince(String workoutId, Map<String, int> writtenAt) {
    return (_heldHere[workoutId] ?? 0) != (writtenAt[workoutId] ?? 0);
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

  /// Re-attempts the server save for any finished workout persisted locally but
  /// never confirmed on the server — e.g. a save that failed on a flaky network.
  /// Successful saves flip to synced via [storeWorkoutHistory]; failures are left
  /// as-is to retry next launch. Nothing is ever deleted here: the server keeps
  /// the id it is sent, so a confirmed copy lands on the row it came from.
  Future<void> syncPendingWorkouts() async {
    if (!_remote.allowed) return;
    if (userId case String id) {
      final asked = _asked();
      final local = await _localService.getWorkoutHistory(id);
      if (local != null) await _merge(local, asked, id);

      // one whose own write is out is that write's to send (#916); one the
      // server refused stays the device's until it is written again (#917)
      final refused = {
        ...await _remote.counted(_refusedKind, id),
        ...await _remote.counted(_skipRefusedKind, id),
      };
      if (userId != id) return;
      final pending = _workouts.values
          .where(
            (workout) =>
                workout.isCompleted &&
                _owedHere.contains(workout.id) &&
                !_sendingOf.containsKey(workout.id) &&
                !refused.contains(workout.id),
          )
          .map((workout) => workout.id)
          .toList();
      // each out from now (#917): an edit made in History while the pass
      // runs waits for it ([_pushEdit]); a delete cancels it ([deleteWorkout])
      final listed = [for (final workoutId in pending) (id: workoutId, out: Completer<void>())];
      for (final (id: workoutId, :out) in listed) {
        _sendingOf.putIfAbsent(workoutId, () => {}).add(out.future);
        _queuedPass[workoutId] = out;
      }

      var stopped = false;
      var landedAny = false;
      try {
        for (final (id: workoutId, :out) in listed) {
          if (stopped || userId != id) break;
          // the row as it is now, read in its turn: never the copy listed.
          // Read, it is in flight, off the queue a delete cancels: a delete
          // from now on waits for it, as its create would bring it back
          final read = await _turns.run(workoutId, () {
            if (out.isCompleted) return null;
            if (identical(_queuedPass[workoutId], out)) _queuedPass.remove(workoutId);
            return switch (_workouts[workoutId]) {
              final Workout now => (now, _writes[workoutId] ?? 0),
              null => null,
            };
          });
          // deleted since it was listed: nothing to send, nothing to bring back
          if (read == null) {
            _release(workoutId, out);
            continue;
          }
          final (sending, sentAt) = read;
          Workout saved;
          try {
            // the session ended while it waited: the rest is the next one's
            if (await _sendPending(sending, id) case final Workout answer) {
              saved = answer;
            } else {
              _release(workoutId, out);
              break;
            }
          } on Object catch (error, stacktrace) {
            // a 2xx this build couldn't read: the server has it, as sent
            if (!_remote.landedUnread(error)) {
              switch (await _noteAnswer(sending, error, stacktrace, id, sentAt: sentAt)) {
                // nothing reaches the server: the rest would fare the same
                case .offline:
                  stopped = true;
                // this one's to wait on alone: the next goes
                case .later || .skip || .refused || null:
                  break;
              }
              _release(workoutId, out);
              continue;
            }
            // said, once: it lands, so it never comes again
            onError?.call(error, stacktrace: stacktrace);
            saved = _landed(sending);
          }
          landedAny = true;
          // the answer in a turn of its own, the row read again: a write made
          // since wins, and stays owed. The device's own store failing is no
          // answer of the server's
          try {
            await _turns.run(workoutId, () async {
              if (userId != id) return;
              _onServer.add(workoutId);
              await _forgetCounts(workoutId, id);
              if (userId != id || (_writes[workoutId] ?? 0) != sentAt || !_workouts.containsKey(workoutId)) return;
              // landed: a page asked for before is older than it
              _holdHere(saved.id);
              _absorb([saved]);
              await _localService.storeWorkoutHistory([saved], id);
            });
          } catch (error, stacktrace) {
            onError?.call(error, stacktrace: stacktrace);
          }
          _release(workoutId, out);
        }
      } finally {
        // every one still out, whatever ended the pass: what waits on it
        // ([landed], an edit, a delete) must not wait for good
        for (final (id: workoutId, :out) in listed) {
          _release(workoutId, out);
        }
      }
      // the session ended meanwhile: what is left is the next one's
      if (userId != id) return;
      if (pending.isNotEmpty) _historyWritten();
      // nothing reaches the server: the deletes would fare the same
      if (!stopped) await _sendOwedDeletes(id);
      // the workouts sent, and any earlier one whose plan never made it
      if (!stopped || landedAny) await sendWorkoutPlans();
    }
  }

  /// Sends one finished [workout] the server has not confirmed, and answers
  /// the server's copy of it as it now stands.
  ///
  /// A create the server already holds the id of changes nothing there and
  /// answers its old copy: that is an unsent *edit*, and stored it would undo
  /// the edit and call it sent (#801). So an ignored create is followed by the
  /// edit it was. Without [_replay] there is no telling the two apart, and the
  /// create's answer is taken as it always was.
  ///
  /// [uid]'s: a session that changed while it waited sends nothing, and
  /// answers null, the pass dropping the row.
  Future<Workout?> _sendPending(Workout workout, String uid) async {
    if (_namedSent(workout) case final wait?) await wait;
    if (userId != uid) return null;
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
      if (userId != uid) return null;
      return _remoteService.editWorkout(workout);
    }
    if (created) return row;
    if (userId != uid) return null;
    return _remoteService.editWorkout(workout);
  }

  /// The edit lands in memory and the mirror first, owed to the server
  /// (#916): an app killed while the request is out keeps it, and
  /// [syncPendingWorkouts] sends it if this one doesn't land.
  Future<void> editWorkout(Workout workout) async {
    analytics?.workoutEdited(field: .sets);
    final uid = userId;
    // in the row's turn (docs/owed-writes.md), for the session it was made in
    final written = await _turns.run(workout.id, () async {
      if (userId != uid) return null;
      _workouts[workout.id] = workout;
      _owedHere.add(workout.id);
      final written = _wrote(workout.id);
      notifyListeners();

      // The one empty copy that is authoritative: the user took every set out.
      // The mirror keeps a workout's exercises whenever a copy arrives without
      // any — that is what stops a shallow payload stripping it
      // (heart-of-yours#85) — so an edit that emptied it has to say so by
      // dropping the row, children and all, before the empty one is written.
      if (uid != null && !_carriesDetail(workout)) {
        await _localService.deleteWorkout(workout.id);
        // the session's still: the next one's mirror takes none of it
        if (userId != uid) return null;
      }
      await _storeLocally(workout, uid);
      // written here again: what was counted of it before is past
      if (uid != null && userId == uid) await _forgetCounts(workout.id, uid);
      return written;
    });

    if (written == null || !_remote.allowed || uid == null || userId != uid) return;
    _behind(workout.id, _pushEdit(workout, uid, written));
  }

  Future<void> _pushEdit(Workout workout, String uid, int written) async {
    Workout edited;
    // was it on the server before? A PUT makes nothing: it answers 404 for a
    // workout the server lacks
    final wasUnsynced = !_onServer.contains(workout.id);
    // a write of it already out goes first: an edit that beat its create
    // would find nothing. This one is not among them yet
    final earlier = [...?_sendingOf[workout.id]];
    try {
      await Future.wait(earlier);
      if (_namedSent(workout) case final wait?) await wait;
      // the session's still: never sent under the next one's token
      if (userId != uid) return;
      edited = await _remoteService.editWorkout(workout);
    } catch (error, stacktrace) {
      // a 2xx this build couldn't read: the server has the edit, as sent.
      // Said, once: it lands, so it never comes again
      if (_remote.landedUnread(error)) {
        onError?.call(error, stacktrace: stacktrace);
        edited = _landed(workout);
      } else {
        // A refused or unreachable edit still happened on the device, and is
        // owed: the mirror's row stays unsynced. A 404 of one the server has
        // yet to have is its create's to answer, not a refusal
        if (wasUnsynced && _remote.isGone(error)) return;
        await _noteAnswer(workout, error, stacktrace, uid, sentAt: written);
        return;
      }
    }

    // the answer in a turn of its own, the row read again
    await _turns.run(workout.id, () async {
      // the server's answer is had, whatever the device keeps of it
      if (userId == uid) await _forgetCounts(workout.id, uid);
      if (userId != uid || !_isLast(workout.id, written) || !_workouts.containsKey(workout.id)) return;
      // landed: a page asked for before is older than it
      _holdHere(edited.id);
      _absorb([edited]);
      if (edited.id != workout.id) {
        _workouts.remove(workout.id);
      }
      _historyWritten();
      await _localService.storeWorkoutHistory([edited], uid);
    });
  }

  /// Throws [NamedNotYetSent] while an exercise [workout] names is not on
  /// the server yet ([namedFirst]).
  ///
  /// Null without a [namedFirst], so a send waits on nothing it needn't.
  Future<void>? _namedSent(Workout workout) {
    final first = namedFirst;
    if (first == null) return null;
    return () async {
      if (!await first([for (final exercise in workout) exercise.exercise.id])) throw const NamedNotYetSent();
    }();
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
    if (_workouts[workoutId] case final Workout held when _isStripped(held) && _remote.allowed && uid != null) {
      return _patchStripped(workoutId, uid, start: start, end: end);
    }
    // in the row's turn (docs/owed-writes.md), the row read there
    final moved = await _turns.run(workoutId, () async {
      final workout = _workouts[workoutId];
      if (workout == null || userId != uid) return null;
      // as it was, should the server refuse the move
      final before = (start: workout.start, end: workout.end, pauses: workout.pauses);
      // a fuller write of it still owed stays owed when the PATCH lands
      final owedBefore = _owedHere.contains(workoutId);
      if (start != null) workout.start = start;
      if (end != null) workout.end = end;
      // what the server does to a PATCH that moves either end
      if (workout.end case DateTime end) {
        workout.pauses = _clipPauses(workout.pauses, workout.start, end);
      }
      final written = _wrote(workoutId);
      _owedHere.add(workoutId);
      await _storeLocally(workout, uid);
      if (uid != null && userId == uid) await _forgetCounts(workoutId, uid);
      // the session's still, or the PATCH would go out under the next one
      if (userId != uid) return null;
      return (workout: workout, before: before, owedBefore: owedBefore, written: written);
    });
    if (moved == null) return null;
    final (:workout, :before, :owedBefore, :written) = moved;
    if (!_remote.allowed || uid == null) return workout;
    _behind(
      workoutId,
      _patchTimes(workout, uid, written, start: start, end: end, before: before, owedBefore: owedBefore),
    );
    return workout;
  }

  Future<void> _patchTimes(
    Workout workout,
    String uid,
    int written, {
    DateTime? start,
    DateTime? end,
    required ({DateTime start, DateTime? end, List<WorkoutPause> pauses}) before,
    required bool owedBefore,
  }) async {
    Workout patched;
    // a write of it already out goes first: a PATCH that beat its create
    // would find nothing. This one is not among them yet
    final earlier = [...?_sendingOf[workout.id]];
    try {
      await Future.wait(earlier);
      if (userId != uid) return;
      patched = await _remoteService.patchWorkout(workout.id, start: start, end: end);
    } on Object catch (error, stacktrace) {
      if (!_remote.landedUnread(error)) return _patchFailed(workout, uid, written, error, stacktrace, before: before);
      // a 2xx this build couldn't read: the server moved them, as sent. Said
      // once
      onError?.call(error, stacktrace: stacktrace);
      patched = _landed(workout);
    }
    await _patched(workout, patched, uid, written, owedBefore: owedBefore);
  }

  Future<void> _patchFailed(
    Workout workout,
    String uid,
    int written,
    Object error,
    StackTrace stacktrace, {
    required ({DateTime start, DateTime? end, List<WorkoutPause> pauses}) before,
  }) async {
    // a 404 of one the server has yet to have is expected: owed, and the
    // next sync sends the whole workout, its times with it, unreported
    if (_remote.isGone(error) && !_onServer.contains(workout.id)) return;
    onError?.call(error, stacktrace: stacktrace);
    // refused: the server's word on the times stands, and the move is
    // taken back rather than owed for ever. Anything else: owed
    if (_remote.owedAnswerOf(error) != .refused) return;
    // in a turn of its own, the row read again: taken back only if nothing
    // was written of it since
    await _turns.run(workout.id, () async {
      final now = _workouts[workout.id];
      if (userId != uid || !_isLast(workout.id, written) || now == null) return;
      now
        ..start = before.start
        ..end = before.end
        ..pauses = before.pauses;
      _wrote(now.id);
      await _storeLocally(now, uid);
    });
  }

  /// [patched], the server's answer to moving [workout]'s times, applied in
  /// the row's turn if [written] is still its last write.
  Future<void> _patched(Workout workout, Workout patched, String uid, int written, {required bool owedBefore}) {
    return _turns.run(workout.id, () async {
      final held = _workouts[workout.id];
      if (userId != uid || !_isLast(workout.id, written) || held == null) return;
      // the times are the server's now, but an edit of the sets owed before
      // them is not: only the times are taken from the echo, the row stays
      // owed, and the next sync sends it whole
      if (owedBefore) {
        _touched(workout.id);
        held
          ..start = patched.start
          ..end = patched.end
          ..pauses = patched.pauses;
        _historyWritten();
        return;
      }
      // landed: a page asked for before is older than it
      _holdHere(patched.id);
      _absorb([patched]);
      _historyWritten();
      await _localService.storeWorkoutHistory([patched], uid);
    });
  }

  /// The times of a stripped copy, the server's way: its answer replaces it.
  Future<Workout?> _patchStripped(String workoutId, String uid, {DateTime? start, DateTime? end}) async {
    try {
      final patched = await _remoteService.patchWorkout(workoutId, start: start, end: end);
      // the answer in the row's turn
      return await _turns.run(workoutId, () async {
        if (userId != uid || !_workouts.containsKey(workoutId)) return null;
        _wrote(workoutId);
        _absorb([patched]);
        await _localService.storeWorkoutHistory([patched], uid);
        _historyWritten();
        return _workouts[workoutId];
      });
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      return null;
    }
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
        // gone here: the server is told behind it, and a delete it can't be
        // told of is owed (#916), to whoever cancelled it
        if (userId case final String uid) _behind(id, _deleteWorkout(id, owner: uid));
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
      }
    }
    _activeWorkoutId = null;
    _latestMarkedSet = null;
    notifyListeners();
  }

  /// Gone here already; the server's copy is asked to follow. One the server
  /// no longer has is gone either way, and any other failure is reported
  /// rather than thrown at the screen that deleted it.
  ///
  /// A delete the server could not be told of is owed (#801): noted in the
  /// store, kept out of every page that still lists the workout, and sent
  /// again with [syncPendingWorkouts].
  ///
  /// A write of the workout still on its way goes first: a delete that beat
  /// its create would find nothing, and the create would bring it back.
  Future<void> _deleteWorkout(String workoutId, {String? owner}) async {
    final uid = owner ?? userId;
    if (!_remote.allowed) {
      // an account whose server is closed to it for now (a token on its
      // way, a replay running): owed, or the workout comes back with the
      // next read. An anonymous session owes nothing
      if (_remote.account && uid != null && userId == uid) await _owed?.oweWorkoutDelete(workoutId, uid);
      return;
    }
    await landed(workoutId);
    // the session changed while it waited: never sent under the next one's
    // token, and owed to its own, or the workout comes back for it
    if (userId != uid) {
      if (uid != null) await _owed?.oweWorkoutDelete(workoutId, uid);
      return;
    }
    try {
      await _remoteService.deleteWorkout(workoutId);
    } on Object catch (error, stacktrace) {
      // a 2xx this build couldn't read: the server deleted it. Said once
      if (_remote.landedUnread(error)) {
        onError?.call(error, stacktrace: stacktrace);
        if (uid != null) await _forgetCounts(workoutId, uid);
        return;
      }
      // the API's 404 of it is what a delete asks for: done, and nothing to
      // say. Anything else, a refusal of the row or a gateway's 404 among it,
      // is owed (#917): a delete never gives up, or the workout comes back
      final done = _remote.owedAnswerOf(error) == .refused && _remote.isGone(error);
      if (!done) {
        onError?.call(error, stacktrace: stacktrace);
        if (uid != null) await _owed?.oweWorkoutDelete(workoutId, uid);
        return;
      }
    }
    // gone from the server: what was counted of it goes too
    if (uid != null) await _forgetCounts(workoutId, uid);
  }

  /// Sends the deletes the server is still owed. One it no longer has the
  /// workout for, or refuses for good, is settled like one that landed:
  /// asking again would get the same answer at every launch.
  Future<void> _sendOwedDeletes(String id) async {
    final owed = _owed;
    if (owed == null) return;
    for (final workoutId in await owed.owedWorkoutDeletes(id)) {
      // each one the session's, and the server's to hear: a sign-out or a
      // replay meanwhile leaves the rest for later
      if (userId != id || !_remote.allowed) return;
      try {
        await _remoteService.deleteWorkout(workoutId);
      } on Object catch (error, stacktrace) {
        // a 2xx this build couldn't read: done, as one it could. Said once
        if (_remote.landedUnread(error)) {
          onError?.call(error, stacktrace: stacktrace);
          await _remote.answered(kind: _owedDeleteKind, rowId: workoutId, userId: id);
          await _remote.answered(kind: _deleteSpentKind, rowId: workoutId, userId: id);
          await _forgetCounts(workoutId, id);
          await owed.settleWorkoutDelete(workoutId, id);
          continue;
        }
        // the API's 404 of it is what a delete asks for: done, and nothing
        // to say. A gateway's, or one with no code, says nothing of the row
        // (#917)
        // a delete never gives up: let go, the workout would come back with
        // the next read. One skipped three launches is reported once, and
        // stays owed: a request a launch is cheap
        final answer = await _remote.owedAnswerFor(error, kind: _owedDeleteKind, rowId: workoutId, userId: id);
        final spent = answer == .refused && _remote.owedAnswerOf(error) == .skip;
        switch (answer) {
          case .refused when _remote.isGone(error) && !spent:
            break;
          // refused, or skipped three launches: never settled, as the
          // workout would come back. Said once, owed still
          case .refused:
            if (await _remote.firstTime(kind: _deleteSpentKind, rowId: workoutId, userId: id)) {
              onError?.call(error, stacktrace: stacktrace);
            }
            continue;
          case .skip || .later:
            // said once a launch: the same answer comes at every pass
            if (_reportedDeletes.add(workoutId)) onError?.call(error, stacktrace: stacktrace);
            continue;
          case .offline:
            return;
        }
      }
      await _remote.answered(kind: _owedDeleteKind, rowId: workoutId, userId: id);
      await _remote.answered(kind: _deleteSpentKind, rowId: workoutId, userId: id);
      await _forgetCounts(workoutId, id);
      await owed.settleWorkoutDelete(workoutId, id);
    }
  }

  /// Forgets [workoutId] here, on the device, then on the server. A device
  /// that refuses keeps it: it comes back to memory as it was, and the error
  /// goes to the caller to say so.
  Future<void> deleteWorkout(String workoutId) async {
    final uid = userId;
    // in the row's turn: an answer applied after it finds the row gone. The
    // session's: one that changed while the turn was waited for deletes
    // nothing of the next's
    final deleted = await _turns.run(workoutId, () async {
      if (userId != uid) return false;
      // an answer for a write still out must not bring it back
      _wrote(workoutId);
      final removed = _workouts.remove(workoutId);
      final wasOwed = _owedHere.remove(workoutId);
      final images = _progress.where((image) => image.workoutId == workoutId).toList();
      _progress.removeWhere((image) => image.workoutId == workoutId);
      try {
        await _localService.deleteWorkout(workoutId);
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
      // gone here: a resend still queued for it is cancelled, never waited
      // on (docs/owed-writes.md). One already in flight goes first
      if (_queuedPass[workoutId] case final out?) _release(workoutId, out);
      return userId == uid;
    });
    if (!deleted) return;
    return _deleteWorkout(workoutId, owner: uid);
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
      return await _remoteService.getWorkouts(userId, pageSize: pageSize, since: since);
    } catch (error, s) {
      onError?.call(error, stacktrace: s);
      return null;
    }
  }

  Future<void> initHistory() async {
    if (userId case String id) {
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
        await _merge(local ?? const [], mirrorAsked, id);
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
        final asked = _writesAsked();
        final workouts = await _getRemoteHistory(id);
        if (workouts != null && userId == id) {
          await _take(workouts, id, writtenAt: asked);
          _advanceHistory(workouts);
          _historyRevision++;
        }
      });
      if (userId != id) return;
      _loadingMoreHistory = false;
      _shown();

      // heal workouts stranded locally by an earlier failed network save
      await _step(syncPendingWorkouts);
      if (userId != id) return;
      notifyListeners();

      // Without the remote leg there is nobody to ask: what follows waits
      // for an account, like every other remote call.
      if (!_remote.allowed) return;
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
      // after the flag: this can be a request per workout, and the list
      // should not wait for it. One pass at a time — History's own visit
      // runs this too, and would otherwise start a second over the same rows.
      await (_healing ??= _healStrippedHistory(id).whenComplete(() => _healing = null));
    }
  }

  Future<void>? _healing;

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

  /// Ids the feed deleted this session. A read of the store that began
  /// before the delete would otherwise put one back in memory.
  final _deletedByFeed = <String>{};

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
  Future<({bool read, bool changed})> _follow(LocalWorkoutFeedService feed, String id) async {
    var since = await feed.getWorkoutFeedCursor(id);
    var read = false;
    var changed = false;
    void change() => changed = true;
    // copies the store refused on this read: asked for at the next one
    final refused = <String>{};
    try {
      // each row's write counter as the page was asked for (docs/owed-writes.md)
      var asked = <String, int>{};
      for (final _ in Iterable<void>.generate(_feedPages)) {
        if (userId != id) break;
        final WorkoutChangesPage page;
        try {
          asked = _writesAsked();
          page = await _remoteService.getWorkoutChanges(since: since);
        } catch (error, stacktrace) {
          if ((since, error) case (String(), ServerRefusal(status: 400, :final code))) {
            // a cursor the server gave and now refuses, it refuses at every
            // launch: the place goes, and the read starts over. A stale one is
            // from before the server's database moved, and is no fault
            if (code != 'stale_cursor') onError?.call(error, stacktrace: stacktrace);
            await feed.storeWorkoutFeedCursor(id, null);
            since = null;
            continue;
          }
          onError?.call(error, stacktrace: stacktrace);
          break;
        }
        if (userId != id) break;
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
          if (refusals < _refusalsBeforePiecewise) break;
          refused.addAll(await _applyPiecewise(page, feed, id, changed: change, writtenAt: asked));
          _refusals.remove(place);
        }
        if (userId != id) break;
        final next = page.cursor;
        if (next != null && next != since) await feed.storeWorkoutFeedCursor(id, next);
        // no further page, or a server that says there is one where this one was
        if (!page.hasMore || next == null || next == since) break;
        since = next;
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
    final taken = copies.where((workout) => !owed.contains(workout.id)).toList();
    if (taken.isEmpty) return;
    // in the rows' turns, all at once: one written here since the feed was
    // asked for is the device's, and stays. The rest are stored in one write
    final settled = await _turns.runAll(taken.map((workout) => workout.id), () async {
      if (userId != id) return const <Workout>[];
      final passing = taken.where((workout) => !_writtenHereSince(workout.id, writtenAt)).toList();
      if (passing.isEmpty) return passing;
      final differs = passing.any((workout) => _reads(_workouts[workout.id]) != _reads(workout));
      for (final workout in passing.where((workout) => !_carriesDetail(workout))) {
        await _localService.deleteWorkout(workout.id);
      }
      await _localService.storeWorkoutHistory(passing, id);
      if (userId != id) return const <Workout>[];
      for (final workout in passing) {
        _touched(workout.id);
        _workouts[workout.id] = workout;
        _onServer.add(workout.id);
        _owedHere.remove(workout.id);
        _deletedByFeed.remove(workout.id);
      }
      if (differs) changed();
      return passing;
    });
    if (userId != id) return;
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
    final gone = [
      for (final workoutId in workoutIds)
        if (!unsent.contains(workoutId) && workoutId != _activeWorkoutId) workoutId,
    ];
    if (gone.isEmpty) return;
    final stored = await feed.heldWorkouts(gone, id);
    if (userId != id) return;
    // in each row's turn: one written here since the feed was read is the
    // device's, and stays. Answers whether it was dropped
    Future<bool> drop(String workoutId) {
      return _turns.run(workoutId, () async {
        if (userId != id || _writtenHereSince(workoutId, writtenAt)) return false;
        // gone: a copy read of it before is older than this, and a page
        // asked for before never brings it back
        _touched(workoutId);
        _holdHere(workoutId);
        _deletedByFeed.add(workoutId);
        _onServer.remove(workoutId);
        _owedHere.remove(workoutId);
        if (_workouts.remove(workoutId) != null || stored.contains(workoutId)) changed();
        _progress.removeWhere((image) => image.workoutId == workoutId);
        await _localService.deleteWorkout(workoutId);
        if (owedDeletes.contains(workoutId)) await _owed?.settleWorkoutDelete(workoutId, id);
        return true;
      });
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
    for (var offset = 0; offset < due.length; offset += _healBatch) {
      if (userId != id) return;
      final chunk = due.skip(offset).take(_healBatch).toList();
      final asked = _writesAsked();
      final List<Workout?> answers;
      try {
        answers = await Future.wait(chunk.map((workoutId) => _detailOf(id, workoutId)));
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
        return;
      }
      if (userId != id) return;
      final fresh = answers.nonNulls.toList();
      final readable = fresh.map((workout) => workout.id).toSet();
      // still not readable here, or gone, which the feed brings as a delete
      final unreadable = chunk.where((workoutId) => !readable.contains(workoutId)).toList();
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
    }
  }

  /// Puts what the store holds in memory, less what the feed deleted since
  /// the read began.
  ///
  /// In the rows' turns, against [writtenAt], each row's write counter as the
  /// mirror was asked: one written here since is the device's, and stays.
  /// The mirror's own flag is the truth of what it owes: a copy from it is
  /// what [_owedHere] and [_onServer] are read from, never an editor's.
  ///
  /// [uid]'s rows: a session that changed while they were read, or while the
  /// turns were waited for, takes none. A row the feed deleted meanwhile is
  /// not put back, read in the turn.
  Future<void> _merge(Iterable<Workout> local, Map<String, int> writtenAt, String uid) {
    final rows = local.toList();
    return _turns.runAll(rows.map((workout) => workout.id), () {
      if (userId != uid) return;
      for (final workout in rows.where(
        (workout) => !_deletedByFeed.contains(workout.id) && !_writtenSince(workout.id, writtenAt),
      )) {
        _workouts[workout.id] = workout;
        if (workout.synced) {
          _onServer.add(workout.id);
          _owedHere.remove(workout.id);
        } else {
          _owedHere.add(workout.id);
        }
      }
    });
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
  Future<void> _healStrippedHistory(String id) async {
    final stripped = [
      for (final workout in _workouts.values)
        if (_isStripped(workout) && !_healChecked.contains(workout.id)) workout.id,
    ];

    for (var offset = 0; offset < stripped.length; offset += _healBatch) {
      final chunk = stripped.skip(offset).take(_healBatch).toList();
      _healChecked.addAll(chunk);
      final writtenAt = {for (final each in chunk) each: _heldHere[each] ?? 0};

      final List<Workout?> answers;
      try {
        answers = await Future.wait(chunk.map((workoutId) => _detailOf(id, workoutId)));
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
        // not answered, so not checked: a later visit to History, once the
        // network is back, should ask again
        _healChecked.removeAll(chunk);
        break;
      }
      // signed out mid-pass: whatever came back is the previous user's
      if (userId != id) return;

      final healed = [
        for (final answer in answers)
          if (answer != null && _carriesDetail(answer)) answer,
      ];
      if (healed.isEmpty) continue;

      // in the rows' turns, against a write made here since it was asked
      try {
        await _turns.runAll(healed.map((answer) => answer.id), () async {
          final passing = healed.where((answer) => !_writtenHereSince(answer.id, writtenAt)).toList();
          if (userId != id || passing.isEmpty) return;
          await _localService.storeWorkoutHistory(passing, id);
          if (userId != id) return;
          _absorb(passing);
        });
      } catch (error, stacktrace) {
        // the mirror's problem with these rows, not the server's with the rest
        onError?.call(error, stacktrace: stacktrace);
        continue;
      }
      if (userId != id) return;
      notifyListeners();
    }
  }

  /// The server's copy of one of the user's own workouts, or null when the
  /// server answered with anything but the workout — a refusal is still an
  /// answer about this one, and so is a workout this build cannot read, the
  /// whole answer or its shape: asking again would get the same one. Not
  /// reaching it, or a server that failed or asked to wait, throws, and the
  /// pass is tried again later.
  Future<Workout?> _detailOf(String id, String workoutId) async {
    try {
      return await _remoteService.getTargetWorkout(
        requesterId: id,
        targetUserId: id,
        workoutId: workoutId,
      );
    } catch (error) {
      switch (_remote.failureOf(error)) {
        // a 404 with a code or without, a refusal, an answer this build
        // cannot read: asking again would get the same one
        case .gone || .answered:
          return null;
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

      final asked = _writesAsked();
      final workouts = await _getRemoteHistory(id, since: _historyCursor);
      // the last session's page (#671)
      if (userId != id) return;
      // A null return means the fetch threw (a valid page is a possibly-empty
      // list) — surface it so the tail can offer a retry.
      if (workouts != null) {
        await _take(workouts, id, writtenAt: asked);
        _advanceHistory(workouts);
        _historyRevision++;
      } else {
        _historyPageError = true;
      }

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
      final asked = _writesAsked();
      final page = await _getRemoteHistory(id, since: _historyCursor);
      // the last session's page (#671); Backfill stops on its own uid check
      if (userId != id) return (stored: 0, more: false);
      if (page == null) throw const HistoryUnavailable();

      await _take(page, id, writtenAt: asked);
      _advanceHistory(page);
      _historyWritten();
      return (stored: page.length, more: _hasMoreHistory);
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
    final taken = page.where((workout) => !owed.contains(workout.id)).toList();
    if (taken.isEmpty) return false;
    // in the rows' turns, all at once: one written here since the page was
    // asked for is the device's, and stays. The rest go in one write
    return _turns.runAll(taken.map((workout) => workout.id), () async {
      if (userId != id) return false;
      final passing = taken.where((workout) => !_writtenHereSince(workout.id, writtenAt)).toList();
      if (passing.isEmpty) return false;
      final changed = passing.any((workout) => _reads(_workouts[workout.id]) != _reads(workout));
      await _localService.storeWorkoutHistory(passing, id);
      if (userId != id) return false;
      _absorb(passing);
      return changed;
    });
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
        await _turns.run(workoutId, () {
          if (userId != id || (_touches[workoutId] ?? 0) != touchedAt) return;
          if ((fresh, _workouts[workoutId]) case (final Workout fresh, final Workout held)) {
            _keepEnergy(fresh, from: held);
            _workouts[workoutId] = fresh;
          }
        });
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
    if (error is NamedNotYetSent) return null;
    final answer = await _remote.owedAnswerFor(error, kind: _owedKind, rowId: workout.id, userId: uid);
    if (answer != .refused) {
      // said once a launch: the same answer comes at every pass
      if (_reported.add(workout.id)) onError?.call(error, stacktrace: stacktrace);
      return answer;
    }
    if (error case ServerRefusal(code: 'unknown_exercise')) {
      // with nothing to say whether what it names is on the server yet, the
      // exercise's to answer for: owed, sent again, never refused for it
      final first = namedFirst;
      if (first == null) return .later;
      if (!await first([for (final exercise in workout) exercise.exercise.id])) return null;
    }
    // with nobody to tell, a refusal is never kept silently: owed, and sent
    // again ([hearsRefusals])
    if (!hearsRefusals) return .later;
    // the server's word is the server's whatever the build; this build's
    // skips are this build's, and a new one starts again on them
    final kind = switch (_remote.owedAnswerOf(error)) {
      .skip => _skipRefusedKind,
      .offline || .later || .refused => _refusedKind,
    };
    // in the row's turn, against the counter it was sent at: written since,
    // the copy refused is not the one there, and the new one goes. Counted,
    // and told, only for the session that can hear it. Its skip count is
    // kept: refused for its skips, it stays refused until it lands or is
    // deleted ([_forgetCounts])
    final refusedNow = await _turns.run(workout.id, () async {
      if (userId != uid || (_writes[workout.id] ?? 0) != sentAt || !_workouts.containsKey(workout.id)) return false;
      if (await _remote.firstTime(kind: kind, rowId: workout.id, userId: uid) && userId == uid) {
        onError?.call(error, stacktrace: stacktrace);
        // it will never reach the account as it is: the user hears, once
        _say(() => _onWorkoutRefused?.call(workout) ?? false);
      }
      return true;
    });
    return refusedNow ? .refused : .later;
  }

  /// The rows whose failed send was reported this launch (#917).
  final _reported = <String>{};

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
      link = await _remoteService.getWorkoutUploadLink(workout.id);
    } catch (error, stacktrace) {
      // no link: the photo stays off the workout, and the failure is reported
      onError?.call(error, stacktrace: stacktrace);
      return null;
    }
    final (cred, destinationUrl) = link;
    if (cred != null) {
      // upload file
      final upload = ('file', image.$1, contentType: image.mimeType, filename: image.name);
      final uploaded = await _remoteService.uploadFile(cred, upload);
      if (uploaded && destinationUrl != null) {
        // we'll continue working with the local image for now, by parsing the URL for the data we need
        final local = WorkoutImage.local(destinationUrl, workout.id, image.$1);
        // save it locally
        workout.images?[local.id] = local;
        await _localService.updateWorkout(workoutId: workout.id, images: workout.images?.values, name: workout.name);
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
    if (activeWorkout case Workout workout) {
      final saved = await _remoteService.saveWorkout(workout);
      return attachImageToWorkout(saved, image);
    }
    return null;
  }

  Future<void> detachImageFromWorkout(Workout workout, WorkoutImage image) async {
    if (!_remote.allowed) return;
    final bool detached;
    try {
      detached = await _remoteService.deleteWorkoutImage(workout.id, image.key);
    } catch (error, stacktrace) {
      // still on the server, so still on the workout: reported, not thrown
      onError?.call(error, stacktrace: stacktrace);
      return;
    }
    if (detached) {
      _workouts[workout.id]?.images?.remove(image.id);
      _progress.removeWhere((each) => each.id == image.id);
      await _localService.updateWorkout(workoutId: workout.id, images: workout.images?.values, name: workout.name);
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

/// Compares two [WorkoutImage] instances for sorting.
///
/// Images are sorted first by workout ID in descending order (newer workouts first),
/// then by image ID in ascending order within the same workout.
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

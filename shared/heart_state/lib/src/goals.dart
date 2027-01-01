import 'dart:async';
import 'dart:collection';

import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'refusals.dart';
import 'remote.dart';

/// The local half of goal storage.
///
/// [GoalService] covers what both ends can do; these three are the bookkeeping
/// local-first sync needs and the server has no use for. It lives here rather
/// than in `heart_models` so this package keeps depending on nothing but model
/// interfaces — `LocalDatabase` satisfies it through an adapter in the app.
abstract interface class LocalGoalService implements GoalService {
  /// Replaces the server's view of one slice of this user's goals — live or
  /// archived — marking each one synced and leaving unsynced writes untouched.
  Future<void> storeGoals(Iterable<Goal> goals, String userId, {bool archived});

  /// Goals written locally that the server has not confirmed.
  Future<Iterable<Goal>> unsyncedGoals(String userId);

  /// Rewrites a local row under the id the server gave it, and marks it synced.
  Future<void> reconcileGoalId(String localId, Goal saved, String userId);
}

/// A rung the app has just noticed was met, and the goal it belongs to.
///
/// Returned by [Goals.observeProgress] and [Goals.stampCrossed] so a caller
/// can say so — the workout summary congratulates you for the rung the session
/// you just finished earned, and live goal notes (#625) for the one a set just
/// reached.
typedef GoalAchievement = ({Goal goal, GoalStage stage});

extension GoalStageReach on GoalStage {
  /// Whether [value] meets this rung. Pace is the one metric where progress
  /// means going down, so its rungs are met from above.
  bool isMetBy(num value, GoalMetric metric) => metric.lowerIsBetter ? value <= target : value >= target;
}

/// A write the server considered and refused.
///
/// The distinction a local-first list needs is not *which* failure happened but
/// whether repeating it could ever work. An outage, a dropped connection or a
/// 500 are worth retrying forever; a refusal is not — retrying one spends a
/// request on every launch and leaves a goal that looks saved and never will be.
///
/// The server names every refusal with a stable [code] for exactly this, as a
/// `ServerRefusal`, so the client branches on identity rather than on prose
/// that may be reworded. Its throttle (`429 rate_limited`) is the one named
/// refusal that is still transient. A server error is a 5xx and never a
/// refusal, and an unnamed failure — no body, a timeout, a proxy's HTML —
/// never reached the handler at all.
class GoalRejected implements Exception {
  /// The server's stable identifier: `goal_limit`, `goal_scope`,
  /// `goal_cadence_stages`, `goal_not_found`, `goal_stage_not_found`, or the
  /// category default a route has not specialised yet.
  final String code;

  /// The server's human sentence, when it sent one.
  final String? reason;

  const new(this.code, {this.reason});

  /// The account is already at its cap. The only refusal a *valid* create can
  /// hit on state the app cannot see — a goal made on another device and not
  /// yet pulled — so it is worth saying out loud rather than only reporting.
  bool get isAtCapacity => code == 'goal_limit';

  /// The workout credited with a rung is not one the server will accept — it
  /// belongs to someone else, or this device pushed the stamp before the
  /// workout itself landed.
  ///
  /// The achievement is still real; only the attribution was refused. Worth
  /// telling apart so a stamp can be retried without it rather than dropped.
  bool get isUnknownWorkout => code == 'goal_workout_unknown';

  /// Reads a refusal out of whatever the service threw, or null when the
  /// failure could just as well be an outage, or is the server's throttle,
  /// which says "later", not "no".
  static GoalRejected? from(Object? error) {
    return switch (error) {
      ServerRefusal(:final isThrottle) when isThrottle => null,
      ServerRefusal(:final code, :final reason) => GoalRejected(code, reason: reason),
      _ => null,
    };
  }

  @override
  String toString() => reason ?? 'Goal rejected: $code';
}

/// The user's goals, written locally first so they survive a dead network.
///
/// Definitions live on the server; **progress does not** — every goal is
/// measured against stats the app already computes in SQLite, so a goal reads
/// correctly offline. The server's one job beyond storage is remembering that a
/// stage was achieved, which is why [markStageAchieved] pushes.
class Goals with ChangeNotifier, Iterable<Goal> implements SignOutStateSentry {
  /// Whether the exercises [named] are on the server, sending those made
  /// offline first (#917): true lets a goal naming them go now; false leaves
  /// it unsynced, for [pushPending] once they land. Set by the app.
  Future<bool> Function(Iterable<ExerciseId>? named)? namedFirst;

  final LocalGoalService _service;
  final GoalService _remoteService;
  final RemoteAccess _remote;
  final void Function(dynamic error, {dynamic stacktrace})? onError;

  /// How many live goals the server will hold for one user.
  ///
  /// Duplicated from the API deliberately — the cap is enforced inside the
  /// `INSERT` (`WHERE count(...) < 50`) and there is no endpoint that reports
  /// it, so the app cannot learn it. Knowing it lets the UI stop offering a
  /// goal it cannot create; the server stays the one that actually enforces it.
  static const maxActive = 50;

  final _goals = <Goal>[];

  /// The achieved surface — goals that have been archived, shown on the back of
  /// the card. A slice, never mixed into [_goals].
  final _archived = <Goal>[];

  String? userId;

  bool initialized = false;

  /// Whether a server pull has ever succeeded this session.
  ///
  /// The first request after launch can lose a race with token refresh — the
  /// gateway then answers with a non-JSON body and the decode throws. Without
  /// this, that one failure left the card showing only local goals until the
  /// app was relaunched; with it, the next [init] tries again and a successful
  /// pull is never repeated.
  bool _pulled = false;

  new({
    required this._service,
    required this._remoteService,
    this.onError,
    RemoteAccess? remote,
  }) : _remote = remote ?? RemoteAccess();

  @override
  Iterator<Goal> get iterator => _goals.iterator;

  List<Goal> get all => UnmodifiableListView(_goals);

  /// Goals already achieved and put away. Read-only here; the card flips to it.
  List<Goal> get archived => UnmodifiableListView(_archived);

  /// Whether there is an achieved surface worth offering to flip to.
  bool get hasArchived => _archived.isNotEmpty;

  /// Whether the server would refuse another goal.
  ///
  /// Counted locally, so it can disagree with the server when goals were made
  /// on another device and not pulled yet. The create still fails in that case;
  /// this only stops the app offering what it can usually tell is impossible.
  bool get isAtCapacity => _goals.length >= maxActive;

  static Goals of(BuildContext context) => Provider.of<Goals>(context, listen: false);

  static Goals watch(BuildContext context) => Provider.of<Goals>(context, listen: true);

  @override
  void onSignOut() {
    _retired = false;
    _archived.clear();
    _goals.clear();
    userId = null;
    initialized = false;
    _pulled = false;
    _initializing = null;
    notifyListeners();
  }

  /// Paints from the local mirror, then reconciles with the server and retries
  /// anything written while offline. Local first so the card is never blank
  /// waiting on a request.
  ///
  /// Called from two places — the profile screen's first layout and the moment
  /// auth settles — so concurrent callers share one run. Without that they each
  /// reach [pushPending] with the same unsynced row and the server mints a goal
  /// for both, which is how duplicates appeared.
  ///
  /// A caller that joins a run begun while the remote leg was still closed —
  /// the profile's first layout beats the token on a cold start — runs once
  /// more after it: the run it joined read the device alone, and nothing else
  /// pulls this session.
  Future<void> init() async {
    final online = _remote.allowed;
    await _run();
    if (online && !_runWasOnline) await _run();
  }

  Future<void> _run() {
    if (_initializing case final running?) return running;
    _runWasOnline = _remote.allowed;
    return _initializing = _init().whenComplete(() => _initializing = null);
  }

  Future<void>? _initializing;

  /// Whether the latest run began with the remote leg open.
  bool _runWasOnline = false;

  /// The signed-in user's own goals. Goals are read by *whose* they are now —
  /// the server lets one account see another's — and this app only ever asks
  /// for its own.
  Future<Iterable<Goal>> _mine(String id, {bool archived = false}) {
    return _service.getTargetUserGoals(requesterId: id, targetUserId: id, archived: archived);
  }

  Future<void> _init() async {
    if (userId case String id) {
      try {
        // a session that ended while they were read (#671): the last one's
        final live = await _mine(id);
        if (userId != id) return;
        _replace(live);
        final archived = await _mine(id, archived: true);
        if (userId != id) return;
        _archived
          ..clear()
          ..addAll(archived);
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
      }
      if (userId != id) return;
      initialized = true;
      notifyListeners();

      if (!_pulled) await pull();
      await pushPending();
      await _retireCompleted();
    }
  }

  /// Moves finished goals to the achieved surface — at launch, and only at
  /// launch.
  ///
  /// A goal completed *during* a session stays where the user can see it: it
  /// was just earned, and having it vanish from under them mid-session is the
  /// opposite of a reward. The next launch puts it away. Archiving is what
  /// actually moves it, which is also what frees a slot against the cap.
  ///
  /// Runs once per session, not once per [init]. `init` is called from the
  /// profile screen *and* on every auth-state emission — token refresh included
  /// — so tying retirement to it filed a goal away the moment one of those
  /// landed after it was earned, which is exactly what this is meant to prevent.
  Future<void> _retireCompleted() async {
    if (_retired) return;
    _retired = true;

    final finished = _goals.where((goal) => goal.isComplete).toList();
    for (final goal in finished) {
      await archive(goal);
    }
  }

  /// Whether this session has already filed away what it found finished.
  bool _retired = false;

  /// Server wins for anything it has already confirmed.
  ///
  /// Both slices, because the achieved surface is as authoritative as the live
  /// list and neither is paginated — the cap keeps them small.
  Future<void> pull() async {
    if (!_remote.allowed) return;
    if (userId case String id) {
      try {
        await _service.storeGoals(
          await _remoteService.getTargetUserGoals(requesterId: id, targetUserId: id),
          id,
        );
        await _service.storeGoals(
          await _remoteService.getTargetUserGoals(requesterId: id, targetUserId: id, archived: true),
          id,
          archived: true,
        );
        _replace(await _mine(id));
        _archived
          ..clear()
          ..addAll(await _mine(id, archived: true));
        _pulled = true;
        notifyListeners();
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
      }
    }
  }

  Future<Goal> create(Goal goal) async {
    final id = userId!;
    final local = await _service.createGoal(Goal.inDeadlineOrder(goal), id);
    _goals.add(local);
    notifyListeners();

    // A refused create has nothing on the server to reconcile against, so the
    // local row goes with it — left behind it would retry on every launch and
    // sit in the list looking saved. Rethrown because a create is something the
    // user just asked for and is still watching.
    return _push(local, () => _remoteService.createGoal(local, id), onRejected: _discard);
  }

  Future<Goal> update(Goal goal) async {
    final id = userId!;
    final goalId = goal.id!;

    // A rung added to a finished ladder gives it somewhere left to go, so it
    // belongs back where the user is working. Only ever revives — a goal
    // completed mid-session must not file itself away under them.
    final wasArchived = _archived.any((each) => each.id == goalId);
    if (wasArchived && !goal.isComplete) return revive(goal);

    final local = await _service.updateGoal(goalId, Goal.inDeadlineOrder(goal), id);
    _swap(goalId, local);
    notifyListeners();

    // The server still holds the goal, so it holds the truth: let its version
    // win rather than keeping an edit it has refused.
    return _push(local, () => _remoteService.updateGoal(goalId, local, id), onRejected: _revert);
  }

  /// Puts a finished goal away on the achieved surface.
  ///
  /// Archiving is the move, not a display flag: the server counts only
  /// non-archived goals against the cap, so this is what frees a slot.
  Future<Goal> archive(Goal goal) => _setArchived(goal, true);

  /// Brings an achieved goal back to the live list.
  ///
  /// What adding a rung to a finished ladder does — the goal has somewhere left
  /// to go, so it belongs where the user is working.
  Future<Goal> revive(Goal goal) => _setArchived(goal, false);

  Future<Goal> _setArchived(Goal goal, bool archived) async {
    final id = userId!;
    final goalId = goal.id!;
    // Ordered here too. Reviving comes through this path rather than [update],
    // so without it a rung added to a finished ladder kept the position it was
    // typed in — visible the moment the new one is due before an existing one.
    final moved = Goal.inDeadlineOrder(goal).copyWith(archived: archived);

    final (from, to) = switch (archived) {
      true => (_goals, _archived),
      false => (_archived, _goals),
    };
    from.removeWhere((each) => each.id == goalId);
    to.removeWhere((each) => each.id == goalId);
    to.add(moved);
    notifyListeners();

    final local = await _service.updateGoal(goalId, moved, id);
    return _push(local, () => _remoteService.updateGoal(goalId, local, id), onRejected: _revert);
  }

  Future<void> remove(Goal goal) async {
    final id = userId!;
    final goalId = goal.id!;
    _goals.removeWhere((each) => each.id == goalId);
    _archived.removeWhere((each) => each.id == goalId);
    notifyListeners();

    await _service.deleteGoal(goalId, id);
    if (!_remote.allowed) return;
    try {
      await _remoteService.deleteGoal(goalId, id);
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// Stamps a stage the first time the app observes its target being met.
  /// Idempotent on both ends, so a re-observation is harmless.
  Future<Goal> markStageAchieved(
    String goalId,
    String stageId,
    DateTime achievedAt, {
    String? achievedBy,
  }) async {
    final id = userId!;
    final local = await _service.markStageAchieved(goalId, stageId, id, achievedAt, achievedBy: achievedBy);
    _swap(goalId, local);
    notifyListeners();

    try {
      return await _push(
        local,
        () => _remoteService.markStageAchieved(goalId, stageId, id, achievedAt, achievedBy: achievedBy),
        onRejected: _revert,
      );
    } on GoalRejected catch (rejection) {
      // The achievement is real; only the credit was refused — the workout is
      // one the server will not accept, usually because this device stamped the
      // rung before the workout itself finished landing. Losing the rung over a
      // link nobody asked for would be the wrong trade, so it is re-sent
      // unattributed. Once.
      if (!rejection.isUnknownWorkout || achievedBy == null) rethrow;
      return markStageAchieved(goalId, stageId, achievedAt);
    }
  }

  /// Records every rung whose target the user has now met.
  ///
  /// Progress is computed locally, so nothing here knows how to measure a goal
  /// — [valueOf] resolves a goal's current value in stored units, and this
  /// decides what that means. Keeping the measuring outside is what lets the
  /// rule be tested without a database, a chart or a workout.
  ///
  /// - Recurring goals are skipped: a cadence goal resets each period and is
  ///   never "done", which is why the server gives it exactly one stage.
  /// - Every unachieved rung is checked, not just the current one, so a single
  ///   session that clears two at once records both.
  /// - Already-stamped rungs are left alone, so the timestamp keeps saying when
  ///   the target was *first* met rather than when the app last looked.
  /// Returns the rungs newly stamped by this pass, in the order they were met,
  /// so the caller can announce them. Empty when nothing changed — which is the
  /// common case, since this runs on every profile build.
  /// [achievedBy] credits a workout with whatever this pass stamps — posterity,
  /// and a link the goal detail renders back to that session. Supplied only
  /// where the answer is known: the workout summary knows which session just
  /// ended, a profile build does not, and a wrong attribution is worse than
  /// none. The server rejects an id the caller does not own.
  ///
  /// A goal [setAside] answers true for — one a running program overrides —
  /// is not judged at all.
  Future<List<GoalAchievement>> observeProgress(
    Future<num?> Function(Goal goal) valueOf, {
    String? achievedBy,
    bool Function(Goal goal)? setAside,
  }) async {
    final achieved = <GoalAchievement>[];
    if (userId == null) return achieved;

    for (final goal in List.of(_goals)) {
      if (goal.cadence != null || goal.isComplete || goal.id == null) continue;
      if (setAside?.call(goal) ?? false) continue;

      final num? value;
      try {
        value = await valueOf(goal);
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
        continue;
      }
      if (value == null) continue;

      for (final stage in goal.stages) {
        if (stage.isAchieved || stage.id == null) continue;
        if (!stage.isMetBy(value, goal.metric)) continue;

        try {
          final stamped = await markStageAchieved(
            goal.id!,
            stage.id!,
            DateTime.timestamp(),
            achievedBy: achievedBy,
          );
          achieved.add((goal: stamped, stage: stage));
        } on GoalRejected catch (rejection, stacktrace) {
          // Nobody asked for this one — it is the app noticing on the user's
          // behalf — so a refusal is reported, not raised, and the remaining
          // rungs still get their look.
          onError?.call(rejection, stacktrace: stacktrace);
        }
      }
    }

    return achieved;
  }

  /// Stamps the rungs in [crossed] — what one session carried over the line
  /// (#625) — and hands [crossed] back with each goal as it now stands, for
  /// the caller to announce.
  ///
  /// Which rungs a session crossed is the caller's to work out: the workout
  /// summary and the note over a workout in progress ask the same question of
  /// the same numbers, and the answer has to be one answer. This only records
  /// it.
  ///
  /// - A recurring goal's rung passes through unstamped: it resets each
  ///   period and is never "done", so there is nothing to record — only
  ///   something worth saying once.
  /// - A rung already stamped keeps its timestamp, which says when the target
  ///   was *first* met.
  /// - A refusal is reported, not raised, and the rung is still announced: the
  ///   session did reach it, whatever the server made of the credit.
  Future<List<GoalAchievement>> stampCrossed(List<GoalAchievement> crossed, {String? achievedBy}) async {
    if (userId == null) return crossed;
    return [for (final crossing in crossed) await _stamp(crossing, achievedBy: achievedBy)];
  }

  Future<GoalAchievement> _stamp(GoalAchievement crossing, {String? achievedBy}) async {
    final (:goal, :stage) = crossing;
    switch ((goal.id, stage.id)) {
      case (final String goalId, final String stageId) when goal.cadence == null && !stage.isAchieved:
        try {
          final stamped = await markStageAchieved(goalId, stageId, DateTime.timestamp(), achievedBy: achievedBy);
          return (goal: stamped, stage: stage);
        } on GoalRejected catch (rejection, stacktrace) {
          onError?.call(rejection, stacktrace: stacktrace);
          return crossing;
        }
      case _:
        return crossing;
    }
  }

  /// Re-attempts the push for goals persisted locally but never confirmed —
  /// a write made offline, or one that hit a flaky network. Failures are left
  /// unsynced to retry next launch; nothing is ever dropped.
  ///
  /// Never runs twice at once, and never touches a row whose push is already
  /// in flight: each pass POSTs rows nothing else has reconciled yet, and the
  /// server mints a fresh id every time.
  ///
  /// Asked while a pass runs, one more pass follows it, answering every ask
  /// made meanwhile: a goal whose exercise landed mid-pass goes then, not at
  /// the next launch.
  Future<void> pushPending() {
    if (_pushing) return (_pushAfter ??= Completer<void>()).future;
    _pushing = true;
    return _pushPending().whenComplete(() {
      _pushing = false;
      final after = _pushAfter;
      _pushAfter = null;
      if (after != null) after.complete(pushPending());
    });
  }

  bool _pushing = false;

  /// Whoever asked while a pass ran, answered by the pass after it.
  Completer<void>? _pushAfter;

  Future<void> _pushPending() async {
    if (!_remote.allowed) return;
    if (userId case String id) {
      final Iterable<Goal> pending;
      try {
        pending = await _service.unsyncedGoals(id);
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
        return;
      }
      // one at a time: a goal that fails to go out stays pending for the next
      // pass, and costs none of the goals behind it
      for (final goal in pending) {
        if (_inFlight.contains(goal.id)) continue;
        try {
          await _push(goal, () => _remoteService.createGoal(goal, id), onRejected: _discard);
        } catch (error, stacktrace) {
          onError?.call(error, stacktrace: stacktrace);
        }
      }
    }
  }

  /// Sends [send] to the server and adopts whatever comes back — the server
  /// mints the authoritative id.
  ///
  /// A failure the server never saw leaves [local] standing and unsynced, to be
  /// retried; one it saw and refused is handed to [onRejected] to undo, because
  /// retrying it forever would only keep failing. A closed remote leg is the
  /// first kind, without the request: the row waits for an account.
  Future<Goal> _push(
    Goal local,
    Future<Goal> Function() send, {
    required Future<void> Function(Goal local) onRejected,
  }) async {
    if (!_remote.allowed) return local;
    final id = userId!;
    final localId = local.id!;
    // in flight from here: a pass asked for meanwhile (a reauth's) never
    // sends it a second time while it waits on what it names
    _inFlight.add(localId);
    try {
      // what it names, an exercise made offline, goes first: until then the
      // goal waits unsynced, and goes once that lands ([pushPending]) (#917)
      if ((local.exerciseId, namedFirst) case (final String exerciseId, final first?)) {
        try {
          if (!await first([exerciseId])) return local;
        } catch (error, stacktrace) {
          onError?.call(error, stacktrace: stacktrace);
          return local;
        }
      }
      final saved = await send();
      await _service.reconcileGoalId(localId, saved, id);
      _swap(localId, saved);
      notifyListeners();
      return saved;
    } catch (error, stacktrace) {
      // what it names unknown to the server: owed while the exercise is one
      // made offline the server has yet to have, a refusal once it isn't
      if (error case ServerRefusal(code: 'unknown_exercise')) {
        if ((local.exerciseId, namedFirst) case (final String exerciseId, final first?)) {
          if (!await first([exerciseId])) return local;
        }
      }
      if (GoalRejected.from(error) case GoalRejected rejection) {
        await onRejected(local);
        Error.throwWithStackTrace(rejection, stacktrace);
      }
      onError?.call(error, stacktrace: stacktrace);
      return local;
    } finally {
      _inFlight.remove(localId);
    }
  }

  /// Local ids with a push already on the wire.
  ///
  /// A create writes its row unsynced and only reconciles it when the server
  /// answers, so for the length of that round-trip the row looks exactly like
  /// one written offline. Anything reaching [pushPending] inside that window
  /// POSTs it a second time and the server mints a second goal — two identical
  /// goals from one create, down to the shared stage id.
  ///
  /// Not hypothetical: a create whose request meets an expired token triggers a
  /// reauth, the auth emission re-runs `init`, and its [pushPending] lands
  /// while the retried POST is still in the air.
  final _inFlight = <String>{};

  /// Undoes a refused create: the goal exists nowhere else.
  Future<void> _discard(Goal local) async {
    _goals.removeWhere((each) => each.id == local.id);
    _archived.removeWhere((each) => each.id == local.id);
    notifyListeners();
    if (userId case String id) {
      await _service.deleteGoal(local.id!, id);
    }
  }

  /// Undoes a refused edit by re-reading the goals the server will admit to.
  Future<void> _revert(Goal local) => pull();

  void _replace(Iterable<Goal> goals) {
    _goals
      ..clear()
      ..addAll(goals);
  }

  /// Replaces a goal wherever it currently sits.
  ///
  /// Both slices, because a push can land on either — reconciling an archive
  /// against [_goals] alone would find nothing and put the goal straight back
  /// on the live list.
  void _swap(String goalId, Goal replacement) {
    for (final slice in [_goals, _archived]) {
      final at = slice.indexWhere((each) => each.id == goalId);
      if (at != -1) {
        slice[at] = replacement;
        return;
      }
    }

    // not held yet: a create whose id the server has just minted
    switch (replacement.archived) {
      case true:
        _archived.add(replacement);
      case false:
        _goals.add(replacement);
    }
  }
}

import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'goals.dart';
import 'programs.dart';
import 'refusals.dart';
import 'exercises.dart';
import 'analytics.dart';
import 'remote.dart';
import 'templates.dart';

/// The server's answer to one replayed create: the row as it now stands there,
/// and whether this call made it (`201`) or found it already there (`200`).
typedef Replayed<T> = ({T row, bool created});

/// The remote half of the replay — `Api` behind an adapter in the app, the way
/// `RemoteTemplateFilingService` is. One method per resource the replay
/// order names (heart-api#66); each throws a [ServerRefusal] on a refusal, so
/// [Upsync] can read its `code`.
abstract interface class UpsyncService {
  Future<Replayed<Exercise>> replayExercise(Exercise exercise);

  /// Always lands when the server is reachable: an upsert, local wins.
  Future<void> replayUnitPreference(String exerciseId, MeasurementUnit unit);

  Future<Replayed<TemplateFolder>> replayFolder(TemplateFolder folder);

  Future<Replayed<Template>> replayTemplate(Template template);

  Future<Replayed<Workout>> replayWorkout(Workout workout);

  Future<Replayed<Goal>> replayGoal(Goal goal);

  /// The program with its sessions, in one create (heart-api#214).
  Future<Replayed<Program>> replayProgram(Program program, {required Iterable<Template> sessions});

  Future<Replayed<ProgramAction>> replayProgramAction(ProgramAction action);

  Future<Replayed<ProgramBase>> replayProgramBase(ProgramBase base);

  /// "Not today" (#312): after the workouts and the programs it may name.
  Future<Replayed<TrainingSkip>> replaySkip(TrainingSkip skip);
}

/// The store's half: the uid move, the debt, the ledger, and the reference
/// rewrites a name-merge needs. `LocalDatabase` behind an adapter in the app,
/// for the same reason `LocalGoalService` is.
abstract interface class LocalUpsyncService {
  /// Moves every row under [from] onto [to] — the "existing account" case.
  Future<void> rekeyUser(String from, String to);

  /// Records that [userId] is owed a replay; idempotent.
  Future<void> owe(String userId);

  Future<bool> isOwed(String userId);

  /// Every step the server has already answered, by resource and by the id
  /// the row has locally after confirmation.
  Future<Map<UpsyncResource, Map<String, UpsyncOutcome>>> ledger(String userId);

  Future<void> record(String userId, UpsyncResource resource, String id, UpsyncOutcome outcome);

  /// The run is complete: the debt goes. The ledger stays — it is the only
  /// durable record that the server has seen an exercise, a unit preference, a
  /// folder or a template, none of which carry a `synced` flag of their own.
  Future<void> settle(String userId);

  /// The server merged a replayed custom onto the account's own by that name:
  /// every reference to [from] becomes a reference to [to], and the row under
  /// [from] goes. The row under [to] is already stored.
  Future<void> mergeExercise(String userId, {required String from, required String to});

  /// The folder counterpart of [mergeExercise].
  Future<void> mergeFolder(String userId, {required String from, required String to});
}

/// The kinds of row the replay carries, in the order it carries them. Later
/// resources reference earlier ones, and a name-merge changes the id they
/// must reference — so the order is the contract, not a preference.
///
/// A program goes with its sessions, ahead of the templates, which may name
/// it; its actions and bases after the workouts, which a base may name
/// (heart-api `docs/2026-09-05.upsync-replay.md`). The ledger keys on the
/// name, so a value inserted here leaves every older ledger readable.
enum UpsyncResource { exercise, unit, note, folder, program, template, workout, programAction, programBase, skip, goal }

/// What the server said about one step.
enum UpsyncOutcome {
  /// `201`: this replay made the row.
  created,

  /// `200`: the account already had it, by id or by name.
  existing,

  /// A refusal that repeating would only repeat — `id_taken`, the goal cap.
  /// Reported, recorded so it is not retried, and left alone locally.
  skipped,
}

enum UpsyncStatus {
  /// Nothing owed, or nothing to say any more.
  idle,
  running,

  /// Stopped at a step the server could not be reached for; retryable.
  failed,

  /// The last run completed this session; [Upsync.report] has the numbers.
  done,
}

/// The tallies the final line is made of.
typedef UpsyncReport = ({int uploaded, int existing, int skipped});

/// One step of the plan: which row, and how to replay it — answering with the
/// id the row has locally afterwards and what the server said.
typedef _Step = ({UpsyncResource resource, String id, Future<(String, UpsyncOutcome)> Function() replay});

/// Replays an anonymous session's store into the account it just became
/// (heart-of-yours#96).
///
/// Not a sync engine. The rows are the ones the offline paths already leave
/// behind — a finished workout with `synced = 0`, a template saved under its
/// client id, a custom exercise that never had a server to go to — and the
/// server makes every create safe to repeat (heart-api#66). What this adds is
/// the order those paths never had, a ledger so an interrupted run resumes
/// without posting a row twice, and a number the user can watch.
///
/// The remote leg is closed to everyone else for the length of the run — see
/// [RemoteAccess.replaying] — and opened when it completes.
class Upsync with ChangeNotifier implements SignOutStateSentry {
  final ExerciseNoteService? _notes;
  final LocalUpsyncService _local;
  final UpsyncService _remote;
  final ExerciseService _exercises;
  final LocalTemplateFolderService _folders;
  final TemplateService _templates;
  final WorkoutService _workouts;
  final LocalGoalService _goals;
  final LocalProgramService? _programs;
  final RemoteAccess _access;
  final void Function(dynamic error, {dynamic stacktrace})? onError;

  /// The run completed: the caller re-pulls what the server now holds.
  final void Function()? onComplete;

  new({
    required this._local,
    this._notes,
    required this._remote,
    required this._exercises,
    required this._folders,
    required this._templates,
    required this._workouts,
    required this._goals,
    this._programs,
    RemoteAccess? access,
    this.analytics,
    this.onError,
    this.onComplete,
  }) : _access = access ?? RemoteAccess();

  /// Every remote leg is held shut for the length of a run, so how long one
  /// takes and whether it lands is the difference between a new account that
  /// works and one that looks broken. Absent in tests.
  final Analytics? analytics;

  static Upsync of(BuildContext context) => Provider.of<Upsync>(context, listen: false);

  static Upsync watch(BuildContext context) => Provider.of<Upsync>(context, listen: true);

  UpsyncStatus _status = .idle;

  UpsyncStatus get status => _status;

  /// The uid the current or last run was for.
  String? userId;

  int _done = 0;

  int _total = 0;

  /// Steps answered so far this run, and the steps the run has found to do.
  /// [total] grows if a pass finds more; it never shrinks.
  int get done => _done;

  int get total => _total;

  UpsyncReport _report = (uploaded: 0, existing: 0, skipped: 0);

  UpsyncReport get report => _report;

  bool _reachedServer = false;

  /// Whether the run that stopped got an answer at all. Only meaningful while
  /// [status] is `failed`.
  ///
  /// The two are different things to be told. A phone with no signal is the
  /// user's to fix and "check your connection" is the right nudge; a server
  /// that answered and refused is not, and telling them to check a connection
  /// that is working sends them after a fault they do not have. The 500 that
  /// stopped a 358-row backup at row 26 read exactly that way
  /// (heart-of-yours#113).
  bool get reachedServer => _reachedServer;

  Future<void>? _running;

  /// The gate is left as it stands: a sign-out closes the leg through
  /// [RemoteAccess.account] regardless, and a uid *switch* — an anonymous
  /// session becoming an account, which clears state the same way — has just
  /// had [claim] hold it for the replay. [restore] settles it for whoever
  /// arrives next.
  @override
  void onSignOut() {
    // a run still going is the old account's; it checks at every step
    userId = null;
    _running = null;
    _status = .idle;
    _done = 0;
    _total = 0;
    _report = (uploaded: 0, existing: 0, skipped: 0);
    _reachedServer = false;
    notifyListeners();
  }

  /// The moment a sign-in from an anonymous session lands: the store is owed a
  /// replay into [to], and the rows move first when the uid changed.
  ///
  /// Called by `Auth` before the new user is adopted, so nothing reads the
  /// store under the new uid until the rows are there.
  Future<void> claim({required String from, required String to}) async {
    _access.replaying = true;
    if (from != to) await _local.rekeyUser(from, to);
    await _local.owe(to);
  }

  /// A launch under [uid]: whether a replay is still owed, and the remote leg
  /// gated accordingly before anything else dials out.
  Future<bool> restore(String uid) async {
    final owed = await _local.isOwed(uid);
    _access.replaying = owed;
    return owed;
  }

  /// The four resources that can arrive on this device by *download*.
  ///
  /// Workouts and goals carry a `synced` flag of their own, so the plan can
  /// tell a local one from the server's. These cannot: an exercise, a unit
  /// preference, a folder, a template, a program's rows and a skip look identical whether the user
  /// authored them offline or the account's own pull just put them there.
  static const _downloaded = {
    UpsyncResource.exercise,
    UpsyncResource.unit,
    UpsyncResource.folder,
    UpsyncResource.program,
    UpsyncResource.template,
    UpsyncResource.programAction,
    UpsyncResource.programBase,
    UpsyncResource.skip,
  };

  /// Writes down what the account's pull has just put in the store, so the next
  /// sign-in does not offer it all back.
  ///
  /// Without this the replay re-posts every row it downloaded the session
  /// before — 19 customs, 3 unit preferences, 2 folders and 2 templates on a
  /// real account — and the server answers `200` to all of them, which is the
  /// "3 uploaded, 23 already there" that greeted the second login on a fresh
  /// device. They are on the server by definition: that is where they came
  /// from.
  ///
  /// Refuses to run while a replay is still owed. At that point the store holds
  /// the user's own unsent rows, and marking those as already-there would drop
  /// them on the floor.
  ///
  /// Refuses without an account for the same reason: nothing in an anonymous
  /// session's store was downloaded, so all of it is the user's own and owed
  /// to the account it becomes. Marked here, it would be skipped by the replay
  /// at sign-in — the ledger moves with the rows.
  Future<void> adopt(String uid) async {
    if (!_access.account) return;
    if (await _local.isOwed(uid)) return;
    final ledger = await _local.ledger(uid);
    for (final resource in _downloaded) {
      for (final step in await _planFor(resource, uid, ledger)) {
        await _local.record(uid, resource, step.id, .existing);
      }
    }
  }

  /// Nothing more to show for the last run.
  void dismiss() {
    if (_status != .done && _status != .failed) return;
    _status = .idle;
    notifyListeners();
  }

  /// Retries a failed run from where it stopped.
  Future<void> retry() {
    return switch (userId) {
      String uid => run(uid),
      null => Future.value(),
    };
  }

  /// Replays everything [uid]'s store holds that the server has not confirmed,
  /// in the contract's order, until nothing is left or the server cannot be
  /// reached. Shares one run between concurrent callers.
  Future<void> run(String uid) {
    return _running ??= _run(uid).whenComplete(() => _running = null);
  }

  Future<void> _run(String uid) async {
    // A retry after a stall is the same backup carrying on, so it keeps the
    // numbers the interrupted attempt left. A relaunch is not: a fresh
    // notifier has no memory of the earlier attempt, and the ledger cannot
    // supply one — it now outlives the debt, so it says what the server holds
    // rather than what this backup did.
    final resuming = _status == .failed && userId == uid;
    userId = uid;
    if (!await _local.isOwed(uid)) {
      // signed out meanwhile: the gate is whoever arrives next's to settle
      if (userId != uid) return;
      _open();
      return;
    }
    _access.replaying = true;
    // Started after the owed check, so a launch with nothing to replay is not
    // timed as a run that took no time.
    final elapsed = Stopwatch()..start();
    _status = .running;
    if (!resuming) {
      _done = 0;
      _total = 0;
      _report = (uploaded: 0, existing: 0, skipped: 0);
    }
    notifyListeners();

    // Everything the server has already answered for this account, from this
    // backup or any before it. It suppresses steps, and that is all it does:
    // the report is counted as the steps are answered, because tallying the
    // ledger would report a sign-in that replayed nothing as the numbers of
    // whichever run last did — the "3 uploaded, 23 already there" that came
    // back on every login.
    try {
      await _replay(uid, elapsed);
    } catch (error, stacktrace) {
      // a local read or bookkeeping write that failed: the run is over, and
      // says so, instead of standing at "running" with the remote leg closed
      if (userId != uid) return;
      onError?.call(error, stacktrace: stacktrace);
      _status = .failed;
      _reportReplay(elapsed, ok: false);
      notifyListeners();
    }
  }

  Future<void> _replay(String uid, Stopwatch elapsed) async {
    final ledger = await _local.ledger(uid);

    // Passes rather than one plan: a row written while the run was under way
    // — a workout finished with the remote leg closed — is picked up by the
    // next pass instead of waiting for the sweeps this run holds back.
    for (final _ in Iterable<int>.generate(_maxPasses)) {
      final pending = await _pending(uid, ledger);
      if (pending == 0) break;
      _total = _done + pending;
      notifyListeners();

      // One resource at a time, and each one planned only when its turn comes:
      // the steps before it may have moved the ids it references. See
      // [_planFor].
      for (final resource in UpsyncResource.values) {
        for (final step in await _planFor(resource, uid, ledger)) {
          // signed out mid-run: whatever comes back is the previous account's
          if (userId != uid) return;
          try {
            final (id, outcome) = await step.replay();
            await _local.record(uid, step.resource, id, outcome);
            ledger.putIfAbsent(step.resource, () => {})[id] = outcome;
            _report = _counting(_report, outcome);
          } catch (error, stacktrace) {
            if (userId != uid) return;
            onError?.call(error, stacktrace: stacktrace);
            // the server considered this one and said no, and will again — or
            // took it, and answered in a shape this build cannot read, which
            // it will also do again: either way the rest of the run is not
            // blocked on it. What the server took comes back with the next
            // pull, for a build that can read it.
            // a 2xx naming no row is this row's alone: owed still, for the
            // passes behind the run to send, and the run goes on (#917)
            if (_isRefusal(error) || _isUnreadable(error) || _access.isUnplaced(error)) {
              await _local.record(uid, step.resource, step.id, .skipped);
              ledger.putIfAbsent(step.resource, () => {})[step.id] = .skipped;
              _report = _counting(_report, .skipped);
            } else {
              _reachedServer = _access.failureOf(error) != .unanswered;
              _status = .failed;
              _reportReplay(elapsed, ok: false);
              notifyListeners();
              return;
            }
          }
          _done++;
          notifyListeners();
        }
      }
    }

    if (userId != uid) return;
    await _local.settle(uid);
    // signed out meanwhile: nothing opens for the account that left
    if (userId != uid) return;
    // A sign-in whose store the server already holds has not backed anything
    // up, and a line reporting that is worse than no line. `onComplete` still
    // fires: the remote leg was closed for the length of the run whether or
    // not it had anything to do, and the pull it triggers is what opens the
    // account's data back up.
    _status = switch (_done) {
      0 => .idle,
      _ => .done,
    };
    _open();
    _reportReplay(elapsed, ok: true);
    notifyListeners();
    onComplete?.call();
  }

  final _opened = _Opened();

  /// Says the remote leg a replay held closed has opened: what could not
  /// reach the server meanwhile can. Nothing else is said here, and a
  /// sign-out never is.
  Listenable get opened => _opened;

  void _open() {
    final held = _access.replaying;
    _access.replaying = false;
    if (held) _opened.say();
  }

  @override
  void dispose() {
    _opened.dispose();
    super.dispose();
  }

  /// A reply this build cannot read: a value it has never heard of, or a shape
  /// it does not expect. Asking again gets the same reply.
  static bool _isUnreadable(Object error) {
    return error is ArgumentError || error is TypeError || error is FormatException;
  }

  /// One line per run that actually had something to replay, at whichever of
  /// the two exits it reached. A run abandoned because the account changed
  /// under it reports nothing: it is the previous account's, and its numbers
  /// would be read as this one's.
  void _reportReplay(Stopwatch elapsed, {required bool ok}) {
    final (:uploaded, :existing, :skipped) = _report;
    analytics?.replayFinished(
      rows: _done,
      uploaded: uploaded,
      existing: existing,
      skipped: skipped,
      durationMs: elapsed.elapsedMilliseconds,
      ok: ok,
    );
  }

  /// Guards the pass loop against a store that keeps producing rows.
  static const _maxPasses = 3;

  /// [report] with one more answer in it.
  static UpsyncReport _counting(UpsyncReport report, UpsyncOutcome outcome) {
    final (:uploaded, :existing, :skipped) = report;
    return switch (outcome) {
      .created => (uploaded: uploaded + 1, existing: existing, skipped: skipped),
      .existing => (uploaded: uploaded, existing: existing + 1, skipped: skipped),
      .skipped => (uploaded: uploaded, existing: existing, skipped: skipped + 1),
    };
  }

  /// `id_taken` should never occur in a normal replay; the goal cap can.
  /// Either way the answer is final — see [GoalRejected] for why a named
  /// refusal is not an outage.
  /// Answers the server gives that repeating would only repeat.
  ///
  /// `id_taken` is the id collision. The rest are heart-api's mapping of a
  /// Postgres constraint onto a code (heart-api 593ea80): a row naming a
  /// reference the account does not have, or one that is already there under
  /// a unique key. Every one of them is about *this* row and no other, which
  /// is what makes skipping it and carrying on the right answer — before that
  /// mapping the same cases arrived as `500`s, and a single bad row stopped a
  /// backup of 358 with 332 never attempted (heart-of-yours#113).
  static const _refusals = {
    'id_taken',
    'unknown_folder',
    'invalid_reference',
    'duplicate',
    // the program routes' (heart-api#86), from the one list
    ...programRefusals,
  };

  static bool _isRefusal(Object? error) {
    return switch (error) {
      ServerRefusal(:final code) when _refusals.contains(code) => true,
      _ => GoalRejected.from(error) != null,
    };
  }

  /// What [uid]'s store owes for one [resource], read at the moment the
  /// resource's turn comes round.
  ///
  /// Late on purpose. The order in [UpsyncResource] exists because later
  /// resources reference earlier ones, and a name-merge *changes the id they
  /// must reference*: the server answers a replayed custom with its own id,
  /// [LocalDatabase.mergeExercise] rewrites every local reference to it, and
  /// the row under the old id goes. A plan built before the run holds the id
  /// the store has just stopped using — and sends it, to a server that has
  /// never had it.
  ///
  /// Found by seeding 358 rows against an account that already owned a custom
  /// by the same name: the merge landed, the units step posted the pre-merge
  /// id, and the whole backup stopped at row 26. Reading here rather than up
  /// front means every step sees the store as the steps before it left it.
  Future<List<_Step>> _planFor(
    UpsyncResource resource,
    String uid,
    Map<UpsyncResource, Map<String, UpsyncOutcome>> ledger,
  ) async {
    bool pending(String id) => !(ledger[resource]?.containsKey(id) ?? false);

    return switch (resource) {
      .exercise => [
        for (final exercise in (await _exercises.getExercises(userId: uid)).$2)
          if (exercise.isMine && pending(exercise.id))
            (resource: resource, id: exercise.id, replay: () => _replayExercise(uid, exercise)),
      ],
      .unit => [
        for (final MapEntry(key: exerciseId, value: unit) in (await _exercises.getExerciseUnits(uid)).entries)
          if (pending(exerciseId)) (resource: resource, id: exerciseId, replay: () => _replayUnit(exerciseId, unit)),
      ],
      .note => [
        for (final MapEntry(key: exerciseId, value: note) in (await _notes?.read(uid) ?? <String, String>{}).entries)
          if (pending(exerciseId))
            (
              resource: resource,
              id: exerciseId,
              replay: () async {
                await _notes!.sync(exerciseId, note);
                return (exerciseId, UpsyncOutcome.created);
              },
            ),
      ],
      .folder => [
        for (final folder in await _folders.getFolders(uid))
          if (folder.id case String id when pending(id))
            (resource: resource, id: id, replay: () => _replayFolder(uid, folder)),
      ],
      .template => [
        for (final template in await _templates.getTemplates(uid))
          // a draft the editor never finished is not a template the user has
          if (template.name != null && template.isNotEmpty && pending(template.id))
            (resource: resource, id: template.id, replay: () => _replayTemplate(uid, _unfiled(template, ledger))),
      ],
      .workout => [
        for (final workout in await _workouts.getWorkoutHistory(uid) ?? const <Workout>[])
          if (workout.isCompleted && !workout.synced && pending(workout.id))
            (resource: resource, id: workout.id, replay: () => _replayWorkout(uid, workout)),
      ],
      .program => [
        for (final program in await _programs?.getPrograms(uid) ?? const <Program>[])
          if (program.id case final String id when pending(id))
            (resource: resource, id: id, replay: () => _replayProgram(uid, program, ledger)),
      ],
      .programAction => [
        for (final action in await _programs?.getProgramActions(uid) ?? const <ProgramAction>[])
          if (action.id case final String id when pending(id))
            (resource: resource, id: id, replay: () => _replayProgramAction(action)),
      ],
      .programBase => [
        for (final base in await _programs?.getProgramBases(uid) ?? const <ProgramBase>[])
          if (base.id case final String id when pending(id))
            (resource: resource, id: id, replay: () => _replayProgramBase(base)),
      ],
      .skip => [
        for (final skip in await _programs?.getSkips(uid) ?? const <TrainingSkip>[])
          if (skip.id case final String id when pending(id))
            (resource: resource, id: id, replay: () => _replaySkip(uid, skip)),
      ],
      .goal => [
        for (final goal in await _goals.unsyncedGoals(uid))
          if (goal.id case String id when pending(id))
            (resource: resource, id: id, replay: () => _replayGoal(uid, goal)),
      ],
    };
  }

  /// How many steps the store owes across every resource — the number the row
  /// counts towards.
  ///
  /// Costs a second read of each source per pass, and buys a total that is
  /// settled before the first request rather than growing a resource at a
  /// time under the user's eyes. Local reads against a hundred rows, next to
  /// one HTTP request each.
  Future<int> _pending(String uid, Map<UpsyncResource, Map<String, UpsyncOutcome>> ledger) async {
    final plans = await Future.wait(UpsyncResource.values.map((each) => _planFor(each, uid, ledger)));
    return plans.fold<int>(0, (running, steps) => running + steps.length);
  }

  Future<(String, UpsyncOutcome)> _replayExercise(String uid, Exercise exercise) async {
    final (:row, :created) = await _remote.replayExercise(exercise);
    // the server's copy is the account's own row now, whatever `own` it
    // arrived with; it keeps no movement and no muscles on a custom, so the
    // pattern (#343) and the muscles (#176) given here stay
    final kept = row.copyWith(
      isMine: true,
      movement: row.movement.isEmpty ? exercise.movement : row.movement,
      tags: row.muscles.isEmpty ? exercise.muscles : row.muscles,
    );
    await _exercises.storeExercises([kept], userId: uid);
    if (row.id != exercise.id) {
      await _local.mergeExercise(uid, from: exercise.id, to: row.id);
    }
    return (row.id, _outcome(created));
  }

  static UpsyncOutcome _outcome(bool created) {
    return switch (created) {
      true => .created,
      false => .existing,
    };
  }

  Future<(String, UpsyncOutcome)> _replayUnit(String exerciseId, MeasurementUnit unit) async {
    await _remote.replayUnitPreference(exerciseId, unit);
    return (exerciseId, UpsyncOutcome.created);
  }

  Future<(String, UpsyncOutcome)> _replayFolder(String uid, TemplateFolder folder) async {
    final (:row, :created) = await _remote.replayFolder(folder);
    await _folders.storeFolder(row, uid);
    if (row.id != folder.id) {
      await _local.mergeFolder(uid, from: folder.id!, to: row.id!);
    }
    return (row.id!, _outcome(created));
  }

  Future<(String, UpsyncOutcome)> _replayTemplate(String uid, Template template) async {
    final (:row, :created) = await _remote.replayTemplate(template);
    // a template minted before the cutover comes back under the server's id;
    // the row it was is dropped before the copy is stored, or both would show
    if (row.id != template.id) {
      await _templates.deleteTemplate(template.id);
    }
    await _templates.storeTemplates([row], userId: uid);
    return (row.id, _outcome(created));
  }

  /// [template] as the server can take it: a session of a program it
  /// refused, or one this store does not hold, goes up as a plain template,
  /// or the server would refuse it too and it would never be backed up.
  static Template _unfiled(Template template, Map<UpsyncResource, Map<String, UpsyncOutcome>> ledger) {
    return switch (ledger[UpsyncResource.program]?[template.programId]) {
      _ when template.programId == null => template,
      .created || .existing => template,
      _ => Template.fromJson({...template.toMap(), 'programId': null}),
    };
  }

  Future<(String, UpsyncOutcome)> _replayWorkout(String uid, Workout workout) async {
    final (:row, :created) = await _remote.replayWorkout(workout);
    // marks the row synced; a shallow echo keeps the exercises the mirror holds
    await _workouts.storeWorkoutHistory([row], uid);
    return (row.id, _outcome(created));
  }

  /// The program goes with its sessions, so they are answered here too: the
  /// template step that follows finds them in the ledger and leaves them.
  Future<(String, UpsyncOutcome)> _replayProgram(
    String uid,
    Program program,
    Map<UpsyncResource, Map<String, UpsyncOutcome>> ledger,
  ) async {
    final sessions = [
      for (final template in await _templates.getTemplates(uid))
        if (template.programId == program.id) template,
    ];
    final (:row, :created) = await _remote.replayProgram(program, sessions: sessions);
    await _programs?.storeProgram(row, uid);
    final outcome = _outcome(created);
    for (final session in sessions) {
      await _local.record(uid, .template, session.id, outcome);
      ledger.putIfAbsent(.template, () => {})[session.id] = outcome;
    }
    return (row.id!, outcome);
  }

  Future<(String, UpsyncOutcome)> _replayProgramAction(ProgramAction action) async {
    final (:row, :created) = await _remote.replayProgramAction(action);
    await _programs?.storeProgramAction(row);
    return (row.id!, _outcome(created));
  }

  /// A bump another device already wrote for the same workout comes back as
  /// that one, and replaces this device's copy.
  Future<(String, UpsyncOutcome)> _replayProgramBase(ProgramBase base) async {
    final (:row, :created) = await _remote.replayProgramBase(base);
    if (row.id != base.id) await _programs?.deleteProgramBase(base.id!);
    await _programs?.storeProgramBase(row);
    return (row.id!, _outcome(created));
  }

  Future<(String, UpsyncOutcome)> _replaySkip(String uid, TrainingSkip skip) async {
    final (:row, :created) = await _remote.replaySkip(skip);
    await _programs?.storeSkip(row, uid);
    return (row.id!, _outcome(created));
  }

  Future<(String, UpsyncOutcome)> _replayGoal(String uid, Goal goal) async {
    final (:row, :created) = await _remote.replayGoal(goal);
    await _goals.reconcileGoalId(goal.id!, row, uid);
    return (row.id!, _outcome(created));
  }
}

/// [Upsync.opened].
class _Opened with ChangeNotifier {
  void say() => notifyListeners();
}

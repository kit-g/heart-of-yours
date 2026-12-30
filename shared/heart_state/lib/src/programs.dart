import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'client_programs.dart' show ProgramConflict, isProgramChanged;
import 'program_calendar.dart';
import 'program_growth.dart';
import 'program_plan.dart';
import 'program_reads.dart';
import 'remote.dart';
import 'skips.dart';
import 'templates.dart' show SharedSessions;
import 'upsync.dart' show Replayed;
import 'weeks.dart';
import 'workouts.dart';

/// A program's rows, as what [Programs] owes the server names them. A
/// session is a template the account already held, filed under a program by
/// its own edit (#348). A skip is "Not today" (#312): it names its program,
/// and outlives it.
enum ProgramRow { program, action, base, session, skip }

/// What a skip with no program is owed under: the ledger's program column is
/// never null, and a skip's resend reads the mirror, never its program.
const _noProgram = '';

/// What was done to a row on this device.
enum ProgramOwedChange {
  created,
  edited,
  deleted,
  deletedKeepingTemplates,

  /// A create the server refused (#917): the device's alone, kept as it is
  /// and never sent again, so no read of the server takes it away.
  refused,
}

/// A write the server has not confirmed: its remote leg failed, or was never
/// reached (a dead network, a killed app, a token still on its way). Kept in
/// the mirror until [Programs.init] sends it again, as `synced` keeps a
/// finished workout owed.
typedef ProgramOwed = ({ProgramRow row, String id, String programId, ProgramOwedChange change});

/// The mirror's half of programs (#346): `LocalDatabase` behind an adapter in
/// the app, as [LocalTemplateFolderService] is. Defined here rather than in
/// heart_models because it is local bookkeeping the server has no notion of.
abstract interface class LocalProgramService {
  Future<List<Program>> getPrograms(String userId);

  /// Replaces the stored programs wholesale: the write of a full read.
  Future<void> storePrograms(Iterable<Program> programs, String userId);

  Future<void> storeProgram(Program program, String userId);

  Future<void> deleteProgram(String programId, {required bool keepTemplates});

  /// The program's finished workouts, as what its position is folded from.
  Future<List<ProgramMark>> getProgramMarks(String userId, String programId);

  /// The program's finished workouts, whole and oldest first: what a growth
  /// rule's miss streak is read from (#350).
  Future<List<Workout>> getProgramWorkouts(String userId, String programId);

  Future<List<ProgramAction>> getProgramActions(String userId, {String? programId});

  Future<void> storeProgramActions(String programId, Iterable<ProgramAction> actions);

  Future<void> storeProgramAction(ProgramAction action);

  Future<void> deleteProgramAction(String actionId);

  Future<List<ProgramBase>> getProgramBases(String userId, {String? programId});

  Future<void> storeProgramBases(String programId, Iterable<ProgramBase> bases);

  Future<void> storeProgramBase(ProgramBase base);

  Future<void> deleteProgramBase(String baseId);

  /// Where [userId]'s next read of every program's history starts (#707):
  /// the server's cursor as it gave it, null before a first read.
  Future<String?> getProgramHistoryCursor(String userId);

  /// Keeps [cursor] as that place; null forgets it, and the next read starts
  /// over.
  Future<void> storeProgramHistoryCursor(String userId, String? cursor);

  /// What [userId]'s server has not confirmed, in the order it was written.
  Future<List<ProgramOwed>> getProgramsOwed(String userId);

  /// Records [owed], in place of whatever was owed for the same row.
  Future<void> owePrograms(String userId, ProgramOwed owed);

  /// The server confirmed [row] [id], or will never take it.
  Future<void> settleProgram(ProgramRow row, String id);

  /// [userId]'s skips ("Not today", #312), of every program and of none,
  /// oldest first.
  Future<List<TrainingSkip>> getSkips(String userId);

  /// Replaces [userId]'s skips wholesale: the write of a full read.
  Future<void> storeSkips(Iterable<TrainingSkip> skips, String userId);

  Future<void> storeSkip(TrainingSkip skip, String userId);

  Future<void> deleteSkip(String skipId);
}

/// The server's half: `Api` behind an adapter in the app. Each create is safe
/// to repeat on its id (heart-api#66), which is what lets the upsync replay
/// use the same calls.
abstract interface class RemoteProgramService {
  /// Whole or not at all: the caller replaces its programs with these.
  Future<List<Program>> getPrograms();

  /// One program, by its id: the one a push named (#567).
  Future<Program> getProgram(String programId);

  Future<Replayed<Program>> replayProgram(Program program, {required Iterable<Template> sessions});

  /// A coach's copy's edit says the revision it started from and names
  /// itself (#558); the `ServerRefusal` `program_changed` when the coach changed the
  /// same fields since.
  Future<Program> editProgram(Program program, {int? baseRevision, String? changeId});

  /// What changed in a coach's copy (#558), oldest first, after the change
  /// whose cursor is [since]: a page, and whether there is more.
  Future<({List<ProgramChange> items, String? cursor})> getProgramChanges(String programId, {String? since});

  Future<void> deleteProgram(String programId, {required bool keepTemplates});

  /// A page of the account's programs with their history, each whole: all
  /// of them without [since], else the ones whose history changed after that
  /// cursor (#707). The `ServerRefusal` `stale_cursor` for a cursor the
  /// server no longer knows.
  Future<ProgramHistoryChanges> getProgramHistory({String? since});

  /// One program's steps: the program a push named. A launch reads them all
  /// at once, with [getProgramHistory].
  Future<List<ProgramAction>> getProgramActions(String programId);

  Future<Replayed<ProgramAction>> replayProgramAction(ProgramAction action);

  Future<void> deleteProgramAction(String programId, String actionId);

  Future<List<ProgramBase>> getProgramBases(String programId);

  Future<Replayed<ProgramBase>> replayProgramBase(ProgramBase base);

  Future<void> deleteProgramBase(String programId, String baseId);

  /// Files [template] under [programId] as a session, or takes it out of its
  /// program when null.
  Future<Template> setTemplateProgram(Template template, {required String? programId});

  /// Every skip the account holds, whole or not at all.
  Future<List<TrainingSkip>> getSkips();

  Future<Replayed<TrainingSkip>> replaySkip(TrainingSkip skip);

  Future<void> deleteSkip(String skipId);

  /// Starts a coach's copy that has waited for the user (#557).
  Future<void> startProgram(String programId);
}

/// The user's programs (#346, `docs/2026-10-11.programs.md`): templates on a
/// schedule, the steps the user took in them, and the bases their rules grow.
///
/// Local-first, like [Templates]: every write lands in the mirror, then goes to
/// the server while the remote leg is open, whose copy then replaces it. A
/// write the server did not confirm stays owed ([ProgramOwed]) and is sent
/// again by the next [init], before the server's copy is read over it.
///
/// Position is never held. [position] folds it on request from the program's
/// finished workouts and its actions, with heart_models' `ProgramPosition.of`,
/// the function `/me` and MCP run too.
///
/// Data, whatever the feature switch says (`docs/opt-in.md`): this reads,
/// stores and syncs programs for an account that has turned Programs off, so
/// another device that has it on finds them whole. Only presentation asks the
/// switch.
class Programs with ChangeNotifier implements SignOutStateSentry, SharedSessions {
  final LocalProgramService _service;
  final RemoteProgramService _remoteService;

  /// Where a program's session templates are written: the same mirror the
  /// template list reads.
  final TemplateService _templates;
  final RemoteAccess _remote;
  final void Function(dynamic error, {dynamic stacktrace})? onError;

  /// The session templates changed under the template list: a program made
  /// with new sessions, or deleted with its own. The app re-reads the list.
  final Future<void> Function()? onSessionsChanged;

  /// Listened to for finished and deleted workouts, which move a position.
  final Workouts? _workouts;

  /// Sends a session of a coach's copy again as the user has it: their
  /// version, chosen over the coach's (#558). Sessions are the template
  /// list's to send.
  final Future<void> Function(Template session)? onKeepSession;

  /// Swaps [from] for [to] in the [sessions] that hold it: a ladder's advance
  /// (#350), or its "Keep". Templates are the template list's to edit.
  final Future<void> Function(Iterable<String> sessions, {required String from, required String to})? onAdvance;

  /// A skip was just made, a program's or a plain day's: whoever keeps what
  /// the day looked like (#445) takes it now, before the server is asked.
  /// Set by the app once both exist; it never throws.
  Future<void> Function(TrainingSkip skip, String userId)? onSkipped;

  /// A skip was taken back, by id.
  Future<void> Function(String skipId)? onUnskipped;

  /// A skip was recorded again under a new id, [to], its reason given: the
  /// same moment, so whatever was kept under [from] is [to]'s now.
  Future<void> Function(String from, String to)? onSkipReplaced;

  /// Every program read: a launch with many programs asks a few at a time,
  /// not in one burst the gateway's concurrency limit answers with a 500
  /// (#660); only while [uid] is the account, with its remote leg open.
  late final _reads = ProgramReads((uid) => userId == uid && _remote.allowed, failureOf: _remote.failureOf);

  /// When each program was last read because the user asked: a push, a pull
  /// to refresh, coming back to the app. [growLogged] does not read it again
  /// straight after.
  final _askedAt = <String, DateTime>{};

  new({
    required this._service,
    required this._remoteService,
    required this._templates,
    this.onError,
    this.onSessionsChanged,
    this.onAdvance,
    this.onKeepSession,
    this._workouts,
    RemoteAccess? remote,
  }) : _remote = remote ?? RemoteAccess() {
    _workouts?.addListener(_onWorkouts);
  }

  static Programs of(BuildContext context) => Provider.of<Programs>(context, listen: false);

  static Programs watch(BuildContext context) => Provider.of<Programs>(context, listen: true);

  String? userId;

  /// What the sends to the server wait behind (#917): the user's own
  /// exercises made offline, which the server refuses a row to name before
  /// it has them, and the folders a program's sessions are filed in. Answers
  /// whether a row may go now; false leaves it owed ([NamedNotYetSent]). Set
  /// by the app; it never throws.
  Future<bool> Function(Iterable<ExerciseId>? named)? namedFirst;

  /// What a row waits for of the folders its sessions are filed in, made
  /// offline (#917): whether they may go now. Set by the app.
  Future<bool> Function(Iterable<String> folders)? foldersFirst;

  /// What a step caused by a workout waits for: the workout on the server
  /// (#917), as the server refuses a step naming one it lacks. Set by the app.
  Future<bool> Function(String workoutId)? workoutFirst;

  final _programs = <String, Program>{};
  final _actions = <String, List<ProgramAction>>{};
  final _bases = <String, List<ProgramBase>>{};
  final _marks = <String, List<ProgramMark>>{};
  final _skips = <String, List<TrainingSkip>>{};
  // the skips with no program: a plain day set aside (#312), or one whose
  // program was deleted, as they outlive it on the server
  final _orphanSkips = <TrainingSkip>[];
  final _owed = <(ProgramRow, String), ProgramOwed>{};

  /// How many times each row was owed on this device (#917): an answer for
  /// an earlier write must not settle, or be kept over, a later one. Never
  /// cleared within a session, so a count is never handed out twice.
  final _versions = <(ProgramRow, String), int>{};

  /// [_versions] as they stood when the send under way began. Only what was
  /// owed then, and not owed again since, is settled by its answer.
  Map<(ProgramRow, String), int>? _sentAt;

  /// The sends to the server, one after another, behind what the device
  /// already shows (#917). A program's create, its edits, its sessions'
  /// filings and its delete would otherwise race: an earlier answer landing
  /// after a later write, settling it or keeping the server's copy over it.
  Future<void>? _line;

  /// Runs [body] once every send before it is done. Nothing awaits it:
  /// what it throws is reported, and the next send still runs.
  Future<void> _queue(Future<void> Function() body) {
    // made in the caller's zone, as every send after it is chained from it
    return _line = (_line ?? Future<void>.value()).then((_) async {
      if (_disposed) return;
      try {
        _sentAt = {..._versions};
        await body();
      } catch (e, s) {
        onError?.call(e, stacktrace: s);
      } finally {
        _sentAt = null;
      }
    });
  }

  /// Sends whatever the server is still owed, behind the sends before it:
  /// for when what held rows back has landed (#917).
  Future<void> sendOwed() {
    final uid = userId;
    if (uid == null || !_remote.allowed) return Future.value();
    // one queued and not yet begun sends all of it: asked twice for one
    // landing (a workout's, and the signal after it), it goes once
    if (_flushWaiting case final waiting?) return waiting;
    late final Future<void> flush;
    flush = _queue(() {
      if (identical(_flushWaiting, flush)) _flushWaiting = null;
      return _flush(uid);
    });
    return _flushWaiting = flush;
  }

  /// A flush queued and not yet begun ([sendOwed]).
  Future<void>? _flushWaiting;

  /// Queues [keys]' send, the sessions as this write left them in
  /// [sessions]: used only for a row nothing wrote again before it goes.
  void _queueOwed(String uid, List<(ProgramRow, String)> keys, {List<Template>? sessions}) {
    final writtenAt = {for (final key in keys) key: _versions[key]};
    _queue(() => _sendOwed(uid, keys, sessions: sessions, writtenAt: writtenAt));
  }

  /// Every send queued so far, done. For tests, and for whoever must know the
  /// server has heard.
  Future<void> get sending => _line ?? Future.value();

  /// Each coach's copy's history as read so far (#558), oldest first.
  final _history = <String, List<ProgramChange>>{};

  /// The user's saves to a coach's copy that the coach beat (#558).
  final _conflicts = <String, ProgramConflict>{};

  /// The name each owed edit of a coach's copy goes under, so a retry after
  /// a failure the server may have seen writes once. Held while it is owed.
  final _changeIds = <(ProgramRow, String), String>{};

  /// When every coach's copy was last read again, so coming back to the app
  /// asks at most once a minute.
  DateTime? _coachedReadAt;

  bool _loaded = false;

  /// Whether the mirror's programs have been read.
  bool get hasLoaded => _loaded;

  /// Whether the skips are as whole as this launch can make them: the
  /// server's read over the mirror's, or the mirror's alone with no server to
  /// ask. Until then a day another device set aside may not be known here.
  bool get skipsSettled => _skipsSettled;
  bool _skipsSettled = false;

  /// Every program, archived ones included, oldest first.
  List<Program> get all => UnmodifiableListView(_programs.values);

  /// The programs the user is following: not archived, and not a coach's
  /// copy still waiting to be started. A finished one is still among them
  /// until it is archived; whether it is finished is its [position]'s to say.
  Iterable<Program> get following => _programs.values.where((program) => program.live);

  /// Copies a coach sent while the user was on something else, each waiting
  /// for the user to start it (#557).
  Iterable<Program> get waiting => _programs.values.where((program) => !program.archived && program.waits);

  Program? lookup(String programId) => _programs[programId];

  /// The program [skip] was set aside in, while it is on the device.
  Program? programOf(TrainingSkip skip) {
    return switch (skip.programId) {
      final String id => _programs[id],
      null => null,
    };
  }

  /// These programs as far as [shown] lets any be seen (#593): the app passes
  /// `Preferences.programShown`, which hides the user's own with Programs off
  /// and keeps a coach's under Your coach.
  ShownPrograms shown(bool Function(Program program) shown) => ShownPrograms._(this, shown);

  List<ProgramAction> actionsOf(String programId) => UnmodifiableListView(_actions[programId] ?? const []);

  /// The sessions of [programId] the user set aside ("Not today", #312),
  /// oldest first.
  List<TrainingSkip> skipsOf(String programId) => UnmodifiableListView(_skips[programId] ?? const []);

  /// Every program's skips, oldest first: what History lists beside the
  /// workouts.
  List<TrainingSkip> get skips {
    return [
      for (final skips in _skips.values) ...skips,
      ..._orphanSkips,
    ]..sort((a, b) => a.at.compareTo(b.at));
  }

  /// The sessions [position]'s open cycle counts done by a skip rather than
  /// a workout: the last thing each one had was "Not today".
  Set<String> skippedIn(Program program, ProgramPosition position) {
    final last = <String, ProgramMark>{};
    for (final mark in [...?_marks[program.id]]..sort((a, b) => a.at.compareTo(b.at))) {
      if (mark.templateId case final String id) last[id] = mark;
    }
    return {
      for (final id in position.done)
        if (last[id] case ProgramMark(isWorkout: false)) id,
    };
  }

  /// Whether [programId] had a workout or a skip on [day]'s calendar day, in
  /// [day]'s zone: a day whose session is behind it (#391).
  bool markedOn(String programId, DateTime day) {
    return (_marks[programId] ?? const <ProgramMark>[]).any((mark) {
      final at = day.isUtc ? mark.at.toUtc() : mark.at.toLocal();
      return at.year == day.year && at.month == day.month && at.day == day.day;
    });
  }

  /// The preferred day of [program] that last went by with its session undone
  /// and nothing since ([undoneDay]); null when none did.
  DateTime? undoneDayOf(Program program, {required DateTime now, int firstWeekday = DateTime.monday}) {
    return undoneDay(
      program,
      position(program, now: now, firstWeekday: firstWeekday),
      marks: (_marks[program.id] ?? const <ProgramMark>[]).map((mark) => mark.at),
      now: now,
      // a day inside a pause was nobody's to train
      resumedAt: (_actions[program.id] ?? const <ProgramAction>[])
          .where((action) => action.kind == .resume)
          .map((action) => action.at)
          .fold<DateTime?>(null, (latest, at) => latest == null || at.isAfter(latest) ? at : latest),
    );
  }

  /// What became of [session] in [program]'s week [week] (#391): the workout or
  /// the skip that did it, still ahead, or passed with nothing to show for it.
  /// Read from the mirror, whose workouts carry their ids where marks do not.
  Future<OccurrenceState> occurrence(
    Program program, {
    required String session,
    required int week,
    required DateTime now,
    int firstWeekday = DateTime.monday,
  }) async {
    final (uid, id) = (userId, program.id);
    if (uid == null || id == null) return const OccurrencePassed();
    return occurrenceOf(
      program,
      session: session,
      week: week,
      workouts: await _service.getProgramWorkouts(uid, id),
      skips: skipsOf(id),
      actions: actionsOf(id),
      now: now,
      firstWeekday: firstWeekday,
    );
  }

  /// Every value [programId]'s rules have given its exercises, oldest first:
  /// the "100 → 102.5 → 105" view.
  List<ProgramBase> basesOf(String programId) => UnmodifiableListView(_bases[programId] ?? const []);

  /// How many of [programId]'s sessions were trained, skips not counted: how
  /// far a goal's forecast trusts the program's pace (#353).
  int sessionsDone(String programId) => (_marks[programId] ?? const []).where((mark) => mark.isWorkout).length;

  /// Each exercise's base in [programId] as it stands: the latest value.
  Map<String, ProgramBase> currentBasesOf(String programId) => currentBases(basesOf(programId));

  /// The stage each stages rule of [programId] is on, keyed like
  /// [currentBasesOf] (#350): the latest stage step for it.
  Map<String, int> currentStagesOf(String programId) => currentStages(_actions[programId] ?? const []);

  /// Where the user stands in [program]: computed, never stored. [now] sets the
  /// calendar week the weekly count reads, in its zone; [firstWeekday] is ISO,
  /// the user's own first day of the week.
  /// Seeds a base for each of [program]'s rules that grows a weight and has
  /// none yet, from the user's own sets of its exercise ([setsOf], newest
  /// first): what [suggestedBase] reads in them. A real base, the user's own
  /// — as editable as one they typed — so the prescriptions and the goals the
  /// program implies agree from its first day. A lift with no sets of it
  /// stays without one, for its first session to set. Returns those set.
  Future<List<ProgramBase>> seedBases(
    Program program, {
    required Future<Iterable<ExerciseSet>> Function(String exerciseId) setsOf,
  }) async {
    final id = program.id;
    if (id == null) return const [];
    final current = currentBasesOf(id);
    final seeded = <ProgramBase>[];
    for (final MapEntry(key: exerciseId, value: rule) in program.rules.entries) {
      if (!growsWeightBase(rule) || current.containsKey(exerciseId)) continue;
      if (suggestedBase(rule, await setsOf(exerciseId)) case final num value) {
        seeded.add(await setBase(program, exerciseId: exerciseId, value: value));
      }
    }
    return seeded;
  }

  /// What the user has done with the library's program [key], from the copies
  /// they made of it (`source == key`), archived ones included; the most
  /// telling one wins: following it now, then having finished it, then having
  /// tried it. Null when they never started it.
  LibraryHistory? historyOf(String key, {required DateTime now, required int firstWeekday}) {
    final copies = all.where((program) => program.source == key);
    LibraryHistory read(Program program) {
      final position = this.position(program, now: now, firstWeekday: firstWeekday);
      return switch ((program.archived, position.finished)) {
        (_, true) => LibraryFinished(
          on: finishedOn(program, now: now, firstWeekday: firstWeekday),
        ),
        (false, false) => const LibraryFollowing(),
        (true, false) => LibraryTried(week: position.week, weeks: program.weeks),
      };
    }

    return copies
        .map(read)
        .fold<LibraryHistory?>(
          null,
          (best, each) => switch (best) {
            null => each,
            final LibraryHistory best when each.rank < best.rank => each,
            final LibraryHistory best => switch ((best, each)) {
              // two tries: the one that got further
              (LibraryTried(week: final a), LibraryTried(week: final b)) when b > a => each,
              _ => best,
            },
          },
        );
  }

  /// When [program] finished, derived — no finish time is stored: the last
  /// of its workouts, which closed its final week, or with none of those its
  /// start plus its length. Null while it runs, or for one with no length.
  DateTime? finishedOn(Program program, {required DateTime now, required int firstWeekday}) {
    if (program.weeks == null || !position(program, now: now, firstWeekday: firstWeekday).finished) return null;
    final last = (_marks[program.id] ?? const <ProgramMark>[])
        .where((mark) => mark.isWorkout)
        .map((mark) => mark.at)
        .fold<DateTime?>(null, (latest, at) => latest == null || at.isAfter(latest) ? at : latest);
    return switch ((last, program.createdAt, program.weeks)) {
      (final DateTime last, _, _) => last,
      (null, final DateTime start, final int weeks) => start.add(Duration(days: 7 * weeks)),
      _ => null,
    };
  }

  ProgramPosition position(Program program, {required DateTime now, required int firstWeekday}) {
    final id = program.id;
    return ProgramPosition.of(
      program,
      marks: _marks[id] ?? const [],
      actions: _actions[id] ?? const [],
      now: now,
      firstWeekday: firstWeekday,
    );
  }

  /// [session] as the workout to start (#349): [planSession] with its
  /// program's position, bases and stages, and what it was asked to be. A
  /// template no followed program holds starts as [Template.toWorkout] does,
  /// with no plan. [at] lays out one logged after the fact, as it stood then.
  PlannedWorkout plan(
    Template session, {
    required DateTime now,
    DateTime? at,
    required int firstWeekday,
    required RoundWeight round,
  }) {
    final id = session.programId;
    final program = switch (id) {
      final String id => _programs[id],
      null => null,
    };
    if (id == null || program == null || !program.live) return (workout: session.toWorkout(), plan: null);
    return planProgramSession(
      session,
      program: program,
      marks: _marks[id] ?? const [],
      actions: _actions[id] ?? const [],
      bases: basesOf(id),
      now: now,
      at: at,
      starts: startsOf(_workouts?.history ?? const []),
      firstWeekday: firstWeekday,
      round: round,
    );
  }

  @override
  void onSignOut() {
    userId = null;
    _loaded = false;
    _skipsSettled = false;
    _programs.clear();
    _actions.clear();
    _bases.clear();
    _marks.clear();
    _skips.clear();
    _orphanSkips.clear();
    _owed.clear();
    // a send still out keeps its own: [_keep] asks whose it is
    _grown.clear();
    _holds.clear();
    _heldAnswers.clear();
    _heldRevision = null;
    _history.clear();
    _conflicts.clear();
    _changeIds.clear();
    _coachedReadAt = null;
    _askedAt.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _workouts?.removeListener(_onWorkouts);
    super.dispose();
  }

  /// A send behind the device's copy ([_queue]) can land after the app is
  /// gone: there is nobody left to tell.
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  /// Reads the mirror, then, with the remote leg open, sends what the server
  /// is still owed, and reads the server's programs and what changed in their
  /// history over the mirror's: whole, but for what is still owed. Nobody
  /// awaits this, so each step reports what it throws and the next still runs.
  Future<void> init() async {
    final id = userId;
    if (id == null) {
      _loaded = true;
      return;
    }

    await _step(() => _readMirror(id));
    _loaded = true;
    // for whoever waits on it: a link from a calendar (#391)
    notifyListeners();

    if (!_remote.allowed) {
      _skipsSettled = true;
      notifyListeners();
      return;
    }

    await _queue(() => _flush(id));

    await _step(() async {
      final programs = _merged(await _remoteService.getPrograms());
      if (userId != id) return;
      await _service.storePrograms(programs, id);
      _replace(programs);
      // one only the server had has marks in the mirror all the same: its
      // workouts arrive with the history, not with it
      await _readMarks(id);
      notifyListeners();
    });

    await _step(() => _pullSkips(id));
    if (userId == id) {
      _skipsSettled = true;
      notifyListeners();
    }

    await Future.wait([
      // every program's steps and bases in one read, and from the second
      // launch on only what changed (#707). Whatever became of the list: a
      // program the mirror lacks only holds the read's place where it is.
      _historyOnce(id),
      for (final program in _coached) _changesOnce(id, program.id!),
    ]);
  }

  /// The coach's copies still in play: followed or waiting.
  Iterable<Program> get _coached {
    return _programs.values.where((program) => program.coachId != null && program.id != null && !program.archived);
  }

  /// What the coach changed in [programId] after [after], newest first: what
  /// its band says until the user has looked (#558).
  List<ProgramChange> coachChanges(String programId, {required DateTime after}) {
    final uid = userId;
    return [
      for (final change in (_history[programId] ?? const <ProgramChange>[]).reversed)
        if (change.actorId != null && change.actorId != uid && change.at.isAfter(after)) change,
    ];
  }

  /// A save of the user's to [programId] the coach beat (#558).
  ProgramConflict? conflict(String programId) => _conflicts[programId];

  /// Reads every coach's copy again, with what changed in it, at most once a
  /// minute: coming back to the app, when a push that said so may never have
  /// arrived. Answers the sessions of the copies read, for the template list
  /// to read too.
  Future<Iterable<String>> pullCoached({DateTime? now}) async {
    final at = now ?? DateTime.now();
    if (_coachedReadAt case final DateTime last when at.difference(last) < const Duration(minutes: 1)) return const [];
    _coachedReadAt = at;
    final read = await Future.wait([
      for (final program in [..._coached]) pull(program.id!),
    ]);
    return [for (final program in read.nonNulls) ...program.sessions];
  }

  @override
  int? baseRevisionOf(Template session) {
    return switch (_programs[session.programId]) {
      Program(coachId: String()) && final program => program.sessionRevisions[session.id] ?? 0,
      _ => null,
    };
  }

  @override
  Future<void> beaten(Template mine) async {
    final programId = mine.programId;
    if (programId == null) return;
    _conflicts[programId] = ProgramConflict(programId: programId, session: mine);
    notifyListeners();
    // the revisions the user's version starts from next time
    await pull(programId);
  }

  /// Saves the user's version over the coach's, from the revision just read.
  Future<void> keepMine(String programId) async {
    final conflict = _conflicts.remove(programId);
    notifyListeners();
    switch ((conflict, _programs[programId])) {
      case (ProgramConflict(:final Template session), _):
        await onKeepSession?.call(session);
      case (ProgramConflict(:final Program fields), final Program current):
        await update(
          Program.fromJson({
            ...fields.toMap(),
            // what the coach's version holds besides its fields
            for (final key in const ['revision', 'sessionRevisions', 'sessions', 'joined']) key: current.toMap()[key],
          }),
        );
      default:
        break;
    }
  }

  /// Lets the user's version go, keeping the coach's.
  void dropMine(String programId) {
    if (_conflicts.remove(programId) != null) notifyListeners();
  }

  /// Reads what changed in [programId] since the last change held: oldest
  /// first, a page at a time, a few pages at most.
  Future<void> _readHistory(String uid, String programId, {bool asked = false}) async {
    final held = [...?_history[programId]];
    for (var page = 0; page < 10; page++) {
      final (:items, :cursor) = await _reads(
        uid,
        'getProgramChanges',
        () => _remoteService.getProgramChanges(programId, since: held.lastOrNull?.cursor),
        asked: asked,
      );
      if (userId != uid) return;
      held.addAll(items);
      if (items.isEmpty || cursor == null) break;
    }
    _history[programId] = held;
    notifyListeners();
  }

  /// Reads [programId] from the server over the mirror's copy, with its
  /// actions and bases, and nothing else: the program a push named (#567),
  /// because a coach sent it or the other person changed it. A program this
  /// device still owes the server keeps its own copy, as in [init]. Answers
  /// the program as held afterwards, null for none or with the remote leg
  /// closed.
  Future<Program?> pull(String programId) async {
    final id = userId;
    if (id == null || !_remote.allowed) return null;
    final owed = _owed.values.any((each) => each.row == .program && each.id == programId);
    if (!owed) {
      await _step(() async {
        final program = await _reads(id, 'getProgram', () => _remoteService.getProgram(programId), asked: true);
        if (userId != id) return;
        await _service.storeProgram(program, id);
        if (program.id case final String programId) _programs[programId] = program;
        await _readMarks(id);
        notifyListeners();
      });
    }
    await _pullOnce(id, programId, asked: true);
    if (_programs[programId]?.coachId != null) await _changesOnce(id, programId, asked: true);
    return _programs[programId];
  }

  /// Reads the mirror again, and nothing else: it was re-keyed under the
  /// programs, by a history move (#338) that re-keyed the server's the same.
  Future<void> reread() async {
    if (userId case final String id) await _step(() => _readMirror(id));
  }

  Future<void> _readMirror(String id) async {
    final programs = await _service.getPrograms(id);
    final actions = await _service.getProgramActions(id);
    final bases = await _service.getProgramBases(id);
    final owed = await _service.getProgramsOwed(id);
    final skips = await _service.getSkips(id);
    if (userId != id) return;
    _replace(programs);
    _group(_actions, actions, (action) => action.programId);
    _group(_bases, bases, (base) => base.programId);
    _groupSkips(skips);
    _owed
      ..clear()
      ..addEntries([for (final each in owed) MapEntry((each.row, each.id), each)]);
    await _readMarks(id);
    notifyListeners();
  }

  /// [_pull] through [ProgramReads.once]: a cold start's init and a resume's
  /// [pullCoached] ask for the same programs at once.
  Future<void> _pullOnce(String uid, String programId, {bool asked = false}) {
    return _reads.once('pull', uid, programId, () => _step(() => _pull(uid, programId, asked: asked)), asked: asked);
  }

  /// [_readHistory], as [_pullOnce].
  Future<void> _changesOnce(String uid, String programId, {bool asked = false}) {
    return _reads.once(
      'changes',
      uid,
      programId,
      () => _step(() => _readHistory(uid, programId, asked: asked)),
      asked: asked,
    );
  }

  /// Reads [programId]'s actions and bases from the server over the mirror's.
  /// Either failing fails both, once, naming whichever did.
  Future<void> _pull(String uid, String programId, {bool asked = false}) async {
    final List<ProgramAction> actions;
    final List<ProgramBase> bases;
    try {
      (actions, bases) = await (
        _reads(uid, 'getProgramActions', () => _remoteService.getProgramActions(programId), asked: asked),
        _reads(uid, 'getProgramBases', () => _remoteService.getProgramBases(programId), asked: asked),
      ).wait;
    } on ParallelWaitError<(List<ProgramAction>?, List<ProgramBase>?), (AsyncError?, AsyncError?)> catch (e) {
      final AsyncError(:error, :stackTrace) = _reads.merged([e.errors.$1, e.errors.$2].nonNulls);
      Error.throwWithStackTrace(error, stackTrace);
    }
    if (userId != uid) return;
    await _take(programId, actions, bases);
    if (asked) _askedAt[programId] = DateTime.timestamp();
    notifyListeners();
  }

  /// Keeps [actions] and [bases], the server's, as [programId]'s history, in
  /// the mirror and here: whole, but for what this device still owes.
  Future<void> _take(String programId, List<ProgramAction> actions, List<ProgramBase> bases) async {
    final ownActions = _rowsOwed<ProgramAction>(
      actions,
      .action,
      _actions[programId] ?? const [],
      (action) => action.id,
    );
    final ownBases = _rowsOwed<ProgramBase>(bases, .base, _bases[programId] ?? const [], (base) => base.id);
    await _service.storeProgramActions(programId, ownActions);
    await _service.storeProgramBases(programId, ownBases);
    _actions[programId] = ownActions..sort((a, b) => a.at.compareTo(b.at));
    _bases[programId] = ownBases..sort((a, b) => a.at.compareTo(b.at));
  }

  /// [_pullHistory] through [ProgramReads.once]: a launch's init and the one
  /// that follows an anonymous store's replay ask at once.
  Future<void> _historyOnce(String uid) {
    return _reads.once('history', uid, _noProgram, () => _step(() => _pullHistory(uid)));
  }

  /// The most pages one read follows. A page holds up to fifty programs, so
  /// this is far past any account; it only ends a read the server never does.
  static const _historyPages = 40;

  /// Reads the history of every program that changed since the place this
  /// device last kept (#707), all of them the first time, over the mirror's:
  /// each program comes whole, and replaces what is held but for what is
  /// still owed. One request on a launch with nothing new, where each program
  /// used to cost two.
  ///
  /// The place moves only past pages taken in full. The server sends a
  /// program again only when its history changes, so past a page with
  /// something this build cannot read (a step kind from a later one), or a
  /// program this device does not hold yet, the place stays where it was and
  /// the next launch reads from there again: nothing is lost to the build
  /// that can read it. What can be read is taken meanwhile.
  Future<void> _pullHistory(String uid) async {
    var since = await _service.getProgramHistoryCursor(uid);
    var keeping = true;
    for (final _ in Iterable<void>.generate(_historyPages)) {
      final ProgramHistoryChanges changes;
      try {
        changes = await _historyPage(uid, since);
      } on _StaleCursor {
        // from before the server's database moved: the place means nothing
        // now, and the read starts over
        await _service.storeProgramHistoryCursor(uid, null);
        if (userId != uid) return;
        since = null;
        continue;
      }
      if (userId != uid) return;

      var taken = changes.isWhole;
      for (final ProgramHistoryOf(:programId, :actions, :bases) in changes.programs) {
        if (!_programs.containsKey(programId)) {
          // one deleted here, whose delete the server has yet to hear, has
          // no history to keep; any other is one the list has yet to bring
          taken = taken && _deletedHere(programId);
          continue;
        }
        await _take(programId, actions, bases);
        if (userId != uid) return;
      }
      if (changes.programs.isNotEmpty) notifyListeners();

      final next = changes.cursor;
      keeping = keeping && taken;
      if (keeping && next != null && next != since) await _service.storeProgramHistoryCursor(uid, next);
      if (userId != uid) return;
      // no further page, or a server that says there is one where this one was
      if (!changes.hasMore || next == null || next == since) return;
      since = next;
    }
  }

  /// One page of [_pullHistory], in a slot and retried like every program
  /// read; a cursor the server no longer knows as [_StaleCursor].
  ///
  /// Any other refusal of a cursor is reported, and the cursor goes with it:
  /// the server takes back what it gave unchanged, so one it refuses now it
  /// refuses at every launch, and no program's history would be read again.
  /// The next launch starts over instead.
  Future<ProgramHistoryChanges> _historyPage(String uid, String? since) async {
    try {
      return await _reads(uid, 'getProgramHistory', () => _remoteService.getProgramHistory(since: since));
    } on ProgramReadFailed catch (failed) {
      switch ((since, failed.error)) {
        case (String(), ServerRefusal(code: 'stale_cursor')):
          throw const _StaleCursor();
        case (String(), ServerRefusal()):
          await _service.storeProgramHistoryCursor(uid, null);
      }
      rethrow;
    }
  }

  bool _deletedHere(String programId) {
    return switch (_owed[(ProgramRow.program, programId)]?.change) {
      .deleted || .deletedKeepingTemplates => true,
      .created || .edited || .refused || null => false,
    };
  }

  /// Reads the account's skips from the server over the mirror's, but for
  /// what this device still owes it. They are read whole: a program's
  /// position folds every one of them.
  Future<void> _pullSkips(String uid) async {
    final theirs = await _remoteService.getSkips();
    if (userId != uid) return;
    final skips = _rowsOwed<TrainingSkip>(theirs, .skip, await _service.getSkips(uid), (skip) => skip.id)
      ..sort((a, b) => a.at.compareTo(b.at));
    await _service.storeSkips(skips, uid);
    _groupSkips(skips);
    await _readMarks(uid);
    notifyListeners();
  }

  /// Starts a program with [sessions] as its templates, in their order.
  ///
  /// The sessions are the user's own copies from here on: a library program's
  /// or a shared one's, made by the caller under fresh ids, and filed under the
  /// program here. [program] takes an id and its creation time when it has
  /// none.
  Future<Program> create(Program program, {required List<Template> sessions}) async {
    final uid = userId;
    if (uid == null) throw StateError('a program belongs to an account or a session');

    final id = program.id ?? uuidV7();
    // when each joined, as this device saw it: one filed offline joins the
    // program then, not when it syncs (heart-api#227)
    final joined = DateTime.timestamp().toIso8601String();
    final filed = [
      for (final session in sessions) Template.fromJson({...session.toMap(), 'programId': id, 'joined': joined}),
    ];
    final local = Program.fromJson({
      ...program.toMap(),
      'id': id,
      'sessions': [for (final session in filed) session.id],
      'createdAt': (program.createdAt ?? DateTime.timestamp()).toUtc().toIso8601String(),
    });

    await _templates.storeTemplates(filed, userId: uid);
    await _service.storeProgram(local, uid);
    await _owe(.program, id, .created, programId: id);
    // each session owed its filing until the server has it under the program:
    // the server's copy of a template read over the mirror's would otherwise
    // take it back out
    for (final Template(id: sessionId) in filed) {
      await _owe(.session, sessionId, .edited, programId: id);
    }
    _programs[id] = local;
    notifyListeners();
    await onSessionsChanged?.call();

    if (_remote.allowed) _queueOwed(uid, [(.program, id)], sessions: filed);
    return local;
  }

  /// Creates [program] on the server with [sessions], and keeps its copy.
  ///
  /// The server's create files only the templates it makes. One the account
  /// already holds, a folder made into a program (#348), comes back left out
  /// and joins through its own filing, all of them at once. One that fails
  /// stays owed, and the next [init] files it.
  ///
  /// A create the server already had, one whose answer never reached the
  /// device, answers its old copy: this one is sent again as the edit it is.
  Future<Program> _push(Program program, String uid, {required List<Template> sessions}) async {
    final (row: answered, :created) = await _remoteService.replayProgram(program, sessions: sessions);
    final row = switch ((created, program.coachId)) {
      (false, null) => await _remoteService.editProgram(program),
      _ => answered,
    };
    for (final Template(:id) in sessions.where((session) => row.sessions.contains(session.id))) {
      await _settle(.session, id, answered: true);
    }
    final left = [
      for (final session in sessions)
        if (!row.sessions.contains(session.id)) session,
    ];
    if (left.isEmpty) return _keep(row, uid);

    final programId = row.id ?? program.id;
    if (programId == null) return _keep(row, uid);
    await Future.wait(left.map((session) => _step(() => _file(session, programId, uid))));
    return _keep(Program.fromJson({...row.toMap(), 'sessions': program.sessions}), uid);
  }

  /// Files [session] under [programId] on the server, and keeps its copy.
  Future<void> _file(Template session, String programId, String uid) async {
    final filed = await _remoteService.setTemplateProgram(session, programId: programId);
    // deleted here while the filing was out: its sessions went with it
    if (!_programs.containsKey(programId)) return;
    await _templates.storeTemplates([filed], userId: uid);
    await _settle(.session, session.id, answered: true);
  }

  /// Adds [session], a template the account already holds, to [program] as its
  /// last session (#489). The program's week, its bases and what the user has
  /// done stay as they are: the session joins now, stamped `joined` as this
  /// device saw it, so the position counts it from the next cycle that opens
  /// and never as missed in the ones before (`ProgramPosition.of`).
  ///
  /// It takes the end of the program's order by taking the end of the
  /// template order, which is what the server orders a program's sessions by.
  /// A program with phases runs it in each of them. Each weighted exercise of
  /// it the program has no rule for grows by the program's own working-weight
  /// rule, when it has one ([_inheritedRule]): a program that grows grows its
  /// new session too. Its bases are [seedBases]'s to give.
  ///
  /// Offline-safe as [create] is: the filing, and the program's edit when
  /// rules or phases changed, are owed until the server confirms them.
  ///
  /// [at] is when it joined, for one taken out and put back ([leave]'s Undo):
  /// it joined then, and its place in the cycles stays where it was.
  Future<Program> join(Program program, Template session, {DateTime? at}) async {
    final uid = userId;
    final id = program.id;
    if (uid == null || id == null) throw StateError('a program belongs to an account or a session');
    final current = _programs[id] ?? program;
    if (current.sessions.contains(session.id)) return current;

    final joined = (at ?? DateTime.timestamp()).toUtc();
    final held = await _templates.getTemplates(uid);
    final orders = {for (final template in held) template.id: template.order};
    final behind = current.sessions.map((each) => orders[each] ?? -1).fold(-1, max);
    final order = switch (session.order <= behind) {
      true => held.map((template) => template.order).fold(behind, max) + 1,
      false => session.order,
    };
    final filed = Template.fromJson({
      ...session.toMap(),
      'programId': id,
      'joined': joined.toIso8601String(),
      'order': order,
    });

    final rule = _inheritedRule(current);
    final rules = {
      ...current.rules,
      if (rule != null)
        for (final WorkoutExercise(id: slot, :exercise) in session)
          if (_takesWeight(exercise.category) && current.ruleFor(exercise.id, slot: slot) == null) exercise.id: rule,
    };
    final phases = [
      for (final phase in current.phases)
        // one taken out and put back is still in them: a phase keeps the ids
        // of sessions gone, and the position reads past them
        switch (phase.sessions.contains(session.id)) {
          true => phase,
          false => ProgramPhase(name: phase.name, sessions: [...phase.sessions, session.id], cycles: phase.cycles),
        },
    ];
    final edited =
        rules.length != current.rules.length || current.phases.any((phase) => !phase.sessions.contains(session.id));
    final local = Program.fromJson({
      ...current.copyWith(rules: rules, phases: phases).toMap(),
      'sessions': [...current.sessions, session.id],
      'joined': {
        for (final MapEntry(:key, :value) in current.joined.entries) key: value.toUtc().toIso8601String(),
        session.id: joined.toIso8601String(),
      },
    });

    await _templates.storeTemplates([filed], userId: uid);
    await _service.storeProgram(local, uid);
    if (edited) await _owe(.program, id, .edited, programId: id);
    await _owe(.session, session.id, .edited, programId: id);
    // the program's sessions changed: an answer out for it is older
    _touch((ProgramRow.program, id));
    _programs[id] = local;
    notifyListeners();
    await onSessionsChanged?.call();

    // the edit after the filing: the server's copy names its sessions, the
    // new one among them only once it is filed
    if (_remote.allowed) _queueOwed(uid, [(.session, session.id), (.program, id)], sessions: [filed]);
    return local;
  }

  /// Takes [session] out of [program] (#489), [join] the other way: it stays
  /// as a plain template where it is, its workouts stay the program's history,
  /// and the rules and bases it grew by stay too, for another session of the
  /// same lift or for joining again. The last session stays: a program with
  /// none has nothing to run.
  Future<Program> leave(Program program, Template session) async {
    final uid = userId;
    final id = program.id;
    if (uid == null || id == null) throw StateError('a program belongs to an account or a session');
    final current = _programs[id] ?? program;
    if (!current.sessions.contains(session.id) || current.sessions.length < 2) return current;

    final left = Template.fromJson({...session.toMap(), 'programId': null, 'joined': null});
    final local = Program.fromJson({
      ...current.toMap(),
      'sessions': current.sessions.where((each) => each != session.id).toList(),
      'joined': {
        for (final MapEntry(:key, :value) in current.joined.entries)
          if (key != session.id) key: value.toUtc().toIso8601String(),
      },
    });

    await _templates.storeTemplates([left], userId: uid);
    await _service.storeProgram(local, uid);
    // a session row owed as deleted is one taken out of its program, the
    // template kept
    await _owe(.session, session.id, .deleted, programId: id);
    _touch((ProgramRow.program, id));
    _programs[id] = local;
    notifyListeners();
    await onSessionsChanged?.call();

    if (_remote.allowed) _queueOwed(uid, [(.session, session.id)], sessions: [left]);
    return local;
  }

  /// Takes [template] out of its program on the server, and keeps its copy.
  Future<void> _unfile(Template template, String uid) async {
    final unfiled = await _remoteService.setTemplateProgram(template, programId: null);
    await _templates.storeTemplates([unfiled], userId: uid);
    await _settle(.session, template.id, answered: true);
  }

  /// Saves [program]'s own fields and rules. Sessions change through their
  /// templates.
  Future<Program> update(Program program) async {
    final uid = userId;
    final id = program.id;
    if (uid == null || id == null) return program;

    await _service.storeProgram(program, uid);
    await _owe(.program, id, .edited, programId: id);
    _programs[id] = program;
    notifyListeners();

    if (_remote.allowed) _queueOwed(uid, [(.program, id)]);
    return program;
  }

  /// Sets how the occurrence [slot] of [exerciseId] grows in [program]
  /// (#765), or how every occurrence does with [everywhere]: [rulesWith]'s
  /// rules, saved as any edit of the program is. [slots] are the exercise's
  /// occurrences in the program's sessions. A rule that grows a weight takes
  /// its first base from the next session, unless the caller seeds one.
  Future<Program> setRule(
    Program program, {
    required String exerciseId,
    required String slot,
    required Iterable<String> slots,
    required GrowthRule? rule,
    required bool everywhere,
  }) {
    final current = _programs[program.id] ?? program;
    return update(
      current.copyWith(
        rules: rulesWith(
          current,
          exerciseId: exerciseId,
          slot: slot,
          slots: slots,
          rule: rule,
          everywhere: everywhere,
        ),
      ),
    );
  }

  /// Starts [program], a coach's copy that waits (#557), and stops following
  /// each of [replacing]: a new program from a coach replaces what the user
  /// is on. Starting needs the server, which holds the wait; it throws what
  /// the service threw, and changes nothing here then.
  Future<Program> start(Program program, {Iterable<Program> replacing = const []}) async {
    final uid = userId;
    final id = program.id;
    if (uid == null || id == null || !program.waits) return program;
    await _remoteService.startProgram(id);
    final started = Program.fromJson({...program.toMap()}..remove('waitingSince'));
    await _service.storeProgram(started, uid);
    _programs[id] = started;
    notifyListeners();
    for (final other in replacing) {
      if (other.id != id) await archive(other);
    }
    return started;
  }

  /// Stops following [program], or follows it again. Its history is kept.
  Future<Program> archive(Program program, {bool archived = true}) {
    return update(program.copyWith(archived: archived));
  }

  /// Deletes [program] and its history. Its sessions go with it, or with
  /// [keepTemplates] stay as plain templates; its workouts stay either way.
  Future<void> delete(Program program, {required bool keepTemplates}) async {
    final (id, uid) = (program.id, userId);
    if (id == null) return;

    _programs.remove(id);
    _actions.remove(id);
    _bases.remove(id);
    _marks.remove(id);
    // its skips stay in History, as the mirror keeps their rows
    _orphanSkips.addAll([
      for (final skip in _skips.remove(id) ?? const <TrainingSkip>[])
        TrainingSkip(id: skip.id, at: skip.at, reason: skip.reason, weather: skip.weather, templateId: skip.templateId),
    ]);
    notifyListeners();

    await _service.deleteProgram(id, keepTemplates: keepTemplates);
    // its history goes with it on the server too; and one the server never
    // had is owed nothing at all
    // a skip outlives its program, as on the server: it still goes up; and a
    // session taken out of it still has to leave it there, before the delete
    // takes the program's templates with it
    bool outlives(ProgramOwed owed) => owed.row == .skip || (owed.row == .session && owed.change == .deleted);
    for (final owed in [..._owed.values.where((each) => each.programId == id && !outlives(each))]) {
      await _settle(owed.row, owed.id);
      _touch((owed.row, owed.id));
    }
    // a send out for it now answers for a program no longer here
    _touch((ProgramRow.program, id));
    // owed even of one the server may never have had: its create may be on
    // its way, or may have landed with its answer lost (#917). A server that
    // never had it answers gone, and that settles it
    final change = switch (keepTemplates) {
      true => ProgramOwedChange.deletedKeepingTemplates,
      false => ProgramOwedChange.deleted,
    };
    await _owe(.program, id, change, programId: id);
    await onSessionsChanged?.call();

    if (!_remote.allowed) return;

    // asked even of one never owed to the server: its create may be on its
    // way in a send before this one
    _queue(() async {
      if (userId != uid) return;
      try {
        await _remoteService.deleteProgram(id, keepTemplates: keepTemplates);
      } catch (error) {
        if (!_remote.isGone(error)) rethrow;
      }
      await _settle(.program, id, answered: true);
    });
  }

  /// Takes a step in [program]: repeat, pause, resume, replay from [week], or
  /// a lighter cycle now. History, not state: undoing it is [undo]. A ladder's
  /// advance is [advance].
  Future<ProgramAction> act(Program program, ProgramActionKind kind, {int? week, DateTime? at}) {
    final action = ProgramAction(
      id: uuidV7(),
      programId: program.id,
      kind: kind,
      week: switch (kind) {
        .replay => week,
        _ => null,
      },
      at: at ?? DateTime.timestamp(),
    );
    return _record(
      action,
      .action,
      into: _actions,
      idOf: (action) => action.id,
      store: _service.storeProgramAction,
      confirm: _confirmAction,
      programId: action.programId,
    );
  }

  /// Records that [program]'s ladder moved an exercise [from] one rung [to]
  /// the next, caused by [workoutId] (heart-api#231): deleting that workout
  /// takes it back, as [undo] does. The session template and the rule's key
  /// are the caller's to move.
  Future<ProgramAction> advance(
    Program program, {
    required String from,
    required String to,
    required String workoutId,
    DateTime? at,
  }) {
    final action = ProgramAction(
      id: uuidV7(),
      programId: program.id,
      kind: .advance,
      from: from,
      to: to,
      workoutId: workoutId,
      at: at ?? DateTime.timestamp(),
    );
    return _record(
      action,
      .action,
      into: _actions,
      idOf: (action) => action.id,
      store: _service.storeProgramAction,
      confirm: _confirmAction,
      programId: action.programId,
    );
  }

  /// Records that [program]'s stages rule moved [exerciseId] — or its
  /// occurrence [slot], when the rule is that occurrence's own — to [stage],
  /// caused by [workoutId] (heart-api#256): deleting that workout takes it
  /// back, as [undo] does.
  Future<ProgramAction> moveStage(
    Program program, {
    required String exerciseId,
    String? slot,
    required int stage,
    required String workoutId,
    DateTime? at,
  }) {
    final action = ProgramAction(
      id: uuidV7(),
      programId: program.id,
      kind: .stage,
      exercise: exerciseId,
      slot: slot,
      stage: stage,
      workoutId: workoutId,
      at: at ?? DateTime.timestamp(),
    );
    return _record(
      action,
      .action,
      into: _actions,
      idOf: (action) => action.id,
      store: _service.storeProgramAction,
      confirm: _confirmAction,
      programId: action.programId,
    );
  }

  /// Undoes [action], and the bases it moved with it.
  Future<void> undo(ProgramAction action) async {
    final programId = action.programId;
    final actionId = action.id;
    if (programId == null || actionId == null) return;

    _actions[programId]?.removeWhere((each) => each.id == actionId);
    _bases[programId]?.removeWhere((each) => each.actionId == actionId);
    notifyListeners();

    await _service.deleteProgramAction(actionId);
    await _unowe(.action, actionId, programId: programId);
    if (!_remote.allowed) return;

    try {
      await _remoteService.deleteProgramAction(programId, actionId);
      await _settle(.action, actionId);
    } catch (e, s) {
      onError?.call(e, stacktrace: s);
    }
  }

  /// "Not today" (#312): sets [session] of [program] aside. The session counts
  /// as done in the open cycle and nothing grows
  /// (`docs/2026-10-11.programs.md`): the position moves on, and a growth
  /// rule never reads a skip. History, not state: taking it back is [unskip].
  Future<TrainingSkip> skip(Program program, {required String session, SkipReason? reason, DateTime? at}) {
    return _skipNow(
      TrainingSkip(
        id: uuidV7(),
        at: at ?? DateTime.timestamp(),
        reason: reason?.value,
        templateId: session,
        programId: program.id,
      ),
    );
  }

  /// "Not today" (#312) on a day no program asked anything of: the day set
  /// aside, and nothing else. Heart records it and prescribes nothing.
  Future<TrainingSkip> skipDay({SkipReason? reason, DateTime? at}) {
    return _skipNow(TrainingSkip(id: uuidV7(), at: at ?? DateTime.timestamp(), reason: reason?.value));
  }

  /// [skip] made, and told to [onSkipped] at once: what the day looked like
  /// is taken as the skip is made, not after the server has answered.
  Future<TrainingSkip> _skipNow(TrainingSkip skip) async {
    final taking = switch (userId) {
      final String uid => onSkipped?.call(skip, uid),
      null => null,
    };
    try {
      return await _skipOf(skip);
    } finally {
      await taking;
    }
  }

  /// [skip] again with [reason], the one tap offered after it. The server keeps
  /// a skip as it was first recorded, so the reason comes as the same moment
  /// under a new id, and the first one goes.
  Future<TrainingSkip> giveReason(TrainingSkip skip, SkipReason reason) async {
    final again = TrainingSkip(
      id: uuidV7(),
      at: skip.at,
      reason: reason.value,
      weather: skip.weather,
      templateId: skip.templateId,
      programId: skip.programId,
    );
    // the same skip, said again: what was taken of its day goes with it to
    // the new id, before the first is deleted and a read can prune it
    if ((skip.id, again.id) case (final String from, final String to)) await onSkipReplaced?.call(from, to);
    await _unskip(skip);
    return _skipOf(again);
  }

  Future<TrainingSkip> _skipOf(TrainingSkip skip) async {
    final uid = userId;
    if (uid == null) throw StateError('a skip belongs to an account or a session');
    final programId = skip.programId;
    if (programId == null) {
      _orphanSkips.add(skip);
      notifyListeners();
      await _service.storeSkip(skip, uid);
      await _owe(.skip, skip.id!, .created, programId: _noProgram);
      if (!_remote.allowed) return skip;
      try {
        final saved = await _confirmSkip(skip);
        await _settle(.skip, skip.id!);
        return saved;
      } catch (e, s) {
        onError?.call(e, stacktrace: s);
        return skip;
      }
    }
    _marks.putIfAbsent(programId, () => []).add(ProgramMark.skip(skip));
    return _record(
      skip,
      .skip,
      into: _skips,
      idOf: (skip) => skip.id,
      store: (skip) => _service.storeSkip(skip, uid),
      confirm: _confirmSkip,
      programId: programId,
    );
  }

  /// Takes [skip] back: its session, if it had one, is due again.
  Future<void> unskip(TrainingSkip skip) async {
    try {
      await _unskip(skip);
    } finally {
      if (skip.id case final String id) await onUnskipped?.call(id);
    }
  }

  Future<void> _unskip(TrainingSkip skip) async {
    final programId = skip.programId;
    final skipId = skip.id;
    if (skipId == null) return;

    switch (programId) {
      case final String id:
        _skips[id]?.removeWhere((each) => each.id == skipId);
        _marks[id]?.removeWhere(
          (mark) => !mark.isWorkout && mark.templateId == skip.templateId && mark.at.isAtSameMomentAs(skip.at),
        );
      case null:
        _orphanSkips.removeWhere((each) => each.id == skipId);
    }
    notifyListeners();

    await _service.deleteSkip(skipId);
    await _unowe(.skip, skipId, programId: programId ?? _noProgram);
    if (!_remote.allowed) return;

    try {
      await _remoteService.deleteSkip(skipId);
      await _settle(.skip, skipId);
    } catch (e, s) {
      onError?.call(e, stacktrace: s);
    }
  }

  /// Sets [exerciseId]'s base in [program] to [value], with its cause: the
  /// workout that moved it, the action that did, or neither when the user set
  /// it ("Keep 57.5 kg").
  ///
  /// [slot] is the template exercise the base belongs to, when the program
  /// keeps one per occurrence of a lift used twice (heart-api#232).
  Future<ProgramBase> setBase(
    Program program, {
    required String exerciseId,
    required num value,
    String? slot,
    String? workoutId,
    String? actionId,
    DateTime? at,
  }) {
    assert(workoutId == null || actionId == null, 'a base has one cause');
    final base = ProgramBase(
      id: uuidV7(),
      programId: program.id,
      exerciseId: exerciseId,
      slot: slot,
      value: value,
      workoutId: workoutId,
      actionId: actionId,
      at: at ?? DateTime.timestamp(),
    );
    return _record(
      base,
      .base,
      into: _bases,
      idOf: (base) => base.id,
      store: _service.storeProgramBase,
      confirm: _confirmBase,
      programId: base.programId,
    );
  }

  /// Deletes one value of a base: an edit taken back.
  Future<void> deleteBase(ProgramBase base) async {
    final programId = base.programId;
    final baseId = base.id;
    if (programId == null || baseId == null) return;

    _bases[programId]?.removeWhere((each) => each.id == baseId);
    notifyListeners();

    await _service.deleteProgramBase(baseId);
    await _unowe(.base, baseId, programId: programId);
    if (!_remote.allowed) return;

    try {
      await _remoteService.deleteProgramBase(programId, baseId);
      await _settle(.base, baseId);
    } catch (e, s) {
      onError?.call(e, stacktrace: s);
    }
  }

  /// What finished workouts did to their programs, by workout id: written
  /// once per workout, and read back by the Done page (#351).
  final _grown = <String, Future<List<GrowthMove>>>{};

  /// Runs [workout]'s program's growth rules over it (#350) and writes what
  /// they say: a base grown or cut, a ladder's advance with its session
  /// swapped and its rule moved along, a test session's training maxes.
  /// Once per workout: a second call has the first's answer, and a workout
  /// something was already written for (a finish another device ran) moves
  /// nothing again.
  ///
  /// [session] is the template it was started from, which tells apart the
  /// two occurrences of a lift the program keeps a base for each of. [after]
  /// is the finish still writing it: the rules read the program's history
  /// from the mirror, so they wait for it, and a caller can ask the moment
  /// the finish starts.
  ///
  /// Editing the workout later runs nothing again: what moved stays moved,
  /// and the program page's bases are where it is changed by hand.
  ///
  /// [slots] are [slotsOf] the workout as it stood before the finish dropped
  /// the exercises nobody ticked.
  Future<List<GrowthMove>> grow(
    Workout workout, {
    Template? session,
    Map<String, String>? slots,
    Future<void>? after,
  }) {
    if (_grown[workout.id] case final Future<List<GrowthMove>> running) return running;
    final running = _grown[workout.id] = _grow(workout, session: session, slots: slots, after: after);
    // and what it held, for whoever asked before it ran
    unawaited(
      running.whenComplete(() {
        final held = _heldAnswers[workout.id] ??= Completer();
        if (!held.isCompleted) held.complete(_holds[workout.id] ?? const []);
      }),
    );
    return running;
  }

  /// Moves this person's programs by the workouts their coach logged for
  /// them (#560), as a finish of their own would: once each, oldest first,
  /// with the session it was logged from ([sessionOf] its template id).
  ///
  /// The coach's device can't do it: the bases, stages and marks the rules
  /// read are here. One logged before something else moved its program, an
  /// own finish or an edit by hand, is left as it is: the rules would read a
  /// history it wasn't part of. [reread] reads those programs' moves from the
  /// server first, when another device may have made one since they were
  /// read: coming back to the app. One the user's own pull read in the last
  /// minute, as [pullCoached] just did, is not read again.
  ///
  /// One logged from a session this device hasn't read yet waits, with every
  /// later one of its program: grown without it, the rules would read the
  /// wrong lifts, and the answer would stay. They are tried again next time.
  ///
  /// Only a program [shown] lets be seen moves (#593): one hidden is left as
  /// it was, as if Programs had never been built.
  Future<void> growLogged(
    Iterable<Workout> workouts, {
    required Template? Function(String templateId) sessionOf,
    bool Function(Program program) shown = _every,
    bool reread = false,
  }) async {
    final uid = userId;
    if (uid == null) return;
    // a session logged later than another's growth was written still follows
    final starts = startsOf(workouts);
    List<(Workout, String)> waiting() => [
      for (final workout in workouts)
        if ((workout.loggedBy, workout.programId) case (final String by, final String programId)
            when by != uid && _waits(workout, programId, starts, shown: shown))
          (workout, programId),
    ];
    if (reread && _remote.allowed) {
      final now = DateTime.timestamp();
      // what coming back's pullCoached just read is as fresh as a reread
      bool fresh(String programId) => switch (_askedAt[programId]) {
        final DateTime at => now.difference(at) < const Duration(minutes: 1),
        null => false,
      };
      final read = {
        for (final (_, programId) in waiting())
          if (!fresh(programId)) programId,
      };
      await Future.wait([for (final programId in read) _pullOnce(uid, programId)]);
      if (userId != uid) return;
    }
    final blocked = <String>{};
    for (final (workout, programId) in waiting()..sort((a, b) => a.$1.start.compareTo(b.$1.start))) {
      if (blocked.contains(programId)) continue;
      final session = switch (workout.templateId) {
        final String id => sessionOf(id),
        null => null,
      };
      if (workout.templateId != null && session == null) {
        blocked.add(programId);
        continue;
      }
      await grow(workout, session: session);
    }
  }

  /// Moves this person's program by a session of it they logged after the fact
  /// themselves (#737), as [growLogged] does by one their coach logged: not
  /// once something moved the program since it was, when the rules would read
  /// a history it wasn't part of. [among] are the workouts already in their
  /// history, and [slots] and [after] are [grow]'s. Answers what it wrote.
  ///
  /// [after] is the whole save, the server's part too, as a finish's is: a base
  /// names its workout, the server refuses one it hasn't got, and a refused row
  /// is never sent again.
  Future<List<GrowthMove>> growPast(
    Workout workout, {
    required Iterable<Workout> among,
    Template? session,
    Map<String, String>? slots,
    Future<void>? after,
  }) async {
    final programId = workout.programId;
    if (programId == null) return const [];
    if (!_waits(workout, programId, startsOf(among), shown: _every)) return const [];
    return grow(workout, session: session, slots: slots, after: after);
  }

  /// Whether [workout], logged in [programId], still has its program to move:
  /// one followed and [shown], that it hasn't moved yet, and that nothing
  /// moved since.
  bool _waits(
    Workout workout,
    String programId,
    Map<String, DateTime> starts, {
    required bool Function(Program program) shown,
  }) {
    final followed = switch (_programs[programId]) {
      final Program program => program.live && shown(program),
      null => false,
    };
    if (!followed || _grown.containsKey(workout.id)) return false;
    bool causedBy(String? cause) => cause == workout.id;
    if (basesOf(programId).any((base) => causedBy(base.workoutId))) return false;
    if (actionsOf(programId).any((action) => causedBy(action.workoutId))) return false;
    return !_movedSince(programId, workout.start, starts);
  }

  /// Whether a base or an action of [programId]'s came after [start], by
  /// [movedAt].
  bool _movedSince(String programId, DateTime start, Map<String, DateTime> starts) {
    bool after(String? workoutId, DateTime at) => movedAt(workoutId, at, starts).isAfter(start);
    return basesOf(programId).any((base) => after(base.workoutId, base.at)) ||
        actionsOf(programId).any((action) => after(action.workoutId, action.at));
  }

  /// What [grow] answered for [workoutId], while it is remembered; null when
  /// it never ran on this launch.
  Future<List<GrowthMove>>? grownBy(String workoutId) => _grown[workoutId];

  /// Why [grow]'s run on [workoutId] held what its effort rules held on the
  /// session's ratings (#765): read with the slots and the position the
  /// rules read.
  /// Waits for it when it hasn't: the Done page asks as the finish starts.
  Future<List<ProgramHold>> heldBy(String workoutId) => (_heldAnswers[workoutId] ??= Completer()).future;

  final _holds = <String, List<ProgramHold>>{};
  final _heldAnswers = <String, Completer<List<ProgramHold>>>{};

  Future<List<GrowthMove>> _grow(
    Workout workout, {
    Template? session,
    Map<String, String>? slots,
    Future<void>? after,
  }) async {
    try {
      await after;
    } catch (_) {
      // the finish reports its own failure; the workout is in the mirror
      // whatever the server said
    }
    final uid = userId;
    final program = switch (workout.programId) {
      final String id => _programs[id],
      null => null,
    };
    final id = program?.id;
    if (uid == null || program == null || id == null || !program.live) return const [];
    bool causedBy(String? cause) => cause == workout.id;
    if (basesOf(id).any((base) => causedBy(base.workoutId))) return const [];
    if (actionsOf(id).any((action) => causedBy(action.workoutId))) return const [];

    try {
      final (:moves, :holds) = await _judge(program, workout, uid: uid, session: session, slots: slots);
      _holds[workout.id] = holds;

      // each move on its own: one that fails is reported and left out, and
      // the ones written before and after it still reach Done with their Keep
      final written = <GrowthMove>[];
      for (final move in moves) {
        try {
          written.add(await _write(move, programId: id, workoutId: workout.id));
        } catch (e, s) {
          onError?.call(e, stacktrace: s);
        }
      }
      return written;
    } catch (e, s) {
      onError?.call(e, stacktrace: s);
      // nothing was written: forget the answer, so asking again runs it again
      _grown.remove(workout.id);
      return const [];
    }
  }

  /// What the rules make of [workout] in [program], computed over the
  /// program's history in the mirror and not yet written, and why its effort
  /// rules held what they held.
  Future<({List<GrowthMove> moves, List<ProgramHold> holds})> _judge(
    Program program,
    Workout workout, {
    required String uid,
    Template? session,
    Map<String, String>? slots,
    List<Workout>? among,
  }) async {
    final id = program.id!;
    final (marks, workouts) = await (
      _service.getProgramMarks(uid, id),
      switch (among) {
        final List<Workout> among => Future.value(among),
        null => _service.getProgramWorkouts(uid, id),
      },
    ).wait;
    final start = workout.start;
    final starts = startsOf(workouts);

    // the position as it stood at [moment], and with [plus] marked in it
    ProgramPosition at(DateTime moment, {ProgramMark? plus}) {
      return ProgramPosition.of(
        program,
        marks: [...marks.where((mark) => mark.at.isBefore(moment)), ?plus],
        actions: actionsOf(id).where(
          (action) => movedAt(action.workoutId, action.at, starts).isBefore(moment),
        ),
        now: moment,
      );
    }

    final before = at(start);
    final after = at(start, plus: ProgramMark.workout(workout));
    final bases = currentBasesOf(id);
    final moves = growthOf(
      program,
      workout,
      bases: bases,
      actions: _actions[id] ?? const [],
      earlier: [
        for (final each in workouts)
          if (each.id != workout.id && each.start.isBefore(start)) (workout: each, lighter: at(each.start).lighter),
      ],
      before: before,
      closesCycle: after.week > before.week,
      session: session,
      slots: slots,
    );
    final holds = effortHolds(
      program,
      workout,
      bases: bases,
      before: before,
      moved: {for (final move in moves) move.slot ?? move.exerciseId},
      session: session,
      slots: slots,
    );
    return (moves: moves, holds: holds);
  }

  /// Judges [workout] again once the user rated its sets (#765): "Rate them"
  /// on the Done page, for an effort rule that held because sets had no
  /// rating. Only the moves the finish didn't make, under an effort rule, and
  /// only a grow: ratings that came late never cut. Nothing while a later
  /// session of the program was judged against the held weight, or once the
  /// base was changed by hand since: either already moved past it.
  Future<List<GrowthMove>> rateHeld(Workout workout, {Template? session}) async {
    final uid = userId;
    final program = switch (workout.programId) {
      final String id => _programs[id],
      null => null,
    };
    final id = program?.id;
    if (uid == null || program == null || id == null || !program.live) return const [];
    try {
      final workouts = await _service.getProgramWorkouts(uid, id);
      if (workouts.any((each) => each.id != workout.id && each.start.isAfter(workout.start))) return const [];
      final caused = {
        for (final base in basesOf(id))
          if (base.workoutId == workout.id) base.slot ?? base.exerciseId,
        for (final action in actionsOf(id))
          if (action.workoutId == workout.id) ?(action.slot ?? action.exercise),
      };
      final current = currentBasesOf(id);
      final (:moves, holds: _) = await _judge(program, workout, uid: uid, session: session, among: workouts);
      // a lift the finish dropped an occurrence of can't be told apart by
      // its place any more: its occurrences' own moves are left alone
      bool ambiguous(String exerciseId) {
        bool same(WorkoutExercise each) => each.exercise.id == exerciseId;
        return workout.where(same).length < (session?.where(same).length ?? 0);
      }

      final written = <GrowthMove>[];
      for (final move in moves) {
        final key = move.slot ?? move.exerciseId;
        if (move.step is! Grow || caused.contains(key)) continue;
        if (program.ruleFor(move.exerciseId, slot: move.slot) is! EffortThenWeight) continue;
        if (move.slot != null && ambiguous(move.exerciseId)) continue;
        // set by hand after the session: the user's word stands
        if (current[key] case ProgramBase(workoutId: null, :final at) when at.isAfter(workout.start)) continue;
        // each on its own, as a finish writes them
        try {
          written.add(await _write(move, programId: id, workoutId: workout.id));
        } catch (e, s) {
          onError?.call(e, stacktrace: s);
        }
      }
      return written;
    } catch (e, s) {
      onError?.call(e, stacktrace: s);
      return const [];
    }
  }

  Future<GrowthMove> _write(GrowthMove move, {required String programId, required String workoutId}) async {
    final program = _programs[programId];
    if (program == null) return move;
    switch (move.step) {
      case Grow(:final value) || Cut(:final value):
        final base = await setBase(
          program,
          exerciseId: move.exerciseId,
          value: value,
          slot: move.slot,
          workoutId: workoutId,
        );
        return move.written(base: base);
      case Advance(:final to):
        final action = await advance(program, from: move.exerciseId, to: to, workoutId: workoutId);
        await _climb(program, from: move.exerciseId, to: to);
        return move.written(action: action);
      case ToStage(:final stage, :final base):
        final action = await moveStage(
          program,
          exerciseId: move.exerciseId,
          slot: move.slot,
          stage: stage,
          workoutId: workoutId,
        );
        // the last stage's miss starts over lighter: a base of its own
        final cut = switch (base) {
          final num value => await setBase(
            program,
            exerciseId: move.exerciseId,
            value: value,
            slot: move.slot,
            workoutId: workoutId,
          ),
          null => null,
        };
        return move.written(base: cut, action: action);
      case Hold() || Missed():
        return move;
    }
  }

  /// "Keep" (#351): takes back what [move] wrote, and nothing else. A base
  /// goes back to the one before it; a stage to the one before; an advance
  /// goes back down its ladder, sessions and rule with it.
  Future<void> keep(GrowthMove move) async {
    if (move.base case final ProgramBase base) await deleteBase(base);
    if (move.action case final ProgramAction action) {
      await undo(action);
      if (action case ProgramAction(kind: .advance, :final programId?, :final from?, :final to?)) {
        if (lookup(programId) case final Program program) await _climb(program, from: to, to: from);
      }
    }
  }

  /// "In the program" on a replace from the sheet (#354): [to] takes [from]'s
  /// place in every session of [program] that holds it, and [from]'s growth
  /// rule moves across with it. Bases stay with [from]: a different exercise's
  /// load is its own to find, and a replace taken back finds them again.
  Future<void> replaceExercise(Program program, {required String from, required String to}) {
    return _climb(program, from: from, to: to);
  }

  /// Moves [program]'s ladder rule from [from] to [to], and its sessions'
  /// [from] to [to] with it (heart-api#231): the rule is keyed by the rung the
  /// sessions hold.
  ///
  /// When [to] already has a rule of its own, the rules stay as they are: [to]
  /// keeps its own, which its other sessions grow by, and the moved one stays
  /// under [from], where moving back finds it again. Re-keying would put two
  /// rules on one key and silently lose one of them.
  Future<void> _climb(Program program, {required String from, required String to}) async {
    final current = _programs[program.id] ?? program;
    if (!current.rules.containsKey(to)) {
      await update(
        current.copyWith(
          rules: {
            for (final MapEntry(:key, :value) in current.rules.entries) key == from ? to : key: value,
          },
        ),
      );
    }
    await onAdvance?.call(current.sessions, from: from, to: to);
  }

  /// Reads every program's marks from the mirror again: a workout of one was
  /// finished, deleted, or arrived from another device. Its steps and bases
  /// too: a deleted workout takes the bases and the advance it caused.
  Future<void> refreshMarks() async {
    final id = userId;
    if (id == null) return;
    await _step(() async {
      final (actions, bases) = await (_service.getProgramActions(id), _service.getProgramBases(id)).wait;
      await _readMarks(id);
      if (userId != id) return;
      _group(_actions, actions, (action) => action.programId);
      _group(_bases, bases, (base) => base.programId);
      notifyListeners();
    });
  }

  /// [Workouts.historyRevision] when last looked at. A change is a workout
  /// finished, edited, deleted or paged down, already in the mirror: each may
  /// move a position.
  int? _heldRevision;

  void _onWorkouts() {
    final revision = _workouts?.historyRevision;
    if (revision == _heldRevision) return;
    _heldRevision = revision;
    if (_programs.isNotEmpty) refreshMarks();
  }

  Future<void> _readMarks(String uid) async {
    final ids = [..._programs.keys];
    final marks = await Future.wait(ids.map((programId) => _service.getProgramMarks(uid, programId)));
    _marks
      ..clear()
      ..addAll(Map.fromIterables(ids, marks));
  }

  /// Keeps the server's [row] in place of the local copy, unless the program
  /// was written here again while the send that brought it was out: the
  /// device's copy is the newer one then, and still owed. Or deleted here
  /// meanwhile: then there is nothing to keep it in.
  Future<Program> _keep(Program row, String uid) async {
    // the answer of a session that has ended: not the next one's
    if (userId != uid) return row;
    if (row.id case final String id) {
      final key = (ProgramRow.program, id);
      if (_sentAt case final sent? when sent[key] != _versions[key] || !_programs.containsKey(id)) {
        // the device's fields are the newer, but the server's revision is
        // the one the next edit of a coach's copy goes from (#558)
        if (_programs[id] case final Program held when row.coachId != null && held.revision != row.revision) {
          final revised = Program.fromJson({...held.toMap(), 'revision': row.revision});
          _programs[id] = revised;
          await _service.storeProgram(revised, uid);
          return revised;
        }
        return _programs[id] ?? row;
      }
    }
    await _service.storeProgram(row, uid);
    if (row.id case final String id) _programs[id] = row;
    notifyListeners();
    return row;
  }

  /// Writes [row] locally and, with the remote leg open, to the server, whose
  /// copy then replaces it ([confirm]).
  Future<T> _record<T>(
    T row,
    ProgramRow kind, {
    required Map<String, List<T>> into,
    required String? Function(T) idOf,
    required Future<void> Function(T) store,
    required Future<T> Function(T) confirm,
    required String? programId,
  }) async {
    final id = idOf(row);
    if (programId == null || id == null) throw ArgumentError.notNull('programId');
    into.putIfAbsent(programId, () => []).add(row);
    notifyListeners();
    await store(row);
    await _owe(kind, id, .created, programId: programId);

    if (!_remote.allowed) return row;
    // a program made here the server has yet to have (#917): the row goes
    // behind its create, or it would be refused for a program it lacks
    if (_owed[(ProgramRow.program, programId)]?.change == .created) {
      // the create first: one that got no answer is still owed, and goes now
      if (userId case final String uid) _queueOwed(uid, [(.program, programId), (kind, id)]);
      return row;
    }
    // behind every send before it, as any owed row goes: a flush under way
    // may be sending this one already, and the two would make it twice
    final answer = Completer<T>();
    _queue(() async {
      try {
        final uid = userId;
        // sent by the flush before it, or the session gone: nothing to do
        if (uid == null || !_owed.containsKey((kind, id))) {
          answer.complete(_held<T>(into, programId, id, idOf) ?? row);
          return;
        }
        await _waitFor((row: kind, id: id, programId: programId, change: ProgramOwedChange.created), uid, null);
        final saved = await confirm(row);
        await _settle(kind, id);
        answer.complete(saved);
      } on NamedNotYetSent {
        answer.complete(row);
      } catch (e, s) {
        onError?.call(e, stacktrace: s);
        answer.complete(row);
      }
    });
    return answer.future;
  }

  Future<ProgramAction> _confirmAction(ProgramAction action) {
    return _confirm(
      action,
      into: _actions,
      idOf: (action) => action.id,
      store: _service.storeProgramAction,
      forget: _service.deleteProgramAction,
      replay: _remoteService.replayProgramAction,
    );
  }

  Future<TrainingSkip> _confirmSkip(TrainingSkip skip) {
    return _confirm(
      skip,
      into: _skips,
      idOf: (skip) => skip.id,
      store: (skip) async {
        if (userId case final String uid) await _service.storeSkip(skip, uid);
      },
      forget: _service.deleteSkip,
      replay: _remoteService.replaySkip,
    );
  }

  Future<ProgramBase> _confirmBase(ProgramBase base) {
    return _confirm(
      base,
      into: _bases,
      idOf: (base) => base.id,
      store: _service.storeProgramBase,
      forget: _service.deleteProgramBase,
      replay: _remoteService.replayProgramBase,
    );
  }

  /// Sends [row] to the server and keeps its copy. The server's can be another
  /// row: a bump a second device already wrote for the same workout comes back
  /// as the first one, and this device's copy goes ([forget]).
  Future<T> _confirm<T>(
    T row, {
    required Map<String, List<T>> into,
    required String? Function(T) idOf,
    required Future<void> Function(T) store,
    required Future<void> Function(String id) forget,
    required Future<Replayed<T>> Function(T) replay,
  }) async {
    final (row: saved, created: _) = await replay(row);
    final (mine, theirs) = (idOf(row), idOf(saved));
    if (mine != null && mine != theirs) await forget(mine);
    await store(saved);
    for (final rows in into.values) {
      if (rows.any((each) => idOf(each) == mine)) {
        rows
          ..removeWhere((each) => idOf(each) == mine || idOf(each) == theirs)
          ..add(saved);
      }
    }
    notifyListeners();
    return saved;
  }

  /// Records that the server has not confirmed [change] to [row] [id] yet.
  /// Only with an account: an anonymous session's store goes up whole, with
  /// the upsync, when one arrives.
  Future<void> _owe(ProgramRow row, String id, ProgramOwedChange change, {required String programId}) async {
    final uid = userId;
    if (uid == null || !_remote.account) return;
    final key = (row, id);
    final owed = (
      row: row,
      id: id,
      programId: programId,
      // an edit to a row the server has never had is still its create
      change: switch ((_owed[key]?.change, change)) {
        (.created, .edited) => ProgramOwedChange.created,
        // refused as made: an edit of it is the device's alone too
        (.refused, .created || .edited) => ProgramOwedChange.refused,
        _ => change,
      },
    );
    _owed[key] = owed;
    _touch(key);
    await _service.owePrograms(uid, owed);
  }

  /// Throws [NamedNotYetSent] while what [owed] names is not on the server
  /// yet (#917): an exercise or a folder made offline, or the workout a step
  /// was caused by. The server refuses a row naming one it lacks, and a
  /// program lets such a row go for good. Read as the device holds it now,
  /// or as the write being sent left its sessions in [written].
  Future<void> _waitFor(ProgramOwed owed, String uid, List<Template>? written) async {
    final (:row, :id, :programId, :change) = owed;
    final held = await _templates.getTemplates(uid);
    List<Template> sessions(bool Function(Template) which) {
      final mine = held.where(which).toList();
      return switch (mine) {
        [] => [...?written?.where(which)],
        _ => mine,
      };
    }

    final filed = switch (row) {
      // an edit of the program's own fields names no session: its create did
      .program when change != .created => const <Template>[],
      .program => sessions((each) => each.programId == id),
      .session => sessions((each) => each.id == id),
      .action || .base || .skip => const <Template>[],
    };
    final action = switch (row) {
      .action => _held(_actions, programId, id, (action) => action.id),
      _ => null,
    };
    final exercises = {
      if (row == .program) ...?_programs[id]?.rules.keys,
      for (final session in filed)
        for (final exercise in session) exercise.exercise.id,
      if (row == .base) ?_held(_bases, programId, id, (base) => base.id)?.exerciseId,
      ?action?.from,
      ?action?.to,
    };
    final folders = {for (final session in filed) ?session.folderId};
    if (namedFirst case final first? when !await first(exercises)) throw const NamedNotYetSent();
    if (foldersFirst case final first? when folders.isNotEmpty && !await first(folders)) throw const NamedNotYetSent();
    if ((workoutFirst, action?.workoutId) case (final first?, final String workout) when !await first(workout)) {
      throw const NamedNotYetSent();
    }
  }

  /// [key] written again here, owed or not: an answer out for it is older.
  void _touch((ProgramRow, String) key) => _versions[key] = (_versions[key] ?? 0) + 1;

  /// Records a deletion: a row the server never had is owed nothing.
  Future<void> _unowe(ProgramRow row, String id, {required String programId}) async {
    switch (_owed[(row, id)]?.change) {
      // the server never had it, or refused it
      case .created || .refused:
        await _settle(row, id);
      case _:
        await _owe(row, id, .deleted, programId: programId);
    }
  }

  /// [row] [id] is owed nothing more. [answered] is for a send's answer,
  /// which settles only what was owed when the send began ([_sentAt]): a row
  /// owed again since holds a later write, still to be sent.
  Future<void> _settle(ProgramRow row, String id, {bool answered = false}) async {
    final key = (row, id);
    // answered: the name it went under is spent, whatever is owed after it
    _changeIds.remove(key);
    if (answered && _sentAt?[key] != _versions[key]) {
      // a create the server has now, written again meanwhile: what is still
      // owed is that write, which the server takes as an edit
      if (_owed[key] case final ProgramOwed owed? when owed.change == .created && userId != null) {
        final edited = (row: row, id: id, programId: owed.programId, change: ProgramOwedChange.edited);
        _owed[key] = edited;
        await _service.owePrograms(userId!, edited);
      }
      return;
    }
    if (_owed.remove((row, id)) == null) return;
    await _service.settleProgram(row, id);
  }

  /// Sends what the server is owed: programs before what names them, and a
  /// program's deletion after the rows it takes with it. Stops at the first
  /// failure that is not a refusal: the network is down, and the rest would
  /// only fail the same way.
  Future<void> _flush(String uid) async {
    final owed = [..._owed.values]..sort((a, b) => _turn(a).compareTo(_turn(b)));
    // programs with a row the server refused, each read whole again after
    final refused = <String>{};
    // programs with a row that waits on what it names (#917): their later
    // rows wait with it, and every other program's still go
    final waiting = <String>{};
    for (final each in owed) {
      if (userId != uid) return;
      // settled on the way: a program's create files its sessions
      if (!_owed.containsKey((each.row, each.id))) continue;
      if (waiting.contains(each.programId) || _isRefusedHere(each.programId)) continue;
      try {
        await _send(each, uid);
        await _settle(each.row, each.id, answered: true);
      } on ReadDropped {
        return;
      } on NamedNotYetSent {
        waiting.add(each.programId);
        continue;
      } catch (e, s) {
        onError?.call(e, stacktrace: s);
        // asking again gets the same answer: the row stays as it is here,
        // and the server's copy decides what the next read keeps
        if (!_isRefusal(e)) break;
        if (await _refuseCreate(each, uid)) continue;
        await _settle(each.row, each.id, answered: true);
        // a step or base, that is: the launch's read brings only histories
        // that changed on the server (#707), and a refused row changed none
        if (each.row case .action || .base) refused.add(each.programId);
      }
    }
    await Future.wait([
      for (final programId in refused)
        if (_programs.containsKey(programId)) _pullOnce(uid, programId),
    ]);
  }

  /// Sends what is owed of [keys], in their order: one write's rows, behind
  /// whatever was sent before it ([_queue]). A refusal settles its row, as
  /// [_flush] does; a failure with no answer leaves it and the rest owed for
  /// the next launch.
  ///
  /// [sessions] are the templates as the write filed them: the mirror's are
  /// read for any other.
  Future<void> _sendOwed(
    String uid,
    List<(ProgramRow, String)> given, {
    List<Template>? sessions,
    Map<(ProgramRow, String), int?> writtenAt = const {},
  }) async {
    // a program's rows go behind its create, whenever that is still owed: a
    // join or a leave of one the server has yet to have would be refused
    final creates = {
      for (final programId in {for (final key in given) ?_owed[key]?.programId})
        if (_owed[(ProgramRow.program, programId)]?.change == .created) (ProgramRow.program, programId),
    };
    final keys = [...creates, ...given.where((each) => !creates.contains(each))];
    for (final key in keys) {
      if (userId != uid) return;
      final owed = _owed[key];
      if (owed == null || _isRefusedHere(owed.programId)) continue;
      // the write's own sessions only for a row nothing wrote again since
      final mine = writtenAt.containsKey(key) && writtenAt[key] == _versions[key] ? sessions : null;
      try {
        await _send(owed, uid, sessions: mine);
        await _settle(owed.row, owed.id, answered: true);
      } on ReadDropped {
        return;
      } on NamedNotYetSent {
        return;
      } catch (e, s) {
        onError?.call(e, stacktrace: s);
        if (!_isRefusal(e)) return;
        if (await _refuseCreate(owed, uid)) return;
        await _settle(owed.row, owed.id, answered: true);
      }
    }
  }

  /// Whether [programId] was made here and refused by the server (#917).
  bool _isRefusedHere(String programId) => _owed[(ProgramRow.program, programId)]?.change == .refused;

  /// [owed], refused: when it is a program's create, the program stays on
  /// the device as it is, marked refused with every row of it, never sent
  /// again and never taken away by a read of the server. Told once. Answers
  /// whether it was one.
  Future<bool> _refuseCreate(ProgramOwed owed, String uid) async {
    if ((owed.row, owed.change) != (ProgramRow.program, ProgramOwedChange.created)) return false;
    final programId = owed.id;
    for (final each in [..._owed.values.where((each) => each.programId == programId)]) {
      final refused = (row: each.row, id: each.id, programId: programId, change: ProgramOwedChange.refused);
      _owed[(each.row, each.id)] = refused;
      await _service.owePrograms(uid, refused);
    }
    if (userId == uid && !_disposed) {
      if (_programs[programId] case final Program program) onProgramRefused?.call(program);
    }
    return true;
  }

  /// Told that the server refused a program made on the device (#917): it
  /// stays here, the device's alone. Once. Set by the app.
  void Function(Program program)? onProgramRefused;

  static int _turn(ProgramOwed owed) {
    return switch (owed) {
      (row: .program, change: .created || .edited, id: _, programId: _) => 0,
      (row: .action || .base || .session || .skip, change: .created || .edited, id: _, programId: _) => 1,
      (row: .action || .base || .session || .skip, change: .refused, id: _, programId: _) => 4,
      (row: .action || .base || .session || .skip, change: _, id: _, programId: _) => 2,
      (row: .program, change: .refused, id: _, programId: _) => 4,
      (row: .program, change: _, id: _, programId: _) => 3,
    };
  }

  Future<void> _send(ProgramOwed owed, String uid, {List<Template>? sessions}) async {
    final (:row, :id, :programId, :change) = owed;
    // a row names exercises, and a session its folder: one the server has
    // yet to have would be refused for good (#917). A deletion names none.
    if (change case .created || .edited) await _waitFor(owed, uid, sessions);
    switch ((row, change)) {
      case (_, .refused):
        // the device's alone: never sent
        return;
      case (.program, .created):
        if (_programs[id] case final Program program) {
          // as the mirror has them now: a folder they are filed in may have
          // turned out to be another since the write. The write's own only
          // where the mirror lacks some, and they are all of the program's: a
          // join's one session is not the program a create sends
          bool all(List<Template> held) => program.sessions.every((each) => held.any((t) => t.id == each));
          final mirror = [
            for (final template in await _templates.getTemplates(uid))
              if (template.programId == id) template,
          ];
          final filed = switch (sessions) {
            final List<Template> written when !all(mirror) && all(written) => written,
            _ => mirror,
          };
          await _push(program, uid, sessions: filed);
        }
      case (.program, .edited):
        if (_programs[id] case final Program program) await _sendEdit(program, uid);
      case (.program, .deleted || .deletedKeepingTemplates):
        try {
          await _remoteService.deleteProgram(id, keepTemplates: change == .deletedKeepingTemplates);
        } catch (error) {
          // one the server never had, or has let go: done
          if (!_remote.isGone(error)) rethrow;
        }
      case (.action, .created || .edited):
        if (_held(_actions, programId, id, (action) => action.id) case final ProgramAction action) {
          await _confirmAction(action);
        }
      case (.action, _):
        await _remoteService.deleteProgramAction(programId, id);
      case (.base, .created || .edited):
        if (_held(_bases, programId, id, (base) => base.id) case final ProgramBase base) await _confirmBase(base);
      case (.base, _):
        await _remoteService.deleteProgramBase(programId, id);
      case (.skip, .created || .edited):
        // read from the mirror, not the program's list: one whose program
        // was deleted since is owed all the same
        final held = await _service.getSkips(uid);
        if (held.where((skip) => skip.id == id).firstOrNull case final TrainingSkip skip) await _confirmSkip(skip);
      case (.skip, _):
        await _remoteService.deleteSkip(id);
      case (.session, .deleted || .deletedKeepingTemplates):
        // taken out of its program (#489): the template stays
        if (await _session(id, uid, sessions) case final Template session) {
          await _unfile(session, uid);
          await onSessionsChanged?.call();
        }
      case (.session, .created || .edited):
        if (await _session(id, uid, sessions) case final Template session) {
          await _file(session, programId, uid);
          await onSessionsChanged?.call();
        }
    }
  }

  /// The template [id] as the write being sent left it in [written], or else
  /// as the mirror holds it. Filed where the mirror has it now: its folder
  /// may have turned out to be another since the write (#917).
  Future<Template?> _session(String id, String uid, List<Template>? written) async {
    bool named(Template template) => template.id == id;
    final held = (await _templates.getTemplates(uid)).where(named).firstOrNull;
    return switch ((written?.where(named).firstOrNull, held)) {
      (final Template mine, final Template now) when mine.folderId != now.folderId => mine.copyWith(folder: now.folder),
      (final Template mine, _) => mine,
      (null, final now) => now,
    };
  }

  /// Sends an edit of [program]'s own fields, and keeps the server's copy.
  Future<Program> _sendEdit(Program program, String uid) async {
    return switch (program.coachId) {
      String() => _editCoached(program, uid, changeId: _changeIds[(ProgramRow.program, program.id!)] ??= uuidV7()),
      null => _keep(await _remoteService.editProgram(program), uid),
    };
  }

  /// Sends the user's edit of a coach's copy's own fields from the revision
  /// it was read at (#558). When the coach changed them first, theirs comes
  /// back here and the user's waits in [conflict].
  Future<Program> _editCoached(Program program, String uid, {required String changeId}) async {
    final id = program.id!;
    try {
      return await _keep(
        await _remoteService.editProgram(program, baseRevision: program.revision, changeId: changeId),
        uid,
      );
    } catch (error) {
      if (!isProgramChanged(error)) rethrow;
      _conflicts[id] = ProgramConflict(programId: id, fields: program);
      return _keep(await _reads(uid, 'getProgram', () => _remoteService.getProgram(id), asked: true), uid);
    }
  }

  static T? _held<T>(Map<String, List<T>> rows, String programId, String id, String? Function(T) idOf) {
    return rows[programId]?.where((each) => idOf(each) == id).firstOrNull;
  }

  /// The server's [programs], but for what this device still owes it: one it
  /// has not had yet, or not this version of, is the mirror's, and one deleted
  /// here stays deleted.
  List<Program> _merged(List<Program> programs) {
    final owed = {
      for (final each in _owed.values)
        if (each.row == .program) each.id: each.change,
    };
    return [
      for (final program in programs)
        if (!owed.containsKey(program.id)) program,
      for (final MapEntry(key: id, value: change) in owed.entries)
        if ((change == .created || change == .edited || change == .refused) && _programs[id] != null) _programs[id]!,
    ]..sort(_byCreation);
  }

  static int _byCreation(Program a, Program b) {
    return switch ((a.createdAt, b.createdAt)) {
      (final DateTime x, final DateTime y) when x != y => x.compareTo(y),
      _ => (a.id ?? '').compareTo(b.id ?? ''),
    };
  }

  /// As [_merged], for one program's actions or bases.
  List<T> _rowsOwed<T>(List<T> theirs, ProgramRow row, List<T> held, String? Function(T) idOf) {
    final owed = {
      for (final each in _owed.values)
        if (each.row == row) each.id: each.change,
    };
    return [
      for (final each in theirs)
        if (!owed.containsKey(idOf(each))) each,
      for (final each in held)
        if (owed[idOf(each)] case .created || .refused) each,
    ];
  }

  /// Read as every owed write's answer is ([RemoteAccess.owedAnswerOf]).
  bool _isRefusal(Object error) => _remote.owedAnswerOf(_unwrapped(error)) == .refused;

  /// What a read wrapped ([ProgramReadFailed]) failed with: the answer is the
  /// server's to that call.
  static Object _unwrapped(Object error) => switch (error) {
    ProgramReadFailed(:final error) => error,
    _ => error,
  };

  void _replace(Iterable<Program> programs) {
    _programs
      ..clear()
      ..addEntries([
        for (final program in programs)
          if (program.id case final String id) MapEntry(id, program),
      ]);
  }

  void _groupSkips(Iterable<TrainingSkip> skips) {
    _group(_skips, skips, (skip) => skip.programId);
    _orphanSkips
      ..clear()
      ..addAll(skips.where((skip) => skip.programId == null));
  }

  static void _group<T>(Map<String, List<T>> into, Iterable<T> rows, String? Function(T) programOf) {
    into.clear();
    for (final row in rows) {
      if (programOf(row) case final String programId) into.putIfAbsent(programId, () => []).add(row);
    }
  }

  Future<void> _step(Future<void> Function() body) async {
    try {
      await body();
    } on ReadDropped {
      // for an account that left: nothing to say
    } catch (e, s) {
      onError?.call(e, stacktrace: s);
    }
  }
}

/// The server no longer knows the cursor a history read was made from.
class _StaleCursor implements Exception {
  const new();
}

/// The user's history with one of the library's programs (#F27): what its
/// card and its page say beside it. Local, from the copies they made.
sealed class LibraryHistory {
  const new();

  /// Lower says more: following beats finished beats tried.
  int get rank;
}

/// A copy is being followed now.
final class LibraryFollowing extends LibraryHistory {
  const new();

  @override
  int get rank => 0;
}

/// A copy ran to its end, [on] the day its last session was, when known.
final class LibraryFinished extends LibraryHistory {
  final DateTime? on;

  const new({this.on});

  @override
  int get rank => 1;
}

/// A copy was put down before its end, at [week] of [weeks] (null for an
/// open-ended program).
final class LibraryTried extends LibraryHistory {
  final int week;
  final int? weeks;

  const new({required this.week, required this.weeks});

  @override
  int get rank => 2;
}

/// When [program] would end at this pace (#F33): the last day of its last
/// program week, counted from the calendar week holding [now] — the open
/// program week runs through it, and each one left takes a week after. A
/// week only moves when its sessions are done or skipped, and a paused one
/// not at all, so a pause or a slow week pushes the end out on its own.
/// Null for an open-ended program, or one already finished.
DateTime? projectedEnd(Program program, ProgramPosition position, {required DateTime now, required int firstWeekday}) {
  final weeks = program.weeks;
  if (weeks == null || position.finished) return null;
  final start = weekOf(now, firstWeekday: firstWeekday);
  return DateTime(start.year, start.month, start.day + 7 * (weeks - position.week + 1) - 1);
}

/// The rule [program] grows a working weight by, for a weighted exercise of a
/// session that joins it (#489): the one most of its exercises grow by, of
/// the rules a lift can take whatever it is. A training max and its stages
/// are programmed lift by lift, so neither is handed on. Null for a program
/// that grows no working weight, whose new session runs as written.
GrowthRule? _inheritedRule(Program program) {
  final counts = <String, (GrowthRule, int)>{};
  for (final rule in program.rules.values) {
    if (rule case AddWeight() || RangeThenWeight() || EffortThenWeight()) {
      final key = jsonEncode(rule.toMap());
      counts[key] = (rule, (counts[key]?.$2 ?? 0) + 1);
    }
  }
  return counts.values
      .fold<(GrowthRule, int)?>(null, (best, each) => best == null || each.$2 > best.$2 ? each : best)
      ?.$1;
}

/// Whether a lift of [category] carries a working weight a rule can grow.
bool _takesWeight(Category category) {
  return switch (category) {
    .barbell || .dumbbell || .machine || .weightedBodyWeight => true,
    .assistedBodyWeight || .repsOnly || .cardio || .duration || .weightedDistance || .weightedDuration => false,
  };
}

extension ProgramLife on Program {
  /// A coach's copy sent while the user was on something else, not started
  /// yet (#557).
  bool get waits => waitingSince != null;

  /// Followed: neither stopped nor waiting to be started.
  bool get live => !archived && !waits;
}

/// Every program, for [Programs.growLogged]'s default.
bool _every(Program _) => true;

/// [Programs] as far as a predicate lets any be seen (#593): the same reads,
/// without the programs it hides.
final class ShownPrograms {
  final Programs _programs;
  final bool Function(Program program) _shown;

  new _(this._programs, this._shown);

  /// [Programs.all] that are shown, archived ones included.
  Iterable<Program> get all => _programs.all.where(_shown);

  /// [Programs.following] that are shown.
  Iterable<Program> get following => _programs.following.where(_shown);

  /// [Programs.waiting] that are shown.
  Iterable<Program> get waiting => _programs.waiting.where(_shown);

  /// The shown programs the user stopped following.
  Iterable<Program> get stopped => all.where((program) => program.archived);

  /// Whether any program is shown, stopped ones included.
  bool get isNotEmpty => all.isNotEmpty;

  /// [Programs.lookup], while that program is shown.
  Program? lookup(String programId) => _only(_programs.lookup(programId));

  /// [Programs.programOf], while that program is shown.
  Program? programOf(TrainingSkip skip) => _only(_programs.programOf(skip));

  Program? _only(Program? program) {
    return switch (program) {
      final Program program when _shown(program) => program,
      _ => null,
    };
  }
}

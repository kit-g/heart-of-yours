import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'test_utils.dart';
import 'note_service_fake.dart';

/// A ledger and a debt that live in memory, the way the database keeps them.
class _Ledger extends Fake implements LocalUpsyncService {
  final owed = <String>{};
  final entries = <String, Map<UpsyncResource, Map<String, UpsyncOutcome>>>{};
  final rekeys = <(String, String)>[];
  final exerciseMerges = <(String, String)>[];
  final folderMerges = <(String, String)>[];

  /// What a merge does to the store, for the test to emulate on its mocks.
  void Function(String from, String to)? onMergeExercise;
  void Function(String from, String to)? onMergeFolder;

  @override
  Future<void> rekeyUser(String from, String to) async => rekeys.add((from, to));

  @override
  Future<void> owe(String userId) async => owed.add(userId);

  @override
  Future<bool> isOwed(String userId) async => owed.contains(userId);

  @override
  Future<Map<UpsyncResource, Map<String, UpsyncOutcome>>> ledger(String userId) async {
    return {
      for (final MapEntry(:key, :value) in (entries[userId] ?? {}).entries) key: Map.of(value),
    };
  }

  @override
  Future<void> record(String userId, UpsyncResource resource, String id, UpsyncOutcome outcome) async {
    entries.putIfAbsent(userId, () => {}).putIfAbsent(resource, () => {})[id] = outcome;
  }

  @override
  Future<void> settle(String userId) async {
    owed.remove(userId);
    onSettle?.call();
  }

  /// Runs as a settled run is written down.
  void Function()? onSettle;

  @override
  Future<void> mergeExercise(String userId, {required String from, required String to}) async {
    exerciseMerges.add((from, to));
    onMergeExercise?.call(from, to);
  }

  @override
  Future<void> mergeFolder(String userId, {required String from, required String to}) async {
    folderMerges.add((from, to));
    onMergeFolder?.call(from, to);
  }
}

/// A server that answers every create in order, remembers what it was sent,
/// and can be told to be unreachable from a given call on.
class _Server extends Fake implements UpsyncService {
  final calls = <(UpsyncResource, String)>[];

  /// Ids the account already had: answered `200`, under the same id.
  final existing = <String>{};

  /// Name merges: the id sent → the account's own id by that name.
  final merged = <String, String>{};

  /// Refusals, by id sent.
  final refused = <String, Object>{};

  /// Ids the server takes, and answers in a shape this build cannot read.
  final unreadable = <String>{};

  /// From this many calls on, the network is gone.
  int? deadAfter;

  void _reach(UpsyncResource resource, String id) {
    if (deadAfter case int n when calls.length >= n) throw const SocketException('offline');
    calls.add((resource, id));
    if (refused[id] case final Object refusal) throw refusal;
    if (unreadable.contains(id)) throw ArgumentError('Invalid value for GoalMetric: aMetricFromTheFuture');
  }

  /// The server keeps no movement (#343) and no muscles (#176) on a custom
  /// exercise.
  bool dropsTags = false;

  @override
  Future<Replayed<Exercise>> replayExercise(Exercise exercise) async {
    _reach(.exercise, exercise.id);
    final row = switch (dropsTags) {
      true => Exercise.fromJson({
        ...exercise.toMap()
          ..remove('movement')
          ..remove('muscles'),
      }),
      false => exercise,
    };
    return switch (merged[exercise.id]) {
      String theirs => (row: Exercise.fromJson({...row.toMap(), 'id': theirs}), created: false),
      null => (row: row, created: !existing.contains(exercise.id)),
    };
  }

  @override
  Future<void> replayUnitPreference(String exerciseId, MeasurementUnit unit) async => _reach(.unit, exerciseId);

  @override
  Future<Replayed<TemplateFolder>> replayFolder(TemplateFolder folder) async {
    _reach(.folder, folder.id!);
    return switch (merged[folder.id]) {
      String theirs => (row: folder.copyWith(id: theirs), created: false),
      null => (row: folder, created: !existing.contains(folder.id)),
    };
  }

  /// The program each template went up filed under.
  final filedUnder = <String, String?>{};

  @override
  Future<Replayed<Template>> replayTemplate(Template template) async {
    _reach(.template, template.id);
    filedUnder[template.id] = template.programId;
    return (row: template, created: !existing.contains(template.id));
  }

  @override
  Future<Replayed<Workout>> replayWorkout(Workout workout) async {
    _reach(.workout, workout.id);
    return (row: workout, created: !existing.contains(workout.id));
  }

  @override
  Future<Replayed<Goal>> replayGoal(Goal goal) async {
    _reach(.goal, goal.id!);
    return (row: goal, created: !existing.contains(goal.id));
  }

  /// What each program create carried as its sessions.
  final sessionsSent = <String, List<String>>{};

  @override
  Future<Replayed<Program>> replayProgram(Program program, {required Iterable<Template> sessions}) async {
    _reach(.program, program.id!);
    sessionsSent[program.id!] = [for (final session in sessions) session.id];
    return (row: program, created: !existing.contains(program.id));
  }

  @override
  Future<Replayed<ProgramAction>> replayProgramAction(ProgramAction action) async {
    _reach(.programAction, action.id!);
    return (row: action, created: !existing.contains(action.id));
  }

  @override
  Future<Replayed<ProgramBase>> replayProgramBase(ProgramBase base) async {
    _reach(.programBase, base.id!);
    return (row: base, created: !existing.contains(base.id));
  }

  @override
  Future<Replayed<TrainingSkip>> replaySkip(TrainingSkip skip) async {
    _reach(.skip, skip.id!);
    return (row: skip, created: !existing.contains(skip.id));
  }
}

/// Programs held in memory (#346): what the replay reads, and what it writes
/// back from the server.
class _Programs extends Fake implements LocalProgramService {
  final programs = <Program>[];
  final actions = <ProgramAction>[];
  final bases = <ProgramBase>[];
  final skips = <TrainingSkip>[];
  final stored = <String>[];

  @override
  Future<List<TrainingSkip>> getSkips(String userId) async => [...skips];

  @override
  Future<void> storeSkip(TrainingSkip skip, String userId) async => stored.add(skip.id!);

  @override
  Future<List<Program>> getPrograms(String userId) async => [...programs];

  @override
  Future<List<ProgramAction>> getProgramActions(String userId, {String? programId}) async => [...actions];

  @override
  Future<List<ProgramBase>> getProgramBases(String userId, {String? programId}) async => [...bases];

  @override
  Future<void> storeProgram(Program program, String userId) async => stored.add(program.id!);

  @override
  Future<void> storeProgramAction(ProgramAction action) async => stored.add(action.id!);

  @override
  Future<void> storeProgramBase(ProgramBase base) async => stored.add(base.id!);

  @override
  Future<void> deleteProgramBase(String baseId) async => bases.removeWhere((each) => each.id == baseId);
}

class SocketException implements Exception {
  final String message;

  const new(this.message);
}

void main() {
  const uid = 'acct-1';
  late NoteStore notes;
  late _Ledger ledger;
  late _Server server;
  late MockExerciseService exercises;
  late MockLocalTemplateFolderService folders;
  late MockTemplateService templates;
  late MockWorkoutService workouts;
  late MockLocalGoalService goals;
  late RemoteAccess access;
  late List<Object> errors;
  late int completions;
  late ReportedAnalytics reported;
  late Upsync sut;

  final bench = ex('Bench Press');
  final custom = Exercise(name: 'Cable Crossover, low', category: .machine, target: .chest, isMine: true);
  final unitOn = ex('Squat');

  Workout finished(String name) {
    final w = Workout(name: name);
    w.append(wEx(bench));
    w.finish(DateTime.timestamp());
    return w;
  }

  Goal goal(String id) {
    return Goal(
      id: id,
      metric: .topSetWeight,
      exerciseId: custom.id,
      stages: [GoalStage(id: '$id-s0', target: 100)],
    );
  }

  /// One of everything, all of it pending. The same rows on every read, as a
  /// store would answer — a merge is the one thing that changes what it holds,
  /// and the ledger fake mirrors that below.
  void seedStore({List<Workout>? pending}) {
    final history = pending ?? [finished('Monday'), finished('Tuesday')];
    when(exercises.getExercises(userId: uid)).thenAnswer((_) async => (null, [bench, custom]));
    when(exercises.getExerciseUnits(uid)).thenAnswer((_) async => {unitOn.id: MeasurementUnit.imperial});
    when(folders.getFolders(uid)).thenAnswer((_) async => [fldr(id: 'f1', name: 'Push')]);
    when(templates.getTemplates(uid)).thenAnswer(
      (_) async => [
        tmpl(id: 't1', name: 'Push day', exercises: [wEx(custom)]),
        // the draft an editor never finished: not a template the user has
        tmpl(id: 'draft'),
      ],
    );
    when(workouts.getWorkoutHistory(uid)).thenAnswer((_) async => history);
    when(goals.unsyncedGoals(uid)).thenAnswer((_) async => [goal('g1')]);

    // after a merge the store holds the server's row and not the one it merged
    ledger.onMergeExercise = (from, to) {
      final theirs = Exercise.fromJson({...custom.toMap(), 'id': to});
      when(exercises.getExercises(userId: uid)).thenAnswer((_) async => (null, [bench, theirs]));
    };
    ledger.onMergeFolder = (from, to) {
      when(folders.getFolders(uid)).thenAnswer((_) async => [fldr(id: to, name: 'push')]);
    };
  }

  setUp(() {
    notes = NoteStore();
    ledger = _Ledger();
    server = _Server();
    exercises = MockExerciseService();
    folders = MockLocalTemplateFolderService();
    templates = MockTemplateService();
    workouts = MockWorkoutService();
    goals = MockLocalGoalService();
    access = testAccess();
    errors = [];
    completions = 0;
    reported = ReportedAnalytics();
    sut = Upsync(
      local: ledger,
      notes: notes,
      remote: server,
      exercises: exercises,
      folders: folders,
      templates: templates,
      workouts: workouts,
      goals: goals,
      access: access,
      analytics: Analytics(service: reported),
      onError: (error, {stacktrace}) => errors.add(error),
      onComplete: () => completions++,
    );
    when(exercises.storeExercises(any, userId: anyNamed('userId'))).thenAnswer((_) async {});
    when(folders.storeFolder(any, any)).thenAnswer((_) async {});
    when(templates.storeTemplates(any, userId: anyNamed('userId'))).thenAnswer((_) async {});
    when(templates.deleteTemplate(any)).thenAnswer((_) async {});
    when(workouts.storeWorkoutHistory(any, any)).thenAnswer((_) async {});
    when(goals.reconcileGoalId(any, any, any)).thenAnswer((_) async {});
  });

  test('pins replay after exercise merges and resume after failure', () async {
    seedStore();
    notes.values[custom.id] = 'Pause';
    server.merged[custom.id] = 'merged-exercise';
    ledger.onMergeExercise = (from, to) {
      notes.values[to] = notes.values.remove(from)!;
      final theirs = Exercise.fromJson({...custom.toMap(), 'id': to});
      when(exercises.getExercises(userId: uid)).thenAnswer((_) async => (null, [bench, theirs]));
    };
    notes.fails = true;
    await sut.claim(from: uid, to: uid);
    await sut.run(uid);
    expect(sut.status, UpsyncStatus.failed);
    expect(ledger.owed, contains(uid));
    notes.fails = false;
    await sut.retry();
    expect(notes.sent, [('merged-exercise', 'Pause')]);
    expect(ledger.entries[uid]![UpsyncResource.note], {'merged-exercise': UpsyncOutcome.created});
    expect(sut.status, UpsyncStatus.done);
    await sut.claim(from: uid, to: uid);
    await sut.run(uid);
    expect(notes.sent, hasLength(1));
  });

  group('claim', () {
    test('the leg opening is said once, and a sign-out never is (#734)', () async {
      var opened = 0;
      sut.opened.addListener(() => opened++);
      await sut.claim(from: uid, to: uid);
      await sut.run(uid);
      expect(opened, 1);
      await sut.run(uid);
      expect(opened, 1, reason: 'it was open already');

      sut.onSignOut();
      expect(opened, 1);

      // signed out as the run is settled: nothing opens for the account leaving
      await sut.claim(from: uid, to: uid);
      ledger.onSettle = sut.onSignOut;
      await sut.run(uid);
      expect(opened, 1);
    });

    test('link: the uid stays, nothing moves, the replay is owed and the leg held', () async {
      await sut.claim(from: uid, to: uid);

      expect(ledger.rekeys, isEmpty);
      expect(ledger.owed, {uid});
      expect(access.replaying, isTrue);
      expect(access.allowed, isFalse);
    });

    test('existing account: the rows move onto the new uid before it is owed', () async {
      await sut.claim(from: 'anon-1', to: uid);

      expect(ledger.rekeys, [('anon-1', uid)]);
      expect(ledger.owed, {uid});
      expect(access.replaying, isTrue);
    });
  });

  group('restore', () {
    test('a launch under a uid still owed holds the leg; one that is not opens it', () async {
      ledger.owed.add(uid);
      expect(await sut.restore(uid), isTrue);
      expect(access.replaying, isTrue);

      expect(await sut.restore('other'), isFalse);
      expect(access.replaying, isFalse);
    });
  });

  group('run', () {
    test('replays every pending row exactly once, in the contract\'s order, then opens the leg', () async {
      seedStore();
      await sut.claim(from: uid, to: uid);
      expect(access.allowed, isFalse);

      await sut.run(uid);

      expect(server.calls.map((each) => each.$1), [
        UpsyncResource.exercise,
        UpsyncResource.unit,
        UpsyncResource.folder,
        UpsyncResource.template,
        UpsyncResource.workout,
        UpsyncResource.workout,
        UpsyncResource.goal,
      ]);
      // the library row is the CDN's, the draft is nobody's
      expect(server.calls.map((each) => each.$2), isNot(contains(bench.id)));
      expect(server.calls.map((each) => each.$2), isNot(contains('draft')));
      expect(server.calls.toSet(), hasLength(server.calls.length), reason: 'no row twice');

      expect(sut.status, UpsyncStatus.done);
      expect(sut.report, (uploaded: 7, existing: 0, skipped: 0));
      expect(sut.done, 7);
      expect(sut.total, 7);
      expect(access.replaying, isFalse);
      expect(access.allowed, isTrue);
      expect(ledger.owed, isEmpty, reason: 'settled');
      expect(completions, 1);
      expect(errors, isEmpty);

      // One line per run, carrying what the account's first day actually
      // cost: the leg was shut for all of it.
      expect(reported.names.where((each) => each == 'upsync_replay_finished'), hasLength(1));
      final replay = reported.parametersOf('upsync_replay_finished');
      expect(replay['rows'], 7);
      expect(replay['uploaded'], 7);
      expect(replay['ok'], 'true');
      expect(replay['duration_ms'], isA<int>());
    });

    test('each confirmed row is written back as the server\'s copy', () async {
      seedStore();
      await sut.claim(from: uid, to: uid);

      await sut.run(uid);

      final stored = verify(exercises.storeExercises(captureAny, userId: uid)).captured.single as Iterable<Exercise>;
      expect(stored.single.id, custom.id);
      expect(stored.single.isMine, isTrue);
      verify(folders.storeFolder(any, uid)).called(1);
      verify(templates.storeTemplates(any, userId: uid)).called(1);
      verifyNever(templates.deleteTemplate(any));
      verify(workouts.storeWorkoutHistory(any, uid)).called(2);
      verify(goals.reconcileGoalId('g1', any, uid)).called(1);
    });

    test("a custom's movement pattern stays when the server's copy has none (#343)", () async {
      seedStore();
      final patterned = Exercise.fromJson({
        ...custom.toMap(),
        'movement': {
          'groups': ['chest_fly'],
        },
      });
      when(exercises.getExercises(userId: uid)).thenAnswer((_) async => (null, [bench, patterned]));
      server.dropsTags = true;
      await sut.claim(from: uid, to: uid);

      await sut.run(uid);

      final stored = verify(exercises.storeExercises(captureAny, userId: uid)).captured.single as Iterable<Exercise>;
      expect(stored.single.movement.groups, ['chest_fly']);
    });

    test("a custom's muscles stay when the server's copy has none (#176)", () async {
      seedStore();
      final tagged = Exercise.fromJson({
        ...custom.toMap(),
        'muscles': {
          'primary': {
            'groups': ['chest'],
          },
        },
      });
      when(exercises.getExercises(userId: uid)).thenAnswer((_) async => (null, [bench, tagged]));
      server.dropsTags = true;
      await sut.claim(from: uid, to: uid);

      await sut.run(uid);

      final stored = verify(exercises.storeExercises(captureAny, userId: uid)).captured.single as Iterable<Exercise>;
      expect(stored.single.muscles.primary.groups, ['chest']);
    });

    test('into an account with history: 200s are counted as already there', () async {
      seedStore();
      server.existing.addAll(['t1', 'g1']);
      await sut.claim(from: 'anon-1', to: uid);

      await sut.run(uid);

      expect(sut.report, (uploaded: 5, existing: 2, skipped: 0));
    });

    test('a name-merged custom is rewritten before anything downstream is sent', () async {
      seedStore();
      server.merged[custom.id] = 'theirs';
      await sut.claim(from: 'anon-1', to: uid);

      await sut.run(uid);

      expect(ledger.exerciseMerges, [(custom.id, 'theirs')]);
      final stored = verify(exercises.storeExercises(captureAny, userId: uid)).captured.single as Iterable<Exercise>;
      expect(stored.single.id, 'theirs');
      // the merge landed before the first downstream call went out
      final mergeAt = server.calls.indexWhere((each) => each.$1 == UpsyncResource.exercise);
      final firstDownstream = server.calls.indexWhere((each) => each.$1 == UpsyncResource.template);
      expect(mergeAt, lessThan(firstDownstream));
      expect(sut.report.existing, 1);
    });

    test('a merge moves the ids the steps behind it have not read yet', () async {
      // the store's unit preference is on the custom that merges, and the real
      // `mergeExercise` moves it: `UPDATE OR REPLACE exercise_details SET
      // exercise_id = ?`. Plan the run up front and the units step still holds
      // the id the merge just deleted.
      seedStore();
      when(exercises.getExerciseUnits(uid)).thenAnswer((_) async => {custom.id: MeasurementUnit.imperial});
      server.merged[custom.id] = 'theirs';
      ledger.onMergeExercise = (from, to) {
        final theirs = Exercise.fromJson({...custom.toMap(), 'id': to});
        when(exercises.getExercises(userId: uid)).thenAnswer((_) async => (null, [bench, theirs]));
        when(exercises.getExerciseUnits(uid)).thenAnswer((_) async => {to: MeasurementUnit.imperial});
      };
      await sut.claim(from: 'anon-1', to: uid);

      await sut.run(uid);

      final units = server.calls.where((each) => each.$1 == UpsyncResource.unit).map((each) => each.$2);
      expect(units, ['theirs']);
      // heart-of-yours#113 stress run: the pre-merge id reached the server,
      // which answered 500 on a foreign key, and the backup stopped at row 26
      // of 358 with 332 rows never attempted
      expect(units, isNot(contains(custom.id)));
      expect(sut.status, UpsyncStatus.done);
    });

    test('a name-merged folder refiles its templates', () async {
      seedStore();
      server.merged['f1'] = 'their-folder';
      await sut.claim(from: 'anon-1', to: uid);

      await sut.run(uid);

      expect(ledger.folderMerges, [('f1', 'their-folder')]);
    });

    test('a template the server re-minted has its old row dropped before the copy is stored', () async {
      seedStore();
      // a pre-cutover timestamp id is left off the wire and the server mints
      sut = Upsync(
        local: ledger,
        notes: notes,
        remote: _RemintingServer(),
        exercises: exercises,
        folders: folders,
        templates: templates,
        workouts: workouts,
        goals: goals,
        access: access,
      );
      await sut.claim(from: uid, to: uid);
      // once the old row is dropped the store answers with the server's copy
      when(templates.deleteTemplate('t1')).thenAnswer((_) async {
        when(templates.getTemplates(uid)).thenAnswer(
          (_) async => [
            Template.fromJson({...tmpl(id: 't1', name: 'Push day').toMap(), 'id': 'server-t1'}),
          ],
        );
      });

      await sut.run(uid);

      verify(templates.deleteTemplate('t1')).called(1);
      final stored = verify(templates.storeTemplates(captureAny, userId: uid)).captured.single as Iterable<Template>;
      expect(stored.single.id, 'server-t1');
      expect(sut.status, UpsyncStatus.done);
      expect(ledger.owed, isEmpty, reason: 'settled');
      expect(
        ledger.entries[uid]?[UpsyncResource.template],
        contains('server-t1'),
        reason: 'the ledger outlives the debt, under the id the row ended up with',
      );
    });

    test('an unreachable server stops the run where it is, retryable, with the leg still held', () async {
      seedStore();
      server.deadAfter = 4;
      await sut.claim(from: uid, to: uid);

      await sut.run(uid);

      expect(sut.status, UpsyncStatus.failed);
      expect(sut.done, 4);
      expect(sut.total, 7);
      expect(access.allowed, isFalse);
      expect(ledger.owed, {uid});
      expect(errors, hasLength(1));
      expect(completions, 0);

      // Reported at this exit too, and the exit that matters most: the leg
      // stays shut on a failure, so these are the accounts still waiting.
      final replay = reported.parametersOf('upsync_replay_finished');
      expect(replay['ok'], 'false');
      expect(replay['rows'], 4);
    });

    test('a resumed run picks up after the last confirmed row and posts nothing twice', () async {
      seedStore();
      server.deadAfter = 5;
      await sut.claim(from: uid, to: uid);
      await sut.run(uid);
      expect(sut.status, UpsyncStatus.failed);

      server.deadAfter = null;
      await sut.retry();

      expect(sut.status, UpsyncStatus.done);
      expect(server.calls.toSet(), hasLength(7), reason: 'seven distinct rows across both attempts');
      expect(server.calls, hasLength(7), reason: 'and seven calls: nothing was posted twice');
      expect(sut.report, (uploaded: 7, existing: 0, skipped: 0));
      expect(sut.done, 7);
      expect(access.allowed, isTrue);
    });

    test('a fresh notifier resumes from the ledger — an interrupted launch', () async {
      seedStore();
      server.deadAfter = 3;
      await sut.claim(from: uid, to: uid);
      await sut.run(uid);

      // the app relaunches: new notifier, same store
      server.deadAfter = null;
      final relaunched = Upsync(
        local: ledger,
        notes: notes,
        remote: server,
        exercises: exercises,
        folders: folders,
        templates: templates,
        workouts: workouts,
        goals: goals,
        access: access,
      );
      expect(await relaunched.restore(uid), isTrue);
      await relaunched.run(uid);

      expect(relaunched.status, UpsyncStatus.done);
      expect(server.calls, hasLength(7), reason: 'seven rows across both attempts, none of them twice');
      expect(
        relaunched.report,
        (uploaded: 4, existing: 0, skipped: 0),
        reason:
            'a new notifier reports the attempt it made; the ledger says what the '
            'server holds, not what this backup did, so it cannot supply the first three',
      );
    });

    test('a second login does not offer the server the rows it downloaded', () async {
      // The ledger only ever recorded what this device *replayed*. Everything
      // the account's own pull brings down afterwards — customs, unit
      // preferences, folders, templates — looked identical to rows authored
      // offline, so the next login posted all of them back and the server
      // answered 200 to every one: "3 uploaded, 23 already there".
      seedStore();
      await sut.claim(from: uid, to: uid);
      await sut.run(uid);
      final afterFirstLogin = server.calls.length;

      // the pull lands: rows this device did not author and never replayed
      final theirs = Exercise.fromJson({
        'id': 'theirs',
        'name': 'Theirs',
        'category': 'Barbell',
        'target': 'Chest',
        'own': 1,
      });
      when(exercises.getExercises(userId: uid)).thenAnswer((_) async => (null, [bench, custom, theirs]));
      when(exercises.getExerciseUnits(uid)).thenAnswer(
        (_) async => {unitOn.id: MeasurementUnit.imperial, 'theirs': MeasurementUnit.metric},
      );
      await sut.adopt(uid);

      sut.onSignOut();
      await sut.claim(from: 'anon-2', to: uid);
      await sut.run(uid);

      expect(server.calls, hasLength(afterFirstLogin), reason: 'nothing was posted a second time');
      expect(sut.report, (uploaded: 0, existing: 0, skipped: 0));
      expect(sut.status, UpsyncStatus.idle, reason: 'and so there is no line to show');
    });

    test('adopt stands down in an anonymous session, so sign-in still replays its rows', () async {
      // An anonymous launch reaches adopt like any other. Everything in its
      // store is the user's own — written offline or imported from a file
      // (#329) — and marking it already-there skips it at sign-in.
      seedStore();
      access.account = false;
      await sut.adopt(uid);
      expect(ledger.entries, isEmpty, reason: 'nothing marked as already there');

      access.account = true;
      await sut.claim(from: uid, to: uid);
      await sut.run(uid);

      expect(sut.report.uploaded, greaterThan(0), reason: 'the anonymous store still went up');
    });

    test('adopt stands down while a replay is still owed', () async {
      // Otherwise it would mark the user's own unsent rows as already-there.
      seedStore();
      await sut.claim(from: uid, to: uid);
      await sut.adopt(uid);
      await sut.run(uid);

      expect(sut.report.uploaded, greaterThan(0), reason: 'the local store still went up');
    });

    test('signing out and back in replays nothing and says nothing', () async {
      seedStore();
      await sut.claim(from: uid, to: uid);
      await sut.run(uid);
      expect(sut.status, UpsyncStatus.done);
      final first = server.calls.length;

      // the sign-out, then the sign-in behind it: a fresh anonymous session
      // becoming the same account, which owes a replay the same way
      sut.onSignOut();
      await sut.claim(from: 'anon-2', to: uid);
      await sut.run(uid);

      expect(
        server.calls,
        hasLength(first),
        reason:
            'exercises, unit preferences, folders and templates carry no synced flag of '
            'their own: with the ledger cleared on settle, every login re-posted all of them',
      );
      expect(sut.report, (uploaded: 0, existing: 0, skipped: 0));
      expect(sut.done, 0);
      expect(
        sut.status,
        UpsyncStatus.idle,
        reason:
            'nothing was backed up, so there is no line to show — the "3 uploaded, 23 '
            'already there" that greeted every sign-in (heart-of-yours)',
      );
      expect(ledger.owed, isEmpty, reason: 'settled');
      expect(access.allowed, isTrue, reason: 'the leg opens even when there was nothing to do');
      expect(completions, 2, reason: 'the pull still runs: the leg was held for the length of the run');
    });

    test('a refusal is skipped and reported, and the run goes on', () async {
      seedStore();
      server.refused['g1'] = refusedAs({'error': 'bad request', 'code': 'goal_limit'});
      await sut.claim(from: uid, to: uid);

      await sut.run(uid);

      expect(sut.status, UpsyncStatus.done);
      expect(sut.report, (uploaded: 6, existing: 0, skipped: 1));
      expect(errors, hasLength(1));
      verifyNever(goals.reconcileGoalId(any, any, any));
    });

    test('a reply this build cannot read is skipped, and the run goes on', () async {
      // the server took the row and answered in a shape from the future:
      // asking again gets the same answer, so it must not hold the run, or
      // the remote leg behind it, forever
      seedStore();
      server.unreadable.add('g1');
      await sut.claim(from: uid, to: uid);

      await sut.run(uid);

      expect(sut.status, UpsyncStatus.done);
      expect(sut.report, (uploaded: 6, existing: 0, skipped: 1));
      expect(access.allowed, isTrue, reason: 'the remote leg opens');
    });

    test('a 2xx that names no row is left to the passes behind the run, which goes on (#917)', () async {
      // heart_api's UnplacedAnswer: an empty body, `{}`, a proxy's page.
      // The row stays owed, for the passes once the remote leg opens
      final unplaced = _Unplaced();
      final access = RemoteAccess(
        failures: testFailures,
        owedAnswers: testOwedAnswers,
        unplaced: (error) => error is _Unplaced,
      );
      final sut = Upsync(
        local: ledger,
        notes: notes,
        remote: server,
        exercises: exercises,
        folders: folders,
        templates: templates,
        workouts: workouts,
        goals: goals,
        access: access,
        onError: (error, {stacktrace}) => errors.add(error),
      );
      seedStore();
      server.refused['g1'] = unplaced;
      await sut.claim(from: uid, to: uid);

      await sut.run(uid);

      expect(sut.status, UpsyncStatus.done);
      expect(access.allowed, isTrue, reason: 'the remote leg opens');
    });

    test('a 2xx this build cannot read at all is skipped too, not met again every run', () async {
      // heart_api's UnreadableAnswer is a FormatException: the server took
      // the row, and the next pull brings it to a build that can read it
      seedStore();
      server.refused['g1'] = const FormatException('an answer this build cannot read');
      await sut.claim(from: uid, to: uid);

      await sut.run(uid);
      await sut.run(uid);

      expect(sut.status, UpsyncStatus.done);
      expect(server.calls.where((each) => each.$2 == 'g1'), hasLength(1));
    });

    test("the server's throttle stops the run to go again, and is never recorded as final", () async {
      seedStore();
      server.refused['g1'] = refusedAs({'code': 'rate_limited', 'retryAfter': 30}, status: 429);
      await sut.claim(from: uid, to: uid);

      await sut.run(uid);
      expect(sut.status, UpsyncStatus.failed);
      expect(sut.reachedServer, isTrue);

      server.refused.remove('g1');
      await sut.run(uid);
      expect(sut.status, UpsyncStatus.done);
      expect(server.calls.where((each) => each.$2 == 'g1'), hasLength(2));
    });

    test('an id that belongs to someone else is skipped and never retried', () async {
      final monday = finished('Monday');
      seedStore(pending: [monday, finished('Tuesday')]);
      server.refused[monday.id] = refusedAs({'error': 'forbidden', 'code': 'id_taken'}, status: 403);
      await sut.claim(from: uid, to: uid);

      // stopped by a dead network right after, so the second run is a resume
      server.deadAfter = 6;
      await sut.run(uid);
      expect(sut.status, UpsyncStatus.failed);
      server.deadAfter = null;
      await sut.run(uid);

      expect(server.calls.where((each) => each.$2 == monday.id), hasLength(1));
      expect(sut.status, UpsyncStatus.done);
      expect(sut.report, (uploaded: 6, existing: 0, skipped: 1));
    });

    test('a reference the account does not have skips one row, not the backup', () async {
      // heart-api 593ea80 maps a Postgres foreign-key violation onto a code.
      // Before it the same case arrived as a 500, which reads as an outage:
      // the run stopped where it stood and everything behind it went untried.
      seedStore();
      server.refused[unitOn.id] = refusedAs({
        'error': 'not found',
        'code': 'unknown_exercise',
        'message': 'Exercise #${unitOn.id} not found',
      }, status: 404);
      await sut.claim(from: 'anon-1', to: uid);

      await sut.run(uid);

      expect(sut.status, UpsyncStatus.done);
      expect(sut.report.skipped, 1);
      // the rows behind the refused one all went out
      expect(server.calls.map((each) => each.$1), contains(UpsyncResource.workout));
      expect(server.calls.map((each) => each.$1), contains(UpsyncResource.goal));
    });

    test('a dead network and a server that said no are told apart', () async {
      // the row has two lines for the failed state, and picking the wrong one
      // sends the user after a connection that is working
      seedStore();
      server.deadAfter = 3;
      await sut.claim(from: 'anon-1', to: uid);

      await sut.run(uid);

      expect(sut.status, UpsyncStatus.failed);
      expect(sut.reachedServer, isFalse, reason: 'a SocketException is not the server speaking');
    });

    test('an unrecognised server error is not a connection problem', () async {
      seedStore();
      // a 500: not a refusal the replay knows, so the run stops, to go again
      // later — but it stops having been answered. The 500 that stopped a
      // 358-row backup read like this.
      server.refused[unitOn.id] = const ServerFailed();
      await sut.claim(from: 'anon-1', to: uid);

      await sut.run(uid);

      expect(sut.status, UpsyncStatus.failed);
      expect(sut.reachedServer, isTrue);
    });

    test('a row written during the run is picked up by the next pass', () async {
      final monday = finished('Monday');
      final wednesday = finished('Wednesday');
      seedStore(pending: [monday]);
      var reads = 0;
      when(workouts.getWorkoutHistory(uid)).thenAnswer((_) async {
        reads++;
        return switch (reads) {
          1 => [monday],
          _ => [monday, wednesday],
        };
      });
      await sut.claim(from: uid, to: uid);

      await sut.run(uid);

      expect(server.calls.where((each) => each.$1 == UpsyncResource.workout).map((each) => each.$2), [
        monday.id,
        wednesday.id,
      ]);
      // six rows in the store at the start, and the one written under way
      expect(sut.report.uploaded, 7);
    });

    test('nothing owed: a no-op that opens the leg', () async {
      access.replaying = true;

      await sut.run(uid);

      expect(sut.status, UpsyncStatus.idle);
      expect(access.replaying, isFalse);
      expect(server.calls, isEmpty);
      expect(completions, 0);
    });

    test('concurrent callers share one run', () async {
      seedStore();
      await sut.claim(from: uid, to: uid);

      await Future.wait([sut.run(uid), sut.run(uid)]);

      expect(server.calls, hasLength(7));
    });

    test('signing out mid-run abandons it and confirms nothing more', () async {
      seedStore();
      await sut.claim(from: uid, to: uid);
      final gate = Completer<void>();
      when(workouts.storeWorkoutHistory(any, any)).thenAnswer((_) => gate.future);

      final run = sut.run(uid);
      await Future<void>.delayed(Duration.zero);
      while (server.calls.length < 5) {
        await Future<void>.delayed(Duration.zero);
      }
      sut.onSignOut();
      gate.complete();
      await run;

      expect(sut.status, UpsyncStatus.idle);
      expect(server.calls, hasLength(5));
      expect(ledger.owed, {uid}, reason: 'still owed to that account for next time');
      expect(completions, 0);
    });

    test('dismiss puts the line away, and only a finished or failed one', () async {
      seedStore();
      await sut.claim(from: uid, to: uid);
      var notified = 0;
      sut.addListener(() => notified++);
      sut.dismiss();
      expect(notified, 0);

      await sut.run(uid);
      expect(sut.status, UpsyncStatus.done);
      sut.dismiss();
      expect(sut.status, UpsyncStatus.idle);
    });
  });

  group('programs (#346)', () {
    late _Programs programs;
    final at = DateTime.utc(2026, 10, 14);

    setUp(() {
      programs = _Programs();
      sut = Upsync(
        local: ledger,
        notes: notes,
        remote: server,
        exercises: exercises,
        folders: folders,
        templates: templates,
        workouts: workouts,
        goals: goals,
        programs: programs,
        access: access,
        onError: (error, {stacktrace}) => errors.add(error),
        onComplete: () => completions++,
      );
      seedStore();
      final session = Template.fromJson({
        ...tmpl(id: 's1', name: 'Day A', exercises: [wEx(custom)]).toMap(),
        'programId': 'p1',
      });
      when(templates.getTemplates(uid)).thenAnswer(
        (_) async => [
          tmpl(id: 't1', name: 'Push day', exercises: [wEx(custom)]),
          session,
        ],
      );
      programs
        ..programs.add(Program(id: 'p1', name: 'Upper / Lower', sessions: const ['s1'], createdAt: at))
        ..actions.add(ProgramAction(id: 'a1', programId: 'p1', kind: .pause, at: at))
        ..bases.add(ProgramBase(id: 'b1', programId: 'p1', exerciseId: custom.id, value: 40, at: at))
        ..skips.add(TrainingSkip(id: 'k1', at: at, templateId: 's1', programId: 'p1'));
    });

    test('a program goes with its sessions before the templates; its history and skips after the workouts', () async {
      await sut.claim(from: uid, to: uid);
      await sut.run(uid);

      expect(server.calls.map((each) => each.$1), [
        UpsyncResource.exercise,
        UpsyncResource.unit,
        UpsyncResource.folder,
        UpsyncResource.program,
        UpsyncResource.template,
        UpsyncResource.workout,
        UpsyncResource.workout,
        UpsyncResource.programAction,
        UpsyncResource.programBase,
        UpsyncResource.skip,
        UpsyncResource.goal,
      ]);
      expect(server.sessionsSent, {
        'p1': ['s1'],
      });
      // the session went with its program, and is not posted twice
      expect(server.calls.where((each) => each.$1 == UpsyncResource.template).map((each) => each.$2), ['t1']);
      expect(ledger.entries[uid]![UpsyncResource.template], containsPair('s1', UpsyncOutcome.created));
      expect(programs.stored, ['p1', 'a1', 'b1', 'k1']);
      expect(errors, isEmpty);
    });

    for (final code in ['program_limit', 'invalid_phase', 'invalid_plan']) {
      test('a program the server refuses ($code) is skipped, and its sessions go up as plain templates', () async {
        server.refused['p1'] = refusedAs({'code': code});

        await sut.claim(from: uid, to: uid);
        await sut.run(uid);

        expect(sut.status, UpsyncStatus.done);
        expect(ledger.entries[uid]![UpsyncResource.program], {'p1': UpsyncOutcome.skipped});
        expect(ledger.entries[uid]![UpsyncResource.template], containsPair('s1', UpsyncOutcome.created));
        expect(server.filedUnder, containsPair('s1', null));
      });
    }

    test('what the account pull brought down is written off, not offered back', () async {
      access.account = true;

      await sut.adopt(uid);

      final entries = ledger.entries[uid]!;
      expect(entries[UpsyncResource.program], {'p1': UpsyncOutcome.existing});
      expect(entries[UpsyncResource.programAction], {'a1': UpsyncOutcome.existing});
      expect(entries[UpsyncResource.programBase], {'b1': UpsyncOutcome.existing});
    });
  });
}

/// A server that mints its own id for the one template it is sent — what a
/// pre-cutover timestamp id gets.
class _RemintingServer extends _Server {
  @override
  Future<Replayed<Template>> replayTemplate(Template template) async {
    _reach(.template, template.id);
    final row = Template.fromJson({...template.toMap(), 'id': 'server-t1'});
    return (row: row, created: true);
  }
}

/// A 2xx to a write naming no row, as heart_api's UnplacedAnswer is.
class _Unplaced extends ServerFailed {
  new() : super(200);
}

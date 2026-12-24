import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

import 'test_utils.dart';

/// One copy on the server, with revisions as the server keeps them.
class _Server implements ClientProgramService {
  var programRevision = 0;

  /// The client's days and rules on the copy, as the server reads them.
  var days = <int>[];
  var rules = <String, dynamic>{};
  final programWrites = <Program>[];
  final sessionRevisions = <String, int>{'s1': 0};
  final sessions = <String, Template>{};
  final changes = <ProgramChange>[];
  final writes = <(String, int)>[];
  final reverted = <String>[];
  Object? refuse;

  var managed = true;

  /// What the client's device plans from (heart-api#439), and the sessions'
  /// exercises: none unless a test gives them.
  Map<String, Object> planning = {};
  List<Object> exercises = [];
  var failRead = false;

  @override
  Future<List<Program>> getClientPrograms(String studentId) async {
    return [if (managed) Program(id: 'p1', name: 'Strength block', perWeek: 2, weeks: 4)];
  }

  @override
  Future<CoachProgramView> getClientProgram(String studentId, String programId) async {
    if (failRead) throw const ServerFailed();
    return CoachProgramView.fromJson({
      'program': {
        'id': programId,
        'name': 'Strength block',
        'perWeek': 2,
        'weeks': 4,
        'sessions': sessionRevisions.keys.toList(),
        'revision': programRevision,
        'sessionRevisions': sessionRevisions,
        if (days.isNotEmpty) 'days': days,
        'rules': rules,
      },
      'sessions': [
        for (final id in sessionRevisions.keys)
          {'id': id, 'name': 'Day A', 'order': 0, 'programId': programId, 'exercises': exercises},
      ],
      'position': {'week': 1},
      ...planning,
    });
  }

  @override
  Future<List<ProgramChange>> getClientProgramChanges(String studentId, String programId, {String? since}) async {
    return changes;
  }

  @override
  Future<void> editClientSession(
    String studentId,
    String programId,
    Template session, {
    required int baseRevision,
    required String changeId,
  }) async {
    if (refuse case final refusal?) throw refusal;
    writes.add((session.id, baseRevision));
    // a session the copy doesn't hold yet is new, and starts from nothing
    if (baseRevision != (sessionRevisions[session.id] ?? 0)) {
      throw refusedAs({'code': 'program_changed', 'revision': sessionRevisions[session.id]});
    }
    // kept only once taken: a refused write leaves nothing on the server
    sessions[session.id] = session;
    sessionRevisions[session.id] = baseRevision + 1;
  }

  @override
  Future<Program> editClientProgram(
    String studentId,
    Program program, {
    required int baseRevision,
    required String changeId,
  }) async {
    if (baseRevision != programRevision) throw refusedAs({'code': 'program_changed', 'revision': programRevision});
    programRevision++;
    programWrites.add(program);
    return program;
  }

  @override
  Future<void> deleteClientSession(String studentId, String programId, String sessionId) async {
    sessionRevisions.remove(sessionId);
  }

  @override
  Future<void> revertClientChange(String studentId, String programId, String changeId) async {
    reverted.add(changeId);
  }
}

void main() {
  late _Server server;
  late ClientPrograms programs;

  setUp(() {
    server = _Server();
    programs = ClientPrograms(service: server);
  });

  test('opens a copy with its history, newest first', () async {
    server.changes.addAll([
      ProgramChange(id: 'c1', programId: 'p1', kind: 'edit', revision: 1, at: DateTime.utc(2026, 11, 1)),
      ProgramChange(id: 'c2', programId: 'p1', kind: 'edit', revision: 2, at: DateTime.utc(2026, 11, 2)),
    ]);

    await programs.open('sam', 'p1');

    expect(programs.status('p1'), CoachingStatus.loaded);
    expect(programs.view('p1')?.sessions.single.id, 's1');
    expect(programs.changes('p1').map((each) => each.id), ['c2', 'c1']);
  });

  test("a session saved from the revision read lands, and the next starts from the server's", () async {
    await programs.open('sam', 'p1');
    programs.editSession('sam', 'p1', session: programs.view('p1')!.sessions.single);
    await programs.saveEditable();

    expect(server.writes, [('s1', 0)]);
    expect(programs.conflict('p1'), isNull);
    expect(programs.view('p1')?.program.sessionRevisions['s1'], 1);
  });

  test('a save the client beat to it is kept, and Keep mine sends it again from theirs', () async {
    await programs.open('sam', 'p1');
    programs.editSession('sam', 'p1', session: programs.view('p1')!.sessions.single);
    server.sessionRevisions['s1'] = 3; // the client edited Day A meanwhile
    await programs.saveEditable();

    final conflict = programs.conflict('p1');
    expect(conflict?.session?.id, 's1');
    expect(conflict?.unsent, isFalse);

    await programs.keepMine('sam', 'p1');
    expect(server.writes.last, ('s1', 3));
    expect(programs.conflict('p1'), isNull);
  });

  test("Keep theirs lets the coach's version go", () async {
    await programs.open('sam', 'p1');
    programs.editSession('sam', 'p1', session: programs.view('p1')!.sessions.single);
    server.sessionRevisions['s1'] = 3;
    await programs.saveEditable();

    programs.dropMine('p1');

    expect(programs.conflict('p1'), isNull);
    expect(server.writes, hasLength(1));
  });

  test('a save that never arrived is kept as unsent', () async {
    await programs.open('sam', 'p1');
    programs.editSession('sam', 'p1', session: programs.view('p1')!.sessions.single);
    server.refuse = Exception('offline');
    await programs.saveEditable();

    expect(programs.conflict('p1')?.unsent, isTrue);
  });

  group('a session started from a template', () {
    late Template push;

    setUp(() {
      final bench = wEx(ex('Bench Press'), sets: 2)
        ..note = 'pause at the chest'
        ..rest = 120;
      bench.first
        ..setMeasurements(weight: 60, reps: 8)
        ..setType = .warmup;
      push = tmpl(id: 'push', order: 4, name: 'Push', exercises: [bench, wEx(ex('Dip'))], folder: fldr());
    });

    test('is a copy under fresh ids, last in the program, and nothing is sent until it is saved', () async {
      await programs.open('sam', 'p1');

      programs.startSessionFrom('sam', 'p1', push);

      final draft = programs.editable!;
      expect(server.writes, isEmpty);
      expect(programs.view('p1')!.sessions.map((each) => each.id), ['s1']);
      expect(draft.name, 'Push');
      expect(draft.order, 1, reason: 'after the one session the copy holds');
      expect((draft.folder, draft.programId), (null, null));
      expect(draft.map((each) => each.exercise.id), ['id-bench-press', 'id-dip']);
      expect(draft.map((each) => each.length), [2, 1]);
      expect((draft.first.note, draft.first.rest), ('pause at the chest', 120));
      final ExerciseSet(:weight, :reps, :setType) = draft.first.first;
      expect((weight, reps, setType), (60.0, 8, SetType.warmup));
      final ids = {
        draft.id,
        for (final each in draft) ...[each.id, ...each.map((set) => set.id)],
      };
      final theirs = {
        push.id,
        for (final each in push) ...[each.id, ...each.map((set) => set.id)],
      };
      expect(ids.intersection(theirs), isEmpty);

      await programs.saveEditable();

      expect(server.writes, [(draft.id, 0)]);
      expect(server.sessions[draft.id]?.map((each) => each.exercise.id), ['id-bench-press', 'id-dip']);
      expect(programs.view('p1')!.sessions.map((each) => each.id), ['s1', draft.id]);
      expect(programs.editable, isNull);
    });

    test('left unsaved, changes neither the program nor the template', () async {
      await programs.open('sam', 'p1');

      programs.startSessionFrom('sam', 'p1', push);
      programs.addSet(programs.editable!.first);
      programs.editable!.first.first.setMeasurements(weight: 100, reps: 3);
      await programs.discardEditable();

      expect(server.writes, isEmpty);
      expect(programs.view('p1')!.sessions.map((each) => each.id), ['s1']);
      expect(push.map((each) => each.length), [2, 1]);
      expect(push.first.first.weight, 60);
    });
  });

  test("the program's own fields conflict the same way", () async {
    await programs.open('sam', 'p1');
    server.programRevision = 2;

    await programs.editFields('sam', programs.view('p1')!.program);

    expect(programs.conflict('p1')?.fields, isNotNull);
  });

  test("Keep mine makes the coach's growth pick again over the copy as it is now (#765)", () async {
    await programs.open('sam', 'p1');
    // the client changed their days and their own rule first
    server
      ..programRevision = 2
      ..days = [1, 4]
      ..rules = {
        'row': {'kind': 'addWeight', 'step': 2.5},
      };

    await programs.editGrowth(
      'sam',
      'p1',
      exerciseId: 'squat',
      slot: 'slot-a',
      slots: const ['slot-a'],
      rule: const RangeThenWeight(step: 5),
      everywhere: true,
    );
    expect(programs.conflict('p1'), isNotNull);

    await programs.keepMine('sam', 'p1');

    final sent = server.programWrites.single;
    expect(sent.days, {1, 4}, reason: "the client's days stay theirs");
    expect(sent.rules.keys, unorderedEquals(['row', 'squat']));
    expect(sent.rules['squat'], isA<RangeThenWeight>());
  });

  test('putting a change back reads the copy again', () async {
    await programs.open('sam', 'p1');
    final change = ProgramChange(id: 'c1', programId: 'p1', kind: 'edit', revision: 1, at: DateTime.utc(2026, 11, 1));

    await programs.revert('sam', 'p1', change);

    expect(server.reverted, ['c1']);
  });

  test('the copies sent a client are kept as their record hands them over, the archived aside (#784)', () async {
    var told = 0;
    programs.addListener(() => told++);
    expect(programs.managed('sam'), isEmpty);

    programs.keepManaged('sam', [
      Program(id: 'p1', name: 'Strength block', perWeek: 2, weeks: 4),
      Program(id: 'p0', name: 'Last block', perWeek: 2, weeks: 4, archived: true),
    ]);

    expect(programs.managed('sam').map((each) => each.id), ['p1']);
    expect(told, 1);
  });

  test('their own program is theirs: the coach sees it, and may not change it', () async {
    server.managed = false;
    await programs.open('sam', 'p1');
    expect(programs.mayChange('p1'), isFalse);

    server.managed = true;
    await programs.open('sam', 'p1');
    expect(programs.mayChange('p1'), isTrue);
  });

  test('a write refused as no longer theirs is kept to say so, and the copy stays read-only after a read', () async {
    await programs.open('sam', 'p1');
    programs.editSession('sam', 'p1', session: programs.view('p1')!.sessions.single);
    server.refuse = refusedAs({'code': 'forbidden'});
    await programs.saveEditable();

    expect(programs.conflict('p1')?.refused, isTrue);
    expect(programs.mayChange('p1'), isFalse, reason: 'still listed as sent, but refused');

    await programs.open('sam', 'p1');
    expect(programs.mayChange('p1'), isFalse);
  });

  test('each change is counted once it landed, and one kept as a conflict is not (#568)', () async {
    final reported = ReportedAnalytics();
    programs = ClientPrograms(
      service: server,
      analytics: Analytics(service: reported),
    );
    await programs.open('sam', 'p1');
    final change = ProgramChange(id: 'c1', programId: 'p1', kind: 'edit', revision: 1, at: DateTime.utc(2026, 11, 1));

    programs.editSession('sam', 'p1', session: programs.view('p1')!.sessions.single);
    await programs.saveEditable();
    // the client got there first: kept, not counted
    programs.editSession('sam', 'p1', session: programs.view('p1')!.sessions.single);
    server.sessionRevisions['s1'] = 9;
    await programs.saveEditable();
    await programs.editFields('sam', programs.view('p1')!.program);
    await programs.revert('sam', 'p1', change);
    await programs.deleteSession('sam', 'p1', 's1');

    expect(reported.events.map((each) => each.$2['coaching_action']), [
      'session',
      'fields',
      'reverted',
      'session_deleted',
    ]);
    expect(reported.names, everyElement('client_program_edited'));
  });

  test('a session the server refused is not among those it holds', () async {
    await programs.open('sam', 'p1');
    programs.editSession('sam', 'p1', session: programs.view('p1')!.sessions.single);
    server.sessionRevisions['s1'] = 3;
    await programs.saveEditable();

    expect(server.writes, [('s1', 0)]);
    expect(server.sessions, isEmpty);
  });

  group("a session laid out as the client's device would (heart-api#439)", () {
    final now = DateTime.utc(2026, 11, 16, 12);
    num round(Exercise _, num kilograms) => (kilograms / 2.5).round() * 2.5;
    Map<String, dynamic> base(String id, num value, DateTime at) {
      return ProgramBase(id: id, programId: 'p1', exerciseId: 'squat', value: value, at: at).toMap();
    }

    setUp(() {
      server.exercises = [
        {
          'id': 'te1',
          'exercise': {'id': 'squat', 'name': 'Squat', 'category': 'Barbell', 'target': 'Legs'},
          'sets': [
            {
              'id': 'set-1',
              'set_type': 'normal',
              'target': {
                'share': 0.7,
                'reps': {'min': 5, 'max': 5},
              },
            },
          ],
        },
      ];
      server.planning = {
        'position': {'week': 1, 'next': 's1'},
        'bases': [base('b1', 100, DateTime.utc(2026, 11)), base('b2', 110, DateTime.utc(2026, 11, 8))],
        'actions': <Object>[],
        'marks': <Object>[],
      };
    });

    Future<PlannedWorkout> planAt(DateTime at) async {
      await programs.open('muffin', 'p1');
      final session = programs.view('p1')!.sessions.single;
      return programs.plan(session, at: at, now: now, round: round);
    }

    test("from the client's bases, with the plan it was asked to be", () async {
      final (:workout, :plan) = await planAt(now);

      final set = workout.single.single;
      // 70% of the later 110 is 77, down to the 2.5 step; 100's would be 70
      expect(set.target?[TargetMeasure.weight]?.min, 75);
      expect(plan, isNotNull);
      final planned = ((plan!.plan['exercises'] as List).single as Map)['sets'] as List;
      expect((planned.single as Map)['setId'], set.id, reason: 'target beside done finds the set it became');
    });

    test('as it stood when the session was: nothing after it moves it', () async {
      final (:workout, plan: _) = await planAt(DateTime.utc(2026, 11, 5));

      expect(workout.single.single.target?[TargetMeasure.weight]?.min, 70, reason: "the base the 8th set wasn't yet");
    });

    test("a history that doesn't fold to where the server says they are plans nothing", () async {
      // as an answer from before the history was sent reads: none of it
      server.planning['position'] = {'week': 3, 'next': 's1'};

      final (:workout, :plan) = await planAt(now);

      expect(workout.single.single.target?[TargetMeasure.weight], isNull);
      expect(plan, isNull);
    });

    test('a copy whose last read failed plans nothing, rather than from what it read before', () async {
      await programs.open('muffin', 'p1');
      server.failRead = true;

      final (:workout, :plan) = await planAt(now);

      expect(programs.view('p1'), isNotNull, reason: 'the earlier read still shows');
      expect(plan, isNull);
    });

    test('a copy never read starts as written, with no plan', () {
      final session = Template.fromJson({
        'id': 's1',
        'name': 'Day A',
        'order': 0,
        'programId': 'p2',
        'exercises': server.exercises,
      });

      final (:workout, :plan) = programs.plan(session, at: now, now: now, round: round);

      expect(workout.single.single.target?[TargetMeasure.weight], isNull);
      expect(plan, isNull);
    });
  });

  test('sign-out forgets every copy', () async {
    await programs.open('sam', 'p1');
    programs.onSignOut();
    expect(programs.view('p1'), isNull);
  });
}

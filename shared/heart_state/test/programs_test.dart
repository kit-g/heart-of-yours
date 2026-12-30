import 'dart:async';
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'test_utils.dart';

/// The Programs notifier (#346): local first, the server's copy after, and a
/// position that is folded on request, never held.
void main() {
  const uid = 'u1';
  const bench = '019a0000-0000-7000-8000-00000000000b';

  late _Local local;
  late _Remote remote;
  late MockTemplateService templates;
  late RemoteAccess access;
  late Programs programs;
  late List<Object> errors;
  late int sessionsChanged;

  Template session(String id, {int order = 0}) => Template.fromJson({'id': id, 'name': 'Day $id', 'order': order});

  Program program({String id = 'p1', List<String> sessions = const ['s1', 's2'], DateTime? createdAt}) {
    return Program(
      id: id,
      name: 'Getting stronger',
      perWeek: 3,
      sessions: sessions,
      createdAt: createdAt ?? DateTime.utc(2026, 10, 1),
    );
  }

  Programs relaunch() {
    return Programs(
      service: local,
      remoteService: remote,
      templates: templates,
      remote: access,
      onError: (error, {stacktrace}) => errors.add(error),
    )..userId = uid;
  }

  setUp(() {
    local = _Local();
    remote = _Remote();
    templates = MockTemplateService();
    when(templates.storeTemplates(any, userId: anyNamed('userId'))).thenAnswer((_) async {});
    access = RemoteAccess(hasToken: () => true, failures: testFailures)..account = true;
    errors = [];
    sessionsChanged = 0;
    programs = Programs(
      service: local,
      remoteService: remote,
      templates: templates,
      remote: access,
      onError: (error, {stacktrace}) => errors.add(error),
      onSessionsChanged: () async => sessionsChanged++,
    )..userId = uid;
  });

  group("the user's history with a library program", () {
    final now = DateTime.utc(2026, 10, 29, 12);
    Program copy(String id, {required DateTime created, int? weeks = 12, bool archived = false, String? source}) {
      return Program(
        id: id,
        name: 'Strength waves',
        perWeek: 4,
        weeks: weeks,
        sessions: const ['s1'],
        source: source ?? 'strength_waves',
        archived: archived,
        createdAt: created,
      );
    }

    /// [weeks] weeks done of copy [id]: its one session each week.
    void done(String id, int weeks) {
      local.marks[id] = [
        for (final week in Iterable<int>.generate(weeks))
          ProgramMark(templateId: 's1', at: DateTime.utc(2026, 8, 3 + 7 * week), isWorkout: true),
      ];
    }

    Future<LibraryHistory?> historyWith(List<Program> copies) async {
      remote.programs = copies;
      await programs.init();
      return programs.historyOf('strength_waves', now: now, firstWeekday: DateTime.monday);
    }

    test('never started: nothing to say', () async {
      expect(await historyWith([copy('other', created: DateTime.utc(2026, 10, 1), source: 'five_by_five')]), isNull);
    });

    test('a copy put down before its end says how far it got', () async {
      done('p1', 4);
      final history = await historyWith([copy('p1', created: DateTime.utc(2026, 10, 1), archived: true)]);
      expect(history, isA<LibraryTried>().having((tried) => (tried.week, tried.weeks), 'where', (5, 12)));
    });

    test('a copy that reached its end is finished, archived or not', () async {
      done('p1', 4);
      expect(
        await historyWith([copy('p1', created: DateTime.utc(2026, 8, 1), weeks: 4, archived: true)]),
        isA<LibraryFinished>(),
      );
    });

    test('following now says more than having finished or tried it before', () async {
      final history = await historyWith([
        copy('old', created: DateTime.utc(2026, 8, 1), weeks: 4, archived: true),
        copy('tried', created: DateTime.utc(2026, 9, 1), archived: true),
        copy('now', created: DateTime.utc(2026, 10, 20)),
      ]);
      expect(history, isA<LibraryFollowing>());
    });

    test('a finished copy says when: its last workout', () async {
      done('p1', 4);
      final history = await historyWith([copy('p1', created: DateTime.utc(2026, 8, 1), weeks: 4, archived: true)]);
      // the fourth week's session, 2026-08-03 plus three weeks
      expect(history, isA<LibraryFinished>().having((finished) => finished.on, 'on', DateTime.utc(2026, 8, 24)));
    });

    test('finished by skips alone, it says its start plus its length', () async {
      local.marks['p1'] = [
        for (final week in Iterable<int>.generate(4))
          ProgramMark(templateId: 's1', at: DateTime.utc(2026, 8, 3 + 7 * week), isWorkout: false),
      ];
      final history = await historyWith([copy('p1', created: DateTime.utc(2026, 8, 1), weeks: 4)]);
      expect(history, isA<LibraryFinished>().having((finished) => finished.on, 'on', DateTime.utc(2026, 8, 29)));
    });

    test('finished says more than tried', () async {
      done('tried', 4);
      done('done', 4);
      final history = await historyWith([
        copy('tried', created: DateTime.utc(2026, 10, 1), archived: true),
        copy('done', created: DateTime.utc(2026, 8, 1), weeks: 4, archived: true),
      ]);
      expect(history, isA<LibraryFinished>());
    });
  });

  group('a start seeds bases from history (#F32)', () {
    final lift = Exercise(name: 'Bench', category: .barbell, target: .chest);
    List<ExerciseSet> sets(List<(num, int)> done) => [
      for (final (weight, reps) in done) ExerciseSet(lift, weight: weight.toDouble(), reps: reps)..isCompleted = true,
    ];

    test('a working weight starts from the heaviest working set, a training max from 90% of the best estimate', () {
      expect(suggestedBase(const AddWeight(step: 2.5), sets([(80, 8), (90, 5)])), 90);
      // 100×5 estimates 112.5; 90% of it, down to the 2.5 step
      expect(suggestedBase(const ShareOfMax(waves: [], step: 2.5), sets([(100, 5)])), 100);
      expect(suggestedBase(const AddWeight(step: 2.5), const []), isNull);
    });

    test('each weight rule without a base gets one; one with history only, and never over one set', () async {
      final started = Program(
        id: 'p1',
        name: 'Full body',
        perWeek: 3,
        weeks: 12,
        sessions: const ['s1'],
        rules: {
          bench: const AddWeight(step: 2.5),
          'squat': const AddWeight(step: 5),
          'deadlift': const AddWeight(step: 5),
          'pull-up': const Ladder(rungs: [], top: 10, bottom: 5),
        },
        createdAt: DateTime.utc(2026, 10, 1),
      );
      remote.programs = [started];
      remote.bases['p1'] = [
        ProgramBase(id: 'b0', programId: 'p1', exerciseId: 'deadlift', value: 140, at: DateTime.utc(2026, 10, 1)),
      ];
      await programs.init();

      final seeded = await programs.seedBases(
        started,
        setsOf: (id) async => switch (id) {
          bench => sets([(80, 8), (85, 6)]),
          'deadlift' => sets([(200, 3)]),
          _ => const <ExerciseSet>[],
        },
      );

      // bench from its sets; squat has none; deadlift had one; a ladder grows no weight
      expect(seeded.map((base) => (base.exerciseId, base.value, base.workoutId, base.actionId)), [
        (bench, 85, null, null),
      ]);
      expect(programs.currentBasesOf('p1')['deadlift']?.value, 140);
    });
  });

  group('projected end (#F33)', () {
    final program = Program(id: 'p1', name: 'Waves', perWeek: 1, weeks: 12, sessions: const ['s1']);
    // a Wednesday, in a Monday week that started on the 26th
    final now = DateTime(2026, 10, 28);

    ProgramPosition at({required List<ProgramMark> marks, List<ProgramAction> actions = const []}) {
      return ProgramPosition.of(program, marks: marks, actions: actions, now: now);
    }

    ProgramMark done(DateTime at) => ProgramMark(templateId: 's1', at: at, isWorkout: true);

    test('week 1: this week and eleven more, ending the Sunday of the twelfth', () {
      final end = projectedEnd(
        program,
        at(marks: const []),
        now: now,
        firstWeekday: DateTime.monday,
      );
      expect(end, DateTime(2027, 1, 17));
    });

    test('three weeks done: the end is three weeks nearer, counted from this week', () {
      final position = at(
        marks: [done(DateTime(2026, 10, 6)), done(DateTime(2026, 10, 13)), done(DateTime(2026, 10, 20))],
      );
      expect(position.week, 4);
      expect(projectedEnd(program, position, now: now, firstWeekday: DateTime.monday), DateTime(2026, 12, 27));
    });

    test('a pause holds the week, so a month later the end is a month later', () {
      final paused = at(
        marks: [done(DateTime(2026, 10, 6))],
        actions: [ProgramAction(id: 'a1', programId: 'p1', kind: .pause, at: DateTime(2026, 10, 7))],
      );
      final later = DateTime(2026, 11, 25);
      final then = ProgramPosition.of(
        program,
        marks: [done(DateTime(2026, 10, 6))],
        actions: [ProgramAction(id: 'a1', programId: 'p1', kind: .pause, at: DateTime(2026, 10, 7))],
        now: later,
      );
      final before = projectedEnd(program, paused, now: now, firstWeekday: DateTime.monday)!;
      final after = projectedEnd(program, then, now: later, firstWeekday: DateTime.monday)!;
      expect(after.difference(before).inDays, 28);
    });

    test('an open-ended program has no end', () {
      final open = Program(id: 'p2', name: 'Ongoing', sessions: const ['s1']);
      expect(
        projectedEnd(
          open,
          ProgramPosition.of(open, marks: const [], actions: const [], now: now),
          now: now,
          firstWeekday: 1,
        ),
        isNull,
      );
    });
  });

  group("a coach's copy that waits (#557)", () {
    Program sent({String id = 'sent'}) {
      return Program.fromJson({
        ...program(id: id, sessions: const ['c1']).toMap(),
        'name': 'Strength block',
        'coachId': 'coach-muffin',
        'coachName': 'Muffin',
        'waitingSince': '2026-11-10T12:00:00.000Z',
      });
    }

    test('is waiting, not followed: it plans nothing until started', () async {
      remote.programs = [program(), sent()];
      await programs.init();

      expect(programs.following.map((each) => each.id), ['p1']);
      expect(programs.waiting.map((each) => each.id), ['sent']);
      final day = Template.fromJson({'id': 'c1', 'name': 'Day A', 'order': 0, 'programId': 'sent'});
      final planned = programs.plan(day, now: DateTime.utc(2026, 11, 10), firstWeekday: 1, round: (_, kg) => kg);
      expect(planned.plan, isNull);
    });

    test('starting it starts it there and here, and stops following what it replaces', () async {
      remote.programs = [program(), sent()];
      await programs.init();

      await programs.start(programs.lookup('sent')!, replacing: programs.following.toList());

      expect(remote.calls, containsAllInOrder(['startProgram sent']));
      expect(programs.following.map((each) => each.id), ['sent']);
      expect(programs.waiting, isEmpty);
      expect(programs.lookup('p1')!.archived, isTrue);
      expect(local.programs[uid]!.firstWhere((each) => each.id == 'sent').waitingSince, isNull);
      expect(programs.lookup('sent')!.coachName, 'Muffin');
    });

    test('a rename or a stop keeps who sent it and that it waits, here and on the wire', () async {
      remote.programs = [program(), sent()];
      await programs.init();

      final renamed = await programs.update(programs.lookup('sent')!.copyWith(name: 'Peaking'));
      await programs.sending;
      expect(renamed.coachName, 'Muffin');
      expect(programs.lookup('sent')!.waits, isTrue, reason: 'still not started');
      expect(local.programs[uid]!.firstWhere((each) => each.id == 'sent').coachId, 'coach-muffin');

      await programs.archive(programs.lookup('sent')!);
      await programs.sending;
      expect(programs.lookup('sent')!.coachId, 'coach-muffin');
    });

    test('a start the server refuses changes nothing, and says so', () async {
      remote.programs = [program(), sent()];
      await programs.init();
      remote.failing = true;

      await expectLater(
        programs.start(programs.lookup('sent')!, replacing: programs.following.toList()),
        throwsA(isA<Map>()),
      );

      expect(programs.waiting.map((each) => each.id), ['sent']);
      expect(programs.lookup('p1')!.archived, isFalse);
    });
  });

  group("a coach's copy both of them edit (#558)", () {
    Program coached({int revision = 2, Map<String, int> sessions = const {'c1': 4}}) {
      return Program.fromJson({
        ...program(id: 'mine', sessions: const ['c1']).toMap(),
        'coachId': 'coach-muffin',
        'coachName': 'Muffin',
        'revision': revision,
        'sessionRevisions': sessions,
      });
    }

    ProgramChange change(String id, {required String by, required DateTime at, String? sessionId}) {
      return ProgramChange(
        id: id,
        programId: 'mine',
        actorId: by,
        kind: 'edit',
        revision: 1,
        sessionId: sessionId,
        at: at,
        cursor: id,
      );
    }

    test(
      "an edit of its own fields starts from the revision read, and one of the user's own program doesn't say",
      () async {
        remote.programs = [program(), coached()];
        remote.revisions['mine'] = 2;
        await programs.init();

        await programs.update(programs.lookup('mine')!.copyWith(name: 'Peaking'));
        await programs.sending;
        await programs.update(programs.lookup('p1')!.copyWith(name: 'Mine'));
        await programs.sending;

        final [(base, changeId), (ownBase, ownChangeId)] = remote.edits;
        expect(base, 2);
        expect(changeId, isNotNull);
        expect((ownBase, ownChangeId), (null, null));
        expect(
          programs.lookup('mine')!.revision,
          3,
          reason: "the server's copy is kept, and the next edit starts there",
        );
      },
    );

    test('two quick edits: the second goes under its own name, from the revision the first got (#917)', () async {
      remote.programs = [coached()];
      remote.revisions['mine'] = 2;
      await programs.init();
      // the first edit's answer comes after the second edit is made
      final gate = remote.editing = Completer<void>();
      await programs.update(programs.lookup('mine')!.copyWith(name: 'Peaking'));
      await pumpEventQueue();
      await programs.update(programs.lookup('mine')!.copyWith(name: 'Peaking 2'));
      gate.complete();
      await programs.sending;

      final [(base1, name1), (base2, name2)] = remote.edits;
      expect(base1, 2);
      expect(base2, 3, reason: "the first's answer moved the revision");
      expect(name2, isNot(name1));
      expect(programs.lookup('mine')!.name, 'Peaking 2');
      expect(errors.whereType<ServerRefusal>(), isEmpty, reason: 'no false conflict');
    });

    test(
      "a conflict whose read of the coach's copy is refused lets the edit go, and the queue goes on (#917)",
      () async {
        remote.programs = [coached()];
        remote.revisions['mine'] = 5; // the coach changed the fields meanwhile
        await programs.init();
        // the read after the conflict: the copy is gone from the account
        remote.failures['getProgram mine'] = [
          refusedAs({'code': 'not_found'}),
        ];

        await programs.update(programs.lookup('mine')!.copyWith(name: 'Peaking'));
        await programs.sending;

        expect(local.owed.where((each) => each.id == 'mine'), isEmpty, reason: 'refused, not owed every launch');
      },
    );

    test('an edit that never arrived goes again under the same name', () async {
      remote.programs = [coached()];
      remote.revisions['mine'] = 2;
      await programs.init();
      remote.failing = true;
      await programs.update(programs.lookup('mine')!.copyWith(name: 'Peaking'));
      await programs.sending;
      remote.failing = false;

      await programs.init();

      final [(_, first), (_, again)] = remote.edits;
      expect(again, first, reason: 'a retry the server may have seen writes once');
    });

    test("the coach's change wins the copy until the user says otherwise; Use mine sends theirs again from the new revision", () async {
      remote.programs = [coached()];
      remote.revisions['mine'] = 5; // the coach changed the fields meanwhile
      await programs.init();
      remote.programs = [coached(revision: 5)];

      await programs.update(programs.lookup('mine')!.copyWith(name: 'Peaking'));
      await programs.sending;

      expect(programs.conflict('mine')?.fields?.name, 'Peaking');
      expect(programs.lookup('mine')!.name, 'Getting stronger', reason: "the coach's copy is the one held");
      expect(local.owed, isEmpty, reason: 'nothing left to send on its own');

      await programs.keepMine('mine');
      await programs.sending;

      expect(programs.conflict('mine'), isNull);
      expect(remote.edits.last.$1, 5);
      expect(programs.lookup('mine')!.name, 'Peaking');
    });

    test("Keep theirs lets the user's version go", () async {
      remote.programs = [coached()];
      remote.revisions['mine'] = 5;
      await programs.init();
      remote.programs = [coached(revision: 5)];
      await programs.update(programs.lookup('mine')!.copyWith(name: 'Peaking'));
      await programs.sending;

      programs.dropMine('mine');

      expect(programs.conflict('mine'), isNull);
      expect(remote.edits, hasLength(1));
    });

    test("a session of it is written from its own revision; the user's own templates aren't", () async {
      remote.programs = [program(), coached()];
      await programs.init();

      final day = Template.fromJson({'id': 'c1', 'name': 'Day A', 'order': 0, 'programId': 'mine'});
      final own = Template.fromJson({'id': 's1', 'name': 'Day 1', 'order': 0, 'programId': 'p1'});
      expect(programs.baseRevisionOf(day), 4);
      expect(programs.baseRevisionOf(own), isNull);
    });

    test('a session the coach beat waits to be chosen, and Use mine hands it back to be sent', () async {
      final kept = <String>[];
      programs = Programs(
        service: local,
        remoteService: remote,
        templates: templates,
        remote: access,
        onKeepSession: (session) async => kept.add(session.id),
      )..userId = uid;
      remote.programs = [coached()];
      await programs.init();
      final mine = Template.fromJson({'id': 'c1', 'name': 'Day A (mine)', 'order': 0, 'programId': 'mine'});

      await programs.beaten(mine);
      expect(programs.conflict('mine')?.session?.name, 'Day A (mine)');

      await programs.keepMine('mine');
      expect(kept, ['c1']);
      expect(programs.conflict('mine'), isNull);
    });

    test('what the coach changed is read with it, and only theirs since a time counts, newest first', () async {
      remote.programs = [program(), coached()];
      remote.changes['mine'] = [
        change('ch1', by: 'coach-muffin', at: DateTime.utc(2026, 11, 1), sessionId: 'c1'),
        change('ch2', by: uid, at: DateTime.utc(2026, 11, 3)),
        change('ch3', by: 'coach-muffin', at: DateTime.utc(2026, 11, 4)),
      ];

      await programs.init();

      expect(programs.coachChanges('mine', after: DateTime.utc(2026, 10, 1)).map((each) => each.id), ['ch3', 'ch1']);
      expect(programs.coachChanges('mine', after: DateTime.utc(2026, 11, 2)).map((each) => each.id), ['ch3']);
      expect(remote.calls.where((each) => each.startsWith('getProgramChanges')), ['getProgramChanges mine -']);
    });

    test('a pull reads only what is new since the last change held', () async {
      remote.programs = [coached()];
      remote.changes['mine'] = [change('ch1', by: 'coach-muffin', at: DateTime.utc(2026, 11, 1))];
      await programs.init();
      remote.changes['mine'] = [
        ...remote.changes['mine']!,
        change('ch2', by: 'coach-muffin', at: DateTime.utc(2026, 11, 5)),
      ];

      await programs.pull('mine');

      expect(remote.calls.last, 'getProgramChanges mine ch1');
      expect(programs.coachChanges('mine', after: DateTime.utc(2026, 10, 1)).map((each) => each.id), ['ch2', 'ch1']);
    });

    test("coming back reads every coach's copy again, at most once a minute", () async {
      remote.programs = [program(), coached()];
      await programs.init();
      remote.calls.clear();
      final now = DateTime.utc(2026, 11, 12, 9);

      expect(await programs.pullCoached(now: now), ['c1']);
      expect(remote.calls, contains('getProgram mine'));
      expect(remote.calls, isNot(contains('getProgram p1')));

      remote.calls.clear();
      expect(await programs.pullCoached(now: now.add(const Duration(seconds: 30))), isEmpty);
      expect(remote.calls, isEmpty);
    });
  });

  group('init', () {
    test('reads the mirror, then the server replaces it, history and all', () async {
      local.programs[uid] = [program(id: 'gone')];
      remote.programs = [program()];
      remote.actions['p1'] = [ProgramAction(id: 'a1', programId: 'p1', kind: .pause, at: DateTime.utc(2026, 10, 2))];
      remote.bases['p1'] = [
        ProgramBase(id: 'b1', programId: 'p1', exerciseId: bench, value: 100, at: DateTime.utc(2026, 10, 1)),
      ];

      await programs.init();

      expect(programs.all.map((each) => each.id), ['p1']);
      expect(local.programs[uid]!.map((each) => each.id), ['p1']);
      expect(programs.actionsOf('p1').single.kind, ProgramActionKind.pause);
      expect(programs.currentBasesOf('p1')[bench]?.value, 100);
      expect(local.actions.map((each) => each.id), ['a1']);
      expect(programs.hasLoaded, isTrue);
    });

    test('with the remote leg closed, the mirror is the whole story', () async {
      access.account = false;
      local.programs[uid] = [program()];

      await programs.init();

      expect(programs.all.map((each) => each.id), ['p1']);
      expect(remote.calls, isEmpty);
    });

    test('a server that fails costs its step, not the mirror', () async {
      local.programs[uid] = [program()];
      remote.failing = true;

      await programs.init();

      expect(programs.all.map((each) => each.id), ['p1']);
      expect(errors, isNotEmpty);
    });

    test('a program only the server had has its position', () async {
      remote.programs = [program()];
      local.marks['p1'] = [ProgramMark(templateId: 's1', at: DateTime.utc(2026, 10, 6), isWorkout: true)];

      await programs.init();

      expect(
        programs.position(programs.lookup('p1')!, now: DateTime.utc(2026, 10, 7), firstWeekday: DateTime.monday).done,
        {'s1'},
      );
    });
  });

  group("every program's history in one read (#707)", () {
    ProgramAction pause(String id, {String programId = 'p1'}) {
      return ProgramAction(id: id, programId: programId, kind: .pause, at: DateTime.utc(2026, 10, 2));
    }

    ProgramBase base(String id, double value, {String programId = 'p1'}) {
      return ProgramBase(id: id, programId: programId, exerciseId: bench, value: value, at: DateTime.utc(2026, 10, 1));
    }

    List<String> historyReads() => [
      for (final call in remote.calls)
        if (call.startsWith('getProgramHistory')) call,
    ];

    /// One page, as the server sends it.
    ProgramHistoryChanges page(List<Map<String, dynamic>> programs, {String? cursor, bool hasMore = false}) {
      return ProgramHistoryChanges.fromJson({'programs': programs, 'cursor': cursor, 'hasMore': hasMore});
    }

    test('a first launch asks without a cursor, for every program at once, and keeps its place', () async {
      remote.programs = [program(), program(id: 'p2'), program(id: 'p3')];
      remote.actions['p1'] = [pause('a1')];
      remote.bases['p2'] = [base('b1', 100, programId: 'p2')];

      await programs.init();

      expect(historyReads(), ['getProgramHistory -']);
      expect(remote.calls.where((each) => each.startsWith('getProgramActions')), isEmpty);
      expect(remote.calls.where((each) => each.startsWith('getProgramBases')), isEmpty);
      expect(programs.actionsOf('p1').single.id, 'a1');
      expect(programs.currentBasesOf('p2')[bench]?.value, 100);
      expect(local.cursors[uid], 'h1');
      expect(errors, isEmpty);
    });

    test('the next launch asks from there, and a launch with nothing new changes nothing', () async {
      remote.programs = [program()];
      remote.actions['p1'] = [pause('a1')];
      await programs.init();
      remote.calls.clear();

      final next = relaunch();
      await next.init();

      expect(historyReads(), ['getProgramHistory h1']);
      expect(next.actionsOf('p1').single.id, 'a1', reason: 'from the mirror');
      expect(local.cursors[uid], 'h1');
    });

    test('a program whose history changed elsewhere comes whole, and the others stay as held', () async {
      remote.programs = [program(), program(id: 'p2')];
      remote.actions['p1'] = [pause('a1')];
      remote.bases['p2'] = [base('b1', 100, programId: 'p2'), base('b2', 105, programId: 'p2')];
      await programs.init();
      // a workout deleted on another device took its base with it
      remote.bases['p2'] = [base('b1', 100, programId: 'p2')];
      remote.moved.add('p2');

      final next = relaunch();
      await next.init();

      expect(next.basesOf('p2').map((each) => each.id), ['b1']);
      expect(local.bases.map((each) => each.id), ['b1']);
      expect(next.actionsOf('p1').single.id, 'a1');
      expect(local.cursors[uid], 'h2');
    });

    test('a read cut short goes on from the new cursor straight away', () async {
      remote.programs = [program(), program(id: 'p2')];
      remote.historyAnswer = (since) => switch (since) {
        null => page([remote.historyOf('p1').toMap()], cursor: 'c1', hasMore: true),
        _ => page([remote.historyOf('p2').toMap()], cursor: 'c2'),
      };
      remote.actions['p2'] = [pause('a2', programId: 'p2')];

      await programs.init();

      expect(historyReads(), ['getProgramHistory -', 'getProgramHistory c1']);
      expect(programs.actionsOf('p2').single.id, 'a2');
      expect(local.cursors[uid], 'c2');
    });

    test('a server that says there is more where it already was is not asked forever', () async {
      remote.programs = [program()];
      remote.historyAnswer = (since) => page(const [], cursor: 'c1', hasMore: true);

      await programs.init();

      expect(historyReads(), ['getProgramHistory -', 'getProgramHistory c1']);
    });

    test('a cursor from before a database move starts the read over', () async {
      local.cursors[uid] = 'old';
      remote.programs = [program()];
      remote.actions['p1'] = [pause('a1')];
      remote.failures['getProgramHistory old'] = [
        refusedAs({'code': 'stale_cursor'}),
      ];

      await programs.init();

      expect(historyReads(), ['getProgramHistory old', 'getProgramHistory -']);
      expect(programs.actionsOf('p1').single.id, 'a1');
      expect(local.cursors[uid], 'h1');
      expect(errors, isEmpty);
    });

    test('a cursor the server refuses outright is reported, and the next launch starts over', () async {
      local.cursors[uid] = 'garbage';
      remote.programs = [program()];
      remote.failures['getProgramHistory garbage'] = [
        refusedAs({'code': 'bad_request'}),
      ];

      await programs.init();

      // not read as a fresh start there and then: the server said no
      expect(historyReads(), ['getProgramHistory garbage']);
      expect(local.cursors[uid], isNull);
      expect('${errors.single}', 'ProgramReadFailed(getProgramHistory: bad_request)');
    });

    test('past something this build cannot read the place stays, so a build that can still gets it', () async {
      remote.programs = [program(), program(id: 'p2')];
      remote.historyAnswer = (since) => switch (since) {
        null => page([remote.historyOf('p2').toMap()], cursor: 'c1', hasMore: true),
        'c1' => page(
          [
            {
              'programId': 'p1',
              'actions': [
                {'id': 'a1', 'kind': 'pause', 'at': '2026-10-02T00:00:00.000Z'},
                // a step from a later build
                {'id': 'a2', 'kind': 'teleport', 'at': '2026-10-03T00:00:00.000Z'},
              ],
              'bases': <Object>[],
            },
          ],
          cursor: 'c2',
          hasMore: true,
        ),
        _ => page(const [], cursor: 'c3'),
      };

      await programs.init();

      expect(programs.actionsOf('p1').map((each) => each.id), ['a1'], reason: 'what can be read is taken');
      expect(historyReads(), hasLength(3), reason: 'the read itself goes on');
      expect(local.cursors[uid], 'c1', reason: 'the last place everything before was taken whole');
      expect(errors, isEmpty);
    });

    test('a program the list has yet to bring holds the place too; one deleted here does not', () async {
      remote.programs = [program()];
      remote.historyAnswer = (since) => page([
        remote.historyOf('p1').toMap(),
        {'programId': 'elsewhere', 'actions': <Object>[], 'bases': <Object>[]},
      ], cursor: 'c1');

      await programs.init();
      expect(local.cursors[uid], isNull);
      expect(local.actions, isEmpty);

      // deleted here, and the server yet to hear of it
      local.owed.add((row: .program, id: 'elsewhere', programId: 'elsewhere', change: .deleted));
      remote.failures['deleteProgram elsewhere false'] = [const ServerFailed()];
      await relaunch().init();
      expect(local.cursors[uid], 'c1');
    });

    test("what this device still owes outlives the server's copy of the history", () async {
      final mine = pause('mine');
      local.programs[uid] = [program()];
      local.actions.add(mine);
      local.owed.add((row: .action, id: 'mine', programId: 'p1', change: .created));
      remote.programs = [program()];
      remote.actions['p1'] = [pause('a1')];
      remote.failures['replayProgramAction mine'] = [const ServerFailed()];

      await programs.init();

      expect(programs.actionsOf('p1').map((each) => each.id), unorderedEquals(['a1', 'mine']));
      expect(local.actions.map((each) => each.id), unorderedEquals(['a1', 'mine']));
    });

    test('a list that could not be read does not cost the histories', () async {
      local.programs[uid] = [program()];
      local.cursors[uid] = 'h1';
      remote.programs = [program()];
      remote.actions['p1'] = [pause('a1')];
      remote.moved.add('p1');
      remote.failures['getPrograms'] = [const ServerFailed()];

      await programs.init();

      expect(historyReads(), ['getProgramHistory h1']);
      expect(programs.actionsOf('p1').single.id, 'a1');
    });

    test('a step the server refused is dropped by a read of its program, though nothing changed there', () async {
      final mine = pause('mine');
      local.programs[uid] = [program()];
      local.actions.add(mine);
      local.cursors[uid] = 'h1';
      local.owed.add((row: .action, id: 'mine', programId: 'p1', change: .created));
      remote.programs = [program()];
      remote.failures['replayProgramAction mine'] = [
        refusedAs({'code': 'unknown_workout'}),
      ];

      await programs.init();

      expect(remote.calls, containsAll(['getProgramActions p1', 'getProgramBases p1']));
      expect(programs.actionsOf('p1'), isEmpty);
      expect(local.actions, isEmpty);
    });

    test('a throttled read is asked again, and is no error', () {
      fakeAsync((async) {
        remote.programs = [program()];
        remote.bases['p1'] = [base('b1', 100)];
        remote.failures['getProgramHistory -'] = [
          refusedAs({'code': 'rate_limited', 'retryAfter': 1}, status: 429),
        ];

        programs.init();
        async.elapse(const Duration(seconds: 2));

        expect(historyReads(), hasLength(2));
        expect(programs.currentBasesOf('p1')[bench]?.value, 100);
        expect(errors, isEmpty);
      });
    });

    test('two starts at once, a launch and the one after a replay, are one read', () {
      fakeAsync((async) {
        local.programs[uid] = [program()];
        remote.programs = [program()];
        remote.holding = Completer();
        remote.holds = (call) => call.startsWith('getProgramHistory');

        programs.init();
        async.flushMicrotasks();
        programs.init();
        async.flushMicrotasks();
        remote.holding!.complete();
        async.flushMicrotasks();

        expect(historyReads(), hasLength(1));
      });
    });

    test('signing out under the read keeps nothing of it', () {
      fakeAsync((async) {
        remote.programs = [program()];
        remote.actions['p1'] = [pause('a1')];
        remote.holding = Completer();
        remote.holds = (call) => call.startsWith('getProgramHistory');

        programs.init();
        async.flushMicrotasks();
        programs.userId = 'u2';
        remote.holding!.complete();
        async.flushMicrotasks();

        expect(local.actions, isEmpty);
        expect(local.cursors, isEmpty);
        expect(errors, isEmpty);
      });
    });
  });

  // A launch reads every program's history at once (#707); these are the
  // reads of one program, which a push or coming back to the app asks for.
  group('program reads, a few at a time (#660)', () {
    final throttled = refusedAs({'code': 'rate_limited', 'retryAfter': 1}, status: 429);

    int asked(String call) => remote.calls.where((each) => each == call).length;

    // getPrograms is the list; these are the per-program reads
    List<String> reads() => [
      for (final call in remote.calls)
        if (call.startsWith('getProgram') && call != 'getPrograms') call,
    ];

    List<Program> several() => [for (final id in List.generate(6, (i) => 'p$i')) program(id: id)];

    test('many programs are read a few requests at a time, each once', () {
      fakeAsync((async) {
        remote.programs = several();
        remote.holding = Completer();

        for (final each in several()) {
          programs.pull(each.id!);
        }
        async.flushMicrotasks();
        expect(remote.inFlight, 4);
        remote.holding!.complete();
        async.flushMicrotasks();

        expect(remote.peak, 4);
        for (final each in several()) {
          expect(asked('getProgramActions ${each.id}'), 1);
          expect(asked('getProgramBases ${each.id}'), 1);
        }
        expect(errors, isEmpty);
      });
    });

    test('a read the user asked for goes ahead of the launch', () {
      fakeAsync((async) {
        // a launch's backlog: the history, and each coach's copy's changes
        final coached = [
          for (final each in several()) Program.fromJson({...each.toMap(), 'coachId': 'coach-muffin', 'revision': 1}),
        ];
        local.programs[uid] = coached;
        remote.programs = [...coached, program(id: 'pushed')];
        remote.holding = Completer();
        remote.holds = (call) => call != 'getPrograms';

        programs.init();
        async.flushMicrotasks();
        programs.pull('pushed');
        async.flushMicrotasks();
        remote.holding!.complete();
        async.flushMicrotasks();

        expect(reads()[4], 'getProgram pushed');
      });
    });

    test('a pull the user asked for reads afresh after the one running, and the next one joins it', () {
      fakeAsync((async) {
        local.programs[uid] = [program()];
        remote.programs = [program()];
        remote.holding = Completer();
        remote.holds = (call) => call.startsWith('getProgramActions') || call.startsWith('getProgramBases');

        programs.pull('p1');
        async.flushMicrotasks();
        // what the push says changed, after the first read went out
        remote.actions['p1'] = [ProgramAction(id: 'a1', programId: 'p1', kind: .pause, at: DateTime.utc(2026, 10, 2))];
        Program? pushed;
        programs.pull('p1').then((program) => pushed = program);
        programs.pull('p1');
        async.flushMicrotasks();
        remote.holding!.complete();
        async.flushMicrotasks();

        expect(pushed?.id, 'p1');
        expect(asked('getProgramActions p1'), 2);
        expect(programs.actionsOf('p1').single.id, 'a1');
      });
    });

    test('a throttled read is asked again, and is no error', () {
      fakeAsync((async) {
        remote.programs = [program()];
        remote.bases['p1'] = [
          ProgramBase(id: 'b1', programId: 'p1', exerciseId: bench, value: 100, at: DateTime.utc(2026, 10, 1)),
        ];
        remote.failures['getProgramBases p1'] = [throttled];

        programs.pull('p1');
        async.elapse(const Duration(seconds: 2));

        expect(asked('getProgramBases p1'), 2);
        expect(asked('getProgramActions p1'), 1);
        expect(programs.currentBasesOf('p1')[bench]?.value, 100);
        expect(errors, isEmpty);
      });
    });

    test("so is a server that failed, but not a refusal this build doesn't know", () {
      fakeAsync((async) {
        remote.programs = [program()];
        remote.failures['getProgramBases p1'] = [const ServerFailed()];
        remote.failures['getProgramActions p1'] = [
          refusedAs({'code': 'mystery'}),
        ];

        programs.pull('p1');
        async.elapse(const Duration(seconds: 5));

        expect(asked('getProgramBases p1'), 2);
        expect(asked('getProgramActions p1'), 1);
        expect('${errors.single}', 'ProgramReadFailed(getProgramActions: mystery)');
      });
    });

    test('a server failing every time is reported as itself, by its own status and route', () {
      fakeAsync((async) {
        remote.programs = [program()];
        remote.failures['getProgramBases p1'] = [const ServerFailed(), const ServerFailed(), const ServerFailed()];

        programs.pull('p1');
        async.elapse(const Duration(seconds: 5));

        expect(asked('getProgramBases p1'), 3);
        expect(errors.single, isA<ServerFailed>());
      });
    });

    test('one that still fails is reported once, naming the call and not the program', () {
      fakeAsync((async) {
        remote.programs = [program()];
        remote.failures['getProgramBases p1'] = [throttled, throttled, throttled];

        programs.pull('p1');
        async.elapse(const Duration(seconds: 5));

        expect(asked('getProgramBases p1'), 3);
        expect(errors.single, isA<ProgramReadFailed>());
        expect('${errors.single}', 'ProgramReadFailed(getProgramBases: rate_limited)');
      });
    });

    test('both failing are one report naming both', () {
      fakeAsync((async) {
        remote.programs = [program()];
        remote.failures['getProgramActions p1'] = [throttled, throttled, throttled];
        remote.failures['getProgramBases p1'] = [throttled, throttled, throttled];

        programs.pull('p1');
        async.elapse(const Duration(seconds: 5));

        expect('${errors.single}', 'ProgramReadFailed(getProgramActions, getProgramBases: rate_limited)');
      });
    });

    test('offline, nothing is asked again, and an answer is what gets reported', () {
      fakeAsync((async) {
        remote.programs = [program()];
        remote.failures['getProgramActions p1'] = [Exception('Connection closed')];
        remote.failures['getProgramBases p1'] = [
          refusedAs({'code': 'program_not_found'}, status: 404),
        ];
        var done = false;

        programs.pull('p1').then((_) => done = true);
        async.flushMicrotasks();

        expect(done, isTrue, reason: 'no retry waits');
        expect(asked('getProgramActions p1'), 1);
        expect(asked('getProgramBases p1'), 1);
        expect('${errors.single}', 'ProgramReadFailed(getProgramBases: program_not_found)');
      });
    });

    test("a gateway's 401, left after a reauth that failed, is asked once and reported as itself", () {
      fakeAsync((async) {
        remote.programs = [program()];
        remote.failures['getProgramActions p1'] = [const ServerFailed(401)];

        programs.pull('p1');
        async.elapse(const Duration(seconds: 5));

        expect(asked('getProgramActions p1'), 1);
        expect(errors.single, isA<ServerFailed>().having((e) => e.status, 'status', 401));
      });
    });

    test('nor is a forced upgrade, a deleted account, or a 413 with no code', () {
      fakeAsync((async) {
        remote.programs = [program()];
        remote.failures['getProgramActions p1'] = [UpgradeRequired()];
        remote.failures['getProgramBases p1'] = [const ServerFailed(413)];

        programs.pull('p1');
        async.elapse(const Duration(seconds: 5));

        expect(asked('getProgramActions p1'), 1);
        expect(asked('getProgramBases p1'), 1);
      });
    });

    test('offline beside a server that failed, the server failure is what gets reported', () {
      fakeAsync((async) {
        remote.programs = [program()];
        remote.failures['getProgramActions p1'] = [Exception('Connection closed')];
        remote.failures['getProgramBases p1'] = [const ServerFailed(), const ServerFailed(), const ServerFailed()];

        programs.pull('p1');
        async.elapse(const Duration(seconds: 5));

        expect(errors.single, isA<ServerFailed>());
      });
    });

    test('alone, an answer this build cannot read is reported as itself, and not asked again', () {
      fakeAsync((async) {
        const dropped = FormatException('empty response');
        remote.programs = [program()];
        remote.failures['getProgramActions p1'] = [dropped];

        programs.pull('p1');
        async.flushMicrotasks();

        expect(errors, [dropped]);
      });
    });

    test('a read that hangs gives its slot back, is asked again, and is reported', () {
      fakeAsync((async) {
        remote.programs = [program()];
        remote.holding = Completer();
        remote.holds = (call) => call == 'getProgramBases p1';

        programs.pull('p1');
        async.elapse(const Duration(seconds: 60));

        expect(asked('getProgramBases p1'), 3);
        expect('${errors.single}', 'ProgramReadFailed(getProgramBases: timeout)');

        // nothing is left joined to it
        remote.holds = (_) => false;
        remote.calls.clear();
        programs.pull('p1');
        async.flushMicrotasks();
        expect(asked('getProgramBases p1'), 1);
      });
    });

    test('a retry waiting when the remote leg closes is let go quietly', () {
      fakeAsync((async) {
        remote.programs = [program()];
        remote.failures['getProgramBases p1'] = [throttled];

        programs.pull('p1');
        async.flushMicrotasks();
        access.account = false;
        async.elapse(const Duration(seconds: 5));

        expect(asked('getProgramBases p1'), 1);
        expect(errors, isEmpty);
      });
    });

    test('signing out under reads in flight lets them, and the backlog, go quietly', () {
      fakeAsync((async) {
        local.programs[uid] = several();
        remote.programs = several();
        remote.holding = Completer();

        var finished = 0;
        for (final each in several()) {
          programs.pull(each.id!).then((_) => finished++);
        }
        async.flushMicrotasks();
        programs.userId = 'u2';
        remote.holding!.complete();
        async.flushMicrotasks();

        expect(finished, 6);
        expect(reads(), hasLength(4), reason: 'what waited for a slot is not sent');
        expect(local.actions, isEmpty);
        expect(errors, isEmpty);
      });
    });

    test("a coach's copy's changes are asked again a page at a time", () {
      fakeAsync((async) {
        remote.programs = [
          Program.fromJson({...program(id: 'mine').toMap(), 'coachId': 'coach-muffin', 'revision': 1}),
        ];
        remote.changes['mine'] = [
          ProgramChange(
            id: 'ch1',
            programId: 'mine',
            actorId: 'coach-muffin',
            kind: 'edit',
            revision: 1,
            at: DateTime.utc(2026, 10, 3),
            cursor: 'ch1',
          ),
        ];
        remote.failures['getProgramChanges mine -'] = [throttled];

        programs.init();
        async.elapse(const Duration(seconds: 2));

        expect(asked('getProgramChanges mine -'), 2);
        expect(programs.coachChanges('mine', after: DateTime.utc(2026, 10, 1)).single.id, 'ch1');
        expect(errors, isEmpty);
      });
    });
  });

  group('pull, the one program a push named (#567)', () {
    test('reads that program and its history, and no other', () async {
      remote.programs = [program(id: 'other')];
      await programs.init();
      remote.calls.clear();
      remote.programs = [program(id: 'other'), program(id: 'p2')];
      remote.actions['p2'] = [ProgramAction(id: 'a1', programId: 'p2', kind: .pause, at: DateTime.utc(2026, 10, 2))];

      final pulled = await programs.pull('p2');

      expect(pulled?.id, 'p2');
      expect(remote.calls, ['getProgram p2', 'getProgramActions p2', 'getProgramBases p2']);
      expect(programs.all.map((each) => each.id), containsAll(['other', 'p2']));
      expect(local.programs[uid]!.map((each) => each.id), contains('p2'));
      expect(programs.actionsOf('p2').single.id, 'a1');
    });

    test('with the remote leg closed, nothing is read', () async {
      access.account = false;

      expect(await programs.pull('p2'), isNull);
      expect(remote.calls, isEmpty);
    });

    test('a server that fails is reported, and what was held stays', () async {
      remote.programs = [program()];
      await programs.init();
      remote.failing = true;

      expect((await programs.pull('p1'))?.id, 'p1');
      expect(errors, isNotEmpty);
    });
  });

  group('what the server did not confirm', () {
    test('a program it never got is kept, and sent at the next launch', () async {
      when(templates.getTemplates(uid)).thenAnswer((_) async => []);
      remote.failing = true;
      final created = await programs.create(Program(name: 'Upper / Lower'), sessions: [session('s1')]);
      await programs.sending;
      expect(local.owed.map((each) => (each.row, each.change)), [
        (ProgramRow.program, ProgramOwedChange.created),
        (ProgramRow.session, ProgramOwedChange.edited),
      ]);

      remote.failing = false;
      final next = relaunch();
      await next.init();

      expect(remote.calls, contains(startsWith('replayProgram ${created.id}')));
      expect(next.lookup(created.id!), isNotNull);
      expect(local.programs[uid]!.map((each) => each.id), [created.id]);
      expect(local.owed, isEmpty);
    });

    test('a deletion it never got stays deleted', () async {
      local.programs[uid] = [program()];
      remote.programs = [program()];
      await programs.init();
      remote.failing = true;
      await programs.delete(programs.lookup('p1')!, keepTemplates: false);
      await programs.sending;

      remote.failing = false;
      final next = relaunch();
      await next.init();

      expect(remote.calls, contains('deleteProgram p1 false'));
      expect(next.all, isEmpty);
      expect(local.owed, isEmpty);
    });

    test('a step it never got survives its read, and goes up', () async {
      local.programs[uid] = [program()];
      remote.programs = [program()];
      await programs.init();
      remote.failing = true;
      final pause = await programs.act(programs.lookup('p1')!, .pause);

      remote.failing = false;
      final next = relaunch();
      await next.init();

      expect(remote.calls, contains('replayProgramAction ${pause.id}'));
      expect(next.actionsOf('p1').map((each) => each.id), [pause.id]);
      expect(local.owed, isEmpty);
    });

    test('a step undone before it went up is owed nothing', () async {
      local.programs[uid] = [program()];
      remote.programs = [program()];
      await programs.init();
      remote.failing = true;
      final pause = await programs.act(programs.lookup('p1')!, .pause);
      await programs.undo(pause);

      expect(local.owed, isEmpty);
    });

    test('a refusal is not asked again', () async {
      local.programs[uid] = [program()];
      local.owed.add((row: .program, id: 'p1', programId: 'p1', change: .edited));
      remote.refusing = 'invalid_rule';

      await programs.init();

      expect(local.owed, isEmpty);
    });
  });

  group('a program create answered (#917)', () {
    for (final (shape, error, refused) in [
      ('with no answer', Exception('Connection failed'), false),
      ('a 401 a reauth could not mend', refusedAs({'code': 'unauthorized'}, status: 401), false),
      ('a timeout', TimeoutException('slow'), false),
      ('a 400 this build has no word for', refusedAs({'code': 'something_new'}), true),
      ('a 413', refusedAs({'code': 'too_large'}, status: 413), true),
      ('a 404', refusedAs({'code': 'unknown_folder'}, status: 404), true),
    ]) {
      test('$shape is ${refused ? 'refused, kept on the device' : 'kept owed'}', () async {
        remote.replayFailure = error;
        final created = await programs.create(Program(name: 'Split'), sessions: [session('s1')]);
        await programs.sending;

        final owed = local.owed.where((each) => each.id == created.id && each.row == ProgramRow.program).single;
        expect(owed.change, refused ? ProgramOwedChange.refused : ProgramOwedChange.created);
        expect(programs.lookup(created.id!), isNotNull);
      });
    }

    test('refused, it is told once, never sent again, and no read of the server takes it away', () async {
      remote.replayFailure = refusedAs({'code': 'something_new'});
      final told = <String?>[];
      programs.onProgramRefused = (program) => told.add(program.id);
      final created = await programs.create(Program(name: 'Split'), sessions: [session('s1')]);
      await programs.sending;
      remote.calls.clear();

      await programs.sendOwed();
      await programs.update(created.copyWith(name: 'Split 2'));
      await programs.sending;
      final reopened = relaunch();
      await reopened.init();

      expect(told, [created.id]);
      expect(remote.calls.where((each) => each.contains(created.id!)), isEmpty);
      expect(reopened.lookup(created.id!)?.name, 'Split 2');
      expect(
        local.owed.where((each) => each.programId == created.id).map((each) => each.change).toSet(),
        {ProgramOwedChange.refused},
      );
    });
  });

  group('create', () {
    test('files its sessions under it, keeps the order, and sends it whole', () async {
      final created = await programs.create(
        Program(name: 'Upper / Lower', perWeek: 4),
        sessions: [session('s1'), session('s2', order: 1)],
      );
      await programs.sending;

      final [stored] = verify(templates.storeTemplates(captureAny, userId: uid)).captured;
      expect((stored as List<Template>).map((each) => each.programId), [created.id, created.id]);
      expect(created.sessions, ['s1', 's2']);
      expect(created.createdAt, isNotNull);
      expect(local.programs[uid]!.single.id, created.id);
      expect(remote.calls, ['replayProgram ${created.id} s1,s2']);
      expect(sessionsChanged, 1);
    });

    test(
      'it shows before the server answers, and an edit made meanwhile goes after it, owed until it lands (#917)',
      () async {
        remote.replaying = Completer();

        final created = await programs.create(Program(name: 'Split'), sessions: [session('s1')]);
        expect(programs.lookup(created.id!)?.name, 'Split', reason: 'the device has it at once');
        // the create is on its way
        await pumpEventQueue();

        await programs.update(created.copyWith(name: 'Upper / Lower'));
        remote.replaying!.complete();
        await programs.sending;

        expect(remote.calls, ['replayProgram ${created.id} s1', 'editProgram ${created.id}']);
        expect(
          programs.lookup(created.id!)?.name,
          'Upper / Lower',
          reason: "the create's answer is older than the edit",
        );
        expect(local.owed, isEmpty);
      },
    );

    test('deleted while its create is out, it stays deleted when the answer lands (#917)', () async {
      remote.replaying = Completer();
      final created = await programs.create(Program(name: 'Split'), sessions: [session('s1')]);
      await pumpEventQueue();

      await programs.delete(created, keepTemplates: false);
      remote.replaying!.complete();
      await programs.sending;

      expect(programs.lookup(created.id!), isNull);
      expect(local.programs[uid] ?? const <Program>[], isEmpty, reason: 'not written back by the late answer');
      expect(remote.calls.last, 'deleteProgram ${created.id} false');
    });

    test("a session joined before the program's create lands goes with all of its sessions (#917)", () async {
      var onServer = false;
      programs.namedFirst = (_) async => onServer;
      final created = await programs.create(Program(name: 'Split'), sessions: [session('s1')]);
      await programs.sending;
      Template filed(Template each) => Template.fromJson({...each.toMap(), 'programId': created.id});
      when(templates.getTemplates(uid)).thenAnswer((_) async => [filed(session('s1')), filed(session('s2', order: 1))]);
      onServer = true;

      await programs.join(programs.lookup(created.id!)!, session('s2', order: 1));
      await programs.sending;

      expect(remote.calls, contains('replayProgram ${created.id} s1,s2'));
      expect(programs.lookup(created.id!)!.sessions, ['s1', 's2']);
    });

    test('a step taken on a program the server has yet to have goes behind its create (#917)', () async {
      remote.replaying = Completer();
      final created = await programs.create(Program(name: 'Split'), sessions: [session('s1')]);
      await pumpEventQueue();

      final paused = await programs.act(created, .pause);
      await pumpEventQueue();
      expect(remote.calls, ['replayProgram ${created.id} s1'], reason: 'nothing of it goes before the create lands');

      remote.replaying!.complete();
      await programs.sending;

      expect(remote.calls, ['replayProgram ${created.id} s1', 'replayProgramAction ${paused.id}']);
      expect(local.owed, isEmpty);
    });

    test('rows naming an exercise still owed wait, owed, and go once it lands (#917)', () async {
      var onServer = false;
      programs.namedFirst = (_) async => onServer;
      final created = await programs.create(Program(name: 'Split'), sessions: [session('s1')]);
      await programs.sending;
      expect(remote.calls, isEmpty);
      expect(local.owed.map((each) => each.row), contains(ProgramRow.program));

      onServer = true;
      await programs.sendOwed();
      expect(remote.calls.single, startsWith('replayProgram ${created.id}'));
    });

    test('a row waiting on an exercise holds only its own program back (#917)', () async {
      programs.namedFirst = (named) async => !(named?.contains('squat') ?? false);
      remote.replayOffline = true;
      final waits = await programs.create(
        Program.fromJson({
          'name': 'Waits',
          'rules': {'squat': const AddWeight(step: 2.5).toMap()},
        }),
        sessions: [session('s1')],
      );
      final goes = await programs.create(Program(name: 'Goes'), sessions: [session('s2')]);
      await programs.sending;
      remote
        ..replayOffline = false
        ..calls.clear();

      await programs.sendOwed();

      expect(remote.calls.where((each) => each.startsWith('replayProgram')), ['replayProgram ${goes.id} ']);
      expect(local.owed.map((each) => each.id), contains(waits.id));
    });

    test('a session joined while the program\'s create got no answer goes after the create (#917)', () async {
      remote.replayOffline = true;
      final created = await programs.create(Program(name: 'Split'), sessions: [session('s1')]);
      await programs.sending;
      remote
        ..replayOffline = false
        ..calls.clear();

      await programs.join(programs.lookup(created.id!)!, session('s2', order: 1));
      await programs.sending;

      expect(remote.calls.first, startsWith('replayProgram ${created.id}'));
    });

    test('a session taken out while the program\'s create got no answer goes after the create (#917)', () async {
      remote.replayOffline = true;
      final created = await programs.create(Program(name: 'Split'), sessions: [session('s1'), session('s2', order: 1)]);
      await programs.sending;
      remote
        ..replayOffline = false
        ..calls.clear();

      await programs.leave(programs.lookup(created.id!)!, session('s2', order: 1));
      await programs.sending;

      expect(remote.calls.first, startsWith('replayProgram ${created.id}'));
    });

    test("a session joined while the create is out is not taken back by the create's answer (#917)", () async {
      remote.replaying = Completer();
      final created = await programs.create(Program(name: 'Split'), sessions: [session('s1')]);
      await pumpEventQueue();

      await programs.join(programs.lookup(created.id!)!, session('s2', order: 1));
      remote.replaying!.complete();
      await programs.sending;

      expect(programs.lookup(created.id!)!.sessions, ['s1', 's2']);
    });

    test('taken out and put back before either went, the session goes as it was put back (#917)', () async {
      final created = await programs.create(Program(name: 'Split'), sessions: [session('s1'), session('s2', order: 1)]);
      await programs.sending;
      // the queue held behind another program's create
      remote.replaying = Completer();
      await programs.create(Program(name: 'Other'), sessions: [session('s9')]);
      await pumpEventQueue();
      remote.filed.clear();
      final back = Template.fromJson({...session('s2', order: 1).toMap(), 'name': 'Day s2, as put back'});
      when(templates.getTemplates(uid)).thenAnswer(
        (_) async => [
          Template.fromJson({...back.toMap(), 'programId': created.id}),
        ],
      );

      await programs.leave(programs.lookup(created.id!)!, session('s2', order: 1));
      await programs.join(programs.lookup(created.id!)!, back);
      remote.replaying!.complete();
      await programs.sending;

      expect(remote.filed.map((each) => (each.id, each.name)), everyElement(('s2', 'Day s2, as put back')));
    });

    test('an answer landing after a sign-out writes nothing back (#917)', () async {
      remote.replaying = Completer();
      final created = await programs.create(Program(name: 'Split'), sessions: [session('s1')]);
      await pumpEventQueue();

      programs
        ..onSignOut()
        ..userId = 'u2';
      remote.replaying!.complete();
      await programs.sending;

      expect(programs.lookup(created.id!), isNull);
    });

    test('an edit of a program waits on nothing its sessions name: its create did (#917)', () async {
      final created = await programs.create(Program(name: 'Split'), sessions: [session('s1')]);
      await programs.sending;
      final asked = <Iterable<String>>[];
      programs.foldersFirst = (folders) async {
        asked.add([...folders]);
        return true;
      };
      when(templates.getTemplates(uid)).thenAnswer(
        (_) async => [
          Template.fromJson({
            ...session('s1').toMap(),
            'programId': created.id,
            'folder': {'id': 'f1', 'name': 'Push', 'order': 0},
          }),
        ],
      );

      await programs.update(created.copyWith(name: 'Split 2'));
      await programs.sending;

      expect(asked, isEmpty);
    });

    test('a step goes once, even with a flush of what is owed queued beside it (#917)', () async {
      final created = await programs.create(Program(name: 'Split'), sessions: [session('s1')]);
      await programs.sending;
      remote.calls.clear();

      final paused = programs.act(created, .pause);
      unawaited(programs.sendOwed());
      await paused;
      await programs.sending;

      expect(remote.calls.where((each) => each.startsWith('replayProgramAction')), hasLength(1));
    });

    test('a flush asked for twice before it begins goes once (#917)', () async {
      remote.replaying = Completer();
      await programs.create(Program(name: 'Split'), sessions: [session('s1')]);
      await pumpEventQueue();
      remote.calls.clear();

      final first = programs.sendOwed();
      final second = programs.sendOwed();
      remote.replaying!.complete();
      await Future.wait([first, second]);

      expect(identical(first, second), isTrue);
    });

    test('a step taken while the program\'s create got no answer goes after the create (#917)', () async {
      remote.replayOffline = true;
      final created = await programs.create(Program(name: 'Split'), sessions: [session('s1')]);
      await programs.sending;
      remote
        ..replayOffline = false
        ..calls.clear();

      final paused = await programs.act(created, .pause);
      await programs.sending;

      expect(remote.calls, ['replayProgram ${created.id} ', 'replayProgramAction ${paused.id}']);
    });

    test('a ladder step naming an exercise still owed waits for it (#917)', () async {
      remote.programs = [program()];
      await programs.init();
      var onServer = false;
      programs.namedFirst = (named) async => onServer || !(named?.contains('incline') ?? false);
      remote.calls.clear();

      await programs.advance(programs.lookup('p1')!, from: 'wall', to: 'incline', workoutId: 'w1');
      await programs.sending;
      expect(remote.calls.where((each) => each.startsWith('replayProgramAction')), isEmpty);

      onServer = true;
      await programs.sendOwed();
      expect(remote.calls.where((each) => each.startsWith('replayProgramAction')), hasLength(1));
    });

    test('a ladder step waits for the workout that caused it (#917)', () async {
      remote.programs = [program()];
      await programs.init();
      var landed = false;
      programs.workoutFirst = (_) async => landed;
      remote.calls.clear();

      await programs.advance(programs.lookup('p1')!, from: 'wall', to: 'incline', workoutId: 'w1');
      await programs.sending;
      expect(remote.calls.where((each) => each.startsWith('replayProgramAction')), isEmpty);

      landed = true;
      await programs.sendOwed();
      expect(remote.calls.where((each) => each.startsWith('replayProgramAction')), hasLength(1));
    });

    test('deleted while its create is out and the delete gets no answer, the delete stays owed (#917)', () async {
      remote.replaying = Completer();
      final created = await programs.create(Program(name: 'Split'), sessions: [session('s1')]);
      await pumpEventQueue();

      remote.deleteOffline = true;
      await programs.delete(created, keepTemplates: false);
      remote.replaying!.complete();
      await programs.sending;

      expect(local.owed.map((each) => (each.row, each.id, each.change)), [
        (ProgramRow.program, created.id, ProgramOwedChange.deleted),
      ]);
    });

    test('a program waits for the folder its sessions are filed in, and only that one (#917)', () async {
      programs.foldersFirst = (folders) async => !folders.contains('f-owed');
      final filedIn = Template.fromJson({
        ...session('s1').toMap(),
        'folder': {'id': 'f-owed', 'name': 'Push'},
      });
      final waits = await programs.create(Program(name: 'Waits'), sessions: [filedIn]);
      final goes = await programs.create(Program(name: 'Goes'), sessions: [session('s2')]);
      await programs.sending;

      final replayed = remote.calls.where((each) => each.startsWith('replayProgram'));
      expect(replayed, ['replayProgram ${goes.id} s2']);
      expect(local.owed.map((each) => each.id), contains(waits.id));
    });

    test(
      'a create sends its sessions as the device has them by the time it goes, filed where they are now (#917)',
      () async {
        remote.replaying = Completer();
        Template filedIn(String folder, String programId) => Template.fromJson({
          ...session('s1').toMap(),
          'programId': programId,
          'folder': {'id': folder, 'name': 'Push'},
        });
        final created = await programs.create(Program(name: 'Split'), sessions: [filedIn('f-mine', 'x')]);
        // its folder turned out to be the account's, and the mirror says so
        when(templates.getTemplates(uid)).thenAnswer((_) async => [filedIn('f-theirs', created.id!)]);
        remote.replaying!.complete();
        await programs.sending;

        expect(remote.replayed.single.single.folderId, 'f-theirs');
      },
    );

    test('a template the account already holds joins through its own filing', () async {
      // the server made the program and filed none of them: they were not new
      remote.programAnswer = (program) => Program.fromJson({...program.toMap(), 'sessions': <String>[]});

      final created = await programs.create(
        Program(name: 'Split'),
        sessions: [session('s1'), session('s2', order: 1)],
      );
      await programs.sending;

      expect(remote.calls.skip(1), ['setTemplateProgram s1 ${created.id}', 'setTemplateProgram s2 ${created.id}']);
      expect(created.sessions, ['s1', 's2']);
      expect(local.owed, isEmpty);
    });

    test('a filing that fails is owed, and the next launch files it', () async {
      when(templates.getTemplates(uid)).thenAnswer((_) async => [session('s1'), session('s2', order: 1)]);
      remote.programAnswer = (program) => Program.fromJson({...program.toMap(), 'sessions': <String>[]});
      remote.failingFilings.add('s2');

      final created = await programs.create(
        Program(name: 'Split'),
        sessions: [session('s1'), session('s2', order: 1)],
      );
      await programs.sending;
      expect(local.owed.map((each) => (each.row, each.id)), [(ProgramRow.session, 's2')]);

      remote
        ..failingFilings.clear()
        ..calls.clear();
      await relaunch().init();

      expect(remote.calls, contains('setTemplateProgram s2 ${created.id}'));
      expect(remote.calls, isNot(contains(startsWith('replayProgram'))));
      expect(local.owed, isEmpty);
    });

    test('each session joins when this device filed it, not when the server hears of it', () async {
      final before = DateTime.timestamp();
      await programs.create(Program(name: 'Split'), sessions: [session('s1'), session('s2', order: 1)]);
      await programs.sending;

      final [stored] = verify(templates.storeTemplates(captureAny, userId: uid)).captured;
      for (final Template(:joined) in stored as List<Template>) {
        expect(joined, isNotNull);
        expect(joined!.isBefore(before), isFalse);
      }
    });

    test('offline it stays local, under its own id', () async {
      access.account = false;

      final created = await programs.create(Program(name: 'Walk and move'), sessions: [session('s1')]);
      await programs.sending;

      expect(created.id, isNotNull);
      expect(programs.lookup(created.id!), isNotNull);
      expect(remote.calls, isEmpty);
    });
  });

  group('a session joins a running program (#489)', () {
    const press = {'id': 'press', 'name': 'Overhead press', 'category': 'Barbell', 'target': 'Shoulders'};
    const plank = {'id': 'plank', 'name': 'Plank', 'category': 'Duration', 'target': 'Core'};

    Template extra(String id, {int order = 0, List<Map> exercises = const []}) {
      return Template.fromJson({
        'id': id,
        'name': 'Day $id',
        'order': order,
        'exercises': [
          for (final (index, exercise) in exercises.indexed)
            {
              'id': '$id-$index',
              'exercise': exercise,
              'sets': [
                {'id': '$id-$index-set', 'set_type': 'normal', 'completed': false},
              ],
            },
        ],
      });
    }

    // two cycles' worth of the program, well before the session joins
    final marks = [
      ProgramMark(templateId: 's1', at: DateTime.utc(2025, 3, 3, 8), isWorkout: true),
      ProgramMark(templateId: 's2', at: DateTime.utc(2025, 3, 5, 8), isWorkout: true),
      ProgramMark(templateId: 's1', at: DateTime.utc(2025, 3, 10, 8), isWorkout: true),
    ];

    Future<Program> follow(Program program) async {
      local.programs[uid] = [program];
      local.marks['p1'] = [...marks];
      when(templates.getTemplates(uid)).thenAnswer((_) async => [session('s1'), session('s2', order: 1)]);
      final online = access.account;
      access.account = false;
      await programs.init();
      access.account = online;
      return programs.lookup('p1')!;
    }

    // where [position] stands: its week, and the open cycle's done and to do
    void standsAt(ProgramPosition position, int week, Set<String> done, List<String> remaining) {
      expect(position.week, week);
      expect(position.done, done);
      expect(position.remaining, remaining);
    }

    ProgramPosition now() => programs.position(
      programs.lookup('p1')!,
      now: DateTime.timestamp(),
      firstWeekday: DateTime.monday,
    );

    test('it joins at the end, and the week, the cycle and the bases stay as they were', () async {
      final followed = await follow(program());
      local.bases.add(ProgramBase(id: 'b1', programId: 'p1', exerciseId: bench, value: 80, at: DateTime.utc(2025, 3)));
      await programs.refreshMarks();
      final before = now();
      standsAt(before, 2, {'s1'}, ['s2']);

      final joined = await programs.join(followed, extra('s3'));
      await programs.sending;

      expect(joined.sessions, ['s1', 's2', 's3']);
      expect(joined.joined['s3'], isNotNull);
      final after = now();
      // the open cycle was fixed by its first mark: the new session waits for
      // the next one, and nothing before it reads it as missed
      standsAt(after, 2, {'s1'}, ['s2']);
      expect(programs.currentBasesOf('p1')[bench]?.value, 80);
    });

    test('without its join time a late session would have been missed in every cycle before it', () async {
      // the same session filed with no join time, as nothing but its own id to
      // go on: every cycle since the start waits for it, and the program sits
      // on week 1
      final unstamped = await follow(program(sessions: const ['s1', 's2', 's3']));
      expect(programs.position(unstamped, now: DateTime.timestamp(), firstWeekday: DateTime.monday).week, 1);
    });

    test('the next cycle runs it, once its first mark comes after the join', () async {
      final followed = await follow(program());
      await programs.join(followed, extra('s3'));
      await programs.sending;
      final soon = DateTime.timestamp().add(const Duration(days: 1));
      local.marks['p1'] = [
        ...marks,
        ProgramMark(templateId: 's2', at: soon, isWorkout: true),
        ProgramMark(templateId: 's1', at: soon.add(const Duration(days: 1)), isWorkout: true),
      ];
      await programs.refreshMarks();

      final position = programs.position(
        programs.lookup('p1')!,
        now: soon.add(const Duration(days: 2)),
        firstWeekday: DateTime.monday,
      );
      standsAt(position, 3, {'s1'}, ['s2', 's3']);
    });

    test('it is filed with its join time and takes the end of the order, here and on the server', () async {
      final followed = await follow(program());

      await programs.join(followed, extra('s3'));
      await programs.sending;

      final [stored, ..._] = verify(templates.storeTemplates(captureAny, userId: uid)).captured;
      final filed = (stored as List<Template>).single;
      expect((filed.programId, filed.order), ('p1', 2));
      expect(filed.joined, isNotNull);
      expect(remote.calls, ['setTemplateProgram s3 p1']);
      expect(local.owed, isEmpty);
      expect(local.programs[uid]!.single.sessions, ['s1', 's2', 's3']);
      expect(sessionsChanged, greaterThan(0));
    });

    test('offline it is owed, and the next launch files it', () async {
      final followed = await follow(program());
      remote.failingFilings.add('s3');

      await programs.join(followed, extra('s3'));
      await programs.sending;
      expect(local.owed.map((each) => (each.row, each.id, each.change)), [
        (ProgramRow.session, 's3', ProgramOwedChange.edited),
      ]);

      final [stored, ..._] = verify(templates.storeTemplates(captureAny, userId: uid)).captured;
      when(templates.getTemplates(uid)).thenAnswer(
        (_) async => [session('s1'), session('s2', order: 1), ...(stored as List<Template>)],
      );
      remote
        ..failingFilings.clear()
        ..calls.clear();
      await relaunch().init();

      expect(remote.calls, contains('setTemplateProgram s3 p1'));
      expect(local.owed, isEmpty);
    });

    test('a program that grows a working weight grows the new lifts by it; the rest run as written', () async {
      final followed = await follow(
        Program(
          id: 'p1',
          name: 'Getting stronger',
          sessions: const ['s1', 's2'],
          rules: {
            bench: const AddWeight(step: 2.5),
            'squat': const AddWeight(step: 2.5),
            'row': const AddWeight(step: 5),
          },
          createdAt: DateTime.utc(2025, 3),
        ),
      );

      final joined = await programs.join(followed, extra('s3', exercises: [press, plank]));
      await programs.sending;

      expect(joined.rules['press'], const AddWeight(step: 2.5));
      expect(joined.rules.containsKey('plank'), isFalse);
      expect(remote.calls, ['setTemplateProgram s3 p1', 'editProgram p1']);
      expect(local.owed, isEmpty);
    });

    test('a program without a working-weight rule is left as it was', () async {
      final followed = await follow(program());

      final joined = await programs.join(followed, extra('s3', exercises: [press]));
      await programs.sending;

      expect(joined.rules, isEmpty);
      expect(remote.calls, ['setTemplateProgram s3 p1']);
    });

    test('a program in phases runs it in each one', () async {
      final followed = await follow(
        Program(
          id: 'p1',
          name: 'Blocks',
          sessions: const ['s1', 's2'],
          phases: const [
            ProgramPhase(sessions: ['s1'], cycles: 4),
            ProgramPhase(sessions: ['s2']),
          ],
          createdAt: DateTime.utc(2025, 3),
        ),
      );

      final joined = await programs.join(followed, extra('s3'));
      await programs.sending;

      expect(joined.phases.map((phase) => phase.sessions), [
        ['s1', 's3'],
        ['s2', 's3'],
      ]);
    });

    test('taking a session out keeps its template, and the last one stays', () async {
      final followed = await follow(program());

      final left = await programs.leave(followed, session('s2'));
      await programs.sending;

      expect(left.sessions, ['s1']);
      final [stored, ..._] = verify(templates.storeTemplates(captureAny, userId: uid)).captured;
      expect((stored as List<Template>).single.programId, isNull);
      expect(remote.calls, ['setTemplateProgram s2 null']);
      expect(local.owed, isEmpty);

      expect((await programs.leave(left, session('s1'))).sessions, ['s1']);
    });

    test('put back after taking it out, it joined when it first joined', () async {
      final followed = await follow(program());
      final first = DateTime.utc(2025, 3, 4);
      final joined = await programs.join(followed, extra('s3'), at: first);
      await programs.sending;
      final left = await programs.leave(joined, extra('s3'));
      await programs.sending;

      final back = await programs.join(left, extra('s3'), at: joined.joined['s3']);
      await programs.sending;

      expect(back.joined['s3'], first);
      expect(back.sessions, ['s1', 's2', 's3']);
    });

    test('taken out offline, the next launch takes it out on the server too', () async {
      final followed = await follow(program());
      remote.failing = true;

      await programs.leave(followed, session('s2'));
      await programs.sending;
      expect(local.owed.map((each) => (each.row, each.id, each.change)), [
        (ProgramRow.session, 's2', ProgramOwedChange.deleted),
      ]);

      remote
        ..failing = false
        ..calls.clear();
      await relaunch().init();

      expect(remote.calls, contains('setTemplateProgram s2 null'));
      expect(local.owed, isEmpty);
    });
  });

  group('position', () {
    test('a cycle done moves the week; a repeat runs it again', () async {
      local.programs[uid] = [program()];
      local.marks['p1'] = [
        ProgramMark(templateId: 's1', at: DateTime.utc(2026, 10, 6, 8), isWorkout: true),
        ProgramMark(templateId: 's2', at: DateTime.utc(2026, 10, 8, 8), isWorkout: true),
      ];
      access.account = false;
      await programs.init();
      final now = DateTime.utc(2026, 10, 9);

      final p1 = programs.lookup('p1')!;
      expect(programs.position(p1, now: now, firstWeekday: DateTime.monday).week, 2);
      expect(programs.position(p1, now: now, firstWeekday: DateTime.monday).thisWeek, 2);

      await programs.act(p1, .repeat, at: DateTime.utc(2026, 10, 9, 9));

      final again = programs.position(p1, now: now, firstWeekday: DateTime.monday);
      expect((again.week, again.next), (1, 's1'));
    });

    test('the weekly count follows the first day of the week it is given', () async {
      local.programs[uid] = [program()];
      // a Sunday
      local.marks['p1'] = [ProgramMark(templateId: 's1', at: DateTime.utc(2026, 10, 11, 8), isWorkout: true)];
      access.account = false;
      await programs.init();
      final monday = DateTime.utc(2026, 10, 12, 12);
      final p1 = programs.lookup('p1')!;

      expect(programs.position(p1, now: monday, firstWeekday: DateTime.monday).thisWeek, 0);
      expect(programs.position(p1, now: monday, firstWeekday: DateTime.sunday).thisWeek, 1);
    });

    test('refreshing reads the marks again', () async {
      local.programs[uid] = [program()];
      access.account = false;
      await programs.init();
      local.marks['p1'] = [ProgramMark(templateId: 's1', at: DateTime.utc(2026, 10, 6), isWorkout: true)];

      await programs.refreshMarks();

      expect(
        programs.position(programs.lookup('p1')!, now: DateTime.utc(2026, 10, 7), firstWeekday: DateTime.monday).done,
        {'s1'},
      );
    });
  });

  group('steering and bases', () {
    setUp(() async {
      local.programs[uid] = [program()];
      access.account = false;
      await programs.init();
      access.account = true;
    });

    test('an action lands locally and on the server; undoing it takes its bases', () async {
      final p1 = programs.lookup('p1')!;
      final replay = await programs.act(p1, .replay, week: 1);
      await programs.setBase(p1, exerciseId: bench, value: 90, actionId: replay.id);

      await programs.undo(replay);

      expect(programs.actionsOf('p1'), isEmpty);
      expect(programs.basesOf('p1'), isEmpty);
      expect(local.actions, isEmpty);
      expect(remote.calls, contains('deleteProgramAction p1 ${replay.id}'));
    });

    test('a lighter cycle is a step like the others, and the position reads it', () async {
      final p1 = programs.lookup('p1')!;
      final lighter = await programs.act(p1, .lighter);

      expect(remote.calls, contains('replayProgramAction ${lighter.id}'));
      expect(programs.position(p1, now: DateTime.timestamp(), firstWeekday: DateTime.monday).lighter, isTrue);
    });

    test("a ladder's advance names what it moved and why, and is owed like any step", () async {
      remote.failing = true;
      final advance = await programs.advance(programs.lookup('p1')!, from: bench, to: 'harder', workoutId: 'w1');

      expect(
        (advance.kind, advance.from, advance.to, advance.workoutId),
        (ProgramActionKind.advance, bench, 'harder', 'w1'),
      );
      expect(local.actions.single.id, advance.id);
      expect(local.owed.map((each) => (each.row, each.id)), [(ProgramRow.action, advance.id)]);
    });

    test('a base can belong to one occurrence of a lift', () async {
      final base = await programs.setBase(programs.lookup('p1')!, exerciseId: bench, slot: 'te2', value: 80);

      expect(base.slot, 'te2');
      expect(programs.currentBasesOf('p1')['te2']?.value, 80);
    });

    test('a workout gone from the mirror takes its advance from the page too', () async {
      final advance = await programs.advance(programs.lookup('p1')!, from: bench, to: 'harder', workoutId: 'w1');
      // what deleteWorkout does in the mirror
      local.actions.removeWhere((each) => each.workoutId == 'w1');

      await programs.refreshMarks();

      expect(programs.actionsOf('p1').map((each) => each.id), isNot(contains(advance.id)));
    });

    test('a re-read takes what a history move re-keyed in the mirror, and asks the server nothing', () async {
      local.programs[uid] = [
        Program.fromJson({
          ...program().toMap(),
          'rules': {
            'moved': {'kind': 'addWeight', 'step': 2.5},
          },
        }),
      ];
      remote.calls.clear();

      await programs.reread();

      expect(programs.lookup('p1')!.rules.keys, ['moved']);
      expect(remote.calls, isEmpty);
    });

    test('only a replay names a week', () async {
      final pause = await programs.act(programs.lookup('p1')!, .pause, week: 3);

      expect(pause.week, isNull);
    });

    test('a bump another device already wrote comes back as that one, and this copy goes', () async {
      remote.baseAnswer = (base) => ProgramBase(
        id: 'first',
        programId: base.programId,
        exerciseId: base.exerciseId,
        value: base.value,
        workoutId: base.workoutId,
        at: base.at,
      );

      final saved = await programs.setBase(programs.lookup('p1')!, exerciseId: bench, value: 102.5, workoutId: 'w1');

      expect(saved.id, 'first');
      expect(programs.basesOf('p1').map((each) => each.id), ['first']);
      expect(local.bases.map((each) => each.id), ['first']);
    });

    test('deleting a program can keep its sessions', () async {
      await programs.delete(programs.lookup('p1')!, keepTemplates: true);
      await programs.sending;

      expect(programs.all, isEmpty);
      expect(local.deleted, [('p1', true)]);
      expect(remote.calls, contains('deleteProgram p1 true'));
      expect(sessionsChanged, 1);
    });

    test('archiving keeps the program and its history', () async {
      final archived = await programs.archive(programs.lookup('p1')!);
      await programs.sending;

      expect(archived.archived, isTrue);
      expect(programs.following, isEmpty);
      expect(programs.all, hasLength(1));
    });
  });

  group('growth (#350)', () {
    const squat = {'id': 'squat', 'name': 'Squat', 'category': 'Barbell', 'target': 'Legs'};
    const wall = {'id': 'wall', 'name': 'Wall push-up', 'category': 'Reps Only', 'target': 'Chest'};
    var ids = 0;

    // a set as logged: ticked unless said otherwise, against [target]
    Map logged({int? reps, num? weight, Map? target, bool done = true}) => {
      'id': 'set-${ids++}',
      'set_type': 'normal',
      'completed': done,
      'reps': ?reps,
      'weight': ?weight,
      'target': ?target,
    };

    const fives = {
      'reps': {'min': 5, 'max': 5},
    };

    Workout done(
      String id, {
      required DateTime start,
      String templateId = 's1',
      List<Map> exercises = const [],
    }) {
      return Workout.fromJson({
        'id': id,
        'start': start.toIso8601String(),
        'end': start.add(const Duration(hours: 1)).toIso8601String(),
        'templateId': templateId,
        'programId': 'p1',
        'exercises': exercises,
      });
    }

    Map squats(List<int> reps, {num weight = 100, String id = 'we'}) => {
      'id': '$id-${ids++}',
      'exercise': squat,
      'sets': [for (final each in reps) logged(reps: each, weight: weight, target: fives)],
    };

    Future<void> follow(Program program, {List<ProgramBase> bases = const []}) async {
      local.programs[uid] = [program];
      local.bases.addAll(bases);
      access.account = false;
      await programs.init();
      access.account = true;
    }

    ProgramBase base(num value, {String exerciseId = 'squat', String? slot, DateTime? at}) => ProgramBase(
      id: 'b-$value-${slot ?? exerciseId}',
      programId: 'p1',
      exerciseId: exerciseId,
      slot: slot,
      value: value,
      at: at ?? DateTime.utc(2026, 10, 1),
    );

    Program growing(Map<String, GrowthRule> rules, {Map<String, ProgramTest> tests = const {}}) {
      return Program(
        id: 'p1',
        name: 'Getting stronger',
        perWeek: 3,
        sessions: const ['s1'],
        rules: rules,
        tests: tests,
        createdAt: DateTime.utc(2026, 10, 1),
      );
    }

    const tiers = Stages(
      stages: [Stage(sets: 5, reps: 3, amrap: true), Stage(sets: 6, reps: 2, amrap: true), Stage(sets: 10, reps: 1)],
      step: 2.5,
      miss: MissRule(after: 1, cut: 0.15),
    );
    const threes = {
      'reps': {'min': 3, 'max': 3},
    };

    test('a stages rule: a short session moves it on, and Keep takes the stage back', () async {
      await follow(growing({'squat': tiers}), bases: [base(100)]);
      final workout = done(
        'w1',
        start: DateTime.utc(2026, 10, 5),
        exercises: [
          {
            'id': 'we-${ids++}',
            'exercise': squat,
            'sets': [
              for (final reps in [3, 3, 2]) logged(reps: reps, weight: 100, target: threes),
            ],
          },
        ],
      );

      final [move] = await programs.grow(workout);

      expect(move.step, const ToStage(1));
      expect((move.action?.kind, move.action?.exercise, move.action?.stage), (ProgramActionKind.stage, 'squat', 1));
      expect(move.base, isNull, reason: 'a stage move keeps the weight');
      expect(programs.currentStagesOf('p1'), {'squat': 1});

      await programs.keep(move);
      expect(programs.currentStagesOf('p1'), isEmpty);
      expect(programs.currentBasesOf('p1')['squat']?.value, 100);
    });

    test("a stages rule's last stage starts over from the first, lighter by the cut", () async {
      await follow(growing({'squat': tiers}), bases: [base(100)]);
      await programs.moveStage(
        programs.lookup('p1')!,
        exerciseId: 'squat',
        stage: 2,
        workoutId: 'w0',
        at: DateTime.utc(2026, 10, 3),
      );

      final [move] = await programs.grow(
        done(
          'w1',
          start: DateTime.utc(2026, 10, 5),
          exercises: [
            {
              'id': 'we-${ids++}',
              'exercise': squat,
              'sets': [
                logged(
                  reps: 0,
                  weight: 100,
                  target: const {
                    'reps': {'min': 1, 'max': 1},
                  },
                ),
              ],
            },
          ],
        ),
      );

      // 85, on the step
      expect(move.step, const ToStage(0, base: 85));
      expect((move.base?.value, move.action?.stage), (85, 0));
      expect(programs.currentStagesOf('p1'), {'squat': 0});
      expect(programs.currentBasesOf('p1')['squat']?.value, 85);

      await programs.keep(move);
      expect(programs.currentStagesOf('p1'), {'squat': 2});
      expect(programs.currentBasesOf('p1')['squat']?.value, 100);
    });

    group('a rule picked on the page (#765)', () {
      const effort = EffortThenWeight(step: 2.5);
      const asked = {
        'reps': {'min': 5, 'max': 5},
        'rir': 2,
      };
      Map rated(int reps, {double? rpe}) => {...logged(reps: reps, weight: 100, target: asked), 'rpe': ?rpe};
      Workout session(String id, DateTime start, List<Map> sets) => done(
        id,
        start: start,
        exercises: [
          {'id': 'we-${ids++}', 'exercise': squat, 'sets': sets},
        ],
      );

      test('is saved as an edit of the program, owed until the server has it', () async {
        await follow(growing(const {}));

        final saved = await programs.setRule(
          programs.lookup('p1')!,
          exerciseId: 'squat',
          slot: 'slot-a',
          slots: const ['slot-a'],
          rule: effort,
          everywhere: true,
        );
        await programs.sending;

        expect(saved.rules, {'squat': effort});
        expect(programs.lookup('p1')?.rules, {'squat': effort});
        expect(remote.calls, contains('editProgram p1'));
      });

      test('ratings given later grow the weight they held', () async {
        await follow(growing({'squat': effort}), bases: [base(100)]);
        final unrated = session('w1', DateTime.utc(2026, 10, 5), [rated(5), rated(5)]);
        local.workouts['p1'] = [unrated];

        expect(await programs.grow(unrated), isEmpty, reason: 'unrated sets hold');

        final ratedLater = session('w1', DateTime.utc(2026, 10, 5), [rated(5, rpe: 8), rated(5, rpe: 7)]);
        local.workouts['p1'] = [ratedLater];
        final [move] = await programs.rateHeld(ratedLater);

        expect(move.step, const Grow(102.5));
        expect(move.base?.workoutId, 'w1');
        expect(programs.currentBasesOf('p1')['squat']?.value, 102.5);
      });

      test('ratings given later move nothing once a later session was judged', () async {
        await follow(growing({'squat': effort}), bases: [base(100)]);
        final first = session('w1', DateTime.utc(2026, 10, 5), [rated(5, rpe: 8)]);
        final later = session('w2', DateTime.utc(2026, 10, 7), [rated(5)]);
        local.workouts['p1'] = [first, later];

        expect(await programs.rateHeld(first), isEmpty);
        expect(programs.currentBasesOf('p1')['squat']?.value, 100);
      });

      test('the finish says why the ratings held, and nothing once they let it grow', () async {
        await follow(growing({'squat': effort}), bases: [base(100)]);
        final unrated = session('w1', DateTime.utc(2026, 10, 5), [rated(5), rated(5, rpe: 8)]);
        local.workouts['p1'] = [unrated];

        expect(await programs.grow(unrated), isEmpty);
        final [hold] = await programs.heldBy('w1');
        expect((hold.key, hold.why), ('squat', const Unrated(1)));

        final grown = session('w2', DateTime.utc(2026, 10, 7), [rated(5, rpe: 8)]);
        local.workouts['p1'] = [unrated, grown];
        expect(await programs.grow(grown), hasLength(1));
        expect(await programs.heldBy('w2'), isEmpty);
      });

      test('a length picked on the page takes its first base from the first session, then grows', () async {
        const plank = {'id': 'plank', 'name': 'Plank', 'category': 'Duration', 'target': 'Core'};
        await follow(growing({'plank': const Longer(step: 10)}));
        Workout held(String id, DateTime start, List<int> seconds) => done(
          id,
          start: start,
          exercises: [
            {
              'id': 'we-${ids++}',
              'exercise': plank,
              'sets': [
                for (final each in seconds) {...logged(), 'duration': each},
              ],
            },
          ],
        );
        final first = held('w1', DateTime.utc(2026, 10, 5), [60, 45]);
        local.workouts['p1'] = [first];

        final [move] = await programs.grow(first);
        expect(move.step, const Grow(45));
        expect(programs.currentBasesOf('p1')['plank']?.value, 45);
      });

      test('more reps needs no first base: the first session it makes adds its step (heart-api#562)', () async {
        const pullUp = {'id': 'pull', 'name': 'Pull-up', 'category': 'Reps Only', 'target': 'Back'};
        await follow(growing({'pull': const MoreReps(step: 1, top: 12)}));
        final workout = done(
          'w1',
          start: DateTime.utc(2026, 10, 5),
          exercises: [
            {
              'id': 'we-${ids++}',
              'exercise': pullUp,
              'sets': [
                for (final _ in [1, 2])
                  logged(
                    reps: 8,
                    target: const {
                      'reps': {'min': 8, 'max': 8},
                    },
                  ),
              ],
            },
          ],
        );
        local.workouts['p1'] = [workout];

        final [move] = await programs.grow(workout);
        expect((move.before, move.step), (null, const Grow(1)));
        expect(programs.currentBasesOf('p1')['pull']?.value, 1);
      });

      test('a weight rule on assisted work takes help away (heart-api#563)', () async {
        const dip = {'id': 'dip', 'name': 'Assisted dip', 'category': 'Assisted Body Weight', 'target': 'Chest'};
        await follow(growing({'dip': const AddWeight(step: 2.5)}), bases: [base(20, exerciseId: 'dip')]);
        final workout = done(
          'w1',
          start: DateTime.utc(2026, 10, 5),
          exercises: [
            {
              'id': 'we-${ids++}',
              'exercise': dip,
              'sets': [
                logged(
                  reps: 8,
                  weight: 20,
                  target: const {
                    'reps': {'min': 8, 'max': 8},
                  },
                ),
              ],
            },
          ],
        );
        local.workouts['p1'] = [workout];

        final [move] = await programs.grow(workout);
        expect(move.step, const Grow(17.5));
      });

      test('ratings given later never cut, and a rule that reads none moves nothing', () async {
        await follow(growing({'squat': const RangeThenWeight(step: 2.5)}), bases: [base(100)]);
        final workout = session('w1', DateTime.utc(2026, 10, 5), [rated(5, rpe: 8)]);
        local.workouts['p1'] = [workout];

        expect(await programs.rateHeld(workout), isEmpty);
      });
    });

    group('a workout a coach logged (#560)', () {
      Workout loggedBy(String coach, String id, {required DateTime start}) {
        return Workout.fromJson({
          ...done(
            id,
            start: start,
            exercises: [
              squats([5, 5, 5], weight: 105),
            ],
          ).toMap(),
          'loggedBy': coach,
          'loggedByName': 'Whiskers',
        });
      }

      test('moves the program as a finish of their own would, once', () async {
        await follow(growing({'squat': const AddWeight(step: 5)}), bases: [base(100)]);
        final workout = loggedBy('whiskers', 'w1', start: DateTime.utc(2026, 10, 5));

        await programs.growLogged([workout], sessionOf: session);
        await programs.growLogged([workout], sessionOf: session);

        final moved = programs.basesOf('p1').where((each) => each.workoutId == 'w1');
        expect(moved, hasLength(1), reason: 'once, however often it is asked');
        expect(programs.currentBasesOf('p1')['squat'], moved.single);
      });

      test('a program not shown moves nothing, and grows once shown (#593)', () async {
        await follow(growing({'squat': const AddWeight(step: 5)}), bases: [base(100)]);
        final workout = loggedBy('whiskers', 'w1', start: DateTime.utc(2026, 10, 5));

        // the user's own program, with Programs off
        await programs.growLogged([workout], sessionOf: session, shown: (_) => false);
        expect(programs.basesOf('p1').where((each) => each.workoutId == 'w1'), isEmpty);
        expect(programs.grownBy('w1'), isNull, reason: 'not remembered as grown');

        await programs.growLogged([workout], sessionOf: session, shown: (_) => true);
        expect(programs.basesOf('p1').where((each) => each.workoutId == 'w1'), hasLength(1));
      });

      test('a session logged after the fact moves it once, and not once something moved it since (#737)', () async {
        await follow(
          growing({'squat': const AddWeight(step: 5)}),
          bases: [base(100, at: DateTime.utc(2026, 10, 2))],
        );
        Workout past(String id, DateTime start) => done(
          id,
          start: start,
          exercises: [
            squats([5, 5, 5], weight: 105),
          ],
        );
        final mine = past('mine', DateTime.utc(2026, 10, 5));

        await programs.growPast(mine, among: const []);
        await programs.growPast(mine, among: const []);
        expect(programs.basesOf('p1').where((each) => each.workoutId == 'mine'), hasLength(1));

        // older than that one, whose growth counts from when it was
        await programs.growPast(past('older', DateTime.utc(2026, 10, 4)), among: [mine]);
        expect(programs.basesOf('p1').where((each) => each.workoutId == 'older'), isEmpty);
        // newer, though that one's growth was only written now
        await programs.growPast(past('newer', DateTime.utc(2026, 10, 7)), among: [mine]);
        expect(programs.basesOf('p1').where((each) => each.workoutId == 'newer'), hasLength(1));
      });

      test('two days filled in one after the other: the second starts where the first left it (#737)', () async {
        await follow(growing({'squat': const AddWeight(step: 5)}), bases: [base(100)]);
        final monday = done(
          'monday',
          start: DateTime.utc(2026, 10, 5),
          exercises: [
            squats([5, 5, 5]),
          ],
        );
        final tuesday = DateTime.utc(2026, 10, 6);
        await programs.growPast(monday, among: const []);
        // written now, weeks after either
        expect(programs.currentBasesOf('p1')['squat']?.value, 105);

        final planned = planProgramSession(
          Template.fromJson({
            'id': 's1',
            'name': 'Day A',
            'order': 0,
            'programId': 'p1',
            'exercises': [
              squats([5], id: 'slot'),
            ],
          }),
          program: programs.lookup('p1')!,
          marks: const [],
          actions: programs.actionsOf('p1'),
          bases: programs.basesOf('p1'),
          now: DateTime.utc(2026, 10, 20),
          at: tuesday,
          starts: startsOf([monday]),
          round: (_, kg) => kg,
        );
        expect(
          switch (planned.plan?.plan['exercises']) {
            [{'base': final num base}] => base,
            _ => null,
          },
          105,
        );
      });

      test('misses on days filled in after a growth still add up to a cut (#737)', () async {
        await follow(
          growing({'squat': const AddWeight(step: 5, miss: MissRule(after: 2, cut: 0.1))}),
          bases: [base(100)],
        );
        Workout on(String id, int day, List<int> reps, num weight) {
          final workout = done(
            id,
            start: DateTime.utc(2026, 10, day),
            exercises: [squats(reps, weight: weight)],
          );
          (local.workouts['p1'] ??= []).add(workout);
          return workout;
        }

        final monday = on('monday', 5, [5, 5, 5], 100);
        await programs.growPast(monday, among: const []);
        final tuesday = on('tuesday', 6, [3, 3, 3], 105);
        await programs.growPast(tuesday, among: [monday]);
        expect(programs.currentBasesOf('p1')['squat']?.value, 105);
        final thursday = on('thursday', 8, [3, 3, 3], 105);
        final moves = await programs.growPast(thursday, among: [monday, tuesday]);
        expect(moves.single.step, isA<Cut>());
      });

      test('a session logged after the fact is laid out as it stood then (#737)', () async {
        await follow(
          growing({'squat': const AddWeight(step: 5)}),
          bases: [
            base(100, at: DateTime.utc(2026, 10, 2)),
            base(120, at: DateTime.utc(2026, 10, 20)),
          ],
        );
        final day = Template.fromJson({
          'id': 's1',
          'name': 'Day A',
          'order': 0,
          'programId': 'p1',
          'exercises': [
            {
              'id': 'slot',
              'exercise': squat,
              'sets': [
                {
                  'id': 'ts1',
                  'target': {
                    'reps': {'min': 5, 'max': 5},
                    'weight': {'percent': 100},
                  },
                },
              ],
            },
          ],
        });
        num? baseThen(DateTime? at) {
          final planned = programs.plan(
            day,
            now: DateTime.utc(2026, 10, 25),
            at: at,
            firstWeekday: 1,
            round: (_, kg) => kg,
          );
          return switch (planned.plan?.plan['exercises']) {
            [{'base': final num base}] => base,
            _ => null,
          };
        }

        expect(baseThen(null), 120);
        expect(baseThen(DateTime.utc(2026, 10, 10)), 100);
      });

      test("one of their own, or one older than the program's last move, moves nothing", () async {
        await follow(
          growing({'squat': const AddWeight(step: 5)}),
          bases: [base(100, at: DateTime.utc(2026, 10, 6))],
        );

        await programs.growLogged(
          [
            loggedBy(uid, 'mine', start: DateTime.utc(2026, 10, 7)),
            loggedBy('whiskers', 'old', start: DateTime.utc(2026, 10, 5)),
          ],
          sessionOf: session,
        );

        expect(programs.currentBasesOf('p1')['squat']?.value, 100);
      });

      test("a later session still moves it after an earlier one's growth was written days on", () async {
        await follow(growing({'squat': const AddWeight(step: 5)}), bases: [base(100)]);
        final monday = loggedBy('whiskers', 'monday', start: DateTime.utc(2026, 10, 5));
        final tuesday = loggedBy('whiskers', 'tuesday', start: DateTime.utc(2026, 10, 6));

        // Monday's is grown on Wednesday, this device's clock on the base;
        // Tuesday's arrives after that
        await programs.growLogged([monday], sessionOf: session);
        await programs.growLogged([monday, tuesday], sessionOf: session);

        expect(programs.basesOf('p1').where((each) => each.workoutId == 'tuesday'), hasLength(1));
      });

      test('coming back, what another device moved since is read first', () async {
        await follow(growing({'squat': const AddWeight(step: 5)}), bases: [base(100)]);
        // the user's own edit by hand, on another device, after the session
        remote.bases['p1'] = [base(100), base(90, slot: 'by hand', at: DateTime.utc(2026, 10, 7))];
        remote.calls.clear();

        await programs.growLogged(
          [loggedBy('whiskers', 'w1', start: DateTime.utc(2026, 10, 5))],
          sessionOf: session,
          reread: true,
        );

        expect(remote.calls, contains('getProgramBases p1'));
        expect(programs.basesOf('p1').where((each) => each.workoutId == 'w1'), isEmpty);
      });

      test('coming back, what pullCoached just read is not read again (#660)', () async {
        await follow(growing({'squat': const AddWeight(step: 5)}), bases: [base(100)]);
        await programs.pull('p1');
        remote.calls.clear();

        await programs.growLogged(
          [loggedBy('whiskers', 'w1', start: DateTime.utc(2026, 10, 5))],
          sessionOf: session,
          reread: true,
        );

        expect(remote.calls, isNot(contains('getProgramBases p1')));
      });

      test('one logged from a session not read here yet waits for it, and the ones after it too', () async {
        await follow(growing({'squat': const AddWeight(step: 5)}), bases: [base(100)]);
        final first = loggedBy('whiskers', 'w1', start: DateTime.utc(2026, 10, 5));
        final second = loggedBy('whiskers', 'w2', start: DateTime.utc(2026, 10, 6));

        await programs.growLogged([first, second], sessionOf: (_) => null);

        expect(programs.basesOf('p1').where((each) => each.workoutId != null), isEmpty);
        expect(programs.grownBy('w1'), isNull, reason: 'not remembered as grown');

        await programs.growLogged([first, second], sessionOf: session);

        expect(programs.basesOf('p1').map((each) => each.workoutId).nonNulls, unorderedEquals(['w1', 'w2']));
      });
    });

    test("a lift's first session sets its first base, when nothing set one before", () async {
      // Full body, three days: no test week, so nothing ever set one, and the
      // rule held every session after (#F34)
      await follow(growing({'squat': const AddWeight(step: 5)}));
      final workout = done(
        'w1',
        start: DateTime.utc(2026, 10, 5),
        exercises: [
          squats([5, 5, 5], weight: 65),
        ],
      );

      final [move] = await programs.grow(workout);

      expect((move.step, move.before), (const Grow(65), null));
      expect((move.base?.value, move.base?.workoutId), (65, 'w1'));
      expect(programs.currentBasesOf('p1')['squat']?.value, 65);
    });

    test('a session that makes every set grows the base, caused by the workout', () async {
      await follow(growing({'squat': const AddWeight(step: 2.5)}), bases: [base(100)]);
      final workout = done(
        'w1',
        start: DateTime.utc(2026, 10, 5),
        exercises: [
          squats([5, 5]),
        ],
      );

      final [move] = await programs.grow(workout);

      expect((move.step, move.before), (const Grow(102.5), 100));
      expect((move.base?.value, move.base?.workoutId), (102.5, 'w1'));
      expect(programs.currentBasesOf('p1')['squat']?.value, 102.5);
    });

    test('a third miss in a row cuts; the streak is read from the sessions since the base', () async {
      await follow(growing({'squat': const AddWeight(step: 2.5)}), bases: [base(100)]);
      local.workouts['p1'] = [
        // before the base: judged against another, so it counts for nothing
        done(
          'w0',
          start: DateTime.utc(2026, 9, 28),
          exercises: [
            squats([3, 3]),
          ],
        ),
        done(
          'w1',
          start: DateTime.utc(2026, 10, 2),
          exercises: [
            squats([5, 3]),
          ],
        ),
        done(
          'w2',
          start: DateTime.utc(2026, 10, 4),
          exercises: [
            squats([5, 4]),
          ],
        ),
      ];

      final [move] = await programs.grow(
        done(
          'w3',
          start: DateTime.utc(2026, 10, 6),
          exercises: [
            squats([5, 2]),
          ],
        ),
      );

      expect(move.step, const Cut(90));
      expect(programs.currentBasesOf('p1')['squat']?.value, 90);
    });

    test('a miss short of a cut is said, and writes nothing', () async {
      await follow(growing({'squat': const AddWeight(step: 2.5)}), bases: [base(100)]);

      final [move] = await programs.grow(
        done(
          'w1',
          start: DateTime.utc(2026, 10, 5),
          exercises: [
            squats([5, 3]),
          ],
        ),
      );

      expect((move.step, move.cutAfter, move.base), (const Missed(1), 3, null));
      expect(programs.basesOf('p1'), hasLength(1));
    });

    test('in a lighter cycle nothing moves', () async {
      await follow(growing({'squat': const AddWeight(step: 2.5)}), bases: [base(100)]);
      await programs.act(programs.lookup('p1')!, .lighter, at: DateTime.utc(2026, 10, 3));

      final moves = await programs.grow(
        done(
          'w1',
          start: DateTime.utc(2026, 10, 5),
          exercises: [
            squats([5, 5]),
          ],
        ),
      );

      expect(moves, isEmpty);
    });

    test('once per workout, and never for one something was already written for', () async {
      await follow(growing({'squat': const AddWeight(step: 2.5)}), bases: [base(100)]);
      final workout = done(
        'w1',
        start: DateTime.utc(2026, 10, 5),
        exercises: [
          squats([5, 5]),
        ],
      );

      await programs.grow(workout);
      await programs.grow(workout);
      expect(programs.basesOf('p1'), hasLength(2));

      // the same finish, replayed on a relaunch
      final again = relaunch();
      local.programs[uid] = [programs.lookup('p1')!];
      await again.init();
      expect(await again.grow(workout), isEmpty);
      expect(local.bases, hasLength(2));
    });

    test("a ladder climbs: the advance, the rule's key and the sessions move; Keep takes all three back", () async {
      final swaps = <(String, String, String)>[];
      programs = Programs(
        service: local,
        remoteService: remote,
        templates: templates,
        remote: access,
        onError: (error, {stacktrace}) => errors.add(error),
        onAdvance: (sessions, {required from, required to}) async => swaps.add((sessions.join(','), from, to)),
      )..userId = uid;
      await follow(
        growing({
          'wall': const Ladder(rungs: ['wall', 'incline'], top: 12, bottom: 8),
        }),
      );

      final moves = await programs.grow(
        done(
          'w1',
          start: DateTime.utc(2026, 10, 5),
          exercises: [
            {
              'id': 'we1',
              'exercise': wall,
              'sets': [logged(reps: 12), logged(reps: 12)],
            },
          ],
        ),
      );

      expect(errors, isEmpty);
      final [move] = moves;
      expect(move.step, const Advance('incline'));
      expect((move.action?.from, move.action?.to, move.action?.workoutId), ('wall', 'incline', 'w1'));
      expect(programs.lookup('p1')!.rules.keys, ['incline']);
      expect(swaps.single, ('s1', 'wall', 'incline'));

      await programs.keep(move);

      expect(programs.actionsOf('p1'), isEmpty);
      expect(programs.lookup('p1')!.rules.keys, ['wall']);
      expect(swaps.last, ('s1', 'incline', 'wall'));
    });

    test('a replace in the program moves the rule and the sessions, and leaves the bases (#354)', () async {
      final swaps = <(String, String, String)>[];
      programs = Programs(
        service: local,
        remoteService: remote,
        templates: templates,
        remote: access,
        onError: (error, {stacktrace}) => errors.add(error),
        onAdvance: (sessions, {required from, required to}) async => swaps.add((sessions.join(','), from, to)),
      )..userId = uid;
      await follow(growing({'squat': const AddWeight(step: 2.5)}), bases: [base(100)]);

      await programs.replaceExercise(programs.lookup('p1')!, from: 'squat', to: 'front-squat');

      expect(errors, isEmpty);
      expect(programs.lookup('p1')!.rules.keys, ['front-squat']);
      expect(swaps.single, ('s1', 'squat', 'front-squat'));
      expect(programs.currentBasesOf('p1').keys, ['squat']);
    });

    test('a test session sets training maxes, judged against no rule, and Keep takes one back', () async {
      await follow(growing({'squat': const AddWeight(step: 5)}, tests: {'s1': const ProgramTest()}));

      // 100 × 5: an estimated 112.5, 90% of it 101.25, down to 100 on 5s
      final [move] = await programs.grow(
        done(
          'w1',
          start: DateTime.utc(2026, 10, 5),
          exercises: [
            squats([5]),
          ],
        ),
      );

      expect((move.isTest, move.step), (true, const Grow(100)));
      expect(programs.currentBasesOf('p1')['squat']?.value, 100);

      await programs.keep(move);

      expect(programs.basesOf('p1'), isEmpty);
    });

    test('a lift the program keeps two bases for grows each by its own occurrence', () async {
      await follow(
        growing({'squat': const AddWeight(step: 2.5)}),
        bases: [
          base(100, slot: 'heavy'),
          base(70, slot: 'light'),
        ],
      );
      final session = Template.fromJson({
        'id': 's1',
        'name': 'Squat twice',
        'order': 0,
        'programId': 'p1',
        'exercises': [
          {
            'id': 'heavy',
            'exercise': squat,
            'sets': [logged(done: false, target: fives)],
          },
          {
            'id': 'light',
            'exercise': squat,
            'sets': [logged(done: false, target: fives)],
          },
        ],
      });

      final moves = await programs.grow(
        done(
          'w1',
          start: DateTime.utc(2026, 10, 5),
          exercises: [
            squats([5, 5]),
            squats([5, 3], weight: 70),
          ],
        ),
        session: session,
      );

      expect(moves.map((move) => (move.slot, move.step)), [('heavy', const Grow(102.5)), ('light', const Missed(1))]);
      expect(programs.currentBasesOf('p1')['heavy']?.value, 102.5);
      expect(programs.currentBasesOf('p1')['light']?.value, 70);
    });

    test('a skipped first occurrence leaves its slot alone: the second grows its own base', () async {
      await follow(
        growing({'squat': const AddWeight(step: 2.5)}),
        bases: [
          base(100, slot: 'heavy'),
          base(70, slot: 'light'),
        ],
      );
      final session = Template.fromJson({
        'id': 's1',
        'name': 'Squat twice',
        'order': 0,
        'programId': 'p1',
        'exercises': [
          {
            'id': 'heavy',
            'exercise': squat,
            'sets': [logged(done: false, target: fives)],
          },
          {
            'id': 'light',
            'exercise': squat,
            'sets': [logged(done: false, target: fives)],
          },
        ],
      });
      final workout = done(
        'w1',
        start: DateTime.utc(2026, 10, 5),
        exercises: [
          {
            'id': 'we-heavy',
            'exercise': squat,
            'sets': [logged(reps: 5, weight: 100, target: fives, done: false)],
          },
          squats([5, 5], weight: 70),
        ],
      );

      // read before the finish, which drops the occurrence nobody ticked
      final slots = slotsOf(workout, session);
      workout.removeEmptySets();
      final moves = await programs.grow(workout, session: session, slots: slots);

      expect(moves.map((move) => (move.slot, move.step)), [('light', const Grow(72.5))]);
      expect(programs.currentBasesOf('p1')['heavy']?.value, 100);
      expect(programs.currentBasesOf('p1')['light']?.value, 72.5);
    });

    test('a climb onto a lift with a rule of its own keeps both rules where they are', () async {
      programs = Programs(
        service: local,
        remoteService: remote,
        templates: templates,
        remote: access,
        onError: (error, {stacktrace}) => errors.add(error),
        onAdvance: (sessions, {required from, required to}) async {},
      )..userId = uid;
      await follow(
        growing({
          'wall': const Ladder(rungs: ['wall', 'incline'], top: 12, bottom: 8),
          'incline': const AddWeight(step: 2.5),
        }),
      );

      final [move] = await programs.grow(
        done(
          'w1',
          start: DateTime.utc(2026, 10, 5),
          exercises: [
            {
              'id': 'we1',
              'exercise': wall,
              'sets': [logged(reps: 12), logged(reps: 12)],
            },
          ],
        ),
      );

      expect(move.step, const Advance('incline'));
      final rules = programs.lookup('p1')!.rules;
      expect(rules.keys, unorderedEquals(['wall', 'incline']));
      expect(rules['incline'], const AddWeight(step: 2.5));

      await programs.keep(move);

      expect(programs.lookup('p1')!.rules['incline'], const AddWeight(step: 2.5));
      expect(programs.lookup('p1')!.rules['wall'], isA<Ladder>());
    });

    test('a move that fails to write leaves the others reported, Keep and all', () async {
      programs = Programs(
        service: local,
        remoteService: remote,
        templates: templates,
        remote: access,
        onError: (error, {stacktrace}) => errors.add(error),
        onAdvance: (sessions, {required from, required to}) async => throw StateError('no sessions'),
      )..userId = uid;
      await follow(
        growing({
          'wall': const Ladder(rungs: ['wall', 'incline'], top: 12, bottom: 8),
          'squat': const AddWeight(step: 2.5),
        }),
        bases: [base(100)],
      );

      final moves = await programs.grow(
        done(
          'w1',
          start: DateTime.utc(2026, 10, 5),
          exercises: [
            {
              'id': 'we1',
              'exercise': wall,
              'sets': [logged(reps: 12), logged(reps: 12)],
            },
            squats([5, 5]),
          ],
        ),
      );

      expect(errors, [isA<StateError>()]);
      final [move] = moves;
      expect((move.exerciseId, move.base?.value), ('squat', 102.5));
    });

    test('a growth that could not run is run again when asked again', () async {
      await follow(growing({'squat': const AddWeight(step: 2.5)}), bases: [base(100)]);
      final workout = done(
        'w1',
        start: DateTime.utc(2026, 10, 5),
        exercises: [
          squats([5, 5]),
        ],
      );

      local.marksFail = StateError('mirror locked');
      expect(await programs.grow(workout), isEmpty);
      local.marksFail = null;

      final [move] = await programs.grow(workout);
      expect(move.base?.value, 102.5);
    });
  });

  group('not today (#312)', () {
    final now = DateTime.utc(2026, 10, 7, 12);

    Future<Program> following() async {
      local.programs[uid] = [program()];
      remote.programs = [program()];
      await programs.init();
      return programs.lookup('p1')!;
    }

    test('a skip sets the session aside: done in the cycle, the next one up, and sent', () async {
      final followed = await following();

      final skip = await programs.skip(followed, session: 's1', at: DateTime.utc(2026, 10, 7, 8));

      final position = programs.position(followed, now: now, firstWeekday: DateTime.monday);
      expect(position.done, {'s1'});
      expect((position.next, position.thisWeek), ('s2', 0));
      expect(programs.skipsOf('p1').map((each) => each.id), [skip.id]);
      expect(local.skips.single.templateId, 's1');
      expect(remote.calls, contains('replaySkip ${skip.id}'));
      expect(local.owed, isEmpty);
      expect(programs.skippedIn(followed, position), {'s1'});
      expect(programs.skips.map((each) => each.id), [skip.id]);
    });

    test('a session done after a skip of it is done, not skipped', () async {
      final followed = await following();
      await programs.skip(followed, session: 's1', at: DateTime.utc(2026, 10, 6, 8));
      local.marks['p1'] = [ProgramMark(templateId: 's1', at: DateTime.utc(2026, 10, 7, 8), isWorkout: true)];
      await programs.refreshMarks();

      final position = programs.position(followed, now: now, firstWeekday: DateTime.monday);

      expect(position.done, {'s1'});
      expect(programs.skippedIn(followed, position), isEmpty);
    });

    test('a skip the server never heard of is owed, and the next launch sends it', () async {
      final followed = await following();
      remote.failing = true;

      // on the day the position is read, in the week it reads: one taken on
      // the real clock opens a later week, which fills (heart_models, from
      // 2026-12-15) and is still owed a place
      final skip = await programs.skip(followed, session: 's1', at: DateTime.utc(2026, 10, 7, 8));
      expect(local.owed.map((each) => (each.row, each.id)), [(ProgramRow.skip, skip.id)]);

      remote.failing = false;
      final next = relaunch();
      await next.init();

      expect(remote.skips.map((each) => each.id), [skip.id]);
      expect(local.owed, isEmpty);
      expect(next.position(next.lookup('p1')!, now: now, firstWeekday: DateTime.monday).done, {'s1'});
    });

    test('taking it back makes the session due again, there and here', () async {
      final followed = await following();
      final skip = await programs.skip(followed, session: 's1');

      await programs.unskip(skip);

      expect(programs.position(followed, now: now, firstWeekday: DateTime.monday).next, 's1');
      expect(local.skips, isEmpty);
      expect(programs.skipsOf('p1'), isEmpty);
      expect(remote.calls, contains('deleteSkip ${skip.id}'));
    });

    test("the server's skips replace the mirror's, but for one still owed", () async {
      local.skips.add(TrainingSkip(id: 'gone', at: DateTime.utc(2026, 10, 2), templateId: 's2', programId: 'p1'));
      remote.skips = [TrainingSkip(id: 'theirs', at: DateTime.utc(2026, 10, 3), templateId: 's2', programId: 'p1')];
      final followed = await following();
      remote.failing = true;
      final mine = await programs.skip(followed, session: 's1');

      remote.failing = false;
      final next = relaunch();
      remote.failing = true;
      await next.init();
      expect(local.skips.map((each) => each.id), containsAll(['theirs', mine.id]));
      expect(local.skips.map((each) => each.id), isNot(contains('gone')));
    });

    test('deleting the program leaves a skip it never sent still owed', () async {
      final followed = await following();
      remote.failing = true;
      final skip = await programs.skip(followed, session: 's1');

      await programs.delete(followed, keepTemplates: true);
      await programs.sending;

      expect(local.owed.map((each) => (each.row, each.id)), contains((ProgramRow.skip, skip.id)));
    });

    test('a skip outlives its deleted program: History still lists it, program-less', () async {
      final followed = await following();
      final skip = await programs.skip(followed, session: 's1');

      await programs.delete(followed, keepTemplates: true);
      await programs.sending;

      expect(programs.skipsOf('p1'), isEmpty);
      final [kept] = programs.skips;
      expect((kept.id, kept.templateId, kept.programId), (skip.id, 's1', null));
    });

    test('a plain day set aside is sent, listed, and owed when the network is down', () async {
      await following();

      final day = await programs.skipDay(at: DateTime.utc(2026, 10, 7, 8));
      expect((day.programId, day.templateId, day.reason), (null, null, null));
      expect(day.isDay, isTrue);
      expect(programs.skips.map((each) => each.id), [day.id]);
      expect(remote.calls, contains('replaySkip ${day.id}'));
      expect(local.owed, isEmpty);

      remote.failing = true;
      final offline = await programs.skipDay();
      expect(local.owed.map((each) => (each.row, each.id)), [(ProgramRow.skip, offline.id)]);

      remote.failing = false;
      final next = relaunch();
      await next.init();
      expect(remote.skips.map((each) => each.id), contains(offline.id));
      expect(local.owed, isEmpty);
      // the moment, a reason and a session go up; nothing else does — what
      // Health says about the day is never part of a skip
      for (final sent in remote.skips) {
        expect(sent.toMap().keys, everyElement(isIn({'id', 'at', 'reason', 'weather', 'templateId', 'programId'})));
      }
    });

    test('taking a plain day back deletes it there and here', () async {
      await following();
      final day = await programs.skipDay();

      await programs.unskip(day);

      expect(programs.skips, isEmpty);
      expect(local.skips, isEmpty);
      expect(remote.calls, contains('deleteSkip ${day.id}'));
    });

    test('a reason comes as the same moment under a new id, and the first goes', () async {
      final followed = await following();
      final skip = await programs.skip(followed, session: 's1', at: DateTime.utc(2026, 10, 7, 8));

      final given = await programs.giveReason(skip, .justNo);

      expect(given.id, isNot(skip.id));
      expect((given.at, given.reason, given.templateId, given.programId), (skip.at, 'just_no', 's1', 'p1'));
      expect(programs.skipsOf('p1').map((each) => each.id), [given.id]);
      expect(remote.calls, containsAllInOrder(['deleteSkip ${skip.id}', 'replaySkip ${given.id}']));
      // the session is still set aside: the reason changed nothing else
      expect(programs.position(followed, now: now, firstWeekday: DateTime.monday).done, {'s1'});
      expect(SkipReason.of(given.reason), SkipReason.justNo);
    });

    test('whoever keeps what the day looked like is told of each skip as it is made', () async {
      final followed = await following();
      final told = <String>[];
      programs.onSkipped = (skip, userId) async => told.add('skipped ${skip.id} $userId');
      programs.onUnskipped = (id) async => told.add('unskipped $id');
      programs.onSkipReplaced = (from, to) async => told.add('replaced $from $to');
      // told before the server is asked: the moment is the skip's, not the answer's
      remote.failing = true;

      final skip = await programs.skip(followed, session: 's1');
      final day = await programs.skipDay();
      expect(told, ['skipped ${skip.id} ${programs.userId}', 'skipped ${day.id} ${programs.userId}']);

      // a reason is the same skip again: moved, neither taken back nor taken anew
      told.clear();
      final given = await programs.giveReason(day, .tired);
      expect(told, ['replaced ${day.id} ${given.id}']);

      told.clear();
      await programs.unskip(given);
      expect(told, ['unskipped ${given.id}']);
    });

    test("a program-less skip, the mirror's and the server's, is listed", () async {
      final orphan = TrainingSkip(id: 'orphan', at: DateTime.utc(2026, 10, 2), templateId: 's2');
      local.skips.add(orphan);
      remote.skips = [orphan];
      await following();

      expect(programs.skips.map((each) => each.id), contains('orphan'));
    });
  });

  test('signing out forgets every program', () async {
    local.programs[uid] = [program()];
    await programs.init();

    programs.onSignOut();

    expect(programs.all, isEmpty);
    expect((programs.userId, programs.hasLoaded), (null, false));
  });
}

class _Local implements LocalProgramService {
  final programs = <String, List<Program>>{};
  final marks = <String, List<ProgramMark>>{};
  final actions = <ProgramAction>[];
  final bases = <ProgramBase>[];
  final deleted = <(String, bool)>[];

  @override
  Future<List<Program>> getPrograms(String userId) async => [...?programs[userId]];

  @override
  Future<void> storePrograms(Iterable<Program> programs, String userId) async {
    this.programs[userId] = [...programs];
  }

  @override
  Future<void> storeProgram(Program program, String userId) async {
    final held = programs.putIfAbsent(userId, () => [])..removeWhere((each) => each.id == program.id);
    held.add(program);
  }

  @override
  Future<void> deleteProgram(String programId, {required bool keepTemplates}) async {
    deleted.add((programId, keepTemplates));
    for (final held in programs.values) {
      held.removeWhere((each) => each.id == programId);
    }
  }

  Object? marksFail;

  @override
  Future<List<ProgramMark>> getProgramMarks(String userId, String programId) async {
    if (marksFail case final Object error) throw error;
    return [
      ...?marks[programId],
      for (final skip in skips)
        if (skip.programId == programId) ProgramMark.skip(skip),
    ];
  }

  final skips = <TrainingSkip>[];

  @override
  Future<List<TrainingSkip>> getSkips(String userId) async => [...skips];

  @override
  Future<void> storeSkips(Iterable<TrainingSkip> skips, String userId) async {
    this.skips
      ..clear()
      ..addAll(skips);
  }

  @override
  Future<void> storeSkip(TrainingSkip skip, String userId) async {
    skips
      ..removeWhere((each) => each.id == skip.id)
      ..add(skip);
  }

  @override
  Future<void> deleteSkip(String skipId) async => skips.removeWhere((each) => each.id == skipId);

  final workouts = <String, List<Workout>>{};

  @override
  Future<List<Workout>> getProgramWorkouts(String userId, String programId) async => [...?workouts[programId]];

  @override
  Future<List<ProgramAction>> getProgramActions(String userId, {String? programId}) async {
    return [
      for (final action in actions)
        if (programId == null || action.programId == programId) action,
    ];
  }

  @override
  Future<void> storeProgramActions(String programId, Iterable<ProgramAction> actions) async {
    this.actions
      ..removeWhere((each) => each.programId == programId)
      ..addAll(actions);
  }

  @override
  Future<void> storeProgramAction(ProgramAction action) async {
    actions
      ..removeWhere((each) => each.id == action.id)
      ..add(action);
  }

  @override
  Future<void> deleteProgramAction(String actionId) async {
    actions.removeWhere((each) => each.id == actionId);
    bases.removeWhere((each) => each.actionId == actionId);
  }

  @override
  Future<List<ProgramBase>> getProgramBases(String userId, {String? programId}) async {
    return [
      for (final base in bases)
        if (programId == null || base.programId == programId) base,
    ];
  }

  @override
  Future<void> storeProgramBases(String programId, Iterable<ProgramBase> bases) async {
    this.bases
      ..removeWhere((each) => each.programId == programId)
      ..addAll(bases);
  }

  @override
  Future<void> storeProgramBase(ProgramBase base) async {
    bases
      ..removeWhere((each) => each.id == base.id)
      ..add(base);
  }

  @override
  Future<void> deleteProgramBase(String baseId) async => bases.removeWhere((each) => each.id == baseId);

  /// Each account's place in the server's program history.
  final cursors = <String, String>{};

  @override
  Future<String?> getProgramHistoryCursor(String userId) async => cursors[userId];

  @override
  Future<void> storeProgramHistoryCursor(String userId, String? cursor) async {
    switch (cursor) {
      case final String cursor:
        cursors[userId] = cursor;
      case null:
        cursors.remove(userId);
    }
  }

  final owed = <ProgramOwed>[];

  @override
  Future<List<ProgramOwed>> getProgramsOwed(String userId) async => [...owed];

  @override
  Future<void> owePrograms(String userId, ProgramOwed owed) async {
    this.owed
      ..removeWhere((each) => (each.row, each.id) == (owed.row, owed.id))
      ..add(owed);
  }

  @override
  Future<void> settleProgram(ProgramRow row, String id) async {
    owed.removeWhere((each) => (each.row, each.id) == (row, id));
  }
}

class _Remote implements RemoteProgramService {
  final calls = <String>[];
  var programs = <Program>[];
  final actions = <String, List<ProgramAction>>{};
  final bases = <String, List<ProgramBase>>{};
  bool failing = false;

  /// A code every call is refused with.
  String? refusing;
  ProgramBase Function(ProgramBase)? baseAnswer;

  /// What the server's create answers with; the program as sent by default.
  Program Function(Program)? programAnswer;

  /// Templates whose filing under a program fails.
  final failingFilings = <String>{};

  void _call(String call) {
    _note(call);
    if (failures[call] case final List<Object> pending when pending.isNotEmpty) throw pending.removeAt(0);
  }

  void _note(String call) {
    calls.add(call);
    if (failing) throw {'error': 'unavailable'};
    if (refusing case final String code) throw refusedAs({'code': code});
  }

  /// What each call throws before it answers, one per ask: for a read, a
  /// throttled one is the server's `429 rate_limited` (#660, #681).
  final failures = <String, List<Object>>{};

  /// Holds a program's create open until it completes (#917).
  Completer<void>? replaying;

  /// A program's create, or its delete, gets no answer (#917).
  bool replayOffline = false;

  /// What a program's create throws, an answer of the server's (#917).
  Object? replayFailure;

  /// The sessions each create carried.
  final replayed = <List<Template>>[];

  /// Each template filed or unfiled, as sent (#917).
  final filed = <Template>[];
  bool deleteOffline = false;

  /// Holds program reads open until it completes, to count them: every one,
  /// or those [holds] names.
  Completer<void>? holding;
  bool Function(String call)? holds;
  var inFlight = 0;
  var peak = 0;

  Future<void> _read(String call) async {
    _note(call);
    inFlight++;
    peak = max(peak, inFlight);
    try {
      if (holds?.call(call) ?? true) await holding?.future;
    } finally {
      inFlight--;
    }
    if (failures[call] case final List<Object> pending when pending.isNotEmpty) throw pending.removeAt(0);
  }

  @override
  Future<List<Program>> getPrograms() async {
    _call('getPrograms');
    return programs;
  }

  @override
  Future<Program> getProgram(String programId) async {
    await _read('getProgram $programId');
    return programs.firstWhere((each) => each.id == programId);
  }

  @override
  Future<Replayed<Program>> replayProgram(Program program, {required Iterable<Template> sessions}) async {
    _call('replayProgram ${program.id} ${sessions.map((each) => each.id).join(',')}');
    await replaying?.future;
    if (replayOffline) throw Exception('Connection failed');
    if (replayFailure case final Object error) throw error;
    replayed.add([...sessions]);
    final row = programAnswer?.call(program) ?? program;
    programs = [...programs.where((each) => each.id != program.id), row];
    return (row: row, created: true);
  }

  /// A coach's copy's fields as the server holds them: the revision an edit
  /// has to start from, or the coach changed them first.
  final revisions = <String, int>{};

  /// Each coach's copy edit as sent: the revision it started from, its name.
  final edits = <(int?, String?)>[];

  /// Holds the next edit's answer, the server having taken it, until it
  /// completes (#917).
  Completer<void>? editing;

  @override
  Future<Program> editProgram(Program program, {int? baseRevision, String? changeId}) async {
    edits.add((baseRevision, changeId));
    _call('editProgram ${program.id}');
    if (revisions[program.id] case final int current when baseRevision != null) {
      if (baseRevision != current) throw refusedAs({'code': 'program_changed', 'revision': current});
      revisions[program.id!] = current + 1;
      if (editing case final held?) {
        editing = null;
        await held.future;
      }
      return Program.fromJson({...program.toMap(), 'revision': current + 1});
    }
    return program;
  }

  /// Each copy's history, oldest first, each change's cursor its id.
  final changes = <String, List<ProgramChange>>{};

  @override
  Future<({List<ProgramChange> items, String? cursor})> getProgramChanges(String programId, {String? since}) async {
    await _read('getProgramChanges $programId ${since ?? '-'}');
    final all = changes[programId] ?? const <ProgramChange>[];
    final after = switch (since) {
      final String since => all.skipWhile((each) => each.cursor != since).skip(1),
      null => all,
    };
    return (items: after.toList(), cursor: null);
  }

  @override
  Future<void> deleteProgram(String programId, {required bool keepTemplates}) async {
    _call('deleteProgram $programId $keepTemplates');
    if (deleteOffline) throw Exception('Connection failed');
    programs = [...programs.where((each) => each.id != programId)];
  }

  /// The programs whose history changed since the last read; a read without
  /// a cursor answers every program whatever this says.
  final moved = <String>{};
  var _cursors = 0;

  /// The pages a read answers instead, by the cursor asked from.
  ProgramHistoryChanges Function(String? since)? historyAnswer;

  ProgramHistoryOf historyOf(String programId) {
    return ProgramHistoryOf(programId: programId, actions: [...?actions[programId]], bases: [...?bases[programId]]);
  }

  @override
  Future<ProgramHistoryChanges> getProgramHistory({String? since}) async {
    await _read('getProgramHistory ${since ?? '-'}');
    if (historyAnswer case final answer?) return answer(since);
    final changed = [
      for (final id in programs.map((each) => each.id).nonNulls)
        if (since == null || moved.contains(id)) historyOf(id),
    ];
    moved.clear();
    return ProgramHistoryChanges(
      programs: changed,
      // nothing new answers the cursor it was asked from
      cursor: changed.isEmpty ? since : 'h${++_cursors}',
      hasMore: false,
    );
  }

  @override
  Future<List<ProgramAction>> getProgramActions(String programId) async {
    await _read('getProgramActions $programId');
    return [...?actions[programId]];
  }

  @override
  Future<Replayed<ProgramAction>> replayProgramAction(ProgramAction action) async {
    _call('replayProgramAction ${action.id}');
    actions.putIfAbsent(action.programId!, () => []).add(action);
    return (row: action, created: true);
  }

  @override
  Future<void> deleteProgramAction(String programId, String actionId) async {
    _call('deleteProgramAction $programId $actionId');
  }

  @override
  Future<List<ProgramBase>> getProgramBases(String programId) async {
    await _read('getProgramBases $programId');
    return [...?bases[programId]];
  }

  @override
  Future<Replayed<ProgramBase>> replayProgramBase(ProgramBase base) async {
    _call('replayProgramBase ${base.id}');
    return (row: baseAnswer?.call(base) ?? base, created: baseAnswer == null);
  }

  @override
  Future<void> deleteProgramBase(String programId, String baseId) async {
    _call('deleteProgramBase $programId $baseId');
  }

  var skips = <TrainingSkip>[];

  @override
  Future<List<TrainingSkip>> getSkips() async {
    _call('getSkips');
    return [...skips];
  }

  @override
  Future<Replayed<TrainingSkip>> replaySkip(TrainingSkip skip) async {
    _call('replaySkip ${skip.id}');
    skips = [...skips.where((each) => each.id != skip.id), skip];
    return (row: skip, created: true);
  }

  @override
  Future<void> deleteSkip(String skipId) async {
    _call('deleteSkip $skipId');
    skips = [...skips.where((each) => each.id != skipId)];
  }

  @override
  Future<void> startProgram(String programId) async => _call('startProgram $programId');

  @override
  Future<Template> setTemplateProgram(Template template, {required String? programId}) async {
    _call('setTemplateProgram ${template.id} $programId');
    filed.add(template);
    if (failingFilings.contains(template.id)) throw {'error': 'unavailable'};
    return Template.fromJson({...template.toMap(), 'programId': programId});
  }
}

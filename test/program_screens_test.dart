// Programs on the Workout tab (#345, #347, #348): the ask, the without state,
// the band, the program page and making one from a folder. The tab's pieces
// are private to the `workout.dart` library, so these drive the real app
// through the router, as `templates_test.dart` does.
import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/core/env/calendar.dart';
import 'package:heart/core/utils/program_calendar.dart';
import 'package:heart/core/utils/visual.dart' show actionSnackDuration;
import 'package:heart/presentation/navigation/router/router.dart';
import 'package:heart/presentation/widgets/exercises/exercises.dart' show GoEasyRow;
import 'package:heart/presentation/routes/workout/workout.dart' show ProgramPage;
import 'package:heart/presentation/widgets/feature_offer.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/program_progress.dart';
import 'package:heart_db/heart_db.dart' show SkipSnapshotRow;
import 'package:heart/presentation/widgets/workout/workout_detail.dart' show WorkoutDetailKeys, startingWorkout;
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

void main() {
  final bench = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
  const userId = 'u1';
  final folder = TemplateFolder(id: 'f1', name: 'Split');

  late MockLocalDatabase db;
  late MockApi api;
  late MockCdn cdn;

  Template template(String id, int order, String name, {String? programId}) {
    final draft = Template.empty(id: id, order: order, folder: folder)
      ..name = name
      ..add(bench);
    return Template.fromJson({...draft.toMap(), 'programId': ?programId});
  }

  final program = Program(
    id: 'p1',
    name: 'Split',
    perWeek: 3,
    weeks: 8,
    sessions: const ['t1', 't2'],
    createdAt: DateTime.utc(2026, 10, 1),
  );

  void answer(FeatureAnswer answer) {
    SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-programs': answer.name});
  }

  /// [program] on the device and on the server, with its two sessions filed
  /// in the folder.
  void withProgram() {
    when(db.getPrograms(userId)).thenAnswer((_) async => [program]);
    when(api.getPrograms()).thenAnswer((_) async => [program]);
    when(db.getTemplates(userId)).thenAnswer(
      (_) async => [template('t1', 0, 'Push', programId: 'p1'), template('t2', 1, 'Pull', programId: 'p1')],
    );
  }

  setUp(() {
    db = MockLocalDatabase();
    api = MockApi();
    cdn = MockCdn();
    stubStartup(db, api);
    when(db.startWorkout(any, any)).thenAnswer((_) async {});

    when(cdn.getSampleTemplates()).thenAnswer((_) async => <Template>[]);
    when(db.getTemplates(null)).thenAnswer((_) async => <Template>[]);
    when(db.getTemplates(userId)).thenAnswer((_) async => [template('t1', 0, 'Push'), template('t2', 1, 'Pull')]);
    when(api.getTemplates()).thenAnswer((_) async => null);
    when(db.getTemplateFolders(userId)).thenAnswer((_) async => [folder]);
    when(api.getFolders(userId: anyNamed('userId'))).thenAnswer((_) async => [folder]);
    when(db.storeTemplateFolders(any, userId: anyNamed('userId'))).thenAnswer((_) async {});
    when(db.storeTemplates(any, userId: anyNamed('userId'))).thenAnswer((_) async {});

    when(db.getPrograms(userId)).thenAnswer((_) async => <Program>[]);
    when(db.getProgramActions(userId, programId: anyNamed('programId'))).thenAnswer((_) async => []);
    when(db.getProgramBases(userId, programId: anyNamed('programId'))).thenAnswer((_) async => []);
    when(db.getProgramMarks(userId, any)).thenAnswer((_) async => []);
    when(db.storePrograms(any, any)).thenAnswer((_) async {});
    when(db.storeProgram(any, any)).thenAnswer((_) async {});
    when(db.storeProgramActions(any, any)).thenAnswer((_) async {});
    when(db.storeProgramBases(any, any)).thenAnswer((_) async {});
    when(db.storeProgramAction(any)).thenAnswer((_) async {});
    when(db.deleteProgramAction(any)).thenAnswer((_) async {});
    when(db.deleteProgram(any, keepTemplates: anyNamed('keepTemplates'))).thenAnswer((_) async {});
    when(api.getPrograms()).thenAnswer((_) async => <Program>[]);
    when(api.getProgramActions(any)).thenAnswer((_) async => []);
    when(api.getProgramBases(any)).thenAnswer((_) async => []);
    when(api.replayProgram(any, sessions: anyNamed('sessions'))).thenAnswer(
      (i) async => (row: i.positionalArguments.single as Program, created: true),
    );
    when(api.replayProgramAction(any)).thenAnswer(
      (i) async => (row: i.positionalArguments.single as ProgramAction, created: true),
    );
    when(api.deleteProgramAction(any, any)).thenAnswer((_) async {});
    when(api.editProgram(any)).thenAnswer((i) async => i.positionalArguments.single as Program);
    when(api.deleteProgram(any, keepTemplates: anyNamed('keepTemplates'))).thenAnswer((_) async {});
    when(db.getSkips(userId)).thenAnswer((_) async => <TrainingSkip>[]);
    when(db.storeSkips(any, any)).thenAnswer((_) async {});
    when(db.storeSkip(any, any)).thenAnswer((_) async {});
    when(db.deleteSkip(any)).thenAnswer((_) async {});
    when(api.getSkips()).thenAnswer((_) async => <TrainingSkip>[]);
    when(api.replaySkip(any))
        .thenAnswer((i) async => (row: i.positionalArguments.single as TrainingSkip, created: true));
    when(api.deleteSkip(any)).thenAnswer((_) async {});
  });

  /// Signs in and lands on the Workout tab with templates and programs read.
  /// Both notifiers are initialised directly: the app's own startup chain runs
  /// in the root zone, which a widget test never pumps (see templates_test).
  Future<void> openWorkoutTab(WidgetTester tester, {DeviceCalendar? calendar}) async {
    await const TestAppHarness().pumpHeartApp(
      tester,
      calendar: calendar,
      db: db,
      api: api,
      cdn: cdn,
      firebaseAuth: MockFirebaseAuth(
        mockUser: MockUser(uid: userId, email: '$userId@test'),
        signedIn: true,
      ),
      hasLocalNotifications: false,
      settle: false,
    );
    await tester.tapByKey(AppKeys.workoutStack);
    await tester.pumpTimes();
    final context = tester.element(find.byType(MaterialApp));
    final templates = Templates.of(context);
    await templates.init();
    templates.notifyListeners();
    await Programs.of(context).init();
    await tester.pumpTimes();
  }

  Future<void> scrollTo(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(finder, 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpTimes();
  }

  group('on by default (#345)', () {
    testWidgets('never answered, Programs is on: the header and the way in, and no ask', (tester) async {
      answer(.unasked);
      await openWorkoutTab(tester);
      await tester.scrollUntilVisible(
        find.byKey(AppKeys.programsFromFolder),
        200,
        scrollable: find.byType(Scrollable).first,
      );

      expect(find.byKey(AppKeys.programsFromFolder), findsOneWidget);
      expect(find.byType(FeatureOffer), findsNothing);
    });

    testWidgets('off, the tab and the folder menu are as before programs', (tester) async {
      answer(.off);
      withProgram();
      await openWorkoutTab(tester);

      expect(find.byKey(AppKeys.programBand('p1')), findsNothing);
      expect(find.byKey(AppKeys.programsFromFolder), findsNothing);

      await tester.tap(find.byTooltip('More options').first);
      await tester.pumpTimes();
      expect(find.text('Make a program'), findsNothing);
    });
  });

  group('the band (#347)', () {
    testWidgets('says where the program stands and starts what is next', (tester) async {
      answer(.on);
      withProgram();
      await openWorkoutTab(tester);

      final band = find.byKey(AppKeys.programBand('p1'));
      expect(band, findsOneWidget);
      // the week, and under the name when the program would end at this
      // pace (#F33, #F42): never cut short
      // of so many weeks is the bar's to say, and the count the rings'
      expect(find.text('Week 1 of 8'), findsNothing);
      final weeks = tester.widget<ProgramWeeksBar>(find.byKey(AppKeys.programBandWeeks('p1')));
      expect((weeks.week, weeks.weeks, weeks.done), (1, 8, 0));
      expect(find.bySemanticsLabel(RegExp('Week 1 of 8')), findsWidgets);
      expect(find.descendant(of: band, matching: find.textContaining(RegExp(r'^ends '))), findsOneWidget);
      final count = tester.widget<WeekCount>(find.descendant(of: band, matching: find.byType(WeekCount)));
      expect((count.done, count.target), (0, 3));
      expect(find.bySemanticsLabel(RegExp('0 of 3 this week')), findsWidgets);

      await tester.tapByKey(AppKeys.programStart('p1'));
      await tester.pumpTimes();

      final started = verify(db.startWorkout(captureAny, any)).captured.single as Workout;
      expect(started.templateId, 't1');
      expect(started.programId, 'p1');
    });

    testWidgets('its sessions stay in their folder, as they were', (tester) async {
      answer(.on);
      withProgram();
      await openWorkoutTab(tester);

      // once on the band's strip, once as a card in the folder
      expect(find.text('Push'), findsNWidgets(2));
    });

    testWidgets('sessions the device does not hold are read at once, then started', (tester) async {
      answer(.on);
      withProgram();
      // the program arrived; its sessions did not (a coach's copy past the
      // first page of templates)
      when(db.getTemplates(userId)).thenAnswer((_) async => <Template>[]);
      when(api.getTemplate('t1')).thenAnswer((_) async => template('t1', 0, 'Push', programId: 'p1'));
      when(api.getTemplate('t2')).thenAnswer((_) async => template('t2', 1, 'Pull', programId: 'p1'));
      await openWorkoutTab(tester);
      await tester.pumpTimes();

      verify(api.getTemplate('t1')).called(1);
      expect(find.byKey(AppKeys.programSessionsReading('p1')), findsNothing);
      expect(find.byKey(AppKeys.programStart('p1')), findsOneWidget);
    });

    testWidgets('sessions that cannot be read say so, with Retry, never a card with no way in', (tester) async {
      answer(.on);
      withProgram();
      when(db.getTemplates(userId)).thenAnswer((_) async => <Template>[]);
      when(api.getTemplate(any)).thenThrow(Exception('offline'));
      await openWorkoutTab(tester);
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.programSessionsRetry('p1')), findsOneWidget);
      expect(find.text("This program's sessions didn't load."), findsOneWidget);

      when(api.getTemplate('t1')).thenAnswer((_) async => template('t1', 0, 'Push', programId: 'p1'));
      when(api.getTemplate('t2')).thenAnswer((_) async => template('t2', 1, 'Pull', programId: 'p1'));
      await tester.tapByKey(AppKeys.programSessionsRetry('p1'));
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.programSessionsRetry('p1')), findsNothing);
      expect(find.byKey(AppKeys.programStart('p1')), findsOneWidget);
    });

    testWidgets('a session the server has none of is no failure: no Retry, and the rest start', (tester) async {
      answer(.on);
      withProgram();
      // t2 was deleted since the program named it
      when(db.getTemplates(userId)).thenAnswer((_) async => [template('t1', 0, 'Push', programId: 'p1')]);
      when(api.getTemplate('t2')).thenThrow(
        const ServerRefusal(status: 404, code: 'not_found', method: 'GET', route: '/v1/templates/t2'),
      );
      await openWorkoutTab(tester);
      await tester.pumpTimes();

      verify(api.getTemplate('t2')).called(1);
      expect(find.byKey(AppKeys.programSessionsRetry('p1')), findsNothing);
      expect(find.byKey(AppKeys.programSessionsReading('p1')), findsNothing);
      expect(find.text("This program's sessions didn't load."), findsNothing);
      expect(find.byKey(AppKeys.programStart('p1')), findsOneWidget);
    });
  });

  group('a program a coach sent (#557)', () {
    final sent = Program.fromJson({
      ...Program(
        id: 'c1',
        name: 'Strength block',
        perWeek: 2,
        weeks: 4,
        sessions: const ['t3'],
        createdAt: DateTime.utc(2026, 11, 10),
      ).toMap(),
      'coachId': 'coach-muffin',
      'coachName': 'Muffin',
      'waitingSince': '2026-11-10T12:00:00.000Z',
    });

    /// [program] followed, and [sent] waiting beside it.
    void withSent({bool yourCoach = true}) {
      SharedPreferences.setMockInitialValues({
        ...pastOnboarding(),
        'feature-programs': 'on',
        if (yourCoach) 'feature-yourCoach': 'on',
      });
      when(db.getPrograms(userId)).thenAnswer((_) async => [program, sent]);
      when(api.getPrograms()).thenAnswer((_) async => [program, sent]);
      when(db.getTemplates(userId)).thenAnswer(
        (_) async => [
          template('t1', 0, 'Push', programId: 'p1'),
          template('t2', 1, 'Pull', programId: 'p1'),
          template('t3', 2, 'Day A', programId: 'c1'),
        ],
      );
      when(api.startProgram('c1')).thenAnswer((_) async {});
    }

    testWidgets("says whose it is by the student's own name for that coach, over the one it came with (#753)", (
      tester,
    ) async {
      withSent();
      when(api.getConnections()).thenAnswer(
        (_) async => [
          Connection(
            targetId: 'coach-muffin',
            role: .student,
            domain: .fitness,
            status: .active,
            createdAt: DateTime.utc(2026, 11, 1),
            connectionId: 'c-muffin',
            name: 'Coach M',
            namedByYou: true,
            nameSetByYou: true,
          ),
        ],
      );
      await openWorkoutTab(tester);

      final card = find.byKey(AppKeys.programWaiting('c1'));
      expect(
        find.descendant(of: card, matching: find.text('From Coach M · Waiting for you to start it')),
        findsOneWidget,
      );
    });

    testWidgets('waits beside what the user follows, saying whose it is, and plans nothing yet', (tester) async {
      withSent();
      await openWorkoutTab(tester);

      expect(find.byKey(AppKeys.programBand('p1')), findsOneWidget);
      expect(find.byKey(AppKeys.programBand('c1')), findsNothing, reason: 'not followed until started');
      final card = find.byKey(AppKeys.programWaiting('c1'));
      expect(card, findsOneWidget);
      expect(
        find.descendant(of: card, matching: find.text('From Muffin · Waiting for you to start it')),
        findsOneWidget,
      );
    });

    testWidgets('with Your coach off, it still waits, and still says whose it is', (tester) async {
      withSent(yourCoach: false);
      await openWorkoutTab(tester);

      final card = find.byKey(AppKeys.programWaiting('c1'));
      expect(
        find.descendant(of: card, matching: find.text('From Muffin · Waiting for you to start it')),
        findsOneWidget,
      );
    });

    testWidgets('starting it asks, then replaces what the user follows', (tester) async {
      withSent();
      await openWorkoutTab(tester);

      await tester.tapByKey(AppKeys.programStartSent('c1'));
      await tester.pumpTimes();
      expect(find.text('Start Strength block?'), findsOneWidget);
      expect(find.text("You'll stop following Split. Its history stays."), findsOneWidget);

      await tester.tapByKey(AppKeys.programStartSentConfirm);
      await tester.pumpTimes();

      verify(api.startProgram('c1')).called(1);
      final edited = verify(api.editProgram(captureAny)).captured.cast<Program>();
      expect(edited.single.id, 'p1');
      expect(edited.single.archived, isTrue);
      expect(find.byKey(AppKeys.programWaiting('c1')), findsNothing);
      expect(find.byKey(AppKeys.programBand('c1')), findsOneWidget);
      expect(find.byKey(AppKeys.programBand('p1')), findsNothing);
      expect(find.text('You started Strength block'), findsOneWidget);
    });

    testWidgets('replacing several, it counts them rather than listing names that may hold commas', (tester) async {
      withSent();
      final second = Program(
        id: 'p2',
        name: 'Full body, three days',
        perWeek: 3,
        weeks: 8,
        sessions: const [],
        createdAt: DateTime.utc(2026, 11, 1),
      );
      when(db.getPrograms(userId)).thenAnswer((_) async => [program, second, sent]);
      when(api.getPrograms()).thenAnswer((_) async => [program, second, sent]);
      await openWorkoutTab(tester);

      await tester.tapByKey(AppKeys.programStartSent('c1'));
      await tester.pumpTimes();
      expect(find.text("You'll stop following the 2 programs you're on. Their history stays."), findsOneWidget);
    });

    testWidgets('a start the server refuses says so, and it keeps waiting', (tester) async {
      withSent();
      when(api.startProgram('c1'))
          .thenThrow(const ServerRefusal(status: 400, code: 'program_not_found', method: 'POST', route: '/v1/test'));
      await openWorkoutTab(tester);

      await tester.tapByKey(AppKeys.programStartSent('c1'));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.programStartSentConfirm);
      await tester.pumpTimes();

      expect(find.text("Couldn't start it. Try again."), findsOneWidget);
      expect(find.byKey(AppKeys.programWaiting('c1')), findsOneWidget);
      verifyNever(api.editProgram(any));
    });

    testWidgets('its page offers starting it, and nothing that would change it or train from it', (tester) async {
      withSent();
      await openWorkoutTab(tester);
      await tester.tap(find.text('Strength block'));
      await tester.pumpTimes();

      expect(find.byTooltip('Edit program'), findsNothing);
      expect(find.byKey(AppKeys.programAddSession), findsNothing);
      await tester.tap(find.text('Day A').last);
      await tester.pumpTimes();
      expect(find.byType(Dialog), findsNothing, reason: 'no start dialog for a session of a program not started');
    });

    testWidgets('its page waits too, and once started says whose it is', (tester) async {
      withSent();
      await openWorkoutTab(tester);

      await tester.tap(find.text('Strength block'));
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.programWaiting('c1')), findsOneWidget);
      expect(find.byKey(AppKeys.programSentBy), findsNothing);

      await tester.tapByKey(AppKeys.programStartSent('c1'));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.programStartSentConfirm);
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.programWaiting('c1')), findsNothing);
      expect(tester.widget<Text>(find.byKey(AppKeys.programSentBy)).data, 'From Muffin');
    });
  });

  group("a coach's program with Programs off (#593)", () {
    final sent = Program.fromJson({
      ...Program(
        id: 'c1',
        name: 'Strength block',
        perWeek: 2,
        weeks: 4,
        sessions: const ['t3'],
        createdAt: DateTime.utc(2026, 11, 10),
      ).toMap(),
      'coachId': 'coach-muffin',
      'coachName': 'Muffin',
      'waitingSince': '2026-11-10T12:00:00.000Z',
    });

    /// The user's own [program] followed and [sent] waiting, with Programs
    /// off and Your coach as [yourCoach] says.
    void withSent({required bool yourCoach}) {
      SharedPreferences.setMockInitialValues({
        ...pastOnboarding(),
        'feature-programs': 'off',
        'feature-yourCoach': yourCoach ? 'on' : 'off',
      });
      when(db.getPrograms(userId)).thenAnswer((_) async => [program, sent]);
      when(api.getPrograms()).thenAnswer((_) async => [program, sent]);
      when(db.getTemplates(userId)).thenAnswer(
        (_) async => [
          template('t1', 0, 'Push', programId: 'p1'),
          template('t2', 1, 'Pull', programId: 'p1'),
          template('t3', 2, 'Day A', programId: 'c1'),
        ],
      );
      when(api.startProgram('c1')).thenAnswer((_) async {});
    }

    testWidgets('with Your coach on, it waits; their own program and every way to make one stay away', (
      tester,
    ) async {
      withSent(yourCoach: true);
      await openWorkoutTab(tester);

      expect(find.byKey(AppKeys.programWaiting('c1')), findsOneWidget);
      expect(find.byKey(AppKeys.programBand('p1')), findsNothing);
      expect(find.byKey(AppKeys.programsFromFolder), findsNothing);
      expect(find.byKey(AppKeys.libraryEntry), findsNothing);

      await tester.tap(find.byTooltip('More options').first);
      await tester.pumpTimes();
      expect(find.text('Make a program'), findsNothing);
    });

    testWidgets('started, it replaces nothing hidden, and its session starts with its plan', (tester) async {
      withSent(yourCoach: true);
      await openWorkoutTab(tester);

      await tester.tapByKey(AppKeys.programStartSent('c1'));
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.programStartSentConfirm), findsNothing, reason: 'nothing shown to replace');
      verify(api.startProgram('c1')).called(1);
      verifyNever(api.editProgram(any));
      expect(find.byKey(AppKeys.programBand('c1')), findsOneWidget);

      final context = tester.element(find.byType(MaterialApp));
      final templates = Templates.of(context);
      expect(startingWorkout(context, templates.lookup('t3')!).plan, isNotNull);
      expect(startingWorkout(context, templates.lookup('t1')!).plan, isNull, reason: 'their own stays plain');

      await tester.tapByKey(AppKeys.programStart('c1'));
      await tester.pumpTimes();
      final started = verify(db.startWorkout(captureAny, any)).captured.single as Workout;
      expect(started.templateId, 't3');
      expect(started.programId, 'c1');
    });

    testWidgets('its page opens, stays while Programs is off, and leaves with Your coach', (tester) async {
      withSent(yourCoach: true);
      await openWorkoutTab(tester);

      await tester.tap(find.text('Strength block'));
      await tester.pumpTimes();
      expect(find.byType(ProgramPage), findsOneWidget);
      expect(find.byKey(AppKeys.programWaiting('c1')), findsOneWidget);

      // any change of preference asks the page again: it stays while shown
      final preferences = Preferences.of(tester.element(find.byType(ProgramPage)))..setFeature(.rpe, on: true);
      await tester.pumpTimes();
      expect(find.byType(ProgramPage), findsOneWidget);

      // and leaves once Your coach is off: the program is no longer shown
      preferences.setFeature(.yourCoach, on: false);
      await tester.pumpTimes();
      expect(find.byType(ProgramPage), findsNothing);
    });

    testWidgets('with Your coach off too, there is nothing', (tester) async {
      withSent(yourCoach: false);
      await openWorkoutTab(tester);

      expect(find.byKey(AppKeys.programWaiting('c1')), findsNothing);
      expect(find.byKey(AppKeys.programBand('p1')), findsNothing);
      expect(find.text('Programs'), findsNothing);
    });
  });

  group("a coach's copy both of them edit (#558)", () {
    final shared = Program.fromJson({
      ...Program(
        id: 'c1',
        name: 'Strength block',
        perWeek: 2,
        weeks: 4,
        sessions: const ['t3'],
        createdAt: DateTime.utc(2026, 11, 10),
      ).toMap(),
      'coachId': 'coach-muffin',
      'coachName': 'Muffin',
      'revision': 2,
      'sessionRevisions': {'t3': 1},
    });

    ProgramChange change(String id, {String? sessionId, Map<String, dynamic>? after}) {
      return ProgramChange(
        id: id,
        programId: 'c1',
        actorId: 'coach-muffin',
        kind: 'edit',
        revision: 2,
        sessionId: sessionId,
        before: after,
        after: after,
        at: DateTime.now().subtract(const Duration(hours: 1)),
        cursor: id,
      );
    }

    /// [shared] followed, with what the coach changed in it.
    void withShared({bool yourCoach = true, List<ProgramChange> changes = const []}) {
      SharedPreferences.setMockInitialValues({
        ...pastOnboarding(),
        'feature-programs': 'on',
        if (yourCoach) 'feature-yourCoach': 'on',
      });
      when(db.getPrograms(userId)).thenAnswer((_) async => [shared]);
      when(api.getPrograms()).thenAnswer((_) async => [shared]);
      when(api.getProgram('c1')).thenAnswer((_) async => shared);
      when(db.getTemplates(userId)).thenAnswer((_) async => [template('t3', 0, 'Day A', programId: 'c1')]);
      when(api.getProgramChanges('c1', since: anyNamed('since'))).thenAnswer(
        (i) async => (items: i.namedArguments[#since] == null ? changes : <ProgramChange>[], cursor: null),
      );
    }

    testWidgets('its band says what the coach changed since the user looked, until they say they saw it', (
      tester,
    ) async {
      withShared(
        changes: [
          change('ch1'),
          change('ch2', sessionId: 't3', after: {'name': 'Day A'}),
        ],
      );
      await openWorkoutTab(tester);

      final line = find.byKey(AppKeys.programCoachChanges('c1'));
      expect(find.descendant(of: find.byKey(AppKeys.programBand('c1')), matching: line), findsOneWidget);
      expect(find.descendant(of: line, matching: find.text('Muffin changed Day A · +1')), findsOneWidget);

      await tester.tapByKey(AppKeys.programCoachChangesSeen('c1'));
      await tester.pumpTimes();
      expect(line, findsNothing);
    });

    testWidgets('with Your coach off, the band says nothing of it', (tester) async {
      withShared(yourCoach: false, changes: [change('ch1')]);
      await openWorkoutTab(tester);

      expect(find.byKey(AppKeys.programBand('c1')), findsOneWidget);
      expect(find.byKey(AppKeys.programCoachChanges('c1')), findsNothing);
    });

    testWidgets("a session the coach changed first shows both on its page, and Use mine sends the user's again", (
      tester,
    ) async {
      withShared();
      when(
        api.editTemplate(any, baseRevision: anyNamed('baseRevision'), changeId: anyNamed('changeId')),
      ).thenAnswer((i) async => i.positionalArguments.single as Template);
      await openWorkoutTab(tester);
      await tester.tap(find.text('Strength block'));
      await tester.pumpTimes();

      final context = tester.element(find.byType(ProgramPage));
      await Programs.of(context).beaten(template('t3', 0, 'Day A (mine)', programId: 'c1'));
      await tester.pumpTimes();
      expect(find.text("Muffin changed Day A (mine) since you opened it. Yours isn't saved."), findsOneWidget);

      await tester.tapByKey(AppKeys.coachingCopyKeepMine);
      await tester.pumpTimes();

      final [sent, base] = verify(
        api.editTemplate(captureAny, baseRevision: captureAnyNamed('baseRevision'), changeId: anyNamed('changeId')),
      ).captured;
      expect((sent as Template).name, 'Day A (mine)');
      expect(base, 1);
      expect(find.byKey(AppKeys.coachingCopyConflict), findsNothing);
    });
  });

  group('not today (#312)', () {
    testWidgets('one tap sets the next session aside, the band moves on, and Undo takes it back', (tester) async {
      answer(.on);
      withProgram();
      // a session a week each: three a week from two sessions goes round
      // them since heart_models' weeks fill (from 2026-12-15), and Push would
      // owe a second place
      final twice = Program.fromJson({...program.toMap(), 'perWeek': 2});
      when(db.getPrograms(userId)).thenAnswer((_) async => [twice]);
      when(api.getPrograms()).thenAnswer((_) async => [twice]);
      await openWorkoutTab(tester);

      await tester.tapByKey(AppKeys.programNotToday('p1'));
      await tester.pumpTimes();

      final skip = verify(db.storeSkip(captureAny, userId)).captured.first as TrainingSkip;
      expect((skip.templateId, skip.programId), ('t1', 'p1'));
      verify(api.replaySkip(any)).called(1);
      expect(find.text('Push sits this one out'), findsOneWidget);
      // done in the cycle, by a skip: the strip says which, and Pull is next
      expect(
        find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.label == 'Push, skipped'),
        findsOneWidget,
      );
      expect(find.text('Start Pull'), findsOneWidget);

      await tester.tap(find.text('Undo'));
      await tester.pumpTimes();

      verify(db.deleteSkip(skip.id)).called(1);
      verify(api.deleteSkip(skip.id)).called(1);
      expect(find.text('Start Push'), findsOneWidget);
    });

    testWidgets("on the program's page, the Undo is there at once, before the server answers", (tester) async {
      answer(.on);
      withProgram();
      // a server that has not answered yet
      final answered = Completer<({TrainingSkip row, bool created})>();
      when(api.replaySkip(any)).thenAnswer((_) => answered.future);
      await openWorkoutTab(tester);
      await tester.tap(find.descendant(of: find.byKey(AppKeys.programBand('p1')), matching: find.text('Split')));
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.programNotToday('p1'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(ProgramPage), findsOneWidget);
      expect(find.text('Undo'), findsOneWidget);
      answered.complete((row: verify(db.storeSkip(captureAny, userId)).captured.first as TrainingSkip, created: true));
      await tester.pumpTimes();
    });

    testWidgets("Not today's Undo times out, as every snack does", (tester) async {
      answer(.on);
      withProgram();
      await openWorkoutTab(tester);

      await tester.tapByKey(AppKeys.programNotToday('p1'));
      await tester.pumpTimes();
      expect(find.text('Push sits this one out'), findsOneWidget);

      // an action flips SnackBar's `persist` to true unless told otherwise:
      // this one stayed up through a whole workout
      await tester.pump(actionSnackDuration - const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('Push sits this one out'), findsOneWidget, reason: 'still up a second before its time');
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('Push sits this one out'), findsNothing);
    });

    testWidgets('a skipped day is in History, and gone from it with Programs off', (tester) async {
      answer(.on);
      withProgram();
      await openWorkoutTab(tester);
      await tester.tapByKey(AppKeys.programNotToday('p1'));
      await tester.pumpTimes();
      final skip = verify(db.storeSkip(captureAny, userId)).captured.first as TrainingSkip;

      await tester.tapByKey(AppKeys.historyStack);
      await tester.pumpTimes();

      final row = find.byKey(AppKeys.historySkip(skip.id));
      expect(row, findsOneWidget);
      expect(find.descendant(of: row, matching: find.text('Push')), findsOneWidget);

      Preferences.of(tester.element(row)).setFeature(.programs, on: false);
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.historySkip(skip.id)), findsNothing);
    });

    testWidgets('a paused program has nothing due, so nothing to set aside', (tester) async {
      answer(.on);
      withProgram();
      when(db.getProgramActions(userId, programId: anyNamed('programId'))).thenAnswer(
        (_) async => [ProgramAction(id: 'a1', programId: 'p1', kind: .pause, at: DateTime.utc(2026, 10, 2))],
      );
      when(api.getProgramActions(any)).thenAnswer(
        (_) async => [ProgramAction(id: 'a1', programId: 'p1', kind: .pause, at: DateTime.utc(2026, 10, 2))],
      );
      await openWorkoutTab(tester);

      expect(find.byKey(AppKeys.programNotToday('p1')), findsNothing);
      expect(find.byKey(AppKeys.programStart('p1')), findsOneWidget);
    });
  });

  group('the program page (#347)', () {
    Future<void> openPage(WidgetTester tester) async {
      answer(.on);
      withProgram();
      await openWorkoutTab(tester);
      await tester.tap(find.descendant(of: find.byKey(AppKeys.programBand('p1')), matching: find.text('Split')));
      await tester.pumpTimes();
    }

    testWidgets("the band's end date is never cut short", (tester) async {
      // a line of its own, unbounded: the width it has decides nothing (a
      // phone's own width can't be pumped here — the Workout tab's header
      // overflows it under the test font)
      answer(.on);
      withProgram();
      await openWorkoutTab(tester);

      final end = find.descendant(
        of: find.byKey(AppKeys.programBand('p1')),
        matching: find.textContaining(RegExp(r'^ends ')),
      );
      final text = tester.widget<Text>(end);
      expect(text.overflow, isNot(TextOverflow.ellipsis));
      expect(text.maxLines, isNull);
    });

    testWidgets("the band's Start lines up with its week, at the card's right inset", (tester) async {
      answer(.on);
      withProgram();
      await openWorkoutTab(tester);
      final band = find.byKey(AppKeys.programBand('p1'));
      final start = tester.getRect(find.byKey(AppKeys.programStart('p1')));
      final card = tester.getRect(band);

      final week = tester.getRect(find.byKey(AppKeys.programBandWeeks('p1')));
      expect(start.right, closeTo(card.right - 16, 1));
      expect(start.right, closeTo(week.right, 1));
    });

    testWidgets("a program's folder is marked, and the mark opens the program over the tab", (tester) async {
      answer(.on);
      withProgram();
      await openWorkoutTab(tester);
      final mark = find.byKey(AppKeys.partOfProgram('p1'));
      await scrollTo(tester, mark);
      expect(mark, findsOneWidget);
      // beside the folder's ⋯, as one trailing pair, a full finger's size
      final menu = tester.getRect(
        find.ancestor(of: find.byIcon(Icons.more_horiz), matching: find.byType(PopupMenuButton<VoidCallback>)).first,
      );
      final markRect = tester.getRect(mark);
      expect(menu.left - markRect.right, lessThan(4));
      expect(markRect.height, greaterThanOrEqualTo(44));

      await tester.tap(mark);
      await tester.pumpTimes();
      expect(find.byType(ProgramPage), findsOneWidget);

      await tester.pageBack();
      await tester.pumpTimes();
      expect(find.byType(ProgramPage), findsNothing);
      expect(mark, findsOneWidget);
    });

    testWidgets('a session under way is said at the top, and returns to its workout', (tester) async {
      when(db.startWorkout(any, any)).thenAnswer((_) async {});
      await openPage(tester);
      expect(find.byKey(AppKeys.programInProgress), findsNothing);

      final context = tester.element(find.byType(ProgramPage));
      await Workouts.of(context).startWorkout(
        source: .program,
        template: Workout.fromExercises([], name: 'Push', programId: 'p1'),
      );
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.programInProgress), findsOneWidget);
      expect(find.text('In progress: Push'), findsOneWidget);
    });

    testWidgets("an exercise's charts say the program that trains it", (tester) async {
      answer(.on);
      withProgram();
      when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [bench]));
      await openWorkoutTab(tester);
      final context = tester.element(find.byType(MaterialApp));
      await Exercises.of(context).init();
      HeartRouter.of(context).config.go('/exercises/${bench.id}?tab=charts');
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.exerciseInProgram), findsOneWidget);
      expect(find.text('In your program, Split'), findsOneWidget);

      // the program over the chart, and Back is the chart again (#F36)
      await tester.tapByKey(AppKeys.exerciseInProgram);
      await tester.pumpTimes();
      expect(find.byType(ProgramPage), findsOneWidget);
      // its edit stacks over it too, and Back walks back the same way
      await tester.tap(find.byTooltip('Edit program'));
      await tester.pumpTimes();
      expect(find.byType(ProgramPage), findsNothing);
      await tester.pageBack();
      await tester.pumpTimes();
      expect(find.byType(ProgramPage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpTimes();
      expect(find.byType(ProgramPage), findsNothing);
      expect(find.byKey(AppKeys.exerciseInProgram), findsOneWidget);
    });

    testWidgets('the sessions are joined by a rail through their icons, one sequence', (tester) async {
      await openPage(tester);
      await scrollTo(tester, find.text('Pull'));

      final rails = find.byWidgetPredicate(
        (widget) => widget is CustomPaint && widget.painter.runtimeType.toString() == '_Rail',
      );
      // Push and Pull: one runs down from the first, the other up into it
      expect(rails, findsNWidgets(2));
    });

    testWidgets('a steer lands at once, with an Undo', (tester) async {
      await openPage(tester);

      await tester.tap(find.text('Repeat this week'));
      await tester.pumpTimes();

      final action = verify(db.storeProgramAction(captureAny)).captured.first as ProgramAction;
      expect(action.kind, ProgramActionKind.repeat);
      expect(find.text('This week runs again'), findsOneWidget);

      await tester.tap(find.text('Undo'));
      await tester.pumpTimes();
      verify(db.deleteProgramAction(action.id)).called(1);
    });

    testWidgets("a steer's Undo times out", (tester) async {
      await openPage(tester);

      await tester.tap(find.text('Repeat this week'));
      await tester.pumpTimes();
      expect(find.text('This week runs again'), findsOneWidget);

      await tester.pump(actionSnackDuration - const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('This week runs again'), findsOneWidget, reason: 'still up a second before its time');
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('This week runs again'), findsNothing);
    });

    testWidgets("a lift's working weight shows under its rule, and the user can set it", (tester) async {
      final growing = program.copyWith(rules: {bench.id: const AddWeight(step: 2.5)});
      answer(.on);
      withProgram();
      when(db.getPrograms(userId)).thenAnswer((_) async => [growing]);
      when(api.getPrograms()).thenAnswer((_) async => [growing]);
      when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [bench]));
      when(db.storeProgramBase(any)).thenAnswer((_) async {});
      await openWorkoutTab(tester);
      await Exercises.of(tester.element(find.byType(MaterialApp))).init();
      await tester.tap(find.descendant(of: find.byKey(AppKeys.programBand('p1')), matching: find.text('Split')));
      await tester.pumpTimes();

      final edit = find.byKey(WorkoutDetailKeys.programBaseEdit(bench.id));
      await scrollTo(tester, edit);
      expect(find.text('No weight yet: its first session sets one'), findsOneWidget);

      await tester.tap(edit);
      await tester.pumpTimes();
      await tester.enterText(find.byKey(WorkoutDetailKeys.programBaseField), '70');
      await tester.pumpTimes();
      await tester.tapByKey(WorkoutDetailKeys.programBaseSave);
      await tester.pumpTimes();

      final base = verify(db.storeProgramBase(captureAny)).captured.last as ProgramBase;
      // the user's own word: no workout, no action behind it
      expect((base.exerciseId, base.workoutId, base.actionId), (bench.id, null, null));
      // typed in the unit shown, here pounds, and stored in kilograms
      expect(base.value, closeTo(31.75, .01));
      expect(find.text('Working weight: 70 lbs'), findsOneWidget);
    });

    testWidgets('every exercise says how it grows, and a rule picked is saved for each session it is in (#765)', (
      tester,
    ) async {
      answer(.on);
      withProgram();
      await openWorkoutTab(tester);
      await tester.tap(find.descendant(of: find.byKey(AppKeys.programBand('p1')), matching: find.text('Split')));
      await tester.pumpTimes();

      final row = find.byKey(AppKeys.programGrowthRow(bench.id));
      await scrollTo(tester, row);
      expect(find.descendant(of: row, matching: find.text('As written')), findsOneWidget);

      await tester.tap(row);
      await tester.pumpTimes();
      expect(find.text('How Bench Press grows'), findsOneWidget);
      // the other session it is in, named
      expect(find.text('Also in Pull'), findsOneWidget);

      await tester.tapByKey(WorkoutDetailKeys.growthKind('effort'));
      await tester.pumpTimes();
      // ratings are off, and the pick turns them on
      expect(find.textContaining('Choosing this turns on set ratings.'), findsOneWidget);
      expect(find.byKey(WorkoutDetailKeys.growthWeek(4)), findsOneWidget);

      await tester.tapByKey(WorkoutDetailKeys.growthDone);
      await tester.pumpTimes();

      final saved = verify(db.storeProgram(captureAny, userId)).captured.last as Program;
      expect(saved.rules.keys, [bench.id]);
      expect(saved.rules[bench.id], isA<EffortThenWeight>().having((rule) => rule.rir, 'rir', [3, 2, 1, 0]));
      expect(Preferences.of(tester.element(find.byType(MaterialApp))).isOn(.rpe), isTrue);
      expect(find.text('Reps in reserve by week: 3, 2, 1, 0'), findsOneWidget);
    });

    Template only(Exercise exercise, String id, int order, String name) {
      final draft = Template.empty(id: id, order: order, folder: folder)
        ..name = name
        ..add(exercise);
      return Template.fromJson({...draft.toMap(), 'programId': 'p1'});
    }

    Future<void> openPicker(WidgetTester tester, Exercise exercise) async {
      answer(.on);
      withProgram();
      when(db.getTemplates(userId))
          .thenAnswer((_) async => [only(exercise, 't1', 0, 'Push'), only(exercise, 't2', 1, 'Pull')]);
      await openWorkoutTab(tester);
      await tester.tap(find.descendant(of: find.byKey(AppKeys.programBand('p1')), matching: find.text('Split')));
      await tester.pumpTimes();

      final row = find.byKey(AppKeys.programGrowthRow(exercise.id));
      await scrollTo(tester, row);
      await tester.tap(row);
      await tester.pumpTimes();
    }

    bool enabled(WidgetTester tester, String kind) {
      return tester.widget<ListTile>(find.byKey(WorkoutDetailKeys.growthKind(kind))).enabled;
    }

    testWidgets("reps alone grow by more reps; the rules that can't move them are greyed, with why (#765)", (
      tester,
    ) async {
      final pullUp = Exercise(name: 'Pull-up', category: .repsOnly, target: .back);
      await openPicker(tester, pullUp);

      for (final kind in ['everySession', 'rangeTopped', 'effort']) {
        expect(enabled(tester, kind), isFalse);
      }
      expect(find.text('For lifts logged by weight and reps'), findsNWidgets(3));
      expect(find.text('For timed and distance work'), findsOneWidget);
      expect(enabled(tester, 'asWritten'), isTrue);
      expect(enabled(tester, 'moreReps'), isTrue);

      // more reps, by two, up to 12 (heart-api#562)
      await tester.tapByKey(WorkoutDetailKeys.growthKind('moreReps'));
      await tester.pumpTimes();
      expect(find.text('1 rep'), findsOneWidget);
      expect(find.text('No top'), findsOneWidget);
      await tester.ensureVisible(find.byKey(WorkoutDetailKeys.growthTopHigher));
      await tester.pumpTimes();
      await tester.tapByKey(WorkoutDetailKeys.growthStepBigger);
      for (final _ in [5, 6, 8, 10, 12]) {
        await tester.tapByKey(WorkoutDetailKeys.growthTopHigher);
      }
      await tester.pumpTimes();
      expect(find.text('12 reps'), findsOneWidget);
      await tester.tapByKey(WorkoutDetailKeys.growthDone);
      await tester.pumpTimes();

      final saved = verify(db.storeProgram(captureAny, userId)).captured.last as Program;
      expect(saved.rules[pullUp.id], isA<MoreReps>().having((rule) => (rule.step, rule.top), 'step and top', (2, 12)));
      expect(find.text('2 more reps a set once every set makes its target'), findsOneWidget);
      expect(find.text('Stops at 12 reps'), findsOneWidget);
    });

    testWidgets('a weight moved onto more reps starts its reps over, not 60 more (#765)', (tester) async {
      final growing = program.copyWith(rules: {bench.id: const AddWeight(step: 2.5)});
      final base = ProgramBase(
        id: 'b1',
        programId: 'p1',
        exerciseId: bench.id,
        value: 60,
        at: DateTime.utc(2026, 10, 1),
      );
      answer(.on);
      withProgram();
      when(db.getPrograms(userId)).thenAnswer((_) async => [growing]);
      when(api.getPrograms()).thenAnswer((_) async => [growing]);
      when(db.getProgramBases(userId, programId: anyNamed('programId'))).thenAnswer((_) async => [base]);
      when(api.getProgramBases(any)).thenAnswer((_) async => [base]);
      when(db.storeProgramBase(any)).thenAnswer((_) async {});
      await openWorkoutTab(tester);
      await tester.tap(find.descendant(of: find.byKey(AppKeys.programBand('p1')), matching: find.text('Split')));
      await tester.pumpTimes();

      final row = find.byKey(AppKeys.programGrowthRow(bench.id));
      await scrollTo(tester, row);
      await tester.tap(row);
      await tester.pumpTimes();
      await tester.tapByKey(WorkoutDetailKeys.growthKind('moreReps'));
      await tester.pumpTimes();
      await tester.tapByKey(WorkoutDetailKeys.growthDone);
      await tester.pumpTimes();

      final written = verify(db.storeProgramBase(captureAny)).captured.last as ProgramBase;
      expect((written.exerciseId, written.value), (bench.id, 0));
      expect(find.text('No reps added'), findsOneWidget, reason: 'the history starts over with it');
    });

    testWidgets('a weight rule on assisted work takes help away, and says so (#765)', (tester) async {
      final dip = Exercise(name: 'Assisted Dip', category: .assistedBodyWeight, target: .chest);
      await openPicker(tester, dip);

      for (final kind in ['everySession', 'rangeTopped', 'effort', 'moreReps']) {
        expect(enabled(tester, kind), isTrue);
      }
      expect(find.text('Assistance down once every set tops its range'), findsOneWidget);
      expect(find.text('Same assistance every time'), findsOneWidget);

      await tester.tapByKey(WorkoutDetailKeys.growthKind('rangeTopped'));
      await tester.pumpTimes();
      await tester.tapByKey(WorkoutDetailKeys.growthDone);
      await tester.pumpTimes();

      expect(find.textContaining('Assistance down '), findsOneWidget);
      expect(find.textContaining('once every set tops its range'), findsOneWidget);
    });

    testWidgets('How it grows says when the program goes lighter', (tester) async {
      final lighter = program.copyWith(deload: const Deload(every: 4));
      answer(.on);
      withProgram();
      when(db.getPrograms(userId)).thenAnswer((_) async => [lighter]);
      when(api.getPrograms()).thenAnswer((_) async => [lighter]);
      await openWorkoutTab(tester);
      await tester.tap(find.descendant(of: find.byKey(AppKeys.programBand('p1')), matching: find.text('Split')));
      await tester.pumpTimes();

      // under the sessions and the calendar's row (#391)
      await scrollTo(tester, find.text('How it grows'));
      expect(find.text('How it grows'), findsOneWidget);
      expect(find.text('Every 4 weeks, a lighter one: 90% of the weight, 50% of the sets'), findsOneWidget);
    });

    testWidgets('How it grows reads a stages rule, and an occurrence with its own as itself (#350)', (tester) async {
      final push = template('t1', 0, 'Push', programId: 'p1');
      final tiers = program.copyWith(
        rules: {
          bench.id: const AddWeight(step: 2.5),
          // Push's bench, on a rule of its own
          push.first.id: const Stages(
            stages: [
              Stage(sets: 5, reps: 3, amrap: true),
              Stage(sets: 6, reps: 2, amrap: true),
              Stage(sets: 10, reps: 1),
            ],
            step: 2.5,
            miss: MissRule(after: 1, cut: 0.15),
          ),
        },
      );
      answer(.on);
      withProgram();
      when(db.getPrograms(userId)).thenAnswer((_) async => [tiers]);
      when(api.getPrograms()).thenAnswer((_) async => [tiers]);
      when(db.getTemplates(userId)).thenAnswer((_) async => [push, template('t2', 1, 'Pull', programId: 'p1')]);
      await openWorkoutTab(tester);
      await tester.tap(find.descendant(of: find.byKey(AppKeys.programBand('p1')), matching: find.text('Split')));
      await tester.pumpTimes();

      await scrollTo(tester, find.text('How it grows'));
      expect(find.text('Bench Press · Push'), findsOneWidget);
      final stages = find.textContaining('5×3+ → 6×2+ → 10×1: up ');
      expect(stages, findsOneWidget);
      expect(
        tester.widget<Text>(stages).data,
        endsWith('when a session makes its targets; a session that falls short moves to the next'),
      );
      expect(find.text('Short on the last, it starts over from the first, 15% lighter'), findsOneWidget);
    });

    testWidgets('a lighter week is asked for like any steer, and then not offered again (#350)', (tester) async {
      await openPage(tester);

      await tester.tap(find.text('Lighter week'));
      await tester.pumpTimes();

      final action = verify(db.storeProgramAction(captureAny)).captured.first as ProgramAction;
      expect(action.kind, ProgramActionKind.lighter);
      expect(find.text('This week goes lighter'), findsOneWidget);
      expect(find.text('Lighter week'), findsNothing);
    });

    testWidgets('one step at a time: a second tap while one is on its way records nothing', (tester) async {
      await openPage(tester);
      final reply = Completer<Replayed<ProgramAction>>();
      when(api.replayProgramAction(any)).thenAnswer((_) => reply.future);

      await tester.tap(find.text('Repeat this week'));
      await tester.pump();
      await tester.tap(find.text('Repeat this week'));
      await tester.pump();
      verify(db.storeProgramAction(any)).called(1);

      final action = verify(api.replayProgramAction(captureAny)).captured.single as ProgramAction;
      reply.complete((row: action, created: true));
      await tester.pumpTimes();
      expect(find.text('This week runs again'), findsOneWidget);
    });

    testWidgets('an edit saves onto the program as it is by then', (tester) async {
      await openPage(tester);
      await tester.tap(find.byTooltip('Edit program'));
      await tester.pumpTimes();
      expect(find.text('Edit program'), findsWidgets);

      // a read from elsewhere archives it while the form is open
      final programs = Programs.of(tester.element(find.byType(MaterialApp)));
      await programs.update(programs.lookup('p1')!.copyWith(archived: true));
      await tester.pumpTimes();

      await tester.enterText(find.byType(TextField), 'Split, again');
      await tester.tap(find.text('Save'));
      await tester.pumpTimes();

      final saved = verify(db.storeProgram(captureAny, userId)).captured.last as Program;
      expect((saved.name, saved.archived), ('Split, again', true));
    });

    testWidgets('an edit can take the weekly target and the fixed length away', (tester) async {
      await openPage(tester);
      await tester.tap(find.byTooltip('Edit program'));
      await tester.pumpTimes();

      for (var tap = 0; tap < 3; tap++) {
        await tester.tap(find.byTooltip('Fewer').first);
        await tester.pump();
      }
      expect(find.text('No target'), findsOneWidget);
      await tester.tap(find.text('Ongoing'));
      await tester.pumpTimes();
      await tester.tap(find.text('Save'));
      await tester.pumpTimes();

      final saved = verify(db.storeProgram(captureAny, userId)).captured.last as Program;
      expect((saved.perWeek, saved.weeks), (null, null));
      verify(api.editProgram(argThat(predicate<Program>((p) => p.perWeek == null && p.weeks == null)))).called(1);
    });

    testWidgets('an edit of a program that is gone is a bare page, never a new one', (tester) async {
      await openPage(tester);
      await tester.tap(find.byTooltip('Edit program'));
      await tester.pumpTimes();

      final programs = Programs.of(tester.element(find.byType(MaterialApp)));
      await programs.delete(programs.lookup('p1')!, keepTemplates: true);
      await tester.pumpTimes();

      expect(find.text('New program'), findsNothing);
      expect(find.text('Start program'), findsNothing);
      expect(find.text('Save'), findsNothing);
    });

    testWidgets('switched off under it, the page leaves for the tab', (tester) async {
      await openPage(tester);
      expect(find.text('Repeat this week'), findsOneWidget);

      Preferences.of(tester.element(find.byType(MaterialApp))).setFeature(.programs, on: false);
      await tester.pumpTimes();

      expect(find.text('Repeat this week'), findsNothing);
      expect(find.byKey(AppKeys.programBand('p1')), findsNothing);
    });

    testWidgets('deleting keeps the templates unless told otherwise', (tester) async {
      await openPage(tester);

      await tester.tap(find.byTooltip('More options'));
      await tester.pumpTimes();
      await tester.tap(find.text('Delete program'));
      await tester.pumpTimes();
      expect(find.text('Delete Split?'), findsOneWidget);

      await tester.tap(find.text('Keep the templates'));
      await tester.pumpTimes();

      verify(db.deleteProgram('p1', keepTemplates: true)).called(1);
      verify(api.deleteProgram('p1', keepTemplates: true)).called(1);
    });
  });

  group('not today on any day (#312)', () {
    void features({bool programs = false, bool notToday = true}) {
      SharedPreferences.setMockInitialValues({
        ...pastOnboarding(),
        'feature-programs': (programs ? FeatureAnswer.on : FeatureAnswer.off).name,
        'feature-notToday': (notToday ? FeatureAnswer.on : FeatureAnswer.off).name,
      });
    }

    testWidgets('one tap sets today aside; a reason is one more tap, and Undo takes it back', (tester) async {
      features();
      await openWorkoutTab(tester);

      await tester.tapByKey(AppKeys.notTodayDay);
      await tester.pumpTimes();

      final day = verify(db.storeSkip(captureAny, userId)).captured.first as TrainingSkip;
      expect((day.programId, day.templateId, day.reason), (null, null, null));
      verify(api.replaySkip(any)).called(1);
      expect(find.byKey(AppKeys.skipSheet), findsOneWidget);

      await tester.tapByKey(AppKeys.skipReason('busy'));
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.skipSheet), findsNothing);
      verify(db.deleteSkip(day.id)).called(1);
      final given = verify(db.storeSkip(captureAny, userId)).captured.last as TrainingSkip;
      expect((given.at, given.reason, given.programId), (day.at, 'busy', null));

      // today is set aside: the tab says so, and asks nothing more
      expect(find.byKey(AppKeys.notTodayDay), findsNothing);
      await tester.tapByKey(AppKeys.notTodayUndo);
      await tester.pumpTimes();
      verify(db.deleteSkip(given.id)).called(1);
      expect(find.byKey(AppKeys.notTodayDay), findsOneWidget);
    });

    testWidgets('dismissing the sheet is no reason, and nothing else', (tester) async {
      features();
      await openWorkoutTab(tester);
      await tester.tapByKey(AppKeys.notTodayDay);
      await tester.pumpTimes();
      clearInteractions(db);

      await tester.tapAt(const Offset(10, 10));
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.skipSheet), findsNothing);
      verifyNever(db.deleteSkip(any));
      expect(find.byKey(AppKeys.notTodayUndo), findsOneWidget);
    });

    testWidgets('off, the tab is as it was', (tester) async {
      features(notToday: false);
      await openWorkoutTab(tester);

      expect(find.byKey(AppKeys.notTodayDay), findsNothing);
    });

    testWidgets('a program skip offers its reason too while Not today is on', (tester) async {
      features(programs: true);
      withProgram();
      await openWorkoutTab(tester);

      await tester.tapByKey(AppKeys.programNotToday('p1'));
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.skipSheet), findsOneWidget);
      expect(find.text('Push sits this one out'), findsOneWidget);
    });

    testWidgets('History lists the day with its reason; its page says what the day looked like', (tester) async {
      final at = DateTime.utc(2026, 10, 8, 18);
      final day = TrainingSkip(id: 'd1', at: at, reason: 'tired');
      when(db.getSkips(userId)).thenAnswer((_) async => [day]);
      when(api.getSkips()).thenAnswer((_) async => [day]);
      when(db.getLensSets(any, any, userId: anyNamed('userId'))).thenAnswer(
        (_) async => [
          (
            workoutId: 'w1',
            exerciseId: 'bench',
            start: DateTime.utc(2026, 10, 7, 8),
            movement: Movement.empty(),
            muscles: MuscleTagging.empty(),
            target: Target.chest,
            sets: 12,
          ),
        ],
      );
      features();
      await openWorkoutTab(tester);

      await tester.tapByKey(AppKeys.historyStack);
      await tester.pumpTimes();
      final row = find.byKey(AppKeys.historySkip('d1'));
      expect(row, findsOneWidget);
      expect(find.descendant(of: row, matching: find.textContaining('Tired')), findsOneWidget);

      await tester.tap(row);
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.skipPage), findsOneWidget);
      expect(find.text('Tired'), findsOneWidget);
      expect(find.text('1 day since the last workout'), findsOneWidget);
      expect(find.text('12 sets in the week before'), findsOneWidget);
      expect(find.textContaining('Still recovering'), findsOneWidget);

      Preferences.of(tester.element(find.byType(MaterialApp))).setFeature(.notToday, on: false);
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.skipThatDay), findsNothing);
    });
  });

  group('the one ask for Not today (#445)', () {
    void features({FeatureAnswer notToday = .unasked}) {
      SharedPreferences.setMockInitialValues({
        ...pastOnboarding(),
        'feature-programs': FeatureAnswer.on.name,
        'feature-notToday': notToday.name,
      });
    }

    /// The program on every day of the week, so that yesterday was one of its
    /// days whenever the test runs, with nothing logged on it or since.
    void withDays(Set<int> days) {
      final onDays = Program(
        id: 'p1',
        name: 'Split',
        perWeek: 3,
        days: days,
        sessions: const ['t1', 't2'],
        createdAt: DateTime.utc(2026, 10, 1),
      );
      when(db.getPrograms(userId)).thenAnswer((_) async => [onDays]);
      when(api.getPrograms()).thenAnswer((_) async => [onDays]);
      when(db.getTemplates(userId)).thenAnswer(
        (_) async => [template('t1', 0, 'Push', programId: 'p1'), template('t2', 1, 'Pull', programId: 'p1')],
      );
      // begun, and then left: a program with nothing done in it is not asked about
      when(db.getProgramMarks(userId, 'p1')).thenAnswer(
        (_) async => [
          ProgramMark(templateId: 't1', at: DateTime.now().subtract(const Duration(days: 3)), isWorkout: true),
        ],
      );
    }

    testWidgets('a session undone past its day asks, once; yes puts the button in its place', (tester) async {
      features();
      withDays(const {1, 2, 3, 4, 5, 6, 7});
      await openWorkoutTab(tester);

      expect(find.byKey(AppKeys.notTodayOffer), findsOneWidget);
      expect(find.byKey(AppKeys.notTodayDay), findsNothing);

      await tester.tapByKey(AppKeys.notTodayAccept);
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.notTodayOffer), findsNothing);
      expect(find.byKey(AppKeys.notTodayDay), findsOneWidget);
      final preferences = Preferences.of(tester.element(find.byType(MaterialApp)));
      expect(preferences.isOn(.notToday), isTrue);
    });

    testWidgets('no earns the one notice, and after it the tab is as it was', (tester) async {
      features();
      withDays(const {1, 2, 3, 4, 5, 6, 7});
      await openWorkoutTab(tester);

      await tester.tapByKey(AppKeys.notTodayDecline);
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.notTodayOffer), findsNothing);
      expect(find.byKey(AppKeys.featureDeclinedNotice), findsOneWidget);

      await tester.tap(
        find.descendant(of: find.byKey(AppKeys.featureDeclinedNotice), matching: find.byType(IconButton)),
      );
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.featureDeclinedNotice), findsNothing);
      expect(find.byKey(AppKeys.notTodayOffer), findsNothing);
      expect(find.byKey(AppKeys.notTodayDay), findsNothing);
    });

    testWidgets('nobody is asked without a day gone by: no days, or no program at all', (tester) async {
      features();
      withDays(const {});
      await openWorkoutTab(tester);

      expect(find.byKey(AppKeys.notTodayOffer), findsNothing);
      // never shown, so never spent: still unasked
      final preferences = Preferences.of(tester.element(find.byType(MaterialApp)));
      expect(preferences.featureAnswer(.notToday), FeatureAnswer.unasked);
    });

    testWidgets('an answer already given is never asked again', (tester) async {
      for (final FeatureAnswer answered in [.off, .pending]) {
        features(notToday: answered);
        withDays(const {1, 2, 3, 4, 5, 6, 7});
        await openWorkoutTab(tester);

        expect(find.byKey(AppKeys.notTodayOffer), findsNothing, reason: '$answered');
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('a session done since settles the day: nothing to ask about', (tester) async {
      features();
      withDays(const {1, 2, 3, 4, 5, 6, 7});
      final yesterday = DateTime.now().subtract(const Duration(days: 1));
      when(db.getProgramMarks(userId, 'p1')).thenAnswer(
        (_) async => [ProgramMark(templateId: 't1', at: yesterday, isWorkout: true)],
      );
      await openWorkoutTab(tester);

      expect(find.byKey(AppKeys.notTodayOffer), findsNothing);
    });

    testWidgets('a program nobody has trained yet is not behind: nothing to ask about', (tester) async {
      features();
      withDays(const {1, 2, 3, 4, 5, 6, 7});
      when(db.getProgramMarks(userId, 'p1')).thenAnswer((_) async => []);
      await openWorkoutTab(tester);

      expect(find.byKey(AppKeys.notTodayOffer), findsNothing);
    });
  });

  group('what the day looked like, kept at the skip (#445)', () {
    void features() {
      SharedPreferences.setMockInitialValues({
        ...pastOnboarding(),
        'feature-programs': FeatureAnswer.off.name,
        'feature-notToday': FeatureAnswer.on.name,
      });
    }

    testWidgets('a skip takes its snapshot as it is made, and Undo drops it', (tester) async {
      features();
      await openWorkoutTab(tester);

      await tester.tapByKey(AppKeys.notTodayDay);
      await tester.pumpTimes();

      final day = verify(db.storeSkip(captureAny, userId)).captured.first as TrainingSkip;
      final [id, uid, taken] = verify(db.storeSkipSnapshot(captureAny, captureAny, captureAny)).captured;
      expect((id, uid), (day.id, userId));
      expect((taken as SkipSnapshotRow).training.keys, containsAll(['lastWorkoutAt', 'setsWeek', 'recovering']));

      // a reason is the same skip again: its snapshot moves to the new id
      await tester.tapByKey(AppKeys.skipReason('busy'));
      await tester.pumpTimes();
      final given = verify(db.storeSkip(captureAny, userId)).captured.last as TrainingSkip;
      verify(db.moveSkipSnapshot(day.id, given.id)).called(1);
      verifyNever(db.deleteSkipSnapshot(any));

      await tester.tapByKey(AppKeys.notTodayUndo);
      await tester.pumpTimes();
      verify(db.deleteSkipSnapshot(given.id)).called(1);
    });

    testWidgets("a skip's page reads what was kept, whatever the log says now", (tester) async {
      final at = DateTime.utc(2026, 10, 8, 18);
      final day = TrainingSkip(id: 'd1', at: at);
      when(db.getSkips(userId)).thenAnswer((_) async => [day]);
      when(api.getSkips()).thenAnswer((_) async => [day]);
      when(db.getSkipSnapshot('d1')).thenAnswer(
        (_) async => (
          takenAt: at,
          training: {
            'lastWorkoutAt': '2026-10-05T08:00:00.000Z',
            'setsWeek': 21,
            'recovering': const ['back'],
          },
          body: {'steps': 4200.0},
        ),
      );
      // the workouts it was taken from are gone since
      when(db.getLensSets(any, any, userId: anyNamed('userId'))).thenAnswer((_) async => []);
      features();
      await openWorkoutTab(tester);

      await tester.tapByKey(AppKeys.historyStack);
      await tester.pumpTimes();
      await tester.tap(find.byKey(AppKeys.historySkip('d1')));
      await tester.pumpTimes();

      expect(find.text('3 days since the last workout'), findsOneWidget);
      expect(find.text('21 sets in the week before'), findsOneWidget);
      expect(find.textContaining('Still recovering'), findsOneWidget);
      expect(find.textContaining('4,200'), findsOneWidget);
      expect(find.text('From Health, on this device only'), findsOneWidget);
    });
  });

  group("a program's goals (#353)", () {
    const benchId = 'bench-1';
    final start = DateTime.utc(2026, 10, 1);

    Future<void> openPage(WidgetTester tester, Program running, {List<ProgramBase> bases = const []}) async {
      answer(.on);
      withProgram();
      when(db.getPrograms(userId)).thenAnswer((_) async => [running]);
      when(api.getPrograms()).thenAnswer((_) async => [running]);
      when(db.getProgramBases(userId, programId: anyNamed('programId'))).thenAnswer((_) async => bases);
      when(api.getProgramBases(any)).thenAnswer((_) async => bases);
      await openWorkoutTab(tester);
      await tester.tap(find.descendant(of: find.byKey(AppKeys.programBand('p1')), matching: find.text('Split')));
      await tester.pumpTimes();
    }

    testWidgets('it shows what it implies, with where each lands at this pace', (tester) async {
      final running = program.copyWith(rules: {benchId: const AddWeight(step: 2.5)});
      await openPage(
        tester,
        running,
        bases: [ProgramBase(id: 'b1', programId: 'p1', exerciseId: benchId, value: 60, at: start)],
      );

      await scrollTo(tester, find.byKey(AppKeys.programGoals));
      expect(find.byKey(AppKeys.goalRow('program:p1:workouts')), findsOneWidget);
      // 60 + 2.5 a week over eight weeks, from week 1: on track for the last
      expect(find.byKey(AppKeys.goalRow('program:p1:$benchId')), findsOneWidget);
      expect(find.textContaining('On track for week 8'), findsOneWidget);
      // nothing is written behind the user's back
      verifyNever(db.createGoal(any, any));
    });

    testWidgets('a goal on a pattern none of its sessions train is told before anything is asked', (tester) async {
      when(db.createGoal(any, any)).thenAnswer((i) async {
        final goal = i.positionalArguments.first as Goal;
        return Goal(id: 'g1', metric: goal.metric, pattern: goal.pattern, cadence: goal.cadence, stages: goal.stages);
      });
      when(db.reconcileGoalId(any, any, any)).thenAnswer((_) async {});
      when(api.createGoal(any, any)).thenAnswer((i) async => i.positionalArguments.first as Goal);
      await openPage(tester, program);
      final goals = Goals.of(tester.element(find.byType(MaterialApp)))..userId = userId;
      await goals.create(
        Goal(metric: .sets, pattern: 'vertical_pull', cadence: .week, stages: [GoalStage(target: 10)]),
      );
      await tester.pumpTimes();

      await scrollTo(tester, find.byKey(AppKeys.programGoals));
      expect(find.textContaining('Nothing here trains'), findsOneWidget);
    });

    testWidgets('at the end, one not reached is kept as a goal, and reached ones run it again', (tester) async {
      // one week, and both its sessions done: finished
      final short = program.copyWith(weeks: 1, rules: {benchId: const AddWeight(step: 2.5)});
      when(db.getProgramMarks(userId, any)).thenAnswer(
        (_) async => [
          ProgramMark(templateId: 't1', at: start.add(const Duration(days: 1)), isWorkout: true),
          ProgramMark(templateId: 't2', at: start.add(const Duration(days: 2)), isWorkout: true),
        ],
      );
      // the mirror mints the id, as the database does
      when(db.createGoal(any, any)).thenAnswer((i) async {
        final goal = i.positionalArguments.first as Goal;
        return Goal(id: 'g1', metric: goal.metric, cadence: goal.cadence, stages: goal.stages);
      });
      when(db.reconcileGoalId(any, any, any)).thenAnswer((_) async {});
      when(api.createGoal(any, any)).thenAnswer((i) async => i.positionalArguments.first as Goal);
      await openPage(
        tester,
        short,
        bases: [
          ProgramBase(id: 'b1', programId: 'p1', exerciseId: benchId, value: 60, at: start),
          ProgramBase(
            id: 'b2',
            programId: 'p1',
            exerciseId: benchId,
            value: 62.5,
            at: start.add(const Duration(days: 2)),
          ),
        ],
      );
      Goals.of(tester.element(find.byType(MaterialApp))).userId = userId;

      await scrollTo(tester, find.byKey(AppKeys.programAgain));
      // the weight reached its 62.5; the three a week is no ratchet to reach
      expect(find.byKey(AppKeys.programGoalKeep('program:p1:$benchId')), findsNothing);
      await tester.tap(find.byKey(AppKeys.programGoalKeep('program:p1:workouts')));
      await tester.pumpTimes();
      final kept = verify(db.createGoal(captureAny, userId)).captured.single as Goal;
      expect(kept.id, isNull);
      expect(kept.metric, GoalMetric.workouts);
      expect(find.text('Kept as a goal'), findsOneWidget);

      await tester.tap(find.byKey(AppKeys.programAgain));
      await tester.pumpTimes();
      final again = verify(db.storeProgramAction(captureAny)).captured.last as ProgramAction;
      expect(again.kind, ProgramActionKind.replay);
      expect(again.week, 1);
    });
  });

  group('from a folder (#348)', () {
    testWidgets('one screen, and the folder\'s templates become the sessions in order', (tester) async {
      answer(.on);
      await openWorkoutTab(tester);

      await tester.tap(find.byTooltip('More options').first);
      await tester.pumpTimes();
      await tester.tap(find.text('Make a program'));
      await tester.pumpTimes();

      expect(find.text('New program'), findsOneWidget);
      expect(find.text('1. Push'), findsOneWidget);
      expect(find.text('2. Pull'), findsOneWidget);

      await tester.tap(find.text('Start program'));
      await tester.pumpTimes();

      final saved = verify(db.storeProgram(captureAny, userId)).captured.last as Program;
      expect(saved.name, 'Split');
      expect(saved.sessions, ['t1', 't2']);
      expect(saved.perWeek, 2);
      expect(saved.weeks, 8);
      final sessions = verify(db.storeTemplates(captureAny, userId: userId)).captured.last as Iterable<Template>;
      expect(sessions.map((session) => session.programId).toSet(), {saved.id});
      // back on the tab, with the program's band where the ask led
      expect(find.byKey(AppKeys.programBand(saved.id)), findsOneWidget);
    });
  });

  group('a session joins a running program (#489)', () {
    // what an assistant added to the program's folder after it started, and a
    // template of the user's elsewhere
    Template unfiled(String id, int order, String name) {
      final draft = Template.empty(id: id, order: order)
        ..name = name
        ..add(bench);
      return Template.fromJson(draft.toMap());
    }

    void withExtras() {
      withProgram();
      when(db.getTemplates(userId)).thenAnswer(
        (_) async => [
          template('t1', 0, 'Push', programId: 'p1'),
          template('t2', 1, 'Pull', programId: 'p1'),
          unfiled('t4', 2, 'Legs'),
          template('t3', 3, 'Arms'),
        ],
      );
      when(api.setTemplateProgram(any, programId: anyNamed('programId'))).thenAnswer(
        (i) async => Template.fromJson({
          ...(i.positionalArguments.single as Template).toMap(),
          'programId': i.namedArguments[#programId],
        }),
      );
    }

    Future<void> openPage(WidgetTester tester) async {
      answer(.on);
      withExtras();
      await openWorkoutTab(tester);
      await tester.tap(find.descendant(of: find.byKey(AppKeys.programBand('p1')), matching: find.text('Split')));
      await tester.pumpTimes();
    }

    Program held(WidgetTester tester) => Programs.of(tester.element(find.byType(MaterialApp))).lookup('p1')!;

    testWidgets("a template in the program's folder joins from its card in two taps", (tester) async {
      answer(.on);
      withExtras();
      await openWorkoutTab(tester);
      final card = find.ancestor(of: find.text('Arms'), matching: find.byType(Card));
      await scrollTo(tester, card);

      await tester.tap(find.descendant(of: card, matching: find.byTooltip('More options')));
      await tester.pumpTimes();
      // a session already in it can leave; this one can join
      expect(find.text('Remove from program'), findsNothing);
      await tester.tap(find.text('Add to program'));
      await tester.pumpTimes();

      final filed = verify(api.setTemplateProgram(captureAny, programId: 'p1')).captured.single as Template;
      expect(filed.id, 't3');
      expect(filed.joined, isNotNull);
      expect(held(tester).sessions, ['t1', 't2', 't3']);
      expect(find.text('Arms is now part of Split'), findsOneWidget);

      await tester.tap(find.text('Undo'));
      await tester.pumpTimes();
      verify(api.setTemplateProgram(any, programId: null)).called(1);
      expect(held(tester).sessions, ['t1', 't2']);
    });

    testWidgets('a template outside any program folder is offered nothing', (tester) async {
      answer(.on);
      withExtras();
      await openWorkoutTab(tester);
      final card = find.ancestor(of: find.text('Legs'), matching: find.byType(Card));
      await scrollTo(tester, card);

      await tester.tap(find.descendant(of: card, matching: find.byTooltip('More options')));
      await tester.pumpTimes();
      expect(find.text('Add to program'), findsNothing);
    });

    testWidgets('off, a card is as it was before programs', (tester) async {
      answer(.off);
      withExtras();
      await openWorkoutTab(tester);
      final card = find.ancestor(of: find.text('Arms'), matching: find.byType(Card));
      await scrollTo(tester, card);

      await tester.tap(find.descendant(of: card, matching: find.byTooltip('More options')));
      await tester.pumpTimes();
      expect(find.text('Add to program'), findsNothing);
    });

    testWidgets("the program's page adds one, picked from its folder first", (tester) async {
      await openPage(tester);
      await scrollTo(tester, find.byKey(AppKeys.programAddSession));
      await tester.tapByKey(AppKeys.programAddSession);
      await tester.pumpTimes();

      final arms = tester.getRect(find.byKey(AppKeys.programSessionCandidate('t3')));
      final legs = tester.getRect(find.byKey(AppKeys.programSessionCandidate('t4')));
      // cards in a grid: first is over, or before on the same row
      expect(
        arms.top < legs.top || (arms.top == legs.top && arms.left < legs.left),
        isTrue,
        reason: "the program's folder first",
      );
      expect(
        find.byKey(AppKeys.programSessionCandidate('t1')),
        findsNothing,
        reason: 'its own sessions are not offered',
      );

      await tester.tapByKey(AppKeys.programSessionCandidate('t4'));
      await tester.pumpTimes();

      verify(api.setTemplateProgram(any, programId: 'p1')).called(1);
      expect(held(tester).sessions, ['t1', 't2', 't4']);
      expect(find.text('Legs is now part of Split'), findsOneWidget);
    });

    testWidgets("a session leaves from its sheet on the program's page, and Undo puts it back", (tester) async {
      await openPage(tester);
      await scrollTo(tester, find.text('Pull'));
      await tester.tap(find.text('Pull'));
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.programRemoveSession);
      await tester.pumpTimes();

      verify(api.setTemplateProgram(any, programId: null)).called(1);
      expect(held(tester).sessions, ['t1']);
      expect(find.text('Pull is no longer part of Split'), findsOneWidget);

      await tester.tap(find.text('Undo'));
      await tester.pumpTimes();
      verify(api.setTemplateProgram(any, programId: 'p1')).called(1);
      expect(held(tester).sessions, ['t1', 't2']);
    });

    testWidgets('on a tablet the page and the picker keep their reading widths', (tester) async {
      // an 11" iPad in landscape: the simulator this was built on is a phone
      tester.view.physicalSize = const Size(1194 * 2, 834 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await openPage(tester);
      await scrollTo(tester, find.byKey(AppKeys.programAddSession));

      expect(tester.getSize(find.byKey(AppKeys.programAddSession)).width, lessThanOrEqualTo(480));

      await tester.tapByKey(AppKeys.programAddSession);
      await tester.pumpTimes();
      expect(tester.getSize(find.byKey(AppKeys.programSessionCandidate('t3'))).width, lessThanOrEqualTo(560));
    });
  });

  group('in the calendar (#391)', () {
    Future<void> openPage(WidgetTester tester, {required DeviceCalendar calendar}) async {
      // Programs never answered: on by default, the calendar with it
      SharedPreferences.setMockInitialValues(pastOnboarding());
      withProgram();
      await openWorkoutTab(tester, calendar: calendar);
      await tester.tap(find.descendant(of: find.byKey(AppKeys.programBand('p1')), matching: find.text('Split')));
      await tester.pumpTimes();
    }

    testWidgets('refused by the OS, the way on is Settings: nothing here can be saved', (tester) async {
      await openPage(tester, calendar: _NoCalendar(denied: true));
      await scrollTo(tester, find.byKey(AppKeys.programCalendarRow));
      await tester.tapByKey(AppKeys.programCalendarRow);
      await tester.pumpTimes();

      expect(find.textContaining("Heart can't see your calendars"), findsOneWidget);
      expect(find.byKey(AppKeys.programCalendarOpenSettings), findsOneWidget);
      expect(find.byKey(AppKeys.programCalendarSave), findsNothing);
      expect(find.text('Cancel'), findsOneWidget);
    });

    testWidgets('with no calendar on the device, the dialog only closes', (tester) async {
      await openPage(tester, calendar: _NoCalendar(denied: false));
      await scrollTo(tester, find.byKey(AppKeys.programCalendarRow));
      await tester.tapByKey(AppKeys.programCalendarRow);
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.programCalendarSave), findsNothing);
      expect(find.byKey(AppKeys.programCalendarOpenSettings), findsNothing);
      await tester.tap(find.text('Close'));
      await tester.pumpTimes();
      expect(find.textContaining('Every event is called'), findsNothing);
    });

    testWidgets('Open Settings closes the dialog on its way out', (tester) async {
      final opened = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.spencerccf.app_settings/methods'),
        (call) async {
          opened.add(call.method);
          return null;
        },
      );
      await openPage(tester, calendar: _NoCalendar(denied: true));
      await scrollTo(tester, find.byKey(AppKeys.programCalendarRow));
      await tester.tapByKey(AppKeys.programCalendarRow);
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.programCalendarOpenSettings);
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.programCalendarOpenSettings), findsNothing);
      expect(opened, hasLength(1));
    });

    testWidgets('calendars that are all read-only are none to add to', (tester) async {
      await openPage(tester, calendar: _NoCalendar(denied: false, readOnly: true));
      await scrollTo(tester, find.byKey(AppKeys.programCalendarRow));
      await tester.tapByKey(AppKeys.programCalendarRow);
      await tester.pumpTimes();

      expect(find.text("There's no calendar on this device Heart can add to."), findsOneWidget);
      expect(find.byKey(AppKeys.programCalendarSave), findsNothing);
      expect(find.text('Close'), findsOneWidget);
    });

    testWidgets('a listing that failed says so, and is not taken for a phone with no calendar', (tester) async {
      await openPage(tester, calendar: _NoCalendar(denied: false, failing: true));
      await scrollTo(tester, find.byKey(AppKeys.programCalendarRow));
      await tester.tapByKey(AppKeys.programCalendarRow);
      await tester.pumpTimes();

      expect(find.textContaining("Heart couldn't read your calendars"), findsOneWidget);
      expect(find.byKey(AppKeys.programCalendarSave), findsNothing);
    });

    testWidgets('a row on the page; a calendar and days put the sessions in it, titled one plain word', (
      tester,
    ) async {
      final calendar = _Calendar();
      await openPage(tester, calendar: calendar);
      await scrollTo(tester, find.byKey(AppKeys.programCalendarRow));
      // nothing asks the OS until the user opens the setup
      expect(calendar.listed, 0);

      await tester.tapByKey(AppKeys.programCalendarRow);
      await tester.pumpTimes();
      expect(calendar.listed, 1);
      // what an event will say, before anything is saved
      expect(find.textContaining('Every event is titled just “Training”'), findsOneWidget);
      // calendars under their accounts; one Heart cannot write to is there,
      // greyed, saying why
      expect(find.text('iCloud'), findsOneWidget);
      expect(find.text("Read-only: Heart can't add to it"), findsOneWidget);
      await tester.ensureVisible(find.byKey(AppKeys.programCalendarChoice('c2')));
      expect(tester.widget<ListTile>(find.byKey(AppKeys.programCalendarChoice('c2'))).enabled, isFalse);
      // the iPhone's hint about Google calendars is the iPhone's alone
      expect(find.byKey(AppKeys.programCalendarSettings), findsNothing);

      // every day, so the next session falls today
      for (final day in ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday']) {
        final toggle = find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.label == day);
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
      }
      await tester.ensureVisible(find.byKey(AppKeys.programCalendarChoice('c1')));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.programCalendarChoice('c1'));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.programCalendarSave);
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.programCalendarSave), findsNothing, reason: 'saved and closed');
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpTimes();

      final edited = verify(api.editProgram(captureAny)).captured.last as Program;
      expect(edited.days, {1, 2, 3, 4, 5, 6, 7});
      expect(calendar.events, isNotEmpty);
      final (calendarId, first) = calendar.events.values.first;
      expect(calendarId, 'c1');
      // the same neutral word on every event, whatever the program is called
      expect(calendar.events.values.map((event) => event.$2.title).toSet(), {'Training'});
      expect(first.description, contains('Split · Push'));
      expect(first.url, endsWith('/workout/programs/p1/sessions/t1?week=1'));
      expect(first.time, isNull);
      expect(find.byKey(AppKeys.programCalendarRow), findsOneWidget);
    });

    testWidgets('on a phone, Remove has a line of its own and Cancel sits with Save', (tester) async {
      final calendar = _Calendar();
      await openPage(tester, calendar: calendar);
      final context = tester.element(find.byType(Scaffold).last);
      await ProgramCalendars.of(context).set('p1', (calendarId: 'c1', calendar: 'Home', time: null));
      await tester.pumpTimes();
      await scrollTo(tester, find.byKey(AppKeys.programCalendarRow));
      await tester.tapByKey(AppKeys.programCalendarRow);
      await tester.pumpTimes();
      // a phone's width, once over the page: the Workout tab's header under
      // the test font overflows a phone by itself
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpTimes();

      final remove = tester.getRect(find.byKey(AppKeys.programCalendarRemove));
      final save = tester.getRect(find.byKey(AppKeys.programCalendarSave));
      final cancel = tester.getRect(find.text('Cancel'));
      expect(save.center.dy, closeTo(cancel.center.dy, 1), reason: 'Cancel and Save on one line');
      expect(remove.bottom, lessThanOrEqualTo(cancel.top), reason: 'Remove above them');
      expect(find.text('Remove from calendar'), findsOneWidget);
    });

    testWidgets('left out of Programs, its events go and the setting stays', (tester) async {
      final calendar = _Calendar();
      await openPage(tester, calendar: calendar);
      final context = tester.element(find.byType(Scaffold).last);
      final programs = Programs.of(context);
      await programs.update(programs.lookup('p1')!.copyWith(days: {1, 2, 3, 4, 5, 6, 7}));
      await ProgramCalendars.of(context).set('p1', (calendarId: 'c1', calendar: 'Home', time: 18 * 60));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpTimes();
      expect(calendar.events, isNotEmpty);
      expect(calendar.events.values.first.$2.time, 18 * 60);

      final preferences = Preferences.of(context)..setOption(.programsCalendar, on: false);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpTimes();

      expect(calendar.events, isEmpty);
      expect(ProgramCalendars.of(context).settingOf('p1'), isNotNull);
      expect(find.byKey(AppKeys.programCalendarRow), findsNothing);
      // an add-on, not a part: leaving it out leaves Programs on
      expect(preferences.isOn(.programs), isTrue);
    });

    group('its links', () {
      Future<HeartRouter> follow(WidgetTester tester, String link) async {
        answer(.on);
        withProgram();
        await openWorkoutTab(tester);
        final router = HeartRouter.of(tester.element(find.byType(MaterialApp)));
        router.config.go(link);
        // the link's bounded wait for the active workout, which a widget
        // test's startup never resolves
        await tester.pump(const Duration(seconds: 11));
        await tester.pumpTimes();
        return router;
      }

      String location(HeartRouter router) => router.config.routerDelegate.currentConfiguration.uri.path;

      testWidgets('one still ahead starts its session', (tester) async {
        when(db.getProgramWorkouts(userId, 'p1')).thenAnswer((_) async => <Workout>[]);
        await follow(tester, '/workout/programs/p1/sessions/t2?week=1');

        final context = tester.element(find.byType(MaterialApp));
        expect(Workouts.of(context).activeWorkout?.name, 'Pull');
      });

      testWidgets('one set aside opens its skip in History, and starts nothing', (tester) async {
        final skip = TrainingSkip(id: 'k1', at: DateTime.utc(2026, 10, 6, 8), templateId: 't1', programId: 'p1');
        when(db.getSkips(userId)).thenAnswer((_) async => [skip]);
        when(api.getSkips()).thenAnswer((_) async => [skip]);
        when(db.getProgramWorkouts(userId, 'p1')).thenAnswer((_) async => <Workout>[]);
        final router = await follow(tester, '/workout/programs/p1/sessions/t1?week=1');

        expect(location(router), '/history/skips/k1');
        expect(find.byKey(AppKeys.skipPage), findsOneWidget);
        expect(Workouts.of(tester.element(find.byType(MaterialApp))).activeWorkout, isNull);
      });

      testWidgets('a skip whose program was deleted still opens, with no way on to it', (tester) async {
        final skip = TrainingSkip(id: 'k2', at: DateTime.utc(2026, 10, 6, 8), templateId: 't1');
        when(db.getSkips(userId)).thenAnswer((_) async => [skip]);
        when(api.getSkips()).thenAnswer((_) async => [skip]);
        when(db.getProgramWorkouts(userId, 'p1')).thenAnswer((_) async => <Workout>[]);
        await follow(tester, '/history/skips/k2');

        expect(find.byKey(AppKeys.skipPage), findsOneWidget);
        expect(find.byKey(AppKeys.skipOpenProgram), findsNothing);
      });

      testWidgets('a session no longer in the program opens the program', (tester) async {
        when(db.getProgramWorkouts(userId, 'p1')).thenAnswer((_) async => <Workout>[]);
        final router = await follow(tester, '/workout/programs/p1/sessions/gone?week=1');

        expect(location(router), '/workout/programs/p1');
      });
    });
  });

  group('what the program goes easy on (#355)', () {
    // the go-easy map (#396), cut to two areas
    final map = jsonEncode({
      'version': 1,
      'areas': {
        for (final (key, name) in [('lower_back', 'Lower back'), ('knee', 'Knee')])
          key: {
            'name': {'en': name},
            'easierOn': {'en': 'Easier on your ${name.toLowerCase()}'},
            'easier': [
              {
                'category': ['Barbell'],
              },
            ],
          },
      },
    });

    Future<void> openPage(WidgetTester tester, {Set<String> listed = const {}, bool published = true}) async {
      answer(.on);
      withProgram();
      when(cdn.getGoEasy(etag: anyNamed('etag'))).thenAnswer(
        (_) async => switch (published) {
          true => (body: map, etag: null),
          false => throw Exception('403'),
        },
      );
      when(db.getContent(any)).thenAnswer((_) async => null);
      when(db.storeContent(any, body: anyNamed('body'), etag: anyNamed('etag'))).thenAnswer((_) async {});
      when(db.getGoEasy(any)).thenAnswer((_) async => listed);
      await openWorkoutTab(tester);
      await GoEasy.of(tester.element(find.byType(MaterialApp))).ensure();
      await tester.tap(find.descendant(of: find.byKey(AppKeys.programBand('p1')), matching: find.text('Split')));
      await tester.pumpTimes();
    }

    testWidgets("the page's rows share one ink and one column of chevrons", (tester) async {
      await openPage(tester);
      await scrollTo(tester, find.byKey(AppKeys.programConstraint));
      expect(find.byKey(AppKeys.programCalendarRow), findsOneWidget);

      // every row of the page proper: a card's tile is the card's
      final rows = tester.widgetList<ListTile>(
        find.descendant(of: find.byType(ProgramPage), matching: find.byType(ListTile)).hitTestable(),
      );
      expect(rows.length, greaterThan(2));
      expect(rows.map((each) => each.contentPadding).toSet(), {GoEasyRow.padding});
      expect(rows.map((each) => each.shape).toSet(), {GoEasyRow.shape});

      final chevrons = find
          .descendant(of: find.byType(ProgramPage), matching: find.byIcon(Icons.chevron_right_rounded))
          .evaluate()
          .map((each) => each.renderObject! as RenderBox)
          .toList();
      expect(chevrons.length, greaterThan(1));
      expect({for (final box in chevrons) box.localToGlobal(box.size.topRight(Offset.zero)).dx}, hasLength(1));
    });

    testWidgets('the page names it, and a choice is the program\'s, synced with it', (tester) async {
      await openPage(tester);
      await scrollTo(tester, find.byKey(AppKeys.programConstraint));
      expect(find.text('Nothing in particular'), findsOneWidget);

      await tester.tapByKey(AppKeys.programConstraint);
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.programConstraintChoice('lower_back'));
      await tester.pumpTimes();

      final sent = verify(api.editProgram(captureAny)).captured.last as Program;
      expect(sent.constraint, 'lower_back');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpTimes();
      expect(find.text('Lower back'), findsOneWidget);

      await tester.tapByKey(AppKeys.programConstraint);
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.programConstraintChoice(null));
      await tester.pumpTimes();
      expect((verify(api.editProgram(captureAny)).captured.last as Program).constraint, isNull);
    });

    testWidgets("the user's own list never becomes the program's, nor moves with it", (tester) async {
      await openPage(tester, listed: {'knee'});
      await scrollTo(tester, find.byKey(AppKeys.programConstraint));
      expect(
        find.text('Nothing in particular'),
        findsOneWidget,
        reason: 'the list on this phone suggests nothing here',
      );

      await tester.tapByKey(AppKeys.programConstraint);
      await tester.pumpTimes();
      final knee = tester.widget<ChoiceChip>(find.byKey(AppKeys.programConstraintChoice('knee')));
      expect(knee.selected, isFalse);
      await tester.tapByKey(AppKeys.programConstraintChoice('lower_back'));
      await tester.pumpTimes();

      final sent = verify(api.editProgram(captureAny)).captured.last as Program;
      expect(jsonEncode(sent.toMap()), isNot(contains('knee')));
      verifyNever(db.storeGoEasy(any, any));
    });

    testWidgets('no map published, no row: there is nothing to name it by', (tester) async {
      await openPage(tester, published: false);
      expect(find.byKey(AppKeys.programConstraint), findsNothing);
    });
  });
}

/// A device that said no to the calendar, or one with none.
class _NoCalendar extends _Calendar {
  final bool denied;
  final bool readOnly;
  final bool failing;

  new({required this.denied, this.readOnly = false, this.failing = false});

  @override
  Future<List<CalendarChoice>> calendars() async {
    if (denied) throw const CalendarDenied();
    if (failing) throw StateError('no provider');
    if (!readOnly) return const [];
    return [
      (id: 'c2', title: 'US Holidays', account: 'Subscribed', color: const Color(0xFF33CC66), writable: false),
    ];
  }
}

/// The device's calendars, as far as a test needs them: one to pick, and the
/// events written to it, by id.
class _Calendar implements DeviceCalendar {
  final events = <String, (String, CalendarEventDraft)>{};
  var listed = 0;
  var _next = 0;

  @override
  Future<List<CalendarChoice>> calendars() async {
    listed++;
    return [
      (id: 'c1', title: 'Home', account: 'iCloud', color: const Color(0xFF3366FF), writable: true),
      (
        id: 'c2',
        title: 'US Holidays',
        account: 'Subscribed Calendars',
        color: const Color(0xFF33CC66),
        writable: false,
      ),
    ];
  }

  @override
  Future<String> create(String calendarId, CalendarEventDraft event) async {
    final id = 'e${_next++}';
    events[id] = (calendarId, event);
    return id;
  }

  @override
  Future<void> delete(String eventId) async => events.remove(eventId);
}

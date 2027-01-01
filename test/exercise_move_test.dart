import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart/core/utils/scrolls.dart';
import 'package:heart/presentation/routes/exercises/exercises.dart';
import 'package:heart/presentation/widgets/exercises/exercises.dart' show ExerciseItem;
import 'package:heart_api/heart_api.dart' show ExerciseMoveRefusal, ExerciseMoveRefused;
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:heart_state/src/sync_worker.dart';
import 'package:material_ui/material_ui.dart' hide Page;
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/exercise_detail_test_helpers.dart';

/// Moving an exercise's history onto another, from its page (#338).
void main() {
  Exercise lift(String name, {bool mine = false, String category = 'Barbell'}) {
    return Exercise.fromJson({
      'id': 'id-$name',
      'name': name,
      'category': category,
      'target': 'Chest',
      'own': mine ? 1 : 0,
    });
  }

  final bench = lift('Bench Press');
  final incline = lift('Incline Bench Press');
  final custom = lift('My Bench', mine: true);
  final dumbbell = lift('Dumbbell Bench Press', category: 'Dumbbell');
  final cycling = lift('Cycling', category: 'Cardio');
  final assisted = lift('Assisted Dip', category: 'Assisted Body Weight');
  // made offline, and refused (#917): the account has neither yet
  final owed = lift('My Press', mine: true);
  final refused = lift('My Fly', mine: true);

  late _Moves moves;
  late RemoteAccess access;
  late Exercises exercises;
  // the worker of the one built last: what a test waits on before its own
  late SyncWorker worker;
  late Exercises Function(_Pending pending) build;
  late Workouts workouts;
  late Preferences preferences;

  setUp(() async {
    // Programs is on by default and would read its own providers, which this
    // test of a widget without them does not build
    SharedPreferences.setMockInitialValues({'feature-programs': 'off'});
    preferences = Preferences();
    await preferences.init();

    moves = _Moves();
    access = RemoteAccess();

    final service = MockExerciseService();
    when(service.getExercises(userId: anyNamed('userId')))
        .thenAnswer((_) async => (null, <Exercise>[custom, owed, refused]));
    when(service.getExerciseUnits(any)).thenAnswer((_) async => {});
    final library = MockExerciseLibraryService();
    when(library.getLibrary(cached: anyNamed('cached'))).thenAnswer(
      (_) async => (
        (exercises: [bench, incline, dumbbell, cycling, assisted], glossary: SearchGlossary.empty()),
        (version: 'run-1', locale: 'en', etag: null),
      ),
    );
    final catalog = MockLocalCatalogService();
    when(
      catalog.storeCatalog(any, stamp: anyNamed('stamp'), glossary: anyNamed('glossary')),
    ).thenAnswer((_) async {});
    final remote = MockRemoteExerciseService();
    when(remote.getOwnExercises()).thenAnswer((_) async => [custom]);
    when(remote.makeExercise(any)).thenThrow(Exception('Connection failed'));
    final preferenceService = MockRemoteExercisePreferenceService();
    when(preferenceService.getExercisePreferences()).thenAnswer((_) async => []);
    build = (pending) => Exercises(
      remoteService: remote,
      service: service,
      libraryService: library,
      catalogService: catalog,
      preferenceService: preferenceService,
      moveService: moves,
      remote: access,
      pendingService: pending,
      // no try of its own after an offline stop: no timer outlives the test
      worker: worker = SyncWorker(offlineRetry: const []),
    )..userId = 'u1';
    exercises = build(_Pending({owed.id: .created, refused.id: .refused}));
    await exercises.init();
    // the library behind what the device held (#915)
    await exercises.refreshing;
    // and the worker done with the launch's jobs, before the test's own
    await worker.settled;

    workouts = Workouts(service: MockWorkoutService(), remoteService: MockRemoteWorkoutService())..userId = 'u1';
  });

  Future<List<Exercise>> pump(WidgetTester tester, Exercise exercise, {bool movable = true}) async {
    final moved = <Exercise>[];
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final templates = MockTemplateService();
    when(templates.getTemplates(any)).thenAnswer((_) async => <Template>[]);
    final timers = MockTimersService();
    when(timers.getTimers(any)).thenAnswer((_) async => <String, int>{});
    final previous = MockPreviousExerciseService();
    when(previous.getPreviousSets(any)).thenAnswer((_) async => {});
    final charts = MockLocalChartService();
    when(charts.getCharts(any)).thenAnswer((_) async => <DashboardChart>[]);
    when(charts.saveChart(any, any)).thenAnswer((_) async => 'saved');

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<Exercises>.value(value: exercises),
          ChangeNotifierProvider<Workouts>.value(value: workouts),
          ChangeNotifierProvider<Preferences>.value(value: preferences),
          ChangeNotifierProvider<Charts>(create: (_) => Charts(service: charts)..userId = 'u1'),
          ChangeNotifierProvider<Goals>(
            create: (_) => Goals(service: FakeGoalService(), remoteService: FakeGoalService()),
          ),
          ChangeNotifierProvider<Templates>(
            create: (_) => Templates(
              service: templates,
              remoteService: MockRemoteTemplateService(),
              configService: MockRemoteConfigService(),
              folderService: _UnusedFolders(),
              remoteFolderService: _UnusedRemoteFolders(),
              filingService: _UnusedFiling(),
            )..userId = 'u1',
          ),
          ChangeNotifierProvider<Timers>(create: (_) => Timers(service: timers)..userId = 'u1'),
          ChangeNotifierProvider<Programs>(
            create: (_) => Programs(
              service: MockLocalProgramService(),
              remoteService: MockRemoteProgramService(),
              templates: templates,
            ),
          ),
          ChangeNotifierProvider<PreviousExercises>(
            create: (_) => PreviousExercises(service: previous)..userId = 'u1',
          ),
          Provider<Scrolls>.value(value: Scrolls()),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: localizationsDelegates,
          supportedLocales: L.supportedLocales,
          home: Scaffold(
            body: ExerciseDetailPage(
              exercise: exercise,
              onTapWorkout: (_) async {},
              initialTab: 'history',
              onHistoryMoved: switch (movable) {
                true => moved.add,
                false => null,
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return moved;
  }

  L copy(WidgetTester tester) => L.of(tester.element(find.byType(Scaffold).first));

  testWidgets('a library exercise gets a menu holding only the move', (tester) async {
    await pump(tester, bench);
    final l = copy(tester);

    await tester.tap(find.byTooltip(l.exerciseOptions));
    await tester.pumpAndSettle();

    expect(find.text(l.moveHistory), findsOneWidget);
    expect(find.text(l.archive), findsNothing);
    expect(find.text(l.edit), findsNothing);
  });

  testWidgets('no account, no destination, or a running workout holding it: no move, and no empty menu', (
    tester,
  ) async {
    access.account = false;
    await pump(tester, bench);
    final l = copy(tester);
    expect(find.byTooltip(l.exerciseOptions), findsNothing);

    access.account = true;
    await pump(tester, bench, movable: false);
    expect(find.byTooltip(l.exerciseOptions), findsNothing);

    // a workout running without it leaves the move be
    await workouts.startWorkout(source: .blank, name: 'Now');
    await pump(tester, bench);
    expect(find.byTooltip(l.exerciseOptions), findsOneWidget);

    // with it, those sets would stay behind on the source
    await workouts.startExercise(bench);
    await tester.pumpAndSettle();
    expect(find.byTooltip(l.exerciseOptions), findsNothing);
  });

  testWidgets('pick a target, read what the move does, then move', (tester) async {
    final moved = await pump(tester, custom);
    final l = copy(tester);

    await tester.tap(find.byTooltip(l.exerciseOptions));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.moveHistory));
    await tester.pumpAndSettle();

    // the picker; the source is there, and tapping it is not an answer
    await tester.tap(find.text(custom.name).last);
    await tester.pumpAndSettle();
    expect(moves.calls, isEmpty);

    await tester.tap(find.text(bench.name).last);
    await tester.pumpAndSettle();

    expect(find.text(l.moveHistoryTitle(bench.name)), findsOneWidget);
    expect(moves.calls, [(custom.id, bench.id, true)]);
    final lines = [
      '${l.moveHistoryLogged(12)} · ${l.moveHistoryTemplates(2)} · ${l.moveHistoryGoals(1)}',
      l.moveHistoryPreferenceDropped(bench.name, custom.name),
      l.moveHistorySourceDeleted(custom.name),
      l.moveHistoryFinal,
    ];
    expect(find.text(lines.join('\n')), findsOneWidget);

    await tester.tap(find.text(l.moveHistoryAction));
    await tester.pumpAndSettle();

    expect(moves.calls.last, (custom.id, bench.id, false));
    expect(moves.mirrored, [custom.id]);
    expect(moved, [bench]);
    expect(exercises.lookup(custom.id), isNull);
    expect(find.text(l.moveHistoryDone(bench.name)), findsOneWidget);
  });

  testWidgets('a move out past the deadline says it is still going, then that it is done (#917)', (tester) async {
    final moved = await pump(tester, custom);
    final l = copy(tester);
    await tester.tap(find.byTooltip(l.exerciseOptions));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.moveHistory));
    await tester.pumpAndSettle();
    await tester.tap(find.text(bench.name).last);
    await tester.pumpAndSettle();
    final slow = moves.heldMove = Completer<void>();

    await tester.tap(find.text(l.moveHistoryAction));
    await tester.pump();
    await tester.pump(SyncWorker.defaultDeadline + const Duration(seconds: 1));
    await tester.pump();

    expect(find.text(l.moveHistoryStillGoing(bench.name)), findsOneWidget);
    expect(find.text(l.moveHistoryFailed), findsNothing);

    slow.complete();
    await tester.pumpAndSettle();

    expect(find.text(l.moveHistoryDone(bench.name)), findsOneWidget);
    expect(moved, [bench]);
    expect(moves.calls.where((each) => !each.$3), hasLength(1), reason: 'asked once');
  });

  testWidgets("a slow move landing closes its own 'still moving', never another snack showing (#917)", (
    tester,
  ) async {
    await pump(tester, custom);
    final l = copy(tester);
    await tester.tap(find.byTooltip(l.exerciseOptions));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.moveHistory));
    await tester.pumpAndSettle();
    await tester.tap(find.text(bench.name).last);
    await tester.pumpAndSettle();
    final slow = moves.heldMove = Completer<void>();
    await tester.tap(find.text(l.moveHistoryAction));
    await tester.pump();
    await tester.pump(SyncWorker.defaultDeadline + const Duration(seconds: 1));
    await tester.pump();
    // its "still moving" timed out, and something else is said meanwhile
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    ScaffoldMessenger.of(tester.element(find.byType(Scaffold).first)).showSnackBar(
      const SnackBar(content: Text('Rest over'), duration: Duration(seconds: 4)),
    );
    await tester.pumpAndSettle();
    expect(find.text(l.moveHistoryStillGoing(bench.name)), findsNothing);
    expect(find.text('Rest over'), findsOneWidget);

    slow.complete();
    // landed: its "done" waits its turn behind what shows
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Rest over'), findsOneWidget, reason: 'not dismissed by the landing');
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('a move the session ended before says nothing of a failure (#917)', (tester) async {
    await pump(tester, custom);
    final l = copy(tester);

    await tester.tap(find.byTooltip(l.exerciseOptions));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.moveHistory));
    await tester.pumpAndSettle();
    await tester.tap(find.text(bench.name).last);
    await tester.pumpAndSettle();
    // another preview out, slow: the move waits its turn behind it
    final slow = moves.held = Completer<void>();
    final out = exercises.previewMove(custom, bench);
    await tester.pump();
    await tester.tap(find.text(l.moveHistoryAction));
    await tester.pump();

    // the session ends while the move waits: it is never asked
    exercises.onSignOut();
    slow.complete();
    await out;
    await tester.pumpAndSettle();

    expect(moves.calls.where((each) => !each.$3), isEmpty);
    expect(find.text(l.moveHistoryFailed), findsNothing);
    expect(find.text(l.moveHistoryDone(bench.name)), findsNothing);
  });

  testWidgets('the picker offers only exercises whose sets hold the same columns', (tester) async {
    final moved = await pump(tester, custom);
    final l = copy(tester);

    await tester.tap(find.byTooltip(l.exerciseOptions));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.moveHistory));
    await tester.pumpAndSettle();

    // a ride's distance and time, and an assisted weight, would not read as a
    // press: listed, greyed, and a tap is no answer
    for (final exercise in [cycling, assisted]) {
      final row = find.ancestor(of: find.text(exercise.name), matching: find.byType(ExerciseItem));
      expect(tester.widget<ExerciseItem>(row).enabled, isFalse);
      await tester.tap(find.text(exercise.name));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text(l.moveHistoryIncompatible(exercise.name, custom.name)), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 2));
      expect(moves.calls, isEmpty);
    }

    // weight × reps takes weight × reps, whatever holds the weight
    final row = find.ancestor(of: find.text(dumbbell.name), matching: find.byType(ExerciseItem));
    expect(tester.widget<ExerciseItem>(row).enabled, isTrue);
    await tester.tap(find.text(dumbbell.name));
    await tester.pumpAndSettle();
    expect(moves.calls, [(custom.id, dumbbell.id, true)]);
    expect(moved, isEmpty);
  });

  testWidgets('the picker greys an exercise the account has yet to have, and says why (#917)', (tester) async {
    await pump(tester, custom);
    final l = copy(tester);

    await tester.tap(find.byTooltip(l.exerciseOptions));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.moveHistory));
    await tester.pumpAndSettle();

    for (final exercise in [owed, refused]) {
      final row = find.ancestor(of: find.text(exercise.name), matching: find.byType(ExerciseItem));
      expect(tester.widget<ExerciseItem>(row).enabled, isFalse);
      await tester.tap(find.text(exercise.name));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text(l.moveHistoryNotSaved(exercise.name)), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 2));
      expect(moves.calls, isEmpty);
    }
  });

  testWidgets("one the device can't yet tell is on the account is greyed for that, not as unsaved (#917)", (
    tester,
  ) async {
    exercises = build(_Pending({})..fails = true);
    await exercises.init();
    await exercises.refreshing;
    await worker.settled;
    await pump(tester, bench);
    final l = copy(tester);

    await tester.tap(find.byTooltip(l.exerciseOptions));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.moveHistory));
    await tester.pumpAndSettle();

    final row = find.ancestor(of: find.text(custom.name), matching: find.byType(ExerciseItem));
    expect(tester.widget<ExerciseItem>(row).enabled, isFalse);
    await tester.tap(find.text(custom.name));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text(l.moveHistoryNotKnown(custom.name)), findsOneWidget);
    expect(find.text(l.moveHistoryNotSaved(custom.name)), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 2));
  });

  testWidgets('an exercise the account has yet to have offers no move of its own (#917)', (tester) async {
    await pump(tester, owed);
    final l = copy(tester);

    if (find.byTooltip(l.exerciseOptions).evaluate().isNotEmpty) {
      await tester.tap(find.byTooltip(l.exerciseOptions));
      await tester.pumpAndSettle();
    }
    expect(find.text(l.moveHistory), findsNothing);
  });

  testWidgets('a refused preview says so and offers no Move', (tester) async {
    moves.refuse = .unknownExercise;
    final moved = await pump(tester, bench);
    final l = copy(tester);

    await tester.tap(find.byTooltip(l.exerciseOptions));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.moveHistory));
    await tester.pumpAndSettle();
    await tester.tap(find.text(incline.name).last);
    await tester.pumpAndSettle();

    expect(find.text(l.moveHistoryGone), findsOneWidget);
    expect(find.text(l.moveHistoryAction), findsNothing);

    await tester.tap(find.text(l.cancel));
    await tester.pumpAndSettle();
    expect(moved, isEmpty);
    expect(moves.mirrored, isEmpty);
  });

  testWidgets('a target the server finds incompatible says why, and offers no Move', (tester) async {
    moves.refuse = .incompatibleExercise;
    await pump(tester, bench);
    final l = copy(tester);

    await tester.tap(find.byTooltip(l.exerciseOptions));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.moveHistory));
    await tester.pumpAndSettle();
    await tester.tap(find.text(incline.name).last);
    await tester.pumpAndSettle();

    expect(find.text(l.moveHistoryIncompatible(incline.name, bench.name)), findsOneWidget);
    expect(find.text(l.moveHistoryAction), findsNothing);
  });
}

class _Moves implements ExerciseMoveService {
  final calls = <(String, String, bool)>[];
  final mirrored = <String>[];
  ExerciseMoveRefusal? refuse;

  /// Holds the next preview until completed: the server slow to answer.
  Completer<void>? held;

  /// Holds the next move until completed.
  Completer<void>? heldMove;

  @override
  Future<ExerciseMoveReport> move(String sourceId, String targetId, {bool dryRun = false}) async {
    calls.add((sourceId, targetId, dryRun));
    if (refuse case final reason?) throw ExerciseMoveRefused(reason);
    if (dryRun && held != null) {
      final gate = held!;
      held = null;
      await gate.future;
    }
    if (!dryRun && heldMove != null) {
      final gate = heldMove!;
      heldMove = null;
      await gate.future;
    }
    return ExerciseMoveReport(
      sourceId: sourceId,
      targetId: targetId,
      dryRun: dryRun,
      workoutExercises: 12,
      templateExercises: 2,
      preferences: 0,
      preferencesDropped: 1,
      chartPreferences: 0,
      goals: 1,
      sourceDeleted: true,
    );
  }

  @override
  Future<void> mirror(ExerciseMoveReport report, {required String userId}) async {
    mirrored.add(report.sourceId);
  }
}

// The template filing services: nothing in a move reaches them.
class _UnusedFolders extends Fake implements LocalTemplateFolderService;

class _UnusedRemoteFolders extends Fake implements ApiTemplateFolderService;

class _UnusedFiling extends Fake implements RemoteTemplateFilingService;

/// Marks kept in memory (#917).
class _Pending implements PendingExerciseEditService {
  new(this.marked);

  final Map<String, PendingExerciseEdit> marked;

  /// Whether reading the marks fails: the store busy.
  bool fails = false;

  @override
  Future<Map<String, PendingExerciseEdit>> read(String userId) async {
    if (fails) throw StateError('locked');
    return {...marked};
  }

  @override
  Future<void> mark(String exerciseId, String userId, PendingExerciseEdit? edit) async {
    switch (edit) {
      case final PendingExerciseEdit edit:
        marked[exerciseId] = edit;
      case null:
        marked.remove(exerciseId);
    }
  }

  @override
  Future<void> made(Exercise exercise, String userId, {bool unnumbered = false}) => mark(exercise.id, userId, .created);

  @override
  Future<Map<String, String>> numbered(String userId) async => {};

  @override
  Future<void> numberedFrom(String exerciseId, String userId, String? base) async {}

  @override
  Future<void> numberedAs(Exercise exercise, String userId, String base) async {}
}

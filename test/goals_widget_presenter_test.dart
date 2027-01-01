import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/core/env/goals_widget.dart';
import 'package:heart/presentation/navigation/goals_widget.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';

/// The platform's layer, remembering every snapshot it was told.
class _Recorder implements GoalsWidget {
  final told = <GoalsSnapshot?>[];

  @override
  Future<void> setGoals(GoalsSnapshot? snapshot) async => told.add(snapshot);
}

/// This account's goals, as the device holds them.
class _Goals extends Fake implements LocalGoalService {
  final goals = <Goal>[];

  @override
  Future<Iterable<Goal>> getTargetUserGoals({
    required String requesterId,
    required String targetUserId,
    bool archived = false,
  }) async {
    return goals.where((each) => each.archived == archived).toList();
  }
}

void main() {
  const userId = 'u1';
  final bench = Exercise(name: 'Bench Press', category: .barbell, target: .chest);

  late Goals goals;
  late Workouts workouts;
  late MockWorkoutService workoutService;
  late MockRemoteWorkoutService remote;
  late Preferences preferences;
  late Exercises exercises;
  late Auth auth;
  late Stats stats;
  late MockLocalStatsService statsService;
  late _Recorder recorder;

  /// This week's workouts, as the mirror counts them.
  var thisWeek = 0;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = Preferences();
    await preferences.init();
    // no program sets a goal aside here
    preferences
      ..setFeature(.programs, on: false)
      ..setFeature(.yourCoach, on: false);

    final local = _Goals()
      ..goals.add(
        Goal(
          id: 'g1',
          metric: .workouts,
          cadence: .week,
          stages: [GoalStage(id: 's0', target: 4)],
        ),
      );
    goals = Goals(service: local, remoteService: local, remote: RemoteAccess(allowed: false))..userId = userId;

    workoutService = MockWorkoutService();
    remote = MockRemoteWorkoutService();
    workouts = Workouts(service: workoutService, remoteService: remote)..userId = userId;

    final exerciseService = MockExerciseService();
    when(exerciseService.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [bench]));
    when(exerciseService.getExerciseUnits(any)).thenAnswer((_) async => <String, MeasurementUnit>{});
    exercises = Exercises(
      service: exerciseService,
      remoteService: MockRemoteExerciseService(),
      libraryService: MockExerciseLibraryService(),
      catalogService: MockLocalCatalogService(),
      preferenceService: MockRemoteExercisePreferenceService(),
      remote: RemoteAccess(allowed: false),
    )..userId = userId;

    final accounts = MockAccountService();
    when(accounts.isAuthenticated).thenReturn(false);
    auth = Auth(
      service: accounts,
      firebase: MockFirebaseAuth(
        signedIn: true,
        mockUser: MockUser(uid: userId, email: 'muffin@heart.test'),
      ),
    );

    thisWeek = 1;
    statsService = MockLocalStatsService();
    when(
      statsService.getWorkoutCountBetween(any, any, userId: anyNamed('userId')),
    ).thenAnswer((_) async => thisWeek);
    stats = Stats(onError: null, service: statsService)..userId = userId;

    recorder = _Recorder();
  });

  tearDown(() {
    preferences.dispose();
    auth.dispose();
  });

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<Preferences>.value(value: preferences),
          ChangeNotifierProvider<Goals>.value(value: goals),
          ChangeNotifierProvider<Workouts>.value(value: workouts),
          ChangeNotifierProvider<Exercises>.value(value: exercises),
          ChangeNotifierProvider<Auth>.value(value: auth),
          ChangeNotifierProvider<Stats>.value(value: stats),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: localizationsDelegates,
          supportedLocales: L.supportedLocales,
          home: GoalsWidgetPresenter(widget: recorder, child: const SizedBox.shrink()),
        ),
      ),
    );
    await tester.pump();
  }

  // a workout moved into this week leaves History as many workouts as it
  // had: the widget re-read only when that number changed
  testWidgets('a workout moved into this week is told, though History holds as many as before', (tester) async {
    final now = DateTime.now().toUtc();
    final moved = Workout(name: 'Push')
      ..start = now.subtract(const Duration(days: 30))
      ..end = now.subtract(const Duration(days: 30)).add(const Duration(hours: 1));
    moved.add(bench).first
      ..setMeasurements(weight: 60, reps: 5)
      ..isCompleted = true;
    when(workoutService.getWorkoutHistory(userId)).thenAnswer((_) async => [moved]);
    when(workoutService.finishWorkout(any, any)).thenAnswer((_) async {});

    await pump(tester);
    await tester.runAsync(() async {
      await (goals.init(), exercises.init(), workouts.initHistory()).wait;
    });
    await tester.pumpAndSettle();
    final first = recorder.told.last!.goals.single.status;

    // moved to today: the mirror now counts it in this week
    when(remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name'))).thenAnswer(
      (_) async => moved,
    );
    thisWeek = 2;
    await tester.runAsync(() => workouts.editWorkoutTimes(moved.id, start: now.subtract(const Duration(hours: 2))));
    await tester.pumpAndSettle();

    expect(workouts.history, hasLength(1));
    expect(recorder.told.last!.goals.single.status, isNot(first));
  });
}

// The whole load (#624): the weight logged is one dumbbell, or one side, and
// volume counts the implements and the sides done. Here, what the app counts
// in memory and shows; the queries' half is heart_db's `whole_load_test`.
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/core/utils/records.dart';
import 'package:heart/core/utils/training_days.dart';
import 'package:heart/core/utils/visual.dart' show dialogWidth;
import 'package:heart/presentation/routes/history/history.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/exercises/new_exercise_dialog.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/workout/workout_detail.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

final _bench = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
final _press = Exercise(name: 'Muffin Press', category: .dumbbell, target: .chest, implementCount: 2);
final _row = Exercise(name: 'Muffin Row', category: .dumbbell, target: .back, oneSided: true);

ExerciseSet _done(Exercise exercise, double weight, int reps, {SetSides? sides}) {
  return ExerciseSet(exercise, weight: weight, reps: reps, sides: sides)..isCompleted = true;
}

/// A finished workout of the ticket's cases: a barbell, a dumbbell in each
/// hand, a single-arm row on both sides and one on the left alone.
Workout _session() {
  final workout = Workout(name: 'Muffin day')..start = DateTime(2026, 12, 5, 8);
  for (final (exercise, sets) in [
    (_bench, [_done(_bench, 100, 5)]),
    (_press, [_done(_press, 30, 8)]),
    (_row, [_done(_row, 20, 10), _done(_row, 20, 10, sides: .left)]),
  ]) {
    final entry = workout.add(exercise);
    // the set an exercise comes with stands for the first
    entry.remove(entry.first);
    sets.forEach(entry.add);
  }
  return workout..finish(DateTime(2026, 12, 5, 9));
}

// 100×5 + 30×8×2 + 20×10×2 + 20×10
const _whole = 500.0 + 480 + 400 + 200;

void main() {
  test('the model counts the four cases, and leaves the weight as logged', () {
    final sets = _session().expand((each) => each).toList();
    expect(sets.map((set) => set.volume), [500, 480, 400, 200]);
    expect(sets.map((set) => set.weight), [100, 30, 20, 20]);
  });

  test("a day's volume, as the widgets and the profile read it, is the whole load", () {
    final days = trainingDays([_session()], since: DateTime(2026, 12, 1));
    expect(days[DateTime(2026, 12, 5)]?.volume, _whole);
  });

  test('of two sets with the same numbers, the one done on both sides holds the best volume', () {
    final workout = Workout(name: 'Rows')..start = DateTime(2026, 12, 5, 8);
    final entry = workout.add(_row);
    final left = entry.first
      ..setMeasurements(weight: 20, reps: 10)
      ..sides = .left
      ..isCompleted = true;
    final both = _done(_row, 20, 10);
    entry.add(both);
    final marks = liveRecordMarks(workout, {
      _row.id: {
        'bestVolume': {
          'value': 100,
          'weight': 10,
          'reps': 10,
          'workoutId': 'earlier',
          'at': '2026-11-01T08:00:00.000Z',
        },
      },
    });

    expect(marks[both.id], contains(RecordKind.bestVolume));
    expect(marks[left.id] ?? const [], isNot(contains(RecordKind.bestVolume)));
  });

  testWidgets("a History card's total volume is the whole load", (tester) async {
    SharedPreferences.setMockInitialValues({'weightUnit': 'metric', 'distanceUnit': 'metric'});
    final preferences = Preferences();
    await preferences.init();
    final exercises = Exercises(
      remoteService: MockRemoteExerciseService(),
      service: MockExerciseService(),
      libraryService: MockExerciseLibraryService(),
      catalogService: MockLocalCatalogService(),
      preferenceService: MockRemoteExercisePreferenceService(),
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<Preferences>.value(value: preferences),
          ChangeNotifierProvider<Exercises>.value(value: exercises),
        ],
        child: MaterialApp(
          localizationsDelegates: localizationsDelegates,
          supportedLocales: L.supportedLocales,
          home: Scaffold(body: WorkoutItem(workout: _session(), showsMenuButton: false)),
        ),
      ),
    );

    expect(find.text('1580 kg'), findsOneWidget);
  });

  test('weight that helps is no volume, on a card or in a day, as in the totals', () {
    final assisted = Exercise(
      name: 'Assisted Pull-up',
      category: .assistedBodyWeight,
      target: .back,
      implementCount: 2,
    );
    final workout = Workout(name: 'Pull')..start = DateTime(2026, 12, 5, 8);
    final entry = workout.add(assisted);
    entry
      ..remove(entry.first)
      ..add(_done(assisted, 30, 8));
    workout.finish(DateTime(2026, 12, 5, 9));

    expect(trainingDays([workout], since: DateTime(2026, 12, 1))[DateTime(2026, 12, 5)]?.volume, 0);
  });

  group('an own exercise says how its weight counts', () {
    late MockExerciseService local;
    late Exercises exercises;

    setUp(() {
      local = MockExerciseService();
      when(local.getExerciseUnits(any)).thenAnswer((_) async => <String, MeasurementUnit>{});
      when(local.storeExercises(any, userId: anyNamed('userId'))).thenAnswer((_) async {});
      exercises = Exercises(
        remoteService: MockRemoteExerciseService(),
        service: local,
        libraryService: MockExerciseLibraryService(),
        catalogService: MockLocalCatalogService(),
        preferenceService: MockRemoteExercisePreferenceService(),
        onError: (_, {stacktrace}) {},
      );
    });

    Future<void> pumpDialog(WidgetTester tester, {Exercise? editable, Size size = const Size(800, 600)}) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [?editable]));
      await tester.runAsync(exercises.init);
      await tester.pumpWidget(
        ChangeNotifierProvider<Exercises>.value(
          value: exercises,
          child: MaterialApp(
            localizationsDelegates: localizationsDelegates,
            supportedLocales: L.supportedLocales,
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => showNewExerciseDialog(context, editable: editable),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    Future<void> chip(WidgetTester tester, String label) async {
      await tester.ensureVisible(find.widgetWithText(InputChip, label));
      await tester.tap(find.widgetWithText(InputChip, label));
      await tester.pumpAndSettle();
    }

    Future<void> flip(WidgetTester tester, Key key) async {
      await tester.ensureVisible(find.byKey(key));
      await tester.tap(find.byKey(key));
      await tester.pumpAndSettle();
    }

    PrimaryButton save(WidgetTester tester) => tester.widget(find.widgetWithText(PrimaryButton, 'Save'));

    /// What the last save put in the store.
    List<Exercise> stored() {
      final last = verify(local.storeExercises(captureAny, userId: anyNamed('userId'))).captured.last;
      return [...last as Iterable<Exercise>];
    }

    testWidgets('a new one is made with a weight in each hand, one side at a time', (tester) async {
      await pumpDialog(tester);
      await tester.enterText(find.byKey(AppKeys.newExerciseName), 'Suitcase Deadlift');
      await chip(tester, 'Legs');
      // nothing to ask before the exercise is one a weight is lifted in
      expect(find.byKey(AppKeys.newExerciseWeightInEachHand), findsNothing);
      await chip(tester, 'Dumbbell');
      await flip(tester, AppKeys.newExerciseWeightInEachHand);
      await flip(tester, AppKeys.newExerciseOneSided);

      save(tester).onPressed!();
      await tester.pumpAndSettle();

      final made = stored().single;
      expect((made.implementCount, made.oneSided), (2, true));
    });

    testWidgets('an answer given under a category that then has no such question is not sent', (tester) async {
      await pumpDialog(tester);
      await tester.enterText(find.byKey(AppKeys.newExerciseName), 'Muffin Dip');
      await chip(tester, 'Arms');
      await chip(tester, 'Dumbbell');
      await flip(tester, AppKeys.newExerciseWeightInEachHand);
      await flip(tester, AppKeys.newExerciseOneSided);
      await chip(tester, 'Assisted Body Weight');
      expect(find.byKey(AppKeys.newExerciseWeightInEachHand), findsNothing);

      save(tester).onPressed!();
      await tester.pumpAndSettle();

      final made = stored().single;
      expect((made.implementCount, made.oneSided), (1, false));
    });

    testWidgets('a count the switch cannot say is kept until the switch is flipped', (tester) async {
      final mine = Exercise(name: 'Muffin Carry', category: .dumbbell, target: .arms, isMine: true, implementCount: 3);
      await pumpDialog(tester, editable: mine);
      expect(save(tester).onPressed, isNull, reason: 'three is not a change to two');

      await flip(tester, AppKeys.newExerciseOneSided);
      save(tester).onPressed!();
      await tester.pumpAndSettle();

      final edited = stored().single;
      expect((edited.implementCount, edited.oneSided), (3, true));
    });

    testWidgets('where no weight is lifted for reps, the two are not asked', (tester) async {
      await pumpDialog(tester);
      // the category's chip: a target goes by the same word
      final cardio = find.widgetWithText(InputChip, 'Cardio').last;
      await tester.ensureVisible(cardio);
      await tester.tap(cardio);
      await tester.pumpAndSettle();
      expect(find.byKey(AppKeys.newExerciseWeightInEachHand), findsNothing);
      expect(find.byKey(AppKeys.newExerciseOneSided), findsNothing);
    });

    testWidgets('an edit of it alone is an edit, and what it was is what the switches show', (tester) async {
      final mine = Exercise(name: 'Muffin Curl', category: .dumbbell, target: .arms, isMine: true, implementCount: 2);
      await pumpDialog(tester, editable: mine);

      final paired = tester.widget<SwitchListTile>(find.byKey(AppKeys.newExerciseWeightInEachHand));
      final sided = tester.widget<SwitchListTile>(find.byKey(AppKeys.newExerciseOneSided));
      expect((paired.value, sided.value), (true, false));
      expect(save(tester).onPressed, isNull, reason: 'nothing changed yet');

      await flip(tester, AppKeys.newExerciseOneSided);
      expect(save(tester).onPressed, isNotNull);
      save(tester).onPressed!();
      await tester.pumpAndSettle();

      final edited = stored().single;
      expect((edited.implementCount, edited.oneSided), (2, true));
    });

    testWidgets('the two switches sit inside the window on a 320pt phone and are capped on a tablet', (tester) async {
      for (final size in const [Size(320, 568), Size(1194, 834)]) {
        final mine = Exercise(name: 'Muffin Curl', category: .dumbbell, target: .arms, isMine: true);
        await pumpDialog(tester, editable: mine, size: size);
        // the dialog's header row overflows a narrow phone on its own (#853),
        // nothing of this change: what is asked here is the two rows
        tester.takeException();
        for (final key in [AppKeys.newExerciseWeightInEachHand, AppKeys.newExerciseOneSided]) {
          await tester.ensureVisible(find.byKey(key));
          await tester.pumpAndSettle();
          final rect = tester.getRect(find.byKey(key));
          expect(rect.left >= 0 && rect.right <= size.width, isTrue, reason: '$key at $rect in $size');
          // capped, not as wide as the window
          expect(rect.width, lessThanOrEqualTo(dialogWidth), reason: '$size');
        }
        expect(tester.takeException(), isNull, reason: '$size');
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });
  });

  group('one side only, from the set\'s number', () {
    late MockLocalDatabase db;
    late MockApi api;
    late MockCdn cdn;

    setUp(() {
      FlutterLocalNotificationsPlatform.instance = AndroidFlutterLocalNotificationsPlugin();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'),
        (call) async => call.method == 'initialize' ? true : null,
      );
      db = MockLocalDatabase();
      api = MockApi();
      cdn = MockCdn();
      SharedPreferences.setMockInitialValues({...pastOnboarding(), 'weightUnit': 'metric', 'distanceUnit': 'metric'});
      when(
        db.getWorkoutSummary(weeksBack: anyNamed('weeksBack'), userId: anyNamed('userId')),
      ).thenAnswer((_) async => WorkoutAggregation.empty());
      when(db.getWeeklyWorkoutCount(any)).thenAnswer((_) async => 0);
      when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[]));
      when(api.getExercises()).thenAnswer((_) async => <Exercise>[]);
      when(api.getOwnExercises()).thenAnswer((_) async => <Exercise>[]);
      when(db.getChartRows(any)).thenAnswer((_) async => <Map<String, Object?>>[]);
      when(db.getActiveWorkout(any)).thenAnswer((_) async => null);
      when(db.startWorkout(any, any)).thenAnswer((_) async {});
      when(db.isHistoryBackfilled(any)).thenAnswer((_) async => true);
      when(db.mirrorSummary(any)).thenAnswer((_) async => const AccountSummary(collections: {}));
      when(api.getAccountSummary()).thenAnswer((_) async => const AccountSummary(collections: {}));
      when(
        db.getWorkoutGallery(userId: anyNamed('userId')),
      ).thenAnswer((_) async => ProgressGalleryResponse(images: <WorkoutImage>[]));
      when(
        api.getWorkoutGallery(cursor: anyNamed('cursor')),
      ).thenAnswer((_) async => ProgressGalleryResponse.fromJson({}));
      when(db.storeMeasurements(any)).thenAnswer((_) async {});
    });

    Future<BuildContext> startWorkoutOn(WidgetTester tester, Workout workout) async {
      await const TestAppHarness().pumpHeartApp(
        tester,
        db: db,
        api: api,
        cdn: cdn,
        firebaseAuth: MockFirebaseAuth(
          mockUser: MockUser(uid: 'u1', email: 'u1@test'),
          signedIn: true,
        ),
        hasLocalNotifications: false,
        settle: false,
      );
      await tester.pumpTimes();
      final context = tester.element(find.byType(MaterialApp));
      await Workouts.of(context).startWorkout(source: WorkoutSource.template, template: workout);
      await tester.tapByKey(AppKeys.workoutStack);
      await tester.pumpTimes();
      if (find.byType(WorkoutDetail).evaluate().isEmpty) {
        await tester.tapByKey(WorkoutDetailKeys.startNewWorkout);
        await tester.pumpTimes();
      }
      return context;
    }

    Workout of(Exercise exercise) => Workout(name: 'W')..add(exercise);

    Future<void> openNumber(WidgetTester tester, Exercise exercise) async {
      await tester.tap(find.byKey(WorkoutDetailKeys.setTypeFor(exercise.id, 1)));
      await tester.pumpAndSettle();
    }

    Finder option(SetSides sides) => find.byKey(WorkoutDetailKeys.setSidesOption(sides));

    testWidgets('picking the row is the ask; yes goes on to the choice, which marks the set', (tester) async {
      final context = await startWorkoutOn(tester, of(_row));
      final set = Workouts.of(context).activeWorkout!.first.first;
      final preferences = Preferences.of(context);

      await openNumber(tester, _row);
      expect(find.byKey(WorkoutDetailKeys.setSidesOffer), findsOneWidget);
      expect(option(.left), findsNothing, reason: 'not on yet');

      await tester.tap(find.byKey(WorkoutDetailKeys.setSidesOffer));
      await tester.pumpAndSettle();
      expect(find.byKey(WorkoutDetailKeys.setSidesAsk), findsOneWidget);
      await tester.tap(find.byKey(WorkoutDetailKeys.setSidesAccept));
      await tester.pumpAndSettle();

      expect(preferences.isOn(.setSides), isTrue);
      // straight on: the popup again, with the three choices
      expect(option(.left), findsOneWidget);
      expect(option(.both), findsOneWidget);
      expect(option(.right), findsOneWidget);
      expect(find.bySemanticsLabel('Left side only'), findsOneWidget);

      await tester.tap(option(.left));
      await tester.pumpAndSettle();

      expect(set.sides, SetSides.left);
      verify(db.storeMeasurements(set)).called(1);
      final mark = find.byKey(WorkoutDetailKeys.setSideMark(set.id));
      expect(tester.widget<Text>(mark).data, 'L');
      expect(find.bySemanticsLabel(RegExp('Left side only')), findsOneWidget);

      // the side it already is: nothing written, on either platform
      await openNumber(tester, _row);
      await tester.tap(option(.left));
      await tester.pumpAndSettle();
      verifyNever(db.storeMeasurements(set));
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      // back to both, and the mark is gone
      await openNumber(tester, _row);
      await tester.tap(option(.both));
      await tester.pumpAndSettle();
      expect(set.sides, SetSides.both);
      expect(mark, findsNothing);
    });

    testWidgets('no is one notice, and the row is never there again', (tester) async {
      final context = await startWorkoutOn(tester, of(_row));

      await openNumber(tester, _row);
      await tester.tap(find.byKey(WorkoutDetailKeys.setSidesOffer));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(WorkoutDetailKeys.setSidesDecline));
      await tester.pumpAndSettle();

      expect(Preferences.of(context).isOn(.setSides), isFalse);
      expect(find.text(L.of(tester.element(find.byType(WorkoutDetail))).featureDeclinedNotice), findsOneWidget);

      await openNumber(tester, _row);
      expect(find.byKey(WorkoutDetailKeys.setSidesOffer), findsNothing);
      expect(option(.left), findsNothing);
    });

    testWidgets('off, a set marked elsewhere still says its side, counts the same, and offers no choice', (
      tester,
    ) async {
      final template = of(_row);
      template.first.first
        ..setMeasurements(weight: 20, reps: 10)
        ..sides = .right;
      final context = await startWorkoutOn(tester, template);
      final preferences = Preferences.of(context)..setFeature(.setSides, on: false);
      await tester.pumpTimes();
      final set = Workouts.of(context).activeWorkout!.first.first;
      final mark = find.byKey(WorkoutDetailKeys.setSideMark(set.id));

      // the plan's side came through, and is the set's whatever the switch says
      expect((set.sides, set.multiplier), (SetSides.right, 1));
      // …and said, so the number it counts for is never unexplained
      expect(tester.widget<Text>(mark).data, 'R');
      await openNumber(tester, _row);
      expect(find.byKey(WorkoutDetailKeys.setSidesOffer), findsNothing);
      expect(option(.right), findsNothing);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      preferences.setFeature(.setSides, on: true);
      await tester.pumpTimes();
      expect(tester.widget<Text>(mark).data, 'R');
      expect(set.sides, SetSides.right);
    });

    testWidgets('an exercise done on both sides at once has no such row, on or not', (tester) async {
      final context = await startWorkoutOn(tester, of(_bench));
      Preferences.of(context).setFeature(.setSides, on: true);
      await tester.pumpTimes();

      await openNumber(tester, _bench);
      expect(find.byKey(WorkoutDetailKeys.setTypeOption(SetType.warmup)), findsOneWidget);
      expect(option(.left), findsNothing);
      expect(find.byKey(WorkoutDetailKeys.setSidesOffer), findsNothing);
    });

    testWidgets('the choice fits the popup on a 320pt phone', (tester) async {
      tester.view
        ..physicalSize = const Size(320, 568)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final context = await startWorkoutOn(tester, of(_row));
      Preferences.of(context).setFeature(.setSides, on: true);
      await tester.pumpTimes();

      await openNumber(tester, _row);
      expect(option(.right), findsOneWidget);
      expect(tester.takeException(), isNull);
      // inside the window, each segment whole
      final window = Offset.zero & const Size(320, 568);
      for (final sides in SetSides.values) {
        final rect = tester.getRect(option(sides));
        expect(window.contains(rect.topLeft) && window.contains(rect.bottomRight), isTrue, reason: '$sides at $rect');
      }
    });
  });
}

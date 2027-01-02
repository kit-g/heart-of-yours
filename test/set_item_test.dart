import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/workout/workout_detail.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

/// Drives `_ExerciseSetItem` (the row for a single set of an exercise) through
/// the real active-workout screen — it is a private widget, only reachable
/// through `WorkoutDetail`. Covers the category-dependent field layout
/// (`_buttons`), the parsing/validation switch in `_onDone`, and swipe-to-
/// remove.
void main() {
  late MockLocalDatabase db;
  late MockApi api;
  late MockCdn cdn;
  late TestAppHarness harness;

  setUp(() {
    FlutterLocalNotificationsPlatform.instance = AndroidFlutterLocalNotificationsPlugin();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dexterous.com/flutter/local_notifications'),
      (call) async => call.method == 'initialize' ? true : null,
    );
    db = MockLocalDatabase();
    api = MockApi();
    cdn = MockCdn();
    harness = const TestAppHarness();

    // Metric and no per-exercise override, so entered numbers round-trip into
    // the model unconverted — the test cares about parsing, not unit math.
    SharedPreferences.setMockInitialValues({
      ...pastOnboarding(),
      'weightUnit': 'metric',
      'distanceUnit': 'metric',
    });

    when(
      db.getWorkoutSummary(weeksBack: anyNamed('weeksBack'), userId: anyNamed('userId')),
    ).thenAnswer((_) async => WorkoutAggregation.empty());
    when(db.getWeeklyWorkoutCount(any)).thenAnswer((_) async => 0);
    when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[]));
    when(api.getExercises()).thenAnswer((_) async => <Exercise>[]);
    when(api.getOwnExerciseList()).thenAnswer((_) async => (exercises: <Exercise>[], listed: null));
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
    when(db.markSetAsComplete(any)).thenAnswer((_) async {});
    when(db.markSetAsIncomplete(any)).thenAnswer((_) async {});
    when(db.removeSet(any)).thenAnswer((_) async {});
  });

  /// Pumps the real app, starts [workout] as the active workout (as
  /// `test/a11y.dart`'s `pumpTo(_Screen.exerciseNoteEditor)` does) and
  /// lands on the workout tab. Returns the top-level context, valid for the
  /// rest of the test since it sits above the router.
  Future<BuildContext> startWorkoutOn(WidgetTester tester, Workout workout) async {
    final firebase = MockFirebaseAuth(
      mockUser: MockUser(uid: 'u1', email: 'u1@test'),
      signedIn: true,
    );
    await harness.pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: cdn,
      firebaseAuth: firebase,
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

  /// The set's own row, keyed by its id in `set_item.dart` — not exposed as a
  /// constant, but a `ValueKey` compares by value, so building the same string
  /// here finds it.
  Key rowKeyFor(ExerciseSet set) => ValueKey<String>('_ExerciseSetItem.${set.id}');

  Workout three(Exercise exercise) {
    final workout = Workout(name: 'W')..add(exercise);
    workout.first
      ..add(ExerciseSet(exercise))
      ..add(ExerciseSet(exercise));
    return workout;
  }

  Finder fieldsIn(Key rowKey) => find.descendant(of: find.byKey(rowKey), matching: find.byType(TextField));

  group('set stopwatch', () {
    Finder inRow(ExerciseSet set, Finder finder) => find.descendant(of: find.byKey(rowKeyFor(set)), matching: finder);
    Finder play(ExerciseSet set) => inRow(set, find.byIcon(Icons.play_arrow_rounded));
    Finder tick(ExerciseSet set) => inRow(set, find.byIcon(Icons.done));

    /// ▶ starts the stopwatch and shows it counting.
    Future<void> start(WidgetTester tester, ExerciseSet set) async {
      await tester.tap(play(set));
      await tester.pumpTimes();
    }

    Finder stop(ExerciseSet set) => inRow(set, find.byIcon(Icons.stop_rounded));

    /// The stopwatch's card: the dialog's own surface, not the screen-wide
    /// box `Dialog` lays it out in.
    final stopwatchCard = find.descendant(of: find.byType(Dialog), matching: find.byType(Material)).first;

    Future<void> dialogButton(WidgetTester tester, String label) async {
      await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text(label)));
      await tester.pumpTimes();
    }

    testWidgets('▶ is the done button of every undone timed set, copied time or not; off, none is', (tester) async {
      final exercise = Exercise(name: 'Plank', category: .duration, target: .core);
      final workout = three(exercise);
      final [first, second, third] = workout.first.toList();
      second.setMeasurements(duration: 45);
      final context = await startWorkoutOn(tester, workout);
      final prefs = Preferences.of(context);
      await tester.pumpTimes();
      expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);

      prefs.setFeature(.setStopwatch, on: true);
      await tester.pumpTimes();
      expect(play(first), findsOneWidget);
      expect(play(second), findsOneWidget, reason: 'a held time is the target, not a reason to hide ▶');
      expect(play(third), findsOneWidget);

      prefs.setFeature(.setStopwatch, on: false);
      await tester.pumpTimes();
      expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
    });

    testWidgets('cancel writes nothing, and the set is as it was', (tester) async {
      final exercise = Exercise(name: 'Plank', category: .duration, target: .core);
      final workout = three(exercise);
      final set = workout.first.first..setMeasurements(duration: 45);
      final context = await startWorkoutOn(tester, workout);
      Preferences.of(context).setFeature(.setStopwatch, on: true);
      await tester.pumpTimes();

      await start(tester, set);
      expect(find.byType(Dialog), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await dialogButton(tester, 'Cancel');

      expect(find.byType(Dialog), findsNothing);
      expect(Workouts.of(context).stopwatch.isRunning, isFalse);
      expect(set.duration, 45);
      expect(set.isCompleted, isFalse);
      expect(play(set), findsOneWidget);
    });

    testWidgets('pause holds the count, resume carries on, done writes and ticks with rest', (tester) async {
      final exercise = Exercise(name: 'Plank', category: .duration, target: .core);
      final workout = three(exercise);
      final set = workout.first.first;
      final context = await startWorkoutOn(tester, workout);
      Preferences.of(context).setFeature(.setStopwatch, on: true);
      when(
        db.setRestTimer(
          exerciseName: anyNamed('exerciseName'),
          userId: anyNamed('userId'),
          seconds: anyNamed('seconds'),
        ),
      ).thenAnswer((_) async {});
      await (Timers.of(context)..userId = 'u1').setRestTimer(exercise.id, 90);
      await tester.pumpTimes();
      final stopwatch = Workouts.of(context).stopwatch;

      await start(tester, set);
      await dialogButton(tester, 'Pause');
      expect(stopwatch.isPaused, isTrue);
      expect(find.text('Paused'), findsOneWidget);
      await dialogButton(tester, 'Resume');
      expect(stopwatch.isPaused, isFalse);
      // Done is enabled once there is a count to log
      await tester.tap(find.byKey(WorkoutDetailKeys.stopwatchForward));
      await tester.pumpTimes();
      await dialogButton(tester, 'Done');

      expect(set.duration, greaterThanOrEqualTo(10));
      expect(set.isCompleted, isTrue);
      expect(stopwatch.isRunning, isFalse);
      expect(Alarms.of(context).activeExerciseTotal, 90);
      Alarms.of(context).stopActiveExerciseTimer();
      await tester.pumpTimes();
    });

    // Ten seconds off or on (#837): started late, or left running into the
    // rest. The test font is a square to a figure, about twice the app's, so
    // about half the text size stands in for a phone at the default one;
    // where there is no room beside the count, the steps go under it and the
    // count keeps its size.
    for (final (size, scale, beside) in const [
      (Size(320, 700), .5, false),
      (Size(360, 760), .45, true),
      (Size(360, 760), .8, false),
      (Size(390, 844), .5, true),
      (Size(834, 1194), 1.0, true),
      (Size(1194, 834), 1.0, true),
    ]) {
      testWidgets('at ${size.width.toInt()}pt and $scale the count steps by ten either way, never below zero, and '
          'Done logs the time shown', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final exercise = Exercise(name: 'Plank', category: .duration, target: .core);
        final workout = three(exercise);
        final set = workout.first.first;
        final context = await startWorkoutOn(tester, workout);
        Preferences.of(context).setFeature(.setStopwatch, on: true);
        await tester.pumpTimes();
        final back = find.byKey(WorkoutDetailKeys.stopwatchBack);
        final forward = find.byKey(WorkoutDetailKeys.stopwatchForward);
        bool enabled(Finder step) =>
            tester.widget<IconButton>(find.descendant(of: step, matching: find.byType(IconButton))).onPressed != null;
        Finder count(String time) => find.descendant(of: find.byType(Dialog), matching: find.text(time));
        final done = find.descendant(of: find.byType(Dialog), matching: find.text('Done'));
        bool doneEnabled() =>
            tester.widget<PrimaryButton>(find.ancestor(of: done, matching: find.byType(PrimaryButton))).onPressed !=
            null;

        await start(tester, set);
        // The stopwatch reads the real clock, which a test cannot hold: paused,
        // the count is still, and the steps are all that move it.
        await dialogButton(tester, 'Pause');
        final stopwatch = Workouts.of(context).stopwatch;
        final base = stopwatch.elapsed;
        String shown(int seconds) => '00:${'$seconds'.padLeft(2, '0')}';
        final still = tester.getCenter(count(shown(base)));
        final steps = (tester.getRect(back), tester.getRect(forward));
        expect(back, findsOneWidget, reason: 'both there from the first second');
        expect(forward, findsOneWidget);

        for (final added in [10, 20, 30]) {
          await tester.tap(forward);
          await tester.pumpTimes();
          expect(count(shown(base + added)), findsOneWidget);
        }
        expect(tester.getCenter(count(shown(base + 30))).dx, closeTo(still.dx, .5), reason: 'the count stands still');
        await tester.tap(back);
        await tester.pumpTimes();
        expect(count(shown(base + 20)), findsOneWidget);
        expect(stopwatch.isPaused, isTrue, reason: 'a step moves the count, not the clock');

        // each a whole target that says what it does, inside the card itself
        final card = tester.getRect(stopwatchCard);
        expect(card.width, lessThanOrEqualTo(560), reason: 'a card, not the window: $card');
        final l = L.of(tester.element(find.byType(Dialog)));
        for (final (step, says) in [(back, l.stopwatchBack), (forward, l.stopwatchForward)]) {
          final rect = tester.getRect(step);
          expect(rect.shortestSide, greaterThanOrEqualTo(44), reason: '$says is $rect');
          expect(card.expandToInclude(rect), card, reason: '$rect in $card');
          expect(find.descendant(of: find.byType(Dialog), matching: find.byTooltip(says)), findsOneWidget);
        }
        // the count at the size the text asks for, whole and inside the card
        final time = count(shown(base + 20));
        final drawn = tester.getRect(time);
        expect(drawn.width, closeTo(tester.getSize(time).width, .5), reason: 'not scaled down');
        expect(card.expandToInclude(drawn), card, reason: '$drawn in $card');
        switch (beside) {
          case true:
            // beside the count, not at the far edges of a tablet's card
            final between = tester.getRect(forward).left - tester.getRect(back).right;
            expect(between, lessThanOrEqualTo(drawn.width + 16));
            expect(tester.getRect(back).right, lessThanOrEqualTo(drawn.left));
          case false:
            expect(tester.getRect(back).top, greaterThanOrEqualTo(drawn.bottom), reason: 'under the count');
            expect(tester.getRect(forward).top, greaterThanOrEqualTo(drawn.bottom));
        }
        expect(tester.takeException(), isNull);

        // further back than there is: zero. Then nothing to take off and
        // nothing to log: the step stays and does nothing, Done stays, disabled
        await tester.tap(back);
        await tester.pumpTimes();
        await tester.tap(back);
        await tester.pumpTimes();
        await tester.tap(back);
        await tester.pumpTimes();
        expect(count(shown(0)), findsOneWidget, reason: 'never below zero');
        expect(enabled(back), isFalse);
        expect(enabled(forward), isTrue);
        expect(done, findsOneWidget, reason: 'shown at zero, where it stays');
        expect(doneEnabled(), isFalse, reason: 'no time to log');
        expect(tester.getCenter(count(shown(0))).dx, closeTo(still.dx, .5));
        expect((tester.getRect(back), tester.getRect(forward)), steps, reason: 'the steps never move');

        await tester.tap(forward);
        await tester.pumpTimes();
        await tester.tap(forward);
        await tester.pumpTimes();
        expect(count(shown(20)), findsOneWidget);
        expect(enabled(back), isTrue);
        expect(doneEnabled(), isTrue, reason: 'a count to log');
        await dialogButton(tester, 'Done');
        expect(set.duration, 20, reason: 'what is logged is the time shown');
        expect(set.isCompleted, isTrue);
        Alarms.of(context).stopActiveExerciseTimer();
        await tester.pumpTimes();
      });
    }

    testWidgets('a count of hours keeps to the card, the steps under it', (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final exercise = Exercise(name: 'Plank', category: .duration, target: .core);
      final workout = three(exercise);
      final context = await startWorkoutOn(tester, workout);
      Preferences.of(context).setFeature(.setStopwatch, on: true);
      await tester.pumpTimes();
      await start(tester, workout.first.first);

      await Workouts.of(context).stopwatch.shift(const Duration(hours: 11, minutes: 11, seconds: 11));
      await tester.pumpTimes();

      expect(tester.takeException(), isNull);
      final card = tester.getRect(stopwatchCard);
      for (final key in [WorkoutDetailKeys.stopwatchBack, WorkoutDetailKeys.stopwatchForward]) {
        final rect = tester.getRect(find.byKey(key));
        expect(card.expandToInclude(rect), card, reason: '$rect in $card');
      }
      final time = tester.getRect(find.descendant(of: find.byType(Dialog), matching: find.textContaining('11:11:')));
      expect(card.expandToInclude(time), card, reason: '$time in $card');
      Workouts.of(context).stopwatch.clear();
      await tester.pumpTimes();
    });

    testWidgets('its clock dropped from elsewhere, the dialog goes with it', (tester) async {
      final exercise = Exercise(name: 'Plank', category: .duration, target: .core);
      final workout = three(exercise);
      final context = await startWorkoutOn(tester, workout);
      Preferences.of(context).setFeature(.setStopwatch, on: true);
      await tester.pumpTimes();
      await start(tester, workout.first.first);
      expect(find.byType(Dialog), findsOneWidget);

      // the watch, the lock screen, the workout finished under it
      Workouts.of(context).stopwatch.clear();
      await tester.pumpTimes();
      expect(find.byType(Dialog), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('▶ starts counting at once; ticked, ✓ unticks', (tester) async {
      final exercise = Exercise(name: 'Plank', category: .duration, target: .core);
      final workout = three(exercise);
      final set = workout.first.first..setMeasurements(duration: 45);
      final context = await startWorkoutOn(tester, workout);
      Preferences.of(context).setFeature(.setStopwatch, on: true);
      await tester.pumpTimes();

      await start(tester, set);
      expect(Workouts.of(context).stopwatch.isTiming(set), isTrue);
      expect(find.descendant(of: find.byType(Dialog), matching: find.text('Pause')), findsOneWidget);
      await tester.tap(find.byKey(WorkoutDetailKeys.stopwatchForward));
      await tester.pumpTimes();
      await dialogButton(tester, 'Done');
      expect(set.isCompleted, isTrue);

      await tester.tap(tick(set));
      await tester.pumpTimes();
      expect(set.isCompleted, isFalse);
      expect(play(set), findsOneWidget);
    });

    testWidgets('Log 0:45 instead drops the count and ticks with the time the set held; none without one', (
      tester,
    ) async {
      final exercise = Exercise(name: 'Plank', category: .duration, target: .core);
      final workout = three(exercise);
      final [held, empty, _] = workout.first.toList();
      held.setMeasurements(duration: 45);
      final context = await startWorkoutOn(tester, workout);
      Preferences.of(context).setFeature(.setStopwatch, on: true);
      await tester.pumpTimes();

      await start(tester, held);
      await tester.pump(const Duration(seconds: 3));
      await dialogButton(tester, 'Log 00:45 instead');
      expect(held.isCompleted, isTrue);
      expect(held.duration, 45);
      expect(Workouts.of(context).stopwatch.isRunning, isFalse);

      await start(tester, empty);
      expect(find.textContaining('instead'), findsNothing);
      await dialogButton(tester, 'Cancel');
    });

    testWidgets('closed, it runs on in the row: ■ in the done column brings it back', (tester) async {
      final exercise = Exercise(name: 'Plank', category: .duration, target: .core);
      final workout = three(exercise);
      final [first, second, _] = workout.first.toList();
      final context = await startWorkoutOn(tester, workout);
      Preferences.of(context).setFeature(.setStopwatch, on: true);
      await tester.pumpTimes();

      await start(tester, first);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpTimes();
      expect(find.byType(Dialog), findsNothing);
      expect(Workouts.of(context).stopwatch.isTiming(first), isTrue);
      expect(stop(first), findsOneWidget);
      expect(play(second), findsNothing, reason: 'one set is timed at a time');
      expect(tick(second), findsOneWidget, reason: 'the others keep a plain ✓');

      await tester.tap(stop(first));
      await tester.pumpTimes();
      expect(find.byType(Dialog), findsOneWidget);
      await dialogButton(tester, 'Cancel');
    });

    for (final (category, distance) in [(Category.duration, null), (Category.cardio, null), (Category.cardio, 5.0)]) {
      testWidgets('$category distance $distance: done after a cold start logs wall-clock seconds', (tester) async {
        final exercise = Exercise(name: 'Timed', category: category, target: .core);
        final workout = Workout(name: 'Timed')..add(exercise);
        final set = workout.first.first..setMeasurements(distance: distance);
        final started = DateTime.now().subtract(const Duration(seconds: 65));
        final context = await startWorkoutOn(tester, workout);
        Preferences.of(context).setFeature(.setStopwatch, on: true);
        final storage = await SharedPreferences.getInstance();
        await storage.setString(
          'setStopwatch.running',
          '{"workoutId":"${workout.id}","setId":"${set.id}","start":"${started.toIso8601String()}"}',
        );
        await Workouts.of(context).stopwatch.restore(workout);
        await tester.pumpTimes();

        await tester.tap(stop(set));
        await tester.pumpTimes();
        await dialogButton(tester, 'Done');
        expect(set.duration, greaterThanOrEqualTo(65));
        expect(set.isCompleted, category == .duration || distance != null);
        if (category == .cardio && distance == null) {
          final field = tester.widget<TextField>(fieldsIn(rowKeyFor(set)).first);
          expect(field.focusNode!.hasFocus, isTrue);
          verifyNever(db.markSetAsComplete(set));
        } else {
          verify(db.markSetAsComplete(set)).called(1);
        }
      });
    }

    for (final size in [const Size(390, 844), const Size(1194, 834)]) {
      testWidgets('at $size a running cardio set with a long time and an RPE keeps its row', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final exercise = Exercise(name: 'Carry', category: .cardio, target: .core);
        final workout = Workout(name: 'Timed')..add(exercise);
        final set = workout.first.first..rpe = 8;
        final context = await startWorkoutOn(tester, workout);
        final prefs = Preferences.of(context)..setFeature(.rpe, on: true);
        await tester.pumpTimes();
        final height = tester.getSize(find.byKey(rowKeyFor(set))).height;

        prefs.setFeature(.setStopwatch, on: true);
        await tester.pumpTimes();
        final storage = await SharedPreferences.getInstance();
        final started = DateTime.now().subtract(const Duration(hours: 1, minutes: 2, seconds: 3));
        await storage.setString(
          'setStopwatch.running',
          '{"workoutId":"${workout.id}","setId":"${set.id}","start":"${started.toIso8601String()}"}',
        );
        await Workouts.of(context).stopwatch.restore(workout);
        await tester.pumpTimes();

        expect(stop(set), findsOneWidget);
        expect(find.text('@8'), findsOneWidget);
        // the Templates page behind the sheet overflows in the test font at
        // phone width; the row's own fit is the height check below
        tester.takeException();
        expect(tester.getSize(find.byKey(rowKeyFor(set))).height, height);
        Workouts.of(context).stopwatch.clear();
        await tester.pumpTimes();
      });
    }

    testWidgets('✓ refuses a zero time', (tester) async {
      final exercise = Exercise(name: 'Plank', category: .duration, target: .core);
      final workout = three(exercise);
      final set = workout.first.first;
      await startWorkoutOn(tester, workout);
      await tester.enterText(fieldsIn(rowKeyFor(set)).first, '0:00');
      await tester.pumpTimes();
      await tester.tapByKey(WorkoutDetailKeys.doneFor(exercise.id, 1));
      await tester.pumpTimes();
      expect(set.isCompleted, isFalse);
      verifyNever(db.markSetAsComplete(set));
    });
  });

  group('typing a decimal into a filled field', () {
    /// Types [keys] one edit at a time, as a keyboard does, a frame after each.
    Future<void> type(WidgetTester tester, Finder field, List<String> keys) async {
      for (final text in keys) {
        await tester.enterText(field, text);
        await tester.pump();
        await tester.pump();
      }
    }

    String shown(WidgetTester tester, Finder field) {
      return tester
          .widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText)))
          .controller
          .text;
    }

    testWidgets('a distance filled in keeps its point while a new one is typed', (tester) async {
      final exercise = Exercise(name: 'Run', category: .cardio, target: .fullBody);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first..setMeasurements(distance: 1.4, duration: 720);
      await startWorkoutOn(tester, workout);
      final field = find.byKey(WorkoutDetailKeys.distanceFor(exercise.id, 1));
      expect(shown(tester, field), '1.4');

      await type(tester, field, ['', '2', '2.']);
      expect(shown(tester, field), '2.');

      await type(tester, field, ['2.5']);
      expect(shown(tester, field), '2.5');
      expect(set.distance, 2.5);
    });

    testWidgets('a comma keyboard types the same decimal', (tester) async {
      final exercise = Exercise(name: 'Run', category: .cardio, target: .fullBody);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first..setMeasurements(distance: 1.4, duration: 720);
      await startWorkoutOn(tester, workout);
      final field = find.byKey(WorkoutDetailKeys.distanceFor(exercise.id, 1));

      await type(tester, field, ['', '3', '3,', '3,2']);
      expect(shown(tester, field), '3.2');
      expect(set.distance, 3.2);
    });

    testWidgets('the distance field offers a decimal keyboard', (tester) async {
      final exercise = Exercise(name: 'Run', category: .cardio, target: .fullBody);
      await startWorkoutOn(tester, Workout(name: 'W')..add(exercise));
      final field = find.byKey(WorkoutDetailKeys.distanceFor(exercise.id, 1));

      final editable = tester.widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText)));
      expect(editable.keyboardType, const TextInputType.numberWithOptions(decimal: true));
    });

    testWidgets('a weight filled in takes a typed decimal the same way', (tester) async {
      final exercise = Exercise(name: 'Curl', category: .dumbbell, target: .arms);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first..setMeasurements(weight: 10, reps: 10);
      await startWorkoutOn(tester, workout);
      final field = find.byKey(WorkoutDetailKeys.weightFor(exercise.id, 1));

      await type(tester, field, ['', '1', '12', '12.', '12.5']);
      expect(shown(tester, field), '12.5');
      expect(set.weight, 12.5);
    });
  });

  group('loaded carries and holds', () {
    testWidgets('a carry is typed in metres and kept in kilometres, with its load', (tester) async {
      final exercise = Exercise(name: "Farmer's Walk", category: .weightedDistance, target: .fullBody);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first;
      await startWorkoutOn(tester, workout);

      await tester.enterTextAndWait(find.byKey(WorkoutDetailKeys.weightFor(exercise.id, 1)), '40');
      await tester.enterTextAndWait(find.byKey(WorkoutDetailKeys.distanceFor(exercise.id, 1)), '30');
      await tester.tapByKey(WorkoutDetailKeys.doneFor(exercise.id, 1));
      await tester.pumpTimes();

      expect(set.isCompleted, isTrue);
      expect(set.weight, 40.0);
      expect(set.distance, closeTo(0.03, 1e-12));
      verify(db.markSetAsComplete(set)).called(1);
    });

    testWidgets('a carry without its distance is not done', (tester) async {
      final exercise = Exercise(name: 'Sled Push', category: .weightedDistance, target: .legs);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first;
      await startWorkoutOn(tester, workout);

      await tester.enterTextAndWait(find.byKey(WorkoutDetailKeys.weightFor(exercise.id, 1)), '100');
      await tester.tapByKey(WorkoutDetailKeys.doneFor(exercise.id, 1));
      await tester.pumpTimes();

      expect(set.isCompleted, isFalse);
      verifyNever(db.markSetAsComplete(set));
    });

    testWidgets('a loaded hold keeps its load and its time', (tester) async {
      final exercise = Exercise(name: 'Plank (Weighted)', category: .weightedDuration, target: .core);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first;
      await startWorkoutOn(tester, workout);

      await tester.enterTextAndWait(find.byKey(WorkoutDetailKeys.weightFor(exercise.id, 1)), '20');
      await tester.enterText(fieldsIn(rowKeyFor(set)).last, '1:00');
      await tester.pumpTimes();
      await tester.tapByKey(WorkoutDetailKeys.doneFor(exercise.id, 1));
      await tester.pumpTimes();

      expect(set.isCompleted, isTrue);
      expect(set.weight, 20.0);
      expect(set.duration, 60);
    });
  });

  group('barbell / weight+reps category', () {
    testWidgets('entering weight and reps then tapping done completes the set', (tester) async {
      final exercise = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first;

      await startWorkoutOn(tester, workout);

      expect(find.byKey(rowKeyFor(set)), findsOneWidget);

      await tester.enterTextAndWait(find.byKey(WorkoutDetailKeys.weightFor(exercise.id, 1)), '60');
      await tester.enterTextAndWait(find.byKey(WorkoutDetailKeys.repsFor(exercise.id, 1)), '10');
      await tester.tapByKey(WorkoutDetailKeys.doneFor(exercise.id, 1));
      await tester.pumpTimes();

      expect(set.isCompleted, isTrue);
      expect(set.weight, 60.0);
      expect(set.reps, 10);
      verify(db.markSetAsComplete(set)).called(1);
    });

    testWidgets('tapping done with reps missing leaves the set incomplete', (tester) async {
      final exercise = Exercise(name: 'Squat', category: .barbell, target: .legs);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first;

      await startWorkoutOn(tester, workout);

      await tester.enterTextAndWait(find.byKey(WorkoutDetailKeys.weightFor(exercise.id, 1)), '100');
      await tester.tapByKey(WorkoutDetailKeys.doneFor(exercise.id, 1));
      await tester.pumpTimes();

      expect(set.isCompleted, isFalse);
      expect(set.reps, isNull);
      verifyNever(db.markSetAsComplete(any));
    });
  });

  group('weighted bodyweight category', () {
    testWidgets('completes with reps only — weight is allowed to stay null', (tester) async {
      final exercise = Exercise(name: 'Weighted Dip', category: .weightedBodyWeight, target: .arms);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first;

      await startWorkoutOn(tester, workout);

      await tester.enterTextAndWait(find.byKey(WorkoutDetailKeys.repsFor(exercise.id, 1)), '8');
      await tester.tapByKey(WorkoutDetailKeys.doneFor(exercise.id, 1));
      await tester.pumpTimes();

      expect(set.isCompleted, isTrue);
      expect(set.reps, 8);
      expect(set.weight, isNull);
    });
    testWidgets('a typed 0 replaces a prescribed load, and the watch and lock screen hear it (#383)', (tester) async {
      final exercise = Exercise(name: 'Chest Dip', category: .weightedBodyWeight, target: .chest);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first..setMeasurements(weight: 35, reps: 15);

      final context = await startWorkoutOn(tester, workout);
      var notified = 0;
      Workouts.of(context).addListener(() => notified++);

      await tester.enterTextAndWait(find.byKey(WorkoutDetailKeys.weightFor(exercise.id, 1)), '0');

      expect(set.weight, 0.0);
      expect(notified, greaterThan(0));
      verify(db.storeMeasurements(set)).called(greaterThan(0));
    });
  });

  group('reps-only category', () {
    testWidgets('single unkeyed field still completes the set', (tester) async {
      final exercise = Exercise(name: 'Pull Up', category: .repsOnly, target: .back);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first;

      await startWorkoutOn(tester, workout);

      final fields = fieldsIn(rowKeyFor(set));
      expect(fields, findsOneWidget);
      await tester.enterTextAndWait(fields.first, '12');
      await tester.tapByKey(WorkoutDetailKeys.doneFor(exercise.id, 1));
      await tester.pumpTimes();

      expect(set.isCompleted, isTrue);
      expect(set.reps, 12);
    });
  });

  group('duration category', () {
    testWidgets('digits typed right-to-left parse as mm:ss seconds', (tester) async {
      final exercise = Exercise(name: 'Plank', category: .duration, target: .core);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first;

      await startWorkoutOn(tester, workout);

      final fields = fieldsIn(rowKeyFor(set));
      expect(fields, findsOneWidget);
      // "130" -> TimeFormatter renders "1:30" -> parses to 90 seconds.
      await tester.enterTextAndWait(fields.first, '130');
      await tester.tapByKey(WorkoutDetailKeys.doneFor(exercise.id, 1));
      await tester.pumpTimes();

      expect(set.isCompleted, isTrue);
      expect(set.duration, 90);
    });
  });

  group('a unit switched under a set (#954)', () {
    setUp(() {
      when(
        db.setExerciseUnit(exerciseName: anyNamed('exerciseName'), userId: anyNamed('userId'), unit: anyNamed('unit')),
      ).thenAnswer((_) async {});
      when(api.saveUnitPreference(any, any)).thenAnswer((_) async {});
    });

    String shown(WidgetTester tester, Key key) {
      final field = find.descendant(of: find.byKey(key), matching: find.byType(EditableText));
      return tester.widget<EditableText>(field).controller.text;
    }

    for (final size in const [Size(390, 844), Size(1194, 834)]) {
      testWidgets('at ${size.width.toInt()}pt the weight reads the stored load in the new unit, and back', (
        tester,
      ) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final exercise = Exercise(name: 'Bench', category: .barbell, target: .chest);
        final workout = Workout(name: 'W')..add(exercise);
        final set = workout.first.first..setMeasurements(weight: 30, reps: 5);
        final context = await startWorkoutOn(tester, workout);
        final weight = WorkoutDetailKeys.weightFor(exercise.id, 1);
        expect(shown(tester, weight), '30');

        await Exercises.of(context).setUnit(exercise, .imperial);
        await tester.pumpTimes();
        expect(shown(tester, weight), '66.1', reason: '30 kg in pounds, not "30" under a new label');
        expect(shown(tester, WorkoutDetailKeys.repsFor(exercise.id, 1)), '5', reason: 'reps have no unit');
        expect(set.weight, 30, reason: 'a relabel stores nothing');

        await Exercises.of(context).setUnit(exercise, .metric);
        await tester.pumpTimes();
        expect(shown(tester, weight), '30');
        expect(set.weight, 30);
      });
    }

    testWidgets('a run reads its distance in miles, and its time is left as it was', (tester) async {
      final exercise = Exercise(name: 'Run', category: .cardio, target: .cardio);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first..setMeasurements(distance: 5, duration: 1500);
      final context = await startWorkoutOn(tester, workout);
      final distance = WorkoutDetailKeys.distanceFor(exercise.id, 1);
      final time = shown(tester, WorkoutDetailKeys.durationFor(exercise.id, 1));

      await Exercises.of(context).setUnit(exercise, .imperial);
      await tester.pumpTimes();
      expect(shown(tester, distance), '3.1');
      expect(shown(tester, WorkoutDetailKeys.durationFor(exercise.id, 1)), time);
      expect(set.distance, 5);
    });

    testWidgets('a distance being typed in follows the unit as a weight does', (tester) async {
      final exercise = Exercise(name: 'Run', category: .cardio, target: .cardio);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first;
      final context = await startWorkoutOn(tester, workout);
      final distance = WorkoutDetailKeys.distanceFor(exercise.id, 1);

      await tester.enterText(find.byKey(distance), '5');
      await tester.pump();
      await Exercises.of(context).setUnit(exercise, .imperial);
      await tester.pumpTimes();

      expect(shown(tester, distance), '3.1');
      expect(set.distance, 5);
    });

    testWidgets('a carry reads its load in pounds and its distance in yards', (tester) async {
      final exercise = Exercise(name: "Farmer's Walk", category: .weightedDistance, target: .fullBody);
      final workout = Workout(name: 'W')..add(exercise);
      workout.first.first.setMeasurements(weight: 40, distance: .03);
      final context = await startWorkoutOn(tester, workout);

      await Exercises.of(context).setUnit(exercise, .imperial);
      await tester.pumpTimes();
      expect(shown(tester, WorkoutDetailKeys.weightFor(exercise.id, 1)), '88.2');
      expect(shown(tester, WorkoutDetailKeys.distanceFor(exercise.id, 1)), '32.8');
    });

    testWidgets('the global setting moves a set with no unit of its own the same way', (tester) async {
      final exercise = Exercise(name: 'Bench', category: .barbell, target: .chest);
      final workout = Workout(name: 'W')..add(exercise);
      workout.first.first.setMeasurements(weight: 30, reps: 5);
      final context = await startWorkoutOn(tester, workout);

      Preferences.of(context).setWeightUnit(.imperial);
      await tester.pumpTimes();
      expect(shown(tester, WorkoutDetailKeys.weightFor(exercise.id, 1)), '66.1');
    });

    testWidgets('a field being typed in is rewritten too: what it held was stored in the old unit', (tester) async {
      final exercise = Exercise(name: 'Bench', category: .barbell, target: .chest);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first;
      final context = await startWorkoutOn(tester, workout);
      final weight = WorkoutDetailKeys.weightFor(exercise.id, 1);

      await tester.enterText(find.byKey(weight), '30');
      await tester.pump();
      expect(set.weight, 30);
      await Exercises.of(context).setUnit(exercise, .imperial);
      await tester.pumpTimes();

      expect(shown(tester, weight), '66.1');
      expect(set.weight, 30, reason: 'the typing was kept, in kilograms');
      // and the next keystroke reads the field in the unit it now shows
      await tester.enterText(find.byKey(weight), '66');
      await tester.pump();
      expect(set.weight, closeTo(29.94, .01));
    });
  });

  group('a tick after a unit switch (#954)', () {
    setUp(() {
      when(
        db.setExerciseUnit(exerciseName: anyNamed('exerciseName'), userId: anyNamed('userId'), unit: anyNamed('unit')),
      ).thenAnswer((_) async {});
      when(api.saveUnitPreference(any, any)).thenAnswer((_) async {});
    });

    Future<void> tick(WidgetTester tester, Exercise exercise) async {
      await tester.tapByKey(WorkoutDetailKeys.doneFor(exercise.id, 1));
      await tester.pumpTimes();
    }

    testWidgets('keeps the stored load, never its rounding read back', (tester) async {
      final exercise = Exercise(name: 'Bench', category: .barbell, target: .chest);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first..setMeasurements(weight: 100, reps: 5);
      final context = await startWorkoutOn(tester, workout);

      await Exercises.of(context).setUnit(exercise, .imperial);
      await tester.pumpTimes();
      await tick(tester, exercise);

      expect(set.isCompleted, isTrue);
      expect(set.weight, 100, reason: '"220.5" lb read back is 100.02 kg: a heavier load than was lifted');
    });

    testWidgets('keeps the stored distance of a run', (tester) async {
      final exercise = Exercise(name: 'Run', category: .cardio, target: .cardio);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first..setMeasurements(distance: 5, duration: 1500);
      final context = await startWorkoutOn(tester, workout);

      await Exercises.of(context).setUnit(exercise, .imperial);
      await tester.pumpTimes();
      await tick(tester, exercise);

      expect(set.isCompleted, isTrue);
      expect(set.distance, 5, reason: '"3.1" mi read back is 4.99 km');
    });

    testWidgets("keeps a carry's stored load and distance", (tester) async {
      final exercise = Exercise(name: "Farmer's Walk", category: .weightedDistance, target: .fullBody);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first..setMeasurements(weight: 40, distance: .03);
      final context = await startWorkoutOn(tester, workout);

      await Exercises.of(context).setUnit(exercise, .imperial);
      await tester.pumpTimes();
      await tick(tester, exercise);

      expect(set.isCompleted, isTrue);
      expect(set.weight, 40);
      expect(set.distance, .03);
    });

    testWidgets('a number changed after the switch is read in the new unit', (tester) async {
      final exercise = Exercise(name: 'Bench', category: .barbell, target: .chest);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first..setMeasurements(weight: 100, reps: 5);
      final context = await startWorkoutOn(tester, workout);

      await Exercises.of(context).setUnit(exercise, .imperial);
      await tester.pumpTimes();
      await tester.enterTextAndWait(find.byKey(WorkoutDetailKeys.weightFor(exercise.id, 1)), '225');
      await tick(tester, exercise);

      expect(set.weight, closeTo(102.06, .01));
    });
  });

  testWidgets('a unit that did not change leaves its field alone: a typed "2." keeps its point', (tester) async {
    final exercise = Exercise(name: "Farmer's Walk", category: .weightedDistance, target: .fullBody);
    final workout = Workout(name: 'W')..add(exercise);
    workout.first.first.setMeasurements(weight: 40);
    final context = await startWorkoutOn(tester, workout);
    final distance = find.byKey(WorkoutDetailKeys.distanceFor(exercise.id, 1));

    await tester.enterText(distance, '2');
    await tester.pump();
    await tester.enterText(distance, '2.');
    await tester.pump();
    // the weight's unit moves; a carry's distance goes by the distance setting
    Preferences.of(context).setWeightUnit(.imperial);
    await tester.pumpTimes();

    final field = find.descendant(of: distance, matching: find.byType(EditableText));
    expect(tester.widget<EditableText>(field).controller.text, '2.');
    expect(
      tester
          .widget<EditableText>(
            find.descendant(
              of: find.byKey(WorkoutDetailKeys.weightFor(exercise.id, 1)),
              matching: find.byType(EditableText),
            ),
          )
          .controller
          .text,
      '88.2',
    );
  });

  group('cardio category', () {
    testWidgets('entering distance and duration completes the set', (tester) async {
      final exercise = Exercise(name: 'Running', category: .cardio, target: .cardio);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first;

      await startWorkoutOn(tester, workout);

      final fields = fieldsIn(rowKeyFor(set));
      expect(fields, findsNWidgets(2));

      // distance first, then duration ("130" -> 90 seconds)
      await tester.enterTextAndWait(fields.at(0), '5');
      await tester.enterTextAndWait(fields.at(1), '130');
      await tester.tapByKey(WorkoutDetailKeys.doneFor(exercise.id, 1));
      await tester.pumpTimes();

      expect(set.isCompleted, isTrue);
      expect(set.distance, 5.0);
      expect(set.duration, 90);
    });
  });

  group('completed set toggling', () {
    testWidgets('tapping done on a completed set marks it incomplete again', (tester) async {
      final exercise = Exercise(name: 'Pull Up', category: .repsOnly, target: .back);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first;

      await startWorkoutOn(tester, workout);

      final fields = fieldsIn(rowKeyFor(set));
      await tester.enterTextAndWait(fields.first, '12');
      await tester.tapByKey(WorkoutDetailKeys.doneFor(exercise.id, 1));
      await tester.pumpTimes();
      expect(set.isCompleted, isTrue);

      await tester.tapByKey(WorkoutDetailKeys.doneFor(exercise.id, 1));
      await tester.pumpTimes();

      expect(set.isCompleted, isFalse);
      verify(db.markSetAsIncomplete(set)).called(1);
    });
  });

  group('swipe to remove', () {
    testWidgets('swiping a set away removes it from its exercise', (tester) async {
      final exercise = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
      final workout = Workout(name: 'W')..add(exercise);
      final workoutExercise = workout.first;
      final set = workoutExercise.first;

      await startWorkoutOn(tester, workout);

      final rowFinder = find.byKey(rowKeyFor(set));
      expect(rowFinder, findsOneWidget);

      await tester.fling(rowFinder, const Offset(-600, 0), 1200);
      await tester.pumpTimes(10);

      expect(workoutExercise.contains(set), isFalse);
      verify(db.removeSet(set)).called(1);
      expect(find.byKey(rowKeyFor(set)), findsNothing);
    });
  });

  group('column headers (#225)', () {
    /// What a row's field shows: the fill reaches the model through
    /// `Workouts.editSet`, and the row has to follow it on screen.
    String shown(WidgetTester tester, Key key) {
      final field = find.descendant(of: find.byKey(key), matching: find.byType(TextField), matchRoot: true);
      return tester.widget<TextField>(field.first).controller!.text;
    }

    testWidgets('a value header fills its column from the top set, past the ticked ones', (tester) async {
      final exercise = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
      final workout = three(exercise);
      final [top, second, third] = workout.first.toList();
      await startWorkoutOn(tester, workout);

      await tester.enterTextAndWait(find.byKey(WorkoutDetailKeys.weightFor(exercise.id, 1)), '60');
      await tester.enterTextAndWait(find.byKey(WorkoutDetailKeys.repsFor(exercise.id, 1)), '8');
      third.isCompleted = true;
      // a weight on a barbell brings the warm-ups' offer (#158) under the
      // sets, and the card grows into it: tapped mid-growth, the header is
      // not where it ends up
      await tester.pump(const Duration(milliseconds: 500));

      await tester.tapByKey(WorkoutDetailKeys.fillFor(exercise.id, 'weight'));
      await tester.pumpTimes();

      expect(second.weight, 60.0);
      expect(third.weight, isNull, reason: 'a ticked set is not touched');
      expect(second.reps, isNull, reason: 'only the tapped column');
      expect(top.weight, 60.0);
      expect(shown(tester, WorkoutDetailKeys.weightFor(exercise.id, 2)), '60');
    });

    testWidgets('with nothing to fill from, a header does nothing', (tester) async {
      final exercise = Exercise(name: 'Squat', category: .barbell, target: .legs);
      final workout = three(exercise);
      await startWorkoutOn(tester, workout);

      await tester.tapByKey(WorkoutDetailKeys.fillFor(exercise.id, 'reps'));
      await tester.pumpTimes();

      expect(workout.first.every((set) => set.reps == null), isTrue);
      verifyNever(db.storeMeasurements(any));
    });

    testWidgets('the ✓ header ticks every set that can be, then unticks them all', (tester) async {
      final exercise = Exercise(name: 'Row', category: .barbell, target: .back);
      final workout = three(exercise);
      final [top, second, third] = workout.first.toList();
      for (final set in [top, second]) {
        set.setMeasurements(weight: 50, reps: 10);
      }
      await startWorkoutOn(tester, workout);

      await tester.tapByKey(WorkoutDetailKeys.tickAllFor(exercise.id));
      await tester.pumpTimes();
      expect(
        [top.isCompleted, second.isCompleted, third.isCompleted],
        [true, true, false],
        reason: 'a set with no values cannot be ticked',
      );

      await tester.enterTextAndWait(find.byKey(WorkoutDetailKeys.weightFor(exercise.id, 3)), '50');
      await tester.enterTextAndWait(find.byKey(WorkoutDetailKeys.repsFor(exercise.id, 3)), '10');
      await tester.tapByKey(WorkoutDetailKeys.tickAllFor(exercise.id));
      await tester.pumpTimes();
      expect(third.isCompleted, isTrue);

      await tester.tapByKey(WorkoutDetailKeys.tickAllFor(exercise.id));
      await tester.pumpTimes();
      expect(workout.first.any((set) => set.isCompleted), isFalse, reason: 'all ticked, so all come off');
    });
  });

  group('targets (#173)', () {
    Finder ghost(String text) => find.byWidgetPredicate(
      (widget) => widget is TextField && widget.decoration?.hintText == text,
    );

    Workout aimed(Exercise exercise, {double? weight}) {
      final workout = Workout(name: 'W')..add(exercise);
      workout.first.first
        ..setMeasurements(weight: weight)
        ..target = SetTarget({.reps: const TargetRange(min: 6, max: 10)});
      return workout;
    }

    testWidgets('an empty cell shows the target faintly; the sheet offers no way to change it', (tester) async {
      final exercise = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
      await startWorkoutOn(tester, aimed(exercise, weight: 60));

      expect(ghost('6–10'), findsOneWidget);
      expect(find.text('60'), findsOneWidget, reason: 'the load is prescribed, so its cell holds it');

      await tester.tapByKey(WorkoutDetailKeys.setTypeFor(exercise.id, 1));
      await tester.pumpTimes();
      expect(find.byKey(WorkoutDetailKeys.setTarget), findsNothing, reason: 'a workout logs; a template plans');
    });

    testWidgets('a tick on a ghost row takes the bottom of the target as the set', (tester) async {
      final exercise = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
      final workout = aimed(exercise, weight: 60);
      final set = workout.first.first;
      await startWorkoutOn(tester, workout);

      await tester.tapByKey(WorkoutDetailKeys.doneFor(exercise.id, 1));
      await tester.pumpTimes();

      expect(set.isCompleted, isTrue);
      expect(set.reps, 6);
      expect(set.weight, 60);
      verify(db.markSetAsComplete(set)).called(1);
    });

    testWidgets('a typed value is the set, not the target', (tester) async {
      final exercise = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
      final workout = aimed(exercise, weight: 60);
      final set = workout.first.first;
      await startWorkoutOn(tester, workout);

      await tester.enterTextAndWait(find.byKey(WorkoutDetailKeys.repsFor(exercise.id, 1)), '9');
      await tester.tapByKey(WorkoutDetailKeys.doneFor(exercise.id, 1));
      await tester.pumpTimes();

      expect(set.reps, 9);
      expect(set.isCompleted, isTrue);
    });

    testWidgets('a ghost tick logs the target as stored, never through the cells\' rounding', (tester) async {
      final exercise = Exercise(name: 'Farmer\'s Carry', category: .weightedDistance, target: .fullBody);
      final workout = Workout(name: 'W')..add(exercise);
      final set = workout.first.first
        ..target = SetTarget({
          .weight: const TargetRange(min: 61.25),
          .distance: const TargetRange(min: .04),
        });
      await startWorkoutOn(tester, workout);

      await tester.tapByKey(WorkoutDetailKeys.doneFor(exercise.id, 1));
      await tester.pumpTimes();

      expect(set.isCompleted, isTrue);
      expect(set.distance, .04, reason: 'a carry\'s 40 m, not "0" read back out of a kilometre cell');
      expect(set.weight, 61.25, reason: 'not the 61.3 the cell shows');
    });

    testWidgets('the ✓ header takes every ghost row\'s target too', (tester) async {
      final exercise = Exercise(name: 'Push Up', category: .repsOnly, target: .chest);
      final workout = aimed(exercise)..first.add(ExerciseSet(exercise));
      final [aimedSet, bare] = workout.first.toList();
      await startWorkoutOn(tester, workout);

      await tester.tapByKey(WorkoutDetailKeys.tickAllFor(exercise.id));
      await tester.pumpTimes();

      expect(aimedSet.isCompleted, isTrue);
      expect(aimedSet.reps, 6);
      expect(bare.isCompleted, isFalse, reason: 'nothing typed and nothing aimed at');
    });
  });

  group('set types (#151)', () {
    String? numberShownBy(String exerciseId, int index) {
      final face = find.descendant(
        of: find.byKey(WorkoutDetailKeys.setTypeFor(exerciseId, index)),
        matching: find.byType(Text),
      );
      return (face.evaluate().single.widget as Text).data;
    }

    testWidgets('the number opens the types; a warm-up wears its letter and gives up its number', (tester) async {
      final exercise = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
      final workout = three(exercise);
      final [warmup, ..._] = workout.first.toList();
      await startWorkoutOn(tester, workout);

      await tester.tapByKey(WorkoutDetailKeys.setTypeFor(exercise.id, 1));
      await tester.pumpTimes();
      await tester.tapByKey(WorkoutDetailKeys.setTypeOption(.warmup));
      await tester.pumpTimes();

      expect(warmup.setType, SetType.warmup);
      verify(db.storeMeasurements(warmup)).called(1);
      expect(numberShownBy(exercise.id, 1), 'W');
      expect(numberShownBy(exercise.id, 2), '1', reason: 'the first working set is set one');
      expect(numberShownBy(exercise.id, 3), '2');
    });

    testWidgets('picking the type a set already is makes it plain again', (tester) async {
      final exercise = Exercise(name: 'Squat', category: .barbell, target: .legs);
      final workout = three(exercise);
      final [first, ..._] = workout.first.toList();
      first.setType = .drop;
      await startWorkoutOn(tester, workout);
      expect(numberShownBy(exercise.id, 1), 'D');

      await tester.tapByKey(WorkoutDetailKeys.setTypeFor(exercise.id, 1));
      await tester.pumpTimes();
      await tester.tapByKey(WorkoutDetailKeys.setTypeOption(.drop));
      await tester.pumpTimes();

      expect(first.setType, SetType.normal);
      expect(numberShownBy(exercise.id, 1), '1');
    });

    testWidgets('the help button explains in place, and types nothing', (tester) async {
      final exercise = Exercise(name: 'Deadlift', category: .barbell, target: .back);
      final workout = three(exercise);
      await startWorkoutOn(tester, workout);
      final l = L.of(tester.element(find.byType(WorkoutDetail)));

      await tester.tapByKey(WorkoutDetailKeys.setTypeFor(exercise.id, 1));
      await tester.pumpTimes();
      expect(find.text(l.setTypeFailureExplained), findsNothing);

      await tester.tap(find.byTooltip(l.aboutSetType(l.setTypeFailure)));
      await tester.pumpTimes();

      expect(find.text(l.setTypeFailureExplained), findsOneWidget);
      expect(find.text(l.setTypeFailure), findsOneWidget, reason: 'the menu stays open beside it');
      expect(workout.first.first.setType, SetType.normal);
    });
  });

  group('RPE (#234)', () {
    void rpeOn() {
      SharedPreferences.setMockInitialValues({
        ...pastOnboarding(),
        'weightUnit': 'metric',
        'distanceUnit': 'metric',
        'feature-rpe': 'on',
      });
    }

    Future<void> openPopup(WidgetTester tester, Exercise exercise) async {
      await tester.tapByKey(WorkoutDetailKeys.setTypeFor(exercise.id, 1));
      await tester.pumpTimes();
    }

    testWidgets('off, the popup is the three types alone: the app as it was before RPE', (tester) async {
      final exercise = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
      await startWorkoutOn(tester, three(exercise));

      await openPopup(tester, exercise);

      expect(find.byKey(WorkoutDetailKeys.setTypeOption(.warmup)), findsOneWidget);
      expect(find.byKey(WorkoutDetailKeys.rpeValue(8)), findsNothing);
    });

    testWidgets('on, a rating lands on the set, closes the popup, and its cell says so', (tester) async {
      rpeOn();
      final exercise = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
      final workout = three(exercise);
      final set = workout.first.first;
      await startWorkoutOn(tester, workout);

      await openPopup(tester, exercise);
      await tester.tapByKey(WorkoutDetailKeys.rpeValue(8.5));
      await tester.pumpTimes();

      expect(set.rpe, 8.5);
      expect(set.setType, SetType.normal, reason: 'a rating is not a type');
      verify(db.storeMeasurements(set)).called(1);
      expect(find.byKey(WorkoutDetailKeys.rpeValue(8.5)), findsNothing, reason: 'the popup closes on a rating');
      expect(find.text('@8.5'), findsOneWidget);
    });

    testWidgets('picking the rating a set already has clears it', (tester) async {
      rpeOn();
      final exercise = Exercise(name: 'Squat', category: .barbell, target: .legs);
      final workout = three(exercise);
      final set = workout.first.first..rpe = 9;
      await startWorkoutOn(tester, workout);
      expect(find.text('@9'), findsOneWidget);

      await openPopup(tester, exercise);
      await tester.tapByKey(WorkoutDetailKeys.rpeValue(9));
      await tester.pumpTimes();

      expect(set.rpe, isNull);
      expect(find.text('@9'), findsNothing);
    });

    testWidgets('the × clears a rating, and is there only while there is one', (tester) async {
      rpeOn();
      final exercise = Exercise(name: 'Row', category: .barbell, target: .back);
      final workout = three(exercise);
      final [rated, plain, ..._] = workout.first.toList();
      rated.rpe = 8;
      await startWorkoutOn(tester, workout);

      await tester.tapByKey(WorkoutDetailKeys.setTypeFor(exercise.id, 2));
      await tester.pumpTimes();
      expect(find.byKey(WorkoutDetailKeys.clearRpe), findsNothing, reason: 'an unrated set has nothing to clear');
      await tester.tapAt(Offset.zero);
      await tester.pumpTimes();

      await openPopup(tester, exercise);
      await tester.tapByKey(WorkoutDetailKeys.clearRpe);
      await tester.pumpTimes();

      expect(rated.rpe, isNull);
      expect(plain.rpe, isNull);
      expect(find.text('@8'), findsNothing);
    });

    testWidgets('the help button unfolds the scale in place, and rates nothing', (tester) async {
      rpeOn();
      final exercise = Exercise(name: 'Deadlift', category: .barbell, target: .back);
      final workout = three(exercise);
      await startWorkoutOn(tester, workout);
      final l = L.of(tester.element(find.byType(WorkoutDetail)));

      await openPopup(tester, exercise);
      expect(find.text(l.rpeScale10), findsNothing);
      await tester.tap(find.byTooltip(l.aboutRpe));
      await tester.pumpTimes();

      expect(find.text(l.rpeScale10), findsOneWidget);
      expect(find.byKey(WorkoutDetailKeys.rpeValue(8)), findsOneWidget, reason: 'the popup stays open');
      expect(workout.first.first.rpe, isNull);
    });

    testWidgets('off, a stored rating stays stored and unshown', (tester) async {
      final exercise = Exercise(name: 'Deadlift', category: .barbell, target: .back);
      final workout = three(exercise);
      final set = workout.first.first..rpe = 7;
      await startWorkoutOn(tester, workout);

      expect(find.text('@7'), findsNothing);
      expect(set.rpe, 7);
    });
  });

  /// Drop sets as one effort (#614): drops hang off their set by a rail, one
  /// long press ticks the lot, and "Add drop" lives in the set's popup.
  group('drop sets', () {
    final raise = Exercise(name: 'Lateral Raise', category: .dumbbell, target: .core);

    /// A set with two drops, then a plain set, all with a load to tick.
    Workout dropped() {
      final workout = Workout(name: 'W')..add(raise);
      workout.first.first.setMeasurements(weight: 12, reps: 10);
      workout.first
        ..add(ExerciseSet(raise, weight: 8, reps: 8, setType: .drop))
        ..add(ExerciseSet(raise, weight: 6, reps: 8, setType: .drop))
        ..add(ExerciseSet(raise, weight: 12, reps: 10));
      return workout;
    }

    Finder tick(ExerciseSet set) => find.descendant(of: find.byKey(rowKeyFor(set)), matching: find.byIcon(Icons.done));

    setUp(() {
      when(db.addSet(any, any)).thenAnswer((_) async {});
    });

    testWidgets('a drop hangs off its set by a rail and shows no letter', (tester) async {
      final context = await startWorkoutOn(tester, dropped());
      await tester.pumpTimes();
      final [lead, one, two, plain] = Workouts.of(context).activeWorkout!.first.toList();

      for (final set in [lead, one, two]) {
        expect(find.byKey(WorkoutDetailKeys.dropRail(set.id)), findsOneWidget);
      }
      expect(find.byKey(WorkoutDetailKeys.dropRail(plain.id)), findsNothing);
      expect(find.text('D'), findsNothing);
      // the set after the drops is the second set, not the fourth
      expect(find.descendant(of: find.byKey(rowKeyFor(plain)), matching: find.text('2')), findsOneWidget);
    });

    testWidgets('a set rebuilt under its row is read again, never stored back mid-build', (tester) async {
      final workout = Workout(name: 'W')..add(raise);
      workout.first
        ..first.setMeasurements(weight: 12, reps: 10)
        ..add(ExerciseSet(raise, weight: 20, reps: 5));
      final errors = <FlutterErrorDetails>[];
      final original = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = original);

      final context = await startWorkoutOn(tester, workout);
      await tester.pumpTimes();
      final workouts = Workouts.of(context);
      final exercise = workouts.activeWorkout!.first;
      clearInteractions(db);

      // a re-stamp (#614) hands the row a new copy of its set, under its id:
      // the second used to find its listeners attached twice, and stored the
      // field it was clearing while the rows built
      for (var i = 0; i < 3; i++) {
        final behind = exercise.last;
        exercise
          ..remove(behind)
          ..add(behind.copy(sameId: true));
        await workouts.storeMeasurements(exercise.first);
        await tester.pumpTimes();
      }

      FlutterError.onError = original;
      expect(errors, isEmpty, reason: 'nothing notifies while the rows build');
      verify(db.storeMeasurements(exercise.first)).called(3);
      verifyNever(db.storeMeasurements(exercise.last));
      expect((exercise.last.weight, exercise.last.reps), (20.0, 5), reason: 'the rebuilt set keeps its load');
      expect(find.descendant(of: find.byKey(rowKeyFor(exercise.last)), matching: find.text('20')), findsOneWidget);
    });

    testWidgets('the rail is one line: each row\'s piece reaches the next', (tester) async {
      final context = await startWorkoutOn(tester, dropped());
      await tester.pumpTimes();
      final [lead, one, two, _] = Workouts.of(context).activeWorkout!.first.toList();

      Rect rail(ExerciseSet set) => tester.getRect(find.byKey(WorkoutDetailKeys.dropRail(set.id)));
      final pieces = [rail(lead), rail(one), rail(two)];
      for (final (upper, lower) in [(pieces[0], pieces[1]), (pieces[1], pieces[2])]) {
        expect(upper.bottom, greaterThanOrEqualTo(lower.top), reason: 'no gap between one row and the next');
        expect(upper.center.dx, moreOrLessEquals(lower.center.dx), reason: 'one vertical line');
      }
    });

    testWidgets('a long press on any tick of the effort ticks it whole, and again unticks it', (tester) async {
      final context = await startWorkoutOn(tester, dropped());
      await tester.pumpTimes();
      final [lead, one, two, plain] = Workouts.of(context).activeWorkout!.first.toList();

      await tester.longPress(tick(one));
      await tester.pumpTimes();
      expect([lead, one, two].map((set) => set.isCompleted), everyElement(isTrue));
      expect(plain.isCompleted, isFalse, reason: 'the next set is not part of it');

      await tester.longPress(tick(lead));
      await tester.pumpTimes();
      expect([lead, one, two].map((set) => set.isCompleted), everyElement(isFalse));
    });

    testWidgets('a tap still ticks one drop alone', (tester) async {
      final context = await startWorkoutOn(tester, dropped());
      await tester.pumpTimes();
      final [lead, one, two, _] = Workouts.of(context).activeWorkout!.first.toList();

      await tester.tap(tick(one));
      await tester.pumpTimes();
      expect((lead.isCompleted, one.isCompleted, two.isCompleted), (false, true, false));
    });

    testWidgets('rest starts once, after the last drop is ticked', (tester) async {
      final context = await startWorkoutOn(tester, dropped());
      when(
        db.setRestTimer(
          exerciseName: anyNamed('exerciseName'),
          userId: anyNamed('userId'),
          seconds: anyNamed('seconds'),
        ),
      ).thenAnswer((_) async {});
      await (Timers.of(context)..userId = 'u1').setRestTimer(raise.id, 90);
      await tester.pumpTimes();
      final [lead, one, two, _] = Workouts.of(context).activeWorkout!.first.toList();
      final alarms = Alarms.of(context);

      await tester.tap(tick(lead));
      await tester.pumpTimes();
      await tester.tap(tick(one));
      await tester.pumpTimes();
      expect(alarms.activeExerciseTotal, isNot(90), reason: 'straight into the next drop');

      await tester.tap(tick(two));
      await tester.pumpTimes();
      expect(alarms.activeExerciseTotal, 90);
      alarms.stopActiveExerciseTimer();
      await tester.pumpTimes();
    });

    testWidgets('a set with no drops has no long press to announce', (tester) async {
      final context = await startWorkoutOn(tester, dropped());
      await tester.pumpTimes();
      final [lead, _, _, plain] = Workouts.of(context).activeWorkout!.first.toList();
      expect(
        find.descendant(
          of: find.byKey(rowKeyFor(lead)),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Semantics && widget.properties.hintOverrides?.onLongPressHint == 'Tick the whole drop set',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(rowKeyFor(plain)),
          matching: find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.onLongPress != null),
        ),
        findsNothing,
      );
    });

    testWidgets('"Add drop" puts a drop after the last one, before the next set', (tester) async {
      final context = await startWorkoutOn(tester, dropped());
      await tester.pumpTimes();
      final exercise = Workouts.of(context).activeWorkout!.first;
      final [lead, one, two, plain] = exercise.toList();

      await tester.tapByKey(WorkoutDetailKeys.setTypeFor(raise.id, 1));
      await tester.pumpTimes();
      await tester.tapByKey(WorkoutDetailKeys.addDrop);
      await tester.pumpTimes();

      final sets = exercise.toList();
      expect(sets.length, 5);
      expect([sets[0], sets[1], sets[2]], [same(lead), same(one), same(two)]);
      // the set behind, started again after the drop if it had to be: itself
      expect((sets[4].id, sets[4].weight, sets[4].reps), (plain.id, plain.weight, plain.reps));
      expect(sets[3].setType, SetType.drop);
      expect((sets[3].weight, sets[3].reps, sets[3].isCompleted), (6.0, 8, false));
      expect(sets.toList()..sort(), sets, reason: 'the server orders by start');
      expect(find.byKey(WorkoutDetailKeys.dropRail(sets[3].id)), findsOneWidget);
    });

    testWidgets('removing a set removes its drops; removing a drop removes it alone', (tester) async {
      final context = await startWorkoutOn(tester, dropped());
      await tester.pumpTimes();
      final exercise = Workouts.of(context).activeWorkout!.first;
      final [lead, one, two, plain] = exercise.toList();

      await tester.fling(find.byKey(rowKeyFor(two)), const Offset(-600, 0), 1200);
      await tester.pumpTimes(10);
      expect(exercise.toList(), [same(lead), same(one), same(plain)]);

      await tester.fling(find.byKey(rowKeyFor(lead)), const Offset(-600, 0), 1200);
      await tester.pumpTimes(10);
      expect(exercise.toList(), [same(plain)]);
    });

    testWidgets('a warm-up has no "Add drop"', (tester) async {
      final workout = dropped();
      workout.first.first.setType = .warmup;
      await startWorkoutOn(tester, workout);
      await tester.pumpTimes();

      await tester.tapByKey(WorkoutDetailKeys.setTypeFor(raise.id, 1));
      await tester.pumpTimes();
      expect(find.byKey(WorkoutDetailKeys.addDrop), findsNothing);
    });
  });
}

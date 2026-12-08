import 'package:clock/clock.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/navigation/router/router.dart';
import 'package:heart/presentation/routes/history/history.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

/// A workout's own page offers what its card in History offers (#882): from
/// the grid or the calendar, which open the page and show no card menu, it
/// was the only way to delete a workout, and there was none.
void main() {
  late MockLocalDatabase db;
  late MockApi api;

  final squat = Exercise.fromJson({'id': 'squat', 'name': 'Squat', 'category': 'Barbell', 'target': 'Legs'});
  final now = DateTime(2026, 11, 20, 12);
  final dayA = () {
    final workout = Workout(name: 'Day A')..start = DateTime(2026, 11, 18, 9);
    workout.add(squat);
    workout.completeAllSets();
    return workout..finish(DateTime(2026, 11, 18, 10));
  }();

  setUp(() {
    db = MockLocalDatabase();
    api = MockApi();
    stubStartup(db, api);
    when(db.getWorkoutHistory(any)).thenAnswer((_) async => [dayA]);
    when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [squat]));
    when(db.deleteWorkout(any)).thenAnswer((_) async {});
    when(api.getHiddenWorkouts()).thenAnswer((_) async => []);
    when(api.deleteWorkout(any)).thenAnswer((_) async => true);
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues(pastOnboarding());
    await const TestAppHarness().pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: MockCdn(),
      firebaseAuth: MockFirebaseAuth(
        mockUser: MockUser(uid: 'muffin', email: 'muffin@test'),
        signedIn: true,
      ),
      settle: false,
    );
    await tester.tapByKey(AppKeys.historyStack);
    await tester.pumpTimes();
  }

  /// The words of the open menu's rows, top to bottom.
  List<String> rows(WidgetTester tester) {
    return [
      for (final item in tester.widgetList<PopupMenuItem<Object?>>(find.bySubtype<PopupMenuItem<Object?>>()))
        for (final text in tester.widgetList<Text>(
          find.descendant(of: find.byWidget(item), matching: find.byType(Text)),
        ))
          ?text.data,
    ];
  }

  Future<List<String>> cardRows(WidgetTester tester) async {
    await tester.tap(find.descendant(of: find.byType(HistoryPage), matching: find.byTooltip('More options')).first);
    await tester.pumpTimes();
    final shown = rows(tester);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpTimes();
    return shown;
  }

  Future<void> openPage(WidgetTester tester) async {
    await tester.tap(find.text('Day A').first);
    await tester.pumpTimes();
    expect(find.byType(WorkoutEditor), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Workout options'));
    await tester.pumpTimes();
  }

  testWidgets("the page's menu ends with its card's actions, Edit aside", (tester) async {
    await withClock(Clock.fixed(now), () async {
      await pump(tester);
      final card = await cardRows(tester);
      await openPage(tester);

      final page = rows(tester);
      expect(card, contains('Edit'));
      expect(page, isNot(contains('Edit')), reason: 'the page is where Edit leads');
      expect(
        page.sublist(page.length - (card.length - 1)),
        [...card.where((row) => row != 'Edit')],
        reason: 'the same actions, in the same order',
      );
    });
  });

  testWidgets('deleting from the page asks, deletes and goes back to History', (tester) async {
    await withClock(Clock.fixed(now), () async {
      await pump(tester);
      await openPage(tester);

      await tester.tapByKey(AppKeys.deleteWorkout(dayA.id));
      await tester.pumpTimes();
      expect(find.text('Delete this workout?'), findsOneWidget);
      verifyNever(api.deleteWorkout(any));

      await tester.tapByKey(AppKeys.deleteWorkoutConfirm);
      await tester.pumpTimes();

      verify(api.deleteWorkout(dayA.id)).called(1);
      expect(find.byType(WorkoutEditor), findsNothing);
      expect(find.byType(HistoryPage), findsOneWidget);
      expect(find.text('Day A'), findsNothing);
    });
  });

  testWidgets('an action with nowhere to lead is left out, not dead', (tester) async {
    await withClock(Clock.fixed(now), () async {
      await pump(tester);
      // a host that wires neither Repeat nor Save as template
      Navigator.of(tester.element(find.byType(HistoryPage))).push(
        MaterialPageRoute<void>(builder: (_) => WorkoutEditor(copy: Workout.fromJson(dayA.toMap()))),
      );
      await tester.pumpTimes();
      await tester.tap(find.bySemanticsLabel('Workout options'));
      await tester.pumpTimes();

      final page = rows(tester);
      expect(page, isNot(contains('Save as template')));
      expect(page, isNot(contains('Repeat')));
      expect(page, contains('Delete'), reason: 'what needs no host stays');
    });
  });

  testWidgets("the page opened over any tab edits a copy, and offers the card's actions", (tester) async {
    await withClock(Clock.fixed(now), () async {
      await pump(tester);
      HeartRouter.of(tester.element(find.byType(HistoryPage))).pushWorkoutOver(dayA.id);
      await tester.pumpTimes();

      final editor = tester.widget<WorkoutEditor>(find.byType(WorkoutEditor));
      final kept = Workouts.of(tester.element(find.byType(WorkoutEditor))).lookup(dayA.id);
      expect(editor.copy, isNot(same(kept)), reason: "what is typed here is not History's until saved");

      await tester.tap(find.bySemanticsLabel('Workout options'));
      await tester.pumpTimes();
      expect(rows(tester), containsAll(['Save as template', 'Repeat', 'Delete']));
    });
  });
}

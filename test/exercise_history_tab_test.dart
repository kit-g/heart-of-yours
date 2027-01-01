// The exercise detail page's History tab (lib/presentation/routes/exercises/
// history.dart, a `part of` file reached only through the real
// ExerciseDetailPage — there is no public class to instantiate directly).
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart' hide Page;
import 'package:mockito/mockito.dart';

import 'support/exercise_detail_test_helpers.dart';
import 'support/zones.dart';

void main() {
  final bench = Exercise(name: 'Bench Press', category: .barbell, target: .chest);

  testWidgets('no history yet renders the empty state', (tester) async {
    await pumpExerciseDetail(tester, bench, initialTab: 'history');
    await tester.pumpAndSettle();

    final l = L.of(tester.element(find.byType(Scaffold).first));
    expect(find.text(l.emptyExerciseHistoryTitle), findsOneWidget);
    expect(find.text(l.emptyExerciseHistoryBody), findsOneWidget);
  });

  testWidgets('a failed lookup renders the error state', (tester) async {
    final state = await buildExerciseDetailState();
    when(
      state.exerciseService.getExerciseHistory(any, any, pageSize: anyNamed('pageSize'), anchor: anyNamed('anchor')),
    ).thenThrow(StateError('offline'));

    await pumpExerciseDetail(tester, bench, initialTab: 'history', state: state);
    await tester.pumpAndSettle();

    final l = L.of(tester.element(find.byType(Scaffold).first));
    expect(find.text(l.errorExerciseHistoryTitle), findsOneWidget);
  });

  testWidgets('logged sets render as cards, newest first, and tapping one opens its workout', (tester) async {
    final state = await buildExerciseDetailState();
    final newer = TestExerciseAct(
      workoutId: 'w-newer',
      workoutName: 'Push Day',
      start: DateTime(2024, 6, 10, 9),
      sets: [ExerciseSet(bench, weight: 100.0, reps: 5)],
    );
    final older = TestExerciseAct(
      workoutId: 'w-older',
      workoutName: 'Pull Day',
      start: DateTime(2024, 6, 3, 9),
      sets: [ExerciseSet(bench, weight: 90.0, reps: 8)],
    );
    when(
      state.exerciseService.getExerciseHistory(any, any, pageSize: anyNamed('pageSize'), anchor: anyNamed('anchor')),
    ).thenAnswer((_) async => [older, newer]);

    String? tapped;
    await pumpExerciseDetail(
      tester,
      bench,
      initialTab: 'history',
      state: state,
      onTapWorkout: (id) async => tapped = id,
    );
    await tester.pumpAndSettle();

    expect(find.text('Push Day'), findsOneWidget);
    expect(find.text('Pull Day'), findsOneWidget);
    // sorted newest first: "Push Day" (Jun 10) precedes "Push Day (last week)"
    final positions = tester.getTopLeft(find.text('Push Day')).dy;
    final olderPosition = tester.getTopLeft(find.text('Pull Day')).dy;
    expect(positions, lessThan(olderPosition));

    expect(
      find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().contains('x 5')),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().contains('x 8')),
      findsOneWidget,
    );

    await tester.tap(find.text('Pull Day'));
    await tester.pumpAndSettle();
    expect(tapped, 'w-older');
  });

  testWidgets('an edit elsewhere (Workouts notifying) re-runs the query', (tester) async {
    final state = await buildExerciseDetailState();
    var calls = 0;
    when(
      state.exerciseService.getExerciseHistory(any, any, pageSize: anyNamed('pageSize'), anchor: anyNamed('anchor')),
    ).thenAnswer((_) async {
      calls++;
      return <ExerciseAct>[];
    });

    await pumpExerciseDetail(tester, bench, initialTab: 'history', state: state);
    await tester.pumpAndSettle();
    expect(calls, 1);

    state.workouts.notifyListeners();
    await tester.pumpAndSettle();
    expect(calls, 2);
  });

  testWidgets('bodyweight sets with no added weight read as reps only', (tester) async {
    final pushUp = Exercise(name: 'Push Up', category: .weightedBodyWeight, target: .chest);
    final state = await buildExerciseDetailState();
    when(
      state.exerciseService.getExerciseHistory(any, any, pageSize: anyNamed('pageSize'), anchor: anyNamed('anchor')),
    ).thenAnswer(
      (_) async => [
        TestExerciseAct(
          workoutId: 'w1',
          start: DateTime(2024, 6, 10),
          sets: [ExerciseSet(pushUp, reps: 12)],
        ),
      ],
    );

    await pumpExerciseDetail(tester, pushUp, initialTab: 'history', state: state);
    await tester.pumpAndSettle();

    expect(
      find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().contains('12 x')),
      findsOneWidget,
    );
  });

  testWidgets('a left set and the right one after it read as one numbered line (#549)', (tester) async {
    final curl = Exercise(name: 'Curl', category: .dumbbell, target: .arms).copyWith(oneSided: true);
    final state = await buildExerciseDetailState();
    final act = TestExerciseAct(
      workoutId: 'w-arms',
      workoutName: 'Arm Day',
      start: DateTime(2024, 6, 10, 9),
      sets: [
        ExerciseSet(curl, weight: 12.0, reps: 10)..sides = .left,
        ExerciseSet(curl, weight: 12.0, reps: 9)..sides = .right,
        ExerciseSet(curl, weight: 10.0, reps: 12)..sides = .left,
      ],
    );
    when(
      state.exerciseService.getExerciseHistory(any, any, pageSize: anyNamed('pageSize'), anchor: anyNamed('anchor')),
    ).thenAnswer((_) async => [act]);

    await pumpExerciseDetail(tester, curl, initialTab: 'history', state: state);
    await tester.pumpAndSettle();

    String? line(String start) {
      return tester
          .widgetList<RichText>(find.byType(RichText))
          .map((each) => each.text.toPlainText())
          .where((text) => text.startsWith(start))
          .firstOrNull;
    }

    expect(line('1.'), endsWith('12 x 10 / 9 (L/R)'));
    expect(line('2.'), endsWith('10 x 12 (L)'));
    expect(line('3.'), isNull);
  });

  testWidgets('a drop between the sides does not part them, and reads after its own side (#549, #614)', (tester) async {
    final curl = Exercise(name: 'Curl', category: .dumbbell, target: .arms).copyWith(oneSided: true);
    final state = await buildExerciseDetailState();
    final act = TestExerciseAct(
      workoutId: 'w-arms',
      workoutName: 'Arm Day',
      start: DateTime(2024, 6, 10, 9),
      sets: [
        ExerciseSet(curl, weight: 12.0, reps: 10)..sides = .left,
        ExerciseSet(curl, weight: 8.0, reps: 8, setType: .drop)..sides = .left,
        ExerciseSet(curl, weight: 12.0, reps: 9)..sides = .right,
      ],
    );
    when(
      state.exerciseService.getExerciseHistory(any, any, pageSize: anyNamed('pageSize'), anchor: anyNamed('anchor')),
    ).thenAnswer((_) async => [act]);

    await pumpExerciseDetail(tester, curl, initialTab: 'history', state: state);
    await tester.pumpAndSettle();

    final lines = tester
        .widgetList<RichText>(find.byType(RichText))
        .map((each) => each.text.toPlainText())
        .where((text) => RegExp(r'^\d+\.').hasMatch(text));
    expect(lines.where((text) => text.startsWith('1.')).single, endsWith('12 x 10 → 8 x 8 / 12 x 9 (L/R)'));
    expect(lines.where((text) => text.startsWith('2.')), isEmpty);
  });

  // Starts are UTC (#949): an evening west of Greenwich is already the next
  // day there, and the card's date read it while the line under it read the
  // user's weekday and time. Only a zone behind UTC shows it: `make
  // test-zones` runs this file under TZ=America/Toronto
  testWidgets(
    "the card's date is the day it started on the user's clock (#949)",
    (tester) async {
      final state = await buildExerciseDetailState();
      // Tuesday, Dec 8, 11:30 p.m. here: Dec 9 in UTC
      final start = DateTime(2026, 12, 8, 23, 30).toUtc();
      when(
        state.exerciseService.getExerciseHistory(any, any, pageSize: anyNamed('pageSize'), anchor: anyNamed('anchor')),
      ).thenAnswer(
        (_) async => [
          TestExerciseAct(
            workoutId: 'w-late',
            workoutName: 'Late Push',
            start: start,
            sets: [ExerciseSet(bench, weight: 100.0, reps: 5)],
          ),
        ],
      );

      await pumpExerciseDetail(tester, bench, initialTab: 'history', state: state);
      await tester.pumpAndSettle();

      expect(find.text('Dec 8, 2026'), findsOneWidget);
      expect(find.text('Dec 9, 2026'), findsNothing);
      // the locale's own space before PM, which CLDR makes a narrow one
      expect(find.textContaining(RegExp(r'^Tuesday 11:30\sPM$')), findsOneWidget);
    },
    skip: !behindUtc,
  );

  // the card's weekday and time are the locale's own: a 24-hour clock where
  // the locale keeps one, never a forced "h:mm a"
  testWidgets("the card's time is on the locale's clock", (tester) async {
    final state = await buildExerciseDetailState();
    when(
      state.exerciseService.getExerciseHistory(any, any, pageSize: anyNamed('pageSize'), anchor: anyNamed('anchor')),
    ).thenAnswer(
      (_) async => [
        TestExerciseAct(
          workoutId: 'w-late',
          workoutName: 'Late Push',
          start: DateTime(2026, 12, 8, 23, 30).toUtc(),
          sets: [ExerciseSet(bench, weight: 100.0, reps: 5)],
        ),
      ],
    );

    await pumpExerciseDetail(tester, bench, initialTab: 'history', state: state, locale: const Locale('ru'));
    await tester.pumpAndSettle();

    expect(find.text('вторник 23:30'), findsOneWidget);
    expect(find.textContaining('PM'), findsNothing);
  });
}

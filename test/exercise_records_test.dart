// The exercise detail page's Records tab (lib/presentation/routes/exercises/
// records.dart) — PRs and lifetime totals for one exercise. Reached only
// through the real ExerciseDetailPage; the tab classes are private to the
// `part of` library.
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/core/utils/year_records.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart' hide Page;
import 'package:mockito/mockito.dart';

import 'support/exercise_detail_test_helpers.dart';

void main() {
  final bench = Exercise(name: 'Bench Press', category: .barbell, target: .chest);

  testWidgets('never performed renders the empty state', (tester) async {
    await pumpExerciseDetail(tester, bench, initialTab: 'records');
    await tester.pumpAndSettle();

    final l = L.of(tester.element(find.byType(Scaffold).first));
    expect(find.text(l.emptyExerciseHistoryTitle), findsOneWidget);
  });

  testWidgets('a failed lookup renders the error state', (tester) async {
    final state = await buildExerciseDetailState();
    when(state.exerciseService.getRecord(any, any)).thenThrow(StateError('offline'));

    await pumpExerciseDetail(tester, bench, initialTab: 'records', state: state);
    await tester.pumpAndSettle();

    final l = L.of(tester.element(find.byType(Scaffold).first));
    expect(find.text(l.errorExerciseHistoryTitle), findsOneWidget);
  });

  testWidgets('records render as tiles, rep maxes, and lifetime totals; tapping a tile opens its workout', (
    tester,
  ) async {
    final state = await buildExerciseDetailState();
    when(state.exerciseService.getRecord(any, any)).thenAnswer(
      (_) async => {
        'heaviest': {'weight': 100.0, 'reps': 5, 'at': '2024-06-01T00:00:00.000Z', 'workoutId': 'w-heaviest'},
        'oneRepMax': {
          'value': 120.0,
          'weight': 100.0,
          'reps': 5,
          'at': '2024-06-01T00:00:00.000Z',
          'workoutId': 'w-1rm',
        },
        'mostReps': {'reps': 12, 'weight': 60.0, 'at': '2024-05-01T00:00:00.000Z', 'workoutId': 'w-reps'},
        'repMaxes': [
          {'reps': 1, 'weight': 120.0, 'at': '2024-06-01T00:00:00.000Z', 'workoutId': 'w-1rm'},
          {'reps': 5, 'weight': 100.0, 'at': '2024-06-01T00:00:00.000Z', 'workoutId': 'w-heaviest'},
        ],
        'sessions': 10,
        'totalVolume': 50000.0,
        'totalReps': 500,
        'firstAt': '2023-01-01T00:00:00.000Z',
      },
    );

    String? tapped;
    await pumpExerciseDetail(
      tester,
      bench,
      initialTab: 'records',
      state: state,
      onTapWorkout: (id) async => tapped = id,
    );
    await tester.pumpAndSettle();

    final l = L.of(tester.element(find.byType(Scaffold).first));
    // record tile labels render uppercased (see _RecordTile)
    expect(find.text(l.maxWeight.toUpperCase()), findsOneWidget);
    expect(find.text(l.estimatedOneRepMax.toUpperCase()), findsOneWidget);
    expect(find.text(l.mostReps.toUpperCase()), findsOneWidget);
    expect(find.text(l.repMaxes), findsOneWidget);
    expect(find.text(l.allTime), findsOneWidget);
    expect(find.text(l.sessions), findsOneWidget);
    expect(find.text(l.totalVolume), findsOneWidget);
    // one-rep max row's reps count, formatted through repMaxCount
    expect(find.text(l.repMaxCount(1)), findsOneWidget);
    expect(find.text(l.repMaxCount(5)), findsOneWidget);

    await tester.tap(find.text(l.maxWeight.toUpperCase()));
    await tester.pumpAndSettle();
    expect(tapped, 'w-heaviest');
  });

  testWidgets('an edit elsewhere (Workouts notifying) re-runs the query', (tester) async {
    final state = await buildExerciseDetailState();
    var calls = 0;
    when(state.exerciseService.getRecord(any, any)).thenAnswer((_) async {
      calls++;
      return null;
    });

    await pumpExerciseDetail(tester, bench, initialTab: 'records', state: state);
    await tester.pumpAndSettle();
    expect(calls, 1);

    state.workouts.notifyListeners();
    await tester.pumpAndSettle();
    expect(calls, 2);
  });

  // The store answers in the order it is asked (sqflite's queue), so a read
  // asked before a set's write shows the set as it was. Heard before the
  // write was with the store, the tab stood one change behind (#842).
  testWidgets('with a workout open, the all-time tiles and the year follow each edit of a set', (tester) async {
    final state = await buildExerciseDetailState();
    await state.workouts.startWorkout(source: .blank, name: 'Push');
    await state.workouts.startExercise(bench);
    final set = state.workouts.activeWorkout!.first.first;

    // what the store holds: read when asked, written when asked
    double stored = 100;
    when(state.workoutService.storeMeasurements(any)).thenAnswer((i) async {
      stored = (i.positionalArguments.single as ExerciseSet).weight!;
    });
    // the year's best is the open workout's set; the all-time record, from
    // another workout, is a hundred over it, so the year has a row of its own
    // and each is told from the other
    Map read({required bool year}) {
      return {
        'heaviest': switch (year) {
          true => {'weight': stored, 'reps': 5, 'at': '2026-11-29T00:00:00.000Z', 'workoutId': 'w-open'},
          false => {'weight': stored + 100, 'reps': 5, 'at': '2024-06-01T00:00:00.000Z', 'workoutId': 'w-old'},
        },
        'sessions': 2,
      };
    }

    when(state.exerciseService.getRecord(any, any)).thenAnswer((_) => Future.value(read(year: false)));
    var yearAsked = 0;
    await pumpExerciseDetail(
      tester,
      bench,
      initialTab: 'records',
      state: state,
      yearRecords: YearRecords(
        since: (_, _, _) {
          yearAsked++;
          return Future.value(read(year: true));
        },
        now: () => DateTime(2026, 11, 29),
      ),
    );
    await tester.pumpAndSettle();
    final l = L.of(tester.element(find.byType(Scaffold).first));
    expect(find.text(l.bestOfYear('2026')), findsOneWidget);
    expect(find.textContaining('200'), findsOneWidget);
    expect(find.textContaining('100'), findsOneWidget);

    for (final weight in [105, 110]) {
      final asked = yearAsked;
      await state.workouts.editSet(set, weight: weight.toDouble(), reps: 5);
      await tester.pumpAndSettle();

      expect(yearAsked, asked + 1, reason: 'one read an edit');
      expect(find.textContaining('${weight + 100}'), findsOneWidget, reason: 'the tile after $weight');
      expect(find.textContaining('$weight'), findsOneWidget, reason: "the year's row after $weight");
      for (final before in [weight - 5, weight + 95]) {
        expect(find.textContaining('$before'), findsNothing, reason: 'nothing of the edit before');
      }
    }
  });

  group("this year's bests beside the all-time records (#550)", () {
    Map allTime() {
      return {
        'heaviest': {'weight': 100.0, 'reps': 5, 'at': '2024-06-01T00:00:00.000Z', 'workoutId': 'w-old'},
        'mostReps': {'reps': 12, 'weight': 60.0, 'at': '2026-02-01T00:00:00.000Z', 'workoutId': 'w-reps'},
        'sessions': 10,
      };
    }

    Future<({L l, List<(String, DateTime)> asked})> pump(
      WidgetTester tester,
      Map? year, {
      void Function(String id)? onTap,
      Size size = const Size(390, 844),
      bool fails = false,
    }) async {
      final state = await buildExerciseDetailState();
      when(state.exerciseService.getRecord(any, any)).thenAnswer((_) async => allTime());
      final asked = <(String, DateTime)>[];

      await pumpExerciseDetail(
        tester,
        bench,
        initialTab: 'records',
        state: state,
        size: size,
        onTapWorkout: (id) async => onTap?.call(id),
        yearRecords: YearRecords(
          since: (userId, _, since) async {
            asked.add((userId, since));
            if (fails) throw StateError('closed');
            return year;
          },
          now: () => DateTime(2026, 11, 29),
        ),
      );
      await tester.pumpAndSettle();
      return (l: L.of(tester.element(find.byType(Scaffold).first)), asked: asked);
    }

    testWidgets('a best below the all-time record gets its own row, and opens its own workout', (tester) async {
      String? tapped;
      final (:l, :asked) = await pump(
        tester,
        {
          'heaviest': {'weight': 90.0, 'reps': 5, 'at': '2026-03-01T00:00:00.000Z', 'workoutId': 'w-march'},
          'mostReps': {'reps': 12, 'weight': 60.0, 'at': '2026-02-01T00:00:00.000Z', 'workoutId': 'w-reps'},
        },
        onTap: (id) => tapped = id,
      );

      // the year starts on 1 January where the device is
      expect(asked, [('u1', DateTime(2026))]);
      expect(find.text(l.bestOfYear('2026')), findsOneWidget);
      // all-time untouched: its tile still reads 100
      expect(find.textContaining('100'), findsOneWidget);
      expect(find.textContaining('90'), findsOneWidget);
      // the one that is the all-time record says so, once
      expect(find.textContaining(l.allTimeRecord), findsOneWidget);

      await tester.tap(find.textContaining('90'));
      await tester.pumpAndSettle();
      expect(tapped, 'w-march');
    });

    testWidgets('a year whose every best is the all-time record adds nothing: the tiles say it', (tester) async {
      final (:l, asked: _) = await pump(tester, {
        'mostReps': {'reps': 12, 'weight': 60.0, 'at': '2026-02-01T00:00:00.000Z', 'workoutId': 'w-reps'},
      });

      expect(find.text(l.bestOfYear('2026')), findsNothing);
      expect(find.textContaining(l.allTimeRecord), findsNothing);
    });

    testWidgets('a record matched again this year is the record, not a year that fell short', (tester) async {
      final (:l, asked: _) = await pump(tester, {
        'heaviest': {'weight': 100.0, 'reps': 5, 'at': '2026-03-01T00:00:00.000Z', 'workoutId': 'w-march'},
      });

      expect(find.text(l.bestOfYear('2026')), findsNothing);
    });

    testWidgets("the year's read failing leaves the all-time records up", (tester) async {
      final (:l, asked: _) = await pump(tester, null, fails: true);

      expect(find.text(l.maxWeight.toUpperCase()), findsOneWidget);
      expect(find.text(l.bestOfYear('2026')), findsNothing);
    });

    testWidgets('an exercise not done this year shows the all-time records alone', (tester) async {
      final (:l, asked: _) = await pump(tester, null);

      expect(find.text(l.bestOfYear('2026')), findsNothing);
      expect(find.text(l.maxWeight.toUpperCase()), findsOneWidget);
    });

    for (final size in const [Size(320, 700), Size(447, 834), Size(1194, 834)]) {
      testWidgets('lays out in a ${size.width.toInt()}pt pane', (tester) async {
        await pump(
          tester,
          {
            'heaviest': {'weight': 90.0, 'reps': 5, 'at': '2026-03-01T00:00:00.000Z', 'workoutId': 'w-march'},
            'mostReps': {'reps': 12, 'weight': 60.0, 'at': '2026-02-01T00:00:00.000Z', 'workoutId': 'w-reps'},
          },
          size: size,
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}

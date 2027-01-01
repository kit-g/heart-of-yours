import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/widgets/goals/goals.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

import 'support/zones.dart';

/// The rung list — where a ladder is actually built.
///
/// Its rules are the ones a row could never express: which rung you are on,
/// when an earlier one fell, and whether this shape of goal has a ladder at all.
void main() {
  late Preferences preferences;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = Preferences();
    await preferences.init();
  });

  Goal ladder(List<GoalStage> stages, {GoalCadence? cadence, GoalMetric metric = GoalMetric.topSetWeight}) {
    return Goal(
      id: 'goal-1',
      metric: metric,
      exerciseId: metric.isWholeWorkout ? null : 'exercise-1',
      cadence: cadence,
      stages: stages,
    );
  }

  Future<void> pump(WidgetTester tester, Goal goal) {
    return tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<Preferences>.value(value: preferences),
        ],
        child: MaterialApp(
          localizationsDelegates: localizationsDelegates,
          supportedLocales: L.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: GoalLadder(goal: goal, settings: preferences, scale: (unit: null, category: null)),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('lists every rung with its target', (tester) async {
    await pump(
      tester,
      ladder([
        GoalStage(id: 's0', target: 100),
        GoalStage(id: 's1', target: 140),
      ]),
    );

    expect(find.text('100 kg'), findsOneWidget);
    expect(find.text('140 kg'), findsOneWidget);
  });

  // an achievedAt is UTC, as stored and as sent (#949): a rung that fell on
  // an evening west of Greenwich fell on that day, not the UTC one
  testWidgets(
    'states the day a rung fell on the user\'s clock (#949)',
    (tester) async {
      await pump(
        tester,
        ladder([
          GoalStage(id: 's0', target: 100, achievedAt: DateTime(2026, 12, 8, 23, 30).toUtc()),
        ]),
      );

      expect(find.textContaining('Reached Dec 8, 2026'), findsOneWidget);
      expect(find.textContaining('Dec 9'), findsNothing);
    },
    skip: !behindUtc,
  );

  testWidgets('states when a rung fell rather than when it was due', (tester) async {
    // once a target has been met its old deadline stops being the useful fact
    await pump(
      tester,
      ladder([
        GoalStage(
          id: 's0',
          target: 100,
          dueOn: DateTime(2026, 12, 25),
          achievedAt: DateTime.utc(2026, 6, 1),
        ),
      ]),
    );

    expect(find.textContaining('Reached'), findsOneWidget);
    expect(find.textContaining('Due'), findsNothing);
  });

  testWidgets('shows a deadline on a rung still ahead', (tester) async {
    await pump(tester, ladder([GoalStage(id: 's0', target: 100, dueOn: DateTime(2026, 12, 25))]));

    expect(find.textContaining('Due'), findsOneWidget);
  });

  testWidgets('says so when a rung has no deadline', (tester) async {
    await pump(tester, ladder([GoalStage(id: 's0', target: 100)]));

    expect(find.text('No deadline'), findsOneWidget);
  });

  testWidgets('offers another rung on a milestone goal', (tester) async {
    await pump(tester, ladder([GoalStage(id: 's0', target: 100)]));

    expect(find.byKey(AppKeys.addRung), findsOneWidget);
  });

  testWidgets('offers no rungs on a recurring goal, which has one standing target', (tester) async {
    // the server enforces this too: a cadence goal is allowed exactly one stage
    await pump(
      tester,
      ladder(
        [GoalStage(id: 's0', target: 4)],
        cadence: .week,
        metric: .workouts,
      ),
    );

    expect(find.byKey(AppKeys.addRung), findsNothing);
  });

  testWidgets('a lone rung cannot be swiped away, since a goal needs one', (tester) async {
    await pump(tester, ladder([GoalStage(id: 's0', target: 100)]));

    expect(find.byKey(AppKeys.ladderRung('s0')), findsOneWidget);
    expect(find.byType(Dismissible), findsNothing);
  });

  testWidgets('rungs can be swiped away once there is more than one', (tester) async {
    await pump(
      tester,
      ladder([
        GoalStage(id: 's0', target: 100),
        GoalStage(id: 's1', target: 140),
      ]),
    );

    // each uncovers its Delete on a swipe
    expect(find.byKey(const ValueKey('GoalRung.s0.delete')), findsOneWidget);
    expect(find.byKey(const ValueKey('GoalRung.s1.delete')), findsOneWidget);
  });

  group('a recurring goal has no deadline', () {
    Goal recurring() {
      return Goal(
        id: 'goal-1',
        metric: .totalVolume,
        exerciseId: 'exercise-1',
        cadence: .week,
        stages: [GoalStage(id: 's0', target: 2000)],
      );
    }

    testWidgets('says nothing about one on the rung', (tester) async {
      // its period is the deadline, and it resets rather than falling due —
      // "No deadline" advertised a thing that cannot apply to this shape
      await pump(tester, recurring());
      await tester.pumpAndSettle();

      expect(find.text('No deadline'), findsNothing);
    });

    testWidgets('still states one on a milestone rung', (tester) async {
      await pump(
        tester,
        Goal(
          id: 'goal-2',
          metric: .topSetWeight,
          exerciseId: 'exercise-1',
          stages: [GoalStage(id: 's0', target: 100)],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('No deadline'), findsOneWidget);
    });
  });

  group('the session credited with a rung', () {
    Goal achieved({String? by}) {
      return Goal(
        id: 'goal-1',
        metric: .topSetWeight,
        exerciseId: 'exercise-1',
        stages: [
          GoalStage(id: 's0', target: 100, achievedAt: DateTime.utc(2026, 8, 1), achievedBy: by),
        ],
      );
    }

    testWidgets('offers a way back to it when one is credited', (tester) async {
      await pump(tester, achieved(by: 'workout-1'));
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.open_in_new_rounded), findsOneWidget);
    });

    testWidgets('offers nothing when the rung was never attributed', (tester) async {
      // stamped before attribution shipped, or observed on the profile screen
      // where no workout is in hand
      await pump(tester, achieved());
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.open_in_new_rounded), findsNothing);
      expect(find.textContaining('Reached'), findsOneWidget);
    });
  });

  group('an achieved rung is history', () {
    Goal ladder({required bool achieved}) {
      return Goal(
        id: 'goal-1',
        metric: .topSetWeight,
        exerciseId: 'exercise-1',
        stages: [
          GoalStage(id: 's0', target: 100, achievedAt: achieved ? DateTime.utc(2026, 8, 1) : null),
          GoalStage(id: 's1', target: 120),
        ],
      );
    }

    testWidgets('cannot be reopened for editing', (tester) async {
      // its target and date are what was met and when; a new rung is the way
      // forward, not a redefined old one
      await pump(tester, ladder(achieved: true));
      await tester.pumpAndSettle();

      final rung = tester.widget<InkWell>(
        find.descendant(of: find.byKey(AppKeys.ladderRung('s0')), matching: find.byType(InkWell)).last,
      );

      expect(rung.onTap, isNull);
    });

    testWidgets('an unmet rung still opens', (tester) async {
      await pump(tester, ladder(achieved: false));
      await tester.pumpAndSettle();

      final rung = tester.widget<InkWell>(
        find.descendant(of: find.byKey(AppKeys.ladderRung('s0')), matching: find.byType(InkWell)).last,
      );

      expect(rung.onTap, isNotNull);
    });
  });
}

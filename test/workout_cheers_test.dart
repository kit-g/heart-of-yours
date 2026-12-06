import 'package:clock/clock.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

/// A coach's cheer on a workout (#580), as the person who did it sees it: a
/// mark on its card in History, naming who. Only with Your coach on and a
/// coach to cheer, and asked for recent workouts alone.
void main() {
  late MockLocalDatabase db;
  late MockApi api;

  final squat = Exercise.fromJson({'id': 'squat', 'name': 'Squat', 'category': 'Barbell', 'target': 'Legs'});
  final dayA = () {
    final workout = Workout(name: 'Day A')..start = DateTime(2026, 11, 18, 9);
    workout.add(squat);
    workout.completeAllSets();
    return workout..finish(DateTime(2026, 11, 18, 10));
  }();

  final coach = Connection(
    targetId: 'alex',
    role: .student,
    domain: .fitness,
    status: .active,
    createdAt: DateTime.utc(2026, 11, 8),
    connectionId: 'c1',
    acceptedAt: DateTime.utc(2026, 11, 8),
    name: 'Alex',
  );

  Reactions cheers(List<String> names) => Reactions(
    reactions: [
      for (final name in names)
        Reaction(
          id: 'r-$name',
          authorId: name,
          authorName: name,
          kind: 'cheer',
          targetType: .workout,
          targetId: dayA.id,
          createdAt: DateTime.utc(2026, 11, 18, 12),
        ),
    ],
    counts: {'cheer': names.length},
  );

  setUp(() {
    db = MockLocalDatabase();
    api = MockApi();
    stubStartup(db, api);
    when(db.getWorkoutHistory(any)).thenAnswer((_) async => [dayA]);
    when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [squat]));
    when(api.getHiddenWorkouts()).thenAnswer((_) async => []);
    when(api.getThreads()).thenAnswer((_) async => <Thread>[]);
  });

  Future<void> pump(WidgetTester tester, {bool coached = true, bool on = true}) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    when(api.getConnections()).thenAnswer((_) async => coached ? [coach] : <Connection>[]);
    SharedPreferences.setMockInitialValues({...pastOnboarding(), if (on) 'feature-yourCoach': 'on'});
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

  testWidgets('a workout the coach cheered says so on its card, by name', (tester) async {
    await withClock(Clock.fixed(DateTime(2026, 11, 20, 12)), () async {
      when(api.getReactions(ReactionTarget.workout, dayA.id, limit: anyNamed('limit')))
          .thenAnswer((_) async => cheers(['Alex']));

      await pump(tester);

      expect(find.byKey(AppKeys.cheered(dayA.id)), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Alex cheered this')), findsOneWidget);
      // heard once, not once from the tooltip and again from the glyph
      expect(find.bySemanticsLabel(RegExp(r'Alex cheered this[\s\S]*Alex cheered this')), findsNothing);
    });
  });

  testWidgets('several say how many, and one nobody cheered says nothing', (tester) async {
    await withClock(Clock.fixed(DateTime(2026, 11, 20, 12)), () async {
      await pump(tester);
      expect(find.byKey(AppKeys.cheered(dayA.id)), findsNothing);

      when(api.getReactions(ReactionTarget.workout, dayA.id, limit: anyNamed('limit')))
          .thenAnswer((_) async => cheers(['Alex', 'Sam']));
      // as the push for one does
      await WorkoutReactions.of(tester.element(find.byType(Navigator).first)).load(dayA.id, again: true);
      await tester.pumpTimes();

      expect(find.bySemanticsLabel(RegExp('2 cheers')), findsOneWidget);
    });
  });

  testWidgets('with Your coach off, nothing is asked', (tester) async {
    await withClock(Clock.fixed(DateTime(2026, 11, 20, 12)), () async {
      await pump(tester, on: false);
      verifyNever(api.getReactions(any, any, limit: anyNamed('limit')));
    });
  });

  testWidgets('with nobody coaching, nothing is asked', (tester) async {
    await withClock(Clock.fixed(DateTime(2026, 11, 20, 12)), () async {
      await pump(tester, coached: false);
      verifyNever(api.getReactions(any, any, limit: anyNamed('limit')));
    });
  });

  testWidgets('a workout from long ago is not asked about', (tester) async {
    await withClock(Clock.fixed(DateTime(2027, 2, 1, 12)), () async {
      await pump(tester);
      verifyNever(api.getReactions(any, any, limit: anyNamed('limit')));
    });
  });
}

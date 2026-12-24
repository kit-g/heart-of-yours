// A launch offline, on a token over an hour old (#915): Firebase can't
// refresh it, every request fails, and the app still opens on what the
// device holds. History, the templates and the workout under way come from
// the mirror, and the exercise picker has its catalog.
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart' as fb;
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_api/heart_api.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:http/testing.dart' as http_testing;
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

const _uid = 'u1';

void main() {
  testWidgets('offline with a stale token, the launch opens on the device', (tester) async {
    final db = MockLocalDatabase();
    final cdn = MockCdn();
    var asked = 0;
    final api = Api(
      gateway: 'api.heart.test',
      client: http_testing.MockClient((_) async {
        asked++;
        throw const SocketException('offline');
      }),
    )..authenticate({});
    stubStartupMirror(db);

    final bench = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
    final done = Workout(name: 'Monday')
      ..add(bench).add(ExerciseSet(bench, weight: 60, reps: 5)..isCompleted = true)
      ..finish(DateTime.timestamp());
    final going = Workout(name: 'Tuesday')..add(bench).add(ExerciseSet(bench, weight: 60, reps: 5));
    final push = Template.empty(id: 't1', order: 0)
      ..name = 'Push'
      ..add(bench);

    when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (DateTime(2026), [bench]));
    when(db.getWorkoutHistory(any)).thenAnswer((_) async => [done]);
    when(db.getActiveWorkout(any)).thenAnswer((_) async => going);
    when(db.getTemplates(any))
        .thenAnswer((invocation) async => [if (invocation.positionalArguments.single != null) push]);
    when(cdn.getExerciseLibrary(cached: anyNamed('cached'))).thenThrow(const SocketException('offline'));
    when(cdn.getSampleTemplates()).thenAnswer((_) async => <Template>[]);

    SharedPreferences.setMockInitialValues(pastOnboarding());
    await const TestAppHarness().pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: cdn,
      firebaseAuth: MockFirebaseAuth(signedIn: true, mockUser: _StaleAccount()),
      settle: false,
      startUp: true,
    );

    final context = tester.element(find.byType(MaterialApp));
    final workouts = Workouts.of(context);
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (!(workouts.historyInitialized && workouts.hasResolvedActiveWorkout && Templates.of(context).isNotEmpty) &&
        DateTime.now().isBefore(deadline)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(workouts.historyInitialized, isTrue);
    expect(workouts.lookup(done.id), isNotNull);
    expect(workouts.activeWorkout?.id, going.id);
    expect(Templates.of(context).map((each) => each.id), contains('t1'));
    expect(Exercises.of(context).isInitialized, isTrue);
    // and nothing was sent with no token to send it under
    expect(asked, 0);
  });
}

/// An account whose token is over an hour old, on a device with no network:
/// Firebase can't refresh it.
// The upstream mock is mutable despite Firebase User's immutable annotation.
// ignore: must_be_immutable
class _StaleAccount extends MockUser {
  new() : super(uid: _uid, email: 'muffin@heart.test');

  @override
  String? get photoURL => null;

  @override
  Future<String> getIdToken([bool forceRefresh = false]) async {
    throw fb.FirebaseAuthException(code: 'network-request-failed');
  }
}

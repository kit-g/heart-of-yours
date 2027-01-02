// The gallery as the app opens it (#966): the route dates a progress photo by
// its workout's start, as the device holds the workout, never by the moment
// in the workout's id, which is when it was made.
import 'dart:async';
import 'dart:typed_data';

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/navigation/router/router.dart';
import 'package:heart/presentation/routes/workout/workout.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

void main() {
  late MockLocalDatabase db;
  late MockApi api;
  late MockCdn cdn;

  setUp(() {
    db = MockLocalDatabase();
    api = MockApi();
    cdn = MockCdn();
    stubStartup(db, api);
  });

  testWidgets("a moved workout's photo is dated by the workout's start", (tester) async {
    // made on Oct 1, then moved to Nov 20
    final made = DateTime.utc(2026, 10, 1, 12);
    final started = DateTime.utc(2026, 11, 20, 12);
    final workout = Workout.fromJson({
      'id': uuidV7(at: made),
      'name': 'Push',
      'start': started.toIso8601String(),
      'end': started.add(const Duration(hours: 1)).toIso8601String(),
    });
    when(db.getWorkoutHistory(any)).thenAnswer((_) async => [workout]);
    final router = HeartRouter();
    await const TestAppHarness().pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: cdn,
      router: router,
      firebaseAuth: MockFirebaseAuth(signedIn: false),
      settle: false,
    );
    await tester.pumpTimes();
    final context = tester.element(find.byType(MaterialApp));
    final workouts = Workouts.of(context);
    await tester.runAsync(workouts.initHistory);
    expect(workouts.lookup(workout.id)?.start, started, reason: 'held, as the gallery finds it');

    final photo = WorkoutImage.local('https://cdn.test/workouts/${workout.id}/1.png', workout.id, Uint8List(1));
    unawaited(router.config.push('/gallery', extra: ([photo], 0, workout.id)));
    await tester.pumpTimes();

    final l = L.of(tester.element(find.byType(GalleryPage)));
    expect(find.text(l.fullDate(started)), findsOneWidget);
    expect(find.text(l.fullDate(made)), findsNothing);
  });
}

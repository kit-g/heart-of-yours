// A launch offline, on a token over an hour old (#915): Firebase can't
// refresh it, every request fails, and the app still opens on what the
// device holds. History, the templates and the workout under way come from
// the mirror, and the exercise picker has its catalog.
import 'dart:async';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart' as fb;
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_api/heart_api.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:http/http.dart' as http;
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
    var online = false;
    final sent = <String>[];
    final api = Api(
      gateway: 'api.heart.test',
      client: http_testing.MockClient((request) async {
        if (!online) throw const SocketException('offline');
        sent.add('${request.method} ${request.url.path} ${request.headers['Authorization']}');
        return http.Response('{}', 200, headers: const {'content-type': 'application/json'}, request: request);
      }),
    )..authenticate({});
    final account = _StaleAccount();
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
      firebaseAuth: MockFirebaseAuth(signedIn: true, mockUser: account),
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

    // the network comes back, and with it the token: coming back to the app
    // asks for it, and what start-up would have read goes out under it
    online = true;
    account.online = true;
    unawaited(Auth.of(context).registerAgain());
    final pulled = DateTime.now().add(const Duration(seconds: 20));
    while (!sent.any((each) => each.contains('/workouts')) && DateTime.now().isBefore(pulled)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(sent, contains('PUT /v1/accounts Bearer fresh'));
    expect(sent.where((each) => each.contains('/workouts')), isNotEmpty);
    expect(sent, everyElement(endsWith('Bearer fresh')), reason: 'nothing went out without the token');
  });

  testWidgets("#937w2-3 the token's coming back reads Body's entries again, and sends what waits", (tester) async {
    final db = MockLocalDatabase();
    final cdn = MockCdn();
    var online = false;
    final sent = <String>[];
    final api = Api(
      gateway: 'api.heart.test',
      client: http_testing.MockClient((request) async {
        if (!online) throw const SocketException('offline');
        sent.add('${request.method} ${request.url.path}');
        final body = switch (request.url.path) {
          final String path when path.contains('sealed-entries') => '{"entries": [], "deleted": [], "hasMore": false}',
          _ => '{}',
        };
        return http.Response(body, 200, headers: const {'content-type': 'application/json'}, request: request);
      }),
    )..authenticate({});
    final account = _StaleAccount();
    stubStartupMirror(db);
    when(cdn.getExerciseLibrary(cached: anyNamed('cached'))).thenThrow(const SocketException('offline'));
    when(cdn.getSampleTemplates()).thenAnswer((_) async => <Template>[]);

    SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-body': 'on'});
    await const TestAppHarness().pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: cdn,
      firebaseAuth: MockFirebaseAuth(signedIn: true, mockUser: account),
      keyVault: MemoryKeyVault(),
      settle: false,
      startUp: true,
    );
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    online = true;
    account.online = true;
    final context = tester.element(find.byType(MaterialApp));
    unawaited(Auth.of(context).registerAgain());
    final pulled = DateTime.now().add(const Duration(seconds: 20));
    while (!sent.any((each) => each.contains('sealed-entries')) && DateTime.now().isBefore(pulled)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(sent.where((each) => each.contains('sealed-entries')), isNotEmpty);
  });

  testWidgets("#939w6-8 the token's coming back reads a coached client's check-ins again", (tester) async {
    final db = MockLocalDatabase();
    final cdn = MockCdn();
    var online = false;
    final sent = <String>[];
    final api = Api(
      gateway: 'api.heart.test',
      client: http_testing.MockClient((request) async {
        if (!online) throw const SocketException('offline');
        sent.add('${request.method} ${request.url.path}');
        final body = switch (request.url.path) {
          final String path when path.contains('sealed-entries') => '{"entries": [], "deleted": [], "hasMore": false}',
          final String path when path.contains('check-in-schedules') => '{"schedules": []}',
          _ => '{}',
        };
        return http.Response(body, 200, headers: const {'content-type': 'application/json'}, request: request);
      }),
    )..authenticate({});
    final account = _StaleAccount();
    stubStartupMirror(db);
    when(cdn.getExerciseLibrary(cached: anyNamed('cached'))).thenThrow(const SocketException('offline'));
    when(cdn.getSampleTemplates()).thenAnswer((_) async => <Template>[]);

    SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-body': 'on', 'feature-yourCoach': 'on'});
    await const TestAppHarness().pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: cdn,
      firebaseAuth: MockFirebaseAuth(signedIn: true, mockUser: account),
      keyVault: MemoryKeyVault(),
      settle: false,
      startUp: true,
    );
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    online = true;
    account.online = true;
    final context = tester.element(find.byType(MaterialApp));
    unawaited(Auth.of(context).registerAgain());
    final pulled = DateTime.now().add(const Duration(seconds: 20));
    while (!sent.any((each) => each.contains('check-in-schedules')) && DateTime.now().isBefore(pulled)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(sent.where((each) => each.contains('check-in-schedules')), isNotEmpty);
  });
}

/// An account whose token is over an hour old, on a device with no network:
/// Firebase can't refresh it.
// The upstream mock is mutable despite Firebase User's immutable annotation.
// ignore: must_be_immutable
class _StaleAccount extends MockUser {
  bool online = false;

  new() : super(uid: _uid, email: 'muffin@heart.test');

  @override
  String? get photoURL => null;

  @override
  Future<String> getIdToken([bool forceRefresh = false]) async {
    if (online) return 'fresh';
    throw fb.FirebaseAuthException(code: 'network-request-failed');
  }
}

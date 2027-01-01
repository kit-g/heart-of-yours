// A launch that couldn't read which of its own exercises it owes (#917):
// coming back to the app reads them again, owed edits or not, and an
// exercise made offline goes up.

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_api/heart_api.dart';
import 'package:heart_db/heart_db.dart';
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
  testWidgets("a return reads the marks the launch couldn't, and what was made offline goes up", (tester) async {
    final db = MockLocalDatabase();
    final cdn = MockCdn();
    final sent = <String>[];
    final api = Api(
      gateway: 'api.heart.test',
      client: http_testing.MockClient((request) async {
        sent.add('${request.method} ${request.url.path}');
        // a create answers with what it was sent, made
        if (request.method == 'POST' && request.url.path == '/v1/exercises') {
          return http.Response(
            request.body,
            201,
            headers: const {'content-type': 'application/json'},
            request: request,
          );
        }
        return http.Response('{}', 200, headers: const {'content-type': 'application/json'}, request: request);
      }),
    )..authenticate({});
    stubStartupMirror(db);

    final bench = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
    final mine = Exercise(name: 'Cable Fly', category: .machine, target: .chest).copyWith(isMine: true);
    when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (DateTime(2026), [bench, mine]));
    // the launch's read of the marks fails; every read after it has them
    var reads = 0;
    when(db.getPendingExerciseEdits(any)).thenAnswer((_) async {
      if (reads++ == 0) throw StateError('locked');
      return {mine.id: OwedExercise.created};
    });
    when(cdn.getExerciseLibrary(cached: anyNamed('cached'))).thenThrow(StateError('no library in this test'));
    when(cdn.getSampleTemplates()).thenAnswer((_) async => <Template>[]);

    SharedPreferences.setMockInitialValues(pastOnboarding());
    await const TestAppHarness().pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: cdn,
      firebaseAuth: MockFirebaseAuth(signedIn: true, mockUser: _Account()),
      settle: false,
      startUp: true,
    );

    Future<void> until(bool Function() done) async {
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (!done() && DateTime.now().isBefore(deadline)) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    final exercises = Exercises.of(tester.element(find.byType(MaterialApp)));
    await until(() => exercises.isInitialized && reads > 0);
    // the launch settled with the marks unread: nothing of its own went up
    // and its start-up passes are done with
    for (final _ in Iterable<void>.generate(20)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(reads, 1);
    expect(sent, isNot(contains('POST /v1/exercises')));

    // away, and back
    for (final AppLifecycleState state in [.inactive, .hidden, .paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
    for (final AppLifecycleState state in [.hidden, .inactive, .resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await until(() => sent.contains('POST /v1/exercises'));

    expect(reads, greaterThan(1), reason: 'the marks are read again');
    // and the app tells of a refused workout, so one is kept refused
    expect(Workouts.of(tester.element(find.byType(MaterialApp))).hearsRefusals, isTrue);
    expect(sent, contains('POST /v1/exercises'));
  });
}

/// An account with no photo: nothing for the image cache to fetch.
// The upstream mock is mutable despite Firebase User's immutable annotation.
// ignore: must_be_immutable
class _Account extends MockUser {
  new() : super(uid: _uid, email: 'muffin@heart.test');

  @override
  String? get photoURL => null;

  @override
  Future<String> getIdToken([bool forceRefresh = false]) async => 'token';
}

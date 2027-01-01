// A coach's cold launch whose token comes late (#952): Firebase's answer takes
// longer than Auth waits, so start-up goes ahead without it, and every
// coaching page opens before the server can be asked. The token then arrives
// as it does on a device: Auth takes it ([Auth]'s owed token), hands it to the
// client, and the app's opening reads begin and settle. Each page then reads
// the whole of what it shows.
import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_api/heart_api.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

const _uid = 'muffin';

void main() {
  final sam = ClientSummary(connectionId: 'c-sam', studentId: 'sam', name: 'Sam', status: 'active');

  /// What the server answers, by route; anything else is an empty `200`.
  late Map<String, Object> answers;

  /// The routes asked for, once the token was on them.
  late List<String> asked;

  late _LateAccount account;

  setUp(() {
    answers = {
      'v1/coach/clients': {'clients': <Object>[]},
      'v1/coach/clients?former': {'clients': <Object>[]},
      'v1/invitations': {'invitations': <Object>[]},
      'v1/coach/feed': {'items': <Object>[]},
      'v1/library-programs': {'programs': <Object>[]},
    };
    asked = [];
    account = _LateAccount();
  });

  /// Pumps frames on real time: start-up runs in the root zone, which only
  /// real time moves, until [done] or [limit].
  Future<void> run(WidgetTester tester, {bool Function()? done, Duration limit = const Duration(seconds: 3)}) async {
    final until = DateTime.now().add(limit);
    while (!(done?.call() ?? false) && DateTime.now().isBefore(until)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Launches the coach, past the wait for a token that doesn't come, with
  /// the roster last read kept on the device as [held].
  Future<void> launch(WidgetTester tester, {List<ClientSummary> held = const []}) async {
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = MockLocalDatabase();
    stubStartupMirror(db);
    when(
      db.getSnapshot(_uid, 'roster'),
    ).thenAnswer((_) async => held.isEmpty ? null : jsonEncode([for (final each in held) each.toMap()]));
    final cdn = MockCdn();
    when(cdn.getExerciseLibrary(cached: anyNamed('cached'))).thenThrow(const SocketException('offline'));
    when(cdn.getSampleTemplates()).thenAnswer((_) async => <Template>[]);
    final api = Api(
      gateway: 'api.heart.test',
      client: http_testing.MockClient((request) async {
        final path = request.url.path.substring(1);
        final key = switch (request.url.queryParameters['former']) {
          'true' => '$path?former',
          _ => path,
        };
        if (request.headers['Authorization'] == 'Bearer fresh') asked.add(key);
        final body = jsonEncode(answers[key] ?? const {});
        return http.Response(body, 200, headers: const {'content-type': 'application/json'}, request: request);
      }),
    )..authenticate({});
    SharedPreferences.setMockInitialValues({
      ...pastOnboarding(),
      'feature-coachPeople': 'on',
      'coachingSpace': true,
      // the server's word on coaching, as it last said (#918)
      'mayCoach-$_uid': true,
    });
    await const TestAppHarness().pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: cdn,
      firebaseAuth: MockFirebaseAuth(signedIn: true, mockUser: account),
      settle: false,
      startUp: true,
    );
    // past Auth's wait for the token: start-up goes ahead without it
    await run(tester);
    expect(asked, isEmpty, reason: 'nothing can go out without the token');
  }

  /// The token is in, and what waits on it reads.
  Future<void> tokenIn(WidgetTester tester, {required bool Function() done}) async {
    account.token.complete('fresh');
    await run(tester, done: done, limit: const Duration(seconds: 20));
  }

  testWidgets('Clients, with only an invitation waiting, shows it once the token is in', (tester) async {
    answers['v1/invitations'] = {
      'invitations': [
        Invitation(
          id: 'i1',
          name: 'Biscuit',
          status: 'pending',
          role: 'COACH',
          domain: 'fitness',
          expiresAt: DateTime.utc(2027, 1, 8),
          createdAt: DateTime.utc(2027, 1, 1),
        ).toMap(),
      ],
    };
    await launch(tester);

    final invitation = find.byKey(AppKeys.coachingInvitation('i1'));
    await tokenIn(tester, done: () => invitation.evaluate().isNotEmpty);
    expect(invitation, findsOneWidget);
    expect(find.text('No clients yet'), findsNothing);
  });

  testWidgets('Clients, with only former clients, leads to them once the token is in', (tester) async {
    answers['v1/coach/clients?former'] = {
      'clients': [ClientSummary(connectionId: 'c-old', studentId: 'old', name: 'Pepper', status: 'ended').toMap()],
    };
    await launch(tester);

    final former = find.byKey(AppKeys.coachingFormerClients);
    await tokenIn(tester, done: () => former.evaluate().isNotEmpty);
    expect(former, findsOneWidget);
  });

  testWidgets('Activity, opened before the token is in, shows what they did once it is', (tester) async {
    answers['v1/coach/clients'] = {
      'clients': [sam.toMap()],
    };
    answers['v1/coach/feed'] = {
      'items': [
        CoachFeedItem(
          kind: 'workout',
          id: 'w1',
          studentId: 'sam',
          name: 'Sam',
          at: DateTime.utc(2026, 12, 30, 18),
          title: 'Day B',
        ).toMap(),
      ],
    };
    await launch(tester, held: [sam]);
    await tester.tap(find.byKey(AppKeys.coachingActivityView));
    await run(tester);

    final done = find.text('Sam finished Day B');
    await tokenIn(tester, done: () => done.evaluate().isNotEmpty);
    expect(done, findsOneWidget);
  });

  testWidgets("a client's page, opened before the token is in, reads their record once it is", (tester) async {
    answers['v1/coach/clients'] = {
      'clients': [sam.toMap()],
    };
    final start = DateTime.utc(2026, 12, 30, 18);
    answers['v1/accounts/sam/record'] = {
      'workouts': {
        'workouts': [
          {
            'id': 'w1',
            'name': 'Day A',
            'start': start.toIso8601String(),
            'end': start.add(const Duration(hours: 1)).toIso8601String(),
            'exercises': <Object>[],
          },
        ],
      },
      'programs': {'programs': <Object>[]},
      'skips': {'skips': <Object>[]},
    };
    await launch(tester, held: [sam]);
    await tester.tap(find.byKey(AppKeys.coachingClient('c-sam')));
    await run(tester);

    final workout = find.byKey(AppKeys.coachingClientWorkout('w1'));
    await tokenIn(tester, done: () => workout.evaluate().isNotEmpty);
    expect(workout, findsOneWidget);
    expect(asked, contains('v1/accounts/sam/record'));
  });

  testWidgets('Programs, opened before the token is in, shows the library once it is', (tester) async {
    answers['v1/library-programs'] = {
      'programs': [
        CoachProgram(
          id: '01a1b7d4-bc29-70bb-866b-6549c07024bf',
          name: 'Library block',
          version: 1,
          body: const {'name': 'Library block', 'perWeek': 2, 'weeks': 4, 'sessions': <Object>[]},
          updatedAt: DateTime.utc(2026, 12, 10, 12),
        ).toMap(),
      ],
    };
    await launch(tester);
    await tester.tap(find.byKey(AppKeys.coachingProgramsStack));
    await run(tester);

    final program = find.byKey(AppKeys.coachingLibraryProgram('01a1b7d4-bc29-70bb-866b-6549c07024bf'));
    await tokenIn(tester, done: () => program.evaluate().isNotEmpty);
    expect(program, findsOneWidget);
  });
}

/// An account whose token Firebase takes longer to bring than Auth waits:
/// [token] brings it.
// The upstream mock is mutable despite Firebase User's immutable annotation.
// ignore: must_be_immutable
class _LateAccount extends MockUser {
  final token = Completer<String>();

  new() : super(uid: _uid, email: 'muffin@heart.test');

  @override
  String? get photoURL => null;

  @override
  Future<String> getIdToken([bool forceRefresh = false]) => token.future;
}

import 'dart:convert';

import 'package:heart_api/src/api.dart';
import 'package:heart_models/heart_models.dart';
import 'package:mockito/mockito.dart';
import 'package:test/test.dart';

import 'support/http.dart';

/// A coach's roster and feed (#559), against what the server answered in
/// heart-api's own run of these routes.
void main() {
  late MockClient client;
  late Api api;

  setUp(() {
    client = MockClient();
    api = Api(gateway: 'api.example.com', client: client);
  });

  const connectionId = '01a1b7d4-bd0d-7eec-a569-2bc08ea3787f';
  final sam = <String, dynamic>{
    'connectionId': connectionId,
    'studentId': 'StudentSamUid551191',
    'name': 'sam_551191',
    'status': 'active',
    'acceptedAt': '2026-11-07T21:05:34.981347Z',
    'programId': '01a1b7d4-bd28-7e4b-9307-80fbe12ecd6c',
    'programName': 'Strength block v2',
    'programWeek': 1,
    'programWeeks': 6,
    'recent': ['2026-11-07T20:15:36.267487Z', '2026-11-07T19:05:36.219752Z'],
    'lastTrainedAt': '2026-11-07T20:15:36.267487Z',
    'reasons': ['lighter', 'note'],
  };

  group('the roster', () {
    test('the first page asks nothing more, and reads every row with its reasons', () async {
      respond(
        client: client,
        method: 'GET',
        path: Router.coachClients,
        statusCode: 200,
        body: {
          'clients': [sam],
          'cursor': 'c1',
        },
      );

      final (:items, :cursor) = await api.getClients();

      expect(cursor, 'c1');
      final [client_] = items;
      expect(client_.name, 'sam_551191');
      expect(client_.programWeek, 1);
      expect(client_.recent, hasLength(2));
      expect(client_.reasons, ['lighter', 'note']);
    });

    test('a reason, the former ones and a cursor all go on the query', () async {
      respond(
        client: client,
        method: 'GET',
        path: Router.coachClients,
        query: {'reason': 'note', 'former': 'true', 'cursor': 'c1'},
        statusCode: 200,
        body: {'clients': []},
      );

      final (:items, :cursor) = await api.getClients(reason: 'note', former: true, cursor: 'c1');

      expect(items, isEmpty);
      expect(cursor, isNull);
    });

    test('a row this build cannot read costs that row, not the page', () async {
      respond(
        client: client,
        method: 'GET',
        path: Router.coachClients,
        statusCode: 200,
        body: {
          'clients': [
            sam,
            {'connectionId': 'x', 'studentId': 'y', 'status': 'active', 'recent': 'not a list'},
          ],
        },
      );

      final (:items, cursor: _) = await api.getClients();

      expect(items.map((each) => each.connectionId), [connectionId]);
    });

    test('a bad cursor is a refusal, thrown whole', () async {
      respond(
        client: client,
        method: 'GET',
        path: Router.coachClients,
        query: {'cursor': 'zzz'},
        statusCode: 400,
        body: {'error': 'bad request', 'code': 'invalid_cursor'},
      );

      expect(() => api.getClients(cursor: 'zzz'), throwsA(refused('invalid_cursor')));
    });
  });

  group('marking a client looked at', () {
    test('now sends nothing, a time sends it in UTC', () async {
      final path = Router.coachClientReviewed(connectionId);
      respond(client: client, method: 'PUT', path: path, statusCode: 204, body: {});

      await api.markReviewed(connectionId);
      await api.markReviewed(connectionId, at: DateTime.utc(2026, 11, 7, 21));

      final sent = verify(
        client.put(Uri.https('api.example.com', path), headers: anyNamed('headers'), body: captureAnyNamed('body')),
      ).captured;
      expect(
        [for (final each in sent) jsonDecode(each as String)],
        [
          <String, dynamic>{},
          {'at': '2026-11-07T21:00:00.000Z'},
        ],
      );
    });

    test("someone else's connection is a 404, thrown whole", () async {
      final path = Router.coachClientReviewed('nobody');
      respond(client: client, method: 'PUT', path: path, statusCode: 404, body: {'code': 'not_found'});

      expect(() => api.markReviewed('nobody'), throwsA(refused('not_found')));
    });
  });

  test('the feed reads a skip without a title and a workout with one, and pages', () async {
    respond(
      client: client,
      method: 'GET',
      path: Router.coachFeed,
      query: {'cursor': 'c1'},
      statusCode: 200,
      body: {
        'items': [
          {
            'kind': 'skip',
            'id': '01a1b7d4-c1ed-7e23-9f63-5ed786b834fc',
            'studentId': 'StudentSamUid551191',
            'name': 'sam_551191',
            'at': '2026-11-07T21:05:36.237217Z',
          },
          {
            'kind': 'workout',
            'id': '01a1b7d4-c20b-758e-a558-3ff0360bd95b',
            'studentId': 'StudentSamUid551191',
            'name': 'sam_551191',
            'at': '2026-11-07T21:00:36.267495Z',
            'title': 'Day B, in the gym with Dana',
          },
        ],
        'cursor': 'c2',
      },
    );

    final (:items, :cursor) = await api.getCoachFeed(cursor: 'c1');

    expect(items.map((each) => (each.kind, each.title)), [('skip', null), ('workout', 'Day B, in the gym with Dana')]);
    expect(cursor, 'c2');
  });

  group("a client's own record", () {
    const studentId = 'StudentSamUid551191';
    const workoutId = '01a1b7d4-c1db-7eba-8005-c926c367acf8';

    test('their workouts page by cursor, with their notes', () async {
      respond(
        client: client,
        method: 'GET',
        path: Router.clientWorkouts(studentId),
        query: {'cursor': 'w1'},
        statusCode: 200,
        body: {
          'workouts': [
            {
              'id': workoutId,
              'name': 'Day A',
              'start': '2026-11-07T19:05:36.219752Z',
              'end': '2026-11-07T20:05:36.219838Z',
              'note': 'Last set was a grind',
              'pauses': [],
              'programId': '01a1b7d4-bd28-7e4b-9307-80fbe12ecd6c',
              'exercises': [],
              'images': [],
            },
          ],
          'cursor': 'w2',
        },
      );

      final (:items, :cursor) = await api.getClientWorkouts(studentId, cursor: 'w1');

      expect(items.single.note, 'Last set was a grind');
      expect(cursor, 'w2');
    });

    test('their skips say when, never why', () async {
      respond(
        client: client,
        method: 'GET',
        path: Router.clientSkips(studentId),
        statusCode: 200,
        body: {
          'skips': [
            {'id': 's1', 'at': '2026-11-07T21:05:36.237217Z', 'programId': 'p1'},
          ],
        },
      );

      final [skip] = await api.getClientSkips(studentId);

      expect(skip.programId, 'p1');
      expect(skip.reason, isNull);
    });

    test('their record is the three reads in one: workouts with a cursor, programs, skips (heart-api#499)', () async {
      respond(
        client: client,
        method: 'GET',
        path: Router.clientRecord(studentId),
        statusCode: 200,
        body: {
          'workouts': {
            'workouts': [
              {
                'id': workoutId,
                'name': 'Pull',
                'start': '2026-11-26T18:00:00.000Z',
                'end': '2026-11-26T19:00:00.000Z',
                'note': null,
                'pauses': [],
                'exercises': [],
                'images': [],
              },
            ],
            'cursor': workoutId,
          },
          'programs': {
            'programs': [
              {
                'id': '01a224ec-0c40-7051-893d-390ea53199e1',
                'name': 'Strength block',
                'weeks': 8,
                'rules': {},
                'archived': false,
                'sessions': [],
                'createdAt': '2026-11-29T01:29:39.135730Z',
                'coachId': 'CoachDanaUid778910',
                'revision': 0,
                'sessionRevisions': {},
              },
            ],
          },
          'skips': {
            'skips': [
              {'id': '01a224ec-0c4d-7fbe-9c71-d5d29dc16b75', 'at': '2026-11-25T18:00:00.000Z'},
            ],
          },
        },
      );

      final record = await api.getClientRecord(studentId);

      expect(record.workouts.items.single.name, 'Pull');
      expect(record.workouts.cursor, workoutId);
      expect(record.programs.single.name, 'Strength block');
      expect(record.skips.single.at, DateTime.utc(2026, 11, 25, 18));
      verify(client.get(any, headers: anyNamed('headers'))).called(1);
    });

    test('a record missing a part is unreadable, never half a record', () async {
      respond(
        client: client,
        method: 'GET',
        path: Router.clientRecord(studentId),
        statusCode: 200,
        body: {
          'workouts': {'workouts': []},
          'programs': {'programs': []},
        },
      );

      await expectLater(api.getClientRecord(studentId), throwsA(isA<UnreadableAnswer>()));
    });

    test("a workout's plan, and none for a workout without one", () async {
      respond(
        client: client,
        method: 'GET',
        path: Router.clientWorkoutPlan(studentId, workoutId),
        statusCode: 200,
        body: {
          'plan': {
            'exercises': [
              {
                'sets': [
                  {'setId': 's1', 'weight': 110},
                ],
              },
            ],
          },
        },
      );
      expect((await api.getClientWorkoutPlan(studentId, workoutId))?.plan['exercises'], hasLength(1));

      respond(
        client: client,
        method: 'GET',
        path: Router.clientWorkoutPlan(studentId, 'w-none'),
        statusCode: 404,
        body: {'error': 'not found', 'code': 'not_found', 'message': 'Plan #w-none not found'},
      );
      expect(await api.getClientWorkoutPlan(studentId, 'w-none'), isNull);
    });

    test('an ended connection is refused whole', () async {
      respond(
        client: client,
        method: 'GET',
        path: Router.clientWorkouts(studentId),
        statusCode: 403,
        body: {
          'error': 'forbidden',
          'code': 'forbidden',
          'reason': 'You do not have permission to view these workouts.',
        },
      );

      expect(api.getClientWorkouts(studentId), throwsA(refused('forbidden')));
    });
  });

  group('logging for a client (#560)', () {
    test("a workout goes up in the client's name, in the workout shape, and comes back marked", () async {
      final workout = Workout(name: 'Day B, in the gym')
        ..start = DateTime.utc(2026, 11, 7, 20)
        ..end = DateTime.utc(2026, 11, 7, 21);
      respond(
        client: client,
        method: 'POST',
        path: Router.clientWorkouts('sam'),
        statusCode: 201,
        body: {
          ...workout.toMap(),
          'loggedBy': 'dana',
          'loggedByName': 'Dana',
        },
      );

      final logged = await api.logClientWorkout('sam', workout);

      expect(logged.id, workout.id);
      expect(logged.loggedBy, 'dana');
      final sent = verify(
        client.post(
          Uri.https('api.example.com', Router.clientWorkouts('sam')),
          headers: anyNamed('headers'),
          body: captureAnyNamed('body'),
        ),
      ).captured.single;
      expect(jsonDecode(sent as String), containsPair('id', workout.id));
    });

    test('a client no longer coached is refused whole', () async {
      respond(
        client: client,
        method: 'POST',
        path: Router.clientWorkouts('sam'),
        statusCode: 403,
        body: {'error': 'forbidden', 'code': 'forbidden', 'reason': 'You can only log for a client you are coaching.'},
      );

      expect(api.logClientWorkout('sam', Workout()), throwsA(refused('forbidden')));
    });

    test("the plan of what was logged goes under the client's workout, in the plan shape (heart-api#439)", () async {
      respond(client: client, method: 'PUT', path: Router.clientWorkoutPlan('sam', 'w1'), statusCode: 204, body: {});
      const plan = WorkoutPlan({
        'exercises': [
          {
            'sets': [
              {'setId': 's1', 'weight': 62.5},
            ],
          },
        ],
      });

      await api.saveClientWorkoutPlan('sam', 'w1', plan);

      final sent = verify(
        client.put(
          Uri.https('api.example.com', Router.clientWorkoutPlan('sam', 'w1')),
          headers: anyNamed('headers'),
          body: captureAnyNamed('body'),
        ),
      ).captured.single;
      expect(jsonDecode(sent as String), {'plan': plan.plan});
    });

    test('a plan refused is thrown whole', () async {
      respond(
        client: client,
        method: 'PUT',
        path: Router.clientWorkoutPlan('sam', 'w1'),
        statusCode: 400,
        body: {'error': 'bad request', 'code': 'invalid_plan'},
      );

      expect(
        api.saveClientWorkoutPlan('sam', 'w1', const WorkoutPlan({'exercises': <Object>[]})),
        throwsA(refused('invalid_plan')),
      );
    });
  });

  group("a client's copy (#558)", () {
    test('a session write carries where it started, and a conflict is thrown whole with the revision', () async {
      respond(
        client: client,
        method: 'PUT',
        path: Router.clientSession('sam', 'p1', 's1'),
        statusCode: 409,
        body: {'error': 'conflict', 'code': 'program_changed', 'revision': 2},
      );

      expect(
        api.editClientSession('sam', 'p1', Template.empty(id: 's1', order: 0), baseRevision: 1, changeId: 'ch'),
        throwsA(refused('program_changed', {'revision': 2})),
      );
    });

    test("a copy's own fields go whole, its rules and days among them: the server replaces them all (#765)", () async {
      final program = Program(
        id: 'p1',
        name: 'Strength block',
        perWeek: 3,
        days: const {1, 3},
        rules: const {
          'bench': EffortThenWeight(step: 2.5, rir: [2, 1]),
        },
      );
      respond(
        client: client,
        method: 'PUT',
        path: Router.clientProgram('sam', 'p1'),
        statusCode: 200,
        body: program.toMap(),
      );

      await api.editClientProgram('sam', program, baseRevision: 3, changeId: 'ch');

      final body = verify(client.put(any, headers: anyNamed('headers'), body: captureAnyNamed('body'))).captured.single;
      final sent = jsonDecode(body as String) as Map<String, dynamic>;
      expect(sent['rules'], {
        'bench': {
          'kind': 'effortThenWeight',
          'step': 2.5,
          'rir': [2, 1],
        },
      });
      expect(sent['days'], [1, 3]);
      expect((sent['baseRevision'], sent['changeId']), (3, 'ch'));
    });

    test('bringing copies up to date answers per connection', () async {
      respond(
        client: client,
        method: 'POST',
        path: Router.libraryUpdate('lib1'),
        statusCode: 200,
        body: {
          'deliveries': [
            {'connectionId': 'c1', 'delivered': true, 'programId': 'p1'},
            {'connectionId': 'c2', 'delivered': false, 'reason': 'not_sent'},
          ],
        },
      );

      final deliveries = await api.updateLibraryCopies('lib1', ['c1', 'c2']);

      expect(deliveries.map((each) => (each.delivered, each.reason)), [(true, null), (false, 'not_sent')]);
    });
  });
}

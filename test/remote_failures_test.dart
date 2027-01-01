import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart/core/utils/remote_failures.dart';
import 'package:heart_api/heart_api.dart'
    show Api, ExerciseNameTaken, ImportRejected, NetworkException, UnreadableAnswer;
import 'package:heart_state/heart_state.dart' show OwedAnswer, RemoteFailure;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The one reading of a failure every notifier is handed (#681).
void main() {
  NetworkException failed(int status) => NetworkException(statusCode: status, method: 'GET', path: '/v1/goals');

  test('a 404 is gone, named or not', () {
    expect(remoteFailure(failed(404)), RemoteFailure.gone);
  });

  test('a server error, a throttle or a timeout may pass', () {
    for (final status in [408, 425, 429, 500, 502, 503]) {
      expect(remoteFailure(failed(status)), RemoteFailure.transient, reason: '$status');
    }
  });

  test("a gateway's 4xx with no code, a failed reauth and an unreadable 2xx are answers", () {
    for (final status in [400, 401, 403, 413]) {
      expect(remoteFailure(failed(status)), RemoteFailure.answered, reason: '$status');
    }
    expect(
      remoteFailure(const UnreadableAnswer(statusCode: 200, method: 'GET', path: '/v1/goals')),
      RemoteFailure.answered,
    );
  });

  test('a name taken is an answer, not a wait (#616)', () {
    expect(remoteFailure(const ExerciseNameTaken()), RemoteFailure.answered);
  });

  test('no answer at all is unanswered', () {
    expect(remoteFailure(http.ClientException('Connection closed')), RemoteFailure.unanswered);
  });

  group('an owed write (#917)', () {
    /// What [Api] throws for a GET answered [status] with [body] as written.
    Future<Object> thrownFor(int status, String body) async {
      final api = Api(
        gateway: 'api.example.com',
        client: MockClient((request) async => http.Response(body, status, request: request)),
      );
      try {
        await api.getTemplates();
      } catch (error) {
        return error;
      }
      throw StateError('answered');
    }

    String coded(String code) => jsonEncode({'error': 'x', 'code': code});

    final table = <(String, int, String, OwedAnswer)>[
      ("an anonymous session's 403", 403, coded('anonymous_account'), .offline),
      ('a forced upgrade', 426, coded('upgrade_required'), .offline),
      ('a 425, too early', 425, coded('too_early'), .later),
      ('the gateway throttling', 429, coded('throttled'), .later),
      ('the gateway timing out', 504, coded('timeout'), .later),
      ('a path the gateway has no route for', 404, coded('route_not_found'), .later),
      ('any other refusal of the gateway', 403, coded('gateway_rejected'), .later),
      ("the router's verb the path doesn't serve", 405, coded('method_not_allowed'), .later),
      ('a 2xx naming no row', 200, '{}', .later),
      ('a path outside the API', 403, jsonEncode({'message': 'Forbidden'}), .later),
      ('a gateway 404 with no code', 404, jsonEncode({'message': 'Not Found'}), .later),
      ('a 2xx this build could not read: the server has it', 200, 'not json', .later),
      ('a body over the limit, as plain text', 413, 'Request Entity Too Large', .refused),
      ('a 404 naming the row', 404, coded('template_not_found'), .refused),
      ('a 403 naming the row', 403, coded('not_yours'), .refused),
      ('a 400 with no code', 400, jsonEncode({'message': 'Bad Request'}), .refused),
    ];

    for (final (shape, status, body, outcome) in table) {
      test('$shape is ${outcome.name}', () async {
        expect(remoteOwedAnswer(await thrownFor(status, body)), outcome);
      });
    }

    test("a 2xx whose body this build couldn't read is the server having it: later, never refused (#917)", () {
      expect(
        remoteOwedAnswer(const UnreadableAnswer(statusCode: 201, method: 'POST', path: '/v1/workouts')),
        OwedAnswer.later,
      );
    });

    test("the client's own names for a refusal are refusals, for every reading", () {
      for (final error in [const ExerciseNameTaken(), const ImportRejected(reason: 'empty')]) {
        expect(remoteOwedAnswer(error), OwedAnswer.refused, reason: '$error');
        expect(remoteFailure(error), RemoteFailure.answered, reason: '$error');
      }
    });

    test('what passes is read the same by both readings', () async {
      for (final status in [408, 425, 429, 500, 502, 503, 504]) {
        final error = await thrownFor(status, coded('x'));
        expect(remoteFailure(error), RemoteFailure.transient, reason: '$status');
        expect(remoteOwedAnswer(error), OwedAnswer.later, reason: '$status');
      }
    });
  });
}

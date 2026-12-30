import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_state/heart_state.dart';

import 'test_utils.dart';

/// What an answer to an owed write says (#917): one table, for every owner
/// of one — an exercise's create, a folder's, a pin, a program's row.
void main() {
  /// A failure with an HTTP status and nothing else to read: what a gateway
  /// answers, or the app's client for a reply it could not parse.
  final statuses = <Object, int>{};
  Object answered(int status) {
    final error = _Answered(status);
    statuses[error] = status;
    return error;
  }

  final access = RemoteAccess(statuses: (error) => statuses[error] ?? RemoteAccess.statusByType(error));

  final table = <(String, Object, OwedAnswer)>[
    ('no answer at all', Exception('Connection failed'), .retry),
    ('a timeout', TimeoutException('slow'), .retry),
    ('the server throttling', refusedAs({'code': 'rate_limited'}), .retry),
    ('a 500', answered(500), .retry),
    ('a 503', answered(503), .retry),
    ('a 401 a reauth could not mend', answered(401), .retry),
    ('a 2xx this build could not read', const FormatException('unreadable'), .retry),
    ('a 400 with a code', refusedAs({'code': 'invalid_category'}), .refused),
    ('a 400 without one', answered(400), .refused),
    ('a 403', refusedAs({'code': 'id_taken'}, status: 403), .refused),
    ('a 404 naming what is unknown', refusedAs({'code': 'unknown_exercise'}, status: 404), .refused),
    ('a 404 without a code', answered(404), .refused),
    ('a 409', refusedAs({'code': 'name_taken'}, status: 409), .refused),
    ('a 413', answered(413), .refused),
    ('a 422', refusedAs({'code': 'invalid'}, status: 422), .refused),
    ('a 426, this build refused (r7 #1)', answered(426), .retry),
  ];

  test('anything said to a build the server no longer serves is no word on the row (r7 #1)', () {
    final outdated = RemoteAccess(outdated: () => true);
    expect(outdated.owedAnswerOf(refusedAs({'code': 'invalid_category'})), OwedAnswer.retry);
  });

  for (final (shape, error, outcome) in table) {
    test('$shape is ${outcome.name} (r6 A)', () {
      expect(access.owedAnswerOf(error), outcome);
    });
  }
}

class _Answered implements Exception {
  final int status;

  const new(this.status);

  @override
  String toString() => 'Answered($status)';
}

import 'dart:async';
import 'dart:io' show SocketException;

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_state/heart_state.dart';

import 'test_utils.dart';

/// What an answer to an owed write says of its row (#917): one table, for
/// every owner of one: an exercise's create, a folder's, a pin, a program's
/// row, a workout.
void main() {
  final access = testAccess();

  final table = <(String, Object, OwedAnswer)>[
    // nothing reaches the server: the pass stops
    ('no answer at all', Exception('Connection failed'), .offline),
    ('a socket that closed', const SocketException('closed'), .offline),
    ('a 401 a reauth could not mend', const ServerFailed(401), .offline),
    ('a 426, this build refused', const ServerFailed(426), .offline),
    // the gateway's own answer, nothing of the row: never counted, and
    // the pass goes on
    ('a path the gateway has no route for', refusedAs({'code': 'route_not_found'}, status: 404), .later),
    ('any other refusal of the gateway', refusedAs({'code': 'gateway_rejected'}, status: 403), .later),
    ("the router's verb the path doesn't serve", refusedAs({'code': 'method_not_allowed'}, status: 405), .later),
    ('a 403 with no code: a path outside the API', const ServerFailed(403), .later),
    ('a 404 with no code: {message: Not Found}', const ServerFailed(404), .later),
    ('a 405 with no code', const ServerFailed(405), .later),
    ('a 410 with no code', const ServerFailed(410), .later),
    // the server answered, but nothing of the row: this row waits, the pass goes on
    ('the server throttling', refusedAs({'code': 'rate_limited'}, status: 429), .later),
    ('a 408', const ServerFailed(408), .later),
    ('a 425, too early', const ServerFailed(425), .later),
    ('a 500', const ServerFailed(), .later),
    ('a 503', const ServerFailed(503), .later),
    ('a 504, the gateway timed out', const ServerFailed(504), .later),
    // out of time, the request aborted: proves nothing of the network, and
    // the server may have read it (#917)
    ('a request that ran out its time', TimeoutException('slow'), .later),
    ('a 2xx this build could not read: the server has it', const ServerFailed(200), .later),
    // what fails is this build's, and would fail the same next time
    ('a reply that would not parse', const FormatException('unreadable'), .skip),
    ('a body that could not be built', TypeError(), .skip),
    ('a value the body would not take', ArgumentError('weight'), .skip),
    ('a field the answer lacked', NoSuchMethodError.withInvocation(Object(), Invocation.getter(#weight)), .skip),
    ('a state this build did not expect', StateError('no element'), .skip),
    ('a case this build does not handle', UnsupportedError('kind'), .skip),
    // the server's word on the row
    ('a 400 with a code', refusedAs({'code': 'invalid_category'}), .refused),
    ('a 400 without one', const ServerFailed(400), .refused),
    ('a 403 naming the row', refusedAs({'code': 'id_taken'}, status: 403), .refused),
    ('a 404 naming what is unknown', refusedAs({'code': 'unknown_exercise'}, status: 404), .refused),
    ('a 409', refusedAs({'code': 'name_taken'}, status: 409), .refused),
    ('a 409 without a code', const ServerFailed(409), .refused),
    ('a 413, a body over the limit', const ServerFailed(413), .refused),
    ('a 422', refusedAs({'code': 'invalid'}, status: 422), .refused),
  ];

  for (final (shape, error, outcome) in table) {
    test('$shape is ${outcome.name}', () {
      expect(access.owedAnswerOf(error), outcome);
    });
  }

  test('anything said to a build the server no longer serves is no word on the row', () {
    final outdated = testAccess(outdated: () => true);
    expect(outdated.owedAnswerOf(refusedAs({'code': 'invalid_category'})), OwedAnswer.offline);
  });

  group('a row skipped', () {
    final unreadable = TypeError();
    const kind = 'folder';

    Future<OwedAnswer> answer(RemoteAccess launch) {
      return launch.owedAnswerFor(unreadable, kind: kind, rowId: 'f1', userId: 'u1');
    }

    test('counts once a launch, and on the third is refused', () async {
      final kept = _Tries();
      final first = testAccess(tries: kept);
      expect(await answer(first), OwedAnswer.skip);
      expect(await answer(first), OwedAnswer.skip, reason: 'a launch is one try, however many passes');
      expect(kept.counts.values.single, 1);

      expect(await answer(testAccess(tries: kept)), OwedAnswer.skip);
      expect(await answer(testAccess(tries: kept)), OwedAnswer.refused);
    });

    test('answered, it starts again from nothing', () async {
      final kept = _Tries();
      await answer(testAccess(tries: kept));
      final second = testAccess(tries: kept);
      await answer(second);

      await second.answered(kind: kind, rowId: 'f1', userId: 'u1');

      expect(kept.counts, isEmpty);
      expect(await answer(testAccess(tries: kept)), OwedAnswer.skip);
    });

    test('a count the store cannot keep is skipped, and asked again next pass (#917)', () async {
      final broken = _Tries()..fails = true;
      final launch = testAccess(tries: broken);
      expect(await answer(launch), OwedAnswer.skip);
      broken.fails = false;
      expect(await answer(launch), OwedAnswer.skip);
      expect(broken.counts.values.single, 1, reason: 'not kept from the failed count');
    });

    test('a count still on its way when the row is answered is forgotten too (#917)', () async {
      final slow = _Tries()..gate = Completer<void>();
      final launch = testAccess(tries: slow);
      final counting = answer(launch);

      final answering = launch.answered(kind: kind, rowId: 'f1', userId: 'u1');
      slow.gate!.complete();
      await counting;
      await answering;

      expect(slow.counts, isEmpty);
    });

    test('anything else is what it is, uncounted', () async {
      final kept = _Tries();
      final launch = testAccess(tries: kept);
      expect(
        await launch.owedAnswerFor(const ServerFailed(), kind: kind, rowId: 'f1', userId: 'u1'),
        OwedAnswer.later,
      );
      expect(kept.counts, isEmpty);
    });
  });
}

/// The device's store of counts, outliving a launch ([RemoteAccess]).
class _Tries implements OwedTryService {
  final counts = <(String, String, String), int>{};
  bool fails = false;

  /// Holds a count open until it completes.
  Completer<void>? gate;

  @override
  Future<int> countTry(String kind, String rowId, String userId) async {
    if (fails) throw StateError('locked');
    if (gate case final held?) await held.future;
    return counts[(kind, rowId, userId)] = (counts[(kind, rowId, userId)] ?? 0) + 1;
  }

  @override
  Future<void> forgetTries(String kind, String rowId, String userId) async => counts.remove((kind, rowId, userId));

  @override
  Future<Set<String>> counted(String kind, String userId) async => {
    for (final (k, row, user) in counts.keys)
      if (k == kind && user == userId) row,
  };
}

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

/// Reactions to workouts (#580): read from the server when a screen asks,
/// and a cheer left or taken back at once, put back when the server refuses.
void main() {
  late _Server server;
  late RemoteAccess access;
  late List<Object> errors;
  late WorkoutReactions reactions;
  var clock = DateTime.utc(2026, 12, 6, 9);

  setUp(() {
    clock = DateTime.utc(2026, 12, 6, 9);
    server = _Server();
    access = RemoteAccess(hasToken: () => true)..account = true;
    errors = [];
    reactions = WorkoutReactions(
      service: server,
      remote: access,
      onError: (error, {stacktrace}) => errors.add(error),
      now: () => clock,
    );
  });

  test('a workout reads who reacted, how many of each word, and this person\'s own', () async {
    server.held['w1'] = _read(counts: {'cheer': 2, 'salute': 1}, mine: 'cheer', names: ['Whiskers', null, 'Biscuit']);

    expect(reactions.on('w1'), isNull);
    await reactions.load('w1');

    final cheer = reactions.on('w1')!;
    expect((cheer.total, cheer.fromOthers, cheer.mine), (3, 2, 'cheer'));
    expect(cheer.names, ['Whiskers', 'Biscuit']);
  });

  test('a workout read lately is not read again, until asked to or the read is old', () async {
    await reactions.load('w1');
    await reactions.load('w1');
    expect(server.calls, ['get w1']);

    await reactions.load('w1', again: true);
    expect(server.calls, ['get w1', 'get w1']);

    clock = clock.add(const Duration(minutes: 6));
    await reactions.load('w1');
    expect(server.calls, hasLength(3));
  });

  test('two asks at once make one read', () async {
    server.hold = Completer();

    final both = [reactions.load('w1'), reactions.load('w1')];
    server.hold!.complete();
    await both.wait;

    expect(server.calls, ['get w1']);
  });

  test('a failed read is reported and leaves what was read', () async {
    server.held['w1'] = _read(counts: {'cheer': 1});
    await reactions.load('w1');
    server.fails = StateError('offline');

    await reactions.load('w1', again: true);

    expect(errors, hasLength(1));
    expect(reactions.on('w1')!.total, 1);
  });

  test('nothing goes over the wire with the remote leg closed', () async {
    access.account = false;

    await reactions.load('w1');
    await expectLater(reactions.toggle('w1'), throwsStateError);

    expect(server.calls, isEmpty);
  });

  test('a cheer shows at once, and is sent with when it was left', () async {
    server.hold = Completer();

    final left = reactions.toggle('w1');
    expect(reactions.on('w1')!.mine, 'cheer');
    expect(reactions.on('w1')!.total, 1);
    server.hold!.complete();
    await left;

    expect(server.calls, ['put w1 cheer 2026-12-06T09:00:00.000Z']);
  });

  test('taking one back takes off whatever word this person left', () async {
    server.held['w1'] = _read(counts: {'salute': 1, 'cheer': 1}, mine: 'salute');
    await reactions.load('w1');

    await reactions.toggle('w1');

    expect(server.calls.last, 'delete w1');
    final cheer = reactions.on('w1')!;
    expect(cheer.mine, isNull);
    expect(cheer.counts, {'cheer': 1});
  });

  test('a refusal puts it back as it was, and is thrown for the screen to say', () async {
    server.held['w1'] = _read(counts: {'cheer': 1});
    await reactions.load('w1');
    server.fails = StateError('refused');

    await expectLater(reactions.toggle('w1'), throwsStateError);

    final cheer = reactions.on('w1')!;
    expect((cheer.mine, cheer.total), (null, 1));
  });

  test('a read that lands during a change does not undo it', () async {
    server.hold = Completer();
    final read = reactions.load('w1');
    final left = reactions.toggle('w1');
    server.hold!.complete();
    await (read, left).wait;

    expect(reactions.on('w1')!.mine, 'cheer');
  });

  test('a second tap while one is under way does nothing', () async {
    server.hold = Completer();

    final first = reactions.toggle('w1');
    final second = reactions.toggle('w1');
    server.hold!.complete();
    await (first, second).wait;

    expect(server.calls, hasLength(1));
    expect(reactions.on('w1')!.mine, 'cheer');
  });

  test('a sign-out forgets what was read, and drops a read still on its way', () async {
    await reactions.load('w1');
    server.hold = Completer();
    final late = reactions.load('w2');

    reactions.onSignOut();
    server.hold!.complete();
    await late;

    expect(reactions.on('w1'), isNull);
    expect(reactions.on('w2'), isNull);
  });
}

Reactions _read({Map<String, int> counts = const {}, String? mine, List<String?> names = const []}) {
  return Reactions(
    reactions: [
      for (final (index, name) in names.indexed)
        Reaction(
          id: 'r$index',
          authorId: 'a$index',
          authorName: name,
          kind: 'cheer',
          targetType: .workout,
          targetId: 'w1',
          createdAt: DateTime.utc(2026, 12, 6),
        ),
    ],
    counts: counts,
    mine: mine,
  );
}

/// heart-api's reaction routes, in memory.
class _Server implements RemoteReactionService {
  final calls = <String>[];
  final held = <String, Reactions>{};
  Object? fails;

  /// Holds each call until completed.
  Completer<void>? hold;

  Future<void> _answer() async {
    await hold?.future;
    if (fails case final Object failure) throw failure;
  }

  @override
  Future<Reactions> getReactions(ReactionTarget targetType, String targetId, {int? limit}) async {
    calls.add('get $targetId');
    await _answer();
    return held[targetId] ?? const Reactions(reactions: [], counts: {});
  }

  @override
  Future<Reaction> setReaction(
    ReactionTarget targetType,
    String targetId, {
    required String kind,
    DateTime? at,
  }) async {
    calls.add('put $targetId $kind ${at?.toIso8601String()}');
    await _answer();
    return Reaction(
      id: 'r',
      authorId: 'muffin',
      kind: kind,
      targetType: targetType,
      targetId: targetId,
      createdAt: at ?? DateTime.utc(2026),
    );
  }

  @override
  Future<void> removeReaction(ReactionTarget targetType, String targetId) async {
    calls.add('delete $targetId');
    await _answer();
  }
}

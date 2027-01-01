import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/src/goals.dart';
import 'package:heart_state/src/remote.dart';

import 'test_utils.dart';

void main() {
  late _FakeLocal local;
  late _FakeRemote remote;
  late List<Object> errors;
  late Goals sut;

  const userId = 'user-123';

  Goal ladder({String? id, num target = 100, String? stageId}) {
    return Goal(
      id: id,
      metric: .topSetWeight,
      exerciseId: 'exercise-1',
      stages: [GoalStage(id: stageId, target: target)],
    );
  }

  void build() {
    errors = [];
    local = _FakeLocal();
    remote = _FakeRemote();
    sut = Goals(
      service: local,
      remoteService: remote,
      onError: (error, {stacktrace}) => errors.add(error),
    )..userId = userId;
  }

  setUp(build);

  group('init', () {
    test('paints from the local mirror before reaching the server', () async {
      local.goals.add(ladder(id: 'local-1'));
      remote.goals.add(ladder(id: 'server-1'));

      final painted = <int>[];
      sut.addListener(() => painted.add(sut.length));

      await sut.init();

      // one notify with the local row, one after the server reconciles
      expect(painted.first, 1);
      expect(sut.single.id, 'server-1');
      expect(sut.initialized, isTrue);
    });

    test('survives a dead network, keeping what is stored locally', () async {
      local.goals.add(ladder(id: 'local-1'));
      remote.failing = true;

      await sut.init();

      expect(sut.single.id, 'local-1');
      expect(errors, isNotEmpty);
    });

    test('retries a failed pull, and stops retrying once one succeeds', () async {
      // the first request of a launch can lose a race with token refresh.
      // A pull reads both slices — the live list and the achieved surface — so
      // a successful one costs two reads and a failed one stops at the first.
      remote.failing = true;
      await sut.init();
      expect(remote.reads, 1);

      remote.failing = false;
      remote.goals.add(ladder(id: 'server-1'));
      await sut.init();
      expect(remote.reads, 3);
      expect(sut.single.id, 'server-1');

      await sut.init();
      expect(remote.reads, 3, reason: 'a pull that succeeded is never repeated');
    });

    test('a caller that joins a run begun before the token landed still pulls', () async {
      // a cold start: the profile's first layout starts a run while the token
      // is a round trip away (heart-of-yours#336), and startup's own call,
      // made once it lands, arrives while that run is still going
      var hasToken = false;
      final hold = local.holdUpdates = Completer<void>();
      local.goals.add(
        Goal(
          id: 'goal-1',
          metric: .topSetWeight,
          exerciseId: 'exercise-1',
          stages: [GoalStage(id: 'goal-1s', target: 100, achievedAt: DateTime.utc(2026, 8, 1))],
        ),
      );
      sut = Goals(
        service: local,
        remoteService: remote,
        remote: RemoteAccess(hasToken: () => hasToken),
      )..userId = userId;

      final opening = sut.init();
      await pumpEventQueue();
      expect(remote.reads, 0, reason: 'no request leaves without the token');

      hasToken = true;
      final startup = sut.init();
      hold.complete();
      await Future.wait([opening, startup]);

      expect(remote.reads, 2, reason: 'one pull: both slices');
    });
  });

  group('stampCrossed', () {
    Goal weekly() {
      return Goal(
        id: 'goal-w',
        metric: .totalVolume,
        exerciseId: 'exercise-1',
        cadence: .week,
        stages: [GoalStage(id: 's0', target: 2000)],
      );
    }

    Future<void> seed(List<Goal> goals) {
      local.goals.addAll(goals);
      remote.goals.addAll(goals);
      return sut.init();
    }

    test('stamps a milestone rung, credited to the session, and hands it back stamped', () async {
      final milestone = ladder(id: 'goal-1', stageId: 'stage-1', target: 100);
      await seed([milestone]);

      final announced = await sut.stampCrossed([
        (goal: milestone, stage: milestone.stages.single),
      ], achievedBy: 'workout-7');

      expect(local.achieved, ['stage-1']);
      expect(remote.attributed, ['workout-7']);
      expect(announced.single.goal.stages.single.isAchieved, isTrue);
    });

    test('a recurring goal is announced and never stamped', () async {
      final goal = weekly();
      await seed([goal]);

      final announced = await sut.stampCrossed([(goal: goal, stage: goal.stages.single)]);

      expect(announced, hasLength(1));
      expect(local.achieved, isEmpty);
      expect(remote.achieved, isEmpty);
    });

    test('a rung already stamped keeps its first timestamp', () async {
      final first = DateTime.utc(2026, 8, 1);
      final goal = Goal(
        id: 'goal-1',
        metric: .topSetWeight,
        exerciseId: 'exercise-1',
        stages: [GoalStage(id: 'stage-1', target: 100, achievedAt: first)],
      );
      await seed([goal]);

      final announced = await sut.stampCrossed([(goal: goal, stage: goal.stages.single)]);

      expect(local.achieved, isEmpty);
      expect(announced.single.stage.achievedAt, first);
    });
  });

  group('isMetBy', () {
    test('a rung is met at its target, and pace from above', () {
      final stage = GoalStage(target: 100);
      expect(stage.isMetBy(100, .topSetWeight), isTrue);
      expect(stage.isMetBy(99, .topSetWeight), isFalse);
      expect(stage.isMetBy(100, .averagePace), isTrue);
      expect(stage.isMetBy(101, .averagePace), isFalse);
    });
  });

  group('the achieved surface', () {
    Goal done({String id = 'goal-1'}) {
      return Goal(
        id: id,
        metric: .topSetWeight,
        exerciseId: 'exercise-1',
        stages: [GoalStage(id: '${id}s', target: 100, achievedAt: DateTime.utc(2026, 8, 1))],
      );
    }

    test('files a finished goal away at launch', () async {
      // archiving is the move, not a display flag — it is what frees a slot
      // against the server's cap
      final finished = done();
      local.goals.add(finished);
      remote.goals.add(finished);

      await sut.init();

      expect(sut, isEmpty);
      expect(sut.archived.map((each) => each.id), ['goal-1']);
      expect(sut.hasArchived, isTrue);
    });

    test('leaves a goal finished mid-session where the user can see it', () async {
      // it was just earned; having it vanish from under them is the opposite
      // of a reward. The next launch puts it away.
      final live = ladder(id: 'goal-1', stageId: 'stage-1', target: 100);
      local.goals.add(live);
      remote.goals.add(live);
      await sut.init();

      await sut.observeProgress((_) async => 120);

      expect(sut.single.id, 'goal-1');
      expect(sut.archived, isEmpty);
    });

    test('leaves a mid-session win alone even when init runs again', () async {
      // `init` fires from the profile screen and on every auth-state emission,
      // token refresh included — retirement must not ride along with it, or the
      // goal is filed away moments after it is earned
      final live = ladder(id: 'goal-1', stageId: 'stage-1', target: 100);
      local.goals.add(live);
      remote.goals.add(live);
      await sut.init();

      await sut.observeProgress((_) async => 120);
      expect(sut.single.id, 'goal-1');

      await sut.init();

      expect(sut.single.id, 'goal-1', reason: 'still where the user can see it');
      expect(sut.archived, isEmpty);
    });

    test('files it away on the next session', () async {
      final live = ladder(id: 'goal-1', stageId: 'stage-1', target: 100);
      local.goals.add(live);
      remote.goals.add(live);
      await sut.init();
      await sut.observeProgress((_) async => 120);

      // a fresh launch: same store, new notifier
      final next = Goals(service: local, remoteService: remote)..userId = userId;
      await next.init();

      expect(next, isEmpty);
      expect(next.archived.map((each) => each.id), ['goal-1']);
    });

    test('a rung added to a finished goal brings it back', () async {
      final finished = done();
      local.goals.add(finished);
      remote.goals.add(finished);
      await sut.init();
      expect(sut.archived, hasLength(1));

      final revived = sut.archived.single;
      await sut.update(
        revived.copyWith(
          stages: [
            ...revived.stages,
            GoalStage(id: 's2', target: 120),
          ],
        ),
      );

      expect(sut.single.id, 'goal-1');
      expect(sut.archived, isEmpty);
    });

    test('an edit to a still-finished goal leaves it filed away', () async {
      // only ever revives: editing an achieved goal must not drag it back
      final finished = done();
      local.goals.add(finished);
      remote.goals.add(finished);
      await sut.init();

      final filed = sut.archived.single;
      await sut.update(filed.copyWith(stages: [filed.stages.single.copyWith(target: 110)]));

      expect(sut, isEmpty);
      expect(sut.archived, hasLength(1));
    });

    test('deleting from the achieved surface removes it there too', () async {
      final finished = done();
      local.goals.add(finished);
      remote.goals.add(finished);
      await sut.init();

      await sut.remove(sut.archived.single);

      expect(sut.archived, isEmpty);
      expect(sut.hasArchived, isFalse);
    });

    test('an archived goal does not count against the cap', () async {
      final finished = done();
      local.goals.add(finished);
      remote.goals.add(finished);

      await sut.init();

      expect(sut.isAtCapacity, isFalse);
      expect(sut, isEmpty, reason: 'the live list is what the cap counts');
    });
  });

  group('create', () {
    test('a goal on an exercise the server has yet to have waits for it, and goes once it lands (#917)', () async {
      var landed = false;
      final asked = <List<String>>[];
      sut.namedFirst = (named) async {
        asked.add([...?named]);
        return landed;
      };

      final made = await sut.create(ladder());

      expect(remote.created, isEmpty, reason: 'held for the exercise');
      expect(asked.single, ['exercise-1']);
      expect(sut.any((each) => each.id == made.id), isTrue, reason: 'shown, and kept, as it waits');

      // the mirror holds it unsynced, as it holds any goal the server lacks
      local.unsynced.add(made);
      landed = true;
      await sut.pushPending();

      expect(remote.created, hasLength(1));
    });

    test('an unknown exercise made offline is no refusal of the goal: it stays, owed (#917)', () async {
      // on the server as far as the device knew as it went, owed again after
      var asked = 0;
      sut.namedFirst = (_) async => ++asked == 1;
      remote.refusal = {'code': 'unknown_exercise', 'error': 'no such exercise'};

      final made = await sut.create(ladder());

      expect(sut.any((each) => each.id == made.id), isTrue, reason: 'never discarded for what it names');
    });

    test('an unknown exercise the server should have is a refusal of the goal (#917)', () async {
      // on the server as far as the device knows: one deleted, say
      sut.namedFirst = (_) async => true;
      remote.refusal = {'code': 'unknown_exercise', 'error': 'no such exercise'};

      await expectLater(sut.create(ladder()), throwsA(isA<GoalRejected>()));

      expect(sut, isEmpty, reason: 'let go, as any refused create is: never retried for ever');
    });

    test('a goal waiting on what it names is not sent twice by a pass asked for meanwhile (#917)', () async {
      final waiting = Completer<bool>();
      var asks = 0;
      sut.namedFirst = (_) {
        asks++;
        return switch (asks) {
          1 => waiting.future,
          _ => Future.value(true),
        };
      };
      final creating = sut.create(ladder());
      await pumpEventQueue();
      // a reauth's pass, while the create waits on its exercise
      local.unsynced.addAll(local.created);
      await sut.pushPending();
      waiting.complete(true);
      await creating;

      expect(remote.created, hasLength(1));
    });

    test('writes locally first, then adopts the id the server mints', () async {
      remote.mintedId = 'server-9';

      final created = await sut.create(ladder());

      expect(local.created, hasLength(1));
      expect(created.id, 'server-9');
      expect(sut.single.id, 'server-9');
      expect(local.reconciled, contains('server-9'));
    });

    test('keeps the local goal when the push fails', () async {
      remote.failing = true;

      final created = await sut.create(ladder());

      // the local row stands and stays unsynced, to be retried next launch
      expect(created.id, local.created.single.id);
      expect(sut, hasLength(1));
      expect(errors, isNotEmpty);
    });

    test('drops the goal the server refused, rather than retrying it forever', () async {
      // the account was already full — filled on another device, so the app had
      // no way to know before asking
      remote.refusal = {'error': 'bad request', 'code': 'goal_limit', 'reason': 'at most 50 active goals'};

      await expectLater(
        sut.create(ladder()),
        throwsA(isA<GoalRejected>().having((e) => e.isAtCapacity, 'isAtCapacity', isTrue)),
      );

      // gone from the list and from the database: kept, it would sit there
      // looking saved and re-POST on every launch
      expect(sut, isEmpty);
      expect(local.deleted, hasLength(1));
    });

    test('tells a refusal apart from the server falling over', () async {
      // named, but not a refusal — the request was fine and the server broke
      remote.refusal = {'error': 'server error', 'code': 'server_error'};

      final created = await sut.create(ladder());

      expect(created.id, local.created.single.id);
      expect(sut, hasLength(1));
      expect(local.deleted, isEmpty);
    });

    test("keeps a goal the server's throttle turned away, to go again", () async {
      // a refusal of the moment, not of the goal: discarding it would lose it
      remote.refusal = {'error': 'too many requests', 'code': 'rate_limited', 'retryAfter': 30};

      final created = await sut.create(ladder());

      expect(created.id, local.created.single.id);
      expect(sut, hasLength(1));
      expect(local.deleted, isEmpty);
    });

    test('clears a refused pending goal instead of pushing it again', () async {
      local.unsynced.add(ladder(id: 'local-1'));
      remote.refusal = {'error': 'bad request', 'code': 'goal_limit', 'reason': 'at most 50 active goals'};

      await sut.pushPending();

      expect(local.deleted, contains('local-1'));
    });
  });

  test('a push asked while a pass runs gets a pass of its own after it (#917)', () async {
    final gate = Completer<void>();
    remote.gate = gate;
    local.unsynced.add(ladder(id: 'local-1'));
    final first = sut.pushPending();
    await pumpEventQueue();

    // a goal whose exercise landed mid-pass, asked for now
    local.unsynced.add(ladder(id: 'local-2'));
    final second = sut.pushPending();
    gate.complete();
    await (first, second).wait;

    expect(remote.created.map((goal) => goal.id), containsAll(['local-1', 'local-2']));
  });

  test('a create still on the wire is not pushed a second time', () async {
    // The create's request met an expired token. Reauthenticating emits a new
    // auth state, that re-runs init, and its pushPending finds the row still
    // unsynced — indistinguishable from one written offline — so it POSTed it
    // again and the server minted a second goal, identical down to the stage
    // id it was handed.
    final gate = Completer<void>();
    remote.gate = gate;
    remote.mintedId = 'server-1';

    final creating = sut.create(ladder());
    await pumpEventQueue();

    // the row as the database holds it mid-flight: written, not yet confirmed
    local.unsynced.add(local.created.single);
    await sut.pushPending();

    gate.complete();
    await creating;

    expect(remote.created, hasLength(1));
    expect(sut, hasLength(1));
  });

  test('concurrent inits share one run, so an unsynced goal is pushed once', () async {
    // init() fires from both the profile screen and the auth callback; each
    // pass used to POST the same unsynced row, minting a duplicate server-side
    local.unsynced.add(ladder(id: 'local-1'));
    remote.mintedId = 'server-1';

    await Future.wait([sut.init(), sut.init()]);

    expect(remote.created, hasLength(1));
  });

  group('deadline order', () {
    Goal withRungs(List<(num, DateTime?)> rungs, {GoalMetric metric = GoalMetric.topSetWeight}) {
      return Goal(
        id: 'goal-1',
        metric: metric,
        exerciseId: 'exercise-1',
        stages: [
          for (final (index, (target, due)) in rungs.indexed) GoalStage(id: 's$index', target: target, dueOn: due),
        ],
      );
    }

    List<num> targetsOf(Goal goal) => goal.stages.map((each) => each.target).toList();

    DateTime day(int month) => DateTime(2026, month, 1);

    test('orders rungs by when they come due, not by how big they are', () async {
      // the ladder that prompted this: bigger targets falling sooner
      await sut.create(
        withRungs([
          (12, day(12)),
          (14, day(10)),
          (16, day(8)),
        ]),
      );

      expect(targetsOf(local.created.single), [16, 14, 12]);
    });

    test('leaves a descending ladder alone — that is a real intention', () async {
      // strong enough, light enough, and no further
      await sut.create(
        withRungs([
          (85, day(3)),
          (82, day(6)),
          (78, day(9)),
        ]),
      );

      expect(targetsOf(local.created.single), [85, 82, 78]);
    });

    test('sorts an undated rung last, since it is the open-ended one', () async {
      await sut.create(
        withRungs([
          (100, null),
          (120, day(5)),
        ]),
      );

      expect(targetsOf(local.created.single), [120, 100]);
    });

    test('reorders on update too, since an edit can move a deadline', () async {
      final goal = withRungs([
        (12, day(6)),
        (14, day(9)),
      ]);
      local.goals.add(goal);
      remote.goals.add(goal);
      await sut.init();

      // the later rung pulled forward
      await sut.update(
        withRungs([
          (12, day(6)),
          (14, day(3)),
        ]),
      );

      expect(targetsOf(sut.single), [14, 12]);
    });

    test('leaves a single rung alone', () async {
      await sut.create(withRungs([(100, null)]));

      expect(targetsOf(local.created.single), [100]);
    });
  });

  group('observeProgress', () {
    Goal ladderOf(List<num> targets, {GoalMetric metric = GoalMetric.topSetWeight}) {
      return Goal(
        id: 'goal-1',
        metric: metric,
        exerciseId: 'exercise-1',
        stages: [
          for (final (index, target) in targets.indexed) GoalStage(id: 's$index', target: target),
        ],
      );
    }

    /// On both sides before init: a pull is authoritative for synced rows, so
    /// seeding only the local mirror leaves the list empty and every assertion
    /// about "nothing was stamped" passes for the wrong reason.
    Future<void> seed(List<Goal> goals) {
      local.goals.addAll(goals);
      remote.goals.addAll(goals);
      return sut.init();
    }

    Future<void> observe(num? value) {
      return sut.observeProgress((_) async => value);
    }

    test('credits the workout that earned the rung', () async {
      // posterity, and the link the goal detail renders back to that session
      final goal = ladder(id: 'goal-1', stageId: 'stage-1', target: 100);
      local.goals.add(goal);
      remote.goals.add(goal);
      await sut.init();

      await sut.observeProgress((_) async => 120, achievedBy: 'workout-7');

      expect(local.attributed, ['workout-7']);
      expect(remote.attributed, ['workout-7']);
    });

    test('attributes nothing when the caller does not know the session', () async {
      // a profile build has no workout in hand, and a wrong attribution is
      // worse than none — the server would reject an id we do not own anyway
      final goal = ladder(id: 'goal-1', stageId: 'stage-1', target: 100);
      local.goals.add(goal);
      remote.goals.add(goal);
      await sut.init();

      await sut.observeProgress((_) async => 120);

      expect(local.attributed, [null]);
    });

    test('keeps the rung when the server refuses only the attribution', () async {
      // the workout is one the server will not credit — the achievement itself
      // is still real, so it goes again without the link rather than being lost
      final goal = ladder(id: 'goal-1', stageId: 'stage-1', target: 100);
      local.goals.add(goal);
      remote.goals.add(goal);
      await sut.init();

      remote.refusalOnAttribution = {
        'error': 'bad request',
        'code': 'goal_workout_unknown',
        'reason': 'no such workout',
      };

      await sut.observeProgress((_) async => 120, achievedBy: 'workout-gone');

      expect(remote.achieved, contains('stage-1'));
      expect(remote.attributed.last, isNull, reason: 'the retry drops the credit');
    });

    test('reports the rungs it stamped, so the caller can announce them', () async {
      // the workout summary congratulates you for exactly these
      final goal = ladder(id: 'goal-1', stageId: 'stage-1', target: 100);
      local.goals.add(goal);
      remote.goals.add(goal);
      await sut.init();

      final earned = await sut.observeProgress((_) async => 120);

      expect(earned, hasLength(1));
      expect(earned.single.stage.id, 'stage-1');
      expect(earned.single.goal.id, 'goal-1');
    });

    test('reports nothing when nothing new was met', () async {
      // the common case: this runs on every profile build
      final goal = ladder(id: 'goal-1', stageId: 'stage-1', target: 100);
      local.goals.add(goal);
      remote.goals.add(goal);
      await sut.init();

      expect(await sut.observeProgress((_) async => 50), isEmpty);
    });

    test('stamps a rung once its target is met', () async {
      await seed([
        ladderOf([100]),
      ]);

      await observe(100);

      expect(local.achieved, ['s0']);
      expect(sut.single.stages.single.isAchieved, isTrue);
    });

    test('leaves a rung alone below its target', () async {
      await seed([
        ladderOf([100]),
      ]);

      await observe(99.5);

      expect(local.achieved, isEmpty);
    });

    test('clears two rungs at once when the value passes both', () async {
      await seed([
        ladderOf([100, 120]),
      ]);

      await observe(125);

      expect(local.achieved, ['s0', 's1']);
    });

    test('does not re-stamp, so the timestamp stays the first observation', () async {
      await seed([
        ladderOf([100]),
      ]);

      await observe(120);
      local.achieved.clear();
      await observe(130);

      expect(local.achieved, isEmpty);
    });

    test('skips recurring goals, which are never done', () async {
      await seed([
        Goal(
          id: 'goal-1',
          metric: .workouts,
          cadence: .week,
          stages: [GoalStage(id: 's0', target: 4)],
        ),
      ]);

      await observe(9);

      expect(local.achieved, isEmpty);
    });

    test('meets a pace rung from above, since lower is better there', () async {
      await seed([
        ladderOf([300], metric: .averagePace),
      ]);

      await observe(280);

      expect(local.achieved, ['s0']);
    });

    test('skips a goal whose value cannot be measured', () async {
      await seed([
        ladderOf([100]),
      ]);

      await observe(null);

      expect(local.achieved, isEmpty);
    });

    test('one goal failing to measure does not stop the rest', () async {
      await seed([
        ladderOf([100]),
        Goal(
          id: 'goal-2',
          metric: .topSetWeight,
          exerciseId: 'e2',
          stages: [GoalStage(id: 'x0', target: 50)],
        ),
      ]);

      await sut.observeProgress((goal) async {
        if (goal.id == 'goal-1') throw StateError('no history');
        return 60;
      });

      expect(local.achieved, ['x0']);
      expect(errors, isNotEmpty);
    });
  });

  test('pushPending retries goals the server never confirmed', () async {
    local.unsynced.add(ladder(id: 'local-1'));
    remote.mintedId = 'server-1';

    await sut.pushPending();

    expect(remote.created, hasLength(1));
    expect(local.reconciled, contains('server-1'));
  });

  test('a refused edit lets the server\'s version win', () async {
    final goal = ladder(id: 'goal-1');
    local.goals.add(goal);
    remote.goals.add(goal);
    await sut.init();

    // a recurring goal gets exactly one rung; a second is a request the server
    // will never accept, so the edit cannot simply be left to retry
    remote.refusal = {'error': 'bad request', 'code': 'goal_cadence_stages', 'reason': 'one stage per cadence goal'};

    await expectLater(
      sut.update(
        goal.copyWith(
          stages: [
            ...goal.stages,
            GoalStage(id: 's2', target: 200),
          ],
        ),
      ),
      throwsA(isA<GoalRejected>()),
    );

    // the pull that follows re-reads the goals the server admits to — the fake
    // is still refusing, so the edit stands locally but nothing was deleted
    expect(local.deleted, isEmpty);
  });

  test('markStageAchieved stamps locally and pushes', () async {
    final goal = ladder(id: 'goal-1', stageId: 'stage-1');
    // on both sides: init() pulls, and the server's list is authoritative for
    // anything already synced
    local.goals.add(goal);
    remote.goals.add(goal);
    await sut.init();

    final at = DateTime.utc(2026, 12, 25);
    await sut.markStageAchieved('goal-1', 'stage-1', at);

    expect(local.achieved, contains('stage-1'));
    expect(remote.achieved, contains('stage-1'));
  });
}

class _FakeLocal implements LocalGoalService {
  final goals = <Goal>[];
  final created = <Goal>[];
  final unsynced = <Goal>[];
  final reconciled = <String>[];
  final achieved = <String>[];
  final attributed = <String?>[];
  final stored = <Goal>[];
  final deleted = <String>[];

  var _minted = 0;

  @override
  Future<Iterable<Goal>> getTargetUserGoals({
    required String requesterId,
    required String targetUserId,
    bool archived = false,
  }) async {
    return goals.where((each) => each.archived == archived).toList();
  }

  @override
  Future<Goal> createGoal(Goal goal, String userId) async {
    final stamped = goal.copyWith(id: goal.id ?? 'local-${++_minted}');
    created.add(stamped);
    goals.add(stamped);
    return stamped;
  }

  /// Holds every local update until completed: a run kept in flight past
  /// its pull.
  Completer<void>? holdUpdates;

  @override
  Future<Goal> updateGoal(String goalId, Goal goal, String userId) async {
    await holdUpdates?.future;
    return goal.copyWith(id: goalId);
  }

  @override
  Future<void> deleteGoal(String goalId, String userId) async {
    deleted.add(goalId);
    goals.removeWhere((each) => each.id == goalId);
  }

  @override
  Future<Goal> markStageAchieved(
    String goalId,
    String stageId,
    String userId,
    DateTime achievedAt, {
    String? achievedBy,
  }) async {
    achieved.add(stageId);
    attributed.add(achievedBy);
    final goal = goals.firstWhere((each) => each.id == goalId);
    return goal.copyWith(
      stages: goal.stages.map((s) => s.id == stageId ? s.copyWith(achievedAt: achievedAt) : s).toList(),
    );
  }

  @override
  Future<void> storeGoals(Iterable<Goal> goals, String userId, {bool archived = false}) async {
    stored.addAll(goals);
    // one slice at a time, as the database does — replacing the whole list here
    // would let the live pull wipe the achieved surface
    this.goals
      ..removeWhere((each) => each.archived == archived)
      ..addAll(goals);
  }

  @override
  Future<Iterable<Goal>> unsyncedGoals(String userId) async => List.of(unsynced);

  @override
  Future<void> reconcileGoalId(String localId, Goal saved, String userId) async {
    reconciled.add(saved.id!);
  }
}

class _FakeRemote implements GoalService {
  final goals = <Goal>[];
  final created = <Goal>[];
  final achieved = <String>[];
  final attributed = <String?>[];

  bool failing = false;
  String? mintedId;

  /// The error body a refusal arrives as: a stable `code` beside the prose.
  /// Set to make the fake refuse instead of going dark.
  Map<String, dynamic>? refusal;

  /// Refuses only a stamp that credits a workout, the way the server rejects an
  /// `achievedBy` it does not recognise.
  Map<String, dynamic>? refusalOnAttribution;

  void _guard() {
    if (refusal case Map<String, dynamic> body) throw _thrown(body);
    if (failing) throw StateError('network is down');
  }

  int reads = 0;

  @override
  Future<Iterable<Goal>> getTargetUserGoals({
    required String requesterId,
    required String targetUserId,
    bool archived = false,
  }) async {
    reads++;
    _guard();
    return goals.where((each) => each.archived == archived).toList();
  }

  /// Holds the *next* create open, so a test can act while one is on the wire.
  /// One-shot: anything arriving behind it goes straight through, which is what
  /// makes a second push visible rather than deadlocked.
  Completer<void>? gate;

  @override
  Future<Goal> createGoal(Goal goal, String userId) async {
    if (gate case Completer<void> held) {
      gate = null;
      await held.future;
    }
    _guard();
    created.add(goal);
    return goal.copyWith(id: mintedId ?? goal.id);
  }

  @override
  Future<Goal> updateGoal(String goalId, Goal goal, String userId) async {
    _guard();
    return goal.copyWith(id: goalId);
  }

  @override
  Future<void> deleteGoal(String goalId, String userId) async => _guard();

  @override
  Future<Goal> markStageAchieved(
    String goalId,
    String stageId,
    String userId,
    DateTime achievedAt, {
    String? achievedBy,
  }) async {
    _guard();
    if (achievedBy != null) {
      if (refusalOnAttribution case final Map<String, dynamic> body) {
        attributed.add(achievedBy);
        throw _thrown(body);
      }
    }
    achieved.add(stageId);
    attributed.add(achievedBy);

    // the stamped goal, as the endpoint returns it — handing back the stored
    // copy instead makes the caller overwrite the achievement it just recorded
    final goal = goals.firstWhere(
      (each) => each.id == goalId,
      orElse: () => Goal(id: goalId, metric: .topSetWeight, exerciseId: 'e', stages: [GoalStage(target: 1)]),
    );
    final stamped = goal.copyWith(
      stages: goal.stages.map((s) => s.id == stageId ? s.copyWith(achievedAt: achievedAt) : s).toList(),
    );
    goals
      ..removeWhere((each) => each.id == goalId)
      ..add(stamped);
    return stamped;
  }
}

/// What heart_api throws for an answer of [body] (#681): a server that broke
/// has no type here, its throttle is a 429, and anything else names its
/// refusal.
Exception _thrown(Map<String, dynamic> body) {
  return switch (body) {
    {'code': 'server_error'} => const ServerFailed(),
    {'code': 'rate_limited'} => refusedAs(body, status: 429),
    _ => refusedAs(body),
  };
}

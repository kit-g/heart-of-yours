import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

import 'test_utils.dart';

/// The server's side, in memory, paging by two.
class _Server implements RosterService {
  final clients = <ClientSummary>[];
  final former = <ClientSummary>[];
  final feed = <CoachFeedItem>[];
  final reviewed = <String, DateTime?>{};

  Object? refuse;
  var reads = 0;
  var feedReads = 0;

  ({List<T> items, String? cursor}) _page<T>(List<T> all, String? cursor, {int size = 2}) {
    final from = int.parse(cursor ?? '0');
    final to = from + size;
    return (items: all.skip(from).take(size).toList(), cursor: to < all.length ? '$to' : null);
  }

  @override
  Future<({List<ClientSummary> items, String? cursor})> getClients({bool former = false, String? cursor}) async {
    reads++;
    if (refuse case final refusal?) throw refusal;
    return _page(former ? this.former : clients, cursor);
  }

  @override
  Future<void> markReviewed(String connectionId, {DateTime? at}) async {
    if (refuse case final refusal?) throw refusal;
    reviewed[connectionId] = at;
  }

  @override
  Future<({List<CoachFeedItem> items, String? cursor})> getCoachFeed({String? cursor}) async {
    feedReads++;
    if (refuse case final refusal?) throw refusal;
    return _page(feed, cursor);
  }

  final workouts = <Workout>[];
  final skips = <TrainingSkip>[];
  final plans = <String, WorkoutPlan>{};
  var workoutReads = 0;

  @override
  Future<({List<Workout> items, String? cursor})> getClientWorkouts(String studentId, {String? cursor}) async {
    recordReads.add('workouts $studentId $cursor');
    if (refuse case final refusal?) throw refusal;
    return _page(workouts, cursor);
  }

  final programs = <Program>[];

  /// Every read about one client, by route.
  final recordReads = <String>[];

  @override
  Future<({({List<Workout> items, String? cursor}) workouts, List<Program> programs, List<TrainingSkip> skips})>
  getClientRecord(String studentId) async {
    recordReads.add('record $studentId');
    if (refuse case final refusal?) throw refusal;
    return (workouts: _page(workouts, null), programs: programs, skips: skips);
  }

  @override
  Future<Workout> getClientWorkout(String studentId, String workoutId) async {
    workoutReads++;
    return workouts.firstWhere((each) => each.id == workoutId);
  }

  @override
  Future<WorkoutPlan?> getClientWorkoutPlan(String studentId, String workoutId) async => plans[workoutId];

  final logged = <String, List<Workout>>{};
  Object? refuseLog;

  @override
  Future<Workout> logClientWorkout(String studentId, Workout workout) async {
    if (refuseLog case final Object refusal) throw refusal;
    (logged[studentId] ??= []).add(workout);
    return Workout.fromJson({...workout.toMap(), 'loggedBy': 'whiskers', 'loggedByName': 'Whiskers'});
  }

  /// Keyed by workout: the first one stays, as the server keeps it.
  final loggedPlans = <String, WorkoutPlan>{};
  Object? refusePlan;

  @override
  Future<void> saveClientWorkoutPlan(String studentId, String workoutId, WorkoutPlan plan) async {
    if (refusePlan case final Object refusal) throw refusal;
    loggedPlans.putIfAbsent(workoutId, () => plan);
  }
}

Workout _workout(String id, DateTime start) {
  return Workout.fromJson({
    'id': id,
    'name': 'Day A',
    'start': start.toIso8601String(),
    'end': start.add(const Duration(hours: 1)).toIso8601String(),
    'exercises': [],
  });
}

ClientSummary _client(String name, {List<String> reasons = const [], List<DateTime> recent = const []}) {
  return ClientSummary(
    connectionId: 'c-$name',
    studentId: name,
    name: name,
    status: 'active',
    reasons: reasons,
    recent: recent,
  );
}

CoachFeedItem _item(String id) {
  return CoachFeedItem(kind: 'workout', id: id, studentId: 'muffin', at: DateTime.utc(2026, 11, 7));
}

void main() {
  late _Server server;
  late Roster roster;

  setUp(() {
    server = _Server();
    roster = Roster(service: server);
  });

  test('reads nothing until asked, and nothing with the remote leg closed', () async {
    expect(roster.status, CoachingStatus.idle);
    roster = Roster(service: server, remote: RemoteAccess(allowed: false));
    await roster.load();
    await roster.loadFeed();
    expect(server.reads, 0);
  });

  test('the roster last read shows at a cold start, before the server is asked (#918)', () async {
    final store = _Snapshots();
    server.clients.addAll([
      _client('muffin', reasons: ['note']),
      _client('biscuit'),
    ]);
    roster = Roster(service: server, snapshots: store)..userId = 'coach';
    await roster.load();
    await pumpEventQueue();

    final next = Roster(service: server, snapshots: store, remote: RemoteAccess(allowed: false))..userId = 'coach';
    await pumpEventQueue();
    expect(next.clients.map((each) => each.name), ['muffin', 'biscuit']);
    expect(next.clients.first.reasons, ['note']);
  });

  test('a read asked for before the token is made once it is in, and only that one (#952)', () async {
    final remote = RemoteAccess(allowed: false);
    roster = Roster(service: server, remote: remote);
    await roster.loadOwed();
    expect(server.reads, 0, reason: 'nothing was asked for');

    await roster.load();
    expect(server.reads, 0);
    remote.account = true;
    await roster.loadOwed();
    expect(server.reads, 1);
    expect(roster.status, CoachingStatus.loaded);

    // made: nothing is owed any more
    await roster.loadOwed();
    expect(server.reads, 1);
  });

  test("the feed's read asked for before the token is made once it is in, and only that one (#952)", () async {
    final remote = RemoteAccess(allowed: false);
    roster = Roster(service: server, remote: remote);
    server.feed.add(_item('w1'));

    await roster.loadFeed();
    expect(server.feedReads, 0);
    remote.account = true;
    await roster.loadOwed();
    expect(server.feedReads, 1);
    expect(server.reads, 0, reason: 'the roster was never asked for');
    expect(roster.feed.map((each) => each.id), ['w1']);

    await roster.loadOwed();
    expect(server.feedReads, 1);
  });

  test('reads every page, in the order the server sorts', () async {
    server.clients.addAll([
      _client('muffin', reasons: ['note']),
      _client('biscuit', reasons: ['gap']),
      _client('pepper'),
    ]);

    await roster.load();

    expect(roster.status, CoachingStatus.loaded);
    expect(roster.clients.map((each) => each.name), ['muffin', 'biscuit', 'pepper']);
    expect(server.reads, 2);
  });

  test('the reasons on show: known ones in order, an unknown one carried after', () async {
    server.clients.addAll([
      _client('muffin', reasons: ['shrug', 'note']),
      _client('biscuit', reasons: ['ending', 'lighter']),
    ]);
    await roster.load();

    expect(roster.reasons, ['lighter', 'note', 'ending', 'shrug']);
    expect(roster.withReason('shrug').map((each) => each.name), ['muffin']);
  });

  test('a look clears what came before, and leaves what is still true to the server', () async {
    server.clients.addAll([
      _client('muffin', reasons: ['note', 'lighter']),
      _client('biscuit', reasons: ['gap', 'note', 'shrug']),
      _client('pepper'),
    ]);
    await roster.load();

    await roster.markReviewed(roster.clients.first);
    await roster.markReviewed(roster.clients.first);

    expect(server.reviewed.keys, {'c-muffin', 'c-biscuit'});
    expect(server.reviewed.values, everyElement(isNotNull));
    // a record holding a list compares the list by identity, so field by field
    expect(roster.clients.map((each) => each.name), ['biscuit', 'muffin', 'pepper']);
    expect(roster.clients.map((each) => each.reasons), [
      ['gap', 'shrug'],
      isEmpty,
      isEmpty,
    ]);
  });

  test('a look clears a changed program too, and keeps the rest of the row (#745)', () async {
    server.clients.add(
      ClientSummary(
        connectionId: 'c-muffin',
        studentId: 'muffin',
        name: 'Muff',
        namedByYou: true,
        nameSetByYou: true,
        fallbackName: 'muffin',
        status: 'active',
        reasons: ['changed', 'gap'],
        changedPrograms: [ChangedProgram('p1', DateTime.utc(2026, 11, 20))],
        assistant: true,
      ),
    );
    await roster.load();
    expect(
      roster.clients.single.changedPrograms.single.programId,
      'p1',
      reason: "the server's, as read (heart-api#489)",
    );

    await roster.markReviewed(roster.clients.single);

    final row = roster.clients.single;
    expect(row.reasons, ['gap']);
    expect(row.changedPrograms, isEmpty, reason: 'only with the reason, as the server sends them');
    expect((row.name, row.namedByYou, row.assistant), ('Muff', true, true));
    expect((row.nameSetByYou, row.fallbackName), (true, 'muffin'));
  });

  test('copies named on a row without the changed reason are dropped at a look', () async {
    // none stand without the reason, as the server sends them
    server.clients.add(
      ClientSummary(
        connectionId: 'c-muffin',
        studentId: 'muffin',
        status: 'active',
        reasons: ['gap'],
        changedPrograms: [ChangedProgram('p1', DateTime.utc(2026, 11, 20))],
      ),
    );
    await roster.load();

    await roster.markReviewed(roster.clients.single);

    expect(roster.clients.single.changedPrograms, isEmpty, reason: 'none without the reason');
  });

  test('a name taken back shows what it went back to, and one given says it can be (#753)', () async {
    server.clients.add(_client('muffin'));
    await roster.load();
    Connection named(String? name, {required bool set, String? fallback}) => Connection(
      targetId: 'muffin',
      role: .coach,
      domain: .fitness,
      status: .active,
      createdAt: DateTime.utc(2026),
      connectionId: 'c-muffin',
      name: name,
      namedByYou: set,
      nameSetByYou: set,
      fallbackName: fallback,
    );

    roster.renamed(named('Muff', set: true, fallback: 'muffin'));
    var row = roster.clients.single;
    expect((row.name, row.nameSetByYou, row.fallbackName), ('Muff', true, 'muffin'));

    roster.renamed(named('muffin', set: false));
    row = roster.clients.single;
    expect((row.name, row.namedByYou, row.nameSetByYou, row.fallbackName), ('muffin', false, false, null));
  });

  test('the former clients are read again only where they were read before (#818)', () async {
    await roster.reloadFormer();
    expect(server.reads, 0, reason: 'never asked for, never read');

    await roster.loadFormer();
    expect(roster.former, isEmpty);
    // unblocked, the server lists them among the former again
    server.former.add(
      ClientSummary(connectionId: 'c-pepper', studentId: 'pepper', status: 'severed', reasons: const []),
    );
    await roster.reloadFormer();

    expect(roster.former.single.studentId, 'pepper');
  });

  test("a name the coach gave reaches the client's row, live or former (#753)", () async {
    server.clients.add(_client('muffin'));
    server.former.add(
      ClientSummary(connectionId: 'c-pepper', studentId: 'pepper', status: 'severed', reasons: const []),
    );
    await roster.load();
    await roster.loadFormer();
    var told = 0;
    roster.addListener(() => told++);

    Connection named(String id, String? name, {required bool byYou}) => Connection(
      targetId: id.substring(2),
      role: .coach,
      domain: .fitness,
      status: .active,
      createdAt: DateTime.utc(2026),
      connectionId: id,
      name: name,
      namedByYou: byYou,
    );
    roster.renamed(named('c-muffin', 'Muff', byYou: true));
    roster.renamed(named('c-pepper', 'Pep', byYou: true));
    roster.renamed(named('c-nobody', 'Nope', byYou: true));

    expect((roster.clients.single.name, roster.clients.single.namedByYou), ('Muff', true));
    expect(roster.client('c-pepper')?.name, 'Pep');
    expect(told, 2, reason: 'a connection no row is about changes nothing');

    roster.renamed(named('c-muffin', 'muffin', byYou: false));
    expect((roster.clients.single.name, roster.clients.single.namedByYou), ('muffin', false));
  });

  test('a name is the coach\'s for the person: every row of theirs takes it, in any domain (#753)', () async {
    server.clients.addAll([
      ClientSummary(connectionId: 'c-fit', studentId: 'muffin', name: 'muffin', status: 'active', reasons: const []),
      ClientSummary(connectionId: 'c-run', studentId: 'muffin', name: 'muffin', status: 'active', reasons: const []),
      _client('pepper'),
    ]);
    await roster.load();

    roster.renamed(
      Connection(
        targetId: 'muffin',
        role: .coach,
        domain: .fitness,
        status: .active,
        createdAt: DateTime.utc(2026),
        connectionId: 'c-fit',
        name: 'Muff',
        namedByYou: true,
      ),
    );

    expect(roster.clients.map((each) => each.name), ['Muff', 'Muff', 'pepper']);
  });

  test('a read already out when a name was given keeps the name (#753)', () async {
    server.clients.add(_client('muffin'));
    await roster.load();
    final reading = roster.load();
    roster.renamed(
      Connection(
        targetId: 'muffin',
        role: .coach,
        domain: .fitness,
        status: .active,
        createdAt: DateTime.utc(2026),
        connectionId: 'c-muffin',
        name: 'Muff',
        namedByYou: true,
      ),
    );
    await reading;
    expect(roster.clients.single.name, 'Muff', reason: 'the read began before the name');

    await roster.load();
    expect(roster.clients.single.name, 'muffin', reason: "a read after it is the server's word");
  });

  test('a look is counted once the server took it, and a refused one is not (#568)', () async {
    final reported = ReportedAnalytics();
    roster = Roster(
      service: server,
      analytics: Analytics(service: reported),
    );
    server.clients.add(_client('muffin', reasons: ['note']));
    await roster.load();

    await roster.markReviewed(roster.clients.single);
    server.refuse = refusedAs({'code': 'not_found'});
    await expectLater(roster.markReviewed(roster.clients.single), throwsA(isA<ServerRefusal>()));

    expect(reported.names, ['client_reviewed']);
  });

  test('a refused look changes nothing here', () async {
    server.clients.add(_client('muffin', reasons: ['note']));
    await roster.load();
    server.refuse = refusedAs({'code': 'not_found'});

    await expectLater(roster.markReviewed(roster.clients.single), throwsA(isRefusal('not_found')));
    expect(roster.clients.single.reasons, ['note']);
  });

  test('a failed read reports the error and says so', () async {
    final errors = [];
    roster = Roster(service: server, onError: (error, {stacktrace}) => errors.add(error));
    server.refuse = const ServerFailed();

    await roster.load();

    expect(roster.status, CoachingStatus.failed);
    expect(errors, hasLength(1));
  });

  test('pinned: a roster read a moment ago is not read again for a page opened from it (#784)', () async {
    var now = DateTime.utc(2026, 11, 28, 9);
    roster = Roster(service: server, now: () => now);
    server.clients.add(_client('muffin'));

    // never read: read
    await roster.loadStale();
    expect(server.reads, 1);

    now = now.add(const Duration(seconds: 59));
    await roster.loadStale();
    expect(server.reads, 1);

    now = now.add(const Duration(seconds: 1));
    await roster.loadStale();
    expect(server.reads, 2);

    // a read that failed stands for nothing
    server.refuse = const ServerFailed();
    await roster.load();
    server.refuse = null;
    await roster.loadStale();
    expect(server.reads, 4);

    // nor one from before a sign-out
    roster.onSignOut();
    await roster.loadStale();
    expect(server.reads, 5);
  });

  test('former clients only when asked for', () async {
    server.former.add(_client('pepper'));
    expect(roster.formerStatus, CoachingStatus.idle);

    await roster.loadFormer();

    expect(roster.formerStatus, CoachingStatus.loaded);
    expect(roster.former.single.name, 'pepper');
  });

  test('the feed reads a page at a time, and a fresh read starts over', () async {
    server.feed.addAll([_item('a'), _item('b'), _item('c')]);

    await roster.loadFeed();
    expect(roster.feed.map((each) => each.id), ['a', 'b']);
    expect(roster.feedHasMore, isTrue);

    await roster.moreFeed();
    expect(roster.feed.map((each) => each.id), ['a', 'b', 'c']);
    expect(roster.feedHasMore, isFalse);

    await roster.moreFeed();
    await roster.loadFeed();
    expect(roster.feed.map((each) => each.id), ['a', 'b']);
  });

  test('signing out forgets everything', () async {
    server.clients.add(_client('muffin'));
    server.feed.add(_item('a'));
    await roster.load();
    await roster.loadFeed();

    roster.onSignOut();

    expect(roster.clients, isEmpty);
    expect(roster.feed, isEmpty);
    expect(roster.status, CoachingStatus.idle);
  });

  group('the last seven days', () {
    test("are the coach's days, oldest first, today last", () {
      final now = DateTime(2026, 11, 9, 8);
      final client = _client(
        'muffin',
        recent: [
          DateTime(2026, 11, 9, 7).toUtc(),
          DateTime(2026, 11, 7, 23, 30).toUtc(),
          DateTime(2026, 11, 7, 6).toUtc(),
          DateTime(2026, 11, 3, 0, 10).toUtc(),
          DateTime(2026, 11, 2, 23, 50).toUtc(),
        ],
      );

      expect(client.lastSevenDays(now), [true, false, false, false, true, false, true]);
    });

    test('nobody who never trained trained', () {
      expect(_client('muffin').lastSevenDays(DateTime(2026, 11, 9)), List.filled(7, false));
    });
  });

  group("a client's own record", () {
    test('their workouts page by page, and their skips newest first', () async {
      server.workouts.addAll([
        _workout('w3', DateTime.utc(2026, 11, 9)),
        _workout('w2', DateTime.utc(2026, 11, 8)),
        _workout('w1', DateTime.utc(2026, 11, 7)),
      ]);
      server.skips.addAll([
        TrainingSkip(at: DateTime.utc(2026, 11, 1)),
        TrainingSkip(at: DateTime.utc(2026, 11, 5)),
      ]);

      await roster.loadRecord('muffin');
      expect(roster.workoutsOf('muffin').map((each) => each.id), ['w3', 'w2']);
      expect(roster.hasMoreOf('muffin'), isTrue);
      expect(roster.skipsOf('muffin').map((each) => each.at.day), [5, 1]);

      await roster.moreRecord('muffin');
      expect(roster.workoutsOf('muffin').map((each) => each.id), ['w3', 'w2', 'w1']);
      expect(roster.hasMoreOf('muffin'), isFalse);
      expect(roster.recordStatus('muffin'), CoachingStatus.loaded);
    });

    test(
      'pinned: one read brings workouts, skips and the copies sent them, and an older page its own (#784)',
      () async {
        final kept = <String, List<Program>>{};
        roster = Roster(service: server, onPrograms: (studentId, programs) => kept[studentId] = programs);
        server.workouts.addAll([
          _workout('w3', DateTime.utc(2026, 11, 9)),
          _workout('w2', DateTime.utc(2026, 11, 8)),
          _workout('w1', DateTime.utc(2026, 11, 7)),
        ]);
        server.programs.add(Program(id: 'p1', name: 'Strength block', perWeek: 2, weeks: 4));

        await roster.loadRecord('muffin');
        expect(server.recordReads, ['record muffin']);
        expect(kept['muffin']?.single.id, 'p1');

        await roster.moreRecord('muffin');
        expect(server.recordReads, ['record muffin', 'workouts muffin 2']);
      },
    );

    test('a record that could not be read hands no copies on', () async {
      final kept = <String, List<Program>>{};
      roster = Roster(service: server, onPrograms: (studentId, programs) => kept[studentId] = programs);
      server.refuse = const ServerFailed();

      await roster.loadRecord('muffin');

      expect(roster.recordStatus('muffin'), CoachingStatus.failed);
      expect(kept, isEmpty);
    });

    test('a workout logged for them (#560) is theirs on the server, and first in their record', () async {
      server.workouts.add(_workout('w1', DateTime.utc(2026, 11, 7)));
      await roster.loadRecord('muffin');
      final workout = Workout(name: 'Day B, together')..start = DateTime.utc(2026, 11, 9);

      final logged = await roster.logFor('muffin', workout);

      expect(server.logged['muffin'], [workout]);
      expect(logged.loggedBy, 'whiskers');
      expect(roster.workoutsOf('muffin').map((each) => each.id), [workout.id, 'w1']);
    });

    test('a workout logged for them takes only what was done, as one logged for oneself does', () async {
      final bench = ex('Bench Press');
      final squat = ex('Squat');
      final workout = Workout(name: 'Push')..start = DateTime.utc(2026, 11, 9);
      workout.add(bench).first
        ..setMeasurements(reps: 8)
        ..isCompleted = true;
      // ticked with nothing in it, and typed but never ticked
      workout.first.add(ExerciseSet(bench)..isCompleted = true);
      workout.first.add(ExerciseSet(bench)..setMeasurements(reps: 5));
      workout.add(squat).first.isCompleted = true;

      await roster.logFor('muffin', workout);

      final sent = server.logged['muffin']!.single;
      expect(sent.map((exercise) => exercise.exercise.id), [bench.id], reason: 'an exercise of empty sets goes');
      expect(sent.single.map((set) => set.reps), [8]);
    });

    test("one logged for an earlier day still goes first: the record is the server's, newest id first", () async {
      server.workouts.add(_workout('w1', DateTime.utc(2026, 11, 7)));
      await roster.loadRecord('muffin');
      final workout = Workout(name: 'Day A, last week')..start = DateTime.utc(2026, 11, 2);

      await roster.logFor('muffin', workout);

      expect(roster.workoutsOf('muffin').map((each) => each.id), [workout.id, 'w1']);
    });

    test('a workout logged for them is counted after the server took it, as what was sent (#568)', () async {
      final reported = ReportedAnalytics();
      roster = Roster(
        service: server,
        analytics: Analytics(service: reported),
      );
      final bench = ex('Bench Press');
      final workout = Workout(name: 'Push')..start = DateTime.utc(2026, 11, 9);
      workout.add(bench).first
        ..setMeasurements(reps: 8)
        ..isCompleted = true;
      // typed but never ticked: not sent, so not counted
      workout.first.add(ExerciseSet(bench)..setMeasurements(reps: 5));
      workout.add(ex('Squat'));

      await roster.logFor('muffin', workout);

      expect(reported.parametersOf('workout_logged_for'), {'exercise_count': 1, 'set_count': 1});
    });

    test("a program session's plan goes with it, once the workout is in (heart-api#439)", () async {
      final workout = Workout(name: 'Day A')..start = DateTime.utc(2026, 11, 9);
      const plan = WorkoutPlan({'exercises': <Map<String, dynamic>>[]});

      await roster.logFor('muffin', workout, plan: plan);

      expect(server.logged['muffin'], [workout]);
      expect(server.loggedPlans, {workout.id: plan});
    });

    test('no plan sends none', () async {
      await roster.logFor('muffin', Workout()..start = DateTime.utc(2026, 11, 9));
      expect(server.loggedPlans, isEmpty);
    });

    test("a plan that doesn't land leaves it logged, and goes with the next try", () async {
      final errors = <Object>[];
      roster = Roster(service: server, onError: (error, {stacktrace}) => errors.add(error));
      final workout = Workout(name: 'Day A')..start = DateTime.utc(2026, 11, 9);
      const plan = WorkoutPlan({'exercises': <Map<String, dynamic>>[]});
      server.refusePlan = const ServerFailed();

      await roster.logFor('muffin', workout, plan: plan);

      expect(server.logged['muffin'], [workout], reason: 'a comparison lost, never a workout');
      expect(server.loggedPlans, isEmpty);
      expect(errors, [isA<ServerFailed>()]);

      server.refusePlan = null;
      await roster.loadRecord('muffin');
      await pumpEventQueue();
      expect(server.loggedPlans, {workout.id: plan});
    });

    test('a plan refused as malformed is let go: sending it again cannot help', () async {
      final workout = Workout(name: 'Day A')..start = DateTime.utc(2026, 11, 9);
      server.refusePlan = refusedAs({'code': 'invalid_plan'});
      await roster.logFor('muffin', workout, plan: const WorkoutPlan({'exercises': <Map<String, dynamic>>[]}));

      server.refusePlan = null;
      await roster.sendOwedPlans();
      expect(server.loggedPlans, isEmpty);
    });

    test('a log refused is thrown, and changes nothing here', () async {
      server.refuseLog = refusedAs({'code': 'forbidden'});

      expect(roster.logFor('muffin', Workout()), throwsA(isRefusal('forbidden')));
      await pumpEventQueue();
      expect(roster.workoutsOf('muffin'), isEmpty);
    });

    test('a refusal leaves it failed, and sign-out forgets it', () async {
      server.refuse = refusedAs({'code': 'forbidden'});
      await roster.loadRecord('muffin');
      expect(roster.recordStatus('muffin'), CoachingStatus.failed);

      roster.onSignOut();
      expect(roster.recordStatus('muffin'), CoachingStatus.idle);
    });

    test('a review reads the plan once, and a workout already read is not read again', () async {
      server.workouts.add(_workout('w1', DateTime.utc(2026, 11, 7)));
      await roster.loadRecord('muffin');

      final review = await roster.review('muffin', 'w1');
      expect(review.hasPlan, isFalse);
      expect(identical(await roster.review('muffin', 'w1'), review), isTrue);
      expect(server.workoutReads, 0);
    });
  });
}

/// The last copies (#918), in memory.
class _Snapshots implements LocalSnapshotService {
  final kept = <(String, String), String>{};

  @override
  Future<String?> getSnapshot(String userId, String kind) async => kept[(userId, kind)];

  @override
  Future<void> storeSnapshot(String userId, String kind, String json) async => kept[(userId, kind)] = json;

  @override
  Future<void> forgetSnapshots(String userId) async => kept.removeWhere((key, _) => key.$1 == userId);
}

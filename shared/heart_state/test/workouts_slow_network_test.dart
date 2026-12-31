import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/src/owed_workouts.dart';
import 'package:heart_state/src/sync_worker.dart';
import 'package:heart_state/src/workouts.dart';

import 'test_utils.dart';

/// One person, one device, a slow and flaky network (#917): random runs of
/// what they do with their history (log, edit, move times, delete, scroll,
/// relaunch, lose and find the network) against the real [Workouts] and its
/// worker, a server in memory, and a mirror that outlives a relaunch. After
/// each run, the server and the device hold the user's last word on every
/// row, no row's writes reached the server out of order, nothing deleted
/// came back, and nothing the screen waits on hung.
///
/// The seeds below run in CI. `SEEDS=5000` (and `FROM=`) runs a long local
/// sweep; a seed it fails on becomes one of the fixed seeds.
void main() {
  // and the seeds a long run failed on, each named for what it found
  final fixed = [
    ...List<int>.generate(40, (index) => index + 1),
    // a time move's echo landing over an edit made after the move
    1001,
    // the launch waiting on the owed sends to settle
    1942,
    // a relaunch with a slow create still out
    1122,
  ];
  final sweep = int.tryParse(Platform.environment['SEEDS'] ?? '');
  final from = int.tryParse(Platform.environment['FROM'] ?? '') ?? 1000;
  final seeds = switch (sweep) {
    final int count => List<int>.generate(count, (index) => from + index),
    null => fixed,
  };

  for (final seed in seeds) {
    test('seed $seed', () => _Run(seed).play());
  }

  test('a workout made offline is posted once when the network is back, however the app asks', () {
    fakeAsync((async) {
      final server = _Server(Random(0), [])..calm = true;
      final mirror = _Mirror();
      final workouts = Workouts(
        service: mirror,
        remoteService: server,
        owed: mirror,
        remote: testAccess(),
        onError: (_, {stacktrace}) {},
        worker: SyncWorker(clock: () => async.elapsed),
      )..userId = 'u1';
      unawaited(workouts.initHistory());
      async.elapse(const Duration(seconds: 1));
      server.offline = true;
      final start = DateTime.utc(2026, 12, 1, 9);
      unawaited(
        workouts.logWorkout(_workout('w0', name: 'w0 v1', start: start, end: start.add(const Duration(hours: 1)))),
      );
      async.elapse(const Duration(seconds: 1));

      // back: every way the app asks, at once and again
      server.offline = false;
      unawaited(workouts.syncPendingWorkouts());
      unawaited(workouts.initHistory());
      unawaited(workouts.syncPendingWorkouts());
      async.elapse(const Duration(minutes: 5));

      expect(server.events.where((each) => each.startsWith('save')), hasLength(1));
      workouts.dispose();
    });
  });
}

/// How the network answers one request.
enum _Answer { fast, slow, lost, failing }

class _Run {
  new(this.seed) : random = Random(seed);

  final int seed;
  final Random random;
  final log = <String>[];

  late final _Server server = _Server(random, log);
  final mirror = _Mirror();
  late Workouts workouts;
  late FakeAsync clock;

  /// Per row: the user's last word, as the run made it.
  final names = <String, String>{};
  final ends = <String, DateTime>{};
  final deleted = <String>{};
  final starts = <String, DateTime>{};

  /// Each row's version: the user's every change bumps it, and it goes out
  /// in the name (an edit) or the end (a move), for the server to check.
  final versions = <String, int>{};

  int rows = 0;

  void play() {
    fakeAsync((async) {
      clock = async;
      launch();
      final steps = 8 + random.nextInt(25);
      for (var step = 0; step < steps; step++) {
        act();
        async.elapse(Duration(seconds: random.nextInt(40)));
      }
      // back online, and left to settle
      server.offline = false;
      server.calm = true;
      log.add('online, calm');
      if (random.nextBool()) relaunch();
      for (var round = 0; round < 4; round++) {
        unawaited(workouts.syncPendingWorkouts());
        async.elapse(const Duration(minutes: 10));
      }
      check();
      workouts.dispose();
    });
  }

  void launch() {
    workouts = Workouts(
      service: mirror,
      remoteService: server,
      owed: mirror,
      remote: testAccess(),
      onError: (_, {stacktrace}) {},
      worker: SyncWorker(clock: () => clock.elapsed),
    )..userId = 'u1';
    awaited('launch', workouts.initHistory(), within: const Duration(seconds: 65));
  }

  void relaunch() {
    log.add('relaunch');
    // the app killed: what it had out was read by the server by now, or
    // never will be
    server.cut();
    workouts.dispose();
    launch();
  }

  /// [future], the device's own answer: [within] it, or the screen hangs.
  void awaited(String what, Future<Object?> future, {required Duration within}) {
    var done = false;
    unawaited(future.then((_) => done = true, onError: (Object error) => done = true));
    clock.elapse(within);
    if (!done) fail('seed $seed: $what never answered within $within\n${log.join('\n')}');
  }

  List<String> get live => [
    for (final id in names.keys)
      if (!deleted.contains(id)) id,
  ];

  int bump(String id) => versions[id] = (versions[id] ?? 0) + 1;

  void act() {
    final roll = random.nextInt(100);
    final ids = live;
    switch (roll) {
      case < 25:
        create();
      case < 45 when ids.isNotEmpty:
        edit(ids[random.nextInt(ids.length)]);
      case < 60 when ids.isNotEmpty:
        move(ids[random.nextInt(ids.length)]);
      case < 70 when ids.isNotEmpty:
        delete(ids[random.nextInt(ids.length)]);
      case < 78:
        log.add('scroll');
        awaited('a page', workouts.loadMoreHistory(), within: const Duration(seconds: 61));
      case < 88:
        server.offline = !server.offline;
        log.add(server.offline ? 'offline' : 'online');
        if (!server.offline) unawaited(workouts.syncPendingWorkouts());
      case < 94:
        relaunch();
      case _:
        create();
    }
  }

  void create() {
    final id = 'w${rows++}';
    final start = DateTime.utc(2026, 12, 1).add(Duration(hours: rows));
    final k = bump(id);
    final workout = _workout(
      id,
      name: '$id v$k',
      start: start,
      end: start.add(Duration(hours: 1, minutes: k)),
    );
    names[id] = workout.name!;
    ends[id] = workout.end!;
    starts[id] = start;
    log.add('create $id v$k');
    awaited('a log', workouts.logWorkout(workout), within: const Duration(seconds: 1));
  }

  void edit(String id) {
    final held = workouts.lookup(id);
    if (held == null) return;
    final k = bump(id);
    final copy = Workout.fromJson(held.toMap())
      ..name = '$id v$k'
      ..end = starts[id]!.add(Duration(hours: 1, minutes: k));
    names[id] = copy.name!;
    ends[id] = copy.end!;
    log.add('edit $id v$k');
    awaited('an edit', workouts.editWorkout(copy), within: const Duration(seconds: 1));
  }

  void move(String id) {
    if (workouts.lookup(id) == null) return;
    final k = bump(id);
    final end = starts[id]!.add(Duration(hours: 1, minutes: k));
    ends[id] = end;
    log.add('move $id v$k');
    awaited('a move', workouts.editWorkoutTimes(id, end: end), within: const Duration(seconds: 61));
  }

  void delete(String id) {
    deleted.add(id);
    log.add('delete $id');
    awaited('a delete', workouts.deleteWorkout(id), within: const Duration(seconds: 1));
  }

  void check() {
    String why(String what) =>
        'seed $seed: $what\n${log.join('\n')}\n${server.events.join('\n')}\nmirror: ${[for (final e in mirror.rows.values) '${e.name} synced ${e.synced} end ${e.end}'].join(', ')}\ndevice: ${[for (final id in names.keys) '${workouts.lookup(id)?.name} ${workouts.lookup(id)?.end}'].join(', ')}';
    expect(server.disorder, isEmpty, reason: why('writes reached the server out of order'));
    expect(server.cameBack, isEmpty, reason: why('a delete came back'));
    for (final id in names.keys) {
      final there = server.rows[id];
      final here = workouts.lookup(id);
      final kept = mirror.rows[id];
      if (deleted.contains(id)) {
        expect(there, isNull, reason: why('$id deleted, still on the server'));
        expect(here, isNull, reason: why('$id deleted, still on the device'));
        expect(kept, isNull, reason: why('$id deleted, still in the mirror'));
        continue;
      }
      expect(there?.name, names[id], reason: why("the server lacks $id's last name"));
      expect(there?.end, ends[id], reason: why("the server lacks $id's last end"));
      expect(here?.name, names[id], reason: why("the device lacks $id's last name"));
      expect(here?.end, ends[id], reason: why("the device lacks $id's last end"));
      expect(kept?.name, names[id], reason: why("the mirror lacks $id's last name"));
      expect(kept?.synced, isTrue, reason: why('$id left unsent'));
    }
  }
}

Workout _workout(String id, {required String name, required DateTime start, required DateTime end}) {
  final bench = Exercise.fromJson({'id': 'bench', 'name': 'Bench Press', 'category': 'Barbell', 'target': 'Chest'});
  final workout = Workout.fromJson({
    'id': id,
    'name': name,
    'start': start.toIso8601String(),
    'end': start.add(const Duration(minutes: 1)).toIso8601String(),
  })..add(bench);
  workout.first.first
    ..setMeasurements(weight: 20, reps: 10)
    ..isCompleted = true;
  workout.end = end;
  return workout;
}

/// A copy, as a wire or a store makes one.
Workout _copy(Workout workout, {bool? synced}) {
  return Workout.fromJson({...workout.toMap(), 'synced': synced ?? workout.synced});
}

/// The version a row's write carries: in its name for a whole write, in its
/// end for a move of its times.
int? _versionOf(String? name) => switch (name?.split(' v')) {
  [_, final version] => int.tryParse(version),
  _ => null,
};

/// The server, in memory, behind a network that answers fast, slowly (past
/// the worker's deadline), not at all (the HTTP layer's timeout, the request
/// read or not), or with a failure.
class _Server implements RemoteWorkoutService {
  new(this.random, this.log);

  final Random random;
  final List<String> log;
  final rows = <String, Workout>{};
  final gone = <String>{};
  final events = <String>[];
  final disorder = <String>[];
  final cameBack = <String>[];

  /// Each row's last version applied, by name and by end.
  final _named = <String, int>{};
  final _ended = <String, DateTime>{};

  bool offline = false;

  /// Every request answered at once: the network back for good.
  bool calm = false;

  _Answer _pick() {
    if (calm) return .fast;
    return switch (random.nextInt(100)) {
      < 55 => .fast,
      < 75 => .slow,
      < 88 => .lost,
      _ => .failing,
    };
  }

  /// The requests out, each to be read by the server or never: a relaunch
  /// settles every one at once ([cut]).
  final _out = <void Function(bool read)>{};

  /// The app killed: each request out was read by the server, or is lost.
  void cut() {
    for (final settle in [..._out]) {
      settle(random.nextBool());
    }
  }

  /// [apply], the server's handling, as the network carries it.
  Future<T> _request<T>(String what, T Function() apply) async {
    if (offline) throw Exception('Connection failed');
    final answer = _pick();
    if (answer == .fast) return apply();
    if (answer == .failing) {
      events.add('$what: 503');
      throw const ServerFailed(503);
    }
    // read by the server at some point before its answer, or never
    final read = answer == .slow || random.nextBool();
    T? result;
    Object? failure;
    var settled = false;
    void settle(bool reads) {
      if (settled) return;
      settled = true;
      _out.remove(settle);
      if (!reads) return;
      try {
        result = apply();
      } catch (error) {
        failure = error;
      }
    }

    _out.add(settle);
    switch (answer) {
      case .slow:
        await Future<void>.delayed(Duration(seconds: 31 + random.nextInt(25)));
        final cut = settled;
        settle(true);
        if (cut) throw Exception('Connection closed');
        if (failure case final Object error) throw error;
        return result as T;
      case _:
        await Future<void>.delayed(Duration(seconds: random.nextInt(55)));
        settle(read);
        await Future<void>.delayed(const Duration(seconds: 5));
        events.add('$what: lost (${read ? 'read' : 'unread'})');
        throw TimeoutException('aborted');
    }
  }

  void _take(Workout workout, String how) {
    final id = workout.id;
    if (gone.contains(id)) cameBack.add('$how $id after its delete');
    final version = _versionOf(workout.name);
    if (version != null && version < (_named[id] ?? 0)) {
      disorder.add('$how $id v$version after v${_named[id]}');
    }
    if (workout.end case final DateTime end when _ended[id] != null && end.isBefore(_ended[id]!)) {
      disorder.add('$how $id end $end after ${_ended[id]}');
    }
    if (version != null) _named[id] = max(version, _named[id] ?? 0);
    if (workout.end case final DateTime end) _ended[id] = end;
    rows[id] = _copy(workout, synced: true);
    events.add('$how ${workout.name} end ${workout.end}');
  }

  @override
  Future<Workout> saveWorkout(Workout workout) {
    final sent = _copy(workout);
    return _request('save ${sent.id}', () {
      _take(sent, 'save');
      return _copy(rows[sent.id]!, synced: true);
    });
  }

  @override
  Future<Workout> editWorkout(Workout updated) {
    final sent = _copy(updated);
    return _request('edit ${sent.id}', () {
      _take(sent, 'edit');
      return _copy(rows[sent.id]!, synced: true);
    });
  }

  @override
  Future<Workout> patchWorkout(String workoutId, {DateTime? start, DateTime? end, String? name}) {
    return _request('patch $workoutId', () {
      final held = rows[workoutId];
      if (held == null) throw const ServerFailed(404);
      final moved = _copy(held)
        ..start = start ?? held.start
        ..end = end ?? held.end;
      _take(moved, 'patch');
      return _copy(rows[workoutId]!, synced: true);
    });
  }

  @override
  Future<bool> deleteWorkout(String workoutId) {
    return _request('delete $workoutId', () {
      rows.remove(workoutId);
      gone.add(workoutId);
      events.add('delete $workoutId');
      return true;
    });
  }

  @override
  Future<Iterable<Workout>?> getWorkouts(String userId, {int? pageSize, String? since}) {
    return _request('page after $since', () {
      final all = rows.values.toList()..sort((a, b) => b.start.compareTo(a.start));
      final from = switch (since) {
        null => 0,
        final String id => all.indexWhere((each) => each.id == id) + 1,
      };
      final size = pageSize ?? 20;
      final items = all.skip(from).take(size).map((each) => _copy(each, synced: true)).toList();
      return Page(items: items, hasMore: from + size < all.length);
    });
  }

  @override
  Future<Workout> getTargetWorkout({
    required String requesterId,
    required String targetUserId,
    required String workoutId,
  }) {
    return _request('get $workoutId', () {
      final held = rows[workoutId];
      if (held == null) throw const ServerFailed(404);
      return _copy(held, synced: true);
    });
  }

  @override
  Future<ProgressGalleryResponse> getWorkoutGallery({String? cursor, String? userId}) async {
    return ProgressGalleryResponse(images: []);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

/// The device's store, which outlives a relaunch: its rows, synced or owed,
/// and the deletes it owes.
class _Mirror implements WorkoutService, LocalOwedWorkoutService {
  final rows = <String, Workout>{};
  final deletes = <String>{};

  @override
  Future<void> storeWorkoutHistory(Iterable<Workout> history, String userId) async {
    for (final each in history) {
      rows[each.id] = _copy(each, synced: true);
    }
  }

  @override
  Future<Iterable<Workout>?> getWorkoutHistory(String userId) async {
    return [for (final each in rows.values) _copy(each)];
  }

  @override
  Future<Workout?> getWorkout(String? userId, String workoutId) async => switch (rows[workoutId]) {
    final Workout held => _copy(held),
    null => null,
  };

  @override
  Future<void> deleteWorkout(String workoutId) async => rows.remove(workoutId);

  @override
  Future<void> finishWorkout(Workout workout, String userId) async => rows[workout.id] = _copy(workout, synced: false);

  @override
  Future<Workout?> getActiveWorkout(String? userId) async => null;

  @override
  Future<ProgressGalleryResponse> getWorkoutGallery({String? cursor, String? userId}) async {
    return ProgressGalleryResponse(images: []);
  }

  @override
  Future<Set<String>> unsentWorkouts(String userId) async => {
    for (final each in rows.values)
      if (!each.synced) each.id,
  };

  @override
  Future<void> oweWorkoutEdit(Workout workout, String userId) async => rows[workout.id] = _copy(workout, synced: false);

  @override
  Future<void> oweWorkoutDelete(String workoutId, String userId) async => deletes.add(workoutId);

  @override
  Future<void> settleWorkoutDelete(String workoutId, String userId) async => deletes.remove(workoutId);

  @override
  Future<Set<String>> owedWorkoutDeletes(String userId) async => {...deletes};

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

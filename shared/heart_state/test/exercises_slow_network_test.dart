import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/src/exercises.dart';
import 'package:heart_state/src/sync_worker.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'test_utils.dart';

/// One person, one device, a slow and flaky network (#917): random runs of
/// what they do with their own exercises (make one, rename it, archive and
/// unarchive it, pin a note on it, relaunch, lose and find the network)
/// against the real [Exercises] and its worker, a server in memory, and a
/// mirror that outlives a relaunch. Another device of the account deletes
/// one now and then, as a move of its history does (#948). After each run, the server and the
/// device hold the user's last word on every exercise and pin, the device
/// holds none the other deleted, no row's writes reached the server out of
/// order, nothing is left owed, and nothing the screen waits on hung.
///
/// The seeds below run in CI. `SEEDS=5000` (and `FROM=`) runs a long local
/// sweep; a seed it fails on becomes one of the fixed seeds.
void main() {
  // and the seeds a long run failed on, each named for what it found: run
  // with no other device, as they were found
  final found = [
    // a resend past its deadline sent an edit while the create's own was out
    1171,
    // a pass over the owed pins sent one while that pin's own send was out
    1406,
    // a resend past its deadline sent an edit while the row's edit job was out
    1725,
    // a row held twice by one job left busy for good (a draft of the fix)
    1237,
  ];
  final sweep = int.tryParse(Platform.environment['SEEDS'] ?? '');
  final from = int.tryParse(Platform.environment['FROM'] ?? '') ?? 1000;
  final seeds = switch (sweep) {
    final int count => List<int>.generate(count, (index) => from + index),
    null => List<int>.generate(40, (index) => index + 1),
  };

  for (final seed in seeds) {
    test('seed $seed', () => _Run(seed).play());
  }
  if (sweep == null) {
    for (final seed in found) {
      test('seed $seed, one device', () => _Run(seed, elsewhere: false).play());
    }
  }
}

/// How the network answers one request.
enum _Answer { fast, slow, lost, failing }

class _Run {
  new(this.seed, {this.elsewhere = true}) : random = Random(seed), other = Random(seed * 7919 + 1);

  final int seed;
  final Random random;

  /// Whether another device of the account deletes exercises (#948), drawn
  /// from [other], so a run without it is the run it always was.
  final bool elsewhere;
  final Random other;

  /// The exercises the other device deleted.
  final deleted = <String>{};
  final log = <String>[];

  late final _Server server = _Server(random);
  final mirror = _Mirror();
  late final _Notes notes = _Notes(server);
  late final _OwnLists lists = _OwnLists(server, mirror, notes);
  final library = MockExerciseLibraryService();
  final catalog = MockLocalCatalogService();
  final preferences = MockRemoteExercisePreferenceService();
  late Exercises exercises;
  late FakeAsync clock;

  /// Per exercise: the user's last word, as the run made it.
  final names = <String, String>{};
  final archived = <String, bool>{};
  final pins = <String, String?>{};
  final versions = <String, int>{};
  int rows = 0;

  void play() {
    // the account's pins, as the server holds them
    when(preferences.getExercisePreferences()).thenAnswer(
      (_) => server.request('preferences', () {
        return [
          for (final MapEntry(key: id, value: note) in server.pins.entries)
            if (note != null) ExercisePreference(exerciseId: id, note: note),
        ];
      }),
    );
    when(library.getLibrary(cached: anyNamed('cached'))).thenAnswer(
      (_) async =>
          ((exercises: <Exercise>[], glossary: SearchGlossary.empty()), (version: 'v', locale: 'en', etag: null)),
    );
    when(catalog.getCatalogStamp()).thenAnswer((_) async => null);
    when(catalog.getSearchGlossary()).thenAnswer((_) async => null);
    when(catalog.storeCatalog(any, stamp: anyNamed('stamp'), glossary: anyNamed('glossary'))).thenAnswer((_) async {});

    fakeAsync((async) {
      clock = async;
      launch();
      final steps = 8 + random.nextInt(25);
      for (var step = 0; step < steps; step++) {
        act();
        if (elsewhere && other.nextInt(8) == 0) deleteElsewhere();
        async.elapse(Duration(seconds: random.nextInt(40)));
      }
      server
        ..offline = false
        ..calm = true;
      log.add('online, calm');
      if (random.nextBool()) relaunch();
      for (var round = 0; round < 4; round++) {
        sync();
        async.elapse(const Duration(minutes: 10));
      }
      check();
      exercises.dispose();
    });
  }

  void sync() {
    unawaited(exercises.sendOwedCreates().then<void>((_) {}, onError: (_) {}));
    unawaited(exercises.resume().then<void>((_) {}, onError: (_) {}));
  }

  void launch() {
    exercises = Exercises(
      remoteService: server,
      service: mirror,
      libraryService: library,
      catalogService: catalog,
      preferenceService: preferences,
      noteService: notes,
      pendingService: mirror,
      replayService: server,
      unitService: mirror,
      listService: lists,
      remote: testAccess(),
      onError: (_, {stacktrace}) {},
      worker: SyncWorker(clock: () => clock.elapsed),
      // the run's own: a resume reads the list at most once a minute
      clock: () => DateTime.utc(2027).add(clock.elapsed),
    )..userId = 'u1';
    awaited('launch', exercises.init(), within: const Duration(seconds: 65));
  }

  void relaunch() {
    log.add('relaunch');
    server.cut();
    exercises.dispose();
    launch();
  }

  /// [future], the device's own answer: [within] it, or the screen hangs.
  void awaited(String what, Future<Object?> future, {required Duration within}) {
    var done = false;
    unawaited(future.then((_) => done = true, onError: (Object error) => done = true));
    clock.elapse(within);
    if (!done) fail('seed $seed: $what never answered within $within\n${log.join('\n')}');
  }

  int bump(String id) => versions[id] = (versions[id] ?? 0) + 1;

  void act() {
    final ids = names.keys.toList();
    String pick() => ids[random.nextInt(ids.length)];
    switch (random.nextInt(100)) {
      case < 25:
        create();
      case < 45 when ids.isNotEmpty:
        rename(pick());
      case < 55 when ids.isNotEmpty:
        archive(pick());
      case < 70 when ids.isNotEmpty:
        pin(pick());
      case < 82:
        server.offline = !server.offline;
        log.add(server.offline ? 'offline' : 'online');
        if (!server.offline) sync();
      case < 90:
        relaunch();
      case _:
        create();
    }
  }

  void create() {
    final id = 'own-${rows++}';
    final k = bump(id);
    final exercise = Exercise.fromJson({
      'id': id,
      'name': '$id v$k',
      'category': 'Machine',
      'target': 'Chest',
      'own': 1,
    });
    names[id] = exercise.name;
    archived[id] = false;
    log.add('create $id v$k');
    awaited('a make', exercises.makeExercise(exercise), within: const Duration(seconds: 1));
  }

  void rename(String id) {
    final held = exercises.lookup(id);
    if (held == null) return;
    final k = bump(id);
    names[id] = '$id v$k';
    log.add('rename $id v$k');
    awaited('an edit', exercises.editExercise(held.renamed(names[id]!)), within: const Duration(seconds: 1));
  }

  void archive(String id) {
    final held = exercises.lookup(id);
    if (held == null) return;
    final to = !(archived[id] ?? false);
    archived[id] = to;
    log.add('${to ? 'archive' : 'unarchive'} $id');
    final change = switch (to) {
      true => exercises.archive(held),
      false => exercises.unarchive(held),
    };
    awaited('an archive', change, within: const Duration(seconds: 1));
  }

  void pin(String id) {
    final k = bump(id);
    final note = switch (random.nextInt(4)) {
      0 => null,
      _ => 'pin $k',
    };
    pins[id] = note;
    log.add('pin $id ${note ?? 'cleared'}');
    awaited('a pin', exercises.setNote(id, note), within: const Duration(seconds: 1));
  }

  /// Another device moves an exercise's history onto another, which deletes
  /// it there (#948): one the device holds as landed, its create answered.
  /// One whose create the device still owes, the server having it or not,
  /// is no other device's to see yet.
  void deleteElsewhere() {
    final landed = [
      for (final id in server.rows.keys)
        if (switch (mirror.marks[id]) {
          PendingExerciseEdit.created || PendingExerciseEdit.refused => false,
          _ => true,
        })
          id,
    ];
    if (landed.isEmpty) return;
    final id = landed[other.nextInt(landed.length)];
    server.delete(id);
    deleted.add(id);
    names.remove(id);
    archived.remove(id);
    pins.remove(id);
    log.add('deleted elsewhere $id');
  }

  void check() {
    String why(String what) =>
        'seed $seed: $what\n${log.join('\n')}\n${server.events.join('\n')}\n'
        'marks: ${mirror.marks}\nnotes owed: ${notes.owing}';
    expect(server.disorder, isEmpty, reason: why('writes reached the server out of order'));
    for (final id in names.keys) {
      final there = server.rows[id];
      final here = exercises.lookup(id);
      expect(there?.name, names[id], reason: why("the server lacks $id's last name"));
      expect(there?.isArchived, archived[id], reason: why("the server lacks $id's last archive"));
      expect(here?.name, names[id], reason: why("the device lacks $id's last name"));
      expect(here?.isArchived, archived[id], reason: why("the device lacks $id's last archive"));
      expect(mirror.rows[id]?.name, names[id], reason: why("the mirror lacks $id's last name"));
    }
    for (final MapEntry(key: id, value: note) in pins.entries) {
      expect(server.pins[id], note, reason: why("the server lacks $id's last pin"));
      expect(exercises.noteFor(id), note, reason: why("the device lacks $id's last pin"));
    }
    for (final id in deleted) {
      expect(server.rows[id], isNull, reason: why('the server has $id back, deleted elsewhere'));
      expect(exercises.lookup(id), isNull, reason: why('the device still holds $id, deleted elsewhere'));
      expect(mirror.rows[id], isNull, reason: why('the mirror still holds $id, deleted elsewhere'));
    }
    expect(mirror.marks, isEmpty, reason: why('an edit left owed'));
    expect(notes.owing, isEmpty, reason: why('a pin left owed'));
  }
}

int? _versionOf(String name) => switch (name.split(' v')) {
  [_, final version] => int.tryParse(version),
  _ => null,
};

Exercise _copy(Exercise exercise) => Exercise.fromJson(exercise.toMap());

/// The server, in memory, behind a network that answers fast, slowly (past
/// the worker's deadline), not at all (the HTTP layer's timeout, the request
/// read or not), or with a failure.
class _Server implements RemoteExerciseService, RemoteExerciseReplayService {
  new(this.random);

  final Random random;
  final rows = <String, Exercise>{};
  final pins = <String, String?>{};
  final events = <String>[];
  final disorder = <String>[];
  final _named = <String, int>{};

  /// Deleted by another device (#948): never made again under its id.
  final gone = <String>{};
  bool offline = false;
  bool calm = false;

  final _out = <void Function(bool read)>{};

  void cut() {
    for (final settle in [..._out]) {
      settle(random.nextBool());
    }
  }

  _Answer _pick() {
    if (calm) return .fast;
    return switch (random.nextInt(100)) {
      < 55 => .fast,
      < 75 => .slow,
      < 88 => .lost,
      _ => .failing,
    };
  }

  Future<T> request<T>(String what, T Function() apply) async {
    if (offline) throw Exception('Connection failed');
    final answer = _pick();
    if (answer == .fast) return apply();
    if (answer == .failing) {
      events.add('$what: 503');
      throw const ServerFailed(503);
    }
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
    if (answer == .slow) {
      await Future<void>.delayed(Duration(seconds: 31 + random.nextInt(25)));
      final cut = settled;
      settle(true);
      if (cut) throw Exception('Connection closed');
      if (failure case final Object error) throw error;
      return result as T;
    }
    await Future<void>.delayed(Duration(seconds: random.nextInt(55)));
    settle(read);
    await Future<void>.delayed(const Duration(seconds: 5));
    events.add('$what: lost (${read ? 'read' : 'unread'})');
    throw TimeoutException('aborted');
  }

  void _take(Exercise exercise, String how) {
    final id = exercise.id;
    final version = _versionOf(exercise.name);
    if (version != null && version < (_named[id] ?? 0)) disorder.add('$how $id v$version after v${_named[id]}');
    if (version != null) _named[id] = max(version, _named[id] ?? 0);
    rows[id] = _copy(exercise);
    events.add('$how ${exercise.name} archived ${exercise.isArchived}');
  }

  void delete(String id) {
    rows.remove(id);
    pins.remove(id);
    gone.add(id);
    events.add('deleted elsewhere $id');
  }

  @override
  Future<({Exercise row, bool created})> replayExercise(Exercise exercise) {
    final sent = _copy(exercise);
    return request('replay ${sent.id}', () {
      if (gone.contains(sent.id)) throw const ServerFailed(404);
      final created = !rows.containsKey(sent.id);
      if (created) _take(sent, 'create');
      return (row: _copy(rows[sent.id]!), created: created);
    });
  }

  @override
  Future<Exercise> makeExercise(Exercise exercise) {
    final sent = _copy(exercise);
    return request('make ${sent.id}', () {
      if (gone.contains(sent.id)) throw const ServerFailed(404);
      if (!rows.containsKey(sent.id)) _take(sent, 'make');
      return _copy(rows[sent.id]!);
    });
  }

  @override
  Future<Exercise> editExercise(Exercise exercise) {
    final sent = _copy(exercise);
    return request('edit ${sent.id}', () {
      if (!rows.containsKey(sent.id)) throw const ServerFailed(404);
      _take(sent, 'edit');
      return _copy(rows[sent.id]!);
    });
  }

  @override
  Future<Iterable<Exercise>> getOwnExercises() {
    return request('own', () => [for (final each in rows.values) _copy(each)]);
  }

  @override
  Future<Iterable<Exercise>> getExercises() async => const [];

  @override
  Future<void> saveUnitPreference(String exerciseId, MeasurementUnit unit) => request('unit', () {});

  @override
  Future<void> deleteUnitPreference(String exerciseId) => request('unit', () {});

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

/// The pins: the device's own, the ones it owes, and the send of each to
/// the server.
class _Notes implements ExerciseNoteService {
  new(this.server);

  final _Server server;
  final values = <String, String>{};
  final owing = <String, String?>{};

  @override
  Future<Map<String, String>> read(String userId) async => Map.of(values);

  @override
  Future<void> store(String exerciseId, String userId, String? note, {bool pending = false, bool owed = false}) async {
    if (owed) {
      owing[exerciseId] = note;
    } else {
      owing.remove(exerciseId);
    }
    switch (note) {
      case String text:
        values[exerciseId] = text;
      case null:
        values.remove(exerciseId);
    }
  }

  @override
  Future<void> sync(String exerciseId, String? note) {
    return server.request('pin $exerciseId', () {
      if (server.gone.contains(exerciseId)) throw const ServerFailed(404);
      server.pins[exerciseId] = note;
      server.events.add('pin $exerciseId $note');
    });
  }

  @override
  Future<Map<String, String?>> owed(String userId) async => Map.of(owing);

  @override
  Future<void> settle(String exerciseId, String userId) async => owing.remove(exerciseId);
}

/// The device's store, which outlives a relaunch: its own exercises, the
/// marks of what it owes, the names it numbered, and the units owed.
class _Mirror implements ExerciseService, PendingExerciseEditService, OwedUnitService {
  final rows = <String, Exercise>{};
  final marks = <String, PendingExerciseEdit>{};
  final numberedAt = <String, String>{};
  final units = <String>{};

  /// The own exercises seen on the account (#948).
  final landed = <String>{};

  @override
  Future<(DateTime?, Iterable<Exercise>)> getExercises({String? userId}) async {
    return (null, [for (final each in rows.values) _copy(each)]);
  }

  @override
  Future<void> storeExercises(Iterable<Exercise> exercises, {String? userId}) async {
    for (final each in exercises) {
      if (each.isMine) rows[each.id] = _copy(each);
    }
  }

  @override
  Future<Map<String, MeasurementUnit>> getExerciseUnits(String userId) async => {};

  @override
  Future<void> setExerciseUnit({
    required String exerciseName,
    required String userId,
    required MeasurementUnit? unit,
  }) async {}

  @override
  Future<Map<ExerciseId, PendingExerciseEdit>> read(String userId) async => Map.of(marks);

  @override
  Future<void> mark(ExerciseId exerciseId, String userId, PendingExerciseEdit? edit) async {
    switch (edit) {
      case final PendingExerciseEdit edit:
        marks[exerciseId] = edit;
      case null:
        marks.remove(exerciseId);
    }
  }

  @override
  Future<void> made(Exercise exercise, String userId, {bool unnumbered = false}) async {
    if (unnumbered) numberedAt.remove(exercise.id);
    rows[exercise.id] = _copy(exercise.copyWith(isMine: true));
    marks[exercise.id] = .created;
  }

  @override
  Future<Map<ExerciseId, String>> numbered(String userId) async => Map.of(numberedAt);

  @override
  Future<void> numberedFrom(ExerciseId exerciseId, String userId, String? base) async {
    switch (base) {
      case final String base:
        numberedAt[exerciseId] = base;
      case null:
        numberedAt.remove(exerciseId);
    }
  }

  @override
  Future<void> numberedAs(Exercise exercise, String userId, String base) async {
    rows[exercise.id] = _copy(exercise.copyWith(isMine: true));
    numberedAt[exercise.id] = base;
  }

  @override
  Future<Set<String>> owed(String userId) async => {...units};

  @override
  Future<void> owe(String exerciseId, String userId, {required bool owed}) async {
    if (owed) {
      units.add(exerciseId);
    } else {
      units.remove(exerciseId);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

/// The account's list as the app reads it whole, and the mirror's letting go
/// of what it lacks (#948): the row, its mark, its number, its unit and pin.
class _OwnLists implements OwnExerciseListService {
  new(this.server, this.mirror, this.notes);

  final _Server server;
  final _Mirror mirror;
  final _Notes notes;

  @override
  Future<({Iterable<Exercise> exercises, Set<String>? listed})> read() {
    return server.request('own', () {
      final exercises = [for (final each in server.rows.values) _copy(each)];
      return (exercises: exercises, listed: {for (final each in exercises) each.id});
    });
  }

  @override
  Future<Set<String>> landed(String userId) async => {...mirror.landed};

  @override
  Future<void> sawLanded(Iterable<String> exerciseIds, String userId) async => mirror.landed.addAll(exerciseIds);

  @override
  Future<void> letGo(Iterable<String> exerciseIds, String userId) async {
    for (final id in exerciseIds) {
      mirror.landed.remove(id);
      mirror.rows.remove(id);
      mirror.marks.remove(id);
      mirror.numberedAt.remove(id);
      mirror.units.remove(id);
      notes.values.remove(id);
      notes.owing.remove(id);
    }
  }
}

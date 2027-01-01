import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'note_service_fake.dart';
import 'test_utils.dart';

/// What the device owes the server, end to end (#917): the real notifiers,
/// wired as the app wires them, against a server that goes away and comes
/// back. It grows a case with each piece of what is owed.
void main() {
  const uid = 'u1';
  final offline = Exception('Connection failed');
  late _World world;

  setUp(() => world = _World(uid, offline));
  // its workers' timers end with the test
  tearDown(() {
    world.workouts.dispose();
    world.exercises.dispose();
  });

  Exercise exercise(String id, String name) {
    return Exercise.fromJson({'id': id, 'name': name, 'category': 'Machine', 'target': 'Chest', 'own': 1});
  }

  Workout workoutOf(Exercise lift) {
    final workout = Workout(name: 'Push')
      ..start = DateTime.utc(2026, 12, 1, 9)
      ..add(lift);
    workout.first.first
      ..setMeasurements(weight: 20, reps: 10)
      ..isCompleted = true;
    workout.end = DateTime.utc(2026, 12, 1, 10);
    return workout;
  }

  test('a workout finished offline goes up when the server is back', () async {
    world.goOffline();
    final done = await world.workouts.logWorkout(workoutOf(_library()));
    await world.settle();
    expect(world.sent, isEmpty);

    world.goOnline();
    await world.workouts.syncPendingWorkouts();
    await world.settle();

    expect(world.sent, ['workout ${done.id}']);
    expect(world.workouts.lookup(done.id)?.synced, isTrue);
  });

  test('a name the account already has: the device numbers its own, sends it, and what names it follows', () async {
    world.takenNames.add('Cable Fly');
    final fly = exercise('own-fly', 'Cable Fly');

    await world.exercises.makeExercise(fly);
    final done = await world.workouts.logWorkout(workoutOf(fly));
    await world.settle();

    expect(world.exercises.lookup('own-fly')?.name, 'Cable Fly (2)');
    expect(world.renamed, [('Cable Fly', 'Cable Fly (2)')]);
    expect(world.sent, ['exercise Cable Fly (2)', 'workout ${done.id}']);
  });

  test(
    'an exercise the server refuses stays on the device, what names it stays owed, and both go once it is fixed',
    () async {
      world.refuseExercises = true;
      final fly = exercise('own-fly', 'Cable Fly');

      await world.exercises.makeExercise(fly);
      final done = await world.workouts.logWorkout(workoutOf(fly));
      await world.settle();

      expect(world.exercises.lookup('own-fly'), isNotNull);
      expect(world.refused, ['own-fly']);
      // the user's: held on the device, never refused for the exercise's sake
      expect(world.sent, isEmpty);

      world.refuseExercises = false;
      await world.exercises.editExercise(fly.renamed('Cable Flye'));
      await world.settle();

      expect(world.sent, ['exercise Cable Flye', 'workout ${done.id}']);
    },
  );

  test('a pin on an exercise made offline goes up after the exercise', () async {
    world.goOffline();
    final fly = exercise('own-fly', 'Cable Fly');
    await world.exercises.makeExercise(fly);
    await world.exercises.setNote('own-fly', 'Squeeze');
    await world.settle();

    world.goOnline();
    await world.exercises.sendOwedCreates();
    await world.settle();

    expect(world.sent, ['exercise Cable Fly']);
    expect(world.notes.sent, [('own-fly', 'Squeeze')]);
    expect(world.notes.owing, isEmpty);
  });

  test('a launch with the server gone settles its catalog and its own leg without waiting on what it owes', () async {
    world.hang();
    when(world.localExercises.getExercises(userId: uid)).thenAnswer(
      (_) async => (null, [exercise('own-1', 'Owed 1'), exercise('own-2', 'Owed 2'), _library()]),
    );
    world.pending.marked[uid] = {'own-1': PendingExerciseEdit.created, 'own-2': PendingExerciseEdit.created};
    world.notes.owing.addAll({'own-1': 'a', 'own-2': 'b', 'pin-3': 'c'});

    world.exercises.isInitialized = false;
    await world.exercises.init().timeout(const Duration(seconds: 2));
    await world.exercises.refreshing?.timeout(const Duration(seconds: 2));

    expect(world.exercises.isInitialized, isTrue);
  });
}

Exercise _library() =>
    Exercise.fromJson({'id': 'bench', 'name': 'Bench Press', 'category': 'Barbell', 'target': 'Chest'});

/// The notifiers, wired as the app wires them (#917), and the server they
/// talk to.
class _World {
  final String uid;
  final Object offlineError;
  final access = RemoteAccess();
  final localExercises = MockExerciseService();
  final remoteExercises = MockRemoteExerciseService();
  final library = MockExerciseLibraryService();
  final catalog = MockLocalCatalogService();
  final preferences = MockRemoteExercisePreferenceService();
  final pending = _Pending();
  final notes = NoteStore();
  final localWorkouts = MockWorkoutService();
  final remoteWorkouts = MockRemoteWorkoutService();

  late final Exercises exercises;
  late final Workouts workouts;

  /// What reached the server, in order.
  final sent = <String>[];
  final renamed = <(String, String)>[];
  final refused = <String>[];
  final takenNames = <String>{};
  bool refuseExercises = false;
  bool _offline = false;
  bool _hangs = false;

  new(this.uid, this.offlineError) {
    Future<T> answer<T>(T Function() row, String said) async {
      if (_hangs) return Completer<T>().future;
      if (_offline) throw offlineError;
      sent.add(said);
      return row();
    }

    when(localExercises.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [_library()]));
    when(library.getLibrary(cached: anyNamed('cached'))).thenAnswer(
      (_) async =>
          ((exercises: [_library()], glossary: SearchGlossary.empty()), (version: 'run-1', locale: 'en', etag: null)),
    );
    when(preferences.getExercisePreferences()).thenAnswer((_) async => <ExercisePreference>[]);
    // the account's list answers: what hangs is what the device owes
    when(remoteExercises.getOwnExercises()).thenAnswer((_) async {
      if (_offline) throw offlineError;
      return <Exercise>[];
    });
    when(remoteExercises.makeExercise(any)).thenAnswer((i) async {
      final made = i.positionalArguments.first as Exercise;
      if (_hangs) return Completer<Exercise>().future;
      if (_offline) throw offlineError;
      if (refuseExercises) throw refusedAs({'code': 'invalid_category'});
      if (takenNames.contains(made.name)) return Exercise.fromJson({...made.toMap(), 'id': 'theirs-${made.name}'});
      sent.add('exercise ${made.name}');
      return made;
    });
    when(remoteWorkouts.saveWorkout(any)).thenAnswer((i) {
      final workout = i.positionalArguments.first as Workout;
      final names = {for (final each in workout) each.exercise.id};
      // the server refuses a workout naming an exercise it lacks
      if (!_offline && !_hangs && refused.any(names.contains)) {
        sent.add('workout ${workout.id}');
        throw refusedAs({'code': 'unknown_exercise'}, status: 404);
      }
      return answer(() => Workout.fromJson({...workout.toMap(), 'synced': true}), 'workout ${workout.id}');
    });
    when(localWorkouts.getWorkoutHistory(any)).thenAnswer((_) async => <Workout>[]);
    when(localWorkouts.getWorkout(any, any)).thenAnswer((_) async => null);
    exercises =
        Exercises(
            remoteService: remoteExercises,
            remote: access,
            service: localExercises,
            libraryService: library,
            catalogService: catalog,
            preferenceService: preferences,
            pendingService: pending,
            noteService: notes,
          )
          ..userId = uid
          ..isInitialized = true
          ..numbered = ((name, number) => '$name ($number)')
          ..onCreateRenamed = ((exercise, {required from}) {
            renamed.add((from, exercise.name));
            return true;
          })
          ..onCreateRefused = ((exercise) {
            refused.add(exercise.id);
            return true;
          });
    workouts = Workouts(service: localWorkouts, remoteService: remoteWorkouts, remote: access)..userId = uid;
    // as the app wires them: what names an owed thing waits for it, and one
    // signal sends what waited once anything lands
    workouts.namedFirst = exercises.sendOwedCreates;
    exercises.onCreatesLanded = () => unawaited(workouts.syncPendingWorkouts());
  }

  void goOffline() => _offline = true;

  void goOnline() => _offline = false;

  void hang() {
    _hangs = true;
    notes.hangs = true;
  }

  /// Every send behind the device's writes, done.
  Future<void> settle() async {
    for (final _ in Iterable<void>.generate(5)) {
      await exercises.sendOwedCreates();
      await workouts.sending;
      await pumpEventQueue();
    }
  }
}

class _Pending implements PendingExerciseEditService {
  final marked = <String, Map<String, PendingExerciseEdit>>{};

  @override
  Future<Map<String, PendingExerciseEdit>> read(String userId) async => {...?marked[userId]};

  @override
  Future<void> mark(String exerciseId, String userId, PendingExerciseEdit? edit) async {
    final held = marked.putIfAbsent(userId, () => {});
    switch (edit) {
      case final PendingExerciseEdit edit:
        held[exerciseId] = edit;
      case null:
        held.remove(exerciseId);
    }
  }

  /// The exercises kept as made, row and mark together (#917).
  final kept = <Exercise>[];
  final numberedAt = <String, Map<String, String>>{};

  @override
  Future<void> made(Exercise exercise, String userId, {bool unnumbered = false}) async {
    if (unnumbered) numberedAt[userId]?.remove(exercise.id);
    kept.add(exercise);
    await mark(exercise.id, userId, PendingExerciseEdit.created);
  }

  @override
  Future<Map<String, String>> numbered(String userId) async => {...?numberedAt[userId]};

  /// The numbered rows, as kept with the name they were numbered from.
  final numberedRows = <Exercise>[];

  @override
  Future<void> numberedAs(Exercise exercise, String userId, String base) async {
    numberedRows.add(exercise);
    await numberedFrom(exercise.id, userId, base);
  }

  @override
  Future<void> numberedFrom(String exerciseId, String userId, String? base) async {
    final held = numberedAt.putIfAbsent(userId, () => {});
    switch (base) {
      case final String base:
        held[exerciseId] = base;
      case null:
        held.remove(exerciseId);
    }
  }
}

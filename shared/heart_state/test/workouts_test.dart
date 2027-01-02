import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_models/heart_models.dart' as models;
import 'package:heart_state/src/analytics.dart';
import 'package:heart_state/src/owed_workouts.dart';
import 'package:heart_state/src/remote.dart';
import 'package:heart_state/src/workout_feed.dart';
import 'package:heart_state/src/workout_plans.dart';
import 'package:heart_state/src/sync_worker.dart';
import 'package:heart_state/src/workouts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';
import 'package:provider/provider.dart';

import 'mocks.mocks.dart';
import 'test_utils.dart';

/// Every [Workouts] a test builds, let go of as it ends: a worker left
/// running would answer, and call the file's shared mocks, in a later test.
final _alive = <Workouts>[];

Workouts _built(Workouts workouts) {
  _alive.add(workouts);
  return workouts;
}

void main() {
  tearDown(() {
    for (final each in _alive) {
      each.dispose();
    }
    _alive.clear();
  });

  final local = MockWorkoutService();
  final remote = MockRemoteWorkoutService();
  late Workouts sut;
  late ReportedAnalytics reported;

  // simple registry of a couple of real Exercises
  final bench = ex('Bench Press');
  final squat = ex('Squat');
  final press = ex('Overhead Press');

  test('fresh exercises inherit pins; session edits and repeats stay independent', () async {
    final persisted = <(String, String?)>[];
    final notes = {'bench': 'Pause'};
    final state = _built(
      Workouts(
        service: local,
        remoteService: remote,
        noteFor: (id) => notes[id],
        persistNote: (id, note) async {
          persisted.add((id, note));
        },
      ),
    )..userId = 'anon';
    final exercise = Exercise.fromJson({'id': 'bench', 'name': 'Bench', 'category': 'Barbell', 'target': 'Chest'});
    await state.startWorkout(source: .blank, name: 'Push');
    await state.startExercise(exercise);
    final entry = state.activeWorkout!.first;
    expect(entry.note, 'Pause');
    await state.setNote(entry, null);
    expect(notes['bench'], 'Pause');
    expect(persisted, [(entry.id, null)]);
    final repeat = state.activeWorkout!.copy();
    await state.cancelActiveWorkout();
    await state.startWorkout(source: .template, template: repeat);
    expect(state.activeWorkout!.first.note, isNull);
    final template = Workout()..add(exercise);
    await state.cancelActiveWorkout();
    await state.startWorkout(source: .template, template: template, applyPinnedNotes: true);
    expect(state.activeWorkout!.first.note, 'Pause');
  });

  test('the workout note is trimmed, blank clears it, and the device keeps it (#235)', () async {
    final persisted = <(String, String?)>[];
    final state = _built(
      Workouts(
        service: local,
        remoteService: remote,
        persistWorkoutNote: (id, note) async {
          persisted.add((id, note));
        },
      ),
    )..userId = 'anon';
    await state.setWorkoutNote('No workout to hold it');
    expect(persisted, isEmpty);

    await state.startWorkout(source: .blank, name: 'Push');
    final id = state.activeWorkout!.id;
    final probe = ListenerProbe()..attach(state);
    await state.setWorkoutNote('  Slept badly  ');
    expect(state.activeWorkout!.note, 'Slept badly');
    expect(state.activeWorkout!.toMap()['note'], 'Slept badly');
    await state.setWorkoutNote('   ');
    expect(state.activeWorkout!.note, isNull);
    expect(persisted, [(id, 'Slept badly'), (id, null)]);
    expect(probe.notifications, 2);

    // a thousand code points fit, though the emoji are two UTF-16 units each
    await state.setWorkoutNote('💪' * Workout.maxNoteLength);
    expect(state.activeWorkout!.note, hasLength(Workout.maxNoteLength * 2));
    expect(() => state.setWorkoutNote('a' * (Workout.maxNoteLength + 1)), throwsArgumentError);
    await state.cancelActiveWorkout();
  });

  test('an open slot takes another exercise in its place, with the plan and none of the typing (#349)', () async {
    final state = _built(Workouts(service: local, remoteService: remote))..userId = 'anon';
    final target = SetTarget({.reps: const TargetRange(min: 10, max: 20)}, rir: 2);
    final slot = WorkoutExercise(starter: ExerciseSet(squat, reps: 12, target: target))
      ..rest = 90
      ..superset = 1
      ..pattern = 'squat'
      ..totalReps = const TargetRange(min: 50);
    slot.add(ExerciseSet(squat, setType: .warmup));
    final after = WorkoutExercise(starter: ExerciseSet(press));
    await state.startWorkout(source: .program, template: Workout.fromExercises([slot, after]));

    await state.replaceExercise(slot, bench);

    final [replacement, next] = state.activeWorkout!.toList();
    expect(next, same(after), reason: 'it takes the slot, not the end');
    expect(replacement.exercise, bench);
    expect(replacement.map((set) => set.setType), [SetType.normal, SetType.warmup]);
    expect(replacement.first.target!.toMap(), target.toMap());
    expect(replacement.first.reps, isNull);
    expect((replacement.rest, replacement.superset, replacement.pattern), (90, 1, 'squat'));
    expect(replacement.totalReps, const TargetRange(min: 50));
    verify(local.removeExercise(slot)).called(1);
    verify(local.startExercise(state.activeWorkout!.id, replacement)).called(1);
    verify(local.storeMeasurements(replacement.first)).called(1);

    // a side planned moves across where the new exercise has sides (#624)
    final sided = WorkoutExercise(starter: ExerciseSet(squat, sides: .left));
    state.activeWorkout!.append(sided);
    await state.replaceExercise(sided, bench.copyWith(oneSided: true));
    expect(state.activeWorkout!.last.single.sides, SetSides.left);
    await state.replaceExercise(state.activeWorkout!.last, press);
    expect(state.activeWorkout!.last.single.sides, SetSides.both, reason: 'no sides to speak of there');

    // a slot with a set done holds what was done
    state.markSetAsComplete(replacement, replacement.first);
    await state.replaceExercise(replacement, squat);
    expect(state.activeWorkout!.first, same(replacement));
    await state.cancelActiveWorkout();
  });

  test('a workout cannot start over an active one (#228)', () async {
    final state = _built(Workouts(service: local, remoteService: remote))..userId = 'anon';
    await state.startWorkout(source: .blank, name: 'Push');
    final first = state.activeWorkout!.id;

    expect(() => state.startWorkout(source: .blank, name: 'Pull'), throwsAssertionError);
    expect(state.activeWorkout!.id, first, reason: 'the active workout is not orphaned');

    await state.cancelActiveWorkout();
    verify(local.deleteWorkout(first)).called(1);
    await state.startWorkout(source: .blank, name: 'Pull');
    expect(state.activeWorkout!.name, 'Pull');
  });

  setUp(() {
    when(local.deleteWorkout(any)).thenAnswer((_) async {});
    when(local.startWorkout(any, any)).thenAnswer((_) async {});
    when(local.finishWorkout(any, any)).thenAnswer((_) async {});
    when(local.startExercise(any, any)).thenAnswer((_) async {});
    when(local.removeExercise(any)).thenAnswer((_) async {});
    when(local.addSet(any, any)).thenAnswer((_) async {});
    when(local.removeSet(any)).thenAnswer((_) async {});
    when(local.storeMeasurements(any)).thenAnswer((_) async {});
    when(local.markSetAsComplete(any)).thenAnswer((_) async {});
    when(local.markSetAsIncomplete(any)).thenAnswer((_) async {});
    when(local.getActiveWorkout(any)).thenAnswer((_) async => null);
    when(local.getWorkout(any, any)).thenAnswer((_) async => null);
    when(local.getWorkoutHistory(any)).thenAnswer((_) async => <Workout>[]);
    when(local.storeWorkoutHistory(any, any)).thenAnswer((_) async {});
    when(local.deleteWorkout(any)).thenAnswer((_) async {});
    when(local.updateWorkout(workoutId: anyNamed('workoutId'), name: anyNamed('name'))).thenAnswer((_) async {});

    when(remote.getWorkouts(any, pageSize: anyNamed('pageSize'))).thenAnswer((_) async => <Workout>[]);
    // the launch-time repair pass asks for every stripped workout in the
    // mirror; by default the server has none of them, and a test that is
    // about the repair stubs its own answer
    when(
      remote.getTargetWorkout(
        requesterId: anyNamed('requesterId'),
        targetUserId: anyNamed('targetUserId'),
        workoutId: anyNamed('workoutId'),
      ),
    ).thenThrow(refusedAs({'error': 'not found', 'code': 'not_found'}, status: 404));
    when(remote.saveWorkout(any)).thenAnswer((inv) async => inv.positionalArguments.first as Workout);
    when(remote.editWorkout(any)).thenAnswer((inv) async => inv.positionalArguments.first as Workout);
    when(remote.deleteWorkout(any)).thenAnswer((_) async => true);

    reported = ReportedAnalytics();
    sut =
        _built(
            Workouts(
              service: local,
              remoteService: remote,
              analytics: Analytics(service: reported),
              remote: testAccess(),
            ),
          )
          ..userId = 'u1'
          // as the app wires it: a refused workout is told of
          ..hearsRefusals = true;
  });

  tearDown(() {
    // nothing
  });

  group('Provider helpers', () {
    testWidgets('of(context) returns provided instance', (tester) async {
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: sut,
          child: Builder(
            builder: (context) {
              final got = Workouts.of(context);
              expect(identical(got, sut), isTrue);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
    });

    testWidgets('watch(context) rebuilds on notifyListeners', (tester) async {
      int builds = 0;
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: sut,
          child: Builder(
            builder: (context) {
              // watch triggers rebuilds when sut notifies
              final _ = Workouts.watch(context).hasActiveWorkout;
              builds++;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(builds, 1);

      await sut.startWorkout(source: .blank, name: 'Chest');
      await tester.pump();

      expect(builds, 2); // rebuilt due to notifyListeners in startWorkout
      verify(local.startWorkout(any, 'u1')).called(1);
    });
  });

  group('pointAt()', () {
    test('sets and then clears pointedAtExercise after 300ms, notifies twice', () async {
      final probe = ListenerProbe()..attach(sut);
      final id = bench.name;
      final future = sut.pointAt(id);

      expect(sut.pointedAtExercise, id);
      expect(probe.notifications, 1);

      await future; // awaits the 300ms delay that clears it
      expect(sut.pointedAtExercise, isNull);
      // one more notify due to clearing
      expect(probe.notifications, 2);
    });
  });

  group('start/finish/cancel/delete workout', () {
    test('startWorkout sets active, notifies, and calls service', () async {
      final probe = ListenerProbe()..attach(sut);

      await sut.startWorkout(source: .blank, name: 'Push');

      expect(sut.hasActiveWorkout, isTrue);
      expect(sut.activeWorkout, isNotNull);
      expect(probe.notifications, 1);
      verify(local.startWorkout(any, 'u1')).called(1);
    });

    test('startWorkout without a session starts nothing, rather than a workout the mirror never gets', () async {
      final probe = ListenerProbe()..attach(sut);
      sut.userId = null;

      await sut.startWorkout(source: .blank, name: 'Push');

      expect(sut.hasActiveWorkout, isFalse);
      expect(probe.notifications, 0);
    });

    test('finishActiveWorkout saves workout, clears active, notifies', () async {
      final probe = ListenerProbe()..attach(sut);
      await sut.startWorkout(source: .blank, name: 'Legs');
      probe.notifications = 0; // isolate

      final activeBefore = sut.activeWorkout!;
      await sut.finishActiveWorkout();
      await sut.sending;

      // saveWorkout notifies twice (pre/post remote round-trip);
      // clearing active notifies once more.
      expect(probe.notifications, 3);
      expect(sut.activeWorkout, isNull);

      verify(local.finishWorkout(activeBefore, 'u1')).called(1);
      verify(remote.saveWorkout(activeBefore)).called(1);
    });

    test(
      'a workout naming an exercise the server has yet to have stays owed, and nothing is reported (#917)',
      () async {
        final errors = <Object?>[];
        final asked = <List<String>>[];
        final fly = Exercise.fromJson({'id': 'own-fly', 'name': 'Fly', 'category': 'Machine', 'target': 'Chest'});
        final waiting =
            _built(
                Workouts(
                  service: local,
                  remoteService: remote,
                  onError: (e, {stacktrace}) => errors.add(e),
                ),
              )
              ..userId = 'u1'
              ..namedFirst = (ids) async {
                asked.add([...?ids]);
                return !(ids?.contains('own-fly') ?? false);
              };
        final workout = Workout(name: 'Push')
          ..start = DateTime.utc(2026, 12, 1, 9)
          ..add(fly);
        workout.first.first
          ..setMeasurements(weight: 20, reps: 10)
          ..isCompleted = true;
        workout.end = DateTime.utc(2026, 12, 1, 10);
        clearInteractions(remote);

        await waiting.logWorkout(workout);
        await waiting.sending;

        expect(asked, [
          ['own-fly'],
        ]);
        verifyNever(remote.saveWorkout(any));
        expect(errors, isEmpty);
      },
    );

    test('an exercise the device still owes is not a refusal of the workout naming it (#917)', () async {
      final fly = Exercise.fromJson({'id': 'own-fly', 'name': 'Fly', 'category': 'Machine', 'target': 'Chest'});
      var owed = false;
      final errors = <Object?>[];
      final waiting =
          _built(
              Workouts(
                service: local,
                remoteService: remote,
                remote: testAccess(),
                onError: (e, {stacktrace}) => errors.add(e),
              ),
            )
            ..userId = 'u1'
            ..namedFirst = (ids) async => !(owed && (ids?.contains('own-fly') ?? false));
      final workout = Workout(name: 'Push')
        ..start = DateTime.utc(2026, 12, 1, 9)
        ..add(fly);
      workout.first.first
        ..setMeasurements(weight: 20, reps: 10)
        ..isCompleted = true;
      workout.end = DateTime.utc(2026, 12, 1, 10);
      // the server lacks it: its create went, and was lost meanwhile
      when(remote.saveWorkout(any)).thenAnswer((_) async {
        owed = true;
        throw refusedAs({'code': 'unknown_exercise'}, status: 404);
      });

      await waiting.logWorkout(workout);
      await waiting.sending;

      expect(errors, isEmpty, reason: "held for its exercise: the refusal is the exercise's to answer");
    });

    test('a refusal is reported once, not at every launch (#917)', () async {
      final tries = _LaunchCounts();
      final errors = <Object?>[];
      Workouts launch() =>
          _built(
              Workouts(
                service: local,
                remoteService: remote,
                remote: testAccess(tries: tries),
                onError: (e, {stacktrace}) => errors.add(e),
              ),
            )
            ..userId = 'u1'
            ..hearsRefusals = true;
      final first = launch();
      await first.startWorkout(source: .blank, name: 'Legs');
      when(remote.saveWorkout(any)).thenThrow(refusedAs({'code': 'invalid_workout'}));
      final done = (await first.finishActiveWorkout())!;
      await first.sending;
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [done]);

      await launch().syncPendingWorkouts();
      await launch().syncPendingWorkouts();

      expect(errors.whereType<ServerRefusal>(), hasLength(1));
    });

    test('a count the store cannot keep is no failure of the send (#917)', () async {
      final errors = <Object?>[];
      final broken = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(tries: _BrokenCounts()),
          onError: (e, {stacktrace}) => errors.add(e),
        ),
      )..userId = 'u1';
      await broken.startWorkout(source: .blank, name: 'Legs');
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        final sent = i.positionalArguments.first as Workout;
        return Workout.fromJson({...sent.toMap(), 'synced': true});
      });

      final done = (await broken.finishActiveWorkout())!;
      await broken.sending;

      expect(errors, isEmpty);
      expect(broken.lookup(done.id)?.synced, isTrue);
    });

    test('once gone, the workouts tell nobody (#917)', () async {
      final gone = _built(Workouts(service: local, remoteService: remote, remote: testAccess()))..dispose();

      expect(gone.notifyListeners, returnsNormally);
    });

    test('a resend the server keeps failing waits alone: the next still goes (#917)', () async {
      final a = Workout(name: 'A')
        ..start = DateTime.utc(2026, 1, 1)
        ..end = DateTime.utc(2026, 1, 1, 1);
      final b = Workout(name: 'B')
        ..start = DateTime.utc(2026, 1, 2)
        ..end = DateTime.utc(2026, 1, 2, 1);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a, b]);
      final sent = <String?>[];
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Workout;
        sent.add(each.name);
        if (each.name == 'A') throw const ServerFailed(503);
        return Workout.fromJson({...each.toMap(), 'synced': true});
      });

      await sut.syncPendingWorkouts();

      expect(sent, containsAll(['A', 'B']));
    });

    test('an edit answered 404 for a workout whose create has yet to land is owed, not refused (#917)', () async {
      await sut.startWorkout(source: .blank, name: 'Legs');
      when(remote.saveWorkout(any)).thenThrow(Exception('offline'));
      final done = (await sut.finishActiveWorkout())!;
      await sut.sending;
      final errors = <Object?>[];
      final sut2 = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(),
          onError: (e, {stacktrace}) => errors.add(e),
        ),
      )..userId = 'u1';
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [done]);
      await sut2.syncPendingWorkouts();
      errors.clear();
      when(remote.editWorkout(any)).thenThrow(refusedAs({'code': 'not_found'}));

      clearInteractions(remote);
      await sut2.editWorkout(sut2.lookup(done.id)!);
      await sut2.sending;

      // the server has yet to have it: the edit goes as its create, never as
      // an edit to be refused
      verifyNever(remote.editWorkout(any));
      expect(errors.whereType<ServerRefusal>(), isEmpty, reason: "its create's to answer, not a refusal of the edit");
    });

    test('an edit goes after a write of the workout already out (#917)', () async {
      await sut.startWorkout(source: .blank, name: 'Legs');
      final gate = Completer<void>();
      final order = <String>[];
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        await gate.future;
        order.add('create');
        final sent = i.positionalArguments.first as Workout;
        return Workout.fromJson({...sent.toMap(), 'synced': true});
      });
      when(remote.editWorkout(any)).thenAnswer((i) async {
        order.add('edit');
        return i.positionalArguments.first as Workout;
      });
      final done = (await sut.finishActiveWorkout())!;
      // the create out
      await pumpEventQueue();

      await sut.editWorkout(done);
      gate.complete();
      await sut.sending;

      expect(order, ['create', 'edit']);
    });

    test('refused for its skips, a workout stays refused at the launches after (#917)', () async {
      final tries = _LaunchCounts();
      final errors = <Object?>[];
      Workouts launch() =>
          _built(
              Workouts(
                service: local,
                remoteService: remote,
                remote: testAccess(tries: tries),
                onError: (e, {stacktrace}) => errors.add(e),
              ),
            )
            ..userId = 'u1'
            ..hearsRefusals = true;
      final first = launch();
      await first.startWorkout(source: .blank, name: 'Legs');
      when(remote.saveWorkout(any)).thenThrow(TypeError());
      final done = (await first.finishActiveWorkout())!;
      await first.sending;
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [done]);
      await launch().syncPendingWorkouts();
      await launch().syncPendingWorkouts();
      expect(errors, hasLength(3), reason: 'two skips, then the refusal');

      await launch().syncPendingWorkouts();

      expect(errors, hasLength(3), reason: 'refused still, and said once: not skipped all over again');
    });

    test('a refusal after the workout landed in between is reported again (#917)', () async {
      final errors = <Object?>[];
      final tries = _LaunchCounts();
      final sut =
          _built(
              Workouts(
                service: local,
                remoteService: remote,
                remote: testAccess(tries: tries),
                onError: (e, {stacktrace}) => errors.add(e),
              ),
            )
            ..userId = 'u1'
            ..hearsRefusals = true;
      await sut.startWorkout(source: .blank, name: 'Legs');
      when(remote.saveWorkout(any)).thenThrow(refusedAs({'code': 'invalid_workout'}));
      final done = (await sut.finishActiveWorkout())!;
      await sut.sending;
      // written again, it goes as its create, which lands now
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        final sent = i.positionalArguments.first as Workout;
        return Workout.fromJson({...sent.toMap(), 'synced': true});
      });
      await sut.editWorkout(done);
      await sut.sending;
      when(remote.editWorkout(any)).thenThrow(refusedAs({'code': 'invalid_workout'}));

      await sut.editWorkout(sut.lookup(done.id)!);
      await sut.sending;

      expect(errors.whereType<ServerRefusal>(), hasLength(2));
    });

    test('a resend answered after a newer write forgets its count (#917)', () async {
      final tries = _LaunchCounts();
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(tries: tries),
        ),
      )..userId = 'u1';
      await sut.startWorkout(source: .blank, name: 'Legs');
      when(remote.saveWorkout(any)).thenThrow(TypeError());
      final done = (await sut.finishActiveWorkout())!;
      await sut.sending;
      expect(tries.counts, isNotEmpty);
      final gate = Completer<void>();
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        await gate.future;
        final sent = i.positionalArguments.first as Workout;
        return Workout.fromJson({...sent.toMap(), 'synced': true});
      });
      when(remote.editWorkout(any)).thenThrow(Exception('offline'));

      final syncing = sut.syncPendingWorkouts();
      await pumpEventQueue();
      await sut.editWorkout(done);
      gate.complete();
      await syncing;
      await sut.sending;

      expect(tries.counts.keys.where((key) => key.$1 == 'workout'), isEmpty);
    });

    test("a resend that landed is not taken for the server's answer when the device can't store it (#917)", () async {
      final tries = _LaunchCounts();
      final errors = <Object?>[];
      final a = Workout(name: 'A')
        ..start = DateTime.utc(2026, 1, 1)
        ..end = DateTime.utc(2026, 1, 1, 1);
      final b = Workout(name: 'B')
        ..start = DateTime.utc(2026, 1, 2)
        ..end = DateTime.utc(2026, 1, 2, 1);
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(tries: tries),
          onError: (e, {stacktrace}) => errors.add(e),
        ),
      )..userId = 'u1';
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a, b]);
      final sent = <String?>[];
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Workout;
        sent.add(each.name);
        return Workout.fromJson({...each.toMap(), 'synced': true});
      });
      // the device's own store failing, as a locked database would
      when(local.storeWorkoutHistory(any, any)).thenThrow(StateError('locked'));
      addTearDown(() => when(local.storeWorkoutHistory(any, any)).thenAnswer((_) async {}));

      await sut.syncPendingWorkouts().catchError((_) {});

      expect(tries.counts, isEmpty, reason: 'no skip counted against a row the server holds');
    });

    test('an edit made while the resend pass runs is not overwritten by the pass (#917)', () async {
      final a = Workout(name: 'A')
        ..start = DateTime.utc(2026, 1, 1)
        ..end = DateTime.utc(2026, 1, 1, 1);
      final b = Workout(name: 'B')
        ..start = DateTime.utc(2026, 1, 2)
        ..end = DateTime.utc(2026, 1, 2, 1);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a, b]);
      final gate = Completer<void>();
      final sent = <String?>[];
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Workout;
        if (each.name == 'A') await gate.future;
        sent.add(each.name);
        return Workout.fromJson({...each.toMap(), 'synced': true});
      });
      when(remote.editWorkout(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Workout;
        sent.add('edit ${each.name}');
        return Workout.fromJson({...each.toMap(), 'synced': true});
      });

      final syncing = sut.syncPendingWorkouts();
      await pumpEventQueue();
      // B, listed by the pass and not sent yet, edited in History
      final edited = Workout.fromJson({...sut.lookup(b.id)!.toMap(), 'name': 'B edited'});
      await sut.editWorkout(edited);
      gate.complete();
      await syncing;
      await sut.sending;

      // the pass's send of B goes as B is when its turn comes: the edit's
      // ask is that same job, and B goes once, edited
      expect(sent, ['A', 'B edited'], reason: 'never the old copy of B');
      expect(sut.lookup(b.id)?.name, 'B edited');
    });

    test('an edit answered after a newer one forgets its count all the same (#917)', () async {
      final tries = _LaunchCounts();
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(tries: tries),
        ),
      )..userId = 'u1';
      await sut.startWorkout(source: .blank, name: 'Legs');
      when(remote.saveWorkout(any)).thenThrow(TypeError());
      final done = (await sut.finishActiveWorkout())!;
      await sut.sending;
      expect(tries.counts.keys.where((key) => key.$1 == 'workout'), isNotEmpty);
      final gate = Completer<void>();
      // the first resend, its create, lands after a newer write; the newer
      // one goes as an edit, with no answer
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        await gate.future;
        final sent = i.positionalArguments.first as Workout;
        return Workout.fromJson({...sent.toMap(), 'synced': true});
      });
      when(remote.editWorkout(any)).thenThrow(Exception('offline'));

      await sut.editWorkout(done);
      await pumpEventQueue();
      await sut.editWorkout(sut.lookup(done.id)!);
      gate.complete();
      await sut.sending;

      expect(tries.counts.keys.where((key) => key.$1 == 'workout'), isEmpty);
    });

    test('a store failing after one resend leaves nothing after it waiting for good (#917)', () async {
      final a = Workout(name: 'A')
        ..start = DateTime.utc(2026, 1, 1)
        ..end = DateTime.utc(2026, 1, 1, 1);
      final b = Workout(name: 'B')
        ..start = DateTime.utc(2026, 1, 2)
        ..end = DateTime.utc(2026, 1, 2, 1);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a, b]);
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Workout;
        return Workout.fromJson({...each.toMap(), 'synced': true});
      });
      var stores = 0;
      when(local.storeWorkoutHistory(any, any)).thenAnswer((_) async {
        if (stores++ == 0) throw StateError('locked');
      });
      addTearDown(() => when(local.storeWorkoutHistory(any, any)).thenAnswer((_) async {}));
      clearInteractions(remote);

      await sut.syncPendingWorkouts();

      await sut.landed(b.id).timeout(const Duration(seconds: 1));
      verify(remote.saveWorkout(any)).called(2);
    });

    test("a pass that outlives its session sends none of the old account's deletes (#917)", () async {
      final owed = _Owed();
      final a = Workout(name: 'A')
        ..start = DateTime.utc(2026, 1, 1)
        ..end = DateTime.utc(2026, 1, 1, 1);
      final sut = _built(Workouts(service: local, remoteService: remote, owed: owed, remote: testAccess()))
        ..userId = 'u1';
      owed.deletes.add('02');
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        // signed out while the resend was out
        sut.userId = 'u2';
        final each = i.positionalArguments.first as Workout;
        return Workout.fromJson({...each.toMap(), 'synced': true});
      });
      clearInteractions(remote);

      await sut.syncPendingWorkouts();

      verifyNever(remote.deleteWorkout(any));
      expect(owed.deletes, {'02'});
    });

    test('nothing reaching the server, the pass sends no deletes or plans after it (#917)', () async {
      final owed = _Owed();
      final a = Workout(name: 'A')
        ..start = DateTime.utc(2026, 1, 1)
        ..end = DateTime.utc(2026, 1, 1, 1);
      final sut = _built(Workouts(service: local, remoteService: remote, owed: owed, remote: testAccess()))
        ..userId = 'u1';
      owed.deletes.add('02');
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      when(remote.saveWorkout(any)).thenThrow(Exception('offline'));
      clearInteractions(remote);

      await sut.syncPendingWorkouts();

      verifyNever(remote.deleteWorkout(any));
    });

    test('a workout written again by a move before its resend goes through the create, as it is now (#917)', () async {
      final a = Workout(name: 'A')
        ..start = DateTime.utc(2026, 1, 1)
        ..end = DateTime.utc(2026, 1, 1, 1);
      final b = Workout(name: 'B')
        ..start = DateTime.utc(2026, 1, 2)
        ..end = DateTime.utc(2026, 1, 2, 1);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a, b]);
      final gate = Completer<void>();
      final sent = <String>[];
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Workout;
        if (each.name == 'A') await gate.future;
        sent.add('${each.name} ${each.end}');
        return Workout.fromJson({...each.toMap(), 'synced': true});
      });
      // a move alone can't make a workout the server lacks
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenThrow(refusedAs({'code': 'not_found'}));
      final moved = DateTime.utc(2026, 1, 2, 2);

      final syncing = sut.syncPendingWorkouts();
      await pumpEventQueue();
      // B, listed by the pass and not sent yet, moved
      await sut.editWorkoutTimes(b.id, end: moved);
      gate.complete();
      await syncing;
      await sut.sending;

      expect(sent, contains('B $moved'), reason: 'the create carries the move, which a PATCH alone could not make');
    });

    Workout two(String name, int day) => Workout(name: name)
      ..start = DateTime.utc(2026, 1, day)
      ..end = DateTime.utc(2026, 1, day, 1);

    test('deleted while the pass ran, it is not brought back (#917)', () async {
      final a = two('A', 1);
      final b = two('B', 2);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a, b]);
      final gate = Completer<void>();
      // what the server did, in order
      final server = <String>[];
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Workout;
        if (each.name == 'A') await gate.future;
        server.add('create ${each.name}');
        return Workout.fromJson({...each.toMap(), 'synced': true});
      });
      when(remote.deleteWorkout(any)).thenAnswer((i) async {
        server.add('delete ${i.positionalArguments.first == a.id ? 'A' : '?'}');
        return true;
      });
      clearInteractions(local);

      final syncing = sut.syncPendingWorkouts();
      await pumpEventQueue();
      // A on its way; deleted meanwhile, it must stay gone, here and there
      final deleting = sut.deleteWorkout(a.id);
      await pumpEventQueue();
      gate.complete();
      await syncing;
      await deleting;
      await sut.sending;

      expect(sut.lookup(a.id), isNull);
      verifyNever(local.storeWorkoutHistory(argThat(contains(predicate<Workout>((w) => w.id == a.id))), any));
      expect(server.where((each) => each.endsWith('A')), [
        'create A',
        'delete A',
      ], reason: 'the delete after the create');
    });

    test("a delete the device can't write leaves the workout's queued resend to go (#917)", () async {
      final a = two('A', 1);
      final b = two('B', 2);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a, b]);
      final gate = Completer<void>();
      final sent = <String?>[];
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Workout;
        if (each.name == 'A') await gate.future;
        sent.add(each.name);
        return Workout.fromJson({...each.toMap(), 'synced': true});
      });
      when(local.deleteWorkout(b.id)).thenThrow(StateError('locked'));
      addTearDown(() => when(local.deleteWorkout(any)).thenAnswer((_) async {}));

      final syncing = sut.syncPendingWorkouts();
      await pumpEventQueue();
      await expectLater(sut.deleteWorkout(b.id), throwsStateError);
      gate.complete();
      await syncing;

      expect(sent, ['A', 'B'], reason: 'kept here, so still owed and sent');
    });

    test('a refused workout is told once, when the app can hear it (#917)', () async {
      final told = <String?>[];
      await sut.startWorkout(source: .blank, name: 'Legs');
      when(remote.saveWorkout(any)).thenThrow(refusedAs({'code': 'invalid_workout'}));
      await sut.finishActiveWorkout();
      await sut.sending;

      sut.onWorkoutRefused = (_) => false;
      sut.onWorkoutRefused = (workout) {
        told.add(workout.name);
        return true;
      };
      sut.onWorkoutRefused = (workout) {
        told.add(workout.name);
        return true;
      };

      expect(told, ['Legs']);
    });

    test('a finish waiting on what it names is never sent under the next session (#917)', () async {
      final gate = Completer<bool>();
      sut.namedFirst = (_) => gate.future;
      await sut.startWorkout(source: .blank, name: 'Legs');
      sut.activeWorkout!.add(ex('Bench Press'));
      clearInteractions(remote);
      await sut.finishActiveWorkout();
      await pumpEventQueue();

      sut.userId = 'u2';
      gate.complete(true);
      await pumpEventQueue();

      verifyNever(remote.saveWorkout(any));
    });

    test('an edit waiting on what it names is never sent under the next session (#917)', () async {
      final a = Workout.fromJson({...(two('A', 1)..add(ex('Bench Press'))).toMap(), 'synced': true});
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      await sut.syncPendingWorkouts();
      final gate = Completer<bool>();
      sut.namedFirst = (_) => gate.future;
      clearInteractions(remote);
      await sut.editWorkout(Workout.fromJson({...a.toMap(), 'name': 'edited'}));
      await pumpEventQueue();

      sut.userId = 'u2';
      gate.complete(true);
      await pumpEventQueue();

      verifyNever(remote.editWorkout(any));
    });

    test("an edit made as a landed send forgets its counts is the mirror's last word (#917)", () async {
      final counts = _HeldCounts();
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(tries: counts),
        ),
      )..userId = 'u1';
      final a = Workout.fromJson({...(two('A', 1)..add(ex('Bench Press'))).toMap(), 'synced': true});
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      await sut.syncPendingWorkouts();
      final written = <String>[];
      when(local.storeWorkoutHistory(any, 'u1')).thenAnswer((i) async {
        written.add('server: ${(i.positionalArguments.first as List<Workout>).single.name}');
      });
      when(local.finishWorkout(any, 'u1')).thenAnswer((i) async {
        written.add('here: ${(i.positionalArguments.first as Workout).name}');
      });
      final answer = Completer<Workout>();
      var sends = 0;
      when(remote.editWorkout(any)).thenAnswer((i) {
        if (sends++ > 0) throw Exception('offline');
        return answer.future;
      });
      await sut.editWorkout(Workout.fromJson({...a.toMap(), 'name': 'first'}));
      await pumpEventQueue();
      // the answer lands, and the send forgets the row's counts slowly
      final forgetting = counts.gate = Completer<void>();
      answer.complete(Workout.fromJson({...a.toMap(), 'name': 'first'}));
      await pumpEventQueue();

      // edited again as the first send's answer is being taken
      final editing = sut.editWorkout(Workout.fromJson({...a.toMap(), 'name': 'second'}));
      forgetting.complete();
      await editing;
      await sut.sending;

      expect(written.last, 'here: second');
      expect(sut.lookup(a.id)?.name, 'second');
    });

    test('an edit made while its send waits on what it names is the copy that goes (#917)', () async {
      final a = Workout.fromJson({...(two('A', 1)..add(ex('Bench Press'))).toMap(), 'synced': true});
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      await sut.syncPendingWorkouts();
      final gate = Completer<bool>();
      sut.namedFirst = (_) => gate.future;
      when(remote.editWorkout(any)).thenAnswer((i) async => i.positionalArguments.first as Workout);
      clearInteractions(remote);
      await sut.editWorkout(Workout.fromJson({...a.toMap(), 'name': 'first'}));
      await pumpEventQueue();
      // edited again while the first send waits on its exercises
      await sut.editWorkout(Workout.fromJson({...a.toMap(), 'name': 'second'}));
      gate.complete(true);
      await sut.sending;

      final sent = verify(remote.editWorkout(captureAny)).captured.cast<Workout>();
      expect(sent.first.name, 'second', reason: 'the row as the device holds it when it goes');
      expect(sut.lookup(a.id)?.name, 'second');
    });

    test('a refusal with nobody to tell is reported once, and held till the next launch (#917)', () async {
      final errors = <Object?>[];
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(),
          onError: (error, {stacktrace}) => errors.add(error),
        ),
      )..userId = 'u1';
      final a = two('A', 1)..add(ex('Bench Press'));
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      when(remote.saveWorkout(any)).thenThrow(refusedAs({'code': 'invalid_workout'}));

      await sut.syncPendingWorkouts();
      await sut.syncPendingWorkouts();

      expect(errors, hasLength(1));
      verify(remote.saveWorkout(any)).called(1);
    });

    test('a refusal of an older copy, with nobody to tell, holds none of the newer one (#917)', () async {
      final sut = _built(
        Workouts(service: local, remoteService: remote, remote: testAccess(), onError: (_, {stacktrace}) {}),
      )..userId = 'u1';
      final a = Workout.fromJson({...(two('A', 1)..add(ex('Bench Press'))).toMap(), 'synced': true});
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      await sut.syncPendingWorkouts();
      final refused = Completer<Workout>();
      final sent = <String>[];
      when(remote.editWorkout(any)).thenAnswer((i) {
        final workout = i.positionalArguments.first as Workout;
        sent.add(workout.name ?? '');
        return switch (sent.length) {
          1 => refused.future,
          _ => Future.value(workout),
        };
      });
      await sut.editWorkout(Workout.fromJson({...a.toMap(), 'name': 'first'}));
      await pumpEventQueue();

      // edited again while the first is out, which the server then refuses
      await sut.editWorkout(Workout.fromJson({...a.toMap(), 'name': 'second'}));
      refused.completeError(refusedAs({'code': 'invalid_workout'}));
      await sut.sending;

      expect(sent, ['first', 'second']);
    });

    test('an exercise it names unknown, with nothing to answer for it, is held and said once (#917)', () async {
      // the file's mocks: counted from here
      clearInteractions(remote);
      final errors = <Object?>[];
      final sut =
          _built(
              Workouts(
                service: local,
                remoteService: remote,
                remote: testAccess(),
                onError: (error, {stacktrace}) => errors.add(error),
                worker: SyncWorker(backoff: const [Duration.zero]),
              ),
            )
            ..userId = 'u1'
            ..hearsRefusals = true;
      final a = two('A', 1)..add(ex('Bench Press'));
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      when(remote.saveWorkout(any)).thenThrow(refusedAs({'code': 'unknown_exercise'}));

      await sut.syncPendingWorkouts();
      await sut.syncPendingWorkouts();

      expect(errors, hasLength(1));
      verify(remote.saveWorkout(any)).called(1);
    });

    test('a refusal said as the row is edited again is not told: the edit is the answer (#917)', () async {
      final counts = _HeldCount();
      final told = <String?>[];
      final sut =
          _built(
              Workouts(
                service: local,
                remoteService: remote,
                remote: testAccess(tries: counts),
              ),
            )
            ..userId = 'u1'
            ..hearsRefusals = true
            ..onWorkoutRefused = (workout) {
              told.add(workout.name);
              return true;
            };
      final a = two('A', 1)..add(ex('Bench Press'));
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      when(remote.saveWorkout(any)).thenThrow(refusedAs({'code': 'invalid_workout'}));
      final counting = counts.countGate = Completer<void>();
      final syncing = sut.syncPendingWorkouts();
      await pumpEventQueue();

      // edited while the refusal is counted
      when(remote.saveWorkout(any)).thenAnswer((i) async => i.positionalArguments.first as Workout);
      final editing = sut.editWorkout(Workout.fromJson({...a.toMap(), 'name': 'fixed'}));
      counting.complete();
      await (syncing, editing).wait;
      await sut.sending;

      expect(told, isEmpty);
    });

    test("a workout this build can't send is held for the next sync, never tried again behind (#917)", () async {
      // the file's mocks: counted from here
      clearInteractions(remote);
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(),
          onError: (_, {stacktrace}) {},
          // no wait after a failure that may pass: one read as such would be
          // tried again at once, for good
          worker: SyncWorker(backoff: const [Duration.zero]),
        ),
      )..userId = 'u1';
      final a = two('A', 1)..add(ex('Bench Press'));
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      when(remote.saveWorkout(any)).thenThrow(TypeError());

      await sut.syncPendingWorkouts();

      verify(remote.saveWorkout(any)).called(1);
    });

    test('a create out past the deadline holds its row, other rows go, and its late landing settles it (#917)', () {
      fakeAsync((async) {
        final server = <String, Workout>{};
        final asked = <String>[];
        final late = Completer<void>();
        final sut = _built(
          Workouts(
            service: local,
            remoteService: remote,
            remote: testAccess(),
            onError: (_, {stacktrace}) {},
            worker: SyncWorker(deadline: const Duration(seconds: 30), clock: () => async.elapsed),
            replay: (workout) async {
              asked.add(workout.name ?? '');
              if (asked.length == 1) await late.future;
              final created = !server.containsKey(workout.id);
              server[workout.id] ??= workout;
              return (row: server[workout.id]!, created: created);
            },
          ),
        )..userId = 'u1';
        final a = two('A', 1)..add(ex('Bench Press'));
        final b = two('B', 2)..add(ex('Bench Press'));
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a, b]);
        unawaited(sut.syncPendingWorkouts());
        async.flushMicrotasks();

        // A's create out past its deadline: B goes meanwhile
        async.elapse(const Duration(seconds: 31));
        expect(asked, ['A', 'B']);
        // and A lands, late: its answer settles it
        late.complete();
        async.flushMicrotasks();
        async.elapse(const Duration(minutes: 10));

        expect(asked, ['A', 'B'], reason: 'sent once, never again for its deadline');
        expect(server.keys, unorderedEquals([a.id, b.id]));
      });
    });

    test(
      'a create the HTTP layer aborts after the server read it is sent again as the same row, once there (#917)',
      () {
        fakeAsync((async) {
          final server = <String, Workout>{};
          final asked = <String>[];
          final sut = _built(
            Workouts(
              service: local,
              remoteService: remote,
              remote: testAccess(),
              onError: (_, {stacktrace}) {},
              // tried again at once after its timeout
              worker: SyncWorker(backoff: const [Duration.zero, Duration(hours: 1)], clock: () => async.elapsed),
              replay: (workout) async {
                asked.add(workout.id);
                final created = !server.containsKey(workout.id);
                server[workout.id] ??= workout;
                // the first: read and kept by the server, its answer lost to the abort
                if (asked.length == 1) throw TimeoutException('aborted');
                return (row: server[workout.id]!, created: created);
              },
            ),
          )..userId = 'u1';
          when(remote.editWorkout(any)).thenAnswer((i) async => i.positionalArguments.first as Workout);
          final a = two('A', 1)..add(ex('Bench Press'));
          when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);

          unawaited(sut.syncPendingWorkouts());
          async.elapse(const Duration(seconds: 1));

          expect(asked, [a.id, a.id], reason: 'a timeout is later: sent again, as the same row');
          expect(server.keys, [a.id], reason: 'one row on the server');
        });
      },
    );

    test('a launch never waits on the owed sends: a slow network holds none of it (#917)', () async {
      final a = two('A', 1)..add(ex('Bench Press'));
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      when(local.getWorkoutGallery(userId: 'u1')).thenAnswer((_) async => ProgressGalleryResponse(images: []));
      final slow = Completer<Workout>();
      when(remote.saveWorkout(any)).thenAnswer((_) => slow.future);
      final sut = _built(Workouts(service: local, remoteService: remote, remote: testAccess()))..userId = 'u1';

      var launched = false;
      unawaited(sut.initHistory().then((_) => launched = true));
      await pumpEventQueue();

      expect(launched, isTrue, reason: 'the send still out');
      verify(remote.saveWorkout(any)).called(1);
      slow.complete(a);
    });

    test('an anonymous delete queues nothing for the server: no try, no wait after (#917)', () {
      fakeAsync((async) {
        final sut = _built(
          Workouts(
            service: local,
            remoteService: remote,
            remote: testAccess(allowed: false),
            worker: SyncWorker(clock: () => async.elapsed),
          ),
        )..userId = 'anon';
        when(local.deleteWorkout(any)).thenAnswer((_) async {});

        unawaited(sut.deleteWorkout('w1'));
        async.flushMicrotasks();

        expect(async.pendingTimers, isEmpty, reason: 'its store goes up whole; nothing owed here');
        verifyNever(remote.deleteWorkout(any));
      });
    });

    test("a delete whose mark the mirror won't keep still goes to the server (#917)", () async {
      final owed = _Owed()..deleteMarkFails = true;
      final errors = <Object?>[];
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          owed: owed,
          remote: testAccess(),
          onError: (error, {stacktrace}) => errors.add(error),
        ),
      )..userId = 'u1';
      final a = Workout.fromJson({...(two('A', 1)..add(ex('Bench Press'))).toMap(), 'synced': true});
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      await sut.syncPendingWorkouts();
      clearInteractions(remote);

      await sut.deleteWorkout(a.id);
      await sut.sending;

      verify(remote.deleteWorkout(a.id)).called(1);
      expect(errors.whereType<StateError>(), hasLength(1), reason: "the mirror's failure, said");
    });

    test("a delete this build can't send is held for the next sync, never tried again behind (#917)", () async {
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(),
          onError: (_, {stacktrace}) {},
          // no wait after a failure that may pass: one read as such would be
          // tried again at once, for good
          worker: SyncWorker(backoff: const [Duration.zero]),
        ),
      )..userId = 'u1';
      final a = Workout.fromJson({...(two('A', 1)..add(ex('Bench Press'))).toMap(), 'synced': true});
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      await sut.syncPendingWorkouts();
      clearInteractions(remote);
      when(remote.deleteWorkout(any)).thenThrow(TypeError());

      await sut.deleteWorkout(a.id);
      await sut.sending;

      verify(remote.deleteWorkout(a.id)).called(1);
    });

    test('a photo going up to the bucket holds no other job of the area (#917)', () async {
      final a = Workout.fromJson({...(two('A', 1)..add(ex('Bench Press'))).toMap(), 'synced': true});
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      await sut.syncPendingWorkouts();
      when(remote.getWorkoutUploadLink(any)).thenAnswer(
        (_) async => ((url: 'https://bucket', fields: const <String, String>{}), 'https://cdn/a/photo.jpg'),
      );
      final uploading = Completer<bool>();
      when(remote.uploadFile(any, any)).thenAnswer((_) => uploading.future);
      when(
        remote.getTargetWorkout(
          requesterId: anyNamed('requesterId'),
          targetUserId: anyNamed('targetUserId'),
          workoutId: 'elsewhere',
        ),
      ).thenAnswer(
        (_) async => Workout.fromJson({...(two('E', 3)..add(ex('Bench Press'))).toMap(), 'id': 'elsewhere'}),
      );
      final attaching = sut.attachImageToWorkout(sut.lookup(a.id)!, (Uint8List(1), mimeType: 'image/jpeg', name: 'p'));
      await pumpEventQueue();

      // a screen asks for a workout while the photo goes up, slowly
      final fetched = await sut.fetchWorkout('elsewhere').timeout(const Duration(seconds: 2), onTimeout: () => false);

      expect(fetched, isTrue);
      uploading.complete(true);
      await attaching;
    });

    test('two asking for one workout at once ask the server once (#917)', () async {
      final answer = Completer<Workout>();
      when(
        remote.getTargetWorkout(
          requesterId: anyNamed('requesterId'),
          targetUserId: anyNamed('targetUserId'),
          workoutId: 'elsewhere',
        ),
      ).thenAnswer((_) => answer.future);
      clearInteractions(remote);

      final first = sut.fetchWorkout('elsewhere');
      final second = sut.fetchWorkout('elsewhere');
      await pumpEventQueue();
      answer.complete(Workout.fromJson({...(two('E', 3)..add(ex('Bench Press'))).toMap(), 'id': 'elsewhere'}));

      expect(await (first, second).wait, (true, true), reason: 'each hears the one answer');

      verify(
        remote.getTargetWorkout(
          requesterId: anyNamed('requesterId'),
          targetUserId: anyNamed('targetUserId'),
          workoutId: 'elsewhere',
        ),
      ).called(1);
    });

    test('a refusal with nobody to tell is said once across launches, not at each (#917)', () async {
      final tries = _LaunchCounts();
      final errors = <Object?>[];
      Workouts launch() => _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(tries: tries),
          onError: (error, {stacktrace}) => errors.add(error),
        ),
      )..userId = 'u1';
      final a = two('A', 1)..add(ex('Bench Press'));
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      when(remote.saveWorkout(any)).thenThrow(refusedAs({'code': 'invalid_workout'}));

      await launch().syncPendingWorkouts();
      await launch().syncPendingWorkouts();

      expect(errors, hasLength(1));
    });

    test('a send the remote leg closed on while it waited is held, and goes once it opens (#917)', () async {
      final access = testAccess();
      final sut = _built(Workouts(service: local, remoteService: remote, remote: access))..userId = 'u1';
      final a = Workout.fromJson({...(two('A', 1)..add(ex('Bench Press'))).toMap(), 'synced': true});
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      await sut.syncPendingWorkouts();
      final gate = Completer<bool>();
      sut.namedFirst = (_) => gate.future;
      clearInteractions(remote);
      await sut.editWorkout(Workout.fromJson({...a.toMap(), 'name': 'edited'}));
      await pumpEventQueue();

      // closed while it waits on what it names, then open again
      access.account = false;
      gate.complete(true);
      await pumpEventQueue();
      access.account = true;
      sut.namedFirst = null;
      // another workout written: a wake, which asks nothing of this one anew
      await sut.startWorkout(source: .blank, name: 'Legs');
      sut.activeWorkout!.add(ex('Bench Press'));
      await sut.finishActiveWorkout();
      await sut.sending;

      verify(remote.editWorkout(argThat(predicate<Workout>((each) => each.name == 'edited')))).called(1);
    });

    test('a resend waiting on what it names is never sent under the next session (#917)', () async {
      final a = two('A', 1)..add(ex('Bench Press'));
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      final gate = Completer<bool>();
      sut.namedFirst = (_) => gate.future;
      clearInteractions(remote);
      final syncing = sut.syncPendingWorkouts();
      await pumpEventQueue();

      sut.userId = 'u2';
      gate.complete(true);
      await syncing;

      verifyNever(remote.saveWorkout(any));
    });

    test('a sign-out lets go of what the pass queued: nothing waits on the old session for good (#917)', () async {
      final a = two('A', 1);
      final b = two('B', 2);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a, b]);
      final out = Completer<Workout>();
      when(remote.saveWorkout(any)).thenAnswer((_) => out.future);
      unawaited(sut.syncPendingWorkouts());
      await pumpEventQueue();

      sut.onSignOut();

      await expectLater(sut.landed(b.id).timeout(const Duration(seconds: 1)), completes);
    });

    test('a page read while the workout was edited here leaves the edit standing (#917)', () async {
      final held = Workout.fromJson({...two('A', 1).toMap(), 'synced': true});
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [held]);
      await sut.initHistory();
      final page = Completer<List<Workout>>();
      when(remote.getWorkouts(any, pageSize: anyNamed('pageSize'))).thenAnswer((_) => page.future);
      when(remote.editWorkout(any)).thenThrow(Exception('offline'));

      final reading = sut.initHistory();
      await pumpEventQueue();
      final edited = Workout.fromJson({...held.toMap(), 'name': 'A edited', 'synced': false});
      await sut.editWorkout(edited);
      // the mirror has the edit, as the real one would
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [edited]);
      clearInteractions(local);
      page.complete([held]);
      await reading;

      expect(sut.lookup(held.id)?.name, 'A edited');
      verifyNever(
        local.storeWorkoutHistory(argThat(contains(predicate<Workout>((w) => w.id == held.id && w.name == 'A'))), any),
      );
    });

    test('a workout deleted while queued for the pass is never sent, and its delete waits on nothing (#917)', () async {
      final a = two('A', 1);
      final b = two('B', 2);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a, b]);
      final gate = Completer<void>();
      final sent = <String?>[];
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Workout;
        sent.add(each.name);
        if (each.name == 'A') await gate.future;
        return Workout.fromJson({...each.toMap(), 'synced': true});
      });
      when(remote.deleteWorkout(any)).thenAnswer((_) async => true);

      final syncing = sut.syncPendingWorkouts();
      await pumpEventQueue();
      // B, queued behind A: its delete goes without waiting for the pass
      await sut.deleteWorkout(b.id).timeout(const Duration(seconds: 1));
      gate.complete();
      await syncing;

      expect(sent, ['A'], reason: 'B was never sent');
      expect(sut.lookup(b.id), isNull, reason: 'nor brought back');
    });

    test('a resend failing with a bare 2xx is owed still, never counted or refused (#917)', () async {
      final tries = _LaunchCounts();
      final a = two('A', 1);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      when(remote.saveWorkout(any)).thenThrow(const ServerFailed(200));

      for (final _ in Iterable<void>.generate(4)) {
        await (_built(
          Workouts(
            service: local,
            remoteService: remote,
            remote: testAccess(tries: tries),
          ),
        )..userId = 'u1').syncPendingWorkouts();
      }

      expect(tries.counts.keys.where((key) => key.$1 == 'workout refused'), isEmpty);
      expect(tries.counts.keys.where((key) => key.$1 == 'workout'), isEmpty, reason: 'never counted');
    });

    test('a workout written here again forgets what was counted of it (#917)', () async {
      final tries = _LaunchCounts();
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(tries: tries),
        ),
      )..userId = 'u1';
      await sut.startWorkout(source: .blank, name: 'Legs');
      when(remote.saveWorkout(any)).thenThrow(TypeError());
      final done = (await sut.finishActiveWorkout())!;
      await sut.sending;
      expect(tries.counts, isNotEmpty);
      when(remote.saveWorkout(any)).thenThrow(Exception('offline'));

      await sut.editWorkout(done);
      await sut.sending;

      expect(tries.counts.keys.where((key) => key.$2 == done.id), isEmpty);
    });

    test('a refused workout is the device\'s: no pass sends it until it is written again (#917)', () async {
      final tries = _LaunchCounts();
      Workouts launch() =>
          _built(
              Workouts(
                service: local,
                remoteService: remote,
                remote: testAccess(tries: tries),
              ),
            )
            ..userId = 'u1'
            ..hearsRefusals = true;
      final first = launch();
      await first.startWorkout(source: .blank, name: 'Legs');
      when(remote.saveWorkout(any)).thenThrow(refusedAs({'code': 'invalid_workout'}));
      final done = (await first.finishActiveWorkout())!;
      await first.sending;
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [done]);
      clearInteractions(remote);

      await launch().syncPendingWorkouts();
      verifyNever(remote.saveWorkout(any));

      final again = launch();
      await again.syncPendingWorkouts();
      when(remote.editWorkout(any)).thenThrow(Exception('offline'));
      await again.editWorkout(again.lookup(done.id) ?? done);
      await again.sending;
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Workout;
        return Workout.fromJson({...each.toMap(), 'synced': true});
      });
      await launch().syncPendingWorkouts();

      verify(remote.saveWorkout(any)).called(1);
    });

    test('a pass that outlives its session moves no history (#917)', () async {
      final a = two('A', 1);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        sut.userId = 'u2';
        final each = i.positionalArguments.first as Workout;
        return Workout.fromJson({...each.toMap(), 'synced': true});
      });
      await sut.syncPendingWorkouts();
      final before = sut.historyRevision;
      sut.userId = 'u1';
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        sut.userId = 'u2';
        final each = i.positionalArguments.first as Workout;
        return Workout.fromJson({...each.toMap(), 'synced': false});
      });

      await sut.syncPendingWorkouts();

      expect(sut.historyRevision, before);
    });

    test('a pass that found the server gone still sends the plans of those that landed before (#917)', () async {
      final a = two('A', 1);
      final b = two('B', 2);
      final plans = _Plans();
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(),
          localPlans: plans,
          remotePlans: plans,
        ),
      )..userId = 'u1';
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a, b]);
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Workout;
        if (each.name == 'B') throw Exception('offline');
        return Workout.fromJson({...each.toMap(), 'synced': true});
      });
      plans.unsent.add(a.id);

      await sut.syncPendingWorkouts();

      expect(plans.sent, [a.id]);
    });

    test("an edit through the editor's copy of a workout never sent is owed, not refused, on a 404 (#917)", () async {
      final errors = <Object?>[];
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(),
          onError: (e, {stacktrace}) => errors.add(e),
        ),
      )..userId = 'u1';
      await sut.startWorkout(source: .blank, name: 'Legs');
      when(remote.saveWorkout(any)).thenThrow(Exception('offline'));
      final done = (await sut.finishActiveWorkout())!;
      await sut.sending;
      errors.clear();
      // the editor's copy: toMap leaves `synced` out, and fromJson says true
      final editing = Workout.fromJson(done.toMap())..name = 'Legs, edited';
      when(remote.editWorkout(any)).thenThrow(refusedAs({'code': 'not_found'}));

      await sut.editWorkout(editing);
      await sut.sending;

      expect(errors.whereType<ServerRefusal>(), isEmpty, reason: "its create's to answer, not a refusal");
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Workout;
        return Workout.fromJson({...each.toMap(), 'synced': true});
      });
      clearInteractions(remote);
      await sut.syncPendingWorkouts();
      verify(remote.saveWorkout(argThat(predicate<Workout>((w) => w.name == 'Legs, edited')))).called(1);
    });

    test('a refusal of a copy written over since is no refusal of the workout (#917)', () async {
      final tries = _LaunchCounts();
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(tries: tries),
        ),
      )..userId = 'u1';
      final a = two('A', 1);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      final gate = Completer<void>();
      when(remote.saveWorkout(any)).thenAnswer((_) async {
        await gate.future;
        throw refusedAs({'code': 'invalid_workout'});
      });
      when(remote.editWorkout(any)).thenThrow(Exception('offline'));

      final syncing = sut.syncPendingWorkouts();
      await pumpEventQueue();
      // mended while the old copy was out
      await sut.editWorkout(Workout.fromJson({...sut.lookup(a.id)!.toMap(), 'name': 'A mended'}));
      gate.complete();
      await syncing;
      await sut.sending;

      expect(tries.counts.keys.where((key) => key.$1 == 'workout refused'), isEmpty);
    });

    test('a gateway outage, three launches long, refuses nothing (#917)', () async {
      final tries = _LaunchCounts();
      final a = two('A', 1);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      when(remote.saveWorkout(any)).thenThrow(refusedAs({'code': 'route_not_found'}, status: 404));

      for (final _ in Iterable<void>.generate(4)) {
        await (_built(
          Workouts(
            service: local,
            remoteService: remote,
            remote: testAccess(tries: tries),
          ),
        )..userId = 'u1').syncPendingWorkouts();
      }

      expect(tries.counts, isEmpty, reason: 'never counted: nothing was said of the workout');
    });

    test('a gateway outage of code-less 4xx answers, many launches long, refuses nothing (#917)', () async {
      final tries = _LaunchCounts();
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [two('A', 1)]);
      when(remote.saveWorkout(any)).thenThrow(const ServerFailed(403));

      for (final _ in Iterable<void>.generate(6)) {
        await (_built(
          Workouts(
            service: local,
            remoteService: remote,
            remote: testAccess(tries: tries),
          ),
        )..userId = 'u1').syncPendingWorkouts();
      }

      expect(tries.counts, isEmpty);
    });

    test('a row the gateway always answers holds none behind it (#917)', () async {
      final a = two('A', 1);
      final b = two('B', 2);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a, b]);
      final sent = <String>[];
      when(remote.saveWorkout(any)).thenAnswer((i) async {
        final workout = i.positionalArguments.first as Workout;
        sent.add(workout.id);
        if (workout.id == a.id) throw const ServerFailed(405);
        return workout;
      });

      await sut.syncPendingWorkouts();

      expect(sent, containsAll([a.id, b.id]));
    });

    test('a resend answered with a 2xx this build cannot read has landed: not sent again (#917)', () async {
      final a = two('A', 1);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      when(remote.saveWorkout(any)).thenThrow(const UnreadAnswer());

      await sut.syncPendingWorkouts();
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => []);
      clearInteractions(remote);
      await sut.syncPendingWorkouts();

      verifyNever(remote.saveWorkout(any));
      expect(sut.lookup(a.id), isNotNull);
    });

    test("the pass's mirror read, landing after the session changed, puts none of it in memory (#917)", () async {
      final read = Completer<List<Workout>>();
      when(local.getWorkoutHistory('u1')).thenAnswer((_) => read.future);
      final syncing = sut.syncPendingWorkouts();
      await pumpEventQueue();
      sut.userId = 'u2';
      final a = two('A', 1);
      read.complete([a]);
      await syncing;

      expect(sut.lookup(a.id), isNull);
    });

    test('a workout fetched for one session, read after it ended, lands in none (#917)', () async {
      final a = two('A', 1)..add(ex('Bench Press'));
      final read = Completer<Workout?>();
      when(local.getWorkout('u1', a.id)).thenAnswer((_) => read.future);
      final fetching = sut.fetchWorkout(a.id);
      await pumpEventQueue();
      sut.userId = 'u2';
      read.complete(a);
      await fetching;

      expect(sut.lookup(a.id), isNull);
    });

    test("a mirror copy read before an answer was taken in doesn't put the unsent copy back (#917)", () async {
      final a = two('A', 1);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      when(remote.saveWorkout(any)).thenThrow(Exception('offline'));
      await sut.syncPendingWorkouts();
      // the pass's mirror read is out when the save's answer lands
      final read = Completer<List<Workout>>();
      when(local.getWorkoutHistory('u1')).thenAnswer((_) => read.future);
      final answer = Completer<Workout>();
      var sends = 0;
      when(remote.saveWorkout(any)).thenAnswer((_) {
        sends++;
        return answer.future;
      });
      await sut.saveWorkout(sut.lookup(a.id)!);
      final syncing = sut.syncPendingWorkouts();
      await pumpEventQueue();
      answer.complete(Workout.fromJson({...a.toMap(), 'synced': true}));
      await pumpEventQueue();
      read.complete([a]);
      await syncing;

      expect(sut.lookup(a.id)?.synced, isTrue);
      expect(sends, 1, reason: 'landed: never sent again');
    });

    test("a PATCH's echo, landing on a workout owing an edit, takes only the times (#917)", () async {
      final a = two('A', 1)..add(ex('Bench Press'));
      when(local.getWorkoutHistory('u1')).thenAnswer(
        (_) async => [
          Workout.fromJson({...a.toMap(), 'synced': true}),
        ],
      );
      await sut.syncPendingWorkouts();
      when(remote.editWorkout(any)).thenThrow(Exception('offline'));
      final edited = Workout.fromJson({...sut.lookup(a.id)!.toMap(), 'name': 'sets edited'});
      await sut.editWorkout(edited);
      final echo = Workout.fromJson({...a.toMap(), 'synced': true, 'start': '2026-01-01T08:00:00.000Z'});
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end')),
      ).thenAnswer((_) async => echo);

      await sut.editWorkoutTimes(a.id, start: DateTime.utc(2026, 1, 1, 8));
      await pumpEventQueue();

      expect(sut.lookup(a.id)?.name, 'sets edited', reason: "the echo's copy is the server's, before the edit");
      expect(sut.lookup(a.id)?.start, echo.start);
    });

    test("an answer this build can't read is said once, as it lands (#917)", () async {
      final errors = <Object?>[];
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(),
          onError: (e, {stacktrace}) => errors.add(e),
        ),
      )..userId = 'u1';
      final a = two('A', 1);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      when(remote.saveWorkout(any)).thenThrow(const UnreadAnswer());
      when(remote.editWorkout(any)).thenThrow(const UnreadAnswer());

      await sut.syncPendingWorkouts();
      await sut.editWorkout(Workout.fromJson({...sut.lookup(a.id)!.toMap(), 'name': 'edited'}));
      await pumpEventQueue();

      expect(errors.whereType<UnreadAnswer>(), hasLength(2));
      expect(sut.lookup(a.id)?.synced, isTrue, reason: 'the edit landed, as sent');
    });

    test("an edit made while the pass reads the mirror isn't taken back by the mirror's older copy (#917)", () async {
      final a = two('A', 1);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      await sut.syncPendingWorkouts().catchError((_) {});
      final read = Completer<List<Workout>>();
      when(local.getWorkoutHistory('u1')).thenAnswer((_) => read.future);
      when(remote.saveWorkout(any)).thenThrow(Exception('offline'));
      when(remote.editWorkout(any)).thenThrow(Exception('offline'));

      final syncing = sut.syncPendingWorkouts();
      await pumpEventQueue();
      await sut.editWorkout(Workout.fromJson({...sut.lookup(a.id)!.toMap(), 'name': 'A edited'}));
      read.complete([a]);
      await syncing;

      expect(sut.lookup(a.id)?.name, 'A edited');
    });

    test('a refusal with nobody to tell of it is never kept: owed, and sent again at the next launch (#917)', () async {
      final tries = _LaunchCounts();
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(tries: tries),
        ),
      )..userId = 'u1';
      final a = two('A', 1);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      when(remote.saveWorkout(any)).thenThrow(refusedAs({'code': 'invalid_workout'}));

      await sut.syncPendingWorkouts();
      clearInteractions(remote);
      await sut.syncPendingWorkouts();
      verifyNever(remote.saveWorkout(any));
      // the next launch
      final next = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(tries: tries),
        ),
      )..userId = 'u1';
      await next.syncPendingWorkouts();

      verify(remote.saveWorkout(any)).called(1);
      expect(tries.counts.keys.where((key) => key.$1 == 'workout refused'), isEmpty);
    });

    test('an exercise it names unknown, with nothing to say whether it is owed, is no refusal (#917)', () async {
      final tries = _LaunchCounts();
      final sut =
          _built(
              Workouts(
                service: local,
                remoteService: remote,
                remote: testAccess(tries: tries),
              ),
            )
            ..userId = 'u1'
            ..hearsRefusals = true;
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [two('A', 1)]);
      when(remote.saveWorkout(any)).thenThrow(refusedAs({'code': 'unknown_exercise'}));

      await sut.syncPendingWorkouts();

      expect(tries.counts.keys.where((key) => key.$1.startsWith('workout refused')), isEmpty);
    });

    test("a refusal for this build's skips is kept apart from the server's own (#917)", () async {
      final tries = _LaunchCounts();
      Workouts launch() =>
          _built(
              Workouts(
                service: local,
                remoteService: remote,
                remote: testAccess(tries: tries),
              ),
            )
            ..userId = 'u1'
            ..hearsRefusals = true;
      final a = two('A', 1);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      when(remote.saveWorkout(any)).thenThrow(TypeError());

      for (final _ in Iterable<void>.generate(3)) {
        await launch().syncPendingWorkouts();
      }

      expect(tries.counts.keys.where((key) => key.$1 == 'workout refused'), isEmpty);
      expect(tries.counts.keys.where((key) => key.$1 == 'workout refused for its skips'), hasLength(1));
    });

    test('a failure said, then landed, is said again when the next write fails (#917)', () async {
      final errors = <Object?>[];
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(),
          onError: (e, {stacktrace}) => errors.add(e),
          worker: SyncWorker(backoff: const [Duration(milliseconds: 10)]),
        ),
      )..userId = 'u1';
      final a = two('A', 1)..add(ex('Bench Press'));
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      when(remote.saveWorkout(any)).thenThrow(const ServerFailed(503));
      await sut.syncPendingWorkouts();
      when(remote.saveWorkout(any)).thenAnswer(
        (i) async => Workout.fromJson({...(i.positionalArguments.first as Workout).toMap(), 'synced': true}),
      );
      // its backoff waited out, as a resume waits it out too: its next try
      clearInteractions(remote);
      await untilCalled(remote.saveWorkout(any));
      await sut.sending;
      when(remote.editWorkout(any)).thenThrow(const ServerFailed(503));

      await sut.editWorkout(Workout.fromJson({...sut.lookup(a.id)!.toMap(), 'name': 'edited'}));
      await pumpEventQueue();

      expect(errors.whereType<ServerFailed>(), hasLength(2));
    });

    test('an edit that empties a workout, as the session changes, is stored in none (#917)', () async {
      final a = two('A', 1)..add(ex('Bench Press'));
      when(local.getWorkoutHistory('u1')).thenAnswer(
        (_) async => [
          Workout.fromJson({...a.toMap(), 'synced': true}),
        ],
      );
      await sut.syncPendingWorkouts();
      final deleting = Completer<void>();
      when(local.deleteWorkout(a.id)).thenAnswer((_) => deleting.future);
      clearInteractions(local);

      final editing = sut.editWorkout(Workout.fromJson({...a.toMap(), 'exercises': <Map>[]}));
      await pumpEventQueue();
      sut.userId = 'u2';
      deleting.complete();
      await editing;

      verifyNever(local.finishWorkout(any, any));
    });

    test("a PATCH's stripped echo on a workout held whole clears what it owed (#917)", () async {
      final a = Workout.fromJson({...(two('A', 1)..add(ex('Bench Press'))).toMap(), 'synced': true});
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      await sut.syncPendingWorkouts();
      final echo = Workout.fromJson({...a.toMap(), 'exercises': <Map>[], 'synced': true});
      when(remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'))).thenAnswer((_) async => echo);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => null);

      await sut.editWorkoutTimes(a.id, start: DateTime.utc(2026, 1, 1, 0, 30));
      await pumpEventQueue();
      clearInteractions(remote);
      await sut.syncPendingWorkouts();

      verifyNever(remote.saveWorkout(any));
    });

    test('a resend with no answer is said once a launch, not at every pass (#917)', () async {
      final errors = <Object?>[];
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(),
          onError: (e, {stacktrace}) => errors.add(e),
        ),
      )..userId = 'u1';
      final a = two('A', 1);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a]);
      when(remote.saveWorkout(any)).thenThrow(const ServerFailed(503));

      await sut.syncPendingWorkouts();
      await sut.syncPendingWorkouts();

      expect(errors.whereType<ServerFailed>(), hasLength(1));
    });

    test('a refusal answered after the session changed is not counted against the next (#917)', () async {
      final tries = _LaunchCounts();
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(tries: tries),
        ),
      )..userId = 'u1';
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [two('A', 1)]);
      when(remote.saveWorkout(any)).thenAnswer((_) async {
        sut.userId = 'u2';
        throw refusedAs({'code': 'invalid_workout'});
      });

      await sut.syncPendingWorkouts();

      expect(tries.counts.keys.where((key) => key.$1 == 'workout refused'), isEmpty);
    });

    test("a page's copies are stored in one write (#917)", () async {
      final held = Workout.fromJson({...two('A', 1).toMap(), 'synced': true});
      final other = Workout.fromJson({...two('B', 2).toMap(), 'synced': true});
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => []);
      when(remote.getWorkouts(any, pageSize: anyNamed('pageSize'))).thenAnswer((_) async => [held, other]);
      clearInteractions(local);

      await sut.initHistory();

      verify(local.storeWorkoutHistory(argThat(hasLength(2)), 'u1')).called(1);
    });

    test('a resend with no answer stops the pass: the rest would fare the same (#917)', () async {
      final a = Workout(name: 'A')
        ..start = DateTime.utc(2026, 1, 1)
        ..end = DateTime.utc(2026, 1, 1, 1);
      final b = Workout(name: 'B')
        ..start = DateTime.utc(2026, 1, 2)
        ..end = DateTime.utc(2026, 1, 2, 1);
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [a, b]);
      when(remote.saveWorkout(any)).thenThrow(Exception('offline'));
      clearInteractions(remote);

      await sut.syncPendingWorkouts();

      verify(remote.saveWorkout(any)).called(1);
    });

    test('what waits for a workout waits for its resend too (#917)', () async {
      final gate = Completer<Workout>();
      await sut.startWorkout(source: .blank, name: 'Legs');
      when(remote.saveWorkout(any)).thenThrow(Exception('offline'));
      final done = (await sut.finishActiveWorkout())!;
      await sut.sending;
      when(remote.saveWorkout(any)).thenAnswer((_) => gate.future);

      final resend = sut.syncPendingWorkouts();
      await pumpEventQueue();
      var landed = false;
      unawaited(sut.landed(done.id).then((_) => landed = true));
      await pumpEventQueue();
      expect(landed, isFalse, reason: 'the resend is still out');

      gate.complete(done);
      await resend;
      await pumpEventQueue();
      expect(landed, isTrue);
    });

    test('a finish decided earlier than it arrives ends the workout when it was decided', () async {
      await sut.startWorkout(source: .blank, name: 'Legs');
      final active = sut.activeWorkout!;
      final decided = DateTime.now().subtract(const Duration(minutes: 20));

      await sut.finishActiveWorkout(at: decided);

      expect(active.end, decided.toUtc());
    });

    test('a set typed into but never ticked is kept by the finish, a prescribed one is not', () async {
      // What separates the two dialogs the user can meet on Finish, and what
      // decides whether the set they just typed survives the save.
      await sut.startWorkout(source: .blank, name: 'Push');
      await sut.startExercise(bench);
      final exercise = sut.activeWorkout!.first;
      exercise.add(exercise.first.copy());
      final [typed, prescribed] = exercise.toList();

      // both carry values — a template's sets arrive this way — but only one
      // of them came from the user's fingers
      typed.setMeasurements(weight: 60, reps: 8);
      prescribed.setMeasurements(weight: 135, reps: 5);
      sut.markEdited(typed);

      expect(sut.activeWorkout!.isStarted, isFalse, reason: 'nothing is ticked');
      expect(sut.activeWorkoutHasContent, isTrue, reason: 'so Finish must not offer only a discard');

      expect(sut.hasTypedButUntickedSets, isTrue, reason: 'so the finish has something to ask about');

      // the user answers "save them as completed"
      sut.completeTypedSets();
      await sut.finishActiveWorkout();

      expect(typed.isCompleted, isTrue, reason: 'the set the user logged is kept and marked done');
      expect(prescribed.isCompleted, isFalse, reason: 'a template prescription is not a set anyone did');
      // Taking the offer ticks every typed set, so a count taken afterwards
      // reads zero on the very path that proves the affordance was missed.
      expect(reported.parametersOf('workout_finished')['unticked_sets'], 1);
    });

    test('answering "finish without them" leaves the typed sets unticked, so the save drops them', () async {
      await sut.startWorkout(source: .blank, name: 'Push');
      await sut.startExercise(bench);
      final typed = sut.activeWorkout!.first.first;
      typed.setMeasurements(weight: 60, reps: 8);
      sut.markEdited(typed);

      // the other answer: finish, and do not claim the set was done
      await sut.finishActiveWorkout();

      expect(typed.isCompleted, isFalse);
      expect(reported.parametersOf('workout_finished')['unticked_sets'], 1, reason: 'the same smell, the other answer');
    });

    test('a workout with nothing typed and nothing ticked has no content to keep', () async {
      await sut.startWorkout(source: .blank, name: 'Push');
      await sut.startExercise(bench);
      sut.activeWorkout!.first.first.setMeasurements(weight: 135, reps: 5);

      expect(sut.activeWorkoutHasContent, isFalse, reason: 'only the template spoke; Finish offers the discard');
    });

    test('cancelActiveWorkout removes locally and best-effort deletes remotely', () async {
      final probe = ListenerProbe()..attach(sut);
      await sut.startWorkout(source: .blank, name: 'Arms');
      probe.notifications = 0;
      final id = sut.activeWorkout!.id;

      await sut.cancelActiveWorkout();
      await sut.sending;

      expect(sut.activeWorkout, isNull);
      expect(probe.notifications, 1);
      verify(local.deleteWorkout(id)).called(1);
      // active workouts may have been POST'd via attachImageToActiveWorkout;
      // cancel always tries the remote cleanup (errors swallowed).
      verify(remote.deleteWorkout(id)).called(1);
    });

    test('a cancel is done on the device before the server hears of it (#916)', () async {
      await sut.startWorkout(source: .blank, name: 'Arms');
      final id = sut.activeWorkout!.id;
      final told = Completer<bool>();
      when(remote.deleteWorkout(id)).thenAnswer((_) => told.future);
      addTearDown(() => reset(remote));

      await sut.cancelActiveWorkout();

      // a new workout can start: nothing waits on the server
      expect(sut.activeWorkout, isNull);
      verify(local.deleteWorkout(id)).called(1);
      told.complete(true);
      await sut.sending;
      verify(remote.deleteWorkout(id)).called(1);
    });

    test(
      'an edit is in the mirror before the server answers, and an earlier answer never lands over a later edit (#916)',
      () async {
        clearInteractions(local);
        final first = Workout(name: 'Push')..finish(DateTime.timestamp());
        final answer = Completer<Workout>();
        // never on the server: the first goes as its create
        when(remote.saveWorkout(any)).thenAnswer((_) => answer.future);
        addTearDown(() {
          reset(remote);
          clearInteractions(local);
        });

        await sut.editWorkout(first);
        // kept, unsynced, should the app be killed now
        verify(local.finishWorkout(first, 'u1')).called(1);

        final second = Workout.fromJson({...first.toMap(), 'name': 'Push, renamed'});
        when(remote.editWorkout(any)).thenAnswer((_) async => second);
        // the create out
        await pumpEventQueue();
        await sut.editWorkout(second);

        answer.complete(first);
        await sut.sending;
        expect(sut.lookup(first.id)?.name, 'Push, renamed');
        verify(local.storeWorkoutHistory([second], 'u1')).called(1);
        verifyNever(local.storeWorkoutHistory([first], 'u1'));
      },
    );

    test('one deleted as its finish is queued stays deleted, and the delete goes in its place (#916)', () async {
      await sut.startWorkout(source: .blank, name: 'Arms');
      final id = sut.activeWorkout!.id;
      final pushed = Completer<Workout>();
      final order = <String>[];
      when(remote.saveWorkout(any)).thenAnswer((invocation) {
        order.add('save');
        return pushed.future;
      });
      when(remote.deleteWorkout(id)).thenAnswer((_) async {
        order.add('delete');
        return true;
      });
      addTearDown(() => reset(remote));

      // a slow disk, as a loaded machine gives: the delete is waited for,
      // never a clock
      when(local.deleteWorkout(id)).thenAnswer((_) => Future<void>.delayed(const Duration(milliseconds: 100)));
      final finished = await sut.finishActiveWorkout();
      await sut.deleteWorkout(id);
      await sut.sending;
      pushed.complete(finished!);
      await sut.sending;
      await pumpEventQueue();

      expect(sut.lookup(id), isNull);
      // deleted before its create went: never made, so never sent, and the
      // delete goes in its place
      expect(order, ['delete']);
    });

    test('deleteWorkout removes by id, notifies, local+remote delete', () async {
      // prepare a workout in cache
      await sut.startWorkout(source: .blank, name: 'Temp');
      final id = sut.activeWorkout!.id;
      // switch off active so deleteWorkout path is different from cancel
      await sut.cancelActiveWorkout();
      await sut.sending;

      final probe = ListenerProbe()..attach(sut);

      // clear previous interactions from cancelActiveWorkout
      reset(local);
      reset(remote);

      final revision = sut.historyRevision;
      await sut.deleteWorkout(id);
      await sut.sending;

      expect(sut.lookup(id), isNull);
      expect(probe.notifications, 1);
      // after the row is gone from the mirror: what a program's marks read
      expect(sut.historyRevision, revision + 1);
      verify(local.deleteWorkout(id)).called(1);
      verify(remote.deleteWorkout(id)).called(1);
    });

    test('a delete the device refuses keeps the workout, and says so to the caller (#882)', () async {
      final kept = Workout(name: 'Legs');
      when(local.getWorkoutHistory(any)).thenAnswer((_) async => [kept]);
      await sut.initHistory();
      expect(sut.lookup(kept.id), isNotNull);

      when(local.deleteWorkout(kept.id)).thenThrow(StateError('database is locked'));
      await expectLater(sut.deleteWorkout(kept.id), throwsStateError);

      expect(sut.lookup(kept.id), isNotNull, reason: 'back in History as it was');
      verifyNever(remote.deleteWorkout(kept.id));
    });
  });

  group('exercises and sets', () {
    test('startExercise adds WorkoutExercise, notifies and calls service', () async {
      await sut.startWorkout(source: .blank, name: 'Chest');
      final wid = sut.activeWorkout!.id;

      final probe = ListenerProbe()..attach(sut);
      await sut.startExercise(bench);

      expect(sut.activeWorkout!.toList(), isNotEmpty);
      expect(probe.notifications, 1);
      verify(local.startExercise(wid, any)).called(1);
    });

    test('addSet copies last set and calls service', () async {
      await sut.startWorkout(source: .blank, name: 'Chest');
      await sut.startExercise(bench);
      final we = sut.activeWorkout!.first;
      // have one set by default; add one more
      final probe = ListenerProbe()..attach(sut);
      await sut.addSet(we);

      expect(we.length, 2);
      expect(probe.notifications, 1); // via _forExercise(...)
      verify(local.addSet(we, any)).called(1);
    });

    test('addWarmups puts warm-ups first, in memory and on disk (#158)', () async {
      await sut.startWorkout(source: .blank, name: 'Chest');
      await sut.startExercise(bench);
      final we = sut.activeWorkout!.first;
      await sut.addSet(we);
      final [first, second] = we.toList();
      clearInteractions(local);

      final probe = ListenerProbe()..attach(sut);
      await sut.addWarmups(we, [(weight: 40.0, reps: 5), (weight: 60.0, reps: 3)]);

      expect(we.map((set) => set.setType), [SetType.warmup, SetType.warmup, SetType.normal, SetType.normal]);
      expect(we.take(2).map((set) => (set.weight, set.reps)), [(40.0, 5), (60.0, 3)]);
      expect(we.skip(2), [same(first), same(second)], reason: 'the sets that were there, as they were');
      expect(we.toList()..sort(), we.toList(), reason: 'the server orders by start');
      expect(probe.notifications, 1);
      // written in the order shown: the warm-ups, then the others again
      verifyInOrder([
        local.addSet(we, we.elementAt(0)),
        local.addSet(we, we.elementAt(1)),
        local.removeSet(first),
        local.addSet(we, first),
        local.removeSet(second),
        local.addSet(we, second),
      ]);
    });

    test('addDrop puts a drop after the effort, in memory and on disk (#614)', () async {
      await sut.startWorkout(source: .blank, name: 'Chest');
      await sut.startExercise(bench);
      final we = sut.activeWorkout!.first;
      await sut.addSet(we);
      final [first, second] = we.toList();
      clearInteractions(local);

      final probe = ListenerProbe()..attach(sut);
      await sut.addDrop(we, first);

      final drop = we.elementAt(1);
      expect(we.toList(), [same(first), same(drop), same(second)]);
      expect(drop.setType, SetType.drop);
      expect(we.toList()..sort(), we.toList(), reason: 'the server orders by start');
      expect(probe.notifications, 1);
      // written in the order shown: the drop, then the set after it again
      verifyInOrder([
        local.addSet(we, drop),
        local.removeSet(second),
        local.addSet(we, second),
      ]);
    });

    // Whoever hears of a set reads the store back, and the store answers in
    // the order it is asked: told before the write, they read the set as it
    // was (#842).
    test('a set changed is with the store before anyone hears of it', () async {
      await sut.startWorkout(source: .blank, name: 'Chest');
      await sut.startExercise(bench);
      final we = sut.activeWorkout!.first;
      await sut.addSet(we);
      final set = we.first;

      final order = <String>[];
      when(local.storeMeasurements(any)).thenAnswer((_) async => order.add('stored'));
      when(local.markSetAsComplete(any)).thenAnswer((_) async => order.add('stored'));
      when(local.markSetAsIncomplete(any)).thenAnswer((_) async => order.add('stored'));
      when(local.removeSet(any)).thenAnswer((_) async => order.add('stored'));
      when(local.addSet(any, any)).thenAnswer((_) async => order.add('stored'));
      when(local.removeExercise(any)).thenAnswer((_) async => order.add('stored'));
      when(local.startExercise(any, any)).thenAnswer((_) async => order.add('stored'));
      addTearDown(() {
        when(local.addSet(any, any)).thenAnswer((_) async {});
        when(local.removeExercise(any)).thenAnswer((_) async {});
        when(local.startExercise(any, any)).thenAnswer((_) async {});
      });
      void heard() => order.add('heard');
      sut.addListener(heard);
      addTearDown(() => sut.removeListener(heard));

      for (final (name, change) in <(String, Future<void>? Function())>[
        ('editSet', () => sut.editSet(set, weight: 100, reps: 5)),
        ('storeMeasurements', () => sut.storeMeasurements(set)),
        ('setSetType', () => sut.setSetType(set, .warmup)),
        ('setRpe', () => sut.setRpe(set, 8)),
        ('setSides', () => sut.setSides(set, .left)),
        ('markSetAsComplete', () => sut.markSetAsComplete(we, set)),
        ('markSetAsIncomplete', () => sut.markSetAsIncomplete(we, set)),
        ('removeSet', () => sut.removeSet(we, set)),
        ('addSet', () => sut.addSet(we)),
        ('removeExercise', () => sut.removeExercise(we)),
        ('startExercise', () => sut.startExercise(bench)),
      ]) {
        order.clear();
        await change();
        expect(order, ['stored', 'heard'], reason: name);
      }

      // several writes, the sets behind written again: all of them before
      // the one notification
      final again = sut.activeWorkout!.last;
      await sut.addSet(again);
      await sut.addSet(again);
      for (final (name, change) in <(String, Future<void> Function())>[
        ('addDrop', () => sut.addDrop(again, again.first)),
        ('addWarmups', () => sut.addWarmups(again, [(weight: 40.0, reps: 5)])),
      ]) {
        order.clear();
        await change();
        expect(order.where((each) => each == 'heard'), hasLength(1), reason: name);
        expect(order.last, 'heard', reason: name);
        expect(order.length, greaterThan(2), reason: name);
      }
    });

    // "Next" is counted from the set last ticked: gone from the workout, it
    // is nowhere to count from, and looking for it there threw.
    test('the set last ticked is forgotten once it, its exercise or its workout is gone', () async {
      Future<(WorkoutExercise, ExerciseSet)> ticked() async {
        await sut.startExercise(bench);
        final we = sut.activeWorkout!.last;
        await sut.addSet(we);
        await sut.markSetAsComplete(we, we.first);
        expect(sut.nextIncomplete?.$2, we.last);
        return (we, we.first);
      }

      await sut.startWorkout(source: .blank, name: 'Chest');
      final (first, set) = await ticked();
      await sut.removeSet(first, set);
      expect(sut.latestMarkedSet, isNull);
      expect(sut.nextIncomplete, isNull);

      final (second, _) = await ticked();
      await sut.removeExercise(second);
      expect(sut.latestMarkedSet, isNull);
      expect(sut.nextIncomplete, isNull);

      await ticked();
      await sut.cancelActiveWorkout();
      await sut.startWorkout(source: .blank, name: 'Legs');
      expect(sut.latestMarkedSet, isNull, reason: 'a tick of the workout before is not one of this');
      expect(sut.nextIncomplete, isNull);
    });

    test('a set the store refuses outright to remove is still gone from the workout', () async {
      await sut.startWorkout(source: .blank, name: 'Chest');
      await sut.startExercise(bench);
      final we = sut.activeWorkout!.first;
      final set = we.first;
      when(local.removeSet(any)).thenThrow(StateError('closed'));
      addTearDown(() => when(local.removeSet(any)).thenAnswer((_) async {}));

      // a row swiped away is gone from the list whatever the store says: one
      // still listed after its dismissal is an error of its own
      expect(() => sut.removeSet(we, set), throwsStateError);
      expect(we.contains(set), isFalse);
    });

    test('removeSet removes and calls service', () async {
      await sut.startWorkout(source: .blank, name: 'Chest');
      await sut.startExercise(bench);
      final we = sut.activeWorkout!.first;
      final set = we.first;

      final probe = ListenerProbe()..attach(sut);
      await sut.removeSet(we, set);

      expect(we.contains(set), isFalse);
      expect(probe.notifications, 1);
      verify(local.removeSet(set)).called(1);
    });

    test('removeExercise removes and calls service', () async {
      await sut.startWorkout(source: .blank, name: 'Chest');
      await sut.startExercise(bench);
      final we = sut.activeWorkout!.first;

      final probe = ListenerProbe()..attach(sut);
      await sut.removeExercise(we);

      expect(sut.activeWorkout!.contains(we), isFalse);
      expect(probe.notifications, 1);
      verify(local.removeExercise(we)).called(1);
    });

    test('markSetAsComplete and nextIncomplete reflect state, notify and persist', () async {
      await sut.startWorkout(source: .blank, name: 'Chest');
      await sut.startExercise(bench);
      final we = sut.activeWorkout!.first;
      // ensure two sets
      await sut.addSet(we);
      final first = we.first;
      final second = we.elementAt(1);

      final probe = ListenerProbe()..attach(sut);
      await sut.markSetAsComplete(we, first);

      expect(first.isCompleted, isTrue);
      expect(probe.notifications, 1);
      verify(local.markSetAsComplete(first)).called(1);

      final next = sut.nextIncomplete;
      expect(next, isNotNull);
      expect(next!.$1, we);
      expect(next.$2, second);
      expect(sut.latestMarkedSet, (we, first), reason: 'the anchor "next" is counted from');

      await sut.markSetAsIncomplete(we, first);
      expect(first.isCompleted, isFalse);
      verify(local.markSetAsIncomplete(first)).called(1);
    });

    test('editSet changes a set from outside its row, and says so', () async {
      await sut.startWorkout(source: .blank, name: 'Chest');
      await sut.startExercise(bench);
      final we = sut.activeWorkout!.first;
      final set = we.first;
      await sut.markSetAsComplete(we, set);

      final probe = ListenerProbe()..attach(sut);
      await sut.editSet(set, weight: 62.5, reps: 7);

      expect(set.weight, 62.5);
      expect(set.reps, 7);
      expect(set.isCompleted, isTrue, reason: 'correcting a ticked set leaves it ticked');
      expect(probe.notifications, 1, reason: 'the row and the watch follow what they hear');
      // the set is this test's own, so the count is too — the mock is shared across the file
      verify(local.storeMeasurements(set)).called(1);

      await sut.editSet(set, reps: 8);
      expect(set.weight, 62.5, reason: 'what is not given stays');
      expect(set.reps, 8);
    });

    test('acceptTarget fills what is empty from the bottom of the target, and leaves the rest (#173)', () async {
      await sut.startWorkout(source: .blank, name: 'Chest');
      await sut.startExercise(bench);
      final set = sut.activeWorkout!.first.first
        ..setMeasurements(weight: 60)
        ..target = SetTarget({
          .reps: const TargetRange(min: 6, max: 10),
          .weight: const TargetRange(min: 70),
        });

      final probe = ListenerProbe()..attach(sut);
      await sut.acceptTarget(set);

      expect(set.reps, 6, reason: 'no more than the least it asked for');
      expect(set.weight, 60, reason: 'the prescribed load stays');
      expect(probe.notifications, 1);
      verify(local.storeMeasurements(set)).called(1);

      await sut.acceptTarget(set);
      expect(probe.notifications, 1, reason: 'nothing left to fill is no edit');
    });

    test('acceptTarget leaves a set without a target alone (#173)', () async {
      await sut.startWorkout(source: .blank, name: 'Chest');
      await sut.startExercise(bench);
      final set = sut.activeWorkout!.first.first;

      final probe = ListenerProbe()..attach(sut);
      await sut.acceptTarget(set);

      expect(set.reps, isNull);
      expect(probe.notifications, 0);
    });

    test('setSetType retypes a set, stores it, and says so (#151)', () async {
      await sut.startWorkout(source: .blank, name: 'Chest');
      await sut.startExercise(bench);
      final set = sut.activeWorkout!.first.first;

      final probe = ListenerProbe()..attach(sut);
      await sut.setSetType(set, .warmup);

      expect(set.setType, SetType.warmup);
      expect(probe.notifications, 1);
      verify(local.storeMeasurements(set)).called(1);

      await sut.setSetType(set, .normal);
      expect(set.setType, SetType.normal);
    });

    test('setRpe rates a set and clears it, stored each time (#234)', () async {
      await sut.startWorkout(source: .blank, name: 'Chest');
      await sut.startExercise(bench);
      final set = sut.activeWorkout!.first.first;

      final probe = ListenerProbe()..attach(sut);
      await sut.setRpe(set, 8.5);
      expect(set.rpe, 8.5);
      expect(probe.notifications, 1);

      await sut.setRpe(set, null);
      expect(set.rpe, isNull);
      verify(local.storeMeasurements(set)).called(2);
    });

    test('setSides says which sides a set did, stored each time, and a save carries the word (#624)', () async {
      await sut.startWorkout(source: .blank, name: 'Back');
      await sut.startExercise(bench.copyWith(oneSided: true));
      final set = sut.activeWorkout!.first.first..setMeasurements(weight: 20, reps: 10);
      expect((set.multiplier, set.toMap().containsKey('sides')), (2, false), reason: 'both, and nothing said yet');

      final probe = ListenerProbe()..attach(sut);
      await sut.setSides(set, .left);
      expect((set.sides, set.multiplier, set.volume), (SetSides.left, 1, 200));
      expect(set.toMap(), containsPair('sides', 'left'));
      expect(probe.notifications, 1);

      await sut.setSides(set, .both);
      expect((set.sides, set.volume), (SetSides.both, 400));
      expect(set.toMap(), containsPair('sides', 'both'), reason: 'said, so a side the server holds is taken back');
      verify(local.storeMeasurements(set)).called(2);
    });

    test('a set added after a warm-up is a plain one (#151)', () async {
      await sut.startWorkout(source: .blank, name: 'Chest');
      await sut.startExercise(bench);
      final we = sut.activeWorkout!.first;
      await sut.setSetType(we.first, .warmup);

      await sut.addSet(we);

      expect(we.last.setType, SetType.normal);
      expect(we.first.setType, SetType.warmup, reason: 'the copy is a new set, not a retyped one');
    });

    test('editSet takes a cardio set\'s distance and duration too (#225)', () async {
      final run = Exercise(name: 'Muffin Run', category: .cardio, target: .other);
      await sut.startWorkout(source: .blank, name: 'Run');
      await sut.startExercise(run);
      final set = sut.activeWorkout!.first.first;

      await sut.editSet(set, distance: 5, duration: 1500);
      expect(set.distance, 5);
      expect(set.duration, 1500);

      await sut.editSet(set, duration: 1450);
      expect(set.distance, 5, reason: 'what is not given stays');
      expect(set.duration, 1450);
    });

    test('storeMeasurements delegates to service, and notifies (#282)', () async {
      await sut.startWorkout(source: .blank, name: 'Chest');
      await sut.startExercise(bench);
      final set = sut.activeWorkout!.first.first;
      var notified = 0;
      sut.addListener(() => notified++);

      await sut.storeMeasurements(set);
      verify(local.storeMeasurements(set)).called(1);
      expect(notified, 1, reason: 'a row typing into its set is heard by the watch and the lock screen');
    });

    test('swap and append reorder exercises and notify', () async {
      await sut.startWorkout(source: .blank, name: 'Mix');
      await sut.startExercise(bench);
      await sut.startExercise(squat);
      final a = sut.activeWorkout!.first;
      final b = sut.activeWorkout!.elementAt(1);

      final probe = ListenerProbe()..attach(sut);
      await sut.swap(b, a);
      expect(sut.activeWorkout!.first, b);

      await sut.append(a);
      expect(sut.activeWorkout!.last, a);

      // swap + append each notify once
      expect(probe.notifications, 2);
    });

    test('swap persists the new order', () async {
      await sut.startWorkout(source: .blank, name: 'Mix');
      await sut.startExercise(bench);
      await sut.startExercise(squat);
      await sut.startExercise(press);

      final workoutId = sut.activeWorkout!.id;
      final [a, b, c] = sut.activeWorkout!.toList();

      await sut.swap(c, b);

      expect(sut.activeWorkout!.toList(), [a, c, b]);
      verify(local.saveExerciseOrder([a.id, c.id, b.id], workoutId)).called(1);
    });

    test('append persists the new order', () async {
      await sut.startWorkout(source: .blank, name: 'Mix');
      await sut.startExercise(bench);
      await sut.startExercise(squat);

      final workoutId = sut.activeWorkout!.id;
      final [a, b] = sut.activeWorkout!.toList();

      await sut.append(a);

      expect(sut.activeWorkout!.toList(), [b, a]);
      verify(local.saveExerciseOrder([b.id, a.id], workoutId)).called(1);
    });

    test('renameWorkout calls local service and notifies', () async {
      await sut.startWorkout(source: .blank, name: 'Old');
      final id = sut.activeWorkout!.id;
      final probe = ListenerProbe()..attach(sut);

      await sut.renameWorkout('New');

      expect(sut.activeWorkout!.name, 'New');
      expect(probe.notifications, 1);
      verify(local.updateWorkout(workoutId: id, name: 'New')).called(1);
    });
  });

  group('init and history', () {
    test('init calls getActiveWorkout and sets active when available, notifies', () async {
      final w = Workout(name: 'FromLocal');
      when(local.getActiveWorkout('u1')).thenAnswer((_) async => w);

      final probe = ListenerProbe()..attach(sut);
      await sut.init();

      expect(sut.activeWorkout, isNotNull);
      expect(probe.notifications, 1);
    });

    test('init keeps a workout started before it ran, rather than the stored one (#723)', () async {
      await sut.startWorkout(source: .blank, name: 'Live');
      final live = sut.activeWorkout;
      when(local.getActiveWorkout('u1')).thenAnswer((_) async => Workout(name: 'Stored'));

      await sut.init();

      expect(sut.activeWorkout, same(live));
      expect(sut.hasResolvedActiveWorkout, isTrue);
    });

    test('init resolves the active workout even when there is none, and a sign-out forgets it', () async {
      when(local.getActiveWorkout('u1')).thenAnswer((_) async => null);
      expect(sut.hasResolvedActiveWorkout, isFalse, reason: 'not loaded yet is not "none"');

      final probe = ListenerProbe()..attach(sut);
      await sut.init();

      expect(sut.hasActiveWorkout, isFalse);
      expect(sut.hasResolvedActiveWorkout, isTrue);
      expect(probe.notifications, 1, reason: 'listeners must hear that "none" is now an answer');

      sut.onSignOut();
      expect(sut.hasResolvedActiveWorkout, isFalse);
    });

    // a start is UTC; the month is the user's (#619). Run under a zone west
    // of Greenwich (TZ=America/Toronto) to see the two differ.
    test('byMonth files a workout under the month it started on the user\'s clock', () async {
      final evening = Workout(name: 'Evening')..start = DateTime(2026, 11, 30, 21).toUtc();
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [evening..finish(evening.start)]);
      when(local.getWorkoutGallery(userId: 'u1')).thenAnswer((_) async => ProgressGalleryResponse(images: []));
      when(
        remote.getWorkoutGallery(cursor: anyNamed('cursor')),
      ).thenAnswer((_) async => ProgressGalleryResponse.fromJson({'images': []}));

      // the mocks are the file's: later tests count calls from here
      addTearDown(() {
        clearInteractions(local);
        clearInteractions(remote);
      });
      await sut.initHistory();
      expect(sut.byMonth.keys, ['2026-11']);
    });

    test('History has the mirror while the server has not answered (#915)', () async {
      final held = Workout(name: 'Held');
      final page = Completer<Iterable<Workout>>();
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [held]);
      when(local.getWorkoutGallery(userId: 'u1')).thenAnswer((_) async => ProgressGalleryResponse(images: []));
      when(remote.getWorkouts(any, pageSize: anyNamed('pageSize'))).thenAnswer((_) => page.future);
      addTearDown(() {
        clearInteractions(local);
        clearInteractions(remote);
      });

      var shown = false;
      unawaited(sut.historyShown.then((_) => shown = true));
      final reading = sut.initHistory();
      await pumpEventQueue();

      expect(sut.historyInitialized, isTrue);
      expect(shown, isTrue);
      expect(sut.lookup(held.id), isNotNull);

      page.complete(const []);
      await reading;
      when(remote.getWorkouts(any, pageSize: anyNamed('pageSize'))).thenAnswer((_) async => <Workout>[]);
    });

    test('an empty mirror waits for the first page, which an older page then follows (#915)', () async {
      final page = Completer<Iterable<Workout>>();
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => <Workout>[]);
      when(local.getWorkoutGallery(userId: 'u1')).thenAnswer((_) async => ProgressGalleryResponse(images: []));
      when(remote.getWorkouts(any, pageSize: anyNamed('pageSize'), since: anyNamed('since')))
          .thenAnswer((_) => page.future);
      addTearDown(() {
        clearInteractions(local);
        clearInteractions(remote);
      });

      final reading = sut.initHistory();
      await pumpEventQueue();
      // a new device: no "no workouts" before the server had its say
      expect(sut.historyInitialized, isFalse);
      // and the tail doesn't ask for the first page a second time
      await sut.loadMoreHistory();
      verify(remote.getWorkouts(any, pageSize: anyNamed('pageSize'), since: anyNamed('since'))).called(1);

      page.complete([Workout(name: 'Theirs')]);
      await reading;
      expect(sut.historyInitialized, isTrue);
      when(remote.getWorkouts(any, pageSize: anyNamed('pageSize'))).thenAnswer((_) async => <Workout>[]);
    });

    test('initHistory: uses local if present, otherwise remote + store', () async {
      // case 1: local present
      final w1 = Workout(name: 'w1');
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [w1]);
      when(local.getWorkoutGallery(userId: 'u1')).thenAnswer((_) async => ProgressGalleryResponse(images: []));
      when(
        remote.getWorkoutGallery(cursor: anyNamed('cursor')),
      ).thenAnswer(
        (_) async {
          return ProgressGalleryResponse.fromJson({'images': []});
        },
      );

      final probe1 = ListenerProbe()..attach(sut);
      await sut.initHistory();
      expect(sut.historyInitialized, isTrue);
      expect(sut.lookup(w1.id), w1);
      expect(probe1.notifications, 2);

      // reset and test remote path
      sut.onSignOut();
      sut.userId = 'u1';
      final w2 = Workout(name: 'w2');
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => <Workout>[]);
      when(local.getWorkoutGallery(userId: 'u1')).thenAnswer((_) async => ProgressGalleryResponse(images: []));
      when(remote.getWorkouts(any, pageSize: anyNamed('pageSize'))).thenAnswer((_) async => [w2]);

      final probe2 = ListenerProbe()..attach(sut);
      await sut.initHistory();

      verify(local.storeWorkoutHistory([w2], 'u1')).called(1);
      expect(sut.lookup(w2.id), w2);
      expect(probe2.notifications, 2);
    });

    test('the newest page deletes nothing: a workout it does not list is the feed\'s to remove (#885)', () async {
      // a page is the newest twenty the server could read; one it leaves out
      // may be older by id, or a shape this build cannot read. Before the
      // feed, absence from the page's range was taken for a delete
      // elsewhere, and cost workouts the server still held (#113)
      Workout held(String id) => Workout.fromJson({
        'id': id,
        'start': '2026-08-05T10:00:00.000Z',
        'end': '2026-08-05T11:00:00.000Z',
        'exercises': [],
      });
      final listed = held('019e0000-0010-7000-8000-000000000000');
      final unlisted = held('019e0000-0020-7000-8000-000000000000');
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [listed, unlisted]);
      when(local.getWorkoutGallery(userId: 'u1')).thenAnswer((_) async => ProgressGalleryResponse(images: []));
      when(remote.getWorkouts(any, pageSize: anyNamed('pageSize'))).thenAnswer((_) async => [listed]);
      clearInteractions(local);

      await sut.initHistory();

      expect(sut.lookup(unlisted.id), isNotNull);
      verifyNever(local.deleteWorkout(any));
    });

    group('finishing reports what landed', () {
      test(
        'gives back the device\'s copy at once, under the id the app minted, and the server\'s follows (#916)',
        () async {
          // anything that refers to the session afterwards — a goal rung crediting
          // it, most of all — uses the id it came back with; the server keeps the
          // one it was sent (heart-api#66), so that is the local id, now synced
          await sut.startWorkout(source: .blank, name: 'Chest');
          final localId = sut.activeWorkout!.id;
          final confirmed = Workout.fromJson({
            'id': localId,
            'start': DateTime.utc(2026, 8, 11).toIso8601String(),
            'end': DateTime.utc(2026, 8, 11, 1).toIso8601String(),
            'exercises': [],
          });
          when(remote.saveWorkout(any)).thenAnswer((_) async => confirmed);

          final finished = await sut.finishActiveWorkout();

          expect(finished?.id, localId);
          // finished on the device: the server's word is behind it
          expect(finished?.synced, isFalse);
          await sut.sending;
          expect(sut.lookup(localId)?.synced, isTrue);
          // the finish, then the server's copy: each written before it is said
          expect(sut.historyRevision, 2);
          expect(await sut.finishing, isNotNull);
          verifyNever(local.deleteWorkout(any));
        },
      );

      test('falls back to the local copy when the push fails', () async {
        // the workout is still real and still finished; only the server has
        // not confirmed it, so its own id is the best there is
        await sut.startWorkout(source: .blank, name: 'Chest');
        final localId = sut.activeWorkout!.id;
        when(remote.saveWorkout(any)).thenThrow(Exception('offline'));

        final finished = await sut.finishActiveWorkout();

        expect(finished?.id, localId);
      });

      test('completes with nothing when there was nothing active', () async {
        expect(await sut.finishActiveWorkout(), isNull);
      });
    });

    group('fetchWorkout falls back to the server', () {
      // the mocks are shared across this file and never reset, so `verify` and
      // `verifyNever` would otherwise pick up calls from earlier tests
      setUp(() {
        clearInteractions(local);
        clearInteractions(remote);
      });

      test('asks the server when the mirror has never seen it', () async {
        // the mirror holds only what has been paged in, so "not here" is
        // usually "not downloaded" — a deep link into older history used to
        // dead-end on exactly this
        final remoteOnly = Workout(name: 'from the server');
        when(local.getWorkout('u1', any)).thenAnswer((_) async => null);
        when(
          remote.getTargetWorkout(
            requesterId: anyNamed('requesterId'),
            targetUserId: anyNamed('targetUserId'),
            workoutId: anyNamed('workoutId'),
          ),
        ).thenAnswer((_) async => remoteOnly);

        expect(await sut.fetchWorkout(remoteOnly.id), isTrue);
        expect(sut.lookup(remoteOnly.id), isNotNull);
      });

      test('caches the user\'s own, so the next launch has it locally', () async {
        final mine = Workout(name: 'mine');
        when(local.getWorkout('u1', any)).thenAnswer((_) async => null);
        when(
          remote.getTargetWorkout(
            requesterId: anyNamed('requesterId'),
            targetUserId: anyNamed('targetUserId'),
            workoutId: anyNamed('workoutId'),
          ),
        ).thenAnswer((_) async => mine);

        await sut.fetchWorkout(mine.id);

        verify(local.storeWorkoutHistory([mine], 'u1')).called(1);
      });

      test('does not cache a connection\'s session', () async {
        // the mirror is the user's own: storing someone else's workout would
        // leak into their history, their aggregation, and every goal measured
        // against it
        final theirs = Workout(name: 'a friend\'s');
        when(local.getWorkout('u1', any)).thenAnswer((_) async => null);
        when(
          remote.getTargetWorkout(
            requesterId: anyNamed('requesterId'),
            targetUserId: anyNamed('targetUserId'),
            workoutId: anyNamed('workoutId'),
          ),
        ).thenAnswer((_) async => theirs);

        expect(await sut.fetchWorkout(theirs.id, ownerId: 'someone-else'), isTrue);
        verifyNever(local.storeWorkoutHistory([theirs], 'u1'));
      });

      test('reports failure when the server will not produce it either', () async {
        // only now does "gone" mean gone — the caller can say so honestly
        when(local.getWorkout('u1', any)).thenAnswer((_) async => null);
        when(
          remote.getTargetWorkout(
            requesterId: anyNamed('requesterId'),
            targetUserId: anyNamed('targetUserId'),
            workoutId: anyNamed('workoutId'),
          ),
        ).thenThrow({'error': 'not found', 'code': 'not_found'});

        expect(await sut.fetchWorkout('never-existed'), isFalse);
      });

      test('never asks the server when the mirror already has it', () async {
        final held = Workout(name: 'local');
        when(local.getWorkout('u1', any)).thenAnswer((_) async => held);

        expect(await sut.fetchWorkout(held.id), isTrue);
        verifyNever(
          remote.getTargetWorkout(
            requesterId: anyNamed('requesterId'),
            targetUserId: anyNamed('targetUserId'),
            workoutId: anyNamed('workoutId'),
          ),
        );
      });
    });

    test('fetchWorkout stores and notifies when found', () async {
      final w = Workout(name: 'fetched');
      when(local.getWorkout('u1', any)).thenAnswer((_) async => w);

      final probe = ListenerProbe()..attach(sut);
      await sut.fetchWorkout(w.id);

      // keyed by the workout's own id, as every server copy is
      expect(sut.lookup(w.id), w);
      expect(probe.notifications, 1);
    });
  });

  // the photo strip and the gallery read the sessions in the order they were
  // done (#966): a workout moved in History keeps the id it was made with,
  // and an id made later says nothing of when it was done
  test("progress photos are ordered by their workouts' starts, not their ids (#966)", () async {
    Workout done({required DateTime made, required DateTime start}) {
      return models.Workout.fromJson({
        'id': uuidV7(at: made),
        'name': 'Push',
        'start': start.toIso8601String(),
        'end': start.add(const Duration(hours: 1)).toIso8601String(),
      });
    }

    // made first and moved a month on, then one made later and done between
    final moved = done(made: DateTime.utc(2026, 10, 1), start: DateTime.utc(2026, 11, 26, 8));
    final between = done(made: DateTime.utc(2026, 10, 20), start: DateTime.utc(2026, 11, 10, 8));
    when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [between, moved]);
    when(local.getWorkoutGallery(userId: 'u1')).thenAnswer(
      (_) async => ProgressGalleryResponse(
        images: [
          for (final workout in [between, moved])
            WorkoutImage.local('https://cdn/${workout.id}/photo.jpg', workout.id, Uint8List(1)),
        ],
      ),
    );

    await sut.initHistory();

    expect(sut.images.map((image) => image.workoutId), [moved.id, between.id]);
  });

  group('editWorkoutTimes', () {
    final start = DateTime.utc(2025, 1, 1, 8);
    final end = DateTime.utc(2025, 1, 1, 9);

    Workout patched({String id = 'w1'}) {
      return models.Workout.fromJson({
        'id': id,
        'name': 'Session',
        'start': start.toIso8601String(),
        'end': end.toIso8601String(),
      });
    }

    /// A finished workout History holds, an hour earlier than [start].
    Future<Workout> held(Workouts sut) async {
      // with its sets: a copy without any is a stripped one, the server's to move
      final workout = models.Workout.fromJson({
        ...patched().toMap(),
        'start': start.subtract(const Duration(hours: 1)).toIso8601String(),
        'end': end.subtract(const Duration(hours: 1)).toIso8601String(),
        'exercises': [
          {
            'id': 'w1-ex',
            'exercise': bench.toMap(),
            'sets': [
              {'id': 'w1-set', 'weight': 60, 'reps': 5, 'completed': true},
            ],
          },
        ],
      });
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [workout]);
      when(local.getWorkoutGallery(userId: 'u1')).thenAnswer((_) async => ProgressGalleryResponse(images: []));
      await sut.initHistory();
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => <Workout>[]);
      clearInteractions(local);
      clearInteractions(remote);
      return workout;
    }

    test("an edit made while a move waits for the network is the device's when the move's echo lands (#917)", () async {
      final workout = await held(sut);
      // offline: the move waits
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenThrow(Exception('Connection failed'));
      await sut.editWorkoutTimes('w1', end: end);
      await sut.sending;
      // and the user renames it, still offline
      when(remote.editWorkout(any)).thenThrow(Exception('Connection failed'));
      final renamed = models.Workout.fromJson({...workout.toMap(), 'name': 'Renamed', 'end': end.toIso8601String()});
      await sut.editWorkout(renamed);
      await sut.sending;
      // back online: the move's echo carries the server's old name
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenAnswer((_) async => patched());
      when(remote.editWorkout(any)).thenAnswer((i) async => i.positionalArguments.first as Workout);

      await sut.syncPendingWorkouts();

      expect(sut.lookup('w1')?.name, 'Renamed');
      expect(
        verify(remote.editWorkout(captureAny)).captured.map((each) => (each as Workout).name),
        contains('Renamed'),
      );
    });

    test('moves the times on the device at once, owed, then takes the patched copy (#916)', () async {
      final workout = await held(sut);
      final result = patched();
      final answer = Completer<Workout>();
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenAnswer((_) => answer.future);

      var notified = 0;
      sut.addListener(() => notified++);

      final returned = await sut.editWorkoutTimes('w1', start: start, end: end);

      // shown and kept before the server answers
      expect(returned, same(workout));
      expect((returned?.start, returned?.end), (start, end));
      verify(local.finishWorkout(workout, 'u1')).called(1);
      expect(notified, greaterThanOrEqualTo(1));

      answer.complete(result);
      await sut.sending;
      // the server's times over the held copy, whose sets stay
      expect(sut.lookup('w1')?.end, result.end);
      expect(sut.lookup('w1'), isNotEmpty);
      verify(local.storeWorkoutHistory([result], 'u1')).called(1);
    });

    test('is a no-op returning null when neither start nor end is given', () async {
      clearInteractions(local);
      clearInteractions(remote);
      final returned = await sut.editWorkoutTimes('w1');

      expect(returned, isNull);
      verifyNever(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      );
      verifyNever(local.storeWorkoutHistory(any, any));
    });

    test('a patch that reaches nothing keeps the move, owed and held, no fault reported (#916)', () async {
      final boom = Exception('boom');
      Object? reported;
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          onError: (error, {stacktrace}) => reported = error,
        ),
      )..userId = 'u1';
      final workout = await held(sut);
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenThrow(boom);

      final returned = await sut.editWorkoutTimes('w1', end: end);
      await sut.sending;

      expect(returned?.end, end);
      expect(sut.lookup('w1')?.end, end);
      // nothing reached the server: held for the wake, as out of reach is
      // no fault
      expect(reported, isNull);
      // the unsynced write a sync sends, and no synced one over it
      verify(local.finishWorkout(workout, 'u1')).called(1);
      verifyNever(local.storeWorkoutHistory(any, any));
    });

    test("a move the server refuses is taken back: the server's copy again, nothing owed (#916)", () async {
      final workout = await held(sut);
      final was = workout.end;
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenThrow(refusedAs({'code': 'invalid_times'}, status: 400));

      await sut.editWorkoutTimes('w1', end: end);
      await sut.sending;

      expect(sut.lookup('w1')?.end, was);
      // written back as the server has it, synced: never owed whole, which
      // would put this copy over edits made elsewhere
      verify(local.storeWorkoutHistory([workout], 'u1')).called(1);
      clearInteractions(remote);
      await sut.syncPendingWorkouts();
      verifyNever(remote.saveWorkout(any));
      verifyNever(remote.editWorkout(any));
    });

    test('a move answered 404 for a workout the server has yet to have is kept and owed (#917)', () async {
      // the copy, as another session's mirror would hold it, unsent
      final workout = await held(
        _built(Workouts(service: local, remoteService: remote, remote: testAccess()))..userId = 'u1',
      );
      final unsynced = models.Workout.fromJson({...workout.toMap(), 'synced': false});
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [unsynced]);
      // its create can't land yet
      when(remote.saveWorkout(any)).thenThrow(Exception('offline'));
      await sut.initHistory();
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenThrow(refusedAs({'code': 'not_found'}));

      await sut.editWorkoutTimes('w1', end: end);
      await sut.sending;

      expect(sut.lookup('w1')?.end, end);
    });

    test('a move answered 404 for a workout the server has yet to have is not reported (#917)', () async {
      final workout = await held(sut);
      final errors = <Object?>[];
      final quiet = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(),
          onError: (e, {stacktrace}) => errors.add(e),
        ),
      )..userId = 'u1';
      final unsynced = models.Workout.fromJson({...workout.toMap(), 'synced': false});
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [unsynced]);
      when(remote.saveWorkout(any)).thenThrow(Exception('offline'));
      await quiet.initHistory();
      errors.clear();
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenThrow(refusedAs({'code': 'not_found'}));

      await quiet.editWorkoutTimes('w1', end: end);
      await quiet.sending;

      expect(errors.whereType<ServerRefusal>(), isEmpty);
    });

    test('a move goes after a write of the workout already out (#917)', () async {
      await held(sut);
      final order = <String>[];
      final gate = Completer<void>();
      when(remote.editWorkout(any)).thenAnswer((i) async {
        await gate.future;
        order.add('edit');
        return i.positionalArguments.first as Workout;
      });
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenAnswer((_) async {
        order.add('patch');
        return patched();
      });

      await sut.editWorkout(sut.lookup('w1')!);
      // the write out, its copy sent, before the move
      await pumpEventQueue();
      await sut.editWorkoutTimes('w1', end: end);
      gate.complete();
      await sut.sending;

      // and the row, moved since the edit was sent, goes again as it is now
      expect(order, ['edit', 'patch', 'edit']);
    });

    test('a move the gateway answers, not the API, is kept and owed (#917)', () async {
      await held(sut);
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenThrow(refusedAs({'code': 'gateway_rejected'}, status: 403));

      await sut.editWorkoutTimes('w1', end: end);
      await sut.sending;

      expect(sut.lookup('w1')?.end, end);
    });

    test('a stripped copy waits for the server, and is never owed empty (#916)', () async {
      final stripped = patched();
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [stripped]);
      when(local.getWorkoutGallery(userId: 'u1')).thenAnswer((_) async => ProgressGalleryResponse(images: []));
      await sut.initHistory();
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => <Workout>[]);
      clearInteractions(local);
      final result = patched();
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenAnswer((_) async => result);

      final returned = await sut.editWorkoutTimes('w1', end: end);

      expect(returned, isNotNull);
      verifyNever(local.finishWorkout(any, any));
      verify(local.storeWorkoutHistory([result], 'u1')).called(1);
    });

    /// Each mirror write and each move of [Workouts.historyRevision] heard,
    /// in order (#950): what reads the mirror on the revision reads it when
    /// it moves, so a move heard before the write reads the copy before it.
    List<String> mirrorAndRevision(Workouts sut) {
      final order = <String>[];
      var revision = sut.historyRevision;
      sut.addListener(() {
        if (sut.historyRevision == revision) return;
        revision = sut.historyRevision;
        order.add('revision');
      });
      when(local.storeWorkoutHistory(any, any)).thenAnswer((_) async => order.add('stored'));
      when(local.finishWorkout(any, any)).thenAnswer((_) async => order.add('stored'));
      return order;
    }

    /// Whether the revision was heard to move after the last mirror write.
    Matcher heardAfterTheMirror() => predicate<List<String>>(
      (order) => order.contains('stored') && order.lastIndexOf('revision') > order.lastIndexOf('stored'),
      'the revision moving after the last mirror write',
    );

    test("a held copy's move is heard once the mirror holds the server's copy (#950)", () async {
      await held(sut);
      final order = mirrorAndRevision(sut);
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenAnswer((_) async => patched());

      await sut.editWorkoutTimes('w1', start: start, end: end);
      await sut.sending;

      expect(order, heardAfterTheMirror());
    });

    test("a stripped copy's move is heard once the mirror holds it (#950)", () async {
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [patched()]);
      when(local.getWorkoutGallery(userId: 'u1')).thenAnswer((_) async => ProgressGalleryResponse(images: []));
      await sut.initHistory();
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => <Workout>[]);
      final order = mirrorAndRevision(sut);
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenAnswer((_) async => patched());

      await sut.editWorkoutTimes('w1', end: end);
      await sut.sending;

      expect(order, heardAfterTheMirror());
    });

    test('a refused move taken back is heard once the mirror holds it again (#950)', () async {
      await held(sut);
      final order = mirrorAndRevision(sut);
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenThrow(refusedAs({'code': 'invalid_times'}, status: 400));

      await sut.editWorkoutTimes('w1', end: end);
      await sut.sending;

      expect(order.where((each) => each == 'stored'), hasLength(2), reason: 'the move, then the copy taken back');
      expect(order, heardAfterTheMirror());
    });

    test("an edit's send is heard once the mirror holds the server's copy (#950)", () async {
      final workout = await held(sut);
      final order = mirrorAndRevision(sut);

      await sut.editWorkout(models.Workout.fromJson({...workout.toMap(), 'name': 'Renamed'}));
      await sut.sending;

      expect(order.where((each) => each == 'stored'), hasLength(2), reason: 'the edit, then the copy the server took');
      expect(order, heardAfterTheMirror());
    });

    test('a workout read from the server is heard once the mirror holds it (#950)', () async {
      final order = mirrorAndRevision(sut);
      when(
        remote.getTargetWorkout(
          requesterId: anyNamed('requesterId'),
          targetUserId: anyNamed('targetUserId'),
          workoutId: 'w1',
        ),
      ).thenAnswer((_) async => patched());

      expect(await sut.fetchWorkout('w1'), isTrue);
      await pumpEventQueue();

      expect(order, heardAfterTheMirror());
    });

    test('two moves made before the PATCH goes go in it together (#917)', () async {
      final workout = await held(sut);
      final first = Completer<Workout>();
      var calls = 0;
      Workout echo(Invocation i) => models.Workout.fromJson({
        ...patched().toMap(),
        'start': ((i.namedArguments[#start] as DateTime?) ?? workout.start).toIso8601String(),
        'end': ((i.namedArguments[#end] as DateTime?) ?? workout.end!).toIso8601String(),
      });
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenAnswer((i) {
        calls++;
        return switch (calls) {
          1 => first.future,
          _ => Future.value(echo(i)),
        };
      });
      await sut.editWorkoutTimes('w1', start: start);
      await pumpEventQueue();
      final laterStart = start.add(const Duration(minutes: 5));
      final laterEnd = end.add(const Duration(minutes: 5));

      // both while the first PATCH is out
      await sut.editWorkoutTimes('w1', start: laterStart);
      await sut.editWorkoutTimes('w1', end: laterEnd);
      first.complete(patched());
      await sut.sending;

      final sent = verify(
        remote.patchWorkout(any, start: captureAnyNamed('start'), end: captureAnyNamed('end'), name: anyNamed('name')),
      ).captured;
      expect(sent.sublist(sent.length - 2), [laterStart, laterEnd]);
      expect((sut.lookup('w1')?.start, sut.lookup('w1')?.end), (laterStart, laterEnd));
    });

    test("a stripped copy's move made before sign-in is done is held as a PATCH, never owed as a PUT (#917)", () async {
      var token = false;
      final access = RemoteAccess(
        hasToken: () => token,
        failures: testFailures,
        owedAnswers: testOwedAnswers,
      );
      final sut = _built(Workouts(service: local, remoteService: remote, remote: access))..userId = 'u1';
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [patched()]);
      when(local.getWorkoutGallery(userId: 'u1')).thenAnswer((_) async => ProgressGalleryResponse(images: []));
      await sut.initHistory();
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenAnswer((_) async => patched());
      clearInteractions(remote);

      final shown = await sut.editWorkoutTimes('w1', end: end);
      expect(shown?.end, end, reason: 'the move shown at once');
      // signed in: the leg opens, and what is held goes
      token = true;
      await sut.initHistory();
      await sut.sending;

      verify(remote.patchWorkout('w1', start: null, end: end, name: anyNamed('name'))).called(1);
      verifyNever(remote.editWorkout(any));
      verifyNever(remote.saveWorkout(any));
    });

    test("a stripped copy's move whose PATCH fails is held, and lands on the next try (#917)", () {
      fakeAsync((async) {
        final sut = _built(
          Workouts(
            service: local,
            remoteService: remote,
            remote: testAccess(),
            onError: (_, {stacktrace}) {},
            worker: SyncWorker(backoff: const [Duration(seconds: 1)], clock: () => async.elapsed),
          ),
        )..userId = 'u1';
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [patched()]);
        when(local.getWorkoutGallery(userId: 'u1')).thenAnswer((_) async => ProgressGalleryResponse(images: []));
        unawaited(sut.initHistory());
        async.flushMicrotasks();
        var tries = 0;
        when(
          remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
        ).thenAnswer((_) async {
          // the server failing the first, taking the next
          if (++tries == 1) throw const ServerFailed(503);
          return patched();
        });
        clearInteractions(remote);

        unawaited(sut.editWorkoutTimes('w1', end: end));
        async.elapse(const Duration(seconds: 5));

        expect(tries, 2, reason: 'held, and tried again');
        verify(remote.patchWorkout('w1', start: null, end: end, name: anyNamed('name'))).called(2);
      });
    });

    test("a stripped copy's move is answered with the worker stopped offline (#917)", () async {
      final stripped = patched();
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [stripped]);
      when(local.getWorkoutGallery(userId: 'u1')).thenAnswer((_) async => ProgressGalleryResponse(images: []));
      await sut.initHistory();
      // a send out of reach stops the worker
      when(remote.saveWorkout(any)).thenThrow(Exception('offline'));
      await sut.startWorkout(source: .blank, name: 'Legs');
      sut.activeWorkout!.add(ex('Bench Press'));
      await sut.finishActiveWorkout();
      await sut.sending;
      final result = patched();
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenAnswer((_) async => result);

      final returned = await sut.editWorkoutTimes('w1', end: end);

      expect(returned, isNotNull);
    });

    test("a move's failure said in one session is said again in the next (#917)", () async {
      final errors = <Object?>[];
      final sut = _built(
        Workouts(
          service: local,
          remoteService: remote,
          remote: testAccess(),
          onError: (error, {stacktrace}) => errors.add(error),
        ),
      )..userId = 'u1';
      await held(sut);
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenThrow(const ServerFailed(503));
      await sut.editWorkoutTimes('w1', end: end);
      await sut.sending;
      expect(errors, hasLength(1));

      sut
        ..onSignOut()
        ..userId = 'u1';
      await held(sut);
      await sut.editWorkoutTimes('w1', end: end.add(const Duration(minutes: 1)));
      await sut.sending;

      expect(errors, hasLength(2));
    });

    test(
      "a stripped copy's move out past the deadline tells the editor it is still going, and is sent once (#917)",
      () {
        fakeAsync((async) {
          final sut = _built(
            Workouts(
              service: local,
              remoteService: remote,
              remote: testAccess(),
              worker: SyncWorker(deadline: const Duration(seconds: 30), clock: () => async.elapsed),
            ),
          )..userId = 'u1';
          when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [patched()]);
          when(local.getWorkoutGallery(userId: 'u1')).thenAnswer((_) async => ProgressGalleryResponse(images: []));
          unawaited(sut.initHistory());
          async.flushMicrotasks();
          final slow = Completer<Workout>();
          when(
            remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
          ).thenAnswer((_) => slow.future);
          // the mocks are the file's: count this test's calls alone
          clearInteractions(remote);
          Workout? returned;
          var answered = false;
          unawaited(
            sut.editWorkoutTimes('w1', end: end).then((workout) {
              returned = workout;
              answered = true;
            }),
          );
          async.flushMicrotasks();

          async.elapse(const Duration(seconds: 31));
          expect(answered, isTrue, reason: 'the editor is let go at the deadline');
          expect(returned?.id, 'w1', reason: 'with what the device holds, not "failed"');

          slow.complete(patched());
          async.elapse(const Duration(minutes: 10));
          verify(
            remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
          ).called(1);
        });
      },
    );

    test('two moves of a stripped copy made while its PATCH is out both reach the server (#917)', () async {
      final stripped = patched();
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [stripped]);
      when(local.getWorkoutGallery(userId: 'u1')).thenAnswer((_) async => ProgressGalleryResponse(images: []));
      await sut.initHistory();
      final first = Completer<Workout>();
      var calls = 0;
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenAnswer(
        (_) => switch (++calls) {
          1 => first.future,
          _ => Future.value(patched()),
        },
      );
      final moving = sut.editWorkoutTimes('w1', end: end);
      await pumpEventQueue();
      final laterStart = start.add(const Duration(minutes: 5));
      final laterEnd = end.add(const Duration(minutes: 5));

      final second = sut.editWorkoutTimes('w1', start: laterStart);
      final third = sut.editWorkoutTimes('w1', end: laterEnd);
      first.complete(patched());
      await (moving, second, third).wait;

      final sent = verify(
        remote.patchWorkout(any, start: captureAnyNamed('start'), end: captureAnyNamed('end'), name: anyNamed('name')),
      ).captured;
      expect(sent.sublist(sent.length - 2), [laterStart, laterEnd]);
    });

    test('a refused move goes back to what the server last had, never to before a move that landed (#917)', () async {
      final workout = await held(sut);
      final firstStart = start;
      final refusedStart = start.add(const Duration(minutes: 30));
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenAnswer((i) async {
        if (i.namedArguments[#start] == refusedStart) throw refusedAs({'code': 'invalid_times'});
        return models.Workout.fromJson({
          ...workout.toMap(),
          'start': (i.namedArguments[#start] as DateTime).toIso8601String(),
          'end': (i.namedArguments[#end] as DateTime).toIso8601String(),
        });
      });
      // the first move's PATCH fails, then lands with the whole workout
      var first = true;
      when(
        remote.patchWorkout(
          any,
          start: argThat(equals(firstStart), named: 'start'),
          end: anyNamed('end'),
          name: anyNamed('name'),
        ),
      ).thenAnswer((i) async {
        if (first) {
          first = false;
          throw refusedAs({'code': 'rate_limited'});
        }
        return models.Workout.fromJson({
          ...workout.toMap(),
          'start': firstStart.toIso8601String(),
          'end': (i.namedArguments[#end] as DateTime).toIso8601String(),
        });
      });
      when(remote.saveWorkout(any)).thenAnswer((i) async => i.positionalArguments.first as Workout);
      await sut.editWorkoutTimes('w1', start: firstStart);
      await sut.sending;
      await sut.syncPendingWorkouts();
      await sut.sending;

      await sut.editWorkoutTimes('w1', start: refusedStart);
      await sut.sending;

      expect(sut.lookup('w1')?.start, firstStart);
    });

    test('a move of one end sends that end alone, never the other put back (#917)', () async {
      await held(sut);
      when(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      ).thenAnswer((_) async => patched());

      await sut.editWorkoutTimes('w1', end: end);
      await sut.sending;

      verify(remote.patchWorkout('w1', start: null, end: end, name: anyNamed('name'))).called(1);
    });

    test('nothing held by that id is nothing to move', () async {
      clearInteractions(remote);
      expect(await sut.editWorkoutTimes('elsewhere', end: end), isNull);
      verifyNever(
        remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end'), name: anyNamed('name')),
      );
    });
  });

  group('history pagination', () {
    setUp(() {
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => <Workout>[]);
      when(local.getWorkoutGallery(userId: 'u1')).thenAnswer((_) async => ProgressGalleryResponse(images: []));
    });

    // `Page.hasMore` is authoritative; the next-page cursor the state sends is
    // the id of the last workout in the previous page (the backend's own cursor,
    // `cursorOf: (w) => w.id`).
    void whenFirstPage(List<Workout> items, {required bool more}) {
      when(
        remote.getWorkouts(
          any,
          pageSize: anyNamed('pageSize'),
          since: argThat(isNull, named: 'since'),
        ),
      ).thenAnswer((_) async => models.Page(items: items, hasMore: more));
    }

    void whenPageAfter(String since, List<Workout> items, {required bool more}) {
      when(
        remote.getWorkouts(
          any,
          pageSize: anyNamed('pageSize'),
          since: argThat(equals(since), named: 'since'),
        ),
      ).thenAnswer((_) async => models.Page(items: items, hasMore: more));
    }

    test('a fetch queued before the remote leg closed asks the server nothing (#917)', () async {
      final access = testAccess();
      final sut = _built(Workouts(service: local, remoteService: remote, remote: access))..userId = 'u1';
      await sut.initHistory();
      // the worker busy with a send while the next page is asked for
      final sending = Completer<Workout>();
      when(remote.saveWorkout(any)).thenAnswer((_) => sending.future);
      await sut.startWorkout(source: .blank, name: 'Legs');
      sut.activeWorkout!.add(ex('Bench Press'));
      await sut.finishActiveWorkout();
      await pumpEventQueue();
      clearInteractions(remote);
      final fetching = sut.fetchWorkout('elsewhere');
      // queued behind the send
      await pumpEventQueue();

      // closed before the fetch's turn: the account gone, or a replay opened
      access.account = false;
      sending.complete(Workout(name: 'Legs'));
      await fetching;

      verifyNever(
        remote.getTargetWorkout(
          requesterId: anyNamed('requesterId'),
          targetUserId: anyNamed('targetUserId'),
          workoutId: anyNamed('workoutId'),
        ),
      );
    });

    test('initHistory keeps paging when the backend reports more', () async {
      final w1 = Workout(name: 'w1');
      whenFirstPage([w1], more: true);

      await sut.initHistory();

      expect(sut.historyInitialized, isTrue);
      expect(sut.hasMoreHistory, isTrue);
      expect(sut.lookup(w1.id), w1);
    });

    group('what the device still owes the server (#801)', () {
      late _Owed owed;
      late Workouts sut;
      late List<Object?> errors;

      Workout on(String id, {String name = 'as the server has it', bool synced = true, bool detail = true}) {
        return Workout.fromJson({
          'id': id,
          'name': name,
          'start': '2026-09-01T10:00:00.000Z',
          'end': '2026-09-01T11:00:00.000Z',
          'exercises': [
            if (detail)
              {
                'id': '$id-ex',
                'order': 0,
                'started_at': '2026-09-01T10:00:00.000Z',
                'exercise': bench.toMap(),
                'sets': [
                  {
                    'id': '$id-set',
                    'weight': 100,
                    'reps': 5,
                    'completed': true,
                    'started_at': '2026-09-01T10:00:00.000Z',
                  },
                ],
              },
          ],
          'synced': synced ? 1 : 0,
        });
      }

      setUp(() {
        owed = _Owed();
        errors = [];
        // the mocks are the file's: counted from here
        clearInteractions(local);
        clearInteractions(remote);
        sut = _built(
          Workouts(
            service: local,
            remoteService: remote,
            owed: owed,
            remote: testAccess(),
            onError: (error, {stacktrace}) => errors.add(error),
          ),
        )..userId = 'u1';
      });

      test('a page never lands over an edit the server has not heard of', () async {
        // edited offline: the row is unsynced, and the server lists the old copy
        final edited = on('02', name: 'edited here', synced: false);
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [edited]);
        owed.unsent.add('02');
        final stale = on('02');
        final other = on('03');
        whenFirstPage([other, stale], more: false);
        // the push is refused again, so the edit is still owed after launch
        when(remote.saveWorkout(any)).thenThrow(Exception('offline'));

        await sut.initHistory();

        verify(local.storeWorkoutHistory([other], 'u1')).called(1);
        verifyNever(local.storeWorkoutHistory(argThat(contains(stale)), any));
        expect(sut.lookup('02')?.name, 'edited here');
      });

      test('an edit made while a page is being stored is the device\'s still (#917)', () async {
        final held = on('02', name: 'held');
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [held]);
        await sut.initHistory();
        // the mirror's own read, after: nothing of its own to bring
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => []);
        final storing = Completer<void>();
        final listed = on('02', name: 'as the server lists it');
        when(local.storeWorkoutHistory(argThat(contains(listed)), 'u1')).thenAnswer((_) => storing.future);
        when(
          remote.getWorkouts(any, pageSize: anyNamed('pageSize'), since: anyNamed('since')),
        ).thenAnswer((_) async => models.Page(items: [listed], hasMore: false));
        final paging = sut.initHistory();
        await pumpEventQueue();

        // edited here while the page's copy is being stored
        final editing = sut.editWorkout(on('02', name: 'edited here', synced: false));
        storing.complete();
        await editing;
        await paging;

        expect(sut.lookup('02')?.name, 'edited here');
      });

      test("a page never lands over an edit whose mirror write failed: memory's is owed still (#917)", () async {
        final held = on('02', name: 'held');
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [held]);
        await sut.initHistory();
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => []);
        when(remote.editWorkout(any)).thenThrow(Exception('offline'));
        when(local.storeWorkoutHistory(any, 'u1')).thenAnswer((_) async {});
        // the mirror refuses the edit: memory has it, owed, the mirror not
        owed.editFails = true;
        await expectLater(sut.editWorkout(on('02', name: 'edited here', synced: false)), throwsStateError);
        when(
          remote.getWorkouts(any, pageSize: anyNamed('pageSize'), since: anyNamed('since')),
        ).thenAnswer((_) async => models.Page(items: [on('02', name: 'as the server lists it')], hasMore: false));

        await sut.initHistory();

        expect(sut.lookup('02')?.name, 'edited here');
      });

      test("the mirror's own read never takes back an edit whose mirror write failed (#917)", () async {
        final held = on('02', name: 'held');
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [held]);
        await sut.initHistory();
        when(remote.editWorkout(any)).thenThrow(Exception('offline'));
        owed.editFails = true;
        await expectLater(sut.editWorkout(on('02', name: 'edited here', synced: false)), throwsStateError);

        // a resume reads the mirror, which still has the copy before it
        await sut.syncPendingWorkouts();

        expect(sut.lookup('02')?.name, 'edited here');
      });

      test('a delete the server could not be told of is owed, kept out of every page, and sent again', () async {
        final doomed = on('02');
        final other = on('03');
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => []);
        whenFirstPage([other, doomed], more: false);
        await sut.initHistory();
        when(remote.deleteWorkout('02')).thenThrow(Exception('offline'));

        await sut.deleteWorkout('02');
        await sut.sending;

        expect(owed.deletes, {'02'});
        // the server still lists it: it does not come back
        clearInteractions(local);
        await sut.initHistory();
        expect(sut.lookup('02'), isNull);
        verifyNever(local.storeWorkoutHistory(argThat(contains(doomed)), any));
        await sut.syncPendingWorkouts();
        expect(owed.deletes, {'02'}, reason: 'still unreachable: still owed');

        // reachable again
        when(remote.deleteWorkout('02')).thenAnswer((_) async => true);
        await sut.syncPendingWorkouts();
        expect(owed.deletes, isEmpty);
      });

      test('a delete the server refuses is never let go: owed, and said once (#917)', () async {
        final tries = _LaunchCounts();
        final errors = <Object?>[];
        final sut = _built(
          Workouts(
            service: local,
            remoteService: remote,
            owed: owed,
            remote: testAccess(tries: tries),
            onError: (e, {stacktrace}) => errors.add(e),
          ),
        )..userId = 'u1';
        when(remote.deleteWorkout('02')).thenThrow(refusedAs({'code': 'not_yours'}, status: 403));

        await sut.deleteWorkout('02');
        await sut.sending;
        expect(owed.deletes, {'02'}, reason: 'let go, the workout would come back');

        await sut.syncPendingWorkouts();
        await sut.syncPendingWorkouts();
        expect(owed.deletes, {'02'});
        expect(errors, hasLength(1), reason: 'said once, however often it is refused');
      });

      test('a delete of a workout the server no longer has owes nothing', () async {
        when(remote.deleteWorkout('02')).thenThrow(refusedAs({'code': 'not_found'}));

        await sut.deleteWorkout('02');
        await sut.sending;

        expect(owed.deletes, isEmpty);
        expect(errors, isEmpty);
      });

      test('a delete waiting on a send of it, the session changing meanwhile, is owed to its own (#917)', () async {
        final held = on('02', synced: false);
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [held]);
        final out = Completer<Workout>();
        when(remote.saveWorkout(any)).thenAnswer((_) => out.future);
        unawaited(sut.syncPendingWorkouts());
        await pumpEventQueue();
        final deleting = sut.deleteWorkout('02');
        await pumpEventQueue();

        sut.userId = 'u2';
        out.complete(held);
        await deleting;

        expect(owed.deletes, {'02'});
        verifyNever(remote.deleteWorkout('02'));
      });

      test('a delete made while the server is closed to the account for now is owed (#917)', () async {
        final access = testAccess();
        final sut = _built(Workouts(service: local, remoteService: remote, owed: owed, remote: access))..userId = 'u1';
        access.replaying = true;

        await sut.deleteWorkout('02');
        await sut.sending;

        expect(owed.deletes, {'02'});
      });

      test("a delete answered with a 2xx this build can't read is done, said once (#917)", () async {
        when(remote.deleteWorkout('02')).thenThrow(const UnreadAnswer());
        await sut.deleteWorkout('02');
        await sut.sending;
        expect(owed.deletes, isEmpty);

        owed.deletes.add('03');
        when(remote.deleteWorkout('03')).thenThrow(const UnreadAnswer());
        await sut.syncPendingWorkouts();
        expect(owed.deletes, isEmpty);
        expect(errors.whereType<UnreadAnswer>(), hasLength(2));
      });

      test("an owed delete answered with a 2xx this build can't read forgets every count of it (#917)", () async {
        final tries = _LaunchCounts();
        final sut = _built(
          Workouts(
            service: local,
            remoteService: remote,
            owed: owed,
            remote: testAccess(tries: tries),
          ),
        )..userId = 'u1';
        owed.deletes.add('03');
        tries.counts[('workout delete spent', '03', 'u1')] = 1;
        when(remote.deleteWorkout('03')).thenThrow(const UnreadAnswer());

        await sut.syncPendingWorkouts();

        expect(tries.counts.keys.where((key) => key.$2 == '03'), isEmpty);
      });

      test('an owed delete the server keeps failing is said once a launch (#917)', () async {
        owed.deletes.add('03');
        when(remote.deleteWorkout('03')).thenThrow(const ServerFailed(503));

        await sut.syncPendingWorkouts();
        await sut.syncPendingWorkouts();

        expect(errors.whereType<ServerFailed>(), hasLength(1));
        expect(owed.deletes, {'03'});
      });

      test('times moved as the session changes are sent under none (#917)', () async {
        final held = on('02');
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [held]);
        await sut.syncPendingWorkouts();
        final storing = Completer<void>();
        owed.editGate = storing;
        final moving = sut.editWorkoutTimes('02', start: DateTime.utc(2026, 9, 1, 9));
        await pumpEventQueue();
        sut.userId = 'u2';
        storing.complete();
        await moving;
        await pumpEventQueue();

        verifyNever(remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end')));
      });

      test("times moved with an answer this build can't read have landed, as sent (#917)", () async {
        final held = on('02');
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [held]);
        await sut.syncPendingWorkouts();
        when(
          remote.patchWorkout(any, start: anyNamed('start'), end: anyNamed('end')),
        ).thenThrow(const UnreadAnswer());
        clearInteractions(local);

        await sut.editWorkoutTimes('02', start: DateTime.utc(2026, 9, 1, 9));
        await pumpEventQueue();

        // stored as the server's: owed no more
        final stored = verify(local.storeWorkoutHistory(captureAny, 'u1')).captured.single as Iterable<Workout>;
        expect(stored.single.start, DateTime.utc(2026, 9, 1, 9));
        expect(errors.whereType<UnreadAnswer>(), hasLength(1));
      });

      test("a delete the API answers 404 is done, silently; a gateway's is owed (#917)", () async {
        // the gateway's answers back off: a short wait, waited out below
        final sut = _built(
          Workouts(
            service: local,
            remoteService: remote,
            owed: owed,
            remote: testAccess(),
            onError: (error, {stacktrace}) => errors.add(error),
            worker: SyncWorker(backoff: const [Duration(milliseconds: 10)]),
          ),
        )..userId = 'u1';
        // the next try, once the backoff is waited out: a resume waits it
        // out too
        Future<void> backedOff() async {
          clearInteractions(remote);
          await untilCalled(remote.deleteWorkout('03'));
          await sut.sending;
        }

        when(remote.deleteWorkout('02')).thenThrow(refusedAs({'code': 'not_found'}));
        await sut.deleteWorkout('02');
        await sut.sending;
        expect(owed.deletes, isEmpty);
        expect(errors, isEmpty);

        when(remote.deleteWorkout('03')).thenThrow(const ServerFailed(404));
        await sut.deleteWorkout('03');
        await sut.sending;
        expect(owed.deletes, {'03'}, reason: 'a 404 with no code is the gateway: nothing said of the row');

        when(remote.deleteWorkout('03')).thenThrow(refusedAs({'code': 'route_not_found'}, status: 404));
        await backedOff();
        expect(owed.deletes, {'03'});

        when(remote.deleteWorkout('03')).thenThrow(refusedAs({'code': 'not_found'}));
        await backedOff();
        expect(owed.deletes, isEmpty);
      });

      test('an owed delete never gives up: skipped three launches, it is said once and stays owed (#917)', () async {
        final tries = _LaunchCounts();
        owed.deletes.add('02');
        // this build's own failure: counted, and never given up for a delete
        when(remote.deleteWorkout('02')).thenThrow(TypeError());
        for (final _ in Iterable<void>.generate(5)) {
          await (_built(
            Workouts(
              service: local,
              remoteService: remote,
              owed: owed,
              remote: testAccess(tries: tries),
              onError: (e, {stacktrace}) => errors.add(e),
            ),
          )..userId = 'u1').syncPendingWorkouts();
        }

        expect(owed.deletes, {'02'}, reason: 'let go, the workout would come back with the next read');
        expect(errors.whereType<TypeError>(), hasLength(3), reason: 'two skips, then said once more, then quiet');
      });

      test('an owed delete the server keeps failing waits alone: the next still goes (#917)', () async {
        owed.deletes.addAll({'01', '02'});
        when(remote.deleteWorkout('01')).thenThrow(const ServerFailed(503));
        when(remote.deleteWorkout('02')).thenAnswer((_) async => true);

        await sut.syncPendingWorkouts();

        expect(owed.deletes, {'01'});
      });

      test(
        'an owed delete this build cannot send is skipped, the next goes, and it is never let go (#917)',
        () async {
          final tries = _LaunchCounts();
          Workouts launch() => _built(
            Workouts(
              service: local,
              remoteService: remote,
              owed: owed,
              remote: testAccess(tries: tries),
              onError: (error, {stacktrace}) => errors.add(error),
            ),
          )..userId = 'u1';
          owed.deletes.addAll({'01', '02'});
          when(remote.deleteWorkout('01')).thenThrow(TypeError());
          when(remote.deleteWorkout('02')).thenAnswer((_) async => true);

          await launch().syncPendingWorkouts();
          expect(owed.deletes, {'01'}, reason: 'skipped, and the pass went on');
          await launch().syncPendingWorkouts();
          expect(owed.deletes, {'01'});
          await launch().syncPendingWorkouts();
          expect(owed.deletes, {'01'}, reason: 'three launches: said once, and owed still');
        },
      );

      test('an owed delete with no answer stops the pass: the rest would fare the same (#917)', () async {
        owed.deletes.addAll({'01', '02'});
        when(remote.deleteWorkout(any)).thenThrow(Exception('offline'));

        await sut.syncPendingWorkouts();

        verify(remote.deleteWorkout(any)).called(1);
      });

      test('an edit that could not be sent is resent as an edit, never undone by an ignored create', () async {
        final edited = on('02', name: 'edited here', synced: false);
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [edited]);
        final replayed = <Workout>[];
        final sut = _built(
          Workouts(
            service: local,
            remoteService: remote,
            owed: owed,
            // the server has 02 already: the create changes nothing and answers
            // its old copy
            replay: (workout) async {
              replayed.add(workout);
              return (row: on('02'), created: false);
            },
            remote: testAccess(),
          ),
        )..userId = 'u1';
        when(remote.editWorkout(any)).thenAnswer((invocation) async {
          final sent = invocation.positionalArguments.single as Workout;
          return on('02', name: sent.name ?? '');
        });

        await sut.syncPendingWorkouts();

        expect(replayed.single.name, 'edited here');
        verify(remote.editWorkout(edited)).called(1);
        expect(sut.lookup('02')?.name, 'edited here');
        final stored = verify(local.storeWorkoutHistory(captureAny, 'u1')).captured.single as Iterable<Workout>;
        expect(stored.single.name, 'edited here', reason: "the server's old copy is never stored over the edit");
      });

      test("an edit resent, answered with a 2xx this build can't read, still goes as the edit (#917)", () async {
        final edited = on('02', name: 'edited here', synced: false);
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [edited]);
        final sut = _built(
          Workouts(
            service: local,
            remoteService: remote,
            owed: owed,
            // the server had 02 already, and its answer couldn't be read
            replay: (workout) async => throw const UnreadAnswer(),
            remote: testAccess(),
          ),
        )..userId = 'u1';
        when(remote.editWorkout(any))
            .thenAnswer((invocation) async => invocation.positionalArguments.single as Workout);

        await sut.syncPendingWorkouts();

        verify(remote.editWorkout(edited)).called(1);
      });

      test('a finish that could not be sent is created once, and not edited after', () async {
        final finished = on('02', name: 'finished offline', synced: false);
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [finished]);
        final sut = _built(
          Workouts(
            service: local,
            remoteService: remote,
            owed: owed,
            replay: (workout) async => (row: on('02', name: workout.name ?? ''), created: true),
            remote: testAccess(),
          ),
        )..userId = 'u1';

        await sut.syncPendingWorkouts();

        verifyNever(remote.editWorkout(any));
        expect(sut.lookup('02')?.name, 'finished offline');
      });
    });

    group('the workout change feed (#885)', () {
      late _Owed owed;
      late _Feed feed;
      late Workouts sut;
      late List<Object?> errors;

      Workout on(String id, {String name = 'as the server has it', bool synced = true, bool detail = true}) {
        return Workout.fromJson({
          'id': id,
          'name': name,
          'start': '2026-09-01T10:00:00.000Z',
          'end': '2026-09-01T11:00:00.000Z',
          'exercises': [
            if (detail)
              {
                'id': '$id-ex',
                'order': 0,
                'started_at': '2026-09-01T10:00:00.000Z',
                'exercise': bench.toMap(),
                'sets': [
                  {
                    'id': '$id-set',
                    'weight': 100,
                    'reps': 5,
                    'completed': true,
                    'started_at': '2026-09-01T10:00:00.000Z',
                  },
                ],
              },
          ],
          'synced': synced ? 1 : 0,
        });
      }

      WorkoutChangesPage changes({
        List<Workout> workouts = const [],
        List<String> deleted = const [],
        List<Map> unread = const [],
        String? cursor,
        bool more = false,
      }) {
        return WorkoutChangesPage(
          workouts: workouts,
          deleted: [for (final id in deleted) (id: id, deletedAt: DateTime.utc(2026, 12, 1))],
          unread: unread,
          cursor: cursor,
          hasMore: more,
        );
      }

      void whenChanges(String? since, Object Function() answer) {
        when(
          remote.getWorkoutChanges(
            since: argThat(equals(since), named: 'since'),
            limit: anyNamed('limit'),
          ),
        ).thenAnswer(
          (_) async => switch (answer()) {
            final WorkoutChangesPage page => page,
            final Object error => throw error,
          },
        );
      }

      void verifyAsked(String? since, int times) {
        verify(
          remote.getWorkoutChanges(
            since: argThat(equals(since), named: 'since'),
            limit: anyNamed('limit'),
          ),
        ).called(times);
      }

      /// A return to the app far enough after the last read to read again:
      /// the throttle counts from the real clock, which [Workouts.initHistory]
      /// reads by.
      DateTime later(int minutes) => DateTime.now().add(Duration(minutes: minutes));

      setUp(() {
        owed = _Owed();
        feed = _Feed();
        errors = [];
        // the mocks are the file's: counted from here
        clearInteractions(local);
        clearInteractions(remote);
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => []);
        when(local.getWorkoutGallery(userId: 'u1')).thenAnswer((_) async => ProgressGalleryResponse(images: []));
        when(remote.getWorkouts(any, pageSize: anyNamed('pageSize'))).thenAnswer((_) async => <Workout>[]);
        sut = _built(
          Workouts(
            service: local,
            remoteService: remote,
            owed: owed,
            feed: feed,
            remote: testAccess(),
            onError: (error, {stacktrace}) => errors.add(error),
          ),
        )..userId = 'u1';
      });

      test(
        'a workout the feed deleted while a merge waited for its turn is not put back by the merge (#917)',
        () async {
          final held = on('01', name: 'held');
          when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [held]);
          await sut.initHistory();
          await sut.historyFollowed;
          // the row's turn held by a read of it being stored
          final storing = Completer<void>();
          when(local.getWorkout('u1', '01')).thenAnswer((_) async => null);
          when(
            remote.getTargetWorkout(
              requesterId: anyNamed('requesterId'),
              targetUserId: anyNamed('targetUserId'),
              workoutId: '01',
            ),
          ).thenAnswer((_) async => held);
          when(local.storeWorkoutHistory(any, 'u1')).thenAnswer((_) => storing.future);
          final fetching = sut.fetchWorkout('01');
          await pumpEventQueue();
          // the feed deletes it, behind that turn; a pass's merge behind the delete
          whenChanges(feed.cursor, () => changes(deleted: ['01'], cursor: 'c2'));
          final refreshing = sut.refreshHistory(now: later(5));
          await pumpEventQueue();
          final syncing = sut.syncPendingWorkouts();
          await pumpEventQueue();
          storing.complete();
          await Future.wait([fetching, refreshing, syncing]);

          expect(sut.lookup('01'), isNull);
        },
      );

      test(
        'a feed delete of a workout the device owes an edit of keeps the edit: its send answers for it (#917)',
        () async {
          final kept = on('01', name: 'kept');
          when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [kept]);
          await sut.initHistory();
          await sut.historyFollowed;
          final page = Completer<WorkoutChangesPage>();
          when(
            remote.getWorkoutChanges(since: anyNamed('since'), limit: anyNamed('limit')),
          ).thenAnswer((_) => page.future);
          final refreshing = sut.refreshHistory(now: later(5));
          await pumpEventQueue();
          // edited here, and the edit lands, while the feed is read
          await sut.editWorkout(Workout.fromJson({...kept.toMap(), 'name': 'edited'}));
          await pumpEventQueue();
          page.complete(changes(deleted: ['01'], cursor: 'c2'));
          await refreshing;

          expect(sut.lookup('01')?.name, 'edited');
          // not asked again: the edit's send hears the server's word on it
          expect(feed.outdated, isNot(contains('01')));
        },
      );

      test('a workout deleted while the feed was read is not brought back by it (#917)', () async {
        final kept = on('01', name: 'kept');
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [kept]);
        final page = Completer<WorkoutChangesPage>();
        when(
          remote.getWorkoutChanges(since: anyNamed('since'), limit: anyNamed('limit')),
        ).thenAnswer((_) => page.future);
        when(remote.deleteWorkout(any)).thenAnswer((_) async => true);

        await sut.initHistory();
        await pumpEventQueue();
        // the feed's read is out; the workout deleted meanwhile
        await sut.deleteWorkout('01');
        page.complete(
          changes(
            workouts: [on('01', name: 'theirs')],
            cursor: 'c1',
          ),
        );
        await sut.historyFollowed;

        expect(sut.lookup('01'), isNull);
      });

      test('coming back reads from the place kept, at most once a minute, and keeps the place past it', () async {
        // one their coach logged while they were away
        final logged = on('01', name: 'logged');
        whenChanges(null, () => changes(workouts: [logged], cursor: 'c1'));
        whenChanges('c1', () => changes(cursor: 'c1'));

        expect(await sut.refreshHistory(now: later(1)), isTrue, reason: 'a workout landed');
        expect(await sut.refreshHistory(now: later(1).add(const Duration(seconds: 59))), isFalse);

        expect(sut.lookup('01')?.name, 'logged');
        verify(local.storeWorkoutHistory([logged], 'u1')).called(1);
        verifyAsked(null, 1);
        expect(feed.cursor, 'c1');

        expect(await sut.refreshHistory(now: later(2)), isFalse, reason: 'nothing changed since');
        verifyAsked('c1', 1);
        expect(feed.cursor, 'c1');
        verifyNever(remote.getWorkouts(any, pageSize: anyNamed('pageSize'), since: anyNamed('since')));
        expect(errors, isEmpty);
      });

      test('opening History reads the feed after the list\'s page, and paging carries on from that page', () async {
        final w1 = on('019e0000-0002-7000-8000-000000000000', name: 'w1');
        final w2 = on('019e0000-0001-7000-8000-000000000000', name: 'w2');
        whenFirstPage([w1], more: true);
        whenPageAfter(w1.id, [w2], more: false);
        final logged = on('019e0000-0003-7000-8000-000000000000', name: 'logged');
        whenChanges(null, () => changes(workouts: [logged, w1], cursor: 'c1'));

        await sut.initHistory();
        expect(sut.historyInitialized, isTrue);
        expect(await sut.historyFollowed, isTrue, reason: 'the read lands after the list, unawaited');

        expect(sut.lookup(logged.id), isNotNull);
        verifyAsked(null, 1);
        expect(sut.hasMoreHistory, isTrue, reason: 'the feed leaves paging alone');

        await sut.loadMoreHistory();
        expect(sut.lookup(w2.id), isNotNull, reason: 'the next page is the one after the list\'s first');
      });

      test('a changed workout replaces the copy held, and a deleted one goes, here and in the store', () async {
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [on('02', name: 'Push'), on('03')]);
        whenChanges(null, () => changes(cursor: 'c0'));
        await sut.initHistory();
        await sut.historyFollowed;
        final renamed = on('02', name: 'Push, renamed by their coach');
        whenChanges('c0', () => changes(workouts: [renamed], deleted: ['03'], cursor: 'c1'));

        expect(await sut.refreshHistory(now: later(1)), isTrue);

        expect(sut.lookup('02')?.name, 'Push, renamed by their coach');
        verify(local.storeWorkoutHistory([renamed], 'u1')).called(1);
        expect(sut.lookup('03'), isNull);
        verify(local.deleteWorkout('03')).called(1);
        expect(feed.cursor, 'c1');
      });

      test('the same copy again says nothing changed', () async {
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [on('02', name: 'Push')]);
        whenChanges(null, () => changes(cursor: 'c0'));
        await sut.initHistory();
        await sut.historyFollowed;
        whenChanges(
          'c0',
          () => changes(
            workouts: [on('02', name: 'Push')],
            cursor: 'c1',
          ),
        );

        expect(await sut.refreshHistory(now: later(1)), isFalse);
      });

      test('pages follow while there are more, and a read cut short carries on from the last page taken', () async {
        whenChanges(null, () => changes(workouts: [on('01')], cursor: 'c1', more: true));
        whenChanges('c1', () => Exception('offline'));

        expect(await sut.refreshHistory(now: later(1)), isTrue, reason: 'the first page landed');

        expect(feed.cursor, 'c1');
        expect(sut.lookup('01'), isNotNull);
        expect(errors, hasLength(1));

        whenChanges('c1', () => changes(workouts: [on('02')], cursor: 'c2'));
        expect(await sut.refreshHistory(now: later(2)), isTrue);
        expect(feed.cursor, 'c2');
        expect(sut.lookup('02'), isNotNull);
      });

      test('a read that reached nothing is tried again on the next return, however soon', () async {
        whenChanges(null, () => Exception('offline'));
        expect(await sut.refreshHistory(now: later(1)), isFalse);

        whenChanges(null, () => changes(workouts: [on('01')], cursor: 'c1'));
        expect(await sut.refreshHistory(now: later(1).add(const Duration(seconds: 1))), isTrue);
        expect(feed.cursor, 'c1');
      });

      test('a workout with an edit not yet sent is neither replaced nor deleted', () async {
        when(local.getWorkoutHistory('u1')).thenAnswer(
          (_) async => [on('02', name: 'edited here', synced: false), on('03', name: 'edited here', synced: false)],
        );
        owed.unsent.addAll({'02', '03'});
        // the push fails, so both edits are still owed after launch
        when(remote.saveWorkout(any)).thenThrow(const ServerFailed(503));
        final theirs = on('02');
        whenChanges(null, () => changes(workouts: [theirs], deleted: ['03'], cursor: 'c1'));

        await sut.initHistory();
        await sut.historyFollowed;

        verifyNever(local.storeWorkoutHistory(argThat(contains(theirs)), any));
        verifyNever(local.deleteWorkout('03'));
        expect(sut.lookup('02')?.name, 'edited here');
        expect(sut.lookup('03')?.name, 'edited here');
        expect(feed.cursor, 'c1', reason: 'the edit outranks what the server had; it is sent, not read again');
      });

      test('a delete the server was owed is settled by its own', () async {
        owed.deletes.add('04');
        whenChanges(null, () => changes(deleted: ['04'], cursor: 'c1'));
        // still unreachable for the delete itself
        when(remote.deleteWorkout('04')).thenThrow(Exception('offline'));

        await sut.refreshHistory(now: later(1));

        expect(owed.deletes, isEmpty);
      });

      test('a workout this build cannot read keeps its copy, out of date, asked for again by a later build', () async {
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [on('05', name: 'as it was')]);
        whenChanges(null, () => changes(cursor: 'c0'));
        await sut.initHistory();
        await sut.historyFollowed;
        final unreadable = {'id': '05', 'start': 'a shape from a later build'};
        whenChanges('c0', () => changes(unread: [unreadable], cursor: 'c1'));
        whenChanges('c1', () => changes(cursor: 'c1'));

        expect(await sut.refreshHistory(now: later(1)), isFalse);

        expect(sut.lookup('05')?.name, 'as it was');
        verifyNever(local.deleteWorkout('05'));
        expect(feed.outdated, {'05'});
        // this build just failed to read it: asking would get the same answer
        await sut.refreshHistory(now: later(2));
        verifyNever(
          remote.getTargetWorkout(
            requesterId: anyNamed('requesterId'),
            targetUserId: anyNamed('targetUserId'),
            workoutId: '05',
          ),
        );

        // a newer build, still unable to read it: asked once, then not again
        feed.upgrade();
        when(
          remote.getTargetWorkout(requesterId: 'u1', targetUserId: 'u1', workoutId: '05'),
        ).thenThrow(const FormatException('still a later shape'));
        await sut.refreshHistory(now: later(3));
        await sut.refreshHistory(now: later(4));
        verify(remote.getTargetWorkout(requesterId: 'u1', targetUserId: 'u1', workoutId: '05')).called(1);
        expect(feed.outdated, {'05'});

        // and a build that reads it
        feed.upgrade();
        final readable = on('05', name: 'as it is now');
        when(
          remote.getTargetWorkout(requesterId: 'u1', targetUserId: 'u1', workoutId: '05'),
        ).thenAnswer((_) async => readable);

        expect(await sut.refreshHistory(now: later(5)), isTrue);

        expect(sut.lookup('05')?.name, 'as it is now');
        expect(feed.outdated, isEmpty);
      });

      test('a later readable change, or a delete, settles a copy out of date', () async {
        feed.outdated.addAll({'05', '06'});
        whenChanges(null, () => changes(workouts: [on('05')], deleted: ['06'], cursor: 'c1'));
        when(
          remote.getTargetWorkout(
            requesterId: anyNamed('requesterId'),
            targetUserId: anyNamed('targetUserId'),
            workoutId: anyNamed('workoutId'),
          ),
        ).thenThrow(const FormatException('never asked'));

        await sut.refreshHistory(now: later(1));

        expect(feed.outdated, isEmpty);
        verifyNever(
          remote.getTargetWorkout(
            requesterId: anyNamed('requesterId'),
            targetUserId: anyNamed('targetUserId'),
            workoutId: anyNamed('workoutId'),
          ),
        );
      });

      test('a stale cursor starts the read over from the beginning, and is no error', () async {
        feed.cursor = 'from-the-old-database';
        whenChanges(
          'from-the-old-database',
          () => const ServerRefusal(status: 400, code: 'stale_cursor', method: 'GET', route: '/v1/workouts/changes'),
        );
        whenChanges(null, () => changes(workouts: [on('01')], cursor: 'c1'));

        expect(await sut.refreshHistory(now: later(1)), isTrue);

        verifyAsked(null, 1);
        expect(feed.cursor, 'c1');
        expect(errors, isEmpty);
      });

      test('a cursor refused for any other reason is reported, and the read starts over', () async {
        feed.cursor = 'garbled';
        whenChanges(
          'garbled',
          () => const ServerRefusal(status: 400, code: 'invalid_cursor', method: 'GET', route: '/v1/workouts/changes'),
        );
        whenChanges(null, () => changes(cursor: 'c1'));

        await sut.refreshHistory(now: later(1));

        expect(feed.cursor, 'c1');
        expect(errors, hasLength(1));
      });

      test('nothing is read without an account to read it for', () async {
        final sut = _built(
          Workouts(
            service: local,
            remoteService: remote,
            feed: feed,
            remote: RemoteAccess(allowed: false),
          ),
        )..userId = 'u1';

        expect(await sut.refreshHistory(now: later(1)), isFalse);

        verifyNever(remote.getWorkoutChanges(since: anyNamed('since'), limit: anyNamed('limit')));
      });

      test('the list and what reads the mirror after it do not wait for the read', () async {
        final page = Completer<WorkoutChangesPage>();
        when(
          remote.getWorkoutChanges(since: anyNamed('since'), limit: anyNamed('limit')),
        ).thenAnswer((_) => page.future);

        await sut.initHistory();
        expect(sut.historyInitialized, isTrue, reason: 'the first walk is still out');

        var landed = false;
        final followed = sut.historyFollowed.then((changed) => landed = changed);
        await pumpEventQueue();
        expect(landed, isFalse);

        page.complete(changes(workouts: [on('01')], cursor: 'c1'));
        await followed;
        expect(landed, isTrue, reason: 'what reads the mirror reads it again now');
        expect(sut.lookup('01'), isNotNull);
      });

      test('what was taken before the store threw is still said to have changed', () async {
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [on('03')]);
        whenChanges(null, () => changes(cursor: 'c0'));
        await sut.initHistory();
        await sut.historyFollowed;
        final revision = sut.historyRevision;
        when(local.deleteWorkout('03')).thenThrow(Exception('disk I/O error'));
        whenChanges('c0', () => changes(deleted: ['03'], cursor: 'c1'));

        expect(await sut.refreshHistory(now: later(1)), isTrue);

        expect(sut.lookup('03'), isNull);
        expect(sut.historyRevision, revision + 1);
        expect(feed.cursor, 'c0', reason: 'the page was not taken whole');
        expect(errors, hasLength(1));
      });

      test('a page the user scrolled to goes before the next page of a walk of the feed (#917)', () async {
        final older = on('09', name: 'older');
        when(
          remote.getWorkouts(
            any,
            pageSize: anyNamed('pageSize'),
            since: argThat(isNull, named: 'since'),
          ),
        ).thenAnswer((_) async => models.Page(items: [on('10')], hasMore: true));
        when(
          remote.getWorkouts(
            any,
            pageSize: anyNamed('pageSize'),
            since: argThat(equals('10'), named: 'since'),
          ),
        ).thenAnswer((_) async => models.Page(items: [older], hasMore: false));
        final first = Completer<WorkoutChangesPage>();
        when(
          remote.getWorkoutChanges(
            since: argThat(isNull, named: 'since'),
            limit: anyNamed('limit'),
          ),
        ).thenAnswer((_) => first.future);
        whenChanges('c1', () => changes(cursor: 'c2'));
        await sut.initHistory();
        await pumpEventQueue();

        // the walk's first page out, and the user scrolls to an older page
        final paging = sut.loadMoreHistory();
        await pumpEventQueue();
        first.complete(changes(cursor: 'c1', more: true));
        await paging;
        await sut.historyFollowed;

        verifyInOrder([
          remote.getWorkoutChanges(
            since: argThat(isNull, named: 'since'),
            limit: anyNamed('limit'),
          ),
          remote.getWorkouts(
            any,
            pageSize: anyNamed('pageSize'),
            since: argThat(equals('10'), named: 'since'),
          ),
          remote.getWorkoutChanges(
            since: argThat(equals('c1'), named: 'since'),
            limit: anyNamed('limit'),
          ),
        ]);
      });

      test('an out-of-date copy the server no longer has is dropped, and not asked for again (#917)', () async {
        final held = on('05', name: 'held');
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [held]);
        await sut.initHistory();
        await sut.historyFollowed;
        feed
          ..outdated.add('05')
          ..due.add('05');
        when(
          remote.getTargetWorkout(
            requesterId: anyNamed('requesterId'),
            targetUserId: anyNamed('targetUserId'),
            workoutId: '05',
          ),
        ).thenThrow(refusedAs({'code': 'workout_not_found'}, status: 404));
        whenChanges(null, () => changes(cursor: 'c1'));

        await sut.refreshHistory(now: later(1));
        await sut.historyFollowed;

        expect(sut.lookup('05'), isNull, reason: 'gone from the server, as a delete in the feed');
        expect(feed.due, isEmpty);
      });

      test('an out-of-date copy the gateway answers 404 for is kept, out of date still (#917)', () async {
        final held = on('05', name: 'held');
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [held]);
        await sut.initHistory();
        await sut.historyFollowed;
        feed
          ..cursor = null
          ..outdated.add('05')
          ..due.add('05');
        // a deploy that dropped the route: nothing said of the row
        when(
          remote.getTargetWorkout(
            requesterId: anyNamed('requesterId'),
            targetUserId: anyNamed('targetUserId'),
            workoutId: '05',
          ),
        ).thenThrow(refusedAs({'code': 'route_not_found'}, status: 404));
        whenChanges(null, () => changes(cursor: 'c1'));

        await sut.refreshHistory(now: later(1));
        await sut.historyFollowed;

        expect(sut.lookup('05')?.name, 'held');
        expect(feed.outdated, contains('05'));
      });

      test('a copy the feed brings while a photo is taken off the row is asked for again (#917)', () async {
        final held = on('06', name: 'held');
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [held]);
        whenChanges(null, () => changes(cursor: 'c0'));
        await sut.initHistory();
        await sut.historyFollowed;
        final writing = Completer<void>();
        when(
          local.updateWorkout(workoutId: '06', images: anyNamed('images'), name: anyNamed('name')),
        ).thenAnswer((_) => writing.future);
        when(remote.deleteWorkoutImage(any, any)).thenAnswer((_) async => true);
        final photo = WorkoutImage.local('https://cdn/06/photo.jpg', '06', Uint8List(1));
        final attaching = sut.detachImageFromWorkout(sut.lookup('06')!, photo);
        await pumpEventQueue();
        whenChanges(
          'c0',
          () => changes(
            workouts: [on('06', name: 'edited elsewhere')],
            cursor: 'c1',
          ),
        );

        await sut.refreshHistory(now: later(1));
        writing.complete();
        await attaching;

        expect(feed.due, contains('06'), reason: 'skipped for the photo going in, never let go');
      });

      test("a page of the feed taken as the session ends puts none of it in the next session's (#917)", () async {
        final held = on('06', name: 'held');
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [held]);
        whenChanges(null, () => changes(cursor: 'c0'));
        await sut.initHistory();
        await sut.historyFollowed;
        // a photo going into 06's row, its mirror write held
        final writing = Completer<void>();
        when(
          local.updateWorkout(workoutId: '06', images: anyNamed('images'), name: anyNamed('name')),
        ).thenAnswer((_) => writing.future);
        when(remote.deleteWorkoutImage(any, any)).thenAnswer((_) async => true);
        final detaching = sut.detachImageFromWorkout(
          sut.lookup('06')!,
          WorkoutImage.local('https://cdn/06/photo.jpg', '06', Uint8List(1)),
        );
        await pumpEventQueue();
        // the page brings 06, asked again for the photo, and 08, taken
        final marking = feed.markGate = Completer<void>();
        whenChanges(
          'c0',
          () => changes(
            workouts: [
              on('06'),
              on('08', name: 'new'),
            ],
            cursor: 'c1',
          ),
        );
        final reading = sut.refreshHistory(now: later(1));
        await pumpEventQueue();

        sut
          ..onSignOut()
          ..userId = 'u2';
        marking.complete();
        writing.complete();
        await reading;
        await detaching;

        expect(sut.lookup('08'), isNull);
      });

      test('a copy gone from the server, kept for an edit an earlier launch owes, is asked no more (#917)', () async {
        final held = on('07', name: 'edited, unsent', synced: false);
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [held]);
        owed.unsent.add('07');
        when(remote.saveWorkout(any)).thenThrow(Exception('offline'));
        await sut.initHistory();
        await sut.historyFollowed;
        feed
          ..cursor = null
          ..outdated.add('07')
          ..due.add('07');
        when(
          remote.getTargetWorkout(
            requesterId: anyNamed('requesterId'),
            targetUserId: anyNamed('targetUserId'),
            workoutId: '07',
          ),
        ).thenThrow(refusedAs({'code': 'workout_not_found'}, status: 404));
        whenChanges(null, () => changes(cursor: 'c1'));

        await sut.refreshHistory(now: later(1));
        await sut.historyFollowed;

        expect(sut.lookup('07')?.name, 'edited, unsent');
        expect(feed.due, isEmpty, reason: 'its send hears of it');
      });

      test('a re-read of the out-of-date copies reads the gate before each batch (#917)', () async {
        final access = testAccess();
        final sut = _built(Workouts(service: local, remoteService: remote, owed: owed, feed: feed, remote: access))
          ..userId = 'u1';
        await sut.initHistory();
        await sut.historyFollowed;
        final due = [for (final n in Iterable<int>.generate(7)) '1$n'];
        feed.due.addAll(due);
        var reads = 0;
        when(
          remote.getTargetWorkout(
            requesterId: anyNamed('requesterId'),
            targetUserId: anyNamed('targetUserId'),
            workoutId: anyNamed('workoutId'),
          ),
        ).thenAnswer((i) async {
          // the account leaves as the first batch is read
          if (++reads == 1) access.account = false;
          return on(i.namedArguments[#workoutId] as String);
        });
        whenChanges(null, () => changes(cursor: 'c1'));

        await sut.refreshHistory(now: later(1));
        await sut.historyFollowed;

        expect(reads, 5, reason: 'the first batch only');
      });

      test("an edit made while the feed's copy is being stored is the device's still (#917)", () async {
        final held = on('01', name: 'held');
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [held]);
        await sut.initHistory();
        await sut.historyFollowed;
        final storing = Completer<void>();
        final elsewhere = on('01', name: 'edited elsewhere');
        when(local.storeWorkoutHistory(argThat(contains(elsewhere)), 'u1')).thenAnswer((_) => storing.future);
        whenChanges(null, () => changes(workouts: [elsewhere], cursor: 'c1'));
        final reading = sut.refreshHistory(now: later(1));
        await pumpEventQueue();

        final editing = sut.editWorkout(on('01', name: 'edited here', synced: false));
        storing.complete();
        await editing;
        await reading;

        expect(sut.lookup('01')?.name, 'edited here');
      });

      test('a page the store keeps refusing is taken a workout at a time, and said once', () async {
        final refused = on('01', name: 'refused');
        final fine = on('02', name: 'fine');
        whenChanges(null, () => changes(workouts: [refused, fine], cursor: 'c1'));
        whenChanges('c1', () => changes(cursor: 'c1'));
        when(local.storeWorkoutHistory(argThat(contains(refused)), 'u1')).thenThrow(Exception('CHECK constraint'));

        for (final minutes in [1, 2]) {
          await sut.refreshHistory(now: later(minutes));
          expect(feed.cursor, isNull, reason: 'held before the page');
        }
        await sut.refreshHistory(now: later(3));

        expect(feed.cursor, 'c1', reason: 'past it, the rest of the feed reaches the device');
        expect(sut.lookup('02')?.name, 'fine');
        // memory decides, the mirror follows (docs/owed-writes.md, rule 1):
        // the store refusing the copy costs the mirror it, not the screen
        expect(sut.lookup('01')?.name, 'refused');
        expect(feed.outdated, {'01'});
        expect(feed.due, {'01'}, reason: 'asked for again at the next read, whatever the build');
        expect(errors, hasLength(1));
      });

      test("a read of the store that began before the feed's delete doesn't put it back", () async {
        final snapshot = Completer<List<Workout>>();
        // the read out is the store before the delete; a read after it, the
        // store after
        var reads = 0;
        when(local.getWorkoutHistory('u1'))
            .thenAnswer((_) => reads++ == 0 ? snapshot.future : Future.value([on('04')]));
        whenChanges(null, () => changes(deleted: ['03'], cursor: 'c1'));

        final init = sut.initHistory();
        expect(await sut.refreshHistory(now: later(1)), isFalse, reason: 'nothing held yet');
        verify(local.deleteWorkout('03')).called(1);
        snapshot.complete([on('03'), on('04')]);
        await init;
        await sut.historyFollowed;

        expect(sut.lookup('03'), isNull);
        expect(sut.lookup('04'), isNotNull);
      });

      test('a copy whose every exercise was taken out elsewhere lands empty', () async {
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [on('02')]);
        whenChanges(null, () => changes(cursor: 'c0'));
        await sut.initHistory();
        await sut.historyFollowed;
        final emptied = on('02', detail: false);
        whenChanges('c0', () => changes(workouts: [emptied], cursor: 'c1'));

        expect(await sut.refreshHistory(now: later(1)), isTrue);

        verifyInOrder([
          local.deleteWorkout('02'),
          local.storeWorkoutHistory([emptied], 'u1'),
        ]);
        expect(sut.lookup('02'), isEmpty);
      });

      test('a copy out of date stays so while an edit of it here is owed', () async {
        feed.markWorkoutsOutdated(['02'], 'u1', retry: true);
        owed.unsent.add('02');
        whenChanges(null, () => changes(workouts: [on('02')], cursor: 'c1'));
        when(
          remote.getTargetWorkout(requesterId: 'u1', targetUserId: 'u1', workoutId: '02'),
        ).thenAnswer((_) async => on('02'));

        await sut.refreshHistory(now: later(1));

        expect(feed.outdated, {'02'}, reason: 'the copy was not taken');
      });

      test('a delete of a row only the store holds is a change', () async {
        feed.held.add('07');
        whenChanges(null, () => changes(deleted: ['07'], cursor: 'c1'));

        expect(await sut.refreshHistory(now: later(1)), isTrue);
        verify(local.deleteWorkout('07')).called(1);
      });

      test("a walk of the last session ending doesn't free the next session's for a second", () async {
        final first = Completer<WorkoutChangesPage>();
        final second = Completer<WorkoutChangesPage>();
        final pages = [first, second];
        when(
          remote.getWorkoutChanges(since: anyNamed('since'), limit: anyNamed('limit')),
        ).thenAnswer((_) => pages.removeAt(0).future);

        final old = sut.refreshHistory(now: later(1));
        await pumpEventQueue();
        sut
          ..onSignOut()
          ..userId = 'u1';
        final current = sut.refreshHistory(now: later(2));
        await pumpEventQueue();
        first.complete(changes(cursor: 'stale'));
        await old;

        // a return a while later, the session's walk still out
        final again = sut.refreshHistory(now: later(10));
        await pumpEventQueue();
        verify(remote.getWorkoutChanges(since: anyNamed('since'), limit: anyNamed('limit'))).called(2);

        second.complete(changes(cursor: 'c1'));
        await (current, again).wait;
      });

      test('a page that lands as the session ends is not taken into the next one', () async {
        whenChanges(null, () => changes(workouts: [on('03')], cursor: 'c1'));
        final asked = Completer<Set<String>>();
        final slow = _Owed(unsentAnswer: asked.future);
        final sut = _built(
          Workouts(
            service: local,
            remoteService: remote,
            owed: slow,
            feed: feed,
            remote: testAccess(),
          ),
        )..userId = 'u1';

        final refreshed = sut.refreshHistory(now: later(1));
        await pumpEventQueue();
        sut.onSignOut();
        asked.complete({});

        expect(await refreshed, isFalse);
        expect(sut.lookup('03'), isNull);
        verifyNever(local.storeWorkoutHistory(any, any));
        expect(feed.cursor, isNull, reason: 'the place is not moved past a page not taken');
      });
    });

    test('initHistory stops when the backend reports no more (end of list)', () async {
      final w1 = Workout(name: 'w1');
      whenFirstPage([w1], more: false);

      await sut.initHistory();

      expect(sut.hasMoreHistory, isFalse);
    });

    test('loadMoreHistory pages off the last id as `since`, appends and advances', () async {
      final w1 = Workout(name: 'w1');
      final w2 = Workout(name: 'w2');
      whenFirstPage([w1], more: true);
      whenPageAfter(w1.id, [w2], more: true);

      await sut.initHistory();
      final probe = ListenerProbe()..attach(sut);

      await sut.loadMoreHistory();

      verify(
        remote.getWorkouts(
          any,
          pageSize: anyNamed('pageSize'),
          since: argThat(equals(w1.id), named: 'since'),
        ),
      ).called(1);
      verify(local.storeWorkoutHistory(argThat(contains(w2)), 'u1')).called(1);
      expect(sut.lookup(w2.id), w2);
      expect(sut.hasMoreHistory, isTrue);
      expect(sut.loadingMoreHistory, isFalse);
      // one notify entering the fetch, one leaving it
      expect(probe.notifications, 2);
    });

    test('loadMoreHistory stops at the last page and then no-ops', () async {
      final w1 = Workout(name: 'w1');
      final w2 = Workout(name: 'w2');
      whenFirstPage([w1], more: true);
      whenPageAfter(w1.id, [w2], more: false); // last page

      await sut.initHistory();
      await sut.loadMoreHistory();
      expect(sut.hasMoreHistory, isFalse);

      clearInteractions(remote);
      await sut.loadMoreHistory(); // guarded by !hasMore
      verifyNever(remote.getWorkouts(any, pageSize: anyNamed('pageSize'), since: anyNamed('since')));
    });

    test('a backfill page queued behind the last page asks for nothing: never the first page again (#917)', () async {
      final w1 = Workout(name: 'w1');
      final w2 = Workout(name: 'w2');
      whenFirstPage([w1], more: true);
      await sut.initHistory();
      final last = Completer<models.Page<Workout>>();
      when(
        remote.getWorkouts(
          any,
          pageSize: anyNamed('pageSize'),
          since: argThat(equals(w1.id), named: 'since'),
        ),
      ).thenAnswer((_) => last.future);
      clearInteractions(remote);

      // the user scrolls on a slow network; the backfill asks meanwhile
      final scrolling = sut.loadMoreHistory();
      await pumpEventQueue();
      final backfill = sut.backfillPage();
      last.complete(models.Page(items: [w2], hasMore: false));
      await scrolling;

      expect(await backfill, (stored: 0, more: false));
      verifyNever(
        remote.getWorkouts(
          any,
          pageSize: anyNamed('pageSize'),
          since: argThat(isNull, named: 'since'),
        ),
      );
    });

    test('loadMoreHistory ignores a re-entrant call while a page is in flight', () async {
      final w1 = Workout(name: 'w1');
      whenFirstPage([w1], more: true);
      await sut.initHistory();

      // a page that never resolves until we say so
      final inFlight = Completer<Iterable<Workout>?>();
      when(
        remote.getWorkouts(
          any,
          pageSize: anyNamed('pageSize'),
          since: argThat(equals(w1.id), named: 'since'),
        ),
      ).thenAnswer((_) => inFlight.future);

      final first = sut.loadMoreHistory(); // takes the lock, awaits inFlight
      await sut.loadMoreHistory(); // re-entrant: returns immediately

      verify(
        remote.getWorkouts(
          any,
          pageSize: anyNamed('pageSize'),
          since: argThat(equals(w1.id), named: 'since'),
        ),
      ).called(1);

      inFlight.complete(const models.Page(items: [], hasMore: false));
      await first;
      expect(sut.hasMoreHistory, isFalse);
    });

    test('loadMoreHistory flags an error when the page fetch fails', () async {
      final w1 = Workout(name: 'w1');
      whenFirstPage([w1], more: true);
      await sut.initHistory();

      when(
        remote.getWorkouts(
          any,
          pageSize: anyNamed('pageSize'),
          since: argThat(equals(w1.id), named: 'since'),
        ),
      ).thenThrow(Exception('network down'));

      await sut.loadMoreHistory();

      expect(sut.historyPageError, isTrue);
      expect(sut.hasMoreHistory, isTrue); // still more to fetch — retry is offered
      expect(sut.loadingMoreHistory, isFalse);
    });

    test('retrying after a failed page clears the error and appends', () async {
      final w1 = Workout(name: 'w1');
      final w2 = Workout(name: 'w2');
      whenFirstPage([w1], more: true);
      await sut.initHistory();

      when(
        remote.getWorkouts(
          any,
          pageSize: anyNamed('pageSize'),
          since: argThat(equals(w1.id), named: 'since'),
        ),
      ).thenThrow(Exception('network down'));
      await sut.loadMoreHistory();
      expect(sut.historyPageError, isTrue);

      // the retry succeeds
      whenPageAfter(w1.id, [w2], more: true);
      await sut.loadMoreHistory();

      expect(sut.historyPageError, isFalse);
      expect(sut.lookup(w2.id), w2);
      expect(sut.hasMoreHistory, isTrue);
    });
  });

  group('stripped mirror repair (heart-of-yours#85)', () {
    // the mocks are shared across this file and never reset, so `verify` and
    // `verifyNever` would otherwise pick up calls from earlier tests
    setUp(() {
      clearInteractions(local);
      clearInteractions(remote);
      when(local.getWorkoutGallery(userId: 'u1')).thenAnswer((_) async => ProgressGalleryResponse(images: []));
    });

    /// A finished, synced workout as the mirror holds it after #85 stripped
    /// it: the row, none of its exercises.
    Workout stripped(String id, {bool synced = true}) {
      return Workout.fromJson({
        'id': id,
        'start': '2026-08-21T10:00:00.000Z',
        'end': '2026-08-21T11:00:00.000Z',
        'exercises': [],
        'synced': synced ? 1 : 0,
      });
    }

    /// The same workout as the server has it, detail and all.
    Workout detailed(String id) {
      return Workout.fromJson({
        'id': id,
        'start': '2026-08-21T10:00:00.000Z',
        'end': '2026-08-21T11:00:00.000Z',
        'exercises': [
          {
            'id': '$id-ex',
            'exercise': bench.toMap(),
            'sets': [
              {'id': '$id-set', 'weight': 225, 'reps': 5, 'completed': true},
            ],
          },
        ],
      });
    }

    /// The server's answer for one workout, to complete with `thenAnswer`
    /// or `thenThrow`.
    PostExpectation<Future<Workout>> serverGet(String workoutId) {
      return when(
        remote.getTargetWorkout(
          requesterId: anyNamed('requesterId'),
          targetUserId: anyNamed('targetUserId'),
          workoutId: workoutId,
        ),
      );
    }

    void whenServerHas(Workout workout) {
      serverGet(workout.id).thenAnswer((_) async => workout);
    }

    void fails(String workoutId, Object error) {
      serverGet(workoutId).thenThrow(error);
    }

    test('initHistory refetches a stripped workout and stores the server\'s copy', () async {
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [stripped('w1')]);
      final full = detailed('w1');
      whenServerHas(full);

      await sut.initHistory();

      verify(local.storeWorkoutHistory([full], 'u1')).called(1);
      expect(sut.lookup('w1'), full);
      expect(sut.lookup('w1')!.single.sets, hasLength(1));
    });

    test('a heal batch let go at its deadline is healed at the next pass, not marked checked (#917)', () {
      fakeAsync((async) {
        final sut = _built(
          Workouts(
            service: local,
            remoteService: remote,
            remote: testAccess(),
            worker: SyncWorker(deadline: const Duration(seconds: 30), clock: () => async.elapsed),
          ),
        )..userId = 'u1';
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [stripped('w1')]);
        final full = detailed('w1');
        final slow = Completer<Workout>();
        var asks = 0;
        serverGet('w1').thenAnswer((_) {
          asks++;
          return asks == 1 ? slow.future : Future.value(full);
        });
        unawaited(sut.initHistory());
        // a slow network: the first ask outlasts the deadline, and lands late
        async.elapse(const Duration(seconds: 31));
        slow.complete(full);
        async.elapse(const Duration(seconds: 1));

        // the next visit to History
        unawaited(sut.initHistory());
        async.elapse(const Duration(seconds: 1));

        expect(asks, 2, reason: 'asked again');
        expect(sut.lookup('w1')?.single.sets, hasLength(1));
      });
    });

    test("an edit made while a healed copy is being stored is the device's still (#917)", () async {
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [stripped('w1')]);
      final full = detailed('w1');
      whenServerHas(full);
      final storing = Completer<void>();
      when(local.storeWorkoutHistory([full], 'u1')).thenAnswer((_) => storing.future);
      final launching = sut.initHistory();
      await pumpEventQueue();

      final editing = sut.editWorkout(Workout.fromJson({...detailed('w1').toMap(), 'name': 'edited here'}));
      storing.complete();
      await editing;
      await launching;

      expect(sut.lookup('w1')?.name, 'edited here');
    });

    test('a heal never lands over a copy the mirror says the device owes (#917)', () async {
      final owed = _Owed()..unsent.add('w1');
      final sut = _built(Workouts(service: local, remoteService: remote, owed: owed, remote: testAccess()))
        ..userId = 'u1';
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [stripped('w1')]);
      whenServerHas(detailed('w1'));

      await sut.initHistory();

      verifyNever(local.storeWorkoutHistory([detailed('w1')], 'u1'));
      expect(sut.lookup('w1'), isEmpty, reason: "the device's copy, owed, stands");
    });

    test('leaves healthy and unsynced workouts alone', () async {
      // a workout with its sets needs nothing; an unsynced one, empty or not,
      // is the only copy there is and is never a candidate
      final healthy = detailed('healthy');
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [healthy, stripped('local-only', synced: false)]);

      await sut.initHistory();

      verifyNever(
        remote.getTargetWorkout(
          requesterId: anyNamed('requesterId'),
          targetUserId: anyNamed('targetUserId'),
          workoutId: anyNamed('workoutId'),
        ),
      );
    });

    test('runs after history is initialized, and notifies once healed', () async {
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [stripped('w1')]);
      final full = detailed('w1');
      serverGet('w1').thenAnswer(
        (_) async {
          // the list must not wait on the repair pass
          expect(sut.historyInitialized, isTrue);
          return full;
        },
      );
      final probe = ListenerProbe()..attach(sut);

      await sut.initHistory();

      // local read, initialized, healed
      expect(probe.notifications, 3);
    });

    test('stops after the batch in which the server could not be reached', () async {
      // offline or an outage would fail every remaining request the same
      // way; the next launch retries. Requests go out a few at a time, so
      // the rest of the failing batch is already in flight — but no later one
      final ids = ['w1', 'w2', 'w3', 'w4', 'w5', 'w6', 'w7'];
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [for (final id in ids) stripped(id)]);
      for (final id in ids) {
        whenServerHas(detailed(id));
      }
      fails('w1', Exception('offline'));

      await sut.initHistory();

      verify(
        remote.getTargetWorkout(
          requesterId: anyNamed('requesterId'),
          targetUserId: anyNamed('targetUserId'),
          workoutId: anyNamed('workoutId'),
        ),
      ).called(5);
      // the (empty) first page is stored regardless; no workout was
      verifyNever(local.storeWorkoutHistory(argThat(isNotEmpty), 'u1'));
    });

    test('skips a workout the server no longer has and carries on', () async {
      // a refusal is an answer about that one workout, not an outage
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [stripped('gone'), stripped('w2')]);
      fails('gone', refusedAs({'error': 'not found', 'code': 'not_found'}, status: 404));
      final full = detailed('w2');
      whenServerHas(full);

      await sut.initHistory();

      verify(local.storeWorkoutHistory([full], 'u1')).called(1);
      expect(sut.lookup('w2'), full);
    });

    test('skips a workout the gateway says is not there, a 404 with no code, and carries on', () async {
      // otherwise the pass stalls on it at every visit to History
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [stripped('gone'), stripped('w2')]);
      fails('gone', const ServerFailed(404));
      final full = detailed('w2');
      whenServerHas(full);

      await sut.initHistory();

      verify(local.storeWorkoutHistory([full], 'u1')).called(1);
    });

    test('skips a workout whose answer this build cannot read, and carries on', () async {
      // a 2xx heart_api could not read is a FormatException (UnreadableAnswer):
      // asking again gets the same, so it must not stop the pass every launch
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [stripped('odd'), stripped('w2')]);
      fails('odd', const FormatException('an answer this build cannot read'));
      final full = detailed('w2');
      whenServerHas(full);

      await sut.initHistory();

      verify(local.storeWorkoutHistory([full], 'u1')).called(1);
    });

    test('stops at a server that failed or asked to wait, to go again later', () async {
      for (final failure in [
        const ServerFailed(),
        refusedAs({'code': 'rate_limited'}, status: 429),
      ]) {
        clearInteractions(local);
        when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [stripped('w1'), stripped('w2')]);
        fails('w1', failure);
        whenServerHas(detailed('w2'));

        await sut.initHistory();

        verifyNever(local.storeWorkoutHistory(argThat(isNotEmpty), 'u1'));
      }
    });

    test('asks about a workout once per session', () async {
      // a workout the server has nothing more for stays stripped in memory,
      // and initHistory runs on every visit to History
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [stripped('w1')]);
      whenServerHas(stripped('w1'));

      await sut.initHistory();
      await sut.initHistory();

      verify(
        remote.getTargetWorkout(
          requesterId: anyNamed('requesterId'),
          targetUserId: anyNamed('targetUserId'),
          workoutId: 'w1',
        ),
      ).called(1);
    });

    test('a mirror write failing for one batch does not end the pass', () async {
      final ids = ['w1', 'w2', 'w3', 'w4', 'w5', 'w6'];
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [for (final id in ids) stripped(id)]);
      for (final id in ids) {
        whenServerHas(detailed(id));
      }
      when(local.storeWorkoutHistory(argThat(contains(detailed('w1'))), 'u1')).thenThrow(Exception('constraint'));

      await sut.initHistory();

      verify(local.storeWorkoutHistory([detailed('w6')], 'u1')).called(1);
      expect(sut.lookup('w6')!.single.sets, hasLength(1));
    });

    test('an edit that emptied the workout drops the mirror\'s copy before storing it', () async {
      // the one empty copy that is authoritative: the mirror keeps exercises
      // whenever a copy arrives without any, so this edit has to say so
      final emptied = Workout.fromJson({
        'id': 'w1',
        'start': '2026-08-21T10:00:00.000Z',
        'end': '2026-08-21T11:00:00.000Z',
        'exercises': [],
      });
      when(remote.editWorkout(any)).thenAnswer((_) async => emptied);

      await sut.editWorkout(emptied);
      await sut.sending;

      verifyInOrder([
        local.deleteWorkout('w1'),
        local.storeWorkoutHistory([emptied], 'u1'),
      ]);
    });

    test('a batch the server could not answer is asked again on the next pass', () async {
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [stripped('w1')]);
      fails('w1', Exception('offline'));

      await sut.initHistory();

      // the network is back
      final full = detailed('w1');
      whenServerHas(full);
      await sut.initHistory();

      verify(local.storeWorkoutHistory([full], 'u1')).called(1);
    });

    test('signing out mid-pass keeps the old user\'s workouts out of the new one\'s memory', () async {
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [stripped('w1')]);
      final full = detailed('w1');
      serverGet('w1').thenAnswer(
        (_) async {
          sut.onSignOut();
          sut.userId = 'u2';
          return full;
        },
      );

      await sut.initHistory();

      expect(sut.lookup('w1'), isNull);
      verifyNever(local.storeWorkoutHistory([full], any));
    });

    test('an edit of a workout made only of exercises a newer build added does not wipe it (#277)', () async {
      // it iterates as empty — nothing this build can show — and is whole:
      // dropping the row would take the kept exercises with it
      final newer = Workout.fromJson({
        'id': 'w1',
        'start': '2026-08-21T10:00:00.000Z',
        'end': '2026-08-21T11:00:00.000Z',
        'exercises': [
          {
            'order': 0,
            'id': 'sled-ex',
            'exercise': {'id': 'sled', 'category': 'Weighted Push', 'name': 'Sled Push', 'target': 'Legs'},
            'sets': [
              {'id': 's1', 'completed': true, 'reps': 5},
            ],
          },
        ],
      });
      expect(newer, isEmpty);
      when(remote.editWorkout(any)).thenAnswer((_) async => newer);

      await sut.editWorkout(newer);
      await sut.sending;

      verifyNever(local.deleteWorkout(any));
      verify(local.storeWorkoutHistory([newer], 'u1')).called(1);
    });

    test('an edit that kept its sets does not touch the row first', () async {
      final full = detailed('w1');
      when(remote.editWorkout(any)).thenAnswer((_) async => full);

      await sut.editWorkout(full);
      await sut.sending;

      verifyNever(local.deleteWorkout(any));
      verify(local.storeWorkoutHistory([full], 'u1')).called(1);
    });

    test('does not store a server copy that is just as empty', () async {
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [stripped('w1')]);
      whenServerHas(stripped('w1'));

      await sut.initHistory();

      verifyNever(local.storeWorkoutHistory(argThat(isNotEmpty), 'u1'));
    });

    test('a shallow page entry keeps the detail held in memory, and is not refetched', () async {
      // the in-memory side of the store rule: the row's fields follow the
      // page, the exercises stay — so nothing looks stripped afterwards
      final full = detailed('w1');
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => [full]);
      final renamed = Workout.fromJson({
        'id': 'w1',
        'start': '2026-08-21T10:00:00.000Z',
        'end': '2026-08-21T11:30:00.000Z',
        'name': 'Pull Day, renamed',
      });
      when(remote.getWorkouts(any, pageSize: anyNamed('pageSize'))).thenAnswer((_) async => [renamed]);

      await sut.initHistory();

      final held = sut.lookup('w1')!;
      expect(held.single.sets, hasLength(1));
      expect(held.name, 'Pull Day, renamed');
      expect(held.end, DateTime.parse('2026-08-21T11:30:00.000Z'));
      verifyNever(
        remote.getTargetWorkout(
          requesterId: anyNamed('requesterId'),
          targetUserId: anyNamed('targetUserId'),
          workoutId: anyNamed('workoutId'),
        ),
      );
    });

    test('an unsynced copy the server already lists is not pushed again', () async {
      // the mirror marks the row synced as the page is stored, and the
      // pending pass re-reads the mirror before it decides what to push
      final pending = Workout.fromJson({
        'id': 'w1',
        'start': '2026-08-21T10:00:00.000Z',
        'end': '2026-08-21T11:00:00.000Z',
        'synced': 0,
        'exercises': [
          {
            'id': 'w1-ex',
            'exercise': bench.toMap(),
            'sets': [
              {'id': 'w1-set', 'weight': 225, 'reps': 5, 'completed': true},
            ],
          },
        ],
      });
      // a mutable mirror: `syncPendingWorkouts` re-reads history right after
      // the page is stored, and a static stub would hand the unsynced copy back
      final stored = [pending];
      when(local.getWorkoutHistory('u1')).thenAnswer((_) async => List.of(stored));
      when(local.storeWorkoutHistory(any, 'u1')).thenAnswer(
        (invocation) async {
          for (final workout in invocation.positionalArguments.first as Iterable<Workout>) {
            stored
              ..removeWhere((each) => each.id == workout.id)
              ..add(workout);
          }
        },
      );
      final confirmed = stripped('w1');
      when(remote.getWorkouts(any, pageSize: anyNamed('pageSize'))).thenAnswer((_) async => [confirmed]);

      await sut.initHistory();

      expect(sut.lookup('w1')!.synced, isTrue);
      verifyNever(remote.saveWorkout(any));
    });

    test('fetchWorkout asks the server past a stripped local copy, and caches the answer', () async {
      when(local.getWorkout('u1', 'w1')).thenAnswer((_) async => stripped('w1'));
      final full = detailed('w1');
      whenServerHas(full);

      expect(await sut.fetchWorkout('w1'), isTrue);

      expect(sut.lookup('w1'), full);
      verify(local.storeWorkoutHistory([full], 'u1')).called(1);
    });

    test('fetchWorkout still answers with the stripped copy when the server cannot', () async {
      final held = stripped('w1');
      when(local.getWorkout('u1', 'w1')).thenAnswer((_) async => held);
      fails('w1', Exception('offline'));

      expect(await sut.fetchWorkout('w1'), isTrue);

      expect(sut.lookup('w1'), held);
    });
  });

  group('reread() (#338)', () {
    setUp(() => clearInteractions(local));

    test('reads again only the held workouts naming the moved exercise', () async {
      final holding = Workout(name: 'holding')..add(bench);
      final other = Workout(name: 'other')..add(squat);
      final moved = Workout(name: 'holding')..add(press);
      when(local.getWorkout('u1', any)).thenAnswer((inv) async => null);
      when(local.getWorkout('u1', holding.id)).thenAnswer((_) async => holding);
      when(local.getWorkout('u1', other.id)).thenAnswer((_) async => other);
      await sut.fetchWorkout(holding.id);
      await sut.fetchWorkout(other.id);

      when(local.getWorkout('u1', holding.id)).thenAnswer((_) async => moved);
      clearInteractions(local);
      final probe = ListenerProbe()..attach(sut);
      await sut.reread(bench.id);

      verify(local.getWorkout('u1', holding.id)).called(1);
      verifyNever(local.getWorkout('u1', other.id));
      expect(sut.lookup(holding.id), same(moved));
      expect(probe.notifications, 1);
    });

    test("an edit made while it reads the mirror isn't taken back by the mirror's older copy (#917)", () async {
      final holding = Workout(name: 'holding')..add(bench);
      when(local.getWorkout('u1', holding.id)).thenAnswer((_) async => holding);
      await sut.fetchWorkout(holding.id);
      final read = Completer<Workout?>();
      when(local.getWorkout('u1', holding.id)).thenAnswer((_) => read.future);
      when(remote.editWorkout(any)).thenThrow(Exception('offline'));

      final rereading = sut.reread(bench.id);
      await pumpEventQueue();
      await sut.editWorkout(Workout.fromJson({...sut.lookup(holding.id)!.toMap(), 'name': 'edited'}));
      read.complete(Workout.fromJson(holding.toMap()));
      await rereading;

      expect(sut.lookup(holding.id)?.name, 'edited');
    });

    test('leaves the workout in progress alone', () async {
      await sut.startWorkout(source: .blank, name: 'Now');
      sut.activeWorkout!.add(bench);
      clearInteractions(local);

      await sut.reread(bench.id);

      verifyNever(local.getWorkout(any, any));
    });

    test('a rename reads the workout in progress again, under the id it had (#616)', () async {
      await sut.startWorkout(source: .blank, name: 'Now');
      final current = sut.activeWorkout!..add(bench);
      final renamed = Workout.fromJson({...current.toMap(), 'id': current.id});
      when(local.getActiveWorkout('u1')).thenAnswer((_) async => renamed);
      addTearDown(() => when(local.getActiveWorkout(any)).thenAnswer((_) async => null));
      final probe = ListenerProbe()..attach(sut);

      await sut.reread(bench.id, active: true);

      expect(sut.activeWorkout, same(renamed));
      expect(probe.notifications, 1);
    });

    test('the set last ticked is found again in the copy read, so "next" still counts from it (#616)', () async {
      await sut.startWorkout(source: .blank, name: 'Now');
      final current = sut.activeWorkout!;
      final entry = current.add(bench);
      await sut.markSetAsComplete(entry, entry.first);
      final fresh = Workout.fromJson({...current.toMap(), 'id': current.id});
      when(local.getActiveWorkout('u1')).thenAnswer((_) async => fresh);
      addTearDown(() => when(local.getActiveWorkout(any)).thenAnswer((_) async => null));

      await sut.reread(bench.id, active: true);

      final (exercise, set) = sut.latestMarkedSet!;
      expect(fresh.contains(exercise), isTrue);
      expect(set.id, entry.first.id);
      expect(() => sut.nextIncomplete, returnsNormally);
    });

    test('a copy lacking a write still on its way is never swapped in (#616)', () async {
      await sut.startWorkout(source: .blank, name: 'Now');
      final current = sut.activeWorkout!;
      current.add(bench);
      // the mirror, mid-write: the exercise's row is not there yet
      final behind = Workout.fromJson({...current.toMap(), 'id': current.id, 'exercises': []})..add(bench);
      var reads = 0;
      when(local.getActiveWorkout('u1')).thenAnswer((_) async {
        reads++;
        return behind;
      });
      addTearDown(() => when(local.getActiveWorkout(any)).thenAnswer((_) async => null));
      final probe = ListenerProbe()..attach(sut);

      await sut.reread(bench.id, active: true);

      // other set ids than the held copy's: read again, then given up on
      expect(reads, 3);
      expect(sut.activeWorkout, same(current));
      expect(probe.notifications, 0);
    });

    test('a copy read in place of a held one keeps its energy estimates, which the mirror does not (#616)', () async {
      final held = Workout(name: 'holding')..calories = 240;
      held.add(bench).met = 5.5;
      final mirrored = Workout.fromJson({...held.toMap(), 'id': held.id})..calories = null;
      mirrored.first.met = null;
      when(local.getWorkout('u1', any)).thenAnswer((inv) async => null);
      when(local.getWorkout('u1', held.id)).thenAnswer((_) async => held);
      await sut.fetchWorkout(held.id);
      when(local.getWorkout('u1', held.id)).thenAnswer((_) async => mirrored);

      await sut.reread(bench.id);

      expect(sut.lookup(held.id), same(mirrored));
      expect(mirrored.calories, 240);
      expect(mirrored.first.met, 5.5);
    });

    test('a change that lands while the mirror is read has it read again, not lost (#616)', () async {
      await sut.startWorkout(source: .blank, name: 'Now');
      final current = sut.activeWorkout!;
      final entry = current.add(bench);
      final stale = Workout.fromJson({...current.toMap(), 'id': current.id});
      var reads = 0;
      when(local.getActiveWorkout('u1')).thenAnswer((_) async {
        // the watch ticks the set during the first read
        if (reads++ == 0) {
          entry.first.isCompleted = true;
          return stale;
        }
        return Workout.fromJson({...current.toMap(), 'id': current.id});
      });
      addTearDown(() => when(local.getActiveWorkout(any)).thenAnswer((_) async => null));

      await sut.reread(bench.id, active: true);

      expect(reads, 2);
      expect(sut.activeWorkout, isNot(same(stale)));
      expect(sut.activeWorkout!.single.first.isCompleted, isTrue);
    });

    test('a rename leaves alone a workout in progress that does not name the exercise', () async {
      await sut.startWorkout(source: .blank, name: 'Now');
      final current = sut.activeWorkout!..add(squat);
      clearInteractions(local);

      await sut.reread(bench.id, active: true);

      verifyNever(local.getActiveWorkout(any));
      expect(sut.activeWorkout, same(current));
    });
  });

  group('misc', () {
    test('notifyOfActiveWorkout toggles flag and does NOT notify', () async {
      final probe = ListenerProbe()..attach(sut);
      await sut.startWorkout(source: .blank, name: 'any');
      expect(probe.notifications, 1);
      probe.notifications = 0;

      sut.notifyOfActiveWorkout();
      expect(probe.notifications, 0);
    });
  });

  group('the habit loop is reported', () {
    final exercise = Exercise.fromJson({
      'id': 'bench',
      'name': 'Bench',
      'category': 'Barbell',
      'target': 'Chest',
    });

    test('a workout says how it began, and still says so when it ends', () async {
      await sut.startWorkout(
        source: .sample,
        template: Workout(name: 'Sample'),
      );
      await sut.startExercise(exercise);

      expect(reported.parametersOf('workout_started')['source'], 'sample');

      // One set ticked and one left alone. `saveWorkout` drops the untouched
      // one, so the counts below are what was logged rather than what the
      // sheet held — the distinction this event turns on.
      final entry = sut.activeWorkout!.first;
      entry.add(entry.first.copy());
      entry.first.isCompleted = true;

      await sut.finishActiveWorkout();

      // The template is long gone by the time the workout ends, so the source
      // is held rather than re-derived — that holding is what is tested here.
      final finished = reported.parametersOf('workout_finished');
      expect(finished['source'], 'sample');
      expect(finished['exercise_count'], 1);
      expect(finished['set_count'], 1, reason: 'the unticked set is not a set anyone did');
      expect(finished['duration_min'], isA<int>());
    });

    test('an abandoned workout is told apart from one that was never started', () async {
      await sut.startWorkout(source: .blank, name: 'Push');

      await sut.cancelActiveWorkout();

      // Nothing was typed into it, so this is the harmless case — opening the
      // sheet and thinking better of it, not losing work.
      final cancelled = reported.parametersOf('workout_cancelled');
      expect(cancelled['had_content'], 'false');
      expect(cancelled['exercise_count'], 0);
    });

    test('the counts are read before the workout is torn down', () async {
      await sut.startWorkout(
        source: .template,
        template: Workout(name: 'Legs'),
      );
      await sut.startExercise(exercise);

      await sut.cancelActiveWorkout();

      // Reading these after the removal would report zero for everything and
      // look perfectly plausible in the console.
      expect(reported.parametersOf('workout_cancelled')['exercise_count'], 1);
    });
  });

  group('supersets (#159)', () {
    late Map<String, int?> stored;
    late Workouts state;

    setUp(() {
      stored = {};
      state = _built(
        Workouts(
          service: local,
          remoteService: remote,
          persistPlan: (exercise) async => stored[exercise.id] = exercise.superset,
        ),
      )..userId = 'anon';
    });

    Future<List<WorkoutExercise>> three() async {
      await state.startWorkout(source: .blank, name: 'Pull');
      for (final each in [bench, squat, press]) {
        await state.startExercise(each);
      }
      final exercises = state.activeWorkout!.toList();
      for (final each in exercises) {
        await state.addSet(each);
      }
      return exercises;
    }

    test('grouping stores what it changed, and the next set follows the round', () async {
      final [a, b, _] = await three();

      await state.group(a, b);
      expect(stored, {a.id: 1, b.id: 1});

      await state.markSetAsComplete(a, a.first);
      expect(state.nextIncomplete, (b, b.first));
      await state.markSetAsComplete(b, b.first);
      expect(state.nextIncomplete, (a, a.last), reason: 'the next round starts with the first member');

      await state.leaveGroup(a);
      expect(stored, {a.id: null, b.id: null});
    });

    test('a finished group hands over to what follows it', () async {
      final [a, b, c] = await three();
      await state.group(a, b);
      for (final (exercise, set) in [(a, a.first), (b, b.first), (a, a.last)]) {
        await state.markSetAsComplete(exercise, set);
      }
      await state.markSetAsComplete(b, b.last);
      expect(state.nextIncomplete, (c, c.first));
    });

    test('removing one of a pair leaves the other on its own', () async {
      final [a, b, _] = await three();
      await state.group(a, b);

      await state.removeExercise(a);

      expect(b.superset, isNull);
      expect(stored[b.id], isNull);
    });

    test('a move out of the group takes the exercise out of it', () async {
      final [a, b, c] = await three();
      await state.group(a, b);

      await state.append(a);

      expect([for (final each in state.activeWorkout!) each.superset], [null, null, null]);
      expect(stored.keys, containsAll([a.id, b.id]));
      expect(c.superset, isNull);
    });
  });
}

/// What the store knows the device still owes, in memory.
class _Owed implements LocalOwedWorkoutService {
  final unsent = <String>{};
  final deletes = <String>{};

  /// Answers [unsentWorkouts] in its own time, when a test holds it back.
  final Future<Set<String>>? unsentAnswer;

  new({this.unsentAnswer});

  @override
  Future<Set<String>> unsentWorkouts(String userId) async => await unsentAnswer ?? {...unsent};

  /// Edits written as owed, in order.
  final edits = <Workout>[];

  /// The next edit's write fails, as a disk might.
  bool editFails = false;

  @override
  Future<void> oweWorkoutEdit(Workout workout, String userId) async {
    if (editGate case final gate?) {
      editGate = null;
      await gate.future;
    }
    if (editFails) {
      editFails = false;
      throw StateError('disk I/O error');
    }
    edits.add(workout);
  }

  /// Holds the next owed edit's store open until it completes.
  Completer<void>? editGate;

  /// The next delete's mark failing to write, as a locked store's would.
  bool deleteMarkFails = false;

  @override
  Future<void> oweWorkoutDelete(String workoutId, String userId) async {
    if (deleteMarkFails) {
      deleteMarkFails = false;
      throw StateError('locked');
    }
    deletes.add(workoutId);
  }

  @override
  Future<void> settleWorkoutDelete(String workoutId, String userId) async => deletes.remove(workoutId);

  @override
  Future<Set<String>> owedWorkoutDeletes(String userId) async => {...deletes};
}

/// Where the feed was left, and the copies it found out of date, in memory.
class _Feed implements LocalWorkoutFeedService {
  String? cursor;

  /// Every copy marked out of date.
  final outdated = <String>{};

  /// Those due to be asked for again: to retry, or marked by another build.
  final due = <String>{};

  /// What the store holds, readable or not.
  final held = <String>{};

  /// A newer build is running: every mark is due.
  void upgrade() => due.addAll(outdated);

  @override
  Future<String?> getWorkoutFeedCursor(String userId) async => cursor;

  @override
  Future<void> storeWorkoutFeedCursor(String userId, String? cursor) async => this.cursor = cursor;

  /// Holds the next mark open until it completes.
  Completer<void>? markGate;

  @override
  Future<void> markWorkoutsOutdated(Iterable<String> workoutIds, String userId, {bool retry = false}) async {
    if (markGate case final held?) {
      markGate = null;
      await held.future;
    }
    outdated.addAll(workoutIds);
    switch (retry) {
      case true:
        due.addAll(workoutIds);
      case false:
        due.removeAll(workoutIds);
    }
  }

  @override
  Future<void> settleOutdatedWorkouts(Iterable<String> workoutIds, String userId) async {
    outdated.removeAll(workoutIds);
    due.removeAll(workoutIds);
  }

  @override
  Future<Set<String>> outdatedWorkouts(String userId) async => {...due};

  @override
  Future<Set<String>> heldWorkouts(Iterable<String> workoutIds, String userId) async {
    return workoutIds.toSet().intersection(held);
  }
}

/// The device's store of skipped launches, outliving each [Workouts].
class _LaunchCounts implements OwedTryService {
  final counts = <(String, String, String), int>{};

  @override
  Future<int> countTry(String kind, String rowId, String userId) async {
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

/// Counts whose next count is held until [countGate] completes.
class _HeldCount extends _LaunchCounts {
  Completer<void>? countGate;

  @override
  Future<int> countTry(String kind, String rowId, String userId) async {
    if (countGate case final held?) {
      countGate = null;
      await held.future;
    }
    return super.countTry(kind, rowId, userId);
  }
}

/// Counts whose next forgetting is held until [gate] completes.
class _HeldCounts extends _LaunchCounts {
  Completer<void>? gate;

  @override
  Future<void> forgetTries(String kind, String rowId, String userId) async {
    if (gate case final held?) {
      gate = null;
      await held.future;
    }
    await super.forgetTries(kind, rowId, userId);
  }
}

/// A store of counts that cannot write.
class _BrokenCounts implements OwedTryService {
  @override
  Future<int> countTry(String kind, String rowId, String userId) async => throw StateError('locked');

  @override
  Future<void> forgetTries(String kind, String rowId, String userId) async => throw StateError('locked');

  @override
  Future<Set<String>> counted(String kind, String userId) async => throw StateError('locked');
}

/// The plans kept for the server, and what reached it.
class _Plans implements LocalWorkoutPlanService, RemoteWorkoutPlanService {
  final unsent = <String>{};
  final sent = <String>[];

  @override
  Future<void> storeWorkoutPlan(String workoutId, String userId, Map<String, dynamic> plan) async =>
      unsent.add(workoutId);

  @override
  Future<List<({String workoutId, Map<String, dynamic> plan})>> getUnsentWorkoutPlans(String userId) async => [
    for (final each in unsent) (workoutId: each, plan: const <String, dynamic>{}),
  ];

  @override
  Future<void> markWorkoutPlanSent(String workoutId) async => unsent.remove(workoutId);

  @override
  Future<void> saveWorkoutPlan(String workoutId, WorkoutPlan plan) async => sent.add(workoutId);
}

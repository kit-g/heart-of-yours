import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'test_utils.dart';

/// What the device owes the server, end to end (#917): the real notifiers,
/// wired as the app wires them, against a server that goes away and comes
/// back. It grows a case with each piece of what is owed.
void main() {
  late _World world;

  setUp(() => world = _World('u1'));

  test('a workout finished offline goes up when the server is back, and tells what waited on it', () async {
    world.goOffline();
    final done = await world.workouts.logWorkout(_workout());
    await world.settle();
    expect(world.sent, isEmpty);

    world.goOnline();
    await world.workouts.syncPendingWorkouts();
    await world.settle();

    expect(world.sent, ['workout ${done.id}']);
    expect(world.landed, 1);
    expect(await world.workouts.isOnServer(done.id), isTrue);
  });

  test('a workout the server refuses is no workout to wait for', () async {
    world.refuseWorkouts = true;
    final done = await world.workouts.logWorkout(_workout());
    await world.settle();

    expect(await world.workouts.isOnServer(done.id), isTrue, reason: 'refused: what waited on it may go');
  });
}

Workout _workout() {
  final bench = Exercise.fromJson({'id': 'bench', 'name': 'Bench Press', 'category': 'Barbell', 'target': 'Chest'});
  final workout = Workout(name: 'Push')
    ..start = DateTime.utc(2026, 12, 1, 9)
    ..add(bench);
  workout.first.first
    ..setMeasurements(weight: 20, reps: 10)
    ..isCompleted = true;
  workout.end = DateTime.utc(2026, 12, 1, 10);
  return workout;
}

/// The notifiers, wired as the app wires them (#917), and the server they
/// talk to.
class _World {
  final String uid;
  final access = RemoteAccess();
  final localWorkouts = MockWorkoutService();
  final remoteWorkouts = MockRemoteWorkoutService();
  late final Workouts workouts;

  /// What reached the server, in order.
  final sent = <String>[];
  var landed = 0;
  bool refuseWorkouts = false;
  bool _offline = false;

  new(this.uid) {
    when(remoteWorkouts.saveWorkout(any)).thenAnswer((i) async {
      final workout = i.positionalArguments.first as Workout;
      if (_offline) throw Exception('Connection failed');
      if (refuseWorkouts) throw refusedAs({'code': 'unknown_exercise'}, status: 404);
      sent.add('workout ${workout.id}');
      return Workout.fromJson({...workout.toMap(), 'synced': true});
    });
    when(localWorkouts.getWorkoutHistory(any)).thenAnswer((_) async => <Workout>[]);
    when(localWorkouts.getWorkout(any, any)).thenAnswer((_) async => null);

    workouts = Workouts(service: localWorkouts, remoteService: remoteWorkouts, remote: access)
      ..userId = uid
      ..onLanded = () => landed++;
  }

  void goOffline() => _offline = true;

  void goOnline() => _offline = false;

  /// Every send behind the device's writes, done.
  Future<void> settle() async {
    for (final _ in Iterable<void>.generate(3)) {
      await workouts.sending;
      await pumpEventQueue();
    }
  }
}

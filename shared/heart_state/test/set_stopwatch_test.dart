import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

void main() {
  late Workout workout;
  late DateTime now;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    workout = Workout()..add(Exercise(name: 'Plank', category: .duration, target: .core));
    now = DateTime.utc(2026, 10, 3);
  });

  test('counts wall-clock seconds, not ticks, and only one set runs', () async {
    final clock = SetStopwatch(now: () => now);
    addTearDown(clock.dispose);
    final set = workout.first.first;
    final next = ExerciseSet(set.exercise);
    workout.first.add(next);
    await clock.start(workout, set);
    now = now.add(const Duration(hours: 1, minutes: 2, seconds: 3));
    expect(clock.elapsed, 3723);
    await clock.start(workout, next);
    expect(clock.setId, set.id);
    expect(clock.stop(), 3723);
    expect(clock.isRunning, isFalse);
    expect(set.duration, isNull, reason: 'only the caller writes the completed duration');
  });

  test('a pause holds the count, a resume carries on from it, and a cold start keeps the pause', () async {
    final clock = SetStopwatch(persistent: true, now: () => now);
    final set = workout.first.first;
    await clock.start(workout, set);
    now = now.add(const Duration(seconds: 30));
    await clock.pause();
    expect(clock.isPaused, isTrue);
    now = now.add(const Duration(minutes: 2));
    expect(clock.elapsed, 30, reason: 'paused time is not counted');
    clock.dispose();

    final restored = SetStopwatch(persistent: true, now: () => now);
    addTearDown(restored.dispose);
    await restored.restore(workout);
    expect(restored.isPaused, isTrue);
    expect(restored.elapsed, 30);
    await restored.resume();
    now = now.add(const Duration(seconds: 15));
    expect(restored.isPaused, isFalse);
    expect(restored.elapsed, 45);
  });

  test('a shift moves the count either way, never below zero, and what stops is what shows (#837)', () async {
    final clock = SetStopwatch(persistent: true, now: () => now);
    final set = workout.first.first;
    var heard = 0;
    clock.addListener(() => heard++);
    await clock.start(workout, set);
    now = now.add(const Duration(seconds: 25));

    await clock.shift(const Duration(seconds: 10));
    expect(clock.elapsed, 35);
    expect(clock.seconds.value, 35, reason: 'shown at once, not on the next second');
    await clock.shift(const Duration(seconds: -10));
    await clock.shift(const Duration(seconds: -10));
    expect(clock.elapsed, 15);
    expect(heard, 4, reason: 'the lock screen and the watch count from the start, and hear it moved');

    // further back than there is: zero, and it counts on from there
    await clock.shift(const Duration(seconds: -20));
    expect(clock.elapsed, 0);
    now = now.add(const Duration(seconds: 7));
    expect(clock.elapsed, 7);

    // paused, it moves and stays paused; never before the pause
    await clock.pause();
    now = now.add(const Duration(minutes: 5));
    await clock.shift(const Duration(seconds: 10));
    expect(clock.isPaused, isTrue);
    expect(clock.elapsed, 17);
    await clock.shift(const Duration(seconds: -30));
    expect(clock.elapsed, 0);
    await clock.shift(const Duration(seconds: 10));
    clock.dispose();

    // the moved start is the one a cold start finds
    final restored = SetStopwatch(persistent: true, now: () => now);
    addTearDown(restored.dispose);
    await restored.restore(workout);
    expect(restored.elapsed, 10);
    await restored.resume();
    now = now.add(const Duration(seconds: 5));
    expect(restored.stop(), 15);
  });

  // The count shown is the count Done logs (#837): the dial turns over on the
  // start's seconds, wherever in one the clock was resumed or stepped.
  test('resumed part way through a second, the count shown is never behind the one a stop logs', () {
    fakeAsync((async) {
      final base = DateTime.utc(2026, 10, 3);
      final clock = SetStopwatch(now: () => base.add(async.elapsed));
      final set = workout.first.first;
      clock.start(workout, set);
      async.elapse(const Duration(seconds: 25, milliseconds: 700));
      expect(clock.seconds.value, 25);

      clock.pause();
      async.elapse(const Duration(seconds: 10, milliseconds: 150));
      clock.resume();
      // 25.7 s in: the next second is 300 ms off, not a whole one
      async.elapse(const Duration(milliseconds: 400));
      expect(clock.elapsed, 26);
      expect(clock.seconds.value, 26, reason: 'a stop now logs 26');
      async.elapse(const Duration(milliseconds: 950));
      expect(clock.seconds.value, clock.elapsed);

      // a step moves the count shown, whole: ten on is ten more on the dial,
      // and the next second lands a second after the tap
      async.elapse(const Duration(milliseconds: 500));
      final shown = clock.seconds.value;
      clock.shift(const Duration(seconds: 10));
      expect(clock.seconds.value, shown + 10);
      async.elapse(const Duration(milliseconds: 950));
      expect(clock.seconds.value, shown + 10);
      expect(clock.elapsed, shown + 10);
      async.elapse(const Duration(milliseconds: 100));
      expect(clock.seconds.value, shown + 11);

      clock.shift(const Duration(seconds: -10));
      expect(clock.seconds.value, shown + 1);
      async.elapse(const Duration(milliseconds: 600));
      expect(clock.stop(), shown + 1, reason: 'what stops is what shows');
      clock.dispose();
    });
  });

  test('restored part way through a second, the dial turns over with the clock', () {
    fakeAsync((async) {
      final base = DateTime.utc(2026, 10, 3);
      final set = workout.first.first;
      SharedPreferences.setMockInitialValues({
        'setStopwatch.running': jsonEncode({
          'workoutId': workout.id,
          'setId': set.id,
          'start': base.subtract(const Duration(seconds: 65, milliseconds: 800)).toIso8601String(),
        }),
      });
      final clock = SetStopwatch(persistent: true, now: () => base.add(async.elapsed));
      clock.restore(workout);
      async.flushMicrotasks();
      expect(clock.seconds.value, 65);
      async.elapse(const Duration(milliseconds: 250));
      expect(clock.seconds.value, 66);
      expect(clock.stop(), 66);
      clock.dispose();
    });
  });

  test('a shift with nothing running does nothing', () async {
    final clock = SetStopwatch(now: () => now);
    addTearDown(clock.dispose);
    await clock.shift(const Duration(seconds: 10));
    expect(clock.isRunning, isFalse);
    expect(clock.elapsed, 0);
  });

  test('a cancel writes nothing and leaves no entry behind', () async {
    final clock = SetStopwatch(persistent: true, now: () => now);
    addTearDown(clock.dispose);
    final set = workout.first.first;
    await clock.start(workout, set);
    now = now.add(const Duration(seconds: 20));
    clock.clear();
    expect(clock.isRunning, isFalse);
    expect(set.duration, isNull);
    expect((await SharedPreferences.getInstance()).get('setStopwatch.running'), isNull);
  });

  test('a cold start restores the instant, and stop removes the local entry', () async {
    final first = SetStopwatch(persistent: true, now: () => now);
    await first.start(workout, workout.first.first);
    first.dispose();
    now = now.add(const Duration(minutes: 9, seconds: 5));
    final resumed = SetStopwatch(persistent: true, now: () => now);
    addTearDown(resumed.dispose);
    await resumed.restore(workout);
    expect(resumed.setId, workout.first.first.id);
    expect(resumed.elapsed, 545);
    resumed.stop();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('setStopwatch.running'), isNull);
  });

  test('completed, missing, other-workout and malformed entries are discarded', () async {
    final set = workout.first.first;
    for (final entry in [
      'broken',
      jsonEncode({'workoutId': 'elsewhere', 'setId': set.id, 'start': now.toIso8601String()}),
      jsonEncode({'workoutId': workout.id, 'setId': 'gone', 'start': now.toIso8601String()}),
      jsonEncode({'workoutId': workout.id, 'setId': set.id, 'start': 'bad'}),
    ]) {
      SharedPreferences.setMockInitialValues({'setStopwatch.running': entry});
      final clock = SetStopwatch(persistent: true);
      await clock.restore(workout);
      expect(clock.isRunning, isFalse);
      clock.dispose();
    }
    set.isCompleted = true;
    SharedPreferences.setMockInitialValues({
      'setStopwatch.running': jsonEncode({
        'workoutId': workout.id,
        'setId': set.id,
        'start': now.toIso8601String(),
      }),
    });
    final clock = SetStopwatch(persistent: true);
    await clock.restore(workout);
    expect(clock.isRunning, isFalse);
    clock.dispose();
  });

  test('a completed set or a non-timed set never starts', () async {
    final clock = SetStopwatch();
    addTearDown(clock.dispose);
    workout.first.first.isCompleted = true;
    await clock.start(workout, workout.first.first);
    expect(clock.isRunning, isFalse);
    final bench = Exercise(name: 'Bench', category: .barbell, target: .chest);
    workout.add(bench);
    await clock.start(workout, workout.last.first);
    expect(clock.isRunning, isFalse);
  });

  test('a loaded hold is timed like a plain one', () async {
    final clock = SetStopwatch(now: () => now);
    addTearDown(clock.dispose);
    workout.add(Exercise(name: 'Plank (Weighted)', category: .weightedDuration, target: .core));
    await clock.start(workout, workout.last.first);
    expect(clock.isRunning, isTrue);
  });
}

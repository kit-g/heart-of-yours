import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

/// Drop sets as one effort (#614): a drop belongs to the set before it unless
/// that is a warm-up or there is none, and an effort counts as one set.
void main() {
  final bench = Exercise(name: 'Bench Press', category: .barbell, target: .chest);

  ExerciseSet set(SetType type, {bool done = true}) {
    final set = ExerciseSet(bench, setType: type);
    if (done) set.isCompleted = true;
    return set;
  }

  test('a set and the drops after it are one effort, and the next plain set starts another', () {
    final sets = [set(.warmup), set(.normal), set(.drop), set(.drop), set(.normal), set(.drop)];
    expect(sets.countEfforts(), 2);
  });

  test('a drop with no working set before it starts an effort of its own', () {
    expect([set(.drop), set(.drop)].countEfforts(), 1);
    expect([set(.warmup), set(.drop), set(.drop)].countEfforts(), 1);
  });

  test('a failure set leads an effort like a plain one', () {
    expect([set(.failure), set(.drop)].countEfforts(), 1);
  });

  test('only ticked working sets count by default, and a plan counts what it lists', () {
    final sets = [set(.normal), set(.drop, done: false), set(.normal, done: false), set(.warmup)];
    expect(sets.countEfforts(), 1);
    expect(sets.countEfforts((each) => each.setType != .warmup), 2);
  });

  test('a set never ticked is passed over, as once finishing removes it', () {
    expect([set(.normal, done: false), set(.drop)].countEfforts(), 1);
    expect([set(.normal), set(.drop, done: false), set(.drop)].countEfforts(), 1);
    expect([set(.normal), set(.warmup, done: false), set(.drop)].countEfforts(), 1);
    expect([set(.normal), set(.warmup), set(.drop)].countEfforts(), 2);
  });

  test('a discarded entry is passed over: discarding never adds a set, and its drops still count', () {
    final top = set(.normal);
    final bad = set(.drop);
    bool kept(ExerciseSet each) => isTickedWorkingSet(each) && each != top && each != bad;
    expect([top, set(.drop)].countEfforts(kept), 1);
    expect([set(.normal), bad, set(.drop)].countEfforts(kept), 1);
  });

  group('rows', () {
    test('a set and the drops after it are one effort; a warm-up and a stray drop stand alone', () {
      final sets = [set(.warmup), set(.drop), set(.normal), set(.drop), set(.drop), set(.failure), set(.drop)];
      expect(sets.efforts.map((effort) => effort.length), [1, 1, 3, 2]);
      expect(sets.effortOf(sets[4]), [sets[2], sets[3], sets[4]]);
      expect(sets.effortOf(sets[0]), [sets[0]]);
      expect(sets.dropCount, 3);
    });

    test('a drop straight after a stray drop hangs off it', () {
      final sets = [set(.drop), set(.drop)];
      expect(sets.efforts.map((effort) => effort.length), [2]);
    });

    test('a new drop starts after its effort and before the next set', () {
      final at = DateTime.utc(2026, 12, 6, 10);
      final last = ExerciseSet(bench, start: at);
      final next = ExerciseSet(bench, start: at.add(const Duration(seconds: 4)));
      expect(dropStart(last, next), at.add(const Duration(seconds: 2)));
      expect(dropStart(last, null).isAfter(at), isTrue);
      // a copy staggered a millisecond behind still leaves room
      final close = ExerciseSet(bench, start: at.add(const Duration(milliseconds: 1)));
      final between = dropStart(last, close);
      expect(between.isAfter(at) && between.isBefore(close.start), isTrue);
    });

    test('addDropTo puts the drop behind the effort, the rest behind it, unticked and with no target', () {
      final exercise = WorkoutExercise(starter: ExerciseSet(bench, weight: 100, reps: 8)..isCompleted = true);
      final plain = ExerciseSet(bench, weight: 100, reps: 8);
      exercise.add(plain);
      final lead = exercise.first;

      final (:drop, :after) = addDropTo(exercise, lead)!;

      expect(exercise.toList(), [same(lead), same(drop), same(plain)]);
      expect(after, [same(plain)]);
      expect(
        (drop.setType, drop.weight, drop.reps, drop.isCompleted, drop.target),
        (SetType.drop, 100.0, 8, false, null),
      );
      expect(exercise.toList()..sort(), exercise.toList());
    });

    test('a drop after the last set starts now, never before the set it follows', () {
      final at = DateTime.utc(2026, 12, 6, 10);
      final last = ExerciseSet(bench, start: at);
      final now = at.add(const Duration(minutes: 2));
      expect(dropStart(last, null, now: now), now);
      // a clock behind the set still starts the drop after it
      expect(
        dropStart(last, null, now: at.subtract(const Duration(seconds: 1))),
        at.add(const Duration(microseconds: 1)),
      );
    });

    // a workout read back from the device: its sets start where they were
    // parsed, microseconds apart or in the same one
    test('with no room before the next set, the sets behind move back and keep their order', () {
      final at = DateTime.utc(2026, 12, 6, 10);
      final exercise = WorkoutExercise(
        starter: ExerciseSet(bench, weight: 100, reps: 8, start: at)..isCompleted = true,
      );
      final second = ExerciseSet(bench, weight: 100, reps: 8, start: at.add(const Duration(microseconds: 1)))
        ..isCompleted = true;
      final third = ExerciseSet(bench, weight: 100, reps: 8, start: at.add(const Duration(microseconds: 1)));
      exercise
        ..add(second)
        ..add(third);
      final lead = exercise.first;

      final (:drop, :after) = addDropTo(exercise, lead, now: at.add(const Duration(minutes: 5)))!;

      final sets = exercise.toList();
      expect(sets, [lead, drop, second, third]);
      expect(after, [second, third]);
      expect(sets.map((set) => set.start).toList(), (sets.toList()..sort()).map((set) => set.start).toList());
      for (final (index, set) in sets.indexed.skip(1)) {
        expect(set.start.isAfter(sets[index - 1].start), isTrue, reason: '$index');
      }
      // moved, still themselves
      expect((sets[2].id, sets[2].isCompleted, sets[2].weight), (second.id, true, 100.0));
      expect(sets.effortOf(drop), [lead, drop]);
    });

    test('a set that is not the exercise\'s changes nothing', () {
      final exercise = WorkoutExercise(starter: ExerciseSet(bench, weight: 100, reps: 8));
      final before = exercise.toList();
      expect(addDropTo(exercise, ExerciseSet(bench, weight: 50, reps: 5)), isNull);
      expect(exercise.toList(), before);
    });
  });
}

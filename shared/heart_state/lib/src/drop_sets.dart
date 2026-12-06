import 'package:heart_models/heart_models.dart';

/// Drop sets as one effort (#614): a set typed [SetType.drop] belongs to the
/// set before it, unless that set is a warm-up or there is none. A working
/// set and the drops after it are one effort, and the next set that is not a
/// drop starts the next. Read from the order of the sets alone, so every drop
/// set ever logged, imports included, groups with no change to the data.
///
/// An effort counts as one set wherever sets are counted; volume counts the
/// load of every drop; and no drop can hold a record (the decisions on #614).
extension DropEfforts on Iterable<ExerciseSet> {
  /// The sets [counts] keeps (by default the ticked working sets: the count
  /// History, the muscle map, the lenses, goals and recaps show), counted by
  /// effort. A drop adds nothing when the nearest set before it that [counts]
  /// keeps is not a warm-up. A set [counts] leaves out, one never ticked or a
  /// discarded entry, is passed over: finishing removes an unticked set, so
  /// the workout in progress and the finished one count alike, and discarding
  /// a bad entry never adds a set. A ticked warm-up ends the effort before it
  /// whether or not it is counted. The stored counts read the same rule.
  int countEfforts([bool Function(ExerciseSet set) counts = isTickedWorkingSet]) {
    var count = 0;
    var open = false;
    for (final set in this) {
      final kept = counts(set);
      if (set.setType == .warmup) {
        if (kept) count++;
        if (kept || set.isCompleted) open = false;
        continue;
      }
      if (!kept) continue;
      if (!(set.setType == .drop && open)) count++;
      open = true;
    }
    return count;
  }
}

/// Ticked and not a warm-up: the sets every record, chart, lens count and
/// goal counts (#151).
bool isTickedWorkingSet(ExerciseSet set) => set.isCompleted && set.setType != .warmup;

/// How a set table lays an exercise's sets out (#614): which rows are drops
/// hanging off the set before, and which sets make one effort. Read from the
/// order alone, ticked or not, so a row never changes shape as it is ticked.
extension DropEffortRows on Iterable<ExerciseSet> {
  /// The efforts, in order: a set and the drops straight after it. A warm-up
  /// is an effort of its own, and so is a drop with nothing to hang off (the
  /// first set, or one straight after a warm-up).
  List<List<ExerciseSet>> get efforts {
    return fold(<List<ExerciseSet>>[], (efforts, set) {
      return switch (efforts.lastOrNull) {
        final List<ExerciseSet> open when set.setType == .drop && open.first.setType != .warmup => [
          ...efforts.take(efforts.length - 1),
          [...open, set],
        ],
        _ => [
          ...efforts,
          [set],
        ],
      };
    });
  }

  /// How many drops hang off a set: what a plan says beside its set count
  /// ("3 sets, 3 drops").
  int get dropCount => efforts.fold(0, (sum, effort) => sum + effort.length - 1);

  /// The effort [set] is part of, itself alone when it is in none.
  List<ExerciseSet> effortOf(ExerciseSet set) {
    return efforts.firstWhere((effort) => effort.contains(set), orElse: () => [set]);
  }
}

/// The smallest step between two starts that still orders them.
const _tick = Duration(microseconds: 1);

/// When a drop added to an effort starts, so the server, which orders sets
/// by their start, keeps it straight after [last], the effort's last set, and
/// before [next], the set after the effort.
///
/// With no set after it, the drop starts [now]: it is done after the sets
/// before it, and its work time is its own. With no room before [next] (sets
/// read back from the device start microseconds apart, or in the same one),
/// it starts a tick after [last], and [addDropTo] moves the sets behind it.
DateTime dropStart(ExerciseSet last, ExerciseSet? next, {DateTime? now}) {
  final floor = last.start.add(_tick);
  return switch (next) {
    null => switch (now ?? DateTime.timestamp()) {
      final now when now.isAfter(floor) => now,
      _ => floor,
    },
    final next when next.start.difference(last.start) > _tick => last.start.add(next.start.difference(last.start) ~/ 2),
    _ => floor,
  };
}

/// The drop "Add drop" adds after [effort]: its last set again, to retype.
ExerciseSet nextDrop(List<ExerciseSet> effort, ExerciseSet? next, {DateTime? now}) {
  return effort.last.copy(start: dropStart(effort.last, next, now: now))
    ..setType = .drop
    // what the set before aimed for is not what its drop does
    ..target = null;
}

/// Puts a new drop at the end of [set]'s effort in [exercise]: the drop, and
/// the sets that follow it, taken out and put back behind it. A store that
/// reads sets in the order they were written rewrites those too, and so does
/// the server's order: a set behind that starts no later than the one before
/// it starts again, a tick later, as itself. Null, and no change, when [set]
/// is not one of [exercise]'s.
({ExerciseSet drop, List<ExerciseSet> after})? addDropTo(
  WorkoutExercise exercise,
  ExerciseSet set, {
  DateTime? now,
}) {
  if (!exercise.contains(set)) return null;
  final sets = exercise.toList();
  final effort = sets.effortOf(set);
  final after = sets.skip(sets.indexOf(effort.last) + 1).toList();
  final drop = nextDrop(effort, after.firstOrNull, now: now);
  final behind = after.fold(<ExerciseSet>[], (placed, each) {
    final floor = (placed.lastOrNull ?? drop).start;
    return [
      ...placed,
      each.start.isAfter(floor) ? each : each.copy(sameId: true, start: floor.add(_tick)),
    ];
  });
  after.forEach(exercise.remove);
  [drop, ...behind].forEach(exercise.add);
  return (drop: drop, after: behind);
}

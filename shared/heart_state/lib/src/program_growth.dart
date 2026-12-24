import 'dart:math';

import 'package:heart_models/heart_models.dart';

/// What one finished program workout did to one of its exercises (#350): the
/// step heart_models' `Progression` took, the base it took it from, and what
/// was written for it, which "Keep" takes back (#351).
///
/// A [Hold] is never one of these: nothing moved and nothing counts. A
/// [Missed] is, though it writes nothing — the streak it reports is how close
/// the next one comes to a cut, and a move is never silent.
final class GrowthMove {
  final String exerciseId;

  /// The template exercise the base belongs to, when the program keeps one
  /// per occurrence of a lift used twice; null for the exercise's own.
  final String? slot;

  /// The base the step was taken from; null before the first, and for a
  /// ladder, which keeps none.
  final num? before;

  final ProgressionStep step;

  /// A test session's training max (`Program.tests`): [step] is the [Grow]
  /// to the base it set, judged against no rule.
  final bool isTest;

  /// How many misses in a row make a cut, for a [Missed]: "1 of 3".
  final int? cutAfter;

  /// The base written for a [Grow], a [Cut] or a test; deleting it is "Keep".
  final ProgramBase? base;

  /// The advance written for an [Advance], or the stage step for a
  /// [ToStage]; undoing it is "Keep".
  final ProgramAction? action;

  const new({
    required this.exerciseId,
    required this.step,
    this.slot,
    this.before,
    this.isTest = false,
    this.cutAfter,
    this.base,
    this.action,
  });

  GrowthMove written({ProgramBase? base, ProgramAction? action}) {
    return GrowthMove(
      exerciseId: exerciseId,
      step: step,
      slot: slot,
      before: before,
      isTest: isTest,
      cutAfter: cutAfter,
      base: base,
      action: action,
    );
  }
}

/// When a move of a program's counts from: one a workout caused, from that
/// workout's start in [starts], however late a device got round to writing it;
/// one by hand, or by a workout not among them, from when it was made ([at]).
/// A session logged after the fact is written days on, and everything that
/// asks what came before another goes by this.
DateTime movedAt(String? workoutId, DateTime at, Map<String, DateTime> starts) => starts[workoutId] ?? at;

/// When each of [workouts] began, by id, for [movedAt].
Map<String, DateTime> startsOf(Iterable<Workout> workouts) => {
  for (final workout in workouts) workout.id: workout.start,
};

/// A program session as run: the program's workouts before it, each with
/// whether it fell in a lighter cycle, which neither misses nor breaks a
/// streak.
typedef EarlierSession = ({Workout workout, bool lighter});

/// The steps [workout] takes in [program] (#350), computed and not yet
/// written: one per exercise the program has a rule for, or per occurrence
/// of a lift whose program keeps a base per slot; a base per exercise of a
/// test session instead.
///
/// [bases] are the program's current ones, before [workout], and [actions]
/// its steps so far, which say what stage a stages rule is on. [earlier] are
/// the program's workouts before it, oldest first. [before] is the position
/// the workout was done in, and [closesCycle] whether it completed that
/// week's cycle. [session] is the template it was started from, which names
/// the occurrences a slotted base is kept for, and [slots] which of them each
/// of [workout]'s exercises was ([slotsOf], read before the finish dropped
/// any); without them, the nth occurrence is the nth.
///
/// Pure: offline and signed out alike, what the device writes is what this
/// returns.
List<GrowthMove> growthOf(
  Program program,
  Workout workout, {
  required Map<String, ProgramBase> bases,
  Iterable<ProgramAction> actions = const [],
  required List<EarlierSession> earlier,
  required ProgramPosition before,
  required bool closesCycle,
  Template? session,
  Map<String, String>? slots,
}) {
  final starts = startsOf([...earlier.map((each) => each.workout), workout]);
  final groups = _groups(program, workout, session: session, bases: bases, slots: slots);
  final stages = currentStages(actions);
  final moved = _stageMoves(actions, starts);

  if (program.tests[workout.templateId] case final ProgramTest test) {
    return [
      for (final group in groups)
        if (Progression.test(
              group.sets,
              share: test.share,
              step: _stepOf(program.ruleFor(group.exerciseId, slot: group.slot)),
            )
            case final num value)
          GrowthMove(
            exerciseId: group.exerciseId,
            slot: group.slot,
            before: bases[group.key]?.value,
            step: Grow(value),
            isTest: true,
          ),
    ];
  }

  final moves = <GrowthMove>[];
  for (final group in groups) {
    final rule = program.ruleFor(group.exerciseId, slot: group.slot);
    if (rule == null) continue;
    final base = program.atSlot(bases, group.exerciseId, slot: group.slot);
    final stage = program.atSlot(stages, group.exerciseId, slot: group.slot) ?? 0;

    // the streak runs since the base last changed, or a stages rule last
    // moved: a session before either was judged against something else
    // a session whose occurrences can't be told apart any more says nothing
    final changed = switch (base) {
      ProgramBase(:final workoutId, :final at) => movedAt(workoutId, at, starts),
      null => null,
    };
    final from = [?changed, ?program.atSlot(moved, group.exerciseId, slot: group.slot)].fold<DateTime?>(
      null,
      (latest, at) => latest == null || at.isAfter(latest) ? at : latest,
    );
    final since = [
      for (final each in earlier)
        if (from == null || each.workout.start.isAfter(from))
          if (_setsOf(each.workout, group, session: session) case final List<ExerciseSet> sets)
            (sets: sets, lighter: each.lighter),
    ];
    final misses = Progression.streak(
      rule,
      [for (final each in since) each.sets],
      lighter: [for (final each in since) each.lighter],
    );

    // a weight with nothing to grow from takes its first from this session —
    // "its first session sets one" — as a test session would: heart_models'
    // next() holds without a base, so a program with no test week never got
    // one, and every session after held too
    if (base == null && growsWeightBase(rule)) {
      if (suggestedBase(rule, group.sets) case final num first) {
        moves.add(GrowthMove(exerciseId: group.exerciseId, slot: group.slot, before: null, step: Grow(first)));
      }
      continue;
    }

    final step = Progression.next(
      rule: rule,
      base: base?.value,
      sets: group.sets,
      misses: misses,
      lighter: before.lighter,
      week: before.week,
      closesCycle: closesCycle,
      stage: stage,
    );
    if (step is Hold) continue;
    moves.add(
      GrowthMove(
        exerciseId: group.exerciseId,
        slot: group.slot,
        before: base?.value,
        step: step,
        cutAfter: rule.miss?.after,
      ),
    );
  }
  return moves;
}

/// The step a test's training max is rounded down to: its rule's, or 2.5.
num _stepOf(GrowthRule? rule) {
  return switch (rule) {
    AddWeight(:final step) ||
    RangeThenWeight(:final step) ||
    EffortThenWeight(:final step) ||
    ShareOfMax(:final step) ||
    Stages(:final step) => step,
    _ => 2.5,
  };
}

/// When each stages rule last moved, keyed like [currentStages].
Map<String, DateTime> _stageMoves(Iterable<ProgramAction> actions, Map<String, DateTime> starts) {
  final moved = <String, DateTime>{};
  for (final action in actions) {
    if (action case ProgramAction(kind: .stage, :final exercise?, :final workoutId, at: final written)) {
      final at = movedAt(workoutId, written, starts);
      final key = action.slot ?? exercise;
      if (moved[key] case final DateTime held when held.isAfter(at)) continue;
      moved[key] = at;
    }
  }
  return moved;
}

/// One exercise of a workout as a rule judges it: every occurrence's sets
/// together, or one occurrence's when the program keeps a base or a rule
/// for it.
typedef _Group = ({String exerciseId, String? slot, List<ExerciseSet> sets});

extension on _Group {
  /// What [currentBases] keys its base by.
  String get key => slot ?? exerciseId;
}

List<_Group> _groups(
  Program program,
  Workout workout, {
  Template? session,
  required Map<String, ProgramBase> bases,
  Map<String, String>? slots,
}) {
  final groups = <String, _Group>{};
  for (final (exercise, slot) in _occurrences(workout, session, slots: slots)) {
    final id = exercise.exercise.id;
    // an occurrence with a base or a rule of its own is judged on its own
    final own = switch (slot) {
      final String slot when bases.containsKey(slot) || program.rules.containsKey(slot) => slot,
      _ => null,
    };
    final key = own ?? id;
    final held = groups[key];
    groups[key] = (exerciseId: id, slot: own, sets: [...?held?.sets, ...exercise]);
  }
  return groups.values.toList();
}

/// Each of [workout]'s exercises by id, with the template exercise it was
/// started from: the nth occurrence of a lift in the workout is the nth in
/// [session]. Read while the workout still holds every exercise it started
/// with — the finish drops the ones nobody ticked, and after that a skipped
/// first occurrence would hand the second's sets to the first's slot.
Map<String, String> slotsOf(Workout workout, Template? session) {
  return {
    for (final (exercise, slot) in _occurrences(workout, session)) exercise.id: ?slot,
  };
}

/// Each of [workout]'s exercises with the template exercise it was started
/// from: [slots]' answer when given, else the nth occurrence of a lift in the
/// workout is the nth in [session]. A workout keeps no link to its
/// template's exercises, and a lift used twice in one session is the only
/// case a slot tells apart.
Iterable<(WorkoutExercise, String?)> _occurrences(
  Workout workout,
  Template? session, {
  Map<String, String>? slots,
}) sync* {
  if (slots != null) {
    for (final exercise in workout) {
      yield (exercise, slots[exercise.id]);
    }
    return;
  }
  final seen = <String, int>{};
  for (final exercise in workout) {
    final id = exercise.exercise.id;
    final nth = seen[id] = (seen[id] ?? -1) + 1;
    final slots = [
      for (final each in session ?? const <WorkoutExercise>[])
        if (each.exercise.id == id) each.id,
    ];
    yield (exercise, nth < slots.length ? slots[nth] : null);
  }
}

/// [group]'s exercise as an earlier [workout] did it: the same occurrence of
/// the same session for a slotted base, else every occurrence. Null when the
/// occurrences can't be told apart: the finish dropped one, and by position
/// the rest would be read as the wrong slots.
List<ExerciseSet>? _setsOf(Workout workout, _Group group, {Template? session}) {
  final slot = group.slot;
  if (slot == null) {
    return [
      for (final exercise in workout)
        if (exercise.exercise.id == group.exerciseId) ...exercise,
    ];
  }
  if (workout.templateId != session?.id) return const [];
  bool sameLift(WorkoutExercise exercise) => exercise.exercise.id == group.exerciseId;
  final planned = session?.where(sameLift).length ?? 0;
  if (workout.where(sameLift).length < planned) return null;
  return [
    for (final (exercise, each) in _occurrences(workout, session))
      if (each == slot) ...exercise,
  ];
}

/// Whether [rule] grows a weight from a base the user can set: a training max
/// (a share-of-max rule) or a working weight. Ladders climb exercises and
/// [Longer] grows a length, so neither has one.
bool growsWeightBase(GrowthRule? rule) {
  return switch (rule) {
    AddWeight() || RangeThenWeight() || EffortThenWeight() || ShareOfMax() || Stages() => true,
    _ => false,
  };
}

/// Where [rule] would start an exercise from the user's own [sets] of it, as
/// a test session would: a share-of-max rule takes 90% of the best Brzycki
/// estimate; a working weight, the heaviest working set. Null with nothing
/// to go on.
num? suggestedBase(GrowthRule? rule, Iterable<ExerciseSet> sets) {
  return switch (rule) {
    ShareOfMax() => Progression.test(sets, share: .9),
    _ =>
      sets
          .where((set) => set.isCompleted && set.setType != .warmup && (set.weight ?? 0) > 0)
          .map((set) => set.weight!)
          .fold<num?>(null, (best, weight) => best == null || weight > best ? weight : best),
  };
}

/// [program]'s rules once [rule] is how the occurrence [slot] of [exerciseId]
/// grows (#765): a rule picked on the program's page. [slots] are every
/// occurrence of the exercise in the program's sessions, [slot] among them.
///
/// [everywhere] is the rule for each of them: it is kept under the exercise,
/// and the rules of its occurrences go, so none of them keeps its own. Else
/// [slot] alone takes it, as a rule of its own, and the others keep theirs.
/// Null or [NoGrowth] is "As written": the key goes, unless the exercise's
/// own rule would still reach [slot], when [slot] keeps a [NoGrowth] of its
/// own that says so.
Map<String, GrowthRule> rulesWith(
  Program program, {
  required String exerciseId,
  required String slot,
  required Iterable<String> slots,
  required GrowthRule? rule,
  required bool everywhere,
}) {
  final grows = switch (rule) {
    null || NoGrowth() => null,
    final GrowthRule rule => rule,
  };
  final rules = {...program.rules};
  if (everywhere) {
    rules.remove(exerciseId);
    for (final each in {slot, ...slots}) {
      rules.remove(each);
    }
    if (grows != null) rules[exerciseId] = grows;
    return rules;
  }
  switch ((grows, rules[exerciseId])) {
    case (final GrowthRule grows, _):
      rules[slot] = grows;
    case (null, null || NoGrowth()):
      rules.remove(slot);
    case (null, _):
      rules[slot] = const NoGrowth();
  }
  return rules;
}

/// Why an effort rule held a weight a session's reps had earned (#765): its
/// sets topped their range, and the ratings stood in the way. Said on the
/// Done page; any other hold stays as silent as it was.
sealed class EffortHold {
  const new();
}

/// Set [number] (counting the exercise's working sets from 1) was rated
/// [rpe], harder than the [asked] RPE its reps in reserve make.
final class HarderThanPlanned extends EffortHold {
  final int number;
  final double rpe;
  final num asked;

  const new({required this.number, required this.rpe, required this.asked});

  @override
  bool operator ==(Object other) =>
      other is HarderThanPlanned && other.number == number && other.rpe == rpe && other.asked == asked;

  @override
  int get hashCode => Object.hash(number, rpe, asked);
}

/// [count] sets that asked for an effort have no rating, which the rule never
/// guesses.
final class Unrated extends EffortHold {
  final int count;

  const new(this.count);

  @override
  bool operator ==(Object other) => other is Unrated && other.count == count;

  @override
  int get hashCode => count.hashCode;
}

/// Why [rule] held [sets], one session's of one exercise, when it was the
/// ratings: an [EffortThenWeight] whose working sets all reached the top of
/// their range, but not at the effort asked. Null for any other hold, a
/// session short of its range or with a set short of its target among them,
/// and for one the ratings let grow.
///
/// Reads the sets as heart_models' `Progression` does: the effort asked is
/// the set's target's, else [byWeek]'s for a plain set; one that is rated
/// harder, or not rated, holds. A set harder than asked is the one said: a
/// rating would not change it.
EffortHold? effortHold(GrowthRule? rule, Iterable<ExerciseSet> sets, {num? byWeek}) {
  if (rule is! EffortThenWeight) return null;
  final working = sets
      .where((set) => set.isCompleted && set.setType != .warmup && !(set.target?.supplemental ?? false))
      .toList();
  if (working.isEmpty) return null;
  bool atTop(ExerciseSet set) {
    final reps = set.target?[.reps];
    final aim = reps?.max ?? reps?.min;
    return aim == null || (set.reps ?? 0) >= aim;
  }

  if (!working.every(atTop)) return null;
  num? asked(ExerciseSet set) => switch (set.target?.rir ?? (set.setType == .normal ? byWeek : null)) {
    final num rir => min(rir, EffortThenWeight.mostReserve),
    null => null,
  };
  for (final (index, set) in working.indexed) {
    if ((asked(set), set.rpe) case (final num rir, final double rpe) when 10 - rpe < rir) {
      return HarderThanPlanned(number: index + 1, rpe: rpe, asked: 10 - rir);
    }
  }
  final unrated = working.where((set) => asked(set) != null && set.rpe == null).length;
  return unrated > 0 ? Unrated(unrated) : null;
}

/// One row of a program's "How it grows" (#765): an exercise of its
/// sessions, or one occurrence of it that grows its own way.
final class GrowthEntry {
  /// What the program keys the rule and the base by: [slot] for an
  /// occurrence of its own, else the exercise's id.
  final String key;
  final Exercise exercise;

  /// The occurrence the row stands for: its own, or the exercise's first.
  /// Null for a rule whose exercise no session holds now.
  final String? slot;

  /// The session [slot] is in.
  final String? sessionId;

  /// Every occurrence of the exercise in the sessions, in order.
  final List<String> slots;

  /// The other sessions the exercise is in, without [sessionId]'s, in order.
  final List<String> elsewhere;

  const new({
    required this.key,
    required this.exercise,
    required this.slot,
    required this.sessionId,
    required this.slots,
    required this.elsewhere,
  });

  /// Whether the row is one occurrence growing its own way.
  bool get own => key == slot;
}

/// Every exercise of [sessions] as [program] grows it, in the sessions'
/// order: one row per exercise, and one per occurrence that keeps a rule or
/// a base of its own (its slot among [rules] or [baseKeys]). Then each rule
/// whose exercise no session holds, [lookup] naming it, so none goes unseen.
List<GrowthEntry> growthEntries(
  Program program,
  Iterable<Template> sessions, {
  Iterable<String> baseKeys = const [],
  Exercise? Function(String exerciseId)? lookup,
}) {
  final kept = {...program.rules.keys, ...baseKeys};
  final occurrences = [
    for (final session in sessions)
      for (final WorkoutExercise(id: slot, :exercise) in session) (slot: slot, exercise: exercise, session: session.id),
  ];
  List<String> slotsOf(String exerciseId) => [
    for (final each in occurrences)
      if (each.exercise.id == exerciseId) each.slot,
  ];
  List<String> sessionsBut(String exerciseId, String session) => {
    for (final each in occurrences)
      if (each.exercise.id == exerciseId && each.session != session) each.session,
  }.toList();

  final entries = <String, GrowthEntry>{};
  for (final (:slot, :exercise, :session) in occurrences) {
    final key = kept.contains(slot) ? slot : exercise.id;
    entries.putIfAbsent(
      key,
      () => GrowthEntry(
        key: key,
        exercise: exercise,
        slot: slot,
        sessionId: session,
        slots: slotsOf(exercise.id),
        elsewhere: sessionsBut(exercise.id, session),
      ),
    );
  }
  for (final key in program.rules.keys) {
    if (entries.containsKey(key) || occurrences.any((each) => each.slot == key)) continue;
    if (lookup?.call(key) case final Exercise exercise) {
      entries[key] = GrowthEntry(
        key: key,
        exercise: exercise,
        slot: null,
        sessionId: null,
        slots: const [],
        elsewhere: const [],
      );
    }
  }
  return entries.values.toList();
}

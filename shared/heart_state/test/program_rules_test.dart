import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

/// A rule picked for a program's exercise (#765): where it is kept, and why
/// an effort rule held.
void main() {
  const step = AddWeight(step: 2.5);
  const effort = EffortThenWeight(step: 2.5);

  Program program(Map<String, GrowthRule> rules) =>
      Program(id: 'p1', name: 'Mine', sessions: const ['a', 'b'], rules: rules);

  group('rulesWith', () {
    test('everywhere keeps it under the exercise, and takes the occurrences\' own away', () {
      final rules = rulesWith(
        program({'slot-a': step, 'other': step}),
        exerciseId: 'bench',
        slot: 'slot-a',
        slots: const ['slot-a', 'slot-b'],
        rule: effort,
        everywhere: true,
      );
      expect(rules, {'bench': effort, 'other': step});
    });

    test('one occurrence takes a rule of its own, and the exercise keeps its', () {
      final rules = rulesWith(
        program({'bench': step}),
        exerciseId: 'bench',
        slot: 'slot-a',
        slots: const ['slot-a', 'slot-b'],
        rule: effort,
        everywhere: false,
      );
      expect(rules, {'bench': step, 'slot-a': effort});
    });

    test('as written everywhere takes every rule of the exercise away', () {
      final rules = rulesWith(
        program({'bench': step, 'slot-b': effort}),
        exerciseId: 'bench',
        slot: 'slot-a',
        slots: const ['slot-a', 'slot-b'],
        rule: const NoGrowth(),
        everywhere: true,
      );
      expect(rules, isEmpty);
    });

    test("as written in one occurrence says so where the exercise's rule would reach it", () {
      final rules = rulesWith(
        program({'bench': step, 'slot-a': effort}),
        exerciseId: 'bench',
        slot: 'slot-a',
        slots: const ['slot-a', 'slot-b'],
        rule: null,
        everywhere: false,
      );
      expect(rules, {'bench': step, 'slot-a': const NoGrowth()});

      final alone = rulesWith(
        program({'slot-a': effort}),
        exerciseId: 'bench',
        slot: 'slot-a',
        slots: const ['slot-a', 'slot-b'],
        rule: null,
        everywhere: false,
      );
      expect(alone, isEmpty);
    });
  });

  group('effortHold', () {
    final bench = Exercise.fromJson({'id': 'bench', 'name': 'Bench', 'category': 'Barbell', 'target': 'Chest'});

    ExerciseSet set({int reps = 5, double? rpe, num? rir = 2, SetType type = .normal}) {
      return ExerciseSet(
        bench,
        reps: reps,
        weight: 60,
        rpe: rpe,
        setType: type,
        target: SetTarget(const {.reps: TargetRange(min: 5, max: 5)}, rir: rir),
      )..isCompleted = true;
    }

    test('a set rated harder than asked is the one said', () {
      expect(
        effortHold(effort, [set(rpe: 8), set(rpe: 9), set()]),
        const HarderThanPlanned(number: 2, rpe: 9, asked: 8),
      );
    });

    test('sets left unrated are counted', () {
      expect(effortHold(effort, [set(rpe: 8), set(), set()]), const Unrated(2));
    });

    test('says nothing short of the range, under another rule, or once the ratings let it grow', () {
      expect(effortHold(effort, [set(reps: 4)]), isNull);
      expect(effortHold(step, [set()]), isNull);
      expect(effortHold(effort, [set(rpe: 8), set(rpe: 7)]), isNull);
      expect(effortHold(effort, [set(rir: null)]), isNull, reason: 'asked for none');
    });

    test('the set named is numbered as the set list numbers it: a drop takes no number of its own', () {
      final drop = ExerciseSet(bench, reps: 5, weight: 50, setType: .drop, target: SetTarget(const {}))
        ..isCompleted = true;
      expect(
        effortHold(effort, [set(rpe: 8), drop, set(rpe: 9)]),
        const HarderThanPlanned(number: 2, rpe: 9, asked: 8),
      );
    });

    test("a plain set without a target's effort is asked the week's", () {
      expect(effortHold(effort, [set(rir: null)], byWeek: 1), const Unrated(1));
      expect(
        effortHold(effort, [set(rir: null, rpe: 9.5)], byWeek: 1),
        const HarderThanPlanned(number: 1, rpe: 9.5, asked: 9),
      );
    });
  });

  group('growthEntries', () {
    Template session(String id, String name, List<(String, Exercise)> slots) {
      return Template.fromJson({
        'id': id,
        'name': name,
        'order': 0,
        'exercises': [
          for (final (slot, exercise) in slots) {'id': slot, 'exercise': exercise.toMap(), 'sets': const []},
        ],
      });
    }

    final bench = Exercise.fromJson({'id': 'bench', 'name': 'Bench', 'category': 'Barbell', 'target': 'Chest'});
    final push = session('a', 'Push', [('slot-a', bench)]);
    final pull = session('b', 'Pull', [('slot-b', bench)]);

    test("the exercise's row reaches and names only the sessions without a rule of their own", () {
      final [own, shared] = growthEntries(program({'slot-a': effort}), [push, pull]);

      expect((own.key, own.own), ('slot-a', true));
      expect(own.elsewhere, ['b']);
      expect(own.slots, ['slot-a', 'slot-b']);
      expect((shared.key, shared.own), ('bench', false));
      expect(shared.elsewhere, isEmpty, reason: "Pull's Also in would take Push's own rule away");
      expect(shared.slots, ['slot-b']);
    });

    test('with no rule of their own, one row names the other session', () {
      final [entry] = growthEntries(program(const {}), [push, pull]);

      expect(entry.key, 'bench');
      expect(entry.elsewhere, ['b']);
      expect(entry.slots, ['slot-a', 'slot-b']);
    });
  });

  test('a length starts from the shortest set held', () {
    final plank = Exercise.fromJson({'id': 'plank', 'name': 'Plank', 'category': 'Duration', 'target': 'Core'});
    ExerciseSet held(int seconds) => ExerciseSet(plank, duration: seconds)..isCompleted = true;

    expect(firstLength([held(60), held(45), held(50)]), 45);
    expect(firstLength(const []), isNull);
  });

  group('where a rule starts (heart-api#562, #563)', () {
    final dip = Exercise.fromJson({
      'id': 'dip',
      'name': 'Assisted dip',
      'category': 'Assisted Body Weight',
      'target': 'Chest',
    });
    final bench = Exercise.fromJson({'id': 'bench', 'name': 'Bench', 'category': 'Barbell', 'target': 'Chest'});
    ExerciseSet done(Exercise exercise, double weight) =>
        ExerciseSet(exercise, weight: weight, reps: 8)..isCompleted = true;

    test('assisted work starts from the least help it was done with', () {
      expect(suggestedBase(step, [done(dip, 30), done(dip, 20), done(dip, 25)]), 20);
      expect(suggestedBase(step, [done(bench, 30), done(bench, 40)]), 40);
    });

    test('a rule of another measure starts afresh: none added for reps, the sets for a weight', () {
      const reps = MoreReps(step: 1);
      expect(startingBase(reps, history: const [], planned: const []), 0);
      expect(startingBase(step, history: const [], planned: [ExerciseSet(bench, weight: 50, reps: 5)]), 50);
      expect(startingBase(step, history: [done(bench, 60)], planned: [ExerciseSet(bench, weight: 50, reps: 5)]), 60);
      expect(startingBase(const NoGrowth(), history: [done(bench, 60)], planned: const []), isNull);
    });
  });

  group('misreadBases', () {
    ProgramBase held(String key) =>
        ProgramBase(id: 'b-$key', programId: 'p1', exerciseId: 'bench', value: 60, at: DateTime.utc(2026, 10, 1));
    const reps = MoreReps(step: 1);

    test('a weight moved onto reps needs a first base of reps, under the exercise and each occurrence holding one', () {
      final misread = misreadBases(
        program({'bench': step, 'slot-b': step}),
        program({'bench': reps}),
        bases: {'bench': held('bench'), 'slot-b': held('slot-b')},
        exerciseId: 'bench',
        slots: const ['slot-a', 'slot-b'],
      );
      expect(misread.map((each) => (each.key, each.slot, each.measure)), [
        ('bench', null, BaseMeasure.reps),
        ('slot-b', 'slot-b', BaseMeasure.reps),
      ]);
    });

    test('nothing to start over in the same measure, without a base, or back from as written to a weight', () {
      expect(
        misreadBases(
          program({'bench': step}),
          program({'bench': const RangeThenWeight(step: 5)}),
          bases: {'bench': held('bench')},
          exerciseId: 'bench',
          slots: const [],
        ),
        isEmpty,
      );
      expect(
        misreadBases(
          program({'bench': step}),
          program({'bench': reps}),
          bases: const {},
          exerciseId: 'bench',
          slots: const [],
        ),
        isEmpty,
      );
      expect(
        misreadBases(
          program(const {}),
          program({'bench': step}),
          bases: {'bench': held('bench')},
          exerciseId: 'bench',
          slots: const [],
        ),
        isEmpty,
        reason: 'as written kept the weight it had',
      );
    });
  });
}

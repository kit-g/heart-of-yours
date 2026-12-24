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

    test("a plain set without a target's effort is asked the week's", () {
      expect(effortHold(effort, [set(rir: null)], byWeek: 1), const Unrated(1));
      expect(
        effortHold(effort, [set(rir: null, rpe: 9.5)], byWeek: 1),
        const HarderThanPlanned(number: 1, rpe: 9.5, asked: 9),
      );
    });
  });
}

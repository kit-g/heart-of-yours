import 'package:askbox/askbox.dart';

/// The spike's task (#913's first slice): a handwritten workout, read as data.
/// What an app would own, not the package: the schema, the words, the score.
abstract final class WorkoutTask {
  /// What the model writes: the page as written, one entry per written
  /// group ("3x8 at 60 kg" is one), never expanded. Expanding a group into
  /// its sets is the app's ([expand]): a small model asked to repeat "3x8"
  /// as three sets writes one (the first eval, 0.42).
  static const schema = Schema.object({
    'exercises': Schema.array(
      Schema.object({
        'name': Schema.string(description: 'The exercise name exactly as written, abbreviations kept'),
        'groups': Schema.array(
          Schema.object({
            'sets': Schema.number(
              integer: true,
              minimum: 1,
              maximum: 20,
              description: 'How many sets: 3 in "3x8"; 1 when a line is one set',
            ),
            'reps': Schema.array(
              Schema.number(integer: true, minimum: 0, maximum: 500),
              maxItems: 20,
              description: 'The reps as written: [8] for "3x8", [5, 5, 4] for "5/5/4", [] when none',
            ),
            'weight': Schema.nullable(Schema.number(minimum: 0, maximum: 2000)),
            'unit': Schema.string(anyOf: ['kg', 'lb', 'none'], description: 'none unless kg or lb is written'),
            'seconds': Schema.nullable(Schema.number(integer: true, minimum: 0, maximum: 36000)),
          }),
          description: 'One entry per group of sets as written',
        ),
      }),
    ),
    'unsure': Schema.array(
      Schema.string(),
      description: 'Lines that could not be read with confidence, as written; empty when every line was clear',
    ),
  });

  /// A group's sets' reps: one per number written ("5/5/4"), or one number
  /// for each of `sets` ("3x8"), or none for a held set.
  static List<int?> _repsOf(Map group) {
    final count = (group['sets'] as num?)?.toInt() ?? 1;
    final reps = [for (final each in (group['reps'] as List? ?? const []).whereType<num>()) each.toInt()];
    return switch (reps) {
      [] => List.filled(count, null),
      [final only] => List.filled(count, only),
      _ => reps,
    };
  }

  /// The model's answer as the sets it stands for: each group repeated
  /// `sets` times.
  static Map<String, Object?> expand(Map<String, Object?> answer) {
    return {
      'exercises': [
        for (final each in (answer['exercises'] as List? ?? const []).whereType<Map>())
          {
            'name': each['name'],
            'sets': [
              for (final group in (each['groups'] as List? ?? const []).whereType<Map>())
                for (final reps in _repsOf(group))
                  {'reps': reps, 'weight': group['weight'], 'unit': group['unit'], 'seconds': group['seconds']},
            ],
          },
      ],
    };
  }

  static const instructions = '''
You turn a handwritten workout log into data. Write down only what the page says; never add an exercise, a set or a number that isn't written.

Write each group of sets once, the way it's written; "sets" says how many sets it stands for:
- "3x8" or "3 x 8" after an exercise: sets 3, reps [8].
- "100 x 5" on its own line under an exercise: sets 1, reps [5], weight 100.
- "5/5/4" or "10, 10, 9": sets 3, reps [5, 5, 4]: every number written.
- "22.5 x 10 x 3": sets 3, reps [10], weight 22.5.
- "@ 70" or a number with kg or lb is the weight for that group.
- "3 x 60s": sets 3, seconds 60, reps [].
- A line that is crossed out wasn't done: leave it out.
- Headings, dates and day names aren't exercises.

Use unit "kg" or "lb" only when the page says so, and "none" otherwise.
If a line can't be read with confidence, put it in "unsure" instead of guessing.''';

  /// The prompt for text read off the page by text recognition.
  static String fromText(String text) => 'The page reads, line by line:\n"""\n$text\n"""';

  static const fromImage = 'The page is the image attached.';

  /// How close [answer] is to [expected]: the share of expected facts right
  /// (each exercise's name, and each set's reps, weight, unit and seconds), less
  /// anything made up beside them.
  static CaseScore score(Map<String, Object?> expected, Object? answer) {
    final want = _exercises(expected);
    final got = switch (answer) {
      final Map<String, Object?> map => _exercises(expand(map)),
      _ => const <_Exercise>[],
    };
    var right = 0;
    var total = 0;
    var extra = 0;
    final notes = <String>[];
    final unused = [...got];
    for (final exercise in want) {
      total += 1 + exercise.sets.length * 4;
      final match = unused.where((each) => _same(each.name, exercise.name)).firstOrNull;
      if (match == null) {
        notes.add('missed ${exercise.name}');
        continue;
      }
      unused.remove(match);
      right++;
      for (final (index, set) in exercise.sets.indexed) {
        if (index >= match.sets.length) {
          notes.add('${exercise.name}: set ${index + 1} missing');
          continue;
        }
        final other = match.sets[index];
        for (final field in const ['reps', 'weight', 'unit', 'seconds']) {
          if (_equal(set[field], other[field])) {
            right++;
          } else {
            notes.add('${exercise.name} set ${index + 1} $field: ${other[field]} for ${set[field]}');
          }
        }
      }
      if (match.sets.length > exercise.sets.length) {
        extra += match.sets.length - exercise.sets.length;
        notes.add('${exercise.name}: ${match.sets.length - exercise.sets.length} sets too many');
      }
    }
    for (final each in unused) {
      extra += 1 + each.sets.length;
      notes.add('made up ${each.name}');
    }
    final score = total == 0 ? 0.0 : ((right - extra) / total).clamp(0.0, 1.0);
    return CaseScore(score, exact: right == total && extra == 0, notes: notes);
  }

  /// The exercises, one written on two lines (a heavier set below) read as
  /// one: an app merges them the same way.
  static List<_Exercise> _exercises(Map<String, Object?> json) {
    final merged = <_Exercise>[];
    for (final each in _written(json)) {
      if (merged.lastOrNull case final _Exercise last when _same(last.name, each.name)) {
        last.sets.addAll(each.sets);
      } else {
        merged.add(_Exercise(each.name, [...each.sets]));
      }
    }
    return merged;
  }

  static List<_Exercise> _written(Map<String, Object?> json) {
    return [
      for (final each in (json['exercises'] as List? ?? const []).whereType<Map>())
        _Exercise(each['name']?.toString() ?? '', [
          for (final set in (each['sets'] as List? ?? const []).whereType<Map>()) set.cast<String, Object?>(),
        ]),
    ];
  }

  static String _normal(String name) => name.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');

  static bool _same(String a, String b) => _normal(a) == _normal(b);

  static bool _equal(Object? a, Object? b) {
    // a missing unit reads as none
    if ((a ?? 'none') == 'none' && (b ?? 'none') == 'none') return true;
    if (a is num && b is num) return (a - b).abs() < 0.01;
    return a == b;
  }
}

final class CaseScore {
  final double score;
  final bool exact;
  final List<String> notes;

  const CaseScore(this.score, {required this.exact, required this.notes});
}

final class _Exercise {
  final String name;
  final List<Map<String, Object?>> sets;

  const _Exercise(this.name, this.sets);
}

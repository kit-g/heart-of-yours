import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

/// How a line of sets reads where sets are summarised (#549), with [format]
/// the surface's own way of saying one set:
/// - a pair, left first whichever was logged first: "12 kg x 10 / 9 (L/R)"
///   when both sides moved the same load, "12 kg x 10 / 10 kg x 9 (L/R)"
///   when they didn't;
/// - a side's set alone: "12 kg x 10 (L)";
/// - any other set as [format] says it.
String sideLineText(L l, SideLine line, String Function(ExerciseSet set) format) {
  final letters = (left: l.setSidesLeftLetter, right: l.setSidesRightLetter);
  return switch ((line.left, line.right, line.side)) {
    (final ExerciseSet left, final ExerciseSet right, _) when _sameLoad(left, right) =>
      '${format(left)} / ${right.reps} (${letters.left}/${letters.right})',
    (final ExerciseSet left, final ExerciseSet right, _) =>
      '${format(left)} / ${format(right)} (${letters.left}/${letters.right})',
    (_, _, final SetSides side) =>
      '${format(line.first)} (${switch (side) {
        .left => letters.left,
        .right => letters.right,
        .both => '',
      }})',
    _ => format(line.first),
  };
}

/// Both sides moved the same load for reps, so the weight is said once.
bool _sameLoad(ExerciseSet left, ExerciseSet right) {
  return switch ((left.category, left.weight, right.weight, right.reps)) {
    (
      .barbell || .dumbbell || .machine || .weightedBodyWeight || .assistedBodyWeight,
      final double one,
      final double two,
      int(),
    )
        when one > 0 && one == two =>
      true,
    _ => false,
  };
}

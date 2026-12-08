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
///
/// [after] is what follows one set's own part, a drop set's drops (#614), so
/// they read after the side they were done on.
String sideLineText(
  L l,
  SideLine line,
  String Function(ExerciseSet set) format, {
  String Function(ExerciseSet set)? after,
}) {
  return switch (sideLineParts(l, line, format, after: after)) {
    (:final numbers, mark: final String mark) => '$numbers $mark',
    (:final numbers, mark: null) => numbers,
  };
}

/// [sideLineText] in its two parts: the numbers, and the side mark that says
/// whose they are, "(L/R)" or "(L)", null for a set on both sides. A surface
/// that cuts the numbers short keeps the mark whole.
({String numbers, String? mark}) sideLineParts(
  L l,
  SideLine line,
  String Function(ExerciseSet set) format, {
  String Function(ExerciseSet set)? after,
}) {
  final letters = (left: l.setSidesLeftLetter, right: l.setSidesRightLetter);
  String tail(ExerciseSet set) => after?.call(set) ?? '';
  return switch ((line.left, line.right, line.side)) {
    (final ExerciseSet left, final ExerciseSet right, _) when _sameLoad(left, right) => (
      numbers: '${format(left)}${tail(left)} / ${right.reps}${tail(right)}',
      mark: '(${letters.left}/${letters.right})',
    ),
    (final ExerciseSet left, final ExerciseSet right, _) => (
      numbers: '${format(left)}${tail(left)} / ${format(right)}${tail(right)}',
      mark: '(${letters.left}/${letters.right})',
    ),
    (_, _, .left) => (numbers: '${format(line.first)}${tail(line.first)}', mark: '(${letters.left})'),
    (_, _, .right) => (numbers: '${format(line.first)}${tail(line.first)}', mark: '(${letters.right})'),
    (_, _, .both || null) => (numbers: '${format(line.first)}${tail(line.first)}', mark: null),
  };
}

/// Both sides moved the same load for reps, so the weight is said once. The
/// same load as shown: a weight typed in pounds and one read back from the
/// server in kilograms differ in a far decimal and still read alike.
bool _sameLoad(ExerciseSet left, ExerciseSet right) {
  final lifted = switch (left.category) {
    .barbell || .dumbbell || .machine || .weightedBodyWeight || .assistedBodyWeight => true,
    .repsOnly || .cardio || .duration || .weightedDistance || .weightedDuration => false,
  };
  return switch ((left.weight, right.weight, right.reps)) {
    (final double one, final double two, int()) when lifted && one > 0 => (one - two).abs() < _sameWeight,
    _ => false,
  };
}

/// Under the smallest step any unit shows (0.1 kg, a tenth of a pound): two
/// weights this close read the same.
const _sameWeight = 0.02;

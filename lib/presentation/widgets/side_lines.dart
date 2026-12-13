import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

/// How a line of sets reads where sets are summarised (#549), with [format]
/// the surface's own way of saying one set and [weight] its way of saying a
/// load:
/// - a pair, left first whichever was logged first: "12 kg x 10 / 9 (L/R)"
///   when both sides moved a load that reads the same, "12 kg x 10 / 10 kg x
///   9 (L/R)" when they didn't, or when the left side's drops came between;
/// - a side's set alone: "12 kg x 10 (L)";
/// - any other set as [format] says it.
///
/// [after] is what follows one set's own part, a drop set's drops (#614), so
/// they read after the side they were done on. " / " only ever parts the
/// sides: a surface says one set's parts with " | ".
String sideLineText(
  L l,
  SideLine line,
  String Function(ExerciseSet set) format, {
  required String Function(double weight) weight,
  String Function(ExerciseSet set)? after,
}) {
  return switch (sideLineParts(l, line, format, weight: weight, after: after)) {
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
  required String Function(double weight) weight,
  String Function(ExerciseSet set)? after,
}) {
  final L(setSidesLeftLetter: left, setSidesRightLetter: right) = l;
  String tail(ExerciseSet set) => after?.call(set) ?? '';
  String alone(ExerciseSet set) => '${format(set)}${tail(set)}';
  final pair = l.setSidesPairMark(left, right);
  return switch ((line.left, line.right, line.side)) {
    // the right side's reps straight after the left's drops would read as
    // done at the last drop's weight, so the shorthand waits for no drops
    (final ExerciseSet one, final ExerciseSet two, _) when tail(one).isEmpty && _sameLoad(one, two, weight) => (
      numbers: '${format(one)} / ${two.reps}${tail(two)}',
      mark: pair,
    ),
    (final ExerciseSet one, final ExerciseSet two, _) => (numbers: '${alone(one)} / ${alone(two)}', mark: pair),
    (_, _, .left) => (numbers: alone(line.first), mark: l.setSidesOneMark(left)),
    (_, _, .right) => (numbers: alone(line.first), mark: l.setSidesOneMark(right)),
    (_, _, .both || null) => (numbers: alone(line.first), mark: null),
  };
}

/// Both sides moved the same load for reps, so the weight is said once. The
/// same load as shown, by [weight]: two loads that read alike are one, and
/// two that read apart are two, however close they are stored.
bool _sameLoad(ExerciseSet left, ExerciseSet right, String Function(double weight) weight) {
  final lifted = switch (left.category) {
    .barbell || .dumbbell || .machine || .weightedBodyWeight || .assistedBodyWeight => true,
    .repsOnly || .cardio || .duration || .weightedDistance || .weightedDuration => false,
  };
  return switch ((left.weight, right.weight, right.reps)) {
    (final double one, final double two, int()) when lifted && one > 0 => weight(one) == weight(two),
    _ => false,
  };
}

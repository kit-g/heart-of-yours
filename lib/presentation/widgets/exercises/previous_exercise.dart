import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

class PreviousSet extends StatelessWidget {
  final Exercise exercise;
  final Map<String, dynamic> previousValue;
  final Preferences prefs;

  /// Whether to say the side a one-sided set was done on.
  final bool marksSide;

  const new({
    super.key,
    required this.previousValue,
    required this.exercise,
    required this.prefs,
    this.marksSide = false,
  });

  /// Whether [previousValue] carries the fields this exercise's category
  /// actually displays. Legacy rows miss them (a null weight, a category
  /// mismatch) and would render as a bare dash — the caller uses this to
  /// skip the tappable pill around it, since a dash is nothing to copy.
  ///
  /// A bodyweight move's load is what is *added*, and a set done with none
  /// keeps a null weight: completing one asks for reps alone. Reading that
  /// null as a legacy row left a single-leg bridge done twice with no last
  /// time at all (#488).
  static bool represents(Exercise exercise, Map<String, dynamic> previousValue) {
    return switch ((exercise.category, previousValue)) {
      (
        .barbell || .dumbbell || .machine || .assistedBodyWeight,
        {'reps': int _, 'weight': num _},
      ) =>
        true,
      (.weightedBodyWeight, {'reps': int _}) => true,
      (.repsOnly, {'reps': int _}) => true,
      (.duration, {'duration': num _}) => true,
      (.cardio, {'duration': num _, 'distance': num _}) => true,
      (.weightedDistance, {'weight': num _, 'distance': num _}) => true,
      (.weightedDuration, {'weight': num _, 'duration': num _}) => true,
      _ => false,
    };
  }

  @override
  Widget build(BuildContext context) {
    return switch ((_text(context), _mark(context))) {
      (final String text, final String mark) => Text('$text $mark', style: Theme.of(context).textTheme.bodySmall),
      (final String text, null) => Text(text, style: Theme.of(context).textTheme.bodySmall),
      (null, _) => const Text(_emptyValue),
    };
  }

  /// The side last time's set was done on, "(L)" or "(R)", where [marksSide]
  /// asks for it: a picker row reads a one-sided set alone, and without its
  /// mark one side's number reads as both (#549). A set table's row is a side
  /// already, so it says none.
  String? _mark(BuildContext context) {
    if (!marksSide || !exercise.oneSided) return null;
    final l = L.of(context);
    return switch (SetSides.lenient(previousValue['sides'] as String?)) {
      .left => l.setSidesOneMark(l.setSidesLeftLetter),
      .right => l.setSidesOneMark(l.setSidesRightLetter),
      .both => null,
    };
  }

  /// Last time's set as this exercise says it; null for a row missing what
  /// the category shows.
  String? _text(BuildContext context) {
    final L(:lbs, :kg, :reps, :milesPlural, :km, :metresShort, :yardsShort) = L.of(context);
    final override = Exercises.of(context).unitFor(exercise.id);

    switch (exercise.category) {
      case .barbell:
      case .dumbbell:
      case .machine:
      case .assistedBodyWeight:
      case .weightedBodyWeight:
        final unit = switch (override ?? prefs.weightUnit) {
          .imperial => lbs,
          .metric => kg,
        };
        return switch (previousValue) {
          {'reps': int reps, 'weight': num weight} => '${prefs.weight(weight, unit: override)} $unit x $reps',
          // bodyweight with nothing added: the count is the whole of it
          {'reps': int count} when exercise.category == .weightedBodyWeight => '$count $reps',
          _ => null,
        };

      case .repsOnly:
        return switch (previousValue) {
          {'reps': int value} => '$value $reps',
          _ => null,
        };
      case .duration:
        return switch (previousValue) {
          {'duration': num duration} => Duration(seconds: duration.toInt()).formatted(),
          _ => null,
        };
      case .cardio:
        final unit = switch (override ?? prefs.distanceUnit) {
          .imperial => milesPlural,
          .metric => km,
        };
        return switch (previousValue) {
          {'duration': num duration, 'distance': num distance} =>
            '${prefs.distance(distance, unit: override)} $unit | ${Duration(seconds: duration.toInt()).formatted()}',
          _ => null,
        };
      case .weightedDistance:
        final weightUnit = switch (override ?? prefs.weightUnit) {
          .imperial => lbs,
          .metric => kg,
        };
        final distanceUnit = switch (override ?? prefs.distanceUnit) {
          .imperial => yardsShort,
          .metric => metresShort,
        };
        return switch (previousValue) {
          {'weight': num weight, 'distance': num distance} =>
            '${prefs.weight(weight, unit: override)} $weightUnit | ${prefs.shortDistance(distance, unit: override)} $distanceUnit',
          _ => null,
        };
      case .weightedDuration:
        final unit = switch (override ?? prefs.weightUnit) {
          .imperial => lbs,
          .metric => kg,
        };
        return switch (previousValue) {
          {'weight': num weight, 'duration': num duration} =>
            '${prefs.weight(weight, unit: override)} $unit | ${Duration(seconds: duration.toInt()).formatted()}',
          _ => null,
        };
    }
  }
}

extension on Duration {
  String formatted() {
    final minutes = _pad(inMinutes.remainder(60));
    final seconds = _pad(inSeconds.remainder(60));
    return switch (inHours) {
      > 0 => '${_pad(inHours)}:$minutes:$seconds',
      _ => '$minutes:$seconds',
    };
  }

  static String _pad(int n) => n.toString().padLeft(2, '0');
}

const _emptyValue = '-';

import 'package:heart_models/heart_models.dart';

import 'set_kind.dart';

/// Left and right read as one (#549): on an exercise done one side at a time,
/// a set marked for one side and the set straight after it marked for the
/// other are one pair, in either order. A side's set with no partner, an
/// extra set for a weak side, reads alone with its mark.
///
/// Reading only. Records, counts and volume stay per set, so a pair is two
/// sets everywhere one is counted; this decides only what one line says.
extension SidePairs on Iterable<ExerciseSet> {
  /// The sets as lines, in order: a pair of sides is one line, every other
  /// set one of its own.
  List<SideLine> get sideLines {
    return fold(<SideLine>[], (lines, set) {
      return switch ((lines.lastOrNull, markedSide(set))) {
        (SideLine(_single: final single?, other: null), final SetSides side)
            when markedSide(single) == side.opposite && SetKind.of(single.setType) == SetKind.of(set.setType) =>
          [...lines.take(lines.length - 1), SideLine(single, set)],
        _ => [...lines, SideLine(set)],
      };
    });
  }

  /// The line [set] reads in.
  SideLine lineOf(ExerciseSet set) {
    return sideLines.firstWhere((line) => line._contains(set), orElse: () => SideLine(set));
  }
}

/// One line of an exercise's sets: a set, or a left set and a right one.
final class SideLine {
  final ExerciseSet first;
  final ExerciseSet? other;

  const new(this.first, [this.other]);

  /// The set when this line is one set, null for a pair.
  ExerciseSet? get _single => switch (other) {
    null => first,
    ExerciseSet() => null,
  };

  /// A pair's left set, whichever was logged first.
  ExerciseSet? get left => _side(.left);

  /// A pair's right set, whichever was logged first.
  ExerciseSet? get right => _side(.right);

  /// The side a single set's mark says; null for a pair or a set on both.
  SetSides? get side => switch (other) {
    null => markedSide(first),
    ExerciseSet() => null,
  };

  bool _contains(ExerciseSet set) => identical(first, set) || identical(other, set);

  ExerciseSet? _side(SetSides side) {
    return [first, ?other].where((set) => markedSide(set) == side).firstOrNull;
  }
}

/// The one side [set] did on an exercise done one side at a time; null for
/// both, or for an exercise done on both at once. A stored side reads whatever
/// the feature's switch (`docs/opt-in.md`, the stated exception).
SetSides? markedSide(ExerciseSet set) {
  if (!set.exercise.oneSided) return null;
  return switch (set.sides) {
    .both => null,
    .left || .right => set.sides,
  };
}

extension on SetSides {
  SetSides get opposite {
    return switch (this) {
      .left => .right,
      .right => .left,
      .both => .both,
    };
  }
}

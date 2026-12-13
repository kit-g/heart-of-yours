import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

/// Left and right read as one (#549): a side's set and the other side's set
/// straight after it are one line, in either order.
void main() {
  final curl = Exercise(name: 'Curl', category: .dumbbell, target: .arms).copyWith(oneSided: true);

  ExerciseSet set(SetSides sides, {Exercise? of, SetType type = .normal}) {
    return ExerciseSet(of ?? curl, setType: type)..sides = sides;
  }

  test('a left set and the right one after it are one line, left first either way', () {
    final left = set(.left);
    final right = set(.right);

    for (final sets in [
      [left, right],
      [right, left],
    ]) {
      final [line] = sets.sideLines;
      expect((line.left, line.right), isNot((null, null)));
      expect(line.other, isNotNull);
      expect(line.left, same(left));
      expect(line.right, same(right));
      expect(line.side, isNull);
    }
  });

  test("a side's extra set reads alone with its side", () {
    final lines = [set(.left), set(.right), set(.left)].sideLines;

    expect(lines, hasLength(2));
    expect(lines.last.other, isNull);
    expect(lines.last.side, SetSides.left);
  });

  test('two sets of one side are two lines', () {
    expect([set(.left), set(.left)].sideLines.map((line) => line.other), everyElement(isNull));
  });

  test('sets on both sides, and sides of different kinds, never pair', () {
    expect([set(.both), set(.left)].sideLines, hasLength(2));
    expect([set(.left, type: .warmup), set(.right)].sideLines, hasLength(2));
    // a set taken to failure is still a working set, so it pairs with one
    expect([set(.left), set(.right, type: .failure)].sideLines, hasLength(1));
  });

  test('on an exercise done on both sides at once a stored side is no side', () {
    final press = Exercise(name: 'Press', category: .dumbbell, target: .chest);
    final lines = [set(.left, of: press), set(.right, of: press)].sideLines;

    expect(lines, hasLength(2));
    expect(lines.first.side, isNull);
  });

  test('lineOf finds the line a set reads in', () {
    final left = set(.left);
    final right = set(.right);
    final extra = set(.both);
    final sets = [extra, right, left];

    expect(sets.lineOf(left).right, same(right));
    expect(sets.lineOf(extra).first, same(extra));
    expect(sets.lineOf(extra).other, isNull);
  });
}

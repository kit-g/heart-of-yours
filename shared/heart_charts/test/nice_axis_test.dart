import 'dart:math';

// ignore: implementation_imports
import 'package:fl_chart/src/chart/base/axis_chart/axis_chart_helper.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_charts/src/nice_axis.dart';

typedef Axis = ({double min, double max, double interval});

void main() {
  // The gridlines HistoryChart draws and labels, by the chart library's own
  // walk: whole steps counted from zero, the two bounds left out. Not steps
  // counted from the axis minimum, which a flat band does not put on one.
  List<double> interiorTicks(Axis a) {
    return AxisChartHelper()
        .iterateThroughAxis(
          min: a.min,
          minIncluded: false,
          max: a.max,
          maxIncluded: false,
          baseLine: 0,
          interval: a.interval,
        )
        .toList();
  }

  // A value lies on the tick grid if it's an integer number of steps away from 0.
  bool onGrid(double value, double interval) {
    final ratio = value / interval;
    return (ratio - ratio.round()).abs() < 1e-6;
  }

  // Invariants that must hold for every axis regardless of input.
  void expectWellFormed(Axis a, double dataMin, double dataMax) {
    expect(a.interval, greaterThan(0));
    expect(a.interval.isFinite, isTrue);
    expect(a.min, lessThanOrEqualTo(dataMin), reason: 'axis must contain the data');
    expect(a.max, greaterThanOrEqualTo(dataMax), reason: 'axis must contain the data');
    expect(a.min, lessThan(a.max));
    expect(onGrid(a.min, a.interval), isTrue, reason: 'min must sit on the tick grid');
    expect(onGrid(a.max, a.interval), isTrue, reason: 'max must sit on the tick grid');
    expect(
      a.max - dataMax,
      greaterThanOrEqualTo(a.interval / 2 - 1e-9),
      reason: 'top headroom so the peak is not clipped',
    );
    expect(dataMin - a.min, greaterThanOrEqualTo(a.interval / 2 - 1e-9), reason: 'bottom headroom');
    final steps = (a.max - a.min) / a.interval;
    expect(steps - steps.round(), closeTo(0, 1e-6), reason: 'span must be a whole number of steps');
    expect(steps, inInclusiveRange(2, 12), reason: 'a sane number of gridlines');
  }

  group('niceYAxis — invariants across a wide range of inputs', () {
    const cases = <(double, double)>[
      (10, 12),
      (5, 12),
      (0, 100),
      (60, 105),
      (270, 330),
      (100, 100), // flat
      (-5, 5), // straddles zero
      (-100, -10), // fully negative
      (100, 101), // very tight
      (0.1, 0.9), // sub-unit
      (1, 1000000), // huge
      (999, 1001), // large magnitude, small range
    ];

    for (final (lo, hi) in cases) {
      test('($lo, $hi) yields a well-formed axis', () {
        expectWellFormed(niceYAxis(lo, hi), lo, hi);
      });
    }

    test('every interior gridline lands exactly on the grid (no off-tick labels)', () {
      for (final (lo, hi) in cases) {
        final a = niceYAxis(lo, hi);
        for (final tick in interiorTicks(a)) {
          expect(onGrid(tick, a.interval), isTrue, reason: 'tick $tick off grid for ($lo,$hi)');
        }
      }
    });
  });

  group('niceYAxis — generic 1/2/5 steps', () {
    test('a small range snaps to nice bounds and a nice interval', () {
      final a = niceYAxis(10, 12);
      expect(a.interval, 0.5);
      expect(a.min, 9.5);
      expect(a.max, 12.5);
    });

    test('an integer (reps-like) range', () {
      final a = niceYAxis(5, 12);
      expect(a.interval, 2);
      expect(a.min, 4); // 5 is not on the grid -> tight floor, no extra headroom
      expect(a.max, 14); // 12 is on the grid -> a step of headroom added
    });

    test('interval is always a 1/2/5 multiple of a power of ten', () {
      for (final range in [3.0, 7.0, 15.0, 42.0, 88.0, 240.0, 4200.0]) {
        final interval = niceYAxis(0, range).interval;
        // strip the power of ten, leaving a mantissa that must be 1, 2 or 5
        var mantissa = interval;
        while (mantissa >= 10) {
          mantissa /= 10;
        }
        while (mantissa < 1) {
          mantissa *= 10;
        }
        expect([1.0, 2.0, 5.0], contains(double.parse(mantissa.toStringAsFixed(6))));
      }
    });
  });

  group('niceYAxis — headroom', () {
    test('adds a step of headroom when a point sits exactly on a bound', () {
      // 10 and 20 are both multiples of the chosen step -> both bounds move out
      final a = niceYAxis(10, 20);
      expect(a.min, lessThan(10));
      expect(a.max, greaterThan(20));
    });

    test('does not pad when the data is already off the grid', () {
      final a = niceYAxis(5, 11); // neither bound is a step multiple
      expect(a.min, lessThanOrEqualTo(5));
      expect(a.max, greaterThanOrEqualTo(11));
      expect(a.max - 11, lessThan(a.interval)); // ceil only, no extra step
    });
  });

  group('niceYAxis — degenerate series', () {
    test('a flat series bands around the value without throwing', () {
      final a = niceYAxis(100, 100);
      expectWellFormed(a, 100, 100);
      expect(a.min, lessThan(100));
      expect(a.max, greaterThan(100));
    });

    test('an empty (0, 0) series is safe', () {
      final a = niceYAxis(0, 0);
      expect(a.interval, greaterThan(0));
      expect(a.min, lessThan(a.max));
    });

    test('an inverted range (max < min) is treated as degenerate', () {
      final a = niceYAxis(50, 10);
      expect(a.interval, greaterThan(0));
      expect(a.min, lessThan(a.max));
    });
  });

  group('niceYAxis — targetTicks', () {
    test('fewer target ticks -> coarser interval', () {
      final coarse = niceYAxis(0, 100, targetTicks: 3).interval;
      final fine = niceYAxis(0, 100, targetTicks: 8).interval;
      expect(coarse, greaterThan(fine));
    });
  });

  group('niceYAxis — duration step candidates', () {
    const steps = <double>[15, 30, 60, 120, 300, 600, 900, 1800, 3600];

    test('interval snaps to one of the candidates', () {
      final a = niceYAxis(270, 330, stepCandidates: steps); // 04:30..05:30
      expect(steps, contains(a.interval));
      expectWellFormed(a, 270, 330);
    });

    test('interior ticks are unique and strictly increasing (no duplicate 04:30)', () {
      final a = niceYAxis(270, 330, stepCandidates: steps);
      final ticks = interiorTicks(a);
      expect(ticks, isNotEmpty);
      expect(ticks.toSet().length, ticks.length);
      for (var i = 1; i < ticks.length; i++) {
        expect(ticks[i], greaterThan(ticks[i - 1]));
      }
    });

    test('coarsens the step as the range widens', () {
      final narrow = niceYAxis(270, 330, stepCandidates: steps).interval;
      final wide = niceYAxis(60, 3600, stepCandidates: steps).interval;
      expect(wide, greaterThan(narrow));
      expect(steps, contains(wide));
    });

    test('picks the smallest candidate that fits the tick budget', () {
      // range 60s over ~4 intervals: 15s fits (4 ticks), so 15 is chosen over 30
      final a = niceYAxis(270, 330, stepCandidates: steps);
      expect(a.interval, 15);
    });

    test('clamps to the coarsest candidate for an enormous range', () {
      final a = niceYAxis(0, 100000, stepCandidates: steps);
      expect(a.interval, steps.last);
    });

    test('ignores an empty candidate list and falls back to generic', () {
      final a = niceYAxis(270, 330, stepCandidates: const []);
      expectWellFormed(a, 270, 330);
    });
  });

  group('a count axis', () {
    // What the profile's "Workouts per week" chart asks for: whole steps, and
    // few enough labels to read. It used to pin `interval: 1` and render every
    // even integer, which is fine at 7 a week and an unreadable column of
    // overlapping digits at 175 (heart-of-yours#113).
    const counts = <double>[1, 2, 5, 10, 20, 25, 50, 100, 200, 500, 1000];

    /// Labels the axis would draw above zero — the number that has to stay
    /// small however busy the weeks get.
    int ticks(double max, double interval) => (max / interval).round();

    test('a quiet week keeps the step it always had', () {
      final a = niceYAxis(0, 7, stepCandidates: counts);

      expect(a.interval, 2);
      expect(a.max, greaterThanOrEqualTo(7));
      expect(ticks(a.max, a.interval), lessThanOrEqualTo(6));
    });

    test('a single workout does not get a fractional axis', () {
      final a = niceYAxis(0, 1, stepCandidates: counts);

      // without candidates the generic nice number lands on 0.2 — half a
      // workout is not a gridline anyone wants
      expect(a.interval, 1);
      expect(a.interval % 1, 0);
    });

    test('a busy week coarsens the step instead of adding labels', () {
      final a = niceYAxis(0, 175, stepCandidates: counts);

      expect(a.interval, 50);
      expect(a.max, greaterThanOrEqualTo(175));
      // the whole point: not 88 of them
      expect(ticks(a.max, a.interval), lessThanOrEqualTo(6));
    });

    test('every plausible week stays under a handful of labels', () {
      for (final max in [1, 3, 7, 12, 21, 40, 99, 175, 400, 1200]) {
        final a = niceYAxis(0, max.toDouble(), stepCandidates: counts);

        expect(a.interval % 1, 0, reason: 'fractional step at $max');
        expect(a.max, greaterThanOrEqualTo(max.toDouble()), reason: 'clipped at $max');
        expect(ticks(a.max, a.interval), lessThanOrEqualTo(7), reason: 'too many labels at $max');
      }
    });
  });

  // #824: 160 lb kept as two kilogram values a rounding apart (72.5747792 and
  // 72.575) comes back as 160.0000… and 160.0005. Labels to one decimal call
  // both 160, and the axis used to scale itself to the half-thousandth
  // between them: a cliff, under six gridlines that all read 160.0.
  group('niceYAxis — a range below what the labels show', () {
    const pounds = 2.20462262185;
    final a = 72.5747792 * pounds;
    final b = 72.575 * pounds;

    String label(double value) => value.toStringAsFixed(1);

    test('without a precision the axis scales to the rounding (the bug)', () {
      final axis = niceYAxis(a, b);
      expect(interiorTicks(axis).map(label).toSet(), hasLength(1));
      expect(interiorTicks(axis).length, greaterThan(1));
    });

    test('values the labels cannot tell apart are drawn as one value', () {
      final axis = niceYAxis(a, b, precision: .1);
      // the band a flat series gets: both sit in its middle, a hair apart
      expect(axis.max - axis.min, greaterThan(1));
      expect((b - a) / (axis.max - axis.min), lessThan(.001));
      expect((a + b) / 2, closeTo((axis.min + axis.max) / 2, 1e-9));
    });

    test('no two gridlines read the same, however tight the range', () {
      for (final (lo, hi) in [(a, b), (160.0, 160.04), (160.0, 160.1), (160.0, 160.2), (159.95, 160.3), (0.0, 0.15)]) {
        final axis = niceYAxis(lo, hi, precision: .1);
        final labels = interiorTicks(axis).map(label).toList();
        expect(labels.toSet(), hasLength(labels.length), reason: '($lo, $hi) labels $labels');
        expect(axis.min, lessThanOrEqualTo(lo));
        expect(axis.max, greaterThanOrEqualTo(hi));
      }
    });

    test('whole-number labels never get a fractional step', () {
      // a range the precision can show, whose natural step would be a fraction
      expect(niceYAxis(10, 11.5, precision: 1).interval, 1);
      expect(niceYAxis(10, 10.4, precision: 1).interval, greaterThanOrEqualTo(1));
    });

    test('a change of exactly one label step is a change, not a flat line', () {
      expect(niceYAxis(10, 11, precision: 1), (min: 9.0, max: 12.0, interval: 1.0));
      for (final (lo, hi) in [(5.0, 5.1), (160.0, 160.1), (2.5, 2.6), (20.0, 20.1)]) {
        final axis = niceYAxis(lo, hi, precision: .1);
        expect(axis.max - axis.min, lessThan(1), reason: '($lo, $hi) drew flat: $axis');
      }
    });

    test('a range a double barely holds is flat even with no precision given', () {
      final axis = niceYAxis(160, 160 + 3e-14);
      expect(axis.interval, greaterThanOrEqualTo(1));
    });

    test('a precision changes nothing for a range it can show', () {
      expect(niceYAxis(10, 12, precision: .1), niceYAxis(10, 12));
      expect(niceYAxis(60, 105, precision: .1), niceYAxis(60, 105));
    });
  });

  // The examples above are the cases someone thought of. These are the two
  // promises themselves, held over thousands of ranges nobody picked: at
  // every size, with the range a hair either side of what the labels show.
  group('niceYAxis — the promises, over ranges nobody picked', () {
    final random = Random(824);

    String tenths(double value) => value.toStringAsFixed(1);
    String whole(double value) => value.round().toString();

    // sizes from a fraction of a unit to a year's volume, and ranges from a
    // rounding error up to several times the size
    Iterable<(double, double)> ranges(double precision) sync* {
      for (var i = 0; i < 4000; i++) {
        final lo = pow(10, random.nextDouble() * 7 - 1).toDouble() * (random.nextInt(8) == 0 ? -1 : 1);
        final range = switch (random.nextInt(4)) {
          // around the precision itself, where flat turns into a slope
          0 => precision * (.5 + random.nextDouble()),
          // a few label steps
          1 => precision * (1 + random.nextInt(30)),
          // what a unit conversion leaves behind
          2 => lo.abs() * pow(10, -3 - random.nextDouble() * 9).toDouble(),
          _ => pow(10, random.nextDouble() * 8 - 4).toDouble(),
        };
        yield (lo, lo + range);
      }
    }

    for (final (precision, label) in [(.1, tenths), (1.0, whole)]) {
      test('no two gridlines read the same at precision $precision', () {
        for (final (lo, hi) in ranges(precision)) {
          final axis = niceYAxis(lo, hi, precision: precision);
          final labels = interiorTicks(axis).map(label).toList();
          expect(labels, isNotEmpty, reason: '($lo, $hi) $axis');
          expect(labels.toSet(), hasLength(labels.length), reason: '($lo, $hi) $axis reads $labels');
          expect(axis.interval, greaterThanOrEqualTo(precision * (1 - 1e-9)), reason: '($lo, $hi) $axis');
          expect(axis.min, lessThanOrEqualTo(lo), reason: '($lo, $hi) $axis');
          expect(axis.max, greaterThanOrEqualTo(hi), reason: '($lo, $hi) $axis');
          expect((axis.max - axis.min) / axis.interval, lessThanOrEqualTo(12), reason: '($lo, $hi) $axis');
        }
      });

      test('at precision $precision a range the labels cannot show is flat, and one they can is not', () {
        for (final (lo, hi) in ranges(precision)) {
          final axis = niceYAxis(lo, hi, precision: precision);
          // how much of the chart's height the line's rise takes
          final rise = (hi - lo) / (axis.max - axis.min);
          switch (hi - lo) {
            case final range when range < precision * .999:
              // the #824 cliff was a rise of most of the chart
              expect(rise, lessThan(.5), reason: '($lo, $hi) $axis');
              expect((lo + hi) / 2, closeTo((axis.min + axis.max) / 2, axis.interval * 1e-6), reason: '($lo, $hi)');
            case final range when range > precision * 1.001:
              expect(rise, greaterThan(.15), reason: '($lo, $hi) drew flat: $axis');
          }
        }
      });
    }

    test('step candidates and a precision together still never repeat a label', () {
      const steps = <double>[15, 30, 60, 120, 300, 600, 900, 1800, 3600];
      for (final (lo, hi) in ranges(1)) {
        if (lo < 0) continue;
        final axis = niceYAxis(lo, hi, stepCandidates: steps, precision: 1);
        final labels = interiorTicks(axis).map(whole).toList();
        expect(labels.toSet(), hasLength(labels.length), reason: '($lo, $hi) $axis reads $labels');
        expect(axis.min, lessThanOrEqualTo(lo));
        expect(axis.max, greaterThanOrEqualTo(hi));
      }
    });
  });

  // #841: labels that shorten a number to a few figures (25.3K) show less as
  // the number grows, so the precision has to grow with it.
  group('labelPrecision', () {
    String figures(double value) => double.parse(value.toStringAsPrecision(3)).toString();

    test('is the fixed precision where no figures are named', () {
      expect(labelPrecision(.1, largest: 25300), .1);
      expect(labelPrecision(0, largest: 25300), 0);
    });

    test('is what the figures leave at that size, and never finer than the fixed one', () {
      expect(labelPrecision(0, significantDigits: 3, largest: 25300), 100);
      expect(labelPrecision(0, significantDigits: 3, largest: 9999), 10);
      expect(labelPrecision(0, significantDigits: 3, largest: 10000), 100);
      expect(labelPrecision(0, significantDigits: 3, largest: 1000), 10, reason: 'a thousand is four figures long');
      expect(labelPrecision(0, significantDigits: 3, largest: 999), 1);
      expect(labelPrecision(0, significantDigits: 3, largest: 12.5), closeTo(.1, 1e-12));
      expect(labelPrecision(1, significantDigits: 3, largest: 12.5), 1);
    });

    test('nothing to measure against leaves the fixed precision', () {
      expect(labelPrecision(.1, significantDigits: 3, largest: 0), .1);
      expect(labelPrecision(.1, significantDigits: 3, largest: double.infinity), .1);
    });

    test('an exact power of ten is as long as it is written', () {
      // log10 of some of these comes back a hair under the whole number
      for (var power = -6; power <= 15; power++) {
        final exact = double.parse('1e$power');
        expect(
          labelPrecision(0, significantDigits: 3, largest: exact),
          closeTo(exact / 100, exact * 1e-12),
          reason: '1e$power',
        );
        expect(
          labelPrecision(0, significantDigits: 3, largest: exact * (1 - 1e-12)),
          closeTo(exact / 1000, exact * 1e-12),
          reason: 'just under 1e$power',
        );
      }
    });

    test('an axis that starts on an exact power of ten never repeats a label', () {
      for (var power = 0; power <= 9; power++) {
        final lo = double.parse('1e$power');
        for (final range in [lo * .001, lo * .004, lo * .02, lo * .3]) {
          final axis = niceYAxis(lo, lo + range, significantDigits: 3);
          final labels = interiorTicks(axis).map(figures).toList();
          expect(labels.toSet(), hasLength(labels.length), reason: '($lo, ${lo + range}) $axis reads $labels');
        }
      }
    });

    test('an axis built on it never repeats a three-figure label, at any size', () {
      final random = Random(841);
      for (var i = 0; i < 4000; i++) {
        final lo = pow(10, random.nextDouble() * 8 - 1).toDouble();
        final range = switch (random.nextInt(3)) {
          0 => lo * pow(10, -random.nextDouble() * 9).toDouble(),
          1 => lo * random.nextDouble() * .05,
          _ => pow(10, random.nextDouble() * 8 - 2).toDouble(),
        };
        final hi = lo + range;
        final axis = niceYAxis(lo, hi, significantDigits: 3);
        final labels = interiorTicks(axis).map(figures).toList();
        expect(labels, isNotEmpty, reason: '($lo, $hi) $axis');
        expect(labels.toSet(), hasLength(labels.length), reason: '($lo, $hi) $axis reads $labels');
        expect(axis.min, lessThanOrEqualTo(lo));
        expect(axis.max, greaterThanOrEqualTo(hi));
        // two ends the labels write apart are a slope, whichever side of a
        // power of ten each is on; two they write as one are the flat band
        final rise = (hi - lo) / (axis.max - axis.min);
        switch (figures(lo) == figures(hi)) {
          case false when hi - lo > labelPrecision(0, significantDigits: 3, largest: lo) * 1.001:
            expect(sameOnLabels(lo, hi, significantDigits: 3), isFalse, reason: '($lo, $hi)');
            expect(rise, greaterThan(.04), reason: '($lo, $hi) drew flat: $axis');
          case true:
            expect(sameOnLabels(lo, hi, significantDigits: 3), isTrue, reason: '($lo, $hi)');
            expect(rise, lessThan(.5), reason: '($lo, $hi) $axis');
          case false:
          // written apart by a rounding alone, 25,349 and 25,351: flat, as
          // with a fixed precision
        }
      }
    });
  });

  // The coarse precision above a power of ten is for the step. Whether the
  // range is one value is asked of each end as it is written.
  group('sameOnLabels', () {
    test('a range that crosses a power of ten is not held to the coarser side', () {
      // 9.92K and 10K: the top of it shows hundreds, and they are 90 apart
      expect(sameOnLabels(9920, 10010, significantDigits: 3), isFalse);
      final axis = niceYAxis(9920, 10010, significantDigits: 3);
      expect(axis.interval, 100, reason: 'the step is still what the top of the range shows');
      expect(90 / (axis.max - axis.min), greaterThan(.25), reason: 'a rise, not the flat band: $axis');
      expect(interiorTicks(axis), [9900, 10000]);
    });

    test('two values written as one are one, on either side of the power or across it', () {
      expect(sameOnLabels(25300, 25304, significantDigits: 3), isTrue);
      expect(sameOnLabels(9996, 10049, significantDigits: 3), isTrue, reason: 'both 10K');
      expect(sameOnLabels(9996, 10004, significantDigits: 3), isTrue);
      expect(sameOnLabels(9994, 10049, significantDigits: 3), isFalse, reason: '9.99K and 10K');
      expect(sameOnLabels(25300, 25400, significantDigits: 3), isFalse);
      expect(sameOnLabels(10010, 9920, significantDigits: 3), isFalse, reason: 'either way round');
    });

    test('with a fixed precision it is the old rule: strictly closer than the labels show', () {
      expect(sameOnLabels(160, 160.0005, precision: .1), isTrue);
      expect(sameOnLabels(160, 160.1, precision: .1), isFalse);
      expect(sameOnLabels(10, 11, precision: 1), isFalse);
      expect(sameOnLabels(10, 10.9, precision: 1), isTrue);
      expect(sameOnLabels(10, 10.9), isFalse, reason: 'no precision named, no rounding assumed');
      expect(sameOnLabels(160, 160 + 3e-14), isTrue, reason: 'what a double barely holds');
      expect(sameOnLabels(7, 7), isTrue);
      expect(sameOnLabels(0, 0, significantDigits: 3), isTrue);
      expect(sameOnLabels(0, 3, significantDigits: 3), isFalse);
    });
  });

  group('axisNumber', () {
    test('writes a tenth, and a whole number whole', () {
      expect(axisNumber(160), '160');
      expect(axisNumber(160.04), '160');
      expect(axisNumber(160.0004), '160');
      expect(axisNumber(159.96), '160');
      expect(axisNumber(160.05), '160.1');
      expect(axisNumber(72.5), '72.5');
      expect(axisNumber(0), '0');
      expect(axisNumber(-2.5), '-2.5');
      expect(axisNumber(-0.04), '0');
    });

    test('rounds as toStringAsFixed(1) does, so a header written that way agrees', () {
      // a hair under the half as doubles: a tenth down, not up
      expect(axisNumber(0.35), '0.3');
      expect(axisNumber(72.45), 72.45.toStringAsFixed(1));
      expect(axisNumber(1.05), 1.05.toStringAsFixed(1));
      final random = Random(841);
      for (var i = 0; i < 5000; i++) {
        // readings a conversion leaves on or beside a half tenth
        final value = (random.nextInt(4000) + 5) / 100 * (random.nextBool() ? 1 : 2.20462262185);
        final fixed = value.toStringAsFixed(1);
        expect(
          axisNumber(value),
          fixed.endsWith('.0') ? fixed.substring(0, fixed.length - 2) : fixed,
          reason: '$value',
        );
      }
    });

    test('never ends in a zero decimal', () {
      final random = Random(841);
      for (var i = 0; i < 5000; i++) {
        final value = (random.nextDouble() - .2) * pow(10, random.nextInt(6));
        expect(axisNumber(value), isNot(endsWith('.0')), reason: '$value');
        expect(double.parse(axisNumber(value)), closeTo(value, .0500001), reason: '$value');
      }
    });
  });
}

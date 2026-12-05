// The charts that are not an exercise's (#841): the training charts and the
// health ones. Each has a formatter of its own, some of which shorten a
// number to a few figures, so what its labels can show changes with the
// numbers. The chart is told how, and this holds each formatter to it: an
// axis built as HistoryChart builds it, labelled by the formatter, never
// reads the same on two gridlines, and a range the labels cannot show is not
// drawn as a slope.
import 'dart:math';

// ignore: implementation_imports
import 'package:fl_chart/src/chart/base/axis_chart/axis_chart_helper.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/widgets/chart_dimension.dart';
import 'package:heart/presentation/widgets/health/metric.dart';
import 'package:heart_charts/heart_charts.dart';
import 'package:heart_health/heart_health.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_state/heart_state.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:material_ui/material_ui.dart';

import 'support/health_fakes.dart';

typedef _Axis = ({double min, double max, double interval});

void main() {
  /// The axis as [HistoryChart] builds it from what a chart is given.
  _Axis axisOf(double lo, double hi, {List<double>? steps, double precision = 0, int? figures}) {
    return niceYAxis(lo, hi, stepCandidates: steps, precision: precision, significantDigits: figures);
  }

  /// The gridlines the chart draws and labels, by the chart library's own
  /// walk: whole steps counted from zero, the two bounds left out.
  List<double> gridlines(_Axis axis) {
    return AxisChartHelper()
        .iterateThroughAxis(
          min: axis.min,
          minIncluded: false,
          max: axis.max,
          maxIncluded: false,
          baseLine: 0,
          interval: axis.interval,
        )
        .toList();
  }

  /// Ranges nobody picked: every size a reading comes in, a hair either side
  /// of what the labels show, and what a unit conversion leaves behind.
  Iterable<(double, double)> ranges(Random random, {required double upTo}) sync* {
    for (var i = 0; i < 1500; i++) {
      final lo = pow(10, random.nextDouble() * (log(upTo) / ln10 + 1) - 1).toDouble();
      final range = switch (random.nextInt(4)) {
        0 => .05 + random.nextDouble() * 3,
        1 => lo * pow(10, -3 - random.nextDouble() * 9).toDouble(),
        2 => lo * (.001 + random.nextDouble() * .05),
        _ => pow(10, random.nextDouble() * (log(upTo) / ln10 + 2) - 2).toDouble(),
      };
      yield (lo, lo + range);
    }
  }

  void expectNoRepeat(_Axis axis, String Function(double) label, (double, double) range) {
    final labels = gridlines(axis).map(label).toList();
    expect(labels, isNotEmpty, reason: '$range $axis');
    expect(labels.toSet(), hasLength(labels.length), reason: '$range $axis reads $labels');
    expect(axis.min, lessThanOrEqualTo(range.$1));
    expect(axis.max, greaterThanOrEqualTo(range.$2));
  }

  Future<BuildContext> contextIn(WidgetTester tester, Locale locale) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: localizationsDelegates,
        supportedLocales: L.supportedLocales,
        home: const SizedBox.shrink(),
      ),
    );
    return tester.element(find.byType(SizedBox));
  }

  group('a training chart labels what it tells the chart it shows', () {
    for (final locale in L.supportedLocales) {
      for (final metric in TrainingMetric.values) {
        testWidgets('${metric.name}, $locale: no gridline label repeats', (tester) async {
          final context = await contextIn(tester, locale);
          final write = metric.leftLabel(context, null);
          final random = Random(841);
          for (final range in ranges(random, upTo: 1e6)) {
            final axis = axisOf(
              range.$1,
              range.$2,
              steps: metric.yStepCandidates,
              precision: metric.yPrecision,
              figures: metric.ySignificantDigits,
            );
            expectNoRepeat(axis, (y) => (write(y) as Text).data!, range);
          }
        });
      }
    }

    testWidgets('a week a hair heavier than the last is flat, not a cliff', (tester) async {
      final context = await contextIn(tester, const Locale('en'));
      final write = TrainingMetric.volume.leftLabel(context, null);
      // 25,300 and 25,304: both 25.3K
      final axis = axisOf(25300, 25304, figures: TrainingMetric.volume.ySignificantDigits);
      expect(4 / (axis.max - axis.min), lessThan(.01));
      expectNoRepeat(axis, (y) => (write(y) as Text).data!, (25300, 25304));
      // without the figures, the bug: six gridlines that all read 25.3K
      final bare = axisOf(25300, 25304);
      expect(gridlines(bare).map((y) => (write(y) as Text).data).toSet(), hasLength(1));
      expect(gridlines(bare), hasLength(greaterThan(1)));
    });

    testWidgets('a week that crosses ten thousand is a rise: 9.92K to 10K', (tester) async {
      final context = await contextIn(tester, const Locale('en'));
      final write = TrainingMetric.volume.leftLabel(context, null);
      expect((write(9920) as Text).data, isNot((write(10010) as Text).data));
      final axis = axisOf(9920, 10010, figures: TrainingMetric.volume.ySignificantDigits);
      expect(90 / (axis.max - axis.min), greaterThan(.25), reason: 'drew flat: $axis');
      expectNoRepeat(axis, (y) => (write(y) as Text).data!, (9920, 10010));
    });

    testWidgets('sets are whole on the axis: twelve to thirteen gets no line at 12.2', (tester) async {
      final context = await contextIn(tester, const Locale('en'));
      final write = TrainingMetric.sets.leftLabel(context, null);
      for (final (lo, hi) in [(12.0, 13.0), (3.0, 5.0), (0.0, 2.0), (40.0, 41.0)]) {
        final axis = axisOf(
          lo,
          hi,
          precision: TrainingMetric.sets.yPrecision,
          figures: TrainingMetric.sets.ySignificantDigits,
        );
        expect(axis.interval, greaterThanOrEqualTo(1), reason: '($lo, $hi) $axis');
        for (final y in gridlines(axis)) {
          expect(y, y.roundToDouble(), reason: '($lo, $hi) $axis');
        }
        expectNoRepeat(axis, (y) => (write(y) as Text).data!, (lo, hi));
      }
    });
  });

  group('a health chart labels what it tells the chart it shows', () {
    late Preferences settings;
    setUp(() async => settings = await freshPreferences());

    for (final locale in L.supportedLocales) {
      for (final metric in HealthMetric.values) {
        testWidgets('${metric.name}, $locale: no gridline label repeats', (tester) async {
          final context = await contextIn(tester, locale);
          final write = metric.leftLabel(null, settings, L.of(context));
          final random = Random(841);
          // steps run to tens of thousands; nothing else on the list passes a few thousand
          for (final range in ranges(random, upTo: 1e5)) {
            final axis = axisOf(
              range.$1,
              range.$2,
              steps: metric.yStepCandidates,
              precision: metric.yPrecision,
              figures: metric.ySignificantDigits,
            );
            expectNoRepeat(axis, (y) => (write(y) as Text).data!, range);
          }
        });
      }
    }

    testWidgets('steps are shortened in the app\'s language, not the device\'s', (tester) async {
      final write = HealthMetric.steps.leftLabel(null, settings, L.of(await contextIn(tester, const Locale('ru'))));
      expect((write(12300) as Text).data, NumberFormat.compact(locale: 'ru').format(12300));
      expect((write(12300) as Text).data, isNot(NumberFormat.compact(locale: 'en').format(12300)));
    });

    testWidgets('a reading a hair under a half tenth reads as its header does', (tester) async {
      final l = L.of(await contextIn(tester, const Locale('en')));
      for (final value in [0.35, 72.45, 61.05, 160.0004]) {
        final fixed = value.toStringAsFixed(1);
        expect(
          (HealthMetric.restingHeartRate.leftLabel(null, settings, l)(value) as Text).data,
          fixed.endsWith('.0') ? fixed.substring(0, fixed.length - 2) : fixed,
        );
      }
    });

    testWidgets('the tooltip over a point writes its number as the axis does', (tester) async {
      final context = await contextIn(tester, const Locale('en'));
      final l = L.of(context);
      for (final metric in HealthMetric.values) {
        final axis = (metric.leftLabel(null, settings, l)(72.04) as Text).data!;
        expect(metric.tooltip(settings, l)(72.04), startsWith(axis), reason: metric.name);
        expect(axis, isNot(endsWith('.0')), reason: metric.name);
      }
    });
  });
}

// Direct widget tests for ExerciseChart, the fetch/phase wrapper the
// exercises detail page's Charts tab (and the profile dashboard) both build
// on top of `HistoryChart`/`TimelineChart`. No providers are needed here —
// the widget only reads its own constructor callbacks and `L.of(context)`.
import 'dart:async';
import 'dart:math';

// ignore: implementation_imports
import 'package:fl_chart/src/chart/base/axis_chart/axis_chart_helper.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/widgets/chart_dimension.dart';
import 'package:heart/presentation/widgets/exercise_chart.dart';
import 'package:heart/presentation/widgets/timeline_chart.dart';
import 'package:heart_charts/heart_charts.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';

Future<void> _pump(
  WidgetTester tester, {
  required Future<List<(num, DateTime)>?> Function() callback,
  bool timeline = false,
  Object? refreshKey,
  Widget emptyState = const Text('empty'),
  Widget errorState = const Text('error'),
  Widget? loadingState,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: localizationsDelegates,
      supportedLocales: L.supportedLocales,
      home: Scaffold(
        body: ExerciseChart(
          callback: callback,
          emptyState: emptyState,
          errorState: errorState,
          loadingState: loadingState,
          converter: (v) => v.toDouble(),
          label: 'Weight',
          timeline: timeline,
          firstWeekday: timeline ? DateTime.monday : null,
          refreshKey: refreshKey,
        ),
      ),
    ),
  );
}

void main() {
  final now = DateTime(2024, 6, 1);
  final series = [
    (100.0, now),
    (90.0, now.subtract(const Duration(days: 7))),
    (80.0, now.subtract(const Duration(days: 14))),
  ];

  testWidgets('shows the loading widget while the future is in flight', (tester) async {
    final completer = Completer<List<(num, DateTime)>?>();
    await _pump(tester, callback: () => completer.future);

    expect(find.text('empty'), findsNothing);
    expect(find.text('error'), findsNothing);
    completer.complete([]);
    await tester.pumpAndSettle();
  });

  testWidgets('a custom loading widget replaces the default SizedBox', (tester) async {
    final completer = Completer<List<(num, DateTime)>?>();
    await _pump(tester, callback: () => completer.future, loadingState: const Text('loading'));

    expect(find.text('loading'), findsOneWidget);
    completer.complete([]);
    await tester.pumpAndSettle();
  });

  testWidgets('an empty result renders the empty state', (tester) async {
    await _pump(tester, callback: () async => []);
    await tester.pumpAndSettle();

    expect(find.text('empty'), findsOneWidget);
  });

  testWidgets('a failed future renders the error state', (tester) async {
    await _pump(tester, callback: () async => throw StateError('boom'));
    await tester.pumpAndSettle();

    expect(find.text('error'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('data renders HistoryChart with an accessible summary, off the timeline', (tester) async {
    await _pump(tester, callback: () async => series);
    await tester.pumpAndSettle();

    expect(find.byType(HistoryChart), findsOneWidget);
    expect(find.byType(TimelineChart), findsNothing);
    // the trend is upward (80 -> 100), and the summary is the a11y stand-in
    // for a line no screen reader can otherwise perceive
    final semantics = tester.widget<Semantics>(
      find.ancestor(of: find.byType(HistoryChart), matching: find.byType(Semantics)).first,
    );
    expect(semantics.properties.label, contains('Weight'));
  });

  testWidgets('data renders TimelineChart when timeline is on', (tester) async {
    await _pump(tester, callback: () async => series, timeline: true);
    await tester.pumpAndSettle();

    // TimelineChart is itself built on HistoryChart internally, so only the
    // outer widget is the meaningful assertion here.
    expect(find.byType(TimelineChart), findsOneWidget);
  });

  testWidgets('refreshKey change re-invokes the callback; a plain rebuild does not', (tester) async {
    var calls = 0;
    Future<List<(num, DateTime)>?> callback() async {
      calls++;
      return series;
    }

    await _pump(tester, callback: callback, refreshKey: 1);
    await tester.pumpAndSettle();
    expect(calls, 1);

    // same refreshKey: rebuilding must not flicker back through the loader
    await _pump(tester, callback: callback, refreshKey: 1);
    await tester.pumpAndSettle();
    expect(calls, 1);

    // changed refreshKey: the caller is signalling the underlying data moved
    await _pump(tester, callback: callback, refreshKey: 2);
    await tester.pumpAndSettle();
    expect(calls, 2);
  });

  // the Profile's charts refresh on every Stats revision (#959): the chart it
  // shows stays up while the new read is out, never blinking through the
  // loader
  testWidgets('a refresh keeps the chart it has until the new data lands', (tester) async {
    final refreshed = Completer<List<(num, DateTime)>?>();
    var calls = 0;
    Future<List<(num, DateTime)>?> callback() {
      calls++;
      return switch (calls) {
        1 => Future.value(series),
        _ => refreshed.future,
      };
    }

    await _pump(tester, callback: callback, refreshKey: 1, loadingState: const Text('loading'));
    await tester.pumpAndSettle();
    expect(find.byType(HistoryChart), findsOneWidget);

    await _pump(tester, callback: callback, refreshKey: 2, loadingState: const Text('loading'));
    await tester.pump();
    expect(find.text('loading'), findsNothing);
    expect(find.byType(HistoryChart), findsOneWidget);

    refreshed.complete([]);
    await tester.pumpAndSettle();
    expect(find.text('empty'), findsOneWidget);
  });

  // #824, as it was seen: Top set weight in lbs over a year of weekly
  // averages, every point 160, the last one drawn at the top of the chart
  // and all six gridlines labelled 160.0.
  group('a weight the labels call one number is drawn as one (#824)', () {
    const axis = TextStyle(fontSize: 11.5);
    const type = ChartPreferenceType.topSetWeight;
    final last = DateTime(2026, 12, 1);
    // 160 lb as the set field stores it, and as a path that keeps kilograms
    // to the thousandth does
    final stored = [
      (72.575, last),
      for (final weeks in [14, 15, 16, 17, 18, 19, 20, 60]) (72.5747792, last.subtract(Duration(days: 7 * weeks))),
    ];

    Future<List<String>> labels(
      WidgetTester tester, {
      required bool timeline,
      required double Function(num) converter,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: localizationsDelegates,
          supportedLocales: L.supportedLocales,
          home: Scaffold(
            body: ExerciseChart(
              callback: () async => stored,
              emptyState: const Text('empty'),
              errorState: const Text('error'),
              converter: converter,
              label: 'Top set weight',
              timeline: timeline,
              firstWeekday: DateTime.monday,
              getLeftLabel: type.leftLabel(axis),
              getTooltip: type.tooltip,
              yStepCandidates: type.yStepCandidates,
              yPrecision: type.yPrecision,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (timeline) {
        // the whole year, where days coarsen into weekly averages
        await tester.tap(find.text('1Y'));
        await tester.pumpAndSettle();
      }
      return [
        for (final text in tester.widgetList<Text>(find.byType(Text)))
          if (text.style == axis) text.data!,
      ];
    }

    for (final timeline in [true, false]) {
      for (final (unit, converter) in <(String, double Function(num))>[
        ('lbs', (v) => v.asPounds),
        ('kg', (v) => v.toDouble()),
      ]) {
        testWidgets('${timeline ? 'timeline' : 'card'}, $unit: no gridline label repeats', (tester) async {
          final shown = await labels(tester, timeline: timeline, converter: converter);

          expect(shown, isNotEmpty);
          expect(shown.toSet(), hasLength(shown.length), reason: 'the axis reads $shown');
          // whole numbers read whole, as the tooltip over them does
          expect(shown.where((label) => label.endsWith('.0')), isEmpty);
        });
      }
    }
  });

  // The axis is told a precision and the labels are written by a formatter,
  // in two places. Every dimension's pair is held together here: an axis
  // built from its precision, labelled by its formatter, never repeats — so
  // a formatter that starts rounding harder fails before a chart shows it.
  group('every dimension labels what its precision promises (#824)', () {
    final random = Random(824);

    for (final type in ChartPreferenceType.values) {
      test('${type.name}: no gridline label repeats', () {
        final label = type.leftLabel(null);
        for (var i = 0; i < 1500; i++) {
          final lo = pow(10, random.nextDouble() * 6 - 1).toDouble();
          final range = switch (random.nextInt(3)) {
            0 => type.yPrecision * (.5 + random.nextDouble() * 20),
            1 => lo * pow(10, -3 - random.nextDouble() * 9).toDouble(),
            _ => pow(10, random.nextDouble() * 6 - 2).toDouble(),
          };
          final axis = niceYAxis(lo, lo + range, stepCandidates: type.yStepCandidates, precision: type.yPrecision);
          // the chart library's own walk: whole steps from zero, bounds left out
          final labels = [
            for (final y in AxisChartHelper().iterateThroughAxis(
              min: axis.min,
              minIncluded: false,
              max: axis.max,
              maxIncluded: false,
              baseLine: 0,
              interval: axis.interval,
            ))
              (label(y) as Text).data,
          ];
          expect(labels.toSet(), hasLength(labels.length), reason: '($lo, ${lo + range}) $axis reads $labels');
        }
      });
    }
  });

  // What a screen reader hears follows what is drawn: a difference the labels
  // cannot show is not a trend.
  group('the spoken trend is the drawn one (#824)', () {
    final day = DateTime(2026, 12, 1);

    Future<String?> summary(WidgetTester tester, List<double> oldestFirst, {required bool timeline}) async {
      const type = ChartPreferenceType.topSetWeight;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: localizationsDelegates,
          supportedLocales: L.supportedLocales,
          home: Scaffold(
            body: ExerciseChart(
              // a chart of its own each time: the state would keep the last series
              key: UniqueKey(),
              callback: () async => [
                for (final (index, value) in oldestFirst.reversed.indexed)
                  (value, day.subtract(Duration(days: 7 * index))),
              ],
              emptyState: const Text('empty'),
              errorState: const Text('error'),
              converter: (v) => v.asPounds,
              label: 'Top set weight',
              timeline: timeline,
              firstWeekday: DateTime.monday,
              getLeftLabel: type.leftLabel(null),
              yPrecision: type.yPrecision,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return tester
          .widgetList<Semantics>(find.byType(Semantics))
          .map((semantics) => semantics.properties.label)
          .firstWhere((label) => label != null && label.contains('Trend:'));
    }

    for (final timeline in [true, false]) {
      final where = timeline ? 'timeline' : 'card';

      testWidgets('$where: 160 lb stored two ways is flat', (tester) async {
        expect(await summary(tester, [72.5747792, 72.5747792, 72.575], timeline: timeline), contains('Trend: Flat'));
        expect(await summary(tester, [72.575, 72.5747792, 72.5747792], timeline: timeline), contains('Trend: Flat'));
      });

      testWidgets('$where: half a pound up or down is said', (tester) async {
        expect(
          await summary(tester, [72.5747792, 72.5747792, 72.8], timeline: timeline),
          contains('Trend: Increasing'),
        );
        expect(
          await summary(tester, [72.8, 72.5747792, 72.5747792], timeline: timeline),
          contains('Trend: Decreasing'),
        );
      });
    }
  });
}

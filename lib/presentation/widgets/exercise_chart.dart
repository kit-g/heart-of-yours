import 'dart:math';

import 'package:heart/presentation/widgets/timeline_chart.dart';
import 'package:heart_charts/heart_charts.dart';
import 'package:heart_language/heart_language.dart';
import 'package:material_ui/material_ui.dart';

class ExerciseChart extends StatefulWidget {
  final Future<List<(num, DateTime)>?> Function() callback;
  final Widget emptyState;
  final String? label;
  final Widget? customLabel;
  final double Function(num) converter;
  final Widget Function(double y)? getLeftLabel;
  final String Function(double y)? getTooltip;
  final Widget errorState;
  final Widget? loadingState;
  final List<double>? yStepCandidates;

  /// The smallest difference [getLeftLabel] shows; see [HistoryChart].
  final double yPrecision;

  /// The figures [getLeftLabel] keeps where it shortens; see [HistoryChart].
  final int? ySignificantDigits;
  final Color? color;

  /// Values to mark across the plot. Already in display units — the chart is
  /// given converted numbers, so these have to arrive converted too.
  final List<ChartThreshold> thresholds;

  /// Whether the chart can be travelled through — range chips and a drag that
  /// widens the window, coarsening days into weeks and months as it goes.
  ///
  /// Off by default so a dashboard card stays a card: the controls need room,
  /// and a small tile's job is the recent shape, not exploration.
  final bool timeline;

  /// The day a week starts on, for the [timeline]'s weekly buckets (#339).
  /// Required with [timeline]; a card has no weeks to draw.
  final int? firstWeekday;

  /// Identity of the data this chart shows. The [callback] is invoked once and
  /// the result is kept across rebuilds, so purely cosmetic rebuilds (theme,
  /// units, a sibling loading) don't flash the loading state. Change this when
  /// the underlying data changes — e.g. a different exercise/metric — to force a
  /// re-fetch.
  final Object? refreshKey;

  /// How a point's date reads on the axis and to a screen reader. A session's
  /// day by default; a training chart's months read as months (#137).
  final String Function(DateTime)? dateLabel;

  const new({
    super.key,
    required this.emptyState,
    required this.callback,
    this.label,
    this.customLabel,
    required this.converter,
    this.getLeftLabel,
    this.getTooltip,
    required this.errorState,
    this.loadingState,
    this.yStepCandidates,
    this.yPrecision = 0,
    this.ySignificantDigits,
    this.color,
    this.thresholds = const [],
    this.timeline = false,
    this.firstWeekday,
    this.refreshKey,
    this.dateLabel,
  }) : assert(!timeline || firstWeekday != null, 'a timeline buckets by week, so it needs the first weekday');

  @override
  State<ExerciseChart> createState() => _ExerciseChartState();
}

class _ExerciseChartState extends State<ExerciseChart> {
  late Future<List<(num, DateTime)>?> _future = widget.callback();

  @override
  void didUpdateWidget(ExerciseChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    // re-fetch only when the caller signals the data changed, never on a plain
    // rebuild — otherwise the FutureBuilder flickers back through its loader
    if (widget.refreshKey != oldWidget.refreshKey) {
      _future = widget.callback();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    return FutureBuilder<List<(num, DateTime)>?>(
      future: _future,
      builder: (_, snapshot) {
        final AsyncSnapshot(connectionState: state, :error, :data) = snapshot;
        final (phase, content) = switch ((state, error, data)) {
          // a refresh out: the chart it has stays up until the new data lands,
          // rather than blinking through the loader on every revision (#959)
          (.waiting, null, List<(num, DateTime)> records) when records.isNotEmpty => (
            'data',
            _dataChart(records, textTheme, colorScheme),
          ),
          (.waiting, _, _) => ('loading', widget.loadingState ?? const SizedBox(height: 300)),
          (_, Object _, _) => ('error', widget.errorState),
          (.done, null, List<(num, DateTime)> records) when records.isEmpty => ('empty', widget.emptyState),
          (.done, null, List<(num, DateTime)> records) => ('data', _dataChart(records, textTheme, colorScheme)),
          _ => ('none', const SizedBox.shrink()),
        };
        // fade between phases so the chart eases in once its data lands, rather
        // than popping in from the blank loader (default transition is a fade)
        return AnimatedSwitcher(
          duration: const Duration(milliseconds: 300),
          switchInCurve: Curves.easeOut,
          child: KeyedSubtree(key: ValueKey(phase), child: content),
        );
      },
    );
  }

  Widget _dataChart(List<(num, DateTime)> records, TextTheme textTheme, ColorScheme colorScheme) {
    final reversed = records.reversed.toList();
    final dated = widget.dateLabel ?? L.of(context).dayAndMonth;
    // aim for ~6 date labels regardless of how many points there are, so a long
    // history doesn't crowd the axis
    // One label per *day*, not per Nth point. Points are sessions, so training
    // twice in a day used to print the same date twice — "8/9, 8/9, 8/9, 8/11"
    // reads as a broken axis rather than a busy week. The first session of each
    // day carries the label, and those are then thinned to roughly six.
    final firstOfDay = <int>[];
    String? previous;
    for (final (index, (_, at)) in reversed.indexed) {
      final day = dated(at);
      if (day == previous) continue;
      previous = day;
      firstOfDay.add(index);
    }
    final labelEvery = (firstOfDay.length / 6).ceil().clamp(1, max(firstOfDay.length, 1));
    final labelled = {
      for (final (nth, index) in firstOfDay.indexed)
        if (nth % labelEvery == 0) index,
    };

    // A screen reader cannot perceive a plotted line, so it is given the same
    // thing as a sentence — summary level, never per point. `docs/a11y.md`.
    final l = L.of(context);
    final firstValue = widget.converter(reversed.first.$1);
    final lastValue = widget.converter(reversed.last.$1);
    // what the axis draws flat is said flat: a difference its labels cannot show
    final flat = sameOnLabels(
      firstValue,
      lastValue,
      precision: widget.yPrecision,
      significantDigits: widget.ySignificantDigits,
    );
    final trend = switch (lastValue - firstValue) {
      _ when flat => l.exerciseChartTrendFlat,
      > 0 => l.exerciseChartTrendUp,
      < 0 => l.exerciseChartTrendDown,
      _ => l.exerciseChartTrendFlat,
    };
    final summary = l.exerciseChartSummary(
      widget.label ?? l.chartGenericLabel,
      dated(reversed.first.$2),
      dated(reversed.last.$2),
      widget.getTooltip?.call(lastValue) ?? axisNumber(lastValue),
      trend,
    );

    // A plain string is a title and wants centring over the plot, which sits to
    // the right of the y-axis labels — hence the inset. A [customLabel] is a
    // row of its own furniture (the dashboard's drag handle, name and close
    // button) that already spans the card, and insetting it shunts the whole
    // row sideways.
    final topLabel = switch ((widget.label, widget.customLabel)) {
      (_, Widget label) => label,
      (String label, _) => Padding(
        padding: const .only(left: historyChartLeftAxisSize),
        child: Text(label, style: textTheme.titleMedium),
      ),
      _ => null,
    };

    if (widget.timeline) {
      return TimelineChart(
        height: 300,
        firstWeekday: widget.firstWeekday!,
        // Not wrapped in `Semantics` here, deliberately: `TimelineChart` builds
        // its own summary from the window actually on screen, and that changes
        // as the user zooms. An outer label describing the whole series would
        // be announced alongside it and contradict it.
        semanticName: widget.label ?? l.chartGenericLabel,
        color: widget.color,
        thresholds: widget.thresholds,
        yStepCandidates: widget.yStepCandidates,
        yPrecision: widget.yPrecision,
        ySignificantDigits: widget.ySignificantDigits,
        getLeftLabel: widget.getLeftLabel,
        getTooltip: (y) => widget.getTooltip?.call(y) ?? axisNumber(y),
        topLabel: topLabel,
        series: [
          for (final (metric, at) in reversed) (at: at, value: widget.converter(metric)),
        ],
      );
    }

    return Semantics(
      label: summary,
      child: SizedBox(
        height: 300,
        child: HistoryChart(
          thresholds: widget.thresholds,
          yStepCandidates: widget.yStepCandidates,
          yPrecision: widget.yPrecision,
          ySignificantDigits: widget.ySignificantDigits,
          color: widget.color,
          indicatorStrokeColor: colorScheme.surface,
          bottomAxisLabelStyle: textTheme.bodySmall,
          series: reversed.indexed.map(
            (record) {
              final (index, (metric, _)) = record;
              return Dot(
                index.toDouble(),
                widget.converter(metric),
              );
            },
          ),
          getBottomLabel: (x) {
            return switch (labelled.contains(x)) {
              true => dated(reversed[x].$2),
              false => '',
            };
          },
          getLeftLabel: widget.getLeftLabel,
          topLabel: topLabel,
          getTooltip: (_, y) => widget.getTooltip?.call(y) ?? axisNumber(y),
        ),
      ),
    );
  }
}

part of 'profile.dart';

/// Tall enough to read a bar chart, short enough to leave the dashboard below
/// it visible without scrolling.
const _maxChartHeight = 360.0;

/// Height of a profile tile's heading.
///
/// Fixed, and shared by the aggregation chart and the goals card, because the
/// goals heading carries an "Add goal" button and a bare title does not — left
/// to their natural heights the two blocks below them start on different lines.
const _tileHeaderHeight = 44.0;

/// Width of one `MM-DD` label on the weekly chart's x axis, and of the gutter the
/// y-axis labels sit in. Together they decide how many dates the axis can show
/// without them touching — see `_labelStride`.
const _xLabelWidth = 44.0;
const _yAxisWidth = 28.0;

/// As far as the axis labels follow the reader's text size. The chart is a
/// fixed frame: at the largest sizes a date label was taller than the band
/// under the bars and wider than three of them (#769), so the labels grow
/// this far and the bands they sit in grow with them.
const _axisTextScale = 1.5;

/// Widest a dashboard chart card gets before the grid adds a column instead.
///
/// These cards are summaries — the detail lives behind a tap — so the
/// dashboard is worth keeping dense. Lands on 3 columns in iPad landscape and
/// 2 in portrait, and sits mid-band rather than near a boundary so a change in
/// rail width or padding does not flip the count.
const _maxChartCardWidth = 440.0;

/// How tall the weekly chart's title is in a tile [width] wide, at [scaler]
/// (the reader's text size by default): [_tileHeaderHeight], or its two
/// lines when they are taller.
double _chartHeaderHeight(BuildContext context, double width, [TextScaler? scaler]) {
  final title = TextPainter(
    text: TextSpan(text: L.of(context).workoutsPerWeek, style: Theme.of(context).textTheme.titleLarge),
    textDirection: Directionality.of(context),
    textScaler: scaler ?? MediaQuery.textScalerOf(context),
    maxLines: 2,
  )..layout(maxWidth: width);
  final height = title.height;
  title.dispose();
  return max(_tileHeaderHeight, height);
}

/// How tall the weekly chart's tile is at [width], and the least the goals
/// card beside it is: one number for both, so the two stay level.
///
/// 5:4 is right on a phone and absurd on a tablet: this is a full-bleed
/// sliver, so at 1850pt wide the ratio alone asked for a 1480pt-tall chart,
/// pushing the rest of the profile off screen. Past the cap, extra width
/// makes the chart wider, not taller. What the title takes beyond its share
/// at the largest text sizes is added to the tile, not taken from the chart:
/// two lines of it at three times their size left the bars 30pt to stand in
/// (#769).
double _chartTileHeight(BuildContext context, double width) {
  final grown = _chartHeaderHeight(context, width) - _chartHeaderHeight(context, width, .noScaling);
  return min(width * 4 / 5, _maxChartHeight) + grown;
}

class WorkoutsAggregationChart extends StatefulWidget {
  final WorkoutAggregation workouts;
  final double? opacity;

  const new({
    super.key,
    required this.workouts,
    this.opacity,
  });

  @override
  State<StatefulWidget> createState() => _WorkoutsAggregationChartState();
}

class _WorkoutsAggregationChartState extends State<WorkoutsAggregationChart> with HasHaptic<WorkoutsAggregationChart> {
  final animDuration = const Duration(milliseconds: 250);

  final _pointedAtBar = ValueNotifier<int>(-1);

  @override
  void dispose() {
    _pointedAtBar.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final L(:workoutsPerWeek) = L.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        return SizedBox(
          height: _chartTileHeight(context, constraints.maxWidth),
          child: Padding(
            // vertical only: the row this sits in owns the horizontal inset, so
            // the gutter between tiles can match the chart grid's below
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                ConstrainedBox(
                  // a floor, not a fixed height: the title is one line in
                  // English and two in Spanish, and a box that cannot grow
                  // paints the second line over the chart
                  constraints: const BoxConstraints(minHeight: _tileHeaderHeight),
                  child: Align(
                    alignment: .centerLeft,
                    child: Text(
                      workoutsPerWeek,
                      style: textTheme.titleLarge,
                      maxLines: 2,
                      overflow: .ellipsis,
                    ),
                  ),
                ),
                Expanded(
                  child: Opacity(
                    opacity: widget.opacity ?? 1,
                    child: Container(
                      decoration: BoxDecoration(
                        borderRadius: const BorderRadius.all(Radius.circular(12)),
                        // the fill tone, like the goals panel below: visible
                        // as the same quiet inset in both brightnesses,
                        // where a surface panel vanished on the light ground
                        color: colorScheme.surfaceContainer,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 24),
                        child: ValueListenableBuilder<int>(
                          valueListenable: _pointedAtBar,
                          builder: (_, _, _) {
                            // Measured, not assumed: how many date labels fit is a
                            // question about the width this chart was handed, and on a
                            // tablet that is a pane rather than the window.
                            // The cap is on everything the chart draws: the
                            // counts over the bars are painted by the chart
                            // with the ambient text size, and at the reader's
                            // largest they ran into each other and up over
                            // the title (#769).
                            return MediaQuery.withClampedTextScaling(
                              maxScaleFactor: _axisTextScale,
                              child: LayoutBuilder(
                                builder: (context, constraints) {
                                  final labels = MediaQuery.textScalerOf(context);
                                  final grown = labels.scale(_axisFontSize) / _axisFontSize;
                                  final stride = _labelStride(constraints.maxWidth, grown);
                                  final axis = _yAxis(widget.workouts.max);
                                  return BarChart(
                                    duration: animDuration,
                                    BarChartData(
                                      maxY: axis.max,
                                      minY: 0,
                                      barTouchData: BarTouchData(
                                        touchTooltipData: BarTouchTooltipData(
                                          getTooltipColor: (_) => Colors.transparent,
                                          tooltipHorizontalAlignment: FLHorizontalAlignment.center,
                                          tooltipMargin: 0,
                                          getTooltipItem: _tooltip,
                                        ),
                                        touchCallback: _onTouch,
                                      ),
                                      titlesData: FlTitlesData(
                                        show: true,
                                        rightTitles: const AxisTitles(
                                          sideTitles: SideTitles(showTitles: false),
                                        ),
                                        topTitles: const AxisTitles(
                                          sideTitles: SideTitles(showTitles: false),
                                        ),
                                        bottomTitles: AxisTitles(
                                          sideTitles: SideTitles(
                                            showTitles: true,
                                            getTitlesWidget: (value, meta) =>
                                                _xTitles(value, meta, stride, labels, grown),
                                            reservedSize: 32 * grown,
                                          ),
                                        ),
                                        leftTitles: AxisTitles(
                                          sideTitles: SideTitles(
                                            showTitles: true,
                                            interval: axis.interval,
                                            // room for the widest number the axis
                                            // will draw, so three figures are not
                                            // clipped into the plot
                                            reservedSize: 20 + 8.0 * grown * '${axis.max.toInt()}'.length,
                                            minIncluded: false,
                                            maxIncluded: true,
                                            getTitlesWidget: (value, meta) => _yTitles(value, meta, labels),
                                          ),
                                        ),
                                      ),
                                      borderData: FlBorderData(show: false),
                                      barGroups: widget.workouts.indexed.map(
                                        (record) {
                                          final (index, summary) = record;
                                          return _bar(index, summary);
                                        },
                                      ).toList(),
                                      gridData: FlGridData(
                                        show: true,
                                        drawHorizontalLine: true,
                                        drawVerticalLine: false,
                                        horizontalInterval: axis.interval,
                                      ),
                                    ),
                                  );
                                },
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _onTouch(FlTouchEvent event, BarTouchResponse? barTouchResponse) {
    if (!event.isInterestedForInteractions || barTouchResponse == null || barTouchResponse.spot == null) {
      _pointedAtBar.value = -1;
      return;
    }
    buzz();
    _pointedAtBar.value = barTouchResponse.spot!.touchedBarGroupIndex;
  }

  BarTooltipItem? _tooltip(
    BarChartGroupData group,
    int groupIndex,
    BarChartRodData rod,
    int rodIndex,
  ) {
    final summary = widget.workouts.toList()[group.x];
    return BarTooltipItem(
      summary.length.toString(),
      Theme.of(context).textTheme.titleMedium!,
    );
  }

  BarChartGroupData _bar(int index, WeekSummary summary) {
    final isPointedAt = _pointedAtBar.value == index;
    final dy = summary.length.toDouble();
    final ThemeData(:colorScheme) = Theme.of(context);
    final color = isPointedAt ? colorScheme.tertiary : colorScheme.primary;
    final gradient = LinearGradient(
      colors: [color, color.withValues(alpha: .7)],
      end: Alignment.topCenter,
      begin: Alignment.bottomCenter,
    );

    return BarChartGroupData(
      x: index,
      barRods: [
        BarChartRodData(
          toY: isPointedAt ? dy + .1 : dy,
          gradient: gradient,
          width: 22,
          borderRadius: const BorderRadius.all(Radius.circular(6)),
        ),
      ],
      // shows only when
      showingTooltipIndicators: switch (summary.length) {
        > 0 => [0],
        _ => null,
      },
    );
  }

  /// How many weeks share one date label.
  ///
  /// Eight weeks of `MM-DD` in a phone-width card leaves about 41pt a bar, and
  /// the label wants [_xLabelWidth]. The boxes overlapped, so the dates ran into
  /// each other and the axis read as one long smear.
  ///
  /// [grown] is how far the labels have grown with the reader's text size:
  /// wider labels, fewer of them.
  int _labelStride(double width, double grown) {
    final weeks = widget.workouts.length;
    if (weeks == 0) return 1;

    final slot = (width - _yAxisWidth * grown) / weeks;
    if (slot <= 0) return weeks;

    return (_xLabelWidth * grown / slot).ceil().clamp(1, weeks);
  }

  /// The size the axis labels are drawn at before the reader's text size.
  static const _axisFontSize = 12.0;

  Widget _xTitles(double value, TitleMeta meta, int stride, TextScaler labels, double grown) {
    final index = value.toInt();
    final weeks = widget.workouts.toList();

    // Thinned from the most recent week backwards, so the newest bar keeps its
    // label whatever the stride — it is the one the user came to read, and
    // counting from the left would drop it exactly when the axis is tightest.
    if ((weeks.length - 1 - index) % stride != 0) return const SizedBox.shrink();

    final summary = weeks[index];
    return SideTitleWidget(
      meta: meta,
      space: 12,
      child: SizedBox(
        // by what the label's own size grew: the system's curve leaves a
        // length this large nearly alone (Android 14), and the date lost
        // its last digit
        width: _xLabelWidth * grown,
        child: Center(
          child: Text(
            L.of(context).dayAndMonth(summary.startDate),
            style: Theme.of(context).textTheme.bodySmall,
            textScaler: labels,
            maxLines: 1,
            softWrap: false,
          ),
        ),
      ),
    );
  }

  /// Steps the count axis is allowed to take. Whole workouts, and coarse
  /// enough that a busy week cannot ask for a label per workout: the axis used
  /// to be pinned at `interval: 1` and drew every even integer, which reads
  /// fine at 7 a week and collapsed into an unreadable column of digits at 175
  /// (heart-of-yours#113).
  static const _ySteps = <double>[1, 2, 5, 10, 20, 25, 50, 100, 200, 500, 1000];

  /// The axis for a bar chart of counts: a whole-number step, and a floor
  /// pinned at zero.
  ///
  /// [niceYAxis] leaves half a step of headroom at each end so a line's dot
  /// marker never touches the frame. Bars grow from the baseline and have no
  /// such problem, and a negative number of workouts is not a thing — so the
  /// minimum it suggests is dropped and only the top and the step are kept.
  ({double max, double interval}) _yAxis(int max) {
    final axis = niceYAxis(0, max.toDouble(), stepCandidates: _ySteps);
    return (max: axis.max, interval: axis.interval);
  }

  Widget _yTitles(double value, TitleMeta meta, TextScaler labels) {
    return SideTitleWidget(
      meta: meta,
      child: Text(
        value.toInt().toString(),
        textAlign: TextAlign.end,
        style: Theme.of(context).textTheme.bodySmall,
        textScaler: labels,
        maxLines: 1,
        softWrap: false,
      ),
    );
  }
}

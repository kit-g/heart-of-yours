part of 'profile.dart';

/// The profile's own zone: cards the page decides on, above the exercise chart
/// grid the user curates.
///
/// It exists to give the workouts-per-week chart somewhere to live that is not
/// a full-width band. On a phone that changes little; on a tablet it halves the
/// chart and puts the goals card in the space that was empty before. Health
/// cards belong here too, alongside goals rather than among the exercise charts.
class _ProfileArea extends StatelessWidget {
  final WorkoutAggregation workouts;
  final Widget emptyState;

  const new({
    required this.workouts,
    required this.emptyState,
  });

  @override
  Widget build(BuildContext context) {
    final chart = workouts.isEmpty ? emptyState : WorkoutsAggregationChart(workouts: workouts);

    // The row owns the insets so this band lines up with the chart grid below
    // it: 16 at the outer edges, 10 between. Letting each tile pad itself put
    // the outer edges at 32 and the gutter at 32, against the grid's 16 and 10.
    return SliverToBoxAdapter(
      child: Padding(
        padding: const .symmetric(horizontal: 16),
        // The band's own width decides this, not the window's: a 7" tablet is
        // "wide" by the breakpoint and still only hands this row ~520pt, which
        // halves into two tiles narrower than either tile works at.
        child: LayoutBuilder(
          builder: (_, constraints) => switch (tilesShareRow(constraints.maxWidth)) {
            // in a scrolling column the card can be as tall as it likes
            false => Column(
              children: [
                chart,
                const GoalsCard(headerHeight: _tileHeaderHeight),
              ],
            ),
            // Side by side, so the chart stops owning a whole row on its own.
            // The card is at least the chart's height, which lines the two
            // titles up — a part-empty panel beside it beats a short one
            // floating — and grows past it rather than clipping what it says:
            // a fixed box cut a line under a goal in half. Active goals are
            // capped, so it cannot grow without limit.
            true => Row(
              crossAxisAlignment: .start,
              spacing: tileGutter,
              children: [
                Expanded(child: chart),
                Expanded(
                  child: LayoutBuilder(
                    // the chart's own height and title height, grown as they
                    // grow with the text, so the panels under the two
                    // titles start on one line
                    builder: (_, constraints) => ConstrainedBox(
                      constraints: BoxConstraints(minHeight: _chartTileHeight(context, constraints.maxWidth)),
                      child: GoalsCard(headerHeight: _chartHeaderHeight(context, constraints.maxWidth)),
                    ),
                  ),
                ),
              ],
            ),
          },
        ),
      ),
    );
  }
}

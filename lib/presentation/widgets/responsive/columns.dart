import 'dart:math';

/// How many columns [width] should be split into so that none of them is wider
/// than [maxExtent].
///
/// Pages own their own real estate, so they call this with the width they
/// actually got — `constraints.maxWidth`, or a sliver's `crossAxisExtent` —
/// rather than the window width. Inside a two-pane layout those differ by a
/// lot: a detail pane is ~470pt while the window reports 834pt.
///
/// Rounding up means cells only ever get narrower than [maxExtent], never
/// wider, so a browser dragged out to 2560px adds columns instead of stretching
/// the ones it has.
///
/// [minExtent] is the least a cell can be and still be itself: rounding up
/// alone splits a 520pt page into two 260pt columns of a card drawn for 512,
/// so the count stops where another column would take the cells under it.
/// One column is always given, however narrow.
int columnsFor(double width, {required double maxExtent, double? minExtent}) {
  assert(maxExtent > 0, 'maxExtent must be positive');
  assert(minExtent == null || (minExtent > 0 && minExtent <= maxExtent), 'minExtent must be within maxExtent');
  if (!width.isFinite || width <= 0) {
    return 1;
  }
  final most = switch (minExtent) {
    final double least => (width / least).floor(),
    null => null,
  };
  return max(1, min((width / maxExtent).ceil(), most ?? double.maxFinite.toInt()));
}

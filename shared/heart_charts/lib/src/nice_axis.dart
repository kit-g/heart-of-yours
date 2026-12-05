import 'dart:math';

/// Computes rounded axis bounds and a tick interval so gridlines land on
/// human-friendly values (…, 10, 12, 14 …) instead of the data-driven fractions
/// a chart library places by default.
///
/// [dataMin]/[dataMax] are the series' actual value range. The result always
/// contains that range; when a value sits exactly on a computed bound the bound
/// gets a step of headroom so a dot marker isn't clipped at the edge.
///
/// [stepCandidates], when given (ascending), constrains the interval to one of
/// those values — e.g. duration charts pass `[15, 30, 60, 300, …]` seconds so
/// ticks read 30s/1m rather than an arbitrary 20s. When null, a generic
/// 1/2/5·10ⁿ "nice number" is derived from the range.
///
/// [precision] is the smallest difference the axis labels can show (0.1 for
/// labels to one decimal). A range below it reads as one value, so it is
/// drawn as one: the flat band, not an axis scaled to the difference (#824:
/// 160 lb stored as two kilogram values a rounding apart drew as a cliff, with
/// every gridline labelled 160.0). No step is ever finer than it either, so
/// no two gridlines carry the same label.
({double min, double max, double interval}) niceYAxis(
  double dataMin,
  double dataMax, {
  int targetTicks = 5,
  List<double>? stepCandidates,
  double precision = 0,
}) {
  // what a double cannot tell apart at this size is not a range either
  // strictly below the precision, with room for what arithmetic adds: a
  // change of exactly one label step (10 reps to 11) is a change
  final apart = max(precision * (1 - 1e-6), max(dataMin.abs(), dataMax.abs()) * 1e-9);
  if (dataMax - dataMin < apart || dataMax == dataMin) {
    // flat or single-point series — a small symmetric band around the value
    final middle = (dataMin + dataMax) / 2;
    final base = middle.abs() < 1 ? 1.0 : middle.abs();
    final step = max(_pickStep(base, targetTicks, stepCandidates), precision);
    return (min: middle - step, max: middle + step, interval: step);
  }
  final double step = max(
    _pickStep(dataMax - dataMin, targetTicks, stepCandidates),
    switch (precision) {
      > 0 => _niceNum(precision, round: false),
      _ => 0.0,
    },
  );
  var lo = (dataMin / step).floorToDouble() * step;
  var hi = (dataMax / step).ceilToDouble() * step;
  // guarantee at least half a step of breathing room at each end so a peak or
  // trough — and its dot marker — never sits against the chart edge
  if (hi - dataMax < step / 2) hi += step;
  if (dataMin - lo < step / 2) lo -= step;
  return (min: lo, max: hi, interval: step);
}

/// Smallest step that fits [range] into ~[targetTicks] gridlines: a supplied
/// candidate (e.g. duration steps) when given, else a 1/2/5·10ⁿ nice number.
double _pickStep(double range, int targetTicks, List<double>? candidates) {
  final span = targetTicks > 1 ? targetTicks - 1 : 1;
  if (candidates != null && candidates.isNotEmpty) {
    for (final candidate in candidates) {
      if (range / candidate <= span) return candidate;
    }
    return candidates.last;
  }
  return _niceNum(_niceNum(range, round: false) / span, round: true);
}

/// Rounds [range] to a 1/2/5·10ⁿ value — the classic "nice numbers for graph
/// labels" from Heckbert. [round] snaps to the nearest such number; otherwise it
/// takes the ceiling, used to nice-ify the overall range before deriving a step.
double _niceNum(double range, {required bool round}) {
  if (range <= 0) return 1;
  final exponent = (log(range) / ln10).floorToDouble();
  final fraction = range / pow(10, exponent);
  final nice = round
      ? (fraction < 1.5
            ? 1.0
            : fraction < 3
            ? 2.0
            : fraction < 7
            ? 5.0
            : 10.0)
      : (fraction <= 1
            ? 1.0
            : fraction <= 2
            ? 2.0
            : fraction <= 5
            ? 5.0
            : 10.0);
  return nice * pow(10, exponent).toDouble();
}

/// The smallest difference an axis's labels show over values as large as
/// [largest]: [precision] where the labels keep a fixed number of decimals,
/// and no finer than what [significantDigits] leave where they are shortened
/// to that many figures (25.3K tells 25,300 from 25,400 and not from 25,340).
double labelPrecision(double precision, {int? significantDigits, required double largest}) {
  if (significantDigits == null || largest <= 0 || !largest.isFinite) return precision;
  final magnitude = (log(largest) / ln10).floor();
  return max(precision, pow(10, magnitude - significantDigits + 1).toDouble());
}

/// A number to one decimal, and whole when that decimal is zero: 160.04 is
/// 160, never "160.0". What an axis and the tooltip over it both write, so
/// the two agree (#841).
String axisNumber(double value) {
  final tenths = (value * 10).round();
  return switch (tenths % 10) {
    0 => '${tenths ~/ 10}',
    _ => (tenths / 10).toStringAsFixed(1),
  };
}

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
///
/// [significantDigits] is for labels that shorten a number to that many
/// figures (25.3K is three), which show less as the number grows (#841). The
/// two jobs of a precision then part ways: whether the range reads as one
/// value is asked of the two ends as each is written ([sameOnLabels]: 9,920
/// and 10,010 are 9.92K and 10K, a rise), while the step is held to what the
/// labels show at the top of the range, where they show least.
({double min, double max, double interval}) niceYAxis(
  double dataMin,
  double dataMax, {
  int targetTicks = 5,
  List<double>? stepCandidates,
  double precision = 0,
  int? significantDigits,
}) {
  final coarsest = labelPrecision(
    precision,
    significantDigits: significantDigits,
    largest: max(dataMin.abs(), dataMax.abs()),
  );
  if (dataMax <= dataMin ||
      sameOnLabels(dataMin, dataMax, precision: precision, significantDigits: significantDigits)) {
    // flat or single-point series — a small symmetric band around the value
    final middle = (dataMin + dataMax) / 2;
    final base = middle.abs() < 1 ? 1.0 : middle.abs();
    final step = max(_pickStep(base, targetTicks, stepCandidates), coarsest);
    return (min: middle - step, max: middle + step, interval: step);
  }
  final double step = max(
    _pickStep(dataMax - dataMin, targetTicks, stepCandidates),
    switch (coarsest) {
      > 0 => _niceNum(coarsest, round: false),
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
  return max(precision, pow(10, _magnitude(largest) - significantDigits + 1).toDouble());
}

/// The power of ten [value] starts with: 3 for 1,000 and for 9,999. The
/// logarithm alone is a hair short at an exact power (1,000 comes back as
/// 2.9999999999999996), which would read a thousand as three figures long.
int _magnitude(double value) {
  final guess = (log(value) / ln10).floor();
  return switch (guess) {
    _ when value >= pow(10, guess + 1) => guess + 1,
    _ when value < pow(10, guess) => guess - 1,
    _ => guess,
  };
}

/// Whether labels that show [precision], or keep [significantDigits] figures,
/// write [a] and [b] as one value: closer than the labels can show at their
/// size, or rounded to the same label (9,996 and 10,049 are both 10K). What
/// an axis draws flat and a spoken trend calls flat are this one question.
///
/// Each end is measured as it is written, so a range that crosses a power of
/// ten is not held to the coarser side: 9,920 and 10,010 read 9.92K and 10K.
bool sameOnLabels(double a, double b, {double precision = 0, int? significantDigits}) {
  if (a == b) return true;
  double shown(double value) => labelPrecision(precision, significantDigits: significantDigits, largest: value.abs());
  // what a double cannot tell apart at this size is not a difference either;
  // strictly below the precision, with room for what arithmetic adds: a
  // change of exactly one label step (10 reps to 11) is a change
  final largest = max(a.abs(), b.abs());
  final apart = max(min(shown(a), shown(b)) * (1 - 1e-6), largest * 1e-9);
  if ((a - b).abs() < apart) return true;
  double written(double value) => switch (shown(value)) {
    > 0 && final step => (value / step).roundToDouble() * step,
    _ => value,
  };
  return significantDigits != null && (written(a) - written(b)).abs() <= largest * 1e-9;
}

/// A number to one decimal, and whole when that decimal is zero: 160.04 is
/// 160, never "160.0". What an axis and the tooltip over it both write, so
/// the two agree (#841). Rounded as `toStringAsFixed(1)` rounds, so it also
/// agrees with a header beside the chart that writes the same reading that
/// way: 0.35, a hair under it as a double, is 0.3 in both.
String axisNumber(double value) {
  final written = value.toStringAsFixed(1);
  return switch (written.endsWith('.0')) {
    true => switch (written.substring(0, written.length - 2)) {
      '-0' => '0',
      final whole => whole,
    },
    false => written,
  };
}

import 'package:flutter/services.dart';
import 'package:heart/presentation/widgets/formatters.dart';
import 'package:heart_charts/heart_charts.dart' show axisNumber;
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

/// The training quality a metric speaks to. Drives the chart color so a glance
/// separates strength from volume from endurance from conditioning. Hues are a
/// CVD-safe categorical set, themed per surface (see the dataviz validator).
enum _ChartFamily {
  strength(light: Color(0xFFE34948), dark: Color(0xFFE66767)),
  volume(light: Color(0xFF2A78D6), dark: Color(0xFF3987E5)),
  endurance(light: Color(0xFF1BAF7A), dark: Color(0xFF199E70)),
  cardio(light: Color(0xFFEB6834), dark: Color(0xFFD95926));

  new({required this.light, required this.dark});

  final Color light;
  final Color dark;

  Color of(Brightness brightness) {
    return switch (brightness) {
      .dark => dark,
      .light => light,
    };
  }
}

/// What one exercise's numbers are read in: its own unit override (null for the
/// user's default) and its category, which puts a carry's distance in metres or
/// yards where a run's is in km or miles.
typedef ChartScale = ({MeasurementUnit? unit, Category? category});

/// Per-dimension presentation for [ChartPreferenceType] charts: the display
/// label, the y-value converter (unit-aware), the left-axis formatter and the
/// training-quality color.
///
/// Single source of truth shared by the profile dashboard and the per-exercise
/// chart page, so adding a dimension only needs updating here.
extension ChartDimension on ChartPreferenceType {
  String label(BuildContext context) {
    final l = L.of(context);
    return switch (this) {
      .maxConsecutiveReps => l.maxRepsInSet,
      .topSetWeight => l.topSetWeight,
      .estimatedOneRepMax => l.estimatedOneRepMax,
      .totalVolume => l.totalVolume,
      .averageWorkingWeight => l.averageWorkingWeight,
      .assistanceWeight => l.assistanceWeight,
      .totalReps => l.totalReps,
      .cardioDistance => l.cardioDistance,
      .cardioDuration => l.cardioDuration,
      .averagePace => l.averagePace,
      .totalTimeUnderTension => l.totalTimeUnderTension,
    };
  }

  /// Maps the raw stored metric to the value shown on the axis, honoring the
  /// user's unit settings. [unit] overrides the default for a specific exercise,
  /// and [category] is that exercise's: a carry's distance reads in metres or
  /// yards (see [Preferences.shortDistance]).
  double Function(num) converter(Preferences settings, {MeasurementUnit? unit, Category? category}) {
    double weight(num v) => settings.weightValue(v, unit: unit);
    double distance(num v) {
      if (_isShort(category)) return settings.shortDistanceValue(v, unit: unit);
      return settings.distanceValue(v, unit: unit);
    }

    double asIs(num v) => v.toDouble();
    return switch (this) {
      .topSetWeight => weight,
      .estimatedOneRepMax => weight,
      .totalVolume => weight,
      .averageWorkingWeight => weight,
      .assistanceWeight => weight,
      .cardioDistance => distance,
      .maxConsecutiveReps => asIs,
      .totalReps => asIs,
      .cardioDuration => asIs,
      .averagePace => asIs,
      .totalTimeUnderTension => asIs,
    };
  }

  /// The inverse of [converter]: takes a number the user typed in their own
  /// units and returns it in the metric the app stores, the same direction
  /// `set_item.dart` converts on input. Goal targets go through here so a
  /// target typed as `225 lb` is stored as kilograms like everything else, and
  /// one typed as `30 m` on a carry as kilometres.
  double storedValue(Preferences settings, double value, {MeasurementUnit? unit, Category? category}) {
    double weight() {
      return switch (unit ?? settings.weightUnit) {
        .imperial => value.asKilograms,
        .metric => value,
      };
    }

    double distance() {
      if (_isShort(category)) return settings.shortDistanceStored(value, unit: unit);
      return switch (unit ?? settings.distanceUnit) {
        .imperial => value.asKilometers,
        .metric => value,
      };
    }

    return switch (this) {
      .topSetWeight => weight(),
      .estimatedOneRepMax => weight(),
      .totalVolume => weight(),
      .averageWorkingWeight => weight(),
      .assistanceWeight => weight(),
      .cardioDistance => distance(),
      .maxConsecutiveReps => value,
      .totalReps => value,
      .cardioDuration => value,
      .averagePace => value,
      .totalTimeUnderTension => value,
    };
  }

  /// What a field accepting a value of this dimension will let through.
  ///
  /// Durations are typed right-to-left as `mm:ss`; counts are whole; everything
  /// else takes a decimal. Paired with [parseTyped], which is its inverse.
  List<TextInputFormatter> get formatters {
    if (isDuration) return [TimeFormatter()];
    return switch (this) {
      .maxConsecutiveReps ||
      .totalReps => [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)],
      _ => [const NDigitFloatingPointFormatter(), FilteringTextInputFormatter.singleLineFormatter],
    };
  }

  /// Reads back what [formatters] allowed, in the unit the field displays —
  /// still the user's, so [storedValue] converts afterwards. Null when the text
  /// does not describe a usable value.
  ///
  /// A duration is seconds behind `mm:ss`, which is why this cannot just be
  /// `double.tryParse` at the call site.
  double? parseTyped(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    if (isDuration) return parseDuration(trimmed)?.toDouble();
    return double.tryParse(trimmed.replaceAll(',', '.'));
  }

  /// Whether this dimension reads in metres or yards for an exercise of
  /// [category] — its distance, on the scale the category reads distance on.
  bool _isShort(Category? category) {
    if (this != .cardioDistance) return false;
    return switch (category?.distanceScale) {
      .short => true,
      .long || null => false,
    };
  }

  Widget Function(double y) leftLabel(TextStyle? style) {
    // To a tenth, or the clock. No two ticks read the same only because the
    // chart is also given [yPrecision]: a chart built without it can repeat.
    return (double y) => Text(isDuration ? _formatDuration(y.round()) : axisNumber(y), style: style);
  }

  /// Tooltip formatter for durations; `null` falls back to the chart's default
  /// numeric tooltip.
  String Function(double y)? get tooltip {
    return isDuration ? (y) => _formatDuration(y.round()) : null;
  }

  /// Preferred axis tick steps for [HistoryChart]: time dimensions snap to
  /// conventional 15s/30s/1m/5m/… marks; the rest use generic nice numbers.
  List<double>? get yStepCandidates {
    return isDuration ? const [15.0, 30.0, 60.0, 120.0, 300.0, 600.0, 900.0, 1800.0, 3600.0] : null;
  }

  /// The smallest difference [leftLabel] tells apart, for the chart's axis:
  /// a whole second, a tenth of anything else (a week's mean of reps is a
  /// fraction, and is labelled as one). Two values closer than it read as
  /// one, and are drawn as one (#824).
  double get yPrecision {
    return switch (this) {
      .cardioDuration || .totalTimeUnderTension => 1,
      .topSetWeight ||
      .estimatedOneRepMax ||
      .averageWorkingWeight ||
      .assistanceWeight ||
      .totalVolume ||
      .totalReps ||
      .maxConsecutiveReps ||
      .cardioDistance ||
      .averagePace => .1,
    };
  }

  _ChartFamily get _family {
    return switch (this) {
      .topSetWeight || .estimatedOneRepMax || .averageWorkingWeight || .assistanceWeight => .strength,
      .totalVolume || .totalReps => .volume,
      .maxConsecutiveReps => .endurance,
      .cardioDistance || .cardioDuration || .averagePace || .totalTimeUnderTension => .cardio,
    };
  }

  /// The training-quality color for this dimension, themed for light/dark.
  Color color(BuildContext context) => _family.of(Theme.of(context).brightness);

  /// The y-axis unit shown in the title, for the dimensions whose raw number is
  /// ambiguous (weight and distance depend on the user's unit setting). Reps and
  /// times are self-evident, so they carry no suffix.
  String? unitLabel(BuildContext context, Preferences settings, {MeasurementUnit? unit, Category? category}) {
    final l = L.of(context);
    if (_isShort(category)) {
      return switch (unit ?? settings.distanceUnit) {
        .imperial => l.yardsShort,
        .metric => l.metresShort,
      };
    }
    return switch (this) {
      .topSetWeight ||
      .estimatedOneRepMax ||
      .totalVolume ||
      .averageWorkingWeight ||
      .assistanceWeight => switch (unit ?? settings.weightUnit) {
        .imperial => l.lbs,
        .metric => l.kg,
      },
      .cardioDistance => switch (unit ?? settings.distanceUnit) {
        .imperial => l.milesPlural,
        .metric => l.km,
      },
      _ => null,
    };
  }

  /// Chart title with its unit appended where one applies, e.g.
  /// "Top set weight · kg" / "Distance · mi".
  String title(BuildContext context, Preferences settings, {MeasurementUnit? unit, Category? category}) {
    return switch (unitLabel(context, settings, unit: unit, category: category)) {
      String u => '${label(context)} · $u',
      null => label(context),
    };
  }
}

String _formatDuration(int totalSeconds) {
  final d = Duration(seconds: totalSeconds);
  String pad(int n) => n.toString().padLeft(2, '0');
  final minutes = pad(d.inMinutes.remainder(60));
  final seconds = pad(d.inSeconds.remainder(60));
  return d.inHours > 0 ? '${pad(d.inHours)}:$minutes:$seconds' : '$minutes:$seconds';
}

/// Presentation for the training-wide charts (#137), as [ChartDimension] is
/// for an exercise's: the copy, the scale, the axis and the colour.
extension TrainingDimension on TrainingMetric {
  String label(BuildContext context) {
    final l = L.of(context);
    return switch (this) {
      .volume => l.chartTrainingVolume,
      .sets => l.chartTrainingSets,
      .duration => l.chartTrainingDuration,
    };
  }

  /// The label with the unit its numbers are in: volume in the user's weight
  /// unit, duration in minutes.
  String title(BuildContext context, Preferences settings) {
    final l = L.of(context);
    final weight = switch (settings.weightUnit) {
      .imperial => l.lbs,
      .metric => l.kg,
    };
    return switch (this) {
      .volume => '${label(context)} · $weight',
      .sets => label(context),
      .duration => '${label(context)} · ${l.min}',
    };
  }

  /// Stored kilograms into the user's unit; stored seconds into minutes.
  double Function(num) converter(Preferences settings) {
    return switch (this) {
      .volume => (v) => settings.weightValue(v),
      .sets => (v) => v.toDouble(),
      .duration => (v) => v / 60,
    };
  }

  /// A week's volume runs to five figures, which would not fit the axis
  /// gutter written out: it is shortened the locale's way (25K, 25 тыс.).
  Widget Function(double y) leftLabel(BuildContext context, TextStyle? style) {
    final compact = NumberFormat.compact(locale: Localizations.localeOf(context).toString());
    return (y) => Text(compact.format(y), style: style);
  }

  String Function(double y) tooltip(BuildContext context) {
    final whole = NumberFormat.decimalPattern(Localizations.localeOf(context).toString())..maximumFractionDigits = 0;
    return whole.format;
  }

  /// How many figures [leftLabel] keeps: the compact form's three. The
  /// smallest difference it shows grows with the number, so the chart is
  /// told the figures and not one fixed step (#841).
  int get ySignificantDigits => 3;

  /// The smallest difference that means anything on the axis, whatever the
  /// figures could show: a set is whole, so twelve sets to thirteen never
  /// gets a gridline at 12.2. Weight and minutes are left to the figures.
  double get yPrecision {
    return switch (this) {
      .sets => 1,
      .volume || .duration => 0,
    };
  }

  /// Minutes snap to the marks a clock has; counts and weights take the
  /// chart's own nice numbers.
  List<double>? get yStepCandidates {
    return switch (this) {
      .duration => const [5.0, 10.0, 15.0, 20.0, 30.0, 45.0, 60.0, 90.0, 120.0],
      .volume || .sets => null,
    };
  }

  Color color(BuildContext context) {
    final family = switch (this) {
      .volume || .sets => _ChartFamily.volume,
      .duration => _ChartFamily.endurance,
    };
    return family.of(Theme.of(context).brightness);
  }
}

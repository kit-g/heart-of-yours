part of 'body.dart';

const _poundsPerKilogram = 2.20462262185;
const _centimetresPerInch = 2.54;

/// What a body field is called, what it is counted in where the person reads
/// it, and how its stored number reads there: copy, so it lives here (see
/// `docs/style.md`).
extension BodyFieldCopy on BodyField {
  String label(L l) {
    return switch (this) {
      KnownField(:final metric) => metric.label(l),
      CustomField(:final name) => name,
    };
  }

  /// The unit beside a number, in the person's own system.
  String unit(L l, Preferences preferences) {
    return switch ((this, measure)) {
      (_, .mass) => switch (preferences.weightUnit) {
        .imperial => l.lbs,
        .metric => l.kg,
      },
      (_, .length) => switch (preferences.distanceUnit) {
        .imperial => l.bodyInches,
        .metric => l.bodyCentimetres,
      },
      (_, .energy) => l.healthKilocalories,
      (_, .grams) => l.bodyGrams,
      (CustomField(:final unit), _) => unit ?? '',
      (KnownField(), .count) => '',
    };
  }

  /// [stored] as the person reads it.
  double shown(double stored, Preferences preferences) {
    return switch (measure) {
      .mass => switch (preferences.weightUnit) {
        .imperial => stored * _poundsPerKilogram,
        .metric => stored,
      },
      .length => switch (preferences.distanceUnit) {
        .imperial => stored / _centimetresPerInch,
        .metric => stored,
      },
      .energy || .grams || .count => stored,
    };
  }

  /// A number as typed, in the unit the person reads, as stored.
  double stored(double shown, Preferences preferences) {
    return switch (measure) {
      .mass => switch (preferences.weightUnit) {
        .imperial => shown / _poundsPerKilogram,
        .metric => shown,
      },
      .length => switch (preferences.distanceUnit) {
        .imperial => shown * _centimetresPerInch,
        .metric => shown,
      },
      .energy || .grams || .count => shown,
    };
  }

  /// [stored] as it reads, to one decimal at most, with no unit.
  String number(double stored, Preferences preferences, L l) {
    final value = shown(stored, preferences);
    return NumberFormat.decimalPatternDigits(
      locale: l.localeName,
      decimalDigits: switch (measure) {
        .energy => 0,
        .mass || .length || .grams || .count => 1,
      },
    ).format(value).replaceAll(RegExp(r'[.,]0$'), '');
  }

  /// [stored] with its unit.
  String format(double stored, Preferences preferences, L l) {
    return switch (unit(l, preferences)) {
      '' => number(stored, preferences, l),
      final unit => '${number(stored, preferences, l)} $unit',
    };
  }
}

extension on BodyMetric {
  String label(L l) {
    return switch (this) {
      .bodyWeight => l.bodyWeight,
      .waist => l.bodyWaist,
      .hips => l.bodyHips,
      .chest => l.bodyChest,
      .arm => l.bodyArm,
      .thigh => l.bodyThigh,
      .calf => l.bodyCalf,
      .neck => l.bodyNeck,
      .calories => l.bodyCalories,
      .protein => l.bodyProtein,
      .carbs => l.bodyCarbs,
      .fat => l.bodyFat,
      .activeEnergy => l.bodyActiveEnergy,
    };
  }
}

/// The groups the Body page lists, each with the form that logs them.
enum BodyGroup {
  weight([.bodyWeight]),
  measurements(BodyMetric.measurements),
  food(BodyMetric.nutrition),
  spent([.activeEnergy]);

  final List<BodyMetric> metrics;

  new(this.metrics);

  List<BodyField> get fields => [for (final metric in metrics) KnownField(metric)];

  String title(L l) {
    return switch (this) {
      weight => l.bodyWeight,
      measurements => l.bodyMeasurements,
      food => l.bodyFood,
      spent => l.bodyActiveEnergy,
    };
  }

  /// What the add button beside the group says to a screen reader.
  String logLabel(L l) {
    return switch (this) {
      weight => l.bodyLogWeight,
      measurements => l.bodyLogMeasurements,
      food => l.bodyLogFood,
      spent => l.bodyLogSpent,
    };
  }

  IconData get icon {
    return switch (this) {
      weight => Icons.monitor_weight_outlined,
      measurements => Icons.straighten_rounded,
      food => Icons.restaurant_rounded,
      spent => Icons.local_fire_department_outlined,
    };
  }
}

/// How old a reading is, from the person's today.
String bodyAge(L l, DateTime day, {DateTime? today}) {
  final now = today ?? DateTime.now();
  final days = DateTime(now.year, now.month, now.day).difference(DateTime(day.year, day.month, day.day)).inDays;
  return switch (days) {
    <= 0 => l.bodyAgeToday,
    1 => l.bodyAgeYesterday,
    _ => l.bodyAgeDays(days),
  };
}

/// Where a starting value came from, by the platform's own store.
String bodyFromHealth(L l, TargetPlatform platform, DateTime day) {
  final age = bodyAge(l, day);
  return switch (platform) {
    .android => l.bodyFromHealthConnect(age),
    _ => l.bodyFromAppleHealth(age),
  };
}

/// A day as the Body pages say it.
String bodyDayLabel(L l, DateTime day) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  return switch (today.difference(DateTime(day.year, day.month, day.day)).inDays) {
    0 => l.bodyToday,
    1 => l.bodyYesterday,
    _ when day.year == now.year => DateFormat.MMMd(l.localeName).format(day),
    _ => DateFormat.yMMMd(l.localeName).format(day),
  };
}

/// Whether the health store holds a weighing: the moment that marks someone
/// who tracks their body, where Body is offered. Listens.
bool bodyWeighed(BuildContext context) => context.select<Health, bool>((health) => health[.bodyMass].isNotEmpty);

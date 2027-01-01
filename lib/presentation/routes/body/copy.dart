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

  /// How many decimals it reads to: none for energy, one for the rest.
  int get _digits {
    return switch (measure) {
      .energy => 0,
      .mass || .length || .grams || .count => 1,
    };
  }

  /// Whether it is typed in thousands, grouped as the locale groups them:
  /// energy and counts can reach them; a weight or a length never does, and
  /// a comma in one is its decimal mark.
  bool get _grouped {
    return switch (measure) {
      .energy || .count => true,
      .mass || .length || .grams => false,
    };
  }

  /// Whether [stored] reads as nothing, to the places it is shown to.
  bool _readsAsNone(double stored, Preferences preferences) {
    return shown(stored, preferences).abs() < .5 / math.pow(10, _digits);
  }

  /// [stored] as it reads, to one decimal at most, with no unit.
  String number(double stored, Preferences preferences, L l) {
    final value = shown(stored, preferences);
    return NumberFormat.decimalPatternDigits(
      locale: l.localeName,
      decimalDigits: _digits,
    ).format(value).replaceAll(RegExp(r'[.,]0$'), '');
  }

  /// [stored] as a form starts it, to be typed over: never grouped, so
  /// [_parseBodyNumber] reads it back, with the locale's own decimal mark.
  String input(double stored, Preferences preferences, L l) {
    final written = shown(stored, preferences).toStringAsFixed(_digits).replaceAll(RegExp(r'\.0$'), '');
    final mark = NumberFormat.decimalPattern(l.localeName).symbols.DECIMAL_SEP;
    return written.replaceAll('.', mark);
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
enum _BodyGroup {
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

/// Calendar days from [from] to [to], by their dates alone: in UTC, where
/// every day is 24 hours, so a clock change never moves the count.
int _bodyDaysBetween(DateTime from, DateTime to) {
  return DateTime.utc(to.year, to.month, to.day).difference(DateTime.utc(from.year, from.month, from.day)).inDays;
}

/// How old a reading is, from the person's today.
String _bodyAge(L l, DateTime day, {DateTime? today}) {
  final days = _bodyDaysBetween(day, today ?? clock.now());
  return switch (days) {
    <= 0 => l.bodyAgeToday,
    1 => l.bodyAgeYesterday,
    _ => l.bodyAgeDays(days),
  };
}

/// Where a starting value came from, by the platform's own store.
String _bodyFromHealth(L l, TargetPlatform platform, DateTime day) {
  final age = _bodyAge(l, day);
  return switch (platform) {
    .android => l.bodyFromHealthConnect(age),
    _ => l.bodyFromAppleHealth(age),
  };
}

/// A day as the Body pages say it.
String _bodyDayLabel(L l, DateTime day) {
  final now = clock.now();
  return switch (_bodyDaysBetween(day, now)) {
    0 => l.bodyToday,
    1 => l.bodyYesterday,
    _ when day.year == now.year => DateFormat.MMMd(l.localeName).format(day),
    _ => DateFormat.yMMMd(l.localeName).format(day),
  };
}

/// Whether the health store holds a weighing: the moment that marks someone
/// who tracks their body, where Body is offered. Listens.
bool bodyWeighed(BuildContext context) => context.select<Health, bool>((health) => health[.bodyMass].isNotEmpty);

/// Where [current] stands against [goal], in the field's stored unit: null
/// once reached, as near as the unit shown tells. A state, like a weight, goes
/// the way it lies from [start] (down for one to lose, up for one to gain),
/// and what is [_BodyGoalStanding.toGo] is still to cover. A day's total goes
/// up each day, whatever an earlier day said: a floor, like protein, has what
/// is still to go; a ceiling, like calories eaten, has what is [left] under
/// it, or what went [over].
({_BodyGoalStanding standing, double by})? _bodyGoalStanding(
  BodyGoal goal,
  double current,
  Preferences preferences, {
  double? start,
}) {
  bool none(double by) => by <= 0 || goal.field._readsAsNone(by, preferences);
  if (_ceilingField(goal.field)) {
    final under = goal.target - current;
    return switch ((none(under), none(-under))) {
      (false, _) => (standing: .left, by: under),
      (true, false) => (standing: .over, by: -under),
      (true, true) => null,
    };
  }
  final down = switch (_dailyField(goal.field)) {
    true => false,
    // the way from where it started; from where it stands, when it started
    // on the target itself
    false => switch (start ?? current) {
      final from when from == goal.target => current > goal.target,
      final from => from > goal.target,
    },
  };
  final left = switch (down) {
    true => current - goal.target,
    false => goal.target - current,
  };
  return switch (none(left)) {
    true => null,
    false => (standing: .toGo, by: left),
  };
}

/// How a goal not reached stands.
enum _BodyGoalStanding { toGo, left, over }

/// Whether [field]'s goal is a day's most, not its least: what is eaten of
/// calories, carbs and fat. Derived from the metric, never stored.
bool _ceilingField(BodyField field) => switch (field) {
  KnownField(:final metric) => switch (metric) {
    .calories || .carbs || .fat => true,
    .protein || .activeEnergy || .bodyWeight || .waist || .hips || .chest || .arm || .thigh || .calf || .neck => false,
  },
  CustomField() => false,
};

/// Whether Body is there at all: on, for an account, on a device that can keep
/// the keys its numbers are sealed under. The one rule its ways in read.
bool bodyRuns(BuildContext context, {bool listen = false}) {
  final preferences = Provider.of<Preferences>(context, listen: listen);
  final auth = Provider.of<Auth>(context, listen: listen);
  // an account's keys: a user, not an anonymous one
  return preferences.isOn(.body) && auth.user != null && !auth.isAnonymous && DeviceKeys.of(context).supported;
}

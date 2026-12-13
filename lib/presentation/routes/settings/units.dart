part of 'settings.dart';

/// Weight, distance and the first day of the week: a section of the list in
/// one column, a page of its own beside it (#897).
class const _UnitsControls() extends StatelessWidget with HasHaptic {
  @override
  Widget build(BuildContext context) {
    final L(:distanceUnit, :firstWeekday, :imperial, :metric, :weightUnit) = L.of(context);
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        // Preferences loads from disk without being awaited at startup, and
        // its unit fields are `late` — reading one before
        // [Preferences.isInitialized] throws (same hazard as goals/row.dart),
        // so both pickers hold back until it lands; the Selector brings us
        // straight back when it does.
        Padding(
          padding: const .symmetric(horizontal: 16.0),
          child: Selector<Preferences, MeasurementUnit?>(
            selector: (_, provider) => switch (provider.isInitialized) {
              true => provider.weightUnit,
              false => null,
            },
            builder: (_, weight, _) {
              return switch (weight) {
                null => const SizedBox.shrink(),
                MeasurementUnit value => FixedLengthSettingPicker<MeasurementUnit>(
                  title: weightUnit,
                  value: value,
                  onValueChanged: (unit) {
                    buzz();
                    if (unit != null) {
                      Preferences.of(context).setWeightUnit(unit);
                    }
                  },
                  labels: {
                    .imperial: imperial,
                    .metric: metric,
                  },
                ),
              };
            },
          ),
        ),
        Padding(
          padding: const .symmetric(horizontal: 16.0),
          child: Selector<Preferences, MeasurementUnit?>(
            selector: (_, provider) => switch (provider.isInitialized) {
              true => provider.distanceUnit,
              false => null,
            },
            builder: (_, distance, _) {
              return switch (distance) {
                null => const SizedBox.shrink(),
                MeasurementUnit value => FixedLengthSettingPicker<MeasurementUnit>(
                  title: distanceUnit,
                  value: value,
                  onValueChanged: (unit) {
                    buzz();
                    if (unit != null) {
                      Preferences.of(context).setDistanceUnit(unit);
                    }
                  },
                  labels: {
                    .imperial: imperial,
                    .metric: metric,
                  },
                ),
              };
            },
          ),
        ),
        // Not a unit, but the same kind of regional convention, and the same
        // rule: the locale's until the user picks (#339).
        Padding(
          padding: const .symmetric(horizontal: 16.0),
          child: Selector<Preferences, int?>(
            selector: (_, provider) => switch (provider.isInitialized) {
              true => provider.firstWeekday,
              false => null,
            },
            builder: (context, first, _) {
              return switch (first) {
                null => const SizedBox.shrink(),
                int value => FixedLengthSettingPicker<int>(
                  title: firstWeekday,
                  value: value,
                  onValueChanged: (day) {
                    buzz();
                    if (day != null) {
                      Preferences.of(context).setFirstWeekday(day);
                    }
                  },
                  // its short name on the segment, the whole name read out
                  labels: {
                    for (final day in _weekStarts(value)) day: _weekday(context, day, DateFormat.E),
                  },
                  spoken: {
                    for (final day in _weekStarts(value)) day: _weekday(context, day, DateFormat.EEEE),
                  },
                ),
              };
            },
          ),
        ),
      ],
    );
  }
}

/// Units beside the list (#897).
class const UnitsPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return _SettingsSubpage(
      key: AppKeys.unitsPage,
      title: L.of(context).units,
      children: const [_UnitsControls()],
    );
  }
}

/// Health beside the list (#897): the block one column shows under Units,
/// under its own title instead of its header.
class const HealthSettingsPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return _SettingsSubpage(
      key: AppKeys.healthPage,
      title: L.of(context).health,
      children: const [HealthSettings(titled: false)],
    );
  }
}

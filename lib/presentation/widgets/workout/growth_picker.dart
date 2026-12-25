part of 'workout_detail.dart';

/// How a program's exercise grows, picked on the program's page (#765): the
/// rules a person can set with one number, the step, and for the effort rule
/// where the effort asked comes from.

/// What the picker hands back: the rule, null for "As written", and whether
/// it is the exercise's in every session it is in.
typedef GrowthPick = ({GrowthRule? rule, bool everywhere});

/// The rules the picker offers, in its order.
enum _Kind { asWritten, everySession, rangeTopped, effort, moreReps, longer }

/// What a kind's step is a number of, which a step carries across.
extension on _Kind? {
  BaseMeasure? get measure => switch (this) {
    null || _Kind.asWritten => null,
    _Kind.everySession || _Kind.rangeTopped || _Kind.effort => .weight,
    _Kind.moreReps => .reps,
    _Kind.longer => .length,
  };
}

/// A rule picked in the sheet, being shaped there.
///
/// [kind] is null while a library program's rule stands as it came: none of
/// the five is picked until one is.
///
/// [top] is where a more-reps rule stops, null for nowhere.
typedef _Draft = ({_Kind? kind, num? step, List<num> rir, bool byWeek, int? top, bool everywhere});

/// [draft] with what is given changed; [top] a function, as null is a top.
_Draft _changed(
  _Draft draft, {
  _Kind? kind,
  num? step,
  List<num>? rir,
  bool? byWeek,
  int? Function()? top,
  bool? everywhere,
}) {
  return (
    kind: kind ?? draft.kind,
    step: step ?? draft.step,
    rir: rir ?? draft.rir,
    byWeek: byWeek ?? draft.byWeek,
    top: switch (top) {
      final int? Function() top => top(),
      null => draft.top,
    },
    everywhere: everywhere ?? draft.everywhere,
  );
}

/// The rule [exercise] grows by in words, as the program's page says it. On
/// assisted work, whose weight is help, a step takes help away
/// (heart-api#563), and the words say so.
String ruleLine(BuildContext context, Exercise exercise, GrowthRule? rule) {
  final copy = L.of(context);
  final measure = GrowthMeasure.of(context, exercise, rule);
  final assisted = exercise.category == .assistedBodyWeight;
  return switch (rule) {
    null || NoGrowth() => copy.ruleAsWritten,
    AddWeight(:final step) when assisted => copy.ruleAddWeightAssisted(measure.format(step)),
    AddWeight(:final step) => copy.ruleAddWeight(measure.format(step)),
    Ladder(:final top) => copy.ruleLadder(top),
    RangeThenWeight(:final step) when assisted => copy.ruleRangeThenWeightAssisted(measure.format(step)),
    RangeThenWeight(:final step) => copy.ruleRangeThenWeight(measure.format(step)),
    EffortThenWeight(:final step) when assisted => copy.ruleEffortThenWeightAssisted(measure.format(step)),
    EffortThenWeight(:final step) => copy.ruleEffortThenWeight(measure.format(step)),
    MoreReps(:final step) => copy.ruleMoreReps(step),
    Longer(:final step) => copy.ruleLonger(measure.format(step)),
    ShareOfMax(:final step) => copy.ruleShareOfMax(measure.format(step)),
    Stages(:final stages, :final step) => copy.ruleStages(
      stages.map((stage) => stage.scheme).join(' → '),
      measure.format(step),
    ),
  };
}

/// What a rule says under its line: the effort an effort rule asks by week,
/// "Reps in reserve by week: 3, 2, 1, 0", or where a more-reps rule stops,
/// "Stops at 12 reps". Null for any other rule, and for one that says
/// neither.
String? ruleDetailLine(BuildContext context, GrowthRule? rule) {
  return switch (rule) {
    EffortThenWeight(:final rir) when rir.isNotEmpty => L.of(context).growRuleByWeek(rir.map(_reserveText).join(', ')),
    MoreReps(:final int top) => L.of(context).ruleMoreRepsTop(top),
    _ => null,
  };
}

String _reserveText(num rir) => NumberFormat('#.#').format(rir);

/// Whether a [Longer] rule picked for [entry] grows its sets' distance rather
/// than their time: as its occurrence's first set in [sessions] reads, else a
/// carry's.
bool growsDistanceIn(Iterable<Template> sessions, GrowthEntry entry) {
  final occurrence = sessions.expand((session) => session).where((each) => each.id == entry.slot).firstOrNull;
  return switch (occurrence?.firstOrNull) {
    final ExerciseSet set => longerGrowsDistance(set),
    null => entry.exercise.category == .weightedDistance,
  };
}

/// Asks how [exercise] grows, from [rule], its rule now. [elsewhere] names
/// the program's other sessions it is in, which "Also in" offers, and
/// [everywhere] is where the rule is kept now. [base] is the weight it grows
/// from, said under the title. [forClient] is a coach picking for a
/// client, whose ratings are theirs to turn on, and [fixed] the measure
/// their base is kept in, which the coach's pick can't change. [distance] is whether a
/// [Longer] rule would grow the sets' distance, not their time. Null when the
/// sheet was closed on the rule it opened with.
Future<GrowthPick?> showGrowthPicker(
  BuildContext context, {
  required Exercise exercise,
  required GrowthRule? rule,
  required List<String> elsewhere,
  required bool everywhere,
  num? base,
  bool forClient = false,
  bool distance = false,
  BaseMeasure? fixed,
}) {
  return showModalBottomSheet<GrowthPick>(
    context: context,
    useRootNavigator: true,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: dialogWidth),
    builder: (_) => _GrowthPicker(
      exercise: exercise,
      rule: rule,
      elsewhere: elsewhere,
      everywhere: everywhere,
      base: base,
      forClient: forClient,
      distance: distance,
      fixed: fixed,
    ),
  );
}

class _GrowthPicker extends StatefulWidget {
  final Exercise exercise;
  final GrowthRule? rule;
  final List<String> elsewhere;
  final bool everywhere;
  final num? base;
  final bool forClient;
  final bool distance;

  /// The measure a coach can't move a client's exercise off: their base is
  /// kept in it, and only their app can start it over in another.
  final BaseMeasure? fixed;

  const new({
    required this.exercise,
    required this.rule,
    required this.elsewhere,
    required this.everywhere,
    required this.base,
    required this.forClient,
    required this.distance,
    required this.fixed,
  });

  @override
  State<_GrowthPicker> createState() => _GrowthPickerState();
}

class _GrowthPickerState extends State<_GrowthPicker> {
  late final _draft = ValueNotifier<_Draft>(_opened());

  /// What the sheet opens on: the rule as it is, when it is one of the five;
  /// else none of them, with the rule said above them.
  _Draft _opened() {
    final (_Kind?, num?) opened = switch (widget.rule) {
      null || NoGrowth() => (.asWritten, null),
      AddWeight(:final step) => (.everySession, step),
      RangeThenWeight(:final step) => (.rangeTopped, step),
      EffortThenWeight(:final step) => (.effort, step),
      Longer(:final step) => (.longer, step),
      MoreReps(:final step) => (.moreReps, step),
      ShareOfMax() || Stages() || Ladder() => (null, null),
    };
    final (kind, step) = opened;
    final rir = switch (widget.rule) {
      EffortThenWeight(:final rir) => rir,
      _ => const <num>[],
    };
    return (
      kind: kind,
      step: step,
      rir: rir.isEmpty ? const [3, 2, 1, 0] : rir,
      byWeek: switch (widget.rule) {
        EffortThenWeight(:final rir) => rir.isNotEmpty,
        _ => true,
      },
      top: switch (widget.rule) {
        MoreReps(:final top) => top,
        _ => null,
      },
      everywhere: widget.everywhere,
    );
  }

  /// Whether the rule now is one only a library program brings.
  bool get _fromLibrary => switch (widget.rule) {
    ShareOfMax() || Stages() || Ladder() => true,
    _ => false,
  };

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final copy = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final muted = textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant);
    final exercise = widget.exercise;
    final steps = _Steps.of(context, exercise, distance: widget.distance);

    return SafeArea(
      child: ValueListenableBuilder<_Draft>(
        valueListenable: _draft,
        builder: (context, draft, _) {
          final ThemeData(:colorScheme) = Theme.of(context);
          return Column(
            key: WorkoutDetailKeys.growthPicker,
            mainAxisSize: .min,
            crossAxisAlignment: .stretch,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: .stretch,
                    mainAxisSize: .min,
                    children: [
                      Padding(
                        padding: const .fromLTRB(16, 0, 16, 8),
                        child: Column(
                          crossAxisAlignment: .start,
                          spacing: 2,
                          children: [
                            Text(copy.growPickerTitle(exercise.name), style: textTheme.titleLarge),
                            if (widget.base case final num base)
                              Text(baseLine(context, exercise, widget.rule, base), style: muted),
                            if (_fromLibrary)
                              Text(copy.growLibraryRule(ruleLine(context, exercise, widget.rule)), style: muted),
                          ],
                        ),
                      ),
                      for (final kind in _Kind.values) ...[
                        _kindTile(context, kind, draft, steps),
                        if (kind == draft.kind && kind != .asWritten)
                          _Shaping(
                            draft: draft,
                            steps: steps,
                            exercise: exercise,
                            forClient: widget.forClient,
                            onChanged: (next) => _draft.value = next,
                          ),
                      ],
                    ],
                  ),
                ),
              ),
              // where it applies and the way out, always in reach
              DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: colorScheme.outlineVariant, width: .5)),
                ),
                child: Padding(
                  padding: const .fromLTRB(0, 8, 16, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: switch (widget.elsewhere) {
                          [] => const SizedBox.shrink(),
                          final elsewhere => CheckboxListTile.adaptive(
                            key: WorkoutDetailKeys.growthEverywhere,
                            value: draft.everywhere,
                            controlAffinity: .leading,
                            title: Text(copy.growAlsoIn(elsewhere.join(', '))),
                            onChanged: (on) => _draft.value = _changed(draft, everywhere: on),
                          ),
                        },
                      ),
                      PrimaryButton.shrunk(
                        key: WorkoutDetailKeys.growthDone,
                        hitHeight: kMinInteractiveDimension,
                        onPressed: () => _done(context, draft, steps),
                        child: Text(copy.stopwatchDone),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _kindTile(BuildContext context, _Kind kind, _Draft draft, _Steps steps) {
    final copy = L.of(context);
    final ThemeData(:colorScheme) = Theme.of(context);
    final category = widget.exercise.category;
    // assisted work's weight is help: a step takes it away (heart-api#563)
    final assisted = category == .assistedBodyWeight;
    final (title, hint) = switch (kind) {
      .asWritten => (
        copy.ruleAsWritten,
        switch (category) {
          .assistedBodyWeight => copy.growAsWrittenAssisted,
          .barbell || .dumbbell || .machine || .weightedBodyWeight => copy.growAsWrittenWeight,
          .repsOnly || .cardio || .duration || .weightedDistance || .weightedDuration => copy.growAsWrittenSets,
        },
      ),
      .everySession => (assisted ? copy.growEverySessionAssisted : copy.growEverySession, copy.growEverySessionHint),
      .rangeTopped => (assisted ? copy.growRangeToppedAssisted : copy.growRangeTopped, copy.growRangeToppedHint),
      .effort => (assisted ? copy.growEffortAssisted : copy.growEffort, copy.growEffortHint),
      .moreReps => (copy.growMoreReps, copy.growMoreRepsHint),
      .longer => (copy.growLonger, copy.growLongerHint),
    };
    // a rule that can't move the exercise is greyed, with why (#765); so is
    // one a coach can't move a client's base onto
    final refusal = switch (widget.fixed) {
      final BaseMeasure fixed when kind.measure != null && kind.measure != fixed => copy.growClientMeasure,
      _ => _refusal(copy, kind, category),
    };
    final picked = draft.kind == kind;

    return ListTile(
      key: WorkoutDetailKeys.growthKind(kind.name),
      enabled: refusal == null,
      selected: picked,
      selectedTileColor: colorScheme.surfaceContainerHighest,
      title: Text(title),
      subtitle: Text(refusal ?? hint),
      trailing: switch (picked) {
        true => const Icon(Icons.check_rounded),
        false => null,
      },
      onTap: () => _draft.value = (
        kind: kind,
        // a weight's step carries across the weight rules; a length's and a
        // number of reps' are their own
        step: switch ((draft.step, draft.kind.measure == kind.measure)) {
          (final num step, true) when draft.kind != .asWritten => step,
          _ => switch (kind) {
            .asWritten => null,
            .longer => steps.lengthDefault,
            .moreReps => _Steps.reps.first,
            .everySession || .rangeTopped || .effort => steps.weightDefault,
          },
        },
        rir: draft.rir,
        byWeek: draft.byWeek,
        top: draft.top,
        everywhere: draft.everywhere,
      ),
    );
  }

  /// Why [kind] can't move an exercise of [category]; null when it can.
  String? _refusal(L copy, _Kind kind, Category category) {
    return switch (kind) {
      .asWritten => null,
      // on assisted work a step takes help away (heart-api#563)
      .everySession || .rangeTopped || .effort => switch (category) {
        .barbell || .dumbbell || .machine || .weightedBodyWeight || .assistedBodyWeight => null,
        .repsOnly || .cardio || .duration || .weightedDistance || .weightedDuration => copy.growNeedsWeightReps,
      },
      // whatever logs reps, reps alone above all (heart-api#562)
      .moreReps => switch (category) {
        .repsOnly || .barbell || .dumbbell || .machine || .weightedBodyWeight || .assistedBodyWeight => null,
        .cardio || .duration || .weightedDistance || .weightedDuration => copy.growNeedsReps,
      },
      .longer => switch (category) {
        .cardio || .duration || .weightedDuration || .weightedDistance => null,
        .barbell ||
        .dumbbell ||
        .machine ||
        .weightedBodyWeight ||
        .assistedBodyWeight ||
        .repsOnly => copy.growNeedsLength,
      },
    };
  }

  /// The rule [draft] makes: the one it opened with, its step and weeks
  /// changed, so what this build can't set (a miss rule, an AMRAP table)
  /// stays as it was.
  GrowthRule? _ruleOf(_Draft draft, _Steps steps) {
    final kept = switch ((widget.rule, draft.kind)) {
      (AddWeight(), .everySession) ||
      (RangeThenWeight(), .rangeTopped) ||
      (EffortThenWeight(), .effort) ||
      (MoreReps(), .moreReps) ||
      (Longer(), .longer) => {...widget.rule!.toMap()},
      _ => const <String, dynamic>{},
    };
    final step = draft.step ?? steps.weightDefault;
    return switch (draft.kind) {
      // a library program's rule, as it came
      null => widget.rule,
      .asWritten => null,
      .everySession => GrowthRule.fromJson({...kept, 'kind': AddWeight.key, 'step': step}),
      .rangeTopped => GrowthRule.fromJson({...kept, 'kind': RangeThenWeight.key, 'step': step}),
      .effort => GrowthRule.fromJson({
        ...{...kept}..remove('rir'),
        'kind': EffortThenWeight.key,
        'step': step,
        if (draft.byWeek) 'rir': draft.rir,
      }),
      .longer => GrowthRule.fromJson({...kept, 'kind': Longer.key, 'step': draft.step ?? steps.lengthDefault}),
      .moreReps => GrowthRule.fromJson({
        ...{...kept}..remove('top'),
        'kind': MoreReps.key,
        'step': (draft.step ?? _Steps.reps.first).round(),
        'top': ?draft.top,
      }),
    };
  }

  void _done(BuildContext context, _Draft draft, _Steps steps) {
    final navigator = Navigator.of(context);
    final rule = _ruleOf(draft, steps);
    // "As written" either way, kept or not, is the same answer
    String? said(GrowthRule? rule) => switch (rule) {
      null || NoGrowth() => null,
      final GrowthRule rule => jsonEncode(rule.toMap()),
    };
    final same = said(rule) == said(widget.rule);
    if (same && draft.everywhere == widget.everywhere) {
      navigator.pop();
      return;
    }
    navigator.pop<GrowthPick>((rule: rule, everywhere: draft.everywhere));
  }
}

/// The steps the stepper goes through for an exercise, stored (kilograms,
/// seconds, kilometres) and as shown.
class _Steps {
  /// A more-reps rule's steps, in reps.
  static const reps = <num>[1, 2, 3, 4, 5];

  /// Where a more-reps rule can stop, in reps: a top under the first is none.
  static const tops = <int>[5, 6, 8, 10, 12, 15, 20, 25, 30, 40, 50];

  final List<num> weights;
  final List<num> lengths;
  final num weightDefault;
  final num lengthDefault;
  final GrowthMeasure weight;
  final GrowthMeasure length;

  const new _({
    required this.weights,
    required this.lengths,
    required this.weightDefault,
    required this.lengthDefault,
    required this.weight,
    required this.length,
  });

  /// [distance] is whether a [Longer] rule grows the sets' distance rather
  /// than their time, as `longerGrowsDistance` reads the sets.
  factory of(BuildContext context, Exercise exercise, {required bool distance}) {
    final preferences = Preferences.of(context);
    final override = Exercises.of(context).unitFor(exercise.id);
    final weights = switch (override ?? preferences.weightUnit) {
      .metric => const <num>[0.5, 1, 1.25, 2, 2.5, 5, 10],
      .imperial => [
        for (final pounds in const [1, 2.5, 5, 10, 20]) pounds.asKilograms,
      ],
    };
    final unit = override ?? preferences.distanceUnit;
    final copy = L.of(context);
    final (List<num> lengths, String Function(num) shown) = switch ((distance, exercise.category)) {
      // a carry's distance, in metres or yards
      (true, .weightedDistance) => (
        [
          for (final shown in const [5, 10, 20, 50]) preferences.shortDistanceStored(shown, unit: override),
        ],
        (value) =>
            '${preferences.shortDistance(value, unit: override)} ${switch (unit) {
              .imperial => copy.yardsShort,
              .metric => copy.metresShort,
            }}',
      ),
      (true, _) => (
        switch (unit) {
          .metric => const <num>[0.1, 0.25, 0.5, 1, 2],
          .imperial => [
            for (final miles in const [0.1, 0.25, 0.5, 1]) miles.asKilometers,
          ],
        },
        (value) =>
            '${preferences.distance(value, unit: override)} ${switch (unit) {
              .imperial => copy.milesPlural,
              .metric => copy.km,
            }}',
      ),
      (false, _) => (const <num>[5, 10, 15, 30, 60], (value) => '${value.round()} ${copy.sec}'),
    };
    return _Steps._(
      weights: weights,
      lengths: lengths,
      weightDefault:
          weights[switch (override ?? preferences.weightUnit) {
            .metric => 4,
            .imperial => 2,
          }],
      lengthDefault: lengths[1],
      weight: GrowthMeasure.of(context, exercise, null),
      length: GrowthMeasure(shown),
    );
  }
}

/// The picked rule's numbers: its step, and for the effort rule where the
/// effort asked comes from.
class _Shaping extends StatelessWidget {
  final _Draft draft;
  final _Steps steps;
  final Exercise exercise;
  final bool forClient;
  final ValueChanged<_Draft> onChanged;

  const new({
    required this.draft,
    required this.steps,
    required this.exercise,
    required this.forClient,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final copy = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final muted = textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant);
    final (choices, measure) = switch (draft.kind.measure) {
      .length => (steps.lengths, steps.length),
      .reps => (_Steps.reps, GrowthMeasure((value) => copy.growReps(value.round()))),
      .weight || null => (steps.weights, steps.weight),
    };
    final step = draft.step ?? choices.first;
    // one that came with the rule stays among them, in its place
    final list = {...choices, step}.toList()..sort();
    final at = list.indexOf(step);

    return Container(
      color: colorScheme.surfaceContainerHighest,
      padding: const .fromLTRB(16, 4, 16, 12),
      child: Column(
        crossAxisAlignment: .stretch,
        spacing: 8,
        children: [
          Row(
            children: [
              Expanded(child: Text(copy.growStep)),
              IconButton(
                key: WorkoutDetailKeys.growthStepSmaller,
                tooltip: copy.growStepSmaller,
                icon: const Icon(Icons.remove_rounded),
                onPressed: switch (at > 0) {
                  true => () => onChanged(_changed(draft, step: list[at - 1])),
                  false => null,
                },
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 64),
                child: Text(
                  measure.format(step),
                  key: WorkoutDetailKeys.growthStep,
                  textAlign: .center,
                  style: textTheme.titleSmall,
                ),
              ),
              IconButton(
                key: WorkoutDetailKeys.growthStepBigger,
                tooltip: copy.growStepBigger,
                icon: const Icon(Icons.add_rounded),
                onPressed: switch (at < list.length - 1) {
                  true => () => onChanged(_changed(draft, step: list[at + 1])),
                  false => null,
                },
              ),
            ],
          ),
          if (draft.kind == .moreReps) ...[
            _Top(
              top: draft.top,
              onChanged: (top) => onChanged(_changed(draft, top: () => top)),
            ),
            // a client on an app before it does the exercise as written
            if (forClient) Text(copy.growClientVersionNew, style: muted),
          ],
          // on assisted work a client on an app before the steps took help
          // away would get more of it (heart-api#563)
          if (forClient && exercise.category == .assistedBodyWeight && draft.kind.measure == .weight)
            Text(copy.growClientAssisted, style: muted),
          if (draft.kind == .effort) ...[
            Row(
              spacing: 12,
              children: [
                Expanded(child: Text(copy.growEffortBy)),
                SettingSwitcher<bool>(
                  key: WorkoutDetailKeys.growthByWeek,
                  value: draft.byWeek,
                  children: {false: Text(copy.growPerSet), true: Text(copy.growByWeek)},
                  onValueChanged: (byWeek) => onChanged(_changed(draft, byWeek: byWeek)),
                ),
              ],
            ),
            switch (draft.byWeek) {
              true => _Weeks(
                rir: draft.rir,
                onChanged: (rir) => onChanged(_changed(draft, rir: rir)),
              ),
              false => Text(copy.growPerSetHint, style: muted),
            },
            // the client's ratings are theirs, and their app's version is
            // what the coach can't see; the user's own pick is the yes to
            // ratings, said while they are off
            if (forClient)
              Text(copy.growClientVersion, style: muted)
            else if (!Preferences.watch(context).isOn(.rpe))
              Text(copy.growRatingsNote, style: muted),
          ],
        ],
      ),
    );
  }
}

/// Where a more-reps rule stops: none, or one of [_Steps.tops], stepped
/// through with − and +; − at the lowest takes the top away.
class _Top extends StatelessWidget {
  final int? top;
  final ValueChanged<int?> onChanged;

  const new({required this.top, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final copy = L.of(context);
    final ThemeData(:textTheme) = Theme.of(context);
    const tops = _Steps.tops;
    // one that came with the rule stays among them, in its place
    final list = {...tops, ?top}.toList()..sort();
    final at = switch (top) {
      final int top => list.indexOf(top),
      null => -1,
    };

    return Row(
      children: [
        Expanded(child: Text(copy.growTop)),
        IconButton(
          key: WorkoutDetailKeys.growthTopLower,
          tooltip: copy.growTopLower,
          icon: const Icon(Icons.remove_rounded),
          onPressed: switch (at) {
            -1 => null,
            0 => () => onChanged(null),
            _ => () => onChanged(list[at - 1]),
          },
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 64),
          child: Text(
            switch (top) {
              final int top => copy.growReps(top),
              null => copy.growNoTop,
            },
            key: WorkoutDetailKeys.growthTop,
            textAlign: .center,
            style: textTheme.titleSmall,
          ),
        ),
        IconButton(
          key: WorkoutDetailKeys.growthTopHigher,
          tooltip: copy.growTopHigher,
          icon: const Icon(Icons.add_rounded),
          onPressed: switch (at < list.length - 1) {
            true => () => onChanged(list[at + 1]),
            false => null,
          },
        ),
      ],
    );
  }
}

/// The effort asked by program week: one cell a week, each opening the
/// choice of 0 to 4 in reserve, and one more to add a week.
class _Weeks extends StatelessWidget {
  final List<num> rir;
  final ValueChanged<List<num>> onChanged;

  const new({required this.rir, required this.onChanged});

  /// The most reserve a rating can say, at the scale's easiest, RPE 6.
  static const _most = 4;

  @override
  Widget build(BuildContext context) {
    final copy = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final muted = textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant);

    Widget cell({required Widget child, required String label, required VoidCallback onTap, Key? key}) {
      return Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        child: Material(
          key: key,
          color: colorScheme.surface,
          shape: RoundedRectangleBorder(
            side: BorderSide(color: colorScheme.outlineVariant),
            borderRadius: const .all(.circular(8)),
          ),
          clipBehavior: .antiAlias,
          child: InkWell(
            onTap: onTap,
            child: SizedBox(width: 52, height: 52, child: Center(child: child)),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: .stretch,
      spacing: 8,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final (index, reserve) in rir.indexed)
              Builder(
                builder: (cellContext) => cell(
                  key: WorkoutDetailKeys.growthWeek(index + 1),
                  label: copy.growWeekReserve(index + 1, reserve.round()),
                  onTap: () => _pick(cellContext, index),
                  child: Column(
                    mainAxisSize: .min,
                    children: [
                      Text(copy.growWeekShort(index + 1), style: muted),
                      Text(_reserveText(reserve), style: textTheme.titleMedium),
                    ],
                  ),
                ),
              ),
            if (rir.length < EffortThenWeight.maxWeeks)
              cell(
                key: WorkoutDetailKeys.growthAddWeek,
                label: copy.growAddWeek,
                onTap: () => onChanged([...rir, rir.lastOrNull ?? 2]),
                child: Icon(Icons.add_rounded, color: colorScheme.primary),
              ),
          ],
        ),
        Text(copy.growByWeekHint(rir.length), style: muted),
      ],
    );
  }

  /// The choice for week [index]: 0 to [_most] in reserve, and taking the
  /// week out while there is another.
  Future<void> _pick(BuildContext context, int index) async {
    final copy = L.of(context);
    final box = context.findRenderObject() as RenderBox?;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    final position = switch ((box, overlay)) {
      (final RenderBox box, final RenderBox overlay) => RelativeRect.fromRect(
        box.localToGlobal(Offset.zero, ancestor: overlay) & box.size,
        Offset.zero & overlay.size,
      ),
      _ => RelativeRect.fill,
    };
    final picked = await showMenu<int>(
      context: context,
      position: position,
      items: [
        for (final reserve in List.generate(_most + 1, (each) => each))
          PopupMenuItem(
            key: WorkoutDetailKeys.growthReserve(reserve),
            value: reserve,
            child: Semantics(
              label: copy.growWeekReserve(index + 1, reserve),
              excludeSemantics: true,
              child: Text('$reserve'),
            ),
          ),
        if (rir.length > 1)
          PopupMenuItem(
            key: WorkoutDetailKeys.growthRemoveWeek,
            value: -1,
            child: Text(copy.growRemoveWeek),
          ),
      ],
    );
    switch (picked) {
      case null:
        return;
      case -1:
        onChanged([...rir]..removeAt(index));
      case final int reserve:
        onChanged([...rir]..[index] = reserve);
    }
  }
}

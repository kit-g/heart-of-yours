part of 'body.dart';

/// One body number over time (#910): the latest, a chart once there are two,
/// the goal, and every day logged, each to change or delete.
class BodyFieldPage extends StatelessWidget {
  /// The field, by [BodyField.key].
  final String fieldKey;

  const new({super.key, required this.fieldKey});

  static const _chartHeight = 240.0;

  /// [key]'s field: one Heart knows, or a coach's own among what is logged.
  static BodyField? fieldOf(Body body, String key) {
    return switch (BodyMetric.tryParse(key)) {
      final BodyMetric metric => KnownField(metric),
      null => body.fields.where((each) => each.key == key).firstOrNull,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final body = Body.watch(context);
    final preferences = Preferences.watch(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final field = fieldOf(body, fieldKey);
    // a coach's own field is known by its values: once the last goes, so
    // does the page
    if (field == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) Navigator.of(context).maybePop();
      });
      return Scaffold(appBar: AppBar());
    }

    final values = body.valuesOf(field);
    final goal = body.goalOf(field);
    final latest = values.lastOrNull;
    final quiet = textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant);

    return Scaffold(
      appBar: AppBar(
        title: Text(field.label(l)),
        actions: [
          if (field is KnownField)
            IconButton(
              key: AppKeys.bodyFieldLog,
              tooltip: l.bodyLogField(field.label(l)),
              onPressed: () => showBodyLog(context, title: field.label(l), fields: [field]),
              icon: const Icon(Icons.add_rounded),
            ),
        ],
      ),
      body: RedactedInCapture(
        child: Align(
          alignment: .topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: readableWidth),
            child: ListView(
              padding: const .fromLTRB(16, 8, 16, 32),
              children: [
                if (latest case final BodyValue latest) ...[
                  Text(field.format(latest.value, preferences, l), style: textTheme.headlineMedium),
                  Text(bodyDayLabel(l, latest.day), style: quiet),
                ] else
                  Text(l.bodyNothingYet, style: textTheme.bodyLarge),
                if (values.length > 1) ...[
                  const SizedBox(height: 16),
                  TimelineChart(
                    height: _chartHeight,
                    firstWeekday: preferences.firstWeekday,
                    semanticName: field.label(l),
                    getTooltip: (y) => field.format(field.stored(y, preferences), preferences, l),
                    thresholds: [
                      if (goal case final BodyGoal goal)
                        ChartThreshold(
                          value: field.shown(goal.target, preferences),
                          label: l.bodyGoalOf(field.format(goal.target, preferences, l)),
                        ),
                    ],
                    series: [
                      for (final each in values) (at: each.day, value: field.shown(each.value, preferences)),
                    ],
                  ),
                ],
                const SizedBox(height: 16),
                _GoalRow(
                  field: field,
                  goal: goal,
                  latest: latest,
                  // where the way to it started: the last value from before the
                  // day it was set, so a value that day or after never moves it
                  start: switch (goal) {
                    final BodyGoal goal => bodyGoalStart(values, goal),
                    null => null,
                  },
                ),
                const Divider(height: 32),
                for (final value in values.reversed)
                  ListTile(
                    key: AppKeys.bodyValue(value.id),
                    contentPadding: .zero,
                    title: Text(field.format(value.value, preferences, l)),
                    subtitle: Text(bodyDayLabel(l, value.day)),
                    onTap: switch (field) {
                      KnownField() => () => showBodyLog(
                        context,
                        title: field.label(l),
                        fields: [field],
                        day: value.day,
                      ),
                      CustomField() => null,
                    },
                    trailing: IconButton(
                      tooltip: l.delete,
                      onPressed: () => _guarded(context, () => Body.of(context).remove(value.id)),
                      icon: const Icon(Icons.delete_outline_rounded),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Where the way to [goal] started: the last value from before the day it was
/// set, so a value logged that day or after never moves it; the first one when
/// none is older.
double? bodyGoalStart(List<BodyValue> values, BodyGoal goal) {
  final set = goal.updatedAt.toLocal();
  final day = DateTime(set.year, set.month, set.day);
  return (values.where((each) => each.day.isBefore(day)).lastOrNull ?? values.firstOrNull)?.value;
}

/// The goal on a field: what it is and how far is left, with a way to change
/// or remove it; or, with none, the quiet way to set one.
class _GoalRow extends StatelessWidget {
  final BodyField field;
  final BodyGoal? goal;
  final BodyValue? latest;

  /// The value when the goal was set: whether it is down or up from there.
  final double? start;

  const new({required this.field, required this.goal, required this.latest, required this.start});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final preferences = Preferences.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);

    return switch (goal) {
      null => Align(
        alignment: .centerLeft,
        child: QuietButton(
          key: AppKeys.bodySetGoal,
          icon: Icons.flag_outlined,
          onPressed: () => _editGoal(context),
          child: Text(l.bodySetGoal),
        ),
      ),
      final BodyGoal goal => Row(
        spacing: 8,
        children: [
          Icon(Icons.flag_rounded, color: colorScheme.primary),
          Expanded(
            child: Column(
              crossAxisAlignment: .start,
              children: [
                Text(
                  switch (goal.by) {
                    final DateTime by => l.bodyGoalBy(
                      field.format(goal.target, preferences, l),
                      DateFormat.yMMMd(l.localeName).format(by),
                    ),
                    null => l.bodyGoalOf(field.format(goal.target, preferences, l)),
                  },
                  style: textTheme.titleSmall,
                ),
                if (latest case final BodyValue latest)
                  Text(
                    switch (bodyGoalLeft(goal, latest.value, start: start)) {
                      null => l.bodyGoalReached,
                      final left => l.bodyGoalLeft(field.format(left, preferences, l)),
                    },
                    style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
          IconButton(
            key: AppKeys.bodyEditGoal,
            tooltip: l.bodyEditGoal,
            onPressed: () => _editGoal(context),
            icon: const Icon(Icons.edit_outlined),
          ),
          IconButton(
            tooltip: l.bodyRemoveGoal,
            onPressed: () => _guarded(context, () => Body.of(context).removeGoal(field)),
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    };
  }

  Future<void> _editGoal(BuildContext context) async {
    final l = L.of(context);
    final preferences = Preferences.of(context);
    final body = Body.of(context);
    final chosen = await showBrandedDialog<({double target, DateTime? by})>(
      context,
      title: Text(l.bodySetGoal),
      content: _GoalForm(
        field: field,
        text: switch (goal?.target ?? latest?.value) {
          final double value => field.input(value, preferences, l),
          null => '',
        },
        by: goal?.by,
      ),
    );
    if (chosen == null || !context.mounted) return;
    await _guarded(context, () => body.setGoal(field, field.stored(chosen.target, preferences), by: chosen.by));
  }
}

/// The goal dialog's target and date: owned here, so they outlive the
/// dialog's closing animation.
class _GoalForm extends StatefulWidget {
  final BodyField field;
  final String text;
  final DateTime? by;

  const new({required this.field, required this.text, this.by});

  @override
  State<_GoalForm> createState() => _GoalFormState();
}

class _GoalFormState extends State<_GoalForm> {
  late final TextEditingController _target = TextEditingController(text: widget.text);
  late final ValueNotifier<DateTime?> _by = ValueNotifier(widget.by);

  @override
  void dispose() {
    _target.dispose();
    _by.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Column(
      mainAxisSize: .min,
      crossAxisAlignment: .stretch,
      spacing: 12,
      children: [
        BodyFieldInput(field: widget.field, controller: _target, autofocus: true),
        ValueListenableBuilder<DateTime?>(
          valueListenable: _by,
          builder: (context, day, _) => ListTile(
            contentPadding: .zero,
            leading: const Icon(Icons.event_rounded),
            title: Text(l.bodyGoalByLabel),
            subtitle: Text(switch (day) {
              final DateTime day => DateFormat.yMMMd(l.localeName).format(day),
              null => l.bodyGoalNoDate,
            }),
            trailing: switch (day) {
              DateTime() => IconButton(
                key: AppKeys.bodyGoalClearBy,
                tooltip: l.bodyGoalClearBy,
                onPressed: () => _by.value = null,
                icon: const Icon(Icons.close_rounded),
              ),
              null => null,
            },
            onTap: () async {
              final picked = await showAdaptiveDatePicker(context, initialDate: day, title: l.bodyGoalByLabel);
              if (picked != null) _by.value = picked;
            },
          ),
        ),
        OverflowBar(
          alignment: .end,
          spacing: 8,
          children: [
            QuietButton(
              onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
              child: Text(l.cancel),
            ),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _target,
              builder: (context, value, _) => QuietButton(
                key: AppKeys.bodyGoalSave,
                onPressed: switch (parseBodyNumber(value.text)) {
                  final double target => () => Navigator.of(
                    context,
                    rootNavigator: true,
                  ).pop((target: target, by: _by.value)),
                  null => null,
                },
                child: Text(l.save),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Runs a change to body numbers: a failure is reported by its type alone
/// and said in a line.
Future<void> _guarded(BuildContext context, Future<void> Function() change) async {
  final messenger = ScaffoldMessenger.of(context);
  final failed = L.of(context).bodySaveFailed;
  try {
    await change();
  } catch (error, stacktrace) {
    reportHealthFailure(error, stacktrace: stacktrace);
    messenger.snack(failed);
  }
}

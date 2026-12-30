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
    if (field == null) return Scaffold(appBar: AppBar());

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
                _GoalRow(field: field, goal: goal, latest: latest),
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
                      onPressed: () => Body.of(context).remove(value.id),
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

/// The goal on a field: what it is and how far is left, with a way to change
/// or remove it; or, with none, the quiet way to set one.
class _GoalRow extends StatelessWidget {
  final BodyField field;
  final BodyGoal? goal;
  final BodyValue? latest;

  const new({required this.field, required this.goal, required this.latest});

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
                    switch ((goal.target - latest.value).abs()) {
                      < .05 => l.bodyGoalReached,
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
            onPressed: () => Body.of(context).removeGoal(field),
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
    final controller = TextEditingController(
      text: switch (goal?.target ?? latest?.value) {
        final double value => field.number(value, preferences, l),
        null => '',
      },
    );
    final by = ValueNotifier<DateTime?>(goal?.by);
    try {
      final saved = await showBrandedDialog<bool>(
        context,
        title: Text(l.bodySetGoal),
        content: Column(
          mainAxisSize: .min,
          crossAxisAlignment: .stretch,
          spacing: 12,
          children: [
            BodyFieldInput(field: field, controller: controller, autofocus: true),
            ValueListenableBuilder<DateTime?>(
              valueListenable: by,
              builder: (context, day, _) => ListTile(
                contentPadding: .zero,
                leading: const Icon(Icons.event_rounded),
                title: Text(l.bodyGoalByLabel),
                trailing: Text(
                  switch (day) {
                    final DateTime day => DateFormat.yMMMd(l.localeName).format(day),
                    null => l.bodyGoalNoDate,
                  },
                  style: Theme.of(context).textTheme.bodyLarge,
                ),
                onTap: () async {
                  final picked = await showAdaptiveDatePicker(context, initialDate: day, title: l.bodyGoalByLabel);
                  if (picked != null) by.value = picked;
                },
              ),
            ),
          ],
        ),
        actionsPadding: const .fromLTRB(16, 0, 16, 8),
        actions: [
          QuietButton(
            onPressed: () => Navigator.of(context, rootNavigator: true).pop(false),
            child: Text(l.cancel),
          ),
          QuietButton(
            key: AppKeys.bodyGoalSave,
            onPressed: () => Navigator.of(context, rootNavigator: true).pop(true),
            child: Text(l.save),
          ),
        ],
      );
      final target = parseBodyNumber(controller.text);
      if (saved == true && target != null) {
        await body.setGoal(field, field.stored(target, preferences), by: by.value);
      }
    } catch (error, stacktrace) {
      reportHealthFailure(error, stacktrace: stacktrace);
    } finally {
      controller.dispose();
      by.dispose();
    }
  }
}

part of 'body.dart';

/// One body number over time (#910): the latest, a chart once there are two,
/// the goal, and every day logged, each to change or delete.
class BodyFieldPage extends StatefulWidget {
  /// The field, by [BodyField.key].
  final String fieldKey;

  const new({super.key, required this.fieldKey});

  /// [key]'s field: one Heart knows, or a coach's own among what is logged
  /// or has a goal.
  static BodyField? _fieldOf(Body body, String key) {
    return switch (BodyMetric.tryParse(key)) {
      final BodyMetric metric => KnownField(metric),
      null => body.fields.where((each) => each.key == key).firstOrNull,
    };
  }

  @override
  State<BodyFieldPage> createState() => _BodyFieldPageState();
}

class _BodyFieldPageState extends State<BodyFieldPage> {
  static const _chartHeight = 240.0;

  /// Whether the page asked to close: once, however often Body changes while
  /// it goes.
  var _closing = false;

  /// Whether this page showed the field: gone after, it was here and is not.
  var _seen = false;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final body = Body.watch(context);
    final preferences = Preferences.watch(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final field = BodyFieldPage._fieldOf(body, widget.fieldKey);
    // a coach's own field is known by its values and its goal: once both go,
    // so does the page
    if (field == null) {
      // known gone once Body has read what it holds, all of it opened; or,
      // seen here and gone since (its last value deleted), once this read is
      // over, whatever else stays locked
      if (!_closing && (body.settled || (_seen && body.readDone))) {
        _closing = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) Navigator.of(context).maybePop();
        });
      }
      return Scaffold(appBar: AppBar());
    }

    _seen = true;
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
              onPressed: () => _showBodyLog(context, title: field.label(l), fields: [field]),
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
                  Text(_bodyDayLabel(l, latest.day), style: quiet),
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
                  // a day's total is today's alone: none yet is all of it to go
                  current: switch (_dailyField(field)) {
                    true => body.on(field, _today())?.value ?? 0,
                    false => latest?.value,
                  },
                  // where the way to it started, as Body keeps it
                  start: switch (goal) {
                    final BodyGoal goal => body.startOf(goal),
                    null => null,
                  },
                ),
                const Divider(height: 32),
                for (final value in values.reversed)
                  ListTile(
                    key: AppKeys.bodyValue(value.id),
                    // inside the page's margins: rounded, not cut square, and
                    // the text 8pt in from the rounding so it never touches it
                    contentPadding: const .symmetric(horizontal: 8),
                    shape: const RoundedRectangleBorder(borderRadius: .all(.circular(12))),
                    title: Text(field.format(value.value, preferences, l)),
                    subtitle: Text(_bodyDayLabel(l, value.day)),
                    onTap: switch (field) {
                      KnownField() => () => _showBodyLog(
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

/// The goal on a field: what it is and how far is left, with a way to change
/// or remove it; or, with none, the quiet way to set one.
class _GoalRow extends StatelessWidget {
  final BodyField field;
  final BodyGoal? goal;
  final BodyValue? latest;

  /// What the goal is measured against: the latest, or for a day's total,
  /// today's.
  final double? current;

  /// The value when the goal was set: whether it is down or up from there.
  final double? start;

  const new({required this.field, this.goal, this.latest, this.current, this.start});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final preferences = Preferences.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);

    return switch (goal) {
      null => Align(
        alignment: .centerLeft,
        child: IconButton(
          key: AppKeys.bodySetGoal,
          tooltip: l.bodySetGoal,
          onPressed: () => _editGoal(context),
          icon: const Icon(Icons.flag_outlined),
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
                if (current case final double current)
                  Text(
                    switch (_bodyGoalStanding(goal, current, preferences, start: start)) {
                      null => l.bodyGoalReached,
                      (standing: .toGo, :final by) => l.bodyGoalLeft(field.format(by, preferences, l)),
                      (standing: .left, :final by) => l.bodyGoalUnder(field.format(by, preferences, l)),
                      (standing: .over, :final by) => l.bodyGoalOver(field.format(by, preferences, l)),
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
    final start = goal?.target ?? latest?.value;
    final text = switch (start) {
      final double value => field.input(value, preferences, l),
      null => '',
    };
    final chosen = await showBrandedDialog<({double target, String text, DateTime? by})>(
      context,
      title: Text(l.bodySetGoal),
      // a health value, on the root navigator, outside the page's redaction
      content: RedactedInCapture(
        child: _GoalForm(field: field, text: text, by: goal?.by),
      ),
    );
    if (chosen == null || !context.mounted) return;
    // a target left as it started stays as it was, not as a unit's rounding
    // makes it
    final target = switch ((start, chosen.text == text)) {
      (final double start, true) => start,
      _ => field.stored(chosen.target, preferences),
    };
    await _guarded(context, () => body.setGoal(field, target, by: chosen.by));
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
        _BodyFieldInput(field: widget.field, controller: _target, autofocus: true),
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
              builder: (context, value, _) => PrimaryButton.shrunk(
                key: AppKeys.bodyGoalSave,
                onPressed: switch (_parseBodyNumber(value.text, l.localeName, widget.field)) {
                  final double target => () => Navigator.of(
                    context,
                    rootNavigator: true,
                  ).pop((target: target, text: value.text, by: _by.value)),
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

DateTime _today() {
  final now = clock.now();
  return DateTime(now.year, now.month, now.day);
}

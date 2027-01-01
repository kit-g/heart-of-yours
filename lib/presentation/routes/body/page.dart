part of 'body.dart';

/// Body numbers (#910): every group with what was logged last, the way to log
/// each, and to each number's own page.
class BodyPage extends StatefulWidget {
  final ValueChanged<BodyField> onField;

  const new({super.key, required this.onField});

  @override
  State<BodyPage> createState() => _BodyPageState();
}

class _BodyPageState extends State<BodyPage> {
  @override
  void initState() {
    super.initState();
    // what the device holds shows at once; the server's changes behind it
    scheduleMicrotask(() {
      if (!mounted) return;
      Body.of(context).load();
      // a coach's schedules, only for someone with a coach
      if (Preferences.of(context).isOn(.yourCoach)) CheckIns.of(context).load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final body = Body.watch(context);
    final requests = switch (Preferences.watch(context).isOn(.yourCoach)) {
      true => CheckIns.watch(context).given.toList(),
      false => const <CheckInRequest>[],
    };
    final custom = [
      for (final field in body.fields)
        if (field is CustomField) field,
    ];

    return Scaffold(
      appBar: AppBar(title: Text(l.body)),
      body: RedactedInCapture(
        child: Align(
          alignment: .topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: readableWidth),
            child: ListView(
              key: AppKeys.bodyPage,
              padding: const .only(bottom: 32),
              children: [
                // what a coach asks for comes first: it has a date
                for (final request in requests) _CheckInCard(request: request),
                if (body.locked > 0)
                  Padding(
                    padding: const .fromLTRB(16, 8, 16, 0),
                    child: InfoPlaque(words: l.bodyLocked(body.locked), icon: Icons.lock_outline_rounded),
                  ),
                for (final group in _BodyGroup.values)
                  _Group(
                    id: group.name,
                    title: group.title(l),
                    icon: group.icon,
                    logLabel: group.logLabel(l),
                    fields: group.fields,
                    onLog: () => _showBodyLog(context, title: group.title(l), fields: group.fields),
                    onField: widget.onField,
                    titled: switch (group) {
                      .weight || .spent => false,
                      .measurements || .food => true,
                    },
                  ),
                if (custom.isNotEmpty)
                  _Group(
                    id: 'custom',
                    title: l.bodyFromCoach,
                    icon: Icons.tune_rounded,
                    logLabel: l.bodyFromCoach,
                    fields: custom,
                    onField: widget.onField,
                    titled: true,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A group's heading, its add button, and a row for each field with a value.
class _Group extends StatelessWidget {
  final String id;
  final String title;
  final IconData icon;
  final String logLabel;
  final List<BodyField> fields;
  final VoidCallback? onLog;
  final ValueChanged<BodyField> onField;

  /// Whether each row names its field: a group of one is named by its heading.
  final bool titled;

  const new({
    required this.id,
    required this.title,
    required this.icon,
    required this.logLabel,
    required this.fields,
    this.onLog,
    required this.onField,
    required this.titled,
  });

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final l = L.of(context);
    final body = Body.watch(context);
    final preferences = Preferences.watch(context);
    final logged = [
      for (final field in fields)
        if (body.latest(field) != null || body.goalOf(field) != null) field,
    ];

    return Column(
      crossAxisAlignment: .stretch,
      children: [
        Padding(
          padding: const .fromLTRB(16, 16, 4, 0),
          child: Row(
            spacing: 12,
            children: [
              Icon(icon, color: colorScheme.onSurfaceVariant),
              Expanded(
                child: Semantics(header: true, child: Text(title, style: textTheme.titleMedium)),
              ),
              if (onLog case final VoidCallback onLog)
                IconButton(
                  key: AppKeys.bodyLogGroup(id),
                  tooltip: logLabel,
                  onPressed: onLog,
                  icon: const Icon(Icons.add_rounded),
                ),
            ],
          ),
        ),
        if (logged.isEmpty)
          Padding(
            padding: const .fromLTRB(52, 0, 16, 8),
            child: Text(l.bodyNothingYet, style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant)),
          ),
        for (final field in logged)
          _FieldRow(
            field: field,
            titled: titled,
            latest: body.latest(field),
            previous: body.previous(field),
            goal: body.goalOf(field),
            preferences: preferences,
            onTap: () => onField(field),
          ),
      ],
    );
  }
}

class _FieldRow extends StatelessWidget {
  final BodyField field;
  final bool titled;
  final BodyValue? latest;
  final BodyValue? previous;
  final BodyGoal? goal;
  final Preferences preferences;
  final VoidCallback onTap;

  const new({
    required this.field,
    required this.titled,
    this.latest,
    this.previous,
    this.goal,
    required this.preferences,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme) = Theme.of(context);
    final lines = [
      if (latest case final BodyValue latest)
        // a day's total says nothing of another day's: its own day, alone
        switch (switch (field) {
          KnownField(:final metric) when _bodyDaily(metric) => null,
          _ => previous,
        }) {
          final BodyValue previous => l.bodyChange(
            field.number(previous.value, preferences, l),
            field.format(latest.value, preferences, l),
          ),
          null => _bodyDayLabel(l, latest.day),
        },
      if (goal case final BodyGoal goal) l.bodyGoalOf(field.format(goal.target, preferences, l)),
    ];

    return ListTile(
      key: AppKeys.bodyFieldRow(field.key),
      contentPadding: const .only(left: 52, right: 16),
      // short of the page's edges on a wide one: rounded
      shape: const RoundedRectangleBorder(borderRadius: .all(.circular(12))),
      title: switch (titled) {
        true => Text(field.label(l)),
        false => switch (latest) {
          final BodyValue latest => Text(field.format(latest.value, preferences, l), style: textTheme.titleLarge),
          null => Text(field.label(l)),
        },
      },
      subtitle: switch (lines) {
        [] => null,
        _ => Text(lines.join(' · ')),
      },
      trailing: switch ((titled, latest)) {
        (true, final BodyValue latest) => Text(
          field.format(latest.value, preferences, l),
          style: textTheme.titleMedium,
        ),
        _ => const Icon(Icons.chevron_right_rounded),
      },
      onTap: onTap,
    );
  }
}

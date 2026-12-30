part of 'coaching.dart';

/// A client's check-ins on the coach's page about them (#910): the schedule,
/// the way to set or change it, and what the client sent, newest first, each
/// opening to its numbers and their history.
class _CheckInsSection extends StatelessWidget {
  final String connectionId;

  const new({required this.connectionId});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final checkIns = CheckIns.watch(context);
    final request = checkIns.requestOf(connectionId);
    final sent = checkIns.sentOn(connectionId);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final quiet = textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant);

    return Column(
      crossAxisAlignment: .stretch,
      children: [
        _Heading(l.bodyCheckIns),
        switch (request) {
          final CheckInRequest request => ListTile(
            key: AppKeys.coachingCheckInSchedule,
            leading: const Icon(Icons.assignment_outlined),
            title: Text(checkInCoachEvery(l, request.schedule.every)),
            subtitle: switch (request.fields) {
              OpenedTo(value: final fields) => Text(
                [for (final field in fields) field.label(l)].join(', '),
                maxLines: 2,
                overflow: .ellipsis,
              ),
              StillLocked() || NeverOpens() => null,
            },
            trailing: IconButton(
              key: AppKeys.coachingCheckInEdit,
              tooltip: l.bodyCheckInEdit,
              onPressed: () => showCheckInScheduleEditor(context, connectionId: connectionId, request: request),
              icon: const Icon(Icons.edit_outlined),
            ),
          ),
          null => Padding(
            padding: const .symmetric(horizontal: 16),
            child: Align(
              alignment: .centerLeft,
              child: QuietButton(
                key: AppKeys.coachingCheckInAsk,
                icon: Icons.assignment_outlined,
                onPressed: () => showCheckInScheduleEditor(context, connectionId: connectionId),
                child: Text(l.bodyCheckInAsk),
              ),
            ),
          ),
        },
        if (request != null && sent.isEmpty)
          Padding(
            padding: const .fromLTRB(56, 0, 16, 8),
            child: Text(l.bodyCheckInNoneYet, style: quiet),
          ),
        for (final each in sent.take(6))
          ListTile(
            key: AppKeys.coachingCheckIn(each.id),
            leading: const Icon(Icons.assignment_turned_in_outlined),
            title: Text(bodyDayLabel(l, each.checkIn.sentAt.toLocal())),
            subtitle: switch (each.opened) {
              OpenedTo(:final value) => Text(
                [
                  for (final MapEntry(key: field, value: number) in value.values.entries)
                    '${field.label(l)} ${field.format(number, Preferences.of(context), l)}',
                ].join(' · '),
                maxLines: 2,
                overflow: .ellipsis,
              ),
              StillLocked() => Text(l.bodyCheckInWaitingKey),
              NeverOpens() => null,
            },
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: switch (each.opened) {
              OpenedTo() => () => _showCheckIn(context, each, sent),
              StillLocked() || NeverOpens() => null,
            },
          ),
      ],
    );
  }
}

/// How often a coach asks, as the coach reads it.
String checkInCoachEvery(L l, CheckInCadence every) {
  return switch (every) {
    .week => l.bodyCheckInCoachWeekly,
    .twoWeeks => l.bodyCheckInCoachTwoWeeks,
    .halfMonth => l.bodyCheckInCoachHalfMonth,
    .month => l.bodyCheckInCoachMonthly,
  };
}

/// One check-in: every number with how it moved since the one before, the
/// note, and each number's history across what the client sent, drawn on
/// this device.
Future<void> _showCheckIn(BuildContext context, SentCheckIn checkIn, List<SentCheckIn> all) {
  final l = L.of(context);
  final preferences = Preferences.of(context);
  final opened = switch (checkIn.opened) {
    OpenedTo(:final value) => value,
    StillLocked() || NeverOpens() => null,
  };
  if (opened == null) return Future.value();
  // oldest first, as a chart reads
  final history = [
    for (final each in all.reversed)
      if (each.opened case OpenedTo(:final value)) (at: each.checkIn.sentAt.toLocal(), values: value.values),
  ];
  final index = all.indexOf(checkIn);
  final before = switch (all
      .skip(index + 1)
      .map((each) => each.opened)
      .whereType<OpenedTo<CheckInValues>>()
      .firstOrNull) {
    final OpenedTo<CheckInValues> earlier => earlier.value.values,
    null => const <BodyField, double>{},
  };

  return showBrandedDialog(
    context,
    title: Text(l.bodyCheckInFrom(bodyDayLabel(l, checkIn.checkIn.sentAt.toLocal()))),
    scrollable: true,
    content: RedactedInCapture(
      child: SizedBox(
        width: min(dialogWidth, MediaQuery.sizeOf(context).width - 72),
        child: Column(
          key: AppKeys.coachingCheckInDetail,
          mainAxisSize: .min,
          crossAxisAlignment: .stretch,
          spacing: 8,
          children: [
            for (final MapEntry(key: field, value: number) in opened.values.entries) ...[
              Text(field.label(l), style: Theme.of(context).textTheme.titleSmall),
              Text(switch (before[field]) {
                final double earlier => l.bodyChange(
                  field.number(earlier, preferences, l),
                  field.format(number, preferences, l),
                ),
                null => field.format(number, preferences, l),
              }),
              if (history.where((each) => each.values.containsKey(field)).length > 1)
                TimelineChart(
                  height: 140,
                  firstWeekday: preferences.firstWeekday,
                  semanticName: field.label(l),
                  getTooltip: (y) => field.format(field.stored(y, preferences), preferences, l),
                  series: [
                    for (final each in history)
                      if (each.values[field] case final double value)
                        (at: each.at, value: field.shown(value, preferences)),
                  ],
                ),
            ],
            if (opened.note case final String note) ...[
              const Divider(),
              Text(note),
            ],
          ],
        ),
      ),
    ),
    actions: [
      PrimaryButton.wide(
        onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
        child: Center(child: Text(l.close)),
      ),
    ],
  );
}

/// Sets or changes a client's check-in schedule: how often, from when, and
/// which fields it asks for, a coach's own among them, or stops it.
Future<void> showCheckInScheduleEditor(BuildContext context, {required String connectionId, CheckInRequest? request}) {
  unawaited(Body.of(context).load());
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: dialogWidth),
    builder: (_) => _ScheduleEditor(connectionId: connectionId, request: request),
  );
}

class _ScheduleEditor extends StatefulWidget {
  final String connectionId;
  final CheckInRequest? request;

  const new({required this.connectionId, this.request});

  @override
  State<_ScheduleEditor> createState() => _ScheduleEditorState();
}

class _ScheduleEditorState extends State<_ScheduleEditor> {
  late final ValueNotifier<CheckInCadence> _every;
  late final ValueNotifier<DateTime> _startsOn;
  late final ValueNotifier<List<BodyField>> _fields;
  final _saving = ValueNotifier(false);

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _every = ValueNotifier(widget.request?.schedule.every ?? .week);
    _startsOn = ValueNotifier(widget.request?.schedule.startsOn ?? DateTime(now.year, now.month, now.day));
    _fields = ValueNotifier(switch (widget.request?.fields) {
      OpenedTo(value: final fields) => fields,
      _ => const [KnownField(.bodyWeight)],
    });
  }

  @override
  void dispose() {
    _every.dispose();
    _startsOn.dispose();
    _fields.dispose();
    _saving.dispose();
    super.dispose();
  }

  void _toggle(BodyField field, bool on) {
    _fields.value = switch (on) {
      true => [..._fields.value.where((each) => each != field), field],
      false => [..._fields.value.where((each) => each != field)],
    };
  }

  Future<void> _addField() async {
    final l = L.of(context);
    final body = Body.of(context);
    final name = TextEditingController();
    final unit = TextEditingController();
    try {
      final saved = await showBrandedDialog<bool>(
        context,
        title: Text(l.bodyCustomFieldAdd),
        content: Column(
          mainAxisSize: .min,
          spacing: 12,
          children: [
            TextField(
              key: AppKeys.coachingCheckInFieldName,
              controller: name,
              autofocus: true,
              maxLength: 40,
              decoration: InputDecoration(labelText: l.bodyCustomFieldName, border: const OutlineInputBorder()),
            ),
            TextField(
              key: AppKeys.coachingCheckInFieldUnit,
              controller: unit,
              maxLength: 12,
              decoration: InputDecoration(labelText: l.bodyCustomFieldUnit, border: const OutlineInputBorder()),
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
            key: AppKeys.coachingCheckInFieldSave,
            onPressed: () => Navigator.of(context, rootNavigator: true).pop(true),
            child: Text(l.save),
          ),
        ],
      );
      if (saved == true && name.text.trim().isNotEmpty) {
        final field = await body.keepField(
          name.text.trim(),
          unit: switch (unit.text.trim()) {
            '' => null,
            final unit => unit,
          },
        );
        _toggle(field, true);
      }
    } catch (error, stacktrace) {
      reportHealthFailure(error, stacktrace: stacktrace);
    } finally {
      name.dispose();
      unit.dispose();
    }
  }

  Future<void> _save() async {
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final failed = L.of(context).bodyCheckInScheduleFailed;
    _saving.value = true;
    try {
      await CheckIns.of(context).setSchedule(
        widget.connectionId,
        every: _every.value,
        startsOn: _startsOn.value,
        fields: _fields.value,
      );
      navigator.pop();
    } catch (error, stacktrace) {
      reportHealthFailure(error, stacktrace: stacktrace);
      messenger.showSnackBar(SnackBar(content: Text(failed)));
    } finally {
      if (mounted) _saving.value = false;
    }
  }

  Future<void> _stop() async {
    final l = L.of(context);
    final navigator = Navigator.of(context);
    final checkIns = CheckIns.of(context);
    final sure = await confirmDestructive(
      context,
      title: l.bodyCheckInStopTitle,
      body: l.bodyCheckInStopBody,
      confirm: l.bodyCheckInStop,
      cancel: l.cancel,
      key: AppKeys.coachingCheckInStopConfirm,
    );
    if (!sure) return;
    try {
      await checkIns.stopSchedule(widget.connectionId);
      navigator.pop();
    } catch (error, stacktrace) {
      reportHealthFailure(error, stacktrace: stacktrace);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme) = Theme.of(context);
    final own = Body.watch(context).ownFields;

    return SingleChildScrollView(
      padding: .fromLTRB(16, 20, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        key: AppKeys.coachingCheckInEditor,
        mainAxisSize: .min,
        crossAxisAlignment: .stretch,
        children: [
          Semantics(header: true, child: Text(l.bodyCheckInAsk, style: textTheme.titleMedium)),
          const SizedBox(height: 8),
          ValueListenableBuilder<CheckInCadence>(
            valueListenable: _every,
            builder: (context, every, _) => RadioGroup<CheckInCadence>(
              groupValue: every,
              onChanged: (value) {
                if (value != null) _every.value = value;
              },
              child: Column(
                children: [
                  for (final cadence in CheckInCadence.values)
                    RadioListTile<CheckInCadence>.adaptive(
                      contentPadding: .zero,
                      value: cadence,
                      title: Text(checkInCoachEvery(l, cadence)),
                    ),
                ],
              ),
            ),
          ),
          ValueListenableBuilder<DateTime>(
            valueListenable: _startsOn,
            builder: (context, day, _) => ListTile(
              contentPadding: .zero,
              leading: const Icon(Icons.event_rounded),
              title: Text(l.bodyCheckInStarts),
              trailing: Text(DateFormat.yMMMd(l.localeName).format(day), style: textTheme.bodyLarge),
              onTap: () async {
                final picked = await showAdaptiveDatePicker(context, initialDate: day, title: l.bodyCheckInStarts);
                if (picked != null) _startsOn.value = picked;
              },
            ),
          ),
          const Divider(),
          Text(l.bodyCheckInAsksFor, style: textTheme.titleSmall),
          ValueListenableBuilder<List<BodyField>>(
            valueListenable: _fields,
            builder: (context, chosen, _) {
              final known = [for (final group in BodyGroup.values) ...group.fields];
              final custom = {...own, ...chosen.whereType<CustomField>()}.toList();
              return Column(
                children: [
                  for (final field in [...known, ...custom])
                    CheckboxListTile.adaptive(
                      key: AppKeys.coachingCheckInField(field.key),
                      contentPadding: .zero,
                      dense: true,
                      value: chosen.contains(field),
                      title: Text(field.label(l)),
                      subtitle: switch (field) {
                        CustomField(:final String unit) => Text(unit),
                        _ => null,
                      },
                      onChanged: (on) => _toggle(field, on ?? false),
                    ),
                ],
              );
            },
          ),
          Align(
            alignment: .centerLeft,
            child: QuietButton(
              key: AppKeys.coachingCheckInAddField,
              icon: Icons.add_rounded,
              onPressed: _addField,
              child: Text(l.bodyCustomFieldAdd),
            ),
          ),
          const SizedBox(height: 16),
          ValueListenableBuilder<List<BodyField>>(
            valueListenable: _fields,
            builder: (context, chosen, _) => ValueListenableBuilder<bool>(
              valueListenable: _saving,
              builder: (context, saving, _) => PrimaryButton.wide(
                key: AppKeys.coachingCheckInSave,
                onPressed: switch ((saving, chosen.isEmpty)) {
                  (false, false) => _save,
                  _ => null,
                },
                child: Center(child: Text(l.save)),
              ),
            ),
          ),
          if (widget.request != null)
            Padding(
              padding: const .only(top: 8),
              child: Center(
                child: QuietButton(
                  key: AppKeys.coachingCheckInStop,
                  danger: true,
                  plain: true,
                  onPressed: _stop,
                  child: Text(l.bodyCheckInStop),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

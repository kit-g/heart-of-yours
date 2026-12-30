part of 'body.dart';

/// How often a coach asks, in a sentence.
String checkInEvery(L l, CheckInCadence every) {
  return switch (every) {
    .week => l.bodyCheckInWeekly,
    .twoWeeks => l.bodyCheckInTwoWeeks,
    .halfMonth => l.bodyCheckInHalfMonth,
    .month => l.bodyCheckInMonthly,
  };
}

/// Where a schedule stands for its client today: due, late, or next.
String checkInStanding(L l, CheckInRequest request, {DateTime? today}) {
  final now = today ?? DateTime.now();
  final day = DateTime(now.year, now.month, now.day);
  return switch ((request.openDue(day), request.nextDue(day))) {
    (final DateTime due, _) when due == day => l.bodyCheckInDueToday,
    (final DateTime due, _) => l.bodyCheckInLate(bodyDayLabel(l, due)),
    (null, final DateTime next) => l.bodyCheckInNext(bodyDayLabel(l, next)),
    (null, null) => checkInEvery(l, request.schedule.every),
  };
}

/// A coach's request on the client's Body page (#910): how often, where it
/// stands, the way to fill it in, whether to be reminded, and what was sent.
class CheckInCard extends StatelessWidget {
  final CheckInRequest request;

  const new({super.key, required this.request});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final checkIns = CheckIns.watch(context);
    final sent = checkIns.sentOn(request.connectionId);
    final quiet = textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant);

    return Padding(
      padding: const .fromLTRB(16, 16, 16, 0),
      child: DecoratedBox(
        key: AppKeys.checkInCard(request.connectionId),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainer,
          borderRadius: const .all(.circular(12)),
        ),
        child: Padding(
          padding: const .fromLTRB(16, 12, 8, 8),
          child: Column(
            crossAxisAlignment: .stretch,
            spacing: 4,
            children: [
              Row(
                spacing: 12,
                children: [
                  Icon(Icons.assignment_outlined, color: colorScheme.onSurfaceVariant),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: .start,
                      children: [
                        Semantics(header: true, child: Text(l.bodyCheckInTitle, style: textTheme.titleMedium)),
                        Text(checkInStanding(l, request), style: textTheme.bodyMedium),
                      ],
                    ),
                  ),
                  switch (request.fields) {
                    OpenedTo(value: final fields) => PrimaryButton.shrunk(
                      key: AppKeys.checkInFill,
                      onPressed: () => showCheckInForm(context, request: request, fields: fields),
                      child: Text(l.bodyCheckInFill),
                    ),
                    StillLocked() || NeverOpens() => const SizedBox.shrink(),
                  },
                ],
              ),
              Padding(
                padding: const .only(left: 36),
                child: Text(checkInEvery(l, request.schedule.every), style: quiet),
              ),
              if (request.fields case StillLocked())
                Padding(
                  padding: const .only(left: 36),
                  child: Text(l.bodyCheckInLocked, style: quiet),
                ),
              SwitchListTile.adaptive(
                key: AppKeys.checkInReminders,
                contentPadding: const .only(left: 36, right: 8),
                title: Text(l.bodyCheckInReminders, style: textTheme.bodyMedium),
                value: request.schedule.reminders ?? false,
                onChanged: (on) async {
                  try {
                    await checkIns.setReminders(request.connectionId, on: on);
                  } catch (error, stacktrace) {
                    reportHealthFailure(error, stacktrace: stacktrace);
                  }
                },
              ),
              for (final each in sent.take(3))
                ListTile(
                  key: AppKeys.checkInSent(each.id),
                  contentPadding: const .only(left: 36),
                  dense: true,
                  title: Text(l.bodyCheckInSent(bodyDayLabel(l, each.checkIn.sentAt.toLocal()))),
                  subtitle: switch (each.opened) {
                    OpenedTo(:final value) => Text(
                      [
                        for (final MapEntry(key: field, value: number) in value.values.entries)
                          '${field.label(l)} ${field.format(number, Preferences.of(context), l)}',
                      ].join(' · '),
                      maxLines: 2,
                      overflow: .ellipsis,
                    ),
                    StillLocked() || NeverOpens() => null,
                  },
                  trailing: IconButton(
                    tooltip: l.bodyCheckInTakeBack,
                    onPressed: () => checkIns.takeBack(each.id),
                    icon: const Icon(Icons.undo_rounded),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The check-in form: each field the coach asks for, starting where
/// [bodyStarts] says, a note, and Send. Sending also logs the numbers as the
/// client's own, on today.
Future<void> showCheckInForm(BuildContext context, {required CheckInRequest request, required List<BodyField> fields}) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final starts = bodyStarts(context, fields, today);
  final preferences = Preferences.of(context);
  final l = L.of(context);
  final texts = {
    for (final field in fields)
      field: switch (starts[field]?.value) {
        final double value => field.number(value, preferences, l),
        null => '',
      },
  };
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: dialogWidth),
    builder: (_) => _CheckInForm(request: request, fields: fields, today: today, starts: starts, texts: texts),
  );
}

class _CheckInForm extends StatefulWidget {
  final CheckInRequest request;
  final List<BodyField> fields;
  final DateTime today;
  final Map<BodyField, BodyStart> starts;
  final Map<BodyField, String> texts;

  const new({
    required this.request,
    required this.fields,
    required this.today,
    required this.starts,
    required this.texts,
  });

  @override
  State<_CheckInForm> createState() => _CheckInFormState();
}

class _CheckInFormState extends State<_CheckInForm> {
  late final Map<BodyField, TextEditingController> _controllers;
  final _note = TextEditingController();
  final _sending = ValueNotifier(false);

  @override
  void initState() {
    super.initState();
    _controllers = {
      for (final field in widget.fields) field: TextEditingController(text: widget.texts[field]),
    };
  }

  @override
  void dispose() {
    _note.dispose();
    _sending.dispose();
    for (final each in _controllers.values) {
      each.dispose();
    }
    super.dispose();
  }

  Future<void> _send() async {
    final preferences = Preferences.of(context);
    final values = {
      for (final MapEntry(key: field, value: controller) in _controllers.entries)
        if (parseBodyNumber(controller.text) case final double shown) field: field.stored(shown, preferences),
    };
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final failed = L.of(context).bodyCheckInSendFailed;
    final body = Body.of(context);
    final checkIns = CheckIns.of(context);
    _sending.value = true;
    try {
      await checkIns.send(
        widget.request.connectionId,
        dueOn: widget.request.openDue(widget.today),
        values: values,
        note: _note.text,
      );
      // the client's own numbers too: a check-in is a copy of them
      await body.logAll(widget.today, values);
      navigator.pop();
    } catch (error, stacktrace) {
      reportHealthFailure(error, stacktrace: stacktrace);
      messenger.showSnackBar(SnackBar(content: Text(failed)));
    } finally {
      if (mounted) _sending.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme) = Theme.of(context);
    final body = Body.of(context);

    return Padding(
      padding: .only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const .fromLTRB(16, 20, 16, 16),
        child: Column(
          key: AppKeys.checkInForm,
          mainAxisSize: .min,
          crossAxisAlignment: .stretch,
          spacing: 12,
          children: [
            Semantics(header: true, child: Text(l.bodyCheckInTitle, style: textTheme.titleMedium)),
            Text(checkInStanding(l, widget.request, today: widget.today), style: textTheme.bodyMedium),
            for (final field in widget.fields)
              BodyFieldInput(
                field: field,
                controller: _controllers[field]!,
                before: body.before(field, widget.today)?.value ?? body.latest(field)?.value,
                source: widget.starts[field]?.source,
              ),
            TextField(
              key: AppKeys.checkInNote,
              controller: _note,
              minLines: 2,
              maxLines: 5,
              maxLength: 1000,
              decoration: InputDecoration(labelText: l.bodyCheckInNote, border: const OutlineInputBorder()),
            ),
            ValueListenableBuilder<bool>(
              valueListenable: _sending,
              builder: (context, sending, _) => PrimaryButton.wide(
                key: AppKeys.checkInSend,
                onPressed: switch (sending) {
                  true => null,
                  false => _send,
                },
                child: Center(child: Text(l.bodyCheckInSend)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

part of 'body.dart';

/// How often a coach asks, in a sentence.
String _checkInEvery(L l, CheckInCadence every) {
  return switch (every) {
    .week => l.bodyCheckInWeekly,
    .twoWeeks => l.bodyCheckInTwoWeeks,
    .halfMonth => l.bodyCheckInHalfMonth,
    .month => l.bodyCheckInMonthly,
  };
}

/// When a check-in went, as a sentence: today and yesterday their own words,
/// not a label set into one.
String _checkInSentOn(L l, DateTime at) {
  return switch (_bodyDaysBetween(at, clock.now())) {
    0 => l.bodyCheckInSentToday,
    1 => l.bodyCheckInSentYesterday,
    _ => l.bodyCheckInSent(_bodyDayLabel(l, at)),
  };
}

/// Where a schedule stands for its client today: due, late, or next.
String checkInStanding(L l, CheckInRequest request, {DateTime? today}) {
  final now = today ?? clock.now();
  final day = DateTime(now.year, now.month, now.day);
  return switch ((request.openDue(day), request.nextDue(day))) {
    // nothing comes due meanwhile: said once, not as how often
    _ when request.paused => l.bodyCheckInPausedHere,
    (final DateTime due, _) when due == day => l.bodyCheckInDueToday,
    (final DateTime due, _) when _bodyDaysBetween(due, now) == 1 => l.bodyCheckInDueYesterday,
    (final DateTime due, _) => l.bodyCheckInLate(_bodyDayLabel(l, due)),
    (null, final DateTime next) => l.bodyCheckInNext(_bodyDayLabel(l, next)),
    (null, null) => _checkInEvery(l, request.schedule.every),
  };
}

/// A coach's request on the client's Body page (#910): how often, where it
/// stands, the way to fill it in, whether to be reminded, and what was sent.
class _CheckInCard extends StatelessWidget {
  final CheckInRequest request;

  const new({required this.request});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final checkIns = CheckIns.watch(context);
    final sent = checkIns.sentOn(request.connectionId);
    final quiet = textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant);
    final standing = checkInStanding(l, request);
    final every = _checkInEvery(l, request.schedule.every);

    return Padding(
      padding: const .fromLTRB(16, 16, 16, 0),
      // a Material, so the rows' ink shows on it
      child: Material(
        key: AppKeys.checkInCard(request.connectionId),
        color: colorScheme.surfaceContainer,
        borderRadius: const .all(.circular(12)),
        clipBehavior: .antiAlias,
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
                        Text(standing, style: textTheme.bodyMedium),
                      ],
                    ),
                  ),
                  switch (request.fields) {
                    OpenedTo(value: final fields) => PrimaryButton.shrunk(
                      key: AppKeys.checkInFill,
                      onPressed: () => _showCheckInForm(context, request: request, fields: fields),
                      child: Text(l.bodyCheckInFill),
                    ),
                    StillLocked() || NeverOpens() => const SizedBox.shrink(),
                  },
                ],
              ),
              // how often, said once: where it stands may say it already
              if (standing != every)
                Padding(
                  padding: const .only(left: 36),
                  child: Text(every, style: quiet),
                ),
              if (request.fields case StillLocked())
                Padding(
                  padding: const .only(left: 36),
                  // out of reach is not a key that is missing
                  child: Text(request.unreached ? l.bodyCheckInOffline : l.bodyCheckInLocked, style: quiet),
                ),
              // sealed so this device can never open it: only the coach
              // setting it again mends that
              if (request.fields case NeverOpens())
                Padding(
                  padding: const .only(left: 36),
                  child: Text(l.bodyCheckInNeverOpens, style: quiet),
                ),
              SwitchListTile.adaptive(
                key: AppKeys.checkInReminders,
                contentPadding: const .only(left: 36, right: 8),
                // its ink inside the card: rounded, as the card is, not cut square
                shape: const RoundedRectangleBorder(borderRadius: .all(.circular(12))),
                title: Text(l.bodyCheckInReminders, style: textTheme.bodyMedium),
                // the client's choice, whatever Body and Your coach let the
                // server do with it
                value: checkIns.remindsOf(request.connectionId),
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
                  // sent only once the coach has it: before, it waits, or it was
                  // refused and waits for a try again
                  title: Text(switch ((each.pending, each.refused)) {
                    // taken back here, and the server said no: the coach has it
                    _ when each.removing => l.bodyCheckInNotTakenBack,
                    (true, true) => l.bodyCheckInNotSent,
                    (true, false) => l.bodyCheckInWaiting,
                    (false, _) => _checkInSentOn(l, each.checkIn.sentAt.toLocal()),
                  }),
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
                  trailing: Row(
                    mainAxisSize: .min,
                    children: [
                      if (each.refused)
                        IconButton(
                          key: AppKeys.checkInRetry(each.id),
                          tooltip: l.retry,
                          onPressed: () => unawaited(checkIns.retry(each.id)),
                          icon: const Icon(Icons.refresh_rounded),
                        ),
                      if (!each.removing)
                        IconButton(
                          tooltip: l.bodyCheckInTakeBack,
                          onPressed: () => _takeBack(context, each.id),
                          icon: const Icon(Icons.undo_rounded),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Takes back the check-in [id]; a failure is reported as health data and
/// said.
Future<void> _takeBack(BuildContext context, String id) async {
  final messenger = ScaffoldMessenger.of(context);
  final failed = L.of(context).bodySaveFailed;
  try {
    await CheckIns.of(context).takeBack(id);
  } catch (error, stacktrace) {
    reportHealthFailure(error, stacktrace: stacktrace);
    messenger.snack(failed);
  }
}

/// The date a check-in sent [today] answers: the one due that nothing answers
/// yet, or the next one when it is at most [_early] away (the server takes an
/// early answer and waits for its date); null when none is that close.
DateTime? _checkInAnswers(CheckInRequest request, DateTime today) {
  if (request.openDue(today) case final DateTime due) return due;
  return switch (request.nextDue(today)) {
    final DateTime next when _bodyDaysBetween(today, next) <= _early => next,
    _ => null,
  };
}

const _early = 2;

/// The check-in form: each field the coach asks for, starting where
/// [_bodyStarts] says, a note, and Send. Sending also logs the numbers as the
/// client's own, on today.
Future<void> _showCheckInForm(
  BuildContext context, {
  required CheckInRequest request,
  required List<BodyField> fields,
}) {
  final now = clock.now();
  final today = DateTime(now.year, now.month, now.day);
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: dialogWidth),
    // health values, on the root navigator, outside the page's redaction
    builder: (_) => RedactedInCapture(
      child: _CheckInForm(
        request: request,
        fields: fields,
        today: today,
        // what is sent is today's: only today's own numbers start written
        // in; an older one is a hint, never sent unless written again, as in
        // every Body form
        starts: _bodyFormStarts(context, fields, today),
      ),
    ),
  );
}

class _CheckInForm extends StatefulWidget {
  final CheckInRequest request;
  final List<BodyField> fields;
  final DateTime today;
  final Map<BodyField, ({_BodyStart start, String text, String? hint})> starts;

  const new({
    required this.request,
    required this.fields,
    required this.today,
    required this.starts,
  });

  @override
  State<_CheckInForm> createState() => _CheckInFormState();
}

class _CheckInFormState extends State<_CheckInForm> {
  late final Map<BodyField, TextEditingController> _controllers;
  final _note = TextEditingController();
  final _sending = ValueNotifier(false);
  final _failed = ValueNotifier(false);

  @override
  void initState() {
    super.initState();
    _controllers = {
      for (final field in widget.fields) field: TextEditingController(text: widget.starts[field]?.text),
    };
  }

  @override
  void dispose() {
    _note.dispose();
    _sending.dispose();
    _failed.dispose();
    for (final each in _controllers.values) {
      each.dispose();
    }
    super.dispose();
  }

  /// What the form says, in stored units: an untouched field its start as it
  /// was, so a unit's rounding never moves it.
  Map<BodyField, double> _values(Preferences preferences, String locale) {
    return {
      for (final MapEntry(key: field, value: controller) in _controllers.entries)
        if (_parseBodyNumber(controller.text, locale, field) case final double shown)
          field: switch (widget.starts[field]) {
            (start: (value: final double value, source: _, onDay: _), :final text, hint: _)
                when text == controller.text =>
              value,
            _ => field.stored(shown, preferences),
          },
    };
  }

  Future<void> _send() async {
    final preferences = Preferences.of(context);
    final values = _values(preferences, L.of(context).localeName);
    // the client's own, kept as Body keeps them: only what they wrote or
    // changed, and a health reading they kept as it started
    final own = {
      for (final MapEntry(key: field, value: value) in values.entries)
        if (_bodyKeeps(field, widget.starts[field], _controllers[field]!.text, day: widget.today)) field: value,
    };
    final body = Body.of(context);
    final checkIns = CheckIns.of(context);
    // this sheet, and where to offer the recovery key from once it's gone
    final route = ModalRoute.of(context);
    final host = Navigator.of(context, rootNavigator: true).context;
    _sending.value = true;
    _failed.value = false;
    try {
      await checkIns.send(
        widget.request.connectionId,
        dueOn: _checkInAnswers(widget.request, widget.today),
        values: values,
        note: _note.text,
      );
    } catch (error, stacktrace) {
      reportHealthFailure(error, stacktrace: stacktrace);
      if (mounted) {
        _failed.value = true;
        _sending.value = false;
      }
      return;
    }
    // sent: the form closes, if it is still open, whatever logging the
    // numbers as the client's own comes to, which is no reason to send again;
    // this sheet, whatever is over it, never what is under it
    if (mounted && route != null && route.isActive) Navigator.of(context).removeRoute(route);
    try {
      await body.logAll(widget.today, own);
      // what the device holds is worth a way back, as after Body's own save
      if (host.mounted && own.isNotEmpty) unawaited(offerRecoveryKey(host, onError: reportHealthFailure));
    } catch (error, stacktrace) {
      reportHealthFailure(error, stacktrace: stacktrace);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final body = Body.of(context);
    final answers = _checkInAnswers(widget.request, widget.today);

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
            // sent now, it answers no date: said before it goes
            if (answers == null)
              Text(
                l.bodyCheckInAnswersNone,
                key: AppKeys.checkInAnswersNone,
                style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
              ),
            for (final field in widget.fields)
              _BodyFieldInput(
                field: field,
                controller: _controllers[field]!,
                before: body.before(field, widget.today)?.value ?? body.latest(field)?.value,
                source: widget.starts[field]?.start.source,
                hint: widget.starts[field]?.hint,
              ),
            TextField(
              key: AppKeys.checkInNote,
              controller: _note,
              minLines: 2,
              maxLines: 5,
              maxLength: 1000,
              // and never more than sealing takes, however many bytes each is
              inputFormatters: const [_NoteFits()],
              decoration: InputDecoration(labelText: l.bodyCheckInNote, border: const OutlineInputBorder()),
            ),
            ValueListenableBuilder<bool>(
              valueListenable: _failed,
              builder: (context, failed, _) => switch (failed) {
                true => Text(l.bodyCheckInSendFailed, style: textTheme.bodyMedium?.copyWith(color: colorScheme.error)),
                false => const SizedBox.shrink(),
              },
            ),
            ListenableBuilder(
              listenable: Listenable.merge([_sending, _note, ..._controllers.values]),
              builder: (context, _) {
                final typed = _controllers.entries;
                // something to send, and nothing that isn't a number
                final ready =
                    (typed.any((each) => _parseBodyNumber(each.value.text, l.localeName, each.key) != null) ||
                        _note.text.trim().isNotEmpty) &&
                    !typed.any((each) => _bodyNumberInvalid(each.value.text, l.localeName, each.key));
                return PrimaryButton.wide(
                  key: AppKeys.checkInSend,
                  onPressed: !_sending.value && ready ? _send : null,
                  child: Center(child: Text(l.bodyCheckInSend)),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// Keeps a check-in's note to what sealing takes ([CheckIns.noteFits]): what
/// goes past it is cut at the last whole character that fits.
class _NoteFits extends TextInputFormatter {
  const new();

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    if (CheckIns.noteFits(newValue.text)) return newValue;
    // what was there stays, before and after where it changed; of what went
    // in, as much as fits: a paste cut to fit, an insert that never pushes
    // the end off
    final (before, after) = (oldValue.text.characters.toList(), newValue.text.characters.toList());
    final head = Iterable<int>.generate(
      before.length < after.length ? before.length : after.length,
    ).takeWhile((index) => before[index] == after[index]).length;
    final tail = Iterable<int>.generate(
      (before.length < after.length ? before.length : after.length) - head,
    ).takeWhile((index) => before[before.length - 1 - index] == after[after.length - 1 - index]).length;
    final (prefix, inserted, suffix) = (
      after.take(head).toList(),
      after.sublist(head, after.length - tail),
      after.sublist(after.length - tail),
    );
    int cost(String each) => utf8.encode(jsonEncode(each)).length - 2;
    // the quotes around it once, and what stays either side
    final kept = 2 + [...prefix, ...suffix].fold(0, (sum, each) => sum + cost(each));
    final (_, fitting, _) = inserted.fold((kept, 0, false), (fit, each) {
      final (used, count, full) = fit;
      return switch (full || used + cost(each) > CheckIns.noteMostBytes) {
        true => (used, count, true),
        false => (used + cost(each), count + 1, false),
      };
    });
    final text = [...prefix, ...inserted.take(fitting), ...suffix].join();
    // what stood didn't fit either (a change that only took away): as it is
    if (!CheckIns.noteFits(text)) return oldValue;
    return TextEditingValue(
      text: text,
      selection: .collapsed(offset: [...prefix, ...inserted.take(fitting)].join().length),
    );
  }
}

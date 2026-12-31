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
    // the server saves a schedule only for a live connection: paused, one is
    // neither asked for nor changed, only stopped
    final paused = context.select<Coaching, bool>(
      (coaching) => coaching.all.any((each) => each.connectionId == connectionId && each.status == .paused),
    );
    // never read on this launch: read now
    if (checkIns.status == .idle) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted && CheckIns.of(context).status == .idle) unawaited(CheckIns.of(context).load());
      });
    }

    // what a client sent is theirs: never in a screenshot of the app; and on
    // screen, no push says one came
    return InView(
      subject: (.client, connectionId),
      child: RedactedInCapture(
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            _Heading(l.bodyCheckIns),
            switch ((request, checkIns.status, checkIns.hasRead)) {
              (final CheckInRequest request, _, _) => ListTile(
                key: AppKeys.coachingCheckInSchedule,
                leading: const Icon(Icons.assignment_outlined),
                title: Text(_coachEvery(l, request.schedule.every)),
                subtitle: switch (request.fields) {
                  // saved here, not yet on the server: said the quiet way a
                  // check-in says it
                  OpenedTo(value: final fields) when checkIns.scheduleOwed(connectionId) => Text(
                    '${[for (final field in fields) field.label(l)].join(', ')} · ${l.bodyCheckInWaiting}',
                    maxLines: 2,
                    overflow: .ellipsis,
                  ),
                  OpenedTo(value: final fields) => Text(
                    [for (final field in fields) field.label(l)].join(', '),
                    maxLines: 2,
                    overflow: .ellipsis,
                  ),
                  // not opened here yet: no thread, no key, or offline; it
                  // opens once it can
                  StillLocked() => Text(l.bodyCheckInScheduleNotOpened, style: quiet),
                  // sealed so this device never opens it: Stop, and asking
                  // again, is the way out
                  NeverOpens() => Text(l.bodyCheckInScheduleNeverOpens, style: quiet),
                },
                // fields this device can never read can't be changed into
                // others, but the schedule can still be stopped; one that
                // simply hasn't opened yet waits for it
                trailing: switch (request.fields) {
                  OpenedTo() || NeverOpens() when paused => IconButton(
                    key: AppKeys.coachingCheckInStop,
                    tooltip: l.bodyCheckInStop,
                    onPressed: () => _stopPaused(context, connectionId),
                    icon: const Icon(Icons.stop_circle_outlined),
                  ),
                  // an older copy, while the newer opens: nothing to change from
                  OpenedTo() when request.stale => null,
                  OpenedTo() => IconButton(
                    key: AppKeys.coachingCheckInEdit,
                    tooltip: l.bodyCheckInEdit,
                    onPressed: () => _showScheduleEditor(context, connectionId: connectionId, request: request),
                    icon: const Icon(Icons.edit_outlined),
                  ),
                  StillLocked() => null,
                  NeverOpens() => IconButton(
                    key: AppKeys.coachingCheckInStop,
                    tooltip: l.bodyCheckInStop,
                    onPressed: () => _stopUnread(context, connectionId),
                    icon: const Icon(Icons.stop_circle_outlined),
                  ),
                },
              ),
              // none, as far as the schedules' last read from the server says:
              // ask, while another reads or a feed failed after it. Only a read
              // of the server says there is none: this device's alone may not
              // know of one set elsewhere
              (null, _, _) when paused => Padding(
                padding: const .symmetric(horizontal: 16),
                child: InfoPlaque(words: l.bodyCheckInPaused, icon: Icons.pause_circle_outline_rounded),
              ),
              (null, .loaded || .loading || .failed, true) => Padding(
                padding: const .symmetric(horizontal: 16),
                child: Align(
                  alignment: .centerLeft,
                  child: QuietButton(
                    key: AppKeys.coachingCheckInAsk,
                    icon: Icons.assignment_outlined,
                    onPressed: () => _showScheduleEditor(context, connectionId: connectionId),
                    child: Text(l.bodyCheckInAsk),
                  ),
                ),
              ),
              // a read of this device alone, the server out of reach: said, and
              // read again when asked
              (null, .loaded, false) when checkIns.offline => Padding(
                padding: const .symmetric(horizontal: 16),
                child: InfoPlaque(
                  words: l.bodyCheckInCoachOffline,
                  icon: Icons.cloud_off_rounded,
                  actions: [
                    PlaqueAction(
                      key: AppKeys.coachingCheckInRetry,
                      label: l.retry,
                      icon: Icons.refresh_rounded,
                      onPressed: () => unawaited(CheckIns.of(context).load(again: true)),
                    ),
                  ],
                ),
              ),
              // the schedules' read failed: that says nothing of whether there
              // is one, so never Ask over what the server may hold
              (null, .failed, false) => Padding(
                padding: const .symmetric(horizontal: 16),
                child: Align(
                  alignment: .centerLeft,
                  child: QuietButton(
                    key: AppKeys.coachingCheckInRetry,
                    icon: Icons.refresh_rounded,
                    // read afresh, never joined to the load that failed
                    onPressed: () => unawaited(CheckIns.of(context).load(again: true)),
                    child: Text(l.retry),
                  ),
                ),
              ),
              (null, .idle, _) || (null, .loaded || .loading, false) => const Padding(
                padding: .symmetric(horizontal: 16, vertical: 8),
                child: Align(alignment: .centerLeft, child: CircularProgressIndicator.adaptive()),
              ),
            },
            // none held means none sent only once the server said so
            if (request != null && sent.isEmpty)
              Padding(
                // under the schedule row's text, past its leading icon
                padding: const .fromLTRB(56, 0, 16, 8),
                // a read that failed, its own or the schedules' before it, offers
                // Retry; one that can't reach the server says so; only one still
                // on its way spins
                child: switch ((
                  checkIns.feedFailed(connectionId) || (checkIns.status == .failed && !checkIns.feedRead(connectionId)),
                  checkIns.feedRead(connectionId),
                )) {
                  (true, _) => Align(
                    alignment: .centerLeft,
                    child: QuietButton(
                      key: AppKeys.coachingCheckInFeedRetry,
                      icon: Icons.refresh_rounded,
                      onPressed: () => unawaited(CheckIns.of(context).load(again: true)),
                      child: Text(l.retry),
                    ),
                  ),
                  (false, true) => Text(l.bodyCheckInNoneYet, style: quiet),
                  _ when checkIns.offline => Text(l.bodyCheckInCoachOffline, style: quiet),
                  (false, false) => const Align(
                    alignment: .centerLeft,
                    child: CircularProgressIndicator.adaptive(),
                  ),
                },
              ),
            for (final each in sent.take(_checkInsListed))
              _SentRow(sent: each, threadHeld: checkIns.threadHeld(connectionId)),
            // every one reachable: the rest in a list of its own
            if (sent.length > _checkInsListed)
              ListTile(
                key: AppKeys.coachingCheckInAll,
                leading: const Icon(Icons.list_rounded),
                title: Text(l.bodyCheckInAll(sent.length)),
                onTap: () => _showAll(context, connectionId),
              ),
          ],
        ),
      ),
    );
  }
}

/// Each client's Stopped snack, with its Undo, while it may be up: what a
/// refusal of that stop closes, and nothing else on screen.
final _stopped = <String, _StoppedSnack>{};

/// A Stopped snack said for a connection: up, waiting behind another, or
/// withdrawn before its turn.
class _StoppedSnack {
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? controller;
  var up = false;
  var withdrawn = false;
}

/// Says [connectionId]'s schedule stopped, with [action], until a refusal
/// takes it back.
void _sayStopped(ScaffoldMessengerState messenger, String connectionId, String said, SnackBarAction? action) {
  final stopped = _StoppedSnack();
  _stopped[connectionId] = stopped;
  final controller = stopped.controller = messenger.snackOf(
    _WhenUp(stopped, child: Text(said)),
    action: action,
    // its Undo there long enough to reach, and as wide as a dialog, not the
    // window over the rail
    duration: const Duration(seconds: 8),
    width: min(dialogWidth, MediaQuery.sizeOf(messenger.context).width - 32),
  );
  // gone, however it went: nothing left to close
  unawaited(
    controller.closed.then((_) {
      if (identical(_stopped[connectionId], stopped)) _stopped.remove(connectionId);
    }),
  );
}

/// The schedules an editor is open on: a refusal is said there, not again.
final _editorsOpen = <String, int>{};

/// Whether a schedule editor is open on [connectionId].
bool scheduleEditorOpen(String connectionId) => (_editorsOpen[connectionId] ?? 0) > 0;

/// Takes back [connectionId]'s Stopped snack: closed if it is the one up,
/// and if it still waits its turn, closed as that comes. Never another
/// snack: a refusal says what is so in its place.
void closeStoppedSnack(String connectionId) {
  final stopped = _stopped.remove(connectionId);
  if (stopped == null) return;
  stopped.withdrawn = true;
  if (stopped.up) stopped.controller?.close();
}

/// Marks [stopped] up once its snack shows, and closes it at once when it
/// was withdrawn while it waited.
class _WhenUp extends StatefulWidget {
  final _StoppedSnack stopped;
  final Widget child;

  const new(this.stopped, {required this.child});

  @override
  State<_WhenUp> createState() => _WhenUpState();
}

class _WhenUpState extends State<_WhenUp> {
  @override
  void initState() {
    super.initState();
    final stopped = widget.stopped;
    stopped.up = true;
    if (stopped.withdrawn) {
      WidgetsBinding.instance.addPostFrameCallback((_) => stopped.controller?.close());
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// How many check-ins the section lists before "All check-ins".
const _checkInsListed = 6;

/// Every check-in [sent] holds, newest first, each opening as on the page:
/// hidden from screenshots, as the page is.
Future<void> _showAll(BuildContext context, String connectionId) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: dialogWidth),
    // still their page in view while it is open: no note says one came
    builder: (context) => InView(
      subject: (.client, connectionId),
      child: RedactedInCapture(
        child: Builder(
          builder: (context) {
            // as they are now, whatever arrives while it is open; built as
            // each scrolls in, however many there are
            final checkIns = CheckIns.watch(context);
            final sent = checkIns.sentOn(connectionId);
            // the schedule unopened too: no thread here, rather than a key
            final threadHeld = checkIns.threadHeld(connectionId);
            return ListView.builder(
              shrinkWrap: true,
              padding: const .symmetric(vertical: 16),
              itemCount: sent.length,
              itemBuilder: (context, index) => _SentRow(sent: sent[index], threadHeld: threadHeld),
            );
          },
        ),
      ),
    ),
  );
}

/// A check-in's title by when it came: today and yesterday their own words,
/// not a label set into a sentence.
String _checkInFrom(L l, DateTime at) {
  // counted by dates, so a change of the clocks between them never shifts it
  return switch (bodyDaysBetween(at, clock.now())) {
    0 => l.bodyCheckInFromToday,
    1 => l.bodyCheckInFromYesterday,
    _ => l.bodyCheckInFrom(bodyDayLabel(l, at)),
  };
}

/// One check-in a client sent: when, and what, once it opens here.
class _SentRow extends StatelessWidget {
  final SentCheckIn sent;

  /// Whether this device holds the thread the check-in is sealed in.
  final bool threadHeld;

  const new({required this.sent, this.threadHeld = true});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    // a change of units shows at once
    final preferences = Preferences.watch(context);
    final each = sent;
    return ListTile(
      key: AppKeys.coachingCheckIn(each.id),
      leading: const Icon(Icons.assignment_turned_in_outlined),
      title: Text(bodyDayLabel(l, each.checkIn.sentAt.toLocal())),
      subtitle: switch (each.opened) {
        OpenedTo(:final value) => Text(
          [
            for (final MapEntry(key: field, value: number) in value.values.entries)
              '${field.label(l)} ${field.format(number, preferences, l)}',
          ].join(' · '),
          maxLines: 2,
          overflow: .ellipsis,
        ),
        // no thread here to open it with: the schedule's own words; else a key
        // still to come from their device
        StillLocked() when !threadHeld => Text(l.bodyCheckInScheduleNotOpened),
        StillLocked() => Text(l.bodyCheckInWaitingKey),
        // sealed so this device never opens it: said, not left blank
        NeverOpens() => Text(l.bodyCheckInNeverOpensHere),
      },
      // the way into one this device can read, and only that
      trailing: switch (each.opened) {
        OpenedTo() => const Icon(Icons.chevron_right_rounded),
        StillLocked() || NeverOpens() => null,
      },
      onTap: switch (each.opened) {
        OpenedTo() => () => _showCheckIn(context, each),
        StillLocked() || NeverOpens() => null,
      },
    );
  }
}

/// Stops a schedule this device can't read: nothing to put back, so it asks
/// first.
Future<void> _stopUnread(BuildContext context, String connectionId) async {
  final l = L.of(context);
  final checkIns = CheckIns.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final sure = await confirmDestructive(
    context,
    title: l.bodyCheckInStop,
    body: l.bodyCheckInStopUnread,
    confirm: l.bodyCheckInStop,
    cancel: l.cancel,
    key: AppKeys.coachingCheckInStopConfirm,
  );
  if (!sure) return;
  try {
    await checkIns.stopSchedule(connectionId);
  } catch (error, stacktrace) {
    reportHealthFailure(error, stacktrace: stacktrace);
    messenger.snack(l.bodyCheckInScheduleFailed);
  }
}

/// Stops a paused client's schedule, once sure: asked for again only once
/// the coaching resumes, so no Undo is offered.
Future<void> _stopPaused(BuildContext context, String connectionId) async {
  final l = L.of(context);
  final checkIns = CheckIns.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final sure = await confirmDestructive(
    context,
    title: l.bodyCheckInStop,
    body: l.bodyCheckInPaused,
    confirm: l.bodyCheckInStop,
    cancel: l.cancel,
    key: AppKeys.coachingCheckInStopConfirm,
  );
  if (!sure) return;
  try {
    await checkIns.stopSchedule(connectionId);
  } catch (error, stacktrace) {
    reportHealthFailure(error, stacktrace: stacktrace);
    messenger.snack(l.bodyCheckInScheduleFailed);
  }
}

/// How often a coach asks: the house picker, segments where they fit and a
/// menu where they don't; told disabled, and still, while a change runs.
class _Cadence extends StatelessWidget {
  final CheckInCadence every;
  final ValueChanged<CheckInCadence>? onChanged;

  const new({required this.every, this.onChanged});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final changes = onChanged;
    final enabled = changes != null;
    return Semantics(
      enabled: enabled,
      child: Opacity(
        opacity: enabled ? 1 : .5,
        child: IgnorePointer(
          ignoring: !enabled,
          child: FixedLengthSettingPicker<CheckInCadence>(
            key: AppKeys.coachingCheckInCadence,
            title: l.bodyCheckInHowOften,
            value: every,
            labels: {for (final cadence in CheckInCadence.values) cadence: _coachEvery(l, cadence)},
            onValueChanged: (picked) {
              if (picked != null) changes?.call(picked);
            },
          ),
        ),
      ),
    );
  }
}

/// How often a coach asks, as the coach reads it.
String _coachEvery(L l, CheckInCadence every) {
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
Future<void> _showCheckIn(BuildContext context, SentCheckIn shown) {
  final l = L.of(context);
  if (shown.opened is! OpenedTo) return Future.value();
  final connectionId = shown.checkIn.connectionId;
  return showBrandedDialog(
    context,
    title: Text(_checkInFrom(l, shown.checkIn.sentAt.toLocal())),
    scrollable: true,
    content: InView(
      subject: (.client, connectionId),
      child: RedactedInCapture(
        // as wide as a dialog gets, which the dialog narrows on a phone
        child: SizedBox(
          width: dialogWidth,
          // as it is now, and what came before it: whatever arrives while open
          child: Builder(
            builder: (context) {
              final checkIns = CheckIns.watch(context);
              // a change of units shows at once, the dialog open
              final preferences = Preferences.watch(context);
              final all = checkIns.sentOn(connectionId);
              // taken back, or gone, while open: nothing of it is left to show
              final checkIn = all.where((each) => each.id == shown.id).firstOrNull;
              if (checkIn == null) {
                final route = ModalRoute.of(context);
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (route != null && route.isActive) route.navigator?.removeRoute(route);
                });
                return const SizedBox.shrink();
              }
              final opened = switch (checkIn.opened) {
                OpenedTo(:final value) => value,
                StillLocked() || NeverOpens() => null,
              };
              if (opened == null) return const SizedBox.shrink();
              // oldest first, as a chart reads
              final history = [
                for (final each in all.reversed)
                  if (each.opened case OpenedTo(:final value))
                    (at: each.checkIn.sentAt.toLocal(), values: value.values),
              ];
              return Column(
                key: AppKeys.coachingCheckInDetail,
                mainAxisSize: .min,
                crossAxisAlignment: .stretch,
                spacing: 8,
                children: [
                  for (final MapEntry(key: field, value: number) in opened.values.entries) ...[
                    Text(field.label(l), style: Theme.of(context).textTheme.titleSmall),
                    // from the nearest earlier check-in that has it
                    Text(switch (checkIns.movedFrom(checkIn.checkIn.connectionId, checkIn.id, field)) {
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
              );
            },
          ),
        ),
      ),
    ),
    actions: [
      // the dialog's own context: the row it opened from may be gone
      Builder(
        builder: (dialog) => QuietButton(
          onPressed: () => Navigator.of(dialog).pop(),
          child: Text(l.close),
        ),
      ),
    ],
  );
}

/// Sets or changes a client's check-in schedule: how often, from when, and
/// which fields it asks for, a coach's own among them, or stops it.
Future<void> _showScheduleEditor(BuildContext context, {required String connectionId, CheckInRequest? request}) {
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

  /// A save, a stop or a field being kept: one at a time.
  final _busy = ValueNotifier(false);

  /// What failed last, said in the sheet: a snack would go under it.
  final _failed = ValueNotifier(false);

  /// The coach's own fields added in this editor: rows to check or uncheck,
  /// whatever the schedule asks for so far.
  final _added = <CustomField>[];

  /// A field added again under a name already asked for, kept as it was:
  /// said in the sheet, which a snack would go under.
  /// [of] says whose it was: one Heart knows, one this schedule asks for, or
  /// one of the coach's own another schedule has.
  final _kept = ValueNotifier<({String name, String? unit, _Kept of})?>(null);

  /// How many changes made elsewhere the schedule had when this opened.
  late final int _elsewhereAtOpen;

  /// Whether the schedule is still as this editor opened it, as far as
  /// other devices go: one changed elsewhere since would be saved over with
  /// the older copy. This device's own changes landing, sealing or being
  /// sealed again are no change.
  bool _asOpened(CheckInRequest? now, int elsewhere, {required bool unknown}) =>
      elsewhere == _elsewhereAtOpen && !unknown && !(now?.stale ?? false);

  @override
  void initState() {
    super.initState();
    _elsewhereAtOpen = CheckIns.of(context).changesElsewhere(widget.connectionId);
    _editorsOpen.update(widget.connectionId, (open) => open + 1, ifAbsent: () => 1);
    _open = true;
    // a refusal of this device's own change, while open: said as one
    _refusals = CheckIns.of(context).scheduleRefusals.listen((connectionId) {
      if (connectionId == widget.connectionId && mounted) _failed.value = true;
    });
    final now = clock.now();
    _every = ValueNotifier(widget.request?.schedule.every ?? .week);
    _startsOn = ValueNotifier(widget.request?.schedule.startsOn ?? DateTime(now.year, now.month, now.day));
    _fields = ValueNotifier(switch (widget.request?.fields) {
      OpenedTo(value: final fields) => fields,
      _ => const [KnownField(.bodyWeight)],
    });
  }

  StreamSubscription<String>? _refusals;

  /// Whether this editor still counts as open on its schedule.
  var _open = false;

  void _closed() {
    if (!_open) return;
    _open = false;
    _editorsOpen.update(widget.connectionId, (open) => open - 1);
  }

  @override
  void dispose() {
    _closed();
    unawaited(_refusals?.cancel());
    _every.dispose();
    _startsOn.dispose();
    _fields.dispose();
    _busy.dispose();
    _failed.dispose();
    _kept.dispose();
    super.dispose();
  }

  /// The fields this schedule asked for when it opened, when it opened.
  Iterable<BodyField> get _askedBefore => switch (widget.request?.fields) {
    OpenedTo(value: final fields) => fields,
    _ => const <BodyField>[],
  };

  void _toggle(BodyField field, bool on) {
    final others = [..._fields.value.where((each) => each != field)];
    _fields.value = on ? [...others, field] : others;
    // what was said of the last one added is no news once the rows change
    _kept.value = null;
  }

  Future<void> _addField() async {
    final l = L.of(context);
    final checkIns = CheckIns.of(context);
    final named = await showBrandedDialog<({String name, String? unit})>(
      context,
      title: Text(l.bodyCustomFieldAdd),
      content: const _OwnFieldForm(),
      // at a large text size, with the keyboard up, the form scrolls
      scrollable: true,
    );
    if (named == null || !mounted) return;
    // the coach's own, kept with the coaching: in the schedule it is saved
    // in, where the coach's other devices open it too
    // a name Heart knows is that number, its history Body's own
    final typed = named.name.trim().toLowerCase();
    final known = [
      for (final metric in BodyMetric.values) KnownField(metric),
    ].where((each) => each.label(l).toLowerCase() == typed).firstOrNull;
    // what this editor asks for, or the schedule did: only that is already
    // asked for
    final shown = {..._fields.value, ..._askedBefore};
    if (known != null) {
      final already = shown.contains(known);
      _toggle(known, true);
      // in its own unit, not the one typed: said, when one was, and whether
      // it was asked for already
      _kept.value = switch (named.unit) {
        final String _ => (
          name: known.label(l),
          unit: known.unit(l, Preferences.of(context)),
          of: already ? _Kept.asked : _Kept.heart,
        ),
        null => null,
      };
      return;
    }
    // a name already asked for here, or kept before, is that field again
    // among every own field this editor shows: checked, added here, or the
    // schedule's own
    final among = {...shown.whereType<CustomField>(), ..._added};
    final field = checkIns.newField(named.name, unit: named.unit, among: among);
    // a row of its own from here on, checked or not
    if (!_added.contains(field)) _added.add(field);
    _toggle(field, true);
    // kept as it was: its unit stays, or its having none, and that is said
    // asked for here already, or a field of the coach's another schedule has
    final here = among.contains(field);
    _kept.value = switch (field.unit == named.unit) {
      true => null,
      false => (name: field.name, unit: field.unit, of: here ? _Kept.asked : _Kept.yours),
    };
  }

  /// Runs [step], one at a time: a failure is reported as health data and
  /// said in the sheet.
  Future<void> _run(Future<void> Function() step) async {
    _busy.value = true;
    _failed.value = false;
    try {
      await step();
    } catch (error, stacktrace) {
      reportHealthFailure(error, stacktrace: stacktrace);
      if (mounted) _failed.value = true;
    } finally {
      if (mounted) _busy.value = false;
    }
  }

  /// Closes this editor, once what it did landed: unless it was closed
  /// already, when there is nothing of it left to close.
  void _close() {
    if (!mounted) return;
    // gone from the screen from here on, whatever its route's animation
    _closed();
    // this sheet's own route, whatever is over it
    if (ModalRoute.of(context) case final ModalRoute<Object?> route) Navigator.of(context).removeRoute(route);
  }

  Future<void> _save() async {
    final checkIns = CheckIns.of(context);
    await _run(() async {
      await checkIns.setSchedule(
        widget.connectionId,
        every: _every.value,
        startsOn: _startsOn.value,
        fields: _fields.value,
      );
      _close();
    });
  }

  /// Stops at once: it is undone in a tap, as asking again with what it
  /// asked for, so it asks no confirmation.
  Future<void> _stop() async {
    final l = L.of(context);
    final checkIns = CheckIns.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final connectionId = widget.connectionId;
    // put back as it stands now, not as the editor was left unsaved nor as it
    // opened: changed elsewhere since, perhaps
    final request = checkIns.requestOf(connectionId);
    final failed = l.bodyCheckInScheduleFailed;
    // Undo asks for it again only with fields opened from it, never an older
    // copy shown while a newer one opens
    final undo = switch (request) {
      CheckInRequest(fields: OpenedTo<List<BodyField>>(value: final fields), stale: false, :final schedule) =>
        SnackBarAction(
          key: AppKeys.coachingCheckInUndoStop,
          label: l.undo,
          onPressed: () async {
            try {
              await checkIns.setSchedule(
                connectionId,
                every: schedule.every,
                startsOn: schedule.startsOn,
                fields: fields,
              );
            } catch (error, stacktrace) {
              reportHealthFailure(error, stacktrace: stacktrace);
              // it isn't back: said, so nobody believes it is
              messenger.snack(failed);
            }
          },
        ),
      _ => null,
    };
    await _run(() async {
      await checkIns.stopSchedule(connectionId);
      _close();
      _sayStopped(messenger, connectionId, l.bodyCheckInStopped, undo);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme) = Theme.of(context);
    final own = CheckIns.watch(context).ownFields;
    final current = context.select<CheckIns, CheckInRequest?>((checkIns) => checkIns.requestOf(widget.connectionId));
    final elsewhere = context.select<CheckIns, int>((checkIns) => checkIns.changesElsewhere(widget.connectionId));
    // paused meanwhile: the server saves no schedule for it
    final paused = context.select<Coaching, bool>(
      (coaching) => coaching.all.any((each) => each.connectionId == widget.connectionId && each.status == .paused),
    );
    // sealed anew elsewhere and not opened here yet: it may have changed
    final unknown = context.select<CheckIns, bool>((checkIns) => checkIns.changeUnknown(widget.connectionId));
    // changed elsewhere since it opened: saved, it would go back over that
    final asOpened = _asOpened(current, elsewhere, unknown: unknown);

    return SingleChildScrollView(
      padding: .fromLTRB(16, 20, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        key: AppKeys.coachingCheckInEditor,
        mainAxisSize: .min,
        crossAxisAlignment: .stretch,
        children: [
          Semantics(header: true, child: Text(l.bodyCheckInAsk, style: textTheme.titleMedium)),
          const SizedBox(height: 8),
          // how often: the house switch when the four fit, else a value
          // that opens them; still while a change runs
          ListenableBuilder(
            listenable: Listenable.merge([_every, _busy]),
            builder: (context, _) => _Cadence(
              every: _every.value,
              onChanged: _busy.value ? null : (picked) => _every.value = picked,
            ),
          ),
          ListenableBuilder(
            listenable: Listenable.merge([_startsOn, _busy]),
            builder: (context, _) {
              final date = Text(DateFormat.yMMMd(l.localeName).format(_startsOn.value), style: textTheme.bodyLarge);
              // at the end of the row; under its name once large text would
              // leave the row no room for both
              final largeText = MediaQuery.textScalerOf(context).scale(1) > 1.5;
              final (Widget? under, Widget? end) = largeText ? (date, null) : (null, date);
              return ListTile(
                contentPadding: .zero,
                enabled: !_busy.value,
                leading: const Icon(Icons.event_rounded),
                title: Text(l.bodyCheckInStarts),
                subtitle: under,
                trailing: end,
                onTap: () async {
                  final picked = await showAdaptiveDatePicker(
                    context,
                    initialDate: _startsOn.value,
                    // a start in the past is kept as it is, not moved to today
                    firstDate: switch (clock.now()) {
                      final now when _startsOn.value.isBefore(now) => _startsOn.value,
                      final now => DateTime(now.year, now.month, now.day),
                    },
                    title: l.bodyCheckInStarts,
                  );
                  if (picked != null && mounted) _startsOn.value = picked;
                },
              );
            },
          ),
          const Divider(),
          Text(l.bodyCheckInAsksFor, style: textTheme.titleSmall),
          ListenableBuilder(
            listenable: Listenable.merge([_fields, _busy]),
            builder: (context, _) {
              final chosen = _fields.value;
              final known = [for (final group in BodyGroup.values) ...group.fields];
              // a coach's own the schedule asks for is a row too, checked or not
              final asked = switch (widget.request?.fields) {
                OpenedTo(value: final fields) => fields.whereType<CustomField>(),
                _ => const <CustomField>[],
              };
              final custom = {...own, ...asked, ..._added, ...chosen.whereType<CustomField>()}.toList();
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
                      onChanged: _busy.value ? null : (on) => _toggle(field, on ?? false),
                    ),
                ],
              );
            },
          ),
          // the controls and what failed, read together: one change runs at a time
          ListenableBuilder(
            listenable: Listenable.merge([_fields, _busy, _failed, _kept]),
            builder: (context, _) {
              final busy = _busy.value;
              // nothing running, the schedule as it opened and live, and
              // something asked for
              final canSave = !busy && asOpened && !paused && _fields.value.isNotEmpty;
              return Column(
                crossAxisAlignment: .stretch,
                children: [
                  Align(
                    alignment: .centerLeft,
                    child: QuietButton(
                      key: AppKeys.coachingCheckInAddField,
                      icon: Icons.add_rounded,
                      onPressed: busy ? null : _addField,
                      child: Text(l.bodyCustomFieldAdd),
                    ),
                  ),
                  if (_kept.value case (:final name, :final unit, :final of))
                    Padding(
                      padding: const .only(top: 8),
                      child: Text(switch ((unit, of)) {
                        (final String unit, .heart) => l.bodyCustomFieldKnown(name, unit),
                        (final String unit, .asked) => l.bodyCustomFieldKept(name, unit),
                        (final String unit, .yours) => l.bodyCustomFieldYours(name, unit),
                        (null, .yours) => l.bodyCustomFieldYoursNoUnit(name),
                        (null, .heart || .asked) => l.bodyCustomFieldKeptNoUnit(name),
                      }, style: textTheme.bodyMedium),
                    ),
                  const SizedBox(height: 16),
                  if (paused)
                    Padding(
                      padding: const .only(bottom: 8),
                      child: InfoPlaque(words: l.bodyCheckInPaused, icon: Icons.pause_circle_outline_rounded),
                    ),
                  if (!asOpened)
                    Padding(
                      padding: const .only(bottom: 8),
                      child: Text(l.bodyCheckInScheduleChanged, style: textTheme.bodyMedium),
                    ),
                  if (_failed.value)
                    Padding(
                      padding: const .only(bottom: 8),
                      child: Text(
                        l.bodyCheckInScheduleFailed,
                        style: textTheme.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.error),
                      ),
                    ),
                  PrimaryButton.wide(
                    key: AppKeys.coachingCheckInSave,
                    onPressed: canSave ? _save : null,
                    child: Center(child: Text(l.save)),
                  ),
                  // changed elsewhere since it opened: nothing here to stop from
                  if (widget.request != null && asOpened)
                    Padding(
                      padding: const .only(top: 8),
                      child: Center(
                        child: QuietButton(
                          key: AppKeys.coachingCheckInStop,
                          danger: true,
                          plain: true,
                          onPressed: busy ? null : _stop,
                          child: Text(l.bodyCheckInStop),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

/// Whose a field kept as it was is: one Heart knows, one this schedule asks
/// for already, or one of the coach's own another schedule has.
enum _Kept { heart, asked, yours }

/// A coach's own field: its name and unit, owned here so they outlive the
/// dialog's closing. Save waits for a name.
class _OwnFieldForm extends StatefulWidget {
  const new();

  @override
  State<_OwnFieldForm> createState() => _OwnFieldFormState();
}

class _OwnFieldFormState extends State<_OwnFieldForm> {
  final _name = TextEditingController();
  final _unit = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _unit.dispose();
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
        TextField(
          key: AppKeys.coachingCheckInFieldName,
          controller: _name,
          autofocus: true,
          maxLength: 40,
          decoration: InputDecoration(labelText: l.bodyCustomFieldName, border: const OutlineInputBorder()),
        ),
        TextField(
          key: AppKeys.coachingCheckInFieldUnit,
          controller: _unit,
          maxLength: 12,
          decoration: InputDecoration(labelText: l.bodyCustomFieldUnit, border: const OutlineInputBorder()),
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
              valueListenable: _name,
              builder: (context, name, _) => QuietButton(
                key: AppKeys.coachingCheckInFieldSave,
                onPressed: switch (name.text.trim()) {
                  '' => null,
                  final name => () => Navigator.of(context, rootNavigator: true).pop((
                    name: name,
                    unit: switch (_unit.text.trim()) {
                      '' => null,
                      final unit => unit,
                    },
                  )),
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

part of 'coaching.dart';

/// A client's copy of a program, which both of them edit (#558): its
/// sessions, a save of the coach's that didn't land with both versions to
/// pick from, and every change either of them made, each one that can be put
/// back.
class ClientProgramPage extends StatelessWidget {
  final String connectionId;
  final String programId;

  /// Opens the template editor on the session [ClientPrograms] is drafting.
  final void Function({required bool isNew}) onEditSession;

  const new({super.key, required this.connectionId, required this.programId, required this.onEditSession});

  @override
  Widget build(BuildContext context) {
    final view = ClientPrograms.watch(context).view(programId);
    return Scaffold(
      appBar: AppBar(title: Text(view?.program.name ?? '')),
      body: Align(
        alignment: .topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: readableWidth),
          child: _ClientProgramBody(
            connectionId: connectionId,
            programId: programId,
            onEditSession: onEditSession,
          ),
        ),
      ),
    );
  }
}

/// A client's copy of a program, read on opening: a page's body on a phone,
/// a tab beside the client on a tablet (#693).
class _ClientProgramBody extends StatefulWidget {
  final String connectionId;
  final String programId;
  final void Function({required bool isNew}) onEditSession;

  const new({super.key, required this.connectionId, required this.programId, required this.onEditSession});

  @override
  State<_ClientProgramBody> createState() => _ClientProgramBodyState();
}

class _ClientProgramBodyState extends State<_ClientProgramBody> with ReadsOnceOpen {
  @override
  void initState() {
    super.initState();
    // on a cold launch, once the token is in (#952)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) readOnceOpen(() => unawaited(_load()));
    });
  }

  Future<void> _load() async {
    if (!mounted) return;
    final roster = Roster.of(context);
    final programs = ClientPrograms.of(context);
    final preferences = Preferences.of(context);
    // a row from the last copy (#918) may be old: the roster is read first
    if (roster.client(widget.connectionId) == null || roster.status != .loaded) await roster.load();
    // and a look goes by a row the server just gave, never one left from
    // before: it would clear a change no card ever showed
    if (roster.status != .loaded) return;
    if (roster.client(widget.connectionId) case final ClientSummary client) {
      await programs.open(client.studentId, widget.programId);
      if (programs.status(widget.programId) != .loaded) return;
      // the coach has seen what the client changed in it (#745): by the
      // server's clock as well as this device's, which may run behind it
      // and by when the roster says they changed it, which counts what no
      // history row shows, as a session they added (heart-api#489): as the
      // row has it now, and as their page kept it before a look cleared the
      // row
      final seen = [
        DateTime.now(),
        ?programs.changes(widget.programId).firstOrNull?.at,
        ?preferences.programChanged(widget.programId),
        for (final changed in client.changedPrograms)
          if (changed.programId == widget.programId) changed.changedAt,
      ].reduce((latest, at) => at.isAfter(latest) ? at : latest);
      await preferences.setProgramSeen(widget.programId, seen);
      // and their row's changed program, which a look at them leaves when it
      // couldn't say which copy changed, is seen here
      if (roster.client(widget.connectionId) case final ClientSummary client
          when client.reasons.contains(ClientReason.changed.name)) {
        try {
          await roster.markReviewed(client);
        } catch (error, stacktrace) {
          reportToSentry(error, stacktrace: stacktrace);
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final programs = ClientPrograms.watch(context);
    final client = Roster.watch(context).client(widget.connectionId);
    final view = programs.view(widget.programId);
    return switch ((programs.status(widget.programId), view, client)) {
      (_, final CoachProgramView view, final ClientSummary client) => RefreshIndicator.adaptive(
        onRefresh: _load,
        child: _CopyView(view: view, client: client, onEditSession: widget.onEditSession),
      ),
      (.failed, _, _) => _Empty(
        icon: Icons.cloud_off_rounded,
        title: l.coachingCopyFailed,
        action: QuietButton(onPressed: _load, child: Text(l.retry)),
      ),
      _ => const Center(child: CircularProgressIndicator.adaptive()),
    };
  }
}

class _CopyView extends StatelessWidget {
  final CoachProgramView view;
  final ClientSummary client;
  final void Function({required bool isNew}) onEditSession;

  const new({required this.view, required this.client, required this.onEditSession});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final programs = ClientPrograms.watch(context);
    final program = view.program;
    final muted = textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant);
    final week = switch (view.position['week']) {
      final int week => week,
      _ => 1,
    };
    final changes = programs.changes(program.id!);
    // their own program they show, and only the coach's copy is the coach's to change
    final mayChange = programs.mayChange(program.id!);

    void edit(Template? session) {
      programs.editSession(client.studentId, program.id!, session: session);
      onEditSession(isNew: session == null);
    }

    return ListView(
      padding: const .only(bottom: 32),
      children: [
        Padding(
          padding: const .fromLTRB(16, 8, 16, 0),
          child: Text(switch (program.weeks) {
            final int weeks => l.coachingClientWeek(program.name, week, weeks),
            null => l.coachingClientWeekOpen(program.name, week),
          }, style: muted),
        ),
        // a copy that stopped being the coach's says why in its card
        if (!mayChange && programs.conflict(program.id!)?.refused != true)
          Padding(
            padding: const .fromLTRB(16, 12, 16, 0),
            child: Text(l.coachingCopyReadOnly, style: textTheme.bodyMedium),
          ),
        if (programs.conflict(program.id!) case final ProgramConflict conflict)
          ProgramConflictCard(
            conflict: conflict,
            name: clientName(l, client),
            onKeepTheirs: () => programs.dropMine(conflict.programId),
            onKeepMine: () => programs.keepMine(client.studentId, conflict.programId),
          ),
        Padding(
          padding: const .fromLTRB(16, 16, 16, 4),
          child: Text(l.programSessions, style: textTheme.titleMedium),
        ),
        for (final session in view.sessions)
          ListTile(
            key: AppKeys.coachingCopySession(session.id),
            // an icon button draws its glyph 12 inside its 48: this puts the
            // glyph on the page's 16, under the buttons of the rows below
            contentPadding: switch (mayChange) {
              true => const .only(left: 16, right: 4),
              false => null,
            },
            title: Text(session.name ?? '', maxLines: 1, overflow: .ellipsis),
            subtitle: Text(
              session.map((exercise) => exercise.exercise.name).join(', '),
              maxLines: 1,
              overflow: .ellipsis,
            ),
            onTap: switch (mayChange) {
              true => () => edit(session),
              false => null,
            },
            trailing: switch (mayChange) {
              true => Builder(
                builder: (context) => IconButton(
                  key: AppKeys.coachingCopySessionMenu(session.id),
                  tooltip: l.coachingCopyMenu,
                  icon: const Icon(Icons.more_horiz_rounded),
                  onPressed: () => _sessionMenu(context, session),
                ),
              ),
              false => null,
            },
          ),
        if (mayChange)
          // the same button as in the coach's own library, and a workout's
          // Add exercises: the page's way on
          Padding(
            padding: const .fromLTRB(16, 8, 16, 8),
            child: _AddSession(
              blankKey: AppKeys.coachingCopyAddSession,
              blank: () => edit(null),
              from: (template) {
                programs.startSessionFrom(client.studentId, program.id!, template);
                onEditSession(isNew: true);
              },
            ),
          ),
        _ClientGrowth(view: view, client: client, mayChange: mayChange),
        _Heading(l.coachingCopyHistory),
        if (changes.isEmpty)
          Padding(
            padding: const .symmetric(horizontal: 16),
            child: Text(l.coachingCopyNoHistory, style: muted),
          ),
        for (final change in changes) _ChangeTile(change: change, client: client, mayPutBack: mayChange),
      ],
    );
  }

  /// From the session's own button, [context]: a row of the list, built anew
  /// when the list changes shape under the open menu. So what the pick needs
  /// is held from before the menu, and nothing after it goes by [context].
  Future<void> _sessionMenu(BuildContext context, Template session) async {
    final l = L.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final programs = ClientPrograms.of(context);
    final box = context.findRenderObject() as RenderBox?;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    final position = switch ((box, overlay)) {
      (final RenderBox box, final RenderBox overlay) => RelativeRect.fromRect(
        box.localToGlobal(Offset.zero, ancestor: overlay) & box.size,
        Offset.zero & overlay.size,
      ),
      _ => RelativeRect.fill,
    };
    final remove = await showMenu<bool>(
      context: context,
      position: position,
      items: [
        PopupMenuItem(
          value: true,
          child: Row(
            spacing: 6,
            children: [
              const Icon(Icons.remove_circle_outline_rounded),
              Flexible(child: Text(l.coachingCopyRemoveSession)),
            ],
          ),
        ),
      ],
    );
    if (remove != true) return;
    try {
      // no asking first: the removal is in the history, and puts back
      await programs.deleteSession(client.studentId, view.program.id!, session.id);
    } catch (error, stacktrace) {
      reportToSentry(error, stacktrace: stacktrace);
      messenger.snack(l.coachingCopyRemoveFailed);
    }
  }
}

/// How each exercise of the copy grows (#765), as the client's own program
/// page says it, each row opening the rule picker while the copy is the
/// coach's to change. A save that doesn't land is kept as a conflict, as an
/// edit of the copy's fields is.
class _ClientGrowth extends StatelessWidget {
  final CoachProgramView view;
  final ClientSummary client;
  final bool mayChange;

  const new({required this.view, required this.client, required this.mayChange});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final program = view.program;
    final bases = currentBases(view.bases);
    final entries = growthEntries(
      program,
      view.sessions,
      baseKeys: [for (final base in view.bases) ?base.slot],
      lookup: Exercises.of(context).lookup,
    );
    if (entries.isEmpty) return const SizedBox.shrink();
    final muted = textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant);
    String sessionName(String id) => switch (view.sessions.where((each) => each.id == id).firstOrNull?.name) {
      final String name when name.isNotEmpty => name,
      _ => l.template,
    };

    return Column(
      key: AppKeys.coachingCopyGrowth,
      crossAxisAlignment: .stretch,
      children: [
        Padding(
          padding: const .fromLTRB(16, 16, 16, 4),
          child: Text(l.programGrowth, style: textTheme.titleMedium),
        ),
        for (final entry in entries)
          ListTile(
            key: AppKeys.programGrowthRow(entry.key),
            title: Text(switch ((entry.own, entry.sessionId)) {
              (true, final String id) => l.ruleOccurrence(entry.exercise.name, sessionName(id)),
              _ => entry.exercise.name,
            }),
            subtitle: Text(
              [
                ruleLine(context, entry.exercise, program.ruleFor(entry.exercise.id, slot: entry.slot)),
                ?ruleDetailLine(context, program.ruleFor(entry.exercise.id, slot: entry.slot)),
                if (bases[entry.key]?.value case final num base)
                  baseLine(context, entry.exercise, program.ruleFor(entry.exercise.id, slot: entry.slot), base),
              ].join('\n'),
              style: muted,
            ),
            trailing: switch (mayChange) {
              true => const Icon(Icons.chevron_right_rounded),
              false => null,
            },
            onTap: switch (mayChange) {
              true => () => _pick(context, entry, base: bases[entry.key]?.value, sessionName: sessionName),
              false => null,
            },
          ),
      ],
    );
  }

  Future<void> _pick(
    BuildContext context,
    GrowthEntry entry, {
    num? base,
    required String Function(String id) sessionName,
  }) async {
    final programs = ClientPrograms.of(context);
    final program = view.program;
    final pick = await showGrowthPicker(
      context,
      exercise: entry.exercise,
      rule: program.ruleFor(entry.exercise.id, slot: entry.slot),
      elsewhere: entry.elsewhere.map(sessionName).toList(),
      everywhere: !entry.own,
      base: base,
      distance: growsDistanceIn(view.sessions, entry),
      forClient: true,
      // a base kept in one measure is the client's app's to start over in
      // another (heart_models' BaseMeasure)
      fixed: switch (base) {
        num() => program.ruleFor(entry.exercise.id, slot: entry.slot)?.grows,
        null => null,
      },
    );
    if (pick == null) return;
    await programs.editGrowth(
      client.studentId,
      program.id!,
      exerciseId: entry.exercise.id,
      slot: entry.slot ?? entry.key,
      slots: entry.slots,
      rule: pick.rule,
      everywhere: pick.everywhere,
    );
  }
}

/// One change to the copy: who, what, when, and the way to put it back.
class _ChangeTile extends StatelessWidget {
  final ProgramChange change;
  final ClientSummary client;
  final bool mayPutBack;

  const new({required this.change, required this.client, required this.mayPutBack});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final who = switch (change.actorId) {
      final String id when id == client.studentId => clientName(l, client),
      _ => l.coachingCopyYou,
    };
    final what = describeProgramChange(l, change, who: who);
    final when = DateFormat.MMMEd(l.localeName).add_jm().format(change.at.toLocal());
    return ListTile(
      key: AppKeys.coachingCopyChange(change.id),
      title: Text(what),
      subtitle: Text([when, if (change.stale) l.coachingCopyOldApp].join(' · ')),
      trailing: switch (mayPutBack) {
        true => QuietButton(
          key: AppKeys.coachingCopyPutBack(change.id),
          onPressed: () async {
            final messenger = ScaffoldMessenger.of(context);
            final programs = ClientPrograms.of(context);
            // it changes what the client trains, so it says so first (#686)
            if (!await _confirmPutBack(context, what: what, name: clientName(l, client))) return;
            try {
              await programs.revert(client.studentId, change.programId, change);
            } catch (error, stacktrace) {
              reportToSentry(error, stacktrace: stacktrace);
              messenger.snack(l.coachingCopyPutBackFailed);
            }
          },
          child: Text(l.coachingCopyPutBack),
        ),
        false => null,
      },
    );
  }
}

/// Whether the coach means to undo [what] in [name]'s program: asked first,
/// since it changes what the client trains (#686).
Future<bool> _confirmPutBack(BuildContext context, {required String what, required String name}) async {
  final l = L.of(context);
  final ThemeData(:colorScheme) = Theme.of(context);
  final picked = await showBrandedDialog<bool>(
    context,
    title: Text(l.coachingCopyPutBackTitle, textAlign: .center),
    content: Text(l.coachingCopyPutBackBody(what, name), textAlign: .center),
    actions: [
      Column(
        spacing: 8,
        children: [
          PrimaryButton.wide(
            backgroundColor: colorScheme.surfaceContainerHighest,
            onPressed: () => Navigator.of(context, rootNavigator: true).pop(false),
            child: Center(child: Text(l.cancel)),
          ),
          PrimaryButton.wide(
            key: AppKeys.coachingCopyPutBackConfirm,
            onPressed: () => Navigator.of(context, rootNavigator: true).pop(true),
            child: Center(child: Text(l.coachingCopyPutBack)),
          ),
        ],
      ),
    ],
  );
  return picked ?? false;
}

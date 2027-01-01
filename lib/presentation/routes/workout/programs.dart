part of 'workout.dart';

/// What a session is called on screen: its template's name, or the word for a
/// template while it has none.
String _sessionName(L copy, Template template) {
  return switch (template.name) {
    final String name when name.isNotEmpty => name,
    _ => copy.template,
  };
}

extension on Templates {
  /// [program]'s sessions in its order. One whose template this device has not
  /// read yet is left out rather than shown as a blank.
  List<Template> sessionsOf(Program program) {
    final byId = {for (final template in this) template.id: template};
    return program.sessions.map((id) => byId[id]).nonNulls.toList();
  }

  /// The folders a program can be made from (#348): ones holding templates,
  /// none of which already belongs to a program. A template is one program's
  /// session at most, so a second program from the same folder would quietly
  /// take the first one's sessions.
  List<TemplateFolder> get programFolders {
    return folders.where((folder) {
      final inside = templatesIn(folder);
      return inside.isNotEmpty && inside.every((template) => template.programId == null);
    }).toList();
  }
}

/// Programs on the Workout tab (#347): a band per program being followed, the
/// ones stopped beneath them, and the way to make one from a folder.
///
/// Off, unanswered or declined, it is nothing at all: the tab is the 1.13 tab
/// (#345). On with nothing to show and no folder to make one from, it is
/// nothing too, rather than a header over an apology.
///
/// With Programs off and Your coach on, it holds only what a coach sent
/// (#593): their programs run as any other, and nothing here makes one.
class _ProgramsSection extends StatelessWidget {
  final void Function(Program) onOpen;
  final void Function(TemplateFolder) onFromFolder;
  final void Function(Template) onStart;
  final VoidCallback onLibrary;

  const new({
    required this.onOpen,
    required this.onFromFolder,
    required this.onStart,
    required this.onLibrary,
  });

  @override
  Widget build(BuildContext context) {
    final preferences = Preferences.watch(context);
    if (!preferences.programsReach) return const SliverToBoxAdapter();

    final section = Builder(builder: _section);
    return SliverToBoxAdapter(
      child: _GoEasyReader(
        // the library is Programs': a coach's programs alone never download it
        child: preferences.isOn(.programs) ? _LibraryReader(child: section) : section,
      ),
    );
  }

  Widget _section(BuildContext context) {
    final programs = Programs.watch(context);
    final shown = shownPrograms(context, listen: true);
    final templates = Templates.watch(context);
    // making one, from a folder or the library, is Programs' alone
    final making = Preferences.watch(context).isOn(.programs);
    final library = ProgramLibrary.watch(context).available && making;
    final following = shown.following.toList();
    final waiting = shown.waiting.toList();
    final stopped = shown.stopped.toList();
    final folders = making ? templates.programFolders : const <TemplateFolder>[];
    if (following.isEmpty && waiting.isEmpty && stopped.isEmpty && folders.isEmpty && !library) {
      return const SizedBox.shrink();
    }

    final copy = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final now = DateTime.now();
    final firstWeekday = firstWeekdayOf(context, listen: true);

    return Padding(
      padding: const .symmetric(horizontal: 8),
      child: Column(
        crossAxisAlignment: .stretch,
        children: [
          Padding(
            padding: const .symmetric(vertical: 8),
            // the button goes under the heading when it doesn't fit beside
            // it: a longer language at a large text size on a phone (#701)
            child: LayoutBuilder(
              builder: (context, constraints) => HeadingRow(
                heading: Text(
                  copy.programs,
                  style: textTheme.headlineSmall,
                  // shrinks before it breaks a word: «Программы» at the
                  // largest text sizes is wider than a phone (#769)
                  textScaler: WholeWords.scalerFor(
                    context,
                    copy.programs,
                    style: textTheme.headlineSmall,
                    width: constraints.maxWidth,
                  ),
                ),
                actions: [
                  if (folders.isNotEmpty) _FromFolderButton(folders: folders, onPick: onFromFolder),
                ],
              ),
            ),
          ),
          // a folder is what it points at: with none, the library row below
          // says what there is to start from
          // a coach's program waiting to replace what the user is on (#557)
          for (final program in waiting) _WaitingCard(program: program, onOpen: () => onOpen(program)),
          if (following.isEmpty && waiting.isEmpty && stopped.isEmpty && folders.isNotEmpty)
            Padding(
              padding: const .only(bottom: 8),
              child: Text(
                copy.programsEmpty,
                style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant),
              ),
            ),
          if (following.isNotEmpty)
            // The bands measure the room this section got: a phone stacks
            // them, a tablet sets them side by side rather than stretching
            // one across 1100pt
            LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                return Wrap(
                  spacing: _bandGap,
                  runSpacing: _bandGap,
                  children: [
                    for (final (program, position) in [
                      for (final program in following)
                        (program, programs.position(program, now: now, firstWeekday: firstWeekday)),
                    ])
                      SizedBox(
                        width: _bandWidth(width),
                        child: _ProgramBand(
                          program: program,
                          position: position,
                          sessions: templates.sessionsOf(program),
                          skipped: programs.skippedIn(program, position),
                          onOpen: () => onOpen(program),
                          onStart: onStart,
                        ),
                      ),
                  ],
                );
              },
            ),
          for (final program in stopped) _StoppedProgram(program: program, onOpen: () => onOpen(program)),
          if (library) _LibraryEntry(onTap: onLibrary),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}

/// Reads Heart's program library when something that shows it is on screen:
/// the Programs section, or the offer. Declined, Programs never downloads it.
class _LibraryReader extends StatefulWidget {
  final Widget child;

  const new({required this.child});

  @override
  State<_LibraryReader> createState() => _LibraryReaderState();
}

class _LibraryReaderState extends State<_LibraryReader> {
  @override
  void initState() {
    super.initState();
    ProgramLibrary.of(context).ensure();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Reads what the user goes easy on (#396) once it is in play ([goEasyOn]):
/// with Programs on, or once a coach's program is shown under Your coach
/// (#593) — whose session, started from the tab, runs with its constraint
/// without its page ever opening.
class _GoEasyReader extends StatefulWidget {
  final Widget child;

  const new({required this.child});

  @override
  State<_GoEasyReader> createState() => _GoEasyReaderState();
}

class _GoEasyReaderState extends State<_GoEasyReader> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (goEasyOn(context)) GoEasy.of(context).ensure();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The way into Heart's ready-made programs, under the user's own (#352).
class _LibraryEntry extends StatelessWidget {
  final VoidCallback onTap;

  const new({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final copy = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    // a band's width, under the first band: across a tablet's pane a row
    // this short reads as a strip with its chevron a room away
    return Padding(
      padding: const .only(top: 8),
      child: LayoutBuilder(
        builder: (context, constraints) => Align(
          alignment: AlignmentDirectional.topStart,
          child: SizedBox(
            width: _bandWidth(constraints.maxWidth),
            child: Material(
              color: colorScheme.secondaryContainer.withValues(alpha: .5),
              borderRadius: const .all(.circular(12)),
              clipBehavior: .antiAlias,
              child: ListTile(
                key: AppKeys.libraryEntry,
                onTap: onTap,
                leading: Icon(Icons.auto_stories_outlined, color: colorScheme.onSecondaryContainer),
                title: Text(copy.programLibrary, style: textTheme.titleSmall),
                subtitle: Text(
                  copy.programLibraryLine,
                  style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                ),
                trailing: Icon(Icons.chevron_right_rounded, color: colorScheme.outline),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The widest a band gets before the section adds a column beside it.
const _bandMaxWidth = 520.0;

const _bandGap = 8.0;

/// A band's width in [width]: as many columns as fit [_bandMaxWidth], and
/// the room shared between them.
/// A card as wide as a band, at the section's start: not across a tablet.
class _Banded extends StatelessWidget {
  final Widget child;

  const new({required this.child});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => Align(
        alignment: AlignmentDirectional.topStart,
        child: SizedBox(width: _bandWidth(constraints.maxWidth), child: child),
      ),
    );
  }
}

double _bandWidth(double width) {
  final columns = columnsFor(width, maxExtent: _bandMaxWidth);
  return (width - _bandGap * (columns - 1)) / columns;
}

/// "From a folder": the folders a program can be made from, as a menu.
class _FromFolderButton extends StatelessWidget {
  final List<TemplateFolder> folders;
  final void Function(TemplateFolder) onPick;

  const new({required this.folders, required this.onPick});

  @override
  Widget build(BuildContext context) {
    final ThemeData(:colorScheme, :textTheme) = Theme.of(context);
    final copy = L.of(context);
    return PopupMenuButton<TemplateFolder>(
      key: AppKeys.programsFromFolder,
      tooltip: copy.programsFromFolder,
      onSelected: onPick,
      constraints: const BoxConstraints.tightFor(width: 224),
      itemBuilder: (_) {
        return [
          for (final folder in folders)
            PopupMenuItem<TemplateFolder>(
              value: folder,
              child: Row(
                spacing: 8,
                children: [
                  Icon(Icons.folder_outlined, size: 18, color: colorScheme.outline),
                  Expanded(
                    child: Text(folder.name, style: textTheme.titleSmall, maxLines: 1, overflow: .ellipsis),
                  ),
                ],
              ),
            ),
        ];
      },
      // drawn like the "+ Template" button beside Templates below, which is
      // what it is the counterpart of
      child: Container(
        // the header row's own padding already insets it, as it does "+ Template"
        margin: const .symmetric(vertical: 6),
        padding: const .symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: colorScheme.secondaryContainer,
          borderRadius: const .all(.circular(8)),
        ),
        child: Row(
          mainAxisSize: .min,
          spacing: 4,
          children: [
            Icon(Icons.event_repeat_rounded, size: 18, color: colorScheme.onSecondaryContainer),
            Flexible(
              child: Text(
                copy.programsFromFolder,
                style: textTheme.labelLarge?.copyWith(color: colorScheme.onSecondaryContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One program as the Workout tab shows it: where you are, this cycle's
/// sessions, this week against the target, and the next session to start.
///
/// The week count encourages and never accuses: "1 of 3", and a paused
/// program shows no count at all, so being ill never reads as falling behind.
class _ProgramBand extends StatelessWidget {
  final Program program;
  final ProgramPosition position;
  final List<Template> sessions;

  /// The sessions this cycle counts done by "Not today" (#312).
  final Set<String> skipped;
  final VoidCallback onOpen;
  final void Function(Template) onStart;

  const new({
    required this.program,
    required this.position,
    required this.sessions,
    required this.skipped,
    required this.onOpen,
    required this.onStart,
  });

  /// The sessions [program] names that this device holds no template for.
  List<String> get _missing {
    final held = {for (final session in sessions) session.id};
    return program.sessions.where((id) => !held.contains(id)).toList();
  }

  @override
  Widget build(BuildContext context) {
    final copy = L.of(context);
    final ProgramPosition(:done, :next, :paused, :finished, :thisWeek) = position;
    final upNext = sessions.where((session) => session.id == next).firstOrNull;

    return ProgramCard(
      key: AppKeys.programBand(program.id),
      name: program.name,
      // where it stands and when it would end. A week of so many is the
      // bar's to say
      status: switch (_statusParts(context, program, position)) {
        (final status, final String end) when program.weeks == null || finished || paused => '$status · $end',
        (final status, null) when program.weeks == null || finished || paused => status,
        (_, final end) => end,
      },
      progress: switch ((program.weeks, finished)) {
        (final int weeks, false) => ProgramWeeksBar(
          key: AppKeys.programBandWeeks(program.id),
          week: position.week,
          weeks: weeks,
          done: switch (sessions) {
            [] => 0,
            _ => sessions.where((each) => done.contains(each.id) || skipped.contains(each.id)).length / sessions.length,
          },
          paused: paused,
        ),
        _ => null,
      },
      onTap: onOpen,
      children: [
        ?_coachChanges(context, program),
        // a session the program names and the device does not hold: read for
        // at once, and said while it is, rather than a card with no way in
        if (_missing case final missing when missing.isNotEmpty && !finished)
          _MissingSessions(key: ValueKey(program.id), programId: program.id, ids: missing),
        if (!finished && sessions.isNotEmpty)
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final session in sessions)
                _SessionChip(
                  name: _sessionName(copy, session),
                  state: switch (session.id) {
                    final id when skipped.contains(id) => .skipped,
                    final id when done.contains(id) => .done,
                    final id when id == next => .next,
                    _ => .ahead,
                  },
                ),
            ],
          ),
        // the count on the left, the actions flush with the card's right
        // inset: both sides loose, so what neither uses goes between
        // them rather than after the button
        if (!finished)
          Row(
            mainAxisAlignment: .spaceBetween,
            spacing: 8,
            children: [
              Flexible(
                child: switch ((program.perWeek, paused)) {
                  (final int target, false) => WeekCount(
                    key: AppKeys.programBandCount(program.id),
                    done: thisWeek,
                    target: target,
                  ),
                  _ => const SizedBox.shrink(),
                },
              ),
              Flexible(
                flex: 2,
                child: Row(
                  mainAxisSize: .min,
                  spacing: 8,
                  children: [
                    // nothing is due while paused, so there is nothing to set aside
                    if ((upNext, paused) case (final Template session, false))
                      TextButton(
                        key: AppKeys.programNotToday(program.id),
                        onPressed: () => _notToday(context, program, session, fromBand: true),
                        child: Text(copy.programNotToday),
                      ),
                    // a paused program can still be started: a program
                    // workout resumes it, so the button is never a dead end
                    if (upNext case final Template session)
                      Flexible(
                        child: PrimaryButton.shrunk(
                          key: AppKeys.programStart(program.id),
                          onPressed: () => onStart(session),
                          child: Text(
                            copy.programStartSession(_sessionName(copy, session)),
                            maxLines: 1,
                            overflow: .ellipsis,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
      ],
    );
  }
}

/// Where [program] stands, in a word or two: finished, paused, or its week —
/// and, for one with a length, when it would end at this pace (#F33).
String _status(BuildContext context, Program program, ProgramPosition position) {
  return switch (_statusParts(context, program, position)) {
    (final status, final String end) => '$status · $end',
    (final status, null) => status,
  };
}

/// [_status] in its two parts: where the program stands, and — for one with
/// a length, while it runs — when it would end ("ends 17 Jan"), for a place
/// too narrow for both on one line.
(String, String?) _statusParts(BuildContext context, Program program, ProgramPosition position) {
  final copy = L.of(context);
  final now = DateTime.now();
  final firstWeekday = firstWeekdayOf(context);
  final finished = Programs.of(context).finishedOn(program, now: now, firstWeekday: firstWeekday);
  final status = switch ((position, program.weeks)) {
    (ProgramPosition(finished: true), _) when finished != null => copy.programFinishedOn(
      DateFormat.MMMd(copy.localeName).format(finished.toLocal()),
    ),
    (ProgramPosition(finished: true), _) => copy.programFinished,
    (ProgramPosition(paused: true), _) => copy.programPaused,
    (ProgramPosition(:final week), final int weeks) => copy.programWeekOf(week, weeks),
    (ProgramPosition(:final week), null) => copy.programWeek(week),
  };
  final end = projectedEnd(program, position, now: now, firstWeekday: firstWeekday);
  return (
    status,
    switch (end) {
      final DateTime end => copy.programEnds(DateFormat.MMMd(copy.localeName).format(end)),
      null => null,
    },
  );
}

/// Sessions a program names and this device does not hold (a coach's copy
/// whose templates have not been read here): asked for once on sight, said
/// while they are, and offered again with Retry when they still did not come.
/// Without it the card would show a program with no session and no Start.
///
/// A session the server has none of (deleted since the program named it) is
/// no failure and is left out; with no server to ask, nothing is said, as
/// Retry could do nothing.
class _MissingSessions extends StatefulWidget {
  final String? programId;
  final List<String> ids;

  const new({super.key, required this.programId, required this.ids});

  @override
  State<_MissingSessions> createState() => _MissingSessionsState();
}

/// Where the read of a program's missing sessions stands.
enum _SessionsRead { reading, failed, quiet }

class _MissingSessionsState extends State<_MissingSessions> {
  final _state = ValueNotifier(_SessionsRead.reading);

  /// The ids the server said it has none of.
  final _gone = <String>{};

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void didUpdateWidget(_MissingSessions old) {
    super.didUpdateWidget(old);
    // fewer missing is the read landing; one newly missing is asked for
    if (widget.ids.any((id) => !old.ids.contains(id))) _read();
  }

  @override
  void dispose() {
    _state.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    _state.value = .reading;
    final templates = Templates.of(context);
    // the list's own read may be bringing them: asked for one by one only
    // after it
    await templates.settled();
    if (!mounted) return;
    final asked = widget.ids.where((id) => templates.lookup(id) == null && !_gone.contains(id)).toList();
    if (asked.isEmpty) {
      _state.value = .quiet;
      return;
    }
    final gone = await templates.pull(asked);
    if (!mounted) return;
    _gone.addAll(gone ?? const {});
    final still = widget.ids.any((id) => templates.lookup(id) == null && !_gone.contains(id));
    _state.value = switch ((gone, still)) {
      // nothing was asked: no server to ask, so nothing to retry
      (null, _) => .quiet,
      (_, true) => .failed,
      (_, false) => .quiet,
    };
  }

  @override
  Widget build(BuildContext context) {
    final copy = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final style = textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant);
    return ValueListenableBuilder(
      valueListenable: _state,
      builder: (context, state, _) {
        return switch (state) {
          .reading => Text(
            copy.programSessionsReading,
            key: AppKeys.programSessionsReading(widget.programId),
            style: style,
          ),
          .failed => Row(
            spacing: 8,
            children: [
              Expanded(child: Text(copy.programSessionsMissing, style: style)),
              QuietButton(
                key: AppKeys.programSessionsRetry(widget.programId),
                onPressed: _read,
                child: Text(copy.retry),
              ),
            ],
          ),
          .quiet => const SizedBox.shrink(),
        };
      },
    );
  }
}

/// "Not today" (#312): sets [session] aside at once, with an Undo beside it.
/// One tap and done: no question, no reason asked for, nothing about a streak.
Future<void> _notToday(BuildContext context, Program program, Template session, {required bool fromBand}) async {
  final copy = L.of(context);
  final programs = Programs.of(context);
  final analytics = Analytics.of(context);
  final messenger = ScaffoldMessenger.of(context);

  analytics.programSkipped(fromBand: fromBand);
  // with "Not today" on, a program's skip offers its reason too
  if (Preferences.of(context).isOn(.notToday)) {
    final skip = await programs.skip(program, session: session.id);
    if (!context.mounted) return;
    return showSkipSheet(context, skip, title: copy.programSkipped(_sessionName(copy, session)));
  }
  // the Undo at once, where the tap was: the skip is on screen as soon as it
  // is made, and only its confirmation waits on the server — waiting for that
  // put the Undo up after the user had left the page
  final pending = programs.skip(program, session: session.id);
  messenger
    ..clearSnackBars()
    ..snack(
      copy.programSkipped(_sessionName(copy, session)),
      duration: actionSnackDuration,
      action: SnackBarAction(
        label: copy.undo,
        onPressed: () async {
          analytics.programUnskipped();
          await programs.unskip(await pending);
        },
      ),
    );
  await pending;
}

enum _SessionState { done, skipped, next, ahead }

/// A session in a band's strip: done in this cycle, up next, or still ahead.
class _SessionChip extends StatelessWidget {
  final String name;
  final _SessionState state;

  /// What a session the cycle is past wears: a tick, or the arrow of one
  /// stepped over.
  static const _marks = {_SessionState.done: Icons.check_rounded, _SessionState.skipped: Icons.redo_rounded};

  const new({required this.name, required this.state});

  @override
  Widget build(BuildContext context) {
    final copy = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final style = textTheme.labelMedium;

    final (Color? fill, BorderSide side, Color ink) = switch (state) {
      .done || .skipped => (colorScheme.surfaceContainerHighest, BorderSide.none, colorScheme.onSurfaceVariant),
      .next => (null, BorderSide(color: colorScheme.primary, width: 1.5), colorScheme.onSurface),
      .ahead => (null, BorderSide(color: colorScheme.outlineVariant), colorScheme.onSurfaceVariant),
    };

    return Semantics(
      label: switch (state) {
        .done => copy.programSessionDone(name),
        .skipped => copy.programSessionSkipped(name),
        .next => copy.programSessionNext(name),
        .ahead => name,
      },
      excludeSemantics: true,
      // a name cut short is there in full on a long press
      child: Tooltip(
        message: name,
        excludeFromSemantics: true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 160),
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: fill,
              shape: StadiumBorder(side: side),
            ),
            child: Padding(
              padding: const .symmetric(horizontal: 10, vertical: 4),
              child: Row(
                mainAxisSize: .min,
                spacing: 4,
                children: [
                  if (_SessionChip._marks[state] case final IconData icon) Icon(icon, size: 14, color: ink),
                  Flexible(
                    child: Text(
                      name,
                      style: style?.copyWith(color: ink),
                      maxLines: 1,
                      overflow: .ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A program the user stopped following: a card under the bands, so the way
/// back to it ("Follow again" on its page) is never lost.
class _StoppedProgram extends StatelessWidget {
  final Program program;
  final VoidCallback onOpen;

  const new({required this.program, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const .only(top: 8),
      child: _Banded(
        child: ProgramCard(name: program.name, status: L.of(context).programStopped, onTap: onOpen),
      ),
    );
  }
}

/// A Programs page with the switch turned off under it (#345). Off is the app
/// as if Programs had never been built, which has no such page, so it leaves
/// for the tab it was opened from rather than stay on a page that should not
/// exist.
///
/// A page about one [program] stays while that program is shown: a coach's
/// runs under Your coach alone (#593).
class _ProgramsOnly extends StatefulWidget {
  final Program? program;
  final Widget child;

  const new({required this.child, this.program});

  @override
  State<_ProgramsOnly> createState() => _ProgramsOnlyState();
}

class _ProgramsOnlyState extends State<_ProgramsOnly> {
  late final Preferences _preferences;

  @override
  void initState() {
    super.initState();
    _preferences = Preferences.of(context)..addListener(_onPreferences);
    // what the user goes easy on is marked on every Programs page (#396)
    GoEasy.of(context).ensure();
  }

  @override
  void dispose() {
    _preferences.removeListener(_onPreferences);
    super.dispose();
  }

  void _onPreferences() {
    if (!mounted || _preferences.programShown(widget.program)) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

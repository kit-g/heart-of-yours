part of 'settings.dart';

/// On People (#553, #819): each coach, what they see beyond the workouts
/// logged since accepting, and leaving them. Shown whatever Your coach's
/// switch says, so a student can leave a coach without turning coaching back
/// on; the switch itself is the pause.
class _YourCoaches extends StatefulWidget {
  const new();

  @override
  State<_YourCoaches> createState() => _YourCoachesState();
}

class _YourCoachesState extends State<_YourCoaches> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // read here too: with the switch off nothing else reads them, and leaving
    // a coach mustn't need coaching turned back on
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final coaching = Coaching.of(context);
      // a read that failed earlier (offline at launch) is asked again here,
      // where its absence would leave the page empty
      if (coaching.status == .idle || coaching.status == .failed) coaching.load();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Back in the app with this page up: what each coach is shown may have
  /// been changed on another device meanwhile, and a switch drawn from the
  /// old list would send the old list back with its next change (#583).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != .resumed) return;
    final coaching = Coaching.of(context);
    if (coaching.status != .loading) coaching.load();
  }

  @override
  Widget build(BuildContext context) {
    final coaches = Coaching.watch(context).coaches.toList();
    return Column(
      crossAxisAlignment: .stretch,
      children: [for (final coach in coaches) _CoachCard(coach: coach)],
    );
  }
}

class _CoachCard extends StatelessWidget {
  final Connection coach;

  const new({required this.coach});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    // a name an invitation showed is kept there
    Preferences.watch(context);
    // on its own line here, so one with no name says since when
    final title = coachLabel(context, coach);
    final paused = coach.status == .paused;
    final shares = {
      for (final share in coach.shares)
        if (ConnectionShare.values.where((each) => each.name == share).firstOrNull case final ConnectionShare known)
          known,
    };

    // one change at a time: each switch is drawn from the server's answer,
    // so while one is on its way the card's switches wait for it
    final sending = switch (coach.connectionId) {
      final String id => Coaching.watch(context).sharing(id),
      null => false,
    };

    // the feature switches' own look
    Widget share(ConnectionShare which, String title, {String? hint}) => SwitchListTile.adaptive(
      key: AppKeys.yourCoachShare(coach.connectionId ?? coach.targetId, which.name),
      contentPadding: .zero,
      title: Text(title),
      subtitle: switch (hint) {
        final String hint => Text(hint),
        null => null,
      },
      value: shares.contains(which),
      activeTrackColor: colorScheme.tertiaryContainer,
      activeThumbColor: colorScheme.onTertiaryContainer,
      inactiveTrackColor: colorScheme.outlineVariant,
      onChanged: switch (sending) {
        true => null,
        false => (on) {
          HapticFeedback.selectionClick();
          _try(context, () => Coaching.of(context).setShare(coach, which, on: on));
        },
      },
    );

    final id = coach.connectionId;
    return Padding(
      padding: const .only(bottom: 12),
      // a person, so a card: what is inside it is theirs and nobody else's
      child: DecoratedBox(
        key: AppKeys.yourCoach(id ?? coach.targetId),
        decoration: BoxDecoration(
          border: .all(color: colorScheme.outlineVariant),
          borderRadius: const .all(.circular(12)),
        ),
        child: Padding(
          padding: const .fromLTRB(16, 4, 4, 8),
          child: Column(
            crossAxisAlignment: .stretch,
            children: [
              Row(
                children: [
                  Expanded(child: Text(title, style: textTheme.titleMedium)),
                  // their one conversation (#556): only while Your coach
                  // runs, since off sends nothing anywhere
                  if ((id, Preferences.watch(context).isOn(.yourCoach)) case (final String id, true))
                    IconButton(
                      key: AppKeys.yourCoachMessage(id),
                      tooltip: messageCoach(context, coach),
                      icon: const Icon(Icons.forum_outlined),
                      color: colorScheme.primary,
                      onPressed: () => HeartRouter.of(context).openThread(id),
                    ),
                  Builder(
                    builder: (context) => IconButton(
                      key: AppKeys.yourCoachMenu(id ?? coach.targetId),
                      tooltip: l.moreOptions,
                      icon: Icon(switch (Theme.of(context).platform) {
                        .iOS || .macOS => Icons.more_horiz_rounded,
                        .android || .fuchsia || .linux || .windows => Icons.more_vert_rounded,
                      }),
                      onPressed: () => _menu(context),
                    ),
                  ),
                ],
              ),
              Padding(
                padding: const .only(right: 12),
                child: Column(
                  crossAxisAlignment: .stretch,
                  children: [
                    if (paused)
                      Text(
                        l.yourCoachPaused,
                        style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                      ),
                    share(.history, l.invitationShareHistory),
                    share(.goals, l.invitationShareGoals),
                    // the coach's software, not the coach (#583): never on by
                    // itself, so it is offered here and not among an
                    // invitation's shares
                    share(.assistant, l.yourCoachShareAssistant, hint: l.yourCoachShareAssistantHint),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// What is done to the coach and not shared with them: the house menu, off
  /// the card's own button.
  Future<void> _menu(BuildContext context) {
    final l = L.of(context);
    final ColorScheme(:error) = Theme.of(context).colorScheme;
    final name = knownCoachName(context, coach);
    final (:position, :constraints) = menuEndingUnder(context, width: 200);
    return showMenu<void>(
      context: context,
      position: position,
      constraints: constraints,
      items: [
        // this person's own name for them (#753): the server keeps it by the
        // connection, which one from before coaching had ids doesn't have
        if (coach.connectionId case final String id)
          PopupMenuItem<void>(
            key: AppKeys.yourCoachRename(id),
            onTap: () => renamePerson(
              context,
              connectionId: id,
              // an invitation's name reads as one they gave too
              given: switch (coach) {
                Connection(namedByYou: true, :final name?) => name,
                _ => null,
              },
              removable: coach.nameSetByYou,
              // one name for the person: theirs as a client too, where this
              // account coaches them
              onNamed: Roster.of(context).renamed,
            ),
            child: Text(l.coachingClientRename),
          ),
        PopupMenuItem<void>(
          key: AppKeys.yourCoachLeave(coach.connectionId ?? coach.targetId),
          onTap: () => _leave(context, name),
          child: Text(l.yourCoachLeave, style: TextStyle(color: error)),
        ),
      ],
    );
  }

  /// Leaving is immediate and can't be taken back, so it is asked once.
  Future<void> _leave(BuildContext context, String? name) async {
    final l = L.of(context);
    final sure = await showBrandedDialog<bool>(
      context,
      title: Text(switch (name) {
        final String name => l.yourCoachLeaveTitle(name),
        null => l.yourCoachLeaveUnnamed,
      }),
      content: Text(l.yourCoachLeaveBody),
      actions: [
        QuietButton(
          onPressed: () => Navigator.of(context, rootNavigator: true).pop(false),
          child: Text(l.cancel),
        ),
        QuietButton(
          danger: true,
          key: AppKeys.yourCoachLeaveConfirm,
          onPressed: () => Navigator.of(context, rootNavigator: true).pop(true),
          child: Text(l.yourCoachLeave),
        ),
      ],
    );
    if (sure != true || !context.mounted) return;
    await _try(context, () => Coaching.of(context).end(coach));
  }
}

/// A change the server refused or never heard: said once, and nothing here
/// changed, since the list follows the server's answer.
Future<void> _try(BuildContext context, Future<void> Function() change) async {
  final messenger = ScaffoldMessenger.of(context);
  final failed = L.of(context).invitationFailed;
  try {
    await change();
  } catch (_) {
    messenger.snack(failed);
  }
}

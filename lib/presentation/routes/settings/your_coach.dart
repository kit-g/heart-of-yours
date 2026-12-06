part of 'settings.dart';

/// Under Your coach's switch (#553): each coach, what they see beyond the
/// workouts logged since accepting, and leaving them. Shown whatever the switch
/// says, so a student can leave a coach without turning coaching back on; the
/// switch itself is the pause.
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
      if (mounted && Coaching.of(context).status == .idle) Coaching.of(context).load();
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

    // the feature switches' own look, a few rows up the same page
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

    return Padding(
      key: AppKeys.yourCoach(coach.connectionId ?? coach.targetId),
      padding: const .only(top: 8, bottom: 16),
      child: Column(
        crossAxisAlignment: .stretch,
        children: [
          Row(
            spacing: 8,
            children: [
              Expanded(child: Text(title, style: textTheme.titleMedium)),
              // this person's own name for them (#753): the server keeps it
              // by the connection, which one from before coaching had ids
              // doesn't have
              if (coach.connectionId case final String id)
                IconButton(
                  key: AppKeys.yourCoachRename(id),
                  tooltip: l.coachingClientRename,
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => renamePerson(
                    context,
                    connectionId: id,
                    // an invitation's name reads as one they gave too
                    given: switch (coach) {
                      Connection(namedByYou: true, :final name?) => name,
                      _ => null,
                    },
                    removable: coach.nameSetByYou,
                    // one name for the person: theirs as a client too, where
                    // this account coaches them
                    onNamed: Roster.of(context).renamed,
                  ),
                ),
            ],
          ),
          if (paused)
            Text(l.yourCoachPaused, style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant)),
          share(.history, l.invitationShareHistory),
          share(.goals, l.invitationShareGoals),
          // the coach's software, not the coach (#583): never on by itself,
          // so it is offered here and not among an invitation's shares
          share(.assistant, l.yourCoachShareAssistant, hint: l.yourCoachShareAssistantHint),
          // their one conversation (#556): only while Your coach runs, since
          // off sends nothing anywhere
          if ((coach.connectionId, Preferences.watch(context).isOn(.yourCoach)) case (final String id, true))
            Align(
              alignment: .centerLeft,
              child: QuietButton(
                plain: true,
                key: AppKeys.yourCoachMessage(id),
                onPressed: () => HeartRouter.of(context).openThread(id),
                icon: Icons.forum_outlined,
                child: Text(messageCoach(context, coach)),
              ),
            ),
          Align(
            alignment: .centerLeft,
            child: QuietButton(
              plain: true,
              danger: true,
              onPressed: () => _leave(context, knownCoachName(context, coach)),
              child: Text(l.yourCoachLeave),
            ),
          ),
        ],
      ),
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

part of 'coaching.dart';

/// The Coaching space's tabs, through [TabFrame], with the way back to the
/// user's own training at the foot of the rail, and a line leading back to a
/// workout of theirs still going.
///
/// It also keeps [Preferences.inCoachingSpace] true for as long as it is on
/// screen, and false once it goes, whichever way the user left: the way back,
/// a Live Activity, a shortcut, a link. A process killed inside the space
/// never clears it, which is what reopens the app there.
class CoachingFrame extends StatefulWidget {
  final StatefulNavigationShell shell;

  /// Back to the user's own space.
  final VoidCallback onYourTraining;

  /// Back to the user's own space, with their running workout open.
  final VoidCallback onBackToWorkout;

  /// Takes one of the two ways out above when the user taps it: at once, or
  /// after asking about a client's log or a session being written, which
  /// leaving would lose (#812). Declined, it never goes. The space going
  /// because coaching was switched off asks nothing.
  final void Function(VoidCallback go) leaving;

  const new({
    super.key,
    required this.shell,
    required this.onYourTraining,
    required this.onBackToWorkout,
    required this.leaving,
  });

  @override
  State<CoachingFrame> createState() => _CoachingFrameState();
}

class _CoachingFrameState extends State<CoachingFrame> {
  late final Preferences _preferences;

  @override
  void initState() {
    super.initState();
    _preferences = Preferences.of(context)..setInCoachingSpace(inside: true);
  }

  @override
  void dispose() {
    _preferences.setInCoachingSpace(inside: false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final CoachingFrame(:shell, :onYourTraining, :onBackToWorkout, :leaving) = widget;
    // switched off, or an account that may no longer coach, from inside the
    // space: it goes, as if it had never been built
    if (!coachingSpaceOn(context, listen: true)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => onYourTraining());
    }
    final l = L.of(context);
    return TabFrame(
      shell: shell,
      destinations: [
        (
          label: l.coachingClients,
          icon: (_) => const Icon(Icons.groups_rounded, key: AppKeys.coachingClientsStack),
          branch: 0,
        ),
        (
          label: l.coachingMessages,
          icon: (_) => const _MessagesIcon(),
          branch: 1,
        ),
        (
          label: l.coachingPrograms,
          icon: (_) => const Icon(Icons.event_repeat_rounded, key: AppKeys.coachingProgramsStack),
          branch: 2,
        ),
        (
          label: l.coachingMe,
          icon: (_) => const Icon(Icons.badge_outlined, key: AppKeys.coachingMeStack),
          branch: 3,
        ),
      ],
      onReselect: (context, _) => _backOut(context),
      railFooter: SpaceSwitch(
        key: AppKeys.coachingYourTraining,
        icon: Icons.fitness_center_rounded,
        label: l.coachingYourTraining,
        onPressed: () => leaving(onYourTraining),
      ),
      banner: Selector<Workouts, bool>(
        selector: (_, workouts) => workouts.hasActiveWorkout,
        builder: (_, running, _) => switch (running) {
          true => _WorkoutRunning(onBack: () => leaving(onBackToWorkout)),
          false => const SizedBox.shrink(),
        },
      ),
    );
  }
}

/// A tab tapped again is a back action, as in the user's own space: on one
/// pane, the pages open over the tab go, back to its first.
///
/// Each goes as the back button would take it, so a page with unsaved work
/// asks its question and stays, with what is under it, until answered. Where
/// pages sit beside their list, nothing covers it and what is open is left
/// alone.
Future<void> _backOut(BuildContext context) async {
  if (LayoutProvider.of(context) != .compact) return;
  final router = GoRouter.of(context);
  final delegate = router.routerDelegate;
  while (router.canPop()) {
    final before = delegate.currentConfiguration;
    await delegate.popRoute();
    // refused, or asking first: the rest wait with it
    if (delegate.currentConfiguration == before) return;
  }
}

/// The Messages tab's icon, with how many of the clients' messages wait
/// unread. Rebuilt for the count alone, not every word from [Messages].
class _MessagesIcon extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    // as one string: a list or a set built afresh is never equal to the last
    final clients = context.select<Coaching, String>(
      (coaching) => coaching.clients.map((each) => each.connectionId).nonNulls.join(' '),
    );
    final unread = context.select<Messages, int>((messages) => messages.unreadIn(clients.split(' ')));
    return UnreadBadge(
      count: unread,
      child: const Icon(Icons.forum_outlined, key: AppKeys.coachingMessagesStack),
    );
  }
}

/// The way out of the space on a compact window, in words beside its icon:
/// an icon alone could be mistaken for starting a workout, and this is the
/// only way back. A wide window has it at the foot of the rail instead.
class _YourTrainingButton extends StatelessWidget {
  final VoidCallback onPressed;

  const new({required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      key: AppKeys.coachingYourTraining,
      onPressed: onPressed,
      icon: const Icon(Icons.fitness_center_rounded),
      label: Text(L.of(context).coachingYourTraining),
    );
  }
}

/// One line while the user's own workout is still going: nothing about a
/// client is in their own space, so nothing about their workout is here
/// beyond this.
class _WorkoutRunning extends StatelessWidget {
  final VoidCallback onBack;

  const new({required this.onBack});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:colorScheme, :textTheme) = Theme.of(context);
    return Material(
      color: colorScheme.secondaryContainer,
      child: Padding(
        padding: const .symmetric(horizontal: 16, vertical: 4),
        child: Row(
          children: [
            Icon(Icons.fitness_center_rounded, size: 18, color: colorScheme.onSecondaryContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                l.coachingWorkoutRunning,
                style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSecondaryContainer),
                maxLines: 1,
                overflow: .ellipsis,
              ),
            ),
            TextButton(
              key: AppKeys.coachingBackToWorkout,
              onPressed: onBack,
              child: Text(l.coachingBackToWorkout),
            ),
          ],
        ),
      ),
    );
  }
}

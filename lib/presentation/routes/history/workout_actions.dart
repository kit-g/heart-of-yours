part of 'history.dart';

/// What can be done with a workout in History: one list, offered by its card's
/// ⋯ and by its own page's (#882), so neither can grow a way to do something
/// the other lacks.
enum _WorkoutAction {
  edit,
  saveAsTemplate,
  repeat,
  copyForAi,
  messageCoach,
  delete,
}

/// Where a workout action leads, as its host wires it: a card's page and the
/// workout's own page go to different places after the same action.
typedef _WorkoutActionHooks = ({
  VoidCallback? onStartNewWorkout,
  void Function(Workout)? onSaveAsTemplate,
  void Function(Workout)? onEditWorkout,
  void Function(Workout)? onDeleteWorkout,
});

typedef _WorkoutActionBundle = ({String copy, TextStyle? style, Widget icon});

/// The actions on offer, in menu order. Copy for AI (#259) is one while it is
/// on, and while it is still on offer: the item is the offer, spent the first
/// time it is seen, and asked about only if tapped (`docs/opt-in.md`). An
/// action whose host gives it nowhere to lead is absent rather than dead:
/// [edit] where the workout is already being edited, Repeat where nothing
/// would show the workout it starts, Save as template where there is no
/// editor to open.
Iterable<_WorkoutAction> _workoutActions(BuildContext context, _WorkoutActionHooks hooks) {
  final preferences = Preferences.of(context);
  final copies = preferences.isOn(.copyForAi) || preferences.shouldOffer(.copyForAi);
  if (copies) preferences.markOffered(.copyForAi);
  // a coach to write to, with Your coach on, where messages can be sealed
  final coached =
      preferences.isOn(.yourCoach) &&
      coachesToWrite(Coaching.of(context)).isNotEmpty &&
      DeviceKeys.of(context).supported;
  return _WorkoutAction.values.where(
    (action) => switch (action) {
      .edit => hooks.onEditWorkout != null,
      .saveAsTemplate => hooks.onSaveAsTemplate != null,
      .repeat => hooks.onStartNewWorkout != null,
      .copyForAi => copies,
      .messageCoach => coached,
      .delete => true,
    },
  );
}

/// [action] as a menu row, its value the action itself.
PopupMenuItem<T> _workoutActionItem<T extends Object>(BuildContext context, _WorkoutAction action, Workout workout) {
  final (:copy, :style, :icon) = _workoutActionBundle(context, action);
  return _workoutMenuRow<T>(
    key: switch (action) {
      .copyForAi => AppKeys.copyForAiWorkout(workout.id),
      .messageCoach => AppKeys.messageCoachAbout,
      .delete => AppKeys.deleteWorkout(workout.id),
      .edit || .saveAsTemplate || .repeat => null,
    },
    value: action as T,
    icon: icon,
    copy: copy,
    style: style,
  );
}

/// A row of a workout's ⋯, the card's or its page's: one size for every row,
/// whichever list it comes from.
PopupMenuItem<T> _workoutMenuRow<T>({
  Key? key,
  required T value,
  required Widget icon,
  required String copy,
  TextStyle? style,
  VoidCallback? onTap,
}) {
  return PopupMenuItem<T>(
    key: key,
    height: 40,
    value: value,
    onTap: onTap,
    child: Row(
      spacing: 4,
      children: [
        icon,
        // a longer item wraps in a menu's width, never past it
        Flexible(child: Text(copy, style: style)),
      ],
    ),
  );
}

_WorkoutActionBundle _workoutActionBundle(BuildContext context, _WorkoutAction action) {
  final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
  final l = L.of(context);
  return switch (action) {
    .edit => (copy: l.edit, style: textTheme.titleSmall, icon: const Icon(Icons.edit_rounded, size: 16)),
    .saveAsTemplate => (
      copy: l.saveAsTemplate,
      style: textTheme.titleSmall,
      icon: const Icon(Icons.add_rounded, size: 16),
    ),
    .repeat => (copy: l.repeat, style: textTheme.titleSmall, icon: const Icon(Icons.fitness_center_rounded, size: 16)),
    .copyForAi => (
      copy: l.copyForAi,
      style: textTheme.titleSmall,
      icon: const Icon(Icons.auto_awesome_outlined, size: 16),
    ),
    .messageCoach => (
      copy: l.messagesCoachAboutWorkout,
      style: textTheme.titleSmall,
      icon: const Icon(Icons.add_comment_outlined, size: 16),
    ),
    .delete => (
      copy: l.delete,
      style: textTheme.titleSmall?.copyWith(color: colorScheme.error),
      icon: Icon(Icons.delete, size: 16, color: colorScheme.error),
    ),
  };
}

/// Does [action] to [workout], leading where [hooks] say. A menu it opens in
/// turn (the coach picker) hangs under [anchor], the control that opened the
/// first one, or under [context]'s own box.
Future<void> _doWorkoutAction(
  BuildContext context,
  _WorkoutAction action,
  Workout workout,
  _WorkoutActionHooks hooks, {
  BuildContext? anchor,
}) async {
  switch (action) {
    case .delete:
      return _confirmDeleteWorkout(context, workout, hooks.onDeleteWorkout);
    case .repeat:
      if (!Workouts.of(context).hasActiveWorkout) return _confirmRepeat(context, workout, hooks.onStartNewWorkout);
      await startWorkoutOverActive(context, () {
        hooks.onStartNewWorkout?.call();
        return Workouts.of(context).startWorkout(source: .repeat, template: repeatOf(workout));
      });
    case .saveAsTemplate:
      return hooks.onSaveAsTemplate?.call(workout);
    case .edit:
      return hooks.onEditWorkout?.call(workout);
    case .copyForAi:
      return copyWorkoutForAi(context, workout);
    case .messageCoach:
      // the conversation with the coach, its next message about this
      // workout (#556): one coach per domain, so one is picked from several
      final messages = Messages.of(context);
      final router = HeartRouter.of(context);
      final picked = switch (coachesToWrite(Coaching.of(context))) {
        [] => null,
        [final coach] => coach.connectionId,
        final coaches => await showMenu<String>(
          context: context,
          position: menuUnder(anchor ?? context),
          items: [
            for (final coach in coaches)
              PopupMenuItem(
                key: AppKeys.messageCoachPick(coach.connectionId!),
                value: coach.connectionId,
                child: Text(coachLabel(context, coach)),
              ),
          ],
        ),
      };
      if (picked == null) return;
      messages.writeAbout(picked, MessageSubject(.workout, workout.id));
      router.openThread(picked);
  }
}

/// Asks before deleting [workout]. [onDeleted] runs before the delete itself,
/// so a page showing the workout can leave before it is gone from under it.
Future<void> _confirmDeleteWorkout(BuildContext context, Workout workout, void Function(Workout)? onDeleted) {
  final ThemeData(:colorScheme, :textTheme) = Theme.of(context);
  final L(:deleteWorkoutTitle, :deleteWorkoutBody, :cancel, :deleteThis, :deleted, :deleteWorkoutFailed) = L.of(
    context,
  );
  return showBrandedDialog(
    context,
    title: Text(deleteWorkoutTitle, textAlign: .center),
    content: Text(deleteWorkoutBody, textAlign: .center),
    icon: Icon(Icons.error_outline_rounded, color: colorScheme.error),
    actions: [
      Column(
        spacing: 8,
        children: [
          PrimaryButton.wide(
            backgroundColor: colorScheme.surfaceContainerHighest,
            child: Center(child: Text(cancel)),
            onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
          ),
          PrimaryButton.wide(
            key: AppKeys.deleteWorkoutConfirm,
            backgroundColor: colorScheme.errorContainer,
            child: Center(
              child: Text(deleteThis, style: textTheme.bodyMedium?.copyWith(color: colorScheme.onErrorContainer)),
            ),
            onPressed: () async {
              final scaffold = ScaffoldMessenger.of(context);
              final workouts = Workouts.of(context);
              final anomalies = Provider.of<Anomalies?>(context, listen: false);
              Navigator.of(context, rootNavigator: true).pop();
              onDeleted?.call(workout);
              try {
                await workouts.deleteWorkout(workout.id);
              } catch (error, stacktrace) {
                // the device kept it, and so does History: said, and reported
                unawaited(reportToSentry(error, stacktrace: stacktrace));
                scaffold.snack(deleteWorkoutFailed);
                return;
              }
              // its flags go with it at the next sweep, read sooner (#820)
              unawaited(anomalies?.entryChanged(workout.id));
              scaffold.snack(deleted);
            },
          ),
        ],
      ),
    ],
  );
}

/// Asks before starting [workout] again when nothing is running.
Future<void> _confirmRepeat(BuildContext context, Workout workout, VoidCallback? onStartNewWorkout) {
  final ThemeData(:colorScheme) = Theme.of(context);
  final L(:startNewWorkoutFromTemplate, :cancel, :startWorkout) = L.of(context);
  return showBrandedDialog(
    context,
    title: Text(startNewWorkoutFromTemplate, textAlign: .center),
    icon: Icon(Icons.check_circle_outline_rounded, color: colorScheme.onPrimaryContainer),
    actions: [
      Column(
        spacing: 8,
        children: [
          PrimaryButton.wide(
            backgroundColor: colorScheme.surfaceContainerHighest,
            child: Center(child: Text(cancel, textAlign: .center)),
            onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
          ),
          PrimaryButton.wide(
            child: Center(child: Text(startWorkout, textAlign: .center)),
            onPressed: () {
              Navigator.of(context, rootNavigator: true).pop();
              onStartNewWorkout?.call();
              Workouts.of(context).startWorkout(source: .repeat, template: repeatOf(workout));
            },
          ),
        ],
      ),
    ],
  );
}

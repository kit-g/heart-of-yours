part of 'goals.dart';

/// The rungs of a goal, in the order they are climbed.
///
/// This is where a ladder is actually built: the summary row can show the one
/// you are working toward, but adding a second rung, giving it a deadline or
/// seeing when an earlier one fell needs a list.
///
/// Achieved rungs are stated, not celebrated — a date and a muted tick.
class GoalLadder extends StatelessWidget {
  final Goal goal;
  final Preferences settings;

  /// The goal's exercise's scale its targets read in (see [goalScale]).
  final ChartScale scale;

  const new({
    super.key,
    required this.goal,
    required this.settings,
    required this.scale,
  });

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final l = L.of(context);

    return Column(
      crossAxisAlignment: .stretch,
      children: [
        Padding(
          padding: const .fromLTRB(16, 0, 16, 4),
          child: Text(l.goalLadder, style: textTheme.titleMedium),
        ),
        for (final (index, stage) in goal.stages.indexed)
          _Rung(
            key: AppKeys.ladderRung(stage.id ?? '$index'),
            goal: goal,
            stage: stage,
            settings: settings,
            scale: scale,
            // a recurring goal has one standing target; there is no ladder to
            // take a rung out of
            onRemove: switch (goal.cadence == null && goal.stages.length > 1) {
              true => () => _removeRung(context, stage),
              false => null,
            },
          ),
        if (goal.cadence == null)
          Align(
            alignment: .centerLeft,
            child: Padding(
              padding: const .fromLTRB(16, 8, 16, 16),
              child: PrimaryButton.shrunk(
                key: AppKeys.addRung,
                onPressed: () => _addRung(context),
                child: Row(
                  spacing: 6,
                  children: [
                    const Icon(Icons.add_rounded, size: 20),
                    Text(l.goalAddRung),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _addRung(BuildContext context) async {
    final goals = Goals.of(context);
    final exercise = goalExercise(goal, Exercises.of(context));

    final rung = await showRungDialog(context, goal: goal, exercise: exercise);
    if (rung == null) return;

    if (!context.mounted) return;

    // Appended as typed; [Goals.inDeadlineOrder] puts it where it falls due.
    await _amend(context, () => goals.update(goal.copyWith(stages: [...goal.stages, rung])));
  }

  Future<void> _removeRung(BuildContext context, GoalStage stage) {
    final stages = goal.stages.where((each) => each.id != stage.id).toList();
    final goals = Goals.of(context);
    return _amend(context, () => goals.update(goal.copyWith(stages: stages)));
  }
}

class _Rung extends StatelessWidget {
  final Goal goal;
  final GoalStage stage;
  final Preferences settings;
  final ChartScale scale;
  final VoidCallback? onRemove;

  const new({
    super.key,
    required this.goal,
    required this.stage,
    required this.settings,
    required this.scale,
    this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme, :dividerColor) = Theme.of(context);
    final l = L.of(context);

    final unit = goal.unitLabel(context, settings, scale);
    final target = goal.convert(settings, scale, stage.target).trimmed();
    final isCurrent = stage.id == goal.currentStage?.id;

    final row = Padding(
      // Outside the ink, so the splash stops short of the edge instead of
      // running the full bleed. The swipe background sits behind all of this
      // and still runs edge to edge — `Dismissible` clips it to nothing at
      // rest, so the inset never shows red.
      padding: const .symmetric(horizontal: 8),
      child: InkWell(
        // An achieved rung is history. Editing its target would rewrite what
        // was met and when, so the row stops being tappable once it has fallen
        // — a new rung is the way forward, not a redefined old one.
        onTap: switch (stage.isAchieved) {
          true => null,
          false => () => _edit(context),
        },
        borderRadius: const .all(.circular(8)),
        child: Padding(
          // the rest of the sheet's inset; the 8 above plus this lines the text
          // up with everything else in the sheet
          padding: const .symmetric(horizontal: 8, vertical: 10),
          child: Row(
            spacing: 12,
            children: [
              Icon(
                // circled, to pair with the empty circle an unmet rung shows —
                // filled against outline reads as done without celebrating it
                stage.isAchieved ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                size: 18,
                // achieved reads as settled, not as a prize
                color: stage.isAchieved ? colorScheme.onSurfaceVariant : dividerColor,
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: .start,
                  spacing: 2,
                  children: [
                    Text(
                      switch (unit) {
                        final String unit => '$target $unit',
                        null => target,
                      },
                      style: switch (isCurrent) {
                        true => textTheme.bodyLarge,
                        false => textTheme.bodyLarge?.copyWith(color: colorScheme.onSurfaceVariant),
                      },
                    ),
                    if (_state(l) case final String state)
                      switch (stage.achievedBy) {
                        // the session credited with the rung — a link back to it,
                        // and the only affordance that opens something other than
                        // this rung's own editor
                        final String workoutId => InkWell(
                          onTap: () => _openWorkout(context, workoutId),
                          borderRadius: const .all(.circular(4)),
                          child: Row(
                            mainAxisSize: .min,
                            spacing: 4,
                            children: [
                              Text(
                                state,
                                style: textTheme.bodySmall?.copyWith(color: colorScheme.primary),
                              ),
                              Icon(Icons.open_in_new_rounded, size: 12, color: colorScheme.primary),
                            ],
                          ),
                        ),
                        null => Text(
                          state,
                          style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      },
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    // A goal needs a rung, so the last one cannot be swiped away — offering the
    // gesture and then refusing it would be worse than not offering it.
    return switch (onRemove) {
      final VoidCallback remove => _SwipeToDelete(
        dismissKey: ValueKey('GoalRung.${stage.id}'),
        onDelete: remove,
        child: row,
      ),
      null => row,
    };
  }

  /// Achieved beats due: once a rung has fallen, when it fell is the fact worth
  /// stating, and its old deadline stops mattering.
  ///
  /// Null for a recurring goal with nothing stamped — it has no deadline to be
  /// without. Its period is the deadline, and the header already states it, so
  /// "No deadline" there was noise advertising a thing that cannot apply.
  String? _state(L l) {
    return switch ((stage.achievedAt, stage.dueOn)) {
      (final DateTime at, _) => l.goalAchievedOn(DateFormat.yMMMd(l.localeName).format(at.toLocal())),
      (_, final DateTime due) => l.goalDue(DateFormat.yMMMd(l.localeName).format(due)),
      _ when goal.cadence != null => null,
      _ => l.goalNoDeadline,
    };
  }

  /// Opens the session credited with this rung.
  ///
  /// Resolved on tap rather than while building. `achievedBy` has no foreign
  /// key and the server never cleans it up — deleting the workout leaves the id
  /// behind on purpose, since cleanup could not reach the user's other devices
  /// anyway. So the link can be stale, and the honest answer is only knowable
  /// when someone asks for it.
  ///
  /// Resolving per rung during build would also mean a fetch on every frame:
  /// [Workouts.fetchWorkout] notifies, which rebuilds, which fetches again.
  ///
  /// The fetch reaches the server when the mirror misses, so "gone" now means
  /// the server would not produce it either — not merely that this device never
  /// downloaded it, which is what the message used to claim.
  Future<void> _openWorkout(BuildContext context, String workoutId) async {
    final workouts = Workouts.of(context);
    final router = HeartRouter.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context, rootNavigator: true);
    final gone = L.of(context).goalWorkoutGone;

    final resolved = workouts.lookup(workoutId) != null || await workouts.fetchWorkout(workoutId);

    switch (resolved) {
      case false:
        messenger.snack(gone);
      case true:
        navigator.pop();
        // over the profile, so Back returns to the goal's card
        router.pushWorkoutOver(workoutId);
    }
  }

  Future<void> _edit(BuildContext context) async {
    final goals = Goals.of(context);
    final exercise = goalExercise(goal, Exercises.of(context));

    final edited = await showRungDialog(context, goal: goal, exercise: exercise, stage: stage);
    if (edited == null) return;

    final stages = goal.stages.map((each) => each.id == stage.id ? edited : each).toList();
    if (!context.mounted) return;
    await _amend(context, () => goals.update(goal.copyWith(stages: stages)));
  }
}

part of 'exercises.dart';

/// Whether [source]'s menu offers to move its history (#338): the page was
/// given somewhere to go afterwards, there is an account to move it on, the
/// account has [source] (one made offline, or refused, it has yet to), and the
/// workout in progress, if any, does not hold [source]. That workout lives on
/// the device alone: its sets would save under [source] once the history had
/// left it, and fail outright where the move deleted it. [listen] is for a
/// build, and watches what it reads: adding [source] to the workout, or the
/// account going, takes the offer away, and the button with it when the move
/// is all the menu has (#710).
bool _canMoveHistory(
  BuildContext context,
  Exercise source, {
  required void Function(Exercise)? onMoved,
  bool listen = false,
}) {
  if (onMoved == null) return false;
  final workouts = listen ? Workouts.watch(context) : Workouts.of(context);
  final holdsSource = switch (workouts.activeWorkout) {
    null => false,
    final workout => workout.any((each) => each.exercise.id == source.id),
  };
  final exercises = listen ? Exercises.watch(context) : Exercises.of(context);
  return exercises.canMoveHistoryOf(source) && !holdsSource;
}

/// Moves [source]'s history onto an exercise the user picks: the target, then
/// what the move would do, then the move. [onMoved] is handed the target once
/// the history is there.
Future<void> _onMoveHistory(
  BuildContext context,
  Exercise source, {
  required void Function(Exercise target) onMoved,
}) async {
  final exercises = Exercises.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final copy = L.of(context);

  final target = await showSingleExercisePicker(
    context,
    except: source.id,
    // greyed, not hidden (#338): one the account has yet to have, made
    // offline or refused (#917), and one that logs its sets otherwise
    refuses: (exercise) => switch ((
      exercises.isOwedCreate(exercise),
      exercises.canMoveHistoryOf(exercise),
      logsAlike(exercise, source),
    )) {
      (true, _, _) => copy.moveHistoryNotSaved(exercise.name),
      // the device can't tell yet whether the account has it
      (false, false, _) => copy.moveHistoryNotKnown(exercise.name),
      (false, true, false) => copy.moveHistoryIncompatible(exercise.name, source.name),
      (false, true, true) => null,
    },
  );
  if (target == null || !context.mounted) return;

  // started now, and read by the dialog once it is up: its failure is the
  // dialog's to show, never an unhandled error in the meantime
  final preview = exercises.previewMove(source, target)..ignore();
  final confirmed = await showBrandedDialog<bool>(
    context,
    title: Text(copy.moveHistoryTitle(target.name), textAlign: .center),
    content: _MovePreview(preview: preview, source: source, target: target),
  );
  if (confirmed != true || !context.mounted) return;

  // everything that reads the mirror, gathered while the page is still here
  final templates = Templates.of(context);
  final workouts = Workouts.of(context);
  final timers = Timers.of(context);
  final goals = Goals.of(context);
  final charts = Charts.of(context);
  final previous = PreviousExercises.of(context);
  final programs = Programs.of(context);

  // what the move comes to, as it lands: said, and every reader of the
  // mirror asked again
  Future<void> landed(
    Future<void> move, {
    ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? Function()? going,
  }) async {
    // a move that was still going says what it came to over that, at once:
    // its own "still moving" closed if it still shows, never another snack
    void say(String text) {
      going?.call()?.close();
      messenger.snack(text);
    }

    try {
      await move;
    } on ExerciseMoveRefused catch (refused) {
      say(_refusal(copy, refused.reason, source: source, target: target));
      return;
    } on MoveNotAsked {
      // the session ended before it went: nothing was asked, nothing to say
      return;
    } on MoveStillGoing catch (going) {
      // out past the deadline: said so, and the rest once it lands
      final shown = messenger.snack(copy.moveHistoryStillGoing(target.name));
      // closing one already gone would hide whatever shows now
      var gone = false;
      unawaited(shown.closed.then((_) => gone = true));
      return landed(going.landed, going: () => gone ? null : shown);
    } catch (e, s) {
      reportToSentry(e, stacktrace: s);
      say(copy.moveHistoryFailed);
      return;
    }

    // before the source's page can rebuild over an exercise that may be
    // gone; a page left meanwhile has nothing to move off
    if (going == null || context.mounted) onMoved(target);
    say(copy.moveHistoryDone(target.name));

    // the mirror was re-keyed under every one of these
    unawaited(templates.reread());
    unawaited(workouts.reread(source.id));
    unawaited(timers.init());
    unawaited(goals.init());
    unawaited(charts.reload());
    unawaited(previous.init());
    // rules, ladders, advances, bases and share targets (heart-api#226)
    unawaited(programs.reread());
  }

  await landed(exercises.moveHistory(source, target));
}

/// Why the server refused to move [source]'s history onto [target]. The app
/// never asks for the same exercise twice, so that refusal, like an unknown
/// one, means an exercise has gone from the account since the page read it.
/// An incompatible one means the two have drifted apart since: a category
/// changed on another device.
String _refusal(L copy, ExerciseMoveRefusal reason, {required Exercise source, required Exercise target}) {
  return switch (reason) {
    .sameExercise || .unknownExercise => copy.moveHistoryGone,
    .incompatibleExercise => copy.moveHistoryIncompatible(target.name, source.name),
  };
}

/// What the move would do, as the server's dry run counts it, and the Move
/// button once it has. A preview that fails says so, and offers nothing.
class _MovePreview extends StatelessWidget {
  final Future<ExerciseMoveReport> preview;
  final Exercise source;
  final Exercise target;

  const new({required this.preview, required this.source, required this.target});

  @override
  Widget build(BuildContext context) {
    final copy = L.of(context);
    final ThemeData(:colorScheme, :textTheme) = Theme.of(context);

    return FutureBuilder<ExerciseMoveReport>(
      future: preview,
      builder: (context, snapshot) {
        final lines = switch (snapshot) {
          AsyncSnapshot(hasData: true, :final data!) => [
            ..._counts(copy, data),
            if (data.preferencesDropped > 0) copy.moveHistoryPreferenceDropped(target.name, source.name),
            if (data.sourceDeleted) copy.moveHistorySourceDeleted(source.name),
            copy.moveHistoryFinal,
          ],
          AsyncSnapshot(error: ExerciseMoveRefused(:final reason)) => [
            _refusal(copy, reason, source: source, target: target),
          ],
          AsyncSnapshot(hasError: true) => [copy.moveHistoryFailed],
          _ => null,
        };

        return Column(
          mainAxisSize: .min,
          spacing: 8,
          children: [
            switch (lines) {
              null => const Padding(
                padding: .all(16),
                child: CircularProgressIndicator.adaptive(),
              ),
              List<String> lines => Text(lines.join('\n'), textAlign: .center),
            },
            const SizedBox(height: 4),
            PrimaryButton.wide(
              backgroundColor: colorScheme.surfaceContainerHighest,
              child: Center(child: Text(copy.cancel)),
              onPressed: () => Navigator.of(context, rootNavigator: true).pop(false),
            ),
            if (snapshot.hasData)
              PrimaryButton.wide(
                backgroundColor: colorScheme.errorContainer,
                child: Center(
                  child: Text(
                    copy.moveHistoryAction,
                    style: textTheme.bodyMedium?.copyWith(color: colorScheme.onErrorContainer),
                  ),
                ),
                onPressed: () => Navigator.of(context, rootNavigator: true).pop(true),
              ),
          ],
        );
      },
    );
  }

  /// One line of what moves, naming only what there is.
  static List<String> _counts(L copy, ExerciseMoveReport report) {
    final parts = [
      if (report.workoutExercises > 0) copy.moveHistoryLogged(report.workoutExercises),
      if (report.templateExercises > 0) copy.moveHistoryTemplates(report.templateExercises),
      if (report.goals > 0) copy.moveHistoryGoals(report.goals),
    ];
    return switch (parts) {
      [] => [copy.moveHistoryNothing],
      _ => [parts.join(' · ')],
    };
  }
}

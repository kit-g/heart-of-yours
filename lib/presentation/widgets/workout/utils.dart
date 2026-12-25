part of 'workout_detail.dart';

const _fixedColumnWidth = 32.0;

/// The set column, which is wider than the number it holds.
///
/// Its header is a *word* — "Set" fits in a number's worth of space, "Serie"
/// and "Подход" do not, and at 32pt Spanish came out as "Seri / e". The column
/// is sized for the header and the chip follows it, so the number stays
/// centred under its own label. [_ColumnLabel] catches whatever still does not
/// fit.
const _setColumnWidth = 44.0;
const _fixedButtonHeight = 24.0;

/// The Previous column's share of a set row, kept as a gap where the column is
/// absent (#591): the value cells are as wide as they ever are.
const _previousFlex = 3;
const _emptyValue = '-';

final _floatingPointFormatters = <TextInputFormatter>[
  const NDigitFloatingPointFormatter(),
  FilteringTextInputFormatter.singleLineFormatter,
];

final _integerFormatters = <TextInputFormatter>[
  FilteringTextInputFormatter.digitsOnly,
  LengthLimitingTextInputFormatter(4),
];

/// [column]'s header for an exercise of [category]: its unit, or what it
/// counts. [override] is the exercise's own unit, when it has one.
String _columnLabel(L l, Preferences prefs, MeasurementUnit? override, Category category, SetColumn column) {
  String weightUnit() {
    return switch (override ?? prefs.weightUnit) {
      .metric => l.kg,
      .imperial => l.lbs,
    };
  }

  // a carry is measured in metres or yards, not in fractions of a km
  final carry = category == .weightedDistance;

  String distanceUnit() {
    return switch ((carry, override ?? prefs.distanceUnit)) {
      (true, .metric) => l.metresShort,
      (true, .imperial) => l.yardsShort,
      (false, .metric) => l.km,
      (false, .imperial) => l.mile,
    };
  }

  return switch (column) {
    .weight => switch (category) {
      .weightedBodyWeight => '+${weightUnit()}',
      .assistedBodyWeight => '-${weightUnit()}',
      .barbell ||
      .dumbbell ||
      .machine ||
      .repsOnly ||
      .cardio ||
      .duration ||
      .weightedDistance ||
      .weightedDuration => weightUnit(),
    },
    .reps => l.reps,
    .distance => distanceUnit(),
    .duration => l.time,
  };
}

extension on TextEditingController {
  void selectAllText() {
    selection = TextSelection(
      baseOffset: 0,
      extentOffset: value.text.length,
    );
  }
}

/// Index in [items] where [dragged] would land if dropped on [hovered] — the
/// slot the drop indicator marks, and the slot the reorder actually produces.
///
/// A downwards drag lands *after* [hovered], an upwards drag *before* it, which
/// is what makes dropping onto the neighbour directly below do something: a
/// plain insert-before would put the exercise back where it already was.
/// A null [hovered] means the trailing target, i.e. append.
///
/// Returns null when there is nothing to draw or move.
int? dropIndex(List<WorkoutExercise> items, WorkoutExercise? dragged, WorkoutExercise? hovered) {
  if (dragged == null) return null;
  if (hovered == null) return items.length;

  final from = items.indexOf(dragged);
  final to = items.indexOf(hovered);

  if (from < 0 || to < 0 || from == to) return null;

  return switch (from < to) {
    true => to + 1,
    false => to,
  };
}

/// After a replace in a program's workout (#354): whether [to] takes [from]'s
/// place in the program's sessions too. Just today is the answer that keeps
/// things as they were, and the one a dismissal gives.
Future<bool> askReplaceInProgram(
  BuildContext context, {
  required String program,
  required String from,
  required String to,
}) async {
  final ThemeData(:colorScheme) = Theme.of(context);
  final l = L.of(context);
  final inProgram = await showBrandedDialog<bool>(
    context,
    title: Text(l.replaceScopeTitle(program), textAlign: .center),
    content: Text(l.replaceScopeBody(to, from), textAlign: .center),
    actions: [
      Builder(
        builder: (context) {
          void answer({required bool inProgram}) => Navigator.of(context, rootNavigator: true).pop(inProgram);
          return Column(
            spacing: 8,
            children: [
              PrimaryButton.wide(
                key: WorkoutDetailKeys.replaceInProgram,
                backgroundColor: colorScheme.surfaceContainerHighest,
                onPressed: () => answer(inProgram: true),
                child: Center(
                  child: Text(l.replaceInProgram, style: TextStyle(color: colorScheme.onSurface)),
                ),
              ),
              PrimaryButton.wide(
                key: WorkoutDetailKeys.replaceJustToday,
                onPressed: () => answer(inProgram: false),
                child: Center(child: Text(l.replaceJustToday)),
              ),
            ],
          );
        },
      ),
    ],
  );
  return inProgram ?? false;
}

Future<void> showFinishWorkoutDialog(BuildContext context, Workouts workouts, {VoidCallback? onFinish}) async {
  final ThemeData(:colorScheme) = Theme.of(context);
  final Workouts(:activeWorkout) = workouts;
  final Workout(:isValid, :isStarted) = activeWorkout!;
  final L(
    :cancel,
    :finish,
    :finishWorkoutTitle,
    :finishWorkoutBody,
    :finishWorkoutWarningTitle,
    :finishWorkoutWarningBody,
    :readyToFinish,
    :notReadyToFinish,
  ) = L.of(
    context,
  );

  /// Finishes, and tells the caller it has.
  void finishNow() {
    Navigator.of(context, rootNavigator: true).pop();
    finishWorkout(context, workouts);
    onFinish?.call();
  }

  final actions = [
    // its colors read inside the dialog, so a theme that changes while it is
    // open repaints the buttons too
    Builder(
      builder: (context) {
        return Column(
          spacing: 8,
          children: [
            PrimaryButton.wide(
              backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
              onPressed: () {
                Navigator.of(context, rootNavigator: true).pop();
              },
              child: Center(
                child: Text(notReadyToFinish),
              ),
            ),
            PrimaryButton.wide(
              onPressed: finishNow,
              child: Center(
                child: Text(readyToFinish),
              ),
            ),
          ],
        );
      },
    ),
  ];

  if (isValid) {
    return showBrandedDialog(
      context,
      title: Text(finishWorkoutTitle),
      icon: Icon(
        Icons.check_circle_outline_rounded,
        color: colorScheme.onPrimaryContainer,
      ),
      content: Text(
        finishWorkoutBody,
        textAlign: .center,
      ),
      actions: actions,
    );
  }

  // A program's session names what is left unticked (#349): a target never
  // saves itself, and a set left on its ghost is the easiest one to forget.
  // What was typed can still be kept, when that is all the list holds.
  // Nothing done at all is no finish to name sets for: that is a cancel.
  final unticked = _untickedInPlan(context, activeWorkout);
  if (unticked.isNotEmpty && workouts.activeWorkoutHasContent) {
    return _showUntickedSetsDialog(
      context,
      planned: unticked,
      canSave: workouts.hasTypedButUntickedSets && unticked.every((each) => each.$2.every((set) => set.canBeCompleted)),
      canDiscard: isStarted,
      onDiscard: finishNow,
      onSave: () {
        workouts.completeTypedSets();
        finishNow();
      },
    );
  }

  // Sets carrying values that were never ticked. Whether they count is the
  // user's call and nobody else's: completing them silently credits a session
  // somebody may only have planned, and dropping them silently is how a typed
  // set used to vanish. So the finish asks, in as many words, and the two
  // answers are both spelled out.
  if (workouts.hasTypedButUntickedSets) {
    return _showUntickedSetsDialog(
      context,
      canDiscard: isStarted,
      onDiscard: finishNow,
      onSave: () {
        workouts.completeTypedSets();
        finishNow();
      },
    );
  }

  // Not "did a set get ticked" but "would finishing keep anything": a set typed
  // and left unticked counts, and used to fall through to the cancel dialog —
  // the only way out of which is discarding the session (#F3).
  if (isStarted || workouts.activeWorkoutHasContent) {
    return showBrandedDialog(
      context,
      title: Text(finishWorkoutWarningTitle),
      icon: Icon(
        Icons.error_outline_rounded,
        color: colorScheme.error,
      ),
      content: Text(
        finishWorkoutWarningBody,
        textAlign: .center,
      ),
      actions: actions,
    );
  }

  return showCancelWorkoutDialog(context, onFinish: onFinish);
}

/// Asks about sets that hold something and aren't ticked, which a save drops:
/// keep them, or save without them. [planned] names a program session's, by
/// exercise; without it they are only said to be there. [canSave] when all of
/// them hold a set to keep, and [canDiscard] when something ticked is left
/// without them: an answer that makes no sense is absent, not a trap. [words]
/// are the live finish's, unless given.
Future<void> _showUntickedSetsDialog(
  BuildContext context, {
  List<(WorkoutExercise, List<ExerciseSet>)> planned = const [],
  bool canSave = true,
  required bool canDiscard,
  required VoidCallback onDiscard,
  required VoidCallback onSave,
  ({String body, String back, String discard})? words,
}) {
  final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
  final l = L.of(context);
  final (:body, :back, :discard) =
      words ?? (body: l.untickedSetsBody, back: l.notReadyToFinish, discard: l.discardUntickedSets);
  return showBrandedDialog(
    context,
    title: Text(l.untickedSetsTitle),
    icon: Icon(Icons.checklist_rounded, color: colorScheme.error),
    content: switch (planned) {
      [] => Text(body, textAlign: .center),
      final planned => Column(
        mainAxisSize: .min,
        crossAxisAlignment: .start,
        spacing: 4,
        children: [
          Text(l.untickedPlanBody),
          for (final (exercise, sets) in planned)
            Text(
              l.untickedSetsOf(
                exercise.exercise.name,
                sets.length,
                sets.map((set) => _setLabel(l, exercise, set)).join(', '),
              ),
              style: textTheme.bodyMedium?.copyWith(fontWeight: .w600),
            ),
        ],
      ),
    },
    actions: [
      // its colors read inside the dialog, as the finish's are
      Builder(
        builder: (context) {
          final ThemeData(:colorScheme) = Theme.of(context);
          return Column(
            spacing: 8,
            children: [
              PrimaryButton.wide(
                backgroundColor: colorScheme.surfaceContainerHighest,
                onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
                child: Center(child: Text(back)),
              ),
              if (canDiscard)
                PrimaryButton.wide(
                  key: WorkoutDetailKeys.discardUnticked,
                  backgroundColor: canSave ? colorScheme.surfaceContainerHighest : null,
                  onPressed: onDiscard,
                  child: Center(child: Text(discard)),
                ),
              if (canSave)
                PrimaryButton.wide(
                  key: WorkoutDetailKeys.saveUnticked,
                  onPressed: onSave,
                  child: Center(child: Text(l.saveUntickedSets)),
                ),
            ],
          );
        },
      ),
    ],
  );
}

/// Asks, before a workout logged after the fact is saved, about the sets in it
/// that hold something and aren't ticked, as the finish does, then runs
/// [save]; with none, at once. A copy or a template comes filled in, and the
/// save keeps only what is ticked.
void saveAskingUnticked(BuildContext context, Workout workout, VoidCallback save) {
  final holding = workout
      .expand((exercise) => exercise)
      .where((set) => !set.isCompleted && set.canBeCompleted)
      .toList();
  final planned = _untickedInPlan(context, workout);
  if (holding.isEmpty && planned.isEmpty) return save();
  final l = L.of(context);
  void answer(VoidCallback first) {
    Navigator.of(context, rootNavigator: true).pop();
    first();
    save();
  }

  _showUntickedSetsDialog(
    context,
    planned: planned,
    words: (body: l.untickedLogBody, back: l.stayHere, discard: l.saveWithoutUnticked),
    // those that hold nothing are named too, and go either way
    canSave: holding.isNotEmpty,
    canDiscard: workout.expand((exercise) => exercise).any((set) => set.isCompleted && set.canBeCompleted),
    onDiscard: () => answer(() {}),
    onSave: () => answer(() {
      for (final set in holding) {
        set.isCompleted = true;
      }
    }),
  );
}

Future<void> showCancelWorkoutDialog(BuildContext context, {VoidCallback? onFinish}) {
  final ThemeData(:colorScheme) = Theme.of(context);
  final L(
    :cancelWorkoutBody,
    :cancelWorkoutTitle,
    :cancelWorkout,
    :resumeWorkout,
  ) = L.of(
    context,
  );
  return showBrandedDialog(
    context,
    title: Text(cancelWorkoutTitle),
    content: Text(
      cancelWorkoutBody,
      textAlign: .center,
    ),
    icon: Icon(
      Icons.error_outline_rounded,
      color: colorScheme.error,
    ),
    actions: [
      // its colors read inside the dialog, as the finish's do
      Builder(
        builder: (dialog) {
          final ThemeData(:colorScheme, :textTheme) = Theme.of(dialog);
          return Column(
            spacing: 8,
            children: [
              PrimaryButton.wide(
                backgroundColor: colorScheme.surfaceContainerHighest,
                child: Center(
                  child: Text(resumeWorkout),
                ),
                onPressed: () {
                  Navigator.of(context, rootNavigator: true).pop();
                },
              ),
              PrimaryButton.wide(
                backgroundColor: colorScheme.errorContainer,
                child: Center(
                  child: Text(
                    cancelWorkout,
                    style: textTheme.bodyMedium?.copyWith(color: colorScheme.onErrorContainer),
                  ),
                ),
                onPressed: () {
                  Navigator.of(context, rootNavigator: true).pop();
                  Navigator.of(context).maybePop();
                  cancelAllNotifications();
                  Workouts.of(context).cancelActiveWorkout();
                  onFinish?.call();
                },
              ),
            ],
          );
        },
      ),
    ],
  );
}

/// Starts a workout through [start] — asking first when one is already going
/// (#228). Every way into a new workout comes through here: the user confirms
/// discarding the active one, and it is cancelled (deleted) before [start]
/// runs, so the old one can never be left behind half-alive. Completes with
/// whether [start] ran.
Future<bool> startWorkoutOverActive(BuildContext context, Future<void> Function() start) async {
  final workouts = Workouts.of(context);
  if (workouts.hasActiveWorkout) {
    final discard = await _showDiscardActiveWorkoutDialog(context);
    if (discard != true) return false;
    cancelAllNotifications();
    await workouts.cancelActiveWorkout();
  }
  await start();
  return true;
}

Future<bool?> _showDiscardActiveWorkoutDialog(BuildContext context) {
  final ThemeData(:colorScheme, :textTheme) = Theme.of(context);
  final L(:cancelCurrentWorkoutTitle, :cancelCurrentWorkoutBody, :keepCurrentAccount, :cancelAndStartNewWorkout) = L.of(
    context,
  );
  return showBrandedDialog<bool>(
    context,
    title: Text(cancelCurrentWorkoutTitle, textAlign: .center),
    content: Text(cancelCurrentWorkoutBody, textAlign: .center),
    icon: Icon(Icons.error_outline_rounded, color: colorScheme.error),
    actions: [
      Column(
        spacing: 8,
        children: [
          PrimaryButton.wide(
            backgroundColor: colorScheme.surfaceContainerHighest,
            child: Center(child: Text(keepCurrentAccount, textAlign: .center)),
            onPressed: () => Navigator.of(context, rootNavigator: true).pop(false),
          ),
          PrimaryButton.wide(
            key: WorkoutDetailKeys.discardAndStart,
            backgroundColor: colorScheme.errorContainer,
            child: Center(
              child: Text(
                cancelAndStartNewWorkout,
                style: textTheme.bodyMedium?.copyWith(color: colorScheme.onErrorContainer),
                textAlign: .center,
              ),
            ),
            onPressed: () => Navigator.of(context, rootNavigator: true).pop(true),
          ),
        ],
      ),
    ],
  );
}

/// Finishes the active workout: saves it, mirrors it to Health, and shows its
/// summary. The one finish path — the phone's dialog calls it once the user
/// confirmed, and so does the watch's Finish (#183), which confirmed on the
/// wrist. [context] needs no route of its own: navigation goes through
/// [HeartRouter].
Future<void> finishWorkout(BuildContext context, Workouts workouts, {DateTime? at}) {
  workouts.activeWorkout?.resolveName(L.of(context).defaultWorkoutName());

  // Read before navigating: the screen this context belongs to is on its way
  // out, and the mirror below runs long after it has gone.
  final health = Health.of(context);

  // Whether Heart may put a permission sheet in front of this user. True only
  // once they have engaged with health at all — someone who never accepted the
  // invitation should not meet a Health prompt because they finished a workout.
  // See [Health.recordWorkout].
  final mayAsk = Preferences.of(context).healthAsked(health.userId);

  // The watch app, if it is on (#184): read here for the same reason as health.
  final watch = switch (Preferences.of(context).isOn(.watchApp)) {
    true => watchLink(Theme.of(context).platform),
    _ => null,
  };

  // **The session this device holds, not the one the finish resolves to.**
  //
  // `finishActiveWorkout` completes with the device's copy (#916), and the
  // server's replaces it in History once the push lands. A server copy's
  // embedded exercises are not the catalogue's: they arrive without the
  // library's health annotation, so reading the activity off them labelled
  // every swim `other` in the Health app. Caught on a simulator, with the
  // annotation sitting correctly in the local catalogue the whole time.
  //
  // This object is the one `finish()` mutates in place, so by the time the
  // future below runs it carries the same start and end — and the exercises the
  // user actually picked.
  final session = workouts.activeWorkout;

  HeartRouter.of(context).goToWorkoutDone(workouts.activeWorkout?.id);
  cancelAllNotifications();

  // Told before the finish, not after it: the finish clears the active workout,
  // the watch hears "no workout" at once, and a workout session that ends
  // without being told it was finished is thrown away as a cancel. The answer
  // is whether the watch measured this session — then it saves the workout, and
  // the phone must not write a second, unmeasured one beside it.
  final measured = switch ((watch, session)) {
    (WatchLink watch, Workout session) => watch.finish(session.id, end: at ?? DateTime.now()),
    _ => Future.value(false),
  };

  // A Wear OS watch that measured this session asks, once, whether its
  // readings go into Health Connect (#461) — at the first finish they are
  // about, in Health Connect's own sheet. The watch holds them until the
  // answer reaches it with the next state.
  final preferences = Preferences.of(context);
  if ((watch, session, Theme.of(context).platform, preferences.watchReadings) case (
    WatchLink watch,
    Workout session,
    .android,
    null,
  )) {
    unawaited(
      watch.measures(session.id).then((measuring) async {
        if (!measuring) return;
        await preferences.setWatchReadings(on: await health.askWatchReadings());
      }),
    );
  }

  // which template exercise each of the session's exercises came from, read
  // before the finish drops the ones nobody ticked (#350)
  // a coach's program grows under Your coach alone (#593)
  final grows = switch (session) {
    Workout(:final String programId) && final finished when programIdShown(context, programId) => (
      workout: finished,
      template: switch (finished.templateId) {
        final String id => Templates.of(context).lookup(id),
        null => null,
      },
    ),
    _ => null,
  };
  final slots = switch (grows) {
    (:final workout, :final template) => slotsOf(workout, template),
    null => null,
  };

  final finishing = workouts.finishActiveWorkout(at: at);

  // a program's growth rules run over the session once it is written (#350),
  // here rather than on the Done page so a finish nobody watches still moves
  // the program; Done reads the answer back. Off, the program stays as it was
  if (grows case (:final workout, :final template)) {
    // the steps it takes are refused for a workout the server hasn't got: they
    // wait for the push, not only the finish (#916)
    final landed = finishing.then((done) => workouts.landed(done?.id ?? workout.id));
    Programs.of(context).grow(workout, session: template, slots: slots, after: landed);
  }

  // "last time" and the picker's recency both read the finished session out
  // of the mirror; until this they kept the launch's view all session long
  final previous = PreviousExercises.of(context);
  unawaited(finishing.then((_) => previous.init()));

  // Mirror the session into the device's health store — deliberately not
  // awaited. The user is already looking at the summary screen, and whether
  // HealthKit accepted a courtesy copy is not something a finished workout
  // should wait on, let alone fail on.
  //
  // Chained off the finish rather than fired beside it, so the write sees an
  // ended workout with its empty sets already dropped.
  unawaited(
    finishing.then(
      (_) async {
        if (session case Workout finished when !await measured) {
          // The name is copy, and this is the layer that owns it.
          await health.recordWorkout(finished, title: finished.name, mayAsk: mayAsk);
        }
      },
    ),
  );

  return finishing;
}

/// Set by the idle reminder's tap (#134); the active workout's sheet raises
/// the offer once it is up, and clears it.
final _finishAtLastSetRequested = ValueNotifier(false);

/// Asks the active workout's sheet to offer [offerFinishAtLastSet] when it is
/// next on screen — at once, if it already is.
void requestFinishAtLastSet() => _finishAtLastSetRequested.value = true;

/// A workout left running, opened from the idle reminder (#134): offered to
/// end at its last set, with pausing on and a set ticked. Off, or with nothing
/// ticked to place the end at, the reminder opens the workout and no more.
Future<void> offerFinishAtLastSet(BuildContext context, Workouts workouts) async {
  if (!Preferences.of(context).isOn(.pauseWorkout)) return;
  if (workouts.lastTickedAt case DateTime at) {
    await _showFinishAtLastSetDialog(context, workouts, at);
  }
}

/// Offers to end the active workout at its last set, [at], rather than now. Finishing goes the one finish
/// way, back in time, which cuts any pause taken since; anything not ticked by
/// then is not kept, as with any finish. "Keep going" leaves it as it was.
Future<void> _showFinishAtLastSetDialog(BuildContext context, Workouts workouts, DateTime at) {
  final l = L.of(context);
  return showBrandedDialog(
    context,
    title: Text(l.finishedAtTitle(DateFormat.jm(l.localeName).format(at.toLocal()))),
    // the colours read inside the dialog, so a theme switched under it follows
    icon: Builder(
      builder: (context) {
        return Icon(Icons.history_toggle_off_rounded, color: Theme.of(context).colorScheme.onPrimaryContainer);
      },
    ),
    content: Text(l.finishedAtBody, textAlign: .center),
    actions: [
      Builder(
        builder: (dialog) {
          return Column(
            spacing: 8,
            children: [
              PrimaryButton.wide(
                key: WorkoutDetailKeys.keepGoing,
                backgroundColor: Theme.of(dialog).colorScheme.surfaceContainerHighest,
                onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
                child: Center(child: Text(l.keepGoing)),
              ),
              PrimaryButton.wide(
                key: WorkoutDetailKeys.finishAtLastSet,
                onPressed: () {
                  Navigator.of(context, rootNavigator: true).pop();
                  finishWorkout(context, workouts, at: at);
                },
                child: Center(child: Text(l.finish)),
              ),
            ],
          );
        },
      ),
    ],
  );
}

/// Pauses the active workout [at] (#134) — the phone's menu and the watch both
/// come through here. A rest running then is skipped: its clock has stopped
/// with the workout's, and its notification would call the user back to a
/// workout they stepped away from.
Future<void> pauseActiveWorkout(BuildContext context, {DateTime? at}) async {
  final workouts = Workouts.of(context);
  // a pause that will be refused leaves the rest running
  if (!workouts.canPause) return;
  Alarms.of(context).stopActiveExerciseTimer();
  return workouts.pause(at: at);
}

/// Adds a drop to [set]'s effort in the active workout (#614). A rest running
/// stops: a drop goes on with the effort just rested from, so that rest is
/// over, and the effort's own rest starts when its last drop is ticked.
Future<void> _addActiveDrop(BuildContext context, WorkoutExercise exercise, ExerciseSet set) {
  final alarms = Alarms.of(context);
  if (alarms.activeExerciseTimer != null) alarms.stopActiveExerciseTimer();
  return Workouts.of(context).addDrop(exercise, set);
}

Future<void> showDeleteImageDialog(
  BuildContext context,
  Workout workout,
  WorkoutImage image, {
  required Future<void> Function(BuildContext context) onDeleted,
}) {
  final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
  final L(
    :deleteImageDialogBody,
    :deleteImageDialogTitle,
    :cancel,
    :removePhoto,
  ) = L.of(
    context,
  );
  return showBrandedDialog(
    context,
    title: Text(deleteImageDialogTitle),
    content: Text(
      deleteImageDialogBody,
      textAlign: .center,
    ),
    icon: Icon(
      Icons.delete_forever,
      color: colorScheme.error,
    ),
    actions: [
      Column(
        spacing: 8,
        children: [
          PrimaryButton.wide(
            backgroundColor: colorScheme.surfaceContainerHighest,
            child: Center(
              child: Text(cancel),
            ),
            onPressed: () {
              Navigator.of(context, rootNavigator: true).pop();
            },
          ),
          PrimaryButton.wide(
            backgroundColor: colorScheme.errorContainer,
            child: Center(
              child: Text(
                removePhoto,
                style: textTheme.bodyMedium?.copyWith(color: colorScheme.onErrorContainer),
              ),
            ),
            onPressed: () => onDeleted(context),
          ),
        ],
      ),
    ],
  );
}

/// [workout] to do again: its exercises, their notes and supersets, and its
/// sets to fill in, under an id of its own. Not its photos, which a copy keeps:
/// they are of that day.
Workout repeatOf(Workout workout) => workout.copy()..images?.clear();

/// Starts [template] as [startingWorkout] lays it out, pinned notes and all,
/// with the plan a program's session carries (#566).
Future<void> startPlanned(
  BuildContext context,
  Workouts workouts,
  Template template, {
  required WorkoutSource source,
}) {
  final (:workout, :plan) = startingWorkout(context, template);
  return workouts.startWorkout(source: source, template: workout, plan: plan, applyPinnedNotes: true);
}

/// [template] as the workout it starts. A program's session, while its
/// program is shown (Programs on, or a coach's under Your coach, #593), comes
/// with its targets as the program has them this time (#349):
/// a share of a base as a weight on the user's plates, a lighter cycle
/// lighter. Anything else starts as it was written, with no plan.
PlannedWorkout startingWorkout(BuildContext context, Template template) => layoutOf(context, template)();

/// [startingWorkout], for later: what it needs is read now, so it can be laid
/// out once [context] is gone. With a time, as one that began then, for one
/// logged after the fact.
PlannedWorkout Function([DateTime? at]) layoutOf(BuildContext context, Template template) {
  if (!programIdShown(context, template.programId)) return ([_]) => (workout: template.toWorkout(), plan: null);
  final programs = Programs.of(context);
  final firstWeekday = firstWeekdayOf(context);
  final round = roundToPlates(context);
  return ([at]) => programs.plan(template, now: DateTime.now(), at: at, firstWeekday: firstWeekday, round: round);
}

/// The sets a program's session leaves unticked, by exercise (#349): those
/// that aim for something or hold something typed. Empty for any other
/// workout, and while its program is not shown.
List<(WorkoutExercise, List<ExerciseSet>)> _untickedInPlan(BuildContext context, Workout workout) {
  if (!programIdShown(context, workout.programId)) return const [];
  return [
    for (final exercise in workout)
      if (exercise.where((set) => !set.isCompleted && (set.target != null || set.canBeCompleted)).toList()
          case final List<ExerciseSet> sets when sets.isNotEmpty)
        (exercise, sets),
  ];
}

/// [set] as its row names it: its number among [exercise]'s plain sets, or
/// its type's letter.
String _setLabel(L l, WorkoutExercise exercise, ExerciseSet set) {
  return switch (set.setType) {
    .normal => '${exercise.takeWhile((each) => each != set).where((each) => each.setType == .normal).length + 1}',
    final type => type.letter(l),
  };
}

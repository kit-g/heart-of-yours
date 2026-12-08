part of 'history.dart';

/// The most of a card's exercise row its result may take: a best set and its
/// drops (#614) are cut short there, and the name keeps the rest.
const _resultShare = 0.6;

class WorkoutItem extends StatelessWidget {
  final Workout workout;
  final void Function(Workout)? onTap;
  final bool showsMenuButton;
  final VoidCallback? onStartNewWorkout;
  final void Function(Workout)? onSaveAsTemplate;
  final void Function(Workout)? onEditWorkout;
  final void Function(Workout)? onDeleteWorkout;
  final Future<void> Function(Iterable<Media>, {required int startingIndex, String? workoutId})? onTapImageIcon;

  /// Whether this card is the one open in a two-pane detail view.
  final bool highlighted;

  /// The Done page's summary: each exercise's records as pills under its
  /// line, as of this workout.
  final bool showsRecords;

  /// History's compact card (#611): three lines — the name and its badges;
  /// the date and the numbers; the muscle groups trained — in place of the
  /// exercise list. A choice in Settings; the Done page never asks for it.
  final bool compact;

  /// What workouts trained, read once for the whole list (#610): the page's
  /// own, so a compact card does not resolve its exercises again. Absent, the
  /// card reads its own.
  final WorkoutGroups? trained;

  /// Whether the card says who cheered the workout (#580): History's does,
  /// with Your coach on and a coach to cheer it.
  final bool showsCheers;

  const new({
    super.key,
    required this.workout,
    this.onTap,
    this.showsMenuButton = true,
    this.onStartNewWorkout,
    this.onSaveAsTemplate,
    this.onEditWorkout,
    this.onDeleteWorkout,
    this.onTapImageIcon,
    this.highlighted = false,
    this.showsRecords = false,
    this.compact = false,
    this.trained,
    this.showsCheers = false,
  });

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final l = L.of(context);
    final prefs = Preferences.watch(context);
    // The hero slot: total volume when the workout has one, else the best
    // set of its first exercise — labeled by the exercise itself.
    // Convert once, round once. This used to truncate twice — `toInt()` on the
    // metric total and again after `asPounds` — which always lost volume and
    // could make the total smaller than the single set it was the total of: one
    // set of 13 lbs × 7 showed "Best set volume 91 lbs" beside "TOTAL VOLUME
    // 90 lbs". 7 × 5.8967 kg is 41.277, truncated to 41, converted to 90.38,
    // truncated to 90; the honest answer is 91.
    final String? volume = switch ((_volume(workout), prefs.weightUnit)) {
      (double total, .imperial) when total > 0 => l.lb(total.asPounds.round()),
      (double total, .metric) when total > 0 => '${total.round()} ${l.kg}',
      _ => null,
    };
    // the compact card names the volume or nothing: a best set on its line
    // would read as the whole session (#611)
    if (compact) return _compactCard(context, volume);
    final (String heroValue, String heroLabel) = switch (volume) {
      final String total => (total, l.totalVolume),
      null => switch (workout.firstOrNull) {
        null => ('-', l.totalVolume),
        // the same line the exercise's row reads, its side said (#549)
        var exercise => (_resultText(context, exercise), exercise.exercise.name),
      },
    };
    return Card(
      color: switch (highlighted) {
        true => colorScheme.secondaryContainer,
        false => null,
      },
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: InkWell(
        // matches the card theme's corner
        borderRadius: const BorderRadius.all(Radius.circular(12)),
        onTap: () => onTap?.call(workout),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 10, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      workout.name ?? '?',
                      style: textTheme.titleLarge?.copyWith(fontSize: 17),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  _badges(context),
                ],
              ),
              Text(
                L.of(context).fullDate(workout.start),
                style: textTheme.bodySmall,
              ),
              // a session their coach logged for them (#560), while Your coach
              // is on: off, it is a workout like any other
              if (_coach(context) case final String coach)
                Padding(
                  key: AppKeys.loggedBy(workout.id),
                  padding: const .only(top: 4),
                  child: Text(
                    L.of(context).loggedBy(coach),
                    style: textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.primary),
                  ),
                ),
              if (workout.note case String note)
                Padding(
                  padding: const .only(top: 6),
                  child: Text(
                    note,
                    style: textTheme.bodyMedium,
                    maxLines: 2,
                    overflow: .ellipsis,
                  ),
                ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: _Stat(
                      value: workout.duration?.formatted(context) ?? '-',
                      label: l.duration,
                    ),
                  ),
                  Expanded(
                    child: _Stat(
                      value: heroValue,
                      label: heroLabel,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ColoredBox(
                color: colorScheme.outlineVariant,
                child: const SizedBox(height: 1, width: double.infinity),
              ),
              const SizedBox(height: 8),
              Column(
                spacing: 4,
                children: [
                  for (final exercise in workout)
                    Column(
                      crossAxisAlignment: .start,
                      spacing: 2,
                      children: [
                        LayoutBuilder(
                          builder: (context, constraints) => Row(
                            spacing: 12,
                            children: [
                              Expanded(
                                child: Text(
                                  // the sets done, a drop set one however many drops (#614)
                                  '${exercise.exercise.name} ×${exercise.countEfforts((set) => set.isCompleted)}',
                                  style: textTheme.bodySmall,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              // a best set with drops carries them after it, cut
                              // short at a share of the row so the name keeps
                              // the rest (#614)
                              ConstrainedBox(
                                constraints: BoxConstraints(maxWidth: (constraints.maxWidth - 12) * _resultShare),
                                child: _ResultLine(parts: _result(context, exercise)),
                              ),
                            ],
                          ),
                        ),
                        // the Done page's summary: what this exercise set, as pills
                        if (showsRecords) _ExercisePills(workout: workout, exercise: exercise),
                      ],
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The compact card (#611). Its own layout, not the full one cut short:
  /// - the name, with the badges and the menu, as on the full card;
  /// - the day, the duration and the [volume], on one line;
  /// - a note, when there is one, in a line of its own;
  /// - what the session was, without opening it: the muscle groups it
  ///   trained, by the History filter's rule (#610), head to foot, then any
  ///   exercise no group answers to (a run, a swim) by its name. Until the
  ///   library is read the line stays blank rather than guess from the
  ///   workout's own copies and change under the reader.
  Widget _compactCard(BuildContext context, String? volume) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final l = L.of(context);
    final exercises = Exercises.of(context);
    final groups = trained ?? WorkoutGroups(exercises.lookup);
    final done = WorkoutGroups.done(workout).map((each) => each.exercise);
    // each group with its family's colour (#617); an exercise no group
    // answers to has no colour to wear
    final what = switch (exercises.isInitialized) {
      false => const <(MuscleFamily?, String)>[],
      true => [
        for (final group in _inBodyOrder(groups.of(workout))) (MuscleFamily.of(group), group.label(l)),
        ...{
          for (final exercise in done.where((each) => groups.ofExercise(each).isEmpty))
            (null, exercises.lookup(exercise.id)?.name ?? exercise.name),
        },
      ],
    };
    final said = what.map((each) => each.$2).join(', ');
    final numbers = [
      DateFormat.MMMEd(l.localeName).format(workout.start.toLocal()),
      ?workout.duration?.formatted(context),
      ?volume,
    ];

    return Card(
      key: AppKeys.compactWorkout(workout.id),
      color: highlighted ? colorScheme.secondaryContainer : null,
      margin: const .symmetric(horizontal: 16, vertical: 4),
      child: InkWell(
        // matches the card theme's corner
        borderRadius: const .all(.circular(12)),
        onTap: () => onTap?.call(workout),
        child: Padding(
          padding: const .fromLTRB(16, 6, 10, 10),
          child: Column(
            crossAxisAlignment: .start,
            spacing: 2,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      workout.name ?? '?',
                      style: textTheme.titleLarge?.copyWith(fontSize: 16),
                      maxLines: 1,
                      overflow: .ellipsis,
                    ),
                  ),
                  _badges(context),
                ],
              ),
              Text(
                numbers.join(' · '),
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.tertiary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
                maxLines: 1,
                overflow: .ellipsis,
              ),
              if (_coach(context) case final String coach)
                Text(
                  key: AppKeys.loggedBy(workout.id),
                  l.loggedBy(coach),
                  style: textTheme.bodySmall?.copyWith(color: colorScheme.primary),
                ),
              // the user's own words about it, if any: one line of them
              if (workout.note case final String note)
                Text(note, style: textTheme.bodyMedium, maxLines: 1, overflow: .ellipsis),
              // held at its height while blank, so nothing moves when it fills
              Text.rich(
                key: AppKeys.compactWorkoutGroups(workout.id),
                TextSpan(
                  children: [
                    for (final (index, (family, name)) in what.indexed) ...[
                      if (index > 0) const TextSpan(text: ', '),
                      if (family != null) ...[
                        WidgetSpan(alignment: .middle, child: FamilyDot(family, size: 7)),
                        const TextSpan(text: ' '),
                      ],
                      TextSpan(text: name),
                    ],
                  ],
                ),
                // the names alone: the dots are their colour, not more words
                semanticsLabel: said,
                style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                maxLines: 1,
                overflow: .ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Who logged this session for the user, by name (#560): only while Your
  /// coach is on — off, it is a workout like any other.
  String? _coach(BuildContext context) {
    if (!Preferences.watch(context).isOn(.yourCoach)) return null;
    // as their connection names them now, over the name the workout came with
    return coachNameOf(context, workout.loggedBy, held: workout.loggedByName, listen: true);
  }

  /// The card's badges and its menu, at the end of its first line: the same
  /// on the full card and the compact one.
  Widget _badges(BuildContext context) {
    final l = L.of(context);
    return Row(
      children: [
        // who cheered it (#580). First, so one that arrives after the card
        // was drawn moves none of the badges beside it
        if (showsCheers && Preferences.watch(context).isOn(.yourCoach) && Coaching.watch(context).hasCoach)
          CheerMark(workout: workout),
        // a day records fell: how many, as of that workout
        _RecordCount(workout: workout),
        // something in it looks off, and is not decided (#428)
        _ToReview(workout: workout),
        // a program's session: the program, in the Workout tab
        PartOfProgram(
          programId: workout.programId,
          size: 18,
          onOpen: (program) => HeartRouter.of(context).pushProgramOver(program.id!),
        ),
        if (workout case Workout(:Map images) when images.isNotEmpty)
          FeedbackButton(
            tooltip: l.viewProgressPhotos,
            onPressed: () {
              onTapImageIcon?.call(
                [...images.values],
                startingIndex: 0,
                workoutId: workout.id,
              );
            },
            child: const Icon(Icons.image_rounded),
          ),
        if (showsMenuButton)
          PopupMenuButton<_WorkoutOption>(
            tooltip: l.moreOptions,
            style: const ButtonStyle(
              visualDensity: VisualDensity(vertical: -3, horizontal: -3),
            ),
            padding: EdgeInsets.zero,
            icon: const Icon(Icons.more_horiz),
            onSelected: (option) => _onTapOption(context, option, workout),
            itemBuilder: (context) {
              return _options(context).map(
                (option) {
                  final (:copy, :style, :icon) = _item(context, option);
                  return PopupMenuItem<_WorkoutOption>(
                    key: switch (option) {
                      .copyForAi => AppKeys.copyForAiWorkout(workout.id),
                      .messageCoach => AppKeys.messageCoachAbout,
                      .edit || .saveAsTemplate || .repeat || .delete => null,
                    },
                    height: 40,
                    value: option,
                    child: Row(
                      spacing: 4,
                      children: [
                        icon,
                        // a longer item wraps in a menu's width, never past it
                        Flexible(
                          child: Text(
                            copy,
                            style: style,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ).toList();
            },
          ),
      ],
    );
  }

  /// Weight moved: load × reps, over the lifting categories only, each set
  /// counted for the implements it moved and the sides it did (#624).
  ///
  /// Not `Workout.total`, which adds up each exercise's own `total` — seconds
  /// for a plank, a count for push-ups, kg × seconds for a loaded hold — and
  /// so put a 45-second hold into the volume as 1080 kg.
  static double _volume(Workout workout) {
    // the model's rule, the one the totals in SQL and the server's follow:
    // weight that helps (assisted work) is no volume
    return workout.fold(0.0, (sum, each) => sum + _done(each).fold(0.0, (sum, set) => sum + (set.volume ?? 0)));
  }

  /// What the card counts: the working sets that were ticked, the same sets as
  /// its ×N. heart_models' own `best`/`total` read every set but warm-ups, so a
  /// workout holding an unticked set showed an exercise done ×0 with a "best"
  /// beside it, and counted that set in the volume (#613).
  static Iterable<ExerciseSet> _done(WorkoutExercise exercise) {
    return exercise.where((set) => set.isCompleted && set.setType != .warmup);
  }

  /// The best ticked working set, or none when nothing was done. Never a
  /// drop, which holds no best (#614); with nothing else done, none.
  static ExerciseSet? _best(WorkoutExercise exercise) {
    final done = _done(exercise).where((set) => set.setType != .drop);
    return switch (done.isEmpty) {
      true => null,
      false => done.reduce(
        (one, two) => switch (one >= two) {
          true => one,
          false => two,
        },
      ),
    };
  }

  /// The best set, said with its other side when it was one of a pair
  /// (#549): "12 kg x 10 / 9 (L/R)", each side's drops after its own part
  /// (#614). The sides pair over the efforts, so a drop between them does not
  /// part them.
  static ({String numbers, String? mark}) _result(BuildContext context, WorkoutExercise exercise) {
    final prefs = Preferences.of(context);
    final unit = Exercises.of(context).unitFor(exercise.exercise.id);
    String format(ExerciseSet? set) {
      return _formatSet(context, set, unit ?? prefs.weightUnit, unit ?? prefs.distanceUnit);
    }

    return switch (_best(exercise)) {
      final ExerciseSet best => sideLineParts(
        L.of(context),
        _done(exercise).where((set) => set.setType != .drop).lineOf(best),
        format,
        after: (set) => _dropsAfter(context, exercise, set),
      ),
      null => (numbers: format(null), mark: null),
    };
  }

  /// [_result] as one string, for the hero.
  static String _resultText(BuildContext context, WorkoutExercise exercise) {
    return switch (_result(context, exercise)) {
      (:final numbers, mark: final String mark) => '$numbers $mark',
      (:final numbers, mark: null) => numbers,
    };
  }

  /// The ticked drops of [best]'s effort, as the tail of its line: " → 8 x 8
  /// → 6 x 8", the unit said once, by the set itself. Nothing for a set with
  /// no drops, or one measured in anything but weight and reps.
  static String _dropsAfter(BuildContext context, WorkoutExercise exercise, ExerciseSet? best) {
    if (best == null) return '';
    final prefs = Preferences.of(context);
    final unit = Exercises.of(context).unitFor(exercise.exercise.id) ?? prefs.weightUnit;
    return exercise
        .effortOf(best)
        .skip(1)
        .where((drop) => drop.isCompleted)
        .map(
          (drop) => switch ((drop.weight, drop.reps)) {
            (final double weight, final int reps) when weight > 0 => ' → ${prefs.weight(weight, unit: unit)} x $reps',
            (_, final int reps) => ' → ${reps}x',
            _ => '',
          },
        )
        .join();
  }

  static String _formatSet(
    BuildContext context,
    ExerciseSet? set,
    MeasurementUnit weightUnit,
    MeasurementUnit distanceUnit,
  ) {
    final l = L.of(context);
    switch (set?.category) {
      case .weightedBodyWeight:
      case .assistedBodyWeight:
      case .machine:
      case .dumbbell:
      case .barbell:
        final label = switch (weightUnit) {
          .imperial => l.lbs,
          .metric => l.kg,
        };
        return switch (set?.weight) {
          // if weight is 0 or unset: 15x
          null => '${set?.reps ?? 0}x',
          double weight when weight <= 0 => '${set?.reps ?? 0}x',
          // e.g. 11 kg x 15 reps
          double weight => '${Preferences.of(context).weight(weight, unit: weightUnit)} $label x ${set?.reps ?? 0}',
        };
      case .cardio:
        final label = switch (distanceUnit) {
          .imperial => l.milesPlural,
          .metric => l.km,
        };
        return switch ((set?.distance, set?.duration)) {
          // e.g. 11 km / 10 min
          (double distance, int seconds) =>
            '${Preferences.of(context).distance(distance, unit: distanceUnit)} $label / ${seconds.formatted(context)}',
          _ => '',
        };
      case .repsOnly:
        return switch (set?.reps) {
          int reps => '${reps}x',
          _ => '',
        };
      case .duration:
        return switch (set?.duration) {
          int seconds => Duration(seconds: seconds).formatted(context),
          _ => '',
        };
      case .weightedDistance:
        final weight = switch (weightUnit) {
          .imperial => l.lbs,
          .metric => l.kg,
        };
        final distance = switch (distanceUnit) {
          .imperial => l.yardsShort,
          .metric => l.metresShort,
        };
        final prefs = Preferences.of(context);
        return switch ((set?.weight, set?.distance)) {
          // e.g. 40 kg / 30 m
          (double kg, double km) =>
            '${prefs.weight(kg, unit: weightUnit)} $weight / ${prefs.shortDistance(km, unit: distanceUnit)} $distance',
          _ => '',
        };
      case .weightedDuration:
        final label = switch (weightUnit) {
          .imperial => l.lbs,
          .metric => l.kg,
        };
        return switch ((set?.weight, set?.duration)) {
          // e.g. 20 kg / 1:00
          (double kg, int seconds) =>
            '${Preferences.of(context).weight(kg, unit: weightUnit)} $label / ${seconds.formatted(context)}',
          _ => '',
        };
      case null:
        return '';
    }
  }

  Future<void> _onTapOption(BuildContext context, _WorkoutOption option, Workout workout) async {
    switch (option) {
      case _WorkoutOption.delete:
        return _showDeleteWorkoutDialog(context, workout);
      case _WorkoutOption.repeat:
        if (!Workouts.of(context).hasActiveWorkout) return _showStartNewWorkoutDialog(context, workout);
        await startWorkoutOverActive(context, () {
          onStartNewWorkout?.call();
          return Workouts.of(context).startWorkout(source: .repeat, template: repeatOf(workout));
        });
      case _WorkoutOption.saveAsTemplate:
        return onSaveAsTemplate?.call(workout);
      case _WorkoutOption.edit:
        return onEditWorkout?.call(workout);
      case _WorkoutOption.copyForAi:
        return copyWorkoutForAi(context, workout);
      case _WorkoutOption.messageCoach:
        // the conversation with the coach, its next message about this
        // workout (#556): one coach per domain, so one is picked from several
        final messages = Messages.of(context);
        final router = HeartRouter.of(context);
        final picked = switch (coachesToWrite(Coaching.of(context))) {
          [] => null,
          [final coach] => coach.connectionId,
          final coaches => await showMenu<String>(
            context: context,
            position: menuUnder(context),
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

  /// The menu's items. Copy for AI (#259) is one while it is on, and while it
  /// is still on offer: the item is the offer, spent the first time it is
  /// seen, and asked about only if tapped (`docs/opt-in.md`).
  static Iterable<_WorkoutOption> _options(BuildContext context) {
    final preferences = Preferences.of(context);
    final copies = preferences.isOn(.copyForAi) || preferences.shouldOffer(.copyForAi);
    if (copies) preferences.markOffered(.copyForAi);
    // a coach to write to, with Your coach on, where messages can be sealed
    final coached =
        preferences.isOn(.yourCoach) &&
        coachesToWrite(Coaching.of(context)).isNotEmpty &&
        DeviceKeys.of(context).supported;
    return _WorkoutOption.values.where(
      (option) => switch (option) {
        .copyForAi => copies,
        .messageCoach => coached,
        .edit || .saveAsTemplate || .repeat || .delete => true,
      },
    );
  }

  _WorkoutOptionBundle _item(BuildContext context, _WorkoutOption option) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);

    return switch (option) {
      .edit => (
        copy: L.of(context).edit,
        style: textTheme.titleSmall,
        icon: const Icon(Icons.edit_rounded, size: 16),
      ),
      .saveAsTemplate => (
        copy: L.of(context).saveAsTemplate,
        style: textTheme.titleSmall,
        icon: const Icon(Icons.add_rounded, size: 16),
      ),
      .repeat => (
        copy: L.of(context).repeat,
        style: textTheme.titleSmall,
        icon: const Icon(Icons.fitness_center_rounded, size: 16),
      ),
      .copyForAi => (
        copy: L.of(context).copyForAi,
        style: textTheme.titleSmall,
        icon: const Icon(Icons.auto_awesome_outlined, size: 16),
      ),
      .messageCoach => (
        copy: L.of(context).messagesCoachAboutWorkout,
        style: textTheme.titleSmall,
        icon: const Icon(Icons.add_comment_outlined, size: 16),
      ),
      .delete => (
        copy: L.of(context).delete,
        style: textTheme.titleSmall?.copyWith(color: colorScheme.error),
        icon: Icon(Icons.delete, size: 16, color: colorScheme.error),
      ),
    };
  }

  Future<void> _showDeleteWorkoutDialog(BuildContext context, Workout workout) {
    final ThemeData(:colorScheme, :textTheme) = Theme.of(context);
    final L(
      :deleteWorkoutTitle,
      :deleteWorkoutBody,
      :cancel,
      :deleteThis,
      :deleted,
    ) = L.of(
      context,
    );
    return showBrandedDialog(
      context,
      title: Text(
        deleteWorkoutTitle,
        textAlign: TextAlign.center,
      ),
      content: Text(
        deleteWorkoutBody,
        textAlign: TextAlign.center,
      ),
      icon: Icon(
        Icons.error_outline_rounded,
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
                  deleteThis,
                  style: textTheme.bodyMedium?.copyWith(color: colorScheme.onErrorContainer),
                ),
              ),
              onPressed: () async {
                final scaffold = ScaffoldMessenger.of(context);
                final workouts = Workouts.of(context);
                final anomalies = Provider.of<Anomalies?>(context, listen: false);
                Navigator.of(context, rootNavigator: true).pop();
                await workouts.deleteWorkout(workout.id);
                // its flags go with it at the next sweep, read sooner (#820)
                unawaited(anomalies?.entryChanged(workout.id));
                onDeleteWorkout?.call(workout);
                scaffold.showSnackBar(SnackBar(content: Text(deleted)));
              },
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _showStartNewWorkoutDialog(BuildContext context, Workout workout) {
    final ThemeData(:colorScheme, :textTheme) = Theme.of(context);
    final L(
      :startNewWorkoutFromTemplate,
      :cancelCurrentWorkoutBody,
      :cancel,
      :startWorkout,
    ) = L.of(
      context,
    );
    return showBrandedDialog(
      context,
      title: Text(
        startNewWorkoutFromTemplate,
        textAlign: TextAlign.center,
      ),
      icon: Icon(
        Icons.check_circle_outline_rounded,
        color: colorScheme.onPrimaryContainer,
      ),
      actions: [
        Column(
          spacing: 8,
          children: [
            PrimaryButton.wide(
              backgroundColor: colorScheme.surfaceContainerHighest,
              child: Center(
                child: Text(
                  cancel,
                  textAlign: TextAlign.center,
                ),
              ),
              onPressed: () {
                Navigator.of(context, rootNavigator: true).pop();
              },
            ),
            PrimaryButton.wide(
              child: Center(
                child: Text(
                  startWorkout,
                  textAlign: TextAlign.center,
                ),
              ),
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
}

typedef _WorkoutOptionBundle = ({String copy, TextStyle? style, Widget icon});

/// One number worth reading at a glance, in the preset's display face, with
/// a quiet label under it.
class _Stat extends StatelessWidget {
  final String value;
  final String label;

  const new({required this.value, required this.label});

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 2,
      children: [
        Text(
          value,
          style: textTheme.headlineMedium?.copyWith(fontSize: 17, color: colorScheme.tertiary),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        Text(
          label.toUpperCase(),
          style: textTheme.labelSmall,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }
}

enum _WorkoutOption {
  edit,
  saveAsTemplate,
  repeat,
  copyForAi,
  messageCoach,
  delete,
}

/// How many records [workout] set that beat an earlier value — a trophy and
/// the count on its card, as of that day. Absent where none did.
/// A quiet flag on a workout with an entry still to look at (#428), while
/// that feature is on; nothing otherwise. Not a control: the card's own tap
/// opens the workout, where the entries are marked.
class _ToReview extends StatelessWidget {
  final Workout workout;

  const new({required this.workout});

  @override
  Widget build(BuildContext context) {
    if (!Preferences.watch(context).isOn(.entryReview)) return const SizedBox.shrink();
    final anomalies = Provider.of<Anomalies?>(context);
    if (anomalies == null || !anomalies.ofWorkout(workout.id).any((each) => each.status == .pending)) {
      return const SizedBox.shrink();
    }
    final label = L.of(context).workoutHasEntriesToReview;
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        label: label,
        child: Padding(
          padding: const .symmetric(horizontal: 6),
          child: Icon(Icons.flag_outlined, size: 18, color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ),
    );
  }
}

class _RecordCount extends StatelessWidget {
  final Workout workout;

  const new({required this.workout});

  @override
  Widget build(BuildContext context) {
    final userId = Exercises.of(context).userId;
    final book = RecordBook.maybeOf(context);
    if (book == null || userId == null) return const SizedBox.shrink();
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);

    return FutureBuilder<RecordMarks>(
      future: book.marksOf(workout, userId: userId),
      builder: (context, snapshot) {
        final count = snapshot.data?.values.fold(0, (sum, kinds) => sum + kinds.length) ?? 0;
        if (count == 0) return const SizedBox.shrink();
        final label = L.of(context).workoutRecords(count);
        return Tooltip(
          message: label,
          excludeFromSemantics: true,
          child: Semantics(
            label: label,
            child: Padding(
              key: AppKeys.workoutRecords(workout.id),
              padding: const .symmetric(horizontal: 6),
              child: Row(
                mainAxisSize: .min,
                spacing: 2,
                children: [
                  Icon(Icons.emoji_events_rounded, size: 18, color: colorScheme.tertiary),
                  Text(
                    L.of(context).workoutPRs(count),
                    style: textTheme.labelLarge?.copyWith(color: colorScheme.tertiary),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The records one exercise of [workout] set, as pills: the Done page's
/// summary, as of the workout. Nothing until they are read, nor where none.
class _ExercisePills extends StatelessWidget {
  final Workout workout;
  final WorkoutExercise exercise;

  const new({required this.workout, required this.exercise});

  @override
  Widget build(BuildContext context) {
    final userId = Exercises.of(context).userId;
    final book = RecordBook.maybeOf(context);
    if (book == null || userId == null) return const SizedBox.shrink();
    return FutureBuilder<RecordMarks>(
      future: book.marksOf(workout, userId: userId),
      builder: (context, snapshot) {
        final kinds = {
          for (final set in exercise) ...?snapshot.data?[set.id],
        };
        return switch (kinds.isEmpty) {
          true => const SizedBox.shrink(),
          false => RecordPills(kinds: kinds.toList()),
        };
      },
    );
  }
}

/// An exercise's result on the card: the numbers cut short when the row is
/// narrow, the side mark after them kept whole, so a pair never loses the
/// letters that say which number is which side (#549).
class _ResultLine extends StatelessWidget {
  final ({String numbers, String? mark}) parts;

  const new({required this.parts});

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    // the result column reads in full ink and lines up digit-for-digit
    final style = textTheme.bodySmall?.copyWith(
      color: colorScheme.onSurface,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Row(
      mainAxisSize: .min,
      spacing: 4,
      children: [
        Flexible(
          child: Text(parts.numbers, maxLines: 1, softWrap: false, overflow: .ellipsis, style: style),
        ),
        if (parts.mark case final String mark) Text(mark, maxLines: 1, softWrap: false, style: style),
      ],
    );
  }
}

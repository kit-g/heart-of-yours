part of 'done.dart';

/// A program's block beside the records (#351): where the session left the
/// program, what its rules moved (#350), each with a quiet "Keep" that takes
/// that one move back, and what is next. Absent for a workout of no program,
/// and with Programs off: the page is then as it always was.
class _ProgramBlock extends StatefulWidget {
  final Workout workout;

  /// What the program's rules made of the session, resolved once the finish
  /// has written it. Asked on every build, so it hands back the one future it
  /// holds rather than starting another.
  final Future<List<GrowthMove>> Function() callback;

  /// Opens the workout to rate its sets.
  final VoidCallback onRate;

  const new({required this.workout, required this.callback, required this.onRate});

  @override
  State<_ProgramBlock> createState() => _ProgramBlockState();
}

class _ProgramBlockState extends State<_ProgramBlock> {
  /// The moves taken back with "Keep", which stay on the page, said as kept.
  final _kept = ValueNotifier<Set<GrowthMove>>(const {});

  /// Why the effort rules held what they held (#765), asked once the moves
  /// are in: the same run of the rules answers both.
  Future<List<ProgramHold>>? _held;

  @override
  void dispose() {
    _kept.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final programs = Programs.watch(context);
    final program = switch (widget.workout.programId) {
      final String id => programs.lookup(id),
      null => null,
    };
    // a coach's program is shown under Your coach alone (#593)
    if (program == null || !Preferences.watch(context).programShown(program)) return const SizedBox.shrink();

    final copy = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final quiet = textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant);
    final position = programs.position(
      program,
      now: DateTime.now(),
      firstWeekday: firstWeekdayOf(context, listen: true),
    );
    final next = switch (position.next) {
      final String id => Templates.of(context).lookup(id),
      null => null,
    };
    final week = switch (program.weeks) {
      final int weeks => copy.programWeekOf(position.week, weeks),
      null => copy.programWeek(position.week),
    };

    return Padding(
      padding: const .fromLTRB(16, 24, 16, 0),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: readableWidth),
        child: Column(
          key: AppKeys.doneProgram,
          spacing: 4,
          children: [
            Text(program.name, style: textTheme.titleMedium, textAlign: .center),
            Text(
              [
                week,
                if (position.target case final int target) copy.programThisWeek(position.thisWeek, target),
              ].join(' · '),
              style: quiet,
              textAlign: .center,
            ),
            FutureBuilder<List<GrowthMove>>(
              // asked again as Programs changes: the answer is held there, the
              // same future once there is one
              future: widget.callback(),
              builder: (context, snapshot) {
                return ValueListenableBuilder<Set<GrowthMove>>(
                  valueListenable: _kept,
                  builder: (context, kept, _) {
                    final moves = snapshot.data;
                    return Column(
                      children: [
                        for (final move in moves ?? const <GrowthMove>[])
                          _MoveRow(
                            move: move,
                            workout: widget.workout,
                            rule: program.ruleFor(move.exerciseId, slot: move.slot),
                            kept: kept.contains(move),
                            onKeep: () => _keep(programs, move),
                          ),
                        // and why a weight the reps earned held, once the
                        // moves are in: only when the ratings held it (#765)
                        if (moves != null)
                          FutureBuilder<List<ProgramHold>>(
                            future: _held ??= programs.heldBy(widget.workout.id),
                            builder: (context, held) {
                              return Column(
                                children: [
                                  for (final hold in held.data ?? const <ProgramHold>[])
                                    if (_heldRow(context, program, hold) case final Widget row) row,
                                ],
                              );
                            },
                          ),
                      ],
                    );
                  },
                );
              },
            ),
            if (next != null && !position.finished)
              Text(
                copy.doneProgramNext(
                  switch (next.name) {
                    final String name when name.isNotEmpty => name,
                    _ => copy.template,
                  },
                ),
                style: quiet,
                textAlign: .center,
              ),
          ],
        ),
      ),
    );
  }

  /// [hold] in words, with the weight it held at; null when the exercise or
  /// its base can't be named.
  Widget? _heldRow(BuildContext context, Program program, ProgramHold hold) {
    final exercise =
        widget.workout.map((each) => each.exercise).where((each) => each.id == hold.exerciseId).firstOrNull ??
        Exercises.of(context).lookup(hold.exerciseId);
    final base = Programs.of(context).currentBasesOf(program.id!)[hold.key]?.value;
    if (exercise == null || base == null) return null;
    return _HoldRow(
      hold: (
        key: hold.key,
        exercise: exercise,
        rule: program.ruleFor(hold.exerciseId, slot: hold.slot),
        base: base,
        why: hold.why,
      ),
      onRate: () {
        // the rule reads ratings: rating its sets is the yes to them
        final preferences = Preferences.of(context);
        if (!preferences.isOn(.rpe)) preferences.setFeature(.rpe, on: true, source: .growthRule);
        widget.onRate();
      },
    );
  }

  Future<void> _keep(Programs programs, GrowthMove move) async {
    _kept.value = {..._kept.value, move};
    await programs.keep(move);
  }
}

/// One move in words, and its "Keep" until it is taken.
class _MoveRow extends StatelessWidget {
  final GrowthMove move;

  /// The session it was made of, which holds the exercise as it was done.
  final Workout workout;
  final GrowthRule? rule;
  final bool kept;
  final VoidCallback onKeep;

  const new({
    required this.move,
    required this.workout,
    required this.rule,
    required this.kept,
    required this.onKeep,
  });

  @override
  Widget build(BuildContext context) {
    final copy = L.of(context);
    final exercises = Exercises.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final exercise =
        workout.map((each) => each.exercise).where((each) => each.id == move.exerciseId).firstOrNull ??
        exercises.lookup(move.exerciseId);
    if (exercise == null) return const SizedBox.shrink();

    final measure = GrowthMeasure.of(context, exercise, rule);
    String nameOf(String id) => exercises.lookup(id)?.name ?? id;

    // where a more-reps rule stops, if anywhere
    final top = switch (rule) {
      MoreReps(:final top) => top,
      _ => null,
    };
    final line = switch (move.step) {
      Grow(:final value) when move.isTest => copy.doneProgramTested(exercise.name, measure.format(value)),
      // reps added to every set (heart-api#562): how many more this time,
      // and with a top, held there
      Grow() when top != null => copy.doneProgramMoreRepsCapped(exercise.name, top),
      Grow(:final value) when rule is MoreReps => copy.doneProgramMoreReps(
        exercise.name,
        (value - (move.before ?? 0)).round(),
      ),
      Grow(:final value) => switch ((move.before, rule)) {
        (final num before, _) => copy.doneProgramMoved(exercise.name, measure.format(before), measure.format(value)),
        (null, ShareOfMax()) => copy.doneProgramTested(exercise.name, measure.format(value)),
        // where a weight, help or a length starts, from its first session
        (null, _) => copy.doneProgramStarts(exercise.name, measure.format(value)),
      },
      Cut(:final value) => copy.doneProgramCut(exercise.name, measure.format(value)),
      Missed(:final streak) => copy.doneProgramMissed(exercise.name, streak, move.cutAfter ?? streak),
      Advance(:final to) => copy.doneProgramAdvanced(exercise.name, nameOf(to)),
      ToStage(:final stage, :final base) => switch ((rule, base)) {
        (final Stages rule, final num base) => copy.doneProgramStageCut(
          exercise.name,
          rule.stage(stage).scheme,
          measure.format(base),
        ),
        (final Stages rule, null) => copy.doneProgramStage(exercise.name, rule.stage(stage).scheme),
        _ => null,
      },
      Hold() => null,
    };
    if (line == null) return const SizedBox.shrink();

    // what "Keep" keeps: the base before, or the rung; a first training max
    // had nothing before it, and taking it back is an undo
    final keeps = switch ((move.step, move.before)) {
      (Advance(), _) => exercise.name,
      // the stage it moved from: the one before, or the last when it started over
      (ToStage(:final stage), _) => switch (rule) {
        final Stages rule => rule.stage(stage == 0 ? rule.stages.length - 1 : stage - 1).scheme,
        _ => null,
      },
      // none added yet is nothing to keep: that one is an undo
      (_, 0) when rule is MoreReps => null,
      (_, final num before) => measure.format(before),
      (_, null) => null,
    };
    final undoable = move.base != null || move.action != null;

    final statement = Text(
      line,
      style: textTheme.bodyMedium?.copyWith(
        color: switch (kept) {
          true => colorScheme.outline,
          false => colorScheme.onSurface,
        },
        decoration: switch (kept) {
          true => TextDecoration.lineThrough,
          false => null,
        },
      ),
    );

    return Padding(
      padding: const .only(top: 8),
      child: switch ((undoable, kept)) {
        (false, _) => SizedBox(width: double.infinity, child: statement),
        // taken back: the change struck through, and what stays under it
        (true, true) => Column(
          crossAxisAlignment: .start,
          children: [
            statement,
            Text(
              copy.doneProgramKept(keeps ?? exercise.name),
              style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
            ),
          ],
        ),
        // the change and the way to take it back, on one line: the button
        // says what it keeps, and its label what it undoes
        (true, false) => Row(
          spacing: 8,
          children: [
            Expanded(child: statement),
            Tooltip(
              message: copy.doneProgramUndoMove(exercise.name),
              excludeFromSemantics: true,
              // read after what it keeps: "Keep 100 kg … take back this change"
              child: Semantics(
                hint: copy.doneProgramUndoMove(exercise.name),
                child: QuietButton(
                  plain: true,
                  onPressed: onKeep,
                  child: Text(
                    switch (keeps) {
                      final String keeps => copy.doneProgramKeep(keeps),
                      null => copy.undo,
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      },
    );
  }
}

/// An effort rule that held a weight on the session's ratings (#765).
typedef _Hold = ({String key, Exercise exercise, GrowthRule? rule, num base, EffortHold why});

/// The weight that holds, and why: a set rated harder than asked, or sets
/// left unrated, with the way to rate them.
class _HoldRow extends StatelessWidget {
  final _Hold hold;
  final VoidCallback onRate;

  const new({required this.hold, required this.onRate});

  @override
  Widget build(BuildContext context) {
    final copy = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final (:key, :exercise, :rule, :base, :why) = hold;
    final rpe = NumberFormat('#.#');
    final reason = switch (why) {
      HarderThanPlanned(:final number, rpe: final rated, :final asked) => copy.doneProgramHarder(
        number,
        rpe.format(rated),
        rpe.format(asked),
      ),
      // on assisted work the step takes help away (heart-api#563)
      Unrated(:final count) when exercise.category == .assistedBodyWeight => copy.doneProgramUnratedAssisted(count),
      Unrated(:final count) => copy.doneProgramUnrated(count),
    };

    return Padding(
      key: AppKeys.doneProgramHeld(key),
      padding: const .only(top: 8),
      // flush with the moves above it
      child: Column(
        crossAxisAlignment: .stretch,
        spacing: 2,
        children: [
          Text(
            copy.doneProgramHeld(exercise.name, GrowthMeasure.of(context, exercise, rule).format(base)),
            style: textTheme.bodyMedium,
          ),
          Text(reason, style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant)),
          if (why case Unrated(:final count))
            Align(
              alignment: .centerLeft,
              child: QuietButton(
                key: AppKeys.doneProgramRate(key),
                plain: true,
                onPressed: onRate,
                child: Text(copy.doneProgramRate(count)),
              ),
            ),
        ],
      ),
    );
  }
}

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:heart/core/utils/visual.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart' show Workout;
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

/// A cheer (#580), a one-tap reaction to a workout or a message: one meaning,
/// one picture, hollow to offer it and solid where one was left.
const cheerIcon = Icons.celebration_outlined;
const cheeredIcon = Icons.celebration_rounded;

/// Leaves a cheer on someone's workout, or takes it back: for the people who
/// can read the workout, a coach on a client's.
///
/// The same size cheered or not, and whatever the count: the count is a
/// badge over the glyph, so nothing beside it moves.
class CheerButton extends StatefulWidget {
  final String workoutId;

  const new({super.key, required this.workoutId});

  @override
  State<CheerButton> createState() => _CheerButtonState();
}

class _CheerButtonState extends State<CheerButton> {
  @override
  void initState() {
    super.initState();
    unawaited(WorkoutReactions.of(context).load(widget.workoutId));
  }

  Future<void> _toggle() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final failed = L.of(context).reactionFailed;
    try {
      await WorkoutReactions.of(context).toggle(widget.workoutId);
    } catch (_) {
      // put back as it was: said, since the glyph alone would look ignored
      messenger?.snack(failed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final cheer = WorkoutReactions.watch(context).on(widget.workoutId);
    final cheered = cheer?.mine != null;
    final others = cheer?.fromOthers ?? 0;
    final action = cheered ? l.reactionCheerTakeBack : l.reactionCheer;
    // the count is read with what the button does: the badge alone is not
    final said = switch (others) {
      0 => action,
      _ => '$action, ${l.reactionCheers(others)}',
    };
    return Semantics(
      label: said,
      button: true,
      selected: cheered,
      excludeSemantics: true,
      onTap: _toggle,
      child: IconButton(
        key: AppKeys.cheer(widget.workoutId),
        tooltip: action,
        isSelected: cheered,
        onPressed: _toggle,
        selectedIcon: Badge.count(count: others, isLabelVisible: others > 0, child: const Icon(cheeredIcon)),
        icon: Badge.count(count: others, isLabelVisible: others > 0, child: const Icon(cheerIcon)),
      ),
    );
  }
}

/// The cheers one of this person's own workouts got, on its card: a quiet
/// glyph that says who in its tooltip, and nothing at all for a workout
/// nobody reacted to.
///
/// A workout's reactions are read apart from the workout, one request each,
/// so a card asks only for a workout recent enough that a coach may still
/// react to it; an older one shows what a push brought.
class CheerMark extends StatefulWidget {
  final Workout workout;
  final double size;

  const new({super.key, required this.workout, this.size = 18});

  @override
  State<CheerMark> createState() => _CheerMarkState();
}

class _CheerMarkState extends State<CheerMark> {
  @override
  void initState() {
    super.initState();
    _ask();
  }

  @override
  void didUpdateWidget(CheerMark old) {
    super.didUpdateWidget(old);
    if (old.workout.id != widget.workout.id) _ask();
  }

  void _ask() {
    final Workout(:id, :start) = widget.workout;
    if (clock.now().difference(start) > _asksFor) return;
    unawaited(WorkoutReactions.of(context).load(id));
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final cheer = WorkoutReactions.watch(context).on(widget.workout.id);
    final others = cheer?.fromOthers ?? 0;
    if (cheer == null || others == 0) return const SizedBox.shrink();
    final said = switch (cheer.names) {
      [final name] when others == 1 => l.reactionCheeredBy(name),
      _ => l.reactionCheers(others),
    };
    // said once: the tooltip shows it, the label reads it
    return Semantics(
      label: said,
      child: Tooltip(
        message: said,
        excludeFromSemantics: true,
        child: Padding(
          key: AppKeys.cheered(widget.workout.id),
          padding: const .symmetric(horizontal: 4),
          child: Icon(cheeredIcon, size: widget.size, color: Theme.of(context).colorScheme.primary),
        ),
      ),
    );
  }
}

/// How far back a card asks for a workout's cheers.
const _asksFor = Duration(days: 30);

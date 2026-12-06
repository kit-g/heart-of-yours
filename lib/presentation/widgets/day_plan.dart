import 'dart:async';
import 'dart:math' as math;

import 'package:heart/core/utils/visual.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/date_picker.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/workout/workout_detail.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_state/heart_state.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

/// A workout planned for a day (#871), as a card: the day it is for, its
/// name and what is in it, and whatever [actions] the place it sits in gives
/// it. The History calendar's sheet and the Workout tab's card are both this.
class DayPlanCard extends StatelessWidget {
  final DayPlan plan;

  /// Today, on the user's clock: the card says "today" rather than the date.
  final DateTime today;

  /// The icon buttons beside the name.
  final List<Widget> actions;

  /// What sits under the exercises: the way to start it, on its day.
  final Widget? footer;

  const new({super.key, required this.plan, required this.today, this.actions = const [], this.footer});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final muted = textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant);
    final when = switch (plan.day == DateUtils.dateOnly(today)) {
      true => l.plannedToday,
      false => l.plannedOn(DateFormat.MMMMEEEEd(l.localeName).format(plan.day)),
    };
    final exercises = plan.template.where((exercise) => exercise.isNotEmpty).toList();
    return Container(
      decoration: BoxDecoration(
        border: .all(color: colorScheme.outlineVariant),
        borderRadius: const .all(.circular(12)),
      ),
      padding: const .fromLTRB(16, 12, 8, 14),
      child: Column(
        crossAxisAlignment: .stretch,
        mainAxisSize: .min,
        spacing: 6,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: .start,
                  spacing: 2,
                  children: [
                    Text(when, style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant)),
                    Text(
                      plan.template.name ?? l.defaultWorkoutName(),
                      maxLines: 2,
                      overflow: .ellipsis,
                      style: textTheme.titleMedium,
                    ),
                  ],
                ),
              ),
              ...actions,
            ],
          ),
          for (final exercise in exercises)
            Padding(
              padding: const .only(right: 8),
              child: Row(
                spacing: 8,
                children: [
                  Expanded(child: Text(exercise.exercise.name, maxLines: 1, overflow: .ellipsis)),
                  Text(l.lensSets(exercise.length), style: muted),
                ],
              ),
            ),
          if (footer case final Widget footer) Padding(padding: const .only(top: 8, right: 8), child: footer),
        ],
      ),
    );
  }
}

/// A day for [plan] to move to: any from today on, a year ahead at most.
Future<void> movePlan(BuildContext context, DayPlan plan) async {
  final plans = DayPlans.of(context);
  final today = DateUtils.dateOnly(DateTime.now());
  final day = await showAdaptiveDatePicker(
    context,
    title: L.of(context).planMove,
    initialDate: plan.day.isBefore(today) ? today : plan.day,
    firstDate: today,
    lastDate: DateTime(today.year + 1, today.month, today.day),
  );
  if (day != null) await plans.move(plan, day);
}

/// Starts [plan] as a workout, over the one going if the user agrees, and
/// takes it off its day. Completes with whether it started.
Future<bool> startDayPlan(BuildContext context, DayPlan plan) async {
  final plans = DayPlans.of(context);
  final workouts = Workouts.of(context);
  final started = await startWorkoutOverActive(
    context,
    () => startPlanned(
      context,
      workouts,
      plan.template,
      // what it was planned from is how it starts: a template's, or a blank
      source: switch (plan.templateId) {
        String _ => .template,
        null => .blank,
      },
    ),
  );
  if (started) await plans.started(plan);
  return started;
}

/// The sheet a planned day opens on History's calendar (#871): the plan's
/// card, with its edit and its ⋯ — move or remove — and, on its day, Start.
Future<void> showDayPlanSheet(
  BuildContext context,
  DayPlan plan, {
  required DateTime today,
  required VoidCallback? onEdit,
  required VoidCallback onStarted,
}) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    useSafeArea: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: dialogWidth),
    builder: (sheet) {
      final l = L.of(sheet);
      final navigator = Navigator.of(sheet);
      return SafeArea(
        child: SingleChildScrollView(
          key: AppKeys.dayPlanSheet,
          padding: const .fromLTRB(16, 20, 16, 16),
          child: DayPlanCard(
            plan: plan,
            today: today,
            actions: [
              if (onEdit case final VoidCallback onEdit)
                IconButton(
                  key: AppKeys.dayPlanEdit,
                  tooltip: l.planEdit,
                  color: Theme.of(sheet).colorScheme.primary,
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () {
                    navigator.pop();
                    onEdit();
                  },
                ),
              _PlanMenu(
                plan: plan,
                onMove: () async {
                  navigator.pop();
                  await movePlan(context, plan);
                },
                onRemove: () {
                  navigator.pop();
                  DayPlans.of(context).unplan(plan);
                },
              ),
            ],
            footer: switch (plan.day == DateUtils.dateOnly(today)) {
              true => PrimaryButton.wide(
                key: AppKeys.dayPlanStart,
                margin: .zero,
                onPressed: () async {
                  navigator.pop();
                  if (await startDayPlan(context, plan)) onStarted();
                },
                child: Text(l.startWorkout),
              ),
              false => null,
            },
          ),
        ),
      );
    },
  );
}

/// A plan's ⋯: move it, or take it away.
class _PlanMenu extends StatelessWidget {
  final DayPlan plan;
  final VoidCallback onMove;
  final VoidCallback onRemove;

  const new({required this.plan, required this.onMove, required this.onRemove});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    return IconButton(
      key: AppKeys.dayPlanMenu,
      tooltip: l.moreOptions,
      color: colorScheme.onSurfaceVariant,
      icon: const Icon(Icons.more_horiz_rounded),
      onPressed: () async {
        final picked = await showMenu<_PlanAction>(
          context: context,
          position: menuOver(context, context.findRenderObject()! as RenderBox),
          items: [
            PopupMenuItem(key: AppKeys.dayPlanMove, value: .move, child: Text(l.planMove)),
            PopupMenuItem(
              key: AppKeys.dayPlanRemove,
              value: .remove,
              child: Text(l.planRemove, style: TextStyle(color: colorScheme.error)),
            ),
          ],
        );
        switch (picked) {
          case .move:
            onMove();
          case .remove:
            onRemove();
          case null:
            break;
        }
      },
    );
  }
}

enum _PlanAction { move, remove }

/// The ring a planned day wears on History's calendar (#871): dashed, in the
/// accent's ink, so it reads as not done yet beside a trained day's fill.
class PlannedRing extends StatelessWidget {
  final Widget child;
  final double size;

  const new({super.key, required this.child, this.size = 42});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _DashedCircle(color: Theme.of(context).colorScheme.primary),
      child: SizedBox.square(
        dimension: size,
        child: Center(child: child),
      ),
    );
  }
}

class _DashedCircle extends CustomPainter {
  final Color color;

  const new({required this.color});

  static const _dashes = 16;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = .stroke
      ..strokeWidth = 1.5;
    final rect = (Offset.zero & size).deflate(1);
    const sweep = 2 * math.pi / _dashes;
    for (final start in List.generate(_dashes, (dash) => dash * sweep)) {
      canvas.drawArc(rect, start, sweep * .6, false, paint);
    }
  }

  @override
  bool shouldRepaint(_DashedCircle old) => old.color != color;
}

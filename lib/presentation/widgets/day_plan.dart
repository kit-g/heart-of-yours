import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:heart/core/utils/shown_programs.dart';
import 'package:heart/core/utils/visual.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/date_picker.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/menu.dart';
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
    final when = plan.day == DateUtils.dateOnly(today)
        ? l.plannedToday
        : l.plannedOn(DateFormat.MMMMEEEEd(l.localeName).format(plan.day));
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
///
/// A plan whose day went by cannot swap with one on the day picked — that
/// one would land on a day gone by — so the move is refused, and said so.
Future<void> movePlan(BuildContext context, DayPlan plan) async {
  final plans = DayPlans.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final l = L.of(context);
  final today = DateUtils.dateOnly(clock.now());
  final day = await showAdaptiveDatePicker(
    context,
    title: l.planMove,
    initialDate: plan.day.isBefore(today) ? today : plan.day,
    firstDate: today,
    lastDate: DateTime(today.year + 1, today.month, today.day),
  );
  if (day == null) return;
  if (!await plans.move(plan, day)) messenger.snack(l.planMoveTaken(DateFormat.MMMMd(l.localeName).format(day)));
}

/// Starts [plan] as a workout, over the one going if the user agrees, and
/// takes it off its day. Completes with whether it started.
Future<bool> startDayPlan(BuildContext context, DayPlan plan) async {
  final plans = DayPlans.of(context);
  final workouts = Workouts.of(context);
  final started = await startWorkoutOverActive(
    context,
    () => switch (plan.templateId) {
      // what it was planned from is how it starts: a program's session as
      // its program has it now, or a template's
      String _ => startPlanned(
        context,
        workouts,
        plan.template,
        source: programIdShown(context, plan.template.programId) ? .program : .template,
      ),
      // built on the day itself: a workout of its own, naming no template
      // (the draft's id was only the editor's)
      null => workouts.startWorkout(source: .blank, template: plan.template.toWorkout().copy(), applyPinnedNotes: true),
    },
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
            footer: plan.day == DateUtils.dateOnly(today)
                ? PrimaryButton.wide(
                    key: AppKeys.dayPlanStart,
                    margin: .zero,
                    onPressed: () async {
                      navigator.pop();
                      if (await startDayPlan(context, plan)) onStarted();
                    },
                    child: Text(l.startWorkout),
                  )
                : null,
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
            optionItem<_PlanAction>(
              .move,
              key: AppKeys.dayPlanMove,
              icon: Icons.event_repeat_rounded,
              title: l.planMove,
            ),
            // the house option row, in the destructive tone: [optionItem] has
            // no tone of its own to take
            PopupMenuItem(
              key: AppKeys.dayPlanRemove,
              value: .remove,
              child: ListTile(
                iconColor: colorScheme.error,
                textColor: colorScheme.error,
                leading: const Icon(Icons.delete_outline_rounded),
                title: Text(l.planRemove),
              ),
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

/// Today on the user's clock, for what turns on it (#871): moves at midnight
/// and on coming back to the app, not only on a build.
class TodayBuilder extends StatefulWidget {
  final Widget Function(BuildContext context, DateTime today) builder;

  const new({super.key, required this.builder});

  @override
  State<TodayBuilder> createState() => _TodayBuilderState();
}

class _TodayBuilderState extends State<TodayBuilder> {
  final _today = ValueNotifier(DateUtils.dateOnly(clock.now()));
  Timer? _midnight;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _turn);
    _schedule();
  }

  @override
  void dispose() {
    _midnight?.cancel();
    _lifecycle.dispose();
    _today.dispose();
    super.dispose();
  }

  void _turn() {
    _today.value = DateUtils.dateOnly(clock.now());
    _schedule();
  }

  void _schedule() {
    _midnight?.cancel();
    final now = clock.now();
    _midnight = Timer(DateTime(now.year, now.month, now.day + 1).difference(now), _turn);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<DateTime>(
      valueListenable: _today,
      builder: (context, today, _) => widget.builder(context, today),
    );
  }
}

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

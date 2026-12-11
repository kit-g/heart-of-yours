part of 'workout_detail.dart';

/// The set stopwatch (#171), shaped like the rest countdown: a count you can
/// read from the floor mid-plank, and the three things a hold needs — Cancel,
/// which writes nothing; Pause and Resume; and Done, the only way it logs.
///
/// When the set already held a time, Log 0:45 drops the count and ticks the
/// set with that time instead: ▶ starts the clock at once, and this is the
/// way back to just marking the set done.
///
/// Dismissing it keeps the clock going: the row counts on, and its ■ brings
/// this back.
Future<void> _showSetStopwatch(
  BuildContext context, {
  required String title,
  required String subtitle,
  required String setId,
  required int? target,
  required VoidCallback onDone,
  required VoidCallback onLog,
}) {
  return showAdaptiveDialog(
    barrierDismissible: true,
    context: context,
    builder: (context) {
      return Dialog(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        shape: const RoundedRectangleBorder(borderRadius: .all(.circular(12))),
        // capped like the app's other dialogs: a tablet's window is not a
        // card's width
        constraints: const BoxConstraints(maxWidth: dialogWidth),
        child: _SetStopwatch(
          title: title,
          subtitle: subtitle,
          setId: setId,
          target: target,
          onDone: onDone,
          onLog: onLog,
        ),
      );
    },
  );
}

class _SetStopwatch extends StatefulWidget {
  /// The exercise, on a line of its own.
  final String title;

  /// Which of its sets: "Set 2".
  final String subtitle;
  final String setId;
  final int? target;
  final VoidCallback onDone;

  /// Ticks the set with the time it held before the clock started.
  final VoidCallback onLog;

  const new({
    required this.title,
    required this.subtitle,
    required this.setId,
    required this.target,
    required this.onDone,
    required this.onLog,
  });

  @override
  State<_SetStopwatch> createState() => _SetStopwatchState();
}

class _SetStopwatchState extends State<_SetStopwatch> {
  late final SetStopwatch _stopwatch;

  @override
  void initState() {
    super.initState();
    _stopwatch = Workouts.of(context).stopwatch..addListener(_leaveWhenCleared);
  }

  @override
  void dispose() {
    _stopwatch.removeListener(_leaveWhenCleared);
    super.dispose();
  }

  /// The clock gone under the dialog (its set removed, the workout finished,
  /// stopped from the watch or the lock screen) takes the dialog with it:
  /// there is nothing left for it to show. A button here that pops and then
  /// clears finds the route already on its way out.
  void _leaveWhenCleared() {
    if (!mounted || _stopwatch.setId == widget.setId) return;
    final navigator = Navigator.of(context);
    switch (ModalRoute.of(context)) {
      case final route? when route.isCurrent:
        navigator.pop();
      case final route? when route.isActive:
        navigator.removeRoute(route);
      case _:
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData(:colorScheme, :textTheme) = Theme.of(context);
    final l = L.of(context);
    final stopwatch = _stopwatch;
    final _SetStopwatch(:title, :subtitle, :setId, :target, :onDone, :onLog) = widget;

    return ListenableBuilder(
      listenable: stopwatch,
      builder: (context, _) {
        if (stopwatch.setId != setId) {
          // gone under the dialog — its set removed, the workout finished
          return const SizedBox.shrink();
        }
        final paused = stopwatch.isPaused;
        return Padding(
          padding: const .fromLTRB(16, 16, 16, 16),
          child: Column(
            mainAxisSize: .min,
            spacing: 24,
            children: [
              Stack(
                alignment: .center,
                children: [
                  // out toward the corner, away from the title and the count
                  Align(
                    alignment: .centerLeft,
                    child: Transform.translate(
                      offset: const Offset(-8, 0),
                      child: IconButton(
                        tooltip: l.close,
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close_rounded, size: 18),
                      ),
                    ),
                  ),
                  // the button's whole 48pt on either side, so its ink never
                  // reaches the name
                  Padding(
                    padding: const .symmetric(horizontal: 48),
                    child: Column(
                      mainAxisSize: .min,
                      children: [
                        Text(
                          title,
                          style: textTheme.titleLarge,
                          textAlign: .center,
                          maxLines: 1,
                          overflow: .ellipsis,
                        ),
                        Text(
                          subtitle,
                          style: textTheme.bodyLarge?.copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              ValueListenableBuilder<int>(
                valueListenable: stopwatch.seconds,
                builder: (context, seconds, _) {
                  final time = seconds.toDuration();
                  final style = textTheme.displayMedium?.copyWith(
                    fontFeatures: const [.tabularFigures()],
                    fontWeight: switch (MediaQuery.boldTextOf(context)) {
                      true => .bold,
                      false => null,
                    },
                    color: switch (paused) {
                      true => colorScheme.onSurfaceVariant,
                      false => colorScheme.primary,
                    },
                  );
                  final count = Semantics(
                    liveRegion: true,
                    label: switch (paused) {
                      true => '$time, ${l.stopwatchPaused}',
                      false => time,
                    },
                    excludeSemantics: true,
                    child: Text(time, maxLines: 1, softWrap: false, style: style),
                  );
                  // Ten seconds off or on (#837). Nothing to take off a count
                  // at zero, but the control stays, disabled: it is half of a
                  // pair, there from the first second.
                  final back = _StopwatchStep(
                    key: WorkoutDetailKeys.stopwatchBack,
                    tooltip: l.stopwatchBack,
                    icon: Icons.replay_10_rounded,
                    onPressed: switch (seconds) {
                      > 0 => () => stopwatch.shift(-_stopwatchStep),
                      _ => null,
                    },
                  );
                  final forward = _StopwatchStep(
                    key: WorkoutDetailKeys.stopwatchForward,
                    tooltip: l.stopwatchForward,
                    icon: Icons.forward_10_rounded,
                    onPressed: () => stopwatch.shift(_stopwatchStep),
                  );
                  return Column(
                    spacing: 12,
                    children: [
                      LayoutBuilder(
                        builder: (context, constraints) {
                          // The count's place is as wide as the count gets at
                          // this length, every figure the widest, so a
                          // turning second never moves the steps.
                          final painter = TextPainter(
                            text: TextSpan(text: time.replaceAll(RegExp(r'\d'), '0'), style: style),
                            textDirection: Directionality.of(context),
                            textScaler: MediaQuery.textScalerOf(context),
                            maxLines: 1,
                          )..layout();
                          final slot = painter.width.ceilToDouble();
                          painter.dispose();
                          final beside = slot + 2 * (_stopwatchStepTarget + _stopwatchStepGap);
                          return switch (beside <= constraints.maxWidth) {
                            // either side of the count they move, kept to it
                            // rather than the card's edges
                            true => Row(
                              mainAxisSize: .min,
                              spacing: _stopwatchStepGap,
                              children: [
                                back,
                                SizedBox(
                                  width: slot,
                                  child: Center(child: count),
                                ),
                                forward,
                              ],
                            ),
                            // No room beside it, a large text size on a small
                            // phone or a count of hours: the count keeps its
                            // size and the steps go under it. It gives way
                            // only when the card alone cannot hold it.
                            false => Column(
                              children: [
                                FittedBox(fit: .scaleDown, child: count),
                                Row(
                                  mainAxisSize: .min,
                                  spacing: 24,
                                  children: [back, forward],
                                ),
                              ],
                            ),
                          };
                        },
                      ),
                      // only a target gives the line something to fill toward
                      if (target case final int held when held > 0)
                        SizedBox(
                          width: 200,
                          child: _StopwatchLine(seconds: seconds, target: held, paused: paused, thickness: 4),
                        ),
                      // held open, so pausing does not shift the clock; said
                      // with the count, above
                      ExcludeSemantics(
                        child: Text(
                          switch (paused) {
                            true => l.stopwatchPaused,
                            false => '',
                          },
                          style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  );
                },
              ),
              Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: _StopwatchButton(
                      backgroundColor: colorScheme.surfaceContainerHighest,
                      onPressed: () {
                        Navigator.pop(context);
                        stopwatch.clear();
                      },
                      child: Center(child: Text(l.cancel)),
                    ),
                  ),
                  Expanded(
                    child: _StopwatchButton(
                      backgroundColor: colorScheme.surfaceContainerHighest,
                      onPressed: switch (paused) {
                        true => stopwatch.resume,
                        false => stopwatch.pause,
                      },
                      child: Center(
                        child: Text(switch (paused) {
                          true => l.stopwatchResume,
                          false => l.stopwatchPause,
                        }),
                      ),
                    ),
                  ),
                  // Done logs the count, and at zero there is none to log:
                  // disabled until the first second, in the place it keeps
                  Expanded(
                    child: ValueListenableBuilder<int>(
                      valueListenable: stopwatch.seconds,
                      builder: (context, seconds, _) {
                        final counted = seconds > 0;
                        return _StopwatchButton(
                          backgroundColor: switch (counted) {
                            true => colorScheme.primary,
                            false => colorScheme.surfaceContainerHighest,
                          },
                          onPressed: switch (counted) {
                            true => () {
                              Navigator.pop(context);
                              onDone();
                            },
                            false => null,
                          },
                          child: Center(
                            child: Text(
                              l.stopwatchDone,
                              style: textTheme.bodyMedium?.copyWith(
                                color: switch (counted) {
                                  true => colorScheme.onPrimary,
                                  false => colorScheme.onSurface.withValues(alpha: .38),
                                },
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
              // the time the set held, one tap away: started by habit, or
              // not worth timing after all
              if (target case int held when held > 0)
                _StopwatchButton(
                  backgroundColor: Colors.transparent,
                  onPressed: () {
                    Navigator.pop(context);
                    stopwatch.clear();
                    onLog();
                  },
                  child: Center(
                    child: Text(
                      l.stopwatchLogHeld(held.toDuration()),
                      style: textTheme.bodyMedium?.copyWith(color: colorScheme.primary),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// What one tap on a step moves the count by (#837).
const _stopwatchStep = Duration(seconds: 10);

/// A step's tap target, and the space between it and the count.
const _stopwatchStepTarget = 48.0;
const _stopwatchStepGap = 4.0;

/// One of the two steps beside the count: a glyph that says its ten seconds,
/// in a whole tap target.
class _StopwatchStep extends StatelessWidget {
  final String tooltip;
  final IconData icon;

  /// Null while there is nothing for it to do: shown, and inert.
  final VoidCallback? onPressed;

  const new({super.key, required this.tooltip, required this.icon, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      constraints: const .new(minWidth: _stopwatchStepTarget, minHeight: _stopwatchStepTarget),
      color: Theme.of(context).colorScheme.onSurfaceVariant,
      onPressed: onPressed,
      icon: Icon(icon),
    );
  }
}

/// A stopwatch button: wide, and tall enough to hit from the floor
/// mid-plank (48pt).
class _StopwatchButton extends StatelessWidget {
  final Color backgroundColor;
  final VoidCallback? onPressed;
  final Widget child;

  const new({required this.backgroundColor, required this.onPressed, required this.child});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 48,
      child: PrimaryButton.wide(backgroundColor: backgroundColor, onPressed: onPressed, child: child),
    );
  }
}

/// How far a timed set has come: toward its [target] — the time the set
/// already held, copied or typed — then full in another tone once past it.
/// Dimmed while paused. A set with no target has no line.
class _StopwatchLine extends StatelessWidget {
  final int seconds;
  final int target;
  final bool paused;
  final double thickness;

  const new({required this.seconds, required this.target, required this.paused, this.thickness = 2});

  @override
  Widget build(BuildContext context) {
    final ColorScheme(:primary, :tertiary, :surfaceContainerHighest) = Theme.of(context).colorScheme;
    final (fraction, color) = switch (seconds >= target) {
      true => (1.0, tertiary),
      false => (seconds / target, primary),
    };

    return ExcludeSemantics(
      child: AnimatedOpacity(
        opacity: switch (paused) {
          true => .4,
          false => 1,
        },
        duration: const Duration(milliseconds: 200),
        child: ClipRRect(
          borderRadius: .all(.circular(thickness)),
          child: SizedBox(
            height: thickness,
            child: Stack(
              fit: .expand,
              children: [
                ColoredBox(color: surfaceContainerHighest),
                FractionallySizedBox(
                  alignment: .centerLeft,
                  widthFactor: fraction.clamp(0, 1),
                  child: ColoredBox(color: color),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

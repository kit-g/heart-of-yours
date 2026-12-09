import 'dart:async';
import 'dart:math' as math;

import 'package:heart/core/utils/misc.dart';
import 'package:heart/core/utils/visual.dart' show dialogWidth;
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

Future<void> showCountdownDialog(
  BuildContext context,
  int totalDuration, {
  required String exerciseId,
  VoidCallback? onCountdown,
  required void Function(DateTime) scheduleNotification,
}) {
  return showAdaptiveDialog(
    barrierDismissible: true,
    context: context,
    builder: (context) {
      return Dialog(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(12)),
        ),
        // capped like the app's other dialogs: a tablet's window is not a
        // card's width
        constraints: const BoxConstraints(maxWidth: dialogWidth),
        child: Wrap(
          children: [
            Countdown(
              total: totalDuration,
              exerciseId: exerciseId,
              onCountdown: onCountdown,
              scheduleNotification: scheduleNotification,
            ),
          ],
        ),
      );
    },
  );
}

class Countdown extends StatefulWidget {
  final int total;

  /// The exercise this rest belongs to. A countdown already running for
  /// another exercise is replaced — the most recent set wins — while one
  /// running for this same exercise is simply shown.
  final String exerciseId;
  final VoidCallback? onCountdown;
  final void Function(DateTime) scheduleNotification;

  const new({
    super.key,
    required this.total,
    required this.exerciseId,
    this.onCountdown,
    required this.scheduleNotification,
  });

  @override
  State<Countdown> createState() => _CountdownState();
}

class _CountdownState extends State<Countdown> with AfterLayoutMixin<Countdown> {
  final _total = ValueNotifier<int>(0);
  late final Alarms alarms;

  @override
  void dispose() {
    _total.dispose();
    alarms.remainsInActiveExercise?.removeListener(_tickerListener);
    alarms.removeListener(_onAlarms);

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData(:colorScheme, :textTheme) = Theme.of(context);
    final L(:skip, :addSeconds, :subtractSeconds, :restTimer, :restTimerSubtitle, :close, :restTimerRemaining) = L.of(
      context,
    );

    final alarms = Alarms.watch(context);

    // inset like the set stopwatch's dialog: the close in the corner, the
    // title centred clear of its ink, and every line 16 in from the edge
    return Padding(
      padding: const .fromLTRB(16, 16, 16, 16),
      child: Column(
        mainAxisSize: .min,
        spacing: 24,
        children: [
          Stack(
            alignment: .center,
            children: [
              Align(
                alignment: .centerLeft,
                child: Transform.translate(
                  offset: const Offset(-8, 0),
                  child: IconButton(
                    tooltip: close,
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                ),
              ),
              // the button's whole 48pt on either side, so its ink never
              // reaches the title
              Padding(
                padding: const .symmetric(horizontal: 48),
                child: Text(
                  restTimer,
                  style: textTheme.titleLarge,
                  textAlign: .center,
                  maxLines: 1,
                  overflow: .ellipsis,
                ),
              ),
            ],
          ),
          Text(
            restTimerSubtitle,
            style: textTheme.bodyLarge?.copyWith(color: colorScheme.onSurfaceVariant),
            textAlign: .center,
          ),
          ValueListenableBuilder<int>(
            valueListenable: alarms.remainsInActiveExercise ?? _total,
            builder: (_, remaining, child) {
              return Semantics(
                label: restTimerRemaining(_format(remaining)),
                liveRegion: true,
                excludeSemantics: true,
                child: child,
              );
            },
            child: Stack(
              alignment: Alignment.center,
              children: [
                ValueListenableBuilder<int>(
                  valueListenable: _total,
                  builder: (_, total, _) {
                    return AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      child: switch (alarms.remainsInActiveExercise) {
                        ValueNotifier<int> seconds => ValueListenableBuilder<int>(
                          valueListenable: seconds,
                          builder: (_, remaining, _) {
                            final progress = remaining / total;
                            return CustomPaint(
                              size: const Size(200, 200),
                              painter: CircularTimerPainter(
                                progress: progress,
                                strokeColor: colorScheme.primary,
                                backgroundColor: colorScheme.inversePrimary.withValues(alpha: .3),
                              ),
                            );
                          },
                        ),
                        null => CustomPaint(
                          size: const Size(200, 200),
                          painter: CircularTimerPainter(
                            progress: 0,
                            strokeColor: colorScheme.primary,
                            backgroundColor: colorScheme.inversePrimary.withValues(alpha: .3),
                          ),
                        ),
                      },
                    );
                  },
                ),
                Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      child: switch (alarms.remainsInActiveExercise) {
                        ValueNotifier<int> seconds => ValueListenableBuilder<int>(
                          valueListenable: seconds,
                          builder: (_, remaining, _) {
                            return Text(
                              _format(remaining),
                              style: textTheme.headlineMedium,
                            );
                          },
                        ),
                        null => Text(
                          _format(0),
                          style: textTheme.headlineMedium,
                        ),
                      },
                    ),
                    ValueListenableBuilder<int>(
                      valueListenable: _total,
                      builder: (_, total, _) {
                        return Text(
                          _format(total),
                          style: textTheme.bodyLarge?.copyWith(color: colorScheme.secondary),
                        );
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            spacing: 8,
            children: [
              Expanded(
                child: PrimaryButton.wide(
                  backgroundColor: colorScheme.surfaceContainerHighest,
                  onPressed: () {
                    alarms.adjustActiveExerciseTime(-10, rescheduleNotification: widget.scheduleNotification);
                    _total.value = math.max(_total.value - 10, 0);
                  },
                  child: Center(
                    child: Text(subtractSeconds),
                  ),
                ),
              ),
              Expanded(
                child: PrimaryButton.wide(
                  backgroundColor: colorScheme.surfaceContainerHighest,
                  onPressed: () {
                    alarms.adjustActiveExerciseTime(10, rescheduleNotification: widget.scheduleNotification);
                    _total.value += 10;
                  },
                  child: Center(
                    child: Text(addSeconds),
                  ),
                ),
              ),
              Expanded(
                child: PrimaryButton.wide(
                  backgroundColor: colorScheme.primary,
                  onPressed: () {
                    Navigator.of(context).pop();
                    alarms.stopActiveExerciseTimer();
                  },
                  child: Center(
                    child: Text(
                      skip,
                      style: textTheme.bodyMedium?.copyWith(color: colorScheme.onPrimary),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  void afterFirstLayout(BuildContext context) {
    alarms = Alarms.of(context);

    final resumes = alarms.remainsInActiveExercise != null && alarms.activeExerciseId == widget.exerciseId;
    switch (resumes) {
      case true:
        // already counting for this exercise (it may have been adjusted, so
        // its total is the truth) — just show it
        _total.value = alarms.activeExerciseTotal?.toInt() ?? widget.total;
      case false:
        // no countdown, or one owned by another exercise: the most recent
        // set wins and the start replaces both the timer and its notification
        _total.value = widget.total;
        alarms.startActiveExerciseTimer(
          widget.total,
          exerciseId: widget.exerciseId,
          onComplete: widget.onCountdown,
          scheduleNotification: widget.scheduleNotification,
        );
    }
    alarms.remainsInActiveExercise?.addListener(_tickerListener);
    alarms.addListener(_onAlarms);
  }

  /// The rest this shows was skipped or replaced from elsewhere — the
  /// notification, the lock screen, the watch — so there is nothing left to
  /// count: the dialog goes rather than sit at 00:00.
  void _onAlarms() {
    if (!mounted) return;
    if (alarms.remainsInActiveExercise != null && alarms.activeExerciseId == widget.exerciseId) return;
    // already on its way out, after its own Skip or close
    if (ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.of(context).pop();
  }

  void _tickerListener() {
    if (!context.mounted) return;
    if (Alarms.of(context).remainsInActiveExercise?.value case int seconds when seconds == 0) {
      Navigator.of(context).pop();
    }
  }

  String _format(int duration) {
    return '${_pad(duration ~/ 60)}:${_pad(duration % 60)}';
  }

  static String _pad(int t) {
    return t.toString().padLeft(2, '0');
  }
}

class CircularTimerPainter extends CustomPainter {
  final double progress;
  final Color strokeColor;
  final Color backgroundColor;
  final double strokeWidth;

  const new({
    required this.progress,
    required this.strokeColor,
    required this.backgroundColor,
    this.strokeWidth = 10,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final basePaint = Paint()
      ..color = backgroundColor
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke;

    final progressPaint = Paint()
      ..color = strokeColor
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    final sweepAngle = 2 * math.pi * progress;
    canvas
      ..drawCircle(size.center(Offset.zero), size.width / 2, basePaint)
      ..drawArc(
        Rect.fromCircle(center: size.center(Offset.zero), radius: size.width / 2),
        math.pi / -2,
        sweepAngle,
        false,
        progressPaint,
      );
  }

  @override
  bool shouldRepaint(CircularTimerPainter oldDelegate) {
    return oldDelegate.progress != progress;
  }
}

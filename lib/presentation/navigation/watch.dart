import 'dart:async';

import 'package:heart/core/env/watch.dart';
import 'package:heart/core/theme/state.dart';
import 'package:heart/core/utils/visual.dart';
import 'package:heart/core/utils/weeks.dart';
import 'package:heart/core/utils/ongoing_workout.dart';
import 'package:heart/presentation/navigation/commands.dart';
import 'package:heart/presentation/navigation/ongoing_workout.dart';
import 'package:heart/presentation/widgets/workout/rest.dart' show restAfter;
import 'package:heart/presentation/widgets/workout/workout_detail.dart' show SetTypeCopy;
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart' hide Health;
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

/// Keeps the watch app showing the active workout (#182), and applies what the
/// user does on it (#183).
///
/// Opt-in, and the ask is the watch itself (`docs/opt-in.md`): opening Heart on
/// the watch for the first time is the yes. Until then [Feature.watchApp] is
/// unasked and nothing is sent — a watch app that Automatic App Install
/// put there on its own hears nothing from the phone. Switched off, the watch
/// is told once, so it can say so instead of showing a stale workout.
///
/// The phone is the only writer. A tick on the watch is a request that lands
/// here and goes through the same `Workouts` calls a tick on the phone does;
/// the watch learns the outcome from the state sent back, never by guessing.
///
/// Like the lock screen it speaks only when what the watch shows *changes*;
/// the rest countdown ticks on the watch.
class WatchPresenter extends StatefulWidget {
  final Widget child;

  /// Null turns this into a pass-through (web, tests).
  final WatchLink? link;

  const new({super.key, required this.child, required this.link});

  @override
  State<WatchPresenter> createState() => _WatchPresenterState();
}

class _WatchPresenterState extends State<WatchPresenter> {
  Workouts? _workouts;
  Alarms? _alarms;
  StreamSubscription<WatchEvent>? _events;
  StreamSubscription<WatchCommand>? _commands;

  /// What the watch was last sent, as far as this process knows.
  WatchState? _sent;

  /// Commands that arrived before the active workout was loaded — a cold start
  /// woken by the watch — applied once it is.
  final _waiting = <WatchCommand>[];

  /// What the watch logged while the phone was out of reach (#206) arrives as
  /// a batch once it is back, maybe while nobody is looking at the watch. It is
  /// told apart by age — every command says when it happened — and the user is
  /// told it is coming, then what came.
  static const _late = Duration(seconds: 10);

  /// How long a batch is quiet before it counts as all in.
  static const _quiet = Duration(milliseconds: 1500);

  /// How long "catching up" waits for a batch the system said was coming.
  static const _patience = Duration(seconds: 30);

  /// Sets the batch so far ticked.
  int _arrived = 0;
  Timer? _settle;
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _catchingUp;

  /// "Last time in this template" (#172) for the active workout, read as the
  /// phone's [PreviousScope] reads it, and for which workout and template.
  PreviousExercises? _inTemplate;
  (String, String)? _inTemplateOf;

  @override
  void initState() {
    super.initState();
    if (widget.link case WatchLink link) {
      _events = link.events.listen(_onEvent);
      _commands = link.commands.listen(_onCommand);
      // opened while the phone app wasn't running: the yes still counts
      link.takeOpened().then((opened) {
        if (opened) _onEvent(.opened);
      });
      link.takeCommands().then((commands) => commands.forEach(_onCommand));
      link.contentPending().then((pending) {
        if (pending) _catchUp();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final workouts = Workouts.of(context);
    if (!identical(workouts, _workouts)) {
      _workouts?.removeListener(_sync);
      _workouts = workouts..addListener(_sync);
    }
    final alarms = Alarms.of(context);
    if (!identical(alarms, _alarms)) {
      _alarms?.removeListener(_sync);
      _alarms = alarms..addListener(_sync);
    }
    // registered here so a language, theme or unit change re-sends the copy
    L.of(context);
    AppTheme.watch(context);
    Preferences.watch(context);
    // an exercise's unit, switched mid-workout, rewords its rows
    Exercises.watch(context);
    // a rest timer set mid-workout is the rest the watch starts on its own
    Timers.watch(context);
    _sync();
  }

  @override
  void dispose() {
    _events?.cancel();
    _commands?.cancel();
    _workouts?.removeListener(_sync);
    _alarms?.removeListener(_sync);
    _settle?.cancel();
    _inTemplate
      ?..removeListener(_sync)
      ..dispose();
    super.dispose();
  }

  void _onEvent(WatchEvent event) {
    if (!mounted) return;
    switch (event) {
      case .opened:
        // the yes, if nothing was answered before; a no from Settings stands
        final preferences = Preferences.of(context);
        if (preferences.featureAnswer(.watchApp) == .unasked) {
          preferences.setFeature(.watchApp, on: true);
          Analytics.of(context).watchAppSwitched(on: true, fromWatch: true);
        }
        // heard live, so the note the native side keeps for a later launch is spent
        widget.link?.takeOpened();
        _resend();
      case .changed:
        break;
      case .catchingUp:
        _catchUp();
    }
  }

  /// The preferences read, the active workout known, and the rest a killed
  /// process left running picked up (#141): a command judged before any of
  /// these — the feature not yet read, no rest yet — would be dropped wrongly.
  bool get _ready {
    return Preferences.of(context).isInitialized &&
        (_workouts?.hasResolvedActiveWorkout ?? false) &&
        (_alarms?.hasRestored ?? true);
  }

  void _onCommand(WatchCommand command) {
    if (!mounted) return;
    if (!_ready) {
      _waiting.add(command);
      return;
    }
    if (!Preferences.of(context).isOn(.watchApp)) return;

    final outcome = applyWorkoutCommand(context, command);
    // a tick, landed or not, may be the first of a late batch (#206)
    if (command is WatchComplete) _landed(command, ticked: outcome == .ticked);
    switch (outcome) {
      // the finish's own flow answers: the summary, and "no workout" next
      case .finished:
        _landed(command);
      // whatever happened, the watch is waiting to hear it — even "nothing"
      case .applied || .ticked || .stale:
        _resend();
    }
  }

  /// The system has watch content for the phone it has not delivered yet:
  /// say so until it lands, or until it plainly is not coming.
  void _catchUp() {
    if (_catchingUp != null || !mounted || !Preferences.of(context).isOn(.watchApp)) return;
    _catchingUp = ScaffoldMessenger.of(context).snack(L.of(context).watchCatchingUp, duration: _patience);
    _settle ??= Timer(_patience, _caughtUp);
  }

  /// A command landed; if it is a late one, the batch is not over yet.
  void _landed(WatchCommand command, {bool ticked = false}) {
    if (command.at case DateTime at when DateTime.now().difference(at) >= _late) {
      // the first of a batch nobody announced: say so while the rest lands
      _catchUp();
      if (ticked) _arrived++;
      _settle?.cancel();
      _settle = Timer(_quiet, _caughtUp);
    }
  }

  /// The batch is in: what came, in place of "catching up".
  void _caughtUp() {
    _settle = null;
    if (!mounted) return;
    _catchingUp?.close();
    _catchingUp = null;
    if (_arrived > 0) snack(context, L.of(context).watchSetsArrived(_arrived));
    _arrived = 0;
  }

  /// The unit [exercise] is shown in: its own override, or the app's.
  MeasurementUnit _unit(WorkoutExercise exercise) => unitOf(context, exercise);

  /// Whether [exercise]'s sets take a weight, and whether they take a count.
  (bool weighted, bool counted) _measures(WorkoutExercise exercise) => measuresOf(exercise);

  String _unitLabel(WorkoutExercise exercise, L l) {
    return switch (_unit(exercise)) {
      .imperial => l.lbs,
      .metric => l.kg,
    };
  }

  /// One Digital Crown detent of weight: the smallest plate step in the unit.
  double _step(WorkoutExercise exercise) {
    return switch (_unit(exercise)) {
      .imperial => 5,
      .metric => 2.5,
    };
  }

  /// [set]'s weight as the watch shows it: in [exercise]'s unit, null when
  /// the set takes none. Not filled in, it is the plan's — the least its
  /// target asks for, as a tick on the phone's ghost row would take (#479) —
  /// or 0 with no plan.
  double? _shownWeight(WorkoutExercise exercise, ExerciseSet set) {
    return switch ((_measures(exercise).$1, set.weight ?? set.target?[.weight]?.min.toDouble())) {
      (true, double weight) => Preferences.of(context).weightValue(weight, unit: _unit(exercise)),
      (true, null) => 0,
      (false, _) => null,
    };
  }

  /// [set]'s count as the watch shows it: not filled in, the least its target
  /// asks for (#479) — 5 of "5+", 6 of "6–10" — or 0 with no plan.
  int? _shownReps(WorkoutExercise exercise, ExerciseSet set) {
    return switch (_measures(exercise).$2) {
      true => set.reps ?? set.target?[.reps]?.min.toInt() ?? 0,
      false => null,
    };
  }

  /// Whether a tick sent from the watch would land on [set] (#839): with the
  /// weight and the count the watch sends along, and what its target fills
  /// in as a tick on the phone's row does (#173), the set holds all its
  /// category asks for. What can be left is a time or a distance nobody
  /// planned, the phone's to enter.
  bool _tickable(WorkoutExercise exercise, ExerciseSet set) {
    if (set.isCompleted) return true;
    final (weighted, counted) = _measures(exercise);
    final target = set.target;
    // the same set with those filled in: asked what it lacks, not copied about
    final probe = set.copy(sameId: true)
      ..setMeasurements(
        weight: weighted ? 0 : null,
        reps: counted ? 0 : null,
        duration: set.duration ?? target?[.duration]?.min.toInt(),
        distance: set.distance ?? target?[.distance]?.min.toDouble(),
      );
    return probe.canBeCompleted;
  }

  /// The whole workout, for the watch's second page: every set, done or not.
  List<WatchExercise> _exercises(L l) {
    final workout = Workouts.of(context).activeWorkout;
    if (workout == null) return const [];
    return [
      for (final exercise in workout)
        (
          id: exercise.id,
          name: exercise.exercise.name,
          unit: switch (_measures(exercise).$1) {
            true => _unitLabel(exercise, l),
            false => null,
          },
          step: _step(exercise),
          weighted: _measures(exercise).$1,
          counted: _measures(exercise).$2,
          timed: Preferences.of(context).isOn(.setStopwatch) && timedOf(exercise),
          // none mid-round in a superset (#159): the watch rests as the phone does
          rest: restAfter(context, exercise),
          sets: [
            for (final (index, set) in exercise.indexed)
              (
                id: set.id,
                weight: _shownWeight(exercise, set),
                reps: _shownReps(exercise, set),
                // time and distance: the watch has no values to word them from
                measured: switch (_measures(exercise)) {
                  (false, false) => setValuesLine(context, set) ?? '',
                  // a carry or a hold: the watch words the load, this the rest
                  (true, false) => setMeasureLine(context, set) ?? '',
                  _ => null,
                },
                done: set.isCompleted,
                tickable: _tickable(exercise, set),
                mark: _mark(exercise, index, l),
                type: _type(exercise, index, l),
                position: _position(exercise, index, l),
                last: _lastSession(exercise, index, l),
                before: _setBefore(exercise, index, l),
                next: nextSetLine(context, set, index + 1),
              ),
          ],
        ),
    ];
  }

  /// Sends the current state even if it is what was sent last: the watch asked,
  /// or is waiting on a command, and has nothing to show for it otherwise.
  void _resend() {
    _sent = null;
    _sync();
  }

  void _sync() {
    final link = widget.link;
    if (link == null || !mounted) return;

    if (_waiting.isNotEmpty && _ready) {
      final waiting = [..._waiting];
      _waiting.clear();
      // off the build this may have been called from (a dependency changed):
      // applying a command repaints the app
      scheduleMicrotask(() => waiting.forEach(_onCommand));
      return;
    }

    final state = _state();
    if (state == null || state == _sent) return;
    _sent = state;
    link.send(state);
  }

  WatchState? _state() {
    final l = L.of(context);
    // a Wear OS watch's readings (#461): the user's answer, which an Apple
    // Watch never needs — it saves its own workout
    final keepsReadings = switch (Theme.of(context).platform) {
      .android => Preferences.of(context).watchReadings,
      _ => null,
    };
    return switch (Preferences.of(context).featureAnswer(.watchApp)) {
      // never opened on the watch: nothing is said to it at all
      .unasked || .pending => null,
      .off => WatchMessage.off(_phone(l).off, keepsReadings: keepsReadings),
      .on => switch ((ongoingWorkoutOf(context), _workouts?.hasResolvedActiveWorkout ?? false)) {
        (var workout?, _) => WatchWorkout(
          workout,
          set: _upNext(l),
          exercises: _exercises(l),
          controls: _controls(l),
          activity: switch (_workouts?.activeWorkout) {
            Workout active => activityOf(active).name,
            null => null,
          },
          // off, or at the pause limit, the watch shows no Pause; Resume while
          // paused, whatever the limit
          pausable:
              Preferences.of(context).isOn(.pauseWorkout) &&
              ((_workouts?.isPaused ?? false) || (_workouts?.canPause ?? false)),
          pauses: [
            for (final pause in _workouts?.activeWorkout?.pauses ?? const <WorkoutPause>[])
              (start: pause.start, end: pause.end),
          ],
          keepsReadings: keepsReadings,
        ),
        // "no workout" only once that is known, not while it is still loading
        (null, true) => WatchMessage.idle(_phone(l).idle, keepsReadings: keepsReadings),
        (null, false) => null,
      },
    };
  }

  /// The set the watch acts on: the one "next" names, in the unit its
  /// exercise is shown in.
  WatchSet? _upNext(L l) {
    final workouts = Workouts.of(context);
    final workout = workouts.activeWorkout;
    if (workout == null) return null;
    if (upNextIn(workout, after: workouts.latestMarkedSet) case (
      :WorkoutExercise exercise,
      set: ExerciseSet set,
      :int number,
    )) {
      final (weighted, _) = _measures(exercise);
      final unitLabel = _unitLabel(exercise, l);
      return (
        exerciseId: exercise.id,
        setId: set.id,
        weight: _shownWeight(exercise, set),
        reps: _shownReps(exercise, set),
        unit: switch (weighted) {
          true => unitLabel,
          false => null,
        },
        step: _step(exercise),
        last: _lastSession(exercise, number - 1, l),
        before: _setBefore(exercise, number - 1, l),
        position: _position(exercise, number - 1, l),
      );
    }
    return null;
  }

  /// The set at [index] in [exercise] as the phone's set column marks it
  /// (#236): a plain set by its number among the plain ones, any other by its
  /// letter — W, 1, 2, F.
  String _mark(WorkoutExercise exercise, int index, L l) {
    return switch (exercise.elementAt(index).setType) {
      .normal => '${_plainBefore(exercise, index) + 1}',
      SetType type => type.letter(l),
    };
  }

  /// What kind of set it is, spelled out for VoiceOver; null for a plain one.
  String? _type(WorkoutExercise exercise, int index, L l) {
    return switch (exercise.elementAt(index).setType) {
      .normal => null,
      SetType type => type.copy(l),
    };
  }

  /// "Set 2 of 3", counting plain sets as the phone numbers them, or the
  /// type's name for a warm-up, drop or failure set.
  String _position(WorkoutExercise exercise, int index, L l) {
    return switch (exercise.elementAt(index).setType) {
      .normal => l.watchSetPosition(
        _plainBefore(exercise, index) + 1,
        exercise.where((each) => each.setType == .normal).length,
      ),
      SetType type => type.copy(l),
    };
  }

  int _plainBefore(WorkoutExercise exercise, int index) {
    return exercise.take(index).where((each) => each.setType == .normal).length;
  }

  /// The same set in the last session, as the phone's "Previous" column holds
  /// it, labelled by when that was (#586): the weekday within the user's week,
  /// the date before it — "Thu: 60 kg × 14", which "Last time: …" left open
  /// to reading as the set just done. Null when there was no last time.
  WatchEarlier? _lastSession(WorkoutExercise exercise, int index, L l) {
    final value = _previous().matching(exercise, index);
    if (value case {'workout_start': String start}) {
      if (DateTime.tryParse(start) case DateTime done) {
        return _earlier(exercise, value, label: _when(done, l), l: l);
      }
    }
    return null;
  }

  /// "Thu" for a session this week, as the user's week runs; "Nov 6" for one
  /// before it.
  String _when(DateTime start, L l) {
    final week = weekOf(DateTime.now(), firstWeekday: firstWeekdayOf(context));
    return switch (start.toLocal().isBefore(week)) {
      true => l.shortDate(start),
      false => l.shortWeekday(start),
    };
  }

  /// The last set done before the one at [index] in this workout, for doing
  /// it again (#586) — "Set 1: 60 kg × 14". None for a warm-up, which ramps
  /// rather than repeats, nor from one; none when it holds what last session
  /// did, which the watch already offers.
  WatchEarlier? _setBefore(WorkoutExercise exercise, int index, L l) {
    if (exercise.elementAt(index).setType == .warmup) return null;
    final done = exercise.indexed
        .take(index)
        .where((each) => each.$2.isCompleted && each.$2.setType != .warmup)
        .lastOrNull;
    if (done case (final at, final set)) {
      final label = switch (set.setType) {
        .normal => l.watchSetNumber(_plainBefore(exercise, at) + 1),
        SetType type => type.copy(l),
      };
      final before = _earlier(exercise, {'weight': ?set.weight, 'reps': ?set.reps}, label: label, l: l);
      final last = _lastSession(exercise, index, l);
      return switch (last) {
        (:final weight, :final reps, line: _) when (before?.weight, before?.reps) == (weight, reps) => null,
        _ => before,
      };
    }
    return null;
  }

  /// [value] — a set's values as the model keeps them, weight in kilograms —
  /// as the watch offers it: a line headed by [label], and the values in the
  /// unit [exercise] is shown in. Null for anything but weights and reps.
  WatchEarlier? _earlier(WorkoutExercise exercise, Map<String, dynamic> value, {required String label, required L l}) {
    final prefs = Preferences.of(context);
    final (weighted, counted) = _measures(exercise);
    final unit = _unitLabel(exercise, l);
    final result = switch ((weighted, value)) {
      (true, {'reps': int reps, 'weight': num weight}) =>
        '${prefs.weight(weight, unit: _unit(exercise))} $unit × $reps',
      // bodyweight with nothing added keeps a null weight (#488)
      (true, {'reps': int reps}) when exercise.exercise.category == .weightedBodyWeight => '$reps ${l.reps}',
      (false, {'reps': int reps}) => '$reps ${l.reps}',
      _ => null,
    };
    if (result == null) return null;
    return (
      line: l.watchLabelled(label, result),
      weight: switch ((weighted, value)) {
        (true, {'weight': num weight}) => prefs.weightValue(weight, unit: _unit(exercise)),
        _ => null,
      },
      reps: switch ((counted, value)) {
        (true, {'reps': int reps}) => reps,
        _ => null,
      },
    );
  }

  /// What the phone's Previous column reads for the active workout: the last
  /// run of its template while "Last time in this template" is on (#172),
  /// last time anywhere otherwise.
  PreviousExercises _previous() {
    final workout = Workouts.of(context).activeWorkout;
    final of = switch ((Preferences.of(context).isOn(.previousInTemplate), workout?.id, workout?.templateId)) {
      (true, String workout, String template) => (workout, template),
      _ => null,
    };
    if (of != _inTemplateOf) {
      _inTemplate
        ?..removeListener(_sync)
        ..dispose();
      _inTemplateOf = of;
      // read once per workout: the watch hears again when it lands
      _inTemplate = switch (of) {
        (_, String template) =>
          PreviousExercises.of(context).inTemplate(template)
            ..addListener(_sync)
            ..init(),
        null => null,
      };
    }
    return _inTemplate ?? PreviousExercises.of(context);
  }

  /// The watch's lines that name the phone: an iPhone beside an Apple Watch,
  /// a phone beside a Wear OS watch.
  ({String idle, String off, String unreachable, String sending, String finishedAway, String enterOnPhone}) _phone(
    L l,
  ) {
    return switch (Theme.of(context).platform) {
      .android => (
        idle: l.watchAppIdleAndroid,
        off: l.watchAppOffAndroid,
        unreachable: l.watchPhoneUnreachableAndroid,
        sending: l.watchSendingAndroid,
        finishedAway: l.watchFinishedAwayAndroid,
        enterOnPhone: l.watchEnterOnPhoneAndroid,
      ),
      _ => (
        idle: l.watchAppIdle,
        off: l.watchAppOff,
        unreachable: l.watchPhoneUnreachable,
        sending: l.watchSending,
        finishedAway: l.watchFinishedAway,
        enterOnPhone: l.watchEnterOnPhone,
      ),
    };
  }

  WatchControls _controls(L l) {
    final phone = _phone(l);
    return (
      done: l.watchSetDone,
      start: l.watchStopwatchStart,
      cancel: l.cancel,
      skip: l.skip,
      add: l.addSeconds,
      subtract: l.subtractSeconds,
      reps: l.reps,
      unreachable: phone.unreachable,
      heartRate: l.watchHeartRate,
      bpm: l.healthBpm,
      energy: l.healthActiveEnergy,
      kcal: l.healthKilocalories,
      finish: l.finish,
      finishTitle: l.finishWorkoutWarningTitle,
      finishConfirm: l.readyToFinish,
      finishCancel: l.notReadyToFinish,
      save: l.watchSave,
      notDone: l.watchSetNotDone,
      restLabel: l.ongoingWorkoutRest,
      restOver: l.restComplete,
      allDone: l.ongoingWorkoutAllDone,
      idle: phone.idle,
      sending: phone.sending,
      finishedAway: phone.finishedAway,
      pause: l.watchPause,
      resume: l.watchResume,
      paused: l.workoutPaused,
      enterOnPhone: phone.enterOnPhone,
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

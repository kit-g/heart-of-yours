import 'dart:async';

import 'package:flutter/services.dart';
import 'package:heart/core/env/ongoing_workout.dart';
import 'package:logging/logging.dart';

final _logger = Logger('Watch');

/// What the watch app shows (#182). The phone is the only writer: the watch
/// holds nothing but the last of these it was sent, so every state is complete
/// on its own — never a delta against one the watch may not have.
///
/// Every string is finished copy. The watch app has no localisations of its
/// own; whatever it says, the phone said first.
sealed class WatchState {
  /// The user's say over a Wear OS watch's readings (#461): whether its heart
  /// rate and energy go into Health Connect beside the workout. Null until
  /// asked — the watch holds a finished session's readings meanwhile — true to
  /// hand them over, false to drop them on the watch. Sent on every state, idle
  /// included: the first workout the watch measures ends before anyone asked.
  /// Always null to an Apple Watch, which saves its own workout.
  final bool? keepsReadings;

  const new({this.keepsReadings});

  Map<String, Object?> toMap();
}

/// The set up next, as the watch edits and ticks it (#183).
///
/// Values are in the unit the phone shows this exercise in, and the phone
/// converts back what the watch returns: the watch does no unit arithmetic,
/// and never learns that weights are stored in kilograms.
typedef WatchSet = ({
  /// The workout exercise and set a command about it must name.
  String exerciseId,
  String setId,

  /// Null when the set takes no weight (reps only), and [reps] null when it
  /// takes neither — a cardio or timed set, ticked as prescribed.
  double? weight,
  int? reps,

  /// The weight's unit, as copy ("kg"), and one Digital Crown detent of it.
  String? unit,
  double step,

  /// The same set last session; null when there was none.
  WatchEarlier? last,

  /// The set before it in this workout, done (#586); null when there is none,
  /// or when it holds what [last] does.
  WatchEarlier? before,

  /// Where it sits in its exercise, as copy: "Set 2 of 3".
  String position,
});

/// One exercise of the workout as the watch lists it (#183), for going back to
/// a set already done: its sets, their values in the unit it is shown in, and
/// what the set measures — so the editor knows which values it may offer.
typedef WatchExercise = ({
  String id,
  String name,
  String? unit,
  double step,

  /// Whether its sets take a weight, and whether they take a count.
  bool weighted,
  bool counted,

  /// Whether the watch offers its sets a stopwatch (#484): an exercise that
  /// logs a time, while the set stopwatch (#171) is on.
  bool timed,

  /// Its rest timer in seconds, null when it has none — so a watch with the
  /// phone out of reach (#206) can start the rest a tick starts.
  int? rest,
  List<WatchSetRow> sets,
});

/// One set in [WatchExercise.sets]: its identity, its values, whether it is
/// ticked, and how the set column marks it.
///
/// With the copy the watch shows once it is the set up next — so a watch with
/// the phone out of reach (#206) can move on to it without asking: where it
/// sits ([WatchSet.position]), last time ([WatchSet.last]), and the lock
/// screen's "Next:" line for the complication.
typedef WatchSetRow = ({
  String id,

  /// What the set column shows for it, as the phone's does: its number among
  /// the plain sets, or a warm-up, drop or failure set's letter (#236); and
  /// that type spelled out, null for a plain set.
  String mark,
  String? type,
  double? weight,
  int? reps,

  /// What the set holds that the watch has no values for, worded as the
  /// phone words it (#825): a set of time or distance whole, "2.5 km · 12:00",
  /// and a load carried or held its distance or time, "30 m", which the watch
  /// reads after the load it words itself (#838). Empty with nothing in it
  /// yet, and null for a set that is all [weight] and [reps].
  String? measured,
  bool done,

  /// Whether a tick from the watch would land (#839): the phone ticks no set
  /// that lacks a value, and the watch can fill in only [weight] and [reps].
  /// False for a run with no time or distance yet, which is the phone's to
  /// fill in — or, where the exercise is timed, the stopwatch's.
  bool tickable,
  String position,

  /// As [WatchSet.last] and [WatchSet.before].
  WatchEarlier? last,
  WatchEarlier? before,
  String next,
});

/// Values a set held earlier, which the watch's editor offers in one tap
/// (#586): a finished line, "Thu: 60 kg × 14", and the values themselves in
/// the unit the set is shown in — null where that set had none.
typedef WatchEarlier = ({String line, double? weight, int? reps});

/// [earlier] as the watch reads it: its [line] under that key, its values
/// under [values]Weight and [values]Reps.
Map<String, Object?> _earlier(WatchEarlier? earlier, {required String line, required String values}) {
  return switch (earlier) {
    null => const {},
    (line: final text, :final weight, :final reps) => {
      line: text,
      '${values}Weight': ?weight,
      '${values}Reps': ?reps,
    },
  };
}

/// The watch's controls, as copy — labels and what it says when it cannot act.
typedef WatchControls = ({
  String done,
  String start,
  String cancel,
  String skip,
  String add,
  String subtract,
  String reps,
  String unreachable,

  /// Labels for what the watch's own workout session measures (#184). Only
  /// the words cross over: the readings never leave the watch.
  String heartRate,
  String bpm,
  String energy,
  String kcal,

  /// Finishing from the wrist, and its one confirmation — the phone's own
  /// words for the same question.
  String finish,
  String finishTitle,
  String finishConfirm,
  String finishCancel,

  /// Going back to a set (#183): saving new values for a ticked one, and
  /// taking the tick away.
  String save,
  String notDone,

  /// What the watch says for itself while the phone is out of reach (#206):
  /// the rest it starts, the "Next:" line once every set is ticked, and the
  /// idle line after it finishes the workout.
  String restLabel,
  String restOver,
  String allDone,
  String idle,

  /// The phone is back, and what the watch logged without it is on its way;
  /// and what the watch says after a workout it finished on its own.
  String sending,
  String finishedAway,

  /// Stopping and starting the workout's clock (#134), and the word for a
  /// stopped one.
  String pause,
  String resume,
  String paused,

  /// Under a set the watch cannot tick ([WatchSetRow.tickable], #839): where
  /// its time or distance is entered.
  String enterOnPhone,
});

/// A pause the workout has closed (#134), for the watch's workout session to
/// record when it joins a workout already under way.
typedef WatchPause = ({DateTime start, DateTime end});

/// A workout is running: the same summary the lock screen shows, plus the set
/// up next and the copy for the controls that act on it.
final class WatchWorkout extends WatchState {
  final OngoingWorkout workout;
  final WatchSet? set;
  final WatchControls? controls;

  /// What the session is, as `WorkoutActivity` names it — what the watch's
  /// workout session measures it as, and labels it with in Health (#184).
  final String? activity;

  /// The whole workout, for the watch's second page (#183).
  final List<WatchExercise> exercises;

  /// Whether the watch offers to pause (#134): the feature's answer, so off it
  /// shows no control, as the phone does not.
  final bool pausable;

  /// The pauses the workout has closed (#134).
  final List<WatchPause> pauses;

  const new(
    this.workout, {
    this.set,
    this.controls,
    this.activity,
    this.exercises = const [],
    this.pausable = false,
    this.pauses = const [],
    super.keepsReadings,
  });

  @override
  Map<String, Object?> toMap() {
    final OngoingWorkout(:workoutId, :startedAt, :clockStart, :pausedAt, :title, :exercise, :next, :rest, :preset) =
        workout;
    return {
      'keepsReadings': ?keepsReadings,
      'activity': ?activity,
      // the clock: where it counts from, and where it stands while paused.
      // `startedAt` stays the true start, which the watch's workout session
      // begins at
      'clockStart': clockStart.millisecondsSinceEpoch,
      'pausedAt': ?pausedAt?.millisecondsSinceEpoch,
      'pausable': pausable,
      'pauses': [
        for (final pause in pauses)
          {'start': pause.start.millisecondsSinceEpoch, 'end': pause.end.millisecondsSinceEpoch},
      ],
      if (set case WatchSet set) ...{
        'exerciseId': set.exerciseId,
        'setId': set.setId,
        'weight': ?set.weight,
        'reps': ?set.reps,
        'unit': ?set.unit,
        'step': set.step,
        // last time's line keeps its old name, which a watch from before #586 reads
        ..._earlier(set.last, line: 'previous', values: 'last'),
        ..._earlier(set.before, line: 'before', values: 'before'),
        'position': set.position,
      },
      'exercises': [
        for (final exercise in exercises)
          {
            'id': exercise.id,
            'name': exercise.name,
            'unit': ?exercise.unit,
            'step': exercise.step,
            'weighted': exercise.weighted,
            'counted': exercise.counted,
            if (exercise.timed) 'timed': true,
            'rest': ?exercise.rest,
            'sets': [
              for (final row in exercise.sets)
                {
                  'id': row.id,
                  'mark': row.mark,
                  'type': ?row.type,
                  'weight': ?row.weight,
                  'reps': ?row.reps,
                  'measured': ?row.measured,
                  'done': row.done,
                  // said only when it is no: a watch from before it ticks as it did
                  if (!row.tickable) 'tickable': false,
                  'position': row.position,
                  ..._earlier(row.last, line: 'previous', values: 'last'),
                  ..._earlier(row.before, line: 'before', values: 'before'),
                  'next': row.next,
                },
            ],
          },
      ],
      if (controls case WatchControls controls) ...{
        'done': controls.done,
        'start': controls.start,
        'cancel': controls.cancel,
        'skip': controls.skip,
        'add': controls.add,
        'subtract': controls.subtract,
        'repsLabel': controls.reps,
        'unreachable': controls.unreachable,
        'heartRate': controls.heartRate,
        'bpm': controls.bpm,
        'energy': controls.energy,
        'kcal': controls.kcal,
        'finish': controls.finish,
        'finishTitle': controls.finishTitle,
        'finishConfirm': controls.finishConfirm,
        'finishCancel': controls.finishCancel,
        'save': controls.save,
        'notDone': controls.notDone,
        'restLabelAway': controls.restLabel,
        'restOverAway': controls.restOver,
        'allDone': controls.allDone,
        'idle': controls.idle,
        'sending': controls.sending,
        'finishedAway': controls.finishedAway,
        'pause': controls.pause,
        'resume': controls.resume,
        'paused': controls.paused,
        'enterOnPhone': controls.enterOnPhone,
      },
      'state': 'workout',
      'workoutId': workoutId,
      'startedAt': startedAt.millisecondsSinceEpoch,
      'title': title,
      'exercise': exercise,
      'next': next,
      if (rest case OngoingRest rest) ...{
        'restStart': rest.start.millisecondsSinceEpoch,
        'restEnd': rest.end.millisecondsSinceEpoch,
        'restLabel': rest.label,
        'restOver': rest.over,
      },
      // the watch is always dark: only the dark half of the preset applies
      'accent': preset.dark.accent.toARGB32(),
    };
  }

  /// By content. The exercises are lists, which records compare by identity: a
  /// state rebuilt on every keystroke would never equal the last one, and the
  /// presenter would send each of them.
  @override
  bool operator ==(Object other) => other is WatchWorkout && _same(toMap(), other.toMap());

  @override
  int get hashCode => Object.hash(workout, set, controls, activity, exercises.length, pausable, pauses.length);
}

/// Deep equality over what [WatchState.toMap] produces: maps, lists and scalars.
bool _same(Object? a, Object? b) {
  return switch ((a, b)) {
    (Map a, Map b) => a.length == b.length && a.keys.every((key) => b.containsKey(key) && _same(a[key], b[key])),
    (List a, List b) => a.length == b.length && Iterable<int>.generate(a.length).every((i) => _same(a[i], b[i])),
    _ => a == b,
  };
}

/// Something the user did on the watch (#183): a request, never an edit. The
/// phone applies it the way the same tap on the phone would, then sends the
/// state that results — or ignores it, if it names a workout or a set that is
/// no longer current, and the state it sends back says so on its own.
sealed class WatchCommand {
  final String workoutId;

  /// When the user did it, as the watch's clock had it. Null from a watch that
  /// predates #206. A command sent while the phone was out of reach arrives
  /// late — minutes, or the rest of the workout — and what it did must be
  /// placed at this time, not at the time it arrived.
  final DateTime? at;

  const new(this.workoutId, {this.at});

  /// Null for anything unrecognised — a newer watch app, say — which is dropped.
  static WatchCommand? fromMap(Map<Object?, Object?> map) {
    final at = switch (map['at']) {
      num at => DateTime.fromMillisecondsSinceEpoch(at.toInt()),
      _ => null,
    };
    return switch (map) {
      {'action': 'complete', 'workoutId': String workoutId, 'setId': String setId} => WatchComplete(
        workoutId,
        setId: setId,
        weight: (map['weight'] as num?)?.toDouble(),
        reps: (map['reps'] as num?)?.toInt(),
        seconds: (map['seconds'] as num?)?.toInt(),
        at: at,
      ),
      {'action': 'skipRest', 'workoutId': String workoutId} => WatchSkipRest(workoutId, at: at),
      {'action': 'finish', 'workoutId': String workoutId} => WatchFinishWorkout(workoutId, at: at),
      {'action': 'edit', 'workoutId': String workoutId, 'setId': String setId} => WatchEditSet(
        workoutId,
        setId: setId,
        weight: (map['weight'] as num?)?.toDouble(),
        reps: (map['reps'] as num?)?.toInt(),
        at: at,
      ),
      {'action': 'untick', 'workoutId': String workoutId, 'setId': String setId} => WatchUntickSet(
        workoutId,
        setId: setId,
        at: at,
      ),
      {'action': 'adjustRest', 'workoutId': String workoutId, 'seconds': num seconds} => WatchAdjustRest(
        workoutId,
        seconds: seconds.toInt(),
        at: at,
      ),
      {'action': 'pause', 'workoutId': String workoutId} => WatchPauseWorkout(workoutId, at: at),
      {'action': 'startRest', 'workoutId': String workoutId} => WatchStartRest(
        workoutId,
        seconds: (map['seconds'] as num?)?.toInt(),
        at: at,
      ),
      {'action': 'resume', 'workoutId': String workoutId} => WatchResumeWorkout(workoutId, at: at),
      _ => null,
    };
  }
}

/// Tick [setId], with the values the watch shows for it — in the unit the
/// phone sent ([WatchSet.unit]) — and, from its stopwatch (#484), the time the
/// hold took.
final class WatchComplete extends WatchCommand {
  final String setId;
  final double? weight;
  final int? reps;
  final int? seconds;

  const new(super.workoutId, {required this.setId, this.weight, this.reps, this.seconds, super.at});
}

final class WatchSkipRest extends WatchCommand {
  const new(super.workoutId, {super.at});
}

/// New values for a set already done, gone back to from the workout page —
/// in the unit the phone sent. It stays ticked.
final class WatchEditSet extends WatchCommand {
  final String setId;
  final double? weight;
  final int? reps;

  const new(super.workoutId, {required this.setId, this.weight, this.reps, super.at});
}

/// Take the tick off a set: it was not done after all.
final class WatchUntickSet extends WatchCommand {
  final String setId;

  const new(super.workoutId, {required this.setId, super.at});
}

/// Finish the workout, confirmed on the wrist. Offered only once every set is
/// ticked — anything left unticked is the phone's question to ask.
final class WatchFinishWorkout extends WatchCommand {
  const new(super.workoutId, {super.at});
}

/// Start the rest for the exercise the user is on (#98): for [seconds], or
/// for the exercise's own rest setting when none were said. From the voice
/// assistant, not the watch, which starts rests from a tick.
final class WatchStartRest extends WatchCommand {
  final int? seconds;

  const new(super.workoutId, {this.seconds, super.at});
}

final class WatchAdjustRest extends WatchCommand {
  final int seconds;

  const new(super.workoutId, {required this.seconds, super.at});
}

/// Stop the workout's clock (#134), as the phone's menu does.
final class WatchPauseWorkout extends WatchCommand {
  const new(super.workoutId, {super.at});
}

/// Start a paused workout's clock again.
final class WatchResumeWorkout extends WatchCommand {
  const new(super.workoutId, {super.at});
}

/// No workout is running, or the switch is off: one line saying so.
final class WatchMessage extends WatchState {
  /// `idle` or `off` — the watch draws them differently.
  final String kind;
  final String message;

  const new idle(this.message, {super.keepsReadings}) : kind = 'idle';

  const new off(this.message, {super.keepsReadings}) : kind = 'off';

  @override
  Map<String, Object?> toMap() => {'state': kind, 'message': message, 'keepsReadings': ?keepsReadings};

  @override
  bool operator ==(Object other) {
    return other is WatchMessage &&
        other.kind == kind &&
        other.message == message &&
        other.keepsReadings == keepsReadings;
  }

  @override
  int get hashCode => Object.hash(kind, message, keepsReadings);
}

/// Something the watch app did.
enum WatchEvent {
  /// The watch app was launched. The first launch ever is the user's yes
  /// (`docs/opt-in.md`); every launch is also a request for the current state,
  /// which a reinstalled watch app no longer has.
  opened,

  /// A watch was paired or unpaired, or Heart installed on or removed from it.
  changed,

  /// The watch is back in reach holding what was logged without the phone
  /// (#206). The system hands that over when it gets to it — seconds later,
  /// longer after a restart — and this, sent live, is how the phone knows to
  /// say it is coming before it does.
  catchingUp,
}

/// The phone's end of the watch app: the Apple Watch (#175) through
/// `ios/Runner/WatchChannel.swift`, Wear OS (#250) through
/// `android/app/src/main/kotlin/me/heart/WatchChannel.kt`.
abstract interface class WatchLink {
  /// Whether a paired watch has Heart installed — what decides if the setting
  /// is offered at all.
  Future<bool> isInstalled();

  /// Replaces what the watch shows.
  Future<void> send(WatchState state);

  /// Whether the watch app was opened while nothing here was listening — a
  /// launch that happened while the phone app was not running. Asking clears
  /// it.
  Future<bool> takeOpened();

  Stream<WatchEvent> get events;

  /// Commands from the watch, as they arrive.
  Stream<WatchCommand> get commands;

  /// Commands that arrived while nothing here was listening — sent from the
  /// watch while the phone app was not running — oldest first. Asking clears
  /// them.
  Future<List<WatchCommand>> takeCommands();

  /// [workoutId] was finished on the phone at [end] (#184). If the watch ran a
  /// workout session for it, the watch saves that workout to Health — with the
  /// heart rate and energy it measured — and this answers true, so the phone
  /// does not write a second, unmeasured copy. False when the watch measured
  /// nothing, and the phone writes as it always has.
  ///
  /// A workout that ends any other way — cancelled — is never finished here,
  /// and the watch discards what it measured.
  Future<bool> finish(String workoutId, {required DateTime end});

  /// Whether the watch is measuring [workoutId] with a workout session — and
  /// so, awake with the wrist down, taps the wrist itself when a rest ends
  /// (#185). The phone's rest notification would reach the same wrist a
  /// second time; while this is true, the watch owns the tap.
  Future<bool> measures(String workoutId);

  /// Whether the watch left something for the phone that the system has not
  /// handed over yet — commands logged while the phone was out of reach
  /// (#206), still on their way after a restart. Asked once, at launch.
  Future<bool> contentPending();
}

/// The link for [platform], or null where there is no watch app.
WatchLink? watchLink(TargetPlatform platform) {
  return switch (platform) {
    .iOS || .android => _WatchChannel.instance,
    _ => null,
  };
}

/// WatchConnectivity on iOS, the Wearable Data Layer on Android: one channel,
/// the same methods on both. Like the Live Activity, every call is
/// fire-and-report: a watch that cannot be reached is never a reason to fail a
/// workout.
class _WatchChannel implements WatchLink {
  static final instance = _WatchChannel._();

  static const _channel = MethodChannel('heart/watch');

  final _events = StreamController<WatchEvent>.broadcast();
  final _commands = StreamController<WatchCommand>.broadcast();

  new _() {
    _channel.setMethodCallHandler((call) async {
      switch ((call.method, call.arguments, WatchEvent.values.asNameMap()[call.method])) {
        // the answer tells the native side whether anyone was listening; if
        // not, it keeps the command for [takeCommands]
        case ('command', Map arguments, _):
          if (!_commands.hasListener) return false;
          if (WatchCommand.fromMap(arguments) case WatchCommand command) _commands.add(command);
          return true;
        case (_, _, WatchEvent event):
          _events.add(event);
          return true;
        default:
          throw MissingPluginException('heart/watch has no ${call.method}');
      }
    });
  }

  @override
  Stream<WatchEvent> get events => _events.stream;

  @override
  Stream<WatchCommand> get commands => _commands.stream;

  @override
  Future<List<WatchCommand>> takeCommands() async {
    try {
      final queued = await _channel.invokeListMethod<Map<Object?, Object?>>('takeCommands') ?? const [];
      return queued.map(WatchCommand.fromMap).nonNulls.toList();
    } on MissingPluginException {
      return const [];
    } on PlatformException catch (e, stacktrace) {
      _logger.warning('Watch takeCommands failed', e, stacktrace);
      return const [];
    }
  }

  @override
  Future<bool> isInstalled() => _ask('installed');

  @override
  Future<bool> measures(String workoutId) => _ask('measures', {'workoutId': workoutId});

  @override
  Future<bool> finish(String workoutId, {required DateTime end}) {
    return _ask('finish', {'workoutId': workoutId, 'end': end.millisecondsSinceEpoch});
  }

  @override
  Future<bool> takeOpened() => _ask('takeOpened');

  @override
  Future<bool> contentPending() => _ask('contentPending');

  @override
  Future<void> send(WatchState state) async {
    try {
      await _channel.invokeMethod<void>('send', state.toMap());
    } on MissingPluginException {
      // a host without the channel — a widget test, an older build
    } on PlatformException catch (e, stacktrace) {
      _logger.warning('Watch send failed', e, stacktrace);
    }
  }

  Future<bool> _ask(String method, [Map<String, Object?>? arguments]) async {
    try {
      return await _channel.invokeMethod<bool>(method, arguments) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e, stacktrace) {
      _logger.warning('Watch $method failed', e, stacktrace);
      return false;
    }
  }
}

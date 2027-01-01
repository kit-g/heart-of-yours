import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'charts.dart';
import 'lens.dart';
import 'recaps.dart';
import 'weeks.dart';
import 'workouts.dart';

/// Completed sets of one exercise in one finished workout, with when the
/// workout started and what the exercise trains — the muscle map's unit of
/// data (#136). [target] is where an exercise nobody tagged still belongs.
typedef MuscleSets = ({DateTime start, MuscleTagging muscles, Target target, int sets});

/// What one finished workout amounted to: when it started, how long it ran
/// less its pauses, its working sets and the volume they moved, in kilograms —
/// the training charts' unit of data (#137).
typedef WorkoutTotals = ({DateTime start, Duration duration, int sets, double volume});

/// How many weeks a weekly training chart shows: the eight of the
/// workouts-per-week chart.
const trainingWeeks = 8;

/// How many months a monthly training chart shows.
const trainingMonths = 6;

/// How many weeks the frequency heatmap shows: a quarter, enough to read a
/// habit off without the cells shrinking past a tap's worth in a phone card.
const frequencyWeeks = 12;

/// [StatsService] plus the reads only the local mirror can answer.
///
/// The same shape [LocalGoalService] uses: the shared interface ships from the
/// API repo, so a query the app needs before that interface catches up is
/// declared here and satisfied by an adapter over the database.
abstract interface class LocalStatsService implements StatsService {
  /// Finished workouts in [d]'s calendar month.
  Future<int> getMonthlyWorkoutCount(DateTime d, {String? userId});

  /// Every finished workout, unbounded — what a "do N workouts" goal counts.
  Future<int> getTotalWorkoutCount({String? userId});

  /// The shared signature takes no user, which counted every account that had
  /// ever signed in on the device. Widened here — an override may add optional
  /// parameters — so both counts are scoped the same way.
  @override
  Future<int> getWeeklyWorkoutCount(DateTime d, {String? userId});

  /// Finished workouts that started in [from, to): the count every period is
  /// built on, with the caller deciding where a week begins (#339).
  Future<int> getWorkoutCountBetween(DateTime from, DateTime to, {String? userId});

  /// Completed sets per exercise per finished workout started in [from, to)
  /// (#136).
  Future<List<MuscleSets>> getMuscleSets(DateTime from, DateTime to, {String? userId});

  /// Completed working sets per exercise per finished workout started in
  /// [from, to), with the workout and what the exercise is (#341).
  Future<List<LensSets>> getLensSets(DateTime from, DateTime to, {String? userId});

  /// Every finished workout started in [from, to), with its totals (#137).
  Future<List<WorkoutTotals>> getTrainingTotals(DateTime from, DateTime to, {String? userId});

  /// Finished workouts started in [from, to), each with its trained time
  /// (#154).
  Future<List<RecapWorkout>> getRecapWorkouts(DateTime from, DateTime to, {String? userId});

  /// Every completed working set, oldest workout first, of each exercise done
  /// in a finished workout started in [from, to), from its first time up to
  /// [to] (#154): the period's sets, and the history its records beat.
  Future<List<RecapSet>> getRecapSets(DateTime from, DateTime to, {String? userId});
}

class Stats with ChangeNotifier implements SignOutStateSentry {
  final LocalStatsService _service;
  final void Function(dynamic error, {dynamic stacktrace})? onError;

  /// Followed for what History writes (#959): a workout finished, edited or
  /// deleted, once the mirror holds it, moves the weeks and whatever counts
  /// from them. Read before at launch, after a finish or a log, and by Profile
  /// when the number of workouts changed, which an edit never does.
  final Workouts? _workouts;

  /// [Workouts.historyRevision] when last looked at.
  int? _heldRevision;

  new({
    required this.onError,
    required this._service,
    this._workouts,
  }) : _heldRevision = _workouts?.historyRevision {
    _workouts?.addListener(_onWorkouts);
  }

  void _onWorkouts() {
    final revision = _workouts?.historyRevision;
    if (revision == _heldRevision) return;
    _heldRevision = revision;
    // reports its own failure
    init();
  }

  @override
  void dispose() {
    _workouts?.removeListener(_onWorkouts);
    super.dispose();
  }

  String? userId;

  WorkoutAggregation workouts = WorkoutAggregation.empty();

  /// Moves, and listeners hear, whenever an [init] lands, whether or not
  /// [workouts] changed, and when the session ends: what the history behind every longer window read
  /// here — a recap, the muscle map, a goal's count — may have changed beyond
  /// the eight weeks [workouts] holds (an older workout deleted or imported,
  /// an entry discarded). A reader that keeps such a read re-reads on it.
  int get revision => _revision;
  int _revision = 0;

  /// Which [init] may land: the end of the session outdates one still
  /// reading.
  int _generation = 0;

  /// The read out, and the one to go once it is done: however many ask
  /// meanwhile, a burst of writes costs those two reads, never one each.
  Future<void>? _reading;
  Future<void>? _next;

  /// Reads begun, and the newest whose answer is held: an answer lands only
  /// over an older one, so a newer read that fails keeps what an older one
  /// read.
  var _begun = 0;
  var _applied = 0;

  @override
  void onSignOut() {
    _generation++;
    userId = null;
    workouts = WorkoutAggregation.empty();
    _revision++;
    notifyListeners();
  }

  static Stats of(BuildContext context) {
    return Provider.of<Stats>(context, listen: false);
  }

  static Stats watch(BuildContext context) {
    return Provider.of<Stats>(context, listen: true);
  }

  /// Reads the weekly counts for the session's user, empty ones included: a
  /// user with no workouts gets an empty chart, not the last user's.
  ///
  /// Asked while a read is out, it reads once that one is done, which may
  /// have started before the change its caller is asking about: one read
  /// however many ask meanwhile. An [init] outdated that way is done once
  /// the read after it is. A read the end of the session outdated is
  /// dropped. A failure is reported and leaves what was held; nobody awaits
  /// this to the point of handling what it throws.
  Future<void> init() async {
    final mine = switch ((_reading, _next)) {
      (_, final Future<void> next) => next,
      (final Future<void> reading, null) => _next = _after(reading),
      (null, null) => _begin(),
    };
    await mine;
    // outdated while it read: done once the read after it is
    for (var newer = _next ?? _reading; newer != null; newer = _next ?? _reading) {
      await newer;
    }
  }

  /// The read asked for while [reading] is out, once it is done.
  Future<void> _after(Future<void> reading) async {
    await reading;
    _next = null;
    await _begin();
  }

  Future<void> _begin() {
    final reading = _reading = _read();
    return reading.whenComplete(() {
      if (identical(_reading, reading)) _reading = null;
    });
  }

  Future<void> _read() async {
    final (id, generation, begun) = (userId, _generation, ++_begun);
    try {
      final local = await _service.getWorkoutSummary(userId: id);
      // outdated while it was read: by the session ending — the last
      // user's (#671, #719) — or by a newer answer already held
      if (generation != _generation || userId != id || begun <= _applied) return;
      _applied = begun;
      // the same weeks: kept, so a chart drawn from them is not redrawn
      if (!_sameWeeks(local, workouts)) workouts = local;
      _revision++;
      notifyListeners();
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// Whether [a] and [b] hold the same workouts, named the same, in the
  /// same weeks.
  static bool _sameWeeks(WorkoutAggregation a, WorkoutAggregation b) {
    String shape(WorkoutAggregation weeks) {
      return weeks.map((week) => '${week.weekId}:${week.map((each) => '${each.id}=${each.name}').join(',')}').join(';');
    }

    return identical(a, b) || shape(a) == shape(b);
  }

  /// Finished workouts in [d]'s week, which starts on [firstWeekday] — the
  /// user's choice, from [Preferences.firstWeekday].
  Future<int> getWeeklyWorkoutCount(DateTime d, {required int firstWeekday}) {
    final (from, to) = weekRange(d, firstWeekday: firstWeekday);
    return _service.getWorkoutCountBetween(from, to, userId: userId);
  }

  /// Finished workouts so far in [d]'s calendar month.
  ///
  /// A monthly goal cannot be read off [workouts]: those buckets are weeks, and
  /// a week that straddles the first of the month belongs to neither cleanly.
  Future<int> getMonthlyWorkoutCount(DateTime d) {
    return _service.getMonthlyWorkoutCount(d, userId: userId);
  }

  /// Every finished workout this device knows about.
  Future<int> getTotalWorkoutCount() {
    return _service.getTotalWorkoutCount(userId: userId);
  }

  /// What the muscle map (#136) is counted from: completed sets per exercise
  /// per workout in [from, to), with each exercise's tagging. Read on demand rather than
  /// held here — nothing is computed or kept while the feature is off.
  Future<List<MuscleSets>> getMuscleSets(DateTime from, DateTime to) {
    return _service.getMuscleSets(from, to, userId: userId);
  }

  /// What the pattern lens (#341) is counted from: completed working sets per
  /// exercise per workout in [from, to), with the workout and what the
  /// exercise is. Read on demand, like [getMuscleSets]: nothing is kept here.
  Future<List<LensSets>> getLensSets(DateTime from, DateTime to) {
    return _service.getLensSets(from, to, userId: userId);
  }

  /// [period]'s recap (#154, #155): what the month or the year added up to,
  /// weeks starting on [firstWeekday] and volume in [weightUnit] — the user's,
  /// from [Preferences]. Read and folded on demand, like [getMuscleSets]:
  /// nothing is computed or kept while the feature is off.
  Future<Recap> getRecap(
    RecapPeriod period, {
    required int firstWeekday,
    required MeasurementUnit weightUnit,
    DateTime? now,
  }) async {
    final (workouts, history) = await (
      _service.getRecapWorkouts(period.from, period.to, userId: userId),
      _service.getRecapSets(period.from, period.to, userId: userId),
    ).wait;
    return recapOf(
      period,
      workouts: workouts,
      history: history,
      firstWeekday: firstWeekday,
      weightUnit: weightUnit,
      now: now ?? DateTime.now(),
    );
  }

  /// The finished months with workouts in them, newest first, each with its
  /// count (#154): the list of recaps there are to open. The month under way
  /// is left out until it is over.
  Future<Map<DateTime, int>> getRecapMonths({DateTime? now}) async {
    final today = now ?? DateTime.now();
    // every finished workout before this month: the earliest the mirror can
    // hold is the account's first, and an old year is a cheap row
    final workouts = await _service.getRecapWorkouts(DateTime(1970), DateTime(today.year, today.month), userId: userId);
    return recapMonths(workouts, now: today);
  }

  /// A training chart's points (#137), newest first: one per week (starting on
  /// [firstWeekday]) or month, each dated by its first day.
  ///
  /// Volume and sets are the period's totals, and a period with no training
  /// is a zero — a quiet week is part of the shape. Duration is the period's
  /// average workout, so a period with none has no point rather than a
  /// zero-minute session. A chart with nothing but zeros has no points at all,
  /// which is what its empty state is for.
  Future<List<(num, DateTime)>> getTrainingSeries(
    TrainingMetric metric,
    ChartPeriod period, {
    required int firstWeekday,
    DateTime? now,
  }) async {
    final today = now ?? DateTime.now();
    final starts = trainingPeriods(period, now: today, firstWeekday: firstWeekday);
    final rows = await _service.getTrainingTotals(
      starts.first,
      DateTime(today.year, today.month, today.day + 1),
      userId: userId,
    );
    return trainingSeries(metric, rows, starts: starts);
  }

  /// Completed working sets of [exerciseId] per day over the last
  /// [frequencyWeeks] weeks, keyed by local midnight: the frequency heatmap's
  /// cells (#137). The pattern lens's read, narrowed to one exercise.
  Future<Map<DateTime, int>> getExerciseDays(String exerciseId, {required int firstWeekday, DateTime? now}) async {
    final today = now ?? DateTime.now();
    final rows = await _service.getLensSets(
      lastWeeksOf(frequencyWeeks, now: today, firstWeekday: firstWeekday).first,
      DateTime(today.year, today.month, today.day + 1),
      userId: userId,
    );
    return rows.where((row) => row.exerciseId == exerciseId).fold<Map<DateTime, int>>(
      {},
      (days, row) {
        final day = DateTime(row.start.year, row.start.month, row.start.day);
        return days..update(day, (sets) => sets + row.sets, ifAbsent: () => row.sets);
      },
    );
  }
}

/// The first days of the periods a training chart shows, oldest first, the
/// current one last.
List<DateTime> trainingPeriods(ChartPeriod period, {required DateTime now, required int firstWeekday}) {
  return switch (period) {
    .week => lastWeeksOf(trainingWeeks, now: now, firstWeekday: firstWeekday),
    .month => [
      for (final back in Iterable<int>.generate(trainingMonths, (index) => trainingMonths - 1 - index))
        DateTime(now.year, now.month - back),
    ],
  };
}

/// [rows] folded into one point per period that begins at each of [starts]
/// (oldest first), newest first. See [Stats.getTrainingSeries] for what each
/// metric's point is.
List<(num, DateTime)> trainingSeries(
  TrainingMetric metric,
  List<WorkoutTotals> rows, {
  required List<DateTime> starts,
}) {
  // the period a workout falls in: the latest one that began before it
  List<WorkoutTotals> within(int index) {
    final from = starts[index];
    return rows.where((row) {
      final inside = !row.start.isBefore(from);
      return switch (starts.elementAtOrNull(index + 1)) {
        DateTime next => inside && row.start.isBefore(next),
        null => inside,
      };
    }).toList();
  }

  final points = starts.indexed
      .map((each) {
        final (index, start) = each;
        final workouts = within(index);
        final num? value = switch (metric) {
          .volume => workouts.fold<double>(0, (sum, row) => sum + row.volume),
          .sets => workouts.fold<int>(0, (sum, row) => sum + row.sets),
          // a workout with no time, such as a discarded duration (#428), says
          // nothing about how long a session runs
          .duration => switch (workouts.where((row) => row.duration > Duration.zero).toList()) {
            [] => null,
            final timed => timed.fold<int>(0, (sum, row) => sum + row.duration.inSeconds) / timed.length,
          },
        };
        return switch (value) {
          num v => (v, start),
          null => null,
        };
      })
      .nonNulls
      .toList();

  if (points.every((point) => point.$1 == 0)) return const [];
  return points.reversed.toList();
}

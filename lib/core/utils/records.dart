import 'package:flutter/widgets.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:intl/intl.dart';

/// The headline records a set can hold, keyed into the map
/// `ExerciseService.getRecord` returns (see heart_db's fold for the shape).
/// Rep maxes stay out deliberately: on a first session every rep count is a
/// "record", and a celebration that lists twelve of them congratulates nobody.
enum RecordKind {
  maxWeight('heaviest'),
  oneRepMax('oneRepMax'),
  bestVolume('bestVolume'),
  mostReps('mostReps'),
  leastAssistance('lightestAssistance'),
  longestDistance('longestDistance'),
  longestDuration('longestDuration'),
  bestPace('bestPace');

  /// The record's key in the records map.
  final String key;

  new(this.key);
}

/// Ticked and not a warm-up: the sets every record, chart, lens count and
/// goal counts (#151).
const isWorkingSet = isTickedWorkingSet;

/// A working set that can hold a record: not a drop (#614). A drop is the
/// lighter tail of an effort, so it never sets a best it could not fairly
/// earn, as in the query the Done page reads.
bool _isRecordSet(ExerciseSet set) => isWorkingSet(set) && set.setType != .drop;

/// One record standing after a workout: which exercise, which kind, and the
/// record entry itself (value, set context, workoutId, at).
typedef AchievedRecord = ({Exercise exercise, RecordKind kind, Map record});

/// The records [workoutId] holds across every exercise in [workout].
///
/// Leans on the fold's tie-breaking: an equalled record stays credited to the
/// session that set it first, so matching `workoutId` means this session
/// genuinely beat everything before it (or performed the exercise for the
/// first time — a record too, just an easy one).
Future<List<AchievedRecord>> recordsSetBy(
  String workoutId,
  Workout workout, {
  required Future<Map?> Function(Exercise) lookup,
}) async {
  final seen = <String>{};
  final achieved = <AchievedRecord>[];

  for (final entry in workout) {
    final exercise = entry.exercise;
    if (!seen.add(exercise.id)) continue;

    final records = await lookup(exercise);
    if (records == null) continue;

    for (final kind in RecordKind.values) {
      if (records[kind.key] case Map record when record['workoutId'] == workoutId) {
        achieved.add((exercise: exercise, kind: kind, record: record));
      }
    }
  }

  return achieved;
}

/// The records each set of a workout set, by set id: what the badges beside
/// the sets say. Only records that beat an earlier value — an exercise's first
/// time sets every record at once, and a badge on every set of it would be a
/// wall.
typedef RecordMarks = Map<String, List<RecordKind>>;

/// [achieved] — the records [workout] set — placed on the sets that set them:
/// the first completed working set of the exercise whose values are the
/// record's own.
RecordMarks recordMarks(Workout workout, Iterable<AchievedRecord> achieved) {
  final marks = <String, List<RecordKind>>{};
  for (final (:exercise, :kind, :record) in achieved) {
    if (record['previous'] is! Map) continue;
    final holder = workout
        .where((entry) => entry.exercise.id == exercise.id)
        .expand((entry) => entry)
        .where(_isRecordSet)
        .where((set) => _holds(set, record))
        .firstOrNull;
    if (holder != null) marks.putIfAbsent(holder.id, () => []).add(kind);
  }
  return marks;
}

/// The records a workout in progress holds so far, on the sets that hold them
/// (#160): what the Done page will say of it, worked out as the sets are
/// ticked.
///
/// [prior] is each exercise's records over every other workout, read once when
/// the exercise came into the workout; an exercise not in it yet is left out.
/// The past enters the fold as the sets behind those records alone: the fold
/// keeps the first best and only asks what came later beat it, so those few
/// sets answer exactly as the whole history would — and the in-memory fold
/// over them and today's sets is the very one `getRecord` runs on the
/// finished workout.
RecordMarks liveRecordMarks(Workout workout, Map<ExerciseId, Map?> prior) {
  final exercises = {for (final entry in workout) entry.exercise.id: entry.exercise};
  final achieved = [
    for (final MapEntry(key: id, value: exercise) in exercises.entries)
      if (prior.containsKey(id))
        if (_foldToday(workout, exercise, prior[id]) case final Map records)
          for (final kind in RecordKind.values)
            if (records[kind.key] case Map record when record['workoutId'] == workout.id)
              (exercise: exercise, kind: kind, record: record),
  ];
  return recordMarks(workout, achieved);
}

/// [exercise]'s records with [workout]'s ticked working sets after [prior]'s.
/// Warm-ups (#151) and drops (#614) are no one's record, as in the query the
/// Done page reads.
Map? _foldToday(Workout workout, Exercise exercise, Map? prior) {
  final at = workout.start.toUtc().toIso8601String();
  final today = workout
      .where((entry) => entry.exercise.id == exercise.id)
      .expand((entry) => entry)
      .where(_isRecordSet)
      .map(
        (set) => RecordSet(
          weight: set.weight,
          reps: set.reps,
          duration: set.duration?.toDouble(),
          distance: set.distance,
          workoutId: workout.id,
          at: at,
          multiplier: set.multiplier,
        ),
      );
  return [..._holders(prior), ...today].toPersonalRecords(exercise.category);
}

/// The sets behind [records]' headline entries, oldest first.
List<RecordSet> _holders(Map? records) {
  final entries = [
    for (final kind in RecordKind.values)
      if (records?[kind.key] case Map record) record,
  ]..sort((a, b) => '${a['at']}'.compareTo('${b['at']}'));
  return [
    for (final record in entries)
      RecordSet(
        weight: (record['weight'] as num?)?.toDouble(),
        reps: (record['reps'] as num?)?.toInt(),
        duration: (record['duration'] as num?)?.toDouble(),
        distance: (record['distance'] as num?)?.toDouble(),
        workoutId: '${record['workoutId']}',
        at: '${record['at']}',
        // a best volume says what it counted the weight by, when not once (#624)
        multiplier: (record['multiplier'] as num?)?.toInt() ?? 1,
      ),
  ];
}

/// Whether [set] is the one [record] names: every measure the record carries
/// is the set's.
bool _holds(ExerciseSet set, Map record) {
  bool same(Object? want, num? have) => switch (want) {
    final num want => have != null && (want - have).abs() < .001,
    _ => true,
  };
  return same(record['weight'], set.weight) &&
      same(record['reps'], set.reps) &&
      same(record['duration'], set.duration) &&
      same(record['distance'], set.distance) &&
      // a best volume counted the weight this many times: of two sets with
      // the same numbers, the one done on both sides holds it (#624)
      same(record['multiplier'], set.multiplier);
}

/// Unit-aware rendering of record values, shared by the records tab and the
/// workout-done celebration.
class RecordFormats {
  final L l;
  final Preferences prefs;
  final MeasurementUnit? unit;

  /// The exercise's category, which picks the distance scale: a carry's in
  /// metres or yards, a run's in kilometres or miles.
  final Category? category;

  const new({required this.l, required this.prefs, required this.unit, this.category});

  /// The record's value, formatted by its [kind].
  String value(RecordKind kind, Map record) {
    return switch (kind) {
      .maxWeight || .leastAssistance => weight(record['weight'] as num),
      .oneRepMax || .bestVolume => weight(record['value'] as num),
      .mostReps => '${(record['reps'] as num).toInt()}',
      .longestDistance => distance(record['distance'] as num),
      .longestDuration => time(record['duration'] as num),
      .bestPace => pace(record['pace'] as num),
    };
  }

  String weight(num value) {
    final suffix = switch (unit ?? prefs.weightUnit) {
      .imperial => l.lbs,
      .metric => l.kg,
    };
    return '${prefs.weight(value.toDouble(), unit: unit)} $suffix';
  }

  String distance(num value) {
    return switch ((category, unit ?? prefs.distanceUnit)) {
      (.weightedDistance, .imperial) => '${prefs.shortDistance(value, unit: unit)} ${l.yardsShort}',
      (.weightedDistance, .metric) => '${prefs.shortDistance(value, unit: unit)} ${l.metresShort}',
      (_, .imperial) => '${prefs.distance(value.toDouble(), unit: unit)} ${l.milesPlural}',
      (_, .metric) => '${prefs.distance(value.toDouble(), unit: unit)} ${l.km}',
    };
  }

  String time(num seconds) => _clock(Duration(seconds: seconds.round()));

  /// [secondsPerKm] → clock time per the display distance unit.
  String pace(num secondsPerKm) {
    final (seconds, suffix) = switch (unit ?? prefs.distanceUnit) {
      .imperial => (secondsPerKm * 1.609344, l.milesPlural),
      .metric => (secondsPerKm.toDouble(), l.km),
    };
    return '${_clock(Duration(seconds: seconds.round()))} / $suffix';
  }

  String date(String at) {
    return switch (DateTime.tryParse(at)) {
      DateTime parsed => DateFormat.yMMMd(l.localeName).format(parsed.toLocal()),
      null => '',
    };
  }

  String _clock(Duration elapsed) {
    String pad(int n) => n.toString().padLeft(2, '0');
    final minutes = pad(elapsed.inMinutes.remainder(60));
    final seconds = pad(elapsed.inSeconds.remainder(60));
    return switch (elapsed.inHours) {
      > 0 => '${pad(elapsed.inHours)}:$minutes:$seconds',
      _ => '$minutes:$seconds',
    };
  }
}

/// A record kind's short name, for a pill under its set: "1RM", "VOL.".
String recordKindShort(BuildContext context, RecordKind kind) {
  final l = L.of(context);
  return switch (kind) {
    .maxWeight => l.recordShortWeight,
    .oneRepMax => l.recordShortOneRepMax,
    .bestVolume => l.recordShortVolume,
    .mostReps => l.recordShortReps,
    .leastAssistance => l.recordShortAssistance,
    .longestDistance => l.recordShortDistance,
    .longestDuration => l.recordShortDuration,
    .bestPace => l.recordShortPace,
  };
}

/// The label copy for a record kind — here rather than on the enum because
/// presentation owns copy; the enum carries identifiers only.
String recordKindLabel(BuildContext context, RecordKind kind) => recordKindName(L.of(context), kind);

/// [recordKindLabel] where there is no context to hand, only the copy: Copy
/// for AI's text is written in a sheet's async gap.
String recordKindName(L l, RecordKind kind) {
  return switch (kind) {
    .maxWeight => l.maxWeight,
    .oneRepMax => l.estimatedOneRepMax,
    .bestVolume => l.bestSetVolume,
    .mostReps => l.mostReps,
    .leastAssistance => l.leastAssistance,
    .longestDistance => l.maxDistance,
    .longestDuration => l.maxDuration,
    .bestPace => l.bestPace,
  };
}

/// A set's numbers as the app writes them elsewhere: "60 kg x 5", a weight
/// alone, reps alone, or a distance and a time.
String setInWords(L l, RecordFormats formats, PlannedNumbers numbers) {
  final weight = switch (numbers.weight) {
    final num weight when weight > 0 => formats.weight(weight),
    _ => null,
  };
  final reps = switch (numbers.reps) {
    final num reps when reps > 0 => reps.toInt(),
    _ => null,
  };
  final distance = switch (numbers.distance) {
    final num distance when distance > 0 => formats.distance(distance),
    _ => null,
  };
  final duration = switch (numbers.duration) {
    final num seconds when seconds > 0 => formats.time(seconds),
    _ => null,
  };
  return switch ((weight, reps, distance, duration)) {
    (final String weight, final int reps, _, _) => l.weightedSetRepresentation(weight, reps),
    (final String weight, null, _, _) => weight,
    (null, final int reps, _, _) => '× $reps',
    (null, null, final String distance, final String duration) => '$distance · $duration',
    (null, null, final String distance, null) => distance,
    (null, null, null, final String duration) => duration,
    _ => '—',
  };
}

/// What a workout is called where it's named in a list or a title: its own
/// name, else that it has none.
String workoutTitle(L l, Workout workout) {
  return switch (workout.name?.trim()) {
    final String name when name.isNotEmpty => name,
    _ => l.coachingReviewUntitled,
  };
}

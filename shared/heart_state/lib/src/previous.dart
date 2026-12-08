import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'side_pairs.dart';

/// Reads "last time" as of a moment: each exercise's sets from the last
/// finished session that started before it.
typedef PreviousSetsBefore = Future<Map<ExerciseId, List<Map<String, dynamic>>>> Function(
  String userId,
  DateTime before,
);

/// Reads "last time" within one template (#172): each exercise's sets from the
/// last finished workout started from it, and, with `before`, one that
/// started earlier than that moment.
typedef PreviousSetsInTemplate = Future<Map<ExerciseId, List<Map<String, dynamic>>>> Function(
  String userId,
  String templateId, {
  DateTime? before,
});

/// Reads how many finished workouts each exercise was done in (#711).
typedef SessionCounts = Future<Map<ExerciseId, int>> Function(String userId);

class PreviousExercises with ChangeNotifier implements SignOutStateSentry {
  final _previous = <ExerciseId, List<Map<String, dynamic>>>{};

  /// How many finished workouts each exercise was done in; absent for one
  /// never done.
  final _sessions = <ExerciseId, int>{};

  /// Last time within [_templateId]; empty unless this copy follows one.
  final _inTemplate = <ExerciseId, List<Map<String, dynamic>>>{};

  final PreviousExerciseService _service;
  final PreviousSetsBefore? _readBefore;
  final PreviousSetsInTemplate? _readInTemplate;
  final SessionCounts? _readSessions;

  /// Set on a copy made by [before]: the moment "last time" is counted from.
  final DateTime? _asOf;

  /// Set on a copy made by [inTemplate]: the template whose last run comes
  /// first.
  final String? _templateId;
  String? userId;
  bool _disposed = false;

  new({required this._service, this._readBefore, this._readInTemplate, this._readSessions})
    : _asOf = null,
      _templateId = null;

  new _scoped(
    this._service,
    this._readBefore,
    this._readInTemplate,
    this._readSessions,
    this._asOf,
    this._templateId,
    this.userId,
  );

  /// A copy that counts "last time" from [start] — for a past workout, whose
  /// own sets would otherwise be its "last time" when it is the newest. Not
  /// yet read: [init] it. Without a dated reader it knows no last time at
  /// all, which is still truer than the workout itself.
  PreviousExercises before(DateTime start) {
    return ._scoped(_service, _readBefore, _readInTemplate, _readSessions, start, _templateId, userId);
  }

  /// A copy that knows no last time: for a workout logged for someone else
  /// (#560), whose last time this account never saw.
  PreviousExercises none() => ._scoped(_service, null, null, null, null, null, null);

  /// A copy whose "last time" is the last run of [templateId] (#172) — a
  /// workout started from a template, or a program's session. An exercise
  /// that template never had falls back to last time anywhere, so the column
  /// is empty only where it always was. Not yet read: [init] it.
  PreviousExercises inTemplate(String templateId) {
    return ._scoped(_service, _readBefore, _readInTemplate, _readSessions, _asOf, templateId, userId);
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  @override
  void onSignOut() {
    _previous.clear();
    _inTemplate.clear();
    _sessions.clear();
    userId = null;
    notifyListeners();
  }

  static PreviousExercises of(BuildContext context) {
    return Provider.of<PreviousExercises>(context, listen: false);
  }

  static PreviousExercises watch(BuildContext context) {
    return Provider.of<PreviousExercises>(context, listen: true);
  }

  Future<void> init() async {
    if (userId case String id) {
      final previous = switch ((_asOf, _readBefore)) {
        (DateTime asOf, PreviousSetsBefore read) => await read(id, asOf),
        (DateTime _, null) => const <ExerciseId, List<Map<String, dynamic>>>{},
        (null, _) => await _service.getPreviousSets(id),
      };
      final inTemplate = switch ((_templateId, _readInTemplate)) {
        (String template, PreviousSetsInTemplate read) => await read(id, template, before: _asOf),
        _ => const <ExerciseId, List<Map<String, dynamic>>>{},
      };
      final sessions = await _readSessions?.call(id) ?? const <ExerciseId, int>{};
      // a scoped copy can go with its screen before the read lands
      if (_disposed) return;
      _sessions
        ..clear()
        ..addAll(sessions);
      _previous
        ..clear()
        ..addAll(previous);
      _inTemplate
        ..clear()
        ..addAll(inTemplate);
      notifyListeners();
    }
  }

  /// [exerciseId]'s last time: in the template this copy follows when it was
  /// done there, otherwise anywhere.
  List<Map<String, dynamic>>? _of(ExerciseId exerciseId) => _inTemplate[exerciseId] ?? _previous[exerciseId];

  Map<String, dynamic>? at(ExerciseId exerciseId, int index) {
    try {
      return _of(exerciseId)?[index];
    } on RangeError {
      return null;
    }
  }

  /// Last time's counterpart of [exercise]'s set at [index], matched within
  /// its kind (#236): the second warm-up against last session's second
  /// warm-up, the first working set against its first working one. Drops are
  /// a kind of their own (#614), so a drop added mid-list moves no other row
  /// along: the first drop against last time's first drop. Failure sets are
  /// working sets. Matching by position alone would line a warm-up up against
  /// a working set as soon as their counts differ.
  ///
  /// On an exercise done one side at a time a side is a kind too (#549): the
  /// second left set against last time's second left set, so a pair shows
  /// each side its own number. When last time held no set of that side, the
  /// set is matched as though it had none, against the rows no side of
  /// today's claims, counting only the sets matched that way: a row is never
  /// shown against two of today's sets.
  Map<String, dynamic>? matching(WorkoutExercise exercise, int index) {
    final set = exercise.elementAt(index);
    final kind = _Kind.of(set.setType);
    final side = markedSide(set);
    final rows = _of(exercise.exercise.id)
        ?.where((row) => _Kind.of(SetType.lenient(row['set_type'] as String?)) == kind);
    if (rows == null) return null;
    final kin = exercise.where((each) => _Kind.of(each.setType) == kind);
    // the sides today's sets of this kind have rows of their own for
    final claimed = {
      for (final each in kin)
        if (markedSide(each) case final SetSides side when rows.any((row) => _sideOf(row) == side)) side,
    };
    final earlier = exercise.take(index).where((each) => _Kind.of(each.setType) == kind);
    return switch (side) {
      final SetSides side when claimed.contains(side) =>
        rows
            .where((row) => _sideOf(row) == side)
            .elementAtOrNull(earlier.where((each) => markedSide(each) == side).length),
      _ =>
        rows
            .where((row) => !claimed.contains(_sideOf(row)))
            .elementAtOrNull(earlier.where((each) => !claimed.contains(markedSide(each))).length),
    };
  }

  /// A stored row's side, for an exercise done one side at a time.
  static SetSides? _sideOf(Map<String, dynamic> row) {
    return switch (SetSides.lenient(row['sides'] as String?)) {
      .both => null,
      final side && (.left || .right) => side,
    };
  }

  Map<String, dynamic>? last(ExerciseId exerciseId) {
    return _of(exerciseId)?.lastOrNull;
  }

  /// When [exerciseId] was last done: the start of the newest session with a
  /// completed set of it. Null for one never done. Search ranks by it (#135).
  DateTime? lastDone(ExerciseId exerciseId) {
    return switch (_previous[exerciseId]?.firstOrNull?['workout_start']) {
      String start => DateTime.tryParse(start),
      _ => null,
    };
  }

  /// How many finished workouts held a working set of [exerciseId]; 0 for one
  /// never done. A grouped picker pictures each group by the one done most
  /// (#711).
  int timesDone(ExerciseId exerciseId) => _sessions[exerciseId] ?? 0;
}

/// What [PreviousExercises.matching] matches a set within.
enum _Kind {
  warmup,
  drop,
  working;

  static _Kind of(SetType type) {
    return switch (type) {
      .warmup => warmup,
      .drop => drop,
      .normal || .failure => working,
    };
  }
}

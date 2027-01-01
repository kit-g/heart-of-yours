import 'dart:async';

import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'set_kind.dart';
import 'side_pairs.dart';
import 'workouts.dart';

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

  /// Followed for what History writes (#950): a workout finished, edited or
  /// deleted, once the mirror holds it, moves last time. Only a finish and a
  /// log read it again before, so an edit kept the sets as first logged and a
  /// delete kept sets nothing held any more. A scoped copy follows it too,
  /// until it goes with its screen.
  final Workouts? _workouts;

  /// [Workouts.historyRevision] when last looked at.
  int? _heldRevision;

  /// The read out, and the one to go once it is done: however many ask
  /// meanwhile, a burst of writes costs those two reads, never one each.
  Future<void>? _reading;
  Future<void>? _next;

  /// Reads begun, and the newest whose answer is held: an answer lands only
  /// over an older one, so a newer read that fails keeps what an older one
  /// read.
  var _begun = 0;
  var _applied = 0;

  /// A read [_workouts] asked for that failed; nobody else awaits it.
  final void Function(dynamic error, {dynamic stacktrace})? onError;

  /// Set on a copy made by [before]: the moment "last time" is counted from.
  final DateTime? _asOf;

  /// Set on a copy made by [inTemplate]: the template whose last run comes
  /// first.
  final String? _templateId;
  String? userId;
  bool _disposed = false;

  new({
    required this._service,
    this._readBefore,
    this._readInTemplate,
    this._readSessions,
    this._workouts,
    this.onError,
  }) : _asOf = null,
       _templateId = null,
       _heldRevision = _workouts?.historyRevision {
    _workouts?.addListener(_onWorkouts);
  }

  new _scoped(
    this._service,
    this._readBefore,
    this._readInTemplate,
    this._readSessions,
    this._asOf,
    this._templateId,
    this.userId,
    this._workouts,
    this.onError,
  ) : _heldRevision = _workouts?.historyRevision {
    _workouts?.addListener(_onWorkouts);
  }

  /// A copy that counts "last time" from [start] — for a past workout, whose
  /// own sets would otherwise be its "last time" when it is the newest. Not
  /// yet read: [init] it. Without a dated reader it knows no last time at
  /// all, which is still truer than the workout itself.
  PreviousExercises before(DateTime start) {
    return ._scoped(
      _service,
      _readBefore,
      _readInTemplate,
      _readSessions,
      start,
      _templateId,
      userId,
      _workouts,
      onError,
    );
  }

  /// A copy that knows no last time: for a workout logged for someone else
  /// (#560), whose last time this account never saw.
  PreviousExercises none() => ._scoped(_service, null, null, null, null, null, null, null, null);

  /// A copy whose "last time" is the last run of [templateId] (#172) — a
  /// workout started from a template, or a program's session. An exercise
  /// that template never had falls back to last time anywhere, so the column
  /// is empty only where it always was. Not yet read: [init] it.
  PreviousExercises inTemplate(String templateId) {
    return ._scoped(
      _service,
      _readBefore,
      _readInTemplate,
      _readSessions,
      _asOf,
      templateId,
      userId,
      _workouts,
      onError,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _workouts?.removeListener(_onWorkouts);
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

  void _onWorkouts() {
    final revision = _workouts?.historyRevision;
    if (revision == _heldRevision) return;
    _heldRevision = revision;
    unawaited(init().catchError((Object error, StackTrace stacktrace) => onError?.call(error, stacktrace: stacktrace)));
  }

  /// Reads last time from the mirror. Asked while a read is out, it reads
  /// once that one is done, one read however many ask meanwhile; and an
  /// [init] outdated that way is done once the read after it is, so awaiting
  /// one still means last time has been read.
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

  /// The read asked for while [reading] is out, once it is done, however it
  /// ended.
  Future<void> _after(Future<void> reading) async {
    try {
      await reading;
    } catch (_) {
      // its own caller hears it
    }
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
    if (userId case String id) {
      final begun = ++_begun;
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
      // an answer newer than this one already landed
      if (begun <= _applied) return;
      _applied = begun;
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
  /// each side its own number. A side last time held no set of is matched
  /// as a set on both sides, against last time's rows on both sides; a set
  /// on both sides is never matched against one side's row, which would show
  /// one side's number unmarked as the whole. Each set is matched from the
  /// sets before it alone, so marking a later set never moves an earlier
  /// row's number.
  Map<String, dynamic>? matching(WorkoutExercise exercise, int index) {
    final set = exercise.elementAt(index);
    final kind = SetKind.of(set.setType);
    final rows = _of(exercise.exercise.id)
        ?.where((row) => SetKind.of(SetType.lenient(row['set_type'] as String?)) == kind);
    if (rows == null) return null;
    // a stored side means nothing on an exercise done on both sides at once
    final oneSided = exercise.exercise.oneSided;
    SetSides? sideOf(Map<String, dynamic> row) => switch (oneSided) {
      true => _sideOf(row),
      false => null,
    };
    final held = {for (final row in rows) ?sideOf(row)};
    // the side whose rows a set of today's reads: its own, when last time
    // held any, otherwise none, the rows on both sides
    SetSides? pool(ExerciseSet each) => switch (markedSide(each)) {
      final SetSides side when held.contains(side) => side,
      _ => null,
    };
    final mine = pool(set);
    final earlier = exercise.take(index).where((each) => SetKind.of(each.setType) == kind && pool(each) == mine);
    return rows.where((row) => sideOf(row) == mine).elementAtOrNull(earlier.length);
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

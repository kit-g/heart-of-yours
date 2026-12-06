import 'dart:async';

import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'analytics.dart';
import 'remote.dart';

/// What the server does with reactions (heart-of-yours#580): the app's view
/// of three routes, which the app adapts `Api` onto.
abstract interface class RemoteReactionService {
  Future<Reactions> getReactions(ReactionTarget targetType, String targetId, {int? limit});

  Future<Reaction> setReaction(ReactionTarget targetType, String targetId, {required String kind, DateTime? at});

  Future<void> removeReaction(ReactionTarget targetType, String targetId);
}

/// The reactions one workout has, as this device last read them.
class WorkoutCheer {
  /// How many of each word. The vocabulary is the server's and open: a word
  /// this build has never heard of counts all the same.
  final Map<String, int> counts;

  /// The word this person left, if any.
  final String? mine;

  /// Who reacted, as their profiles name them, newest first: the first page
  /// of them, and only those with a name.
  final List<String> names;

  const new({this.counts = const {}, this.mine, this.names = const []});

  /// Every reaction, whatever its word.
  int get total => counts.values.fold(0, (sum, each) => sum + each);

  /// The reactions other people left.
  int get fromOthers => switch (mine) {
    null => total,
    _ => total - 1,
  };
}

/// Reactions to workouts (heart-of-yours#580): a coach cheers a client's
/// workout, and the client sees it on that workout.
///
/// Server-only, like `Roster`: a reaction is kept in the clear beside the
/// workout, on the server, and read from there by whoever can read the
/// workout. Nothing is kept on the device, and one left offline is refused
/// rather than queued.
///
/// Opt-in through coaching: nothing here is read or sent unless a coaching
/// screen, or a workout shown with Your coach on, asks.
class WorkoutReactions with ChangeNotifier implements SignOutStateSentry {
  final RemoteReactionService _service;
  final RemoteAccess _remote;
  final void Function(dynamic error, {dynamic stacktrace})? onError;
  final DateTime Function() _now;

  /// Told of a reaction left by this person.
  final Analytics? analytics;

  new({
    required this._service,
    RemoteAccess? remote,
    this.onError,
    this.analytics,
    DateTime Function()? now,
  }) : _remote = remote ?? RemoteAccess(),
       _now = now ?? DateTime.now;

  static WorkoutReactions of(BuildContext context) => Provider.of<WorkoutReactions>(context, listen: false);

  static WorkoutReactions watch(BuildContext context) => Provider.of<WorkoutReactions>(context, listen: true);

  /// The word this build leaves.
  static const cheer = 'cheer';

  /// How long a read stands before a workout shown again is read again.
  static const _fresh = Duration(minutes: 5);

  final _read = <String, ({WorkoutCheer cheer, DateTime? at})>{};
  final _reading = <String, Future<void>>{};

  /// A fresh read asked for while one was under way, by workout: it starts
  /// once that one lands.
  final _queued = <String, Future<void>>{};

  /// Changes under way, by workout.
  final _changing = <String>{};

  /// How many changes each workout has had: a read started before the latest
  /// one saw the workout as it was, and is dropped.
  final _changes = <String, int>{};

  /// Counts sign-outs: what was asked before one is not kept after it.
  int _session = 0;

  /// What [workoutId] has, or null before it was read.
  WorkoutCheer? on(String workoutId) => _read[workoutId]?.cheer;

  /// Reads [workoutId]'s reactions, unless a read of them is recent or under
  /// way. [again] reads whatever was read before, and starts one more read
  /// after any under way, which may have left before what a push told of. A
  /// failure is reported and leaves what was read.
  Future<void> load(String workoutId, {bool again = false}) {
    if (!_remote.allowed) return Future.value();
    if (_reading[workoutId] case final Future<void> reading) {
      if (!again) return reading;
      final session = _session;
      return _queued[workoutId] ??= reading.then((_) {
        if (session != _session) return null;
        _queued.remove(workoutId);
        return _start(workoutId);
      });
    }
    if (!again && _isFresh(workoutId)) return Future.value();
    return _start(workoutId);
  }

  bool _isFresh(String workoutId) => switch (_read[workoutId]) {
    (cheer: _, at: final DateTime at) => _within(at),
    _ => false,
  };

  Future<void> _start(String workoutId) {
    late final Future<void> reading;
    reading = _load(workoutId).whenComplete(() {
      if (identical(_reading[workoutId], reading)) _reading.remove(workoutId);
    });
    return _reading[workoutId] = reading;
  }

  Future<void> _load(String workoutId) async {
    final session = _session;
    final changes = _changes[workoutId] ?? 0;
    final WorkoutCheer read;
    try {
      read = await _fetch(workoutId);
    } catch (error, stacktrace) {
      if (session == _session) onError?.call(error, stacktrace: stacktrace);
      return;
    }
    // a change started since this read left is newer than what it saw
    if (session != _session) return;
    if (_changing.contains(workoutId) || (_changes[workoutId] ?? 0) != changes) return;
    _keep(workoutId, read);
  }

  /// [workoutId]'s reactions. A workout the server doesn't have, or this
  /// person can't see (one not uploaded yet, say), has none: a 404 is no
  /// failure.
  Future<WorkoutCheer> _fetch(String workoutId) async {
    try {
      final read = await _service.getReactions(.workout, workoutId);
      return WorkoutCheer(
        counts: read.counts,
        mine: read.mine,
        names: [for (final each in read.reactions) ?each.authorName],
      );
    } catch (error) {
      if (_remote.isGone(error)) return const WorkoutCheer();
      rethrow;
    }
  }

  /// Leaves a cheer on [workoutId], or takes this person's reaction off it,
  /// whatever its word. Shown at once, and put back if the server refuses,
  /// with what it threw rethrown for the caller to say so. A second call
  /// while one is under way does nothing.
  ///
  /// A change made on a guess (before a first read, or while one was under
  /// way and is now dropped) is kept as unread, and read again once it lands.
  Future<void> toggle(String workoutId) async {
    if (!_remote.allowed) throw StateError('offline');
    if (!_changing.add(workoutId)) return;
    _changes.update(workoutId, (count) => count + 1, ifAbsent: () => 1);
    final session = _session;
    final known = _read[workoutId]?.at != null && !_reading.containsKey(workoutId);
    final was = on(workoutId) ?? const WorkoutCheer();
    final leaving = was.mine == null;
    _keep(workoutId, _changed(was, leaving ? cheer : null), fresh: known);
    try {
      switch (leaving) {
        case true:
          await _service.setReaction(.workout, workoutId, kind: cheer, at: _now().toUtc());
          analytics?.reactionLeft(on: .workout);
        case false:
          await _service.removeReaction(.workout, workoutId);
      }
    } catch (_) {
      if (session == _session) _keep(workoutId, was, fresh: known);
      rethrow;
    } finally {
      _changing.remove(workoutId);
      if (!known && session == _session) unawaited(load(workoutId, again: true));
    }
  }

  /// [was] with this person's word changed to [mine], or taken off.
  static WorkoutCheer _changed(WorkoutCheer was, String? mine) {
    final counts = {...was.counts};
    if (was.mine case final String word) {
      switch ((counts[word] ?? 0) - 1) {
        case final int left when left > 0:
          counts[word] = left;
        case _:
          counts.remove(word);
      }
    }
    if (mine != null) counts.update(mine, (count) => count + 1, ifAbsent: () => 1);
    return WorkoutCheer(counts: counts, mine: mine, names: was.names);
  }

  /// Keeps [cheer] for [workoutId]: as read now, or, when not [fresh], as a
  /// guess the next [load] reads past.
  void _keep(String workoutId, WorkoutCheer cheer, {bool fresh = true}) {
    _read[workoutId] = (cheer: cheer, at: fresh ? _now() : null);
    notifyListeners();
  }

  /// Whether [at] is less than [_fresh] ago. A time ahead of the clock, which
  /// a clock set back leaves behind, is not.
  bool _within(DateTime at) {
    final since = _now().difference(at);
    return !since.isNegative && since < _fresh;
  }

  @override
  void onSignOut() {
    _session++;
    _read.clear();
    _reading.clear();
    _queued.clear();
    _changing.clear();
    _changes.clear();
    notifyListeners();
  }
}

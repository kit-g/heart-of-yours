import 'dart:collection';

import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'remote.dart';

/// The local half of suspicious entries (#428): the mirror of the server's
/// list, and the decisions this device has taken and not pushed yet.
/// `LocalDatabase` satisfies it through an adapter in the app, as it does
/// [AnomalyService]'s other local counterparts.
abstract interface class LocalAnomalyService {
  /// Newest found first.
  Future<List<Anomaly>> getAnomalies(String userId);

  Future<List<Anomaly>> unsyncedAnomalies(String userId);

  /// A full read from the server, keeping a decision not pushed yet while it
  /// still answers the anomaly it was taken on.
  Future<void> storeAnomalies(Iterable<Anomaly> anomalies, String userId);

  /// When the server's list was last read whole for [userId], null before a
  /// first read. Kept across launches, and gone with the account's rows.
  Future<DateTime?> anomaliesReadAt(String userId);

  /// Keeps [at] as that time.
  Future<void> storeAnomaliesReadAt(String userId, DateTime at);

  /// One anomaly as the server answered it.
  Future<void> storeAnomaly(Anomaly anomaly, String userId);

  /// What the user made of one, unsynced until [storeAnomaly].
  Future<void> resolveAnomaly(String anomalyId, AnomalyStatus status, {required DateTime at});
}

/// Suspicious entries (#428, heart-api#42): what the server's sweep found odd
/// in the log — a set far from the exercise's usual weight, a workout left
/// running — and what the user made of each.
///
/// Nothing is corrected. A decision is written locally first and pushed when
/// the remote leg is open; a decision can be changed, and the latest counts.
/// Held whatever the feature's switch says (`docs/opt-in.md`): the switch
/// decides what the app shows and counts, never what it keeps or syncs.
class Anomalies with ChangeNotifier, Iterable<Anomaly> implements SignOutStateSentry {
  final LocalAnomalyService _service;
  final AnomalyService _remoteService;
  final RemoteAccess _remote;
  final void Function(dynamic error, {dynamic stacktrace})? onError;
  final DateTime Function() _now;

  /// The page size of a read: the server's largest.
  static const _page = 100;

  /// How long a read of the server's list holds on its own: a launch, a
  /// sign-in or a return to the app inside it reads nothing. The sweep that
  /// flags entries runs nightly, and a flag seen days late costs nobody.
  static const relaxed = Duration(days: 7);

  /// How long it holds for someone looking at the list itself.
  static const looking = Duration(days: 1);

  var _anomalies = const <Anomaly>[];

  String? userId;

  /// A pull in flight, whose it is and how old a read it lets stand: a
  /// second caller for that account, content with a read that old, joins it
  /// rather than repeats it.
  ({Future<void> done, Duration every, String? userId, Object turn})? _pulling;

  new({
    required this._service,
    required this._remoteService,
    this.onError,
    RemoteAccess? remote,
    DateTime Function()? now,
  }) : _remote = remote ?? RemoteAccess(),
       _now = now ?? DateTime.timestamp;

  static Anomalies of(BuildContext context) => Provider.of<Anomalies>(context, listen: false);

  static Anomalies watch(BuildContext context) => Provider.of<Anomalies>(context, listen: true);

  /// Newest found first, pending and decided.
  @override
  Iterator<Anomaly> get iterator => _anomalies.iterator;

  Iterable<Anomaly> get pending => where((anomaly) => anomaly.status == .pending);

  /// The anomaly on [setId], if it has one: an entry has one at most.
  Anomaly? ofSet(String setId) => _bySet[setId];

  /// The anomaly on [workoutId]'s duration, if it has one.
  Anomaly? durationOf(String workoutId) => _byDuration[workoutId];

  /// Every anomaly in [workoutId], its sets' and its duration's.
  Iterable<Anomaly> ofWorkout(String workoutId) => where((anomaly) => anomaly.workoutId == workoutId);

  /// The sets the user discarded: out of every count while the feature is on.
  UnmodifiableSetView<String> get discardedSets => UnmodifiableSetView(_discardedSets);

  /// The workouts whose duration the user discarded: they still count, with
  /// no time.
  UnmodifiableSetView<String> get discardedDurations => UnmodifiableSetView(_discardedDurations);

  var _bySet = const <String, Anomaly>{};
  var _byDuration = const <String, Anomaly>{};
  var _discardedSets = const <String>{};
  var _discardedDurations = const <String>{};

  void _take(List<Anomaly> anomalies) {
    _anomalies = anomalies;
    _bySet = {
      for (final anomaly in anomalies)
        if (anomaly.setId case final String id) id: anomaly,
    };
    _byDuration = {
      for (final anomaly in anomalies)
        if (anomaly.setId == null) anomaly.workoutId: anomaly,
    };
    _discardedSets = {
      for (final MapEntry(key: id, value: anomaly) in _bySet.entries)
        if (anomaly.status == .invalid) id,
    };
    _discardedDurations = {
      for (final MapEntry(key: id, value: anomaly) in _byDuration.entries)
        if (anomaly.status == .invalid) id,
    };
    notifyListeners();
  }

  /// The mirror, then what [pull] makes of the server: the decisions owed
  /// pushed, and its list read when the last read is a week old.
  Future<void> init() async {
    await read();
    await pull();
  }

  /// The mirror alone: what is flagged and what was discarded, as this device
  /// last knew it. A launch reads it at once, since totals leave discarded
  /// entries out from the first frame, and leaves [pull] for after its
  /// opening reads (#676).
  Future<void> read() async {
    final userId = this.userId;
    if (userId == null) return;
    try {
      _take(await _service.getAnomalies(userId));
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// Pushes the decisions owed, then reads the server's whole list if the last
  /// read that succeeded is [every] old or older (#820): a week on its own,
  /// [looking] where the list itself is on screen. A read that failed is no
  /// read, and the next call tries again. Quiet with the remote leg closed:
  /// an anonymous session has nothing on a server to be flagged.
  Future<void> pull({Duration every = relaxed}) {
    final running = _pulling;
    // one already in flight for this account that reads at least as readily
    // answers this too. Another account's is waited for, never joined: it
    // throws its own read away
    if (running != null && running.userId == userId && running.every <= every) return running.done;
    final turn = Object();
    final done = _after(running?.done, every, turn);
    _pulling = (done: done, every: every, userId: userId, turn: turn);
    return done;
  }

  /// [_pull] once [running] is over, as the pull whose [turn] this is.
  Future<void> _after(Future<void>? running, Duration every, Object turn) async {
    await running;
    try {
      await _pull(every);
    } finally {
      if (identical(_pulling?.turn, turn)) _pulling = null;
    }
  }

  Future<void> _pull(Duration every) async {
    final userId = this.userId;
    if (userId == null || !_remote.allowed) return;
    try {
      final owed = await _service.unsyncedAnomalies(userId);
      // a decision the server no longer has an entry for: only its list says
      // what else went with it, so it is read now, whenever it was last
      var forgotten = false;
      for (final each in owed) {
        // one the server fails on holds up neither the others nor the read
        try {
          forgotten = !await _push(each, userId) || forgotten;
        } catch (error, stacktrace) {
          onError?.call(error, stacktrace: stacktrace);
        }
      }
      if (!forgotten && !await _due(userId, every)) {
        if (owed.isEmpty) return;
        // what the server answered the decisions with, with no read to bring it
        final held = await _service.getAnomalies(userId);
        if (userId == this.userId) _take(held);
        return;
      }
      final read = <Anomaly>[];
      String? cursor;
      do {
        final page = await _remoteService.getAnomalies(userId: userId, cursor: cursor, limit: _page);
        read.addAll(page);
        cursor = page.hasMore ? page.lastOrNull?.id : null;
      } while (cursor != null);
      // the session changed hands while the list was on its way
      if (userId != this.userId) return;
      await _service.storeAnomalies(read, userId);
      await _service.storeAnomaliesReadAt(userId, _readAt());
      final held = await _service.getAnomalies(userId);
      // or while it was being kept (#719)
      if (userId == this.userId) _take(held);
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// Whether [userId]'s list is to be read: never read here, read [every] ago
  /// or longer, or read at a time this clock has yet to reach.
  Future<bool> _due(String userId, Duration every) async {
    final now = _now();
    return switch (await _service.anomaliesReadAt(userId)) {
      final DateTime at => at.isAfter(now) || now.difference(at) >= every,
      null => true,
    };
  }

  /// The time a read that just succeeded counts as made at: now, or early
  /// enough that the list is read again once the sweep has seen an entry
  /// changed here since ([entryChanged]).
  DateTime _readAt() {
    final now = _now();
    return switch (_recheckAt) {
      final DateTime recheck when now.isBefore(recheck) => recheck.subtract(relaxed),
      _ => now,
    };
  }

  /// When the list is due again whatever was read meanwhile, after a flagged
  /// entry was changed on this device.
  DateTime? _recheckAt;

  /// A workout was edited or deleted. If it holds a flagged entry, the list
  /// is read again a day on rather than a week: the nightly sweep drops a
  /// flag from an entry that was put right, and a set left out of the counts
  /// comes back with it. Until then the entry reads as it did.
  Future<void> entryChanged(String workoutId) async {
    final userId = this.userId;
    if (userId == null || ofWorkout(workoutId).isEmpty) return;
    try {
      final now = _now();
      _recheckAt = now.add(looking);
      // as though read six days ago: due once the sweep has run
      final soon = now.subtract(relaxed - looking);
      final at = await _service.anomaliesReadAt(userId);
      if (at == null || !at.isAfter(soon)) return;
      await _service.storeAnomaliesReadAt(userId, soon);
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// What the user made of [anomaly]: it stands ([AnomalyStatus.valid]), or it
  /// stays in the log and stops counting ([AnomalyStatus.invalid]). Written
  /// here at once, and on the server when it can be.
  Future<void> resolve(Anomaly anomaly, AnomalyStatus status) async {
    final userId = this.userId;
    if (userId == null || anomaly.status == status) return;
    try {
      await _service.resolveAnomaly(anomaly.id, status, at: _now());
      _take(await _service.getAnomalies(userId));
      if (!_remote.allowed) return;
      if (where((each) => each.id == anomaly.id).firstOrNull case final Anomaly owed) {
        // the server has no such entry any more: its list says so, read now
        if (!await _push(owed, userId)) await pull(every: .zero);
      }
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// Pushes one decision, and answers whether the server still had the entry
  /// it was taken on. One it forgot goes from here with the next whole read,
  /// which the caller asks for.
  Future<bool> _push(Anomaly owed, String userId) async {
    final answered = await _remoteService.resolveAnomaly(userId: userId, anomalyId: owed.id, status: owed.status);
    if (answered == null) return false;
    await _service.storeAnomaly(answered, userId);
    return true;
  }

  @override
  void onSignOut() {
    userId = null;
    _recheckAt = null;
    _take(const []);
  }
}

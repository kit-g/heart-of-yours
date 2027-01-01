import 'dart:async';

import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'coaching.dart' show CoachingStatus;
import 'device_keys.dart';
import 'remote.dart';
import 'sync_worker.dart';

/// What the server does with body entries (heart-of-yours#910,
/// heart-api#564): the app's view of three routes, which the app adapts `Api`
/// onto.
abstract interface class RemoteEntryService {
  /// A cursor from before a database move is the [ServerRefusal]
  /// `stale_cursor`.
  Future<SealedEntryChanges> getSealedEntries({String? since, int? limit});

  Future<SealedEntry> putSealedEntry(SealedEntry entry);

  /// Null once it is gone; the entry when a later change means it stands.
  Future<SealedEntry?> deleteSealedEntry(String id, {required DateTime at});
}

/// One stored entry: [pending] for a change or a removal the server hasn't
/// taken, [deleted] for one removed here.
typedef StoredEntry = ({SealedEntry entry, bool pending, bool deleted});

/// Where a device keeps body entries, so they show offline: ciphertext only,
/// as the server holds it.
abstract interface class LocalEntryService {
  Future<List<StoredEntry>> getSealedEntries(String userId);

  /// Adds, or replaces by id.
  Future<void> storeSealedEntries(String userId, Iterable<StoredEntry> entries);

  /// One page of the feed, and where the next starts, together. What waits to
  /// be sent stays, and so does what changed here after the page's word on it.
  Future<void> takeSealedEntries(
    String userId, {
    required Iterable<SealedEntry> entries,
    required Iterable<({String id, DateTime deletedAt})> removed,
    required String? cursor,
  });

  Future<String?> getSealedEntriesCursor(String userId);

  /// Forgets the feed's place, every row kept: the next read starts from the
  /// beginning.
  Future<void> forgetSealedEntriesCursor(String userId);

  /// After a whole read from the beginning: forgets what the server no longer
  /// has, all but [listed] and what waits to be sent.
  Future<void> keepListedSealedEntries(String userId, Set<String> listed);

  Future<void> deleteSealedEntry(String userId, String id);
}

/// What a body number is counted in, as stored: every value is kept in one
/// unit, and shown in the one the person reads.
enum BodyMeasure {
  /// Kilograms.
  mass,

  /// Centimetres.
  length,

  /// Kilocalories.
  energy,

  /// Grams.
  grams,

  /// Whatever a coach's own field says, as a plain number.
  count,
}

/// The numbers Heart knows by name. [value] is what an entry seals, and never
/// changes once shipped.
enum BodyMetric {
  bodyWeight('bodyWeight', .mass),
  waist('waist', .length),
  hips('hips', .length),
  chest('chest', .length),
  arm('arm', .length),
  thigh('thigh', .length),
  calf('calf', .length),
  neck('neck', .length),

  /// Eaten in a day.
  calories('calories', .energy),
  protein('protein', .grams),
  carbs('carbs', .grams),
  fat('fat', .grams),

  /// Spent in a day.
  activeEnergy('activeEnergy', .energy);

  final String value;
  final BodyMeasure measure;

  new(this.value, this.measure);

  static BodyMetric? tryParse(String value) => values.where((each) => each.value == value).firstOrNull;

  static const measurements = [waist, hips, chest, arm, thigh, calf, neck];
  static const nutrition = [calories, protein, carbs, fat];
}

/// What a value is a value of: a number Heart knows, or a coach's own field.
sealed class BodyField {
  const new();

  /// What an entry seals it as.
  String get key;

  BodyMeasure get measure;

  static BodyField? parse(Map<String, dynamic> fields) {
    return switch (fields) {
      {'f': final String key} when key.startsWith(CustomField._prefix) => switch (fields) {
        {'n': final String name} => CustomField(
          id: key.substring(CustomField._prefix.length),
          name: name,
          unit: switch (fields['u']) {
            final String unit when unit.isNotEmpty => unit,
            _ => null,
          },
        ),
        _ => null,
      },
      {'f': final String key} => switch (BodyMetric.tryParse(key)) {
        final BodyMetric metric => KnownField(metric),
        null => null,
      },
      _ => null,
    };
  }

  /// What an entry seals beside its value to say which field it is.
  Map<String, dynamic> toFields();
}

final class KnownField extends BodyField {
  final BodyMetric metric;

  const new(this.metric);

  @override
  String get key => metric.value;

  @override
  BodyMeasure get measure => metric.measure;

  @override
  Map<String, dynamic> toFields() => {'f': key};

  @override
  bool operator ==(Object other) => other is KnownField && other.metric == metric;

  @override
  int get hashCode => metric.hashCode;
}

/// A coach's own field, such as "steps a day": a name, a unit and a number.
/// Its [id] is the coach's, so the same field from two check-ins is one.
final class CustomField extends BodyField {
  static const _prefix = 'custom:';

  /// Whether [key] names a coach's own field, by its shape alone.
  static bool isKey(String key) => key.startsWith(_prefix);

  final String id;
  final String name;
  final String? unit;

  const new({required this.id, required this.name, this.unit});

  @override
  String get key => '$_prefix$id';

  @override
  BodyMeasure get measure => .count;

  @override
  Map<String, dynamic> toFields() => {'f': key, 'n': name, 'u': ?unit};

  @override
  bool operator ==(Object other) => other is CustomField && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// One number on one day.
class BodyValue {
  final String id;
  final BodyField field;

  /// A calendar day, local midnight.
  final DateTime day;

  /// In the field's stored unit ([BodyMeasure]).
  final double value;

  /// Changed here, and not yet on the server.
  final bool pending;

  final DateTime updatedAt;

  const new({
    required this.id,
    required this.field,
    required this.day,
    required this.value,
    required this.pending,
    required this.updatedAt,
  });
}

/// A number to reach, such as a weight or a waist, sealed as an entry of its
/// own: the target is a body value too.
class BodyGoal {
  final String id;
  final BodyField field;

  /// In the field's stored unit.
  final double target;

  /// The day to reach it by, if there is one.
  final DateTime? by;

  /// Where the way to it started: the value when it was first set, kept
  /// through every edit after. Null for a goal set before it was kept.
  final double? start;

  final DateTime updatedAt;

  const new({
    required this.id,
    required this.field,
    required this.target,
    this.by,
    this.start,
    required this.updatedAt,
  });
}

/// A calendar day as an entry seals it.
String bodyDay(DateTime day) {
  return '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';
}

DateTime? _parseDay(Object? day) {
  return switch (day) {
    final String day => switch (DateTime.tryParse(day)) {
      final DateTime parsed => DateTime(parsed.year, parsed.month, parsed.day),
      null => null,
    },
    _ => null,
  };
}

/// Body numbers (heart-of-yours#910): a weight, measurements, a day's food,
/// calories spent, and goals on them, logged by the person themself, with or
/// without a coach. End to end encrypted: each is sealed on this device under
/// keys only the account's own devices hold, kept here as that ciphertext,
/// and sent when the server can be reached, which stores what it can't open.
///
/// Health data under `docs/2026-09-05.health-data.md`: nothing here goes to
/// analytics, a log or a crash report, and a failure is reported by its type
/// alone ([onError] is the health reporter).
///
/// Opt-in (`Feature.body`). The data stays whole and synced whatever the
/// switch says: an off device still carries what another device wrote.
class Body with ChangeNotifier implements SignOutStateSentry {
  final RemoteEntryService _service;
  final LocalEntryService _local;
  final EntryCipher _cipher;
  final RemoteAccess _remote;
  final void Function(dynamic error, {dynamic stacktrace})? onError;
  final String Function() _newId;
  final DateTime Function() _now;

  new({
    required this._service,
    required this._local,
    required this._cipher,
    RemoteAccess? remote,
    this.onError,
    String Function()? newId,
    DateTime Function()? now,
    Listenable? keys,
    Duration? deadline,
    this._elapsed,
  }) : _remote = remote ?? RemoteAccess(),
       _newId = newId ?? uuidV7,
       _now = now ?? DateTime.now,
       _keysRunning = keys,
       _deadline = deadline ?? SyncWorker.defaultDeadline {
    _keys = _cipher.noteKeys.listen((_) => unawaited(_show()));
    _ran = _cipher.keysRunning;
    _keysRunning?.addListener(_keysChanged);
  }

  /// The device's keys, which start after a cold launch has read what is
  /// held here: once they run, what showed locked is opened again.
  final Listenable? _keysRunning;

  /// Whether the keys ran when last heard of: only their start opens again
  /// what showed locked, not every other news of them.
  late bool _ran;

  void _keysChanged() {
    final runs = _cipher.keysRunning;
    final started = runs && !_ran;
    _ran = runs;
    // whatever showed, or is showing still, opened without them: shown again
    // once that ends, as a show on its way may yet come back locked
    if (started && _userId != null) {
      unawaited(
        _showing.then((_) {
          // gone meanwhile: nobody left to show it to
          if (!_disposed) return _show();
        }),
      );
      // and what was parked for them goes, the keys' handing over first:
      // once Body loaded this session, as only Body on loads it
      if (_status != .idle) {
        _worker.wake();
        _queueShare();
        _owe();
      }
    }
  }

  var _disposed = false;

  @override
  void notifyListeners() {
    // a show or a save still on its way when Body went
    if (!_disposed) super.notifyListeners();
  }

  static Body of(BuildContext context) => Provider.of<Body>(context, listen: false);

  static Body watch(BuildContext context) => Provider.of<Body>(context, listen: true);

  /// The most an entry page asks for.
  static const _page = 500;

  late final StreamSubscription<void> _keys;

  String? _userId;

  String? get userId => _userId;

  set userId(String? value) {
    if (value == _userId) return;
    _forget();
    _userId = value;
  }

  CoachingStatus _status = .idle;

  CoachingStatus get status => _status;

  /// What this device holds, by id: ciphertext, as stored.
  final _stored = <String, StoredEntry>{};

  /// What each entry opened to, with the content it was opened from.
  final _opened = <String, (String, OpenedEntry)>{};

  var _values = <BodyField, List<BodyValue>>{};
  var _goals = <BodyField, BodyGoal>{};
  var _locked = 0;

  /// The entries each standing one outlived, by its id.
  var _shadowed = <String, List<String>>{};

  /// Which call to [_show] is the latest.
  var _shows = 0;

  /// Every server call of Body's entries, one at a time (#917): see
  /// docs/2026-12-29.body.md, "Entries on the wire".
  late final _worker = SyncWorker(
    deadline: _deadline,
    clock: _elapsed,
    onError: (error, {stacktrace}) => onError?.call(error, stacktrace: stacktrace),
  );

  /// How long a job of the worker may take ([SyncWorker.deadline]), and the
  /// worker's clock for its backoffs, when a test says.
  final Duration _deadline;
  final Duration Function()? _elapsed;

  Future<void>? _loading;

  /// Whether the account's other devices were handed the note keys since
  /// the last load: a change is sent only once they were, so they never
  /// hold one they can't open.
  var _shared = false;

  /// Entries the server refused for good since the app started: each waits
  /// here until it is changed again.
  final _refused = <String>{};

  var _asked = false;

  /// Every field with a value or a goal, in the order Heart lists them, a
  /// coach's own after: a coach's own field's goal outlives its last value,
  /// to be changed or removed.
  Iterable<BodyField> get fields {
    int order(BodyField field) => switch (field) {
      KnownField(:final metric) => metric.index,
      CustomField() => BodyMetric.values.length,
    };
    return {..._values.keys, ..._goals.keys}.toList()..sort((a, b) => order(a).compareTo(order(b)));
  }

  /// Whether what Body holds is all known: read, opened, and nothing locked.
  /// Only then is a field with nothing known to be gone.
  bool get settled => readDone && _locked == 0;

  /// Whether a read of what Body holds is over, failed too, and nothing is
  /// being shown: what is known is all that will be, for now.
  bool get readDone => (_status == .loaded || _status == .failed) && !_inShow;
  var _inShow = false;

  /// [field]'s values, earliest day first; the later change where a day has
  /// two.
  List<BodyValue> valuesOf(BodyField field) => _values[field] ?? const [];

  BodyValue? latest(BodyField field) => valuesOf(field).lastOrNull;

  /// The value before [latest], to say how it moved.
  BodyValue? previous(BodyField field) {
    final values = valuesOf(field);
    return values.length < 2 ? null : values[values.length - 2];
  }

  /// [field]'s last value from a day before [day]: what a number logged on
  /// [day] moved from.
  BodyValue? before(BodyField field, DateTime day) {
    final start = DateTime(day.year, day.month, day.day);
    return valuesOf(field).where((each) => each.day.isBefore(start)).lastOrNull;
  }

  /// [field]'s value on [day], if one was logged.
  BodyValue? on(BodyField field, DateTime day) {
    final key = bodyDay(day);
    return valuesOf(field).where((each) => bodyDay(each.day) == key).lastOrNull;
  }

  Iterable<BodyGoal> get goals => _goals.values;

  BodyGoal? goalOf(BodyField field) => _goals[field];

  /// How many entries wait for a key that hasn't reached this device.
  int get locked => _locked;

  /// Whether anything at all is logged here.
  bool get isEmpty => _values.isEmpty && _goals.isEmpty;

  /// Reads the entries: what this device holds first, then, after sending
  /// what waits here, what changed on the server.
  Future<void> load() {
    if (_loading case final Future<void> running) return running;
    late final Future<void> loading;
    loading = _load().whenComplete(() {
      if (identical(_loading, loading)) _loading = null;
    });
    return _loading = loading;
  }

  Future<void> _load() async {
    final userId = _userId;
    if (userId == null) return;
    _asked = false;
    await _loadHeld(userId);
    if (userId != _userId) return;
    if (!_remote.allowed) {
      _status = .loaded;
      notifyListeners();
      return;
    }
    _status = .loading;
    _shared = false;
    _shareSaid = false;
    notifyListeners();
    // what waits here goes first, then the feed: one job after another
    _worker.wake();
    _owe();
    final read = await _readFeed();
    if (userId != _userId) return;
    _status = read ? .loaded : .failed;
    await _show();
    // the account's other devices get the note keys once a load, a job of its
    // own for one with nothing to send
    _queueShare();
  }

  /// Queues a send for every entry that waits here.
  void _owe() {
    for (final each in _stored.values) {
      if (each.pending && !_refused.contains(each.entry.id)) _queue(each.entry.id);
    }
  }

  void _queue(String id) => unawaited(_worker.enqueue('send:$id', (session) => _sendJob(session, id), row: id));

  /// The feed, read from where this device stands. A read from the beginning
  /// (a first one, or after `stale_cursor`) that reaches the end also forgets
  /// what the server no longer lists: until then, every row stays, so a read
  /// cut short loses nothing.
  ///
  /// A page with entries this build can't read is taken, and the feed stops
  /// short of it: moving past would lose them, and a later build reads them.
  /// A job of a session that ended touches nothing: its walk is over, and
  /// the next session's is its own.
  Future<JobOutcome> _readFeedJob(SyncSession session) async {
    final userId = _userId;
    if (userId == null) return _walked();
    // the gate as the job runs, not as it was queued
    if (!_remote.allowed) return _walked();
    try {
      final cursor = await _local.getSealedEntriesCursor(userId);
      if (!session.current) return .done;
      // from the beginning: what the server lists, to forget the rest after
      final listed = _listed ??= switch (cursor) {
        null => {},
        String() => null,
      };
      final SealedEntryChanges page;
      try {
        page = await _answered(() => _service.getSealedEntries(since: cursor, limit: _page));
      } on ServerRefusal catch (refusal) {
        // a database moved: everything again, from the beginning
        if (refusal.code != 'stale_cursor' || cursor == null) rethrow;
        if (!session.current) return .done;
        await _local.forgetSealedEntriesCursor(userId);
        _listed = {};
        return _nextPage(session);
      }
      if (!session.current) return .done;
      final unread = page.unread.isNotEmpty;
      if (unread) onError?.call(const FormatException('unread_entries'));
      await _local.takeSealedEntries(
        userId,
        entries: page.entries,
        removed: page.deleted,
        cursor: switch (unread) {
          true => cursor,
          false => page.cursor ?? cursor,
        },
      );
      if (!session.current) return .done;
      final held = await _local.getSealedEntries(userId);
      // the session may have ended while the store was read
      if (!session.current) return .done;
      _adopt(held);
      listed?.addAll(page.entries.map((each) => each.id));
      if (unread) return _walked(read: true);
      // the next page, a job of its own behind what is queued: what a person
      // waits on never sits behind the whole walk
      if (page.hasMore && page.cursor != null) return _nextPage(session);
      // whole: what waits here stays too
      if (listed case final Set<String> listed) {
        // and what was sent since the walk began, which the server's pages,
        // read before it landed, may not list
        final waiting = {
          for (final each in _stored.values)
            if (each.pending) each.entry.id,
          ..._sentInWalk,
        };
        await _local.keepListedSealedEntries(userId, {...listed, ...waiting});
        if (!session.current) return .done;
        final held = await _local.getSealedEntries(userId);
        // the session may have ended while the store was read
        if (!session.current) return .done;
        _adopt(held);
      }
      return _walked(read: true);
    } catch (error, stacktrace) {
      if (!session.current) return .done;
      // no answer at all is no news: the walk ends quietly, read again on
      // the next resume
      if (_remote.failureOf(error) != .unanswered) onError?.call(error, stacktrace: stacktrace);
      return _walked();
    }
  }

  /// What the feed's walk has listed so far, when it began at the beginning.
  Set<String>? _listed;

  /// What was sent since the walk began: kept whatever its pages list.
  final _sentInWalk = <String>{};

  /// The walk of the feed on its way, page by page: what a load waits on.
  Completer<bool>? _walk;

  /// Queues the walk's next page behind what is queued now.
  JobOutcome _nextPage(SyncSession session) {
    if (session.current) _queuePage(fresh: true);
    return .done;
  }

  /// A page of the feed's walk queued: one a job, a read, behind what waits.
  /// Out of time, a read gives up ([OnDeadline.gives]): the walk ends unread,
  /// and what is held stays shown.
  void _queuePage({bool fresh = false}) {
    final walk = _walk;
    if (walk == null) return;
    _pagesOut[walk] = (_pagesOut[walk] ?? 0) + 1;
    unawaited(
      _worker.enqueue('feed', _readFeedJob, fresh: fresh, read: true, background: true).whenComplete(() {
        final left = (_pagesOut[walk] ?? 1) - 1;
        _pagesOut[walk] = left;
        // none of it left to run, as a drain or a deadline lets it go: the
        // walk is over
        if (left == 0 && identical(_walk, walk)) _walked();
      }),
    );
  }

  /// Each walk's pages queued or out.
  final _pagesOut = Expando<int>('pages out');

  /// The walk is over, [read] whole or not.
  JobOutcome _walked({bool read = false}) {
    _listed = null;
    _sentInWalk.clear();
    final walk = _walk;
    _walk = null;
    if (walk != null && !walk.isCompleted) walk.complete(read);
    return .done;
  }

  /// Reads the feed, page by page, each a job: whether it was read whole.
  Future<bool> _readFeed() {
    if (_walk case final Completer<bool> walk) return walk.future;
    final walk = _walk = Completer<bool>();
    _queuePage();
    return walk.future;
  }

  /// Reads again on coming back to the app, once anything was read.
  Future<void> resume() async {
    if (_status != .idle) await load();
  }

  Future<void> _loadHeld(String userId) async {
    if (_stored.isNotEmpty) return;
    try {
      final held = await _local.getSealedEntries(userId);
      if (userId != _userId || _stored.isNotEmpty) return;
      _replace(held);
      await _show();
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  void _replace(List<StoredEntry> entries) {
    _stored
      ..clear()
      ..addAll({for (final each in entries) each.entry.id: each});
  }

  /// What the store holds now, read after a page was taken; a change made
  /// here meanwhile, its store write still on its way, stays as it is here.
  void _adopt(List<StoredEntry> entries) {
    final waiting = [
      for (final each in _stored.values)
        if (each.pending) each,
    ];
    _replace(entries);
    for (final each in waiting) {
      _stored[each.entry.id] = each;
    }
  }

  /// Logs [value] of [field] on [day], in the field's stored unit: in place
  /// of what that day already says, or as a new entry. Kept here at once,
  /// sealed, and sent when the server can be reached.
  Future<void> log(BodyField field, DateTime day, double value) async {
    final id = on(field, day)?.id ?? _newId();
    // another device's entry for the same day, outlived: merged into this one
    final older = [...?_shadowed[id]];
    await _seal(id, {'k': 'value', ...field.toFields(), 'd': bodyDay(day), 'v': value});
    for (final each in older) {
      await _removeOne(each);
    }
  }

  /// Logs several values on [day] at once, as a check-in's form does.
  Future<void> logAll(DateTime day, Map<BodyField, double> values) async {
    for (final MapEntry(key: field, :value) in values.entries) {
      await log(field, day, value);
    }
  }

  /// Sets [field]'s goal, in place of the one it had.
  Future<void> setGoal(BodyField field, double target, {DateTime? by}) async {
    final standing = goalOf(field);
    final id = standing?.id ?? _newId();
    final older = [...?_shadowed[id]];
    // where the way to it starts: kept from the first setting on while the
    // way stays the same (the target unchanged, or where it stands now and
    // where it started on the same side of the new one); otherwise from
    // where it stands now
    final now = latest(field)?.value;
    final start = switch (standing) {
      null => now,
      final BodyGoal goal => switch ((startOf(goal), now)) {
        (final double kept, _) when goal.target == target => kept,
        (final double kept, final double now) when (kept - target).sign == (now - target).sign => kept,
        (_, final double now) => now,
        (final double? kept, null) => kept,
      },
    };
    await _seal(id, {
      'k': 'goal',
      ...field.toFields(),
      't': target,
      if (by != null) 'by': bodyDay(by),
      's': ?start,
    });
    for (final each in older) {
      await _removeOne(each);
    }
  }

  /// Where the way to [goal] started: as kept with it when first set; for a
  /// goal that never kept one, the last value from before the day it was set,
  /// so a value logged that day or after never moves it, or the first one
  /// when none is older.
  double? startOf(BodyGoal goal) {
    if (goal.start case final double start) return start;
    final values = valuesOf(goal.field);
    final set = goal.updatedAt.toLocal();
    final day = DateTime(set.year, set.month, set.day);
    return (values.where((each) => each.day.isBefore(day)).lastOrNull ?? values.firstOrNull)?.value;
  }

  Future<void> removeGoal(BodyField field) async {
    if (goalOf(field) case final BodyGoal goal) await remove(goal.id);
  }

  Future<void> _seal(String id, Map<String, dynamic> fields) async {
    final userId = _userId;
    if (userId == null) throw StateError('no account');
    final made = _cipher.noteKeysMade;
    final content = await _cipher.sealEntry(id, fields);
    // sealed under a note key just made: the account's other devices are
    // handed the keys again before it goes; once a load otherwise
    if (_cipher.noteKeysMade != made) _shared = false;
    if (userId != _userId) return;
    final entry = SealedEntry(id: id, content: content, updatedAt: _now().toUtc());
    // here at once: in memory, then the store, in the order they were made
    final stored = (entry: entry, pending: true, deleted: false);
    await _held(userId, id, stored, opened: (content, ReadEntry(fields)));
  }

  /// Removes the entry [id], and any older one of the same day or goal it
  /// outlived: gone from here at once, and from the server when it can be
  /// reached.
  Future<void> remove(String id) async {
    for (final each in [id, ...?_shadowed[id]]) {
      await _removeOne(each);
    }
  }

  Future<void> _removeOne(String id) async {
    final userId = _userId;
    if (userId == null) return;
    final stored = _stored[id];
    if (stored == null) return;
    final removing = (
      entry: SealedEntry(id: id, content: stored.entry.content, updatedAt: _now().toUtc()),
      pending: true,
      deleted: true,
    );
    await _held(userId, id, removing);
  }

  /// Holds [stored] as [id], in memory and then the store, and queues its
  /// send. A store that fails takes back what memory held, and throws: the
  /// change wasn't kept, so it is neither shown nor sent.
  Future<void> _held(String userId, String id, StoredEntry stored, {(String, OpenedEntry)? opened}) async {
    final (before, openedBefore, wasRefused) = (_stored[id], _opened[id], _refused.contains(id));
    _stored[id] = stored;
    _refused.remove(id);
    if (opened != null) _opened[id] = opened;
    _keeping.add(id);
    final session = _worker.session;
    try {
      await _local.storeSealedEntries(userId, [stored]);
      // the session ended meanwhile: kept on the device, owed to the next
      if (!session.current) return;
      if (identical(_stored[id], stored)) _keeping.remove(id);
    } catch (_) {
      if (!session.current) rethrow;
      if (identical(_stored[id], stored)) _keeping.remove(id);
      // taken back, unless something newer was held meanwhile
      if (identical(_stored[id], stored)) {
        switch (before) {
          case final StoredEntry before:
            _stored[id] = before;
          case null:
            _stored.remove(id);
        }
        switch (openedBefore) {
          case final (String, OpenedEntry) opened:
            _opened[id] = opened;
          case null:
            _opened.remove(id);
        }
        if (wasRefused) _refused.add(id);
        // the one put back is still owed: its send, let go while this one's
        // keeping was on its way, goes again
        if (before case StoredEntry(pending: true) when !wasRefused) _queue(id);
      }
      await _show();
      rethrow;
    }
    await _show();
    _written(id);
  }

  /// [request], and whether the server answered it: an answer, a refusal
  /// too, tells the worker the network is there ([SyncWorker.heard]); no
  /// answer at all (a failed connection, a timeout) says nothing.
  Future<T> _answered<T>(Future<T> Function() request) async {
    try {
      final answer = await request();
      _worker.heard();
      return answer;
    } catch (error) {
      // a refusal, a server's own failure: answered. Nothing at all, or a
      // deadline run out: not
      final answered = switch (_remote.failureOf(error)) {
        .answered || .gone => true,
        .transient => error is! TimeoutException,
        .unanswered => false,
      };
      if (answered) _worker.heard();
      rethrow;
    }
  }

  /// The entries whose keeping is on its way: not yet kept, so not yet sent.
  final _keeping = <String>{};

  /// [id] written here: its send queued afresh, and a worker stopped offline
  /// woken, as a write is news the person is about.
  void _written(String id) {
    _worker.wake();
    unawaited(_worker.enqueue('send:$id', (session) => _sendJob(session, id), row: id, fresh: true));
  }

  /// Sends what waits here, and completes once nothing more can go now.
  Future<void> flush() {
    if (_userId == null || !_remote.allowed) return Future.value();
    _worker.wake();
    _owe();
    return _worker.settled;
  }

  /// Sends [id] as it is here when the job starts: its change, or its
  /// removal; nothing, if it no longer waits.
  Future<JobOutcome> _sendJob(SyncSession session, String id) async {
    final userId = _userId;
    if (userId == null) return .done;
    if (!_remote.allowed) return .offline;
    final first = _stored[id];
    if (first == null || !first.pending || _refused.contains(id)) return .done;
    // its keeping on its way: what was written isn't kept yet, and its
    // keeping queues it again
    if (_keeping.contains(id)) return .done;
    var sent = first.entry;
    try {
      if (!first.deleted) {
        // the account's other devices read what goes up only with the key
        if (!_cipher.keysRunning) return .parked;
        // once a load, before the first change goes: one sent before the
        // other devices hold the key would show them locked. The handing
        // over is its own job, which queues this one again once it went
        if (!_shared) {
          _queueShare();
          return .parked;
        }
      }
      // as it is now, after the keys' await
      final held = _stored[id];
      if (held == null || !held.pending || _refused.contains(id) || _keeping.contains(id)) return .done;
      sent = held.entry;
      switch (held.deleted) {
        case true:
          await _sendRemoval(session, userId, sent);
        case false:
          await _send(session, userId, sent);
      }
      return .done;
    } catch (error, stacktrace) {
      if (!session.current) return .done;
      if (error is ServerRefusal && error.code == 'entry_removed') {
        // removed on another device after this change was made: gone, unless
        // it was changed here again while this one travelled
        await _drop(userId, sent);
        return .done;
      }
      switch (_remote.failureOf(error)) {
        // out of reach, or later: no news, the worker tries again
        case .unanswered:
          return .offline;
        case .transient:
          return .later;
        case .gone || .answered:
          // refused for good: said, and it waits here until changed again
          onError?.call(error, stacktrace: stacktrace);
          _refused.add(id);
          return .done;
      }
    } finally {
      if (session.current) await _show();
    }
  }

  Future<void> _send(SyncSession session, String userId, SealedEntry entry) async {
    final saved = await _answered(() => _service.putSealedEntry(entry));
    if (!session.current) return;
    final current = _stored[entry.id];
    // changed again, or removed, while this one travelled: that goes next
    if (current == null || current.deleted || current.entry.content != entry.content) return;
    final sent = (entry: saved, pending: false, deleted: false);
    _stored[entry.id] = sent;
    if (_walk != null) _sentInWalk.add(entry.id);
    await _keep(() => _local.storeSealedEntries(userId, [sent]));
  }

  Future<void> _sendRemoval(SyncSession session, String userId, SealedEntry entry) async {
    final SealedEntry? stands;
    try {
      stands = await _answered(() => _service.deleteSealedEntry(entry.id, at: entry.updatedAt));
    } catch (error) {
      // the server no longer has it: gone either way
      if (!_remote.isGone(error)) rethrow;
      if (session.current) await _drop(userId, entry);
      return;
    }
    if (!session.current) return;
    // written again while the removal travelled: that goes next
    if (_stored[entry.id] case (pending: _, deleted: true, entry: final held) when held.content == entry.content) {
      switch (stands) {
        // changed later on another device: that change stands
        case final SealedEntry later:
          final kept = (entry: later, pending: false, deleted: false);
          _stored[entry.id] = kept;
          await _keep(() => _local.storeSealedEntries(userId, [kept]));
        case null:
          _stored.remove(entry.id);
          _opened.remove(entry.id);
          await _keep(() => _local.deleteSealedEntry(userId, entry.id));
      }
    }
  }

  /// Forgets [entry], while what is held of it is still what was sent.
  Future<void> _drop(String userId, SealedEntry entry) async {
    if (_stored[entry.id]?.entry.content != entry.content) return;
    _stored.remove(entry.id);
    _opened.remove(entry.id);
    await _keep(() => _local.deleteSealedEntry(userId, entry.id));
  }

  /// Keeps on the device what the server already took: a write that fails
  /// is said, never taken for the server being out of reach, and what the
  /// server holds stands in memory either way.
  Future<void> _keep(Future<void> Function() write) async {
    try {
      await write();
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  /// The note keys' handing over, as a job: once a load until it goes; it
  /// waits for the keys to run, and the keys' start queues it again.
  Future<JobOutcome> _shareJob(SyncSession session) async {
    if (_shared || _userId == null) return .done;
    if (!_remote.allowed) return .offline;
    if (!_cipher.keysRunning) return .parked;
    final failed = await _shareKeys(session);
    if (failed != null) return failed;
    // what waited on it goes
    if (session.current) _owe();
    return .done;
  }

  void _queueShare() => unawaited(_worker.enqueue('share', _shareJob, row: 'share'));

  /// Hands the note keys to the account's other devices: null once it went,
  /// else what its failure comes to, out of reach no news and only a refusal
  /// said.
  Future<JobOutcome?> _shareKeys(SyncSession session) async {
    try {
      await _answered(_cipher.shareNoteKeys);
      if (session.current) _shared = true;
      return null;
    } catch (error, stacktrace) {
      if (!session.current) return .done;
      // this device's own: its keys, its vault, its store, never the network
      final here = error is KeyFailure || error is KeyMismatch || error is StateError || error is Error;
      return switch ((here, _remote.failureOf(error))) {
        (false, .unanswered) => .offline,
        (false, .transient) => .later,
        _ => () {
          // said once a load, however many tries and sends it holds back
          if (!_shareSaid) onError?.call(error, stacktrace: stacktrace);
          _shareSaid = true;
          return JobOutcome.later;
        }(),
      };
    }
  }

  /// Whether a failure of the keys' handing over was said this load.
  var _shareSaid = false;

  /// The show on its way, if one is: what the keys' start waits for.
  Future<void> _showing = Future.value();

  /// Opens what changed since it was last opened, and shows every value and
  /// goal but the removed. Calls overlap (a key arriving, a send, a read):
  /// only the latest to start shows what it found, from what is stored once
  /// its opening is done, so an older one never puts back a stale copy.
  Future<void> _show() {
    _inShow = true;
    final showing = _showOnce();
    late final Future<void> settled;
    settled = showing.then((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_showing, settled)) _inShow = false;
    });
    _showing = settled;
    return showing;
  }

  Future<void> _showOnce() async {
    final userId = _userId;
    final generation = ++_shows;
    final unopened = [
      for (final each in _stored.values)
        if (!each.deleted && _opened[each.entry.id]?.$1 != each.entry.content) each.entry,
    ];
    if (unopened.isNotEmpty) {
      try {
        final opened = await _cipher.openEntries(unopened);
        if (userId != _userId) return;
        // kept whoever shows: a key is a key
        for (final (index, entry) in unopened.indexed.where((each) => opened[each.$1] is! LockedEntry)) {
          _opened[entry.id] = (entry.content, opened[index]);
        }
      } catch (error, stacktrace) {
        onError?.call(error, stacktrace: stacktrace);
      }
    }
    if (generation != _shows || userId != _userId) return;
    final readings = [
      for (final (:entry, :pending, :deleted) in _stored.values)
        if (!deleted)
          (
            entry: entry,
            pending: pending,
            opened: switch (_opened[entry.id]) {
              (final String content, final OpenedEntry opened) when content == entry.content => opened,
              _ => const LockedEntry(),
            },
          ),
    ];
    // the latest change first: of two for one day, or one goal, it stands
    final read = [
      for (final (:entry, :pending, :opened) in readings)
        if (opened case ReadEntry(:final fields))
          if (BodyField.parse(fields) case final BodyField field)
            (id: entry.id, at: entry.updatedAt, pending: pending, field: field, fields: fields),
    ]..sort((a, b) => b.at.compareTo(a.at));
    final days = _groups(
      [
        for (final (:id, :at, :pending, :field, :fields) in read)
          if ((fields, _parseDay(fields['d'])) case ({'k': 'value', 'v': final num value}, final DateTime day))
            BodyValue(id: id, field: field, day: day, value: value.toDouble(), pending: pending, updatedAt: at),
      ],
      (BodyValue each) => (each.field, bodyDay(each.day)),
    );
    final goals = _groups(
      [
        for (final (:id, :at, pending: _, :field, :fields) in read)
          if (fields case {'k': 'goal', 't': final num target})
            BodyGoal(
              id: id,
              field: field,
              target: target.toDouble(),
              by: _parseDay(fields['by']),
              start: switch (fields['s']) {
                final num start => start.toDouble(),
                _ => null,
              },
              updatedAt: at,
            ),
      ],
      (BodyGoal each) => each.field,
    );
    int order(BodyField field) => switch (field) {
      KnownField(:final metric) => metric.index,
      CustomField() => BodyMetric.values.length,
    };
    final standing = [for (final each in days.values) each.first];
    final fields = {for (final each in standing) each.field}.toList()..sort((a, b) => order(a).compareTo(order(b)));
    _values = {
      for (final field in fields)
        field: [
          for (final each in standing)
            if (each.field == field) each,
        ]..sort((a, b) => a.day.compareTo(b.day)),
    };
    _goals = {for (final MapEntry(key: field, value: each) in goals.entries) field: each.first};
    // what each standing entry outlived: merged into it when it is written,
    // and gone with it when it is removed
    _shadowed = {
      for (final group in days.values)
        if (group.length > 1) group.first.id: [for (final each in group.skip(1)) each.id],
      for (final group in goals.values)
        if (group.length > 1) group.first.id: [for (final each in group.skip(1)) each.id],
    };
    _locked = readings.where((each) => each.opened is LockedEntry).length;
    notifyListeners();
    // a kind a later build knows is kept, sent on untouched, and not shown
    if (_locked > 0 && !_asked && _remote.allowed) {
      _asked = true;
      unawaited(_receive());
    }
  }

  /// [items] by [key], each group in the order [items] came in.
  static Map<K, List<T>> _groups<T, K>(List<T> items, K Function(T) key) {
    return items.fold(
      {},
      (groups, each) => groups..update(key(each), (group) => group..add(each), ifAbsent: () => [each]),
    );
  }

  Future<void> _receive() async {
    try {
      await _cipher.receive();
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
  }

  void _forget() {
    // the session's worker drained: what it had queued stays owed, on the
    // device, for the next load of that account
    _worker.drain();
    _stored.clear();
    _opened.clear();
    _refused.clear();
    _loading = null;
    _shared = false;
    _keeping.clear();
    // a walk of the session that ended is over
    _walked();
    _values = {};
    _goals = {};
    _locked = 0;
    _shadowed = {};
    _status = .idle;
  }

  @override
  void onSignOut() {
    _forget();
    _userId = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _keysRunning?.removeListener(_keysChanged);
    _keys.cancel();
    _forget();
    _worker.dispose();
    super.dispose();
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

import 'test_utils.dart';

/// One person, one device, a slow and flaky network (#910): random runs of
/// what they do with their body numbers (log a day, log it again, remove it,
/// set a goal, relaunch, lose and find the network) against the real [Body]
/// and its worker, a server in memory and a store that outlives a relaunch.
/// After each run, the server, the device and its store hold the user's last
/// word on every day and goal; no entry's writes reached the server out of
/// order; nothing removed came back; nothing was left unsent; and nothing
/// the screen waits on hung.
///
/// The seeds below run in CI. `SEEDS=5000` (and `FROM=`) runs a long local
/// sweep; a seed it fails on becomes one of the fixed seeds.
void main() {
  // and the seeds a long run failed on, each named for what it found
  final fixed = [
    ...List<int>.generate(40, (index) => index + 1),
  ];
  final sweep = int.tryParse(Platform.environment['SEEDS'] ?? '');
  final from = int.tryParse(Platform.environment['FROM'] ?? '') ?? 1000;
  final seeds = switch (sweep) {
    final int count => List<int>.generate(count, (index) => from + index),
    null => fixed,
  };

  for (final seed in seeds) {
    test('seed $seed', () => _Run(seed).play());
  }
}

const _me = 'u1';
const _fields = [KnownField(.bodyWeight), KnownField(.waist)];
final _days = [DateTime(2026, 12, 28), DateTime(2026, 12, 29), DateTime(2026, 12, 30)];

/// How the network answers one request.
enum _Answer { fast, slow, lost, failing }

class _Run {
  new(this.seed) : random = Random(seed);

  final int seed;
  final Random random;
  final log = <String>[];

  late final _Server server = _Server(random, log);
  final store = _Store();
  final cipher = _Cipher();
  late Body body;
  late FakeAsync clock;

  /// The user's last word on each day of each field, its value the version
  /// it was written as; null where it was removed.
  final days = <(BodyField, String), double?>{};

  /// The user's last goal on each field.
  final goals = <BodyField, double>{};

  var version = 0;
  var ids = 0;
  var ticks = 0;

  void play() {
    fakeAsync((async) {
      clock = async;
      launch();
      final steps = 8 + random.nextInt(25);
      for (var step = 0; step < steps; step++) {
        act();
        async.elapse(Duration(seconds: random.nextInt(40)));
      }
      // back online, and left to settle
      server.offline = false;
      server.calm = true;
      log.add('online, calm');
      if (random.nextBool()) relaunch();
      for (var round = 0; round < 4; round++) {
        unawaited(body.flush());
        async.elapse(const Duration(minutes: 10));
      }
      // a read of the server's word, as the next launch's
      awaited('a load', body.load(), within: const Duration(minutes: 10));
      check();
      body.dispose();
    });
  }

  void launch() {
    body = Body(
      service: server,
      local: store,
      cipher: cipher,
      remote: RemoteAccess(hasToken: () => true, failures: testFailures)..account = true,
      onError: (_, {stacktrace}) {},
      newId: () => 'e${ids++}',
      // the device's clock, every write later than the one before
      now: () => DateTime.utc(2027).add(clock.elapsed).add(Duration(microseconds: ticks++)),
      elapsed: () => clock.elapsed,
    )..userId = _me;
    // the page shows what is held at once and reads behind it: nothing on
    // screen waits on this
    unawaited(body.load());
  }

  void relaunch() {
    log.add('relaunch');
    // the app killed: what it had out was read by the server by now, or
    // never will be
    server.cut();
    body.dispose();
    launch();
  }

  /// [future], the device's own answer: [within] it, or the screen hangs.
  void awaited(String what, Future<Object?> future, {required Duration within}) {
    var done = false;
    unawaited(future.then((_) => done = true, onError: (Object error) => done = true));
    clock.elapse(within);
    if (!done) fail('seed $seed: $what never answered within $within\n${log.join('\n')}');
  }

  void act() {
    final field = _fields[random.nextInt(_fields.length)];
    final day = _days[random.nextInt(_days.length)];
    switch (random.nextInt(100)) {
      case < 40:
        final value = (++version).toDouble();
        days[(field, bodyDay(day))] = value;
        log.add('log ${field.key} ${bodyDay(day)} v$version');
        awaited('a log', body.log(field, day, value), within: const Duration(seconds: 1));
      case < 55:
        final held = body.on(field, day);
        if (held == null) return;
        days[(field, bodyDay(day))] = null;
        log.add('remove ${field.key} ${bodyDay(day)} (${held.id})');
        awaited('a removal', body.remove(held.id), within: const Duration(seconds: 1));
      case < 65:
        final target = (++version).toDouble();
        goals[field] = target;
        log.add('goal ${field.key} v$version');
        awaited('a goal', body.setGoal(field, target), within: const Duration(seconds: 1));
      case < 78:
        server.offline = !server.offline;
        log.add(server.offline ? 'offline' : 'online');
        if (!server.offline) unawaited(body.flush());
      case < 86:
        relaunch();
      case _:
        log.add('resume');
        unawaited(body.resume());
    }
  }

  void check() {
    String why(String what) => [
      'seed $seed: $what',
      ...log,
      '-- server',
      ...server.events,
      '-- store',
      for (final each in store.entries.values)
        '${each.entry.id} ${_Cipher.read(each.entry.content)} pending ${each.pending} deleted ${each.deleted}',
    ].join('\n');
    expect(server.disorder, isEmpty, reason: why("an entry's writes reached the server out of order"));
    expect(server.cameBack, isEmpty, reason: why('a removal came back'));
    for (final MapEntry(key: (field, day), :value) in days.entries) {
      final there = [
        for (final row in server.live)
          if (_Cipher.read(row.content) case {'k': 'value', 'f': final f, 'd': final d} when f == field.key && d == day)
            _Cipher.read(row.content)['v'],
      ];
      final here = body.on(field, DateTime.parse(day))?.value;
      final kept = [
        for (final each in store.entries.values)
          if (!each.deleted)
            if (_Cipher.read(each.entry.content) case {'k': 'value', 'f': final f, 'd': final d}
                when f == field.key && d == day)
              each,
      ];
      switch (value) {
        case null:
          expect(there, isEmpty, reason: why('${field.key} $day removed, still on the server'));
          expect(here, isNull, reason: why('${field.key} $day removed, still on the device'));
          expect(kept, isEmpty, reason: why('${field.key} $day removed, still in the store'));
        case final double value:
          expect(there, [value], reason: why("the server lacks ${field.key} $day's last value"));
          expect(here, value, reason: why("the device lacks ${field.key} $day's last value"));
          expect(
            [for (final each in kept) _Cipher.read(each.entry.content)['v']],
            [value],
            reason: why("the store lacks ${field.key} $day's last value"),
          );
          expect(kept.single.pending, isFalse, reason: why('${field.key} $day left unsent'));
      }
    }
    for (final MapEntry(key: field, value: target) in goals.entries) {
      final there = [
        for (final row in server.live)
          if (_Cipher.read(row.content) case {'k': 'goal', 'f': final f} when f == field.key)
            _Cipher.read(row.content)['t'],
      ];
      expect(there, [target], reason: why("the server lacks ${field.key}'s last goal"));
      expect(body.goalOf(field)?.target, target, reason: why("the device lacks ${field.key}'s last goal"));
    }
    expect(
      store.entries.values.where((each) => each.pending),
      isEmpty,
      reason: why('something left unsent'),
    );
  }
}

/// The server, in memory, as heart-api keeps sealed entries: the later
/// change of an entry wins, a removal is kept as a tombstone, and the feed
/// lists what changed since a cursor. Behind a network that answers fast,
/// slowly (past the worker's deadline), not at all (the HTTP layer's
/// timeout, the request read or not), or with a failure.
class _Server implements RemoteEntryService {
  new(this.random, this.log);

  final Random random;
  final List<String> log;
  final events = <String>[];
  final disorder = <String>[];
  final cameBack = <String>[];

  /// Each entry as the server holds it, removed or not, and the change it
  /// last took, for the feed.
  final _rows = <String, ({SealedEntry entry, bool removed, int change})>{};
  var _changes = 0;

  Iterable<SealedEntry> get live => [
    for (final row in _rows.values)
      if (!row.removed) row.entry,
  ];

  bool offline = false;

  /// Every request answered at once: the network back for good.
  bool calm = false;

  _Answer _pick() {
    if (calm) return .fast;
    return switch (random.nextInt(100)) {
      < 55 => .fast,
      < 75 => .slow,
      < 88 => .lost,
      _ => .failing,
    };
  }

  final _out = <void Function(bool read)>{};

  /// The app killed: each request out was read by the server, or is lost.
  void cut() {
    for (final settle in [..._out]) {
      settle(random.nextBool());
    }
  }

  Future<T> _request<T>(String what, T Function() apply) async {
    if (offline) throw Exception('Connection failed');
    final answer = _pick();
    if (answer == .fast) return apply();
    if (answer == .failing) {
      events.add('$what: 503');
      throw const ServerFailed(503);
    }
    final read = answer == .slow || random.nextBool();
    T? result;
    Object? failure;
    var settled = false;
    void settle(bool reads) {
      if (settled) return;
      settled = true;
      _out.remove(settle);
      if (!reads) return;
      try {
        result = apply();
      } catch (error) {
        failure = error;
      }
    }

    _out.add(settle);
    switch (answer) {
      case .slow:
        await Future<void>.delayed(Duration(seconds: 31 + random.nextInt(25)));
        final cut = settled;
        settle(true);
        if (cut) throw Exception('Connection closed');
        if (failure case final Object error) throw error;
        return result as T;
      case _:
        await Future<void>.delayed(Duration(seconds: random.nextInt(55)));
        settle(read);
        await Future<void>.delayed(const Duration(seconds: 5));
        events.add('$what: lost (${read ? 'read' : 'unread'})');
        throw TimeoutException('aborted');
    }
  }

  /// The version a write carries: its value, or its goal's target.
  static double? _versionOf(String content) => switch (_Cipher.read(content)) {
    {'v': final num v} => v.toDouble(),
    {'t': final num t} => t.toDouble(),
    _ => null,
  };

  /// Each entry's last version applied, and when.
  final _applied = <String, ({double? version, DateTime at})>{};

  void _order(String how, String id, double? version, DateTime at) {
    if (_applied[id] case (:final version?, at: final then) when at.isBefore(then)) {
      disorder.add('$how $id (at $at) after ${version.toString()} (at $then)');
    }
    if (!(_applied[id]?.at.isAfter(at) ?? false)) _applied[id] = (version: version, at: at);
  }

  @override
  Future<SealedEntry> putSealedEntry(SealedEntry entry) {
    return _request('put ${entry.id} ${_Cipher.read(entry.content)}', () {
      final held = _rows[entry.id];
      _order('put', entry.id, _versionOf(entry.content), entry.updatedAt);
      // a later change of it stands
      if (held != null && held.entry.updatedAt.isAfter(entry.updatedAt)) {
        if (held.removed) throw refusedAs({'code': 'entry_removed'}, status: 409);
        events.add('put ${entry.id}: kept the later one');
        return held.entry;
      }
      if (held?.removed ?? false) cameBack.add('put ${entry.id} after its removal');
      _rows[entry.id] = (entry: entry, removed: false, change: ++_changes);
      events.add('put ${entry.id} ${_Cipher.read(entry.content)}');
      return entry;
    });
  }

  @override
  Future<SealedEntry?> deleteSealedEntry(String id, {required DateTime at}) {
    return _request('delete $id', () {
      final held = _rows[id];
      if (held == null || held.removed) throw refusedAs({'code': 'not_found'}, status: 404);
      _order('delete', id, null, at);
      // changed later: that change stands
      if (held.entry.updatedAt.isAfter(at)) {
        events.add('delete $id: kept the later one');
        return held.entry;
      }
      _rows[id] = (
        entry: SealedEntry(id: id, content: held.entry.content, updatedAt: at),
        removed: true,
        change: ++_changes,
      );
      events.add('delete $id');
      return null;
    });
  }

  @override
  Future<SealedEntryChanges> getSealedEntries({String? since, int? limit}) {
    return _request('feed since $since', () {
      final from = int.tryParse(since ?? '') ?? 0;
      final changed = [
        for (final row in _rows.values)
          if (row.change > from) row,
      ]..sort((a, b) => a.change.compareTo(b.change));
      final page = changed.take(limit ?? 100).toList();
      return SealedEntryChanges(
        entries: [
          for (final row in page)
            if (!row.removed) row.entry,
        ],
        unread: const [],
        deleted: [
          for (final row in page)
            if (row.removed) (id: row.entry.id, deletedAt: row.entry.updatedAt),
        ],
        cursor: '${page.isEmpty ? from : page.last.change}',
        hasMore: page.length < changed.length,
      );
    });
  }
}

/// The device's store, which outlives a relaunch.
class _Store implements LocalEntryService {
  final entries = <String, StoredEntry>{};
  String? cursor;

  @override
  Future<List<StoredEntry>> getSealedEntries(String userId) async => [...entries.values];

  @override
  Future<void> storeSealedEntries(String userId, Iterable<StoredEntry> stored) async {
    for (final each in stored) {
      entries[each.entry.id] = each;
    }
  }

  @override
  Future<void> takeSealedEntries(
    String userId, {
    required Iterable<SealedEntry> entries,
    required Iterable<({String id, DateTime deletedAt})> removed,
    required String? cursor,
  }) async {
    bool stays(String id, DateTime at) => switch (this.entries[id]) {
      (entry: final here, pending: false, deleted: _) => here.updatedAt.isAfter(at),
      (entry: _, pending: true, deleted: _) => true,
      null => false,
    };
    for (final (:id, :deletedAt) in removed) {
      if (!stays(id, deletedAt)) this.entries.remove(id);
    }
    for (final entry in entries) {
      if (!stays(entry.id, entry.updatedAt)) this.entries[entry.id] = (entry: entry, pending: false, deleted: false);
    }
    this.cursor = cursor;
  }

  @override
  Future<String?> getSealedEntriesCursor(String userId) async => cursor;

  @override
  Future<void> forgetSealedEntriesCursor(String userId) async => cursor = null;

  @override
  Future<void> keepListedSealedEntries(String userId, Set<String> listed) async {
    entries.removeWhere((id, each) => !each.pending && !listed.contains(id));
  }

  @override
  Future<void> deleteSealedEntry(String userId, String id) async => entries.remove(id);
}

/// Keys that seal what they're given as it is, readably: the run is about
/// the network, not the cipher.
class _Cipher with ChangeNotifier implements EntryCipher {
  static String _seal(String id, Map<String, dynamic> fields) =>
      'sealed:$id:${base64.encode(utf8.encode(jsonEncode(fields)))}';

  static Map<String, dynamic> read(String content) => switch (content.split(':')) {
    ['sealed', _, final String body] => jsonDecode(utf8.decode(base64.decode(body))) as Map<String, dynamic>,
    _ => const {},
  };

  @override
  bool get keysRunning => true;

  @override
  int get noteKeysMade => 1;

  @override
  Stream<void> get noteKeys => const Stream.empty();

  @override
  Future<String> sealEntry(String entryId, Map<String, dynamic> fields) async => _seal(entryId, fields);

  @override
  Future<List<OpenedEntry>> openEntries(List<SealedEntry> entries) async => [
    for (final entry in entries) ReadEntry(read(entry.content)),
  ];

  @override
  Future<void> shareNoteKeys() async {}

  @override
  Future<void> receive() async {}
}

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

import 'test_utils.dart';

/// One person, one device, a slow and flaky network (#910): random runs of
/// what they do with check-ins against the real [CheckIns] and its worker, a
/// server in memory and a store that outlives a relaunch. A client sends
/// check-ins, takes them back and chooses reminders; a coach sets a
/// schedule, changes it and stops it; both lose and find the network and
/// relaunch. After each run the server, the device and its store hold the
/// person's last word; no row's writes reached the server out of order;
/// nothing taken back or stopped came back; nothing was left unsent; and
/// nothing the screen waits on hung.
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
    test('seed $seed, as a client', () => _Run(seed, coaching: false).play());
    test('seed $seed, as a coach', () => _Run(seed, coaching: true).play());
  }
}

const _connection = 'c1';
const _weight = KnownField(.bodyWeight);
const _waist = KnownField(.waist);

/// How the network answers one request.
enum _Answer { fast, slow, lost, failing }

class _Run {
  new(this.seed, {required this.coaching}) : random = Random(seed);

  final int seed;

  /// The person a coach, setting the schedule; otherwise its client.
  final bool coaching;
  final Random random;
  final log = <String>[];

  late final _Server server = _Server(random);
  final store = _Store();
  late CheckIns checkIns;
  late FakeAsync clock;

  String get me => coaching ? 'dana' : 'sam';

  /// A client's: each check-in sent, by id, and whether it was taken back.
  final sent = <String, bool>{};

  /// A client's last reminder choice.
  bool? reminds;

  /// A coach's last word on the schedule: how often and what it asks for,
  /// or none.
  ({CheckInCadence every, List<BodyField> fields})? schedule;

  var ticks = 0;
  var ids = 0;
  var version = 0;

  void play() {
    fakeAsync((async) {
      clock = async;
      // the schedule the client's coach set, before the run
      if (!coaching) {
        server.schedules[_connection] = CheckInSchedule(
          connectionId: _connection,
          every: .week,
          startsOn: DateTime(2027, 1, 4),
          content: _Cipher.seal(_connection, 'check_in_schedule', {
            'f': [_weight.toFields()],
          }),
          updatedAt: DateTime.utc(2026, 12, 1),
        );
      }
      launch();
      final steps = 8 + random.nextInt(25);
      for (var step = 0; step < steps; step++) {
        act();
        async.elapse(Duration(seconds: random.nextInt(40)));
      }
      server.offline = false;
      server.calm = true;
      log.add('online, calm');
      if (random.nextBool()) relaunch();
      for (var round = 0; round < 4; round++) {
        unawaited(checkIns.flush());
        async.elapse(const Duration(minutes: 10));
      }
      awaited('a load', checkIns.load(again: true), within: const Duration(minutes: 10));
      check();
      checkIns.dispose();
    });
  }

  void launch() {
    checkIns =
        CheckIns(
            service: server,
            local: store,
            cipher: _Cipher(),
            remote: RemoteAccess(hasToken: () => true, failures: testFailures)..account = true,
            sideOf: (id, me) => (coachId: 'dana', clientId: 'sam', fingerprint: null),
            threadOf: (id) async => 't1',
            heldThreadOf: (id) => 't1',
            connections: () => [_connection],
            onError: (_, {stacktrace}) {},
            newId: () => 'k${ids++}',
            now: () => DateTime.utc(2027, 1, 4, 18).add(clock.elapsed).add(Duration(microseconds: ticks++)),
            elapsed: () => clock.elapsed,
          )
          ..remindersAllowed = true
          ..userId = me;
    // what is held shows at once, the server read behind it
    unawaited(checkIns.load());
  }

  void relaunch() {
    log.add('relaunch');
    server.cut();
    checkIns.dispose();
    launch();
  }

  void awaited(String what, Future<Object?> future, {required Duration within}) {
    var done = false;
    unawaited(future.then((_) => done = true, onError: (Object error) => done = true));
    clock.elapse(within);
    if (!done) fail('seed $seed: $what never answered within $within\n${log.join('\n')}');
  }

  void act() {
    final roll = random.nextInt(100);
    switch (roll) {
      case < 14:
        server.offline = !server.offline;
        log.add(server.offline ? 'offline' : 'online');
        if (!server.offline) unawaited(checkIns.flush());
      case < 22:
        relaunch();
      case < 28:
        log.add('read again');
        unawaited(checkIns.load(again: true));
      case _ when coaching:
        coach();
      case _:
        client();
    }
  }

  void client() {
    final live = [
      for (final MapEntry(:key, :value) in sent.entries)
        if (!value) key,
    ];
    switch (random.nextInt(100)) {
      case < 50:
        final value = (++version).toDouble();
        log.add('send v$version');
        late final String id;
        awaited(
          'a send',
          checkIns.send(_connection, values: {_weight: value}).then((each) => id = each),
          within: const Duration(seconds: 1),
        );
        sent[id] = false;
      case < 75 when live.isNotEmpty:
        final id = live[random.nextInt(live.length)];
        sent[id] = true;
        log.add('take back $id');
        awaited('a take-back', checkIns.takeBack(id), within: const Duration(seconds: 1));
      case _:
        final on = random.nextBool();
        reminds = on;
        log.add('reminders $on');
        awaited('a reminder choice', checkIns.setReminders(_connection, on: on), within: const Duration(seconds: 1));
    }
  }

  void coach() {
    switch (random.nextInt(100)) {
      case < 70:
        final every = CheckInCadence.values[random.nextInt(CheckInCadence.values.length)];
        final fields = [_weight, if (random.nextBool()) _waist];
        schedule = (every: every, fields: fields);
        log.add('set ${every.name} ${[for (final each in fields) each.key]}');
        awaited(
          'a schedule set',
          checkIns.setSchedule(_connection, every: every, startsOn: DateTime(2027, 1, 4), fields: fields),
          within: const Duration(seconds: 1),
        );
      case _ when schedule != null:
        schedule = null;
        log.add('stop');
        awaited('a stop', checkIns.stopSchedule(_connection), within: const Duration(seconds: 1));
      case _:
        break;
    }
  }

  void check() {
    String why(String what) =>
        ['seed $seed (${coaching ? 'coach' : 'client'}): $what', ...log, '-- server', ...server.events].join('\n');
    expect(server.disorder, isEmpty, reason: why("a row's writes reached the server out of order"));
    expect(server.cameBack, isEmpty, reason: why('something taken back or stopped came back'));
    switch (coaching) {
      case false:
        final live = {
          for (final MapEntry(:key, :value) in sent.entries)
            if (!value) key,
        };
        expect(server.checkIns.keys.toSet(), live, reason: why('the server lacks the last word on the check-ins'));
        final here = checkIns.sentOn(_connection);
        expect(
          {for (final each in here) each.id},
          live,
          reason: why('the device lacks the last word on the check-ins'),
        );
        expect(here.where((each) => each.pending), isEmpty, reason: why('a check-in left unsent'));
        final kept = [...?store.checkIns['sam']?.values];
        expect(
          {for (final each in kept) each.checkIn.id},
          live,
          reason: why('the store lacks the last word on the check-ins'),
        );
        expect(kept.where((each) => each.pending), isEmpty, reason: why('a check-in left owed in the store'));
        if (reminds case final bool on) {
          // none set on the server reminds of nothing: the same as off
          expect(
            server.schedules[_connection]?.reminders ?? false,
            on,
            reason: why('the server lacks the last reminder choice'),
          );
          expect(checkIns.remindsOf(_connection), on, reason: why('the device lacks the last reminder choice'));
        }
        expect(store.owed['sam'] ?? const {}, isEmpty, reason: why('a reminder choice left owed'));
      case true:
        final there = server.schedules[_connection];
        final here = checkIns.requestOf(_connection);
        switch (schedule) {
          case null:
            expect(there, isNull, reason: why('stopped, still on the server'));
            expect(here, isNull, reason: why('stopped, still on the device'));
          case (:final every, :final fields):
            expect(there?.every, every, reason: why('the server lacks the last schedule'));
            expect(_Cipher.fieldsOf(there?.content), [
              for (final each in fields) each.key,
            ], reason: why("the server lacks the last schedule's fields"));
            expect(here?.schedule.every, every, reason: why('the device lacks the last schedule'));
            expect(here?.fields, isA<OpenedTo<List<BodyField>>>(), reason: why('the schedule unopened here'));
            expect(
              (here!.fields as OpenedTo<List<BodyField>>).value,
              fields,
              reason: why("the device lacks the last schedule's fields"),
            );
        }
        expect(checkIns.scheduleOwed(_connection), isFalse, reason: why('the schedule left unsent'));
        expect(store.owedSchedules['dana'] ?? const {}, isEmpty, reason: why('the schedule left owed in the store'));
    }
  }
}

/// The server, in memory, as heart-api keeps check-ins: the later change of
/// a row wins and a removal is kept, so an older write never undoes a newer
/// one. Behind a network that answers fast, slowly (past the worker's
/// deadline), not at all (the HTTP layer's timeout, the request read or
/// not), or with a failure.
class _Server implements RemoteCheckInService {
  new(this.random);

  final Random random;
  final events = <String>[];
  final disorder = <String>[];
  final cameBack = <String>[];

  final schedules = <String, CheckInSchedule>{};
  final checkIns = <String, CheckIn>{};

  /// When each row last changed, removals too: the later change stands.
  final _at = <String, DateTime>{};
  final _removed = <String>{};

  /// Each row's feed position, for the feed's cursor.
  final _changed = <String, int>{};
  var _changes = 0;

  bool offline = false;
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

  /// Whether a write of [row] made [at] is the later one; noted, as the
  /// server would, when it is.
  bool _later(String how, String row, DateTime at) {
    final then = _at[row];
    if (then != null && at.isBefore(then)) {
      disorder.add('$how $row at $at after $then');
      events.add('$how $row: kept the later one');
      return false;
    }
    _at[row] = at;
    return true;
  }

  @override
  Future<CheckInSchedules> getCheckInSchedules() {
    return _request('schedules', () => CheckInSchedules(schedules: [...schedules.values]));
  }

  @override
  Future<CheckInSchedule> putCheckInSchedule(CheckInSchedule schedule) {
    return _request('put schedule', () {
      final row = 'schedule:${schedule.connectionId}';
      if (!_later('put', row, schedule.updatedAt)) {
        return schedules[schedule.connectionId] ?? (throw refusedAs({'code': 'stale_change'}, status: 409));
      }
      if (_removed.remove(row)) events.add('put schedule after its stop, later');
      events.add('put schedule ${schedule.every.name} ${_Cipher.fieldsOf(schedule.content)}');
      return schedules[schedule.connectionId] = CheckInSchedule.fromJson({
        ...schedule.toMap(),
        'reminders': schedules[schedule.connectionId]?.reminders,
      });
    });
  }

  @override
  Future<CheckInSchedule?> deleteCheckInSchedule(String connectionId, {required DateTime at}) {
    return _request('stop', () {
      final row = 'schedule:$connectionId';
      if (!schedules.containsKey(connectionId)) throw refusedAs({'code': 'not_found'}, status: 404);
      if (!_later('stop', row, at)) return schedules[connectionId];
      schedules.remove(connectionId);
      _removed.add(row);
      events.add('stop');
      return null;
    });
  }

  @override
  Future<CheckInSchedule> putCheckInReminders(String connectionId, {required bool on, required DateTime at}) {
    return _request('reminders $on', () {
      final schedule = schedules[connectionId];
      if (schedule == null) throw refusedAs({'code': 'not_found'}, status: 404);
      if (!_later('reminders', 'reminders:$connectionId', at)) return schedule;
      events.add('reminders $on');
      return schedules[connectionId] = CheckInSchedule.fromJson({...schedule.toMap(), 'reminders': on});
    });
  }

  @override
  Future<CheckIn> putCheckIn(CheckIn checkIn) {
    return _request('put ${checkIn.id}', () {
      if (_removed.contains(checkIn.id)) {
        // taken back later than this was sent: it stays taken back
        if (!_later('put', checkIn.id, checkIn.updatedAt)) throw refusedAs({'code': 'check_in_removed'}, status: 409);
        cameBack.add('put ${checkIn.id} after its take-back');
      }
      if (!_later('put', checkIn.id, checkIn.updatedAt)) return checkIns[checkIn.id]!;
      _changed[checkIn.id] = ++_changes;
      events.add('put ${checkIn.id}');
      return checkIns[checkIn.id] = checkIn;
    });
  }

  @override
  Future<CheckIn?> deleteCheckIn(String id, {required DateTime at}) {
    return _request('take back $id', () {
      if (!checkIns.containsKey(id)) throw refusedAs({'code': 'not_found'}, status: 404);
      if (!_later('take back', id, at)) return checkIns[id];
      checkIns.remove(id);
      _removed.add(id);
      _changed[id] = ++_changes;
      events.add('take back $id');
      return null;
    });
  }

  @override
  Future<CheckInChanges> getCheckIns(String connectionId, {String? since, int? limit}) {
    return _request('feed since $since', () {
      final from = int.tryParse(since ?? '') ?? 0;
      final changed = [
        for (final MapEntry(key: id, value: at) in _changed.entries)
          if (at > from) (id: id, at: at),
      ]..sort((a, b) => a.at.compareTo(b.at));
      final page = changed.take(limit ?? 100).toList();
      return CheckInChanges(
        checkIns: [
          for (final each in page)
            if (checkIns[each.id] case final CheckIn checkIn) checkIn,
        ],
        deleted: [
          for (final each in page)
            if (!checkIns.containsKey(each.id)) (id: each.id, deletedAt: _at[each.id]!),
        ],
        cursor: '${page.isEmpty ? from : page.last.at}',
        hasMore: page.length < changed.length,
      );
    });
  }
}

/// Keys that seal for two readably: the run is about the network, not the
/// cipher.
class _Cipher implements CheckInCipher {
  static String seal(String itemId, String kind, Map<String, dynamic> fields) =>
      'sealed:$kind:$itemId:${base64.encode(utf8.encode(jsonEncode(fields)))}';

  static Map<String, dynamic>? read(String content, {String? kind}) => switch (content.split(':')) {
    ['sealed', final String sealedKind, _, final String body] when kind == null || kind == sealedKind =>
      jsonDecode(utf8.decode(base64.decode(body))) as Map<String, dynamic>,
    _ => null,
  };

  static List<String>? fieldsOf(String? content) => switch (read(content ?? '')) {
    {'f': final List fields} => [for (final each in fields) (each as Map)['f'] as String],
    _ => null,
  };

  @override
  bool get keysRunning => true;

  @override
  Stream<String> get threadKeys => const Stream.empty();

  @override
  Future<String> sealForTwo(
    String threadId, {
    required String itemId,
    required String connectionId,
    required String kind,
    required Map<String, dynamic> fields,
    required List<int> lengths,
  }) async => seal(itemId, kind, fields);

  @override
  Future<List<OpenedEntry>> openForTwo(String threadId, String kind, List<SealedForTwo> items) async => [
    for (final item in items)
      switch (read(item.content, kind: kind)) {
        final Map<String, dynamic> fields => ReadEntry(fields),
        null => const RefusedEntry(),
      },
  ];

  @override
  Future<void> askForTwo(String threadId, List<SealedForTwo> items, {String? fingerprint}) async {}

  @override
  Future<void> share(String threadId, {required String userId, String? fingerprint}) async {}

  @override
  bool sameKey(String a, String b) => true;

  @override
  Future<bool> sealsAnew(
    String threadId,
    String content, {
    required String userId,
    String? fingerprint,
    DateTime? sealedAt,
  }) async => false;
}

class _Store implements LocalCheckInService {
  final schedules = <String, List<CheckInSchedule>>{};
  final checkIns = <String, Map<String, StoredCheckInItem>>{};
  final cursors = <String, String>{};

  @override
  Future<List<CheckInSchedule>> getCheckInSchedules(String userId) async {
    if (schedulesFail case final Object failure) {
      schedulesFail = null;
      throw failure;
    }
    return [...?schedules[userId]];
  }

  /// What reading the schedules, or the owed reminders, throws, once, when a
  /// test says.
  Object? schedulesFail;
  Object? owedFail;

  /// How many reads of the owed reminders [owedFail] fails.
  var owedFailures = 1;

  /// Holds every read of the opened schedules until a test lets them go.
  Completer<void>? openedGate;
  var openedReads = 0;

  /// What the next keeping of the schedules throws, when a test says.
  Object? keepSchedulesFails;

  @override
  Future<void> replaceCheckInSchedules(String userId, Iterable<CheckInSchedule> list) async {
    if (keepSchedulesFails case final Object failure) {
      keepSchedulesFails = null;
      throw failure;
    }
    schedules[userId] = [...list];
  }

  @override
  Future<List<StoredCheckInItem>> getCheckIns(String userId) async => [...?checkIns[userId]?.values];

  @override
  Future<void> storeCheckIns(String userId, Iterable<StoredCheckInItem> stored) async {
    if (checkInsFail case final Object failure) throw failure;
    final mine = checkIns[userId] ??= {};
    for (final each in stored) {
      mine[each.checkIn.id] = each;
    }
  }

  @override
  Future<void> takeCheckIns(
    String userId,
    String connectionId, {
    required Iterable<CheckIn> checkIns,
    required Iterable<String> removed,
    String? cursor,
    Set<String> keep = const {},
  }) async {
    final mine = this.checkIns[userId] ??= {};
    bool waits(String id) => keep.contains(id) || (mine[id]?.pending ?? false);
    for (final id in removed.where((id) => !waits(id))) {
      mine.remove(id);
    }
    for (final each in checkIns.where((each) => !waits(each.id))) {
      mine[each.id] = (checkIn: each, pending: false, deleted: false);
    }
    if (cursor != null) cursors['$userId $connectionId'] = cursor;
  }

  @override
  Future<String?> getCheckInsCursor(String userId, String connectionId) async => cursors['$userId $connectionId'];

  @override
  Future<void> restartCheckIns(String userId, String connectionId) async {
    checkIns[userId]?.removeWhere((_, each) => each.checkIn.connectionId == connectionId && !each.pending);
    cursors.remove('$userId $connectionId');
  }

  @override
  Future<void> deleteCheckIn(String userId, String id) async {
    if (deleteFail case final Object failure) throw failure;
    checkIns[userId]?.remove(id);
  }

  /// What removing a check-in here throws, when a test says.
  Object? deleteFail;

  final owed = <String, Map<String, ({bool on, DateTime at})>>{};

  @override
  Future<Map<String, ({bool on, DateTime at})>> getOwedReminders(String userId) async {
    if (owedFail case final Object failure when owedFailures-- > 0) throw failure;
    return {...?owed[userId]};
  }

  /// What keeping owed reminders, or check-ins, throws, when a test says.
  Object? owedFails;
  Object? checkInsFail;

  @override
  Future<void> storeOwedReminders(String userId, Map<String, ({bool on, DateTime at})> reminders) async {
    if (owedFails case final Object failure) throw failure;
    owed[userId] = {...reminders};
  }

  final choices = <String, Map<String, ({bool on, DateTime at})>>{};
  final drafts = <String, List<Map<String, dynamic>>>{};

  /// What reading the choices throws, once, when a test says.
  Object? choicesFail;

  @override
  Future<Map<String, ({bool on, DateTime at})>> getReminderChoices(String userId) async {
    if (choicesFail case final Object failure) {
      choicesFail = null;
      throw failure;
    }
    return {...?choices[userId]};
  }

  @override
  Future<void> storeReminderChoices(String userId, Map<String, ({bool on, DateTime at})> kept) async =>
      choices[userId] = {...kept};

  @override
  Future<List<Map<String, dynamic>>> getCheckInDrafts(String userId) async => [...?drafts[userId]];

  @override
  Future<void> storeCheckInDrafts(String userId, List<Map<String, dynamic>> kept) async {
    if (draftsFail case final Object failure) {
      draftsFail = null;
      throw failure;
    }
    drafts[userId] = [...kept];
  }

  /// What the next keeping of the drafts throws, when a test says.
  Object? draftsFail;

  final opened = <String, Map<String, Map<String, dynamic>>>{};
  final allowed = <String, bool>{};

  @override
  Future<bool?> getRemindersAllowed(String userId) async => allowed[userId];

  @override
  Future<void> storeRemindersAllowed(String userId, bool value) async => allowed[userId] = value;

  @override
  Future<Map<String, Map<String, dynamic>>> getOpenedSchedules(String userId) async {
    final read = {...?opened[userId]};
    // a disk takes its time: two at once can both read before either writes
    // (the launch's own read aside)
    if (openedReads++ > 0) await openedGate?.future;
    return read;
  }

  @override
  Future<void> storeOpenedSchedules(String userId, Map<String, Map<String, dynamic>> kept) async {
    await Future<void>.delayed(Duration.zero);
    opened[userId] = {...kept};
  }

  final owedSchedules = <String, Map<String, Map<String, dynamic>>>{};

  @override
  Future<Map<String, Map<String, dynamic>>> getOwedSchedules(String userId) async => {...?owedSchedules[userId]};

  final schedulesReadOn = <String, DateTime>{};

  @override
  Future<DateTime?> getSchedulesReadOn(String userId) async => schedulesReadOn[userId];

  @override
  Future<void> storeSchedulesReadOn(String userId, DateTime on) async => schedulesReadOn[userId] = on;

  @override
  Future<void> storeOwedSchedules(String userId, Map<String, Map<String, dynamic>> owed) async {
    owedSchedules[userId] = {...owed};
  }
}

/// Seals in the clear, reversed, so no value shows: the real sealing is
/// DeviceKeys', tested with the library itself.

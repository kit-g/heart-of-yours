import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

import 'test_utils.dart';

/// Check-ins (#910): the coach's schedule and the client's check-ins, sealed
/// for two, kept here, and sent when the server can be reached.
void main() {
  late _Server server;
  late _Store store;
  late _Cipher cipher;
  late RemoteAccess access;
  late List<Object> errors;
  late CheckIns checkIns;
  var ids = 0;

  const coach = 'whiskers';
  const client = 'muffin';
  const connection = 'c1';
  const weight = KnownField(.bodyWeight);
  const waist = KnownField(.waist);

  CheckIns build(String me) {
    return CheckIns(
      service: server,
      local: store,
      cipher: cipher,
      remote: access,
      peersOf: (id, me) async => (threadId: 't1', coachId: coach, clientId: client, fingerprint: null),
      connections: () => [connection],
      onError: (error, {stacktrace}) => errors.add(error),
      newId: () => 'k${ids++}',
      now: () => DateTime.utc(2027, 1, 4, 18),
    )..userId = me;
  }

  setUp(() {
    ids = 0;
    server = _Server();
    store = _Store();
    cipher = _Cipher();
    access = RemoteAccess(hasToken: () => true, failures: testFailures)..account = true;
    errors = [];
  });

  tearDown(() async {
    await checkIns.flush();
    await pumpEventQueue();
    checkIns.dispose();
    cipher.dispose();
  });

  test("the coach's schedule opens on the client's side, with its fields and what is due", () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight, waist]);
    expect(cipher.shared, ['t1 $client'], reason: "the client's devices get the key before it is set");
    checkIns.dispose();

    server.schedules[connection] = CheckInSchedule.fromJson({
      ...server.schedules[connection]!.toMap(),
      'due': [
        {'dueOn': '2027-01-04'},
      ],
    });
    checkIns = build(client);
    await checkIns.load();

    final request = checkIns.given.single;
    expect((request.fields as OpenedTo<List<BodyField>>).value, [weight, waist]);
    expect(request.asCoach, isFalse);
    expect(request.openDue(DateTime(2027, 1, 4)), DateTime(2027, 1, 4));
    expect(request.nextDue(DateTime(2027, 1, 5)), DateTime(2027, 1, 11));

    // sent: what is due today is answered, and the next is a week on
    await checkIns.send(connection, dueOn: DateTime(2027, 1, 4), values: {weight: 63});
    await checkIns.flush();
    final answered = checkIns.given.single;
    expect(answered.openDue(DateTime(2027, 1, 4)), isNull);
    expect(answered.nextDue(DateTime(2027, 1, 4)), DateTime(2027, 1, 11));
  });

  test('a check-in filled in offline waits here, and goes with the key when it can', () async {
    checkIns = build(client);
    access.account = false;
    final id = await checkIns.send(connection, dueOn: DateTime(2027, 1, 4), values: {weight: 63.2}, note: 'good week');
    await checkIns.flush();
    expect(server.checkIns, isEmpty);
    final shown = checkIns.sentOn(connection).single;
    expect(shown.pending, isTrue);
    expect((shown.opened as OpenedTo<CheckInValues>).value.values, {weight: 63.2});

    access.account = true;
    await checkIns.load();

    expect(server.checkIns.keys, [id]);
    expect(server.checkIns[id]!.content, isNot(contains('63')));
    expect(cipher.shared, contains('t1 $coach'));
    expect(checkIns.sentOn(connection).single.pending, isFalse);
  });

  test('a check-in taken back is gone here at once, and from the server when it can be', () async {
    checkIns = build(client);
    final id = await checkIns.send(connection, values: {weight: 63.2});
    await checkIns.flush();
    access.account = false;

    await checkIns.takeBack(id);
    expect(checkIns.sentOn(connection), isEmpty);

    access.account = true;
    await checkIns.flush();
    expect(server.checkIns, isEmpty);
    expect(store.checkIns[client], isEmpty);
  });

  test("the coach reads the client's check-ins from the feed, and drops them once coaching ends", () async {
    checkIns = build(client);
    await checkIns.send(connection, values: {waist: 71.5});
    await checkIns.flush();
    checkIns.dispose();

    checkIns = build(coach);
    await checkIns.load();
    expect((checkIns.sentOn(connection).single.opened as OpenedTo<CheckInValues>).value.values, {waist: 71.5});

    server.ended = true;
    await checkIns.load();
    expect(checkIns.sentOn(connection), isEmpty);
  });

  test('reminders are the client\'s to turn on, and Body going off turns them off', () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .month, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    checkIns.dispose();
    checkIns = build(client);
    await checkIns.load();

    await checkIns.setReminders(connection, on: true);
    expect(checkIns.given.single.schedule.reminders, isTrue);

    await checkIns.remindersOff();
    expect(checkIns.given.single.schedule.reminders, isFalse);
  });

  test('a stopped schedule is gone, and what was sent stays', () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.stopSchedule(connection);
    expect(checkIns.requests, isEmpty);
    expect(errors, isEmpty);
  });
}

class _Server implements RemoteCheckInService {
  final schedules = <String, CheckInSchedule>{};
  final checkIns = <String, CheckIn>{};
  var ended = false;

  @override
  Future<CheckInSchedules> getCheckInSchedules() async => CheckInSchedules(schedules: [...schedules.values]);

  @override
  Future<CheckInSchedule> putCheckInSchedule(CheckInSchedule schedule) async =>
      schedules[schedule.connectionId] = schedule;

  @override
  Future<CheckInSchedule?> deleteCheckInSchedule(String connectionId, {required DateTime at}) async {
    schedules.remove(connectionId);
    return null;
  }

  @override
  Future<CheckInSchedule> putCheckInReminders(String connectionId, {required bool on, required DateTime at}) async {
    final schedule = schedules[connectionId]!;
    return schedules[connectionId] = CheckInSchedule.fromJson({...schedule.toMap(), 'reminders': on});
  }

  @override
  Future<CheckIn> putCheckIn(CheckIn checkIn) async => checkIns[checkIn.id] = checkIn;

  @override
  Future<CheckIn?> deleteCheckIn(String id, {required DateTime at}) async {
    if (checkIns.remove(id) == null) throw refusedAs({'code': 'not_found'}, status: 404);
    return null;
  }

  @override
  Future<CheckInChanges> getCheckIns(String connectionId, {String? since, int? limit}) async {
    if (ended) throw refusedAs({'code': 'forbidden'}, status: 403);
    return CheckInChanges(checkIns: [...checkIns.values], deleted: const [], cursor: 'c', hasMore: false);
  }
}

class _Store implements LocalCheckInService {
  final schedules = <String, List<CheckInSchedule>>{};
  final checkIns = <String, Map<String, StoredCheckInItem>>{};
  final cursors = <String, String>{};

  @override
  Future<List<CheckInSchedule>> getCheckInSchedules(String userId) async => [...?schedules[userId]];

  @override
  Future<void> replaceCheckInSchedules(String userId, Iterable<CheckInSchedule> list) async {
    schedules[userId] = [...list];
  }

  @override
  Future<List<StoredCheckInItem>> getCheckIns(String userId) async => [...?checkIns[userId]?.values];

  @override
  Future<void> storeCheckIns(String userId, Iterable<StoredCheckInItem> stored) async {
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
    required String? cursor,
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
  Future<void> deleteCheckIn(String userId, String id) async => checkIns[userId]?.remove(id);
}

/// Seals in the clear, reversed, so no value shows: the real sealing is
/// DeviceKeys', tested with the library itself.
class _Cipher implements CheckInCipher {
  final _arrivals = StreamController<String>.broadcast();
  final shared = <String>[];

  void dispose() => _arrivals.close();

  @override
  Stream<String> get threadKeys => _arrivals.stream;

  @override
  Future<String> sealForTwo(
    String threadId, {
    required String itemId,
    required String connectionId,
    required String kind,
    required Map<String, dynamic> fields,
    required List<int> lengths,
  }) async {
    return 'sealed:$kind:$itemId:${base64.encode(utf8.encode(jsonEncode(fields)).reversed.toList())}';
  }

  @override
  Future<List<OpenedEntry>> openForTwo(String threadId, String kind, List<SealedForTwo> items) async {
    return [
      for (final item in items)
        switch (item.content.split(':')) {
          ['sealed', final String sealedKind, final String id, final String body]
              when sealedKind == kind && id == item.id =>
            ReadEntry(jsonDecode(utf8.decode(base64.decode(body).reversed.toList())) as Map<String, dynamic>),
          _ => const RefusedEntry(),
        },
    ];
  }

  @override
  Future<void> askForTwo(String threadId, List<SealedForTwo> items, {String? fingerprint}) async {}

  @override
  Future<void> share(String threadId, {required String userId, String? fingerprint}) async {
    shared.add('$threadId $userId');
  }
}

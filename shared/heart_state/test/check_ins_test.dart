import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier, ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:heart_state/src/sync_worker.dart';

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

  /// What Coaching holds: the connections this device knows.
  var known = {connection};

  /// Whether the thread can be had: from the server, or the device's copy.
  var threadReachable = true;

  /// Whether this device holds the thread itself, from an earlier read.
  var threadHeld = true;

  /// Holds every ask for the thread until a test lets it go.
  Completer<void>? threadWait;
  var threadAsks = 0;

  /// Whether reading whose side a connection is on throws.
  var sideFails = false;

  /// The clock every device reads: moved on by a test that needs one change
  /// to come after another.
  var minutes = 0;

  /// The connections paused, as the device holds them.
  final paused = <String>{};

  CheckIns build(String me, {Duration? deadline, Duration Function()? elapsed}) {
    return CheckIns(
        deadline: deadline,
        elapsed: elapsed,
        service: server,
        local: store,
        cipher: cipher,
        remote: access,
        sideOf: (id, me) {
          if (sideFails) throw StateError('connections unreadable');
          return switch (known.contains(id)) {
            true => (coachId: coach, clientId: client, fingerprint: null),
            false => null,
          };
        },
        threadOf: (id) async {
          threadAsks++;
          await threadWait?.future;
          if (!threadReachable) throw const ServerFailed(503);
          return 't1';
        },
        heldThreadOf: (id) => threadHeld ? 't1' : null,
        connections: () => [...known],
        pausedOf: paused.contains,
        onError: (error, {stacktrace}) => errors.add(error),
        newId: () => 'k${ids++}',
        now: () => DateTime.utc(2027, 1, 4, 18, minutes),
      )
      ..userId = me
      ..remindersAllowed = true;
  }

  setUp(() {
    ids = 0;
    known = {connection};
    threadReachable = true;
    threadHeld = true;
    threadWait = null;
    threadAsks = 0;
    sideFails = false;
    minutes = 0;
    paused.clear();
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
    await checkIns.flush();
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

  test("reminders: the client's choice shows at once, waits here offline, and the latest goes", () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .month, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    checkIns.dispose();
    checkIns = build(client);
    await checkIns.load();

    access.account = false;
    await checkIns.setReminders(connection, on: true);
    await checkIns.setReminders(connection, on: false);
    await checkIns.setReminders(connection, on: true);
    expect(checkIns.given.single.schedule.reminders, isTrue, reason: 'shown before the server hears');
    expect(server.schedules[connection]!.reminders, isNull);

    // a read meanwhile keeps the choice made here
    checkIns.dispose();
    checkIns = build(client);
    await checkIns.load();
    expect(checkIns.given.single.schedule.reminders, isTrue);

    access.account = true;
    await checkIns.load();
    expect(server.schedules[connection]!.reminders, isTrue);
    expect(store.owed[client], isEmpty);
  });

  test("a coach's own schedule is never one given, even before the connections are read", () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    checkIns.dispose();

    known = {};
    checkIns = build(coach);
    await checkIns.load();
    expect(checkIns.given, isEmpty, reason: 'whose side it is is unknown: neither');

    known = {connection};
    checkIns.dispose();
    checkIns = build(coach);
    await checkIns.load();
    expect(checkIns.given, isEmpty);
    expect(checkIns.requests.single.asCoach, isTrue);
  });

  test("a check-in waits here until the coach's devices can get its key", () async {
    checkIns = build(client);
    access.account = false;
    final id = await checkIns.send(connection, values: {weight: 63});

    // the connections aren't read yet on this launch: who the coach is is unknown
    known = {};
    access.account = true;
    await checkIns.flush();
    expect(server.checkIns, isEmpty);
    expect(checkIns.sentOn(connection).single.pending, isTrue);

    known = {connection};
    await checkIns.flush();
    expect(cipher.shared, ['t1 $coach']);
    expect(server.checkIns.keys, [id]);
  });

  test('a thread out of reach is no failure to report', () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    checkIns.dispose();
    threadReachable = false;
    threadHeld = false;
    checkIns = build(client);
    await checkIns.load();
    expect(threadAsks, greaterThan(0));
    expect(errors, isEmpty);
  });

  test('a check-in sent answers its date at once, and taking it back opens the date again', () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    server.schedules[connection] = CheckInSchedule.fromJson({
      ...server.schedules[connection]!.toMap(),
      'due': [
        {'dueOn': '2027-01-04'},
      ],
    });
    checkIns.dispose();
    checkIns = build(client);
    await checkIns.load();

    access.account = false;
    final id = await checkIns.send(connection, dueOn: DateTime(2027, 1, 4), values: {weight: 63});
    expect(checkIns.given.single.openDue(DateTime(2027, 1, 4)), isNull, reason: 'offline, not yet on the server');

    // and after a relaunch
    checkIns.dispose();
    checkIns = build(client);
    await checkIns.load();
    expect(checkIns.given.single.openDue(DateTime(2027, 1, 4)), isNull);

    await checkIns.takeBack(id);
    expect(checkIns.given.single.openDue(DateTime(2027, 1, 4)), DateTime(2027, 1, 4));
  });

  test("a coach whose coaching ended drops the client's check-ins, the connection gone from the list", () async {
    checkIns = build(client);
    await checkIns.send(connection, values: {waist: 71.5});
    await checkIns.flush();
    checkIns.dispose();
    checkIns = build(coach);
    await checkIns.load();
    expect(checkIns.sentOn(connection), hasLength(1));

    known = {};
    server.ended = true;
    await checkIns.load();
    expect(checkIns.sentOn(connection), isEmpty);
  });

  test('a key is asked for once the server can be reached, not given up while it could not', () async {
    checkIns = build(client);
    await checkIns.send(connection, values: {weight: 63});
    await checkIns.flush();
    checkIns.dispose();
    cipher.locked = true;

    access.account = false;
    checkIns = build(client);
    await checkIns.load();
    expect(cipher.asks, 0);

    access.account = true;
    await checkIns.load();
    expect(cipher.asks, 1);
  });

  test("a schedule is sealed again for a client's device that can't open the old one", () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight, waist]);
    await checkIns.flush();
    final first = server.schedules[connection]!.content;

    await checkIns.load();
    expect(server.schedules[connection]!.content, first, reason: 'nothing changed: nothing sent');

    // the client's new phone, unapproved: the key moves on
    cipher.session++;
    cipher.shared.clear();
    await checkIns.load();
    final again = server.schedules[connection]!.content;
    expect(again, isNot(first));
    expect(cipher.shared.last, 't1 $client');
    expect(checkIns.requests.single.fields, isA<OpenedTo<List<BodyField>>>());

    checkIns.dispose();
    checkIns = build(client);
    await checkIns.load();
    expect((checkIns.given.single.fields as OpenedTo<List<BodyField>>).value, [weight, waist]);
  });

  test("#939w4-8 one connection's feed failing holds back no other's sealing again", () async {
    known = {connection, 'c2'};
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    final first = server.schedules[connection]!.content;
    // the client's new phone: the key moves on; and another client's feed fails
    cipher.session++;
    server.feedFails['c2'] = const ServerFailed(503);
    await checkIns.load();
    expect(server.schedules[connection]!.content, isNot(first));
  });

  test('#939w4-9 a stop of a schedule the server no longer has landed: it stays stopped, nothing said', () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    final refusals = <String>[];
    checkIns.scheduleRefusals.listen(refusals.add);
    server.stopFails = refusedAs({'code': 'not_found'}, status: 404);
    await checkIns.stopSchedule(connection);
    await checkIns.flush();
    expect(checkIns.requests, isEmpty);
    expect(refusals, isEmpty);
    expect(errors, isEmpty);
  });

  test('#939-9 a schedule set while the others are being opened breaks nothing', () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    checkIns.dispose();

    known = {connection, 'c2'};
    checkIns = build(coach);
    cipher.opening = Completer();
    final loading = checkIns.load();
    await pumpEventQueue();
    final setting = checkIns.setSchedule('c2', every: .month, startsOn: DateTime(2027, 1, 4), fields: [waist]);
    await pumpEventQueue();
    cipher.opening!.complete();
    await loading;
    await setting;

    expect(errors, isEmpty);
    expect({for (final each in checkIns.requests) each.connectionId}, {connection, 'c2'});
  });

  Future<void> given({required List<String> due, String startsOn = '2027-01-04'}) async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime.parse(startsOn), fields: [weight]);
    await checkIns.flush();
    server.schedules[connection] = CheckInSchedule.fromJson({
      ...server.schedules[connection]!.toMap(),
      'due': [
        for (final day in due) {'dueOn': day},
      ],
    });
    checkIns.dispose();
    checkIns = build(client);
    await checkIns.load();
  }

  test('#939r2-3 a check-in sent early answers its date, so the next is the one after', () async {
    await given(due: const [], startsOn: '2027-01-06');
    await checkIns.send(connection, dueOn: DateTime(2027, 1, 6), values: {weight: 63});
    expect(checkIns.given.single.nextDue(DateTime(2027, 1, 4)), DateTime(2027, 1, 13));
  });

  test("#939r2-4 a read of the server keeps a date answered by a check-in that hasn't gone yet", () async {
    await given(due: const ['2027-01-04']);
    server.putFails = const ServerFailed(503);
    await checkIns.send(connection, dueOn: DateTime(2027, 1, 4), values: {weight: 63});
    await checkIns.load();
    expect(checkIns.given.single.openDue(DateTime(2027, 1, 4)), isNull);
  });

  test('#939r2-5 a check-in filled in with no way to seal it yet is kept, and goes once there is', () async {
    await given(due: const ['2027-01-04']);
    checkIns.dispose();
    // a fresh launch, offline, the thread never read here
    threadReachable = false;
    threadHeld = false;
    checkIns = build(client);
    await checkIns.load();
    final id = await checkIns.send(connection, dueOn: DateTime(2027, 1, 4), values: {weight: 63});
    expect(checkIns.sentOn(connection).map((each) => each.id), [id]);
    expect(checkIns.given.single.openDue(DateTime(2027, 1, 4)), isNull);

    threadReachable = true;
    await checkIns.flush();
    expect(server.checkIns.keys, [id]);
    expect(errors, isEmpty);
  });

  test('#910 a schedule set offline is the coach\'s at once, owed, and goes once the server can be reached', () async {
    checkIns = build(coach);
    access.account = false;
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    expect(checkIns.requestOf(connection)?.fields, isA<OpenedTo<List<BodyField>>>());
    expect(checkIns.scheduleOwed(connection), isTrue);
    expect(server.schedules, isEmpty);
    // and after a relaunch, still owed
    checkIns.dispose();
    checkIns = build(coach);
    await checkIns.load();
    expect(checkIns.scheduleOwed(connection), isTrue);
    access.account = true;
    await checkIns.flush();
    expect(server.schedules.keys, [connection]);
    expect(checkIns.scheduleOwed(connection), isFalse);
  });

  test('#910 a schedule stopped offline is gone at once, and its stop goes later', () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    access.account = false;
    await checkIns.stopSchedule(connection);
    await checkIns.flush();
    expect(checkIns.requests, isEmpty);
    expect(server.schedules.keys, [connection]);
    access.account = true;
    await checkIns.flush();
    expect(server.schedules, isEmpty);
  });

  test('#910 a schedule change the server refuses is said once, and the server\'s copy comes back', () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    server.scheduleFails = refusedAs({'code': 'bad_request'}, status: 400);
    final refused = <String>[];
    final listening = checkIns.scheduleRefusals.listen(refused.add);
    addTearDown(listening.cancel);
    await checkIns.setSchedule(connection, every: .twoWeeks, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    await pumpEventQueue();
    expect(checkIns.requestOf(connection)?.schedule.every, CheckInCadence.week, reason: "the server's copy");
    expect(checkIns.scheduleOwed(connection), isFalse);
    expect(refused, [connection], reason: 'said once, as it lands');
  });

  test('#910 a schedule set again while its stop is on the wire goes after it', () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    server.holdStop = Completer();
    final hold = server.holdStop!;
    await checkIns.stopSchedule(connection);
    await pumpEventQueue();
    // an Undo, while the stop is out, a minute later
    minutes = 1;
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    hold.complete();
    // no flush asked for: the worker takes it from here
    await pumpEventQueue(times: 50);
    expect(server.schedules.keys, [connection], reason: 'the Undo went after the stop');
    expect(checkIns.scheduleOwed(connection), isFalse);
  });

  test('#939w1-10 out of reach with a check-in owed, a load still ends, its reads tried', () async {
    await given(due: const ['2027-01-04']);
    server.putFails = Exception('no route to host');
    await checkIns.send(connection, values: {weight: 63});
    await checkIns.flush();
    final reads = server.reads;
    await checkIns.load(again: true).timeout(const Duration(seconds: 2));
    expect(server.reads, greaterThan(reads), reason: 'the schedules were read');
    expect(checkIns.status, isNot(CoachingStatus.loading));
  });

  test("#939w1-7 a check-in the server refused, taken back, goes: it isn't left refused", () async {
    await given(due: const ['2027-01-04']);
    server.putFails = refusedAs({'code': 'bad_request'}, status: 400);
    final id = await checkIns.send(connection, values: {weight: 63});
    await checkIns.flush();
    expect(checkIns.sentOn(connection).single.refused, isTrue);
    server.putFails = null;
    await checkIns.takeBack(id);
    await checkIns.flush();
    expect(checkIns.sentOn(connection), isEmpty);
  });

  test('#939w1-9 a write before this session read its stores never wipes what they hold', () async {
    // another connection's choice, kept on this device from before
    store.choices[client] = {'c2': (on: true, at: DateTime.utc(2027))};
    checkIns = build(client);
    // a choice made before anything was read
    await checkIns.setReminders(connection, on: true);
    expect(store.choices[client]?.keys.toSet(), {connection, 'c2'});
  });

  test("#939w1-11 a check-in waiting on its coach's keys is said once, not with every pass", () async {
    await given(due: const ['2027-01-04']);
    cipher.shareFails[coach] = const KeyMismatch(coach);
    await checkIns.send(connection, values: {weight: 63});
    await checkIns.flush();
    await checkIns.flush();
    await checkIns.load(again: true);
    expect(errors.whereType<KeyMismatch>(), hasLength(1));
  });

  test("#939w1-12 the server out of reach is no news: a send that can't go says nothing", () async {
    await given(due: const ['2027-01-04']);
    server.putFails = Exception('no route to host');
    await checkIns.send(connection, values: {weight: 63});
    await checkIns.flush();
    expect(errors, isEmpty);
  });

  test("#940w1-21 a check-in's news reads that connection's check-ins, and nothing else", () async {
    await given(due: const ['2027-01-04']);
    final reads = server.reads;
    final feeds = server.feedReads;
    await checkIns.readFeed(connection);
    expect(server.reads, reads, reason: 'no schedules read');
    expect(server.feedReads, feeds + 1);
  });

  test('#940w1-23 a schedule set with no thread held is kept at once, and sealed and sent once there is', () async {
    threadHeld = false;
    threadWait = Completer();
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    expect(checkIns.scheduleOwed(connection), isTrue);
    expect(checkIns.requestOf(connection)?.fields, isA<OpenedTo<List<BodyField>>>());
    expect(errors, isEmpty, reason: 'no thread yet is no failure');
    threadWait!.complete();
    await checkIns.flush();
    expect(server.schedules.keys, [connection]);
    expect(checkIns.scheduleOwed(connection), isFalse);
    expect(checkIns.requestOf(connection)?.fields, isA<OpenedTo<List<BodyField>>>());
  });

  test("#939w2-7 a put answered with another device's later schedule never takes this one's fields", () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    // the coach's tablet asked for the waist since
    server.newerElsewhere = CheckInSchedule(
      connectionId: connection,
      every: .week,
      startsOn: DateTime(2027, 1, 4),
      content: await cipher.sealForTwo(
        't1',
        itemId: connection,
        connectionId: connection,
        kind: 'check_in_schedule',
        fields: {
          'f': [waist.toFields()],
        },
        lengths: CheckInSchedule.lengths,
      ),
      updatedAt: DateTime.utc(2027, 1, 5),
    );
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    expect(checkIns.requestOf(connection)?.fields, isA<OpenedTo<List<BodyField>>>());
    expect((checkIns.requestOf(connection)!.fields as OpenedTo<List<BodyField>>).value, [waist]);
  });

  test("#939w2-9 a schedule that can't be sealed is refused, said, never parked for ever", () async {
    threadHeld = false;
    threadWait = Completer();
    checkIns = build(coach);
    final refused = <String>[];
    final listening = checkIns.scheduleRefusals.listen(refused.add);
    addTearDown(listening.cancel);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    cipher.sealFails = const KeyFailure('check_in_too_long');
    threadWait!.complete();
    await checkIns.flush();
    await pumpEventQueue();
    expect(refused, [connection]);
    expect(checkIns.scheduleOwed(connection), isFalse);
  });

  test('#939w2-10 a schedule the server says was removed is gone here, not put back', () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    server.scheduleFails = refusedAs({'code': 'schedule_removed'}, status: 409);
    await checkIns.setSchedule(connection, every: .twoWeeks, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    expect(checkIns.requests, isEmpty);
  });

  test('#939w2-11 a draft kept here that no longer reads is skipped, and the load goes on', () async {
    await given(due: const ['2027-01-04']);
    checkIns.dispose();
    store.drafts[client] = [
      {'id': 'd1', 'c': connection, 'v': [], 'at': 'not a time'},
    ];
    checkIns = build(client);
    await checkIns.load();
    expect(checkIns.status, CoachingStatus.loaded);
    expect(checkIns.requests, isNotEmpty);
  });

  test('#939w2-12 news of the connections sends nothing backed off before its time', () async {
    await given(due: const ['2027-01-04']);
    checkIns.dispose();
    final sides = ChangeNotifier();
    addTearDown(sides.dispose);
    checkIns =
        CheckIns(
            service: server,
            local: store,
            cipher: cipher,
            remote: access,
            sideOf: (id, me) => (coachId: coach, clientId: client, fingerprint: null),
            threadOf: (id) async => 't1',
            heldThreadOf: (id) => 't1',
            connections: () => [connection],
            sides: sides,
            now: () => DateTime.utc(2027, 1, 4, 18),
          )
          ..userId = client
          ..remindersAllowed = true;
    await checkIns.load();
    server.putFails = const ServerFailed(503);
    await checkIns.send(connection, values: {weight: 63});
    await checkIns.flush();
    final puts = server.puts;
    sides.notifyListeners();
    await pumpEventQueue(times: 50);
    expect(server.puts, puts, reason: 'its backoff stands');
  });

  test("#910-ab0 a write of one row doesn't start another's backoff over", () async {
    await given(due: const ['2027-01-04']);
    server.putFails = const ServerFailed(503);
    await checkIns.send(connection, values: {weight: 63});
    await checkIns.flush();
    final puts = server.puts;
    // the reminder choice is another row: the check-in's backoff stands
    await checkIns.setReminders(connection, on: false);
    await pumpEventQueue(times: 50);
    expect(server.puts, puts);
  });

  test("#940w2-18 a check-in's news read out of reach reads nothing, and says it is offline", () async {
    await given(due: const ['2027-01-04']);
    access.account = false;
    final feeds = server.feedReads;
    await checkIns.readFeed(connection);
    expect(server.feedReads, feeds);
    expect(checkIns.offline, isTrue);
    expect(checkIns.feedFailed(connection), isFalse);
  });

  test("#939rules-3 a check-in sent while its feed walks goes before the walk's next page", () async {
    await given(due: const ['2027-01-04']);
    for (var day = 1; day <= 3; day++) {
      server.checkIns['old$day'] = CheckIn(
        id: 'old$day',
        connectionId: connection,
        clientId: client,
        content: 'sealed:1:check_in:old$day:',
        sentAt: DateTime.utc(2026, 12, day),
        updatedAt: DateTime.utc(2026, 12, day),
      );
    }
    server.feedPageSize = 1;
    server.holdFeed = Completer();
    final page = server.holdFeed!;
    server.order.clear();
    final loading = checkIns.load(again: true);
    await pumpEventQueue(times: 50);
    await checkIns.send(connection, values: {weight: 63});
    page.complete();
    await loading;
    await checkIns.flush();
    expect(server.order.indexOf('put'), lessThan(server.order.indexOf('feed 1')), reason: 'the send ahead of the walk');
  });

  test('#939rules-4 a read finds the gate shut when its turn comes, and asks nothing', () async {
    await given(due: const ['2027-01-04']);
    access.account = false;
    await checkIns.send(connection, values: {weight: 63});
    access.account = true;
    server.holdPut = Completer();
    final hold = server.holdPut!;
    final reads = (server.reads, server.feedReads);
    final loading = checkIns.load(again: true);
    await pumpEventQueue(times: 50);
    // the account goes while the send is out
    access.account = false;
    hold.complete();
    await loading;
    expect((server.reads, server.feedReads), reads);
  });

  test('#939w3-6 news read while a read of its feed is out waits for a page after it, and shows what came', () async {
    await given(due: const ['2027-01-04']);
    server.holdFeed = Completer();
    final page = server.holdFeed!;
    final loading = checkIns.load(again: true);
    await pumpEventQueue(times: 50);
    // a check-in that came after the page out was read
    server.checkIns['k-new'] = CheckIn(
      id: 'k-new',
      connectionId: connection,
      clientId: client,
      content: 'sealed:1:check_in:k-new:',
      sentAt: DateTime.utc(2027, 1, 4),
      updatedAt: DateTime.utc(2027, 1, 4),
    );
    var read = false;
    unawaited(checkIns.readFeed(connection).then((_) => read = true));
    final calls = server.feedCalls.length;
    page.complete();
    await loading;
    await pumpEventQueue(times: 50);
    expect(read, isTrue);
    expect(server.feedCalls.length, greaterThan(calls), reason: 'a page read after it was asked');
    expect(checkIns.sentOn(connection).map((each) => each.id), contains('k-new'));
  });

  test('#939w3-9 a schedule stopped before its store could be read stays stopped when it is', () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    checkIns.dispose();
    // a launch offline whose read of the schedules fails once
    access.account = false;
    store.schedulesFail = StateError('disk busy');
    checkIns = build(coach);
    await checkIns.load();
    await checkIns.stopSchedule(connection);
    await pumpEventQueue();
    expect(checkIns.requests, isEmpty, reason: 'stopped here, whatever the store held');
  });

  test('#939w3-10 a load out of reach says the schedule is out of reach, not that a key is missing', () async {
    await given(due: const ['2027-01-04']);
    checkIns.dispose();
    // the schedule as this device last read it, never opened here
    final held = [...?store.schedules[client]];
    store = _Store()..schedules[client] = held;
    threadHeld = false;
    access.account = false;
    checkIns = build(client);
    await checkIns.load();
    expect(checkIns.requestOf(connection)?.unreached, isTrue);
  });

  test("#939w4-10 a check-in that couldn't be kept isn't sent: a try again sends one, not two", () async {
    await given(due: const ['2027-01-04']);
    checkIns.dispose();
    threadHeld = false;
    threadReachable = false;
    checkIns = build(client);
    await checkIns.load();
    store.draftsFail = StateError('disk full');
    await expectLater(checkIns.send(connection, values: {weight: 63}), throwsStateError);
    await checkIns.send(connection, values: {weight: 63});
    threadReachable = true;
    await checkIns.flush();
    expect(server.checkIns, hasLength(1));
  });

  test("#939w4-10 a check-in kept, whose date's answering couldn't be, is sent: the send doesn't fail", () async {
    await given(due: const ['2027-01-04']);
    store.keepSchedulesFails = StateError('disk busy');
    await checkIns.send(connection, values: {weight: 63});
    await checkIns.flush();
    expect(server.checkIns, hasLength(1));
  });

  test('#939w4-11 a take-back the server refused leaves its date answered: the coach still has it', () async {
    await given(due: const ['2027-01-04']);
    final id = await checkIns.send(connection, values: {weight: 63}, dueOn: DateTime(2027, 1, 4));
    await checkIns.flush();
    server.deleteFails = refusedAs({'code': 'conflict'}, status: 409);
    await checkIns.takeBack(id);
    await checkIns.flush();
    expect(checkIns.requestOf(connection)?.openDue(DateTime(2027, 1, 4)), isNull);
  });

  test("#940w4-5 a check-in's news read once it gets through is no longer offline", () async {
    await given(due: const ['2027-01-04']);
    access.account = false;
    await checkIns.readFeed(connection);
    expect(checkIns.offline, isTrue);
    access.account = true;
    await checkIns.readFeed(connection);
    expect(checkIns.offline, isFalse);
  });

  /// A write that runs past its deadline and lands late, then the rest of
  /// the work it starts, on fake time: [write] starts it with the server
  /// holding it.
  void landsLate(Future<void> Function(FakeAsync async) setUp, Future<void> Function() write) {
    fakeAsync((async) {
      unawaited(setUp(async));
      async.elapse(const Duration(seconds: 10));
      server.holdWrite = Completer();
      final hold = server.holdWrite!;
      unawaited(write());
      async.elapse(const Duration(seconds: 2));
      hold.complete();
      async.elapse(const Duration(seconds: 30));
    });
  }

  Future<void> asClient(FakeAsync async) async {
    await given(due: const ['2027-01-04']);
    checkIns.dispose();
    checkIns = build(client, deadline: const Duration(seconds: 1), elapsed: () => async.elapsed);
    await checkIns.load();
  }

  test('#939w5-0 a check-in send past its deadline holds its row until it lands, and that answer applies: one', () {
    landsLate(asClient, () => checkIns.send(connection, values: {weight: 63}));
    expect(server.checkIns, hasLength(1));
    expect(checkIns.sentOn(connection).single.pending, isFalse);
  });

  test('#939w5-0 a take-back past its deadline that lands late is done', () {
    late String id;
    landsLate((async) async {
      await asClient(async);
      id = await checkIns.send(connection, values: {weight: 63});
      await checkIns.flush();
    }, () => checkIns.takeBack(id));
    expect(server.checkIns, isEmpty);
    expect(checkIns.sentOn(connection), isEmpty);
    expect(errors, isEmpty);
  });

  test('#939w5-0 a reminder choice past its deadline that lands late is the one choice', () {
    landsLate(asClient, () => checkIns.setReminders(connection, on: true));
    expect(server.schedules[connection]!.reminders, isTrue);
    expect(errors, isEmpty);
  });

  Future<void> asCoach(FakeAsync async) async {
    checkIns = build(coach, deadline: const Duration(seconds: 1), elapsed: () => async.elapsed);
  }

  test('#939w5-0 a schedule past its deadline that lands late is the one schedule', () {
    landsLate(
      asCoach,
      () => checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]),
    );
    expect(server.schedules, hasLength(1));
    expect(checkIns.scheduleOwed(connection), isFalse);
  });

  test('#939w5-0 a stop past its deadline that lands late is stopped', () {
    landsLate((async) async {
      await asCoach(async);
      await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
      await checkIns.flush();
    }, () => checkIns.stopSchedule(connection));
    expect(server.schedules, isEmpty);
    expect(checkIns.requests, isEmpty);
    expect(errors, isEmpty);
  });

  test('#939w5-7 a schedule whose job finds the keys off waits for them, and the worker goes on', () async {
    known = {connection, 'c2'};
    checkIns = build(coach);
    await checkIns.setSchedule('c2', every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    // kept as asked for, no thread held; the thread comes, the keys don't
    threadHeld = false;
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    cipher.keysRunning = false;
    threadHeld = true;
    await checkIns.flush();
    expect(server.schedules.keys, ['c2'], reason: 'nothing sealed without the keys');
    // a stop of another, which needs no keys, still goes
    await checkIns.stopSchedule('c2');
    await checkIns.flush();
    expect(server.schedules, isEmpty);
  });

  test("#939w5-8 an offline launch knows the last read's day: a date it left out fell in a pause", () async {
    // read on the 18th, paused since the 4th
    await given(due: const ['2027-01-04']);
    store.schedulesReadOn[client] = DateTime(2027, 1, 18);
    checkIns.dispose();
    access.account = false;
    checkIns = build(client);
    await checkIns.load();
    // the 4th, listed and unanswered, is late; the 11th and 18th, left out by
    // that read, fell in the pause
    expect(checkIns.requestOf(connection)?.openDue(DateTime(2027, 1, 19)), DateTime(2027, 1, 4));
  });

  test('#939w5-9 a key asked for with the keys off is asked for once they start', () async {
    final started = ValueNotifier(0);
    await given(due: const ['2027-01-04']);
    checkIns.dispose();
    cipher
      ..locked = true
      ..keysRunning = false;
    server.checkIns['k-old'] = CheckIn(
      id: 'k-old',
      connectionId: connection,
      clientId: client,
      content: 'sealed:9:check_in:k-old:',
      sentAt: DateTime.utc(2027, 1, 1),
      updatedAt: DateTime.utc(2027, 1, 1),
    );
    checkIns = CheckIns(
      service: server,
      local: store,
      cipher: cipher,
      remote: access,
      sideOf: (id, me) => (coachId: coach, clientId: client, fingerprint: null),
      threadOf: (id) async => 't1',
      heldThreadOf: (id) => 't1',
      connections: () => [connection],
      keys: started,
      onError: (error, {stacktrace}) => errors.add(error),
    )..userId = coach;
    await checkIns.load();
    final asks = cipher.asks;
    cipher.keysRunning = true;
    started.value++;
    await pumpEventQueue(times: 50);
    expect(cipher.asks, greaterThan(asks));
  });

  test('#939w5-13 a schedule set while the keys are off is kept as asked for, and sealed once they run', () async {
    checkIns = build(coach);
    cipher.keysRunning = false;
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    expect(checkIns.scheduleOwed(connection), isTrue);
    cipher.keysRunning = true;
    await checkIns.flush();
    expect(server.schedules[connection]?.content, isNotEmpty);
  });

  test("#940w5-15 a check-in's news read while the schedules were never read reads them too", () async {
    await given(due: const ['2027-01-04']);
    checkIns.dispose();
    access.account = false;
    checkIns = build(client);
    await checkIns.load();
    expect(checkIns.offline, isTrue);
    access.account = true;
    final reads = server.reads;
    await checkIns.readFeed(connection);
    await pumpEventQueue(times: 50);
    expect(server.reads, greaterThan(reads), reason: 'the schedules, read now: other pages wait on them');
    expect(checkIns.hasRead, isTrue);
  });

  test("#939w6-9 with Coach people off, a coach's load reads no client's feed and seals nothing again", () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    final first = server.schedules[connection]!.content;
    checkIns.coachesAllowed = false;
    cipher.session++;
    final feeds = server.feedCalls.length;
    await checkIns.load(again: true);
    expect(server.feedCalls.length, feeds);
    expect(server.schedules[connection]!.content, first);
  });

  test('#939w6-12 a load that gets no answer at all says nothing of it', () async {
    await given(due: const ['2027-01-04']);
    errors.clear();
    server.readFails = Exception('no route to host');
    server.feedFails[connection] = Exception('no route to host');
    await checkIns.load(again: true);
    expect(errors, isEmpty);
  });

  test("#940w6-16 a check-in's news read that gave up at its deadline leaves offline as it was", () {
    fakeAsync((async) {
      unawaited(asClient(async));
      async.elapse(const Duration(seconds: 10));
      access.account = false;
      unawaited(checkIns.readFeed(connection));
      async.elapse(const Duration(seconds: 1));
      expect(checkIns.offline, isTrue);
      access.account = true;
      server.holdFeed = Completer();
      unawaited(checkIns.readFeed(connection));
      async.elapse(const Duration(seconds: 5));
      expect(checkIns.offline, isTrue, reason: 'nothing of it came back');
    });
  });

  test('#939d-1 a check-in owed while offline goes once the network is back, with nothing done', () {
    fakeAsync((async) {
      unawaited(asClient(async));
      async.elapse(const Duration(seconds: 10));
      server.putFails = Exception('Connection failed');
      unawaited(checkIns.send(connection, values: {weight: 63}));
      async.elapse(const Duration(seconds: 1));
      expect(server.checkIns, isEmpty);
      server.putFails = null;
      async.elapse(const Duration(seconds: 20));
      expect(server.checkIns, hasLength(1));
      expect(checkIns.sentOn(connection).single.pending, isFalse);
    });
  });

  test('#939d-1 a check-in owed while offline goes as soon as another area hears the server again', () {
    fakeAsync((async) {
      unawaited(asClient(async));
      async.elapse(const Duration(seconds: 10));
      server.putFails = Exception('Connection failed');
      unawaited(checkIns.send(connection, values: {weight: 63}));
      async.elapse(const Duration(seconds: 1));
      server.putFails = null;
      final other = SyncWorker();
      addTearDown(other.dispose);
      var tries = 0;
      unawaited(
        other.enqueue('other', (_) async {
          if (++tries == 1) return JobOutcome.offline;
          // its request answered
          other.heard();
          return JobOutcome.done;
        }),
      );
      async.flushMicrotasks();
      other.wake();
      async.elapse(const Duration(seconds: 2));
      expect(server.checkIns, hasLength(1), reason: 'woken by the other area, before its own retry');
    });
  });

  test('#939r2-8 a schedule set while a read was on its way is not undone by it', () async {
    checkIns = build(coach);
    server.holdRead = Completer();
    final hold = server.holdRead!;
    final loading = checkIns.load();
    await pumpEventQueue();
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    hold.complete();
    await loading;
    expect(checkIns.requests.map((each) => each.connectionId), [connection]);
  });

  test('#940r2-2 reminders: the choice is kept here, the server hears it only with Body and Your coach on', () async {
    await given(due: const ['2027-01-04']);
    checkIns.remindersAllowed = true;
    await checkIns.setReminders(connection, on: true);
    await checkIns.flush();
    expect(server.schedules[connection]!.reminders, isTrue);

    checkIns.remindersAllowed = false;
    await pumpEventQueue();
    await checkIns.flush();
    expect(server.schedules[connection]!.reminders, isFalse);
    expect(checkIns.remindsOf(connection), isTrue, reason: 'the choice stands');

    checkIns.remindersAllowed = true;
    await pumpEventQueue();
    await checkIns.flush();
    expect(server.schedules[connection]!.reminders, isTrue);
  });

  test(
    "#939r10-2 Body off on the tablet never overwrites the phone's choice: the phone's next read puts it back",
    () async {
      await given(due: const ['2027-01-04']);
      final phone = checkIns..remindersAllowed = true;
      await phone.setReminders(connection, on: true);
      await phone.flush();
      expect(server.schedules[connection]!.reminders, isTrue);

      // the tablet, its own store, Body on and then off
      final phoneStore = store;
      store = _Store();
      final tablet = build(client)..remindersAllowed = true;
      await tablet.load();
      await tablet.flush();
      minutes = 5;
      tablet.remindersAllowed = false;
      await pumpEventQueue();
      await tablet.flush();
      // the tablet's switch is no choice: it never outweighs the phone's
      expect(server.schedules[connection]!.reminders, isTrue);
      store = phoneStore;

      // the phone reads again, later
      minutes = 10;
      await phone.load();
      await phone.flush();
      expect(phone.remindsOf(connection), isTrue, reason: "the phone's switch still shows its choice");
      expect(server.schedules[connection]!.reminders, isTrue, reason: 'and the phone puts it back');
      tablet.dispose();
    },
  );

  test('#939r10-1 a reminder the server refused stays gone, whatever a store read again holds', () async {
    await given(due: const ['2027-01-04']);
    checkIns.dispose();
    // owed from before, on disk; and the store unreadable twice this launch
    store.owed[client] = {connection: (on: true, at: DateTime.utc(2027, 1, 3))};
    store.owedFail = StateError('disk busy');
    store.owedFailures = 2;
    checkIns = build(client)..remindersAllowed = true;
    await checkIns.load();
    await pumpEventQueue();
    server.remindersFail[connection] = refusedAs({'code': 'bad_request'}, status: 400);
    await checkIns.setReminders(connection, on: true);
    await checkIns.flush();
    await checkIns.flush();
    expect(errors.whereType<ServerRefusal>(), hasLength(1), reason: 'refused once, never sent again');
    expect(store.owed[client], isNot(contains(connection)));
  });

  test('#939r10-3 a store failing while a refusal is handled is reported, and flush never throws', () async {
    await given(due: const ['2027-01-04']);
    await checkIns.send(connection, values: {weight: 63});
    server.putFails = refusedAs({'code': 'check_in_removed'}, status: 409);
    store.deleteFail = StateError('disk full');
    await expectLater(checkIns.flush(), completes);
    expect(errors, contains(isA<StateError>()));
  });

  test('#939r10-4 a check-in the server took, not kept here, is reported and not sent again', () async {
    await given(due: const ['2027-01-04']);
    access.account = false;
    await checkIns.send(connection, values: {weight: 63});
    access.account = true;
    store.checkInsFail = StateError('disk full');
    await checkIns.flush();
    await checkIns.flush();
    expect(server.puts, 1, reason: 'it landed: once');
    expect(errors, contains(isA<StateError>()));
  });

  CheckInRequest asked({
    required List<Map<String, dynamic>> due,
    Set<DateTime> answered = const {},
    DateTime? readOn,
  }) {
    return CheckInRequest(
      schedule: CheckInSchedule.fromJson({
        'connectionId': connection,
        'every': 'week',
        'startsOn': '2027-01-04',
        'content': 'sealed',
        'updatedAt': '2027-01-01T00:00:00Z',
        'due': due,
      }),
      fields: const OpenedTo([weight]),
      asCoach: false,
      answered: answered,
      readOn: readOn,
    );
  }

  test('#939r11-7 a missed date older than the latest answered is past, never open', () {
    checkIns = build(client);
    final request = asked(
      due: [
        {'dueOn': '2027-01-11', 'checkInId': 'k2'},
        {'dueOn': '2027-01-04'},
      ],
    );
    expect(request.openDue(DateTime(2027, 1, 12)), isNull);
  });

  test('#939r11-8 a date that came since the last read is open, offline too', () {
    checkIns = build(client);
    // read last on the 5th, when the 4th was answered; today is the 11th
    final request = asked(
      due: [
        {'dueOn': '2027-01-04', 'checkInId': 'k1'},
      ],
    );
    expect(request.openDue(DateTime(2027, 1, 11)), DateTime(2027, 1, 11));
  });

  test('#939w3-8 nothing comes due while the connection is paused', () async {
    await given(due: const ['2027-01-04']);
    expect(checkIns.requestOf(connection)?.openDue(DateTime(2027, 1, 4)), isNotNull);
    paused.add(connection);
    checkIns.dispose();
    checkIns = build(client);
    await checkIns.load();
    expect(checkIns.requestOf(connection)?.openDue(DateTime(2027, 1, 4)), isNull);
    expect(checkIns.requestOf(connection)?.nextDue(DateTime(2027, 1, 4)), isNull);
  });

  test('#939w3-8 dates that came by the last read and are not on its list fell in a pause', () {
    checkIns = build(client);
    // paused since the 4th: the read on the 18th lists nothing after it
    final request = asked(
      due: [
        {'dueOn': '2027-01-04', 'checkInId': 'k1'},
      ],
      readOn: DateTime(2027, 1, 18),
    );
    expect(request.openDue(DateTime(2027, 1, 19)), isNull);
    // one that came since the read is open
    expect(request.openDue(DateTime(2027, 1, 25)), DateTime(2027, 1, 25));
  });

  test('#939r11-8 a date the server says fell in a pause is never open', () {
    checkIns = build(client);
    // the 11th came and is not in the list the server gave after it: paused
    final request = asked(
      due: [
        {'dueOn': '2027-01-18'},
        {'dueOn': '2027-01-04', 'checkInId': 'k1'},
      ],
    );
    expect(request.openDue(DateTime(2027, 1, 18)), DateTime(2027, 1, 18));
    expect(request.openDue(DateTime(2027, 1, 12)), isNull, reason: 'the 11th was paused');
  });

  test('#940r2-2 switched off offline, reminders go off once the server can be reached', () async {
    await given(due: const ['2027-01-04']);
    checkIns.remindersAllowed = true;
    await checkIns.setReminders(connection, on: true);
    await checkIns.flush();

    access.account = false;
    checkIns.remindersAllowed = false;
    await pumpEventQueue();
    await checkIns.flush();
    expect(server.schedules[connection]!.reminders, isTrue);

    access.account = true;
    await checkIns.flush();
    expect(server.schedules[connection]!.reminders, isFalse);
  });

  test('#939r3-1 reminders go off on a launch that never read the schedules again', () async {
    await given(due: const ['2027-01-04']);
    await checkIns.setReminders(connection, on: true);
    await checkIns.flush();
    expect(server.schedules[connection]!.reminders, isTrue);
    checkIns.dispose();

    // the next launch, with Your coach off: nothing calls load
    checkIns =
        CheckIns(
            service: server,
            local: store,
            cipher: cipher,
            remote: access,
            sideOf: (id, me) => (coachId: coach, clientId: client, fingerprint: null),
            threadOf: (id) async => 't1',
            connections: () => [connection],
            now: () => DateTime.utc(2027, 1, 4, 19),
          )
          // as the app says them: whether it may remind first, then the account
          ..remindersAllowed = false
          ..userId = client;
    await pumpEventQueue();
    await checkIns.flush();
    expect(server.schedules[connection]!.reminders, isFalse);
  });

  test('#939r3-2 a check-in that can never be sealed is reported, and the rest still goes', () async {
    await given(due: const ['2027-01-04']);
    await checkIns.setReminders(connection, on: true);
    checkIns.dispose();
    threadReachable = false;
    threadHeld = false;
    access.account = false;
    checkIns = build(client);
    await checkIns.load();
    await checkIns.send(connection, values: {weight: 63});
    threadReachable = true;
    access.account = true;
    cipher.sealFails = const KeyFailure('check_in_too_long');
    await checkIns.flush();
    expect(errors, contains(isA<KeyFailure>()));
    expect(server.schedules[connection]!.reminders, isTrue, reason: 'the reminders still went');
  });

  test('#939r3-3 a choice of reminders made before the account is known still counts', () async {
    await given(due: const ['2027-01-04']);
    await checkIns.setReminders(connection, on: true);
    await checkIns.flush();
    checkIns.dispose();

    checkIns = CheckIns(
      service: server,
      local: store,
      cipher: cipher,
      remote: access,
      sideOf: (id, me) => (coachId: coach, clientId: client, fingerprint: null),
      threadOf: (id) async => 't1',
      connections: () => [connection],
      now: () => DateTime.utc(2027, 1, 4, 19),
    );
    checkIns.remindersAllowed = false;
    checkIns.userId = client;
    await checkIns.load();
    await checkIns.flush();
    expect(server.schedules[connection]!.reminders, isFalse);
  });

  test("#939r3-4 a take-back the server's later copy outlives keeps its date answered", () async {
    await given(due: const ['2027-01-04']);
    final id = await checkIns.send(connection, dueOn: DateTime(2027, 1, 4), values: {weight: 63});
    await checkIns.flush();
    server.takeBackLoses = true;
    await checkIns.takeBack(id);
    await checkIns.flush();
    expect(checkIns.sentOn(connection).map((each) => each.id), [id]);
    expect(checkIns.given.single.openDue(DateTime(2027, 1, 4)), isNull);
  });

  test('#939r3-10 a schedule opened once opens again offline, with its thread out of reach', () async {
    await given(due: const ['2027-01-04']);
    expect(checkIns.given.single.fields, isA<OpenedTo<List<BodyField>>>());
    checkIns.dispose();
    threadReachable = false;
    threadHeld = false;
    access.account = false;
    checkIns = build(client);
    await checkIns.load();
    expect(checkIns.given.single.fields, isA<OpenedTo<List<BodyField>>>());
  });

  test("#939r4-5 keys that can't be handed over hold up only their own check-in", () async {
    known = {connection, 'c2'};
    checkIns = CheckIns(
      service: server,
      local: store,
      cipher: cipher,
      remote: access,
      sideOf: (id, me) => switch (id) {
        'c2' => (coachId: 'dana', clientId: client, fingerprint: null),
        _ => (coachId: coach, clientId: client, fingerprint: null),
      },
      threadOf: (id) async => 't1',
      connections: () => [...known],
      onError: (error, {stacktrace}) => errors.add(error),
      newId: () => 'k${ids++}',
      now: () => DateTime.utc(2027, 1, 4, 18),
    )..userId = client;
    access.account = false;
    await checkIns.send(connection, values: {weight: 63});
    final other = await checkIns.send('c2', values: {weight: 63});
    cipher.shareFails[coach] = const KeyMismatch(coach);
    access.account = true;
    await checkIns.flush();
    expect(server.checkIns.keys, [other], reason: "the other coach's went on past it");
  });

  test("#939r4-6 an older choice of reminders on this device doesn't undo another's newer one", () async {
    await given(due: const ['2027-01-04']);
    await checkIns.setReminders(connection, on: true);
    await checkIns.flush();
    checkIns.dispose();
    // the client's other device turned them off since
    server.remindersAt[connection] = DateTime.utc(2027, 1, 5);
    server.schedules[connection] = CheckInSchedule.fromJson({
      ...server.schedules[connection]!.toMap(),
      'reminders': false,
    });

    checkIns = build(client);
    await checkIns.load();
    await checkIns.flush();
    expect(server.schedules[connection]!.reminders, isFalse);
    expect(checkIns.remindsOf(connection), isFalse);
  });

  test('#939r4-7 a store that failed to read is never written over', () async {
    await given(due: const ['2027-01-04']);
    await checkIns.setReminders(connection, on: true);
    // Body off: the server reminds of nothing, the choice is kept here
    checkIns.remindersAllowed = false;
    await pumpEventQueue();
    await checkIns.flush();
    expect(server.schedules[connection]!.reminders, isFalse);
    checkIns.dispose();
    store.choicesFail = StateError('disk busy');
    checkIns = build(client);
    await checkIns.load();
    await checkIns.flush();
    expect(store.choices[client]?[connection]?.on, isTrue, reason: 'the choice held on disk is still there');
  });

  test('#939r4-8 a schedule sealed again is kept as opened, so it opens offline', () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    cipher.session++;
    await checkIns.load();
    final again = server.schedules[connection]!.content;
    expect(store.opened[coach]?[connection]?['content'], again);
  });

  CheckIns two(String me, {required List<String> connections}) {
    return CheckIns(
      service: server,
      local: store,
      cipher: cipher,
      remote: access,
      sideOf: (id, me) => switch (id) {
        'c2' => (coachId: 'dana', clientId: client, fingerprint: null),
        _ => (coachId: coach, clientId: client, fingerprint: null),
      },
      threadOf: (id) async => 't1',
      connections: () => connections,
      onError: (error, {stacktrace}) => errors.add(error),
      newId: () => 'k${ids++}',
      now: () => DateTime.utc(2027, 1, 4, 18),
    )..userId = me;
  }

  Future<void> schedule(String connectionId, {required String by}) async {
    final setting = CheckIns(
      service: server,
      local: _Store(),
      cipher: cipher,
      remote: access,
      sideOf: (id, me) => (coachId: by, clientId: client, fingerprint: null),
      threadOf: (id) async => 't1',
      connections: () => [connectionId],
      now: () => DateTime.utc(2027, 1, 4, 18),
    )..userId = by;
    await setting.setSchedule(connectionId, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await setting.flush();
    setting.dispose();
  }

  test("#939r5-1 a device that can't run Body owes no reminders off for the account", () async {
    await given(due: const ['2027-01-04']);
    await checkIns.setReminders(connection, on: true);
    await checkIns.flush();
    checkIns.dispose();
    expect(server.schedules[connection]!.reminders, isTrue);

    // the client's other device: no keystore, Body never ran there
    store = _Store();
    checkIns = CheckIns(
      service: server,
      local: store,
      cipher: cipher,
      remote: access,
      sideOf: (id, me) => (coachId: coach, clientId: client, fingerprint: null),
      threadOf: (id) async => 't1',
      connections: () => [connection],
      now: () => DateTime.utc(2027, 1, 4, 19),
    )..userId = client;
    checkIns.remindersAllowed = false;
    await checkIns.load();
    await pumpEventQueue();
    await checkIns.flush();
    expect(server.schedules[connection]!.reminders, isTrue);
  });

  test('#939r5-2 one connection that refuses its reminders holds up no other', () async {
    await schedule(connection, by: coach);
    await schedule('c2', by: 'dana');
    checkIns = two(client, connections: [connection, 'c2']);
    checkIns.remindersAllowed = true;
    await checkIns.load();
    server.remindersFail[connection] = refusedAs({'code': 'paused'}, status: 403);
    access.account = false;
    await checkIns.setReminders(connection, on: true);
    await checkIns.setReminders('c2', on: true);
    access.account = true;
    await checkIns.flush();
    await checkIns.flush();
    expect(server.schedules['c2']!.reminders, isTrue);
    expect(errors.whereType<ServerRefusal>(), hasLength(1), reason: 'said once, not with every flush');
  });

  test("#939r5-3 one connection's feed failing leaves the others read", () async {
    await schedule(connection, by: coach);
    await schedule('c2', by: 'dana');
    final sender = two(client, connections: [connection, 'c2']);
    await sender.load();
    await sender.send('c2', values: {weight: 63});
    await sender.flush();
    sender.dispose();

    server.feedFails[connection] = const ServerFailed(500);
    store = _Store();
    checkIns = two('dana', connections: [connection, 'c2']);
    await checkIns.load();
    expect(checkIns.sentOn('c2'), hasLength(1));
  });

  test("#939r5-4 a store that won't keep the reminders owed is reported, never thrown", () async {
    await given(due: const ['2027-01-04']);
    await checkIns.setReminders(connection, on: true);
    await checkIns.flush();
    store.owedFails = StateError('disk full');
    checkIns.remindersAllowed = false;
    await pumpEventQueue();
    await checkIns.flush();
    expect(errors, contains(isA<StateError>()));
  });

  test("#939r5-5 a draft whose sealed copy can't be kept is reported, and the rest still goes", () async {
    await given(due: const ['2027-01-04']);
    checkIns.dispose();
    threadReachable = false;
    threadHeld = false;
    checkIns = build(client);
    await checkIns.load();
    await checkIns.send(connection, values: {weight: 63});
    await checkIns.setReminders(connection, on: true);
    threadReachable = true;
    store.checkInsFail = StateError('disk full');
    await checkIns.flush();
    expect(errors, contains(isA<StateError>()));
    expect(server.schedules[connection]!.reminders, isTrue, reason: 'the reminders still went');
  });

  test('#939r5-6 two schedules opened at once are both kept for offline', () async {
    await schedule(connection, by: coach);
    await schedule('c2', by: 'dana');
    checkIns = two(client, connections: [connection, 'c2']);
    // both shows read what is kept before either writes
    store.openedGate = Completer();
    final gate = store.openedGate!;
    final loading = checkIns.load();
    // the first show holds at the first schedule's keeping as a key arrives
    await pumpEventQueue(times: 50);
    cipher.arrive('t1');
    await pumpEventQueue(times: 50);
    store.openedGate = null;
    gate.complete();
    await loading;
    await pumpEventQueue(times: 50);
    expect(store.opened[client]?.keys.toSet(), {connection, 'c2'});
  });

  test("#939r9-5 a draft that can never be sealed says it wasn't sent, not that it waits", () async {
    await given(due: const ['2027-01-04']);
    checkIns.dispose();
    threadReachable = false;
    threadHeld = false;
    checkIns = build(client);
    await checkIns.load();
    await checkIns.send(connection, values: {weight: 63}, note: 'long');
    expect(checkIns.sentOn(connection).single.refused, isFalse, reason: 'waits, as far as it knows');
    threadReachable = true;
    cipher.sealFails = const KeyFailure('check_in_too_long');
    await checkIns.flush();
    expect(checkIns.sentOn(connection).single.refused, isTrue);
  });

  test('#939r9-3 a take-back the server refuses stays, said, and goes on a try again', () async {
    await given(due: const ['2027-01-04']);
    final id = await checkIns.send(connection, values: {weight: 63});
    await checkIns.flush();
    expect(server.checkIns, contains(id));
    server.deleteFails = refusedAs({'code': 'conflict'}, status: 409);
    await checkIns.takeBack(id);
    await checkIns.flush();
    final shown = checkIns.sentOn(connection).where((each) => each.id == id).singleOrNull;
    expect(shown, isNotNull, reason: 'the coach still has it: never gone from here');
    expect(shown!.removing, isTrue);
    expect(shown.refused, isTrue);
    server.deleteFails = null;
    await checkIns.retry(id);
    expect(server.checkIns, isNot(contains(id)));
    expect(checkIns.sentOn(connection).where((each) => each.id == id), isEmpty);
  });

  test('#939r6-1 a draft taken back while it is being sealed never goes', () async {
    await given(due: const ['2027-01-04']);
    checkIns.dispose();
    threadReachable = false;
    threadHeld = false;
    checkIns = build(client);
    await checkIns.load();
    final id = await checkIns.send(connection, values: {weight: 63});
    threadReachable = true;
    cipher.sealing = Completer();
    final hold = cipher.sealing!;
    final flushing = checkIns.flush();
    await pumpEventQueue();
    await checkIns.takeBack(id);
    hold.complete();
    await flushing;
    await checkIns.flush();
    expect(server.checkIns, isEmpty);
    expect(checkIns.sentOn(connection), isEmpty);
  });

  test('#939r6-2 a store read again after a failed read brings back nothing removed since', () async {
    await given(due: const ['2027-01-04']);
    // an old owed choice on disk, from before
    store.owed[client] = {connection: (on: true, at: DateTime.utc(2027, 1, 1))};
    checkIns.dispose();
    // read at launch failing
    store.owedFail = StateError('disk busy');
    store.owedFailures = 1;
    checkIns = build(client);
    await checkIns.load();
    await checkIns.setReminders(connection, on: false);
    await checkIns.flush();
    await checkIns.flush();
    expect(store.owed[client]?[connection], isNull, reason: 'superseded, and not brought back');
    expect(server.schedules[connection]!.reminders, isNot(isTrue));
  });

  test('#939r6-3 showing what is held never waits on, or asks, the server for a thread', () async {
    await given(due: const ['2027-01-04']);
    await checkIns.send(connection, values: {weight: 63});
    await checkIns.flush();
    checkIns.dispose();
    threadAsks = 0;
    access.account = false;
    checkIns = build(client);
    await checkIns.load();
    expect(threadAsks, 0);
    expect(checkIns.sentOn(connection), hasLength(1));
  });

  test('#939r6-4 Body off before the connections are read still owes reminders off once they are', () async {
    await given(due: const ['2027-01-04']);
    await checkIns.setReminders(connection, on: true);
    await checkIns.flush();
    checkIns.dispose();

    known = {};
    checkIns = build(client);
    await checkIns.load();
    checkIns.remindersAllowed = false;
    await pumpEventQueue();
    await checkIns.flush();
    expect(server.schedules[connection]!.reminders, isTrue, reason: 'whose it is is unknown yet');
    checkIns.dispose();

    known = {connection};
    checkIns = build(client);
    checkIns.remindersAllowed = false;
    await checkIns.load();
    await pumpEventQueue();
    await checkIns.flush();
    expect(server.schedules[connection]!.reminders, isFalse);
  });

  test('#939r6-5 schedules that failed to read are never written over', () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    checkIns.dispose();
    known = {connection, 'c2'};
    store.schedulesFail = StateError('disk busy');
    checkIns = build(coach);
    server.holdRead = Completer();
    final hold = server.holdRead!;
    final loading = checkIns.load();
    await pumpEventQueue();
    // a second client's schedule set while the read is still on its way
    await checkIns.setSchedule('c2', every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    expect(store.schedules[coach]?.map((each) => each.connectionId).toSet(), {connection, 'c2'});
    hold.complete();
    await loading;
  });

  test('#939r7-2 a check-in sent with no thread held is kept at once, never waiting on the server', () async {
    await given(due: const ['2027-01-04']);
    checkIns.dispose();
    threadHeld = false;
    threadWait = Completer();
    checkIns = build(client);
    var sent = false;
    unawaited(checkIns.send(connection, values: {weight: 63}).then((_) => sent = true));
    await pumpEventQueue();
    expect(sent, isTrue, reason: 'kept here, not waiting on a thread from the server');
    threadWait!.complete();
    await checkIns.flush();
  });

  test('#939r7-4 a choice of reminders made before they may reach the server goes once they may', () async {
    await given(due: const ['2027-01-04']);
    checkIns.dispose();
    var minute = 0;
    checkIns = CheckIns(
      service: server,
      local: store,
      cipher: cipher,
      remote: access,
      sideOf: (id, me) => (coachId: coach, clientId: client, fingerprint: null),
      threadOf: (id) async => 't1',
      heldThreadOf: (id) => 't1',
      connections: () => [connection],
      now: () => DateTime.utc(2027, 1, 4, 18, minute++),
    )..userId = client;
    checkIns.remindersAllowed = false;
    await checkIns.load();
    await pumpEventQueue();
    // the offer's yes, while Body is still turning on
    await checkIns.setReminders(connection, on: true);
    checkIns.remindersAllowed = true;
    await pumpEventQueue();
    await checkIns.flush();
    await checkIns.flush();
    expect(server.schedules[connection]!.reminders, isTrue);
  });

  test('#939r7-5 a coach\'s load seals nothing while the key it was sealed under stands', () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    final sealed = cipher.seals;
    cipher.shared.clear();
    await checkIns.load();
    await checkIns.load();
    expect(cipher.seals, sealed);
    expect(cipher.shared, isEmpty, reason: 'shared only when sealed again');
  });

  test("#939r7-6 a schedule not opened yet, online, isn't said to be out of reach", () async {
    await given(due: const ['2027-01-04']);
    checkIns.dispose();
    threadHeld = false;
    store.opened.clear();
    checkIns = build(client);
    // while the read is on its way, the device holds no thread yet
    server.holdRead = Completer();
    final hold = server.holdRead!;
    final loading = checkIns.load();
    await pumpEventQueue();
    expect(checkIns.given.single.unreached, isFalse, reason: 'online: nothing failed to reach the server');
    hold.complete();
    await loading;
  });

  test('#939r7-7 a feed that fails is said once', () async {
    await schedule(connection, by: coach);
    await schedule('c2', by: 'dana');
    server.feedFails['c2'] = const ServerFailed(500);
    checkIns = two(client, connections: [connection, 'c2']);
    await checkIns.load();
    expect(errors, hasLength(1));
  });

  test('#939r8-1 a schedule stopped while it was being sealed again stays stopped', () async {
    var minute = 0;
    checkIns = CheckIns(
      service: server,
      local: store,
      cipher: cipher,
      remote: access,
      sideOf: (id, me) => (coachId: coach, clientId: client, fingerprint: null),
      threadOf: (id) async => 't1',
      heldThreadOf: (id) => 't1',
      connections: () => [connection],
      now: () => DateTime.utc(2027, 1, 4, 18, minute++),
    )..userId = coach;
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    cipher.session++;
    cipher.asking = Completer();
    final hold = cipher.asking!;
    final loading = checkIns.load();
    await pumpEventQueue(times: 50);
    await checkIns.stopSchedule(connection);
    hold.complete();
    await loading;
    await checkIns.flush();
    expect(server.schedules[connection], isNull);
    expect(checkIns.requests, isEmpty);
  });

  test("#939r8-3 a draft isn't sealed while the server can't be reached: no thread asked for", () async {
    await given(due: const ['2027-01-04']);
    checkIns.dispose();
    threadHeld = false;
    access.account = false;
    checkIns = build(client);
    await checkIns.load();
    threadAsks = 0;
    await checkIns.send(connection, values: {weight: 63});
    await checkIns.flush();
    expect(threadAsks, 0);
  });

  test('#939r8-4 with Body off, a client\'s check-ins are neither opened nor sent', () async {
    await given(due: const ['2027-01-04']);
    access.account = false;
    await checkIns.send(connection, values: {weight: 63});
    checkIns.dispose();
    checkIns = build(client);
    checkIns.valuesAllowed = false;
    access.account = true;
    await checkIns.load();
    await checkIns.flush();
    expect(server.checkIns, isEmpty, reason: 'owed, not sent while Body is off');
    expect(checkIns.sentOn(connection).single.opened, isA<StillLocked<CheckInValues>>());
  });

  test('#939r8-5 sealing a schedule again hands its key over once', () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    cipher.session++;
    cipher.shared.clear();
    await checkIns.load();
    expect(cipher.shared, ['t1 $client']);
  });

  test('#940r2-6 how a number moved is read from the last check-in that had it', () async {
    var minute = 0;
    checkIns = CheckIns(
      service: server,
      local: store,
      cipher: cipher,
      remote: access,
      sideOf: (id, me) => (coachId: coach, clientId: client, fingerprint: null),
      threadOf: (id) async => 't1',
      connections: () => [connection],
      newId: () => 'k${ids++}',
      now: () => DateTime.utc(2027, 1, 4, 18, minute++),
    )..userId = client;
    final first = await checkIns.send(connection, values: {weight: 63, waist: 70});
    await checkIns.send(connection, values: {weight: 62});
    final last = await checkIns.send(connection, values: {weight: 61, waist: 69});
    expect(checkIns.movedFrom(connection, last, waist), 70);
    expect(checkIns.movedFrom(connection, last, weight), 62);
    expect(checkIns.movedFrom(connection, first, waist), isNull);
  });

  test("#940r4-12 a coach's own field is theirs on every device that opens the schedule", () async {
    checkIns = build(coach);
    final grip = checkIns.newField('Grip', unit: 'kg');
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight, grip]);
    await checkIns.flush();
    checkIns.dispose();

    // the coach's other device: its own store
    store = _Store();
    checkIns = build(coach);
    await checkIns.load();
    expect(checkIns.ownFields, [grip]);
  });

  test('#940r6-6 a read that failed on its way never holds up the next one asked for again', () async {
    await given(due: const ['2027-01-04']);
    // a load that fails on its way, as showing what it read throws
    sideFails = true;
    final failing = checkIns.load();
    final again = checkIns.load(again: true);
    await failing.catchError((Object _) {});
    await again.catchError((Object _) {});
    sideFails = false;
    final reads = server.reads;
    await checkIns.load(again: true);
    expect(server.reads, greaterThan(reads), reason: 'a fresh read, not the old failure');
  });

  test("#940r8-4 an again from a session that ended neither clears the next one's nor reads for it", () async {
    await given(due: const ['2027-01-04']);
    final before = server.reads;
    // a load and an again on their way when the account signs out
    server.holdRead = Completer();
    final oldHold = server.holdRead!;
    final old = checkIns.load();
    final oldAgain = checkIns.load(again: true);
    await pumpEventQueue();
    checkIns.onSignOut();
    checkIns.userId = 'dana';
    // one worker: the new session's reads go after the one out, whose answer
    // is applied to nothing
    oldHold.complete();
    await old;
    await oldAgain;
    await pumpEventQueue();
    expect(server.reads, before + 1, reason: "the old session's again read nothing");
    // the new one's load and again each read as one
    await checkIns.load();
    expect(server.reads, before + 2);
    await checkIns.load(again: true);
    expect(server.reads, before + 3);
  });

  test("#940r10-3 a schedules read failing for a session that ended leaves the next one's read standing", () async {
    await given(due: const ['2027-01-04']);
    // a read on its way, to fail, when the account signs out
    server.holdRead = Completer();
    final hold = server.holdRead!;
    server.readFails = const ServerFailed(503);
    final old = checkIns.load();
    await pumpEventQueue();
    checkIns.onSignOut();
    checkIns.userId = client;
    // one worker: the new session's read goes after the one out, whose
    // failure is the old session's own
    final fresh = checkIns.load();
    hold.complete();
    await old;
    await fresh;
    await pumpEventQueue();
    expect(checkIns.hasRead, isTrue, reason: "the old session's failure is its own");
  });

  test(
    '#940r11-13 a schedule asked of a client the last read never knew says nothing came, not that it is unread',
    () async {
      known = {};
      checkIns = build(coach);
      await checkIns.load();
      // the client, added since
      known = {connection};
      await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
      await checkIns.flush();
      expect(checkIns.feedRead(connection), isTrue, reason: 'nothing can have come before it asked');
    },
  );

  test('#940r11-15 offline in one session says nothing of the next', () async {
    await given(due: const ['2027-01-04']);
    access.account = false;
    await checkIns.load(again: true);
    expect(checkIns.offline, isTrue);
    checkIns.onSignOut();
    expect(checkIns.offline, isFalse);
  });

  test("#940r9-10 an again from a session that ended, the same account's, reads nothing for the next", () async {
    await given(due: const ['2027-01-04']);
    final before = server.reads;
    // a load and an again on their way when the account signs out
    server.holdRead = Completer();
    final oldHold = server.holdRead!;
    final old = checkIns.load();
    final oldAgain = checkIns.load(again: true);
    await pumpEventQueue();
    checkIns.onSignOut();
    // the same account, again
    checkIns.userId = client;
    oldHold.complete();
    await old;
    await oldAgain;
    await pumpEventQueue();
    expect(server.reads, before + 1, reason: "the old session's again read nothing");
    await checkIns.load(again: true);
    expect(server.reads, before + 2);
  });

  test("#940r7-1 one client's feed failing still leaves the schedules read", () async {
    await schedule(connection, by: coach);
    await schedule('c2', by: 'dana');
    server.feedFails['c2'] = const ServerFailed(500);
    checkIns = two(client, connections: [connection, 'c2']);
    await checkIns.load();
    expect(checkIns.hasRead, isTrue);
  });

  test('#940r7-2 a load that fails on its way says so, and never throws', () async {
    await given(due: const ['2027-01-04']);
    sideFails = true;
    await checkIns.load();
    sideFails = false;
    expect(errors, isNotEmpty);
  });

  test("#940r7-4 a coach's own field outlives the schedule that asked for it, and comes back as itself", () async {
    checkIns = build(coach);
    final grip = checkIns.newField('Grip', unit: 'kg');
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight, grip]);
    await checkIns.flush();
    checkIns.dispose();
    checkIns = build(client);
    await checkIns.load();
    await checkIns.send(connection, values: {grip: 40});
    await checkIns.flush();
    checkIns.dispose();
    checkIns = build(coach);
    await checkIns.load();
    await checkIns.stopSchedule(connection);
    await checkIns.flush();
    expect(checkIns.ownFields, [grip], reason: 'what was sent with it still has it');
    expect(checkIns.newField('grip'), grip, reason: 'the same name is the same field');
  });

  test('a stopped schedule is gone, and what was sent stays', () async {
    checkIns = build(coach);
    await checkIns.setSchedule(connection, every: .week, startsOn: DateTime(2027, 1, 4), fields: [weight]);
    await checkIns.flush();
    await checkIns.stopSchedule(connection);
    await checkIns.flush();
    expect(checkIns.requests, isEmpty);
    expect(errors, isEmpty);
  });
}

class _Server implements RemoteCheckInService {
  final schedules = <String, CheckInSchedule>{};
  final checkIns = <String, CheckIn>{};
  var ended = false;

  /// Holds the next read of the schedules, as it was when asked, until let go.
  Completer<void>? holdRead;

  var reads = 0;

  /// What the next read of the schedules throws, once it is let go.
  Object? readFails;

  @override
  Future<CheckInSchedules> getCheckInSchedules() async {
    reads++;
    final read = CheckInSchedules(schedules: [...schedules.values]);
    final fails = readFails;
    readFails = null;
    if (holdRead case final Completer<void> hold) {
      holdRead = null;
      await hold.future;
    }
    if (fails != null) throw fails;
    return read;
  }

  /// What putting a schedule throws, when a test says.
  Object? scheduleFails;

  /// A later schedule, another device's, that the next put is answered with.
  CheckInSchedule? newerElsewhere;

  @override
  Future<CheckInSchedule> putCheckInSchedule(CheckInSchedule schedule) async {
    await _late();
    if (scheduleFails case final Object failure) throw failure;
    if (newerElsewhere case final CheckInSchedule newer) {
      newerElsewhere = null;
      return schedules[schedule.connectionId] = newer;
    }
    // the later change stands: one older than a stop doesn't bring it back
    if (stoppedAt[schedule.connectionId] case final DateTime at when !schedule.updatedAt.isAfter(at)) {
      throw refusedAs({'code': 'stale_change'}, status: 409);
    }
    return schedules[schedule.connectionId] = schedule;
  }

  /// When each schedule was stopped, as the server keeps it.
  final stoppedAt = <String, DateTime>{};

  /// The next stop waits here.
  Completer<void>? holdStop;

  /// What the next stop of a schedule throws, when a test says.
  Object? stopFails;

  @override
  Future<CheckInSchedule?> deleteCheckInSchedule(String connectionId, {required DateTime at}) async {
    await _late();
    if (holdStop case final Completer<void> hold) {
      holdStop = null;
      await hold.future;
    }
    if (stopFails case final Object failure) {
      stopFails = null;
      throw failure;
    }
    schedules.remove(connectionId);
    stoppedAt[connectionId] = at;
    return null;
  }

  /// When the reminders were last set, as the server keeps it: an older
  /// setting than that is answered with what stands.
  final remindersAt = <String, DateTime>{};

  /// What setting reminders throws, by connection, when a test says.
  final remindersFail = <String, Object>{};

  @override
  Future<CheckInSchedule> putCheckInReminders(String connectionId, {required bool on, required DateTime at}) async {
    await _late();
    if (remindersFail[connectionId] case final Object failure) throw failure;
    final schedule = schedules[connectionId]!;
    if (remindersAt[connectionId] case final DateTime later when at.isBefore(later)) return schedule;
    remindersAt[connectionId] = at;
    return schedules[connectionId] = CheckInSchedule.fromJson({...schedule.toMap(), 'reminders': on});
  }

  /// What sending a check-in throws, when a test says.
  Object? putFails;

  var puts = 0;

  /// The order puts and feed pages went in.
  final order = <String>[];

  /// The next put waits here.
  Completer<void>? holdPut;

  /// Holds the next write until a test lets it go: one that ran out of time
  /// and lands late.
  Completer<void>? holdWrite;

  Future<void> _late() async {
    if (holdWrite case final Completer<void> hold) {
      holdWrite = null;
      await hold.future;
    }
  }

  @override
  Future<CheckIn> putCheckIn(CheckIn checkIn) async {
    await _late();
    puts++;
    order.add('put');
    if (holdPut case final Completer<void> hold) {
      holdPut = null;
      await hold.future;
    }
    if (putFails case final Object failure) throw failure;
    return checkIns[checkIn.id] = checkIn;
  }

  /// A later change elsewhere that a take-back can't undo, when a test says.
  bool takeBackLoses = false;

  /// What a take-back throws, when a test says.
  Object? deleteFails;

  @override
  Future<CheckIn?> deleteCheckIn(String id, {required DateTime at}) async {
    await _late();
    if (deleteFails case final Object failure) throw failure;
    if (takeBackLoses) return checkIns[id];
    if (checkIns.remove(id) == null) throw refusedAs({'code': 'not_found'}, status: 404);
    return null;
  }

  /// What reading a connection's feed throws, by connection, when a test says.
  final feedFails = <String, Object>{};

  var feedReads = 0;

  @override
  Future<CheckInChanges> getCheckIns(String connectionId, {String? since, int? limit}) async {
    feedReads++;
    feedCalls.add(since ?? '');
    order.add('feed ${since ?? ''}');
    // as the server had them when asked
    final all = [...checkIns.values];
    if (holdFeed case final Completer<void> hold) {
      holdFeed = null;
      await hold.future;
    }
    if (ended) throw refusedAs({'code': 'forbidden'}, status: 403);
    if (feedFails[connectionId] case final Object failure) throw failure;
    final size = feedPageSize;
    if (size == null) return CheckInChanges(checkIns: all, deleted: const [], cursor: 'c', hasMore: false);
    final start = int.tryParse(since ?? '') ?? 0;
    final end = (start + size).clamp(0, all.length);
    return CheckInChanges(
      checkIns: all.sublist(start.clamp(0, all.length), end),
      deleted: const [],
      cursor: '$end',
      hasMore: end < all.length,
    );
  }

  /// The feed's pages, by where each read began.
  final feedCalls = <String>[];

  /// How many check-ins a page of the feed holds, when a test says.
  int? feedPageSize;

  /// The next read of the feed waits here.
  Completer<void>? holdFeed;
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
class _Cipher implements CheckInCipher {
  final _arrivals = StreamController<String>.broadcast();

  /// Whether the device's keys run, as a test says.
  @override
  var keysRunning = true;
  final shared = <String>[];

  /// Every key out of reach: what is sealed stays shut.
  var locked = false;
  var asks = 0;

  /// The thread key in use: a device that joined unapproved moves it on.
  var session = 0;

  @override
  bool sameKey(String a, String b) => a.split(':')[1] == b.split(':')[1];

  void dispose() => _arrivals.close();

  /// A thread's key arrived, as the keys would say.
  void arrive(String threadId) => _arrivals.add(threadId);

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
    // as the real keys do: nothing seals while they don't run
    if (!keysRunning) throw StateError('device keys are off');
    if (sealFails case final Object failure) throw failure;
    seals++;
    if (sealing case final Completer<void> waiting) {
      sealing = null;
      await waiting.future;
    }
    return 'sealed:$session:$kind:$itemId:${base64.encode(utf8.encode(jsonEncode(fields)).reversed.toList())}';
  }

  /// Holds every opening until a test lets it go.
  Completer<void>? opening;

  /// What sealing throws, when a test says.
  Object? sealFails;

  /// Holds the next sealing until a test lets it go.
  Completer<void>? sealing;
  var seals = 0;

  @override
  Future<bool> sealsAnew(
    String threadId,
    String content, {
    required String userId,
    String? fingerprint,
    DateTime? sealedAt,
  }) async {
    if (asking case final Completer<void> waiting) {
      asking = null;
      await waiting.future;
    }
    return content.split(':')[1] != '$session';
  }

  /// Holds the next ask whether to seal again until a test lets it go.
  Completer<void>? asking;

  @override
  Future<List<OpenedEntry>> openForTwo(String threadId, String kind, List<SealedForTwo> items) async {
    await opening?.future;
    if (locked) return [for (final _ in items) const LockedEntry()];
    return [
      for (final item in items)
        switch (item.content.split(':')) {
          ['sealed', _, final String sealedKind, final String id, final String body]
              when sealedKind == kind && id == item.id =>
            ReadEntry(jsonDecode(utf8.decode(base64.decode(body).reversed.toList())) as Map<String, dynamic>),
          _ => const RefusedEntry(),
        },
    ];
  }

  @override
  Future<void> askForTwo(String threadId, List<SealedForTwo> items, {String? fingerprint}) async => asks++;

  /// What handing the keys over to someone throws, by whom, when a test says.
  final shareFails = <String, Object>{};

  @override
  Future<void> share(String threadId, {required String userId, String? fingerprint}) async {
    if (shareFails[userId] case final Object failure) throw failure;
    shared.add('$threadId $userId');
  }
}

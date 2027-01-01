import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:heart_state/src/sync_worker.dart';

import 'test_utils.dart';

/// Body numbers (#910): sealed here, kept here, sent when the server can be
/// reached, and read back from its feed.
void main() {
  late _Server server;
  late _Store store;
  late _Cipher cipher;
  late RemoteAccess access;
  late List<Object> errors;
  late Body body;
  var ids = 0;
  var minute = 0;

  const me = 'whiskers';
  const weight = KnownField(.bodyWeight);
  const waist = KnownField(.waist);
  final monday = DateTime(2026, 12, 28);
  final tuesday = DateTime(2026, 12, 29);

  Body build({String userId = me, Duration? deadline, Duration Function()? elapsed}) {
    return Body(
      service: server,
      local: store,
      cipher: cipher,
      remote: access,
      deadline: deadline,
      elapsed: elapsed,
      onError: (error, {stacktrace}) => errors.add(error),
      newId: () => 'e${ids++}',
      now: () => DateTime.utc(2026, 12, 29, 9, minute++),
    )..userId = userId;
  }

  setUp(() {
    ids = 0;
    minute = 0;
    server = _Server();
    store = _Store();
    cipher = _Cipher();
    access = RemoteAccess(hasToken: () => true, failures: testFailures)..account = true;
    errors = [];
    body = build();
  });

  tearDown(() async {
    await body.flush();
    await pumpEventQueue();
    body.dispose();
    cipher.dispose();
  });

  test('#937w5-0 a change whose send ran past its deadline holds its row until it lands, and that answer applies: one entry', () {
    fakeAsync((async) {
      body.dispose();
      body = build(deadline: const Duration(seconds: 1), elapsed: () => async.elapsed);
      server.hold = Completer();
      final hold = server.hold!;
      unawaited(body.log(weight, monday, 64));
      async.elapse(const Duration(seconds: 2));
      // the server took it after all, the answer too late to apply
      server.hold = null;
      hold.complete();
      async.elapse(const Duration(seconds: 10));
      expect(server.entries, hasLength(1));
      expect(body.latest(weight)?.pending, isFalse, reason: 'its late answer applied');
    });
  });

  test('#937w5-0 a removal that ran past its deadline and landed late is done', () {
    fakeAsync((async) {
      unawaited(body.log(weight, monday, 64));
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 1));
      body.dispose();
      body = build(deadline: const Duration(seconds: 1), elapsed: () => async.elapsed);
      unawaited(body.load());
      async.elapse(const Duration(seconds: 1));
      server.hold = Completer();
      final hold = server.hold!;
      unawaited(body.remove(body.latest(weight)!.id));
      async.elapse(const Duration(seconds: 2));
      server.hold = null;
      hold.complete();
      async.elapse(const Duration(seconds: 10));
      expect(server.entries, isEmpty);
      expect(body.latest(weight), isNull);
      expect(errors, isEmpty);
    });
  });

  test('#937d-1 an entry owed while offline goes once the network is back, with nothing done', () {
    fakeAsync((async) {
      body.dispose();
      body = build(elapsed: () => async.elapsed);
      server.offline = true;
      unawaited(body.log(weight, monday, 64));
      async.elapse(const Duration(seconds: 1));
      expect(server.entries, isEmpty);
      // back: nobody touches the app
      server.offline = false;
      async.elapse(const Duration(seconds: 20));
      expect(server.entries, hasLength(1));
      expect(body.latest(weight)?.pending, isFalse);
    });
  });

  test('#937d-1 an entry owed while offline goes as soon as another area hears the server again', () {
    fakeAsync((async) {
      body.dispose();
      body = build(elapsed: () => async.elapsed);
      server.offline = true;
      unawaited(body.log(weight, monday, 64));
      async.elapse(const Duration(seconds: 1));
      server.offline = false;
      // another area's worker, offline too, gets an answer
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
      expect(server.entries, hasLength(1), reason: 'woken by the other area, before its own retry');
    });
  });

  test('#937d-2 Body hearing the server again wakes another area stopped offline', () {
    fakeAsync((async) {
      body.dispose();
      body = build(elapsed: () => async.elapsed);
      // both offline: Body with an entry owed, another area with a job of
      // its own, which tries again only when woken
      server.offline = true;
      unawaited(body.log(weight, monday, 64));
      final other = SyncWorker(offlineRetry: const []);
      addTearDown(other.dispose);
      var tries = 0;
      unawaited(other.enqueue('other', (_) async => ++tries == 1 ? JobOutcome.offline : JobOutcome.done));
      async.elapse(const Duration(seconds: 1));
      expect(tries, 1);
      // the network back: Body's own try is answered, and says so
      server.offline = false;
      async.elapse(const Duration(seconds: 16));
      expect(server.entries, hasLength(1));
      expect(tries, 2, reason: 'woken by Body hearing the server');
    });
  });

  test('#937w6-0 a read of the feed past its deadline gives up: the load ends, what is held still shown', () {
    fakeAsync((async) {
      unawaited(body.log(weight, monday, 64));
      async.elapse(const Duration(seconds: 1));
      body.dispose();
      body = build(deadline: const Duration(seconds: 1), elapsed: () => async.elapsed);
      server.holdPage = Completer();
      var loaded = false;
      unawaited(body.load().whenComplete(() => loaded = true));
      async.elapse(const Duration(seconds: 3));
      expect(loaded, isTrue, reason: 'not waited on past its deadline');
      expect(body.latest(weight)?.value, 64);
    });
  });

  test('#937w6-1 a goal moved past where it stands starts again from there: its way is the new one', () async {
    await body.log(weight, DateTime.utc(2026, 12, 1), 80);
    await body.setGoal(weight, 95);
    await body.log(weight, monday, 90);
    // now to lose: from 90, not from the 80 the old one started at
    await body.setGoal(weight, 85);
    expect(body.startOf(body.goalOf(weight)!), 90);
  });

  test('#937w6-1 a goal moved on the same side keeps where it started', () async {
    await body.log(weight, DateTime.utc(2026, 12, 1), 90);
    await body.setGoal(weight, 85);
    await body.log(weight, monday, 88);
    await body.setGoal(weight, 84);
    expect(body.startOf(body.goalOf(weight)!), 90);
  });

  test('#937w6-4 the keys are handed over again only after a seal made a new one, once a load otherwise', () async {
    await body.load();
    await body.flush();
    final shares = cipher.shares;
    // the first entry makes the account's note key: handed over before it goes
    await body.log(weight, monday, 64);
    await body.flush();
    expect(cipher.shares, shares + 1);
    // the next is under the same key: nothing more to hand over
    await body.log(weight, DateTime.utc(2026, 12, 22), 65);
    await body.flush();
    expect(cipher.shares, shares + 1);
  });

  test("#937w5-2 a change sent while a whole read walks stays, whatever the walk's last page lists", () async {
    server.pageSize = 1;
    server.entries['x1'] = _Cipher.entry('x1', {'k': 'value', 'f': 'waist', 'd': '2026-12-28', 'v': 72});
    server.entries['x2'] = _Cipher.entry('x2', {'k': 'value', 'f': 'waist', 'd': '2026-12-27', 'v': 73});
    server.holdPage = Completer();
    final page = server.holdPage!;
    final loading = body.load();
    await pumpEventQueue(times: 50);
    // logged and sent while the first page is out; the pages after it were
    // read as the server stood before it landed
    server.listBefore = true;
    await body.log(weight, monday, 64);
    page.complete();
    await loading;
    await pumpEventQueue(times: 50);
    expect(body.latest(weight)?.value, 64);
  });

  test("#937w5-4 a change kept as the account signed out is sent on that account's next load", () async {
    store.holdStore = Completer();
    final keeping = store.holdStore!;
    final logging = body.log(weight, monday, 64);
    await pumpEventQueue();
    body.userId = null;
    keeping.complete();
    await logging;
    body.userId = me;
    await body.load();
    await body.flush();
    expect(server.entries, hasLength(1));
  });

  test('#937w5-5 a read of the feed that gets no answer ends quietly', () async {
    server.readFails = Exception('no route to host');
    await body.load();
    expect(errors, isEmpty);
  });

  test('a value is kept here sealed, shown at once, and sent', () async {
    await body.log(weight, monday, 63.8);

    expect(body.latest(weight)?.value, 63.8);
    final stored = store.entries[me]!.values.single;
    expect(stored.pending, isTrue);
    expect(stored.entry.content, isNot(contains('63.8')));
    await body.flush();

    expect(server.entries.values.single.content, stored.entry.content);
    expect(store.entries[me]!.values.single.pending, isFalse);
    expect(cipher.shares, greaterThan(0), reason: "the account's other devices get the key before it goes");
  });

  test('offline, it waits here and goes on the next read', () async {
    access.account = false;
    await body.log(weight, monday, 63.8);
    await body.flush();
    expect(server.entries, isEmpty);
    expect(body.latest(weight)?.pending, isTrue);

    access.account = true;
    await body.load();
    expect(server.entries, hasLength(1));
    expect(body.latest(weight)?.pending, isFalse);
  });

  test('a day logged again is the same entry, and the history keeps each day once', () async {
    await body.log(weight, monday, 64);
    await body.log(weight, tuesday, 63.5);
    await body.log(weight, tuesday, 63.2);

    expect([for (final each in body.valuesOf(weight)) each.value], [64, 63.2]);
    expect(body.previous(weight)?.value, 64);
    expect(store.entries[me], hasLength(2));
  });

  test('goals are entries too, one a field', () async {
    await body.setGoal(waist, 70, by: DateTime(2027, 3, 1));
    await body.setGoal(waist, 68);

    expect(body.goalOf(waist)?.target, 68);
    expect(body.goalOf(waist)?.by, isNull);
    expect(store.entries[me], hasLength(1));
    expect(body.valuesOf(waist), isEmpty);

    await body.removeGoal(waist);
    expect(body.goalOf(waist), isNull);
  });

  test('#937r10-7 a goal kept with no start keeps the one it had when only its date changes', () async {
    server.entries['x1'] = _Cipher.entry('x1', {'k': 'value', 'f': 'waist', 'd': '2026-12-20', 'v': 80});
    server.entries['x2'] = _Cipher.entry('x2', {'k': 'value', 'f': 'waist', 'd': '2026-12-28', 'v': 68});
    // set elsewhere, before goals kept where they started
    server.entries['g1'] = SealedEntry(
      id: 'g1',
      content: _Cipher.sealed('g1', {'k': 'goal', 'f': 'waist', 't': 70}),
      updatedAt: DateTime.utc(2026, 12, 25),
    );
    await body.load();
    expect(body.goalOf(waist)?.start, isNull);
    expect(body.startOf(body.goalOf(waist)!), 80, reason: 'the last value before it was set');
    await body.setGoal(waist, 70, by: DateTime(2027, 3, 1));
    expect(body.goalOf(waist)?.start, 80, reason: "today's value is past the target: never the start");
  });

  test('#937r11-4 keys starting during a show, and Body gone before it ends, notify no one', () async {
    final started = _Running();
    body.dispose();
    cipher.running = false;
    body = Body(
      service: server,
      local: store,
      cipher: cipher,
      remote: access,
      keys: started,
      onError: (error, {stacktrace}) => errors.add(error),
      newId: () => 'e${ids++}',
      now: () => DateTime.utc(2026, 12, 29, 9, minute++),
    )..userId = me;
    server.entries['x1'] = _Cipher.entry('x1', {'k': 'value', 'f': 'waist', 'd': '2026-12-28', 'v': 72});
    cipher.hold = Completer();
    final hold = cipher.hold!;
    final loading = body.load();
    await pumpEventQueue();
    // the keys start while that show waits; Body goes before it ends
    cipher.running = true;
    started.ping();
    final gone = body;
    body = build();
    gone.dispose();
    hold.complete();
    await loading;
    await pumpEventQueue();
    expect(errors, isEmpty);
  });

  test('#937w1-1 out of reach with an entry owed, a load still ends, its read tried', () async {
    access.account = false;
    await body.log(weight, monday, 64);
    access.account = true;
    // the send finds the server out of reach: the worker stops
    server.refuse[body.latest(weight)!.id] = Exception('no route to host');
    await body.flush();
    expect(body.latest(weight)?.pending, isTrue);
    final reads = server.calls.where((each) => each.startsWith('get')).length;
    // and still is when the app loads again
    server.refuse[body.latest(weight)!.id] = Exception('no route to host');
    await body.load().timeout(const Duration(seconds: 2));
    expect(body.status, isNot(CoachingStatus.loading));
    expect(server.calls.where((each) => each.startsWith('get')).length, greaterThan(reads), reason: 'the read went');
  });

  test('#937w1-2 a change the device fails to keep is neither shown nor sent', () async {
    store.storeFails = StateError('disk full');
    await expectLater(body.log(weight, monday, 64), throwsStateError);
    store.storeFails = null;
    await body.flush();
    expect(body.valuesOf(weight), isEmpty);
    expect(server.entries, isEmpty);
  });

  test('#937w1-2 a removal the device fails to keep leaves the value', () async {
    await body.log(weight, monday, 64);
    await body.flush();
    store.storeFails = StateError('disk full');
    await expectLater(body.remove(body.latest(weight)!.id), throwsStateError);
    store.storeFails = null;
    await body.flush();
    expect(body.latest(weight)?.value, 64);
    expect(server.entries, hasLength(1));
  });

  test("#937w1-3 the note keys' handing over, once it failed, is tried again before the change goes", () async {
    cipher.shareFails = Exception('no route to host');
    await body.log(weight, monday, 64);
    await pumpEventQueue(times: 50);
    final shares = cipher.shares;
    expect(server.entries, isEmpty);
    await body.flush();
    expect(cipher.shares, shares + 1, reason: 'tried again');
    expect(server.entries, hasLength(1));
  });

  test('#937w2-4 the note keys are handed over once a load, on the worker, not again beside the first send', () async {
    access.account = false;
    await body.log(weight, monday, 64);
    access.account = true;
    final shares = cipher.shares;
    await body.load();
    await body.flush();
    expect(cipher.shares, shares + 1);
  });

  test("#937w2-5 a change waits while the keys can't reach the other devices: never sent ahead of them", () async {
    cipher.shareFails = Exception('no route to host');
    await body.log(weight, monday, 64);
    await pumpEventQueue(times: 50);
    expect(server.entries, isEmpty);
    expect(body.latest(weight)?.pending, isTrue);
    await body.flush();
    expect(server.entries, hasLength(1), reason: 'the keys went, then the change');
  });

  test('#937w2-1 a page read for an account that signed out is never taken into the next one', () async {
    server.entries['x1'] = _Cipher.entry('x1', {'k': 'value', 'f': 'waist', 'd': '2026-12-28', 'v': 72});
    // the launch's own read goes; the one after the page waits
    store.readsBeforeHold = 1;
    store.hold = Completer();
    final loading = body.load();
    await pumpEventQueue(times: 50);
    body.onSignOut();
    body.userId = 'dana';
    store.hold!.complete();
    await loading;
    await pumpEventQueue();
    // dana writes something of their own, offline
    access.account = false;
    await body.log(weight, monday, 60);
    expect(body.valuesOf(waist), isEmpty, reason: "whiskers' waist is never dana's");
  });

  test('#937rules-3 a change written while the feed walks goes before its next page', () async {
    for (var day = 1; day <= 3; day++) {
      server.entries['x$day'] = _Cipher.entry('x$day', {
        'k': 'value',
        'f': 'waist',
        'd': '2026-12-2$day',
        'v': 70 + day,
      });
    }
    server.pageSize = 1;
    server.holdPage = Completer();
    final page = server.holdPage!;
    final loading = body.load();
    await pumpEventQueue(times: 50);
    // a change, while the first page is out
    await body.log(weight, monday, 64);
    page.complete();
    await loading;
    final put = server.calls.indexWhere((each) => each.startsWith('put'));
    final second = server.calls.indexOf('get 1');
    expect(put, lessThan(second), reason: 'the change ahead of the walk');
  });

  test("#937w4-1 an old account's page landing late never ends the next account's read", () async {
    server.holdPage = Completer();
    final page = server.holdPage!;
    unawaited(body.load());
    await pumpEventQueue(times: 50);
    // another account, while the first one's page is out
    body.userId = 'someone-else';
    final loading = body.load();
    await pumpEventQueue(times: 5);
    page.complete();
    await loading;
    expect(body.status, CoachingStatus.loaded);
  });

  test('#937rules-4 a feed read finds the gate shut when its turn comes, and asks nothing', () async {
    // a send out, holding, and the feed queued behind it
    access.account = false;
    await body.log(weight, monday, 64);
    access.account = true;
    server.hold = Completer();
    final hold = server.hold!;
    final loading = body.load();
    await pumpEventQueue(times: 50);
    // the account goes while the send is out
    access.account = false;
    final reads = server.calls.where((each) => each.startsWith('get')).length;
    hold.complete();
    await loading;
    expect(server.calls.where((each) => each.startsWith('get')).length, reads);
  });

  test("#937w3-2 the keys' handing over waits for the keys, and says nothing meanwhile", () async {
    final started = _Running();
    body.dispose();
    cipher.running = false;
    body = Body(
      service: server,
      local: store,
      cipher: cipher,
      remote: access,
      keys: started,
      onError: (error, {stacktrace}) => errors.add(error),
      newId: () => 'e${ids++}',
      now: () => DateTime.utc(2026, 12, 29, 9, minute++),
    )..userId = me;
    await body.load();
    await pumpEventQueue(times: 50);
    expect(errors, isEmpty, reason: 'keys not yet running is no failure');
    cipher.running = true;
    started.ping();
    await pumpEventQueue(times: 50);
    expect(cipher.shares, 1, reason: 'handed over once they run');
  });

  test("#937w4-3 with Body never loaded, the keys' start hands nothing over", () async {
    final started = _Running();
    body.dispose();
    cipher.running = false;
    body = Body(
      service: server,
      local: store,
      cipher: cipher,
      remote: access,
      keys: started,
      onError: (error, {stacktrace}) => errors.add(error),
      newId: () => 'e${ids++}',
      now: () => DateTime.utc(2026, 12, 29, 9, minute++),
    )..userId = me;
    cipher.running = true;
    started.ping();
    await pumpEventQueue(times: 50);
    expect(cipher.shares, 0, reason: 'Body off: nothing of it runs');
  });

  test("#937w3-3 the keys' handing over out of reach stops the worker and says nothing", () async {
    cipher.shareFails = Exception('no route to host');
    await body.log(weight, monday, 64);
    await pumpEventQueue(times: 50);
    expect(errors, isEmpty);
    expect(body.latest(weight)?.pending, isTrue);
    expect(server.entries, isEmpty);
  });

  test("#937w4-2 the keys' handing over failing on this device is said, never taken for no network", () async {
    cipher.shareFails = const KeyFailure('vault_locked');
    await body.log(weight, monday, 64);
    await pumpEventQueue(times: 50);
    expect(errors, contains(isA<KeyFailure>()), reason: 'not the network: said');
  });

  test("#937w4-4 the keys' handing over refused is said once a load, however many changes wait on it", () async {
    cipher
      ..shareFails = refusedAs({'code': 'bad_request'}, status: 400)
      ..shareKeepsFailing = true;
    await body.log(weight, monday, 64);
    await body.log(weight, DateTime.utc(2026, 12, 22), 65);
    await body.log(weight, DateTime.utc(2026, 12, 15), 66);
    await body.flush();
    await pumpEventQueue(times: 50);
    expect(errors.whereType<ServerRefusal>(), hasLength(1));
    expect(server.entries, isEmpty, reason: 'none sent ahead of the keys');
  });

  test('#937w4-5 a change not kept puts back the one before, still owed and still sent', () async {
    access.account = false;
    await body.log(weight, monday, 64);
    access.account = true;
    store.holdStore = Completer();
    final keeping = store.holdStore!;
    store.storeFails = StateError('disk full');
    final changing = body.log(weight, monday, 65);
    await pumpEventQueue();
    // its send runs meanwhile, and lets the change's keeping queue it
    unawaited(body.flush());
    await pumpEventQueue(times: 50);
    keeping.complete();
    await expectLater(changing, throwsStateError);
    store.storeFails = null;
    await pumpEventQueue(times: 50);
    expect(server.entries, hasLength(1), reason: 'the one kept goes');
  });

  test("#937w3-4 a change whose keeping is on its way isn't sent ahead of it", () async {
    store.holdStore = Completer();
    final keeping = store.holdStore!;
    store.storeFails = StateError('disk full');
    final logging = body.log(weight, monday, 64);
    await pumpEventQueue();
    // anything that sends, meanwhile
    unawaited(body.flush());
    await pumpEventQueue(times: 50);
    keeping.complete();
    await expectLater(logging, throwsStateError);
    store.storeFails = null;
    await body.flush();
    expect(server.entries, isEmpty, reason: "never sent: it wasn't kept");
  });

  test('a removal hides it at once, and goes when it can', () async {
    await body.log(weight, monday, 64);
    await body.flush();
    access.account = false;

    await body.remove(body.latest(weight)!.id);
    expect(body.valuesOf(weight), isEmpty);
    expect(server.entries, hasLength(1));

    access.account = true;
    await body.flush();
    expect(server.entries, isEmpty);
    expect(store.entries[me], isEmpty);
  });

  test('a removal the server says a later change outlived keeps that change', () async {
    await body.log(weight, monday, 64);
    await body.flush();
    final id = body.latest(weight)!.id;
    server.stands = true;

    await body.remove(id);
    await body.flush();

    expect(store.entries[me]![id]!.deleted, isFalse);
    expect(body.latest(weight)?.value, 64);
  });

  test('another device\'s entries arrive by the feed, its removals too, page by page', () async {
    server.pageSize = 1;
    server.entries['x1'] = _Cipher.entry('x1', {'k': 'value', 'f': 'waist', 'd': '2026-12-28', 'v': 72});
    server.entries['x2'] = _Cipher.entry('x2', {'k': 'value', 'f': 'waist', 'd': '2026-12-29', 'v': 71.5});

    await body.load();
    expect([for (final each in body.valuesOf(waist)) each.value], [72, 71.5]);
    expect(store.cursors[me], isNotNull);

    server.removed['x1'] = DateTime.utc(2026, 12, 29, 10);
    server.entries.remove('x1');
    await body.load();
    expect([for (final each in body.valuesOf(waist)) each.value], [71.5]);
  });

  test('a stale cursor reads the feed again from the beginning', () async {
    server.entries['x1'] = _Cipher.entry('x1', {'k': 'value', 'f': 'waist', 'd': '2026-12-28', 'v': 72});
    store.cursors[me] = 'from-before-a-move';

    await body.load();

    expect(server.calls, ['get from-before-a-move', 'get ']);
    expect(body.latest(waist)?.value, 72);
    expect(errors, isEmpty);
  });

  test('a stale cursor after a send keeps what was just sent, and every row until the read is whole', () async {
    server.entries['x1'] = _Cipher.entry('x1', {'k': 'value', 'f': 'waist', 'd': '2026-12-28', 'v': 72});
    store.cursors[me] = 'from-before-a-move';
    store.entries[me] = {
      'gone': (
        entry: _Cipher.entry('gone', {'k': 'value', 'f': 'hips', 'd': '2026-12-01', 'v': 90}),
        pending: false,
        deleted: false,
      ),
    };
    access.account = false;
    await body.log(weight, monday, 64);
    access.account = true;

    await body.load();

    expect(body.latest(weight)?.value, 64, reason: 'sent during the load, and kept through the start over');
    expect(body.latest(waist)?.value, 72);
    expect(
      store.entries[me]!.keys,
      isNot(contains('gone')),
      reason: 'not on the server: forgotten once the read is whole',
    );
  });

  test('a read cut short after a stale cursor forgets nothing', () async {
    store.cursors[me] = 'from-before-a-move';
    store.entries[me] = {
      'held': (
        entry: _Cipher.entry('held', {'k': 'value', 'f': 'hips', 'd': '2026-12-01', 'v': 90}),
        pending: false,
        deleted: false,
      ),
    };
    server.failFrom = 2;

    await body.load();

    expect(body.latest(const KnownField(.hips))?.value, 90);
  });

  test('a page this build cannot read all of keeps the place before it', () async {
    server.entries['x1'] = _Cipher.entry('x1', {'k': 'value', 'f': 'waist', 'd': '2026-12-28', 'v': 72});
    server.unread.add({'id': 'x2'});

    await body.load();

    expect(body.latest(waist)?.value, 72);
    expect(store.cursors[me], isNull);
  });

  test('a removal elsewhere does not take a change made here while the last one travelled', () async {
    await body.log(weight, monday, 64);
    final id = body.latest(weight)!.id;
    server.refuse[id] = refusedAs({'code': 'entry_removed'}, status: 409);
    server.hold = Completer();
    final travelling = body.flush();
    await pumpEventQueue();
    await body.log(weight, monday, 65);
    server.hold!.complete();
    await travelling;

    expect(body.latest(weight)?.value, 65);
    expect(server.entries.keys, [id], reason: 'the later change went after the refusal');
  });

  test('#935-8 a removal elsewhere that the device fails to take is reported, and the pass goes on', () async {
    // written offline, both waiting to go
    access.account = false;
    await body.log(weight, monday, 64);
    await body.log(waist, monday, 71);
    final id = body.latest(weight)!.id;
    server.refuse[id] = refusedAs({'code': 'entry_removed'}, status: 409);
    store.deleteFails = StateError('disk full');

    access.account = true;
    await body.flush();

    expect(errors, contains(isA<StateError>()));
    expect(server.entries.keys, contains(body.latest(waist)!.id), reason: 'the rest of the pass still went');
  });

  test('two entries for one day: the later shows, a new value takes both, and removing it leaves none', () async {
    server.entries['x1'] = SealedEntry(
      id: 'x1',
      content: _Cipher.sealed('x1', {'k': 'value', 'f': 'bodyWeight', 'd': '2026-12-28', 'v': 63}),
      updatedAt: DateTime.utc(2026, 12, 28, 8),
    );
    server.entries['x2'] = SealedEntry(
      id: 'x2',
      content: _Cipher.sealed('x2', {'k': 'value', 'f': 'bodyWeight', 'd': '2026-12-28', 'v': 64}),
      updatedAt: DateTime.utc(2026, 12, 28, 9),
    );
    await body.load();
    expect(body.latest(weight)?.value, 64);

    await body.log(weight, monday, 65);
    await body.flush();
    expect(server.entries.keys, ['x2'], reason: 'the older one was merged into the one written');

    await body.remove('x2');
    await body.flush();
    expect(body.valuesOf(weight), isEmpty);
    expect(server.entries, isEmpty);
  });

  test('an older show finishing last never puts back a stale copy', () async {
    await body.log(weight, monday, 64);
    server.entries['x1'] = _Cipher.entry('x1', {'k': 'value', 'f': 'waist', 'd': '2026-12-28', 'v': 72});
    // the read's show waits on opening; a later one, from a log, doesn't
    final opening = cipher.hold = Completer();
    final reading = body.load();
    await pumpEventQueue();
    await body.log(weight, monday, 66);
    opening.complete();
    await reading;

    expect(body.latest(weight)?.value, 66);
  });

  test('a change the server says was removed elsewhere is dropped', () async {
    await body.log(weight, monday, 64);
    server.refuse[body.latest(weight)!.id] = refusedAs({'code': 'entry_removed'}, status: 409);

    await body.flush();

    expect(body.valuesOf(weight), isEmpty);
    expect(store.entries[me], isEmpty);
  });

  test('a kind this build doesn\'t know is kept and never shown', () async {
    server.entries['x1'] = _Cipher.entry('x1', {'k': 'photo', 'f': 'waist'});
    server.entries['x2'] = _Cipher.entry('x2', {'k': 'value', 'f': 'somethingNew', 'd': '2026-12-28', 'v': 1});

    await body.load();

    expect(body.isEmpty, isTrue);
    expect(store.entries[me], hasLength(2));
  });

  test("a coach's own field is charted by its id, under the name it came with", () async {
    const steps = CustomField(id: 'f1', name: 'Steps a day', unit: 'steps');
    await body.log(steps, monday, 8000);

    expect(body.fields, [steps]);
    expect(body.latest(const CustomField(id: 'f1', name: 'renamed'))?.value, 8000);
  });

  test('locked entries are counted, asked for, and shown once the key comes', () async {
    server.entries['x1'] = SealedEntry(id: 'x1', content: 'locked', updatedAt: DateTime.utc(2026, 12, 29));

    await body.load();
    expect(body.locked, 1);
    expect(cipher.receives, 1);

    cipher.unlocked = true;
    cipher.arrive();
    await pumpEventQueue();
    expect(body.locked, 0);
    expect(body.latest(weight)?.value, 60);
  });

  test('what showed locked before the keys started opens once they run', () async {
    final keys = ChangeNotifier();
    addTearDown(keys.dispose);
    body.dispose();
    // a cold launch: the keys not yet started
    cipher.running = false;
    body = Body(
      service: server,
      local: store,
      cipher: cipher,
      remote: access,
      keys: keys,
      newId: () => 'e${ids++}',
      now: () => DateTime.utc(2026, 12, 29, 9, minute++),
    )..userId = me;
    server.entries['x1'] = SealedEntry(id: 'x1', content: 'locked', updatedAt: DateTime.utc(2026, 12, 29));
    await body.load();
    expect(body.locked, 1);

    // no key arrives: the keys only start
    cipher.unlocked = true;
    cipher.running = true;
    keys.notifyListeners();
    await pumpEventQueue();

    expect(body.locked, 0);
  });

  test("#937r2-6 the keys' other news, once they run, opens nothing again", () async {
    final keys = ChangeNotifier();
    addTearDown(keys.dispose);
    body.dispose();
    body = Body(
      service: server,
      local: store,
      cipher: cipher,
      remote: access,
      keys: keys,
      newId: () => 'e${ids++}',
      now: () => DateTime.utc(2026, 12, 29, 9, minute++),
    )..userId = me;
    server.entries['x1'] = SealedEntry(id: 'x1', content: 'locked', updatedAt: DateTime.utc(2026, 12, 29));
    await body.load();
    expect(body.locked, 1);
    final opened = cipher.opens;

    // a message, a vouch, a device read: the keys were running all along
    for (var i = 0; i < 3; i++) {
      keys.notifyListeners();
      await pumpEventQueue();
    }
    expect(cipher.opens, opened);
  });

  test('#937r4-3 keys that start while the first show is opening entries open them once it ends', () async {
    final keys = ChangeNotifier();
    addTearDown(keys.dispose);
    body.dispose();
    cipher.running = false;
    body = Body(
      service: server,
      local: store,
      cipher: cipher,
      remote: access,
      keys: keys,
      newId: () => 'e${ids++}',
      now: () => DateTime.utc(2026, 12, 29, 9, minute++),
    )..userId = me;
    store.entries[me] = {
      'x1': (
        entry: SealedEntry(id: 'x1', content: 'locked', updatedAt: DateTime.utc(2026, 12, 29)),
        pending: false,
        deleted: false,
      ),
    };
    access.account = false;
    // the first show of what is held, on its way and still locked, as the
    // keys start
    cipher.hold = Completer();
    final hold = cipher.hold!;
    final loading = body.load();
    await pumpEventQueue();
    cipher.running = true;
    cipher.unlocked = true;
    keys.notifyListeners();
    await pumpEventQueue();
    hold.complete();
    await loading;
    await pumpEventQueue();
    expect(body.locked, 0);
  });

  test('signing out forgets what was shown', () async {
    await body.log(weight, monday, 64);
    body.onSignOut();
    expect(body.isEmpty, isTrue);
    expect(body.userId, isNull);
  });
}

class _Server implements RemoteEntryService {
  final entries = <String, SealedEntry>{};
  final removed = <String, DateTime>{};
  final calls = <String>[];
  final refuse = <String, Object>{};
  var pageSize = 100;

  /// Entries this build can't read, sent with the first page.
  final unread = <Map>[];

  /// A put waits here.
  Completer<void>? hold;

  /// From this call on, reads fail.
  int? failFrom;

  /// Whether what lands from now on is left out of the feed's pages, as a
  /// snapshot read before it would.
  var listBefore = false;
  final unlisted = <String>{};

  /// No network at all: every write fails unanswered.
  var offline = false;

  /// What the next read of the feed throws, when a test says.
  Object? readFails;

  /// A removal answers that a later change stands.
  var stands = false;

  /// The next page read waits here.
  Completer<void>? holdPage;

  @override
  Future<SealedEntryChanges> getSealedEntries({String? since, int? limit}) async {
    calls.add('get ${since ?? ''}');
    if (holdPage case final Completer<void> hold) {
      holdPage = null;
      await hold.future;
    }
    if (failFrom case final int from when calls.length >= from) throw const ServerFailed();
    if (readFails case final Object failure) {
      readFails = null;
      throw failure;
    }
    if (since == 'from-before-a-move') throw refusedAs({'code': 'stale_cursor'}, status: 400);
    final start = int.tryParse(since ?? '') ?? 0;
    // as the server's snapshot stood: what landed after it isn't listed
    final all = entries.values.where((each) => !unlisted.contains(each.id)).toList();
    final end = (start + pageSize).clamp(0, all.length);
    return SealedEntryChanges(
      entries: all.sublist(start.clamp(0, all.length), end),
      unread: [...unread],
      deleted: [for (final MapEntry(key: id, value: at) in removed.entries) (id: id, deletedAt: at)],
      cursor: '$end',
      hasMore: end < all.length,
    );
  }

  @override
  Future<SealedEntry> putSealedEntry(SealedEntry entry) async {
    if (offline) throw Exception('Connection failed');
    calls.add('put ${entry.id}');
    if (listBefore) unlisted.add(entry.id);
    await hold?.future;
    // once: the next put of it is a new change
    if (refuse.remove(entry.id) case final Object refusal) throw refusal;
    return entries[entry.id] = entry;
  }

  @override
  Future<SealedEntry?> deleteSealedEntry(String id, {required DateTime at}) async {
    calls.add('delete $id');
    if (stands) return entries[id];
    if (entries.remove(id) == null) throw refusedAs({'code': 'not_found'}, status: 404);
    return null;
  }
}

class _Store implements LocalEntryService {
  final entries = <String, Map<String, StoredEntry>>{};
  final cursors = <String, String>{};

  @override
  Future<List<StoredEntry>> getSealedEntries(String userId) async {
    final read = [...?entries[userId]?.values];
    // a disk takes its time, when a test says
    if (readsBeforeHold case final int left) {
      readsBeforeHold = left - 1;
      if (left == 0) await hold?.future;
    }
    return read;
  }

  /// How many reads go before one waits on [hold].
  int? readsBeforeHold;
  Completer<void>? hold;

  /// What keeping entries throws, when a test says.
  Object? storeFails;

  /// The next keeping of entries waits here.
  Completer<void>? holdStore;

  @override
  Future<void> storeSealedEntries(String userId, Iterable<StoredEntry> stored) async {
    if (holdStore case final Completer<void> hold) {
      holdStore = null;
      await hold.future;
    }
    if (storeFails case final Object failure) throw failure;
    final mine = entries[userId] ??= {};
    for (final each in stored) {
      mine[each.entry.id] = each;
    }
  }

  @override
  Future<void> takeSealedEntries(
    String userId, {
    required Iterable<SealedEntry> entries,
    required Iterable<({String id, DateTime deletedAt})> removed,
    required String? cursor,
  }) async {
    final mine = this.entries[userId] ??= {};
    bool stays(String id, DateTime at) => switch (mine[id]) {
      (entry: final here, pending: false, deleted: _) => here.updatedAt.isAfter(at),
      (entry: _, pending: true, deleted: _) => true,
      null => false,
    };
    for (final (:id, :deletedAt) in removed) {
      if (!stays(id, deletedAt)) mine.remove(id);
    }
    for (final entry in entries) {
      if (!stays(entry.id, entry.updatedAt)) mine[entry.id] = (entry: entry, pending: false, deleted: false);
    }
    switch (cursor) {
      case final String cursor:
        cursors[userId] = cursor;
      case null:
        cursors.remove(userId);
    }
  }

  @override
  Future<String?> getSealedEntriesCursor(String userId) async => cursors[userId];

  @override
  Future<void> forgetSealedEntriesCursor(String userId) async => cursors.remove(userId);

  @override
  Future<void> keepListedSealedEntries(String userId, Set<String> listed) async {
    entries[userId]?.removeWhere((id, each) => !each.pending && !listed.contains(id));
  }

  /// What deleting a row throws, when a test says.
  Object? deleteFails;

  @override
  Future<void> deleteSealedEntry(String userId, String id) async {
    if (deleteFails case final Object failure) throw failure;
    entries[userId]?.remove(id);
  }
}

/// Seals in the clear, marked and reversed, so a test reads what went where
/// and no value shows: the real sealing is DeviceKeys', tested with the
/// library itself.
class _Cipher implements EntryCipher {
  final _arrivals = StreamController<void>.broadcast();
  var shares = 0;
  var receives = 0;
  var unlocked = false;

  /// Whether the device's keys run; what [openEntries] was asked, counted.
  var running = true;
  var opens = 0;

  @override
  bool get keysRunning => running;

  void arrive() => _arrivals.add(null);

  void dispose() => _arrivals.close();

  static String sealed(String id, Map<String, dynamic> fields) {
    return 'sealed:$id:${base64.encode(utf8.encode(jsonEncode(fields)).reversed.toList())}';
  }

  static SealedEntry entry(String id, Map<String, dynamic> fields) {
    return SealedEntry(id: id, content: sealed(id, fields), updatedAt: DateTime.utc(2026, 12, 29));
  }

  @override
  Stream<void> get noteKeys => _arrivals.stream;

  @override
  Future<String> sealEntry(String entryId, Map<String, dynamic> fields) async {
    // the account's first entry makes its note key, as the real keys do
    if (!madeKey) {
      madeKey = true;
      noteKeysMade++;
    }
    return sealed(entryId, fields);
  }

  /// Whether a note key was made yet.
  var madeKey = false;

  @override
  var noteKeysMade = 0;

  /// The next opening waits here; the ones after it don't.
  Completer<void>? hold;

  @override
  Future<List<OpenedEntry>> openEntries(List<SealedEntry> entries) async {
    opens++;
    // what opens is what the keys held when asked
    final unlocked = this.unlocked;
    if (hold case final Completer<void> waiting) {
      hold = null;
      await waiting.future;
    }
    return [
      for (final entry in entries)
        switch (entry.content.split(':')) {
          ['sealed', final String id, final String body] when id == entry.id => ReadEntry(
            jsonDecode(utf8.decode(base64.decode(body).reversed.toList())) as Map<String, dynamic>,
          ),
          ['locked'] when unlocked => const ReadEntry({'k': 'value', 'f': 'bodyWeight', 'd': '2026-12-29', 'v': 60}),
          ['locked'] => const LockedEntry(),
          _ => const RefusedEntry(),
        },
    ];
  }

  @override
  Future<void> shareNoteKeys() async {
    // as the real keys do: nothing to hand over while they don't run
    if (!running) throw StateError('device keys are off');
    shares++;
    if (shareFails case final Object failure) {
      if (!shareKeepsFailing) shareFails = null;
      throw failure;
    }
  }

  /// Whether [shareFails] throws every time, not only the next.
  var shareKeepsFailing = false;

  /// What the next handing over of the note keys throws, when a test says.
  Object? shareFails;

  @override
  Future<void> receive() async => receives++;
}

/// The device's keys starting, as a test says.
class _Running extends ChangeNotifier {
  void ping() => notifyListeners();
}

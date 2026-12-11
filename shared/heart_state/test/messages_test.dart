import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

import 'test_utils.dart';

/// Coaching messages (#556): the inbox, a thread in the server's order, and
/// sending that waits on the device until it can go.
void main() {
  late _Server server;
  late _Store store;
  late _Cipher cipher;
  late RemoteAccess access;
  late List<Object> errors;
  late Messages messages;
  var ids = 0;
  var clock = DateTime.utc(2026, 11, 12, 9);

  const me = 'muffin';
  const coach = 'whiskers';
  const threadId = 't1';

  Messages build() {
    return Messages(
      service: server,
      local: store,
      cipher: cipher,
      remote: access,
      onError: (error, {stacktrace}) => errors.add(error),
      fingerprintFor: (thread) => 'print-${thread.connectionId}',
      newId: () => 'mine-${ids++}',
      now: () => clock,
    )..userId = me;
  }

  setUp(() {
    ids = 0;
    clock = DateTime.utc(2026, 11, 12, 9);
    server = _Server();
    store = _Store();
    cipher = _Cipher();
    access = RemoteAccess(hasToken: () => true)..account = true;
    errors = [];
    server.threads = [
      Thread(
        id: threadId,
        connectionId: 'c1',
        otherId: coach,
        otherName: 'Whiskers',
        unread: 2,
        lastAt: DateTime.utc(2026, 11, 12),
      ),
    ];
    messages = build();
  });

  tearDown(() => cipher.dispose());

  group('the inbox', () {
    test('what the device holds first, then the server\'s, kept for next time', () async {
      store.threads[me] = [Thread(id: 'old', otherName: 'Biscuit')];
      final seen = <List<String>>[];
      messages.addListener(() => seen.add(messages.threads.map((each) => each.id).toList()));

      await messages.load();

      expect(seen.first, ['old']);
      expect(messages.threads.single.id, threadId);
      expect(messages.unread, 2);
      expect(store.threads[me]!.single.id, threadId);
      expect(messages.status, CoachingStatus.loaded);
    });

    test('a connection\'s thread is opened on the server once', () async {
      server.threads = [];

      final first = await messages.threadFor('c9');
      final second = await messages.threadFor('c9');

      expect(identical(first, second), isTrue);
      expect(server.calls.where((each) => each.startsWith('open')), ['open c9']);
    });

    test('nothing goes over the wire with the remote leg closed', () async {
      access.account = false;

      await messages.load();
      await messages.open(threadId);

      expect(server.calls, isEmpty);
    });
  });

  group('keys asked for (#556)', () {
    test("the other person's device is answered, checked against their fingerprint", () async {
      await messages.load();

      expect(await cipher.request(threadId, coach), isTrue);

      expect(cipher.answers, ['t1 tablet print-c1']);
    });

    test("the account's own device is answered with no fingerprint: its own devices are checked by trust", () async {
      await messages.load();

      expect(await cipher.request(threadId, me), isTrue);

      expect(cipher.answers, ['t1 tablet null']);
    });

    test('someone not in the thread, or a thread this account does not hold, is turned down for good', () async {
      await messages.load();

      expect(await cipher.request(threadId, 'stranger'), isTrue);
      expect(await cipher.request('elsewhere', coach), isTrue);

      expect(cipher.answers, isEmpty);
    });

    test('a conversation whose connection ended, or that takes nothing more, answers nothing', () async {
      server.threads = [Thread(id: threadId, otherId: coach, otherName: 'Whiskers')];
      await messages.load();

      expect(await cipher.request(threadId, coach), isTrue);

      expect(cipher.answers, isEmpty);
    });

    test("over or not, the account's own device is answered: what was said there is its to read (#756)", () async {
      server.threads = [Thread(id: threadId, otherId: coach, otherName: 'Whiskers')];
      await messages.load();

      expect(await cipher.request(threadId, me), isTrue);

      expect(cipher.answers, ['t1 tablet null']);
    });

    test('a second request from the same device within a minute is the first one', () async {
      await messages.load();

      await cipher.request(threadId, coach);
      await cipher.request(threadId, coach);
      await cipher.request(threadId, coach, deviceId: 'phone');

      expect(cipher.answers, ['t1 tablet print-c1', 't1 phone print-c1']);
    });

    test('one that arrives before the inbox was read finds the thread on the device', () async {
      store.threads[me] = [Thread(id: threadId, connectionId: 'c1', otherId: coach)];

      expect(await cipher.request(threadId, coach), isTrue);

      expect(cipher.answers, ['t1 tablet print-c1']);
    });

    test('with no account yet, or an answer that fails, the request is kept for later', () async {
      messages.userId = null;
      expect(await cipher.request(threadId, coach), isFalse);

      messages.userId = me;
      await messages.load();
      cipher.answerFails = StateError('offline');
      expect(await cipher.request(threadId, coach), isFalse);
      expect(errors, [isA<StateError>()]);

      cipher.answerFails = null;
      expect(await cipher.request(threadId, coach), isTrue, reason: 'a failure holds nothing back');
      expect(cipher.answers, ['t1 tablet print-c1']);
    });
  });

  group('a thread', () {
    test("opens in the server's order, marks read to the newest, and says whose is whose", () async {
      server.items = [
        _item('a', sender: coach, cursor: 'c1'),
        _item('b', sender: me, cursor: 'c2'),
        _item('c', sender: coach, cursor: 'c3'),
      ];
      await messages.load();

      await messages.open(threadId);

      final thread = messages.thread(threadId);
      expect(thread.messages.map((each) => each.text), ['a', 'b', 'c']);
      expect(thread.messages.map((each) => each.mine), [false, true, false]);
      expect(server.calls.last, 'read t1 c3');
      expect(messages.unread, 0);
    });

    test('what arrived later reads from the newest held, page after page', () async {
      server.items = [_item('a', cursor: 'c1')];
      await messages.load();
      await messages.open(threadId);
      server.items = [_item('a', cursor: 'c1'), _item('b', cursor: 'c2'), _item('c', cursor: 'c3')];
      server.pageSize = 1;

      await messages.arrived(threadId);

      expect(messages.thread(threadId).messages.map((each) => each.text), ['a', 'b', 'c']);
      expect(server.calls.where((each) => each.startsWith('items')), [
        'items t1 newest',
        'items t1 since c1',
        'items t1 since c2',
      ]);
    });

    test('older pages go before what the device holds', () async {
      server.items = [
        for (final each in ['a', 'b', 'c']) _item(each, cursor: 'c-$each'),
      ];
      server.pageSize = 1;
      await messages.load();
      await messages.open(threadId);
      expect(messages.thread(threadId).hasOlder, isTrue);

      await messages.older(threadId);

      expect(messages.thread(threadId).messages.map((each) => each.text), ['b', 'c']);
    });

    test('one sealed under a key not here yet opens when the key arrives', () async {
      server.items = [_item('later', cursor: 'c1')];
      cipher.missing.add('later');
      await messages.load();
      await messages.open(threadId);
      expect(messages.thread(threadId).messages.single.opened, isA<Locked>());

      cipher.missing.clear();
      cipher.arrive(threadId);
      await pumpEventQueue();

      expect(messages.thread(threadId).messages.single.text, 'later');
    });

    test('one shown locked reads the key queue, since no push may have said a key waits there', () async {
      server.items = [_item('queued', cursor: 'c1')];
      cipher.missing.add('queued');
      cipher.queued = {threadId};
      await messages.load();

      await messages.open(threadId);
      await pumpEventQueue();

      expect(cipher.receives, 1);
      expect(messages.thread(threadId).messages.single.text, 'queued');
    });

    test('one that stays locked reads the queue once in a while, not with every read of its thread', () async {
      clock = DateTime.utc(2026, 11, 12, 9);
      server.items = [_item('stuck', cursor: 'c1')];
      cipher.missing.add('stuck');
      await messages.load();

      await messages.open(threadId);
      await messages.pull(threadId);
      await messages.pull(threadId);
      await pumpEventQueue();
      expect(cipher.receives, 1);

      clock = clock.add(const Duration(minutes: 1));
      await messages.pull(threadId);
      expect(cipher.receives, 2);
    });

    test('a read the user asked for, and one for a message locked since, read the queue at once', () async {
      server.items = [_item('stuck', cursor: 'c1')];
      cipher.missing.add('stuck');
      await messages.load();
      await messages.open(threadId);
      await pumpEventQueue();
      expect(cipher.receives, 1);

      await messages.pull(threadId, asked: true);
      expect(cipher.receives, 2);

      server.items = [_item('stuck', cursor: 'c1'), _item('newer', cursor: 'c2')];
      cipher.missing.add('newer');
      await messages.pull(threadId);
      expect(cipher.receives, 3);
      await messages.pull(threadId);
      expect(cipher.receives, 3);
    });

    test('a queue read that failed is not counted: the next read of the thread reads it again', () async {
      server.items = [_item('stuck', cursor: 'c1')];
      cipher.missing.add('stuck');
      await messages.load();
      cipher.receiveFails = StateError('offline');

      await messages.open(threadId);
      await pumpEventQueue();
      expect(cipher.receives, 1);

      await messages.pull(threadId);
      expect(cipher.receives, 2);
    });

    test('one counts as locked only once its key was looked for', () async {
      server.items = [_item('stuck', cursor: 'c1')];
      cipher.missing.add('stuck');
      cipher.holdReceive = Completer();
      await messages.load();

      unawaited(messages.open(threadId));
      await pumpEventQueue();
      expect(messages.thread(threadId).messages.single.opened, isA<Locked>());
      expect(messages.thread(threadId).locked, isEmpty, reason: 'its key may be in the queue');

      cipher.holdReceive!.complete();
      await pumpEventQueue();
      expect(messages.thread(threadId).locked.map((each) => each.id), ['item-stuck']);

      cipher.missing.clear();
      cipher.arrive(threadId);
      await pumpEventQueue();
      expect(messages.thread(threadId).locked, isEmpty);
    });

    test('one whose key was in the queue never counts as locked', () async {
      server.items = [_item('queued', cursor: 'c1')];
      cipher.missing.add('queued');
      cipher.queued = {threadId};
      await messages.load();
      var seen = false;
      messages.addListener(() => seen |= messages.thread(threadId).locked.isNotEmpty);

      await messages.open(threadId);
      await pumpEventQueue();

      expect(seen, isFalse);
    });

    test('coming back to the front reads the inbox and the thread on screen', () async {
      server.items = [_item('first', cursor: 'c1')];
      await messages.load();
      await messages.open(threadId);
      server.items = [...server.items, _item('second', cursor: 'c2')];

      await messages.resume();

      expect(messages.thread(threadId).messages.map((each) => each.text), ['first', 'second']);
    });

    test('coming back before anything read the inbox reads nothing', () async {
      await messages.resume();

      expect(messages.status, CoachingStatus.idle);
    });

    test('one still locked once the queue is read is asked for, and nothing opened is', () async {
      server.items = [_item('open', cursor: 'c1'), _item('stuck', cursor: 'c2')];
      cipher.missing.add('stuck');
      await messages.load();

      await messages.open(threadId);

      await pumpEventQueue();
      expect(cipher.asks, ['t1 item-stuck print-c1']);
    });

    test('nothing locked asks for nothing', () async {
      server.items = [_item('open', cursor: 'c1')];
      await messages.load();

      await messages.open(threadId);

      expect(cipher.asks, isEmpty);
    });

    test('nothing locked reads no queue', () async {
      server.items = [_item('open', cursor: 'c1')];
      await messages.load();

      await messages.open(threadId);

      expect(cipher.receives, 0);
    });

    test('what came before the other person deleted the conversation is gone', () async {
      server.items = [_item('before', cursor: 'c1', createdAt: DateTime.utc(2026, 11, 10))];
      await messages.load();
      await messages.open(threadId);
      server.threads = [Thread(id: threadId, otherId: coach, clearedAt: DateTime.utc(2026, 11, 11), clearedBy: coach)];
      server.items = [_item('after', cursor: 'c2', createdAt: DateTime.utc(2026, 11, 12))];

      await messages.cleared(threadId);

      expect(messages.thread(threadId).messages.map((each) => each.text), ['after']);
      expect(store.items[me]!.map((each) => each.item.id), ['item-after'], reason: 'gone from the device too');
    });

    test('deleting it here asks the server, and forgets it on the device, what waits to be sent aside', () async {
      server.items = [_item('a', cursor: 'c1', createdAt: DateTime.utc(2026, 11, 10))];
      await messages.load();
      await messages.open(threadId);
      access.account = false;
      await messages.send(threadId, 'unsent');
      access.account = true;
      server.clearedAt = DateTime.utc(2026, 11, 11);

      await messages.clear(threadId);

      expect(server.calls, contains('clear t1'));
      expect(messages.thread(threadId).messages.map((each) => each.text), ['unsent']);
      expect(store.items[me]!.map((each) => each.item.id), ['mine-0']);
    });

    test('a deletion the server took clears the device even when the inbox can\'t be read after it', () async {
      server.items = [_item('a', cursor: 'c1')];
      await messages.load();
      await messages.open(threadId);
      server.failThreads = const _Unreachable();

      await messages.clear(threadId);

      expect(messages.thread(threadId).messages, isEmpty);
      expect(store.items[me], isEmpty);
      expect(messages.lookup(threadId)!.clearedBy, me);
    });

    test('what still holds something: a message since the last deletion, under a connection', () async {
      server.threads = [
        ...server.threads,
        Thread(id: 'empty', connectionId: 'c2', otherId: coach),
        Thread(id: 'orphan', otherId: coach, lastAt: DateTime.utc(2026, 11, 11)),
      ];

      await messages.load();

      expect(messages.holding.map((each) => each.id), [threadId]);
    });

    test('deleted here, a conversation holds nothing, even when the inbox can\'t be read after it', () async {
      await messages.load();
      server.failThreads = const _Unreachable();

      await messages.clear(threadId);

      expect(messages.lookup(threadId)!.lastAt, isNull);
      expect(messages.holding, isEmpty);
      expect(store.threads[me]!.single.lastAt, isNull, reason: 'kept that way on the device');
    });

    test('written in after a deletion, it holds something again, before the server says so', () async {
      await messages.load();
      await messages.clear(threadId);
      access.account = false;

      await messages.send(threadId, 'one more thing');

      expect(messages.holding.map((each) => each.id), [threadId]);
      expect(messages.lookup(threadId)!.lastAt, DateTime.utc(2026, 11, 12, 9));
    });

    test('one written in after a deletion and still waiting keeps its time through an inbox read', () async {
      await messages.load();
      server.clearedAt = DateTime.utc(2026, 11, 11);
      await messages.clear(threadId);
      access.account = false;
      await messages.send(threadId, 'one more thing');
      access.account = true;

      // the server has the deletion and no message since
      await messages.load();

      expect(messages.lookup(threadId)!.lastAt, DateTime.utc(2026, 11, 12, 9));
      expect(messages.holding.map((each) => each.id), [threadId]);
    });

    test('a deletion by the other person after the last message here takes its time', () async {
      await messages.load();
      server.threads = [
        Thread(
          id: threadId,
          connectionId: 'c1',
          otherId: coach,
          clearedAt: DateTime.utc(2026, 11, 13),
          clearedBy: coach,
        ),
      ];

      await messages.load();

      expect(messages.lookup(threadId)!.lastAt, isNull);
    });

    test('deleting them all goes at once, reads the inbox once, and counts what failed', () async {
      server.threads = [
        ...server.threads,
        Thread(id: 't2', connectionId: 'c2', otherId: 'biscuit', lastAt: DateTime.utc(2026, 11, 11)),
        Thread(id: 't3', connectionId: 'c3', otherId: 'pickle', lastAt: DateTime.utc(2026, 11, 10)),
      ];
      server.failClear = {'t2'};
      await messages.load();
      server.calls.clear();

      final failed = await messages.clearAll();

      expect(failed, 1);
      expect(errors, hasLength(1));
      expect(
        server.calls.where((each) => each.startsWith('clear')),
        unorderedEquals(['clear t1', 'clear t2', 'clear t3']),
      );
      expect(server.calls.where((each) => each == 'threads'), hasLength(1));
      expect(messages.holding.map((each) => each.id), ['t2']);
    });

    test('a read under way when the conversation was deleted brings none of it back', () async {
      server.items = [_item('a', cursor: 'c1')];
      await messages.load();
      await messages.open(threadId);
      server.items = [_item('a', cursor: 'c1'), _item('b', cursor: 'c2')];
      server.holdPage = Completer();

      final reading = messages.pull(threadId);
      await pumpEventQueue();
      server.clearedAt = DateTime.utc(2026, 11, 12, 9);
      final clearing = messages.clear(threadId);
      await pumpEventQueue();
      server.holdPage!.complete();
      await Future.wait([reading, clearing]);

      expect(store.items[me], isEmpty);
      expect(messages.thread(threadId).messages, isEmpty);
    });

    test('a report carries the reason, and the opened words of the other person alone, with their proof', () async {
      server.items = [
        _item('rude', cursor: 'c1'),
        _item('mine', sender: me, cursor: 'c2'),
      ];
      await messages.load();
      await messages.open(threadId);

      await messages.report(
        messages.lookup(threadId)!,
        ReportReason.unsafeAdvice,
        messages: messages.thread(threadId).messages,
      );

      final (:reportedId, :reason, :reported) = server.reports.single;
      expect((reportedId, reason), (coach, 'unsafe_advice'));
      expect(reported.single, (
        words: 'rude',
        key: 'f',
        commitment: 'c',
        tag: 'tag',
        tagKey: 'k',
        senderId: coach,
        recipientId: me,
        createdAt: DateTime.utc(2026, 11, 12, 8),
      ));
    });
  });

  group('screens', () {
    test('what arrives while a read is under way is read after it', () async {
      server.items = [_item('a', cursor: 'c1')];
      await messages.load();
      await messages.open(threadId);
      server.holdPage = Completer();

      final reading = messages.pull(threadId);
      await pumpEventQueue();
      server.items = [_item('a', cursor: 'c1'), _item('b', cursor: 'c2')];
      final pushed = messages.arrived(threadId);
      await pumpEventQueue();
      server.holdPage!.complete();
      await Future.wait([reading, pushed]);

      expect(messages.thread(threadId).messages.map((each) => each.text), ['a', 'b']);
    });

    test('a thread two screens show stays when one closes, and one nobody shows is not read on a push', () async {
      server.items = [_item('a', cursor: 'c1')];
      await messages.load();
      await messages.open(threadId);
      await messages.open(threadId);

      messages.close(threadId);
      expect(messages.thread(threadId).messages, hasLength(1));

      messages.close(threadId);
      server.items = [_item('a', cursor: 'c1'), _item('b', cursor: 'c2')];
      server.calls.clear();
      await messages.arrived(threadId);

      expect(server.calls, ['threads'], reason: 'the inbox, and nothing of the thread');
    });

    test('opened again, older messages are still offered, and a short thread offers none', () async {
      server.items = [
        for (final each in ['a', 'b', 'c']) _item(each, cursor: 'c-$each'),
      ];
      server.pageSize = 1;
      await messages.load();
      await messages.open(threadId);
      messages.close(threadId);

      final again = build();
      await again.load();
      await again.open(threadId);
      expect(again.thread(threadId).hasOlder, isTrue);

      server.items = [_item('a', cursor: 'c-a')];
      final short = build();
      store.items.clear();
      await short.load();
      await short.open(threadId);
      short.close(threadId);
      final shortAgain = build();
      await shortAgain.load();
      await shortAgain.open(threadId);
      expect(shortAgain.thread(threadId).hasOlder, isFalse);
    });

    test('offline, a conversation the device holds opens from it', () async {
      await messages.load();
      access.account = false;
      server.calls.clear();

      final thread = await build().threadFor('c1');

      expect(thread.id, threadId);
      expect(server.calls, isEmpty);
    });

    test('coming back to the front reads the thread on screen even before the inbox was read', () async {
      server.items = [_item('a', cursor: 'c1')];
      // a student's way in: the conversation of their coach, never the inbox
      store.threads[me] = server.threads;
      final thread = await messages.threadFor('c1');
      expect(messages.status, CoachingStatus.idle);
      await messages.open(thread.id);
      server.items = [_item('a', cursor: 'c1'), _item('b', cursor: 'c2')];

      await messages.resume();

      expect(messages.thread(thread.id).messages.map((each) => each.text), ['a', 'b']);
    });
  });

  group('requests (#778)', () {
    test(
      'pinned: opening reads the items once, and each send posts, then reads them once and no inbox (#817)',
      () async {
        server.items = [_item('a', sender: coach, cursor: 'c1')];
        await messages.load();
        server.calls.clear();

        await messages.open(threadId);
        expect(server.calls, ['items t1 newest', 'read t1 c1']);

        server.calls.clear();
        await messages.send(threadId, 'one');
        expect(server.calls, ['post t1 mine-0', 'items t1 since c1']);

        server.items = [...server.items, _mine('mine-0', 'one', cursor: 'c2')];
        server.calls.clear();
        await messages.send(threadId, 'two');
        expect(server.calls, ['post t1 mine-1', 'items t1 since c1']);
      },
    );

    test('pinned: opened again after a restart, one read says what arrived and whether older wait', () async {
      server.items = [
        for (final each in ['a', 'b']) _item(each, cursor: 'c-$each'),
      ];
      await messages.load();
      await messages.open(threadId);
      messages.close(threadId);
      server.items = [...server.items, _item('c', cursor: 'c-c')];

      final again = build();
      await again.load();
      server.calls.clear();
      await again.open(threadId);

      expect(server.calls, ['items t1 newest', 'read t1 c-c']);
      expect(again.thread(threadId).messages.map((each) => each.text), ['a', 'b', 'c']);
      expect(again.thread(threadId).hasOlder, isFalse);
    });

    test('a device that holds further back than a page asks once more whether older wait', () async {
      server.items = [
        for (final each in ['a', 'b', 'c']) _item(each, cursor: 'c-$each'),
      ];
      server.pageSize = 2;
      await messages.load();
      await messages.open(threadId);
      await messages.older(threadId);
      messages.close(threadId);
      server.items = [...server.items, _item('d', cursor: 'c-d')];

      final again = build();
      await again.load();
      server.calls.clear();
      await again.open(threadId);

      expect(server.calls, ['items t1 newest', 'items t1 before c-a', 'read t1 c-d']);
      expect(again.thread(threadId).messages.map((each) => each.text), ['a', 'b', 'c', 'd']);
      expect(again.thread(threadId).hasOlder, isFalse);
    });

    test('more than a page arrived since: read from the newest held on, and nothing is skipped', () async {
      server.items = [_item('a', cursor: 'c-a')];
      await messages.load();
      await messages.open(threadId);
      messages.close(threadId);
      server.items = [
        for (final each in ['a', 'b', 'c', 'd']) _item(each, cursor: 'c-$each'),
      ];
      server.pageSize = 2;

      final again = build();
      await again.load();
      server.calls.clear();
      await again.open(threadId);

      expect(server.calls.where((each) => each.startsWith('items')), [
        'items t1 newest',
        'items t1 since c-a',
        'items t1 since c-c',
        'items t1 before c-a',
      ]);
      expect(again.thread(threadId).messages.map((each) => each.text), ['a', 'b', 'c', 'd']);
    });
  });

  group('reactions to a message (#580)', () {
    test('one shows on its message, never as a message of its own', () async {
      server.items = [
        _item('well done', sender: me, cursor: 'c1'),
        _reaction('r1', 'cheer', on: 'item-well done', cursor: 'c2'),
      ];
      await messages.load();

      await messages.open(threadId);

      final shown = messages.thread(threadId).messages;
      expect(shown.map((each) => each.text), ['well done']);
      expect(shown.single.reactions, (mine: null, theirs: 'cheer', waiting: false));
    });

    test('each person keeps one: their latest word stands, and none takes it back', () async {
      server.items = [
        _item('a', cursor: 'c1'),
        _item('b', cursor: 'c2'),
        _reaction('r1', 'cheer', on: 'item-a', sender: me, cursor: 'c3'),
        // a word this build has never heard of is a reaction all the same
        _reaction('r2', 'salute', on: 'item-a', sender: me, cursor: 'c4'),
        _reaction('r3', 'cheer', on: 'item-b', sender: me, cursor: 'c5'),
        _reaction('r4', '', on: 'item-b', sender: me, cursor: 'c6'),
      ];
      await messages.load();

      await messages.open(threadId);

      final [a, b] = messages.thread(threadId).messages;
      expect(a.reactions, (mine: 'salute', theirs: null, waiting: false));
      expect(b.reactions, (mine: null, theirs: null, waiting: false));
    });

    test('a thread held from before reactions were asked for reads its past ones once (heart-api#549)', () async {
      // held by a build that didn't ask: the server sent it messages alone
      server.items = [_item('a', cursor: 'c1'), _item('b', cursor: 'c3')];
      await messages.load();
      await messages.open(threadId);
      messages.close(threadId);

      // the next run's build asks; the one it was never sent is before its cursor
      server.items = [
        _item('a', cursor: 'c1'),
        _reaction('r1', 'cheer', on: 'item-a', cursor: 'c2'),
        _item('b', cursor: 'c3'),
      ];
      server.kindCalls.clear();
      messages = build();
      await messages.load();
      await messages.open(threadId);

      expect(server.kindCalls, ['items $threadId newest reaction'], reason: 'reactions alone, once');
      final [a, b] = messages.thread(threadId).messages;
      expect(a.reactions, (mine: null, theirs: 'cheer', waiting: false));
      expect(b.text, 'b', reason: 'the messages keep their places');

      await messages.pull(threadId);
      expect(server.kindCalls, hasLength(1), reason: 'not again this run, and a thread holding one never again');
    });

    test('a past reaction read late is older than one held: the held one stands', () async {
      server.items = [
        _item('a', sender: me, cursor: 'c1'),
        _later(_reaction('r2', 'salute', on: 'item-a', cursor: 'c3')),
      ];
      await messages.load();
      await messages.open(threadId);
      messages.close(threadId);
      // an older one it was never sent, read once the thread holds none: here
      // the held one is dropped so the device asks
      store.items[me]!.removeWhere((each) => each.item.id == 'r2');
      server.items = [
        _item('a', sender: me, cursor: 'c1'),
        _reaction('r1', 'cheer', on: 'item-a', cursor: 'c2'),
        _later(_reaction('r2', 'salute', on: 'item-a', cursor: 'c3')),
      ];
      messages = build();
      await messages.load();
      await messages.open(threadId);

      expect(messages.thread(threadId).messages.single.reactions.theirs, 'salute');
    });

    test('one that does not open says nothing', () async {
      server.items = [
        _item('a', sender: me, cursor: 'c1'),
        _reaction('r1', 'cheer', on: 'item-a', cursor: 'c2'),
      ];
      cipher.missing.add('cheer');
      await messages.load();

      await messages.open(threadId);

      final shown = messages.thread(threadId).messages.single;
      expect(shown.reactions, (mine: null, theirs: null, waiting: false));
      expect(messages.thread(threadId).locked, isEmpty, reason: 'no locked message to explain');
    });

    test('leaving one seals the word and sends it as a reaction about the message', () async {
      server.items = [_item('a', cursor: 'c1')];
      await messages.load();
      await messages.open(threadId);

      await messages.react(threadId, 'item-a', 'cheer');

      expect(server.kinds, ['reaction']);
      expect(server.posted.single, (id: 'mine-0', content: 'sealed:cheer', subjectId: 'item-a'));
      final shown = messages.thread(threadId).messages.single;
      expect(shown.reactions, (mine: 'cheer', theirs: null, waiting: false));
    });

    test('taking it back sends one with no word', () async {
      server.items = [_item('a', cursor: 'c1')];
      await messages.load();
      await messages.open(threadId);
      await messages.react(threadId, 'item-a', 'cheer');

      await messages.react(threadId, 'item-a', null);

      expect(server.posted.last.content, 'sealed:');
      expect(messages.thread(threadId).messages.single.reactions, (mine: null, theirs: null, waiting: false));
    });

    test('one left offline shows at once and waits on the device', () async {
      server.items = [_item('a', cursor: 'c1')];
      await messages.load();
      await messages.open(threadId);
      access.account = false;

      await messages.react(threadId, 'item-a', 'cheer');

      expect(server.posted, isEmpty);
      final (:mine, theirs: _, :waiting) = messages.thread(threadId).messages.single.reactions;
      expect((mine, waiting), ('cheer', true), reason: 'shown, and said to be not sent yet');
      expect(store.items[me]!.where((each) => each.pending).single.item.kind, 'reaction');
    });

    test('a kind this build does not know shows nowhere, least of all as a message', () async {
      server.items = [
        _item('a', cursor: 'c1'),
        ThreadItem(
          id: 'poll-1',
          threadId: 't1',
          senderId: 'whiskers',
          kind: 'poll',
          content: 'sealed:b',
          commitment: 'c',
          tag: 'tag',
          tagKey: 'k',
          at: DateTime.utc(2026, 11, 12, 8),
          createdAt: DateTime.utc(2026, 11, 12, 8),
          cursor: 'c2',
        ),
      ];
      await messages.load();

      await messages.open(threadId);

      expect(messages.thread(threadId).messages.map((each) => each.text), ['a']);
    });

    test('a locked one is asked for, and opens when its key comes', () async {
      server.items = [
        _item('a', sender: me, cursor: 'c1'),
        _reaction('r1', 'cheer', on: 'item-a', cursor: 'c2'),
      ];
      cipher.missing.add('cheer');
      await messages.load();

      await messages.open(threadId);
      await pumpEventQueue();
      expect(cipher.asks.single, contains('r1'));

      cipher.missing.clear();
      cipher.arrive(threadId);
      await pumpEventQueue();

      expect(messages.thread(threadId).messages.single.reactions.theirs, 'cheer');
    });

    test('one the server refuses is dropped, and what waited behind it goes', () async {
      server.items = [_item('a', cursor: 'c1')];
      await messages.load();
      await messages.open(threadId);
      access.account = false;
      await messages.react(threadId, 'item-a', 'cheer');
      await messages.send(threadId, 'after');
      access.account = true;
      server.refuseKind = (
        kind: 'reaction',
        refusal: refusedAs({'error': 'bad request', 'code': 'invalid_subject'}, status: 400),
      );

      await messages.flush(threadId);
      await pumpEventQueue();

      expect(store.items[me]!.where((each) => each.pending), isEmpty);
      expect(server.kinds, ['reaction', 'message']);
      expect(messages.thread(threadId).messages.last.delivery, MessageDelivery.sent);
      expect(messages.thread(threadId).messages.first.reactions.mine, isNull);
    });

    test('one sent does not move the conversation up the inbox', () async {
      server.items = [_item('a', cursor: 'c1')];
      await messages.load();
      await messages.open(threadId);
      server.clock = DateTime.utc(2026, 11, 20);

      await messages.react(threadId, 'item-a', 'cheer');

      expect(messages.lookup(threadId)?.lastAt, DateTime.utc(2026, 11, 12));
    });

    test('one that could not be sealed is not kept', () async {
      server.items = [_item('a', cursor: 'c1')];
      await messages.load();
      await messages.open(threadId);
      cipher.sealFails = StateError('device keys are off');

      await expectLater(messages.react(threadId, 'item-a', 'cheer'), throwsStateError);

      expect(messages.thread(threadId).messages.single.reactions.mine, isNull);
      expect(server.posted, isEmpty);
    });
  });

  group('sending', () {
    test('shares the key first, then sends, under the id it was written with', () async {
      await messages.load();

      messages.writeAbout('c1', const MessageSubject(.workout, 'w1'));
      await messages.send(threadId, 'my knee');

      expect(cipher.shares, ['t1 $coach print-c1']);
      expect(server.posted.single, (id: 'mine-0', content: 'sealed:my knee', subjectId: 'w1'));
      final sent = messages.thread(threadId).messages.single;
      expect((sent.text, sent.mine, sent.delivery), ('my knee', true, MessageDelivery.sent));
    });

    test('what a message is about goes with the next one written to that person, then clears', () async {
      await messages.load();
      messages.writeAbout('c1', const MessageSubject(.exerciseSet, 's3'));
      expect(messages.about('c1'), const MessageSubject(.exerciseSet, 's3'));

      final first = messages.send(threadId, 'that third set');
      // a second, sent while the first is still on its way, is about nothing
      final second = messages.send(threadId, 'and the rest');
      await (first, second).wait;

      expect(server.posted.map((each) => each.subjectId), ['s3', null]);
      expect(messages.thread(threadId).messages.first.subject, const MessageSubject(.exerciseSet, 's3'));
      expect(messages.about('c1'), isNull, reason: 'said: the next one is about nothing in particular');
    });

    test('a message that could not be sealed keeps what it was about', () async {
      await messages.load();
      messages.writeAbout('c1', const MessageSubject(.workout, 'w1'));
      cipher.sealFails = StateError('device keys are off');

      await expectLater(messages.send(threadId, 'my knee'), throwsStateError);

      expect(messages.about('c1'), const MessageSubject(.workout, 'w1'));
    });

    test("a subject this build doesn't know reads as none", () {
      expect(MessageSubject.of('skip', 'k1'), isNull);
      expect(MessageSubject.of('workout', ''), isNull);
      expect(MessageSubject.of('exercise_set', 's1'), const MessageSubject(.exerciseSet, 's1'));
    });

    test('what went out moves its thread up the inbox at once, with no read of the inbox (#817)', () async {
      server.threads = [
        ...server.threads,
        Thread(id: 't2', connectionId: 'c2', otherId: 'biscuit', lastAt: DateTime.utc(2026, 11, 12, 8)),
      ];
      await messages.load();
      expect(messages.threads.map((each) => each.id), ['t2', threadId]);
      server.calls.clear();

      await messages.send(threadId, 'top of the list');

      expect(messages.threads.map((each) => each.id), [threadId, 't2']);
      expect(server.calls, isNot(contains('threads')));
    });

    test('several written offline go together, and are placed by one read at the end (#817)', () async {
      server.items = [_item('a', sender: coach, cursor: 'c1')];
      await messages.load();
      await messages.open(threadId);
      access.account = false;
      for (final text in ['one', 'two', 'three']) {
        await messages.send(threadId, text);
      }
      access.account = true;
      // the server gives each a cursor as it takes it
      server.items = [
        ...server.items,
        for (final (index, text) in ['one', 'two', 'three'].indexed)
          _mine('mine-$index', text, cursor: 'c${index + 2}'),
      ];
      server.calls.clear();

      await messages.flush(threadId);

      expect(server.calls.where((each) => each.startsWith('post')), hasLength(3));
      expect(server.calls.where((each) => each.startsWith('items')), ['items t1 since c1']);
      expect(server.calls, isNot(contains('threads')));
      // each has its place after what was held, in the order written
      final stored = await store.getThreadItems(me, threadId);
      expect(
        [for (final each in stored) (each.item.id, each.position, each.pending)],
        [('item-a', 0, false), ('mine-0', 1, false), ('mine-1', 2, false), ('mine-2', 3, false)],
      );
    });

    test('one that waited goes to the top when it is sent, whatever the inbox read meanwhile (#817)', () async {
      server.threads = [
        ...server.threads,
        Thread(id: 't2', connectionId: 'c2', otherId: 'biscuit', lastAt: DateTime.utc(2026, 11, 12, 8)),
      ];
      await messages.load();
      access.account = false;
      await messages.send(threadId, 'written in the lift');
      expect(messages.threads.map((each) => each.id), [threadId, 't2']);

      // back online, the inbox is read before the message has gone: the
      // server still has the thread at its old time
      access.account = true;
      await messages.load();
      expect(messages.threads.map((each) => each.id), ['t2', threadId]);
      server.calls.clear();

      await messages.flush(threadId);

      expect(messages.threads.map((each) => each.id), [threadId, 't2']);
      expect((await store.getThreads(me)).firstWhere((each) => each.id == threadId).lastAt, clock);
      expect(server.calls, isNot(contains('threads')));
    });

    test('the thread takes the time the server gave the message, not this device\'s (#817)', () async {
      server.threads = [
        ...server.threads,
        Thread(id: 't2', connectionId: 'c2', otherId: 'biscuit', lastAt: DateTime.utc(2026, 11, 12, 9, 5)),
      ];
      await messages.load();
      // this device's clock is ten minutes slow
      server.clock = DateTime.utc(2026, 11, 12, 9, 10);

      await messages.send(threadId, 'on time');

      expect(messages.threads.map((each) => each.id), [threadId, 't2']);
      expect(messages.lookup(threadId)?.lastAt, server.clock);
    });

    test('a send keeps what the inbox said of the thread beyond its time (#817)', () async {
      server.threads = [
        Thread(
          id: threadId,
          connectionId: 'c1',
          otherId: coach,
          otherNamedByYou: true,
          lastAt: DateTime.utc(2026, 11, 12),
        ),
      ];
      await messages.load();

      await messages.send(threadId, 'hello');

      expect(messages.lookup(threadId)?.otherNamedByYou, isTrue);
    });

    test('what the other person wrote meanwhile, brought by a send onto an open thread, is read (#817)', () async {
      server.items = [_item('a', sender: coach, cursor: 'c1')];
      await messages.load();
      await messages.open(threadId);
      server.calls.clear();

      // nothing of theirs arrived: a send marks nothing
      await messages.send(threadId, 'one');
      expect(server.calls.where((each) => each.startsWith('read')), isEmpty);

      server.items = [
        ...server.items,
        _item('meanwhile', sender: coach, cursor: 'c2'),
        _mine('mine-0', 'one', cursor: 'c3'),
      ];
      await messages.send(threadId, 'two');
      expect(server.calls.where((each) => each.startsWith('read')), hasLength(1));
    });

    test('a cursor the server forgot reads the inbox once, which says what was deleted (#817)', () async {
      server.items = [_item('a', sender: coach, cursor: 'c1')];
      await messages.load();
      await messages.open(threadId);
      server.calls.clear();
      server.refuseSince = refusedAs({'error': 'gone', 'code': 'stale_cursor'}, status: 410);

      await messages.send(threadId, 'still here');

      expect(server.calls.where((each) => each == 'threads'), hasLength(1));
    });

    test('written offline, it waits on the device, sealed, and goes later as the same message', () async {
      await messages.load();
      access.account = false;

      await messages.send(threadId, 'later');

      expect(messages.thread(threadId).messages.single.delivery, MessageDelivery.waiting);
      expect(store.items[me]!.single.item.content, 'sealed:later', reason: 'kept sealed, never in the clear');
      expect(server.posted, isEmpty);

      access.account = true;
      server.failNextPost = const _Unreachable();
      await messages.flush(threadId);
      await messages.flush(threadId);

      expect(server.posted.map((each) => each.id), ['mine-0', 'mine-0']);
      expect(messages.thread(threadId).messages.single.delivery, MessageDelivery.sent);
    });

    test('a key that could not be shared holds the message back', () async {
      await messages.load();
      cipher.shareFails = const KeyMismatch(coach);

      await messages.send(threadId, 'hello');

      expect(server.posted, isEmpty);
      expect(messages.thread(threadId).messages.single.delivery, MessageDelivery.waiting);
      expect(errors.single, isA<KeyMismatch>());
    });

    test('a device with no keys on the server holds the message back, and reports nothing', () async {
      // waiting for a place among the account's devices, or removed from
      // them: a state the conversation says, not a fault to report
      await messages.load();
      for (final status in [DeviceKeysStatus.waiting, DeviceKeysStatus.full, DeviceKeysStatus.removed]) {
        cipher.shareFails = KeysNotPublished(status);

        await messages.flush(threadId);
        await messages.send(threadId, 'hello');

        expect(server.posted, isEmpty);
        expect(messages.thread(threadId).messages.last.delivery, MessageDelivery.waiting);
        expect(errors, isEmpty, reason: status.name);
      }
    });

    test('keys that are not on the server for any other reason are still reported', () async {
      // nothing on screen says a publish failed: silence would hide it
      await messages.load();
      cipher.shareFails = KeysNotPublished(.failed);

      await messages.send(threadId, 'hello');

      expect(messages.thread(threadId).messages.single.delivery, MessageDelivery.waiting);
      expect(errors.single, isA<KeysNotPublished>());
    });

    test('a closed thread keeps the message here, unsent, and says so', () async {
      await messages.load();
      server.refusePost = refusedAs({'error': 'forbidden', 'code': 'thread_closed', 'reason': '…'}, status: 403);

      await messages.send(threadId, 'still there?');

      final thread = messages.thread(threadId);
      expect(thread.closed, isTrue);
      expect(thread.messages.single.delivery, MessageDelivery.closed);
      expect(errors, isEmpty);
      // said by the refusal itself: no read of the inbox was needed (#817)
      expect(server.calls.skip(1), isNot(contains('threads')));
      // and the thread reads the time it had, not that of a message nobody got
      expect(messages.lookup(threadId)?.lastAt, DateTime.utc(2026, 11, 12));
    });

    testWidgets('too many at once waits as long as the server says, then goes', (tester) async {
      // the test's fake clock: the wait passes without real seconds
      await messages.load();
      server.refusePost = refusedAs({
        'error': 'too many requests',
        'code': 'rate_limited',
        'retryAfter': 30,
      }, status: 429);

      await messages.send(threadId, 'one more');
      expect(messages.thread(threadId).messages.single.delivery, MessageDelivery.waiting);

      server.refusePost = null;
      await tester.pump(const Duration(seconds: 29));
      expect(server.posted, hasLength(1));
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(server.posted, hasLength(2));
      expect(messages.thread(threadId).messages.single.delivery, MessageDelivery.sent);
    });

    test('one written while another is on its way goes too', () async {
      await messages.load();
      server.holdPost = Completer();

      final first = messages.send(threadId, 'A');
      await pumpEventQueue();
      final second = messages.send(threadId, 'B');
      await pumpEventQueue();
      server.holdPost!.complete();
      await Future.wait([first, second]);

      expect(server.posted.map((each) => each.content), ['sealed:A', 'sealed:B']);
      expect(messages.thread(threadId).messages.map((each) => each.delivery), everyElement(MessageDelivery.sent));
    });

    test('one a read placed while it was on its way keeps that place', () async {
      server.items = [_item('a', cursor: 'c1')];
      await messages.load();
      await messages.open(threadId);
      server.holdPost = Completer();

      final sending = messages.send(threadId, 'mine');
      await pumpEventQueue();
      final theirs = _item('b', cursor: 'c3');
      server.items = [_item('a', cursor: 'c1'), _mine('mine-0', 'mine', cursor: 'c2'), theirs];
      await messages.pull(threadId);
      server.holdPost!.complete();
      await sending;

      final held = store.items[me]!.firstWhere((each) => each.item.id == 'mine-0');
      expect((held.item.cursor, held.position, held.pending), ('c2', 1, false));
      expect(messages.thread(threadId).messages.map((each) => each.text), ['a', 'mine', 'b']);
    });

    test("one that can't be sealed throws, and nothing is kept", () async {
      await messages.load();
      cipher.sealFails = StateError('device keys are off');
      messages.keepDraft(threadId, 'words');

      await expectLater(messages.send(threadId, 'words'), throwsStateError);

      expect(store.items[me] ?? [], isEmpty);
      expect(messages.draft(threadId), 'words');
    });
  });

  group('analytics (#568)', () {
    late ReportedAnalytics reported;

    setUp(() {
      reported = ReportedAnalytics();
      messages = Messages(
        service: server,
        local: store,
        cipher: cipher,
        remote: access,
        onError: (error, {stacktrace}) => errors.add(error),
        analytics: Analytics(service: reported),
        roleFor: (thread) => thread.connectionId == 'c1' ? .student : null,
        newId: () => 'mine-${ids++}',
        now: () => DateTime.utc(2026, 11, 12, 9),
      )..userId = me;
    });

    test(
      'a message counts once it is sealed and kept, not when the server has it, and one never kept not at all',
      () async {
        await messages.load();
        access.account = false;

        await messages.send(threadId, 'later');
        expect(server.posted, isEmpty);
        expect(reported.events.map((each) => each.$2), [
          {'role': 'student'},
        ]);

        cipher.sealFails = StateError('device keys are off');
        await expectLater(messages.send(threadId, 'never'), throwsStateError);
        expect(reported.names, ['message_sent'], reason: 'the words never left the caller');
      },
    );

    test('each conversation deleted counts once the server took it, the account deletion\'s among them', () async {
      server.threads = [
        ...server.threads,
        Thread(id: 't2', connectionId: 'c2', otherId: 'biscuit', lastAt: DateTime.utc(2026, 11, 11)),
        Thread(id: 't3', connectionId: 'c3', otherId: 'pickle', lastAt: DateTime.utc(2026, 11, 10)),
      ];
      server.failClear = {'t2'};
      await messages.load();

      await messages.clearAll();

      expect(reported.names, ['conversation_deleted', 'conversation_deleted']);
      expect(
        reported.events.map((each) => each.$2),
        unorderedEquals([
          {'role': 'student'},
          isEmpty,
        ]),
      );
    });

    test("a report answers how many messages went with it: the other person's, opened, alone", () async {
      server.items = [
        _item('rude', cursor: 'c1'),
        _item('mine', sender: me, cursor: 'c2'),
      ];
      await messages.load();
      await messages.open(threadId);
      final thread = messages.lookup(threadId)!;

      final all = await messages.report(thread, .harassment, messages: messages.thread(threadId).messages);
      final mineAlone = await messages.report(
        thread,
        .harassment,
        messages: messages.thread(threadId).messages.where((each) => each.mine),
      );

      expect((all, mineAlone), (1, 0));
    });
  });

  test('a sign-out forgets the inbox, the threads and the drafts', () async {
    await messages.load();
    messages.keepDraft(threadId, 'unsent');

    messages.onSignOut();

    expect(messages.threads, isEmpty);
    expect(messages.draft(threadId), '');
    expect(messages.userId, isNull);
  });
}

ThreadItem _item(String text, {String sender = 'whiskers', String? cursor, DateTime? createdAt}) {
  final at = createdAt ?? DateTime.utc(2026, 11, 12, 8);
  return ThreadItem(
    id: 'item-$text',
    threadId: 't1',
    senderId: sender,
    kind: 'message',
    content: 'sealed:$text',
    commitment: 'c',
    tag: 'tag',
    tagKey: 'k',
    at: at,
    createdAt: at,
    cursor: cursor,
  );
}

ThreadItem _mine(String id, String text, {String? cursor}) {
  final at = DateTime.utc(2026, 11, 12, 9);
  return ThreadItem(
    id: id,
    threadId: 't1',
    senderId: 'muffin',
    kind: 'message',
    content: 'sealed:$text',
    commitment: 'c',
    tag: 'tag',
    tagKey: 'k',
    at: at,
    createdAt: at,
    cursor: cursor,
  );
}

/// A reaction to message [on], as the thread holds one (#580): an item of its
/// own, whose sealed words are the reaction's word.
ThreadItem _reaction(String id, String word, {required String on, String sender = 'whiskers', String? cursor}) {
  final at = DateTime.utc(2026, 11, 12, 8, 30);
  return ThreadItem(
    id: id,
    threadId: 't1',
    senderId: sender,
    kind: 'reaction',
    subjectType: 'message',
    subjectId: on,
    content: 'sealed:$word',
    commitment: 'c',
    tag: 'tag',
    tagKey: 'k',
    at: at,
    createdAt: at,
    cursor: cursor,
  );
}

/// [item] as the server stored it an hour later.
ThreadItem _later(ThreadItem item) {
  final at = item.createdAt.add(const Duration(hours: 1));
  return ThreadItem(
    id: item.id,
    threadId: item.threadId,
    senderId: item.senderId,
    kind: item.kind,
    subjectType: item.subjectType,
    subjectId: item.subjectId,
    content: item.content,
    commitment: item.commitment,
    tag: item.tag,
    tagKey: item.tagKey,
    at: at,
    createdAt: at,
    cursor: item.cursor,
  );
}

/// What a request that never reached the server throws.
class _Unreachable implements Exception {
  const new();
}

/// heart-api's thread routes, in memory: items in stored order, newest
/// first without a cursor, and a page cursor only when more follow.
class _Server implements RemoteThreadService {
  final calls = <String>[];

  /// The reads that named their kinds.
  final kindCalls = <String>[];
  List<Thread> threads = [];
  List<ThreadItem> items = [];
  final posted = <({String id, String content, String? subjectId})>[];

  /// The kind each post came as, in order.
  final kinds = <String>[];
  int pageSize = 50;
  Object? failNextPost;
  ServerRefusal? refusePost;

  /// Refuses every post of one kind.
  ({String kind, ServerRefusal refusal})? refuseKind;

  /// The server's own time for what it takes, when not the device's.
  DateTime? clock;

  /// Thrown once to a read from a cursor, as the server forgetting it.
  ServerRefusal? refuseSince;

  /// Holds each post, and each page once read, until completed.
  Completer<void>? holdPost;
  Completer<void>? holdPage;

  @override
  Future<Thread> openThread(String connectionId) async {
    calls.add('open $connectionId');
    final thread = Thread(id: 'thread-$connectionId', connectionId: connectionId, otherId: 'whiskers');
    threads = [...threads, thread];
    return thread;
  }

  Object? failThreads;

  @override
  Future<List<Thread>> getThreads() async {
    calls.add('threads');
    if (failThreads case final Object failure) throw failure;
    return threads;
  }

  @override
  Future<ThreadItem> postThreadItem(
    String threadId, {
    required String id,
    required String content,
    required String commitment,
    required DateTime at,
    String kind = 'message',
    String? subjectType,
    String? subjectId,
  }) async {
    calls.add('post $threadId $id');
    await holdPost?.future;
    posted.add((id: id, content: content, subjectId: subjectId));
    kinds.add(kind);
    if (failNextPost case final Object failure) {
      failNextPost = null;
      throw failure;
    }
    if (refusePost case final ServerRefusal refusal) throw refusal;
    if (refuseKind case (kind: final String refused, :final refusal) when refused == kind) throw refusal;
    return ThreadItem(
      id: id,
      threadId: threadId,
      senderId: 'muffin',
      kind: kind,
      subjectType: subjectType,
      subjectId: subjectId,
      content: content,
      commitment: commitment,
      tag: 'tag',
      tagKey: 'k',
      at: at,
      createdAt: clock ?? at,
    );
  }

  @override
  Future<({List<ThreadItem> items, String? cursor})> getThreadItems(
    String threadId, {
    String? since,
    String? before,
    int? limit,
    Iterable<String>? kinds,
  }) async {
    final from = switch ((since, before)) {
      (final String since, _) => 'since $since',
      (_, final String before) => 'before $before',
      _ => 'newest',
    };
    // the one read of past reactions (heart-api#549) is told apart
    switch (kinds) {
      case null:
        calls.add('items $threadId $from');
      case final Iterable<String> kinds:
        kindCalls.add('items $threadId $from ${kinds.join(',')}');
    }
    if ((since, refuseSince) case (String _, final ServerRefusal refusal)) {
      refuseSince = null;
      throw refusal;
    }
    final size = min(limit ?? pageSize, pageSize);
    final more = switch (since) {
      final String since => items.skipWhile((each) => each.cursor != since).skip(1).toList(),
      null => switch (before) {
        final String before => items.takeWhile((each) => each.cursor != before).toList().reversed.toList(),
        null => items.reversed.toList(),
      },
    };
    final page = more.take(size).toList();
    await holdPage?.future;
    return (
      items: page,
      cursor: switch (more.length > size) {
        true => page.last.cursor,
        false => null,
      },
    );
  }

  @override
  Future<void> markThreadRead(String threadId, String cursor) async => calls.add('read $threadId $cursor');

  /// What a clear stamps on the thread.
  DateTime? clearedAt;

  /// Threads whose clear never reaches the server.
  Set<String> failClear = {};
  final reports = <({String reportedId, String reason, List<ReportedMessage> reported})>[];

  @override
  Future<void> clearThread(String threadId) async {
    calls.add('clear $threadId');
    if (failClear.contains(threadId)) throw const _Unreachable();
    items = [];
    threads = [
      for (final each in threads)
        switch (each.id == threadId) {
          true => Thread(
            id: each.id,
            connectionId: each.connectionId,
            otherId: each.otherId,
            otherName: each.otherName,
            clearedAt: clearedAt,
            clearedBy: 'muffin',
          ),
          false => each,
        },
    ];
  }

  @override
  Future<void> fileReport({
    required String reportedId,
    String? connectionId,
    required String reason,
    List<ReportedMessage> messages = const [],
  }) async {
    reports.add((reportedId: reportedId, reason: reason, reported: messages));
  }
}

class _Store implements LocalThreadService {
  final threads = <String, List<Thread>>{};
  final items = <String, List<StoredItem>>{};

  @override
  Future<List<Thread>> getThreads(String userId) async => [...?threads[userId]];

  @override
  Future<void> storeThreads(String userId, Iterable<Thread> threads) async => this.threads[userId] = [...threads];

  @override
  Future<void> storeThread(String userId, Thread thread) async {
    threads[userId] = [...?threads[userId]?.where((each) => each.id != thread.id), thread];
  }

  @override
  Future<List<StoredItem>> getThreadItems(String userId, String threadId) async {
    final held = [...?items[userId]?.where((each) => each.item.threadId == threadId)];
    final placed = held.where((each) => each.position != null).toList()
      ..sort((a, b) => a.position!.compareTo(b.position!));
    return [...placed, ...held.where((each) => each.position == null)];
  }

  @override
  Future<void> deleteThreadItems(String userId, Iterable<String> itemIds) async {
    items[userId]?.removeWhere((each) => itemIds.contains(each.item.id));
  }

  @override
  Future<void> storeThreadItems(String userId, Iterable<StoredItem> stored) async {
    final held = items[userId] ??= [];
    for (final each in stored) {
      held
        ..removeWhere((old) => old.item.id == each.item.id)
        ..add(each);
    }
  }
}

/// Sealing that shows its work: `sealed:<words>`, opened by taking the
/// prefix off.
class _Cipher implements ThreadCipher {
  final _keys = StreamController<String>.broadcast();
  final shares = <String>[];

  /// What [ask] was asked for: `<thread> <item ids> <fingerprint>`.
  final asks = <String>[];

  /// Requests answered: `<thread> <device> <fingerprint>`.
  final answers = <String>[];
  Object? answerFails;

  KeyRequestHandler? onRequest;
  final missing = <String>{};
  Object? shareFails;
  Object? sealFails;

  /// Threads whose key waits in the queue: [receive] takes them.
  Set<String> queued = {};
  int receives = 0;

  /// What the next [receive] throws.
  Object? receiveFails;

  /// Holds [receive] until completed.
  Completer<void>? holdReceive;

  void arrive(String threadId) => _keys.add(threadId);

  @override
  Future<void> receive() async {
    receives++;
    await holdReceive?.future;
    if (receiveFails case final Object failure) {
      receiveFails = null;
      throw failure;
    }
    if (queued.isEmpty) return;
    missing.clear();
    for (final each in queued) {
      arrive(each);
    }
    queued = {};
  }

  /// A request from [userId]'s [deviceId], as the cipher hands it over:
  /// whether it was dealt with.
  Future<bool> request(String threadId, String userId, {String deviceId = 'tablet'}) {
    return onRequest!((threadId: threadId, userId: userId, deviceId: deviceId, sessions: {'s1'}));
  }

  void dispose() => _keys.close();

  @override
  set onKeyRequest(KeyRequestHandler? handler) => onRequest = handler;

  @override
  Future<void> ask(String threadId, List<ThreadCiphertext> items, {String? fingerprint}) async {
    asks.add('$threadId ${items.map((each) => each.id).join(',')} $fingerprint');
  }

  @override
  Future<void> answer(KeyRequest request, {String? fingerprint}) async {
    if (answerFails case final Object failure) throw failure;
    answers.add('${request.threadId} ${request.deviceId} $fingerprint');
  }

  @override
  Stream<String> get threadKeys => _keys.stream;

  @override
  Future<SealedMessage> seal(String threadId, String text) async {
    if (sealFails case final Object failure) throw failure;
    return (content: 'sealed:$text', commitment: 'c');
  }

  @override
  Future<void> share(String threadId, {required String userId, String? fingerprint}) async {
    if (shareFails case final Object failure) throw failure;
    shares.add('$threadId $userId $fingerprint');
  }

  @override
  Future<List<OpenedMessage>> open(String threadId, List<ThreadCiphertext> items) async {
    return [
      for (final each in items)
        switch (each.content.split(':')) {
          ['sealed', final String text] when !missing.contains(text) => Opened(text: text, frankingKey: 'f'),
          ['sealed', _] => const Locked(),
          _ => const Refused(),
        },
    ];
  }
}

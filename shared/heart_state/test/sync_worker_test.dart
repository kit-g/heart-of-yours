// One worker per area (#917): see docs/owed-writes.md.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_state/src/sync_worker.dart';

void main() {
  late SyncWorker worker;
  late List<String> ran;

  setUp(() {
    worker = SyncWorker(backoff: const [Duration(milliseconds: 20), Duration(milliseconds: 40)]);
    ran = [];
  });

  tearDown(() => worker.dispose());

  Future<JobOutcome> Function(SyncSession) does(String name, [JobOutcome outcome = .done]) {
    return (_) async {
      ran.add(name);
      return outcome;
    };
  }

  test('runs one job at a time, in order, and one queued twice runs once', () async {
    final out = Completer<void>();
    var running = 0;
    var most = 0;
    Future<JobOutcome> Function(SyncSession) slow(String name) => (_) async {
      running++;
      most = running > most ? running : most;
      ran.add(name);
      if (name == 'a') await out.future;
      running--;
      return .done;
    };

    unawaited(worker.enqueue('send:a', slow('a'), row: 'a'));
    unawaited(worker.enqueue('send:b', slow('b'), row: 'b'));
    unawaited(worker.enqueue('send:b', slow('b'), row: 'b'));
    await pumpEventQueue();
    expect(ran, ['a']);
    out.complete();
    await worker.settled;

    expect(ran, ['a', 'b']);
    expect(most, 1);
  });

  test('a job asked for while its key is out goes after it when written since, and joins it when not', () async {
    final out = Completer<void>();
    unawaited(
      worker.enqueue('send:a', (_) async {
        ran.add('first');
        await out.future;
        return .done;
      }, row: 'a'),
    );
    await pumpEventQueue();
    // a write since: the one out is older than it
    unawaited(worker.enqueue('send:a', does('second'), row: 'a', fresh: true));
    // and asked again with it queued: the one job, which runs once
    final joined = worker.enqueue('send:a', does('second'), row: 'a');
    out.complete();
    await joined;
    await worker.settled;

    expect(ran, ['first', 'second']);
  });

  test('a job asked for again while it is out, with nothing new, is answered by the one out', () async {
    final out = Completer<void>();
    unawaited(
      worker.enqueue('send:a', (_) async {
        ran.add('first');
        await out.future;
        return .done;
      }, row: 'a'),
    );
    await pumpEventQueue();
    final joined = worker.enqueue('send:a', does('again'), row: 'a');
    out.complete();
    await joined;
    await worker.settled;

    expect(ran, ['first']);
  });

  test('offline stops the worker, the job first in line, until woken', () async {
    unawaited(worker.enqueue('send:a', does('a', .offline), row: 'a'));
    unawaited(worker.enqueue('send:b', does('b'), row: 'b'));
    await worker.settled;
    expect(ran, ['a']);
    expect(worker.stopped, isTrue);

    var calls = 0;
    unawaited(
      worker.enqueue('send:a', (_) async {
        calls++;
        ran.add('a again');
        return .done;
      }, row: 'a'),
    );
    worker.wake();
    await worker.settled;

    expect(ran, ['a', 'a again', 'b']);
    expect(calls, 1);
  });

  test(
    'a worker stopped offline tries again on its own: the network back with the app open sends what is owed (#917)',
    () {
      fakeAsync((async) {
        final worker = SyncWorker(clock: () => async.elapsed);
        var online = false;
        final tries = <Duration>[];
        unawaited(
          worker.enqueue('send:a', (_) async {
            tries.add(async.elapsed);
            return online ? .done : .offline;
          }, row: 'a'),
        );
        async.flushMicrotasks();
        expect(worker.stopped, isTrue);

        // still offline at its first try of its own; back before the next
        async.elapse(const Duration(seconds: 16));
        expect(tries, hasLength(2));
        online = true;
        async.elapse(const Duration(minutes: 1));

        expect(tries, hasLength(3), reason: 'the waits grow: 15 s, then a minute');
        expect(worker.stopped, isFalse);
        worker.dispose();
      });
    },
  );

  test('one area hearing the server back wakes every other stopped offline, at once (#917)', () {
    fakeAsync((async) {
      final network = NetworkSignal();
      final workouts = SyncWorker(clock: () => async.elapsed, network: network);
      final exercises = SyncWorker(clock: () => async.elapsed, network: network);
      var online = false;
      final sent = <String>[];
      for (final (worker, row) in [(workouts, 'w'), (exercises, 'e')]) {
        unawaited(
          worker.enqueue('send:$row', (_) async {
            if (!online) return .offline;
            // the server answered
            worker.heard();
            sent.add(row);
            return .done;
          }, row: row),
        );
      }
      async.flushMicrotasks();
      expect([workouts.stopped, exercises.stopped], [true, true]);

      // back; one of them tries first, and the other goes with it
      online = true;
      workouts.wake();
      async.flushMicrotasks();

      expect(sent, unorderedEquals(['w', 'e']), reason: 'not at its own next try, 15 s on');
      workouts.dispose();
      exercises.dispose();
    });
  });

  test('a job that reached nothing announces nothing, though it answers done (#917)', () {
    fakeAsync((async) {
      final network = NetworkSignal();
      final workouts = SyncWorker(clock: () => async.elapsed, network: network);
      final exercises = SyncWorker(clock: () => async.elapsed, network: network);
      var sends = 0;
      unawaited(
        exercises.enqueue('send:e', (_) async {
          sends++;
          return .offline;
        }, row: 'e'),
      );
      unawaited(workouts.enqueue('send:w', (_) async => .offline, row: 'w'));
      async.flushMicrotasks();

      // offline, the user scrolls: the page's read swallows its failure
      unawaited(workouts.enqueue('page', (_) async => .done, read: true));
      workouts.wake();
      async.flushMicrotasks();

      expect(sends, 1, reason: 'no area woken into a dead network');
      workouts.dispose();
      exercises.dispose();
    });
  });

  test('an area without a worker listens on the same signal, and stops', () {
    final network = NetworkSignal();
    var heard = 0;
    final stop = network.listen(() => heard++);
    network.back();
    stop();
    network.back();

    expect(heard, 1);
  });

  test('#910 a wake while a job is out outlives that job answering offline', () async {
    final out = Completer<void>();
    var tries = 0;
    unawaited(
      worker.enqueue('send:a', (_) async {
        tries++;
        ran.add('a$tries');
        if (tries == 1) {
          await out.future;
          return .offline;
        }
        return .done;
      }, row: 'a'),
    );
    unawaited(worker.enqueue('send:b', does('b'), row: 'b'));
    await pumpEventQueue();
    // back online while a's first try is out
    worker.wake();
    out.complete();
    await worker.settled;

    expect(worker.stopped, isFalse);
    expect(ran, ['a1', 'a2', 'b']);
  });

  test('#910 whoever waits on a job woken while out waits for the try after its offline answer', () async {
    final first = Completer<void>();
    final second = Completer<void>();
    var tries = 0;
    var answered = false;
    unawaited(
      worker
          .enqueue('send:a', (_) async {
            tries++;
            await switch (tries) {
              1 => first.future,
              _ => second.future,
            };
            return switch (tries) {
              1 => JobOutcome.offline,
              _ => JobOutcome.done,
            };
          }, row: 'a')
          .then((_) => answered = true),
    );
    await pumpEventQueue();
    worker.wake();
    first.complete();
    await pumpEventQueue();

    expect(tries, 2);
    expect(answered, isFalse, reason: 'its answer is the try under way');
    second.complete();
    await pumpEventQueue();
    expect(answered, isTrue);
  });

  test("later goes to the back, after its row's backoff; the rest go on", () {
    fakeAsync((async) {
      final worker = SyncWorker(backoff: const [Duration(seconds: 1)], clock: () => async.elapsed);
      var tries = 0;
      unawaited(
        worker.enqueue('send:a', (_) async {
          tries++;
          ran.add('a$tries');
          return tries == 1 ? .later : .done;
        }, row: 'a'),
      );
      unawaited(worker.enqueue('send:b', does('b'), row: 'b'));
      async.elapse(const Duration(milliseconds: 500));
      expect(ran, ['a1', 'b'], reason: 'a waits out its backoff');

      async.elapse(const Duration(seconds: 1));
      expect(ran, ['a1', 'b', 'a2']);
      worker.dispose();
    });
  });

  test("the row written again doesn't wait out an old backoff", () async {
    var tries = 0;
    Future<JobOutcome> body(SyncSession _) async {
      tries++;
      return tries == 1 ? .later : .done;
    }

    final worker = SyncWorker(backoff: const [Duration(minutes: 5)]);
    addTearDown(worker.dispose);
    unawaited(worker.enqueue('send:a', body, row: 'a'));
    await worker.settled;
    expect(tries, 1);

    unawaited(worker.enqueue('send:a', body, row: 'a', fresh: true));
    await worker.settled;
    expect(tries, 2, reason: 'written again, it goes now');
  });

  test('a drain lets go of what is queued, and the answer out is for no one', () async {
    final out = Completer<void>();
    late SyncSession seen;
    unawaited(
      worker.enqueue('send:a', (session) async {
        seen = session;
        await out.future;
        return .done;
      }, row: 'a'),
    );
    unawaited(worker.enqueue('send:b', does('b'), row: 'b'));
    await pumpEventQueue();

    worker.drain();
    out.complete();
    await worker.settled;

    expect(seen.current, isFalse);
    expect(ran, isEmpty, reason: 'b was let go');
  });

  test('a read still goes while the worker is stopped: a caller waits on it', () async {
    unawaited(worker.enqueue('send:a', does('a', .offline), row: 'a'));
    await worker.settled;
    expect(worker.stopped, isTrue);

    await worker.enqueue('page:1', does('page'), read: true);

    expect(ran, ['a', 'page']);
    expect(worker.stopped, isTrue, reason: 'the write waits for the wake');
  });

  test('a dispose lets whoever waits for the worker go, a job out or not', () async {
    final worker = SyncWorker();
    final out = Completer<void>();
    unawaited(
      worker.enqueue('send:a', (_) async {
        await out.future;
        return .done;
      }),
    );
    await pumpEventQueue();
    final settling = worker.settled;

    worker.dispose();

    await expectLater(settling.timeout(const Duration(seconds: 1)), completes);
    await expectLater(worker.settled.timeout(const Duration(seconds: 1)), completes);
    out.complete();
  });

  test("asked again while it can't run, a job is answered by its last attempt at once", () async {
    final worker = SyncWorker(backoff: const [Duration(minutes: 5)]);
    addTearDown(worker.dispose);
    unawaited(worker.enqueue('send:a', does('a', .later), row: 'a'));
    await worker.settled;
    // backing off: asked again with nothing new, answered now
    await expectLater(worker.enqueue('send:a', does('a'), row: 'a').timeout(const Duration(seconds: 1)), completes);

    unawaited(worker.enqueue('send:b', does('b', .offline), row: 'b'));
    await worker.settled;
    expect(worker.stopped, isTrue);
    // stopped: the same, and it waits for the wake
    await expectLater(worker.enqueue('send:c', does('c'), row: 'c').timeout(const Duration(seconds: 1)), completes);
    expect(ran, ['a', 'b']);
  });

  test('a stopped worker holding a backed-off job arms no timer once its due has passed', () async {
    var timers = 0;
    final counting = ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) {
        timers++;
        return parent.createTimer(zone, duration, callback);
      },
    );
    await runZoned(() async {
      final spun = SyncWorker(backoff: const [Duration(milliseconds: 10)]);
      addTearDown(spun.dispose);
      unawaited(spun.enqueue('send:a', (_) async => .later, row: 'a'));
      unawaited(spun.enqueue('send:b', (_) async => .offline, row: 'b'));
      await pumpEventQueue();
      expect(spun.stopped, isTrue);
      final before = timers;
      // a's due passes while the worker is stopped
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(timers - before, lessThan(5), reason: 'nothing can run: no timer fires at once, again and again');
    }, zoneSpecification: counting);
  });

  test('a parked job asked for again while it was out is queued again', () async {
    var tries = 0;
    final out = Completer<void>();
    Future<JobOutcome> send(SyncSession _) async {
      tries++;
      if (tries == 1) await out.future;
      return switch (tries) {
        1 => JobOutcome.parked,
        _ => JobOutcome.done,
      };
    }

    unawaited(worker.enqueue('send:a', send, row: 'a'));
    await pumpEventQueue();
    // what it waited for landed while it was out: asked again, joining it
    unawaited(worker.enqueue('send:a', send, row: 'a'));
    out.complete();
    await worker.settled;

    expect(tries, 2);
  });

  test('a job queued with no row backs off on its key, further each time', () {
    fakeAsync((async) {
      final worker = SyncWorker(
        backoff: const [Duration(seconds: 1), Duration(seconds: 2)],
        clock: () => async.elapsed,
      );
      var tries = 0;
      unawaited(
        worker.enqueue('share', (_) async {
          tries++;
          return .later;
        }),
      );
      // at once, then after 1 s; the next wait is 2 s, and then 2 s again
      async.elapse(const Duration(milliseconds: 2500));
      expect(tries, 2);
      async.elapse(const Duration(seconds: 1));
      expect(tries, 3);
      worker.dispose();
    });
  });

  test("a wake leaves a row's backoff standing; a write of the row starts it over", () {
    // on the worker's own clock: the backoff never runs out under a loaded
    // machine's real time while the test looks
    fakeAsync((async) {
      final worker = SyncWorker(backoff: const [Duration(seconds: 1)], clock: () => async.elapsed);
      var tries = 0;
      Future<JobOutcome> failing(SyncSession _) async {
        tries++;
        return .later;
      }

      unawaited(worker.enqueue('send:a', failing, row: 'a'));
      async.flushMicrotasks();
      expect(tries, 1);

      // something says the server may be back: the row waits out its backoff
      async.elapse(const Duration(milliseconds: 500));
      worker.wake();
      async.flushMicrotasks();
      expect(tries, 1);

      // written again: it goes at once
      unawaited(worker.enqueue('send:a', failing, row: 'a', fresh: true));
      async.flushMicrotasks();
      expect(tries, 2);
      worker.dispose();
    });
  });

  test("a backed-off job runs once its due passes on the worker's own clock, the wall clock set back or not", () {
    fakeAsync((async) {
      // the worker's clock goes forward with time; the wall clock would be
      // set back a day after the first try, which a due on it never reaches
      final worker = SyncWorker(backoff: const [Duration(minutes: 1)], clock: () => async.elapsed);
      var tries = 0;
      unawaited(
        worker.enqueue('send:a', (_) async {
          tries++;
          return switch (tries) {
            1 => JobOutcome.later,
            _ => JobOutcome.done,
          };
        }, row: 'a'),
      );
      async.flushMicrotasks();
      expect(tries, 1);

      async.elapse(const Duration(minutes: 1, seconds: 1));

      expect(tries, 2);
      worker.dispose();
    });
  });

  test('a write out past its deadline frees the worker for other rows, and holds its own till it settles', () {
    fakeAsync((async) {
      final worker = SyncWorker(deadline: const Duration(seconds: 30), clock: () => async.elapsed);
      final ran = <String>[];
      final post = Completer<void>();
      unawaited(
        worker.enqueue('send:a', (_) async {
          ran.add('post a');
          await post.future;
          ran.add('post a landed');
          return .done;
        }, row: 'a'),
      );
      async.flushMicrotasks();
      // the row deleted, and another row written, while the POST is out
      unawaited(
        worker.enqueue('delete:a', (_) async {
          ran.add('delete a');
          return .done;
        }, row: 'a'),
      );
      unawaited(
        worker.enqueue('send:b', (_) async {
          ran.add('send b');
          return .done;
        }, row: 'b'),
      );

      async.elapse(const Duration(seconds: 31));
      expect(ran, ['post a', 'send b'], reason: 'other rows go; nothing of a overtakes its POST');

      post.complete();
      async.flushMicrotasks();
      expect(ran, ['post a', 'send b', 'post a landed', 'delete a']);
      worker.dispose();
    });
  });

  test('a row a job of many rows sent stays busy past its deadline: its own job waits for it (#917)', () {
    fakeAsync((async) {
      final worker = SyncWorker(deadline: const Duration(seconds: 30), clock: () => async.elapsed);
      final ran = <String>[];
      final out = Completer<void>();
      // a resend: sends row a among others, and outruns its deadline
      unawaited(
        worker.enqueue('resend', (_) async {
          worker.hold('a');
          ran.add('resend sends a');
          await out.future;
          ran.add('resend landed');
          return .done;
        }),
      );
      async.flushMicrotasks();
      unawaited(
        worker.enqueue('edit:a', (_) async {
          ran.add('edit a');
          return .done;
        }, row: 'a'),
      );
      async.elapse(const Duration(seconds: 31));
      expect(ran, ['resend sends a'], reason: "nothing of a overtakes the resend's request");

      out.complete();
      async.elapse(const Duration(seconds: 1));
      expect(ran, ['resend sends a', 'resend landed', 'edit a']);
      worker.dispose();
    });
  });

  test('a job of many rows asks, past its deadline, whether another job has a row out: and leaves it (#917)', () {
    fakeAsync((async) {
      final worker = SyncWorker(deadline: const Duration(seconds: 30), clock: () => async.elapsed);
      final list = Completer<void>();
      final edit = Completer<void>();
      bool? seen;
      // the resend's list is slow: it outruns its deadline
      unawaited(
        worker.enqueue('resend', (_) async {
          await list.future;
          seen = worker.busy('a');
          return .done;
        }),
      );
      async.flushMicrotasks();
      // meanwhile a's own edit goes, and is out
      unawaited(
        worker.enqueue('edit:a', (_) async {
          worker.hold('a');
          await edit.future;
          return .done;
        }, row: 'a'),
      );
      async.elapse(const Duration(seconds: 31));
      list.complete();
      async.flushMicrotasks();

      expect(seen, isTrue, reason: "a's edit is out: the resend leaves a for later");
      edit.complete();
      async.elapse(const Duration(seconds: 1));
      expect(worker.busy('a'), isFalse);
      worker.dispose();
    });
  });

  test('a row held again by the job whose row it is, past its deadline, is let go with it (#917)', () {
    fakeAsync((async) {
      final worker = SyncWorker(deadline: const Duration(seconds: 30), clock: () => async.elapsed);
      final out = Completer<void>();
      unawaited(
        worker.enqueue('edit:a', (_) async {
          await out.future;
          // its second request of a, after the deadline
          worker.hold('a');
          return .done;
        }, row: 'a'),
      );
      async.elapse(const Duration(seconds: 31));
      out.complete();
      async.elapse(const Duration(seconds: 1));

      expect(worker.busy('a'), isFalse, reason: 'never left busy for good');
      worker.dispose();
    });
  });

  test('a read a screen waits on goes ahead of the sends queued before it (found by the slow-network run)', () async {
    final worker = SyncWorker();
    addTearDown(worker.dispose);
    final ran = <String>[];
    final out = Completer<void>();
    unawaited(
      worker.enqueue('send:a', (_) async {
        await out.future;
        ran.add('a');
        return .done;
      }, row: 'a'),
    );
    await pumpEventQueue();
    for (final row in ['b', 'c']) {
      unawaited(
        worker.enqueue('send:$row', (_) async {
          ran.add(row);
          return .done;
        }, row: row),
      );
    }
    final page = worker.enqueue('page', (_) async {
      ran.add('page');
      return .done;
    }, read: true);

    out.complete();
    await page;
    await worker.settled;

    expect(ran, ['a', 'page', 'b', 'c']);
  });

  test('a due job of a row still busy past its deadline arms no timer: it waits for the settle, not a spin', () {
    fakeAsync((async) {
      final worker = SyncWorker(
        backoff: const [Duration(seconds: 1)],
        deadline: const Duration(seconds: 30),
        clock: () => async.elapsed,
      );
      var first = true;
      final ran = <String>[];
      unawaited(
        worker.enqueue('edit:a', (_) async {
          ran.add('edit');
          if (first) {
            first = false;
            return .later;
          }
          return .done;
        }, row: 'a'),
      );
      async.flushMicrotasks();
      final post = Completer<void>();
      unawaited(
        worker.enqueue('send:a', (_) async {
          ran.add('send');
          await post.future;
          return .done;
        }, row: 'a'),
      );
      async.elapse(const Duration(milliseconds: 500));
      async.elapse(const Duration(seconds: 31));

      expect(async.pendingTimers.where((timer) => timer.duration == Duration.zero), isEmpty);

      post.complete();
      async.elapse(const Duration(seconds: 1));
      expect(ran, ['edit', 'send', 'edit'], reason: 'it goes once the row settles');
      worker.dispose();
    });
  });

  test("a wake while a job is out past its deadline outlives that job's offline answer", () {
    fakeAsync((async) {
      final worker = SyncWorker(deadline: const Duration(seconds: 30), clock: () => async.elapsed);
      final post = Completer<void>();
      var tries = 0;
      unawaited(
        worker.enqueue('send:a', (_) async {
          // its first try's request went before the server was back
          if (tries++ > 0) return .done;
          await post.future;
          return .offline;
        }, row: 'a'),
      );
      async.elapse(const Duration(seconds: 31));
      // the server back, and the user writes another row
      worker.wake();
      var sent = false;
      unawaited(
        worker.enqueue('send:b', (_) async {
          sent = true;
          return .done;
        }, row: 'b'),
      );
      sent = false;
      // b went at once; the late offline answer of a, asked before the wake,
      // stops nothing: a write made after is sent
      post.complete();
      async.flushMicrotasks();
      unawaited(
        worker.enqueue('send:c', (_) async {
          sent = true;
          return .done;
        }, row: 'c'),
      );
      async.elapse(const Duration(seconds: 1));

      expect(sent, isTrue);
      worker.dispose();
    });
  });

  test('a read out past its deadline answers "not answered", and is done: never asked again, its late answer applied to nothing', () {
    fakeAsync((async) {
      final worker = SyncWorker(deadline: const Duration(seconds: 30), clock: () => async.elapsed);
      final read = Completer<void>();
      late SyncSession seen;
      var tries = 0;
      var answered = false;
      unawaited(
        worker
            .enqueue('page:1', (session) async {
              tries++;
              seen = session;
              await read.future;
              return .done;
            }, read: true)
            .then((_) => answered = true),
      );
      async.flushMicrotasks();

      async.elapse(const Duration(seconds: 31));
      expect(answered, isTrue, reason: 'its caller falls back on what is held');
      expect(seen.current, isFalse, reason: 'what it brings late applies to nothing');

      read.complete();
      async.elapse(const Duration(minutes: 10));
      expect(tries, 1, reason: 'a read is never backed off and asked again');
      worker.dispose();
    });
  });

  test('a job its caller waits on, out past its deadline, tells it still going and applies its answer as it lands', () {
    fakeAsync((async) {
      final worker = SyncWorker(deadline: const Duration(seconds: 30), clock: () => async.elapsed);
      final move = Completer<void>();
      var tries = 0;
      var applied = false;
      Object? told;
      unawaited(
        worker
            .enqueue(
              'move:1',
              (session) async {
                tries++;
                await move.future;
                // the session its caller asked in: what it does is applied
                applied = session.current;
                return .done;
              },
              read: true,
              onDeadline: .carriesOn,
            )
            .catchError((Object error) => told = error),
      );
      async.flushMicrotasks();

      async.elapse(const Duration(seconds: 31));
      expect(told, isA<JobStillGoing>());

      move.complete();
      async.elapse(const Duration(minutes: 10));
      expect(applied, isTrue);
      expect(tries, 1, reason: 'never sent a second time');
      worker.dispose();
    });
  });

  test('what a job throws after its deadline is reported, never dropped', () {
    fakeAsync((async) {
      final reported = <Object>[];
      final worker = SyncWorker(
        deadline: const Duration(seconds: 30),
        clock: () => async.elapsed,
        onError: (error, {stacktrace}) => reported.add(error as Object),
      );
      final fails = Completer<void>();
      unawaited(
        worker.enqueue('send:a', (_) async {
          await fails.future;
          throw StateError('late');
        }, row: 'a'),
      );
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 31));

      fails.complete();
      async.flushMicrotasks();

      expect(reported.single, isStateError);
      worker.dispose();
    });
  });

  test('a job whose body throws is reported, and the worker goes on', () async {
    final reported = <Object>[];
    final told = SyncWorker(onError: (error, {stacktrace}) => reported.add(error as Object));
    addTearDown(told.dispose);
    unawaited(told.enqueue('send:a', (_) async => throw StateError('a')));
    unawaited(told.enqueue('send:b', does('b'), row: 'b'));
    await told.settled;

    expect(reported.single, isStateError);
    expect(ran, ['b']);
  });

  test('a backed-off job whose due passes before its timer is set still runs', () async {
    // each look at the clock a millisecond on: the due is ahead when the
    // queue is looked at, and passed when the timer is set
    var now = Duration.zero;
    final stepped = SyncWorker(
      backoff: const [Duration(microseconds: 1500)],
      clock: () => now += const Duration(milliseconds: 1),
    );
    addTearDown(stepped.dispose);
    var tries = 0;
    unawaited(
      stepped.enqueue('send:a', (_) async {
        tries++;
        return switch (tries) {
          1 => JobOutcome.later,
          _ => JobOutcome.done,
        };
      }, row: 'a'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(tries, 2);
  });

  test('a walk goes behind what someone waits on, queued before it or not', () async {
    final out = Completer<void>();
    unawaited(
      worker.enqueue('send:x', (_) async {
        await out.future;
        ran.add('x');
        return .done;
      }),
    );
    unawaited(worker.enqueue('feed', does('feed'), read: true, background: true));
    unawaited(worker.enqueue('page:2', does('page'), read: true));
    unawaited(worker.enqueue('send:a', does('a'), row: 'a'));
    out.complete();
    await worker.settled;

    expect(ran, ['x', 'page', 'a', 'feed']);
  });

  test('parked is off the queue, not tried again until queued again', () async {
    unawaited(worker.enqueue('send:a', does('a', .parked), row: 'a'));
    await worker.settled;
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await worker.settled;

    expect(ran, ['a']);
  });

  test('a job removed before its turn never runs', () async {
    final out = Completer<void>();
    unawaited(
      worker.enqueue('send:x', (_) async {
        await out.future;
        return .done;
      }),
    );
    final removed = worker.enqueue('send:a', does('a'), row: 'a');
    worker.remove('send:a');
    await removed;
    out.complete();
    await worker.settled;

    expect(ran, isEmpty);
  });
}

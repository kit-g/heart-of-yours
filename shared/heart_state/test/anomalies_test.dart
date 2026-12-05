import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';

/// A mirror in memory, keeping a decision unsynced the way the database does.
class _Mirror implements LocalAnomalyService {
  final rows = <String, Anomaly>{};
  final unsynced = <String>{};

  /// When the list was last read whole, by account: what outlives a launch.
  final readAt = <String, DateTime>{};

  @override
  Future<DateTime?> anomaliesReadAt(String userId) async => readAt[userId];

  @override
  Future<void> storeAnomaliesReadAt(String userId, DateTime at) async => readAt[userId] = at;

  @override
  Future<List<Anomaly>> getAnomalies(String userId) async {
    return rows.values.toList()..sort((a, b) => b.detectedAt.compareTo(a.detectedAt));
  }

  @override
  Future<List<Anomaly>> unsyncedAnomalies(String userId) async => [for (final id in unsynced) rows[id]!];

  @override
  Future<void> storeAnomalies(Iterable<Anomaly> anomalies, String userId) async {
    final owed = {for (final id in unsynced) id: rows[id]!};
    rows
      ..clear()
      ..addEntries(anomalies.map((each) => MapEntry(each.id, owed[each.id] ?? each)));
    unsynced.retainWhere(rows.containsKey);
  }

  @override
  Future<void> storeAnomaly(Anomaly anomaly, String userId) async {
    rows[anomaly.id] = anomaly;
    unsynced.remove(anomaly.id);
  }

  @override
  Future<void> resolveAnomaly(String anomalyId, AnomalyStatus status, {required DateTime at}) async {
    rows[anomalyId] = _anomaly(anomalyId, setId: rows[anomalyId]!.setId, status: status.value);
    unsynced.add(anomalyId);
  }
}

Anomaly _anomaly(String id, {String? setId = 's1', String status = 'pending', int day = 2}) {
  return Anomaly.fromJson({
    'id': id,
    'workoutId': 'w1',
    'setId': ?setId,
    'reason': switch (setId) {
      String _ => 'outlier_weight',
      null => 'duration_left_running',
    },
    'observed': {'weight': 630, 'reps': 5},
    'status': status,
    'detectedAt': DateTime.utc(2026, 10, day).toIso8601String(),
  });
}

void main() {
  late _Mirror mirror;
  late MockAnomalyService remote;
  late RemoteAccess access;
  late Anomalies anomalies;
  late DateTime clock;

  Anomalies build() {
    return Anomalies(service: mirror, remoteService: remote, remote: access, now: () => clock)..userId = 'muffin';
  }

  setUp(() {
    mirror = _Mirror();
    remote = MockAnomalyService();
    access = RemoteAccess();
    clock = DateTime.utc(2026, 12, 1, 9);
    anomalies = build();
  });

  /// How many times the server's list was asked for since [clearInteractions].
  int reads() {
    return verify(
      remote.getAnomalies(userId: anyNamed('userId'), cursor: anyNamed('cursor'), limit: anyNamed('limit')),
    ).callCount;
  }

  void neverRead() {
    verifyNever(
      remote.getAnomalies(userId: anyNamed('userId'), cursor: anyNamed('cursor'), limit: anyNamed('limit')),
    );
  }

  void serve(List<List<Anomaly>> pages) {
    for (final (index, page) in pages.indexed) {
      final cursor = index == 0 ? null : pages[index - 1].last.id;
      when(
        remote.getAnomalies(userId: 'muffin', cursor: cursor, limit: anyNamed('limit')),
      ).thenAnswer((_) async => Page(items: page, hasMore: index < pages.length - 1));
    }
  }

  test('init reads every page of the server\'s list into the mirror', () async {
    serve([
      [_anomaly('a3', setId: 's3', day: 4), _anomaly('a2', setId: 's2', day: 3)],
      [_anomaly('a1', setId: null)],
    ]);

    await anomalies.init();

    expect(anomalies.map((each) => each.id), ['a3', 'a2', 'a1']);
    expect(anomalies.ofSet('s2')?.id, 'a2');
    expect(anomalies.durationOf('w1')?.id, 'a1');
    expect(anomalies.pending, hasLength(3));
  });

  test('a decision lands at once, goes up, and counts the entry out', () async {
    serve([
      [_anomaly('a1'), _anomaly('a2', setId: null)],
    ]);
    await anomalies.init();
    when(
      remote.resolveAnomaly(userId: 'muffin', anomalyId: 'a1', status: AnomalyStatus.invalid),
    ).thenAnswer((_) async => _anomaly('a1', status: 'invalid'));

    await anomalies.resolve(anomalies.ofSet('s1')!, .invalid);
    expect(anomalies.discardedSets, {'s1'});

    // the server has since dropped a2's flag: its list says so, read at once
    serve([
      [_anomaly('a1', status: 'invalid')],
    ]);
    await anomalies.resolve(anomalies.durationOf('w1')!, .invalid);

    expect(anomalies.discardedSets, {'s1'});
    expect(anomalies.durationOf('w1'), isNull, reason: 'the server forgot a2: it goes from here too');
    expect(anomalies.discardedDurations, isEmpty);
    expect(mirror.unsynced, isEmpty, reason: 'nothing is left to send again');
  });

  test('with the remote leg closed a decision waits, and goes up with the next pull', () async {
    serve([
      [_anomaly('a1')],
    ]);
    await anomalies.init();
    access.account = false;

    await anomalies.resolve(anomalies.single, .valid);
    verifyNever(
      remote.resolveAnomaly(userId: anyNamed('userId'), anomalyId: anyNamed('anomalyId'), status: anyNamed('status')),
    );
    expect(anomalies.single.status, AnomalyStatus.valid);

    access.account = true;
    when(
      remote.resolveAnomaly(userId: 'muffin', anomalyId: 'a1', status: AnomalyStatus.valid),
    ).thenAnswer((_) async => _anomaly('a1', status: 'valid'));
    serve([
      [_anomaly('a1', status: 'valid')],
    ]);
    await anomalies.pull();

    expect(mirror.unsynced, isEmpty);
    expect(anomalies.single.status, AnomalyStatus.valid);
  });

  test('a decision can be changed', () async {
    serve([
      [_anomaly('a1')],
    ]);
    await anomalies.init();
    when(
      remote.resolveAnomaly(userId: 'muffin', anomalyId: 'a1', status: anyNamed('status')),
    ).thenAnswer(
      (invocation) async => _anomaly('a1', status: (invocation.namedArguments[#status] as AnomalyStatus).value),
    );

    await anomalies.resolve(anomalies.single, .invalid);
    await anomalies.resolve(anomalies.single, .valid);

    expect(anomalies.single.status, AnomalyStatus.valid);
    expect(anomalies.discardedSets, isEmpty);
  });

  test('sign-out forgets them', () async {
    serve([
      [_anomaly('a1')],
    ]);
    await anomalies.init();

    anomalies.onSignOut();

    expect(anomalies, isEmpty);
    expect(anomalies.ofSet('s1'), isNull);
  });

  group('the server\'s list is read at most once a week on its own (#820)', () {
    setUp(() {
      serve([
        [_anomaly('a1')],
      ]);
    });

    test('however often the app comes back within the week, it is read once', () async {
      await anomalies.init();
      expect(reads(), 1);

      for (final later in [const Duration(minutes: 1), const Duration(days: 3), const Duration(days: 6, hours: 23)]) {
        clock = DateTime.utc(2026, 12, 1, 9).add(later);
        await anomalies.pull();
        await anomalies.init();
      }

      neverRead();
      expect(anomalies.single.id, 'a1', reason: 'what the device holds still shows');
    });

    test('the time is kept across a launch', () async {
      await anomalies.init();
      clearInteractions(remote);

      clock = clock.add(const Duration(days: 2));
      anomalies = build();
      await anomalies.init();

      neverRead();
      expect(anomalies.single.id, 'a1');
    });

    test('once the week has passed it is read again, with what the sweep found since', () async {
      await anomalies.init();
      clearInteractions(remote);
      serve([
        [_anomaly('a2', setId: 's2', day: 5), _anomaly('a1')],
      ]);

      clock = clock.add(const Duration(days: 7));
      await anomalies.pull();

      expect(reads(), 1);
      expect(anomalies.map((each) => each.id), ['a2', 'a1']);
    });

    test('a read that failed is no read: the next return tries again', () async {
      when(
        remote.getAnomalies(userId: anyNamed('userId'), cursor: anyNamed('cursor'), limit: anyNamed('limit')),
      ).thenThrow(StateError('offline'));
      final errors = <Object>[];
      anomalies = Anomalies(
        service: mirror,
        remoteService: remote,
        remote: access,
        now: () => clock,
        onError: (error, {stacktrace}) => errors.add(error as Object),
      )..userId = 'muffin';

      await anomalies.pull();
      expect(errors, hasLength(1));
      expect(mirror.readAt, isEmpty);

      serve([
        [_anomaly('a1')],
      ]);
      clock = clock.add(const Duration(minutes: 1));
      await anomalies.pull();

      expect(anomalies.single.id, 'a1');
      expect(mirror.readAt['muffin'], clock);
    });

    test('another account on the device is read for itself', () async {
      await anomalies.init();
      clearInteractions(remote);
      when(
        remote.getAnomalies(userId: 'biscuit', cursor: null, limit: anyNamed('limit')),
      ).thenAnswer((_) async => const Page(items: [], hasMore: false));

      anomalies
        ..onSignOut()
        ..userId = 'biscuit';
      await anomalies.init();

      expect(reads(), 1);
    });

    test('a decision owed from an offline spell goes up within the week, with no read', () async {
      await anomalies.init();
      access.account = false;
      await anomalies.resolve(anomalies.single, .invalid);
      access.account = true;
      clearInteractions(remote);
      when(
        remote.resolveAnomaly(userId: 'muffin', anomalyId: 'a1', status: AnomalyStatus.invalid),
      ).thenAnswer((_) async => _anomaly('a1', status: 'invalid'));

      clock = clock.add(const Duration(hours: 1));
      await anomalies.pull();

      verify(remote.resolveAnomaly(userId: 'muffin', anomalyId: 'a1', status: AnomalyStatus.invalid)).called(1);
      neverRead();
      expect(mirror.unsynced, isEmpty);
      expect(anomalies.discardedSets, {'s1'});
    });

    test('someone looking at the list reads it after a day, not before', () async {
      await anomalies.init();
      clearInteractions(remote);

      clock = clock.add(const Duration(hours: 23));
      await anomalies.pull(every: Anomalies.looking);
      neverRead();

      clock = clock.add(const Duration(hours: 1));
      await anomalies.pull(every: Anomalies.looking);
      expect(reads(), 1);
    });

    test('a look while a return is under way still gets its read, and two returns at once make one', () async {
      await anomalies.init();
      clearInteractions(remote);
      clock = clock.add(const Duration(days: 2));

      await Future.wait([anomalies.pull(), anomalies.pull(), anomalies.pull(every: Anomalies.looking)]);
      expect(reads(), 1);

      clearInteractions(remote);
      clock = clock.add(const Duration(days: 7));
      await Future.wait([anomalies.pull(), anomalies.pull()]);
      expect(reads(), 1);
    });

    test('a decision on a flag the server forgot drops it here at once, and is sent once', () async {
      await anomalies.init();
      // the entry was put right and last night's sweep dropped its flag
      serve([[]]);
      when(
        remote.resolveAnomaly(userId: 'muffin', anomalyId: 'a1', status: AnomalyStatus.valid),
      ).thenAnswer((_) async => null);
      clearInteractions(remote);

      clock = clock.add(const Duration(hours: 1));
      await anomalies.resolve(anomalies.single, .valid);

      expect(anomalies, isEmpty, reason: 'the dead flag is gone within the week');
      expect(mirror.unsynced, isEmpty);

      // nothing is owed any more: a return sends no decision again
      clearInteractions(remote);
      await anomalies.pull();
      verifyNever(
        remote.resolveAnomaly(
          userId: anyNamed('userId'),
          anomalyId: anyNamed('anomalyId'),
          status: anyNamed('status'),
        ),
      );
    });

    test('the same for one that waited offline: the pull that finds it forgotten reads the list', () async {
      await anomalies.init();
      access.account = false;
      await anomalies.resolve(anomalies.single, .invalid);
      access.account = true;
      serve([[]]);
      when(
        remote.resolveAnomaly(userId: 'muffin', anomalyId: 'a1', status: AnomalyStatus.invalid),
      ).thenAnswer((_) async => null);
      clearInteractions(remote);

      clock = clock.add(const Duration(hours: 1));
      await anomalies.pull();

      expect(reads(), 1);
      expect(anomalies, isEmpty);
      expect(anomalies.discardedSets, isEmpty);
    });

    test('a flagged entry changed here is read for again a day on, not a week', () async {
      await anomalies.init();
      clearInteractions(remote);
      clock = clock.add(const Duration(days: 1));

      // the 630 kg set is put right
      await anomalies.entryChanged('w1');
      await anomalies.pull();
      neverRead();

      // someone opens the list an hour on, before the sweep has run: that
      // read does not put the next one a week off
      clock = clock.add(const Duration(hours: 1));
      await anomalies.pull(every: Anomalies.looking);
      expect(reads(), 1);
      clearInteractions(remote);

      // the next day's return finds the flag gone
      serve([[]]);
      clock = clock.add(const Duration(hours: 23));
      await anomalies.pull();
      expect(reads(), 1);
      expect(anomalies, isEmpty);
    });

    test('a workout with nothing flagged changes nothing about the read', () async {
      await anomalies.init();
      final read = mirror.readAt['muffin'];

      await anomalies.entryChanged('another');

      expect(mirror.readAt['muffin'], read);
    });

    test('one decision the server fails on holds up neither the others nor the read', () async {
      serve([
        [_anomaly('a1'), _anomaly('a2', setId: 's2', day: 1)],
      ]);
      await anomalies.init();
      access.account = false;
      for (final each in anomalies.toList()) {
        await anomalies.resolve(each, .invalid);
      }
      access.account = true;
      final errors = <Object>[];
      anomalies = Anomalies(
        service: mirror,
        remoteService: remote,
        remote: access,
        now: () => clock,
        onError: (error, {stacktrace}) => errors.add(error),
      )..userId = 'muffin';
      when(
        remote.resolveAnomaly(userId: 'muffin', anomalyId: 'a1', status: AnomalyStatus.invalid),
      ).thenThrow(StateError('500'));
      when(
        remote.resolveAnomaly(userId: 'muffin', anomalyId: 'a2', status: AnomalyStatus.invalid),
      ).thenAnswer((_) async => _anomaly('a2', setId: 's2', status: 'invalid', day: 1));
      clearInteractions(remote);

      clock = clock.add(const Duration(days: 8));
      await anomalies.pull();

      expect(errors, hasLength(1));
      expect(mirror.unsynced, {'a1'});
      expect(reads(), 1);
    });

    test('a sign-in while the last account\'s pull is under way reads for itself', () async {
      final held = Completer<Page<Anomaly>>();
      when(
        remote.getAnomalies(userId: 'muffin', cursor: null, limit: anyNamed('limit')),
      ).thenAnswer((_) => held.future);
      when(
        remote.getAnomalies(userId: 'biscuit', cursor: null, limit: anyNamed('limit')),
      ).thenAnswer((_) async => Page(items: [_anomaly('b1')], hasMore: false));

      final first = anomalies.pull();
      // far enough along to be asking the server as the first account
      await Future<void>.delayed(.zero);
      anomalies.onSignOut();
      anomalies.userId = 'biscuit';
      final second = anomalies.pull();
      held.complete(Page(items: [_anomaly('a1')], hasMore: false));
      await Future.wait([first, second]);

      expect(anomalies.single.id, 'b1');
      expect(mirror.readAt, contains('biscuit'));
    });

    test('a clock set back does not hold the read off for good', () async {
      await anomalies.init();
      clearInteractions(remote);

      clock = clock.subtract(const Duration(days: 30));
      await anomalies.pull();

      expect(reads(), 1);
    });
  });
}

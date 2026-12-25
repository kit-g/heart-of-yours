import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

/// The last copies (#918), in memory.
class _Store implements LocalSnapshotService {
  final kept = <(String, String), String>{};

  @override
  Future<String?> getSnapshot(String userId, String kind) async => kept[(userId, kind)];

  @override
  Future<void> storeSnapshot(String userId, String kind, String json) async => kept[(userId, kind)] = json;

  @override
  Future<void> forgetSnapshots(String userId) async => kept.removeWhere((key, _) => key.$1 == userId);
}

class _Connections implements CoachingService {
  final connections = <Connection>[];

  /// Holds the read until it completes.
  Completer<void>? holding;

  @override
  Future<List<Connection>> getConnections() async {
    final read = [...connections];
    await holding?.future;
    return read;
  }

  final shares = <String, Set<String>>{};

  @override
  Future<Connection> setConnectionShares(String connectionId, Set<String> shares) async {
    this.shares[connectionId] = shares;
    final held = connections.firstWhere((each) => each.connectionId == connectionId);
    return Connection.fromJson({
      ...held.toMap(),
      'shares': [...shares],
    });
  }

  @override
  Future<List<HiddenWorkout>> getHiddenWorkouts() async => [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Connection _client(String id) {
  return Connection(
    targetId: id,
    role: .coach,
    domain: .fitness,
    status: .active,
    createdAt: DateTime.utc(2026, 11, 7),
    connectionId: 'connection-$id',
    acceptedAt: DateTime.utc(2026, 11, 7),
    name: 'Muffin',
  );
}

void main() {
  test("a read that lands after the account changed is neither shown nor kept as the next one's", () async {
    final store = _Store();
    final server = _Connections()
      ..connections.add(_client('muffin'))
      ..holding = Completer();
    final coaching = Coaching(service: server, snapshots: store)..userId = 'coach';
    final reading = coaching.load();
    await pumpEventQueue();

    coaching
      ..onSignOut()
      ..userId = 'someone';
    server.holding!.complete();
    await reading;
    await pumpEventQueue();

    expect(coaching.all, isEmpty);
    expect(store.kept[('someone', 'connections')], isNull);
  });

  test('a change after the read is kept for the next cold start too', () async {
    final store = _Store();
    final server = _Connections()..connections.add(_client('muffin'));
    final coaching = Coaching(service: server, snapshots: store)..userId = 'coach';
    await coaching.load();
    await coaching.setShare(coaching.clients.first, ConnectionShare.values.first, on: true);
    await pumpEventQueue();

    final next = Coaching(service: server, snapshots: store, remote: RemoteAccess(allowed: false))..userId = 'coach';
    await pumpEventQueue();
    expect(next.all.single.shares, contains(ConnectionShare.values.first.name));
  });

  test('shares are never sent from the last copy: the server is read first', () async {
    final store = _Store();
    final server = _Connections()..connections.add(_client('muffin'));
    final first = Coaching(service: server, snapshots: store)..userId = 'coach';
    await first.load();
    await pumpEventQueue();
    // changed elsewhere since the copy was kept
    server.connections
      ..clear()
      ..add(
        Connection.fromJson({
          ..._client('muffin').toMap(),
          'shares': ['history'],
        }),
      );

    final next = Coaching(service: server, snapshots: store)..userId = 'coach';
    await pumpEventQueue();
    expect(next.restored, isTrue);
    await next.setShare(next.all.single, ConnectionShare.values.firstWhere((each) => each.name == 'goals'), on: true);

    expect(server.shares['connection-muffin'], {'history', 'goals'});
  });

  test('the connections last read show at a cold start, before the server is asked (#918)', () async {
    final store = _Store();
    final server = _Connections()..connections.add(_client('muffin'));

    // a session that read them
    final first = Coaching(service: server, snapshots: store)..userId = 'coach';
    await first.load();
    await pumpEventQueue();

    // the next launch, with no token yet: nothing may be read
    final next = Coaching(service: server, snapshots: store, remote: RemoteAccess(allowed: false));
    next.userId = 'coach';
    await pumpEventQueue();

    expect(next.clients.map((each) => (each.targetId, each.name)), [('muffin', 'Muffin')]);
    expect(next.status, CoachingStatus.idle);
  });

  test("a copy is another account's to show, never this one's", () async {
    final store = _Store();
    final server = _Connections()..connections.add(_client('muffin'));
    final first = Coaching(service: server, snapshots: store)..userId = 'coach';
    await first.load();
    await pumpEventQueue();

    final other = Coaching(service: server, snapshots: store, remote: RemoteAccess(allowed: false))..userId = 'someone';
    await pumpEventQueue();
    expect(other.all, isEmpty);
  });

  test('an unreadable copy is no copy, and is reported', () async {
    final store = _Store()..kept[('coach', 'connections')] = '{not json';
    final errors = <Object>[];
    final coaching = Coaching(
      service: _Connections(),
      snapshots: store,
      remote: RemoteAccess(allowed: false),
      onError: (error, {stacktrace}) => errors.add(error),
    )..userId = 'coach';
    await pumpEventQueue();
    expect(coaching.all, isEmpty);
    expect(errors, hasLength(1));
  });

  test('the push settings last read show too', () async {
    final store = _Store()
      ..kept[('coach', 'pushes')] =
          '[{"topics":[{"topic":"message","group":"coaching","name":"Messages","description":"",'
          '"delivery":"push","options":["push","off"]}],"forPeople":[]}]';
    final pushes = Pushes(service: _NoPushes(), snapshots: store, remote: RemoteAccess(allowed: false))
      ..userId = 'coach';
    await pumpEventQueue();
    expect(pushes.topics.map((each) => each.topic), ['message']);
  });
}

class _NoPushes implements RemotePushService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

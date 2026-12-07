import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

import 'test_utils.dart';

/// The server's side, in memory.
class _Server implements CoachingService {
  final connections = <Connection>[];
  final hidden = <String, DateTime>{};

  /// Thrown by the next write, as the service would throw the body.
  Object? refuse;

  var reads = 0;

  Connection _write(String id, Connection Function(Connection) change) {
    if (refuse case final refusal?) throw refusal;
    final index = connections.indexWhere((each) => each.connectionId == id);
    return connections[index] = change(connections[index]);
  }

  @override
  Future<List<Connection>> getConnections() async {
    reads++;
    // as the server held them when asked, however late the answer lands
    final asked = List.of(connections);
    await holdReads?.future;
    return asked;
  }

  /// Holds the answer to a connections read, and to a lift, until completed.
  Completer<void>? holdReads;
  Completer<void>? holdLifts;
  var lifts = 0;

  @override
  Future<Connection> setConnectionShares(String connectionId, Set<String> shares) async {
    return _write(connectionId, (each) => _with(each, shares: [...shares]));
  }

  @override
  Future<Connection> setConnectionStatus(String connectionId, ConnectionStatus status) async {
    return _write(connectionId, (each) => _with(each, status: status));
  }

  @override
  Future<Connection> nameConnection(String connectionId, String? name) async {
    return _write(
      connectionId,
      (each) => Connection(
        targetId: each.targetId,
        role: each.role,
        domain: each.domain,
        status: each.status,
        createdAt: each.createdAt,
        connectionId: each.connectionId,
        acceptedAt: each.acceptedAt,
        shares: each.shares,
        // taken back: to what the other person goes by in Heart
        name: name ?? 'Muffin',
        namedByYou: name != null,
        nameSetByYou: name != null,
        fallbackName: switch (name) {
          null => null,
          String() => 'Muffin',
        },
      ),
    );
  }

  @override
  Future<void> endConnection(String connectionId) async {
    _write(connectionId, (each) => _with(each, status: .severed));
  }

  @override
  Future<List<HiddenWorkout>> getHiddenWorkouts() async {
    return [for (final MapEntry(:key, :value) in hidden.entries) HiddenWorkout(id: key, at: value)];
  }

  @override
  Future<void> hideWorkout(String workoutId, {DateTime? at}) async {
    if (refuse case final refusal?) throw refusal;
    hidden[workoutId] = at ?? DateTime.utc(2026);
  }

  @override
  Future<void> unhideWorkout(String workoutId) async {
    hidden.remove(workoutId);
  }

  // ---- invitations ----

  final invitations = <Invitation>[];
  final blocked = <BlockedPerson>[];
  final declined = <String>[];
  final blockedLinks = <String>[];
  var tokens = 0;

  /// Pages of two, as a paging server would hand them over.
  static const _page = 2;

  Invitation _invitation(String id, String name, {String status = 'pending', String? token}) {
    return Invitation(
      id: id,
      name: name,
      status: status,
      role: 'COACH',
      domain: 'fitness',
      expiresAt: DateTime.utc(2026, 11, 15),
      createdAt: DateTime.utc(2026, 11, 8),
      token: token,
    );
  }

  @override
  Future<Invitation> createInvitation(String name, {String? programId}) async {
    if (refuse case final refusal?) throw refusal;
    final invitation = _invitation('i${invitations.length}', name, token: 'token-${tokens++}');
    invitations.insert(0, invitation);
    return invitation;
  }

  @override
  Future<({List<Invitation> items, String? cursor})> getInvitations({String? cursor}) async {
    final start = int.parse(cursor ?? '0');
    final end = (start + _page).clamp(0, invitations.length);
    return (items: invitations.sublist(start, end), cursor: end < invitations.length ? '$end' : null);
  }

  @override
  Future<Invitation> resendInvitation(String invitationId) async {
    final old = invitations.firstWhere((each) => each.id == invitationId);
    return _invitation(old.id, old.name, token: 'token-${tokens++}');
  }

  @override
  Future<void> cancelInvitation(String invitationId) async {}

  @override
  Future<InvitationPreview?> previewInvitation(String token) async {
    return switch (token) {
      'good' => InvitationPreview.fromJson({'inviterName': 'Alex', 'good': true}),
      'gone' => InvitationPreview.fromJson({'good': false}),
      _ => null,
    };
  }

  @override
  Future<AcceptedInvitation> acceptInvitation(String token, Set<ConnectionShare> shares) async {
    if (refuse case final refusal?) throw refusal;
    final connection = _connection('alex', .student, shares: [for (final share in shares) share.name]);
    connections.add(connection);
    return AcceptedInvitation(connection);
  }

  @override
  Future<void> declineInvitation(String token) async => declined.add(token);

  @override
  Future<void> blockInviter(String token) async => blockedLinks.add(token);

  @override
  Future<({List<BlockedPerson> items, String? cursor})> getBlocks({String? cursor}) async {
    final asked = List.of(blocked);
    await holdBlocks?.future;
    return (items: asked, cursor: null);
  }

  Completer<void>? holdBlocks;

  @override
  Future<void> liftBlock(String userId) async {
    lifts++;
    await holdLifts?.future;
    blocked.removeWhere((each) => each.id == userId);
  }
}

Connection _connection(
  String targetId,
  ConnectionRole role, {
  ConnectionStatus status = .active,
  List<String> shares = const [],
}) {
  return Connection(
    targetId: targetId,
    role: role,
    domain: .fitness,
    status: status,
    createdAt: DateTime.utc(2026, 11, 7),
    connectionId: 'connection-$targetId',
    acceptedAt: DateTime.utc(2026, 11, 7),
    shares: shares,
  );
}

Connection _with(Connection connection, {ConnectionStatus? status, List<String>? shares}) {
  return Connection(
    targetId: connection.targetId,
    role: connection.role,
    domain: connection.domain,
    status: status ?? connection.status,
    createdAt: connection.createdAt,
    connectionId: connection.connectionId,
    acceptedAt: connection.acceptedAt,
    shares: shares ?? connection.shares,
  );
}

/// What was logged, as lists a deep match can compare: a record holds its
/// map by identity.
List<List<Object>> _logged(ReportedAnalytics reported) {
  return [
    for (final (name, parameters) in reported.events) [name, parameters],
  ];
}

void main() {
  late _Server server;
  late Coaching coaching;

  setUp(() {
    server = _Server();
    coaching = Coaching(service: server);
  });

  test('reads nothing until asked', () {
    expect(coaching.status, CoachingStatus.idle);
    expect(server.reads, 0);
  });

  test("sorts this account's clients from its coaches, live or paused, never ended", () async {
    server.connections.addAll([
      _connection('muffin', .coach),
      _connection('biscuit', .coach, status: .paused),
      _connection('pepper', .coach, status: .severed),
      _connection('alex', .student),
      _connection('sam', .peer),
    ]);

    await coaching.load();

    expect(coaching.status, CoachingStatus.loaded);
    expect(coaching.clients.map((each) => each.targetId), ['muffin', 'biscuit']);
    expect(coaching.coaches.map((each) => each.targetId), ['alex']);
    expect(coaching.hasCoach, isTrue);
    expect(coaching.all, hasLength(5));
  });

  test('a closed remote leg reads nothing: coaching needs an account', () async {
    coaching = Coaching(service: server, remote: RemoteAccess(allowed: false));
    await coaching.load();
    expect(server.reads, 0);
    expect(coaching.status, CoachingStatus.idle);
  });

  test('a failed read reports the error and says so', () async {
    final errors = [];
    coaching = Coaching(service: _Failing(), onError: (error, {stacktrace}) => errors.add(error));
    await coaching.load();
    expect(coaching.status, CoachingStatus.failed);
    expect(errors, hasLength(1));
  });

  test("a student's shares change once the server agrees", () async {
    server.connections.add(_connection('alex', .student, shares: ['history']));
    await coaching.load();

    await coaching.setShare(coaching.coaches.single, .goals, on: true);

    expect(coaching.coaches.single.shares, ['history', 'goals']);
  });

  test('the assistant share turned off stays off through the next change (#583)', () async {
    server.connections.add(_connection('alex', .student, shares: ['history', 'goals', 'assistant']));
    await coaching.load();
    // the card as it was drawn: both taps are made against this one
    final drawn = coaching.coaches.single;

    final off = coaching.setShare(drawn, .assistant, on: false);
    expect(coaching.sharing('connection-alex'), isTrue, reason: 'its switches wait');
    final goals = coaching.setShare(drawn, .goals, on: false);
    await (off, goals).wait;

    expect(server.connections.single.shares, ['history'], reason: 'the second write did not put the first back');
    expect(coaching.coaches.single.shares, ['history']);
    expect(coaching.sharing('connection-alex'), isFalse);
  });

  test('a refused share change is its own caller\'s to hear of, and the one behind it still goes', () async {
    server.connections.add(_connection('alex', .student, shares: ['history']));
    await coaching.load();
    final drawn = coaching.coaches.single;
    server.refuse = refusedAs({'code': 'forbidden'});

    final refused = coaching.setShare(drawn, .goals, on: true);
    // the server is itself again by the time the first has been refused
    final heard = refused.then<Object?>(
      (_) => null,
      onError: (Object error) {
        server.refuse = null;
        return error;
      },
    );
    // asked for while the first is still out: it waits its turn, and goes
    final next = coaching.setShare(drawn, .assistant, on: true);
    expect(await heard, isRefusal('forbidden'));
    await next;

    expect(coaching.coaches.single.shares, ['history', 'assistant']);
  });

  test('a read that began before a share changed does not bring the old list back', () async {
    server.connections.add(_connection('alex', .student, shares: ['history', 'assistant']));
    await coaching.load();
    final gate = server.holdReads = Completer<void>();

    // the read answers with the list as it was when it was asked for
    final read = coaching.load();
    await coaching.setShare(coaching.coaches.single, .assistant, on: false);
    gate.complete();
    await read;

    expect(coaching.coaches.single.shares, ['history']);
  });

  test('a share this build does not know goes back as it came', () async {
    server.connections.add(_connection('alex', .student, shares: ['history', 'photos']));
    await coaching.load();

    await coaching.setShare(coaching.coaches.single, .goals, on: true);
    await coaching.setShare(coaching.coaches.single, .history, on: false);

    expect(coaching.coaches.single.shares.toSet(), {'goals', 'photos'});
  });

  test('a refused write throws and changes nothing here', () async {
    server.connections.add(_connection('muffin', .coach));
    await coaching.load();
    server.refuse = refusedAs({'code': 'forbidden'});

    await expectLater(
      coaching.setShare(coaching.clients.single, .goals, on: true),
      throwsA(isRefusal('forbidden')),
    );
    expect(coaching.clients.single.shares, isEmpty);
  });

  test("a coach's name for a client replaces the connection once the server agrees (#753)", () async {
    server.connections.add(
      Connection(
        targetId: 'sam',
        role: .coach,
        domain: .fitness,
        status: .active,
        createdAt: DateTime.utc(2026),
        connectionId: 'c-sam',
        name: 'Muffin',
      ),
    );
    await coaching.load();

    final named = await coaching.name('c-sam', 'Sam');
    expect((named.name, named.namedByYou), ('Sam', true));
    expect(coaching.all.single.name, 'Sam');

    await coaching.name('c-sam', null);
    expect((coaching.all.single.name, coaching.all.single.namedByYou), ('Muffin', false));

    server.refuse = refusedAs({'code': 'forbidden'});
    await expectLater(coaching.name('c-sam', 'Pip'), throwsA(isA<ServerRefusal>()));
    expect(coaching.all.single.name, 'Muffin');
  });

  test('a name reaches every connection with the same client, and outlives a read already out (#753)', () async {
    Connection sam(String id, ConnectionDomain domain) => Connection(
      targetId: 'sam',
      role: .coach,
      domain: domain,
      status: .active,
      createdAt: DateTime.utc(2026),
      connectionId: id,
      name: 'Muffin',
    );
    server.connections.addAll([sam('c-fit', .fitness), sam('c-run', ConnectionDomain.values.last)]);
    await coaching.load();

    final reading = coaching.load();
    await coaching.name('c-fit', 'Sam');
    await reading;

    expect(coaching.all.map((each) => (each.name, each.namedByYou)), [('Sam', true), ('Sam', true)]);
  });

  test('a student names their coach the same way, and can take the name back (#753)', () async {
    server.connections.add(_connection('whiskers', .student));
    await coaching.load();
    var told = 0;
    coaching.addListener(() => told++);

    await coaching.name('connection-whiskers', 'Coach W');

    final coach = coaching.coaches.single;
    expect((coach.name, coach.namedByYou, coach.nameSetByYou, coach.fallbackName), ('Coach W', true, true, 'Muffin'));
    expect(told, greaterThan(0));

    await coaching.name('connection-whiskers', null);
    final back = coaching.coaches.single;
    expect((back.name, back.nameSetByYou, back.fallbackName), ('Muffin', false, null));
  });

  test('a name is for the person, whichever side they are on, and outlives a read (#753)', () async {
    // the same person as a coach and as a client: the server keeps one name
    server.connections.addAll([
      Connection(
        targetId: 'whiskers',
        role: .student,
        domain: .fitness,
        status: .active,
        createdAt: DateTime.utc(2026),
        connectionId: 'c-theirs',
        name: 'whiskers',
      ),
      Connection(
        targetId: 'whiskers',
        role: .coach,
        domain: .fitness,
        status: .active,
        createdAt: DateTime.utc(2026),
        connectionId: 'c-mine',
        name: 'whiskers',
      ),
    ]);
    await coaching.load();

    final reading = coaching.load();
    await coaching.name('c-theirs', 'Coach W');
    await reading;

    expect(coaching.coaches.single.name, 'Coach W');
    expect(coaching.clients.single.name, 'Coach W');
    expect(coaching.clients.single.nameSetByYou, isTrue);

    await coaching.name('c-mine', null);
    expect(coaching.all.map((each) => (each.name, each.nameSetByYou)), [('Muffin', false), ('Muffin', false)]);
  });

  test('ending a connection keeps what its name can go back to', () async {
    server.connections.add(_connection('whiskers', .student));
    await coaching.load();
    await coaching.name('connection-whiskers', 'Coach W');

    await coaching.end(coaching.coaches.single);

    final ended = coaching.all.single;
    expect((ended.name, ended.nameSetByYou, ended.fallbackName), ('Coach W', true, 'Muffin'));
  });

  test('pausing keeps a connection current, and ending takes it out', () async {
    server.connections.add(_connection('alex', .student));
    await coaching.load();

    await coaching.pause(coaching.coaches.single);
    expect(coaching.coaches.single.status, ConnectionStatus.paused);

    await coaching.resume(coaching.coaches.single);
    expect(coaching.coaches.single.status, ConnectionStatus.active);

    await coaching.end(coaching.coaches.single);
    expect(coaching.coaches, isEmpty);
    expect(coaching.all.single.status, ConnectionStatus.severed);
  });

  test('blocking ends a connection, kept as blocked', () async {
    server.connections.add(_connection('alex', .student));
    await coaching.load();

    await coaching.block(coaching.coaches.single);

    expect(coaching.coaches, isEmpty);
    expect(coaching.all.single.status, ConnectionStatus.blocked);
  });

  test('blocks are read only once a read comes back, and forgotten on sign-out (#819)', () async {
    expect(coaching.blocksRead, isFalse, reason: 'an empty list before a read says nothing');
    await coaching.loadBlocks();
    expect(coaching.blocksRead, isTrue);
    coaching.onSignOut();
    expect(coaching.blocksRead, isFalse);
  });

  test('a block is lifted from the connection it ended, which stays ended (#818)', () async {
    server.connections.add(_connection('alex', .student));
    await coaching.load();
    await coaching.block(coaching.coaches.single);
    server.blocked.add(BlockedPerson.fromJson({'id': 'alex', 'name': 'Alex', 'since': '2026-11-07T21:05:35Z'}));
    await coaching.loadBlocks();

    await coaching.unblock(coaching.all.single);

    expect(server.blocked, isEmpty);
    expect(coaching.blocks, isEmpty);
    expect(coaching.all.single.status, ConnectionStatus.severed, reason: 'no longer read as blocked');
    expect(coaching.coaches, isEmpty, reason: 'and nothing came back by itself');
  });

  test('lifted from the list, the conversation it was made in reads as ended too (#818)', () async {
    server.connections.add(_connection('alex', .student));
    await coaching.load();
    await coaching.block(coaching.coaches.single);
    server.blocked.add(BlockedPerson.fromJson({'id': 'alex', 'name': 'Alex', 'since': '2026-11-07T21:05:35Z'}));
    await coaching.loadBlocks();

    await coaching.lift(coaching.blocks.single);

    expect(coaching.all.single.status, ConnectionStatus.severed);
  });

  test('someone blocked is in the list at once, with no read of it (#818)', () async {
    server.connections.add(_connection('alex', .coach));
    await coaching.load();

    await coaching.block(coaching.clients.single);

    expect(coaching.blocks.single.id, 'alex');
    // and a read that says the same lists them once
    server.blocked.add(BlockedPerson.fromJson({'id': 'alex', 'name': 'Alex', 'since': '2026-11-07T21:05:35Z'}));
    await coaching.loadBlocks();
    expect(coaching.blocks.single.name, 'Alex');
  });

  test('an unblock asked for twice is lifted once (#818)', () async {
    server.connections.add(_connection('alex', .coach));
    await coaching.load();
    await coaching.block(coaching.clients.single);
    server.holdLifts = Completer();

    final first = coaching.unblock(coaching.all.single);
    expect(coaching.lifting('alex'), isTrue);
    final second = coaching.unblock(coaching.all.single);
    server.holdLifts!.complete();
    await (first, second).wait;

    expect(server.lifts, 1);
    expect(coaching.lifting('alex'), isFalse);
    expect(coaching.blocks, isEmpty);
  });

  test('a read that began before a lift does not bring the block back (#818)', () async {
    server.connections.add(_connection('alex', .coach));
    await coaching.load();
    await coaching.block(coaching.clients.single);
    server.holdReads = Completer();

    final read = coaching.load();
    await coaching.unblock(coaching.all.single);
    server.holdReads!.complete();
    await read;

    expect(coaching.all.single.status, ConnectionStatus.severed);
  });

  test('a read of the blocks that began before one was made, or lifted, follows what came after (#818)', () async {
    server.connections
      ..add(_connection('alex', .coach))
      ..add(_connection('sam', .coach));
    server.blocked.add(BlockedPerson.fromJson({'id': 'sam', 'name': 'Sam', 'since': '2026-11-07T21:05:35Z'}));
    await coaching.load();
    await coaching.loadBlocks();
    final held = Completer<void>();
    server.holdBlocks = held;

    final read = coaching.loadBlocks();
    await coaching.block(coaching.clients.firstWhere((each) => each.targetId == 'alex'));
    await coaching.lift(coaching.blocks.firstWhere((each) => each.id == 'sam'));
    held.complete();
    await read;

    expect(coaching.blocks.map((each) => each.id), ['alex']);
  });

  test('hiding and unhiding a workout', () async {
    server.hidden['already'] = DateTime.utc(2026, 11, 1);
    await coaching.load();
    expect(coaching.isHidden('already'), isTrue);

    await coaching.hide('legs');
    expect(coaching.hiddenWorkouts, {'already', 'legs'});
    expect(server.hidden.keys, contains('legs'));

    await coaching.unhide('already');
    expect(coaching.hiddenWorkouts, {'legs'});
  });

  test('a hide the server refused leaves the workout visible', () async {
    server.refuse = refusedAs({'code': 'not_found'});
    await expectLater(coaching.hide('gone'), throwsA(anything));
    expect(coaching.isHidden('gone'), isFalse);
  });

  test('signing out forgets everything', () async {
    server.connections.add(_connection('muffin', .coach));
    server.hidden['legs'] = DateTime.utc(2026);
    await coaching.load();

    coaching.onSignOut();

    expect(coaching.all, isEmpty);
    expect(coaching.hiddenWorkouts, isEmpty);
    expect(coaching.status, CoachingStatus.idle);
  });

  group('invitations (#553)', () {
    test('every page of them is read, newest first', () async {
      for (final name in ['Muffin', 'Biscuit', 'Pepper']) {
        await server.createInvitation(name);
      }
      await coaching.loadInvitations();
      expect(coaching.invitations.map((each) => each.name), ['Pepper', 'Biscuit', 'Muffin']);
    });

    test('a new one is at the top, carrying the token to share', () async {
      await coaching.loadInvitations();
      final invitation = await coaching.invite('Muffin');
      expect(invitation.token, isNotNull);
      expect(coaching.invitations.first.name, 'Muffin');
      expect(coaching.pendingInvitations, hasLength(1));
    });

    test('a refused one throws and lists nothing', () async {
      server.refuse = refusedAs({'code': 'coaching_beta'});
      await expectLater(coaching.invite('Muffin'), throwsA(isRefusal('coaching_beta')));
      expect(coaching.invitations, isEmpty);
    });

    test('resending replaces the link; cancelling leaves it listed, canceled', () async {
      final first = await coaching.invite('Muffin');
      final renewed = await coaching.resend(first);
      expect(renewed.token, isNot(first.token));
      expect(coaching.invitations.single.token, renewed.token);

      await coaching.cancel(coaching.invitations.single);
      expect(InvitationStatus.of(coaching.invitations.single), InvitationStatus.canceled);
      expect(coaching.pendingInvitations, isEmpty);
    });

    test('a status this build does not know reads as no longer good', () {
      final invitation = Invitation(
        id: 'i',
        name: 'Muffin',
        status: 'withdrawn-by-moon',
        role: 'COACH',
        domain: 'fitness',
        expiresAt: DateTime.utc(2026),
        createdAt: DateTime.utc(2026),
      );
      expect(InvitationStatus.of(invitation), InvitationStatus.expired);
    });

    test('accepting a link puts the coach among this account\'s coaches at once', () async {
      expect((await coaching.preview('good'))?.inviterName, 'Alex');
      expect((await coaching.preview('gone'))?.good, isFalse);
      expect(await coaching.preview('never'), isNull);

      await coaching.accept('good', {.history});

      expect(coaching.coaches.single.targetId, 'alex');
      expect(coaching.coaches.single.shares, ['history']);
    });

    test('declining and blocking a link go to the server', () async {
      await coaching.decline('good');
      await coaching.blockInviter('good');
      expect(server.declined, ['good']);
      expect(server.blockedLinks, ['good']);
    });

    test('blocks are listed, and lifting one takes it off', () async {
      server.blocked.add(BlockedPerson.fromJson({'id': 'alex', 'name': 'Alex', 'since': '2026-11-07T21:05:35Z'}));
      await coaching.loadBlocks();
      expect(coaching.blocks.single.name, 'Alex');

      await coaching.lift(coaching.blocks.single);
      expect(coaching.blocks, isEmpty);
      expect(server.blocked, isEmpty);
    });

    test('signing out forgets invitations and blocks too', () async {
      await coaching.invite('Muffin');
      coaching.onSignOut();
      expect(coaching.invitations, isEmpty);
    });
  });

  group('analytics (#568)', () {
    late ReportedAnalytics reported;

    setUp(() {
      reported = ReportedAnalytics();
      coaching = Coaching(
        service: server,
        analytics: Analytics(service: reported),
      );
    });

    test("each change is counted once the server took it, with this account's side", () async {
      server.connections.addAll([_connection('alex', .student), _connection('muffin', .coach)]);
      await coaching.load();

      await coaching.pause(coaching.coaches.single);
      await coaching.resume(coaching.coaches.single);
      await coaching.end(coaching.coaches.single);
      await coaching.block(coaching.clients.single);

      expect(_logged(reported), [
        [
          'coaching_changed',
          {'role': 'student', 'coaching_action': 'paused'},
        ],
        [
          'coaching_changed',
          {'role': 'student', 'coaching_action': 'resumed'},
        ],
        [
          'coaching_changed',
          {'role': 'student', 'coaching_action': 'ended'},
        ],
        [
          'coaching_changed',
          {'role': 'coach', 'coaching_action': 'blocked'},
        ],
      ]);
    });

    test('a change the server refused is not counted', () async {
      server.connections.add(_connection('alex', .student));
      await coaching.load();
      server.refuse = refusedAs({'code': 'forbidden'});

      await expectLater(coaching.pause(coaching.coaches.single), throwsA(isA<ServerRefusal>()));

      expect(reported.events, isEmpty);
    });

    test('an invitation made, and each answer to one', () async {
      await coaching.invite('Muffin');
      await coaching.accept('good', {.history});
      await coaching.decline('good');
      await coaching.blockInviter('good');

      expect(_logged(reported), [
        [
          'invitation_created',
          {'with_program': 'false'},
        ],
        [
          'invitation_answered',
          {'accepted': 'true'},
        ],
        [
          'invitation_answered',
          {'accepted': 'false'},
        ],
        [
          'invitation_answered',
          {'accepted': 'false'},
        ],
      ]);
    });

    test('a refused invitation is not counted', () async {
      server.refuse = refusedAs({'code': 'coaching_beta'});

      await expectLater(coaching.invite('Muffin'), throwsA(isA<ServerRefusal>()));

      expect(reported.names, isNot(contains('invitation_created')));
    });
  });

  test('the coach entitlement is read off the account', () {
    User user(List<String> entitlements) => User(id: 'u', entitlements: entitlements);
    expect(user(['coach']).mayCoach, isTrue);
    expect(user([]).mayCoach, isFalse);
  });
}

class _Failing extends _Server {
  @override
  Future<List<Connection>> getConnections() async => throw StateError('offline');
}

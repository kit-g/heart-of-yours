import 'dart:async';
import 'dart:collection';

import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'analytics.dart';
import 'remote.dart';
import 'snapshots.dart';

/// What the server does with an account's connections and hidden workouts
/// (heart-of-yours#552).
///
/// Defined here, like `ApiTokenService`: it is the app's view of a handful of
/// routes, not a contract the server implements. The app adapts `Api` onto it.
/// A connection's routes take its [Connection.connectionId].
abstract interface class CoachingService {
  /// Every connection, both directions, ended ones included.
  Future<List<Connection>> getConnections();

  /// Replaces what the student of a coach connection shares. Only the student
  /// may.
  /// By name: one this build doesn't know goes back as it came.
  Future<Connection> setConnectionShares(String connectionId, Set<String> shares);

  Future<Connection> setConnectionStatus(String connectionId, ConnectionStatus status);

  /// Gives the client of a coach connection the coach's own name for them, or
  /// with null takes it back. Only the coach of it may.
  Future<Connection> nameConnection(String connectionId, String? name);

  /// Ends it for both people. The server keeps the row, as `severed`.
  Future<void> endConnection(String connectionId);

  Future<List<HiddenWorkout>> getHiddenWorkouts();

  Future<void> hideWorkout(String workoutId, {DateTime? at});

  Future<void> unhideWorkout(String workoutId);

  // ---- invitations (#553) ----

  /// A one-person link for someone the coach calls [name]. The answer carries
  /// its token, readable only now and on a resend.
  Future<Invitation> createInvitation(String name, {String? programId});

  Future<({List<Invitation> items, String? cursor})> getInvitations({String? cursor});

  Future<Invitation> resendInvitation(String invitationId);

  Future<void> cancelInvitation(String invitationId);

  /// Null for a token the server never made.
  Future<InvitationPreview?> previewInvitation(String token);

  Future<AcceptedInvitation> acceptInvitation(String token, Set<ConnectionShare> shares);

  Future<void> declineInvitation(String token);

  Future<void> blockInviter(String token);

  Future<({List<BlockedPerson> items, String? cursor})> getBlocks({String? cursor});

  Future<void> liftBlock(String userId);
}

/// What became of an invitation, by the `status` the server names.
enum InvitationStatus {
  pending,
  accepted,
  declined,
  canceled,
  expired;

  /// A status this build doesn't know reads as [expired]: no longer good,
  /// which is all a coach can do anything with.
  static InvitationStatus of(Invitation invitation) {
    return values.firstWhere((each) => each.name == invitation.status, orElse: () => expired);
  }
}

/// The account entitlement that lets it invite people to be coached. Granted
/// by hand during the beta.
const coachEntitlement = 'coach';

extension CoachEntitlement on User {
  /// Whether this account may invite people to be coached.
  bool get mayCoach => entitlements.contains(coachEntitlement);
}

/// Where the connections stand with the server.
enum CoachingStatus {
  /// Never asked.
  idle,

  loading,

  /// The last read landed.
  loaded,

  /// The last read did not land, and nothing newer has been read since.
  failed,
}

/// The account's coaching connections, both ways, and the workouts it keeps
/// out of every connection's view.
///
/// The server's to decide, like `ApiTokens`: who may read what is never
/// settled here. The last copy is kept on the device all the same (#918),
/// keyed by [userId], so a cold start shows it before the server is asked;
/// it is [restored] until a read lands, and nothing that replaces a whole
/// list on the server is sent from it. Nothing reads until [load] is called,
/// which the app does only with a coaching feature on, so with both off
/// nothing goes over the wire.
///
/// [Connection.role] is this account's own side: a coach sees `coach` on each
/// client, and a student sees `student` on their coach.
class Coaching with ChangeNotifier implements SignOutStateSentry {
  final CoachingService _service;
  final RemoteAccess _remote;
  final void Function(dynamic error, {dynamic stacktrace})? onError;

  /// Every change below is reported once the server took it, never on the
  /// way in: a refused pause is no pause.
  final Analytics? analytics;

  final _connections = <Connection>[];
  final _hidden = <String, DateTime>{};

  /// The last connections read, kept for a cold start (#918).
  final Snapshot _snapshot;

  /// The account the connections are read for: keyed on it, the last copy
  /// shows at once, before the server is asked.
  String? get userId => _userId;
  String? _userId;

  set userId(String? id) {
    _userId = id;
    if (id != null) _restore(id);
  }

  Future<void> _restore(String id) async {
    final rows = await _snapshot.read(id, Connection.fromJson);
    // a read of the server's that landed first, or another session's, wins
    if (rows == null || _userId != id || _connections.isNotEmpty || _status == .loaded) return;
    _connections.addAll(rows);
    _restored = true;
    notifyListeners();
  }

  /// Forgets every last copy [userId]'s coaching lists kept on the device
  /// (#918): the connections, the roster, the library, the push settings.
  /// For an account being deleted.
  Future<void> forgetCopies(String userId) => _snapshot.forgetAll(userId);

  void _keepCopy() {
    if (_userId case final String id) unawaited(_snapshot.keep(id, _connections.map((each) => each.toMap())));
  }

  /// Whether what is shown is the last copy kept on the device (#918), and
  /// not yet the server's word: a page whose read or write goes by a row
  /// reads the server first.
  bool get restored => _restored;
  bool _restored = false;

  /// Whether a copy is due: what is held changed since the server's read,
  /// and is kept once this turn of changes is done.
  bool _keepDue = false;

  @override
  void notifyListeners() {
    super.notifyListeners();
    // the server's word, and every change made to it here since: kept, so a
    // cold start shows what was last true, not the last read
    if (_status != .loaded || _userId == null || _keepDue) return;
    _keepDue = true;
    scheduleMicrotask(() {
      _keepDue = false;
      if (_status == .loaded) _keepCopy();
    });
  }

  final _invitations = <Invitation>[];
  final _blocks = <BlockedPerson>[];
  bool _blocksRead = false;

  CoachingStatus _status = .idle;

  new({
    required this._service,
    RemoteAccess? remote,
    this.onError,
    this.analytics,
    LocalSnapshotService? snapshots,
  }) : _remote = remote ?? RemoteAccess(),
       _snapshot = Snapshot(snapshots, 'connections', onError: onError);

  static Coaching of(BuildContext context) => Provider.of<Coaching>(context, listen: false);

  static Coaching watch(BuildContext context) => Provider.of<Coaching>(context, listen: true);

  CoachingStatus get status => _status;

  /// Every connection the server returned, ended ones included.
  List<Connection> get all => UnmodifiableListView(_connections);

  /// The people this account coaches, live or paused.
  Iterable<Connection> get clients => _current(.coach);

  /// This account's coaches, live or paused: one per domain at most.
  Iterable<Connection> get coaches => _current(.student);

  bool get hasCoach => coaches.isNotEmpty;

  Iterable<Connection> _current(ConnectionRole role) {
    return _connections.where((connection) {
      return connection.role == role && (connection.status == .active || connection.status == .paused);
    });
  }

  /// The ids of the workouts kept out of every connection's view.
  Set<String> get hiddenWorkouts => UnmodifiableSetView(_hidden.keys.toSet());

  bool isHidden(String workoutId) => _hidden.containsKey(workoutId);

  /// The coach's invitations, newest first, however they ended: only after
  /// [loadInvitations].
  List<Invitation> get invitations => UnmodifiableListView(_invitations);

  /// The ones still waiting for an answer.
  Iterable<Invitation> get pendingInvitations {
    return _invitations.where((each) => InvitationStatus.of(each) == .pending);
  }

  /// Who this account has blocked: only after [loadBlocks].
  List<BlockedPerson> get blocks => UnmodifiableListView(_blocks);

  /// Whether [blocks] has been read from the server since sign-in: an empty
  /// list before that says nothing about who is blocked.
  bool get blocksRead => _blocksRead;

  @override
  void onSignOut() {
    _connections.clear();
    _hidden.clear();
    _invitations.clear();
    _blocks.clear();
    _blocksRead = false;
    _names.clear();
    _sharing.clear();
    _shared.clear();
    _lifted.clear();
    _blocked.clear();
    _lifting.clear();
    _status = .idle;
    notifyListeners();
  }

  /// Reads the connections and the hidden workouts. Nothing happens while the
  /// remote leg is closed: coaching needs an account.
  Future<void> load() async {
    if (!_remote.allowed) return;
    _status = .loading;
    final began = ++_clock;
    // the account it is read for: one keyed since is not this read's (#918)
    final reader = _userId;
    notifyListeners();
    try {
      final (connections, hidden) = await (_service.getConnections(), _service.getHiddenWorkouts()).wait;
      if (_userId != reader) return;
      _restored = false;
      _connections
        ..clear()
        ..addAll(connections);
      // a name given while this read was out, which it may not hold
      for (final (:at, :connection) in _names.values) {
        if (at > began) _rename(connection);
      }
      // what a connection shares, changed while it was out
      for (final (:at, :connection) in _shared.values) {
        if (at <= began) continue;
        final index = _connections.indexWhere((each) => each.connectionId == connection.connectionId);
        if (index != -1) _connections[index] = connection;
      }
      // and a block lifted while it was out, which it still reads as standing
      for (final MapEntry(key: userId, value: at) in _lifted.entries) {
        if (at > began) _endBlocked(userId);
      }
      _hidden
        ..clear()
        ..addEntries(hidden.map((each) => MapEntry(each.id, each.at)));
      _status = .loaded;
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      _status = .failed;
    }
    notifyListeners();
  }

  /// Opens one thing more to [coach] than workouts since accepting, or closes
  /// it again. Throws what the service threw; the list here changes only once
  /// the server has agreed.
  ///
  /// The server replaces the whole list, so each change is made to the list
  /// as the server last answered it, and one at a time for a connection: two
  /// taps in a row, each sent with the list as it stood when the card was
  /// drawn, would have the second put back what the first took out. That
  /// matters most for the one share whose off has to hold, the coach's
  /// assistant (#583).
  ///
  /// A share this build doesn't know, one a newer app turned on, goes back
  /// exactly as it came.
  Future<void> setShare(Connection coach, ConnectionShare which, {required bool on}) {
    final id = _idOf(coach);
    late final Future<void> write;
    // a refused change before this one is its own caller's to hear of
    write = (_sharing[id] ?? Future<void>.value())
        .then((_) {}, onError: (_) {})
        .then((_) async {
          // the server replaces the whole list: never sent from the last copy
          // kept on the device (#918), which may be old (#583)
          if (_restored) await load();
          if (_restored) throw StateError('the connections are not read');
          final latest = _connections.where((each) => each.connectionId == id).firstOrNull ?? coach;
          final answered = await _service.setConnectionShares(id, {
            ...latest.shares.where((share) => share != which.name),
            if (on) which.name,
          });
          _shared[id] = (at: ++_clock, connection: answered);
          _replace(answered);
        })
        .whenComplete(() {
          if (!identical(_sharing[id], write)) return;
          _sharing.remove(id);
          notifyListeners();
        });
    _sharing[id] = write;
    notifyListeners();
    return write;
  }

  /// Whether a change to what [connectionId] shares is still on its way: its
  /// switches wait, since each is drawn from the answer.
  bool sharing(String connectionId) => _sharing.containsKey(connectionId);

  final _sharing = <String, Future<void>>{};

  /// What each connection shares as the server last agreed, and when by
  /// [_clock]: a read that began before one would bring the old list back.
  final _shared = <String, ({int at, Connection connection})>{};

  /// Gives the other person of [connectionId] this account's own name for
  /// them (#753), a coach's for a client or a student's for a coach, or with
  /// null takes it back: to the invitation's name, or else what they go by.
  /// Only the one who gave it reads it. Throws what the service threw;
  /// answers the connection as the server now names it, which
  /// [Roster.renamed] takes too for a client.
  ///
  /// A name is this account's for the person, and the server keeps one for
  /// each: every connection with them takes it, whichever side of it this
  /// account is on.
  Future<Connection> name(String connectionId, String? name) async {
    final named = await _service.nameConnection(connectionId, name);
    final given = (at: ++_clock, connection: named);
    _names[named.targetId] = given;
    _rename(given.connection);
    _replace(named);
    return named;
  }

  /// Names given or taken back, by the other person, each with when on
  /// [_clock]: a read that began before one would bring back the name it
  /// replaced.
  final _names = <String, ({int at, Connection connection})>{};

  /// Counts names given and reads, to tell which came first.
  var _clock = 0;

  /// [named]'s name on every connection with the same person.
  void _rename(Connection named) {
    for (final (index, each) in _connections.indexed.toList()) {
      if (each.targetId != named.targetId) continue;
      _connections[index] = Connection(
        targetId: each.targetId,
        role: each.role,
        domain: each.domain,
        status: each.status,
        createdAt: each.createdAt,
        connectionId: each.connectionId,
        acceptedAt: each.acceptedAt,
        shares: each.shares,
        name: named.name,
        avatar: each.avatar,
        namedByYou: named.namedByYou,
        nameSetByYou: named.nameSetByYou,
        fallbackName: named.fallbackName,
      );
    }
  }

  /// Stops [connection]'s coach reading anything logged from now on. Either
  /// side may pause; only the student resumes.
  Future<void> pause(Connection connection) async {
    _replace(await _service.setConnectionStatus(_idOf(connection), .paused));
    analytics?.coachingChanged(role: connection.role, action: .paused);
  }

  Future<void> resume(Connection connection) async {
    _replace(await _service.setConnectionStatus(_idOf(connection), .active));
    analytics?.coachingChanged(role: connection.role, action: .resumed);
  }

  /// Ends [connection] for both people. It stays in [all] as ended, and out of
  /// [clients] and [coaches].
  Future<void> end(Connection connection) async {
    await _service.endConnection(_idOf(connection));
    analytics?.coachingChanged(role: connection.role, action: .ended);
    _replace(_as(connection, .severed));
  }

  /// Blocks the other person of [connection]: it ends, neither may message
  /// the other, and they can't connect again until this person lifts it.
  ///
  /// They join [blocks] at once, as the server's list will name them: a list
  /// already on screen shows them without another read.
  Future<void> block(Connection connection) async {
    final blocked = await _service.setConnectionStatus(_idOf(connection), .blocked);
    final person = BlockedPerson(
      id: connection.targetId,
      name: connection.name,
      avatar: connection.avatar,
      since: DateTime.timestamp(),
    );
    _blocked[person.id] = (at: ++_clock, person: person);
    _lifted.remove(person.id);
    if (_blocks.every((each) => each.id != person.id)) _blocks.insert(0, person);
    _replace(blocked);
    analytics?.coachingChanged(role: connection.role, action: .blocked);
  }

  /// Blocks made and lifted here, by the other person, each with when on
  /// [_clock]: a read that began before one would undo it on the device.
  final _blocked = <String, ({int at, BlockedPerson person})>{};
  final _lifted = <String, int>{};

  /// The lifts on their way to the server, by the other person: a second
  /// asked for meanwhile is the first.
  final _lifting = <String, Future<void>>{};

  /// Keeps [workoutId] out of every connection's view, peers' too.
  Future<void> hide(String workoutId) async {
    final at = DateTime.timestamp();
    await _service.hideWorkout(workoutId, at: at);
    _hidden[workoutId] = at;
    notifyListeners();
  }

  Future<void> unhide(String workoutId) async {
    await _service.unhideWorkout(workoutId);
    _hidden.remove(workoutId);
    notifyListeners();
  }

  // ---- a coach's invitations (#553) ----

  /// Reads the coach's invitations, every page of them: a coach has a handful.
  Future<void> loadInvitations() async {
    if (!_remote.allowed) return;
    final all = <Invitation>[];
    String? cursor;
    do {
      final page = await _service.getInvitations(cursor: cursor);
      all.addAll(page.items);
      cursor = page.cursor;
    } while (cursor != null);
    _invitations
      ..clear()
      ..addAll(all);
    notifyListeners();
  }

  /// A link for someone the coach calls [name], listed at the top. The token
  /// rides back on the answer and is kept nowhere here: sharing it is the
  /// caller's job.
  Future<Invitation> invite(String name, {String? programId}) async {
    final invitation = await _service.createInvitation(name, programId: programId);
    analytics?.invitationCreated(withProgram: programId != null);
    _invitations.insert(0, invitation);
    notifyListeners();
    return invitation;
  }

  /// A fresh link, and a fresh week, for [invitation]. The old link stops
  /// working.
  Future<Invitation> resend(Invitation invitation) async {
    final renewed = await _service.resendInvitation(invitation.id);
    _replaceInvitation(renewed);
    return renewed;
  }

  Future<void> cancel(Invitation invitation) async {
    await _service.cancelInvitation(invitation.id);
    _replaceInvitation(
      Invitation(
        id: invitation.id,
        name: invitation.name,
        status: InvitationStatus.canceled.name,
        role: invitation.role,
        domain: invitation.domain,
        expiresAt: invitation.expiresAt,
        createdAt: invitation.createdAt,
      ),
    );
  }

  void _replaceInvitation(Invitation updated) {
    final index = _invitations.indexWhere((each) => each.id == updated.id);
    switch (index) {
      case -1:
        _invitations.insert(0, updated);
      default:
        _invitations[index] = updated;
    }
    notifyListeners();
  }

  // ---- answering one (#553) ----

  /// What a link says: whether it is good and, while it is, who sent it. Null
  /// for a link the server never made.
  Future<InvitationPreview?> preview(String token) => _service.previewInvitation(token);

  /// Accepts a link, sharing [shares] beyond the workouts logged from now on.
  /// The coach joins [coaches] at once.
  Future<AcceptedInvitation> accept(String token, Set<ConnectionShare> shares) async {
    final accepted = await _service.acceptInvitation(token, shares);
    analytics?.invitationAnswered(accepted: true);
    _replace(accepted.connection);
    return accepted;
  }

  Future<void> decline(String token) async {
    await _service.declineInvitation(token);
    analytics?.invitationAnswered(accepted: false);
  }

  /// Blocks whoever sent the link, though nobody is connected yet. A no, as
  /// far as the invitation goes: there is no connection to block.
  Future<void> blockInviter(String token) async {
    await _service.blockInviter(token);
    analytics?.invitationAnswered(accepted: false);
  }

  // ---- blocks (#553) ----

  Future<void> loadBlocks() async {
    if (!_remote.allowed) return;
    final began = ++_clock;
    final all = <BlockedPerson>[];
    String? cursor;
    do {
      final page = await _service.getBlocks(cursor: cursor);
      all.addAll(page.items);
      cursor = page.cursor;
    } while (cursor != null);
    _blocks
      ..clear()
      ..addAll(all)
      // lifted while this read was out, which it may still list
      ..removeWhere((each) => (_lifted[each.id] ?? 0) > began);
    // and blocked while it was out, which it may not list yet
    for (final (:at, :person) in _blocked.values) {
      if (at > began && _blocks.every((each) => each.id != person.id)) _blocks.insert(0, person);
    }
    _blocksRead = true;
    notifyListeners();
  }

  /// Lifts a block. It restores nothing: what it ended stays ended.
  Future<void> lift(BlockedPerson person) => _lift(person.id);

  /// Lifts the block this account put on the other person of [connection],
  /// from where it was made (#818). The connection stays ended, as [lift]
  /// leaves it: the two can connect again, and nothing comes back by itself.
  Future<void> unblock(Connection connection) => _lift(connection.targetId);

  Future<void> _lift(String userId) {
    return _lifting[userId] ??= _liftNow(userId).whenComplete(() {
      _lifting.remove(userId);
    });
  }

  /// Whether a lift of the block on [userId] is on its way: asking again
  /// meanwhile would only say it twice.
  bool lifting(String userId) => _lifting.containsKey(userId);

  Future<void> _liftNow(String userId) async {
    await _service.liftBlock(userId);
    _lifted[userId] = ++_clock;
    _blocked.remove(userId);
    _blocks.removeWhere((each) => each.id == userId);
    _endBlocked(userId);
    notifyListeners();
  }

  /// What a block ended reads as ended, not as blocked still, wherever a
  /// connection with [userId] shows.
  void _endBlocked(String userId) {
    for (final (index, each) in _connections.indexed.toList()) {
      if (each.targetId == userId && each.status == .blocked) _connections[index] = _as(each, .severed);
    }
  }

  /// [connection] at another [status], everything else as it was.
  static Connection _as(Connection connection, ConnectionStatus status) {
    return Connection(
      targetId: connection.targetId,
      role: connection.role,
      domain: connection.domain,
      status: status,
      createdAt: connection.createdAt,
      connectionId: connection.connectionId,
      acceptedAt: connection.acceptedAt,
      shares: connection.shares,
      name: connection.name,
      avatar: connection.avatar,
      namedByYou: connection.namedByYou,
      nameSetByYou: connection.nameSetByYou,
      fallbackName: connection.fallbackName,
    );
  }

  /// What every connection route takes. A connection without one is an old
  /// pending peer request, never a coaching one, and can't be addressed.
  static String _idOf(Connection connection) {
    return switch (connection.connectionId) {
      final String id => id,
      null => throw StateError('a connection without a connectionId cannot be addressed'),
    };
  }

  void _replace(Connection updated) {
    final index = _connections.indexWhere((each) => each.connectionId == updated.connectionId);
    switch (index) {
      case -1:
        _connections.add(updated);
      default:
        _connections[index] = updated;
    }
    notifyListeners();
  }
}

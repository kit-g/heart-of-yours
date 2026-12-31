import 'dart:async';

import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

/// Whether the app may talk to heart-api at all — the one question every
/// remote leg asks before it dials out.
///
/// Held as a single object shared by reference rather than a flag on each
/// state class, so the rule is decided in one place and consulted everywhere
/// with the same answer. Four things decide it:
///
/// - [account] — [Auth]'s answer: there is an account behind the session.
///   While the session is anonymous the answer is no: without an account
///   nothing leaves the phone, and an anonymous token reaching the server is a
///   bug. Every state class then behaves as if it were permanently offline —
///   local writes land, remote ones are skipped, and what is skipped is left
///   unsynced for whenever an account arrives.
/// - [replaying] — `Upsync`'s answer: that account has just arrived, and the
///   store the session built up is still being replayed into it. Until the
///   replay completes the incidental remote legs stay closed too, or the
///   launch-time sweeps (`syncPendingWorkouts`, `pushPending`, the pulls) would
///   post the same rows out of order and pull the server's view over a mirror
///   that has not reached it yet. The replay itself talks to the server
///   directly, and opens the leg when it is done.
/// - [hasToken] — the client's answer: the account's token is on it. [Auth]
///   learns of an account before the app has its token — Firebase restores
///   the user from the device, the token is a round trip behind — and the
///   opening page dials out in between. Those requests left with no token
///   (heart-of-yours#336); asked, rather than set, so it can never disagree
///   with the headers themselves.
/// - [outdated] — the client's other answer: the server has refused this
///   build (426) and the app is showing the upgrade gate. Nothing it sends
///   from then on can be answered, and every request that tries is another
///   426 — another report, another redraw of the gate (#683). Asked, like
///   [hasToken], of the flag the client's hook sets, so there is one.
///
/// Allowed by default, so a class built without an [Auth] behind it (tests,
/// tools) keeps its remote leg.
class RemoteAccess {
  /// An account stands behind the session.
  bool account;

  /// The session's store is being replayed into that account.
  bool replaying;

  /// The client carries the account's token.
  final bool Function() hasToken;

  /// The server no longer serves this build.
  final bool Function() outdated;

  /// What a failed remote call says (#681), asked of the client that made it,
  /// as [hasToken] and [outdated] are: only it knows whether a failure it
  /// threw came with an answer, and of what status. Without a client, a
  /// failure is read by its type alone ([byType]).
  final RemoteFailure Function(Object error) _failures;

  /// What a failed write the device owes says of its row (#917), asked of
  /// the client that made it, as [failureOf] is: only it sees the response.
  /// Without a client, read by type alone ([owedAnswerByType]).
  final OwedAnswer Function(Object error) _owedAnswers;

  /// How many launches each skipped row has gone unsent on (#917).
  final OwedTryService _tries;

  /// Whether a failed write's answer was a 2xx that names no row (#917):
  /// asked of the client, which alone sees the body. Without one, none is.
  final bool Function(Object error) _unplaced;

  new({
    bool allowed = true,
    bool Function()? hasToken,
    bool Function()? outdated,
    RemoteFailure Function(Object error)? failures,
    OwedAnswer Function(Object error)? owedAnswers,
    OwedTryService? tries,
    bool Function(Object error)? unplaced,
  }) : account = allowed,
       replaying = false,
       hasToken = hasToken ?? _always,
       outdated = outdated ?? _never,
       _failures = failures ?? byType,
       _owedAnswers = owedAnswers ?? owedAnswerByType,
       _tries = tries ?? _LaunchTries(),
       _unplaced = unplaced ?? _never1;

  bool get allowed => account && !replaying && hasToken() && !outdated();

  /// Whether [error] is a 2xx to a write whose body names no row (#917): an
  /// empty one, `{}`, a proxy's page. The server may or may not have taken
  /// it; the row stays owed, and a run of many goes on past it.
  bool isUnplaced(Object error) => _unplaced(error);

  /// What [error], thrown by a remote call, says about asking again.
  RemoteFailure failureOf(Object error) => _failures(error);

  /// What [error], the answer to a write the device owes (#917), says of it:
  /// the one reading every owed create and edit takes: an exercise's, a pin,
  /// a workout's. See [OwedAnswer].
  ///
  /// Anything said to a build the server no longer serves is
  /// [OwedAnswer.offline]: nothing it sends can be answered.
  OwedAnswer owedAnswerOf(Object error) {
    if (outdated()) return .offline;
    return _owedAnswers(error);
  }

  /// [owedAnswerOf], with a [OwedAnswer.skip] counted against the row:
  /// [rowId] of [kind], owed to [userId]'s account. Skipped on
  /// three launches, it is read as [OwedAnswer.refused] from then on,
  /// for its owner to let go of and report, once.
  Future<OwedAnswer> owedAnswerFor(
    Object error, {
    required String kind,
    required String rowId,
    required String userId,
  }) async {
    final answer = owedAnswerOf(error);
    if (answer != .skip) return answer;
    final key = (kind, rowId, userId);
    final int tries;
    try {
      tries = await (_triedThisLaunch[key] ??= _tries.countTry(kind, rowId, userId));
    } catch (_) {
      // the store could not count it: skipped, uncounted, and counted again
      // on the next pass rather than never
      _triedThisLaunch.remove(key);
      return .skip;
    }
    return tries >= _skipLaunches ? .refused : .skip;
  }

  /// Whether [error] is a 2xx this build couldn't read (#917): the server
  /// took the write, and has the row as sent.
  bool landedUnread(Object error) => error is FormatException && owedAnswerOf(error) == .later;

  /// The rows of [kind] counted for [userId] (#917): for a kind that marks a
  /// state (a workout refused), the rows in it. Empty when the store can't
  /// say.
  Future<Set<String>> counted(String kind, String userId) async {
    try {
      return await _tries.counted(kind, userId);
    } catch (_) {
      return const {};
    }
  }

  /// [rowId] of [kind] has had its answer, landed or refused: its skips are
  /// forgotten.
  ///
  /// Never throws: a count the store keeps is the next launch's to forget,
  /// and no caller's answer should turn on it.
  Future<void> answered({required String kind, required String rowId, required String userId}) async {
    // a count still on its way would land after the forgetting, and count a
    // row that has had its answer: it goes first
    final counting = _triedThisLaunch.remove((kind, rowId, userId));
    try {
      if (counting != null) await counting;
    } catch (_) {
      // the count failed: nothing to forget of it
    }
    try {
      await _tries.forgetTries(kind, rowId, userId);
    } catch (_) {
      // kept: at worst the row's next skip starts from an older count
    }
  }

  /// Counts [rowId] of [kind] once, kept across launches: answers whether
  /// this is the first time, for what is to be said only once (a refusal
  /// reported). Never throws; a count the store cannot keep is a first.
  Future<bool> firstTime({required String kind, required String rowId, required String userId}) async {
    try {
      return await _tries.countTry(kind, rowId, userId) == 1;
    } catch (_) {
      return true;
    }
  }

  /// The kind a workout the server refused is kept under (#917): the
  /// server's word, whatever the build, unlike a count of this build's own
  /// skips ([lastingKinds]).
  static const workoutRefusedKind = 'workout refused';

  /// The kinds whose rows outlast an update ([OwedTryService]): the
  /// server's refusals. Every other count is the build's that kept it.
  static const lastingKinds = {workoutRefusedKind};

  /// The launches a row is skipped on before it is read as refused.
  static const _skipLaunches = 3;

  /// Each row counted this launch, once: a launch is one try however many
  /// passes go by it.
  final _triedThisLaunch = <(String, String, String), Future<int>>{};

  /// [error] read by what this package can see of it: a [ServerRefusal] by
  /// its status and code ([owedAnswerOfStatus]), a deadline or no answer as
  /// [OwedAnswer.offline], a body this build could not build or read as
  /// [OwedAnswer.skip].
  static OwedAnswer owedAnswerByType(Object error) {
    return switch (error) {
      ServerRefusal(:final status, :final code) => owedAnswerOfStatus(
        status,
        code: code,
        transient: status == 408 || status == 425 || status == 429 || status >= 500,
      ),
      UpgradeRequired() || AccountDeleted() => .offline,
      // this build's own failure, building the body or reading the answer:
      // every Error is a bug, and the same next time
      FormatException() || Error() => .skip,
      _ => .offline,
    };
  }

  /// An answer of [status], with [code] if its body named one, read for an
  /// owed write's row. [transient] is the client's own reading of the status
  /// (its retry policy's), so the two never disagree.
  ///
  /// The gateway's own answers ([_gatewayCodes], or a 4xx with no code: a
  /// path outside the API) say nothing of the row: later, never counted, so
  /// an outage of it refuses nothing, and the pass goes on, so one row it
  /// always answers holds none behind it.
  static OwedAnswer owedAnswerOfStatus(int status, {String? code, required bool transient}) {
    return switch ((status, code)) {
      _ when transient => .later,
      // a 2xx this build could not read: the server has it, and the next
      // read says how. Never refused for it
      (>= 200 && < 300, _) => .later,
      // the session's answer, or the build's: nothing more will be answered
      (401 || 426, _) => .offline,
      // the gateway's own answer, nothing of the row: never counted, as an
      // outage of it must not refuse every row, and the pass goes on, as one
      // row it always answers must not hold the rest
      (_, final String code) when _gatewayCodes.contains(code) => .later,
      (>= 400 && < 500, String()) => .refused,
      (400 || 409 || 413 || 422, null) => .refused,
      (>= 400 && < 500, null) => .later,
      _ => .later,
    };
  }

  /// What heart-api answers with before any handler of the row is reached:
  /// the gateway's refusals of its own, and the router's, a path with no
  /// route and a verb the path doesn't serve (`buildApp`, `core/response.dart`
  /// there: `route_not_found`, `method_not_allowed`). A deploy that drops a
  /// route says nothing of any row: every write of it waits, refused by none.
  static const _gatewayCodes = {'route_not_found', 'method_not_allowed', 'gateway_rejected'};

  /// Whether [error] says the thing asked about is not there: a 404, named
  /// or not. For a delete, done; for a read, none.
  bool isGone(Object error) => failureOf(error) == .gone;

  /// [error] read by what this package can see of it: a [ServerRefusal] by
  /// its status, a parse failure as an answer this build cannot read, a
  /// deadline as passing, and anything else as no answer at all.
  static RemoteFailure byType(Object error) {
    return switch (error) {
      ServerRefusal(status: 404) => .gone,
      ServerRefusal(status: 429) => .transient,
      ServerRefusal() || UpgradeRequired() || AccountDeleted() => .answered,
      TimeoutException() => .transient,
      FormatException() || TypeError() || ArgumentError() => .answered,
      _ => .unanswered,
    };
  }

  static RemoteAccess of(BuildContext context) {
    return Provider.of<RemoteAccess>(context, listen: false);
  }
}

/// What a failed remote call says about asking again (#681): the one reading
/// of a failure, so a retry, a queue and a "check your connection" never
/// disagree about the same answer.
enum RemoteFailure {
  /// No answer at all: offline, a dropped connection. Asked again on the next
  /// run, never in a loop.
  unanswered,

  /// An answer that may be different next time: a server error, a throttle,
  /// a gateway that gave up, a deadline. Asked again later.
  transient,

  /// The thing asked about is not there: a 404, named or not. Gone, as far
  /// as a delete or a read about it goes.
  gone,

  /// Any other answer, which asking again gets again: a refusal, a 4xx with
  /// no code (a gateway's 401, 413), an answer this build cannot read.
  answered,
}

bool _always() => true;

bool _never() => false;

bool _never1(Object _) => false;

/// A send held back because what it names, an exercise or a folder made
/// offline, is not on the server yet (#917). Read as no answer: the row
/// stays owed, and goes with a later send.
class NamedNotYetSent implements Exception {
  const new();

  @override
  String toString() => 'NamedNotYetSent';
}

/// What the answer to an owed write says of it (#917): see
/// [RemoteAccess.owedAnswerOf]. Success is the write taken, and needs no name.
enum OwedAnswer {
  /// Nothing reaches the server: no answer, a timeout, a dropped socket, a
  /// sign-in a reauth could not mend (401), a session it would not take, a
  /// build it no longer serves (426). The row stays owed, uncounted, and the
  /// pass stops: the rest would fare the same.
  offline,

  /// An answer that may differ next time, or none of the row: the server
  /// failing or throttling (5xx, 408, 425, 429), or the gateway's own answer
  /// (`route_not_found`, `gateway_rejected`, a 4xx with no code but those
  /// [refused] names). The row stays owed, uncounted, and the pass goes on
  /// to the next: one row the server or the gateway keeps answering must not
  /// hold every other, and an outage refuses nothing.
  ///
  /// A 2xx this build couldn't read reads so too: the server has the write,
  /// and the row's owner lands it as sent ([RemoteAccess.landedUnread]),
  /// reported once, rather than send it again.
  later,

  /// This build's own failure, the same next time: a body it couldn't build,
  /// or an answer it couldn't parse. It stays owed, the pass goes on, and it
  /// is counted, once a launch: on the third it is refused.
  skip,

  /// The server answered of the row and rejects it: a 4xx naming the row's
  /// code, or a 400, 409, 413 or 422 with none. Asking again gets the same.
  refused,
}

/// How many launches a skipped owed row went unsent on (#917), kept across
/// launches by the device.
abstract interface class OwedTryService {
  /// Counts one more launch for [rowId] of [kind], and answers the count.
  Future<int> countTry(String kind, String rowId, String userId);

  /// Forgets the count.
  Future<void> forgetTries(String kind, String rowId, String userId);

  /// The rows of [kind] with a count.
  Future<Set<String>> counted(String kind, String userId);
}

/// One turn at a time for each row (#917): every read-modify-write of a row
/// (a user's write, a delete, a pass applying the server's answer) runs in
/// its turn, after every turn of that row before it. A turn reads the row
/// afresh; nothing it read is carried into the next. See
/// docs/owed-writes.md.
class RowTurns {
  final _lines = <String, Future<void>>{};

  /// Runs [body] in the turn of every row of [rowIds] at once, after every
  /// turn of each before: for what reads and writes many rows in one go (a
  /// page of history), stored in one write.
  Future<T> runAll<T>(Iterable<String> rowIds, FutureOr<T> Function() body) {
    final ids = rowIds.toSet();
    final before = [for (final id in ids) ?_lines[id]];
    final turn = () async {
      await Future.wait(before);
      return body();
    }();
    final done = turn.then<void>((_) {}, onError: (Object _) {});
    for (final id in ids) {
      _lines[id] = done;
    }
    done.whenComplete(() {
      for (final id in ids) {
        if (identical(_lines[id], done)) _lines.remove(id);
      }
    });
    return turn;
  }

  /// Runs [body] in [rowId]'s turn, once every turn of it before is done.
  ///
  /// Its place in the line is taken before [body] starts: a turn of the same
  /// row asked for from inside it, synchronously, goes after it, never
  /// beside it.
  Future<T> run<T>(String rowId, FutureOr<T> Function() body) {
    final before = _lines[rowId];
    final ended = Completer<void>();
    final done = ended.future;
    _lines[rowId] = done;
    done.whenComplete(() {
      if (identical(_lines[rowId], done)) _lines.remove(rowId);
    });
    final turn = () async {
      if (before != null) await before;
      return body();
    }();
    // what the turn throws is its caller's; the line goes on regardless
    turn.then<void>((_) {}, onError: (Object _) {}).whenComplete(ended.complete);
    return turn;
  }
}

/// Counts held for this launch only: what a build without a store keeps.
class _LaunchTries implements OwedTryService {
  final _counts = <(String, String, String), int>{};

  @override
  Future<int> countTry(String kind, String rowId, String userId) async {
    return _counts[(kind, rowId, userId)] = (_counts[(kind, rowId, userId)] ?? 0) + 1;
  }

  @override
  Future<void> forgetTries(String kind, String rowId, String userId) async => _counts.remove((kind, rowId, userId));

  @override
  Future<Set<String>> counted(String kind, String userId) async => {
    for (final (k, row, user) in _counts.keys)
      if (k == kind && user == userId) row,
  };
}

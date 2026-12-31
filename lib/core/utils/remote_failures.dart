import 'package:heart_api/heart_api.dart'
    show
        AnonymousSessionRejected,
        ExerciseMoveRefused,
        ExerciseNameTaken,
        ImportRejected,
        NetworkException,
        UnreadableAnswer,
        originOf;
import 'package:heart_db/heart_db.dart' show LocalDatabase;
import 'package:heart_models/heart_models.dart' show AccountDeleted, UpgradeRequired;
import 'package:heart_state/heart_state.dart' show OwedAnswer, OwedTryService, RemoteAccess, RemoteFailure;

/// What a failure [Api] threw says about asking again (#681), the one reading
/// [RemoteAccess] hands every notifier: by the response it came from, when
/// there was one. `heart_state` sees no HTTP types, so this is where a 5xx is
/// told from a 413 and both from no answer at all.
RemoteFailure remoteFailure(Object error) {
  // the client's own names for a refusal, thrown in its place with nothing
  // to trace it back by (#616): answers, and never ones to wait out
  if (error is ExerciseNameTaken || error is ExerciseMoveRefused || error is ImportRejected) return .answered;
  return switch (originOf(error)) {
    NetworkException(statusCode: 404) => .gone,
    NetworkException(:final isTransient) when isTransient => .transient,
    // a refusal, a gateway's 4xx with no code, a 401 a reauth could not
    // mend, a forced upgrade, a 2xx this build could not read
    NetworkException() => .answered,
    // nothing answered, or not a request at all: read by its type
    null => RemoteAccess.byType(error),
  };
}

/// What [error], thrown by [Api], says of the row of a write the device owes
/// (#917): [RemoteAccess.owedAnswerOf]'s reading, from the response itself.
/// What passes is the client's own reading ([NetworkException.isTransient]),
/// as it is for [remoteFailure], so the two never disagree.
OwedAnswer remoteOwedAnswer(Object error) {
  return switch (error) {
    // the session's answer, or the build's, not the row's
    AnonymousSessionRejected() || UpgradeRequired() || AccountDeleted() => .offline,
    // the client's own names for a refusal of the row
    ExerciseNameTaken() || ExerciseMoveRefused() || ImportRejected() => .refused,
    // a 2xx whose body this build couldn't read: the server has it
    UnreadableAnswer() => .later,
    _ => switch (originOf(error)) {
      NetworkException(:final statusCode, :final body, :final isTransient) => RemoteAccess.owedAnswerOfStatus(
        statusCode,
        code: switch (body) {
          {'code': final String code} => code,
          _ => null,
        },
        transient: isTransient,
      ),
      null => RemoteAccess.owedAnswerByType(error),
    },
  };
}

/// The launches each skipped owed row went unsent on (#917), kept in the
/// device's store so the count outlives the launch.
class OwedTries implements OwedTryService {
  final LocalDatabase _db;

  /// The running build: counts of another are its bug's, and start again.
  final String Function() _build;

  const new(this._db, {required this._build});

  /// The build [kind] is counted under: none for a server's refusal, which
  /// outlasts an update ([RemoteAccess.lastingKinds]).
  String _buildOf(String kind) => switch (RemoteAccess.lastingKinds.contains(kind)) {
    true => '',
    false => _build(),
  };

  @override
  Future<int> countTry(String kind, String rowId, String userId) {
    return _db.countOwedTry(kind, rowId, userId, build: _buildOf(kind));
  }

  @override
  Future<void> forgetTries(String kind, String rowId, String userId) => _db.forgetOwedTries(kind, rowId, userId);

  @override
  Future<Set<String>> counted(String kind, String userId) => _db.getOwedTryRows(kind, userId, build: _buildOf(kind));
}

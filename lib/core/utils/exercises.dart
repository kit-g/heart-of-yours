import 'package:heart/core/env/sentry.dart';
import 'package:heart/core/utils/headers.dart';
import 'package:heart_api/heart_api.dart';
import 'package:heart_db/heart_db.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

/// Presents [Cdn] as the [ExerciseLibraryService] the [Exercises] notifier
/// wants.
///
/// Pure delegation, for the same reason `RemoteTemplateFiling` exists:
/// `heart_state` depends on interfaces, and this one cannot live in
/// `heart_models` — the library's manifest and freshness stamp are a client
/// concern the server has no model for. The record types on both sides are
/// the same shape, so nothing is translated.
class CdnExerciseLibrary implements ExerciseLibraryService {
  final Cdn _cdn;

  const new(this._cdn);

  @override
  Future<(CatalogLibrary?, CatalogStamp)> getLibrary({CatalogStamp? cached}) {
    return _cdn.getExerciseLibrary(cached: cached);
  }
}

/// Presents [Api] as the [RemoteExercisePreferenceService] the [Exercises]
/// notifier wants — the exercise CRUD travels as `RemoteExerciseService`,
/// which [Api] implements itself, and this carries the one read that
/// server-shared interface cannot grow.
class RemoteExercisePreferences implements RemoteExercisePreferenceService {
  final Api _api;

  const new(this._api);

  @override
  Future<Iterable<ExercisePreference>> getExercisePreferences() {
    return _api.getExercisePreferences();
  }
}

/// [Api.renameExercise] as the notifier asks for it (#616).
class RemoteExerciseRenames implements RemoteExerciseRenameService {
  final Api _api;

  const new(this._api);

  @override
  Future<Exercise> renameExercise(Exercise exercise) => _api.renameExercise(exercise);

  @override
  bool isNameTaken(Object error) => error is ExerciseNameTaken;
}

/// [Api.replayExercise] as the notifier asks for it (#917): the create, and
/// whether the server made it or already had it.
class RemoteExerciseReplays implements RemoteExerciseReplayService {
  final Api _api;

  const new(this._api);

  @override
  Future<({Exercise row, bool created})> replayExercise(Exercise exercise) => _api.replayExercise(exercise);
}

/// The account's own exercises read whole, and the mirror's letting go of
/// those it no longer has (#948), as the notifier asks for them.
class OwnExerciseLists implements OwnExerciseListService {
  final LocalDatabase _db;
  final Api _api;

  const new(this._db, this._api);

  @override
  Future<({Iterable<Exercise> exercises, Set<String>? listed})> read() async {
    final (:exercises, :listed) = await _api.getOwnExerciseList();
    return (exercises: exercises, listed: listed);
  }

  @override
  Future<void> letGo(Iterable<String> exerciseIds, String userId) => _db.letGoOfOwnExercises(exerciseIds, userId);

  @override
  Future<Set<String>> landed(String userId) => _db.getLandedExercises(userId);

  @override
  Future<void> sawLanded(Iterable<String> exerciseIds, String userId) => _db.setExercisesLanded(exerciseIds, userId);
}

/// The mirror's mark on an own exercise whose edit the account has not had
/// (#616), as the notifier asks for it.
class PendingExerciseEdits implements PendingExerciseEditService {
  final LocalDatabase _db;

  const new(this._db);

  @override
  Future<Map<String, PendingExerciseEdit>> read(String userId) async {
    return {
      for (final MapEntry(key: id, value: owed) in (await _db.getPendingExerciseEdits(userId)).entries)
        id: switch (owed) {
          .edited => .named,
          .renamed => .renamed,
          .created => .created,
          .refused => .refused,
        },
    };
  }

  @override
  Future<void> mark(String exerciseId, String userId, PendingExerciseEdit? edit) {
    final owed = switch (edit) {
      null => null,
      .named => OwedExercise.edited,
      .renamed => OwedExercise.renamed,
      .created => OwedExercise.created,
      .refused => OwedExercise.refused,
    };
    return _db.setExerciseEditPending(exerciseId, userId, owed);
  }

  @override
  Future<void> made(Exercise exercise, String userId, {bool unnumbered = false}) => switch (unnumbered) {
    true => _db.storeRemadeExercise(exercise, userId),
    false => _db.storeMadeExercise(exercise, userId),
  };

  @override
  Future<Map<String, String>> numbered(String userId) => _db.getNumberedExercises(userId);

  @override
  Future<void> numberedFrom(String exerciseId, String userId, String? base) {
    return _db.setExerciseNumberedFrom(exerciseId, userId, base);
  }

  @override
  Future<void> numberedAs(Exercise exercise, String userId, String base) {
    return _db.storeNumberedExercise(exercise, userId, base);
  }
}

/// Local pins and their account copy share the same adapter during replay.
class ExerciseNotes implements ExerciseNoteService {
  final LocalDatabase _db;
  final Api _api;

  const new(this._db, this._api);

  @override
  Future<Map<String, String>> read(String userId) => _db.getExerciseNotes(userId);

  @override
  Future<void> store(String exerciseId, String userId, String? note, {bool pending = false, bool owed = false}) =>
      _db.setExerciseNote(exerciseId, userId, note, pending: pending, owed: owed);

  @override
  Future<Map<String, String?>> owed(String userId) => _db.getOwedExerciseNotes(userId);

  @override
  Future<void> settle(String exerciseId, String userId) => _db.settleExerciseNote(exerciseId, userId);

  @override
  Future<void> sync(String exerciseId, String? note) => _api.setExerciseNote(exerciseId, note);
}

/// The units owed to the account since their exercise's create landed
/// without them (#917), kept in the mirror across launches.
class OwedUnits implements OwedUnitService {
  final LocalDatabase _db;

  const new(this._db);

  @override
  Future<Set<String>> owed(String userId) => _db.getOwedExerciseUnits(userId);

  @override
  Future<void> owe(String exerciseId, String userId, {required bool owed}) {
    return _db.setExerciseUnitOwed(exerciseId, userId, owed: owed);
  }
}

/// The account's move and the mirror's copy of it (#338), like [ExerciseNotes]:
/// the server answers, and the device re-keys its rows the way the answer says.
class ExerciseMoves implements ExerciseMoveService {
  final LocalDatabase _db;
  final Api _api;

  const new(this._db, this._api);

  @override
  Future<ExerciseMoveReport> move(String sourceId, String targetId, {bool dryRun = false}) {
    return _api.moveExerciseHistory(sourceId, targetId: targetId, dryRun: dryRun);
  }

  @override
  Future<void> mirror(ExerciseMoveReport report, {required String userId}) {
    return _db.moveExerciseHistory(
      sourceId: report.sourceId,
      targetId: report.targetId,
      userId: userId,
      deleteSource: report.sourceDeleted,
    );
  }
}

/// Presents [LocalDatabase] as the [LocalCatalogService] the [Exercises]
/// notifier wants — the catalog rows travel as `ExerciseService`, which the
/// database implements itself, and this carries the stamp that interface
/// cannot.
class LocalCatalog implements LocalCatalogService {
  final LocalDatabase _db;

  const new(this._db);

  @override
  Future<CatalogStamp?> getCatalogStamp() => _db.getCatalogStamp();

  @override
  Future<void> storeCatalog(Iterable<Exercise> exercises, {required CatalogStamp stamp, SearchGlossary? glossary}) {
    return _db.storeExercises(
      exercises,
      locale: stamp.locale,
      version: stamp.version,
      etag: stamp.etag,
      glossary: glossary?.toMap(),
    );
  }

  @override
  Future<SearchGlossary?> getSearchGlossary() async {
    return switch (await _db.getSearchGlossary()) {
      Map<String, dynamic> json => SearchGlossary.fromJson(json),
      null => null,
    };
  }
}

/// Exercises in the account's own History or templates that the device's
/// catalog has no copy of, so they show the server's name, which for a
/// library exercise is English (#612). Counts and the language only: nothing
/// about which exercises, or whose.
class const UnnamedExercises(final int unnamed, final int of, final String locale) implements Exception {
  @override
  String toString() => 'UnnamedExercises: $unnamed of $of exercises left with the server\'s name ($locale)';
}

bool _unnamedReported = false;

/// Reports [UnnamedExercises] once per run: every page of History would
/// otherwise report the same gap again. Once is enough to say the catalog
/// and the server disagree on this device; how often is Sentry's count of
/// devices, not of pages.
void reportUnnamedExercises(int unnamed, int of) {
  if (_unnamedReported) return;
  _unnamedReported = true;
  reportToSentry(UnnamedExercises(unnamed, of, languageTag()), stacktrace: StackTrace.current);
}

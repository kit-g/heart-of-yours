import 'dart:async';
import 'dart:convert';

import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'analytics.dart';
import 'remote.dart';
import 'sync_worker.dart';

/// How the CDN identifies the catalog copy the local cache holds: the
/// publishing run's `version` from the manifest, the locale file the device
/// tag resolved to (`es_ES` — not the tag itself, since two regional tags
/// that resolve to one file share one copy), and that file's ETag, for the
/// conditional re-fetch when only the version moved.
typedef CatalogStamp = ({String version, String locale, String? etag});

/// The cached library's stamp names a locale its rows are not written in, so
/// the cache was downloaded afresh (#612). Carries the stamped locale file and
/// the device's language tag, and nothing about the user or the rows.
class const CatalogLanguageMismatch(final String stamped, final String? device) implements Exception {
  @override
  String toString() => 'CatalogLanguageMismatch: library stamped $stamped holds no $stamped names (device $device)';
}

/// A download of the library that gave no answer within
/// [Exercises.libraryWait] (#723). Its own type, not a `TimeoutException`:
/// a request that fails outright offline is not worth a report, but one that
/// hangs is what leaves a user with no library and nothing said.
class LibraryStalled implements Exception {
  final Duration waited;

  const new(this.waited);

  @override
  String toString() => 'LibraryStalled: no answer in ${waited.inSeconds} s';
}

/// One locale file of the library: its exercises, and the words lifters search
/// them by — abbreviations and muscle names — in that locale (#135).
typedef CatalogLibrary = ({Iterable<Exercise> exercises, SearchGlossary glossary});

/// The exercise library as the CDN publishes it: static, unauthenticated,
/// one file per locale behind a manifest. Both modes read it — an anonymous
/// session never talks to heart-api, and a signed-in one no longer reads the
/// library through it; the API keeps only the user's own exercises.
///
/// Defined here rather than in `heart_models` because the manifest and the
/// stamp are a client-side freshness concern the server has no model for; the
/// app adapts `Cdn` onto it, the way `RemoteTemplateFilingService` is adapted.
abstract interface class ExerciseLibraryService {
  /// The library, or `null` when the copy [cached] describes is still
  /// current — and either way the stamp the cache should carry from now on.
  Future<(CatalogLibrary?, CatalogStamp)> getLibrary({CatalogStamp? cached});
}

/// The per-exercise preferences the account holds — a unit override, a rest
/// timer — on the library's exercises as much as on its own.
///
/// Read on its own because since the catalog moved to the CDN, nothing else
/// the app fetches carries a preference set on a *library* exercise. Defined
/// here rather than added to `RemoteExerciseService`: that interface is the
/// contract heart-api implements, and widening it breaks the server (the API
/// takes the same view — see its `ApiExercisePreferenceService`). The app
/// adapts `Api` onto this, the way `RemoteTemplateFilingService` is adapted.
abstract interface class RemoteExercisePreferenceService {
  Future<Iterable<ExercisePreference>> getExercisePreferences();
}

/// The stamp beside the cached catalog rows. Written in the same transaction
/// as the rows it describes, so neither can outlive the other — a stamp with
/// no rows behind it would have the manifest answer "unchanged" to an empty
/// catalog. `ExerciseService` cannot carry it: that interface is the server's.
abstract interface class LocalCatalogService {
  /// Null until a library has been stored.
  Future<CatalogStamp?> getCatalogStamp();

  /// Upserts the library rows and records [stamp]. An empty [exercises] only
  /// moves the stamp — a publish that left this locale's file byte-identical.
  /// [glossary] is stored beside the stamp; without one, the stored one stays.
  Future<void> storeCatalog(Iterable<Exercise> exercises, {required CatalogStamp stamp, SearchGlossary? glossary});

  /// The glossary stored with the catalog; null before one has been.
  Future<SearchGlossary?> getSearchGlossary();
}

/// Local pinned defaults and the account write. The pending flag invalidates an old
/// replay confirmation when an anonymous user changes a previously saved pin.
/// [owed] is an account's pin the server has yet to have (#917).
abstract interface class ExerciseNoteService {
  Future<Map<String, String>> read(String userId);

  Future<void> store(String exerciseId, String userId, String? note, {bool pending = false, bool owed = false});

  Future<void> sync(String exerciseId, String? note);

  /// The pins still owed, by exercise: the note, or null for one taken off.
  Future<Map<String, String?>> owed(String userId);

  /// The server has [exerciseId]'s pin.
  Future<void> settle(String exerciseId, String userId);
}

/// The units the server has yet to have (#917): one set on an exercise made
/// offline goes with its create, and is owed, across launches, until it
/// lands. The mirror's half.
abstract interface class OwedUnitService {
  /// The exercises whose unit is owed.
  Future<Set<String>> owed(String userId);

  /// Marks [exerciseId]'s unit owed, or settled.
  Future<void> owe(String exerciseId, String userId, {required bool owed});
}

/// Moving an exercise's history onto another (#338): the account's move, and
/// the mirror's copy of it. One interface for both halves, like
/// [ExerciseNoteService], because the second only ever follows the first.
/// Renaming an own exercise on the account (#616). Apart from the edit
/// because the server checks a name against the account's other exercises
/// whenever one is sent: an edit that only archives, or changes the target,
/// must not carry it, or an account holding names that differ only in case
/// could no longer archive either. `RemoteExerciseService` is the server's
/// contract and cannot take the distinction; the app adapts `Api` onto this.
abstract interface class RemoteExerciseRenameService {
  /// The edit, with [Exercise.name] as the new name. Throws when another of
  /// the account's own exercises already has it.
  Future<Exercise> renameExercise(Exercise exercise);

  /// Whether [error], thrown by [renameExercise], is that refusal: the name
  /// is taken, and nothing was changed.
  bool isNameTaken(Object error);
}

/// What an own exercise's unsent edit means for its name, the one field
/// another device may have changed in the meantime and an edit must not put
/// back by accident.
enum PendingExerciseEdit {
  /// The name is as the server last gave it: the server's stands.
  named,

  /// The edit, or one before it still pending, renamed the exercise.
  renamed,

  /// The exercise itself (#917): made with the server out of reach, it has
  /// never had it. An edit made since goes with it, as the create sends the
  /// whole exercise.
  created,

  /// The exercise itself, which the server refused as it is (#917): a
  /// category or a target it doesn't take. It stays the device's, and so
  /// does what names it, owed and never sent to be refused for it: the
  /// user's data. The user is told once ([Exercises.onCreateRefused]); an
  /// edit asks again, and what names it goes once it lands.
  refused,
}

/// Which of the user's own exercises hold an edit the account has not had
/// (#616): one made with the server out of reach. The device keeps the mark
/// with the row, so it lasts through a relaunch.
abstract interface class PendingExerciseEditService {
  Future<Map<ExerciseId, PendingExerciseEdit>> read(String userId);

  /// Marks [exerciseId] as holding [edit], or as sent for null.
  Future<void> mark(ExerciseId exerciseId, String userId, PendingExerciseEdit? edit);

  /// Keeps [exercise], made here, with its mark as made, in one write
  /// (#917): killed between the two, the device would hold one it never
  /// sends. [unnumbered], the name the user gave it now: the name it was
  /// numbered from is forgotten in the same write, so a fixed create killed
  /// midway is never left refused, or numbered from a name it no longer has.
  Future<void> made(Exercise exercise, String userId, {bool unnumbered = false});

  /// The name each exercise was numbered from by this device (#917).
  Future<Map<ExerciseId, String>> numbered(String userId);

  /// [exerciseId] numbered from [base], or no longer, for null.
  Future<void> numberedFrom(ExerciseId exerciseId, String userId, String? base);

  /// Keeps [exercise], numbered by this device, with the name it was
  /// numbered from, in one write (#917).
  Future<void> numberedAs(Exercise exercise, String userId, String base);
}

/// An own exercise's create as the server answers it (#917): with whether it
/// made it, or already had it, the answer to an earlier send lost. Apart from
/// `RemoteExerciseService`, the server's contract, which answers the row
/// alone; the app adapts `Api` onto this.
abstract interface class RemoteExerciseReplayService {
  Future<({Exercise row, bool created})> replayExercise(Exercise exercise);
}

/// The account's list of its own exercises, read so it can say what the
/// account no longer has, and the mirror's letting go of those (#948). One
/// interface for both halves, like [ExerciseMoveService]: the second only
/// ever follows the first. `RemoteExerciseService` answers the exercises this
/// build can read and nothing of those it skipped, so a list read through it
/// drops nothing; the app adapts `Api` and the mirror onto this.
abstract interface class OwnExerciseListService {
  /// The account's own exercises this build can read, and [listed], the id
  /// of every one the list names, read or not: null when the answer can't
  /// say it is the whole list.
  Future<({Iterable<Exercise> exercises, Set<ExerciseId>? listed})> read();

  /// [exerciseIds] are no longer [userId]'s own in the mirror, their marks,
  /// units and pins gone with them. What names them (a workout, a template)
  /// keeps them until its own read brings what the account re-homed it to.
  Future<void> letGo(Iterable<ExerciseId> exerciseIds, String userId);

  /// [userId]'s own exercises the device has seen the account have: on its
  /// list, or in a create's answer. Only those are ever let go of: an own
  /// row with no mark is no proof the server ever had it (one a replay
  /// into the account skipped).
  Future<Set<ExerciseId>> landed(String userId);

  /// [exerciseIds], seen on the account.
  Future<void> sawLanded(Iterable<ExerciseId> exerciseIds, String userId);
}

abstract interface class ExerciseMoveService {
  /// The account's move, or with [dryRun] what it would do, written nowhere.
  Future<ExerciseMoveReport> move(String sourceId, String targetId, {bool dryRun = false});

  /// Re-keys the device's rows the way [report] says the server did.
  Future<void> mirror(ExerciseMoveReport report, {required String userId});
}

/// Renaming an own exercise (#616). The id is the exercise's identity, so a
/// new name is display copy only, and every screen that resolves the id picks
/// it up.
extension RenamedExercise on Exercise {
  /// This exercise under [name]. Through the model's own map rather than
  /// `copyWith`, which has no name: the name was the identity when it was
  /// written. The round trip is the one every stored row already makes.
  Exercise renamed(String name) => Exercise.fromJson({...toMap(), 'name': name});

  /// This exercise with [text] as its instructions (#621), or none for null.
  /// The same round trip as [renamed]: `copyWith` reads a null as "keep", so
  /// it can set instructions but never clear them.
  Exercise withInstructions(String? text) => Exercise.fromJson({...toMap(), 'instructions': text});
}

class Exercises with ChangeNotifier, Iterable<Exercise> implements SignOutStateSentry {
  final _selectedExercises = <Exercise>{};
  final ExerciseService _service;
  final RemoteExerciseService _remoteService;
  final ExerciseLibraryService _libraryService;
  final LocalCatalogService _catalogService;
  final RemoteExercisePreferenceService _preferenceService;
  final RemoteAccess _remote;
  final void Function(dynamic error, {dynamic stacktrace})? onError;

  /// Hands a mirrored rest timer to `Timers`, which owns them — the read that
  /// brings the unit overrides back carries the timers in the same row, and a
  /// copy of them here would be a second answer to the same question.
  final Future<void> Function(ExerciseId exercise, int seconds)? onRestTimer;
  final _filters = <ExerciseFilter>{};
  final _exercises = <ExerciseId, Exercise>{};

  /// The served locale's search vocabulary, which [search] matches through.
  SearchGlossary _glossary = .empty();

  /// Per-exercise unit overrides for the current user, keyed by exercise id.
  /// In-memory source of truth for [unitFor]; backed per-user by
  /// `exercise_details` locally and `exercise_preferences` remotely.
  final _units = <ExerciseId, MeasurementUnit>{};

  final ExerciseNoteService? _noteService;
  final OwedUnitService? _unitService;
  final ExerciseMoveService? _moveService;
  final RemoteExerciseRenameService? _renameService;
  final PendingExerciseEditService? _pendingService;
  final RemoteExerciseReplayService? _replayService;
  final OwnExerciseListService? _listService;
  final _notes = <String, String>{};

  /// The pins the server has yet to be told of (#917): see [setNote].
  final _owedNotes = <String>{};

  /// What each owed pin is, as the device last wrote it (#917): sent as it
  /// is, read from the mirror's owed rows themselves, so a pin goes as it was
  /// written even when the device's pins could not be read.
  final _owedNoteValues = <String, String?>{};

  /// How many times each pin was written, so the answer for an earlier one
  /// settles nothing written after it.
  final _noteWrites = <String, int>{};

  /// Own exercises whose edit is on this device only: see [editExercise].
  final _pending = <ExerciseId, PendingExerciseEdit>{};

  /// The exercises edited while a [_syncOwn] runs, one set a run: what it
  /// read of them is older than what the device holds by now.
  final _editedInSync = <Set<ExerciseId>>[];

  /// Told which own exercises a sync left under another name than the device
  /// had: a rename made on another device, or one of this device's that the
  /// server refused (#616), or counting its weight another way (#624).
  /// Whoever holds a copy of them reads it again. Set by the app, once the
  /// holders exist.
  void Function(Set<ExerciseId> renamed)? onOwnRenamed;

  /// Told that the server refused [exercise], made offline (#917). Once for
  /// each refusal; the exercise stays the device's, marked, until the user
  /// changes it. Set by the app; one said before it is set is told then.
  /// Answers whether it was said: one the app could not show waits too.
  bool Function(Exercise exercise)? get onCreateRefused => _onCreateRefused;
  set onCreateRefused(bool Function(Exercise exercise)? tell) {
    _onCreateRefused = tell;
    if (tell != null) _tellUntold();
  }

  bool Function(Exercise exercise)? _onCreateRefused;

  /// Told that [exercise], made offline, was renamed from [from]: the account
  /// already had an exercise by that name (#917). Once. Set by the app; one
  /// said before it is set is told then.
  bool Function(Exercise exercise, {required String from})? get onCreateRenamed => _onCreateRenamed;
  set onCreateRenamed(bool Function(Exercise exercise, {required String from})? tell) {
    _onCreateRenamed = tell;
    if (tell != null) _tellUntold();
  }

  bool Function(Exercise exercise, {required String from})? _onCreateRenamed;

  /// What was to be said before anyone was there to say it (#917): a pass at
  /// launch can land before the app's presenter is up, or with no screen to
  /// show it on. Each with whether it is still so.
  final _untold = <({bool Function() tell, bool Function() stands})>[];

  /// Says [tell] now, or once the app is there to hear it: [tell] answers
  /// whether it was said. Untold, it waits while [stands] says it is still
  /// so, and while [exerciseId] is held: one deleted has nothing to say.
  void _say(ExerciseId exerciseId, bool Function() tell, {bool Function()? stands}) {
    if (_told(tell)) return;
    _untold.add((tell: tell, stands: () => _exercises.containsKey(exerciseId) && (stands?.call() ?? true)));
  }

  /// Says what waited: when a teller is set, after each pass, and on a
  /// resume. What still can't be said waits on; what no longer stands goes.
  void _tellUntold() {
    if (_disposed) return;
    final waiting = [..._untold];
    _untold.clear();
    _untold.addAll(waiting.where((each) => each.stands() && !_told(each.tell)));
  }

  /// [tell] asked, its listener's own failure reported: one that throws costs
  /// none of the others, and waits as one that couldn't be said.
  bool _told(bool Function() tell) {
    try {
      return _outside(tell);
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      return false;
    }
  }

  /// The name [name] takes as the [number]th of its name, for one the account
  /// already has: copy, so the app's. Set by the app.
  String Function(String name, int number)? numbered;

  /// Told that exercises made offline reached the server (#917): what was
  /// held back for naming them can go now. Set by the app.
  VoidCallback? onCreatesLanded;

  /// Whether a create landed since [onCreatesLanded] was last told.
  bool _landedUntold = false;

  /// [onCreatesLanded], once for however many land before the worker has
  /// nothing it can run: what waited reads its exercises once, not once a
  /// create.
  void _createsLanded() {
    if (_landedUntold) return;
    _landedUntold = true;
    unawaited(_tellLanded());
  }

  Future<void> _tellLanded() async {
    await _worker.settled;
    _landedUntold = false;
    if (!_disposed) _outside(() => onCreatesLanded?.call());
  }

  /// Each row's turn still going, the last of them (docs/owed-writes.md,
  /// rules 1 and 2): a local write's, a user's or a job's, never a call of
  /// the server.
  final _rowTurns = <ExerciseId, Future<void>>{};

  /// The rows the zone's turn holds: a turn asked for inside it is its own.
  static final _heldRows = Object();

  /// [body] in [rows]' turn: after every turn of theirs still going, and
  /// before any asked for after, so a row is checked, changed in memory and
  /// written to the mirror with no other write of it between. Local I/O
  /// only: a turn never waits on the network. One asked for inside a turn
  /// of the same rows is that turn's.
  Future<T> _inRow<T>(Iterable<ExerciseId> rows, Future<T> Function() body) {
    final held = switch (Zone.current[_heldRows]) {
      final Set<ExerciseId> held => held,
      _ => const <ExerciseId>{},
    };
    final wanted = rows.toSet().difference(held);
    if (wanted.isEmpty) return body();
    final before = [for (final id in wanted) ?_rowTurns[id]];
    // registered as the rows' last before anything is awaited
    final done = _afterTurns(
      before,
      () => runZoned(
        body,
        zoneValues: {
          _heldRows: {...held, ...wanted},
        },
      ),
    );
    final tail = _quietly(done);
    for (final id in wanted) {
      _rowTurns[id] = tail;
    }
    unawaited(_letGoOfTurns(wanted, tail));
    return done;
  }

  static Future<T> _afterTurns<T>(List<Future<void>> before, Future<T> Function() body) async {
    await Future.wait(before);
    return body();
  }

  static Future<void> _quietly(Future<Object?> turn) async {
    try {
      await turn;
    } catch (_) {
      // the turn's caller's to hear
    }
  }

  Future<void> _letGoOfTurns(Set<ExerciseId> rows, Future<void> tail) async {
    await tail;
    for (final id in rows) {
      if (identical(_rowTurns[id], tail)) _rowTurns.remove(id);
    }
  }

  /// This area's one worker (docs/owed-writes.md): every server call of the
  /// own exercises, their pins and units goes through it, one at a time.
  late final SyncWorker _worker = (_injectedWorker ?? SyncWorker())
    ..onError ??= (error, {stacktrace}) => onError?.call(error, stacktrace: stacktrace);

  /// The worker given ([SyncWorker]'s backoff and deadline a test's own).
  final SyncWorker? _injectedWorker;

  /// What a job of [_worker] runs in: a call made from inside one is that
  /// job's own step, run then and there, never queued behind it. The value
  /// is the job's run: one started from a job that has ended since (a timer,
  /// a listener's later call) is queued as any other.
  static final _jobZone = Object();

  /// The zone a job was started from, where what it tells the app runs
  /// ([_outside]).
  static final _outerZone = Object();

  /// The run of the job out, or null.
  Object? _runOut;

  /// Whether the call is a step of the job out.
  bool get _inJob => switch (Zone.current[_jobZone]) {
    final Object run => identical(run, _runOut),
    null => false,
  };

  /// [body] as the job out: its calls are its steps ([_inJob]).
  Future<R> _asJob<R>(Future<R> Function() body) {
    final run = Object();
    _runOut = run;
    return runZoned(body, zoneValues: {_jobZone: run, _outerZone: Zone.current}).whenComplete(() {
      if (identical(_runOut, run)) _runOut = null;
    });
  }

  /// [read], the mirror's rows as a launch read them, put in memory. A row
  /// not held goes in at once; one held as it reads keeps the object held
  /// (a re-read is no edit, for every identity check against it); one held
  /// otherwise is replaced in its turn, and only if nothing changed it since
  /// the read was asked for.
  Future<void> _adoptRead(Map<ExerciseId, Exercise> read) async {
    final before = {for (final id in read.keys) id: _exercises[id]};
    final changed = <ExerciseId>[];
    for (final MapEntry(key: id, value: each) in read.entries) {
      switch (before[id]) {
        case null:
          _exercises[id] = each;
        case final Exercise held when _sameRow(held, each):
          break;
        case _:
          changed.add(id);
      }
    }
    if (changed.isEmpty) return;
    await _inRow(changed, () async {
      for (final id in changed) {
        if (identical(_exercises[id], before[id])) _exercises[id] = read[id]!;
      }
    });
  }

  /// Whether [a] and [b] hold the same row, field for field.
  static bool _sameRow(Exercise a, Exercise b) => jsonEncode(a.toMap()) == jsonEncode(b.toMap());

  /// [tell], a call to the app (a listener, a notice, a callback), outside
  /// the job it is made from: what it starts is queued as anything the app
  /// asks, never taken for a step of that job.
  T _outside<T>(T Function() tell) => switch (Zone.current[_outerZone]) {
    final Zone outer => outer.run(tell),
    _ => tell(),
  };

  /// [body] as a job of the worker under [key], or as a step of the job it
  /// is called from. Answers what [body] answered, or null when the worker
  /// let it go, or joined it to the one out; what it throws is thrown here.
  /// [fresh]: asked for by a write made now, which goes after any job of
  /// [key] already out. Its caller waits on it: out past the worker's
  /// deadline it throws [_StillGoing], whose landing is the body's answer
  /// as it settles, never sent a second time ([onDeadline]; a plain read
  /// gives up instead).
  Future<T?> _serial<T>(
    String key,
    Future<T?> Function() body, {
    bool fresh = false,
    bool read = false,
    OnDeadline onDeadline = .carriesOn,
  }) async {
    if (_inJob) return body();
    // asked for by the user now: a sign the server may be back
    if (fresh) _worker.wake();
    T? result;
    (Object, StackTrace)? failed;
    var ran = false;
    // a body joined to the one out, or replaced by a later one's while
    // queued, never runs: its caller hears the run that did
    final asked = _serialRuns;
    _serialWaiting[key] = (_serialWaiting[key] ?? 0) + 1;
    try {
      await _worker.enqueue(
        key,
        (session) => _asJob(() async {
          ran = true;
          final landing = _landings[key] = Completer<Object?>()..future.ignore();
          try {
            result = await body();
            _serialAnswers[key] = (run: ++_serialRuns, result: result, failed: null);
            landing.complete(result);
          } catch (error, stacktrace) {
            failed = (error, stacktrace);
            _serialAnswers[key] = (run: ++_serialRuns, result: null, failed: failed);
            landing.completeError(error, stacktrace);
          } finally {
            if (identical(_landings[key], landing)) _landings.remove(key);
          }
          return JobOutcome.done;
        }),
        fresh: fresh,
        read: read,
        onDeadline: onDeadline,
      );
    } on JobStillGoing {
      // the body out still: its answer, as it lands, is the caller's
      final landing = _landings[key]?.future ?? Future<Object?>.value();
      throw _StillGoing<T>(landing.then((answer) => answer is T ? answer : null));
    } finally {
      // the last caller waiting on the key lets its answer go
      if ((_serialWaiting[key] = (_serialWaiting[key] ?? 1) - 1) <= 0) {
        _serialWaiting.remove(key);
      }
    }
    if (!ran) {
      if (_serialAnswers[key] case (:final run, result: final shared, failed: final sharedFailure) when run > asked) {
        if (shared is T?) result = shared;
        failed = sharedFailure;
      }
    }
    if (!_serialWaiting.containsKey(key)) _serialAnswers.remove(key);
    if (failed case (final Object error, final StackTrace stacktrace)) Error.throwWithStackTrace(error, stacktrace);
    return result;
  }

  /// How many [_serial] bodies have answered: a caller whose own never ran
  /// hears only a run that answered after it asked.
  int _serialRuns = 0;

  /// The last run's answer under each [_serial] key, for the callers whose
  /// body it stood for: kept only while one of them waits.
  final _serialAnswers = <String, ({int run, Object? result, (Object, StackTrace)? failed})>{};

  /// How many callers wait on each [_serial] key.
  final _serialWaiting = <String, int>{};

  /// Each [_serial] body out, by key, as it will settle.
  final _landings = <String, Completer<Object?>>{};

  /// [body], a send whose answer moves the queue (offline stops it, later
  /// backs its row off: docs/owed-writes.md), as a job of the worker under
  /// [key]; a step of the job asking, run there, from inside one. [fresh]:
  /// asked for by a write made now.
  /// [row]: the exercise it sends, whose jobs go in order (a create, its
  /// edits, its unit), the key's own when none.
  Future<void> _job(String key, Future<JobOutcome> Function() body, {bool fresh = false, String? row}) async {
    if (_inJob) {
      await body();
      return;
    }
    if (fresh) _worker.wake();
    await _worker.enqueue(
      key,
      (session) => _asJob(() async {
        try {
          return await body();
        } catch (error, stacktrace) {
          onError?.call(error, stacktrace: stacktrace);
          return JobOutcome.done;
        }
      }),
      row: row ?? key,
      fresh: fresh,
    );
  }

  /// [body] queued as a job of its own, from wherever: never a step of the
  /// job asking, and never waited on there. A pass that answers a
  /// [JobOutcome] moves the queue by it (offline stops the worker); one that
  /// throws is reported, and done.
  void _queue(String key, Future<Object?> Function() body) {
    unawaited(
      _worker.enqueue(
        key,
        (session) => _asJob(() async {
          try {
            return switch (await body()) {
              final JobOutcome outcome => outcome,
              _ => JobOutcome.done,
            };
          } catch (error, stacktrace) {
            onError?.call(error, stacktrace: stacktrace);
            return JobOutcome.done;
          }
        }),
      ),
    );
  }

  bool isInitialized = false;
  String? userId;

  /// How long a download of the library is waited for before [init] goes on
  /// without it (#723): a network that never answers must not hold the user's
  /// own exercises, or the start-up behind them, for good. The download is
  /// not cut off: on a slow link it lands later, and is taken then.
  final Duration libraryWait;

  /// Whether [init] ran and ended without the library: the user's own
  /// exercises are all there is until a download brings it.
  bool get libraryUnavailable => _libraryUnavailable;
  bool _libraryUnavailable = false;

  /// Whether [retryLibrary] is under way.
  bool get retryingLibrary => _retry != null;
  Future<bool>? _retry;

  /// [catchUpOwn] under way, and when it last ran.
  Future<void>? _catchingUp;
  DateTime? _caughtUpAt;

  /// The download of the library under way, which outlives the wait for it:
  /// a retry joins it rather than starting over.
  Future<bool>? _download;

  /// The one start-up waiting for the catalog ([whenInitialized]).
  VoidCallback? _waiting;

  /// The `Accept-Language` tag the catalog was last requested under. Localized
  /// copy is only as fresh as this tag — it is the cache key [onLocaleChanged]
  /// compares against.
  String? _catalogLocale;

  bool _showingMine = false;

  /// Whether the filters in force are ones the user asked to be shown — the
  /// library opened "showing only" something, from a chip or a count
  /// elsewhere ([showOnly]) — rather than ones set in the picker. A grouped
  /// picker hides and sets aside its own filters (#711), but never these.
  bool get filtersAskedFor => _filtersAskedFor;
  bool _filtersAskedFor = false;

  bool get showingMine => _showingMine;

  set showingMine(bool value) {
    _showingMine = value;
    notifyListeners();
  }

  new({
    this.onError,
    this.onRestTimer,
    this._noteService,
    this._moveService,
    this._renameService,
    this._pendingService,
    this._replayService,
    this._unitService,
    this._listService,
    required this._remoteService,
    required this._service,
    required this._libraryService,
    required this._catalogService,
    required this._preferenceService,
    this.analytics,
    RemoteAccess? remote,
    this.libraryWait = const Duration(seconds: 30),
    SyncWorker? worker,
    DateTime Function()? clock,
  }) : _remote = remote ?? RemoteAccess(),
       _injectedWorker = worker,
       _clock = clock ?? DateTime.now;

  /// Whether people outgrow the catalog. Absent in tests.
  final Analytics? analytics;

  @override
  void onSignOut() {
    userId = null;
    isInitialized = false;
    _libraryUnavailable = false;
    _retry = null;
    _catchingUp = null;
    _refreshing = null;
    _caughtUpAt = null;
    _download = null;
    _catalogLocale = null;
    _exercises.clear();
    _glossary = .empty();
    _selectedExercises.clear();
    _units.clear();
    _notes.clear();
    _owedNotes.clear();
    _owedNoteValues.clear();
    // the session's jobs let go, the answer out applied to nothing
    _worker.drain();
    _editsTried.clear();
    _pending.clear();
    _untold.clear();
    _numberedFrom.clear();
    _numberToTell.clear();
    _numbersUnread = false;
    _unitsRefused.clear();
    _reportedOnce.clear();
    _unitsOwed.clear();
    _markRead = null;
    // what the last session couldn't read is no word on the next one's
    _marksUnread = false;
    _unitsUnread = false;
    _localUnread = false;
    _owedNotesUnread = false;
    _owedUnitsUnread = false;
    _launching = false;
    // and its write counters: a count of the last session's would read as a
    // write of this one's, and stand over what this one reads
    _unitWrites.clear();
    _serialAnswers.clear();
    _createsParked.clear();
    _serialWaiting.clear();
    _landings.clear();
    _markWrites.clear();
    _lettings.clear();
    _seen.clear();
    _seenUnread = false;
    _listReadAt = null;
    _noteWrites.clear();
    _landedUntold = false;
    _resent = const {};
    notifyListeners();
  }

  @override
  Iterator<Exercise> get iterator => _exercises.values.where((ex) => !ex.isArchived).iterator;

  Iterable<Exercise> get archived => _exercises.values.where((ex) => ex.isArchived);

  Iterable<ExerciseFilter> get filters => _filters;

  Iterable<ExerciseFilter> get categories => _filters.whereType<Category>();

  Iterable<ExerciseFilter> get targets => _filters.whereType<Target>();

  Iterable<MovementFilter> get movementFilters => _filters.whereType<MovementFilter>();

  /// Every movement pattern the library actually uses, most common first and
  /// alphabetical within a count.
  ///
  /// Derived rather than hardcoded: content owns the vocabulary and can add a
  /// pattern without an app release, so a fixed list would go stale silently.
  /// Ordering by frequency keeps the patterns a lifter is likely to want — the
  /// presses and squats — off the bottom of the sheet.
  Iterable<String> get patterns {
    final counts = <String, int>{};
    for (final exercise in _exercises.values.where((each) => !each.isArchived)) {
      for (final pattern in exercise.movement.groups) {
        counts.update(pattern, (n) => n + 1, ifAbsent: () => 1);
      }
    }

    return counts.keys.toList()..sort(
      (a, b) {
        final byCount = counts[b]!.compareTo(counts[a]!);
        return switch (byCount) {
          0 => a.compareTo(b),
          _ => byCount,
        };
      },
    );
  }

  bool get hasOwn {
    return isInitialized && _exercises.values.any((ex) => ex.isMine && !ex.isArchived);
  }

  Exercise operator [](int index) => _exercises.values.toList()[index];

  static Exercises of(BuildContext context) {
    return Provider.of<Exercises>(context, listen: false);
  }

  static Exercises watch(BuildContext context) {
    return Provider.of<Exercises>(context, listen: true);
  }

  /// Loads the exercise catalog, reporting whether it ended up populated.
  ///
  /// The answer matters to the caller: templates and workouts both persist rows
  /// with a foreign key onto `exercises.id`, so they cannot be initialized
  /// against an empty catalog. Swallowing the error here and resolving normally
  /// let them run anyway — a locked database at startup surfaced as a
  /// `FOREIGN KEY constraint failed` half a second later, in the chained init.
  ///
  /// A local cache counts: the remote sync failing is survivable, the catalog
  /// being empty is not.
  ///
  /// The library comes from the CDN in both modes — the one network call an
  /// anonymous session makes. Only the user's own exercises need the account,
  /// and they follow once the library is in.
  ///
  /// Each step fails on its own and the next still runs: a local read that
  /// fails must not keep the CDN from replacing what it could not read, and a
  /// library that fails to download must not keep the user's own exercises
  /// from syncing. Populated means the library is in, or its sync went
  /// through — the user's own exercises alone are not a catalog the chained
  /// init can write against.
  ///
  /// The library is waited for no longer than [libraryWait] (#723). Without
  /// it, the user's own exercises are still read and shown, and
  /// [libraryUnavailable] says so until [retryLibrary] brings it.
  Future<bool> init({String? locale}) async {
    _worker.wake();
    _catalogLocale = locale;
    // A session that ends mid-init (#671) has had its state cleared for the
    // next one: what this run read is the last one's, and it must neither go
    // back in nor mark the next one's catalog as initialized, which would skip
    // that one's startup. False then, which also stops the chained init.
    final owner = userId;
    bool left() => _disposed || userId != owner;
    _localUnread = true;
    await _step(() async {
      final (_, local) = await _service.getExercises(userId: owner);
      if (!left()) _localUnread = false;
      if (local.isNotEmpty && !left()) {
        await _adoptRead(local.byId);
        if (left()) return;
        final glossary = await _catalogService.getSearchGlossary() ?? .empty();
        if (left()) return;
        _glossary = glossary;
        notifyListeners();
      }
    });
    if (owner case String id when !left()) {
      // units a step of their own: unread, an owed one would go as none, and
      // take the account's off ([_unitsUnread])
      if (!left()) _unitsUnread = true;
      await _step(() => _readUnits(id));
      await _step(() async {
        final notes = await _noteService?.read(id) ?? {};
        if (left()) return;
        _notes.addAll(notes);
      });
      // a step of its own: marks that cannot be read cost no units or notes.
      // Unread, the device can't tell which of its own exercises the server
      // has yet to have: nothing of them goes up until they are ([_readMarks])
      // each set only for the session it reads: one that ended since is
      // another's, which this launch must not mark unread
      if (!left()) {
        _marksUnread = true;
        _launching = true;
      }
      await _step(() => _readMarks(id));
      // and what the account was seen to have (#948): unread, nothing is let
      // go of, as nothing can be told from one it never had
      if (_listService case final service? when !left()) {
        _seenUnread = true;
        await _step(() async {
          final seen = await service.landed(id);
          if (left()) return;
          _seen.addAll(seen);
          _seenUnread = false;
        });
      }
      if (!left()) _launching = false;
      // and the numbers its own: one unread costs no marks, but holds the
      // creates, which would number a name already numbered ([_numbersRead])
      if (!left()) _numbersUnread = true;
      await _step(() async {
        final numbered = await _pendingService?.numbered(id) ?? const <ExerciseId, String>{};
        if (left()) return;
        _numberedFrom.addAll(numbered);
        _numbersUnread = false;
        // a number that landed and was never said (the app closed first):
        // said now, the marks read
        if (!_marksUnread) {
          for (final MapEntry(key: exerciseId, value: _) in numbered.entries) {
            if (_pending[exerciseId] == null) {
              if (_exercises[exerciseId] case final exercise?) await _tellNumbered(exerciseId, id, exercise);
            }
          }
        }
      });
      // and the owed pins one of their own: marks unread cost no pins (#917).
      // Unread, the device can't tell its own from the account's this launch,
      // and keeps every pin it holds
      if (!left()) {
        _owedNotesUnread = true;
        _owedUnitsUnread = true;
      }
      await _step(() async {
        final notes = await _noteService?.owed(id) ?? const <String, String?>{};
        if (!left()) _owedNotesUnread = false;
        if (left()) return;
        _owedNotes.addAll(notes.keys);
        _owedNoteValues.addAll(notes);
        // a pin owed is the device's: shown as written, the device's pins read
        // or not
        for (final MapEntry(:key, :value) in notes.entries) {
          switch (value) {
            case final String note:
              _notes[key] = note;
            case null:
              _notes.remove(key);
          }
        }
      });
      await _step(() async {
        final units = await _unitService?.owed(id) ?? const <String>{};
        if (left()) return;
        _owedUnitsUnread = false;
        _unitsOwed.addAll(units);
      });
    }
    if (left()) return false;
    // A library the device already holds is a catalog to start on (#915): the
    // chained start-up goes now, and the download and the account's own leg
    // refresh it behind, as they would a late library. Only a first launch,
    // with nothing held, waits for them.
    if (_exercises.values.any((each) => !each.isMine)) {
      _settle(true);
      // one at a time: a second init meanwhile (a token that came late) joins
      // it, and its own leg reads with whatever access there is by then
      if (_refreshing == null) {
        final refreshing = _refresh(owner, left);
        _refreshing = refreshing;
        refreshing.whenComplete(() {
          if (identical(_refreshing, refreshing)) _refreshing = null;
        });
      }
      return true;
    }
    final synced = await _awaitLibrary(owner);
    if (left()) return false;
    await _ownLeg(owner);

    // the app may be gone by the time the catalog is read — a tree torn down
    // mid-init has no one to tell
    if (left()) return false;
    _settle(synced);
    return isInitialized;
  }

  /// The refresh of a catalog [init] started on from the device, while it is
  /// out: the library's download, then the account's own leg. For tests.
  @visibleForTesting
  Future<void>? get refreshing => _refreshing;
  Future<void>? _refreshing;

  /// The server's copy over the one held: the library, waited for no longer
  /// than [libraryWait] like any other, then the account's own exercises and
  /// preferences over it.
  Future<void> _refresh(String? owner, bool Function() left) async {
    await _awaitLibrary(owner);
    if (left()) return;
    await _ownLeg(owner);
    if (left()) return;
    notifyListeners();
  }

  /// The account's own exercises and its preferences, after the library: the
  /// preferences land on library rows, so they are read again whenever the
  /// library comes in late.
  Future<void> _ownLeg(String? owner) async {
    if (!_remote.allowed) return;
    // both reads queued at once, ahead of the creates the list's read
    // queues: a launch never waits on what it owes (#917)
    final list = _serial('list', _syncOwn, read: true, onDeadline: .gives);
    // its own read, run whether or not the list above landed: a failed
    // list must not cost the preferences of every library exercise
    final prefs = switch (owner) {
      final String id => _serial('prefs', () => _syncPreferences(id), read: true, onDeadline: .gives),
      null => null,
    };
    await _step(() async => _renamed(await list ?? const {}));
    if (owner case String id when !_disposed && userId == id) await _step(() async => prefs);
  }

  /// Whether the catalog is one the chained start-up can write against, and
  /// whether the library is missing from it.
  void _settle(bool synced) {
    isInitialized = synced || _exercises.values.any((each) => !each.isMine);
    _libraryUnavailable = !isInitialized;
    notifyListeners();
  }

  /// The library's download for [owner]'s session, joined if one is under way.
  /// Answers whether it went through; what it throws is reported.
  Future<bool> _downloadLibrary(String? owner) {
    if (_download case final Future<bool> running) return running;
    final download = _step(() => _syncLibrary(owner));
    _download = download;
    download.whenComplete(() {
      if (identical(_download, download)) _download = null;
    });
    return download;
  }

  /// The library's download, waited for no longer than [libraryWait]: past
  /// that, reported as [LibraryStalled] and answered false, while the
  /// download goes on and is taken when it lands ([_lateLibrary]).
  Future<bool> _awaitLibrary(String? owner) {
    final download = _downloadLibrary(owner);
    return download.timeout(
      libraryWait,
      onTimeout: () {
        onError?.call(LibraryStalled(libraryWait), stacktrace: StackTrace.current);
        _lateLibrary(download, owner);
        return false;
      },
    );
  }

  /// A download that outlived the wait for it, taken when it lands: the
  /// account's own leg read again over it, and the catalog settled, which
  /// lets what waits for it go ahead. Nothing if the session ended, or the
  /// catalog came in meanwhile.
  void _lateLibrary(Future<bool> download, String? owner) {
    unawaited(
      download.then((synced) async {
        bool left() => _disposed || userId != owner;
        if (!synced || left() || isInitialized) return;
        await _ownLeg(owner);
        if (left() || isInitialized) return;
        _settle(true);
      }),
    );
  }

  /// Runs [then] once the catalog of the session [owner] began is one the
  /// chained start-up can write against: at once if it is, else when a
  /// download brings the library that [init] went on without (#723). Never
  /// once that session has ended.
  ///
  /// One waits at a time: a second asked for the same session while the
  /// first does is dropped, since the first is the start-up that reads
  /// everything a later one would (an account taking over an anonymous
  /// session's id asks again).
  void whenInitialized(String? owner, VoidCallback then) {
    if (_disposed || userId != owner) return;
    if (isInitialized) return then();
    if (_waiting != null) return;
    void check() {
      if (_disposed || userId != owner || isInitialized) {
        removeListener(check);
        if (identical(_waiting, check)) _waiting = null;
      }
      if (!_disposed && userId == owner && isInitialized) then();
    }

    _waiting = check;
    addListener(check);
  }

  /// Downloads the library again, after [init] went on without it (#723):
  /// joins the download under way, if there is one, for [libraryWait] more.
  /// Past that it lets go of that download, which is still taken if it
  /// lands, so the next retry starts afresh: a connection that hangs never
  /// answers. Answers whether the catalog is in now; a second call while one
  /// runs waits for that one. Nothing to do once the catalog is in.
  Future<bool> retryLibrary() {
    if (isInitialized) return Future.value(true);
    if (_retry case final Future<bool> running) return running;
    final owner = userId;
    bool left() => _disposed || userId != owner;
    final retry = () async {
      final download = _downloadLibrary(owner);
      final synced = await download.timeout(
        libraryWait,
        onTimeout: () {
          if (identical(_download, download)) _download = null;
          _lateLibrary(download, owner);
          return false;
        },
      );
      if (left()) return false;
      if (synced && !isInitialized) await _ownLeg(owner);
      if (left()) return false;
      _retry = null;
      if (!isInitialized) _settle(synced);
      notifyListeners();
      return isInitialized;
    }();
    _retry = retry;
    notifyListeners();
    return retry;
  }

  bool _disposed = false;

  /// Whether this launch failed to read which pins, or which units, the
  /// device owes (#917): the account's are not taken over the device's then.
  bool _owedNotesUnread = false;
  bool _owedUnitsUnread = false;

  /// Whether this launch has yet to read which own exercises hold a mark
  /// (#917): one made offline, or refused, looks like the account's until
  /// then, and nothing of an own exercise goes up ([_heldUnread]).
  bool _marksUnread = false;

  /// Reads the marks the device holds, once a launch: a read that failed is
  /// tried again by whatever would send. Throws what the read throws.
  Future<void> _readMarks(String owner) {
    if (!_marksUnread) return Future.value();
    // one read at a time for the session: whoever asks meanwhile waits for it
    if (_markRead case (owner: final reader, :final reading) when reader == owner) return reading;
    late final Future<void> reading;
    reading = _readingMarks(owner).whenComplete(() {
      if (identical(_markRead?.reading, reading)) _markRead = null;
    });
    _markRead = (owner: owner, reading: reading);
    return reading;
  }

  /// Whether the launch's own read of the marks is the one under way.
  bool _launching = false;

  /// The read of the marks under way, and whose.
  ({String owner, Future<void> reading})? _markRead;

  Future<void> _readingMarks(String owner) async {
    // a mark written or settled while the read is out is newer than it
    final markedAsked = {..._markWrites};
    final pending = await _pendingService?.read(owner) ?? const <ExerciseId, PendingExerciseEdit>{};
    if (_disposed || userId != owner) return;
    for (final MapEntry(:key, :value) in pending.entries) {
      if (_markWrites[key] == markedAsked[key]) _pending[key] = value;
    }
    // a read a launch couldn't make: what read the marks unread (Move
    // history, a page's offer) reads again. The launch's own tells with it
    final late = !_launching;
    _marksUnread = false;
    if (late) notifyListeners();
  }

  /// How many times each row's mark was written or settled here (#917): a
  /// read of the marks asked for before is older than it.
  final _markWrites = <ExerciseId, int>{};

  /// Whether [exerciseId] is the user's own, with the marks unread: whether
  /// the server has it is unknown, and nothing of it is sent.
  ///
  /// One the device doesn't hold, its own exercises unread, may be its own
  /// too: held as well.
  bool _heldUnread(ExerciseId exerciseId) => _marksUnread && (_exercises[exerciseId]?.isMine ?? _localUnread);

  /// Reads the marks again when the launch could not: answers whether they
  /// are read now. The failure is reported.
  Future<bool> _marksRead(String owner) async {
    try {
      await _readMarks(owner);
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
    return !_marksUnread;
  }

  /// Whether this launch has yet to read the device's units (#917): what is
  /// owed of one not set since is unknown, and nothing of it goes up until
  /// it is read ([_readUnits]), or it would go as none.
  bool _unitsUnread = false;

  /// Reads the device's units, once a launch: a read that failed is tried
  /// again by a resume. One set since is newer than the read.
  Future<void> _readUnits(String owner) async {
    if (!_unitsUnread) return;
    final setAsked = {..._unitWrites};
    final units = await _service.getExerciseUnits(owner);
    if (_disposed || userId != owner) return;
    for (final MapEntry(:key, :value) in units.entries) {
      if (_unitWrites[key] == setAsked[key]) _units[key] = value;
    }
    _unitsUnread = false;
  }

  /// Whether [exerciseId]'s unit is unknown here: the units unread, and none
  /// set this launch.
  bool _unitUnknown(ExerciseId exerciseId) => _unitsUnread && !_unitWrites.containsKey(exerciseId);

  /// How many times each unit was set here (#917): a read of the account's
  /// list asked for before one is older than it.
  final _unitWrites = <ExerciseId, int>{};

  /// The units owed since their exercise's create landed without them
  /// (#917), sent with its next edit.
  final _unitsOwed = <ExerciseId>{};

  /// Whether this launch failed to read the device's own exercises (#917): a
  /// mark on one it does not hold is let go only when it could look.
  bool _localUnread = false;

  /// An answer landing after the app is gone has nobody to tell (#917).
  @override
  void notifyListeners() {
    // outside the job it is told from: a listener's calls are the app's
    if (!_disposed) _outside(super.notifyListeners);
  }

  @override
  void dispose() {
    // once: what a test or a screen let go of twice goes once
    if (_disposed) return;
    _disposed = true;
    _worker.dispose();
    super.dispose();
  }

  /// A key for each preview of a move: two are never the one job.
  int _previews = 0;

  /// Runs one step of [init], reporting what it throws instead of letting it
  /// cost the steps after it. Answers whether it went through.
  Future<bool> _step(Future<void> Function() body) async {
    try {
      await body();
      return true;
    } catch (e, s) {
      onError?.call(e, stacktrace: s);
      return false;
    }
  }

  /// The device locale changed mid-session. The library is published per
  /// locale, so the copy already loaded is stale in the new language — the CDN
  /// client resolves the new tag to its file, and the rows are overwritten in
  /// place under the same ids.
  ///
  /// A change arriving before [init] is just recorded — init resolves under
  /// the new tag anyway.
  ///
  /// The new tag is only kept once the library has been fetched under it. A
  /// failed fetch — offline, or the app backgrounded mid-request — puts the
  /// old one back, so the next call with this tag (the app calls on every
  /// resume) tries again instead of answering "already done" to a library
  /// still in the old language. Before this, the chrome switched and the
  /// exercise names stayed behind until the process died, which on Android
  /// can be days.
  Future<void> onLocaleChanged(String locale) async {
    if (locale == _catalogLocale) return;
    final previous = _catalogLocale;
    _catalogLocale = locale;
    if (!isInitialized) return;

    try {
      await _syncLibrary(userId).timeout(libraryWait, onTimeout: () => throw LibraryStalled(libraryWait));
      notifyListeners();
    } catch (e, s) {
      _catalogLocale = previous;
      onError?.call(e, stacktrace: s);
    }
  }

  /// Locales whose names give their language away by alphabet alone. Only a
  /// file written in a script other than English's can be checked this way;
  /// Spanish and French share it, and go unchecked.
  static final _scripts = {'ru': RegExp(r'[Ѐ-ӿ]')};

  /// Whether the cached library rows are written in the language [stamp]
  /// vouches for. Answers true wherever that cannot be told (see [_scripts])
  /// or there are no library rows to judge.
  ///
  /// One translated name is enough: the check is for a cache whose rows and
  /// stamp disagree outright (#612), not for an exercise the file itself left
  /// untranslated.
  bool _rowsMatch(CatalogStamp stamp) {
    final script = _scripts[stamp.locale.split('_').first];
    final library = _exercises.values.where((each) => !each.isMine);
    return script == null || library.isEmpty || library.any((each) => script.hasMatch(each.name));
  }

  /// [stamp] if the rows behind it are what it says, else null — reported,
  /// so the library is downloaded afresh rather than called current.
  CatalogStamp? _vouched(CatalogStamp? stamp) {
    if (stamp == null || _rowsMatch(stamp)) return stamp;
    onError?.call(CatalogLanguageMismatch(stamp.locale, _catalogLocale), stacktrace: StackTrace.current);
    return null;
  }

  /// Brings the library up to what the CDN publishes, downloading only when
  /// the cached copy is not it.
  ///
  /// The stamp is trusted only when library rows sit behind it. A stamp over
  /// an empty catalog — a wiped table, a first launch that stored the stamp
  /// but not the rows — would have the manifest answer "unchanged" forever.
  ///
  /// Nor is it trusted over rows written in another language than it names:
  /// such a cache passes every stamp comparison and would never be replaced
  /// (#612). It is downloaded afresh, and reported — the report carries the
  /// two language codes and nothing else, and is how the cause gets found.
  Future<void> _syncLibrary(String? owner) async {
    final warm = _exercises.values.any((each) => !each.isMine);
    final stored = switch (warm) {
      true => await _catalogService.getCatalogStamp(),
      false => null,
    };
    final cached = _vouched(stored);

    final (library, stamp) = await _libraryService.getLibrary(cached: cached);
    // one that lands after its session ended is the last one's
    if (_disposed || userId != owner) return;
    switch (library) {
      case (:final exercises, :final glossary):
        final sorted = exercises.toList()..sort();
        _exercises.addAll(sorted.byId);
        _glossary = glossary;
        // awaited: everything chained behind this init writes rows referencing
        // `exercises.id`, and letting the catalog write stay in flight leaves
        // them racing a parent row that is not committed yet.
        await _catalogService.storeCatalog(sorted, stamp: stamp, glossary: glossary);
      case null when stamp != cached:
        // nothing to download, but the CDN moved on (a publish that left this
        // locale's file byte-identical, say) — record it so the next launch
        // does not repeat the conditional round trip
        await _catalogService.storeCatalog(const [], stamp: stamp);
      case null:
        break;
    }
  }

  /// Reads the account's own exercises again, because the server sent
  /// something that names an exercise this device has no copy of.
  ///
  /// They are otherwise read at start-up and on a resume ([resume]), and an
  /// own exercise can come to be between reads: made on another device, or
  /// copied in from a coach's with a program or a session they logged (#776). The workout that names
  /// it is kept either way; this is what puts the exercise in the library.
  ///
  /// One read at a time, and at most one every [every] once a read landed:
  /// an exercise that stays unknown, a library's newer than this device's
  /// catalog, would otherwise ask again with every page of History. A read
  /// that failed holds nothing back.
  Future<void> catchUpOwn({DateTime? now, Duration every = const Duration(minutes: 10)}) {
    if (!isInitialized || !_remote.allowed) return Future.value();
    if (_catchingUp case final running?) return running;
    final at = now ?? DateTime.now();
    if (_caughtUpAt case final last? when at.difference(last) < every) return Future.value();
    final owner = userId;
    return _catchingUp = () async {
      final landed = await _step(
        () async => _renamed(await _serial('list', _syncOwn, read: true, onDeadline: .gives) ?? const {}),
      );
      if (_disposed || userId != owner) return;
      _catchingUp = null;
      if (!landed) return;
      _caughtUpAt = at;
      notifyListeners();
    }();
  }

  /// The user's own exercises, which the CDN cannot know: the authenticated
  /// list, with the unit preferences the server joins onto them.
  ///
  /// An exercise edited with the server out of reach (#616) goes the other
  /// way first: the device's copy is sent, and kept. See [_sendPending].
  ///
  /// Answers the exercises whose name on the device changed.
  ///
  /// With [patient], a list the server could not be reached for is no
  /// failure: nothing is done, and nothing thrown.
  Future<Set<ExerciseId>> _syncOwn({bool patient = false}) async {
    final owner = userId;
    final edited = <ExerciseId>{};
    _editedInSync.add(edited);
    try {
      // made offline (#917): sent first, so the list has them
      // a resend's sync waits for them, for its list to have them; a launch's
      // does not, or it would wait out a timeout for each (#917)
      if (owner case final String id when _owedCreates.isNotEmpty) {
        if (patient) {
          await _step(() => _sendCreates(id));
        } else {
          // behind the reads a launch queued with this one ([_ownLeg])
          scheduleMicrotask(() => unawaited(_queueCreates(id)));
        }
      }
      // made here and unsent as the list is asked for: one that lands while
      // it is out is not on it, and its marks are not the list's to prune
      final unsentAsAsked = {..._owedCreates};
      // and the marks as it is asked for: one written or settled while it is
      // out (an archive, a create made) is not the list's to prune
      final marksAsAsked = {..._markWrites};
      // units set since the list was asked for are newer than it (#917)
      final unitsAsAsked = {..._unitWrites};
      // and owed as it is asked for: one sent and settled while it is out is
      // the device's still against what the list brings
      final unitsOwedAsAsked = {..._unitsOwed};
      bool unitSetHere(ExerciseId each) =>
          _owedUnitsUnread ||
          unitsOwedAsAsked.contains(each) ||
          _unitsOwed.contains(each) ||
          _unitWrites[each] != unitsAsAsked[each];
      // and let go as it is asked for (#948): one let go by a newer read
      // since is not this list's to bring back
      final lettingsAsAsked = {..._lettings};
      // own and landed as the list is asked for (#948): the rows it answers
      // for. One made here and unsent, or refused, is the device's still,
      // and one that lands while the list is out is not on it
      // and only one seen on the account, asked while the device may talk to
      // it: one a replay into it is bringing is the replay's
      final allowedAsAsked = _remote.allowed;
      final landedAsAsked = {
        for (final each in _exercises.values)
          if (each.isMine &&
              _seen.contains(each.id) &&
              !unsentAsAsked.contains(each.id) &&
              _pending[each.id] != .created &&
              !_isRefused(each.id))
            each.id,
      };
      final List<Exercise> list;
      // every exercise the account listed, read or not: null for a list that
      // can't say what the account lacks, which lets go of nothing
      Set<ExerciseId>? listed;
      try {
        switch (_listService) {
          case final OwnExerciseListService service:
            final answer = await service.read();
            list = [...answer.exercises];
            listed = answer.listed;
          case null:
            list = [...await _remoteService.getOwnExercises()];
        }
        _worker.heard();
        // a resume a moment after reads it no more ([resume])
        if (userId == owner) _listReadAt = _clock();
      } catch (error) {
        // a read, read as reads are: what may pass waits for the next resume
        final passes = switch (_remote.failureOf(error)) {
          .unanswered || .transient => true,
          .gone || .answered => false,
        };
        if (patient && passes) {
          // the resend's answer: nothing reached the server, or it may pass
          _owing(error);
          return {};
        }
        rethrow;
      }
      // side by side: a launch waits for these (the catalog settles after
      // them), and one after another they could each run to a timeout
      var listLanded = false;
      final decided = await Future.wait<Exercise?>([
        for (final theirs in list)
          switch ((_pending[theirs.id], _exercises[theirs.id], owner)) {
            // marked owed, its row unread this launch: the device's copy is
            // in the mirror, newer than the list, and the list's never goes
            // over it
            (PendingExerciseEdit(), null, _) when _localUnread => Future.value(null),
            // a request of its own still out past the worker's deadline: its
            // edit goes after it settles, never overtaking it on the wire.
            // The resend backs off, and asks again
            (PendingExerciseEdit(), _, _) when _worker.busy(theirs.id) => () {
              _owes(.later);
              return Future<Exercise?>.value(null);
            }(),
            // listed while still owed as made: it landed, its answer lost. Sent
            // as the edit it is now, and landed as a create would ([_landedByList])
            // one refused there is on the account all the same: it landed
            (final PendingExerciseEdit edit && (.created || .refused), final Exercise mine, final String id) =>
              () async {
                final back = await _sendPending(mine, theirs, edit, id);
                if (await _landedByList(theirs.id, id, back)) listLanded = true;
                return back;
              }(),
            (final PendingExerciseEdit edit, final Exercise mine, final String id) => _sendPending(
              mine,
              theirs,
              edit,
              id,
            ),
            _ => Future.value(_withLocalTags(theirs)),
          },
      ]);
      // the session ended while an edit was sent (#671)
      if (userId != owner) return {};
      // what waited on one the list found landed goes now, as it would have
      // had the create pass landed it
      if (owner case final String id when listLanded && !_disposed) {
        _queue('pins', () => _sendOwedNotes(id));
        _createsLanded();
      }
      // an own exercise the account no longer has (#948): moved or deleted on
      // another device. Let go only on the whole list's word, and only one
      // the list answers for, untouched since it was asked
      if ((owner, listed, _listService) case (final String id, final Set<ExerciseId> listed, final service?)
          when !_localUnread && !_marksUnread && !_seenUnread && allowedAsAsked) {
        bool gone(ExerciseId each) =>
            _remote.allowed &&
            landedAsAsked.contains(each) &&
            _seen.contains(each) &&
            !listed.contains(each) &&
            (_exercises[each]?.isMine ?? false) &&
            _pending[each] != .created &&
            !_isRefused(each) &&
            !edited.contains(each) &&
            _markWrites[each] == marksAsAsked[each] &&
            !_worker.busy(each) &&
            !_worker.busy('pin:$each') &&
            !_worker.busy('unit:$each');
        final unlisted = landedAsAsked.where(gone).toList();
        if (unlisted.isNotEmpty) {
          // in the rows' turns, read again there
          final forgotten = await _inRow(unlisted, () async {
            final still = unlisted.where(gone).toList();
            if (still.isEmpty || userId != id || _disposed) return false;
            await service.letGo(still, id);
            _forget(still);
            return true;
          });
          // told now: a list answering past its deadline, or a step after
          // this one failing, tells nothing else
          if (forgotten && !_disposed) notifyListeners();
        }
      }
      // a mark on an exercise the account no longer has, or the device no
      // longer holds, is nobody's to send
      // …but for one made offline, the server's to have yet, or refused
      // (#917): kept whether the device could read its exercises or not. And
      // with its own exercises unread, the device cannot say what it holds
      if (owner case final String id when !_localUnread && !_marksUnread) {
        // every one the list named, one this build can't read among them
        final named = listed ?? {for (final each in list) each.id};
        bool held(ExerciseId each) =>
            (named.contains(each) && _exercises.containsKey(each)) ||
            _pending[each] == .created ||
            _isRefused(each) ||
            unsentAsAsked.contains(each) ||
            edited.contains(each) ||
            _markWrites[each] != marksAsAsked[each];
        for (final gone in _pending.keys.where((each) => !held(each)).toList()) {
          // in the row's turn, held read again there
          await _inRow([gone], () async {
            if (!held(gone) && userId == id) await _markPending(gone, id, null);
          });
        }
      }
      // what was edited since the list was asked for is newer than the list,
      // and with the marks unread, every own copy held may be an edit owed
      final own = decided.nonNulls.where((each) => !edited.contains(each.id) && !_heldUnread(each.id)).toList()..sort();
      final renamed = {
        for (final each in own)
          // …or counted another way (#624): a copy held by a loaded workout
          // would go on totalling by the old rule
          if (_exercises[each.id] case final Exercise held
              when held.name != each.name ||
                  held.implementCount != each.implementCount ||
                  held.oneSided != each.oneSided)
            each.id,
      };
      // decided in the rows' turns, and stored in one write: one edited here
      // since the list was asked for is the device's, and stays
      await _inRow(own.map((each) => each.id), () async {
        if (userId != owner || _disposed) return;
        final kept = own
            .where((each) => !edited.contains(each.id) && _lettings[each.id] == lettingsAsAsked[each.id])
            .toList();
        if (kept.isEmpty) return;
        await _service.storeExercises(kept, userId: owner);
        for (final each in kept) {
          _exercises[each.id] = each;
        }
      });
      // what the list brought, seen on the account (#948)
      if (owner case final String id) {
        await _sawLanded([
          for (final each in list)
            if (_exercises[each.id]?.isMine ?? false) each.id,
        ], id);
      }

      // the server is the source of truth for unit prefs on these rows; mirror
      // them into the local cache. [_syncPreferences] covers these same rows,
      // off a call of its own — so what the list already carries is banked here
      // rather than made to depend on that second call landing. From the
      // server's copies only: a device's copy kept above carries the unit the
      // last list gave it, not the one in force.
      if (owner case final String id) {
        for (final each in list) {
          if (each.unitSystem case MeasurementUnit u) {
            await _inRow([each.id], () async {
              if (unitSetHere(each.id) || userId != id || _lettings[each.id] != lettingsAsAsked[each.id]) return;
              _units[each.id] = u;
              await _service.setExerciseUnit(exerciseName: each.id, userId: id, unit: u);
            });
          }
        }
      }
      return renamed;
    } finally {
      _editedInSync.removeWhere((each) => identical(each, edited));
    }
  }

  /// How many times each own exercise was let go (#948): a list asked for
  /// before one was, and answering after, is older than that and never
  /// brings it back.
  final _lettings = <ExerciseId, int>{};

  /// The own exercises seen on the account (#948): on its list, or in a
  /// create's answer. Only these are let go of.
  final _seen = <ExerciseId>{};

  /// Whether this launch has yet to read [_seen]: nothing is let go of
  /// meanwhile.
  bool _seenUnread = false;

  /// [exerciseIds], seen on the account: kept with the rows, so a relaunch
  /// knows them too. A write that fails is reported; the session still
  /// knows them.
  Future<void> _sawLanded(Iterable<ExerciseId> exerciseIds, String owner) async {
    final service = _listService;
    if (service == null || _disposed || userId != owner) return;
    final fresh = exerciseIds.where((each) => !_seen.contains(each)).toSet();
    if (fresh.isEmpty) return;
    _seen.addAll(fresh);
    await _step(() => service.sawLanded(fresh, owner));
  }

  /// What this notifier holds of [exerciseIds], own exercises the account
  /// no longer has (#948), let go: the rows, their marks, units and pins.
  /// The mirror has let go of them already.
  void _forget(Iterable<ExerciseId> exerciseIds) {
    final ids = exerciseIds.toSet();
    for (final id in ids) {
      _lettings[id] = (_lettings[id] ?? 0) + 1;
      _seen.remove(id);
      _exercises.remove(id);
      _pending.remove(id);
      _units.remove(id);
      _unitsOwed.remove(id);
      _notes.remove(id);
      _owedNotes.remove(id);
      _owedNoteValues.remove(id);
      _numberedFrom.remove(id);
      _numberToTell.remove(id);
    }
    _selectedExercises.removeWhere((each) => ids.contains(each.id));
  }

  /// The account's preferences on any exercise at all, the library's included
  /// — which no list the app reads carries since the catalog moved to the CDN.
  ///
  /// The server wins: for a signed-in device the account is the source of
  /// truth, and what an anonymous session set offline is the upsync's problem,
  /// not this read's. Units land here and in the per-user local cache; rest
  /// timers go to `Timers` through [onRestTimer], which owns them.
  ///
  /// Reported rather than thrown, unlike the two legs above it: a cold cache
  /// leaves [init] answering `false` on anything that escapes, and the whole
  /// chained start-up — workouts, templates — stops on that answer. It stops
  /// for an empty catalog, which those rows key onto; it should not stop for a
  /// rest timer.
  ///
  /// [refused] is a pin the server just refused: the account's is the one to
  /// take for it, the device's owed pins read or not, unless it is set again.
  Future<void> _syncPreferences(String id, {ExerciseId? refused}) async {
    // the pins owed as the read leaves: one sent and settled while it is out
    // is still the device's against what the read brings (#917)
    final owedBefore = {..._owedNotes};
    // and every pin set while it is out, sent and settled or not
    final writesBefore = {..._noteWrites};
    // and units set while it is out, owed, or of a launch that couldn't tell
    final unitsBefore = {..._unitWrites};
    final unitsOwedBefore = {..._unitsOwed};
    bool unitMine(String exerciseId) =>
        _owedUnitsUnread ||
        unitsOwedBefore.contains(exerciseId) ||
        _unitsOwed.contains(exerciseId) ||
        _unitWrites[exerciseId] != unitsBefore[exerciseId];
    // a launch that couldn't read its owed pins keeps every pin it holds
    bool mine(String exerciseId) =>
        _noteWrites[exerciseId] != writesBefore[exerciseId] ||
        (exerciseId != refused &&
            (_owedNotesUnread || owedBefore.contains(exerciseId) || _owedNotes.contains(exerciseId)));
    try {
      // pins changed offline go (#917), behind the read: it keeps them over
      // the account's copy, and a launch must not wait out their timeouts.
      // So do units owed with no edit to carry them
      _queue('pins', () => _sendOwedNotes(id));
      _queue('units', () => _sendOwedUnits(id));
      // Only for exercises this device holds: both stores key their rows by a
      // foreign key onto `exercises.id`, so a preference on an exercise the
      // CDN no longer publishes would fail its write — and there would be
      // nothing on screen to apply it to anyway.
      final held = (await _preferenceService.getExercisePreferences()).where(
        (each) => _exercises.containsKey(each.exerciseId),
      );

      if (userId != id) return;
      final notes = {
        // A catalog gap is not a server-side deletion of the stored pin.
        for (final entry in _notes.entries)
          if (!_exercises.containsKey(entry.key)) entry.key: entry.value,
        for (final each in held)
          if (each.note case String note) each.exerciseId: note,
        // nor is a pin the server has yet to hear of (#917)
        for (final entry in _notes.entries)
          if (mine(entry.key)) entry.key: entry.value,
      }..removeWhere((exerciseId, _) => mine(exerciseId) && !_notes.containsKey(exerciseId));
      // each in its row's turn, mine read there again
      for (final exerciseId in {..._notes.keys, ...notes.keys}.where(_exercises.containsKey)) {
        await _inRow([exerciseId], () async {
          if (mine(exerciseId) || userId != id) return;
          await _noteService?.store(exerciseId, id, notes[exerciseId]);
        });
      }
      if (userId != id) return;
      // set while the stores above ran: the device's, as it is now
      for (final exerciseId in {...notes.keys, ..._notes.keys}.where(mine)) {
        switch (_notes[exerciseId]) {
          case final String note:
            notes[exerciseId] = note;
          case null:
            notes.remove(exerciseId);
        }
      }
      _notes
        ..clear()
        ..addAll(notes);
      for (final each in held) {
        if (each.unitSystem case MeasurementUnit unit) {
          // in the row's turn: one set here while the read was out stands
          await _inRow([each.exerciseId], () async {
            if (unitMine(each.exerciseId) || userId != id) return;
            _units[each.exerciseId] = unit;
            await _service.setExerciseUnit(exerciseName: each.exerciseId, userId: id, unit: unit);
          });
        }
        if (each.restTimer case int seconds) {
          await onRestTimer?.call(each.exerciseId, seconds);
        }
      }
    } catch (e, s) {
      onError?.call(e, stacktrace: s);
    }
  }

  /// The exercises [query] finds, best first (#135).
  ///
  /// Ranked by how the query matched — the name's start, every word, only
  /// through an alias or the glossary (`ohp`, `db`, `lats`), only with a typo —
  /// and within each of those by [lastDone], the exercise done most recently
  /// first. Recency never lifts a weaker match over a stronger one: a lifter
  /// typing a new exercise's exact name gets it first. Ties keep the library's
  /// own order. An empty query matches everything at the top tier, so it ranks
  /// by recency alone.
  List<Exercise> search(
    String query, {
    bool filters = false,
    bool isMine = false,
    DateTime? Function(ExerciseId)? lastDone,
  }) {
    bool fits(Exercise exercise) {
      if (exercise.isArchived) return false;
      // `fits` handles category and target and passes anything it does not
      // recognise, so the movement dimensions are applied here rather than
      // silently matching everything.
      final matchesFilters = !filters || exercise.fits(_filters);
      final matchesOwnership = !isMine || exercise.isMine;
      return matchesFilters && matchesOwnership;
    }

    final found = [
      for (final (order, exercise) in _exercises.values.indexed)
        if (fits(exercise))
          if (exercise.match(query, glossary: _glossary) case final SearchMatch match)
            (exercise: exercise, match: match, done: lastDone?.call(exercise.id), order: order),
    ];

    found.sort(
      (a, b) => [
        a.match.compareTo(b.match),
        _newestFirst(a.done, b.done),
        a.order.compareTo(b.order),
      ].firstWhere((each) => each != 0, orElse: () => 0),
    );
    return [for (final each in found) each.exercise];
  }

  /// Done more recently sorts first, and never done sorts last.
  static int _newestFirst(DateTime? a, DateTime? b) {
    return switch ((a, b)) {
      (DateTime a, DateTime b) => b.compareTo(a),
      (DateTime _, null) => -1,
      (null, DateTime _) => 1,
      (null, null) => 0,
    };
  }

  /// The exercises done most recently, newest first: what a lifter most
  /// often comes to the picker for, shown before they type (#135). Under the
  /// same filters as [search], and at most [limit] of them.
  List<Exercise> recent(
    DateTime? Function(ExerciseId) lastDone, {
    bool filters = false,
    bool isMine = false,
    int limit = 5,
  }) {
    return search(
      '',
      filters: filters,
      isMine: isMine,
      lastDone: lastDone,
    ).takeWhile((each) => lastDone(each.id) != null).take(limit).toList();
  }

  Exercise? lookup(ExerciseId id) {
    return _exercises[id];
  }

  /// Resolves the env-stable content slug ([Exercise.key]) — what shared
  /// deep links carry, because a uuid only resolves in the database that
  /// minted it. Null for slugs the library doesn't know; user-created
  /// exercises have no slug at all.
  Exercise? lookupByKey(String key) {
    for (final each in _exercises.values) {
      if (each.key == key) return each;
    }
    return null;
  }

  /// Library exercises that train the same movement pattern as [exercise] and
  /// so can stand in for it, nearest first.
  ///
  /// [exercise] is re-resolved from the library by id: workout and template
  /// payloads embed a minimal exercise stub that carries no annotation, so the
  /// caller's copy is not necessarily the annotated one.
  ///
  /// The ranking is by objective distance only — no notion of what the lifter
  /// is avoiding. That is the caller's to apply, by filtering the result on
  /// [Movement] attributes (`m.axialLoad.atMost(AxialLoad.moderate)` and
  /// friends). Exercises with no annotation neither offer nor accept
  /// substitutions, so this is empty for user-created ones.
  Iterable<Exercise> alternativesTo(Exercise exercise) {
    final source = lookup(exercise.id) ?? exercise;
    if (source.movement.isEmpty) return const [];

    bool substitutes(Exercise other) {
      return other.id != source.id && !other.isArchived && source.movement.sharesPatternWith(other.movement);
    }

    return _exercises.values.where(substitutes).toList()..sort(
      (a, b) {
        final distance = source.movement.distanceTo(a.movement).compareTo(source.movement.distanceTo(b.movement));
        // ties broken by name so the order is stable across rebuilds
        return switch (distance) {
          0 => a.compareTo(b),
          _ => distance,
        };
      },
    );
  }

  /// The per-exercise unit preference for the current user, or `null` when the
  /// exercise has no override and the caller should fall back to the global
  /// setting. Keyed by exercise id.
  MeasurementUnit? unitFor(ExerciseId id) {
    return _units[id];
  }

  /// Sets (or clears, when [unit] is null) the unit preference for [exercise],
  /// updating the in-memory map, the per-user local cache, and the server.
  Future<void> setUnit(Exercise exercise, MeasurementUnit? unit) async {
    // the session's: one that ends while it is out takes none of it
    final owner = userId;
    // in the row's turn (docs/owed-writes.md)
    final kept = await _inRow([exercise.id], () async {
      if (userId != owner) return false;
      _unitWrites[exercise.id] = (_unitWrites[exercise.id] ?? 0) + 1;
      // set again: a refusal of the last is no word on this one
      _unitsRefused.remove(exercise.id);
      switch (unit) {
        case MeasurementUnit u:
          _units[exercise.id] = u;
        case null:
          _units.remove(exercise.id);
      }
      notifyListeners();
      if (owner case String id) {
        await _service.setExerciseUnit(exerciseName: exercise.id, userId: id, unit: unit);
      }
      return userId == owner;
    });
    if (!kept) return;
    // owed in the row's turn, for its own session only
    Future<void> owe() async {
      if (owner case final String id) {
        await _inRow([exercise.id], () async {
          if (userId == id) await _oweUnit(exercise.id, id, owed: true);
        });
      }
    }

    if (!_remote.allowed) {
      // an account whose server is closed to it for now: owed, as a pin is,
      // or the account's would come back over it with the next read. An
      // anonymous session owes nothing: its store goes up whole
      if (_remote.account) await owe();
      return;
    }
    // one the server has yet to have takes its unit with it ([_sendCreate])
    if (_pending[exercise.id] == .created || _isRefused(exercise.id)) return;
    // one that may be, the marks unread, owes it until they are read: sent
    // then ([_sendOwedUnits]), and never the account's written back over it
    if (_heldUnread(exercise.id)) return owe();

    // owed until the account has it, and sent in line with any send of it
    // still out ([_sendUnit]): the newest one lands last. Its failure is the
    // send's to report, never thrown at the screen that made it
    await owe();
    // never waited on: the unit is the device's now, and the server's in
    // the worker's time
    if (owner case final String id) unawaited(_sendUnit(exercise.id, id));
  }

  String? noteFor(String exerciseId) => _notes[exerciseId];

  bool get canPinNote => _noteService != null && userId != null && !_remote.replaying;

  Future<void> setNote(String exerciseId, String? value) async {
    final note = switch (value?.trim()) {
      null || '' => null,
      final text => text,
    };
    if (note != null && note.length > ExercisePreference.maxNoteLength) throw ArgumentError('Note too long');
    final id = userId;
    if (!canPinNote || id == null) return;
    // the device first (#917), and for an account owed until the server has
    // it: the pin shows at once, offline too
    final owed = _remote.account;
    // counted before the store is awaited: an answer to the last pin landing
    // meanwhile must not settle the row this one is writing
    final written = _noteWrites[exerciseId] = (_noteWrites[exerciseId] ?? 0) + 1;
    // in the row's turn; owed once the mirror has it: a store that fails
    // leaves nothing to send
    final kept = await _inRow([exerciseId], () async {
      await _noteService!.store(exerciseId, id, note, pending: !_remote.allowed, owed: owed);
      if (userId != id) return false;
      if (owed) {
        _owedNotes.add(exerciseId);
        _owedNoteValues[exerciseId] = note;
      }
      switch (note) {
        case String text:
          _notes[exerciseId] = text;
        case null:
          _notes.remove(exerciseId);
      }
      return true;
    });
    if (!kept) return;
    notifyListeners();
    if (owed && _remote.allowed) unawaited(_noteInTurn(exerciseId, id, written));
  }

  /// Sends [exerciseId]'s pin as the device has it, and settles it unless it
  /// was written again meanwhile. On an exercise made offline it waits for
  /// the exercise ([_resend] sends that first). Out of reach still, it stays
  /// owed; refused, it is let go and reported, and the server's copy comes
  /// back with the next read.
  ///
  /// Answers what it came to: offline when nothing answered
  /// ([OwedAnswer.offline]), as the rest would fare the same.
  Future<JobOutcome> _sendNote(String exerciseId, String owner, int written) async {
    // one the server has yet to have, or refused: its pin is the device's
    if (_pending[exerciseId] == .created || _isRefused(exerciseId) || _heldUnread(exerciseId)) return .done;
    // chained behind a send that outlived the session: not the next one's
    if (userId != owner) return .done;
    // a turn queued behind one that settled it: nothing left to send
    if (!_owedNotes.contains(exerciseId)) return .done;
    var refused = false;
    try {
      final note = _owedNoteValues.containsKey(exerciseId) ? _owedNoteValues[exerciseId] : _notes[exerciseId];
      // held with the job sending it, past its deadline too
      _worker.hold('pin:$exerciseId');
      await _noteService!.sync(exerciseId, note);
      _worker.heard();
    } catch (error, stacktrace) {
      switch (await _remote.owedAnswerFor(error, kind: _pinKind, rowId: exerciseId, userId: owner)) {
        case .offline:
          _reportOnce('pin', exerciseId, error, stacktrace);
          return .offline;
        case .later:
          // this one waits, backing off; the next goes
          _reportOnce('pin', exerciseId, error, stacktrace);
          return .later;
        case .skip:
          // this build's to fail, the same at every try: owed still, parked
          // for the next resume, and the next goes
          return .parked;
        case .refused:
          onError?.call(error, stacktrace: stacktrace);
          refused = true;
      }
    }
    await _remote.answered(kind: _pinKind, rowId: exerciseId, userId: owner);
    bool last() => userId == owner && (_noteWrites[exerciseId] ?? 0) == written;
    if (!last()) return .done;
    // the mirror's own failure is reported, and the pin stays owed: nothing
    // awaits a send to hear of it
    try {
      await _noteService!.settle(exerciseId, owner);
    } catch (e, s) {
      onError?.call(e, stacktrace: s);
      return .done;
    }
    if (last()) {
      _owedNotes.remove(exerciseId);
      _owedNoteValues.remove(exerciseId);
    }
    // refused: the account's copy is the one that stands, read back now, and
    // the user told once
    if (refused && last() && !_disposed) {
      // waited, it stands while no pin was set since
      _say(exerciseId, () => _onNoteRefused?.call(exerciseId) ?? false, stands: last);
      // a key of its own: a body unlike the launch's read, never merged into it
      _queue('prefs:$exerciseId', () => _syncPreferences(owner, refused: exerciseId));
    }
    return .done;
  }

  /// The kind a pin's skipped sends are counted under.
  static const _pinKind = 'pin';

  /// Told that the server refused a pin on [exerciseId] (#917): the
  /// account's copy is read back over it. Once. Set by the app; one said
  /// before it is set is told then.
  bool Function(ExerciseId exerciseId)? get onNoteRefused => _onNoteRefused;
  set onNoteRefused(bool Function(ExerciseId exerciseId)? tell) {
    _onNoteRefused = tell;
    if (tell != null) _tellUntold();
  }

  bool Function(ExerciseId exerciseId)? _onNoteRefused;

  /// Told that the server refused an edit of [exercise], its own (#917): the
  /// account's copy is back. Once. Set by the app; one said before it is set
  /// is told then.
  bool Function(Exercise exercise)? get onEditRefused => _onEditRefused;
  set onEditRefused(bool Function(Exercise exercise)? tell) {
    _onEditRefused = tell;
    if (tell != null) _tellUntold();
  }

  bool Function(Exercise exercise)? _onEditRefused;

  /// Told that a rename of [exercise] was refused, the account already
  /// having an exercise called [taken] (#917): the rest of the edit is on
  /// the account, under the name [exercise] has. Once. Set by the app; one
  /// said before it is set is told then.
  bool Function(Exercise exercise, {required String taken})? get onRenameRefused => _onRenameRefused;
  set onRenameRefused(bool Function(Exercise exercise, {required String taken})? tell) {
    _onRenameRefused = tell;
    if (tell != null) _tellUntold();
  }

  bool Function(Exercise exercise, {required String taken})? _onRenameRefused;

  /// [exerciseId]'s pin to the server as a job of the worker, in line
  /// behind any send of it already out (a step of the job asking, when
  /// asked from inside one).
  Future<void> _noteInTurn(String exerciseId, String owner, int written) {
    return _job('pin:$exerciseId', () => _sendNote(exerciseId, owner, written), fresh: true);
  }

  /// Sends every pin still owed, one at a time.
  /// Answers what the pass came to: offline where nothing answered, as the
  /// rest would fare the same.
  Future<JobOutcome> _sendOwedNotes(String owner) async {
    if (_noteService == null) return .done;
    if (!_remote.allowed) return .offline;
    var outcome = JobOutcome.done;
    for (final exerciseId in _owedNotes.toList()) {
      if (userId != owner) return .done;
      // its own send still out past the deadline: this one goes after it
      // settles, never overtaking it on the wire
      if (_worker.busy('pin:$exerciseId')) {
        outcome = .later;
        continue;
      }
      switch (await _sendNote(exerciseId, owner, _noteWrites[exerciseId] ?? 0)) {
        // nothing said of it: the rest would wait out the same
        case .offline:
          return .offline;
        case .later:
          outcome = .later;
        case .done || .again || .parked:
      }
    }
    return outcome;
  }

  Iterable<Exercise> get selected => _selectedExercises;

  void select(Exercise exercise) {
    _selectedExercises.add(exercise);
    notifyListeners();
  }

  void deselect(Exercise exercise) {
    _selectedExercises.remove(exercise);
    notifyListeners();
  }

  bool hasSelected(Exercise exercise) {
    return _selectedExercises.contains(exercise);
  }

  void unselectAll() {
    _selectedExercises.clear();
    notifyListeners();
  }

  /// The library showing only [filter], replacing whatever was filtered
  /// before: what the user asked for by name ([filtersAskedFor]).
  void showOnly(ExerciseFilter filter) {
    _filters
      ..clear()
      ..add(filter);
    _filtersAskedFor = true;
    notifyListeners();
  }

  /// A filter set in the picker: what is in force from then on is the
  /// picker's own, not what was asked for.
  void addFilter(ExerciseFilter filter) {
    _filters.add(filter);
    _filtersAskedFor = false;
    notifyListeners();
  }

  void removeFilter(ExerciseFilter filter) {
    _filters.remove(filter);
    _filtersAskedFor = _filtersAskedFor && _filters.isNotEmpty;
    notifyListeners();
  }

  void clearFilters() {
    _filters.clear();
    _filtersAskedFor = false;
    notifyListeners();
  }

  Future<Iterable<ExerciseAct>> getExerciseHistory(Exercise exercise, {int? pageSize, String? anchor}) async {
    if (userId case String id) {
      return _service.getExerciseHistory(id, exercise, pageSize: pageSize, anchor: anchor);
    }
    return [];
  }

  Future<Map?> getExerciseRecords(Exercise exercise) async {
    if (userId case String id) {
      return _service.getRecord(id, exercise);
    }
    return null;
  }

  Future<List<(num, DateTime)>?> getRepsHistory(Exercise exercise) async {
    if (userId case String id) {
      return _service.getRepsHistory(id, exercise, limit: _exerciseHistoryLimit);
    }
    return null;
  }

  Future<List<(num, DateTime)>?> getDistanceHistory(Exercise exercise) async {
    if (userId case String id) {
      return _service.getDistanceHistory(id, exercise, limit: _exerciseHistoryLimit);
    }
    return null;
  }

  Future<List<(num, DateTime)>?> getDurationHistory(Exercise exercise) async {
    if (userId case String id) {
      return _service.getDurationHistory(id, exercise, limit: _exerciseHistoryLimit);
    }
    return null;
  }

  Future<List<(num, DateTime)>?> getWeightHistory(Exercise exercise) async {
    if (userId case String id) {
      return _service.getWeightHistory(id, exercise, limit: _exerciseHistoryLimit);
    }
    return null;
  }

  /// [exercise] as the server has it, with the movement pattern (#343) and
  /// the muscles (#176) the user gave it on this device. The server keeps no
  /// muscles on a custom exercise, and a pattern only from builds that send
  /// it (#616) — every one set before them is on its device alone — so an
  /// empty one from there is silence, never a clearing: the mirror's copy
  /// stands until the server has one of its own. The cost: a pattern cleared
  /// on one device survives on another, and that one's next edit sends it
  /// back.
  Exercise _withLocalTags(Exercise exercise) {
    final local = _exercises[exercise.id];
    final movement = switch ((exercise.movement.isEmpty, local?.movement)) {
      (true, Movement kept) when !kept.isEmpty => kept,
      _ => exercise.movement,
    };
    final muscles = switch ((exercise.muscles.isEmpty, local?.muscles)) {
      (true, MuscleTagging kept) when !kept.isEmpty => kept,
      _ => exercise.muscles,
    };
    return exercise.copyWith(movement: movement, tags: muscles);
  }

  Future<void> _storeLocalExercise(Exercise exercise) {
    return _service.storeExercises([exercise.copyWith(isMine: true)], userId: userId);
  }

  /// A custom exercise is the user's own row, kept on the device under its
  /// client-minted id and shown at once (#917). For an account it is owed:
  /// sent behind, and again with the next sync of the account's own
  /// exercises until the server has it ([_sendCreate]). Without an account
  /// it is the device's alone, and goes up with the backup.
  Future<void> makeExercise(Exercise exercise) async {
    _worker.wake();
    analytics?.exerciseCreated();
    final owner = userId;
    // with nowhere to keep the mark, the server is asked first, as before
    if (_pendingService == null) {
      if (_remote.allowed) {
        // the server asked first, its answer waited on: never held back by
        // a stop over what is owed ([SyncWorker.enqueue]'s read)
        try {
          await _serial('make:${exercise.id}', () => _remoteService.makeExercise(exercise), fresh: true, read: true);
        } on _StillGoing<void> catch (going) {
          // out still: kept here meanwhile, and what it comes to reported
          going.reportTo(onError);
        }
      }
      _exercises[exercise.id] = exercise;
      await _storeLocalExercise(exercise);
      notifyListeners();
      return;
    }
    // for an account, the row and its mark in one write: killed between two,
    // the device would hold one it never sends
    final kept = await _inRow([exercise.id], () async {
      if (owner != null && _remote.account) {
        await _pendingService.made(exercise, owner);
        if (userId != owner) return false;
        _markWrites[exercise.id] = (_markWrites[exercise.id] ?? 0) + 1;
        _pending[exercise.id] = .created;
      } else {
        await _storeLocalExercise(exercise);
        if (userId != owner) return false;
      }
      _exercises[exercise.id] = exercise;
      return true;
    });
    if (!kept) return;
    notifyListeners();
    if (owner != null && _remote.allowed && _pending[exercise.id] == .created) {
      unawaited(_queueCreates(owner, written: exercise.id));
    }
  }

  /// The ids of the own exercises the server has yet to have.
  Iterable<ExerciseId> get _owedCreates =>
      _pending.entries.where((each) => each.value == .created).map((each) => each.key);

  /// Each exercise made offline (#917) as a job of its own (`create:id`),
  /// joined by whoever asks while it is queued or out, and answered at once
  /// while the worker can't run it (stopped, or the row backing off).
  /// [written]: one made or edited now, whose job goes after any of it out,
  /// its backoff started over. Never a step of the job asking: a job that
  /// waits for the creates runs them itself ([_sendCreates]).
  Future<void> _queueCreates(String owner, {ExerciseId? written, Set<ExerciseId>? only}) {
    if (written != null) {
      _worker.wake();
      // written again: this build may send it now
      _createsParked.remove(written);
    }
    return Future.wait([
      for (final id in _owedCreates.where((each) => only == null || only.contains(each)).toList())
        _worker.enqueue(
          'create:$id',
          (session) => _asJob(() => _createJob(id, owner)),
          row: id,
          fresh: id == written,
        ),
    ]);
  }

  /// Sends every exercise made offline (#917), one at a time, as a step of
  /// the job asking (a resume's resend, before its list): stopped where
  /// nothing answers, as the rest would fare the same.
  Future<void> _sendCreates(String owner) async {
    // each once: one made meanwhile is sent too
    // and one already queued as a job of its own is that job's, not sent twice
    final tried = <ExerciseId>{};
    ExerciseId? next() =>
        _owedCreates.where((each) => !tried.contains(each) && !_worker.has('create:$each')).firstOrNull;
    var id = next();
    while (id != null && userId == owner) {
      tried.add(id);
      // what each came to is the resend's answer too: one that may pass
      // backs it off, and the resend goes again for it
      final outcome = await _createJob(id, owner);
      _owes(outcome);
      if (outcome == .offline) return;
      id = next();
    }
  }

  /// [id]'s create, as a job's body: sent as the row is now, and what
  /// waited on it let go once it lands.
  Future<JobOutcome> _createJob(ExerciseId id, String owner) async {
    final mine = _exercises[id];
    if (userId != owner || mine == null || _pending[id] != .created) return .done;
    if (!_remote.allowed) return .offline;
    JobOutcome outcome;
    try {
      outcome = await _sendCreate(mine, owner);
    } catch (error, stacktrace) {
      // the device's own write failing: this one's, the next still goes
      onError?.call(error, stacktrace: stacktrace);
      outcome = .done;
    }
    // landed: on the server now, an edit owed of it or not. One refused has
    // landed nothing, and nothing waits on it
    final landed = switch (_pending[id]) {
      .created || .refused => false,
      .named || .renamed || null => true,
    };
    if (userId == owner && !_disposed && landed) {
      // the pins on it waited for it; nothing that names it waits on the pins
      _queue('pins', () => _sendOwedNotes(owner));
      _createsLanded();
    }
    // what waited to be said, after what waited on it: a notice's listener
    // failing holds back neither
    _tellUntold();
    return outcome;
  }

  /// Sends [listed], made offline, as it is now, and settles what came back.
  ///
  /// The server keeps the id it is sent, so a create sent twice lands once.
  /// Edited again while the create was out, the edit is still owed, as an
  /// edit now; archived before it was sent, so is the archive, which a
  /// create does not carry. Every write of the row runs in its turn
  /// (docs/owed-writes.md); the sends run outside it.
  ///
  /// The server answers a name the account already has with that exercise
  /// (`replayExercise`), and creates nothing: the account's is another
  /// exercise, made on another device meanwhile. This one takes the next free
  /// number of its name ([numbered]) and goes again, the user told when this
  /// pass is done with it, landed or not ([onCreateRenamed]); the two are
  /// theirs to merge with a move of history.
  /// A refusal ([RemoteAccess.owedAnswerOf]) keeps it on the device, marked,
  /// and lets go of what names it ([onCreateRefused]). With nothing said of
  /// it, it stays owed.
  ///
  /// Answers what it came to: offline when nothing answered, as the rest
  /// would fare the same.
  Future<JobOutcome> _sendCreate(Exercise listed, String owner) async {
    final id = listed.id;
    // held with the job sending it, past its deadline too
    _worker.hold(id);
    // the row as it is now (docs/owed-writes.md): never a copy carried from
    // before
    final first = _exercises[id];
    // gone since it was listed: nothing to send
    if (first == null || _pending[id] != .created) return .done;
    var sending = first;
    // the name the user gave it: the one a number goes on, and never on a
    // number this device put on it already
    var base = _numberedFrom[id] ?? sending.name;
    // the names the server said are taken this pass: it says only that the
    // one sent is
    final taken = <String>{};
    // numbered here since: read again by what holds it when this pass is
    // done with it, landed or not
    var numberedSince = false;
    void tell() {
      if (!numberedSince || userId != owner || _disposed) return;
      numberedSince = false;
      _renamed({id});
    }

    // the user hears of the number once it has landed, at whichever launch:
    // only then is there a history to move onto the other
    Future<void> landed() async {
      tell();
      await _tellNumbered(id, owner, sending);
    }

    var number = 1;
    while (true) {
      number++;
      final Exercise theirs;
      final bool created;
      try {
        (row: theirs, :created) = switch (_replayService) {
          final RemoteExerciseReplayService replay => await replay.replayExercise(sending),
          null => (row: await _remoteService.makeExercise(sending), created: true),
        };
        _worker.heard();
      } catch (error, stacktrace) {
        // read as every owed write's answer is ([RemoteAccess.owedAnswerFor])
        switch (await _remote.owedAnswerFor(error, kind: _createKind, rowId: id, userId: owner)) {
          case .offline:
            _reportOnce('create', id, error, stacktrace);
            tell();
            return .offline;
          case .later:
            // this one waits; the next goes. What names it is answered from
            // this pass, not with one of its own
            _reportOnce('create', id, error, stacktrace);
            tell();
            return .later;
          case .skip:
            // this build's to fail, the same at every try: parked for the
            // next resume, never backed off and tried behind, nor asked for
            // again by what names it
            _reportOnce('create', id, error, stacktrace);
            tell();
            _createsParked.add(id);
            return .parked;
          case .refused:
            onError?.call(error, stacktrace: stacktrace);
            // what holds it reads the number it took; the user hears of the
            // refusal now, of the number once it lands
            tell();
            await _remote.answered(kind: _createKind, rowId: id, userId: owner);
            await _refuse(sending, owner);
            return .done;
        }
      }
      if (userId != owner) return .done;
      // a name the account already has, made on another device meanwhile:
      // this one takes the next free number of it and goes again, so it and
      // what names it reach the server, the two for the user to merge with a
      // move of history if they are one. A namer is the app's, and copy
      if (theirs.id != sending.id) {
        // the names numbered before, unread: none is numbered again on top
        if (!await _numbersRead(owner)) return .later;
        // the name it was numbered from, read just now if it wasn't before
        base = _numberedFrom[id] ?? base;
        // taken on the server: never offered again
        taken.add(sending.name.toLowerCase());
        final namer = numbered;
        final asked = sending;
        // decided and written in the row's turn, the row read there: an edit
        // saved meanwhile is the copy numbered, never written over
        final next = await _inRow([id], () async {
          final now = _exercises[id];
          if (now == null || userId != owner) return null;
          // the account's names, as far as the device knows them now, read
          // in the turn: one the user made meanwhile is never picked. Its
          // own exercises, archived ones too: the server checks no other
          final known = {
            for (final each in _exercises.values)
              if (each.isMine && each.id != id) each.name.toLowerCase(),
            ...taken,
          };
          // the user renamed it meanwhile: that name is the one to try, and
          // the one a number goes on when it is taken too
          if (now.name != asked.name) {
            base = now.name;
            numberedSince = false;
            await _setNumberedFrom(id, owner, null);
            if (!known.contains(now.name.toLowerCase())) return (copy: now, numbered: false, refuse: false);
          }
          // no namer, the app's copy, yet: owed still, asked again later
          if (namer == null) return (copy: now, numbered: null, refuse: false);
          final from = now.name == asked.name ? number : 2;
          final name = Iterable.generate(
            100 - from,
            (offset) => _fitted(namer, base, from + offset),
          ).where((each) => !known.contains(each.toLowerCase())).firstOrNull;
          if (name == null) return (copy: now, numbered: true, refuse: true);
          final copy = now.renamed(name);
          // the numbered row and the name it was numbered from, in one write
          await _pendingService?.numberedAs(copy.copyWith(isMine: true), owner, base);
          _numberedFrom[id] = base;
          _exercises[id] = copy;
          return (copy: copy, numbered: true, refuse: false);
        });
        if (next == null || userId != owner) return .done;
        switch (next) {
          case (copy: final copy, numbered: false, refuse: _):
            sending = copy;
            number = 1;
            continue;
          case (copy: _, numbered: null, refuse: _):
            // waits for the app's copy: answered from this pass meanwhile,
            // what holds it reading what this pass numbered so far
            tell();
            return .later;
          case (copy: final copy, numbered: true, refuse: true):
            tell();
            await _remote.answered(kind: _createKind, rowId: id, userId: owner);
            await _refuse(copy, owner);
            return .done;
          case (copy: final copy, numbered: true, refuse: false):
            notifyListeners();
            sending = copy;
            numberedSince = true;
            continue;
        }
      }
      await _remote.answered(kind: _createKind, rowId: id, userId: owner);
      // the answer applied in the row's turn, the row read again: an edit
      // made while the create was out is owed after it
      final owed = await _inRow([id], () async {
        var owed = switch (_exercises[id]) {
          null => null,
          // edited while the create was out: the server has the copy before it
          final Exercise edited when !identical(edited, sending) =>
            edited.name == theirs.name ? PendingExerciseEdit.named : PendingExerciseEdit.renamed,
          // the server already had it, the answer to an earlier send lost
          // (#801's twin): its copy is that send's, and this one is owed as an
          // edit
          _ when theirs.name != sending.name => PendingExerciseEdit.renamed,
          _ when !created => PendingExerciseEdit.named,
          // the create carries no archive
          _ when sending.isArchived => PendingExerciseEdit.named,
          _ => null,
        };
        if (!_exercises.containsKey(id)) return null;
        // a unit set while the server lacked it waited for it (#917): owed
        // until it lands, kept across launches
        // or one the device can't read yet: set offline, it is owed all the
        // same, and goes once the units are read
        if (_units.containsKey(id) || _unitUnknown(id)) await _oweUnit(id, owner, owed: true);
        await _markPending(id, owner, owed);
        return owed;
      });
      await landed();
      // the create's answer: seen on the account (#948)
      if (_exercises.containsKey(id)) await _sawLanded([id], owner);
      // a unit owed with nothing else goes now; failing, it stays owed on its
      // own ([_sendOwedUnits]), never as an edit, which would send this
      // device's whole copy over the account's
      if (owed == null && _unitsOwed.contains(id) && userId == owner) await _sendUnit(id, owner);
      // what is owed after it goes now, not at the next resume, outside the
      // turn: its answer is applied in one of its own
      if (owed != null && userId == owner) {
        if (_exercises[id] case final Exercise now) {
          final back = await _sendPending(now, theirs, owed, owner);
          // the copy it settled on (the account's, refused; the edit under
          // the account's name, its own taken) is the device's now, applied in
          // the row's turn unless written again since
          if (!identical(back, now)) {
            final renamed = await _inRow([id], () async {
              if (userId != owner || !identical(_exercises[id], now)) return false;
              await _service.storeExercises([back.copyWith(isMine: true)], userId: owner);
              _exercises[id] = back;
              return back.name != now.name;
            });
            notifyListeners();
            if (renamed) _renamed({id});
          }
        }
      }
      return .done;
    }
  }

  /// The kinds an exercise's skipped sends are counted under.
  static const _createKind = 'exercise create';
  static const _editKind = 'exercise edit';
  static const _unitKind = 'exercise unit';
  static const _unitStuckKind = 'exercise unit stuck';
  static const _editStuckKind = 'exercise edit stuck';

  /// Sends [exerciseId]'s owed unit: answers whether nothing is owed of it
  /// now. It is never given up: refused or not, it stays owed until it lands.
  Future<void> _sendUnit(ExerciseId exerciseId, String owner) {
    // one send of it at a time, in order, as a job of the worker: one asked
    // for while another is out goes after it, and only if the unit is owed
    // still
    return _job('unit:$exerciseId', () async {
      if (userId != owner || !_unitsOwed.contains(exerciseId)) return .done;
      return _sendingUnit(exerciseId, owner);
    }, fresh: true);
  }

  Future<JobOutcome> _sendingUnit(ExerciseId exerciseId, String owner) async {
    // what the device holds of it unread: it would go as none. Owed still,
    // for the resume that reads them
    if (_unitUnknown(exerciseId)) return .done;
    if (!_remote.allowed) return .offline;
    // held with the job sending it, past its deadline too
    _worker.hold('unit:$exerciseId');
    // set again while this one is out: that one is owed, and goes after
    final written = _unitWrites[exerciseId];
    try {
      // the unit as the device has it now; none is one taken off, which the
      // account must lose too, or its old one comes back
      switch (_units[exerciseId]) {
        case final MeasurementUnit unit:
          await _remoteService.saveUnitPreference(exerciseId, unit);
        case null:
          await _remoteService.deleteUnitPreference(exerciseId);
      }
      _worker.heard();
    } catch (error, stacktrace) {
      // never given up: let go, the account's unit would come back over the
      // user's with the next read (docs/owed-writes.md). Refused, or
      // skipped three launches, it is reported once, and owed still: one
      // request a launch is cheap
      final answer = await _remote.owedAnswerFor(error, kind: _unitKind, rowId: exerciseId, userId: owner);
      switch (answer) {
        case .refused:
          if (await _remote.firstTime(kind: _unitStuckKind, rowId: exerciseId, userId: owner)) {
            onError?.call(error, stacktrace: stacktrace);
          }
          // owed still: the next launch asks again, once, or a write of it
          _unitsRefused.add(exerciseId);
          return .done;
        case .offline:
          return .offline;
        case .later:
          return .later;
        // this build's to fail, the same at every try: parked for the next
        // resume
        case .skip:
          return .parked;
      }
    }
    await _remote.answered(kind: _unitStuckKind, rowId: exerciseId, userId: owner);
    await _remote.answered(kind: _unitKind, rowId: exerciseId, userId: owner);
    // settled for its own session, unless set again
    if (userId == owner && _unitWrites[exerciseId] == written) await _oweUnit(exerciseId, owner, owed: false);
    return .done;
  }

  /// Sends the units owed with no edit owed to carry them (#917): one whose
  /// edit was refused, or that never had one. Each on its own: one failing
  /// says nothing of the next.
  ///
  /// A pass, run as a job or a step of one: answers what it came to,
  /// stopped where nothing answered, as the rest would fare the same.
  Future<JobOutcome> _sendOwedUnits(String owner) async {
    if (!_remote.allowed) return .offline;
    var outcome = JobOutcome.done;
    for (final exerciseId in _unitsOwed.toList()) {
      if (userId != owner) return .done;
      // refused this launch: asked again at the next, never at each resume
      if (_pending.containsKey(exerciseId) ||
          _heldUnread(exerciseId) ||
          !_unitsOwed.contains(exerciseId) ||
          _unitsRefused.contains(exerciseId)) {
        continue;
      }
      // its own send still out past the deadline: this one goes after it
      if (_worker.busy('unit:$exerciseId')) {
        outcome = .later;
        continue;
      }
      switch (await _sendingUnit(exerciseId, owner)) {
        case .offline:
          return .offline;
        case .later:
          outcome = .later;
        case .done || .again || .parked:
      }
    }
    return outcome;
  }

  /// [exerciseId]'s unit owed, or not, here and in the mirror.
  Future<void> _oweUnit(ExerciseId exerciseId, String owner, {required bool owed}) async {
    if (owed) {
      _unitsOwed.add(exerciseId);
    } else {
      _unitsOwed.remove(exerciseId);
    }
    try {
      await _unitService?.owe(exerciseId, owner, owed: owed);
    } catch (e, s) {
      onError?.call(e, stacktrace: s);
    }
  }

  /// Whether this launch failed to read the names its own exercises were
  /// numbered from (#917): a create taken for a name already numbered would
  /// be numbered again ("Bench (2) (2)") until they are read.
  bool _numbersUnread = false;

  /// The numbers read again where the launch couldn't: answers whether they
  /// are read now.
  Future<bool> _numbersRead(String owner) async {
    if (!_numbersUnread) return true;
    try {
      final numbered = await _pendingService?.numbered(owner) ?? const <ExerciseId, String>{};
      if (userId != owner) return false;
      _numberedFrom.addAll(numbered);
      _numbersUnread = false;
      return true;
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
      return false;
    }
  }

  /// The units the server refused this launch (#917): owed still, asked
  /// again at the next launch, or once set again here.
  final _unitsRefused = <ExerciseId>{};

  /// The name each own exercise was numbered from by this device (#917).
  final _numberedFrom = <ExerciseId, String>{};

  /// [exerciseId] numbered from [base], or no longer, here and in the mirror.
  Future<void> _setNumberedFrom(ExerciseId exerciseId, String owner, String? base) async {
    if (_numberedFrom[exerciseId] == base) return;
    switch (base) {
      case final String base:
        _numberedFrom[exerciseId] = base;
      case null:
        _numberedFrom.remove(exerciseId);
    }
    try {
      await _pendingService?.numberedFrom(exerciseId, owner, base);
    } catch (e, s) {
      onError?.call(e, stacktrace: s);
    }
  }

  /// Whether [exerciseId], made here, was not taken by the server.
  bool _isRefused(ExerciseId exerciseId) => _pending[exerciseId] == .refused;

  /// [mine]'s create was refused: marked so, and told once.
  ///
  /// In the row's turn: an edit made since [mine] was sent is the user's
  /// answer to it, and goes, the mark staying as made.
  Future<void> _refuse(Exercise mine, String owner) async {
    final refused = await _inRow([mine.id], () async {
      final now = _exercises[mine.id];
      if (now != null && !identical(now, mine)) return null;
      await _markPending(mine.id, owner, .refused);
      return now ?? mine;
    });
    if (refused != null && userId == owner && !_disposed) {
      _say(refused.id, () => _onCreateRefused?.call(refused) ?? false, stands: () => _isRefused(refused.id));
    } else if (refused == null && userId == owner) {
      // edited meanwhile: sent again, behind this one
      unawaited(_queueCreates(owner, written: mine.id));
    }
  }

  /// Sends the exercises made offline, when there are any (#917), and
  /// answers whether what names [named] may go to the server now: for what
  /// names them to wait behind, as the server refuses a workout, a template
  /// or a program naming one it has never had, and lets a program's row go
  /// for good. False while one of them is still owed, or refused: what names
  /// a refused one stays owed, the user's, until it is fixed and lands. True
  /// once each is on the server. All of them for null. Joins a pass already
  /// under way.
  ///
  /// After a pass that found the server out of reach, no other starts for
  /// what names some of them (a workout, a template, a program's row), each
  /// to wait out its own timeout: the answer stands until something changes
  /// (a resume, a create or an edit, a launch, a call for all of them).
  Future<bool> sendOwedCreates([Iterable<ExerciseId>? named]) async {
    final owner = userId;
    final asked = named?.toSet();
    bool among(ExerciseId id) => asked == null || asked.contains(id);
    // the marks unread, an own exercise may be one the server has yet to
    // have: what names one waits for them
    if (owner != null && _marksUnread && !await _marksRead(owner)) {
      return switch (asked) {
        null => false,
        final Set<ExerciseId> asked => !asked.any(_heldUnread),
      };
    }
    if (owner != null && _remote.allowed && _owedCreates.any(among)) {
      // asked for all of them: something says the server may be back, as a
      // resume does ([SyncWorker.wake]), and one parked this launch for this
      // build's own failure goes again
      if (asked == null) {
        _worker.wake();
        _createsParked.clear();
      }
      // each owed create's job, joined if queued or out; one the worker
      // can't run now (stopped, or backing off) answers from its last try,
      // and one parked for this build's failure from that try, never one of
      // its own. Only those asked for: what names one waits for it, not for
      // the rest
      await _queueCreates(owner, only: asked?.difference(_createsParked));
    }
    // one refused holds what names it too: the user's, owed on the device,
    // and sent when the exercise, fixed, lands
    return !_pending.entries.any((each) => among(each.key) && (each.value == .created || each.value == .refused));
  }

  /// Saves an edit of an own exercise. A new name goes through the rename,
  /// and nothing else does — see [RemoteExerciseRenameService].
  ///
  /// The edit lands on the device at once, marked owed (#616, #917), and its
  /// job tells the server behind it; nothing here waits on the server. Not
  /// reached, it goes with the next resend ([sendPendingEdits]). A refusal
  /// brings the account's copy back, said once; a rename refused for a name
  /// the account has costs the name only ([onRenameRefused]). Only with
  /// nowhere on the device to owe it is the server asked first, and what it
  /// refuses thrown. Without an account the edit is the device's alone, and
  /// goes up with the backup.
  Future<void> editExercise(Exercise exercise) async {
    final owner = userId;
    // which of its own the server has yet to have is read first: an edit of
    // one made offline goes with its create, never as an edit. Unreadable,
    // the edit fails as the read did
    if (owner != null && _remote.account) await _readMarks(owner);
    // made offline, the server has yet to have it at all (#917): the edit
    // goes with its create. One the server would not take is asked again
    // with it: a new name is what a name taken waits for.
    if (owner != null && (_pending[exercise.id] == .created || _isRefused(exercise.id))) {
      for (final sync in _editedInSync) {
        sync.add(exercise.id);
      }
      final kept = await _inRow([exercise.id], () async {
        // a name the user gave now is the one a number goes on
        final unnumbered = _exercises[exercise.id]?.name != exercise.name;
        // the row, its mark as made, and the name it was numbered from, in
        // one write (the name taken still: nothing to ask again)
        await _pendingService!.made(exercise.copyWith(isMine: true), owner, unnumbered: unnumbered);
        if (userId != owner) return false;
        _exercises[exercise.id] = exercise;
        if (unnumbered) _numberedFrom.remove(exercise.id);
        _markWrites[exercise.id] = (_markWrites[exercise.id] ?? 0) + 1;
        _pending[exercise.id] = .created;
        return true;
      });
      if (!kept) return;
      notifyListeners();
      if (_remote.allowed) unawaited(_queueCreates(owner, written: exercise.id));
      return;
    }
    // a rename now, or one still pending, which the server has yet to hear of
    final renamedNow = _exercises[exercise.id]?.name != exercise.name;
    final renamed = _pending[exercise.id] == .renamed || renamedNow;
    // renamed by the user: a number put on it before is no longer its name,
    // and nothing of it is to be said
    if (renamedNow && owner != null && _numberedFrom.containsKey(exercise.id)) {
      _numberToTell.remove(exercise.id);
      await _setNumberedFrom(exercise.id, owner, null);
    }
    var sent = false;
    // with nowhere to keep the mark, the server is asked first, as before.
    // Anywhere else an edit never waits on the server: it lands here, owed,
    // and its job ([_sendEdit]) tells the server behind it. A name the
    // account already has is the editor's to see before it saves, against
    // the account's own names on the device
    if (_remote.allowed && (_pendingService == null || owner == null)) {
      // asked first and waited on, as a read is: never held by a stop
      try {
        await _serial('edit:${exercise.id}', () => _send(exercise, renamed: renamed), fresh: true, read: true);
      } on _StillGoing<void> catch (going) {
        // out still: kept here as sent, and what it comes to reported
        going.reportTo(onError);
      }
      sent = true;
    }
    // the session ended while the edit was sent (#671): it is not the next one's
    if (userId != owner) return;
    for (final sync in _editedInSync) {
      sync.add(exercise.id);
    }
    await _inRow([exercise.id], () async {
      // the store first: an edit it refuses is not one the lists should show
      await _service.storeExercises([exercise.copyWith(isMine: true)], userId: owner);
      if (userId == owner) _exercises[exercise.id] = exercise;
      // owed to an account: one the server could not be reached for, or one
      // whose backup is still going up, and has passed this row already
      if (owner != null && (sent || _remote.account)) {
        await _markPending(
          exercise.id,
          owner,
          switch ((sent, renamed)) {
            (true, _) => null,
            (false, true) => .renamed,
            (false, false) => .named,
          },
        );
      }
    });
    notifyListeners();
    // told the server behind it: first as the user just saw it, then, owed,
    // as the resend tells it, through the account's list, so an edit that
    // kept the name goes under the name the account has by then, never over
    // a rename made elsewhere
    if (owner != null && !sent && _remote.allowed && _pending[exercise.id] != null) {
      _editsTried.remove(exercise.id);
      final id = exercise.id;
      unawaited(
        _job(
          'edit:$id',
          () async {
            if (_editsTried.add(id)) return _sendEdit(id, owner);
            // tried, it is the resend's; queued already (a resume), it goes
            // there, and settled since, there is nothing to send
            if (_pending[id] == null || _worker.has('resend')) return .done;
            return _resendJob();
          },
          fresh: true,
          row: id,
        ),
      );
    }
  }

  /// The exercises whose edit has had its first try ([_sendEdit]) since the
  /// user last saved it: tried again, it goes as the resend sends it.
  final _editsTried = <ExerciseId>{};

  /// [exerciseId]'s edit, told the server as it is saved (#917), the
  /// device's copy as the user just saw it. Not reached, it stays owed. A
  /// refusal, a name taken among them, is the server's word: the resend
  /// reads the account's copy back, drops the edit for it and tells the
  /// user, once.
  Future<JobOutcome> _sendEdit(ExerciseId exerciseId, String owner) async {
    final mine = _exercises[exerciseId];
    final edit = _pending[exerciseId];
    if (mine == null || userId != owner || (edit != .renamed && edit != .named)) return .done;
    try {
      await _send(mine, renamed: edit == .renamed);
    } catch (error, stacktrace) {
      final nameTaken = _renameService?.isNameTaken(error) ?? false;
      final answer = switch (nameTaken) {
        true => OwedAnswer.refused,
        false => await _remote.owedAnswerFor(error, kind: _editKind, rowId: exerciseId, userId: owner),
      };
      if (answer != .refused) {
        if (answer != .skip) _reportOnce('edit', exerciseId, error, stacktrace);
        // the owed write's reading: a timeout, a 401 a reauth couldn't mend,
        // a 426 reach nothing
        return switch (_remote.owedAnswerOf(error)) {
          .offline => .offline,
          .later => .later,
          // this build's own failure: the same at every try this launch, so
          // held for the next resume, never retried behind
          .skip => .parked,
          .refused => .later,
        };
      }
      // skipped three launches: never given up, as for the resend's. Held,
      // said once, for a resume to ask again
      if (!nameTaken && _remote.owedAnswerOf(error) == .skip) {
        if (await _remote.firstTime(kind: _editStuckKind, rowId: exerciseId, userId: owner)) {
          onError?.call(error, stacktrace: stacktrace);
        }
        return .parked;
      }
      // refused: the resend's to settle, here and now, as a step of this
      // job. It reads the account's copy first, and only with it in hand
      // drops the edit for it and tells the user, once; a list that fails
      // leaves the edit owed rather than a copy the account refused
      return _resendJob();
    }
    await _remote.answered(kind: _editKind, rowId: exerciseId, userId: owner);
    // landed: a stuck edit's notice is said anew should it stick again
    await _remote.answered(kind: _editStuckKind, rowId: exerciseId, userId: owner);
    if (_unitsOwed.contains(exerciseId)) await _sendUnit(exerciseId, owner);
    await _settlePending(mine, owner);
    return .done;
  }

  Future<Exercise> _send(Exercise exercise, {required bool renamed}) {
    // held with the job sending it, past its deadline too
    _worker.hold(exercise.id);
    final sent = switch ((renamed, _renameService)) {
      (true, RemoteExerciseRenameService service) => service.renameExercise(exercise),
      _ => _remoteService.editExercise(exercise),
    };
    // answered: the network is there ([SyncWorker.heard])
    return sent.then((answer) {
      _worker.heard();
      return answer;
    });
  }

  /// [error], a failure that may pass, reported once a launch for [kind]'s
  /// [rowId], and only when worth it ([_reportable]): the same answer comes
  /// at every retry.
  void _reportOnce(String kind, String rowId, Object error, StackTrace stacktrace) {
    if (_reportable(error) && _reportedOnce.add('$kind:$rowId')) onError?.call(error, stacktrace: stacktrace);
  }

  /// What [_reportOnce] said this launch.
  final _reportedOnce = <String>{};

  /// Whether [error] is worth a report: an answer, not the network gone.
  bool _reportable(Object error) => switch (_remote.failureOf(error)) {
    .unanswered || .transient => false,
    .gone || .answered => true,
  };

  /// The mirror first, and whatever this session holds: a session that ended
  /// while an edit was sent must still leave the row marked as it is.
  Future<void> _markPending(ExerciseId exerciseId, String owner, PendingExerciseEdit? edit) async {
    if (userId == owner && _pending[exerciseId] == edit) return;
    await _pendingService?.mark(exerciseId, owner, edit);
    if (userId != owner) return;
    _markWrites[exerciseId] = (_markWrites[exerciseId] ?? 0) + 1;
    switch (edit) {
      case final PendingExerciseEdit edit:
        _pending[exerciseId] = edit;
      case null:
        _pending.remove(exerciseId);
    }
    // what reads the mark (Move history, a page's offer) reads it again
    if (!_disposed) notifyListeners();
  }

  /// Sends [mine], an edit the account has not had, now that the server
  /// answered with [theirs], and says which copy stands.
  ///
  /// The device's, when the server took it or still could not be reached,
  /// under the server's name unless the edit was a rename: another device may
  /// have renamed the exercise since. A rename refused for a name the account
  /// has (the editor checks the account's names on the device first, so one
  /// slips through only from elsewhere) costs the name only: the rest of the
  /// edit goes under the account's name, and the user is told, once, that
  /// the name wasn't kept. Any other refusal drops the edit for the server's
  /// copy, said once: asking again gets the same answer.
  Future<Exercise> _sendPending(Exercise mine, Exercise theirs, PendingExerciseEdit edit, String owner) async {
    // listed, so its create landed: a unit set while it was made here is
    // owed with it, sent below
    if (edit case .created || .refused when _units.containsKey(mine.id) || _unitUnknown(mine.id)) {
      await _oweUnit(mine.id, owner, owed: true);
    }
    final named = mine.name == theirs.name ? mine : mine.renamed(theirs.name);
    var sent = switch (edit) {
      // listed, so its create landed and only its mark is left: the device's
      // copy is the one it sent, name and all
      .renamed || .created || .refused => mine,
      .named => named,
    };
    // the name the user gave, should the account have it already
    String? taken;
    try {
      try {
        await _send(sent, renamed: !identical(sent, named));
      } catch (error) {
        if (identical(sent, named) || !(_renameService?.isNameTaken(error) ?? false)) rethrow;
        // the name only: the rest of the edit goes under the account's
        taken = sent.name;
        sent = named;
        await _send(sent, renamed: false);
      }
    } catch (error, stacktrace) {
      final nameTaken = _renameService?.isNameTaken(error) ?? false;
      final answer = switch (nameTaken) {
        true => OwedAnswer.refused,
        false => await _remote.owedAnswerFor(error, kind: _editKind, rowId: mine.id, userId: owner),
      };
      if (answer != .refused) {
        _owing(error);
        return mine;
      }
      // skipped three launches: never given up, as letting go would put the
      // account's copy back over the user's unseen. Said once; owed still
      if (!nameTaken && _remote.owedAnswerOf(error) == .skip) {
        if (await _remote.firstTime(kind: _editStuckKind, rowId: mine.id, userId: owner)) {
          onError?.call(error, stacktrace: stacktrace);
        }
        _owing(error);
        return mine;
      }
      // the server's word on it: its copy comes back, and the user is told.
      // A unit owed with it is still owed, and goes alone. A name taken is
      // the user's to hear, no fault to report
      if (!nameTaken) onError?.call(error, stacktrace: stacktrace);
      await _remote.answered(kind: _editKind, rowId: mine.id, userId: owner);
      if (_unitsOwed.contains(mine.id)) await _sendUnit(mine.id, owner);
      await _settlePending(mine, owner);
      // the account's copy back, and the user told, as for any edit
      // refused; one edited again since stands, and goes: nothing to tell
      if (userId == owner && !_disposed && identical(_exercises[mine.id], mine)) {
        final back = _withLocalTags(theirs);
        // waited, it stands while nothing of the row was written since: a
        // newer edit, landed or owed, is the user's word on it now
        final marks = _markWrites[mine.id];
        _say(back.id, () => _onEditRefused?.call(back) ?? false, stands: () => _markWrites[mine.id] == marks);
      }
      return _withLocalTags(theirs);
    }
    await _remote.answered(kind: _editKind, rowId: mine.id, userId: owner);
    await _remote.answered(kind: _editStuckKind, rowId: mine.id, userId: owner);
    // the edit landed: settled whatever the unit fares, which is owed on its
    // own if it fails, and goes alone ([_sendOwedUnits])
    if (_unitsOwed.contains(mine.id)) await _sendUnit(mine.id, owner);
    await _settlePending(mine, owner);
    // the name not kept: said once, the rest of the edit on the account
    if (taken case final String name when userId == owner && !_disposed) {
      final kept = _withLocalTags(sent);
      _say(
        kept.id,
        () => _onRenameRefused?.call(kept, taken: name) ?? false,
        stands: () => _exercises[kept.id]?.name == kept.name,
      );
    }
    return sent;
  }

  /// Clears the mark on [mine], whose send the server has answered, unless
  /// the exercise was edited again while it was on its way: that edit's mark
  /// is the same one, and it is still owed.
  Future<void> _settlePending(Exercise mine, String owner) {
    // in the row's turn: an edit made since is owed still
    return _inRow([mine.id], () async {
      if (userId == owner && !identical(_exercises[mine.id], mine)) return;
      await _markPending(mine.id, owner, null);
    });
  }

  /// [exerciseId], owed as made, found landed on the account's list (#917),
  /// its mark settled by the list: what its create would have done as it
  /// landed is done here, as the create pass now passes it over. Its counts
  /// forgotten, and the number it took told once ([_tellNumbered]). Answers
  /// whether it landed.
  Future<bool> _landedByList(ExerciseId exerciseId, String owner, Exercise back) async {
    if (userId != owner || _pending[exerciseId] != null) return false;
    await _remote.answered(kind: _createKind, rowId: exerciseId, userId: owner);
    await _tellNumbered(exerciseId, owner, back);
    return true;
  }

  /// Tells the number [exercise] took, landed, once: the name it was numbered
  /// from is forgotten as it is told, here and in the mirror, so neither a
  /// create pass nor the account's list tells it again (#917).
  Future<void> _tellNumbered(ExerciseId exerciseId, String owner, Exercise exercise) async {
    if (_numberedFrom[exerciseId] case final String from when userId == owner && !_disposed) {
      // waiting to be said already: once
      if (!_numberToTell.add(exerciseId)) return;
      _say(
        exerciseId,
        () {
          final told = _onCreateRenamed?.call(exercise, from: from) ?? false;
          // forgotten once said, here and in the mirror: a launch before it
          // is shown tells it then
          if (told) {
            _numberToTell.remove(exerciseId);
            if (userId == owner) unawaited(_setNumberedFrom(exerciseId, owner, null));
          }
          return told;
        },
        stands: () => _exercises[exerciseId]?.name == exercise.name,
      );
    }
  }

  /// The exercises whose number waits to be said ([_tellNumbered]).
  final _numberToTell = <ExerciseId>{};

  /// The longest name the server keeps, in UTF-16 code units.
  static const _nameLimit = 200;

  /// [namer]'s [number]th of [base], [base] cut short so the whole fits the
  /// server's limit ([_nameLimit]): one longer would be refused, and what
  /// names it held with it.
  static String _fitted(String Function(String name, int number) namer, String base, int number) {
    var kept = base.runes.toList();
    var name = namer(base, number);
    while (name.length > _nameLimit && kept.isNotEmpty) {
      kept = kept.sublist(0, kept.length - 1);
      name = namer(String.fromCharCodes(kept).trimRight(), number);
    }
    return name;
  }

  /// Whether an own exercise's edit is still waiting for the server.
  bool get hasPendingEdits =>
      _owedEdits ||
      _owedNotes.any((each) => !_isRefused(each)) ||
      // a unit owed with no edit to carry it goes on its own (#917)
      _unitsOwed.any((each) => !_isRefused(each));

  /// Whether any own exercise holds something to send: one refused waits
  /// for the user, not for the server.
  bool get _owedEdits => _pending.keys.any((each) => !_isRefused(each));

  /// Whether [exerciseId]'s is, and the device's name for it is the newer one.
  bool isRenamePending(ExerciseId exerciseId) => _pending[exerciseId] == .renamed;

  /// The app is back in front: whatever this notifier owes or waits on is
  /// asked again, owed or not ([hasPendingEdits] answers only for edits):
  /// the marks a launch couldn't read (#917), what waited to be said, and the
  /// edits, pins and units owed. Nothing to do, it answers at once.
  ///
  /// And the account's own exercises are read again (#948), behind what the
  /// device shows and never waited on: one made, renamed, moved or deleted
  /// on another device meanwhile. Decided once the resend is done, so one
  /// resume reads the list once: a resend that read it, or a read of it
  /// less than [resumeListEvery] ago (a launch's too), is the read.
  Future<Set<ExerciseId>> resume() {
    final sent = sendPendingEdits();
    unawaited(sent.then((_) => _readOnResume(), onError: (Object _) => _readOnResume()));
    return sent;
  }

  /// How often a resume reads the account's own list at most.
  static const resumeListEvery = Duration(minutes: 1);

  /// When the account's own list last answered (#948), on [_clock]: apart
  /// from [catchUpOwn]'s own, which asks for a reason of its own.
  DateTime? _listReadAt;

  /// Now, for [_listReadAt].
  final DateTime Function() _clock;

  /// The account's own list read again on a resume, unless it answered a
  /// moment ago.
  Future<void> _readOnResume() async {
    if (_disposed || !isInitialized || !_remote.allowed) return;
    if (_listReadAt case final last? when _clock().difference(last) < resumeListEvery) return;
    final owner = userId;
    final landed = await _step(
      () async => _renamed(await _serial('list', _syncOwn, read: true, onDeadline: .gives) ?? const {}),
    );
    if (landed && !_disposed && userId == owner) notifyListeners();
  }

  /// Sends the edits made with the server out of reach (#616), when there
  /// are any and it may be reached: asked when the app comes back to the
  /// front, so an edit does not wait for the next launch. One at a time.
  ///
  /// Answers the exercises that came out of it under another name than the
  /// device had (a rename refused, or one made elsewhere), for whoever holds
  /// a copy of them to read again.
  Future<Set<ExerciseId>> sendPendingEdits() async {
    // a resume: the server may be back, and a screen to say what waited on
    _tellUntold();
    _worker.wake();
    if (_marksUnread && userId != null) return _afterMarks(userId!);
    if (!hasPendingEdits || !_remote.allowed || !isInitialized) return const {};
    // a job of the worker, joined by whoever asks while it is queued or out
    await _job('resend', _resendJob);
    final renamed = _resent;
    _resent = const {};
    return renamed;
  }

  /// Out of reach still, it waits for the next time. Anything else that
  /// fails is the server's refusal or the device's own (the mirror's), and
  /// is reported like any step's.
  Future<Set<ExerciseId>> _resend() async {
    var renamed = const <ExerciseId>{};
    _resendOutcome = .done;
    try {
      renamed = _owedEdits ? await _syncOwn(patient: true) : const <ExerciseId>{};
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
    // the pins and units owed go whatever the list fared: each its own
    try {
      if (userId case final String owner) {
        // the units a launch couldn't read, read again first: their failure
        // its own, costing the pins nothing
        if (_unitsUnread) {
          try {
            await _readUnits(owner);
          } catch (error, stacktrace) {
            onError?.call(error, stacktrace: stacktrace);
          }
        }
        _owes(await _sendOwedNotes(owner));
        _owes(await _sendOwedUnits(owner));
      }
    } catch (error, stacktrace) {
      onError?.call(error, stacktrace: stacktrace);
    }
    if (!_disposed) notifyListeners();
    _renamed(renamed);
    return renamed;
  }

  /// What the resend came to (#917), for its job's answer: nothing reaching
  /// the server stops the worker, a failure backs it off.
  JobOutcome _resendOutcome = .done;

  /// The resend left something owed for [error]: out of reach outranks a
  /// failure that may pass.
  void _owing(Object error) => _owes(switch (_remote.owedAnswerOf(error)) {
    .offline => .offline,
    .later || .refused => .later,
    // this build's own failure: counted once a launch, and asked again by
    // the next resume, never backed off behind
    .skip => .done,
  });

  /// The resend's answer, with a step's [outcome] in it: offline outranks
  /// later, which outranks done.
  void _owes(JobOutcome outcome) {
    _resendOutcome = switch ((_resendOutcome, outcome)) {
      (.offline, _) || (_, .offline) => .offline,
      (.later, _) || (_, .later) => .later,
      (.done || .again || .parked, .done || .again || .parked) => .done,
    };
  }

  /// The exercises a resend left under another name, kept until the resume
  /// that asked hears of them: an owed edit's job may have run the resend
  /// just before ([editExercise]).
  Set<ExerciseId> _resent = const {};

  /// The resend as a job whose answer moves the queue: an edit saved here
  /// asks for it ([editExercise]), a resume too ([sendPendingEdits]).
  Future<JobOutcome> _resendJob() async {
    final renamed = await _resend();
    _resent = {..._resent, ...renamed};
    return _resendOutcome;
  }

  /// [sendPendingEdits], once the marks a launch couldn't read are: none
  /// read, nothing goes.
  Future<Set<ExerciseId>> _afterMarks(String owner) async {
    if (!await _marksRead(owner) || userId != owner) return const {};
    return sendPendingEdits();
  }

  void _renamed(Set<ExerciseId> renamed) {
    if (renamed.isNotEmpty && !_disposed) _outside(() => onOwnRenamed?.call(renamed));
  }

  Future<void> archive(Exercise exercise) {
    return _setArchived(exercise, true);
  }

  Future<void> unarchive(Exercise exercise) {
    return _setArchived(exercise, false);
  }

  /// An edit like any other ([editExercise]): kept and marked when the
  /// server is out of reach or the account's leg is closed, so the next sync
  /// does not bring the exercise back (#616).
  ///
  /// The current copy, not [exercise]: a page holding the one it was opened
  /// with would otherwise archive a name or a pattern edited since.
  Future<void> _setArchived(Exercise exercise, bool archived) {
    return editExercise((_exercises[exercise.id] ?? exercise).copyWith(isArchived: archived));
  }

  /// Whether an exercise's history can be moved: it is the account's to move,
  /// so never without one.
  bool get canMoveHistory => _moveService != null && _remote.allowed;

  /// Whether [exercise] is one made here the account has yet to have, or
  /// refused (#917): what a move of history can't go onto, said so.
  bool isOwedCreate(Exercise exercise) => switch (_pending[exercise.id]) {
    .created || .refused => true,
    .named || .renamed || null => false,
  };

  /// Whether [exercise]'s history can be moved, onto another or onto it: not
  /// while the server has yet to have it, or refused it (#917). A move is
  /// the account's, and the account has no such exercise yet.
  bool canMoveHistoryOf(Exercise exercise) =>
      canMoveHistory &&
      !_heldUnread(exercise.id) &&
      switch (_pending[exercise.id]) {
        .created || .refused => false,
        .named || .renamed || null => true,
      };

  /// The creates parked this launch for this build's own failure, asked
  /// again only by a pass over them all (a resume) or a write of the row.
  final _createsParked = <ExerciseId>{};

  /// A key for each move of history: two moves are never the one job.
  int _moves = 0;

  /// What moving [source]'s history onto [target] would do; nothing is written.
  Future<ExerciseMoveReport> previewMove(Exercise source, Exercise target) async {
    // a read: at the deadline the dialog hears it was not answered, and
    // says so, never spinning on a request that never ends
    final report = await _serial(
      'preview:${_previews++}',
      () => _moveService!.move(source.id, target.id, dryRun: true),
      read: true,
      onDeadline: .gives,
    );
    return report ?? (throw const MoveNotAsked());
  }

  /// Moves everything the account holds under [source] onto [target], on the
  /// server and then in the mirror, which reads afterwards as if [target] had
  /// been used all along.
  ///
  /// Only this notifier's own state is brought up to date here. The other
  /// readers of the mirror (templates, goals, timers, history) each read it
  /// again; the app's exercise page (`_onMoveHistory`) asks each of them.
  Future<ExerciseMoveReport> moveHistory(Exercise source, Exercise target) async {
    final service = _moveService!;
    // the user's to wait on, as a read is: never held, or let go, by a stop
    // over what is owed. The mirror follows as a step of the move's job, so
    // nothing of the area's lands between the move and the reads after it
    final ExerciseMoveReport? asked;
    try {
      asked = await _serial(
        // its own job: a second move never takes the first's place
        'move:${_moves++}',
        () async {
          final report = await service.move(source.id, target.id);
          await _moved(service, report, source);
          return report;
        },
        fresh: true,
        read: true,
      );
    } on _StillGoing<ExerciseMoveReport> catch (going) {
      // out past the deadline: the caller told so, the move applied once,
      // as it lands, and never asked again
      throw MoveStillGoing(
        going.landing.then((report) => _afterMove(report ?? (throw const MoveNotAsked()), source, target)),
      );
    }
    return _afterMove(asked ?? (throw const MoveNotAsked()), source, target);
  }

  /// [report], the move of [source]'s history onto [target], landed.
  ExerciseMoveReport _afterMove(ExerciseMoveReport report, Exercise source, Exercise target) {
    analytics?.exerciseHistoryMoved(
      fromCustom: source.isMine,
      toCustom: target.isMine,
      workoutExercises: report.workoutExercises,
    );
    notifyListeners();
    return report;
  }

  /// The mirror following a move of [source]'s history ([report]), and what
  /// this notifier holds of it read again.
  Future<void> _moved(ExerciseMoveService service, ExerciseMoveReport report, Exercise source) async {
    final id = userId;
    if (id == null) return;
    // The account has moved by now, so a mirror that fails to follow is
    // reported, not thrown: the caller would read a throw as "nothing
    // changed". What it left behind is what the next full read replaces.
    try {
      await service.mirror(report, userId: id);
    } catch (e, s) {
      onError?.call(e, stacktrace: s);
    }
    if (report.sourceDeleted) {
      _exercises.remove(source.id);
      // gone with its row, and with whatever edit of it was unsent (#616)
      _pending.remove(source.id);
    }
    // the preference row moved or was dropped whole, so the units and notes
    // are read again rather than reasoned about. Read as the mirror is: the
    // account has moved, so a read that fails is reported, and the next
    // launch's reads put it right. One set here while they are read is the
    // device's, and stays
    final unitsAsked = {..._unitWrites};
    final notesAsked = {..._noteWrites};
    bool unitSet(String exerciseId) => _unitWrites[exerciseId] != unitsAsked[exerciseId];
    bool noteSet(String exerciseId) => _noteWrites[exerciseId] != notesAsked[exerciseId];
    try {
      final units = await _service.getExerciseUnits(id);
      final notes = await _noteService?.read(id) ?? {};
      // and what is owed of them, which moved with the rows (#917)
      final owedNotes = await _noteService?.owed(id) ?? const <String, String?>{};
      final owedUnits = await _unitService?.owed(id) ?? const <String>{};
      if (userId != id) return;
      _units
        ..removeWhere((exerciseId, _) => !unitSet(exerciseId))
        ..addAll({
          for (final MapEntry(:key, :value) in units.entries)
            if (!unitSet(key)) key: value,
        });
      _notes
        ..removeWhere((exerciseId, _) => !noteSet(exerciseId))
        ..addAll({
          for (final MapEntry(:key, :value) in notes.entries)
            if (!noteSet(key)) key: value,
        });
      _owedNotes
        ..removeWhere((exerciseId) => !noteSet(exerciseId))
        ..addAll(owedNotes.keys.where((each) => !noteSet(each)));
      _owedNoteValues
        ..removeWhere((exerciseId, _) => !noteSet(exerciseId))
        ..addAll({
          for (final MapEntry(:key, :value) in owedNotes.entries)
            if (!noteSet(key)) key: value,
        });
      _unitsOwed
        ..removeWhere((exerciseId) => !unitSet(exerciseId))
        ..addAll(owedUnits.where((each) => !unitSet(each)));
    } catch (e, s) {
      onError?.call(e, stacktrace: s);
    }
  }

  Future<List<(num, DateTime)>?> getChartExerciseMetics(
    ChartPreferenceType type,
    ExerciseId exerciseId, {
    int limit = 8,
  }) async {
    if (userId case String id) {
      return _service.getExerciseMetics(id, type, exerciseId, limit: limit);
    }

    return null;
  }
}

const _exerciseHistoryLimit = 30;

/// A move of history, or its preview, that the server was never asked for:
/// the session ended, or the app went, while it waited its turn (#917). A
/// preview not answered by the worker's deadline reads so too.
final class MoveNotAsked implements Exception {
  const new();

  @override
  String toString() => 'MoveNotAsked: the session ended before the move was asked for';
}

/// A move of history still out past the worker's deadline (#917): asked
/// once, and never again. [landed] is its answer, the move applied, as it
/// settles: what [Exercises.moveHistory] would have answered or thrown.
final class MoveStillGoing implements Exception {
  final Future<ExerciseMoveReport> landed;

  new(this.landed) {
    landed.ignore();
  }

  @override
  String toString() => 'MoveStillGoing: the move is still out, and applies as it lands';
}

/// A [Exercises._serial] body still out past the worker's deadline:
/// [landing] is its answer as it settles.
final class _StillGoing<T> implements Exception {
  final Future<T?> landing;

  new(this.landing) {
    landing.ignore();
  }

  /// What [landing] throws, reported to [onError]: nobody waits on it.
  void reportTo(void Function(Object error, {StackTrace? stacktrace})? onError) {
    unawaited(
      landing.then<void>(
        (_) {},
        onError: (Object error, StackTrace stacktrace) => onError?.call(error, stacktrace: stacktrace),
      ),
    );
  }
}

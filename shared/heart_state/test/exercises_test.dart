import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/src/exercises.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';
import 'package:provider/provider.dart';

import 'mocks.mocks.dart';
import 'test_utils.dart';
import 'note_service_fake.dart';

import 'package:heart_state/src/remote.dart';
import 'package:heart_state/src/sync_worker.dart';

void main() {
  final remote = MockRemoteExerciseService();
  final local = MockExerciseService();
  final library = MockExerciseLibraryService();
  final catalog = MockLocalCatalogService();
  final preferences = MockRemoteExercisePreferenceService();

  /// What [Exercises] hands `Timers`, keyed by exercise id.
  final notes = NoteStore();
  final access = RemoteAccess();
  final timers = <String, int>{};
  late Exercises sut;

  const stamp = (version: 'run-1', locale: 'en', etag: null);

  Exercises build({
    void Function(dynamic error, {dynamic stacktrace})? onError,
    Duration libraryWait = const Duration(seconds: 30),
  }) {
    return _built(
      Exercises(
        worker: _worker(),
        libraryWait: libraryWait,
        remoteService: remote,
        noteService: notes,
        remote: access,
        service: local,
        libraryService: library,
        catalogService: catalog,
        preferenceService: preferences,
        onError: onError,
        onRestTimer: (exercise, seconds) async => timers[exercise] = seconds,
      ),
    );
  }

  setUp(() {
    reset(local);
    // the server too: a stub one test left would answer for the next
    reset(remote);
    reset(library);
    reset(catalog);
    reset(preferences);
    timers.clear();
    notes.values.clear();
    notes.sent.clear();
    notes.fails = false;
    notes.owing.clear();
    notes.settleFails = false;
    notes
      ..failure = null
      ..hangs = false
      ..gate = null
      ..storeGate = null
      ..readFails = false
      ..storeFails = false
      ..owedFails = false;
    access.account = true;

    when(preferences.getExercisePreferences()).thenAnswer((_) async => <ExercisePreference>[]);

    when(local.getExercises()).thenAnswer((_) async => (null, <Exercise>[]));
    when(local.storeExercises(any)).thenAnswer((_) async {});

    when(remote.getOwnExercises()).thenAnswer((_) async => <Exercise>[]);
    when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);

    // an empty library under a fresh stamp, unless a test says otherwise
    when(library.getLibrary(cached: anyNamed('cached')))
        .thenAnswer((_) async => ((exercises: <Exercise>[], glossary: SearchGlossary.empty()), stamp));
    when(catalog.getCatalogStamp()).thenAnswer((_) async => null);
    when(catalog.getSearchGlossary()).thenAnswer((_) async => null);
    when(catalog.storeCatalog(any, stamp: anyNamed('stamp'), glossary: anyNamed('glossary'))).thenAnswer((_) async {});

    // history/records delegates (we stub empty results)
    when(
      local.getExerciseHistory(any, any, pageSize: anyNamed('pageSize'), anchor: anyNamed('anchor')),
    ).thenAnswer((_) async => <ExerciseAct>[]);
    when(local.getRecord(any, any)).thenAnswer((_) async => null);
    when(local.getRepsHistory(any, any, limit: anyNamed('limit'))).thenAnswer((_) async => <(num, DateTime)>[]);
    when(local.getDistanceHistory(any, any, limit: anyNamed('limit'))).thenAnswer((_) async => <(num, DateTime)>[]);
    when(local.getDurationHistory(any, any, limit: anyNamed('limit'))).thenAnswer((_) async => <(num, DateTime)>[]);
    when(local.getWeightHistory(any, any, limit: anyNamed('limit'))).thenAnswer((_) async => <(num, DateTime)>[]);

    sut = build()..userId = 'u1';
    // the last one a test built: its worker's timers end with it
    addTearDown(() => sut.dispose());
  });

  test('anonymous pin persists, restores, and clears without a remote call', () async {
    access.account = false;
    await sut.setNote('bench', '  Pause  ');
    expect(sut.noteFor('bench'), 'Pause');
    expect(notes.values, {'bench': 'Pause'});
    expect(notes.sent, isEmpty);
    final reopened = build()..userId = 'u1';
    await reopened.init();
    expect(reopened.noteFor('bench'), 'Pause');
    await reopened.setNote('bench', null);
    expect(notes.values, isEmpty);
  });

  test(
    'a pin made with the server out of reach shows at once, stays owed, and goes up with the next send (#917)',
    () async {
      await sut.setNote('bench', 'Original');
      await pumpEventQueue();
      expect(notes.sent, [('bench', 'Original')]);
      expect(notes.owing, isEmpty, reason: 'the server has it');

      notes.fails = true;
      await sut.setNote('bench', 'Changed');
      await pumpEventQueue();
      expect(sut.noteFor('bench'), 'Changed', reason: 'the device has it, offline too');
      expect(notes.owing, {'bench': 'Changed'});
      expect(sut.hasPendingEdits, isTrue);

      notes.fails = false;
      sut.isInitialized = true;
      await sut.sendPendingEdits();
      expect(notes.sent.last, ('bench', 'Changed'));
      expect(notes.owing, isEmpty);
      expect(sut.hasPendingEdits, isFalse);

      await expectLater(sut.setNote('bench', 'x' * 201), throwsArgumentError);
      sut.onSignOut();
      expect(sut.noteFor('bench'), isNull);
    },
  );

  test('two quick changes to a pin reach the server in the order they were made (#917)', () async {
    final held = notes.gate = Completer();
    await sut.setNote('bench', 'First');
    await sut.setNote('bench', 'Second');
    held.complete();
    await pumpEventQueue();

    expect(notes.sent.last, ('bench', 'Second'));
    expect(notes.owing, isEmpty);
  });

  test('a pin changed while the last one was on its way stays owed, even if its own send fails (#917)', () async {
    final sending = notes.gate = Completer();
    await sut.setNote('bench', 'First');
    await pumpEventQueue();
    // the second write's row is in, its count not yet
    final storing = notes.storeGate = Completer();
    final second = sut.setNote('bench', 'Second');
    await pumpEventQueue();
    sending.complete();
    await pumpEventQueue();
    notes.fails = true;
    storing.complete();
    await second;
    await pumpEventQueue();

    expect(notes.owing, {'bench': 'Second'});
  });

  group('a pin answered (#917)', () {
    for (final (shape, error, settled) in [
      ('with no answer', Exception('Connection failed'), false),
      ('a 401 a reauth could not mend', refusedAs({'code': 'unauthorized'}, status: 401), false),
      ('a timeout', TimeoutException('slow'), false),
      ('a 400', refusedAs({'code': 'note_too_long'}), true),
      ('a 404', refusedAs({'code': 'unknown_exercise'}, status: 404), true),
      ('a 413', refusedAs({'code': 'too_large'}, status: 413), true),
    ]) {
      test('$shape is ${settled ? 'let go' : 'kept owed'}', () async {
        notes.failure = error;
        await sut.setNote('bench', 'Pause');
        await pumpEventQueue();
        notes.failure = null;

        expect(notes.owing.containsKey('bench'), !settled);
      });
    }
  });

  test("a pin owed as the account's preferences are read is not taken back by that read (#917)", () async {
    final bench = ex('Bench Press');
    when(library.getLibrary(cached: anyNamed('cached')))
        .thenAnswer((_) async => ((exercises: <Exercise>[bench], glossary: SearchGlossary.empty()), stamp));
    notes.fails = true;
    await sut.setNote(bench.id, 'New');
    await pumpEventQueue();
    notes.fails = false;
    // the read has the older copy; the pin's send goes behind it, one job at
    // a time (docs/owed-writes.md)
    final read = Completer<List<ExercisePreference>>();
    when(preferences.getExercisePreferences()).thenAnswer((_) => read.future);
    final reopened = build()..userId = 'u1';

    final launching = reopened.init();
    await pumpEventQueue();
    read.complete([ExercisePreference(exerciseId: bench.id, note: 'Old')]);
    await launching;
    await reopened.refreshing;

    expect(reopened.noteFor(bench.id), 'New');
  });

  test("a pin set while the account's preferences are read is not taken back by that read (#917)", () async {
    final bench = ex('Bench Press');
    when(library.getLibrary(cached: anyNamed('cached')))
        .thenAnswer((_) async => ((exercises: <Exercise>[bench], glossary: SearchGlossary.empty()), stamp));
    final read = Completer<List<ExercisePreference>>();
    when(preferences.getExercisePreferences()).thenAnswer((_) => read.future);
    final reopened = build()..userId = 'u1';

    final launching = reopened.init();
    await pumpEventQueue();
    // set while the read is out: its send goes behind the read, one job at a
    // time (docs/owed-writes.md), and the read never takes it back
    await reopened.setNote(bench.id, 'New');
    await pumpEventQueue();
    read.complete([ExercisePreference(exerciseId: bench.id, note: 'Old')]);
    await launching;
    await reopened.refreshing;

    expect(reopened.noteFor(bench.id), 'New');
  });

  test("an owed pin goes as it was written, even when the device's pins could not be read (#917)", () async {
    notes.owing['bench'] = 'Mine';
    notes.readFails = true;
    addTearDown(() => notes.readFails = false);
    final reopened = build()..userId = 'u1';

    await reopened.init();
    await reopened.refreshing;
    await pumpEventQueue();

    expect(notes.sent, [('bench', 'Mine')]);
  });

  test("a pin set while the account's preferences are stored is not taken back by them (#917)", () async {
    final bench = ex('Bench Press');
    final press = ex('Overhead Press');
    when(library.getLibrary(cached: anyNamed('cached'))).thenAnswer(
      (_) async => ((exercises: <Exercise>[bench, press], glossary: SearchGlossary.empty()), stamp),
    );
    when(preferences.getExercisePreferences()).thenAnswer(
      (_) async => [
        ExercisePreference(exerciseId: bench.id, note: 'Theirs'),
        ExercisePreference(exerciseId: press.id, note: 'Old'),
      ],
    );
    final reopened = build()..userId = 'u1';
    final storing = Completer<void>();
    notes.storeGate = storing;

    final launching = reopened.init();
    await pumpEventQueue();
    // the read's stores are under way: a pin set now
    notes.storeGate = null;
    await reopened.setNote(press.id, 'New');
    storing.complete();
    await launching;
    await reopened.refreshing;
    await pumpEventQueue();

    expect(reopened.noteFor(press.id), 'New');
  });

  test("a pin refused is the account's again, even when the device couldn't read what it owes (#917)", () async {
    final bench = ex('Bench Press');
    when(library.getLibrary(cached: anyNamed('cached'))).thenAnswer(
      (_) async => ((exercises: <Exercise>[bench], glossary: SearchGlossary.empty()), stamp),
    );
    when(preferences.getExercisePreferences()).thenAnswer(
      (_) async => [ExercisePreference(exerciseId: bench.id, note: 'Theirs')],
    );
    notes.owedFails = true;
    addTearDown(() => notes.owedFails = false);
    final reopened = build()..userId = 'u1';
    await reopened.init();
    await reopened.refreshing;
    await pumpEventQueue();
    notes.failure = refusedAs({'code': 'note_too_long'});

    await reopened.setNote(bench.id, 'Mine');
    await pumpEventQueue();

    expect(reopened.noteFor(bench.id), 'Theirs');
  });

  test('an owed pin is sent once, as written, and a turn behind it sends nothing (#917)', () async {
    notes.owing['bench'] = 'Mine';
    notes.readFails = true;
    addTearDown(() => notes.readFails = false);
    final reopened = build()..userId = 'u1';

    await reopened.init();
    await reopened.refreshing;
    await reopened.sendPendingEdits();
    await pumpEventQueue();

    expect(notes.sent, [('bench', 'Mine')]);
    expect(reopened.noteFor('bench'), 'Mine', reason: "an owed pin is the device's, read or not");
  });

  test('a pin the mirror would not take is not owed, and never sent (#917)', () async {
    notes.storeFails = true;
    await expectLater(sut.setNote('bench', 'Mine'), throwsStateError);
    notes.storeFails = false;

    await sut.sendPendingEdits();
    await pumpEventQueue();

    expect(notes.sent, isEmpty);
    expect(sut.hasPendingEdits, isFalse);
  });

  test("a launch that can't read its owed pins keeps the device's over the account's (#917)", () async {
    final bench = ex('Bench Press');
    when(library.getLibrary(cached: anyNamed('cached')))
        .thenAnswer((_) async => ((exercises: <Exercise>[bench], glossary: SearchGlossary.empty()), stamp));
    notes.values[bench.id] = 'Mine';
    notes.owing[bench.id] = 'Mine';
    notes.owedFails = true;
    when(preferences.getExercisePreferences()).thenAnswer(
      (_) async => [ExercisePreference(exerciseId: bench.id, note: 'Theirs')],
    );
    final reopened = build()..userId = 'u1';

    await reopened.init();
    await reopened.refreshing;
    await pumpEventQueue();

    expect(reopened.noteFor(bench.id), 'Mine');
    expect(notes.owing, {bench.id: 'Mine'}, reason: 'still owed');
  });

  test("a unit set while the account's preferences are read is not taken back by them (#917)", () async {
    final bench = ex('Bench Press');
    when(library.getLibrary(cached: anyNamed('cached')))
        .thenAnswer((_) async => ((exercises: <Exercise>[bench], glossary: SearchGlossary.empty()), stamp));
    final read = Completer<List<ExercisePreference>>();
    when(preferences.getExercisePreferences()).thenAnswer((_) => read.future);
    when(remote.saveUnitPreference(any, any)).thenAnswer((_) async {});
    final reopened = build()..userId = 'u1';

    final launching = reopened.init();
    await pumpEventQueue();
    await reopened.setUnit(bench, .imperial);
    read.complete([ExercisePreference(exerciseId: bench.id, unitSystem: .metric)]);
    await launching;
    await reopened.refreshing;
    await pumpEventQueue();

    expect(reopened.unitFor(bench.id), MeasurementUnit.imperial);
  });

  test('a pin sent behind one that outlived its session is not sent for the next account (#917)', () async {
    final held = Completer<void>();
    notes.gate = held;
    await sut.setNote('bench', 'First');
    await sut.setNote('bench', 'Second');
    sut.userId = 'u2';
    held.complete();
    await pumpEventQueue();

    expect(notes.sent, hasLength(1), reason: "the first account's send, and none for the next");
  });

  test("a pin the server refuses is told once, and the account's copy read back over it (#917)", () async {
    final bench = ex('Bench Press');
    when(library.getLibrary(cached: anyNamed('cached')))
        .thenAnswer((_) async => ((exercises: <Exercise>[bench], glossary: SearchGlossary.empty()), stamp));
    await sut.init();
    await sut.refreshing;
    final told = <ExerciseId>[];
    sut.onNoteRefused = (id) {
      told.add(id);
      return true;
    };
    when(preferences.getExercisePreferences()).thenAnswer(
      (_) async => [ExercisePreference(exerciseId: bench.id, note: 'Theirs')],
    );
    notes.failure = refusedAs({'code': 'note_too_long'});
    addTearDown(() => notes.failure = null);

    await sut.setNote(bench.id, 'Mine');
    await pumpEventQueue();

    expect(told, [bench.id]);
    expect(sut.noteFor(bench.id), 'Theirs');
    expect(notes.owing, isEmpty);
  });

  test("a pin's refusal, waiting to be told, is let go once a newer pin is set (#917)", () async {
    final bench = ex('Bench Press');
    when(library.getLibrary(cached: anyNamed('cached')))
        .thenAnswer((_) async => ((exercises: <Exercise>[bench], glossary: SearchGlossary.empty()), stamp));
    await sut.init();
    await sut.refreshing;
    when(preferences.getExercisePreferences()).thenAnswer(
      (_) async => [ExercisePreference(exerciseId: bench.id, note: 'Theirs')],
    );
    notes.failure = refusedAs({'code': 'note_too_long'});
    addTearDown(() => notes.failure = null);
    // refused with nobody to tell yet
    await sut.setNote(bench.id, 'Mine');
    await pumpEventQueue();
    notes.failure = null;
    await sut.setNote(bench.id, 'Shorter');
    await pumpEventQueue();

    final told = <ExerciseId>[];
    sut.onNoteRefused = (id) {
      told.add(id);
      return true;
    };

    expect(told, isEmpty, reason: "the newer pin is the user's word on it");
  });

  test('owed pins are read even when the marks are not (#917)', () async {
    notes.owing['bench'] = 'Mine';
    notes.values['bench'] = 'Mine';
    final pending = _Pending()..fails = true;
    final reopened = _built(
      Exercises(
        worker: _worker(),
        remoteService: remote,
        noteService: notes,
        remote: access,
        service: local,
        libraryService: library,
        catalogService: catalog,
        preferenceService: preferences,
        pendingService: pending,
      ),
    )..userId = 'u1';

    await reopened.init();
    await reopened.refreshing;
    await pumpEventQueue();

    expect(notes.sent, [('bench', 'Mine')]);
  });

  test("a mirror that can't settle a pin leaves it owed, reported, and the launch goes on (#917)", () async {
    notes.fails = true;
    await sut.setNote('bench', 'Mine');
    await pumpEventQueue();
    notes
      ..fails = false
      ..settleFails = true;
    final errors = <Object?>[];
    final reopened = build(onError: (e, {stacktrace}) => errors.add(e))..userId = 'u1';

    await reopened.init();
    await reopened.refreshing;
    // the pins go behind the launch's read
    await pumpEventQueue();

    expect(errors, [isA<StateError>()]);
    expect(notes.owing, {'bench': 'Mine'});
  });

  test("a pin still owed is not taken back by the account's older copy, and goes up first (#917)", () async {
    final bench = ex('Bench Press');
    when(library.getLibrary(cached: anyNamed('cached')))
        .thenAnswer((_) async => ((exercises: <Exercise>[bench], glossary: SearchGlossary.empty()), stamp));
    notes.fails = true;
    await sut.setNote(bench.id, 'Mine');
    await pumpEventQueue();
    when(preferences.getExercisePreferences()).thenAnswer(
      (_) async => [ExercisePreference(exerciseId: bench.id, note: 'Theirs')],
    );

    // still out of reach: the account's copy is older, and the pin stands
    final reopened = build()..userId = 'u1';
    await reopened.init();
    await reopened.refreshing;
    expect(reopened.noteFor(bench.id), 'Mine');
    expect(notes.values[bench.id], 'Mine');
    expect(notes.owing, {bench.id: 'Mine'});

    // back: it is sent before the account's copy is read
    notes.fails = false;
    final online = build()..userId = 'u1';
    await online.init();
    await online.refreshing;
    await pumpEventQueue();
    expect(notes.sent.last, (bench.id, 'Mine'));
    expect(notes.owing, isEmpty);
  });

  group('Provider helpers', () {
    testWidgets('of(context) returns the provided instance', (tester) async {
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: sut,
          child: Builder(
            builder: (context) {
              final got = Exercises.of(context);
              expect(identical(got, sut), isTrue);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
    });

    testWidgets('watch(context) rebuilds on notifyListeners', (tester) async {
      int builds = 0;
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: sut,
          child: Builder(
            builder: (context) {
              // watch triggers rebuild when sut notifies
              final _ = Exercises.watch(context).isInitialized;
              builds++;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(builds, 1);

      // trigger a notify by selecting an exercise
      final e = ex('Bench Press');
      sut.select(e);
      await tester.pump();
      expect(builds, 2);
    });
  });

  group('init()', () {
    // the API mock lives for the whole file; count from here
    setUp(() => clearInteractions(remote));

    test('starts on the local exercises, then refreshes from the CDN library and the own list (#915)', () async {
      final e1 = ex('Squat');
      final e2 = ex('Deadlift');

      when(
        local.getExercises(userId: anyNamed('userId')),
      ).thenAnswer((_) async => (DateTime(2024, 1, 1), <Exercise>[e1]));
      when(library.getLibrary(cached: anyNamed('cached')))
          .thenAnswer((_) async => ((exercises: <Exercise>[e2], glossary: SearchGlossary.empty()), stamp));

      final probe = ListenerProbe()..attach(sut);
      await sut.init();

      // ready on the device's copy: the chained start-up needn't wait
      expect(sut.isInitialized, isTrue);
      expect(sut.lookup(e1.id), e1);
      expect(probe.notifications, 2); // the local read, then ready

      await sut.refreshing;
      expect(sut.lookup(e2.id), e2);
      expect(probe.notifications, 3); // and the refresh behind it

      verify(local.getExercises(userId: anyNamed('userId'))).called(1);
      verify(catalog.getCatalogStamp()).called(1);
      verify(library.getLibrary(cached: null)).called(1);
      verify(catalog.storeCatalog([e2], stamp: stamp, glossary: anyNamed('glossary'))).called(1);
      verify(remote.getOwnExercises()).called(1);
      // the API's library list is no longer read — the CDN is the catalog
      verifyNever(remote.getExercises());
    });

    test('a held library is ready while the network hangs, and a first launch still waits (#915)', () async {
      final squat = ex('Squat');
      final hanging = Completer<(CatalogLibrary?, CatalogStamp)>();
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (DateTime(2024), [squat]));
      when(library.getLibrary(cached: anyNamed('cached'))).thenAnswer((_) => hanging.future);

      expect(await sut.init(), isTrue);
      expect(sut.isInitialized, isTrue);
      expect(sut.lookup(squat.id), squat);
      // the own list waits behind the library, which hasn't answered
      verifyNever(remote.getOwnExercises());

      hanging.complete((null, stamp));
      await sut.refreshing;
      verify(remote.getOwnExercises()).called(1);
    });

    test('when local is empty, the library still loads, sets initialized and notifies once', () async {
      final e1 = ex('Squat');
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[]));
      when(library.getLibrary(cached: anyNamed('cached')))
          .thenAnswer((_) async => ((exercises: <Exercise>[e1], glossary: SearchGlossary.empty()), stamp));

      final probe = ListenerProbe()..attach(sut);
      await sut.init();

      expect(sut.isInitialized, isTrue);
      expect(sut.lookup(e1.id), e1);
      expect(probe.notifications, 1); // 1 for the sync (none for empty local)

      // a stamp over an empty catalog is not consulted, let alone trusted
      verifyNever(catalog.getCatalogStamp());
      verify(library.getLibrary(cached: null)).called(1);
      verify(catalog.storeCatalog([e1], stamp: stamp, glossary: anyNamed('glossary'))).called(1);
    });

    test('the catalog from the CDN and the customs from the API merge into one map by id', () async {
      final bench = ex('Bench Press');
      final curl = Exercise(name: 'My Curl', category: .dumbbell, target: .arms).copyWith(isMine: true);
      when(library.getLibrary(cached: anyNamed('cached')))
          .thenAnswer((_) async => ((exercises: <Exercise>[bench], glossary: SearchGlossary.empty()), stamp));
      when(remote.getOwnExercises()).thenAnswer((_) async => <Exercise>[curl]);

      await sut.init();

      expect(sut.lookup(bench.id), bench);
      expect(sut.lookup(curl.id), curl);
      expect(sut.hasOwn, isTrue);
      expect(sut.map((each) => each.id).toSet(), {bench.id, curl.id});
      // each half lands in the cache through its own door
      verify(catalog.storeCatalog([bench], stamp: stamp, glossary: anyNamed('glossary'))).called(1);
      verify(local.storeExercises([curl], userId: 'u1')).called(1);
    });

    test("the account's own exercises are stored in one write (#917)", () async {
      final curl = Exercise(name: 'My Curl', category: .dumbbell, target: .arms).copyWith(isMine: true);
      final row = Exercise(name: 'My Row', category: .dumbbell, target: .back).copyWith(isMine: true);
      when(remote.getOwnExercises()).thenAnswer((_) async => <Exercise>[curl, row]);

      await sut.init();

      verify(local.storeExercises(argThat(hasLength(2)), userId: 'u1')).called(1);
      expect(sut.lookup(row.id), row);
    });

    // the server keeps no movement on a custom exercise (#343): its empty one
    // is silence, and the pattern the user gave it on this device stays
    test("a custom's pattern survives the server's copy, which has none", () async {
      Exercise curl(List<String> groups) => Exercise.fromJson({
        'id': 'id-curl',
        'name': 'My Curl',
        'category': 'Dumbbell',
        'target': 'Arms',
        'own': true,
        if (groups.isNotEmpty) 'movement': {'groups': groups},
      });
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer(
        (_) async => (
          null,
          [
            curl(['elbow_flexion']),
          ],
        ),
      );
      when(remote.getOwnExercises()).thenAnswer((_) async => <Exercise>[curl([])]);

      await sut.init();

      expect(sut.lookup('id-curl')?.movement.groups, ['elbow_flexion']);
      final [stored] = verify(local.storeExercises(captureAny, userId: 'u1')).captured.single as List<Exercise>;
      expect(stored.movement.groups, ['elbow_flexion']);
    });

    // nor muscles (#176): the tagging the user picked on the atlas stays, so
    // the muscle map and the pattern lens keep counting the custom's sets
    test("a custom's muscles survive the server's copy, which has none", () async {
      Exercise curl({bool tagged = false}) => Exercise.fromJson({
        'id': 'id-curl',
        'name': 'My Curl',
        'category': 'Dumbbell',
        'target': 'Arms',
        'own': true,
        if (tagged)
          'muscles': {
            'primary': {
              'ids': ['biceps_brachii_caput_longum_l', 'biceps_brachii_caput_longum_r'],
            },
            'secondary': {
              'ids': ['brachialis_l', 'brachialis_r'],
            },
          },
      });
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [curl(tagged: true)]));
      when(remote.getOwnExercises()).thenAnswer((_) async => <Exercise>[curl()]);

      await sut.init();

      expect(sut.lookup('id-curl')?.muscles.primary.ids, [
        'biceps_brachii_caput_longum_l',
        'biceps_brachii_caput_longum_r',
      ]);
      final [stored] = verify(local.storeExercises(captureAny, userId: 'u1')).captured.single as List<Exercise>;
      expect(stored.muscles.secondary?.ids, ['brachialis_l', 'brachialis_r']);
    });

    test("the server's own movement on a custom wins over the device's", () async {
      Exercise curl(String group) => Exercise.fromJson({
        'id': 'id-curl',
        'name': 'My Curl',
        'category': 'Dumbbell',
        'target': 'Arms',
        'own': true,
        'movement': {
          'groups': [group],
        },
      });
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [curl('elbow_flexion')]));
      when(remote.getOwnExercises()).thenAnswer((_) async => <Exercise>[curl('forearm')]);

      await sut.init();

      expect(sut.lookup('id-curl')?.movement.groups, ['forearm']);
    });

    test('a unit preference on an own exercise is mirrored locally', () async {
      final curl = Exercise.fromJson({
        'id': 'id-curl',
        'name': 'My Curl',
        'category': 'Dumbbell',
        'target': 'Arms',
        'own': true,
        'unit_system': 'imperial',
      });
      when(remote.getOwnExercises()).thenAnswer((_) async => <Exercise>[curl]);

      await sut.init();

      expect(sut.unitFor(curl.id), MeasurementUnit.imperial);
      verify(local.setExerciseUnit(exerciseName: curl.id, userId: 'u1', unit: MeasurementUnit.imperial)).called(1);
    });

    // The catalog comes from the CDN, which knows nothing about accounts: a
    // preference set on a library exercise rides no list the app reads, and
    // without this read it would not survive a reinstall or reach a second
    // device.
    test('a preference on a library exercise is mirrored locally', () async {
      final bench = ex('Bench Press');
      when(library.getLibrary(cached: anyNamed('cached')))
          .thenAnswer((_) async => ((exercises: <Exercise>[bench], glossary: SearchGlossary.empty()), stamp));
      when(preferences.getExercisePreferences()).thenAnswer(
        (_) async => [ExercisePreference(exerciseId: bench.id, unitSystem: .imperial)],
      );

      await sut.init();

      expect(sut.unitFor(bench.id), MeasurementUnit.imperial);
      verify(local.setExerciseUnit(exerciseName: bench.id, userId: 'u1', unit: MeasurementUnit.imperial)).called(1);
    });

    test('note-only preferences restore and cancelled pins clear the cache', () async {
      final bench = ex('Bench Press');
      when(library.getLibrary(cached: anyNamed('cached')))
          .thenAnswer((_) async => ((exercises: <Exercise>[bench], glossary: SearchGlossary.empty()), stamp));
      when(preferences.getExercisePreferences()).thenAnswer(
        (_) async => [ExercisePreference(exerciseId: bench.id, note: 'Pause')],
      );
      await sut.init();
      await sut.refreshing;
      expect(sut.noteFor(bench.id), 'Pause');
      expect(notes.values[bench.id], 'Pause');
      when(preferences.getExercisePreferences()).thenAnswer((_) async => []);
      await sut.init();
      await sut.refreshing;
      expect(sut.noteFor(bench.id), isNull);
      expect(notes.values, isEmpty);
    });

    test("the account's own exercises failing to read costs the preferences nothing (#681)", () async {
      final bench = ex('Bench Press');
      when(library.getLibrary(cached: anyNamed('cached')))
          .thenAnswer((_) async => ((exercises: <Exercise>[bench], glossary: SearchGlossary.empty()), stamp));
      when(remote.getOwnExercises()).thenThrow(const ServerFailed());
      when(preferences.getExercisePreferences()).thenAnswer(
        (_) async => [ExercisePreference(exerciseId: bench.id, unitSystem: .imperial)],
      );

      await sut.init();

      expect(sut.unitFor(bench.id), MeasurementUnit.imperial);
    });

    test('a preference read that fails keeps every note, rather than reading as none (#681)', () async {
      final bench = ex('Bench Press');
      when(library.getLibrary(cached: anyNamed('cached')))
          .thenAnswer((_) async => ((exercises: <Exercise>[bench], glossary: SearchGlossary.empty()), stamp));
      when(preferences.getExercisePreferences()).thenAnswer(
        (_) async => [ExercisePreference(exerciseId: bench.id, note: 'Pause')],
      );
      await sut.init();

      // a 5xx, a throttle, a 2xx it could not read: heart_api throws them all
      for (final failure in [
        const ServerFailed(),
        refusedAs({'code': 'rate_limited'}, status: 429),
        const FormatException('an answer this build cannot read'),
      ]) {
        when(preferences.getExercisePreferences()).thenThrow(failure);
        await sut.init();
        expect(sut.noteFor(bench.id), 'Pause');
        expect(notes.values[bench.id], 'Pause');
      }
    });

    test('a catalog gap preserves a cached pin until its exercise can be reconciled', () async {
      final bench = ex('Bench Press');
      notes.values[bench.id] = 'Pause';
      await sut.init();
      expect(sut.noteFor(bench.id), 'Pause');
      expect(notes.values[bench.id], 'Pause');

      when(library.getLibrary(cached: anyNamed('cached')))
          .thenAnswer((_) async => ((exercises: <Exercise>[bench], glossary: SearchGlossary.empty()), stamp));
      await sut.init();
      expect(sut.noteFor(bench.id), isNull);
      expect(notes.values, isEmpty);
    });

    test('a rest timer goes to Timers rather than a store of its own', () async {
      final bench = ex('Bench Press');
      when(library.getLibrary(cached: anyNamed('cached')))
          .thenAnswer((_) async => ((exercises: <Exercise>[bench], glossary: SearchGlossary.empty()), stamp));
      when(preferences.getExercisePreferences()).thenAnswer(
        (_) async => [ExercisePreference(exerciseId: bench.id, restTimer: 90)],
      );

      await sut.init();

      expect(timers, {bench.id: 90});
      expect(sut.unitFor(bench.id), isNull);
    });

    // the account is the source of truth for a signed-in device; what an
    // anonymous session set offline is the upsync's problem, not this read's
    test('the server overrides what the local mirror holds', () async {
      final bench = ex('Bench Press');
      when(library.getLibrary(cached: anyNamed('cached')))
          .thenAnswer((_) async => ((exercises: <Exercise>[bench], glossary: SearchGlossary.empty()), stamp));
      when(local.getExerciseUnits('u1')).thenAnswer((_) async => {bench.id: MeasurementUnit.metric});
      when(preferences.getExercisePreferences()).thenAnswer(
        (_) async => [ExercisePreference(exerciseId: bench.id, unitSystem: .imperial)],
      );

      await sut.init();

      expect(sut.unitFor(bench.id), MeasurementUnit.imperial);
    });

    // both local stores key their rows by a foreign key onto `exercises.id`
    test('a preference on an exercise the device does not hold is dropped', () async {
      when(preferences.getExercisePreferences()).thenAnswer(
        (_) async => [ExercisePreference(exerciseId: 'unpublished', unitSystem: .metric, restTimer: 60)],
      );

      await sut.init();

      expect(sut.unitFor('unpublished'), isNull);
      expect(timers, isEmpty);
      verifyNever(
        local.setExerciseUnit(
          exerciseName: anyNamed('exerciseName'),
          userId: anyNamed('userId'),
          unit: anyNamed('unit'),
        ),
      );
    });

    // the catalog is what the rest of start-up is chained behind; a preference
    // is not, so it must not be able to stop it
    test('a failed preference read is reported, and the catalog still stands', () async {
      Object? err;
      sut = build(onError: (e, {stacktrace}) => err = e)..userId = 'u1';
      when(library.getLibrary(cached: anyNamed('cached')))
          .thenAnswer((_) async => ((exercises: <Exercise>[ex('Squat')], glossary: SearchGlossary.empty()), stamp));
      when(preferences.getExercisePreferences()).thenThrow(Exception('preferences down'));

      expect(await sut.init(), isTrue);

      expect(sut.isInitialized, isTrue);
      expect(sut.map((each) => each.name), ['Squat']);
      expect(err, isNotNull);
    });

    test('with no user keyed in there is nobody to hold preferences, and none are asked for', () async {
      sut = build()..userId = null;

      await sut.init();

      verifyNever(preferences.getExercisePreferences());
    });

    test('a CDN failure with a warm cache is survivable', () async {
      final e1 = ex('Squat');
      Object? err;
      sut = build(onError: (e, {stacktrace}) => err = e);
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (DateTime(2024), <Exercise>[e1]));
      when(library.getLibrary(cached: anyNamed('cached'))).thenThrow(Exception('cdn down'));

      expect(await sut.init(), isTrue);
      await sut.refreshing;

      expect(sut.isInitialized, isTrue);
      expect(sut.lookup(e1.id), e1);
      expect(err, isNotNull);
    });

    test('a CDN failure with a cold cache surfaces the error path', () async {
      Object? err;
      sut = build(onError: (e, {stacktrace}) => err = e);
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[]));
      when(library.getLibrary(cached: anyNamed('cached'))).thenThrow(Exception('cdn down'));

      expect(await sut.init(), isFalse);

      expect(sut.isInitialized, isFalse);
      expect(sut, isEmpty);
      expect(err, isNotNull);
    });

    test("a CDN failure does not cost the user's own exercises their sync", () async {
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[]));
      when(library.getLibrary(cached: anyNamed('cached'))).thenThrow(Exception('cdn down'));
      when(remote.getOwnExercises()).thenAnswer((_) async => [ex('My Carry').copyWith(isMine: true)]);

      // their own exercises alone are not a catalog the rest of start-up can
      // write against, so init still answers false
      expect(await sut.init(), isFalse);

      verify(remote.getOwnExercises()).called(1);
      expect(sut.map((each) => each.name), contains('My Carry'));
    });

    test('a local read that fails does not keep the CDN from refreshing the catalog', () async {
      when(local.getExercises(userId: anyNamed('userId'))).thenThrow(StateError('unreadable'));
      when(library.getLibrary(cached: anyNamed('cached'))).thenAnswer(
        (_) async => ((exercises: [ex('Squat')], glossary: SearchGlossary.empty()), stamp),
      );

      expect(await sut.init(), isTrue);

      expect(sut.map((each) => each.name), contains('Squat'));
    });

    test('a current library is not re-stored; a moved stamp is', () async {
      const moved = (version: 'run-2', locale: 'en', etag: null);
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (DateTime(2024), [ex('Squat')]));
      when(catalog.getCatalogStamp()).thenAnswer((_) async => stamp);
      when(library.getLibrary(cached: stamp)).thenAnswer((_) async => (null, stamp));

      await sut.init(locale: 'en');
      await sut.refreshing;

      verifyNever(catalog.storeCatalog(any, stamp: anyNamed('stamp'), glossary: anyNamed('glossary')));

      when(library.getLibrary(cached: stamp)).thenAnswer((_) async => (null, moved));
      await sut.onLocaleChanged('en-CA');

      verify(catalog.storeCatalog(<Exercise>[], stamp: moved, glossary: anyNamed('glossary'))).called(1);
    });

    test('a cache holding only customs does not vouch for a library', () async {
      final mine = ex('My Thing').copyWith(isMine: true);
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (DateTime(2024), [mine]));
      when(catalog.getCatalogStamp()).thenAnswer((_) async => stamp);

      await sut.init();

      verifyNever(catalog.getCatalogStamp());
      verify(library.getLibrary(cached: null)).called(1);
    });

    // #612: a stamp passes every comparison the manifest makes, so rows that
    // disagree with it would never be replaced
    test('a Russian stamp over English rows is not trusted, and is reported', () async {
      const inRussian = (version: 'run-1', locale: 'ru', etag: '"abc"');
      final errors = <Object?>[];
      sut = build(onError: (e, {stacktrace}) => errors.add(e))..userId = 'u1';
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (DateTime(2024), [ex('Squat')]));
      when(catalog.getCatalogStamp()).thenAnswer((_) async => inRussian);

      await sut.init(locale: 'ru-RU');
      await sut.refreshing;

      verify(library.getLibrary(cached: null)).called(1);
      expect(errors, [
        isA<CatalogLanguageMismatch>()
            .having((e) => e.stamped, 'stamped', 'ru')
            .having((e) => e.device, 'device', 'ru-RU'),
      ]);
    });

    test('a Russian stamp over Russian rows is trusted', () async {
      const inRussian = (version: 'run-1', locale: 'ru', etag: '"abc"');
      final errors = <Object?>[];
      sut = build(onError: (e, {stacktrace}) => errors.add(e))..userId = 'u1';
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer(
        (_) async => (DateTime(2024), [ex('Squat'), ex('Приседания (штанга)')]),
      );
      when(catalog.getCatalogStamp()).thenAnswer((_) async => inRussian);
      when(library.getLibrary(cached: inRussian)).thenAnswer((_) async => (null, inRussian));

      await sut.init(locale: 'ru-RU');
      await sut.refreshing;

      verify(library.getLibrary(cached: inRussian)).called(1);
      expect(errors, isEmpty);
    });

    test('routes errors to onError and does not throw', () async {
      Object? err;
      sut = build(onError: (e, {stacktrace}) => err = e);
      when(local.getExercises()).thenThrow(Exception('boom'));

      await sut.init();

      expect(err, isNotNull);
    });
  });

  group('onLocaleChanged()', () {
    // The library is published per locale; `id` is the identity that survives
    // it. A locale change must overwrite display copy in place, never fork
    // the entry.
    test('re-fetches the library and overwrites display copy under the same identity', () async {
      final en = ex('Bench Press');
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[]));
      when(library.getLibrary(cached: anyNamed('cached')))
          .thenAnswer((_) async => ((exercises: <Exercise>[en], glossary: SearchGlossary.empty()), stamp));
      await sut.init(locale: 'en');
      expect(sut.lookup(en.id)?.name, 'Bench Press');
      clearInteractions(remote);

      final ru = Exercise.fromJson({
        'id': en.id,
        'name': 'Жим лёжа',
        'category': 'Weighted Body Weight',
        'target': 'Chest',
      });
      const inRussian = (version: 'run-1', locale: 'ru', etag: null);
      when(library.getLibrary(cached: anyNamed('cached')))
          .thenAnswer((_) async => ((exercises: <Exercise>[ru], glossary: SearchGlossary.empty()), inRussian));

      await sut.onLocaleChanged('ru');

      expect(sut.lookup(en.id)?.name, 'Жим лёжа');
      expect(sut.where((each) => each.id == en.id), hasLength(1));
      verify(catalog.storeCatalog([ru], stamp: inRussian, glossary: anyNamed('glossary'))).called(1);
      // customs are not localized, so the API has no part in this
      verifyNever(remote.getOwnExercises());
    });

    test('the same tag again is a no-op', () async {
      final en = ex('Bench Press');
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[]));
      when(library.getLibrary(cached: anyNamed('cached')))
          .thenAnswer((_) async => ((exercises: <Exercise>[en], glossary: SearchGlossary.empty()), stamp));
      await sut.init(locale: 'en');

      // were a fetch to happen, this copy would show up
      when(library.getLibrary(cached: anyNamed('cached'))).thenAnswer(
        (_) async => (
          (
            exercises: <Exercise>[
              Exercise.fromJson({
                'id': en.id,
                'name': 'Жим лёжа',
                'category': 'Weighted Body Weight',
                'target': 'Chest',
              }),
            ],
            glossary: SearchGlossary.empty(),
          ),
          stamp,
        ),
      );

      await sut.onLocaleChanged('en');

      expect(sut.lookup(en.id)?.name, 'Bench Press');
    });

    test('a fetch that fails keeps the old tag, so the same change tries again', () async {
      await sut.init(locale: 'en');
      when(library.getLibrary(cached: anyNamed('cached'))).thenThrow(Exception('offline'));

      await sut.onLocaleChanged('ru');

      when(library.getLibrary(cached: anyNamed('cached')))
          .thenAnswer((_) async => ((exercises: <Exercise>[], glossary: SearchGlossary.empty()), stamp));
      clearInteractions(library);
      await sut.onLocaleChanged('ru');

      verify(library.getLibrary(cached: anyNamed('cached'))).called(1);
    });

    test('a change before init is only recorded — init fetches under the new header anyway', () async {
      await sut.onLocaleChanged('ru');

      expect(sut.isInitialized, isFalse);
      expect(sut, isEmpty);
    });
  });

  group('search()', () {
    test('matches words in name ignoring order/case', () async {
      final e = ex('Incline Bench Press');
      when(
        local.getExercises(userId: anyNamed('userId')),
      ).thenAnswer((_) async => (null, <Exercise>[e]));
      await sut.init();

      expect(sut.search('bench').toList(), contains(e));
      expect(sut.search('incline press').toList(), contains(e));
      expect(sut.search('  PRESS  ').toList(), contains(e));
      expect(sut.search('squat').toList(), isEmpty);
    });

    test('applies filters when filters=true', () async {
      final a = ex('Bench Press');
      final b = Exercise.fromJson({
        'id': 'id-treadmill',
        'name': 'Treadmill',
        'category': 'Cardio',
        'target': 'Cardio',
        'asset': null,
        'thumbnail': null,
        'instructions': null,
      });

      when(
        local.getExercises(userId: anyNamed('userId')),
      ).thenAnswer(
        (_) async => (null, <Exercise>[a, b]),
      );
      await sut.init();

      sut.addFilter(Category.weightedBodyWeight);
      sut.addFilter(Target.chest);

      final filtered = sut.search('press', filters: true).toList();
      expect(filtered, [a]);

      // without filters flag, both would match by name query (if query matches)
      final all = sut.search('press', filters: false).toList();
      expect(all, [a]);
    });
  });

  test('showing only one filter is asked for; a filter set in the picker, or none left, is not (#711)', () {
    var notified = 0;
    sut.addListener(() => notified++);
    sut.addFilter(Category.barbell);
    expect(sut.filtersAskedFor, isFalse);

    sut.showOnly(const PatternFilter('horizontal_press'));
    expect(sut.filters, [const PatternFilter('horizontal_press')]);
    expect(sut.filtersAskedFor, isTrue);
    expect(notified, 2);

    sut.addFilter(Target.chest);
    expect(sut.filtersAskedFor, isFalse);

    sut.showOnly(Target.legs);
    sut.removeFilter(Target.legs);
    expect(sut.filtersAskedFor, isFalse);

    sut.showOnly(Target.legs);
    sut.clearFilters();
    expect(sut.filtersAskedFor, isFalse);
  });

  group('search() ranking (#135)', () {
    Exercise lift(String name, {String? key, List<String>? aliases, String category = 'Barbell'}) {
      return Exercise.fromJson({
        'id': 'id-${name.toLowerCase().replaceAll(RegExp(r'[^a-z]+'), '-')}',
        'key': ?key,
        'name': name,
        'category': category,
        'target': 'Chest',
        'aliases': ?aliases,
      });
    }

    final barbell = lift('Bench Press (Barbell)', key: 'bench-press-barbell');
    final dumbbell = lift('Bench Press (Dumbbell)', key: 'bench-press-dumbbell', category: 'Dumbbell');
    final incline = lift('Incline Bench Press (Dumbbell)', key: 'incline-bench-press-dumbbell', category: 'Dumbbell');
    final overhead = lift('Overhead Press (Barbell)', key: 'overhead-press-barbell', aliases: ['ohp']);

    Future<void> serve(List<Exercise> exercises, {Map<String, dynamic> glossary = const {}}) async {
      when(library.getLibrary(cached: anyNamed('cached'))).thenAnswer(
        (_) async => ((exercises: exercises, glossary: SearchGlossary.fromJson(glossary)), stamp),
      );
      await sut.init();
    }

    test('a recent exercise leads its own tier and never jumps a better match', () async {
      await serve([barbell, dumbbell, incline]);
      final done = {incline.id: DateTime(2026, 10, 3), dumbbell.id: DateTime(2026, 9, 1)};

      // both Bench Press names start with the query and lead; the dumbbell
      // was done, so it leads the two. The incline matches only by word and
      // stays behind them however recent it is.
      expect(sut.search('bench', lastDone: done.get), [dumbbell, barbell, incline]);
      // without recency, the library's own order
      expect(sut.search('bench'), [barbell, dumbbell, incline]);
    });

    test('an empty query ranks by recency alone, never-done in library order after', () async {
      await serve([barbell, dumbbell, incline]);
      final done = {incline.id: DateTime(2026, 10, 3)};

      expect(sut.search('', lastDone: done.get), [incline, barbell, dumbbell]);
    });

    test('aliases and the glossary come with the library, typos match last', () async {
      await serve(
        [barbell, incline, overhead],
        glossary: {
          'db': {
            'words': ['dumbbell'],
          },
        },
      );

      expect(sut.search('ohp'), [overhead]);
      expect(sut.search('db incline'), [incline]);
      expect(sut.search('benhc'), [barbell, incline]);
      verify(
        catalog.storeCatalog(
          any,
          stamp: stamp,
          glossary: argThat(isNotNull, named: 'glossary'),
        ),
      ).called(1);
    });

    test('offline, the glossary stored with the catalog still applies', () async {
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[incline]));
      when(catalog.getSearchGlossary()).thenAnswer(
        (_) async => SearchGlossary.fromJson({
          'db': {
            'words': ['dumbbell'],
          },
        }),
      );
      when(library.getLibrary(cached: anyNamed('cached'))).thenThrow(const SocketLikeFailure());

      await sut.init();

      expect(sut.search('db'), [incline]);
    });

    test('recent() is the newest few, done ones only, under the same filters', () async {
      await serve([barbell, dumbbell, incline, overhead]);
      final done = {
        barbell.id: DateTime(2026, 9, 1),
        dumbbell.id: DateTime(2026, 9, 20),
        overhead.id: DateTime(2026, 10, 1),
      };

      expect(sut.recent(done.get), [overhead, dumbbell, barbell]);
      expect(sut.recent(done.get, limit: 2), [overhead, dumbbell]);

      sut.addFilter(Category.dumbbell);
      expect(sut.recent(done.get, filters: true), [dumbbell]);
    });
  });

  group('search() ownership filter (isMine)', () {
    test(
      'when isMine=false (default), returns both own and non-own (if they match query)',
      () async {
        final own = Exercise(
          name: 'Bench Press',
          category: Category.barbell,
          target: Target.chest,
        ).copyWith(isMine: true);
        final publicEx = Exercise(name: 'Bench Press Wide', category: Category.barbell, target: Target.chest);
        when(
          local.getExercises(
            userId: anyNamed('userId'),
          ),
        ).thenAnswer(
          (_) async => (null, <Exercise>[own, publicEx]),
        );
        await sut.init();

        final result = sut.search('bench').toList();
        expect(result, containsAll([own, publicEx]));
      },
    );

    test('when isMine=true, returns only exercises where isMine == true', () async {
      final own = Exercise(
        name: 'Bench Press',
        category: Category.barbell,
        target: Target.chest,
      ).copyWith(isMine: true);
      final publicEx = Exercise(name: 'Bench Press Wide', category: Category.barbell, target: Target.chest);
      when(
        local.getExercises(
          userId: anyNamed('userId'),
        ),
      ).thenAnswer(
        (_) async => (
          null,
          <Exercise>[own, publicEx],
        ),
      );
      await sut.init();

      final result = sut.search('bench', isMine: true).toList();
      expect(result, [own]);
    });

    test('isMine=true still respects query and filters', () async {
      final ownChest = Exercise(
        name: 'Bench Press',
        category: Category.barbell,
        target: Target.chest,
      ).copyWith(isMine: true);
      final ownBack = Exercise(name: 'Row', category: Category.barbell, target: Target.back).copyWith(isMine: true);
      final publicChest = Exercise(name: 'Incline Bench Press', category: Category.barbell, target: Target.chest);

      when(
        local.getExercises(
          userId: anyNamed('userId'),
        ),
      ).thenAnswer(
        (_) async => (
          null,
          <Exercise>[ownChest, ownBack, publicChest],
        ),
      );
      await sut.init();

      // query narrows to "bench"
      final q = sut.search('bench', isMine: true).toList();
      expect(q, [ownChest], reason: 'Only own + matching query');

      // with filters=true, also enforce category/target filters
      sut.clearFilters();
      sut.addFilter(Category.barbell);
      sut.addFilter(Target.chest);

      final qf = sut.search('bench', filters: true, isMine: true).toList();
      expect(qf, [ownChest]);

      // if filters exclude chest, nothing should pass even if own
      sut.clearFilters();
      sut.addFilter(Target.back);
      final excluded = sut.search('bench', filters: true, isMine: true).toList();
      expect(excluded, isEmpty);
    });

    test('archived are excluded regardless of isMine', () async {
      final ownArchived = Exercise(
        name: 'Bench Press',
        category: Category.barbell,
        target: Target.chest,
      ).copyWith(isMine: true, isArchived: true);

      final ownActive = Exercise(
        name: 'Bench Press Narrow',
        category: Category.barbell,
        target: Target.chest,
      ).copyWith(isMine: true);

      when(
        local.getExercises(
          userId: anyNamed('userId'),
        ),
      ).thenAnswer(
        (_) async => (
          null,
          <Exercise>[ownArchived, ownActive],
        ),
      );

      await sut.init();

      final result = sut.search('bench', isMine: true).toList();
      expect(result, [ownActive]);
    });

    test('isMine=true with empty query still filters by ownership', () async {
      final own = Exercise(name: 'A', category: Category.cardio, target: Target.cardio).copyWith(isMine: true);
      final publicEx = Exercise(name: 'B', category: Category.cardio, target: Target.cardio);
      when(
        local.getExercises(
          userId: anyNamed('userId'),
        ),
      ).thenAnswer(
        (_) async => (null, <Exercise>[own, publicEx]),
      );
      await sut.init();

      final result = sut.search('', isMine: true).toList();
      expect(result, [own]);
    });
  });

  group('selection', () {
    test('select/deselect/unselectAll with notifications and hasSelected', () async {
      final probe = ListenerProbe()..attach(sut);
      final e1 = ex('Curl');
      final e2 = ex('Row');

      sut.select(e1);
      sut.select(e2);
      expect(probe.notifications, 2);
      expect(sut.hasSelected(e1), isTrue);
      expect(sut.selected.toSet(), {e1, e2});

      sut.deselect(e1);
      expect(probe.notifications, 3);
      expect(sut.hasSelected(e1), isFalse);

      sut.unselectAll();
      expect(probe.notifications, 4);
      expect(sut.selected, isEmpty);
    });
  });

  group('filters', () {
    test('add/remove/clear and categories/targets views', () async {
      final probe = ListenerProbe()..attach(sut);
      sut.addFilter(Category.dumbbell);
      sut.addFilter(Target.arms);
      expect(probe.notifications, 2);

      expect(sut.filters.toSet(), {Category.dumbbell, Target.arms});
      expect(sut.categories.toList(), [Category.dumbbell]);
      expect(sut.targets.toList(), [Target.arms]);

      sut.removeFilter(Target.arms);
      expect(probe.notifications, 3);
      expect(sut.targets, isEmpty);

      sut.clearFilters();
      expect(probe.notifications, 4);
      expect(sut.filters, isEmpty);
    });
  });

  group('delegations with userId', () {
    test('history and records delegate to service when userId is set', () async {
      final e = ex('Bench');

      await sut.getExerciseHistory(e, pageSize: 20, anchor: 'a1');
      verify(local.getExerciseHistory('u1', e, pageSize: 20, anchor: 'a1')).called(1);

      await sut.getExerciseRecords(e);
      verify(local.getRecord('u1', e)).called(1);

      await sut.getRepsHistory(e);
      verify(local.getRepsHistory('u1', e, limit: 30)).called(1);

      await sut.getDistanceHistory(e);
      verify(local.getDistanceHistory('u1', e, limit: 30)).called(1);

      await sut.getDurationHistory(e);
      verify(local.getDurationHistory('u1', e, limit: 30)).called(1);

      await sut.getWeightHistory(e);
      verify(local.getWeightHistory('u1', e, limit: 30)).called(1);
    });

    test('returns empty/null when userId is null', () async {
      sut.userId = null;
      final e = ex('Bench');

      final hist = await sut.getExerciseHistory(e);
      expect(hist, isEmpty);
      final rec = await sut.getExerciseRecords(e);
      expect(rec, isNull);
      expect(await sut.getRepsHistory(e), isNull);
      expect(await sut.getDistanceHistory(e), isNull);
      expect(await sut.getDurationHistory(e), isNull);
      expect(await sut.getWeightHistory(e), isNull);
      expect(await sut.getChartExerciseMetics(ChartPreferenceType.totalVolume, 'Bench'), isNull);

      verifyZeroInteractions(local);
    });

    test('getChartExerciseMetics delegates to service when userId is set', () async {
      final metrics = <(num, DateTime)>[(100.0, DateTime(2024, 1, 1))];
      when(
        local.getExerciseMetics('u1', ChartPreferenceType.totalVolume, 'Bench', limit: 8),
      ).thenAnswer((_) async => metrics);

      final result = await sut.getChartExerciseMetics(ChartPreferenceType.totalVolume, 'Bench');

      expect(result, metrics);
      verify(local.getExerciseMetics('u1', ChartPreferenceType.totalVolume, 'Bench', limit: 8)).called(1);
    });
  });

  group('an exercise made with the server out of reach (#917)', () {
    late _Pending pending;
    late _MoveFake moves;
    late List<Object> errors;
    final mine = Exercise.fromJson({
      'id': 'own-9',
      'name': 'Cable Fly',
      'category': 'Machine',
      'target': 'Chest',
      'own': 1,
    });
    final offline = Exception('Connection failed');

    setUp(() {
      pending = _Pending();
      moves = _MoveFake();
      errors = [];
      sut =
          _built(
              Exercises(
                worker: _worker(),
                onError: (e, {stacktrace}) => errors.add(e as Object),
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
                moveService: moves,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      clearInteractions(remote);
    });

    Exercises slow(FakeAsync async) =>
        _built(
            Exercises(
              worker: _worker(backoff: const [Duration(seconds: 1)], clock: () => async.elapsed),
              onError: (_, {stacktrace}) {},
              remoteService: remote,
              // its own: the skips counted this launch are this test's
              remote: testAccess(),
              service: local,
              libraryService: library,
              catalogService: catalog,
              preferenceService: preferences,
              pendingService: pending,
              noteService: notes,
            ),
          )
          ..userId = 'u1'
          ..isInitialized = true;

    test("a create this build can't send is parked for the next resume, never tried again behind (#917)", () {
      fakeAsync((async) {
        final sut = slow(async);
        var tries = 0;
        when(remote.makeExercise(any)).thenAnswer((_) async {
          tries++;
          throw const FormatException('unreadable');
        });

        unawaited(sut.makeExercise(mine));
        async.elapse(const Duration(seconds: 10));

        expect(tries, 1);
        expect(pending.marked['u1'], {mine.id: PendingExerciseEdit.created}, reason: 'owed still');
        sut.dispose();
      });
    });

    test("a pin this build can't send is parked for the next resume, never tried again behind (#917)", () {
      fakeAsync((async) {
        final sut = slow(async);
        notes
          ..failure = const FormatException('unreadable')
          ..tried = 0;
        final counting = notes.sent.length;

        unawaited(sut.setNote('bench', 'Pause'));
        async.elapse(const Duration(seconds: 10));

        expect(notes.tried, 1);
        expect(notes.owing, {'bench': 'Pause'}, reason: 'owed still');
        expect(notes.sent, hasLength(counting));
        sut.dispose();
      });
    });

    test("a unit this build can't send is parked for the next resume, never tried again behind (#917)", () {
      fakeAsync((async) {
        final sut = slow(async);
        when(local.getExerciseUnits('u1')).thenAnswer((_) async => {});
        // the units read: what the device holds of them is known
        unawaited(sut.init());
        async.elapse(const Duration(seconds: 1));
        when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
        unawaited(sut.makeExercise(mine));
        async.elapse(const Duration(seconds: 1));
        var tries = 0;
        when(remote.saveUnitPreference(any, any)).thenAnswer((_) async {
          tries++;
          throw const FormatException('unreadable');
        });

        // on the server: its unit goes on its own, this build's to fail
        unawaited(sut.setUnit(mine, .imperial));
        async.elapse(const Duration(seconds: 30));

        expect(tries, 1);
        sut.dispose();
      });
    });

    test('shows at once, stays owed, and goes up before the next list is read', () async {
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();

      expect(sut.lookup(mine.id)?.name, 'Cable Fly');
      expect(pending.marked['u1'], {mine.id: PendingExerciseEdit.created});
      expect(errors, isEmpty, reason: 'offline is no fault');

      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      await sut.sendPendingEdits();

      expect(pending.marked['u1'], isEmpty);
      // made, asked for again (a wake while its first try was out: tried
      // again), then the resume's
      verify(remote.makeExercise(argThat(predicate<Exercise>((each) => each.id == mine.id)))).called(3);
      expect(sut.lookup(mine.id), isNotNull);
    });

    test('an edit made before the server has it goes with the create', () async {
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.editExercise(mine.renamed('Low Cable Fly'));
      await _settled(sut);
      await sut.sendOwedCreates();

      expect(pending.marked['u1'], {mine.id: PendingExerciseEdit.created}, reason: 'still the create it was');
      verifyNever(remote.editExercise(any));

      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.sendOwedCreates();

      final sent = verify(remote.makeExercise(captureAny)).captured.last as Exercise;
      expect(sent.name, 'Low Cable Fly');
      expect(pending.marked['u1'], isEmpty);
    });

    test('a create whose name the account already has is renamed with the next free number, sent again, and told once (#917)', () async {
      final theirs = Exercise.fromJson({...mine.toMap(), 'id': 'own-elsewhere'});
      // the account has 'Cable Fly' and 'Cable Fly (2)' already
      when(remote.makeExercise(any)).thenAnswer((i) async {
        final sent = i.positionalArguments.first as Exercise;
        return switch (sent.name) {
          'Cable Fly' || 'Cable Fly (2)' => Exercise.fromJson({...theirs.toMap(), 'name': sent.name}),
          _ => sent,
        };
      });
      final told = <(String, String)>[];
      sut
        ..numbered = ((name, number) => '$name ($number)')
        ..onCreateRenamed = (exercise, {required from}) {
          told.add((from, exercise.name));
          return true;
        };

      await sut.makeExercise(mine);
      await sut.sendOwedCreates();

      expect(sut.lookup(mine.id)?.name, 'Cable Fly (3)');
      expect(pending.marked['u1'], isEmpty, reason: 'the server has it now');
      expect(told, [('Cable Fly', 'Cable Fly (3)')]);
      expect(await sut.sendOwedCreates([mine.id]), isTrue);
    });

    test('numbered, then refused: what holds it reads the number, told once it lands (#917)', () async {
      final theirs = Exercise.fromJson({...mine.toMap(), 'id': 'own-elsewhere'});
      when(remote.makeExercise(any)).thenAnswer((i) async {
        final sent = i.positionalArguments.first as Exercise;
        if (sent.name == 'Cable Fly') return theirs;
        throw refusedAs({'code': 'invalid_category'});
      });
      final told = <(String, String)>[];
      final reread = <ExerciseId>{};
      sut
        ..numbered = ((name, number) => '$name ($number)')
        ..onCreateRenamed = ((exercise, {required from}) {
          told.add((from, exercise.name));
          return true;
        })
        ..onOwnRenamed = reread.addAll;

      await sut.makeExercise(mine);
      await sut.sendOwedCreates();

      expect(told, isEmpty, reason: 'no history to move onto the other yet');
      expect(reread, {mine.id});
      expect(pending.marked['u1'], {mine.id: PendingExerciseEdit.refused});
    });

    test(
      'a create this build cannot send is skipped, the pass goes on, and the third launch refuses it (#917)',
      () async {
        final kept = _Tries();
        final other = Exercise.fromJson({...mine.toMap(), 'id': 'own-10', 'name': 'Sled Push'});
        when(remote.makeExercise(any)).thenThrow(offline);
        await sut.makeExercise(mine);
        await sut.sendOwedCreates();
        await sut.makeExercise(other);
        await sut.sendOwedCreates();
        final refused = <ExerciseId>[];
        Exercises launch() =>
            _built(
                Exercises(
                  worker: _worker(),
                  remoteService: remote,
                  remote: RemoteAccess(tries: kept),
                  service: local,
                  libraryService: library,
                  catalogService: catalog,
                  preferenceService: preferences,
                  pendingService: pending,
                ),
              )
              ..userId = 'u1'
              ..isInitialized = true
              ..onCreateRefused = (exercise) {
                refused.add(exercise.id);
                return true;
              };
        when(remote.makeExercise(any)).thenAnswer((i) async {
          final sent = i.positionalArguments.first as Exercise;
          if (sent.id == mine.id) throw TypeError();
          return sent;
        });
        when(local.getExercises(userId: 'u1')).thenAnswer((_) async => (null, [mine, other]));

        final first = launch();
        await first.init();
        await first.sendOwedCreates();
        expect(pending.marked['u1'], {mine.id: PendingExerciseEdit.created}, reason: 'skipped; the next one went');
        for (final _ in Iterable<void>.generate(2)) {
          final again = launch();
          await again.init();
          await again.sendOwedCreates();
        }

        expect(pending.marked['u1'], {mine.id: PendingExerciseEdit.refused});
        expect(refused, [mine.id]);
      },
    );

    test(
      'a unit that does not reach the server once the create lands is owed on its own, never as an edit (#917)',
      () async {
        when(remote.makeExercise(any)).thenThrow(offline);
        await sut.makeExercise(mine);
        await sut.sendOwedCreates();
        await sut.setUnit(mine, .imperial);
        when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
        when(remote.saveUnitPreference(any, any)).thenThrow(offline);

        await sut.sendOwedCreates();
        expect(pending.marked['u1'], isEmpty, reason: "an edit would send this device's copy over the account's");

        when(remote.saveUnitPreference(any, any)).thenAnswer((_) async {});
        when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
        when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
        clearInteractions(remote);
        await sut.sendPendingEdits();

        verify(remote.saveUnitPreference(mine.id, .imperial)).called(1);
        verifyNever(remote.editExercise(any));
      },
    );

    test("a launch that can't read the device's exercises keeps the marks of those made here (#917)", () async {
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      when(local.getExercises(userId: anyNamed('userId'))).thenThrow(StateError('locked'));
      final reopened = _built(
        Exercises(
          worker: _worker(),
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          pendingService: pending,
        ),
      )..userId = 'u1';

      await reopened.init();
      await reopened.refreshing;
      await reopened.sendPendingEdits();

      expect(pending.marked['u1'], {mine.id: PendingExerciseEdit.created});
    });

    test('renamed meanwhile to a name taken too, the number goes on the name the user gave (#917)', () async {
      final theirs = Exercise.fromJson({...mine.toMap(), 'id': 'own-elsewhere'});
      final gate = Completer<void>();
      final sent = <String>[];
      when(remote.makeExercise(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Exercise;
        sent.add(each.name);
        if (each.id == mine.id && !gate.isCompleted && sent.length == 1) await gate.future;
        return switch ((each.id, each.name)) {
          // the account's own 'Cable Fly', made on another device
          (_, 'Cable Fly') => Exercise.fromJson({...theirs.toMap(), 'name': each.name}),
          _ => each,
        };
      });
      // the account's names as the device knows them: 'Low Fly' among them
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      sut.numbered = (name, number) => '$name ($number)';
      await sut.makeExercise(Exercise.fromJson({...theirs.toMap(), 'id': 'own-low', 'name': 'Low Fly'}));
      await sut.sendOwedCreates();
      sent.clear();

      await sut.makeExercise(mine);
      await pumpEventQueue();
      await sut.editExercise(mine.renamed('Low Fly'));
      gate.complete();
      await sut.sendOwedCreates();

      expect(sent, ['Cable Fly', 'Low Fly (2)'], reason: "'Low Fly' is the device's own already: never tried");
      expect(sut.lookup(mine.id)?.name, 'Low Fly (2)');
    });

    test("an edit sends no unit the device didn't owe: one set elsewhere stands (#917)", () async {
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.setUnit(mine, .imperial);
      // an edit made offline, sent with the next resume
      when(remote.editExercise(any)).thenThrow(offline);
      await sut.editExercise(mine.renamed('Low Cable Fly'));
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      clearInteractions(remote);

      await sut.sendPendingEdits();

      verify(remote.editExercise(any)).called(1);
      verifyNever(remote.saveUnitPreference(any, any));
    });

    test('a unit set offline goes once the create lands, an edit owed with it or not (#917)', () async {
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.setUnit(mine, .imperial);
      await sut.editExercise(mine.renamed('Low Cable Fly'));
      await _settled(sut);
      await sut.sendOwedCreates();
      when(remote.makeExercise(any)).thenAnswer((_) async => mine);
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      when(remote.saveUnitPreference(any, any)).thenAnswer((_) async {});

      await sut.sendOwedCreates();

      verify(remote.saveUnitPreference(mine.id, .imperial)).called(1);
    });

    test('a unit owed is still owed at the next launch, and goes then (#917)', () async {
      final units = _Units();
      Exercises launch() =>
          _built(
              Exercises(
                worker: _worker(),
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
                unitService: units,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      final first = launch();
      when(remote.makeExercise(any)).thenThrow(offline);
      await first.makeExercise(mine);
      await first.sendOwedCreates();
      await first.setUnit(mine, .imperial);
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      when(remote.saveUnitPreference(any, any)).thenThrow(offline);
      await first.sendOwedCreates();
      expect(units.owing, {mine.id});

      when(local.getExercises(userId: 'u1')).thenAnswer((_) async => (null, [mine, ex('Bench Press')]));
      when(local.getExerciseUnits('u1')).thenAnswer((_) async => {mine.id: MeasurementUnit.imperial});
      when(remote.saveUnitPreference(any, any)).thenAnswer((_) async {});
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      clearInteractions(remote);
      final second = launch()..isInitialized = false;
      await second.init();
      await second.refreshing;
      await second.sendPendingEdits();

      verify(remote.saveUnitPreference(mine.id, .imperial)).called(1);
      expect(units.owing, isEmpty);
    });

    test('a launch sending the units owed stops at the first that reaches nothing (#917)', () async {
      final other = Exercise.fromJson({...mine.toMap(), 'id': 'own-10', 'name': 'Sled Push'});
      final units = _Units()..owing.addAll({mine.id, other.id});
      when(local.getExercises(userId: 'u1')).thenAnswer((_) async => (null, [mine, other, ex('Bench Press')]));
      when(local.getExerciseUnits('u1')).thenAnswer(
        (_) async => {mine.id: MeasurementUnit.imperial, other.id: MeasurementUnit.imperial},
      );
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine, other]);
      when(remote.saveUnitPreference(any, any)).thenThrow(offline);
      clearInteractions(remote);
      final sut = _built(
        Exercises(
          worker: _worker(),
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          pendingService: pending,
          unitService: units,
        ),
      )..userId = 'u1';

      await sut.init();
      await sut.refreshing;
      await _settled(sut);

      verify(remote.saveUnitPreference(any, any)).called(1);
      expect(units.owing, {mine.id, other.id});
    });

    test('creates landing together tell what waited once (#917)', () async {
      final other = Exercise.fromJson({...mine.toMap(), 'id': 'own-10', 'name': 'Sled Push'});
      var landed = 0;
      sut.onCreatesLanded = () => landed++;
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.makeExercise(other);
      await _settled(sut);
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);

      await sut.sendOwedCreates();
      await _settled(sut);

      expect(pending.marked['u1'], isEmpty);
      expect(landed, 1, reason: 'what waited reads its exercises once');
    });

    test("a launch that can't read its own exercises keeps the account's list off a row it owes (#917)", () async {
      final theirs = Exercise.fromJson({...mine.toMap(), 'name': 'Cable Fly, as the account has it'});
      pending.marked['u1'] = {mine.id: PendingExerciseEdit.renamed};
      when(local.getExercises(userId: 'u1')).thenThrow(StateError('unreadable'));
      when(remote.getOwnExercises()).thenAnswer((_) async => [theirs]);
      clearInteractions(local);
      final sut = _built(
        Exercises(
          worker: _worker(),
          onError: (_, {stacktrace}) {},
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          pendingService: pending,
        ),
      )..userId = 'u1';

      await sut.init();
      await sut.refreshing;
      await _settled(sut);

      // the device's copy, unread, is newer than the list
      verifyNever(
        local.storeExercises(
          argThat(predicate<Iterable<Exercise>>((each) => each.any((exercise) => exercise.id == mine.id))),
          userId: anyNamed('userId'),
        ),
      );
    });

    test("the last session's unit writes never stand for this one's units, unread (#917)", () async {
      final units = _Units();
      final sut =
          _built(
              Exercises(
                worker: _worker(),
                onError: (_, {stacktrace}) {},
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
                unitService: units,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      addTearDown(sut.dispose);
      when(remote.saveUnitPreference(any, any)).thenAnswer((_) async {});
      await sut.setUnit(mine, .imperial);
      await _settled(sut);
      sut
        ..onSignOut()
        ..userId = 'u2';
      // the next account owes a unit of it, and its units can't be read
      units.owing.add(mine.id);
      when(local.getExercises(userId: 'u2')).thenAnswer((_) async => (null, [mine]));
      when(local.getExerciseUnits('u2')).thenThrow(StateError('unreadable'));
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      clearInteractions(remote);

      await sut.init();
      await sut.refreshing;
      await _settled(sut);

      verifyNever(remote.deleteUnitPreference(any));
    });

    test('a pass that keeps failing backs off further each time (#917)', () async {
      final units = _Units()..owing.add(mine.id);
      when(local.getExercises(userId: 'u1')).thenAnswer((_) async => (null, [mine, ex('Bench Press')]));
      when(local.getExerciseUnits('u1')).thenAnswer((_) async => {mine.id: MeasurementUnit.imperial});
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      final busy = refusedAs({'code': 'rate_limited'});
      when(remote.saveUnitPreference(any, any)).thenThrow(busy);
      clearInteractions(remote);
      final sut = _built(
        Exercises(
          worker: _worker(backoff: const [Duration.zero, Duration(hours: 1)]),
          onError: (_, {stacktrace}) {},
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          pendingService: pending,
          unitService: units,
          // no wait after the first failure, an hour after the second: one
          // that never grew would try again at once, for good
        ),
      )..userId = 'u1';
      addTearDown(sut.dispose);

      await sut.init();
      await sut.refreshing;
      await _settled(sut);

      verify(remote.saveUnitPreference(mine.id, .imperial)).called(2);
    });

    test('a catch-up joined to a read that failed is no catch-up: the next goes (#917)', () async {
      final list = Completer<List<Exercise>>();
      var reads = 0;
      when(remote.getOwnExercises()).thenAnswer((_) {
        reads++;
        return switch (reads) {
          1 => list.future,
          _ => Future.value([mine]),
        };
      });
      final sut = _built(
        Exercises(
          worker: _worker(),
          onError: (_, {stacktrace}) {},
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          pendingService: pending,
        ),
      )..userId = 'u1';
      addTearDown(sut.dispose);
      when(local.getExercises(userId: 'u1')).thenAnswer((_) async => (null, [mine, ex('Bench Press')]));
      final launching = sut.init();
      while (reads == 0) {
        await pumpEventQueue();
      }
      sut.isInitialized = true;
      final now = DateTime.now();
      // asked while the launch's read is out: joined to it
      final joined = sut.catchUpOwn(now: now);
      list.completeError(refusedAs({'code': 'boom'}, status: 400));
      await joined;
      await launching;
      sut.isInitialized = true;

      await sut.catchUpOwn(now: now);

      expect(reads, 2, reason: 'the failed read caught nothing up');
    });

    test('an edit that lands as it is saved forgets that it was ever stuck (#917)', () async {
      final tries = _Tries();
      final sut =
          _built(
              Exercises(
                worker: _worker(),
                remoteService: remote,
                remote: RemoteAccess(tries: tries),
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      addTearDown(sut.dispose);
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.makeExercise(mine);
      await _settled(sut);
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);

      await sut.editExercise(mine.copyWith(target: .back));
      await _settled(sut);

      expect(tries.forgotten, contains(('exercise edit stuck', mine.id, 'u1')));
    });

    test("a unit the launch couldn't read is owed with a create that lands (#917)", () async {
      final units = _Units();
      when(local.getExercises(userId: 'u1')).thenAnswer((_) async => (null, [mine, ex('Bench Press')]));
      when(local.getExerciseUnits('u1')).thenThrow(StateError('unreadable'));
      pending.marked['u1'] = {mine.id: PendingExerciseEdit.created};
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      final sut = _built(
        Exercises(
          worker: _worker(),
          onError: (_, {stacktrace}) {},
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          pendingService: pending,
          unitService: units,
        ),
      )..userId = 'u1';
      addTearDown(sut.dispose);

      await sut.init();
      await sut.refreshing;
      await sut.sendOwedCreates();
      await _settled(sut);

      expect(units.owing, contains(mine.id), reason: 'what the mirror holds of it goes once it is read');
    });

    test('a unit the server refused is asked again at the next launch, not each resume (#917)', () async {
      final units = _Units()..owing.add(mine.id);
      when(local.getExercises(userId: 'u1')).thenAnswer((_) async => (null, [mine, ex('Bench Press')]));
      when(local.getExerciseUnits('u1')).thenAnswer((_) async => {mine.id: MeasurementUnit.imperial});
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      when(remote.saveUnitPreference(any, any)).thenThrow(refusedAs({'code': 'invalid_unit'}));
      final sut = _built(
        Exercises(
          worker: _worker(),
          onError: (_, {stacktrace}) {},
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          pendingService: pending,
          unitService: units,
        ),
      )..userId = 'u1';
      addTearDown(sut.dispose);
      await sut.init();
      await sut.refreshing;
      await _settled(sut);
      clearInteractions(remote);

      await sut.sendPendingEdits();
      await _settled(sut);

      verifyNever(remote.saveUnitPreference(any, any));
      expect(units.owing, {mine.id}, reason: 'owed still, for the next launch');
    });

    test("what names one owed create waits for it alone, never for another's (#917)", () async {
      final other = Exercise.fromJson({...mine.toMap(), 'id': 'own-10', 'name': 'Sled Push'});
      // a pin out first, slow: both creates queue behind it
      final pinned = notes.gate = Completer<void>();
      await sut.setNote('bench', 'Pause');
      await pumpEventQueue();
      final slow = Completer<Exercise>();
      when(remote.makeExercise(any)).thenAnswer((i) {
        final asked = i.positionalArguments.first as Exercise;
        return switch (asked.id) {
          'own-10' => slow.future,
          _ => Future.value(asked),
        };
      });
      await sut.makeExercise(mine);
      await sut.makeExercise(other);
      var ready = false;
      unawaited(sut.sendOwedCreates([mine.id]).then((answer) => ready = answer));

      pinned.complete();
      await pumpEventQueue();

      expect(ready, isTrue, reason: 'its own create landed, the other still out');
      slow.complete(other);
      await _settled(sut);
    });

    test('a unit this build cannot send stays owed (#917)', () async {
      final units = _Units();
      sut =
          _built(
              Exercises(
                worker: _worker(),
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
                unitService: units,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.setUnit(mine, .imperial);
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      when(remote.saveUnitPreference(any, any)).thenThrow(TypeError());

      await sut.sendOwedCreates();

      expect(units.owing, {mine.id});
    });

    test('numbered once, and taken again: the number goes on the user\'s name, not on the number (#917)', () async {
      final theirs = Exercise.fromJson({...mine.toMap(), 'id': 'own-elsewhere'});
      final sent = <String>[];
      // the account has 'Cable Fly' and, by the resend, 'Cable Fly (2)' too
      var round = 0;
      when(remote.makeExercise(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Exercise;
        sent.add(each.name);
        if (each.name == 'Cable Fly') return theirs;
        if (round == 0) throw offline;
        if (each.name == 'Cable Fly (2)') {
          return Exercise.fromJson({...theirs.toMap(), 'id': 'own-2', 'name': each.name});
        }
        return each;
      });
      sut.numbered = (name, number) => '$name ($number)';
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      expect(sut.lookup(mine.id)?.name, 'Cable Fly (2)');
      round = 1;
      // a later pass, as at the next launch: what the device knows of the
      // account's names is only its own
      final relaunched =
          _built(
              Exercises(
                worker: _worker(),
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true
            ..numbered = (name, number) => '$name ($number)';
      when(local.getExercises(userId: 'u1')).thenAnswer(
        (_) async => (null, [sut.lookup(mine.id)!, ex('Bench Press')]),
      );
      await relaunched.init();
      await relaunched.sendOwedCreates();

      expect(relaunched.lookup(mine.id)?.name, 'Cable Fly (3)');
    });

    test(
      'renamed after it was refused for its skips, it is sent again, not refused from the old count (#917)',
      () async {
        final kept = _Tries();
        Exercises launch() =>
            _built(
                Exercises(
                  worker: _worker(),
                  remoteService: remote,
                  remote: RemoteAccess(tries: kept),
                  service: local,
                  libraryService: library,
                  catalogService: catalog,
                  preferenceService: preferences,
                  pendingService: pending,
                ),
              )
              ..userId = 'u1'
              ..isInitialized = true;
        when(remote.makeExercise(any)).thenThrow(TypeError());
        when(local.getExercises(userId: 'u1')).thenAnswer((_) async => (null, [mine, ex('Bench Press')]));
        final first = launch();
        await first.makeExercise(mine);
        await first.sendOwedCreates();
        for (final _ in Iterable<void>.generate(2)) {
          final again = launch();
          await again.init();
          await again.sendOwedCreates();
        }
        expect(pending.marked['u1'], {mine.id: PendingExerciseEdit.refused});

        final renamed = launch();
        await renamed.init();
        await renamed.editExercise(mine.renamed('Low Cable Fly'));
        await _settled(renamed);
        await renamed.sendOwedCreates();

        expect(pending.marked['u1'], {mine.id: PendingExerciseEdit.created}, reason: 'skipped once, not refused');
      },
    );

    test('a list the resume could not read is reported, not let go silently (#917)', () async {
      final errors = <Object>[];
      sut =
          _built(
              Exercises(
                worker: _worker(),
                onError: (e, {stacktrace}) => errors.add(e as Object),
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      // the server failing for the edit (an answer, so the worker goes on)
      final busy = refusedAs({'code': 'rate_limited'});
      when(remote.editExercise(any)).thenThrow(busy);
      await sut.editExercise(mine.renamed('Low Cable Fly'));
      await _settled(sut);
      when(remote.getOwnExercises()).thenThrow(const FormatException('unreadable'));

      await sut.sendPendingEdits();

      expect(errors.whereType<FormatException>(), isNotEmpty);
    });

    test("an edit this build can't send stays owed: it is never kept as if saved (#917)", () async {
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      when(remote.editExercise(any)).thenThrow(TypeError());

      await sut.editExercise(mine.renamed('Low Cable Fly'));
      await _settled(sut);

      expect(pending.marked['u1'], {mine.id: PendingExerciseEdit.renamed});
    });

    test("a unit this build cannot send is never given up, as the account's would come back over it (#917)", () async {
      final units = _Units();
      final kept = _Tries();
      Exercises launch() =>
          _built(
              Exercises(
                worker: _worker(),
                remoteService: remote,
                remote: RemoteAccess(tries: kept),
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
                unitService: units,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      final first = launch();
      when(remote.makeExercise(any)).thenThrow(offline);
      await first.makeExercise(mine);
      await first.sendOwedCreates();
      await first.setUnit(mine, .imperial);
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      when(remote.saveUnitPreference(any, any)).thenThrow(TypeError());
      await first.sendOwedCreates();
      when(local.getExercises(userId: 'u1')).thenAnswer((_) async => (null, [mine, ex('Bench Press')]));
      when(local.getExerciseUnits('u1')).thenAnswer((_) async => {mine.id: MeasurementUnit.imperial});
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      for (final _ in Iterable<void>.generate(2)) {
        final again = launch()..isInitialized = false;
        await again.init();
        await again.refreshing;
        await again.sendPendingEdits();
      }

      expect(units.owing, {mine.id}, reason: "let go, the account's unit would come back over the user's");
    });

    test('after a pass finds the server out of reach, what names one is answered without another (#917)', () async {
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      clearInteractions(remote);

      expect(await sut.sendOwedCreates([mine.id]), isFalse);
      expect(await sut.sendOwedCreates([mine.id]), isFalse);

      verifyNever(remote.makeExercise(any));
    });

    test('each notice waits for its own listener: one set tells only what it can (#917)', () async {
      sut
        ..onCreateRefused = null
        ..onCreateRenamed = null
        ..numbered = (name, number) => '$name ($number)';
      final theirs = Exercise.fromJson({...mine.toMap(), 'id': 'own-elsewhere'});
      final other = Exercise.fromJson({...mine.toMap(), 'id': 'own-10', 'name': 'Sled Push'});
      when(remote.makeExercise(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Exercise;
        if (each.id == other.id) throw refusedAs({'code': 'invalid_category'});
        return each.name == 'Cable Fly' ? theirs : each;
      });
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.makeExercise(other);
      await sut.sendOwedCreates();
      final told = <String>[];

      sut.onCreateRefused = (exercise) {
        told.add('refused ${exercise.id}');
        return true;
      };
      sut.onCreateRenamed = (exercise, {required from}) {
        told.add('renamed ${exercise.name}');
        return true;
      };

      expect(told, ['refused ${other.id}', 'renamed Cable Fly (2)']);
    });

    test("a notice the app couldn't show is said again on a resume, with no teller set anew (#917)", () async {
      var shown = false;
      final told = <String>[];
      sut.onCreateRefused = (exercise) {
        if (!shown) return false;
        told.add(exercise.id);
        return true;
      };
      when(remote.makeExercise(any)).thenThrow(refusedAs({'code': 'invalid_category'}));
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      expect(told, isEmpty);

      shown = true;
      await sut.sendPendingEdits();

      expect(told, [mine.id]);
    });

    test("one the account's list finds landed lets go of what waited on it, its counts forgotten (#917)", () async {
      final tries = _Tries();
      final sut =
          _built(
              Exercises(
                worker: _worker(),
                remoteService: remote,
                remote: RemoteAccess(tries: tries),
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      var landed = 0;
      sut.onCreatesLanded = () => landed++;
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      // it landed on an earlier pass, its answer lost; the resend now gets a
      // failure, an answer, and the worker goes on to the list
      final busy = refusedAs({'code': 'rate_limited'});
      when(remote.makeExercise(any)).thenThrow(busy);
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);

      await sut.sendPendingEdits();

      expect(pending.marked['u1'], isEmpty);
      // told once the worker has nothing left to run
      await _settled(sut);
      expect(landed, 1);
      expect(tries.forgotten, contains(('exercise create', mine.id, 'u1')));
    });

    test('an edit that lands is settled, its unit failing or not, which stays owed alone (#917)', () async {
      final units = _Units();
      final sut =
          _built(
              Exercises(
                worker: _worker(),
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
                unitService: units,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.setUnit(mine, .imperial);
      // landed, its answer lost: the list settles it, and the unit gets no answer
      final busy = refusedAs({'code': 'rate_limited'});
      when(remote.makeExercise(any)).thenThrow(busy);
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      when(remote.saveUnitPreference(any, any)).thenThrow(offline);

      await sut.sendPendingEdits();

      expect(pending.marked['u1'], isEmpty, reason: 'the edit landed');
      expect(units.owing, {mine.id});
    });

    test('a create landing tells who reads its offers: Move history comes up on a page left open (#917)', () async {
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      expect(sut.canMoveHistoryOf(mine), isFalse);
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      final probe = ListenerProbe()..attach(sut);

      await sut.sendOwedCreates();

      expect(sut.canMoveHistoryOf(mine), isTrue);
      expect(probe.notifications, greaterThan(0));
    });

    Exercises withUnits(_Units units) =>
        _built(
            Exercises(
              worker: _worker(),
              onError: (e, {stacktrace}) => errors.add(e as Object),
              remoteService: remote,
              remote: access,
              service: local,
              libraryService: library,
              catalogService: catalog,
              preferenceService: preferences,
              pendingService: pending,
              unitService: units,
            ),
          )
          ..userId = 'u1'
          ..isInitialized = true;

    test('a unit taken off, owed, is taken off the account too (#917)', () async {
      final units = _Units();
      final sut = withUnits(units);
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      when(remote.deleteUnitPreference(any)).thenThrow(offline);
      await sut.setUnit(mine, null);
      expect(units.owing, {mine.id});
      when(remote.deleteUnitPreference(any)).thenAnswer((_) async {});
      clearInteractions(remote);

      await sut.sendPendingEdits();

      verify(remote.deleteUnitPreference(mine.id)).called(1);
      expect(units.owing, isEmpty);
    });

    test("a unit set offline on one the account has is owed, never the account's put back over it (#917)", () async {
      final units = _Units();
      final sut = withUnits(units);
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      when(remote.saveUnitPreference(any, any)).thenThrow(offline);

      await sut.setUnit(mine, .imperial);

      expect(units.owing, {mine.id});
    });

    test('a mark written while the account\'s list is read is not pruned by it (#917)', () async {
      final other = Exercise.fromJson({...mine.toMap(), 'id': 'own-10', 'name': 'Sled Push'});
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.makeExercise(mine);
      await sut.makeExercise(other);
      await sut.sendOwedCreates();
      // an edit of the other owed: what sends the list for
      when(remote.editExercise(any)).thenThrow(offline);
      await sut.editExercise(other.copyWith(isArchived: true));
      await _settled(sut);
      final listed = Completer<List<Exercise>>();
      // the list read as the archive is made says it is gone; the account's
      // read after that, with the archive owed, still has it
      var reads = 0;
      when(remote.getOwnExercises()).thenAnswer(
        (_) => switch (reads++) {
          0 => listed.future,
          _ => Future.value([other, mine]),
        },
      );
      final syncing = sut.sendPendingEdits();
      await pumpEventQueue();
      // archived while the list is out, the server out of reach
      await sut.archive(mine);
      listed.complete([other]);
      await syncing;

      expect(pending.marked['u1']?[mine.id], isNotNull, reason: 'the archive is owed');
    });

    test('a refused one renamed is kept, re-marked and unnumbered in one write (#917)', () async {
      when(remote.makeExercise(any)).thenThrow(refusedAs({'code': 'invalid_category'}));
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      pending.numberedAt['u1'] = {mine.id: 'Cable Fly'};
      when(remote.makeExercise(any)).thenThrow(offline);
      clearInteractions(local);

      await sut.editExercise(mine.renamed('Low Fly'));
      await _settled(sut);

      verifyNever(local.storeExercises(any, userId: anyNamed('userId')));
      expect(pending.marked['u1'], {mine.id: PendingExerciseEdit.created});
      expect(pending.numberedAt['u1'], isEmpty);
    });

    test('a notice listener that throws costs none of the others (#917)', () async {
      final told = <String>[];
      var landed = 0;
      sut
        ..onCreateRefused = ((exercise) => throw StateError('no screen'))
        ..onCreatesLanded = () => landed++;
      final other = Exercise.fromJson({...mine.toMap(), 'id': 'own-10', 'name': 'Sled Push'});
      when(remote.makeExercise(any)).thenAnswer((i) async {
        final sent = i.positionalArguments.first as Exercise;
        if (sent.id == mine.id) throw refusedAs({'code': 'invalid_category'});
        return sent;
      });

      await sut.makeExercise(mine);
      await sut.makeExercise(other);
      await sut.sendOwedCreates();
      sut.onCreateRefused = (exercise) {
        told.add(exercise.id);
        return true;
      };

      // told once the worker has nothing left to run
      await _settled(sut);
      expect(landed, greaterThan(0));
      expect(told, [mine.id], reason: 'waited, and said once there is a screen');
    });

    test(
      "an owed unit isn't sent while the device's units are unread: it would take the account's off (#917)",
      () async {
        final units = _Units()..owing.add(mine.id);
        when(local.getExercises(userId: 'u1')).thenAnswer((_) async => (null, [mine]));
        when(local.getExerciseUnits('u1')).thenThrow(StateError('locked'));
        when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
        final sut = withUnits(units)..isInitialized = false;

        await sut.init();
        await sut.refreshing;
        await sut.sendPendingEdits();
        await pumpEventQueue();

        verifyNever(remote.deleteUnitPreference(any));
        expect(units.owing, {mine.id});

        // read on a resume, it goes as it is
        when(local.getExerciseUnits('u1')).thenAnswer((_) async => {mine.id: MeasurementUnit.imperial});
        when(remote.saveUnitPreference(any, any)).thenAnswer((_) async {});
        await sut.sendPendingEdits();
        verify(remote.saveUnitPreference(mine.id, .imperial)).called(1);
      },
    );

    test('a unit set again while an owed one is out goes after it, the newest last (#917)', () async {
      final units = _Units();
      final sut = withUnits(units);
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      when(remote.saveUnitPreference(any, any)).thenThrow(offline);
      await sut.setUnit(mine, .imperial);
      final out = Completer<void>();
      final sent = <MeasurementUnit>[];
      when(remote.saveUnitPreference(any, any)).thenAnswer((i) {
        sent.add(i.positionalArguments[1] as MeasurementUnit);
        return sent.length == 1 ? out.future : Future.value();
      });
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      final resending = sut.sendPendingEdits();
      await pumpEventQueue();
      // set again while the owed one is out: in line behind it
      final setting = sut.setUnit(mine, .metric);
      await pumpEventQueue();
      expect(sent, [MeasurementUnit.imperial], reason: 'the newer one waits for the one out');
      out.complete();
      await resending;
      await setting;
      await _settled(sut);

      expect(sent, [MeasurementUnit.imperial, MeasurementUnit.metric], reason: 'in order: the newest lands last');
      expect(units.owing, isEmpty);
    });

    test('a unit set as the session changes is owed to none, and settled for none (#917)', () async {
      final units = _Units();
      final sut = withUnits(units);
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      final stored = Completer<void>();
      when(
        local.setExerciseUnit(
          exerciseName: anyNamed('exerciseName'),
          userId: anyNamed('userId'),
          unit: anyNamed('unit'),
        ),
      ).thenAnswer((_) => stored.future);
      final setting = sut.setUnit(mine, .imperial);
      await pumpEventQueue();
      sut.userId = 'u2';
      stored.complete();
      await setting;

      verifyNever(remote.saveUnitPreference(any, any));
      expect(units.owing, isEmpty);
    });

    test('a unit set while the server is closed to the account for now is owed (#917)', () async {
      final units = _Units();
      final sut = withUnits(units);
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      access.replaying = true;
      addTearDown(() => access.replaying = false);

      await sut.setUnit(mine, .imperial);

      expect(units.owing, {mine.id});
    });

    test("owed pins go on a resume even when the account's list fails (#917)", () async {
      final sut =
          _built(
              Exercises(
                worker: _worker(),
                onError: (e, {stacktrace}) => errors.add(e as Object),
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
                noteService: notes,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      // an edit owed, so the list is asked for, and it fails; a pin owed too
      // the server failing for the edit: an answer, so the worker goes on
      final busy = refusedAs({'code': 'rate_limited'});
      when(remote.editExercise(any)).thenThrow(busy);
      await sut.archive(mine);
      await _settled(sut);
      notes.failure = offline;
      await sut.setNote('bench', 'Pause');
      await pumpEventQueue();
      notes.failure = null;
      when(remote.getOwnExercises()).thenThrow(refusedAs({'code': 'boom'}, status: 400));
      notes.sent.clear();

      await sut.sendPendingEdits();

      expect(notes.sent, [('bench', 'Pause')]);
    });

    test('a pass that only refused tells nothing waiting that something landed (#917)', () async {
      var landed = 0;
      sut.onCreatesLanded = () => landed++;
      when(remote.makeExercise(any)).thenThrow(refusedAs({'code': 'invalid_category'}));

      await sut.makeExercise(mine);
      await sut.sendOwedCreates();

      expect(landed, 0);
    });

    test('a notice no longer so is never said: the refused exercise fixed meanwhile (#917)', () async {
      var shown = false;
      final told = <String>[];
      sut.onCreateRefused = (exercise) {
        if (!shown) return false;
        told.add(exercise.id);
        return true;
      };
      when(remote.makeExercise(any)).thenThrow(refusedAs({'code': 'invalid_category'}));
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.editExercise(mine.renamed('Low Fly'));
      await _settled(sut);
      await sut.sendOwedCreates();

      shown = true;
      // a teller set anew asks for what waited
      sut.onCreateRefused = sut.onCreateRefused;

      expect(told, isEmpty);
    });

    test("a notice the app couldn't show waits for the next time it can (#917)", () async {
      sut.onCreateRefused = null;
      when(remote.makeExercise(any)).thenThrow(refusedAs({'code': 'invalid_category'}));
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      final told = <String>[];

      sut.onCreateRefused = (_) => false;
      sut.onCreateRefused = (exercise) {
        told.add(exercise.id);
        return true;
      };

      expect(told, [mine.id]);
    });

    test('made for an account, the row and its mark are one write (#917)', () async {
      when(remote.makeExercise(any)).thenThrow(offline);
      clearInteractions(local);

      await sut.makeExercise(mine);
      await sut.sendOwedCreates();

      expect(pending.kept.map((each) => each.id), [mine.id]);
      verifyNever(
        local.storeExercises(
          argThat(contains(predicate<Exercise>((each) => each.id == mine.id))),
          userId: anyNamed('userId'),
        ),
      );
    });

    test('a unit set while it was made here goes when its mark is settled by the list (#917)', () async {
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.setUnit(mine, .imperial);
      // landed on another pass, its answer lost: the account lists it, and
      // the resend gets a failure, an answer, so the worker goes on to the list
      final busy = refusedAs({'code': 'rate_limited'});
      when(remote.makeExercise(any)).thenThrow(busy);
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      when(remote.saveUnitPreference(any, any)).thenAnswer((_) async {});
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      clearInteractions(remote);

      await sut.sendPendingEdits();

      verify(remote.saveUnitPreference(mine.id, .imperial)).called(1);
    });

    test('a create the server keeps failing is answered for what names it, without a pass each (#917)', () async {
      // throttled: the server answered, but nothing of the row
      when(remote.makeExercise(any)).thenThrow(refusedAs({'code': 'rate_limited'}, status: 429));
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      clearInteractions(remote);

      expect(await sut.sendOwedCreates([mine.id]), isFalse);
      expect(await sut.sendOwedCreates([mine.id]), isFalse);

      verifyNever(remote.makeExercise(any));
    });

    test("a name the user typed with a number on it is the user's: the number goes after it (#917)", () async {
      final typed = Exercise.fromJson({...mine.toMap(), 'name': 'Cable Fly (2)'});
      final theirs = Exercise.fromJson({...mine.toMap(), 'id': 'own-elsewhere', 'name': 'Cable Fly (2)'});
      when(remote.makeExercise(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Exercise;
        return each.name == 'Cable Fly (2)' ? theirs : each;
      });
      sut.numbered = (name, number) => '$name ($number)';

      await sut.makeExercise(typed);
      await sut.sendOwedCreates();

      expect(sut.lookup(mine.id)?.name, 'Cable Fly (2) (2)');
    });

    Exercise theirsOf(String name) => Exercise.fromJson({...mine.toMap(), 'id': 'theirs-$name', 'name': name});

    test('renamed while the server has yet to have it, the next number goes on the new name (#917)', () async {
      sut.numbered = (name, number) => '$name ($number)';
      var round = 0;
      when(remote.makeExercise(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Exercise;
        if (each.name == 'Cable Fly' || each.name == 'Low Fly') return theirsOf(each.name);
        if (round == 0) throw offline;
        return each;
      });
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      expect(sut.lookup(mine.id)?.name, 'Cable Fly (2)');

      await sut.editExercise(sut.lookup(mine.id)!.renamed('Low Fly'));
      await _settled(sut);
      round = 1;
      await sut.sendOwedCreates();

      expect(sut.lookup(mine.id)?.name, 'Low Fly (2)');
    });

    test('renamed by the user mid-pass, no number is told that was never kept (#917)', () async {
      sut.numbered = (name, number) => '$name ($number)';
      final told = <String>[];
      sut.onCreateRenamed = (exercise, {required from}) {
        told.add(exercise.name);
        return true;
      };
      final gate = Completer<void>();
      var calls = 0;
      when(remote.makeExercise(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Exercise;
        calls++;
        if (calls == 1) return theirsOf(each.name);
        if (calls == 2) {
          await gate.future;
          return theirsOf(each.name);
        }
        return each;
      });

      await sut.makeExercise(mine);
      await pumpEventQueue();
      // numbered 'Cable Fly (2)' and sent again; the user renames it meanwhile
      await sut.editExercise(sut.lookup(mine.id)!.renamed('Low Fly'));
      gate.complete();
      await sut.sendOwedCreates();

      expect(sut.lookup(mine.id)?.name, 'Low Fly');
      expect(told, isEmpty);
    });

    test('a create this build cannot send is answered from that pass for what names it (#917)', () async {
      when(remote.makeExercise(any)).thenThrow(TypeError());
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      clearInteractions(remote);

      expect(await sut.sendOwedCreates([mine.id]), isFalse);
      expect(await sut.sendOwedCreates([mine.id]), isFalse);

      verifyNever(remote.makeExercise(any));
    });

    test('numbered, the row and the name it was numbered from are one write (#917)', () async {
      sut.numbered = (name, number) => '$name ($number)';
      when(remote.makeExercise(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Exercise;
        return each.name == 'Cable Fly' ? theirsOf(each.name) : each;
      });
      clearInteractions(local);

      await sut.makeExercise(mine);
      await sut.sendOwedCreates();

      expect(pending.numberedRows.map((each) => each.name), ['Cable Fly (2)']);
      verifyNever(
        local.storeExercises(
          argThat(contains(predicate<Exercise>((e) => e.name == 'Cable Fly (2)'))),
          userId: anyNamed('userId'),
        ),
      );
    });

    test('an edit saved while the number is written is kept, never written over by the numbered copy (#917)', () async {
      sut.numbered = (name, number) => '$name ($number)';
      final gate = pending.numberingGate = Completer<void>();
      when(remote.makeExercise(any)).thenAnswer((i) async {
        final each = i.positionalArguments.first as Exercise;
        if (each.name == 'Cable Fly') return theirsOf(each.name);
        throw offline;
      });

      await sut.makeExercise(mine);
      await pumpEventQueue();
      final editing = sut.editExercise(Exercise.fromJson({...mine.toMap(), 'target': 'Back'}));
      gate.complete();
      await editing;
      await sut.sendOwedCreates();

      expect(sut.lookup(mine.id)?.target, Target.back, reason: "the user's edit stands");
    });

    test('the mirror failing for one create still lets the next go, and what waited hear (#917)', () async {
      sut.numbered = (name, number) => '$name ($number)';
      final other = Exercise.fromJson({...mine.toMap(), 'id': 'own-10', 'name': 'Sled Push'});
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.makeExercise(other);
      await sut.sendOwedCreates();
      var landed = 0;
      sut.onCreatesLanded = () => landed++;
      // the mirror fails to settle the first one's mark as it lands
      pending.markFailsFor = mine.id;
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);

      await sut.sendOwedCreates();

      expect(pending.marked['u1']?[other.id], isNull, reason: 'Sled Push landed');
      // told once the worker has nothing left to run
      await _settled(sut);
      expect(landed, 1);
    });

    test('a unit set after the account\'s list was asked for is not taken back by it (#917)', () async {
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      final list = Completer<List<Exercise>>();
      when(remote.getOwnExercises()).thenAnswer((_) => list.future);
      when(remote.editExercise(any)).thenThrow(offline);
      await sut.editExercise(mine.renamed('Low Cable Fly'));
      when(remote.saveUnitPreference(any, any)).thenAnswer((_) async {});

      final resending = sut.sendPendingEdits();
      await pumpEventQueue();
      await sut.setUnit(mine, .imperial);
      list.complete([
        Exercise.fromJson({...mine.toMap(), 'unitSystem': 'metric'}),
      ]);
      await resending;

      expect(sut.unitFor(mine.id), MeasurementUnit.imperial);
    });

    test('an edit the server refuses is told once: the account\'s copy is back (#917)', () async {
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      when(remote.editExercise(any)).thenThrow(offline);
      await sut.editExercise(mine.renamed('Low Cable Fly'));
      await _settled(sut);
      final told = <String>[];
      sut.onEditRefused = (exercise) {
        told.add(exercise.name);
        return true;
      };
      when(remote.editExercise(any)).thenThrow(refusedAs({'code': 'invalid_category'}));
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);

      await sut.sendPendingEdits();

      expect(told, ['Cable Fly']);
    });

    test("an edit's refusal, waiting to be told, is let go once a newer edit lands (#917)", () async {
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      when(remote.editExercise(any)).thenThrow(offline);
      await sut.editExercise(mine.renamed('Low Cable Fly'));
      await _settled(sut);
      // refused with nobody to tell yet
      when(remote.editExercise(any)).thenThrow(refusedAs({'code': 'invalid_category'}));
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      await sut.sendPendingEdits();
      // edited again, and landed
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.editExercise(mine.renamed('High Cable Fly'));
      await _settled(sut);

      final told = <String>[];
      sut.onEditRefused = (exercise) {
        told.add(exercise.name);
        return true;
      };

      expect(told, isEmpty, reason: "the newer edit is the user's word on it");
    });

    test('an edit refused while a newer one was saved says nothing: the newer goes (#917)', () async {
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      when(remote.editExercise(any)).thenThrow(offline);
      await sut.editExercise(mine.copyWith(target: .back));
      await _settled(sut);
      final told = <String>[];
      sut.onEditRefused = (exercise) {
        told.add(exercise.name);
        return true;
      };
      final refused = Completer<Exercise>();
      var sends = 0;
      when(remote.editExercise(any)).thenAnswer((i) {
        sends++;
        return switch (sends) {
          1 => refused.future,
          _ => Future.value(i.positionalArguments.first as Exercise),
        };
      });
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      final resending = sut.sendPendingEdits();
      await pumpEventQueue();

      // saved again while the older is out, which the server then refuses
      await sut.editExercise(mine.copyWith(target: .legs));
      refused.completeError(refusedAs({'code': 'invalid_category'}));
      await resending;
      await _settled(sut);

      expect(told, isEmpty);
    });

    test("units the resume still can't read cost the pins nothing (#917)", () async {
      when(local.getExercises(userId: 'u1')).thenAnswer((_) async => (null, [mine, ex('Bench Press')]));
      when(local.getExerciseUnits('u1')).thenThrow(StateError('unreadable'));
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      final sut = _built(
        Exercises(
          worker: _worker(),
          onError: (_, {stacktrace}) {},
          remoteService: remote,
          noteService: notes,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          pendingService: pending,
        ),
      )..userId = 'u1';
      addTearDown(sut.dispose);
      await sut.init();
      await sut.refreshing;
      // a pin the gateway turns back: owed, its job backing off
      notes.failure = refusedAs({'code': 'route_not_found'}, status: 404);
      await sut.setNote('bench', 'Pause');
      await _settled(sut);
      notes
        ..failure = null
        ..sent.clear();

      // the resume's pass sends it, the units unreadable still
      await sut.sendPendingEdits();

      expect(notes.sent, [('bench', 'Pause')]);
    });

    test('a pin the server keeps failing is reported once a launch, not at each try (#917)', () async {
      final errors = <Object>[];
      final sut =
          _built(
              Exercises(
                worker: _worker(),
                onError: (error, {stacktrace}) => errors.add(error as Object),
                remoteService: remote,
                noteService: notes,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      addTearDown(sut.dispose);
      // the gateway's answer: one that may pass, and worth a report
      notes.failure = refusedAs({'code': 'route_not_found'}, status: 404);
      await sut.setNote('bench', 'Pause');
      await _settled(sut);

      // a resume tries it again, and gets the same
      await sut.sendPendingEdits();
      await _settled(sut);

      expect(errors.whereType<ServerRefusal>(), hasLength(1));
    });

    test('an edit skipped three launches is never given up: owed still, said once (#917)', () async {
      final kept = _Tries();
      final errors = <Object>[];
      Exercises launch() =>
          _built(
              Exercises(
                worker: _worker(),
                onError: (e, {stacktrace}) => errors.add(e as Object),
                remoteService: remote,
                remote: RemoteAccess(tries: kept),
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      final first = launch();
      await first.makeExercise(mine);
      await first.sendOwedCreates();
      when(remote.editExercise(any)).thenThrow(offline);
      await first.editExercise(mine.renamed('Low Cable Fly'));
      await _settled(first);
      when(local.getExercises(userId: 'u1')).thenAnswer(
        (_) async => (null, [mine.renamed('Low Cable Fly'), ex('Bench Press')]),
      );
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      when(remote.editExercise(any)).thenThrow(TypeError());
      errors.clear();

      for (final _ in Iterable<void>.generate(4)) {
        final again = launch()..isInitialized = false;
        await again.init();
        await again.refreshing;
        await again.sendPendingEdits();
      }

      expect(pending.marked['u1']?[mine.id], PendingExerciseEdit.renamed, reason: 'owed still');
      expect(errors.whereType<TypeError>(), hasLength(1), reason: 'said once');
    });

    test("an edit refused after its create landed brings the account's copy back here too (#917)", () async {
      // the server had it already, as it was first sent
      final replays = _Replays()
        ..created = false
        ..row = mine;
      final told = <String>[];
      sut =
          _built(
              Exercises(
                worker: _worker(),
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
                replayService: replays,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true
            ..onEditRefused = (exercise) {
              told.add(exercise.name);
              return true;
            };
      when(remote.editExercise(any)).thenThrow(refusedAs({'code': 'invalid_category'}));

      // the server had it already; what the device owes after is an edit it refuses
      await sut.makeExercise(Exercise.fromJson({...mine.toMap(), 'target': 'Back'}));
      await sut.sendOwedCreates();

      expect(told, ['Cable Fly']);
      expect(sut.lookup(mine.id)?.target, Target.chest, reason: "the account's copy, as the user was told");
    });

    test('refused for a copy the user has since edited, the edit goes, not the refusal (#917)', () async {
      final gate = Completer<void>();
      var calls = 0;
      when(remote.makeExercise(any)).thenAnswer((i) async {
        calls++;
        if (calls == 1) {
          await gate.future;
          throw refusedAs({'code': 'invalid_category'});
        }
        return i.positionalArguments.first as Exercise;
      });

      await sut.makeExercise(mine);
      await pumpEventQueue();
      // the user mends it while its create is out
      await sut.editExercise(Exercise.fromJson({...mine.toMap(), 'category': 'Barbell'}));
      gate.complete();
      await sut.sendOwedCreates();
      await sut.sendOwedCreates();

      expect(pending.marked['u1']?[mine.id], isNot(PendingExerciseEdit.refused));
      expect(calls, 2, reason: 'the mended copy sent');
    });

    test("a launch that can't read its owed units keeps the device's over the account's (#917)", () async {
      final units = _Units()
        ..owing.add(mine.id)
        ..fails = true;
      when(local.getExercises(userId: 'u1')).thenAnswer((_) async => (null, [mine, ex('Bench Press')]));
      when(local.getExerciseUnits('u1')).thenAnswer((_) async => {mine.id: MeasurementUnit.imperial});
      when(remote.getOwnExercises()).thenAnswer(
        (_) async => [
          Exercise.fromJson({...mine.toMap(), 'unitSystem': 'metric'}),
        ],
      );
      final launch = _built(
        Exercises(
          worker: _worker(),
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          pendingService: pending,
          unitService: units,
        ),
      )..userId = 'u1';

      await launch.init();
      await launch.refreshing;

      expect(launch.unitFor(mine.id), MeasurementUnit.imperial);
    });

    test('a unit saved straight to the account is owed no more (#917)', () async {
      final units = _Units();
      sut =
          _built(
              Exercises(
                worker: _worker(),
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
                unitService: units,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.setUnit(mine, .imperial);
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      when(remote.saveUnitPreference(any, any)).thenThrow(offline);
      await sut.sendOwedCreates();
      expect(units.owing, {mine.id});
      when(remote.saveUnitPreference(any, any)).thenAnswer((_) async {});
      when(remote.editExercise(any)).thenThrow(offline);

      await sut.setUnit(mine, .metric);
      await _settled(sut);

      expect(units.owing, isEmpty);
    });

    test('a unit owed with an edit the server refuses still goes, alone (#917)', () async {
      final units = _Units();
      sut =
          _built(
              Exercises(
                worker: _worker(),
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
                unitService: units,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.setUnit(mine, .imperial);
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      when(remote.saveUnitPreference(any, any)).thenThrow(offline);
      await sut.sendOwedCreates();
      when(remote.editExercise(any)).thenThrow(refusedAs({'code': 'invalid_category'}));
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      when(remote.saveUnitPreference(any, any)).thenAnswer((_) async {});
      clearInteractions(remote);

      await sut.sendPendingEdits();

      verify(remote.saveUnitPreference(mine.id, .imperial)).called(1);
      expect(units.owing, isEmpty);
    });

    test('a refusal said before the app was there to hear it is told once it is (#917)', () async {
      sut
        ..onCreateRefused = null
        ..onCreateRenamed = null;
      when(remote.makeExercise(any)).thenThrow(refusedAs({'code': 'invalid_category'}));
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      final told = <String>[];

      sut.onCreateRefused = (exercise) {
        told.add(exercise.id);
        return true;
      };
      sut.onCreateRefused = (exercise) {
        told.add(exercise.id);
        return true;
      };

      expect(told, [mine.id]);
    });

    test(
      'a refusal of another kind keeps it on the device, reported and told once, and holds what names it (#917)',
      () async {
        when(remote.makeExercise(any)).thenThrow(refusedAs({'code': 'invalid_category'}));
        final told = <String>[];
        sut.onCreateRefused = (exercise) {
          told.add(exercise.id);
          return true;
        };

        await sut.makeExercise(mine);
        await sut.sendOwedCreates();
        await sut.sendOwedCreates();

        expect(sut.lookup(mine.id), isNotNull);
        expect(pending.marked['u1'], {mine.id: PendingExerciseEdit.refused});
        expect(told, [mine.id]);
        expect(errors, [isA<ServerRefusal>()], reason: 'once, not every pass');
        expect(await sut.sendOwedCreates([mine.id]), isFalse, reason: "what names it is the user's, held");
        expect(sut.hasPendingEdits, isFalse);
      },
    );

    test('a pass goes on past a create refused, and stops at one with nothing said of it (#917)', () async {
      final other = Exercise.fromJson({...mine.toMap(), 'id': 'own-10', 'name': 'Sled Push'});
      final third = Exercise.fromJson({...mine.toMap(), 'id': 'own-11', 'name': 'Dip'});
      when(remote.makeExercise(any)).thenThrow(offline);
      for (final each in [mine, other, third]) {
        await sut.makeExercise(each);
        await sut.sendOwedCreates();
      }
      clearInteractions(remote);
      var calls = 0;
      when(remote.makeExercise(any)).thenAnswer((_) async {
        calls++;
        throw calls == 1 ? refusedAs({'code': 'invalid_category'}) : offline;
      });

      await sut.sendOwedCreates();

      expect(calls, 2, reason: 'past the refusal, stopped at the one with no answer');
    });

    test('what names a create waits for the create, never for the pins on it (#917)', () async {
      sut =
          _built(
              Exercises(
                worker: _worker(),
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
                noteService: notes,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.setNote(mine.id, 'Squeeze');
      await pumpEventQueue();
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      notes.hangs = true;
      addTearDown(() => notes.hangs = false);

      // back: the pass for all of them, which a pin on its way never holds
      expect(await sut.sendOwedCreates().timeout(const Duration(seconds: 1)), isTrue);
    });

    test('a pin on one the server refused is held on the device, never sent, and no edit to send (#917)', () async {
      sut =
          _built(
              Exercises(
                worker: _worker(),
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
                noteService: notes,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.setNote(mine.id, 'Squeeze');
      await pumpEventQueue();
      when(remote.makeExercise(any)).thenThrow(refusedAs({'code': 'invalid_category'}));

      await sut.sendOwedCreates();
      await sut.sendPendingEdits();

      expect(notes.sent, isEmpty);
      expect(notes.owing, {mine.id: 'Squeeze'});
      expect(sut.noteFor(mine.id), 'Squeeze');
      expect(sut.hasPendingEdits, isFalse);
    });

    test(
      'numbered for a name taken, it is read again at once, and told once the resend lands, at a later pass (#917)',
      () async {
        final theirs = Exercise.fromJson({...mine.toMap(), 'id': 'own-elsewhere'});
        var calls = 0;
        when(remote.makeExercise(any)).thenAnswer((_) async {
          calls++;
          if (calls == 1) return theirs;
          throw offline;
        });
        final told = <String>[];
        final reread = <Set<String>>[];
        sut
          ..numbered = ((name, number) => '$name ($number)')
          ..onCreateRenamed = ((exercise, {required from}) {
            told.add(exercise.name);
            return true;
          })
          ..onOwnRenamed = reread.add;

        await sut.makeExercise(mine);
        await sut.sendOwedCreates();

        expect(told, isEmpty, reason: "Move history can't merge it yet");
        expect(reread, [
          {mine.id},
        ]);
        expect(pending.marked['u1'], {mine.id: PendingExerciseEdit.created});
        expect(sut.canMoveHistoryOf(sut.lookup(mine.id)!), isFalse);

        when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
        await sut.sendOwedCreates();

        expect(told, ['Cable Fly (2)']);
        expect(sut.canMoveHistoryOf(sut.lookup(mine.id)!), isTrue);
      },
    );

    test('a numbered exercise renamed by the user is never told of its number (#917)', () async {
      final theirs = Exercise.fromJson({...mine.toMap(), 'id': 'own-elsewhere'});
      var calls = 0;
      when(remote.makeExercise(any)).thenAnswer((i) async {
        calls++;
        return switch (calls) {
          1 => theirs,
          _ => i.positionalArguments.first as Exercise,
        };
      });
      final told = <String>[];
      sut
        ..numbered = ((name, number) => '$name ($number)')
        ..onCreateRenamed = ((exercise, {required from}) {
          told.add(exercise.name);
          // no screen yet: it waits
          return false;
        });
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await _settled(sut);
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      when(remote.getOwnExercises()).thenAnswer((_) async => [sut.lookup(mine.id)!]);

      // renamed by the user before the notice could be shown
      await sut.editExercise(sut.lookup(mine.id)!.renamed('Squat'));
      await _settled(sut);

      expect(
        pending.numberedAt['u1'] ?? const {},
        isEmpty,
        reason: 'nothing of a number left to say, now or at a launch',
      );
    });

    test('a create out past the deadline holds its row, and its late landing settles it (#917)', () {
      fakeAsync((async) {
        final server = <String, Exercise>{};
        final asked = <String>[];
        final late = Completer<void>();
        final replays = _LateReplays(server, asked, late.future);
        final sut =
            _built(
                Exercises(
                  worker: _worker(
                    backoff: const [Duration.zero, Duration(hours: 1)],
                    deadline: const Duration(seconds: 30),
                  ),
                  onError: (_, {stacktrace}) {},
                  remoteService: remote,
                  replayService: replays,
                  remote: access,
                  service: local,
                  libraryService: library,
                  catalogService: catalog,
                  preferenceService: preferences,
                  pendingService: pending,
                ),
              )
              ..userId = 'u1'
              ..isInitialized = true;
        when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
        unawaited(sut.makeExercise(mine));
        async.flushMicrotasks();

        // no answer in its time: the row holds, the worker free for others
        async.elapse(const Duration(seconds: 31));
        // and the first lands, late: its answer settles it
        late.complete();
        async.flushMicrotasks();
        async.elapse(const Duration(minutes: 10));

        expect(asked, [mine.id], reason: 'sent once, never again for its deadline');
        expect(server.keys, [mine.id], reason: 'one row on the server');
        expect(pending.marked['u1'], isEmpty, reason: 'landed');
        sut.dispose();
      });
    });

    test("a long name numbered for one taken still fits the server's limit (#917)", () async {
      final long = Exercise.fromJson({...mine.toMap(), 'name': 'a' * 198});
      final theirs = Exercise.fromJson({...long.toMap(), 'id': 'own-elsewhere'});
      final sent = <String>[];
      when(remote.makeExercise(any)).thenAnswer((i) async {
        final asked = i.positionalArguments.first as Exercise;
        sent.add(asked.name);
        return switch (sent.length) {
          1 => theirs,
          _ => asked,
        };
      });
      sut.numbered = (name, number) => '$name ($number)';

      await sut.makeExercise(long);
      await sut.sendOwedCreates();

      expect(sent.last.length, lessThanOrEqualTo(200));
      expect(sent.last, endsWith(' (2)'));
    });

    test('a pass waiting for the namer still has what holds it read the number put on it so far (#917)', () async {
      final theirs = Exercise.fromJson({...mine.toMap(), 'id': 'own-elsewhere'});
      final second = Exercise.fromJson({...mine.toMap(), 'name': 'Cable Fly (2)', 'id': 'own-elsewhere-2'});
      var calls = 0;
      when(remote.makeExercise(any)).thenAnswer((_) async {
        calls++;
        return switch (calls) {
          1 => theirs,
          _ => second,
        };
      });
      final reread = <Set<String>>[];
      // the namer the app's copy, gone after the first number: the pass waits
      sut
        ..numbered = ((name, number) {
          sut.numbered = null;
          return '$name ($number)';
        })
        ..onOwnRenamed = reread.add;

      await sut.makeExercise(mine);
      await sut.sendOwedCreates();

      expect(reread, [
        {mine.id},
      ], reason: 'numbered once, and waiting: what holds it reads the number');
    });

    test('a number is forgotten only once it is said: one no screen could show is said at the next (#917)', () async {
      final theirs = Exercise.fromJson({...mine.toMap(), 'id': 'own-elsewhere'});
      var calls = 0;
      when(remote.makeExercise(any)).thenAnswer((i) async {
        calls++;
        return switch (calls) {
          1 => theirs,
          _ => i.positionalArguments.first as Exercise,
        };
      });
      final told = <String>[];
      var showable = false;
      sut
        ..numbered = ((name, number) => '$name ($number)')
        ..onCreateRenamed = ((exercise, {required from}) {
          if (!showable) return false;
          told.add(exercise.name);
          return true;
        });

      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      expect(told, isEmpty);
      expect(pending.numberedAt['u1'], {mine.id: 'Cable Fly'}, reason: 'kept until it is said');

      showable = true;
      await sut.sendPendingEdits();

      expect(told, ['Cable Fly (2)']);
      expect(pending.numberedAt['u1'] ?? const {}, isEmpty);
    });

    test('a name the user gave meanwhile, taken too, is the one numbered (#917)', () async {
      final gate = Completer<Exercise>();
      final sent = <String>[];
      when(remote.makeExercise(any)).thenAnswer((i) {
        final exercise = i.positionalArguments.first as Exercise;
        sent.add(exercise.name);
        if (sent.length == 1) return gate.future;
        return Future.value(switch (exercise.name) {
          'Low Fly' => Exercise.fromJson({...exercise.toMap(), 'id': 'elsewhere'}),
          _ => exercise,
        });
      });
      sut.numbered = (name, number) => '$name ($number)';

      await sut.makeExercise(mine);
      await pumpEventQueue();
      await sut.editExercise(mine.renamed('Low Fly'));
      gate.complete(Exercise.fromJson({...mine.toMap(), 'id': 'elsewhere-0'}));
      await sut.sendOwedCreates();

      expect(sent, ['Cable Fly', 'Low Fly', 'Low Fly (2)']);
    });

    test('a second init keeps the row held when the mirror reads it the same (#917)', () async {
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await _settled(sut);
      final held = sut.lookup(mine.id)!;
      when(
        local.getExercises(userId: anyNamed('userId')),
      ).thenAnswer((_) async => (null, [Exercise.fromJson(held.toMap())]));

      await sut.init();

      expect(identical(sut.lookup(mine.id), held), isTrue, reason: 'a re-read is no edit');
    });

    test('a name the user made while the create was out is never the number picked (#917)', () async {
      final gate = Completer<Exercise>();
      when(remote.makeExercise(any)).thenAnswer((i) {
        final exercise = i.positionalArguments.first as Exercise;
        if (exercise.id == mine.id && exercise.name == 'Cable Fly') return gate.future;
        return Future.value(exercise);
      });
      sut.numbered = (name, number) => '$name ($number)';

      await sut.makeExercise(mine);
      await pumpEventQueue();
      // made by the user while the create is out
      await sut.makeExercise(Exercise.fromJson({...mine.toMap(), 'id': 'own-11', 'name': 'Cable Fly (2)'}));
      gate.complete(Exercise.fromJson({...mine.toMap(), 'id': 'elsewhere'}));
      await sut.sendOwedCreates();

      expect(sut.lookup(mine.id)?.name, 'Cable Fly (3)');
    });

    test('an exercise edited while a pass is out, after the pass tried it, gets a pass of its own (#917)', () async {
      final other = Exercise.fromJson({...mine.toMap(), 'id': 'own-10', 'name': 'Sled Push'});
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.makeExercise(other);
      await sut.sendOwedCreates();
      final gate = Completer<Exercise>();
      var refusedOnce = false;
      when(remote.makeExercise(any)).thenAnswer((i) async {
        final sent = i.positionalArguments.first as Exercise;
        if (sent.id == other.id) return gate.future;
        if (!refusedOnce) {
          refusedOnce = true;
          throw refusedAs({'code': 'invalid_target'});
        }
        return sent;
      });

      final pass = sut.sendOwedCreates();
      await pumpEventQueue();
      // the first was refused, the pass is out on the second: fixed now
      await sut.editExercise(mine.renamed('Cable Fly, fixed'));
      gate.complete(other);
      await pass;
      await sut.sendOwedCreates();

      expect(pending.marked['u1'], isEmpty);
    });

    test('an answer that is no refusal of the create leaves it owed, to ask again (#917)', () async {
      when(remote.makeExercise(any)).thenThrow(const FormatException('unreadable'));
      final told = <bool>[];
      sut.onCreateRefused = (_) {
        told.add(true);
        return true;
      };

      await sut.makeExercise(mine);
      await sut.sendOwedCreates();

      expect(pending.marked['u1'], {mine.id: PendingExerciseEdit.created});
      expect(told, isEmpty);
    });

    test('a unit set on one the server has yet to have goes up once it does (#917)', () async {
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      when(remote.saveUnitPreference(any, any)).thenAnswer((_) async {});

      await sut.setUnit(mine, .imperial);
      verifyNever(remote.saveUnitPreference(any, any));

      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.sendOwedCreates();
      verify(remote.saveUnitPreference(mine.id, .imperial)).called(1);
    });

    test('archived before its create went, the archive goes after it (#917)', () async {
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.archive(mine);
      await _settled(sut);
      await sut.sendOwedCreates();

      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.sendOwedCreates();

      // the create carries no archive: it goes after, now (#917)
      final edited = verify(remote.editExercise(captureAny)).captured.single as Exercise;
      expect(edited.isArchived, isTrue);
      expect(pending.marked['u1'], isEmpty);
    });

    test('a pass under way is joined, not queued again (#917)', () async {
      final gate = Completer<Exercise>();
      when(remote.makeExercise(any)).thenAnswer((_) => gate.future);
      await sut.makeExercise(mine);

      final waits = [
        sut.sendOwedCreates([mine.id]),
        sut.sendOwedCreates([mine.id]),
        sut.sendOwedCreates(),
      ];
      gate.complete(mine);
      expect(await Future.wait(waits), [true, true, true]);
      verify(remote.makeExercise(any)).called(1);
    });

    test('what names one still owed may not go; what names others may (#917)', () async {
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();

      expect(await sut.sendOwedCreates([mine.id]), isFalse);
      expect(await sut.sendOwedCreates(['bench']), isTrue);
    });

    test('a create the server already had answers its older copy, and the edit goes after it (#917)', () async {
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.editExercise(mine.renamed('Low Cable Fly'));
      await _settled(sut);
      await sut.sendOwedCreates();
      // the first create landed, its answer lost: the server keeps the old name
      when(remote.makeExercise(any)).thenAnswer((_) async => mine);
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);

      await sut.sendOwedCreates();

      // the edit goes after it at once, not at the next resume (#917)
      final edited = verify(remote.editExercise(captureAny)).captured.single as Exercise;
      expect(edited.name, 'Low Cable Fly');
      expect(pending.marked['u1'], isEmpty);
    });

    test('an edit owed when the create lands that gets no answer stays owed (#917)', () async {
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.editExercise(mine.renamed('Low Cable Fly'));
      await _settled(sut);
      await sut.sendOwedCreates();
      when(remote.makeExercise(any)).thenAnswer((_) async => mine);
      when(remote.editExercise(any)).thenThrow(offline);

      await sut.sendOwedCreates();

      expect(pending.marked['u1'], {mine.id: PendingExerciseEdit.renamed});
    });

    test('a create the server says it already had is followed by the edit it was (#917)', () async {
      final replays = _Replays()..created = false;
      sut =
          _built(
              Exercises(
                worker: _worker(),
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
                replayService: replays,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;

      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();

      verify(remote.editExercise(any)).called(1);
      expect(pending.marked['u1'], isEmpty);
    });

    test('a pass stops at the first create with no answer (#917)', () async {
      final other = Exercise.fromJson({...mine.toMap(), 'id': 'own-10', 'name': 'Sled Push'});
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.makeExercise(other);
      await sut.sendOwedCreates();
      clearInteractions(remote);

      await sut.sendOwedCreates();

      verify(remote.makeExercise(any)).called(1);
    });

    test('a pin on one the server has yet to have goes up once it does (#917)', () async {
      sut =
          _built(
              Exercises(
                worker: _worker(),
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
                noteService: notes,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.setNote(mine.id, 'Squeeze');
      await pumpEventQueue();
      expect(notes.sent, isEmpty);

      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.sendOwedCreates();
      await pumpEventQueue();

      expect(notes.sent, [(mine.id, 'Squeeze')]);
    });

    for (final (shape, error, refused) in [
      ('with no answer', Exception('Connection failed'), false),
      ('a 401 a reauth could not mend', refusedAs({'code': 'unauthorized'}, status: 401), false),
      ('a timeout', TimeoutException('slow'), false),
      ('a 2xx this build could not read', const FormatException('unreadable'), false),
      ('a 400', refusedAs({'code': 'invalid_category'}), true),
      ('a 404', refusedAs({'code': 'unknown_target'}, status: 404), true),
      ('a 413', refusedAs({'code': 'too_large'}, status: 413), true),
    ]) {
      test('a create answered $shape is ${refused ? 'refused' : 'kept owed'} (#917)', () async {
        when(remote.makeExercise(any)).thenThrow(error);

        await sut.makeExercise(mine);
        await sut.sendOwedCreates();

        expect(pending.marked['u1'], {mine.id: refused ? PendingExerciseEdit.refused : PendingExerciseEdit.created});
      });
    }

    test('renamed for a name taken, it keeps an edit made while the create was out (#917)', () async {
      final theirs = Exercise.fromJson({...mine.toMap(), 'id': 'own-elsewhere'});
      final gate = Completer<Exercise>();
      final sent = <Exercise>[];
      when(remote.makeExercise(any)).thenAnswer((i) {
        sent.add(i.positionalArguments.first as Exercise);
        return sent.length == 1 ? gate.future : Future.value(sent.last);
      });
      sut.numbered = (name, number) => '$name ($number)';

      await sut.makeExercise(mine);
      await pumpEventQueue();
      await sut.editExercise(mine.withInstructions('Slow on the way back'));
      gate.complete(theirs);
      await sut.sendOwedCreates();

      expect(sent.last.name, 'Cable Fly (2)');
      expect(sent.last.instructions, 'Slow on the way back');
      expect(sut.lookup(mine.id)?.instructions, 'Slow on the way back');
    });

    test('a rename the user made while the create was out is the name it goes under (#917)', () async {
      final theirs = Exercise.fromJson({...mine.toMap(), 'id': 'own-elsewhere'});
      final gate = Completer<Exercise>();
      final sent = <Exercise>[];
      when(remote.makeExercise(any)).thenAnswer((i) {
        sent.add(i.positionalArguments.first as Exercise);
        return sent.length == 1 ? gate.future : Future.value(sent.last);
      });
      sut.numbered = (name, number) => '$name ($number)';

      await sut.makeExercise(mine);
      await pumpEventQueue();
      await sut.editExercise(mine.renamed('Low Cable Fly'));
      gate.complete(theirs);
      await sut.sendOwedCreates();

      expect(sent.last.name, 'Low Cable Fly');
    });

    test('a number the server also has taken is remembered, not tried again (#917)', () async {
      final sent = <String>[];
      when(remote.makeExercise(any)).thenAnswer((i) async {
        final exercise = i.positionalArguments.first as Exercise;
        sent.add(exercise.name);
        return switch (exercise.name) {
          'Cable Fly' || 'Cable Fly (2)' || 'Cable Fly (3)' => Exercise.fromJson({
            ...exercise.toMap(),
            'id': 'elsewhere-${sent.length}',
          }),
          _ => exercise,
        };
      });
      // a namer that offers one the server took once already
      sut.numbered = (name, number) => number == 4 ? '$name (2)' : '$name ($number)';

      await sut.makeExercise(mine);
      await sut.sendOwedCreates();

      expect(sent, ['Cable Fly', 'Cable Fly (2)', 'Cable Fly (3)', 'Cable Fly (5)']);
    });

    test('with no namer, one whose name is taken stays owed, never refused (#917)', () async {
      final theirs = Exercise.fromJson({...mine.toMap(), 'id': 'own-elsewhere'});
      when(remote.makeExercise(any)).thenAnswer((_) async => theirs);
      final told = <String>[];
      sut.onCreateRefused = (exercise) {
        told.add(exercise.id);
        return true;
      };

      await sut.makeExercise(mine);
      await sut.sendOwedCreates();

      expect(pending.marked['u1'], {mine.id: PendingExerciseEdit.created});
      expect(told, isEmpty);
    });

    test("an offline launch's own leg reads the account without waiting on what it owes (#917)", () async {
      sut = _built(
        Exercises(
          worker: _worker(),
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          pendingService: pending,
          noteService: notes,
        ),
      )..userId = 'u1';
      final owed = [
        for (var i = 0; i < 3; i++) Exercise.fromJson({...mine.toMap(), 'id': 'owed-$i', 'name': 'Owed $i'}),
      ];
      when(local.getExercises(userId: 'u1')).thenAnswer((_) async => (null, [...owed, ex('Bench Press')]));
      pending.marked['u1'] = {for (final each in owed) each.id: PendingExerciseEdit.created};
      for (var i = 0; i < 5; i++) {
        notes.owing['pin-$i'] = 'note $i';
      }
      when(remote.makeExercise(any)).thenAnswer((_) => Completer<Exercise>().future);
      notes.hangs = true;

      await sut.init();
      await sut.refreshing!.timeout(const Duration(seconds: 2));

      expect(sut.isInitialized, isTrue);
    });

    test('once gone, the exercises tell nobody (#917)', () async {
      sut.dispose();

      expect(sut.notifyListeners, returnsNormally);
    });

    test('what names it waits for it', () async {
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);

      await sut.sendOwedCreates();

      expect(pending.marked['u1'], isEmpty);
    });

    group("a launch that can't read its marks", () {
      Exercises launch({OwedUnitService? units}) => _built(
        Exercises(
          worker: _worker(),
          onError: (e, {stacktrace}) => errors.add(e as Object),
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          pendingService: pending,
          unitService: units,
        ),
      )..userId = 'u1';

      setUp(() {
        pending.marked['u1'] = {mine.id: PendingExerciseEdit.created};
        when(local.getExercises(userId: 'u1')).thenAnswer((_) async => (null, [mine]));
        when(remote.getOwnExercises()).thenAnswer((_) async => <Exercise>[]);
        when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      });

      test('holds what names its own exercises, sends nothing of them, and goes once it can (#917)', () async {
        pending.fails = true;
        final sut = launch();
        await sut.init();
        await sut.refreshing;

        expect(await sut.sendOwedCreates([mine.id]), isFalse, reason: 'it may be one the server has yet to have');
        expect(await sut.sendOwedCreates(['bench']), isTrue, reason: "the library's is on the server");
        expect(sut.lookup(mine.id), isNotNull);
        verifyNever(remote.editExercise(any));

        pending.fails = false;
        expect(await sut.sendOwedCreates([mine.id]), isTrue);
        verify(remote.makeExercise(argThat(predicate<Exercise>((each) => each.id == mine.id)))).called(1);
      });

      test('an edit then goes with the create, never as an edit (#917)', () async {
        pending.fails = true;
        final sut = launch();
        await sut.init();
        await sut.refreshing;
        pending.fails = false;

        await sut.editExercise(mine.renamed('Cable Flye'));
        await _settled(sut);
        await pumpEventQueue();

        verifyNever(remote.editExercise(any));
        verify(remote.makeExercise(argThat(predicate<Exercise>((each) => each.name == 'Cable Flye')))).called(1);
      });

      test('a resume reads them again, owed edits or not, and what names its own goes (#917)', () async {
        pending.fails = true;
        final sut = launch();
        await sut.init();
        await sut.refreshing;
        pending.fails = false;

        await sut.resume();

        verify(remote.makeExercise(argThat(predicate<Exercise>((each) => each.id == mine.id)))).called(1);
      });

      test('a unit set on its own exercise waits for them (#917)', () async {
        pending.fails = true;
        final sut = launch();
        await sut.init();
        await sut.refreshing;

        await sut.setUnit(mine, .imperial);

        verifyNever(remote.saveUnitPreference(any, any));
      });

      test("the library's history can still be moved (#917)", () async {
        pending.fails = true;
        final sut = _built(
          Exercises(
            worker: _worker(),
            remoteService: remote,
            remote: access,
            service: local,
            libraryService: library,
            catalogService: catalog,
            preferenceService: preferences,
            pendingService: pending,
            moveService: moves,
          ),
        )..userId = 'u1';
        await sut.init();
        await sut.refreshing;

        expect(sut.canMoveHistoryOf(ex('Bench Press')), isTrue);
        expect(sut.canMoveHistoryOf(mine), isFalse);
      });

      test('an anonymous edit never asks for them (#917)', () async {
        access.account = false;
        addTearDown(() => access.account = true);
        pending.fails = true;
        final sut = launch();
        await sut.init();

        await expectLater(sut.editExercise(mine.renamed('Cable Flye')), completes);
      });

      test("a unit set on its own exercise is owed until they're read, never dropped (#917)", () async {
        final units = _Units();
        pending.fails = true;
        final sut = launch(units: units);
        await sut.init();
        await sut.refreshing;

        await sut.setUnit(mine, .imperial);

        expect(units.owing, {mine.id});
      });

      test('a mark settled while they are read again is not put back by the read (#917)', () async {
        final other = Exercise.fromJson({...mine.toMap(), 'id': 'own-10', 'name': 'Sled Push'});
        pending.fails = true;
        final sut = launch();
        await sut.init();
        await sut.refreshing;
        pending.fails = false;
        // made now, its create out
        final out = Completer<Exercise>();
        var sends = 0;
        when(remote.makeExercise(any)).thenAnswer((i) {
          if ((i.positionalArguments.first as Exercise).id == other.id) sends++;
          return out.future;
        });
        await sut.makeExercise(other);
        await pumpEventQueue();
        // read again, from a mirror that still owes it; it lands meanwhile
        final gate = Completer<void>();
        pending.readGate = gate;
        final reading = sut.sendOwedCreates([mine.id]);
        await pumpEventQueue();
        out.complete(other);
        await pumpEventQueue();
        expect(pending.marked['u1']?[other.id], isNull, reason: 'landed');
        gate.complete();
        await reading;

        await sut.sendOwedCreates();
        expect(sends, 1, reason: 'landed, never owed again');
      });

      test("a new session's own exercises are none of the last one's unread marks (#917)", () async {
        pending.fails = true;
        final sut = launch();
        await sut.init();
        await sut.refreshing;
        pending.fails = false;
        sut
          ..onSignOut()
          ..userId = 'u2'
          ..isInitialized = true;
        final theirs = Exercise.fromJson({...mine.toMap(), 'id': 'own-u2', 'name': 'Low Fly'});
        when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
        when(remote.saveUnitPreference(any, any)).thenAnswer((_) async {});
        await sut.makeExercise(theirs);
        await pumpEventQueue();

        await sut.setUnit(theirs, .imperial);

        verify(remote.saveUnitPreference(theirs.id, .imperial)).called(1);
      });

      test("a pin owed on one the device couldn't read its own exercises for is held too (#917)", () async {
        pending.fails = true;
        when(local.getExercises(userId: 'u1')).thenThrow(StateError('locked'));
        notes.owing['own-elsewhere'] = 'Squeeze';
        final sut = _built(
          Exercises(
            worker: _worker(),
            remoteService: remote,
            remote: access,
            service: local,
            libraryService: library,
            catalogService: catalog,
            preferenceService: preferences,
            pendingService: pending,
            noteService: notes,
          ),
        )..userId = 'u1';
        await sut.init();
        await sut.refreshing;
        await pumpEventQueue();

        expect(notes.sent, isEmpty, reason: 'it may be one the server has yet to have');
      });

      test('read late, they tell who reads them: Move history comes up on a page left open (#917)', () async {
        pending.fails = true;
        final sut = launch();
        await sut.init();
        await sut.refreshing;
        pending.fails = false;
        final probe = ListenerProbe()..attach(sut);

        await sut.sendOwedCreates(['bench']);

        expect(probe.notifications, greaterThan(0));
      });

      test('numbers that cannot be read cost no marks (#917)', () async {
        pending.numberedFails = true;
        when(remote.makeExercise(any)).thenThrow(offline);
        final sut = launch();
        await sut.init();
        await sut.refreshing;

        expect(await sut.sendOwedCreates([mine.id]), isFalse);
      });
    });

    test('a number that landed and was never said is said at the next launch (#917)', () async {
      // the last launch numbered it, it landed, and the app closed before a
      // screen could say so
      final numbered = Exercise.fromJson({...mine.toMap(), 'name': 'Cable Fly (2)'});
      pending
        ..marked['u1'] = {}
        ..numberedAt['u1'] = {mine.id: 'Cable Fly'};
      when(local.getExercises(userId: 'u1')).thenAnswer((_) async => (null, [numbered]));
      when(remote.getOwnExercises()).thenAnswer((_) async => [numbered]);
      final told = <String>[];
      final sut = _built(
        Exercises(
          worker: _worker(),
          onError: (_, {stacktrace}) {},
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          pendingService: pending,
        ),
      )..userId = 'u1';
      addTearDown(sut.dispose);
      sut.onCreateRenamed = (exercise, {required from}) {
        told.add(exercise.name);
        return true;
      };

      await sut.init();

      expect(told, ['Cable Fly (2)']);
    });

    test('a create taken for a name, its numbers unread, is never numbered on its number (#917)', () async {
      final numbered = Exercise.fromJson({...mine.toMap(), 'name': 'Cable Fly (2)'});
      final theirs = Exercise.fromJson({...numbered.toMap(), 'id': 'own-elsewhere'});
      pending
        ..marked['u1'] = {mine.id: PendingExerciseEdit.created}
        ..numberedAt['u1'] = {mine.id: 'Cable Fly'}
        ..numberedFails = true;
      when(local.getExercises(userId: 'u1')).thenAnswer((_) async => (null, [numbered]));
      when(remote.getOwnExercises()).thenAnswer((_) async => <Exercise>[]);
      // the first send out until the numbers can be read; taken, it answers
      final answered = Completer<Exercise>();
      final sent = <String>[];
      when(remote.makeExercise(any)).thenAnswer((i) {
        final asked = i.positionalArguments.first as Exercise;
        sent.add(asked.name);
        return switch (sent.length) {
          1 => answered.future,
          _ => Future.value(asked),
        };
      });
      final sut = _built(
        Exercises(
          worker: _worker(),
          onError: (_, {stacktrace}) {},
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          pendingService: pending,
        ),
      )..userId = 'u1';
      addTearDown(sut.dispose);
      sut.numbered = (name, number) => '$name ($number)';
      await sut.init();
      await sut.refreshing;
      while (sent.isEmpty) {
        await pumpEventQueue();
      }
      // readable again by the time the server answers that the name is taken
      pending.numberedFails = false;
      answered.complete(theirs);
      await _settled(sut);

      expect(sent, ['Cable Fly (2)', 'Cable Fly (3)'], reason: 'numbered from the name the user gave');
    });

    test('a unit owed with nothing else to carry it is sent on resume (#917)', () async {
      final units = _Units()..owing.add(mine.id);
      pending.marked['u1'] = {};
      when(local.getExercises(userId: 'u1')).thenAnswer((_) async => (null, [mine]));
      when(local.getExerciseUnits('u1')).thenAnswer((_) async => {mine.id: MeasurementUnit.imperial});
      when(remote.getOwnExercises()).thenAnswer((_) async => [mine]);
      when(remote.saveUnitPreference(any, any)).thenThrow(offline);
      final sut = _built(
        Exercises(
          worker: _worker(),
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          pendingService: pending,
          unitService: units,
        ),
      )..userId = 'u1';
      await sut.init();
      await sut.refreshing;
      when(remote.saveUnitPreference(any, any)).thenAnswer((_) async {});

      expect(sut.hasPendingEdits, isTrue);
      await sut.sendPendingEdits();

      expect(units.owing, isEmpty);
    });

    test("a rename made while a landed create's unit is out is not marked down by the unit failing (#917)", () async {
      final units = _Units();
      final sut =
          _built(
              Exercises(
                worker: _worker(),
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
                unitService: units,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      when(remote.makeExercise(any)).thenThrow(offline);
      await sut.makeExercise(mine);
      await sut.sendOwedCreates();
      await sut.setUnit(mine, .imperial);
      final unitOut = Completer<void>();
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      when(remote.saveUnitPreference(any, any)).thenAnswer((_) => unitOut.future);
      when(remote.editExercise(any)).thenThrow(offline);

      final sending = sut.sendOwedCreates();
      await pumpEventQueue();
      await sut.editExercise(mine.renamed('Cable Flye'));
      unitOut.completeError(offline);
      await sending;

      expect(pending.marked['u1'], {mine.id: PendingExerciseEdit.renamed});
    });
  });

  group('editExercise (#616)', () {
    late _Renames renames;
    final own = Exercise.fromJson({
      'id': 'own-1',
      'name': 'Landmine Press',
      'category': 'Barbell',
      'target': 'Shoulders',
      'own': 1,
    });

    setUp(() async {
      renames = _Renames();
      sut = _built(
        Exercises(
          worker: _worker(),
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          renameService: renames,
        ),
      )..userId = 'u1';
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      await sut.makeExercise(own);
      await sut.sendOwedCreates();
      clearInteractions(remote);
    });

    test('a new name goes through the rename', () async {
      await sut.editExercise(own.renamed('Half-kneeling Press'));
      await _settled(sut);

      expect(renames.sent.single.name, 'Half-kneeling Press');
      verifyNever(remote.editExercise(any));
      expect(sut.lookup(own.id)?.name, 'Half-kneeling Press');
    });

    test('an edit that keeps the name never sends one', () async {
      await sut.editExercise(own.copyWith(target: .chest));
      await _settled(sut);

      expect(renames.sent, isEmpty);
      verify(remote.editExercise(any)).called(1);
    });

    test('archiving acts on the current copy, not the one it was handed', () async {
      await sut.editExercise(own.renamed('Half-kneeling Press'));
      await _settled(sut);

      await sut.archive(own);
      await _settled(sut);

      final archived = verify(remote.editExercise(captureAny)).captured.single as Exercise;
      expect(archived.name, 'Half-kneeling Press');
      expect(archived.isArchived, isTrue);
    });

    test('an edit the device cannot store leaves the lists as they were (#840)', () async {
      await sut.archive(own);
      await _settled(sut);
      when(local.storeExercises(any, userId: anyNamed('userId'))).thenThrow(StateError('disk'));
      addTearDown(() => when(local.storeExercises(any, userId: anyNamed('userId'))).thenAnswer((_) async {}));

      await expectLater(sut.unarchive(own), throwsStateError);

      expect(sut.archived.map((each) => each.id), [own.id], reason: 'still archived, as the store has it');
      expect(sut.lookup(own.id)?.isArchived, isTrue);
    });
  });

  group('an edit with the server out of reach (#616)', () {
    late _Renames renames;
    late _Pending pending;
    final own = Exercise.fromJson({
      'id': 'own-1',
      'name': 'Landmine Press',
      'category': 'Barbell',
      'target': 'Shoulders',
      'own': 1,
    });
    final offline = Exception('Connection failed');

    setUp(() async {
      renames = _Renames();
      pending = _Pending();
      sut = _built(
        Exercises(
          worker: _worker(),
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          renameService: renames,
          pendingService: pending,
        ),
      )..userId = 'u1';
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      when(remote.getOwnExercises()).thenAnswer((_) async => [own]);
      await sut.makeExercise(own);
      await sut.sendOwedCreates();
      sut.isInitialized = true;
      clearInteractions(remote);
      clearInteractions(local);
    });

    tearDown(() => access.account = true);

    test('a rename sticks, is marked, and reaches the server on the next sync', () async {
      renames.failure = offline;
      await sut.editExercise(own.renamed('Half-kneeling Press'));
      await _settled(sut);

      expect(sut.lookup(own.id)?.name, 'Half-kneeling Press');
      expect(pending.marked['u1'], {own.id: PendingExerciseEdit.renamed});
      expect(sut.hasPendingEdits, isTrue);

      // still out of reach: the device's copy stands, and nothing is reported
      await sut.sendPendingEdits();
      expect(sut.lookup(own.id)?.name, 'Half-kneeling Press');
      expect(pending.marked['u1'], {own.id: PendingExerciseEdit.renamed});

      renames.failure = null;
      await sut.sendPendingEdits();

      expect(renames.sent.single.name, 'Half-kneeling Press');
      expect(sut.lookup(own.id)?.name, 'Half-kneeling Press');
      expect(pending.marked['u1'], isEmpty);
      expect(sut.hasPendingEdits, isFalse);
      final stored = verify(local.storeExercises(captureAny, userId: 'u1')).captured.last as Iterable<Exercise>;
      expect(stored.single.name, 'Half-kneeling Press');
    });

    test('a relaunch reads the mark, and the sync sends the edit before it takes the list', () async {
      renames.failure = offline;
      await sut.editExercise(own.renamed('Half-kneeling Press'));
      await _settled(sut);
      renames.failure = null;

      final relaunched = _built(
        Exercises(
          worker: _worker(),
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          renameService: renames,
          pendingService: pending,
        ),
      )..userId = 'u1';
      when(local.getExercises(userId: 'u1')).thenAnswer(
        (_) async => (null, [own.renamed('Half-kneeling Press')]),
      );
      when(local.getExerciseUnits('u1')).thenAnswer((_) async => {});
      await relaunched.init();

      expect(renames.sent.single.name, 'Half-kneeling Press');
      expect(relaunched.lookup(own.id)?.name, 'Half-kneeling Press');
      expect(pending.marked['u1'], isEmpty);
    });

    test('a rename refused for a name taken costs the name only, and the user hears so (#917)', () async {
      final told = <(String, String)>[];
      sut.onRenameRefused = (exercise, {required taken}) {
        told.add((exercise.name, taken));
        return true;
      };
      renames.failure = const _NameTaken();

      await sut.editExercise(own.renamed('Sled Push').copyWith(target: .chest));
      expect(sut.lookup(own.id)?.name, 'Sled Push', reason: 'an edit never waits on the server');
      await _settled(sut);

      final sent = verify(remote.editExercise(captureAny)).captured.last as Exercise;
      expect((sent.name, sent.target), ('Landmine Press', Target.chest));
      expect((sut.lookup(own.id)?.name, sut.lookup(own.id)?.target), ('Landmine Press', Target.chest));
      expect(told, [('Landmine Press', 'Sled Push')]);
      expect(pending.marked['u1'] ?? const {}, isEmpty);
    });

    test('a rename refused later for a name taken goes under the name the account has, said once (#917)', () async {
      renames.failure = offline;
      await sut.editExercise(own.renamed('Sled Push').copyWith(target: .chest));
      await _settled(sut);
      final told = <(String, String)>[];
      sut.onRenameRefused = (exercise, {required taken}) {
        told.add((exercise.name, taken));
        return true;
      };
      renames.failure = const _NameTaken();

      final renamed = await sut.sendPendingEdits();

      expect(renamed, {own.id}, reason: 'the holders of a copy read it again');
      final sent = verify(remote.editExercise(captureAny)).captured.last as Exercise;
      expect((sent.name, sent.target), ('Landmine Press', Target.chest));
      expect((sut.lookup(own.id)?.name, sut.lookup(own.id)?.target), ('Landmine Press', Target.chest));
      expect(told, [('Landmine Press', 'Sled Push')]);
      expect(pending.marked['u1'], isEmpty);
    });

    test("an edit saved while the last one's mark is being settled stays owed (#917)", () async {
      final settling = Completer<void>();
      pending.settleGate = settling;
      await sut.editExercise(own.copyWith(target: .chest));
      await pumpEventQueue();
      // edited again while the mirror settles the first, which landed
      when(remote.editExercise(any)).thenThrow(offline);
      final editing = sut.editExercise(own.copyWith(target: .legs));
      await pumpEventQueue();
      settling.complete();
      await editing;
      await _settled(sut);

      expect(pending.marked['u1'], {own.id: PendingExerciseEdit.named});
      expect(sut.hasPendingEdits, isTrue);
    });

    test('an edit that times out stays owed, backed off as later: never read as out of reach (#917)', () async {
      // a timeout proves nothing of the network: backed off, not a stop
      sut = _built(
        Exercises(
          worker: _worker(backoff: const [Duration(hours: 1)]),
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          renameService: renames,
          pendingService: pending,
        ),
      )..userId = 'u1';
      await sut.makeExercise(own);
      await sut.sendOwedCreates();
      sut.isInitialized = true;
      clearInteractions(remote);
      when(remote.editExercise(any)).thenThrow(TimeoutException('slow'));

      await sut.editExercise(own.copyWith(target: .chest));
      await _settled(sut);

      verify(remote.editExercise(any)).called(1);
      expect(pending.marked['u1'], {own.id: PendingExerciseEdit.named});
    });

    test("an edit this build can't send is held for the next resume, never tried again behind (#917)", () async {
      // no wait after a failure that may pass: one read as such would be
      // tried again at once, for good
      sut = _built(
        Exercises(
          worker: _worker(backoff: const [Duration.zero]),
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          renameService: renames,
          pendingService: pending,
        ),
      )..userId = 'u1';
      await sut.makeExercise(own);
      await sut.sendOwedCreates();
      sut.isInitialized = true;
      clearInteractions(remote);
      when(remote.editExercise(any)).thenThrow(TypeError());

      await sut.editExercise(own.copyWith(target: .chest));
      await _settled(sut);

      verify(remote.editExercise(any)).called(1);
      expect(pending.marked['u1'], {own.id: PendingExerciseEdit.named});
    });

    test('an edit that kept the name never undoes a rename made elsewhere', () async {
      when(remote.editExercise(any)).thenThrow(offline);
      await sut.editExercise(own.copyWith(target: .chest));
      await _settled(sut);
      expect(pending.marked['u1'], {own.id: PendingExerciseEdit.named});
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      when(remote.getOwnExercises()).thenAnswer((_) async => [own.renamed('Half-kneeling Press')]);
      clearInteractions(remote);

      final renamed = await sut.sendPendingEdits();

      expect(renames.sent, isEmpty);
      final sent = verify(remote.editExercise(captureAny)).captured.single as Exercise;
      expect(sent.target, Target.chest);
      expect(sut.lookup(own.id)?.name, 'Half-kneeling Press');
      expect(sut.lookup(own.id)?.target, Target.chest);
      expect(renamed, {own.id});
      expect(pending.marked['u1'], isEmpty);
    });

    test('any other refusal of an unsent rename drops the edit for the server\'s copy, and is reported', () async {
      final reported = <Object>[];
      sut = _built(
        Exercises(
          worker: _worker(),
          onError: (error, {stacktrace}) => reported.add(error as Object),
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          renameService: renames,
          pendingService: pending,
        ),
      )..userId = 'u1';
      await sut.makeExercise(own);
      await sut.sendOwedCreates();
      sut.isInitialized = true;
      renames.failure = offline;
      await sut.editExercise(own.renamed('Sled Push'));
      await _settled(sut);
      // a refusal of the row: an unreadable reply is no word on it (#917)
      renames.failure = refusedAs({'code': 'invalid_name'});
      clearInteractions(remote);

      await sut.sendPendingEdits();

      verifyNever(remote.editExercise(any));
      expect(reported.single, isA<ServerRefusal>());
      expect(sut.lookup(own.id)?.name, 'Landmine Press');
      expect(pending.marked['u1'], isEmpty);
    });

    test('a mark on an exercise the account no longer lists is dropped', () async {
      renames.failure = offline;
      await sut.editExercise(own.renamed('Half-kneeling Press'));
      await _settled(sut);
      when(remote.getOwnExercises()).thenAnswer((_) async => []);

      await sut.sendPendingEdits();

      expect(pending.marked['u1'], isEmpty);
      expect(sut.hasPendingEdits, isFalse);
    });

    test('an edit saved while the list is on its way is not undone by it', () async {
      final other = Exercise.fromJson({
        'id': 'own-2',
        'name': 'Sled Push',
        'category': 'Machine',
        'target': 'Legs',
        'own': 1,
      });
      await sut.makeExercise(other);
      await sut.sendOwedCreates();
      renames.failure = offline;
      await sut.editExercise(own.renamed('Half-kneeling Press'));
      renames.failure = null;
      final list = Completer<Iterable<Exercise>>();
      when(remote.getOwnExercises()).thenAnswer((_) => list.future);

      final sending = sut.sendPendingEdits();
      await sut.editExercise(other.renamed('Prowler Push'));
      list.complete([own, other]);
      await sending;

      expect(sut.lookup(other.id)?.name, 'Prowler Push');
      expect(sut.lookup(own.id)?.name, 'Half-kneeling Press');
    });

    test('a unit the server lists is banked; the kept copy\'s old one is not', () async {
      final imperial = Exercise.fromJson({...own.toMap(), 'unitSystem': 'imperial'});
      renames.failure = offline;
      await sut.editExercise(imperial.renamed('Half-kneeling Press'));
      await _settled(sut);
      renames.failure = null;
      clearInteractions(local);

      await sut.sendPendingEdits();

      verifyNever(local.setExerciseUnit(exerciseName: own.id, userId: 'u1', unit: anyNamed('unit')));
    });

    test('an edit made while an older one is being sent keeps its mark (#616)', () async {
      renames.failure = offline;
      await sut.editExercise(own.renamed('First Name'));
      final sending = Completer<void>();
      renames.gate = sending.future;
      renames.failure = null;

      final resend = sut.sendPendingEdits();
      await pumpEventQueue();
      // the second edit, saved while the first is on its way, and out of reach
      renames
        ..gate = null
        ..failure = offline;
      await sut.editExercise(own.renamed('Second Name'));
      renames.failure = null;
      sending.complete();
      await resend;

      expect(sut.lookup(own.id)?.name, 'Second Name');
      expect(pending.marked['u1'], {own.id: PendingExerciseEdit.renamed});

      await sut.sendPendingEdits();
      expect(renames.sent.last.name, 'Second Name');
      expect(pending.marked['u1'], isEmpty);
    });

    test('an archive made out of reach is kept, marked and sent later, not undone by the list (#616)', () async {
      when(remote.editExercise(any)).thenThrow(offline);

      await sut.archive(own);
      await _settled(sut);

      expect(sut.lookup(own.id)?.isArchived, isTrue);
      expect(pending.marked['u1'], {own.id: PendingExerciseEdit.named});
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      clearInteractions(remote);

      await sut.sendPendingEdits();

      final sent = verify(remote.editExercise(captureAny)).captured.single as Exercise;
      expect(sent.isArchived, isTrue);
      expect(sut.lookup(own.id)?.isArchived, isTrue);
      expect(pending.marked['u1'], isEmpty);
    });

    test('a sync that changes how an own exercise counts tells who holds a copy (#624)', () async {
      final told = <Set<String>>[];
      sut =
          _built(
              Exercises(
                worker: _worker(),
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                renameService: renames,
                pendingService: pending,
              ),
            )
            ..userId = 'u1'
            ..onOwnRenamed = told.add;
      await sut.makeExercise(own);
      await sut.sendOwedCreates();
      sut.isInitialized = true;

      // as it is held: nobody to tell
      when(remote.getOwnExercises()).thenAnswer((_) async => [own]);
      await sut.catchUpOwn(now: DateTime(2026, 12, 5, 10));
      expect(told, isEmpty);

      // another device said it takes a weight in each hand
      when(remote.getOwnExercises()).thenAnswer((_) async => [own.copyWith(implementCount: 2)]);
      await sut.catchUpOwn(now: DateTime(2026, 12, 5, 11));
      expect(told.single, {own.id});

      when(remote.getOwnExercises()).thenAnswer((_) async => [own.copyWith(implementCount: 2, oneSided: true)]);
      await sut.catchUpOwn(now: DateTime(2026, 12, 5, 12));
      expect(told.last, {own.id});
    });

    test('a resend tells who holds a copy, and reports what fails on the device itself (#616)', () async {
      final reported = <Object>[];
      final told = <Set<String>>[];
      sut =
          _built(
              Exercises(
                worker: _worker(),
                onError: (error, {stacktrace}) => reported.add(error as Object),
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                renameService: renames,
                pendingService: pending,
              ),
            )
            ..userId = 'u1'
            ..onOwnRenamed = told.add;
      await sut.makeExercise(own);
      await sut.sendOwedCreates();
      sut.isInitialized = true;
      renames.failure = offline;
      await sut.editExercise(own.renamed('Sled Push'));
      await _settled(sut);

      // out of reach still: nothing told, nothing reported
      when(remote.getOwnExercises()).thenThrow(offline);
      await sut.sendPendingEdits();
      expect(reported, isEmpty);
      expect(told, isEmpty);

      // refused: back under the server's name, and the holders are told
      when(remote.getOwnExercises()).thenAnswer((_) async => [own]);
      renames.failure = const _NameTaken();
      await sut.sendPendingEdits();
      expect(told.single, {own.id});

      // the mirror fails: the device's own failure, reported
      renames.failure = offline;
      await sut.editExercise(own.renamed('Prowler Push'));
      await _settled(sut);
      renames.failure = null;
      when(local.storeExercises(any, userId: anyNamed('userId'))).thenThrow(StateError('disk'));
      addTearDown(() => when(local.storeExercises(any, userId: anyNamed('userId'))).thenAnswer((_) async {}));
      await sut.sendPendingEdits();
      expect(reported.single, isStateError);
    });

    test('marks that cannot be read cost the session neither its units nor its notes (#616)', () async {
      final broken = _Pending()..fails = true;
      final relaunched = _built(
        Exercises(
          worker: _worker(),
          onError: (_, {stacktrace}) {},
          remoteService: remote,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          renameService: renames,
          pendingService: broken,
        ),
      )..userId = 'u1';
      when(local.getExercises(userId: 'u1')).thenAnswer((_) async => (null, [own]));
      when(local.getExerciseUnits('u1')).thenAnswer((_) async => {own.id: MeasurementUnit.imperial});
      addTearDown(() => when(local.getExerciseUnits('u1')).thenAnswer((_) async => {}));

      await relaunched.init();

      expect(relaunched.unitFor(own.id), MeasurementUnit.imperial);
    });

    test('archiving an unsent rename sends the name with it', () async {
      renames.failure = offline;
      await sut.editExercise(own.renamed('Half-kneeling Press'));
      await _settled(sut);
      renames.failure = null;

      await sut.archive(own);
      await _settled(sut);

      expect(renames.sent.single.name, 'Half-kneeling Press');
      expect(renames.sent.single.isArchived, isTrue);
      expect(pending.marked['u1'], isEmpty);
    });

    test('without an account the edit is the device\'s alone, and is not marked', () async {
      access.account = false;

      await sut.editExercise(own.renamed('Half-kneeling Press'));
      await _settled(sut);

      expect(sut.lookup(own.id)?.name, 'Half-kneeling Press');
      expect(renames.sent, isEmpty);
      expect(pending.marked['u1'] ?? const {}, isEmpty);
    });
  });

  group('showingMine', () {
    test('getter/setter works and notifies', () {
      final probe = ListenerProbe()..attach(sut);
      expect(sut.showingMine, isFalse);

      sut.showingMine = true;
      expect(sut.showingMine, isTrue);
      expect(probe.notifications, 1);

      sut.showingMine = false;
      expect(sut.showingMine, isFalse);
      expect(probe.notifications, 2);
    });
  });

  group('misc', () {
    test('iterator, index operator, and sign-out says so', () async {
      when(
        local.getExercises(userId: anyNamed('userId')),
      ).thenAnswer(
        (_) async => (null, <Exercise>[ex('A'), ex('B')]),
      );
      await sut.init();

      // iterator and []
      expect(sut.map((e) => e.name).toList(), ['A', 'B']);
      expect(sut[0].name, 'A');

      final probe = ListenerProbe()..attach(sut);
      sut.onSignOut();
      expect(probe.notifications, 1);
      expect(sut.isInitialized, isFalse);
      expect(sut.selected, isEmpty);
      expect(sut.filters, isEmpty);
    });
  });

  group('alternativesTo()', () {
    Future<void> load(List<Exercise> exercises) async {
      when(
        local.getExercises(userId: anyNamed('userId')),
      ).thenAnswer((_) async => (null, exercises));
      await sut.init();
    }

    test('offers everyone else in the group and never the exercise itself', () async {
      final squat = ex('Squat', movement: movement(['squat_bilateral']));
      await load([
        squat,
        ex('Hack Squat', movement: movement(['squat_bilateral'])),
        ex('Bench Press', movement: movement(['horizontal_press'])),
      ]);

      expect(sut.alternativesTo(squat).map((e) => e.name), ['Hack Squat']);
    });

    test('is empty for an unannotated exercise', () async {
      final mine = ex('My Curl');
      await load([
        mine,
        ex('Hack Squat', movement: movement(['squat_bilateral'])),
      ]);

      expect(sut.alternativesTo(mine), isEmpty);
    });

    test('never offers an unannotated exercise as a substitute', () async {
      final squat = ex('Squat', movement: movement(['squat_bilateral']));
      await load([squat, ex('My Squat Thing')]);

      expect(sut.alternativesTo(squat), isEmpty);
    });

    test('ranks nearer load attributes first', () async {
      // distance from the barbell squat: goblet 1 (axial), hack 2 (axial +
      // stability), leg press 3 (axial x2 + stability).
      final squat = ex('Squat', movement: movement(['squat_bilateral'], axialLoad: 'high'));
      await load([
        squat,
        ex(
          'Leg Press',
          movement: movement(['squat_bilateral'], axialLoad: 'low', stability: 'machine'),
        ),
        ex(
          'Hack Squat',
          movement: movement(['squat_bilateral'], axialLoad: 'moderate', stability: 'machine'),
        ),
        ex('Goblet Squat', movement: movement(['squat_bilateral'], axialLoad: 'moderate')),
      ]);

      expect(
        sut.alternativesTo(squat).map((e) => e.name),
        ['Goblet Squat', 'Hack Squat', 'Leg Press'],
      );
    });

    test('breaks ties by name so the order is stable', () async {
      final squat = ex('Squat', movement: movement(['squat_bilateral']));
      await load([
        squat,
        ex('Zercher Squat', movement: movement(['squat_bilateral'])),
        ex('Front Squat', movement: movement(['squat_bilateral'])),
      ]);

      expect(sut.alternativesTo(squat).map((e) => e.name), ['Front Squat', 'Zercher Squat']);
    });

    test('matches on any shared group, not just the first', () async {
      final thruster = ex('Thruster', movement: movement(['squat_bilateral', 'vertical_press']));
      await load([
        thruster,
        ex('Overhead Press', movement: movement(['vertical_press'])),
      ]);

      expect(sut.alternativesTo(thruster).map((e) => e.name), ['Overhead Press']);
    });

    test('excludes archived exercises', () async {
      final squat = ex('Squat', movement: movement(['squat_bilateral']));
      await load([
        squat,
        ex('Hack Squat', movement: movement(['squat_bilateral']), archived: true),
      ]);

      expect(sut.alternativesTo(squat), isEmpty);
    });

    test('resolves the annotated library copy from an unannotated stub', () async {
      // workout and template payloads embed a stub with no movement
      await load([
        ex('Squat', movement: movement(['squat_bilateral'])),
        ex('Hack Squat', movement: movement(['squat_bilateral'])),
      ]);

      expect(sut.alternativesTo(ex('Squat')).map((e) => e.name), ['Hack Squat']);
    });
  });

  group('movement filters in search()', () {
    Future<void> load(List<Exercise> exercises) async {
      when(
        local.getExercises(userId: anyNamed('userId')),
      ).thenAnswer((_) async => (null, exercises));
      await sut.init();
    }

    test('narrows the library to a movement pattern', () async {
      await load([
        ex('Bench Press', movement: movement(['horizontal_press'])),
        ex('Squat', movement: movement(['squat_bilateral'])),
      ]);
      sut.addFilter(const PatternFilter('horizontal_press'));

      expect(sut.search('', filters: true).map((e) => e.name), ['Bench Press']);
    });

    test('composes with category and target rather than replacing them', () async {
      // `fits` handles these two and passes the movement filter; the movement
      // predicate does the reverse. Both have to hold.
      await load([
        ex('Bench Press', movement: movement(['horizontal_press'])),
        ex('Push Up', movement: movement(['horizontal_press'])),
      ]);
      sut
        ..addFilter(const PatternFilter('horizontal_press'))
        ..addFilter(Target.legs);

      expect(sut.search('', filters: true), isEmpty);
    });

    test('does nothing when the caller opts out of filtering', () async {
      await load([
        ex('Squat', movement: movement(['squat_bilateral'])),
      ]);
      sut.addFilter(const PatternFilter('horizontal_press'));

      expect(sut.search('').map((e) => e.name), ['Squat']);
    });

    test('hides user-created exercises, which carry no annotation', () async {
      await load([
        ex('Bench Press', movement: movement(['horizontal_press'])),
        ex('My Curl'),
      ]);
      sut.addFilter(const SkillCeiling(SkillLevel.high));

      expect(sut.search('', filters: true).map((e) => e.name), ['Bench Press']);
    });
  });

  group('patterns', () {
    Future<void> load(List<Exercise> exercises) async {
      when(
        local.getExercises(userId: anyNamed('userId')),
      ).thenAnswer((_) async => (null, exercises));
      await sut.init();
    }

    test('lists what the library uses, most common first', () async {
      await load([
        ex('Bench Press', movement: movement(['horizontal_press'])),
        ex('Push Up', movement: movement(['horizontal_press'])),
        ex('Squat', movement: movement(['squat_bilateral'])),
      ]);

      expect(sut.patterns, ['horizontal_press', 'squat_bilateral']);
    });

    test('breaks count ties alphabetically so the order is stable', () async {
      await load([
        ex('Squat', movement: movement(['squat_bilateral'])),
        ex('Bench Press', movement: movement(['horizontal_press'])),
      ]);

      expect(sut.patterns, ['horizontal_press', 'squat_bilateral']);
    });

    test('counts every group of a multi-pattern exercise', () async {
      await load([
        ex('Lunge', movement: movement(['squat_unilateral', 'lunge'])),
      ]);

      expect(sut.patterns, containsAll(['lunge', 'squat_unilateral']));
    });

    test('ignores archived exercises, which the picker never shows', () async {
      await load([
        ex('Bench Press', movement: movement(['horizontal_press'])),
        ex('Sissy Squat', movement: movement(['squat_bilateral']), archived: true),
      ]);

      expect(sut.patterns, ['horizontal_press']);
    });
  });

  group('moveHistory() (#338)', () {
    late _MoveFake moves;

    Exercises withMoves() {
      return _built(
        Exercises(
          worker: _worker(),
          remoteService: remote,
          noteService: notes,
          moveService: moves,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
        ),
      )..userId = 'u1';
    }

    setUp(() => moves = _MoveFake());

    test('is offered only with a move service and an account', () {
      expect(sut.canMoveHistory, isFalse);
      expect(withMoves().canMoveHistory, isTrue);
      access.account = false;
      expect(withMoves().canMoveHistory, isFalse);
    });

    test('a preview that never answers is let go at the deadline: the dialog says so (#917)', () {
      fakeAsync((async) {
        final custom = Exercise(name: 'My Bench', category: .barbell, target: .chest).copyWith(isMine: true);
        final bench = ex('Bench Press');
        when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[custom, bench]));
        when(local.getExerciseUnits('u1')).thenAnswer((_) async => {});
        final sut = _built(
          Exercises(
            worker: _worker(deadline: const Duration(seconds: 30)),
            remoteService: remote,
            noteService: notes,
            moveService: moves,
            remote: access,
            service: local,
            libraryService: library,
            catalogService: catalog,
            preferenceService: preferences,
          ),
        )..userId = 'u1';
        unawaited(sut.init());
        async.elapse(const Duration(seconds: 1));
        // a trickle: the dry run never answers
        moves.held = Completer<void>();
        Object? told;
        unawaited(sut.previewMove(custom, bench).then<void>((_) {}, onError: (Object error) => told = error));

        async.elapse(const Duration(seconds: 31));

        expect(told, isA<MoveNotAsked>(), reason: 'answered, not left spinning');
        expect(moves.calls, hasLength(1), reason: 'asked once');
        moves.held!.complete();
        async.elapse(const Duration(seconds: 1));
      });
    });

    test('a move out past the deadline is said to be still going, lands once, and is never asked again (#917)', () {
      fakeAsync((async) {
        final custom = Exercise(name: 'My Bench', category: .barbell, target: .chest).copyWith(isMine: true);
        final bench = ex('Bench Press');
        when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[custom, bench]));
        when(local.getExerciseUnits('u1')).thenAnswer((_) async => {});
        final sut = _built(
          Exercises(
            worker: _worker(deadline: const Duration(seconds: 30)),
            remoteService: remote,
            noteService: notes,
            moveService: moves,
            remote: access,
            service: local,
            libraryService: library,
            catalogService: catalog,
            preferenceService: preferences,
          ),
        )..userId = 'u1';
        unawaited(sut.init());
        async.elapse(const Duration(seconds: 1));
        moves.held = Completer<void>();
        Object? told;
        unawaited(sut.moveHistory(custom, bench).then<void>((_) {}, onError: (Object error) => told = error));
        async.flushMicrotasks();

        async.elapse(const Duration(seconds: 31));
        expect(told, isA<MoveStillGoing>());

        ExerciseMoveReport? landed;
        unawaited((told! as MoveStillGoing).landed.then((report) => landed = report));
        moves.held!.complete();
        async.elapse(const Duration(minutes: 10));

        expect(landed?.targetId, bench.id, reason: 'the move applied as it landed');
        expect(moves.mirrored, hasLength(1));
        expect(moves.calls.where((call) => !call.$3), hasLength(1), reason: 'asked once');
      });
    });

    test("a move reads what is owed again too: the source's owed pin is the target's now (#917)", () async {
      final custom = Exercise(name: 'My Bench', category: .barbell, target: .chest).copyWith(isMine: true);
      final bench = ex('Bench Press');
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[custom, bench]));
      when(local.getExerciseUnits('u1')).thenAnswer((_) async => {});
      notes.fails = true;
      final sut = withMoves();
      await sut.init();
      await sut.setNote(custom.id, 'Pause');
      await pumpEventQueue();
      // the mirror re-keys the owed pin onto the target
      notes
        ..owing.remove(custom.id)
        ..owing[bench.id] = 'Pause'
        ..values.remove(custom.id)
        ..values[bench.id] = 'Pause';

      await sut.moveHistory(custom, bench);
      notes.fails = false;
      await sut.sendPendingEdits();
      await pumpEventQueue();

      expect(notes.sent.last, (bench.id, 'Pause'));
    });

    test("a call a listener makes from inside a job is the worker's, never a step of that job (#917)", () async {
      final custom = Exercise(name: 'My Bench', category: .barbell, target: .chest).copyWith(isMine: true);
      final bench = ex('Bench Press');
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[custom, bench]));
      when(local.getExerciseUnits('u1')).thenAnswer((_) async => {});
      notes.fails = true;
      final sut = withMoves();
      await sut.init();
      await sut.setNote(custom.id, 'Pause');
      await pumpEventQueue();
      notes.fails = false;
      // a screen that asks for a preview each time the exercises change,
      // the server slow to answer it
      moves.held = Completer<void>();
      var asked = false;
      sut.addListener(() {
        if (asked) return;
        asked = true;
        unawaited(sut.previewMove(custom, bench));
      });

      // the resend tells its listeners as it ends: what they ask is a job
      // of its own, one at a time with the rest
      await sut.sendPendingEdits();
      expect(asked, isTrue);
      final moving = sut.moveHistory(custom, bench);
      await pumpEventQueue();

      expect(moves.calls.map((each) => each.$3), [true], reason: 'the move waits for the preview out');
      moves.held!.complete();
      await moving;
    });

    test('a launch whose session ended mid-read leaves nothing of the next one unread (#917)', () async {
      final custom = Exercise(name: 'My Bench', category: .barbell, target: .chest).copyWith(isMine: true);
      final read = Completer<Map<String, MeasurementUnit>>();
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[]));
      when(local.getExerciseUnits('u1')).thenAnswer((_) => read.future);
      final sut = withMoves();
      final launching = sut.init();
      await pumpEventQueue();

      // signed out, and another account in, while the units are read
      sut
        ..onSignOut()
        ..userId = 'u2';
      read.complete({});
      await launching;
      await sut.makeExercise(custom);

      expect(sut.canMoveHistoryOf(custom), isTrue, reason: "the last session's launch reads none of this one's");
    });

    test('a preview the session ended before it went says so, never a null (#917)', () async {
      final custom = Exercise(name: 'My Bench', category: .barbell, target: .chest).copyWith(isMine: true);
      final bench = ex('Bench Press');
      final sut = withMoves();
      moves.held = Completer<void>();
      final first = sut.previewMove(custom, bench);
      final second = sut.previewMove(custom, bench);
      await pumpEventQueue();

      sut.onSignOut();

      await expectLater(second, throwsA(isA<MoveNotAsked>()));
      moves.held!.complete();
      await first;
    });

    test("a unit set while a move's mirror is read again stays the user's (#917)", () async {
      final custom = Exercise(name: 'My Bench', category: .barbell, target: .chest).copyWith(isMine: true);
      final bench = ex('Bench Press');
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[custom, bench]));
      when(local.getExerciseUnits('u1')).thenAnswer((_) async => {});
      final sut = withMoves();
      await sut.init();
      final read = Completer<Map<String, MeasurementUnit>>();
      when(local.getExerciseUnits('u1')).thenAnswer((_) => read.future);
      final moving = sut.moveHistory(custom, bench);
      await pumpEventQueue();

      // set while the move reads the units it moved
      await sut.setUnit(bench, .imperial);
      read.complete({});
      await moving;

      expect(sut.unitFor(bench.id), MeasurementUnit.imperial);
    });

    test('two moves asked for behind another job both happen, each answered with its own report (#917)', () async {
      final custom = Exercise(name: 'My Bench', category: .barbell, target: .chest).copyWith(isMine: true);
      final other = Exercise(name: 'My Row', category: .barbell, target: .back).copyWith(isMine: true);
      final bench = ex('Bench Press');
      final row = ex('Barbell Row');
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer(
        (_) async => (null, <Exercise>[custom, other, bench, row]),
      );
      when(local.getExerciseUnits('u1')).thenAnswer((_) async => {});
      final sut = withMoves();
      await sut.init();
      // a preview out, slow: both moves queue behind it
      final slow = moves.held = Completer<void>();
      final previewing = sut.previewMove(custom, bench);
      await pumpEventQueue();
      final first = sut.moveHistory(custom, bench);
      final second = sut.moveHistory(other, row);
      await pumpEventQueue();

      slow.complete();
      final (one, two) = await (first, second).wait;
      await previewing;

      expect(moves.calls.where((each) => !each.$3).map((each) => each.$1), [custom.id, other.id]);
      expect((one.sourceId, two.sourceId), (custom.id, other.id));
    });

    test('a preview writes nowhere, on the server or in the mirror', () async {
      final custom = Exercise(name: 'My Bench', category: .barbell, target: .chest).copyWith(isMine: true);
      final bench = ex('Bench Press');
      final report = await withMoves().previewMove(custom, bench);

      expect(report.dryRun, isTrue);
      expect(moves.calls, [(custom.id, bench.id, true)]);
      expect(moves.mirrored, isEmpty);
    });

    test('a move mirrors the server, drops a deleted custom and reads units and notes again', () async {
      final custom = Exercise(name: 'My Bench', category: .barbell, target: .chest).copyWith(isMine: true);
      final bench = ex('Bench Press');
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[custom, bench]));
      when(local.getExerciseUnits('u1')).thenAnswer((_) async => {bench.id: MeasurementUnit.imperial});

      final sut = withMoves();
      await sut.init();
      await sut.refreshing;
      await pumpEventQueue();
      expect(sut.lookup(custom.id), isNotNull);
      // the source's pin, re-keyed by the mirror; init's own sync has run
      notes.values[bench.id] = 'Pause';

      final probe = ListenerProbe()..attach(sut);
      final report = await sut.moveHistory(custom, bench);

      expect(report.sourceDeleted, isTrue);
      expect(moves.calls, [(custom.id, bench.id, false)]);
      expect(moves.mirrored, [(report, 'u1')]);
      expect(sut.lookup(custom.id), isNull);
      expect(sut.unitFor(bench.id), MeasurementUnit.imperial);
      expect(sut.noteFor(bench.id), 'Pause');
      expect(probe.notifications, 1);
    });

    test('owed rows that cannot be read again after a move are reported; the move still stands (#917)', () async {
      final custom = Exercise(name: 'My Bench', category: .barbell, target: .chest).copyWith(isMine: true);
      final bench = ex('Bench Press');
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[custom, bench]));
      when(local.getExerciseUnits('u1')).thenAnswer((_) async => {});
      final errors = <Object>[];
      final sut = _built(
        Exercises(
          worker: _worker(),
          remoteService: remote,
          moveService: moves,
          noteService: notes,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          onError: (e, {stacktrace}) => errors.add(e as Object),
        ),
      )..userId = 'u1';
      await sut.init();
      await sut.refreshing;
      notes.owedFails = true;
      addTearDown(() => notes.owedFails = false);

      final report = await sut.moveHistory(custom, bench);

      expect(report.sourceDeleted, isTrue);
      expect(errors, [isA<StateError>()]);
    });

    test('a mirror that fails to follow is reported; the move still stands', () async {
      final errors = <Object>[];
      moves.mirrorFails = true;
      final sut = _built(
        Exercises(
          worker: _worker(),
          remoteService: remote,
          moveService: moves,
          remote: access,
          service: local,
          libraryService: library,
          catalogService: catalog,
          preferenceService: preferences,
          onError: (e, {stacktrace}) => errors.add(e),
        ),
      )..userId = 'u1';
      when(local.getExerciseUnits('u1')).thenAnswer((_) async => {});

      final report = await sut.moveHistory(ex('Squat'), ex('Bench Press'));

      expect(report.dryRun, isFalse);
      expect(errors, [isA<StateError>()]);
    });

    test('a refused move changes nothing here', () async {
      moves.fails = true;
      final bench = ex('Bench Press');
      final sut = withMoves();
      await expectLater(sut.moveHistory(ex('Squat'), bench), throwsStateError);
      expect(moves.mirrored, isEmpty);
    });
  });

  group('a library that does not come (#723)', () {
    const wait = Duration(milliseconds: 50);
    final curl = Exercise.fromJson({
      'id': 'id-curl',
      'name': 'My Curl',
      'category': 'Dumbbell',
      'target': 'Arms',
      'own': true,
    });
    final bench = ex('Bench Press');
    final arrived = ((exercises: <Exercise>[bench], glossary: SearchGlossary.empty()), stamp);

    /// The next download, answered when the test says.
    Completer<(CatalogLibrary?, CatalogStamp)> held() {
      final download = Completer<(CatalogLibrary?, CatalogStamp)>();
      when(library.getLibrary(cached: anyNamed('cached'))).thenAnswer((_) => download.future);
      return download;
    }

    void fails() => when(library.getLibrary(cached: anyNamed('cached'))).thenThrow(const ServerFailed());

    void answers() => when(library.getLibrary(cached: anyNamed('cached'))).thenAnswer((_) async => arrived);

    test('is waited for no longer than the wait, reported, and the own exercises are read all the same', () async {
      held();
      when(remote.getOwnExercises()).thenAnswer((_) async => <Exercise>[curl]);
      final errors = <Object?>[];
      final exercises = build(libraryWait: wait, onError: (e, {stacktrace}) => errors.add(e))..userId = 'u1';

      final populated = await exercises.init();

      expect(populated, isFalse, reason: 'nothing the chained start-up can write against');
      expect(exercises.isInitialized, isFalse);
      expect(exercises.libraryUnavailable, isTrue);
      expect(exercises.map((each) => each.id), [curl.id]);
      expect(errors.single, isA<LibraryStalled>());
    });

    test('a download that lands after the wait is taken, with the own leg read again over it', () async {
      final download = held();
      final exercises = build(libraryWait: wait)..userId = 'u1';
      await exercises.init();
      var ran = 0;
      exercises.whenInitialized('u1', () => ran++);
      clearInteractions(remote);
      clearInteractions(preferences);

      download.complete(arrived);
      await pumpEventQueue();

      expect(exercises.isInitialized, isTrue);
      expect(exercises.libraryUnavailable, isFalse);
      expect(exercises.lookup(bench.id), isNotNull);
      expect(ran, 1);
      verify(remote.getOwnExercises()).called(1);
      verify(preferences.getExercisePreferences()).called(1);
    });

    test('one that fails outright reads the same, and is not a stall', () async {
      fails();
      final errors = <Object?>[];
      final exercises = build(libraryWait: wait, onError: (e, {stacktrace}) => errors.add(e))..userId = 'u1';

      await exercises.init();

      expect(exercises.libraryUnavailable, isTrue);
      expect(errors.whereType<LibraryStalled>(), isEmpty);
    });

    test('a retry after a failure downloads afresh, reads the own leg, and puts the catalog in', () async {
      fails();
      final exercises = build(libraryWait: wait)..userId = 'u1';
      await exercises.init();
      answers();
      clearInteractions(remote);
      var told = 0;
      exercises.addListener(() => told++);

      final retry = exercises.retryLibrary();
      expect(exercises.retryingLibrary, isTrue);
      expect(identical(exercises.retryLibrary(), retry), isTrue, reason: 'one retry at a time');

      expect(await retry, isTrue);
      expect(exercises.isInitialized, isTrue);
      expect(exercises.libraryUnavailable, isFalse);
      expect(exercises.retryingLibrary, isFalse);
      expect(exercises.lookup(bench.id), isNotNull);
      expect(told, greaterThanOrEqualTo(2));
      verify(remote.getOwnExercises()).called(1);
    });

    test('a retry joins the download under way rather than start another', () async {
      final download = held();
      final exercises = build(libraryWait: const Duration(seconds: 5))..userId = 'u1';
      final init = exercises.init();
      await pumpEventQueue();
      final retry = exercises.retryLibrary();

      download.complete(arrived);
      expect(await init, isTrue);
      expect(await retry, isTrue);
      verify(library.getLibrary(cached: anyNamed('cached'))).called(1);
    });

    test('a retry that waits out the download lets go of it, and the next starts afresh', () async {
      final first = held();
      final exercises = build(libraryWait: wait)..userId = 'u1';
      await exercises.init();

      expect(await exercises.retryLibrary(), isFalse, reason: 'joined the hung one, and waited it out');
      expect(exercises.libraryUnavailable, isTrue);
      expect(exercises.retryingLibrary, isFalse);
      verify(library.getLibrary(cached: anyNamed('cached'))).called(1);

      answers();
      expect(await exercises.retryLibrary(), isTrue);
      verify(library.getLibrary(cached: anyNamed('cached'))).called(1);
      // the first landing late changes nothing more
      first.complete(arrived);
      await pumpEventQueue();
      expect(exercises.isInitialized, isTrue);
    });

    test('a retry the session ended under changes nothing for the next one', () async {
      fails();
      final exercises = build(libraryWait: wait)..userId = 'u1';
      await exercises.init();
      final download = held();

      final retry = exercises.retryLibrary();
      exercises
        ..onSignOut()
        ..userId = 'u2';
      download.complete(arrived);

      expect(await retry, isFalse);
      expect(exercises.isInitialized, isFalse);
      expect(exercises.lookup(bench.id), isNull, reason: "the last session's download is not the next one's");
      expect(exercises.libraryUnavailable, isFalse, reason: "the next session's init hasn't run");
      expect(exercises.retryingLibrary, isFalse);
    });

    test(
      'what waits for the catalog runs once, the first asked of a session only, and never another session',
      () async {
        fails();
        final exercises = build(libraryWait: wait)..userId = 'u1';
        await exercises.init();
        var first = 0;
        var second = 0;
        var stale = 0;
        exercises
          ..whenInitialized('u1', () => first++)
          // the same session asking again, as a resync does
          ..whenInitialized('u1', () => second++)
          // asked by a session that has ended
          ..whenInitialized('u0', () => stale++);
        expect(first, 0);

        answers();
        await exercises.retryLibrary();
        expect(first, 1);
        // a later notification runs nothing again
        exercises.showingMine = true;
        expect(first, 1);
        expect(second, 0);
        expect(stale, 0);
        // once in, a new ask runs at once
        exercises.whenInitialized('u1', () => second++);
        expect(second, 1);
      },
    );

    test('what waits is dropped when the session ends first, and the next session may wait', () async {
      fails();
      final exercises = build(libraryWait: wait)..userId = 'u1';
      await exercises.init();
      var ran = 0;
      exercises.whenInitialized('u1', () => ran++);

      exercises
        ..onSignOut()
        ..userId = 'u2';
      await exercises.init();
      var next = 0;
      exercises.whenInitialized('u2', () => next++);
      answers();
      await exercises.retryLibrary();
      expect(ran, 0);
      expect(next, 1);
    });

    test('nothing to retry once the catalog is in', () async {
      await sut.init();
      clearInteractions(library);

      expect(await sut.retryLibrary(), isTrue);
      verifyNever(library.getLibrary(cached: anyNamed('cached')));
    });
  });

  group('an own exercise that came to be after start-up (#776)', () {
    // made on another device, or copied in from a coach's with a program or a
    // logged session: the own list is otherwise read once, when the app starts
    final pullUp = Exercise.fromJson({
      'id': 'id-pull-up',
      'name': 'Muffin pull-up',
      'category': 'Reps Only',
      'target': 'Other',
      'own': true,
    });
    final at = DateTime(2026, 11, 22, 20);

    setUp(() async {
      await sut.init();
      clearInteractions(remote);
      when(remote.getOwnExercises()).thenAnswer((_) async => <Exercise>[pullUp]);
    });

    tearDown(() => when(remote.getOwnExercises()).thenAnswer((_) async => <Exercise>[]));

    test('catching up reads the own list again, and says so', () async {
      var told = 0;
      sut.addListener(() => told++);

      await sut.catchUpOwn(now: at);

      expect(sut.lookup(pullUp.id), pullUp);
      expect(told, 1);
    });

    test('one read at a time, and no more than one every ten minutes', () async {
      final first = sut.catchUpOwn(now: at);
      expect(identical(sut.catchUpOwn(now: at), first), isTrue);
      await first;

      await sut.catchUpOwn(now: at.add(const Duration(minutes: 9)));
      verify(remote.getOwnExercises()).called(1);

      await sut.catchUpOwn(now: at.add(const Duration(minutes: 10)));
      verify(remote.getOwnExercises()).called(1);
    });

    test('a read that fails is reported, and the next try is not held back', () async {
      final errors = <Object?>[];
      final exercises = build(onError: (e, {stacktrace}) => errors.add(e))..userId = 'u1';
      await exercises.init();
      when(remote.getOwnExercises()).thenThrow(StateError('offline'));

      await expectLater(exercises.catchUpOwn(now: at), completes);
      expect(errors, [isA<StateError>()]);

      when(remote.getOwnExercises()).thenAnswer((_) async => <Exercise>[pullUp]);
      await exercises.catchUpOwn(now: at.add(const Duration(seconds: 5)));
      expect(exercises.lookup(pullUp.id), pullUp);
    });

    test('with no account there is no list to read', () async {
      access.account = false;

      await sut.catchUpOwn(now: at);

      verifyNever(remote.getOwnExercises());
    });

    test('a session that ended meanwhile takes nothing of the list', () async {
      final catching = sut.catchUpOwn(now: at);
      sut.onSignOut();
      await catching;

      expect(sut.lookup(pullUp.id), isNull);
    });
  });

  group('an own exercise the account no longer has (#948)', () {
    late _Pending pending;
    late _Lists lists;
    final at = DateTime(2027);
    final later = at.add(const .new(minutes: 11));
    Exercise own(String id, String name) =>
        Exercise.fromJson({'id': id, 'name': name, 'category': 'Machine', 'target': 'Chest', 'own': 1});
    final fly = own('own-fly', 'Cable Fly');
    final press = own('own-press', 'Cable Press');
    final squat = Exercise.fromJson({'id': 'lib-squat', 'name': 'Squat', 'category': 'Barbell', 'target': 'Legs'});
    final offline = Exception('Connection failed');

    /// Now, for the resume's cadence.
    var time = at;

    Exercises built({SyncWorker? worker}) => _built(
      Exercises(
        worker: worker ?? _worker(),
        clock: () => time,
        onError: (_, {stacktrace}) {},
        remoteService: remote,
        remote: access,
        service: local,
        libraryService: library,
        catalogService: catalog,
        preferenceService: preferences,
        pendingService: pending,
        noteService: notes,
        listService: lists,
      ),
    )..userId = 'u1';

    /// The device holds [fly] and [press] as the account's, both landed.
    Future<void> holdBoth(Exercises sut) async {
      lists.answer([fly, press]);
      await sut.catchUpOwn(now: at);
      expect(sut.lookup(fly.id), isNotNull);
      expect(sut.lookup(press.id), isNotNull);
      lists.letGone.clear();
    }

    setUp(() {
      pending = _Pending();
      lists = _Lists();
      time = at;
      sut = built()..isInitialized = true;
      addTearDown(() => access.replaying = false);
    });

    /// A launch of [sut]: the mirror holding [held], the account's list [listed].
    Future<void> launch(Exercises sut, List<Exercise> held, List<Exercise> listed) async {
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, held));
      when(local.getExerciseUnits(any)).thenAnswer((_) async => {});
      lists.answer(listed);
      await sut.init();
      await sut.refreshing;
      await _settled(sut);
    }

    test('is dropped on the next read of the list, from memory and the mirror', () async {
      await holdBoth(sut);
      // moved onto another on a second device, which deleted it there
      lists.answer([press]);

      await sut.catchUpOwn(now: later);

      expect(sut.lookup(fly.id), isNull);
      expect(sut.lookup(press.id), isNotNull);
      expect(lists.letGone, [
        ['own-fly'],
      ]);
    });

    test('with an edit owed, it is dropped too: the account has nothing to take it', () async {
      await holdBoth(sut);
      when(remote.editExercise(any)).thenThrow(offline);
      await sut.editExercise(fly.withInstructions('Slow.'));
      await _settled(sut);
      expect(pending.marked['u1'], {fly.id: PendingExerciseEdit.named});
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      lists.answer([press]);

      await sut.sendPendingEdits();

      expect(sut.lookup(fly.id), isNull);
      expect(lists.letGone, [
        ['own-fly'],
      ], reason: 'its mark goes with the row in the mirror');
      expect(sut.hasPendingEdits, isFalse);
    });

    test('one made here and not yet sent is kept, and still owed', () async {
      await holdBoth(sut);
      when(remote.makeExercise(any)).thenThrow(offline);
      final made = own('own-new', 'Pec Deck');
      await sut.makeExercise(made);
      await _settled(sut);
      lists.answer([fly, press]);

      await sut.catchUpOwn(now: later);

      expect(sut.lookup(made.id), isNotNull);
      expect(pending.marked['u1'], {made.id: PendingExerciseEdit.created});
      expect(lists.letGone, isEmpty);
    });

    test('one whose create is still out is kept', () {
      fakeAsync((async) {
        final sut = built(worker: _worker(clock: () => async.elapsed))..isInitialized = true;
        lists.answer([fly, press]);
        unawaited(sut.catchUpOwn(now: at));
        async.flushMicrotasks();
        final made = own('own-new', 'Pec Deck');
        final landing = Completer<Exercise>();
        when(remote.makeExercise(any)).thenAnswer((_) => landing.future);
        unawaited(sut.makeExercise(made));
        // the create out past the worker's deadline: the list goes, and the
        // server has yet to answer it
        async.elapse(const .new(seconds: 31));
        lists.answer([fly, press]);

        unawaited(sut.catchUpOwn(now: later));
        async.elapse(const .new(seconds: 1));

        expect(sut.lookup(made.id), isNotNull);
        expect(lists.letGone, isEmpty);

        landing.complete(made);
        async.elapse(const .new(seconds: 1));
        expect(sut.lookup(made.id), isNotNull);
        sut.dispose();
      });
    });

    test("one that lands while the list is out, and isn't on it, is kept", () async {
      await holdBoth(sut);
      when(remote.makeExercise(any)).thenThrow(offline);
      final made = own('own-new', 'Pec Deck');
      await sut.makeExercise(made);
      await _settled(sut);
      // the list asked before the create landed, and answers without it
      final gate = Completer<void>();
      lists
        ..answer([fly, press])
        ..gate = gate;
      final reading = sut.catchUpOwn(now: later);
      await pumpEventQueue();
      when(remote.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      final landed = sut.sendOwedCreates();
      await pumpEventQueue();
      gate.complete();
      await reading;
      await landed;
      await _settled(sut);

      expect(sut.lookup(made.id), isNotNull);
      expect(lists.letGone, isEmpty);
    });

    test('a list asked for before a newer one let it go never brings it back', () {
      fakeAsync((async) {
        final sut = built(worker: _worker(clock: () => async.elapsed))..isInitialized = true;
        lists.answer([fly, press]);
        unawaited(sut.catchUpOwn(now: at));
        async.flushMicrotasks();
        // an edit owed on the other, so the resend reads the list too
        when(remote.editExercise(any)).thenThrow(offline);
        unawaited(sut.editExercise(press.withInstructions('Slow.')));
        async.elapse(const .new(seconds: 1));
        when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
        // asked while the account still had it, and slow past the deadline
        final gate = Completer<void>();
        lists.gate = gate;
        unawaited(sut.catchUpOwn(now: later));
        async.flushMicrotasks();
        // moved elsewhere meanwhile: the resend's list, newer, lets it go
        lists.answer([press]);
        async.elapse(const .new(seconds: 31));
        unawaited(sut.sendPendingEdits());
        async.elapse(const .new(seconds: 1));
        expect(lists.letGone, [
          ['own-fly'],
        ]);
        expect(sut.lookup(fly.id), isNull);
        clearInteractions(local);

        gate.complete();
        async.elapse(const .new(seconds: 1));

        expect(sut.lookup(fly.id), isNull, reason: 'the older answer is older than the letting go');
        verifyNever(
          local.storeExercises(
            argThat(predicate<Iterable<Exercise>>((rows) => rows.any((each) => each.id == fly.id))),
            userId: anyNamed('userId'),
          ),
        );
        sut.dispose();
      });
    });

    test('one edited while the list is out is kept for the next read', () async {
      await holdBoth(sut);
      final gate = Completer<void>();
      lists
        ..answer([press])
        ..gate = gate;
      final reading = sut.catchUpOwn(now: later);
      await pumpEventQueue();
      when(remote.editExercise(any)).thenThrow(offline);
      await sut.editExercise(fly.withInstructions('Slow.'));
      gate.complete();
      await reading;

      expect(sut.lookup(fly.id), isNotNull);
      expect(lists.letGone, isEmpty);
    });

    test("the library's are never the list's to drop", () async {
      when(library.getLibrary(cached: anyNamed('cached')))
          .thenAnswer((_) async => ((exercises: [squat], glossary: SearchGlossary.empty()), stamp));
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[]));
      when(local.getExerciseUnits(any)).thenAnswer((_) async => {});
      final sut = built();
      lists.answer([]);

      await sut.init();
      await sut.refreshing;
      await sut.catchUpOwn(now: later);

      expect(sut.lookup(squat.id), isNotNull);
      expect(lists.letGone, isEmpty);
    });

    test("a list that can't say it is whole drops nothing", () async {
      await holdBoth(sut);
      // one this build couldn't read the id of, or a page with more after it
      lists.answer([press], whole: false);

      await sut.catchUpOwn(now: later);

      expect(sut.lookup(fly.id), isNotNull);
      expect(lists.letGone, isEmpty);
    });

    test("one listed that this build can't read is the account's still", () async {
      await holdBoth(sut);
      lists.answer([press], listed: {fly.id, press.id});

      await sut.catchUpOwn(now: later);

      expect(sut.lookup(fly.id), isNotNull);
      expect(lists.letGone, isEmpty);
    });

    test('a list that fails drops nothing', () async {
      await holdBoth(sut);
      lists.failure = const ServerFailed(503);

      await sut.catchUpOwn(now: later);

      expect(sut.lookup(fly.id), isNotNull);
      expect(sut.lookup(press.id), isNotNull);
      expect(lists.letGone, isEmpty);
    });

    test('a list read through the server\'s own interface drops nothing: it cannot say what it skipped', () async {
      final sut =
          _built(
              Exercises(
                worker: _worker(),
                remoteService: remote,
                remote: access,
                service: local,
                libraryService: library,
                catalogService: catalog,
                preferenceService: preferences,
                pendingService: pending,
              ),
            )
            ..userId = 'u1'
            ..isInitialized = true;
      when(remote.getOwnExercises()).thenAnswer((_) async => [fly, press]);
      await sut.catchUpOwn(now: at);
      when(remote.getOwnExercises()).thenAnswer((_) async => [press]);

      await sut.catchUpOwn(now: later);

      expect(sut.lookup(fly.id), isNotNull);
      sut.dispose();
    });

    test('a resume reads the list again behind what the device shows, never waiting on it', () async {
      await holdBoth(sut);
      final gate = Completer<void>();
      lists
        ..answer([press])
        ..gate = gate;
      time = at.add(const .new(minutes: 2));

      await sut.resume();
      await pumpEventQueue();

      expect(sut.lookup(fly.id), isNotNull, reason: 'shown as held while the list is out');
      expect(lists.reads, 2);
      gate.complete();
      await _settled(sut);
      await pumpEventQueue();

      expect(sut.lookup(fly.id), isNull);
    });

    test('resumes a moment apart read the list once', () async {
      await holdBoth(sut);
      time = at.add(const .new(seconds: 20));

      await sut.resume();
      await _settled(sut);
      await pumpEventQueue();

      expect(lists.reads, 1, reason: 'read a moment ago');
    });

    test("a resume a moment after the launch doesn't read the list again", () async {
      final sut = built();
      await launch(sut, [fly], [fly]);
      final launched = lists.reads;
      time = at.add(const .new(seconds: 5));

      await sut.resume();
      await _settled(sut);
      await pumpEventQueue();

      expect(lists.reads, launched);
    });

    test("a resume's read leaves the catch-up for an unnamed exercise its own", () async {
      await sut.resume();
      await _settled(sut);
      await pumpEventQueue();
      expect(lists.reads, 1);

      await sut.catchUpOwn(now: at);

      expect(lists.reads, 2, reason: 'a workout names one this device has no copy of');
    });

    test('a resume with the marks unread reads the list once, its resend the one read', () async {
      final sut = built();
      pending
        ..marked['u1'] = {fly.id: PendingExerciseEdit.named}
        ..fails = true;
      await launch(sut, [fly], [fly]);
      pending.fails = false;
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      final launched = lists.reads;
      time = at.add(const .new(minutes: 5));

      await sut.resume();
      await _settled(sut);
      await pumpEventQueue();

      expect(lists.reads, launched + 1);
    });

    test('one the device never saw on the account is kept: a replay may have skipped it', () async {
      // the row is here, no mark on it, and the account never had it (an
      // import into another account answered id_taken)
      final sut = built();
      await launch(sut, [fly], []);
      time = at.add(const .new(minutes: 5));

      await sut.resume();
      await _settled(sut);
      await pumpEventQueue();

      expect(sut.lookup(fly.id), isNotNull);
      expect(lists.letGone, isEmpty);
    });

    test('what the device saw on the account is kept with the rows, for the next launch', () async {
      final first = built();
      await launch(first, [], [fly, press]);
      expect(lists.seen, {fly.id, press.id});
      first.dispose();

      final next = built();
      await launch(next, [fly, press], [press]);

      expect(next.lookup(fly.id), isNull);
      expect(lists.letGone.last, [fly.id]);
    });

    test("a create's answer is seen on the account", () async {
      final made = own('own-new', 'Pec Deck');
      await sut.makeExercise(made);
      await _settled(sut);

      expect(lists.seen, contains(made.id));
    });

    test('a replay into the account running as the list answers lets go of nothing', () async {
      await holdBoth(sut);
      final gate = Completer<void>();
      lists
        ..answer([press])
        ..gate = gate;
      final reading = sut.catchUpOwn(now: later);
      await pumpEventQueue();
      // an import lands meanwhile, its replay under way
      access.replaying = true;
      gate.complete();
      await reading;

      expect(sut.lookup(fly.id), isNotNull);
      expect(lists.letGone, isEmpty);
    });

    test('a list answering past its deadline tells the screen what it let go of', () {
      fakeAsync((async) {
        final sut = built(worker: _worker(clock: () => async.elapsed))..isInitialized = true;
        lists.answer([fly, press]);
        unawaited(sut.catchUpOwn(now: at));
        async.flushMicrotasks();
        final gate = Completer<void>();
        lists
          ..answer([press])
          ..gate = gate;
        unawaited(sut.catchUpOwn(now: later));
        async.elapse(const .new(seconds: 31));
        var told = 0;
        sut.addListener(() => told++);

        gate.complete();
        async.flushMicrotasks();

        expect(sut.lookup(fly.id), isNull);
        expect(told, greaterThan(0));
        sut.dispose();
      });
    });

    test("an edit owed on one listed that this build can't read stays owed", () async {
      await holdBoth(sut);
      when(remote.editExercise(any)).thenThrow(offline);
      await sut.editExercise(fly.withInstructions('Slow.'));
      await _settled(sut);
      when(remote.editExercise(any)).thenAnswer((i) async => i.positionalArguments.first as Exercise);
      lists.answer([press], listed: {fly.id, press.id});

      await sut.sendPendingEdits();

      expect(pending.marked['u1'], {fly.id: PendingExerciseEdit.named});
      expect(sut.lookup(fly.id), isNotNull);
    });

    test('one whose pin is still out is kept', () {
      fakeAsync((async) {
        final sut = built(worker: _worker(clock: () => async.elapsed))..isInitialized = true;
        lists.answer([fly, press]);
        unawaited(sut.catchUpOwn(now: at));
        async.flushMicrotasks();
        final gate = Completer<void>();
        notes.gate = gate;
        unawaited(sut.setNote(fly.id, 'Slow'));
        // the pin out past the worker's deadline: the list goes
        async.elapse(const .new(seconds: 31));
        lists.answer([press]);

        unawaited(sut.catchUpOwn(now: later));
        async.elapse(const .new(seconds: 1));

        expect(sut.lookup(fly.id), isNotNull);
        expect(lists.letGone, isEmpty);
        gate.complete();
        async.elapse(const .new(seconds: 1));
        sut.dispose();
      });
    });
  });
}

/// Each [Exercises] built here, and the worker it was given.
final _workers = Expando<SyncWorker>();

/// The workers made for constructions not yet [_built].
final _made = <SyncWorker>[];

/// A worker for the [Exercises] being built ([_built] pairs the two).
SyncWorker _worker({
  List<Duration> backoff = SyncWorker.defaultBackoff,
  Duration? deadline,
  Duration Function()? clock,
}) {
  final worker = SyncWorker(backoff: backoff, deadline: deadline ?? SyncWorker.defaultDeadline, clock: clock);
  _made.add(worker);
  return worker;
}

/// [exercises], built with the last [_worker] made: its worker is the one
/// [_settled] waits on.
Exercises _built(Exercises exercises) {
  _workers[exercises] = _made.removeLast();
  return exercises;
}

/// Once [exercises]' worker has nothing it can run now.
Future<void> _settled(Exercises exercises) => _workers[exercises]!.settled;

class SocketLikeFailure implements Exception {
  const new();
}

extension on Map<String, DateTime> {
  DateTime? get(String id) => this[id];
}

class _MoveFake implements ExerciseMoveService {
  final calls = <(String, String, bool)>[];
  final mirrored = <(ExerciseMoveReport, String)>[];
  bool fails = false;
  bool mirrorFails = false;

  /// Held until completed: a move the server is slow to answer.
  Completer<void>? held;

  @override
  Future<ExerciseMoveReport> move(String sourceId, String targetId, {bool dryRun = false}) async {
    if (fails) throw StateError('refused');
    calls.add((sourceId, targetId, dryRun));
    await held?.future;
    return ExerciseMoveReport(
      sourceId: sourceId,
      targetId: targetId,
      dryRun: dryRun,
      workoutExercises: 3,
      templateExercises: 1,
      preferences: 1,
      preferencesDropped: 0,
      chartPreferences: 0,
      goals: 0,
      sourceDeleted: true,
    );
  }

  @override
  Future<void> mirror(ExerciseMoveReport report, {required String userId}) async {
    if (mirrorFails) throw StateError('locked');
    mirrored.add((report, userId));
  }
}

class _Pending implements PendingExerciseEditService {
  final marked = <String, Map<String, PendingExerciseEdit>>{};
  bool fails = false;

  @override
  Future<Map<String, PendingExerciseEdit>> read(String userId) async {
    if (fails) throw StateError('unreadable');
    final asOf = {...?marked[userId]};
    // the read is out: what it answers is the mirror as it began
    if (readGate case final gate?) {
      readGate = null;
      await gate.future;
    }
    return asOf;
  }

  /// Holds the next read open, answering the marks as they were when it began.
  Completer<void>? readGate;

  /// The exercise whose next settled mark the mirror fails to write.
  String? markFailsFor;

  /// Holds the next settled mark's write open.
  Completer<void>? settleGate;

  @override
  Future<void> mark(String exerciseId, String userId, PendingExerciseEdit? edit) async {
    if (edit == null && settleGate != null) {
      final gate = settleGate!;
      settleGate = null;
      await gate.future;
    }
    if (edit == null && markFailsFor == exerciseId) {
      markFailsFor = null;
      throw StateError('locked');
    }
    final held = marked.putIfAbsent(userId, () => {});
    switch (edit) {
      case final PendingExerciseEdit edit:
        held[exerciseId] = edit;
      case null:
        held.remove(exerciseId);
    }
  }

  /// The exercises kept as made, row and mark together (#917).
  final kept = <Exercise>[];
  final numberedAt = <String, Map<String, String>>{};

  @override
  Future<void> made(Exercise exercise, String userId, {bool unnumbered = false}) async {
    if (unnumbered) numberedAt[userId]?.remove(exercise.id);
    kept.add(exercise);
    await mark(exercise.id, userId, PendingExerciseEdit.created);
  }

  @override
  Future<Map<String, String>> numbered(String userId) async {
    if (numberedFails) throw StateError('unreadable');
    return {...?numberedAt[userId]};
  }

  bool numberedFails = false;

  /// The numbered rows, as kept with the name they were numbered from.
  final numberedRows = <Exercise>[];

  /// Holds the next numbered write open until it completes.
  Completer<void>? numberingGate;

  /// What the next numbered write throws: the mirror failing.
  Object? numberingFailure;

  @override
  Future<void> numberedAs(Exercise exercise, String userId, String base) async {
    if (numberingFailure case final error?) {
      numberingFailure = null;
      throw error;
    }
    numberedRows.add(exercise);
    await numberedFrom(exercise.id, userId, base);
  }

  @override
  Future<void> numberedFrom(String exerciseId, String userId, String? base) async {
    if (numberingGate case final gate? when base != null) {
      numberingGate = null;
      await gate.future;
    }
    final held = numberedAt.putIfAbsent(userId, () => {});
    switch (base) {
      case final String base:
        held[exerciseId] = base;
      case null:
        held.remove(exerciseId);
    }
  }
}

/// The app's name for the server's `409 name_taken`.
class _NameTaken implements Exception {
  const new();
}

class _Renames implements RemoteExerciseRenameService {
  final sent = <Exercise>[];

  /// Thrown by the next rename, and every one after, until cleared.
  Object? failure;

  /// What a rename waits for before it answers, when set as it starts.
  Future<void>? gate;

  @override
  Future<Exercise> renameExercise(Exercise exercise) async {
    if (failure case final Object failure) throw failure;
    if (gate case final Future<void> gate) await gate;
    sent.add(exercise);
    return exercise;
  }

  @override
  bool isNameTaken(Object error) => error is _NameTaken;
}

/// A server that keeps the id it is sent, whose first answer comes [late].
class _LateReplays implements RemoteExerciseReplayService {
  new(this.server, this.asked, this.late);

  final Map<String, Exercise> server;
  final List<String> asked;
  final Future<void> late;

  @override
  Future<({Exercise row, bool created})> replayExercise(Exercise exercise) async {
    asked.add(exercise.id);
    if (asked.length == 1) await late;
    final created = !server.containsKey(exercise.id);
    server[exercise.id] ??= exercise;
    return (row: server[exercise.id]!, created: created);
  }
}

class _Replays implements RemoteExerciseReplayService {
  bool created = true;

  /// The row the server holds, when it is not the one sent.
  Exercise? row;

  @override
  Future<({Exercise row, bool created})> replayExercise(Exercise exercise) async =>
      (row: row ?? exercise, created: created);
}

/// The device's store of skipped launches, outliving each [Exercises].
class _Tries implements OwedTryService {
  final counts = <(String, String, String), int>{};

  @override
  Future<int> countTry(String kind, String rowId, String userId) async {
    return counts[(kind, rowId, userId)] = (counts[(kind, rowId, userId)] ?? 0) + 1;
  }

  @override
  Future<void> forgetTries(String kind, String rowId, String userId) async {
    forgotten.add((kind, rowId, userId));
    counts.remove((kind, rowId, userId));
  }

  /// Every count forgotten, in order.
  final forgotten = <(String, String, String)>[];

  @override
  Future<Set<String>> counted(String kind, String userId) async => {
    for (final (k, row, user) in counts.keys)
      if (k == kind && user == userId) row,
  };
}

/// The mirror's owed units (#917).
class _Units implements OwedUnitService {
  final owing = <String>{};
  bool fails = false;

  @override
  Future<Set<String>> owed(String userId) async {
    if (fails) throw StateError('unreadable');
    return {...owing};
  }

  @override
  Future<void> owe(String exerciseId, String userId, {required bool owed}) async {
    if (owed) {
      owing.add(exerciseId);
    } else {
      owing.remove(exerciseId);
    }
  }
}

/// The account's own list, as the app reads it whole, and the mirror's
/// letting go (#948).
class _Lists implements OwnExerciseListService {
  var _exercises = <Exercise>[];
  Set<String>? _listed = {};
  Object? failure;

  /// Holds the next read open, answering the list as it was when it began.
  Completer<void>? gate;
  int reads = 0;
  final letGone = <List<String>>[];

  /// The list answers [exercises], naming [listed] (theirs, by default), or
  /// nothing it can say is whole for [whole] false.
  void answer(List<Exercise> exercises, {Set<String>? listed, bool whole = true}) {
    _exercises = exercises;
    _listed = switch (whole) {
      true => listed ?? {for (final each in exercises) each.id},
      false => null,
    };
  }

  @override
  Future<({Iterable<Exercise> exercises, Set<String>? listed})> read() async {
    reads++;
    final asOf = (
      exercises: [..._exercises],
      listed: switch (_listed) {
        final Set<String> ids => {...ids},
        null => null,
      },
    );
    if (gate case final open?) {
      gate = null;
      await open.future;
    }
    if (failure case final Object error) throw error;
    return asOf;
  }

  @override
  Future<void> letGo(Iterable<String> exerciseIds, String userId) async {
    letGone.add([...exerciseIds]);
    seen.removeAll(exerciseIds);
  }

  /// What the device saw on the account, as the mirror keeps it.
  final seen = <String>{};

  @override
  Future<Set<String>> landed(String userId) async => {...seen};

  @override
  Future<void> sawLanded(Iterable<String> exerciseIds, String userId) async => seen.addAll(exerciseIds);
}

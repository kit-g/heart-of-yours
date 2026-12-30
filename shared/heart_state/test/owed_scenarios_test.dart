import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'note_service_fake.dart';
import 'test_utils.dart';

/// What the device owes the server, end to end (#917): the real notifiers,
/// wired as the app wires them, against a server that goes away and comes
/// back. It grows a case with each piece of what is owed.
void main() {
  const uid = 'u1';
  final offline = Exception('Connection failed');
  late _World world;

  setUp(() => world = _World(uid, offline));

  Exercise exercise(String id, String name) {
    return Exercise.fromJson({'id': id, 'name': name, 'category': 'Machine', 'target': 'Chest', 'own': 1});
  }

  Workout workoutOf(Exercise lift) {
    final workout = Workout(name: 'Push')
      ..start = DateTime.utc(2026, 12, 1, 9)
      ..add(lift);
    workout.first.first
      ..setMeasurements(weight: 20, reps: 10)
      ..isCompleted = true;
    workout.end = DateTime.utc(2026, 12, 1, 10);
    return workout;
  }

  test('a workout finished offline goes up when the server is back, and tells what waited on it', () async {
    world.goOffline();
    final done = await world.workouts.logWorkout(workoutOf(_library()));
    await world.settle();
    expect(world.sent, isEmpty);

    world.goOnline();
    await world.workouts.syncPendingWorkouts();
    await world.settle();

    expect(world.sent, ['workout ${done.id}']);
    expect(world.landed, 1);
    expect(await world.workouts.isOnServer(done.id), isTrue);
  });

  test('a workout the server refuses is no workout to wait for', () async {
    world.refuseWorkouts = true;
    final done = await world.workouts.logWorkout(workoutOf(_library()));
    await world.settle();

    expect(await world.workouts.isOnServer(done.id), isTrue, reason: 'refused: what waited on it may go');
  });

  test('a folder and a template filed in it, made offline, go up behind the folder', () async {
    await world.templates.init();
    world.goOffline();

    final folder = await world.templates.createFolder('Push');
    final day = Template.empty(id: 'day-1', order: 0).copyWith(folder: folder)..name = 'Day 1';
    await world.templates.keep(day);
    await world.settle();
    expect(world.sent, isEmpty);

    world.goOnline();
    await world.templates.refresh();
    await world.settle();

    expect(world.sent.first, 'folder Push');
    expect(world.sent, contains('template day-1'));
  });

  test('a folder deleted offline sends only its delete: the server unfiles what was in it', () async {
    final folder = TemplateFolder(id: 'f1', name: 'Push', order: 0);
    final day = Template.empty(id: 'day-1', order: 0).copyWith(folder: folder)..name = 'Day 1';
    world.localFolders.rows[folder.id!] = folder;
    when(world.remoteFolders.getFolders(userId: anyNamed('userId'))).thenAnswer((_) async => [folder]);
    when(world.localTemplates.getTemplates(any)).thenAnswer((_) async => [day]);
    await world.templates.init();
    world.goOffline();

    await world.templates.deleteFolder(folder);
    expect(world.templates.lookup('day-1')?.folderId, isNull);

    world.goOnline();
    await world.templates.refresh();
    await world.settle();

    expect(world.sent, ['folder delete f1']);
    verifyNever(world.filing.moveTemplate(any, folderId: anyNamed('folderId')));
  });

  test('an exercise, a workout of it and the program step it caused, made offline, go up in that order', () async {
    final program = await world.programs.create(
      Program(name: 'Split'),
      sessions: [Template.empty(id: 't1', order: 0)],
    );
    await world.programs.sending;
    world
      ..sent.clear()
      ..goOffline();

    final fly = exercise('own-fly', 'Cable Fly');
    await world.exercises.makeExercise(fly);
    final done = await world.workouts.logWorkout(workoutOf(fly));
    await world.programs.advance(program, from: 'own-fly', to: 'own-fly-2', workoutId: done.id);
    await world.settle();
    expect(world.sent, isEmpty, reason: 'nothing names what the server lacks');

    world.goOnline();
    await world.exercises.sendOwedCreates();
    await world.settle();

    expect(world.sent, ['exercise Cable Fly', 'workout ${done.id}', 'step own-fly→own-fly-2']);
  });

  test('a workout sent again on its own, at a launch, sends the program step that waited for it', () async {
    final program = await world.programs.create(
      Program(name: 'Split'),
      sessions: [Template.empty(id: 't1', order: 0)],
    );
    await world.programs.sending;
    world
      ..sent.clear()
      ..goOffline();
    final done = await world.workouts.logWorkout(workoutOf(_library()));
    await world.programs.advance(program, from: 'bench', to: 'bench-2', workoutId: done.id);
    await world.settle();

    world.goOnline();
    await world.workouts.syncPendingWorkouts();
    await world.settle();

    expect(world.sent, ['workout ${done.id}', 'step bench→bench-2']);
  });

  test('a folder, a template filed in it and a program of it, made offline, go up behind the folder', () async {
    await world.templates.init();
    world.goOffline();

    final folder = await world.templates.createFolder('Push');
    final day = Template.empty(id: 'day-1', order: 0).copyWith(folder: folder)..name = 'Day 1';
    await world.templates.keep(day);
    await world.programs.create(Program(name: 'Push block'), sessions: [day]);
    await world.settle();
    expect(world.sent, isEmpty);

    world.goOnline();
    await world.templates.refresh();
    await world.settle();

    expect(world.sent.first, 'folder Push');
    expect(world.sent, containsAll(['template day-1', 'program Push block']));
  });

  test('a step caused by a workout the server refuses is not held for it, nor the rows behind it', () async {
    final program = await world.programs.create(
      Program(name: 'Split'),
      sessions: [Template.empty(id: 't1', order: 0)],
    );
    await world.programs.sending;
    world
      ..sent.clear()
      ..refuseWorkouts = true;
    final done = await world.workouts.logWorkout(workoutOf(_library()));
    await world.programs.advance(program, from: 'bench', to: 'bench-2', workoutId: done.id);
    await world.settle();

    expect(world.sent, contains('step bench→bench-2'));
  });

  test('a name the account already has: the device numbers its own, sends it, and what names it follows', () async {
    world.takenNames.add('Cable Fly');
    final fly = exercise('own-fly', 'Cable Fly');

    await world.exercises.makeExercise(fly);
    final done = await world.workouts.logWorkout(workoutOf(fly));
    await world.settle();

    expect(world.exercises.lookup('own-fly')?.name, 'Cable Fly (2)');
    expect(world.renamed, [('Cable Fly', 'Cable Fly (2)')]);
    expect(world.sent, ['exercise Cable Fly (2)', 'workout ${done.id}']);
  });

  test('an exercise the server refuses stays on the device, and what names it is let go', () async {
    world.refuseExercises = true;
    final fly = exercise('own-fly', 'Cable Fly');

    await world.exercises.makeExercise(fly);
    final done = await world.workouts.logWorkout(workoutOf(fly));
    await world.settle();

    expect(world.exercises.lookup('own-fly'), isNotNull);
    expect(world.refused, ['own-fly']);
    // never held for good: it goes, and the server says what it says of it
    expect(world.sent.toSet(), {'workout ${done.id}'});
  });

  test('a pin on an exercise made offline goes up after the exercise', () async {
    world.goOffline();
    final fly = exercise('own-fly', 'Cable Fly');
    await world.exercises.makeExercise(fly);
    await world.exercises.setNote('own-fly', 'Squeeze');
    await world.settle();

    world.goOnline();
    await world.exercises.sendOwedCreates();
    await world.settle();

    expect(world.sent, ['exercise Cable Fly']);
    expect(world.notes.sent, [('own-fly', 'Squeeze')]);
    expect(world.notes.owing, isEmpty);
  });

  test('a launch with the server gone settles its catalog and its own leg without waiting on what it owes', () async {
    world.hang();
    when(world.localExercises.getExercises(userId: uid)).thenAnswer(
      (_) async => (null, [exercise('own-1', 'Owed 1'), exercise('own-2', 'Owed 2'), _library()]),
    );
    world.pending.marked[uid] = {'own-1': PendingExerciseEdit.created, 'own-2': PendingExerciseEdit.created};
    world.notes.owing.addAll({'own-1': 'a', 'own-2': 'b', 'pin-3': 'c'});

    world.exercises.isInitialized = false;
    await world.exercises.init().timeout(const Duration(seconds: 2));
    await world.exercises.refreshing?.timeout(const Duration(seconds: 2));

    expect(world.exercises.isInitialized, isTrue);
  });
}

Exercise _library() =>
    Exercise.fromJson({'id': 'bench', 'name': 'Bench Press', 'category': 'Barbell', 'target': 'Chest'});

/// The notifiers, wired as the app wires them (#917), and the server they
/// talk to.
class _World {
  final String uid;
  final Object offlineError;
  final access = RemoteAccess();
  final localExercises = MockExerciseService();
  final remoteExercises = MockRemoteExerciseService();
  final library = MockExerciseLibraryService();
  final catalog = MockLocalCatalogService();
  final preferences = MockRemoteExercisePreferenceService();
  final pending = _Pending();
  final localTemplates = MockTemplateService();
  final remoteTemplates = MockRemoteTemplateService();
  final localFolders = _Folders();
  final remoteFolders = MockApiTemplateFolderService();
  final filing = MockRemoteTemplateFilingService();
  final pendingTemplates = _PendingTemplates();
  final localPrograms = MockLocalProgramService();
  final remotePrograms = MockRemoteProgramService();
  final notes = NoteStore();
  final localWorkouts = MockWorkoutService();
  final remoteWorkouts = MockRemoteWorkoutService();

  late final Exercises exercises;
  late final Workouts workouts;
  late final Templates templates;
  late final Programs programs;

  /// What reached the server, in order.
  final sent = <String>[];
  final renamed = <(String, String)>[];
  final refused = <String>[];
  final takenNames = <String>{};
  var landed = 0;
  bool refuseExercises = false;
  bool refuseWorkouts = false;
  bool _offline = false;
  bool _hangs = false;

  new(this.uid, this.offlineError) {
    Future<T> answer<T>(T Function() row, String said) async {
      if (_hangs) return Completer<T>().future;
      if (_offline) throw offlineError;
      sent.add(said);
      return row();
    }

    when(localExercises.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [_library()]));
    when(library.getLibrary(cached: anyNamed('cached'))).thenAnswer(
      (_) async =>
          ((exercises: [_library()], glossary: SearchGlossary.empty()), (version: 'run-1', locale: 'en', etag: null)),
    );
    when(preferences.getExercisePreferences()).thenAnswer((_) async => <ExercisePreference>[]);
    // the account's list answers: what hangs is what the device owes
    when(remoteExercises.getOwnExercises()).thenAnswer((_) async {
      if (_offline) throw offlineError;
      return <Exercise>[];
    });
    when(remoteExercises.makeExercise(any)).thenAnswer((i) async {
      final made = i.positionalArguments.first as Exercise;
      if (_hangs) return Completer<Exercise>().future;
      if (_offline) throw offlineError;
      if (refuseExercises) throw refusedAs({'code': 'invalid_category'});
      if (takenNames.contains(made.name)) return Exercise.fromJson({...made.toMap(), 'id': 'theirs-${made.name}'});
      sent.add('exercise ${made.name}');
      return made;
    });
    when(remoteWorkouts.saveWorkout(any)).thenAnswer((i) {
      final workout = i.positionalArguments.first as Workout;
      final names = {for (final each in workout) each.exercise.id};
      // the server refuses a workout naming an exercise it lacks
      if (!_offline && !_hangs && (refuseWorkouts || refused.any(names.contains))) {
        sent.add('workout ${workout.id}');
        throw refusedAs({'code': 'unknown_exercise'}, status: 404);
      }
      return answer(() => Workout.fromJson({...workout.toMap(), 'synced': true}), 'workout ${workout.id}');
    });
    when(localWorkouts.getWorkoutHistory(any)).thenAnswer((_) async => <Workout>[]);
    when(localWorkouts.getWorkout(any, any)).thenAnswer((_) async => null);
    when(localTemplates.getTemplates(any)).thenAnswer((_) async => <Template>[]);
    when(remoteTemplates.getTemplates()).thenAnswer((_) async => <Template>[]);
    when(remoteTemplates.saveTemplate(any)).thenAnswer((i) {
      final template = i.positionalArguments.first as Template;
      return answer(() => template, 'template ${template.id}');
    });
    when(remoteFolders.getFolders(userId: anyNamed('userId'))).thenAnswer((_) async => <TemplateFolder>[]);
    when(remoteFolders.createFolder(userId: anyNamed('userId'), folder: anyNamed('folder'))).thenAnswer((i) {
      final folder = i.namedArguments[#folder] as TemplateFolder;
      return answer(() => folder, 'folder ${folder.name}');
    });
    when(remoteFolders.deleteFolder(userId: anyNamed('userId'), folderId: anyNamed('folderId'))).thenAnswer((i) {
      return answer(() {}, 'folder delete ${i.namedArguments[#folderId]}');
    });
    when(filing.getTemplate(any))
        .thenAnswer((i) async => Template.empty(id: i.positionalArguments.first as String, order: 0));
    when(filing.moveTemplate(any, folderId: anyNamed('folderId'))).thenAnswer(
      (i) async => i.positionalArguments.first as Template,
    );
    when(localPrograms.getPrograms(any)).thenAnswer((_) async => <Program>[]);
    when(remotePrograms.replayProgram(any, sessions: anyNamed('sessions'))).thenAnswer((i) {
      final program = i.positionalArguments.first as Program;
      return answer(() => (row: program, created: true), 'program ${program.name}');
    });
    when(remotePrograms.replayProgramAction(any)).thenAnswer((i) {
      final action = i.positionalArguments.first as ProgramAction;
      return answer(() => (row: action, created: true), 'step ${action.from}→${action.to}');
    });

    exercises =
        Exercises(
            remoteService: remoteExercises,
            remote: access,
            service: localExercises,
            libraryService: library,
            catalogService: catalog,
            preferenceService: preferences,
            pendingService: pending,
            noteService: notes,
          )
          ..userId = uid
          ..isInitialized = true
          ..numbered = ((name, number) => '$name ($number)')
          ..onCreateRenamed = ((exercise, {required from}) => renamed.add((from, exercise.name)))
          ..onCreateRefused = ((exercise) => refused.add(exercise.id));
    workouts = Workouts(service: localWorkouts, remoteService: remoteWorkouts, remote: access)..userId = uid;
    templates = Templates(
      remoteService: remoteTemplates,
      service: localTemplates,
      configService: MockRemoteConfigService(),
      folderService: localFolders,
      remoteFolderService: remoteFolders,
      filingService: filing,
      pending: pendingTemplates,
      remote: access,
    )..userId = uid;

    programs = Programs(
      service: localPrograms,
      remoteService: remotePrograms,
      templates: localTemplates,
      remote: access,
    )..userId = uid;

    // as the app wires them: what names an owed thing waits for it, and one
    // signal sends what waited once anything lands
    workouts
      ..namedFirst = exercises.sendOwedCreates
      ..onLanded = () {
        landed++;
        unawaited(programs.sendOwed());
      };
    programs
      ..namedFirst = exercises.sendOwedCreates
      ..foldersFirst = templates.sendOwedFolders
      ..workoutFirst = workouts.isOnServer;
    templates.namedFirst = exercises.sendOwedCreates;
    void somethingLanded() {
      unawaited(templates.refresh());
      unawaited(workouts.syncPendingWorkouts().then((_) => programs.sendOwed()));
    }

    exercises.onCreatesLanded = somethingLanded;
    templates.onFoldersLanded = somethingLanded;
  }

  void goOffline() => _offline = true;

  void goOnline() => _offline = false;

  void hang() {
    _hangs = true;
    notes.hangs = true;
  }

  /// Every send behind the device's writes, done.
  Future<void> settle() async {
    for (final _ in Iterable<void>.generate(5)) {
      await exercises.creating;
      await workouts.sending;
      await templates.sendingFolders;
      await programs.sending;
      await pumpEventQueue();
    }
  }
}

class _Pending implements PendingExerciseEditService {
  final marked = <String, Map<String, PendingExerciseEdit>>{};

  @override
  Future<Map<String, PendingExerciseEdit>> read(String userId) async => {...?marked[userId]};

  @override
  Future<void> mark(String exerciseId, String userId, PendingExerciseEdit? edit) async {
    final held = marked.putIfAbsent(userId, () => {});
    switch (edit) {
      case final PendingExerciseEdit edit:
        held[exerciseId] = edit;
      case null:
        held.remove(exerciseId);
    }
  }
}

class _PendingTemplates implements PendingTemplateService {
  final owed = <String, Template?>{};

  @override
  Future<Map<String, Template?>> getPending(String userId) async => Map.of(owed);

  @override
  Future<void> markPending(String templateId, Template base) async => owed.putIfAbsent(templateId, () => base);

  @override
  Future<void> clearPending(String templateId) async => owed.remove(templateId);
}

/// The device's folders and what it owes of them, as the mirror keeps them.
class _Folders implements LocalTemplateFolderService {
  final rows = <String, TemplateFolder>{};
  final owing = <String, (TemplateFolder, OwedFolder)>{};
  final filings = <String, String?>{};

  @override
  Future<Iterable<TemplateFolder>> getFolders(String userId) async => [
    for (final each in rows.values)
      if (owing[each.id]?.$2 != .deleted) each,
  ];

  @override
  Future<void> storeFolders(Iterable<TemplateFolder> folders, String userId) async {
    for (final each in folders) {
      rows[each.id!] = each;
    }
  }

  @override
  Future<void> storeFolder(TemplateFolder folder, String userId) async => rows[folder.id!] = folder;

  @override
  Future<void> deleteFolder(String folderId, String userId) async => rows.remove(folderId);

  @override
  Future<void> owe(TemplateFolder folder, String userId, OwedFolder owed) async {
    rows[folder.id!] = folder;
    owing[folder.id!] = (folder, owed);
  }

  @override
  Future<List<(TemplateFolder, OwedFolder)>> owed(String userId) async => [...owing.values];

  @override
  Future<void> settle(String folderId, String userId) async => owing.remove(folderId);

  @override
  Future<void> adopt(String mine, TemplateFolder theirs, String userId) async {
    rows.remove(mine);
    owing.remove(mine);
    rows[theirs.id!] = theirs;
  }

  @override
  Future<void> oweFiling(String templateId, String? folderId) async => filings[templateId] = folderId;

  @override
  Future<Map<String, String?>> owedFilings(String userId) async => {...filings};

  @override
  Future<void> settleFiling(String templateId) async => filings.remove(templateId);
}

// What a list of exercises offers on the Exercises tab, it offers where
// exercises are picked (#840): the archive, and a new exercise. With the tab
// switched off (#608) a picker is the only list of exercises on screen, so
// without these an archived exercise could not be reached at all, and the
// picker that answers with one exercise could make none.
//
// Drives the real app, as picker_grouping_in_picker_test.dart does.
import 'dart:async';

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/exercises/exercise_picker_dialog.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/search_field.dart';
import 'package:heart/presentation/widgets/workout/workout_detail.dart' show WorkoutDetailKeys;
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

void main() {
  const userId = 'u1';
  final bench = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
  final curl = Exercise(name: 'My Curl', category: .dumbbell, target: .arms, isMine: true).copyWith(isArchived: true);
  final row = Exercise(name: 'My Row', category: .dumbbell, target: .back, isMine: true).copyWith(isArchived: true);

  late MockLocalDatabase db;
  late MockApi api;
  late MockCdn cdn;

  void library(List<Exercise> exercises) {
    when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, exercises));
  }

  setUp(() {
    db = MockLocalDatabase();
    api = MockApi();
    cdn = MockCdn();
    stubStartup(db, api);
    library([bench, curl, row]);
    when(db.storeExercises(any, userId: anyNamed('userId'))).thenAnswer((_) async {});
    when(api.makeExercise(any)).thenAnswer((i) async => i.positionalArguments.single as Exercise);
    when(api.replayExercise(any))
        .thenAnswer((i) async => (row: i.positionalArguments.single as Exercise, created: true));
    when(api.editExercise(any)).thenAnswer((i) async => i.positionalArguments.single as Exercise);
    when(db.startWorkout(any, any)).thenAnswer((_) async {});
    when(db.startExercise(any, any)).thenAnswer((_) async {});
    when(cdn.getSampleTemplates()).thenAnswer((_) async => <Template>[]);
    when(db.getTemplates(any)).thenAnswer((_) async => <Template>[]);
    when(api.getTemplates()).thenAnswer((_) async => null);
    when(db.getTemplateFolders(userId)).thenAnswer((_) async => <TemplateFolder>[]);
    when(api.getFolders(userId: anyNamed('userId'))).thenAnswer((_) async => <TemplateFolder>[]);
  });

  Future<void> launch(WidgetTester tester, {Size size = const Size(390, 844), bool tabOff = true}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (tabOff) SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-exercisesTab': 'off'});
    await const TestAppHarness().pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: cdn,
      firebaseAuth: MockFirebaseAuth(
        mockUser: MockUser(uid: userId, email: '$userId@test'),
        signedIn: true,
      ),
      hasLocalNotifications: false,
      settle: false,
    );
    await tester.tapByKey(AppKeys.workoutStack);
    await tester.pumpTimes();
    // the startup chain never resolves under a widget test's clock
    await Exercises.of(tester.element(find.byType(MaterialApp))).init();
    await tester.pumpTimes();
  }

  Future<void> openWorkoutPicker(WidgetTester tester) async {
    await tester.tapByKey(WorkoutDetailKeys.startNewWorkout);
    await tester.pumpTimes();
    await tester.tapByKey(WorkoutDetailKeys.addExercises);
    await tester.pumpTimes();
  }

  /// The picker that answers with one exercise, and what it answered.
  Future<Future<Exercise?>> openSinglePicker(WidgetTester tester, {String? Function(Exercise)? refuses}) async {
    final answer = showSingleExercisePicker(tester.element(find.byKey(AppKeys.workoutStack)), refuses: refuses);
    await tester.pumpTimes();
    return answer;
  }

  L l(WidgetTester tester) => L.of(tester.element(find.byType(Navigator).first));

  Future<void> showArchived(WidgetTester tester, Key options) async {
    await tester.tapByKey(options);
    await tester.pumpTimes();
    await tester.tap(find.text(l(tester).showArchived));
    await tester.pumpTimes();
    expect(find.text(l(tester).archivedExercises), findsOneWidget);
  }

  for (final (name, options, open) in <(String, Key, Future<void> Function(WidgetTester))>[
    ('the workout picker', WorkoutDetailKeys.libraryOptions, openWorkoutPicker),
    ('the picker that answers with one exercise', AppKeys.pickerOptions, openSinglePicker),
  ]) {
    testWidgets('with the Exercises tab off, $name reaches the archive and takes an exercise out of it', (
      tester,
    ) async {
      await launch(tester);
      expect(find.byKey(AppKeys.exercisesStack), findsNothing);
      await open(tester);
      expect(find.text(curl.name), findsNothing, reason: 'archived, so not in the list');

      await showArchived(tester, options);
      expect(find.text(curl.name), findsOneWidget);
      expect(find.text(row.name), findsOneWidget);

      await tester.tapByKey(AppKeys.unarchiveExercise(curl.id));
      await tester.pumpTimes();

      // one is left, so the archive stays; the one taken out is gone from it
      expect(find.text(l(tester).archivedExercises), findsOneWidget);
      expect(find.byKey(AppKeys.unarchiveExercise(curl.id)), findsNothing);
      final stored = verify(db.storeExercises(captureAny, userId: userId)).captured.last as List<Exercise>;
      expect(stored.single.id, curl.id);
      expect(stored.single.isArchived, isFalse);

      // the last one out closes it, onto the picker, which lists both now
      await tester.tapByKey(AppKeys.unarchiveExercise(row.id));
      await tester.pumpTimes();
      expect(find.text(l(tester).archivedExercises), findsNothing);
      expect(find.text(curl.name), findsOneWidget);
      expect(find.text(row.name), findsOneWidget);
      expect(find.text(bench.name), findsOneWidget);

      // and with nothing archived there is no archive to show
      await tester.tapByKey(options);
      await tester.pumpTimes();
      expect(find.text(l(tester).newExercise), findsOneWidget);
      expect(find.text(l(tester).showArchived), findsNothing);
    });
  }

  testWidgets('taking one out that fails says so, and the archive stays up', (tester) async {
    await launch(tester);
    await openWorkoutPicker(tester);
    await showArchived(tester, WorkoutDetailKeys.libraryOptions);
    when(db.storeExercises(any, userId: anyNamed('userId'))).thenThrow(StateError('disk full'));

    await tester.tapByKey(AppKeys.unarchiveExercise(curl.id));
    await tester.pumpTimes();

    // in the dialog, where it can be read: a snack is drawn on the page
    // under the picker and the archive both
    final card = find.ancestor(of: find.text(l(tester).archivedExercises), matching: find.byType(Card));
    expect(
      find.descendant(of: card, matching: find.text(l(tester).exerciseUnarchiveFailed(curl.name))),
      findsOneWidget,
    );
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text(l(tester).archivedExercises), findsOneWidget);
    expect(find.byKey(AppKeys.unarchiveExercise(curl.id)), findsOneWidget, reason: 'still archived');
    expect(tester.takeException(), isNull);

    // and the next one that works takes the line away
    when(db.storeExercises(any, userId: anyNamed('userId'))).thenAnswer((_) async {});
    await tester.tapByKey(AppKeys.unarchiveExercise(curl.id));
    await tester.pumpTimes();
    expect(find.text(l(tester).exerciseUnarchiveFailed(curl.name)), findsNothing);
  });

  testWidgets('one on its way out is not sent twice', (tester) async {
    await launch(tester);
    await openWorkoutPicker(tester);
    await showArchived(tester, WorkoutDetailKeys.libraryOptions);
    final answer = Completer<Exercise>();
    when(api.editExercise(any)).thenAnswer((_) => answer.future);

    await tester.tapByKey(AppKeys.unarchiveExercise(curl.id));
    await tester.tap(find.byKey(AppKeys.unarchiveExercise(curl.id)), warnIfMissed: false);
    await tester.pump();
    expect(tester.widget<IconButton>(find.byKey(AppKeys.unarchiveExercise(curl.id))).onPressed, isNull);
    // the other row is its own
    expect(tester.widget<IconButton>(find.byKey(AppKeys.unarchiveExercise(row.id))).onPressed, isNotNull);

    answer.complete(curl.copyWith(isArchived: false));
    await tester.pumpTimes();
    verify(api.editExercise(any)).called(1);
    expect(find.byKey(AppKeys.unarchiveExercise(curl.id)), findsNothing);
  });

  testWidgets('an archive emptied from elsewhere closes the dialog over the picker', (tester) async {
    await launch(tester);
    await openWorkoutPicker(tester);
    await showArchived(tester, WorkoutDetailKeys.libraryOptions);
    final exercises = Exercises.of(tester.element(find.byType(MaterialApp)));

    // as a sync would
    await exercises.unarchive(curl);
    await exercises.unarchive(row);
    await tester.pumpTimes();

    expect(find.text(l(tester).archivedExercises), findsNothing);
    expect(find.byKey(WorkoutDetailKeys.libraryOptions), findsOneWidget, reason: 'the picker under it stays');
    expect(tester.takeException(), isNull);
  });

  testWidgets('one taken out is in the list under the archive: a search it fails is dropped, one it passes kept', (
    tester,
  ) async {
    await launch(tester);
    await openWorkoutPicker(tester);
    final search = find.descendant(of: find.byType(SearchField), matching: find.byType(TextField));
    String typed() => tester.widget<TextField>(search).controller?.text ?? '';

    await tester.enterTextAndWait(search, 'my');
    await tester.pumpTimes();
    await showArchived(tester, WorkoutDetailKeys.libraryOptions);
    await tester.tapByKey(AppKeys.unarchiveExercise(curl.id));
    await tester.pumpTimes();
    expect(typed(), 'my', reason: 'My Curl answers it');

    await tester.tap(find.widgetWithIcon(IconButton, Icons.close_rounded).last);
    await tester.pumpTimes();
    await tester.enterTextAndWait(search, 'bench');
    await tester.pumpTimes();
    await showArchived(tester, WorkoutDetailKeys.libraryOptions);
    await tester.tapByKey(AppKeys.unarchiveExercise(row.id));
    await tester.pumpTimes();
    expect(typed(), isEmpty, reason: 'My Row does not');
    expect(find.text(row.name), findsOneWidget);
  });

  testWidgets('the Exercises tab\'s archive, emptied from elsewhere while it is up, gives way to the library', (
    tester,
  ) async {
    await launch(tester, tabOff: false);
    await tester.tapByKey(AppKeys.exercisesStack);
    await tester.pumpTimes();
    await tester.tap(find.byTooltip(l(tester).exerciseOptions));
    await tester.pumpTimes();
    await tester.tap(find.text(l(tester).showArchived));
    await tester.pumpTimes();
    expect(find.text(l(tester).archivedExercises), findsOneWidget);
    final exercises = Exercises.of(tester.element(find.byType(MaterialApp)));

    await exercises.unarchive(curl);
    await tester.pumpTimes();
    expect(find.text(l(tester).archivedExercises), findsOneWidget, reason: 'one is left');
    await exercises.unarchive(row);
    await tester.pumpTimes();

    expect(find.text(l(tester).archivedExercises), findsNothing);
    expect(find.text(bench.name), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final size in const [Size(320, 700), Size(390, 844), Size(1194, 834)]) {
    testWidgets('the archive over a picker at ${size.width.toInt()}pt: a card of rows with whole targets', (
      tester,
    ) async {
      await launch(tester, size: size);
      await openWorkoutPicker(tester);
      await showArchived(tester, WorkoutDetailKeys.libraryOptions);

      final card = tester.getRect(
        find.ancestor(of: find.text(l(tester).archivedExercises), matching: find.byType(Card)),
      );
      expect(card.left >= 0 && card.right <= size.width, isTrue, reason: '$card');
      // a list of names is never the width of a tablet
      expect(card.width, lessThanOrEqualTo(600));
      for (final button in [
        find.byKey(AppKeys.unarchiveExercise(curl.id)),
        find.byKey(AppKeys.unarchiveExercise(row.id)),
        find.descendant(
          of: find.ancestor(of: find.text(l(tester).archivedExercises), matching: find.byType(Card)),
          matching: find.widgetWithIcon(IconButton, Icons.close_rounded),
        ),
      ]) {
        final rect = tester.getRect(button);
        expect(rect.width >= 44 && rect.height >= 44, isTrue, reason: '$button is $rect');
        expect(rect.left >= card.left && rect.right <= card.right, isTrue, reason: '$button at $rect in $card');
      }
      expect(tester.takeException(), isNull);
    });
  }

  group('a new exercise from the picker that answers with one', () {
    const name = 'Hack Squat';

    Future<void> create(WidgetTester tester, {bool saves = true}) async {
      await tester.tapByKey(AppKeys.pickerOptions);
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.pickerNewExercise);
      await tester.pumpTimes();
      expect(find.text('Create new exercise'), findsOneWidget);
      await tester.enterTextAndWait(find.byKey(AppKeys.newExerciseName), name);
      await tester.tap(find.text('Legs'));
      await tester.pumpTimes();
      // ten category chips wrap past the test surface's fold
      await tester.ensureVisible(find.text('Machine'));
      await tester.pumpTimes();
      await tester.tap(find.text('Machine'));
      await tester.pumpTimes();
      await tester.tap(find.widgetWithText(PrimaryButton, 'Save').last);
      await tester.pumpTimes();
      if (saves) expect(find.text('Create new exercise'), findsNothing);
    }

    testWidgets('is the answer', (tester) async {
      library([bench]);
      await launch(tester);
      final answer = await openSinglePicker(tester);

      await create(tester);

      final made = await answer;
      expect(made?.name, name);
      expect(made?.isMine, isTrue);
      expect(find.byKey(AppKeys.pickerOptions), findsNothing, reason: 'answered, so closed');
      verify(api.replayExercise(any)).called(1);
    });

    testWidgets('a search that found nothing offers it, under the name typed', (tester) async {
      library([bench]);
      await launch(tester);
      await openSinglePicker(tester);
      final search = find.descendant(of: find.byType(SearchField), matching: find.byType(TextField));

      await tester.enterTextAndWait(search, name);
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.pickerCreateExercise);
      await tester.pumpTimes();

      expect(find.text('Create new exercise'), findsOneWidget);
      expect(tester.widget<TextField>(find.byKey(AppKeys.newExerciseName)).controller?.text, name);
    });

    testWidgets('one that could not be saved says so in its own dialog, which stays for another try', (tester) async {
      library([bench]);
      await launch(tester);
      var answered = false;
      final answer = await openSinglePicker(tester);
      unawaited(answer.then((_) => answered = true));
      // the device is where it is saved first (#917): only its own write can fail the dialog
      when(db.storeExercises(any, userId: anyNamed('userId'))).thenThrow(ArgumentError('No such category'));
      // for an account, kept with its mark in one write
      when(db.storeMadeExercise(any, any)).thenThrow(ArgumentError('No such category'));

      await create(tester, saves: false);

      expect(find.text('Create new exercise'), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(AppKeys.newExerciseFailure)).data, 'No such category');
      expect(find.byType(SnackBar), findsNothing);
      expect(answered, isFalse);

      when(db.storeExercises(any, userId: anyNamed('userId'))).thenAnswer((_) async {});
      when(db.storeMadeExercise(any, any)).thenAnswer((_) async {});
      await tester.tap(find.widgetWithText(PrimaryButton, 'Save').last);
      await tester.pumpTimes();
      expect(find.text('Create new exercise'), findsNothing);
      expect((await answer)?.name, name);
    });

    testWidgets('one the question refuses stays in the list, found by the search, and is no answer', (tester) async {
      library([bench]);
      await launch(tester);
      var answered = false;
      final answer = await openSinglePicker(tester, refuses: (each) => each.name == name ? 'Not this one' : null);
      unawaited(answer.then((_) => answered = true));

      await create(tester);

      expect(answered, isFalse);
      expect(find.byKey(AppKeys.pickerOptions), findsOneWidget);
      final search = find.descendant(of: find.byType(SearchField), matching: find.byType(TextField));
      expect(tester.widget<TextField>(search).controller?.text, name);
      expect(find.text(name), findsWidgets);
    });
  });
}

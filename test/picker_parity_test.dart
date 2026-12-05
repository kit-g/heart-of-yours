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

    expect(find.text(l(tester).exerciseUnarchiveFailed(curl.name)), findsOneWidget);
    expect(find.text(l(tester).archivedExercises), findsOneWidget);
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

    Future<void> create(WidgetTester tester) async {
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
      expect(find.text('Create new exercise'), findsNothing);
    }

    testWidgets('is the answer', (tester) async {
      library([bench]);
      // wide enough for the new exercise's own header in the test font
      await launch(tester, size: const Size(800, 600));
      final answer = await openSinglePicker(tester);

      await create(tester);

      final made = await answer;
      expect(made?.name, name);
      expect(made?.isMine, isTrue);
      expect(find.byKey(AppKeys.pickerOptions), findsNothing, reason: 'answered, so closed');
      verify(api.makeExercise(any)).called(1);
    });

    testWidgets('one the question refuses stays in the list, found by the search, and is no answer', (tester) async {
      library([bench]);
      await launch(tester, size: const Size(800, 600));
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

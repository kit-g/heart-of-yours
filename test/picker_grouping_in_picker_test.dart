// A picker shown over a page groups the library from its own header (#827):
// the menu Settings and the Exercises tab's options show, on a button beside
// the picker's other controls. With the Exercises tab switched off (#608) it
// is the only place on screen that does. One choice, wherever it is made.
//
// Drives the real app, as new_exercise_from_picker_test.dart does.
import 'dart:async';

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/widgets/exercises/exercise_picker_dialog.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/workout/workout_detail.dart' show WorkoutDetailKeys;
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

void main() {
  const userId = 'u1';
  final bench = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
  final squat = Exercise(name: 'Squat', category: .barbell, target: .legs);

  late MockLocalDatabase db;
  late MockApi api;
  late MockCdn cdn;

  setUp(() {
    db = MockLocalDatabase();
    api = MockApi();
    cdn = MockCdn();
    stubStartup(db, api);
    when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [bench, squat]));
    when(db.startWorkout(any, any)).thenAnswer((_) async {});
    when(db.startExercise(any, any)).thenAnswer((_) async {});
    when(cdn.getSampleTemplates()).thenAnswer((_) async => <Template>[]);
    when(db.getTemplates(any)).thenAnswer((_) async => <Template>[]);
    when(api.getTemplates()).thenAnswer((_) async => null);
    when(db.getTemplateFolders(userId)).thenAnswer((_) async => <TemplateFolder>[]);
    when(api.getFolders(userId: anyNamed('userId'))).thenAnswer((_) async => <TemplateFolder>[]);
  });

  Preferences preferences(WidgetTester tester) => Preferences.of(tester.element(find.byType(MaterialApp)));

  Future<void> launch(WidgetTester tester, {Size size = const Size(390, 844), bool tabOff = false}) async {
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

  /// An empty workout, open on its picker.
  Future<void> openWorkoutPicker(WidgetTester tester) async {
    await tester.tapByKey(WorkoutDetailKeys.startNewWorkout);
    await tester.pumpTimes();
    await tester.tapByKey(WorkoutDetailKeys.addExercises);
    await tester.pumpTimes();
  }

  Finder choice(String label) {
    return find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => w is CheckedPopupMenuItem));
  }

  bool checked(WidgetTester tester, String label) => tester.widget<CheckedPopupMenuItem>(choice(label)).checked;

  Future<void> regroup(WidgetTester tester, {required String from, required String to}) async {
    await tester.tapByKey(AppKeys.pickerGroupingButton);
    await tester.pumpTimes();
    // headed, as the same choices are in the Exercises tab's options
    expect(
      find.descendant(of: find.byWidgetPredicate((w) => w is PopupMenuEntry), matching: find.text('Group exercises')),
      findsOneWidget,
    );
    expect(checked(tester, from), isTrue);
    expect(checked(tester, to), isFalse);
    await tester.tap(choice(to));
    await tester.pumpTimes();
  }

  for (final (tab, off) in [('on', false), ('switched off', true)]) {
    testWidgets('with the Exercises tab $tab, the workout picker groups the library and ungroups it', (tester) async {
      await launch(tester, tabOff: off);
      expect(find.byKey(AppKeys.exercisesStack), off ? findsNothing : findsOneWidget);
      await openWorkoutPicker(tester);
      expect(find.text(bench.name), findsOneWidget);
      expect(find.byTooltip('Group exercises'), findsOneWidget);

      await regroup(tester, from: 'None', to: 'Target');

      expect(preferences(tester).pickerGrouping, PickerGrouping.target);
      // folded headings, in place of the list; the picker is still up
      expect(find.text('Legs'), findsOneWidget);
      expect(find.text(bench.name), findsNothing);
      expect(find.byKey(WorkoutDetailKeys.addExerciseButton), findsOneWidget);

      await regroup(tester, from: 'Target', to: 'None');

      expect(preferences(tester).pickerGrouping, PickerGrouping.none);
      expect(find.text(bench.name), findsOneWidget);
    });
  }

  testWidgets('grouped in a picker is grouped in the Exercises tab', (tester) async {
    await launch(tester);
    unawaited(showSingleExercisePicker(tester.element(find.byKey(AppKeys.workoutStack))));
    await tester.pumpTimes();
    await regroup(tester, from: 'None', to: 'Category');
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpTimes();

    await tester.tapByKey(AppKeys.exercisesStack);
    await tester.pumpTimes();

    expect(find.text('Barbell'), findsWidgets);
    expect(find.text(bench.name), findsNothing);
  });

  for (final size in const [Size(320, 700), Size(1194, 834)]) {
    testWidgets('the picker\'s header holds its controls at ${size.width.toInt()}pt, with a count beside them', (
      tester,
    ) async {
      await launch(tester, size: size);
      await openWorkoutPicker(tester);
      await tester.tap(find.text(bench.name));
      await tester.tap(find.text(squat.name));
      await tester.pumpTimes();

      expect(tester.takeException(), isNull);
      final card = tester.getRect(
        find.ancestor(of: find.byKey(AppKeys.pickerGroupingButton), matching: find.byType(Card)),
      );
      for (final control in [
        find.byKey(AppKeys.pickerGroupingButton),
        find.byKey(WorkoutDetailKeys.newExercise),
        find.byKey(WorkoutDetailKeys.addExerciseButton),
      ]) {
        final rect = tester.getRect(control);
        expect(rect.left >= card.left && rect.right <= card.right, isTrue, reason: '$control at $rect in $card');
      }

      // the menu opens inside the window
      await tester.tapByKey(AppKeys.pickerGroupingButton);
      await tester.pumpTimes();
      final menu = tester.getRect(choice('Movement'));
      expect(menu.left >= 0 && menu.right <= size.width, isTrue, reason: '$menu');
    });
  }

  testWidgets('the picker that answers with one exercise groups the same way', (tester) async {
    await launch(tester, tabOff: true);
    final context = tester.element(find.byKey(AppKeys.workoutStack));
    unawaited(showSingleExercisePicker(context));
    await tester.pumpTimes();
    expect(find.text(bench.name), findsOneWidget);

    await regroup(tester, from: 'None', to: 'Target');

    expect(preferences(tester).pickerGrouping, PickerGrouping.target);
    expect(find.text(bench.name), findsNothing);
    expect(find.text('Chest'), findsWidgets);
  });
}

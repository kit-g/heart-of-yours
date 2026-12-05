// A picker shown over a page groups the library from its own header (#827).
// The picker a workout adds from carries the Exercises tab's own ⋯ (a new
// exercise, the groupings, the archive when it holds anything), and so does
// the one that answers with a single exercise (#840). With the Exercises tab
// switched off (#608) these are the only places on screen that group. One
// choice, wherever it is made.
//
// Drives the real app, as new_exercise_from_picker_test.dart does.
import 'dart:async';
import 'dart:math' as math;

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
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

  Future<void> launch(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    bool tabOff = false,
    Locale? locale,
    double scale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (locale != null) {
      tester.platformDispatcher.localesTestValue = [locale];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    }
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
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

  L l(WidgetTester tester) => L.of(tester.element(find.byType(Navigator).first));

  Future<void> regroup(WidgetTester tester, Key button, {required String from, required String to}) async {
    await tester.tapByKey(button);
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
      // the tab's own control, where the tab is there to compare
      expect(find.byTooltip('Exercise options'), findsOneWidget);

      await regroup(tester, WorkoutDetailKeys.libraryOptions, from: 'None', to: 'Target');

      expect(preferences(tester).pickerGrouping, PickerGrouping.target);
      // folded headings, in place of the list; the picker is still up
      expect(find.text('Legs'), findsOneWidget);
      expect(find.text(bench.name), findsNothing);
      expect(find.byKey(WorkoutDetailKeys.addExerciseButton), findsOneWidget);

      await regroup(tester, WorkoutDetailKeys.libraryOptions, from: 'Target', to: 'None');

      expect(preferences(tester).pickerGrouping, PickerGrouping.none);
      expect(find.text(bench.name), findsOneWidget);
    });
  }

  testWidgets('the workout picker\'s ⋯ is the Exercises tab\'s: the same lines, the archive among them', (
    tester,
  ) async {
    final archived = Exercise(
      name: 'My Curl',
      category: .dumbbell,
      target: .arms,
      isMine: true,
    ).copyWith(isArchived: true);
    when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [bench, squat, archived]));
    await launch(tester);
    List<String> lines() => [
      for (final text in tester.widgetList<Text>(
        find.descendant(of: find.byWidgetPredicate((w) => w is PopupMenuEntry), matching: find.byType(Text)),
      ))
        text.data ?? '',
    ];

    await tester.tapByKey(AppKeys.exercisesStack);
    await tester.pumpTimes();
    await tester.tap(find.byTooltip('Exercise options'));
    await tester.pumpTimes();
    final tab = lines();
    expect(tab, containsAll(['New exercise', 'Show archived', 'Group exercises', 'Movement']));
    await tester.tapAt(const Offset(4, 400));
    await tester.pumpTimes();

    await tester.tapByKey(AppKeys.workoutStack);
    await tester.pumpTimes();
    await openWorkoutPicker(tester);
    await tester.tapByKey(WorkoutDetailKeys.libraryOptions);
    await tester.pumpTimes();
    expect(lines(), tab);
  });

  testWidgets('New exercise is in the workout picker\'s ⋯, and opens the dialog', (tester) async {
    // wide enough for the dialog's own rows in the test font
    await launch(tester, size: const Size(800, 600));
    await openWorkoutPicker(tester);
    await tester.tapByKey(WorkoutDetailKeys.libraryOptions);
    await tester.pumpTimes();
    await tester.tapByKey(WorkoutDetailKeys.newExercise);
    await tester.pumpTimes();

    expect(find.byKey(AppKeys.newExerciseName), findsOneWidget);
  });

  testWidgets('a grouping picked over a search clears it: a search lists by match, grouped or not', (tester) async {
    await launch(tester);
    await openWorkoutPicker(tester);
    final search = find.descendant(of: find.byType(SearchField), matching: find.byType(TextField));
    await tester.enterTextAndWait(search, 'press');
    expect(find.text(squat.name), findsNothing);

    await regroup(tester, WorkoutDetailKeys.libraryOptions, from: 'None', to: 'Target');

    expect(tester.widget<TextField>(search).controller?.text, isEmpty);
    // grouped, and seen to be
    expect(find.text('Legs'), findsOneWidget);
    expect(find.text('Chest'), findsOneWidget);
  });

  testWidgets('grouped in a picker is grouped in the Exercises tab', (tester) async {
    await launch(tester);
    unawaited(showSingleExercisePicker(tester.element(find.byKey(AppKeys.workoutStack))));
    await tester.pumpTimes();
    await regroup(tester, AppKeys.pickerOptions, from: 'None', to: 'Category');
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpTimes();

    await tester.tapByKey(AppKeys.exercisesStack);
    await tester.pumpTimes();

    expect(find.text('Barbell'), findsWidgets);
    expect(find.text(bench.name), findsNothing);
  });

  // The count beside the controls keeps its number (#827): "Выбрано 2" and
  // "Sélection : 2" end in it, and an ellipsis took it first.
  for (final (locale, size, scale) in const [
    (Locale('en'), Size(320, 700), 1.0),
    (Locale('ru'), Size(320, 700), 1.0),
    (Locale('fr'), Size(320, 700), 1.0),
    (Locale('ru'), Size(360, 800), 1.15),
    (Locale('ru'), Size(360, 800), 1.5),
    (Locale('fr'), Size(360, 800), 1.5),
    // the largest sizes: nothing runs out of the card
    (Locale('ru'), Size(375, 812), 3.1),
    (Locale('ru'), Size(320, 700), 2.0),
    (Locale('en'), Size(1194, 834), 1.0),
  ]) {
    testWidgets(
      'the workout picker\'s header at ${size.width.toInt()}pt, ${scale}x, $locale: the whole count, and every control in the card',
      (tester) async {
        await launch(tester, size: size, locale: locale, scale: scale);
        await openWorkoutPicker(tester);
        await tester.tap(find.text(bench.name));
        await tester.tap(find.text(squat.name));
        await tester.pumpTimes();

        // The workout page behind the picker overflows its own bar at the
        // largest text in the longer languages; that is not this header's,
        // which is held to the card's edges below instead.
        tester.takeException();
        final card = tester.getRect(
          find.ancestor(of: find.byKey(WorkoutDetailKeys.libraryOptions), matching: find.byType(Card)),
        );
        // whole, on one line: scaled where it must be, never cut
        final count = find.text(l(tester).selected(2));
        expect(count, findsOneWidget);
        final paragraph = tester.renderObject<RenderParagraph>(count);
        expect(paragraph.didExceedMaxLines, isFalse);
        for (final control in [
          count,
          find.byKey(WorkoutDetailKeys.libraryOptions),
          find.byKey(WorkoutDetailKeys.addExerciseButton),
        ]) {
          final rect = tester.getRect(control);
          expect(
            rect.left >= card.left - .5 && rect.right <= card.right + .5,
            isTrue,
            reason: '$control at $rect in $card',
          );
        }
        // Add is its label's size, not what is left of the row
        expect(tester.getSize(find.byKey(WorkoutDetailKeys.addExerciseButton)).width, lessThan(card.width / 2));
        // the two icon buttons are whole targets
        for (final button in [
          find.widgetWithIcon(IconButton, Icons.close_rounded),
          find.byKey(WorkoutDetailKeys.libraryOptions),
        ]) {
          final Size(:width, :height) = tester.getSize(button);
          expect(width >= 48 && height >= 48, isTrue, reason: '$button is ${width}x$height');
        }

        // the menu opens inside the window, at its own width where the
        // window has it, whatever stands after the button
        await tester.tapByKey(WorkoutDetailKeys.libraryOptions);
        await tester.pumpTimes();
        final menu = tester.getRect(
          find.ancestor(of: choice(l(tester).movement), matching: find.byType(IntrinsicWidth)).first,
        );
        expect(menu.left >= 0 && menu.right <= size.width, isTrue, reason: '$menu');
        expect(menu.width, closeTo(math.min(240, size.width - 16), 1), reason: '$menu');
      },
    );
  }

  testWidgets('the picker that answers with one exercise groups the same way, from whole tap targets', (tester) async {
    await launch(tester, tabOff: true);
    final context = tester.element(find.byKey(AppKeys.workoutStack));
    unawaited(showSingleExercisePicker(context));
    await tester.pumpTimes();
    expect(find.text(bench.name), findsOneWidget);
    for (final button in [
      find.widgetWithIcon(IconButton, Icons.close_rounded),
      find.byKey(AppKeys.pickerOptions),
    ]) {
      final Size(:width, :height) = tester.getSize(button);
      expect(width >= 44 && height >= 44, isTrue, reason: '$button is ${width}x$height');
    }

    await regroup(tester, AppKeys.pickerOptions, from: 'None', to: 'Target');

    expect(preferences(tester).pickerGrouping, PickerGrouping.target);
    expect(find.text(bench.name), findsNothing);
    expect(find.text('Chest'), findsWidgets);
  });
}

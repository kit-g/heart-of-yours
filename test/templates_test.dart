// The Workout tab's Templates flow: `_TemplatesLayout`, `_TemplateCard` and
// `TemplateEditor` (lib/presentation/routes/workout/{templates,card,
// template_editor}.dart). The first two are private to the `workout.dart`
// library, so — unlike `GalleryPage` or the standalone adjust-times dialog —
// there is no way to pump them directly; every test here drives the real app
// through the router, the same way `workout_start_test.dart` and
// `a11y.dart` reach the workout tab.
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/routes/workout/workout.dart';
import 'package:heart/presentation/widgets/appbar_textfield.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/workout/workout_detail.dart' show WorkoutDetailKeys;
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

void main() {
  final bench = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
  const userId = 'u1';

  late MockLocalDatabase db;
  late MockApi api;
  late MockCdn cdn;
  late TestAppHarness harness;

  /// A template with one exercise (a card with nothing in it is not a
  /// meaningful fixture — every real template has at least one set).
  ///
  /// Built through `Template.empty`/`add` and then round-tripped through
  /// `toMap`/`fromJson` rather than left as the draft `Template.empty`
  /// produces: `empty` always sets `local: true` (the "never saved" mark),
  /// which made `Templates.saveEditable` call `api.saveTemplate` instead of
  /// `api.editTemplate` for what is meant to be an already-synced template —
  /// exactly what `db.getTemplates`/local mirror reads produce for real.
  Template template({required String id, required int order, String? name, TemplateFolder? folder}) {
    final draft = Template.empty(id: id, order: order, folder: folder);
    draft
      ..name = name
      ..add(bench);
    return Template.fromJson(draft.toMap());
  }

  setUp(() {
    db = MockLocalDatabase();
    api = MockApi();
    cdn = MockCdn();
    harness = const TestAppHarness();

    stubStartup(db, api);
    when(db.startWorkout(any, any)).thenAnswer((_) async {});

    // The templates/folders baseline: nothing anywhere, so every test starts
    // from the "without" state described in the ticket and only adds what it
    // needs. Both the local mirror and the samples config are asked for.
    when(cdn.getSampleTemplates()).thenAnswer((_) async => <Template>[]);
    when(db.getTemplates(null)).thenAnswer((_) async => <Template>[]);
    when(db.getTemplates(userId)).thenAnswer((_) async => <Template>[]);
    when(api.getTemplates()).thenAnswer((_) async => null);
    when(db.getTemplateFolders(userId)).thenAnswer((_) async => <TemplateFolder>[]);
    when(api.getFolders(userId: anyNamed('userId'))).thenAnswer((_) async => <TemplateFolder>[]);

    when(db.storeTemplateFolders(any, userId: anyNamed('userId'))).thenAnswer((_) async {});
    when(db.storeTemplateFolder(any, userId: anyNamed('userId'))).thenAnswer((_) async {});
    when(db.deleteTemplateFolder(any, userId: anyNamed('userId'))).thenAnswer((_) async {});
    when(db.storeTemplates(any, userId: anyNamed('userId'))).thenAnswer((_) async {});
    when(db.updateTemplate(any)).thenAnswer((_) async {});
    when(db.deleteTemplate(any)).thenAnswer((_) async {});
    when(db.startTemplate(order: anyNamed('order'), userId: anyNamed('userId'))).thenAnswer(
      (invocation) async => Template.empty(
        id: 'draft-1',
        order: invocation.namedArguments[#order] as int? ?? 0,
      ),
    );

    when(api.saveTemplate(any)).thenAnswer((i) async => i.positionalArguments.single as Template);
    when(api.editTemplate(any)).thenAnswer((i) async => i.positionalArguments.single as Template);
    when(api.deleteTemplate(any)).thenAnswer((_) async => true);
    when(
      api.moveTemplate(any, folderId: anyNamed('folderId')),
    ).thenAnswer((i) async {
      final t = i.positionalArguments.single as Template;
      final folderId = i.namedArguments[#folderId] as String?;
      return t.copyWith(
        folder: folderId == null ? null : TemplateFolder(id: folderId, name: 'Push'),
      );
    });
    when(
      api.createFolder(userId: anyNamed('userId'), folder: anyNamed('folder')),
    ).thenAnswer((i) async => (i.namedArguments[#folder] as TemplateFolder).copyWith(id: 'new-folder'));
    when(
      api.updateFolder(userId: anyNamed('userId'), folderId: anyNamed('folderId'), folder: anyNamed('folder')),
    ).thenAnswer((i) async => i.namedArguments[#folder] as TemplateFolder);
    when(
      api.deleteFolder(userId: anyNamed('userId'), folderId: anyNamed('folderId')),
    ).thenAnswer((_) async {});
  });

  /// Signs in as [userId] and lands on the Workout tab. With no active
  /// workout (`getActiveWorkout` answers null, per `stubStartup`) that tab is
  /// `WorkoutPage` showing `_TemplatesLayout` directly — no extra navigation
  /// needed once there.
  ///
  /// `Templates.init()` is called directly rather than left to the app's own
  /// startup chain: that chain runs inside `Zone.root` (see `_initApp` in
  /// `app.dart`), which a widget test's fake-time zone never pumps, so
  /// anything behind it — `Templates.init()` several turns deep, behind
  /// exercises and workouts init — never resolves no matter how many frames
  /// are pumped. `a11y.dart` hits the same wall for `Upsync`/`Backfill`
  /// and works around it the same way: calling the notifier directly.
  Future<void> openWorkoutTab(WidgetTester tester, {bool signedIn = true}) async {
    final firebase = signedIn
        ? MockFirebaseAuth(
            mockUser: MockUser(uid: userId, email: '$userId@test'),
            signedIn: true,
          )
        : MockFirebaseAuth(signedIn: false);
    await harness.pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: cdn,
      firebaseAuth: firebase,
      hasLocalNotifications: false,
      settle: false,
    );
    await tester.tapByKey(AppKeys.workoutStack);
    await tester.pumpTimes();
    if (signedIn) {
      final templates = Templates.of(tester.element(find.byType(MaterialApp)));
      await templates.init();
      // `_initSampleTemplates` (part of `init`) never calls `notifyListeners`
      // itself — on a real launch it always resolves before `_TemplatesLayout`
      // is ever built, so nothing needs telling. Here the tab is already on
      // screen before `init` is called, so without this the freshly-fetched
      // samples/templates/folders sit in the notifier unseen until some other
      // change happens to repaint it.
      templates.notifyListeners();
      await tester.pumpTimes();
    }
  }

  group('made or replaced elsewhere (#448)', () {
    /// Away from the app long enough to count as coming back to it.
    void leaveAndComeBack(WidgetTester tester) {
      for (final AppLifecycleState state in [.inactive, .hidden, .paused, .hidden, .inactive, .resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
    }

    testWidgets('a pull on the page reads the server again and shows what an assistant made', (tester) async {
      when(api.getTemplates()).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push')]);
      await openWorkoutTab(tester);
      expect(find.text('From the assistant'), findsNothing);

      when(api.getTemplates()).thenAnswer(
        (_) async => [
          template(id: 't1', order: 0, name: 'Push'),
          template(id: 't2', order: 1, name: 'From the assistant'),
        ],
      );
      when(api.getFolders(userId: anyNamed('userId'))).thenAnswer(
        (_) async => [TemplateFolder(id: 'f1', name: 'Assistant’s folder', order: 0)],
      );
      await tester.fling(find.byType(CustomScrollView).first, const Offset(0, 400), 1000);
      await tester.pumpTimes();

      expect(find.text('From the assistant'), findsOneWidget);
      expect(find.textContaining('Assistant’s folder'), findsOneWidget);
    });

    testWidgets('a template replaced elsewhere reads as replaced after the pull', (tester) async {
      when(api.getTemplates()).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push')]);
      await openWorkoutTab(tester);

      when(api.getTemplates()).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push, by the assistant')]);
      await tester.fling(find.byType(CustomScrollView).first, const Offset(0, 400), 1000);
      await tester.pumpTimes();

      expect(find.text('Push, by the assistant'), findsOneWidget);
      expect(find.text('Push'), findsNothing);
    });

    testWidgets('coming back to the app shows them too', (tester) async {
      when(api.getTemplates()).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push')]);
      await openWorkoutTab(tester);
      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(.resumed));

      when(api.getTemplates()).thenAnswer(
        (_) async => [
          template(id: 't1', order: 0, name: 'Push'),
          template(id: 't2', order: 1, name: 'From the assistant'),
        ],
      );
      leaveAndComeBack(tester);
      await tester.pumpTimes();

      expect(find.text('From the assistant'), findsOneWidget);
    });

    testWidgets('without an account there is nothing to pull', (tester) async {
      await openWorkoutTab(tester, signedIn: false);

      expect(find.byType(RefreshIndicator), findsNothing);
    });

    testWidgets("a change the server never had is kept beside the assistant's replacement, named as the user's", (
      tester,
    ) async {
      // the device holds its own change to t1, owed since the server's Push
      when(db.getTemplates(userId)).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push, heavier')]);
      when(db.getPendingTemplates(userId)).thenAnswer((_) async => {'t1': template(id: 't1', order: 0, name: 'Push')});
      // and the assistant replaced it meanwhile
      when(api.getTemplates()).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push, by the assistant')]);
      await openWorkoutTab(tester);

      expect(find.text('Push, by the assistant'), findsOneWidget);
      expect(find.text('Your changes: Push, heavier'), findsOneWidget);
      final kept = verify(api.saveTemplate(captureAny)).captured.single as Template;
      expect(kept.name, 'Your changes: Push, heavier');
      expect(kept.single.exercise.name, bench.name);
    });
  });

  group('empty state', () {
    testWidgets('says so when there are no templates and no folders', (tester) async {
      await openWorkoutTab(tester);

      expect(find.text('No templates yet'), findsOneWidget);
      expect(find.text('Example templates'), findsOneWidget);
    });

    testWidgets('the "no folder" strip stays hidden without any folders', (tester) async {
      await openWorkoutTab(tester);

      expect(find.text('No folder'), findsNothing);
    });
  });

  group('rendering', () {
    testWidgets('lists an unfiled template with its exercise summary', (tester) async {
      when(db.getTemplates(userId)).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push Day')]);

      await openWorkoutTab(tester);

      expect(find.text('No templates yet'), findsNothing);
      expect(find.text('Push Day'), findsOneWidget);
      expect(find.text('Bench Press'), findsOneWidget);
      expect(find.text('1x'), findsOneWidget);
    });

    testWidgets('renders sample templates separately from the user\'s own', (tester) async {
      when(cdn.getSampleTemplates()).thenAnswer((_) async => [template(id: 's1', order: 0, name: 'Sample Day')]);

      await openWorkoutTab(tester);

      expect(find.text('Sample Day'), findsOneWidget);
    });

    testWidgets('groups a filed template under its folder, collapsed and expanded', (tester) async {
      when(
        api.getFolders(userId: anyNamed('userId')),
      ).thenAnswer((_) async => [TemplateFolder(id: 'f1', name: 'Push', order: 0)]);
      when(db.getTemplates(userId)).thenAnswer(
        (_) async => [
          template(
            id: 't1',
            order: 0,
            name: 'Bench Day',
            folder: TemplateFolder(id: 'f1', name: 'Push'),
          ),
        ],
      );

      await openWorkoutTab(tester);

      expect(find.byType(ExpansionTile), findsOneWidget);
      expect(find.textContaining('Push'), findsOneWidget);
      expect(find.text('Bench Day'), findsOneWidget);
      expect(find.byIcon(Icons.folder_open_outlined), findsOneWidget);

      final context = tester.element(find.byType(MaterialApp));
      expect(Preferences.of(context).isFolderCollapsed('f1'), isFalse);

      // tapping the header flips the folder's icon and persists the fold —
      // `ExpansionTile`'s own collapse animation (which is what actually hides
      // the card) is the framework's concern, not `_FolderSection`'s, so this
      // sticks to what the app's own code is responsible for.
      await tester.tap(find.textContaining('Push'));
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.folder_outlined), findsOneWidget);
      expect(Preferences.of(context).isFolderCollapsed('f1'), isTrue);
    });
  });

  group('example templates are a switch, on by default (#528)', () {
    Finder sample() => find.text('Sample Day', skipOffstage: false);
    Finder header() => find.text('Example templates', skipOffstage: false);

    void answered(String? answer) {
      SharedPreferences.setMockInitialValues({
        ...pastOnboarding(),
        'feature-sampleTemplates': ?answer,
      });
      when(cdn.getSampleTemplates()).thenAnswer((_) async => [template(id: 's1', order: 0, name: 'Sample Day')]);
    }

    testWidgets('never answered, the grid is there', (tester) async {
      answered(null);
      await openWorkoutTab(tester);

      expect(header(), findsOneWidget);
      expect(sample(), findsOneWidget);
    });

    testWidgets('off, the tab has no grid, and the user\'s own stay', (tester) async {
      answered('off');
      when(db.getTemplates(userId)).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push Day')]);
      await openWorkoutTab(tester);

      expect(find.text('Push Day'), findsOneWidget);
      expect(header(), findsNothing);
      expect(sample(), findsNothing);
      // kept, not dropped: the switch shows them again
      final context = tester.element(find.byType(MaterialApp));
      expect(Templates.of(context).samples.map((each) => each.id), ['s1']);

      Preferences.of(context).setFeature(.sampleTemplates, on: true);
      await tester.pumpTimes();
      expect(sample(), findsOneWidget);
    });
  });

  group('starting a workout from a template', () {
    testWidgets('starts one from a user template and opens the active-workout sheet', (tester) async {
      when(db.getTemplates(userId)).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push Day')]);

      await openWorkoutTab(tester);
      await tester.tap(find.text('Push Day'));
      await tester.pumpAndSettle();

      expect(find.text('Start a new workout from this template?'), findsOneWidget);

      await tester.tap(find.text('Start workout'));
      await tester.pumpTimes();

      final saved = verify(db.startWorkout(captureAny, userId)).captured.single as Workout;
      expect(saved.name, 'Push Day');
      expect(saved.single.exercise.name, 'Bench Press');
    });

    testWidgets('starts one from a sample template via the card menu, without offering to edit it', (tester) async {
      when(cdn.getSampleTemplates()).thenAnswer((_) async => [template(id: 's1', order: 0, name: 'Sample Day')]);

      await openWorkoutTab(tester);

      final card = find.ancestor(of: find.text('Sample Day'), matching: find.byType(Card)).first;
      await tester.tap(find.descendant(of: card, matching: find.byIcon(Icons.more_horiz)));
      await tester.pumpAndSettle();

      // the sample card's menu is restricted to `.startWorkout` — no edit,
      // move or delete for something that isn't the user's to change
      expect(find.text('Edit'), findsNothing);
      expect(find.text('Delete'), findsNothing);
      expect(find.text('Start workout'), findsOneWidget);

      await tester.tap(find.text('Start workout'));
      await tester.pumpTimes();

      verify(db.startWorkout(any, userId)).called(1);
    });

    testWidgets('over an active workout, asks first, and deletes that one before starting (#228)', (tester) async {
      // discarding clears the old workout's notifications: no plugin runs
      // under `flutter test` (see workout_detail_utils_test.dart)
      FlutterLocalNotificationsPlatform.instance = AndroidFlutterLocalNotificationsPlugin();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'),
        (call) async => null,
      );
      when(db.deleteWorkout(any)).thenAnswer((_) async {});
      when(api.deleteWorkout(any)).thenAnswer((_) async => true);
      when(db.getTemplates(userId)).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push Day')]);

      await openWorkoutTab(tester);
      final workouts = Workouts.of(tester.element(find.byType(MaterialApp)));
      await workouts.startWorkout(source: .blank, name: 'Leg Day');
      final legDay = workouts.activeWorkout!.id;
      await tester.pumpTimes();

      await tester.tap(find.text('Push Day'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Start workout'));
      await tester.pumpAndSettle();

      expect(find.text('Cancel current workout?'), findsOneWidget);
      await tester.tap(find.text('Yes, cancel that one and start a new workout'));
      await tester.pumpTimes();

      verifyInOrder([
        db.deleteWorkout(legDay),
        db.startWorkout(argThat(isA<Workout>().having((workout) => workout.name, 'name', 'Push Day')), userId),
      ]);
      expect(workouts.activeWorkout?.name, 'Push Day');
    });
  });

  group('editing a template', () {
    testWidgets('opens the editor pre-filled, and saving reaches the database', (tester) async {
      when(db.getTemplates(userId)).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push Day')]);

      await openWorkoutTab(tester);

      final card = find.ancestor(of: find.text('Push Day'), matching: find.byType(Card)).first;
      await tester.tap(find.descendant(of: card, matching: find.byIcon(Icons.more_horiz)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();

      expect(find.byType(TemplateEditor), findsOneWidget);
      expect(find.text('Edit template'), findsOneWidget);
      expect(find.byType(AppBarTextField), findsOneWidget);
      expect(find.text('Previous'), findsOneWidget, reason: "one's own template keeps the column (#591)");

      // an existing template already has a name and an exercise, so Save
      // starts enabled — no need to type anything before tapping it
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.byType(TemplateEditor), findsNothing);
      verify(db.updateTemplate(any)).called(1);
      verify(api.editTemplate(any)).called(1);
    });

    testWidgets('a name of only spaces is no name: Save stays off', (tester) async {
      when(db.getTemplates(userId)).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push Day')]);

      await openWorkoutTab(tester);
      final card = find.ancestor(of: find.text('Push Day'), matching: find.byType(Card)).first;
      await tester.tap(find.descendant(of: card, matching: find.byIcon(Icons.more_horiz)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.descendant(of: find.byType(AppBarTextField), matching: find.byType(TextField)),
        '   ',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.byType(TemplateEditor), findsOneWidget, reason: 'nothing saved, the editor stays');
      verifyNever(db.updateTemplate(any));
    });

    group('targets (#173)', () {
      Future<void> openEditor(WidgetTester tester) async {
        await openWorkoutTab(tester);
        final card = find.ancestor(of: find.text('Push Day'), matching: find.byType(Card)).first;
        await tester.tap(find.descendant(of: card, matching: find.byIcon(Icons.more_horiz)));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Edit'));
        await tester.pumpAndSettle();
      }

      Future<void> openTarget(WidgetTester tester) async {
        await tester.tapByKey(WorkoutDetailKeys.setTypeFor(bench.id, 1));
        await tester.pumpAndSettle();
        await tester.tapByKey(WorkoutDetailKeys.setTarget);
        await tester.pumpAndSettle();
      }

      Finder field(String hint) => find.byWidgetPredicate(
        (widget) => widget is TextField && widget.decoration?.hintText == hint,
      );

      testWidgets('a rep range set from the number popup is saved, and its empty cell shows it', (tester) async {
        when(db.getTemplates(userId)).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push Day')]);
        await openEditor(tester);

        await openTarget(tester);
        expect(find.text('Target for set 1'), findsOneWidget);
        // the reps row is the second pair: weight comes first, as on the row
        await tester.enterText(find.byKey(WorkoutDetailKeys.targetFrom(.reps)), '6');
        await tester.enterText(find.byKey(WorkoutDetailKeys.targetTo(.reps)), '10');
        await tester.tap(find.text('Save').last);
        await tester.pumpAndSettle();

        expect(find.text('Target for set 1'), findsNothing);
        expect(field('6–10'), findsOneWidget, reason: 'the reps cell shows the range faintly');

        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        final saved = verify(db.updateTemplate(captureAny)).captured.single as Template;
        expect(saved.first.first.target?[.reps], const TargetRange(min: 6, max: 10));
        expect(saved.first.first.target?[.weight], isNull);
      });

      testWidgets('a range takes the place of the reps a set held, and the row shows it', (tester) async {
        final fixed = template(id: 't1', order: 0, name: 'Push Day');
        fixed.first.first.setMeasurements(weight: 60, reps: 5);
        when(db.getTemplates(userId)).thenAnswer((_) async => [fixed]);
        await openEditor(tester);
        expect(find.text('5'), findsOneWidget);

        await openTarget(tester);
        await tester.enterText(find.byKey(WorkoutDetailKeys.targetFrom(.reps)), '6');
        await tester.enterText(find.byKey(WorkoutDetailKeys.targetTo(.reps)), '10');
        await tester.tap(find.text('Save').last);
        await tester.pumpAndSettle();

        expect(find.text('5'), findsNothing);
        expect(field('6–10'), findsOneWidget);
        // 60 kg, in this test's pounds
        expect(find.text('132.3'), findsOneWidget, reason: 'the load is not what the target names');
      });

      testWidgets('"to" left empty is as many as you can, and a "to" under its "from" is refused', (tester) async {
        when(db.getTemplates(userId)).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push Day')]);
        await openEditor(tester);

        await openTarget(tester);
        await tester.enterText(find.byKey(WorkoutDetailKeys.targetFrom(.reps)), '10');
        await tester.enterText(find.byKey(WorkoutDetailKeys.targetTo(.reps)), '6');
        await tester.tap(find.text('Save').last);
        await tester.pumpAndSettle();
        expect(find.text('Target for set 1'), findsOneWidget, reason: 'nothing can hold ten to six');

        await tester.enterText(find.byKey(WorkoutDetailKeys.targetTo(.reps)), '');
        await tester.tap(find.text('Save').last);
        await tester.pumpAndSettle();
        expect(field('10+'), findsOneWidget);
      });

      testWidgets('a row left as it was keeps its stored target, with no drift through pounds', (tester) async {
        final ranged = template(id: 't1', order: 0, name: 'Push Day');
        ranged.first.first.target = SetTarget({
          .weight: const TargetRange(min: 60),
          .reps: const TargetRange(min: 6, max: 10),
        });
        when(db.getTemplates(userId)).thenAnswer((_) async => [ranged]);
        await openEditor(tester);

        await openTarget(tester);
        await tester.tap(find.text('Save').last);
        await tester.pumpAndSettle();
        expect(ranged.first.first.target?[.weight], const TargetRange(min: 60), reason: 'not 132.3 lb back as 60.01');

        await openTarget(tester);
        await tester.enterText(find.byKey(WorkoutDetailKeys.targetFrom(.reps)), '8');
        await tester.tap(find.text('Save').last);
        await tester.pumpAndSettle();
        expect(ranged.first.first.target?[.weight], const TargetRange(min: 60));
        expect(ranged.first.first.target?[.reps], const TargetRange(min: 8, max: 10));
      });

      testWidgets('with ratings on, a set asks for reps in reserve, and its number says so (#765)', (tester) async {
        final ranged = template(id: 't1', order: 0, name: 'Push Day');
        ranged.first.first.target = SetTarget({.reps: const TargetRange(min: 8, max: 12)});
        when(db.getTemplates(userId)).thenAnswer((_) async => [ranged]);
        await openEditor(tester);

        await openTarget(tester);
        expect(find.text('Reps in reserve'), findsNothing, reason: 'ratings are off');
        await tester.tap(find.text('Save').last);
        await tester.pumpAndSettle();

        Preferences.of(tester.element(find.byType(MaterialApp))).setFeature(.rpe, on: true);
        await tester.pumpAndSettle();
        await openTarget(tester);
        expect(find.text('Reps in reserve'), findsOneWidget);
        await tester.tap(find.descendant(of: find.byKey(WorkoutDetailKeys.targetReserve), matching: find.text('2')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save').last);
        await tester.pumpAndSettle();

        expect(ranged.first.first.target?.rir, 2);
        expect(ranged.first.first.target?[.reps], const TargetRange(min: 8, max: 12));
        expect(find.byKey(WorkoutDetailKeys.setReserveMark(ranged.first.first.id)), findsOneWidget);
        expect(find.text('R2'), findsOneWidget);
      });

      testWidgets('No target takes it away', (tester) async {
        final ranged = template(id: 't1', order: 0, name: 'Push Day');
        ranged.first.first.target = SetTarget({.reps: const TargetRange(min: 8)});
        when(db.getTemplates(userId)).thenAnswer((_) async => [ranged]);
        await openEditor(tester);
        expect(field('8+'), findsOneWidget);

        await openTarget(tester);
        await tester.tap(find.text('No target'));
        await tester.pumpAndSettle();

        expect(field('8+'), findsNothing);
        expect(ranged.first.first.target, isNull);
      });
    });

    testWidgets('renaming through the field reaches the saved template', (tester) async {
      when(db.getTemplates(userId)).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push Day')]);

      await openWorkoutTab(tester);
      final card = find.ancestor(of: find.text('Push Day'), matching: find.byType(Card)).first;
      await tester.tap(find.descendant(of: card, matching: find.byIcon(Icons.more_horiz)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();

      await tester.enterTextAndWait(find.byType(AppBarTextField), 'Push Day 2');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final saved = verify(db.updateTemplate(captureAny)).captured.single as Template;
      expect(saved.name, 'Push Day 2');
    });

    testWidgets('backing out with unsaved changes offers to discard or stay', (tester) async {
      when(db.getTemplates(userId)).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push Day')]);

      await openWorkoutTab(tester);
      final card = find.ancestor(of: find.text('Push Day'), matching: find.byType(Card)).first;
      await tester.tap(find.descendant(of: card, matching: find.byIcon(Icons.more_horiz)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();

      await tester.enterTextAndWait(find.byType(AppBarTextField), 'Push Day 2');
      final editorContext = tester.element(find.byType(TemplateEditor));
      Navigator.maybePop(editorContext);
      await tester.pumpAndSettle();

      expect(find.text('Quit editing?'), findsOneWidget);

      // stay: the editor is still up, nothing discarded
      await tester.tap(find.text('Stay here'));
      await tester.pumpAndSettle();
      expect(find.byType(TemplateEditor), findsOneWidget);

      Navigator.maybePop(tester.element(find.byType(TemplateEditor)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Leave this page'));
      await tester.pumpAndSettle();

      expect(find.byType(TemplateEditor), findsNothing);
      // an already-saved template being edited is discarded, not deleted —
      // only a never-saved draft costs a delete call
      verifyNever(db.deleteTemplate(any));
    });

    testWidgets('backing out of a template only looked at asks nothing, and drops the draft (#812)', (tester) async {
      when(db.getTemplates(userId)).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push Day')]);

      await openWorkoutTab(tester);
      final card = find.ancestor(of: find.text('Push Day'), matching: find.byType(Card)).first;
      await tester.tap(find.descendant(of: card, matching: find.byIcon(Icons.more_horiz)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();

      final drafts = tester.widget<TemplateEditor>(find.byType(TemplateEditor)).drafts;
      Navigator.maybePop(tester.element(find.byType(TemplateEditor)));
      await tester.pumpAndSettle();

      expect(find.text('Quit editing?'), findsNothing);
      expect(find.byType(TemplateEditor), findsNothing);
      expect(drafts.editable, isNull);
      verifyNever(db.deleteTemplate(any));
    });

    testWidgets('a brand-new template can be popped freely with nothing added', (tester) async {
      await openWorkoutTab(tester);

      await tester.tap(find.widgetWithText(PrimaryButton, 'Template'));
      await tester.pumpAndSettle();

      expect(find.byType(TemplateEditor), findsOneWidget);
      expect(find.text('New template'), findsOneWidget);

      Navigator.maybePop(tester.element(find.byType(TemplateEditor)));
      await tester.pumpAndSettle();

      // nothing was ever added, so there is nothing to discard a dialog over
      expect(find.text('Quit editing?'), findsNothing);
      expect(find.byType(TemplateEditor), findsNothing);
    });
  });

  group('deleting a template', () {
    testWidgets('confirming removes the card and reaches the database', (tester) async {
      when(db.getTemplates(userId)).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push Day')]);

      await openWorkoutTab(tester);
      final card = find.ancestor(of: find.text('Push Day'), matching: find.byType(Card)).first;
      await tester.tap(find.descendant(of: card, matching: find.byIcon(Icons.more_horiz)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      expect(find.text('Delete this template?'), findsOneWidget);

      await tester.tap(find.text('Yes, delete this'));
      await tester.pumpAndSettle();

      expect(find.text('Push Day'), findsNothing);
      expect(find.text('Deleted'), findsOneWidget);
      verify(db.deleteTemplate('t1')).called(1);
    });

    testWidgets('cancelling leaves the template in place', (tester) async {
      when(db.getTemplates(userId)).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push Day')]);

      await openWorkoutTab(tester);
      final card = find.ancestor(of: find.text('Push Day'), matching: find.byType(Card)).first;
      await tester.tap(find.descendant(of: card, matching: find.byIcon(Icons.more_horiz)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.text('Push Day'), findsOneWidget);
      verifyNever(db.deleteTemplate(any));
    });
  });

  group('folders', () {
    testWidgets('creating one from the header reaches the server', (tester) async {
      await openWorkoutTab(tester);

      await tester.tap(find.byTooltip('New folder'));
      await tester.pumpAndSettle();
      await tester.enterTextAndWait(find.byType(TextField), 'Legs');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final folder =
          verify(
                api.createFolder(userId: anyNamed('userId'), folder: captureAnyNamed('folder')),
              ).captured.single
              as TemplateFolder;
      expect(folder.name, 'Legs');
    });

    testWidgets('is not offered without an account', (tester) async {
      await openWorkoutTab(tester, signedIn: false);

      expect(find.byTooltip('New folder'), findsNothing);
    });

    testWidgets('moving a template files it, and the move dialog reflects it back', (tester) async {
      when(
        api.getFolders(userId: anyNamed('userId')),
      ).thenAnswer((_) async => [TemplateFolder(id: 'f1', name: 'Push', order: 0)]);
      when(db.getTemplates(userId)).thenAnswer((_) async => [template(id: 't1', order: 0, name: 'Push Day')]);

      await openWorkoutTab(tester);
      final card = find.ancestor(of: find.text('Push Day'), matching: find.byType(Card)).first;
      await tester.tap(find.descendant(of: card, matching: find.byIcon(Icons.more_horiz)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Move to folder'));
      await tester.pumpAndSettle();

      // unfiled, so only the existing folder and "new folder" are on offer —
      // no "no folder" option to unfile something that already has none. The
      // background still says "No folder" over the (now-empty) unfiled grid,
      // so the check is scoped to the dialog itself.
      final dialog = find.byType(AlertDialog);
      expect(find.descendant(of: dialog, matching: find.text('No folder')), findsNothing);
      expect(find.descendant(of: dialog, matching: find.text('Push')), findsOneWidget);

      await tester.tap(find.descendant(of: dialog, matching: find.text('Push')));
      await tester.pumpAndSettle();

      verify(api.moveTemplate(any, folderId: 'f1')).called(1);
      expect(find.byType(ExpansionTile), findsOneWidget);
    });

    testWidgets('renaming a folder reaches the server', (tester) async {
      when(
        api.getFolders(userId: anyNamed('userId')),
      ).thenAnswer((_) async => [TemplateFolder(id: 'f1', name: 'Push', order: 0)]);

      await openWorkoutTab(tester);
      await tester.tap(find.byType(PopupMenuButton<VoidCallback>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename folder'));
      await tester.pumpAndSettle();

      // pre-filled with the current name
      expect(find.text('Push'), findsWidgets);

      await tester.enterTextAndWait(find.byType(TextField), 'Push v2');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final folder =
          verify(
                api.updateFolder(
                  userId: anyNamed('userId'),
                  folderId: anyNamed('folderId'),
                  folder: captureAnyNamed('folder'),
                ),
              ).captured.single
              as TemplateFolder;
      expect(folder.name, 'Push v2');
    });

    testWidgets('deleting a folder keeps its templates, unfiled', (tester) async {
      when(
        api.getFolders(userId: anyNamed('userId')),
      ).thenAnswer((_) async => [TemplateFolder(id: 'f1', name: 'Push', order: 0)]);
      when(db.getTemplates(userId)).thenAnswer(
        (_) async => [
          template(
            id: 't1',
            order: 0,
            name: 'Bench Day',
            folder: TemplateFolder(id: 'f1', name: 'Push'),
          ),
        ],
      );

      await openWorkoutTab(tester);
      await tester.tap(find.byType(PopupMenuButton<VoidCallback>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete folder'));
      await tester.pumpAndSettle();

      expect(find.text('The templates inside will be kept'), findsOneWidget);

      await tester.tap(find.text('Yes, delete this'));
      await tester.pumpAndSettle();

      verify(api.deleteFolder(userId: anyNamed('userId'), folderId: 'f1')).called(1);
      expect(find.byType(ExpansionTile), findsNothing);
      // the template itself is still on screen, now unfiled
      expect(find.text('Bench Day'), findsOneWidget);
    });
  });
}

import 'dart:convert';

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/core/theme/theme.dart';
import 'package:heart/core/utils/visual.dart';
import 'package:heart/presentation/routes/profile/profile.dart';
import 'package:heart/presentation/routes/settings/settings.dart';
import 'package:heart/presentation/routes/workout/workout.dart' show GalleryPage;
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/finders.dart';
import 'support/harness.dart';

class _Timers implements TimersService {
  @override
  Future<void> setRestTimer({required String exerciseName, required String userId, required int? seconds}) async {}

  @override
  Future<Map<String, int>> getTimers(String userId) async => {};
}

// a 1x1 transparent PNG, as gallery_test has it
const _pixel = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

/// Snacks (#953): an Undo stays long enough to reach, and on a tablet a snack
/// is a dialog's width, not the window's over the rail and every pane.
void main() {
  const phone = Size(390, 844);
  const tablet = Size(1194, 834);

  // the logo stripe over the rest timers fits a phone in the app's faces
  setUpAll(loadAppFonts);

  void sized(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  /// How wide the snack up is drawn.
  double drawn(WidgetTester tester) {
    return tester.getSize(find.descendant(of: find.byType(SnackBar), matching: find.byType(Material)).first).width;
  }

  group('any snack', () {
    Future<void> say(WidgetTester tester, Size size) async {
      sized(tester, size);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme(.ink, .light),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(onPressed: () => snack(context, 'Saved'), child: const Text('Say')),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Say'));
      await tester.pumpAndSettle();
    }

    testWidgets('on a tablet, a dialog wide', (tester) async {
      await say(tester, tablet);
      expect(drawn(tester), dialogWidth);
    });

    testWidgets('on a phone, the window less its margins, as before', (tester) async {
      await say(tester, phone);
      expect(tester.widget<SnackBar>(find.byType(SnackBar)).margin, isNull, reason: "the theme's");
      expect(drawn(tester), phone.width - 30);
    });
  });

  testWidgets('under the gallery, whose theme is its own, a snack floats a dialog wide on a tablet', (tester) async {
    sized(tester, tablet);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme(.ink, .light),
        localizationsDelegates: localizationsDelegates,
        supportedLocales: L.supportedLocales,
        home: GalleryPage(
          media: [WorkoutImage.local('https://cdn.test/workouts/w1/1.png', 'w1', base64Decode(_pixel))],
        ),
      ),
    );
    await tester.pump();
    ScaffoldMessenger.of(tester.element(find.byType(GalleryPage))).snack('Saved');
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final bar = tester.getRect(find.descendant(of: find.byType(SnackBar), matching: find.byType(Material)).first);
    expect(bar.width, dialogWidth);
    expect(bar.center.dx, tablet.width / 2);
  });

  testWidgets('beside the rail, a snack keeps off it, centred on what is beside it', (tester) async {
    const small = Size(600, 900);
    sized(tester, small);
    final db = MockLocalDatabase();
    final api = MockApi();
    stubStartup(db, api);
    await const TestAppHarness().pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: MockCdn(),
      firebaseAuth: MockFirebaseAuth(
        mockUser: MockUser(uid: 'muffin', email: 'muffin@test'),
        signedIn: true,
      ),
      settle: false,
    );
    await tester.pumpTimes();
    ScaffoldMessenger.of(tester.element(find.byType(ProfilePage))).snack('Saved');
    await tester.pumpAndSettle();

    final rail = tester.getRect(find.byKey(AppKeys.navigationRail));
    final bar = tester.getRect(find.descendant(of: find.byType(SnackBar), matching: find.byType(Material)).first);
    expect(bar.left, greaterThan(rail.right), reason: 'clear of the rail');
    expect(bar.center.dx, closeTo((rail.right + small.width) / 2, 1), reason: 'centred on the content');
  });

  group("a rest timer's Undo", () {
    final squat = Exercise(name: 'Squat', category: .barbell, target: .legs);
    // a second, so the page keeps its list once Squat's is cleared
    final bench = Exercise(name: 'Bench press', category: .barbell, target: .chest);

    late Exercises exercises;
    late Timers timers;
    late Preferences preferences;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      preferences = Preferences();
      await preferences.init();
      final local = MockExerciseService();
      when(local.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [squat, bench]));
      when(local.getExerciseUnits(any)).thenAnswer((_) async => <String, MeasurementUnit>{});
      exercises = Exercises(
        remoteService: MockRemoteExerciseService(),
        service: local,
        libraryService: MockExerciseLibraryService(),
        catalogService: MockLocalCatalogService(),
        preferenceService: MockRemoteExercisePreferenceService(),
      );
      await exercises.init();
      timers = Timers(service: _Timers())..userId = 'u1';
      await timers.setRestTimer(squat.id, 120);
      await timers.setRestTimer(bench.id, 90);
    });

    Future<void> clear(WidgetTester tester, Size size) async {
      sized(tester, size);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<Timers>.value(value: timers),
            ChangeNotifierProvider<Exercises>.value(value: exercises),
            ChangeNotifierProvider<Preferences>.value(value: preferences),
          ],
          child: MaterialApp(
            // the app's, whose snacks float
            theme: theme(.ink, .light),
            localizationsDelegates: localizationsDelegates,
            supportedLocales: L.supportedLocales,
            home: const RestTimersPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.tooltip('Clear rest timer for Squat'));
      // in: its time counts from here
      await tester.pumpAndSettle();
    }

    for (final (size, width) in [(phone, phone.width - 30), (tablet, dialogWidth)]) {
      testWidgets('is there for the Undo duration and then goes, at $size', (tester) async {
        await clear(tester, size);
        await tester.pump(actionSnackDuration - const Duration(seconds: 1));
        // a snack whose time is up by now has gone out
        await tester.pumpAndSettle();
        expect(find.text('Undo'), findsOneWidget, reason: 'still up a second before its time');
        expect(drawn(tester), width);

        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        expect(find.text('Undo'), findsNothing);
      });
    }
  });
}

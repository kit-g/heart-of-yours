// History's header with every feature that adds an action to it on (#826):
// the actions stop short of the centred title, and the ones that do not fit
// go under one menu, said with the same words.

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/widgets/header_actions.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_models/heart_models.dart' as models show Page;
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

void main() {
  // the app's own fonts: the test font is wider than what the header is
  // measured for
  setUpAll(loadAppFonts);

  group('HeaderActions', () {
    HeaderAction action(String label, int rank, {void Function(BuildContext)? onPressed, bool marked = false}) {
      return HeaderAction(
        key: ValueKey(label),
        icon: const Icon(Icons.star_border),
        label: label,
        onPressed: onPressed ?? (_) {},
        rank: rank,
        marked: marked,
      );
    }

    Future<void> pump(WidgetTester tester, List<HeaderAction> actions, double width) {
      return tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L.localizationsDelegates,
          supportedLocales: L.supportedLocales,
          home: Scaffold(
            body: Align(
              alignment: .topRight,
              child: HeaderActions(actions: actions, width: width),
            ),
          ),
        ),
      );
    }

    testWidgets('all of them as buttons when they fit, and no menu', (tester) async {
      await pump(tester, [action('a', 2), action('b', 0), action('c', 1)], 144);

      expect(find.byType(IconButton), findsNWidgets(3));
      expect(find.byKey(AppKeys.headerMore), findsNothing);
    });

    testWidgets('one short: the lowest ranks keep their place, in the order given, and the rest go under the menu', (
      tester,
    ) async {
      String? pressed;
      await pump(
        tester,
        [
          action('a', 3, onPressed: (_) => pressed = 'a'),
          action('b', 1),
          action('c', 2, onPressed: (_) => pressed = 'c'),
          action('d', 0),
        ],
        // three slots: two actions and the menu
        150,
      );

      expect(find.byTooltip('b'), findsOneWidget);
      expect(find.byTooltip('d'), findsOneWidget);
      expect(find.byTooltip('a'), findsNothing);
      expect(find.byTooltip('c'), findsNothing);
      expect(tester.getCenter(find.byTooltip('b')).dx, lessThan(tester.getCenter(find.byTooltip('d')).dx));
      expect(tester.getSize(find.byType(HeaderActions)).width, lessThanOrEqualTo(150));

      await tester.tapByKey(AppKeys.headerMore);
      await tester.pumpAndSettle();
      // the same words the button's tooltip would have said, in the order given
      expect(find.text('a'), findsOneWidget);
      expect(find.text('c'), findsOneWidget);
      expect(tester.getCenter(find.text('a')).dy, lessThan(tester.getCenter(find.text('c')).dy));

      await tester.tap(find.text('c'));
      await tester.pumpAndSettle();
      expect(pressed, 'c');
      expect(find.text('a'), findsNothing, reason: 'the menu closed');
    });

    testWidgets('no room at all still leaves the menu, with everything in it', (tester) async {
      await pump(tester, [action('a', 0), action('b', 1)], 10);

      expect(find.byType(IconButton), findsOneWidget);
      expect(find.byKey(AppKeys.headerMore), findsOneWidget);
    });

    testWidgets('the menu carries the mark of an action inside it', (tester) async {
      await pump(tester, [action('a', 0), action('b', 1, marked: true)], 60);
      expect(find.descendant(of: find.byKey(AppKeys.headerMore), matching: find.byType(Badge)), findsOneWidget);

      await pump(tester, [action('a', 0), action('b', 1)], 60);
      expect(find.descendant(of: find.byKey(AppKeys.headerMore), matching: find.byType(Badge)), findsNothing);
    });
  });

  group('History with every action on', () {
    final pending = Anomaly.fromJson({
      'id': 'a1',
      'workoutId': 'w1',
      'workoutStart': '2026-10-01T08:00:00.000Z',
      'setId': 's1',
      'exerciseName': 'Bench Press',
      'reason': AnomalyReason.outlierWeight,
      'observed': {'weight': 630, 'reps': 5},
      'typical': 100,
      'status': 'pending',
      'detectedAt': '2026-10-02T03:37:00.000Z',
    });

    Workout finished() {
      final start = DateTime.now().subtract(const Duration(days: 2));
      final workout = Workout(name: 'Session')..start = start;
      workout.add(Exercise(name: 'Bench Press', category: .barbell, target: .chest));
      return workout..finish(start.add(const Duration(hours: 1)));
    }

    Future<void> pump(
      WidgetTester tester, {
      required Size size,
      Locale locale = const Locale('en'),
      double textScale = 1,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.localesTestValue = [locale];
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearAllTestValues);

      final db = MockLocalDatabase();
      final api = MockApi();
      stubStartup(db, api);
      SharedPreferences.setMockInitialValues({
        ...pastOnboarding(),
        'feature-copyForAi': 'on',
        'feature-entryReview': 'on',
        'feature-pastWorkouts': 'on',
      });
      when(db.getWorkoutHistory(any)).thenAnswer((_) async => [finished()]);
      when(db.getAnomalies(any)).thenAnswer((_) async => [pending]);
      when(db.unsyncedAnomalies(any)).thenAnswer((_) async => []);
      when(db.storeAnomalies(any, any)).thenAnswer((_) async {});
      when(
        api.getAnomalies(userId: anyNamed('userId'), cursor: anyNamed('cursor'), limit: anyNamed('limit')),
      ).thenAnswer((_) async => models.Page(items: [pending], hasMore: false));

      await const TestAppHarness().pumpHeartApp(
        tester,
        db: db,
        api: api,
        cdn: MockCdn(),
        firebaseAuth: MockFirebaseAuth(
          mockUser: MockUser(uid: 'u1', email: 'u1@test'),
          signedIn: true,
        ),
        settle: false,
      );
      await tester.pumpTimes();
      // `_initApp` never gets this far in a widget test
      await Anomalies.of(tester.element(find.byType(MaterialApp))).init();
      await tester.tapByKey(AppKeys.historyStack);
      await tester.pumpTimes();
    }

    Finder inHeader(Finder finder) => find.descendant(of: find.byType(SliverAppBar), matching: finder);

    /// The title's box, as drawn (the open header scales it), clear of the
    /// glyph of every button in the header.
    void expectTitleClear(WidgetTester tester, String where) {
      final l = L.of(tester.element(find.byType(SliverAppBar)));
      final title = tester.getRect(inHeader(find.text(l.history)));
      final buttons = inHeader(find.byType(IconButton));
      expect(buttons, findsWidgets);
      for (final button in buttons.evaluate()) {
        // the glyph inside the button's padding
        final glyph = Rect.fromCenter(center: tester.getCenter(find.byWidget(button.widget)), width: 24, height: 24);
        expect(title.overlaps(glyph), isFalse, reason: '$title meets a button at $glyph, $where');
      }
      expect(tester.takeException(), isNull, reason: where);
    }

    testWidgets('on an iPhone 14 two of the four keep their place and two go under the menu, in their own words', (
      tester,
    ) async {
      await pump(tester, size: const Size(390, 844));
      final l = L.of(tester.element(find.byType(SliverAppBar)));

      expectTitleClear(tester, 'at 390pt');
      // the view's switch first, then the flag while something waits
      expect(inHeader(find.byKey(AppKeys.historyViewSwitch)), findsOneWidget);
      expect(inHeader(find.byKey(AppKeys.entryReviewButton)), findsOneWidget);
      expect(inHeader(find.byKey(AppKeys.logPastWorkout)), findsNothing);
      expect(inHeader(find.byKey(AppKeys.copyForAiHistory)), findsNothing);

      await tester.tap(inHeader(find.byKey(AppKeys.headerMore)));
      await tester.pumpTimes();
      expect(find.text(l.copyForAi), findsOneWidget);
      expect(find.text(l.logPastWorkout), findsOneWidget);
    });

    testWidgets('the view switch picked from the menu opens the views under the menu button', (tester) async {
      await pump(tester, size: const Size(320, 700), textScale: 2);

      expect(inHeader(find.byKey(AppKeys.historyViewSwitch)), findsNothing, reason: 'room for the menu alone');
      await tester.tap(inHeader(find.byKey(AppKeys.headerMore)));
      await tester.pumpTimes();
      await tester.tap(find.byKey(AppKeys.historyViewSwitch));
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.historyViewChoice(HistoryView.calendar.value)), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    for (final locale in L.supportedLocales) {
      for (final (size, scale) in const [
        (Size(320, 700), 1.0),
        (Size(320, 700), 2.0),
        (Size(390, 844), 1.0),
        (Size(390, 844), 3.1),
        // a tablet, either way up: the list pane beside a detail, and alone
        (Size(1194, 834), 1.0),
        (Size(834, 1194), 1.3),
      ]) {
        testWidgets('the title is clear of the actions under $locale at ${size.width.round()}pt, ${scale}x text', (
          tester,
        ) async {
          await pump(tester, size: size, locale: locale, textScale: scale);

          expectTitleClear(tester, 'under $locale at ${size.width.round()}pt, ${scale}x');
          // every action is still there, as a button or in the menu
          final shown = inHeader(find.byType(IconButton)).evaluate().length;
          expect(shown, greaterThanOrEqualTo(2), reason: 'the filter and at least the menu');
        });
      }
    }
  });
}

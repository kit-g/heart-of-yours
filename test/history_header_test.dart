// History's header with every feature that adds an action to it on (#826):
// the actions stop short of the centred title, and the ones that do not fit
// go under one menu, said with the same words.

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/routes/history/history.dart' show WorkoutItem;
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
      // the menu ahead of them: the button at the far end is the last one given
      expect(
        tester.getCenter(find.byKey(AppKeys.headerMore)).dx,
        lessThan(tester.getCenter(find.byTooltip('b')).dx),
      );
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

    testWidgets('a line picked after the menu button left the header still acts', (tester) async {
      String? pressed;
      final actions = [action('a', 0), action('b', 1, onPressed: (_) => pressed = 'b')];
      await pump(tester, actions, 60);
      await tester.tapByKey(AppKeys.headerMore);
      await tester.pumpAndSettle();

      // a turned tablet: room for both, so the menu's button goes while its menu is up
      await pump(tester, actions, 200);
      expect(find.byKey(AppKeys.headerMore), findsNothing);
      await tester.tap(find.text('b').last);
      await tester.pumpAndSettle();

      expect(pressed, 'b');
      expect(tester.takeException(), isNull);
    });

    testWidgets('the menu carries the mark of an action inside it, and says what the mark stands for', (tester) async {
      await pump(tester, [action('a', 0), action('b waiting', 1, marked: true)], 60);
      expect(find.descendant(of: find.byKey(AppKeys.headerMore), matching: find.byType(Badge)), findsOneWidget);
      final l = L.of(tester.element(find.byType(HeaderActions)));
      expect(find.byTooltip('${l.moreOptions}, b waiting'), findsOneWidget);

      await pump(tester, [action('a', 0), action('b', 1)], 60);
      expect(find.descendant(of: find.byKey(AppKeys.headerMore), matching: find.byType(Badge)), findsNothing);
      expect(find.byTooltip(l.moreOptions), findsOneWidget);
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
      bool open = false,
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
      if (!open) return;
      // a workout picked: on a tablet the list is the narrow pane beside it
      double pane() {
        final header = find.byType(SliverAppBar).first;
        return tester.getSize(find.ancestor(of: header, matching: find.byType(CustomScrollView)).first).width;
      }

      final whole = pane();
      await tester.tap(find.byType(WorkoutItem).first);
      await tester.pumpTimes();
      expect(pane(), lessThan(whole), reason: 'the list gave way');
    }

    const actionKeys = [
      AppKeys.historyViewSwitch,
      AppKeys.entryReviewButton,
      AppKeys.logPastWorkout,
      AppKeys.copyForAiHistory,
    ];

    Finder inHeader(Finder finder) => find.descendant(of: find.byType(SliverAppBar).first, matching: finder);

    /// The title's box, as drawn (the open header scales it), clear of the
    /// glyph of every button in the header.
    void expectTitleClear(WidgetTester tester, String where) {
      final l = L.of(tester.element(find.byType(SliverAppBar).first));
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
      // the views' switch at the far end, where it is with no menu at all
      final right = tester.getRect(inHeader(find.byKey(AppKeys.historyViewSwitch))).right;
      for (final button in inHeader(find.byType(IconButton)).evaluate()) {
        expect(tester.getRect(find.byWidget(button.widget)).right, lessThanOrEqualTo(right));
      }
      // what waits under the menu is said on its button
      expect(
        inHeader(find.byTooltip(l.moreOptions)),
        findsOneWidget,
        reason: 'the flag kept its place: nothing marked is inside',
      );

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
      final more = tester.getRect(inHeader(find.byKey(AppKeys.headerMore)));
      await tester.tap(find.byKey(AppKeys.historyViewSwitch));
      await tester.pumpTimes();

      final choice = find.byKey(AppKeys.historyViewChoice(HistoryView.calendar.value));
      expect(choice, findsOneWidget);
      // hung off the menu's button: under it, and ending where it ends
      final menu = tester.getRect(find.ancestor(of: choice, matching: find.byType(Material)).first);
      expect(menu.top, greaterThanOrEqualTo(more.bottom - 1));
      expect(menu.right, closeTo(more.right, 9), reason: 'the popup keeps 8pt of margin');
      expect(tester.takeException(), isNull);
    });

    for (final locale in L.supportedLocales) {
      for (final (size, scale, open) in const [
        (Size(320, 700), 1.0, false),
        (Size(320, 700), 2.0, false),
        (Size(390, 844), 1.0, false),
        (Size(390, 844), 3.1, false),
        // a tablet, either way up: the list alone, and the narrow pane it is
        // beside a workout
        (Size(1194, 834), 1.0, false),
        (Size(1194, 834), 1.0, true),
        (Size(834, 1194), 1.3, true),
        // the narrowest pane there is: a 600pt tablet with a workout open
        (Size(600, 960), 1.0, true),
      ]) {
        final where = 'under $locale at ${size.width.round()}pt, ${scale}x text${open ? ', a workout open' : ''}';
        testWidgets('the title is clear of the actions, and none is lost, $where', (tester) async {
          await pump(tester, size: size, locale: locale, textScale: scale, open: open);

          expectTitleClear(tester, where);
          // every action is still there: a button, or a line of the menu
          final buttons = {
            for (final key in actionKeys)
              if (inHeader(find.byKey(key)).evaluate().isNotEmpty) key,
          };
          if (buttons.length < actionKeys.length) {
            await tester.tap(inHeader(find.byKey(AppKeys.headerMore)));
            await tester.pumpTimes();
          }
          for (final key in actionKeys) {
            expect(find.byKey(key), findsOneWidget, reason: '$key $where');
          }
        });
      }
    }

    testWidgets("at ordinary text the title keeps its size in a tablet's narrowest pane", (tester) async {
      for (final locale in L.supportedLocales) {
        await pump(tester, size: const Size(600, 960), locale: locale, open: true);
        final l = L.of(tester.element(find.byType(SliverAppBar).first));
        final title = inHeader(find.text(l.history));
        final fitted = tester.widget<FittedBox>(find.ancestor(of: title, matching: find.byType(FittedBox)).first);
        // the text's own box against the one it was fitted into: equal when nothing shrank it
        final laidOut = tester.renderObject<RenderBox>(title).size.width;
        final given = tester.renderObject<RenderBox>(find.byWidget(fitted)).size.width;
        // all the room the two glyphs leave, 40pt at each end, before the open
        // header draws it half as large again: "History" is whole in it, and a
        // longer word ("Historique") gives up only what cannot fit
        final pane = tester
            .getSize(find.ancestor(of: find.byType(SliverAppBar).first, matching: find.byType(CustomScrollView)).first)
            .width;
        final room = (pane - 80) / 1.5;
        expect(given, closeTo(laidOut < room ? laidOut : room, .5), reason: '$locale: "${l.history}" in $pane');
        if (locale.languageCode == 'en') expect(given, closeTo(laidOut, .5), reason: 'scaled down');
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });
  });
}

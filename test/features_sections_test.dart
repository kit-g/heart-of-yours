// Settings › Features in sections, and People beside it (#819): one column
// with jump chips where the page is narrow, the sections beside the picked
// one's switches where it is wide; and the coaches' own page, there whatever
// Your coach's switch says and absent for an account never asked.
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/navigation/router/router.dart';
import 'package:heart/presentation/routes/settings/settings.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

void main() {
  late MockLocalDatabase db;
  late MockApi api;
  late MockCdn cdn;
  late HeartRouter router;

  const muscleMap = ValueKey('feature-muscleMap');
  const keepAwake = ValueKey('feature-keepAwake');

  setUp(() {
    db = MockLocalDatabase();
    api = MockApi();
    cdn = MockCdn();
    router = HeartRouter();
    stubStartup(db, api);
    when(api.getConnections()).thenAnswer((_) async => []);
  });

  Future<void> pumpApp(WidgetTester tester, {required Size size, Map<String, Object> prefs = const {}}) async {
    rootBundle.clear();
    SharedPreferences.setMockInitialValues({...pastOnboarding(), ...prefs});
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await const TestAppHarness().pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: cdn,
      router: router,
      firebaseAuth: MockFirebaseAuth(
        mockUser: MockUser(uid: 'u1', email: 'u1@test'),
        signedIn: true,
      ),
      settle: false,
    );
    await tester.pumpTimes();
  }

  Future<void> open(WidgetTester tester, String path) async {
    router.config.go(path);
    await tester.pumpTimes(25);
  }

  Rect list(WidgetTester tester) {
    return tester.getRect(find.ancestor(of: find.byKey(AppKeys.featuresList), matching: find.byType(Scrollable)).first);
  }

  group('a narrow page', () {
    // an iPad's pane beside the rail in portrait: too narrow for two panes
    const size = Size(820, 700);

    testWidgets('every section in one capped column, and a chip jumps to its heading', (tester) async {
      await pumpApp(tester, size: size);
      await open(tester, '/profile/settings/features');

      expect(find.text('During a workout'), findsOneWidget);
      expect(find.text('On your profile', skipOffstage: false), findsOneWidget);
      expect(find.text('Tabs and shortcuts', skipOffstage: false), findsOneWidget);
      expect(find.byKey(muscleMap, skipOffstage: false), findsOneWidget, reason: 'built up front, for a link to find');
      expect(tester.getSize(find.byKey(AppKeys.featuresList)).width, lessThanOrEqualTo(480));

      final heading = find.text('On your profile', skipOffstage: false);
      expect(tester.getRect(heading).top, greaterThan(list(tester).bottom), reason: 'below the fold to start with');
      await tester.tapByKey(AppKeys.featuresJump('profile'));
      await tester.pumpTimes(25);
      expect(tester.getRect(heading).top, closeTo(list(tester).top, 24));
    });

    testWidgets('never asked about a coach: no section for other people, and no chip to it', (tester) async {
      await pumpApp(tester, size: size);
      await open(tester, '/profile/settings/features');

      expect(find.text('With other people', skipOffstage: false), findsNothing);
      expect(find.byKey(AppKeys.featuresJump('people')), findsNothing);
      expect(find.byKey(const ValueKey('feature-yourCoach'), skipOffstage: false), findsNothing);
    });

    testWidgets('asked about a coach: the switch alone, and the coaches are not under it', (tester) async {
      await pumpApp(tester, size: size, prefs: {'feature-yourCoach': 'off'});
      await open(tester, '/profile/settings/features');

      expect(find.byKey(const ValueKey('feature-yourCoach'), skipOffstage: false), findsOneWidget);
      expect(find.text('Your coaches', skipOffstage: false), findsNothing);
    });
  });

  group('a wide page', () {
    // a 13" iPad in landscape: beside Settings' list (#897) there is still
    // room for the sections and their switches; an 11" one leaves Features a
    // column
    const size = Size(1366, 1024);

    testWidgets('the sections beside the picked one, each saying how many of its features are on', (tester) async {
      await pumpApp(tester, size: size);
      await open(tester, '/profile/settings/features');

      final workout = find.byKey(AppKeys.featuresJump('workout'));
      expect(find.byKey(keepAwake), findsOneWidget, reason: 'the first section is picked to start with');
      expect(find.byKey(muscleMap), findsNothing, reason: 'another section\'s');
      expect(find.descendant(of: workout, matching: find.textContaining('0 of ')), findsOneWidget);
      expect(tester.getSize(find.byKey(AppKeys.featuresList)).width, lessThanOrEqualTo(560));

      await tester.tap(find.byKey(keepAwake));
      await tester.pumpTimes();
      expect(find.descendant(of: workout, matching: find.textContaining('1 of ')), findsOneWidget);

      await tester.tapByKey(AppKeys.featuresJump('profile'));
      await tester.pumpTimes();
      expect(find.byKey(muscleMap), findsOneWidget);
      expect(find.byKey(keepAwake), findsNothing);
    });

    testWidgets('a link opens the section its feature is in', (tester) async {
      await pumpApp(tester, size: size);
      await open(tester, '/profile/settings/features?feature=muscleMap');

      expect(find.byKey(muscleMap), findsOneWidget);
      expect(find.byKey(keepAwake), findsNothing);
    });
  });

  group('People', () {
    const size = Size(1194, 834);

    testWidgets('never asked about a coach: a link there lands on Settings', (tester) async {
      await pumpApp(tester, size: size);
      await open(tester, '/profile/settings/people');

      expect(find.byType(PeoplePage), findsNothing);
      expect(find.byType(SettingsPage), findsOneWidget);
    });

    testWidgets("Your coach's switch leads there while it is on, and back returns to the switch", (tester) async {
      await pumpApp(tester, size: size, prefs: {'feature-yourCoach': 'on'});
      await open(tester, '/profile/settings/features?feature=yourCoach');

      await tester.tapByKey(const ValueKey('feature-yourCoach-people'));
      await tester.pumpTimes();
      expect(find.byType(PeoplePage), findsOneWidget);

      router.config.pop();
      await tester.pumpTimes();
      expect(find.byType(PeoplePage), findsNothing);
      expect(find.byKey(const ValueKey('feature-yourCoach')), findsOneWidget);
    });

    testWidgets('there with Your coach off, and says so when nobody is on it', (tester) async {
      await pumpApp(tester, size: size, prefs: {'feature-yourCoach': 'off'});
      await open(tester, '/profile/settings/people');

      expect(find.byType(PeoplePage), findsOneWidget);
      expect(find.text('No coaches, and nobody blocked.'), findsOneWidget);
      expect(find.text('Your coaches'), findsNothing);
    });
  });
}

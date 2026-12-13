// Settings beside its page (#897): with room for both, the list sits beside
// the page of the row it marks, opening on Appearance; the page is the root of
// a stack of its own, and Back from there leaves Settings. Without the room,
// Settings is the one column it always was, its controls in the list.
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/navigation/router/router.dart';
import 'package:heart/presentation/routes/profile/profile.dart';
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
  late HeartRouter router;

  // an 11" iPad, both ways up
  const landscape = Size(1194, 834);
  const portrait = Size(834, 1194);
  const phone = Size(430, 932);

  setUp(() {
    db = MockLocalDatabase();
    api = MockApi();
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
      cdn: MockCdn(),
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

  bool marked(WidgetTester tester, Key row) {
    return tester.widget<ListTile>(find.byKey(row)).selected;
  }

  Finder backIn(Type page) => find.descendant(of: find.byType(page), matching: find.byType(BackButton));

  group('with room for the list beside its page', () {
    testWidgets('it opens on Appearance, marked, with no way back but out', (tester) async {
      await pumpApp(tester, size: landscape);
      await open(tester, '/profile/settings');

      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.byType(AppearancePage), findsOneWidget);
      expect(marked(tester, AppKeys.appearanceRow), isTrue);
      expect(backIn(AppearancePage), findsNothing);
      // the list is a phone's width, the page has the rest
      expect(tester.getSize(find.byType(SettingsPage)).width, 360);
      // its controls are the page's now, not the list's
      expect(
        find.descendant(of: find.byType(SettingsPage), matching: find.byKey(AppKeys.historyDensitySetting)),
        findsNothing,
      );
      expect(
        find.descendant(of: find.byType(AppearancePage), matching: find.byKey(AppKeys.historyDensitySetting)),
        findsOneWidget,
      );
    });

    testWidgets('a row opens its page beside the list, and marks it', (tester) async {
      await pumpApp(tester, size: landscape);
      await open(tester, '/profile/settings');

      await tester.tapByKey(AppKeys.unitsRow);
      await tester.pumpTimes();
      expect(find.byType(UnitsPage), findsOneWidget);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(marked(tester, AppKeys.unitsRow), isTrue);
      expect(marked(tester, AppKeys.appearanceRow), isFalse);
      expect(backIn(UnitsPage), findsNothing);
    });

    testWidgets("Back from a row's page leaves Settings, never for another row", (tester) async {
      await pumpApp(tester, size: landscape);
      await open(tester, '/profile/settings/features');
      expect(find.byType(FeaturesPage), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpTimes(25);
      expect(find.byType(SettingsPage), findsNothing);
      expect(find.byType(AppearancePage), findsNothing);
      expect(find.byType(ProfilePage), findsOneWidget);
    });

    testWidgets("a page opened from a row's page stacks over it: back to it, its row still marked", (tester) async {
      await pumpApp(tester, size: landscape, prefs: {'feature-yourCoach': 'on'});
      await open(tester, '/profile/settings/features?feature=yourCoach');
      expect(marked(tester, AppKeys.features), isTrue);

      await tester.tapByKey(const ValueKey('feature-yourCoach-people'));
      await tester.pumpTimes();
      expect(find.byType(PeoplePage), findsOneWidget);
      expect(backIn(PeoplePage), findsOneWidget);
      // People came from Features, so Features is the row marked
      expect(marked(tester, AppKeys.features), isTrue);
      expect(marked(tester, AppKeys.people), isFalse);

      await tester.binding.handlePopRoute();
      await tester.pumpTimes(25);
      expect(find.byType(PeoplePage), findsNothing);
      expect(find.byType(FeaturesPage), findsOneWidget);
      expect(marked(tester, AppKeys.features), isTrue);
    });

    testWidgets('a link lands on its page with its row marked', (tester) async {
      await pumpApp(tester, size: landscape);
      await open(tester, '/profile/settings/export');

      expect(find.byType(ExportDataPage), findsOneWidget);
      expect(marked(tester, AppKeys.exportData), isTrue);
      expect(marked(tester, AppKeys.appearanceRow), isFalse);
    });
    testWidgets('a link to a row below the first screen brings its row into view', (tester) async {
      await pumpApp(tester, size: landscape);
      await open(tester, '/profile/settings/whats-new');

      expect(marked(tester, AppKeys.whatsNew), isTrue);
      final row = tester.getRect(find.byKey(AppKeys.whatsNew));
      final list = tester.getRect(find.byType(SettingsPage));
      expect(row.top, greaterThanOrEqualTo(list.top));
      expect(row.bottom, lessThanOrEqualTo(list.bottom));
    });
  });

  testWidgets("turning the device keeps the open page's state", (tester) async {
    await pumpApp(tester, size: portrait);
    await open(tester, '/profile/settings/features');
    final before = tester.state(find.byType(FeaturesPage));

    tester.view.physicalSize = landscape;
    await tester.pumpTimes();
    expect(find.byType(SettingsPage), findsOneWidget, reason: 'the list beside it now');
    expect(tester.state(find.byType(FeaturesPage)), same(before));
  });

  group('without the room', () {
    testWidgets('an iPad held upright keeps the one column, its controls in the list', (tester) async {
      await pumpApp(tester, size: portrait);
      await open(tester, '/profile/settings');

      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.byType(AppearancePage), findsNothing);
      expect(find.byKey(AppKeys.appearanceRow), findsNothing);
      expect(find.byKey(AppKeys.historyDensitySetting), findsOneWidget);
    });

    testWidgets('rows short of both edges take rounded ink; rows end to end, square', (tester) async {
      ShapeBorder? ink(WidgetTester tester) => ListTileTheme.of(tester.element(find.byKey(AppKeys.features))).shape;

      await pumpApp(tester, size: portrait);
      await open(tester, '/profile/settings');
      await tester.scrollUntilVisible(
        find.byKey(AppKeys.features),
        200,
        scrollable: find.descendant(of: find.byType(SettingsPage), matching: find.byType(Scrollable)).first,
      );
      expect(ink(tester), isA<RoundedRectangleBorder>(), reason: 'the list is capped and centred here');

      tester.view.physicalSize = phone;
      await tester.pumpTimes();
      expect(ink(tester), isNull, reason: 'a phone list runs edge to edge');
    });

    testWidgets("on a phone a row's page is over the list, and Back returns to it", (tester) async {
      await pumpApp(tester, size: phone);
      await open(tester, '/profile/settings/features');
      expect(find.byType(FeaturesPage), findsOneWidget);
      expect(backIn(FeaturesPage), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpTimes(25);
      expect(find.byType(FeaturesPage), findsNothing);
      expect(find.byType(SettingsPage), findsOneWidget);

      // and the list's own arrow is out of Settings
      await tester.tap(backIn(SettingsPage));
      await tester.pumpTimes(25);
      expect(find.byType(SettingsPage), findsNothing);
      expect(find.byType(ProfilePage), findsOneWidget);
    });
  });
}

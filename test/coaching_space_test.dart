import 'dart:io' show SocketException;

import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:heart/presentation/navigation/router/router.dart';
import 'package:heart/core/env/push.dart' show PushClient;
import 'package:heart/core/utils/visual.dart' show actionSnackDuration;
import 'package:heart/presentation/routes/coaching/coaching.dart';
import 'package:heart/presentation/routes/history/history.dart' show WorkoutEditor;
import 'package:heart/presentation/routes/messages/messages.dart' show ThreadPage, ThreadView;
import 'package:heart/presentation/routes/profile/profile.dart';
import 'package:heart/presentation/routes/workout/workout.dart' show TemplateEditor;
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/appbar_textfield.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/program_progress.dart';
import 'package:heart/presentation/widgets/workout/workout_detail.dart' show WorkoutDetail, WorkoutDetailKeys;
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:share_plus_platform_interface/share_plus_platform_interface.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';
import 'support/push_client.dart';

class _FakeShare extends SharePlatform with MockPlatformInterfaceMixin {
  final shared = <ShareParams>[];

  @override
  Future<ShareResult> share(ShareParams params) async {
    shared.add(params);
    return ShareResult.unavailable;
  }
}

/// The Coaching space (#566): there only with Coach people on, for an account
/// that may coach; otherwise the app is as it was before coaching was built.
void main() {
  late MockLocalDatabase db;
  late MockApi api;
  late MockCdn cdn;

  /// The account as the server answers it, with or without the coach
  /// entitlement.
  void account({required bool coach}) {
    when(api.registerAccount(any)).thenAnswer((invocation) async {
      final user = invocation.positionalArguments.single as User;
      return User(
        id: user.id,
        email: user.email,
        displayName: user.displayName,
        settings: user.settings,
        entitlements: [if (coach) 'coach'],
      );
    });
  }

  final share = _FakeShare();
  setUpAll(() => SharePlatform.instance = share);

  setUp(() {
    db = MockLocalDatabase();
    api = MockApi();
    cdn = MockCdn();
    stubStartup(db, api);
    when(api.getConnections()).thenAnswer((_) async => []);
    when(api.getHiddenWorkouts()).thenAnswer((_) async => []);
    when(api.getInvitations(cursor: anyNamed('cursor'))).thenAnswer((_) async => (items: <Invitation>[], cursor: null));
    when(api.getClients(former: anyNamed('former'), cursor: anyNamed('cursor')))
        .thenAnswer((_) async => (items: <ClientSummary>[], cursor: null));
    when(api.getCoachFeed(cursor: anyNamed('cursor')))
        .thenAnswer((_) async => (items: <CoachFeedItem>[], cursor: null));
    when(api.getLibraryPrograms(cursor: anyNamed('cursor')))
        .thenAnswer((_) async => (items: <CoachProgram>[], cursor: null));
    // a client opened beside the roster opens the conversation beside them (#693)
    when(api.openThread(any)).thenAnswer((invocation) async {
      final connectionId = invocation.positionalArguments.first as String;
      return Thread(id: 't-$connectionId', connectionId: connectionId, otherId: connectionId, otherName: connectionId);
    });
    when(api.getThreadItems(any, limit: anyNamed('limit')))
        .thenAnswer((_) async => (items: <ThreadItem>[], cursor: null));
    // a client's record is the three reads in one (#784): it answers with
    // whatever each of them is stubbed to, so a test stubs the part it is about
    when(api.getClientRecord(any)).thenAnswer((invocation) async {
      final studentId = invocation.positionalArguments.single as String;
      return (
        workouts: await api.getClientWorkouts(studentId),
        programs: await api.getClientPrograms(studentId),
        skips: await api.getClientSkips(studentId),
      );
    });
    share.shared.clear();
  });

  /// A phone by default. Settings is swept wide, as the a11y harness does:
  /// under the test font its pickers overflow a phone's width.
  Future<void> pump(
    WidgetTester tester,
    Map<String, Object> prefs, {
    bool wide = false,
    Size? size,
    KeyVault? keyVault,
    AnalyticsService? analytics,
    PushClient? pushClient,
  }) async {
    tester.view.physicalSize = size ?? (wide ? const Size(1200, 2400) : const Size(1179, 2556));
    tester.view.devicePixelRatio = (wide || size != null) ? 1 : 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({...pastOnboarding(), ...prefs});
    await const TestAppHarness().pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: cdn,
      firebaseAuth: MockFirebaseAuth(
        mockUser: MockUser(uid: 'muffin', email: 'muffin@test'),
        signedIn: true,
      ),
      keyVault: keyVault,
      pushClient: pushClient,
      analytics: switch (analytics) {
        final AnalyticsService service => Analytics(service: service),
        null => null,
      },
      settle: false,
    );
    await tester.pumpTimes();
  }

  testWidgets('off, there is no way in, and nothing is read from the server', (tester) async {
    account(coach: true);
    await pump(tester, {});

    expect(find.byType(ProfilePage), findsOneWidget);
    expect(find.byKey(AppKeys.coachingButton), findsNothing);
    verifyNever(api.getConnections());
    verifyNever(api.getClients(former: anyNamed('former'), cursor: anyNamed('cursor')));
  });

  testWidgets('on, but for an account that may not coach, it is still not there', (tester) async {
    account(coach: false);
    await pump(tester, {'feature-coachPeople': 'on'});

    expect(find.byKey(AppKeys.coachingButton), findsNothing);
    verifyNever(api.getConnections());
  });

  testWidgets('a coach offline has the way in from the first frame, as the server last said (#918)', (tester) async {
    // the server out of reach: the account's copy never arrives this launch
    when(api.registerAccount(any)).thenThrow(const SocketException('offline'));
    await pump(tester, {'feature-coachPeople': 'on', 'mayCoach-muffin': true});

    expect(find.byKey(AppKeys.coachingButton), findsOneWidget);
  });

  testWidgets("the server's word on coaching is kept for the next cold start (#918)", (tester) async {
    account(coach: true);
    await pump(tester, {'feature-coachPeople': 'on'});

    final context = tester.element(find.byType(ProfilePage));
    expect(Preferences.of(context).lastMayCoach('muffin'), isTrue);
  });

  testWidgets('on for a coach: the button opens the space, and the way back returns to Profile', (tester) async {
    account(coach: true);
    await pump(tester, {'feature-coachPeople': 'on'});

    verify(api.getConnections()).called(1);
    await tester.tapByKey(AppKeys.coachingButton);
    await tester.pumpTimes();

    expect(find.byType(ClientsPage), findsOneWidget);
    expect(find.byKey(AppKeys.profileStack), findsNothing, reason: "the space's tabs replace the app's");
    final context = tester.element(find.byType(ClientsPage));
    expect(Preferences.of(context).inCoachingSpace, isTrue);

    await tester.tapByKey(AppKeys.coachingMessagesStack);
    await tester.pumpTimes();
    expect(find.byType(CoachMessagesPage), findsOneWidget);

    await tester.tapByKey(AppKeys.coachingYourTraining);
    await tester.pumpTimes();
    expect(find.byType(ProfilePage), findsOneWidget);
    expect(Preferences.of(tester.element(find.byType(ProfilePage))).inCoachingSpace, isFalse);
  });

  testWidgets('every page of the space says beta, and the tag opens the ways to answer', (tester) async {
    account(coach: true);
    // room for the titles in the test's square letters: the tag never cuts one short
    await pump(tester, {'feature-coachPeople': 'on'}, size: const Size(560, 900));
    await tester.tapByKey(AppKeys.coachingButton);
    await tester.pumpTimes();

    for (final tab in [
      AppKeys.coachingClientsStack,
      AppKeys.coachingMessagesStack,
      AppKeys.coachingProgramsStack,
      AppKeys.coachingMeStack,
    ]) {
      await tester.tapByKey(tab);
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.betaTag), findsOneWidget, reason: '$tab');
    }

    expect(find.byKey(AppKeys.coachingBeta), findsOneWidget, reason: 'on Me whatever the titles have room for');

    await tester.tapByKey(AppKeys.betaTag);
    await tester.pumpTimes();
    expect(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('Coaching is in beta')),
      findsOneWidget,
    );
    expect(find.byKey(AppKeys.betaMail), findsOneWidget);
    expect(find.byKey(AppKeys.betaFeedback), findsNothing, reason: 'this build runs without the feedback tool');
  });

  testWidgets("Me's rows line up with the page's edges: the tile's own inset, not the list's on top", (tester) async {
    account(coach: true);
    await pump(tester, {'feature-coachPeople': 'on'});
    await tester.tapByKey(AppKeys.coachingButton);
    await tester.pumpTimes();
    await tester.tapByKey(AppKeys.coachingMeStack);
    await tester.pumpTimes();

    final page = tester.getRect(find.byType(CoachMePage));
    final settings = find.byKey(AppKeys.coachingSettings);
    final icon = tester.getRect(find.descendant(of: settings, matching: find.byIcon(Icons.settings_rounded)));
    final chevron = tester.getRect(find.descendant(of: settings, matching: find.byIcon(Icons.chevron_right_rounded)));
    expect(icon.left - page.left, 16);
    expect(page.right - chevron.right, 16);
  });

  testWidgets('a coach never asked about a coach of their own sees who they blocked on Me, and lifts it (#818)', (
    tester,
  ) async {
    account(coach: true);
    when(api.getBlocks(cursor: anyNamed('cursor'))).thenAnswer(
      (_) async => (
        items: [
          BlockedPerson.fromJson({'id': 'alex', 'name': 'Alex', 'since': '2026-11-07T21:05:35Z'}),
        ],
        cursor: null,
      ),
    );
    when(api.liftBlock('alex')).thenAnswer((_) async {});
    await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
    await tester.tapByKey(AppKeys.coachingMeStack);
    await tester.pumpTimes();

    expect(find.text('Blocked'), findsOneWidget);
    expect(find.text('Alex'), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(AppKeys.yourCoachUnblock('alex')), 200);
    await tester.tapByKey(AppKeys.yourCoachUnblock('alex'));
    await tester.pumpTimes();

    verify(api.liftBlock('alex')).called(1);
    expect(find.byKey(AppKeys.yourCoachUnblock('alex')), findsNothing);
    expect(find.text('Blocked'), findsNothing, reason: 'nobody blocked, nothing shown');
  });

  testWidgets('Me reads who is blocked each time it is shown: a read that failed is asked again (#818)', (
    tester,
  ) async {
    account(coach: true);
    when(api.getBlocks(cursor: anyNamed('cursor'))).thenThrow(StateError('offline'));
    await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
    await tester.tapByKey(AppKeys.coachingMeStack);
    await tester.pumpTimes();
    expect(find.text('Blocked'), findsNothing);

    // the tab stays built while another shows; someone is blocked meanwhile
    await tester.tapByKey(AppKeys.coachingClientsStack);
    await tester.pumpTimes();
    when(api.getBlocks(cursor: anyNamed('cursor'))).thenAnswer(
      (_) async => (
        items: [
          BlockedPerson.fromJson({'id': 'alex', 'name': 'Alex', 'since': '2026-11-07T21:05:35Z'}),
        ],
        cursor: null,
      ),
    );
    await tester.tapByKey(AppKeys.coachingMeStack);
    await tester.pumpTimes();

    expect(find.text('Blocked'), findsOneWidget);
    expect(find.text('Alex'), findsOneWidget);
  });

  for (final (where, size) in [('a phone', const Size(390, 844)), ('a tablet', const Size(1194, 834))]) {
    testWidgets('the Blocked list on Me fits $where, and tells apart two people with no name (#818)', (tester) async {
      account(coach: true);
      when(api.getBlocks(cursor: anyNamed('cursor'))).thenAnswer(
        (_) async => (
          items: [
            BlockedPerson.fromJson({'id': 'alex', 'since': '2026-11-07T21:05:35Z'}),
            BlockedPerson.fromJson({'id': 'sam', 'since': '2026-11-20T21:05:35Z'}),
          ],
          cursor: null,
        ),
      );
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, size: size);
      await tester.tapByKey(AppKeys.coachingMeStack);
      await tester.pumpTimes();
      await tester.scrollUntilVisible(find.byKey(AppKeys.yourCoachUnblock('sam')), 200);
      await tester.pumpTimes();

      expect(tester.takeException(), isNull);
      // no name anywhere: since when, so the two rows are not one row twice
      expect(find.text('Blocked since Nov 7, 2026'), findsOneWidget);
      expect(find.text('Blocked since Nov 20, 2026'), findsOneWidget);
      final page = tester.getRect(find.byType(CoachMePage));
      final settings = tester.getRect(find.byKey(AppKeys.coachingSettings));
      for (final id in ['alex', 'sam']) {
        final unblock = tester.getRect(find.byKey(AppKeys.yourCoachUnblock(id)));
        expect(unblock.left, greaterThanOrEqualTo(page.left), reason: '$id on $where');
        expect(unblock.right, lessThanOrEqualTo(page.right), reason: '$id on $where');
        // the list keeps the column the page's other rows keep, never the window's width
        expect(unblock.right, lessThanOrEqualTo(settings.right), reason: '$id on $where');
        expect(unblock.size.height, greaterThanOrEqualTo(44), reason: 'a target a thumb finds');
      }
      expect(settings.width, lessThanOrEqualTo(480), reason: 'a column of prose, however wide the window');
    });
  }

  testWidgets('the app opens in the space it was left in', (tester) async {
    account(coach: true);
    await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});

    expect(find.byType(ClientsPage), findsOneWidget);
  });

  testWidgets('left by any other way, a Live Activity or a link, Profile is Profile again', (tester) async {
    account(coach: true);
    // wide: under the test font the Workout tab's header overflows a phone
    await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, wide: true);
    expect(find.byType(ClientsPage), findsOneWidget);

    GoRouter.of(tester.element(find.byType(ClientsPage))).go('/workout');
    await tester.pumpTimes();
    await tester.tapByKey(AppKeys.profileStack);
    await tester.pumpTimes();

    expect(find.byType(ProfilePage), findsOneWidget);
    expect(find.byType(ClientsPage), findsNothing);
  });

  testWidgets('left in the space but switched off since, the app opens on Profile', (tester) async {
    account(coach: true);
    await pump(tester, {'feature-coachPeople': 'off', 'coachingSpace': true});

    expect(find.byType(ProfilePage), findsOneWidget);
    expect(find.byType(ClientsPage), findsNothing);
  });

  testWidgets('switched off from inside, the space goes', (tester) async {
    account(coach: true);
    await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
    expect(find.byType(ClientsPage), findsOneWidget);

    Preferences.of(tester.element(find.byType(ClientsPage))).setFeature(.coachPeople, on: false);
    await tester.pumpTimes();

    expect(find.byType(ProfilePage), findsOneWidget);
    expect(find.byType(ClientsPage), findsNothing);
  });

  testWidgets("a workout of the user's own still going is one line, and the way back to it", (tester) async {
    account(coach: true);
    when(db.startWorkout(any, any)).thenAnswer((_) async {});
    // wide: under the test font the Workout tab's header overflows a phone
    await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, wide: true);
    expect(find.byKey(AppKeys.coachingBackToWorkout), findsNothing);

    await Workouts.of(tester.element(find.byType(ClientsPage))).startWorkout(source: .blank, name: 'Push');
    await tester.pumpTimes();
    expect(find.text('Your workout is still going'), findsOneWidget);

    await tester.tapByKey(AppKeys.coachingBackToWorkout);
    await tester.pumpTimes();
    expect(find.byType(ClientsPage), findsNothing, reason: 'back in their own space');
    expect(find.byKey(AppKeys.workoutStack), findsOneWidget, reason: 'on the Workout tab, the sheet over it');
    expect(Preferences.of(tester.element(find.byType(Scaffold).first)).inCoachingSpace, isFalse);
  });

  group('inviting someone (#553)', () {
    Invitation invitation({String? token, String status = 'pending', String id = 'i1'}) => Invitation(
      id: id,
      name: 'Biscuit',
      status: status,
      role: 'COACH',
      domain: 'fitness',
      expiresAt: DateTime.utc(2026, 11, 15),
      createdAt: DateTime.utc(2026, 11, 8),
      token: token,
    );

    testWidgets('the notification permission is asked once per install, however many links are made', (tester) async {
      final client = FakePushClient();
      account(coach: true);
      var made = 0;
      when(api.createInvitation(any, programId: anyNamed('programId')))
          .thenAnswer((_) async => invitation(token: 'abc', id: 'i${++made}'));
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, wide: true, pushClient: client);
      expect(client.calls, isNot(contains('ask')), reason: 'never at launch');

      // the empty tab's own button, then the bar's once someone waits there
      for (final (name, button) in [('Biscuit', AppKeys.coachingInvite), ('Pip', AppKeys.coachingInviteAction)]) {
        await tester.tapByKey(button);
        await tester.pumpTimes();
        await tester.enterText(find.byKey(AppKeys.coachingInviteName), name);
        await tester.pumpTimes();
        await tester.tapByKey(AppKeys.coachingMakeLink);
        await tester.pumpTimes();
      }

      // Android shows its dialog again after a no: the app asks it once
      expect(client.calls.where((call) => call == 'ask'), hasLength(1));
    });

    testWidgets('a name makes a link, which goes to the share sheet and waits on Clients', (tester) async {
      account(coach: true);
      when(api.createInvitation(any, programId: anyNamed('programId')))
          .thenAnswer((_) async => invitation(token: 'abc'));
      // wide: under the test font the dialog's buttons overflow a phone
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, wide: true);

      await tester.tapByKey(AppKeys.coachingInvite);
      await tester.pumpTimes();
      // there from the start, and dead until there is someone to make it for
      expect(tester.widget<PrimaryButton>(find.byKey(AppKeys.coachingMakeLink)).onPressed, isNull);
      await tester.enterText(find.byKey(AppKeys.coachingInviteName), '  Biscuit ');
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingMakeLink);
      await tester.pumpTimes();

      verify(api.createInvitation('Biscuit', programId: null)).called(1);
      expect(share.shared.single.text, contains('/invite.html?t=abc'));
      expect(find.byKey(AppKeys.coachingInvitation('i1')), findsOneWidget);
      expect(find.text('Waiting to hear back'), findsOneWidget);
    });

    testWidgets("with keys on the device, the link carries their fingerprint after '#' (#555)", (tester) async {
      account(coach: true);
      when(api.createInvitation(any, programId: anyNamed('programId')))
          .thenAnswer((_) async => invitation(token: 'abc'));
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, wide: true, keyVault: MemoryKeyVault());

      await tester.tapByKey(AppKeys.coachingInvite);
      await tester.pumpTimes();
      await tester.enterText(find.byKey(AppKeys.coachingInviteName), 'Biscuit');
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingMakeLink);
      await tester.pumpTimes();

      final fingerprint = await DeviceKeys.of(tester.element(find.byType(Navigator).first)).fingerprint();
      expect(fingerprint, hasLength(22));
      expect(share.shared.single.text, contains('/invite.html?t=abc#$fingerprint'));
    });

    testWidgets("the beta's refusal says so, and shares nothing", (tester) async {
      account(coach: true);
      when(api.createInvitation(any, programId: anyNamed('programId'))).thenAnswer(
        (_) async => throw const ServerRefusal(status: 400, code: 'coaching_beta', method: 'POST', route: '/v1/test'),
      );
      // wide: under the test font the dialog's buttons overflow a phone
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, wide: true);

      await tester.tapByKey(AppKeys.coachingInvite);
      await tester.pumpTimes();
      await tester.enterText(find.byKey(AppKeys.coachingInviteName), 'Biscuit');
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingMakeLink);
      await tester.pumpTimes();

      expect(find.text('Inviting is open to testers for now.'), findsOneWidget);
      expect(share.shared, isEmpty);
    });

    testWidgets('a cancel that fails says so, and the invitation stays', (tester) async {
      account(coach: true);
      when(api.getInvitations(cursor: anyNamed('cursor'))).thenAnswer(
        (_) async => (items: [invitation()], cursor: null),
      );
      when(api.cancelInvitation('i1')).thenAnswer((_) async => throw StateError('offline'));
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});

      await tester.tap(find.byTooltip('More options'));
      await tester.pumpTimes();
      await tester.tap(find.text('Cancel invitation'));
      await tester.pumpTimes();

      expect(find.text("Couldn't cancel the invitation. Try again."), findsOneWidget);
      expect(find.byKey(AppKeys.coachingInvitation('i1')), findsOneWidget);
    });

    testWidgets('a waiting invitation can be cancelled from its menu', (tester) async {
      account(coach: true);
      when(api.getInvitations(cursor: anyNamed('cursor'))).thenAnswer(
        (_) async => (items: [invitation()], cursor: null),
      );
      when(api.cancelInvitation('i1')).thenAnswer((_) async {});
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      expect(find.byKey(AppKeys.coachingInvitation('i1')), findsOneWidget);

      await tester.tap(find.byTooltip('More options'));
      await tester.pumpTimes();
      await tester.tap(find.text('Cancel invitation'));
      await tester.pumpTimes();

      verify(api.cancelInvitation('i1')).called(1);
      expect(find.byKey(AppKeys.coachingInvitation('i1')), findsNothing);
      expect(find.byKey(AppKeys.coachingInvite), findsOneWidget, reason: 'back to the empty state, and its button');
    });
  });

  group('Settings › Features', () {
    Future<void> openFeatures(WidgetTester tester) async {
      GoRouter.of(tester.element(find.byType(Navigator).first)).go('/profile/settings/features');
      await tester.pumpTimes();
      // the section for other people (#819), where an account has one
      final people = find.byKey(AppKeys.featuresJump('people'));
      if (people.evaluate().isNotEmpty) {
        await tester.tap(people);
        await tester.pumpTimes(5);
      }
    }

    testWidgets("Coach people's switch is there only for an account that may coach", (tester) async {
      account(coach: false);
      await pump(tester, {'feature-recaps': 'off'}, wide: true);
      await openFeatures(tester);
      expect(find.text('Coach people'), findsNothing);
    });

    testWidgets("for a coach, Coach people's switch is there; Your coach's waits for an invitation", (tester) async {
      account(coach: true);
      // the server's copy of the account, entitlements and all, arrives here
      // through settings sync, which an answer to any feature sets off: the
      // sign-in's own registration waits on startup a widget test never ends
      await pump(tester, {'feature-recaps': 'off'}, wide: true);
      await openFeatures(tester);
      await tester.ensureVisible(find.text('Coach people'));
      expect(find.text('Coach people'), findsOneWidget);
      expect(find.text('Your coach'), findsNothing);
    });

    testWidgets("once asked about, Your coach's switch is there, and flipping it is counted as Settings'", (
      tester,
    ) async {
      account(coach: false);
      final recorded = RecordedAnalytics();
      await pump(tester, {'feature-yourCoach': 'off'}, wide: true, analytics: recorded);
      await openFeatures(tester);
      await tester.ensureVisible(find.text('Your coach'));
      expect(find.text('Your coach'), findsOneWidget);

      await tester.tap(find.text('Your coach'));
      await tester.pumpTimes();

      expect(recorded.of('feature_switched'), [
        {'feature': 'yourCoach', 'on': 'true', 'source': 'settings'},
      ]);
    });
  });

  group('the roster (#559)', () {
    final sam = ClientSummary(
      connectionId: 'c-sam',
      studentId: 'sam',
      name: 'Sam',
      status: 'active',
      programName: 'Strength block',
      programWeek: 2,
      programWeeks: 6,
      recent: [DateTime.now().toUtc()],
      reasons: ['note', 'gap'],
    );
    final riley = ClientSummary(connectionId: 'c-riley', studentId: 'riley', name: 'Riley', status: 'paused');
    final pip = ClientSummary(connectionId: 'c-pip', studentId: 'pip', name: 'Pip', status: 'active', reasons: ['gap']);

    void clients(List<ClientSummary> clients) {
      when(api.getClients(former: false, cursor: anyNamed('cursor')))
          .thenAnswer((_) async => (items: clients, cursor: null));
    }

    for (final size in const [Size(390, 844), Size(1194, 834)]) {
      testWidgets('a client who shares with the assistant is marked, and nobody else is (#583), at $size', (
        tester,
      ) async {
        account(coach: true);
        clients([
          ClientSummary(connectionId: 'c-sam', studentId: 'sam', name: 'Sam', status: 'active', assistant: true),
          pip,
        ]);
        await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, size: size);

        // the size asked for, not the helper's phone
        expect(tester.getSize(find.byType(MaterialApp)).width, size.width);
        expect(find.byKey(AppKeys.coachingClientAssistant('c-sam')), findsOneWidget);
        expect(find.byKey(AppKeys.coachingClientAssistant('c-pip')), findsNothing);
        expect(find.byTooltip('Shares with your AI assistant'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('who needs a word comes first, with why in words, and opening them clears what a look can', (
      tester,
    ) async {
      account(coach: true);
      clients([sam, pip, riley]);
      // the server, asked again after the look, has the note gone
      when(api.markReviewed('c-sam', at: anyNamed('at'))).thenAnswer((_) async {
        clients([
          ClientSummary(
            connectionId: 'c-sam',
            studentId: 'sam',
            name: 'Sam',
            status: 'active',
            programName: 'Strength block',
            programWeek: 2,
            programWeeks: 6,
            recent: [DateTime.now().toUtc()],
            reasons: ['gap'],
          ),
          pip,
          riley,
        ]);
      });
      final recorded = RecordedAnalytics();
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, analytics: recorded);
      expect(recorded.property('coaching_role'), [
        'coach',
      ], reason: 'once the entitlements are known, and never a role before');

      expect(find.text('No clients yet'), findsNothing);
      expect(find.text('Strength block · week 2 of 6'), findsOneWidget);
      expect(find.text("Left a note · Hasn't trained lately"), findsOneWidget);
      expect(find.text('No program · Paused'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) => widget is Semantics && widget.properties.label == 'Trained 1 of the last 7 days',
        ),
        findsOneWidget,
      );
      // opening the client is the look (#686): no button for it
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();
      await tester.pageBack();
      await tester.pumpTimes();

      verify(api.markReviewed('c-sam', at: anyNamed('at'))).called(1);
      expect(recorded.of('client_reviewed'), hasLength(1));
      expect(
        find.descendant(of: find.byKey(AppKeys.coachingClient('c-sam')), matching: find.text("Hasn't trained lately")),
        findsOneWidget,
        reason: 'a gap holds until it stops being true',
      );
      expect(find.byKey(AppKeys.coachingReasonFilter('note')), findsNothing, reason: 'nobody left with a note');

      // a gap a look doesn't clear: opening them marks nothing
      await tester.tapByKey(AppKeys.coachingClient('c-pip'));
      await tester.pumpTimes();
      verifyNever(api.markReviewed('c-pip', at: anyNamed('at')));
    });

    testWidgets('someone who accepts while the coach is away is there when the app comes back', (tester) async {
      account(coach: true);
      clients([]);
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      expect(find.text('No clients yet'), findsOneWidget);

      clients([sam]);
      void comeBack() {
        for (final AppLifecycleState state in [.inactive, .hidden, .paused, .hidden, .inactive, .resumed]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
      }

      // a quick switch away and back reads nothing
      comeBack();
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.coachingClient('c-sam')), findsNothing);

      await tester.pump(const Duration(minutes: 1));
      comeBack();
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.coachingClient('c-sam')), findsOneWidget);
    });

    testWidgets('a read that failed is read again on coming back, however soon (#952)', (tester) async {
      account(coach: true);
      when(api.getClients(former: false, cursor: anyNamed('cursor'))).thenThrow(const SocketException('offline'));
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      expect(find.byKey(AppKeys.coachingClient('c-sam')), findsNothing);

      clients([sam]);
      for (final AppLifecycleState state in [.inactive, .hidden, .paused, .hidden, .inactive, .resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.coachingClient('c-sam')), findsOneWidget);
    });

    testWidgets('a reason filters the roster, and a word this build lacks still counts', (tester) async {
      account(coach: true);
      clients([
        sam,
        ClientSummary(connectionId: 'c-pip', studentId: 'pip', name: 'Pip', status: 'active', reasons: ['shrug']),
        riley,
      ]);
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});

      await tester.tapByKey(AppKeys.coachingReasonFilter('note'));
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.coachingClient('c-sam')), findsOneWidget);
      expect(find.byKey(AppKeys.coachingClient('c-pip')), findsNothing);
      expect(find.byKey(AppKeys.coachingFormerClients), findsNothing, reason: 'only with everyone showing');

      // the chips are one line that scrolls sideways
      await tester.ensureVisible(find.byKey(AppKeys.coachingReasonFilter('shrug')));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingReasonFilter('shrug'));
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.coachingClient('c-pip')), findsOneWidget);
      expect(find.text('Needs a word'), findsWidgets);

      await tester.ensureVisible(find.byKey(AppKeys.coachingReasonFilter(null)));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingReasonFilter(null));
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.coachingClient('c-riley')), findsOneWidget);
    });

    testWidgets('a wide page makes it a table', (tester) async {
      account(coach: true);
      clients([sam, riley]);
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, wide: true);

      expect(find.text('Last 7 days'), findsOneWidget);
      expect(find.text('Program'), findsOneWidget);
      expect(find.byKey(AppKeys.coachingClient('c-sam')), findsOneWidget);
    });

    testWidgets('former clients are read only when opened', (tester) async {
      account(coach: true);
      clients([sam]);
      when(api.getClients(former: true, cursor: anyNamed('cursor'))).thenAnswer(
        (_) async => (
          items: [ClientSummary(connectionId: 'c-old', studentId: 'old', name: 'Pepper', status: 'severed')],
          cursor: null,
        ),
      );
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      verifyNever(api.getClients(former: true, cursor: anyNamed('cursor')));

      await tester.scrollUntilVisible(
        find.byKey(AppKeys.coachingFormerClients),
        200,
        scrollable: find.descendant(of: find.byType(ClientsPage), matching: find.byType(Scrollable)).first,
      );
      await tester.tapByKey(AppKeys.coachingFormerClients);
      await tester.pumpTimes();

      verify(api.getClients(former: true, cursor: anyNamed('cursor'))).called(1);
      expect(find.text('Pepper'), findsOneWidget);
    });

    testWidgets('Activity is what they all did, in words, and a kind without words is left out', (tester) async {
      account(coach: true);
      clients([sam]);
      final at = DateTime.utc(2026, 11, 7, 18);
      when(api.getCoachFeed(cursor: anyNamed('cursor'))).thenAnswer(
        (_) async => (
          items: [
            CoachFeedItem(kind: 'workout', id: 'w1', studentId: 'sam', name: 'Sam', at: at, title: 'Day B'),
            CoachFeedItem(kind: 'skip', id: 's1', studentId: 'sam', name: 'Sam', at: at),
            CoachFeedItem(kind: 'cheer', id: 'x1', studentId: 'sam', name: 'Sam', at: at),
            CoachFeedItem(kind: 'ending', id: 'e1', studentId: 'sam', name: 'Sam', at: at, title: 'Strength block'),
          ],
          cursor: null,
        ),
      );
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      verifyNever(api.getCoachFeed(cursor: anyNamed('cursor')));

      await tester.tapByKey(AppKeys.coachingActivityView);
      await tester.pumpTimes();

      expect(find.text('Sam finished Day B'), findsOneWidget);
      expect(find.text('Sam skipped a session'), findsOneWidget);
      expect(find.text('Sam is near the end of Strength block'), findsOneWidget);
      expect(find.byType(ListTile), findsNWidgets(3));
    });
  });

  group('a client (#559)', () {
    final sam = ClientSummary(
      connectionId: 'c-sam',
      studentId: 'sam',
      name: 'Sam',
      status: 'active',
      programName: 'Strength block',
      programWeek: 2,
      programWeeks: 6,
      reasons: ['lighter'],
    );
    final dayA = Workout.fromJson({
      'id': 'w1',
      'name': 'Day A',
      'start': '2026-11-07T19:05:00Z',
      'end': '2026-11-07T20:05:00Z',
      'note': 'Last set was a grind',
      'exercises': [
        {
          'id': 'we1',
          'exercise': {'id': 'squat', 'name': 'Squat', 'category': 'Barbell', 'target': 'Legs', 'own': 0},
          'start': '2026-11-07T19:05:00Z',
          'order': 0,
          'sets': [
            {'id': 's1', 'completed': true, 'started_at': '2026-11-07T19:10:00Z', 'weight': 100.0, 'reps': 5},
            {'id': 's2', 'completed': true, 'started_at': '2026-11-07T19:15:00Z', 'weight': 90.0, 'reps': 5},
          ],
        },
      ],
    });
    const plan = WorkoutPlan({
      'exercises': [
        {
          'exerciseId': 'squat',
          'sets': [
            {'setId': 's1', 'weight': 100, 'reps': 5},
            {'setId': 's2', 'weight': 100, 'reps': 5},
            {'setId': 's3', 'weight': 100, 'reps': 5},
          ],
        },
      ],
    });

    void withSam() {
      account(coach: true);
      when(api.getClients(former: false, cursor: anyNamed('cursor')))
          .thenAnswer((_) async => (items: [sam], cursor: null));
      when(api.getClientWorkouts('sam', cursor: anyNamed('cursor')))
          .thenAnswer((_) async => (items: [dayA], cursor: null));
      when(api.getClientSkips('sam')).thenAnswer((_) async => [TrainingSkip(at: DateTime.utc(2026, 11, 8, 9))]);
      when(api.getClientWorkoutPlan('sam', 'w1')).thenAnswer((_) async => plan);
    }

    void comeBack(WidgetTester tester) {
      for (final AppLifecycleState state in [.inactive, .hidden, .paused, .hidden, .inactive, .resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
    }

    testWidgets("a client's page opened while a replay holds the leg closed reads once it ends (#952)", (tester) async {
      withSam();
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      final context = tester.element(find.byType(MaterialApp));
      // a replay owed: the leg is closed until it is done
      RemoteAccess.of(context).replaying = true;
      clearInteractions(api);
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();
      verifyNever(api.getClientRecord(any));

      // the replay finds nothing left to send, and opens the leg
      when(db.isUpsyncOwed('muffin')).thenAnswer((_) async => false);
      await Upsync.of(context).run('muffin');
      await tester.pumpTimes();

      verify(api.getClientRecord('sam')).called(1);
    });

    testWidgets("offline, a client's page shows what the device holds of them at once (#952)", (tester) async {
      withSam();
      when(db.getCoachNotes(any)).thenAnswer((_) async => []);
      when(api.isAuthenticated).thenReturn(false);
      when(db.getSnapshot('muffin', 'roster')).thenAnswer((_) async => jsonEncode([sam.toMap()]));
      await pump(
        tester,
        {'feature-coachPeople': 'on', 'coachingSpace': true, 'mayCoach-muffin': true},
        keyVault: MemoryKeyVault(),
      );
      clearInteractions(db);
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      verify(db.getCoachNotes('muffin')).called(greaterThan(0));
      verifyNever(api.getClientRecord(any));
      expect(find.byKey(AppKeys.coachingClientNotes), findsOneWidget);
    });

    testWidgets('coming back reads the invitations again, though another page read the roster since (#952)', (
      tester,
    ) async {
      withSam();
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      await tester.pump(const Duration(minutes: 2));
      // a client's page reads the roster, which has gone stale
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();
      await tester.pageBack();
      await tester.pumpTimes();

      when(api.getInvitations(cursor: anyNamed('cursor'))).thenAnswer(
        (_) async => (
          items: [
            Invitation(
              id: 'i1',
              name: 'Biscuit',
              status: 'pending',
              role: 'COACH',
              domain: 'fitness',
              expiresAt: DateTime.utc(2027, 1, 8),
              createdAt: DateTime.utc(2027, 1, 1),
            ),
          ],
          cursor: null,
        ),
      );
      comeBack(tester);
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.coachingInvitation('i1')), findsOneWidget);
    });

    testWidgets('coming back while the page is still reading starts no second read (#952)', (tester) async {
      withSam();
      final answer = Completer<({List<ClientSummary> items, String? cursor})>();
      when(api.getClients(former: false, cursor: anyNamed('cursor'))).thenAnswer((_) => answer.future);
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});

      comeBack(tester);
      await tester.pumpTimes();
      answer.complete((items: [sam], cursor: null));
      await tester.pumpTimes();

      verify(api.getClients(former: false, cursor: anyNamed('cursor'))).called(1);
      expect(find.byKey(AppKeys.coachingClient('c-sam')), findsOneWidget);
    });

    testWidgets("a client's page reads their record at once, not after the launch's opening reads (#952)", (
      tester,
    ) async {
      withSam();
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      // the launch's reads still out, as on a launch into the page
      final opening = OpeningReads.maybeOf(tester.element(find.byType(MaterialApp)))!;
      final launch = opening.begin();
      clearInteractions(api);
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      verify(api.getClientRecord('sam')).called(1);
      expect(opening.settled, isFalse, reason: 'not waited for');
      opening.settle(launch);
    });

    testWidgets('the coach names a client, and renames them again (#753)', (tester) async {
      withSam();
      Connection named(String name) => Connection(
        targetId: 'sam',
        role: .coach,
        domain: .fitness,
        status: .active,
        createdAt: DateTime.utc(2026, 11, 1),
        connectionId: 'c-sam',
        name: name,
        namedByYou: true,
      );
      when(api.nameConnection('c-sam', any)).thenAnswer((invocation) async {
        return named(invocation.positionalArguments.last as String);
      });
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.coachingClientRename);
      await tester.pumpTimes();
      expect(find.text('Only you see this name.'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byKey(AppKeys.personNameField)).controller?.text,
        isEmpty,
        reason: 'Sam is the name they go by',
      );
      await tester.enterText(find.byKey(AppKeys.personNameField), '  Sammy ');
      await tester.pump();
      await tester.tapByKey(AppKeys.personNameSave);
      await tester.pumpTimes();

      verify(api.nameConnection('c-sam', 'Sammy')).called(1);
      expect(find.byType(ClientPage), findsOneWidget, reason: 'the dialog closed, and only the dialog');
      expect(find.text('Sammy'), findsWidgets, reason: 'the page and the roster under it');

      await tester.tapByKey(AppKeys.coachingClientRename);
      await tester.pumpTimes();
      expect(tester.widget<TextField>(find.byKey(AppKeys.personNameField)).controller?.text, 'Sammy');
      await tester.enterText(find.byKey(AppKeys.personNameField), 'S.');
      await tester.pump();
      await tester.tapByKey(AppKeys.personNameSave);
      await tester.pumpTimes();

      expect(find.text('S.'), findsWidgets);
      expect(find.text('Sammy'), findsNothing);
    });

    testWidgets('a name the coach set can be taken back, and one they never set has nothing to take (#753)', (
      tester,
    ) async {
      withSam();
      Connection named(String? name) => Connection(
        targetId: 'sam',
        role: .coach,
        domain: .fitness,
        status: .active,
        createdAt: DateTime.utc(2026, 11, 1),
        connectionId: 'c-sam',
        // taken back: to what they go by in Heart
        name: name ?? 'Sam',
        namedByYou: name != null,
        nameSetByYou: name != null,
        fallbackName: switch (name) {
          null => null,
          String() => 'Sam',
        },
      );
      when(api.nameConnection('c-sam', any)).thenAnswer((invocation) async {
        return named(invocation.positionalArguments.last as String?);
      });
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.coachingClientRename);
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.personNameRemove), findsNothing, reason: 'Sam is the name they go by');
      await tester.enterText(find.byKey(AppKeys.personNameField), 'Sammy');
      await tester.pump();
      await tester.tapByKey(AppKeys.personNameSave);
      await tester.pumpTimes();
      expect(find.text('Sammy'), findsWidgets);

      await tester.tapByKey(AppKeys.coachingClientRename);
      await tester.pumpTimes();
      expect(find.text('Remove this name'), findsOneWidget);
      await tester.tapByKey(AppKeys.personNameRemove);
      await tester.pumpTimes();

      verify(api.nameConnection('c-sam', null)).called(1);
      expect(find.byType(ClientPage), findsOneWidget, reason: 'the dialog closed, and only the dialog');
      expect(find.text('Sammy'), findsNothing);
      expect(find.text('Sam'), findsWidgets, reason: 'the page and the roster under it');

      await tester.tapByKey(AppKeys.coachingClientRename);
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.personNameRemove), findsNothing, reason: 'nothing of theirs is left to take back');
    });

    testWidgets('while a name saves, nothing closes the dialog, and the page under it stays', (tester) async {
      withSam();
      final answer = Completer<Connection>();
      when(api.nameConnection('c-sam', 'Sammy')).thenAnswer((_) => answer.future);
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingClientRename);
      await tester.pumpTimes();
      await tester.enterText(find.byKey(AppKeys.personNameField), 'Sammy');
      await tester.pump();
      await tester.tapByKey(AppKeys.personNameSave);
      await tester.pump();

      await tester.tap(find.text('Cancel'));
      await tester.pumpTimes();
      await tester.binding.handlePopRoute();
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.personNameField), findsOneWidget, reason: 'still saving');

      answer.complete(
        Connection(
          targetId: 'sam',
          role: .coach,
          domain: .fitness,
          status: .active,
          createdAt: DateTime.utc(2026, 11, 1),
          connectionId: 'c-sam',
          name: 'Sammy',
          namedByYou: true,
        ),
      );
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.personNameField), findsNothing);
      expect(find.byType(ClientPage), findsOneWidget);
    });

    testWidgets('a name that fails to save says so, and the dialog stays', (tester) async {
      withSam();
      when(api.nameConnection('c-sam', 'Sammy')).thenThrow(Exception('unavailable'));
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.coachingClientRename);
      await tester.pumpTimes();
      await tester.enterText(find.byKey(AppKeys.personNameField), 'Sammy');
      await tester.pump();
      await tester.tapByKey(AppKeys.personNameSave);
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.personNameField), findsOneWidget);
      expect(find.text('Something went wrong'), findsOneWidget);
    });

    testWidgets('two clients with no name at all are told apart by when they joined (#753)', (tester) async {
      account(coach: true);
      ClientSummary nameless(String id, DateTime since) {
        return ClientSummary(connectionId: id, studentId: id, status: 'active', acceptedAt: since, reasons: const []);
      }

      when(api.getClients(former: false, cursor: anyNamed('cursor'))).thenAnswer(
        (_) async => (
          items: [nameless('a', DateTime.utc(2026, 11, 1, 12)), nameless('b', DateTime.utc(2026, 11, 8, 12))],
          cursor: null,
        ),
      );
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});

      expect(find.text('Client since Nov 1, 2026'), findsOneWidget);
      expect(find.text('Client since Nov 8, 2026'), findsOneWidget);
    });

    testWidgets("a tab tapped again closes the pages open over it, as in the user's own space", (tester) async {
      withSam();
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();
      // two pages deep: the client, then one of their workouts
      await tester.tapByKey(AppKeys.coachingClientWorkout('w1'));
      await tester.pumpTimes();
      expect(find.byType(ClientPage), findsNothing, reason: 'the workout covers it');

      await tester.tapByKey(AppKeys.coachingClientsStack);
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.coachingClient('c-sam')), findsOneWidget, reason: 'the roster, in one tap');
      expect(find.byKey(AppKeys.coachingClientWorkout('w1')), findsNothing);

      // at its first page there is nothing to go back to
      await tester.tapByKey(AppKeys.coachingClientsStack);
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.coachingClient('c-sam')), findsOneWidget);

      // another tab's pages wait for it: only its own tab closes them
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingMeStack);
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingMeStack);
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingClientsStack);
      await tester.pumpTimes();
      expect(find.byType(ClientPage), findsOneWidget, reason: 'as left');
    });

    testWidgets('on a phone, a client opens over the roster: their week, their workouts and skips', (tester) async {
      withSam();
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});

      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      expect(find.byType(ClientPage), findsOneWidget);
      expect(find.text('Strength block · week 2 of 6'), findsOneWidget);
      expect(find.byKey(AppKeys.coachingClientWorkout('w1')), findsOneWidget);
      expect(find.text('Last set was a grind'), findsOneWidget);
      expect(find.byKey(AppKeys.coachingClientSkip), findsOneWidget);
      expect(find.text('Skipped a session'), findsOneWidget);
    });

    testWidgets("a client's page leads to the coach's own notes on them (#556)", (tester) async {
      withSam();
      when(db.getCoachNotes(any)).thenAnswer((_) async => []);
      when(api.getNotes(connectionId: anyNamed('connectionId'), cursor: anyNamed('cursor')))
          .thenAnswer((_) async => (notes: <CoachNote>[], cursor: null));
      when(db.replaceCoachNotes(any, any, keep: anyNamed('keep'))).thenAnswer((_) async {});
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, keyVault: MemoryKeyVault());

      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();
      expect(find.text('Only you can read them'), findsOneWidget);

      await tester.tapByKey(AppKeys.coachingClientNotes);
      await tester.pumpTimes();

      expect(find.byType(ClientNotesPage), findsOneWidget);
      expect(find.text('No notes yet'), findsOneWidget);
      verify(api.getNotes(connectionId: anyNamed('connectionId'), cursor: anyNamed('cursor'))).called(greaterThan(0));
    });

    final pepper = ClientSummary(connectionId: 'c-old', studentId: 'old', name: 'Pepper', status: 'severed');

    /// Sam coached, Pepper gone, and notes that read as none.
    void withPepper({List<ClientSummary>? current}) {
      withSam();
      if (current != null) {
        when(api.getClients(former: false, cursor: anyNamed('cursor')))
            .thenAnswer((_) async => (items: current, cursor: null));
      }
      when(api.getClients(former: true, cursor: anyNamed('cursor')))
          .thenAnswer((_) async => (items: [pepper], cursor: null));
      when(db.getCoachNotes(any)).thenAnswer((_) async => []);
      when(api.getNotes(connectionId: anyNamed('connectionId'), cursor: anyNamed('cursor')))
          .thenAnswer((_) async => (notes: <CoachNote>[], cursor: null));
      when(db.replaceCoachNotes(any, any, keep: anyNamed('keep'))).thenAnswer((_) async {});
    }

    Future<void> openFormer(WidgetTester tester) async {
      await tester.scrollUntilVisible(
        find.byKey(AppKeys.coachingFormerClients),
        200,
        scrollable: find.descendant(of: find.byType(ClientsPage), matching: find.byType(Scrollable)).first,
      );
      await tester.tapByKey(AppKeys.coachingFormerClients);
      await tester.pumpTimes();
    }

    testWidgets("a former client opens to the coach's notes on them, and nothing of their training", (tester) async {
      withPepper();
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, keyVault: MemoryKeyVault());
      await openFormer(tester);

      await tester.tapByKey(AppKeys.coachingClient('c-old'));
      await tester.pumpTimes();

      expect(find.byType(ClientPage), findsOneWidget);
      expect(find.byKey(AppKeys.coachingClientFormer), findsOneWidget);
      expect(find.byKey(AppKeys.coachingClientMessages), findsNothing, reason: 'no conversation to read back');
      expect(find.text('Workouts'), findsNothing);

      // pulled down: the notes and the conversation again, never their training
      await tester.fling(find.byType(ListView).last, const Offset(0, 400), 1000);
      await tester.pumpTimes();
      verifyNever(api.getClientWorkouts('old', cursor: anyNamed('cursor')));
      verifyNever(api.getClientSkips('old'));
      verifyNever(api.getClientPrograms('old'));

      await tester.tapByKey(AppKeys.coachingClientNotes);
      await tester.pumpTimes();

      expect(find.byType(ClientNotesPage), findsOneWidget);
      expect(find.text('Notes on Pepper'), findsOneWidget);
    });

    testWidgets('on a tablet a former client opens beside the roster, which stays as it was', (tester) async {
      withPepper();
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, keyVault: MemoryKeyVault(), wide: true);
      await openFormer(tester);

      await tester.tapByKey(AppKeys.coachingClient('c-old'));
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.coachingClientPane), findsOneWidget);
      expect(find.byKey(AppKeys.coachingClientFormer), findsOneWidget);
      final row = tester.widget<ListTile>(find.byKey(AppKeys.coachingClient('c-old')));
      expect(row.selected, isTrue, reason: 'Former clients stayed open, with Pepper picked');
      verifyNever(api.getClientWorkouts('old', cursor: anyNamed('cursor')));
    });

    testWidgets('a coach whose clients have all left still reaches them', (tester) async {
      withPepper(current: <ClientSummary>[]);
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, keyVault: MemoryKeyVault());

      expect(find.byKey(AppKeys.coachingFormerClients), findsOneWidget);
      await tester.tapByKey(AppKeys.coachingFormerClients);
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingClient('c-old'));
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.coachingClientFormer), findsOneWidget);
    });

    testWidgets('with nothing kept of a former client here, their name leads nowhere', (tester) async {
      withPepper();
      // no vault, as on the web, and no conversation
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      await openFormer(tester);

      final row = tester.widget<ListTile>(find.byKey(AppKeys.coachingClient('c-old')));
      expect(row.onTap, isNull);
      expect(row.trailing, isNull);
    });

    testWidgets('where keys have nowhere to be kept, as on the web, there are no notes to lead to', (tester) async {
      withSam();
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});

      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      expect(find.byType(ClientPage), findsOneWidget);
      expect(find.byKey(AppKeys.coachingClientNotes), findsNothing);
      verifyNever(api.getNotes(connectionId: anyNamed('connectionId'), cursor: anyNamed('cursor')));
    });

    testWidgets('a workout puts target beside done, saying what was lighter and skipped', (tester) async {
      withSam();
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});

      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingClientWorkout('w1'));
      await tester.pumpTimes();

      final squat = find.byKey(AppKeys.coachingReviewExercise(0));
      expect(find.text('Last set was a grind'), findsOneWidget);
      expect(find.descendant(of: squat, matching: find.text('Squat')), findsOneWidget);
      expect(find.descendant(of: squat, matching: find.text('Asked')), findsOneWidget);
      expect(find.descendant(of: squat, matching: find.text('Lighter')), findsOneWidget);
      expect(find.descendant(of: squat, matching: find.text('Skipped')), findsOneWidget);
      // the coach's own unit: these tests run in pounds
      expect(find.descendant(of: squat, matching: find.text('198.4 lbs x 5')), findsOneWidget);
    });

    testWidgets('a workout takes a cheer, shown at once, and gives it back (#580)', (tester) async {
      withSam();
      when(api.setReaction(any, any, kind: anyNamed('kind'), at: anyNamed('at'))).thenAnswer(
        (invocation) async => Reaction(
          id: 'r1',
          authorId: 'muffin',
          kind: 'cheer',
          targetType: .workout,
          targetId: 'w1',
          createdAt: DateTime.utc(2026, 11, 20),
        ),
      );
      when(api.removeReaction(any, any)).thenAnswer((_) async {});
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingClientWorkout('w1'));
      await tester.pumpTimes();
      verify(api.getReactions(ReactionTarget.workout, 'w1', limit: anyNamed('limit'))).called(1);
      final button = find.byKey(AppKeys.cheer('w1'));
      final before = tester.getRect(button);
      expect(find.byTooltip('Cheer'), findsOneWidget);

      await tester.tap(button);
      await tester.pumpTimes();

      verify(api.setReaction(ReactionTarget.workout, 'w1', kind: 'cheer', at: anyNamed('at'))).called(1);
      expect(find.byTooltip('Take back your cheer'), findsOneWidget);
      expect(tester.getRect(button), before, reason: 'cheered or not, nothing beside it moves');

      await tester.tap(button);
      await tester.pumpTimes();

      verify(api.removeReaction(ReactionTarget.workout, 'w1')).called(1);
      expect(find.byTooltip('Cheer'), findsOneWidget);
    });

    testWidgets('a cheer the server refuses is put back, and says so (#580)', (tester) async {
      withSam();
      when(api.setReaction(any, any, kind: anyNamed('kind'), at: anyNamed('at'))).thenThrow(StateError('refused'));
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingClientWorkout('w1'));
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.cheer('w1'));
      await tester.pumpTimes();

      expect(find.text("That didn't go through. Try again."), findsOneWidget);
      expect(find.byTooltip('Cheer'), findsOneWidget);
    });

    testWidgets('from a workout, a message about it, or about one set of it, in words the coach knows', (tester) async {
      withSam();
      final thread = Thread(id: 't-sam', connectionId: 'c-sam', otherId: 'sam', otherName: 'Sam');
      when(api.openThread('c-sam')).thenAnswer((_) async => thread);
      when(api.getThreads()).thenAnswer((_) async => [thread]);
      when(api.getThreadItems('t-sam', limit: anyNamed('limit')))
          .thenAnswer((_) async => (items: <ThreadItem>[], cursor: null));
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingClientWorkout('w1'));
      await tester.pumpTimes();
      final context = tester.element(find.byKey(AppKeys.coachingReview));
      final messages = Messages.of(context);

      // a set: a long press on its row, and the one thing the menu offers
      await tester.longPress(find.byKey(AppKeys.reviewSet('s1')));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.reviewSetMessage);
      await tester.pumpTimes();

      expect(find.byType(ThreadPage), findsOneWidget);
      expect(messages.about('c-sam'), const MessageSubject(.exerciseSet, 's1'));
      // a set by what was done in it, never its place: these tests run in pounds
      expect(find.text('About Squat, 220.5 lbs x 5'), findsOneWidget, reason: 'over the box, in words');

      await tester.pageBack();
      await tester.pumpTimes();
      // the whole workout: the page's own action
      await tester.tapByKey(AppKeys.reviewMessage);
      await tester.pumpTimes();

      expect(messages.about('c-sam'), const MessageSubject(.workout, 'w1'));
      final day = DateFormat.MMMEd('en').format(dayA.start.toLocal());
      expect(find.text('About Day A, $day'), findsOneWidget);
    });

    ThreadItem about(String id, String type, String subjectId) {
      return ThreadItem(
        id: id,
        threadId: 't-sam',
        senderId: 'sam',
        kind: 'message',
        subjectType: type,
        subjectId: subjectId,
        content: 'm1.session.ciphertext',
        commitment: 'c',
        tag: 't',
        tagKey: 'k',
        at: DateTime.utc(2026, 11, 8, 9),
        createdAt: DateTime.utc(2026, 11, 8, 9),
        cursor: 'c-$id',
      );
    }

    /// Sam coached, and a conversation holding [items].
    void withThread(List<ThreadItem> items) {
      withSam();
      final thread = Thread(id: 't-sam', connectionId: 'c-sam', otherId: 'sam', otherName: 'Sam');
      when(api.openThread('c-sam')).thenAnswer((_) async => thread);
      when(api.getThreads()).thenAnswer((_) async => [thread]);
      when(api.getThreadItems('t-sam', limit: anyNamed('limit'))).thenAnswer((_) async => (items: items, cursor: null));
      // the device's own copy, kept as the store would keep it
      final stored = <String, StoredItem>{};
      when(db.getThreads(any)).thenAnswer((_) async => []);
      when(db.storeThreads(any, any)).thenAnswer((_) async {});
      when(db.storeThread(any, any)).thenAnswer((_) async {});
      when(db.storeThreadItems(any, any)).thenAnswer((invocation) async {
        for (final each in invocation.positionalArguments[1] as Iterable<StoredItem>) {
          stored[each.item.id] = each;
        }
      });
      when(db.getThreadItems(any, any)).thenAnswer(
        (_) async => stored.values.toList()..sort((a, b) => (a.position ?? 1 << 30).compareTo(b.position ?? 1 << 30)),
      );
    }

    for (final wide in [false, true]) {
      testWidgets('a conversation deleted closes, and is gone from the inbox (wide: $wide)', (tester) async {
        withThread([about('i1', 'workout', 'w1')]);
        var cleared = false;
        Thread thread() => Thread(
          id: 't-sam',
          connectionId: 'c-sam',
          otherId: 'sam',
          otherName: 'Sam',
          lastAt: cleared ? null : DateTime.utc(2026, 11, 8, 9),
          clearedAt: cleared ? DateTime.utc(2026, 11, 9) : null,
          clearedBy: cleared ? 'muffin' : null,
        );
        when(api.getThreads()).thenAnswer((_) async => [thread()]);
        when(api.clearThread('t-sam')).thenAnswer((_) async => cleared = true);
        await pump(
          tester,
          {'feature-coachPeople': 'on', 'coachingSpace': true},
          keyVault: MemoryKeyVault(),
          wide: wide,
        );
        await tester.tapByKey(AppKeys.coachingMessagesStack);
        await tester.pumpTimes();
        await tester.tapByKey(AppKeys.inboxThread('t-sam'));
        await tester.pumpTimes();
        // a page of its own on a phone, beside the list on a tablet
        expect(find.byType(ThreadPage), wide ? findsNothing : findsOneWidget);
        expect(find.byType(ThreadView), findsOneWidget);

        await tester.tapByKey(AppKeys.threadMenu);
        await tester.pumpTimes();
        await tester.tapByKey(AppKeys.threadDelete);
        await tester.pumpTimes();
        await tester.tapByKey(AppKeys.threadDeleteConfirm);
        await tester.pumpTimes();

        expect(find.byType(ThreadView), findsNothing, reason: 'nothing left to stay on');
        expect(find.byKey(AppKeys.inboxThread('t-sam')), findsNothing, reason: 'until someone writes in it again');
        expect(find.text('No messages yet'), findsOneWidget);
      });
    }

    testWidgets('the inbox lists a conversation never written in, and not one a deletion emptied', (tester) async {
      withThread([]);
      Thread thread(String id, {DateTime? clearedAt}) => Thread(
        id: 't-$id',
        connectionId: 'c-$id',
        otherId: id,
        otherName: id,
        clearedAt: clearedAt,
        clearedBy: clearedAt == null ? null : id,
      );
      when(api.getThreads())
          .thenAnswer((_) async => [thread('sam'), thread('pip', clearedAt: DateTime.utc(2026, 11, 9))]);
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, keyVault: MemoryKeyVault());
      await tester.tapByKey(AppKeys.coachingMessagesStack);
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.inboxThread('t-sam')), findsOneWidget, reason: 'where the first message is written');
      expect(find.byKey(AppKeys.inboxThread('t-pip')), findsNothing);
    });

    testWidgets("opened straight from Messages, a client's subjects are read, a workout further back by itself", (
      tester,
    ) async {
      withThread([about('i1', 'workout', 'w1'), about('i2', 'workout', 'w9')]);
      final older = Workout.fromJson({
        'id': 'w9',
        'name': 'Day B',
        'start': '2026-10-01T19:05:00Z',
        'end': '2026-10-01T20:05:00Z',
        'exercises': <Object>[],
      });
      when(api.getTargetWorkout(requesterId: anyNamed('requesterId'), targetUserId: 'sam', workoutId: 'w9'))
          .thenAnswer((_) async => older);
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, keyVault: MemoryKeyVault());
      await tester.tapByKey(AppKeys.coachingMessagesStack);
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.inboxThread('t-sam'));
      await tester.pumpTimes();

      final day = DateFormat.MMMEd('en');
      expect(find.text('About Day A, ${day.format(dayA.start.toLocal())}'), findsOneWidget);
      expect(find.text('About Day B, ${day.format(older.start.toLocal())}'), findsOneWidget);
    });

    testWidgets("a workout opened from the conversation's subject sends its message back there, not over it", (
      tester,
    ) async {
      withThread([about('i1', 'workout', 'w1')]);
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, keyVault: MemoryKeyVault());
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingClientMessages);
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.messageSubject);
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.coachingReview), findsOneWidget);
      await tester.tapByKey(AppKeys.reviewMessage);
      await tester.pumpTimes();

      expect(find.byType(ThreadPage), findsOneWidget, reason: 'the same conversation, not a second over it');
      expect(find.byKey(AppKeys.coachingReview), findsNothing);
      expect(find.byKey(AppKeys.messageAbout), findsOneWidget);
    });

    testWidgets('someone no longer coached: their workout offers no message, by action or by set', (tester) async {
      withSam();
      when(api.getClients(former: false, cursor: anyNamed('cursor'))).thenAnswer(
        (_) async => (
          items: [ClientSummary(connectionId: 'c-sam', studentId: 'sam', name: 'Sam', status: 'severed')],
          cursor: null,
        ),
      );
      when(api.getTargetWorkout(requesterId: anyNamed('requesterId'), targetUserId: 'sam', workoutId: 'w1'))
          .thenAnswer((_) async => dayA);
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      GoRouter.of(tester.element(find.byType(Navigator).first)).push('/coaching/clients/c-sam/workouts/w1');
      await tester.pumpTimes();

      expect(find.text('Squat'), findsOneWidget, reason: 'their workout is open');
      expect(find.byKey(AppKeys.reviewMessage), findsNothing);
      await tester.longPress(find.byKey(AppKeys.reviewSet('s1')));
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.reviewSetMessage), findsNothing);
    });

    testWidgets('a workout with no plan lists what was done and compares nothing', (tester) async {
      withSam();
      when(api.getClientWorkoutPlan('sam', 'w1')).thenAnswer((_) async => null);
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});

      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingClientWorkout('w1'));
      await tester.pumpTimes();

      expect(find.text('Not from a program: nothing to compare with'), findsOneWidget);
      expect(find.text('Asked'), findsNothing);
      expect(find.text('Lighter'), findsNothing);
    });

    testWidgets('on a wide page, a client opens beside the roster, and closes back to the table', (tester) async {
      withSam();
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, wide: true);
      expect(find.text('Last 7 days'), findsOneWidget);

      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      expect(find.byType(ClientPage), findsNothing, reason: 'beside, not over');
      expect(find.byKey(AppKeys.coachingClientPane), findsOneWidget);
      expect(find.byKey(AppKeys.coachingClientWorkout('w1')), findsOneWidget);
      expect(find.text('Last 7 days'), findsNothing, reason: 'the roster narrows to a list');

      await tester.tapByKey(AppKeys.coachingClientClose);
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.coachingClientPane), findsNothing);
      expect(find.text('Last 7 days'), findsOneWidget);
    });

    testWidgets('pinned: a client opened from the roster is one read of their record, and none of the roster (#784)', (
      tester,
    ) async {
      withSam();
      when(api.getClientRecord('sam')).thenAnswer(
        (_) async => (
          workouts: (items: [dayA], cursor: null),
          programs: <Program>[],
          skips: [TrainingSkip(at: DateTime.utc(2026, 11, 8, 9))],
        ),
      );
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      verify(api.getClients(former: false, cursor: anyNamed('cursor'))).called(1);

      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      expect(find.text('Day A'), findsWidgets);
      verify(api.getClientRecord('sam')).called(1);
      verifyNever(api.getClients(former: anyNamed('former'), cursor: anyNamed('cursor')));
      verifyNever(api.getClientWorkouts('sam', cursor: anyNamed('cursor')));
      verifyNever(api.getClientSkips('sam'));
      verifyNever(api.getClientPrograms('sam'));
    });

    testWidgets('beside the roster, another client opens in the same pane, read after the build', (tester) async {
      withSam();
      final pip = ClientSummary(connectionId: 'c-pip', studentId: 'pip', name: 'Pip', status: 'active');
      when(api.getClients(former: false, cursor: anyNamed('cursor')))
          .thenAnswer((_) async => (items: [sam, pip], cursor: null));
      when(api.getClientWorkouts('pip', cursor: anyNamed('cursor')))
          .thenAnswer((_) async => (items: <Workout>[], cursor: null));
      when(api.getClientSkips('pip')).thenAnswer((_) async => <TrainingSkip>[]);
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, wide: true);

      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingClient('c-pip'));
      await tester.pumpTimes();

      expect(tester.takeException(), isNull);
      verify(api.getClientWorkouts('pip', cursor: anyNamed('cursor'))).called(1);
      expect(find.text('Nothing logged yet'), findsOneWidget);
    });

    testWidgets(
      'on its side, a client opens with the conversation beside them, and a reply is about the workout (#693)',
      (
        tester,
      ) async {
        withSam();
        // a conversation to show first
        when(api.getThreads()).thenAnswer(
          (_) async => [
            Thread(
              id: 't-c-sam',
              connectionId: 'c-sam',
              otherId: 'sam',
              otherName: 'Sam',
              lastAt: DateTime.utc(2026, 11, 12, 8),
            ),
          ],
        );
        await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, size: const Size(1600, 1000));

        await tester.tapByKey(AppKeys.coachingClient('c-sam'));
        await tester.pumpTimes();

        final beside = find.byKey(AppKeys.coachingBeside);
        expect(beside, findsOneWidget);
        expect(find.descendant(of: beside, matching: find.byType(ThreadView)), findsOneWidget);
        expect(
          find.descendant(of: find.byKey(AppKeys.coachingClientPane), matching: find.byKey(AppKeys.coachingBeside)),
          findsNothing,
          reason: 'beside the client, not under them',
        );
        // the latest workout in full, target beside done
        final latest = find.byKey(AppKeys.coachingLatestWorkout);
        expect(find.descendant(of: latest, matching: find.text('Asked')), findsOneWidget);
        expect(find.descendant(of: latest, matching: find.text('Last set was a grind')), findsOneWidget);
        expect(
          find.byKey(AppKeys.coachingClientMessages),
          findsNothing,
          reason: 'the conversation is already beside them',
        );

        await tester.tapByKey(AppKeys.coachingBesideTab('program'));
        await tester.pumpTimes();
        expect(find.descendant(of: beside, matching: find.byType(ThreadView)), findsNothing);

        await tester.tapByKey(AppKeys.coachingReplyAbout);
        await tester.pumpTimes();
        expect(find.descendant(of: beside, matching: find.byType(ThreadView)), findsOneWidget);
        final messages = Messages.of(tester.element(beside));
        expect(messages.about('c-sam'), const MessageSubject(.workout, 'w1'));
      },
    );

    testWidgets('upright, what is beside the client is under them, and stays picked through a turn (#693)', (
      tester,
    ) async {
      withSam();
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, size: const Size(900, 1200));

      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();
      final beside = find.byKey(AppKeys.coachingBeside);
      expect(beside, findsOneWidget);
      // no conversation yet: none is opened on the server just by looking
      expect(find.descendant(of: beside, matching: find.byType(ThreadView)), findsNothing);
      verifyNever(api.openThread(any));
      final client = find.byKey(AppKeys.coachingClientPane);
      expect(tester.getTopLeft(beside).dx, lessThan(tester.getTopRight(client).dx), reason: 'under the client');
      expect(tester.getTopLeft(beside).dy, greaterThan(tester.getTopLeft(client).dy));

      await tester.tapByKey(AppKeys.coachingBesideTab('program'));
      await tester.pumpTimes();

      tester.view.physicalSize = const Size(1600, 1000);
      await tester.pumpTimes();

      expect(tester.takeException(), isNull);
      expect(find.byKey(AppKeys.coachingClientPane), findsOneWidget, reason: 'the same client');
      expect(
        find.descendant(of: beside, matching: find.byType(ThreadView)),
        findsNothing,
        reason: 'still Program',
      );
      expect(
        tester.getTopLeft(beside).dx,
        greaterThanOrEqualTo(tester.getTopRight(client).dx),
        reason: 'beside them now',
      );
    });

    testWidgets('a workout in Activity opens target beside done', (tester) async {
      withSam();
      when(api.getCoachFeed(cursor: anyNamed('cursor'))).thenAnswer(
        (_) async => (
          items: [
            CoachFeedItem(kind: 'workout', id: 'w1', studentId: 'sam', name: 'Sam', at: dayA.start, title: 'Day A'),
          ],
          cursor: null,
        ),
      );
      when(
        api.getTargetWorkout(requesterId: anyNamed('requesterId'), targetUserId: 'sam', workoutId: 'w1'),
      ).thenAnswer((_) async => dayA);
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});

      await tester.tapByKey(AppKeys.coachingActivityView);
      await tester.pumpTimes();
      await tester.tap(find.text('Sam finished Day A'));
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.coachingReview), findsOneWidget);
      expect(find.text('Lighter'), findsOneWidget);
    });
  });

  /// The coach's own templates, as on their Workout tab, for start-up to read.
  void withTemplates(List<Template> own) {
    when(cdn.getSampleTemplates()).thenAnswer((_) async => <Template>[]);
    // the samples are the rows of no user
    when(db.getTemplates(any)).thenAnswer(
      (invocation) async => [if (invocation.positionalArguments.single != null) ...own],
    );
    when(api.getTemplates()).thenAnswer((_) async => null);
  }

  /// Push, a template of the coach's own: [exercise] for two sets of eight
  /// at 60, with a note. [beside] are their other templates.
  Template withTemplate(Exercise exercise, {List<Template> beside = const []}) {
    final push = Template.empty(id: 't-push', order: 0)..name = 'Push';
    final lift = push.add(exercise)..note = 'pause at the bottom';
    lift
      ..first.setMeasurements(weight: 60, reps: 8)
      ..add(lift.first.copy());
    withTemplates([push, ...beside]);
    return push;
  }

  /// Someday, a template named and not yet written: nothing in it to copy.
  Template someday() => Template.empty(id: 't-someday', order: 1)..name = 'Someday';

  /// Reads the coach's templates, as start-up does once the catalog is in:
  /// this harness never reads the catalog by itself, so nothing after it runs.
  Future<void> readTemplates(WidgetTester tester) async {
    await Templates.of(tester.element(find.byType(MaterialApp))).init();
    await tester.pumpTimes();
  }

  /// Every id a template is made of: its own, its exercises' and their sets'.
  Set<String> idsOf(Map template) {
    return {
      template['id'] as String,
      for (final exercise in (template['exercises'] as List).cast<Map>()) ...[
        exercise['id'] as String,
        for (final set in (exercise['sets'] as List).cast<Map>()) set['id'] as String,
      ],
    };
  }

  testWidgets(
    "#940w1-18 #940w2-15 a push's way into Coaching asks before a template being changed goes; to Body, it needn't",
    (
      tester,
    ) async {
      account(coach: true);
      withTemplate(Exercise(name: 'Bench Press', category: .barbell, target: .chest));
      await pump(tester, {'feature-coachPeople': 'on'}, wide: true);
      await readTemplates(tester);
      await tester.tapByKey(AppKeys.workoutStack);
      await tester.pumpTimes();
      final card = find.ancestor(of: find.text('Push'), matching: find.byType(Card)).first;
      await tester.tap(find.descendant(of: card, matching: find.byIcon(Icons.more_horiz)));
      await tester.pumpTimes();
      await tester.tap(find.text('Edit'));
      await tester.pumpTimes();
      final l = L.of(tester.element(find.byType(TemplateEditor)));
      await tester.enterText(find.byType(AppBarTextField), 'Push, heavier');
      await tester.pumpTimes();
      final router = HeartRouter.of(tester.element(find.byType(TemplateEditor)));
      // into Coaching: the user's own space goes off the screen, and is asked
      // about
      router.goToCoachingClient('c-sam');
      await tester.pumpTimes();
      expect(find.text(l.changesWillBeLost), findsOneWidget);
      await tester.tap(find.text(l.stayHere));
      await tester.pumpTimes();
      expect(find.byType(TemplateEditor), findsOneWidget);
      // #940w2-15: within it, to Body, the template's tab stays alive: nothing
      // to ask, and the template is still there when its tab comes back
      router.goToBody();
      await tester.pumpTimes();
      expect(find.text(l.changesWillBeLost), findsNothing);
      expect(find.byType(TemplateEditor, skipOffstage: false), findsOneWidget);
    },
  );

  testWidgets("#940w3-15 a push's way onto the tab a template is being changed on asks before it goes", (
    tester,
  ) async {
    account(coach: true);
    withTemplate(Exercise(name: 'Bench Press', category: .barbell, target: .chest));
    await pump(tester, {'feature-coachPeople': 'on'}, wide: true);
    await readTemplates(tester);
    await tester.tapByKey(AppKeys.workoutStack);
    await tester.pumpTimes();
    final card = find.ancestor(of: find.text('Push'), matching: find.byType(Card)).first;
    await tester.tap(find.descendant(of: card, matching: find.byIcon(Icons.more_horiz)));
    await tester.pumpTimes();
    await tester.tap(find.text('Edit'));
    await tester.pumpTimes();
    final l = L.of(tester.element(find.byType(TemplateEditor)));
    await tester.enterText(find.byType(AppBarTextField), 'Push, heavier');
    await tester.pumpTimes();
    final router = HeartRouter.of(tester.element(find.byType(TemplateEditor)));
    // a program opens on the Workout tab, in place of what is open there
    var gone = 0;
    router.goToProgram('p-1', gone: () => gone++);
    await tester.pumpTimes();
    expect(find.text(l.changesWillBeLost), findsOneWidget);
    await tester.tap(find.text(l.stayHere));
    await tester.pumpTimes();
    expect(find.byType(TemplateEditor), findsOneWidget);
    // #940w6-18: stayed, so nothing says the link opened
    expect(gone, 0);
  });

  testWidgets("#940w2-16 a push's way to Coaching's messages asks before a template being changed goes", (
    tester,
  ) async {
    account(coach: true);
    withTemplate(Exercise(name: 'Bench Press', category: .barbell, target: .chest));
    await pump(tester, {'feature-coachPeople': 'on'}, wide: true);
    await readTemplates(tester);
    await tester.tapByKey(AppKeys.workoutStack);
    await tester.pumpTimes();
    final card = find.ancestor(of: find.text('Push'), matching: find.byType(Card)).first;
    await tester.tap(find.descendant(of: card, matching: find.byIcon(Icons.more_horiz)));
    await tester.pumpTimes();
    await tester.tap(find.text('Edit'));
    await tester.pumpTimes();
    final l = L.of(tester.element(find.byType(TemplateEditor)));
    await tester.enterText(find.byType(AppBarTextField), 'Push, heavier');
    await tester.pumpTimes();
    final router = HeartRouter.of(tester.element(find.byType(TemplateEditor)));
    router.goToCoachingMessages();
    await tester.pumpTimes();
    expect(find.text(l.changesWillBeLost), findsOneWidget);
  });

  testWidgets("the own rail's Coaching asks before a template being changed goes (#812)", (tester) async {
    account(coach: true);
    withTemplate(Exercise(name: 'Bench Press', category: .barbell, target: .chest));
    await pump(tester, {'feature-coachPeople': 'on'}, wide: true);
    await readTemplates(tester);
    await tester.tapByKey(AppKeys.workoutStack);
    await tester.pumpTimes();
    final card = find.ancestor(of: find.text('Push'), matching: find.byType(Card)).first;
    await tester.tap(find.descendant(of: card, matching: find.byIcon(Icons.more_horiz)));
    await tester.pumpTimes();
    await tester.tap(find.text('Edit'));
    await tester.pumpTimes();
    final l = L.of(tester.element(find.byType(TemplateEditor)));

    await tester.enterText(find.byType(AppBarTextField), 'Push, heavier');
    await tester.pumpTimes();
    await tester.tapByKey(AppKeys.coachingButton);
    await tester.pumpTimes();
    expect(find.text(l.changesWillBeLost), findsOneWidget);
    await tester.tap(find.text(l.stayHere));
    await tester.pumpTimes();
    expect(find.byType(TemplateEditor), findsOneWidget);
    expect(find.byType(ClientsPage), findsNothing);

    await tester.tapByKey(AppKeys.coachingButton);
    await tester.pumpTimes();
    await tester.tap(find.text(l.quitPage));
    await tester.pumpTimes();
    expect(find.byType(ClientsPage), findsOneWidget);
  });

  group("a client's copy, edited by both (#558)", () {
    final bench = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
    final sam = ClientSummary(
      connectionId: 'c-sam',
      studentId: 'sam',
      name: 'Sam',
      status: 'active',
      programId: 'p1',
      programName: 'Strength block',
      programWeek: 2,
      programWeeks: 4,
    );
    CoachProgramView copy({
      int sessionRevision = 0,
      List<Object> exercises = const [],
      Map<String, Object> planning = const {},
    }) {
      return CoachProgramView.fromJson({
        'program': {
          'id': 'p1',
          'name': 'Strength block',
          'perWeek': 2,
          'weeks': 4,
          'sessions': ['s1'],
          'revision': 0,
          'sessionRevisions': {'s1': sessionRevision},
        },
        'sessions': [
          {'id': 's1', 'name': 'Day A', 'order': 0, 'programId': 'p1', 'exercises': exercises},
        ],
        'position': {'week': 2},
        ...planning,
      });
    }

    void withCopy({ClientSummary? client, CoachProgramView? view}) {
      account(coach: true);
      when(api.getClients(former: false, cursor: anyNamed('cursor')))
          .thenAnswer((_) async => (items: [client ?? sam], cursor: null));
      when(api.getClientWorkouts('sam', cursor: anyNamed('cursor')))
          .thenAnswer((_) async => (items: <Workout>[], cursor: null));
      when(api.getClientSkips('sam')).thenAnswer((_) async => <TrainingSkip>[]);
      when(api.getClientProgram('sam', 'p1')).thenAnswer((_) async => view ?? copy());
      when(api.getClientPrograms('sam')).thenAnswer((_) async => [copy().program]);
      when(api.getClientProgramChanges('sam', 'p1', since: anyNamed('since'))).thenAnswer(
        (_) async => [
          ProgramChange(
            id: 'ch1',
            programId: 'p1',
            sessionId: 's1',
            actorId: 'sam',
            kind: 'edit',
            revision: 1,
            before: const {'name': 'Day A'},
            after: const {'name': 'Day A'},
            at: DateTime.utc(2026, 11, 9, 18),
          ),
          ProgramChange(
            id: 'ch2',
            programId: 'p1',
            actorId: 'coach',
            kind: 'edit',
            revision: 1,
            stale: true,
            at: DateTime.utc(2026, 11, 10, 18),
          ),
        ],
      );
    }

    /// Opens Sam's page and starts a log from Day A, up to the editor.
    Future<WorkoutEditor> logDayA(WidgetTester tester) async {
      // wide: the times dialog's wheels overflow a phone under the test font
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, wide: true);
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      await tester.ensureVisible(find.byKey(AppKeys.coachingLogFor));
      await tester.tapByKey(AppKeys.coachingLogFor);
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.coachingLogBlank), findsOneWidget, reason: 'or something not in the program');
      await tester.tapByKey(AppKeys.coachingLogSession('s1'));
      await tester.pumpTimes();
      expect(find.text('When was it?'), findsOneWidget);
      await tester.tap(find.text('Next'));
      await tester.pumpTimes();
      return tester.widget<WorkoutEditor>(find.byType(WorkoutEditor));
    }

    testWidgets('a session they trained together is logged as theirs, from their program (#560)', (tester) async {
      withCopy();
      when(api.logClientWorkout('sam', any)).thenAnswer(
        (invocation) async => Workout.fromJson({
          ...(invocation.positionalArguments.last as Workout).toMap(),
          'loggedBy': 'muffin',
          'loggedByName': 'Muffin',
        }),
      );

      final editor = await logDayA(tester);

      expect(find.text('Logging for Sam'), findsOneWidget);
      expect((editor.copy.name, editor.copy.templateId, editor.copy.programId), ('Day A', 's1', 'p1'));
      // the exercise's page and pinned notes are the coach's own
      final detail = tester.widget<WorkoutDetail>(find.byType(WorkoutDetail));
      expect((detail.onTapExercise, detail.pinsNotes), (null, false));
      // and so is last time: no column of it, not one left empty (#591)
      detail.onAddExercises([bench]);
      await tester.pumpTimes();
      expect(find.byKey(WorkoutDetailKeys.fillFor(bench.id, 'weight')), findsOneWidget, reason: 'the set table is up');
      expect(find.text('Previous'), findsNothing);

      await editor.logTo!(tester.element(find.byType(WorkoutEditor)), editor.copy);
      await tester.pumpTimes();

      verify(api.logClientWorkout('sam', editor.copy)).called(1);
      expect(find.text('Logged for Sam'), findsOneWidget);
    });

    testWidgets('Your training asks before a log with something entered goes, and declined, it stays (#812)', (
      tester,
    ) async {
      withCopy();
      final editor = await logDayA(tester);
      final l = L.of(tester.element(find.byType(WorkoutEditor)));

      tester.widget<WorkoutDetail>(find.byType(WorkoutDetail)).onAddExercises([bench]);
      await tester.pumpTimes();
      await tester.enterText(find.byKey(WorkoutDetailKeys.repsFor(bench.id, 1)), '7');
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.coachingYourTraining);
      await tester.pumpTimes();
      expect(find.text(l.changesWillBeLost), findsOneWidget);
      await tester.tap(find.text(l.stayHere));
      await tester.pumpTimes();
      expect(find.byType(WorkoutEditor), findsOneWidget);
      expect(find.byType(ProfilePage), findsNothing);
      expect(editor.copy.expand((exercise) => exercise).first.reps, 7, reason: 'the log as it was');

      await tester.tapByKey(AppKeys.coachingYourTraining);
      await tester.pumpTimes();
      await tester.tap(find.text(l.quitPage));
      await tester.pumpTimes();
      expect(find.byType(ProfilePage), findsOneWidget);
    });

    testWidgets("the session starts at the client's targets, and its plan goes with it (heart-api#439)", (
      tester,
    ) async {
      withCopy(
        view: copy(
          exercises: [
            {
              'id': 'te1',
              'exercise': {'id': bench.id, 'name': bench.name, 'category': 'Barbell', 'target': 'Chest'},
              'sets': [
                {
                  'id': 'set-1',
                  'set_type': 'normal',
                  'target': {
                    'share': 0.7,
                    'reps': {'min': 5, 'max': 5},
                  },
                },
              ],
            },
          ],
          planning: {
            // where a history of nothing folds to, so it can be planned from
            'position': {'week': 1, 'next': 's1'},
            'bases': [
              ProgramBase(
                id: 'b1',
                programId: 'p1',
                exerciseId: bench.id,
                value: 100,
                at: DateTime.utc(2026, 11),
              ).toMap(),
            ],
          },
        ),
      );
      when(api.logClientWorkout('sam', any)).thenAnswer(
        (invocation) async => invocation.positionalArguments.last as Workout,
      );

      final editor = await logDayA(tester);

      final set = editor.copy.single.single;
      // 70% of Sam's 100 kg is 154 lb: 155 on the coach's plates, which count
      // in pounds here
      expect(set.target?[TargetMeasure.weight]?.min, closeTo(155.asKilograms, 0.001));
      set
        ..setMeasurements(weight: 70, reps: 5)
        ..isCompleted = true;
      await editor.logTo!(tester.element(find.byType(WorkoutEditor)), editor.copy);
      await tester.pumpTimes();

      final plan = verify(api.saveClientWorkoutPlan('sam', editor.copy.id, captureAny)).captured.single as WorkoutPlan;
      final planned = ((plan.plan['exercises'] as List).single as Map)['sets'] as List;
      expect((planned.single as Map)['setId'], set.id);
      expect(find.text('Logged for Sam'), findsOneWidget);
    });

    testWidgets('a refusal says why and offers nothing; a failure that may pass offers Retry (#560)', (tester) async {
      withCopy();
      when(api.logClientWorkout('sam', any))
          .thenThrow(const ServerRefusal(status: 400, code: 'forbidden', method: 'POST', route: '/v1/test'));

      final editor = await logDayA(tester);
      final context = tester.element(find.byType(WorkoutEditor));
      await editor.logTo!(context, editor.copy);
      await tester.pumpTimes();

      expect(find.text("Couldn't log it: Sam is no longer your client"), findsOneWidget);
      expect(find.text('Retry'), findsNothing);

      when(api.logClientWorkout('sam', any)).thenThrow(Exception('unavailable'));
      ScaffoldMessenger.of(context).removeCurrentSnackBar();
      await editor.logTo!(context, editor.copy);
      await tester.pumpTimes();

      expect(find.text("Couldn't log it for Sam"), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);

      // as long as an Undo, to be reached (#953)
      await tester.pump(actionSnackDuration - const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('Retry'), findsOneWidget, reason: 'still up a second before its time');
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('Retry'), findsNothing);
    });

    testWidgets('a second tap while the first is starting starts nothing, and where they are is read afresh', (
      tester,
    ) async {
      withCopy();
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, wide: true);
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();
      clearInteractions(api);

      await tester.ensureVisible(find.byKey(AppKeys.coachingLogFor));
      // both before a frame: the second reaches the button as it was
      final button = tester.widget<IconButton>(find.byKey(AppKeys.coachingLogFor));
      button.onPressed!();
      button.onPressed!();
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget, reason: 'the icon, while it reads');
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.coachingLogBlank), findsOneWidget, reason: 'one menu');
      verify(api.getClientProgram('sam', 'p1')).called(1);
    });

    testWidgets('a former client has no log', (tester) async {
      withCopy(
        client: ClientSummary(connectionId: 'c-sam', studentId: 'sam', name: 'Sam', status: 'severed', programId: 'p1'),
      );
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, wide: true);
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.coachingClientFormer), findsOneWidget, reason: 'their page is open');
      expect(find.byKey(AppKeys.coachingLogFor), findsNothing);
    });

    testWidgets('a log nothing was entered in is no question (#812)', (tester) async {
      withCopy();
      await logDayA(tester);
      await tester.tapByKey(AppKeys.coachingYourTraining);
      await tester.pumpTimes();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(ProfilePage), findsOneWidget);
    });

    Future<void> openCopy(WidgetTester tester, {bool wide = false}) async {
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, wide: wide);
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingClientProgram);
      await tester.pumpTimes();
    }

    testWidgets('their page says the program once, and what the coach does is glyphs in its bar', (tester) async {
      withCopy();
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      // on the card alone, not over it too, and the week as its bar
      final page = find.byType(ClientPage);
      expect(find.descendant(of: page, matching: find.text('Strength block')), findsOneWidget);
      expect(find.descendant(of: page, matching: find.textContaining('week 2')), findsNothing);
      final weeks = tester.widget<ProgramWeeksBar>(find.descendant(of: page, matching: find.byType(ProgramWeeksBar)));
      expect((weeks.week, weeks.weeks), (2, 4));
      for (final key in [AppKeys.coachingClientMessages, AppKeys.coachingLogFor, AppKeys.coachingClientRename]) {
        final button = find.descendant(of: find.byType(AppBar), matching: find.byKey(key));
        expect(tester.widget(button), isA<IconButton>().having((it) => it.tooltip, 'tooltip', isNotEmpty));
      }
      expect(find.byTooltip('Log a workout'), findsOneWidget);
      // named under the bar, with room for all of the name
      expect(find.descendant(of: find.byType(AppBar), matching: find.text('Sam')), findsNothing);
      expect(find.descendant(of: find.byType(ClientPage), matching: find.text('Sam')), findsOneWidget);

      // the log starts from the bar as it does from the pane
      await tester.tapByKey(AppKeys.coachingLogFor);
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.coachingLogSession('s1')), findsOneWidget);
    });

    testWidgets('a program with no length says its week in words, and a paused client beside it', (tester) async {
      withCopy(
        client: ClientSummary(
          connectionId: 'c-sam',
          studentId: 'sam',
          name: 'Sam',
          status: 'paused',
          programId: 'p1',
          programName: 'Strength block',
          programWeek: 7,
        ),
      );
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      final card = find.byKey(AppKeys.coachingClientProgram);
      expect(find.descendant(of: card, matching: find.text('Week 7 · Paused')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.byType(ProgramWeeksBar)), findsNothing);
    });

    testWidgets('in the tablet pane the glyphs are in the header, and the name is theirs to change there', (
      tester,
    ) async {
      withCopy();
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, wide: true);
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      final pane = find.byKey(AppKeys.coachingClientPane);
      await tester.tap(find.descendant(of: pane, matching: find.byKey(AppKeys.coachingClientRename)));
      await tester.pumpTimes();
      expect(find.byType(TextField), findsWidgets, reason: 'the name, to change');
    });

    testWidgets('from their page: the sessions, and what changed, newest first, by whom', (tester) async {
      withCopy();
      await openCopy(tester);

      expect(find.byType(ClientProgramPage), findsOneWidget);
      expect(find.byKey(AppKeys.coachingCopySession('s1')), findsOneWidget);
      expect(find.text('Strength block · week 2 of 4'), findsOneWidget);
      expect(find.text('Sam changed Day A'), findsOneWidget);
      expect(find.text("You changed the program's details"), findsOneWidget);
      expect(find.textContaining('from an older version of the app'), findsOneWidget);
    });

    testWidgets('a copy sent and not started yet is on their page too, waiting', (tester) async {
      withCopy();
      when(api.getClientPrograms('sam')).thenAnswer(
        (_) async => [
          copy().program,
          Program.fromJson({
            ...Program(id: 'p2', name: 'Peaking', perWeek: 3, weeks: 3).toMap(),
            'waitingSince': '2026-11-11T10:00:00.000Z',
          }),
        ],
      );
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.coachingClientProgram), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(AppKeys.coachingClientCopy('p2')),
          matching: find.text('Waiting for them to start it'),
        ),
        findsOneWidget,
      );
    });

    testWidgets("a session of their copy is theirs: no Previous of the coach's own last sets (#591)", (tester) async {
      withCopy();
      await openCopy(tester);

      await tester.tapByKey(AppKeys.coachingCopySession('s1'));
      await tester.pumpTimes();
      expect(find.byType(TemplateEditor), findsOneWidget);
      tester.widget<WorkoutDetail>(find.byType(WorkoutDetail)).onAddExercises([bench]);
      await tester.pumpTimes();

      final weight = find.byKey(WorkoutDetailKeys.fillFor(bench.id, 'weight'));
      expect(weight, findsOneWidget, reason: 'the set table is up');
      expect(find.text('Previous'), findsNothing);
      // its share of the row kept, not handed out: kg is a fifth of what the
      // set number and the tick leave, as on one's own (padding 8 a side)
      final row = tester.getSize(find.byType(WorkoutDetail)).width - 16 - 44 - 32;
      expect(tester.getSize(weight).width, moreOrLessEquals(row / 5));
    });

    testWidgets('the tab tapped again asks before a session with changes goes, and stops there', (tester) async {
      withCopy();
      await openCopy(tester);
      await tester.tapByKey(AppKeys.coachingCopySession('s1'));
      await tester.pumpTimes();
      tester.widget<WorkoutDetail>(find.byType(WorkoutDetail)).onAddExercises([bench]);
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.coachingClientsStack);
      await tester.pumpTimes();
      // the editor's own question, and nothing under it gone meanwhile
      expect(find.byType(TemplateEditor), findsOneWidget);
      expect(find.byType(AlertDialog), findsOneWidget);
    });

    // #812: the ways out that stay on screen over every page ask what the
    // back button asks, and go nowhere until answered
    testWidgets('Your training asks before a session with changes goes, and declined, it stays', (tester) async {
      withCopy();
      // wide: the way out is at the foot of the rail, over every page
      await openCopy(tester, wide: true);
      await tester.tapByKey(AppKeys.coachingCopySession('s1'));
      await tester.pumpTimes();
      final l = L.of(tester.element(find.byType(TemplateEditor)));
      tester.widget<WorkoutDetail>(find.byType(WorkoutDetail)).onAddExercises([bench]);
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.coachingYourTraining);
      await tester.pumpTimes();
      expect(find.text(l.changesWillBeLost), findsOneWidget);
      expect(find.byType(ProfilePage), findsNothing);

      await tester.tap(find.text(l.stayHere));
      await tester.pumpTimes();
      expect(find.byType(TemplateEditor), findsOneWidget);
      expect(tester.widget<TemplateEditor>(find.byType(TemplateEditor)).drafts.editable, isNotEmpty);
      expect(find.byType(ProfilePage), findsNothing);

      await tester.tapByKey(AppKeys.coachingYourTraining);
      await tester.pumpTimes();
      await tester.tap(find.text(l.quitPage));
      await tester.pumpTimes();
      expect(find.byType(ProfilePage), findsOneWidget);
      expect(
        ClientPrograms.of(tester.element(find.byType(ProfilePage))).editable,
        isNull,
        reason: 'the draft went with it',
      );
    });

    /// A session of Sam's with one exercise in it already: Day A, a bench.
    CoachProgramView written() {
      return copy(
        exercises: [
          {
            'id': 'te1',
            'exercise': {'id': bench.id, 'name': bench.name, 'category': 'Barbell', 'target': 'Chest'},
            'sets': [
              {'id': 'set-1', 'set_type': 'normal'},
            ],
          },
        ],
      );
    }

    testWidgets('a session only looked at is no question: nothing would be lost (#812)', (tester) async {
      withCopy(view: written());
      await openCopy(tester, wide: true);
      await tester.tapByKey(AppKeys.coachingCopySession('s1'));
      await tester.pumpTimes();
      expect(tester.widget<TemplateEditor>(find.byType(TemplateEditor)).drafts.editable, isNotEmpty);

      await tester.tapByKey(AppKeys.coachingYourTraining);
      await tester.pumpTimes();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(ProfilePage), findsOneWidget);
    });

    testWidgets('asked from another tab, the question is over the page it is about (#812)', (tester) async {
      withCopy();
      await openCopy(tester, wide: true);
      await tester.tapByKey(AppKeys.coachingCopySession('s1'));
      await tester.pumpTimes();
      final l = L.of(tester.element(find.byType(TemplateEditor)));
      tester.widget<WorkoutDetail>(find.byType(WorkoutDetail)).onAddExercises([bench]);
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.coachingMessagesStack);
      await tester.pumpTimes();
      expect(find.byType(TemplateEditor), findsNothing, reason: 'on a tab that is not showing');

      await tester.tapByKey(AppKeys.coachingYourTraining);
      await tester.pumpTimes();
      expect(find.text(l.changesWillBeLost), findsOneWidget);
      expect(find.byType(TemplateEditor), findsOneWidget, reason: 'its tab came forward');
      await tester.tap(find.text(l.stayHere));
      await tester.pumpTimes();
      expect(find.byType(TemplateEditor), findsOneWidget);
      expect(find.byType(ProfilePage), findsNothing);
    });

    testWidgets('two sessions being written: one kept keeps both, whatever was said of the first (#812)', (
      tester,
    ) async {
      withCopy();
      const libraryId = '01a1b7d4-bc29-70bb-866b-6549c07024bf';
      final program = CoachProgram(
        id: libraryId,
        name: 'Library block',
        version: 1,
        body: const {'name': 'Library block', 'perWeek': 2, 'weeks': 4, 'sessions': []},
        updatedAt: DateTime.utc(2026, 11, 10, 12),
      );
      when(api.getLibraryPrograms(cursor: anyNamed('cursor')))
          .thenAnswer((_) async => (items: [program], cursor: null));
      when(api.getLibraryProgram(any)).thenAnswer((_) async => program);
      when(api.getLibraryHolders(any)).thenAnswer((_) async => []);

      await openCopy(tester, wide: true);
      await tester.tapByKey(AppKeys.coachingCopySession('s1'));
      await tester.pumpTimes();
      final l = L.of(tester.element(find.byType(TemplateEditor)));
      tester.widget<WorkoutDetail>(find.byType(WorkoutDetail)).onAddExercises([bench]);
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.coachingProgramsStack);
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingLibraryProgram(libraryId));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingAddSession);
      await tester.pumpTimes();
      tester.widget<WorkoutDetail>(find.byType(WorkoutDetail)).onAddExercises([bench]);
      await tester.pumpTimes();

      List<TemplateEditor> editors() =>
          tester.widgetList<TemplateEditor>(find.byType(TemplateEditor, skipOffstage: false)).toList();
      expect(editors(), hasLength(2));

      await tester.tapByKey(AppKeys.coachingYourTraining);
      await tester.pumpTimes();
      await tester.tap(find.text(l.quitPage));
      await tester.pumpTimes();
      expect(find.text(l.changesWillBeLost), findsOneWidget, reason: 'the second is asked about too');
      await tester.tap(find.text(l.stayHere));
      await tester.pumpTimes();

      expect(find.byType(ProfilePage), findsNothing);
      expect(editors(), hasLength(2));
      expect(
        editors().map((editor) => editor.drafts.editable),
        everyElement(isNotEmpty),
        reason: 'neither was dropped',
      );
    });

    testWidgets("a phone's Your training asks too, from whichever tab's bar it is tapped (#812)", (tester) async {
      withCopy();
      await openCopy(tester);
      await tester.tapByKey(AppKeys.coachingCopySession('s1'));
      await tester.pumpTimes();
      final l = L.of(tester.element(find.byType(TemplateEditor)));
      tester.widget<WorkoutDetail>(find.byType(WorkoutDetail)).onAddExercises([bench]);
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.coachingMessagesStack);
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingYourTraining);
      await tester.pumpTimes();
      expect(find.text(l.changesWillBeLost), findsOneWidget);
      await tester.tap(find.text(l.stayHere));
      await tester.pumpTimes();
      expect(find.byType(ProfilePage), findsNothing);
      expect(find.byType(TemplateEditor), findsOneWidget);
      expect(tester.widget<TemplateEditor>(find.byType(TemplateEditor)).drafts.editable, isNotEmpty);
    });

    testWidgets('the line back to a running workout asks before a session with changes goes too', (tester) async {
      withCopy();
      when(db.startWorkout(any, any)).thenAnswer((_) async {});
      await openCopy(tester);
      await tester.tapByKey(AppKeys.coachingCopySession('s1'));
      await tester.pumpTimes();
      final l = L.of(tester.element(find.byType(TemplateEditor)));
      await Workouts.of(tester.element(find.byType(TemplateEditor))).startWorkout(source: .blank, name: 'Push');
      await tester.pumpTimes();
      tester.widget<WorkoutDetail>(find.byType(WorkoutDetail)).onAddExercises([bench]);
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.coachingBackToWorkout);
      await tester.pumpTimes();
      expect(find.text(l.changesWillBeLost), findsOneWidget);
      await tester.tap(find.text(l.stayHere));
      await tester.pumpTimes();
      expect(find.byType(TemplateEditor), findsOneWidget);
      expect(find.byKey(AppKeys.workoutStack), findsNothing);
    });

    testWidgets('a session with nothing in it is no question', (tester) async {
      withCopy();
      await openCopy(tester, wide: true);
      await tester.tapByKey(AppKeys.coachingCopySession('s1'));
      await tester.pumpTimes();
      expect(find.byType(TemplateEditor), findsOneWidget);
      await tester.tapByKey(AppKeys.coachingYourTraining);
      await tester.pumpTimes();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(ProfilePage), findsOneWidget);
    });

    testWidgets('Add a session offers a template of the coach\'s own, and its copy is what is sent', (tester) async {
      withCopy();
      final push = withTemplate(bench);
      await openCopy(tester);
      await readTemplates(tester);

      await tester.ensureVisible(find.byKey(AppKeys.coachingSessionFromTemplate));
      expect(find.byKey(AppKeys.coachingCopyAddSession), findsOneWidget);
      await tester.tapByKey(AppKeys.coachingSessionFromTemplate);
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingSessionTemplate('t-push'));
      await tester.pumpTimes();

      expect(find.byType(TemplateEditor), findsOneWidget);
      expect(find.text('Push'), findsOneWidget);
      expect(find.text('Bench Press'), findsWidgets);
      verifyNever(
        api.editClientSession(any, any, any, baseRevision: anyNamed('baseRevision'), changeId: anyNamed('changeId')),
      );

      await tester.tap(find.text('Save'));
      await tester.pumpTimes();

      final sent =
          verify(
                api.editClientSession(
                  'sam',
                  'p1',
                  captureAny,
                  baseRevision: 0,
                  changeId: anyNamed('changeId'),
                ),
              ).captured.single
              as Template;
      expect(sent.name, 'Push');
      expect(sent.single.exercise.id, bench.id);
      expect(sent.single.map((set) => (set.weight, set.reps)), [(60.0, 8), (60.0, 8)]);
      expect(sent.single.note, 'pause at the bottom');
      expect(idsOf(sent.toMap()).intersection(idsOf(push.toMap())), isEmpty);
    });

    /// A read of the copy lands with a session more than the page shows, as
    /// after Sam added one: every row under the sessions moves down one, and
    /// what was built at its place is built anew.
    Future<void> growUnder(WidgetTester tester) async {
      final grown = CoachProgramView.fromJson({
        'program': {
          'id': 'p1',
          'name': 'Strength block',
          'perWeek': 2,
          'weeks': 4,
          'sessions': ['s0', 's1'],
          'revision': 1,
          'sessionRevisions': {'s0': 0, 's1': 0},
        },
        'sessions': [
          {'id': 's0', 'name': 'Day 0', 'order': 0, 'programId': 'p1', 'exercises': <Object>[]},
          {'id': 's1', 'name': 'Day A', 'order': 1, 'programId': 'p1', 'exercises': <Object>[]},
        ],
        'position': {'week': 2},
      });
      when(api.getClientProgram('sam', 'p1')).thenAnswer((_) async => grown);
      await ClientPrograms.of(tester.element(find.byType(ClientProgramPage))).open('sam', 'p1');
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.coachingCopySession('s0')), findsOneWidget);
    }

    testWidgets('the list changing under the open list of templates loses no pick', (tester) async {
      withCopy();
      withTemplate(bench);
      await openCopy(tester);
      await readTemplates(tester);

      await tester.ensureVisible(find.byKey(AppKeys.coachingSessionFromTemplate));
      await tester.tapByKey(AppKeys.coachingSessionFromTemplate);
      await tester.pumpTimes();
      await growUnder(tester);
      expect(find.byKey(AppKeys.coachingSessionTemplate('t-push')), findsOneWidget);
      await tester.tapByKey(AppKeys.coachingSessionTemplate('t-push'));
      await tester.pumpTimes();

      expect(find.byType(TemplateEditor), findsOneWidget);
      expect(find.text('Bench Press'), findsWidgets);
    });

    testWidgets("the list changing under a session's open menu, Remove still removes it", (tester) async {
      withCopy();
      await openCopy(tester);

      await tester.tapByKey(AppKeys.coachingCopySessionMenu('s1'));
      await tester.pumpTimes();
      await growUnder(tester);
      await tester.tap(find.widgetWithText(PopupMenuItem<bool>, 'Remove'));
      await tester.pumpTimes();

      verify(api.deleteClientSession('sam', 'p1', 's1')).called(1);
    });

    testWidgets("with no templates of the coach's own, Add a session opens a blank one at once", (tester) async {
      withCopy();
      withTemplates([]);
      await openCopy(tester);
      await readTemplates(tester);

      await tester.ensureVisible(find.byKey(AppKeys.coachingCopyAddSession));
      expect(find.byKey(AppKeys.coachingSessionFromTemplate), findsNothing);
      expect(
        find.descendant(of: find.byKey(AppKeys.coachingCopyAddSession), matching: find.text('Add a session')),
        findsOneWidget,
      );
      await tester.tapByKey(AppKeys.coachingCopyAddSession);
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.coachingSessionFromTemplate), findsNothing);
      expect(find.byType(TemplateEditor), findsOneWidget);
    });

    testWidgets("their own program they see, and can't change: no editing, nothing to put back", (tester) async {
      withCopy();
      when(api.getClientPrograms('sam')).thenAnswer((_) async => <Program>[]);
      await openCopy(tester);

      expect(find.text('Their own program: you can see it, not change it.'), findsOneWidget);
      expect(find.byKey(AppKeys.coachingCopyAddSession), findsNothing);
      expect(find.byKey(AppKeys.coachingCopySessionMenu('s1')), findsNothing);
      expect(find.byKey(AppKeys.coachingCopyPutBack('ch1')), findsNothing);
    });

    testWidgets('a change is put back, and one built on since says so', (tester) async {
      withCopy();
      when(api.revertClientChange('sam', 'p1', 'ch1')).thenAnswer((_) async {});
      when(api.revertClientChange('sam', 'p1', 'ch2'))
          .thenThrow(const ServerRefusal(status: 400, code: 'conflict', method: 'POST', route: '/v1/test'));
      await openCopy(tester);

      // asked first, since it changes what they train (#686): no, then yes
      await tester.tapByKey(AppKeys.coachingCopyPutBack('ch1'));
      await tester.pumpTimes();
      expect(find.text('Put this back?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpTimes();
      verifyNever(api.revertClientChange('sam', 'p1', 'ch1'));
      await tester.tapByKey(AppKeys.coachingCopyPutBack('ch1'));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingCopyPutBackConfirm);
      await tester.pumpTimes();
      verify(api.revertClientChange('sam', 'p1', 'ch1')).called(1);

      await tester.tapByKey(AppKeys.coachingCopyPutBack('ch2'));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingCopyPutBackConfirm);
      await tester.pumpTimes();
      expect(find.text("Couldn't put that back. It has changed since."), findsOneWidget);
    });

    testWidgets("a session Sam changed first isn't lost: both stay, and Use mine sends it from theirs", (tester) async {
      withCopy();
      final bases = <int>[];
      when(
        api.editClientSession(
          'sam',
          'p1',
          any,
          baseRevision: anyNamed('baseRevision'),
          changeId: anyNamed('changeId'),
        ),
      ).thenAnswer((invocation) async {
        final base = invocation.namedArguments[#baseRevision] as int;
        bases.add(base);
        if (base == 0) {
          throw const ServerRefusal(
            status: 409,
            code: 'program_changed',
            method: 'PUT',
            route: '/v1/test',
            details: {'revision': 1},
          );
        }
      });
      await openCopy(tester);

      final programs = ClientPrograms.of(tester.element(find.byType(ClientProgramPage)));
      programs.editSession('sam', 'p1', session: programs.view('p1')!.sessions.single);
      // Sam's edit lands meanwhile, so the read after the refusal has revision 1
      when(api.getClientProgram('sam', 'p1')).thenAnswer((_) async => copy(sessionRevision: 1));
      await programs.saveEditable();
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.coachingCopyConflict), findsOneWidget);
      expect(find.text("Sam changed Day A since you opened it. Yours isn't saved."), findsOneWidget);

      await tester.tapByKey(AppKeys.coachingCopyKeepMine);
      await tester.pumpTimes();

      expect(bases, [0, 1]);
      expect(find.byKey(AppKeys.coachingCopyConflict), findsNothing);
    });
    testWidgets("a copy they changed says so on its card, by when, until it's opened (#745)", (tester) async {
      withCopy(
        client: ClientSummary(
          connectionId: 'c-sam',
          studentId: 'sam',
          name: 'Sam',
          status: 'active',
          programId: 'p1',
          programName: 'Strength block',
          programWeek: 2,
          programWeeks: 4,
          reasons: ['changed'],
          // which copy, and when: the roster's own word (heart-api#489)
          changedPrograms: [ChangedProgram('p1', DateTime.utc(2026, 11, 9, 18))],
        ),
      );
      when(api.markReviewed('c-sam', at: anyNamed('at'))).thenAnswer((_) async {});
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});

      expect(
        find.descendant(of: find.byKey(AppKeys.coachingClient('c-sam')), matching: find.text('Changed their program')),
        findsOneWidget,
        reason: 'the roster says why, as it says the rest',
      );
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      final at = DateFormat.MMMEd('en').add_jm().format(DateTime.utc(2026, 11, 9, 18).toLocal());
      expect(find.text('Changed by them, $at'), findsOneWidget);
      verify(api.markReviewed('c-sam', at: anyNamed('at'))).called(1);
      verifyNever(api.getClientProgramChanges('sam', 'p1', since: anyNamed('since')));

      await tester.tapByKey(AppKeys.coachingClientProgram);
      await tester.pumpTimes();
      await tester.pageBack();
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.coachingCopyChanged('p1')), findsNothing, reason: 'opened since');
    });

    ClientSummary changedSam({List<ChangedProgram> changed = const []}) {
      return ClientSummary(
        connectionId: 'c-sam',
        studentId: 'sam',
        name: 'Sam',
        status: 'active',
        programId: 'p1',
        programName: 'Strength block',
        programWeek: 2,
        programWeeks: 4,
        reasons: ['changed', 'note'],
        changedPrograms: changed,
      );
    }

    testWidgets("a change whose copies couldn't be read isn't looked away: the row keeps it", (tester) async {
      withCopy(client: changedSam(changed: [ChangedProgram('p1', DateTime.utc(2026, 11, 9, 18))]));
      when(api.getClientPrograms('sam')).thenThrow(Exception('unavailable'));
      when(api.markReviewed('c-sam', at: anyNamed('at'))).thenAnswer((_) async {});
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      verifyNever(api.markReviewed('c-sam', at: anyNamed('at')));
    });

    testWidgets('a row whose read just failed is not looked from: what it names may be old (#753)', (tester) async {
      withCopy(client: changedSam(changed: [ChangedProgram('p1', DateTime.utc(2026, 11, 9, 18))]));
      // the roster reads once for the list, and fails from then on
      var reads = 0;
      when(api.getClients(former: false, cursor: anyNamed('cursor'))).thenAnswer((_) async {
        if (reads++ > 0) throw Exception('unavailable');
        return (
          items: [
            changedSam(changed: [ChangedProgram('p1', DateTime.utc(2026, 11, 9, 18))]),
          ],
          cursor: null,
        );
      });
      when(api.markReviewed('c-sam', at: anyNamed('at'))).thenAnswer((_) async {});
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      // read a moment ago, the roster would stand for the page (#784): pulled
      // down, its read fails, and the page reads it again
      await tester.fling(find.byKey(AppKeys.coachingClient('c-sam')), const Offset(0, 400), 1000);
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      expect(reads, 3, reason: 'the list, the pull that failed, and the page');
      verify(api.getClientPrograms('sam')).called(greaterThan(0));
      expect(find.byKey(AppKeys.coachingCopyChanged('p1')), findsNothing, reason: 'nothing flagged from a stale row');
      verifyNever(api.markReviewed('c-sam', at: anyNamed('at')));
    });

    testWidgets("opening a copy sees a change the roster dates after this device's clock (heart-api#489)", (
      tester,
    ) async {
      // a session they added is in no history row, and the server's clock
      // may run ahead: seen has to reach when the roster says it changed
      final ahead = DateTime.now().toUtc().add(const Duration(hours: 6));
      withCopy(
        client: ClientSummary(
          connectionId: 'c-sam',
          studentId: 'sam',
          name: 'Sam',
          status: 'active',
          programId: 'p1',
          programName: 'Strength block',
          programWeek: 2,
          programWeeks: 4,
          reasons: ['changed'],
          changedPrograms: [ChangedProgram('p1', ahead)],
        ),
      );
      when(api.markReviewed('c-sam', at: anyNamed('at'))).thenAnswer((_) async {});
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.coachingCopyChanged('p1')), findsOneWidget);

      await tester.tapByKey(AppKeys.coachingClientProgram);
      await tester.pumpTimes();
      await tester.pageBack();
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.coachingCopyChanged('p1')), findsNothing, reason: 'opened since');
    });

    testWidgets('a change on a copy no card shows is kept until a copy is opened', (tester) async {
      // one the coach sees no card for, or a row from a server that names none
      for (final changed in [
        [ChangedProgram('p9', DateTime.utc(2026, 11, 9, 18))],
        const <ChangedProgram>[],
      ]) {
        withCopy(client: changedSam(changed: changed));
        when(api.markReviewed('c-sam', at: anyNamed('at'))).thenAnswer((_) async {});
        await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
        await tester.tapByKey(AppKeys.coachingClient('c-sam'));
        await tester.pumpTimes();

        expect(find.byKey(AppKeys.coachingCopyChanged('p1')), findsNothing);
        verifyNever(api.markReviewed('c-sam', at: anyNamed('at')));

        await tester.tapByKey(AppKeys.coachingClientProgram);
        await tester.pumpTimes();
        verify(api.markReviewed('c-sam', at: anyNamed('at'))).called(1);

        await tester.pumpWidget(const SizedBox());
        clearInteractions(api);
      }
    });

    testWidgets("a row with no reason marks nothing, and no copy's changes are read for it", (tester) async {
      withCopy();
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true});
      await tester.tapByKey(AppKeys.coachingClient('c-sam'));
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.coachingCopyChanged('p1')), findsNothing);
      verifyNever(api.getClientProgramChanges('sam', 'p1', since: anyNamed('since')));
    });
  });

  group("a coach's library (#557)", () {
    final squat = Exercise(name: 'Squat', category: .barbell, target: .legs, isMine: true);
    final sam = ClientSummary(connectionId: 'c-sam', studentId: 'sam', name: 'Sam', status: 'active');
    final pip = ClientSummary(connectionId: 'c-pip', studentId: 'pip', name: 'Pip', status: 'active');
    final pepper = ClientSummary(connectionId: 'c-pepper', studentId: 'pepper', name: 'Pepper', status: 'active');
    const programId = '01a1b7d4-bc29-70bb-866b-6549c07024bf';

    /// The server's library, one program per id, a version per save.
    late Map<String, Map<String, dynamic>> bodies;
    late Map<String, int> versions;

    CoachProgram row(String id, {bool body = true}) {
      return CoachProgram(
        id: id,
        name: bodies[id]!['name'] as String,
        version: versions[id]!,
        body: body ? bodies[id] : null,
        updatedAt: DateTime.utc(2026, 11, 10, 12),
      );
    }

    setUp(() {
      bodies = {};
      versions = {};
      when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [squat]));
      when(api.getOwnExerciseList()).thenAnswer((_) async => (exercises: [squat], listed: {squat.id}));
      when(api.getClients(former: false, cursor: anyNamed('cursor')))
          .thenAnswer((_) async => (items: [sam, pip, pepper], cursor: null));
      when(api.getLibraryPrograms(cursor: anyNamed('cursor'))).thenAnswer(
        (_) async => (items: [for (final id in bodies.keys) row(id, body: false)], cursor: null),
      );
      when(api.getLibraryProgram(any)).thenAnswer((invocation) async => row(invocation.positionalArguments.first));
      when(api.saveLibraryProgram(any, any)).thenAnswer((invocation) async {
        final [id as String, body as Map<String, dynamic>] = invocation.positionalArguments;
        bodies[id] = body;
        versions[id] = (versions[id] ?? 0) + 1;
        return row(id);
      });
      when(api.getLibraryHolders(any)).thenAnswer((_) async => []);
    });

    /// Strength block, of one session: Day A, a squat for one set of five.
    void written({int version = 1}) {
      bodies[programId] = {
        'name': 'Strength block',
        'note': 'Four weeks, two days a week',
        'perWeek': 2,
        'weeks': 4,
        'sessions': [
          {
            'id': '01a1b7d4-bc59-7ad7-9994-c01207b8fb92',
            'name': 'Day A',
            'exercises': [
              {
                'id': '01a1b7d4-bc59-7012-afde-89362ab6aca6',
                'exercise': squat.id,
                'sets': [
                  {'id': '01a1b7d4-bc59-79c7-9550-874a8fd0647e', 'reps': 5},
                ],
              },
            ],
          },
        ],
      };
      versions[programId] = version;
    }

    Future<void> openPrograms(WidgetTester tester, {bool wide = false}) async {
      account(coach: true);
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, wide: wide);
      // the coach's own exercises, which a body names by id: this harness
      // never reads the catalog by itself
      await Exercises.of(tester.element(find.byType(ClientsPage))).init();
      await tester.tapByKey(AppKeys.coachingProgramsStack);
      await tester.pumpTimes();
    }

    testWidgets('an empty library says so, and a new program is made there, with a note', (tester) async {
      await openPrograms(tester);
      expect(find.text('No programs yet'), findsOneWidget);
      expect(find.byKey(AppKeys.coachingNewProgram), findsNothing, reason: 'the empty page has its own button');

      await tester.tapByKey(AppKeys.coachingNewProgramEmpty);
      await tester.pumpTimes();
      await tester.enterText(find.byKey(AppKeys.programFormName), 'Strength block');
      await tester.enterText(find.byKey(AppKeys.programFormNote), 'Four weeks, two days a week');
      await tester.pump();
      await tester.ensureVisible(find.byKey(AppKeys.programFormSave));
      await tester.tapByKey(AppKeys.programFormSave);
      await tester.pumpTimes();

      final [id as String, body as Map] = verify(api.saveLibraryProgram(captureAny, captureAny)).captured;
      expect(isUuidV7(id), isTrue);
      expect(body, containsPair('name', 'Strength block'));
      expect(body, containsPair('note', 'Four weeks, two days a week'));
      expect(body['sessions'], isEmpty);
      expect(find.byType(CoachProgramPage), findsOneWidget);
      expect(find.text('No sessions yet.'), findsOneWidget);
      expect(find.byKey(AppKeys.coachingSendProgram), findsNothing, reason: 'nothing in it to send');
    });

    testWidgets("a program's page: its sessions by name, and who holds which version", (tester) async {
      written(version: 2);
      when(api.getLibraryHolders(programId)).thenAnswer(
        (_) async => [
          CoachProgramHolder(connectionId: 'c-pip', studentId: 'pip', programId: 'copy', version: 1),
        ],
      );
      await openPrograms(tester);

      expect(find.text('Version 2 · Nov 10, 2026'), findsOneWidget);
      await tester.tapByKey(AppKeys.coachingLibraryProgram(programId));
      await tester.pumpTimes();

      expect(find.text('2 times a week · 4 weeks'), findsOneWidget);
      expect(find.text('Four weeks, two days a week'), findsOneWidget);
      expect(find.text('Day A'), findsOneWidget);
      expect(find.text('Squat'), findsOneWidget);
      await tester.scrollUntilVisible(find.byKey(AppKeys.coachingHolder('c-pip')), 200);
      expect(
        find.descendant(of: find.byKey(AppKeys.coachingHolder('c-pip')), matching: find.text('Pip')),
        findsOneWidget,
        reason: "the roster's name, when the holder comes without one",
      );
      expect(find.text('Version 1; the latest is 2'), findsOneWidget);
    });

    testWidgets('a copy behind is brought up to date, after saying it replaces their edits (#558)', (tester) async {
      written(version: 2);
      when(api.getLibraryHolders(programId)).thenAnswer(
        (_) async => [
          CoachProgramHolder(connectionId: 'c-pip', studentId: 'pip', programId: 'copy', version: 1),
        ],
      );
      when(api.updateLibraryCopies(programId, any)).thenAnswer(
        (_) async => [const ProgramDelivery(connectionId: 'c-pip', delivered: true, programId: 'copy')],
      );
      await openPrograms(tester);
      await tester.tapByKey(AppKeys.coachingLibraryProgram(programId));
      await tester.pumpTimes();
      await tester.scrollUntilVisible(find.byKey(AppKeys.coachingUpdateCopy('c-pip')), 200);

      await tester.tapByKey(AppKeys.coachingUpdateCopy('c-pip'));
      await tester.pumpTimes();
      expect(find.text('Bring Pip up to date?'), findsOneWidget);
      expect(find.textContaining('Changes they made to it are replaced'), findsOneWidget);

      await tester.tapByKey(AppKeys.coachingUpdateCopyConfirm);
      await tester.pumpTimes();

      verify(api.updateLibraryCopies(programId, ['c-pip'])).called(1);
      expect(find.text('Pip is up to date'), findsOneWidget);
    });

    testWidgets('a session edited in the template editor is saved into the program', (tester) async {
      written();
      await openPrograms(tester);
      await tester.tapByKey(AppKeys.coachingLibraryProgram(programId));
      await tester.pumpTimes();

      await tester.tap(find.text('Day A'));
      await tester.pumpTimes();
      expect(find.byType(TemplateEditor), findsOneWidget);
      expect(find.text('Edit session'), findsOneWidget);
      expect(find.text('Previous'), findsNothing, reason: "the coach's own last sets aren't the client's (#591)");

      await tester.enterText(
        find.descendant(of: find.byType(AppBar), matching: find.byType(TextField)),
        'Day A, heavy',
      );
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pumpTimes();

      final body = verify(api.saveLibraryProgram(programId, captureAny)).captured.last as Map;
      final [session as Map] = body['sessions'] as List;
      expect(session['name'], 'Day A, heavy');
      expect(((session['exercises'] as List).single as Map)['exercise'], squat.id);
      expect(find.byType(CoachProgramPage), findsOneWidget);
      expect(find.text('Day A, heavy'), findsOneWidget);
    });

    testWidgets('with only a template that has nothing to copy, there is the one button', (tester) async {
      withTemplates([someday()]);
      written();
      await openPrograms(tester);
      await readTemplates(tester);
      await tester.tapByKey(AppKeys.coachingLibraryProgram(programId));
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.coachingSessionFromTemplate), findsNothing);
      expect(
        find.descendant(of: find.byKey(AppKeys.coachingAddSession), matching: find.text('Add a session')),
        findsOneWidget,
      );
      await tester.tapByKey(AppKeys.coachingAddSession);
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.coachingSessionFromTemplate), findsNothing);
      expect(find.byType(TemplateEditor), findsOneWidget);
    });

    testWidgets('a template with nothing to copy is in the list, greyed, saying why, and is not picked', (
      tester,
    ) async {
      withTemplate(squat, beside: [someday()]);
      written();
      await openPrograms(tester);
      await readTemplates(tester);
      await tester.tapByKey(AppKeys.coachingLibraryProgram(programId));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingSessionFromTemplate);
      await tester.pumpTimes();

      final empty = find.byKey(AppKeys.coachingSessionTemplate('t-someday'));
      expect(find.descendant(of: empty, matching: find.text('Someday')), findsOneWidget);
      expect(find.descendant(of: empty, matching: find.text('No exercises to copy')), findsOneWidget);
      expect(tester.widget<InkWell>(find.descendant(of: empty, matching: find.byType(InkWell))).onTap, isNull);
      // said to a screen reader on the node that holds the words
      final said = tester.getSemantics(find.descendant(of: empty, matching: find.byType(InkWell)));
      expect(said, isSemantics(isButton: true, isEnabled: false, hasEnabledState: true));
      expect(said.label, contains('Someday'));
      // a card is a full tap target, and as tall with a reason as with exercises
      expect(tester.getSize(empty).height, greaterThanOrEqualTo(48));
      expect(
        tester.getSize(find.byKey(AppKeys.coachingSessionTemplate('t-push'))).height,
        greaterThanOrEqualTo(48),
      );

      await tester.tap(empty);
      await tester.pumpTimes();

      expect(find.byType(TemplateEditor), findsNothing);
      expect(empty, findsOneWidget, reason: 'the list stays open');
    });

    testWidgets('while the templates are still being read, both buttons show, and the list waits for them', (
      tester,
    ) async {
      withTemplate(squat);
      written();
      await openPrograms(tester);
      await tester.tapByKey(AppKeys.coachingLibraryProgram(programId));
      await tester.pumpTimes();
      final templates = Templates.of(tester.element(find.byType(MaterialApp)));
      expect((templates.hasLoaded, templates.isEmpty), (false, true), reason: 'start-up has not got to them');

      expect(find.byKey(AppKeys.coachingAddSession), findsOneWidget);
      expect(
        find.byKey(AppKeys.coachingSessionFromTemplate),
        findsOneWidget,
        reason: 'not taken for a coach with none',
      );
      await tester.tapByKey(AppKeys.coachingSessionFromTemplate);
      await tester.pumpTimes();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byKey(AppKeys.coachingSessionTemplate('t-push')), findsNothing);

      await readTemplates(tester);

      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.tapByKey(AppKeys.coachingSessionTemplate('t-push'));
      await tester.pumpTimes();
      expect(find.byType(TemplateEditor), findsOneWidget);
      expect(find.text('Squat'), findsWidgets);
    });

    testWidgets('read, and none after all: the list that was waiting says so', (tester) async {
      withTemplates([]);
      written();
      await openPrograms(tester);
      await tester.tapByKey(AppKeys.coachingLibraryProgram(programId));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingSessionFromTemplate);
      await tester.pumpTimes();

      await readTemplates(tester);

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('No templates yet'), findsOneWidget);
    });

    testWidgets("with no templates of the coach's own, Add a session opens a blank one at once", (tester) async {
      withTemplates([]);
      written();
      await openPrograms(tester);
      await readTemplates(tester);
      await tester.tapByKey(AppKeys.coachingLibraryProgram(programId));
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.coachingSessionFromTemplate), findsNothing);
      expect(
        find.descendant(of: find.byKey(AppKeys.coachingAddSession), matching: find.text('Add a session')),
        findsOneWidget,
      );
      await tester.tapByKey(AppKeys.coachingAddSession);
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.coachingSessionFromTemplate), findsNothing);
      expect(find.byType(TemplateEditor), findsOneWidget);
      expect(find.text('New session'), findsOneWidget);
    });

    testWidgets('New session and From a template sit side by side, each one tap from what it does', (tester) async {
      withTemplate(squat);
      written();
      // the test face is far wider than a real one: only a tablet's page has
      // room for both of its labels in a row
      await openPrograms(tester, wide: true);
      await readTemplates(tester);
      await tester.tapByKey(AppKeys.coachingLibraryProgram(programId));
      await tester.pumpTimes();

      final fresh = tester.getRect(find.byKey(AppKeys.coachingAddSession));
      final copied = tester.getRect(find.byKey(AppKeys.coachingSessionFromTemplate));
      expect(fresh.top, copied.top, reason: 'one row');
      expect(fresh.right, lessThan(copied.left));
      expect(fresh.width, moreOrLessEquals(copied.width, epsilon: 1), reason: 'halves');
      expect(find.descendant(of: find.byKey(AppKeys.coachingAddSession), matching: find.text('New session')), findsOne);

      await tester.tapByKey(AppKeys.coachingAddSession);
      await tester.pumpTimes();

      expect(find.byType(TemplateEditor), findsOneWidget);
      expect(find.text('Squat'), findsNothing);
    });

    testWidgets('the buttons and the list of templates hold at the largest text on a small phone', (tester) async {
      withTemplate(squat);
      written();
      account(coach: true);
      await pump(tester, {'feature-coachPeople': 'on', 'coachingSpace': true}, size: const Size(360, 780));
      await Exercises.of(tester.element(find.byType(ClientsPage))).init();
      await readTemplates(tester);
      await tester.tapByKey(AppKeys.coachingProgramsStack);
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingLibraryProgram(programId));
      await tester.pumpTimes();
      tester.platformDispatcher.textScaleFactorTestValue = 3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpTimes();

      // at this size the button is below the fold, and not built until reached
      await tester.scrollUntilVisible(
        find.byKey(AppKeys.coachingSessionFromTemplate),
        200,
        scrollable: find.descendant(of: find.byType(CoachProgramPage), matching: find.byType(Scrollable)).first,
      );
      await tester.ensureVisible(find.byKey(AppKeys.coachingSessionFromTemplate));
      await tester.pumpTimes();
      // no room for two labels of this size in a row: one over the other
      expect(
        tester.getRect(find.byKey(AppKeys.coachingAddSession)).bottom,
        lessThanOrEqualTo(tester.getRect(find.byKey(AppKeys.coachingSessionFromTemplate)).top),
      );
      expect(tester.takeException(), isNull);
      await tester.tapByKey(AppKeys.coachingSessionFromTemplate);
      await tester.pumpTimes();

      expect(tester.takeException(), isNull);
      expect(find.byKey(AppKeys.coachingSessionTemplate('t-push')), findsOneWidget);
    });

    testWidgets('a template picked opens the editor on its copy, and saving adds it to the program', (tester) async {
      final push = withTemplate(squat);
      written();
      await openPrograms(tester);
      await readTemplates(tester);
      await tester.tapByKey(AppKeys.coachingLibraryProgram(programId));
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.coachingSessionFromTemplate);
      await tester.pumpTimes();
      final choice = find.byKey(AppKeys.coachingSessionTemplate('t-push'));
      expect(find.descendant(of: choice, matching: find.text('Push')), findsOneWidget);
      expect(find.descendant(of: choice, matching: find.text('Squat')), findsOneWidget);
      expect(tester.getSize(choice).width, lessThanOrEqualTo(560));
      await tester.tap(choice);
      await tester.pumpTimes();

      expect(find.byType(TemplateEditor), findsOneWidget);
      expect(find.text('New session'), findsOneWidget);
      expect(find.text('Push'), findsOneWidget, reason: "the template's name, in the name field");
      expect(find.text('Squat'), findsWidgets);
      verifyNever(api.saveLibraryProgram(any, any));

      await tester.tap(find.text('Save'));
      await tester.pumpTimes();

      final body = verify(api.saveLibraryProgram(programId, captureAny)).captured.single as Map;
      final [first as Map, last as Map] = body['sessions'] as List;
      expect((first['name'], last['name']), ('Day A', 'Push'));
      final exercise = (last['exercises'] as List).single as Map;
      expect((exercise['exercise'], exercise['note']), (squat.id, 'pause at the bottom'));
      expect([for (final set in exercise['sets'] as List) ((set as Map)['weight'], set['reps'])], [(60, 8), (60, 8)]);
      expect(idsOf(last).intersection(idsOf(push.toMap())), isEmpty);
      expect(find.byType(CoachProgramPage), findsOneWidget);
      expect(find.text('Push'), findsOneWidget);
    });

    testWidgets("the kg header fills nothing from the coach's own last squat (#591)", (tester) async {
      written();
      // the coach squatted 140 × 5 last time: their own, not the client's
      when(db.getPreviousSets(any)).thenAnswer(
        (_) async => {
          squat.id: [
            {'set_id': 'q1', 'weight': 140.0, 'reps': 5, 'duration': null, 'distance': null, 'set_type': 'normal'},
          ],
        },
      );
      await openPrograms(tester);
      final previous = PreviousExercises.of(tester.element(find.byType(MaterialApp)));
      await (previous..userId = 'muffin').init();
      await tester.tapByKey(AppKeys.coachingLibraryProgram(programId));
      await tester.pumpTimes();
      await tester.tap(find.text('Day A'));
      await tester.pumpTimes();

      final library = CoachLibrary.of(tester.element(find.byType(TemplateEditor)));
      final session = library.editable!.single;
      expect(previous.matching(session, 0)?['weight'], 140.0, reason: "the app's own last time has it");

      await tester.tapByKey(WorkoutDetailKeys.fillFor(squat.id, 'weight'));
      await tester.pumpTimes();

      expect(session.single.weight, isNull, reason: 'nothing of the coach\'s is written into the session');
      expect(find.textContaining('140'), findsNothing);
    });

    testWidgets('sending: who holds it is greyed, and each client answers on its own', (tester) async {
      written();
      when(api.getLibraryHolders(programId)).thenAnswer(
        (_) async => [
          CoachProgramHolder(connectionId: 'c-pip', studentId: 'pip', programId: 'copy', version: 1),
        ],
      );
      when(api.sendLibraryProgram(programId, any)).thenAnswer(
        (_) async => [
          const ProgramDelivery(connectionId: 'c-sam', delivered: true, programId: 'copy-sam'),
          const ProgramDelivery(connectionId: 'c-pepper', delivered: false, reason: 'program_limit'),
        ],
      );
      await openPrograms(tester);
      await tester.tapByKey(AppKeys.coachingLibraryProgram(programId));
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.coachingSendProgram);
      await tester.pumpTimes();
      expect(find.text('Has it (version 1)'), findsOneWidget);
      expect(tester.widget<CheckboxListTile>(find.byKey(AppKeys.coachingSendTo('c-pip'))).onChanged, isNull);

      await tester.tapByKey(AppKeys.coachingSendTo('c-sam'));
      await tester.tapByKey(AppKeys.coachingSendTo('c-pepper'));
      await tester.pump();
      expect(find.text('Send to 2 clients'), findsOneWidget);
      await tester.tapByKey(AppKeys.coachingSendConfirm);
      await tester.pumpTimes();

      final [ids as Iterable] = verify(api.sendLibraryProgram(programId, captureAny)).captured;
      expect(ids, unorderedEquals(['c-sam', 'c-pepper']));
      expect(
        find.text('Sent to 1 client\nNot sent to Pepper: they have as many programs as they can hold'),
        findsOneWidget,
      );
    });

    testWidgets("a save that doesn't arrive is kept, said, and sent again by Retry", (tester) async {
      written();
      await openPrograms(tester);
      await tester.tapByKey(AppKeys.coachingLibraryProgram(programId));
      await tester.pumpTimes();

      when(api.saveLibraryProgram(any, any)).thenThrow(Exception('offline'));
      await tester.tapByKey(AppKeys.coachingRemoveSession('01a1b7d4-bc59-7ad7-9994-c01207b8fb92'));
      await tester.pumpTimes();

      expect(find.text('No sessions yet.'), findsOneWidget);
      expect(find.text('Not saved yet: your last change is only on this device.'), findsOneWidget);
      expect(find.byKey(AppKeys.coachingSendProgram), findsNothing);

      when(api.saveLibraryProgram(any, any)).thenAnswer((invocation) async {
        final [id as String, body as Map<String, dynamic>] = invocation.positionalArguments;
        bodies[id] = body;
        versions[id] = versions[id]! + 1;
        return row(id);
      });
      await tester.tapByKey(AppKeys.coachingUnsavedRetry);
      await tester.pumpTimes();

      expect(find.text('Not saved yet: your last change is only on this device.'), findsNothing);
      expect(bodies[programId]!['sessions'], isEmpty);
    });

    testWidgets('a deleted program leaves the library', (tester) async {
      written();
      when(api.deleteLibraryProgram(programId)).thenAnswer((_) async {
        bodies.remove(programId);
      });
      await openPrograms(tester);
      await tester.tapByKey(AppKeys.coachingLibraryProgram(programId));
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.coachingProgramMenu);
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.coachingDeleteProgram);
      await tester.pumpTimes();
      expect(find.text('Clients who have it keep their copies.'), findsOneWidget);
      await tester.tapByKey(AppKeys.coachingDeleteConfirm);
      await tester.pumpTimes();

      verify(api.deleteLibraryProgram(programId)).called(1);
      expect(find.byType(CoachProgramsPage), findsOneWidget);
      expect(find.byKey(AppKeys.coachingLibraryProgram(programId)), findsNothing);
    });
  });
}

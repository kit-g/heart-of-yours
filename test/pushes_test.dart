import 'dart:async';

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:heart/presentation/routes/coaching/coaching.dart' show ClientsPage;
import 'package:heart/presentation/routes/history/history.dart' show HistoryPage;
import 'package:heart/presentation/routes/settings/settings.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/setting_picker.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';
import 'support/push_client.dart';

/// The push client (#567) and its settings (#554): opt-in through the
/// coaching switches, so with both off nothing reaches FCM or the server, and
/// the app looks as it did before pushes were built.
void main() {
  late MockLocalDatabase db;
  late MockApi api;
  late MockCdn cdn;
  late FakePushClient client;

  setUp(() {
    db = MockLocalDatabase();
    api = MockApi();
    cdn = MockCdn();
    client = FakePushClient();
    stubStartup(db, api);
    when(api.getConnections()).thenAnswer((_) async => []);
    when(api.getHiddenWorkouts()).thenAnswer((_) async => []);
    when(
      api.registerDevice(
        platform: anyNamed('platform'),
        token: anyNamed('token'),
        utcOffsetMinutes: anyNamed('utcOffsetMinutes'),
      ),
    ).thenAnswer((_) async {});
    // in the client's log, so the order against the token's deletion shows
    when(api.unregisterDevice(any)).thenAnswer((invocation) async {
      client.calls.add('unregister ${invocation.positionalArguments.single}');
    });
    when(api.getPushSettings()).thenAnswer(
      (_) async => PushSettings(
        topics: [
          PushSetting(
            topic: 'coaching.message',
            group: 'coaching',
            name: 'Messages',
            description: 'When someone you train with writes to you',
            delivery: 'instant',
            options: ['instant', 'off'],
            perPersonAs: ['coach', 'student', 'peer'],
          ),
          // one this build has never heard of: the server words it, so it
          // still shows and changes
          PushSetting(
            topic: 'coaching.weekly_summary',
            group: 'coaching',
            name: 'Weekly summary',
            description: 'Once a week',
            delivery: 'daily',
            options: ['daily', 'off'],
          ),
        ],
      ),
    );
    when(api.setPushSetting(any, any, connectionId: anyNamed('connectionId'))).thenAnswer((_) async {});
  });

  Future<void> pump(
    WidgetTester tester,
    Map<String, Object> prefs, {
    bool anonymous = false,
    KeyVault? keyVault,
    MockFirebaseAuth? firebaseAuth,
  }) async {
    // swept wide, as the a11y harness does: under the test font Settings'
    // pickers overflow a phone's width
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({...pastOnboarding(), ...prefs});
    await const TestAppHarness().pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: cdn,
      firebaseAuth:
          firebaseAuth ??
          MockFirebaseAuth(
            mockUser: MockUser(uid: 'muffin', email: 'muffin@test', isAnonymous: anonymous),
            signedIn: true,
          ),
      pushClient: client,
      keyVault: keyVault,
      settle: false,
    );
    await tester.pumpTimes();
  }

  void go(WidgetTester tester, String path) {
    GoRouter.of(tester.element(find.byType(Navigator).first)).go(path);
  }

  testWidgets('both coaching switches off: no token, nothing registered, and Settings as it was', (tester) async {
    await pump(tester, {});

    expect(client.calls, isNot(contains('start')));
    verifyNever(
      api.registerDevice(
        platform: anyNamed('platform'),
        token: anyNamed('token'),
        utcOffsetMinutes: anyNamed('utcOffsetMinutes'),
      ),
    );

    go(tester, '/profile/settings');
    await tester.pumpTimes();
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byKey(AppKeys.pushSettings), findsNothing, reason: 'the row opens the system settings, as before');

    // and a link to the page is one the app has no screen for
    go(tester, '/profile/settings/notifications');
    await tester.pumpTimes();
    expect(find.byType(PushSettingsPage), findsNothing);
  });

  testWidgets('an anonymous session has no account to push to', (tester) async {
    await pump(tester, {'feature-yourCoach': 'on'}, anonymous: true);

    expect(client.calls, isNot(contains('start')));
  });

  testWidgets('Your coach on: the device registers its token with its offset, once', (tester) async {
    await pump(tester, {'feature-yourCoach': 'on'});

    expect(client.calls, containsAllInOrder(['channels Comments Reactions Messages Coaching', 'start']));
    verify(
      api.registerDevice(
        platform: DevicePlatform.android,
        token: 'fcm-1',
        utcOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes,
      ),
    ).called(1);
    expect(client.calls, isNot(contains('ask')), reason: 'the permission is asked in context, never at launch');
  });

  testWidgets('a token that came while a replay held the server closed is registered once it opens (#734)', (
    tester,
  ) async {
    client.tokenMade = Completer<void>();
    await pump(tester, {'feature-yourCoach': 'on'});
    final context = tester.element(find.byType(Navigator).first);
    final remote = RemoteAccess.of(context);

    remote.replaying = true;
    client.tokenMade!.complete();
    await tester.pumpTimes();
    verifyNever(
      api.registerDevice(
        platform: anyNamed('platform'),
        token: anyNamed('token'),
        utcOffsetMinutes: anyNamed('utcOffsetMinutes'),
      ),
    );

    // the replay over: nothing of the account's changes, so only Upsync says
    await Upsync.of(context).run('muffin');
    await tester.pumpTimes();
    verify(
      api.registerDevice(
        platform: anyNamed('platform'),
        token: 'fcm-1',
        utcOffsetMinutes: anyNamed('utcOffsetMinutes'),
      ),
    ).called(1);
  });

  testWidgets('a log out takes the token back, and nothing registers it again (#734)', (tester) async {
    await pump(tester, {'feature-yourCoach': 'on'}, keyVault: MemoryKeyVault());
    final context = tester.element(find.byType(Navigator).first);
    clearInteractions(api);

    // clearState's order, up to the session's end: the account is still there
    unawaited(Pushes.of(context).unregister());
    clearUserState(context);
    await tester.pumpTimes();

    verify(api.unregisterDevice('fcm-1')).called(1);
    verifyNever(
      api.registerDevice(
        platform: anyNamed('platform'),
        token: anyNamed('token'),
        utcOffsetMinutes: anyNamed('utcOffsetMinutes'),
      ),
    );
    // nor are the keys started again for the account that leaves
    verifyNever(api.getKeyQueue(any));
    expect(DeviceKeys.of(context).status, DeviceKeysStatus.off);
  });

  testWidgets('a new token is registered too', (tester) async {
    await pump(tester, {'feature-yourCoach': 'on'});

    client.newTokens.add('fcm-2');
    await tester.pumpTimes();

    verify(
      api.registerDevice(
        platform: anyNamed('platform'),
        token: 'fcm-2',
        utcOffsetMinutes: anyNamed('utcOffsetMinutes'),
      ),
    ).called(1);
  });

  testWidgets('turning the switch off drops the token and the channels, live', (tester) async {
    await pump(tester, {'feature-yourCoach': 'on'});

    final context = tester.element(find.byType(Navigator).first);
    Preferences.of(context).answerOffer(.yourCoach, yes: false);
    await tester.pumpTimes();

    expect(client.calls, containsAllInOrder(['start', 'unregister fcm-1', 'stop', 'delete channels']));
  });

  testWidgets('a removal the server cannot take still drops the token', (tester) async {
    when(api.unregisterDevice(any)).thenThrow({'error': 'unavailable'});
    await pump(tester, {'feature-yourCoach': 'on'});

    final context = tester.element(find.byType(Navigator).first);
    Preferences.of(context).answerOffer(.yourCoach, yes: false);
    await tester.pumpTimes();

    verify(api.unregisterDevice('fcm-1')).called(1);
    expect(client.calls, containsAllInOrder(['start', 'stop', 'delete channels']));
  });

  testWidgets('a sign-out took the token back while it could: the stop after it sends nothing again', (
    tester,
  ) async {
    final firebase = MockFirebaseAuth(
      mockUser: MockUser(uid: 'muffin', email: 'muffin@test'),
      signedIn: true,
    );
    await pump(tester, {'feature-yourCoach': 'on'}, firebaseAuth: firebase);

    // clearState's order: the removal, then the session ends
    final context = tester.element(find.byType(Navigator).first);
    await Pushes.of(context).unregister();
    await firebase.signOut();
    await tester.pumpTimes();

    verify(api.unregisterDevice('fcm-1')).called(1);
    expect(client.calls, containsAllInOrder(['start', 'unregister fcm-1', 'stop', 'delete channels']));
  });

  testWidgets('a quick on and off makes no token and leaves nothing listening', (tester) async {
    client.channelsMade = Completer();
    await pump(tester, {'feature-yourCoach': 'on'});

    // off while the start still waits on the platform for its channels
    final context = tester.element(find.byType(Navigator).first);
    Preferences.of(context).answerOffer(.yourCoach, yes: false);
    client.channelsMade!.complete();
    await tester.pumpTimes();

    expect(client.calls, isNot(contains('start')));
    expect(
      client.calls,
      containsAllInOrder(['channels Comments Reactions Messages Coaching', 'stop', 'delete channels']),
    );
    expect(client.newTokens.hasListener, isFalse);
    expect(client.arrivals.hasListener, isFalse);
    verifyNever(
      api.registerDevice(
        platform: anyNamed('platform'),
        token: anyNamed('token'),
        utcOffsetMinutes: anyNamed('utcOffsetMinutes'),
      ),
    );
  });

  testWidgets('off while the token is being made: it is dropped right after', (tester) async {
    client.tokenMade = Completer();
    await pump(tester, {'feature-yourCoach': 'on'});

    final context = tester.element(find.byType(Navigator).first);
    Preferences.of(context).answerOffer(.yourCoach, yes: false);
    client.tokenMade!.complete();
    await tester.pumpTimes();

    expect(client.calls, containsAllInOrder(['start', 'stop', 'delete channels']));
    expect(client.newTokens.hasListener, isFalse);
  });

  group('a coach with only Coach people on', () {
    setUp(() {
      // the server's copy of the account, with the entitlement: it arrives
      // through settings sync, which an answered feature sets off
      when(api.registerAccount(any)).thenAnswer((invocation) async {
        final user = invocation.positionalArguments.single as User;
        return User(id: user.id, email: user.email, settings: user.settings, entitlements: ['coach']);
      });
      when(api.getClients(former: anyNamed('former'), cursor: anyNamed('cursor')))
          .thenAnswer((_) async => (items: <ClientSummary>[], cursor: null));
      when(api.getCoachFeed(cursor: anyNamed('cursor')))
          .thenAnswer((_) async => (items: <CoachFeedItem>[], cursor: null));
      when(
        api.getInvitations(cursor: anyNamed('cursor')),
      ).thenAnswer((_) async => (items: <Invitation>[], cursor: null));
    });

    testWidgets('a launch keeps the token: the account reads as no coach only until the server says', (
      tester,
    ) async {
      await pump(tester, {'feature-coachPeople': 'on', 'feature-recaps': 'off'});

      expect(client.calls, ['channels Comments Reactions Messages Coaching', 'start']);
    });

    testWidgets('a change Firebase reports to the account keeps the token too', (tester) async {
      final firebase = MockFirebaseAuth(
        mockUser: MockUser(uid: 'muffin', email: 'muffin@test'),
        signedIn: true,
      );
      await pump(tester, {'feature-coachPeople': 'on', 'feature-recaps': 'off'}, firebaseAuth: firebase);

      // a new name or photo: Firebase hands over the account again, with
      // nothing of what the server granted
      firebase.userChangedStreamController.add(firebase.currentUser);
      await tester.pumpTimes();

      expect(client.calls, ['channels Comments Reactions Messages Coaching', 'start']);
    });
  });

  testWidgets('a visible push that came in the background is fetched on the way back in', (tester) async {
    when(api.getProgram('p1')).thenAnswer(
      (_) async =>
          Program(id: 'p1', name: 'Strength block', perWeek: 2, sessions: const [], createdAt: DateTime.utc(2026)),
    );
    when(api.getProgramActions('p1')).thenAnswer((_) async => []);
    when(api.getProgramBases('p1')).thenAnswer((_) async => []);
    await pump(tester, {'feature-yourCoach': 'on'});
    clearInteractions(api);

    for (final AppLifecycleState state in [.inactive, .hidden, .paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(.resumed));
    // the system showed it; the person opens Heart from its icon instead
    client.pending.add(Push.of({'topic': 'coaching.program_received', 'programId': 'p1'})!);
    for (final AppLifecycleState state in [.hidden, .inactive, .resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpTimes();

    verify(api.getProgram('p1')).called(1);
    expect(client.pending, isEmpty);
  });

  testWidgets('a silent push fetches the one program it names, and nothing else', (tester) async {
    when(api.getProgram('p1')).thenAnswer(
      (_) async =>
          Program(id: 'p1', name: 'Strength block', perWeek: 2, sessions: const [], createdAt: DateTime.utc(2026)),
    );
    when(api.getProgramActions('p1')).thenAnswer((_) async => []);
    when(api.getProgramBases('p1')).thenAnswer((_) async => []);
    await pump(tester, {'feature-yourCoach': 'on'});
    clearInteractions(api);

    client.arrivals.add((push: Push.of({'topic': 'coaching.program_changed', 'programId': 'p1'})!, title: null));
    await tester.pumpTimes();

    verify(api.getProgram('p1')).called(1);
    verifyNever(api.getPrograms());
    expect(find.byKey(AppKeys.pushNote), findsNothing, reason: 'a silent push shows nothing');
  });

  testWidgets("a silent push that someone's devices changed reads that person's devices (#555)", (tester) async {
    when(api.getCryptoDevices(userId: anyNamed('userId'))).thenAnswer((_) async => const CryptoDevices([]));
    await pump(tester, {'feature-yourCoach': 'on'}, keyVault: MemoryKeyVault());
    clearInteractions(api);

    client.arrivals.add((push: Push.of({'topic': 'security.devices_changed', 'userId': 'dana'})!, title: null));
    await tester.pumpTimes();

    verify(api.getCryptoDevices(userId: 'dana')).called(1);
    expect(find.byKey(AppKeys.pushNote), findsNothing, reason: 'a silent push shows nothing');
  });

  testWidgets(
    "a silent push that this device's key queue has something reads it, and another device's doesn't (#555)",
    (
      tester,
    ) async {
      when(
        api.publishCryptoDevice(
          id: anyNamed('id'),
          identityKey: anyNamed('identityKey'),
          signingKey: anyNamed('signingKey'),
          fallbackKey: anyNamed('fallbackKey'),
          vouch: anyNamed('vouch'),
          kind: anyNamed('kind'),
        ),
      ).thenAnswer(
        (invocation) async => CryptoDevice(
          id: invocation.namedArguments[#id] as String,
          userId: 'muffin',
          identityKey: invocation.namedArguments[#identityKey] as String,
          signingKey: invocation.namedArguments[#signingKey] as String,
          fallbackKey: invocation.namedArguments[#fallbackKey] as String,
          createdAt: DateTime.now(),
        ),
      );
      when(api.addOneTimeKeys(any, any)).thenAnswer((_) async => 50);
      when(api.countOneTimeKeys(any)).thenAnswer((_) async => 50);
      when(api.getKeyQueue(any)).thenAnswer((_) async => []);
      await pump(tester, {'feature-yourCoach': 'on'}, keyVault: MemoryKeyVault());
      final deviceId = DeviceKeys.of(tester.element(find.byType(Navigator).first)).deviceId!;
      clearInteractions(api);

      client.arrivals.add((
        push: Push.of({'topic': 'security.queue_waiting', 'deviceId': '01a1b7d4-bdd4-7e28-a0cd-b45015ff37b3'})!,
        title: null,
      ));
      await tester.pumpTimes();
      verifyNever(api.getKeyQueue(any));

      client.arrivals.add((push: Push.of({'topic': 'security.queue_waiting', 'deviceId': deviceId})!, title: null));
      await tester.pumpTimes();

      verify(api.getKeyQueue(deviceId)).called(1);
      expect(find.byKey(AppKeys.pushNote), findsNothing, reason: 'a silent push shows nothing');
    },
  );

  testWidgets("a coach's tap on an accepted invitation opens Coaching's clients", (tester) async {
    // the server's copy of the account, with the entitlement: it arrives
    // through settings sync, which an answered feature sets off
    when(api.registerAccount(any)).thenAnswer((invocation) async {
      final user = invocation.positionalArguments.single as User;
      return User(id: user.id, email: user.email, settings: user.settings, entitlements: ['coach']);
    });
    when(api.getClients(former: anyNamed('former'), cursor: anyNamed('cursor')))
        .thenAnswer((_) async => (items: <ClientSummary>[], cursor: null));
    when(api.getCoachFeed(cursor: anyNamed('cursor')))
        .thenAnswer((_) async => (items: <CoachFeedItem>[], cursor: null));
    when(api.getInvitations(cursor: anyNamed('cursor'))).thenAnswer((_) async => (items: <Invitation>[], cursor: null));
    await pump(tester, {'feature-coachPeople': 'on', 'feature-recaps': 'off'});
    go(tester, '/profile/settings');
    await tester.pumpTimes();

    client.taps.add(Push.of({'topic': 'coaching.invitation_accepted'})!);
    await tester.pumpTimes();

    expect(find.byType(ClientsPage), findsOneWidget);
  });

  testWidgets('a tap on a push about nothing this build can open leaves the app where it was', (tester) async {
    await pump(tester, {'feature-yourCoach': 'on'});
    go(tester, '/profile/settings');
    await tester.pumpTimes();

    client.taps.add(Push.of({'topic': 'workout.shared', 'workoutId': 'w1'})!);
    await tester.pumpTimes();

    expect(find.byType(SettingsPage), findsOneWidget);
  });

  testWidgets("a reaction to a workout reads that workout's reactions, and its tap opens History (#580)", (
    tester,
  ) async {
    await pump(tester, {'feature-yourCoach': 'on'});
    go(tester, '/profile/settings');
    await tester.pumpTimes();

    client.arrivals.add((
      push: Push.of({'topic': 'reaction.created', 'targetType': 'workout', 'targetId': 'w1'})!,
      title: 'Alex reacted to your workout',
    ));
    await tester.pumpTimes();
    verify(api.getReactions(ReactionTarget.workout, 'w1', limit: anyNamed('limit'))).called(1);

    // one on a set has nowhere in this build: nothing is read for it
    client.arrivals.add((
      push: Push.of({'topic': 'reaction.created', 'targetType': 'exercise_set', 'targetId': 's1'})!,
      title: null,
    ));
    await tester.pumpTimes();
    verifyNever(api.getReactions(any, 's1', limit: anyNamed('limit')));

    client.taps.add(Push.of({'topic': 'reaction.created', 'targetType': 'workout', 'targetId': 'w1'})!);
    await tester.pumpTimes();

    expect(find.byType(HistoryPage), findsOneWidget);
  });

  group('Settings › Notifications (#554)', () {
    testWidgets('on, the row opens the topics the server lists, its own words and all', (tester) async {
      await pump(tester, {'feature-yourCoach': 'on'});
      go(tester, '/profile/settings');
      await tester.pumpTimes();

      await tester.tapByKey(AppKeys.pushSettings);
      await tester.pumpTimes();

      expect(find.byType(PushSettingsPage), findsOneWidget);
      expect(find.text('Messages'), findsOneWidget);
      expect(find.text('Weekly summary'), findsOneWidget);
      expect(find.text('System settings'), findsOneWidget);
    });

    testWidgets('a choice reaches the server', (tester) async {
      await pump(tester, {'feature-yourCoach': 'on'});
      go(tester, '/profile/settings/notifications');
      await tester.pumpTimes();

      await tester.tap(
        find.descendant(of: find.byKey(const ValueKey('pushTopic-coaching.message')), matching: find.text('Off')),
      );
      await tester.pumpTimes();

      verify(api.setPushSetting('coaching.message', 'off')).called(1);
    });

    testWidgets('a topic has its switch at the end of its row (#735)', (tester) async {
      await pump(tester, {'feature-yourCoach': 'on'});
      go(tester, '/profile/settings/notifications');
      await tester.pumpTimes();
      final topic = find.byKey(const ValueKey('pushTopic-coaching.message'));
      final title = tester.getRect(find.descendant(of: topic, matching: find.text('Messages')));
      final pick = tester.getRect(find.descendant(of: topic, matching: find.byType(SettingSwitcher<String>)));
      expect(pick.left, greaterThan(title.right));
      expect(pick.right, closeTo(tester.getRect(topic).right - 16, 1));
      expect(pick.top, lessThan(title.bottom + 24));
    });

    testWidgets('segments that fit no row are a menu (#735)', (tester) async {
      when(api.getPushSettings()).thenAnswer(
        (_) async => PushSettings(
          topics: [
            PushSetting(
              topic: 'coaching.message',
              group: 'coaching',
              name: 'Messages',
              description: 'When someone you train with writes to you',
              delivery: 'instant',
              options: ['instant', 'daily', 'off'],
            ),
          ],
        ),
      );
      await pump(tester, {'feature-yourCoach': 'on'});
      go(tester, '/profile/settings/notifications');
      await tester.pumpTimes();
      tester.view.physicalSize = const Size(360, 2400);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpTimes();
      tester.takeException();
      final topic = find.byKey(const ValueKey('pushTopic-coaching.message'));
      expect(find.descendant(of: topic, matching: find.byType(SettingSwitcher<String>)), findsNothing);

      await tester.tap(find.descendant(of: topic, matching: find.text('Instant')));
      await tester.pumpTimes();
      await tester.tap(find.text('Off').last);
      await tester.pumpTimes();
      verify(api.setPushSetting('coaching.message', 'off', connectionId: null)).called(1);
    });

    testWidgets('with no room beside its name, the switch goes below (#735)', (tester) async {
      await pump(tester, {'feature-yourCoach': 'on'});
      go(tester, '/profile/settings/notifications');
      await tester.pumpTimes();
      tester.view.physicalSize = const Size(360, 2400);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpTimes();
      // what else is on the page overflows at this size in the test font
      tester.takeException();
      final topic = find.byKey(const ValueKey('pushTopic-coaching.message'));
      final words = tester.getRect(
        find.descendant(of: topic, matching: find.text('When someone you train with writes to you')),
      );
      final pick = tester.getRect(find.descendant(of: topic, matching: find.byType(SettingSwitcher<String>)));
      expect(pick.top, greaterThanOrEqualTo(words.bottom));
    });

    testWidgets('the list keeps to a readable width on a tablet', (tester) async {
      await pump(tester, {'feature-yourCoach': 'on'});
      go(tester, '/profile/settings/notifications');
      await tester.pumpTimes();

      final list = tester.getSize(find.descendant(of: find.byType(PushSettingsPage), matching: find.byType(ListView)));
      expect(list.width, lessThanOrEqualTo(480));
    });

    group('for one person (heart-api#416)', () {
      setUp(() {
        when(api.getConnections()).thenAnswer(
          (_) async => [
            Connection(
              targetId: 'alex',
              role: .student,
              domain: .fitness,
              status: .active,
              createdAt: DateTime.utc(2026, 11, 8),
              connectionId: 'c1',
              acceptedAt: DateTime.utc(2026, 11, 8),
            ),
          ],
        );
      });

      PushSetting setting(String topic, List<String> perPersonAs) {
        return PushSetting(
          topic: topic,
          group: 'coaching',
          name: topic,
          description: 'About $topic',
          delivery: 'instant',
          options: ['instant', 'off'],
          perPersonAs: perPersonAs,
        );
      }

      testWidgets('each person is named as everywhere else', (tester) async {
        Connection coach(String id, {String? name, int day = 8}) => Connection(
          targetId: 'coach-$id',
          role: .student,
          domain: .fitness,
          status: .active,
          createdAt: DateTime.utc(2026, 11, day, 12),
          connectionId: id,
          acceptedAt: DateTime.utc(2026, 11, day, 12),
          name: name,
        );
        when(api.getConnections()).thenAnswer(
          (_) async => [coach('c1', name: 'Kit G.'), coach('c2'), coach('c3'), coach('c4', day: 1)],
        );
        when(api.getPushSettings()).thenAnswer(
          (_) async => PushSettings(
            topics: [
              setting('coaching.message', ['coach', 'student', 'peer']),
            ],
          ),
        );
        await pump(tester, {'feature-yourCoach': 'on', 'coachName-c1': 'Old name', 'coachName-c2': 'Alex'});
        go(tester, '/profile/settings/notifications');
        await tester.pumpTimes();

        expect(find.text('Kit G.'), findsOneWidget, reason: "their profile's, over the invitation's");
        expect(find.text('Alex'), findsOneWidget);
        // two with no name anywhere, told apart by since when (#753)
        expect(find.text('Coach since Nov 8, 2026'), findsOneWidget);
        expect(find.text('Coach since Nov 1, 2026'), findsOneWidget);
        expect(find.text('Your coach'), findsNothing);
      });

      testWidgets("a coach is offered only the topics a student's side can choose for them", (tester) async {
        when(api.getPushSettings()).thenAnswer(
          (_) async => PushSettings(
            topics: [
              setting('coaching.message', ['coach', 'student', 'peer']),
              setting('coaching.program_received', ['student']),
              // a coach's alone, and one chosen only for everyone
              setting('coaching.workout_digest', ['coach']),
              setting('coaching.invitation_accepted', []),
              // a side this build has never heard of
              setting('coaching.weekly_summary', ['mentor']),
            ],
          ),
        );
        await pump(tester, {'feature-yourCoach': 'on'});
        go(tester, '/profile/settings/notifications');
        await tester.pumpTimes();

        await tester.tap(find.byKey(const ValueKey('pushPerson-c1')));
        await tester.pumpTimes();

        expect(find.byKey(const ValueKey('pushPersonTopic-coaching.message')), findsOneWidget);
        expect(find.byKey(const ValueKey('pushPersonTopic-coaching.program_received')), findsOneWidget);
        expect(find.byKey(const ValueKey('pushPersonTopic-coaching.workout_digest')), findsNothing);
        expect(find.byKey(const ValueKey('pushPersonTopic-coaching.invitation_accepted')), findsNothing);
        expect(find.byKey(const ValueKey('pushPersonTopic-coaching.weekly_summary')), findsNothing);
      });

      testWidgets('nobody is offered when no topic can be chosen from their side', (tester) async {
        when(api.getPushSettings()).thenAnswer(
          (_) async => PushSettings(
            topics: [
              setting('coaching.workout_digest', ['coach']),
              setting('coaching.invitation_accepted', []),
            ],
          ),
        );
        await pump(tester, {'feature-yourCoach': 'on'});
        go(tester, '/profile/settings/notifications');
        await tester.pumpTimes();

        expect(find.byKey(const ValueKey('pushTopic-coaching.workout_digest')), findsOneWidget);
        expect(find.byKey(const ValueKey('pushPerson-c1')), findsNothing);
        // on the page: beside it, Settings' list has a People row of its own
        expect(find.descendant(of: find.byType(PushSettingsPage), matching: find.text('People')), findsNothing);
      });
    });

    testWidgets('a failed read says so and offers to try again', (tester) async {
      when(api.getPushSettings()).thenThrow({'error': 'unavailable'});
      await pump(tester, {'feature-yourCoach': 'on'});
      go(tester, '/profile/settings/notifications');
      await tester.pumpTimes();

      expect(find.text("Your notification settings didn't make it here."), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    });
  });
}

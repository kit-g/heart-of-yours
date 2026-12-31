import 'dart:async';

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/presentation/navigation/router/router.dart';
import 'package:heart/presentation/routes/login/login.dart';
import 'package:heart/presentation/routes/profile/profile.dart';
import 'package:heart/presentation/routes/settings/settings.dart' show PeoplePage;
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

/// A coach's invitation, from the student's side (#553): the link opens the
/// ask, and the answer lands; Settings then holds the coach.
void main() {
  late MockLocalDatabase db;
  late MockApi api;
  late MockCdn cdn;
  late HeartRouter router;

  const token = '9kAxjMgFcH8wAlbJUwiesRT-ZcvQ2_KOJe4mC645glM';

  Connection coach({ConnectionStatus status = .active, List<String> shares = const [], String? name}) => Connection(
    targetId: 'alex',
    role: .student,
    domain: .fitness,
    status: status,
    createdAt: DateTime.utc(2026, 11, 8),
    connectionId: 'c1',
    acceptedAt: DateTime.utc(2026, 11, 8),
    shares: shares,
    name: name,
  );

  setUp(() {
    db = MockLocalDatabase();
    api = MockApi();
    cdn = MockCdn();
    router = HeartRouter();
    stubStartup(db, api);
    when(api.getConnections()).thenAnswer((_) async => []);
    when(api.getHiddenWorkouts()).thenAnswer((_) async => []);
    when(api.getBlocks(cursor: anyNamed('cursor'))).thenAnswer((_) async => (items: <BlockedPerson>[], cursor: null));
    when(api.previewInvitation(token)).thenAnswer(
      (_) async => InvitationPreview.fromJson({'inviterName': 'Alex', 'good': true}),
    );
  });

  /// Wide: under the test font the page's longer lines and Settings overflow a
  /// phone, as the a11y harness's sweep knows.
  Future<void> pump(
    WidgetTester tester, {
    Map<String, Object> prefs = const {},
    bool signedIn = true,
    AnalyticsService? analytics,
  }) async {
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
      router: router,
      analytics: switch (analytics) {
        final AnalyticsService service => Analytics(service: service),
        null => null,
      },
      firebaseAuth: switch (signedIn) {
        true => MockFirebaseAuth(
          mockUser: MockUser(uid: 'muffin', email: 'muffin@test'),
          signedIn: true,
        ),
        false => MockFirebaseAuth(signedIn: false),
      },
      settle: false,
    );
    await tester.pumpTimes();
  }

  Preferences preferencesOf(WidgetTester tester) => Preferences.of(tester.element(find.byType(Scaffold).first));

  testWidgets('accepting shares only what was chosen, turns Your coach on, and remembers who and their key', (
    tester,
  ) async {
    when(api.acceptInvitation(token, any)).thenAnswer((_) async => AcceptedInvitation(coach(shares: ['goals'])));
    final recorded = RecordedAnalytics();
    await pump(tester, analytics: recorded);

    router.openInvitation(token, fingerprint: 'fp22chars');
    await tester.pumpTimes();
    expect(find.text('Alex would like to coach you'), findsOneWidget);
    // the coach's assistant is no part of accepting: it stays off until asked for in Settings (#583)
    expect(find.textContaining('assistant'), findsNothing);

    await tester.tapByKey(AppKeys.invitationShareGoals);
    await tester.pumpTimes();
    await tester.ensureVisible(find.byKey(AppKeys.invitationAccept));
    await tester.tapByKey(AppKeys.invitationAccept);
    await tester.pumpTimes();

    verify(api.acceptInvitation(token, {ConnectionShare.goals})).called(1);
    final preferences = preferencesOf(tester);
    expect(preferences.isOn(.yourCoach), isTrue);
    expect(preferences.coachName('c1'), 'Alex');
    expect(preferences.coachFingerprint('c1'), 'fp22chars');
    expect(find.byType(ProfilePage), findsOneWidget);
    expect(find.text('Alex is your coach now'), findsOneWidget);
    // the yes counted twice over: as an answer to the invitation, and as the ask's yes to Your coach
    expect(recorded.of('invitation_answered'), [
      {'accepted': 'true'},
    ]);
    expect(recorded.of('feature_switched'), [
      {'feature': 'yourCoach', 'on': 'true', 'source': 'ask'},
    ]);
  });

  testWidgets('#939r3-6 with Body off, what a coach never sees says nothing of check-ins', (tester) async {
    await pump(tester);
    router.openInvitation(token, fingerprint: 'fp22chars');
    await tester.pumpTimes();
    expect(find.textContaining('check-in', skipOffstage: false), findsNothing);
    expect(
      find.text('Your health data, progress photos, why you skipped, or your email address', skipOffstage: false),
      findsOneWidget,
    );
  });

  testWidgets("#939r11-10 with Body on where it can't run, what a coach never sees says nothing of check-ins", (
    tester,
  ) async {
    // Body on, on a device that keeps no keys: Body isn't there
    await pump(tester, prefs: {'feature-body': 'on'});
    router.openInvitation(token, fingerprint: 'fp22chars');
    await tester.pumpTimes();
    expect(find.textContaining('check-in', skipOffstage: false), findsNothing);
  });

  testWidgets('a link that is no longer good says so, and offers no answer', (tester) async {
    when(api.previewInvitation('gone')).thenAnswer((_) async => InvitationPreview.fromJson({'good': false}));
    await pump(tester);

    router.openInvitation('gone');
    await tester.pumpTimes();

    expect(find.text('This invitation is no longer good'), findsOneWidget);
    expect(find.byKey(AppKeys.invitationAccept), findsNothing);
  });

  testWidgets('declining is a no to Your coach: off, with the one notice', (tester) async {
    when(api.declineInvitation(token)).thenAnswer((_) async {});
    await pump(tester);

    router.openInvitation(token);
    await tester.pumpTimes();
    await tester.ensureVisible(find.byKey(AppKeys.invitationDecline));
    await tester.tapByKey(AppKeys.invitationDecline);
    await tester.pumpTimes();

    verify(api.declineInvitation(token)).called(1);
    expect(preferencesOf(tester).featureAnswer(.yourCoach), FeatureAnswer.off);
    expect(find.text('You can always turn this on in Settings › Features.'), findsOneWidget);
  });

  testWidgets('a decline that answers after the page has gone is still a no, and not a failure (#775)', (
    tester,
  ) async {
    final answer = Completer<void>();
    when(api.declineInvitation(token)).thenAnswer((_) => answer.future);
    await pump(tester);

    router.openInvitation(token);
    await tester.pumpTimes();
    await tester.ensureVisible(find.byKey(AppKeys.invitationDecline));
    await tester.tapByKey(AppKeys.invitationDecline);
    router.config.go('/profile');
    await tester.pumpTimes();
    expect(find.byKey(AppKeys.invitationDecline), findsNothing);

    answer.complete();
    await tester.pumpTimes();

    expect(tester.takeException(), isNull);
    expect(preferencesOf(tester).featureAnswer(.yourCoach), FeatureAnswer.off);
    expect(find.text("That didn't go through. Try again."), findsNothing);
  });

  testWidgets('closing the ask is a dismissal, which reads as no', (tester) async {
    await pump(tester);

    router.openInvitation(token);
    await tester.pumpTimes();
    await tester.tap(find.byType(CloseButton));
    await tester.pumpTimes();

    expect(preferencesOf(tester).featureAnswer(.yourCoach), FeatureAnswer.off);
    verifyNever(api.declineInvitation(any));
  });

  testWidgets("an earlier coach's yes stays a yes when another invitation is declined", (tester) async {
    when(api.declineInvitation(token)).thenAnswer((_) async {});
    await pump(tester, prefs: {'feature-yourCoach': 'on'});

    router.openInvitation(token);
    await tester.pumpTimes();
    await tester.ensureVisible(find.byKey(AppKeys.invitationDecline));
    await tester.tapByKey(AppKeys.invitationDecline);
    await tester.pumpTimes();

    expect(preferencesOf(tester).isOn(.yourCoach), isTrue);
  });

  testWidgets('a second link over the first is its own page, with its own coach', (tester) async {
    when(api.previewInvitation('other')).thenAnswer(
      (_) async => InvitationPreview.fromJson({'inviterName': 'Bea', 'good': true}),
    );
    await pump(tester);

    router.openInvitation(token);
    await tester.pumpTimes();
    expect(find.text('Alex would like to coach you'), findsOneWidget);

    router.openInvitation('other');
    await tester.pumpTimes();
    expect(find.text('Bea would like to coach you'), findsOneWidget);
    expect(find.text('Alex would like to coach you'), findsNothing);
  });

  testWidgets('a preview that fails to load is not called dead, and can be tried again', (tester) async {
    var calls = 0;
    when(api.previewInvitation(token)).thenAnswer((_) async {
      if (calls++ == 0) throw StateError('offline');
      return InvitationPreview.fromJson({'inviterName': 'Alex', 'good': true});
    });
    await pump(tester);

    router.openInvitation(token);
    await tester.pumpTimes();
    expect(find.text("Couldn't open this invitation"), findsOneWidget);
    expect(find.text('This invitation is no longer good'), findsNothing);

    await tester.tapByKey(AppKeys.invitationRetry);
    await tester.pumpTimes();
    expect(find.text('Alex would like to coach you'), findsOneWidget);
  });

  testWidgets('a crafted token opens nothing and sends nothing', (tester) async {
    await pump(tester);

    router.openInvitation('../../v1/accounts/x');
    await tester.pumpTimes();

    expect(find.byKey(AppKeys.invitationPage), findsNothing);
    verifyNever(api.previewInvitation(any));
  });

  testWidgets('blocking whoever sent it', (tester) async {
    when(api.blockInviter(token)).thenAnswer((_) async {});
    await pump(tester);

    router.openInvitation(token);
    await tester.pumpTimes();
    await tester.ensureVisible(find.byKey(AppKeys.invitationBlock));
    await tester.tapByKey(AppKeys.invitationBlock);
    await tester.pumpTimes();

    verify(api.blockInviter(token)).called(1);
    expect(find.text("Blocked. They can't invite you again."), findsOneWidget);
  });

  testWidgets('without an account, the one way forward is making one, and the link is kept', (tester) async {
    await pump(tester, signedIn: false);

    router.openInvitation(token, fingerprint: 'fp');
    await tester.pumpTimes();
    expect(find.byKey(AppKeys.invitationAccept), findsNothing);
    await tester.ensureVisible(find.byKey(AppKeys.invitationMakeAccount));
    await tester.tapByKey(AppKeys.invitationMakeAccount);
    await tester.pumpTimes();

    expect(find.byType(LoginPage), findsOneWidget);
    expect(preferencesOf(tester).pendingInvitation, (token: token, fingerprint: 'fp'));
    verifyNever(api.acceptInvitation(any, any));
  });

  testWidgets('a link kept while making an account opens again once there is one', (tester) async {
    await pump(
      tester,
      prefs: {
        'pendingInvitation': [token, 'fp'],
      },
    );

    expect(find.byKey(AppKeys.invitationPage), findsOneWidget);
    expect(preferencesOf(tester).pendingInvitation, isNull);
  });

  group('Settings › People', () {
    Future<void> openPeople(WidgetTester tester) async {
      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pumpTimes();
      await tester.ensureVisible(find.byKey(AppKeys.people));
      await tester.tapByKey(AppKeys.people);
      await tester.pumpTimes();
    }

    /// Rename and Leave sit in the card's menu (#819).
    Future<void> fromMenu(WidgetTester tester, Key item) async {
      await tester.tapByKey(AppKeys.yourCoachMenu('c1'));
      await tester.pumpTimes();
      await tester.tapByKey(item);
    }

    testWidgets("a coach's name is their profile's now, over the one their invitation showed", (tester) async {
      when(api.getConnections()).thenAnswer((_) async => [coach(name: 'Alex Rivera')]);
      await pump(tester, prefs: {'feature-yourCoach': 'on', 'coachName-c1': 'Alex'});
      await openPeople(tester);

      await tester.scrollUntilVisible(find.byKey(AppKeys.yourCoach('c1')), 200, scrollable: _peopleScroll);
      expect(
        find.descendant(of: find.byKey(AppKeys.yourCoach('c1')), matching: find.text('Alex Rivera')),
        findsOneWidget,
      );
    });

    testWidgets("the coach's assistant reads nothing until the student says so, and stops when they say so (#583)", (
      tester,
    ) async {
      Connection sharing(Iterable<String> shares) => Connection(
        targetId: 'alex',
        role: .student,
        domain: .fitness,
        status: .active,
        createdAt: DateTime.utc(2026, 11, 8),
        connectionId: 'c1',
        acceptedAt: DateTime.utc(2026, 11, 8),
        name: 'Alex',
        shares: [...shares],
      );
      // a share a newer server added rides along untouched
      when(api.getConnections()).thenAnswer(
        (_) async => [
          sharing(['goals', 'somethingNew']),
        ],
      );
      when(api.setConnectionShares('c1', any)).thenAnswer((invocation) async {
        return sharing(invocation.positionalArguments.last as Set<String>);
      });
      await pump(tester, prefs: {'feature-yourCoach': 'on'});
      await openPeople(tester);
      final assistant = find.byKey(AppKeys.yourCoachShare('c1', 'assistant'));
      await tester.scrollUntilVisible(assistant, 200, scrollable: _peopleScroll);

      expect(tester.widget<SwitchListTile>(assistant).value, isFalse, reason: 'off until they turn it on');
      // true to what the server hands the assistant: workout notes are among what a coach sees
      expect(
        find.text('It reads what your coach already sees, workout notes included. Never your messages.'),
        findsOneWidget,
      );
      verifyNever(api.setConnectionShares(any, any));

      await tester.tap(assistant);
      await tester.pumpTimes();
      verify(api.setConnectionShares('c1', {'goals', 'assistant', 'somethingNew'})).called(1);
      expect(tester.widget<SwitchListTile>(assistant).value, isTrue);

      await tester.tap(assistant);
      await tester.pumpTimes();
      verify(api.setConnectionShares('c1', {'goals', 'somethingNew'})).called(1);
      expect(tester.widget<SwitchListTile>(assistant).value, isFalse);
    });

    testWidgets("while a share is on its way the card's switches wait, so a second tap cannot put it back (#583)", (
      tester,
    ) async {
      Connection sharing(Iterable<String> shares) => Connection(
        targetId: 'alex',
        role: .student,
        domain: .fitness,
        status: .active,
        createdAt: DateTime.utc(2026, 11, 8),
        connectionId: 'c1',
        acceptedAt: DateTime.utc(2026, 11, 8),
        name: 'Alex',
        shares: [...shares],
      );
      when(api.getConnections()).thenAnswer(
        (_) async => [
          sharing(['history', 'goals', 'assistant']),
        ],
      );
      final slow = Completer<void>();
      final sent = <Set<String>>[];
      when(api.setConnectionShares('c1', any)).thenAnswer((invocation) async {
        final shares = invocation.positionalArguments.last as Set<String>;
        sent.add(shares);
        if (sent.length == 1) await slow.future;
        return sharing(shares);
      });
      await pump(tester, prefs: {'feature-yourCoach': 'on'});
      await openPeople(tester);
      final assistant = find.byKey(AppKeys.yourCoachShare('c1', 'assistant'));
      final goals = find.byKey(AppKeys.yourCoachShare('c1', 'goals'));
      await tester.scrollUntilVisible(assistant, 200, scrollable: _peopleScroll);

      await tester.tap(assistant);
      await tester.pump();
      expect(tester.widget<SwitchListTile>(goals).onChanged, isNull, reason: 'one change at a time');
      await tester.tap(goals, warnIfMissed: false);
      await tester.pump();
      expect(sent, hasLength(1));

      slow.complete();
      await tester.pumpTimes();
      expect(tester.widget<SwitchListTile>(assistant).value, isFalse);
      await tester.tap(goals);
      await tester.pumpTimes();

      expect(sent, [
        {'history', 'goals'},
        {'history'},
      ]);
    });

    testWidgets('back in the app with the page up, what each coach is shown is read again (#583)', (tester) async {
      when(api.getConnections()).thenAnswer((_) async => []);
      await pump(tester, prefs: {'feature-yourCoach': 'on'});
      await openPeople(tester);
      clearInteractions(api);

      for (final AppLifecycleState state in [.inactive, .hidden, .paused, .hidden, .inactive, .resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpTimes();

      verify(api.getConnections()).called(greaterThanOrEqualTo(1));
    });

    testWidgets('a student names their coach, and takes the name back (#753)', (tester) async {
      Connection named(String? name) => Connection(
        targetId: 'alex',
        role: .student,
        domain: .fitness,
        status: .active,
        createdAt: DateTime.utc(2026, 11, 8),
        connectionId: 'c1',
        acceptedAt: DateTime.utc(2026, 11, 8),
        // taken back: to what they go by in Heart
        name: name ?? 'Whiskers',
        namedByYou: name != null,
        nameSetByYou: name != null,
        fallbackName: switch (name) {
          null => null,
          String() => 'Whiskers',
        },
      );
      when(api.getConnections()).thenAnswer((_) async => [named(null)]);
      when(api.nameConnection('c1', any)).thenAnswer((invocation) async {
        return named(invocation.positionalArguments.last as String?);
      });
      await pump(tester, prefs: {'feature-yourCoach': 'on'});
      await openPeople(tester);
      final card = find.byKey(AppKeys.yourCoach('c1'));
      await tester.scrollUntilVisible(card, 200, scrollable: _peopleScroll);
      expect(find.descendant(of: card, matching: find.text('Whiskers')), findsOneWidget);

      await fromMenu(tester, AppKeys.yourCoachRename('c1'));
      await tester.pumpTimes();
      expect(find.text('Only you see this name.'), findsOneWidget);
      expect(find.byKey(AppKeys.personNameRemove), findsNothing, reason: 'Whiskers is the name they go by');
      await tester.enterText(find.byKey(AppKeys.personNameField), ' Coach W ');
      await tester.pump();
      await tester.tapByKey(AppKeys.personNameSave);
      await tester.pumpTimes();

      verify(api.nameConnection('c1', 'Coach W')).called(1);
      expect(find.byKey(AppKeys.personNameField), findsNothing, reason: 'the dialog closed');
      expect(find.descendant(of: card, matching: find.text('Coach W')), findsOneWidget);
      expect(find.byTooltip('Message Coach W'), findsOneWidget, reason: 'wherever the card names them');

      await fromMenu(tester, AppKeys.yourCoachRename('c1'));
      await tester.pumpTimes();
      expect(tester.widget<TextField>(find.byKey(AppKeys.personNameField)).controller?.text, 'Coach W');
      await tester.tapByKey(AppKeys.personNameRemove);
      await tester.pumpTimes();

      verify(api.nameConnection('c1', null)).called(1);
      expect(find.descendant(of: card, matching: find.text('Whiskers')), findsOneWidget);
      expect(find.text('Coach W'), findsNothing);
    });

    testWidgets('a name that does not save says so, and the dialog stays (#753)', (tester) async {
      when(api.getConnections()).thenAnswer((_) async => [coach(name: 'Whiskers')]);
      when(api.nameConnection('c1', any)).thenThrow(Exception('unavailable'));
      await pump(tester, prefs: {'feature-yourCoach': 'on'});
      await openPeople(tester);
      await tester.scrollUntilVisible(find.byKey(AppKeys.yourCoach('c1')), 200, scrollable: _peopleScroll);

      await fromMenu(tester, AppKeys.yourCoachRename('c1'));
      await tester.pumpTimes();
      await tester.enterText(find.byKey(AppKeys.personNameField), 'Coach W');
      await tester.pump();
      await tester.tapByKey(AppKeys.personNameSave);
      await tester.pumpTimes();

      expect(find.byKey(AppKeys.personNameField), findsOneWidget);
      expect(find.text('Coach W'), findsOneWidget, reason: 'only in the field: nothing was renamed');
    });

    testWidgets('two coaches with no name at all are told apart by when they became one (#753)', (tester) async {
      Connection nameless(String id, DateTime since) => Connection(
        targetId: id,
        role: .student,
        domain: .fitness,
        status: .active,
        createdAt: since,
        connectionId: id,
        acceptedAt: since,
      );
      when(api.getConnections()).thenAnswer(
        (_) async => [nameless('a', DateTime.utc(2026, 11, 1, 12)), nameless('b', DateTime.utc(2026, 11, 8, 12))],
      );
      await pump(tester, prefs: {'feature-yourCoach': 'on'});
      await openPeople(tester);
      await tester.scrollUntilVisible(find.byKey(AppKeys.yourCoach('b')), 200, scrollable: _peopleScroll);

      expect(
        find.descendant(of: find.byKey(AppKeys.yourCoach('a')), matching: find.text('Coach since Nov 1, 2026')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byKey(AppKeys.yourCoach('b')), matching: find.text('Coach since Nov 8, 2026')),
        findsOneWidget,
      );
    });

    testWidgets('each coach by the name their invitation showed, and leaving one is asked once', (tester) async {
      when(api.getConnections()).thenAnswer((_) async => [coach()]);
      when(api.endConnection('c1')).thenAnswer((_) async {});
      final recorded = RecordedAnalytics();
      await pump(tester, prefs: {'feature-yourCoach': 'on', 'coachName-c1': 'Alex'}, analytics: recorded);
      await openPeople(tester);

      await tester.scrollUntilVisible(find.byKey(AppKeys.yourCoach('c1')), 200, scrollable: _peopleScroll);
      expect(find.descendant(of: find.byKey(AppKeys.yourCoach('c1')), matching: find.text('Alex')), findsOneWidget);

      await fromMenu(tester, AppKeys.yourCoachLeave('c1'));
      await tester.pumpTimes();
      expect(find.text('Leave Alex?'), findsOneWidget);
      await tester.tapByKey(AppKeys.yourCoachLeaveConfirm);
      await tester.pumpTimes();

      verify(api.endConnection('c1')).called(1);
      expect(find.byKey(AppKeys.yourCoach('c1')), findsNothing);
      expect(recorded.of('coaching_changed'), [
        {'role': 'student', 'coaching_action': 'ended'},
      ]);
    });

    testWidgets('turning Your coach off pauses the coach, and on resumes them', (tester) async {
      var status = ConnectionStatus.active;
      when(api.getConnections()).thenAnswer((_) async => [coach(status: status)]);
      when(api.setConnectionStatus('c1', any)).thenAnswer((invocation) async {
        status = invocation.positionalArguments[1] as ConnectionStatus;
        return coach(status: status);
      });
      final recorded = RecordedAnalytics();
      await pump(tester, prefs: {'feature-yourCoach': 'on'}, analytics: recorded);
      expect(recorded.property('coaching_role'), [
        'student',
      ], reason: 'coached, once the coach is read, and never a role before');

      preferencesOf(tester).setFeature(.yourCoach, on: false);
      await tester.pumpTimes();
      expect(status, ConnectionStatus.paused);

      preferencesOf(tester).setFeature(.yourCoach, on: true);
      await tester.pumpTimes();
      expect(status, ConnectionStatus.active);
      // the switch's own pause and resume, counted as the student's
      expect(recorded.of('coaching_changed'), [
        {'role': 'student', 'coaching_action': 'paused'},
        {'role': 'student', 'coaching_action': 'resumed'},
      ]);
      expect(recorded.property('coaching_role'), ['student', 'none', 'student']);
    });

    testWidgets('a pause that fails is owed, and goes through on a later try', (tester) async {
      var fail = true;
      when(api.getConnections()).thenAnswer((_) async => [coach()]);
      when(api.setConnectionStatus('c1', ConnectionStatus.paused)).thenAnswer((_) async {
        if (fail) throw StateError('offline');
        return coach(status: .paused);
      });
      await pump(tester, prefs: {'feature-yourCoach': 'on'});

      preferencesOf(tester).setFeature(.yourCoach, on: false);
      await tester.pumpTimes();
      expect(preferencesOf(tester).coachPauseOwed, isTrue);

      fail = false;
      // anything that tells the presenter again: here, another answer elsewhere
      preferencesOf(tester).setFeature(.recaps, on: false);
      await tester.pumpTimes();
      expect(preferencesOf(tester).coachPauseOwed, isFalse);
    });

    testWidgets('a coach can be left with Your coach off', (tester) async {
      when(api.getConnections()).thenAnswer((_) async => [coach(status: .paused)]);
      when(api.endConnection('c1')).thenAnswer((_) async {});
      await pump(tester, prefs: {'feature-yourCoach': 'off', 'coachName-c1': 'Alex'});
      await openPeople(tester);

      await tester.scrollUntilVisible(find.byKey(AppKeys.yourCoach('c1')), 200, scrollable: _peopleScroll);
      await fromMenu(tester, AppKeys.yourCoachLeave('c1'));
      await tester.pumpTimes();
      await tester.tapByKey(AppKeys.yourCoachLeaveConfirm);
      await tester.pumpTimes();

      verify(api.endConnection('c1')).called(1);
    });

    testWidgets('a block shows with the way to lift it, once Your coach has been asked about', (tester) async {
      when(api.getBlocks(cursor: anyNamed('cursor'))).thenAnswer(
        (_) async => (
          items: [
            BlockedPerson.fromJson({'id': 'alex', 'name': 'Alex', 'since': '2026-11-07T21:05:35Z'}),
          ],
          cursor: null,
        ),
      );
      when(api.liftBlock('alex')).thenAnswer((_) async {});
      await pump(tester, prefs: {'feature-yourCoach': 'off'});
      await openPeople(tester);

      await tester.scrollUntilVisible(find.byKey(AppKeys.yourCoachUnblock('alex')), 200, scrollable: _peopleScroll);
      await tester.tapByKey(AppKeys.yourCoachUnblock('alex'));
      await tester.pumpTimes();

      verify(api.liftBlock('alex')).called(1);
      expect(find.byKey(AppKeys.yourCoachUnblock('alex')), findsNothing);
    });

    testWidgets('never invited: no People row, and no blocks are asked of the server', (tester) async {
      await pump(tester);
      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pumpTimes();
      expect(find.byKey(AppKeys.people), findsNothing);
      verifyNever(api.getBlocks(cursor: anyNamed('cursor')));
    });
  });

  testWidgets('our own links in a message open here; anything else is the browser\'s', (tester) async {
    await pump(tester);
    final context = tester.element(find.byType(Scaffold).first);

    const domain = 'heart-of.me';
    bool open(Uri uri, {String domain = domain}) => router.openOwnLink(context, uri, domain: domain);
    expect(open(.https(domain, '/privacy.html')), isFalse, reason: 'the site\'s own page');
    expect(open(.https(domain, '/')), isFalse, reason: 'the site');
    expect(open(.https('example.com', '/invite.html', {'t': token})), isFalse);
    expect(open(.https(domain, '/workout', {'from': '/start'})), isFalse, reason: 'a link that would run a command');
    expect(open(.https(domain, '/exercises/no-such-exercise')), isFalse, reason: 'nothing here to show');

    expect(open(.https(domain, '/invite.html', {'t': token}), domain: 'Heart-of.me'), isTrue);
    await tester.pumpTimes();
    expect(find.text('Alex would like to coach you'), findsOneWidget);
  });
}

/// People's own list: beside it on a wide window, Settings' list scrolls too
/// (#897).
final _peopleScroll = find.descendant(of: find.byType(PeoplePage), matching: find.byType(Scrollable)).first;

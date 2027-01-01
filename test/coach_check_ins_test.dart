import 'dart:async';

import 'package:clock/clock.dart';

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:heart/presentation/routes/coaching/coaching.dart';
import 'package:heart/presentation/widgets/redacted.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';
import 'support/sam_phone.dart';

/// Check-ins on the coach's side (#910), on the whole app: a client's page,
/// the schedule editor, and what the client sent.
void main() {
  late MockLocalDatabase db;
  late MockApi api;
  late MockCdn cdn;
  late Map<String, StoredEntry> held;
  late Map<String, SealedEntry> server;
  late Map<String, StoredCheckInItem> sent;

  final coach = Connection(
    targetId: 'sam',
    role: .coach,
    domain: .fitness,
    status: .active,
    createdAt: DateTime.utc(2026, 11, 8),
    connectionId: 'c-sam',
    acceptedAt: DateTime.utc(2026, 11, 8),
    name: 'Sam',
  );
  final thread = Thread(id: 't1', connectionId: 'c-sam', otherId: 'sam', otherName: 'Sam');
  final sam = ClientSummary(connectionId: 'c-sam', studentId: 'sam', name: 'Sam', status: 'active');

  const weight = KnownField(.bodyWeight);

  /// This device as the server lists it, once [publishesOwn] said so; and
  /// Sam's phone, once [openedCheckIns] started it.
  CryptoDevice? ownDevice;
  CryptoDevice? samDevice;

  setUp(() {
    ownDevice = null;
    samDevice = null;
    db = MockLocalDatabase();
    api = MockApi();
    cdn = MockCdn();
    held = {};
    server = {};
    sent = {};
    stubStartup(db, api);
    when(api.getConnections()).thenAnswer((_) async => []);
    when(api.getHiddenWorkouts()).thenAnswer((_) async => []);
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
    when(api.addOneTimeKeys(any, any))
        .thenAnswer((invocation) async => (invocation.positionalArguments[1] as Map).length);
    when(api.countOneTimeKeys(any)).thenAnswer((_) async => 50);
    when(api.getKeyQueue(any)).thenAnswer((_) async => []);

    when(db.getSealedEntries(any)).thenAnswer((_) async => [...held.values]);
    when(db.getSealedEntriesCursor(any)).thenAnswer((_) async => null);
    when(db.storeSealedEntries(any, any)).thenAnswer((invocation) async {
      for (final StoredEntry each in invocation.positionalArguments[1] as Iterable) {
        held[each.entry.id] = each;
      }
    });
    when(db.deleteSealedEntry(any, any)).thenAnswer((invocation) async {
      held.remove(invocation.positionalArguments[1]);
    });
    when(
      db.takeSealedEntries(
        any,
        entries: anyNamed('entries'),
        removed: anyNamed('removed'),
        cursor: anyNamed('cursor'),
      ),
    ).thenAnswer((invocation) async {
      for (final SealedEntry each in invocation.namedArguments[#entries] as Iterable) {
        if (held[each.id]?.pending ?? false) continue;
        held[each.id] = (entry: each, pending: false, deleted: false);
      }
    });
    when(db.keepListedSealedEntries(any, any)).thenAnswer((_) async {});
    when(db.forgetSealedEntriesCursor(any)).thenAnswer((_) async {});
    when(api.getSealedEntries(since: anyNamed('since'), limit: anyNamed('limit'))).thenAnswer(
      (_) async => SealedEntryChanges(entries: [...server.values], deleted: const [], cursor: 'c', hasMore: false),
    );
    when(api.putSealedEntry(any)).thenAnswer((invocation) async {
      final SealedEntry entry = invocation.positionalArguments.single;
      return server[entry.id] = entry;
    });
    when(api.deleteSealedEntry(any, at: anyNamed('at'))).thenAnswer((invocation) async {
      server.remove(invocation.positionalArguments.single);
      return null;
    });

    // a coach, Alex, and their thread
    when(api.getConnections()).thenAnswer((_) async => [coach]);
    when(api.openThread('c-sam')).thenAnswer((_) async => thread);
    when(api.getThreads()).thenAnswer((_) async => [thread]);
    when(api.getThreadItems('t1', limit: anyNamed('limit')))
        .thenAnswer((_) async => (items: <ThreadItem>[], cursor: null));
    when(db.storeThread(any, any)).thenAnswer((_) async {});
    when(api.getCheckInSchedules()).thenAnswer((_) async => const CheckInSchedules(schedules: []));
    when(api.getCheckIns(any, since: anyNamed('since'), limit: anyNamed('limit'))).thenAnswer(
      (_) async => const CheckInChanges(checkIns: [], deleted: [], cursor: 'c', hasMore: false),
    );
    when(api.putCheckIn(any)).thenAnswer((invocation) async => invocation.positionalArguments.single as CheckIn);
    when(db.getCheckInSchedules(any)).thenAnswer((_) async => []);
    when(db.getCheckIns(any)).thenAnswer((_) async => [...sent.values]);
    when(db.storeCheckIns(any, any)).thenAnswer((invocation) async {
      for (final StoredCheckInItem each in invocation.positionalArguments[1] as Iterable) {
        sent[each.checkIn.id] = each;
      }
    });
    when(db.replaceCheckInSchedules(any, any)).thenAnswer((_) async {});
    when(db.getCheckInsCursor(any, any)).thenAnswer((_) async => null);
    when(db.getOwedReminders(any)).thenAnswer((_) async => {});
    when(
      db.takeCheckIns(
        any,
        any,
        checkIns: anyNamed('checkIns'),
        removed: anyNamed('removed'),
        cursor: anyNamed('cursor'),
        keep: anyNamed('keep'),
      ),
    ).thenAnswer((_) async {});

    // Muffin coaches Sam
    when(api.registerAccount(any)).thenAnswer((invocation) async {
      final user = invocation.positionalArguments.single as User;
      return User(id: user.id, email: user.email, settings: user.settings, entitlements: ['coach']);
    });
    when(api.getClients(former: false, cursor: anyNamed('cursor')))
        .thenAnswer((_) async => (items: [sam], cursor: null));
    when(api.getClientWorkouts('sam', cursor: anyNamed('cursor')))
        .thenAnswer((_) async => (items: <Workout>[], cursor: null));
    when(api.getClientSkips('sam')).thenAnswer((_) async => []);
  });

  Future<void> pump(
    WidgetTester tester, {
    Map<String, Object> prefs = const {},
    bool keys = true,
    MemoryKeyVault? vault,
  }) async {
    SharedPreferences.setMockInitialValues({
      ...pastOnboarding(),
      'weightUnit': 'metric',
      'distanceUnit': 'metric',
      'feature-body': 'on',
      'feature-coachPeople': 'on',
      'coachingSpace': true,
      ...prefs,
    });
    await const TestAppHarness().pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: cdn,
      firebaseAuth: MockFirebaseAuth(
        mockUser: MockUser(uid: 'muffin', email: 'muffin@test'),
        signedIn: true,
      ),
      keyVault: switch (keys) {
        true => vault ?? MemoryKeyVault(),
        false => null,
      },
      settle: false,
    );
    await tester.pumpTimes();
  }

  BuildContext contextOf(WidgetTester tester) => tester.element(find.byType(Navigator).first);

  Future<void> open(WidgetTester tester, String location) async {
    GoRouter.of(contextOf(tester)).go(location);
    await tester.pumpTimes();
  }

  Future<void> settle(WidgetTester tester, [int times = 10]) => tester.pumpTimes(times);

  Future<void> client(WidgetTester tester) async {
    await open(tester, '/coaching/clients/c-sam');
    await settle(tester);
  }

  /// Runs [work] on the test's clock until it is done.
  Future<T> run<T>(WidgetTester tester, Future<T> Function() work) async {
    T? result;
    var done = false;
    unawaited(work().then((value) => result = value).whenComplete(() => done = true));
    for (var i = 0; i < 50 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(done, isTrue);
    return result as T;
  }

  /// A schedule this coach set, sealed here so it opens here, as the server
  /// lists it.
  /// This device's keys published as the server would: before the app is
  /// pumped, for a test whose keys go to and come from Sam's phone.
  void publishesOwn() {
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
      (invocation) async => ownDevice = CryptoDevice(
        id: invocation.namedArguments[#id] as String,
        userId: 'muffin',
        identityKey: invocation.namedArguments[#identityKey] as String,
        signingKey: invocation.namedArguments[#signingKey] as String,
        fallbackKey: invocation.namedArguments[#fallbackKey] as String,
        createdAt: DateTime.utc(2026, 11, 1),
      ),
    );
  }

  Future<void> scheduled(
    WidgetTester tester,
    List<BodyField> fields, {
    String every = 'week',
    String updatedAt = '2026-12-01T00:00:00Z',
    bool again = false,
  }) async {
    final context = contextOf(tester);
    final content = await run(
      tester,
      () => DeviceKeys.of(context).sealForTwo(
        't1',
        itemId: 'c-sam',
        connectionId: 'c-sam',
        kind: 'check_in_schedule',
        fields: {
          'f': [for (final field in fields) field.toFields()],
        },
        lengths: CheckInSchedule.lengths,
      ),
    );
    when(api.getCheckInSchedules()).thenAnswer(
      (_) async => CheckInSchedules(
        schedules: [
          CheckInSchedule.fromJson({
            'connectionId': 'c-sam',
            'every': every,
            'startsOn': '2026-12-28',
            'content': content,
            'updatedAt': updatedAt,
          }),
        ],
      ),
    );
    when(api.getCryptoDevices(userId: anyNamed('userId'))).thenAnswer(
      (invocation) async => switch (invocation.namedArguments[#userId]) {
        'sam' => CryptoDevices([?samDevice]),
        _ => CryptoDevices([?ownDevice]),
      },
    );
    await run(tester, () => CheckIns.of(context).load(again: again));
    await settle(tester);
  }

  Future<void> editor(WidgetTester tester) async {
    await tester.tap(find.byKey(AppKeys.coachingCheckInEdit));
    await settle(tester);
  }

  /// Check-ins Sam's phone sealed and handed this device the key of, as
  /// the server lists them: ones the coach's side opens (#940).
  Future<void> openedCheckIns(
    WidgetTester tester,
    List<({String id, Map<BodyField, double> values, DateTime sentAt})> sent,
  ) async {
    final phone = SamPhone();
    addTearDown(phone.dispose);
    await run(tester, phone.start);
    final device = samDevice = phone.device;
    final context = contextOf(tester);
    final keys = DeviceKeys.of(context);
    when(api.getCryptoDevices(userId: anyNamed('userId'))).thenAnswer(
      (invocation) async => switch (invocation.namedArguments[#userId]) {
        'sam' => CryptoDevices([device]),
        _ => CryptoDevices([?ownDevice]),
      },
    );
    final checkIns = [
      for (final each in sent) await run(tester, () => phone.seal(each.id, values: each.values, sentAt: each.sentAt)),
    ];
    await run(tester, () => phone.shareWith(api, coach: 'muffin', devices: [?ownDevice]));
    await run(tester, keys.receive);
    final held = <String, StoredCheckInItem>{};
    when(db.storeCheckIns(any, any)).thenAnswer((invocation) async {
      for (final StoredCheckInItem each in invocation.positionalArguments[1] as Iterable) {
        held[each.checkIn.id] = each;
      }
    });
    when(
      db.takeCheckIns(
        any,
        any,
        checkIns: anyNamed('checkIns'),
        removed: anyNamed('removed'),
        cursor: anyNamed('cursor'),
        keep: anyNamed('keep'),
      ),
    ).thenAnswer((invocation) async {
      for (final CheckIn each in invocation.namedArguments[#checkIns] as Iterable) {
        held[each.id] = (checkIn: each, pending: false, deleted: false);
      }
      for (final String id in invocation.namedArguments[#removed] as Iterable) {
        held.remove(id);
      }
    });
    when(db.getCheckIns(any)).thenAnswer((_) async => [...held.values]);
    when(api.getCheckIns(any, since: anyNamed('since'), limit: anyNamed('limit'))).thenAnswer(
      (_) async => CheckInChanges(checkIns: checkIns, deleted: const [], cursor: 'c', hasMore: false),
    );
    await run(tester, () => CheckIns.of(context).load(again: true));
    await settle(tester);
  }

  Future<void> tapIn(WidgetTester tester, Key key) async {
    await tester.ensureVisible(find.byKey(key));
    await tester.pumpTimes(3);
    await tester.tap(find.byKey(key));
    await settle(tester);
  }

  testWidgets("#940-1 a schedule whose fields don't open here can't be edited into another", (tester) async {
    when(api.getCheckInSchedules()).thenAnswer(
      (_) async => CheckInSchedules(
        schedules: [
          CheckInSchedule.fromJson({
            'connectionId': 'c-sam',
            'every': 'week',
            'startsOn': '2026-12-28',
            'content': 'not sealed for this device',
            'updatedAt': '2026-12-01T00:00:00Z',
          }),
        ],
      ),
    );
    await pump(tester);
    await client(tester);
    expect(find.byKey(AppKeys.coachingCheckInSchedule), findsOneWidget);
    expect(find.byKey(AppKeys.coachingCheckInEdit), findsNothing);
  });

  testWidgets('#940-2 no way to ask while the schedules are still being read', (tester) async {
    final reading = Completer<CheckInSchedules>();
    when(api.getCheckInSchedules()).thenAnswer((_) => reading.future);
    await pump(tester);
    await client(tester);
    expect(find.byKey(AppKeys.coachingCheckInAsk), findsNothing);
    reading.complete(const CheckInSchedules(schedules: []));
    await settle(tester);
    expect(find.byKey(AppKeys.coachingCheckInAsk), findsOneWidget);
  });

  testWidgets('#940-2 no way to ask when the schedules could not be read', (tester) async {
    when(api.getCheckInSchedules()).thenThrow(Exception('offline'));
    await pump(tester);
    await client(tester);
    expect(find.byKey(AppKeys.coachingCheckInAsk), findsNothing);
  });

  testWidgets('#940-3 a stop closes the editor at once, and its landing later closes nothing else', (tester) async {
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    final stopping = Completer<CheckInSchedule?>();
    when(api.deleteCheckInSchedule(any, at: anyNamed('at'))).thenAnswer((_) => stopping.future);
    await editor(tester);
    await tapIn(tester, AppKeys.coachingCheckInStop);
    // stopped here at once: the editor closes on it
    expect(find.byKey(AppKeys.coachingCheckInEditor), findsNothing);
    expect(find.byKey(AppKeys.coachingCheckInSchedule), findsNothing);
    stopping.complete(null);
    await settle(tester);
    expect(find.byType(ClientPage), findsOneWidget);
  });

  testWidgets('#940-4 what the client sent is hidden from a screenshot of the app', (tester) async {
    await pump(tester);
    await client(tester);
    expect(
      find.ancestor(of: find.byKey(AppKeys.coachingCheckInAsk), matching: find.byType(RedactedInCapture)),
      findsOneWidget,
    );
  });

  testWidgets('#940-5 a stop the server refuses says so once, and the schedule comes back', (tester) async {
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    when(api.deleteCheckInSchedule(any, at: anyNamed('at'))).thenThrow(
      const ServerRefusal(status: 400, code: 'bad_request', method: 'DELETE', route: '/v1/check-in-schedules/{id}'),
    );
    await editor(tester);
    await tapIn(tester, AppKeys.coachingCheckInStop);
    await settle(tester, 20);
    expect(find.text("Couldn't save the check-ins. Try again."), findsOneWidget);
    expect(find.byKey(AppKeys.coachingCheckInSchedule), findsOneWidget, reason: "the server's copy, back");
  });

  testWidgets("#940w5-19 a refusal while the schedule's editor is open is said there, not again under it", (
    tester,
  ) async {
    publishesOwn();
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    await openedCheckIns(tester, const []);
    final landing = Completer<CheckInSchedule>();
    when(api.putCheckInSchedule(any)).thenAnswer((_) => landing.future);
    await editor(tester);
    await tapIn(tester, AppKeys.coachingCheckInField(const KnownField(.waist).key));
    await tapIn(tester, AppKeys.coachingCheckInSave);
    await settle(tester);
    // open again while it is on its way, and it is refused
    await editor(tester);
    await settle(tester);
    landing.completeError(
      const ServerRefusal(status: 400, code: 'bad_request', method: 'PUT', route: '/v1/check-in-schedules/{id}'),
    );
    await settle(tester, 20);
    expect(
      find.descendant(
        of: find.byKey(AppKeys.coachingCheckInEditor),
        matching: find.text("Couldn't save the check-ins. Try again."),
      ),
      findsOneWidget,
    );
    expect(find.text("Couldn't save the check-ins. Try again."), findsOneWidget, reason: 'no snack under the sheet');
  });

  testWidgets('#940w6-20 a refusal landing with Coach people off takes its Stopped back too', (tester) async {
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    final stopping = Completer<CheckInSchedule?>();
    when(api.deleteCheckInSchedule(any, at: anyNamed('at'))).thenAnswer((_) => stopping.future);
    await editor(tester);
    await tapIn(tester, AppKeys.coachingCheckInStop);
    await settle(tester);
    expect(find.text('Check-ins stopped'), findsOneWidget);
    Preferences.of(contextOf(tester)).setFeature(.coachPeople, on: false);
    await tester.pump();
    stopping.completeError(
      const ServerRefusal(status: 400, code: 'bad_request', method: 'DELETE', route: '/v1/check-in-schedules/{id}'),
    );
    await settle(tester, 10);
    expect(find.text('Check-ins stopped'), findsNothing, reason: 'its Undo no longer so');
  });

  testWidgets('#940w5-18 a refusal landing with Coach people off says nothing', (tester) async {
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    final stopping = Completer<CheckInSchedule?>();
    when(api.deleteCheckInSchedule(any, at: anyNamed('at'))).thenAnswer((_) => stopping.future);
    await editor(tester);
    await tapIn(tester, AppKeys.coachingCheckInStop);
    await settle(tester, 60);
    Preferences.of(contextOf(tester)).setFeature(.coachPeople, on: false);
    await settle(tester);
    stopping.completeError(
      const ServerRefusal(status: 400, code: 'bad_request', method: 'DELETE', route: '/v1/check-in-schedules/{id}'),
    );
    await settle(tester, 20);
    expect(find.text("Couldn't save the check-ins. Try again."), findsNothing);
  });

  testWidgets('#910 a schedule saved offline shows on its row as waiting to send', (tester) async {
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    when(api.putCheckInSchedule(any)).thenThrow(Exception('offline'));
    await editor(tester);
    await tapIn(tester, AppKeys.coachingCheckInSave);
    await settle(tester, 20);
    expect(find.byKey(AppKeys.coachingCheckInEditor), findsNothing, reason: 'closed on the save here');
    final row = find.byKey(AppKeys.coachingCheckInSchedule);
    expect(find.descendant(of: row, matching: find.textContaining('Waiting to send')), findsOneWidget);
  });

  testWidgets("#940-7 a coach's own field waits for its name", (tester) async {
    await pump(tester);
    await client(tester);
    await tester.tap(find.byKey(AppKeys.coachingCheckInAsk));
    await settle(tester);
    await tapIn(tester, AppKeys.coachingCheckInAddField);
    expect(tester.widget<QuietButton>(find.byKey(AppKeys.coachingCheckInFieldSave)).onPressed, isNull);
    await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldName), '  ');
    await tester.pump();
    expect(tester.widget<QuietButton>(find.byKey(AppKeys.coachingCheckInFieldSave)).onPressed, isNull);
    await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldName), 'Grip');
    await tester.pump();
    expect(tester.widget<QuietButton>(find.byKey(AppKeys.coachingCheckInFieldSave)).onPressed, isNotNull);
  });

  testWidgets("#940-14 a coach's own field the schedule asks for stays a row when unchecked", (tester) async {
    const grip = CustomField(id: 'grip', name: 'Grip', unit: 'kg');
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight, grip]);
    await editor(tester);
    await tapIn(tester, AppKeys.coachingCheckInField(grip.key));
    expect(find.byKey(AppKeys.coachingCheckInField(grip.key)), findsOneWidget);
  });

  testWidgets('#940r2-4 reading the schedules again keeps the way to ask, not a spinner', (tester) async {
    await pump(tester);
    await client(tester);
    expect(find.byKey(AppKeys.coachingCheckInAsk), findsOneWidget);
    final reading = Completer<CheckInSchedules>();
    when(api.getCheckInSchedules()).thenAnswer((_) => reading.future);
    unawaited(CheckIns.of(contextOf(tester)).load());
    await settle(tester);
    expect(find.byKey(AppKeys.coachingCheckInAsk), findsOneWidget);
    reading.complete(const CheckInSchedules(schedules: []));
    await settle(tester);
  });

  testWidgets("#940r3-1 #940r11-17 a schedule whose fields don't open here can still be stopped", (tester) async {
    when(api.getCheckInSchedules()).thenAnswer(
      (_) async => CheckInSchedules(
        schedules: [
          CheckInSchedule.fromJson({
            'connectionId': 'c-sam',
            'every': 'week',
            'startsOn': '2026-12-28',
            'content': 'not sealed for this device',
            'updatedAt': '2026-12-01T00:00:00Z',
          }),
        ],
      ),
    );
    await pump(tester);
    await client(tester);
    expect(find.byKey(AppKeys.coachingCheckInStop), findsOneWidget);
    // #940r11-17: and says why
    expect(find.text("Can't be opened on this device: stop it and ask again"), findsOneWidget);
  });

  testWidgets('#940r6-7 #940r3-5 a read again that fails offers Retry, never Ask over what the server may hold', (
    tester,
  ) async {
    await pump(tester);
    await client(tester);
    when(api.getCheckInSchedules()).thenThrow(Exception('offline'));
    unawaited(CheckIns.of(contextOf(tester)).load());
    await settle(tester);
    expect(find.byKey(AppKeys.coachingCheckInAsk), findsNothing);
    expect(find.byKey(AppKeys.coachingCheckInRetry), findsOneWidget);
  });

  testWidgets("#940r3-6 opening a client's page again reads no check-ins again", (tester) async {
    await pump(tester);
    await client(tester);
    await open(tester, '/coaching/clients');
    await client(tester);
    verify(api.getCheckInSchedules()).called(1);
  });

  testWidgets("#940r4-12 a coach's own field lives with the coaching, and Body's store is untouched", (tester) async {
    await pump(tester, prefs: {'feature-body': 'off'});
    await client(tester);
    await tester.tap(find.byKey(AppKeys.coachingCheckInAsk));
    await settle(tester);
    await tapIn(tester, AppKeys.coachingCheckInAddField);
    await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldName), 'Grip');
    await tester.pump();
    await tester.tap(find.byKey(AppKeys.coachingCheckInFieldSave));
    await settle(tester);
    expect(find.text('Grip'), findsOneWidget, reason: 'asked for in the editor');
    verifyNever(db.storeSealedEntries(any, any));
  });

  testWidgets('#940r4-14 an Undo puts the schedule back at once, waiting to send', (tester) async {
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    when(api.deleteCheckInSchedule(any, at: anyNamed('at'))).thenAnswer((_) async => null);
    await editor(tester);
    await tapIn(tester, AppKeys.coachingCheckInStop);
    await settle(tester, 20);
    expect(find.byKey(AppKeys.coachingCheckInSchedule), findsNothing);
    await tester.tap(find.byKey(AppKeys.coachingCheckInUndoStop));
    await settle(tester, 20);
    final row = find.byKey(AppKeys.coachingCheckInSchedule);
    expect(row, findsOneWidget, reason: 'back here at once');
    expect(find.descendant(of: row, matching: find.textContaining('Waiting to send')), findsOneWidget);
  });

  testWidgets('#940r5-2 #940r4-11 the server out of reach: said, no Ask, and read again on Retry', (tester) async {
    await pump(tester);
    when(api.isAuthenticated).thenReturn(false);
    await client(tester);
    expect(find.byKey(AppKeys.coachingCheckInAsk), findsNothing);
    expect(find.text("Check-ins show once you're online"), findsOneWidget);
    when(api.isAuthenticated).thenReturn(true);
    await tester.tap(find.byKey(AppKeys.coachingCheckInRetry));
    await settle(tester);
    expect(find.byKey(AppKeys.coachingCheckInAsk), findsOneWidget);
  });

  testWidgets("#940r5-6 pulling a client's page down reads the check-ins again", (tester) async {
    await pump(tester);
    await client(tester);
    clearInteractions(api);
    final refresh = tester.widget<RefreshIndicator>(find.byType(RefreshIndicator).first);
    unawaited(refresh.onRefresh());
    await settle(tester);
    verify(api.getCheckInSchedules()).called(1);
  });

  testWidgets('#940r5-7 confirming the start date unchanged keeps a past start as it was', (tester) async {
    when(api.getCheckInSchedules()).thenAnswer((_) async => const CheckInSchedules(schedules: []));
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    await editor(tester);
    await tester.tap(find.text('Starts'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('OK'));
    await settle(tester);
    expect(find.text('Dec 28, 2026'), findsOneWidget);
  });

  testWidgets('#940r4-10 Undo after Stop puts back what stood, not what the editor was left with', (tester) async {
    // Sam's phone, for real: keys the coach's device can hand a thread's key to
    final sam = SamKeys();
    final phone = DeviceKeys(
      service: sam,
      vault: MemoryKeyVault(),
      remote: RemoteAccess(hasToken: () => true)..account = true,
    );
    addTearDown(phone.dispose);
    await run(tester, () => phone.start('sam'));
    final device = sam.published!;
    when(api.getCryptoDevices(userId: 'sam')).thenAnswer((_) async => CryptoDevices([device]));
    when(api.claimKeys('sam', deviceIds: anyNamed('deviceIds'))).thenAnswer((_) async => [device]);
    when(api.enqueueKeyItems(senderDeviceId: anyNamed('senderDeviceId'), items: anyNamed('items'))).thenAnswer(
      (invocation) async => [
        for (final OutgoingItem each in invocation.namedArguments[#items] as List) EnqueuedItem(each.id),
      ],
    );
    final saved = <CheckInSchedule>[];
    when(api.putCheckInSchedule(any)).thenAnswer((invocation) async {
      final schedule = invocation.positionalArguments.single as CheckInSchedule;
      saved.add(schedule);
      return schedule;
    });

    // this device, as the server lists it
    CryptoDevice? own;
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
      (invocation) async => own = CryptoDevice(
        id: invocation.namedArguments[#id] as String,
        userId: 'muffin',
        identityKey: invocation.namedArguments[#identityKey] as String,
        signingKey: invocation.namedArguments[#signingKey] as String,
        fallbackKey: invocation.namedArguments[#fallbackKey] as String,
        createdAt: DateTime.now(),
      ),
    );
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    when(api.getCryptoDevices(userId: anyNamed('userId'))).thenAnswer(
      (invocation) async => switch (invocation.namedArguments[#userId]) {
        'sam' => CryptoDevices([device]),
        _ => CryptoDevices([?own]),
      },
    );
    when(api.deleteCheckInSchedule(any, at: anyNamed('at'))).thenAnswer((_) async => null);
    await editor(tester);
    // left changed, never saved
    await tapIn(tester, AppKeys.coachingCheckInField(const KnownField(.waist).key));
    await tapIn(tester, AppKeys.coachingCheckInStop);
    await tester.tap(find.byKey(AppKeys.coachingCheckInUndoStop));
    await settle(tester, 30);
    expect(saved, hasLength(1), reason: 'Undo set the schedule again');
    expect(saved.single.every, CheckInCadence.week);
    final opened = CheckIns.of(contextOf(tester)).requestOf('c-sam')!.fields as OpenedTo<List<BodyField>>;
    expect(opened.value, [weight], reason: "the waist was the editor's, never saved");
  });
  testWidgets('#940w3-17 Undo after Stop puts back what stood at the Stop, changed elsewhere since', (
    tester,
  ) async {
    // Sam's phone, for real: keys the coach's device can hand a thread's key to
    final sam = SamKeys();
    final phone = DeviceKeys(
      service: sam,
      vault: MemoryKeyVault(),
      remote: RemoteAccess(hasToken: () => true)..account = true,
    );
    addTearDown(phone.dispose);
    await run(tester, () => phone.start('sam'));
    final device = sam.published!;
    when(api.getCryptoDevices(userId: 'sam')).thenAnswer((_) async => CryptoDevices([device]));
    when(api.claimKeys('sam', deviceIds: anyNamed('deviceIds'))).thenAnswer((_) async => [device]);
    when(api.enqueueKeyItems(senderDeviceId: anyNamed('senderDeviceId'), items: anyNamed('items'))).thenAnswer(
      (invocation) async => [
        for (final OutgoingItem each in invocation.namedArguments[#items] as List) EnqueuedItem(each.id),
      ],
    );
    final saved = <CheckInSchedule>[];
    when(api.putCheckInSchedule(any)).thenAnswer((invocation) async {
      final schedule = invocation.positionalArguments.single as CheckInSchedule;
      saved.add(schedule);
      return schedule;
    });

    // this device, as the server lists it
    CryptoDevice? own;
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
      (invocation) async => own = CryptoDevice(
        id: invocation.namedArguments[#id] as String,
        userId: 'muffin',
        identityKey: invocation.namedArguments[#identityKey] as String,
        signingKey: invocation.namedArguments[#signingKey] as String,
        fallbackKey: invocation.namedArguments[#fallbackKey] as String,
        createdAt: DateTime.now(),
      ),
    );
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    when(api.getCryptoDevices(userId: anyNamed('userId'))).thenAnswer(
      (invocation) async => switch (invocation.namedArguments[#userId]) {
        'sam' => CryptoDevices([device]),
        _ => CryptoDevices([?own]),
      },
    );
    when(api.deleteCheckInSchedule(any, at: anyNamed('at'))).thenAnswer((_) async => null);
    await editor(tester);
    // changed on the coach's other device while this editor is open: opened
    // again, as Stop is off until it is
    await scheduled(tester, const [weight], every: 'month', updatedAt: '2026-12-02T00:00:00Z', again: true);
    Navigator.of(tester.element(find.byKey(AppKeys.coachingCheckInEditor))).pop();
    await settle(tester);
    await editor(tester);
    when(api.getCryptoDevices(userId: anyNamed('userId'))).thenAnswer(
      (invocation) async => switch (invocation.namedArguments[#userId]) {
        'sam' => CryptoDevices([device]),
        _ => CryptoDevices([?own]),
      },
    );
    await tapIn(tester, AppKeys.coachingCheckInStop);
    await tester.tap(find.byKey(AppKeys.coachingCheckInUndoStop));
    await settle(tester, 30);
    expect(saved, hasLength(1), reason: 'Undo set the schedule again');
    expect(saved.single.every, CheckInCadence.month, reason: 'as it stood at the Stop');
  });
  testWidgets('#940w3-17 a schedule changed elsewhere while its editor is open: said, and Save off', (tester) async {
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    await editor(tester);
    const changed = 'Changed on another device. Open it again to change it.';
    expect(find.text(changed), findsNothing);
    await scheduled(tester, const [weight], every: 'month', updatedAt: '2026-12-02T00:00:00Z', again: true);
    expect(find.text(changed), findsOneWidget);
    final save = tester.widget<PrimaryButton>(find.byKey(AppKeys.coachingCheckInSave));
    expect(save.onPressed, isNull, reason: 'it would put the older copy back over the change');
  });

  testWidgets('#940r7-3 every check-in a client sent can be reached, not only the six newest', (tester) async {
    when(api.getCheckIns(any, since: anyNamed('since'), limit: anyNamed('limit'))).thenAnswer(
      (_) async => CheckInChanges(
        checkIns: [
          for (var day = 1; day <= 8; day++)
            CheckIn(
              id: 'k$day',
              connectionId: 'c-sam',
              clientId: 'sam',
              content: 'sealed',
              sentAt: DateTime.utc(2026, 12, day),
              updatedAt: DateTime.utc(2026, 12, day),
            ),
        ],
        deleted: const [],
        cursor: 'c',
        hasMore: false,
      ),
    );
    final held = <String, StoredCheckInItem>{};
    when(db.storeCheckIns(any, any)).thenAnswer((invocation) async {
      for (final StoredCheckInItem each in invocation.positionalArguments[1] as Iterable) {
        held[each.checkIn.id] = each;
      }
    });
    when(
      db.takeCheckIns(
        any,
        any,
        checkIns: anyNamed('checkIns'),
        removed: anyNamed('removed'),
        cursor: anyNamed('cursor'),
        keep: anyNamed('keep'),
      ),
    ).thenAnswer((invocation) async {
      for (final CheckIn each in invocation.namedArguments[#checkIns] as Iterable) {
        held[each.id] = (checkIn: each, pending: false, deleted: false);
      }
    });
    when(db.getCheckIns(any)).thenAnswer((_) async => [...held.values]);
    await pump(tester);
    await client(tester);
    // the row past the newest six, as a tap on it would
    tester.widget<ListTile>(find.byKey(AppKeys.coachingCheckInAll)).onTap!();
    await settle(tester);
    expect(find.byKey(AppKeys.coachingCheckIn('k1'), skipOffstage: false), findsOneWidget);
  });

  testWidgets("#940w4-h a client's check-in opens on the coach's side, and its dialog shows it", (tester) async {
    publishesOwn();
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    await openedCheckIns(tester, [
      (id: 'k1', values: {weight: 63.2}, sentAt: DateTime.now()),
    ]);
    await tapIn(tester, AppKeys.coachingCheckIn('k1'));
    await settle(tester);
    expect(find.text("Today's check-in"), findsOneWidget);
  });

  testWidgets("#940w4-1 a check-in's dialog closes after the row it opened from is gone", (tester) async {
    publishesOwn();
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    await openedCheckIns(tester, [
      (id: 'k1', values: {weight: 63.2}, sentAt: DateTime.now()),
    ]);
    await tapIn(tester, AppKeys.coachingCheckIn('k1'));
    await settle(tester);
    // the page under it goes; the dialog, on the root navigator, stays
    GoRouter.of(contextOf(tester)).go('/coaching/clients');
    await settle(tester);
    expect(find.byKey(AppKeys.coachingCheckIn('k1')), findsNothing);
    await tester.tap(find.text('Close'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text("Today's check-in"), findsNothing);
  });

  testWidgets('#940w4-6 a check-in taken back while its dialog is open closes it', (tester) async {
    publishesOwn();
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    await openedCheckIns(tester, [
      (id: 'k1', values: {weight: 63.2}, sentAt: DateTime.now()),
    ]);
    await tapIn(tester, AppKeys.coachingCheckIn('k1'));
    await settle(tester);
    expect(find.text("Today's check-in"), findsOneWidget);
    when(api.getCheckIns(any, since: anyNamed('since'), limit: anyNamed('limit'))).thenAnswer(
      (_) async => CheckInChanges(
        checkIns: const [],
        deleted: [(id: 'k1', deletedAt: DateTime.utc(2026, 12, 30))],
        cursor: 'd',
        hasMore: false,
      ),
    );
    await run(tester, () => CheckIns.of(contextOf(tester)).load(again: true));
    await settle(tester);
    expect(find.text("Today's check-in"), findsNothing);
  });

  testWidgets("#940w3-18 a check-in's day is counted by the app's clock and by dates", (tester) async {
    // the day after the clocks went back an hour, before the hour it gained
    await withClock(Clock.fixed(DateTime(2026, 11, 2, 0, 30)), () async {
      publishesOwn();
      await pump(tester);
      await client(tester);
      await scheduled(tester, const [weight]);
      await openedCheckIns(tester, [
        (id: 'k1', values: {weight: 63.2}, sentAt: DateTime(2026, 11, 1, 1)),
      ]);
      await tapIn(tester, AppKeys.coachingCheckIn('k1'));
      await settle(tester);
      expect(find.text("Yesterday's check-in"), findsOneWidget);
    });
  });

  testWidgets("#940w3-22 a client's check-ins follow a change of units at once", (tester) async {
    publishesOwn();
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    await openedCheckIns(tester, [
      (id: 'k1', values: {weight: 63.2}, sentAt: DateTime.now()),
    ]);
    final row = find.byKey(AppKeys.coachingCheckIn('k1'));
    expect(find.descendant(of: row, matching: find.textContaining('kg')), findsOneWidget);
    await run(tester, () async => Preferences.of(contextOf(tester)).setWeightUnit(MeasurementUnit.imperial));
    await settle(tester);
    expect(find.descendant(of: row, matching: find.textContaining('lb')), findsOneWidget);
    // and the dialog, open
    await tapIn(tester, AppKeys.coachingCheckIn('k1'));
    await settle(tester);
    expect(find.textContaining('kg'), findsNothing);
  });

  Connection paused() => Connection(
    targetId: 'sam',
    role: .coach,
    domain: .fitness,
    status: .paused,
    createdAt: DateTime.utc(2026, 11, 8),
    connectionId: 'c-sam',
    acceptedAt: DateTime.utc(2026, 11, 8),
    name: 'Sam',
  );

  testWidgets("#940w4-2 a paused client's check-ins can't be asked for, and say why", (tester) async {
    when(api.getConnections()).thenAnswer((_) async => [paused()]);
    await pump(tester);
    await client(tester);
    expect(find.byKey(AppKeys.coachingCheckInAsk), findsNothing);
    expect(find.text('Coaching is paused: check-ins can be asked for again once it resumes.'), findsOneWidget);
  });

  testWidgets("#940w4-2 a paused client's schedule can be stopped, not changed", (tester) async {
    when(api.getConnections()).thenAnswer((_) async => [paused()]);
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    expect(find.byKey(AppKeys.coachingCheckInEdit), findsNothing);
    expect(find.byKey(AppKeys.coachingCheckInStop), findsOneWidget);
  });

  testWidgets("#940w4-4 this device's own change landing isn't taken for another device's", (tester) async {
    publishesOwn();
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    await openedCheckIns(tester, const []);
    final landing = Completer<CheckInSchedule>();
    CheckInSchedule? put;
    when(api.putCheckInSchedule(any)).thenAnswer((invocation) {
      put = invocation.positionalArguments.single as CheckInSchedule;
      return landing.future;
    });
    await editor(tester);
    await tapIn(tester, AppKeys.coachingCheckInField(const KnownField(.waist).key));
    await tapIn(tester, AppKeys.coachingCheckInSave);
    await settle(tester);
    // open again while it is on its way, and it lands, stamped by the server
    await editor(tester);
    for (var i = 0; i < 20 && put == null; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    landing.complete(
      CheckInSchedule.fromJson({
        ...put!.toMap(),
        'updatedAt': DateTime.now().toUtc().add(const Duration(minutes: 1)).toIso8601String(),
      }),
    );
    await settle(tester);
    expect(find.text('Changed on another device. Open it again to change it.'), findsNothing);
    expect(tester.widget<PrimaryButton>(find.byKey(AppKeys.coachingCheckInSave)).onPressed, isNotNull);
  });

  testWidgets('#940w5-17 a schedule sealed again with the same fields, its editor open, is no change', (tester) async {
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    await editor(tester);
    // another device of the coach's sealed it again, for the same fields
    await scheduled(tester, const [weight], updatedAt: '2026-12-02T00:00:00Z', again: true);
    expect(find.text('Changed on another device. Open it again to change it.'), findsNothing);
    expect(tester.widget<PrimaryButton>(find.byKey(AppKeys.coachingCheckInSave)).onPressed, isNotNull);
  });

  testWidgets('#940w6-15 a schedule sealed anew elsewhere, not yet opened here, keeps Save off', (tester) async {
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    await editor(tester);
    // another device of the coach's sealed it again, under a key not here yet
    when(api.getCheckInSchedules()).thenAnswer(
      (_) async => CheckInSchedules(
        schedules: [
          CheckInSchedule.fromJson({
            'connectionId': 'c-sam',
            'every': 'week',
            'startsOn': '2026-12-28',
            'content': 'sealed elsewhere',
            'updatedAt': '2026-12-02T00:00:00Z',
          }),
        ],
      ),
    );
    await run(tester, () => CheckIns.of(contextOf(tester)).load(again: true));
    await settle(tester);
    expect(tester.widget<PrimaryButton>(find.byKey(AppKeys.coachingCheckInSave)).onPressed, isNull);
  });

  testWidgets("#940w6-14 a save answered with another device's later schedule counts as changed elsewhere", (
    tester,
  ) async {
    publishesOwn();
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    await openedCheckIns(tester, const []);
    final landing = Completer<CheckInSchedule>();
    CheckInSchedule? put;
    when(api.putCheckInSchedule(any)).thenAnswer((invocation) {
      put = invocation.positionalArguments.single as CheckInSchedule;
      return landing.future;
    });
    await editor(tester);
    await tapIn(tester, AppKeys.coachingCheckInField(const KnownField(.waist).key));
    await tapIn(tester, AppKeys.coachingCheckInSave);
    await settle(tester);
    await editor(tester);
    for (var i = 0; i < 20 && put == null; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // the server kept another device's, made later: that is what stands
    landing.complete(
      CheckInSchedule.fromJson({
        ...put!.toMap(),
        'every': 'month',
        'content': 'sealed elsewhere',
        'updatedAt': DateTime.now().toUtc().add(const Duration(minutes: 1)).toIso8601String(),
      }),
    );
    await settle(tester);
    expect(find.text('Changed on another device. Open it again to change it.'), findsOneWidget);
  });

  testWidgets('#940w6-23 coaching paused while the editor is open turns Save off, and says why', (tester) async {
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    await editor(tester);
    when(api.getConnections()).thenAnswer((_) async => [paused()]);
    await run(tester, () => Coaching.of(contextOf(tester)).load());
    await settle(tester);
    expect(tester.widget<PrimaryButton>(find.byKey(AppKeys.coachingCheckInSave)).onPressed, isNull);
    expect(
      find.descendant(
        of: find.byKey(AppKeys.coachingCheckInEditor),
        matching: find.text('Coaching is paused: check-ins can be asked for again once it resumes.'),
      ),
      findsOneWidget,
    );
  });

  testWidgets("#940d-3 Stopped's Undo stays up long enough to reach, and as wide as a dialog", (tester) async {
    tester.view.physicalSize = const Size(2732, 2048);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    when(api.deleteCheckInSchedule(any, at: anyNamed('at'))).thenAnswer((_) async => null);
    await editor(tester);
    await tapIn(tester, AppKeys.coachingCheckInStop);
    await tester.pump();
    final bar = tester.widget<SnackBar>(find.widgetWithText(SnackBar, 'Check-ins stopped'));
    expect(bar.duration, const Duration(seconds: 8));
    final drawn = find.descendant(
      of: find.widgetWithText(SnackBar, 'Check-ins stopped'),
      matching: find.byType(Material),
    );
    expect(tester.getSize(drawn.first).width, 560);
  });

  testWidgets("#940d-4 opening a client's page reads their check-ins", (tester) async {
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    GoRouter.of(contextOf(tester)).go('/coaching/clients');
    await settle(tester);
    // a while later: the read before is no longer news enough
    await tester.pump(const Duration(seconds: 31));
    clearInteractions(api);
    await client(tester);
    verify(api.getCheckIns('c-sam', since: anyNamed('since'), limit: anyNamed('limit'))).called(greaterThan(0));
  });

  testWidgets("#940d-2 a client's pause reaches their page on coming back to the app", (tester) async {
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    when(api.getConnections()).thenAnswer((_) async => [paused()]);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settle(tester, 20);
    expect(find.byKey(AppKeys.coachingCheckInEdit), findsNothing);
  });

  testWidgets("#940d-2 a client's pause reaches their page with a pull to refresh", (tester) async {
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    expect(find.byKey(AppKeys.coachingCheckInEdit), findsOneWidget);
    when(api.getConnections()).thenAnswer((_) async => [paused()]);
    await tester.fling(find.byType(ListView).first, const Offset(0, 400), 1000);
    await settle(tester, 20);
    expect(find.byKey(AppKeys.coachingCheckInEdit), findsNothing);
  });

  testWidgets('#940w4-3 a schedule changed elsewhere while its editor is open: no Stop either', (tester) async {
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    await editor(tester);
    await scheduled(tester, const [weight], every: 'month', updatedAt: '2026-12-02T00:00:00Z', again: true);
    expect(find.byKey(AppKeys.coachingCheckInStop), findsNothing);
  });

  testWidgets('#940r9-9 all of a client\'s check-ins follow what arrives while they are open', (tester) async {
    var days = 7;
    when(api.getCheckIns(any, since: anyNamed('since'), limit: anyNamed('limit'))).thenAnswer(
      (_) async => CheckInChanges(
        checkIns: [
          for (var day = 1; day <= days; day++)
            CheckIn(
              id: 'k$day',
              connectionId: 'c-sam',
              clientId: 'sam',
              content: 'sealed',
              sentAt: DateTime.utc(2026, 12, day),
              updatedAt: DateTime.utc(2026, 12, day),
            ),
        ],
        deleted: const [],
        cursor: 'c',
        hasMore: false,
      ),
    );
    final held = <String, StoredCheckInItem>{};
    when(db.storeCheckIns(any, any)).thenAnswer((invocation) async {
      for (final StoredCheckInItem each in invocation.positionalArguments[1] as Iterable) {
        held[each.checkIn.id] = each;
      }
    });
    when(
      db.takeCheckIns(
        any,
        any,
        checkIns: anyNamed('checkIns'),
        removed: anyNamed('removed'),
        cursor: anyNamed('cursor'),
        keep: anyNamed('keep'),
      ),
    ).thenAnswer((invocation) async {
      for (final CheckIn each in invocation.namedArguments[#checkIns] as Iterable) {
        held[each.id] = (checkIn: each, pending: false, deleted: false);
      }
    });
    when(db.getCheckIns(any)).thenAnswer((_) async => [...held.values]);
    await pump(tester);
    await client(tester);
    // the row past the newest six, as a tap on it would
    tester.widget<ListTile>(find.byKey(AppKeys.coachingCheckInAll)).onTap!();
    await settle(tester);
    expect(find.byKey(AppKeys.coachingCheckIn('k8'), skipOffstage: false), findsNothing);
    // another arrives while the list is open
    days = 8;
    await run(tester, () => CheckIns.of(contextOf(tester)).load(again: true));
    await settle(tester);
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byKey(AppKeys.coachingCheckIn('k8'), skipOffstage: false),
        skipOffstage: false,
      ),
      findsOneWidget,
    );
  });

  testWidgets("#940r8-1 a client's feed failing still shows Ask where there is no schedule", (tester) async {
    when(api.getCheckIns(any, since: anyNamed('since'), limit: anyNamed('limit'))).thenThrow(Exception('offline'));
    await pump(tester);
    await client(tester);
    expect(find.byKey(AppKeys.coachingCheckInAsk), findsOneWidget);
    expect(find.byKey(AppKeys.coachingCheckInRetry), findsNothing);
  });

  testWidgets('#940r8-2 while the schedules just read are being shown, Ask never stands over one', (tester) async {
    when(api.getCheckInSchedules()).thenAnswer(
      (_) async => CheckInSchedules(
        schedules: [
          CheckInSchedule.fromJson({
            'connectionId': 'c-sam',
            'every': 'week',
            'startsOn': '2026-12-28',
            'content': 'sealed elsewhere',
            'updatedAt': '2026-12-01T00:00:00Z',
          }),
        ],
      ),
    );
    // the feed on its way, the schedule read
    final feed = Completer<CheckInChanges>();
    when(api.getCheckIns(any, since: anyNamed('since'), limit: anyNamed('limit'))).thenAnswer((_) => feed.future);
    await pump(tester);
    await open(tester, '/coaching/clients/c-sam');
    for (var i = 0; i < 10; i++) {
      // whatever else rebuilds the page meanwhile
      if (find.byType(ClientPage).evaluate().isNotEmpty) tester.element(find.byType(ClientPage)).markNeedsBuild();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(AppKeys.coachingCheckInAsk), findsNothing, reason: 'a schedule is there');
    }
    feed.complete(const CheckInChanges(checkIns: [], deleted: [], cursor: 'c', hasMore: false));
    await settle(tester);
  });

  testWidgets("#940r8-3 a coach's own field added twice in the editor is one field", (tester) async {
    await pump(tester);
    await client(tester);
    await tester.tap(find.byKey(AppKeys.coachingCheckInAsk));
    await settle(tester);
    for (final unit in ['kg', 'lb']) {
      await tapIn(tester, AppKeys.coachingCheckInAddField);
      await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldName), 'Grip');
      await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldUnit), unit);
      await tester.pump();
      await tester.tap(find.byKey(AppKeys.coachingCheckInFieldSave));
      await settle(tester);
    }
    expect(find.text('Grip'), findsOneWidget);
  });

  testWidgets("#940r9-5 a schedule this device hasn't opened yet waits, with no Stop that can't be undone", (
    tester,
  ) async {
    when(api.getCheckInSchedules()).thenAnswer(
      (_) async => CheckInSchedules(
        schedules: [
          CheckInSchedule.fromJson({
            'connectionId': 'c-sam',
            'every': 'week',
            'startsOn': '2026-12-28',
            'content': 'sealed elsewhere',
            'updatedAt': '2026-12-01T00:00:00Z',
          }),
        ],
      ),
    );
    // no thread here yet, and none to be had: nothing to open it with
    when(api.getThreads()).thenAnswer((_) async => []);
    when(api.openThread('c-sam')).thenThrow(Exception('offline'));
    await pump(tester);
    await client(tester);
    expect(find.byKey(AppKeys.coachingCheckInSchedule), findsOneWidget);
    expect(find.byKey(AppKeys.coachingCheckInStop), findsNothing);
    expect(find.text('Not opened on this device yet'), findsOneWidget);
  });

  testWidgets("#940r9-6 a coach's field kept with its own unit says so in the editor", (tester) async {
    await pump(tester);
    await client(tester);
    await tester.tap(find.byKey(AppKeys.coachingCheckInAsk));
    await settle(tester);
    for (final unit in ['kg', 'lb']) {
      await tapIn(tester, AppKeys.coachingCheckInAddField);
      await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldName), 'Grip');
      await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldUnit), unit);
      await tester.pump();
      await tester.tap(find.byKey(AppKeys.coachingCheckInFieldSave));
      await settle(tester);
    }
    expect(
      find.descendant(
        of: find.byKey(AppKeys.coachingCheckInEditor),
        matching: find.textContaining('already asked for'),
      ),
      findsOneWidget,
    );
  });

  testWidgets("#940w3-20 a Heart field not asked for yet isn't said to be, and what was said goes with a toggle", (
    tester,
  ) async {
    await pump(tester);
    await client(tester);
    await tester.tap(find.byKey(AppKeys.coachingCheckInAsk));
    await settle(tester);
    final said = find.descendant(
      of: find.byKey(AppKeys.coachingCheckInEditor),
      matching: find.textContaining('already asked for'),
    );
    // the waist, unchecked: added by name, it is asked for now, not already
    await tapIn(tester, AppKeys.coachingCheckInAddField);
    await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldName), 'Waist');
    await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldUnit), 'in');
    await tester.pump();
    await tester.tap(find.byKey(AppKeys.coachingCheckInFieldSave));
    await settle(tester);
    expect(said, findsNothing);
    // added again, it was: said, until a field is checked or unchecked
    await tapIn(tester, AppKeys.coachingCheckInAddField);
    await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldName), 'Waist');
    await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldUnit), 'in');
    await tester.pump();
    await tester.tap(find.byKey(AppKeys.coachingCheckInFieldSave));
    await settle(tester);
    expect(said, findsOneWidget);
    await tapIn(tester, AppKeys.coachingCheckInField(const KnownField(.hips).key));
    await settle(tester);
    expect(said, findsNothing);
  });

  testWidgets("#940w3-19 the coach's own-field form fits at twice the text size with the keyboard up", (tester) async {
    await pump(tester);
    await client(tester);
    await tester.tap(find.byKey(AppKeys.coachingCheckInAsk));
    await settle(tester);
    await tapIn(tester, AppKeys.coachingCheckInAddField);
    // a phone, its keyboard up, its text twice the size
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    tester.view.viewInsets = const FakeViewPadding(bottom: 1000);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await settle(tester);
    expect(tester.takeException(), isNull, reason: 'nothing overflows');
    await tester.ensureVisible(find.byKey(AppKeys.coachingCheckInFieldSave));
    await settle(tester);
    expect(find.byKey(AppKeys.coachingCheckInFieldSave).hitTestable(), findsOneWidget, reason: 'its Save reached');
  });

  testWidgets('#940w3-21 a check-in with no schedule, on a device with no thread for it, waits to open', (
    tester,
  ) async {
    when(api.getThreads()).thenAnswer((_) async => []);
    when(api.openThread('c-sam')).thenThrow(Exception('offline'));
    when(api.getCheckIns(any, since: anyNamed('since'), limit: anyNamed('limit'))).thenAnswer(
      (_) async => CheckInChanges(
        checkIns: [
          CheckIn(
            id: 'k1',
            connectionId: 'c-sam',
            clientId: 'sam',
            content: 'sealed elsewhere',
            sentAt: DateTime.utc(2026, 12, 1),
            updatedAt: DateTime.utc(2026, 12, 1),
          ),
        ],
        deleted: const [],
        cursor: 'c',
        hasMore: false,
      ),
    );
    final held = <String, StoredCheckInItem>{};
    when(db.storeCheckIns(any, any)).thenAnswer((invocation) async {
      for (final StoredCheckInItem each in invocation.positionalArguments[1] as Iterable) {
        held[each.checkIn.id] = each;
      }
    });
    when(
      db.takeCheckIns(
        any,
        any,
        checkIns: anyNamed('checkIns'),
        removed: anyNamed('removed'),
        cursor: anyNamed('cursor'),
        keep: anyNamed('keep'),
      ),
    ).thenAnswer((invocation) async {
      for (final CheckIn each in invocation.namedArguments[#checkIns] as Iterable) {
        held[each.id] = (checkIn: each, pending: false, deleted: false);
      }
    });
    when(db.getCheckIns(any)).thenAnswer((_) async => [...held.values]);
    await pump(tester);
    await client(tester);
    await settle(tester, 20);
    final row = find.byKey(AppKeys.coachingCheckIn('k1'), skipOffstage: false);
    expect(row, findsOneWidget);
    expect(
      find.descendant(of: row, matching: find.text('Not opened on this device yet'), skipOffstage: false),
      findsOneWidget,
    );
  });

  testWidgets('#940w4-8 an own field added again, unchecked meanwhile, says its unit is kept', (tester) async {
    await pump(tester);
    await client(tester);
    await tester.tap(find.byKey(AppKeys.coachingCheckInAsk));
    await settle(tester);
    Future<void> add(String unit) async {
      await tapIn(tester, AppKeys.coachingCheckInAddField);
      await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldName), 'Grip');
      await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldUnit), unit);
      await tester.pump();
      await tester.tap(find.byKey(AppKeys.coachingCheckInFieldSave));
      await settle(tester);
    }

    await add('kg');
    // unchecked: a row still, not asked for
    await tester.tap(find.text('Grip'));
    await settle(tester);
    await add('lb');
    expect(
      find.descendant(
        of: find.byKey(AppKeys.coachingCheckInEditor),
        matching: find.textContaining('already asked for'),
      ),
      findsOneWidget,
    );
  });

  testWidgets("#940w6-21 a field of the coach's this schedule doesn't ask for isn't said to be asked for", (
    tester,
  ) async {
    const grip = CustomField(id: 'grip', name: 'Grip', unit: 'kg');
    publishesOwn();
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    // sent before, under a schedule since changed: Grip is the coach's own
    await openedCheckIns(tester, [
      (id: 'k1', values: {grip: 40}, sentAt: DateTime.now()),
    ]);
    await editor(tester);
    await tapIn(tester, AppKeys.coachingCheckInAddField);
    await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldName), 'Grip');
    await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldUnit), 'lb');
    await tester.pump();
    await tester.tap(find.byKey(AppKeys.coachingCheckInFieldSave));
    await settle(tester);
    expect(find.text('Grip is a field of yours already, in kg'), findsOneWidget);
    expect(find.textContaining('already asked for'), findsNothing);
  });

  testWidgets("#940r9-8 a coach's field kept without a unit says the one typed isn't used", (tester) async {
    await pump(tester);
    await client(tester);
    await tester.tap(find.byKey(AppKeys.coachingCheckInAsk));
    await settle(tester);
    for (final unit in ['', 'cm']) {
      await tapIn(tester, AppKeys.coachingCheckInAddField);
      await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldName), 'Grip');
      await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldUnit), unit);
      await tester.pump();
      await tester.tap(find.byKey(AppKeys.coachingCheckInFieldSave));
      await settle(tester);
    }
    expect(
      find.descendant(
        of: find.byKey(AppKeys.coachingCheckInEditor),
        matching: find.textContaining('already asked for'),
      ),
      findsOneWidget,
    );
  });

  testWidgets("#940r9-7 a client's check-ins not read says so, never that nothing was sent", (tester) async {
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    when(api.getCheckIns(any, since: anyNamed('since'), limit: anyNamed('limit'))).thenThrow(Exception('offline'));
    await run(tester, () => CheckIns.of(contextOf(tester)).load(again: true));
    await settle(tester);
    expect(find.byKey(AppKeys.coachingCheckInSchedule), findsOneWidget);
    expect(find.text('Nothing sent yet'), findsNothing);
    expect(find.byKey(AppKeys.coachingCheckInFeedRetry), findsOneWidget);
  });

  testWidgets('#940r10-1 a schedule held here, its read failing, offers Retry for its check-ins, not a spinner', (
    tester,
  ) async {
    // held from an earlier launch; the server out of reach now
    when(db.getCheckInSchedules(any)).thenAnswer(
      (_) async => [
        CheckInSchedule.fromJson({
          'connectionId': 'c-sam',
          'every': 'week',
          'startsOn': '2026-12-28',
          'content': 'sealed elsewhere',
          'updatedAt': '2026-12-01T00:00:00Z',
        }),
      ],
    );
    when(api.getCheckInSchedules()).thenThrow(Exception('offline'));
    when(api.getCheckIns(any, since: anyNamed('since'), limit: anyNamed('limit'))).thenThrow(Exception('offline'));
    await pump(tester);
    await client(tester);
    expect(find.byKey(AppKeys.coachingCheckInSchedule), findsOneWidget);
    expect(find.text('Nothing sent yet'), findsNothing);
    expect(find.byKey(AppKeys.coachingCheckInFeedRetry), findsOneWidget);
  });

  testWidgets(
    '#940r10-2 #940r11-12 #940r11-14 a schedule changed elsewhere stays as it was opened, not to be edited, while the read that brings it runs',
    (
      tester,
    ) async {
      await pump(tester);
      await client(tester);
      await scheduled(tester, const [weight]);
      expect(find.byKey(AppKeys.coachingCheckInEdit), findsOneWidget);
      // changed on the coach's other device; the read that brings it holds at
      // the client's check-ins
      final context = contextOf(tester);
      final changed = await run(
        tester,
        () => DeviceKeys.of(context).sealForTwo(
          't1',
          itemId: 'c-sam',
          connectionId: 'c-sam',
          kind: 'check_in_schedule',
          fields: {
            'f': [const KnownField(.waist).toFields()],
          },
          lengths: CheckInSchedule.lengths,
        ),
      );
      when(api.getCheckInSchedules()).thenAnswer(
        (_) async => CheckInSchedules(
          schedules: [
            CheckInSchedule.fromJson({
              'connectionId': 'c-sam',
              'every': 'week',
              'startsOn': '2026-12-28',
              'content': changed,
              'updatedAt': '2026-12-02T00:00:00Z',
            }),
          ],
        ),
      );
      final feed = Completer<CheckInChanges>();
      when(api.getCheckIns(any, since: anyNamed('since'), limit: anyNamed('limit'))).thenAnswer((_) => feed.future);
      unawaited(CheckIns.of(context).load(again: true));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('Not opened on this device yet'), findsNothing);
        // #940r11-12: shown as last opened, never edited from: saving it would
        // put the old fields over the change
        expect(find.text('Weight'), findsOneWidget);
        expect(find.byKey(AppKeys.coachingCheckInEdit), findsNothing);
      }
      feed.complete(const CheckInChanges(checkIns: [], deleted: [], cursor: 'c', hasMore: false));
      // #940r11-14: and once it ends, never unopened on the way to the new fields
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        expect(find.text('Not opened on this device yet'), findsNothing);
      }
      await settle(tester);
      expect(find.text('Waist'), findsOneWidget, reason: 'the change, opened');
    },
  );

  testWidgets("#940r10-6 a coach's own field named as one Heart knows is that one", (tester) async {
    await pump(tester);
    await client(tester);
    await tester.tap(find.byKey(AppKeys.coachingCheckInAsk));
    await settle(tester);
    await tapIn(tester, AppKeys.coachingCheckInAddField);
    await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldName), 'waist ');
    await tester.pump();
    await tester.tap(find.byKey(AppKeys.coachingCheckInFieldSave));
    await settle(tester);
    final editor = find.byKey(AppKeys.coachingCheckInEditor);
    expect(find.descendant(of: editor, matching: find.text('Waist'), skipOffstage: false), findsOneWidget);
    expect(find.descendant(of: editor, matching: find.text('waist'), skipOffstage: false), findsNothing);
  });

  testWidgets("#940r11-16 pulling a client's page down waits for their record, not every check-in read", (
    tester,
  ) async {
    await pump(tester);
    await client(tester);
    // the check-ins read again holds; the record answers at once
    final reading = Completer<CheckInSchedules>();
    when(api.getCheckInSchedules()).thenAnswer((_) => reading.future);
    await tester.fling(find.byType(ListView).first, const Offset(0, 400), 1000);
    await tester.pump();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(RefreshProgressIndicator), findsNothing, reason: 'done once the record is');
    reading.complete(const CheckInSchedules(schedules: []));
    await settle(tester);
  });

  testWidgets("#940w1-19 a refusal is said as it lands, off the client's page too", (tester) async {
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    final stopping = Completer<CheckInSchedule?>();
    when(api.deleteCheckInSchedule(any, at: anyNamed('at'))).thenAnswer((_) => stopping.future);
    await editor(tester);
    await tapIn(tester, AppKeys.coachingCheckInStop);
    await settle(tester);
    // the coach has moved on
    await open(tester, '/coaching/clients');
    stopping.completeError(
      const ServerRefusal(status: 400, code: 'bad_request', method: 'DELETE', route: '/v1/check-in-schedules/{id}'),
    );
    await settle(tester, 20);
    expect(find.text("Couldn't save the check-ins. Try again."), findsOneWidget);
  });

  testWidgets("#940w1-20 a coach's own field added and then unchecked stays to be checked again", (tester) async {
    await pump(tester);
    await client(tester);
    await tester.tap(find.byKey(AppKeys.coachingCheckInAsk));
    await settle(tester);
    await tapIn(tester, AppKeys.coachingCheckInAddField);
    await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldName), 'Grip');
    await tester.pump();
    await tester.tap(find.byKey(AppKeys.coachingCheckInFieldSave));
    await settle(tester);
    final grip = find.ancestor(of: find.text('Grip'), matching: find.byType(CheckboxListTile));
    await tester.ensureVisible(grip);
    await tester.tap(grip);
    await settle(tester);
    expect(find.text('Grip'), findsOneWidget, reason: 'unchecked, still there');
  });

  testWidgets('#940w1-26 a check-in this device can never open says so on its row', (tester) async {
    when(api.getCheckIns(any, since: anyNamed('since'), limit: anyNamed('limit'))).thenAnswer(
      (_) async => CheckInChanges(
        checkIns: [
          CheckIn(
            id: 'k1',
            connectionId: 'c-sam',
            clientId: 'sam',
            content: 'not sealed for this device',
            sentAt: DateTime.utc(2026, 12, 1),
            updatedAt: DateTime.utc(2026, 12, 1),
          ),
        ],
        deleted: const [],
        cursor: 'c',
        hasMore: false,
      ),
    );
    final held = <String, StoredCheckInItem>{};
    when(
      db.takeCheckIns(
        any,
        any,
        checkIns: anyNamed('checkIns'),
        removed: anyNamed('removed'),
        cursor: anyNamed('cursor'),
        keep: anyNamed('keep'),
      ),
    ).thenAnswer((invocation) async {
      for (final CheckIn each in invocation.namedArguments[#checkIns] as Iterable) {
        held[each.id] = (checkIn: each, pending: false, deleted: false);
      }
    });
    when(db.getCheckIns(any)).thenAnswer((_) async => [...held.values]);
    await pump(tester);
    await client(tester);
    final row = find.byKey(AppKeys.coachingCheckIn('k1'), skipOffstage: false);
    expect(find.descendant(of: row, matching: find.text("Can't be opened on this device")), findsOneWidget);
  });

  testWidgets("#940w2-14 a coach's own field added again after unchecking it is the same row", (tester) async {
    await pump(tester);
    await client(tester);
    await tester.tap(find.byKey(AppKeys.coachingCheckInAsk));
    await settle(tester);
    Future<void> add() async {
      await tapIn(tester, AppKeys.coachingCheckInAddField);
      await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldName), 'Grip');
      await tester.pump();
      await tester.tap(find.byKey(AppKeys.coachingCheckInFieldSave));
      await settle(tester);
    }

    await add();
    final grip = find.ancestor(of: find.text('Grip'), matching: find.byType(CheckboxListTile));
    await tester.ensureVisible(grip);
    await tester.tap(grip);
    await settle(tester);
    await add();
    expect(find.text('Grip'), findsOneWidget);
  });

  testWidgets('#940w2-17 a refusal closes its own Stopped, never another snack that is up', (tester) async {
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    final stopping = Completer<CheckInSchedule?>();
    when(api.deleteCheckInSchedule(any, at: anyNamed('at'))).thenAnswer((_) => stopping.future);
    await editor(tester);
    await tapIn(tester, AppKeys.coachingCheckInStop);
    await settle(tester);
    // something else said meanwhile
    final messenger = ScaffoldMessenger.of(tester.element(find.byType(ClientPage)));
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(const SnackBar(content: Text('Something else'), persist: false));
    await settle(tester);
    stopping.completeError(
      const ServerRefusal(status: 400, code: 'bad_request', method: 'DELETE', route: '/v1/check-in-schedules/{id}'),
    );
    await settle(tester, 15);
    expect(find.text('Something else'), findsOneWidget, reason: 'still up');
    // and the refusal, after it
    await settle(tester, 60);
    expect(find.text("Couldn't save the check-ins. Try again."), findsOneWidget);
  });

  testWidgets('#940w3-16 a refusal withdraws its Stopped still waiting behind another snack', (tester) async {
    await pump(tester);
    await client(tester);
    await scheduled(tester, const [weight]);
    final stopping = Completer<CheckInSchedule?>();
    when(api.deleteCheckInSchedule(any, at: anyNamed('at'))).thenAnswer((_) => stopping.future);
    await editor(tester);
    // something said before the stop: its Stopped waits behind it
    final messenger = ScaffoldMessenger.of(tester.element(find.byType(ClientPage)));
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(const SnackBar(content: Text('Something else'), persist: false));
    await tapIn(tester, AppKeys.coachingCheckInStop);
    await settle(tester);
    stopping.completeError(
      const ServerRefusal(status: 400, code: 'bad_request', method: 'DELETE', route: '/v1/check-in-schedules/{id}'),
    );
    await settle(tester, 15);
    expect(find.text('Something else'), findsOneWidget, reason: 'still up');
    // what comes after it: the refusal, never a Stopped that isn't so
    var refused = false;
    for (var i = 0; i < 12; i++) {
      await settle(tester);
      expect(find.text('Check-ins stopped'), findsNothing);
      refused |= find.text("Couldn't save the check-ins. Try again.").evaluate().isNotEmpty;
    }
    expect(refused, isTrue);
  });

  testWidgets('#940w2-19 a check-in on a device with no thread for it says so, not that a key is to come', (
    tester,
  ) async {
    when(api.getCheckInSchedules()).thenAnswer(
      (_) async => CheckInSchedules(
        schedules: [
          CheckInSchedule.fromJson({
            'connectionId': 'c-sam',
            'every': 'week',
            'startsOn': '2026-12-28',
            'content': 'sealed elsewhere',
            'updatedAt': '2026-12-01T00:00:00Z',
          }),
        ],
      ),
    );
    when(api.getThreads()).thenAnswer((_) async => []);
    when(api.openThread('c-sam')).thenThrow(Exception('offline'));
    when(api.getCheckIns(any, since: anyNamed('since'), limit: anyNamed('limit'))).thenAnswer(
      (_) async => CheckInChanges(
        checkIns: [
          CheckIn(
            id: 'k1',
            connectionId: 'c-sam',
            clientId: 'sam',
            content: 'sealed elsewhere',
            sentAt: DateTime.utc(2026, 12, 1),
            updatedAt: DateTime.utc(2026, 12, 1),
          ),
        ],
        deleted: const [],
        cursor: 'c',
        hasMore: false,
      ),
    );
    final held = <String, StoredCheckInItem>{};
    when(
      db.takeCheckIns(
        any,
        any,
        checkIns: anyNamed('checkIns'),
        removed: anyNamed('removed'),
        cursor: anyNamed('cursor'),
        keep: anyNamed('keep'),
      ),
    ).thenAnswer((invocation) async {
      for (final CheckIn each in invocation.namedArguments[#checkIns] as Iterable) {
        held[each.id] = (checkIn: each, pending: false, deleted: false);
      }
    });
    when(db.getCheckIns(any)).thenAnswer((_) async => [...held.values]);
    await pump(tester);
    await client(tester);
    final row = find.byKey(AppKeys.coachingCheckIn('k1'), skipOffstage: false);
    expect(find.descendant(of: row, matching: find.text('Not opened on this device yet')), findsOneWidget);
  });

  testWidgets('#940w2-21 a field named as one Heart knows, with a unit typed, says it keeps its own', (tester) async {
    await pump(tester);
    await client(tester);
    await tester.tap(find.byKey(AppKeys.coachingCheckInAsk));
    await settle(tester);
    await tapIn(tester, AppKeys.coachingCheckInAddField);
    await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldName), 'Waist');
    await tester.enterText(find.byKey(AppKeys.coachingCheckInFieldUnit), 'inches');
    await tester.pump();
    await tester.tap(find.byKey(AppKeys.coachingCheckInFieldSave));
    await settle(tester);
    expect(
      find.descendant(
        of: find.byKey(AppKeys.coachingCheckInEditor),
        matching: find.text('Waist is one Heart knows, in cm'),
      ),
      findsOneWidget,
    );
  });
}

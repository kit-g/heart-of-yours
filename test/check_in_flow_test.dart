import 'dart:async';

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:heart/presentation/routes/body/body.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';

/// Check-ins on the client's side (#910), on the whole app: the form, and
/// where check-ins show.
void main() {
  late MockLocalDatabase db;
  late MockApi api;
  late MockCdn cdn;
  late Map<String, StoredEntry> held;
  late Map<String, SealedEntry> server;
  late Map<String, StoredCheckInItem> sent;

  final coach = Connection(
    targetId: 'alex',
    role: .student,
    domain: .fitness,
    status: .active,
    createdAt: DateTime.utc(2026, 11, 8),
    connectionId: 'c1',
    acceptedAt: DateTime.utc(2026, 11, 8),
    name: 'Alex',
  );
  final thread = Thread(id: 't1', connectionId: 'c1', otherId: 'alex', otherName: 'Alex');

  const weight = KnownField(.bodyWeight);

  setUp(() {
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
    when(api.openThread('c1')).thenAnswer((_) async => thread);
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
      'feature-yourCoach': 'on',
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

  DateTime today() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  Future<void> settle(WidgetTester tester, [int times = 10]) => tester.pumpTimes(times);

  Finder field(BodyField field) => find.byKey(AppKeys.bodyField(field.key));

  String day(DateTime date) => date.toIso8601String().substring(0, 10);

  CheckInRequest request({required List<DateTime> due}) {
    return CheckInRequest(
      schedule: CheckInSchedule.fromJson({
        'connectionId': 'c1',
        'every': 'week',
        'startsOn': day(due.first),
        'content': 'sealed',
        'updatedAt': '2026-12-01T00:00:00Z',
        'due': [
          for (final each in due) {'dueOn': day(each)},
        ],
      }),
      fields: const OpenedTo([weight]),
      asCoach: false,
    );
  }

  Future<void> form(WidgetTester tester, CheckInRequest request) async {
    await open(tester, '/profile/body');
    unawaited(showCheckInForm(contextOf(tester), request: request, fields: const [weight]));
    await settle(tester);
  }

  Future<void> send(WidgetTester tester) async {
    // the keyboard down first, as a person's tap would find it
    await tester.testTextInput.receiveAction(.done);
    await tester.pump();
    await tester.ensureVisible(find.byKey(AppKeys.checkInSend));
    await tester.pumpTimes(3);
    await tester.tap(find.byKey(AppKeys.checkInSend));
    await settle(tester, 20);
  }

  testWidgets("#939-5 with Your coach off, Body reads no coach's schedules", (tester) async {
    await pump(tester, prefs: {'feature-yourCoach': 'off'});
    await open(tester, '/profile/body');
    await settle(tester);
    verifyNever(api.getCheckInSchedules());
  });

  testWidgets('#939-6 a check-in sent closes the form, whatever logging the numbers here comes to', (tester) async {
    await pump(tester);
    await form(tester, request(due: [today()]));
    await tester.enterText(field(weight), '63');
    when(db.storeSealedEntries(any, any)).thenThrow(StateError('disk full'));
    await send(tester);
    expect(find.byKey(AppKeys.checkInForm), findsNothing);
    expect(sent, hasLength(1));
  });

  testWidgets('#939-13 sent two days early, a check-in answers the next date', (tester) async {
    final next = today().add(const Duration(days: 2));
    await pump(tester);
    await form(tester, request(due: [next]));
    await tester.enterText(field(weight), '63');
    await send(tester);
    expect(sent.values.single.checkIn.dueOn, next);
  });

  testWidgets('#939-14 Send waits until something is filled in', (tester) async {
    await pump(tester);
    await form(tester, request(due: [today()]));
    await tester.enterText(field(weight), '');
    await tester.pump();
    expect(tester.widget<PrimaryButton>(find.byKey(AppKeys.checkInSend)).onPressed, isNull);
  });

  testWidgets("#939-8 Body going off leaves the client's reminder choice as it is", (tester) async {
    when(api.getCheckInSchedules()).thenAnswer(
      (_) async => CheckInSchedules(
        schedules: [
          CheckInSchedule.fromJson({
            ...request(due: [today()]).schedule.toMap(),
            'reminders': true,
          }),
        ],
      ),
    );
    when(api.putCheckInReminders(any, on: anyNamed('on'), at: anyNamed('at'))).thenAnswer(
      (invocation) async => CheckInSchedule.fromJson({
        ...request(due: [today()]).schedule.toMap(),
        'reminders': invocation.namedArguments[#on],
      }),
    );
    await pump(tester);
    await open(tester, '/profile/body');
    await settle(tester);
    expect(CheckIns.of(contextOf(tester)).given.single.schedule.reminders, isTrue);

    Preferences.of(contextOf(tester)).setFeature(.body, on: false);
    await settle(tester);
    verifyNever(api.putCheckInReminders(any, on: anyNamed('on'), at: anyNamed('at')));
    expect(CheckIns.of(contextOf(tester)).given.single.schedule.reminders, isTrue);
  });
}

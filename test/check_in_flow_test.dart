import 'dart:async';

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:heart/core/utils/body.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/redacted.dart';
import 'package:heart_health/heart_health.dart';
import 'package:heart_models/heart_models.dart' hide Health;
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';
import 'support/health_fakes.dart';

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
  const waist = KnownField(.waist);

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
    when(db.getOwedReminders(any)).thenAnswer((_) async => {});
    when(db.storeOwedReminders(any, any)).thenAnswer((_) async {});
    when(db.getReminderChoices(any)).thenAnswer((_) async => {});
    when(db.storeReminderChoices(any, any)).thenAnswer((_) async {});
    when(db.getCheckInDrafts(any)).thenAnswer((_) async => []);
    when(db.storeCheckInDrafts(any, any)).thenAnswer((_) async {});
  });

  Future<void> pump(
    WidgetTester tester, {
    Map<String, Object> prefs = const {},
    bool keys = true,
    MemoryKeyVault? vault,
    bool bodyAsked = true,
    CheckIns Function(BuildContext context)? checkIns,
    HealthService? health,
  }) async {
    SharedPreferences.setMockInitialValues({
      ...pastOnboarding(),
      'weightUnit': 'metric',
      'distanceUnit': 'metric',
      if (bodyAsked) 'feature-body': 'on',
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
      checkIns: checkIns,
      healthDevice: health,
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

  Body body(WidgetTester tester) => Body.of(contextOf(tester));

  Future<void> logged(WidgetTester tester, BodyField field, DateTime day, double value) async {
    var done = false;
    unawaited(body(tester).log(field, day, value).whenComplete(() => done = true));
    for (var i = 0; i < 50 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(done, isTrue, reason: 'logging $field never finished');
  }

  String day(DateTime date) => date.toIso8601String().substring(0, 10);

  CheckInRequest request({required List<DateTime> due, List<BodyField> fields = const [weight]}) {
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
      fields: OpenedTo(fields),
      asCoach: false,
    );
  }

  /// The coach's [request] for [fields], as this device holds it and the
  /// server lists it: set before the app is pumped, so its first read finds it.
  void asks(CheckInRequest request, {List<BodyField> fields = const [weight]}) {
    final schedule = request.schedule;
    when(db.getCheckInSchedules(any)).thenAnswer((_) async => [schedule]);
    when(api.getCheckInSchedules()).thenAnswer((_) async => CheckInSchedules(schedules: [schedule]));
    when(db.getOpenedSchedules(any)).thenAnswer(
      (_) async => {
        schedule.connectionId: {
          'content': schedule.content,
          'f': [for (final field in fields) field.toFields()],
        },
      },
    );
  }

  /// The check-in form, as the client opens it: from the coach's request on
  /// their Body page.
  Future<void> form(WidgetTester tester) async {
    await open(tester, '/profile/body');
    await settle(tester);
    await tester.ensureVisible(find.byKey(AppKeys.checkInFill));
    await tester.pumpTimes(3);
    await tester.tap(find.byKey(AppKeys.checkInFill));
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

  testWidgets("#939w5-10 Profile's read for the offer that couldn't go is tried again on the app's return", (
    tester,
  ) async {
    when(api.getCheckInSchedules()).thenThrow(Exception('offline'));
    await pump(tester, bodyAsked: false);
    await open(tester, '/profile');
    await settle(tester);
    final reads = verify(api.getCheckInSchedules()).callCount;
    expect(reads, greaterThan(0));
    when(api.getCheckInSchedules()).thenAnswer((_) async => const CheckInSchedules(schedules: []));
    // away from the app, and back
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
    await settle(tester);
    verify(api.getCheckInSchedules()).called(greaterThan(0));
  });

  testWidgets("#939w3-11 with Body declined, Profile reads no coach's schedules: no offer can show", (tester) async {
    await pump(tester, prefs: {'feature-body': 'off'});
    await open(tester, '/profile');
    await settle(tester);
    verifyNever(api.getCheckInSchedules());
  });

  testWidgets("#939-5 with Your coach off, Body reads no coach's schedules", (tester) async {
    await pump(tester, prefs: {'feature-yourCoach': 'off'});
    await open(tester, '/profile/body');
    await settle(tester);
    verifyNever(api.getCheckInSchedules());
  });

  testWidgets('#939-6 a check-in sent closes the form, whatever logging the numbers here comes to', (tester) async {
    asks(request(due: [today()]));
    await pump(tester);
    await form(tester);
    await tester.enterText(field(weight), '63');
    when(db.storeSealedEntries(any, any)).thenThrow(StateError('disk full'));
    await send(tester);
    expect(find.byKey(AppKeys.checkInForm), findsNothing);
    expect(sent, hasLength(1));
  });

  testWidgets('#939-13 sent two days early, a check-in answers the next date', (tester) async {
    final next = today().add(const Duration(days: 2));
    asks(request(due: [next]));
    await pump(tester);
    await form(tester);
    await tester.enterText(field(weight), '63');
    await send(tester);
    expect(sent.values.single.checkIn.dueOn, next);
  });

  testWidgets('a check-in answers the date due that nothing answers yet', (tester) async {
    final yesterday = today().subtract(const Duration(days: 1));
    asks(request(due: [yesterday, today().add(const Duration(days: 6))]));
    await pump(tester);
    await form(tester);
    await tester.enterText(field(weight), '63');
    await send(tester);
    expect(sent.values.single.checkIn.dueOn, yesterday);
  });

  testWidgets('a check-in five days early answers no date, and says so', (tester) async {
    asks(request(due: [today().add(const Duration(days: 5))]));
    await pump(tester);
    await form(tester);
    expect(find.byKey(AppKeys.checkInAnswersNone), findsOneWidget);
  });

  testWidgets("#939w5-12 a paused coaching's check-ins say they're paused, and how often once", (tester) async {
    when(api.getConnections()).thenAnswer(
      (_) async => [
        Connection(
          targetId: 'alex',
          role: .student,
          domain: .fitness,
          status: .paused,
          createdAt: DateTime.utc(2026, 11, 8),
          connectionId: 'c1',
          acceptedAt: DateTime.utc(2026, 11, 8),
          name: 'Alex',
        ),
      ],
    );
    asks(request(due: [today()]));
    await pump(tester);
    await open(tester, '/profile/body');
    await settle(tester);
    expect(find.text('Paused while your coaching is'), findsOneWidget);
    expect(find.text('Your coach asks every week'), findsOneWidget);
  });

  testWidgets('#939w6-11 a schedule with no date to come says how often once', (tester) async {
    // started in the past, its dates all answered
    asks(
      CheckInRequest(
        schedule: CheckInSchedule.fromJson({
          'connectionId': 'c1',
          'every': 'week',
          'startsOn': day(today().add(const Duration(days: 400))),
          'content': 'sealed',
          'updatedAt': '2026-12-01T00:00:00Z',
          'due': [],
        }),
        fields: const OpenedTo([weight]),
        asCoach: false,
      ),
    );
    await pump(tester);
    await open(tester, '/profile/body');
    await settle(tester);
    expect(find.text('Your coach asks every week'), findsOneWidget);
  });

  testWidgets('#939-14 Send waits until something is filled in', (tester) async {
    asks(request(due: [today()]));
    await pump(tester);
    await form(tester);
    await tester.enterText(field(weight), '');
    await tester.pump();
    expect(tester.widget<PrimaryButton>(find.byKey(AppKeys.checkInSend)).onPressed, isNull);
  });

  void serves(List<CheckInSchedule> schedules) {
    when(api.getCheckInSchedules()).thenAnswer((_) async => CheckInSchedules(schedules: schedules));
    when(api.putCheckInReminders(any, on: anyNamed('on'), at: anyNamed('at'))).thenAnswer(
      (invocation) async => CheckInSchedule.fromJson({
        ...schedules.firstWhere((each) => each.connectionId == invocation.positionalArguments.single).toMap(),
        'reminders': invocation.namedArguments[#on],
      }),
    );
  }

  CheckInSchedule reminding(CheckInSchedule schedule, bool on) =>
      CheckInSchedule.fromJson({...schedule.toMap(), 'reminders': on});

  testWidgets("#940r2-2 Body off turns the server's reminders off, and on again brings back the choice", (
    tester,
  ) async {
    serves([
      reminding(request(due: [today()]).schedule, true),
    ]);
    await pump(tester);
    await open(tester, '/profile/body');
    await settle(tester);

    Preferences.of(contextOf(tester)).setFeature(.body, on: false);
    await settle(tester);
    verify(api.putCheckInReminders('c1', on: false, at: anyNamed('at'))).called(1);
    expect(CheckIns.of(contextOf(tester)).remindsOf('c1'), isTrue, reason: 'the choice stands');

    Preferences.of(contextOf(tester)).setFeature(.body, on: true);
    await settle(tester);
    verify(api.putCheckInReminders('c1', on: true, at: anyNamed('at'))).called(1);
  });

  testWidgets('#939r2-1 a check-in sent as its sheet is closed closes nothing else', (tester) async {
    asks(request(due: [today()]));
    await pump(tester);
    await form(tester);
    await tester.enterText(field(weight), '63');
    final keeping = Completer<void>();
    when(db.storeCheckIns(any, any)).thenAnswer((_) => keeping.future);
    await send(tester);
    Navigator.of(tester.element(find.byKey(AppKeys.checkInForm))).pop();
    await settle(tester);
    keeping.complete();
    await settle(tester);
    expect(find.byKey(AppKeys.bodyPage), findsOneWidget);
  });

  testWidgets("#939r2-2 a check-in logs as the client's own only what they wrote; the coach gets it all", (
    tester,
  ) async {
    final yesterday = today().subtract(const Duration(days: 1));
    asks(
      request(due: [today()], fields: const [weight, waist]),
      fields: const [weight, waist],
    );
    await pump(tester);
    await logged(tester, weight, yesterday, 63);
    await logged(tester, waist, yesterday, 71);
    await form(tester);
    await tester.enterText(field(weight), '62');
    await send(tester);
    expect(body(tester).valuesOf(waist), hasLength(1), reason: 'the untouched waist is not logged again');
    expect(body(tester).latest(weight)?.value, 62);
  });

  testWidgets("#939r3-5 yes to the coaches' ask turns on reminders of every schedule it was about", (tester) async {
    final other = Connection(
      targetId: 'dana',
      role: .student,
      domain: .running,
      status: .active,
      createdAt: DateTime.utc(2026, 11, 8),
      connectionId: 'c2',
      acceptedAt: DateTime.utc(2026, 11, 8),
      name: 'Dana',
    );
    when(api.getConnections()).thenAnswer((_) async => [coach, other]);
    when(api.openThread('c2'))
        .thenAnswer((_) async => Thread(id: 't2', connectionId: 'c2', otherId: 'dana', otherName: 'Dana'));
    final first = request(due: [today()]).schedule;
    serves([
      first,
      CheckInSchedule.fromJson({...first.toMap(), 'connectionId': 'c2'}),
    ]);
    await pump(tester, bodyAsked: false);
    await open(tester, '/profile');
    await settle(tester);
    await tester.ensureVisible(find.byKey(AppKeys.bodyAccept));
    await tester.pumpTimes(3);
    await tester.tap(find.byKey(AppKeys.bodyAccept));
    await settle(tester);
    expect(Preferences.of(contextOf(tester)).isOn(.body), isTrue);
    // the offer was about every schedule given: each is on, as it says
    verify(api.putCheckInReminders('c1', on: true, at: anyNamed('at'))).called(greaterThan(0));
    verify(api.putCheckInReminders('c2', on: true, at: anyNamed('at'))).called(greaterThan(0));
  });

  testWidgets('#939r2-7 taking a check-in back that fails says so', (tester) async {
    serves([
      request(due: [today()]).schedule,
    ]);
    // the recovery key offered before: nothing over the list
    asks(request(due: [today()]));
    await pump(tester, prefs: {'recoveryKeyOffered': true});
    await form(tester);
    await tester.enterText(field(weight), '63');
    await send(tester);
    await settle(tester);
    when(db.storeCheckIns(any, any)).thenThrow(StateError('disk full'));
    final undo = find.byTooltip('Take back');
    await tester.scrollUntilVisible(undo.first, 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpTimes(3);
    await tester.tap(undo.first);
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text("Couldn't save. Try again."), findsOneWidget);
  });

  testWidgets('#939r3-10 a schedule not yet read on this device, offline, says so, not that a key is missing', (
    tester,
  ) async {
    final held = request(due: [today()]).schedule;
    when(db.getCheckInSchedules(any)).thenAnswer((_) async => [held]);
    when(api.openThread('c1')).thenThrow(Exception('offline'));
    when(api.getThreads()).thenThrow(Exception('offline'));
    when(api.getCheckInSchedules()).thenThrow(Exception('offline'));
    await pump(tester);
    await open(tester, '/profile/body');
    await settle(tester);
    expect(find.text("Waiting for a key from your coach's device"), findsNothing);
    expect(find.text("Opens once you're online"), findsOneWidget);
  });

  testWidgets('#939r7-1 the check-in form is hidden from a screenshot of the app', (tester) async {
    asks(request(due: [today()]));
    await pump(tester);
    await form(tester);
    expect(
      find.ancestor(of: find.byKey(AppKeys.checkInForm), matching: find.byType(RedactedInCapture)),
      findsOneWidget,
    );
  });

  testWidgets("#939r7-3 a number from days ago isn't sent to the coach as today's", (tester) async {
    asks(
      request(due: [today()], fields: const [weight, waist]),
      fields: const [weight, waist],
    );
    await pump(tester);
    await logged(tester, weight, today().subtract(const Duration(days: 12)), 63);
    await form(tester);
    await tester.enterText(field(waist), '71');
    await send(tester);
    final opened = sent.values.single;
    final values = CheckIns.of(contextOf(tester)).sentOn('c1').single.opened as OpenedTo<CheckInValues>;
    expect(opened, isNotNull);
    expect(values.value.values.keys, [waist], reason: 'the weight was twelve days old');
  });

  testWidgets("#939r8-2 a check-in the coach hasn't got yet says it waits, not that it was sent", (tester) async {
    serves([
      request(due: [today()]).schedule,
    ]);
    when(api.putCheckIn(any)).thenThrow(Exception('offline'));
    asks(request(due: [today()]));
    await pump(tester);
    await form(tester);
    await tester.enterText(field(weight), '63');
    await send(tester);
    await settle(tester);
    final row = find.byKey(AppKeys.checkInSent(sent.keys.single), skipOffstage: false);
    expect(find.descendant(of: row, matching: find.textContaining('Sent')), findsNothing);
    expect(find.descendant(of: row, matching: find.text('Waiting to send')), findsOneWidget);
  });

  Future<void> away(WidgetTester tester) async {
    for (final state in const <AppLifecycleState>[.inactive, .hidden, .paused, .hidden, .inactive, .resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    await settle(tester);
  }

  testWidgets('#939r8-4 with Body off, coming back reads no check-ins for a client', (tester) async {
    serves([
      request(due: [today()]).schedule,
    ]);
    await pump(tester, prefs: {'feature-body': 'off'});
    // read once, whatever for: coming back reads again what was read
    await CheckIns.of(contextOf(tester)).load();
    await settle(tester);
    clearInteractions(api);
    await away(tester);
    verifyNever(api.getCheckInSchedules());
    verifyNever(api.getCheckIns(any, since: anyNamed('since'), limit: anyNamed('limit')));
    verifyNever(api.putCheckIn(any));
  });

  testWidgets("#939r8-4 with Body off and Coach people on, coming back neither sends nor opens a client's check-in", (
    tester,
  ) async {
    serves([
      request(due: [today()]).schedule,
    ]);
    when(api.putCheckIn(any)).thenThrow(Exception('offline'));
    asks(request(due: [today()]));
    await pump(tester, prefs: {'feature-coachPeople': 'on'});
    await form(tester);
    await tester.enterText(field(weight), '63');
    await send(tester);
    await settle(tester);
    expect(sent, hasLength(1), reason: 'one owed');

    Preferences.of(contextOf(tester)).setFeature(.body, on: false);
    await settle(tester);
    when(api.putCheckIn(any)).thenAnswer((invocation) async => invocation.positionalArguments.single as CheckIn);
    clearInteractions(api);
    await away(tester);
    verifyNever(api.putCheckIn(any));
    verifyNever(api.openThread(any));
    verifyNever(api.getCheckIns('c1', since: anyNamed('since'), limit: anyNamed('limit')));
  });

  testWidgets('#939r8-6 Profile asks for the check-ins read once, however often it builds while that is idle', (
    tester,
  ) async {
    // check-ins that count what is asked of them, and stay idle: a read
    // asked for and not yet begun
    late _CountedCheckIns checkIns;
    await pump(
      tester,
      checkIns: (context) => checkIns = _CountedCheckIns(
        service: RemoteCheckIns(api),
        local: LocalCheckIns(db),
        cipher: DeviceKeys.of(context),
        sideOf: (_, _) => null,
        threadOf: (_) async => throw StateError('no thread here'),
        connections: () => const [],
      ),
    );
    await open(tester, '/profile');
    await settle(tester);
    expect(checkIns.status, CoachingStatus.idle);
    final asked = checkIns.loads;
    expect(asked, greaterThan(0), reason: 'Profile asks for it');
    final section = find.byWidgetPredicate((widget) => widget.runtimeType.toString() == '_BodySection');
    expect(section, findsOneWidget);
    for (var i = 0; i < 5; i++) {
      tester.element(section).markNeedsBuild();
      await tester.pump();
    }
    expect(checkIns.loads, asked, reason: 'the read already asked for is the one');
  });

  testWidgets("#939r9-1 today's calories spent so far, sent to the coach, aren't frozen as the client's own", (
    tester,
  ) async {
    const spent = KnownField(.activeEnergy);
    when(
      db.getDailyHealth(
        userId: anyNamed('userId'),
        metric: anyNamed('metric'),
        from: anyNamed('from'),
        to: anyNamed('to'),
      ),
    ).thenAnswer(
      (invocation) async => switch (invocation.namedArguments[#metric]) {
        HealthMetric.activeEnergy => [(day: today(), value: 300.0)],
        _ => const <HealthDailyValue>[],
      },
    );
    asks(
      request(due: [today()], fields: const [spent]),
      fields: const [spent],
    );
    await pump(tester, health: FakeHealthDevice());
    var done = false;
    unawaited(Health.of(contextOf(tester)).init().whenComplete(() => done = true));
    for (var i = 0; i < 20 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await form(tester);
    await tester.enterText(find.byKey(AppKeys.checkInNote), 'tired');
    await send(tester);
    expect(sent, hasLength(1), reason: 'sent to the coach');
    expect(body(tester).on(spent, today()), isNull, reason: 'a total so far stays Health\'s');
  });

  testWidgets('#939r9-2 a check-in sent as a dialog stands over its sheet closes the sheet, not the dialog', (
    tester,
  ) async {
    asks(request(due: [today()]));
    await pump(tester);
    // what sending waits on, here: the device's own copy first
    final landing = Completer<void>();
    when(db.storeCheckIns(any, any)).thenAnswer((invocation) async {
      await landing.future;
      for (final StoredCheckInItem each in invocation.positionalArguments[1] as Iterable) {
        sent[each.checkIn.id] = each;
      }
    });
    await form(tester);
    await tester.enterText(field(weight), '63');
    await tester.testTextInput.receiveAction(.done);
    await tester.pump();
    await tester.ensureVisible(find.byKey(AppKeys.checkInSend));
    await tester.pumpTimes(3);
    await tester.tap(find.byKey(AppKeys.checkInSend));
    await tester.pump();
    unawaited(
      showDialog<void>(
        context: contextOf(tester),
        useRootNavigator: true,
        builder: (_) => const AlertDialog(key: Key('over'), content: Text('over')),
      ),
    );
    await tester.pump();
    landing.complete();
    await settle(tester, 20);
    expect(find.byKey(const Key('over')), findsOneWidget, reason: 'what stood over it stays');
    expect(find.byKey(AppKeys.checkInForm), findsNothing, reason: 'the sheet closed');
  });

  testWidgets('#939r9-6 a check-in that logs the first number offers the recovery key', (tester) async {
    when(api.getKeyBackup()).thenAnswer((_) async => null);
    asks(request(due: [today()]));
    await pump(tester);
    await form(tester);
    await tester.enterText(field(weight), '63');
    await send(tester);
    expect(body(tester).on(weight, today())?.value, 63);
    expect(find.byKey(AppKeys.recoveryOffer), findsOneWidget);
  });

  testWidgets('#939r9-4 signed out and back into the same account, Profile asks for the read again', (tester) async {
    late _CountedCheckIns checkIns;
    await pump(
      tester,
      checkIns: (context) => checkIns = _CountedCheckIns(
        service: RemoteCheckIns(api),
        local: LocalCheckIns(db),
        cipher: DeviceKeys.of(context),
        sideOf: (_, _) => null,
        threadOf: (_) async => throw StateError('no thread here'),
        connections: () => const [],
      ),
    );
    await open(tester, '/profile');
    await settle(tester);
    final asked = checkIns.loads;
    // out and in again, with nothing built between
    checkIns
      ..onSignOut()
      ..userId = 'muffin';
    final section = find.byWidgetPredicate((widget) => widget.runtimeType.toString() == '_BodySection');
    tester.element(section).markNeedsBuild();
    await tester.pump();
    await tester.pump();
    expect(checkIns.loads, asked + 1, reason: 'a new session reads for itself');
  });

  testWidgets("#939r9-5 a note as long as the form takes always fits what's sealed", (tester) async {
    asks(request(due: [today()]));
    await pump(tester);
    await form(tester);
    await tester.enterText(field(weight), '63');
    // a thousand characters, each many bytes
    await tester.enterText(find.byKey(AppKeys.checkInNote), List.filled(1000, '👨‍👩‍👧‍👦').join());
    await send(tester);
    expect(find.byKey(AppKeys.checkInForm), findsNothing, reason: 'sent');
    expect(sent, hasLength(1));
  });

  testWidgets('#939r9-3 a take-back the server refuses shows as not taken back, with a try again', (tester) async {
    serves([
      request(due: [today()]).schedule,
    ]);
    when(api.deleteCheckIn(any, at: anyNamed('at'))).thenThrow(
      const ServerRefusal(status: 409, code: 'conflict', method: 'DELETE', route: '/v1/check-ins/{id}'),
    );
    asks(request(due: [today()]));
    await pump(tester, prefs: {'recoveryKeyOffered': true});
    await form(tester);
    await tester.enterText(field(weight), '63');
    await send(tester);
    await settle(tester);
    final id = sent.keys.single;
    final undo = find.byTooltip('Take back');
    await tester.scrollUntilVisible(undo.first, 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpTimes(3);
    await tester.tap(undo.first);
    await settle(tester, 20);
    final row = find.byKey(AppKeys.checkInSent(id), skipOffstage: false);
    expect(find.descendant(of: row, matching: find.text('Not taken back')), findsOneWidget);
    expect(find.byKey(AppKeys.checkInRetry(id), skipOffstage: false), findsOneWidget);
  });

  testWidgets('#939r10-5 a schedule that can never open here says to ask the coach to set it again', (tester) async {
    serves([
      CheckInSchedule.fromJson({
        ...request(due: [today()]).schedule.toMap(),
        'content': 'not sealed for this device',
      }),
    ]);
    await pump(tester);
    await open(tester, '/profile/body');
    await settle(tester);
    expect(find.byKey(AppKeys.checkInCard('c1')), findsOneWidget);
    expect(find.byKey(AppKeys.checkInFill), findsNothing);
    expect(find.text('Ask your coach to set it again'), findsOneWidget);
  });

  testWidgets('#939r10-6 a check-in sent today says so in lowercase, mid-sentence', (tester) async {
    serves([
      request(due: [today()]).schedule,
    ]);
    // one the coach has, from earlier today
    final now = DateTime.now().toUtc();
    sent['k1'] = (
      checkIn: CheckIn(
        id: 'k1',
        connectionId: 'c1',
        clientId: 'muffin',
        content: 'sealed',
        sentAt: now,
        updatedAt: now,
      ),
      pending: false,
      deleted: false,
    );
    await pump(tester, prefs: {'recoveryKeyOffered': true});
    await open(tester, '/profile/body');
    await settle(tester);
    final row = find.byKey(AppKeys.checkInSent('k1'), skipOffstage: false);
    expect(find.descendant(of: row, matching: find.text('Sent today')), findsOneWidget);
  });

  testWidgets('#939w6-10 a long paste into a note already begun is cut to fit, not dropped', (tester) async {
    asks(request(due: [today()]));
    await pump(tester);
    await form(tester);
    final note = find.byKey(AppKeys.checkInNote);
    await tester.enterText(note, 'Felt strong. ');
    await tester.enterText(note, 'Felt strong. ${List.filled(CheckIns.noteMostBytes, 'a').join()}');
    final kept = tester.widget<TextField>(note).controller!.text;
    expect(kept, startsWith('Felt strong. a'));
    expect(CheckIns.noteFits(kept), isTrue);
  });

  testWidgets('#939w1-15 a note near its limit takes only what fits, and keeps its end', (tester) async {
    asks(request(due: [today()]));
    await pump(tester);
    await form(tester);
    final note = find.byKey(AppKeys.checkInNote);
    // as full as sealing takes, many bytes a character
    final full = List.filled(240, '👨‍👩‍👧‍👦').join();
    await tester.enterText(note, full);
    final kept = tester.widget<TextField>(note).controller!.text;
    // something more, in its middle
    final middle = kept.characters.length ~/ 2;
    await tester.enterText(
      note,
      '${kept.characters.take(middle)}${List.filled(80, 'Ж').join()}${kept.characters.skip(middle)}',
    );
    // #939w6-10: what fits of the insert goes in; what was written stays,
    // its end too
    final now = tester.widget<TextField>(note).controller!.text;
    expect(now, startsWith(kept.characters.take(middle).join()));
    expect(now, endsWith(kept.characters.skip(middle).join()), reason: 'the end of what was written stays');
    expect(CheckIns.noteFits(now), isTrue);
  });
}

/// Check-ins that count every load asked of them, and begin none: what was
/// asked for stays idle.
class _CountedCheckIns extends CheckIns {
  new({
    required super.service,
    required super.local,
    required super.cipher,
    required super.sideOf,
    required super.threadOf,
    required super.connections,
  });

  var loads = 0;

  @override
  Future<void> load({bool again = false}) async => loads++;
}

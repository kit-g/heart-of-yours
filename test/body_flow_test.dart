import 'dart:async';

import 'package:clock/clock.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:heart/presentation/navigation/router/router.dart';
import 'package:heart_health/heart_health.dart';
import 'package:heart/presentation/routes/body/body.dart' show BodyFieldPage;
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/redacted.dart';
import 'package:heart_models/heart_models.dart' hide Health;
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/harness.dart';
import 'support/health_fakes.dart';

/// Body's forms and pages (#910), on the whole app: sealed under real keys,
/// kept in a device store and a server that are maps.
void main() {
  late MockLocalDatabase db;
  late MockApi api;
  late MockCdn cdn;
  late Map<String, StoredEntry> held;
  late Map<String, SealedEntry> server;

  const weight = KnownField(.bodyWeight);
  const waist = KnownField(.waist);
  const calories = KnownField(.calories);

  setUp(() {
    db = MockLocalDatabase();
    api = MockApi();
    cdn = MockCdn();
    held = {};
    server = {};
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
  });

  Future<void> pump(
    WidgetTester tester, {
    Map<String, Object> prefs = const {},
    bool keys = true,
    MemoryKeyVault? vault,
    HealthService? health,
  }) async {
    SharedPreferences.setMockInitialValues({
      ...pastOnboarding(),
      'weightUnit': 'metric',
      'distanceUnit': 'metric',
      'feature-body': 'on',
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

  /// What Body says, as a test reads it.
  Body body(WidgetTester tester) => Body.of(contextOf(tester));

  Future<void> logged(WidgetTester tester, BodyField field, DateTime day, double value) async {
    var done = false;
    unawaited(body(tester).log(field, day, value).whenComplete(() => done = true));
    for (var i = 0; i < 50 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(done, isTrue, reason: 'logging $field never finished');
  }

  Future<void> settle(WidgetTester tester, [int times = 10]) => tester.pumpTimes(times);

  Finder field(BodyField field) => find.byKey(AppKeys.bodyField(field.key));

  String textOf(WidgetTester tester, BodyField of) => tester.widget<TextField>(field(of)).controller!.text;

  Future<void> logGroup(WidgetTester tester, String group) async {
    await open(tester, '/profile/body');
    await tester.ensureVisible(find.byKey(AppKeys.bodyLogGroup(group)));
    await tester.tap(find.byKey(AppKeys.bodyLogGroup(group)));
    await settle(tester);
  }

  Future<void> save(WidgetTester tester) async {
    // a frame after typing: Save waits for something written
    await tester.pump();
    await tester.ensureVisible(find.byKey(AppKeys.bodySave));
    await tester.tap(find.byKey(AppKeys.bodySave));
    await settle(tester, 20);
  }

  testWidgets('a number logged here is sealed, kept and sent', (tester) async {
    await pump(tester);
    await logged(tester, weight, today(), 63.2);
    expect(body(tester).latest(weight)?.value, 63.2);
    expect(held, hasLength(1));
    expect(held.values.single.entry.content, isNot(contains('bodyWeight')));
  });

  testWidgets('#937-1 a form starts a day of food ungrouped, so 2150 kcal reads back as 2150', (tester) async {
    await pump(tester);
    await logged(tester, calories, today(), 2150);
    await logGroup(tester, 'food');
    expect(textOf(tester, calories), '2150');
  });

  testWidgets('#937-1 a field holding something that is not a number says so, and Save waits', (tester) async {
    await pump(tester);
    await logGroup(tester, 'weight');
    await tester.enterText(field(weight), '6,3.2');
    await tester.pump();
    expect(find.text('Not a number'), findsOneWidget);
    expect(tester.widget<PrimaryButton>(find.byKey(AppKeys.bodySave)).onPressed, isNull);
  });

  testWidgets("#937-2 picking another day starts the fields from that day's values", (tester) async {
    final day = today();
    if (day.day == 1) return markTestSkipped('needs yesterday in the month the picker opens on');
    final yesterday = day.subtract(const Duration(days: 1));
    await pump(tester);
    await logged(tester, weight, yesterday, 63);
    await logged(tester, weight, day, 64);
    await logGroup(tester, 'weight');
    expect(textOf(tester, weight), '64');

    await tester.tap(find.text('Today'));
    await settle(tester);
    await tester.tap(find.text('${yesterday.day}'));
    await tester.pump();
    await tester.tap(find.text('OK'));
    await settle(tester);
    expect(textOf(tester, weight), '63');
  });

  testWidgets("#937-3 a day's food starts empty on a day with none, and only what was changed is saved", (
    tester,
  ) async {
    final yesterday = today().subtract(const Duration(days: 1));
    await pump(tester);
    await logged(tester, calories, yesterday, 2000);
    await logged(tester, waist, yesterday, 71);
    await logGroup(tester, 'food');
    expect(textOf(tester, calories), '', reason: "yesterday's total says nothing of today");
    Navigator.of(tester.element(find.byKey(AppKeys.bodyLog))).pop();
    await settle(tester);

    await logGroup(tester, 'measurements');
    // an older value is a hint (#937r8-7)
    expect(tester.widget<TextField>(field(waist)).decoration?.hintText, '71');
    await tester.enterText(field(const KnownField(.hips)), '90');
    await save(tester);
    expect(body(tester).valuesOf(waist), hasLength(1), reason: 'the untouched waist is not logged again');
    expect(body(tester).latest(const KnownField(.hips))?.value, 90);
  });

  testWidgets('#937-4 with Body alone, Settings has Your devices', (tester) async {
    await pump(tester);
    await open(tester, '/profile/settings');
    await tester.scrollUntilVisible(find.byKey(AppKeys.yourDevices), 200, scrollable: find.byType(Scrollable).first);
    expect(find.byKey(AppKeys.yourDevices), findsOneWidget);
  });

  testWidgets('#937-5 where keys cannot be kept, Body is neither offered nor opened', (tester) async {
    await pump(tester, keys: false, prefs: {'feature-body': 'off'});
    await open(tester, '/profile/settings/features');
    expect(find.byKey(const ValueKey('feature-body'), skipOffstage: false), findsNothing);
    await open(tester, '/profile/body');
    expect(find.byKey(AppKeys.bodyPage), findsNothing);
    expect(find.byKey(AppKeys.bodyCard), findsNothing);
  });

  testWidgets('#937-6 what showed locked before the keys started opens once they run', (tester) async {
    final vault = _SlowVault();
    await pump(tester, vault: vault);
    await logged(tester, weight, today(), 63.2);
    expect(held, hasLength(1));

    // the next launch: the keys are slow to come up, and Body reads first
    await tester.pumpWidget(const SizedBox());
    vault.slow = Completer();
    await pump(tester, vault: vault);
    await open(tester, '/profile/body');
    await settle(tester);
    expect(body(tester).latest(weight), isNull, reason: 'the keys are still on their way');

    vault.slow!.complete();
    await settle(tester, 20);
    expect(body(tester).locked, 0);
    expect(body(tester).latest(weight)?.value, 63.2);
  });

  testWidgets('#937-7 a goal passed is reached, the way it lies from where it started', (tester) async {
    await pump(tester);
    await logged(tester, weight, today().subtract(const Duration(days: 10)), 65);
    unawaited(body(tester).setGoal(weight, 60));
    await settle(tester);
    await logged(tester, weight, today(), 59.5);
    await open(tester, '/profile/body/bodyWeight');
    expect(find.text('Reached'), findsOneWidget);
  });

  testWidgets('#937-8 a failed save says so in the sheet', (tester) async {
    await pump(tester);
    when(db.storeSealedEntries(any, any)).thenThrow(StateError('disk full'));
    await logGroup(tester, 'weight');
    await tester.enterText(field(weight), '63');
    await save(tester);
    expect(
      find.descendant(of: find.byType(BottomSheet), matching: find.text("Couldn't save. Try again.")),
      findsOneWidget,
    );
  });

  testWidgets("#937-10 the goal dialog's fields outlive its closing", (tester) async {
    await pump(tester);
    await logged(tester, weight, today(), 63);
    await open(tester, '/profile/body/bodyWeight');
    await tester.tap(find.byKey(AppKeys.bodySetGoal));
    await settle(tester);
    await tester.enterText(field(weight).last, '60');
    await tester.pump();
    await tester.tap(find.byKey(AppKeys.bodyGoalSave));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(tester.takeException(), isNull);
    expect(body(tester).goalOf(weight)?.target, 60);
  });

  testWidgets('#937-11 an imperial form leaves an untouched waist as it was, not as inches make it', (tester) async {
    await pump(tester, prefs: {'weightUnit': 'imperial', 'distanceUnit': 'imperial'});
    await logged(tester, waist, today().subtract(const Duration(days: 1)), 81);
    await logGroup(tester, 'measurements');
    await tester.enterText(field(const KnownField(.hips)), '36');
    await save(tester);
    expect([for (final each in body(tester).valuesOf(waist)) each.value], [81]);
  });

  testWidgets('#937-12 a removal that fails is reported and said, not thrown', (tester) async {
    await pump(tester);
    await logged(tester, weight, today(), 63);
    final id = body(tester).latest(weight)!.id;
    await open(tester, '/profile/body/bodyWeight');
    when(db.storeSealedEntries(any, any)).thenThrow(StateError('disk full'));
    await tester.tap(find.descendant(of: find.byKey(AppKeys.bodyValue(id)), matching: find.byType(IconButton)));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text("Couldn't save. Try again."), findsOneWidget);
  });

  testWidgets("#937-13 a link to a number Heart doesn't know goes to Body", (tester) async {
    await pump(tester);
    await open(tester, '/profile/body/nonsense');
    expect(find.byKey(AppKeys.bodyPage), findsOneWidget);
  });

  testWidgets("#937-13 a coach's own field's page closes once its last value goes", (tester) async {
    const own = CustomField(id: 'grip', name: 'Grip', unit: 'kg');
    await pump(tester);
    await logged(tester, own, today(), 40);
    await open(tester, '/profile/body');
    await open(tester, '/profile/body/${own.key}');
    final id = body(tester).latest(own)!.id;
    await tester.tap(find.descendant(of: find.byKey(AppKeys.bodyValue(id)), matching: find.byType(IconButton)));
    await settle(tester, 20);
    expect(find.byKey(AppKeys.bodyPage), findsOneWidget);
  });

  testWidgets("#937-14 a goal's date can be cleared", (tester) async {
    await pump(tester);
    await logged(tester, weight, today(), 63);
    unawaited(body(tester).setGoal(weight, 60, by: today().add(const Duration(days: 30))));
    await settle(tester);
    await open(tester, '/profile/body/bodyWeight');
    await tester.tap(find.byKey(AppKeys.bodyEditGoal));
    await settle(tester);
    await tester.tap(find.byTooltip('Clear date'));
    await tester.pump();
    await tester.tap(find.byKey(AppKeys.bodyGoalSave));
    await settle(tester);
    expect(body(tester).goalOf(weight)?.by, isNull);
  });

  testWidgets("#937r2-1 a coach's own field's page closes once, not the page under it too", (tester) async {
    const own = CustomField(id: 'grip', name: 'Grip', unit: 'kg');
    await pump(tester);
    await logged(tester, own, today(), 40);
    await open(tester, '/profile/body');
    GoRouter.of(contextOf(tester)).push('/profile/body/${own.key}');
    await settle(tester);
    final id = body(tester).latest(own)!.id;
    await tester.tap(find.descendant(of: find.byKey(AppKeys.bodyValue(id)), matching: find.byType(IconButton)));
    // Body changes again while the page goes
    await tester.pump(const Duration(milliseconds: 50));
    await logged(tester, weight, today(), 63);
    await settle(tester, 20);
    expect(find.byKey(AppKeys.bodyPage), findsOneWidget);
  });

  testWidgets('#937r2-2 a past day starts from what held then, not from since', (tester) async {
    final day = today();
    if (day.day <= 3) return markTestSkipped('needs a day three back in the month the picker opens on');
    final past = day.subtract(const Duration(days: 3));
    await pump(tester);
    await logged(tester, weight, day.subtract(const Duration(days: 10)), 63);
    await logged(tester, weight, day, 64);
    await logGroup(tester, 'weight');
    await tester.tap(find.text('Today'));
    await settle(tester);
    await tester.tap(find.text('${past.day}'));
    await tester.pump();
    await tester.tap(find.text('OK'));
    await settle(tester);
    expect(tester.widget<TextField>(field(weight)).decoration?.hintText, '63');
  });

  testWidgets('#937r2-3 in pounds, the weight as it was reads as the same as last time', (tester) async {
    await pump(tester, prefs: {'weightUnit': 'imperial', 'distanceUnit': 'imperial'});
    await logged(tester, weight, today().subtract(const Duration(days: 1)), 63.2);
    await logGroup(tester, 'weight');
    // the hint, written in as it reads
    await tester.enterText(field(weight), tester.widget<TextField>(field(weight)).decoration!.hintText!);
    await tester.pump();
    expect(find.text('Same as last time'), findsOneWidget);
  });

  testWidgets("#937r2-4 a goal on a coach's own field outlives its last value", (tester) async {
    const own = CustomField(id: 'grip', name: 'Grip', unit: 'kg');
    await pump(tester);
    await logged(tester, own, today(), 40);
    unawaited(body(tester).setGoal(own, 45));
    await settle(tester);
    await open(tester, '/profile/body');
    GoRouter.of(contextOf(tester)).push('/profile/body/${own.key}');
    await settle(tester);
    final id = body(tester).latest(own)!.id;
    await tester.tap(find.descendant(of: find.byKey(AppKeys.bodyValue(id)), matching: find.byType(IconButton)));
    await settle(tester, 20);
    expect(find.byKey(AppKeys.bodyEditGoal), findsOneWidget, reason: 'the goal is still there to change or remove');
  });

  testWidgets('#937r2-5 in pounds, a goal saved unchanged stays as it was', (tester) async {
    await pump(tester, prefs: {'weightUnit': 'imperial', 'distanceUnit': 'imperial'});
    await logged(tester, weight, today(), 63);
    unawaited(body(tester).setGoal(weight, 60));
    await settle(tester);
    await open(tester, '/profile/body/bodyWeight');
    await tester.tap(find.byKey(AppKeys.bodyEditGoal));
    await settle(tester);
    await tester.tap(find.byKey(AppKeys.bodyGoalSave));
    await settle(tester);
    expect(body(tester).goalOf(weight)?.target, 60);
  });

  testWidgets('#937r2-7 signed out, there is no Body to open', (tester) async {
    SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-body': 'on'});
    await const TestAppHarness().pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: cdn,
      firebaseAuth: MockFirebaseAuth(),
      keyVault: MemoryKeyVault(),
      settle: false,
    );
    await tester.pumpTimes();
    await open(tester, '/profile/body');
    expect(find.byKey(AppKeys.bodyPage), findsNothing);
  });

  testWidgets('#937r3-1 typed with its thousands, 2,150 kcal is 2150', (tester) async {
    await pump(tester);
    await logGroup(tester, 'food');
    await tester.enterText(field(calories), '2,150');
    await save(tester);
    expect(body(tester).latest(calories)?.value, 2150);
  });

  testWidgets("#937r3-3 a day's value emptied and saved is removed", (tester) async {
    await pump(tester);
    await logged(tester, weight, today(), 63);
    await logGroup(tester, 'weight');
    await tester.enterText(field(weight), '');
    await save(tester);
    expect(body(tester).valuesOf(weight), isEmpty);
  });

  testWidgets("#937r3-4 a coach's own field's page opened before Body has read stays for it", (tester) async {
    const own = CustomField(id: 'grip', name: 'Grip', unit: 'kg');
    final vault = _SlowVault();
    await pump(tester, vault: vault);
    await logged(tester, own, today(), 40);
    await tester.pumpWidget(const SizedBox());

    vault.slow = Completer();
    await pump(tester, vault: vault);
    await open(tester, '/profile/body');
    GoRouter.of(contextOf(tester)).push('/profile/body/${own.key}');
    await settle(tester);
    vault.slow!.complete();
    await settle(tester, 20);
    expect(find.byKey(AppKeys.bodyValue(body(tester).latest(own)!.id)), findsOneWidget);
  });

  testWidgets('#937r3-5 a link to Body at launch waits for the session to say', (tester) async {
    final router = HeartRouter();
    router.config.go('/profile/body');
    SharedPreferences.setMockInitialValues({...pastOnboarding(), 'weightUnit': 'metric', 'feature-body': 'on'});
    await const TestAppHarness().pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: cdn,
      router: router,
      firebaseAuth: MockFirebaseAuth(
        mockUser: MockUser(uid: 'muffin', email: 'muffin@test'),
        signedIn: true,
      ),
      keyVault: MemoryKeyVault(),
      settle: false,
    );
    await tester.pumpTimes();
    expect(find.byKey(AppKeys.bodyPage), findsOneWidget);
  });

  testWidgets("#937r3-6 an older health weighing starts the field, but a bare Save doesn't log it", (tester) async {
    when(
      db.getDailyHealth(
        userId: anyNamed('userId'),
        metric: anyNamed('metric'),
        from: anyNamed('from'),
        to: anyNamed('to'),
      ),
    ).thenAnswer(
      (invocation) async => switch (invocation.namedArguments[#metric]) {
        HealthMetric.bodyMass => [(day: today().subtract(const Duration(days: 9)), value: 64.0)],
        _ => const <HealthDailyValue>[],
      },
    );
    await pump(tester, health: FakeHealthDevice());
    var done = false;
    unawaited(Health.of(contextOf(tester)).init().whenComplete(() => done = true));
    for (var i = 0; i < 20 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await logGroup(tester, 'weight');
    // #937r8-7: an older reading is a hint, never prefilled, and nothing
    // typed is nothing to save
    expect(textOf(tester, weight), '', reason: "an older weighing isn't this day's");
    expect(tester.widget<TextField>(field(weight)).decoration?.hintText, '64');
    expect(tester.widget<PrimaryButton>(find.byKey(AppKeys.bodySave)).onPressed, isNull);
  });

  testWidgets(
    '#937r3-dst a value two days back across a clock change reads as its date, not yesterday',
    tags: 'zone',
    (tester) => withClock(Clock.fixed(DateTime(2027, 3, 15, 12)), () async {
      await pump(tester);
      await logged(tester, weight, DateTime(2027, 3, 13), 63);
      await logged(tester, weight, DateTime(2027, 3, 15), 62);
      await open(tester, '/profile/body/bodyWeight');
      expect(find.text('Yesterday'), findsNothing);
      expect(find.text('Mar 13'), findsOneWidget);
    }),
  );

  testWidgets('#937r4-1 the log sheet and the goal dialog are hidden from a screenshot of the app', (tester) async {
    await pump(tester);
    await logged(tester, weight, today(), 63);
    await logGroup(tester, 'weight');
    expect(find.ancestor(of: find.byKey(AppKeys.bodyLog), matching: find.byType(RedactedInCapture)), findsOneWidget);
    Navigator.of(tester.element(find.byKey(AppKeys.bodyLog))).pop();
    await settle(tester);
    await open(tester, '/profile/body/bodyWeight');
    await tester.tap(find.byKey(AppKeys.bodySetGoal));
    await settle(tester);
    expect(
      find.ancestor(of: find.byKey(AppKeys.bodyGoalSave), matching: find.byType(RedactedInCapture)),
      findsOneWidget,
    );
  });

  testWidgets('#937r4-2 after the first number saved, Body offers the recovery key once', (tester) async {
    when(api.getKeyBackup()).thenAnswer((_) async => null);
    await pump(tester);
    await logGroup(tester, 'weight');
    await tester.enterText(field(weight), '63');
    await save(tester);
    expect(find.byKey(AppKeys.recoveryOffer), findsOneWidget);
  });

  testWidgets('#937r5-1 a save that lands after its sheet was closed closes nothing else', (tester) async {
    await pump(tester);
    await logGroup(tester, 'weight');
    await tester.enterText(field(weight), '63');
    final keeping = Completer<void>();
    when(db.storeSealedEntries(any, any)).thenAnswer((_) => keeping.future);
    await tester.ensureVisible(find.byKey(AppKeys.bodySave));
    await tester.pumpTimes(3);
    await tester.tap(find.byKey(AppKeys.bodySave));
    await tester.pump();
    Navigator.of(tester.element(find.byKey(AppKeys.bodyLog))).pop();
    await settle(tester);
    keeping.complete();
    await settle(tester, 20);
    expect(find.byKey(AppKeys.bodyPage), findsOneWidget);
  });

  testWidgets('#937r6-10 #937r8-7 the same weight as yesterday, typed today, is today\'s', (tester) async {
    await pump(tester);
    await logged(tester, weight, today().subtract(const Duration(days: 1)), 63);
    await logGroup(tester, 'weight');
    // yesterday's is a hint: the field is this day's to write
    expect(textOf(tester, weight), '');
    expect(tester.widget<TextField>(field(weight)).decoration?.hintText, '63');
    await tester.enterText(field(weight), '63');
    await save(tester);
    expect(body(tester).on(weight, today())?.value, 63);
  });

  testWidgets('#937r6-11 a goal reached stays reached when only its date changes', (tester) async {
    await pump(tester);
    await logged(tester, weight, today().subtract(const Duration(days: 10)), 65);
    unawaited(body(tester).setGoal(weight, 60));
    await settle(tester);
    await logged(tester, weight, today().subtract(const Duration(days: 2)), 59.5);
    // the goal edited today, its date alone
    unawaited(body(tester).setGoal(weight, 60, by: today().add(const Duration(days: 30))));
    await settle(tester);
    await open(tester, '/profile/body/bodyWeight');
    expect(find.text('Reached'), findsOneWidget);
  });

  testWidgets("#937r6-12 a coach's own field's page stays while its entries are still locked", (tester) async {
    const own = CustomField(id: 'grip', name: 'Grip', unit: 'kg');
    await pump(tester);
    await logged(tester, own, today(), 40);
    await tester.pumpWidget(const SizedBox());

    // another device of the account's, its key not here yet: the entry is
    // there, locked
    await pump(tester, vault: MemoryKeyVault());
    await open(tester, '/profile/body');
    GoRouter.of(contextOf(tester)).push('/profile/body/${own.key}');
    await settle(tester, 20);
    expect(body(tester).locked, greaterThan(0));
    expect(find.byType(BodyFieldPage), findsOneWidget, reason: 'still locked: not known to be gone');
  });

  testWidgets("#937r6-13 a day's food says nothing of how another day's moved", (tester) async {
    await pump(tester);
    await logged(tester, calories, today().subtract(const Duration(days: 1)), 2000);
    await logGroup(tester, 'food');
    await tester.enterText(field(calories), '1800');
    await tester.pump();
    expect(find.textContaining('→'), findsNothing);
  });

  testWidgets('#937r6-15 coming back to the app reads Body only where Body runs', (tester) async {
    await pump(tester, keys: false);
    clearInteractions(db);
    for (final AppLifecycleState state in [.inactive, .hidden, .paused, .hidden, .inactive, .resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settle(tester);
    verifyNever(db.getSealedEntries(any));
  });

  testWidgets("#937r7-8 after a read that failed, a coach's own field's page still closes with its last value", (
    tester,
  ) async {
    const own = CustomField(id: 'grip', name: 'Grip', unit: 'kg');
    await pump(tester);
    await logged(tester, own, today(), 40);
    when(api.getSealedEntries(since: anyNamed('since'), limit: anyNamed('limit'))).thenThrow(Exception('offline'));
    unawaited(body(tester).load().catchError((Object _) {}));
    await settle(tester);
    await open(tester, '/profile/body');
    GoRouter.of(contextOf(tester)).push('/profile/body/${own.key}');
    await settle(tester);
    final id = body(tester).latest(own)!.id;
    await tester.tap(find.descendant(of: find.byKey(AppKeys.bodyValue(id)), matching: find.byType(IconButton)));
    await settle(tester, 20);
    expect(find.byType(BodyFieldPage), findsNothing);
  });

  testWidgets("#937r7-9 a day's food on the Body page reads as its own day, not as a move from another's", (
    tester,
  ) async {
    await pump(tester);
    await logged(tester, calories, today().subtract(const Duration(days: 1)), 2000);
    await logged(tester, calories, today(), 1800);
    await open(tester, '/profile/body');
    expect(
      find.descendant(of: find.byKey(AppKeys.bodyFieldRow(calories.key)), matching: find.textContaining('→')),
      findsNothing,
    );
  });

  testWidgets('#937r7-10 a weight typed as 0,500 is half a kilogram, not five hundred', (tester) async {
    await pump(tester);
    await logGroup(tester, 'weight');
    await tester.enterText(field(weight), '0,500');
    await save(tester);
    expect(body(tester).latest(weight)?.value, .5);
  });

  testWidgets("#937r8-8 a coach's own field's page closes with its last value, whatever else stays locked", (
    tester,
  ) async {
    const own = CustomField(id: 'grip', name: 'Grip', unit: 'kg');
    await pump(tester);
    await logged(tester, own, today(), 40);
    // an entry another device sealed, its key not here
    server['x'] = SealedEntry(
      id: 'x',
      content: 'n1.00000000-0000-0000-0000-000000000000.AAAA',
      updatedAt: DateTime.utc(2026, 12, 1),
    );
    unawaited(body(tester).load());
    await settle(tester);
    expect(body(tester).locked, greaterThan(0));
    await open(tester, '/profile/body');
    GoRouter.of(contextOf(tester)).push('/profile/body/${own.key}');
    await settle(tester);
    final id = body(tester).latest(own)!.id;
    await tester.tap(find.descendant(of: find.byKey(AppKeys.bodyValue(id)), matching: find.byType(IconButton)));
    await settle(tester, 20);
    expect(find.byType(BodyFieldPage), findsNothing);
  });

  testWidgets("#937r8-9 today's calories spent, as Health has them so far, aren't frozen by a bare Save", (
    tester,
  ) async {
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
    await pump(tester, health: FakeHealthDevice());
    var done = false;
    unawaited(Health.of(contextOf(tester)).init().whenComplete(() => done = true));
    for (var i = 0; i < 20 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await logGroup(tester, 'spent');
    expect(textOf(tester, const KnownField(.activeEnergy)), '300');
    expect(tester.widget<PrimaryButton>(find.byKey(AppKeys.bodySave)).onPressed, isNull);
  });

  testWidgets("#937r9-1 today's health weighing, kept as it is, is saved", (tester) async {
    when(
      db.getDailyHealth(
        userId: anyNamed('userId'),
        metric: anyNamed('metric'),
        from: anyNamed('from'),
        to: anyNamed('to'),
      ),
    ).thenAnswer(
      (invocation) async => switch (invocation.namedArguments[#metric]) {
        HealthMetric.bodyMass => [(day: today(), value: 64.0)],
        _ => const <HealthDailyValue>[],
      },
    );
    await pump(tester, health: FakeHealthDevice());
    var done = false;
    unawaited(Health.of(contextOf(tester)).init().whenComplete(() => done = true));
    for (var i = 0; i < 20 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await logGroup(tester, 'weight');
    expect(textOf(tester, weight), '64');
    expect(tester.widget<PrimaryButton>(find.byKey(AppKeys.bodySave)).onPressed, isNotNull);
    await save(tester);
    expect(body(tester).on(weight, today())?.value, 64);
  });

  testWidgets('#937r9-2 a value that opened under the sheet is never removed by its Save', (tester) async {
    await pump(tester);
    await logGroup(tester, 'measurements');
    expect(textOf(tester, waist), '', reason: 'nothing there as the sheet opens');
    // the waist opens while the sheet is up: read, unlocked, or another
    // device's, it was never shown here
    await logged(tester, waist, today(), 80);
    await tester.enterText(field(const KnownField(.hips)), '90');
    await save(tester);
    expect(body(tester).on(waist, today())?.value, 80, reason: 'never emptied here');
    expect(body(tester).on(const KnownField(.hips), today())?.value, 90);
  });

  testWidgets("#937r9-3 a link to Body at launch doesn't wait on what the server says a coach may do", (tester) async {
    final router = HeartRouter();
    router.config.go('/profile/body');
    SharedPreferences.setMockInitialValues({
      ...pastOnboarding(),
      'weightUnit': 'metric',
      'feature-body': 'on',
      // a coach whose entitlements, offline, never come
      'feature-coachPeople': 'on',
    });
    await const TestAppHarness().pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: cdn,
      router: router,
      firebaseAuth: MockFirebaseAuth(
        mockUser: MockUser(uid: 'muffin', email: 'muffin@test'),
        signedIn: true,
      ),
      keyVault: MemoryKeyVault(),
      settle: false,
    );
    // a second, not the five a wait for the server would take
    await tester.pumpTimes(10);
    expect(find.byKey(AppKeys.bodyPage), findsOneWidget);
    await tester.pumpTimes(60);
  });

  testWidgets('#937r10-9 picking the same day again keeps what was typed', (tester) async {
    await pump(tester);
    await logGroup(tester, 'weight');
    await tester.enterText(field(weight), '63');
    await tester.pump();
    // the day picked again, as it was
    await tester.tap(find.descendant(of: find.byKey(AppKeys.bodyLog), matching: find.byIcon(Icons.event_rounded)));
    await settle(tester);
    await tester.tap(find.text('OK'));
    await settle(tester);
    expect(textOf(tester, weight), '63');
  });

  testWidgets("#937r10-10 a past day's calories spent, whole as Health has them, save untouched", (tester) async {
    final yesterday = today().subtract(const Duration(days: 1));
    when(
      db.getDailyHealth(
        userId: anyNamed('userId'),
        metric: anyNamed('metric'),
        from: anyNamed('from'),
        to: anyNamed('to'),
      ),
    ).thenAnswer(
      (invocation) async => switch (invocation.namedArguments[#metric]) {
        HealthMetric.activeEnergy => [(day: yesterday, value: 500.0)],
        _ => const <HealthDailyValue>[],
      },
    );
    await pump(tester, health: FakeHealthDevice());
    var done = false;
    unawaited(Health.of(contextOf(tester)).init().whenComplete(() => done = true));
    for (var i = 0; i < 20 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await logGroup(tester, 'spent');
    // yesterday, picked as a person would
    await tester.tap(find.descendant(of: find.byKey(AppKeys.bodyLog), matching: find.byIcon(Icons.event_rounded)));
    await settle(tester);
    if (yesterday.month != today().month) {
      await tester.tap(find.byTooltip('Previous month'));
      await settle(tester);
    }
    await tester.tap(find.text('${yesterday.day}'));
    await tester.tap(find.text('OK'));
    await settle(tester);
    const spent = KnownField(.activeEnergy);
    expect(textOf(tester, spent), '500');
    expect(tester.widget<PrimaryButton>(find.byKey(AppKeys.bodySave)).onPressed, isNotNull);
    await save(tester);
    expect(body(tester).on(spent, yesterday)?.value, 500);
  });

  testWidgets("#937r10-11 a day's total is measured against its goal as the day's, not from where it started", (
    tester,
  ) async {
    await pump(tester);
    // set the day after a big one, and today's total so far is small
    await logged(tester, calories, today().subtract(const Duration(days: 3)), 2500);
    var done = false;
    unawaited(body(tester).setGoal(calories, 2000).whenComplete(() => done = true));
    for (var i = 0; i < 50 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await logged(tester, calories, today(), 800);
    await open(tester, '/profile/body/calories');
    await settle(tester);
    expect(find.text('Reached'), findsNothing);
    // #937w4-6: a ceiling, so what is left of it
    expect(find.textContaining('left'), findsOneWidget);
  });

  testWidgets('#937r10-11 how near a goal counts as reached is in the unit shown', (tester) async {
    // pounds shown: 0.04 kg is 0.09 lb, still to go
    await pump(tester, prefs: {'weightUnit': 'imperial'});
    await logged(tester, weight, today().subtract(const Duration(days: 3)), 70);
    await logged(tester, weight, today(), 60.04);
    var done = false;
    unawaited(body(tester).setGoal(weight, 60).whenComplete(() => done = true));
    for (var i = 0; i < 50 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await open(tester, '/profile/body/bodyWeight');
    await settle(tester);
    expect(find.text('Reached'), findsNothing);
  });

  testWidgets('#937r10-8 the log sheet outlives the page it was opened from', (tester) async {
    await pump(tester);
    await logGroup(tester, 'weight');
    expect(find.byKey(AppKeys.bodyLog), findsOneWidget);
    // the page under it goes; the sheet, on the root navigator, stays
    GoRouter.of(contextOf(tester)).go('/profile');
    await settle(tester);
    expect(find.byKey(AppKeys.bodyPage, skipOffstage: false), findsNothing);
    expect(find.byKey(AppKeys.bodyLog), findsOneWidget);
    // and is dragged down a little, as a person would
    await tester.drag(find.byKey(AppKeys.bodyLog), const Offset(0, 80));
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  Future<void> goal(WidgetTester tester, BodyField field, double target) async {
    var done = false;
    unawaited(body(tester).setGoal(field, target).whenComplete(() => done = true));
    for (var i = 0; i < 50 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('#937r11-1 a goal is reached once what is left rounds to nothing as it reads', (tester) async {
    await pump(tester);
    await goal(tester, calories, 2000);
    await logged(tester, calories, today(), 1999.6);
    await open(tester, '/profile/body/calories');
    await settle(tester);
    expect(find.text('Reached'), findsOneWidget);
    expect(find.textContaining('0 kcal to go'), findsNothing);
  });

  testWidgets("#937w4-6 a day's calories eaten are a ceiling: what is left while under, what is over once past", (
    tester,
  ) async {
    await pump(tester);
    await goal(tester, calories, 2000);
    await logged(tester, calories, today(), 2300);
    await open(tester, '/profile/body/calories');
    await settle(tester);
    expect(find.text('Reached'), findsNothing);
    expect(find.text('300 kcal over'), findsOneWidget);
  });

  testWidgets('#937w4-6 protein is a floor: what is still to go', (tester) async {
    await pump(tester);
    const protein = KnownField(.protein);
    await goal(tester, protein, 120);
    await logged(tester, protein, today(), 80);
    await open(tester, '/profile/body/protein');
    await settle(tester);
    expect(find.textContaining('to go'), findsOneWidget);
  });

  testWidgets('#937r11-2 a weight typed with a comma is a decimal, never thousands', (tester) async {
    await pump(tester);
    await logGroup(tester, 'weight');
    await tester.enterText(field(weight), '62,500');
    await save(tester);
    expect(body(tester).latest(weight)?.value, 62.5);
  });

  testWidgets("#937r11-3 a day's total goal reads today's alone: none today is the whole of it left", (tester) async {
    await pump(tester);
    await goal(tester, calories, 2000);
    await logged(tester, calories, today().subtract(const Duration(days: 2)), 2100);
    await open(tester, '/profile/body/calories');
    await settle(tester);
    expect(find.text('Reached'), findsNothing);
    // #937w4-6: a ceiling, the whole of it left
    expect(find.text('2,000 kcal left'), findsOneWidget);
  });

  testWidgets('#937w1-4 Save follows the day picked, the text the same', (tester) async {
    final yesterday = today().subtract(const Duration(days: 1));
    when(
      db.getDailyHealth(
        userId: anyNamed('userId'),
        metric: anyNamed('metric'),
        from: anyNamed('from'),
        to: anyNamed('to'),
      ),
    ).thenAnswer(
      (invocation) async => switch (invocation.namedArguments[#metric]) {
        HealthMetric.bodyMass => [(day: yesterday, value: 64.0)],
        _ => const <HealthDailyValue>[],
      },
    );
    await pump(tester, health: FakeHealthDevice());
    var done = false;
    unawaited(Health.of(contextOf(tester)).init().whenComplete(() => done = true));
    for (var i = 0; i < 20 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // today's own 64: nothing to save untouched
    await logged(tester, weight, today(), 64);
    await logGroup(tester, 'weight');
    expect(textOf(tester, weight), '64');
    expect(tester.widget<PrimaryButton>(find.byKey(AppKeys.bodySave)).onPressed, isNull);
    // yesterday's 64, from Health: saved untouched
    await tester.tap(find.descendant(of: find.byKey(AppKeys.bodyLog), matching: find.byIcon(Icons.event_rounded)));
    await settle(tester);
    if (yesterday.month != today().month) {
      await tester.tap(find.byTooltip('Previous month'));
      await settle(tester);
    }
    await tester.tap(find.text('${yesterday.day}'));
    await tester.tap(find.text('OK'));
    await settle(tester);
    expect(textOf(tester, weight), '64');
    expect(tester.widget<PrimaryButton>(find.byKey(AppKeys.bodySave)).onPressed, isNotNull);
  });
}

/// Keys kept in memory, slow to read when a test says so: a launch whose keys
/// come up after Body has read what is held.
class _SlowVault extends MemoryKeyVault {
  Completer<void>? slow;

  @override
  Future<String?> read(String key) async {
    await slow?.future;
    return super.read(key);
  }
}

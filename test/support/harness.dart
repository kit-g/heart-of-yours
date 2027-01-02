import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:firebase_auth/firebase_auth.dart' as fb;
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart/core/env/analytics.dart';
import 'package:heart/core/env/calendar.dart';
import 'package:heart/core/env/config.dart';
import 'package:heart/core/env/push.dart';
import 'package:heart/presentation/navigation/app.dart';
import 'package:heart/presentation/navigation/router/router.dart';
import 'package:heart_api/heart_api.dart';
import 'package:heart_db/heart_db.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_health/heart_health.dart' show HealthService;
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../mocks.mocks.dart';

/// Loads every face the app bundles, for a `setUpAll`: the test font draws
/// each glyph an em square, so anything that measures or fits text (app
/// bars at phone width, a sheet sizing its code) needs the real metrics.
Future<void> loadAppFonts() async {
  final manifest = jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
  for (final entry in manifest.cast<Map>()) {
    final loader = FontLoader(entry['family'] as String);
    for (final font in (entry['fonts'] as List).cast<Map>()) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
  }
}

/// The least a pumped app needs to start up without tripping over an
/// unstubbed call: what the profile page's first layout and the chained
/// startup read. Every launch lands on the profile now — with no user the
/// session is anonymous rather than gated — so even a test that only looks at
/// the MaterialApp gets that far.
void stubStartup(MockLocalDatabase db, MockApi api) {
  SharedPreferences.setMockInitialValues(pastOnboarding());

  // the client carries the session's token, which is what opens the remote
  // leg (RemoteAccess.hasToken). Startup installs it past `_initApp`'s first
  // await, which a widget test never gets beyond, so the mock says so itself.
  when(api.isAuthenticated).thenReturn(true);
  // …so a signed-in launch registers the account, and the server keeps it as sent
  when(api.registerAccount(any)).thenAnswer((invocation) async => invocation.positionalArguments.single);

  stubStartupMirror(db);
  when(api.getAccountSummary()).thenAnswer((_) async => const AccountSummary(collections: {}));

  when(api.getExercises()).thenAnswer((_) async => <Exercise>[]);
  // the account's own list adds nothing, and, not whole, takes away none
  // of the own exercises a fixture's mirror holds (#948)
  when(api.getOwnExerciseList()).thenAnswer((_) async => (exercises: <Exercise>[], listed: null));
  // a workout the mirror owes goes unanswered, as if offline, unless a test
  // says otherwise: an unstubbed answer is a Fake, read as this build's own
  // failure (#917), and every owed workout of a fixture would be tried
  when(api.replayWorkout(any)).thenThrow(http.ClientException('offline'));
  when(api.saveWorkout(any)).thenThrow(http.ClientException('offline'));
  when(api.editWorkout(any)).thenThrow(http.ClientException('offline'));
  when(api.getWorkoutGallery(cursor: anyNamed('cursor'))).thenAnswer((_) async => ProgressGalleryResponse.fromJson({}));
  // nobody reacted to anything (#580): asked only with a coaching switch on
  when(
    api.getReactions(any, any, limit: anyNamed('limit')),
  ).thenAnswer((_) async => const Reactions(reactions: [], counts: {}));
}

/// The device's half of [stubStartup]: an empty mirror that reads without
/// tripping, for a test that brings a client of its own.
void stubStartupMirror(MockLocalDatabase db) {
  when(
    db.getWorkoutSummary(weeksBack: anyNamed('weeksBack'), userId: anyNamed('userId')),
  ).thenAnswer((_) async => WorkoutAggregation.empty());
  when(db.getWeeklyWorkoutCount(any)).thenAnswer((_) async => 0);
  when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[]));
  when(db.getChartRows(any)).thenAnswer((_) async => <Map<String, Object?>>[]);
  when(db.getActiveWorkout(any)).thenAnswer((_) async => null);
  when(
    db.getWorkoutGallery(userId: anyNamed('userId')),
  ).thenAnswer((_) async => ProgressGalleryResponse(images: <WorkoutImage>[]));
  // an active workout comes back running, and its pauses are stored (#134)
  stubPauses(db);

  // the history backfill: a device that has already paged everything down, so
  // no test that merely launches the app has to say anything about it
  when(db.isHistoryBackfilled(any)).thenAnswer((_) async => true);
  when(db.mirrorSummary(any)).thenAnswer((_) async => const AccountSummary(collections: {}));
}

/// An analytics transport that keeps what it was told, for a test to assert
/// on: every event in order, and every user property each time it was set.
class RecordedAnalytics implements AnalyticsService {
  final events = <(String, Map<String, Object>)>[];
  final properties = <(String, String?)>[];

  /// The parameters of every event called [name], in order.
  List<Map<String, Object>> of(String name) => [
    for (final (each, parameters) in events)
      if (each == name) parameters,
  ];

  /// Each value the user property [name] was set to, in order.
  List<String?> property(String name) => [
    for (final (each, value) in properties)
      if (each == name) value,
  ];

  @override
  Future<void> logEvent(String name, Map<String, Object> parameters) async => events.add((name, parameters));

  @override
  Future<void> setUserProperty(String name, String? value) async => properties.add((name, value));
}

/// Where the active workout's pauses are stored (#134): nothing open on disk,
/// and every write taken.
void stubPauses(MockLocalDatabase db) {
  when(db.getPausedAt(any)).thenAnswer((_) async => null);
  when(db.setWorkoutPauses(any, any, any)).thenAnswer((_) async {});
}

/// The preferences of a device past its first launch. An anonymous session
/// on a fresh device opens on the onboarding carousel rather than the app, so
/// every test that is not about the carousel seeds this first.
Map<String, Object> pastOnboarding() => {Preferences.onboardingSeenKey: true};

/// A lightweight, reusable harness to keep widget tests DRY.
///
/// It lets tests pump HeartApp with injectable dependencies
/// (Api, ConfigApi, LocalDatabase) and with side-effectful
/// features disabled by default (notifications, BetterFeedback).
class TestAppHarness {
  const new();

  /// Pumps a HeartApp instance with the provided dependencies.
  ///
  /// Defaults are safe for tests: allowsFeedbackFeature=false and
  /// hasLocalNotifications=false to avoid platform channels.
  Future<void> pumpHeartApp(
    WidgetTester tester, {
    required LocalDatabase db,
    required Api api,
    required Cdn cdn,
    AppConfig? appConfig,
    bool hasLocalNotifications = false,
    HeartRouter? router,
    fb.FirebaseAuth? firebaseAuth,
    // Drops everything by default. A test asserting on an event passes an
    // `Analytics` over a mock transport instead.
    Analytics? analytics,
    // The app has animations that never stop, so pumpAndSettle can hang on it.
    // Tests that only need a rendered frame can pump a fixed number instead.
    bool settle = true,
    int pumps = 8,
    // the running build's version, as package info reports it
    String version = '0.0.0',
    // the device's calendars (#391): none unless a test brings its own
    DeviceCalendar? calendar,
    // the push client's transport (#567): none unless a test brings its own
    PushClient? pushClient,
    // where encryption keys live (#555): none, so keys never run, unless a
    // test brings its own
    KeyVault? keyVault,
    // Apple Health or Health Connect: none that answers, unless a test brings
    // its own
    HealthService? healthDevice,
    // check-ins (#910): the app's own unless a test brings a stand-in
    CheckIns Function(BuildContext context)? checkIns,
    // whether the test lets start-up itself run, in real time: it then
    // registers the account and lets the rest of the session's reads go, and
    // nothing here stands in for either
    bool startUp = false,
  }) async {
    final cfg = appConfig ?? AppConfig.test(allowsFeedbackFeature: false);

    // AppInfo.init runs during app startup; without this the platform channel
    // is missing under `flutter test` and every pump logs a stack trace
    PackageInfo.setMockInitialValues(
      appName: 'heart',
      packageName: 'me.heart.test',
      version: version,
      buildNumber: '1',
      buildSignature: '',
    );

    await tester.pumpWidget(
      HeartApp(
        db: db,
        api: api,
        cdn: cdn,
        analytics: analytics ?? Analytics(service: const SilentAnalyticsService()),
        hasLocalNotifications: hasLocalNotifications,
        appConfig: cfg,
        firebaseAuth: firebaseAuth ?? MockFirebaseAuth(),
        router: router ?? HeartRouter(),
        calendar: calendar,
        pushClient: pushClient,
        keyVault: keyVault,
        healthDevice: healthDevice,
        checkIns: checkIns,
      ),
    );

    // Startup runs in the root zone, which a widget test's pumps never get
    // to, so the registration that follows it never comes: the account is
    // registered here instead, as coming back to the app would (#676)
    // Once Firebase's first word has arrived, which may take a few frames;
    // a test that signs in later registers through the sign-in itself.
    //
    // Nor does start-up get to say the opening page has its data, which the
    // rest of the session's reads wait for (coaching's, the device's keys):
    // said here too.
    for (var i = 0; i < 5 && !startUp; i++) {
      await tester.pump();
      if (find.byType(Navigator).evaluate().firstOrNull case final Element element) {
        final auth = Auth.of(element);
        if (auth.user == null) continue;
        OpeningReads.maybeOf(element)?.settle();
        unawaited(auth.registerAgain());
        break;
      }
    }

    switch (settle) {
      case true:
        await pumpAndSettleSafe(tester);
      case false:
        for (var i = 0; i < pumps; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
    }
  }
}

/// Await pumpAndSettle with a timeout guard to reduce flakiness.
Future<void> pumpAndSettleSafe(WidgetTester tester, {Duration timeout = const Duration(seconds: 5)}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    try {
      await tester.pumpAndSettle(const Duration(milliseconds: 50));
      return;
    } catch (_) {
      // If pumpAndSettle throws because of pending animations, keep trying
    }
  }
  // Final attempt; let errors surface if they persist
  await tester.pumpAndSettle();
}

extension ExtWidgetTester on WidgetTester {
  Future<void> tapByKey(Key key, [Duration duration = const Duration(milliseconds: 100)]) async {
    await tap(find.byKey(key));
    await pump(duration);
  }

  /// Bounded alternative to pumpAndSettle for screens with never-ending
  /// animations (the dashboard): advances a fixed number of frames so pending
  /// futures and route transitions complete without waiting to settle.
  /// (Named to avoid WidgetTester's own pumpFrames.)
  Future<void> pumpTimes([int times = 8, Duration step = const Duration(milliseconds: 100)]) async {
    for (var i = 0; i < times; i++) {
      await pump(step);
    }
  }

  Future<void> enterTextAndWait(Finder finder, String text) async {
    await enterText(finder, text);
    await pump();
  }
}

/// Encryption keys' vault (#555), in memory: what a test brings for keys to run.
class MemoryKeyVault implements KeyVault {
  final entries = <String, String>{};

  @override
  Future<String?> read(String key) async => entries[key];

  @override
  Future<void> write(String key, String value) async => entries[key] = value;

  @override
  Future<void> delete(String key) async => entries.remove(key);

  @override
  Future<Iterable<String>> names() async => [...entries.keys];
}

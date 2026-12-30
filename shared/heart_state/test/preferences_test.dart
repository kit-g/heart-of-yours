import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

import 'test_utils.dart';

void main() {
  late Preferences sut;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    sut = Preferences();
  });

  group('Provider helpers', () {
    testWidgets('of(context) returns the provided instance', (tester) async {
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: sut,
          child: Builder(
            builder: (context) {
              final got = Preferences.of(context);
              expect(identical(got, sut), isTrue);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
    });

    testWidgets('watch(context) rebuilds on notifyListeners from setWeightUnit', (tester) async {
      await sut.init(locale: const Locale('en', 'US'));
      int builds = 0;
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: sut,
          child: Builder(
            builder: (context) {
              // access a watched value to set up dependency
              final _ = Preferences.watch(context).weightUnit;
              builds++;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(builds, 1);

      sut.setWeightUnit(MeasurementUnit.metric);
      await tester.pump();
      expect(builds, 2);
    });
  });

  group('firstWeekday', () {
    test("is the locale's first day until the user picks one", () async {
      await sut.init(locale: const Locale('en', 'US'));
      expect(sut.firstWeekday, DateTime.sunday);

      final british = Preferences();
      await british.init(locale: const Locale('en', 'GB'));
      expect(british.firstWeekday, DateTime.monday);

      final russian = Preferences();
      await russian.init(locale: const Locale('ru'));
      expect(russian.firstWeekday, DateTime.monday);
    });

    test('is Monday before init and without a locale', () async {
      expect(sut.firstWeekday, DateTime.monday);
      await sut.init();
      expect(sut.firstWeekday, DateTime.monday);
    });

    test('an unknown locale falls back to its language, then to Monday', () {
      expect(Preferences.localeFirstWeekday(const Locale('en', 'ZZ')), DateTime.sunday);
      expect(Preferences.localeFirstWeekday(const Locale('xx')), DateTime.monday);
    });

    test('the choice persists over the locale and notifies', () async {
      await sut.init(locale: const Locale('en', 'US'));
      final probe = ListenerProbe()..attach(sut);

      await sut.setFirstWeekday(DateTime.saturday);
      expect(sut.firstWeekday, DateTime.saturday);
      expect(probe.notifications, 1);

      final reopened = Preferences();
      await reopened.init(locale: const Locale('en', 'US'));
      expect(reopened.firstWeekday, DateTime.saturday);
    });
  });

  group('init()', () {
    test('sets isInitialized true, selects units by locale, and notifies once', () async {
      final probe = ListenerProbe()..attach(sut);
      await sut.init(locale: const Locale('en', 'US')); // imperial country
      expect(sut.isInitialized, isTrue);
      expect(sut.weightUnit, MeasurementUnit.imperial);
      expect(sut.distanceUnit, MeasurementUnit.imperial);
      expect(probe.notifications, 1);
    });

    test('defaults to metric outside imperial countries', () async {
      await sut.init(locale: const Locale('de', 'DE'));
      expect(sut.weightUnit, MeasurementUnit.metric);
      expect(sut.distanceUnit, MeasurementUnit.metric);
    });

    test('uses stored units if present, overriding locale defaults', () async {
      SharedPreferences.setMockInitialValues({
        'weightUnit': 'metric',
        'distanceUnit': 'imperial',
      });
      sut = Preferences();
      await sut.init(locale: const Locale('en', 'US'));
      expect(sut.weightUnit, MeasurementUnit.metric);
      expect(sut.distanceUnit, MeasurementUnit.imperial);
    });
  });

  group('defaultUnit(countryCode)', () {
    test('imperial for US/LR/MM and metric otherwise', () {
      expect(sut.defaultUnit('US'), MeasurementUnit.imperial);
      expect(sut.defaultUnit('LR'), MeasurementUnit.imperial);
      expect(sut.defaultUnit('MM'), MeasurementUnit.imperial);
      expect(sut.defaultUnit('DE'), MeasurementUnit.metric);
      expect(sut.defaultUnit(null), MeasurementUnit.metric);
    });
  });

  group('base color per user', () {
    test('set/get and removal; null userId returns null', () async {
      await sut.init();

      // null userId
      final rNull = sut.setBaseColor(null, '#ff0000');
      expect(rNull, isNull);
      expect(sut.getBaseColor(null), isNull);

      // set and get for a user
      final ok = await sut.setBaseColor('u1', '#112233');
      expect(ok, isTrue);
      expect(sut.getBaseColor('u1'), '#112233');

      // remove when hex is null
      final removed = await sut.setBaseColor('u1', null);
      expect(removed, isTrue);
      expect(sut.getBaseColor('u1'), isNull);
    });
  });

  group('theme mode', () {
    test('setThemeMode stores or removes, getThemeMode reads back', () async {
      await sut.init();

      await sut.setThemeMode(ThemeMode.dark);
      expect(sut.themeMode, 'dark');

      await sut.setThemeMode(null);
      expect(sut.themeMode, isNull);
    });
  });

  group('measurement units persistence and notifications', () {
    test('setWeightUnit persists and notifies once', () async {
      await sut.init();
      final probe = ListenerProbe()..attach(sut);
      final ok = await sut.setWeightUnit(MeasurementUnit.imperial);
      expect(ok, isTrue);
      expect(sut.weightUnit, MeasurementUnit.imperial);
      expect(probe.notifications, 1);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('weightUnit'), 'imperial');
    });

    test('setDistanceUnit persists and notifies once', () async {
      await sut.init();
      final probe = ListenerProbe()..attach(sut);
      final ok = await sut.setDistanceUnit(MeasurementUnit.imperial);
      expect(ok, isTrue);
      expect(sut.distanceUnit, MeasurementUnit.imperial);
      expect(probe.notifications, 1);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('distanceUnit'), 'imperial');
    });
  });

  group('short distance', () {
    test('shows a carry in metres or yards and stores it back in kilometres', () async {
      await sut.init();
      expect(sut.shortDistance(0.04, unit: .metric), '40');
      expect(sut.shortDistance(0.04, unit: .imperial), '43.7');
      expect(sut.shortDistanceStored(40, unit: .metric), closeTo(0.04, 1e-12));
      expect(sut.shortDistanceStored(50, unit: .imperial), closeTo(0.04572, 1e-12));
      // the round trip lands where it started
      expect(
        sut.shortDistanceStored(sut.shortDistanceValue(0.05, unit: .imperial), unit: .imperial),
        closeTo(0.05, 1e-12),
      );
    });
  });

  group('collapsed template folders', () {
    test('folders start expanded', () async {
      await sut.init();
      expect(sut.isFolderCollapsed('f1'), isFalse);
    });

    test('toggle collapses, persists and notifies; toggling back expands', () async {
      await sut.init();
      final probe = ListenerProbe()..attach(sut);

      await sut.toggleFolderCollapsed('f1');
      expect(sut.isFolderCollapsed('f1'), isTrue);
      // one folder's state is not another's
      expect(sut.isFolderCollapsed('f2'), isFalse);
      expect(probe.notifications, 1);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('collapsedTemplateFolders'), ['f1']);

      await sut.toggleFolderCollapsed('f1');
      expect(sut.isFolderCollapsed('f1'), isFalse);
      expect(prefs.getStringList('collapsedTemplateFolders'), isEmpty);
    });

    test('collapsed state survives a new Preferences instance', () async {
      SharedPreferences.setMockInitialValues({
        'collapsedTemplateFolders': ['f1'],
      });
      final revived = Preferences();
      await revived.init();
      expect(revived.isFolderCollapsed('f1'), isTrue);
    });
  });

  group('first-launch onboarding', () {
    test('reads as seen until initialized, so nothing is shown on a guess', () {
      expect(sut.onboardingSeen, isTrue);
    });

    test('initialized resolves with init, not before, and a second init is harmless', () async {
      var resolved = false;
      sut.initialized.then((_) => resolved = true);
      await Future<void>.delayed(Duration.zero);
      expect(resolved, isFalse);

      await sut.init();
      await Future<void>.delayed(Duration.zero);
      expect(resolved, isTrue);

      // startup reads the store twice (see app.dart)
      await sut.init();
      expect(sut.isInitialized, isTrue);
    });

    test('a fresh device has not seen it', () async {
      await sut.init();
      expect(sut.onboardingSeen, isFalse);
    });

    test('marking it seen persists and notifies once', () async {
      await sut.init();
      final probe = ListenerProbe()..attach(sut);

      await sut.markOnboardingSeen();
      expect(sut.onboardingSeen, isTrue);
      expect(probe.notifications, 1);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(Preferences.onboardingSeenKey), isTrue);
    });

    test('seen survives a new Preferences instance', () async {
      SharedPreferences.setMockInitialValues({Preferences.onboardingSeenKey: true});
      final revived = Preferences();
      await revived.init();
      expect(revived.onboardingSeen, isTrue);
    });
  });

  group('workout on the lock screen (#133)', () {
    test('is off until the user turns it on', () async {
      await sut.init();
      expect(sut.lockScreenWorkout, isFalse);
    });

    test('turning it on notifies, and survives a new instance', () async {
      await sut.init();
      final probe = ListenerProbe()..attach(sut);

      sut.lockScreenWorkout = true;
      expect(sut.lockScreenWorkout, isTrue);
      expect(probe.notifications, 1);

      final revived = Preferences();
      await revived.init();
      expect(revived.lockScreenWorkout, isTrue);
    });
  });

  group('default rest (#174)', () {
    test("is each kind's own length until the user picks one", () async {
      await sut.init();
      expect(sut.defaultRest(.compound), 150);
      expect(sut.defaultRest(.isolation), 90);
      expect(sut.defaultRest(.conditioning), 60);
    });

    test('a picked length notifies, survives a new instance, and leaves the other kinds alone', () async {
      await sut.init();
      final probe = ListenerProbe()..attach(sut);

      sut.setDefaultRest(.compound, 180);
      expect(sut.defaultRest(.compound), 180);
      expect(sut.defaultRest(.isolation), 90);
      expect(probe.notifications, 1);

      final revived = Preferences();
      await revived.init();
      expect(revived.defaultRest(.compound), 180);
    });

    test('0 is no rest, and is kept as such', () async {
      await sut.init();
      sut.setDefaultRest(.conditioning, 0);

      final revived = Preferences();
      await revived.init();
      expect(revived.defaultRest(.conditioning), 0);
    });

    test('switching the feature off keeps the lengths', () async {
      await sut.init();
      sut
        ..setFeature(.defaultRest, on: true)
        ..setDefaultRest(.isolation, 75)
        ..setFeature(.defaultRest, on: false);

      expect(sut.isOn(.defaultRest), isFalse);
      expect(sut.defaultRest(.isolation), 75);
    });
  });

  group('a default-on feature', () {
    const feature = Feature.programs;

    test('off until the answers are read, so an off never flashes in', () {
      expect(sut.isOn(feature), isFalse);
    });

    test('never answered, it is on and never offered', () async {
      await sut.init();
      expect(feature.defaultOn, isTrue);
      expect(sut.featureAnswer(feature), FeatureAnswer.on);
      expect(sut.isOn(feature), isTrue);
      expect(sut.shouldOffer(feature), isFalse);
    });

    test('the switch turns it off, and off stays off', () async {
      await sut.init();
      sut.setFeature(feature, on: false);
      expect(sut.isOn(feature), isFalse);

      final revived = Preferences();
      await revived.init();
      expect(revived.isOn(feature), isFalse);
    });

    test('its calendar is an add-on: selected with it, and leaving it out leaves Programs on', () async {
      await sut.init();
      expect(sut.isOptionOn(FeatureOption.programsCalendar), isTrue);

      sut.setOption(FeatureOption.programsCalendar, on: false);
      expect(sut.isOptionOn(FeatureOption.programsCalendar), isFalse);
      expect(sut.isOn(feature), isTrue);

      sut.setFeature(feature, on: false);
      expect(sut.isOptionOn(FeatureOption.programsCalendar), isFalse);
    });

    test('the default is not an answer: nothing travels until the user says so', () async {
      await sut.init();
      expect(sut.featureRecords.containsKey(feature), isFalse);

      sut.setFeature(feature, on: true);
      expect(sut.featureRecords[feature]?.on, isTrue);
    });
  });

  group('which programs are shown (#593)', () {
    final own = Program(id: 'p1', name: 'Split', sessions: const [], createdAt: DateTime.utc(2026, 10, 1));
    final coached = Program.fromJson({...own.toMap(), 'id': 'c1', 'coachId': 'coach-muffin'});

    Future<void> answers({required bool programs, required bool yourCoach}) async {
      await sut.init();
      sut
        ..setFeature(.programs, on: programs)
        ..setFeature(.yourCoach, on: yourCoach);
    }

    test('with Programs on, every program, and an unknown one', () async {
      await answers(programs: true, yourCoach: false);
      expect(sut.programShown(own), isTrue);
      expect(sut.programShown(coached), isTrue);
      expect(sut.programShown(null), isTrue);
      expect(sut.programsReach, isTrue);
    });

    test("with Programs off and Your coach on, only a coach's", () async {
      await answers(programs: false, yourCoach: true);
      expect(sut.programShown(coached), isTrue);
      expect(sut.programShown(own), isFalse);
      expect(sut.programShown(null), isFalse);
      expect(sut.programsReach, isTrue);
    });

    test('with both off, none', () async {
      await answers(programs: false, yourCoach: false);
      expect(sut.programShown(coached), isFalse);
      expect(sut.programShown(own), isFalse);
      expect(sut.programsReach, isFalse);
    });

    test("the calendar follows a shown program: a coach's keeps it with Programs off", () async {
      await answers(programs: false, yourCoach: true);
      expect(sut.programCalendarOn(coached), isTrue);
      expect(sut.programCalendarOn(own), isFalse);
    });

    test('the calendar left out of Programs is off for every program, a coach\'s too', () async {
      await answers(programs: true, yourCoach: true);
      sut.setOption(.programsCalendar, on: false);
      expect(sut.programCalendarOn(own), isFalse);
      sut.setFeature(.programs, on: false);
      expect(sut.programCalendarOn(coached), isFalse, reason: 'what was left out stays out');
    });
  });

  group('opt-in features (#138)', () {
    const feature = Feature.muscleMap;

    test('a fresh device has not been asked, and the feature is off', () async {
      await sut.init();
      expect(sut.featureAnswer(feature), FeatureAnswer.unasked);
      expect(sut.isOn(feature), isFalse);
      expect(sut.shouldOffer(feature), isTrue);
    });

    test('yes turns it on, and nothing is offered or owed after', () async {
      await sut.init();
      sut.markOffered(feature);
      final probe = ListenerProbe()..attach(sut);

      sut.answerOffer(feature, yes: true);

      expect(sut.isOn(feature), isTrue);
      expect(sut.shouldOffer(feature), isFalse);
      expect(sut.owesDeclineNotice(feature), isFalse);
      expect(probe.notifications, 1);
    });

    test('no turns it off and owes exactly one notice', () async {
      await sut.init();
      sut.markOffered(feature);

      sut.answerOffer(feature, yes: false);
      expect(sut.featureAnswer(feature), FeatureAnswer.off);
      expect(sut.shouldOffer(feature), isFalse);
      expect(sut.owesDeclineNotice(feature), isTrue);

      sut.acknowledgeDeclineNotice(feature);
      expect(sut.owesDeclineNotice(feature), isFalse);
    });

    group('feature_switched (#568)', () {
      late ReportedAnalytics reported;

      setUp(() {
        reported = ReportedAnalytics();
        sut = Preferences(analytics: Analytics(service: reported));
      });

      List<Map<String, Object>> switched() => [
        for (final (name, parameters) in reported.events)
          if (name == 'feature_switched') parameters,
      ];

      test('an answer to the ask counts once, and the same answer again counts nothing', () async {
        await sut.init();
        sut.markOffered(feature);

        sut.answerOffer(feature, yes: true);
        // an invitation accepted with Your coach already on, say
        sut.answerOffer(feature, yes: true);

        expect(switched(), [
          {'feature': 'muscleMap', 'on': 'true', 'source': 'ask'},
        ]);
      });

      test('the switch counts as the source it is given, and a switch with none is no one\'s answer', () async {
        await sut.init();

        sut.setFeature(feature, on: true, source: .settings);
        sut.setFeature(feature, on: true, source: .settings);
        sut.setFeature(feature, on: false, source: .settings);
        // the watch app's first launch, a Siri shortcut used
        sut.setFeature(feature, on: true);

        expect(switched(), [
          {'feature': 'muscleMap', 'on': 'true', 'source': 'settings'},
          {'feature': 'muscleMap', 'on': 'false', 'source': 'settings'},
        ]);
      });

      test('leaving out the last part counts as the switch off, and leaving out one of several nothing', () async {
        await sut.init();
        sut.setFeature(feature, on: true);

        for (final option in feature.options) {
          sut.setOption(option, on: false, source: .settings);
        }

        expect(sut.isOn(feature), isFalse);
        expect(switched(), [
          {'feature': 'muscleMap', 'on': 'false', 'source': 'settings'},
        ]);
      });

      test('an ask left unanswered is counted as a no at the next launch, and only then', () async {
        await sut.init();
        sut.markOffered(feature);
        expect(switched(), isEmpty, reason: 'still on screen this session');

        final next = Preferences(analytics: Analytics(service: reported));
        await next.init();
        // startup reads twice
        await next.init();
        final after = Preferences(analytics: Analytics(service: reported));
        await after.init();

        expect(switched(), [
          {'feature': 'muscleMap', 'on': 'false', 'source': 'lapsed'},
        ]);
        expect(next.featureAnswer(feature), FeatureAnswer.pending, reason: 'still not an answer that travels');
      });
    });

    test('the notice does not outlive the session it was owed in', () async {
      await sut.init();
      sut.markOffered(feature);
      sut.answerOffer(feature, yes: false);

      final revived = Preferences();
      await revived.init();
      expect(revived.owesDeclineNotice(feature), isFalse);
      expect(revived.shouldOffer(feature), isFalse);
    });

    test('marking an offer shown is silent, and it stays up for the rest of the session', () async {
      await sut.init();
      final probe = ListenerProbe()..attach(sut);

      sut.markOffered(feature);
      expect(probe.notifications, 0);
      expect(sut.featureAnswer(feature), FeatureAnswer.pending);
      expect(sut.shouldOffer(feature), isTrue);
    });

    test('an offer left unanswered is a no from the next launch on: off, and never offered again', () async {
      await sut.init();
      sut.markOffered(feature);

      final revived = Preferences();
      await revived.init();
      expect(revived.shouldOffer(feature), isFalse);
      expect(revived.isOn(feature), isFalse);
      expect(revived.owesDeclineNotice(feature), isFalse);
    });

    test('the Settings switch works both ways, any number of times, and persists', () async {
      await sut.init();
      final probe = ListenerProbe()..attach(sut);

      for (final on in [true, false, true, false, true]) {
        sut.setFeature(feature, on: on);
        expect(sut.isOn(feature), on);
      }
      expect(probe.notifications, 5);

      final revived = Preferences();
      await revived.init();
      expect(revived.isOn(feature), isTrue);
    });

    test('the switch is the answer: it retires an offer and a notice still on screen', () async {
      await sut.init();
      sut.markOffered(feature);
      sut.setFeature(feature, on: false);
      expect(sut.shouldOffer(feature), isFalse);
      expect(sut.owesDeclineNotice(feature), isFalse);
    });

    test('marking an offer shown does not overwrite an answer', () async {
      await sut.init();
      sut.setFeature(feature, on: true);
      sut.markOffered(feature);
      expect(sut.isOn(feature), isTrue);
    });

    test('storage keys are pinned: renaming one would ask everyone again', () {
      expect(Feature.values.map((each) => each.value), [
        'muscleMap',
        'watchApp',
        'rpe',
        'keepAwake',
        'setStopwatch',
        'pauseWorkout',
        'shortcuts',
        'programs',
        'previousInTemplate',
        // programCalendar became Programs' calendar option before it shipped
        'notToday',
        'plateCalculator',
        'warmups',
        'defaultRest',
        'recaps',
        'copyForAi',
        'liveRecords',
        'entryReview',
        'weeklySets',
        'sampleTemplates',
        'exercisesTab',
        'pastWorkouts',
        'coachPeople',
        'yourCoach',
        'setSides',
        'dayPlans',
        'body',
      ]);
      expect(FeatureAnswer.values.map((each) => each.name), ['unasked', 'pending', 'on', 'off']);
    });
  });

  group('forgetUser', () {
    test('drops the uid\'s keys and leaves the device\'s, the onboarding flag first among them', () async {
      SharedPreferences.setMockInitialValues({
        Preferences.onboardingSeenKey: true,
        'themeMode': 'dark',
        'weightUnit': 'imperial',
        'baseColor-u1': 'ember',
        'healthInviteDismissed-u1': true,
        'healthAsked-u1': true,
        'baseColor-u2': 'ink',
      });
      sut = Preferences();
      await sut.init(locale: const Locale('en', 'US'));
      final probe = ListenerProbe()..attach(sut);

      await sut.forgetUser('u1');

      expect(sut.getBaseColor('u1'), isNull);
      expect(sut.healthInviteDismissed('u1'), isFalse);
      expect(sut.healthAsked('u1'), isFalse);
      expect(probe.notifications, 1);

      // another uid's, and the device's own
      expect(sut.getBaseColor('u2'), 'ink');
      expect(sut.onboardingSeen, isTrue, reason: 'the carousel is shown once per device, not once per uid');
      expect(sut.themeMode, 'dark');
      expect(sut.weightUnit, MeasurementUnit.imperial);
    });

    test('is a no-op before init', () async {
      await sut.forgetUser('u1');
    });
  });

  group('formatting and conversions', () {
    test('weight() and distance() format integers without decimals in metric', () async {
      await sut.init(locale: const Locale('de', 'DE'));
      // metric: value used directly; 1 -> "1"
      expect(sut.weight(1), '1');
      expect(sut.distance(1), '1');
      // non-integer shows up to one decimal, trailing zeros stripped
      expect(sut.weight(1.234), '1.2');
      expect(sut.distance(1.2), '1.2');
    });

    test('weight() and distance() apply conversions in imperial and format', () async {
      await sut.init(locale: const Locale('en', 'US'));
      // 1kg -> 2.20 lb (two decimals)
      expect(sut.weight(1), '2.2');
      // 1 distance unit (km) should not equal '1' when converted to miles
      expect(sut.distance(1) == '1', isFalse);
      // formatting keeps two decimals for non-integers
      final d = sut.distance(2); // 2km -> ~1.24mi
      expect(d.contains('.'), isTrue);
    });
  });

  group('What\'s new read (#216)', () {
    setUp(() => sut.init());

    test('nothing recorded on a fresh install', () {
      expect(sut.whatsNewRead, isNull);
    });

    test('marking adds, notifies once, and is silent when nothing is new', () {
      var notified = 0;
      sut.addListener(() => notified++);

      sut.markWhatsNewRead(['1.9.0/a', '1.9.0/b']);
      sut.markWhatsNewRead(['1.9.0/b']);
      sut.markWhatsNewRead(['1.10.0/c']);

      expect(sut.whatsNewRead, {'1.9.0/a', '1.9.0/b', '1.10.0/c'});
      expect(notified, 2);
    });

    test('marking nothing on a fresh install still records it as caught up', () {
      sut.markWhatsNewRead(const []);
      expect(sut.whatsNewRead, isEmpty);
    });
  });
  group('warm-up ramp (#158)', () {
    setUp(() => sut.init());

    test('is the default until set, and the default again when emptied', () {
      expect(sut.warmupScheme, defaultWarmupScheme);

      sut.setWarmupScheme([(percent: 70, reps: 2), (percent: 50, reps: 5)]);
      expect(sut.warmupScheme, [(percent: 50, reps: 5), (percent: 70, reps: 2)], reason: 'lightest first');

      sut.setWarmupScheme(const []);
      expect(sut.warmupScheme, defaultWarmupScheme);
    });

    test('drops rungs it cannot hold, and notifies once a set', () {
      var notified = 0;
      sut.addListener(() => notified++);

      sut.setWarmupScheme([(percent: 100, reps: 1), (percent: 50, reps: 0), (percent: 50, reps: 5)]);

      expect(sut.warmupScheme, [(percent: 50, reps: 5)]);
      expect(notified, 1);
    });

    test('skips a stored rung it cannot read', () async {
      SharedPreferences.setMockInitialValues({
        'warmupScheme': ['45x5', 'nonsense', '75x2'],
      });
      final stored = Preferences();
      await stored.init();
      expect(stored.warmupScheme, [(percent: 45, reps: 5), (percent: 75, reps: 2)]);
    });
  });

  group("when the user last looked at a coach's changes (#558)", () {
    test('is nothing until set, then the time, per program, and notifies', () async {
      await sut.init(locale: const Locale('en', 'US'));
      var notified = 0;
      sut.addListener(() => notified++);

      expect(sut.programSeen('p1'), isNull);
      await sut.setProgramSeen('p1', DateTime.utc(2026, 11, 12, 9));

      expect(sut.programSeen('p1'), DateTime.utc(2026, 11, 12, 9));
      expect(sut.programSeen('p2'), isNull);
      expect(notified, 1);
    });
  });

  group("when a coach's client last changed a copy (#745)", () {
    test('keeps the latest, per program, and an older one changes nothing', () async {
      await sut.init(locale: const Locale('en', 'US'));
      var notified = 0;
      sut.addListener(() => notified++);

      expect(sut.programChanged('p1'), isNull);
      await sut.setProgramChanged('p1', DateTime.utc(2026, 11, 20));
      await sut.setProgramChanged('p1', DateTime.utc(2026, 11, 18));
      await sut.setProgramChanged('p1', DateTime.utc(2026, 11, 20));

      expect(sut.programChanged('p1'), DateTime.utc(2026, 11, 20));
      expect(sut.programChanged('p2'), isNull);
      expect(notified, 1);
    });
  });
}

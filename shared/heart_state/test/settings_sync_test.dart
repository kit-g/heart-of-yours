import 'dart:async';
import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

/// Opt-in answers (#138) and the week's first day (#339) following the
/// account: the settings codec, the device's side, and the reconciling.
class _Account with ChangeNotifier implements SettingsAccount {
  @override
  User? user;

  @override
  bool isAnonymous;

  /// The server's copy is in once [arrive] has run, as after registering.
  @override
  bool settingsKnown = true;

  final saved = <Settings>[];

  new() : isAnonymous = false;

  /// Stands in for PUT /accounts after heart-api#89: what is sent is merged
  /// into what is held, and the result comes back.
  @override
  Future<Settings?> saveSettings(Settings settings) async {
    saved.add(settings);
    user = user?.copyWith(settings: settings);
    notifyListeners();
    return settings;
  }

  void arrive(Settings settings) {
    user = User(id: 'muffin', displayName: 'Muffin', email: null, avatar: null, createdAt: null, settings: settings);
    notifyListeners();
  }
}

void main() {
  const feature = Feature.muscleMap;
  final earlier = DateTime.utc(2026, 9, 1, 10);
  final later = DateTime.utc(2026, 9, 20, 10);

  Settings settingsWith({required bool on, required DateTime at, Map<String, dynamic> extra = const {}}) {
    return Settings(
      extra: {
        ...extra,
        'features': {
          'muscleMap': {'on': on, 'at': at.toIso8601String()},
        },
      },
    );
  }

  group('the settings codec', () {
    test('reads what it wrote', () {
      for (final feature in Feature.values) {
        for (final on in [false, true]) {
          final records = {feature: FeatureRecord(on: on, at: later)};
          final written = withFeatureRecords(const Settings(), records);
          expect(featureRecordsOf(written), records);
        }
      }
    });

    test('keeps every other key, and features this version does not know', () {
      const settings = Settings(
        themeMode: 'dark',
        extra: {
          'somethingElse': 1,
          'features': {
            'voiceRestTimer': {'on': true, 'at': '2026-09-01T00:00:00.000Z'},
          },
        },
      );

      final written = withFeatureRecords(settings, {feature: FeatureRecord(on: false, at: later)});

      expect(written.themeMode, 'dark');
      expect(written.extra['somethingElse'], 1);
      expect((written.extra['features'] as Map)['voiceRestTimer'], {'on': true, 'at': '2026-09-01T00:00:00.000Z'});
      expect(featureRecordsOf(written), {feature: FeatureRecord(on: false, at: later)});
    });

    test('is lenient: a malformed or missing entry reads as no answer, never a throw', () {
      for (final extra in <Map<String, dynamic>>[
        {},
        {'features': 'nope'},
        {
          'features': {'muscleMap': 'on'},
        },
        {
          'features': {
            'muscleMap': {'on': 'yes', 'at': '2026-09-01T00:00:00Z'},
          },
        },
        {
          'features': {
            'muscleMap': {'on': true, 'at': 'yesterday'},
          },
        },
      ]) {
        expect(featureRecordsOf(Settings(extra: extra)), isEmpty, reason: '$extra');
      }
    });

    test('pins the wire keys: renaming one would lose every stored answer', () {
      final written = withFeatureRecords(const Settings(), {feature: FeatureRecord(on: true, at: later)});
      expect(written.toMap()['features'], {
        'muscleMap': {'on': true, 'at': later.toIso8601String(), 'without': <String>[]},
      });
    });

    test('carries the options left out, and passes through options this version does not know', () {
      final settings = Settings(
        extra: {
          'features': {
            'muscleMap': {
              'on': true,
              'at': earlier.toIso8601String(),
              'without': ['heatmap', 'fromTheFuture'],
              'aNewerKey': 1,
            },
          },
        },
      );
      expect(
        featureRecordsOf(settings)[feature],
        FeatureRecord(on: true, at: earlier, without: const {.muscleMapHeatmap}),
      );

      final written = withFeatureRecords(settings, {
        feature: FeatureRecord(on: true, at: later, without: const {.muscleMapFigures}),
      });
      expect((written.toMap()['features'] as Map)['muscleMap'], {
        'on': true,
        'at': later.toIso8601String(),
        'without': ['figures', 'fromTheFuture'],
        'aNewerKey': 1,
      });
    });
  });

  group('options (#213)', () {
    late Preferences preferences;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      preferences = Preferences();
      await preferences.init();
    });

    bool shown(FeatureOption option) => preferences.isOptionOn(option);

    test('a feature turns on with every option, and off with none', () {
      expect(feature.options.any(shown), isFalse);
      preferences.setFeature(feature, on: true);
      expect(feature.options.every(shown), isTrue);
    });

    test('leaving one out hides only it, live, and is a new answer', () {
      preferences.setFeature(feature, on: true);
      final before = preferences.featureRecords[feature]!.at;
      var notified = 0;
      preferences.addListener(() => notified++);

      preferences.setOption(.muscleMapHeatmap, on: false);

      expect(shown(.muscleMapHeatmap), isFalse);
      expect(shown(.muscleMapFigures) && shown(.muscleMapBreakdown), isTrue);
      expect(notified, 1);
      final record = preferences.featureRecords[feature]!;
      expect(record.without, {FeatureOption.muscleMapHeatmap});
      expect(record.at.isBefore(before), isFalse);
    });

    test('leaving out the last one turns the feature off; turning it on again selects them all', () {
      preferences.setFeature(feature, on: true);
      preferences.setOption(.muscleMapFigures, on: false);
      preferences.setOption(.muscleMapBreakdown, on: false);
      preferences.setOption(.muscleMapHeatmap, on: false);
      preferences.setOption(.muscleMapWorkout, on: false);
      expect(preferences.isOn(feature), isTrue, reason: 'one is still selected');

      preferences.setOption(.muscleMapTemplate, on: false);
      expect(preferences.isOn(feature), isFalse);

      preferences.setFeature(feature, on: true);
      expect(feature.options.every(shown), isTrue, reason: 'on is on in full, not the last choice restored');
    });

    test('an option added later is on for a feature already on (#223)', () {
      preferences.setFeature(feature, on: true);
      preferences.setOption(.muscleMapHeatmap, on: false);

      expect(shown(.muscleMapWorkout), isTrue, reason: 'a choice made before it existed did not leave it out');
      expect(shown(.muscleMapTemplate), isTrue, reason: 'nor one made before #263');
    });

    test('off, the choice is kept and unused', () {
      preferences.setFeature(feature, on: true);
      preferences.setOption(.muscleMapHeatmap, on: false);
      preferences.setFeature(feature, on: false);

      expect(feature.options.any(shown), isFalse);
      expect(preferences.featureRecords[feature]!.without, {FeatureOption.muscleMapHeatmap});
    });

    test('an option of a feature that is off cannot be changed', () {
      preferences.setOption(.muscleMapHeatmap, on: false);
      expect(preferences.featureRecords[feature], isNull);
    });
  });

  group('the device\'s answers', () {
    late Preferences preferences;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      preferences = Preferences();
      await preferences.init();
    });

    test('a real answer is recorded with when it was given; an unanswered offer is not', () {
      preferences.markOffered(feature);
      expect(preferences.featureRecords, isEmpty);

      final before = DateTime.timestamp();
      preferences.answerOffer(feature, yes: true);
      final FeatureRecord(:on, :at) = preferences.featureRecords[feature]!;
      expect(on, isTrue);
      expect(at.isBefore(before), isFalse);
    });

    test('adopting another device\'s answer retires an offer and a notice still on screen, and notifies once', () {
      preferences.markOffered(feature);
      preferences.answerOffer(feature, yes: false);
      expect(preferences.owesDeclineNotice(feature), isTrue);
      var notifications = 0;
      preferences.addListener(() => notifications++);

      preferences.adoptFeatureRecords({feature: FeatureRecord(on: true, at: later)});

      expect(preferences.isOn(feature), isTrue);
      expect(preferences.owesDeclineNotice(feature), isFalse);
      expect(preferences.featureRecords[feature], FeatureRecord(on: true, at: later));
      expect(notifications, 1);
    });

    test('adopting nothing is silent', () {
      var notifications = 0;
      preferences.addListener(() => notifications++);
      preferences.adoptFeatureRecords({});
      expect(notifications, 0);
    });
  });

  group('SettingsSync', () {
    late Preferences preferences;
    late _Account account;
    late SettingsSync sync;

    Future<void> boot({Map<String, Object> stored = const {}}) async {
      SharedPreferences.setMockInitialValues(stored);
      preferences = Preferences();
      await preferences.init();
      account = _Account();
      sync = SettingsSync(preferences: preferences, auth: account);
      addTearDown(sync.dispose);
    }

    Future<void> settle() => Future<void>.delayed(Duration.zero);

    test('an answer from another device that is newer is taken here; nothing is written back', () async {
      await boot(
        stored: {
          'feature-muscleMap': 'off',
          'feature-muscleMap-at': earlier.toIso8601String(),
        },
      );

      account.arrive(settingsWith(on: true, at: later));
      await settle();

      expect(preferences.isOn(feature), isTrue);
      expect(account.saved, isEmpty);
    });

    test('options travel with the answer, both ways', () async {
      await boot();
      account.arrive(const Settings());
      await settle();

      preferences.setFeature(feature, on: true);
      preferences.setOption(.muscleMapBreakdown, on: false);
      await settle();
      expect(featureRecordsOf(account.saved.last)[feature]?.without, {FeatureOption.muscleMapBreakdown});

      final elsewhere = DateTime.timestamp().add(const Duration(minutes: 1));
      account.arrive(
        withFeatureRecords(const Settings(), {
          feature: FeatureRecord(on: true, at: elsewhere, without: const {.muscleMapFigures}),
        }),
      );
      await settle();
      expect(preferences.isOptionOn(.muscleMapFigures), isFalse);
      expect(preferences.isOptionOn(.muscleMapBreakdown), isTrue);
    });

    test('a newer answer here is written to the account, keeping what else it holds', () async {
      await boot(
        stored: {
          'feature-muscleMap': 'on',
          'feature-muscleMap-at': later.toIso8601String(),
        },
      );

      account.arrive(settingsWith(on: false, at: earlier, extra: {'kept': true}));
      await settle();

      expect(preferences.isOn(feature), isTrue);
      final [saved] = account.saved;
      expect(featureRecordsOf(saved), {feature: FeatureRecord(on: true, at: later)});
      expect(saved.extra['kept'], isTrue);
    });

    test('nothing is compared before the server\'s copy of the account arrives (#676)', () async {
      await boot(
        stored: {
          'feature-muscleMap': 'on',
          'feature-muscleMap-at': earlier.toIso8601String(),
        },
      );
      // signed in, as Firebase knows the account: no settings at all
      account
        ..settingsKnown = false
        ..user = User(id: 'muffin', displayName: 'Muffin', email: null, avatar: null, createdAt: null)
        ..notifyListeners();
      await settle();
      expect(account.saved, isEmpty, reason: 'every answer here is newer than none, and would be written for nothing');

      account.settingsKnown = true;
      account.arrive(settingsWith(on: true, at: earlier));
      await settle();
      expect(account.saved, isEmpty);
    });

    test('a second phone that was never asked takes the answer and does not ask', () async {
      await boot();
      account.arrive(settingsWith(on: false, at: earlier));
      await settle();

      expect(preferences.featureAnswer(feature), FeatureAnswer.off);
      expect(preferences.shouldOffer(feature), isFalse);
      expect(account.saved, isEmpty);
    });

    test('answering here goes up at once, and the echo is not written again', () async {
      await boot();
      account.arrive(const Settings());
      await settle();

      preferences.setFeature(feature, on: true);
      await settle();
      await settle();

      expect(account.saved, hasLength(1));
      expect(featureRecordsOf(account.saved.single)[feature]?.on, isTrue);
    });

    test('an anonymous session keeps its answers on the device', () async {
      await boot();
      account.isAnonymous = true;
      account.arrive(settingsWith(on: true, at: later));
      await settle();

      preferences.setFeature(feature, on: false);
      await settle();

      expect(account.saved, isEmpty);
      expect(preferences.isOn(feature), isFalse);
    });

    test('a failed write leaves the device\'s answer standing and is reported', () async {
      SharedPreferences.setMockInitialValues({});
      preferences = Preferences();
      await preferences.init();
      final failing = _FailingAccount();
      final errors = <Object?>[];
      final sync = SettingsSync(
        preferences: preferences,
        auth: failing,
        onError: (error, {stacktrace}) => errors.add(error),
      );
      addTearDown(sync.dispose);

      failing.arrive(const Settings());
      preferences.setFeature(feature, on: true);
      await settle();

      expect(preferences.isOn(feature), isTrue);
      expect(errors, isNotEmpty);
    });
  });

  _answersBelongToThePerson();
  _weekSync();
  _screenChoices();
  _groupingSync();
}

void _groupingSync() {
  group('the picker\'s grouping, a screen choice (#620)', () {
    late Preferences preferences;
    late _Account account;

    Future<void> boot({Map<String, Object> stored = const {}}) async {
      SharedPreferences.setMockInitialValues(stored);
      preferences = Preferences();
      await preferences.init();
      account = _Account();
      final sync = SettingsSync(preferences: preferences, auth: account);
      addTearDown(sync.dispose);
    }

    Future<void> settle() => Future<void>.delayed(Duration.zero);

    ScreenChoiceRecord? sent() => screenChoicesOf(account.saved.last)[ScreenChoice.pickerGrouping];

    test('none until chosen, and a grouping from a newer app reads as none', () async {
      await boot();
      expect(preferences.pickerGrouping, PickerGrouping.none);
      expect(preferences.screenChoices, isEmpty);

      await boot(
        stored: {'screen-pickerGrouping': 'equipment', 'screen-pickerGrouping-at': '2026-09-01T10:00:00.000Z'},
      );
      expect(preferences.pickerGrouping, PickerGrouping.none);
      // and choosing none over it is still a choice
      preferences.setPickerGrouping(.none);
      expect(preferences.screenChoices[ScreenChoice.pickerGrouping]?.value, 'none');
    });

    test('a grouping picked here goes up, with the account\'s other settings intact; none travels too', () async {
      await boot();
      account.arrive(const Settings(themeMode: 'dark', extra: {'kept': true}));
      await settle();
      expect(account.saved, isEmpty);

      preferences.setPickerGrouping(.category);
      await settle();
      expect(sent()?.value, 'category');
      expect(account.saved.last.themeMode, 'dark');
      expect(account.saved.last.extra['kept'], isTrue);

      preferences.setPickerGrouping(.none);
      await settle();
      expect(sent()?.value, 'none');
    });

    test('a newer grouping from another phone comes down; an older one does not overwrite this one', () async {
      await boot(stored: {'screen-pickerGrouping': 'movement', 'screen-pickerGrouping-at': '2026-09-10T10:00:00.000Z'});
      account.arrive(
        withScreenChoices(const Settings(), {
          ScreenChoice.pickerGrouping: ScreenChoiceRecord(value: 'target', at: DateTime.utc(2026, 9, 1)),
        }),
      );
      await settle();
      expect(preferences.pickerGrouping, PickerGrouping.movement);
      expect(sent()?.value, 'movement');

      final elsewhere = DateTime.timestamp().add(const Duration(minutes: 1));
      account.arrive(
        withScreenChoices(const Settings(), {
          ScreenChoice.pickerGrouping: ScreenChoiceRecord(value: 'category', at: elsewhere),
        }),
      );
      await settle();
      expect(preferences.pickerGrouping, PickerGrouping.category);
    });

    test('an anonymous session keeps its grouping on the device until there is an account', () async {
      await boot();
      account.isAnonymous = true;
      account.arrive(const Settings());
      await settle();

      preferences.setPickerGrouping(.target);
      await settle();
      expect(account.saved, isEmpty);

      account.isAnonymous = false;
      account.arrive(const Settings());
      await settle();
      expect(sent()?.value, 'target');
    });

    test('fold state never leaves the device', () async {
      await boot();
      account.arrive(const Settings());
      await settle();

      preferences.togglePickerGroup(const TargetGroup(.chest).id);
      await settle();

      expect(account.saved, isEmpty);
    });
  });
}

void _weekSync() {
  group('the week\'s first day (#339)', () {
    late Preferences preferences;
    late _Account account;

    Future<void> boot({Map<String, Object> stored = const {}, _Account? on}) async {
      SharedPreferences.setMockInitialValues(stored);
      preferences = Preferences();
      await preferences.init(locale: const Locale('en', 'GB'));
      account = on ?? _Account();
      final sync = SettingsSync(preferences: preferences, auth: account);
      addTearDown(sync.dispose);
    }

    Future<void> settle() => Future<void>.delayed(Duration.zero);

    test('the account carries the first day on the wire key heart-api reads, and one out of range reads as none', () {
      const settings = Settings(themeMode: 'dark', extra: {'kept': 1});
      final written = settings.copyWith(firstWeekday: DateTime.sunday);
      expect(written.toMap(), {'kept': 1, 'themeMode': 'dark', 'firstWeekday': 7});
      for (final odd in [0, 8, '7', null]) {
        expect(Settings.fromJson({'firstWeekday': odd}).firstWeekday, isNull, reason: '$odd');
      }
    });

    test('a day picked here goes up at once, with the account\'s other settings intact', () async {
      await boot();
      account.arrive(const Settings(themeMode: 'dark', extra: {'kept': true}));
      await settle();
      expect(account.saved, isEmpty);

      preferences.setFirstWeekday(DateTime.sunday);
      await settle();

      final [saved] = account.saved;
      expect(saved.firstWeekday, DateTime.sunday);
      expect(saved.themeMode, 'dark');
      expect(saved.extra['kept'], isTrue);
      expect(preferences.firstWeekdayOwed, isFalse);
    });

    test('a device that never chose takes the account\'s day, and writes nothing', () async {
      await boot();
      expect(preferences.firstWeekday, DateTime.monday);

      account.arrive(const Settings(firstWeekday: 6));
      await settle();

      expect(preferences.firstWeekday, DateTime.saturday);
      expect(account.saved, isEmpty);
    });

    test('a choice here the account doesn\'t hold yet is written up at sign-in', () async {
      await boot(stored: {'firstWeekday': 7, 'firstWeekdayOwed': true});

      account.arrive(const Settings(firstWeekday: 1));
      await settle();

      expect(preferences.firstWeekday, DateTime.sunday);
      expect(account.saved.single.firstWeekday, DateTime.sunday);
      expect(preferences.firstWeekdayOwed, isFalse);
    });

    test('a choice already written up follows a change made on another phone', () async {
      await boot(stored: {'firstWeekday': 7});

      account.arrive(const Settings(firstWeekday: 1));
      await settle();

      expect(preferences.firstWeekday, DateTime.monday);
      expect(account.saved, isEmpty);
    });

    test('the locale\'s day never leaves the device, and an account with no day changes nothing here', () async {
      await boot(stored: {'firstWeekday': 6});
      account.arrive(const Settings());
      await settle();

      expect(preferences.firstWeekday, DateTime.saturday);
      expect(account.saved, isEmpty);
    });

    test('a day picked while the last one is still being written stays owed, and goes up after it', () async {
      final slow = _SlowAccount();
      await boot(on: slow);
      account.arrive(const Settings());
      await settle();

      preferences.setFirstWeekday(DateTime.sunday);
      await settle();
      preferences.setFirstWeekday(DateTime.saturday);
      slow.release();
      await settle();
      await settle();

      expect(preferences.firstWeekdayOwed, isFalse);
      expect([for (final each in account.saved) each.firstWeekday], [DateTime.sunday, DateTime.saturday]);
    });

    test('an anonymous session keeps its day on the device, and it goes up once there is an account', () async {
      await boot();
      account.isAnonymous = true;
      account.arrive(const Settings());
      await settle();

      preferences.setFirstWeekday(DateTime.sunday);
      await settle();
      expect(account.saved, isEmpty);
      expect(preferences.firstWeekdayOwed, isTrue);

      account.isAnonymous = false;
      account.arrive(const Settings());
      await settle();
      expect(account.saved.single.firstWeekday, DateTime.sunday);
    });
  });
}

void _screenChoices() {
  final earlier = DateTime.utc(2026, 9, 1, 10);
  final later = DateTime.utc(2026, 9, 20, 10);

  group('screen choices (#609)', () {
    late Preferences preferences;
    late _Account account;

    Future<void> boot({Map<String, Object> stored = const {}}) async {
      SharedPreferences.setMockInitialValues(stored);
      preferences = Preferences();
      await preferences.init();
      account = _Account();
      final sync = SettingsSync(preferences: preferences, auth: account);
      addTearDown(sync.dispose);
    }

    Future<void> settle() => Future<void>.delayed(Duration.zero);

    test('the codec reads what it wrote, and passes through what it cannot read', () {
      final records = {ScreenChoice.historyView: ScreenChoiceRecord(value: 'calendar', at: later)};
      const settings = Settings(
        extra: {
          'kept': 1,
          'screens': {
            'templatesView': {'value': 'grid', 'at': '2026-09-01T10:00:00.000Z'},
            'historyView': {'value': 'list', 'at': '2026-09-01T10:00:00.000Z', 'theirs': true},
          },
        },
      );
      final written = withScreenChoices(settings, records);
      expect(screenChoicesOf(written), records);
      expect(written.extra['kept'], 1);
      expect(written.extra['screens'], containsPair('templatesView', isA<Map>()));
      expect((written.extra['screens'] as Map)['historyView'], containsPair('theirs', true));
      for (final odd in [
        null,
        'calendar',
        {'historyView': 'calendar'},
        {
          'historyView': {'value': 'calendar'},
        },
        {
          'historyView': {'value': 1, 'at': '2026-09-01T10:00:00.000Z'},
        },
        {
          'historyView': {'value': 'calendar', 'at': 'yesterday'},
        },
      ]) {
        expect(screenChoicesOf(Settings(extra: {'screens': odd})), isEmpty, reason: '$odd');
      }
    });

    test('History opens on the list until a choice is made, and an unknown value reads as the list', () async {
      await boot();
      expect(preferences.historyView, HistoryView.list);
      expect(preferences.screenChoices, isEmpty);

      await boot(stored: {'screen-historyView': 'agenda', 'screen-historyView-at': later.toIso8601String()});
      expect(preferences.historyView, HistoryView.list);
      // and choosing the list over a newer app's view is still a choice
      preferences.setHistoryView(.list);
      expect(preferences.screenChoices[ScreenChoice.historyView]?.value, 'list');
    });

    test('one month at a time is stored and travels as the others do (#739)', () async {
      await boot();
      account.arrive(const Settings());
      await settle();
      preferences.setHistoryView(.month);
      await settle();
      expect(preferences.historyView, HistoryView.month);
      expect(screenChoicesOf(account.saved.single)[ScreenChoice.historyView]?.value, 'month');
    });

    test('a choice made here goes up, and a newer one from elsewhere comes down', () async {
      await boot();
      account.arrive(const Settings());
      await settle();
      expect(account.saved, isEmpty);

      preferences.setHistoryView(.calendar);
      await settle();
      expect(screenChoicesOf(account.saved.single)[ScreenChoice.historyView]?.value, 'calendar');

      final elsewhere = DateTime.timestamp().add(const Duration(minutes: 1));
      account.arrive(
        withScreenChoices(const Settings(), {
          ScreenChoice.historyView: ScreenChoiceRecord(value: 'list', at: elsewhere),
        }),
      );
      await settle();
      expect(preferences.historyView, HistoryView.list);
      expect(account.saved, hasLength(1));
    });

    test('an older choice from elsewhere does not overwrite a newer one here', () async {
      await boot(stored: {'screen-historyView': 'calendar', 'screen-historyView-at': later.toIso8601String()});
      account.arrive(
        withScreenChoices(const Settings(), {
          ScreenChoice.historyView: ScreenChoiceRecord(value: 'list', at: earlier),
        }),
      );
      await settle();
      expect(preferences.historyView, HistoryView.calendar);
      expect(screenChoicesOf(account.saved.single)[ScreenChoice.historyView]?.value, 'calendar');
    });

    test('History\'s cards are full until a choice is made, and it travels like the view (#611)', () async {
      await boot();
      expect(preferences.historyDensity, HistoryDensity.full);
      account.arrive(const Settings());
      await settle();

      // the default chosen again is no choice
      preferences.setHistoryDensity(.full);
      await settle();
      expect(account.saved, isEmpty);

      preferences.setHistoryDensity(.compact);
      await settle();
      expect(preferences.historyDensity, HistoryDensity.compact);
      expect(screenChoicesOf(account.saved.single)[ScreenChoice.historyDensity]?.value, 'compact');

      // a newer app's density reads as full here
      await boot(stored: {'screen-historyDensity': 'tiny', 'screen-historyDensity-at': later.toIso8601String()});
      expect(preferences.historyDensity, HistoryDensity.full);
    });

    test('choosing the view already shown is not a choice', () async {
      await boot();
      account.arrive(const Settings());
      await settle();
      preferences.setHistoryView(.list);
      await settle();
      expect(preferences.screenChoices, isEmpty);
      expect(account.saved, isEmpty);
    });
  });
}

/// Holds every write until [release]d, so a change can land while one is out.
class _SlowAccount extends _Account {
  var _gate = Completer<void>();

  void release() {
    _gate.complete();
    _gate = Completer<void>()..complete();
  }

  @override
  Future<Settings?> saveSettings(Settings settings) async {
    await _gate.future;
    return super.saveSettings(settings);
  }
}

class _FailingAccount extends _Account {
  @override
  Future<Settings?> saveSettings(Settings settings) => Future.error(StateError('offline'));
}

/// The answers belong to the person, not the device (#951): a session's
/// answers carry into the account it becomes, yes winning where the two
/// disagree, and no account's answers ever reach another's.
void _answersBelongToThePerson() {
  group('answers belong to the person (#951)', () {
    const body = Feature.body;
    const map = Feature.muscleMap;
    const rpe = Feature.rpe;
    final earlier = DateTime.utc(2026, 9, 1, 10);
    final later = DateTime.utc(2026, 9, 20, 10);

    late Preferences preferences;
    late _Account account;
    SettingsSync? sync;

    Future<void> settle() => Future<void>.delayed(Duration.zero);

    /// A launch over whatever the device already stores: a fresh store, and
    /// a sync that has not heard of a session yet.
    Future<void> launch({Map<String, Object>? stored}) async {
      sync?.dispose();
      if (stored != null) SharedPreferences.setMockInitialValues(stored);
      preferences = Preferences();
      await preferences.init();
      account = _Account();
      sync = SettingsSync(preferences: preferences, auth: account);
      await settle();
    }

    /// The session as Firebase reports it: [known] is whether the server's
    /// copy of the account has arrived with it.
    Future<void> enter(
      String id, {
      bool anonymous = false,
      Settings settings = const Settings(),
      bool known = true,
    }) async {
      account
        ..isAnonymous = anonymous
        ..settingsKnown = known
        ..user = User(id: id, displayName: null, email: null, avatar: null, createdAt: null, settings: settings)
        ..notifyListeners();
      await settle();
    }

    /// The server's copy arriving for the session already entered.
    Future<void> known(Settings settings) async {
      account
        ..settingsKnown = true
        ..user = account.user?.copyWith(settings: settings)
        ..notifyListeners();
      await settle();
    }

    Future<void> signOut() async {
      account
        ..user = null
        ..notifyListeners();
      await settle();
    }

    Map<Feature, FeatureRecord> pushed() => {for (final saved in account.saved) ...featureRecordsOf(saved)};

    setUp(() => SharedPreferences.setMockInitialValues({}));
    tearDown(() {
      sync?.dispose();
      sync = null;
    });

    /// Account A on this device: it said no to Body and yes to the muscle
    /// map, and the account holds both.
    Future<void> accountA() async {
      await launch(stored: {});
      await enter('anonymous-1', anonymous: true);
      await enter('a', known: false);
      await known(const Settings());
      preferences.answerOffer(body, yes: false);
      preferences.setFeature(map, on: true);
      await settle();
      expect(pushed().keys, containsAll([body, map]));
    }

    group('an anonymous session, then a new account', () {
      test('carries what the session said, and pushes it to the account', () async {
        await launch(stored: {});
        await enter('anonymous-1', anonymous: true);
        preferences.answerOffer(body, yes: false);
        preferences.setFeature(map, on: true);

        await enter('anonymous-1', known: false);
        expect(preferences.isOn(map), isTrue, reason: 'nothing disappears because someone signed up');
        await known(const Settings());

        expect(preferences.featureAnswer(body), FeatureAnswer.off);
        expect(preferences.isOn(map), isTrue);
        expect(pushed().map((feature, record) => MapEntry(feature, record.on)), {body: false, map: true});
      });

      test('after another account signed out here, carries only what was said since', () async {
        await accountA();
        await signOut();
        await enter('anonymous-2', anonymous: true);
        preferences.setFeature(rpe, on: true);
        await launch();
        await enter('anonymous-2', anonymous: true);
        account.saved.clear();

        await enter('b', known: false);
        await known(const Settings());

        expect(preferences.featureAnswer(body), FeatureAnswer.unasked, reason: "A's no is A's");
        expect(preferences.shouldOffer(body), isTrue);
        expect(preferences.isOn(map), isFalse);
        expect(preferences.isOn(rpe), isTrue);
        expect(pushed().keys, [rpe]);
      });
    });

    group('an anonymous session, then an existing account', () {
      Settings theAccount() {
        return withFeatureRecords(const Settings(), {
          map: FeatureRecord(on: true, at: earlier),
          body: FeatureRecord(on: false, at: later),
          rpe: FeatureRecord(on: true, at: earlier),
        });
      }

      Future<void> anonymousSession() async {
        await launch(stored: {});
        await enter('anonymous-1', anonymous: true);
        // said after the account's answers: later wins would take all three
        preferences.setFeature(map, on: false);
        preferences.setFeature(body, on: true);
        preferences.setFeature(Feature.warmups, on: false);
      }

      void expectMerged() {
        expect(preferences.isOn(map), isTrue, reason: "the account's yes: a feature in use never switches off");
        expect(preferences.isOn(body), isTrue, reason: "the session's yes, over the account's no");
        expect(preferences.isOn(rpe), isTrue, reason: 'only the account had it');
        expect(preferences.featureAnswer(Feature.warmups), FeatureAnswer.off, reason: 'only the session had it');
        final up = pushed();
        expect(up[body]?.on, isTrue, reason: "a yes the account didn't have goes up");
        expect(up[Feature.warmups]?.on, isFalse);
        expect(up[map]?.on, isNot(isFalse), reason: 'the session\'s no is not pushed over the account\'s yes');
      }

      test('merges the two, and yes wins where they disagree', () async {
        await anonymousSession();
        await enter('a', known: false);
        await known(theAccount());
        expectMerged();
      });

      test('merges the same way over a relaunch before the account is read', () async {
        await anonymousSession();
        await enter('a', known: false);
        await launch();
        await enter('a', known: false);
        await known(theAccount());
        expectMerged();
      });

      test('after the merge, the later answer wins again', () async {
        await anonymousSession();
        await enter('a', known: false);
        await known(theAccount());
        preferences.setFeature(body, on: false);
        await settle();

        expect(pushed()[body]?.on, isFalse);
        await known(account.user!.settings);
        expect(preferences.isOn(body), isFalse);
      });
    });

    group('after another account was signed in here', () {
      test('signing in as someone else starts from their own answers, or never asked', () async {
        await accountA();
        await signOut();
        await enter('anonymous-2', anonymous: true);
        account.saved.clear();

        await enter('b', known: false);
        expect(preferences.isOn(map), isFalse, reason: "A's answers never show as B's");
        await known(withFeatureRecords(const Settings(), {rpe: FeatureRecord(on: true, at: earlier)}));

        expect(preferences.isOn(rpe), isTrue);
        expect(preferences.isOn(map), isFalse);
        expect(preferences.featureAnswer(body), FeatureAnswer.unasked);
        expect(account.saved, isEmpty, reason: "nothing of A's is pushed to B");
      });

      test('the notice after a no is once per person: the next one is asked, and owes their own', () async {
        await accountA();
        preferences.markOffered(rpe);
        preferences.answerOffer(rpe, yes: false);
        expect(preferences.owesDeclineNotice(rpe), isTrue);

        await signOut();
        await enter('anonymous-2', anonymous: true);
        await enter('b', known: false);
        await known(const Settings());

        expect(preferences.owesDeclineNotice(rpe), isFalse);
        expect(preferences.shouldOffer(rpe), isTrue);
        preferences.markOffered(rpe);
        preferences.answerOffer(rpe, yes: false);
        expect(preferences.owesDeclineNotice(rpe), isTrue);
      });

      test("an offer A left unanswered is not B's no", () async {
        await accountA();
        preferences.markOffered(rpe);
        await signOut();
        await enter('anonymous-2', anonymous: true);
        await launch();
        await enter('b', known: false);
        await known(const Settings());

        expect(preferences.shouldOffer(rpe), isTrue);
      });

      test('straight from one account to another, over a relaunch, nothing crosses', () async {
        await accountA();
        await launch();
        account.saved.clear();
        await enter('b', known: false);
        expect(preferences.isOn(map), isFalse);
        await known(const Settings());

        expect(preferences.featureAnswer(body), FeatureAnswer.unasked);
        expect(account.saved, isEmpty);
      });

      test('A back on this device has its answers at once, before the account is read', () async {
        await accountA();
        await signOut();
        await enter('anonymous-2', anonymous: true);
        await enter('b', known: false);
        await known(const Settings());
        await signOut();
        await enter('anonymous-3', anonymous: true);
        await launch();

        await enter('a', known: false);
        expect(preferences.isOn(map), isTrue);
        expect(preferences.featureAnswer(body), FeatureAnswer.off);
      });
    });

    test('forgetting an account drops the answers set aside for it', () async {
      await accountA();
      await signOut();
      await enter('anonymous-2', anonymous: true);
      await preferences.forgetUser('a');
      await launch();

      await enter('a', known: false);
      expect(preferences.featureAnswer(body), FeatureAnswer.unasked);
      expect(preferences.isOn(map), isFalse);
    });

    test('a deleted account\'s answers are not set aside by the sign-out that follows', () async {
      await accountA();
      // account deletion forgets the uid while it is still signed in
      await preferences.forgetUser('a');
      await signOut();
      await enter('anonymous-2', anonymous: true);

      final stored = await SharedPreferences.getInstance();
      expect(stored.getKeys().where((key) => key.startsWith('answersOf-a-')), isEmpty);
      await launch();
      await enter('a', known: false);
      expect(preferences.featureAnswer(body), FeatureAnswer.unasked);
      expect(preferences.isOn(map), isFalse);
    });

    group('review of #964', () {
      test('signing in offline keeps what the session used in view, and offers nothing until the read lands', () async {
        await launch(stored: {});
        await enter('anonymous-1', anonymous: true);
        preferences.answerOffer(body, yes: true);

        await enter('a', known: false);
        expect(preferences.isOn(body), isTrue, reason: 'features cannot disappear because someone signed in');
        expect(preferences.isOn(Feature.programs), isTrue, reason: 'on by default, and the session never said no');
        expect(preferences.shouldOffer(rpe), isFalse, reason: 'the account may have answered');
        await launch();
        await enter('a', known: false);
        expect(preferences.isOn(body), isTrue);
        expect(preferences.isOn(Feature.programs), isTrue);
        expect(preferences.shouldOffer(rpe), isFalse);

        // the read lands: the merge runs as before
        await known(
          withFeatureRecords(const Settings(), {
            rpe: FeatureRecord(on: true, at: earlier),
            body: FeatureRecord(on: false, at: later),
            Feature.programs: FeatureRecord(on: false, at: earlier),
          }),
        );
        expect(preferences.isOn(rpe), isTrue);
        expect(preferences.isOn(body), isTrue, reason: "the session's yes over the account's no");
        expect(preferences.isOn(Feature.programs), isFalse, reason: "the account's own no, once known");
        expect(pushed()[body]?.on, isTrue);
        expect(preferences.shouldOffer(Feature.warmups), isTrue);
      });

      test("while a sign-in's account is read, nothing is offered", () async {
        await launch(stored: {});
        await enter('anonymous-1', anonymous: true);
        expect(preferences.shouldOffer(body), isTrue);
        expect(preferences.isOn(Feature.programs), isTrue);

        await enter('a', known: false);
        expect(preferences.shouldOffer(body), isFalse, reason: 'the account may have answered');
        await launch();
        await enter('a', known: false);
        expect(preferences.shouldOffer(body), isFalse);

        await known(withFeatureRecords(const Settings(), {Feature.programs: FeatureRecord(on: false, at: earlier)}));
        expect(preferences.isOn(Feature.programs), isFalse);
        expect(preferences.isOn(Feature.weeklySets), isTrue);
        expect(preferences.shouldOffer(body), isTrue);
        expect(account.saved, isEmpty);
      });

      test("where both said yes, the account's later yes wins, options included", () async {
        await launch(
          stored: {
            'feature-muscleMap': 'on',
            'feature-muscleMap-at': earlier.toIso8601String(),
            'feature-muscleMap-without': ['heatmap'],
          },
        );
        await enter('anonymous-1', anonymous: true);
        await enter('a', known: false);
        await known(
          withFeatureRecords(const Settings(), {
            map: FeatureRecord(on: true, at: later, without: const {.muscleMapFigures}),
          }),
        );

        expect(preferences.isOptionOn(.muscleMapFigures), isFalse);
        expect(preferences.isOptionOn(.muscleMapHeatmap), isTrue);
        expect(account.saved, isEmpty);
      });

      test("where both said yes, the session's later yes wins, options included", () async {
        await launch(
          stored: {
            'feature-muscleMap': 'on',
            'feature-muscleMap-at': later.toIso8601String(),
            'feature-muscleMap-without': ['heatmap'],
          },
        );
        await enter('anonymous-1', anonymous: true);
        await enter('a', known: false);
        await known(
          withFeatureRecords(const Settings(), {
            map: FeatureRecord(on: true, at: earlier, without: const {.muscleMapFigures}),
          }),
        );

        expect(preferences.isOptionOn(.muscleMapFigures), isTrue);
        expect(preferences.isOptionOn(.muscleMapHeatmap), isFalse);
        expect(pushed()[map], FeatureRecord(on: true, at: later, without: const {.muscleMapHeatmap}));
      });

      test("the session's yes wins over the account's later no, whatever the copy set aside here said", () async {
        await accountA();
        await signOut();
        await enter('anonymous-2', anonymous: true);
        preferences.setFeature(map, on: true);
        await enter('a', known: false);
        // another phone said no since, with a clock ahead of this one's
        final elsewhere = DateTime.timestamp().add(const Duration(minutes: 1));
        await known(withFeatureRecords(const Settings(), {map: FeatureRecord(on: false, at: elsewhere)}));

        expect(preferences.isOn(map), isTrue);
        expect(featureRecordsOf(account.saved.last)[map]?.on, isTrue);
      });

      test("'Erase my data' in an anonymous session starts the next one over, and a sign-up gets none of it", () async {
        await launch(stored: {});
        await enter('anonymous-1', anonymous: true);
        preferences.setFeature(map, on: true);

        await preferences.forgetUser('anonymous-1');
        await enter('anonymous-2', anonymous: true);
        expect(preferences.isOn(map), isFalse);

        await enter('anonymous-2', known: false);
        await known(const Settings());
        expect(account.saved, isEmpty);
      });

      test('two answers given at the same time settle on yes, both ways', () async {
        final untimed = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
        await launch(stored: {'feature-muscleMap': 'on'});
        await enter('a', known: false);
        await known(withFeatureRecords(const Settings(), {map: FeatureRecord(on: false, at: untimed)}));
        expect(preferences.isOn(map), isTrue);
        expect(pushed()[map]?.on, isTrue);

        await launch(stored: {'feature-muscleMap': 'off'});
        await enter('a', known: false);
        await known(withFeatureRecords(const Settings(), {map: FeatureRecord(on: true, at: untimed)}));
        expect(preferences.isOn(map), isTrue);
        expect(account.saved, isEmpty);
      });
    });

    group('signed out, anonymous again', () {
      test('starts never asked, over a relaunch too, and a later sign-up gets none of it', () async {
        await accountA();
        await signOut();
        await enter('anonymous-2', anonymous: true);

        expect(preferences.featureAnswer(body), FeatureAnswer.unasked);
        expect(preferences.shouldOffer(body), isTrue);
        expect(preferences.isOn(map), isFalse);

        await launch();
        await enter('anonymous-2', anonymous: true);
        expect(preferences.featureAnswer(body), FeatureAnswer.unasked);
        expect(preferences.isOn(map), isFalse);

        account.saved.clear();
        await enter('anonymous-2', known: false);
        await known(const Settings());
        expect(account.saved, isEmpty);
      });

      test('a default-on feature A switched off reads as on again, as it would on a new phone', () async {
        await accountA();
        preferences.setFeature(Feature.programs, on: false);
        await settle();
        await signOut();
        await enter('anonymous-2', anonymous: true);

        expect(preferences.isOn(Feature.programs), isTrue);
      });
    });

    group('a sign-in whose read of the account is slow or fails', () {
      test("pushes neither a blank nor the last account's answers while it waits", () async {
        await accountA();
        await launch();
        account.saved.clear();

        // the read never lands
        await enter('b', known: false);
        preferences.notifyListeners();
        await settle();
        expect(account.saved, isEmpty);
        expect(preferences.isOn(map), isFalse);

        await launch();
        await enter('b', known: false);
        expect(account.saved, isEmpty);
        expect(preferences.isOn(map), isFalse);

        // then it does, holding B's own
        await known(withFeatureRecords(const Settings(), {map: FeatureRecord(on: false, at: earlier)}));
        expect(preferences.featureAnswer(map), FeatureAnswer.off);
        expect(account.saved, isEmpty);
      });

      test('an answer B gives while it waits is B\'s, and goes up once the read lands', () async {
        await accountA();
        await signOut();
        await enter('anonymous-2', anonymous: true);
        account.saved.clear();
        await enter('b', known: false);

        preferences.setFeature(rpe, on: true);
        await settle();
        expect(account.saved, isEmpty);

        await known(const Settings());
        expect(pushed().keys, [rpe]);
      });
    });
  });
}

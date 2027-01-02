import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:heart_models/heart_models.dart';
import 'package:intl/date_symbol_data_local.dart' show dateTimeSymbolMap;
import 'package:intl/date_symbols.dart' show DateSymbols;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'analytics.dart';
import 'features.dart';
import 'picker_grouping.dart';
import 'plates.dart';
import 'warmups.dart';
import 'rest_defaults.dart';
import 'screen_choices.dart';

const _baseColor = 'baseColor';
const _mayCoach = 'mayCoach';
const _themeMode = 'themeMode';
const _weightUnit = 'weightUnit';
const _distanceUnit = 'distanceUnit';
const _firstWeekday = 'firstWeekday';
const _firstWeekdayOwed = 'firstWeekdayOwed';
const _collapsedFolders = 'collapsedTemplateFolders';
const _healthInviteDismissed = 'healthInviteDismissed';
const _healthAsked = 'healthAsked';
// read natively too, as `flutter.watchReadings` (android/app WatchReadings.kt)
const _watchReadings = 'watchReadings';
const _coachingSpace = 'coachingSpace';
const _coachName = 'coachName';
const _programSeen = 'programSeen';
const _programChanged = 'programChanged';
const _coachFingerprint = 'coachFingerprint';
const _pendingInvitation = 'pendingInvitation';
const _coachPauseOwed = 'coachPauseOwed';
const _recoveryKeyOffered = 'recoveryKeyOffered';
const _notificationsReminderDismissed = 'notificationsReminderDismissed';
const _installed = 'installed';
const _lockScreenWorkout = 'lockScreenWorkout';
const _feature = 'feature';
// whose answers the `feature-` keys are: a session's uid, and whether that
// session is anonymous; absent on a device from before #951
const _answersOwner = 'answersOwner';
const _answersOwnerAnonymous = 'answersOwnerAnonymous';
// the account handed the answers whose own, on the server, are not read yet
const _answersAwaiting = 'answersAwaiting';
// what the anonymous session had said when it became [_answersAwaiting], owed
// a merge with the account's own once they are read; and when that was
const _answersOwed = 'answersOwed';
const _answersOwedAt = 'answersOwedAt';
// an account's answers set aside on this device while someone else is here
const _answersOf = 'answersOf';
// accounts forgotten while their answers were still the device's: the next
// hand-over drops those answers rather than setting them aside
const _answersForgotten = 'answersForgotten';
const _whatsNewRead = 'whatsNewRead';
const _barWeight = 'barWeight';
const _platesWithout = 'platesWithout';
const _warmupScheme = 'warmupScheme';
const _defaultRest = 'defaultRest';
const _openPickerGroups = 'openPickerGroups';
const _screen = 'screen';

class Preferences with ChangeNotifier {
  /// The key under which [onboardingSeen] is stored. Public so a test can seed
  /// a device that has already been through the first launch — the app's
  /// widget tests start there far more often than on a fresh install.
  @visibleForTesting
  static const onboardingSeenKey = 'onboardingSeen';

  /// Told when a feature's answer changes: an offer answered, the Settings
  /// switch given its [FeatureSwitchSource], an offer lapsed. A switch thrown
  /// with no source is no one's answer (the watch app's first launch, a Siri
  /// shortcut used) and is not told.
  final Analytics? analytics;

  new({this.analytics});

  SharedPreferences? _prefs;
  bool _isInitialized = false;

  bool get isInitialized => _isInitialized;

  final _initialized = Completer<void>();

  /// Resolves once [init] has read the store — for the one reader that cannot
  /// act on a guess and cannot wait for a notification either: the router,
  /// deciding a first launch's opening screen. Never fails; a torn-down app
  /// simply leaves it pending.
  Future<void> get initialized => _initialized.future;

  late MeasurementUnit _weight;

  late MeasurementUnit _distance;

  MeasurementUnit get weightUnit => _weight;

  MeasurementUnit get distanceUnit => _distance;

  /// The locale's own first day, what [firstWeekday] is until the user picks
  /// one. Monday until [init] has read the locale, so it never throws.
  int _localeFirstWeekday = DateTime.monday;

  /// The day the user's week starts on, as a [DateTime] weekday (#339). Every
  /// weekly count reads it: goals, the Done page, charts, the calendar.
  ///
  /// Unset, it is the locale's first day, which is where the calendar started
  /// its weeks before there was a choice. A choice follows the account, so the
  /// API and MCP count the same weeks ([SettingsSync]); the locale's day never
  /// leaves the device.
  int get firstWeekday => _prefs?.getInt(_firstWeekday) ?? _localeFirstWeekday;

  /// The user's own choice of [firstWeekday], null while it is the locale's.
  int? get chosenFirstWeekday => _prefs?.getInt(_firstWeekday);

  /// Whether the choice here is newer than the account's: made on this device
  /// and not yet written up. [SettingsSync] writes it and [settleFirstWeekday]s.
  bool get firstWeekdayOwed => _prefs?.getBool(_firstWeekdayOwed) ?? false;

  /// Whether a Wear OS watch's readings go into Health Connect with each
  /// workout it measured (#461): null until the user has been asked — once, at
  /// the first such finish — then their answer, which the switch under the
  /// watch app in Settings changes. Per device: it rides on a Health Connect
  /// grant, which is this phone's. The phone's native side reads it before
  /// writing anything, with the app closed or not.
  bool? get watchReadings => _prefs?.getBool(_watchReadings);

  Future<bool>? setWatchReadings({required bool on}) {
    final write = _prefs?.setBool(_watchReadings, on);
    notifyListeners();
    return write;
  }

  /// Whether the app was last left in the Coaching space (#566), so it opens
  /// there again. Per device, and only a place: whether the space is there at
  /// all is Coach people's switch. Nothing draws from it, so nobody is told.
  bool get inCoachingSpace => _prefs?.getBool(_coachingSpace) ?? false;

  Future<bool>? setInCoachingSpace({required bool inside}) => _prefs?.setBool(_coachingSpace, inside);

  /// A coach's name as their invitation showed it (#553), by the connection it
  /// made: what this device calls them when their profile has no name, which
  /// a connection otherwise carries (heart-api#409). Per device.
  String? coachName(String connectionId) => _prefs?.getString('$_coachName-$connectionId');

  Future<bool>? rememberCoachName(String connectionId, String name) {
    return _prefs?.setString('$_coachName-$connectionId', name);
  }

  /// When the user last looked at what the coach changed in [programId]
  /// (#558): its band says only what came after. Per device, and null until
  /// the first look.
  DateTime? programSeen(String programId) {
    return switch (_prefs?.getString('$_programSeen-$programId')) {
      final String at => DateTime.tryParse(at),
      null => null,
    };
  }

  Future<bool>? setProgramSeen(String programId, DateTime at) {
    final write = _prefs?.setString('$_programSeen-$programId', at.toUtc().toIso8601String());
    notifyListeners();
    return write;
  }

  /// When a coach's client last changed [programId], a copy the coach sent
  /// them, as far as this device has read (#745): with [programSeen] later,
  /// the coach has looked since. Per device, and null until a change is read.
  DateTime? programChanged(String programId) {
    return switch (_prefs?.getString('$_programChanged-$programId')) {
      final String at => DateTime.tryParse(at),
      null => null,
    };
  }

  /// Keeps [at] for [programId], unless what is kept is later already.
  Future<bool>? setProgramChanged(String programId, DateTime at) {
    if (programChanged(programId) case final DateTime kept when !at.isAfter(kept)) return null;
    final write = _prefs?.setString('$_programChanged-$programId', at.toUtc().toIso8601String());
    notifyListeners();
    return write;
  }

  /// The coach's key fingerprint from their invitation link's fragment
  /// (#553), by the connection it made: what their keys are checked against
  /// once devices hold them (#555). The part of a link after `#` never
  /// reaches a server, so this device is the only place it is.
  String? coachFingerprint(String connectionId) => _prefs?.getString('$_coachFingerprint-$connectionId');

  Future<bool>? rememberCoachFingerprint(String connectionId, String fingerprint) {
    return _prefs?.setString('$_coachFingerprint-$connectionId', fingerprint);
  }

  /// An invitation link opened in a session without an account (#553): kept
  /// while the person makes one, then opened again. `token` and the link's
  /// fragment, if it had one.
  ({String token, String? fingerprint})? get pendingInvitation {
    return switch (_prefs?.getStringList(_pendingInvitation)) {
      [final String token] => (token: token, fingerprint: null),
      [final String token, final String fingerprint] => (token: token, fingerprint: fingerprint),
      _ => null,
    };
  }

  /// Your coach was turned off and some coach couldn't be paused yet (#553):
  /// tried again until every one is, so the switch never reads off while a
  /// coach still sees new workouts. Per device: it's this device's attempt.
  bool get coachPauseOwed => _prefs?.getBool(_coachPauseOwed) ?? false;

  Future<bool>? setCoachPauseOwed({required bool owed}) => _prefs?.setBool(_coachPauseOwed, owed);

  /// The one offer of a recovery key was put on screen on this device
  /// (#764): never again, whatever was answered. Not a feature's answer: the
  /// key is part of coaching's keys and has no switch.
  bool get recoveryKeyOffered => _prefs?.getBool(_recoveryKeyOffered) ?? false;

  void markRecoveryKeyOffered() => _prefs?.setBool(_recoveryKeyOffered, true);

  Future<bool>? setPendingInvitation(({String token, String? fingerprint})? invitation) {
    return switch (invitation) {
      (:final token, :final fingerprint) => _prefs?.setStringList(_pendingInvitation, [token, ?fingerprint]),
      null => _prefs?.remove(_pendingInvitation),
    };
  }

  Future<bool>? setFirstWeekday(int weekday) {
    final write = _prefs?.setInt(_firstWeekday, weekday);
    _prefs?.setBool(_firstWeekdayOwed, true);
    notifyListeners();
    return write;
  }

  /// Takes [weekday] as this device's choice: the account's, chosen elsewhere.
  /// Nothing is owed for it.
  void adoptFirstWeekday(int weekday) {
    if (chosenFirstWeekday == weekday && !firstWeekdayOwed) return;
    _prefs?.setInt(_firstWeekday, weekday);
    _prefs?.remove(_firstWeekdayOwed);
    notifyListeners();
  }

  /// The account holds this device's choice now.
  void settleFirstWeekday() => _prefs?.remove(_firstWeekdayOwed);

  /// What History opens on (#609): the last view the user switched to, on
  /// this device or another, or the list until they have.
  HistoryView get historyView {
    return HistoryView.fromValue(_prefs?.getString('$_screen-${ScreenChoice.historyView.value}')) ?? .list;
  }

  void setHistoryView(HistoryView view) {
    // what is stored, not what it reads as: a newer app's view reads as the
    // list here, and choosing the list over it is still a choice
    final stored = _prefs?.getString('$_screen-${ScreenChoice.historyView.value}');
    if (stored == view.value || (stored == null && view == .list)) return;
    _storeScreenChoice(.historyView, ScreenChoiceRecord(value: view.value, at: DateTime.timestamp()));
    notifyListeners();
  }

  /// How History's list draws a workout (#611): the last density chosen, on
  /// this device or another, or the full card until there is one.
  HistoryDensity get historyDensity {
    return HistoryDensity.fromValue(_prefs?.getString('$_screen-${ScreenChoice.historyDensity.value}')) ?? .full;
  }

  void setHistoryDensity(HistoryDensity density) {
    // what is stored, not what it reads as: a newer app's density reads as
    // full here, and choosing full over it is still a choice
    final stored = _prefs?.getString('$_screen-${ScreenChoice.historyDensity.value}');
    if (stored == density.value || (stored == null && density == .full)) return;
    _storeScreenChoice(.historyDensity, ScreenChoiceRecord(value: density.value, at: DateTime.timestamp()));
    notifyListeners();
  }

  /// How the exercise picker groups the library (#620): the last grouping
  /// chosen, on this device or another, or [PickerGrouping.none] — the flat
  /// list — until there is one. A screen choice, so it travels as History's
  /// view does.
  PickerGrouping get pickerGrouping {
    return PickerGrouping.fromString(_prefs?.getString('$_screen-${ScreenChoice.pickerGrouping.value}')) ?? .none;
  }

  void setPickerGrouping(PickerGrouping grouping) {
    // what is stored, not what it reads as: a newer app's grouping reads as
    // none here, and choosing none over it is still a choice
    final stored = _prefs?.getString('$_screen-${ScreenChoice.pickerGrouping.value}');
    if (stored == grouping.name || (stored == null && grouping == .none)) return;
    _storeScreenChoice(.pickerGrouping, ScreenChoiceRecord(value: grouping.name, at: DateTime.timestamp()));
    notifyListeners();
  }

  /// The ids ([ExerciseGroup.id]) of the picker's open groups. Groups start
  /// folded — a screen of headings is the point of grouping 300 exercises —
  /// and one opened stays open on this device. View state, kept like
  /// [isFolderCollapsed] and for the same reason; it does not sync.
  ///
  /// A listenable of its own rather than [notifyListeners]: a fold changes
  /// one list, and nothing else that watches the preferences.
  ValueListenable<Set<String>> get openPickerGroups => _openGroups;

  final _openGroups = ValueNotifier<Set<String>>(const {});

  void togglePickerGroup(String id) {
    // from what is published, not from the store: the two stay one state, and
    // a toggle before the store has loaded is replayed onto it by [init]
    _openGroups.value = .unmodifiable(_toggled(_openGroups.value, id));
    switch (_prefs) {
      case final SharedPreferences prefs:
        prefs.setStringList(_openPickerGroups, _openGroups.value.toList());
      case null:
        _pendingGroupToggles.add(id);
    }
  }

  /// Folds and unfolds made before [init] loaded the store, in order.
  final _pendingGroupToggles = <String>[];

  static Set<String> _toggled(Set<String> ids, String id) {
    final toggled = {...ids};
    if (!toggled.remove(id)) toggled.add(id);
    return toggled;
  }

  void _storeScreenChoice(ScreenChoice choice, ScreenChoiceRecord record) {
    _prefs?.setString('$_screen-${choice.value}', record.value);
    _prefs?.setString('$_screen-${choice.value}-at', record.at.toUtc().toIso8601String());
  }

  /// Every screen choice this device has made or taken, and when. What
  /// [SettingsSync] compares with the account's. A default is not a choice,
  /// and does not travel.
  Map<ScreenChoice, ScreenChoiceRecord> get screenChoices {
    return {
      for (final choice in ScreenChoice.values)
        if ((
              _prefs?.getString('$_screen-${choice.value}'),
              DateTime.tryParse(_prefs?.getString('$_screen-${choice.value}-at') ?? ''),
            )
            case (String value, DateTime at))
          choice: ScreenChoiceRecord(value: value, at: at),
    };
  }

  /// Takes [records] as this device's choices: made elsewhere, and newer.
  void adoptScreenChoices(Map<ScreenChoice, ScreenChoiceRecord> records) {
    if (records.isEmpty) return;
    for (final MapEntry(key: choice, value: record) in records.entries) {
      _storeScreenChoice(choice, record);
    }
    notifyListeners();
  }

  /// The first day of the week where [locale] lives, from the same CLDR data
  /// Flutter's calendars use: Sunday in the US and Canada, Monday in most of
  /// Europe, Saturday across much of the Middle East.
  static int localeFirstWeekday(Locale? locale) {
    if (locale == null) return DateTime.monday;
    final symbols = dateTimeSymbolMap();
    final found = symbols['${locale.languageCode}_${locale.countryCode}'] ?? symbols[locale.languageCode];
    return switch (found) {
      // intl counts from Monday as 0
      DateSymbols symbols => symbols.FIRSTDAYOFWEEK + 1,
      _ => DateTime.monday,
    };
  }

  /// Whether this is the app's first run since it was installed, recording
  /// that it has now run. True exactly once per install.
  ///
  /// Static, and deliberately not part of [init]: the one caller needs the
  /// answer before `runApp`, earlier than any provider exists. It is a
  /// preference only in the sense that this is where the store lives.
  ///
  /// The signal is the absence of a key from `shared_preferences`, which is
  /// wiped with the app container — unlike the iOS keychain, which is not, and
  /// which is the reason anyone asks. Recorded after the caller's work rather
  /// than before, so a failure is retried on the next launch instead of being
  /// marked done.
  static Future<bool> claimFirstRunAfterInstall({
    required Future<void> Function() onFirstRun,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_installed) ?? false) return false;

    await onFirstRun();
    await prefs.setBool(_installed, true);
    return true;
  }

  static Preferences of(BuildContext context) {
    return Provider.of<Preferences>(context, listen: false);
  }

  static Preferences watch(BuildContext context) {
    return Provider.of<Preferences>(context, listen: true);
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _openGroups.dispose();
    super.dispose();
  }

  Future<void> init({Locale? locale}) async {
    _prefs = await SharedPreferences.getInstance();
    // Startup kicks this off and does not await it, so the app can be torn down
    // while the shared preferences read is still in flight — notifying then
    // throws. Rare in the app, routine in a test, where it takes the whole
    // shell process down with it.
    if (_disposed) return;

    _isInitialized = true;
    _openGroups.value = .unmodifiable(
      _pendingGroupToggles.fold<Set<String>>({...?_prefs?.getStringList(_openPickerGroups)}, _toggled),
    );
    if (_pendingGroupToggles.isNotEmpty) {
      _pendingGroupToggles.clear();
      _prefs?.setStringList(_openPickerGroups, _openGroups.value.toList());
    }
    _localeFirstWeekday = localeFirstWeekday(locale);
    final unit = defaultUnit(locale?.countryCode);
    _initMeasurementUnits(
      defaultWeightUnit: unit,
      defaultDistanceUnit: unit,
    );
    // startup reads this twice (see app.dart); the second read is a no-op here
    if (!_initialized.isCompleted) _initialized.complete();
    _countLapses();
    notifyListeners();
  }

  MeasurementUnit defaultUnit(String? countryCode) {
    if (_imperialCountries.contains(countryCode)) {
      return .imperial;
    }
    return .metric;
  }

  /// Whether the server last said [userId] may coach (#918): what a cold
  /// start goes by until the server's copy of the account arrives, so a
  /// coach's Coaching tab is there from the first frame, offline too.
  bool lastMayCoach(String userId) => _prefs?.getBool('$_mayCoach-$userId') ?? false;

  Future<void> setLastMayCoach(String userId, bool may) async {
    if (lastMayCoach(userId) == may) return;
    await _prefs?.setBool('$_mayCoach-$userId', may);
  }

  Future<bool>? setBaseColor(String? userId, String? hex) {
    if (userId == null) return null;
    final key = '$_baseColor-$userId';
    if (hex == null) {
      return _prefs?.remove(key);
    }
    return _prefs?.setString(key, hex);
  }

  String? getBaseColor(String? userId) {
    if (userId == null) return null;
    return _prefs?.getString('$_baseColor-$userId');
  }

  Future<bool>? setThemeMode(ThemeMode? mode) {
    return switch (mode?.name) {
      String name => _prefs?.setString(_themeMode, name),
      null => _prefs?.remove(_themeMode),
    };
  }

  String? get themeMode {
    return _prefs?.getString(_themeMode);
  }

  void _initMeasurementUnits({
    required MeasurementUnit defaultWeightUnit,
    required MeasurementUnit defaultDistanceUnit,
  }) {
    _weight = switch (_prefs?.getString(_weightUnit)) {
      String s => MeasurementUnit.fromString(s),
      null => defaultWeightUnit,
    };

    _distance = switch (_prefs?.getString(_distanceUnit)) {
      String s => MeasurementUnit.fromString(s),
      null => defaultDistanceUnit,
    };
  }

  Future<bool>? setWeightUnit(MeasurementUnit unit) {
    _weight = unit;
    notifyListeners();
    return _prefs?.setString(_weightUnit, unit.name);
  }

  Future<bool>? setDistanceUnit(MeasurementUnit unit) {
    _distance = unit;
    notifyListeners();
    return _prefs?.setString(_distanceUnit, unit.name);
  }

  /// Which template folders the user has folded away. View state, but the kind
  /// worth remembering: a roster of folders that reopens fully expanded on
  /// every launch would need re-collapsing daily.
  bool isFolderCollapsed(String folderId) {
    return _prefs?.getStringList(_collapsedFolders)?.contains(folderId) ?? false;
  }

  Future<bool>? toggleFolderCollapsed(String folderId) {
    final write = _toggleInList(_collapsedFolders, folderId);
    notifyListeners();
    return write;
  }

  /// Adds [id] to the string list stored under [key], or takes it out when it
  /// is there, and returns the write. setStringList updates the in-memory
  /// cache synchronously, so whatever this wakes already reads the new state.
  Future<bool>? _toggleInList(String key, String id) {
    return _prefs?.setStringList(key, _toggled({...?_prefs?.getStringList(key)}, id).toList());
  }

  /// Whether the user has waved away the offer to read their health data.
  ///
  /// Local rather than in the synced `Settings`, deliberately: the whole feature
  /// is device-only, so "I don't want this here" is a fact about this phone. A
  /// second device asks again, which is correct — that phone may be the one with
  /// the watch paired to it.
  bool healthInviteDismissed(String? userId) {
    if (userId == null) return false;
    return _prefs?.getBool('$_healthInviteDismissed-$userId') ?? false;
  }

  Future<bool>? dismissHealthInvite(String? userId) {
    if (userId == null) return null;
    notifyListeners();
    return _prefs?.setBool('$_healthInviteDismissed-$userId', true);
  }

  /// Whether the user has told us to stop mentioning that notifications are off.
  ///
  /// The reminder only appears when they are off *and* a workout has just
  /// started — the moment the app begins depending on a permission it may not
  /// have. One tap turns it off for good, which is the price of being allowed
  /// to raise it at all.
  bool notificationsReminderDismissed(String? userId) {
    if (userId == null) return false;
    return _prefs?.getBool('$_notificationsReminderDismissed-$userId') ?? false;
  }

  Future<bool>? dismissNotificationsReminder(String? userId) {
    if (userId == null) return null;
    notifyListeners();
    return _prefs?.setBool('$_notificationsReminderDismissed-$userId', true);
  }

  /// Whether the OS permission sheet has ever been shown on this device.
  ///
  /// The only thing separating "we have not asked yet" from "we asked and
  /// nothing came back", because the platform will not tell us which of
  /// *declined* or *granted but empty* actually happened. It is not a permission
  /// state and must never be rendered as one.
  bool healthAsked(String? userId) {
    if (userId == null) return false;
    return _prefs?.getBool('$_healthAsked-$userId') ?? false;
  }

  Future<bool>? setHealthAsked(String? userId) {
    if (userId == null) return null;
    notifyListeners();
    return _prefs?.setBool('$_healthAsked-$userId', true);
  }

  /// Drops what this store keeps under [userId]: the theme preset, the two
  /// health flags, and the answers set aside for it ([answersFor]). Part of
  /// "Erase my data" — the uid is never read again once its session is gone,
  /// so these are orphans either way, but a wipe that says everything should
  /// mean it. The device's own keys (units, theme
  /// mode, [onboardingSeen]) are not a user's and stay.
  Future<void> forgetUser(String userId) async {
    final prefs = _prefs;
    if (prefs == null) return;
    await Future.wait([
      for (final key in [
        '$_baseColor-$userId',
        '$_mayCoach-$userId',
        '$_healthInviteDismissed-$userId',
        '$_healthAsked-$userId',
        '$_notificationsReminderDismissed-$userId',
        // the account's answers, set aside here while someone else was (#951)
        ..._answerKeys(scope: _scopeOf(userId)),
      ])
        prefs.remove(key),
      // account deletion forgets the uid while it is still signed in: the
      // sign-out after it must not set its answers aside again
      if (prefs.getString(_answersOwner) == userId && !(prefs.getBool(_answersOwnerAnonymous) ?? false))
        prefs.setStringList(_answersForgotten, {...?prefs.getStringList(_answersForgotten), userId}.toList()),
    ]);
    notifyListeners();
  }

  /// Moves what this store keeps under [from] onto [to] — the same three keys
  /// [forgetUser] drops. An anonymous session that signs into an existing
  /// account changes uid under the running app, and its theme preset and
  /// health answers are the same person's; where the account already has a
  /// value on this device, the session's — the more recent choice — wins.
  Future<void> rekeyUser(String from, String to) async {
    final prefs = _prefs;
    if (prefs == null) return;
    for (final key in [_baseColor, _healthInviteDismissed, _healthAsked, _notificationsReminderDismissed]) {
      final value = prefs.get('$key-$from');
      if (value == null) continue;
      await switch (value) {
        String s => prefs.setString('$key-$to', s),
        bool b => prefs.setBool('$key-$to', b),
        _ => Future.value(),
      };
      await prefs.remove('$key-$from');
    }
    notifyListeners();
  }

  /// Whether the first-launch onboarding has been shown on this device.
  ///
  /// A fact about the device, not a user: it is set before there is a session
  /// to key on, and it stays set through every sign-in and sign-out after —
  /// the carousel is shown once, full stop. Only meaningful once
  /// [isInitialized] (see [initialized]); before that it reads as seen, so
  /// nothing is shown on a guess.
  bool get onboardingSeen {
    return _prefs?.getBool(onboardingSeenKey) ?? !_isInitialized;
  }

  /// Whether the active workout is shown outside the app — the iOS Live
  /// Activity, Android's workout notification (#133).
  ///
  /// Off until the user turns it on: something that sits on the lock screen
  /// for an hour is a feature to choose, not a default to discover. A fact
  /// about the device rather than a user, like the theme mode and the units — it
  /// is this phone's lock screen.
  bool get lockScreenWorkout => _prefs?.getBool(_lockScreenWorkout) ?? false;

  /// The What's new notes this device has shown (#216), as `version/id`; null
  /// until anything is recorded — a fresh install, which starts caught up.
  ///
  /// A fact about the device, not the user: it is about what this install has
  /// put on screen, so it does not sync.
  Set<String>? get whatsNewRead => _prefs?.getStringList(_whatsNewRead)?.toSet();

  /// Adds [notes] to [whatsNewRead]. Silent when they were all read already.
  void markWhatsNewRead(Iterable<String> notes) {
    final read = whatsNewRead;
    final all = {...?read, ...notes};
    if (read != null && all.length == read.length) return;
    _prefs?.setStringList(_whatsNewRead, all.toList()..sort());
    notifyListeners();
  }

  set lockScreenWorkout(bool value) {
    _prefs?.setBool(_lockScreenWorkout, value);
    notifyListeners();
  }

  /// What [exercise]'s bar weighs for the plate calculator (#132): the
  /// user's choice, else the bar its equipment suggests ([Bar.defaultFor]).
  ///
  /// Device only: the account's exercise preferences have no field for it, and
  /// a bar is the gym's, which a second phone may well not share.
  BarWeight barWeightFor(Exercise exercise) {
    return BarWeight.decode(_prefs?.getString('$_barWeight-${exercise.id}')) ?? NamedBar(Bar.defaultFor(exercise));
  }

  void setBarWeight(Exercise exercise, BarWeight bar) {
    _prefs?.setString('$_barWeight-${exercise.id}', bar.encoded);
    notifyListeners();
  }

  /// The plates the calculator loads from in [unit], heaviest first: the
  /// standard set less any the user unticked. Stored as what is missing, so
  /// the full set is what an untouched install has.
  List<double> platesIn(MeasurementUnit unit) {
    final without = _prefs?.getStringList('$_platesWithout-${unit.name}') ?? const [];
    return standardPlates(unit).where((plate) => !without.contains('$plate')).toList();
  }

  void setPlate(MeasurementUnit unit, double plate, {required bool on}) {
    final key = '$_platesWithout-${unit.name}';
    final without = {...?_prefs?.getStringList(key)};
    if (on) {
      without.remove('$plate');
    } else {
      without.add('$plate');
    }
    _prefs?.setStringList(key, without.toList());
    notifyListeners();
  }

  /// The warm-up ramp (#158), lightest rung first: [defaultWarmupScheme]
  /// until the user sets their own in Settings. Kept on this device, like the
  /// units it is rounded in. A rung this build cannot read is skipped, and a
  /// ramp with none left is the default again.
  List<WarmupStep> get warmupScheme {
    final steps = [for (final each in _prefs?.getStringList(_warmupScheme) ?? const <String>[]) ?_readStep(each)];
    return switch (steps) {
      [] => defaultWarmupScheme,
      _ => steps,
    };
  }

  /// Stores [scheme] as the ramp, sorted lightest first; its invalid rungs are
  /// dropped, and an empty one, or the default itself, is the default again.
  void setWarmupScheme(Iterable<WarmupStep> scheme) {
    final steps = scheme.where(isWarmupStep).take(maxWarmupSteps).toList()
      ..sort((a, b) => a.percent.compareTo(b.percent));
    if (steps.isEmpty || listEquals(steps, defaultWarmupScheme)) {
      _prefs?.remove(_warmupScheme);
    } else {
      _prefs?.setStringList(_warmupScheme, [for (final (:percent, :reps) in steps) '${percent}x$reps']);
    }
    notifyListeners();
  }

  static WarmupStep? _readStep(String stored) {
    return switch (stored.split('x').map(int.tryParse).toList()) {
      [final int percent, final int reps] when isWarmupStep((percent: percent, reps: reps)) => (
        percent: percent,
        reps: reps,
      ),
      _ => null,
    };
  }

  /// How long a [kind] of exercise rests by default (#174), in seconds, while
  /// [Feature.defaultRest] is on: the user's own length, or the kind's own
  /// until they pick one. 0 is no rest — the duration picker's Cancel.
  ///
  /// A fact about the device, like the per-exercise timers it stands in for,
  /// which never leave it either. Kept whatever the feature's switch says.
  int defaultRest(RestKind kind) => _prefs?.getInt('$_defaultRest-${kind.value}') ?? kind.seconds;

  void setDefaultRest(RestKind kind, int seconds) {
    _prefs?.setInt('$_defaultRest-${kind.value}', seconds);
    notifyListeners();
  }

  /// What the user said about [feature]: see [FeatureAnswer].
  ///
  /// Kept on the device, where it is read, and — for an account — mirrored to
  /// the account's settings by [SettingsSync], so a second phone does not ask
  /// what the first one already heard. Only a real answer travels: an
  /// unanswered offer and the notice after a no are this device's business.
  ///
  /// A [Feature.defaultOn] feature nobody has answered for reads as on: it is
  /// never offered, and the Settings switch is the only answer it takes. Not
  /// before the answers are read, though: a user who switched it off never
  /// sees it flash in while they load. While a sign-in's account is being
  /// read ([answersAwaited]) it reads as the session left it: a feature in use
  /// never disappears because someone signed in.
  FeatureAnswer featureAnswer(Feature feature) {
    return switch (_stored(feature)) {
      .unasked || .pending when feature.defaultOn && _prefs != null => .on,
      final answer => answer,
    };
  }

  /// What the user actually said about [feature], defaults aside.
  FeatureAnswer _stored(Feature feature, {String scope = ''}) {
    return FeatureAnswer.fromString(_prefs?.getString(_featureKey(feature, scope: scope)));
  }

  /// Where [feature]'s answer is stored: the device's copy, or under [scope],
  /// an account's set aside ([answersFor]).
  static String _featureKey(Feature feature, {String scope = ''}) => '$scope$_feature-${feature.value}';

  /// Whether [feature] is on. The only question most of the app asks: off —
  /// whether declined, unanswered or never offered — is the app as it was
  /// before the feature was built.
  bool isOn(Feature feature) => featureAnswer(feature) == .on;

  /// Whether [program] is shown and run at all (#593). Programs shows every
  /// program. With it off, one a coach sent still runs under Your coach:
  /// someone who said no to Programs is never asked again, and would
  /// otherwise never see what their coach sent. Their own programs, and
  /// every way of making one, stay Programs'.
  bool programShown(Program? program) => isOn(.programs) || (program?.coachId != null && isOn(.yourCoach));

  /// Whether some program can be shown: [programShown]'s answer before the
  /// program is known.
  bool get programsReach => isOn(.programs) || isOn(.yourCoach);

  /// Whether [program]'s sessions go to the device calendar (#391): Programs'
  /// calendar, unless it was left out, for a program [programShown] allows —
  /// with Programs off, a coach's keeps the calendar Programs would give it
  /// (#593).
  bool programCalendarOn(Program program) {
    return programShown(program) && !_without(.programs).contains(FeatureOption.programsCalendar);
  }

  /// Offers already shown in this session. [FeatureAnswer.pending] outlives the
  /// session and this does not, which is what makes an unanswered offer a no
  /// from the next launch on.
  final _offeredThisSession = <Feature>{};

  /// Declined in this session: the features owed their one "you can turn this
  /// on in Settings" notice.
  final _declinedThisSession = <Feature>{};

  /// Whether the offer for [feature] should be on screen. Never while a
  /// sign-in's account is being read ([answersAwaited]): it may have answered.
  bool shouldOffer(Feature feature) {
    if (answersAwaited) return false;
    return switch (featureAnswer(feature)) {
      .unasked => true,
      .pending => _offeredThisSession.contains(feature),
      .on || .off => false,
    };
  }

  /// Records that the offer for [feature] has been put on screen, so it is
  /// never shown in another session. Silent: it is called while the offer is
  /// being built, and nothing on screen changes because of it.
  void markOffered(Feature feature) {
    if (featureAnswer(feature) != .unasked) return;
    _offeredThisSession.add(feature);
    _prefs?.setString(_featureKey(feature), FeatureAnswer.pending.name);
  }

  /// The user's answer to the offer. A no — including waving the offer away —
  /// is owed the one notice, [owesDeclineNotice].
  void answerOffer(Feature feature, {required bool yes}) {
    _offeredThisSession.remove(feature);
    if (!yes) _declinedThisSession.add(feature);
    _setFeature(feature, on: yes, source: .ask);
  }

  /// Each offer left unanswered in an earlier session: a no from this launch
  /// on ([FeatureAnswer.pending]), counted once as the no it became. The
  /// answer itself stays pending, this device's business: only a real answer
  /// travels, and a lapse must never outrank another device's.
  void _countLapses() {
    bool lapsed(Feature feature) {
      return featureAnswer(feature) == .pending &&
          !_offeredThisSession.contains(feature) &&
          !(_prefs?.getBool(_lapsedKey(feature)) ?? false);
    }

    for (final feature in Feature.values.where(lapsed)) {
      _prefs?.setBool(_lapsedKey(feature), true);
      analytics?.featureSwitched(feature: feature, on: false, source: .lapsed);
    }
  }

  String _lapsedKey(Feature feature) => '${_featureKey(feature)}-lapsed';

  /// Whether [feature] was declined in this session and its notice is still
  /// owed. Once acknowledged, or once the session ends, never again.
  bool owesDeclineNotice(Feature feature) => _declinedThisSession.contains(feature);

  void acknowledgeDeclineNotice(Feature feature) {
    if (_declinedThisSession.remove(feature)) notifyListeners();
  }

  /// The Settings switch: always live, both ways. The switch is the answer, so
  /// it retires any offer or notice still on screen. With a [source] it is
  /// someone's answer, and reported when it changed the answer.
  void setFeature(Feature feature, {required bool on, FeatureSwitchSource? source}) {
    _offeredThisSession.remove(feature);
    _declinedThisSession.remove(feature);
    _setFeature(feature, on: on, source: source);
  }

  /// Stores the answer, and reports it as [source]'s when it changed what the
  /// feature reads as: a yes over a yes, as an invitation accepted with Your
  /// coach already on, answers nothing.
  void _setFeature(Feature feature, {required bool on, FeatureSwitchSource? source}) {
    final was = featureAnswer(feature);
    _store(
      feature,
      FeatureRecord(
        on: on,
        at: DateTime.timestamp(),
        // on, it is on in full; off, the choice is kept, unused
        without: switch (on) {
          true => const {},
          false => _without(feature),
        },
      ),
    );
    if (source != null && was != featureAnswer(feature)) {
      analytics?.featureSwitched(feature: feature, on: on, source: source);
    }
    notifyListeners();
  }

  void _store(Feature feature, FeatureRecord record, {String scope = ''}) {
    final answer = switch (record.on) {
      true => FeatureAnswer.on,
      false => FeatureAnswer.off,
    };
    final key = _featureKey(feature, scope: scope);
    _prefs?.setString(key, answer.name);
    _prefs?.setString('$key-at', record.at.toUtc().toIso8601String());
    _prefs?.setStringList('$key-without', [
      for (final option in record.without) option.value,
    ]);
  }

  /// The options of [feature] the user left out (#213).
  Set<FeatureOption> _without(Feature feature, {String scope = ''}) {
    final stored = _prefs?.getStringList('${_featureKey(feature, scope: scope)}-without') ?? const [];
    return {
      for (final option in feature.options)
        if (stored.contains(option.value)) option,
    };
  }

  /// Whether [option] is shown: its feature is on, and the option was not left
  /// out. A feature turns on with every option selected.
  bool isOptionOn(FeatureOption option) => isOn(option.feature) && !_without(option.feature).contains(option);

  /// Selects or leaves out [option], live, from Settings. Leaving out the last
  /// one still selected turns the feature off, as if its switch had been
  /// flipped — and turning it back on selects them all again.
  ///
  /// A change of options is a change of answer: it travels with it, at a new
  /// time ([FeatureRecord.without]). The feature turned off by it is reported
  /// as [setFeature] reports, given a [source].
  void setOption(FeatureOption option, {required bool on, FeatureSwitchSource? source}) {
    final feature = option.feature;
    if (!isOn(feature)) return;
    final without = {..._without(feature)};
    if (on) {
      without.remove(option);
    } else {
      without.add(option);
    }
    final parts = feature.options.where((option) => !option.addOn);
    if (parts.isNotEmpty && parts.every(without.contains)) return setFeature(feature, on: false, source: source);
    _store(feature, FeatureRecord(on: true, at: DateTime.timestamp(), without: without));
    notifyListeners();
  }

  /// Every feature this device has a real answer for — on or off — and when it
  /// was given. What [SettingsSync] compares with the account's.
  ///
  /// An answer from before answers carried a time reads as the oldest there
  /// is, so any answer from another device outranks it.
  Map<Feature, FeatureRecord> get featureRecords => _records();

  Map<Feature, FeatureRecord> _records({String scope = ''}) {
    return {
      for (final feature in Feature.values)
        if (_answered(feature, scope: scope) case bool on)
          feature: FeatureRecord(
            on: on,
            at: DateTime.tryParse(_prefs?.getString('${_featureKey(feature, scope: scope)}-at') ?? '') ?? _oldest,
            without: _without(feature, scope: scope),
          ),
    };
  }

  static final _oldest = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  /// On or off, or null while there is no real answer yet — a default is not
  /// one, and does not travel.
  bool? _answered(Feature feature, {String scope = ''}) {
    return switch (_stored(feature, scope: scope)) {
      .on => true,
      .off => false,
      .unasked || .pending => null,
    };
  }

  /// Takes [records] as this device's answers — what another device said,
  /// newer than what this one holds. An offer or notice still on screen for
  /// one of them is retired: the question has been answered, elsewhere.
  void adoptFeatureRecords(Map<Feature, FeatureRecord> records) {
    if (records.isEmpty) return;
    for (final MapEntry(key: feature, value: record) in records.entries) {
      _offeredThisSession.remove(feature);
      _declinedThisSession.remove(feature);
      _store(feature, record);
    }
    notifyListeners();
  }

  /// Hands the device's answers to the session [uid] (#951). The answers are
  /// the person's, not the device's: whoever is here reads their own, and no
  /// account's ever reach another's.
  ///
  /// - **An account's, and someone else arrives:** the account's answers,
  ///   offers and notices are set aside under its uid, and the device's copy
  ///   starts over, never asked. An anonymous session after a sign-out is a
  ///   newcomer like any other; so is another anonymous session after "Erase
  ///   my data", whose answers are dropped. A forgotten account's
  ///   ([forgetUser]) are dropped too, not set aside.
  /// - **An anonymous session's, and it becomes an account** (a sign-up, or
  ///   a sign-in to one that already exists): they are the same person's. The
  ///   account's own copy, if it left one here, comes back, and the session's
  ///   answers are kept to be merged with the account's once they are read
  ///   ([settleAnswers]). Until then, yes shows where either side said it.
  /// - **A device from before #951** has no owner on record: its answers are
  ///   taken as the present session's, as they always were.
  ///
  /// Returns whether the device's copy changed hands, in which case the
  /// listeners have been told. Before [init] it does nothing.
  bool answersFor(String uid, {required bool anonymous}) {
    final prefs = _prefs;
    if (prefs == null) return false;
    final owner = prefs.getString(_answersOwner);
    final ownerAnonymous = prefs.getBool(_answersOwnerAnonymous) ?? false;
    void own() {
      prefs.setString(_answersOwner, uid);
      prefs.setBool(_answersOwnerAnonymous, anonymous);
    }

    if (owner == null) {
      own();
      return false;
    }
    if (owner == uid && ownerAnonymous == anonymous) return false;
    switch ((ownerAnonymous, anonymous)) {
      // an account's answers leave with it
      case (false, _):
        _setAside(owner);
        if (!anonymous) _claim(uid);
      // another anonymous session: "Erase my data" started over
      case (true, true):
        _dropAnswers();
      // the session became an account
      case (true, false):
        _claim(uid);
    }
    own();
    notifyListeners();
    return true;
  }

  /// Whether the account the answers were last handed to is still being
  /// read: until it is, nothing is offered, since the account may have
  /// answered. Features read as the session's answers left them, so none
  /// disappears on a sign-in; one the account switched off may show until
  /// the read lands.
  bool get answersAwaited => _prefs?.getString(_answersAwaiting) != null;

  /// [account]'s answers as the server holds them, [records], arrived: the
  /// session's answers owed a merge with them are merged ([answersFor]).
  ///
  /// Where only one side answered, that answer. Where both said yes, the
  /// later, with the options it left out; where both said no, the later too.
  /// Where they disagree, yes, so a feature in use never switches off on a
  /// sign-in: the session's yes is stamped now, so that it goes up over the
  /// account's no. An answer given here since the hand-over is newer than
  /// both, and left to the comparison that follows.
  void settleAnswers(String account, Map<Feature, FeatureRecord> records) {
    final prefs = _prefs;
    if (prefs == null || prefs.getString(_answersAwaiting) != account) return;
    final owedAt = DateTime.tryParse(prefs.getString(_answersOwedAt) ?? '') ?? _oldest;
    final here = _records();
    for (final MapEntry(key: feature, value: said) in _records(scope: _answersOwedScope).entries) {
      final mine = here[feature];
      if (mine != null && mine.at.isAfter(owedAt)) continue;
      // the account's answer: the server's, or else its own copy from this
      // device, which is what the device shows where it is not the session's
      final theirs = records[feature] ?? (mine == said ? null : mine);
      final merged = switch ((said, theirs)) {
        (_, null) => said,
        // after the account's no even where its clock ran ahead of this one's
        (FeatureRecord(on: true), FeatureRecord(on: false, :final at)) => FeatureRecord(
          on: true,
          at: [DateTime.timestamp(), at.add(const Duration(milliseconds: 1))].reduce(_later),
          without: said.without,
        ),
        (FeatureRecord(on: false), FeatureRecord(on: true) && final yes) => yes,
        (_, FeatureRecord(:final at)) when said.at.isAfter(at) => said,
        (_, final FeatureRecord later) => later,
      };
      _store(feature, merged);
    }
    _dropAnswers(scope: _answersOwedScope);
    prefs.remove(_answersOwedAt);
    prefs.remove(_answersAwaiting);
    notifyListeners();
  }

  static DateTime _later(DateTime a, DateTime b) {
    return switch (a.isAfter(b)) {
      true => a,
      false => b,
    };
  }

  static String _scopeOf(String account) => '$_answersOf-$account-';

  static const _answersOwedScope = '$_answersOwed-';

  /// Every key of the device's copy: each feature's answer, its time, its
  /// options and its lapse.
  Iterable<String> _answerKeys({String scope = ''}) {
    return _prefs?.getKeys().where((key) => key.startsWith('$scope$_feature-')).toList() ?? const [];
  }

  void _dropAnswers({String scope = ''}) {
    for (final key in _answerKeys(scope: scope)) {
      _prefs?.remove(key);
    }
    if (scope.isEmpty) {
      _offeredThisSession.clear();
      _declinedThisSession.clear();
    }
  }

  /// Moves [from]'s answer keys onto [to]'s, over what [to] holds for them.
  void _moveAnswers({required String from, required String to}) {
    final prefs = _prefs;
    if (prefs == null) return;
    for (final key in _answerKeys(scope: from)) {
      final moved = '$to${key.substring(from.length)}';
      switch (prefs.get(key)) {
        case final String value:
          prefs.setString(moved, value);
        case final bool value:
          prefs.setBool(moved, value);
        case final List<Object?> value:
          prefs.setStringList(moved, value.whereType<String>().toList());
      }
      prefs.remove(key);
    }
  }

  void _setAside(String account) {
    final scope = _scopeOf(account);
    // what was set aside before is older than what is here now
    _dropAnswers(scope: scope);
    // a merge still owed was this account's to settle, and goes with it
    _dropAnswers(scope: _answersOwedScope);
    _prefs?.remove(_answersOwedAt);
    _prefs?.remove(_answersAwaiting);
    final forgotten = _prefs?.getStringList(_answersForgotten) ?? const [];
    switch (forgotten.contains(account)) {
      case true:
        // a forgotten account's answers go with it
        _prefs?.setStringList(_answersForgotten, forgotten.where((id) => id != account).toList());
      case false:
        _moveAnswers(from: '', to: scope);
    }
    // the session's offers and notices were theirs, and leave with them
    _dropAnswers();
  }

  void _claim(String account) {
    final scope = _scopeOf(account);
    final session = _records();
    final own = _records(scope: scope);
    // the account's own copy over the session's, feature by feature: where it
    // held nothing, what the session holds (an answer, or an offer) stays
    for (final feature in Feature.values.where((feature) => _stored(feature, scope: scope) != .unasked)) {
      for (final suffix in ['', '-at', '-without']) {
        _prefs?.remove('${_featureKey(feature)}$suffix');
      }
    }
    _moveAnswers(from: scope, to: '');
    // what shows until the account is read: yes where either side said it
    for (final MapEntry(key: feature, value: said) in session.entries) {
      switch ((said, own[feature])) {
        case (FeatureRecord(on: true), FeatureRecord(on: false)) || (_, null):
          _store(feature, said);
        case _:
      }
      if (own.containsKey(feature)) {
        _offeredThisSession.remove(feature);
        _declinedThisSession.remove(feature);
      }
    }
    _dropAnswers(scope: _answersOwedScope);
    for (final MapEntry(key: feature, value: said) in session.entries) {
      _store(feature, said, scope: _answersOwedScope);
    }
    _prefs?.setString(_answersOwedAt, DateTime.timestamp().toIso8601String());
    _prefs?.setString(_answersAwaiting, account);
  }

  Future<bool>? markOnboardingSeen() {
    final write = _prefs?.setBool(onboardingSeenKey, true);
    notifyListeners();
    return write;
  }

  /// Formats [value] (stored canonically in metric) for display.
  ///
  /// Pass [unit] to honour a per-exercise override; when null the global
  /// [distanceUnit] is used.
  String distance(num value, {bool rounded = true, MeasurementUnit? unit}) {
    final v = distanceValue(value, unit: unit);
    return rounded ? v.rounded() : v.toString();
  }

  double distanceValue(num value, {MeasurementUnit? unit}) {
    return switch (unit ?? distanceUnit) {
      .imperial => value.asMiles,
      .metric => value.toDouble(),
    };
  }

  /// A short distance — a carry, a sled push — for display. Stored in
  /// kilometres like every distance, shown in metres or yards: a 40 m walk is
  /// `0.04 km`, which no one would type or read.
  ///
  /// Pass [unit] to honour a per-exercise override; when null the global
  /// [distanceUnit] is used.
  String shortDistance(num km, {MeasurementUnit? unit}) {
    return shortDistanceValue(km, unit: unit).rounded();
  }

  double shortDistanceValue(num km, {MeasurementUnit? unit}) {
    return switch (unit ?? distanceUnit) {
      .imperial => km * 1000 / _metresPerYard,
      .metric => km * 1000.0,
    };
  }

  /// The inverse of [shortDistanceValue]: metres or yards as typed, in the
  /// kilometres the model stores.
  double shortDistanceStored(num shown, {MeasurementUnit? unit}) {
    return switch (unit ?? distanceUnit) {
      .imperial => shown * _metresPerYard / 1000,
      .metric => shown / 1000,
    };
  }

  /// Formats [value] (stored canonically in metric) for display.
  ///
  /// Pass [unit] to honour a per-exercise override; when null the global
  /// [weightUnit] is used.
  String weight(num value, {bool rounded = true, MeasurementUnit? unit}) {
    final v = weightValue(value, unit: unit);
    return rounded ? v.rounded() : v.toString();
  }

  double weightValue(num value, {MeasurementUnit? unit}) {
    return switch (unit ?? weightUnit) {
      .imperial => value.asPounds,
      .metric => value.toDouble(),
    };
  }
}

const _metresPerYard = 0.9144;

const _imperialCountries = {
  'US', // USA
  'LR', // Liberia
  'MM', // Myanmar
};

extension on num {
  /// Up to one decimal place, with a trailing `.0` stripped (the single
  /// rounding convention used everywhere weights/distances are shown).
  String rounded() {
    if (this % 1 == 0) return toInt().toString();
    return toStringAsFixed(1).replaceAll(RegExp(r'\.?0+$'), '');
  }
}

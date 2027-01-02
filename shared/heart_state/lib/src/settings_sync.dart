import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:heart_models/heart_models.dart';

import 'features.dart';
import 'preferences.dart';
import 'screen_choices.dart';

/// What [SettingsSync] needs of the session: who is signed in, whether that is
/// an account at all, and a way to write its settings. [Auth] is the one the
/// app has.
abstract interface class SettingsAccount implements Listenable {
  User? get user;

  bool get isAnonymous;

  /// Whether [user]'s settings are the server's copy: until it arrives they
  /// are only what the device knew of the session, and every answer here
  /// would read as newer than an account that seems to hold none.
  bool get settingsKnown;

  /// Writes the account's settings; returns what the account then holds, or
  /// null when there is no account to write to.
  Future<Settings?> saveSettings(Settings settings);
}

/// Keeps a signed-in account's settings the same on every device it is used
/// on: the opt-in answers (#138), the week's first day (#339) and the screen
/// choices (#609, #620), which travel the way the answers do.
///
/// The device's [Preferences] stay the store the app reads; the account's
/// [Settings] carry a copy. For the answers that is `extra.features` (see
/// [featureRecordsOf]): each answer carries when it was given, and whenever
/// either side changes — the account arriving at sign-in, or an answer given
/// here — the later answer wins on both: an older one here is replaced, an
/// older one there is written over. Nothing is ever deleted, on either side.
///
/// The first day carries no time. A choice made here is owed until the
/// account holds it ([Preferences.firstWeekdayOwed]); while nothing is owed,
/// the account's day is the one this device follows, so a change made on
/// another phone arrives here. Only a real choice travels: the locale's day
/// stays on the device, and an account with no day leaves this one as it is.
///
/// An anonymous session has no account to follow, so its answers and its day
/// stay on the device until it becomes one — at which point they go up: the
/// day as the newer side, the answers merged with the account's, yes winning
/// where the two disagree (#951, [Preferences.answersFor]). The device's
/// answers belong to whoever is here: another account's never reach this one.
class SettingsSync {
  final Preferences _preferences;
  final SettingsAccount _auth;
  final void Function(dynamic error, {dynamic stacktrace})? onError;

  new({
    required this._preferences,
    required this._auth,
    this.onError,
  }) {
    _preferences.addListener(_reconcile);
    _auth.addListener(_reconcile);
    _reconcile();
  }

  void dispose() {
    _preferences.removeListener(_reconcile);
    _auth.removeListener(_reconcile);
  }

  /// A write is out; another change meanwhile is picked up when it lands.
  bool _busy = false;
  bool _again = false;

  void _reconcile() {
    // whoever is here reads their own answers, before anything compares them
    // with an account's: changing hands notifies, which lands back here
    if (_answersChangedHands()) return;
    if (_busy) {
      _again = true;
      return;
    }
    unawaited(_run());
  }

  /// Hands the device's answers to the session (#951, see
  /// [Preferences.answersFor]): at once, not once the account is read, so
  /// that nothing of the last person's shows or is sent while the read is out.
  /// No session — the moment between a sign-out and the anonymous one minted
  /// next, or a launch before Firebase has said — hands them to nobody.
  bool _answersChangedHands() {
    if (!_preferences.isInitialized) return false;
    return switch (_auth.user) {
      final User user => _preferences.answersFor(user.id, anonymous: _auth.isAnonymous),
      null => false,
    };
  }

  /// Whether [one] answer wins over [other]: the later one, and where two
  /// were given at the same time (two untimed answers, both the oldest there
  /// is), yes.
  static bool _outranks(FeatureRecord one, FeatureRecord other) {
    return one.at.isAfter(other.at) || (one.at == other.at && one.on && !other.on);
  }

  Future<void> _run() async {
    final user = _auth.user;
    // before the store is read there is nothing to compare, and adopting into
    // it would write nowhere and notify straight back here
    if (user == null || _auth.isAnonymous || !_preferences.isInitialized) return;
    // compared against the server's copy only: before it arrives, any answer
    // here is "newer" than none and would be written for nothing
    if (!_auth.settingsKnown) return;

    _busy = true;
    try {
      final remote = featureRecordsOf(user.settings);
      // a sign-in's session answers, merged with the account's now they are in
      _preferences.settleAnswers(user.id, remote);
      final local = _preferences.featureRecords;

      final newerThere = {
        for (final MapEntry(key: feature, value: theirs) in remote.entries)
          if (local[feature] case final mine when mine == null || _outranks(theirs, mine)) feature: theirs,
      };
      final newerHere = {
        for (final MapEntry(key: feature, value: mine) in local.entries)
          if (remote[feature] case final theirs when theirs == null || _outranks(mine, theirs)) feature: mine,
      };

      final remoteChoices = screenChoicesOf(user.settings);
      final localChoices = _preferences.screenChoices;
      final choicesThere = {
        for (final MapEntry(key: choice, value: theirs) in remoteChoices.entries)
          if (localChoices[choice] case final mine when mine == null || theirs.at.isAfter(mine.at)) choice: theirs,
      };
      final choicesHere = {
        for (final MapEntry(key: choice, value: mine) in localChoices.entries)
          if (remoteChoices[choice] case final theirs when theirs == null || mine.at.isAfter(theirs.at)) choice: mine,
      };

      final mine = _preferences.chosenFirstWeekday;
      final theirs = user.settings.firstWeekday;
      final owed = _preferences.firstWeekdayOwed && mine != null;

      // adopting notifies, which lands back here — as a no-op, since the two
      // sides then agree on everything adopted
      _preferences.adoptFeatureRecords(newerThere);
      _preferences.adoptScreenChoices(choicesThere);
      if (!owed && theirs != null && theirs != mine) {
        _preferences.adoptFirstWeekday(theirs);
      }

      final writesDay = owed && theirs != mine;
      if (newerHere.isNotEmpty || choicesHere.isNotEmpty || writesDay) {
        var settings = user.settings;
        if (newerHere.isNotEmpty) settings = withFeatureRecords(settings, newerHere);
        if (choicesHere.isNotEmpty) settings = withScreenChoices(settings, choicesHere);
        if (writesDay) settings = settings.copyWith(firstWeekday: mine);
        final saved = await _auth.saveSettings(settings);
        // a choice made while the write was out is still owed
        if (saved != null && owed && _preferences.chosenFirstWeekday == mine) {
          _preferences.settleFirstWeekday();
        }
      } else if (owed) {
        _preferences.settleFirstWeekday();
      }
    } catch (error, stacktrace) {
      // the device keeps its answer; the next change or sign-in tries again
      onError?.call(error, stacktrace: stacktrace);
    } finally {
      _busy = false;
      if (_again) {
        _again = false;
        _reconcile();
      }
    }
  }
}

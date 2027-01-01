import 'package:flutter/foundation.dart';
import 'package:heart_models/heart_models.dart';

/// A feature the user opts into (#138, `docs/opt-in.md`).
///
/// Everything the app shipped as of 1.9.0 is core and is not listed here.
/// Anything after it is, unless its ticket says why it is core. [value] is the
/// storage key and never changes once shipped: renaming it would read as "never
/// asked" and ask again.
enum Feature {
  /// Sets per muscle group on the body map, on the profile (#136).
  muscleMap('muscleMap'),

  /// The workout on Apple Watch (#175). The one feature whose ask is not an
  /// in-app offer: opening Heart on the watch for the first time is the yes
  /// (`docs/opt-in.md`, *Precedent*).
  watchApp('watchApp'),

  /// How hard each set was, rated from a bar over the number pad (#234).
  /// Stored and synced whatever the answer; the switch shows it.
  rpe('rpe'),

  /// Keeps the screen awake during a workout (#170). Settings-only:
  /// an offer at workout start would interrupt the user.
  keepAwake('keepAwake'),

  /// A stopwatch for timed sets (#171): ▶ on an undone timed set counts it,
  /// and Done logs the time. Settings-only, like keep-awake.
  setStopwatch('setStopwatch'),

  /// Stops the workout's clock and starts it again, and offers a workout left
  /// running to finish at its last set (#134). Settings-only, with a What's new
  /// link. Pauses are stored and synced whatever the answer; off, only the
  /// controls go.
  pauseWorkout('pauseWorkout'),

  /// The app driven from outside it (#261, #284): Siri, the Shortcuts app and
  /// launcher shortcuts start and finish workouts over `heart://app/…` links.
  /// Like the watch, the ask is not an in-app offer: the first command that
  /// arrives is the yes (`docs/opt-in.md`, *Precedent*). Off, such a link is
  /// one the app has no screen for.
  shortcuts('shortcuts'),

  /// Templates on a schedule, with targets that grow as you do (#340). On by
  /// default ([defaultOn]): too large a feature to hide behind an ask, so the
  /// in-context offer (#345) never shows and the switch in Settings is the
  /// only answer. The programs the account holds sync and stay whole whatever
  /// the answer (#346).
  programs('programs', defaultOn: true),

  /// The Previous column of a workout started from a template, or a program's
  /// session, reads the last time that template was run rather than the last
  /// time anywhere (#172). Settings-only, like keep-awake: the switch is the
  /// choice. Reads only what the workouts already carry.
  previousInTemplate('previousInTemplate'),

  /// "Not today" (#312) on any day, not only a program's: one tap on the
  /// Workout tab sets the day aside, with an optional reason, and from
  /// outside the app the same tap in the widget, the launcher and the
  /// Shortcuts app (#445). Asked once, on the Workout tab, the first time a
  /// program's session goes undone past its day: the moment it would have
  /// had something to say, and never a standing nag on that tab. A program's
  /// own "Not today" is Programs', and stays with it. Skips sync whatever the
  /// answer; off, the button, the ways in from outside and the plain days in
  /// History go.
  notToday('notToday'),

  /// Which plates go on each side of the bar for a set's weight (#132), from a
  /// bar over the keyboard while a barbell or machine weight is being typed.
  /// Asked once there, the first time such a weight is. The bar each exercise
  /// takes and the plates the gym has stay on the device whatever the answer.
  plateCalculator('plateCalculator'),

  /// Warm-up sets worked out from an exercise's first working set (#158): a
  /// ramp of percentages of its weight, rounded to what can be loaded. Asked
  /// once, on the workout sheet, the first time a barbell or machine exercise
  /// has a working weight and no warm-ups yet. What it adds are ordinary
  /// warm-up sets, kept whatever the answer; off, only the offer, the menu
  /// row and the ramp in Settings go.
  warmups('warmups'),

  /// A rest after every set, for exercises without a timer of their own
  /// (#174): one length per `RestKind`, each editable in Settings › Rest
  /// timers. A per-exercise timer always wins, and so does a program's planned
  /// rest. Offered once, under the exercise whose set was just ticked with no
  /// rest to start. The lengths are this device's, like the timers they stand
  /// in for; off, they are kept, unused.
  defaultRest('defaultRest'),

  /// What a month and a year of training added up to (#154, #155), and the
  /// cards that share them (#166): workouts, time, sets, volume, the muscles
  /// and patterns trained, the records set. Computed on the device from what
  /// is already logged and never stored, so off costs nothing and on rebuilds
  /// it all. Never a health value, on screen or on a card.
  recaps('recaps'),

  /// Your own training as text for an AI assistant of your choice (#259): a
  /// workout, a period or one exercise's history, out through the clipboard
  /// or the share sheet. Offered once, as an item in a History workout's menu
  /// for the session it is first seen in: nothing interrupts, and only a user
  /// who reaches for it is asked. Device only, and never a health value.
  copyForAi('copyForAi'),

  /// A quiet note the moment a ticked working set beats a previous best
  /// (#160), named by the same fold the Done page and the record pills read.
  /// Asked once, in context: the first time a ticked set would have been a
  /// record, the offer sits under that set. Computes nothing it stores; off,
  /// nothing is read.
  ///
  /// Also the switch for live goal notes (#625): the tick that reaches a goal's
  /// rung says so in the same note, with a burst of confetti. The one offer
  /// also sits under a set that would have reached a goal; nothing for
  /// someone without one.
  liveRecords('liveRecords'),

  /// Suspicious entries (#428, heart-api#42): the sets and durations the
  /// server found odd, marked where the app shows them, each kept or
  /// discarded by the user. Asked once, the first time the server has one
  /// pending. Off, nothing is marked and a discarded entry counts again;
  /// the anomalies and the decisions stay stored and synced either way.
  entryReview('entryReview'),

  /// Sets and sessions a week by movement pattern or muscle group, the
  /// profile card (#341). Shipped as core and made a choice after the first
  /// feedback from experienced lifters (#526): on by default ([defaultOn]),
  /// so it is never asked about and the Settings switch is the answer. Reads
  /// only what the workouts carry; goals on a pattern count the same sets
  /// either way.
  weeklySets('weeklySets', defaultOn: true),

  /// The example templates under the user's own on the Workout tab, and in
  /// the shortcuts that name templates. Shipped as core and made a choice
  /// after the first feedback from experienced lifters (#528): on by default
  /// ([defaultOn]), never asked about. Off is the UI only: the samples are
  /// still fetched and kept, and a template copied from one is the user's own
  /// either way.
  sampleTemplates('sampleTemplates', defaultOn: true),

  /// The Exercises tab in the navigation bar (#608), the first of the home
  /// screens a user can leave out. Core since 1.9.0, so on by default
  /// ([defaultOn]) and never asked about: a switch to hide a surface, not an
  /// ask to add one. Off, the bar has one tab fewer and reflows as if it had
  /// never been there; the library is still the workout's picker, an
  /// exercise's page opens over the screen it was asked from, and the
  /// catalog and the user's own exercises are untouched.
  exercisesTab('exercisesTab', defaultOn: true),

  /// Logging a workout that already happened (#530): when it was, then what
  /// was done, saved straight to History like any finished workout. No live
  /// session, so no clock, rest timers, lock screen or watch. Offered once,
  /// at the one moment that marks a lifter who logs after the fact: tapping an
  /// empty past day in History's calendar (#618). Yes goes straight on to
  /// logging that day; no leaves the tap doing nothing. Off, the ways in are
  /// gone; a workout logged this way is an ordinary workout and stays.
  pastWorkouts('pastWorkouts'),

  /// Coaching from the coach's side (#168, #566): a space of its own with
  /// clients, messages, the programs sent to them, and the coach's own page,
  /// behind one Coaching button on Profile. Settings-only, with no ask, and in
  /// the beta its switch shows only for an account holding the `coach`
  /// entitlement. Off, the button and the space are gone; the connections and
  /// everything sent through them stay on the server.
  coachPeople('coachPeople'),

  /// Coaching from the student's side (#168, #566): asked when an invitation
  /// arrives (#553), and in Settings only once asked. The server turns it on
  /// when an invitation is accepted, under this key, so the key is the
  /// server's too. Off pauses the connection: the coach stops seeing new
  /// workouts, and only the student resumes it.
  yourCoach('yourCoach'),

  /// A set of an exercise done one side at a time, marked as done on the left
  /// or the right alone (#624): its volume then counts that side once. What
  /// was lifted, never why. Offered as a row in the set's number popup on such
  /// an exercise, for the session it is first seen in; picking it is the ask.
  /// A set's sides are stored, synced, counted and marked by the set's number
  /// whatever the answer (`docs/opt-in.md`, the stated exception: the app's
  /// totals must agree with the server's); off, the row that picks them goes.
  setSides('setSides'),

  /// A workout planned for a day to come (#871): written on a future day of
  /// History's calendar, from a template or from nothing, and offered on the
  /// Workout tab when its day comes. Asked once, the first time a future day
  /// is tapped: the one moment that says someone plans ahead. A plan is no
  /// workout and counts in nothing until it is started. The plans are kept
  /// whatever the answer; off, future days do nothing, as before, and the
  /// Workout tab has no card.
  dayPlans('dayPlans'),

  /// Body numbers (#910): a weight, measurements, a day's food and the
  /// calories spent, logged by hand or started from Apple Health or Health
  /// Connect, charted, with goals on them, and sent to a coach as check-ins
  /// on the coach's schedule. Its own feature, not coaching's: anyone may log
  /// them, and each check-in sent is the consent for what reaches the coach.
  /// End to end encrypted; the server stores what it can't open. Asked once,
  /// in context, on Profile: once Apple Health or Health Connect holds a
  /// weighing, or once a coach's check-in schedule arrives (`docs/opt-in.md`
  /// says why, and what is open). Off, the card, the page and the check-ins
  /// are gone, and nothing of Body loads or sends: the entries stay on the
  /// device and the server as they were, what is owed stays owed, all inert
  /// until it is on again.
  body('body');

  final String value;

  /// On until the user turns it off in Settings, rather than off until they
  /// say yes: the exception to the ask-once rule (`docs/opt-in.md`,
  /// *Default on*). Never asked about; an explicit off stays off.
  final bool defaultOn;

  new(this.value, {this.defaultOn = false});

  /// The parts of this feature the user can leave out ([FeatureOption]); none
  /// for most.
  Iterable<FeatureOption> get options => FeatureOption.values.where((option) => option.feature == this);
}

/// A part of a [Feature] the user can leave out (#213), chosen under the
/// feature's switch in Settings while it is on.
///
/// Never asked about: turning the feature on is the yes, and it turns on in
/// full — every option selected. Leaving all of a feature's options out is
/// turning the feature off. [value] is the storage key, unique within its
/// feature, and never changes once shipped.
enum FeatureOption {
  /// The body figures, shaded by sets per muscle group.
  muscleMapFigures(.muscleMap, 'figures'),

  /// The list of sets per muscle group.
  muscleMapBreakdown(.muscleMap, 'breakdown'),

  /// Sets per muscle group week by week.
  muscleMapHeatmap(.muscleMap, 'heatmap'),

  /// The body figures for a single finished workout, on its page in History
  /// and on the done screen (#223).
  muscleMapWorkout(.muscleMap, 'workout'),

  /// The body figures for a template, the sets it plans: in its editor and
  /// before starting it (#263).
  muscleMapTemplate(.muscleMap, 'template'),

  /// A program's sessions in the device's own calendar, Google's included
  /// (#391): the way in, on a program's page. Selected with the rest of
  /// Programs, and nothing happens until the user sets a program up there —
  /// which is when the OS asks for the calendar, never when Programs turns
  /// on. Device only: which calendar and which events stay on the phone.
  programsCalendar(.programs, 'calendar', addOn: true);

  final Feature feature;
  final String value;

  /// Something the feature adds rather than a part of it: leaving every
  /// add-on out leaves the feature itself on. Leaving every *part* out is
  /// turning the feature off.
  final bool addOn;

  new(this.feature, this.value, {this.addOn = false});
}

/// What the user said about a [Feature].
///
/// Three answers rather than a bool, because "said no" and "never asked" have
/// to stay apart: only the second may ever be asked.
enum FeatureAnswer {
  /// Never offered. The feature is off, and the one ask is still to come.
  unasked,

  /// Offered and not answered. Off, and never asked again: leaving the offer
  /// unanswered counts as no. The offer stays up for the rest of the session
  /// it was first shown in, so a user who looks away and back can still take
  /// it.
  pending,
  on,
  off,
  ;

  static FeatureAnswer fromString(String? v) {
    return switch (v) {
      'pending' => pending,
      'on' => on,
      'off' => off,
      _ => unasked,
    };
  }
}

/// A real answer about a feature, on or off, and when it was given — the unit
/// that travels between devices. The time is what settles two devices that
/// disagree: the later answer wins.
///
/// [without] is the options left out (#213). It travels with the answer, and
/// changing it is a new answer, at a new time. Off, it is kept as it was —
/// stored, unused — and turning the feature on clears it.
final class FeatureRecord {
  final bool on;
  final DateTime at;
  final Set<FeatureOption> without;

  const new({required this.on, required this.at, this.without = const {}});

  /// By value: the options are a set, which records would compare by identity.
  @override
  bool operator ==(Object other) {
    return other is FeatureRecord && other.on == on && other.at == at && setEquals(other.without, without);
  }

  @override
  int get hashCode => Object.hash(on, at, Object.hashAllUnordered(without));

  @override
  String toString() => 'FeatureRecord(on: $on, at: $at, without: $without)';
}

/// Where the answers live in the account's [Settings]: `extra.features`, one
/// entry per [Feature.value] —
/// `{"muscleMap": {"on": true, "at": "…", "without": ["heatmap"]}}`.
const _settingsKey = 'features';

/// The answers [settings] carries. Lenient: an entry this app cannot read —
/// malformed, or a feature from a newer version — is skipped, never a throw.
Map<Feature, FeatureRecord> featureRecordsOf(Settings settings) {
  final stored = switch (settings.extra[_settingsKey]) {
    Map stored => stored,
    _ => const {},
  };
  return {
    for (final feature in Feature.values)
      if (stored[feature.value] case {'on': bool on, 'at': String at} && final entry)
        if (DateTime.tryParse(at) case DateTime at)
          feature: FeatureRecord(
            on: on,
            at: at,
            without: switch (entry['without']) {
              List without => {
                for (final option in feature.options)
                  if (without.contains(option.value)) option,
              },
              _ => const {},
            },
          ),
  };
}

/// [settings] with [records] written into it. Every other entry is kept as it
/// was, including features this version does not know: a newer app's answers
/// have to pass through an older one untouched.
Settings withFeatureRecords(Settings settings, Map<Feature, FeatureRecord> records) {
  final stored = switch (settings.extra[_settingsKey]) {
    Map stored => stored,
    _ => const {},
  };
  return settings.copyWith(
    extra: {
      ...settings.extra,
      _settingsKey: {
        ...stored,
        for (final MapEntry(key: feature, value: FeatureRecord(:on, :at, :without)) in records.entries)
          feature.value: {
            // an entry's other keys, and options this version does not know,
            // are a newer app's and pass through
            if (stored[feature.value] case Map entry) ...entry,
            'on': on,
            'at': at.toUtc().toIso8601String(),
            'without': [
              ...without.map((option) => option.value),
              if (stored[feature.value] case {'without': List theirs})
                ...theirs.where((value) => !feature.options.any((option) => option.value == value)),
            ],
          },
      },
    },
  );
}

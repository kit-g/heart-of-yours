// Accessibility guideline sweep. See docs/a11y.md for how to read and extend
// this matrix.
//
// Each entry pumps a real screen through the app harness and checks one of
// Flutter's built-in accessibility guidelines against it. Entries that pass
// are enabled; entries that don't yet are skipped with a reason so the debt
// stays enumerable instead of silently missing. Do not delete a failing
// entry — flip its `skip` to null once the underlying issue is fixed.
//
// The sweep is over a thousand tests, far longer than any other file, and a
// file runs on one worker. So it is not a test file itself: `a11y_<n>_test.dart`
// each run every [_shards]th test of it, and the runner spreads them out.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:heart/core/theme/state.dart';
import 'package:heart/core/theme/tokens.dart';
import 'package:heart/presentation/widgets/header_actions.dart';
import 'package:heart/presentation/routes/settings/settings.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart/presentation/widgets/recovery_key.dart';
import 'package:heart/presentation/widgets/workout/workout_detail.dart';
import 'package:heart_api/heart_api.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_models/heart_models.dart' as models show Page;
import 'package:heart_state/heart_state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mockito/mockito.dart';

import 'mocks.mocks.dart';
import 'support/file_picker.dart';
import 'support/harness.dart';
import 'support/sam_phone.dart';

/// LoginPage's Apple button probes availability via this channel, unawaited,
/// as a plugin side effect of the widget tree — not an app-code call this
/// suite drives directly. Unmocked, the eventual MissingPluginException
/// surfaces as an unhandled error attributed to whichever test happens to be
/// running when the platform channel gets around to rejecting it.
const _signInWithAppleChannel = MethodChannel('com.aboutyou.dart_packages.sign_in_with_apple');

/// The same kind of side effect, on the way to LoginPage: flutter_cache_manager
/// (behind CachedNetworkImage) asks for the temporary directory once per
/// isolate and keeps the answer. Unmocked, whether its rejection fails a test
/// depends on which test asks first, so on how the sweep is split into files.
const _pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

/// A screen the matrix sweeps. Each maps to a path through the real app —
/// see [_pumpTo] — rather than a page pumped in isolation, so the check sees
/// the same chrome (app bar, nav) the guideline actually has to pass on.
enum _Screen {
  onboarding,
  login,
  signUp,
  recovery,
  profile,
  muscleMapOffer,
  muscleMap,
  weeklyLens,
  weeklyBalance,
  trainingCharts,
  newChartDialog,
  noAccountDialog,
  workout,
  programs,
  programPage,
  growthPicker,
  newProgram,
  programWorkout,
  replaceScopeDialog,
  programLibrary,
  libraryProgram,
  libraryStartDays,
  goEasy,
  exerciseNoteEditor,
  workoutNote,
  pausedWorkout,
  finishAtLastSet,
  setTypeMenu,
  setTargetDialog,
  templateMuscles,
  rpePicker,
  setSidesMenu,
  setStopwatch,
  platesOffer,
  plateCalculator,
  history,
  historyNotToday,
  pastWorkoutTimes,
  pastWorkoutEditor,
  entryReviewOffer,
  entryReview,
  skipPage,
  notTodaySheet,
  notTodayOffer,
  calendar,
  calendarMonth,
  calendarDay,
  calendarTemplates,
  calendarWorkouts,
  pastWorkoutsOffer,
  historyFilterMenu,
  historyFilterTemplates,
  historyFiltered,
  historyCompact,
  historyActionsMenu,
  exercises,
  exercisesGrouped,
  settings,
  settingsPhone,
  anonymousSettings,
  accountManagement,
  newExerciseDialog,
  addExercisesPicker,
  archivedExercisesDialog,
  moveHistoryDialog,
  eraseDataDialog,
  importData,
  importRpeOffer,
  exportData,
  apiTokens,
  coachingClients,
  coachingActivity,
  coachingClient,
  coachingFormerClient,
  coachingReview,
  coachingClientCopy,
  coachingMessages,
  coachingThread,
  coachingThreadDevices,
  coachingNotes,
  coachingPrograms,
  coachingProgram,
  coachingSendDialog,
  coachingSessionButtons,
  coachingSessionTemplates,
  coachingMe,
  coachingInviteDialog,
  // a client's check-ins on the coach's side (#910)
  coachingCheckInEditor,
  coachingOwnFieldDialog,
  coachingCheckInAll,
  coachingCheckInDetail,
  invitation,
  newApiToken,
  apiTokenRevealed,
  revokeApiTokenDialog,
  whatsNew,
  restTimers,
  pushSettings,
  yourDevices,
  yourDevicesPhone,
  recoveryKeyNew,
  recoveryKeyEntry,
  recoveryKeyOffer,
  features,
  people,
  recaps,
  recapsPhone,
  monthlyReport,
  body,
  upsyncRunning,
  upsyncFailed,
  upsyncDone,
  backfillRunning,
  backfillFailed,
  workoutDone,
  programDone,
}

/// The exercise the rest-timers screen resolves one of its timers to.
/// A live token and a revoked one, so both sections of the tokens page render.
final _liveToken = ApiToken(
  id: 'tok-live',
  name: 'My sheet',
  purpose: .spreadsheet,
  // also reads a coach's clients, so the row's mark is swept (#654)
  scopes: const ['read', 'read:coaching'],
  hint: '-hbo',
  createdAt: DateTime.utc(2026, 10, 5),
  expiresAt: DateTime.utc(2027, 10, 5),
);

final _pastToken = ApiToken(
  id: 'tok-past',
  name: 'Old script',
  hint: '2ruU',
  createdAt: DateTime.utc(2026, 9, 1),
  revokedAt: DateTime.utc(2026, 10, 1),
);

final _bench = Exercise(name: 'Bench Press', category: .barbell, target: .chest);

final _squat = Exercise(name: 'Squat', category: .barbell, target: .legs);

/// A folder of two templates and a program running on them (#345, #347,
/// #348): enough for the offer, the band, the program page and the
/// new-program screen.
final _split = TemplateFolder(id: 'f1', name: 'Split');

Template _session(String id, int order, String name, {String? programId}) {
  final draft = Template.empty(id: id, order: order, folder: _split)
    ..name = name
    ..add(_bench);
  return Template.fromJson({...draft.toMap(), 'programId': ?programId});
}

/// Heart's ready-made programs (#352): three programs of the real file,
/// rendered by heart-api and trimmed.
final _library = File('shared/heart_state/test/fixtures/programs.json').readAsStringSync();
final _goEasy = File('shared/heart_state/test/fixtures/go_easy.json').readAsStringSync();

/// The catalog exercises [_library] names, by their library keys.
List<Exercise> _libraryCatalog() {
  final keys = RegExp(r'"key": "([a-z0-9-]+)"|"([a-z0-9]+(?:-[a-z0-9]+)+)"')
      .allMatches(_library)
      .map((match) => match.group(1) ?? match.group(2)!)
      .toSet();
  return [
    for (final key in keys)
      Exercise.fromJson({
        'id': 'id-$key',
        'key': key,
        'own': false,
        'name': key,
        'category': 'Barbell',
        'target': 'Chest',
        'archived': false,
        'validated': false,
      }),
  ];
}

final _program = Program(
  id: 'p1',
  name: 'Split',
  perWeek: 3,
  weeks: 8,
  sessions: const ['t1', 't2'],
  createdAt: DateTime.utc(2026, 10, 1),
);

/// A program a coach sent while [_program] runs (#557): it waits on the
/// Workout tab to be started.
final _sent = Program.fromJson({
  ...Program(
    id: 'c1',
    name: 'Strength block',
    perWeek: 2,
    weeks: 4,
    sessions: const ['t3'],
    createdAt: DateTime.utc(2026, 11, 10),
  ).toMap(),
  'coachId': 'coach-muffin',
  'coachName': 'Muffin',
  'waitingSince': '2026-11-10T12:00:00.000Z',
});

/// The session the workout-done screen celebrates.
final _done = Workout(name: 'Records')
  ..add(_bench)
  ..add(_squat);

/// A finished workout the server has not confirmed — what the upsync replays.
Workout _unsynced() {
  final bench = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
  final workout = Workout(name: 'Monday');
  workout.add(bench).add(ExerciseSet(bench, weight: 60, reps: 5)..isCompleted = true);
  workout.finish(DateTime.timestamp());
  return workout;
}

/// One guideline check. [textContrastLight] and [textContrastDark] both run
/// [textContrastGuideline]; which token set it sees is the preset and mode
/// the test switches to before asserting — contrast entries sweep every
/// [Preset], since each preset carries its own hand-tuned values.
enum _Guideline { labeledTapTarget, textContrastLight, textContrastDark, androidTapTarget, iosTapTarget }

extension on _Guideline {
  AccessibilityGuideline get rule => switch (this) {
    _Guideline.labeledTapTarget => labeledTapTargetGuideline,
    _Guideline.textContrastLight || _Guideline.textContrastDark => textContrastGuideline,
    _Guideline.androidTapTarget => androidTapTargetGuideline,
    _Guideline.iosTapTarget => iOSTapTargetGuideline,
  };

  bool get isDark => this == _Guideline.textContrastDark;
}

/// The screen × guideline matrix. `skip` carries a reason (file:line and the
/// constraint that blocks a fix) rather than `true`/`false`, so `flutter
/// test`'s output says *why* a combination is still debt.
final _matrix = <(_Screen, _Guideline, String?)>[
  // The first-launch carousel (lib/presentation/routes/onboarding/page.dart),
  // on its last screen: Skip, the page dots and both ways out.
  (_Screen.onboarding, _Guideline.labeledTapTarget, null),
  (_Screen.onboarding, _Guideline.textContrastLight, null),
  (_Screen.onboarding, _Guideline.textContrastDark, null),
  (_Screen.onboarding, _Guideline.androidTapTarget, null),
  (_Screen.onboarding, _Guideline.iosTapTarget, null),

  // Login: untouched by this ticket's remediation pass — every control
  // already carries a visible text label, so the guidelines it can pass,
  // pass without changes.
  (_Screen.login, _Guideline.labeledTapTarget, null),
  (_Screen.login, _Guideline.textContrastLight, null),
  (_Screen.login, _Guideline.textContrastDark, null),
  (
    _Screen.login,
    _Guideline.androidTapTarget,
    'Google/Apple sign-in buttons are sized by the platform SDK widgets, below 48x48 — visual-density change, out of scope',
  ),
  (
    _Screen.login,
    _Guideline.iosTapTarget,
    'Google/Apple sign-in buttons are sized by the platform SDK widgets, below 44x44 — visual-density change, out of scope',
  ),

  // Sign-up (lib/presentation/routes/login/sign_up.dart), reached from
  // login's own "Sign up" link — plain text fields and buttons, no
  // platform-SDK widgets.
  (_Screen.signUp, _Guideline.labeledTapTarget, null),
  (_Screen.signUp, _Guideline.textContrastLight, null),
  (_Screen.signUp, _Guideline.textContrastDark, null),
  (
    _Screen.signUp,
    _Guideline.androidTapTarget,
    'the "Log in" link is sized to its text (117.5x42), below 48x48 — visual-density change, out of scope',
  ),
  (
    _Screen.signUp,
    _Guideline.iosTapTarget,
    'the "Log in" link is sized to its text (117.5x42), below 44x44 — visual-density change, out of scope',
  ),

  // Password recovery (lib/presentation/routes/login/recovery.dart), reached
  // from login's "Forgot password?" link.
  (_Screen.recovery, _Guideline.labeledTapTarget, null),
  (_Screen.recovery, _Guideline.textContrastLight, null),
  (_Screen.recovery, _Guideline.textContrastDark, null),
  (_Screen.recovery, _Guideline.androidTapTarget, null),
  (_Screen.recovery, _Guideline.iosTapTarget, null),

  (_Screen.profile, _Guideline.labeledTapTarget, null),
  (_Screen.profile, _Guideline.textContrastLight, null),
  (_Screen.profile, _Guideline.textContrastDark, null),
  (
    _Screen.profile,
    _Guideline.androidTapTarget,
    'bottom nav bar items are below 48x48 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),
  (
    _Screen.profile,
    _Guideline.iosTapTarget,
    'bottom nav bar items are below 44x44 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),

  // The muscle map (#136) on the profile: the one-time offer, and the card
  // once it is on (lib/presentation/routes/profile/muscle_map.dart). Same
  // page, so the same bottom nav stands behind both tap-target skips.
  (_Screen.muscleMapOffer, _Guideline.labeledTapTarget, null),
  (_Screen.muscleMapOffer, _Guideline.textContrastLight, null),
  (_Screen.muscleMapOffer, _Guideline.textContrastDark, null),
  (
    _Screen.muscleMapOffer,
    _Guideline.androidTapTarget,
    'bottom nav bar items, and the offer\'s two buttons at the house 32pt (primaryButtonMinHeight, lib/presentation/widgets/buttons.dart), are below 48x48 — visual-density change, out of scope',
  ),
  (
    _Screen.muscleMapOffer,
    _Guideline.iosTapTarget,
    'bottom nav bar items, and the offer\'s two buttons at the house 32pt (primaryButtonMinHeight, lib/presentation/widgets/buttons.dart), are below 44x44 — visual-density change, out of scope',
  ),
  (_Screen.muscleMap, _Guideline.labeledTapTarget, null),
  (_Screen.muscleMap, _Guideline.textContrastLight, null),
  (_Screen.muscleMap, _Guideline.textContrastDark, null),
  (
    _Screen.muscleMap,
    _Guideline.androidTapTarget,
    'bottom nav bar items, and the card\'s 7/30-day SettingSwitcher (lib/presentation/widgets/setting_picker.dart, 28pt as in Settings), are below 48x48 — visual-density change, out of scope',
  ),
  (
    _Screen.muscleMap,
    _Guideline.iosTapTarget,
    'bottom nav bar items, and the card\'s 7/30-day SettingSwitcher (lib/presentation/widgets/setting_picker.dart, 28pt as in Settings), are below 44x44 — visual-density change, out of scope',
  ),

  // The weekly sets card (#341) on the profile, folded past its first lines
  // (lib/presentation/routes/profile/weekly_lens.dart).
  (_Screen.weeklyLens, _Guideline.labeledTapTarget, null),
  (_Screen.weeklyLens, _Guideline.textContrastLight, null),
  (_Screen.weeklyLens, _Guideline.textContrastDark, null),
  (
    _Screen.weeklyLens,
    _Guideline.androidTapTarget,
    'bottom nav bar items, and the card\'s Patterns/Muscles SettingSwitcher (lib/presentation/routes/profile/weekly_lens.dart:118, 28pt as in Settings), are below 48x48 — visual-density change, out of scope',
  ),
  (
    _Screen.weeklyLens,
    _Guideline.iosTapTarget,
    'bottom nav bar items, and the card\'s Patterns/Muscles SettingSwitcher (lib/presentation/routes/profile/weekly_lens.dart:118, 28pt as in Settings), are below 44x44 — visual-density change, out of scope',
  ),

  // The weekly sets card's balance pairs (#342): one drawn, one with too
  // little behind it (lib/presentation/routes/profile/weekly_lens.dart).
  (_Screen.weeklyBalance, _Guideline.labeledTapTarget, null),
  (_Screen.weeklyBalance, _Guideline.textContrastLight, null),
  (_Screen.weeklyBalance, _Guideline.textContrastDark, null),
  (
    _Screen.weeklyBalance,
    _Guideline.androidTapTarget,
    'bottom nav bar items, and the card\'s Patterns/Muscles/Balance SettingSwitcher (lib/presentation/routes/profile/weekly_lens.dart:118, 28pt as in Settings), are below 48x48 — visual-density change, out of scope',
  ),
  (
    _Screen.weeklyBalance,
    _Guideline.iosTapTarget,
    'bottom nav bar items, and the card\'s Patterns/Muscles/Balance SettingSwitcher (lib/presentation/routes/profile/weekly_lens.dart:118, 28pt as in Settings), are below 44x44 — visual-density change, out of scope',
  ),

  // The dashboard's training-wide charts (#137): a volume chart with its
  // period menu, and a days-trained heatmap
  // (lib/presentation/routes/profile/dashboard.dart).
  (_Screen.trainingCharts, _Guideline.labeledTapTarget, null),
  (_Screen.trainingCharts, _Guideline.textContrastLight, null),
  (_Screen.trainingCharts, _Guideline.textContrastDark, null),
  (
    _Screen.trainingCharts,
    _Guideline.androidTapTarget,
    'bottom nav bar items, and the cards\' 20pt title-bar buttons (close, and the period menu; lib/presentation/routes/profile/dashboard.dart _CardHeader, as on every dashboard chart) are below 48x48 — visual-density change, out of scope',
  ),
  (
    _Screen.trainingCharts,
    _Guideline.iosTapTarget,
    'bottom nav bar items, and the cards\' 20pt title-bar buttons (close, and the period menu; lib/presentation/routes/profile/dashboard.dart _CardHeader, as on every dashboard chart) are below 44x44 — visual-density change, out of scope',
  ),

  // The New chart dialog over the profile, one training chart already added
  // and so greyed (lib/presentation/routes/profile/page.dart, _showNewChartDialog).
  (_Screen.newChartDialog, _Guideline.labeledTapTarget, null),
  (_Screen.newChartDialog, _Guideline.textContrastLight, null),
  (_Screen.newChartDialog, _Guideline.textContrastDark, null),
  (_Screen.newChartDialog, _Guideline.androidTapTarget, null),
  (_Screen.newChartDialog, _Guideline.iosTapTarget, null),

  // The no-account dialog over the profile of an anonymous session
  // (lib/presentation/routes/profile/page.dart, _showNoAccountDialog).
  (_Screen.noAccountDialog, _Guideline.labeledTapTarget, null),
  (_Screen.noAccountDialog, _Guideline.textContrastLight, null),
  (_Screen.noAccountDialog, _Guideline.textContrastDark, null),
  (
    _Screen.noAccountDialog,
    _Guideline.androidTapTarget,
    'the two PrimaryButton.wide actions are 32pt tall by design (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
  ),
  (
    _Screen.noAccountDialog,
    _Guideline.iosTapTarget,
    'the two PrimaryButton.wide actions are 32pt tall by design (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
  ),

  (_Screen.workout, _Guideline.labeledTapTarget, null),
  // Programs on the Workout tab (#345, #347, #348): the band, the program
  // page and the new-program screen
  // (lib/presentation/routes/workout/{programs,program_page,program_form}.dart).
  for (final screen in [
    _Screen.programs,
    _Screen.programPage,
    _Screen.newProgram,
    _Screen.programLibrary,
    _Screen.libraryProgram,
    _Screen.libraryStartDays,
    _Screen.goEasy,
  ]) ...[
    (screen, _Guideline.labeledTapTarget, null),
    (screen, _Guideline.textContrastLight, null),
    (screen, _Guideline.textContrastDark, null),
  ],
  for (final guideline in [_Guideline.androidTapTarget, _Guideline.iosTapTarget]) ...[
    (_Screen.programLibrary, guideline, null),
    (_Screen.goEasy, guideline, null),
    // the days to start a library program on (F16): seven 44pt day toggles
    // and its two actions
    (
      _Screen.libraryStartDays,
      guideline,
      'Skip is a dialog TextButton (lib/presentation/routes/workout/program_library.dart:658) and Start a PrimaryButton.shrunk at the house 32pt (program_library.dart:666, lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
    ),
    (
      _Screen.libraryProgram,
      guideline,
      'Start program is PrimaryButton.wide (lib/presentation/routes/workout/program_library.dart:745) at the house 32pt (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight), and a claim with several sources keeps a link each (program_library.dart:1115), a line of small text — visual-density change, out of scope',
    ),
    (
      _Screen.programs,
      guideline,
      'the Workout tab\'s own header buttons (36pt, lib/presentation/routes/workout/templates.dart:101), the band\'s Not today (40pt TextButton, lib/presentation/routes/workout/programs.dart:432) and its Start (programs.dart:441) at the house 32pt, and a waiting coach program\'s Start (40pt FilledButton, lib/presentation/routes/workout/program_sent.dart) (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
    ),
    (
      _Screen.programPage,
      guideline,
      'the steers are PrimaryButton.shrunk (lib/presentation/routes/workout/program_page.dart:411, :417, :426, :437) at the house 32pt (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
    ),
    (
      _Screen.newProgram,
      guideline,
      'Start program is PrimaryButton.wide (lib/presentation/routes/workout/program_form.dart:212) at the house 32pt (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
    ),
  ],
  // A program's session on the sheet (#349): the plan's line under each
  // exercise, a supplemental set's mark, and a lighter week's note
  // (lib/presentation/widgets/workout/plan.dart).
  (_Screen.programWorkout, _Guideline.labeledTapTarget, null),
  (_Screen.programWorkout, _Guideline.textContrastLight, null),
  (_Screen.programWorkout, _Guideline.textContrastDark, null),
  (
    _Screen.programWorkout,
    _Guideline.androidTapTarget,
    'the set-row weight/reps buttons and the set number share the 32pt row height (lib/presentation/widgets/workout/set_item.dart:345, set_type.dart:106, _fixedButtonHeight in utils.dart:13) — visual-density change, out of scope',
  ),
  (
    _Screen.programWorkout,
    _Guideline.iosTapTarget,
    'the set-row weight/reps buttons and the set number share the 32pt row height (lib/presentation/widgets/workout/set_item.dart:345, set_type.dart:106, _fixedButtonHeight in utils.dart:13) — visual-density change, out of scope',
  ),
  // After a replace in a program's workout (#354): whether it reaches the
  // program (lib/presentation/widgets/workout/utils.dart, askReplaceInProgram).
  (_Screen.replaceScopeDialog, _Guideline.labeledTapTarget, null),
  (_Screen.replaceScopeDialog, _Guideline.textContrastLight, null),
  (_Screen.replaceScopeDialog, _Guideline.textContrastDark, null),
  (
    _Screen.replaceScopeDialog,
    _Guideline.androidTapTarget,
    'dialog actions use the shared 32pt button height (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight), below 48pt',
  ),
  (
    _Screen.replaceScopeDialog,
    _Guideline.iosTapTarget,
    'dialog actions use the shared 32pt button height (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight), below 44pt',
  ),
  // A program session's Done page (#351): what it moved, with its Keep
  // (lib/presentation/routes/done/program.dart).
  (_Screen.programDone, _Guideline.labeledTapTarget, null),
  (_Screen.programDone, _Guideline.textContrastLight, null),
  (_Screen.programDone, _Guideline.textContrastDark, null),
  (_Screen.programDone, _Guideline.androidTapTarget, null),
  (_Screen.programDone, _Guideline.iosTapTarget, null),
  (_Screen.setStopwatch, _Guideline.labeledTapTarget, null),
  (_Screen.setStopwatch, _Guideline.textContrastLight, null),
  (_Screen.setStopwatch, _Guideline.textContrastDark, null),
  (_Screen.setStopwatch, _Guideline.androidTapTarget, null),
  (_Screen.setStopwatch, _Guideline.iosTapTarget, null),
  // The plate calculator (#132): its one offer over the keyboard while a
  // barbell weight is typed, and the sheet it opens once on.
  (_Screen.platesOffer, _Guideline.labeledTapTarget, null),
  (_Screen.platesOffer, _Guideline.textContrastLight, null),
  (_Screen.platesOffer, _Guideline.textContrastDark, null),
  (
    _Screen.platesOffer,
    _Guideline.androidTapTarget,
    'the offer\'s two buttons at the house 32pt (primaryButtonMinHeight, lib/presentation/widgets/buttons.dart) and, behind it, the set-row fields, exercise header and workout bar\'s buttons are below 48x48 (as for workoutNote) — visual-density change, out of scope',
  ),
  (
    _Screen.platesOffer,
    _Guideline.iosTapTarget,
    'the offer\'s two buttons at the house 32pt (primaryButtonMinHeight, lib/presentation/widgets/buttons.dart) and, behind it, the set-row fields, exercise header and workout bar\'s buttons are below 44x44 (as for workoutNote) — visual-density change, out of scope',
  ),
  (_Screen.plateCalculator, _Guideline.labeledTapTarget, null),
  (_Screen.plateCalculator, _Guideline.textContrastLight, null),
  (_Screen.plateCalculator, _Guideline.textContrastDark, null),
  (_Screen.plateCalculator, _Guideline.androidTapTarget, null),
  (_Screen.plateCalculator, _Guideline.iosTapTarget, null),
  (_Screen.exerciseNoteEditor, _Guideline.labeledTapTarget, null),
  (_Screen.exerciseNoteEditor, _Guideline.textContrastLight, null),
  (_Screen.exerciseNoteEditor, _Guideline.textContrastDark, null),
  (
    _Screen.exerciseNoteEditor,
    _Guideline.androidTapTarget,
    'dialog actions use the shared 32pt button height (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight), below 48pt',
  ),
  (
    _Screen.exerciseNoteEditor,
    _Guideline.iosTapTarget,
    'dialog actions use the shared 32pt button height (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight), below 44pt',
  ),
  // An active workout carrying its own note under the title (#235); the
  // editor it opens is the exercise note's (exerciseNoteEditor).
  (_Screen.workoutNote, _Guideline.labeledTapTarget, null),
  (_Screen.workoutNote, _Guideline.textContrastLight, null),
  (_Screen.workoutNote, _Guideline.textContrastDark, null),
  (
    _Screen.workoutNote,
    _Guideline.androidTapTarget,
    'the set-row buttons, the exercise header and the workout bar\'s buttons are below 48x48 — visual-density change, out of scope; the note passes',
  ),
  (
    _Screen.workoutNote,
    _Guideline.iosTapTarget,
    'the set-row buttons, the exercise header and the workout bar\'s buttons are below 44x44 — visual-density change, out of scope; the note passes',
  ),
  // A paused workout (#134): Resume beside the stopped clock
  // (lib/presentation/widgets/workout/workout_detail.dart).
  (_Screen.pausedWorkout, _Guideline.labeledTapTarget, null),
  (_Screen.pausedWorkout, _Guideline.textContrastLight, null),
  (_Screen.pausedWorkout, _Guideline.textContrastDark, null),
  (
    _Screen.pausedWorkout,
    _Guideline.androidTapTarget,
    'the set-row buttons, the exercise header and the workout bar\'s buttons, Resume among them, are below 48x48 — the bar\'s density, out of scope',
  ),
  (
    _Screen.pausedWorkout,
    _Guideline.iosTapTarget,
    'the set-row buttons, the exercise header and the workout bar\'s buttons, Resume among them, are below 44x44 — the bar\'s density, out of scope',
  ),
  // The idle reminder's offer to finish at the last set, over the workout
  // (lib/presentation/widgets/workout/utils.dart, showFinishAtLastSetDialog).
  (_Screen.finishAtLastSet, _Guideline.labeledTapTarget, null),
  (_Screen.finishAtLastSet, _Guideline.textContrastLight, null),
  (_Screen.finishAtLastSet, _Guideline.textContrastDark, null),
  (
    _Screen.finishAtLastSet,
    _Guideline.androidTapTarget,
    'the two PrimaryButton.wide actions are 32pt tall by design (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
  ),
  (
    _Screen.finishAtLastSet,
    _Guideline.iosTapTarget,
    'the two PrimaryButton.wide actions are 32pt tall by design (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
  ),
  // The set type menu over a workout whose first set is a warm-up, with one
  // type's explanation open (lib/presentation/widgets/workout/set_type.dart).
  (_Screen.setTypeMenu, _Guideline.labeledTapTarget, null),
  (
    _Screen.setTypeMenu,
    _Guideline.textContrastLight,
    'ember\'s "Add exercises" button under the exercise reads 2.6:1 (lib/presentation/widgets/workout/workout_detail.dart); every other preset passes',
  ),
  (_Screen.setTypeMenu, _Guideline.textContrastDark, null),
  // The set-number popup with its ratings, the scale unfolded, the first set
  // rated (lib/presentation/widgets/workout/rpe.dart).
  (_Screen.rpePicker, _Guideline.labeledTapTarget, null),
  (_Screen.rpePicker, _Guideline.textContrastLight, null),
  (_Screen.rpePicker, _Guideline.textContrastDark, null),
  (
    _Screen.rpePicker,
    _Guideline.androidTapTarget,
    'the workout behind the popup keeps its 32pt rows (lib/presentation/widgets/workout/set_item.dart), the help buttons are compact (set_type.dart, rpe.dart), and the ratings are 44 tall, Apple\'s floor, under Android\'s 48 (rpe.dart) — density chosen, out of scope',
  ),
  (
    _Screen.rpePicker,
    _Guideline.iosTapTarget,
    'the workout behind the popup keeps its 32pt rows (lib/presentation/widgets/workout/set_item.dart), and the help buttons are compact (set_type.dart, rpe.dart) — visual-density change, out of scope; the ratings are 44 tall, Apple\'s floor',
  ),
  // The set-number popup on an exercise done one side at a time, the first
  // set marked left only, with the sides choice under the types (#624,
  // lib/presentation/widgets/workout/sides.dart).
  (_Screen.setSidesMenu, _Guideline.labeledTapTarget, null),
  (_Screen.setSidesMenu, _Guideline.textContrastLight, null),
  (_Screen.setSidesMenu, _Guideline.textContrastDark, null),
  (
    _Screen.setSidesMenu,
    _Guideline.androidTapTarget,
    'the workout behind the popup keeps its 32pt rows (lib/presentation/widgets/workout/set_item.dart), the menu\'s help buttons are compact (set_type.dart), and the sides are the app\'s segmented control, 28pt tall (lib/presentation/widgets/setting_picker.dart) — visual-density change, out of scope',
  ),
  (
    _Screen.setSidesMenu,
    _Guideline.iosTapTarget,
    'the workout behind the popup keeps its 32pt rows (lib/presentation/widgets/workout/set_item.dart), the menu\'s help buttons are compact (set_type.dart), and the sides are the app\'s segmented control, 28pt tall (lib/presentation/widgets/setting_picker.dart) — visual-density change, out of scope',
  ),
  (
    _Screen.setTypeMenu,
    _Guideline.androidTapTarget,
    'the set number and the set-row buttons share the 32pt row height (lib/presentation/widgets/workout/set_item.dart), and the menu\'s help buttons are compact (set_type.dart) — visual-density change, out of scope',
  ),
  (
    _Screen.setTypeMenu,
    _Guideline.iosTapTarget,
    'the set number and the set-row buttons share the 32pt row height (lib/presentation/widgets/workout/set_item.dart), and the menu\'s help buttons are compact (set_type.dart) — visual-density change, out of scope',
  ),
  // How an exercise of a program grows (#765): the rule picker over the
  // program's page, the effort rule picked with its weeks unfolded
  // (lib/presentation/widgets/workout/growth_picker.dart).
  (_Screen.growthPicker, _Guideline.labeledTapTarget, null),
  (_Screen.growthPicker, _Guideline.textContrastLight, null),
  (_Screen.growthPicker, _Guideline.textContrastDark, null),
  (_Screen.growthPicker, _Guideline.androidTapTarget, null),
  (_Screen.growthPicker, _Guideline.iosTapTarget, null),
  // A template set's target dialog over the template's editor, the reps
  // aimed at 6 to 10 (lib/presentation/widgets/workout/target.dart).
  (_Screen.setTargetDialog, _Guideline.labeledTapTarget, null),
  (_Screen.setTargetDialog, _Guideline.textContrastLight, null),
  (_Screen.setTargetDialog, _Guideline.textContrastDark, null),
  (
    _Screen.setTargetDialog,
    _Guideline.androidTapTarget,
    'No target and Save are 32pt tall, the dialog actions\' density across the app (lib/presentation/widgets/workout/target.dart:221, :225; lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
  ),
  (
    _Screen.setTargetDialog,
    _Guideline.iosTapTarget,
    'No target and Save are 32pt tall, the dialog actions\' density across the app (lib/presentation/widgets/workout/target.dart:221, :225; lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
  ),
  // A template's editor with the muscle map on and its plan unfolded into the
  // figures (#263, lib/presentation/widgets/muscle_figures.dart).
  (_Screen.templateMuscles, _Guideline.labeledTapTarget, null),
  (_Screen.templateMuscles, _Guideline.textContrastLight, null),
  (_Screen.templateMuscles, _Guideline.textContrastDark, null),
  (
    _Screen.templateMuscles,
    _Guideline.androidTapTarget,
    'the editor\'s own density, not the muscle map: Add exercises at the house 32pt (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight), the exercise-name links, the column headers and the set rows at 24pt (lib/presentation/widgets/workout/workout_detail.dart, set_item.dart) — visual-density change, out of scope',
  ),
  (
    _Screen.templateMuscles,
    _Guideline.iosTapTarget,
    'the editor\'s own density, not the muscle map: Add exercises at the house 32pt (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight), the exercise-name links, the column headers and the set rows at 24pt (lib/presentation/widgets/workout/workout_detail.dart, set_item.dart) — visual-density change, out of scope',
  ),
  (_Screen.workout, _Guideline.textContrastLight, null),
  (_Screen.workout, _Guideline.textContrastDark, null),
  (
    _Screen.workout,
    _Guideline.androidTapTarget,
    'bottom nav bar items and the set-row weight/reps buttons are below 48x48 — visual-density change, out of scope',
  ),
  (
    _Screen.workout,
    _Guideline.iosTapTarget,
    'bottom nav bar items and the set-row weight/reps buttons are below 44x44 — visual-density change, out of scope',
  ),

  (_Screen.calendar, _Guideline.labeledTapTarget, null),
  (_Screen.calendar, _Guideline.textContrastLight, null),
  (_Screen.calendar, _Guideline.textContrastDark, null),
  (_Screen.calendar, _Guideline.androidTapTarget, null),
  (_Screen.calendar, _Guideline.iosTapTarget, null),
  (_Screen.calendarMonth, _Guideline.labeledTapTarget, null),
  (_Screen.calendarMonth, _Guideline.textContrastLight, null),
  (_Screen.calendarMonth, _Guideline.textContrastDark, null),
  (_Screen.calendarMonth, _Guideline.androidTapTarget, null),
  (_Screen.calendarMonth, _Guideline.iosTapTarget, null),

  // a day of two workouts (#619): its count, and the list of them it opens
  (_Screen.calendarDay, _Guideline.labeledTapTarget, null),
  (_Screen.calendarDay, _Guideline.textContrastLight, null),
  (_Screen.calendarDay, _Guideline.textContrastDark, null),
  (_Screen.calendarDay, _Guideline.androidTapTarget, null),
  (_Screen.calendarDay, _Guideline.iosTapTarget, null),

  // the lists a day's workout is made from (#737): templates, past workouts
  (_Screen.calendarTemplates, _Guideline.labeledTapTarget, null),
  (_Screen.calendarTemplates, _Guideline.textContrastLight, null),
  (_Screen.calendarTemplates, _Guideline.textContrastDark, null),
  (_Screen.calendarTemplates, _Guideline.androidTapTarget, null),
  (_Screen.calendarTemplates, _Guideline.iosTapTarget, null),
  (_Screen.calendarWorkouts, _Guideline.labeledTapTarget, null),
  (_Screen.calendarWorkouts, _Guideline.textContrastLight, null),
  (_Screen.calendarWorkouts, _Guideline.textContrastDark, null),
  (_Screen.calendarWorkouts, _Guideline.androidTapTarget, null),
  (_Screen.calendarWorkouts, _Guideline.iosTapTarget, null),

  // the one ask for Past workouts (#618), on the first tap of an empty past
  // day in the calendar
  (_Screen.pastWorkoutsOffer, _Guideline.labeledTapTarget, null),
  (_Screen.pastWorkoutsOffer, _Guideline.textContrastLight, null),
  (_Screen.pastWorkoutsOffer, _Guideline.textContrastDark, null),
  (
    _Screen.pastWorkoutsOffer,
    _Guideline.androidTapTarget,
    'the offer\'s two buttons at the house 32pt (primaryButtonMinHeight, lib/presentation/widgets/buttons.dart), as in every FeatureOffer, are below 48x48 — visual-density change, out of scope',
  ),
  (
    _Screen.pastWorkoutsOffer,
    _Guideline.iosTapTarget,
    'the offer\'s two buttons at the house 32pt (primaryButtonMinHeight, lib/presentation/widgets/buttons.dart), as in every FeatureOffer, are below 44x44 — visual-density change, out of scope',
  ),

  // the muscle-group filter (#610): its menu of groups, and History under a
  // filter that matches nothing — the chips, and the way out
  (_Screen.historyFilterMenu, _Guideline.labeledTapTarget, null),
  (_Screen.historyFilterMenu, _Guideline.textContrastLight, null),
  (_Screen.historyFilterMenu, _Guideline.textContrastDark, null),
  (_Screen.historyFilterMenu, _Guideline.androidTapTarget, null),
  (_Screen.historyFilterMenu, _Guideline.iosTapTarget, null),
  (_Screen.historyFilterTemplates, _Guideline.labeledTapTarget, null),
  (_Screen.historyFilterTemplates, _Guideline.textContrastLight, null),
  (_Screen.historyFilterTemplates, _Guideline.textContrastDark, null),
  (_Screen.historyFilterTemplates, _Guideline.androidTapTarget, null),
  (_Screen.historyFilterTemplates, _Guideline.iosTapTarget, null),
  (_Screen.historyFiltered, _Guideline.labeledTapTarget, null),
  (_Screen.historyFiltered, _Guideline.textContrastLight, null),
  (_Screen.historyFiltered, _Guideline.textContrastDark, null),
  (_Screen.historyFiltered, _Guideline.androidTapTarget, null),
  (_Screen.historyFiltered, _Guideline.iosTapTarget, null),

  // History's header on a narrow phone with the features that add an action
  // on: the ones that do not fit, as lines of the menu at its end (#826,
  // lib/presentation/widgets/header_actions.dart).
  (_Screen.historyActionsMenu, _Guideline.labeledTapTarget, null),
  (_Screen.historyActionsMenu, _Guideline.textContrastLight, null),
  (_Screen.historyActionsMenu, _Guideline.textContrastDark, null),
  (_Screen.historyActionsMenu, _Guideline.androidTapTarget, null),
  (_Screen.historyActionsMenu, _Guideline.iosTapTarget, null),

  // History's compact cards (#611)
  (_Screen.historyCompact, _Guideline.labeledTapTarget, null),
  (_Screen.historyCompact, _Guideline.textContrastLight, null),
  (_Screen.historyCompact, _Guideline.textContrastDark, null),
  (
    _Screen.historyCompact,
    _Guideline.androidTapTarget,
    'the card\'s ⋯ menu at 36x36 (VisualDensity -3, lib/presentation/routes/history/workout_item.dart:323), as on the full card, and the bottom nav bar items are below 48x48 — visual-density change, out of scope',
  ),
  (
    _Screen.historyCompact,
    _Guideline.iosTapTarget,
    'the card\'s ⋯ menu at 36x36 (VisualDensity -3, lib/presentation/routes/history/workout_item.dart:323), as on the full card, and the bottom nav bar items are below 44x44 — visual-density change, out of scope',
  ),

  (_Screen.history, _Guideline.labeledTapTarget, null),
  (_Screen.history, _Guideline.textContrastLight, null),
  (_Screen.history, _Guideline.textContrastDark, null),
  (
    _Screen.history,
    _Guideline.androidTapTarget,
    'bottom nav bar items are below 48x48 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),
  (
    _Screen.history,
    _Guideline.iosTapTarget,
    'bottom nav bar items are below 44x44 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),

  // A workout logged after the fact (#530): History with its way in, the
  // times asked first (lib/presentation/widgets/workout/adjust_times_dialog.dart),
  // then History's editor on the new workout with a set filled in
  // (lib/presentation/routes/history/workout_editor.dart).
  (_Screen.pastWorkoutTimes, _Guideline.labeledTapTarget, null),
  (_Screen.pastWorkoutTimes, _Guideline.textContrastLight, null),
  (_Screen.pastWorkoutTimes, _Guideline.textContrastDark, null),
  (
    _Screen.pastWorkoutTimes,
    _Guideline.androidTapTarget,
    'Next is PrimaryButton.shrunk at the house 32pt (lib/presentation/widgets/workout/adjust_times_dialog.dart:259; lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight), as Save is when History edits a workout\'s times — visual-density change, out of scope',
  ),
  (
    _Screen.pastWorkoutTimes,
    _Guideline.iosTapTarget,
    'Next is PrimaryButton.shrunk at the house 32pt (lib/presentation/widgets/workout/adjust_times_dialog.dart:259; lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight), as Save is when History edits a workout\'s times — visual-density change, out of scope',
  ),
  (_Screen.pastWorkoutEditor, _Guideline.labeledTapTarget, null),
  (_Screen.pastWorkoutEditor, _Guideline.textContrastLight, null),
  (_Screen.pastWorkoutEditor, _Guideline.textContrastDark, null),
  (
    _Screen.pastWorkoutEditor,
    _Guideline.androidTapTarget,
    'the editor\'s own density: Save and the options button at the house 32pt (lib/presentation/routes/history/workout_editor.dart; lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight), Add exercises at 32pt, the column headers and the set rows at 24pt (lib/presentation/widgets/workout/workout_detail.dart, set_item.dart) — visual-density change, out of scope',
  ),
  (
    _Screen.pastWorkoutEditor,
    _Guideline.iosTapTarget,
    'the editor\'s own density: Save and the options button at the house 32pt (lib/presentation/routes/history/workout_editor.dart; lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight), Add exercises at 32pt, the column headers and the set rows at 24pt (lib/presentation/widgets/workout/workout_detail.dart, set_item.dart) — visual-density change, out of scope',
  ),

  // A day set aside with "Not today" among the workouts (#312,
  // lib/presentation/routes/history/skip_item.dart).
  (_Screen.historyNotToday, _Guideline.labeledTapTarget, null),
  (_Screen.historyNotToday, _Guideline.textContrastLight, null),
  (_Screen.historyNotToday, _Guideline.textContrastDark, null),
  (
    _Screen.historyNotToday,
    _Guideline.androidTapTarget,
    'bottom nav bar items are below 48x48 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),
  (
    _Screen.historyNotToday,
    _Guideline.iosTapTarget,
    'bottom nav bar items are below 44x44 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),

  // Suspicious entries (#428): the one offer at the top of History
  // (lib/presentation/routes/history/entry_review_page.dart), and the list
  // the History button opens once the feature is on.
  (_Screen.entryReviewOffer, _Guideline.labeledTapTarget, null),
  (_Screen.entryReviewOffer, _Guideline.textContrastLight, null),
  (_Screen.entryReviewOffer, _Guideline.textContrastDark, null),
  (
    _Screen.entryReviewOffer,
    _Guideline.androidTapTarget,
    'bottom nav bar items are below 48x48 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),
  (
    _Screen.entryReviewOffer,
    _Guideline.iosTapTarget,
    'bottom nav bar items are below 44x44 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),
  (_Screen.entryReview, _Guideline.labeledTapTarget, null),
  (_Screen.entryReview, _Guideline.textContrastLight, null),
  (_Screen.entryReview, _Guideline.textContrastDark, null),
  (_Screen.entryReview, _Guideline.androidTapTarget, null),
  (_Screen.entryReview, _Guideline.iosTapTarget, null),

  // A day set aside, on its own page (#391,
  // lib/presentation/routes/history/skip_page.dart): what a calendar event's
  // link opens.
  (_Screen.skipPage, _Guideline.labeledTapTarget, null),
  (_Screen.skipPage, _Guideline.textContrastLight, null),
  (_Screen.skipPage, _Guideline.textContrastDark, null),
  (
    _Screen.skipPage,
    _Guideline.androidTapTarget,
    'Open the program is PrimaryButton.shrunk (lib/presentation/routes/history/skip_page.dart:90) at the house 32pt (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
  ),
  (
    _Screen.skipPage,
    _Guideline.iosTapTarget,
    'Open the program is PrimaryButton.shrunk (lib/presentation/routes/history/skip_page.dart:90) at the house 32pt (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
  ),

  // The sheet after "Not today" (#312, lib/presentation/widgets/skip_sheet.dart):
  // the reason chips and Undo.
  (_Screen.notTodaySheet, _Guideline.labeledTapTarget, null),
  (_Screen.notTodaySheet, _Guideline.textContrastLight, null),
  (_Screen.notTodaySheet, _Guideline.textContrastDark, null),
  (
    _Screen.notTodaySheet,
    _Guideline.androidTapTarget,
    'bottom nav bar items are below 48x48 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),
  (
    _Screen.notTodaySheet,
    _Guideline.iosTapTarget,
    'bottom nav bar items are below 44x44 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),

  // The one ask for "Not today" (#445, lib/presentation/routes/workout/not_today.dart):
  // on the Workout tab, once a program's session went undone past its day.
  (_Screen.notTodayOffer, _Guideline.labeledTapTarget, null),
  (_Screen.notTodayOffer, _Guideline.textContrastLight, null),
  (_Screen.notTodayOffer, _Guideline.textContrastDark, null),
  (
    _Screen.notTodayOffer,
    _Guideline.androidTapTarget,
    'bottom nav bar items, and the offer\'s two buttons at the house 32pt (lib/presentation/widgets/feature_offer.dart:80 and :85; lib/presentation/widgets/buttons.dart:109 primaryButtonMinHeight), are below 48x48 — visual-density change, out of scope',
  ),
  (
    _Screen.notTodayOffer,
    _Guideline.iosTapTarget,
    'bottom nav bar items, and the offer\'s two buttons at the house 32pt (lib/presentation/widgets/feature_offer.dart:80 and :85; lib/presentation/widgets/buttons.dart:109 primaryButtonMinHeight), are below 44x44 — visual-density change, out of scope',
  ),

  (_Screen.exercises, _Guideline.labeledTapTarget, null),
  (_Screen.exercises, _Guideline.textContrastLight, null),
  (_Screen.exercises, _Guideline.textContrastDark, null),
  (
    _Screen.exercises,
    _Guideline.androidTapTarget,
    'bottom nav bar items are below 48x48 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),
  (
    _Screen.exercises,
    _Guideline.iosTapTarget,
    'bottom nav bar items are below 44x44 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),

  // grouped by target (#620): folded headings in place of the flat list
  (_Screen.exercisesGrouped, _Guideline.labeledTapTarget, null),
  (_Screen.exercisesGrouped, _Guideline.textContrastLight, null),
  (_Screen.exercisesGrouped, _Guideline.textContrastDark, null),
  (
    _Screen.exercisesGrouped,
    _Guideline.androidTapTarget,
    'bottom nav bar items are below 48x48 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),
  (
    _Screen.exercisesGrouped,
    _Guideline.iosTapTarget,
    'bottom nav bar items are below 44x44 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),

  // the unit pickers now hold back until Preferences.isInitialized (the
  // goals/row.dart pattern), so the screen renders under this harness
  (_Screen.settings, _Guideline.labeledTapTarget, null),
  (_Screen.settings, _Guideline.textContrastLight, null),
  (_Screen.settings, _Guideline.textContrastDark, null),
  (
    _Screen.settings,
    _Guideline.androidTapTarget,
    'switch rows are below 48x48 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),
  (
    _Screen.settings,
    _Guideline.iosTapTarget,
    'switch rows are below 44x44 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),

  // Settings in one column on a phone (#897), where the theme, preset and
  // unit pickers are the list's own rows; the sweep's settings above is the
  // list beside Appearance's page.
  (_Screen.settingsPhone, _Guideline.labeledTapTarget, null),
  (_Screen.settingsPhone, _Guideline.textContrastLight, null),
  (_Screen.settingsPhone, _Guideline.textContrastDark, null),
  (
    _Screen.settingsPhone,
    _Guideline.androidTapTarget,
    'switch rows are below 48x48 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),
  (
    _Screen.settingsPhone,
    _Guideline.iosTapTarget,
    'switch rows are below 44x44 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),

  // The settings of an anonymous session: the same page, with the "Erase my
  // data" row (lib/presentation/routes/settings/page.dart) where the account
  // rows would be.
  (_Screen.anonymousSettings, _Guideline.labeledTapTarget, null),
  (_Screen.anonymousSettings, _Guideline.textContrastLight, null),
  (_Screen.anonymousSettings, _Guideline.textContrastDark, null),
  (
    _Screen.anonymousSettings,
    _Guideline.androidTapTarget,
    'switch rows are below 48x48 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),
  (
    _Screen.anonymousSettings,
    _Guideline.iosTapTarget,
    'switch rows are below 44x44 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),

  // Account management (lib/presentation/routes/settings/account.dart),
  // reached from Settings' "Manage account" row for a signed-in,
  // non-anonymous user.
  (_Screen.accountManagement, _Guideline.labeledTapTarget, null),
  (_Screen.accountManagement, _Guideline.textContrastLight, null),
  (_Screen.accountManagement, _Guideline.textContrastDark, null),
  (
    _Screen.accountManagement,
    _Guideline.androidTapTarget,
    'the Name/email fields are inline text fields sized to their text (24pt tall), below 48x48 — visual-density change, out of scope',
  ),
  (
    _Screen.accountManagement,
    _Guideline.iosTapTarget,
    'the Name/email fields are inline text fields sized to their text (24pt tall), below 44x44 — visual-density change, out of scope',
  ),

  // The new-exercise dialog (lib/presentation/widgets/exercises/new_exercise_dialog.dart),
  // reached from the Exercises tab's options menu.
  (_Screen.newExerciseDialog, _Guideline.labeledTapTarget, null),
  (_Screen.newExerciseDialog, _Guideline.textContrastLight, null),
  (
    _Screen.newExerciseDialog,
    _Guideline.textContrastDark,
    'the Name/Target/Category labels sit in the body scroll view (new_exercise_dialog.dart:370) and are measured '
        'at their scroll-local rect (16,16), not on screen; a dark-mode simulator capture shows them light on the card',
  ),
  (_Screen.newExerciseDialog, _Guideline.androidTapTarget, null),
  (_Screen.newExerciseDialog, _Guideline.iosTapTarget, null),

  // The picker a workout adds exercises from (the dialog opened in
  // lib/presentation/widgets/workout/workout_detail.dart), with its header's
  // Close, ⋯ and Add (#827).
  (_Screen.addExercisesPicker, _Guideline.labeledTapTarget, null),
  (_Screen.addExercisesPicker, _Guideline.textContrastLight, null),
  (_Screen.addExercisesPicker, _Guideline.textContrastDark, null),
  (
    _Screen.addExercisesPicker,
    _Guideline.androidTapTarget,
    'the picker\'s Target and Category filter buttons are 36pt tall (lib/presentation/widgets/exercises/exercise_picker.dart:157, :211), as on the Exercises tab — visual-density change, out of scope; the header\'s own buttons are held to 48pt in picker_grouping_in_picker_test.dart',
  ),
  (
    _Screen.addExercisesPicker,
    _Guideline.iosTapTarget,
    'the picker\'s Target and Category filter buttons are 36pt tall (lib/presentation/widgets/exercises/exercise_picker.dart:157, :211), as on the Exercises tab — visual-density change, out of scope; the header\'s own buttons are held to 48pt in picker_grouping_in_picker_test.dart',
  ),

  // The archive a picker shows over itself
  // (lib/presentation/widgets/exercises/archived_dialog.dart), with one
  // exercise in it and its Unarchive (#840).
  (_Screen.archivedExercisesDialog, _Guideline.labeledTapTarget, null),
  (_Screen.archivedExercisesDialog, _Guideline.textContrastLight, null),
  (_Screen.archivedExercisesDialog, _Guideline.textContrastDark, null),
  (_Screen.archivedExercisesDialog, _Guideline.androidTapTarget, null),
  (_Screen.archivedExercisesDialog, _Guideline.iosTapTarget, null),

  // The history move's confirmation (lib/presentation/routes/exercises/move.dart),
  // over a library exercise's page, with the dry run's counts in.
  (_Screen.moveHistoryDialog, _Guideline.labeledTapTarget, null),
  (_Screen.moveHistoryDialog, _Guideline.textContrastLight, null),
  (_Screen.moveHistoryDialog, _Guideline.textContrastDark, null),
  (
    _Screen.moveHistoryDialog,
    _Guideline.androidTapTarget,
    'the two PrimaryButton.wide actions are 32pt tall by design (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
  ),
  (
    _Screen.moveHistoryDialog,
    _Guideline.iosTapTarget,
    'the two PrimaryButton.wide actions are 32pt tall by design (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
  ),

  // The erase-my-data confirmation over those settings
  // (lib/presentation/routes/settings/page.dart, _onEraseData).
  (_Screen.eraseDataDialog, _Guideline.labeledTapTarget, null),
  (_Screen.eraseDataDialog, _Guideline.textContrastLight, null),
  (_Screen.eraseDataDialog, _Guideline.textContrastDark, null),
  (
    _Screen.eraseDataDialog,
    _Guideline.androidTapTarget,
    'the two PrimaryButton.wide actions are 32pt tall by design (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
  ),
  (
    _Screen.eraseDataDialog,
    _Guideline.iosTapTarget,
    'the two PrimaryButton.wide actions are 32pt tall by design (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
  ),

  (_Screen.importData, _Guideline.labeledTapTarget, null),
  (_Screen.importData, _Guideline.textContrastLight, null),
  (_Screen.importData, _Guideline.textContrastDark, null),
  (_Screen.importData, _Guideline.androidTapTarget, null),
  (_Screen.importData, _Guideline.iosTapTarget, null),

  // The report of an import that brought RPEs, with the one offer under it
  // (#244): the muscle map's offer card, so the same two buttons.
  (_Screen.importRpeOffer, _Guideline.labeledTapTarget, null),
  (_Screen.importRpeOffer, _Guideline.textContrastLight, null),
  (_Screen.importRpeOffer, _Guideline.textContrastDark, null),
  (
    _Screen.importRpeOffer,
    _Guideline.androidTapTarget,
    'the offer\'s two buttons at the house 32pt (primaryButtonMinHeight, lib/presentation/widgets/buttons.dart:98) are below 48x48 — visual-density change, out of scope',
  ),
  (
    _Screen.importRpeOffer,
    _Guideline.iosTapTarget,
    'the offer\'s two buttons at the house 32pt (primaryButtonMinHeight, lib/presentation/widgets/buttons.dart:98) are below 44x44 — visual-density change, out of scope',
  ),

  // The export page (lib/presentation/routes/settings/export_data.dart):
  // prose and two 48pt buttons, like the import page beside it.
  (_Screen.exportData, _Guideline.labeledTapTarget, null),
  (_Screen.exportData, _Guideline.textContrastLight, null),
  (_Screen.exportData, _Guideline.textContrastDark, null),
  (_Screen.exportData, _Guideline.androidTapTarget, null),
  (_Screen.exportData, _Guideline.iosTapTarget, null),

  // the Coaching space's empty tabs (#566): an app bar, a line of prose and the bar
  (_Screen.coachingClients, _Guideline.labeledTapTarget, null),
  (_Screen.coachingClients, _Guideline.textContrastLight, null),
  (_Screen.coachingClients, _Guideline.textContrastDark, null),
  (_Screen.coachingClients, _Guideline.androidTapTarget, null),
  (_Screen.coachingClients, _Guideline.iosTapTarget, null),

  // the roster (#559): filter chips, rows with seven dots and "looked at",
  // and the clients' activity
  (_Screen.coachingActivity, _Guideline.labeledTapTarget, null),
  (_Screen.coachingActivity, _Guideline.textContrastLight, null),
  (_Screen.coachingActivity, _Guideline.textContrastDark, null),
  (_Screen.coachingActivity, _Guideline.androidTapTarget, null),
  (_Screen.coachingActivity, _Guideline.iosTapTarget, null),

  // one client (#559): their week and workouts, and a workout target beside done
  (_Screen.coachingClient, _Guideline.labeledTapTarget, null),
  (_Screen.coachingClient, _Guideline.textContrastLight, null),
  (_Screen.coachingClient, _Guideline.textContrastDark, null),
  (_Screen.coachingClient, _Guideline.androidTapTarget, null),
  (_Screen.coachingClient, _Guideline.iosTapTarget, null),
  // someone no longer coached (#556): who they were, and the coach's notes
  (_Screen.coachingFormerClient, _Guideline.labeledTapTarget, null),
  (_Screen.coachingFormerClient, _Guideline.textContrastLight, null),
  (_Screen.coachingFormerClient, _Guideline.textContrastDark, null),
  (_Screen.coachingFormerClient, _Guideline.androidTapTarget, null),
  (_Screen.coachingFormerClient, _Guideline.iosTapTarget, null),
  (_Screen.coachingReview, _Guideline.labeledTapTarget, null),
  (_Screen.coachingReview, _Guideline.textContrastLight, null),
  (_Screen.coachingReview, _Guideline.textContrastDark, null),
  (_Screen.coachingReview, _Guideline.androidTapTarget, null),
  (_Screen.coachingReview, _Guideline.iosTapTarget, null),
  // a client's copy, edited by both (#558): its sessions and history
  (_Screen.coachingClientCopy, _Guideline.labeledTapTarget, null),
  (_Screen.coachingClientCopy, _Guideline.textContrastLight, null),
  (_Screen.coachingClientCopy, _Guideline.textContrastDark, null),
  (_Screen.coachingClientCopy, _Guideline.androidTapTarget, null),
  (_Screen.coachingClientCopy, _Guideline.iosTapTarget, null),

  (_Screen.coachingMessages, _Guideline.labeledTapTarget, null),
  (_Screen.coachingMessages, _Guideline.textContrastLight, null),
  (_Screen.coachingMessages, _Guideline.textContrastDark, null),
  (_Screen.coachingMessages, _Guideline.androidTapTarget, null),
  (_Screen.coachingMessages, _Guideline.iosTapTarget, null),

  (_Screen.coachingThread, _Guideline.labeledTapTarget, null),
  (_Screen.coachingThread, _Guideline.textContrastLight, null),
  (_Screen.coachingThread, _Guideline.textContrastDark, null),
  (_Screen.coachingThread, _Guideline.androidTapTarget, null),
  (_Screen.coachingThread, _Guideline.iosTapTarget, null),

  // the other person's devices, over the conversation (#763)
  (_Screen.coachingThreadDevices, _Guideline.labeledTapTarget, null),
  (_Screen.coachingThreadDevices, _Guideline.textContrastLight, null),
  (_Screen.coachingThreadDevices, _Guideline.textContrastDark, null),
  (_Screen.coachingThreadDevices, _Guideline.androidTapTarget, null),
  (_Screen.coachingThreadDevices, _Guideline.iosTapTarget, null),

  (_Screen.coachingNotes, _Guideline.labeledTapTarget, null),
  (_Screen.coachingNotes, _Guideline.textContrastLight, null),
  (_Screen.coachingNotes, _Guideline.textContrastDark, null),
  (_Screen.coachingNotes, _Guideline.androidTapTarget, null),
  (_Screen.coachingNotes, _Guideline.iosTapTarget, null),

  (_Screen.coachingPrograms, _Guideline.labeledTapTarget, null),
  (_Screen.coachingPrograms, _Guideline.textContrastLight, null),
  (_Screen.coachingPrograms, _Guideline.textContrastDark, null),
  (_Screen.coachingPrograms, _Guideline.androidTapTarget, null),
  (_Screen.coachingPrograms, _Guideline.iosTapTarget, null),

  // A coach's library program (#557), and sending it with one client picked:
  // a disabled PrimaryButton announces no disabled state, so its faded label
  // would be held to contrast (lib/presentation/widgets/buttons.dart).
  (_Screen.coachingProgram, _Guideline.labeledTapTarget, null),
  (_Screen.coachingProgram, _Guideline.textContrastLight, null),
  (_Screen.coachingProgram, _Guideline.textContrastDark, null),
  (_Screen.coachingProgram, _Guideline.androidTapTarget, null),
  (_Screen.coachingProgram, _Guideline.iosTapTarget, null),
  (_Screen.coachingSendDialog, _Guideline.labeledTapTarget, null),
  (_Screen.coachingSendDialog, _Guideline.textContrastLight, null),
  (_Screen.coachingSendDialog, _Guideline.textContrastDark, null),
  (
    _Screen.coachingSendDialog,
    _Guideline.androidTapTarget,
    'the Send PrimaryButton.wide is 32pt tall by design (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
  ),
  (
    _Screen.coachingSendDialog,
    _Guideline.iosTapTarget,
    'the Send PrimaryButton.wide is 32pt tall by design (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
  ),

  // Add a session's two buttons on a library program, and the coach's templates it
  // leads to: a session started from one
  (_Screen.coachingSessionButtons, _Guideline.labeledTapTarget, null),
  (_Screen.coachingSessionButtons, _Guideline.textContrastLight, null),
  (_Screen.coachingSessionButtons, _Guideline.textContrastDark, null),
  (_Screen.coachingSessionButtons, _Guideline.androidTapTarget, null),
  (_Screen.coachingSessionButtons, _Guideline.iosTapTarget, null),
  (_Screen.coachingSessionTemplates, _Guideline.labeledTapTarget, null),
  (_Screen.coachingSessionTemplates, _Guideline.textContrastLight, null),
  (_Screen.coachingSessionTemplates, _Guideline.textContrastDark, null),
  (_Screen.coachingSessionTemplates, _Guideline.androidTapTarget, null),
  (_Screen.coachingSessionTemplates, _Guideline.iosTapTarget, null),

  (_Screen.coachingMe, _Guideline.labeledTapTarget, null),
  (_Screen.coachingMe, _Guideline.textContrastLight, null),
  (_Screen.coachingMe, _Guideline.textContrastDark, null),
  (_Screen.coachingMe, _Guideline.androidTapTarget, null),
  (_Screen.coachingMe, _Guideline.iosTapTarget, null),

  // the invite dialog (#553): a field, a line of prose and two buttons
  (_Screen.coachingInviteDialog, _Guideline.labeledTapTarget, null),
  (_Screen.coachingInviteDialog, _Guideline.textContrastLight, null),
  (_Screen.coachingInviteDialog, _Guideline.textContrastDark, null),
  (_Screen.coachingInviteDialog, _Guideline.androidTapTarget, null),
  (_Screen.coachingInviteDialog, _Guideline.iosTapTarget, null),
  (_Screen.coachingCheckInEditor, _Guideline.labeledTapTarget, null),
  (_Screen.coachingCheckInEditor, _Guideline.textContrastLight, null),
  (_Screen.coachingCheckInEditor, _Guideline.textContrastDark, null),
  (_Screen.coachingCheckInEditor, _Guideline.androidTapTarget, null),
  (_Screen.coachingCheckInEditor, _Guideline.iosTapTarget, null),
  (_Screen.coachingOwnFieldDialog, _Guideline.labeledTapTarget, null),
  (_Screen.coachingOwnFieldDialog, _Guideline.textContrastLight, null),
  (_Screen.coachingOwnFieldDialog, _Guideline.textContrastDark, null),
  (_Screen.coachingOwnFieldDialog, _Guideline.androidTapTarget, null),
  (_Screen.coachingOwnFieldDialog, _Guideline.iosTapTarget, null),
  (_Screen.coachingCheckInAll, _Guideline.labeledTapTarget, null),
  (_Screen.coachingCheckInAll, _Guideline.textContrastLight, null),
  (_Screen.coachingCheckInAll, _Guideline.textContrastDark, null),
  (_Screen.coachingCheckInAll, _Guideline.androidTapTarget, null),
  (_Screen.coachingCheckInAll, _Guideline.iosTapTarget, null),
  (_Screen.coachingCheckInDetail, _Guideline.labeledTapTarget, null),
  (_Screen.coachingCheckInDetail, _Guideline.textContrastLight, null),
  (_Screen.coachingCheckInDetail, _Guideline.textContrastDark, null),
  (_Screen.coachingCheckInDetail, _Guideline.androidTapTarget, null),
  (_Screen.coachingCheckInDetail, _Guideline.iosTapTarget, null),

  // what a coach's invitation link opens (#553): prose, two switches, three answers
  (_Screen.invitation, _Guideline.labeledTapTarget, null),
  (_Screen.invitation, _Guideline.textContrastLight, null),
  (_Screen.invitation, _Guideline.textContrastDark, null),
  (_Screen.invitation, _Guideline.androidTapTarget, null),
  (_Screen.invitation, _Guideline.iosTapTarget, null),

  (_Screen.apiTokens, _Guideline.labeledTapTarget, null),
  (_Screen.apiTokens, _Guideline.textContrastLight, null),
  (_Screen.apiTokens, _Guideline.textContrastDark, null),
  (_Screen.apiTokens, _Guideline.androidTapTarget, null),
  (_Screen.apiTokens, _Guideline.iosTapTarget, null),

  (_Screen.newApiToken, _Guideline.labeledTapTarget, null),
  (_Screen.newApiToken, _Guideline.textContrastLight, null),
  (_Screen.newApiToken, _Guideline.textContrastDark, null),
  (_Screen.newApiToken, _Guideline.androidTapTarget, null),
  (_Screen.newApiToken, _Guideline.iosTapTarget, null),

  (_Screen.apiTokenRevealed, _Guideline.labeledTapTarget, null),
  (_Screen.apiTokenRevealed, _Guideline.textContrastLight, null),
  (_Screen.apiTokenRevealed, _Guideline.textContrastDark, null),
  (_Screen.apiTokenRevealed, _Guideline.androidTapTarget, null),
  (_Screen.apiTokenRevealed, _Guideline.iosTapTarget, null),

  (_Screen.revokeApiTokenDialog, _Guideline.labeledTapTarget, null),
  (_Screen.revokeApiTokenDialog, _Guideline.textContrastLight, null),
  (_Screen.revokeApiTokenDialog, _Guideline.textContrastDark, null),
  (
    _Screen.revokeApiTokenDialog,
    _Guideline.androidTapTarget,
    'the two PrimaryButton.wide actions are 32pt tall by design (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
  ),
  (
    _Screen.revokeApiTokenDialog,
    _Guideline.iosTapTarget,
    'the two PrimaryButton.wide actions are 32pt tall by design (lib/presentation/widgets/buttons.dart:98 primaryButtonMinHeight) — visual-density change, out of scope',
  ),

  // What's new (lib/presentation/routes/settings/whats_new.dart): cards of
  // text over the real bundled notes, and a 48pt button under each note that
  // names a feature (#239).
  (_Screen.whatsNew, _Guideline.labeledTapTarget, null),
  (_Screen.whatsNew, _Guideline.textContrastLight, null),
  (_Screen.whatsNew, _Guideline.textContrastDark, null),
  (_Screen.whatsNew, _Guideline.androidTapTarget, null),
  (_Screen.whatsNew, _Guideline.iosTapTarget, null),

  // Rest timers (lib/presentation/routes/settings/rest_timers.dart): default
  // rest's three kinds (#174), then one exercise's row, its thumbnail,
  // duration and clear button.
  (_Screen.restTimers, _Guideline.labeledTapTarget, null),
  (_Screen.restTimers, _Guideline.textContrastLight, null),
  (_Screen.restTimers, _Guideline.textContrastDark, null),
  (_Screen.restTimers, _Guideline.androidTapTarget, null),
  (_Screen.restTimers, _Guideline.iosTapTarget, null),

  // Body numbers (#910): the groups, nothing logged yet, the feature on
  // (lib/presentation/routes/body/).
  (_Screen.body, _Guideline.labeledTapTarget, null),
  (_Screen.body, _Guideline.textContrastLight, null),
  (_Screen.body, _Guideline.textContrastDark, null),
  (_Screen.body, _Guideline.androidTapTarget, null),
  (_Screen.body, _Guideline.iosTapTarget, null),

  // Recaps (#154): the list of past months and one month's report
  // (lib/presentation/routes/recaps/), the feature on.
  (_Screen.recaps, _Guideline.labeledTapTarget, null),
  (_Screen.recaps, _Guideline.textContrastLight, null),
  (_Screen.recaps, _Guideline.textContrastDark, null),
  (_Screen.recaps, _Guideline.androidTapTarget, null),
  (_Screen.recaps, _Guideline.iosTapTarget, null),
  // the same list where a phone has no room beside it (#687): the list alone,
  // a month a page of its own
  (_Screen.recapsPhone, _Guideline.labeledTapTarget, null),
  (_Screen.recapsPhone, _Guideline.textContrastLight, null),
  (_Screen.recapsPhone, _Guideline.textContrastDark, null),
  (_Screen.recapsPhone, _Guideline.androidTapTarget, null),
  (_Screen.recapsPhone, _Guideline.iosTapTarget, null),
  (_Screen.monthlyReport, _Guideline.labeledTapTarget, null),
  (_Screen.monthlyReport, _Guideline.textContrastLight, null),
  (_Screen.monthlyReport, _Guideline.textContrastDark, null),
  (_Screen.monthlyReport, _Guideline.androidTapTarget, null),
  (_Screen.monthlyReport, _Guideline.iosTapTarget, null),

  // Notifications (lib/presentation/routes/settings/push_settings.dart, #554):
  // Your coach on, so the push client runs and the page is there
  (_Screen.pushSettings, _Guideline.labeledTapTarget, null),
  (_Screen.pushSettings, _Guideline.textContrastLight, null),
  (_Screen.pushSettings, _Guideline.textContrastDark, null),
  (_Screen.pushSettings, _Guideline.androidTapTarget, null),
  (_Screen.pushSettings, _Guideline.iosTapTarget, null),

  // Your devices (lib/presentation/routes/settings/your_devices.dart, #555):
  // Your coach on, so keys run; this device and one not approved yet, with
  // its Compare codes button
  (_Screen.yourDevices, _Guideline.labeledTapTarget, null),
  (_Screen.yourDevices, _Guideline.textContrastLight, null),
  (_Screen.yourDevices, _Guideline.textContrastDark, null),
  (_Screen.yourDevices, _Guideline.androidTapTarget, null),
  (_Screen.yourDevices, _Guideline.iosTapTarget, null),
  // the same page at a phone's width, where a row's button goes under its
  // words: the rows above are held to the wide layout only
  (_Screen.yourDevicesPhone, _Guideline.labeledTapTarget, null),
  (_Screen.yourDevicesPhone, _Guideline.textContrastLight, null),
  (_Screen.yourDevicesPhone, _Guideline.textContrastDark, null),
  (_Screen.yourDevicesPhone, _Guideline.androidTapTarget, null),
  (_Screen.yourDevicesPhone, _Guideline.iosTapTarget, null),
  // The recovery key's dialogs (lib/presentation/widgets/recovery_key.dart,
  // #764). A new key, shown over Your devices: the key itself, its copy
  // button and the one way out
  (_Screen.recoveryKeyNew, _Guideline.labeledTapTarget, null),
  (_Screen.recoveryKeyNew, _Guideline.textContrastLight, null),
  (_Screen.recoveryKeyNew, _Guideline.textContrastDark, null),
  (_Screen.recoveryKeyNew, _Guideline.androidTapTarget, null),
  (_Screen.recoveryKeyNew, _Guideline.iosTapTarget, null),
  // where it is typed, on a device of an account that has one
  (_Screen.recoveryKeyEntry, _Guideline.labeledTapTarget, null),
  (_Screen.recoveryKeyEntry, _Guideline.textContrastLight, null),
  (_Screen.recoveryKeyEntry, _Guideline.textContrastDark, null),
  (_Screen.recoveryKeyEntry, _Guideline.androidTapTarget, null),
  (_Screen.recoveryKeyEntry, _Guideline.iosTapTarget, null),
  // and the one offer of it, after a first message
  (_Screen.recoveryKeyOffer, _Guideline.labeledTapTarget, null),
  (_Screen.recoveryKeyOffer, _Guideline.textContrastLight, null),
  (_Screen.recoveryKeyOffer, _Guideline.textContrastDark, null),
  (
    _Screen.recoveryKeyOffer,
    _Guideline.androidTapTarget,
    'the offer\'s two buttons at the house 32pt (lib/presentation/widgets/feature_offer.dart:85 and :89; lib/presentation/widgets/buttons.dart:109 primaryButtonMinHeight), as in every FeatureOffer, are below 48x48 — visual-density change, out of scope',
  ),
  (
    _Screen.recoveryKeyOffer,
    _Guideline.iosTapTarget,
    'the offer\'s two buttons at the house 32pt (lib/presentation/widgets/feature_offer.dart:85 and :89; lib/presentation/widgets/buttons.dart:109 primaryButtonMinHeight), as in every FeatureOffer, are below 44x44 — visual-density change, out of scope',
  ),

  // Features (lib/presentation/routes/settings/features.dart, #226, #819):
  // the opt-in switches in their sections, the muscle map on so the row to
  // its parts shows under it.
  (_Screen.features, _Guideline.labeledTapTarget, null),
  (_Screen.features, _Guideline.textContrastLight, null),
  (_Screen.features, _Guideline.textContrastDark, null),
  (_Screen.features, _Guideline.androidTapTarget, null),
  (_Screen.features, _Guideline.iosTapTarget, null),

  // People (lib/presentation/routes/settings/people.dart, #819): a coach's
  // card with its shares, Message and menu.
  (_Screen.people, _Guideline.labeledTapTarget, null),
  (_Screen.people, _Guideline.textContrastLight, null),
  (_Screen.people, _Guideline.textContrastDark, null),
  (_Screen.people, _Guideline.androidTapTarget, null),
  (_Screen.people, _Guideline.iosTapTarget, null),

  // The upsync row on the profile (lib/presentation/widgets/upsync_row.dart) in
  // each of its three states: the bar, the Retry button, the dismiss. The tap
  // target rows inherit the profile's bottom-nav reason; the row's own
  // controls are a 32pt PrimaryButton (see noAccountDialog) and a stock
  // IconButton.
  (_Screen.upsyncRunning, _Guideline.labeledTapTarget, null),
  (_Screen.upsyncRunning, _Guideline.textContrastLight, null),
  (_Screen.upsyncRunning, _Guideline.textContrastDark, null),
  (
    _Screen.upsyncRunning,
    _Guideline.androidTapTarget,
    'bottom nav bar items are below 48x48 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),
  (
    _Screen.upsyncRunning,
    _Guideline.iosTapTarget,
    'bottom nav bar items are below 44x44 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),
  (_Screen.upsyncFailed, _Guideline.labeledTapTarget, null),
  (_Screen.upsyncFailed, _Guideline.textContrastLight, null),
  (_Screen.upsyncFailed, _Guideline.textContrastDark, null),
  (
    _Screen.upsyncFailed,
    _Guideline.androidTapTarget,
    'bottom nav bar items are below 48x48, and the Retry PrimaryButton is 32pt tall by design (lib/presentation/widgets/buttons.dart:98) — visual-density change, out of scope',
  ),
  (
    _Screen.upsyncFailed,
    _Guideline.iosTapTarget,
    'bottom nav bar items are below 44x44, and the Retry PrimaryButton is 32pt tall by design (lib/presentation/widgets/buttons.dart:98) — visual-density change, out of scope',
  ),
  // The backfill row (lib/presentation/widgets/upsync_row.dart, BackfillRow) in
  // its two states — it has no finished line to check. Same reasons as its push
  // counterpart above: the profile's bottom nav, and a 32pt Retry.
  (_Screen.backfillRunning, _Guideline.labeledTapTarget, null),
  (_Screen.backfillRunning, _Guideline.textContrastLight, null),
  (_Screen.backfillRunning, _Guideline.textContrastDark, null),
  (
    _Screen.backfillRunning,
    _Guideline.androidTapTarget,
    'bottom nav bar items are below 48x48 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),
  (
    _Screen.backfillRunning,
    _Guideline.iosTapTarget,
    'bottom nav bar items are below 44x44 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),
  (_Screen.backfillFailed, _Guideline.labeledTapTarget, null),
  (_Screen.backfillFailed, _Guideline.textContrastLight, null),
  (_Screen.backfillFailed, _Guideline.textContrastDark, null),
  (
    _Screen.backfillFailed,
    _Guideline.androidTapTarget,
    'bottom nav bar items are below 48x48, and the Retry PrimaryButton is 32pt tall by design (lib/presentation/widgets/buttons.dart:98) — visual-density change, out of scope',
  ),
  (
    _Screen.backfillFailed,
    _Guideline.iosTapTarget,
    'bottom nav bar items are below 44x44, and the Retry PrimaryButton is 32pt tall by design (lib/presentation/widgets/buttons.dart:98) — visual-density change, out of scope',
  ),
  (_Screen.upsyncDone, _Guideline.labeledTapTarget, null),
  (_Screen.upsyncDone, _Guideline.textContrastLight, null),
  (_Screen.upsyncDone, _Guideline.textContrastDark, null),
  (
    _Screen.upsyncDone,
    _Guideline.androidTapTarget,
    'bottom nav bar items are below 48x48 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),
  (
    _Screen.upsyncDone,
    _Guideline.iosTapTarget,
    'bottom nav bar items are below 44x44 (tapTargetSize/VisualDensity) — visual-density change, out of scope',
  ),
  // The workout-done screen (lib/presentation/routes/done/done.dart) with a
  // record badge and the first-records summary both showing.
  (_Screen.workoutDone, _Guideline.labeledTapTarget, null),
  (_Screen.workoutDone, _Guideline.textContrastLight, null),
  (_Screen.workoutDone, _Guideline.textContrastDark, null),
  (_Screen.workoutDone, _Guideline.androidTapTarget, null),
  (_Screen.workoutDone, _Guideline.iosTapTarget, null),
];

/// How many `a11y_<n>_test.dart` files split the sweep between them.
const _shards = 6;

/// A shard file's name and the number it passes: `a11y_2_test.dart` runs
/// `a11y(shard: 2)`.
final _shardFile = RegExp(r'^a11y_(\d+)_test\.dart$');
final _shardCall = RegExp(r'a11y\(shard: (\d+)\)');

/// Registers the tests of the sweep that fall to [shard], one of
/// `0 ..< _shards`: every [_shards]th, so each shard gets a share of
/// every screen and guideline rather than a contiguous, unevenly heavy run.
void a11y({required int shard}) {
  assert(0 <= shard && shard < _shards, 'shard $shard is not one of 0 ..< $_shards');

  // The cache keeps the first directory it is given for the whole file, so the
  // file gets one of its own: nothing it writes outlives the run or is shared
  // with the shards running beside it.
  final temporary = Directory.systemTemp.createTempSync('a11y');
  tearDownAll(() => temporary.deleteSync(recursive: true));

  // A shard number with no file, or a file running another's number, leaves
  // tests unrun, silently. Every shard checks, so losing one still fails.
  test('each shard has one file, running its own number', () {
    final files = {
      for (final file in Directory('test').listSync().whereType<File>())
        if (_shardFile.firstMatch(file.uri.pathSegments.last) case final name?)
          int.parse(name[1]!): _shardCall.firstMatch(file.readAsStringSync())?[1],
    };
    expect(files, {for (final n in Iterable.generate(_shards)) n: '$n'});
  });

  // CI gives each app test job every n-th file, so as many jobs as a11y files
  // keeps one of these heavy files on each; fewer stacks two on one job.
  test('CI runs as many app test jobs as there are shards', () {
    final workflow = File('.github/workflows/unit-tests.yml').readAsStringSync();
    final matrix = RegExp(r'shard: \[([^\]]*)\]').firstMatch(workflow)![1]!.split(',');
    expect(matrix, hasLength(_shards));
  });

  late MockLocalDatabase db;
  late MockApi api;
  late MockCdn cdn;
  late TestAppHarness harness;

  setUp(() {
    SharedPreferences.setMockInitialValues(pastOnboarding());

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _signInWithAppleChannel,
      (call) async => call.method == 'isAvailable' ? false : null,
    );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        _signInWithAppleChannel,
        null,
      ),
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _pathProviderChannel,
      (call) async => switch (call.method) {
        'getTemporaryDirectory' || 'getApplicationSupportDirectory' => temporary.path,
        _ => null,
      },
    );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        _pathProviderChannel,
        null,
      ),
    );

    db = MockLocalDatabase();
    api = MockApi();
    cdn = MockCdn();
    harness = const TestAppHarness();

    // the session's token is on the client, so the remote leg opens for the
    // screens that read the account (see stubStartup)
    when(api.isAuthenticated).thenReturn(true);
    // a workout the mirror owes goes unanswered, as if offline, unless a
    // screen says otherwise: an unstubbed answer is a Fake, read as this
    // build's own failure (#917), and every owed workout would be tried
    when(api.replayWorkout(any)).thenThrow(const SocketException('offline'));
    when(api.editWorkout(any)).thenThrow(const SocketException('offline'));
    // a client's record is the three reads in one (#784): it answers with
    // whatever each of them is stubbed to
    when(api.getClientRecord(any)).thenAnswer((invocation) async {
      final studentId = invocation.positionalArguments.single as String;
      return (
        workouts: await api.getClientWorkouts(studentId),
        programs: await api.getClientPrograms(studentId),
        skips: await api.getClientSkips(studentId),
      );
    });
    // …so a signed-in launch registers the account, and the server keeps it as sent
    when(api.registerAccount(any)).thenAnswer((invocation) async => invocation.positionalArguments.single as User);

    // The history backfill's two reads, answered as "this device is whole" —
    // every screen but the two that are about the row itself re-stubs them.
    when(db.isHistoryBackfilled(any)).thenAnswer((_) async => true);
    when(db.mirrorSummary(any)).thenAnswer((_) async => const AccountSummary(collections: {}));
    when(api.getAccountSummary()).thenAnswer((_) async => const AccountSummary(collections: {}));

    // Same baseline stubs as router_test.dart: enough for every bottom-nav
    // stack (and the dashboard's after-first-layout Stats.init) to render
    // without throwing on an unstubbed call.
    when(
      db.getWorkoutSummary(
        weeksBack: anyNamed('weeksBack'),
        userId: anyNamed('userId'),
      ),
    ).thenAnswer((_) async => WorkoutAggregation.empty());
    when(db.getWeeklyWorkoutCount(any)).thenAnswer((_) async => 0);

    when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, <Exercise>[]));
    when(api.getExercises()).thenAnswer((_) async => <Exercise>[]);
    // the developer API's tokens (#271): one live, one revoked, and a mint
    // that hands back a secret
    when(api.listApiTokens()).thenAnswer((_) async => [_liveToken, _pastToken]);
    // and one app let in through OAuth, with its disconnect (#448)
    when(api.listConnectedApps()).thenAnswer(
      (_) async => [
        ConnectedApp(
          id: 'grant-1',
          clientId: 'https://assistant.example/metadata.json',
          name: 'Assistant',
          scopes: const ['read', 'write:templates'],
          resource: 'https://api.example.com/mcp',
          connectedAt: DateTime.utc(2026, 10, 18),
        ),
      ],
    );
    when(
      api.createApiToken(name: anyNamed('name'), expiry: anyNamed('expiry'), purpose: anyNamed('purpose')),
    ).thenAnswer(
      (_) async => MintedApiToken(token: _liveToken, secret: 'hrt_6PnLB1AcxbmXGK1ZeqJVevM9pFCAxx-i7iUShZD-hbo'),
    );
    when(api.getOwnExerciseList()).thenAnswer((_) async => (exercises: <Exercise>[], listed: null));
    when(db.getChartRows(any)).thenAnswer((_) async => <Map<String, Object?>>[]);

    when(db.getActiveWorkout(any)).thenAnswer((_) async => null);
    stubPauses(db);

    when(
      db.getWorkoutGallery(userId: anyNamed('userId')),
    ).thenAnswer((_) async => ProgressGalleryResponse(images: <WorkoutImage>[]));

    when(
      api.getWorkoutGallery(cursor: anyNamed('cursor')),
    ).thenAnswer(
      (_) async => ProgressGalleryResponse.fromJson({}),
    );
  });

  /// Pumps the real [HeartApp] and drives it to [screen] — the same paths
  /// `router_test.dart` exercises rather than pumping a page in isolation, so
  /// what's checked is what a screen reader user actually reaches.
  Future<void> pumpTo(WidgetTester tester, _Screen screen) async {
    // The default 800x600 test surface renders 'Heart of yours' + the motto
    // wider than on a real device (no custom font loaded in the test
    // environment, so a fallback font's metrics apply) and overflows
    // LogoStripe. A larger, phone-plausible surface sidesteps that without
    // touching production layout.
    tester.view.physicalSize = switch (screen) {
      // a screen whose layout is a phone's only on a phone's width (#687)
      _Screen.recapsPhone => const Size(390, 844),
      // the narrowest phone, and not 390: there, in this sweep's fallback
      // font, the page's logo stripe measures itself a hair (0.00006px) past
      // its row
      _Screen.yourDevicesPhone => const Size(360, 780),
      // narrow enough that History's actions do not all fit (#826)
      _Screen.historyActionsMenu => const Size(360, 780),
      // Settings in one column, its controls in the list (#897): at the
      // sweep's own width the list sits beside Appearance's page
      _Screen.settingsPhone => const Size(360, 780),
      _ => const Size(1200, 2400),
    };
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // the one screen a device sees only before its first launch is over
    if (screen == _Screen.onboarding) {
      SharedPreferences.setMockInitialValues({});
    }
    // a feature on, so the page shows what unfolds under a switch too
    if (screen == _Screen.features || screen == _Screen.people) {
      SharedPreferences.setMockInitialValues({
        ...pastOnboarding(),
        'feature-muscleMap': 'on',
        // answered, so its switch is on Features and the coach on People
        'feature-yourCoach': 'on',
      });
      // a coach, so their card and its shares are drawn: the assistant's
      // switch and the line under it (#583)
      when(api.getConnections()).thenAnswer(
        (_) async => [
          Connection(
            targetId: 'alex',
            role: .student,
            domain: .fitness,
            status: .active,
            createdAt: DateTime.utc(2026, 11, 8),
            connectionId: 'c1',
            acceptedAt: DateTime.utc(2026, 11, 8),
            name: 'Alex',
            shares: const ['history', 'assistant'],
          ),
        ],
      );
      when(api.getHiddenWorkouts()).thenAnswer((_) async => []);
    }
    if (screen == _Screen.setStopwatch) {
      SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-rpe': 'on', 'feature-setStopwatch': 'on'});
    }
    if (screen == _Screen.plateCalculator) {
      SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-plateCalculator': 'on'});
    }
    if (screen == _Screen.exercisesGrouped) {
      // one heading open and one folded, so both states are checked
      SharedPreferences.setMockInitialValues({
        ...pastOnboarding(),
        'screen-pickerGrouping': 'target',
        'screen-pickerGrouping-at': '2026-11-01T10:00:00.000Z',
        'openPickerGroups': ['target:chest'],
      });
    }
    if (screen == _Screen.templateMuscles) {
      SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-muscleMap': 'on'});
    }
    // a client's check-ins, as the coach reads them: none asked for yet, or
    // eight, past the six the page lists (#910)
    if (screen
        case _Screen.coachingCheckInEditor ||
            _Screen.coachingOwnFieldDialog ||
            _Screen.coachingCheckInAll ||
            _Screen.coachingCheckInDetail) {
      final sent = switch (screen) {
        _Screen.coachingCheckInAll || _Screen.coachingCheckInDetail => [
          for (final day in Iterable<int>.generate(8, (index) => index + 1))
            CheckIn(
              id: 'k$day',
              connectionId: 'c-sam',
              clientId: 'sam',
              content: 'sealed',
              sentAt: DateTime.utc(2026, 12, day),
              updatedAt: DateTime.utc(2026, 12, day),
            ),
        ],
        _ => const <CheckIn>[],
      };
      when(api.getCheckInSchedules()).thenAnswer((_) async => const CheckInSchedules(schedules: []));
      when(api.getCheckIns(any, since: anyNamed('since'), limit: anyNamed('limit'))).thenAnswer(
        (_) async => CheckInChanges(checkIns: sent, deleted: const [], cursor: 'c', hasMore: false),
      );
      when(db.getCheckIns(any)).thenAnswer(
        (_) async => [for (final each in sent) (checkIn: each, pending: false, deleted: false)],
      );
    }
    if (screen == _Screen.body) {
      SharedPreferences.setMockInitialValues({...pastOnboarding(), 'weightUnit': 'metric', 'feature-body': 'on'});
      when(db.getSealedEntries(any)).thenAnswer((_) async => []);
      when(db.getSealedEntriesCursor(any)).thenAnswer((_) async => null);
    }
    if (screen == _Screen.recaps || screen == _Screen.recapsPhone || screen == _Screen.monthlyReport) {
      SharedPreferences.setMockInitialValues({...pastOnboarding(), 'weightUnit': 'metric', 'feature-recaps': 'on'});
      final start = DateTime(2026, 9, 7, 18);
      when(db.getRecapWorkouts(any, any, userId: anyNamed('userId'))).thenAnswer(
        (_) async => [(id: 'muffin-1', start: start, trained: const Duration(minutes: 50))],
      );
      when(db.getRecapSets(any, any, userId: anyNamed('userId'))).thenAnswer(
        (_) async => [
          (
            workoutId: 'muffin-1',
            exerciseId: 'muffin-bench',
            start: start,
            category: Category.barbell,
            movement: Movement.fromJson({
              'groups': ['horizontal_press'],
            }),
            muscles: MuscleTagging.fromJson({
              'primary': {
                'ids': <String>[],
                'groups': ['chest'],
              },
            }),
            target: Target.chest,
            weight: 60.0,
            reps: 5,
            duration: null,
            distance: null,
            multiplier: 1,
            drop: false,
            continuesEffort: false,
          ),
        ],
      );
    }
    if (screen == _Screen.rpePicker) {
      SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-rpe': 'on'});
    }
    if (screen == _Screen.setSidesMenu) {
      SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-setSides': 'on'});
    }
    // a coaching switch on, so the push client runs (#567, #554)
    if (const {
      _Screen.pushSettings,
      _Screen.yourDevices,
      _Screen.yourDevicesPhone,
      _Screen.recoveryKeyNew,
      _Screen.recoveryKeyEntry,
      _Screen.recoveryKeyOffer,
    }.contains(screen)) {
      SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-yourCoach': 'on'});
    }
    // default rest (#174) on, so the page's kinds are held to it as well
    if (screen == _Screen.restTimers) {
      SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-defaultRest': 'on'});
    }
    if (screen == _Screen.historyActionsMenu) {
      SharedPreferences.setMockInitialValues({
        ...pastOnboarding(),
        'feature-pastWorkouts': 'on',
        'feature-copyForAi': 'on',
      });
    }
    if (screen == _Screen.pastWorkoutTimes || screen == _Screen.pastWorkoutEditor) {
      SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-pastWorkouts': 'on'});
    }
    // the Coaching space (#566): Coach people on, for an account that may coach
    final coaching = {
      _Screen.coachingClients: AppKeys.coachingClientsStack,
      _Screen.coachingActivity: AppKeys.coachingClientsStack,
      _Screen.coachingClient: AppKeys.coachingClientsStack,
      _Screen.coachingCheckInEditor: AppKeys.coachingClientsStack,
      _Screen.coachingOwnFieldDialog: AppKeys.coachingClientsStack,
      _Screen.coachingCheckInAll: AppKeys.coachingClientsStack,
      _Screen.coachingCheckInDetail: AppKeys.coachingClientsStack,
      _Screen.coachingFormerClient: AppKeys.coachingClientsStack,
      _Screen.coachingReview: AppKeys.coachingClientsStack,
      _Screen.coachingClientCopy: AppKeys.coachingClientsStack,
      _Screen.coachingMessages: AppKeys.coachingMessagesStack,
      _Screen.coachingThread: AppKeys.coachingMessagesStack,
      _Screen.coachingThreadDevices: AppKeys.coachingMessagesStack,
      _Screen.coachingNotes: AppKeys.coachingClientsStack,
      _Screen.coachingPrograms: AppKeys.coachingProgramsStack,
      _Screen.coachingProgram: AppKeys.coachingProgramsStack,
      _Screen.coachingSendDialog: AppKeys.coachingProgramsStack,
      _Screen.coachingSessionButtons: AppKeys.coachingProgramsStack,
      _Screen.coachingSessionTemplates: AppKeys.coachingProgramsStack,
      _Screen.coachingMe: AppKeys.coachingMeStack,
      _Screen.coachingInviteDialog: AppKeys.coachingClientsStack,
    };
    // the page a coach's invitation link opens (#553)
    if (screen == _Screen.invitation) {
      when(api.previewInvitation('t1')).thenAnswer(
        (_) async => InvitationPreview.fromJson({'inviterName': 'Alex', 'good': true}),
      );
    }
    // a new token as someone who coaches, so the switch that lets it read
    // their clients is swept (#654)
    if (screen == _Screen.newApiToken) {
      SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-coachPeople': 'on'});
      when(api.registerAccount(any)).thenAnswer((invocation) async {
        final user = invocation.positionalArguments.single as User;
        return User(
          id: user.id,
          email: user.email,
          displayName: user.displayName,
          settings: user.settings,
          entitlements: const ['coach'],
        );
      });
      when(api.getConnections()).thenAnswer((_) async => []);
      when(api.getHiddenWorkouts()).thenAnswer((_) async => []);
    }
    if (coaching.containsKey(screen)) {
      SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-coachPeople': 'on'});
      // keys run, for a check-in Sam's phone seals to open here (#940)
      if (screen == _Screen.coachingCheckInDetail) {
        _samDevices.clear();
        _stubKeys(api, _samDevices);
        when(api.getThreads()).thenAnswer(
          (_) async => [Thread(id: 't-sam', connectionId: 'c-sam', otherId: 'sam', otherName: 'Sam')],
        );
        when(api.openThread('c-sam')).thenAnswer(
          (_) async => Thread(id: 't-sam', connectionId: 'c-sam', otherId: 'sam', otherName: 'Sam'),
        );
      }
      // keys run, and the client has a device to list and compare with (#763)
      if (screen == _Screen.coachingThreadDevices) {
        when(api.registerAccount(any)).thenAnswer((invocation) async => invocation.positionalArguments.single);
        _stubKeys(api, {
          'sam': CryptoDevice(
            id: _samDevice,
            userId: 'sam',
            identityKey: 'sam-identity',
            signingKey: 'sam-signing',
            fallbackKey: 'sam-fallback',
            createdAt: DateTime.utc(2026, 11, 2),
          ),
        });
      }
      // Me with someone blocked: the list and its Unblock are swept (#818)
      if (screen == _Screen.coachingMe) {
        when(api.getBlocks(cursor: anyNamed('cursor'))).thenAnswer(
          (_) async => (
            items: [
              BlockedPerson.fromJson({'id': 'alex', 'name': 'Alex', 'since': '2026-11-07T21:05:35Z'}),
            ],
            cursor: null,
          ),
        );
      }
      when(api.registerAccount(any)).thenAnswer((invocation) async {
        final user = invocation.positionalArguments.single as User;
        return User(
          id: user.id,
          email: user.email,
          displayName: user.displayName,
          settings: user.settings,
          entitlements: const ['coach'],
        );
      });
      when(api.getConnections()).thenAnswer((_) async => []);
      if (screen == _Screen.coachingCheckInDetail) {
        // the coaching, as this device holds it: what the check-ins are sealed between
        when(api.getConnections()).thenAnswer(
          (_) async => [
            Connection(
              targetId: 'sam',
              role: .coach,
              domain: .fitness,
              status: .active,
              createdAt: DateTime.utc(2026, 11, 8),
              connectionId: 'c-sam',
              acceptedAt: DateTime.utc(2026, 11, 8),
              name: 'Sam',
            ),
          ],
        );
      }
      when(api.getHiddenWorkouts()).thenAnswer((_) async => []);
      // a coach's notes (#556): one, sealed under a key this device never got
      when(db.replaceCoachNotes(any, any, keep: anyNamed('keep'))).thenAnswer((_) async {});
      when(db.getCoachNotes(any)).thenAnswer(
        (_) async => [
          (
            note: CoachNote(
              id: 'n1',
              connectionId: 'c-sam',
              content: 'n1.key.sealed',
              updatedAt: DateTime.utc(2026, 11, 7, 18),
            ),
            pending: false,
            deleted: false,
          ),
        ],
      );
      when(api.getNotes(connectionId: anyNamed('connectionId'), cursor: anyNamed('cursor'))).thenAnswer(
        (_) async => (
          notes: [
            CoachNote(
              id: 'n1',
              connectionId: 'c-sam',
              content: 'n1.key.sealed',
              updatedAt: DateTime.utc(2026, 11, 7, 18),
            ),
          ],
          cursor: null,
        ),
      );
      // an inbox of one conversation (#556), with something unread
      when(api.getThreads()).thenAnswer(
        (_) async => [
          Thread(
            id: 't-sam',
            connectionId: 'c-sam',
            otherId: 'sam',
            otherName: 'Sam',
            unread: 2,
            lastAt: DateTime.utc(2026, 11, 7, 18),
          ),
        ],
      );
      // what the conversation holds: sealed under a key this device never got
      when(api.getThreadItems('t-sam', limit: anyNamed('limit'))).thenAnswer(
        (_) async => (
          items: [
            ThreadItem(
              id: 'i1',
              threadId: 't-sam',
              senderId: 'sam',
              kind: 'message',
              content: 'm1.session.ciphertext',
              commitment: 'c',
              tag: 't',
              tagKey: 'k',
              // about something, so the quote in its bubble is read too
              subjectType: 'workout',
              subjectId: 'w9',
              at: DateTime.utc(2026, 11, 7, 18),
              createdAt: DateTime.utc(2026, 11, 7, 18),
              cursor: 'c1',
            ),
          ],
          cursor: null,
        ),
      );
      when(api.getInvitations(cursor: anyNamed('cursor')))
          .thenAnswer((_) async => (items: <Invitation>[], cursor: null));
      // a roster to read, but none for the invite dialog, which opens from
      // the empty tab's button
      final clients = switch (screen) {
        _Screen.coachingSendDialog => [
          ClientSummary(connectionId: 'c-sam', studentId: 'sam', name: 'Sam', status: 'active'),
          ClientSummary(connectionId: 'c-pip', studentId: 'pip', name: 'Pip', status: 'active'),
        ],
        _Screen.coachingClients ||
        _Screen.coachingActivity ||
        _Screen.coachingClient ||
        _Screen.coachingCheckInEditor ||
        _Screen.coachingOwnFieldDialog ||
        _Screen.coachingCheckInAll ||
        _Screen.coachingCheckInDetail ||
        _Screen.coachingFormerClient ||
        _Screen.coachingNotes ||
        _Screen.coachingReview ||
        _Screen.coachingClientCopy => [
          ClientSummary(
            connectionId: 'c-sam',
            studentId: 'sam',
            name: 'Sam',
            status: 'active',
            programId: 'copy',
            programName: 'Strength block',
            programWeek: 2,
            programWeeks: 6,
            recent: [DateTime.utc(2026, 11, 7, 18)],
            reasons: const ['note', 'lighter'],
          ),
          // shares with the coach's assistant: the mark beside the name (#583)
          ClientSummary(
            connectionId: 'c-riley',
            studentId: 'riley',
            name: 'Riley',
            status: 'paused',
            assistant: true,
          ),
        ],
        _ => <ClientSummary>[],
      };
      when(api.getClients(former: anyNamed('former'), cursor: anyNamed('cursor')))
          .thenAnswer((_) async => (items: clients, cursor: null));
      when(api.getClients(former: true, cursor: anyNamed('cursor'))).thenAnswer(
        (_) async => (
          items: [
            if (screen == _Screen.coachingFormerClient)
              ClientSummary(connectionId: 'c-old', studentId: 'old', name: 'Pepper', status: 'severed'),
          ],
          cursor: null,
        ),
      );
      // a library of one program (#557), of one session, which Sam holds
      final library = CoachProgram(
        id: 'p1',
        name: 'Strength block',
        version: 2,
        updatedAt: DateTime.utc(2026, 11, 10, 12),
        body: {
          'name': 'Strength block',
          'note': 'Four weeks, two days a week',
          'perWeek': 2,
          'weeks': 4,
          'sessions': [
            {'id': 's1', 'name': 'Day A', 'exercises': <Object>[]},
          ],
        },
      );
      when(api.getLibraryPrograms(cursor: anyNamed('cursor')))
          .thenAnswer((_) async => (items: [library], cursor: null));
      when(api.getLibraryProgram('p1')).thenAnswer((_) async => library);
      when(api.getLibraryHolders('p1')).thenAnswer(
        (_) async => [
          CoachProgramHolder(
            connectionId: 'c-sam',
            studentId: 'sam',
            studentName: 'Sam',
            programId: 'copy',
            version: 1,
          ),
        ],
      );
      // Sam's record (#559): one program workout, lighter than asked, and a skip
      final dayB = Workout.fromJson({
        'id': 'w1',
        'name': 'Day B',
        'start': '2026-11-07T18:00:00Z',
        'end': '2026-11-07T19:00:00Z',
        'note': 'Knees felt fine today',
        'exercises': [
          {
            'id': 'we1',
            'exercise': {'id': 'squat', 'name': 'Squat', 'category': 'Barbell', 'target': 'Legs', 'own': 0},
            'start': '2026-11-07T18:00:00Z',
            'order': 0,
            'sets': [
              {'id': 'x1', 'completed': true, 'started_at': '2026-11-07T18:05:00Z', 'weight': 90.0, 'reps': 5},
            ],
          },
        ],
      });
      when(api.getClientWorkouts('sam', cursor: anyNamed('cursor')))
          .thenAnswer((_) async => (items: [dayB], cursor: null));
      when(api.getClientProgram('sam', 'copy')).thenAnswer(
        (_) async => CoachProgramView.fromJson({
          'program': {
            'id': 'copy',
            'name': 'Strength block',
            'perWeek': 2,
            'weeks': 6,
            'sessions': ['s1'],
            'sessionRevisions': {'s1': 0},
          },
          'sessions': [
            {'id': 's1', 'name': 'Day A', 'order': 0, 'programId': 'copy', 'exercises': <Object>[]},
          ],
          'position': {'week': 2},
        }),
      );
      when(api.getClientPrograms('sam')).thenAnswer(
        (_) async => [Program(id: 'copy', name: 'Strength block', perWeek: 2, weeks: 6)],
      );
      when(api.getClientProgramChanges('sam', 'copy', since: anyNamed('since'))).thenAnswer(
        (_) async => [
          ProgramChange(
            id: 'ch1',
            programId: 'copy',
            sessionId: 's1',
            actorId: 'sam',
            kind: 'edit',
            revision: 1,
            after: const {'name': 'Day A'},
            before: const {'name': 'Day A'},
            at: DateTime.utc(2026, 11, 9, 18),
          ),
        ],
      );
      when(api.getClientSkips('sam')).thenAnswer((_) async => [TrainingSkip(at: DateTime.utc(2026, 11, 6, 18))]);
      when(api.getClientWorkoutPlan('sam', 'w1')).thenAnswer(
        (_) async => const WorkoutPlan({
          'exercises': [
            {
              'exerciseId': 'squat',
              'sets': [
                {'setId': 'x1', 'weight': 100, 'reps': 5},
                {'setId': 'x2', 'weight': 100, 'reps': 5},
              ],
            },
          ],
        }),
      );
      when(api.getCoachFeed(cursor: anyNamed('cursor'))).thenAnswer(
        (_) async => (
          items: [
            CoachFeedItem(
              kind: 'workout',
              id: 'w1',
              studentId: 'sam',
              name: 'Sam',
              at: DateTime.utc(2026, 11, 7, 18),
              title: 'Day B',
            ),
            CoachFeedItem(kind: 'skip', id: 's1', studentId: 'sam', name: 'Sam', at: DateTime.utc(2026, 11, 6, 18)),
          ],
          cursor: null,
        ),
      );
    }
    if (screen == _Screen.pausedWorkout || screen == _Screen.finishAtLastSet) {
      SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-pauseWorkout': 'on'});
    }

    // The upsync row shows on the profile of an account whose store is still
    // owed a replay; what the server answers picks the state. The run is
    // started below the way start-up would once the API has its token —
    // `_initApp` runs in `Zone.root`, which this fake-async zone never yields
    // to, so its own restore-and-run never gets that far in a widget test.
    switch (screen) {
      case _Screen.importRpeOffer:
        // a Strong file whose sets carry RPEs: the store counts none before
        // the import and one after
        FileSelectorPlatform.instance = FakePicker(XFile.fromData(utf8.encode('Date,RPE\n'), name: 'strong.csv'));
        Api(
          gateway: 'api.example.com',
          client: MockClient(
            (request) async => http.Response(
              jsonEncode({'source': 'strong', 'workoutsFound': 1, 'workoutsCreated': 1, 'setsCreated': 1}),
              200,
              headers: {'content-type': 'application/json'},
              request: request,
            ),
          ),
        );
        var reads = 0;
        when(db.getRatedSetCount(any)).thenAnswer((_) async => reads++ == 0 ? 0 : 1);
      case _Screen.entryReviewOffer || _Screen.entryReview:
        // a set that looks like a pound slip, still to decide, and a workout
        // left running, left out
        final anomalies = [
          Anomaly.fromJson({
            'id': 'a1',
            'workoutId': 'w1',
            'workoutStart': '2026-10-01T08:00:00.000Z',
            'setId': 's1',
            'exerciseName': 'Bench Press',
            'reason': AnomalyReason.outlierWeight,
            'observed': {'weight': 630, 'reps': 5},
            'typical': 100,
            'status': 'pending',
            'detectedAt': '2026-10-02T03:37:00.000Z',
          }),
          Anomaly.fromJson({
            'id': 'a2',
            'workoutId': 'w2',
            'workoutStart': '2026-09-20T08:00:00.000Z',
            'reason': AnomalyReason.durationLeftRunning,
            'observed': {'seconds': 30000},
            'status': 'invalid',
            'detectedAt': '2026-09-21T03:37:00.000Z',
          }),
        ];
        when(db.getAnomalies(any)).thenAnswer((_) async => anomalies);
        when(db.unsyncedAnomalies(any)).thenAnswer((_) async => []);
        when(db.storeAnomalies(any, any)).thenAnswer((_) async {});
        when(
          api.getAnomalies(userId: anyNamed('userId'), cursor: anyNamed('cursor'), limit: anyNamed('limit')),
        ).thenAnswer((_) async => models.Page(items: anomalies, hasMore: false));
        if (screen == _Screen.entryReview) {
          SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-entryReview': 'on'});
        }
      case _Screen.muscleMapOffer || _Screen.muscleMap:
        // history to map, and for the card, a device that has said yes
        when(
          db.getWorkoutSummary(weeksBack: anyNamed('weeksBack'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => WorkoutAggregation.dummy());
        when(db.getMuscleSets(any, any, userId: anyNamed('userId'))).thenAnswer(
          (_) async => [
            (
              start: DateTime.now(),
              muscles: MuscleTagging.fromJson({
                'primary': {
                  'groups': ['chest'],
                },
                'secondary': {
                  'groups': ['arms', 'shoulders'],
                },
              }),
              target: Target.chest,
              sets: 12,
            ),
            (start: DateTime.now(), muscles: MuscleTagging.empty(), target: Target.cardio, sets: 3),
          ],
        );
        if (screen == _Screen.muscleMap) {
          SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-muscleMap': 'on'});
        }
      case _Screen.trainingCharts || _Screen.newChartDialog:
        when(db.getChartRows(any)).thenAnswer(
          (_) async => [
            const TrainingChart(id: 'volume', metric: .volume).toRow(),
            const FrequencyChart(id: 'days', exerciseId: 'bench').toRow(),
          ],
        );
        when(db.getTrainingTotals(any, any, userId: anyNamed('userId'))).thenAnswer(
          (_) async => [
            (start: DateTime.now(), duration: const Duration(minutes: 50), sets: 12, volume: 4200.0),
            (
              start: DateTime.now().subtract(const Duration(days: 7)),
              duration: const Duration(minutes: 40),
              sets: 9,
              volume: 3100.0,
            ),
          ],
        );
      case _Screen.weeklyLens:
        when(
          db.getWorkoutSummary(weeksBack: anyNamed('weeksBack'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => WorkoutAggregation.dummy());
        when(db.getLensSets(any, any, userId: anyNamed('userId'))).thenAnswer(
          (_) async => [
            for (final (index, pattern) in [
              'calf_raise',
              'chest_dip',
              'chest_fly',
              'core_bracing',
              'forearm',
              'front_raise',
              'shrug',
            ].indexed)
              (
                workoutId: 'w${index % 2}',
                exerciseId: 'e$index',
                start: DateTime.now(),
                movement: Movement.fromJson({
                  'groups': [pattern],
                }),
                muscles: MuscleTagging.empty(),
                target: Target.chest,
                sets: 3 + index,
              ),
          ],
        );
      case _Screen.weeklyBalance:
        when(
          db.getWorkoutSummary(weeksBack: anyNamed('weeksBack'), userId: anyNamed('userId')),
        ).thenAnswer((_) async => WorkoutAggregation.dummy());
        final now = DateTime.now();
        LensSets row(String workout, DateTime start, String pattern, int sets) {
          return (
            workoutId: workout,
            exerciseId: pattern,
            start: start,
            movement: Movement.fromJson({
              'groups': [pattern],
            }),
            muscles: MuscleTagging.empty(),
            target: Target.chest,
            sets: sets,
          );
        }

        when(db.getLensSets(any, any, userId: anyNamed('userId'))).thenAnswer(
          (_) async => [
            row('w1', now, 'horizontal_press', 6),
            row('w0', now.subtract(const Duration(days: 8)), 'horizontal_row', 4),
            row('w1', now, 'squat_bilateral', 3),
          ],
        );
      case _Screen.upsyncRunning || _Screen.upsyncFailed || _Screen.upsyncDone:
        when(db.isUpsyncOwed(any)).thenAnswer((_) async => true);
        when(db.getWorkoutHistory(any)).thenAnswer((_) async => [_unsynced()]);
        when(api.replayWorkout(any)).thenAnswer(
          (invocation) => switch (screen) {
            // never answers, so the bar stays up
            _Screen.upsyncRunning => Completer<({Workout row, bool created})>().future,
            _Screen.upsyncFailed => Future.error(const SocketException('offline')),
            _ => Future.value((row: invocation.positionalArguments.single as Workout, created: true)),
          },
        );
      case _Screen.backfillRunning || _Screen.backfillFailed:
        // an unmarked device that the account has more history than: enough to
        // put the row up, with the page either never answering or refusing
        when(db.isHistoryBackfilled(any)).thenAnswer((_) async => false);
        when(db.mirrorSummary(any)).thenAnswer(
          (_) async => const AccountSummary(
            collections: {ExportableCollection.workouts: CollectionSummary(count: 20)},
          ),
        );
        when(api.getAccountSummary()).thenAnswer(
          (_) async => const AccountSummary(
            collections: {ExportableCollection.workouts: CollectionSummary(count: 568)},
          ),
        );
        when(api.getWorkouts(any, pageSize: anyNamed('pageSize'), since: anyNamed('since'))).thenAnswer(
          (_) => switch (screen) {
            // never answers, so the bar stays up
            _Screen.backfillRunning => Completer<Iterable<Workout>>().future,
            _ => Future.error(const SocketException('offline')),
          },
        );
      case _Screen.exercisesGrouped || _Screen.addExercisesPicker:
        when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [_bench, _squat]));
      case _Screen.archivedExercisesDialog:
        when(db.getExercises(userId: anyNamed('userId'))).thenAnswer(
          (_) async => (
            null,
            [
              _bench,
              _squat,
              Exercise(name: 'My Curl', category: .dumbbell, target: .arms, isMine: true).copyWith(isArchived: true),
            ],
          ),
        );
      case _Screen.moveHistoryDialog:
        when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [_bench, _squat]));
        when(db.getExerciseUnits(any)).thenAnswer((_) async => {});
        when(
          api.moveExerciseHistory(any, targetId: anyNamed('targetId'), dryRun: anyNamed('dryRun')),
        ).thenAnswer(
          (invocation) async => ExerciseMoveReport(
            sourceId: invocation.positionalArguments.single as String,
            targetId: invocation.namedArguments[#targetId] as String,
            dryRun: true,
            workoutExercises: 12,
            templateExercises: 2,
            preferences: 1,
            preferencesDropped: 1,
            chartPreferences: 0,
            goals: 1,
            sourceDeleted: false,
          ),
        );
      case _Screen.pastWorkoutEditor:
        when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [_bench]));
        when(db.storeMeasurements(any)).thenAnswer((_) async {});
      case _Screen.pushSettings:
        // an answered feature sends the account up through settings sync
        when(api.registerAccount(any)).thenAnswer((invocation) async => invocation.positionalArguments.single);
        when(api.getConnections()).thenAnswer((_) async => []);
        when(api.getHiddenWorkouts()).thenAnswer((_) async => []);
        when(api.getPushSettings()).thenAnswer(
          (_) async => PushSettings(
            topics: [
              PushSetting(
                topic: 'coaching.message',
                group: 'coaching',
                name: 'Messages',
                description: 'When someone you train with writes to you',
                delivery: 'instant',
                options: ['instant', 'off'],
              ),
              PushSetting(
                topic: 'coaching.workout_digest',
                group: 'coaching',
                name: "Your clients' workouts",
                description: 'Once a day, when your clients have trained',
                delivery: 'daily',
                options: ['daily', 'off'],
              ),
            ],
          ),
        );
      case _Screen.yourDevices ||
          _Screen.yourDevicesPhone ||
          _Screen.recoveryKeyNew ||
          _Screen.recoveryKeyEntry ||
          _Screen.recoveryKeyOffer:
        when(api.registerAccount(any)).thenAnswer((invocation) async => invocation.positionalArguments.single);
        when(api.getConnections()).thenAnswer((_) async => []);
        when(api.getHiddenWorkouts()).thenAnswer((_) async => []);
        when(api.getKeyBackup()).thenAnswer(
          (_) async => switch (screen) {
            // another device of the account's set one up: here it is typed
            _Screen.recoveryKeyEntry => KeyBackup(
              content: 'sealed',
              revision: '01a22500-b597-7a5d-826c-110b1d373503',
              updatedAt: DateTime.utc(2026, 12, 1),
            ),
            _ => null,
          },
        );
        when(
          api.saveKeyBackup(
            content: anyNamed('content'),
            revision: anyNamed('revision'),
            replaces: anyNamed('replaces'),
          ),
        ).thenAnswer(
          (invocation) async => KeyBackup(
            revision: invocation.namedArguments[#revision] as String,
            updatedAt: DateTime.utc(2026, 12, 5),
          ),
        );
        _stubKeys(api, {
          'u1': CryptoDevice(
            id: '01a1e000-0000-7000-8000-00000000ab12',
            userId: 'u1',
            identityKey: 'tablet-identity',
            signingKey: 'tablet-signing',
            fallbackKey: 'tablet-fallback',
            createdAt: DateTime.utc(2026, 11, 2),
          ),
        });
      case _Screen.restTimers:
        when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, [_bench]));
        when(api.getExercises()).thenAnswer((_) async => [_bench]);
        when(db.getExerciseUnits(any)).thenAnswer((_) async => {});
        when(
          db.setRestTimer(
            exerciseName: anyNamed('exerciseName'),
            userId: anyNamed('userId'),
            seconds: anyNamed('seconds'),
          ),
        ).thenAnswer((_) async {});
      case _Screen.programs ||
          _Screen.programPage ||
          _Screen.growthPicker ||
          _Screen.newProgram ||
          _Screen.historyNotToday ||
          _Screen.programLibrary ||
          _Screen.libraryProgram ||
          _Screen.libraryStartDays ||
          _Screen.goEasy ||
          _Screen.skipPage ||
          _Screen.historyFilterTemplates ||
          _Screen.notTodaySheet ||
          _Screen.notTodayOffer:
        // things to go easy on (#396): the whole map, a knee listed
        when(cdn.getGoEasy(etag: anyNamed('etag'))).thenAnswer((_) async => (body: _goEasy, etag: null));
        when(db.getGoEasy(any)).thenAnswer((_) async => {'knee'});
        // Heart's ready-made programs (#352): three of the real file, and the
        // catalog exercises they name
        when(cdn.getProgramLibrary(etag: anyNamed('etag'))).thenAnswer((_) async => (body: _library, etag: null));
        when(db.getExercises(userId: anyNamed('userId'))).thenAnswer((_) async => (null, _libraryCatalog()));
        SharedPreferences.setMockInitialValues({
          ...pastOnboarding(),
          'feature-programs': 'on',
          if (screen == _Screen.notTodaySheet) 'feature-notToday': 'on',
          if (screen == _Screen.programs) 'feature-yourCoach': 'on',
        });
        // Your coach on reads the account's connections (#566)
        when(api.registerAccount(any)).thenAnswer((invocation) async => invocation.positionalArguments.single as User);
        when(api.getConnections()).thenAnswer((_) async => []);
        when(api.getHiddenWorkouts()).thenAnswer((_) async => []);
        // the day before a skip (#312): what its page reads
        when(db.getLensSets(any, any, userId: anyNamed('userId'))).thenAnswer((_) async => []);
        when(db.storeSkip(any, any)).thenAnswer((_) async {});
        when(api.replaySkip(any))
            .thenAnswer((i) async => (row: i.positionalArguments.single as TrainingSkip, created: true));
        when(cdn.getSampleTemplates()).thenAnswer((_) async => <Template>[]);
        when(db.getTemplates(any)).thenAnswer(
          (invocation) async => switch (screen) {
            // the samples are the rows of no user
            _Screen.historyFilterTemplates when invocation.positionalArguments.single == null => <Template>[],
            _Screen.programs ||
            _Screen.programPage ||
            _Screen.growthPicker ||
            _Screen.historyNotToday ||
            _Screen.historyFilterTemplates ||
            _Screen.notTodayOffer ||
            _Screen.skipPage => [
              _session('t1', 0, 'Push', programId: 'p1'),
              _session('t2', 1, 'Pull', programId: 'p1'),
              if (screen == _Screen.programs) _session('t3', 2, 'Day A', programId: 'c1'),
            ],
            _ => [_session('t1', 0, 'Push'), _session('t2', 1, 'Pull')],
          },
        );
        when(api.getTemplates()).thenAnswer((_) async => null);
        when(db.getTemplateFolders(any)).thenAnswer((_) async => [_split]);
        when(api.getFolders(userId: anyNamed('userId'))).thenAnswer((_) async => [_split]);
        when(db.storeTemplateFolders(any, userId: anyNamed('userId'))).thenAnswer((_) async {});
        when(db.storeTemplates(any, userId: anyNamed('userId'))).thenAnswer((_) async {});
        final programs = switch (screen) {
          // the tab with a coach's program waiting beside it (#557)
          _Screen.programs => [_program, _sent],
          _Screen.programPage ||
          _Screen.growthPicker ||
          _Screen.historyNotToday ||
          _Screen.historyFilterTemplates ||
          _Screen.skipPage => [_program],
          // on every day of the week, so that yesterday's session went undone
          // whenever this runs: what raises the ask (#445)
          _Screen.notTodayOffer => [
            _program.copyWith(days: const {1, 2, 3, 4, 5, 6, 7}),
          ],
          _ => <Program>[],
        };
        final skips = switch (screen) {
          _Screen.historyNotToday || _Screen.skipPage => [
            TrainingSkip(id: 'k1', at: DateTime.now(), templateId: 't1', programId: 'p1'),
          ],
          _ => <TrainingSkip>[],
        };
        when(db.getSkips(any)).thenAnswer((_) async => skips);
        when(api.getSkips()).thenAnswer((_) async => skips);
        when(db.storeSkips(any, any)).thenAnswer((_) async {});
        when(db.getPrograms(any)).thenAnswer((_) async => programs);
        when(api.getPrograms()).thenAnswer((_) async => programs);
        when(db.getProgramActions(any, programId: anyNamed('programId'))).thenAnswer((_) async => []);
        when(db.getProgramBases(any, programId: anyNamed('programId'))).thenAnswer((_) async => []);
        when(db.getProgramMarks(any, any)).thenAnswer(
          (_) async => switch (screen) {
            // begun, then a day gone by with nothing: what raises the ask (#445)
            _Screen.notTodayOffer => [
              ProgramMark(templateId: 't1', at: DateTime.now().subtract(const Duration(days: 3)), isWorkout: true),
            ],
            _ => <ProgramMark>[],
          },
        );
        when(db.storePrograms(any, any)).thenAnswer((_) async {});
        when(db.storeProgramActions(any, any)).thenAnswer((_) async {});
        when(db.storeProgramBases(any, any)).thenAnswer((_) async {});
        when(api.getProgramActions(any)).thenAnswer((_) async => []);
        when(api.getProgramBases(any)).thenAnswer((_) async => []);
      case _Screen.programWorkout || _Screen.replaceScopeDialog:
        SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-programs': 'on'});
        when(db.getPrograms(any)).thenAnswer((_) async => [_program]);
        when(api.getPrograms()).thenAnswer((_) async => [_program]);
        // a lighter week, asked for: the note at the top
        when(db.getProgramActions(any, programId: anyNamed('programId'))).thenAnswer(
          (_) async => [ProgramAction(id: 'a1', programId: 'p1', kind: .lighter, at: DateTime.now())],
        );
        when(db.getProgramBases(any, programId: anyNamed('programId'))).thenAnswer((_) async => []);
        when(db.getProgramMarks(any, any)).thenAnswer((_) async => []);
        when(db.storePrograms(any, any)).thenAnswer((_) async {});
        when(db.storeProgramActions(any, any)).thenAnswer((_) async {});
        when(db.storeProgramBases(any, any)).thenAnswer((_) async {});
        when(api.getProgramActions(any)).thenAnswer((_) async => []);
        when(api.getProgramBases(any)).thenAnswer((_) async => []);
      case _Screen.programDone:
        SharedPreferences.setMockInitialValues({...pastOnboarding(), 'feature-programs': 'on'});
        final growing = _program.copyWith(rules: {_bench.id: const AddWeight(step: 2.5)});
        when(db.getPrograms(any)).thenAnswer((_) async => [growing]);
        when(api.getPrograms()).thenAnswer((_) async => [growing]);
        when(db.getProgramActions(any, programId: anyNamed('programId'))).thenAnswer((_) async => []);
        when(db.getProgramBases(any, programId: anyNamed('programId'))).thenAnswer(
          (_) async => [
            ProgramBase(id: 'b1', programId: 'p1', exerciseId: _bench.id, value: 95, at: DateTime.utc(2026, 10, 1)),
          ],
        );
        when(db.getProgramMarks(any, any)).thenAnswer((_) async => []);
        when(db.getProgramWorkouts(any, any)).thenAnswer((_) async => []);
        when(db.storePrograms(any, any)).thenAnswer((_) async {});
        when(db.storeProgramActions(any, any)).thenAnswer((_) async {});
        when(db.storeProgramBases(any, any)).thenAnswer((_) async {});
        when(db.storeProgramBase(any)).thenAnswer((_) async {});
        when(api.getProgramActions(any)).thenAnswer((_) async => []);
        when(api.getProgramBases(any)).thenAnswer(
          (_) async => [
            ProgramBase(id: 'b1', programId: 'p1', exerciseId: _bench.id, value: 95, at: DateTime.utc(2026, 10, 1)),
          ],
        );
      case _Screen.workoutDone:
        // one exercise beat an earlier session, one was a first
        when(db.getRecord(any, _bench)).thenAnswer(
          (_) async => {
            'heaviest': {
              'weight': 100.0,
              'reps': 3,
              'workoutId': _done.id,
              'at': '2026-09-30T10:00:00Z',
              'previous': {'weight': 95.0, 'reps': 3, 'workoutId': 'earlier', 'at': '2026-09-01T10:00:00Z'},
            },
          },
        );
        when(db.getRecord(any, _squat)).thenAnswer(
          (_) async => {
            'heaviest': {'weight': 80.0, 'reps': 5, 'workoutId': _done.id, 'at': '2026-09-30T10:00:00Z'},
          },
        );
      default:
        break;
    }

    // No user means an anonymous session, not a gate: the login page is only
    // reachable through the no-account dialog on that session's profile.
    final firebase = switch (screen) {
      _Screen.onboarding ||
      _Screen.login ||
      _Screen.signUp ||
      _Screen.recovery ||
      _Screen.noAccountDialog ||
      _Screen.anonymousSettings ||
      _Screen.newExerciseDialog ||
      _Screen.eraseDataDialog => MockFirebaseAuth(signedIn: false),
      _ => MockFirebaseAuth(
        mockUser: MockUser(uid: 'u1', email: 'u1@test'),
        signedIn: true,
      ),
    };

    await harness.pumpHeartApp(
      tester,
      db: db,
      api: api,
      cdn: cdn,
      firebaseAuth: firebase,
      hasLocalNotifications: false,
      // notes are there only where keys can be kept
      keyVault: switch (screen) {
        _Screen.coachingNotes ||
        _Screen.coachingFormerClient ||
        _Screen.coachingThreadDevices ||
        _Screen.coachingCheckInEditor ||
        _Screen.coachingOwnFieldDialog ||
        _Screen.coachingCheckInAll ||
        _Screen.coachingCheckInDetail ||
        _Screen.yourDevices ||
        _Screen.yourDevicesPhone ||
        _Screen.recoveryKeyNew ||
        _Screen.recoveryKeyEntry ||
        _Screen.recoveryKeyOffer ||
        // body numbers are sealed under the keys too (#910)
        _Screen.body => MemoryKeyVault(),
        _ => null,
      },
      // the dashboard animates indefinitely — settle would hang on it
      settle: false,
    );
    await tester.pumpTimes();

    switch (screen) {
      case _Screen.profile:
        break;
      case _Screen.muscleMapOffer:
        await tester.ensureVisible(find.byKey(AppKeys.muscleMapOffer));
      case _Screen.muscleMap:
        await tester.ensureVisible(find.byKey(AppKeys.muscleMapCard));
      case _Screen.weeklyLens:
        await tester.ensureVisible(find.byKey(AppKeys.lensShowAll));
      case _Screen.weeklyBalance:
        await tester.ensureVisible(find.text('Balance'));
        await tester.tap(find.text('Balance'));
        await tester.pumpTimes();
      case _Screen.trainingCharts || _Screen.newChartDialog:
        // `_initApp` never gets as far as the charts in a widget test (see
        // dashboard_test.dart), so they are read the way it would
        await Charts.of(tester.element(find.byType(MaterialApp))).init();
        await tester.pumpTimes();
        switch (screen) {
          case _Screen.newChartDialog:
            await tester.ensureVisible(find.text('New chart'));
            await tester.tap(find.text('New chart'));
          default:
            await tester.ensureVisible(find.byTooltip('Period: By week'));
        }
        await tester.pumpTimes();
      case _Screen.upsyncRunning || _Screen.upsyncFailed || _Screen.upsyncDone:
        unawaited(Upsync.of(tester.element(find.byType(MaterialApp))).run('u1'));
      case _Screen.backfillRunning || _Screen.backfillFailed:
        // started the way `_initTrainingData` would, for the same reason the
        // upsync run is started here rather than left to start-up
        unawaited(Backfill.of(tester.element(find.byType(MaterialApp))).run('u1'));
      case _Screen.onboarding:
        // the last screen carries every control the carousel has
        await tester.tapByKey(AppKeys.onboardingNext);
        await tester.pumpTimes(4);
        await tester.tapByKey(AppKeys.onboardingNext);
      case _Screen.noAccountDialog:
        await tester.tapByKey(AppKeys.noAccount);
      case _Screen.login:
        await tester.tapByKey(AppKeys.noAccount);
        await tester.pumpTimes();
        await tester.tapByKey(AppKeys.noAccountLogIn);
      case _Screen.signUp:
        await tester.tapByKey(AppKeys.noAccount);
        await tester.pumpTimes();
        await tester.tapByKey(AppKeys.noAccountLogIn);
        await tester.pumpTimes();
        await tester.tap(find.text('Sign up'));
      case _Screen.recovery:
        await tester.tapByKey(AppKeys.noAccount);
        await tester.pumpTimes();
        await tester.tapByKey(AppKeys.noAccountLogIn);
        await tester.pumpTimes();
        await tester.tap(find.text('Forgot password?'));
      case _Screen.exerciseNoteEditor:
        final exercise = Exercise(name: 'Bench Press', category: .barbell, target: .chest);
        final workout = Workout(name: 'Notes')..add(exercise);
        await Workouts.of(tester.element(find.byType(MaterialApp))).startWorkout(source: .template, template: workout);
        await tester.tapByKey(AppKeys.workoutStack);
        await tester.pumpTimes();
        if (find.byType(WorkoutDetail).evaluate().isEmpty) {
          await tester.tapByKey(WorkoutDetailKeys.startNewWorkout);
        }
        await tester.pumpTimes();
        await tester.tap(find.byKey(WorkoutDetailKeys.exerciseOptionsFor(exercise.id)));
        await tester.pumpTimes();
        await tester.tap(find.text('Add note'));
      case _Screen.workoutNote:
        final workout = Workout(name: 'Legs')
          ..add(_squat)
          ..note = 'Knee is sore, kept it light';
        await Workouts.of(tester.element(find.byType(MaterialApp))).startWorkout(source: .template, template: workout);
        await tester.tapByKey(AppKeys.workoutStack);
        await tester.pumpTimes();
        if (find.byType(WorkoutDetail).evaluate().isEmpty) {
          await tester.tapByKey(WorkoutDetailKeys.startNewWorkout);
        }
        await tester.pumpTimes();
        expect(find.byKey(WorkoutDetailKeys.workoutNote), findsOneWidget);
      case _Screen.pausedWorkout || _Screen.finishAtLastSet:
        final workout = Workout(name: 'Paused')..add(_squat);
        final context = tester.element(find.byType(MaterialApp));
        final workouts = Workouts.of(context);
        await workouts.startWorkout(source: .template, template: workout);
        await tester.tapByKey(AppKeys.workoutStack);
        await tester.pumpTimes();
        if (find.byType(WorkoutDetail).evaluate().isEmpty) {
          await tester.tapByKey(WorkoutDetailKeys.startNewWorkout);
        }
        await tester.pumpTimes();
        if (screen == _Screen.pausedWorkout) {
          await workouts.pause();
          await tester.pumpTimes();
          expect(find.byKey(WorkoutDetailKeys.resume), findsOneWidget);
        } else {
          final exercise = workouts.activeWorkout!.first;
          await workouts.markSetAsComplete(exercise, exercise.first, at: DateTime.utc(2026, 10, 3, 18, 42));
          unawaited(offerFinishAtLastSet(tester.element(find.byType(WorkoutDetail)), workouts));
          await tester.pumpTimes();
          expect(find.byKey(WorkoutDetailKeys.finishAtLastSet), findsOneWidget);
        }
      case _Screen.programWorkout:
        final context = tester.element(find.byType(MaterialApp));
        await Programs.of(context).init();
        final squats = WorkoutExercise(
          starter: ExerciseSet(
            _squat,
            target: SetTarget({.reps: TargetRange.exactly(5), .weight: TargetRange.exactly(77.5)}, share: 0.65, rir: 2),
          ),
        )..add(ExerciseSet(_squat, target: SetTarget({.reps: TargetRange.exactly(5)}, share: 0.6, supplemental: true)));
        await Workouts.of(
          context,
        ).startWorkout(
          source: .program,
          template: Workout.fromExercises([squats], name: 'Day A', programId: 'p1'),
        );
        await tester.tapByKey(AppKeys.workoutStack);
        await tester.pumpTimes();
        if (find.byType(WorkoutDetail).evaluate().isEmpty) {
          await tester.tapByKey(WorkoutDetailKeys.startNewWorkout);
        }
        await tester.pumpTimes();
        expect(find.textContaining('A lighter week'), findsOneWidget);
        expect(find.textContaining('of your max'), findsOneWidget);
      case _Screen.replaceScopeDialog:
        // over a program's workout, as the sheet asks it after a replace
        final context = tester.element(find.byType(MaterialApp));
        await Programs.of(context).init();
        await Workouts.of(context).startWorkout(
          source: .program,
          template: Workout.fromExercises(
            [WorkoutExercise(starter: ExerciseSet(_squat))],
            name: 'Day A',
            programId: 'p1',
          ),
        );
        await tester.tapByKey(AppKeys.workoutStack);
        await tester.pumpTimes();
        if (find.byType(WorkoutDetail).evaluate().isEmpty) {
          await tester.tapByKey(WorkoutDetailKeys.startNewWorkout);
        }
        await tester.pumpTimes();
        unawaited(
          askReplaceInProgram(
            tester.element(find.byType(WorkoutDetail)),
            program: 'Waves',
            from: _squat.name,
            to: _bench.name,
          ),
        );
      case _Screen.setTypeMenu:
        final workout = Workout(name: 'Types')..add(_bench);
        workout.first
          ..add(ExerciseSet(_bench))
          ..first.setType = .warmup;
        await Workouts.of(tester.element(find.byType(MaterialApp))).startWorkout(source: .template, template: workout);
        await tester.tapByKey(AppKeys.workoutStack);
        await tester.pumpTimes();
        if (find.byType(WorkoutDetail).evaluate().isEmpty) {
          await tester.tapByKey(WorkoutDetailKeys.startNewWorkout);
        }
        await tester.pumpTimes();
        await tester.tapByKey(WorkoutDetailKeys.setTypeFor(_bench.id, 1));
        await tester.pumpTimes();
        await tester.tap(find.byTooltip('About Warm-up'));
      case _Screen.setTargetDialog:
        final template = Template.empty(id: 'template-aimed', order: 0)
          ..name = 'Aimed'
          ..add(_bench);
        template.first.first.target = SetTarget({.reps: const TargetRange(min: 6, max: 10)});
        Templates.of(tester.element(find.byType(MaterialApp))).editable = template;
        GoRouter.of(tester.element(find.byType(Navigator).first)).go('/workout/templates');
        await tester.pumpTimes();
        await tester.tapByKey(WorkoutDetailKeys.setTypeFor(_bench.id, 1));
        await tester.pumpTimes();
        await tester.tapByKey(WorkoutDetailKeys.setTarget);
      case _Screen.templateMuscles:
        final template = Template.empty(id: 'template-planned', order: 0)
          ..name = 'Planned'
          ..add(_bench)
          ..add(_squat);
        Templates.of(tester.element(find.byType(MaterialApp))).editable = template;
        GoRouter.of(tester.element(find.byType(Navigator).first)).go('/workout/templates');
        await tester.pumpTimes();
        await tester.tapByKey(AppKeys.templateMusclesToggle);
      case _Screen.setStopwatch:
        final timed = Exercise(name: 'Plank', category: .duration, target: .core);
        final workout = Workout(name: 'Timed')..add(timed);
        workout.first.first.rpe = 8;
        await Workouts.of(tester.element(find.byType(MaterialApp))).startWorkout(source: .template, template: workout);
        await tester.tapByKey(AppKeys.workoutStack);
        await tester.pumpTimes();
        if (find.byType(WorkoutDetail).evaluate().isEmpty) {
          await tester.tapByKey(WorkoutDetailKeys.startNewWorkout);
        }
        await tester.pumpTimes();
        // the dialog, paused: a paused clock holds no timer open past the test
        await tester.tap(find.byIcon(Icons.play_arrow_rounded));
        await tester.pumpTimes();
        await tester.tap(find.text('Pause'));
        await tester.pumpTimes();
      case _Screen.platesOffer || _Screen.plateCalculator:
        final workout = Workout(name: 'Plates')..add(_bench);
        await Workouts.of(tester.element(find.byType(MaterialApp))).startWorkout(source: .template, template: workout);
        await tester.tapByKey(AppKeys.workoutStack);
        await tester.pumpTimes();
        if (find.byType(WorkoutDetail).evaluate().isEmpty) {
          await tester.tapByKey(WorkoutDetailKeys.startNewWorkout);
        }
        await tester.pumpTimes();
        await tester.enterText(find.byKey(WorkoutDetailKeys.weightFor(_bench.id, 1)), '101');
        await tester.pumpTimes();
        if (screen == _Screen.plateCalculator) {
          await tester.tapByKey(WorkoutDetailKeys.platesButton);
          await tester.pumpTimes();
        }
      case _Screen.rpePicker:
        final workout = Workout(name: 'Rated')..add(_bench);
        workout.first.first.rpe = 8;
        await Workouts.of(tester.element(find.byType(MaterialApp))).startWorkout(source: .template, template: workout);
        await tester.tapByKey(AppKeys.workoutStack);
        await tester.pumpTimes();
        if (find.byType(WorkoutDetail).evaluate().isEmpty) {
          await tester.tapByKey(WorkoutDetailKeys.startNewWorkout);
        }
        await tester.pumpTimes();
        await tester.tapByKey(WorkoutDetailKeys.setTypeFor(_bench.id, 1));
        await tester.pumpTimes();
        await tester.tap(find.byTooltip('About RPE'));
      case _Screen.setSidesMenu:
        final row = Exercise(name: 'Muffin Row', category: .dumbbell, target: .back, oneSided: true);
        final workout = Workout(name: 'Sided')..add(row);
        workout.first.first.sides = .left;
        await Workouts.of(tester.element(find.byType(MaterialApp))).startWorkout(source: .template, template: workout);
        await tester.tapByKey(AppKeys.workoutStack);
        await tester.pumpTimes();
        if (find.byType(WorkoutDetail).evaluate().isEmpty) {
          await tester.tapByKey(WorkoutDetailKeys.startNewWorkout);
        }
        await tester.pumpTimes();
        await tester.tapByKey(WorkoutDetailKeys.setTypeFor(row.id, 1));
        await tester.pumpTimes();
        expect(find.byKey(WorkoutDetailKeys.setSidesOption(.left)), findsOneWidget);
      case _Screen.workout:
        await tester.tapByKey(AppKeys.workoutStack);
      case _Screen.programs ||
          _Screen.programPage ||
          _Screen.growthPicker ||
          _Screen.newProgram ||
          _Screen.historyNotToday ||
          _Screen.programLibrary ||
          _Screen.libraryProgram ||
          _Screen.libraryStartDays ||
          _Screen.goEasy ||
          _Screen.skipPage ||
          _Screen.notTodaySheet ||
          _Screen.notTodayOffer:
        await tester.tapByKey(AppKeys.workoutStack);
        await tester.pumpTimes();
        // read here for the reason the upsync run is started here: `_initApp`
        // never gets this far in a widget test
        final context = tester.element(find.byType(MaterialApp));
        final templates = Templates.of(context);
        await Exercises.of(context).init();
        await templates.init();
        templates.notifyListeners();
        await Programs.of(context).init();
        await ProgramLibrary.of(context).ensure();
        await GoEasy.of(context).ensure();
        await tester.pumpTimes();
        switch (screen) {
          case _Screen.programPage:
            await tester.tap(find.descendant(of: find.byKey(AppKeys.programBand('p1')), matching: find.text('Split')));
          case _Screen.growthPicker:
            await tester.tap(find.descendant(of: find.byKey(AppKeys.programBand('p1')), matching: find.text('Split')));
            await tester.pumpTimes();
            final row = find.byKey(AppKeys.programGrowthRow(_bench.id));
            await tester.scrollUntilVisible(row, 200, scrollable: find.byType(Scrollable).first);
            await tester.tap(row);
            await tester.pumpTimes();
            await tester.tapByKey(WorkoutDetailKeys.growthKind('effort'));
          case _Screen.newProgram:
            await tester.tapByKey(AppKeys.programsFromFolder);
            await tester.pumpTimes();
            await tester.tap(find.text('Split').last);
          case _Screen.historyNotToday:
            await tester.tapByKey(AppKeys.historyStack);
            await tester.pumpTimes();
            // the screen is only honest if the day set aside is on it
            expect(find.byKey(AppKeys.historySkip('k1')), findsOneWidget);
          case _Screen.programLibrary || _Screen.libraryProgram || _Screen.libraryStartDays || _Screen.goEasy:
            await tester.scrollUntilVisible(
              find.byKey(AppKeys.libraryEntry),
              200,
              scrollable: find.byType(Scrollable).first,
            );
            await tester.tapByKey(AppKeys.libraryEntry);
            if (screen != _Screen.programLibrary) {
              await tester.pumpTimes();
              await tester.tapByKey(AppKeys.libraryProgram('first_steps'));
            }
            if (screen == _Screen.libraryStartDays) {
              await tester.pumpTimes();
              await tester.tapByKey(AppKeys.libraryStart);
              await tester.pumpTimes();
              // a day picked: Start is disabled until then, and a disabled
              // control is exempt from contrast (WCAG 1.4.3)
              await tester.tap(find.bySemanticsLabel('Monday'));
            }
            if (screen == _Screen.goEasy) {
              await tester.pumpTimes();
              // below the sessions: the program first, then what to go easy on
              await tester.scrollUntilVisible(
                find.byKey(AppKeys.goEasyRow),
                200,
                scrollable: find.byType(Scrollable).last,
              );
              await tester.pumpTimes();
              await tester.tapByKey(AppKeys.goEasyRow);
            }
          case _Screen.skipPage:
            await tester.tapByKey(AppKeys.historyStack);
            await tester.pumpTimes();
            await tester.tapByKey(AppKeys.historySkip('k1'));
            await tester.pumpTimes();
            expect(find.byKey(AppKeys.skipPage), findsOneWidget);
          case _Screen.notTodaySheet:
            await tester.tapByKey(AppKeys.notTodayDay);
            await tester.pumpTimes();
            expect(find.byKey(AppKeys.skipSheet), findsOneWidget);
          case _Screen.notTodayOffer:
            // the screen is only honest if the ask is on it
            expect(find.byKey(AppKeys.notTodayOffer), findsOneWidget);
          default:
            break;
        }
      case _Screen.workoutDone:
        final context = tester.element(find.byType(MaterialApp));
        await Workouts.of(context).startWorkout(source: .template, template: _done);
        await tester.pumpTimes();
        final id = Workouts.of(context).activeWorkout!.id;
        GoRouter.of(tester.element(find.byType(Navigator).first)).go('/done?workoutId=$id');
        await tester.pumpTimes();
        // the rows are only honest if the badges are what they checked
        expect(find.textContaining(RegExp(r'^was \d')), findsOneWidget);
        expect(find.text('first record'), findsOneWidget);
      case _Screen.programDone:
        final context = tester.element(find.byType(MaterialApp));
        await Programs.of(context).init();
        final bench = WorkoutExercise(starter: ExerciseSet(_bench, weight: 95, reps: 5)..isCompleted = true);
        await Workouts.of(context).startWorkout(
          source: .program,
          template: Workout.fromExercises([bench], name: 'Day A', programId: 'p1'),
        );
        await tester.pumpTimes();
        final workout = Workouts.of(context).activeWorkout!;
        GoRouter.of(tester.element(find.byType(Navigator).first)).go('/done?workoutId=${workout.id}');
        await tester.pumpTimes();
        unawaited(Programs.of(context).grow(workout));
        await tester.pumpTimes();
        // the row is only honest if it is the move it checked
        expect(find.textContaining('next time'), findsOneWidget);
        expect(find.textContaining('Keep'), findsOneWidget);
      case _Screen.pastWorkoutsOffer:
        // a month back, so last month is drawn too: a past day to tap even
        // on the first of the month
        final older = _unsynced()..start = DateTime.now().subtract(const Duration(days: 40));
        when(db.getWorkoutHistory(any)).thenAnswer((_) async => [older]);
        when(api.getWorkouts(any, pageSize: anyNamed('pageSize'), since: anyNamed('since')))
            .thenAnswer((_) async => [older]);
        await tester.tapByKey(AppKeys.historyStack);
        await tester.pumpTimes();
        Preferences.of(tester.element(find.byType(MaterialApp))).setHistoryView(.calendar);
        await tester.pumpTimes();
        await tester.tap(find.bySemanticsLabel(RegExp(r', log a workout on this day$')).first);
        await tester.pumpTimes();
        expect(find.byKey(AppKeys.pastWorkoutsOffer), findsOneWidget);
      case _Screen.calendarDay || _Screen.calendarTemplates || _Screen.calendarWorkouts:
        // both early today, so the two can never fall either side of midnight
        final today = DateTime.now();
        final first = _unsynced()..start = DateTime(today.year, today.month, today.day, 0, 1);
        final second = _unsynced()..start = DateTime(today.year, today.month, today.day, 0, 2);
        when(db.getWorkoutHistory(any)).thenAnswer((_) async => [second, first]);
        when(api.getWorkouts(any, pageSize: anyNamed('pageSize'), since: anyNamed('since')))
            .thenAnswer((_) async => [second, first]);
        await tester.tapByKey(AppKeys.historyStack);
        await tester.pumpTimes();
        when(db.getTemplates(any)).thenAnswer((_) async => [_session('t1', 0, 'Push')]);
        await Templates.of(tester.element(find.byType(MaterialApp))).init();
        await tester.pumpTimes();
        Preferences.of(tester.element(find.byType(MaterialApp))).setHistoryView(.calendar);
        await tester.pumpTimes();
        await tester.tap(find.bySemanticsLabel(RegExp(r', 2 workouts$')));
        await tester.pumpTimes();
        // the screen is only honest if the list is open on it: today's two
        // workouts, and starting another (#618), from a template or a past
        // workout too (#737)
        expect(find.byType(PopupMenuItem<Object>), findsNWidgets(5));
        expect(find.byKey(AppKeys.calendarStart), findsOneWidget);
        if (screen == .calendarTemplates) {
          await tester.tap(find.byKey(AppKeys.calendarFromTemplate));
          await tester.pumpTimes();
          expect(find.byKey(AppKeys.makeFromTemplate('t1')), findsOneWidget);
        }
        if (screen == .calendarWorkouts) {
          await tester.tap(find.byKey(AppKeys.calendarFromWorkout));
          await tester.pumpTimes();
          expect(find.byKey(AppKeys.makeFromWorkout(first.id)), findsOneWidget);
        }
      case _Screen.historyCompact:
        final completed = Workout.fromJson(_unsynced().toMap());
        when(db.getWorkoutHistory(any)).thenAnswer((_) async => [completed]);
        when(api.getWorkouts(any, pageSize: anyNamed('pageSize'), since: anyNamed('since')))
            .thenAnswer((_) async => [completed]);
        Preferences.of(tester.element(find.byType(MaterialApp))).setHistoryDensity(.compact);
        await tester.tapByKey(AppKeys.historyStack);
        await tester.pumpTimes();
        expect(find.byKey(AppKeys.compactWorkout(completed.id)), findsOneWidget);
      case _Screen.historyActionsMenu:
        final completed = Workout.fromJson(_unsynced().toMap());
        when(db.getWorkoutHistory(any)).thenAnswer((_) async => [completed]);
        when(api.getWorkouts(any, pageSize: anyNamed('pageSize'), since: anyNamed('since')))
            .thenAnswer((_) async => [completed]);
        await tester.tapByKey(AppKeys.historyStack);
        await tester.pumpTimes();
        await tester.tapByKey(AppKeys.headerMore);
        await tester.pumpTimes();
        expect(find.byType(PopupMenuItem<HeaderAction>), findsWidgets);
      case _Screen.historyFilterMenu || _Screen.historyFilterTemplates || _Screen.historyFiltered:
        // of a template, so there is a way to them
        final completed = Workout.fromJson({..._unsynced().toMap(), 'templateId': 't1'});
        when(db.getWorkoutHistory(any)).thenAnswer((_) async => [completed]);
        when(api.getWorkouts(any, pageSize: anyNamed('pageSize'), since: anyNamed('since')))
            .thenAnswer((_) async => [completed]);
        await tester.tapByKey(AppKeys.historyStack);
        await tester.pumpTimes();
        if (screen == _Screen.historyFilterMenu) {
          await tester.tapByKey(AppKeys.historyFilter);
          await tester.pumpTimes();
          expect(find.byType(CheckedPopupMenuItem<MuscleGroupKey>), findsNWidgets(10));
        } else if (screen == _Screen.historyFilterTemplates) {
          final context = tester.element(find.byType(MaterialApp));
          final (templates, programs) = (Templates.of(context), Programs.of(context));
          await templates.init();
          await programs.init();
          await tester.pumpTimes();
          await tester.tapByKey(AppKeys.historyFilter);
          await tester.pumpTimes();
          await tester.tapByKey(AppKeys.historyFilterAxis('templates'));
          await tester.pumpTimes();
          expect(find.byKey(AppKeys.historyFilterTemplate('t1')), findsOneWidget);
        } else {
          // a group nothing here trained: the chips, and nothing matches
          HistoryFilter.of(tester.element(find.byType(MaterialApp)))
            ..toggle(.neck)
            ..toggleTemplate('t1')
            ..from = DateTime(2026)
            ..until = DateTime(2026, 2);
          await tester.pumpTimes();
          expect(find.byKey(AppKeys.historyFilterChips), findsOneWidget);
          expect(find.byKey(AppKeys.historyFilterEmpty), findsOneWidget);
        }
      case _Screen.calendar || _Screen.calendarMonth:
        final completed = Workout.fromJson(_unsynced().toMap());
        // three months, so the paged one's arrows are both there
        final rows = [
          completed,
          for (final days in [31, 62])
            Workout.fromJson({
              ..._unsynced().toMap(),
              'id': 'earlier-$days',
              'start': completed.start.subtract(Duration(days: days)).toIso8601String(),
              'end': completed.start.subtract(Duration(days: days)).add(const Duration(hours: 1)).toIso8601String(),
            }),
        ];
        when(db.getWorkoutHistory(any)).thenAnswer((_) async => rows);
        when(api.getWorkouts(any, pageSize: anyNamed('pageSize'), since: anyNamed('since')))
            .thenAnswer((_) async => rows);
        await tester.tapByKey(AppKeys.historyStack);
        await tester.pumpTimes();
        Preferences.of(tester.element(find.byType(MaterialApp))).setHistoryView(
          screen == .calendarMonth ? .month : .calendar,
        );
        await tester.pumpTimes();
        if (screen == _Screen.calendarMonth) {
          await tester.tapByKey(AppKeys.calendarPreviousMonth);
          await tester.pumpTimes();
        }
      case _Screen.history:
        await tester.tapByKey(AppKeys.historyStack);
      case _Screen.pastWorkoutTimes || _Screen.pastWorkoutEditor:
        final context = tester.element(find.byType(MaterialApp));
        await Exercises.of(context).init();
        await tester.tapByKey(AppKeys.historyStack);
        await tester.pumpTimes();
        await tester.tapByKey(AppKeys.logPastWorkout);
        await tester.pumpTimes();
        expect(find.text('When was it?'), findsOneWidget);
        if (screen == _Screen.pastWorkoutEditor) {
          await tester.tap(find.text('Next'));
          await tester.pumpTimes();
          await tester.tapByKey(WorkoutDetailKeys.addExercises);
          await tester.pumpTimes();
          await tester.tap(find.text('Bench Press').last);
          await tester.pumpTimes();
          await tester.tapByKey(WorkoutDetailKeys.addExerciseButton);
          await tester.pumpTimes();
          await tester.enterText(find.byKey(WorkoutDetailKeys.weightFor(_bench.id, 1)), '100');
          await tester.enterText(find.byKey(WorkoutDetailKeys.repsFor(_bench.id, 1)), '5');
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pumpTimes();
          expect(find.text('Log workout'), findsOneWidget);
        }
      case _Screen.entryReviewOffer || _Screen.entryReview:
        // read here for the reason the upsync run is started here: `_initApp`
        // never gets this far in a widget test
        await Anomalies.of(tester.element(find.byType(MaterialApp))).init();
        await tester.tapByKey(AppKeys.historyStack);
        await tester.pumpTimes();
        if (screen == _Screen.entryReviewOffer) {
          expect(find.byKey(AppKeys.entryReviewOffer), findsOneWidget);
        } else {
          await tester.tapByKey(AppKeys.entryReviewButton);
          await tester.pumpTimes();
          expect(find.byKey(AppKeys.anomalyRow('a2')), findsOneWidget);
        }
      case _Screen.exercises:
        await tester.tapByKey(AppKeys.exercisesStack);
      case _Screen.exercisesGrouped:
        // the catalog the way start-up would read it (see the upsync case)
        unawaited(Exercises.of(tester.element(find.byType(MaterialApp))).init());
        await tester.pumpTimes();
        await tester.tapByKey(AppKeys.exercisesStack);
        await tester.pumpTimes();
        // Legs folded, Chest open onto its one exercise
        expect(find.text('Legs'), findsOneWidget);
        expect(find.text(_squat.name), findsNothing);
        expect(find.text(_bench.name), findsOneWidget);
      case _Screen.settings || _Screen.settingsPhone || _Screen.anonymousSettings:
        await tester.tap(find.byIcon(Icons.settings_rounded));
      case _Screen.recaps:
        // at this width a month opens beside the list (#687), with its close
        GoRouter.of(tester.element(find.byType(Navigator).first)).go('/profile/recaps?month=2026-09');
        await tester.pumpTimes();
        expect(find.widgetWithText(ListTile, 'September 2026'), findsOneWidget);
        expect(find.byKey(AppKeys.monthlyReport), findsOneWidget);
        expect(find.byKey(AppKeys.closeDetail), findsOneWidget);
      case _Screen.body:
        GoRouter.of(tester.element(find.byType(Navigator).first)).go('/profile/body');
        await tester.pumpTimes();
        expect(find.byKey(AppKeys.bodyPage), findsOneWidget);
      case _Screen.recapsPhone:
        GoRouter.of(tester.element(find.byType(Navigator).first)).go('/profile/recaps');
        await tester.pumpTimes();
        expect(find.widgetWithText(ListTile, 'September 2026'), findsOneWidget);
        expect(find.byKey(AppKeys.monthlyReport), findsNothing);
      case _Screen.monthlyReport:
        GoRouter.of(tester.element(find.byType(Navigator).first)).go('/profile/recaps/2026-09');
        await tester.pumpTimes();
        expect(find.byKey(AppKeys.monthlyReport), findsOneWidget);
      case _Screen.pushSettings:
        GoRouter.of(tester.element(find.byType(Navigator).first)).go('/profile/settings/notifications');
        await tester.pumpTimes();
        expect(find.byType(PushSettingsPage), findsOneWidget);
        expect(find.text('Messages'), findsOneWidget);
      case _Screen.yourDevices || _Screen.yourDevicesPhone:
        GoRouter.of(tester.element(find.byType(Navigator).first)).go('/profile/settings/devices');
        await tester.pumpTimes();
        expect(find.byType(YourDevicesPage), findsOneWidget);
        expect(find.byKey(AppKeys.compareCodes('01a1e000-0000-7000-8000-00000000ab12')), findsOneWidget);
        // the recovery key's row, with its one action (#764)
        expect(find.byKey(AppKeys.recoveryAction), findsOneWidget);
      case _Screen.recoveryKeyNew:
        GoRouter.of(tester.element(find.byType(Navigator).first)).go('/profile/settings/devices');
        await tester.pumpTimes();
        await tester.tapByKey(AppKeys.recoveryAction);
        await tester.pumpTimes();
        expect(find.byKey(AppKeys.recoveryKeyShown), findsOneWidget);
        expect(find.byKey(AppKeys.recoveryKeyCopy), findsOneWidget);
        expect(find.byKey(AppKeys.recoveryKeySaved), findsOneWidget);
      case _Screen.recoveryKeyEntry:
        GoRouter.of(tester.element(find.byType(Navigator).first)).go('/profile/settings/devices');
        await tester.pumpTimes();
        await tester.tapByKey(AppKeys.recoveryAction);
        await tester.pumpTimes();
        expect(find.byKey(AppKeys.recoveryKeyField), findsOneWidget);
        expect(find.byKey(AppKeys.recoveryKeyRestore), findsOneWidget);
      case _Screen.recoveryKeyOffer:
        unawaited(offerRecoveryKey(tester.element(find.byType(Navigator).first)));
        await tester.pumpTimes();
        expect(find.byKey(AppKeys.recoveryOffer), findsOneWidget);
      case _Screen.features:
        await tester.tap(find.byIcon(Icons.settings_rounded));
        await tester.pumpTimes();
        await tester.ensureVisible(find.byKey(AppKeys.features));
        await tester.tapByKey(AppKeys.features);
        await tester.pumpTimes();
        // the muscle map's section: a jump on a phone, the pick on a tablet
        await tester.tapByKey(AppKeys.featuresJump('profile'));
        await tester.pumpTimes(25);
        expect(find.byKey(const ValueKey('feature-muscleMap-options'), skipOffstage: false), findsOneWidget);
      case _Screen.people:
        await tester.tap(find.byIcon(Icons.settings_rounded));
        await tester.pumpTimes();
        await tester.ensureVisible(find.byKey(AppKeys.people));
        await tester.tapByKey(AppKeys.people);
        await tester.pumpTimes();
        expect(find.byKey(AppKeys.yourCoachShare('c1', 'assistant'), skipOffstage: false), findsOneWidget);
      case _Screen.accountManagement:
        await tester.tap(find.byIcon(Icons.settings_rounded));
        await tester.pumpTimes();
        await tester.tap(find.text('Manage account'));
      case _Screen.moveHistoryDialog:
        // the catalog the way start-up would read it (see the upsync case)
        unawaited(Exercises.of(tester.element(find.byType(MaterialApp))).init());
        await tester.pumpTimes();
        await tester.tapByKey(AppKeys.exercisesStack);
        await tester.pumpTimes();
        await tester.tap(find.text(_bench.name));
        await tester.pumpTimes();
        // the detail pane's, beside the library's own options
        await tester.tap(find.byTooltip('Exercise options').last);
        await tester.pumpTimes();
        await tester.tap(find.text('Move history to…'));
        await tester.pumpTimes();
        await tester.tap(find.text(_squat.name).last);
      case _Screen.addExercisesPicker:
        await Exercises.of(tester.element(find.byType(MaterialApp))).init();
        await tester.tapByKey(AppKeys.workoutStack);
        await tester.pumpTimes();
        await tester.tapByKey(WorkoutDetailKeys.startNewWorkout);
        await tester.pumpTimes();
        await tester.tapByKey(WorkoutDetailKeys.addExercises);
        await tester.pumpTimes();
        expect(find.byKey(WorkoutDetailKeys.libraryOptions), findsOneWidget);
      case _Screen.archivedExercisesDialog:
        await Exercises.of(tester.element(find.byType(MaterialApp))).init();
        await tester.tapByKey(AppKeys.workoutStack);
        await tester.pumpTimes();
        await tester.tapByKey(WorkoutDetailKeys.startNewWorkout);
        await tester.pumpTimes();
        await tester.tapByKey(WorkoutDetailKeys.addExercises);
        await tester.pumpTimes();
        await tester.tapByKey(WorkoutDetailKeys.libraryOptions);
        await tester.pumpTimes();
        await tester.tap(find.text('Show archived'));
        await tester.pumpTimes();
        expect(find.text('Archived exercises'), findsOneWidget);
      case _Screen.newExerciseDialog:
        await tester.tapByKey(AppKeys.exercisesStack);
        await tester.pumpTimes();
        await tester.tap(find.byTooltip('Exercise options'));
        await tester.pumpTimes();
        await tester.tap(find.text('New exercise'));
      case _Screen.eraseDataDialog:
        await tester.tap(find.byIcon(Icons.settings_rounded));
        await tester.pumpTimes();
        await tester.tapByKey(AppKeys.eraseData);
      case _Screen.importData:
        await tester.tap(find.byIcon(Icons.settings_rounded));
        await tester.pumpTimes();
        await tester.tap(find.byIcon(Icons.upload_file_rounded));
      case _Screen.importRpeOffer:
        await tester.tap(find.byIcon(Icons.settings_rounded));
        await tester.pumpTimes();
        await tester.tap(find.byIcon(Icons.upload_file_rounded));
        await tester.pumpTimes();
        await tester.tap(find.text('Choose file'));
        await tester.pumpTimes();
        await tester.ensureVisible(find.byKey(AppKeys.rpeImportOffer));
      case _Screen.exportData:
        await tester.tap(find.byIcon(Icons.settings_rounded));
        await tester.pumpTimes();
        await tester.tapByKey(AppKeys.exportData);
      case _Screen.apiTokens || _Screen.newApiToken || _Screen.apiTokenRevealed || _Screen.revokeApiTokenDialog:
        await tester.tap(find.byIcon(Icons.settings_rounded));
        await tester.pumpTimes();
        await tester.ensureVisible(find.byKey(AppKeys.developerApi));
        await tester.tapByKey(AppKeys.developerApi);
        await tester.pumpTimes();
        switch (screen) {
          case _Screen.newApiToken || _Screen.apiTokenRevealed:
            await tester.tapByKey(AppKeys.newApiToken);
            await tester.pumpTimes();
            if (screen == _Screen.apiTokenRevealed) {
              await tester.enterText(find.byKey(AppKeys.apiTokenName), 'My sheet');
              await tester.pumpTimes();
              await tester.tapByKey(AppKeys.createApiToken);
            }
          case _Screen.revokeApiTokenDialog:
            await tester.tapByKey(AppKeys.revokeApiToken(_liveToken.id));
          default:
            break;
        }
      case _Screen.coachingClients ||
          _Screen.coachingActivity ||
          _Screen.coachingClient ||
          _Screen.coachingCheckInEditor ||
          _Screen.coachingOwnFieldDialog ||
          _Screen.coachingCheckInAll ||
          _Screen.coachingCheckInDetail ||
          _Screen.coachingFormerClient ||
          _Screen.coachingReview ||
          _Screen.coachingClientCopy ||
          _Screen.coachingMessages ||
          _Screen.coachingThread ||
          _Screen.coachingThreadDevices ||
          _Screen.coachingNotes ||
          _Screen.coachingPrograms ||
          _Screen.coachingProgram ||
          _Screen.coachingSendDialog ||
          _Screen.coachingSessionButtons ||
          _Screen.coachingSessionTemplates ||
          _Screen.coachingMe ||
          _Screen.coachingInviteDialog:
        await tester.tapByKey(AppKeys.coachingButton);
        await tester.pumpTimes();
        await tester.tapByKey(coaching[screen]!);
        await tester.pumpTimes();
        if (screen == _Screen.coachingActivity) {
          await tester.tapByKey(AppKeys.coachingActivityView);
          await tester.pumpTimes();
        }
        if (screen == _Screen.coachingClient ||
            screen == _Screen.coachingCheckInEditor ||
            screen == _Screen.coachingOwnFieldDialog ||
            screen == _Screen.coachingCheckInAll ||
            screen == _Screen.coachingCheckInDetail ||
            screen == _Screen.coachingNotes ||
            screen == _Screen.coachingReview ||
            screen == _Screen.coachingClientCopy) {
          await tester.tapByKey(AppKeys.coachingClient('c-sam'));
          await tester.pumpTimes();
        }
        if (screen == _Screen.coachingCheckInEditor || screen == _Screen.coachingOwnFieldDialog) {
          await tester.ensureVisible(find.byKey(AppKeys.coachingCheckInAsk));
          await tester.tapByKey(AppKeys.coachingCheckInAsk);
          await tester.pumpTimes();
          expect(find.byKey(AppKeys.coachingCheckInEditor), findsOneWidget);
        }
        if (screen == _Screen.coachingOwnFieldDialog) {
          await tester.ensureVisible(find.byKey(AppKeys.coachingCheckInAddField));
          await tester.tapByKey(AppKeys.coachingCheckInAddField);
          await tester.pumpTimes();
          expect(find.byKey(AppKeys.coachingCheckInFieldName), findsOneWidget);
        }
        if (screen == _Screen.coachingCheckInAll) {
          await tester.ensureVisible(find.byKey(AppKeys.coachingCheckInAll));
          await tester.tapByKey(AppKeys.coachingCheckInAll);
          await tester.pumpTimes();
          expect(find.byType(BottomSheet), findsOneWidget);
        }
        if (screen == _Screen.coachingCheckInDetail) {
          // the newest, sealed on Sam's phone, whose thread key came here
          final phone = SamPhone();
          addTearDown(phone.dispose);
          await _untilDone(tester, phone.start);
          _samDevices['sam'] = phone.device;
          final context = tester.element(find.byType(Scaffold).first);
          final own = await _untilDone(tester, () => api.getCryptoDevices(userId: 'u1'));
          final sealed = await _untilDone(
            tester,
            () => phone.seal(
              'k8',
              values: {const KnownField(.bodyWeight): 63.2},
              sentAt: DateTime.utc(2026, 12, 8),
              threadId: 't-sam',
            ),
          );
          await _untilDone(tester, () => phone.shareWith(api, coach: 'u1', devices: own.devices, threadId: 't-sam'));
          await _untilDone(tester, DeviceKeys.of(context).receive);
          final sent = [
            for (final day in Iterable<int>.generate(7, (index) => index + 1))
              CheckIn(
                id: 'k$day',
                connectionId: 'c-sam',
                clientId: 'sam',
                content: 'sealed',
                sentAt: DateTime.utc(2026, 12, day),
                updatedAt: DateTime.utc(2026, 12, day),
              ),
            sealed,
          ];
          when(api.getCheckIns(any, since: anyNamed('since'), limit: anyNamed('limit'))).thenAnswer(
            (_) async => CheckInChanges(checkIns: sent, deleted: const [], cursor: 'c', hasMore: false),
          );
          when(db.getCheckIns(any)).thenAnswer(
            (_) async => [for (final each in sent) (checkIn: each, pending: false, deleted: false)],
          );
          await _untilDone(tester, () => CheckIns.of(context).load(again: true));
          await tester.pumpTimes();
          final row = find.byKey(AppKeys.coachingCheckIn('k8'));
          await tester.ensureVisible(row);
          await tester.tap(row);
          await tester.pumpTimes();
          expect(find.byKey(AppKeys.coachingCheckInDetail), findsOneWidget);
        }
        if (screen == _Screen.coachingFormerClient) {
          await tester.ensureVisible(find.byKey(AppKeys.coachingFormerClients));
          await tester.tapByKey(AppKeys.coachingFormerClients);
          await tester.pumpTimes();
          await tester.tapByKey(AppKeys.coachingClient('c-old'));
          await tester.pumpTimes();
        }
        if (screen == _Screen.coachingNotes) {
          // beside the client on a page this wide (#693): a menu where the
          // test font leaves no room for the segments
          if (find.byKey(AppKeys.coachingBesideMenu).evaluate().isNotEmpty) {
            await tester.tapByKey(AppKeys.coachingBesideMenu);
            await tester.pumpTimes();
          }
          await tester.tapByKey(AppKeys.coachingBesideTab('notes'));
          await tester.pumpTimes();
        }
        if (screen == _Screen.coachingThread || screen == _Screen.coachingThreadDevices) {
          await tester.tapByKey(AppKeys.inboxThread('t-sam'));
          await tester.pumpTimes();
        }
        if (screen == _Screen.coachingThreadDevices) {
          await tester.tapByKey(AppKeys.threadMenu);
          await tester.pumpTimes();
          await tester.tapByKey(AppKeys.threadDevices);
          await tester.pumpTimes();
          // honest only with a device listed and its comparison offered
          expect(find.byKey(AppKeys.messagesDevice(_samDevice)), findsOneWidget);
          expect(find.byKey(AppKeys.compareCodes(_samDevice)), findsOneWidget);
        }
        if (screen == _Screen.coachingClientCopy) {
          await tester.tapByKey(AppKeys.coachingClientProgram);
          await tester.pumpTimes();
        }
        if (screen == _Screen.coachingReview) {
          await tester.tapByKey(AppKeys.coachingClientWorkout('w1'));
          await tester.pumpTimes();
        }
        if (screen == _Screen.coachingProgram ||
            screen == _Screen.coachingSendDialog ||
            screen == _Screen.coachingSessionButtons ||
            screen == _Screen.coachingSessionTemplates) {
          await tester.tapByKey(AppKeys.coachingLibraryProgram('p1'));
          await tester.pumpTimes();
        }
        if (screen == _Screen.coachingSessionButtons || screen == _Screen.coachingSessionTemplates) {
          // the coach's own templates, which start-up reads after a catalog
          // this harness never reads
          // one of them named and not yet written: greyed, with nothing to copy
          when(db.getTemplates(any)).thenAnswer(
            (_) async => [
              _session('t1', 0, 'Push'),
              _session('t2', 1, 'Pull'),
              Template.empty(id: 't3', order: 2)..name = 'Someday',
            ],
          );
          await Templates.of(tester.element(find.byType(MaterialApp))).init();
          await tester.pumpTimes();
          await tester.ensureVisible(find.byKey(AppKeys.coachingSessionFromTemplate));
          await tester.pumpTimes();
          // the screen is only honest with both buttons on it, then the list
          expect(find.byKey(AppKeys.coachingSessionFromTemplate), findsOneWidget);
        }
        if (screen == _Screen.coachingSessionTemplates) {
          await tester.tapByKey(AppKeys.coachingSessionFromTemplate);
          await tester.pumpTimes();
          expect(find.byKey(AppKeys.coachingSessionTemplate('t1')), findsOneWidget);
          expect(find.byKey(AppKeys.coachingSessionTemplate('t3')), findsOneWidget);
        }
        if (screen == _Screen.coachingSendDialog) {
          await tester.tapByKey(AppKeys.coachingSendProgram);
          await tester.pumpTimes();
          await tester.tapByKey(AppKeys.coachingSendTo('c-pip'));
          await tester.pumpTimes();
        }
        if (screen == _Screen.coachingInviteDialog) {
          await tester.tapByKey(AppKeys.coachingInvite);
          await tester.pumpTimes();
          await tester.enterText(find.byKey(AppKeys.coachingInviteName), 'Biscuit');
          await tester.pumpTimes();
        }
      case _Screen.invitation:
        GoRouter.of(tester.element(find.byType(Navigator).first)).go('/invite.html?t=t1');
        await tester.pumpTimes();
      case _Screen.whatsNew:
        // rootBundle caches each load's future, and one cached under an
        // earlier test's fake clock never delivers to a later test
        rootBundle.clear();
        await tester.tap(find.byIcon(Icons.settings_rounded));
        await tester.pumpTimes();
        await tester.scrollUntilVisible(
          find.byKey(AppKeys.whatsNew),
          200,
          scrollable: find.descendant(of: find.byType(SettingsPage), matching: find.byType(Scrollable)).first,
        );
        await tester.ensureVisible(find.byKey(AppKeys.whatsNew));
        await tester.pumpTimes();
        await tester.tapByKey(AppKeys.whatsNew);
        await tester.pumpTimes();
        // the notes are real asset I/O, which fake time never advances
        final notes = find.descendant(of: find.byType(WhatsNewPage), matching: find.byType(Card));
        for (final _ in Iterable.generate(50)) {
          if (notes.evaluate().isNotEmpty) break;
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await tester.pump();
        }
        expect(notes, findsWidgets);
      case _Screen.restTimers:
        final context = tester.element(find.byType(MaterialApp));
        // started here for the reason the upsync run is: `_initApp` never gets
        // this far in a widget test, and the page waits on the catalog. The
        // local read alone initializes it; the sync behind it is not awaited.
        unawaited(Exercises.of(context).init());
        await tester.pumpTimes();
        final timers = Timers.of(context);
        await timers.setRestTimer(_bench.id, 90);
        await tester.tap(find.byIcon(Icons.settings_rounded));
        await tester.pumpTimes();
        await tester.scrollUntilVisible(
          find.byKey(AppKeys.restTimers),
          200,
          scrollable: find.descendant(of: find.byType(SettingsPage), matching: find.byType(Scrollable)).first,
        );
        await tester.pumpTimes();
        await tester.tapByKey(AppKeys.restTimers);
        await tester.pumpTimes();
        // the page's own rows: beside it at this width, Settings' list has its own
        expect(
          find.descendant(of: find.byType(RestTimersPage), matching: find.byType(ListTile)),
          findsNWidgets(RestKind.values.length + 1),
        );
    }
    await tester.pumpTimes();
  }

  // One test per matrix entry and preset. Contrast is a property of a
  // preset's tokens, so those guidelines sweep every preset; tap targets and
  // labels are geometry and run once.
  bool everyPreset(_Guideline guideline, String? reason) => guideline.rule == textContrastGuideline && reason == null;
  final cases = [
    for (final (screen, guideline, reason) in _matrix)
      for (final preset in switch (everyPreset(guideline, reason)) {
        true => Preset.values,
        false => const [Preset.forge],
      })
        (screen, guideline, reason, preset),
  ];
  final mine = cases.indexed.where((each) => each.$1 % _shards == shard).map((each) => each.$2);

  for (final (screen, guideline, reason, preset) in mine) {
    final description = switch (reason) {
      String r => '${screen.name} meets ${guideline.name} (skipped: $r)',
      null => '${screen.name} meets ${guideline.name}',
    };
    final suffix = switch (everyPreset(guideline, reason)) {
      true => ' in ${preset.name}',
      false => '',
    };
    testWidgets(
      '$description$suffix',
      (tester) async {
        await pumpTo(tester, screen);

        final theme = AppTheme.of(tester.element(find.byType(MaterialApp)));
        theme.preset = preset;
        if (guideline.isDark) {
          theme.toDark();
        }
        await tester.pumpTimes();

        final handle = tester.ensureSemantics();
        await expectLater(tester, meetsGuideline(guideline.rule));
        handle.dispose();
      },
      skip: reason != null,
    );
  }
}

/// Sam's devices, as the coach's keys list them: Sam's phone, once a test
/// starts one.
final _samDevices = <String, CryptoDevice>{};

const _samDevice = '01a1e000-0000-7000-8000-00000000cd34';

/// Runs [work] on the test's clock until it is done.
Future<T> _untilDone<T>(WidgetTester tester, Future<T> Function() work) async {
  T? result;
  var done = false;
  unawaited(work().then((value) => result = value).whenComplete(() => done = true));
  for (var i = 0; i < 50 && !done; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(done, isTrue);
  return result as T;
}

/// Device keys that publish and run, the account's own device listed with
/// [others], each under the account it is of.
void _stubKeys(MockApi api, Map<String, CryptoDevice> others) {
  CryptoDevice? published;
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
    (invocation) async => published = CryptoDevice(
      id: invocation.namedArguments[#id] as String,
      userId: 'u1',
      identityKey: invocation.namedArguments[#identityKey] as String,
      signingKey: invocation.namedArguments[#signingKey] as String,
      fallbackKey: invocation.namedArguments[#fallbackKey] as String,
      createdAt: DateTime.utc(2026, 10, 1),
    ),
  );
  when(api.addOneTimeKeys(any, any)).thenAnswer((_) async => 50);
  when(api.countOneTimeKeys(any)).thenAnswer((_) async => 50);
  when(api.getKeyQueue(any)).thenAnswer((_) async => []);
  when(api.getCryptoDevices(userId: anyNamed('userId'))).thenAnswer((invocation) async {
    final userId = invocation.namedArguments[#userId] as String? ?? 'u1';
    return CryptoDevices([
      if (userId == 'u1') ?published,
      for (final each in others.values)
        if (each.userId == userId) each,
    ]);
  });
}

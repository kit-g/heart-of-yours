import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show PageStorageKey;

abstract final class AppKeys {
  const new _();

  static const profileStack = Key('AppFrame.profileStack');
  static const workoutStack = Key('AppFrame.workoutStack');
  static const keepAwakeBadge = Key('AppFrame.keepAwakeBadge');
  static const historyStack = Key('AppFrame.historyStack');
  static const exercisesStack = Key('AppFrame.exercisesStack');
  static const exercisePicker = Key('AppFrame.exercisePicker');

  /// The navigation rail, present only in the wide layout. Its absence is how a
  /// test tells it is looking at the compact frame.
  static const navigationRail = Key('AppFrame.navigationRail');

  /// The button whose menu holds a header's actions that do not fit (#826).
  static const headerMore = Key('Header.more');

  /// History's switch between its views, a view in its menu, and the calendar
  /// itself (#609, #739).
  static const historyViewSwitch = Key('History.view.switch');
  static Key historyViewChoice(String view) => Key('History.view.$view');

  /// The calendar a month at a time (#739): the month shown, the ways to the
  /// ones beside it, and the date picker.
  static const calendarMonthTitle = Key('History.calendar.month');
  static const calendarPreviousMonth = Key('History.calendar.previous');
  static const calendarNextMonth = Key('History.calendar.next');
  static const calendarGoToDate = Key('History.calendar.goToDate');

  /// A calendar day's list (#618): start a workout today, log one on the day.
  static const calendarStart = Key('History.calendar.start');
  static const calendarPlanFromTemplate = Key('History.calendar.planFromTemplate');
  static const calendarPlanFromScratch = Key('History.calendar.planFromScratch');
  static const dayPlansOffer = ValueKey('dayPlansOffer');
  static const dayPlansAccept = ValueKey('dayPlansAccept');
  static const dayPlansDecline = ValueKey('dayPlansDecline');
  static const dayPlanSheet = Key('DayPlan.sheet');
  static const dayPlanEdit = Key('DayPlan.edit');
  static const dayPlanMenu = Key('DayPlan.menu');
  static const dayPlanMove = Key('DayPlan.move');
  static const dayPlanRemove = Key('DayPlan.remove');
  static const dayPlanStart = Key('DayPlan.start');
  static const plannedToday = Key('Workout.plannedToday');
  static const plannedTodayStart = Key('Workout.plannedToday.start');
  static const plannedTodayMove = Key('Workout.plannedToday.move');
  static const calendarLog = Key('History.calendar.log');

  /// And what either is made from (#737): the ways in, the lists they open,
  /// and a row of one.
  static const calendarFromTemplate = Key('History.calendar.fromTemplate');
  static const calendarFromWorkout = Key('History.calendar.fromWorkout');
  static const templateChoices = Key('History.calendar.templates');
  static const workoutChoices = Key('History.calendar.workouts');
  static Key makeFromTemplate(String id) => Key('History.calendar.template.$id');
  static Key makeFromWorkout(String id) => Key('History.calendar.workout.$id');
  static const historyCalendar = Key('History.calendar');
  static const historyViewSetting = Key('Settings.historyView');
  static const historyDensitySetting = Key('Settings.historyDensity');

  /// A workout's compact card in History (#611), and its line of muscle
  /// groups.
  static Key compactWorkout(String workoutId) => Key('History.compact.$workoutId');
  static Key compactWorkoutGroups(String workoutId) => Key('History.compact.$workoutId.groups');

  /// History's muscle-group filter (#610): the button, a group in its menu,
  /// the chips of the groups set, and the empty state with its way out.
  static const historyFilter = Key('History.filter');
  static Key historyFilterGroup(String group) => Key('History.filter.$group');
  static Key historyFilterAxis(String axis) => Key('History.filter.axis.$axis');
  static Key historyFilterTemplate(String id) => Key('History.filter.template.$id');
  static Key historyFilterTemplateChip(String id) => Key('History.filter.template.chip.$id');
  static const historyFilterFromChip = Key('History.filter.from.chip');
  static const historyFilterUntilChip = Key('History.filter.until.chip');
  static const historyFilterChips = Key('History.filter.chips');
  static const historyFilterEmpty = Key('History.filter.empty');
  static const historyFilterClear = Key('History.filter.clear');

  /// Dismisses a two-pane detail. Distinct from a back button: it clears the
  /// selection rather than popping a route.
  static const closeDetail = Key('AppFrame.closeDetail');

  /// One goal's row on the goals card. Keyed per goal because the card shows
  /// several and they are otherwise indistinguishable to a finder.
  static Key goalRow(String? goalId) => Key('Goals.row.$goalId');

  /// Dismisses the goal detail surface.
  static const closeGoalDetail = Key('Goals.detail.close');

  /// Appends a rung to a goal's ladder.
  static const addRung = Key('Goals.ladder.add');

  /// Sets or changes a rung's deadline.
  static const rungDueDate = Key('Goals.rung.dueDate');

  /// One rung of a goal's ladder. Keyed per rung so a finder can tell them
  /// apart — swiping one away is how a rung is removed.
  static Key ladderRung(String? stageId) => Key('Goals.ladder.rung.$stageId');

  /// The new-goal dialog's way to a goal on a movement pattern, and on a
  /// muscle (#344).
  static const newGoalByPattern = Key('Goals.new.byPattern');
  static const newGoalByMuscle = Key('Goals.new.byMuscle');

  /// Sets or sessions, on the target form of a pattern or muscle goal.
  static const goalCountedMetric = Key('Goals.target.counted');

  /// Stands in for the add-goal button once the server would refuse another.
  static const goalsAtCapacity = Key('Goals.atCapacity');

  /// Turns the goals card over to the goals already achieved.
  static const goalsViewAchieved = Key('Goals.viewAchieved');

  /// Turns it back to the goals still being worked on.
  static const goalsViewActive = Key('Goals.viewActive');

  /// Stands where the logout button does while the session is anonymous;
  /// opens the no-account dialog.
  static const noAccount = Key('Profile.noAccount');

  /// The muscle map (#136) on the profile: the one offer, its two answers,
  /// the notice a no earns, and the card itself.
  static const recapsOffer = ValueKey('recapsOffer');
  static const recapsAccept = ValueKey('recapsAccept');
  static const recapsDecline = ValueKey('recapsDecline');
  static const recapCard = ValueKey('recapCard');
  static const recapsEntry = ValueKey('recapsEntry');
  static const monthlyReport = ValueKey('monthlyReport');
  static const muscleMapOffer = ValueKey('muscleMapOffer');
  static const muscleMapAccept = ValueKey('muscleMapAccept');
  static const muscleMapDecline = ValueKey('muscleMapDecline');
  static const featureDeclinedNotice = ValueKey('featureDeclinedNotice');
  static const rpeImportOffer = ValueKey('rpeImportOffer');
  static const rpeImportAccept = ValueKey('rpeImportAccept');
  static const rpeImportDecline = ValueKey('rpeImportDecline');
  static const muscleMapCard = ValueKey('muscleMapCard');

  /// Copy for AI (#259): its offer and answers, the ways in, and its sheet.
  static const copyForAiOffer = ValueKey('copyForAiOffer');
  static const copyForAiAccept = ValueKey('copyForAiAccept');
  static const copyForAiDecline = ValueKey('copyForAiDecline');

  /// The one ask for Past workouts (#618), on the first tap of an empty past
  /// day in History's calendar.
  static const pastWorkoutsOffer = ValueKey('pastWorkoutsOffer');
  static const pastWorkoutsAccept = ValueKey('pastWorkoutsAccept');
  static const pastWorkoutsDecline = ValueKey('pastWorkoutsDecline');
  static const copyForAiHistory = ValueKey('copyForAiHistory');
  static const copyForAiExercise = ValueKey('copyForAiExercise');
  static const copyForAiSheet = ValueKey('copyForAiSheet');
  static const copyForAiPeriod = ValueKey('copyForAiPeriod');
  static const copyForAiPreview = ValueKey('copyForAiPreview');
  static const copyForAiCopy = ValueKey('copyForAiCopy');
  static const copyForAiShare = ValueKey('copyForAiShare');
  static Key copyForAiWorkout(String id) => ValueKey('copyForAiWorkout.$id');
  static Key deleteWorkout(String id) => ValueKey('deleteWorkout.$id');
  static const deleteWorkoutConfirm = Key('deleteWorkoutConfirm');

  /// Suspicious entries (#428): the one offer and its answers in History, the
  /// way to the list, a mark beside an entry and the decision it opens.
  static const entryReviewOffer = Key('EntryReview.offer');
  static const entryReviewAccept = Key('EntryReview.accept');
  static const entryReviewDecline = Key('EntryReview.decline');
  static const entryReviewButton = Key('EntryReview.button');
  static const entryReviewPage = Key('EntryReview.page');
  static Key anomalyMark(String id) => Key('EntryReview.mark.$id');

  /// Past workouts (#530): the way in from History's app bar.
  static const logPastWorkout = Key('History.logPastWorkout');
  static Key anomalyRow(String id) => Key('EntryReview.row.$id');
  static Key anomalyDecision(String decision) => Key('EntryReview.decision.$decision');
  static const muscleMapHeatmap = ValueKey('muscleMapHeatmap');
  static const muscleMapFigureTip = ValueKey('muscleMapFigureTip');
  static const workoutMuscleMap = ValueKey('workoutMuscleMap');
  static const templateMuscles = ValueKey('templateMuscles');
  static const templateMusclesToggle = ValueKey('templateMusclesToggle');
  static const musclesWorkedButton = ValueKey('musclesWorkedButton');
  static const muscleMapCellCaption = ValueKey('muscleMapCellCaption');

  /// The no-account dialog's way to the login page.
  static const noAccountLogIn = Key('Profile.noAccount.logIn');

  /// The settings row that wipes an anonymous session's data off the device;
  /// opens the confirmation.
  static const eraseData = Key('Settings.eraseData');

  /// The confirmation's destructive action.
  static const eraseDataConfirm = Key('Settings.eraseData.confirm');

  /// The settings row that opens the export page; present in both sessions.
  static const exportData = Key('Settings.exportData');

  /// The settings row that opens the release notes.
  static const whatsNew = Key('Settings.whatsNew');

  /// The settings row that opens the rest-timer list; present only while
  /// there is a timer on it.
  static const restTimers = Key('Settings.restTimers');
  static const pushSettings = Key('Settings.pushSettings');

  /// The note a push shows with the app open (#724).
  static const pushNote = Key('Push.note');
  static const features = Key('Settings.features');

  /// Settings beside its page (#897): the rows that stand for the list's
  /// controls there, and the pages they open.
  static const appearanceRow = Key('Settings.appearance');
  static const unitsRow = Key('Settings.units');
  static const healthRow = Key('Settings.health');
  static const appearancePage = Key('Appearance.page');
  static const unitsPage = Key('Units.page');
  static const healthPage = Key('Health.page');

  /// Features' sections (#819): the list of switches, and the chip or row
  /// that goes to a section.
  static const featuresList = Key('Features.list');
  static Key featuresJump(String group) => Key('Features.jump.$group');

  /// People (#819): its row in Settings.
  static const people = Key('Settings.people');
  static const peopleRetry = Key('People.retry');

  /// The export page's two actions, one per format.
  static const exportJson = Key('Export.json');
  static const exportCsv = Key('Export.csv');

  /// The profile row that shows the replay of an anonymous session's store
  /// into its new account — present only while there is something to say.
  static const upsyncRow = Key('Profile.upsync');

  /// The row's way to try again after the server could not be reached.
  static const upsyncRetry = Key('Profile.upsync.retry');

  /// Puts the finished row's line away.
  static const upsyncDismiss = Key('Profile.upsync.dismiss');

  /// The profile row that shows the history backfill — the pull counterpart
  /// of the upsync row, present only while it is paging or has stopped short.
  static const backfillRow = Key('Profile.backfill');

  /// The row's way to try again after the server could not be reached.
  static const backfillRetry = Key('Profile.backfill.retry');

  /// The first-launch onboarding's way out, on every screen but the last —
  /// where Continue is the same door, so it stands down.
  static const onboardingSkip = Key('Onboarding.skip');

  /// Advances the onboarding by one screen.
  static const onboardingNext = Key('Onboarding.next');

  /// The last onboarding screen's way into the app.
  static const onboardingContinue = Key('Onboarding.continue');

  /// The last onboarding screen's way to the login page.
  static const onboardingSignIn = Key('Onboarding.signIn');

  /// The onboarding's illustration, one per screen: what a window-size test
  /// measures to prove the cap holds.
  static const onboardingIllustration = Key('Onboarding.illustration');

  /// The onboarding's page dots: what a test measures to prove the footer
  /// stops resizing under them on the last screen.
  static const onboardingScreenCount = Key('Onboarding.screenCount');

  /// The credential form's fields, shared by logging in and signing up.
  ///
  /// Keyed because nothing else on them can be aimed at: the value lives in an
  /// `EditableText`, which `find.text` does not match, and the hint — the one
  /// thing it does match — sits in the decoration layer, where a tap cannot
  /// land. Without these the sign-up flow is undrivable, which is what kept
  /// the export page (account-only) out of reach of a driver run.
  static const loginEmail = Key('Login.email');
  static const loginName = Key('Login.name');
  static const loginPassword = Key('Login.password');

  /// Your devices (#555): the Settings row, each device's row, the mark of
  /// its approval and its Compare codes button, and the comparison sheet's
  /// answers.
  static const yourDevices = Key('Settings.yourDevices');
  static Key deviceRow(String id) => Key('YourDevices.row.$id');
  static Key deviceApproval(String id) => Key('YourDevices.approval.$id');
  static Key compareCodes(String id) => Key('YourDevices.compare.$id');

  /// Removing a device (#750): its menu, the menu's item, the dialog's
  /// confirm, and the notice while this device waits for room.
  static Key deviceMenu(String id) => Key('YourDevices.menu.$id');
  static Key deviceRemove(String id) => Key('YourDevices.remove.$id');
  static const deviceRemoveConfirm = Key('YourDevices.removeConfirm');
  static const yourDevicesFull = Key('YourDevices.full');

  /// Waiting devices, recent removals and a device not seen lately (#750).
  static const yourDevicesWaiting = Key('YourDevices.waiting');
  static const yourDevicesRemovedLately = Key('YourDevices.removedLately');
  static Key waitingRow(String id) => Key('YourDevices.waiting.$id');
  static Key removedRow(String id) => Key('YourDevices.removed.$id');
  static Key deviceStale(String id) => Key('YourDevices.stale.$id');

  /// A device the server removed (#750): the notice, and starting over.
  static const yourDevicesRemoved = Key('YourDevices.removed');
  static const deviceStartOver = Key('YourDevices.startOver');

  /// The recovery key (#764): its row in Your devices, the row's one action
  /// and its menu, the dialogs, and the one offer after a first message.
  static const recoveryRow = Key('YourDevices.recovery');
  static const recoveryAction = Key('YourDevices.recovery.action');
  static const recoveryMenu = Key('YourDevices.recovery.menu');
  static const recoveryReplace = Key('YourDevices.recovery.replace');
  static const recoveryTurnOff = Key('YourDevices.recovery.turnOff');
  static const recoveryConfirm = Key('YourDevices.recovery.confirm');
  static const recoveryKeyShown = Key('RecoveryKey.shown');
  static const recoveryKeyCopy = Key('RecoveryKey.copy');
  static const recoveryKeySaved = Key('RecoveryKey.saved');
  static const recoveryKeyField = Key('RecoveryKey.field');
  static const recoveryKeyRestore = Key('RecoveryKey.restore');
  static const recoveryOffer = Key('RecoveryKey.offer');
  static const recoveryOfferAccept = Key('RecoveryKey.offer.accept');
  static const recoveryOfferDecline = Key('RecoveryKey.offer.decline');
  static const codesMatch = Key('CompareCodes.match');
  static const codesDontMatch = Key('CompareCodes.dontMatch');
  static const closeComparison = Key('CompareCodes.close');

  /// The developer API (#271): the Settings row, the tokens page's controls
  /// and each token's row and revoke button.
  static const developerApi = Key('Settings.developerApi');
  static const apiTokensDocs = Key('ApiTokens.docs');
  static const newApiToken = Key('ApiTokens.new');
  static const retryApiTokens = Key('ApiTokens.retry');
  static Key apiTokenRow(String id) => Key('ApiTokens.row.$id');
  static Key revokeApiToken(String id) => Key('ApiTokens.revoke.$id');
  static const confirmRevokeApiToken = Key('ApiTokens.revoke.confirm');

  /// The apps the account let in (#448), on the same page: each one's row and
  /// its disconnect button.
  static Key connectedAppRow(String id) => Key('ConnectedApps.row.$id');
  static Key disconnectApp(String id) => Key('ConnectedApps.disconnect.$id');
  static const confirmDisconnectApp = Key('ConnectedApps.disconnect.confirm');
  static const retryConnectedApps = Key('ConnectedApps.retry');
  static const apiTokenName = Key('NewApiToken.name');
  static Key apiTokenPurposeOption(Object? purpose) => Key('NewApiToken.purpose.${purpose ?? 'unset'}');
  static const apiTokenReadsClients = Key('NewApiToken.readsClients');
  static const createApiToken = Key('NewApiToken.create');
  static const apiTokenSecret = Key('NewApiToken.secret');
  static const copyApiToken = Key('NewApiToken.copy');
  static const apiTokenStored = Key('NewApiToken.stored');

  /// Manage account's sign-ins (#323): one row per provider, by its id, and
  /// the button on it.
  static Key signInRow(String provider) => Key('SignIns.row.$provider');
  static Key connectSignIn(String provider) => Key('SignIns.connect.$provider');
  static Key disconnectSignIn(String provider) => Key('SignIns.disconnect.$provider');

  /// The Programs offer on the Workout tab (#345), and its two answers.

  /// "From a folder" on the Workout tab's Programs header (#348).
  static const programsFromFolder = Key('Programs.fromFolder');
  static const programFormName = Key('Programs.form.name');
  static const programSentBy = Key('Programs.sentBy');

  /// What the coach changed in a copy since the user looked (#558), and its
  /// way to say it was seen.
  static Key programCoachChanges(String programId) => Key('Programs.coachChanges.$programId');

  static Key programCoachChangesSeen(String programId) => Key('Programs.coachChangesSeen.$programId');
  static const programStartSentConfirm = Key('Programs.startSent.confirm');

  static Key programWaiting(String id) => Key('Programs.waiting.$id');

  static Key programStartSent(String id) => Key('Programs.startSent.$id');
  static const programFormNote = Key('Programs.form.note');
  static const programFormSave = Key('Programs.form.save');

  /// One program's band on the Workout tab (#347), and its Start button.
  static Key programBand(String? programId) => Key('Programs.band.$programId');
  static Key programBandWeeks(String? programId) => Key('Programs.band.weeks.$programId');
  static Key programBandCount(String? programId) => Key('Programs.band.count.$programId');
  static Key programSessionsReading(String? programId) => Key('Programs.band.sessionsReading.$programId');
  static Key programSessionsRetry(String? programId) => Key('Programs.band.sessionsRetry.$programId');
  static Key partOfProgram(String? programId) => Key('Programs.partOf.$programId');
  static const programInProgress = Key('Programs.inProgress');
  static Key workoutRecords(String workoutId) => Key('History.records.$workoutId');
  static const firstRecords = Key('Done.firstRecords');
  static Key goalSetAside(String? goalId) => Key('Goals.setAside.$goalId');
  static Key lensLine(String label) => Key('Lens.line.$label');
  static Key lensChart(String label) => Key('Lens.chart.$label');
  static const programCalendarSettings = Key('Programs.calendar.settings');
  static const libraryStartDays = Key('Programs.library.startDays');
  static const libraryStartDaysSkip = Key('Programs.library.startDays.skip');
  static const libraryStartDaysStart = Key('Programs.library.startDays.start');
  static const exerciseInProgram = Key('Programs.exerciseIn');
  static Key programStart(String? programId) => Key('Programs.band.start.$programId');

  /// "Not today" (#312), on a program's band or its page.
  static Key programNotToday(String? programId) => Key('Programs.notToday.$programId');

  /// A day set aside with "Not today" (#312), in History.
  static Key historySkip(String? skipId) => Key('History.skip.$skipId');
  static const skipPage = Key('History.skipPage');
  static const skipOpenProgram = Key('History.skipOpenProgram');

  /// "Not today" on the Workout tab (#312), and its Undo once the day is set
  /// aside.
  static const notTodayDay = Key('Workout.notToday');
  static const notTodayUndo = Key('Workout.notToday.undo');
  static const notTodayOffer = Key('Workout.notToday.offer');
  static const notTodayAccept = Key('Workout.notToday.offer.accept');
  static const notTodayDecline = Key('Workout.notToday.offer.decline');

  /// The sheet after a skip (#312): its reason chips, and its Undo.
  static const skipSheet = Key('Skip.sheet');
  static Key skipReason(String reason) => Key('Skip.reason.$reason');
  static const skipUndo = Key('Skip.undo');

  /// A skip's page: what the day looked like (#312).
  static const skipThatDay = Key('Skip.thatDay');

  /// A program in the device calendar (#391): the ask, the row on a program's
  /// page, and its dialog.
  static const programCalendarRow = Key('Programs.calendar.row');
  static const programCalendarAllDay = Key('Programs.calendar.allDay');
  static const programCalendarSave = Key('Programs.calendar.save');
  static const programCalendarOpenSettings = Key('Programs.calendar.openSettings');
  static const programCalendarRemove = Key('Programs.calendar.remove');
  static Key programCalendarChoice(String id) => Key('Programs.calendar.choice.$id');

  /// The Done page's program block (#351): what the session moved.
  static const doneProgram = Key('Done.program');

  /// Heart's ready-made programs (#352): the row on the Workout tab that opens
  /// them, the library's filter and cards, and a program's page.
  static const libraryEntry = Key('Programs.library');
  static const libraryEquipment = Key('Programs.library.equipment');
  static Key libraryProgram(String key) => Key('Programs.library.program.$key');
  static Key libraryHistory(String key) => Key('Programs.library.history.$key');
  static Key libraryNext(String key) => Key('Programs.library.next.$key');
  static const libraryFacts = Key('Programs.library.facts');
  static Key librarySession(String id) => Key('Programs.library.session.$id');
  static Key librarySource(String key) => Key('Programs.library.source.$key');
  static const libraryStart = Key('Programs.library.start');
  static const libraryOpenYours = Key('Programs.library.openYours');
  static const libraryNoRoom = Key('Programs.library.noRoom');
  static const programAbout = Key('Programs.about');

  /// A session joining a running program (#489), and leaving it.
  static const programAddSession = Key('Programs.addSession');
  static Key programSessionCandidate(String templateId) => Key('Programs.addSession.$templateId');
  static const programRemoveSession = Key('Programs.removeSession');
  static Key templateMenu(String templateId) => Key('Templates.menu.$templateId');

  /// A program's goals on its page (#353): what it implies, and what it grows.
  static const programGoals = Key('Programs.goals');
  static const programGrowth = Key('Programs.growth');
  static const coachingCopyGrowth = Key('Coaching.copy.growth');
  static Key doneProgramHeld(String exerciseId) => Key('Done.program.held.$exerciseId');
  static Key doneProgramRate(String exerciseId) => Key('Done.program.rate.$exerciseId');
  static Key programGrowthRow(String key) => Key('Programs.growth.$key');
  static Key programGoalKeep(String? goalId) => Key('Programs.goals.keep.$goalId');
  static const programAgain = Key('Programs.again');
  static const goEasyRow = Key('Programs.goEasy');
  static Key goEasy(String key) => Key('Programs.goEasy.$key');
  static const goEasySessionMark = Key('Programs.goEasy.session');

  /// A program's constraint (#355): its row on the program page, and each
  /// choice in its sheet, `none` for nothing in particular.
  static const programConstraint = Key('Programs.constraint');
  static Key programConstraintChoice(String? key) => Key('Programs.constraint.${key ?? 'none'}');

  /// The profile's weekly sets card (#341) and its fold.
  static const lensCard = ValueKey('lensCard');
  static const lensShowAll = ValueKey('lensShowAll');

  /// The new-exercise dialog's movement pattern (#343), and each of its menu's
  /// choices.
  static const newExercisePattern = Key('NewExercise.pattern');

  static Key newExercisePatternOption(String? pattern) => Key('NewExercise.pattern.${pattern ?? 'none'}');

  /// The own-exercise dialog's two switches for how the weight counts (#624).
  static const newExerciseWeightInEachHand = Key('NewExercise.weightInEachHand');
  static const newExerciseOneSided = Key('NewExercise.oneSided');

  /// The new-exercise dialog's name field.
  static const newExerciseName = Key('NewExercise.name');

  /// The new-exercise dialog's instructions field (#621).
  static const newExerciseInstructions = Key('NewExercise.instructions');

  static const musclePickerRole = Key('MusclePicker.role');
  static const musclePickerFigures = Key('MusclePicker.figures');

  /// The line above the exercise list when the library couldn't be loaded.
  static const libraryUnavailable = ValueKey('libraryUnavailable');

  /// The picker's offer to create an exercise named after a search that
  /// found nothing (#529).
  static const pickerCreateExercise = Key('ExercisePicker.createExercise');
  static const settingsPickerGrouping = Key('Settings.pickerGrouping');

  /// The ⋯ in the header of a picker that answers with one exercise: a new
  /// exercise, the groupings, the archive (#827, #840).
  static const pickerOptions = Key('ExercisePicker.options');
  static const pickerNewExercise = Key('ExercisePicker.newExercise');
  static const newExerciseFailure = Key('NewExercise.failure');

  /// Takes one exercise out of the archive, in the archive a picker shows.
  static Key unarchiveExercise(String id) => Key('ArchivedExercises.unarchive.$id');

  /// The Coaching space (#566): the way in (on Profile's app bar, or at the
  /// foot of the rail), the way back out, its tabs, and the line that leads
  /// back to a workout still going.
  static const coachingButton = Key('Profile.coaching');
  static const coachingYourTraining = Key('Coaching.yourTraining');
  static const coachingClientsStack = Key('Coaching.clientsStack');
  static const coachingMessagesStack = Key('Coaching.messagesStack');
  static const coachingProgramsStack = Key('Coaching.programsStack');
  static const coachingMeStack = Key('Coaching.meStack');
  static const coachingBackToWorkout = Key('Coaching.backToWorkout');

  /// Inviting someone to be coached (#553): the action, the empty state's
  /// button, the name, the button that makes the link, and each invitation.
  static const coachingInviteAction = Key('Coaching.inviteAction');
  static const coachingInvite = Key('Coaching.invite');
  static const coachingInviteName = Key('Coaching.inviteName');
  static const coachingMakeLink = Key('Coaching.makeLink');

  static Key coachingInvitation(String id) => Key('Coaching.invitation.$id');

  /// The roster (#559): Clients or Activity, a reason to filter by, each
  /// client's row and its "looked at", and the former ones.
  static const coachingRosterView = Key('Coaching.rosterView');
  static const coachingActivityView = Key('Coaching.activityView');

  /// Kept open as a client opens beside the roster.
  static const coachingFormerClients = PageStorageKey('Coaching.formerClients');
  static const coachingClientFormer = Key('Coaching.client.former');

  static Key coachingReasonFilter(String? reason) => Key('Coaching.reason.${reason ?? 'all'}');

  static Key coachingClient(String connectionId) => Key('Coaching.client.$connectionId');

  static const coachingCopyPutBackConfirm = Key('Coaching.copyPutBackConfirm');
  static const coachingSettings = Key('Coaching.settings');
  static const coachingLogOut = Key('Coaching.logOut');

  /// One client (#559): their page, or the pane beside the roster, its way
  /// shut, and a workout or skip of theirs.
  static const coachingClientPane = Key('Coaching.clientPane');
  static const coachingReplyAbout = Key('Coaching.replyAbout');
  static const coachingBeside = Key('Coaching.beside');
  static const coachingBesideMenu = Key('Coaching.besideMenu');
  static const coachingRosterViewMenu = Key('Coaching.rosterViewMenu');
  static Key coachingBesideTab(String tab) => Key('Coaching.beside.$tab');
  static const coachingLatestWorkout = Key('Coaching.latestWorkout');
  static const coachingClientClose = Key('Coaching.clientClose');
  static Key coachingClientWorkout(String workoutId) => Key('Coaching.clientWorkout.$workoutId');
  static const coachingClientSkip = Key('Coaching.clientSkip');

  /// A client's copy of a program (#558): the way to it from their page, its
  /// sessions, a save that didn't land and its answers, and its history.
  static const coachingClientProgram = Key('Coaching.clientProgram');
  static Key coachingClientCopy(String programId) => Key('Coaching.clientCopy.$programId');
  static Key coachingCopyChanged(String programId) => Key('Coaching.copyChanged.$programId');
  static const coachingClientRename = Key('Coaching.clientRename');
  static const personNameField = Key('PersonName.field');
  static const personNameSave = Key('PersonName.save');
  static const personNameRemove = Key('PersonName.remove');
  static Key coachingCopySession(String id) => Key('Coaching.copySession.$id');
  static Key coachingCopySessionMenu(String id) => Key('Coaching.copySessionMenu.$id');
  static const coachingCopyAddSession = Key('Coaching.copyAddSession');
  static const coachingCopyConflict = Key('Coaching.copyConflict');
  static const coachingCopyKeepMine = Key('Coaching.copyKeepMine');
  static const coachingCopyKeepTheirs = Key('Coaching.copyKeepTheirs');
  static Key coachingCopyChange(String id) => Key('Coaching.copyChange.$id');
  static Key coachingCopyPutBack(String id) => Key('Coaching.copyPutBack.$id');

  /// Bringing a holder's copy of a library program up to date (#558).
  static Key coachingUpdateCopy(String connectionId) => Key('Coaching.updateCopy.$connectionId');
  static const coachingUpdateCopyConfirm = Key('Coaching.updateCopyConfirm');

  /// A client's workout, target beside done (#559), and one exercise of it.
  static const coachingReview = Key('Coaching.review');
  static Key coachingReviewExercise(int index) => Key('Coaching.reviewExercise.$index');

  /// A coach's library (#557): a new program, each program and session, and
  /// what a program's page does.
  static const coachingNewProgram = Key('Coaching.newProgram');
  static const coachingNewProgramEmpty = Key('Coaching.newProgram.empty');
  static const coachingAddSession = Key('Coaching.addSession');

  /// What Add a session offers, on a library program and on a client's copy:
  /// a blank session, or one started from a template of the coach's own.
  static const coachingSessionFromTemplate = Key('Coaching.session.fromTemplate');
  static Key coachingSessionTemplate(String templateId) => Key('Coaching.session.template.$templateId');
  static const coachingSendProgram = Key('Coaching.sendProgram');
  static const coachingSendConfirm = Key('Coaching.sendProgram.confirm');
  static const coachingProgramMenu = Key('Coaching.programMenu');
  static const coachingDeleteProgram = Key('Coaching.deleteProgram');
  static const coachingDeleteConfirm = Key('Coaching.deleteProgram.confirm');
  static const coachingUnsavedRetry = Key('Coaching.unsaved.retry');

  static Key coachingLibraryProgram(String id) => Key('Coaching.library.$id');

  static Key coachingLibrarySession(String id) => Key('Coaching.library.session.$id');

  static Key coachingRemoveSession(String id) => Key('Coaching.library.removeSession.$id');

  static Key coachingSendTo(String connectionId) => Key('Coaching.sendTo.$connectionId');

  static Key coachingHolder(String connectionId) => Key('Coaching.holder.$connectionId');

  /// The page an invitation link opens (#553), and its answers.
  static const invitationPage = Key('Invitation.page');
  static const invitationShareHistory = Key('Invitation.shareHistory');
  static const invitationShareGoals = Key('Invitation.shareGoals');
  static const invitationAccept = Key('Invitation.accept');
  static const invitationDecline = Key('Invitation.decline');
  static const invitationBlock = Key('Invitation.block');
  static const invitationMakeAccount = Key('Invitation.makeAccount');

  /// Your coach in Settings (#553): each coach, leaving one, and lifting a block.
  static Key yourCoach(String id) => Key('YourCoach.$id');
  static const yourCoachLeaveConfirm = Key('YourCoach.leaveConfirm');
  static Key yourCoachRename(String id) => Key('YourCoach.rename.$id');
  static Key yourCoachMenu(String id) => Key('YourCoach.menu.$id');
  static Key yourCoachLeave(String id) => Key('YourCoach.leave.$id');
  static Key yourCoachShare(String id, String share) => Key('YourCoach.share.$id.$share');
  static Key coachingClientAssistant(String id) => Key('Coaching.client.assistant.$id');

  static Key yourCoachUnblock(String userId) => Key('YourCoach.unblock.$userId');
  static const invitationRetry = Key('Invitation.retry');

  // messages (#556)
  static const thread = Key('Messages.thread');
  static const messageBox = Key('Messages.box');
  static const messageSend = Key('Messages.send');
  static const messagesLockedLine = Key('Messages.locked');
  static const messagesDevices = Key('Messages.devices');
  static const threadDevices = Key('Messages.menu.devices');

  static Key messagesDeviceAdded(String id) => Key('Messages.deviceAdded.$id');

  static Key messagesDevice(String id) => Key('Messages.device.$id');
  static const messagesDevicesCantStart = Key('Messages.devices.cantStart');

  static Key messageUnapproved(String id) => Key('Messages.unapproved.$id');
  static const messagesNoPlace = Key('Messages.noPlace');
  static const messagesYourDevices = Key('Messages.locked.devices');
  static const messagesCopyDevicesLink = Key('Messages.locked.copyLink');
  static const coachingClientMessages = Key('Coaching.clientMessages');
  // a coach's notes on a client (#556)
  static const coachingClientNotes = Key('Coaching.clientNotes');
  // a workout a coach logs for a client (#560)
  static const coachingLogFor = Key('Coaching.logFor');
  static Key coachingLogSession(String id) => Key('Coaching.logSession.$id');
  static const coachingLogBlank = Key('Coaching.logBlank');
  // what deleting an account leaves with the other person (#568)
  static const deleteAccountConversations = Key('Account.deleteConversations');
  static const deleteAccountConversationsConfirm = Key('Account.deleteConversationsConfirm');
  static Key loggedBy(String workoutId) => Key('History.loggedBy.$workoutId');
  static const coachingNoteNew = Key('Coaching.noteNew');
  static const coachingNoteFirst = Key('Coaching.noteFirst');
  static Key coachingNote(String id) => Key('Coaching.note.$id');
  static const coachingNoteEditor = Key('Coaching.noteEditor');
  static const coachingNoteText = Key('Coaching.noteText');
  static const coachingNoteSave = Key('Coaching.noteSave');
  static const coachingNoteDelete = Key('Coaching.noteDelete');
  static const coachingNoteDeleteConfirm = Key('Coaching.noteDeleteConfirm');

  static Key message(String id) => Key('Messages.message.$id');

  static Key inboxThread(String id) => Key('Messages.inbox.$id');

  static Key yourCoachMessage(String id) => Key('YourCoach.message.$id');

  static const threadMenu = Key('Messages.menu');
  static const threadDelete = Key('Messages.delete');
  static const threadDeleteConfirm = Key('Messages.deleteConfirm');
  static const threadReport = Key('Messages.report');
  static const threadBlock = Key('Messages.block');
  static const threadBlockConfirm = Key('Messages.blockConfirm');
  static const threadUnblock = Key('Messages.unblock');
  static const threadCleared = Key('Messages.cleared');
  static const messageAbout = Key('Messages.about');
  static const messageSubject = Key('Messages.subject');
  static const reviewMessage = Key('Review.message');
  static Key reviewSet(String setId) => Key('Review.set.$setId');
  static const reviewSetMessage = Key('Review.set.message');
  static const messageCoachAbout = Key('Workout.messageCoach');
  static Key messageCoachPick(String connectionId) => Key('Workout.messageCoach.$connectionId');
  static const messageReport = Key('Messages.messageReport');

  /// Reactions (#580): a message's menu item, the mark beside a message
  /// someone reacted to, the button on a workout someone else did, and the
  /// mark on one of this person's own.
  static const messageCheer = Key('Messages.messageCheer');

  static Key messageCheered(String id) => Key('Messages.cheered.$id');

  static Key cheer(String workoutId) => Key('Cheer.button.$workoutId');

  static Key cheered(String workoutId) => Key('Cheer.mark.$workoutId');
  static const reportSheet = Key('Report.sheet');
  static const reportInclude = Key('Report.include');
  static const reportBlock = Key('Report.block');
  static const reportSend = Key('Report.send');
  static const profileMessages = Key('Profile.messages');
  static const betaTag = Key('Beta.tag');
  static const coachingBeta = Key('Coaching.beta');
  static const betaMail = Key('Beta.mail');
  static const betaFeedback = Key('Beta.feedback');
  static const profileUnread = Key('Profile.unread');

  static Key reportReason(String reason) => Key('Report.reason.$reason');

  // body numbers (#910)
  static const bodyPage = Key('Body.page');
  static const bodyCard = Key('Body.card');
  static const bodyOffer = Key('Body.offer');
  static const bodyAccept = Key('Body.accept');
  static const bodyDecline = Key('Body.decline');
  static const bodyLog = Key('Body.log');
  static const bodySave = Key('Body.save');
  static const bodyFieldLog = Key('Body.fieldLog');
  static const bodySetGoal = Key('Body.setGoal');
  static const bodyEditGoal = Key('Body.editGoal');
  static const bodyGoalSave = Key('Body.goalSave');
  static const bodyGoalClearBy = Key('Body.goalClearBy');
  static const bodySaveFailed = Key('Body.saveFailed');

  static Key bodyField(String field) => Key('Body.field.$field');

  static Key bodyFieldRow(String field) => Key('Body.row.$field');

  static Key bodyLogGroup(String group) => Key('Body.logGroup.$group');

  static Key bodyValue(String id) => Key('Body.value.$id');

  // check-ins (#910)
  static const checkInFill = Key('CheckIn.fill');
  static const checkInReminders = Key('CheckIn.reminders');
  static const checkInForm = Key('CheckIn.form');
  static const checkInNote = Key('CheckIn.note');
  static const checkInSend = Key('CheckIn.send');
  static const checkInAnswersNone = Key('CheckIn.answersNone');

  static Key checkInCard(String connectionId) => Key('CheckIn.card.$connectionId');

  static Key checkInSent(String id) => Key('CheckIn.sent.$id');

  static Key checkInRetry(String id) => Key('CheckIn.retry.$id');

  static const coachingCheckInSchedule = Key('Coaching.checkIn.schedule');
  static const coachingCheckInEdit = Key('Coaching.checkIn.edit');
  static const coachingCheckInAsk = Key('Coaching.checkIn.ask');
  static const coachingCheckInRetry = Key('Coaching.checkIn.retry');
  static const coachingCheckInFeedRetry = Key('Coaching.checkIn.feedRetry');
  static const coachingCheckInAll = Key('Coaching.checkIn.all');
  static const coachingCheckInDetail = Key('Coaching.checkIn.detail');
  static const coachingCheckInEditor = Key('Coaching.checkIn.editor');
  static const coachingCheckInSave = Key('Coaching.checkIn.save');
  static const coachingCheckInStop = Key('Coaching.checkIn.stop');
  static const coachingCheckInUndoStop = Key('Coaching.checkIn.undoStop');
  static const coachingCheckInStopConfirm = Key('Coaching.checkIn.stopConfirm');
  static const coachingCheckInCadence = Key('Coaching.checkIn.cadence');
  static const coachingCheckInAddField = Key('Coaching.checkIn.addField');
  static const coachingCheckInFieldName = Key('Coaching.checkIn.fieldName');
  static const coachingCheckInFieldUnit = Key('Coaching.checkIn.fieldUnit');
  static const coachingCheckInFieldSave = Key('Coaching.checkIn.fieldSave');

  static Key coachingCheckIn(String id) => Key('Coaching.checkIn.$id');

  static Key coachingCheckInField(String field) => Key('Coaching.checkIn.field.$field');
}

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:feedback/feedback.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:heart/core/env/app_upgrade.dart';
import 'package:heart/core/env/calendar.dart';
import 'package:heart/core/env/config.dart';
import 'package:heart/core/env/goals_widget.dart';
import 'package:heart/core/env/home_widgets.dart';
import 'package:heart/core/env/launch_screen.dart';
import 'package:heart/core/env/notifications.dart';
import 'package:heart/core/env/ongoing_workout.dart';
import 'package:heart/core/env/push.dart';
import 'package:heart/core/env/rest_store.dart';
import 'package:heart/core/env/sentry.dart';
import 'package:heart/core/env/shortcuts.dart';
import 'package:heart/core/env/watch.dart';
import 'package:heart/core/utils/whats_new.dart';
import 'package:heart/core/theme/state.dart';
import 'package:heart/core/theme/theme.dart';
import 'package:heart/core/theme/tokens.dart';
import 'package:heart/core/utils/anomalies.dart';
import 'package:heart/core/utils/api_tokens.dart';
import 'package:heart/core/utils/coaching.dart';
import 'package:heart/core/utils/connected_apps.dart';
import 'package:heart/core/utils/form_factor.dart';
import 'package:heart/core/utils/library.dart';
import 'package:heart/core/utils/roster.dart';
import 'package:heart/core/utils/snapshots.dart';
import 'package:heart/core/utils/backfill.dart';
import 'package:heart/core/utils/exercises.dart';
import 'package:heart/core/utils/day_plans.dart';
import 'package:heart/core/utils/goals.dart';
import 'package:heart/core/utils/program_calendar.dart';
import 'package:heart/core/utils/programs.dart';
import 'package:heart/core/utils/body.dart';
import 'package:heart/core/utils/coach_notes.dart';
import 'package:heart/core/utils/messages.dart';
import 'package:heart/core/utils/pushes.dart';
import 'package:heart/core/utils/device_keys.dart';
import 'package:heart/core/utils/workout_plans.dart';
import 'package:heart/core/utils/live_goals.dart';
import 'package:heart/core/utils/live_records.dart';
import 'package:heart/core/utils/record_book.dart';
import 'package:heart/core/utils/charts.dart';
import 'package:heart/core/utils/stats.dart';
import 'package:heart/core/utils/skip_snapshots.dart';
import 'package:heart/core/utils/templates.dart';
import 'package:heart/core/utils/remote_failures.dart';
import 'package:heart/core/utils/upsync.dart';
import 'package:heart/core/utils/headers.dart';
import 'package:heart/core/utils/lifecycle.dart';
import 'package:heart/core/utils/scrolls.dart';
import 'package:heart/core/utils/year_records.dart';
import 'package:heart/presentation/navigation/coaching.dart';
import 'package:heart/presentation/navigation/entry_review.dart';
import 'package:heart/presentation/navigation/goals_widget.dart';
import 'package:heart/presentation/navigation/home_widgets.dart';
import 'package:heart/presentation/navigation/ongoing_workout.dart';
import 'package:heart/presentation/navigation/keep_awake.dart';
import 'package:heart/presentation/navigation/kept_templates.dart';
import 'package:heart/presentation/navigation/refused_creates.dart';
import 'package:heart/presentation/navigation/pause.dart';
import 'package:heart/presentation/navigation/program_calendar.dart';
import 'package:heart/presentation/navigation/check_ins.dart';
import 'package:heart/presentation/navigation/pushes.dart';
import 'package:heart/presentation/routes/body/body.dart' show bodyRuns;
import 'package:heart/presentation/navigation/device_keys.dart';
import 'package:heart/presentation/navigation/system_shortcuts.dart';
import 'package:heart/presentation/navigation/router/router.dart';
import 'package:heart/presentation/navigation/watch.dart';
import 'package:heart/presentation/widgets/image.dart';
import 'package:heart/presentation/widgets/workout/workout_detail.dart' show requestFinishAtLastSet;
import 'package:heart_api/heart_api.dart';
import 'package:heart_db/heart_db.dart';
import 'package:heart_health/heart_health.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart' show Program;
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

class HeartApp extends StatelessWidget {
  final AppConfig appConfig;
  final Api api;
  final Cdn cdn;
  final LocalDatabase db;
  final HeartRouter router;
  final Analytics analytics;
  final bool? hasLocalNotifications;
  final FirebaseAuth? firebaseAuth;

  /// The device's calendars (#391); by default the platform's, where there is
  /// one. A test passes its own.
  final DeviceCalendar? calendar;

  /// The push client's transport (#567); by default FCM, where the app has
  /// notifications at all. A test passes its own.
  final PushClient? pushClient;

  /// Where this device keeps its encryption keys (#555): the Keychain or the
  /// Keystore on a phone, none on the web or in a test unless it brings one.
  /// Without one, keys never run.
  final KeyVault? keyVault;

  /// Apple Health or Health Connect: the platform's own, unless a test brings
  /// a stand-in.
  final HealthService? healthDevice;

  /// Check-ins (#910): the app's own, unless a test brings a stand-in.
  final CheckIns Function(BuildContext context)? checkIns;

  const new({
    super.key,
    required this.appConfig,
    required this.api,
    required this.cdn,
    required this.db,
    required this.router,
    required this.analytics,
    this.hasLocalNotifications = true,
    this.firebaseAuth,
    this.calendar,
    this.pushClient,
    this.keyVault,
    this.healthDevice,
    this.checkIns,
  });

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<AppConfig>.value(value: appConfig),
        Provider<HeartRouter>.value(value: router),
        // Above everything that reports, which is most of the tree: the state
        // classes take it at construction and the presentation reads it for
        // the intent events a notifier cannot see.
        Provider<Analytics>.value(value: analytics),
        // Above everything that reads the build on use, `Workouts`' change
        // feed among them: a provider sees only those listed before it.
        ChangeNotifierProvider<AppInfo>(
          create: (_) => AppInfo(
            onError: reportToSentry,
          ),
        ),
        // One gate for every remote leg below; Auth decides, the rest consult.
        // Above them all because each takes it at construction.
        Provider<RemoteAccess>(
          create: (context) => RemoteAccess(
            hasToken: () => api.isAuthenticated,
            outdated: () => AppVersionSentry.instance.upgradeRequired,
            failures: remoteFailure,
            owedAnswers: remoteOwedAnswer,
            // counted per build, as the feed's reads are: a fixed build
            // starts again on what an older one couldn't send
            tries: OwedTries(db, build: () => AppInfo.of(context).fullVersion),
            // a 2xx naming no row, which only the client can tell
            unplaced: (error) => error is UnplacedAnswer,
          ),
        ),
        // What waits for a launch's first reads (#676): above every notifier
        // and presenter that asks it.
        ChangeNotifierProvider<OpeningReads>(
          create: (_) => OpeningReads(),
        ),
        ChangeNotifierProvider<AppTheme>(
          create: (_) => AppTheme(),
        ),
        // Above `Exercises`, which hands it the rest timers the account's
        // preferences come back with — the mirror that read feeds is this
        // notifier's, not a second copy inside `Exercises`.
        ChangeNotifierProvider<Timers>(
          create: (_) => Timers(service: db),
        ),
        ChangeNotifierProvider<Exercises>(
          create: (context) {
            final exercises = Exercises(
              onError: reportToSentry,
              remoteService: api,
              service: db,
              libraryService: CdnExerciseLibrary(cdn),
              catalogService: LocalCatalog(db),
              preferenceService: RemoteExercisePreferences(api),
              renameService: RemoteExerciseRenames(api),
              pendingService: PendingExerciseEdits(db),
              replayService: RemoteExerciseReplays(api),
              unitService: OwedUnits(db),
              noteService: ExerciseNotes(db, api),
              moveService: ExerciseMoves(db, api),
              remote: RemoteAccess.of(context),
              onRestTimer: Timers.of(context).setRestTimer,
              analytics: analytics,
            );
            // sample templates arrive as content slugs plus per-locale
            // names; the CDN client resolves the slugs through the catalog
            // (loaded before any sample fetch — templates init is chained
            // behind the catalog's) and picks names by the device language
            cdn.resolveExercise = exercises.lookupByKey;
            cdn.languageTag = languageTag;
            // the server names a library exercise inside a workout or a
            // template from its untranslated row, so it is named here by the
            // catalog instead, in the user's language (#612)
            api
              ..exerciseOnDevice = ((id) => switch (exercises.lookup(id)) {
                // an own exercise's name is the server's to give, unless the
                // device holds a rename the server has not had yet (#616)
                final exercise? => (name: exercise.name, own: exercise.isMine && !exercises.isRenamePending(id)),
                null => null,
              })
              // before the catalog is in, every exercise is a miss. After,
              // a miss is most often an own exercise that came to be since
              // start-up, on another device or from a coach: the own list is
              // read again, and only what it did not bring is a gap between
              // the catalog and the server worth a report (#776)
              ..onUnnamedExercises = (unnamed, of) async {
                if (!exercises.isInitialized) return;
                await exercises.catchUpOwn();
                final still = unnamed.where((id) => exercises.lookup(id) == null).length;
                if (still > 0 && exercises.isInitialized) reportUnnamedExercises(still, of);
              };
            return exercises;
          },
        ),
        Provider<RecordBook>(create: (_) => RecordBook(asOf: db.getRecordAsOf)),
        Provider<YearRecords>(create: (_) => YearRecords(since: db.getRecordSince)),
        ChangeNotifierProvider<LiveRecords>(
          create: (_) => LiveRecords(without: db.getRecordWithout, onError: reportToSentry),
        ),
        ChangeNotifierProvider<LiveGoals>(create: (_) => LiveGoals(onError: reportToSentry)),
        ChangeNotifierProvider<Workouts>(
          create: (context) => Workouts(
            stopwatch: SetStopwatch(persistent: true),
            service: db,
            persistNote: db.setWorkoutExerciseNote,
            persistWorkoutNote: db.setWorkoutNote,
            persistPlan: db.setWorkoutExercisePlan,
            persistPauses: db.setWorkoutPauses,
            pausedAtOf: db.getPausedAt,
            noteFor: Exercises.of(context).noteFor,
            // a program workout's plan, kept from the start and sent once
            // the workout is on the server (#566)
            localPlans: LocalWorkoutPlans(db),
            remotePlans: RemoteWorkoutPlans(api),
            // edits and deletes the server has not heard of (#801)
            owed: LocalOwedWorkouts(db),
            // an unsent edit is told from an unsent finish by the server's word
            replay: api.replayWorkout,
            // where the workout change feed was left (#885)
            feed: LocalWorkoutFeed(db, build: () => AppInfo.of(context).fullVersion),
            remoteService: api,
            remote: RemoteAccess.of(context),
            analytics: analytics,
            onError: reportToSentry,
          ),
        ),
        // After `Workouts`, whose edits and deletes in History move the weeks
        // (#959)
        ChangeNotifierProvider<Stats>(
          create: (context) => Stats(
            onError: reportToSentry,
            service: LocalStats(db),
            workouts: Workouts.of(context),
          ),
        ),
        // History's muscle-group filter (#610): for the run, never stored
        ChangeNotifierProvider<HistoryFilter>(create: (_) => HistoryFilter()),
        ChangeNotifierProvider<Templates>(
          create: (context) => Templates(
            service: db,
            remoteService: api,
            configService: cdn,
            folderService: LocalTemplateFolders(db),
            remoteFolderService: api,
            filingService: RemoteTemplateFiling(api),
            pending: PendingTemplates(db),
            remote: RemoteAccess.of(context),
            analytics: analytics,
            maxTemplates: appConfig.maxTemplates,
            onError: reportToSentry,
          ),
        ),
        // After `Workouts`, whose finished history moves a program's
        // position, and `Templates`, which re-reads the sessions a program
        // writes (#346). Data whatever the feature switch says: off only hides.
        ChangeNotifierProvider<Programs>(
          create: (context) {
            final templates = Templates.of(context);
            final programs = Programs(
              service: LocalPrograms(db),
              remoteService: RemotePrograms(api),
              templates: db,
              workouts: Workouts.of(context),
              onSessionsChanged: templates.reread,
              // a ladder's step (#350): the sessions are the template list's
              onAdvance: (sessions, {required from, required to}) async {
                if (Exercises.of(context).lookup(to) case final exercise?) {
                  await templates.replaceExercise(sessions, from: from, to: exercise);
                }
              },
              // a coach's copy (#558): the user's version of a session, chosen
              // over the coach's
              onKeepSession: templates.keep,
              remote: RemoteAccess.of(context),
              onError: reportToSentry,
            );
            // which sessions are a coach's copy's, written from a revision
            templates.shared = programs;
            // an own exercise a sync left under another name (#616): the
            // templates and the workouts holding a copy read it again. Here
            // because this is the first place that sees all three.
            final workouts = Workouts.of(context);
            final exercises = Exercises.of(context)
              ..onOwnRenamed = (renamed) {
                templates.reread();
                for (final id in renamed) {
                  workouts.reread(id, active: true);
                }
              };
            // an own exercise made offline goes up before what names it (#917):
            // a workout, a template, a program's row
            workouts.namedFirst = exercises.sendOwedCreates;
            // a refused workout is told of (RefusedCreates, once its frame is
            // up): kept refused, not sent again for nobody to hear
            workouts.hearsRefusals = true;
            templates.namedFirst = exercises.sendOwedCreates;
            programs.namedFirst = exercises.sendOwedCreates;
            // one signal (#917): whatever owed thing lands, what may have
            // waited on it goes
            void somethingLanded() {
              // a read after any in flight, which may have passed it over
              unawaited(templates.readAgain());
              unawaited(
                workouts
                    .syncPendingWorkouts()
                    .catchError((Object e, StackTrace s) => reportToSentry(e, stacktrace: s))
                    .whenComplete(programs.sendOwed),
              );
            }

            // beside what another area hung there (goals', made apart)
            final landedBefore = exercises.onCreatesLanded;
            exercises.onCreatesLanded = () {
              landedBefore?.call();
              somethingLanded();
            };
            return programs;
          },
        ),
        // Things to go easy on (#396): the map is content, the list the
        // user's own and health-shaped — on this phone only, and its errors
        // go through the redacting reporter, as health's do
        ChangeNotifierProvider<GoEasy>(
          create: (_) => GoEasy(
            fetch: cdn.getGoEasy,
            readContent: db.getContent,
            storeContent: db.storeContent,
            read: db.getGoEasy,
            store: db.storeGoEasy,
            onError: reportHealthFailure,
          ),
        ),
        // the device's calendars (#391): native, so not in tests or on the web
        ChangeNotifierProvider<ProgramCalendars>(
          create: (_) => ProgramCalendars(
            calendar:
                calendar ??
                switch ((kIsWeb, hasLocalNotifications)) {
                  (false, true) => EventideCalendar(),
                  _ => null,
                },
            onError: reportToSentry,
          )..init(),
        ),
        // After `Workouts`, whose edits and deletes in History move last time
        // (#950)
        ChangeNotifierProvider<PreviousExercises>(
          create: (context) => PreviousExercises(
            service: db,
            readBefore: db.getPreviousSetsBefore,
            readInTemplate: db.getPreviousSetsInTemplate,
            readSessions: db.getSessionCounts,
            workouts: Workouts.of(context),
            onError: reportToSentry,
          ),
        ),
        ChangeNotifierProvider<Preferences>(
          // Loaded here, before there is a session, not with the rest of
          // startup: the router's first decision — onboarding or the app —
          // waits on `Preferences.initialized`, and the sooner that is read
          // the shorter the wait. `_initApp` reads it again with the rest;
          // the second read is harmless.
          create: (_) => Preferences(analytics: analytics)..init(locale: PlatformDispatcher.instance.locale),
        ),
        // Heart's ready-made programs (#352): content, read when a Programs
        // surface first asks for it, and kept on the device between launches
        ChangeNotifierProvider<ProgramLibrary>(
          create: (context) => ProgramLibrary(
            fetch: cdn.getProgramLibrary,
            read: db.getContent,
            store: db.storeContent,
            onError: reportToSentry,
            // read on use: `AppInfo` fills in after this is made, and a
            // program newer than this build is left out (heart-api#276)
            appVersion: () => AppInfo.of(context).version,
          ),
        ),
        ChangeNotifierProvider<WhatsNewBadge>(
          create: (context) => WhatsNewBadge(
            preferences: Preferences.of(context),
            info: AppInfo.of(context),
            // the en notes are the list of what exists; a locale only words them
            // and only those for this platform: no dot for a note that is not ours
            releases: loadReleases(
              rootBundle,
              const Locale('en'),
              platform: defaultTargetPlatform,
              onError: reportToSentry,
            ),
          ),
        ),
        ChangeNotifierProvider<Charts>(
          create: (_) => Charts(
            onError: reportToSentry,
            service: LocalCharts(db),
          ),
        ),
        ChangeNotifierProvider<Goals>(
          create: (context) {
            final goals = Goals(
              service: LocalGoals(db),
              remoteService: api,
              remote: RemoteAccess.of(context),
              onError: reportToSentry,
            );
            // a goal on an own exercise made offline waits for it (#917), and
            // goes once it lands, with whatever else waited on it
            final exercises = Exercises.of(context);
            goals.namedFirst = exercises.sendOwedCreates;
            final landed = exercises.onCreatesLanded;
            exercises.onCreatesLanded = () {
              landed?.call();
              unawaited(goals.pushPending());
            };
            return goals;
          },
        ),
        // Workouts planned for a day to come (#871): on this device only, as
        // nothing on the server holds one yet. Read whatever the switch says;
        // off only hides them.
        ChangeNotifierProvider<DayPlans>(
          create: (_) => DayPlans(
            local: LocalDayPlans(db),
            analytics: analytics,
            onError: reportToSentry,
            now: () => clock.now(),
          ),
        ),
        // Suspicious entries (#428): kept and synced whatever the switch says;
        // the switch decides what is marked and counted (EntryReviewPresenter)
        ChangeNotifierProvider<Anomalies>(
          create: (context) => Anomalies(
            service: LocalAnomalies(db),
            remoteService: api,
            remote: RemoteAccess.of(context),
            onError: reportToSentry,
          ),
        ),
        // The developer API's tokens (#271): server-only, read when their page
        // opens, gated by the same remote leg as everything else.
        ChangeNotifierProvider<ApiTokens>(
          create: (context) => ApiTokens(
            service: RemoteApiTokens(api),
            remote: RemoteAccess.of(context),
            onError: reportToSentry,
          ),
        ),
        // The apps the account let in through OAuth (#448): server-only too,
        // read when the same page opens.
        ChangeNotifierProvider<ConnectedApps>(
          create: (context) => ConnectedApps(
            service: RemoteConnectedApps(api),
            remote: RemoteAccess.of(context),
            onError: reportToSentry,
          ),
        ),
        // Coaching's connections and hidden workouts (#552, #566): server-only,
        // and read only once a coaching feature is on, so with both off nothing
        // goes over the wire.
        ChangeNotifierProvider<Coaching>(
          create: (context) => Coaching(
            service: RemoteCoaching(api),
            remote: RemoteAccess.of(context),
            onError: reportToSentry,
            analytics: analytics,
            // the last connections read, shown at a cold start (#918)
            snapshots: LocalSnapshots(db),
          ),
        ),
        // The push client's registration and settings (#567, #554):
        // server-only, and used only while a coaching switch is on.
        ChangeNotifierProvider<Pushes>(
          create: (context) => Pushes(
            service: RemotePushes(api),
            remote: RemoteAccess.of(context),
            onError: reportToSentry,
            snapshots: LocalSnapshots(db),
          ),
        ),
        // This device's encryption keys and what carries them (#555): made and
        // published only while a coaching switch is on, or Body for an account
        // (keysRun, DeviceKeysPresenter).
        ChangeNotifierProvider<DeviceKeys>(
          create: (context) => DeviceKeys(
            service: RemoteDeviceKeys(api),
            vault: keyVault,
            remote: RemoteAccess.of(context),
            onError: reportToSentry,
            // a coach's notes are Coach people's, and body numbers Body's
            // (#910), which the same keys lock: with both off, a new device
            // of the account's hears nothing of them (keys only one who wrote
            // holds, so the entitlement adds nothing here)
            sharesNoteKeys: () => Preferences.of(context).isOn(.coachPeople) || Preferences.of(context).isOn(.body),
            kind: FormFactorWatch.thisDevice,
          ),
        ),
        // Coaching messages (#556): sealed on this device with its keys,
        // kept here as the server keeps them, ciphertext, and read only from
        // a coaching screen, which exists only with a switch on.
        ChangeNotifierProvider<Messages>(
          create: (context) => Messages(
            service: RemoteThreads(api),
            local: LocalThreads(db),
            cipher: DeviceKeys.of(context),
            remote: RemoteAccess.of(context),
            onError: reportToSentry,
            // the link's fingerprint names the coach's keys: it checks the
            // other person only where this one is the student, since the
            // same connection seen from the coach's side is someone else
            fingerprintFor: (thread) => switch (thread.connectionId) {
              final String id when Coaching.of(context).coaches.any((each) => each.connectionId == id) =>
                Preferences.of(context).coachFingerprint(id),
              _ => null,
            },
            analytics: analytics,
            roleFor: (thread) {
              final connections = Coaching.of(context).all;
              return connections.where((each) => each.connectionId == thread.connectionId).firstOrNull?.role;
            },
          ),
        ),
        // A coach's notes on their clients (#556): sealed for the coach's
        // own devices, kept here as ciphertext, and read only from a coach's
        // screen, which exists only with Coach people on.
        ChangeNotifierProvider<CoachNotes>(
          create: (context) => CoachNotes(
            service: RemoteNotes(api),
            local: LocalNotes(db),
            cipher: DeviceKeys.of(context),
            remote: RemoteAccess.of(context),
            onError: reportToSentry,
            analytics: analytics,
          ),
        ),
        // Body numbers (#910): sealed for the account's own devices, kept
        // here as ciphertext. Health-shaped, so a failure is reported by its
        // type alone.
        ChangeNotifierProvider<Body>(
          create: (context) => Body(
            service: RemoteEntries(api),
            local: LocalEntries(db),
            cipher: DeviceKeys.of(context),
            // locked until the keys start after a cold launch: shown again then
            keys: DeviceKeys.of(context),
            remote: RemoteAccess.of(context),
            onError: reportHealthFailure,
          ),
        ),
        // Check-ins (#910): a coach's schedule and a client's check-ins,
        // sealed for the two of them under their conversation's thread keys.
        ChangeNotifierProvider<CheckIns>(
          create: (context) =>
              checkIns?.call(context) ??
              CheckIns(
                service: RemoteCheckIns(api),
                local: LocalCheckIns(db),
                now: clock.now,
                cipher: DeviceKeys.of(context),
                remote: RemoteAccess.of(context),
                onError: reportHealthFailure,
                connections: () => [
                  for (final each in Coaching.of(context).all)
                    if ((each.status == .active || each.status == .paused) && each.role != .peer) ?each.connectionId,
                ],
                pausedOf: (connectionId) => Coaching.of(
                  context,
                ).all.any((each) => each.connectionId == connectionId && each.status == .paused),
                // from the connections the device holds: no thread, no network
                sides: Coaching.of(context),
                // locked until the keys start after a cold launch: shown again then
                keys: DeviceKeys.of(context),
                sideOf: (connectionId, me) {
                  final connection = Coaching.of(context).all
                      .where((each) => each.connectionId == connectionId)
                      .firstOrNull;
                  // a connection to someone this account coaches is a coach's
                  return switch (connection?.role) {
                    .coach => (coachId: me, clientId: connection!.targetId, fingerprint: null),
                    .student => (
                      coachId: connection!.targetId,
                      clientId: me,
                      fingerprint: Preferences.of(context).coachFingerprint(connectionId),
                    ),
                    .peer || null => null,
                  };
                },
                // the device's own copy of the thread first
                threadOf: (connectionId) async => (await Messages.of(context).threadFor(connectionId)).id,
                // and what showing opens with: the device's copy alone
                heldThreadOf: (connectionId) => Messages.of(context).threadOf(connectionId)?.id,
              ),
        ),
        // A coach's work on a client's copy (#558): server-only, read when
        // the coach opens it.
        ChangeNotifierProvider<ClientPrograms>(
          create: (context) => ClientPrograms(
            service: RemoteClientPrograms(api),
            remote: RemoteAccess.of(context),
            onError: reportToSentry,
            analytics: analytics,
          ),
        ),
        // A coach's roster and feed (#559): server-only, read when the
        // Clients tab opens, which is there only with Coach people on. After
        // [ClientPrograms], which it hands a client's copies to.
        ChangeNotifierProvider<Roster>(
          create: (context) => Roster(
            service: RemoteRoster(api),
            // the clock the Clients page asks how old a read is (#952)
            now: clock.now,
            remote: RemoteAccess.of(context),
            onError: reportToSentry,
            analytics: analytics,
            // the copies sent to a client come with their record
            onPrograms: (studentId, programs) => ClientPrograms.of(context).keepManaged(studentId, programs),
            snapshots: LocalSnapshots(db),
          ),
        ),
        // Reactions to workouts (#580): server-only, read when a coaching
        // screen, or a workout shown with Your coach on, asks.
        ChangeNotifierProvider<WorkoutReactions>(
          create: (context) => WorkoutReactions(
            service: RemoteReactions(api),
            remote: RemoteAccess.of(context),
            onError: reportToSentry,
            analytics: analytics,
          ),
        ),
        // A coach's library (#557): server-only, read when the Programs tab
        // of the Coaching space opens. A body names exercises by id, which
        // the coach's own catalog turns back into exercises.
        ChangeNotifierProvider<CoachLibrary>(
          create: (context) {
            final exercises = Exercises.of(context);
            final library = CoachLibrary(
              service: RemoteCoachLibrary(api),
              exerciseOf: exercises.lookup,
              remote: RemoteAccess.of(context),
              onError: reportToSentry,
              analytics: analytics,
              snapshots: LocalSnapshots(db),
            )..namedFirst = exercises.sendOwedCreates;
            // a program left unsaved for an own exercise made offline goes
            // once it lands (#917), beside what else waited on it
            final landed = exercises.onCreatesLanded;
            exercises.onCreatesLanded = () {
              landed?.call();
              unawaited(library.retryWaiting());
            };
            return library;
          },
        ),
        ChangeNotifierProvider<Health>(
          // No remote service, deliberately: health data never leaves the
          // device. `healthStore()` degrades to a no-op reader off mobile.
          create: (_) => Health(
            device: healthDevice ?? healthStore(),
            local: db,
            onError: reportHealthFailure,
          ),
        ),
        // What a day looked like when it was set aside (#445): taken as the
        // skip is made, on this phone only. Health values pass through it, so
        // it has no remote leg and its errors go through the redacting
        // reporter, as health's do. Not lazy: it is what Programs tells of a
        // skip, whether or not a page has asked for one yet.
        Provider<SkipSnapshots>(
          lazy: false,
          create: (context) {
            final health = Health.of(context);
            final snapshots = SkipSnapshots(
              store: LocalSkipSnapshots(db),
              trainingBefore: (at, userId) async {
                return trainingOf(await db.getLensSets(at.subtract(skipTrainingReach), at, userId: userId), at);
              },
              healthOf: (metric) => health[metric],
              onError: reportHealthFailure,
            );
            Programs.of(context)
              ..onSkipped = snapshots.take
              ..onUnskipped = snapshots.drop
              ..onSkipReplaced = snapshots.move;
            return snapshots;
          },
        ),
        ChangeNotifierProvider<Alarms>(
          // same contract as _WorkoutTimeoutScheduler: with notifications off
          // the plugin is never initialized, so no call may reach it — and a
          // sign-out (or a uid switch) stops the timer through this
          create: (_) => Alarms(
            cancelRestTimerNotifications: switch (hasLocalNotifications ?? false) {
              true => cancelExerciseNotification,
              false => null,
            },
            // a rest outlives the process (#141); tests keep it in memory
            store: switch (hasLocalNotifications ?? false) {
              true => const PreferencesRestStore(),
              false => null,
            },
          ),
        ),
        // The pull half of "the app is catching up": after `Workouts`, whose
        // paging it drives, and above `Upsync`, whose completion callback
        // reaches it through `_resync` (#113). It waits for the replay through
        // `RemoteAccess` rather than through provider order.
        ChangeNotifierProvider<Backfill>(
          create: (context) => Backfill(
            local: LocalMirror(db),
            remote: RemoteAccountSummary(api),
            nextPage: Workouts.of(context).backfillPage,
            access: RemoteAccess.of(context),
            analytics: analytics,
            onError: reportToSentry,
          ),
        ),
        // The replay of an anonymous session's store into the account it
        // becomes. Reads and writes the mirror through the same adapters the
        // notifiers use, talks to the server through the same Api, and when
        // it is done the notifiers above re-pull what the server now holds.
        ChangeNotifierProvider<Upsync>(
          // Held in a local and handed to its own callback rather than read
          // back with `Upsync.of`: this context is the one creating the
          // provider, so it cannot resolve it.
          create: (context) {
            late final Upsync upsync;
            return upsync = Upsync(
              notes: ExerciseNotes(db, api),
              local: LocalUpsync(db),
              remote: RemoteUpsync(api),
              exercises: db,
              folders: LocalTemplateFolders(db),
              templates: db,
              workouts: db,
              goals: LocalGoals(db),
              programs: LocalPrograms(db),
              access: RemoteAccess.of(context),
              analytics: analytics,
              onError: reportToSentry,
              onComplete: () => _resync(context, upsync),
            );
          },
        ),
        // Last of the state classes: its callbacks below reach every one of
        // them through this context, which only sees what is provided above.
        // Auth owns its SettingsSync: built in the same breath and disposed with
        // it, so opt-in answers (#138) and the week's first day (#339) follow
        // the account from the moment there is a session. A provider of its
        // own would have to be eager — nothing reads it — and building eagerly
        // started Auth earlier than the app does, ahead of the state its
        // callbacks reach into.
        ListenableProvider<Auth>(
          dispose: (_, auth) {
            _settingsSyncs[auth]?.dispose();
            auth.dispose();
          },
          create: (context) {
            // the uid the API client's token was last handed over for
            String? current;
            final auth = Auth(
              service: api,
              remote: RemoteAccess.of(context),
              analytics: analytics,
              // Read on use, not now: `AppInfo` fills in asynchronously and
              // has not finished at this point in the tree.
              appleBundleId: () => AppInfo.of(context).packageName,
              onEnter: (session, userId) => _initApp(
                context,
                session,
                userId,
                hasLocalNotifications: hasLocalNotifications,
              ),
              // Firebase refreshed the token under a running session
              onToken: api.reauthenticate,
              // the token a start-up went without, now on the client (#915)
              onConnected: (uid) => _connected(context, uid),
              // "Erase my data": the anonymous session's store is this
              // device's alone, so the wipe is the local database's to do
              onErase: db.eraseUser,
              // An anonymous session became an account: its rows move onto the
              // account's uid where that changed, and a replay is owed either
              // way — before the new uid is keyed into anything below.
              onLink: (from, to) async {
                final upsync = Upsync.of(context);
                final preferences = Preferences.of(context);
                await upsync.claim(from: from, to: to);
                if (from != to) await preferences.rekeyUser(from, to);
              },
              onUserChange: (user) {
                // A session ended or changed hands: its token goes before
                // anything can dial out as the next one, and the remote leg
                // stays closed until that one's own token lands (#363). The
                // same uid re-reported — a token refresh, a profile edit —
                // keeps it.
                if (user?.id != current) {
                  api.unauthenticate();
                  // and whatever waited for its launch is let go: the reads
                  // find the session gone, and the next launch waits afresh
                  OpeningReads.maybeOf(context)?.settle();
                }
                router.refresh();
                switch ((keyedUserId(context), user)) {
                  // The session ended without the app's own log out, which
                  // clears on its way out and leaves nothing keyed: Firebase
                  // signs a user out by itself on a revoked or expired token
                  // or a deleted or disabled account, and the server can
                  // report the account gone (#671). Without this, the
                  // anonymous session minted next showed the account's
                  // history, goals and dashboard.
                  case (String _, null):
                    _sessionLost(context, router);
                  // One uid replacing another: an account signed into from an
                  // anonymous session, which has no such moment either.
                  case (String keyed, final next?) when next.id != keyed:
                    clearUserState(context);
                  case _:
                }
                current = user?.id;
                // Exercises forgets it was initialized on a clear, which is
                // what makes `_initApp` run the full startup again for the
                // next uid.
                keyUserState(context, user?.id);
                if (user?.id case String id) unawaited(_prepareOpening(context, id));
              },
              onError: reportToSentry,
              firebase: firebaseAuth,
              isWeb: kIsWeb,
            );
            _settingsSyncs[auth] = SettingsSync(
              preferences: Preferences.of(context),
              auth: auth,
              onError: reportToSentry,
            );
            return auth;
          },
        ),
        Provider<Scrolls>(
          create: (_) => Scrolls(),
        ),
        // "Export my data": reads the mirror straight, through the same
        // adapters the notifiers use, so what goes in the file is what the
        // device holds — no server, and nothing from the health tables.
        // The mirror being *whole* is `Backfill`'s job, not this page's.
        Provider<DataExport>(
          create: (_) => DataExport(
            workouts: db,
            templates: db,
            folders: LocalTemplateFolders(db),
            exercises: db,
            goals: LocalGoals(db),
            programs: LocalPrograms(db),
            plans: LocalDayPlans(db),
          ),
        ),
        // its other half (#329): Heart's own JSON export read back into the
        // mirror through the same adapters, for the upsync to carry onwards
        Provider<DataImport>(
          create: (_) => DataImport(
            workouts: db,
            templates: db,
            folders: LocalTemplateFolders(db),
            exercises: db,
            goals: LocalGoals(db),
            programs: LocalPrograms(db),
            plans: LocalDayPlans(db),
            ratedSets: db.getRatedSetCount,
          ),
        ),
      ],
      builder: (_, _) {
        return EntryReviewPresenter(
          leaveOutDiscarded: (on) => db.leavesOutDiscarded = on,
          // coaching's connections, read only with a coaching switch on (#566)
          child: CoachingPresenter(
            onSpaceAvailable: router.refresh,
            onPendingInvitation: (token, fingerprint) => router.openInvitation(token, fingerprint: fingerprint),
            child: Consumer<AppTheme>(
              builder: (_, theme, _) {
                return _App(
                  theme: theme,
                  config: appConfig,
                  router: router,
                  hasLocalNotifications: hasLocalNotifications ?? true,
                  pushClient: pushClient,
                );
              },
            ),
          ),
        );
      },
    );
  }
}

/// Each [Auth]'s [SettingsSync], keyed on the Auth itself: the provider's
/// `create` and `dispose` are separate closures, and a local in `build` would
/// be a different variable by the time a rebuilt tree disposes.
final _settingsSyncs = Expando<SettingsSync>('settingsSync');

class _App extends StatefulWidget {
  final AppTheme theme;
  final AppConfig config;
  final HeartRouter router;
  final bool hasLocalNotifications;
  final PushClient? pushClient;

  const new({
    required this.theme,
    required this.config,
    required this.router,
    required this.hasLocalNotifications,
    this.pushClient,
  });

  @override
  State<_App> createState() => _AppState();
}

class _AppState extends State<_App> with WidgetsBindingObserver {
  /// The app's only lifecycle hook, and it sits here because [_App] is the
  /// highest widget that can still read the providers above it.
  late final AppReturns _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppReturns(_onReturn, onResume: _onResume);
    // for didChangeLocales; the listener above cannot carry it
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _lifecycle.dispose();
    super.dispose();
  }

  /// Health is the one thing whose truth can change while Heart is in the
  /// background: its permissions are granted in another app entirely, and the
  /// platform never tells us what was decided there. See [Health.onResume],
  /// which throttles itself — this fires on every alt-tab.
  ///
  /// The session is the other: a first launch offline could not mint an
  /// anonymous uid, and coming back is the natural moment to try again.
  void _onResume() {
    if (!mounted) return;
    Health.of(context).onResume();
    Auth.of(context).ensureSession();
  }

  /// Back from elsewhere: what may have changed meanwhile is read again. Not
  /// after a photo picker or a permission, which resume the app too.
  void _onReturn() {
    if (!mounted) return;
    final auth = Auth.of(context);
    // an account whose launch could not reach the server, now perhaps online
    auth.registerAgain();
    // decisions still owed go out; the list itself is read once a week,
    // however often the app comes back (#820)
    Anomalies.of(context).pull();
    // a coach's edits to their copies, whose push may never have come (#558);
    // a coach's programs run under Your coach alone (#593)
    final preferences = Preferences.of(context);
    // workouts logged, changed or deleted elsewhere meanwhile: by a coach
    // (#560), another device, or an assistant they connected (#801), read off
    // the change feed (#885). Throttled where it is read
    final workouts = Workouts.of(context);
    final refreshed = workouts.refreshHistory();
    _catchUp(
      Stats.of(context),
      after: refreshed,
      onError: reportToSentry,
    );
    if (_growsLogged(preferences)) {
      final templates = Templates.of(context);
      final programs = Programs.of(context);
      final coached = programs.pullCoached().then(templates.pull);
      // a session the coach logged for them while they were away (#560): once
      // the copies and the sessions it names are read, over moves read afresh
      _growLogged(
        workouts,
        templates,
        programs,
        shown: preferences.programShown,
        read: (coached, refreshed).wait,
        reread: true,
      );
    }
    // templates and folders made or replaced elsewhere, by an assistant or
    // another device (#448): nothing tells the app of those. Once a minute
    // at most, as the coach's copies above: a workout goes to the music and
    // back many times
    Templates.of(context).refresh(freshFor: const Duration(minutes: 1));
    // messages whose push may never have come (#556)
    if (coachingRuns(preferences, auth)) Messages.of(context).resume();
    // a coach's schedule and a client's check-ins, once anything was read (#910)
    // read again only for whom it's there: a client with Body, a coach
    if ((bodyRuns(context) && preferences.isOn(.yourCoach)) || preferences.isOn(.coachPeople)) {
      CheckIns.of(context).resume();
    }
    // a coach's notes, only where the Coaching space is there and keys run
    if (preferences.isOn(.coachPeople) && (auth.user?.mayCoach ?? false) && DeviceKeys.of(context).supported) {
      CoachNotes.of(context).resume();
    }
    // body numbers another device logged (#910), once anything was read
    // Body's own rule: on, for an account, where the keys can be kept
    if (bodyRuns(context)) Body.of(context).resume();
    // a language change whose library fetch failed is retried here; the same
    // tag as the catalog's is a no-op (heart-of-yours#612)
    final exercises = Exercises.of(context)..onLocaleChanged(languageTag());
    // and a library start-up went on without (#723)
    if (exercises.libraryUnavailable) exercises.retryLibrary();
    // an own exercise edited with the server out of reach (#616), the marks
    // a launch couldn't read, and what waited to be said (#917)
    exercises.resume();
  }

  /// Localized backend content (the exercise catalog) is served per request
  /// from `Accept-Language`, so a device language change makes every cached
  /// localized string stale: restate the header, then re-fetch. Order matters
  /// — the re-fetch must go out under the new tag.
  @override
  void didChangeLocales(List<Locale>? locales) {
    final tag = languageTag(locales?.firstOrNull);
    Api.instance.localize(tag);
    if (mounted) {
      Exercises.of(context).onLocaleChanged(tag);
      // sample templates carry names picked at fetch time — same staleness,
      // same cure
      Templates.of(context).onLocaleChanged();
    }
  }

  @override
  Widget build(BuildContext context) {
    // Both brightnesses come from the picked preset's hand-tuned token sets;
    // the seed-color machinery (user-picked and remote-config) is retired.
    final light = theme(widget.theme.preset, .light);
    final dark = theme(widget.theme.preset, .dark);

    final app = MaterialApp.router(
      theme: light,
      darkTheme: dark,
      themeMode: widget.theme.mode,
      debugShowCheckedModeBanner: false,
      routerConfig: widget.router.config,
      // Wraps every route below Localizations so it can read L/AppConfig and
      // reach a ScaffoldMessenger for the notifications-off reminder.
      //
      // The bridge is for the dependencies still on flutter/material.dart
      // (markdown_widget, flutter_body_atlas, reorderable_grid and friends —
      // #188). Their `Theme.of` cannot see this app's theme and falls back to
      // the framework's default light one, silently: list bullets went black
      // on the dark theme. This hands them a copy of ours, and the framework's
      // localizations. Deprecated as a migration crutch; it goes when the last
      // of them moves to material_ui.
      // ignore: deprecated_member_use
      builder: (context, child) => MaterialUiCompatibilityBridge(
        child: _WorkoutTimeoutScheduler(
          enabled: widget.hasLocalNotifications,
          child: OngoingWorkoutPresenter(
            // the same gate: off means tests, web, or a build that never
            // initialised the notifications plugin the Android side posts through
            surface: switch (widget.hasLocalNotifications) {
              true => ongoingWorkoutSurface(Theme.of(context).platform),
              false => null,
            },
            child: WatchPresenter(
              // the same gate, for tests and the web; the watch itself needs no
              // notifications
              link: switch (widget.hasLocalNotifications) {
                true => watchLink(Theme.of(context).platform),
                false => null,
              },
              child: KeepAwakePresenter(
                child: SystemShortcutsPresenter(
                  // the same gate again: the assistant layer is native
                  shortcuts: switch (widget.hasLocalNotifications) {
                    true => systemShortcuts(Theme.of(context).platform),
                    false => null,
                  },
                  child: HomeWidgetsPresenter(
                    // the same gate again: the widgets are native
                    widgets: switch (widget.hasLocalNotifications) {
                      true => homeWidgets(Theme.of(context).platform),
                      false => null,
                    },
                    child: GoalsWidgetPresenter(
                      // the same gate again: the widgets are native (#368)
                      widget: switch (widget.hasLocalNotifications) {
                        true => goalsWidget(Theme.of(context).platform),
                        false => null,
                      },
                      child: PausePresenter(
                        child: ProgramCalendarPresenter(
                          // the push client (#567), running only with a
                          // coaching switch on; the same gate again, since
                          // it posts through the notifications plugin
                          child: PushPresenter(
                            client:
                                widget.pushClient ??
                                switch ((widget.hasLocalNotifications, kIsWeb)) {
                                  (true, false) => FirebasePushClient(Theme.of(context).platform),
                                  _ => null,
                                },
                            // this device's encryption keys (#555), by the
                            // push client's rule
                            child: DeviceKeysPresenter(
                              // the name of a template kept beside the one
                              // that replaced it (#448)
                              child: KeptTemplatesPresenter(
                                // the server reminds of check-ins only with Body and Your coach on (#910)
                                child: CheckInsPresenter(child: child ?? const SizedBox.shrink()),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      // Every locale heart_language ships — the backend serves exercise
      // content per request from `Accept-Language` (which states the raw
      // device locale, see `languageTag()`), so content can even lead the
      // chrome: a locale with translated exercises but no ARB yet still gets
      // localized content under English chrome. Every date in the app is
      // `DateFormat(…, localeName)`, so the resolved locale also carries
      // regional conventions (the `en_CA` "6/19" lesson).
      supportedLocales: L.supportedLocales,
      localizationsDelegates: localizationsDelegates,
    );

    if (!widget.config.allowsFeedbackFeature) return app;

    final lightFeedback = _feedbackTheme(light, sheetIsDraggable: false);
    final darkFeedback = _feedbackTheme(dark);
    // feedback's ThemeMode is flutter/material.dart's, so ours cannot be passed
    // on; the mode picks what goes in each slot instead, and feedback's own
    // default — follow the platform — does the rest
    return BetterFeedback(
      theme: switch (widget.theme.mode) {
        .dark => darkFeedback,
        .light || .system => lightFeedback,
      },
      darkTheme: switch (widget.theme.mode) {
        .light => lightFeedback,
        .dark || .system => darkFeedback,
      },
      // The app's own delegates, above the app. Flutter draws a text field's
      // copy/paste toolbar in the *root* overlay, and feedback's overlay is the
      // root one — above MaterialApp and its Localizations. feedback supplies
      // flutter/material.dart's MaterialLocalizations only, while the toolbar is
      // material_ui's and looks up material_ui's: without these, a long press in
      // any text field threw "No MaterialLocalizations found".
      localizationsDelegates: localizationsDelegates,
      child: app,
    );
  }
}

/// feedback's theme, from ours.
///
/// feedback is still on flutter/material.dart, and its colour scheme is that
/// library's type, which ours is not. So its own default scheme is copied with
/// our colours rather than ours passed in.
FeedbackThemeData _feedbackTheme(ThemeData theme, {bool sheetIsDraggable = true}) {
  final ThemeData(:colorScheme, :textTheme) = theme;
  final data = FeedbackThemeData(
    sheetIsDraggable: sheetIsDraggable,
    brightness: colorScheme.brightness,
    feedbackSheetColor: colorScheme.surface,
    bottomSheetDescriptionStyle: textTheme.titleMedium!,
    bottomSheetTextInputStyle: textTheme.bodyMedium!,
    activeFeedbackModeColor: colorScheme.primary,
  );
  return data.copyWith(
    colorScheme: data.colorScheme.copyWith(
      brightness: colorScheme.brightness,
      primary: colorScheme.primary,
      onPrimary: colorScheme.onPrimary,
      primaryContainer: colorScheme.primaryContainer,
      onPrimaryContainer: colorScheme.onPrimaryContainer,
      secondary: colorScheme.secondary,
      onSecondary: colorScheme.onSecondary,
      error: colorScheme.error,
      onError: colorScheme.onError,
      surface: colorScheme.surface,
      onSurface: colorScheme.onSurface,
      onSurfaceVariant: colorScheme.onSurfaceVariant,
      surfaceContainerHighest: colorScheme.surfaceContainerHighest,
      outline: colorScheme.outline,
      outlineVariant: colorScheme.outlineVariant,
    ),
  );
}

/// Manages the active-workout idle-timeout notification and the
/// notifications-off reminder. Sits below Localizations (via MaterialApp's
/// builder), so it can read L / [AppConfig] and reach a [ScaffoldMessenger].
///
/// Any change to the active workout counts as activity and pushes the timeout
/// notification back to `now + AppConfig.workoutTimeout`; finishing or
/// cancelling the workout clears it.
class _WorkoutTimeoutScheduler extends StatefulWidget {
  final Widget child;

  /// Mirrors HeartApp.hasLocalNotifications: when false, the notifications
  /// plugin is never initialized, so no call here may reach it.
  final bool enabled;

  const new({required this.child, required this.enabled});

  @override
  State<_WorkoutTimeoutScheduler> createState() => _WorkoutTimeoutSchedulerState();
}

class _WorkoutTimeoutSchedulerState extends State<_WorkoutTimeoutScheduler> {
  Workouts? _workouts;
  bool _hadActiveWorkout = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final workouts = Workouts.of(context);
    if (!identical(workouts, _workouts)) {
      _workouts?.removeListener(_onWorkoutsChanged);
      _workouts = workouts..addListener(_onWorkoutsChanged);
      _hadActiveWorkout = workouts.hasActiveWorkout;
      // Schedule for a workout already in progress at startup (a resume).
      if (workouts.hasActiveWorkout && !workouts.isPaused) _scheduleTimeout();
    }
  }

  @override
  void dispose() {
    _workouts?.removeListener(_onWorkoutsChanged);
    super.dispose();
  }

  void _onWorkoutsChanged() {
    if (!widget.enabled) return;
    final workouts = _workouts;
    if (workouts == null) return;

    final active = workouts.hasActiveWorkout;
    switch ((active, workouts.isPaused)) {
      case (true, false):
        _scheduleTimeout();
        // A fresh start (not every subsequent change): if the user kept rest
        // timers but has since revoked notifications, remind them.
        if (!_hadActiveWorkout) _remindIfNotificationsOff();
      // paused on purpose (#134), so not idle: nothing to remind them of
      // until it runs again, and resuming schedules it afresh
      case (true, true):
      case (false, _):
        cancelWorkoutTimeoutNotification();
    }
    _hadActiveWorkout = active;
  }

  void _scheduleTimeout() {
    if (!widget.enabled || !mounted) return;
    final L(:workoutTimeoutTitle, :workoutTimeoutBody) = L.of(context);
    scheduleWorkoutTimeoutNotification(
      DateTime.now().add(AppConfig.of(context).workoutTimeout),
      title: workoutTimeoutTitle,
      body: workoutTimeoutBody,
    );
  }

  /// Says what is lost while notifications are off, once a workout has started.
  ///
  /// It used to open with `if (!Timers.of(context).isNotEmpty) return` — only
  /// worth mentioning to someone using rest timers. That made sense when rest
  /// timers were the only notification the app sent. They are not: the
  /// unfinished-workout reminder goes to everyone who starts a workout, and
  /// gating its warning on a feature it has nothing to do with meant the people
  /// most likely to be surprised were the ones never told. The gate is now the
  /// user's own answer instead.
  Future<void> _remindIfNotificationsOff() async {
    final preferences = Preferences.of(context);
    final userId = Auth.of(context).user?.id;
    if (preferences.notificationsReminderDismissed(userId)) return;

    final enabled = await hasNotificationsPermission(Theme.of(context).platform);
    if (enabled || !mounted) return;

    final L(:notificationsOffPrompt, :notificationsOffEnable, :notificationsOffLater, :notificationsOffNever) = L.of(
      context,
    );
    promptNotificationsOff(
      context,
      message: notificationsOffPrompt,
      enableLabel: notificationsOffEnable,
      laterLabel: notificationsOffLater,
      neverLabel: notificationsOffNever,
      onNever: () => preferences.dismissNotificationsReminder(userId),
    );
  }

  @override
  Widget build(BuildContext context) => RefusedCreatesPresenter(child: widget.child);
}

Future<void> _initApp(
  BuildContext context,
  String? sessionToken,
  String? userId, {
  bool? hasLocalNotifications,
}) async {
  return Zone.root.run(() async {
    // a session reported after the tree is gone — a test's teardown, a
    // process on its way out — has nothing to initialize; the state it would
    // read is disposed
    if (!context.mounted) return;
    final workouts = Workouts.of(context);
    final alarms = Alarms.of(context);
    if (hasLocalNotifications ?? false) {
      initNotifications(
        platform: Theme.of(context).platform,
        // A notification that will not schedule is reported rather than thrown,
        // so it reaches Sentry without taking a screen down with it.
        onError: (error, {stacktrace}) => reportToSentry(error, stacktrace: stacktrace),
        onExerciseNotification: (exerciseId) async {
          // exercises with a timer emit a local notification
          // when tapped on, it will:
          // - redirect the user to the workout page
          final HeartRouter(:goToActiveWorkout, :config, :goToWorkouts) = HeartRouter.of(context);
          // a tap that launched the app arrives before the workout is loaded
          await _activeWorkoutResolved(workouts);

          if (workouts.activeWorkout != null) {
            if (config.state.path != '/activeWorkout') {
              goToActiveWorkout();
              Future.delayed(const Duration(milliseconds: 300)).then(
                (_) {
                  // - trigger a slight animation highlighting the exercise
                  workouts.pointAt(exerciseId);
                },
              );
            } else {
              workouts.pointAt(exerciseId);
            }
          } else {
            // a notification banner might still be there even if the workout was finished or cancelled
            goToWorkouts();
          }
        },
        onWorkoutTimeoutNotification: () => _openActiveWorkout(context, idle: true),
        // the ongoing workout on Android's lock screen and shade
        onOngoingWorkoutNotification: () => _openActiveWorkout(context),
        onUnknownNotification: reportToSentry,
      );
    }

    final info = AppInfo.of(context);
    final appConfig = AppConfig.of(context);

    /// Completes once the API carries the session's token.
    ///
    /// Awaited before anything below dials out. Until it lands the remote leg
    /// stays closed ([RemoteAccess.hasToken]), so a sweep started ahead of it
    /// would not fail, it would quietly skip its server half for the session.
    final authenticated = _initAppInfo(context).then(
      (_) {
        _initApi(
          config: appConfig,
          sessionToken: sessionToken,
          appVersion: info.fullVersion,
        );

        AppImage.headers = imageHeaders(config: appConfig, appVersion: info.version, isWeb: kIsWeb);
      },
    );

    final exercises = Exercises.of(context);
    final Exercises(:isInitialized, :init) = exercises;

    // From here the launch dials out, once the token below is on the client.
    // What the opening page shows goes first; the rest of the session's reads
    // (flagged entries here, coaching's and the device's keys in their
    // presenters) wait until that is in, so one launch is not one burst
    // (#676). Said now, before the first await: the presenters hear of the
    // token the moment it lands. Only where the full start-up runs for an
    // account: nothing else has reads to wait for.
    final opening = OpeningReads.maybeOf(context);
    final launch = switch (opening) {
      final OpeningReads opening when !isInitialized && sessionToken != null => opening.begin(),
      _ => null,
    };
    // this launch's alone to open: one that ended says nothing of the next
    void opened() {
      if (launch != null) opening?.settle(launch);
    }

    final templates = Templates.of(context);
    final programs = Programs.of(context);
    final prefs = Preferences.of(context);
    final theme = AppTheme.of(context);
    final timers = Timers.of(context);
    final previous = PreviousExercises.of(context);
    final router = HeartRouter.of(context);
    final charts = Charts.of(context);
    final stats = Stats.of(context);
    final health = Health.of(context);

    await Future.wait(
      [
        prefs.init(locale: View.of(context).platformDispatcher.locale),
        authenticated,
      ],
    );

    // Nobody awaits startup, so the tree can be torn down while this is still
    // in flight. Everything below notifies a provider, and notifying a disposed
    // one throws — which in a test takes the whole shell process with it.
    if (!context.mounted) return;

    // Before anything below dials out: an account whose store is still owed a
    // replay keeps the remote leg closed to the sweeps until the replay is
    // done (see RemoteAccess.replaying). An anonymous session owes nothing.
    final upsync = Upsync.of(context);
    final backfill = Backfill.of(context);
    // An account's, token or not: the ledger is on the device, and a start-up
    // that went ahead without its token (#915) still owes the replay first.
    final owed = switch ((RemoteAccess.of(context).account, userId)) {
      (true, String uid) => await upsync.restore(uid),
      _ => false,
    };
    if (!context.mounted) return;

    theme
      ..preset = Preset.fromStored(prefs.getBaseColor(userId))
      ..toMode(prefs.themeMode);

    // `onUserChange` has already set the id — it runs before this — and the
    // token is on the client. The profile may have started a goals run before
    // it was; this one then follows it with the server's copy.
    Goals.of(context).init();
    DayPlans.of(context).init();
    // What is flagged and discarded is read from the device at once: totals
    // leave discarded entries out from the first frame. The server's list
    // over it is the part that waits.
    final anomalies = Anomalies.of(context);
    anomalies.read().whenComplete(() {
      switch (opening) {
        case final OpeningReads opening:
          opening.after(anomalies.pull);
        case null:
          anomalies.pull();
      }
    });
    // the replay resumes from the ledger, so a launch mid-run picks up where
    // the last one stopped. Not without the token: its requests would go out
    // with none, and `_connected` runs it once the token is in (#915)
    if (owed && userId != null && sessionToken != null) upsync.run(userId);

    if (!isInitialized) {
      // chart preferences are local-only and independent of the exercise
      // catalog — load them immediately rather than behind the remote sync,
      // so the dashboard doesn't sit on a spinner for the network round-trip
      charts.init();

      // Local-only too, and independent of the exercise catalog. A refused or
      // never-granted permission simply yields nothing.
      health.init();

      final owner = exercises.userId;
      init(locale: languageTag())
          // no catalog, so none of what follows it either: nothing to wait for
          .whenComplete(() {
            if (!exercises.isInitialized) opened();
          })
          .then<void>(
            // everything below reads or writes against the exercise catalog —
            // templates and workouts persist rows with a foreign key onto
            // `exercises.name`. Running them against an empty catalog trades a
            // reported failure for a constraint violation, so they wait for one.
            (_) => exercises.whenInitialized(owner, () {
              // since workouts initialization looks up exercises
              // in `Exercises`, we must chain these calls this way
              workouts.init().then<void>(
                (_) {
                  router.refresh();
                  // the rest a killed process left counting, if the workout it
                  // belongs to is the one just restored (#141)
                  alarms.restore(workouts.activeWorkout);
                  return _initTrainingData(
                    workouts: workouts,
                    previous: previous,
                    stats: stats,
                    templates: templates,
                    programs: programs,
                    backfill: backfill,
                    upsync: upsync,
                    preferences: prefs,
                    onOpened: opened,
                  );
                },
              );
              timers.init();
            }),
          );
    }
  });
}

/// What the opening page needs, from the device alone, and then the launch
/// screen goes (see [LaunchScreen]): the stored theme, the profile's
/// aggregations and its charts. Run on the user change itself — Firebase
/// restores the user from the device — rather than in [_initApp], which an
/// account reaches only after a fresh ID token, a network round trip on most
/// cold starts that held the splash to its cap. [_initApp] reads the same
/// again later; each read is idempotent or simply fresher.
Future<void> _prepareOpening(BuildContext context, String userId) async {
  final prefs = Preferences.of(context);
  final theme = AppTheme.of(context);
  final stats = Stats.of(context);
  final charts = Charts.of(context);
  try {
    await prefs.initialized;
    if (!context.mounted) return;
    theme
      ..preset = Preset.fromStored(prefs.getBaseColor(userId))
      ..toMode(prefs.themeMode);
    await Future.wait([stats.init(), charts.init()]);
  } catch (_) {
    // a read that fails here is read again by startup; the splash goes anyway
  } finally {
    unawaited(LaunchScreen.release());
  }
}

/// What the app's own log out does around `clearState`, for a session that
/// ended without one (#671): the theme goes back to the default, as it does on
/// every sign-out, the account's state is forgotten in memory, and an open
/// workout sheet, whose workout went with it, closes instead of rebuilding
/// over nothing.
///
/// Memory only, and nothing is erased: the account's rows, unsynced ones
/// included, stay under its uid for when it signs back in. The push client
/// stops on the same user change (`PushPresenter`), dropping the device's
/// token; the server is not told, since the session that could tell it is
/// already gone.
void _sessionLost(BuildContext context, HeartRouter router) {
  AppTheme.of(context).onSignOut();
  clearUserState(context);
  router.closeActiveWorkout();
}

/// Where a workout notification lands: the workout if it is still going, the
/// workouts tab if it finished in the meantime.
///
/// From the [idle] reminder, with pausing on (#134), the workout offers to
/// finish at its last set — the user stopped then, not when they noticed. With
/// nothing ticked there is no such time, and nothing to offer.
Future<void> _openActiveWorkout(BuildContext context, {bool idle = false}) async {
  final HeartRouter(:goToActiveWorkout, :goToWorkouts) = HeartRouter.of(context);
  final workouts = Workouts.of(context);
  await _activeWorkoutResolved(workouts);
  switch (workouts.activeWorkout) {
    case null:
      goToWorkouts();
    case _:
      // the sheet raises the offer once it is up
      if (idle) requestFinishAtLastSet();
      await goToActiveWorkout();
  }
}

/// Completes once [workouts] knows whether a workout is in progress.
///
/// A notification tap can arrive before that: one that launched the app is
/// routed while `Workouts.init` is still reading the mirror, and asked then,
/// "no active workout" would send it to the workouts tab. Bounded, so a
/// session that never resolves (no exercise catalog, a sign-out) cannot leave
/// the tap waiting forever — it then routes on what is known.
Future<void> _activeWorkoutResolved(Workouts workouts) {
  if (workouts.hasResolvedActiveWorkout) return Future.value();
  final resolved = Completer<void>();
  void check() {
    if (!workouts.hasResolvedActiveWorkout || resolved.isCompleted) return;
    workouts.removeListener(check);
    resolved.complete();
  }

  workouts.addListener(check);
  return resolved.future.timeout(
    const Duration(seconds: 10),
    onTimeout: () => workouts.removeListener(check),
  );
}

/// Everything that reads the mirror against the server: the history pull, the
/// aggregations over it, the templates and their folders.
///
/// One function because it runs twice in one session's life — at start-up,
/// and again when the upsync of an anonymous session's store completes and the
/// remote leg opens for the first time.
Future<void> _initTrainingData({
  required Workouts workouts,
  required PreviousExercises previous,
  required Stats stats,
  required Templates templates,
  required Programs programs,
  required Backfill backfill,
  required Upsync upsync,
  required Preferences preferences,
  VoidCallback? onOpened,
}) {
  final templatesRead = templates.init();
  final programsRead = programs.init();
  // Pulls what other devices logged into the local mirror, and heals anything
  // stranded here by a failed save. Until this ran at startup the only thing
  // that ran it was opening the History screen — so a workout from the phone
  // reached the tablet's goals and previous-set tags a launch late, after some
  // unrelated visit to History had quietly seeded it.
  final historyRead = workouts.initHistory();
  // the opening page has what it shows once these three are in, whatever
  // became of each: what waited for them goes now (#676)
  if (onOpened != null) {
    Future.wait<void>([
      for (final read in [templatesRead, programsRead, historyRead]) read.then<void>((_) {}, onError: (_) {}),
    ]).whenComplete(onOpened);
  }
  // both read training data straight out of that mirror, so they are only
  // correct once it has been filled
  void readMirror() {
    previous.init();
    stats.init();
  }

  // first over what the device holds, without waiting for the server's page
  // (#915), and again below once that has landed
  workouts.historyShown.then<void>((_) => readMirror());
  return historyRead.then<void>(
    (_) async {
      readMirror();
      // and again once the change feed, read after the list, lands with
      // anything (#885): a first read walks the whole account
      _catchUp(stats, after: workouts.historyFollowed, onError: reportToSentry);

      // …and only *right* once the mirror is the whole account. Until the
      // backfill has run, the aggregations above and every goal that counts
      // workouts are computed over whatever prefix the device happens to hold
      // (#113), so they are computed again when it lands. A marked uid returns
      // here without a request.
      if (workouts.userId case String uid) {
        await backfill.run(uid);
        readMirror();

        // Everything above arrived from the account. Write it into the replay's
        // ledger so the next sign-in does not offer the server its own rows
        // back — `adopt` stands down while a replay is still owed.
        await upsync.adopt(uid);
      }

      // what a coach logged for this person moves their program here (#560)
      if (_growsLogged(preferences)) {
        await _growLogged(
          workouts,
          templates,
          programs,
          shown: preferences.programShown,
          read: (templatesRead, programsRead).wait,
        );
      }
    },
  );
}

/// Moves this person's programs by what their coach logged for them (#560),
/// once the programs and the sessions they were logged from are read; with
/// [reread], over their moves read from the server again. Only a program
/// [shown] moves: with Programs off, the user's own stays as it was (#593).
Future<void> _growLogged(
  Workouts workouts,
  Templates templates,
  Programs programs, {
  required bool Function(Program program) shown,
  required Future<void> read,
  bool reread = false,
}) async {
  try {
    await read;
  } catch (_) {
    // each reports its own failure; what was read still counts
  }
  await programs.growLogged(workouts.history, sessionOf: templates.lookup, shown: shown, reread: reread);
}

/// Back in the app, once the workout change feed is read (#885): what reads
/// the mirror is read again when it changed anything (#801). The weekly
/// numbers, and through them the goals that count workouts; Previous follows
/// the history's revision itself (#950).
Future<void> _catchUp(
  Stats stats, {
  required Future<bool> after,
  void Function(dynamic error, {dynamic stacktrace})? onError,
}) async {
  try {
    // a page that only confirmed what is held moves nothing they read
    if (!await after) return;
    stats.init();
  } catch (error, stacktrace) {
    onError?.call(error, stacktrace: stacktrace);
  }
}

/// The token a start-up went without is on the client (#915): what it would
/// have read from the server is read now. A replay still owed goes first, as
/// at any start-up, and its end pulls the rest ([_resync]); otherwise the
/// pull is now.
///
/// [context] is Auth's own provider's, which can find what is provided above
/// it, never Auth itself: the account comes as [uid].
///
/// What the opening page shows still goes first (#676): a launch begins here,
/// as at a start-up with its token, and the reads waiting on it go once the
/// pull has the page's data.
void _connected(BuildContext context, String uid) {
  if (!context.mounted) return;
  final upsync = Upsync.of(context);
  if (RemoteAccess.of(context).replaying) {
    upsync.run(uid);
    return;
  }
  final opening = OpeningReads.maybeOf(context);
  final launch = opening?.begin();
  _resync(context, upsync, onOpened: () => opening?.settle(launch));
}

/// The replay is done and the remote leg is open: pull what the account holds
/// — its own exercises, the history the mirror is now part of, its templates
/// and goals — over a mirror that so far only knew this device.
void _resync(BuildContext context, Upsync upsync, {VoidCallback? onOpened}) {
  if (!context.mounted) return;
  final exercises = Exercises.of(context);
  final preferences = Preferences.of(context);
  final workouts = Workouts.of(context);
  final previous = PreviousExercises.of(context);
  final stats = Stats.of(context);
  final templates = Templates.of(context);
  final programs = Programs.of(context);
  final backfill = Backfill.of(context);
  Goals.of(context).init();
  // rekeyed with the rest: an anonymous session's plans are the account's now
  DayPlans.of(context).init();
  Anomalies.of(context).init();
  // the token is in: Body's entries go and are read, as nothing woke them
  // while it was out (#910)
  // bodyRuns, from here, where Auth is still being made: an account's Body,
  // the session's own, on a device that keeps keys
  final body = Body.of(context);
  if (body.userId != null && preferences.isOn(.body) && DeviceKeys.of(context).supported) unawaited(body.load());
  // and check-ins, which nothing woke either: a coached client's with Body
  // on, or a coach's (docs/local-first.md, rule 3)
  final checkIns = CheckIns.of(context);
  final coached = preferences.isOn(.yourCoach) && preferences.isOn(.body);
  if (checkIns.userId != null && DeviceKeys.of(context).supported && (coached || preferences.isOn(.coachPeople))) {
    unawaited(checkIns.load(again: true));
  }
  final owner = exercises.userId;
  exercises
      .init(locale: languageTag())
      // no catalog, so none of what follows it either: nothing to wait for
      .whenComplete(() {
        if (!exercises.isInitialized) onOpened?.call();
      })
      .then<void>(
        (_) => exercises.whenInitialized(owner, () {
          _initTrainingData(
            workouts: workouts,
            previous: previous,
            stats: stats,
            templates: templates,
            programs: programs,
            backfill: backfill,
            upsync: upsync,
            preferences: preferences,
            onOpened: onOpened,
          );
        }),
      );
}

Future<void> _initAppInfo(BuildContext context) {
  return AppInfo.of(context).init(
    () {
      return PackageInfo.fromPlatform().then<Package>(
        (info) {
          return (
            appName: info.appName,
            packageName: info.packageName,
            version: info.version,
            build: info.buildNumber,
          );
        },
      );
    },
  );
}

Future<void> _initApi({required AppConfig config, String? sessionToken, String? appVersion}) async {
  Api.instance.authenticate(
    headers(
      config: config,
      sessionToken: sessionToken,
      appVersion: appVersion,
      isWeb: kIsWeb,
    ),
  );
}

/// Whether a workout a coach logged moves this person's program here (#560):
/// with a coach to have logged it. Programs needn't be on: a coach's
/// programs run under Your coach alone (#593).
bool _growsLogged(Preferences preferences) => preferences.isOn(.yourCoach);

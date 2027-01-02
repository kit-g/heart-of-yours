part of 'router.dart';

// tracks state pf the desktop auth flow
enum _AuthPages {
  login,
  signUp,
  recovery;

  bool get isLogin => this == login;
}

RouteBase _profileRoute() {
  return GoRoute(
    path: _profilePath,
    // the app opens in the space it was left in (#566): Profile itself, not
    // anything under it, so Settings stays reachable from Coaching
    redirect: (context, state) {
      if (state.fullPath != _profilePath) return null;
      return switch (Preferences.of(context).inCoachingSpace && coachingSpaceOn(context)) {
        true => _coachingClientsPath,
        false => null,
      };
    },
    builder: (context, _) {
      return ProfilePage(
        onCoaching: context.crossToCoaching,
        onSettings: context.goToSettings,
        onAccount: context.goToAccountManagement,
        onLogIn: context.goToLogin,
        onRecaps: (month) => context.goToRecaps(month: month),
        onMonthlyReport: context.goToMonthlyReport,
        onBody: context.goToBody,
        onAvatar: () {
          final user = Auth.of(context).user;
          if (user?.localAvatar != null) {
            return context.goToAvatar();
          }
          if (user?.remoteAvatar case String avatar when avatar.startsWith('https')) {
            return context.goToAvatar();
          }

          return context.goToAccountManagement();
        },
      );
    },
    name: _profileName,
    routes: [
      GoRoute(
        path: _recapsPath,
        // off, a link here is one the app has no screen for (`docs/opt-in.md`)
        redirect: (context, _) => Preferences.of(context).isOn(.recaps) ? null : _profilePath,
        builder: (context, state) {
          return RecapsPage(
            month: _monthOf(state.uri.queryParameters[_monthParam]),
            onMonth: context.goToMonthlyReport,
            // beside the list a month is no route, so the observers that
            // count screens and record navigation are told here (#687)
            onMonthShown: (_) {
              Analytics.of(context).paneShown(screen: _monthlyReportName);
              paneBreadcrumb(from: _recapsName, to: _monthlyReportName);
            },
          );
        },
        name: _recapsName,
        routes: [
          GoRoute(
            path: ':$_monthParam',
            redirect: (_, state) => _monthOf(state.pathParameters[_monthParam]) == null ? _profilePath : null,
            builder: (_, state) => MonthlyReportPage(month: _monthOf(state.pathParameters[_monthParam])!),
            name: _monthlyReportName,
          ),
        ],
      ),
      GoRoute(
        path: _bodyPath,
        // off, or with no account to seal for, a link here is one the app has
        // no screen for (`docs/opt-in.md`)
        // decided once the session says, as a link at launch arrives first
        redirect: (context, _) async {
          if (!DeviceKeys.of(context).supported) return _profilePath;
          // the device's word alone: Body doesn't hang on the server
          await sessionSettled(context);
          if (!context.mounted) return null;
          return bodyRuns(context) ? null : _profilePath;
        },
        builder: (context, _) => BodyPage(onField: (field) => context.goToBodyField(field.key)),
        name: _bodyName,
        routes: [
          GoRoute(
            path: ':$_fieldParam',
            // a number Heart knows, or a coach's own field: anything else is
            // a link the app has no page for
            redirect: (_, state) => switch (state.pathParameters[_fieldParam]) {
              final String key when BodyMetric.tryParse(key) != null || CustomField.isKey(key) => null,
              _ => '$_profilePath/$_bodyPath',
            },
            builder: (_, state) => BodyFieldPage(fieldKey: state.pathParameters[_fieldParam]!),
            name: _bodyFieldName,
          ),
        ],
      ),
      _settingsRoute(parent: _profilePath, parentName: _profileName),
    ],
  );
}

/// Settings and every page under it, at [parent]: under Profile, and again
/// under the Coaching space's Me (#685), so a coach reaches Settings without
/// leaving the space and Back returns to where they came from. Names are the
/// router's own and must be unique, so the copy under Coaching takes them
/// with [prefix]; every way between these pages goes by [prefix]ed name.
///
/// Its pages are built in a navigator of their own (#897), which
/// [SettingsFrame] puts beside the list when there is room for both, and
/// shows alone when there isn't. Each space has its own, so crossing between
/// them leaves the other's Settings as it was.
RouteBase _settingsRoute({required String parent, required String parentName, String prefix = ''}) {
  String named(String name) => '$prefix$name';
  final settings = '$parent/$_settingsPath';

  SettingsPage list(BuildContext context, {SettingsRow? selected}) {
    return SettingsPage(
      selected: selected,
      onAccountManagement: () => context.goNamed(named(_accountManagementName)),
      onImportData: () => context.goNamed(named(_importDataName)),
      onExportData: () => context.goNamed(named(_exportDataName)),
      onWhatsNew: () => context.goNamed(named(_whatsNewName)),
      onRestTimers: () => context.goNamed(named(_restTimersName)),
      onPushSettings: () => context.goNamed(named(_pushSettingsName)),
      onYourDevices: () => context.goNamed(named(_yourDevicesName)),
      onFeatures: () => context.goNamed(named(_featuresName)),
      onPeople: () => context.goNamed(named(_peopleName)),
      onDeveloperApi: () => context.goNamed(named(_apiTokensName)),
      onAppearance: () => context.goNamed(named(_settingsName)),
      onUnits: () => context.goNamed(named(_unitsName)),
      onHealth: () => context.goNamed(named(_healthSettingsName)),
      onErased: context.goToProfile,
    );
  }

  // the row a route belongs to, for the list to mark: its own, or the row
  // that opened the page it is on
  final rows = {
    named(_settingsName): SettingsRow.appearance,
    named(_unitsName): SettingsRow.units,
    named(_healthSettingsName): SettingsRow.health,
    named(_accountManagementName): SettingsRow.account,
    named(_importDataName): SettingsRow.importData,
    named(_exportDataName): SettingsRow.exportData,
    named(_apiTokensName): SettingsRow.developerApi,
    named(_newApiTokenName): SettingsRow.developerApi,
    named(_whatsNewName): SettingsRow.whatsNew,
    named(_restTimersName): SettingsRow.restTimers,
    named(_pushSettingsName): SettingsRow.notifications,
    named(_yourDevicesName): SettingsRow.yourDevices,
    named(_featuresName): SettingsRow.features,
    named(_peopleName): SettingsRow.people,
  };

  return ShellRoute(
    builder: (context, state, detail) {
      return SettingsFrame(
        detail: detail,
        // a page pushed over another one's belongs to that one's row
        list: (context) => list(
          context,
          selected: switch (state.extra) {
            _Arrival.stacked => .features,
            FeatureLinkSource.whatsNew => .whatsNew,
            _ => rows[state.topRoute?.name],
          },
        ),
        onLeave: () => context.goNamed(parentName),
      );
    },
    routes: [_settingsPages(named: named, settings: settings, list: list)],
  );
}

/// How a settings page came to be on screen, where it matters (#897): pushed
/// over another page of Settings, it belongs to that page's row.
enum _Arrival { stacked }

GoRoute _settingsPages({
  required String Function(String) named,
  required String settings,
  required SettingsPage Function(BuildContext) list,
}) {
  return GoRoute(
    path: _settingsPath,
    builder: (context, _) => SettingsRoot(list: list(context), first: const AppearancePage()),
    name: named(_settingsName),
    routes: [
      // beside the list, the pages its controls make in one column (#897);
      // Appearance is the root's own page there
      GoRoute(
        path: _unitsPath,
        builder: (_, _) => const SettingsPane(child: UnitsPage()),
        name: named(_unitsName),
      ),
      GoRoute(
        path: _healthSettingsPath,
        // no health store here, a link to it is one the app has no screen for
        redirect: (context, _) => switch (HealthSettings.shownIn(context)) {
          true => null,
          false => settings,
        },
        builder: (_, _) => const SettingsPane(child: HealthSettingsPage()),
        name: named(_healthSettingsName),
      ),
      GoRoute(
        path: _accountManagementPath,
        builder: (context, _) {
          return SettingsPane(
            child: AccountManagementPage(
              onError: reportToSentry,
              onDeleted: context.goToProfile,
            ),
          );
        },
        name: named(_accountManagementName),
      ),
      GoRoute(
        path: _importDataPath,
        builder: (_, _) => const SettingsPane(child: ImportDataPage(onError: reportToSentry)),
        name: named(_importDataName),
      ),
      GoRoute(
        path: _exportDataPath,
        builder: (_, _) => const SettingsPane(child: ExportDataPage(onError: reportToSentry)),
        name: named(_exportDataName),
      ),
      GoRoute(
        path: _apiTokensPath,
        builder: (context, _) => SettingsPane(
          child: ApiTokensPage(
            onNewToken: () => context.goNamed(named(_newApiTokenName)),
            onError: reportToSentry,
          ),
        ),
        name: named(_apiTokensName),
        routes: [
          GoRoute(
            path: _newApiTokenPath,
            builder: (context, _) => NewApiTokenPage(
              onDone: () => context.goNamed(named(_apiTokensName)),
              onError: reportToSentry,
            ),
            name: named(_newApiTokenName),
          ),
        ],
      ),
      GoRoute(
        path: _whatsNewPath,
        builder: (context, _) => SettingsPane(
          child: WhatsNewPage(
            onError: reportToSentry,
            // pushed, so back returns to the note that sent the user there
            onFeature: (feature) => context.pushNamed(
              named(_featuresName),
              queryParameters: {_featureQuery: feature.value},
              extra: FeatureLinkSource.whatsNew,
            ),
          ),
        ),
        name: named(_whatsNewName),
      ),
      GoRoute(
        path: _restTimersPath,
        builder: (_, _) => const SettingsPane(child: RestTimersPage()),
        name: named(_restTimersName),
      ),
      GoRoute(
        path: _pushSettingsPath,
        // off, a link here is one the app has no screen for (`docs/opt-in.md`)
        redirect: (context, _) => switch (pushesOn(context)) {
          true => null,
          false => settings,
        },
        builder: (_, _) => const SettingsPane(child: PushSettingsPage()),
        name: named(_pushSettingsName),
      ),
      GoRoute(
        path: _yourDevicesPath,
        // only where device keys run (#555): off, a link here is one the
        // app has no screen for (`docs/opt-in.md`)
        redirect: (context, _) => _yourDevicesOr(context, settings),
        builder: (_, _) => const SettingsPane(child: YourDevicesPage(onError: reportToSentry)),
        name: named(_yourDevicesName),
      ),
      GoRoute(
        path: _featuresPath,
        builder: (context, state) {
          // only What's new passes one: anything else arrived as a link
          final source = switch (state.extra) {
            FeatureLinkSource source => source,
            _ => FeatureLinkSource.link,
          };
          final page = FeaturesPage(
            // pushed, so back returns to the switch that led there
            onPeople: () => context.pushNamed(named(_peopleName), extra: _Arrival.stacked),
            focus: Feature.values
                .where((feature) => feature.value == state.uri.queryParameters[_featureQuery])
                .firstOrNull,
            source: source,
          );
          // pushed over What's new, it is a page of that one's, not a row's
          return switch (source) {
            .whatsNew => page,
            .link => SettingsPane(child: page),
          };
        },
        name: named(_featuresName),
      ),
      GoRoute(
        path: _peoplePath,
        // never asked about a coach, a link here is one the app has no
        // screen for (`docs/opt-in.md`)
        redirect: (context, _) => switch (Preferences.of(context).featureAnswer(.yourCoach)) {
          .unasked => settings,
          .pending || .on || .off => null,
        },
        // pushed from Features' Your coach, it is a page of that one's
        builder: (_, state) => switch (state.extra) {
          _Arrival.stacked => const PeoplePage(),
          _ => const SettingsPane(child: PeoplePage()),
        },
        name: named(_peopleName),
      ),
    ],
  );
}

RouteBase _workoutRoute() {
  return GoRoute(
    path: _workoutPath,
    builder: (context, _) {
      return WorkoutPage(
        goToTemplateEditor: context.goToTemplateEditor,
        onOpenActiveWorkout: () {
          HapticFeedback.mediumImpact();
          context.goToActiveWorkout();
        },
        goToProgram: (program) => context.goToProgram(program.id!),
        goToNewProgram: (folder) => context.goToNewProgram(folder.id!),
        goToLibrary: context.goToProgramLibrary,
        onLogPastWorkout: context.logPast,
      );
    },
    name: _workoutName,
    routes: [
      GoRoute(
        path: 'templates',
        builder: (context, state) {
          return TemplateEditor(
            isNewTemplate: state.uri.queryParameters['newTemplate'] == 'true',
            drafts: Templates.of(context),
          );
        },
        name: _templateEditorName,
      ),
      // before ':programId', which would otherwise take "library" for an id
      GoRoute(
        path: 'programs/library',
        builder: (context, _) => ProgramLibraryPage(onOpen: (program) => context.goToLibraryProgram(program.key)),
        name: _programLibraryName,
        routes: [
          GoRoute(
            path: ':key',
            builder: (context, state) {
              return LibraryProgramPage(
                programKey: state.pathParameters['key']!,
                // drilling in from here stacks: Back is this page
                onProgram: (program) => context.pushProgram(program.id!),
                onLibraryProgram: context.pushLibraryProgram,
              );
            },
            name: _libraryProgramName,
          ),
        ],
      ),
      // before ':programId', which would otherwise take "new" for an id
      GoRoute(
        path: 'programs/new/:folderId',
        builder: (context, state) {
          return ProgramFormPage.fromFolder(
            folderId: state.pathParameters['folderId']!,
            onDone: context.pop,
          );
        },
        name: _newProgramName,
      ),
      GoRoute(
        path: 'programs/:programId',
        builder: (context, state) {
          final programId = state.pathParameters['programId']!;
          return ProgramPage(
            programId: programId,
            onEdit: () => context.goToEditProgram(programId),
            onAbout: context.pushLibraryProgram,
            onEditSession: context.pushTemplateEditor,
            onOpenActiveWorkout: () {
              HapticFeedback.mediumImpact();
              context.goToActiveWorkout();
            },
            onGone: context.pop,
          );
        },
        name: _programName,
        routes: [
          GoRoute(
            path: 'edit',
            builder: (context, state) {
              return ProgramFormPage.edit(
                programId: state.pathParameters['programId']!,
                onDone: context.pop,
              );
            },
            name: _editProgramName,
          ),
        ],
      ),
    ],
  );
}

final _rootNavigatorKey = GlobalKey<NavigatorState>();

/// The active-workout sheet is a single global modal on the root navigator.
///
/// It can be opened concurrently from several places — the [HeartRouter._redirect]
/// side-effect on cold start/resume, notification taps, the workout FAB, and
/// template cards. Pushing unconditionally stacks duplicate sheets (the
/// "workout bottom sheet is doubled" bug), so every open funnels through here
/// and no-ops when a `/activeWorkout` match is already anywhere on the stack.
///
/// We scan the whole stack rather than just the top route because [GalleryPage]
/// can be pushed on top of the sheet, so the sheet is not always the topmost
/// match while still being present.
Future<void> _pushActiveWorkoutOnce(GoRouter router) {
  final alreadyOpen = router.routerDelegate.currentConfiguration.matches.any(
    (match) => match.matchedLocation == _activeWorkoutPath,
  );
  if (alreadyOpen) return Future<void>.value();
  return router.push(_activeWorkoutPath);
}

/// Opens the active-workout sheet once [Workouts] knows whether there is one.
///
/// The Live Activity's tap ([_openWorkoutPath]) can arrive before that: one that
/// launched the app is routed while `Workouts.init` is still reading the mirror,
/// and asked then, "no active workout" opens a sheet with nothing in it. Bounded,
/// so a session that never resolves cannot leave the tap waiting forever — it
/// then opens nothing, and the workouts tab it landed on is the right answer
/// anyway.
///
/// Always off the current turn: this is called from `_decide`, and pushing a
/// route while a redirect is still being resolved is what the delay in its
/// un-notified branch is also for.
Future<void> _openActiveWorkoutWhenResolved(Workouts workouts) async {
  await Future<void>.delayed(const Duration(milliseconds: 50));

  if (!workouts.hasResolvedActiveWorkout) {
    final resolved = Completer<void>();
    void check() {
      if (!workouts.hasResolvedActiveWorkout || resolved.isCompleted) return;
      workouts.removeListener(check);
      resolved.complete();
    }

    workouts.addListener(check);
    await resolved.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () => workouts.removeListener(check),
    );
  }

  // finished or cancelled while the activity was still on the lock screen
  if (workouts.activeWorkout == null) return;

  // read after the wait, not carried across it
  if (_rootNavigatorKey.currentContext case BuildContext context when context.mounted) {
    return _pushActiveWorkoutOnce(GoRouter.of(context));
  }
}

RouteBase _activeWorkoutRoute() {
  return GoRoute(
    path: _activeWorkoutPath,
    parentNavigatorKey: _rootNavigatorKey,
    pageBuilder: (context, state) {
      return ModalSheetPage(
        builder: (context) {
          final workouts = Workouts.watch(context);

          final active = workouts.activeWorkout;
          if (active == null) {
            return const SizedBox.shrink();
          }

          return ActiveWorkoutSheet(
            // a workout replaced under the open sheet — a start link's, whose
            // cancel and start land in one frame — gets a sheet of its own,
            // not the old one's name field (#423)
            key: ValueKey(active.id),
            workouts: workouts,
            onTapImage: context.goToGallery,
            // the sheet steps aside for the program, which is in the
            // Workout tab whichever tab is under it
            onOpenProgram: (program) {
              context.pop();
              context.pushProgramOverPage(program.id!);
            },
          );
        },
      );
    },
  );
}

/// A wide shell with nothing in its detail pane still builds its navigator.
/// go_router reads the shell's navigator on Back, and one that was never
/// built reads as null: Back on an Android tablet's Exercises or History root
/// crashed (#628). Offstage, it is in the tree and shows nothing; the same
/// global key moves it into the pane once something is selected.
///
/// Always the same Stack with [page] first, so selecting or clearing the pane
/// never rebuilds the page from scratch — a remounted page re-runs its own
/// start-up.
Widget _withNavigator(Widget navigator, {required bool shown, required Widget page}) {
  return Stack(
    fit: .expand,
    children: [
      page,
      if (!shown) Offstage(child: navigator),
    ],
  );
}

RouteBase _historyRoute() {
  final navigatorKey = GlobalKey<NavigatorState>();

  return ShellRoute(
    navigatorKey: navigatorKey,
    builder: (context, state, child) {
      // a workout or a skip (#391) in the detail pane, or the suspicious
      // entries (#428)
      final workoutId = state.pathParameters['workoutId'] ?? state.pathParameters['skipId'];
      final reviewing = state.topRoute?.name == _historyReviewName;
      // a workout being logged after the fact (#530) has no id yet
      final logging = state.topRoute?.name == _historyLogName;

      return switch (LayoutProvider.of(context)) {
        LayoutSize.compact => child,
        LayoutSize.wide => _withNavigator(
          child,
          shown: workoutId != null || reviewing || logging,
          page: HistoryPage(
            selectedId: workoutId,
            onNewWorkout: context.goToActiveWorkout,
            onSaveAsTemplate: (workout) {
              Templates.of(context).workoutToTemplate(workout);
              context.goToTemplateEditor(newTemplate: true);
            },
            onEditWorkout: (workout) {
              context.goToWorkoutEditor(workout.id);
            },
            onTapWorkout: (workout) {
              context.goToWorkoutEditor(workout.id);
            },
            onDeleteWorkout: (_) {
              context.goToHistory();
            },
            onTapSkip: (skip) {
              if (skip.id case final String id) context.goToSkip(id);
            },
            onEntryReview: context.goToEntryReview,
            onLogPastWorkout: context.logPast,
            onOpenActiveWorkout: () {
              HapticFeedback.mediumImpact();
              context.goToActiveWorkout();
            },
            onTapImage: context.goToGallery,
            onEditPlan: context.pushPlanEditor,
            detail: switch ((workoutId, reviewing || logging)) {
              (String(), _) || (_, true) => child, // workout selected, or the list
              (null, false) => null,
            },
          ),
        ),
      };
    },
    routes: [
      GoRoute(
        path: _historyPath,
        builder: (context, state) {
          return switch (LayoutProvider.of(context)) {
            .wide => const SizedBox.shrink(), // already rendered by the builder
            .compact => HistoryPage(
              onNewWorkout: context.goToActiveWorkout,
              onSaveAsTemplate: (workout) {
                Templates.of(context).workoutToTemplate(workout);
                context.goToTemplateEditor(newTemplate: true);
              },
              onEditWorkout: (workout) {
                context.goToWorkoutEditor(workout.id);
              },
              onTapWorkout: (workout) {
                context.goToWorkoutEditor(workout.id);
              },
              onTapSkip: (skip) {
                if (skip.id case final String id) context.goToSkip(id);
              },
              onEntryReview: context.goToEntryReview,
              onLogPastWorkout: context.logPast,
              onOpenActiveWorkout: () {
                HapticFeedback.mediumImpact();
                context.goToActiveWorkout();
              },
              onTapImage: context.goToGallery,
              onEditPlan: context.pushPlanEditor,
            ),
          };
        },
        name: _historyName,
        routes: [
          // before ':workoutId', which would take the word for an id
          GoRoute(
            path: 'review',
            builder: (context, state) {
              return EntryReviewPage(
                onOpenWorkout: context.openReviewedWorkout,
                onClose: switch (LayoutProvider.of(context)) {
                  .compact => null,
                  .wide => context.goToHistory,
                },
              );
            },
            name: _historyReviewName,
          ),
          // before ':workoutId' too: a workout that already happened, being
          // filled in (#530). It lives in what it was opened with, so a
          // location without it (a restored or typed one) goes to the list
          GoRoute(
            path: 'log',
            redirect: (_, state) {
              return switch (state.extra) {
                PastWorkout _ => null,
                _ => _historyPath,
              };
            },
            builder: (context, state) {
              final past = state.extra as PastWorkout;
              return WorkoutEditor(
                copy: past.workout,
                logTo: past.logTo,
                loggingFor: past.loggingFor,
                onClose: switch (LayoutProvider.of(context)) {
                  .compact => null,
                  .wide => context.goToHistory,
                },
              );
            },
            name: _historyLogName,
          ),
          GoRoute(
            path: 'skips/:skipId',
            builder: (context, state) {
              return SkipPage(
                skipId: state.pathParameters['skipId']!,
                onOpenProgram: context.pushProgramOverPage,
                onClose: switch (LayoutProvider.of(context)) {
                  .compact => null,
                  .wide => context.goToHistory,
                },
              );
            },
            name: _historySkipName,
          ),
          GoRoute(
            path: ':workoutId',
            builder: (context, state) {
              try {
                final workoutId = state.pathParameters['workoutId']!;
                final workout = Workouts.of(context).lookup(workoutId);
                return WorkoutEditor(
                  // a copy, so edits the user then discards never reach the
                  // workout History shows; Save hands the copy back
                  copy: Workout.fromJson(workout!.toMap()),
                  onTapImage: context.goToGallery,
                  onStartNewWorkout: context.goToActiveWorkout,
                  onSaveAsTemplate: (workout) {
                    Templates.of(context).workoutToTemplate(workout);
                    context.goToTemplateEditor(newTemplate: true);
                  },
                  onClose: switch (LayoutProvider.of(context)) {
                    .compact => null,
                    .wide => context.goToHistory,
                  },
                );
              } catch (e) {
                throw GoException(e.toString());
              }
            },
            name: _historyEditName,
            // Resolves before deciding, rather than bouncing on a memory miss.
            //
            // The mirror holds only what has been paged in, so a synchronous
            // lookup sent every deep link into older history back to the list —
            // and would send *every* web deep link there, since that client has
            // no warm mirror at all. Redirecting is now reserved for a workout
            // the server itself will not produce.
            redirect: (context, state) async {
              final workouts = Workouts.of(context);
              return switch (state.pathParameters['workoutId']) {
                // a stripped mirror row (#85) is not a workout to edit: the
                // server's copy is the real one
                String id when workouts.lookupWhole(id) != null => null,
                String id => switch (await workouts.fetchWorkout(id)) {
                  true => null,
                  false => _historyPath,
                },
                _ => _historyPath,
              };
            },
          ),
        ],
      ),
    ],
  );
}

RouteBase _exercisesRoute() {
  final navigatorKey = GlobalKey<NavigatorState>();

  return ShellRoute(
    navigatorKey: navigatorKey,
    builder: (context, state, detail) {
      final selectedExerciseId = state.pathParameters['exerciseId'];
      // on a tablet the archive takes the library's place, an exercise of it
      // opening beside it (#718)
      final archive = switch (state.uri.pathSegments) {
        [_exercisesName, _exerciseArchivedSegment, ...] => true,
        _ => false,
      };
      final opened = switch (selectedExerciseId) {
        null => null,
        _ => detail,
      };
      // the library's own pick, none while the archive is up
      final (String? picked, Widget? pickedPage) = switch (archive) {
        true => (null, null),
        false => (selectedExerciseId, opened),
      };

      return switch (LayoutProvider.of(context)) {
        .compact => detail,
        .wide => _withNavigator(
          detail,
          shown: selectedExerciseId != null,
          page: Stack(
            fit: .expand,
            children: [
              // kept while the archive is up: its search and place stay
              Visibility(
                visible: !archive,
                maintainState: true,
                child: ExercisesPage(
                  selectedId: picked,
                  detail: pickedPage,
                  onExercise: (exercise, _) => context.goToExerciseDetail(exercise.id),
                  onOpenActiveWorkout: () {
                    HapticFeedback.mediumImpact();
                    context.goToActiveWorkout();
                  },
                  onShowArchived: context.goToExerciseArchive,
                ),
              ),
              if (archive)
                ExerciseArchive(
                  selectedId: selectedExerciseId,
                  detail: opened,
                  leading: BackButton(onPressed: context.closeExerciseDetail),
                  onExercise: (exercise, _) => context.goToArchivedExerciseDetail(exercise.id),
                  onEmptied: () => _leaveEmptiedArchive(context),
                  onOpenActiveWorkout: () {
                    HapticFeedback.mediumImpact();
                    context.goToActiveWorkout();
                  },
                ),
            ],
          ),
        ),
      };
    },
    routes: [
      GoRoute(
        path: _exercisesPath,
        name: _exercisesName,
        builder: (context, _) {
          return switch (LayoutProvider.of(context)) {
            .wide => const SizedBox.shrink(), // already rendered by the builder
            .compact => ExercisesPage(
              onExercise: (exercise, _) => context.goToExerciseDetail(exercise.id),
              onShowArchived: context.goToExerciseArchive,
              onOpenActiveWorkout: () {
                HapticFeedback.mediumImpact();
                context.goToActiveWorkout();
              },
            ),
          };
        },
        routes: [
          GoRoute(
            path: _exerciseArchivedSegment,
            builder: (context, _) {
              return switch (LayoutProvider.of(context)) {
                .wide => const SizedBox.shrink(), // already rendered by the builder
                .compact => ExerciseArchive(
                  onExercise: (exercise, _) => context.goToArchivedExerciseDetail(exercise.id),
                  onEmptied: () => _leaveEmptiedArchive(context),
                ),
              };
            },
            name: _exerciseArchive,
            routes: [
              GoRoute(
                path: ':exerciseId',
                // one this device doesn't have (a link from elsewhere, a
                // catalog still loading) falls back to the archive, as the
                // library's detail falls back to the library
                redirect: (context, state) async {
                  final exercises = Exercises.of(context);
                  await _exercisesReady(exercises);
                  return switch (state.pathParameters['exerciseId']) {
                    String id when exercises.lookup(id) != null => null,
                    _ => _exerciseArchivePath,
                  };
                },
                builder: (context, state) {
                  final exerciseId = state.pathParameters['exerciseId']!;
                  // gone since the redirect: the archive's own page shows
                  final exercise = Exercises.of(context).lookup(exerciseId);
                  if (exercise == null) return const SizedBox.shrink();
                  return ExerciseDetailPage(
                    exercise: exercise,
                    // in a pane beside the archive, as the library's is
                    leading: switch (LayoutProvider.of(context)) {
                      .compact => null,
                      .wide => IconButton(
                        key: AppKeys.closeDetail,
                        tooltip: L.of(context).close,
                        onPressed: context.goToExerciseArchive,
                        icon: const Icon(Icons.close),
                      ),
                    },
                    initialTab: state.uri.queryParameters['tab'],
                    // as the library's detail does: a workout of its history,
                    // a history moved, and adding it to the workout under way
                    onHistoryMoved: (target) => context.replaceExerciseDetail(target.id),
                    onTapWorkout: (workoutId) {
                      return Workouts.of(context).fetchWorkout(workoutId).then<void>((_) {
                        if (context.mounted) context.goToExerciseWorkout(exerciseId, workoutId);
                      });
                    },
                    onShareExercise: (exercise, {tab}) {
                      _onShareExercise(context, exercise, tab);
                    },
                    onFilter: context.goToFilteredExercises,
                    onTapAlternative: (alternative) {
                      context.goToExerciseDetail(alternative.id);
                    },
                    onAddToWorkout: (exercise) => _onAddToWorkout(context, exercise),
                    onArchived: context.closeExerciseDetail,
                    onUnarchived: () => _leaveUnarchivedInTab(context, exercise),
                  );
                },
                name: _exerciseArchivedDetailName,
              ),
            ],
          ),
          GoRoute(
            path: ':exerciseId',
            name: _exerciseDetailName,
            builder: (context, state) {
              final exerciseId = state.pathParameters['exerciseId']!;
              final exercise = _resolveExercise(Exercises.of(context), exerciseId);

              return ExerciseDetailPage(
                exercise: exercise!,
                initialTab: state.uri.queryParameters['tab'],
                // compact pushes the detail, so its default back arrow is
                // correct. Wide holds it in a pane with nothing behind it to go
                // back to, and "back" there should mean "put this away".
                leading: switch (LayoutProvider.of(context)) {
                  .compact => null,
                  .wide => IconButton(
                    key: AppKeys.closeDetail,
                    tooltip: L.of(context).close,
                    onPressed: context.closeExerciseDetail,
                    icon: const Icon(Icons.close),
                  ),
                },
                onHistoryMoved: (target) => context.replaceExerciseDetail(target.id),
                onTapWorkout: (workoutId) {
                  return Workouts.of(context).fetchWorkout(workoutId).then<void>(
                    (_) {
                      if (!context.mounted) return;
                      context.goToExerciseWorkout(exerciseId, workoutId);
                    },
                  );
                },
                onShareExercise: (exercise, {tab}) {
                  _onShareExercise(context, exercise, tab);
                },
                onFilter: context.goToFilteredExercises,
                onTapAlternative: (alternative) {
                  context.goToExerciseDetail(alternative.id);
                },
                onAddToWorkout: (exercise) => _onAddToWorkout(context, exercise),
                onArchived: context.closeExerciseDetail,
                onUnarchived: () => _leaveUnarchivedInTab(context, exercise),
              );
            },
            // Resolves before deciding, like the history route: a deep link
            // from a cold start arrives before the catalog loads. Bouncing to
            // `/exercises?from=…` here fed the top-level `from` handler, which
            // bounced straight back — go_router hit its redirect limit and the
            // link died on the profile page.
            redirect: (context, state) async {
              final exercises = Exercises.of(context);
              await _exercisesReady(exercises);
              return switch (state.pathParameters['exerciseId']) {
                String id when _resolveExercise(exercises, id) != null => null,
                _ => _exercisesPath,
              };
            },
            routes: [
              // A workout opened from the exercise's history. Same editor the
              // history stack builds, hosted here so the reader never leaves
              // the exercises stack (or, on a tablet, its pane).
              GoRoute(
                path: '$_exerciseWorkoutSegment/:workoutId',
                name: _exerciseWorkoutName,
                builder: (context, state) {
                  try {
                    final workoutId = state.pathParameters['workoutId']!;
                    final exerciseId = state.pathParameters['exerciseId']!;
                    final workout = Workouts.of(context).lookup(workoutId);
                    return WorkoutEditor(
                      // a copy, as History's editor has: what is typed and
                      // not saved stays on this page
                      copy: Workout.fromJson(workout!.toMap()),
                      onTapImage: context.goToGallery,
                      onStartNewWorkout: context.goToActiveWorkout,
                      onSaveAsTemplate: (workout) {
                        Templates.of(context).workoutToTemplate(workout);
                        context.goToTemplateEditor(newTemplate: true);
                      },
                      // compact is pushed, so the default back arrow returns
                      // to the exercise; the wide pane has no stack behind it,
                      // so close swaps the exercise detail back in
                      onClose: switch (LayoutProvider.of(context)) {
                        .compact => null,
                        .wide => () => context.goToExerciseDetail(exerciseId),
                      },
                    );
                  } catch (e) {
                    throw GoException(e.toString());
                  }
                },
                // Resolves before deciding, like the history editor: the
                // mirror holds only what has been paged in.
                redirect: (context, state) async {
                  final workouts = Workouts.of(context);
                  final detailPath = '$_exercisesPath/${state.pathParameters['exerciseId']}';
                  return switch (state.pathParameters['workoutId']) {
                    String id when workouts.lookup(id) != null => null,
                    String id => switch (await workouts.fetchWorkout(id)) {
                      true => null,
                      false => detailPath,
                    },
                    _ => detailPath,
                  };
                },
              ),
            ],
          ),
        ],
      ),
    ],
  );
}

RouteBase _loginRoute() {
  final currentAddress = ValueNotifier<String?>(null);
  final currentPage = ValueNotifier(_AuthPages.login);

  return GoRoute(
    path: _loginPath,
    builder: (context, state) {
      // An anonymous session came here from its profile and may go back to it;
      // with no session at all this page is the gate, and there is no back.
      final onClose = switch (Auth.of(context).isLoggedIn) {
        true => context.goToProfile,
        false => null,
      };

      // LayoutProvider owns the breakpoint for this route and both branches
      return LayoutProvider(
        currentStack: -1,
        builder: (context, layout, _) {
          return switch (layout) {
            // login page and password recovery page will communicate through the query parameter
            // this will enable us to preserve the content of the email field.
            .compact => LoginPage(
              onPasswordRecovery: (address) {
                context.goToPasswordRecoveryPage(address: address);
              },
              onSignUp: (address) {
                context.goToSignUp(address: address);
              },
              address: state.uri.queryParameters['address'],
              onClose: onClose,
            ),
            .wide => ValueListenableBuilder<_AuthPages>(
              valueListenable: currentPage,
              builder: (_, page, _) {
                return SplitPaneScaffold(
                  reverse: page.isLogin,
                  leftPane: switch (page) {
                    .signUp => SignUpPage(
                      address: currentAddress.value,
                      onLogin: (address) {
                        currentPage.value = .login;
                        currentAddress.value = address;
                      },
                    ),
                    .login => LoginPage(
                      onPasswordRecovery: (address) {
                        currentPage.value = .recovery;
                        currentAddress.value = address;
                      },
                      onSignUp: (address) {
                        currentPage.value = .signUp;
                        currentAddress.value = address;
                      },
                      address: currentAddress.value,
                      onClose: onClose,
                    ),
                    .recovery => RecoveryPage(
                      address: currentAddress.value,
                      onLinkSent: (address) {
                        currentPage.value = .login;
                        currentAddress.value = address;
                      },
                      isWideScreen: layout == .wide,
                    ),
                  },
                  rightPane: switch (page) {
                    .signUp => GreetingsPane(
                      title: L.of(context).signUpTitle,
                      body: L.of(context).signUpBody,
                    ),
                    .login => GreetingsPane(
                      title: L.of(context).logInTitle,
                      body: L.of(context).logInBody,
                    ),
                    .recovery => GreetingsPane(
                      title: L.of(context).recoverTitle,
                      body: L.of(context).recoverBody,
                    ),
                  },
                );
              },
            ),
          };
        },
      );
    },
    name: _loginName,
    redirect: (context, state) {
      // an anonymous session is logged in, and is exactly who this page is for
      final Auth(:isLoggedIn, :isAnonymous) = Auth.of(context);
      if (isLoggedIn && !isAnonymous) {
        return state.namedLocation(
          _profileName,
          queryParameters: state.uri.queryParameters,
        );
      }
      return null;
    },
    routes: [
      GoRoute(
        path: _recoveryName,
        builder: (context, state) {
          return RecoveryPage(
            address: state.uri.queryParameters['address'],
            onLinkSent: (address) {
              return context.goNamed(_loginName, queryParameters: {'address': address});
            },
          );
        },
        name: _recoveryName,
      ),
      GoRoute(
        path: _signUpName,
        name: _signUpName,
        pageBuilder: (context, state) {
          return CustomTransitionPage(
            key: state.pageKey,
            child: SignUpPage(
              address: state.uri.queryParameters['address'],
              onLogin: (address) {
                return context.goNamed(_loginName, queryParameters: {'address': address});
              },
            ),
            transitionsBuilder: _pageTransition,
          );
        },
      ),
    ],
  );
}

RouteBase _workoutDoneRoute() {
  return GoRoute(
    path: _donePath,
    builder: (context, state) {
      try {
        final id = state.uri.queryParameters['workoutId'];
        final workout = Workouts.of(context).lookup(id!);
        return WorkoutDone(
          workout: workout!,
          onQuit: context.goToWorkouts,
          // its sets to rate, for an effort rule that held for want of them (#765)
          onRate: () => context.goToWorkoutEditor(workout.id),
          workoutsThisWeekCallback: () => Stats.of(
            context,
          ).getWeeklyWorkoutCount(workout.start, firstWeekday: Preferences.of(context).firstWeekday),
          // This screen is pushed as finishing *starts*, so the sets that just
          // earned a rung may not be in the database yet — goal progress is read
          // back out of it. Waiting on the finish is what makes the answer real
          // rather than one workout stale.
          achievementsCallback: () async {
            final workouts = Workouts.of(context);
            final goals = Goals.of(context);
            final stats = Stats.of(context);
            // the goals live goal notes judge, read and folded the same way
            final judge = goalJudge(context);

            // The device's copy, under the id the app minted, which the
            // server keeps (heart-api#66). Finishing resolves before the
            // server has it (#916): the rung is credited once the push is
            // through, or the server refuses a workout it has never seen.
            final finished = await workouts.finishing ?? workout;
            // the aggregation predates the workout that just landed
            await stats.init();
            final priors = Map.fromIterables(
              judge.goals,
              await Future.wait(judge.goals.map((goal) => judge.read(goal, finished))),
            );

            // what the session carried over the line: the calculation live
            // goal notes make as the sets are ticked (#625), so the two agree
            final crossed = goalCrossings(judge.goals, (goal) => priors[goal], finished, fold: judge.fold);
            // this screen is the one place that knows which session earned it
            await workouts.landed(finished.id);
            return goals.stampCrossed(crossed, achievedBy: finished.id);
          },
          // Same contract as the goals: wait out the write, then ask which
          // records now credit this session. The fold ties records to the
          // first session that set them, so an equalled-not-beaten value
          // stays with its original owner and is not re-celebrated here.
          recordsCallback: () async {
            final workouts = Workouts.of(context);
            final exercises = Exercises.of(context);

            final finished = await workouts.finishing ?? workout;
            return recordsSetBy(finished.id, finished, lookup: exercises.getExerciseRecords);
          },
          // the finish started the rules running (#350); this is their answer,
          // and nothing for a session they never ran on
          growthCallback: () => Programs.of(context).grownBy(workout.id) ?? Future.value(const []),
        );
      } catch (e) {
        throw GoException('$e');
      }
    },
    name: _doneName,
  );
}

RouteBase _restoreAccountRoute() {
  return GoRoute(
    path: _restoreAccountPath,
    pageBuilder: (context, state) {
      return CustomTransitionPage(
        key: state.pageKey,
        child: RestoreAccountPage(
          onUndo: context.goToWorkouts,
          onError: reportToSentry,
        ),
        transitionsBuilder: _pageTransition,
      );
    },
    name: _restoreAccountName,
  );
}

RouteBase _avatarRoute() {
  return GoRoute(
    path: _avatarPath,
    builder: (context, _) => AvatarPage(
      onBack: context.goToProfile,
      onEdit: context.goToAccountManagement,
    ),
    name: _avatarName,
  );
}

/// The first-launch carousel, on the root navigator so no shell chrome shows
/// under it. Both ways out mark it seen first, so the redirect that put the
/// reader here lets them leave; the deep link it may carry (`from`) rides on
/// to the profile, where the top-level redirect honours it.
RouteBase _onboardingRoute() {
  return GoRoute(
    path: _onboardingPath,
    name: _onboardingName,
    parentNavigatorKey: _rootNavigatorKey,
    builder: (context, state) {
      return OnboardingPage(
        onContinue: () {
          Preferences.of(context).markOnboardingSeen();
          context.goNamed(_profileName, queryParameters: state.uri.queryParameters);
        },
        onLogIn: () {
          Preferences.of(context).markOnboardingSeen();
          context.goToLogin();
        },
      );
    },
  );
}

RouteBase _upgradeRequiredRoute() {
  return GoRoute(
    path: _upgradeAppPath,
    builder: (context, _) => const UpgradeRequiredPage(),
    name: _upgradeAppName,
  );
}

RouteBase _galleryRoute() {
  return GoRoute(
    parentNavigatorKey: _rootNavigatorKey,
    path: _galleryPath,
    pageBuilder: (context, state) {
      switch (state.extra) {
        case (Iterable<Media> media, int index, _):
          return CustomTransitionPage(
            key: state.pageKey,
            transitionsBuilder: (context, animation, secondaryAnimation, child) {
              final curved = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
              return FadeTransition(
                opacity: curved,
                child: SlideTransition(
                  position: Tween<Offset>(begin: const Offset(0, 0.08), end: Offset.zero).animate(curved),
                  child: child,
                ),
              );
            },
            child: GalleryPage(
              media: media.toList(),
              startingIndex: index,
              // the session's start, not the id it was made with (#966)
              dateOf: (media) => switch (media) {
                WorkoutImage(:final workoutId) => Workouts.of(context).lookup(workoutId)?.start,
                _ => null,
              },
            ),
          );
        default:
          throw GoError('Unknown navigation pattern to GalleryPage');
      }
    },
    name: _galleryName,
  );
}

/// Resolves once the exercise catalog is initialized, or gives up after a
/// timeout so a failed init (no network, empty catalog) cannot hold the
/// navigation forever — the caller then falls back to the exercise list.
/// A catalog that went on without the library (#723) is as ready as it will
/// be: the user's own exercises are in it.
Future<void> _exercisesReady(Exercises exercises) {
  bool ready() => exercises.isInitialized || exercises.libraryUnavailable;
  if (ready()) return Future<void>.value();

  final done = Completer<void>();
  void onChange() {
    if (ready() && !done.isCompleted) done.complete();
  }

  exercises.addListener(onChange);
  return done.future
      .timeout(const Duration(seconds: 10), onTimeout: () {})
      .whenComplete(() => exercises.removeListener(onChange));
}

/// A deep-link reference to an exercise: the uuid for internal navigation,
/// or the env-stable slug from a shared link — see [_onShareExercise].
Exercise? _resolveExercise(Exercises exercises, String reference) {
  return exercises.lookup(reference) ?? exercises.lookupByKey(reference);
}

/// Appends [exercise] to the workout in progress and confirms with a snack —
/// the workout lives on another tab, so the action offers the way there too.
Future<void> _onAddToWorkout(BuildContext context, Exercise exercise) async {
  await Workouts.of(context).startExercise(exercise);
  if (!context.mounted) return;

  final L(:exerciseAddedToWorkout, :goToWorkout) = L.of(context);
  snack(
    context,
    exerciseAddedToWorkout,
    action: SnackBarAction(
      label: goToWorkout,
      onPressed: () {
        if (context.mounted) context.goToActiveWorkout();
      },
    ),
  );
}

/// A shared link crosses environments and installs, and a uuid only resolves
/// in the database that minted it — so library links carry the env-stable
/// content slug ([Exercise.key]). Customs have no slug (and nothing to
/// resolve to elsewhere), so their link keeps the id and works on this
/// device's own install.
Future<void> _onShareExercise(BuildContext context, Exercise exercise, String? tab) async {
  final link = Uri.https(
    AppConfig.of(context).appDomain,
    'exercises/${exercise.key ?? exercise.id}',
    switch (tab) {
      String value => {'tab': value},
      null => null,
    },
  );
  Clipboard.setData(ClipboardData(text: link.toString()));

  if (context.mounted) {
    snack(context, L.of(context).copiedToClipboard);
  }
}

/// A program's page over any tab (#F36): pushed on the root, so Back is the
/// page it was opened from.
RouteBase _programOverRoute() {
  return GoRoute(
    parentNavigatorKey: _rootNavigatorKey,
    path: _programOverPath,
    name: _programOverName,
    builder: (context, state) {
      final programId = state.pathParameters['programId']!;
      // outside the shell, so the layout is this route's to provide
      return LayoutProvider(
        currentStack: -1,
        builder: (context, _, _) => ProgramPage(
          programId: programId,
          onEdit: () => context.pushProgramEditOver(programId),
          onAbout: context.pushLibraryProgramOver,
          onEditSession: context.pushTemplateEditor,
          onOpenActiveWorkout: () {
            HapticFeedback.mediumImpact();
            context.goToActiveWorkout();
          },
          onGone: context.pop,
        ),
      );
    },
    routes: [
      GoRoute(
        parentNavigatorKey: _rootNavigatorKey,
        path: 'edit',
        name: _programEditOverName,
        builder: (context, state) {
          return LayoutProvider(
            currentStack: -1,
            builder: (context, _, _) => ProgramFormPage.edit(
              programId: state.pathParameters['programId']!,
              onDone: context.pop,
            ),
          );
        },
      ),
    ],
  );
}

/// The exercise library under a filter, over the tab that asked (#F37): a
/// count on the profile opens the exercises behind it, and Back returns to
/// the profile.
RouteBase _filteredExercisesRoute() {
  return GoRoute(
    parentNavigatorKey: _rootNavigatorKey,
    path: _filteredExercisesPath,
    name: _filteredExercisesName,
    builder: (context, _) {
      // outside the shell, so the layout is this route's to provide
      return LayoutProvider(
        currentStack: -1,
        builder: (context, _, _) => ExercisesPage(
          leading: const BackButton(),
          onExercise: (exercise, _) => context.pushExerciseOver(exercise.id),
          // over this page, Back returns to it: the tab's archive would take
          // the reader away, and is not there at all with the tab left out
          onShowArchived: () => context.pushNamed(_exerciseArchiveOverName),
          onOpenActiveWorkout: () {
            HapticFeedback.mediumImpact();
            context.goToActiveWorkout();
          },
        ),
      );
    },
  );
}

/// The archived exercises over any tab (#608): the archive's way in with the
/// Exercises tab left out, which is the filtered library's Archived button.
/// An exercise in it opens over it in turn.
RouteBase _exerciseArchiveOverRoute() {
  return GoRoute(
    parentNavigatorKey: _rootNavigatorKey,
    path: _exerciseArchiveOverPath,
    name: _exerciseArchiveOverName,
    builder: (context, _) {
      return LayoutProvider(
        currentStack: -1,
        // the whole window, so capped as a reading column: a row of an
        // archived exercise across an iPad says nothing more
        builder: (context, _, _) => LayoutBuilder(
          builder: (context, constraints) => Align(
            alignment: .topCenter,
            child: SizedBox(
              width: math.min(constraints.maxWidth, readableWidth),
              child: ExerciseArchive(
                onExercise: (exercise, _) async {
                  final left = await context.pushNamed<Object?>(
                    _exerciseOverName,
                    pathParameters: {'exerciseId': exercise.id},
                  );
                  if (left == _LeftExercise.emptiedArchive && context.mounted) _leaveOver(context);
                },
                // not from under a page the user opened over it: that one
                // hands back what it did as it leaves
                onEmptied: () => _leaveOver(context),
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// What an exercise's page over the tabs hands back to the page under it as
/// it leaves.
enum _LeftExercise {
  /// It was the last one archived, and is out: the archive it was opened
  /// from has nothing left to show.
  emptiedArchive,
}

/// Whether taking [exercise] out of the archive leaves the archive empty.
/// Asked as the page leaves, which is before the account has the change.
bool _lastArchived(BuildContext context, Exercise exercise) {
  return Exercises.of(context).archived.every((each) => each.id == exercise.id);
}

/// Off a page over the tabs, handing [result] to the page under it; with
/// nothing under it — a link opened it on its own — to the library. Not at
/// all when the page is not the one on top: what is, the user opened.
void _leaveOver(BuildContext context, [Object? result]) {
  final page = ModalRoute.of(context);
  if (page == null || !page.isCurrent) return;
  if (!popIfCurrent(page, result)) context.go(_exercisesPath);
}

/// Off the tab's archive, emptied from elsewhere while it was up, to the
/// library; nowhere when the tab has moved on since, as the page that took
/// the last one out moves it itself.
void _leaveEmptiedArchive(BuildContext context) {
  if (!context.mounted) return;
  switch (GoRouter.of(context).state.uri.pathSegments) {
    case [_exercisesName, _exerciseArchivedSegment, ...]:
      context.closeExerciseDetail();
    default:
      break;
  }
}

/// Where an exercise's page in the tab lands once [exercise] is out of the
/// archive: the archive while it holds others, which is where the page was
/// most likely opened from, and the library once it is empty. A `go`, not a
/// pop: the tab's archive opens its exercises with one on a tablet, so it may
/// not be under the page at all.
void _leaveUnarchivedInTab(BuildContext context, Exercise exercise) {
  return _lastArchived(context, exercise) ? context.closeExerciseDetail() : context.goToExerciseArchive();
}

/// A library program over any tab: its next programs and the user's copy
/// stack over it in turn.
RouteBase _libraryProgramOverRoute() {
  return GoRoute(
    parentNavigatorKey: _rootNavigatorKey,
    path: _libraryProgramOverPath,
    name: _libraryProgramOverName,
    builder: (context, state) {
      return LayoutProvider(
        currentStack: -1,
        builder: (context, _, _) => LibraryProgramPage(
          programKey: state.pathParameters['key']!,
          onProgram: (program) => context.pushProgramOverPage(program.id!),
          onLibraryProgram: context.pushLibraryProgramOver,
        ),
      );
    },
  );
}

/// An exercise over any tab: from the filtered library a profile count
/// opened, so Back walks back to the profile.
RouteBase _exerciseOverRoute() {
  return GoRoute(
    parentNavigatorKey: _rootNavigatorKey,
    path: _exerciseOverPath,
    name: _exerciseOverName,
    builder: (context, state) {
      final exerciseId = state.pathParameters['exerciseId']!;
      final exercise = _resolveExercise(Exercises.of(context), exerciseId);
      if (exercise == null) return const Scaffold();
      return LayoutProvider(
        currentStack: -1,
        builder: (context, _, _) => ExerciseDetailPage(
          exercise: exercise,
          initialTab: state.uri.queryParameters['tab'],
          onTapWorkout: (workoutId) {
            return Workouts.of(context).fetchWorkout(workoutId).then<void>((_) {
              if (context.mounted) context.pushWorkoutOver(workoutId);
            });
          },
          onShareExercise: (exercise, {tab}) => _onShareExercise(context, exercise, tab),
          onFilter: (filter) => HeartRouter.of(context).goToFilteredExercises(Exercises.of(context), filter),
          // its history moved onto [target], this one may be gone (#338)
          onHistoryMoved: (target) => context.pushReplacementNamed(
            _exerciseOverName,
            pathParameters: {'exerciseId': target.id},
          ),
          onTapAlternative: (alternative) => context.pushExerciseOver(alternative.id),
          onAddToWorkout: (exercise) => _onAddToWorkout(context, exercise),
          onArchived: () => _leaveOver(context),
          // the archive it was opened from leaves too, once there is nothing in it
          onUnarchived: () => _leaveOver(
            context,
            _lastArchived(context, exercise) ? _LeftExercise.emptiedArchive : null,
          ),
        ),
      );
    },
  );
}

/// A past workout over any tab: a goal rung it earned opens it where the
/// goal was, and Back returns there.
RouteBase _workoutOverRoute() {
  return GoRoute(
    parentNavigatorKey: _rootNavigatorKey,
    path: _workoutOverPath,
    name: _workoutOverName,
    builder: (context, state) {
      final workout = Workouts.of(context).lookup(state.pathParameters['workoutId']!);
      if (workout == null) return const Scaffold();
      return LayoutProvider(
        currentStack: -1,
        builder: (context, _, _) => WorkoutEditor(
          // a copy, as History's editor has: what is typed and not saved
          // stays on this page
          copy: Workout.fromJson(workout.toMap()),
          onTapImage: context.goToGallery,
          onStartNewWorkout: context.goToActiveWorkout,
          onSaveAsTemplate: (workout) {
            Templates.of(context).workoutToTemplate(workout);
            context.goToTemplateEditor(newTemplate: true);
          },
        ),
      );
    },
  );
}

/// `2026-09`: a month in a path, by its first day.
String _monthKey(DateTime month) => '${month.year}-${month.month.toString().padLeft(2, '0')}';

/// The month a path names, or null for anything that is not `yyyy-MM`.
DateTime? _monthOf(String? key) {
  return switch (key?.split('-')) {
    [final year, final month] when month.length == 2 => switch ((int.tryParse(year), int.tryParse(month))) {
      (final int year, final int month) when month >= 1 && month <= 12 => DateTime(year, month),
      _ => null,
    },
    _ => null,
  };
}

/// The Coaching space (#566): its own shell and tabs, there only while
/// [coachingSpaceOn]. Off, a link into it is one the app has no screen for.
RouteBase _coachingRoute() {
  String? off(BuildContext context, GoRouterState _) => coachingSpaceOn(context) ? null : _profilePath;

  return StatefulShellRoute.indexedStack(
    pageBuilder: (context, state, shell) {
      return _spacePage(
        context,
        key: state.pageKey,
        child: CoachingFrame(
          shell: shell,
          // the question the back button would ask, of whatever is open with
          // changes anywhere in the space
          leaving: (go) => _leavingSpace(go, coaching: true),
          onYourTraining: context.leaveCoaching,
          onBackToWorkout: () {
            // the sheet goes over the Workout tab, as a Live Activity's tap
            // does, once the router has left the space: pushed in the same
            // frame, it would land over Coaching
            final router = GoRouter.of(context);
            // asked about a draft first, this can run long after the tap: the
            // workout may have been finished from the wrist meanwhile, and the
            // sheet of no workout is an empty one
            final running = Workouts.of(context).hasActiveWorkout;
            context.leaveCoaching(to: _workoutName);
            if (running) WidgetsBinding.instance.addPostFrameCallback((_) => _pushActiveWorkoutOnce(router));
          },
        ),
      );
    },
    branches: [
      StatefulShellBranch(
        routes: [
          GoRoute(
            path: _coachingClientsPath,
            name: _coachingClientsName,
            redirect: off,
            builder: (context, _) => ClientsPage(
              onYourTraining: context.leaveCoachingAsking,
              onOpenClient: context.pushCoachingClient,
              onOpenWorkout: context.pushCoachingClientWorkout,
              onOpenProgram: context.pushCoachingClientProgram,
              onEditSession: context.pushCoachingClientSession,
              onOpenOwnWorkout: context.pushWorkoutOver,
              onLog: context.pushCoachingClientLog,
            ),
            routes: [
              GoRoute(
                path: ':connectionId',
                name: _coachingClientName,
                builder: (context, state) {
                  final connectionId = state.pathParameters['connectionId']!;
                  return ClientPage(
                    key: ValueKey(connectionId),
                    connectionId: connectionId,
                    onOpenWorkout: (workoutId) => context.pushCoachingClientWorkout(connectionId, workoutId),
                    onOpenProgram: (programId) => context.pushCoachingClientProgram(connectionId, programId),
                    onMessage: context.pushCoachingClientThread,
                    onNotes: context.pushCoachingClientNotes,
                    onLog: context.pushCoachingClientLog,
                  );
                },
                routes: [
                  GoRoute(
                    path: 'messages',
                    name: _coachingClientThreadName,
                    builder: (context, state) {
                      final connectionId = state.pathParameters['connectionId']!;
                      return ThreadPage(
                        connectionId: connectionId,
                        onOpenWorkout: (
                          client: (id) => context.pushCoachingClientWorkout(connectionId, id, fromThread: true),
                          own: context.pushWorkoutOver,
                        ),
                      );
                    },
                  ),
                  // a workout the coach logs for them (#560): it lives in what
                  // it was opened with, so a location without it goes back
                  GoRoute(
                    path: 'log',
                    name: _coachingClientLogName,
                    redirect: (_, state) => switch (state.extra) {
                      PastWorkout _ => null,
                      _ => '$_coachingClientsPath/${state.pathParameters['connectionId']}',
                    },
                    builder: (context, state) {
                      final past = state.extra as PastWorkout;
                      return WorkoutEditor(copy: past.workout, logTo: past.logTo, loggingFor: past.loggingFor);
                    },
                  ),
                  GoRoute(
                    path: 'notes',
                    name: _coachingClientNotesName,
                    // nowhere to keep the keys that open them, as on the web
                    redirect: (context, state) => switch (DeviceKeys.of(context).supported) {
                      true => null,
                      false => state.namedLocation(
                        _coachingClientName,
                        pathParameters: {'connectionId': state.pathParameters['connectionId']!},
                      ),
                    },
                    builder: (context, state) => ClientNotesPage(connectionId: state.pathParameters['connectionId']!),
                  ),
                  GoRoute(
                    path: 'programs/:programId',
                    name: _coachingClientProgramName,
                    builder: (context, state) {
                      final connectionId = state.pathParameters['connectionId']!;
                      final programId = state.pathParameters['programId']!;
                      return ClientProgramPage(
                        key: ValueKey(programId),
                        connectionId: connectionId,
                        programId: programId,
                        onEditSession: ({required isNew}) {
                          context.pushCoachingClientSession(connectionId, programId, isNew: isNew);
                        },
                      );
                    },
                    routes: [
                      GoRoute(
                        path: 'session',
                        name: _coachingClientSessionName,
                        builder: (context, state) {
                          final l = L.of(context);
                          final isNew = state.uri.queryParameters['new'] == 'true';
                          return TemplateEditor(
                            isNewTemplate: isNew,
                            drafts: ClientPrograms.of(context),
                            words: (
                              title: switch (isNew) {
                                true => l.coachingProgramNewSession,
                                false => l.coachingProgramEditSession,
                              },
                              hint: l.coachingProgramSessionName,
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                  GoRoute(
                    path: 'workouts/:workoutId',
                    name: _coachingClientWorkoutName,
                    builder: (context, state) => WorkoutReviewPage(
                      key: ValueKey(state.pathParameters['workoutId']),
                      connectionId: state.pathParameters['connectionId']!,
                      workoutId: state.pathParameters['workoutId']!,
                      // from the conversation: back to it, where the message goes
                      onMessage: switch (state.extra) {
                        true => context.pop,
                        _ => () => context.pushCoachingClientThread(state.pathParameters['connectionId']!),
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
      StatefulShellBranch(
        routes: [
          GoRoute(
            path: _coachingMessagesPath,
            name: _coachingMessagesName,
            redirect: off,
            builder: (context, _) => CoachMessagesPage(
              onYourTraining: context.leaveCoachingAsking,
              onOpen: context.pushCoachingThread,
              onOpenWorkout: (connectionId, workoutId) =>
                  context.pushCoachingClientWorkout(connectionId, workoutId, fromThread: true),
              onOpenOwnWorkout: context.pushWorkoutOver,
            ),
            routes: [
              GoRoute(
                path: ':connectionId',
                name: _coachingThreadName,
                builder: (context, state) {
                  final connectionId = state.pathParameters['connectionId']!;
                  return ThreadPage(
                    connectionId: connectionId,
                    onOpenWorkout: (
                      client: (id) => context.pushCoachingClientWorkout(connectionId, id, fromThread: true),
                      own: context.pushWorkoutOver,
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      ),
      StatefulShellBranch(routes: [_coachingProgramsRoute(off)]),
      StatefulShellBranch(
        routes: [
          GoRoute(
            path: _coachingMePath,
            name: _coachingMeName,
            redirect: off,
            builder: (context, _) => CoachMePage(
              onYourTraining: context.leaveCoachingAsking,
              onSettings: () => context.goNamed('$_coachingPrefix$_settingsName'),
            ),
            // Settings without leaving the space (#685)
            routes: [_settingsRoute(parent: _coachingMePath, parentName: _coachingMeName, prefix: _coachingPrefix)],
          ),
        ],
      ),
    ],
  );
}

/// A coach's library (#557): the list, a new program, one program, and the
/// program form and template editor on it, as the coach's own programs have.
///
/// On a wide window the library keeps its list and what is picked opens
/// beside it (#685), the program and its forms in the pane's own navigator,
/// as Exercises does.
RouteBase _coachingProgramsRoute(GoRouterRedirect off) {
  final navigatorKey = GlobalKey<NavigatorState>();

  // the editors of this tab: the ones whose page one of these two navigators
  // holds, the pane's on a wide window and the tab's own on a narrow one
  bool inPane(BuildContext editor) {
    var found = false;
    editor.visitAncestorElements((element) {
      found = element.widget is CoachProgramsPage || element.widget.key == navigatorKey;
      return !found;
    });
    return found;
  }

  CoachProgramsPage list(BuildContext context, {String? selectedId, Widget? detail}) {
    return CoachProgramsPage(
      selectedId: selectedId,
      detail: detail,
      onYourTraining: context.leaveCoachingAsking,
      // either puts something else in the pane, where a session may be being
      // written beside this list (#812)
      onOpen: (programId) => leavingUnsavedTemplate(
        within: inPane,
        () {
          if (context.mounted) context.goToCoachingProgram(programId);
        },
      ),
      onNew: () => leavingUnsavedTemplate(
        within: inPane,
        () {
          if (context.mounted) context.goToNewCoachingProgram();
        },
      ),
    );
  }

  return ShellRoute(
    navigatorKey: navigatorKey,
    builder: (context, state, detail) {
      final selectedId = state.pathParameters['programId'];
      final making = state.topRoute?.name == _coachingNewProgramName;
      final shown = selectedId != null || making;
      return switch (LayoutProvider.of(context)) {
        .compact => detail,
        .wide => _withNavigator(
          detail,
          shown: shown,
          page: list(
            context,
            selectedId: selectedId,
            detail: shown ? detail : null,
          ),
        ),
      };
    },
    routes: [_coachingLibraryRoute(off, list)],
  );
}

GoRoute _coachingLibraryRoute(
  GoRouterRedirect off,
  CoachProgramsPage Function(BuildContext context, {String? selectedId, Widget? detail}) list,
) {
  return GoRoute(
    path: _coachingProgramsPath,
    name: _coachingProgramsName,
    redirect: off,
    builder: (context, _) {
      return switch (LayoutProvider.of(context)) {
        .wide => const SizedBox.shrink(), // already rendered by the shell
        .compact => list(context),
      };
    },
    routes: [
      // before ':programId', which would otherwise take "new" for an id
      GoRoute(
        path: 'new',
        name: _coachingNewProgramName,
        builder: (context, _) {
          final l = L.of(context);
          String? made;
          return ProgramFieldsForm(
            initial: Program(name: '', perWeek: 3, weeks: 8),
            title: l.newProgram,
            saveLabel: l.coachingProgramCreate,
            withNote: true,
            onSave: (fields) async {
              final messenger = ScaffoldMessenger.of(context);
              try {
                final program = await CoachLibrary.of(context).create(Program(name: '').withFields(fields));
                made = program.id;
                return true;
              } catch (error, stacktrace) {
                reportToSentry(error, stacktrace: stacktrace);
                messenger.snack(l.coachingProgramCreateFailed);
                return false;
              }
            },
            onDone: () => switch (made) {
              final String id => context.goToCoachingProgram(id),
              null => context.goToCoachingPrograms(),
            },
          );
        },
      ),
      GoRoute(
        path: ':programId',
        name: _coachingProgramName,
        builder: (context, state) {
          final programId = state.pathParameters['programId']!;
          return CoachProgramPage(
            key: ValueKey(programId),
            programId: programId,
            onEdit: () => context.pushCoachingProgramEdit(programId),
            onEditSession: ({required isNew}) => context.pushCoachingProgramSession(programId, isNew: isNew),
            onGone: context.goToCoachingPrograms,
            onClose: switch (LayoutProvider.of(context)) {
              .wide => context.goToCoachingPrograms,
              .compact => null,
            },
          );
        },
        routes: [
          GoRoute(
            path: 'edit',
            name: _coachingProgramEditName,
            builder: (context, state) {
              final l = L.of(context);
              final library = CoachLibrary.of(context);
              final programId = state.pathParameters['programId']!;
              return switch (library.lookup(programId)) {
                final CoachLibraryProgram program => ProgramFieldsForm(
                  key: ValueKey(programId),
                  initial: program.program,
                  title: l.editProgram,
                  saveLabel: l.save,
                  withNote: true,
                  // one that doesn't reach the server is kept, and its page
                  // says so: the form has done its part either way
                  onSave: (fields) async {
                    final now = library.lookup(programId) ?? program;
                    await library.save(now.copyWith(program: now.program.withFields(fields)));
                    return true;
                  },
                  onDone: context.pop,
                ),
                null => Scaffold(appBar: AppBar()),
              };
            },
          ),
          GoRoute(
            path: 'session',
            name: _coachingProgramSessionName,
            builder: (context, state) {
              final l = L.of(context);
              final isNew = state.uri.queryParameters['new'] == 'true';
              return TemplateEditor(
                isNewTemplate: isNew,
                drafts: CoachLibrary.of(context),
                words: (
                  title: switch (isNew) {
                    true => l.coachingProgramNewSession,
                    false => l.coachingProgramEditSession,
                  },
                  hint: l.coachingProgramSessionName,
                ),
              );
            },
          ),
        ],
      ),
    ],
  );
}

/// A student's conversation with their coach (#556), over whatever is on
/// screen. There only while coaching runs: off, a link to it is one the app
/// has no screen for.
RouteBase _threadRoute() {
  return GoRoute(
    parentNavigatorKey: _rootNavigatorKey,
    path: _threadPath,
    name: _threadName,
    redirect: (context, _) => switch (pushesOn(context)) {
      true => null,
      false => _profilePath,
    },
    builder: (context, state) {
      // outside the shell, so the layout is this route's to provide
      return LayoutProvider(
        currentStack: -1,
        // a workout of one's own a message is about, over the conversation;
        // a client's opens only in Coaching
        builder: (context, _, _) => ThreadPage(
          connectionId: state.pathParameters['connectionId']!,
          onOpenWorkout: (client: null, own: context.pushWorkoutOver),
        ),
      );
    },
  );
}

/// Your devices over whatever asked for it, a conversation say: Back returns
/// there rather than to Settings. Pushed only where it runs
/// ([HeartRouter.pushYourDevices]): off, a link here is one the app has no
/// screen for.
RouteBase _yourDevicesOverRoute() {
  return GoRoute(
    parentNavigatorKey: _rootNavigatorKey,
    path: _yourDevicesOverPath,
    name: _yourDevicesOverName,
    redirect: (context, _) => _yourDevicesOr(context, _profilePath),
    builder: (_, _) => const YourDevicesPage(onError: reportToSentry),
  );
}

/// [instead] where device keys (#555) don't run. A link that starts the app is
/// decided once the session and what the account may do are known: before
/// that, it reads as off to anyone.
FutureOr<String?> _yourDevicesOr(BuildContext context, String instead) async {
  if (!DeviceKeys.of(context).supported) return instead;
  await pushesSettled(context);
  // a tree torn down mid-wait (a test's) has nowhere left to go
  if (!context.mounted) return null;
  return switch (keysOn(context)) {
    true => null,
    false => instead,
  };
}

/// A coach's invitation link (#553), whichever switch is on: the page is Your
/// coach's ask. A link without a token is one the app has no screen for.
RouteBase _invitationRoute() {
  return GoRoute(
    path: _invitationPath,
    // a token the server could have made, or no screen: the API refuses any
    // other before it reaches a path
    redirect: (_, state) => switch (state.uri.queryParameters[_invitationToken]) {
      final String token when _invitationTokenShape.hasMatch(token) => null,
      _ => _profilePath,
    },
    builder: (context, state) {
      final token = state.uri.queryParameters[_invitationToken]!;
      return InvitationPage(
        // a second link over the first is a new page, with its own preview
        key: ValueKey(token),
        token: token,
        fingerprint: switch (state.uri.fragment) {
          '' => null,
          final String fragment => fragment,
        },
        onDone: context.goToProfile,
        onMakeAccount: context.goToLogin,
      );
    },
  );
}

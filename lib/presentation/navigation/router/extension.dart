part of 'router.dart';

extension on BuildContext {
  void goToSettings() {
    return goNamed(_settingsName);
  }

  void goToProfile() {
    return goNamed(_profileName);
  }

  /// Into the Coaching space (#566). The space remembers itself while it is on
  /// screen (`CoachingFrame`), so the app opens there next.
  void goToCoaching() {
    _crossSpaces();
    goNamed(_coachingClientsName);
  }

  /// [goToCoaching] from a control that stays on screen over every page of
  /// the user's own space: it asks first about a past workout being logged or
  /// a template being written there, which crossing would lose (#812).
  void crossToCoaching() {
    _leavingSpace(coaching: false, () {
      if (mounted) goToCoaching();
    });
  }

  /// [leaveCoaching] from a control a coach taps: it asks first about a
  /// client's log or a session being written in the space (#812).
  void leaveCoachingAsking() {
    _leavingSpace(coaching: true, () {
      if (mounted) leaveCoaching();
    });
  }

  /// One client's page (#559), over the roster.
  void pushCoachingClient(String connectionId) {
    pushNamed(_coachingClientName, pathParameters: {'connectionId': connectionId});
  }

  /// The conversation with a client (#556), over their page.
  void pushCoachingClientThread(String connectionId) {
    pushNamed(_coachingClientThreadName, pathParameters: {'connectionId': connectionId});
  }

  /// A workout a coach logs for a client (#560), filled in from [past].
  void pushCoachingClientLog(String connectionId, PastWorkout past) {
    pushNamed(_coachingClientLogName, pathParameters: {'connectionId': connectionId}, extra: past);
  }

  /// The coach's notes on a client (#556).
  void pushCoachingClientNotes(String connectionId) {
    pushNamed(_coachingClientNotesName, pathParameters: {'connectionId': connectionId});
  }

  /// A conversation of the Messages tab (#556), where there's no room for it
  /// beside the list.
  void pushCoachingThread(String connectionId) {
    pushNamed(_coachingThreadName, pathParameters: {'connectionId': connectionId});
  }

  /// A client's workout, target beside done (#559).
  ///
  /// [fromThread] for one opened from the conversation with the client: its
  /// message action goes back there rather than open another over it.
  void pushCoachingClientWorkout(String connectionId, String workoutId, {bool fromThread = false}) {
    pushNamed(
      _coachingClientWorkoutName,
      pathParameters: {'connectionId': connectionId, 'workoutId': workoutId},
      extra: fromThread,
    );
  }

  /// A client's copy of their program (#558).
  void pushCoachingClientProgram(String connectionId, String programId) {
    pushNamed(_coachingClientProgramName, pathParameters: {'connectionId': connectionId, 'programId': programId});
  }

  /// The template editor on the session [ClientPrograms] is drafting.
  void pushCoachingClientSession(String connectionId, String programId, {required bool isNew}) {
    pushNamed(
      _coachingClientSessionName,
      pathParameters: {'connectionId': connectionId, 'programId': programId},
      queryParameters: {'new': '$isNew'},
    );
  }

  /// A program of the coach's library (#557).
  void goToCoachingProgram(String programId) {
    return goNamed(_coachingProgramName, pathParameters: {'programId': programId});
  }

  void goToNewCoachingProgram() => goNamed(_coachingNewProgramName);

  void goToCoachingPrograms() => goNamed(_coachingProgramsName);

  void pushCoachingProgramEdit(String programId) {
    pushNamed(_coachingProgramEditName, pathParameters: {'programId': programId});
  }

  /// The template editor on the session the library holds: pushed, so saving
  /// or leaving it comes back to the program.
  void pushCoachingProgramSession(String programId, {required bool isNew}) {
    pushNamed(
      _coachingProgramSessionName,
      pathParameters: {'programId': programId},
      queryParameters: {'new': '$isNew'},
    );
  }

  /// Out of the Coaching space, back to the user's own training: Profile,
  /// unless [to] names another of its routes. Cleared before going, since
  /// Profile's redirect reads it.
  void leaveCoaching({String to = _profileName}) {
    Preferences.of(this).setInCoachingSpace(inside: false);
    _crossSpaces();
    return goNamed(to);
  }

  /// The login page, by name: nothing redirects here on mobile, so this is
  /// how an anonymous session gets to an account. Gone to, not pushed: the
  /// route's own redirect is what sends a fresh account on to the profile, and
  /// go_router does not re-run it for a pushed page. The way back for a
  /// session that changes its mind is the page's close action (see
  /// `_loginRoute`).
  void goToLogin() {
    return goNamed(_loginName);
  }

  void goToPasswordRecoveryPage({String? address}) {
    return goNamed(_recoveryName, queryParameters: {'address': address});
  }

  void goToSignUp({String? address}) {
    return goNamed(_signUpName, queryParameters: {'address': address});
  }

  void goToWorkouts() {
    return goNamed(_workoutName);
  }

  void goToTemplateEditor({bool? newTemplate}) {
    return goNamed(_templateEditorName, queryParameters: {'newTemplate': newTemplate.toString()});
  }

  /// The editor over a program's page: pushed, so saving or leaving it comes
  /// back to the program rather than to the Workout tab.
  void pushTemplateEditor() {
    pushNamed(_templateEditorName, queryParameters: {'newTemplate': 'false'});
  }

  /// The editor on the plan [DayPlans] is drafting (#871), over History:
  /// saving or leaving it comes back to the calendar it was opened from. A
  /// plain page rather than a route of its own, since a plan has no address to
  /// come back to — it lives in what [DayPlans] holds.
  void pushPlanEditor({required bool isNew}) {
    final l = L.of(this);
    Navigator.of(this, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (context) => TemplateEditor(
          isNewTemplate: isNew,
          drafts: DayPlans.of(context),
          words: (
            title: isNew ? l.planNew : l.planEdit,
            hint: l.planName,
          ),
        ),
      ),
    );
  }

  void goToProgram(String programId) {
    return goNamed(_programName, pathParameters: {'programId': programId});
  }

  void goToNewProgram(String folderId) {
    return goNamed(_newProgramName, pathParameters: {'folderId': folderId});
  }

  void goToEditProgram(String programId) {
    return goNamed(_editProgramName, pathParameters: {'programId': programId});
  }

  void goToProgramLibrary() {
    return goNamed(_programLibraryName);
  }

  void goToLibraryProgram(String key) {
    return goNamed(_libraryProgramName, pathParameters: {'key': key});
  }

  /// A ready-made program over the page that named it — the program after
  /// this one, or the one a program of the user's was copied from: pushed,
  /// so Back returns there rather than to the library.
  /// The pages a drill-down outside the Workout and Exercises tabs opens:
  /// root-level, over whatever is open, so Back is always where the user was.
  void pushProgramOverPage(String programId) {
    pushNamed(_programOverName, pathParameters: {'programId': programId});
  }

  void pushProgramEditOver(String programId) {
    pushNamed(_programEditOverName, pathParameters: {'programId': programId});
  }

  void pushLibraryProgramOver(String key) {
    pushNamed(_libraryProgramOverName, pathParameters: {'key': key});
  }

  void pushExerciseOver(String exerciseId) {
    pushNamed(_exerciseOverName, pathParameters: {'exerciseId': exerciseId});
  }

  void pushWorkoutOver(String workoutId) {
    pushNamed(_workoutOverName, pathParameters: {'workoutId': workoutId});
  }

  void pushLibraryProgram(String key) {
    pushNamed(_libraryProgramName, pathParameters: {'key': key});
  }

  /// A program of the user's over the library page it was started or opened
  /// from: pushed, so Back returns to that page rather than to the Workout tab.
  void pushProgram(String programId) {
    pushNamed(_programName, pathParameters: {'programId': programId});
  }

  void goToAccountManagement() {
    return goNamed(_accountManagementName);
  }

  /// Every past month; on a page wide enough, with [month] open beside them:
  /// `/profile/recaps?month=2026-09`.
  void goToRecaps({DateTime? month}) {
    return goNamed(
      _recapsName,
      queryParameters: {if (month != null) _monthParam: _monthKey(month)},
    );
  }

  /// [month]'s recap, by its first day: `/profile/recaps/2026-09`.
  void goToMonthlyReport(DateTime month) {
    return goNamed(_monthlyReportName, pathParameters: {_monthParam: _monthKey(month)});
  }

  /// Body numbers (#910): `/profile/body`.
  void goToBody() => goNamed(_bodyName);

  /// One body number over time: `/profile/body/waist`.
  void goToBodyField(String field) => goNamed(_bodyFieldName, pathParameters: {_fieldParam: field});

  void goToAvatar() {
    return goNamed(_avatarName);
  }

  void goToHistory() {
    return goNamed(_historyName);
  }

  void goToWorkoutEditor(String workoutId) {
    leavingUnsavedLog(() {
      if (mounted) go('$_historyPath/$workoutId');
    });
  }

  /// A day set aside with "Not today" (#312), in History.
  void goToSkip(String skipId) {
    leavingUnsavedLog(() {
      if (mounted) goNamed(_historySkipName, pathParameters: {'skipId': skipId});
    });
  }

  /// The suspicious entries (#428), in History.
  void goToEntryReview() {
    leavingUnsavedLog(() {
      if (mounted) goNamed(_historyReviewName);
    });
  }

  /// A workout that already happened, being filled in (#530), in History:
  /// pushed over the list, or in its detail pane.
  void goToLogWorkout(PastWorkout past) {
    return goNamed(_historyLogName, extra: past);
  }

  /// Asks when a past workout was, then opens it to fill in (#530): by default
  /// the last hour, or the same hour [on] another day (#618), as [fill] makes
  /// it once its times are known (#737).
  void logPast({DateTime? on, PastWorkout Function(PastWorkout past)? fill}) {
    leavingUnsavedLog(() {
      if (mounted) logPastWorkout(this, open: (past) => goToLogWorkout(fill?.call(past) ?? past), on: on);
    });
  }

  /// A workout from the suspicious entries' list (#428), within History:
  /// pushed on a phone, so Back returns to the list; in the pane on a tablet,
  /// where the History button returns to it.
  void openReviewedWorkout(String workoutId) {
    final path = '$_historyPath/$workoutId';
    switch (LayoutProvider.of(this)) {
      case .compact:
        push(path);
      case .wide:
        go(path);
    }
  }

  /// Pushes on a phone, replaces on a tablet.
  ///
  /// Compact puts the detail on top of the list as its own screen, so pushing
  /// is right and the back arrow means what it says. Wide keeps the detail in a
  /// pane that never goes away, and pushing there quietly stacks every exercise
  /// looked at — which is what made the pane's back button walk through them
  /// one at a time instead of closing.
  Future<Object?> goToExerciseDetail(String exerciseId) {
    final path = '$_exercisesPath/$exerciseId';

    switch (LayoutProvider.of(this)) {
      case .compact:
        return push(path);
      case .wide:
        go(path);
        return Future<Object?>.value();
    }
  }

  /// Shows [exerciseId] in place of the exercise open now, on either layout:
  /// for when the open one may no longer exist (its history moved onto this
  /// one, #338), so nothing is left behind it to go back to.
  void replaceExerciseDetail(String exerciseId) {
    return go('$_exercisesPath/$exerciseId');
  }

  /// Empties the two-pane detail without leaving the exercises stack.
  void closeExerciseDetail() {
    return go(_exercisesPath);
  }

  /// Opens a workout from the exercise detail's history *within* the
  /// exercises stack — never a jump to the history tab, which loses the
  /// reader's place. Same push/go split as [goToExerciseDetail]: compact
  /// pushes so back means "back to the exercise", wide swaps the pane and the
  /// editor's close button restores the exercise.
  Future<Object?> goToExerciseWorkout(String exerciseId, String workoutId) {
    final path = '$_exercisesPath/$exerciseId/workout/$workoutId';

    switch (LayoutProvider.of(this)) {
      case .compact:
        return push(path);
      case .wide:
        go(path);
        return Future<Object?>.value();
    }
  }

  void goToExerciseArchive() {
    return goNamed(_exerciseArchive);
  }

  /// An exercise of the tab's archive: pushed over it on a phone; beside it
  /// on a tablet, where the list stays the archive (#718).
  Future<Object?> goToArchivedExerciseDetail(String exerciseId) {
    switch (LayoutProvider.of(this)) {
      case .compact:
        return push('$_exercisesPath/$exerciseId');
      case .wide:
        goNamed(_exerciseArchivedDetailName, pathParameters: {'exerciseId': exerciseId});
        return Future<Object?>.value();
    }
  }

  /// Opens the library showing only [filter], replacing whatever was filtered
  /// before — arriving from a chip means "show me these", not "narrow what I
  /// had", and the previous filters are not visible from where the chip was
  /// tapped. Asked for by name, so a grouped library shows it too (#711).
  void goToFilteredExercises(ExerciseFilter filter) {
    Exercises.of(this).showOnly(filter);
    return goNamed(_exercisesName);
  }

  Future<void> goToActiveWorkout() {
    return _pushActiveWorkoutOnce(GoRouter.of(this));
  }

  Future<void> goToGallery(Iterable<Media> media, {required int startingIndex, String? workoutId}) {
    return push(_galleryPath, extra: (media, startingIndex, workoutId));
  }
}

/// Runs [go], which takes a whole space off the screen: at once, or after
/// asking about each log and each template or session with changes in that
/// space ([coaching], or the user's own), which would be gone without a word
/// (#812). Nothing is dropped unless every one is let go.
///
/// Only that space's are asked about: the other one stays built under the
/// fade between them, and what is open there is not going anywhere.
void _leavingSpace(VoidCallback go, {required bool coaching}) {
  bool within(BuildContext editor) => (editor.findAncestorWidgetOfExactType<CoachingFrame>() != null) == coaching;
  leavingUnsavedLog(
    within: within,
    reveal: _revealTab,
    () => leavingUnsavedTemplate(go, within: within, reveal: _revealTab),
  );
}

/// Runs [go], a way to [location] in one space ([coaching], or the user's
/// own): at once, or after asking about each log and each template or
/// session with changes it takes off the screen (#812): those in the other
/// space, and those on the tab [location] opens on, whose pages it replaces.
void _arriving(VoidCallback go, {required bool coaching, required String location}) {
  bool within(BuildContext editor) =>
      (editor.findAncestorWidgetOfExactType<CoachingFrame>() != null) != coaching || _onTabOf(editor, location);
  leavingUnsavedLog(
    within: within,
    reveal: _revealTab,
    () => leavingUnsavedTemplate(go, within: within, reveal: _revealTab),
  );
}

/// Whether [editor] is on the tab that [location] opens on.
bool _onTabOf(BuildContext editor, String location) {
  final shell = StatefulNavigationShell.maybeOf(editor);
  if (shell == null) return false;
  final navigators = <Key?>{};
  editor.visitAncestorElements((element) {
    if (element.widget case Navigator(:final key)) navigators.add(key);
    return true;
  });
  final branch = shell.widget.route.branches.where((each) => navigators.contains(each.navigatorKey)).firstOrNull;
  return branch?.routes.any((route) => _opensOn(route, location)) ?? false;
}

/// Whether [location] lies under [route]: a path of its own, or one of the
/// routes a shell route holds.
bool _opensOn(RouteBase route, String location) => switch (route) {
  GoRoute(:final path) => location == path || location.startsWith('$path/'),
  ShellRouteBase(:final routes) => routes.any((each) => _opensOn(each, location)),
  _ => false,
};

/// Brings the tab [editor] is on forward, when another is showing: a question
/// about a page is asked over that page, not over whichever tab the user
/// happened to be on (#812).
Future<void> _revealTab(BuildContext editor) async {
  final shell = StatefulNavigationShell.maybeOf(editor);
  if (shell == null) return;
  // a tab's navigator is one of the editor's ancestors, perhaps past a pane's
  final navigators = <Key?>{};
  editor.visitAncestorElements((element) {
    if (element.widget case Navigator(:final key)) navigators.add(key);
    return true;
  });
  final index = shell.widget.route.branches.indexWhere((branch) => navigators.contains(branch.navigatorKey));
  if (index < 0 || index == shell.currentIndex) return;
  shell.goBranch(index);
  await WidgetsBinding.instance.endOfFrame;
}

part of 'history.dart';

class WorkoutEditor extends StatefulWidget {
  final Workout copy;
  final Future<void> Function(Iterable<Media>, {required int startingIndex, String? workoutId})? onTapImage;

  /// Empties the two-pane detail. Null in compact, where the editor is a pushed
  /// route and popping it is the right thing.
  final VoidCallback? onClose;

  /// Where [copy] goes on Save when it is a workout being logged after the
  /// fact (#530), not yet in History: Save creates it there, and the sets
  /// added to it start out done. One made from a template or a copy (#737)
  /// comes with its sets to tick. Null for one already in History, which Save edits.
  final LogTo? logTo;

  /// Who [copy] is being logged for, by name, when it is someone else's: a
  /// coach's client (#560). Then nothing of this account's own shows in it:
  /// not its last time, its records or its notes on an exercise.
  final String? loggingFor;

  /// Where Repeat leads once the workout is started again (#882): the
  /// workout's own page offers its card's actions.
  final VoidCallback? onStartNewWorkout;

  /// Where Save as template leads (#882).
  final void Function(Workout)? onSaveAsTemplate;

  const new({
    super.key,
    required this.copy,
    this.onTapImage,
    this.onClose,
    this.logTo,
    this.loggingFor,
    this.onStartNewWorkout,
    this.onSaveAsTemplate,
  });

  @override
  State<WorkoutEditor> createState() => _WorkoutEditorState();
}

/// Judges [workout] again on ratings given after its finish (#765): an
/// effort rule that held for want of them moves now, and says so, as a
/// session logged after the fact does.
void _rateHeld(BuildContext context, Workout workout) {
  if (!programIdShown(context, workout.programId)) return;
  final programs = Programs.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final router = HeartRouter.of(context);
  final l = L.of(context);
  final session = switch (workout.templateId) {
    final String id => Templates.of(context).lookup(id),
    null => null,
  };
  Future<void> rate() async {
    final moves = await programs.rateHeld(workout, session: session);
    final program = programs.lookup(workout.programId ?? '');
    if (program == null || moves.isEmpty) return;
    messenger?.snack(
      l.pastLogMovedProgram(program.name),
      action: SnackBarAction(label: l.programOpen, onPressed: () => router.pushProgramOver(program.id!)),
    );
  }

  unawaited(rate());
}

class _WorkoutEditorState extends State<WorkoutEditor> with HasHaptic<WorkoutEditor> {
  final _focusNode = FocusNode();
  final _controller = TextEditingController();
  late _WorkoutNotifier _notifier;

  Workout get workout => _notifier.workout;
  final _optionsButtonKey = GlobalKey();

  @override
  void initState() {
    super.initState();

    _notifier = _WorkoutNotifier(widget.copy, logging: _logging);
    _unrated = _unratedIn(widget.copy);
    _workouts = Workouts.of(context)..addListener(_onWorkouts);
    _keepTrack();
  }

  /// The sets that had no rating when the editor opened: a save that rates
  /// one of them judges the session again (#765).
  late Set<String> _unrated;

  static Set<String> _unratedIn(Workout workout) => {
    for (final exercise in workout)
      for (final set in exercise)
        if (set.rpe == null) set.id,
  };

  bool get _ratedSince =>
      workout.any((exercise) => exercise.any((set) => set.rpe != null && _unrated.contains(set.id)));

  /// The logs being filled in, for [leavingUnsavedLog].
  static final _logs = <_WorkoutEditorState>{};

  late final Workouts _workouts;

  void _keepTrack() {
    switch (_logging) {
      case true:
        _logs.add(this);
      case false:
        _logs.remove(this);
    }
  }

  /// A set row writes what is typed, and what a column fills, into the set and
  /// tells [Workouts], not this editor.
  void _onWorkouts() {
    if (_logging) _notifier.noticeChange();
  }

  bool get _logging => widget.logTo != null;

  @override
  void didUpdateWidget(covariant WorkoutEditor oldWidget) {
    super.didUpdateWidget(oldWidget);

    // navigated to a different workout
    if (widget.copy.id != oldWidget.copy.id) {
      _notifier.dispose();
      _notifier = _WorkoutNotifier(widget.copy, logging: _logging);
      _unrated = _unratedIn(widget.copy);
      // its own name, not the last one's
      _controller.text = widget.copy.name ?? '';
    }
    _keepTrack();
  }

  @override
  void dispose() {
    _logs.remove(this);
    _workouts.removeListener(_onWorkouts);
    _focusNode.dispose();
    _controller.dispose();
    _notifier.dispose();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData(:scaffoldBackgroundColor, :colorScheme, :textTheme, :platform) = Theme.of(context);
    final l = L.of(context);
    final L(:editWorkout, :logWorkout, :save, :workoutName, :defaultWorkoutName) = l;

    if ((_controller.text.isEmpty, workout.name) case (true, String name) when name.isNotEmpty) {
      _controller.text = name;
    }

    return ListenableBuilder(
      listenable: _notifier,
      builder: (_, _) {
        return PopScope(
          canPop: !_notifier.hasChanged,
          onPopInvokedWithResult: (didPop, _) async {
            if (didPop || !await _discards(context) || !context.mounted) return;
            Navigator.of(context).pop();
          },
          child: Scaffold(
            appBar: AppBar(
              scrolledUnderElevation: 0,
              backgroundColor: scaffoldBackgroundColor,
              title: Text(switch ((widget.loggingFor, _logging)) {
                (final String name, _) => l.coachingLoggingFor(name),
                (null, true) => logWorkout,
                (null, false) => editWorkout,
              }),
              // in a persistent pane there is nothing behind to go back to, so
              // the control says "put this away" instead
              leading: switch (widget.onClose) {
                null => null,
                _ => IconButton(
                  key: AppKeys.closeDetail,
                  tooltip: L.of(context).close,
                  onPressed: () => _close(context),
                  icon: const Icon(Icons.close),
                ),
              },
              actions: [
                PartOfProgram(
                  programId: workout.programId,
                  onOpen: (program) => HeartRouter.of(context).pushProgramOver(program.id!),
                ),
                PrimaryButton.shrunk(
                  key: _optionsButtonKey,
                  child: Icon(
                    switch (platform) {
                      .iOS || .macOS => Icons.more_horiz_rounded,
                      _ => Icons.more_vert_rounded,
                    },
                    size: 20,
                    semanticLabel: l.workoutOptions,
                  ),
                  onPressed: () => _openOptions(context),
                ),
                // a set row writes what is typed into the set and tells
                // [Workouts], not this editor: heard here, so a workout being
                // logged can be saved the moment a set holds something
                ListenableBuilder(
                  listenable: Listenable.merge([_controller, Workouts.of(context)]),
                  builder: (_, _) {
                    final enabled = switch (widget.logTo) {
                      // a new one is named on Save if it has no name, and
                      // holds something once a set does, ticked or not: Save
                      // asks about those that aren't
                      LogTo _ => _keepsAnything(workout),
                      null => workout.isNotEmpty && _controller.text.isNotEmpty,
                    };
                    return AnimatedOpacity(
                      opacity: enabled ? 1 : .3,
                      duration: const Duration(milliseconds: 200),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8.0),
                        // the page's one way on, in the accent: a muted fill read as
                        // switched off
                        child: PrimaryButton.shrunk(
                          onPressed: switch (enabled) {
                            // an edit saves as it stands: nothing is
                            // discarded or ticked, so there is nothing to ask.
                            // A new one keeps only what is ticked, and asks
                            true => () {
                              // named for when it was, which a past one is not now
                              void name() => workout.resolveName(defaultWorkoutName(workout.start));
                              switch (widget.logTo) {
                                case LogTo logTo:
                                  saveAskingUnticked(context, workout, () {
                                    name();
                                    unawaited(logTo(context, workout));
                                    _leave(context);
                                  });
                                case null:
                                  name();
                                  Workouts.of(context).editWorkout(workout);
                                  // ratings given after the finish (#765)
                                  if (_ratedSince) _rateHeld(context, workout);
                                  // a flagged entry put right loses its flag sooner (#820)
                                  Provider.of<Anomalies?>(context, listen: false)?.entryChanged(workout.id);
                                  Navigator.of(context).pop();
                              }
                            },
                            false => buzz,
                          },
                          child: Text(save),
                        ),
                      ),
                    );
                  },
                ),
              ],
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(56),
                // over the set table, as wide as it is (#592)
                child: Center(
                  child: ConstrainedBox(
                    constraints: const .new(maxWidth: setTableWidth),
                    child: Padding(
                      padding: const .only(left: 8, bottom: 2, right: 8),
                      child: AppBarTextField(
                        hint: workoutName,
                        style: textTheme.titleMedium,
                        hintStyle: textTheme.bodyLarge,
                        onChanged: (value) {
                          _notifier.name = value.trim();
                        },
                        focusNode: _focusNode,
                        controller: _controller,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            body: SafeArea(
              // "last time" as this workout saw it: the session before it,
              // never itself — the newest one would otherwise be its own
              // the records this workout set, as of it, beside their sets
              child: _RecordsOf(
                workout: workout,
                // someone else's records aren't this account's to mark
                mine: widget.loggingFor == null,
                // and what looks off in it, while that is on (#428)
                child: EntryReviewScope(
                  workoutId: workout.id,
                  child: PreviousScope(
                    before: workout.start,
                    templateId: workout.templateId,
                    someoneElse: widget.loggingFor != null,
                    child: WorkoutDetail(
                      exercises: workout,
                      programId: workout.programId,
                      needsCancelWorkoutButton: false,
                      slivers: [
                        const SliverToBoxAdapter(child: RecordCountRow()),
                        SliverToBoxAdapter(
                          child: _WorkoutTimesSummary(
                            workout: workout,
                            onTap: () => _openTimesDialog(context, workout),
                          ),
                        ),
                        if (workout.note case String note)
                          SliverToBoxAdapter(
                            child: WorkoutNote(note: note, onChanged: _setNote),
                          ),
                      ],
                      // what the session worked, as a summary under it (#223)
                      trailingSlivers: [
                        SliverToBoxAdapter(
                          child: WorkoutMuscleMap(
                            workout: workout,
                            padding: const .fromLTRB(16, 16, 16, 32),
                          ),
                        ),
                      ],
                      controller: Scrolls.of(context).editWorkoutScrollController,
                      onDragExercise: _notifier.append,
                      onSwapExercise: _notifier.swap,
                      onAddSet: _notifier.addSet,
                      onNoteChanged: _notifier.setNote,
                      onRemoveSet: _notifier.removeSet,
                      onAddDrop: _notifier.addDrop,
                      onSetType: _notifier.setSetType,
                      onSetRpe: _notifier.setRpe,
                      onSetSides: _notifier.setSides,
                      onRemoveExercise: _notifier.removeExercise,
                      onGroup: _notifier.group,
                      onLeaveGroup: _notifier.leaveGroup,
                      onSetDone: _notifier.markSet,
                      workoutImages: workout.images?.values,
                      onTapImage: widget.onTapImage,
                      onAddExercises: (exercises) async {
                        final preferences = Exercises.of(context);
                        for (final each in exercises.toList()) {
                          await Future.delayed(
                            // for different IDs
                            const Duration(milliseconds: 2),
                            () => _notifier.add(
                              each,
                              // this account's own note says nothing of someone else's set
                              note: switch (widget.loggingFor) {
                                null => preferences.noteFor(each.id),
                                String _ => null,
                              },
                            ),
                          );
                        }
                      },
                      allowsCompletingSet: true,
                      // the exercise's page and its pins are this account's
                      // own: none of it is someone else's workout's
                      onTapExercise: switch (widget.loggingFor) {
                        null => (exercise) => showExerciseDetailDialog(context, exercise),
                        String _ => null,
                      },
                      pinsNotes: widget.loggingFor == null,
                      onDeleteImage: (image) {
                        return showDeleteImageDialog(
                          context,
                          workout,
                          image,
                          onDeleted: (context) async {
                            Navigator.of(context, rootNavigator: true).pop();
                            _notifier.detachImageFromWorkout(image);
                            await Workouts.of(context).detachImageFromWorkout(workout, image);
                          },
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Whether a Save could keep anything: a set with something in it.
  static bool _keepsAnything(Workout workout) {
    return workout.expand((exercise) => exercise).any((set) => set.canBeCompleted);
  }

  /// Leaves after a Save: the pushed route pops, the pane empties.
  void _leave(BuildContext context) {
    switch (widget.onClose) {
      case VoidCallback close:
        close();
      case null:
        Navigator.of(context).pop();
    }
  }

  /// Dismisses the pane, routing through the same unsaved-changes guard that
  /// [PopScope] gives the pushed route — closing must not be a quiet way to
  /// throw edits away.
  Future<void> _close(BuildContext context) async {
    final close = widget.onClose;
    if (close == null) return;
    if (!_notifier.hasChanged || await _discards(context)) close();
  }

  /// Asks whether what was changed here may be lost.
  Future<bool> _discards(BuildContext context) async {
    final ThemeData(:colorScheme, :textTheme) = Theme.of(context);
    final L(
      :quitEditing,
      :changesWillBeLost,
      :stayHere,
      :quitPage,
    ) = L.of(
      context,
    );

    final quits = await showBrandedDialog<bool>(
      context,
      title: Text(
        quitEditing,
        textAlign: .center,
      ),
      content: Text(
        changesWillBeLost,
        textAlign: .center,
      ),
      icon: Icon(
        Icons.error_outline_rounded,
        color: colorScheme.error,
      ),
      actions: [
        // the dialog's own context: the log that asked may be gone by the
        // time it is answered
        Builder(
          builder: (asked) => Column(
            spacing: 8,
            children: [
              PrimaryButton.wide(
                backgroundColor: colorScheme.surfaceContainerHighest,
                child: Center(
                  child: Text(stayHere),
                ),
                onPressed: () => Navigator.of(asked).pop(false),
              ),
              PrimaryButton.wide(
                backgroundColor: colorScheme.errorContainer,
                child: Center(
                  child: Text(
                    quitPage,
                    style: textTheme.bodyMedium?.copyWith(color: colorScheme.onErrorContainer),
                  ),
                ),
                onPressed: () => Navigator.of(asked).pop(true),
              ),
            ],
          ),
        ),
      ],
    );
    return quits ?? false;
  }

  /// The page's ⋯: what edits this workout, then what its card offers (#882),
  /// which a workout being logged, or logged for someone else, has none of:
  /// it is not in this account's History.
  Future<void> _openOptions(BuildContext context) async {
    final l = L.of(context);
    final ThemeData(:textTheme) = Theme.of(context);
    final _WorkoutActionHooks hooks = (
      onStartNewWorkout: widget.onStartNewWorkout,
      onSaveAsTemplate: widget.onSaveAsTemplate,
      onEditWorkout: null,
      // the page leaves before the workout is gone from under it
      onDeleteWorkout: (_) => _leave(context),
    );
    final inHistory = !_logging && widget.loggingFor == null;
    final picked = await showMenu<Object>(
      context: context,
      position: _optionsButtonKey.position(),
      items: [
        for (final option in _options(context))
          _workoutMenuRow<Object>(
            value: option,
            onTap: _workoutOptionCallback(context, option, workout),
            icon: Icon(_workoutOptionIcon(option), size: 16),
            copy: _workoutOptionCopy(l, option, workout),
            style: textTheme.titleSmall,
          ),
        if (inHistory) ...[
          const PopupMenuDivider(),
          for (final action in _workoutActions(context, hooks)) _workoutActionItem<Object>(context, action, workout),
        ],
      ],
    );
    if (picked is! _WorkoutAction || !context.mounted) return;
    // as History keeps it: what is typed here and not saved is not the workout
    final saved = Workouts.of(context).lookup(workout.id) ?? workout;
    await _doWorkoutAction(context, picked, saved, hooks, anchor: _optionsButtonKey.currentContext);
  }

  /// Photos live in the server's bucket, so there is nowhere to put one
  /// without an account, nor on a workout being logged that the server has
  /// not seen yet — the option is absent rather than dead.
  Iterable<_WorkoutEditOption> _options(BuildContext context) {
    return switch (Auth.of(context).isAnonymous || _logging) {
      true => _WorkoutEditOption.values.where((option) => option != .editImage),
      false => _WorkoutEditOption.values,
    };
  }

  String _workoutOptionCopy(L l, _WorkoutEditOption option, Workout workout) {
    return switch (option) {
      .editImage => l.addPhoto,
      .editName => l.editWorkoutName,
      .editNote => switch (workout.note) {
        String _ => l.editWorkoutNote,
        null => l.addWorkoutNote,
      },
      .editTimes => l.editWorkoutTimes,
    };
  }

  IconData _workoutOptionIcon(_WorkoutEditOption option) {
    return switch (option) {
      .editImage => Icons.photo_camera,
      .editName => Icons.edit_rounded,
      .editNote => Icons.edit_note_rounded,
      .editTimes => Icons.schedule_rounded,
    };
  }

  void Function() _workoutOptionCallback(BuildContext context, _WorkoutEditOption option, Workout workout) {
    final L(:capturePhoto, :chooseFromGallery, :cancel, :cropImage) = L.of(context);

    final pop = Navigator.of(context).pop;
    final supportsTakingPhoto = context.supportsTakingPhoto();

    Future<void> addPhoto() {
      return showBottomMenu<void>(
        context,
        [
          if (supportsTakingPhoto)
            BottomMenuAction(
              title: capturePhoto,
              onPressed: () {
                pop();
                _attachImage(context, () => captureAndCropPhoto(context, cropImage), workout);
              },
              icon: const Icon(Icons.camera_alt_rounded),
            ),
          BottomMenuAction(
            title: chooseFromGallery,
            onPressed: () {
              pop();
              _attachImage(context, () => pickAndCropGalleryImage(context, cropImage), workout);
            },
            icon: const Icon(Icons.photo_library_rounded),
          ),
          BottomMenuAction(
            title: cancel,
            onPressed: pop,
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      );
    }

    return switch (option) {
      .editImage => addPhoto,
      .editName => () => _focusNode.requestFocus(),
      .editNote => () => editWorkoutNote(context, workout.note, _setNote),
      .editTimes => () => _openTimesDialog(context, workout),
    };
  }

  /// Goes out with the rest of the edit on Save, like the name.
  Future<void> _setNote(String? note) async => _notifier.note = note;

  /// Opens the "Edit start and end times" dialog — from the menu item or the
  /// linkified date/duration header. The dialog works in local time; we convert
  /// to UTC on the wire and only patch the fields that actually changed.
  Future<void> _openTimesDialog(BuildContext context, Workout workout) {
    // a workout being logged is not anywhere yet: its times go with it on Save
    if (_logging) {
      return showAdjustTimesDialog(
        context,
        start: workout.start.toLocal(),
        end: workout.end?.toLocal(),
        needsLength: true,
        onSave: (start, end) async => _notifier.setTimes(start: start.toUtc(), end: end?.toUtc()),
      );
    }
    return showAdjustTimesDialog(
      context,
      start: workout.start.toLocal(),
      end: workout.end?.toLocal(),
      pauses: workout.pauses,
      onSave: (start, end) async {
        final startChanged = start != workout.start.toLocal();
        final endChanged = end != workout.end?.toLocal();
        if (!startChanged && !endChanged) return;

        final anomalies = Provider.of<Anomalies?>(context, listen: false);
        final patched = await Workouts.of(context).editWorkoutTimes(
          workout.id,
          start: startChanged ? start.toUtc() : null,
          end: endChanged ? end?.toUtc() : null,
        );
        // a flagged duration put right loses its flag sooner (#820)
        if (patched != null) unawaited(anomalies?.entryChanged(workout.id));
        if (patched != null && mounted) {
          _notifier.setTimes(start: patched.start, end: patched.end, pauses: patched.pauses);
        }
      },
    );
  }

  Future<void> _attachImage(BuildContext context, Future<LocalImage?> Function() getImage, Workout workout) async {
    final workouts = Workouts.of(context);
    final localImage = await getImage();
    if (localImage != null) {
      final remoteImage = await workouts.attachImageToWorkout(workout, localImage);
      if (remoteImage != null) {
        _notifier.attachImage(remoteImage);
      }
    }
  }
}

class _WorkoutNotifier with ChangeNotifier {
  final Workout workout;

  /// A workout being logged after the fact (#530): every set it gains starts
  /// out done, since it is written down after it was done.
  final bool logging;

  bool _hasChanged = false;

  bool get hasChanged => _hasChanged;

  new(this.workout, {this.logging = false}) {
    // read now, before anything is typed
    if (logging) _opened;
  }

  void addSet(WorkoutExercise exercise) {
    // a plain set, whatever the last one was: a warm-up is not what comes
    // after a warm-up (Strong and Hevy agree)
    final set = switch (exercise.lastOrNull) {
      ExerciseSet last => last.copy()..setType = .normal,
      null => ExerciseSet(exercise.exercise),
    };
    if (logging) set.isCompleted = true;
    _forExercise(exercise, (each) => each.add(set));
  }

  void addDrop(WorkoutExercise exercise, ExerciseSet set) {
    _forExercise(exercise, (each) {
      if (addDropTo(each, set) case (:final drop, after: _) when logging) drop.isCompleted = true;
    });
  }

  void removeSet(WorkoutExercise exercise, ExerciseSet set) {
    _forExercise(exercise, (each) => each.remove(set));
  }

  void setSetType(ExerciseSet set, SetType type) {
    set.setType = type;
    notifyListeners();
  }

  void setRpe(ExerciseSet set, double? rpe) {
    set.rpe = rpe;
    notifyListeners();
  }

  void setSides(ExerciseSet set, SetSides sides) {
    set.sides = sides;
    notifyListeners();
  }

  void removeExercise(WorkoutExercise exercise) {
    workout
      ..remove(exercise)
      // a superset left with one member is no superset (#159)
      ..settle();
    notifyListeners();
  }

  void group(WorkoutExercise exercise, WorkoutExercise neighbour) {
    workout.group(exercise, neighbour);
    notifyListeners();
  }

  void leaveGroup(WorkoutExercise exercise) {
    workout.leave(exercise);
    notifyListeners();
  }

  void add(Exercise exercise, {String? note}) {
    final added = workout.add(exercise)..note = note;
    if (logging) {
      for (final set in added) {
        set.isCompleted = true;
      }
    }
    notifyListeners();
  }

  Future<void> setNote(WorkoutExercise exercise, String? note) async {
    _forExercise(exercise, (each) => each.note = note);
  }

  void markSet(WorkoutExercise _, ExerciseSet set) {
    set.isCompleted = !set.isCompleted;
    notifyListeners();
  }

  void swap(WorkoutExercise one, WorkoutExercise two) {
    workout
      ..swap(one, two)
      ..settle(moved: one);
    notifyListeners();
  }

  void append(WorkoutExercise exercise) {
    workout
      ..append(exercise)
      ..settle(moved: exercise);
    notifyListeners();
  }

  void _forExercise(WorkoutExercise exercise, void Function(WorkoutExercise) action) {
    workout.where((each) => each == exercise).forEach(action);
    notifyListeners();
  }

  set name(String? value) {
    workout.name = value;
    notifyListeners();
  }

  set note(String? value) {
    workout.note = value;
    notifyListeners();
  }

  /// What a log holds as it was opened, to tell what was typed into it: that
  /// goes into the set, and never through here.
  late final _opened = jsonEncode(workout.toMap());

  void noticeChange() {
    if (!_hasChanged && jsonEncode(workout.toMap()) != _opened) notifyListeners();
  }

  /// Reflects times that were just persisted via PATCH back onto the local copy;
  /// a workout being logged has none persisted, so there it is a change.
  /// Notifies without flipping [hasChanged] — the change is already saved, so it
  /// must not arm the "discard changes?" guard or require another Save.
  ///
  /// [pauses] too: a PATCH that moves either end cuts the pauses to the new
  /// window (#134), and a later Save sends this copy's whole list — the old,
  /// uncut one would be refused.
  void setTimes({DateTime? start, DateTime? end, List<WorkoutPause>? pauses}) {
    if (start != null) workout.start = start;
    if (end != null) workout.end = end;
    if (pauses != null) workout.pauses = [...pauses];
    if (logging) return notifyListeners();
    super.notifyListeners();
  }

  void attachImage(WorkoutImage image) {
    workout.images?[image.id] = image;
    notifyListeners();
  }

  void detachImageFromWorkout(WorkoutImage image) {
    workout.images?.remove(image.id);
    notifyListeners();
  }

  @override
  void notifyListeners() {
    _hasChanged = true;
    super.notifyListeners();
  }
}

enum _WorkoutEditOption { editImage, editName, editNote, editTimes }

/// Linkified date + duration under the workout title. Tapping anywhere opens the
/// "Edit start and end times" dialog. Mirrors the history list-item header, but the
/// whole block is a tappable affordance for editing the times.
class _WorkoutTimesSummary extends StatelessWidget {
  final Workout workout;
  final VoidCallback onTap;

  const new({required this.workout, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final ThemeData(:colorScheme, :textTheme) = Theme.of(context);
    final muted = textTheme.titleSmall?.copyWith(color: colorScheme.onSurfaceVariant);
    final date = DateFormat.yMMMd(L.of(context).localeName).format(workout.start.toLocal());

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const .fromLTRB(16, 4, 16, 4),
        child: Column(
          crossAxisAlignment: .start,
          spacing: 6,
          children: [
            Row(
              spacing: 8,
              children: [
                Icon(Icons.calendar_today_rounded, size: 18, color: colorScheme.onSurfaceVariant),
                Text(date, style: muted),
              ],
            ),
            if (workout.duration case Duration elapsed)
              Row(
                spacing: 8,
                children: [
                  Icon(Icons.schedule_rounded, size: 18, color: colorScheme.onSurfaceVariant),
                  Text(elapsed.formatted(context), style: muted),
                  // a timer left running (#428)
                  if (EntryReviewScope.ofDuration(context) case final Anomaly anomaly) AnomalyMark(anomaly: anomaly),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// The records [workout] set, as of it, marked on its sets under [child]: a
/// record day stays one in History after a later session beats it. Nothing
/// is marked until they are read, and nothing where none was set.
class _RecordsOf extends StatelessWidget {
  final Workout workout;
  final Widget child;

  /// Whether [workout] is this account's own: no records are marked on
  /// anyone else's.
  final bool mine;

  const new({required this.workout, required this.child, this.mine = true});

  @override
  Widget build(BuildContext context) {
    final userId = Exercises.of(context).userId;
    final book = RecordBook.maybeOf(context);
    if (book == null || userId == null || !mine) return child;
    return FutureBuilder<RecordMarks>(
      future: book.marksOf(workout, userId: userId),
      builder: (context, snapshot) {
        final marks = snapshot.data ?? const <String, List<RecordKind>>{};
        return RecordMarksScope(
          marks: marks,
          // the first, in the workout's own order: where its count scrolls
          firstSetId: workout.expand((exercise) => exercise).map((set) => set.id).where(marks.containsKey).firstOrNull,
          child: child,
        );
      },
    );
  }
}

/// [go]es somewhere that puts something else where a log may be being filled
/// in: at once, or after asking when one was changed, which would be gone
/// without a word. The one guard for every such way.
///
/// [within] narrows it to the logs that are going; [reveal] brings one into
/// view before it is asked about (see `leavingUnsavedTemplate`).
void leavingUnsavedLog(
  VoidCallback go, {
  bool Function(BuildContext log)? within,
  Future<void> Function(BuildContext log)? reveal,
}) {
  final changed = _WorkoutEditorState._logs
      .where((log) => log.mounted && log._notifier.hasChanged && (within?.call(log.context) ?? true))
      .firstOrNull;
  if (changed == null) return go();
  unawaited(_askAndGo(changed, go, reveal));
}

Future<void> _askAndGo(
  _WorkoutEditorState log,
  VoidCallback go,
  Future<void> Function(BuildContext log)? reveal,
) async {
  await reveal?.call(log.context);
  if (!log.mounted) return go();
  if (await log._discards(log.context)) go();
}
